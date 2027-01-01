import AppKit

/// 增强归档浏览器窗口：免全盘解压即浏览 ZIP / TAR / TAR.GZ / TAR.BZ2 / TAR.XZ 虚拟目录树，实时预览文本与图像并支持单选/按需提取。
@MainActor
public final class ArchiveInspectorWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public var onExtracted: ((String) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            operationBar.announcementService = announcementService
        }
    }

    public let archiveURL: URL
    private let passwordSessionID = UUID()
    private let passwordStore: ArchiveSessionPasswordStore
    private var allEntries: [ArchiveEntry] = []
    private var displayedEntries: [ArchiveEntry] = []
    private var currentDirPath: String = ""
    private var searchQuery: String = ""

    private var isLoadingEntries = false
    private var loadTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0
    private var pendingSelectEntryName: String?

    private var previewTask: Task<Void, Never>?
    private var previewGeneration: UInt64 = 0

    private var extractTask: Task<Void, Never>?
    private var extractGeneration: UInt64 = 0
    private var isExtracting = false
    private var extractAllTask: Task<Void, Never>?
    private var extractAllGeneration: UInt64 = 0
    private var testTask: Task<Void, Never>?
    private var testGeneration: UInt64 = 0
    private var isTesting = false

    private let mainCard = GotooCardView(frame: .zero)
    private let upBtn = GotooPillButton(title: "上一级", symbol: "chevron.up", style: .neutral)
    private let pathLabel = NSTextField(labelWithString: "")
    private let statsLabel = NSTextField(labelWithString: "")
    private let searchField = GotooCapsuleSearchField(frame: .zero)

    private let tableView = ArchiveInspectorTableView(frame: .zero)
    private var searchFieldHeightConstraint: NSLayoutConstraint?
    private var standardLayoutConstraints: [NSLayoutConstraint] = []
    private var wrappedLayoutConstraints: [NSLayoutConstraint] = []
    private let dividerLine = HairlineView(frame: .zero)
    private let previewTitleLabel = NSTextField(labelWithString: "选择文件预览内容")
    private let previewHeaderDivider = HairlineView(frame: .zero)
    private let previewTextScroll = GotooScrollView(frame: .zero)
    private lazy var previewTextContainer = GotooFocusableScrollContainer(scrollView: previewTextScroll)
    private let previewDocView = FlippedView(frame: .zero)
    private let previewTextLabel = NSTextField(wrappingLabelWithString: "")
    private let previewImageView = NSImageView(frame: .zero)

    private let footerDivider = HairlineView(frame: .zero)
    private let operationBar = ToolOperationBar(frame: .zero)
    private var operationBarMinHeightConstraint: NSLayoutConstraint?
    private let selectionSummaryLabel = NSTextField(labelWithString: "")
    private let testIntegrityBtn = GotooPillButton(
        title: GotooL10n.text("archiveInspector.testIntegrity", defaultValue: "Test Integrity"),
        symbol: "checkmark.shield",
        style: .neutral
    )
    private let extractPrimaryBtn = GotooPillButton(title: "全部解压", symbol: "archivebox", style: .accent)
    private let extractToBtn = GotooPillButton(title: "解压到…", symbol: "folder.badge.plus", style: .neutral)

    public init(
        archiveURL: URL,
        passwordStore: ArchiveSessionPasswordStore = .shared,
        announcementService: AccessibilityAnnouncementService = .shared
    ) {
        self.archiveURL = archiveURL.standardizedFileURL
        self.passwordStore = passwordStore
        self.announcementService = announcementService
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 550),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "归档内容浏览器 — \(archiveURL.lastPathComponent)"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 700, height: 440)
        super.init(window: window)
        window.delegate = self
        buildUI()
        registerForThemeUpdates()
        applyTheme()
        loadArchive()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func close() {
        cancelReadOnlyTasks()
        extractAllTask?.cancel()
        extractAllTask = nil
        extractAllGeneration &+= 1
        testTask?.cancel()
        testTask = nil
        testGeneration &+= 1
        isTesting = false
        passwordStore.clearSession(passwordSessionID)
        super.close()
    }

    public override func cancelOperation(_ sender: Any?) {
        close()
    }

    public func windowWillClose(_ notification: Notification) {
        cancelReadOnlyTasks()
        extractAllTask?.cancel()
        extractAllTask = nil
        extractAllGeneration &+= 1
        testTask?.cancel()
        testTask = nil
        testGeneration &+= 1
        isTesting = false
        passwordStore.clearSession(passwordSessionID)
    }

    private func runWithArchivePassword<T>(
        _ operation: @escaping (_ password: String?) async -> Result<T, FileOpError>
    ) async -> Result<T, FileOpError> {
        var currentPassword = passwordStore.password(for: archiveURL, sessionID: passwordSessionID)
        while !Task.isCancelled {
            let result = await operation(currentPassword)
            switch result {
            case .success:
                return result
            case .failure(let err):
                guard err.isArchivePasswordError else {
                    return .failure(err)
                }
                let isRetry = err.isArchiveWrongPassword || currentPassword != nil
                if isRetry {
                    passwordStore.removePassword(for: archiveURL, sessionID: passwordSessionID)
                }
                guard
                    let entered = await ArchivePasswordPromptSheetController.presentSheet(
                        in: window,
                        archiveName: archiveURL.lastPathComponent,
                        isRetry: isRetry,
                        errorMessage: isRetry ? err.message : nil
                    )
                else {
                    return .failure(err)
                }
                guard !Task.isCancelled else { return .failure(err) }
                currentPassword = entered
                passwordStore.setPassword(entered, for: archiveURL, sessionID: passwordSessionID)
            }
        }
        return .failure(FileOpError(message: "操作已取消"))
    }

    private func cancelReadOnlyTasks() {
        loadTask?.cancel()
        loadTask = nil
        loadGeneration &+= 1
        isLoadingEntries = false
        previewTask?.cancel()
        previewTask = nil
        previewGeneration &+= 1
        if !isExtracting && !isTesting {
            operationBar.stop(hide: true)
            selectionSummaryLabel.isHidden = false
        }
    }

    public func cancelActiveOperation() {
        if isTesting || testTask != nil {
            testTask?.cancel()
            testTask = nil
            testGeneration &+= 1
            isTesting = false
            let cancelMsg = GotooL10n.text("archive.test.cancelled", defaultValue: "Archive integrity test was cancelled")
            operationBar.stop(hide: true, finalStatus: cancelMsg, priority: .medium)
            selectionSummaryLabel.isHidden = false
            updateActionButtons()
            statsLabel.stringValue = cancelMsg
            return
        }
        if isExtracting || extractTask != nil {
            extractTask?.cancel()
            extractTask = nil
            extractGeneration &+= 1
            isExtracting = false
            let cancelMsg = "已取消提取"
            operationBar.stop(hide: true, finalStatus: cancelMsg, priority: .medium)
            selectionSummaryLabel.isHidden = false
            updateActionButtons()
            statsLabel.stringValue = cancelMsg
            return
        }
        if isLoadingEntries || loadTask != nil {
            loadTask?.cancel()
            loadTask = nil
            loadGeneration &+= 1
            isLoadingEntries = false
            previewTask?.cancel()
            previewTask = nil
            previewGeneration &+= 1
            let cancelMsg = "已取消读取归档"
            operationBar.stop(hide: true, finalStatus: cancelMsg, priority: .medium)
            selectionSummaryLabel.isHidden = false
            updateActionButtons()
            statsLabel.stringValue = cancelMsg
            showPreviewMessage(cancelMsg)
        }
    }

    public func loadArchive() {
        loadTask?.cancel()
        loadTask = nil
        previewTask?.cancel()
        previewTask = nil
        previewGeneration &+= 1

        loadGeneration &+= 1
        let generation = loadGeneration
        isLoadingEntries = true
        pendingSelectEntryName = nil
        allEntries = []
        displayedEntries = []
        currentDirPath = ""
        upBtn.isEnabled = false
        pathLabel.stringValue = archiveURL.lastPathComponent
        statsLabel.stringValue = "正在读取归档目录…"
        tableView.reloadData()
        updateActionButtons()
        showPreviewMessage("正在读取归档目录…")
        selectionSummaryLabel.isHidden = true
        operationBar.startIndeterminate(status: "正在读取归档目录…")

        let url = archiveURL
        loadTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.runWithArchivePassword { password in
                await ArchiveBrowseService.listEntriesAsync(in: url, password: password)
            }
            guard !Task.isCancelled, self.loadGeneration == generation else { return }
            self.isLoadingEntries = false
            self.loadTask = nil
            switch result {
            case .success(let list):
                self.allEntries = list
                self.currentDirPath = ""
                self.reloadDisplayedEntries()
                if !self.isExtracting {
                    self.operationBar.stop(hide: true, finalStatus: self.statsLabel.stringValue, priority: .medium)
                    self.selectionSummaryLabel.isHidden = false
                }
                if let pending = self.pendingSelectEntryName {
                    self.pendingSelectEntryName = nil
                    _ = self.selectEntry(named: pending)
                }
            case .failure(let err):
                self.allEntries = []
                self.displayedEntries = []
                self.pendingSelectEntryName = nil
                self.tableView.reloadData()
                self.updateActionButtons()
                self.statsLabel.stringValue = err.message
                self.showPreviewMessage(err.message)
                if !self.isExtracting {
                    self.operationBar.stop(hide: true, finalStatus: err.message, priority: .high)
                    self.selectionSummaryLabel.isHidden = false
                }
            }
        }
    }

    @discardableResult
    public func selectEntry(named name: String) -> Bool {
        if let idx = displayedEntries.firstIndex(where: { $0.name == name }) {
            pendingSelectEntryName = nil
            tableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
            tableView.scrollRowToVisible(idx)
            updatePreviewForSelection()
            return true
        }
        if isLoadingEntries {
            pendingSelectEntryName = name
        }
        return false
    }

    private func reloadDisplayedEntries() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            displayedEntries = ArchiveBrowseService.children(of: currentDirPath, in: allEntries)
        } else {
            displayedEntries =
                allEntries
                .filter { $0.path.localizedCaseInsensitiveContains(trimmed) }
                .sorted { lhs, rhs in
                    if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                    return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
                }
        }
        upBtn.isEnabled = !currentDirPath.isEmpty && trimmed.isEmpty
        pathLabel.stringValue =
            currentDirPath.isEmpty
            ? archiveURL.lastPathComponent
            : "\(archiveURL.lastPathComponent) / \(currentDirPath)"

        let fileCount = allEntries.filter { !$0.isDirectory }.count
        let totalBytes = allEntries.filter { !$0.isDirectory }.reduce(Int64(0)) { $0 + $1.uncompressedSize }
        let formatted = FileSizeFormatter.formatCompact(totalBytes)
        let statsText =
            trimmed.isEmpty
            ? "共 \(fileCount) 个文件 · 未压缩 \(formatted)"
            : "匹配 \(displayedEntries.count) 项"
        statsLabel.stringValue = statsText
        if !trimmed.isEmpty {
            announcementService.announce(
                statsText,
                priority: .medium,
                channel: .fileTools,
                element: window
            )
        }

        tableView.reloadData()
        updateActionButtons()
        updatePreviewForSelection()
    }

    public func applyTextScale() {
        pathLabel.font = DesignTokens.fontSection(12.5)
        statsLabel.font = DesignTokens.fontSmall(11)
        previewTitleLabel.font = DesignTokens.fontMedium(12.5)
        previewTextLabel.font = DesignTokens.fontMonospace(11.5)
        selectionSummaryLabel.font = DesignTokens.fontSmall(11.5)
        upBtn.font = DesignTokens.fontMedium(11)
        testIntegrityBtn.font = DesignTokens.fontMedium(11)
        extractPrimaryBtn.font = DesignTokens.fontMedium(11)
        extractToBtn.font = DesignTokens.fontMedium(11)
        searchField.applyTextScale()
        searchFieldHeightConstraint?.constant = searchField.intrinsicContentSize.height
        operationBar.applyTextScale()
        operationBarMinHeightConstraint?.constant = operationBar.preferredHeight()
        updateAdaptiveLayoutConstraints()
        tableView.rowHeight = DesignTokens.scaledRowHeight(36)
        if tableView.numberOfRows > 0 {
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<tableView.numberOfRows))
        }
        window?.contentView?.needsLayout = true
        tableView.reloadData()
    }

    private func updateAdaptiveLayoutConstraints() {
        let useWrappedLayout = DesignTokens.activeTextScale >= 1.5
        if useWrappedLayout {
            NSLayoutConstraint.deactivate(standardLayoutConstraints)
            NSLayoutConstraint.activate(wrappedLayoutConstraints)
        } else {
            NSLayoutConstraint.deactivate(wrappedLayoutConstraints)
            NSLayoutConstraint.activate(standardLayoutConstraints)
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        pathLabel.textColor = theme.inkPrimary
        statsLabel.textColor = theme.inkTertiary
        previewTitleLabel.textColor = theme.inkPrimary
        previewTextLabel.textColor = theme.inkPrimary
        selectionSummaryLabel.textColor = theme.inkTertiary
        dividerLine.lineColor = theme.hairline
        previewHeaderDivider.lineColor = theme.hairline.scalingAlpha(by: 0.7)
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        searchField.applyTheme()
        operationBar.applyTheme()
        mainCard.needsDisplay = true
        upBtn.needsDisplay = true
        testIntegrityBtn.needsDisplay = true
        extractPrimaryBtn.needsDisplay = true
        extractToBtn.needsDisplay = true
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

        upBtn.controlSize = .small
        upBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        upBtn.target = self
        upBtn.action = #selector(goUpClicked)

        pathLabel.font = DesignTokens.fontSection(12.5)
        pathLabel.textColor = theme.inkPrimary
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        statsLabel.font = DesignTokens.fontSmall(11)
        statsLabel.textColor = theme.inkTertiary
        statsLabel.lineBreakMode = .byTruncatingTail
        statsLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        searchField.placeholderString = "过滤归档内文件…"
        searchField.setAccessibilityLabel(
            GotooL10n.text("sidebar.search.accessibilityLabel", defaultValue: "Search Files")
        )
        searchField.onTextChanged = { [weak self] q in
            self?.searchQuery = q
            self?.reloadDisplayedEntries()
        }
        searchField.onCommandSelector = { [weak self] selector in
            guard let self, selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            if !self.searchField.stringValue.isEmpty {
                self.searchField.stringValue = ""
                self.searchQuery = ""
                self.reloadDisplayedEntries()
                return true
            }
            self.cancelOperation(nil)
            return true
        }

        mainCard.showsShadow = false
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)

        for v: NSView in [
            upBtn, pathLabel, statsLabel, searchField, mainCard, footerDivider, selectionSummaryLabel, testIntegrityBtn, extractToBtn, extractPrimaryBtn,
        ] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("archive"))
        col.width = 480
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.style = .plain
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        DesignTokens.configureScaledRowHeight(36, for: tableView)
        tableView.allowsMultipleSelection = true
        tableView.dataSource = self
        tableView.delegate = self
        GotooAccessibilityHelpers.labelTable(tableView, label: "归档内容列表")
        tableView.target = self
        tableView.doubleAction = #selector(rowDoubleClicked)
        tableView.onOpenSelectedDirectory = { [weak self] in
            self?.openSelectedDirectory()
        }
        tableView.onNavigateUp = { [weak self] in
            self?.goUpClicked()
        }

        let tableScroll = GotooScrollView(frame: .zero)
        tableScroll.documentView = tableView
        tableScroll.hasVerticalScroller = true
        tableScroll.drawsBackground = false
        tableScroll.borderType = .noBorder

        previewTitleLabel.font = DesignTokens.fontMedium(12.5)
        previewTitleLabel.textColor = theme.inkPrimary
        previewTitleLabel.lineBreakMode = .byTruncatingMiddle
        previewTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previewHeaderDivider.lineColor = theme.hairline.scalingAlpha(by: 0.7)

        previewTextLabel.isSelectable = true
        previewTextLabel.font = DesignTokens.fontMonospace(11.5)
        previewTextLabel.textColor = theme.inkPrimary
        previewTextLabel.lineBreakMode = .byWordWrapping
        previewTextLabel.translatesAutoresizingMaskIntoConstraints = false

        selectionSummaryLabel.font = DesignTokens.fontSmall(11.5)
        selectionSummaryLabel.textColor = theme.inkTertiary
        selectionSummaryLabel.lineBreakMode = .byTruncatingTail
        selectionSummaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        previewDocView.translatesAutoresizingMaskIntoConstraints = false
        previewDocView.addSubview(previewTextLabel)
        NSLayoutConstraint.activate([
            previewTextLabel.topAnchor.constraint(equalTo: previewDocView.topAnchor, constant: 2),
            previewTextLabel.leadingAnchor.constraint(equalTo: previewDocView.leadingAnchor, constant: 2),
            previewTextLabel.trailingAnchor.constraint(equalTo: previewDocView.trailingAnchor, constant: -2),
            previewTextLabel.bottomAnchor.constraint(lessThanOrEqualTo: previewDocView.bottomAnchor, constant: -4),
        ])

        previewTextScroll.documentView = previewDocView
        previewTextScroll.hasVerticalScroller = true
        previewTextScroll.drawsBackground = false
        previewTextScroll.borderType = .noBorder
        previewTextContainer.setAccessibilityLabel(
            GotooL10n.text("markdown.mode.preview", defaultValue: "Preview")
        )
        NSLayoutConstraint.activate([
            previewDocView.widthAnchor.constraint(equalTo: previewTextScroll.contentView.widthAnchor)
        ])

        previewImageView.imageScaling = .scaleProportionallyDown
        previewImageView.isHidden = true

        let mc = mainCard.contentContainer
        for v: NSView in [tableScroll, dividerLine, previewTitleLabel, previewHeaderDivider, previewTextContainer, previewImageView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            mc.addSubview(v)
        }

        testIntegrityBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        testIntegrityBtn.toolTip = GotooL10n.text("archiveInspector.testIntegrity.tooltip", defaultValue: "Test Archive Integrity")
        testIntegrityBtn.target = self
        testIntegrityBtn.action = #selector(testIntegrityClicked)
        extractPrimaryBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        extractPrimaryBtn.target = self
        extractPrimaryBtn.action = #selector(extractPrimaryClicked)
        extractToBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        extractToBtn.target = self
        extractToBtn.action = #selector(extractSelectedTo)

        operationBar.announcementService = announcementService
        operationBar.announcementChannel = .fileTools
        operationBar.announcementElementProvider = { [weak self] in self?.window }
        operationBar.onCancel = { [weak self] in
            self?.cancelActiveOperation()
        }
        operationBar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(operationBar)

        let operationBarMinH = operationBar.heightAnchor.constraint(greaterThanOrEqualToConstant: operationBar.preferredHeight())
        operationBarMinHeightConstraint = operationBarMinH

        let searchFieldHeight = searchField.heightAnchor.constraint(equalToConstant: searchField.intrinsicContentSize.height)
        searchFieldHeightConstraint = searchFieldHeight

        let upBtnTopPreferred = upBtn.topAnchor.constraint(equalTo: root.topAnchor, constant: 12)
        upBtnTopPreferred.priority = .defaultHigh

        let standardSearchWidthPreferred = searchField.widthAnchor.constraint(equalToConstant: 230)
        standardSearchWidthPreferred.priority = .defaultHigh

        let standardMainCardTopPreferred = mainCard.topAnchor.constraint(equalTo: upBtn.bottomAnchor, constant: 12)
        standardMainCardTopPreferred.priority = .defaultHigh

        let wrappedSearchTopPreferred = searchField.topAnchor.constraint(equalTo: statsLabel.bottomAnchor, constant: 6)
        wrappedSearchTopPreferred.priority = .defaultHigh

        let wrappedExtractTopPreferred = extractPrimaryBtn.topAnchor.constraint(equalTo: selectionSummaryLabel.bottomAnchor, constant: 8)
        wrappedExtractTopPreferred.priority = .defaultHigh

        NSLayoutConstraint.activate([
            upBtnTopPreferred,
            upBtn.topAnchor.constraint(greaterThanOrEqualTo: root.topAnchor, constant: 12),
            upBtn.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),

            pathLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            pathLabel.leadingAnchor.constraint(equalTo: upBtn.trailingAnchor, constant: 10),

            statsLabel.topAnchor.constraint(equalTo: pathLabel.bottomAnchor, constant: 1),
            statsLabel.leadingAnchor.constraint(equalTo: pathLabel.leadingAnchor),

            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            searchFieldHeight,

            mainCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            mainCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            mainCard.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -12),

            footerDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerDivider.heightAnchor.constraint(equalToConstant: 0.5),

            tableScroll.topAnchor.constraint(equalTo: mc.topAnchor, constant: 4),
            tableScroll.leadingAnchor.constraint(equalTo: mc.leadingAnchor, constant: 2),
            tableScroll.bottomAnchor.constraint(equalTo: mc.bottomAnchor, constant: -4),

            dividerLine.topAnchor.constraint(equalTo: mc.topAnchor),
            dividerLine.bottomAnchor.constraint(equalTo: mc.bottomAnchor),
            dividerLine.leadingAnchor.constraint(equalTo: tableScroll.trailingAnchor),
            dividerLine.widthAnchor.constraint(equalToConstant: 0.5),

            previewTitleLabel.topAnchor.constraint(equalTo: mc.topAnchor, constant: 12),
            previewTitleLabel.leadingAnchor.constraint(equalTo: dividerLine.trailingAnchor, constant: 14),
            previewTitleLabel.trailingAnchor.constraint(equalTo: mc.trailingAnchor, constant: -14),

            previewHeaderDivider.topAnchor.constraint(equalTo: previewTitleLabel.bottomAnchor, constant: 8),
            previewHeaderDivider.leadingAnchor.constraint(equalTo: dividerLine.trailingAnchor),
            previewHeaderDivider.trailingAnchor.constraint(equalTo: mc.trailingAnchor),
            previewHeaderDivider.heightAnchor.constraint(equalToConstant: 0.5),

            previewTextContainer.topAnchor.constraint(equalTo: previewHeaderDivider.bottomAnchor, constant: 6),
            previewTextContainer.leadingAnchor.constraint(equalTo: dividerLine.trailingAnchor, constant: 10),
            previewTextContainer.trailingAnchor.constraint(equalTo: mc.trailingAnchor, constant: -10),
            previewTextContainer.bottomAnchor.constraint(equalTo: mc.bottomAnchor, constant: -8),

            previewImageView.topAnchor.constraint(equalTo: previewHeaderDivider.bottomAnchor, constant: 10),
            previewImageView.leadingAnchor.constraint(equalTo: dividerLine.trailingAnchor, constant: 14),
            previewImageView.trailingAnchor.constraint(equalTo: mc.trailingAnchor, constant: -14),
            previewImageView.bottomAnchor.constraint(equalTo: mc.bottomAnchor, constant: -14),

            selectionSummaryLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),

            operationBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            operationBarMinH,

            extractPrimaryBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            extractPrimaryBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            extractToBtn.centerYAnchor.constraint(equalTo: extractPrimaryBtn.centerYAnchor),
            extractToBtn.trailingAnchor.constraint(equalTo: extractPrimaryBtn.leadingAnchor, constant: -8),

            testIntegrityBtn.centerYAnchor.constraint(equalTo: extractPrimaryBtn.centerYAnchor),
            testIntegrityBtn.trailingAnchor.constraint(equalTo: extractToBtn.leadingAnchor, constant: -8),
            testIntegrityBtn.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 16),
        ])

        standardLayoutConstraints = [
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: searchField.leadingAnchor, constant: -12),
            statsLabel.trailingAnchor.constraint(lessThanOrEqualTo: searchField.leadingAnchor, constant: -12),

            searchField.centerYAnchor.constraint(equalTo: upBtn.centerYAnchor),
            searchField.topAnchor.constraint(greaterThanOrEqualTo: root.topAnchor, constant: 10),
            searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
            standardSearchWidthPreferred,
            searchField.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, multiplier: 0.36),

            standardMainCardTopPreferred,
            mainCard.topAnchor.constraint(greaterThanOrEqualTo: upBtn.bottomAnchor, constant: 12),
            mainCard.topAnchor.constraint(greaterThanOrEqualTo: statsLabel.bottomAnchor, constant: 10),
            mainCard.topAnchor.constraint(greaterThanOrEqualTo: searchField.bottomAnchor, constant: 10),

            tableScroll.widthAnchor.constraint(equalTo: mc.widthAnchor, multiplier: 0.61),

            footerDivider.bottomAnchor.constraint(equalTo: extractPrimaryBtn.topAnchor, constant: -12),
            selectionSummaryLabel.centerYAnchor.constraint(equalTo: extractPrimaryBtn.centerYAnchor),
            selectionSummaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: testIntegrityBtn.leadingAnchor, constant: -12),
            operationBar.centerYAnchor.constraint(equalTo: extractPrimaryBtn.centerYAnchor),
            operationBar.trailingAnchor.constraint(lessThanOrEqualTo: testIntegrityBtn.leadingAnchor, constant: -12),
        ]

        wrappedLayoutConstraints = [
            pathLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
            statsLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),

            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            wrappedSearchTopPreferred,
            searchField.topAnchor.constraint(greaterThanOrEqualTo: upBtn.bottomAnchor, constant: 8),
            searchField.topAnchor.constraint(greaterThanOrEqualTo: statsLabel.bottomAnchor, constant: 6),

            mainCard.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),

            tableScroll.widthAnchor.constraint(equalTo: mc.widthAnchor, multiplier: 0.54),

            selectionSummaryLabel.topAnchor.constraint(equalTo: footerDivider.bottomAnchor, constant: 8),
            selectionSummaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
            operationBar.topAnchor.constraint(equalTo: footerDivider.bottomAnchor, constant: 6),
            operationBar.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),

            wrappedExtractTopPreferred,
            extractPrimaryBtn.topAnchor.constraint(greaterThanOrEqualTo: selectionSummaryLabel.bottomAnchor, constant: 8),
            extractPrimaryBtn.topAnchor.constraint(greaterThanOrEqualTo: operationBar.bottomAnchor, constant: 8),
        ]

        updateAdaptiveLayoutConstraints()
    }

    private func selectedArchiveEntries() -> [ArchiveEntry] {
        tableView.selectedRowIndexes.compactMap { displayedEntries[safe: $0] }
    }

    private func updateActionButtons() {
        let selCount = tableView.selectedRowIndexes.count
        let hasSel = selCount > 0
        if hasSel {
            extractPrimaryBtn.title = "解压所选 (\(selCount))"
            extractPrimaryBtn.symbolName = "tray.and.arrow.down"
        } else {
            extractPrimaryBtn.title = "全部解压"
            extractPrimaryBtn.symbolName = "archivebox"
        }
        extractPrimaryBtn.invalidateIntrinsicContentSize()
        let busy = isExtracting || isTesting
        extractPrimaryBtn.isEnabled = hasSel ? !busy : !isTesting
        extractToBtn.isEnabled = hasSel && !busy
        testIntegrityBtn.isEnabled = !busy
        selectionSummaryLabel.stringValue =
            hasSel
            ? "已选 \(selCount) 项 · 共 \(displayedEntries.count) 项"
            : "当前目录 \(displayedEntries.count) 项"
    }

    private func updatePreviewForSelection() {
        previewTask?.cancel()
        previewTask = nil
        previewGeneration &+= 1
        let generation = previewGeneration

        let sel = selectedArchiveEntries()
        guard let first = sel.first else {
            showPreviewMessage("单击文件即可免解压预览文本或图片，双击文件夹可深入浏览层级目录。")
            return
        }
        previewTitleLabel.stringValue = first.name
        if first.isDirectory {
            let childCount = ArchiveBrowseService.children(of: first.path, in: allEntries).count
            showPreviewMessage("虚拟文件夹：\(first.path)\n包含 \(childCount) 个直接子项目。")
            return
        }

        let entryPath = first.path
        let entryName = first.name
        let entrySize = first.uncompressedSize
        let entryModifiedText = first.modifiedText
        let ext = (entryName as NSString).pathExtension.lowercased()
        let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "tif"]
        let url = archiveURL

        showPreviewMessage("正在加载预览…")
        previewTask = Task { [weak self] in
            guard let self else { return }
            let previewResult = await self.runWithArchivePassword { password in
                await ArchiveBrowseService.previewDataResultAsync(
                    for: entryPath,
                    in: url,
                    maxBytes: 512 * 1024,
                    password: password
                )
            }
            guard !Task.isCancelled,
                self.previewGeneration == generation,
                self.selectedArchiveEntries().first?.path == entryPath
            else {
                return
            }
            self.previewTask = nil
            let data: Data
            switch previewResult {
            case .success(let previewData):
                data = previewData
            case .failure(let err):
                self.showPreviewMessage(err.message)
                self.announcementService.announce(
                    err.message,
                    priority: .high,
                    channel: .fileTools,
                    element: self.window
                )
                return
            }

            if imageExts.contains(ext), let img = NSImage(data: data) {
                self.previewImageView.image = img
                let previewLabel = GotooL10n.text("markdown.mode.preview", defaultValue: "Preview")
                self.previewImageView.setAccessibilityLabel("\(previewLabel): \(entryName)")
                self.previewImageView.isHidden = false
                let wasVisible = !self.previewTextContainer.isHidden
                self.previewTextContainer.isHidden = true
                self.previewTextScroll.isHidden = true
                if wasVisible {
                    self.rebuildKeyViewLoopPreservingFirstResponder(fallbackFirstResponder: self.tableView)
                }
                return
            }

            self.previewImageView.setAccessibilityLabel(nil)
            self.previewImageView.isHidden = true
            let wasHidden = self.previewTextContainer.isHidden
            self.previewTextContainer.isHidden = false
            self.previewTextScroll.isHidden = false
            if wasHidden {
                self.rebuildKeyViewLoopPreservingFirstResponder(fallbackFirstResponder: self.tableView)
            }
            let isBinaryZero = data.prefix(2048).contains(0)
            if !isBinaryZero, let txt = String(data: data, encoding: .utf8) {
                let truncated = data.count >= 512 * 1024 ? "\n\n…（仅显示前 512 KB 预览）" : ""
                self.showPreviewMessage(txt + truncated)
            } else {
                let sizeStr = FileSizeFormatter.formatSystem(entrySize)
                self.showPreviewMessage("二进制文件（\(ext.isEmpty ? "未知类型" : ext.uppercased())）\n大小：\(sizeStr)\n修改时间：\(entryModifiedText)\n路径：\(entryPath)")
            }
        }
    }

    private func showPreviewMessage(_ text: String) {
        previewImageView.setAccessibilityLabel(nil)
        previewImageView.isHidden = true
        let wasHidden = previewTextContainer.isHidden
        previewTextContainer.isHidden = false
        previewTextScroll.isHidden = false
        previewTextLabel.stringValue = text
        if wasHidden {
            rebuildKeyViewLoopPreservingFirstResponder(fallbackFirstResponder: tableView)
        }
    }

    private func announceCurrentDirectory() {
        let message = "\(pathLabel.stringValue)，共 \(displayedEntries.count) 项"
        announcementService.announce(
            message,
            priority: .medium,
            channel: .fileTools,
            element: window
        )
    }

    @objc private func goUpClicked() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !currentDirPath.isEmpty, trimmed.isEmpty else { return }
        let parent = (currentDirPath as NSString).deletingLastPathComponent
        currentDirPath = (parent == "." || parent == currentDirPath) ? "" : parent
        reloadDisplayedEntries()
        announceCurrentDirectory()
    }

    private func enterDirectory(at row: Int) {
        guard let entry = displayedEntries[safe: row], entry.isDirectory else { return }
        searchQuery = ""
        searchField.stringValue = ""
        currentDirPath = entry.path
        reloadDisplayedEntries()
        announceCurrentDirectory()
    }

    private func openSelectedDirectory() {
        let selected = tableView.selectedRowIndexes
        guard selected.count == 1, let row = selected.first else { return }
        enterDirectory(at: row)
    }

    @objc private func rowDoubleClicked() {
        enterDirectory(at: tableView.clickedRow)
    }

    @objc private func testIntegrityClicked() {
        guard !isTesting && !isExtracting else { return }
        testGeneration &+= 1
        let generation = testGeneration
        isTesting = true
        updateActionButtons()
        let testingStatus = GotooL10n.text("archiveInspector.testingIntegrity", defaultValue: "Testing archive integrity…")
        statsLabel.stringValue = testingStatus
        selectionSummaryLabel.isHidden = true
        operationBar.startIndeterminate(status: testingStatus)

        let url = archiveURL
        testTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.runWithArchivePassword { password in
                await ArchiveBrowseService.testArchiveAsync(at: url, password: password)
            }
            guard !Task.isCancelled, self.testGeneration == generation else { return }
            self.isTesting = false
            self.testTask = nil
            self.selectionSummaryLabel.isHidden = false
            self.updateActionButtons()
            switch result {
            case .success:
                let msg = String(
                    format: GotooL10n.text("archive.test.passedSingle", defaultValue: "Archive integrity OK: %@"),
                    url.lastPathComponent
                )
                self.statsLabel.stringValue = msg
                self.operationBar.stop(hide: true, finalStatus: msg, priority: .medium)
            case .failure(let err):
                self.statsLabel.stringValue = err.message
                self.operationBar.stop(hide: true, finalStatus: err.message, priority: .high)
            }
        }
    }

    @objc private func extractPrimaryClicked() {
        if selectedArchiveEntries().isEmpty {
            extractAllHere()
        } else {
            extractSelectedHere()
        }
    }

    @objc private func extractSelectedHere() {
        let dest = archiveURL.deletingLastPathComponent()
        performSelectiveExtract(to: dest)
    }

    @objc private func extractSelectedTo() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = archiveURL.deletingLastPathComponent()
        panel.prompt = "提取到此处"
        panel.message = "选择所选归档条目的提取目标目录"
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let dest = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            self.performSelectiveExtract(to: dest)
        }
    }

    private func performSelectiveExtract(to destination: URL) {
        guard !isExtracting else { return }
        let paths = selectedArchiveEntries().map(\.path)
        guard !paths.isEmpty else { return }
        extractGeneration &+= 1
        let generation = extractGeneration
        isExtracting = true
        updateActionButtons()
        statsLabel.stringValue = "正在提取 \(paths.count) 项至 \(destination.lastPathComponent)…"
        selectionSummaryLabel.isHidden = true
        operationBar.startIndeterminate(status: "正在提取 \(paths.count) 项…")

        let url = archiveURL
        extractTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.runWithArchivePassword { password in
                await ArchiveBrowseService.extractSelectedAsync(
                    paths,
                    from: url,
                    to: destination,
                    password: password
                )
            }
            guard !Task.isCancelled, self.extractGeneration == generation else { return }
            self.isExtracting = false
            self.extractTask = nil
            self.selectionSummaryLabel.isHidden = false
            self.updateActionButtons()
            switch result {
            case .success(let count):
                let msg = "已按需提取 \(count) 项至 \(destination.lastPathComponent)"
                self.statsLabel.stringValue = msg
                self.operationBar.stop(hide: true, finalStatus: msg, priority: .medium)
                self.onExtracted?(msg)
            case .failure(let err):
                self.statsLabel.stringValue = err.message
                self.operationBar.stop(hide: true, finalStatus: err.message, priority: .high)
            }
        }
    }

    @objc private func extractAllHere() {
        let targetArchiveURL = archiveURL
        let entry = FileService.makeEntry(for: targetArchiveURL)
        let dest = targetArchiveURL.deletingLastPathComponent()
        let storedPassword = passwordStore.password(for: targetArchiveURL, sessionID: passwordSessionID)
        if storedPassword == nil && ArchiveBrowseService.archiveKind(for: targetArchiveURL) == .zip {
            extractAllTask?.cancel()
            extractAllGeneration &+= 1
            let generation = extractAllGeneration
            extractAllTask = Task { @MainActor [weak self] in
                let isEncrypted = await BlockingIOExecutor.run(qos: .userInitiated) {
                    ArchiveBrowseService.zipContainsEncryptedEntries(at: targetArchiveURL)
                }
                guard let self, !Task.isCancelled, self.extractAllGeneration == generation else { return }
                defer {
                    if self.extractAllGeneration == generation {
                        self.extractAllTask = nil
                    }
                }
                let password: String?
                if isEncrypted {
                    guard
                        let entered = await ArchivePasswordPromptSheetController.presentSheet(
                            in: self.window,
                            archiveName: targetArchiveURL.lastPathComponent,
                            isRetry: false
                        )
                    else {
                        return
                    }
                    guard !Task.isCancelled, self.extractAllGeneration == generation else { return }
                    self.passwordStore.setPassword(entered, for: targetArchiveURL, sessionID: self.passwordSessionID)
                    password = entered
                } else {
                    password = nil
                }
                TaskQueue.shared.enqueue([entry], kind: .extract, destination: dest, password: password)
                let msg = "已将全量解压加入任务队列"
                self.statsLabel.stringValue = msg
                self.announcementService.announce(
                    msg,
                    priority: .medium,
                    channel: .fileTools,
                    element: self.window
                )
                self.onExtracted?(msg)
            }
            return
        }
        TaskQueue.shared.enqueue([entry], kind: .extract, destination: dest, password: storedPassword)
        let msg = "已将全量解压加入任务队列"
        statsLabel.stringValue = msg
        announcementService.announce(
            msg,
            priority: .medium,
            channel: .fileTools,
            element: window
        )
        onExtracted?(msg)
    }

    // MARK: - Testing Hooks

    internal var isLoadingForTesting: Bool { isLoadingEntries }
    internal var isExtractingForTesting: Bool { isExtracting }
    internal var isTestingForTesting: Bool { isTesting }
    internal var hasStoredPasswordForTesting: Bool {
        passwordStore.password(for: archiveURL, sessionID: passwordSessionID) != nil
    }
    internal var operationBarForTesting: ToolOperationBar { operationBar }
    internal var hasActiveExtractTaskForTesting: Bool { extractTask != nil }
    internal var hasActiveLoadTaskForTesting: Bool { loadTask != nil }
    internal var displayedEntryNamesForTesting: [String] { displayedEntries.map(\.name) }
    internal var statsTextForTesting: String { statsLabel.stringValue }
    internal var previewTextForTesting: String { previewTextLabel.stringValue }
    internal var isExtractPrimaryEnabledForTesting: Bool { extractPrimaryBtn.isEnabled }
    internal var isExtractToEnabledForTesting: Bool { extractToBtn.isEnabled }
    internal var tableViewForTesting: NSTableView { tableView }
    internal var currentDirPathForTesting: String { currentDirPath }
    internal var pathLabelForTesting: NSTextField { pathLabel }
    internal var statsLabelForTesting: NSTextField { statsLabel }
    internal var previewTitleLabelForTesting: NSTextField { previewTitleLabel }
    internal var previewTextLabelForTesting: NSTextField { previewTextLabel }
    internal var selectionSummaryLabelForTesting: NSTextField { selectionSummaryLabel }
    internal var upButtonForTesting: GotooPillButton { upBtn }
    internal var testIntegrityButtonForTesting: GotooPillButton { testIntegrityBtn }
    internal var extractPrimaryButtonForTesting: GotooPillButton { extractPrimaryBtn }
    internal var extractToButtonForTesting: GotooPillButton { extractToBtn }
    internal var searchFieldForTesting: GotooCapsuleSearchField { searchField }
    internal var searchFieldHeightConstraintForTesting: NSLayoutConstraint? { searchFieldHeightConstraint }
    internal var mainCardForTesting: GotooCardView { mainCard }
    internal var previewImageViewForTesting: NSImageView { previewImageView }
    internal var previewTextContainerForTesting: GotooFocusableScrollContainer { previewTextContainer }
    internal var previewTextScrollForTesting: GotooScrollView { previewTextScroll }

    internal func setSearchQueryForTesting(_ query: String) {
        searchQuery = query
        searchField.stringValue = query
        reloadDisplayedEntries()
    }

    internal func triggerTestIntegrityForTesting() {
        testIntegrityClicked()
    }

    internal func waitForTestForTesting() async {
        await testTask?.value
    }

    internal func triggerExtractAllHereForTesting() {
        extractAllHere()
    }

    internal func performSelectiveExtractForTesting(to destination: URL) {
        performSelectiveExtract(to: destination)
    }

    internal func extractAllHereForTesting() {
        extractAllHere()
    }

    internal func waitForLoadForTesting() async {
        await loadTask?.value
    }

    internal func waitForPreviewForTesting() async {
        await previewTask?.value
    }

    internal func waitForExtractForTesting() async {
        await extractTask?.value
    }

    internal func waitForExtractAllForTesting() async {
        await extractAllTask?.value
    }
}

extension ArchiveInspectorWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int { displayedEntries.count }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ArchiveRowView()
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let entry = displayedEntries[safe: row] else { return nil }
        let cell = Reuse.cell(tableView, ArchiveRowCell.self)
        cell.configure(
            entry: entry, showFullPath: !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, isSelected: tableView.isRowSelected(row))
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        let showFull = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        tableView.enumerateAvailableRowViews { rowView, rowIdx in
            if let cell = rowView.view(atColumn: 0) as? ArchiveRowCell,
                let entry = displayedEntries[safe: rowIdx]
            {
                cell.configure(entry: entry, showFullPath: showFull, isSelected: tableView.isRowSelected(rowIdx))
            }
        }
        updateActionButtons()
        updatePreviewForSelection()
    }
}

@MainActor
private final class ArchiveInspectorTableView: GotooAccessibleTableView {
    var onOpenSelectedDirectory: (() -> Void)?
    var onNavigateUp: (() -> Void)?

    override func handleKeyboardKeyDown(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 36 where mods.isEmpty, 76 where mods.isEmpty:
            onOpenSelectedDirectory?()
            return true
        case 125 where mods == .command:
            onOpenSelectedDirectory?()
            return true
        case 51 where mods.isEmpty:
            onNavigateUp?()
            return true
        case 126 where mods == .command:
            onNavigateUp?()
            return true
        case 53 where mods.isEmpty:
            doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            return true
        default:
            return false
        }
    }
}

@MainActor
private final class ArchiveRowCell: NSTableCellView {
    private let iconView = NSImageView(frame: .zero)
    private let nameLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontBody(12.5), lineBreakMode: .byTruncatingMiddle)
    private let metaLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11), alignment: .right)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityElement(false)
        for v: NSView in [iconView, nameLabel, metaLabel] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let iconSize = DesignTokens.scaledDimension(18)
        let iconX: CGFloat = 10
        let nameX = iconX + iconSize + 6
        let trailingPad: CGFloat = 12
        iconView.frame = NSRect(x: iconX, y: round(((h - iconSize) / 2) * 2) / 2, width: iconSize, height: iconSize)

        let stackVertically = DesignTokens.activeTextScale >= 1.5 && w < DesignTokens.scaledDimension(250)
        if stackVertically {
            let textWidth = max(60, w - nameX - trailingPad)
            let nameHeight = ceil(h * 0.54)
            let metaHeight = max(0, h - nameHeight)
            metaLabel.alignment = .left
            nameLabel.frame = NSRect(x: nameX, y: metaHeight, width: textWidth, height: nameHeight)
            metaLabel.frame = NSRect(x: nameX, y: 0, width: textWidth, height: metaHeight)
        } else {
            let gap: CGFloat = 10
            let maxMetaWidth = max(80, floor((w - nameX - trailingPad - gap) * 0.55))
            let metaWidth = min(DesignTokens.scaledDimension(190), maxMetaWidth)
            metaLabel.alignment = .right
            metaLabel.frame = NSRect(x: w - trailingPad - metaWidth, y: 0, width: metaWidth, height: h)
            nameLabel.frame = NSRect(x: nameX, y: 0, width: max(80, w - nameX - trailingPad - metaWidth - gap), height: h)
        }
    }

    func configure(entry: ArchiveEntry, showFullPath: Bool, isSelected: Bool) {
        let theme = AppState.shared.resolvedTheme
        let sym = entry.isDirectory ? "folder.fill" : "doc.text"
        iconView.setAccessibilityElement(false)
        if let img = NSImage(systemSymbolName: sym, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: DesignTokens.scaledDimension(13), weight: .medium)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            iconView.image = styled
        }
        iconView.contentTintColor = entry.isDirectory ? theme.accent : theme.inkSecondary
        let displayName = showFullPath ? entry.path : entry.name
        nameLabel.font = DesignTokens.fontBody(12.5)
        nameLabel.stringValue = displayName
        nameLabel.textColor = theme.inkPrimary
        metaLabel.font = DesignTokens.fontMonoDigits(11)

        if entry.isDirectory {
            metaLabel.stringValue = "文件夹"
            let folderKind = GotooL10n.text("appUninstall.sheet.badgeFolder", defaultValue: "Folder")
            setAccessibilityLabel("\(folderKind), \(displayName)")
        } else {
            let sz = FileSizeFormatter.formatCompact(entry.uncompressedSize)
            let dateTxt = Self.formatArchiveDate(entry.modifiedText)
            metaLabel.stringValue = dateTxt.isEmpty ? sz : "\(sz) · \(dateTxt)"
            let fileKind = GotooL10n.text("appUninstall.sheet.badgeFile", defaultValue: "File")
            if dateTxt.isEmpty {
                setAccessibilityLabel("\(fileKind), \(displayName), \(sz)")
            } else {
                setAccessibilityLabel("\(fileKind), \(displayName), \(sz), \(dateTxt)")
            }
        }
        metaLabel.textColor = isSelected ? theme.inkSecondary : theme.inkTertiary
        needsLayout = true
    }

    private static let archiveDateInFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d HH:mm"
        return f
    }()

    private static let archiveDateOutFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private static func formatArchiveDate(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let dt = archiveDateInFormatter.date(from: trimmed) {
            return archiveDateOutFormatter.string(from: dt)
        }
        return trimmed
    }
}

@MainActor
private final class ArchiveRowView: GotooAccessibleTableRowView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsSelectionBackground = true
        focusRingCornerRadius = DesignTokens.radiusRow
        focusRingInset = NSSize(width: 6, height: 2)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        drawsSelectionBackground = true
        focusRingCornerRadius = DesignTokens.radiusRow
        focusRingInset = NSSize(width: 6, height: 2)
    }
}
