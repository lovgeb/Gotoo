import AppKit
import GotooAI

/// 统一意图万能栏（⌘K Intent Omnibar）：瞬时命令 + 语义混合检索命中 + 自然语言目录规划。
/// 采用 `FloatingSurfaceView`（macOS 26+ 支持选择性 Liquid Glass 浮层，遵循无障碍降级）。
@MainActor
public final class CommandPaletteView: AccessibleFloatingPanel, NSTextFieldDelegate, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public struct Command: Identifiable {
        public let id = UUID()
        public let title: String
        public let subtitle: String
        public let icon: String
        public let shortcut: String
        public let payload: Payload
        public let historyEntryID: UUID?

        public init(
            title: String,
            subtitle: String,
            icon: String,
            shortcut: String,
            payload: Payload,
            historyEntryID: UUID? = nil
        ) {
            self.title = title
            self.subtitle = subtitle
            self.icon = icon
            self.shortcut = shortcut
            self.payload = payload
            self.historyEntryID = historyEntryID
        }

        public enum Payload {
            case navigate(URL)
            case workspace(UUID)
            case viewMode(ViewMode)
            case sortKey(SortKey)
            case groupBy(GroupByKey)
            case folderPlacement(FolderPlacement)
            case theme(ThemePreset)
            case appearance(AppearanceMode)
            case toggleDarkMode
            case density(DensityMode)
            case layout(PaneLayout)
            case action(String)
            case aiIntent(String)
            case customAICommand(UUID)
        }
    }

    public var onCommand: ((Command) -> Void)?
    public var onStashFile: ((URL) -> Void)?
    public var onQuickLookFile: ((URL) -> Void)?
    public var onAsyncSemanticSearch: ((String) async -> [SearchHit])?
    public var onConnectCloudDrive: (() -> Void)?
    public var onSelectCloudAccount: ((UUID) -> Void)?
    public var onEjectActiveVolume: (() -> Void)?
    public var onProbeAIStatus: ((URL?) async -> AIWorkspaceCoordinator.AIOrganizeReadinessStatus)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    public static let filterAnnouncementDebounce: TimeInterval = 0.25

    private static var defaultFooterHint: String {
        GotooL10n.text("commandPalette.footer.default", defaultValue: "↑↓ Select  ·  ↵ Run  ·  > AI Organize  ·  Esc Close")
    }
    private static var aiOrganizeFooterHint: String {
        GotooL10n.text(
            "commandPalette.aiMode.footerHint",
            defaultValue: "↵ Run  ·  ⌘[/⌘] History  ·  ⌘S Save Command  ·  ⌘P Pin  ·  ⌘⌫ Delete  ·  Esc Close"
        )
    }
    private static var fileFooterHint: String {
        GotooL10n.text("commandPalette.footer.file", defaultValue: "↑↓ Select  ·  ↵ Open  ·  ⇧↵ Stash  ·  ⌘I Quick Look  ·  Esc Close")
    }

    private var allCommands: [Command] = []
    private var semanticCommands: [Command] = []
    private var filtered: [Command] = []
    private var lastActiveEntries: [FileEntry] = []
    private var historyRecallIndex: Int?
    private var historyDraftQuery: String = "> "
    private var isRecallingHistory: Bool = false
    private var semanticTask: Task<Void, Never>?
    private var searchGeneration: UInt64 = 0
    private var isSemanticSearching: Bool = false
    private var isPaletteOpen: Bool = false
    private var activeDirectory: URL?
    private var aiStatusTask: Task<Void, Never>?
    private var aiStatusGeneration: UInt64 = 0
    private var lastProbedAIDirectoryPath: String?
    private var currentAIReadiness: AIWorkspaceCoordinator.AIOrganizeReadinessStatus?
    private var lastAnnouncedAIStatusMessage: String?

    private let container = FloatingSurfaceView(frame: .zero)
    let searchContainer = BackgroundView(frame: .zero)
    private let searchIcon = GotooCenteredSymbolView(
        symbol: "magnifyingglass",
        pointSize: 13.5,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("commandPalette.search.iconA11y", defaultValue: "Search")
    )
    let searchField = GotooFocusAwareTextField(frame: .zero)
    private let semanticSpinner = NSProgressIndicator(frame: .zero)
    private var isSearchFocused = false
    private let divider = HairlineView(frame: .zero)
    private let aiStatusBanner = BackgroundView(frame: .zero)
    private let aiStatusIcon = GotooCenteredSymbolView(
        symbol: "sparkles",
        pointSize: 12,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("commandPalette.aiStatus.iconA11y", defaultValue: "AI Engine Status")
    )
    private let aiStatusLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), lineBreakMode: .byTruncatingTail)
    private let aiStatusActionBtn = GotooPillButton(
        title: GotooL10n.text("commandPalette.aiStatus.configureButton", defaultValue: "Configure Model…"),
        symbol: "gearshape",
        style: .neutral,
        tooltip: GotooL10n.text("commandPalette.aiStatus.configureTooltip", defaultValue: "Open AI Model & Path Permission Settings")
    )
    private let scrollView = GotooScrollView(frame: .zero)
    private let bottomFade = BottomFadeScrimView(frame: .zero)
    private let table = NSTableView(frame: .zero)
    private let emptyLabel = NSTextField(labelWithString: GotooL10n.text("commandPalette.empty", defaultValue: "No matching results"))
    private let footerDivider = HairlineView(frame: .zero)
    private let footerHintLabel = NSTextField.gotooOpticallyCenteredLabel(
        CommandPaletteView.defaultFooterHint,
        font: DesignTokens.fontMicro(10.5),
        alignment: .center
    )

    public init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 434),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        setup()
    }

    deinit {
        semanticTask?.cancel()
        semanticTask = nil
        aiStatusTask?.cancel()
        aiStatusTask = nil
        NotificationCenter.default.removeObserver(self)
    }

    private func setup() {
        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = true
        delegate = self
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        onCancelOperation = { [weak self] in
            self?.dismiss()
        }

        container.cornerRadius = DesignTokens.radiusCard
        container.isInteractiveGlass = true
        container.autoresizingMask = [.width, .height]

        searchField.font = DesignTokens.fontBody(15)
        searchField.placeholderString = GotooL10n.text(
            "commandPalette.search.placeholder",
            defaultValue: "Search commands, files, semantic matches, or \"> organize request\"…"
        )
        searchField.setAccessibilityLabel(GotooL10n.text("commandPalette.search.a11y", defaultValue: "Command & File Search"))
        searchField.delegate = self
        searchField.onFocusChanged = { [weak self] focused in
            guard let self else { return }
            self.isSearchFocused = focused
            self.updateSearchContainerAppearance()
        }

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cmd"))
        col.width = 520
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.style = .plain
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.allowsEmptySelection = false
        table.allowsMultipleSelection = false
        DesignTokens.configureScaledRowHeight(36, for: table)
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        GotooAccessibilityHelpers.labelTable(
            table,
            label: GotooL10n.text("commandPalette.table.a11y", defaultValue: "Command Palette Results")
        )

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 12, right: 0)

        bottomFade.isHidden = true
        bottomFade.attach(to: scrollView) { [weak self] in
            guard let self, !self.container.isUsingLiquidGlass, !self.filtered.isEmpty, self.table.numberOfRows > 0 else {
                return nil
            }
            return self.table.rect(ofRow: self.table.numberOfRows - 1).maxY + 12
        }

        emptyLabel.font = DesignTokens.fontBody(13)
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        footerHintLabel.font = DesignTokens.fontMicro(10.5)
        footerHintLabel.alignment = .center

        searchContainer.cornerRadius = DesignTokens.radiusControl
        semanticSpinner.style = .spinning
        semanticSpinner.controlSize = .small
        semanticSpinner.isDisplayedWhenStopped = false
        semanticSpinner.isHidden = true
        searchContainer.addSubview(searchIcon)
        searchContainer.addSubview(searchField)
        searchContainer.addSubview(semanticSpinner)

        aiStatusBanner.cornerRadius = DesignTokens.radiusControl
        aiStatusBanner.borderWidth = DesignTokens.strokeHairline
        aiStatusBanner.isHidden = true
        aiStatusLabel.setAccessibilityLabel(GotooL10n.text("commandPalette.aiStatus.labelA11y", defaultValue: "AI Organize Model & Permission Status"))
        aiStatusActionBtn.font = DesignTokens.fontMicro(10.5)
        aiStatusActionBtn.cornerRadius = DesignTokens.radiusControl
        aiStatusActionBtn.horizontalPadding = 8
        aiStatusActionBtn.verticalPadding = 2
        aiStatusActionBtn.symbolPointSize = 10
        aiStatusActionBtn.setAccessibilityLabel(GotooL10n.text("commandPalette.aiStatus.configureA11y", defaultValue: "Configure AI Models & Path Permissions"))
        aiStatusActionBtn.target = self
        aiStatusActionBtn.action = #selector(openAIPrefsFromBannerClicked)
        aiStatusBanner.addSubview(aiStatusIcon)
        aiStatusBanner.addSubview(aiStatusLabel)
        aiStatusBanner.addSubview(aiStatusActionBtn)

        for v: NSView in [searchContainer, divider, aiStatusBanner, scrollView, bottomFade, emptyLabel, footerDivider, footerHintLabel] {
            container.innerContentView.addSubview(v)
        }
        contentView = container
        registerForThemeUpdates()
        layoutSubtree()
        applyTheme()
    }

    private func layoutSubtree() {
        container.frame = contentView?.bounds ?? NSRect(x: 0, y: 0, width: 520, height: 420)
        container.layoutSubtreeIfNeeded()
        let host = container.innerContentView
        let w = host.bounds.width > 0 ? host.bounds.width : 520
        let h = host.bounds.height > 0 ? host.bounds.height : 420
        let searchFieldH = DesignTokens.scaledDimension(26)
        let searchContainerH = searchFieldH + 6
        let searchContainerY = h - 10 - searchContainerH
        searchContainer.frame = NSRect(x: 10, y: searchContainerY, width: max(120, w - 20), height: searchContainerH)
        let cw = searchContainer.frame.width
        let spinnerReserved: CGFloat = isSemanticSearching ? 24 : 0
        searchIcon.frame = NSRect(x: 8, y: 3, width: 16, height: searchFieldH)
        searchField.frame = NSRect(x: 30, y: 3, width: max(80, cw - 38 - spinnerReserved), height: searchFieldH)
        semanticSpinner.frame = NSRect(x: cw - 24, y: floor((searchContainerH - 16) / 2), width: 16, height: 16)
        let dividerY = searchContainerY - 8
        divider.frame = NSRect(x: 0, y: dividerY, width: w, height: 0.5)
        let footerH = DesignTokens.scaledDimension(29)
        let footerDividerY = footerH - 1
        let scrollBottom = footerH + 1

        let listTop: CGFloat
        if !aiStatusBanner.isHidden {
            let bannerH = DesignTokens.scaledDimension(32)
            let bannerY = dividerY - 6 - bannerH
            aiStatusBanner.frame = NSRect(x: 10, y: bannerY, width: max(120, w - 20), height: bannerH)
            let bw = aiStatusBanner.bounds.width
            let bh = aiStatusBanner.bounds.height
            let btnW = max(76, ceil(aiStatusActionBtn.intrinsicContentSize.width))
            let btnH = max(DesignTokens.minPointerTarget, min(bh - 6, DesignTokens.scaledDimension(24)))
            aiStatusIcon.frame = NSRect(x: 8, y: 0, width: 16, height: bh)
            aiStatusActionBtn.frame = NSRect(x: max(32, bw - 8 - btnW), y: floor((bh - btnH) / 2), width: btnW, height: btnH)
            let labelX: CGFloat = 28
            aiStatusLabel.frame = NSRect(x: labelX, y: 0, width: max(40, aiStatusActionBtn.frame.minX - 8 - labelX), height: bh)
            listTop = bannerY - 4
        } else {
            aiStatusBanner.frame = .zero
            listTop = dividerY
        }

        let scrollH = max(40, listTop - scrollBottom)
        scrollView.frame = NSRect(x: 0, y: scrollBottom, width: w, height: scrollH)
        bottomFade.frame = NSRect(x: 1, y: scrollBottom, width: max(0, w - 2), height: 18)
        let contentW = scrollView.contentSize.width > 0 ? scrollView.contentSize.width : w
        table.tableColumns.first?.width = contentW
        table.frame = NSRect(x: 0, y: 0, width: contentW, height: max(table.frame.height, scrollView.contentSize.height))
        let emptyH = DesignTokens.scaledDimension(20)
        emptyLabel.frame = NSRect(x: 20, y: scrollBottom + max(0, scrollH - emptyH) / 2, width: w - 40, height: emptyH)
        footerDivider.frame = NSRect(x: 0, y: footerDividerY, width: w, height: 0.5)
        footerHintLabel.frame = NSRect(x: 14, y: -1, width: max(60, w - 28), height: footerH)
        bottomFade.refreshVisibility()
    }

    private func updateSearchContainerAppearance(theme: ResolvedTheme = AppState.shared.resolvedTheme) {
        if isSearchFocused {
            searchContainer.backgroundColor = container.isUsingLiquidGlass ? .clear : theme.surfaceRaised
            searchContainer.borderColor = theme.accent.withAlphaComponent(0.85)
            searchContainer.borderWidth = 1.5
        } else {
            searchContainer.backgroundColor = container.isUsingLiquidGlass ? .clear : theme.controlBg
            searchContainer.borderColor = theme.hairline
            searchContainer.borderWidth = theme.isIncreasedContrast ? 1.0 : 0.5
        }
    }

    public func applyTextScale() {
        searchField.font = DesignTokens.fontBody(15)
        emptyLabel.font = DesignTokens.fontBody(13)
        footerHintLabel.font = DesignTokens.fontMicro(10.5)
        aiStatusLabel.font = DesignTokens.fontSmall(11)
        aiStatusActionBtn.font = DesignTokens.fontMicro(10.5)
        table.rowHeight = DesignTokens.scaledRowHeight(36)
        if table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }
        layoutSubtree()
        table.reloadData()
    }

    public func applyTheme() {
        let state = AppState.shared
        let theme = state.resolvedTheme
        appearance = theme.appearance
        container.applyAppearance(theme: theme, useLiquidGlass: state.settings.ai.enableLiquidGlass)
        updateSearchContainerAppearance(theme: theme)
        searchIcon.tintColor = theme.inkSecondary
        searchField.textColor = theme.inkPrimary
        divider.lineColor = theme.hairline
        footerDivider.lineColor = theme.hairline
        footerHintLabel.textColor = theme.inkTertiary
        emptyLabel.textColor = theme.inkTertiary
        bottomFade.baseColor = theme.surfaceRaised
        updateAIStatusBannerAppearance(theme: theme)
        scrollView.applyThemeToScrollers()
        applyTextScale()
        bottomFade.refreshVisibility()
    }

    public func open(
        relativeTo parentWindow: NSWindow?,
        activeEntries: [FileEntry],
        initialQuery: String? = nil,
        activeDirectory: URL? = nil
    ) {
        captureHostFocus(from: parentWindow)
        self.activeDirectory = activeDirectory
        self.lastActiveEntries = activeEntries
        self.historyRecallIndex = nil
        self.historyDraftQuery = "> "
        self.isRecallingHistory = false
        self.lastProbedAIDirectoryPath = nil
        self.currentAIReadiness = nil
        self.lastAnnouncedAIStatusMessage = nil
        applyTheme()
        buildCommands(activeEntries: activeEntries)
        let query = initialQuery ?? ""
        searchField.stringValue = query
        isPaletteOpen = false
        applyFilter()
        isPaletteOpen = true

        if let parent = parentWindow {
            let pf = parent.frame
            let x = pf.midX - frame.width / 2
            let y = pf.maxY - frame.height - 96
            setFrameOrigin(NSPoint(x: x, y: max(40, y)))
        } else {
            center()
        }
        layoutSubtree()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(searchField)
        if !query.isEmpty, let editor = searchField.currentEditor() {
            editor.selectedRange = NSRange(location: (query as NSString).length, length: 0)
        }
    }

    public func dismiss(restoreFocus: Bool = true) {
        isPaletteOpen = false
        searchGeneration &+= 1
        aiStatusGeneration &+= 1
        semanticTask?.cancel()
        semanticTask = nil
        aiStatusTask?.cancel()
        aiStatusTask = nil
        setSemanticLoading(false)
        announcementService.cancelPending(for: .commandPalette)
        announcementService.cancelPending(for: .commandPaletteAIStatus)
        lastAnnouncedAIStatusMessage = nil
        isSearchFocused = false
        updateSearchContainerAppearance()
        if restoreFocus {
            dismissRestoringFocus()
        } else {
            clearSavedHostFocus()
            orderOut(nil)
        }
    }

    public func windowDidResignKey(_ notification: Notification) {
        dismiss(restoreFocus: false)
    }

    private func buildCommands(activeEntries: [FileEntry]) {
        let state = AppState.shared
        let home = FileManager.default.homeDirectoryForCurrentUser
        var list: [Command] = []

        // 1. 当前目录条目（Go to Anything 核心）
        for entry in activeEntries.prefix(60) {
            list.append(
                Command(
                    title: entry.name,
                    subtitle: entry.isDirectory
                        ? GotooL10n.text("commandPalette.entry.openFolder", defaultValue: "Open Folder")
                        : entry.localizedKind,
                    icon: entry.isDirectory ? "folder.fill" : "doc",
                    shortcut: "",
                    payload: .navigate(entry.url)
                ))
        }

        // 2. 高频操作命令（动态反映用户自定义快捷键）
        let sc: (ShortcutActionID) -> String = { state.binding(for: $0).displayString }
        let actions: [(String, String, String, String, String)] = [
            (
                GotooL10n.text("commandPalette.tidyDownloads.title", defaultValue: "Tidy Downloads…"),
                GotooL10n.text(
                    "commandPalette.tidyDownloads.subtitle",
                    defaultValue: "Preview and sort loose Downloads files into kind folders with Undo"
                ),
                "sparkles",
                sc(.tidyDownloads),
                "tidyDownloads"
            ),
            (
                GotooL10n.text("commandPalette.smartClean.title", defaultValue: "Smart Clean…"),
                GotooL10n.text(
                    "commandPalette.smartClean.subtitle",
                    defaultValue: "Inspect disk usage and safely clear developer caches, old .dmg installers, and duplicates"
                ),
                "sparkles.rectangle.stack",
                sc(.smartClean),
                "smartClean"
            ),
            (
                GotooL10n.text("commandPalette.aboutThisMac.title", defaultValue: "About This Mac"),
                GotooL10n.text(
                    "commandPalette.aboutThisMac.subtitle",
                    defaultValue: "Inspect startup disk, battery health, memory pressure, chip thermals, displays, and security"
                ),
                "desktopcomputer",
                "",
                "aboutThisMac"
            ),
            (
                GotooL10n.text("commandPalette.action.newPaneTab.title", defaultValue: "New Tab in Active Pane"),
                GotooL10n.text("commandPalette.action.newPaneTab.subtitle", defaultValue: "Open a new independent tab inside the active pane"),
                "plus.rectangle.on.rectangle",
                sc(.newPaneTab),
                "newPaneTab"
            ),
            (
                GotooL10n.text("commandPalette.action.nextPaneTab.title", defaultValue: "Next Pane Tab"),
                GotooL10n.text("commandPalette.action.nextPaneTab.subtitle", defaultValue: "Switch to the next tab in the active pane"),
                "arrow.right.square",
                sc(.nextPaneTab),
                "nextPaneTab"
            ),
            (
                GotooL10n.text("commandPalette.action.previousPaneTab.title", defaultValue: "Previous Pane Tab"),
                GotooL10n.text("commandPalette.action.previousPaneTab.subtitle", defaultValue: "Switch to the previous tab in the active pane"),
                "arrow.left.square",
                sc(.previousPaneTab),
                "previousPaneTab"
            ),
            (
                GotooL10n.text("commandPalette.action.copyToOtherPane.title", defaultValue: "Copy to Other Pane"),
                GotooL10n.text("commandPalette.action.copyToOtherPane.subtitle", defaultValue: "Copy selected items into the opposite pane folder"),
                "doc.on.doc",
                sc(.copyToOtherPane),
                "copyToOtherPane"
            ),
            (
                GotooL10n.text("commandPalette.action.moveToOtherPane.title", defaultValue: "Move to Other Pane"),
                GotooL10n.text("commandPalette.action.moveToOtherPane.subtitle", defaultValue: "Move selected items into the opposite pane folder"),
                "arrow.right.doc.on.clipboard",
                sc(.moveToOtherPane),
                "moveToOtherPane"
            ),
            (
                GotooL10n.text("commandPalette.showInspector.title", defaultValue: "Show Inspector"),
                GotooL10n.text("commandPalette.showInspector.subtitle", defaultValue: "Floating live inspector tracking selection and batch metadata"),
                "info.circle.fill",
                sc(.showInspector),
                "showInspector"
            ),
            (
                GotooL10n.text("commandPalette.convertMedia.title", defaultValue: "Convert & Shrink…"),
                GotooL10n.text(
                    "commandPalette.convertMedia.subtitle",
                    defaultValue: "Convert or shrink local images, PDFs, and videos with Undo"
                ),
                "wand.and.rays",
                sc(.convertMedia),
                "convertImages"
            ),
            (
                GotooL10n.text("commandPalette.action.newFolder.title", defaultValue: "New Folder"),
                GotooL10n.text("commandPalette.action.newFolder.subtitle", defaultValue: "Create a folder in the current directory"),
                "folder.badge.plus", sc(.newFolder), "newFolder"
            ),
            (
                GotooL10n.text("commandPalette.action.newFile.title", defaultValue: "New File"),
                GotooL10n.text("commandPalette.action.newFile.subtitle", defaultValue: "Create a blank file in the current directory"),
                "doc.badge.plus", sc(.newFile), "newFile"
            ),
            (
                GotooL10n.text("commandPalette.action.batchRename.title", defaultValue: "Batch Rename…"),
                GotooL10n.text("commandPalette.action.batchRename.subtitle", defaultValue: "Rename selected items using rules or $n templates"),
                "textformat.abc", sc(.batchRename), "batchRename"
            ),
            (
                GotooL10n.text("commandPalette.action.aiOrganize.title", defaultValue: "AI Organize Current Folder…"),
                GotooL10n.text("commandPalette.action.aiOrganize.subtitle", defaultValue: "Generate a previewable smart organization plan"),
                "wand.and.stars", sc(.aiOrganize), "aiOrganize"
            ),
            (
                GotooL10n.text("commandPalette.action.aiDedupe.title", defaultValue: "Visual & Duplicate File Deduplication…"),
                GotooL10n.text("commandPalette.action.aiDedupe.subtitle", defaultValue: "Find exact duplicates by content and compare similar images"),
                "square.on.square.dashed", sc(.aiDedupe), "aiDedupe"
            ),
            (
                GotooL10n.text("commandPalette.action.aiInbox.title", defaultValue: "AI Smart Inbox & Auto Rules…"),
                GotooL10n.text("commandPalette.action.aiInbox.subtitle", defaultValue: "Review pending queue and manage natural-language watch rules"),
                "tray.2.fill", sc(.aiAutoInbox), "aiInbox"
            ),
            (
                GotooL10n.text("commandPalette.action.aiTimeline.title", defaultValue: "Action Timeline (Time-Travel Undo)…"),
                GotooL10n.text("commandPalette.action.aiTimeline.subtitle", defaultValue: "Inspect persisted batches and roll back with one click"),
                "clock.arrow.2.circlepath", sc(.aiTimeline), "aiTimeline"
            ),
            (
                GotooL10n.text("commandPalette.action.cycleLayout.title", defaultValue: "Cycle Multi-Pane Layout"),
                GotooL10n.text("commandPalette.action.cycleLayout.subtitle", defaultValue: "Cycle between single, dual, triple, and quad pane layouts"),
                PaneLayout.quartered.symbol, sc(.cycleLayout), "cycleLayout"
            ),
            (
                GotooL10n.text("commandPalette.action.cyclePane.title", defaultValue: "Switch Active Pane"),
                GotooL10n.text("commandPalette.action.cyclePane.subtitle", defaultValue: "Cycle focus across open panes"),
                "arrow.right.square", sc(.cyclePane), "cyclePane"
            ),
            (
                GotooL10n.text("commandPalette.action.swapPanes.title", defaultValue: "Swap Dual Pane Folders"),
                GotooL10n.text("commandPalette.action.swapPanes.subtitle", defaultValue: "Swap the current paths between the two panes"),
                "arrow.left.arrow.right.square", sc(.swapPanes), "swapPanes"
            ),
            (
                GotooL10n.text("commandPalette.action.syncPaneFolder.title", defaultValue: "Sync Current Folder to Other Pane"),
                GotooL10n.text("commandPalette.action.syncPaneFolder.subtitle", defaultValue: "Jump the other pane to the current folder"),
                "arrow.right.to.line", sc(.syncPaneFolder), "syncPaneFolder"
            ),
            (
                GotooL10n.text("commandPalette.action.maximizePane.title", defaultValue: "Maximize / Restore Active Pane"),
                GotooL10n.text("commandPalette.action.maximizePane.subtitle", defaultValue: "Temporarily expand the current pane to full window"),
                "arrow.up.left.and.arrow.down.right", sc(.maximizePane), "maximizePane"
            ),
            (
                GotooL10n.text("commandPalette.action.toggleSync.title", defaultValue: "Dual-Pane Sync Browsing"),
                GotooL10n.text("commandPalette.action.toggleSync.subtitle", defaultValue: "Navigate matching subfolders in both panes together"),
                "arrow.left.arrow.right", sc(.toggleSyncBrowsing), "toggleSync"
            ),
            (
                GotooL10n.text("commandPalette.action.toggleFlatView.title", defaultValue: "Toggle Flat View"),
                GotooL10n.text(
                    "commandPalette.action.toggleFlatView.subtitle",
                    defaultValue: "List all descendant files in the current folder without moving them"
                ),
                "list.bullet.indent", sc(.toggleFlatView), "toggleFlatView"
            ),
            (
                GotooL10n.text("commandPalette.action.toggleFlatViewSelected.title", defaultValue: "Flat View for Selected Folders"),
                GotooL10n.text(
                    "commandPalette.action.toggleFlatViewSelected.subtitle",
                    defaultValue: "List descendant files from only the selected subfolders without moving them"
                ),
                "list.bullet.indent", sc(.toggleFlatViewSelected), "toggleFlatViewSelected"
            ),
            (
                GotooL10n.text("commandPalette.action.syncSelect.title", defaultValue: "Compare & Select Differences…"),
                GotooL10n.text("commandPalette.action.syncSelect.subtitle", defaultValue: "Compare left and right panes and select differing items"),
                "square.split.2x1", "", "syncSelect"
            ),
            (
                GotooL10n.text("commandPalette.action.folderSync.title", defaultValue: "Folder Sync Studio (One-Way / Two-Way)…"),
                GotooL10n.text("commandPalette.action.folderSync.subtitle", defaultValue: "Mirror updates or merge two folders bidirectionally"),
                "arrow.triangle.2.circlepath", sc(.folderSync), "folderSync"
            ),
            (
                GotooL10n.text("commandPalette.action.browseArchive.title", defaultValue: "Browse Selected Archive Contents…"),
                GotooL10n.text(
                    "commandPalette.action.browseArchive.subtitle",
                    defaultValue: "Browse archive entries read-only inline with search, Quick Look, and extraction"
                ),
                "archivebox", "", "browseArchive"
            ),
            (
                GotooL10n.text("commandPalette.action.splitFile.title", defaultValue: "Split File…"),
                GotooL10n.text(
                    "commandPalette.action.splitFile.subtitle",
                    defaultValue: "Split a local file into raw numbered parts (.001) with optional CRC32 checksum"
                ),
                "scissors", "", "splitFile"
            ),
            (
                GotooL10n.text("commandPalette.action.combineFiles.title", defaultValue: "Combine Files…"),
                GotooL10n.text(
                    "commandPalette.action.combineFiles.subtitle",
                    defaultValue: "Recombine numbered part files (.001) with optional CRC32 verification"
                ),
                "doc.on.doc.fill", "", "combineFiles"
            ),
            (
                GotooL10n.text("commandPalette.action.matchSelect.title", defaultValue: "Select by Criteria…"),
                GotooL10n.text("commandPalette.action.matchSelect.subtitle", defaultValue: "Batch select by wildcards, regex, extension, or size"),
                "checklist", sc(.matchSelect), "matchSelect"
            ),
            (
                GotooL10n.text("commandPalette.action.deselectByPattern.title", defaultValue: "Deselect by Pattern…"),
                GotooL10n.text(
                    "commandPalette.action.deselectByPattern.subtitle",
                    defaultValue: "Remove items matching wildcards, regex, extension, or size from selection"
                ),
                "checklist.unchecked", sc(.deselectByPattern), "deselectByPattern"
            ),
            (
                GotooL10n.text("commandPalette.action.invertSelection.title", defaultValue: "Invert Selection"),
                GotooL10n.text("commandPalette.action.invertSelection.subtitle", defaultValue: "Invert the selected items in the current folder"),
                "checkmark.circle.badge.xmark", sc(.invertSelection), "invertSelection"
            ),
            (
                GotooL10n.text("commandPalette.action.selectSameType.title", defaultValue: "Select Same Type"),
                GotooL10n.text(
                    "commandPalette.action.selectSameType.subtitle", defaultValue: "Select all items matching the selected extension or folder type"),
                "doc.on.doc", sc(.selectSameType), "selectSameType"
            ),
            (
                GotooL10n.text("commandPalette.action.quickFilter.title", defaultValue: "Inline Quick Filter"),
                GotooL10n.text("commandPalette.action.quickFilter.subtitle", defaultValue: "Filter the current list live with /"),
                "line.3.horizontal.decrease.circle", sc(.quickFilter), "quickFilter"
            ),
            (
                GotooL10n.text("commandPalette.action.showInfo.title", defaultValue: "Get Info…"),
                GotooL10n.text("commandPalette.action.showInfo.subtitle", defaultValue: "Inspect or edit permissions, Finder comments, and tags"),
                "info.circle", sc(.showInfo), "showInfo"
            ),
            (
                GotooL10n.text("commandPalette.showInspector.title", defaultValue: "Show Inspector"),
                GotooL10n.text("commandPalette.showInspector.subtitle", defaultValue: "Floating live inspector tracking selection and batch metadata"),
                "info.circle.fill",
                sc(.showInspector),
                "showInspector"
            ),
            (
                GotooL10n.text("commandPalette.convertMedia.title", defaultValue: "Convert & Shrink…"),
                GotooL10n.text(
                    "commandPalette.convertMedia.subtitle",
                    defaultValue: "Convert or shrink local images, PDFs, and videos with Undo"
                ),
                "wand.and.rays",
                sc(.convertMedia),
                "convertImages"
            ),
            (
                GotooL10n.text("commandPalette.action.rotateLeft.title", defaultValue: "Rotate Selected Images Left 90°"),
                GotooL10n.text("commandPalette.action.rotateLeft.subtitle", defaultValue: "Re-encode and rotate 90° counter-clockwise via ImageIO"),
                "rotate.left", "", "rotateLeft"
            ),
            (
                GotooL10n.text("commandPalette.action.rotateRight.title", defaultValue: "Rotate Selected Images Right 90°"),
                GotooL10n.text("commandPalette.action.rotateRight.subtitle", defaultValue: "Re-encode and rotate 90° clockwise via ImageIO"),
                "rotate.right", "", "rotateRight"
            ),
            (
                GotooL10n.text("commandPalette.action.toggleStash.title", defaultValue: "Show/Hide Stash Shelf"),
                GotooL10n.text("commandPalette.action.toggleStash.subtitle", defaultValue: "Collect and batch transfer files across folders"),
                "tray.and.arrow.down", sc(.toggleStash), "toggleStash"
            ),
            (
                GotooL10n.text("commandPalette.action.toggleAutoStash.title", defaultValue: "Toggle Auto-Stash New Items"),
                state.settings.autoStashNewItems
                    ? GotooL10n.text(
                        "commandPalette.action.toggleAutoStash.subtitleOn",
                        defaultValue: "Currently On: new files in watched folders enter Stash automatically"
                    )
                    : GotooL10n.text(
                        "commandPalette.action.toggleAutoStash.subtitleOff",
                        defaultValue: "When enabled, new files in watched folders (Downloads by default) enter Stash automatically"
                    ),
                "tray.and.arrow.down.fill", "", "toggleAutoStash"
            ),
            (
                GotooL10n.text("commandPalette.action.smartClassifyStash.title", defaultValue: "Smart Classify & Move Stash Items"),
                GotooL10n.text(
                    "commandPalette.action.smartClassifyStash.subtitle",
                    defaultValue: "Suggest destinations by type, OCR, and bookmarks and batch move"
                ),
                "wand.and.stars", "", "smartClassifyStash"
            ),
            (
                GotooL10n.text("commandPalette.action.installSelectedPackages.title", defaultValue: "Auto-Install Selected Packages to Applications"),
                GotooL10n.text(
                    "commandPalette.action.installSelectedPackages.subtitle",
                    defaultValue: "Open DMG / ZIP / App installers and copy apps to /Applications"
                ),
                "arrow.down.app", "", "installSelectedPackages"
            ),
            (
                GotooL10n.text("commandPalette.action.toggleSidebar.title", defaultValue: "Show/Hide Sidebar"),
                GotooL10n.text("commandPalette.action.toggleSidebar.subtitle", defaultValue: "Expand or collapse the left navigation sidebar"),
                "sidebar.left", sc(.toggleSidebar), "toggleSidebar"
            ),
            (
                GotooL10n.text("commandPalette.showViewOptions.title", defaultValue: "Show View Options"),
                GotooL10n.text(
                    "commandPalette.showViewOptions.subtitle",
                    defaultValue: "Configure per-folder view mode, icon size, list columns, and folder sizes"
                ),
                "slider.horizontal.3",
                sc(.showViewOptions),
                "showViewOptions"
            ),
            (
                GotooL10n.text("commandPalette.action.togglePreview.title", defaultValue: "Show/Hide Preview Inspector"),
                GotooL10n.text("commandPalette.action.togglePreview.subtitle", defaultValue: "Expand or collapse the right Quick Look inspector"),
                "sidebar.right", sc(.togglePreview), "togglePreview"
            ),
            (
                GotooL10n.text("commandPalette.action.toggleHidden.title", defaultValue: "Show/Hide Hidden Files"),
                GotooL10n.text("commandPalette.action.toggleHidden.subtitle", defaultValue: "Toggle visibility of dotfiles"),
                "eye", sc(.toggleHidden), "toggleHidden"
            ),
            (
                GotooL10n.text("commandPalette.action.connectServer.title", defaultValue: "Connect to Server…"),
                GotooL10n.text("commandPalette.action.connectServer.subtitle", defaultValue: "Connect via WebDAV / SFTP / SMB / FTP"),
                "server.rack", sc(.connectServer), "connectServer"
            ),
            (
                GotooL10n.text("commandPalette.action.importServerBookmarks.title", defaultValue: "Import Server Bookmarks…"),
                GotooL10n.text(
                    "commandPalette.action.importServerBookmarks.subtitle",
                    defaultValue: "Import from FileZilla, Cyberduck, Transmit, ForkLift, or ~/.ssh/config"
                ),
                "square.and.arrow.down", "", "importServerBookmarks"
            ),
            (
                GotooL10n.text("commandPalette.action.connectCloudDrive.title", defaultValue: "Connect Cloud Drive (Google Drive / 123Pan)…"),
                GotooL10n.text("commandPalette.action.connectCloudDrive.subtitle", defaultValue: "Connect a Google Drive or 123Pan account"),
                "externaldrive.badge.icloud", sc(.connectCloudDrive), "connectCloudDrive"
            ),
            (
                GotooL10n.text("commandPalette.action.showTasks.title", defaultValue: "Task Queue"),
                GotooL10n.text("commandPalette.action.showTasks.subtitle", defaultValue: "View and manage background transfer and archive tasks"),
                "list.bullet.rectangle", sc(.showTasks), "showTasks"
            ),
            (
                GotooL10n.text("commandPalette.action.calcHash.title", defaultValue: "Calculate File Hash…"),
                "MD5 / SHA-1 / SHA-256 / SHA-512 / CRC32",
                "number.square", sc(.calcHash), "calcHash"
            ),
            (
                GotooL10n.text("commandPalette.action.saveWorkspace.title", defaultValue: "Save Current Workspace…"),
                GotooL10n.text("commandPalette.action.saveWorkspace.subtitle", defaultValue: "Save all tabs and pane layouts as a workspace"),
                "square.stack.3d.up", "", "saveWorkspace"
            ),
            (
                GotooL10n.text("commandPalette.action.openPrefs.title", defaultValue: "Open Settings…"),
                GotooL10n.text("commandPalette.action.openPrefs.subtitle", defaultValue: "Theme, density, motion, and file behavior settings"),
                "gearshape", sc(.openPreferences), "openPrefs"
            ),
            (
                GotooL10n.text("commandPalette.action.openAIPrefs.title", defaultValue: "Open AI & Local Model Settings…"),
                GotooL10n.text(
                    "commandPalette.action.openAIPrefs.subtitle", defaultValue: "Configure privacy boundaries, Ollama / BYOK models, and semantic index"),
                "brain.head.profile", "", "openAIPrefs"
            ),
            (
                GotooL10n.text("commandPalette.action.openPluginPrefs.title", defaultValue: "Open Plugins & Community Settings…"),
                GotooL10n.text(
                    "commandPalette.action.openPluginPrefs.subtitle", defaultValue: "Manage built-in and local plugins, community sources, and permissions"),
                "puzzlepiece.extension", "", "openPluginPrefs"
            ),
            (
                GotooL10n.text("commandPalette.action.openNotificationPrefs.title", defaultValue: "Open Notifications & Alerts Settings…"),
                GotooL10n.text(
                    "commandPalette.action.openNotificationPrefs.subtitle",
                    defaultValue: "Configure task, auto-install, and plugin smart alerts plus quiet hours"
                ),
                "bell.badge", "", "openNotificationPrefs"
            ),
            (
                GotooL10n.text("commandPalette.action.openDeveloperPrefs.title", defaultValue: "Open Developer Settings…"),
                GotooL10n.text(
                    "commandPalette.action.openDeveloperPrefs.subtitle",
                    defaultValue: "Plugin hot-reload dev folders, WebView Inspector, and MCP diagnostics"
                ),
                "hammer", "", "openDeveloperPrefs"
            ),
            (
                GotooL10n.text("commandPalette.action.openServiceHubPrefs.title", defaultValue: "Open Service Hub Overview…"),
                GotooL10n.text(
                    "commandPalette.action.openServiceHubPrefs.subtitle",
                    defaultValue: "Inspect local AI index, Tailscale, MCP, and plugin runtime status"
                ),
                "sparkles", "", "openServiceHubPrefs"
            ),
            (
                GotooL10n.text("commandPalette.action.openDefaultFileManagerPrefs.title", defaultValue: "Default File Manager Settings…"),
                GotooL10n.text(
                    "commandPalette.action.openDefaultFileManagerPrefs.subtitle",
                    defaultValue: "Set Gotoo as the system default file manager or restore Finder"
                ),
                "folder.badge.gearshape", "", "openDefaultFileManagerPrefs"
            ),
            (
                GotooL10n.text("commandPalette.action.openTerminal.title", defaultValue: "Open Current Folder in Terminal"),
                GotooL10n.text(
                    "commandPalette.action.openTerminal.subtitle", defaultValue: "Open a terminal at the current path using your terminal preference"),
                "terminal", sc(.openTerminal), "openTerminal"
            ),
            (
                GotooL10n.text("commandPalette.action.newTerminalSession.title", defaultValue: "New Terminal Tab"),
                GotooL10n.text("commandPalette.action.newTerminalSession.subtitle", defaultValue: "Add a local shell session in the right-panel terminal"),
                "plus.square.on.square", sc(.newTerminalSession), "newTerminalSession"
            ),
            (
                GotooL10n.text("commandPalette.action.closeTerminalSession.title", defaultValue: "Close Terminal Tab"),
                GotooL10n.text("commandPalette.action.closeTerminalSession.subtitle", defaultValue: "Close the active tab in the right-panel terminal"),
                "xmark.square", sc(.closeTerminalSession), "closeTerminalSession"
            ),
            (
                GotooL10n.text("commandPalette.action.sshQuickConnect.title", defaultValue: "SSH Quick Connect…"),
                GotooL10n.text("commandPalette.action.sshQuickConnect.subtitle", defaultValue: "Enter user@host or pick a Tailscale / SSH Config host"),
                "bolt.shield", sc(.sshQuickConnect), "sshQuickConnect"
            ),
            (
                GotooL10n.text("commandPalette.action.terminalHistorySearch.title", defaultValue: "Search Terminal Command History"),
                GotooL10n.text(
                    "commandPalette.action.terminalHistorySearch.subtitle", defaultValue: "Search history and remembered commands in the current terminal"),
                "clock.arrow.circlepath", "⌃R", "terminalHistorySearch"
            ),
            (
                GotooL10n.text("commandPalette.action.refreshTailscale.title", defaultValue: "Refresh Tailscale Servers"),
                GotooL10n.text("commandPalette.action.refreshTailscale.subtitle", defaultValue: "Reload Tailscale peer online status and ~/.ssh/config"),
                "bolt.horizontal.circle", "", "refreshTailscale"
            ),
            (
                GotooL10n.text("commandPalette.action.toggleRemoteSidebarSection.title", defaultValue: "Show/Hide Sidebar \"Remote Servers\" Section"),
                GotooL10n.text(
                    "commandPalette.action.toggleRemoteSidebarSection.subtitle", defaultValue: "Toggle visibility of the Remote Servers sidebar section"),
                "server.rack", "", "toggleRemoteSidebarSection"
            ),
            (
                GotooL10n.text("commandPalette.action.toggleTailscaleSidebarSection.title", defaultValue: "Show/Hide Sidebar \"Tailscale\" Section"),
                GotooL10n.text(
                    "commandPalette.action.toggleTailscaleSidebarSection.subtitle", defaultValue: "Toggle visibility of the Tailscale sidebar section"),
                "bolt.horizontal.circle", "", "toggleTailscaleSidebarSection"
            ),
            (
                GotooL10n.text("commandPalette.action.toggleShowHiddenSidebarItems.title", defaultValue: "Show/Hide Hidden Sidebar Items"),
                GotooL10n.text(
                    "commandPalette.action.toggleShowHiddenSidebarItems.subtitle",
                    defaultValue: "Temporarily reveal or hide individually hidden sidebar items"
                ),
                "eye.slash", "", "toggleShowHiddenSidebarItems"
            ),
            (
                GotooL10n.text("commandPalette.action.unhideAllSidebarItems.title", defaultValue: "Restore All Hidden Sidebar Items"),
                GotooL10n.text("commandPalette.action.unhideAllSidebarItems.subtitle", defaultValue: "Unhide all individually hidden sidebar items"),
                "arrow.uturn.backward.circle", "", "unhideAllSidebarItems"
            ),
            (
                GotooL10n.text("commandPalette.action.toggleRightPlugin.title", defaultValue: "Show/Hide Right-Panel Plugin"),
                GotooL10n.text("commandPalette.action.toggleRightPlugin.subtitle", defaultValue: "Expand or switch the right panel to an enabled plugin"),
                "puzzlepiece.extension", sc(.toggleRightPlugin), "toggleRightPlugin"
            ),
            (
                GotooL10n.text("commandPalette.action.toggleRightTerminal.title", defaultValue: "Show/Hide Built-in Right Terminal"),
                GotooL10n.text("commandPalette.action.toggleRightTerminal.subtitle", defaultValue: "Expand or switch the right panel to the built-in terminal"),
                "terminal.fill", sc(.toggleRightTerminal), "toggleRightTerminal"
            ),
            (
                GotooL10n.text("commandPalette.action.openExternalTerminal.title", defaultValue: "Open Current Folder in External Terminal"),
                GotooL10n.text(
                    "commandPalette.action.openExternalTerminal.subtitle", defaultValue: "Open the current folder in your chosen external terminal app"),
                "arrow.up.forward.app", "", "openExternalTerminal"
            ),
            (
                GotooL10n.text("commandPalette.action.openEditor.title", defaultValue: "Open Current Item in Editor"),
                GotooL10n.text("commandPalette.action.openEditor.subtitle", defaultValue: "Open with the code/text editor configured in Settings"),
                "chevron.left.forwardslash.chevron.right", "", "openEditor"
            ),
            (
                GotooL10n.text("commandPalette.action.editPath.title", defaultValue: "Go to Path…"),
                GotooL10n.text("commandPalette.action.editPath.subtitle", defaultValue: "Enter an absolute path to jump directly to a folder"),
                "arrow.turn.down.right", sc(.focusPath), "editPath"
            ),
            (
                GotooL10n.text("commandPalette.action.refresh.title", defaultValue: "Refresh Current Folder"),
                GotooL10n.text("commandPalette.action.refresh.subtitle", defaultValue: "Reload the file list in the active pane"),
                "arrow.clockwise", sc(.refresh), "refresh"
            ),
            (
                GotooL10n.text("menu.go.goToFolder", defaultValue: "Go to Folder…", comment: "Go to folder command palette item"),
                GotooL10n.text(
                    "commandPalette.action.goToFolder.subtitle",
                    defaultValue: "Open floating Go to Folder panel with live candidates and recent history",
                    comment: "Subtitle for Go to Folder command in Command Palette"
                ),
                "folder.badge.magnifyingglass",
                sc(.goToFolder),
                "goToFolder"
            ),
            (
                GotooL10n.text("menu.go.directoryHotlist", defaultValue: "Directory Hotlist…", comment: "Directory hotlist command palette item"),
                GotooL10n.text(
                    "commandPalette.action.directoryHotlist.subtitle",
                    defaultValue: "Open Ctrl+D directory hotlist to switch single or paired dual-pane folders",
                    comment: "Subtitle for Directory Hotlist command in Command Palette"
                ),
                "star.square.on.square",
                sc(.openDirectoryHotlist),
                "openDirectoryHotlist"
            ),
            (
                GotooL10n.text("commandPalette.action.copyFileDetails.title", defaultValue: "Copy File Details"),
                GotooL10n.text(
                    "commandPalette.action.copyFileDetails.subtitle",
                    defaultValue: "Copy selected items or current folder listing to the clipboard as TSV"
                ),
                "doc.on.clipboard",
                "",
                "copyFileDetails"
            ),
            (
                GotooL10n.text("commandPalette.action.exportDirectoryListing.title", defaultValue: "Export Directory Listing…"),
                GotooL10n.text(
                    "commandPalette.action.exportDirectoryListing.subtitle",
                    defaultValue: "Save selected items or current folder listing as TSV, CSV, Markdown, or plain text"
                ),
                "square.and.arrow.up",
                "",
                "exportDirectoryListing"
            ),
        ]
        for (title, sub, icon, shortcutText, key) in actions {
            list.append(Command(title: title, subtitle: sub, icon: icon, shortcut: shortcutText, payload: .action(key)))
        }

        // 2.15 已保存的 Synclets（一键后台同步）
        let syncPresets =
            state.syncPresets.isEmpty
            ? (SyncPresetStore.cachedPresets(for: state.syncPresetFileURL) ?? [])
            : state.syncPresets
        for preset in syncPresets {
            let isRunning = SyncletService.shared.isRunning(presetID: preset.id)
            let statusPart: String
            if isRunning {
                statusPart = GotooL10n.text("synclet.palette.running", defaultValue: "Running")
            } else if preset.schedule.isAutomatic && preset.isSchedulePaused {
                statusPart = GotooL10n.text("synclet.palette.paused", defaultValue: "Paused")
            } else {
                statusPart = preset.schedule.localizedTitle
            }
            let title = String(
                format: GotooL10n.text("commandPalette.action.runSynclet.title", defaultValue: "Run Synclet: %@"),
                preset.name
            )
            let subtitle = "\(preset.mode.localizedTitle) · \(statusPart)"
            list.append(
                Command(
                    title: title,
                    subtitle: subtitle,
                    icon: isRunning ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.triangle.2.circlepath",
                    shortcut: "",
                    payload: .action("runSynclet:\(preset.id.uuidString)")
                )
            )
        }

        // 2.2 已启用的右栏插件快捷入口
        let enabledRightPlugins = PluginManager.shared.enabledRightPanelPlugins
        let primaryPluginID = state.settings.pluginSystem.activeRightPanelPluginID ?? enabledRightPlugins.first?.id
        for plugin in enabledRightPlugins {
            let trimmedDesc = plugin.localizedDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let subtitle =
                trimmedDesc.isEmpty
                ? String(
                    format: GotooL10n.text("commandPalette.plugin.openSubtitle", defaultValue: "Open \"%@\" plugin in the right panel"),
                    plugin.tabTitle
                )
                : trimmedDesc
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.plugin.openTitle", defaultValue: "Open Plugin: %@"),
                        plugin.localizedName
                    ),
                    subtitle: subtitle,
                    icon: plugin.resolvedSymbolName,
                    shortcut: plugin.id == primaryPluginID ? sc(.toggleRightPlugin) : "",
                    payload: .action("openPlugin:\(plugin.id)")
                )
            )
        }

        let ejectSubtitle: String
        let defaultEjectSubtitle = GotooL10n.text(
            "commandPalette.eject.defaultSubtitle",
            defaultValue: "Eject the removable external disk for the current pane"
        )
        if let pane = state.activePane,
            pane.activeCloudAccountID == nil,
            pane.activeServerID == nil,
            pane.currentURL.isFileURL
        {
            let panePath = pane.currentURL.standardizedFileURL.path
            let matchedVol = state.cachedVolumeInfos
                .filter { vol in
                    let vp = vol.url.standardizedFileURL.path
                    if vp == "/" { return panePath.hasPrefix("/") }
                    return panePath == vp || panePath.hasPrefix(vp + "/")
                }
                .max { $0.url.standardizedFileURL.path.count < $1.url.standardizedFileURL.path.count }
            if let vol = matchedVol, vol.isEjectable && !vol.isStartupDisk {
                ejectSubtitle = String(
                    format: GotooL10n.text("commandPalette.eject.namedSubtitle", defaultValue: "Eject \"%@\""),
                    vol.name
                )
            } else {
                ejectSubtitle = defaultEjectSubtitle
            }
        } else {
            ejectSubtitle = defaultEjectSubtitle
        }
        list.append(
            Command(
                title: GotooL10n.text("commandPalette.eject.title", defaultValue: "Eject Current External Disk"),
                subtitle: ejectSubtitle,
                icon: "eject.fill",
                shortcut: "",
                payload: .action("ejectActiveVolume")
            ))
        list.append(
            Command(
                title: GotooL10n.text("commandPalette.ejectTemp.title", defaultValue: "Eject Temporary Disk Images"),
                subtitle: GotooL10n.text(
                    "commandPalette.ejectTemp.subtitle",
                    defaultValue: "Safely eject all DMG / ISO disk images mounted by apps"
                ),
                icon: "eject.circle",
                shortcut: sc(.ejectAllAppDiskImages),
                payload: .action("ejectAllAppDiskImages")
            ))

        // 2.5 已连接的云盘账号快捷跳转
        let orderedCloudAccounts =
            state.settings.cloudAccounts.filter { $0.provider == .googleDrive }
            + state.settings.cloudAccounts.filter { $0.provider != .googleDrive }
        for acc in orderedCloudAccounts {
            let sub = acc.accountIdentifier.isEmpty ? acc.provider.localizedTitle : "\(acc.provider.localizedTitle) · \(acc.accountIdentifier)"
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.cloud.openTitle", defaultValue: "Open Cloud Drive: %@ (%@)"),
                        acc.displayName,
                        acc.provider.localizedTitle
                    ),
                    subtitle: sub,
                    icon: acc.provider.symbolName,
                    shortcut: "",
                    payload: .action("cloudAccount:\(acc.id.uuidString)")
                ))
        }

        for ql in state.settings.quickLaunchItems where ql.isEnabled {
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.quickLaunch.title", defaultValue: "Quick Launch: %@"),
                        ql.name
                    ),
                    subtitle: "\(ql.kind.localizedTitle) · \(ql.target)",
                    icon: ql.symbolName,
                    shortcut: ql.shortcut?.displayString ?? "",
                    payload: .action("quickLaunch:\(ql.id.uuidString)")
                ))
        }

        let customAIBadge = GotooL10n.text("commandPalette.customAI.badge", defaultValue: "AI")
        for customCmd in state.settings.ai.customAICommands where customCmd.isEnabled && !customCmd.title.isEmpty && !customCmd.promptTemplate.isEmpty {
            list.append(
                Command(
                    title: customCmd.title,
                    subtitle: customCmd.promptTemplate,
                    icon: customCmd.iconName,
                    shortcut: customAIBadge,
                    payload: .customAICommand(customCmd.id)
                ))
        }

        for tpl in state.settings.newFileTemplates where tpl.isEnabled {
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.template.newTitle", defaultValue: "New %@"),
                        tpl.name
                    ),
                    subtitle: String(
                        format: GotooL10n.text("commandPalette.template.subtitle", defaultValue: "Template: %@"),
                        tpl.fileNamePattern
                    ),
                    icon: "doc.badge.plus",
                    shortcut: "",
                    payload: .action("newTemplate:\(tpl.id.uuidString)")
                ))
        }

        // 2.55 项目集线器与网页书签索引
        list.append(
            Command(
                title: GotooL10n.text("palette.action.newProjectHub", defaultValue: "New Project Hub…"),
                subtitle: GotooL10n.text(
                    "palette.action.newProjectHub.subtitle", defaultValue: "Create a virtual page to group local, cloud, and web resources"),
                icon: ProjectHub.defaultIconName,
                shortcut: "",
                payload: .action("newProjectHub")
            ))
        for hub in state.settings.projectHubs {
            list.append(
                Command(
                    title: hub.name,
                    subtitle: String(
                        format: GotooL10n.text("palette.hub.subtitle", defaultValue: "Project Hub · %d items"),
                        hub.items.count
                    ),
                    icon: hub.iconName,
                    shortcut: "",
                    payload: .navigate(hub.hubURL)
                ))
            for item in hub.items {
                if let url = item.resolvedURL {
                    list.append(
                        Command(
                            title: item.displayTitle,
                            subtitle: "\(hub.name) · \(item.displaySubtitle)",
                            icon: item.symbolName,
                            shortcut: "",
                            payload: .navigate(url)
                        ))
                }
            }
        }
        for bm in state.settings.bookmarks where bm.isWebLink {
            if let webURL = bm.resolvedWebURL {
                let tagSuffix = bm.tags.isEmpty ? "" : " · \(bm.tags.joined(separator: ", "))"
                list.append(
                    Command(
                        title: bm.displayTitle,
                        subtitle: "\(bm.displaySubtitle ?? webURL.host ?? webURL.absoluteString)\(tagSuffix)",
                        icon: bm.isStarred ? "star.fill" : "globe",
                        shortcut: "",
                        payload: .navigate(webURL)
                    ))
            }
        }

        // 2.6 Tailscale / SSH 主机直连（自动排除本机、同机伴生节点与 Colima/Lima 本地 VM）
        let localIdentity = LocalHostIdentity.current(tailscale: state.tailscaleStatus)
        for node in state.tailscaleStatus.onlinePeers where !localIdentity.shouldExcludeFromRemoteDiscovery(tailscaleNode: node) {
            let tag =
                node.supportsTailscaleSSH
                ? "Tailscale SSH"
                : (node.ipv4 ?? GotooL10n.text("commandPalette.tailscale.online", defaultValue: "Online"))
            list.append(
                Command(
                    title: "Tailscale SSH · \(node.hostName)",
                    subtitle: "\(node.preferredConnectHost) · \(tag)",
                    icon: node.symbolName,
                    shortcut: "",
                    payload: .action("tailscaleSSH:\(node.id)")
                ))
        }
        list.append(contentsOf: Self.savedServerCommands(for: state.settings.savedServers))
        if state.settings.showSSHConfigHosts {
            for entry in state.sshConfigHosts where !localIdentity.shouldExcludeFromRemoteDiscovery(sshConfigHost: entry) {
                list.append(
                    Command(
                        title: "SSH · \(entry.alias)",
                        subtitle: entry.subtitle,
                        icon: "terminal.fill",
                        shortcut: "",
                        payload: .action("sshConfig:\(entry.alias)")
                    ))
            }
        }

        // 3. 五种视图
        let viewActions: [ShortcutActionID] = [.viewList, .viewIcons, .viewGallery, .viewColumns, .viewSpatial]
        for (idx, mode) in ViewMode.allCases.enumerated() {
            let shortcutText = viewActions[safe: idx].map { sc($0) } ?? "⌘\(idx + 1)"
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.viewMode.title", defaultValue: "Switch to %@ View"),
                        mode.localizedTitle
                    ),
                    subtitle: GotooL10n.text("commandPalette.viewMode.subtitle", defaultValue: "View Mode"),
                    icon: mode.symbol,
                    shortcut: shortcutText,
                    payload: .viewMode(mode)
                ))
        }

        // 3.5 多窗格分屏布局
        for layout in PaneLayout.allCases {
            let layoutSub: String
            switch layout {
            case .single:
                layoutSub = GotooL10n.text("commandPalette.layout.single", defaultValue: "Switch to single-pane view")
            case .vertical:
                layoutSub = GotooL10n.text("commandPalette.layout.vertical", defaultValue: "Side-by-side dual panes")
            case .horizontal:
                layoutSub = GotooL10n.text("commandPalette.layout.horizontal", defaultValue: "Top-and-bottom stacked panes")
            case .quartered:
                layoutSub = GotooL10n.text("commandPalette.layout.quartered", defaultValue: "2×2 four-pane grid layout")
            case .leftOneRightTwo:
                layoutSub = GotooL10n.text("commandPalette.layout.leftOneRightTwo", defaultValue: "One left pane + two stacked right panes")
            case .leftTwoRightOne:
                layoutSub = GotooL10n.text("commandPalette.layout.leftTwoRightOne", defaultValue: "Two stacked left panes + one right pane")
            case .topOneBottomTwo:
                layoutSub = GotooL10n.text("commandPalette.layout.topOneBottomTwo", defaultValue: "One top pane + two side-by-side bottom panes")
            case .topTwoBottomOne:
                layoutSub = GotooL10n.text("commandPalette.layout.topTwoBottomOne", defaultValue: "Two top panes + one bottom pane")
            }
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.layout.title", defaultValue: "Pane Layout: %@"),
                        layout.displayName
                    ),
                    subtitle: layoutSub,
                    icon: layout.symbol,
                    shortcut: "",
                    payload: .layout(layout)
                ))
        }

        // 4. 最近访问文件夹、工作区与书签
        let activeEntryPaths = Set(activeEntries.prefix(60).map { $0.url.standardizedFileURL.path })
        let recentBadge = GotooL10n.text(
            "commandPalette.recentFolder.badge",
            defaultValue: "Recent",
            comment: "Badge for recent folder items in Command Palette"
        )
        let recentTitlePrefix = GotooL10n.text(
            "commandPalette.recentFolder.titlePrefix",
            defaultValue: "Recent Folder: ",
            comment: "Title prefix for recent folder items in Command Palette"
        )
        var seenRecentPaths = Set<String>()
        for rawPath in state.settings.recentLocations {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let url = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).standardizedFileURL
            guard !activeEntryPaths.contains(url.path), seenRecentPaths.insert(url.path).inserted else { continue }
            let name = url.path == "/" ? "/" : url.lastPathComponent
            let subtitle = PathCompletionEngine.formatPath(url, homeDirectory: home, preferTilde: true, appendTrailingSlash: false)
            list.append(
                Command(
                    title: "\(recentTitlePrefix)\(name)",
                    subtitle: subtitle,
                    icon: "clock.arrow.circlepath",
                    shortcut: recentBadge,
                    payload: .navigate(url)
                ))
        }
        for ws in state.settings.workspaces {
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.workspace.title", defaultValue: "Workspace: %@"),
                        ws.name
                    ),
                    subtitle: String(
                        format: GotooL10n.text("commandPalette.workspace.subtitle", defaultValue: "Restore %d tab(s)"),
                        ws.tabs.count
                    ),
                    icon: ws.iconName,
                    shortcut: "",
                    payload: .workspace(ws.id)
                ))
        }
        for bm in state.settings.bookmarks {
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.bookmark.title", defaultValue: "Bookmark: %@"),
                        bm.title
                    ),
                    subtitle: bm.path,
                    icon: "bookmark.fill",
                    shortcut: "",
                    payload: .navigate(URL(fileURLWithPath: bm.path))
                ))
        }

        // 5. 系统位置
        let locs: [(URL, String, String)] = [
            (home, GotooL10n.text("commandPalette.location.home", defaultValue: "Home"), "house.fill"),
            (home.appendingPathComponent("Desktop"), GotooL10n.text("commandPalette.location.desktop", defaultValue: "Desktop"), "menubar.dock.rectangle"),
            (home.appendingPathComponent("Documents"), GotooL10n.text("commandPalette.location.documents", defaultValue: "Documents"), "doc.fill"),
            (
                home.appendingPathComponent("Downloads"), GotooL10n.text("commandPalette.location.downloads", defaultValue: "Downloads"),
                "arrow.down.circle.fill"
            ),
            (
                URL(fileURLWithPath: "/Applications"), GotooL10n.text("commandPalette.location.applications", defaultValue: "Applications"),
                "square.grid.2x2.fill"
            ),
        ]
        for (u, name, icon) in locs {
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.location.goTo", defaultValue: "Go to %@"),
                        name
                    ),
                    subtitle: u.path,
                    icon: icon,
                    shortcut: "",
                    payload: .navigate(u)
                ))
        }

        // 6. 主题预设与外观
        list.append(
            Command(
                title: GotooL10n.text("commandPalette.theme.toggleDarkMode.title", defaultValue: "Toggle Dark / Light Mode"),
                subtitle: GotooL10n.text("commandPalette.theme.toggleDarkMode.subtitle", defaultValue: "Switch between dark and light appearance"),
                icon: "moon.circle",
                shortcut: sc(.toggleDarkMode),
                payload: .toggleDarkMode
            ))
        for preset in ThemePreset.allCases {
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.theme.presetTitle", defaultValue: "Theme: %@"),
                        preset.localizedTitle
                    ),
                    subtitle: preset.subtitle,
                    icon: "paintpalette",
                    shortcut: "",
                    payload: .theme(preset)
                ))
        }
        for appMode in AppearanceMode.allCases {
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.appearance.title", defaultValue: "Appearance: %@"),
                        appMode.localizedTitle
                    ),
                    subtitle: GotooL10n.text("commandPalette.appearance.subtitle", defaultValue: "Switch Light / Dark / System appearance"),
                    icon: "circle.lefthalf.filled",
                    shortcut: "",
                    payload: .appearance(appMode)
                ))
        }
        for d in DensityMode.allCases {
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.density.title", defaultValue: "List Density: %@"),
                        d.localizedTitle
                    ),
                    subtitle: GotooL10n.text("commandPalette.density.subtitle", defaultValue: "Adjust row height and spacing rhythm"),
                    icon: "line.3.horizontal",
                    shortcut: "",
                    payload: .density(d)
                ))
        }

        // 7. 排序方式 / 分组显示 / 文件夹排位
        let sortShortcutMap: [SortKey: ShortcutActionID] = [
            .name: .sortByName,
            .kind: .sortByKind,
            .date: .sortByDate,
            .size: .sortBySize,
        ]
        for key in SortKey.allCases {
            let shortcutText = sortShortcutMap[key].map { sc($0) } ?? ""
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.sort.byTitle", defaultValue: "Sort: By %@"),
                        key.localizedTitle
                    ),
                    subtitle: String(
                        format: GotooL10n.text("commandPalette.sort.bySubtitle", defaultValue: "Switch to or reverse %@ sorting"),
                        key.localizedTitle
                    ),
                    icon: key.symbolName,
                    shortcut: shortcutText,
                    payload: .sortKey(key)
                ))
        }
        list.append(
            Command(
                title: GotooL10n.text("commandPalette.sort.reverse.title", defaultValue: "Reverse Sort Direction (Asc / Desc)"),
                subtitle: GotooL10n.text("commandPalette.sort.reverse.subtitle", defaultValue: "Toggle ascending or descending order in the current folder"),
                icon: "arrow.up.arrow.down",
                shortcut: sc(.toggleSortDirection),
                payload: .action("toggleSortDirection")
            ))
        for g in GroupByKey.allCases {
            let groupShortcut: String
            switch g {
            case .none: groupShortcut = sc(.groupByNone)
            case .kind: groupShortcut = sc(.groupByKind)
            case .dateAdded: groupShortcut = sc(.groupByDateAdded)
            default: groupShortcut = ""
            }
            list.append(
                Command(
                    title: g == .none
                        ? GotooL10n.text("commandPalette.group.noneTitle", defaultValue: "Group By: None")
                        : String(
                            format: GotooL10n.text("commandPalette.group.byTitle", defaultValue: "Group By: %@"),
                            g.localizedTitle
                        ),
                    subtitle: String(
                        format: GotooL10n.text("commandPalette.group.bySubtitle", defaultValue: "Group items by %@ in list and icon views"),
                        g.localizedTitle
                    ),
                    icon: g.symbolName,
                    shortcut: groupShortcut,
                    payload: .groupBy(g)
                ))
        }
        for fp in FolderPlacement.allCases {
            list.append(
                Command(
                    title: String(
                        format: GotooL10n.text("commandPalette.folderPlacement.title", defaultValue: "Folder Placement: %@"),
                        fp.localizedTitle
                    ),
                    subtitle: GotooL10n.text("commandPalette.folderPlacement.subtitle", defaultValue: "Adjust how folders are ordered alongside files"),
                    icon: "folder",
                    shortcut: "",
                    payload: .folderPlacement(fp)
                ))
        }
        list.append(
            Command(
                title: GotooL10n.text("commandPalette.sort.saveDefault.title", defaultValue: "Set Current Sort as Global Default"),
                subtitle: GotooL10n.text("commandPalette.sort.saveDefault.subtitle", defaultValue: "Newly opened folders will inherit this sort and grouping"),
                icon: "checkmark.seal",
                shortcut: "",
                payload: .action("saveSortAsDefault")
            ))
        list.append(
            Command(
                title: GotooL10n.text("commandPalette.sort.resetFolder.title", defaultValue: "Reset Current Folder to Default Sort"),
                subtitle: GotooL10n.text("commandPalette.sort.resetFolder.subtitle", defaultValue: "Clear custom sort memory for this folder"),
                icon: "arrow.uturn.backward",
                shortcut: "",
                payload: .action("resetFolderSort")
            ))

        allCommands = list
    }

    internal static func savedServerCommands(for servers: [ServerConnectionConfig]) -> [Command] {
        var commands: [Command] = []
        for srv in servers {
            let endpoint = "\(srv.username.isEmpty ? "" : "\(srv.username)@")\(srv.host):\(srv.port)"
            var subtitleParts: [String] = [srv.kind.rawValue, endpoint]
            let groupDisplay = srv.groupPathDisplayString
            if !groupDisplay.isEmpty {
                subtitleParts.append(groupDisplay)
            }
            let subtitle = subtitleParts.joined(separator: " · ")

            if srv.kind != .ssh {
                commands.append(
                    Command(
                        title: String(
                            format: GotooL10n.text(
                                "commandPalette.remote.savedServerTitle",
                                defaultValue: "Open Server: %@"
                            ),
                            srv.name
                        ),
                        subtitle: subtitle,
                        icon: "server.rack",
                        shortcut: "",
                        payload: .action("connectSavedServer:\(srv.id.uuidString)")
                    ))
            }

            if srv.kind == .ssh || srv.kind == .sftp {
                commands.append(
                    Command(
                        title: String(
                            format: GotooL10n.text("commandPalette.ssh.savedTitle", defaultValue: "SSH Connect: %@"),
                            srv.name
                        ),
                        subtitle: subtitle,
                        icon: "terminal",
                        shortcut: "",
                        payload: .action("sshSavedServer:\(srv.id.uuidString)")
                    ))
            }
        }
        return commands
    }

    private func setSemanticLoading(_ loading: Bool) {
        guard isSemanticSearching != loading else { return }
        isSemanticSearching = loading
        semanticSpinner.isHidden = !loading
        if loading {
            semanticSpinner.startAnimation(nil)
        } else {
            semanticSpinner.stopAnimation(nil)
        }
        let cw = searchContainer.frame.width
        if cw > 0 {
            let spinnerReserved: CGFloat = loading ? 24 : 0
            searchField.frame = NSRect(x: 30, y: 3, width: max(80, cw - 38 - spinnerReserved), height: 26)
            semanticSpinner.frame = NSRect(x: cw - 24, y: 8, width: 16, height: 16)
        }
    }

    public func applyFilter(query overrideQuery: String? = nil) {
        let q = (overrideQuery ?? searchField.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        semanticTask?.cancel()
        semanticTask = nil
        searchGeneration &+= 1
        let generation = searchGeneration
        semanticCommands = []

        let isAIMode = q.hasPrefix(">")
        updateAIStatusBannerVisibility(isAIMode: isAIMode)

        if q.isEmpty {
            setSemanticLoading(false)
            filtered = allCommands
        } else if isAIMode {
            setSemanticLoading(false)
            let stripped = String(q.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            if stripped.isEmpty {
                filtered = buildAIOrganizeStarterCommands()
            } else {
                var results: [Command] = []
                if let intentCmd = buildIntentCommandIfApplicable(for: q) {
                    results.append(intentCmd)
                }
                let candidates = buildAIOrganizeStarterCommands(historyLimit: nil)
                let matchedStarters = candidates.enumerated().compactMap { idx, cmd -> (Command, Int, Int)? in
                    let score = fuzzyScore(query: stripped, title: cmd.title, subtitle: cmd.subtitle)
                    return score > 0 ? (cmd, score, idx) : nil
                }.sorted { lhs, rhs in
                    if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                    return lhs.2 < rhs.2
                }.map(\.0)
                results.append(contentsOf: matchedStarters)
                filtered = results
            }
        } else {
            var base =
                allCommands
                .compactMap { cmd -> (Command, Int)? in
                    let score = fuzzyScore(query: q, title: cmd.title, subtitle: cmd.subtitle)
                    return score > 0 ? (cmd, score) : nil
                }
                .sorted { $0.1 > $1.1 }
                .map(\.0)

            let intentCmd = buildIntentCommandIfApplicable(for: q)
            if let intentCmd {
                base.insert(intentCmd, at: 0)
            }
            filtered = base

            if let onAsyncSemanticSearch, q.count >= 2 && !q.hasPrefix(">") {
                setSemanticLoading(true)
                semanticTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(85))
                    guard !Task.isCancelled else { return }
                    let hits = await onAsyncSemanticSearch(q)
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak self] in
                        guard let self, self.searchGeneration == generation else { return }
                        self.setSemanticLoading(false)
                        self.semanticCommands = hits.prefix(8).map { hit in
                            Command(
                                title: hit.fileName,
                                subtitle: "[\(hit.matchReason)] \(hit.url.deletingLastPathComponent().lastPathComponent)/ — \(hit.snippet)",
                                icon: "sparkles",
                                shortcut: GotooL10n.text("commandPalette.semantic.badge", defaultValue: "Semantic"),
                                payload: .navigate(hit.url)
                            )
                        }
                        self.mergeFilteredWithSemantic(query: q)
                    }
                }
            } else {
                setSemanticLoading(false)
            }
        }
        table.reloadData()
        emptyLabel.isHidden = !filtered.isEmpty
        if !filtered.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            table.scrollRowToVisible(0)
        }
        updateFooterHint(isAIMode: isAIMode)
        bottomFade.refreshVisibility()
        announceFilterResults(isSemanticUpdate: false)
    }

    private func updateAIStatusBannerVisibility(isAIMode: Bool) {
        let wasHidden = aiStatusBanner.isHidden
        aiStatusBanner.isHidden = !isAIMode
        if wasHidden != aiStatusBanner.isHidden {
            layoutSubtree()
        }
        guard isAIMode else {
            aiStatusGeneration &+= 1
            aiStatusTask?.cancel()
            aiStatusTask = nil
            announcementService.cancelPending(for: .commandPaletteAIStatus)
            return
        }

        let dirKey = activeDirectory?.standardizedFileURL.path ?? ""
        if currentAIReadiness == nil || lastProbedAIDirectoryPath != dirKey {
            lastProbedAIDirectoryPath = dirKey
            let aiSettings = AppState.shared.settings.ai
            let quick = AIWorkspaceCoordinator.quickOrganizeReadiness(
                for: activeDirectory,
                settings: aiSettings,
                cloudAPIKey: KeychainHelper.loadPassword(account: "gotoo-ai-cloud-key")
            )
            currentAIReadiness = quick
            let shouldAnnounceQuick = (onProbeAIStatus == nil) && !quick.isProbing
            updateAIStatusBannerAppearance(announce: shouldAnnounceQuick)

            aiStatusTask?.cancel()
            aiStatusGeneration &+= 1
            let gen = aiStatusGeneration
            if let onProbeAIStatus {
                let targetDir = activeDirectory
                aiStatusTask = Task { [weak self] in
                    let status = await onProbeAIStatus(targetDir)
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak self] in
                        guard let self, self.aiStatusGeneration == gen, !self.aiStatusBanner.isHidden else { return }
                        self.currentAIReadiness = status
                        self.updateAIStatusBannerAppearance(announce: true)
                        let curQ = self.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        if curQ.hasPrefix(">") && String(curQ.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self.filtered = self.buildAIOrganizeStarterCommands()
                            self.table.reloadData()
                            if !self.filtered.isEmpty && self.table.selectedRow < 0 {
                                self.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                            }
                        }
                    }
                }
            }
        } else {
            let shouldAnnounceCached = wasHidden && (onProbeAIStatus == nil) && (currentAIReadiness?.isProbing == false)
            updateAIStatusBannerAppearance(announce: shouldAnnounceCached)
        }
    }

    private func updateAIStatusBannerAppearance(
        theme: ResolvedTheme = AppState.shared.resolvedTheme,
        announce: Bool = false
    ) {
        let status = currentAIReadiness
        let message =
            status?.bannerMessage
            ?? GotooL10n.text(
                "commandPalette.aiStatus.probing",
                defaultValue: "Checking AI model configuration and current folder permissions…"
            )
        let isMissingModels = (status != nil && !status!.isProbing && !status!.hasConfiguredAnyExternalModel)
        let shouldAnnounce =
            announce
            && (isPaletteOpen || isVisible)
            && !aiStatusBanner.isHidden
            && status != nil
            && !status!.isProbing
            && lastAnnouncedAIStatusMessage != message
        let priority: NSAccessibilityPriorityLevel = isMissingModels ? .high : .medium
        aiStatusLabel.setAccessibleStatus(
            message,
            priority: priority,
            channel: .commandPaletteAIStatus,
            service: announcementService,
            element: self,
            announce: shouldAnnounce
        )
        if shouldAnnounce {
            lastAnnouncedAIStatusMessage = message
        }
        if isMissingModels {
            aiStatusBanner.backgroundColor = theme.warning.withAlphaComponent(theme.isDark ? 0.14 : 0.10)
            aiStatusBanner.borderColor = theme.warning.withAlphaComponent(theme.isDark ? 0.36 : 0.28)
            aiStatusIcon.symbolName = "exclamationmark.triangle.fill"
            aiStatusIcon.tintColor = theme.warning
            aiStatusLabel.textColor = theme.inkPrimary
            aiStatusActionBtn.style = .neutral
        } else {
            aiStatusBanner.backgroundColor = container.isUsingLiquidGlass ? .clear : theme.controlBg
            aiStatusBanner.borderColor = theme.hairline.scalingAlpha(by: 0.65)
            aiStatusIcon.symbolName = "sparkles"
            aiStatusIcon.tintColor = theme.accent
            aiStatusLabel.textColor = theme.inkSecondary
            aiStatusActionBtn.style = .ghost
        }
        aiStatusBanner.needsDisplay = true
        aiStatusIcon.needsDisplay = true
        aiStatusActionBtn.needsDisplay = true
    }

    private func buildCustomAICommandsForAIMode() -> [Command] {
        let customBadge = GotooL10n.text("commandPalette.customAI.badge", defaultValue: "AI")
        return AppState.shared.settings.ai.customAICommands
            .filter { $0.isEnabled && !$0.title.isEmpty && !$0.promptTemplate.isEmpty }
            .map { cmd in
                Command(
                    title: cmd.title,
                    subtitle: cmd.promptTemplate,
                    icon: cmd.iconName,
                    shortcut: customBadge,
                    payload: .customAICommand(cmd.id)
                )
            }
    }

    private func buildPromptHistoryCommandsForAIMode(limit: Int?) -> [Command] {
        let ordered = AppState.shared.settings.ai.orderedPromptHistory
        let slice = limit.map { Array(ordered.prefix($0)) } ?? ordered
        let pinnedBadge = GotooL10n.text("commandPalette.aiHistory.pinnedBadge", defaultValue: "Pinned")
        let recentBadge = GotooL10n.text("commandPalette.aiHistory.recentBadge", defaultValue: "Recent")
        let historyHint = GotooL10n.text(
            "commandPalette.aiHistory.subtitleHint",
            defaultValue: "⌘S Save · ⌘P Pin · ⌘⌫ Delete"
        )
        return slice.map { entry in
            let subtitle: String
            if let folderName = entry.targetFolderName, !folderName.isEmpty {
                subtitle = "\(folderName) · \(historyHint)"
            } else {
                subtitle = historyHint
            }
            return Command(
                title: entry.prompt,
                subtitle: subtitle,
                icon: entry.isPinned ? "pin.fill" : "clock.arrow.circlepath",
                shortcut: entry.isPinned ? pinnedBadge : recentBadge,
                payload: .aiIntent(entry.prompt),
                historyEntryID: entry.id
            )
        }
    }

    private func buildAIOrganizeStarterCommands(historyLimit: Int? = 10) -> [Command] {
        let permSubtitle: String
        if let status = currentAIReadiness {
            if status.isProbing {
                permSubtitle = String(
                    format: GotooL10n.text("commandPalette.aiStarter.permProbing", defaultValue: "%@ · Click to open AI model & path permission settings"),
                    status.permissionBadgeText
                )
            } else if status.hasConfiguredAnyExternalModel {
                permSubtitle = String(
                    format: GotooL10n.text("commandPalette.aiStarter.permReady", defaultValue: "%@ · Ready to generate organization plans"),
                    status.permissionBadgeText
                )
            } else {
                permSubtitle = String(
                    format: GotooL10n.text("commandPalette.aiStarter.permMissing", defaultValue: "No local/cloud model configured (%@); click to set up"),
                    status.permissionBadgeText
                )
            }
        } else {
            permSubtitle = GotooL10n.text(
                "commandPalette.aiStarter.permDefault", defaultValue: "Configure local Ollama / cloud models and per-path AI permissions")
        }

        let aiPresetBadge = GotooL10n.text("commandPalette.aiStarter.presetBadge", defaultValue: "AI Preset")
        let builtInStarters: [Command] = [
            Command(
                title: GotooL10n.text("commandPalette.aiStarter.byType.title", defaultValue: "Smart Sort by File Type"),
                subtitle: GotooL10n.text(
                    "commandPalette.aiStarter.byType.subtitle", defaultValue: "Preview grouping files into Documents, Images, Archives, etc."),
                icon: "wand.and.stars",
                shortcut: aiPresetBadge,
                payload: .aiIntent(GotooL10n.text("commandPalette.aiStarter.byType.intent", defaultValue: "Organize files by type"))
            ),
            Command(
                title: GotooL10n.text("commandPalette.aiStarter.archiveOld.title", defaultValue: "Archive Files Older Than 30 Days"),
                subtitle: GotooL10n.text("commandPalette.aiStarter.archiveOld.subtitle", defaultValue: "Move files untouched for 30+ days into _Archive"),
                icon: "archivebox",
                shortcut: aiPresetBadge,
                payload: .aiIntent(GotooL10n.text("commandPalette.aiStarter.archiveOld.intent", defaultValue: "Archive files unmodified for over 30 days"))
            ),
            Command(
                title: GotooL10n.text("commandPalette.aiStarter.byDate.title", defaultValue: "Organize by Year & Month"),
                subtitle: GotooL10n.text("commandPalette.aiStarter.byDate.subtitle", defaultValue: "Sort files into YYYY/YYYY-MM folders by modification date"),
                icon: "calendar",
                shortcut: aiPresetBadge,
                payload: .aiIntent(GotooL10n.text("commandPalette.aiStarter.byDate.intent", defaultValue: "Organize files by year and month"))
            ),
            Command(
                title: GotooL10n.text("commandPalette.aiStarter.invoices.title", defaultValue: "Organize & Rename Invoices & Financial Docs"),
                subtitle: GotooL10n.text(
                    "commandPalette.aiStarter.invoices.subtitle", defaultValue: "Identify invoices, receipts, and statements and archive by year"),
                icon: "doc.text.magnifyingglass",
                shortcut: aiPresetBadge,
                payload: .aiIntent(
                    GotooL10n.text("commandPalette.aiStarter.invoices.intent", defaultValue: "Organize and rename invoices and financial documents"))
            ),
            Command(
                title: GotooL10n.text("commandPalette.aiStarter.semanticRename.title", defaultValue: "AI Semantic Rename Current Files"),
                subtitle: GotooL10n.text(
                    "commandPalette.aiStarter.semanticRename.subtitle", defaultValue: "Preview readable names using Date_Type_Topic format"),
                icon: "textformat.abc",
                shortcut: aiPresetBadge,
                payload: .aiIntent(
                    GotooL10n.text("commandPalette.aiStarter.semanticRename.intent", defaultValue: "Semantically rename files in the current folder"))
            ),
            Command(
                title: GotooL10n.text("commandPalette.aiStarter.configure.title", defaultValue: "Configure Local / Cloud Models & Path AI Permissions…"),
                subtitle: permSubtitle,
                icon: "gearshape",
                shortcut: GotooL10n.text("commandPalette.aiStarter.settingsBadge", defaultValue: "Settings"),
                payload: .action("openAIPrefs")
            ),
        ]

        return buildCustomAICommandsForAIMode()
            + buildPromptHistoryCommandsForAIMode(limit: historyLimit)
            + builtInStarters
    }

    @objc private func openAIPrefsFromBannerClicked() {
        let focusSnapshot = takeSavedHostFocusSnapshot()
        dismiss(restoreFocus: false)
        let cmd = Command(
            title: GotooL10n.text("commandPalette.action.openAIPrefs.title", defaultValue: "Open AI & Local Model Settings…"),
            subtitle: "",
            icon: "gearshape",
            shortcut: "",
            payload: .action("openAIPrefs")
        )
        onCommand?(cmd)
        if !didCommandMoveFocus(from: focusSnapshot) {
            restoreHostFocus(from: focusSnapshot)
        }
    }

    private func mergeFilteredWithSemantic(query q: String) {
        let previousCount = filtered.count
        var base =
            allCommands
            .compactMap { cmd -> (Command, Int)? in
                let score = fuzzyScore(query: q, title: cmd.title, subtitle: cmd.subtitle)
                return score > 0 ? (cmd, score) : nil
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
        if let intentCmd = buildIntentCommandIfApplicable(for: q) {
            base.insert(intentCmd, at: 0)
        }
        let existingPaths = Set(
            base.compactMap { cmd -> String? in
                if case .navigate(let u) = cmd.payload { return u.path }
                return nil
            })
        for sem in semanticCommands {
            if case .navigate(let u) = sem.payload, existingPaths.contains(u.path) { continue }
            base.append(sem)
        }
        filtered = base
        table.reloadData()
        emptyLabel.isHidden = !filtered.isEmpty
        if !filtered.isEmpty && table.selectedRow < 0 {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        updateFooterHint()
        bottomFade.refreshVisibility()
        if filtered.count != previousCount {
            announceFilterResults(isSemanticUpdate: true)
        }
    }

    private func announceFilterResults(isSemanticUpdate: Bool) {
        guard isPaletteOpen || isVisible else { return }
        let message: String
        if filtered.isEmpty {
            message = emptyLabel.stringValue
        } else if isSemanticUpdate {
            message = String(
                format: GotooL10n.text("commandPalette.a11y.matchesWithSemantic", defaultValue: "Found %d matching results (including semantic search)"),
                filtered.count
            )
        } else {
            message = String(
                format: GotooL10n.text("commandPalette.a11y.matches", defaultValue: "Found %d matching results"),
                filtered.count
            )
        }
        announcementService.announce(
            message,
            priority: .low,
            channel: .commandPalette,
            debounceInterval: Self.filterAnnouncementDebounce,
            element: self
        )
    }

    internal func applySemanticResultsForTesting(query: String, hits: [SearchHit]) {
        semanticCommands = hits.prefix(8).map { hit in
            Command(
                title: hit.fileName,
                subtitle: "[\(hit.matchReason)] \(hit.url.deletingLastPathComponent().lastPathComponent)/ — \(hit.snippet)",
                icon: "sparkles",
                shortcut: GotooL10n.text("commandPalette.semantic.badge", defaultValue: "Semantic"),
                payload: .navigate(hit.url)
            )
        }
        mergeFilteredWithSemantic(query: query)
    }

    internal func waitForAIStatusProbeForTesting() async {
        await aiStatusTask?.value
    }

    private func buildIntentCommandIfApplicable(for q: String) -> Command? {
        let stripped = q.hasPrefix(">") ? String(q.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) : q
        guard !stripped.isEmpty else { return nil }
        let zhTriggers = "整理,归档,分类,重命名,去重,清理,移动,发票".split(separator: ",").map(String.init)  // l10n-ignore: bilingual AI intent trigger keywords
        let triggers = zhTriggers + ["organize", "sort", "archive", "clean", "rename", "dedupe"]
        let isExplicit = q.hasPrefix(">")
        let lower = stripped.lowercased()
        guard isExplicit || triggers.contains(where: { lower.contains($0) }) else { return nil }
        return Command(
            title: String(
                format: GotooL10n.text("commandPalette.aiIntent.title", defaultValue: "AI Plan: %@"),
                stripped
            ),
            subtitle: GotooL10n.text(
                "commandPalette.aiIntent.subtitle",
                defaultValue: "Generate a change preview for your approval (one-click undo supported)"
            ),
            icon: "wand.and.stars",
            shortcut: GotooL10n.text("commandPalette.aiIntent.badge", defaultValue: "AI Intent"),
            payload: .aiIntent(stripped)
        )
    }

    public var filteredCount: Int { filtered.count }
    public var filteredTitlesForTesting: [String] { filtered.map(\.title) }
    public var isAIStatusBannerVisibleForTesting: Bool { !aiStatusBanner.isHidden }
    public var aiStatusBannerTextForTesting: String { aiStatusLabel.stringValue }
    public var aiStatusConfigureButtonForTesting: GotooPillButton { aiStatusActionBtn }
    public var tableForTesting: NSTableView { table }
    public var searchFieldForTesting: NSTextField { searchField }
    public var isSemanticSearchingForTesting: Bool { isSemanticSearching }
    public var footerHintTextForTesting: String { footerHintLabel.stringValue }
    public func executeSelectedForTesting() { executeSelected() }
    @discardableResult
    public func stashSelectedForTesting() -> Bool { stashSelectedFile() }
    @discardableResult
    public func previewSelectedForTesting() -> Bool { previewSelectedFile() }
    @discardableResult
    public func recallPreviousPromptForTesting() -> Bool { recallPromptHistory(direction: 1) }
    @discardableResult
    public func recallNextPromptForTesting() -> Bool { recallPromptHistory(direction: -1) }
    @discardableResult
    public func handleUpArrowForTesting() -> Bool { handleEmptyAIModeUpArrow() }
    @discardableResult
    public func saveCurrentPromptAsCustomCommandForTesting(title: String? = nil) -> CustomAICommand? {
        guard let prompt = currentSavableAIPrompt() else { return nil }
        let resolvedTitle =
            (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.defaultTitle(forPrompt: prompt)
        return persistCustomAICommand(title: resolvedTitle, promptTemplate: prompt)
    }
    @discardableResult
    public func togglePinSelectedHistoryForTesting() -> Bool { togglePinSelectedHistory() }
    @discardableResult
    public func deleteSelectedHistoryForTesting() -> Bool { deleteSelectedHistory() }

    private var isInAIMode: Bool {
        searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(">")
    }

    private func currentStrippedAIQuery() -> String? {
        let trimmed = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(">") else { return nil }
        return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func selectedHistoryEntryID() -> UUID? {
        let row = table.selectedRow
        guard row >= 0, let cmd = filtered[safe: row] else { return nil }
        return cmd.historyEntryID
    }

    private func currentSavableAIPrompt() -> String? {
        guard isInAIMode else { return nil }
        let row = table.selectedRow
        if row >= 0, let cmd = filtered[safe: row], cmd.historyEntryID != nil,
            case .aiIntent(let historyPrompt) = cmd.payload
        {
            let trimmed = historyPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        if let stripped = currentStrippedAIQuery(), !stripped.isEmpty {
            return stripped
        }
        return nil
    }

    private static func defaultTitle(forPrompt prompt: String) -> String {
        let singleLine = prompt.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if singleLine.count <= 32 {
            return singleLine
        }
        return String(singleLine.prefix(32)) + "…"
    }

    @discardableResult
    private func persistCustomAICommand(title: String, promptTemplate: String) -> CustomAICommand {
        let cmd = CustomAICommand(title: title, promptTemplate: promptTemplate)
        AppState.shared.updateSettings { settings in
            settings.ai.upsertCustomAICommand(cmd)
        }
        buildCommands(activeEntries: lastActiveEntries)
        applyFilter()
        AppState.shared.setStatus(
            String(
                format: GotooL10n.text("commandPalette.customAI.savedStatus", defaultValue: "Saved AI command: %@"),
                cmd.title
            ),
            severity: .success
        )
        return cmd
    }

    @discardableResult
    private func saveCurrentPromptAsCustomCommand() -> Bool {
        guard let prompt = currentSavableAIPrompt() else { return false }
        let suggestedTitle = Self.defaultTitle(forPrompt: prompt)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let entered = await WindowSheetCoordinator.promptText(
                in: self,
                title: GotooL10n.text("commandPalette.customAI.saveTitle", defaultValue: "Save as Custom AI Command"),
                message: GotooL10n.text(
                    "commandPalette.customAI.saveMessage",
                    defaultValue: "Enter a title for this AI command so you can run it from Root Search or > mode."
                ),
                initialValue: suggestedTitle,
                placeholder: GotooL10n.text("commandPalette.customAI.titlePlaceholder", defaultValue: "Command title"),
                confirmTitle: GotooL10n.text("common.save", defaultValue: "Save"),
                cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel")
            )
            guard let title = entered, !title.isEmpty else { return }
            _ = self.persistCustomAICommand(title: title, promptTemplate: prompt)
        }
        return true
    }

    @discardableResult
    private func togglePinSelectedHistory() -> Bool {
        guard isInAIMode, let entryID = selectedHistoryEntryID() else { return false }
        AppState.shared.updateSettings { settings in
            settings.ai.togglePinPromptHistory(id: entryID)
        }
        applyFilter()
        return true
    }

    @discardableResult
    private func deleteSelectedHistory() -> Bool {
        guard isInAIMode, let entryID = selectedHistoryEntryID() else { return false }
        AppState.shared.updateSettings { settings in
            settings.ai.removePromptHistory(id: entryID)
        }
        historyRecallIndex = nil
        applyFilter()
        return true
    }

    @discardableResult
    private func recallPromptHistory(direction: Int) -> Bool {
        guard isInAIMode else { return false }
        let history = AppState.shared.settings.ai.orderedPromptHistory
        guard !history.isEmpty else { return false }

        if direction > 0 {
            if let current = historyRecallIndex {
                guard current + 1 < history.count else { return true }
                historyRecallIndex = current + 1
            } else {
                historyDraftQuery = searchField.stringValue
                historyRecallIndex = 0
            }
            if let idx = historyRecallIndex, let entry = history[safe: idx] {
                setRecalledQuery("> \(entry.prompt)")
            }
            return true
        } else if direction < 0 {
            guard let current = historyRecallIndex else { return false }
            if current > 0 {
                let next = current - 1
                historyRecallIndex = next
                if let entry = history[safe: next] {
                    setRecalledQuery("> \(entry.prompt)")
                }
            } else {
                historyRecallIndex = nil
                setRecalledQuery(historyDraftQuery)
            }
            return true
        }
        return false
    }

    @discardableResult
    private func handleEmptyAIModeUpArrow() -> Bool {
        guard let stripped = currentStrippedAIQuery(), stripped.isEmpty else { return false }
        guard table.selectedRow <= 0 else { return false }
        return recallPromptHistory(direction: 1)
    }

    private func setRecalledQuery(_ query: String) {
        isRecallingHistory = true
        searchField.stringValue = query
        if let editor = searchField.currentEditor() {
            editor.selectedRange = NSRange(location: (query as NSString).length, length: 0)
        }
        applyFilter()
        isRecallingHistory = false
    }

    private func selectedFileURL() -> URL? {
        let row = table.selectedRow
        guard row >= 0, let cmd = filtered[safe: row] else { return nil }
        if case .navigate(let url) = cmd.payload, url.isFileURL {
            return url
        }
        return nil
    }

    private func updateFooterHint(isAIMode: Bool? = nil) {
        let inAIMode = isAIMode ?? searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(">")
        if inAIMode {
            footerHintLabel.stringValue = Self.aiOrganizeFooterHint
        } else {
            footerHintLabel.stringValue = selectedFileURL() != nil ? Self.fileFooterHint : Self.defaultFooterHint
        }
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if mods == .command, key == "i" {
            if previewSelectedFile() {
                return true
            }
        }
        if mods == .command, isInAIMode {
            if key == "[" {
                if recallPromptHistory(direction: 1) {
                    return true
                }
            } else if key == "]" {
                if recallPromptHistory(direction: -1) {
                    return true
                }
            } else if key == "s" {
                if saveCurrentPromptAsCustomCommand() {
                    return true
                }
            } else if key == "p" {
                if togglePinSelectedHistory() {
                    return true
                }
            } else if event.keyCode == 51 || event.keyCode == 117 {
                if deleteSelectedHistory() {
                    return true
                }
            }
        }
        if mods == .shift, (event.keyCode == 36 || event.keyCode == 76) {
            if stashSelectedFile() {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .shift, (event.keyCode == 36 || event.keyCode == 76) {
            if stashSelectedFile() {
                return
            }
        }
        super.keyDown(with: event)
    }

    private func fuzzyScore(query: String, title: String, subtitle: String) -> Int {
        if title.localizedCaseInsensitiveContains(query) { return 100 }
        if subtitle.localizedCaseInsensitiveContains(query) { return 70 }
        // 子序列模糊匹配
        let qChars = Array(query.lowercased())
        let tChars = Array(title.lowercased())
        var qi = 0
        for tc in tChars where qi < qChars.count {
            if tc == qChars[qi] { qi += 1 }
        }
        return qi == qChars.count ? 40 : 0
    }

    public func controlTextDidBeginEditing(_ obj: Notification) {
        if obj.object as? NSTextField === searchField {
            isSearchFocused = true
            updateSearchContainerAppearance()
        }
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        if obj.object as? NSTextField === searchField {
            if searchField.isUpdatingPlaceholder { return }
            isSearchFocused = false
            updateSearchContainerAppearance()
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        if !isRecallingHistory {
            historyRecallIndex = nil
        }
        applyFilter()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            moveSelection(delta: 1)
            return true
        }
        if commandSelector == #selector(NSResponder.moveUp(_:)) {
            if handleEmptyAIModeUpArrow() {
                return true
            }
            moveSelection(delta: -1)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:))
            || commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
            || commandSelector == #selector(NSResponder.insertLineBreak(_:))
        {
            let mods = NSApp?.currentEvent?.modifierFlags.intersection([.command, .option, .control, .shift]) ?? []
            if mods == .shift, stashSelectedFile() {
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                executeSelected()
                return true
            }
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            dismiss()
            return true
        }
        return false
    }

    private func moveSelection(delta: Int) {
        guard !filtered.isEmpty else { return }
        let cur = max(0, table.selectedRow)
        let next = max(0, min(filtered.count - 1, cur + delta))
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
        updateFooterHint()
        refreshRowHighlights()
    }

    @discardableResult
    private func stashSelectedFile() -> Bool {
        guard let url = selectedFileURL() else { return false }
        let focusSnapshot = takeSavedHostFocusSnapshot()
        dismiss(restoreFocus: false)
        if let onStashFile {
            onStashFile(url)
        } else {
            AppState.shared.addToStash([FileService.makeEntry(for: url)])
        }
        if !didCommandMoveFocus(from: focusSnapshot) {
            restoreHostFocus(from: focusSnapshot)
        }
        return true
    }

    @discardableResult
    private func previewSelectedFile() -> Bool {
        guard let url = selectedFileURL() else { return false }
        let focusSnapshot = takeSavedHostFocusSnapshot()
        dismiss(restoreFocus: false)
        if !didCommandMoveFocus(from: focusSnapshot) {
            restoreHostFocus(from: focusSnapshot)
        }
        onQuickLookFile?(url)
        return true
    }

    @objc private func rowClicked() {
        executeSelected()
    }

    private func executeSelected() {
        let row = table.selectedRow
        guard row >= 0, let cmd = filtered[safe: row] else { return }
        let focusSnapshot = takeSavedHostFocusSnapshot()
        dismiss(restoreFocus: false)
        var handledSpecial = false
        if case .action(let key) = cmd.payload {
            if key == "connectCloudDrive", let onConnectCloudDrive {
                onConnectCloudDrive()
                handledSpecial = true
            } else if key == "ejectActiveVolume", let onEjectActiveVolume {
                onEjectActiveVolume()
                handledSpecial = true
            } else if key.hasPrefix("cloudAccount:"),
                let id = UUID(uuidString: String(key.dropFirst("cloudAccount:".count))),
                let onSelectCloudAccount
            {
                onSelectCloudAccount(id)
                handledSpecial = true
            }
        }
        if !handledSpecial {
            onCommand?(cmd)
        }
        if !didCommandMoveFocus(from: focusSnapshot) {
            restoreHostFocus(from: focusSnapshot)
        }
    }

    private func refreshRowHighlights() {
        for r in 0..<table.numberOfRows {
            table.rowView(atRow: r, makeIfNecessary: false)?.needsDisplay = true
            if let cell = table.view(atColumn: 0, row: r, makeIfNecessary: false) as? PaletteCellView {
                cell.setHighlighted(table.isRowSelected(r))
            }
        }
    }
}

extension CommandPaletteView: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        Reuse.row(tableView, FileListRowView.self)
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let cmd = filtered[safe: row] else { return nil }
        let cell = Reuse.cell(tableView, PaletteCellView.self)
        cell.configure(command: cmd, isSelected: tableView.isRowSelected(row))
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        updateFooterHint()
        refreshRowHighlights()
    }
}

@MainActor
private final class PaletteCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private let badge = ShortcutBadgeView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.font = DesignTokens.fontBody(13)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        subLabel.font = DesignTokens.fontSmall(10.5)
        subLabel.lineBreakMode = .byTruncatingTail
        for v: NSView in [iconView, titleLabel, subLabel, badge] {
            addSubview(v)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = NSRect(x: 16, y: (h - 16) / 2, width: 16, height: 16)
        let badgeSize = badge.intrinsicContentSize
        let badgeW: CGFloat = badge.isHidden ? 0 : badgeSize.width
        let badgeH: CGFloat = badge.isHidden ? 0 : badgeSize.height
        badge.frame = NSRect(x: bounds.width - badgeW - 16, y: (h - badgeH) / 2, width: badgeW, height: badgeH)
        let maxTextW = max(80, bounds.width - 44 - badgeW - 24)
        let titleH = max(16, ceil(titleLabel.intrinsicContentSize.height))
        let subH = max(13, ceil(subLabel.intrinsicContentSize.height))
        if DesignTokens.activeTextScale <= 1.0 {
            let subY: CGFloat = 3
            titleLabel.frame = NSRect(x: 40, y: max(17, subY + subH + 1), width: maxTextW, height: titleH)
            subLabel.frame = NSRect(x: 40, y: subY, width: maxTextW, height: subH)
        } else {
            let gap: CGFloat = 2
            let totalH = titleH + gap + subH
            let subY = max(2, floor((h - totalH) / 2))
            subLabel.frame = NSRect(x: 40, y: subY, width: maxTextW, height: subH)
            titleLabel.frame = NSRect(x: 40, y: subY + subH + gap, width: maxTextW, height: titleH)
        }
    }

    func configure(command: CommandPaletteView.Command, isSelected: Bool) {
        let theme = AppState.shared.resolvedTheme
        if let styled = GotooSymbolMetrics.configuredImage(
            command.icon,
            pointSize: 13,
            weight: .medium,
            accessibilityDescription: command.title
        ) {
            styled.isTemplate = true
            iconView.image = styled
        }
        titleLabel.font = DesignTokens.fontBody(13)
        subLabel.font = DesignTokens.fontSmall(10.5)
        iconView.contentTintColor = isSelected ? theme.accent : theme.inkSecondary
        titleLabel.stringValue = command.title
        titleLabel.textColor = theme.inkPrimary
        subLabel.stringValue = command.subtitle
        subLabel.textColor = isSelected ? theme.inkSecondary : theme.inkTertiary
        badge.text = command.shortcut
        badge.applyTextScale()
        badge.isHighlighted = isSelected
        needsLayout = true
    }

    func setHighlighted(_ highlighted: Bool) {
        let theme = AppState.shared.resolvedTheme
        iconView.contentTintColor = highlighted ? theme.accent : theme.inkSecondary
        subLabel.textColor = highlighted ? theme.inkSecondary : theme.inkTertiary
        badge.isHighlighted = highlighted
    }
}
