import AppKit

/// 增强归档浏览器窗口：免全盘解压即浏览 ZIP / TAR / TAR.GZ / TAR.BZ2 / TAR.XZ 虚拟目录树，实时预览文本与图像并支持单选/按需提取。
@MainActor
public final class ArchiveInspectorWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public var onExtracted: ((String) -> Void)?
    public var onArchiveModified: ((URL, String) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            operationBar.announcementService = announcementService
        }
    }

    public let archiveURL: URL
    private var isWritableArchive: Bool { ArchiveBrowseService.isWritableArchive(archiveURL) }
    private let passwordSessionID = UUID()
    private let passwordStore: ArchiveSessionPasswordStore
    private var allEntries: [ArchiveEntry] = []
    private var displayedEntries: [ArchiveEntry] = []
    private var currentDirPath: String = ""
    private var searchQuery: String = ""

    internal enum LoadState: Equatable, Sendable {
        case loading
        case loaded
        case failed(String)
        case cancelled(String)
    }

    internal enum ForegroundOperation: Equatable, Sendable {
        case none
        case loading
        case testing
        case extracting
        case mutating
    }

    private var loadState: LoadState = .loading
    private var activeOperation: ForegroundOperation = .none

    private var isLoadingEntries: Bool { activeOperation == .loading }
    private var isExtracting: Bool { activeOperation == .extracting }
    private var isTesting: Bool { activeOperation == .testing }
    private var isMutating: Bool { activeOperation == .mutating }

    private var loadTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0
    private var pendingSelectEntryName: String?

    private var previewTask: Task<Void, Never>?
    private var previewGeneration: UInt64 = 0

    private var extractTask: Task<Void, Never>?
    private var extractGeneration: UInt64 = 0
    private var extractAllTask: Task<Void, Never>?
    private var extractAllGeneration: UInt64 = 0
    private var testTask: Task<Void, Never>?
    private var testGeneration: UInt64 = 0
    private var mutationTask: Task<Void, Never>?
    private var mutationGeneration: UInt64 = 0

    private let mainCard = GotooCardView(frame: .zero)
    private let upBtn = GotooPillButton(
        title: GotooL10n.text("archiveInspector.up", defaultValue: "Up"),
        symbol: "chevron.up",
        style: .neutral
    )
    private let pathLabel = NSTextField(labelWithString: "")
    private let statsLabel = NSTextField(labelWithString: "")
    private let searchField = GotooCapsuleSearchField(frame: .zero)

    private let editBarContainer = NSView(frame: .zero)
    private let editBarDivider = HairlineView(frame: .zero)
    private let addFilesBtn = GotooPillButton(
        title: GotooL10n.text("archiveInspector.edit.addFiles", defaultValue: "Add Files"),
        symbol: "plus.circle",
        style: .neutral
    )
    private let newFolderBtn = GotooPillButton(
        title: GotooL10n.text("archiveInspector.edit.newFolder", defaultValue: "New Folder"),
        symbol: "folder.badge.plus",
        style: .neutral
    )
    private let renameEntryBtn = GotooPillButton(
        title: GotooL10n.text("archiveInspector.edit.rename", defaultValue: "Rename"),
        symbol: "pencil",
        style: .neutral
    )
    private let deleteEntryBtn = GotooPillButton(
        title: GotooL10n.text("archiveInspector.edit.delete", defaultValue: "Delete"),
        symbol: "trash",
        style: .neutral
    )
    private let editModeStatusLabel = NSTextField(labelWithString: "")

    private let tableView = ArchiveInspectorTableView(frame: .zero)
    private let tableScroll = GotooScrollView(frame: .zero)
    private let inlineStateContainer = NSView(frame: .zero)
    private let inlineStateCard = NSView(frame: .zero)
    private let inlineStateStack = NSStackView(frame: .zero)
    private let inlineStateIconView = NSImageView(frame: .zero)
    private let inlineStateTitleLabel = NSTextField(wrappingLabelWithString: "")
    private let inlineStateMessageLabel = NSTextField(wrappingLabelWithString: "")
    private let retryLoadBtn = GotooPillButton(
        title: GotooL10n.text("archiveInspector.action.retry", defaultValue: "Retry"),
        symbol: "arrow.clockwise",
        style: .accent
    )
    private var inlineStateIconWidthConstraint: NSLayoutConstraint?
    private var inlineStateIconHeightConstraint: NSLayoutConstraint?
    private var searchFieldHeightConstraint: NSLayoutConstraint?
    private var standardLayoutConstraints: [NSLayoutConstraint] = []
    private var wrappedLayoutConstraints: [NSLayoutConstraint] = []
    private let dividerLine = HairlineView(frame: .zero)
    private let previewTitleLabel = NSTextField(
        labelWithString: GotooL10n.text("archiveInspector.preview.selectPrompt", defaultValue: "Select a file to preview")
    )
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
    private let extractPrimaryBtn = GotooPillButton(
        title: GotooL10n.text("archiveInspector.extractAll", defaultValue: "Extract All"),
        symbol: "archivebox",
        style: .accent
    )
    private let extractToBtn = GotooPillButton(
        title: GotooL10n.text("archiveInspector.extractTo", defaultValue: "Extract To…"),
        symbol: "folder.badge.plus",
        style: .neutral
    )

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
        window.title = GotooL10n.format(
            "archiveInspector.windowTitleFormat",
            defaultValue: "Archive Inspector — %@",
            archiveURL.lastPathComponent
        )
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
        if activeOperation == .testing {
            activeOperation = .none
        }
        mutationTask?.cancel()
        mutationTask = nil
        mutationGeneration &+= 1
        if activeOperation == .mutating {
            activeOperation = .none
        }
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
        if activeOperation == .testing {
            activeOperation = .none
        }
        mutationTask?.cancel()
        mutationTask = nil
        mutationGeneration &+= 1
        if activeOperation == .mutating {
            activeOperation = .none
        }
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
        return .failure(
            FileOpError(
                message: GotooL10n.text(
                    "archiveInspector.status.operationCancelled",
                    defaultValue: "Operation was cancelled"
                )
            )
        )
    }

    private func cancelReadOnlyTasks() {
        let wasLoading = activeOperation == .loading || loadTask != nil
        loadTask?.cancel()
        loadTask = nil
        loadGeneration &+= 1
        if activeOperation == .loading {
            activeOperation = .none
        }
        if wasLoading, loadState == .loading {
            loadState = .cancelled(
                GotooL10n.text(
                    "archiveInspector.status.loadCancelled",
                    defaultValue: "Archive loading was cancelled"
                )
            )
        }
        previewTask?.cancel()
        previewTask = nil
        previewGeneration &+= 1
        if activeOperation == .none {
            operationBar.stop(hide: true)
            selectionSummaryLabel.isHidden = false
        }
    }

    public func cancelActiveOperation() {
        switch activeOperation {
        case .none:
            return
        case .mutating:
            mutationTask?.cancel()
            mutationTask = nil
            mutationGeneration &+= 1
            activeOperation = .none
            let cancelMsg = GotooL10n.text("archiveInspector.mutation.cancelled", defaultValue: "Archive modification was cancelled")
            operationBar.stop(hide: true, finalStatus: cancelMsg, priority: .medium)
            selectionSummaryLabel.isHidden = false
            updateActionButtons()
            statsLabel.stringValue = cancelMsg
        case .testing:
            testTask?.cancel()
            testTask = nil
            testGeneration &+= 1
            activeOperation = .none
            let cancelMsg = GotooL10n.text("archive.test.cancelled", defaultValue: "Archive integrity test was cancelled")
            operationBar.stop(hide: true, finalStatus: cancelMsg, priority: .medium)
            selectionSummaryLabel.isHidden = false
            updateActionButtons()
            statsLabel.stringValue = cancelMsg
        case .extracting:
            extractTask?.cancel()
            extractTask = nil
            extractGeneration &+= 1
            activeOperation = .none
            let cancelMsg = GotooL10n.text("archiveInspector.status.extractCancelled", defaultValue: "Extraction was cancelled")
            operationBar.stop(hide: true, finalStatus: cancelMsg, priority: .medium)
            selectionSummaryLabel.isHidden = false
            updateActionButtons()
            statsLabel.stringValue = cancelMsg
        case .loading:
            loadTask?.cancel()
            loadTask = nil
            loadGeneration &+= 1
            previewTask?.cancel()
            previewTask = nil
            previewGeneration &+= 1
            activeOperation = .none
            let cancelMsg = GotooL10n.text("archiveInspector.status.loadCancelled", defaultValue: "Archive loading was cancelled")
            loadState = .cancelled(cancelMsg)
            operationBar.stop(hide: true, finalStatus: cancelMsg, priority: .medium)
            selectionSummaryLabel.isHidden = false
            updateTableEmptyOrRecoveryState()
            updateActionButtons()
            statsLabel.stringValue = cancelMsg
            showPreviewMessage(cancelMsg)
        }
        syncKeyViewLoop()
    }

    public func loadArchive() {
        guard activeOperation == .none || activeOperation == .loading else { return }
        loadTask?.cancel()
        loadTask = nil
        previewTask?.cancel()
        previewTask = nil
        previewGeneration &+= 1

        loadGeneration &+= 1
        let generation = loadGeneration
        loadState = .loading
        activeOperation = .loading
        pendingSelectEntryName = nil
        allEntries = []
        displayedEntries = []
        currentDirPath = ""
        upBtn.isEnabled = false
        pathLabel.stringValue = archiveURL.lastPathComponent
        let loadingStatus = GotooL10n.text("archiveInspector.status.loadingEntries", defaultValue: "Reading archive contents…")
        statsLabel.stringValue = loadingStatus
        tableView.reloadData()
        showPreviewMessage(loadingStatus)
        selectionSummaryLabel.isHidden = true
        operationBar.startIndeterminate(status: loadingStatus)
        updateTableEmptyOrRecoveryState()
        updateActionButtons()
        syncKeyViewLoop()

        let url = archiveURL
        loadTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.runWithArchivePassword { password in
                await ArchiveBrowseService.listEntriesAsync(in: url, password: password)
            }
            guard !Task.isCancelled, self.loadGeneration == generation else { return }
            self.loadTask = nil
            if self.activeOperation == .loading {
                self.activeOperation = .none
            }
            switch result {
            case .success(let list):
                self.loadState = .loaded
                self.allEntries = list
                self.currentDirPath = ""
                self.reloadDisplayedEntries()
                self.updateTableEmptyOrRecoveryState()
                if self.activeOperation == .none {
                    self.operationBar.stop(hide: true, finalStatus: self.statsLabel.stringValue, priority: .medium)
                    self.selectionSummaryLabel.isHidden = false
                }
                if let pending = self.pendingSelectEntryName {
                    self.pendingSelectEntryName = nil
                    _ = self.selectEntry(named: pending)
                }
                self.syncKeyViewLoop()
            case .failure(let err):
                self.loadState = .failed(err.message)
                self.allEntries = []
                self.displayedEntries = []
                self.pendingSelectEntryName = nil
                self.tableView.reloadData()
                self.updateTableEmptyOrRecoveryState()
                self.updateActionButtons()
                self.statsLabel.stringValue = err.message
                self.showPreviewMessage(err.message)
                if self.activeOperation == .none {
                    self.operationBar.stop(hide: true, finalStatus: err.message, priority: .high)
                    self.selectionSummaryLabel.isHidden = false
                }
                self.syncKeyViewLoop()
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
            ? GotooL10n.format(
                "archiveInspector.stats.summaryFormat",
                defaultValue: "%lld files · %@ uncompressed",
                Int64(fileCount),
                formatted
            )
            : GotooL10n.format(
                "archiveInspector.stats.matchCountFormat",
                defaultValue: "%lld matches",
                Int64(displayedEntries.count)
            )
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
        addFilesBtn.font = DesignTokens.fontMedium(11)
        newFolderBtn.font = DesignTokens.fontMedium(11)
        renameEntryBtn.font = DesignTokens.fontMedium(11)
        deleteEntryBtn.font = DesignTokens.fontMedium(11)
        editModeStatusLabel.font = DesignTokens.fontSmall(11)
        updateEditButtonTitlesForTextScale()
        testIntegrityBtn.font = DesignTokens.fontMedium(11)
        extractPrimaryBtn.font = DesignTokens.fontMedium(11)
        extractToBtn.font = DesignTokens.fontMedium(11)
        inlineStateTitleLabel.font = DesignTokens.fontMedium(12.5)
        inlineStateMessageLabel.font = DesignTokens.fontSmall(11)
        retryLoadBtn.font = DesignTokens.fontMedium(11)
        let compactInlineState = DesignTokens.activeTextScale >= 1.5
        inlineStateIconView.isHidden = compactInlineState
        let iconSide = compactInlineState ? 16 : DesignTokens.scaledDimension(20)
        inlineStateIconWidthConstraint?.constant = iconSide
        inlineStateIconHeightConstraint?.constant = iconSide
        inlineStateStack.spacing = compactInlineState ? 4 : 8
        inlineStateMessageLabel.maximumNumberOfLines = compactInlineState ? 2 : 4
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
        editModeStatusLabel.textColor = theme.inkTertiary
        editBarDivider.lineColor = theme.hairline.scalingAlpha(by: 0.7)
        dividerLine.lineColor = theme.hairline
        previewHeaderDivider.lineColor = theme.hairline.scalingAlpha(by: 0.7)
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        searchField.applyTheme()
        operationBar.applyTheme()
        mainCard.needsDisplay = true
        upBtn.needsDisplay = true
        addFilesBtn.needsDisplay = true
        newFolderBtn.needsDisplay = true
        renameEntryBtn.needsDisplay = true
        deleteEntryBtn.needsDisplay = true
        testIntegrityBtn.needsDisplay = true
        extractPrimaryBtn.needsDisplay = true
        extractToBtn.needsDisplay = true
        retryLoadBtn.needsDisplay = true
        applyInlineStateTheme(theme)
        applyTextScale()
    }

    private func applyInlineStateTheme(_ theme: ResolvedTheme) {
        inlineStateCard.layer?.backgroundColor = theme.surfaceRaised.cgColor
        inlineStateCard.layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        inlineStateCard.layer?.borderColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).cgColor
        inlineStateTitleLabel.textColor = theme.inkPrimary
        inlineStateMessageLabel.textColor = theme.inkSecondary
        switch loadState {
        case .failed:
            inlineStateIconView.contentTintColor = theme.danger
        case .cancelled:
            inlineStateIconView.contentTintColor = theme.inkSecondary
        case .loading, .loaded:
            inlineStateIconView.contentTintColor = theme.inkTertiary
        }
    }

    private func updateTableEmptyOrRecoveryState() {
        let wasContainerHidden = inlineStateContainer.isHidden
        let wasRetryHidden = retryLoadBtn.isHidden
        let wasTableHidden = tableScroll.isHidden
        let theme = AppState.shared.resolvedTheme

        switch loadState {
        case .loading:
            tableScroll.isHidden = false
            inlineStateContainer.isHidden = true
            retryLoadBtn.isHidden = true
        case .loaded:
            tableScroll.isHidden = false
            if allEntries.isEmpty {
                inlineStateContainer.isHidden = false
                retryLoadBtn.isHidden = true
                configureInlineStateSymbol("archivebox", tint: theme.inkTertiary)
                inlineStateTitleLabel.stringValue = GotooL10n.text(
                    "archiveInspector.state.emptyTitle",
                    defaultValue: "Archive is Empty"
                )
                inlineStateMessageLabel.stringValue = GotooL10n.text(
                    "archiveInspector.state.emptyMessage",
                    defaultValue: "This archive does not contain any files or folders."
                )
            } else {
                inlineStateContainer.isHidden = true
                retryLoadBtn.isHidden = true
            }
        case .failed(let message):
            tableScroll.isHidden = true
            inlineStateContainer.isHidden = false
            retryLoadBtn.isHidden = false
            retryLoadBtn.isEnabled = true
            retryLoadBtn.title = GotooL10n.text("archiveInspector.action.retry", defaultValue: "Retry")
            retryLoadBtn.setAccessibilityLabel(retryLoadBtn.title)
            retryLoadBtn.invalidateIntrinsicContentSize()
            configureInlineStateSymbol("exclamationmark.triangle", tint: theme.danger)
            inlineStateTitleLabel.stringValue = GotooL10n.text(
                "archiveInspector.state.loadFailedTitle",
                defaultValue: "Unable to Load Archive"
            )
            inlineStateMessageLabel.stringValue = message
        case .cancelled(let message):
            tableScroll.isHidden = true
            inlineStateContainer.isHidden = false
            retryLoadBtn.isHidden = false
            retryLoadBtn.isEnabled = true
            retryLoadBtn.title = GotooL10n.text("archiveInspector.action.reload", defaultValue: "Reload")
            retryLoadBtn.setAccessibilityLabel(retryLoadBtn.title)
            retryLoadBtn.invalidateIntrinsicContentSize()
            configureInlineStateSymbol("arrow.clockwise.circle", tint: theme.inkSecondary)
            inlineStateTitleLabel.stringValue = GotooL10n.text(
                "archiveInspector.state.loadCancelledTitle",
                defaultValue: "Archive Loading Cancelled"
            )
            inlineStateMessageLabel.stringValue = message
        }

        if wasContainerHidden != inlineStateContainer.isHidden
            || wasRetryHidden != retryLoadBtn.isHidden
            || wasTableHidden != tableScroll.isHidden
        {
            syncKeyViewLoop()
        }
    }

    private func syncKeyViewLoop() {
        let fallback: NSView = retryLoadBtn.isHidden ? tableView : retryLoadBtn
        rebuildKeyViewLoopPreservingFirstResponder(fallbackFirstResponder: fallback)
    }

    private func configureInlineStateSymbol(_ symbolName: String, tint: NSColor) {
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 18, weight: .medium)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            inlineStateIconView.image = styled
        }
        inlineStateIconView.contentTintColor = tint
    }

    @objc private func retryLoadClicked() {
        loadArchive()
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

        searchField.placeholderString = GotooL10n.text("archiveInspector.search.placeholder", defaultValue: "Filter files in archive…")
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
        GotooAccessibilityHelpers.labelTable(
            tableView,
            label: GotooL10n.text("archiveInspector.table.a11y", defaultValue: "Archive contents list")
        )
        tableView.target = self
        tableView.doubleAction = #selector(rowDoubleClicked)
        tableView.onOpenSelectedDirectory = { [weak self] in
            self?.openSelectedDirectory()
        }
        tableView.onNavigateUp = { [weak self] in
            self?.goUpClicked()
        }
        tableView.onNewFolder = { [weak self] in
            self?.newFolderClicked()
        }
        tableView.onRenameSelection = { [weak self] in
            self?.renameEntryClicked()
        }
        tableView.onDeleteSelection = { [weak self] in
            self?.deleteEntryClicked()
        }
        if isWritableArchive {
            tableView.registerForDraggedTypes([.fileURL])
            tableView.setDraggingSourceOperationMask([], forLocal: true)
        }
        let contextMenu = NSMenu()
        contextMenu.delegate = self
        tableView.menu = contextMenu

        configureEditBar(theme: theme)

        tableScroll.documentView = tableView
        tableScroll.hasVerticalScroller = true
        tableScroll.drawsBackground = false
        tableScroll.borderType = .noBorder

        inlineStateContainer.isHidden = true
        inlineStateCard.wantsLayer = true
        inlineStateCard.layer?.cornerRadius = DesignTokens.radiusPanel
        inlineStateCard.layer?.masksToBounds = true
        inlineStateCard.translatesAutoresizingMaskIntoConstraints = false

        inlineStateIconView.imageScaling = .scaleProportionallyUpOrDown
        inlineStateIconView.setAccessibilityElement(false)
        inlineStateIconView.translatesAutoresizingMaskIntoConstraints = false
        let iconW = inlineStateIconView.widthAnchor.constraint(equalToConstant: 20)
        let iconH = inlineStateIconView.heightAnchor.constraint(equalToConstant: 20)
        inlineStateIconWidthConstraint = iconW
        inlineStateIconHeightConstraint = iconH

        inlineStateTitleLabel.font = DesignTokens.fontMedium(12.5)
        inlineStateTitleLabel.textColor = theme.inkPrimary
        inlineStateTitleLabel.alignment = .center
        inlineStateTitleLabel.lineBreakMode = .byTruncatingTail
        inlineStateTitleLabel.maximumNumberOfLines = 2
        inlineStateTitleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)

        inlineStateMessageLabel.font = DesignTokens.fontSmall(11)
        inlineStateMessageLabel.textColor = theme.inkSecondary
        inlineStateMessageLabel.alignment = .center
        inlineStateMessageLabel.lineBreakMode = .byTruncatingTail
        inlineStateMessageLabel.maximumNumberOfLines = 4
        inlineStateMessageLabel.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        retryLoadBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        retryLoadBtn.setContentCompressionResistancePriority(.required, for: .vertical)
        retryLoadBtn.target = self
        retryLoadBtn.action = #selector(retryLoadClicked)
        retryLoadBtn.isHidden = true

        inlineStateStack.orientation = .vertical
        inlineStateStack.alignment = .centerX
        inlineStateStack.spacing = 8
        inlineStateStack.translatesAutoresizingMaskIntoConstraints = false
        for arranged: NSView in [inlineStateIconView, inlineStateTitleLabel, inlineStateMessageLabel, retryLoadBtn] {
            inlineStateStack.addArrangedSubview(arranged)
        }
        inlineStateCard.addSubview(inlineStateStack)
        inlineStateContainer.addSubview(inlineStateCard)
        NSLayoutConstraint.activate([
            iconW,
            iconH,
            inlineStateStack.topAnchor.constraint(equalTo: inlineStateCard.topAnchor, constant: 12),
            inlineStateStack.bottomAnchor.constraint(equalTo: inlineStateCard.bottomAnchor, constant: -12),
            inlineStateStack.leadingAnchor.constraint(equalTo: inlineStateCard.leadingAnchor, constant: 14),
            inlineStateStack.trailingAnchor.constraint(equalTo: inlineStateCard.trailingAnchor, constant: -14),
            inlineStateTitleLabel.widthAnchor.constraint(lessThanOrEqualTo: inlineStateCard.widthAnchor, constant: -28),
            inlineStateMessageLabel.widthAnchor.constraint(lessThanOrEqualTo: inlineStateCard.widthAnchor, constant: -28),
            inlineStateCard.centerXAnchor.constraint(equalTo: inlineStateContainer.centerXAnchor),
            inlineStateCard.centerYAnchor.constraint(equalTo: inlineStateContainer.centerYAnchor),
            inlineStateCard.leadingAnchor.constraint(greaterThanOrEqualTo: inlineStateContainer.leadingAnchor, constant: 12),
            inlineStateCard.trailingAnchor.constraint(lessThanOrEqualTo: inlineStateContainer.trailingAnchor, constant: -12),
            inlineStateCard.topAnchor.constraint(greaterThanOrEqualTo: inlineStateContainer.topAnchor, constant: 8),
            inlineStateCard.bottomAnchor.constraint(lessThanOrEqualTo: inlineStateContainer.bottomAnchor, constant: -8),
            inlineStateCard.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
        applyInlineStateTheme(theme)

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
        for v: NSView in [
            editBarContainer, editBarDivider, tableScroll, inlineStateContainer, dividerLine, previewTitleLabel, previewHeaderDivider, previewTextContainer,
            previewImageView,
        ] {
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

            editBarContainer.topAnchor.constraint(equalTo: mc.topAnchor, constant: 6),
            editBarContainer.leadingAnchor.constraint(equalTo: mc.leadingAnchor, constant: 8),
            editBarContainer.trailingAnchor.constraint(equalTo: dividerLine.leadingAnchor, constant: -8),

            editBarDivider.topAnchor.constraint(equalTo: editBarContainer.bottomAnchor, constant: 6),
            editBarDivider.leadingAnchor.constraint(equalTo: mc.leadingAnchor),
            editBarDivider.trailingAnchor.constraint(equalTo: dividerLine.leadingAnchor),
            editBarDivider.heightAnchor.constraint(equalToConstant: 0.5),

            tableScroll.topAnchor.constraint(equalTo: editBarDivider.bottomAnchor, constant: 2),
            tableScroll.leadingAnchor.constraint(equalTo: mc.leadingAnchor, constant: 2),
            tableScroll.bottomAnchor.constraint(equalTo: mc.bottomAnchor, constant: -4),

            inlineStateContainer.topAnchor.constraint(equalTo: tableScroll.topAnchor),
            inlineStateContainer.leadingAnchor.constraint(equalTo: tableScroll.leadingAnchor),
            inlineStateContainer.trailingAnchor.constraint(equalTo: tableScroll.trailingAnchor),
            inlineStateContainer.bottomAnchor.constraint(equalTo: tableScroll.bottomAnchor),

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
            extractPrimaryBtn.title = GotooL10n.format(
                "archiveInspector.extractSelectedFormat",
                defaultValue: "Extract Selected (%lld)",
                Int64(selCount)
            )
            extractPrimaryBtn.symbolName = "tray.and.arrow.down"
        } else {
            extractPrimaryBtn.title = GotooL10n.text(
                "archiveInspector.extractAll",
                defaultValue: "Extract All"
            )
            extractPrimaryBtn.symbolName = "archivebox"
        }
        extractPrimaryBtn.invalidateIntrinsicContentSize()
        let previousExtractPrimaryEnabled = extractPrimaryBtn.isEnabled
        let previousExtractToEnabled = extractToBtn.isEnabled
        let previousTestIntegrityEnabled = testIntegrityBtn.isEnabled
        let previousAddFilesEnabled = addFilesBtn.isEnabled
        let previousNewFolderEnabled = newFolderBtn.isEnabled
        let previousRenameEnabled = renameEntryBtn.isEnabled
        let previousDeleteEnabled = deleteEntryBtn.isEnabled
        let previousUpEnabled = upBtn.isEnabled

        let canOperate = activeOperation == .none && loadState == .loaded
        let hasLoadedEntries = !allEntries.isEmpty
        extractPrimaryBtn.isEnabled = canOperate && (hasSel || hasLoadedEntries)
        extractToBtn.isEnabled = canOperate && hasSel
        testIntegrityBtn.isEnabled = canOperate
        let canWrite = isWritableArchive && canOperate
        addFilesBtn.isEnabled = canWrite
        newFolderBtn.isEnabled = canWrite
        renameEntryBtn.isEnabled = canWrite && selCount == 1
        deleteEntryBtn.isEnabled = canWrite && hasSel
        let trimmedSearch = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        upBtn.isEnabled = canOperate && !currentDirPath.isEmpty && trimmedSearch.isEmpty
        selectionSummaryLabel.stringValue =
            hasSel
            ? GotooL10n.format(
                "archiveInspector.selectionSummary.selectedFormat",
                defaultValue: "%lld selected · %lld total",
                Int64(selCount),
                Int64(displayedEntries.count)
            )
            : GotooL10n.format(
                "archiveInspector.selectionSummary.directoryCountFormat",
                defaultValue: "%lld items in current folder",
                Int64(displayedEntries.count)
            )

        if previousExtractPrimaryEnabled != extractPrimaryBtn.isEnabled
            || previousExtractToEnabled != extractToBtn.isEnabled
            || previousTestIntegrityEnabled != testIntegrityBtn.isEnabled
            || previousAddFilesEnabled != addFilesBtn.isEnabled
            || previousNewFolderEnabled != newFolderBtn.isEnabled
            || previousRenameEnabled != renameEntryBtn.isEnabled
            || previousDeleteEnabled != deleteEntryBtn.isEnabled
            || previousUpEnabled != upBtn.isEnabled
        {
            syncKeyViewLoop()
        }
    }

    private func configureEditBar(theme: ResolvedTheme) {
        editBarDivider.lineColor = theme.hairline.scalingAlpha(by: 0.7)

        let addLabel = GotooL10n.text("archiveInspector.edit.addFiles", defaultValue: "Add Files")
        let newFolderLabel = GotooL10n.text("archiveInspector.edit.newFolder", defaultValue: "New Folder")
        let renameLabel = GotooL10n.text("archiveInspector.edit.rename", defaultValue: "Rename")
        let deleteLabel = GotooL10n.text("archiveInspector.edit.delete", defaultValue: "Delete")

        addFilesBtn.controlSize = .small
        addFilesBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        addFilesBtn.toolTip = GotooL10n.text(
            "archiveInspector.edit.addFiles.tooltip",
            defaultValue: "Add local files or folders into the current archive directory"
        )
        addFilesBtn.setAccessibilityLabel(addLabel)
        addFilesBtn.target = self
        addFilesBtn.action = #selector(addFilesClicked)

        newFolderBtn.controlSize = .small
        newFolderBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        newFolderBtn.toolTip = GotooL10n.text(
            "archiveInspector.edit.newFolder.tooltip",
            defaultValue: "New Folder (⇧⌘N)"
        )
        newFolderBtn.setAccessibilityLabel(newFolderLabel)
        newFolderBtn.target = self
        newFolderBtn.action = #selector(newFolderClicked)

        renameEntryBtn.controlSize = .small
        renameEntryBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        renameEntryBtn.toolTip = GotooL10n.text(
            "archiveInspector.edit.rename.tooltip",
            defaultValue: "Rename Selected Item (⌘R)"
        )
        renameEntryBtn.setAccessibilityLabel(renameLabel)
        renameEntryBtn.target = self
        renameEntryBtn.action = #selector(renameEntryClicked)

        deleteEntryBtn.controlSize = .small
        deleteEntryBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        deleteEntryBtn.toolTip = GotooL10n.text(
            "archiveInspector.edit.delete.tooltip",
            defaultValue: "Delete Selected Items (⌘⌫)"
        )
        deleteEntryBtn.setAccessibilityLabel(deleteLabel)
        deleteEntryBtn.target = self
        deleteEntryBtn.action = #selector(deleteEntryClicked)

        editModeStatusLabel.font = DesignTokens.fontSmall(11)
        editModeStatusLabel.textColor = theme.inkTertiary
        editModeStatusLabel.lineBreakMode = .byTruncatingTail
        editModeStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let writable = isWritableArchive
        if !writable {
            if ArchiveBrowseService.archiveKind(for: archiveURL) == .sevenZ {
                editModeStatusLabel.stringValue = GotooL10n.text(
                    "archiveInspector.readOnly.sevenZZMissing",
                    defaultValue: "Read-only — install 7zz to edit .7z archives"
                )
            } else {
                editModeStatusLabel.stringValue = GotooL10n.text(
                    "archiveInspector.readOnly.format",
                    defaultValue: "Read-only archive — editing is supported for .zip and .7z"
                )
            }
        }

        for btn in [addFilesBtn, newFolderBtn, renameEntryBtn, deleteEntryBtn] {
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.isHidden = !writable
            editBarContainer.addSubview(btn)
        }
        editModeStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        editModeStatusLabel.isHidden = writable
        editBarContainer.addSubview(editModeStatusLabel)

        if writable {
            NSLayoutConstraint.activate([
                addFilesBtn.topAnchor.constraint(equalTo: editBarContainer.topAnchor),
                addFilesBtn.bottomAnchor.constraint(equalTo: editBarContainer.bottomAnchor),
                addFilesBtn.leadingAnchor.constraint(equalTo: editBarContainer.leadingAnchor),

                newFolderBtn.centerYAnchor.constraint(equalTo: addFilesBtn.centerYAnchor),
                newFolderBtn.leadingAnchor.constraint(equalTo: addFilesBtn.trailingAnchor, constant: 6),

                renameEntryBtn.centerYAnchor.constraint(equalTo: addFilesBtn.centerYAnchor),
                renameEntryBtn.leadingAnchor.constraint(equalTo: newFolderBtn.trailingAnchor, constant: 6),

                deleteEntryBtn.centerYAnchor.constraint(equalTo: addFilesBtn.centerYAnchor),
                deleteEntryBtn.leadingAnchor.constraint(equalTo: renameEntryBtn.trailingAnchor, constant: 6),
                deleteEntryBtn.trailingAnchor.constraint(lessThanOrEqualTo: editBarContainer.trailingAnchor),
            ])
        } else {
            NSLayoutConstraint.activate([
                editModeStatusLabel.topAnchor.constraint(equalTo: editBarContainer.topAnchor, constant: 2),
                editModeStatusLabel.bottomAnchor.constraint(equalTo: editBarContainer.bottomAnchor, constant: -2),
                editModeStatusLabel.leadingAnchor.constraint(equalTo: editBarContainer.leadingAnchor, constant: 4),
                editModeStatusLabel.trailingAnchor.constraint(lessThanOrEqualTo: editBarContainer.trailingAnchor, constant: -4),
            ])
        }
        updateEditButtonTitlesForTextScale()
    }

    private func updateEditButtonTitlesForTextScale() {
        let iconOnly = DesignTokens.activeTextScale >= 1.5
        addFilesBtn.title = iconOnly ? "" : GotooL10n.text("archiveInspector.edit.addFiles", defaultValue: "Add Files")
        newFolderBtn.title = iconOnly ? "" : GotooL10n.text("archiveInspector.edit.newFolder", defaultValue: "New Folder")
        renameEntryBtn.title = iconOnly ? "" : GotooL10n.text("archiveInspector.edit.rename", defaultValue: "Rename")
        deleteEntryBtn.title = iconOnly ? "" : GotooL10n.text("archiveInspector.edit.delete", defaultValue: "Delete")
        for btn in [addFilesBtn, newFolderBtn, renameEntryBtn, deleteEntryBtn] {
            btn.invalidateIntrinsicContentSize()
        }
    }

    private func updatePreviewForSelection() {
        previewTask?.cancel()
        previewTask = nil
        previewGeneration &+= 1
        let generation = previewGeneration

        let sel = selectedArchiveEntries()
        guard let first = sel.first else {
            showPreviewMessage(
                GotooL10n.text(
                    "archiveInspector.preview.emptyHint",
                    defaultValue: "Click a file to preview text or images without extracting. Double-click a folder to browse inside."
                )
            )
            return
        }
        previewTitleLabel.stringValue = first.name
        if first.isDirectory {
            let childCount = ArchiveBrowseService.children(of: first.path, in: allEntries).count
            showPreviewMessage(
                GotooL10n.format(
                    "archiveInspector.preview.virtualFolderFormat",
                    defaultValue: "Virtual folder: %@\nContains %lld direct items.",
                    first.path,
                    Int64(childCount)
                )
            )
            return
        }

        let entryPath = first.path
        let entryName = first.name
        let entrySize = first.uncompressedSize
        let entryModifiedText = first.modifiedText
        let ext = (entryName as NSString).pathExtension.lowercased()
        let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "tif"]
        let url = archiveURL

        showPreviewMessage(GotooL10n.text("archiveInspector.preview.loading", defaultValue: "Loading preview…"))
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
                let truncated =
                    data.count >= 512 * 1024
                    ? GotooL10n.text("archiveInspector.preview.truncatedNotice", defaultValue: "\n\n…(Showing first 512 KB only)")
                    : ""
                self.showPreviewMessage(txt + truncated)
            } else {
                let sizeStr = FileSizeFormatter.formatSystem(entrySize)
                let typeStr = ext.isEmpty ? GotooL10n.text("archiveInspector.preview.unknownType", defaultValue: "Unknown") : ext.uppercased()
                self.showPreviewMessage(
                    GotooL10n.format(
                        "archiveInspector.preview.binaryDetailsFormat",
                        defaultValue: "Binary file (%@)\nSize: %@\nModified: %@\nPath: %@",
                        typeStr,
                        sizeStr,
                        entryModifiedText,
                        entryPath
                    )
                )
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
        let message = GotooL10n.format(
            "archiveInspector.a11y.directoryCountFormat",
            defaultValue: "%@, %lld items",
            pathLabel.stringValue,
            Int64(displayedEntries.count)
        )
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
        guard activeOperation == .none, loadState == .loaded else { return }
        testGeneration &+= 1
        let generation = testGeneration
        activeOperation = .testing
        updateActionButtons()
        let testingStatus = GotooL10n.text("archiveInspector.testingIntegrity", defaultValue: "Testing archive integrity…")
        statsLabel.stringValue = testingStatus
        selectionSummaryLabel.isHidden = true
        operationBar.startIndeterminate(status: testingStatus)
        syncKeyViewLoop()

        let url = archiveURL
        testTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.runWithArchivePassword { password in
                await ArchiveBrowseService.testArchiveAsync(at: url, password: password)
            }
            guard !Task.isCancelled, self.testGeneration == generation else { return }
            if self.activeOperation == .testing {
                self.activeOperation = .none
            }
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
            self.syncKeyViewLoop()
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
        guard activeOperation == .none, loadState == .loaded, !selectedArchiveEntries().isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = archiveURL.deletingLastPathComponent()
        panel.prompt = GotooL10n.text("archiveInspector.extractPanel.prompt", defaultValue: "Extract Here")
        panel.message = GotooL10n.text("archiveInspector.extractPanel.message", defaultValue: "Choose destination folder for selected archive items")
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let dest = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            self.performSelectiveExtract(to: dest)
        }
    }

    private func performSelectiveExtract(to destination: URL) {
        guard activeOperation == .none, loadState == .loaded else { return }
        let paths = selectedArchiveEntries().map(\.path)
        guard !paths.isEmpty else { return }
        extractGeneration &+= 1
        let generation = extractGeneration
        activeOperation = .extracting
        updateActionButtons()
        statsLabel.stringValue = GotooL10n.format(
            "archiveInspector.status.extractingToFormat",
            defaultValue: "Extracting %lld item(s) to %@…",
            Int64(paths.count),
            destination.lastPathComponent
        )
        selectionSummaryLabel.isHidden = true
        operationBar.startIndeterminate(
            status: GotooL10n.format(
                "archiveInspector.status.extractingFormat",
                defaultValue: "Extracting %lld item(s)…",
                Int64(paths.count)
            )
        )
        syncKeyViewLoop()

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
            if self.activeOperation == .extracting {
                self.activeOperation = .none
            }
            self.extractTask = nil
            self.selectionSummaryLabel.isHidden = false
            self.updateActionButtons()
            switch result {
            case .success(let count):
                let msg = GotooL10n.format(
                    "archiveInspector.status.extractedToFormat",
                    defaultValue: "Extracted %lld item(s) to %@",
                    Int64(count),
                    destination.lastPathComponent
                )
                self.statsLabel.stringValue = msg
                self.operationBar.stop(hide: true, finalStatus: msg, priority: .medium)
                self.onExtracted?(msg)
            case .failure(let err):
                self.statsLabel.stringValue = err.message
                self.operationBar.stop(hide: true, finalStatus: err.message, priority: .high)
            }
            self.syncKeyViewLoop()
        }
    }

    @objc private func extractAllHere() {
        guard activeOperation == .none, loadState == .loaded, !allEntries.isEmpty, extractAllTask == nil else { return }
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
                guard self.activeOperation == .none, self.loadState == .loaded, !self.allEntries.isEmpty else { return }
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
                let msg = GotooL10n.text(
                    "archiveInspector.status.queuedExtractAll",
                    defaultValue: "Queued full archive extraction"
                )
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
        let msg = GotooL10n.text(
            "archiveInspector.status.queuedExtractAll",
            defaultValue: "Queued full archive extraction"
        )
        statsLabel.stringValue = msg
        announcementService.announce(
            msg,
            priority: .medium,
            channel: .fileTools,
            element: window
        )
        onExtracted?(msg)
    }

    // MARK: - Writable Archive Mutations

    @objc private func addFilesClicked() {
        guard isWritableArchive, activeOperation == .none, loadState == .loaded else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = archiveURL.deletingLastPathComponent()
        panel.prompt = GotooL10n.text("archiveInspector.edit.addFiles.prompt", defaultValue: "Add to Archive")
        panel.message = GotooL10n.text(
            "archiveInspector.edit.addFiles.message",
            defaultValue: "Choose files or folders to add into the current archive directory"
        )
        let hostWindow = window
        let targetDir = currentDirPath
        Task { @MainActor [weak self] in
            guard let urls = await WindowSheetCoordinator.presentOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            self.performAddFiles(urls, intoDirectory: targetDir)
        }
    }

    @objc private func newFolderClicked() {
        guard isWritableArchive, activeOperation == .none, loadState == .loaded else { return }
        let hostWindow = window
        let targetDir = currentDirPath
        Task { @MainActor [weak self] in
            guard
                let name = await WindowSheetCoordinator.promptText(
                    in: hostWindow,
                    title: GotooL10n.text("archiveInspector.edit.newFolder.title", defaultValue: "New Archive Folder"),
                    message: GotooL10n.text(
                        "archiveInspector.edit.newFolder.message",
                        defaultValue: "Enter a folder name to create inside the current archive directory:"
                    ),
                    initialValue: GotooL10n.text("archiveInspector.edit.newFolder.defaultName", defaultValue: "Untitled Folder"),
                    confirmTitle: GotooL10n.text("common.create", defaultValue: "Create")
                )
            else {
                return
            }
            guard let self else { return }
            self.performCreateFolder(named: name, inDirectory: targetDir)
        }
    }

    @objc private func renameEntryClicked() {
        guard isWritableArchive, activeOperation == .none, loadState == .loaded else { return }
        let selected = selectedArchiveEntries()
        guard selected.count == 1, let entry = selected.first else { return }
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard
                let newName = await WindowSheetCoordinator.promptText(
                    in: hostWindow,
                    title: GotooL10n.text("archiveInspector.edit.rename.title", defaultValue: "Rename Archive Item"),
                    message: GotooL10n.format(
                        "archiveInspector.edit.rename.messageFormat",
                        defaultValue: "Enter a new name for “%@”:",
                        entry.name
                    ),
                    initialValue: entry.name,
                    confirmTitle: GotooL10n.text("archiveInspector.edit.rename", defaultValue: "Rename")
                )
            else {
                return
            }
            guard let self, newName != entry.name else { return }
            self.performRenameEntry(at: entry.path, to: newName)
        }
    }

    @objc private func deleteEntryClicked() {
        guard isWritableArchive, activeOperation == .none, loadState == .loaded else { return }
        let selected = selectedArchiveEntries()
        guard !selected.isEmpty else { return }
        let paths = selected.map(\.path)
        let hostWindow = window
        let message: String =
            selected.count == 1
            ? GotooL10n.format(
                "archiveInspector.edit.delete.singleMessageFormat",
                defaultValue: "Permanently delete “%@” from %@? This cannot be undone.",
                selected[0].name,
                archiveURL.lastPathComponent
            )
            : GotooL10n.format(
                "archiveInspector.edit.delete.multiMessageFormat",
                defaultValue: "Permanently delete %lld items from %@? This cannot be undone.",
                Int64(selected.count),
                archiveURL.lastPathComponent
            )
        Task { @MainActor [weak self] in
            let confirmed = await WindowSheetCoordinator.confirm(
                in: hostWindow,
                title: GotooL10n.text("archiveInspector.edit.delete.title", defaultValue: "Delete from Archive"),
                message: message,
                confirmTitle: GotooL10n.text("archiveInspector.edit.delete", defaultValue: "Delete"),
                style: .warning,
                isDestructive: true
            )
            guard confirmed, let self else { return }
            self.performDeleteEntries(paths)
        }
    }

    private func filterSafeAddURLs(_ urls: [URL]) -> [URL] {
        urls.map(\.standardizedFileURL).filter { url in
            url.isFileURL && !FileService.isSelfOrDescendant(source: archiveURL, destination: url)
        }
    }

    private func performAddFiles(_ urls: [URL], intoDirectory targetDir: String? = nil) {
        guard isWritableArchive, activeOperation == .none, loadState == .loaded else { return }
        let safeURLs = filterSafeAddURLs(urls)
        guard !safeURLs.isEmpty else {
            let errMsg = GotooL10n.text(
                "archiveInspector.edit.addFiles.selfInclusionError",
                defaultValue: "Cannot add an archive or its parent folder into itself"
            )
            statsLabel.stringValue = errMsg
            operationBar.stop(hide: true, finalStatus: errMsg, priority: .high)
            return
        }
        let destDir = targetDir ?? currentDirPath
        let addedCount = safeURLs.count
        let status = GotooL10n.format(
            "archiveInspector.edit.addFiles.progressFormat",
            defaultValue: "Adding %lld item(s) to %@…",
            Int64(addedCount),
            archiveURL.lastPathComponent
        )
        let firstName = safeURLs.first?.lastPathComponent
        runArchiveMutation(
            progressStatus: status,
            preservingDirectory: destDir,
            selectingEntryName: firstName
        ) { url, password in
            await ArchiveBrowseService.addEntriesAsync(
                safeURLs,
                toArchive: url,
                inInternalDirectory: destDir,
                password: password
            )
        } successMessage: { _ in
            GotooL10n.format(
                "archiveInspector.edit.addFiles.doneFormat",
                defaultValue: "Added %lld item(s) to %@",
                Int64(addedCount),
                self.archiveURL.lastPathComponent
            )
        }
    }

    private func performCreateFolder(named folderName: String, inDirectory targetDir: String? = nil) {
        guard isWritableArchive, activeOperation == .none, loadState == .loaded else { return }
        let destDir = targetDir ?? currentDirPath
        let status = GotooL10n.format(
            "archiveInspector.edit.newFolder.progressFormat",
            defaultValue: "Creating folder “%@”…",
            folderName
        )
        runArchiveMutation(
            progressStatus: status,
            preservingDirectory: destDir,
            selectingEntryName: folderName
        ) { url, password in
            await ArchiveBrowseService.createDirectoryAsync(
                named: folderName,
                inArchive: url,
                inInternalDirectory: destDir,
                password: password
            )
        } successMessage: { _ in
            GotooL10n.format(
                "archiveInspector.edit.newFolder.doneFormat",
                defaultValue: "Created folder “%@” in %@",
                folderName,
                self.archiveURL.lastPathComponent
            )
        }
    }

    private func performRenameEntry(at internalPath: String, to newName: String) {
        guard isWritableArchive, activeOperation == .none, loadState == .loaded else { return }
        let status = GotooL10n.format(
            "archiveInspector.edit.rename.progressFormat",
            defaultValue: "Renaming to “%@”…",
            newName
        )
        let keepDir = currentDirPath
        runArchiveMutation(
            progressStatus: status,
            preservingDirectory: keepDir,
            selectingEntryName: newName
        ) { url, password in
            await ArchiveBrowseService.renameEntryAsync(
                at: internalPath,
                to: newName,
                inArchive: url,
                password: password
            )
        } successMessage: { _ in
            GotooL10n.format(
                "archiveInspector.edit.rename.doneFormat",
                defaultValue: "Renamed item to “%@”",
                newName
            )
        }
    }

    private func performDeleteEntries(_ internalPaths: [String]) {
        guard isWritableArchive, activeOperation == .none, loadState == .loaded, !internalPaths.isEmpty else { return }
        let deletedCount = internalPaths.count
        let status = GotooL10n.format(
            "archiveInspector.edit.delete.progressFormat",
            defaultValue: "Deleting %lld item(s) from %@…",
            Int64(deletedCount),
            archiveURL.lastPathComponent
        )
        let keepDir = currentDirPath
        runArchiveMutation(
            progressStatus: status,
            preservingDirectory: keepDir,
            selectingEntryName: nil
        ) { url, password in
            await ArchiveBrowseService.deleteEntriesAsync(
                internalPaths,
                fromArchive: url,
                password: password
            )
        } successMessage: { _ in
            GotooL10n.format(
                "archiveInspector.edit.delete.doneFormat",
                defaultValue: "Deleted %lld item(s) from %@",
                Int64(deletedCount),
                self.archiveURL.lastPathComponent
            )
        }
    }

    private func runArchiveMutation<T: Sendable>(
        progressStatus: String,
        preservingDirectory targetDir: String,
        selectingEntryName: String?,
        operation: @escaping @Sendable (URL, String?) async -> Result<T, FileOpError>,
        successMessage: @escaping (T) -> String
    ) {
        mutationTask?.cancel()
        mutationGeneration &+= 1
        let generation = mutationGeneration
        activeOperation = .mutating
        updateActionButtons()
        statsLabel.stringValue = progressStatus
        selectionSummaryLabel.isHidden = true
        operationBar.startIndeterminate(status: progressStatus)
        syncKeyViewLoop()

        let url = archiveURL
        mutationTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.runWithArchivePassword { password in
                await operation(url, password)
            }
            guard !Task.isCancelled, self.mutationGeneration == generation else { return }
            switch result {
            case .success(let value):
                let reloadResult = await self.runWithArchivePassword { password in
                    await ArchiveBrowseService.listEntriesAsync(in: url, password: password)
                }
                guard !Task.isCancelled, self.mutationGeneration == generation else { return }
                if self.activeOperation == .mutating {
                    self.activeOperation = .none
                }
                self.mutationTask = nil
                self.selectionSummaryLabel.isHidden = false
                switch reloadResult {
                case .success(let updatedEntries):
                    self.loadState = .loaded
                    self.allEntries = updatedEntries
                    if !targetDir.isEmpty {
                        let dirStillExists = updatedEntries.contains {
                            $0.path == targetDir || $0.path.hasPrefix(targetDir + "/")
                        }
                        self.currentDirPath = dirStillExists ? targetDir : ""
                    } else {
                        self.currentDirPath = ""
                    }
                    self.reloadDisplayedEntries()
                    self.updateTableEmptyOrRecoveryState()
                    if let nameToSelect = selectingEntryName {
                        _ = self.selectEntry(named: nameToSelect)
                    }
                case .failure(let reloadErr):
                    self.loadState = .failed(reloadErr.message)
                    self.allEntries = []
                    self.displayedEntries = []
                    self.tableView.reloadData()
                    self.updateTableEmptyOrRecoveryState()
                    self.updateActionButtons()
                }
                let msg = successMessage(value)
                self.statsLabel.stringValue = msg
                self.operationBar.stop(hide: true, finalStatus: msg, priority: .medium)
                self.syncKeyViewLoop()
                self.onArchiveModified?(url, msg)
            case .failure(let err):
                if self.activeOperation == .mutating {
                    self.activeOperation = .none
                }
                self.mutationTask = nil
                self.selectionSummaryLabel.isHidden = false
                self.updateActionButtons()
                self.statsLabel.stringValue = err.message
                self.operationBar.stop(hide: true, finalStatus: err.message, priority: .high)
                self.syncKeyViewLoop()
            }
        }
    }

    // MARK: - Testing Hooks

    internal var loadStateForTesting: LoadState { loadState }
    internal var activeOperationForTesting: ForegroundOperation { activeOperation }
    internal var inlineStateContainerForTesting: NSView { inlineStateContainer }
    internal var inlineStateCardForTesting: NSView { inlineStateCard }
    internal var inlineStateTitleLabelForTesting: NSTextField { inlineStateTitleLabel }
    internal var inlineStateMessageLabelForTesting: NSTextField { inlineStateMessageLabel }
    internal var retryLoadButtonForTesting: GotooPillButton { retryLoadBtn }
    internal var hasActiveTestTaskForTesting: Bool { testTask != nil }

    internal var isWritableArchiveForTesting: Bool { isWritableArchive }
    internal var isMutatingForTesting: Bool { isMutating }
    internal var addFilesButtonForTesting: GotooPillButton { addFilesBtn }
    internal var newFolderButtonForTesting: GotooPillButton { newFolderBtn }
    internal var renameEntryButtonForTesting: GotooPillButton { renameEntryBtn }
    internal var deleteEntryButtonForTesting: GotooPillButton { deleteEntryBtn }
    internal var editModeStatusLabelForTesting: NSTextField { editModeStatusLabel }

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

    internal func performAddFilesForTesting(_ urls: [URL], intoDirectory: String? = nil) {
        performAddFiles(urls, intoDirectory: intoDirectory)
    }

    internal func performCreateFolderForTesting(named name: String, inDirectory: String? = nil) {
        performCreateFolder(named: name, inDirectory: inDirectory)
    }

    internal func performRenameEntryForTesting(at path: String, to newName: String) {
        performRenameEntry(at: path, to: newName)
    }

    internal func performDeleteEntriesForTesting(_ paths: [String]) {
        performDeleteEntries(paths)
    }

    internal func waitForMutationForTesting() async {
        await mutationTask?.value
    }
}

extension ArchiveInspectorWindowController: NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let clickedRow = tableView.clickedRow
        if clickedRow >= 0 && !tableView.isRowSelected(clickedRow) {
            tableView.selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
        }
        let selected = selectedArchiveEntries()
        let canInteract = activeOperation == .none && loadState == .loaded

        if isWritableArchive {
            let addItem = NSMenuItem(
                title: GotooL10n.text("archiveInspector.edit.addFiles.menu", defaultValue: "Add Files…"),
                action: #selector(addFilesClicked),
                keyEquivalent: ""
            )
            addItem.target = self
            addItem.isEnabled = canInteract
            menu.addItem(addItem)

            let folderItem = NSMenuItem(
                title: GotooL10n.text("archiveInspector.edit.newFolder.menu", defaultValue: "New Folder…"),
                action: #selector(newFolderClicked),
                keyEquivalent: "n"
            )
            folderItem.keyEquivalentModifierMask = [.command, .shift]
            folderItem.target = self
            folderItem.isEnabled = canInteract
            menu.addItem(folderItem)

            let renameItem = NSMenuItem(
                title: GotooL10n.text("archiveInspector.edit.rename.menu", defaultValue: "Rename…"),
                action: #selector(renameEntryClicked),
                keyEquivalent: "r"
            )
            renameItem.keyEquivalentModifierMask = [.command]
            renameItem.target = self
            renameItem.isEnabled = canInteract && selected.count == 1
            menu.addItem(renameItem)

            let deleteItem = NSMenuItem(
                title: GotooL10n.text("archiveInspector.edit.delete.menu", defaultValue: "Delete…"),
                action: #selector(deleteEntryClicked),
                keyEquivalent: "\u{08}"
            )
            deleteItem.keyEquivalentModifierMask = [.command]
            deleteItem.target = self
            deleteItem.isEnabled = canInteract && !selected.isEmpty
            menu.addItem(deleteItem)

            menu.addItem(.separator())
        }

        let extractItem = NSMenuItem(
            title: GotooL10n.text("archiveInspector.context.extractTo", defaultValue: "Extract Selected To…"),
            action: #selector(extractSelectedTo),
            keyEquivalent: ""
        )
        extractItem.target = self
        extractItem.isEnabled = canInteract && !selected.isEmpty
        menu.addItem(extractItem)
    }

    private func droppedLocalFileURLs(from info: NSDraggingInfo) -> [URL] {
        guard
            let urls = info.draggingPasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL]
        else {
            return []
        }
        return filterSafeAddURLs(urls)
    }

    public func tableView(
        _ tableView: NSTableView,
        validateDrop info: NSDraggingInfo,
        proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard isWritableArchive, activeOperation == .none, loadState == .loaded else { return [] }
        let urls = droppedLocalFileURLs(from: info)
        guard !urls.isEmpty else { return [] }
        if dropOperation == .on, let target = displayedEntries[safe: row], target.isDirectory {
            return .copy
        }
        tableView.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    public func tableView(
        _ tableView: NSTableView,
        acceptDrop info: NSDraggingInfo,
        row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard isWritableArchive, activeOperation == .none, loadState == .loaded else { return false }
        let urls = droppedLocalFileURLs(from: info)
        guard !urls.isEmpty else { return false }
        let targetDir: String
        if dropOperation == .on, let target = displayedEntries[safe: row], target.isDirectory {
            targetDir = target.path
        } else {
            targetDir = currentDirPath
        }
        performAddFiles(urls, intoDirectory: targetDir)
        return true
    }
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
    var onNewFolder: (() -> Void)?
    var onRenameSelection: (() -> Void)?
    var onDeleteSelection: (() -> Void)?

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
        case 51 where mods == .command:
            onDeleteSelection?()
            return true
        case 45 where mods == [.command, .shift]:
            onNewFolder?()
            return true
        case 15 where mods == .command:
            onRenameSelection?()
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
            let folderKind = GotooL10n.text("appUninstall.sheet.badgeFolder", defaultValue: "Folder")
            metaLabel.stringValue = folderKind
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
