import AppKit
import GotooAI

/// 文件夹同步工作室窗口（单向镜像更新 / 双向合并同步，预览差异并支持逐行勾选与操作覆写）。
@MainActor
public final class FolderSyncWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    private var activeScanToken: ToolOperationCancelToken?
    private var activeExecuteToken: ToolOperationCancelToken?
    private var activeScanTask: Task<Void, Never>?
    private var activeExecuteTask: Task<Void, Never>?
    private var scanGeneration: UInt64 = 0
    private var executeGeneration: UInt64 = 0

    public var onSyncCompleted: ((FolderSyncExecutionResult) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    private var leftEndpoint: any SyncEndpoint
    private var rightEndpoint: any SyncEndpoint
    private var items: [FolderSyncItem] = []
    private var lastExecutedItems: [FolderSyncItem] = []
    private var lastErrors: [String] = []
    private var failedItemsForRetry: [FolderSyncItem] = []
    private var isErrorDrawerOpen = false
    private var mode: FolderSyncMode = .updateRight
    private var includeHidden = false
    private var deleteExtraneous = false
    private var excludePatterns: [String] = [".DS_Store", "*.tmp"]

    public var lastExecutionSummaryText: String { summaryLabel.stringValue }
    public var lastExecutionErrors: [String] { lastErrors }
    public var isErrorDrawerExpanded: Bool { isErrorDrawerOpen }

    private let headerCard = GotooCardView(frame: .zero)
    private let listCard = GotooCardView(frame: .zero)

    private let leftPathLabel = NSTextField(labelWithString: "")
    private let chooseLeftBtn = GotooPillButton(title: "选择左侧…", symbol: "folder", style: .neutral)
    private let swapBtn = GotooPillButton(title: "⇄ 互换", style: .neutral)
    private let rightPathLabel = NSTextField(labelWithString: "")
    private let chooseRightBtn = GotooPillButton(title: "选择右侧…", symbol: "folder", style: .neutral)

    private let modeSeg = GotooSegmentedPill(titles: FolderSyncMode.allCases.map(\.localizedTitle))
    private let hiddenSwitch = GotooToggleSwitch(isOn: false)
    private let hiddenLabel = NSTextField(labelWithString: "包含隐藏文件")
    private let deleteSwitch = GotooToggleSwitch(isOn: false)
    private let deleteLabel = NSTextField(labelWithString: "清理多余项")
    private let excludeLabel = NSTextField(labelWithString: "忽略:")
    private let excludeField = GotooCapsuleTextField(frame: .zero)
    private let rescanBtn = GotooPillButton(title: "重新扫描", symbol: "arrow.clockwise", style: .neutral)

    private let tableView = NSTableView(frame: .zero)
    private let errorDrawerToggleBtn = GotooPillButton(title: "错误详情 (0)", symbol: "exclamationmark.triangle.fill", style: .ghost)
    private let errorDrawerCard = GotooCardView(frame: .zero)
    private let errorTextView = NSTextView(frame: .zero)
    private let copyErrorLogBtn = GotooPillButton(title: "复制日志", symbol: "doc.on.doc", style: .neutral)
    private let retryFailedBtn = GotooPillButton(title: "重试失败项", symbol: "arrow.clockwise", style: .accent)
    private var errorDrawerHeightConstraint: NSLayoutConstraint?
    private let footerDivider = HairlineView(frame: .zero)
    private let operationBar = ToolOperationBar(frame: .zero)
    private let summaryLabel = NSTextField(labelWithString: "选择左右目录并扫描差异")
    private let selectAllBtn = GotooPillButton(title: "全选", style: .neutral)
    private let deselectAllBtn = GotooPillButton(title: "全不选", style: .neutral)
    private let closeBtn = GotooPillButton(title: "关闭", style: .neutral)
    private let executeBtn = GotooPillButton(title: "执行同步", symbol: "arrow.triangle.2.circlepath", style: .accent)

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
        window.title = "文件夹同步工作室"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 460)
        super.init(window: window)
        window.delegate = self
        buildUI()
        registerForThemeUpdates()
        applyTheme()
        rescan()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func loadEndpoints(left: any SyncEndpoint, right: any SyncEndpoint) {
        self.leftEndpoint = left
        self.rightEndpoint = right
        updatePathLabels()
        rescan()
    }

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
            excludePatterns: excludePatterns
        )
        let left = leftEndpoint
        let right = rightEndpoint
        if let preservingSummary {
            summaryLabel.stringValue = preservingSummary
        } else {
            summaryLabel.setAccessibleStatus(
                "正在扫描目录差异…",
                priority: .low,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
        }
        executeBtn.isEnabled = false
        operationBar.startIndeterminate(status: "正在扫描目录差异…")

        activeScanTask = Task { @MainActor [weak self] in
            do {
                let scanned = try await FolderSyncService.scan(
                    left: left,
                    right: right,
                    options: options,
                    isCancelled: token.isCancelledClosure
                )
                guard let self, !token.isCancelled, !Task.isCancelled, self.scanGeneration == generation else { return }
                self.activeScanTask = nil
                self.activeScanToken = nil
                self.operationBar.stop(hide: true)
                self.items = scanned
                self.tableView.reloadData()
                self.updateSummary(preservingSummary: preservingSummary, announce: preservingSummary == nil)
            } catch {
                guard let self, !token.isCancelled, !Task.isCancelled, self.scanGeneration == generation else { return }
                self.activeScanTask = nil
                self.activeScanToken = nil
                self.operationBar.stop(hide: true)
                let msg = "扫描失败：\(error.localizedDescription)"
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
            return
        }
        if activeScanTask != nil || activeScanToken != nil {
            activeScanToken?.cancel()
            activeScanToken = nil
            activeScanTask?.cancel()
            activeScanTask = nil
            scanGeneration &+= 1
            operationBar.stop(hide: true)
            let activeCount = items.filter { $0.isIncluded && $0.action != .skip }.count
            executeBtn.isEnabled = activeCount > 0
            summaryLabel.setAccessibleStatus(
                "扫描已取消",
                priority: .medium,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
        }
    }

    internal var operationBarForTesting: ToolOperationBar { operationBar }
    internal var hasActiveScanForTesting: Bool { activeScanTask != nil }
    internal var hasActiveExecuteForTesting: Bool { activeExecuteTask != nil }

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
        scanGeneration &+= 1
        executeGeneration &+= 1
        operationBar.stop(hide: true)
    }

    private var chooseLeftHeightConstraint: NSLayoutConstraint?
    private var swapHeightConstraint: NSLayoutConstraint?
    private var chooseRightHeightConstraint: NSLayoutConstraint?
    private var excludeFieldHeightConstraint: NSLayoutConstraint?

    public func applyTextScale() {
        let controlH = DesignTokens.scaledDimension(26)
        chooseLeftHeightConstraint?.constant = controlH
        swapHeightConstraint?.constant = controlH
        chooseRightHeightConstraint?.constant = controlH
        excludeFieldHeightConstraint?.constant = controlH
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
        leftPathLabel.textColor = theme.inkPrimary
        rightPathLabel.textColor = theme.inkPrimary
        hiddenLabel.textColor = theme.inkSecondary
        deleteLabel.textColor = (mode == .twoWay) ? theme.inkTertiary : theme.inkSecondary
        excludeLabel.textColor = theme.inkSecondary
        summaryLabel.textColor = theme.inkTertiary
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        excludeField.applyTheme()
        operationBar.applyTheme()
        headerCard.needsDisplay = true
        listCard.needsDisplay = true
        for view: NSView in [
            chooseLeftBtn, swapBtn, chooseRightBtn, modeSeg, hiddenSwitch, deleteSwitch,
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
            self.rescan()
        }

        hiddenLabel.font = DesignTokens.fontSmall(11.5)
        hiddenLabel.textColor = theme.inkSecondary
        hiddenLabel.setContentHuggingPriority(.required, for: .horizontal)
        hiddenSwitch.onToggle = { [weak self] on in
            self?.includeHidden = on
            self?.rescan()
        }

        deleteLabel.font = DesignTokens.fontSmall(11.5)
        deleteLabel.textColor = theme.inkSecondary
        deleteLabel.setContentHuggingPriority(.required, for: .horizontal)
        deleteSwitch.onToggle = { [weak self] on in
            self?.deleteExtraneous = on
            self?.rescan()
        }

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
            chooseLeftBtn, leftPathLabel, swapBtn, chooseRightBtn, rightPathLabel,
            modeSeg, hiddenSwitch, hiddenLabel, deleteSwitch, deleteLabel, excludeLabel, excludeField, rescanBtn,
        ] {
            v.translatesAutoresizingMaskIntoConstraints = false
            hc.addSubview(v)
        }

        let controlH = DesignTokens.scaledDimension(26)
        let leftH = chooseLeftBtn.heightAnchor.constraint(equalToConstant: controlH)
        let swapH = swapBtn.heightAnchor.constraint(equalToConstant: controlH)
        let rightH = chooseRightBtn.heightAnchor.constraint(equalToConstant: controlH)
        let exclH = excludeField.heightAnchor.constraint(equalToConstant: controlH)
        chooseLeftHeightConstraint = leftH
        swapHeightConstraint = swapH
        chooseRightHeightConstraint = rightH
        excludeFieldHeightConstraint = exclH

        NSLayoutConstraint.activate([
            chooseLeftBtn.topAnchor.constraint(equalTo: hc.topAnchor, constant: 12),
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
            modeSeg.bottomAnchor.constraint(equalTo: hc.bottomAnchor, constant: -12),

            hiddenSwitch.centerYAnchor.constraint(equalTo: modeSeg.centerYAnchor),
            hiddenSwitch.leadingAnchor.constraint(equalTo: modeSeg.trailingAnchor, constant: 12),
            hiddenLabel.centerYAnchor.constraint(equalTo: modeSeg.centerYAnchor),
            hiddenLabel.leadingAnchor.constraint(equalTo: hiddenSwitch.trailingAnchor, constant: 5),

            deleteSwitch.centerYAnchor.constraint(equalTo: modeSeg.centerYAnchor),
            deleteSwitch.leadingAnchor.constraint(equalTo: hiddenLabel.trailingAnchor, constant: 12),
            deleteLabel.centerYAnchor.constraint(equalTo: modeSeg.centerYAnchor),
            deleteLabel.leadingAnchor.constraint(equalTo: deleteSwitch.trailingAnchor, constant: 5),

            excludeLabel.centerYAnchor.constraint(equalTo: modeSeg.centerYAnchor),
            excludeLabel.leadingAnchor.constraint(equalTo: deleteLabel.trailingAnchor, constant: 12),

            excludeField.centerYAnchor.constraint(equalTo: modeSeg.centerYAnchor),
            excludeField.leadingAnchor.constraint(equalTo: excludeLabel.trailingAnchor, constant: 5),
            excludeField.trailingAnchor.constraint(equalTo: rescanBtn.leadingAnchor, constant: -8),
            excludeField.widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
            exclH,

            rescanBtn.centerYAnchor.constraint(equalTo: modeSeg.centerYAnchor),
            rescanBtn.trailingAnchor.constraint(equalTo: hc.trailingAnchor, constant: -14),
        ])

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sync"))
        col.width = 800
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.rowHeight = DesignTokens.scaledRowHeight(46)
        tableView.selectionHighlightStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        GotooAccessibilityHelpers.labelTable(tableView, label: "文件夹同步计划列表")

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
        errorDrawerToggleBtn.setAccessibilityLabel("展开或折叠同步错误详情")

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
        copyErrorLogBtn.setAccessibilityLabel("复制错误日志")

        retryFailedBtn.controlSize = .small
        retryFailedBtn.target = self
        retryFailedBtn.action = #selector(retryFailedClicked)
        retryFailedBtn.setAccessibilityLabel("重试失败项")

        let ec = errorDrawerCard.contentContainer
        for v: NSView in [errScroll, copyErrorLogBtn, retryFailedBtn] {
            v.translatesAutoresizingMaskIntoConstraints = false
            ec.addSubview(v)
        }
        NSLayoutConstraint.activate([
            errScroll.topAnchor.constraint(equalTo: ec.topAnchor, constant: 6),
            errScroll.leadingAnchor.constraint(equalTo: ec.leadingAnchor, constant: 8),
            errScroll.trailingAnchor.constraint(equalTo: copyErrorLogBtn.leadingAnchor, constant: -10),
            errScroll.bottomAnchor.constraint(equalTo: ec.bottomAnchor, constant: -6),

            retryFailedBtn.topAnchor.constraint(equalTo: ec.topAnchor, constant: 10),
            retryFailedBtn.trailingAnchor.constraint(equalTo: ec.trailingAnchor, constant: -10),

            copyErrorLogBtn.topAnchor.constraint(equalTo: retryFailedBtn.bottomAnchor, constant: 6),
            copyErrorLogBtn.trailingAnchor.constraint(equalTo: ec.trailingAnchor, constant: -10),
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

        NSLayoutConstraint.activate([
            headerCard.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            headerCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            headerCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            summaryLabel.topAnchor.constraint(equalTo: headerCard.bottomAnchor, constant: 10),
            summaryLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
            summaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: errorDrawerToggleBtn.leadingAnchor, constant: -8),

            deselectAllBtn.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor),
            deselectAllBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            selectAllBtn.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor),
            selectAllBtn.trailingAnchor.constraint(equalTo: deselectAllBtn.leadingAnchor, constant: -8),

            errorDrawerToggleBtn.centerYAnchor.constraint(equalTo: summaryLabel.centerYAnchor),
            errorDrawerToggleBtn.trailingAnchor.constraint(equalTo: selectAllBtn.leadingAnchor, constant: -8),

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
            operationBar.heightAnchor.constraint(equalToConstant: 28),

            executeBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            executeBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            closeBtn.centerYAnchor.constraint(equalTo: executeBtn.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: executeBtn.leadingAnchor, constant: -8),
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
        if let preservingSummary {
            summaryLabel.stringValue = preservingSummary
        } else {
            let summaryText =
                items.isEmpty
                ? "两侧文件夹内容一致，无需同步"
                : "共发现 \(items.count) 项差异 · 将执行 \(activeCount) 项 · 跳过 \(skipCount) 项"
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
        errorDrawerToggleBtn.title = "错误详情 (\(errors.count))"
        errorTextView.string = errors.joined(separator: "\n")
        retryFailedBtn.isEnabled = !failedItems.isEmpty
        if !hasErrors {
            isErrorDrawerOpen = false
        } else if autoExpand {
            isErrorDrawerOpen = true
        }
        errorDrawerCard.isHidden = !isErrorDrawerOpen
        errorDrawerHeightConstraint?.constant = isErrorDrawerOpen ? 124 : 0
        rebuildKeyViewLoop()
    }

    @objc private func toggleErrorDrawer() {
        guard !lastErrors.isEmpty else { return }
        isErrorDrawerOpen.toggle()
        errorDrawerCard.isHidden = !isErrorDrawerOpen
        errorDrawerHeightConstraint?.constant = isErrorDrawerOpen ? 124 : 0
        rebuildKeyViewLoop()
    }

    @objc private func copyErrorLogClicked() {
        guard !lastErrors.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(lastErrors.joined(separator: "\n"), forType: .string)
        summaryLabel.setAccessibleStatus(
            "已复制 \(lastErrors.count) 条错误日志到剪贴板",
            priority: .medium,
            channel: .folderSync,
            service: announcementService,
            element: window
        )
    }

    @objc private func retryFailedClicked() {
        guard !failedItemsForRetry.isEmpty else { return }
        executeSync(items: failedItemsForRetry)
    }

    public func applyExecutionResultForTesting(_ result: FolderSyncExecutionResult, executedItems: [FolderSyncItem] = []) {
        handleExecutionResult(result, executedItems: executedItems, triggerRescan: false)
    }

    @objc private func pickLeftFolder() {
        let initial = leftEndpoint.localRootURL ?? FileManager.default.homeDirectoryForCurrentUser
        if let picked = pickDirectory(title: "选择左侧同步目录", initial: initial) {
            leftEndpoint = LocalSyncEndpoint(rootURL: picked)
            rescan()
        }
    }

    @objc private func pickRightFolder() {
        let initial = rightEndpoint.localRootURL ?? FileManager.default.homeDirectoryForCurrentUser
        if let picked = pickDirectory(title: "选择右侧同步目录", initial: initial) {
            rightEndpoint = LocalSyncEndpoint(rootURL: picked)
            rescan()
        }
    }

    private func pickDirectory(title: String, initial: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = initial
        panel.prompt = "选择"
        panel.message = title
        return panel.runModal() == .OK ? panel.url?.standardizedFileURL : nil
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

    @objc private func executeClicked() {
        executeSync(items: items)
    }

    private func executeSync(items snapshotItems: [FolderSyncItem]) {
        activeExecuteToken?.cancel()
        activeExecuteTask?.cancel()
        executeGeneration &+= 1
        let generation = executeGeneration
        let token = ToolOperationCancelToken()
        let throttler = ToolOperationProgressThrottler(minInterval: 0.05)
        activeExecuteToken = token
        lastExecutedItems = snapshotItems

        let left = leftEndpoint
        let right = rightEndpoint
        let journal = AppState.shared.aiCoordinator.journal
        let totalActive = snapshotItems.filter { $0.isIncluded && $0.action != .skip }.count
        executeBtn.isEnabled = false
        retryFailedBtn.isEnabled = false
        operationBar.startDeterminate(
            status: totalActive > 0 ? "0 / \(totalActive)" : "正在同步文件…",
            fraction: 0.0
        )
        summaryLabel.setAccessibleStatus(
            "正在同步文件…",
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
                journal: journal,
                isCancelled: token.isCancelledClosure,
                onProgress: { completed, total in
                    let snapshot = ToolOperationProgress.determinate(
                        completed: Int64(completed),
                        total: Int64(total),
                        message: "\(completed) / \(total)"
                    )
                    throttler.emit(snapshot) { progress in
                        guard let self, !token.isCancelled, self.executeGeneration == generation else { return }
                        self.operationBar.update(progress: progress)
                    }
                }
            )
            guard let self, self.executeGeneration == generation else { return }
            self.activeExecuteTask = nil
            self.activeExecuteToken = nil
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
            summaryLabel.setAccessibleStatus(
                "同步已取消（已完成 \(result.succeeded) 项）",
                priority: .medium,
                channel: .folderSync,
                service: announcementService,
                element: window
            )
            executeBtn.isEnabled = true
            retryFailedBtn.isEnabled = !failedItemsForRetry.isEmpty
            return
        }
        let summaryText: String
        if result.failed == 0 {
            summaryText = "同步完成：成功 \(result.succeeded) 项"
        } else {
            summaryText = "同步完成：成功 \(result.succeeded) 项，失败 \(result.failed) 项"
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
}

extension FolderSyncWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let item = items[safe: row] else { return nil }
        let cell = Reuse.cell(tableView, FolderSyncRowCell.self)
        let theme = AppState.shared.resolvedTheme
        cell.configure(
            item: item,
            theme: theme,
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
            }
        )
        return cell
    }
}

@MainActor
private final class FolderSyncRowCell: NSTableCellView {
    private let toggle = GotooCheckBox(title: "", isChecked: true)
    private let pathLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let statusBadge = GotooStatusBadge(frame: .zero)
    private let actionPop = GotooPopUpButton(frame: .zero)
    private let divider = HairlineView(frame: .zero)

    private var onToggleChanged: ((Bool) -> Void)?
    private var onActionChanged: ((FolderSyncAction) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pathLabel.font = DesignTokens.fontBody(12.5)
        pathLabel.lineBreakMode = .byTruncatingMiddle
        metaLabel.font = DesignTokens.fontSmall(10.5)
        metaLabel.lineBreakMode = .byTruncatingTail
        for v: NSView in [toggle, pathLabel, metaLabel, statusBadge, actionPop, divider] {
            addSubview(v)
        }
        toggle.onToggle = { [weak self] on in self?.onToggleChanged?(on) }
        actionPop.setAccessibilityLabel("同步操作")
        actionPop.onSelect = { [weak self] idx, _ in
            if let act = FolderSyncAction.allCases[safe: idx] {
                self?.onActionChanged?(act)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        toggle.frame = NSRect(x: 14, y: 14, width: 18, height: 18)
        actionPop.frame = NSRect(x: w - 154, y: 10, width: 142, height: 26)
        let badgeW = max(60, statusBadge.intrinsicContentSize.width)
        statusBadge.frame = NSRect(x: actionPop.frame.minX - 8 - badgeW, y: 14, width: badgeW, height: 18)
        let textX: CGFloat = 42
        let textW = max(80, statusBadge.frame.minX - textX - 10)
        pathLabel.frame = NSRect(x: textX, y: 24, width: textW, height: 16)
        metaLabel.frame = NSRect(x: textX, y: 5, width: textW, height: 14)
        divider.frame = NSRect(x: textX, y: 0, width: max(0, w - textX - 12), height: 0.5)
    }

    func configure(
        item: FolderSyncItem,
        theme: ResolvedTheme,
        isLastRow: Bool,
        onToggle: @escaping (Bool) -> Void,
        onSelectAction: @escaping (FolderSyncAction) -> Void
    ) {
        self.onToggleChanged = onToggle
        self.onActionChanged = onSelectAction
        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.55)
        toggle.isChecked = item.isIncluded
        pathLabel.stringValue = item.relativePath
        pathLabel.textColor = item.isIncluded ? theme.inkPrimary : theme.inkTertiary

        let lTxt = FileSizeFormatter.formatCompact(item.leftSize)
        let rTxt = FileSizeFormatter.formatCompact(item.rightSize)
        metaLabel.stringValue = "左：\(lTxt)  ·  右：\(rTxt)"
        metaLabel.textColor = theme.inkTertiary

        let badgeColor: NSColor
        switch item.status {
        case .onlyLeft: badgeColor = theme.accent
        case .onlyRight: badgeColor = .systemTeal
        case .leftNewer, .rightNewer: badgeColor = theme.success
        case .sizeDiff: badgeColor = theme.warning
        }
        statusBadge.configure(text: item.status.localizedTitle, tint: badgeColor)

        actionPop.setCases(FolderSyncAction.allCases, selected: item.action, title: \.localizedTitle)
        GotooAccessibilityHelpers.associateLabel(pathLabel, with: actionPop, fallbackLabel: "\(item.relativePath) 同步操作")
        needsLayout = true
    }
}
