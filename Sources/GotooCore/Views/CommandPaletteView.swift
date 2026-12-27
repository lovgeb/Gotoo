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

    private static let defaultFooterHint = "↑↓ 选择  ·  ↵ 执行  ·  > AI 整理  ·  Esc 关闭"
    private static var aiOrganizeFooterHint: String {
        GotooL10n.text(
            "commandPalette.aiMode.footerHint",
            defaultValue: "↵ Run  ·  ⌘[/⌘] History  ·  ⌘S Save Command  ·  ⌘P Pin  ·  ⌘⌫ Delete  ·  Esc Close"
        )
    }
    private static let fileFooterHint = "↑↓ 选择  ·  ↵ 打开  ·  ⇧↵ 暂存架  ·  ⌘I 快速预览  ·  Esc 关闭"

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
    private let searchIcon = GotooCenteredSymbolView(symbol: "magnifyingglass", pointSize: 13.5, weight: .medium, accessibilityLabel: "搜索")
    let searchField = GotooFocusAwareTextField(frame: .zero)
    private let semanticSpinner = NSProgressIndicator(frame: .zero)
    private var isSearchFocused = false
    private let divider = HairlineView(frame: .zero)
    private let aiStatusBanner = BackgroundView(frame: .zero)
    private let aiStatusIcon = GotooCenteredSymbolView(symbol: "sparkles", pointSize: 12, weight: .medium, accessibilityLabel: "AI 引擎状态")
    private let aiStatusLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), lineBreakMode: .byTruncatingTail)
    private let aiStatusActionBtn = GotooPillButton(
        title: "配置模型…", symbol: "gearshape", style: .neutral, tooltip: "打开 AI 模型与路径权限设置")
    private let scrollView = GotooScrollView(frame: .zero)
    private let bottomFade = BottomFadeScrimView(frame: .zero)
    private let table = NSTableView(frame: .zero)
    private let emptyLabel = NSTextField(labelWithString: "未找到匹配的结果")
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
        searchField.placeholderString = "输入命令、文件名、语义搜索，或「> 整理需求」…"
        searchField.setAccessibilityLabel("命令与文件搜索")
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
        GotooAccessibilityHelpers.labelTable(table, label: "命令面板结果列表")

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
        aiStatusLabel.setAccessibilityLabel("AI 整理模型与权限状态")
        aiStatusActionBtn.font = DesignTokens.fontMicro(10.5)
        aiStatusActionBtn.cornerRadius = DesignTokens.radiusControl
        aiStatusActionBtn.horizontalPadding = 8
        aiStatusActionBtn.verticalPadding = 2
        aiStatusActionBtn.symbolPointSize = 10
        aiStatusActionBtn.setAccessibilityLabel("配置 AI 模型与路径权限")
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
                    subtitle: entry.isDirectory ? "打开文件夹" : entry.localizedKind,
                    icon: entry.isDirectory ? "folder.fill" : "doc",
                    shortcut: "",
                    payload: .navigate(entry.url)
                ))
        }

        // 2. 高频操作命令（动态反映用户自定义快捷键）
        let sc: (ShortcutActionID) -> String = { state.binding(for: $0).displayString }
        let actions: [(String, String, String, String, String)] = [
            ("新建文件夹", "在当前目录创建文件夹", "folder.badge.plus", sc(.newFolder), "newFolder"),
            ("新建文件", "在当前目录创建空白文件", "doc.badge.plus", sc(.newFile), "newFile"),
            ("批量重命名…", "按规则或 $n 模板重命名选中项目", "textformat.abc", sc(.batchRename), "batchRename"),
            ("AI 整理当前目录…", "生成可预览审阅的智能整理方案", "wand.and.stars", sc(.aiOrganize), "aiOrganize"),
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
            ("视觉与重复文件去重…", "按文件内容精确去重，并对比相似图片", "square.on.square.dashed", sc(.aiDedupe), "aiDedupe"),
            ("AI 智能收件箱与自动规则…", "查看待审队列并管理自然语言监控规则", "tray.2.fill", sc(.aiAutoInbox), "aiInbox"),
            ("操作时间轴 (时间旅行撤销)…", "查看已持久化批次并一键整批回滚", "clock.arrow.2.circlepath", sc(.aiTimeline), "aiTimeline"),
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
            ("切换多窗格布局", "在单窗格/双栏/三分屏/四分屏间循环切换", PaneLayout.quartered.symbol, sc(.cycleLayout), "cycleLayout"),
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
            ("切换活动窗格", "在多窗格间循环移动焦点", "arrow.right.square", sc(.cyclePane), "cyclePane"),
            ("交换双窗格目录", "互换左右/上下两侧窗格所在路径", "arrow.left.arrow.right.square", sc(.swapPanes), "swapPanes"),
            ("同步当前目录到另一窗格", "让另一窗格快速跳转到当前路径", "arrow.right.to.line", sc(.syncPaneFolder), "syncPaneFolder"),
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
            ("最大化 / 还原当前窗格", "临时单屏放大当前多窗格", "arrow.up.left.and.arrow.down.right", sc(.maximizePane), "maximizePane"),
            ("双窗格同步浏览", "联动两侧窗格同步切换子目录", "arrow.left.arrow.right", sc(.toggleSyncBrowsing), "toggleSync"),
            ("同步选择对比…", "对比左右窗格差异并选中", "square.split.2x1", "", "syncSelect"),
            ("文件夹同步工作室（单向/双向）…", "镜像更新或双向合并左右两个文件夹", "arrow.triangle.2.circlepath", sc(.folderSync), "folderSync"),
            ("浏览选中压缩包内容…", "在当前窗格内联只读浏览归档目录，支持搜索、快速查看与按需提取", "archivebox", "", "browseArchive"),
            ("按条件选择…", "按名称/正则/扩展名/大小批量选中", "checklist", sc(.matchSelect), "matchSelect"),
            ("反向选择", "反转当前目录已选项目", "checkmark.circle.badge.xmark", sc(.invertSelection), "invertSelection"),
            ("选中同类文件", "按当前所选扩展名或文件夹批量选中", "doc.on.doc", sc(.selectSameType), "selectSameType"),
            ("行内快速筛选", "用 / 实时过滤当前列表", "line.3.horizontal.decrease.circle", sc(.quickFilter), "quickFilter"),
            ("显示文件简介…", "查看/编辑权限、访达备注与标签", "info.circle", sc(.showInfo), "showInfo"),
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
            ("向左旋转选中图片 90°", "基于 ImageIO 重编码左转 90°", "rotate.left", "", "rotateLeft"),
            ("向右旋转选中图片 90°", "基于 ImageIO 重编码右转 90°", "rotate.right", "", "rotateRight"),
            ("显示/隐藏暂存架", "跨目录收集与批量传输文件", "tray.and.arrow.down", sc(.toggleStash), "toggleStash"),
            (
                "切换新内容自动进入暂存架", state.settings.autoStashNewItems ? "当前已开启：监控目录的新增文件会自动进入暂存架" : "开启后，监控目录（默认下载）的新增文件会自动进入暂存架", "tray.and.arrow.down.fill", "",
                "toggleAutoStash"
            ),
            ("智能分类移动暂存架内容", "按类型、OCR 与书签目录为暂存架文件推荐路径并批量移动", "wand.and.stars", "", "smartClassifyStash"),
            ("自动安装选中安装包到「应用程序」", "打开 DMG / ZIP / App 安装包并将应用自动复制到 /Applications", "arrow.down.app", "", "installSelectedPackages"),
            ("显示/隐藏侧栏", "展开或收起左侧导航栏", "sidebar.left", sc(.toggleSidebar), "toggleSidebar"),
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
            ("显示/隐藏预览检查器", "展开或收起右侧 QuickLook 检查器", "sidebar.right", sc(.togglePreview), "togglePreview"),
            ("显示/隐藏隐藏文件", "切换点文件可见性", "eye", sc(.toggleHidden), "toggleHidden"),
            ("连接服务器…", "连接 WebDAV / SFTP / SMB / FTP", "server.rack", sc(.connectServer), "connectServer"),
            ("连接云盘 (Google Drive / 123云盘)…", "连接 Google Drive 或 123云盘账号", "externaldrive.badge.icloud", sc(.connectCloudDrive), "connectCloudDrive"),
            ("任务队列", "查看并管理后台传输与压缩任务", "list.bullet.rectangle", sc(.showTasks), "showTasks"),
            ("计算文件哈希…", "MD5 / SHA-1 / SHA-256 / SHA-512 / CRC32", "number.square", sc(.calcHash), "calcHash"),
            ("保存当前工作区…", "将全部标签页与窗格布局保存为工作区", "square.stack.3d.up", "", "saveWorkspace"),
            ("打开偏好设置…", "主题、密度、动效与文件行为设置", "gearshape", sc(.openPreferences), "openPrefs"),
            ("打开 AI 与本地模型设置…", "配置隐私边界、Ollama / BYOK 模型与语义索引", "brain.head.profile", "", "openAIPrefs"),
            ("打开插件与社区设置…", "管理内置与本地插件、社区源与运行权限", "puzzlepiece.extension", "", "openPluginPrefs"),
            ("打开通知与提醒设置…", "配置任务、自动安装与插件智能提醒及免打扰时段", "bell.badge", "", "openNotificationPrefs"),
            ("打开开发者设置…", "插件热重载开发目录、WebView 审查器与 MCP 诊断", "hammer", "", "openDeveloperPrefs"),
            ("打开服务中枢总览…", "查看本地 AI 索引、Tailscale、MCP 与插件运行时状态", "sparkles", "", "openServiceHubPrefs"),
            ("默认文件管理 App 设置…", "将 Gotoo 设为系统默认文件管理器或恢复访达", "folder.badge.gearshape", "", "openDefaultFileManagerPrefs"),
            ("在终端中打开当前目录", "按当前终端偏好在当前路径打开终端", "terminal", sc(.openTerminal), "openTerminal"),
            ("新建终端标签", "在右栏内置终端新增本地 Shell 会话", "plus.square.on.square", sc(.newTerminalSession), "newTerminalSession"),
            ("关闭终端标签", "关闭当前右栏内置终端标签页", "xmark.square", sc(.closeTerminalSession), "closeTerminalSession"),
            ("SSH 快速连接…", "输入 user@host 或挑选 Tailscale / SSH Config 主机", "bolt.shield", sc(.sshQuickConnect), "sshQuickConnect"),
            ("终端命令历史搜索", "在当前终端搜索历史与记忆命令", "clock.arrow.circlepath", "⌃R", "terminalHistorySearch"),
            ("刷新 Tailscale 服务器列表", "重新读取 Tailscale 设备在线状态与 ~/.ssh/config", "bolt.horizontal.circle", "", "refreshTailscale"),
            ("显示/隐藏侧栏「远程服务器」分组", "切换左侧栏远程服务器分组可见性", "server.rack", "", "toggleRemoteSidebarSection"),
            ("显示/隐藏侧栏「Tailscale」分组", "切换左侧栏 Tailscale 分组可见性", "bolt.horizontal.circle", "", "toggleTailscaleSidebarSection"),
            ("显示/隐藏侧栏已屏蔽的单条项目", "临时显示或收起右键单独隐藏的侧栏项目", "eye.slash", "", "toggleShowHiddenSidebarItems"),
            ("恢复全部已隐藏的侧栏项目", "取消所有侧栏单条项目的隐藏状态", "arrow.uturn.backward.circle", "", "unhideAllSidebarItems"),
            ("显示/隐藏右栏插件", "展开或切换右侧面板为已启用插件", "puzzlepiece.extension", sc(.toggleRightPlugin), "toggleRightPlugin"),
            ("显示/隐藏右栏内置终端", "展开或切换右侧面板为当前目录内置终端", "terminal.fill", sc(.toggleRightTerminal), "toggleRightTerminal"),
            ("在外部终端中打开当前目录", "使用所选外部终端应用打开当前文件夹", "arrow.up.forward.app", "", "openExternalTerminal"),
            ("在编辑器中打开当前项目", "使用偏好设置中选定的代码/文本编辑器打开", "chevron.left.forwardslash.chevron.right", "", "openEditor"),
            ("前往路径…", "输入绝对路径直达目录", "arrow.turn.down.right", sc(.focusPath), "editPath"),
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
            ("刷新当前目录", "重新读取当前窗格文件列表", "arrow.clockwise", sc(.refresh), "refresh"),
        ]
        for (title, sub, icon, shortcutText, key) in actions {
            list.append(Command(title: title, subtitle: sub, icon: icon, shortcut: shortcutText, payload: .action(key)))
        }

        // 2.15 已保存的 Synclets（一键后台同步）
        let syncPresets = state.syncPresets.isEmpty ? SyncPresetStore.loadAll(from: state.syncPresetFileURL) : state.syncPresets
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
            let subtitle = trimmedDesc.isEmpty ? "在右侧栏打开「\(plugin.tabTitle)」插件" : trimmedDesc
            list.append(
                Command(
                    title: "打开插件：\(plugin.localizedName)",
                    subtitle: subtitle,
                    icon: plugin.resolvedSymbolName,
                    shortcut: plugin.id == primaryPluginID ? sc(.toggleRightPlugin) : "",
                    payload: .action("openPlugin:\(plugin.id)")
                )
            )
        }

        let ejectSubtitle: String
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
                ejectSubtitle = "推出「\(vol.name)」"
            } else {
                ejectSubtitle = "推出当前窗格所在的可移动外接磁盘"
            }
        } else {
            ejectSubtitle = "推出当前窗格所在的可移动外接磁盘"
        }
        list.append(
            Command(
                title: "推出当前外接磁盘",
                subtitle: ejectSubtitle,
                icon: "eject.fill",
                shortcut: "",
                payload: .action("ejectActiveVolume")
            ))
        list.append(
            Command(
                title: "推出临时磁盘",
                subtitle: "安全推出所有由应用程序挂载的 DMG / ISO 临时磁盘镜像",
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
                    title: "打开云盘: \(acc.displayName) (\(acc.provider.localizedTitle))",
                    subtitle: sub,
                    icon: acc.provider.symbolName,
                    shortcut: "",
                    payload: .action("cloudAccount:\(acc.id.uuidString)")
                ))
        }

        for ql in state.settings.quickLaunchItems where ql.isEnabled {
            list.append(
                Command(
                    title: "快捷启动：\(ql.name)",
                    subtitle: "\(ql.kind.localizedTitle) · \(ql.target)",
                    icon: ql.symbolName,
                    shortcut: "",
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
                    title: "新建\(tpl.name)",
                    subtitle: "模板：\(tpl.fileNamePattern)",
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
            let tag = node.supportsTailscaleSSH ? "Tailscale SSH" : (node.ipv4 ?? "在线")
            list.append(
                Command(
                    title: "Tailscale SSH · \(node.hostName)",
                    subtitle: "\(node.preferredConnectHost) · \(tag)",
                    icon: node.symbolName,
                    shortcut: "",
                    payload: .action("tailscaleSSH:\(node.id)")
                ))
        }
        for srv in state.settings.savedServers where srv.kind == .ssh || srv.kind == .sftp {
            list.append(
                Command(
                    title: "SSH 连接：\(srv.name)",
                    subtitle: "\(srv.username.isEmpty ? "" : "\(srv.username)@")\(srv.host):\(srv.port)",
                    icon: "network",
                    shortcut: "",
                    payload: .action("sshSavedServer:\(srv.id.uuidString)")
                ))
        }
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
                    title: "切换到\(mode.localizedTitle)视图",
                    subtitle: "视图模式",
                    icon: mode.symbol,
                    shortcut: shortcutText,
                    payload: .viewMode(mode)
                ))
        }

        // 3.5 多窗格分屏布局
        for layout in PaneLayout.allCases {
            let layoutSub: String
            switch layout {
            case .single: layoutSub = "切换为单窗格浏览视图"
            case .vertical: layoutSub = "左右双栏并排布局"
            case .horizontal: layoutSub = "上下双栏堆叠布局"
            case .quartered: layoutSub = "2×2 四窗格网格布局"
            case .leftOneRightTwo: layoutSub = "左侧单窗格 + 右侧上下双栏三分屏"
            case .leftTwoRightOne: layoutSub = "左侧上下双栏 + 右侧单窗格三分屏"
            case .topOneBottomTwo: layoutSub = "上方单窗格 + 下方双栏三分屏"
            case .topTwoBottomOne: layoutSub = "上方双栏 + 下方单窗格三分屏"
            }
            list.append(
                Command(
                    title: "窗格布局：\(layout.displayName)",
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
            list.append(Command(title: "工作区：\(ws.name)", subtitle: "恢复 \(ws.tabs.count) 个标签页", icon: ws.iconName, shortcut: "", payload: .workspace(ws.id)))
        }
        for bm in state.settings.bookmarks {
            list.append(
                Command(title: "书签：\(bm.title)", subtitle: bm.path, icon: "bookmark.fill", shortcut: "", payload: .navigate(URL(fileURLWithPath: bm.path))))
        }

        // 5. 系统位置
        let locs: [(URL, String, String)] = [
            (home, "主目录", "house.fill"),
            (home.appendingPathComponent("Desktop"), "桌面", "menubar.dock.rectangle"),
            (home.appendingPathComponent("Documents"), "文稿", "doc.fill"),
            (home.appendingPathComponent("Downloads"), "下载", "arrow.down.circle.fill"),
            (URL(fileURLWithPath: "/Applications"), "应用程序", "square.grid.2x2.fill"),
        ]
        for (u, name, icon) in locs {
            list.append(Command(title: "前往 \(name)", subtitle: u.path, icon: icon, shortcut: "", payload: .navigate(u)))
        }

        // 6. 主题预设与外观
        list.append(
            Command(
                title: "切换深色 / 浅色模式",
                subtitle: "一键在深色与浅色外观之间切换",
                icon: "moon.circle",
                shortcut: sc(.toggleDarkMode),
                payload: .toggleDarkMode
            ))
        for preset in ThemePreset.allCases {
            list.append(Command(title: "主题：\(preset.localizedTitle)", subtitle: preset.subtitle, icon: "paintpalette", shortcut: "", payload: .theme(preset)))
        }
        for appMode in AppearanceMode.allCases {
            list.append(
                Command(
                    title: "外观：\(appMode.localizedTitle)", subtitle: "切换浅色/深色/跟随系统", icon: "circle.lefthalf.filled", shortcut: "", payload: .appearance(appMode)
                ))
        }
        for d in DensityMode.allCases {
            list.append(Command(title: "列表密度：\(d.localizedTitle)", subtitle: "调整行高与排版节奏", icon: "line.3.horizontal", shortcut: "", payload: .density(d)))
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
                    title: "排序：按\(key.localizedTitle)",
                    subtitle: "切换或反转\(key.localizedTitle)排序",
                    icon: key.symbolName,
                    shortcut: shortcutText,
                    payload: .sortKey(key)
                ))
        }
        list.append(
            Command(
                title: "反转排序方向（升序 / 降序）",
                subtitle: "切换当前目录的升序或降序排列",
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
                    title: g == .none ? "分组显示：取消分组" : "分组显示：按\(g.localizedTitle)",
                    subtitle: "在列表与图标视图中按\(g.localizedTitle)分段",
                    icon: g.symbolName,
                    shortcut: groupShortcut,
                    payload: .groupBy(g)
                ))
        }
        for fp in FolderPlacement.allCases {
            list.append(
                Command(
                    title: "文件夹位置：\(fp.localizedTitle)",
                    subtitle: "调整文件夹与文件的排列方式",
                    icon: "folder",
                    shortcut: "",
                    payload: .folderPlacement(fp)
                ))
        }
        list.append(
            Command(
                title: "将当前排序设为全局默认",
                subtitle: "新打开目录将默认沿用当前排序与分组",
                icon: "checkmark.seal",
                shortcut: "",
                payload: .action("saveSortAsDefault")
            ))
        list.append(
            Command(
                title: "恢复当前目录为默认排序",
                subtitle: "清除此目录的独立排序记忆",
                icon: "arrow.uturn.backward",
                shortcut: "",
                payload: .action("resetFolderSort")
            ))

        allCommands = list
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
                                shortcut: "语义",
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
        let message = status?.bannerMessage ?? "正在检测 AI 模型配置与当前路径权限…"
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
                permSubtitle = "\(status.permissionBadgeText) · 点击打开 AI 模型与分路径权限设置"
            } else if status.hasConfiguredAnyExternalModel {
                permSubtitle = "\(status.permissionBadgeText) · 已就绪模型可直接生成规划"
            } else {
                permSubtitle = "尚未配置或连接本地/云端模型（\(status.permissionBadgeText)），点击前往配置"
            }
        } else {
            permSubtitle = "配置本地 Ollama / 云端模型与分路径 AI 权限"
        }

        let builtInStarters: [Command] = [
            Command(
                title: "按文件类型智能分类整理",
                subtitle: "将当前目录文件按文档、图片、压缩包等自动归类预览",
                icon: "wand.and.stars",
                shortcut: "AI 预设",
                payload: .aiIntent("按文件类型智能分类整理")
            ),
            Command(
                title: "归档 30 天以上未修改的旧文件",
                subtitle: "将长期未修改的文件整理移入 _Archive 归档目录",
                icon: "archivebox",
                shortcut: "AI 预设",
                payload: .aiIntent("归档 30 天以上未修改的旧文件")
            ),
            Command(
                title: "按修改年月整理为时间目录",
                subtitle: "按 YYYY/YYYY-MM 结构汇总整理当前目录文件",
                icon: "calendar",
                shortcut: "AI 预设",
                payload: .aiIntent("按年份和月份整理文件")
            ),
            Command(
                title: "整理并规范命名发票与财务文档",
                subtitle: "识别发票、收据与账单并按年份归档或规范命名",
                icon: "doc.text.magnifyingglass",
                shortcut: "AI 预设",
                payload: .aiIntent("整理并重命名发票和财务文档")
            ),
            Command(
                title: "AI 语义重命名当前文件",
                subtitle: "按「日期_类型_主题」生成可读文件名预览方案",
                icon: "textformat.abc",
                shortcut: "AI 预设",
                payload: .aiIntent("按语义重命名当前目录文件")
            ),
            Command(
                title: "配置本地 / 云端模型与路径 AI 权限…",
                subtitle: permSubtitle,
                icon: "gearshape",
                shortcut: "设置",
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
            title: "打开 AI 与本地模型设置…",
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
            message = "找到 \(filtered.count) 个匹配结果（含语义搜索）"
        } else {
            message = "找到 \(filtered.count) 个匹配结果"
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
                shortcut: "语义",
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
        let triggers = ["整理", "归档", "分类", "重命名", "去重", "清理", "移动", "发票", "organize", "sort", "archive", "clean", "rename", "dedupe"]
        let isExplicit = q.hasPrefix(">")
        let lower = stripped.lowercased()
        guard isExplicit || triggers.contains(where: { lower.contains($0) }) else { return nil }
        return Command(
            title: "AI 规划：\(stripped)",
            subtitle: "生成变更预览方案并由您审批后执行（支持一键撤回）",
            icon: "wand.and.stars",
            shortcut: "AI 意图",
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
