import AppKit
import GotooAI
@preconcurrency import Quartz
import UniformTypeIdentifiers
import os

/// 主窗口控制器：统一布局编排、窗格导航、文件操作、同步浏览、Quick Look、命令面板与工具窗口。
@MainActor
public final class MainWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate, PluginHostContext {

    public let state: AppState

    public let toolbarView = ToolbarView(frame: .zero)
    public let sidebarZoomButton = IconToolButton(symbol: "sidebar.left", tooltip: "展开侧栏")
    public let workspaceSwitcher = WorkspaceSwitcherButton(frame: .zero)
    public let tabBarView = TabBarView(frame: .zero)
    public let mainSplitView = GotooCanvasSplitView(frame: .zero, dividerThickness: 6)
    public let contentSplitView = GotooCanvasSplitView(frame: .zero, dividerThickness: DesignTokens.paneGutter)
    public let sidebarView = SidebarView(frame: .zero)
    public let workspaceGrid = WorkspaceGridView(frame: .zero)
    public let previewPanel = PreviewPanelView(frame: .zero)
    public var disableLiveQuickLookView: Bool {
        get { previewPanel.disableLiveQuickLookView }
        set {
            previewPanel.disableLiveQuickLookView = newValue
            workspaceGrid.disableLiveQuickLookView = newValue
        }
    }
    public let terminalPanel = EmbeddedTerminalPanelView(frame: .zero)
    public let rightPanelContainer: RightPanelContainerView
    public let stashShelf = StashShelfView(frame: .zero)
    public let statusBar = StatusBarView(frame: .zero)
    public let bottomAIPanel = BottomAIPanelView(frame: .zero)
    public let palette = CommandPaletteView()
    public let goToFolderPanel = GoToFolderPanel()

    public var appInstallerService: AppInstallerService = .shared
    public var appUninstallService: AppUninstallService = .shared
    private var activeUninstallTask: Task<Void, Never>?
    private var activeUninstallID: UUID?
    public var autoStashService: AutoStashService = .shared
    public var diskImageEjectService: DiskImageEjectService = .shared
    public var stashSmartClassifier = StashSmartClassifierService()

    private let rightColumnView = RightColumnContainerView(frame: .zero)
    private let workspaceContainer = NSView(frame: .zero)
    private let contextMenuHelper = FileContextMenu()
    public let quickActionsBarPanel = QuickActionsBarPanel()
    private var tagEditorPopover: NSPopover?
    private var folderNotePopover: NSPopover?
    private let spotlightSession = SpotlightSearchSession()
    private let homeStartDataService = HomeStartDataService()
    private var homeLoadTaskByPane: [UUID: Task<Void, Never>] = [:]
    private var aboutMacLoadTaskByPane: [UUID: Task<Void, Never>] = [:]
    private var sidebarMacRefreshTask: Task<Void, Never>?
    private var directorySearchToken = UUID()
    private var directorySearchCancellation: CancellationToken?
    private var pendingCompositeSearchFocusCheck = false
    private var remoteLoadTokenByPane: [UUID: UUID] = [:]
    private var directoryLoadTaskByPane: [UUID: Task<Void, Never>] = [:]
    private var syncBrowseTaskByPane: [UUID: Task<Void, Never>] = [:]
    private var pendingSelectionByPane: [UUID: (targetPath: String, urls: Set<URL>)] = [:]
    private var similarSearchToken = UUID()
    nonisolated(unsafe) private var splitSaveDebounceWork: DispatchWorkItem?
    nonisolated(unsafe) private var workspaceSwitcherSyncDebounceWork: DispatchWorkItem?
    internal private(set) var workspaceSwitcherSyncCountForTesting: Int = 0
    internal private(set) var layoutWorkspaceSwitcherCountForTesting: Int = 0
    internal private(set) var sidebarZoomSyncCountForTesting: Int = 0
    internal var hasPendingWorkspaceSwitcherSyncForTesting: Bool { workspaceSwitcherSyncDebounceWork != nil }
    private let paneProxy = PaneViewActionProxy()
    private var contextMenuTarget: (paneID: UUID, entries: [FileEntry])?

    private var sidebarVisible: Bool = true
    private var previewVisible: Bool = true
    private var rightPanelMode: RightPanelMode = .preview
    private var rightPanelAutoOpenedFromFileSelection = false
    private var rightPanelModeBeforeFileAutoOpen: RightPanelMode = .preview
    private var suppressFileAutoOpenForRevealCanonicalPath: String?
    private var fileAssociationLoadToken: UInt64 = 0
    private var fileAssociationLoadTask: Task<Void, Never>?
    internal var fileAssociationLoaderForTesting: (@Sendable (URL) async -> PluginBridgeHandler.OpenedFileEntry?)?
    private var stashVisible: Bool = false
    public private(set) var bottomAIPanelVisible: Bool = false
    private var liveBottomAIPanelHeight: CGFloat?
    private var pendingBottomAICollapse: Bool = false
    private var lastNonExpandedBottomAIHeight: CGFloat = BottomAIPanelView.defaultHeight
    private var isBottomAIPanelExpanded: Bool = false
    private var bottomAIAnimState:
        (startDate: Date, duration: TimeInterval, startH: CGFloat, targetH: CGFloat, startAlpha: CGFloat, targetAlpha: CGFloat, hidingOnComplete: Bool)?
    nonisolated(unsafe) private var bottomAIAnimTimer: DispatchSourceTimer?
    private var isCompactWindowMode: Bool = false
    public private(set) var isAutoCompactColumnsMode: Bool = false
    public var isAutoCompactSidebarMode: Bool { isAutoCompactColumnsMode }
    public var isAutoCompactRightPanelMode: Bool { isAutoCompactColumnsMode }
    public private(set) var currentWindowSplitClassification: WindowSplitClassification = .standard
    public private(set) var currentTypographyTier: TypographyTier = .standard
    private var workspacePopover: WorkspacePopoverController?
    private var toolbarCustomizerPopover: ToolbarCustomizerPopoverController?
    private var stashSmartClassifyRequestGeneration: Int = 0
    nonisolated(unsafe) private var stashExpiryTask: Task<Void, Never>?
    private var stashOpenedByAutoDetect = false
    private var sessionBaselineTabs: [SavedWorkspaceTab] = []
    private var sessionBaselineLayout: WorkspaceWindowLayout?
    private var isApplyingWorkspaceLayout = false
    private var isApplyingResponsiveLayout = false
    private var isApplyingRightPanelLayout = false
    public private(set) var hasBootstrapped = false
    private var isDraggingSidebarDivider = false
    private var sidebarDividerMovedDuringDrag = false
    private var isDraggingRightDivider = false
    private var rightDividerMovedDuringDrag = false
    private var isSnappingSidebarWidth = false
    private var sidebarSnapState: (startDate: Date, duration: TimeInterval, startW: CGFloat, targetW: CGFloat)?
    nonisolated(unsafe) private var sidebarSnapTimer: DispatchSourceTimer?
    private var hasCustomSidebarWidthOverride = false

    private var batchRenameWindow: BatchRenameWindowController?
    private var taskListWindow: TaskListWindowController?
    private var hashWindow: FileHashWindowController?
    private var matchSelectWindow: MatchSelectWindowController?
    private var syncSelectWindow: SyncSelectWindowController?
    private var folderSyncWindow: FolderSyncWindowController?
    private var archiveInspectorWindow: ArchiveInspectorWindowController?
    private var markdownEditorWindow: MarkdownEditorWindowController?
    private var markdownPeekPanel: MarkdownPeekPanelController?
    private lazy var inWindowPeekController: InWindowPeekOverlayController = makeInWindowPeekController()
    private var compressWindow: CompressOptionsWindowController?
    private var serverWindow: ConnectServerWindowController?
    private var sshQuickConnectWindow: SSHQuickConnectWindowController?
    private var transientRemoteServers: [UUID: ServerConnectionConfig] = [:]
    private var cloudDriveController: CloudDriveWindowController?
    private var preferencesWindow: PreferencesWindowController?
    private var preferencesDockedToMainWindow = true
    private var cloudDriveDockedToMainWindow = true
    private var allowCloseWithRunningTerminal = false
    private var isConfirmingTerminalClose = false
    internal static var terminateAppHandlerForTesting: (() -> Void)?
    internal var pendingCloseConfirmationTaskForTesting: Task<Void, Never>?
    private var serverDockedToMainWindow = true
    private var autoInboxDockedToMainWindow = true
    private var isRepositioningDockedDialog = false
    private struct PendingGhostDiffRequest {
        let plan: AIActionPlan
        let onAfterApprove: (@MainActor @Sendable (AIPlanExecutor.ExecutionReport) -> Void)?
    }

    private var fileInfoWindows: [String: FileInfoWindowController] = [:]
    private var fileInfoWindowOrder: [String] = []
    private var inspectorWindow: FileInfoWindowController?
    private var lastInspectorSelectionKey: String?
    private var convertImageWindow: ConvertImageWindowController?
    private var ghostDiffWindow: GhostDiffWindowController?
    private var quickLookOverrideURLs: [URL]?
    private var executionErrorSheet: AIExecutionErrorSheetController?
    private var pendingGhostDiffQueue: [PendingGhostDiffRequest] = []
    private var isDownloadsTidyBarDismissedForSession = false
    private var timelineWindow: TransactionTimelineWindowController?
    private var dedupeWindow: DedupeStudioWindowController?
    private var autoInboxWindow: AutoInboxRulesWindowController?
    private var viewOptionsPanelController: ViewOptionsPanelController?
    public var isViewOptionsPanelVisible: Bool { viewOptionsPanelController?.isVisible == true }
    internal var viewOptionsPanelForTesting: ViewOptionsPanelController? { viewOptionsPanelController }
    private var smartCleanWindow: SmartCleanWindowController?
    nonisolated(unsafe) private var activeAIIntentTask: Task<Void, Never>?
    private var aiIntentGeneration: UInt64 = 0
    private var indexActivityObserverID: UUID?
    private var isEmptyingTrash = false

    public var isAIIntentRunning: Bool { activeAIIntentTask != nil }
    internal var aiIntentPlannerOverrideForTesting: ((String, URL, [URL]) async -> AIActionPlan)?
    internal var activeGhostDiffWindowForTesting: GhostDiffWindowController? { ghostDiffWindow }

    private struct PaneAIRequestKey: Equatable, Sendable {
        let directoryPath: String
        let entryCount: Int
        let entrySignature: Int

        init(directory: URL, entries: [FileEntry]) {
            let normalizedDir = directory.standardizedFileURL.path
            self.directoryPath = normalizedDir
            self.entryCount = entries.count
            var hasher = Hasher()
            hasher.combine(normalizedDir)
            hasher.combine(entries.count)
            for entry in entries {
                hasher.combine(entry.url.standardizedFileURL.path)
                hasher.combine(entry.isDirectory)
                hasher.combine(entry.fileSize)
                hasher.combine(entry.modificationDate)
            }
            self.entrySignature = hasher.finalize()
        }
    }

    private var observerIDs: [UUID] = []
    private var taskListenerID: UUID?
    private var pluginManagerObserverID: UUID?
    private var lastForegroundResyncAt: Date = .distantPast
    private var folderBriefGenerationByPane: [UUID: UInt64] = [:]
    nonisolated(unsafe) private var spatialClusterTasks: [UUID: Task<Void, Never>] = [:]
    private var lastSpatialClusterKeyByPane: [UUID: PaneAIRequestKey] = [:]
    nonisolated(unsafe) private var folderBriefTasks: [UUID: Task<Void, Never>] = [:]
    private var lastFolderBriefKeyByPane: [UUID: PaneAIRequestKey] = [:]
    private var cachedFolderBriefByPane: [UUID: FolderBrief] = [:]
    internal var screenVisibleWidthOverrideForTesting: CGFloat?
    internal var screenVisibleSizeOverrideForTesting: NSSize?

    public var currentSidebarColumnState: ColumnDisplayState {
        guard sidebarVisible, !sidebarView.isHidden else { return .hidden }
        return sidebarView.isCompactRail ? .compactMin : .optimal
    }

    public var isRightPanelCompactMin: Bool {
        previewVisible
            && !rightPanelContainer.isHidden
            && rightPanelContainer.bounds.width > 0
            && rightPanelContainer.bounds.width < DesignTokens.previewCompactIconOnlyThreshold
    }

    public var currentRightPanelColumnState: ColumnDisplayState {
        guard previewVisible, !rightPanelContainer.isHidden else { return .hidden }
        return isRightPanelCompactMin ? .compactMin : .optimal
    }
    nonisolated(unsafe) private var windowCloseObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var appDidBecomeActiveObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var filePromiseObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var screenParamsObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var archiveQuickLookTask: Task<Void, Never>?
    nonisolated(unsafe) private var remoteQuickLookTask: Task<Void, Never>?
    private var remoteQuickLookTaskItems: [UUID: TaskQueue.TaskItem] = [:]
    private var remoteQuickLookGeneration: UInt64 = 0
    private var isPeekRemoteDownloadActive: Bool = false
    internal enum QuickLookPanelActionForTesting: Equatable, Sendable {
        case open(itemCount: Int)
        case reload(itemCount: Int)
    }
    internal var remoteQuickLookServerTransferOverrideForTesting: (@Sendable (FileEntry, ServerConnectionConfig, String, URL, TaskQueue.TaskItem) -> OpResult)?
    internal var quickLookPanelVisibilityOverrideForTesting: (() -> Bool)?
    internal var onQuickLookPanelEventForTesting: ((QuickLookPanelActionForTesting) -> Void)?
    internal var activeRemoteQuickLookTaskIDsForTesting: Set<UUID> {
        Set(remoteQuickLookTaskItems.keys)
    }
    internal var remoteQuickLookTaskForTesting: Task<Void, Never>? {
        remoteQuickLookTask
    }
    private var activeSaveBackUploadPaths: Set<String> = []
    internal var onRemoteEditSavedObservedForTesting: ((RemoteEditSession) -> Void)?
    internal var externalSSHLauncherOverrideForTesting: ((SSHProcessSpec, String?) -> Result<String, FileOpError>)?
    internal var embeddedSSHLauncherOverrideForTesting: ((SSHLaunchTarget, String?) -> Bool)?
    private var pendingSaveBackSessionsByPath: [String: RemoteEditSession] = [:]
    nonisolated(unsafe) private var pruneRemoteSessionsWork: DispatchWorkItem?

    internal private(set) var syncWorkspaceCountForTesting: Int = 0
    internal private(set) var reloadAllVisiblePanesCountForTesting: Int = 0
    internal private(set) var spatialClusterTaskSpawnCountForTesting: Int = 0
    internal private(set) var folderBriefTaskSpawnCountForTesting: Int = 0
    internal private(set) var archiveListReloadCountForTesting: Int = 0

    internal func resetPerformanceCountersForTesting() {
        syncWorkspaceCountForTesting = 0
        reloadAllVisiblePanesCountForTesting = 0
        spatialClusterTaskSpawnCountForTesting = 0
        folderBriefTaskSpawnCountForTesting = 0
        previewPanel.resetPerformanceCountersForTesting()
    }

    public init(state: AppState = .shared) {
        self.state = state
        let size = DesignTokens.defaultWindowSize
        let window = GotooMainWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Gotoo"
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let toolbar = NSToolbar(identifier: NSToolbar.Identifier("GotooMainToolbar"))
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        window.minSize = DesignTokens.minWindowSize
        window.collectionBehavior = [.fullScreenPrimary]
        self.rightPanelContainer = RightPanelContainerView(previewPanel: previewPanel, terminalPanel: terminalPanel)
        super.init(window: window)
        window.delegate = self
        window.onMouseButtonNavigation = { [weak self] btn in
            self?.handleMouseButtonNavigation(buttonNumber: btn) ?? false
        }
        window.onSwipeNavigation = { [weak self] dx in
            self?.handleSwipeNavigation(deltaX: dx) ?? false
        }
        window.onInterceptKeyDown = { [weak self] event in
            self?.handleWindowKeyDownIntercept(event) ?? false
        }
        window.onDidChangeFirstResponder = { [weak self] responder in
            self?.handleWindowFirstResponderChanged(responder)
        }

        sidebarVisible = state.settings.showSidebar
        previewVisible = state.settings.showPreview
        toolbarView.stateOverride = state
        tabBarView.stateOverride = state
        sidebarView.stateOverride = state
        statusBar.stateOverride = state

        buildWindowHierarchy()
        wireUpEvents()
        setupObservers()
        GotooWindowManager.shared.register(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        splitSaveDebounceWork?.cancel()
        workspaceSwitcherSyncDebounceWork?.cancel()
        pruneRemoteSessionsWork?.cancel()
        sidebarSnapTimer?.cancel()
        sidebarSnapTimer = nil
        bottomAIAnimTimer?.cancel()
        bottomAIAnimTimer = nil
        for task in spatialClusterTasks.values {
            task.cancel()
        }
        spatialClusterTasks.removeAll()
        for task in folderBriefTasks.values {
            task.cancel()
        }
        folderBriefTasks.removeAll()
        activeAIIntentTask?.cancel()
        activeAIIntentTask = nil
        if let windowCloseObserver {
            NotificationCenter.default.removeObserver(windowCloseObserver)
        }
        if let appDidBecomeActiveObserver {
            NotificationCenter.default.removeObserver(appDidBecomeActiveObserver)
        }
        if let filePromiseObserver {
            NotificationCenter.default.removeObserver(filePromiseObserver)
        }
        if let screenParamsObserver {
            NotificationCenter.default.removeObserver(screenParamsObserver)
        }
        archiveQuickLookTask?.cancel()
        remoteQuickLookTask?.cancel()
        let targetState = state
        let obs = observerIDs
        let tid = taskListenerID
        let pmid = pluginManagerObserverID
        Task { @MainActor in
            for id in obs {
                targetState.removeObserver(id)
            }
            if targetState !== AppState.shared {
                targetState.detachFromSharedParent()
            }
            if let tid {
                TaskQueue.shared.removeChangeListener(tid)
            }
            if let pmid {
                PluginManager.shared.removeObserver(pmid)
            }
        }
    }

    // MARK: - 窗口层级构建

    private func buildWindowHierarchy() {
        guard let window, let root = window.contentView else { return }
        root.wantsLayer = true
        isApplyingResponsiveLayout = true
        isApplyingRightPanelLayout = true

        mainSplitView.isVertical = true
        mainSplitView.dividerStyle = .thin
        mainSplitView.delegate = self
        mainSplitView.collapsedLeadingEdgeDragRectProvider = { [weak self] sv in
            guard let self,
                self.mainSplitView.isSubviewCollapsed(self.sidebarView) || self.sidebarView.isHidden
            else {
                return .zero
            }
            let topInset = self.effectiveToolbarHeight
            let h = max(0, sv.bounds.height - topInset - 6)
            guard h > 0 else { return .zero }
            return NSRect(x: 0, y: topInset, width: 14, height: h)
        }
        mainSplitView.onInteractiveDragDidBegin = { [weak self] dividerIndex in
            guard let self, dividerIndex == 0 else { return }
            self.cancelSidebarSnapAnimation()
            self.isDraggingSidebarDivider = true
            self.sidebarDividerMovedDuringDrag = false
        }
        mainSplitView.onInteractiveDragDidEnd = { [weak self] dividerIndex in
            guard let self, dividerIndex == 0 else { return }
            self.handleSidebarInteractiveDragDidEnd()
        }
        mainSplitView.onCollapsedLeadingEdgeDoubleClick = { [weak self] in
            self?.expandSidebarToOptimalWidth(animated: true)
        }
        mainSplitView.onProgrammaticDividerDidChange = { [weak self] _ in
            guard let self else { return }
            self.handleProgrammaticSplitResize(self.mainSplitView)
        }

        contentSplitView.isVertical = true
        contentSplitView.dividerStyle = .thin
        contentSplitView.delegate = self
        contentSplitView.onInteractiveDragDidBegin = { [weak self] dividerIndex in
            guard let self, dividerIndex == 0 else { return }
            self.isDraggingRightDivider = true
            self.rightDividerMovedDuringDrag = false
        }
        contentSplitView.onInteractiveDragDidEnd = { [weak self] dividerIndex in
            guard let self, dividerIndex == 0 else { return }
            self.handleRightPanelInteractiveDragDidEnd()
        }
        contentSplitView.onDividerDoubleClick = { [weak self] dividerIndex in
            guard let self, dividerIndex == 0 else { return }
            self.toggleRightPanelOptimalWidth()
        }
        contentSplitView.onProgrammaticDividerDidChange = { [weak self] _ in
            guard let self else { return }
            self.handleProgrammaticSplitResize(self.contentSplitView)
        }

        workspaceGrid.frame = workspaceContainer.bounds
        workspaceGrid.autoresizingMask = [.width, .height]
        workspaceGrid.onLayoutTreeDidRebuild = { [weak self] in
            self?.rebuildKeyViewLoop()
        }
        workspaceContainer.addSubview(workspaceGrid)

        contentSplitView.addArrangedSubview(workspaceContainer)
        contentSplitView.addArrangedSubview(rightPanelContainer)
        contentSplitView.setHoldingPriority(.defaultLow - 10, forSubviewAt: 0)
        contentSplitView.setHoldingPriority(.defaultLow + 10, forSubviewAt: 1)

        rightColumnView.onDidLayout = { [weak self] in
            self?.layoutRightColumn()
        }
        for v: NSView in [toolbarView, tabBarView, contentSplitView, stashShelf, bottomAIPanel, statusBar] {
            rightColumnView.addSubview(v)
        }

        mainSplitView.frame = root.bounds
        mainSplitView.addArrangedSubview(sidebarView)
        mainSplitView.addArrangedSubview(rightColumnView)
        mainSplitView.setHoldingPriority(.defaultLow + 10, forSubviewAt: 0)
        mainSplitView.setHoldingPriority(.defaultLow - 10, forSubviewAt: 1)
        mainSplitView.autoresizingMask = [.width, .height]
        root.addSubview(mainSplitView)
        root.addSubview(sidebarZoomButton)
        root.addSubview(workspaceSwitcher)

        tabBarView.isHidden = state.tabs.count <= 1
        stashShelf.isHidden = !stashVisible
        bottomAIPanel.isHidden = !bottomAIPanelVisible
        sidebarView.isHidden = !sidebarVisible
        rightPanelContainer.isHidden = !previewVisible
        rightPanelContainer.setContainerVisible(previewVisible)
        rightPanelContainer.setMode(rightPanelMode, notify: false)
        previewPanel.setPanelActive(isPreviewPanelActive)
        toolbarView.setSidebarVisible(sidebarVisible)
        statusBar.setSidebarVisible(sidebarVisible)

        sidebarView.setNodes(state.sidebarNodes)
        let defaultSize = DesignTokens.defaultWindowSize
        if let visible = (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            let clampedW = min(defaultSize.width, max(window.minSize.width, visible.width))
            let clampedH = min(defaultSize.height, max(window.minSize.height, visible.height))
            window.setContentSize(NSSize(width: clampedW, height: clampedH))
            window.center()
            let aligned = Self.clampedWindowFrame(window.frame, minSize: window.minSize, visibleScreenFrame: visible)
            if aligned != window.frame {
                window.setFrame(aligned, display: false)
            }
        } else {
            window.setContentSize(defaultSize)
            window.center()
        }
        window.layoutIfNeeded()
        isApplyingResponsiveLayout = false
        isApplyingRightPanelLayout = false
        applyWindowTypographyTier(currentTypographyTier)
        applyInitialSplitPositions()
        syncWorkspaceSwitcher()
        rebuildKeyViewLoop()
    }

    public func applyInitialSplitPositions() {
        guard let window, let root = window.contentView else { return }
        updateResponsiveLayoutMode(windowSize: root.bounds.size)
        sidebarView.headerHeight = effectiveToolbarHeight

        let wantCompact = state.settings.sidebarCompactRail || isAutoCompactColumnsMode
        isApplyingResponsiveLayout = true
        mainSplitView.frame = root.bounds
        let sw =
            wantCompact
            ? DesignTokens.sidebarCompactRailWidth
            : preferredExpandedSidebarWidth()
        if sidebarVisible {
            sidebarView.isHidden = false
            let rightW = max(effectiveCenterMinWidth, root.bounds.width - sw - mainSplitView.dividerThickness)
            sidebarView.frame = NSRect(x: 0, y: 0, width: sw, height: root.bounds.height)
            rightColumnView.frame = NSRect(
                x: sw + mainSplitView.dividerThickness,
                y: 0,
                width: rightW,
                height: root.bounds.height
            )
            mainSplitView.adjustSubviews()
            mainSplitView.setPosition(sw, ofDividerAt: 0)
        } else {
            sidebarView.isHidden = true
            sidebarView.frame = NSRect(x: 0, y: 0, width: 0, height: root.bounds.height)
            rightColumnView.frame = root.bounds
            mainSplitView.adjustSubviews()
        }
        sidebarView.setCompactRail(wantCompact)
        mainSplitView.layoutSubtreeIfNeeded()
        sidebarView.layoutSubtreeIfNeeded()
        isApplyingResponsiveLayout = false

        layoutRightColumn()
        isApplyingRightPanelLayout = true
        if previewVisible {
            rightPanelContainer.isHidden = false
            rightPanelContainer.setContainerVisible(true)
            let divT = contentSplitView.dividerThickness
            let pw = resolvedTargetRightPanelWidth()
            let centerW = max(effectiveCenterMinWidth, contentSplitView.bounds.width - divT - pw)
            workspaceContainer.frame = NSRect(x: 0, y: 0, width: centerW, height: contentSplitView.bounds.height)
            rightPanelContainer.frame = NSRect(x: centerW + divT, y: 0, width: pw, height: contentSplitView.bounds.height)
            contentSplitView.adjustSubviews()
            contentSplitView.setPosition(centerW, ofDividerAt: 0)
        } else {
            rightPanelContainer.isHidden = true
            rightPanelContainer.setContainerVisible(false)
            workspaceContainer.frame = contentSplitView.bounds
            contentSplitView.adjustSubviews()
        }
        contentSplitView.layoutSubtreeIfNeeded()
        isApplyingRightPanelLayout = false

        layoutWorkspaceSwitcher()
        toolbarView.setTrafficLightsLeadingInset(effectiveToolbarLeadingInset)
        layoutRightColumn()
        syncBarColumnSplitMetrics()
        syncSidebarZoomButton()
        toolbarView.layoutSubtreeIfNeeded()
    }

    /// 按确定性逻辑阅读顺序重建主窗口键视图循环（侧栏开关 → 工作区切换 → 侧栏[+ 活跃筛选栏] → 工具栏 → 标签栏 → 工作区窗格 → 右侧栏 → 暂存架 → 底部 AI 面板 → 状态栏）。
    public func rebuildKeyViewLoop() {
        guard let window else { return }
        var orderedRoots: [NSView] = [
            sidebarZoomButton,
            workspaceSwitcher,
            sidebarView,
        ]
        if let stitchedFilterBar = stitchedActiveSearchFilterBarForKeyViewLoop() {
            orderedRoots.append(stitchedFilterBar)
        }
        orderedRoots.append(contentsOf: [
            toolbarView,
            tabBarView,
            workspaceGrid,
            rightPanelContainer,
            stashShelf,
            bottomAIPanel,
            statusBar,
        ])
        GotooKeyViewLoop.rebuild(
            in: window,
            orderedRoots: orderedRoots,
            preferredInitialFirstResponder: preferredInitialFirstResponderView()
        )
    }

    private func stitchedActiveSearchFilterBarForKeyViewLoop() -> SearchFilterBarView? {
        guard sidebarVisible,
            !sidebarView.isHidden,
            !mainSplitView.isSubviewCollapsed(sidebarView),
            sidebarView.isInlineSearchExpanded,
            let activeID = state.activePane?.id,
            let filterBar = workspaceGrid.paneView(for: activeID)?.browserView.searchFilterBar,
            !filterBar.isHidden,
            !filterBar.isHiddenOrHasHiddenAncestor
        else {
            return nil
        }
        return filterBar
    }

    private func preferredInitialFirstResponderView() -> NSView? {
        func firstContentKeyView(in root: NSView) -> NSView? {
            guard !root.isHidden, root.alphaValue > 0.01 else { return nil }
            if let table = root as? NSTableView, table.isEnabled {
                return table
            }
            if root is NSCollectionView || root is SpatialCanvasView {
                return root
            }
            for sub in root.subviews {
                if let match = firstContentKeyView(in: sub) {
                    return match
                }
            }
            return nil
        }

        if let activeBrowser = workspaceGrid.activePaneView(for: state.activeTab)?.browserView {
            if activeBrowser.loadStateOverlay.isFullPaneOverlay {
                return activeBrowser.loadStateOverlay.visibleActionButtons.first(where: \.isEnabled)
                    ?? activeBrowser.loadStateOverlay
            }
            if let content = firstContentKeyView(in: activeBrowser) {
                return content
            }
        }
        if let gridContent = firstContentKeyView(in: workspaceGrid) {
            return gridContent
        }
        return firstContentKeyView(in: sidebarView)
    }

    public func windowDidResize(_ notification: Notification) {
        layoutWindowSubtree()
        syncDockedDialogs()
        if !isApplyingWorkspaceLayout {
            scheduleWorkspaceSwitcherSync()
        }
    }

    public func windowDidMove(_ notification: Notification) {
        if let rootSize = window?.contentView?.bounds.size {
            updateResponsiveLayoutMode(windowSize: rootSize)
        }
        syncDockedDialogs()
        if !isApplyingWorkspaceLayout {
            scheduleWorkspaceSwitcherSync()
        }
    }

    public func windowDidChangeScreen(_ notification: Notification) {
        layoutWindowSubtree()
    }

    public func windowDidChangeScreenProfile(_ notification: Notification) {
        layoutWindowSubtree()
    }

    public func windowDidEndLiveResize(_ notification: Notification) {
        flushPendingWorkspaceSwitcherSync()
    }

    private func scheduleWorkspaceSwitcherSync() {
        workspaceSwitcherSyncDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.workspaceSwitcherSyncDebounceWork = nil
            if !self.isApplyingWorkspaceLayout {
                self.syncWorkspaceSwitcher()
            }
        }
        workspaceSwitcherSyncDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func flushPendingWorkspaceSwitcherSync() {
        guard let work = workspaceSwitcherSyncDebounceWork else { return }
        work.cancel()
        workspaceSwitcherSyncDebounceWork = nil
        if !isApplyingWorkspaceLayout {
            syncWorkspaceSwitcher()
        }
    }

    public func windowDidEnterFullScreen(_ notification: Notification) {
        layoutWindowSubtree()
    }

    public func windowDidExitFullScreen(_ notification: Notification) {
        layoutWindowSubtree()
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        AppState.focusedWindowState = state
        sidebarView.setWindowActive(true)
        workspaceGrid.refreshWindowFocusState()
        if window?.isVisible == true,
            !state.tabs.isEmpty,
            Date().timeIntervalSince(lastForegroundResyncAt) >= 0.8
        {
            lastForegroundResyncAt = Date()
            resyncVisibleLocalPanes()
        }
        let env = ProcessInfo.processInfo.environment
        if shouldRunAutoStashWatcher && env["GOTOO_SNAPSHOT"] == nil && env["XCTestConfigurationFilePath"] == nil {
            autoStashService.ensureWatchersActiveAndScan()
        }
    }

    public func windowDidResignKey(_ notification: Notification) {
        sidebarView.setWindowActive(false)
        workspaceGrid.refreshWindowFocusState()
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowCloseWithRunningTerminal
            || (!terminalPanel.hasRunningTasks && !rightPanelContainer.hasDirtyPluginHosts)
        {
            return true
        }
        requestConfirmedWindowClose(terminatingApp: false)
        return false
    }

    public func windowWillClose(_ notification: Notification) {
        pendingCloseConfirmationTaskForTesting?.cancel()
        pendingCloseConfirmationTaskForTesting = nil
        isConfirmingTerminalClose = false
        GotooWindowManager.shared.unregister(self)
        if AppState.focusedWindowState === state {
            AppState.focusedWindowState = GotooWindowManager.shared.primaryController?.state
        }
        for id in observerIDs {
            state.removeObserver(id)
        }
        observerIDs.removeAll()
        if state !== AppState.shared {
            state.detachFromSharedParent()
        }
        workspaceGrid.stopAllWatchers()
        splitSaveDebounceWork?.cancel()
        splitSaveDebounceWork = nil
        workspaceSwitcherSyncDebounceWork?.cancel()
        workspaceSwitcherSyncDebounceWork = nil
        pruneRemoteSessionsWork?.cancel()
        pruneRemoteSessionsWork = nil
        cancelSidebarSnapAnimation()
        cancelRemoteQuickLookDownload()
        archiveQuickLookTask?.cancel()
        archiveQuickLookTask = nil
        for pane in state.tabs.flatMap(\.panes) {
            ArchiveSessionPasswordStore.shared.clearSession(pane.id)
        }
        GotooWindowManager.shared.pruneClosedRemoteSessions()
        rightPanelContainer.teardownAllPluginHosts()
        terminalPanel.terminateSession()
        stashExpiryTask?.cancel()
        stashExpiryTask = nil
        for task in directoryLoadTaskByPane.values {
            task.cancel()
        }
        directoryLoadTaskByPane.removeAll()
        spotlightSession.stop()
        directorySearchCancellation?.cancel()
        directorySearchCancellation = nil
        directorySearchToken = UUID()
        for task in folderBriefTasks.values {
            task.cancel()
        }
        folderBriefTasks.removeAll()
        lastFolderBriefKeyByPane.removeAll()
        cachedFolderBriefByPane.removeAll()
        for task in syncBrowseTaskByPane.values {
            task.cancel()
        }
        syncBrowseTaskByPane.removeAll()
        stashSmartClassifyRequestGeneration += 1
        toolbarView.dismissHoverMenus()
        statusBar.dismissHoverMenus()
        workspacePopover?.closePopover()
        viewOptionsPanelController?.close(restoreFocus: false)
        stashShelf.dismissAllHoverPanels()
        if let id = indexActivityObserverID {
            state.aiCoordinator.removeIndexActivityObserver(id)
            indexActivityObserverID = nil
        }
    }

    private func trafficLightsTrailingX() -> CGFloat {
        guard let window, !window.styleMask.contains(.fullScreen) else {
            return 0
        }
        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        return types.compactMap { window.standardWindowButton($0) }
            .filter { !$0.isHidden }
            .map { $0.convert($0.bounds, to: nil).maxX }
            .max() ?? 0
    }

    private func layoutWorkspaceSwitcher() {
        guard let root = window?.contentView else { return }
        let h = root.bounds.height
        guard h > 0 else { return }
        layoutWorkspaceSwitcherCountForTesting += 1
        let toolH = effectiveToolbarHeight
        let midY = h - toolH + floor((toolH - 26) / 2)

        let isFullScreen = window?.styleMask.contains(.fullScreen) == true
        let trafficMaxX = trafficLightsTrailingX()
        let btnStartX: CGFloat
        if isFullScreen {
            btnStartX = DesignTokens.windowEdgeMargin
        } else if trafficMaxX > 0 {
            btnStartX = ceil(trafficMaxX) + 8
        } else {
            btnStartX = DesignTokens.trafficLightsClearance
        }
        sidebarZoomButton.frame = NSRect(x: btnStartX, y: midY, width: 26, height: 26)
        let startX = sidebarZoomButton.frame.maxX + 4

        let windowW = root.bounds.width
        let adaptiveMaxW: CGFloat
        if windowW >= 1160 {
            adaptiveMaxW = min(240, max(168, floor(windowW * 0.19)))
        } else if windowW >= DesignTokens.compactWindowWidthThreshold {
            adaptiveMaxW = min(200, max(144, floor(windowW * 0.18)))
        } else {
            adaptiveMaxW = min(156, max(112, floor(windowW * 0.19)))
        }
        let idealW = max(68, workspaceSwitcher.intrinsicContentSize.width)
        let width = min(adaptiveMaxW, idealW)

        workspaceSwitcher.frame = NSRect(x: startX, y: midY, width: width, height: 26)
        workspaceSwitcher.layoutSubtreeIfNeeded()
        syncSidebarZoomButton()
    }

    private func syncSidebarZoomButton() {
        sidebarZoomSyncCountForTesting += 1
        let isExpanded = sidebarVisible && !sidebarView.isCompactRail
        sidebarZoomButton.isToggledOn = isExpanded
        if !isExpanded {
            sidebarZoomButton.toolTip = GotooTooltipController.tooltipText("展开侧栏", action: .toggleSidebar)
        } else {
            let idealFull = optimalSidebarFullWidth()
            let base = abs(sidebarView.bounds.width - idealFull) > 8 ? "最佳宽度" : "收起侧栏"
            sidebarZoomButton.toolTip = GotooTooltipController.tooltipText(base, action: .toggleSidebar)
        }
    }

    private var effectiveCenterMinWidth: CGFloat {
        isCompactWindowMode ? DesignTokens.centerCompactMinWidth : DesignTokens.centerMinWidth
    }

    private var effectivePreviewMinWidth: CGFloat {
        isCompactWindowMode ? DesignTokens.previewCompactMinWidth : DesignTokens.previewMinWidth
    }

    private var effectiveToolbarHeight: CGFloat {
        let scaledToolbarH = DesignTokens.scaledTitleToolbarHeight
        guard let window, !window.styleMask.contains(.fullScreen) else {
            return scaledToolbarH
        }
        let topInset = window.frame.height - window.contentLayoutRect.maxY
        if topInset >= 34 && topInset <= 52 {
            return DesignTokens.activeTextScale > 1.0 ? max(round(topInset), scaledToolbarH) : round(topInset)
        }
        return scaledToolbarH
    }

    private var effectiveToolbarLeadingInset: CGFloat {
        let rightColMinX: CGFloat
        if rightColumnView.frame.width > 0 {
            rightColMinX = rightColumnView.frame.minX
        } else if sidebarVisible {
            let sidebarW: CGFloat
            if sidebarView.bounds.width > 0 {
                sidebarW = sidebarView.bounds.width
            } else {
                sidebarW =
                    sidebarView.isCompactRail
                    ? DesignTokens.sidebarCompactRailWidth
                    : DesignTokens.sidebarMinWidth
            }
            rightColMinX = sidebarW + mainSplitView.dividerThickness
        } else {
            rightColMinX = mainSplitView.dividerThickness
        }

        if workspaceSwitcher.frame.width > 0 {
            let switcherOverflow = ceil(workspaceSwitcher.frame.maxX) - rightColMinX
            if switcherOverflow > 0 {
                return max(4, switcherOverflow + 8)
            }
        }
        if sidebarVisible {
            return 4
        }
        if window?.styleMask.contains(.fullScreen) == true {
            return DesignTokens.windowEdgeMargin
        }
        let trafficMaxX = trafficLightsTrailingX()
        if trafficMaxX > 0 {
            return ceil(trafficMaxX) + 12
        }
        return DesignTokens.trafficLightsClearance
    }

    private func applyWindowTypographyTier(_ tier: TypographyTier) {
        previewPanel.setWindowTypographyTier(tier)
        terminalPanel.setTypographyTier(tier)
        workspaceGrid.setTypographyTier(tier)
        sidebarView.setTypographyTier(tier)
        toolbarView.setTypographyTier(tier)
        workspaceSwitcher.setTypographyTier(tier)
        tabBarView.setTypographyTier(tier)
        statusBar.setTypographyTier(tier)
        stashShelf.setTypographyTier(tier)
        bottomAIPanel.setTypographyTier(tier)
    }

    private func currentScreenVisibleSize() -> NSSize {
        if let override = screenVisibleSizeOverrideForTesting, override.width > 0, override.height > 0 {
            return override
        }
        let screenVisible = (window?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
        let width = (screenVisibleWidthOverrideForTesting.flatMap { $0 > 0 ? $0 : nil }) ?? screenVisible?.width ?? 1512
        let height = screenVisible?.height ?? 982
        return NSSize(width: width, height: height)
    }

    internal func autoCompactSidebarWidthThreshold() -> CGFloat {
        ThreeColumnLayoutPolicy.autoCompactWidthThreshold(forScreenVisibleWidth: currentScreenVisibleSize().width)
    }

    internal func autoCompactColumnsWidthThreshold() -> CGFloat {
        autoCompactSidebarWidthThreshold()
    }

    private func preferredOptimalRightPanelWidth() -> CGFloat {
        let saved = CGFloat(state.settings.previewWidth)
        let baseline = saved >= DesignTokens.previewOptimalMinWidth ? saved : DesignTokens.previewDefaultWidth
        return min(DesignTokens.previewMaxWidth, max(DesignTokens.previewOptimalMinWidth, baseline))
    }

    private func resolvedTargetRightPanelWidth(preferredMinWidth: CGFloat? = nil, forceCompact: Bool? = nil) -> CGFloat {
        let wantCompact = forceCompact ?? (isAutoCompactColumnsMode || state.settings.previewCompactWidth)
        let divT = contentSplitView.dividerThickness
        let availableW = contentSplitView.bounds.width
        let minW = effectivePreviewMinWidth
        let maxAllowed =
            availableW > 0
            ? max(minW, min(DesignTokens.previewMaxWidth, availableW - effectiveCenterMinWidth - divT))
            : DesignTokens.previewMaxWidth
        if wantCompact {
            return min(maxAllowed, minW)
        }
        let base = preferredOptimalRightPanelWidth()
        let desired = preferredMinWidth.map { max(base, $0) } ?? base
        return min(maxAllowed, max(minW, desired))
    }

    private func applyRightPanelWidth(_ targetW: CGFloat) {
        guard previewVisible, !rightPanelContainer.isHidden else { return }
        if rightColumnView.bounds.width > 0,
            abs(contentSplitView.frame.width - rightColumnView.bounds.width) > 0.5
        {
            contentSplitView.frame.size.width = rightColumnView.bounds.width
        }
        let divT = contentSplitView.dividerThickness
        let totalW = contentSplitView.bounds.width
        guard totalW > divT else { return }
        let maxAllowed = max(effectivePreviewMinWidth, totalW - effectiveCenterMinWidth - divT)
        let clampedW = min(maxAllowed, max(effectivePreviewMinWidth, targetW))
        let centerW = max(effectiveCenterMinWidth, totalW - divT - clampedW)
        isApplyingRightPanelLayout = true
        defer { isApplyingRightPanelLayout = false }
        if contentSplitView.isSubviewCollapsed(rightPanelContainer) || rightPanelContainer.frame.width <= 0 {
            workspaceContainer.frame = NSRect(x: 0, y: 0, width: centerW, height: contentSplitView.bounds.height)
            rightPanelContainer.frame = NSRect(
                x: centerW + divT,
                y: 0,
                width: max(0, totalW - divT - centerW),
                height: contentSplitView.bounds.height
            )
            contentSplitView.adjustSubviews()
        }
        contentSplitView.setPosition(centerW, ofDividerAt: 0)
        contentSplitView.layoutSubtreeIfNeeded()
    }

    private func updateResponsiveLayoutMode(windowSize: NSSize) {
        let windowWidth = windowSize.width
        let windowHeight = windowSize.height
        let desiredTypographyTier: TypographyTier =
            ((windowWidth > 0 && windowWidth < DesignTokens.compactWindowWidthThreshold)
                || (windowHeight > 0 && windowHeight < DesignTokens.compactWindowHeightThreshold)) ? .compact : .standard
        if desiredTypographyTier != currentTypographyTier {
            currentTypographyTier = desiredTypographyTier
            applyWindowTypographyTier(desiredTypographyTier)
        }

        let decision = ThreeColumnLayoutPolicy.evaluate(
            windowSize: windowSize,
            screenVisibleSize: currentScreenVisibleSize(),
            sidebarVisible: sidebarVisible,
            desktopSidebarCompactRail: state.settings.sidebarCompactRail,
            rightPanelVisible: previewVisible,
            desktopRightCompactMin: state.settings.previewCompactWidth
        )
        currentWindowSplitClassification = decision.classification
        let compactWindowChanged = decision.isCompactWindow != isCompactWindowMode
        let autoCompactColumnsChanged = decision.autoCompactSideColumns != isAutoCompactColumnsMode
        guard compactWindowChanged || autoCompactColumnsChanged else { return }

        cancelSidebarSnapAnimation()
        isApplyingResponsiveLayout = true
        defer { isApplyingResponsiveLayout = false }
        isCompactWindowMode = decision.isCompactWindow
        isAutoCompactColumnsMode = decision.autoCompactSideColumns
        if windowSize.width > 0, windowSize.height > 0, mainSplitView.frame.size != windowSize {
            mainSplitView.frame = NSRect(origin: .zero, size: windowSize)
        }
        if autoCompactColumnsChanged {
            let wantCompactRail = (decision.leftState == .compactMin)
            if sidebarVisible {
                let targetSidebarW =
                    wantCompactRail
                    ? DesignTokens.sidebarCompactRailWidth
                    : preferredExpandedSidebarWidth()
                mainSplitView.setPosition(targetSidebarW, ofDividerAt: 0)
                mainSplitView.layoutSubtreeIfNeeded()
            }
            sidebarView.setCompactRail(wantCompactRail)
            sidebarView.layoutSubtreeIfNeeded()
        } else {
            mainSplitView.layoutSubtreeIfNeeded()
        }

        if previewVisible, !rightPanelContainer.isHidden,
            autoCompactColumnsChanged || (compactWindowChanged && (decision.rightState == .compactMin || !decision.isCompactWindow))
        {
            let targetRightW = resolvedTargetRightPanelWidth(forceCompact: decision.rightState == .compactMin)
            applyRightPanelWidth(targetRightW)
        }
        syncBarColumnSplitMetrics()
    }

    public func layoutWindowSubtree() {
        guard let root = window?.contentView else { return }
        updateResponsiveLayoutMode(windowSize: root.bounds.size)
        sidebarView.headerHeight = effectiveToolbarHeight
        layoutWorkspaceSwitcher()
        toolbarView.setTrafficLightsLeadingInset(effectiveToolbarLeadingInset)
        mainSplitView.frame = root.bounds
        mainSplitView.layoutSubtreeIfNeeded()
        layoutRightColumn()
        inWindowPeekController.syncFrame(to: root.bounds)
    }

    private func maxBottomAIPanelHeight() -> CGFloat {
        let h = rightColumnView.bounds.height
        guard h > 0 else { return BottomAIPanelView.defaultHeight }
        let toolH = effectiveToolbarHeight
        let tabH: CGFloat = state.tabs.count > 1 ? DesignTokens.scaledTabBarHeight : 0
        let statusH = DesignTokens.scaledStatusBarHeight
        let stashH: CGFloat = stashVisible ? (DesignTokens.stashShelfHeight + 4) : 0
        let interCardGap: CGFloat = stashVisible ? 10 : 6
        return max(BottomAIPanelView.minHeight, min(540, h - toolH - tabH - statusH - stashH - interCardGap - 160))
    }

    private func layoutRightColumn() {
        let w = rightColumnView.bounds.width
        let h = rightColumnView.bounds.height
        guard w > 0 && h > 0 else { return }

        let toolH = effectiveToolbarHeight
        toolbarView.setTrafficLightsLeadingInset(effectiveToolbarLeadingInset)
        let showTabs = state.tabs.count > 1
        let tabH: CGFloat = showTabs ? DesignTokens.scaledTabBarHeight : 0
        let statusH = DesignTokens.scaledStatusBarHeight
        let stashH: CGFloat = stashVisible ? (DesignTokens.stashShelfHeight + 4) : 0
        let maxAIH = maxBottomAIPanelHeight()
        let configuredAIH = CGFloat(state.settings.bottomAIPanelHeight)
        let showingAI = bottomAIPanelVisible || (bottomAIAnimState != nil)
        let aiH: CGFloat
        if let liveH = liveBottomAIPanelHeight, showingAI {
            aiH = max(0, min(maxAIH, liveH))
        } else {
            aiH = bottomAIPanelVisible ? min(maxAIH, max(BottomAIPanelView.minHeight, configuredAIH)) : 0
        }

        let aiTopGap: CGFloat = showingAI ? min(6, max(0, round(aiH * 0.25))) : 0
        let stashBottomGap: CGFloat = (showingAI && stashVisible) ? aiTopGap : 0
        let contentBottomGap: CGFloat = stashVisible ? 4 : (showingAI ? aiTopGap : 0)

        toolbarView.frame = NSRect(x: 0, y: h - toolH, width: w, height: toolH)
        let wasTabBarHidden = tabBarView.isHidden
        tabBarView.isHidden = !showTabs
        tabBarView.frame = NSRect(x: 0, y: h - toolH - tabH, width: w, height: tabH)
        if tabBarView.isHidden != wasTabBarHidden {
            rebuildKeyViewLoop()
        }
        statusBar.frame = NSRect(x: 0, y: 0, width: w, height: statusH + 2)
        bottomAIPanel.isHidden = !showingAI
        bottomAIPanel.hasSidebar = sidebarVisible
        bottomAIPanel.frame = NSRect(x: 0, y: statusH, width: w, height: aiH)
        stashShelf.isHidden = !stashVisible
        stashShelf.frame = NSRect(x: 0, y: statusH + aiH + stashBottomGap, width: w, height: stashH)

        let contentMinY = statusH + aiH + stashBottomGap + stashH + contentBottomGap
        let bodyH = max(120, h - toolH - tabH - contentMinY)
        previewPanel.setBottomPanelVisible(showingAI)
        let prevContentW = contentSplitView.frame.width
        let prevContentH = contentSplitView.frame.height
        contentSplitView.frame = NSRect(x: 0, y: contentMinY, width: w, height: bodyH)
        if abs(prevContentW - w) > 0.5 || abs(prevContentH - bodyH) > 0.5 {
            contentSplitView.layoutSubtreeIfNeeded()
        }
        if previewVisible,
            !rightPanelContainer.isHidden,
            !contentSplitView.isSubviewCollapsed(rightPanelContainer),
            !isApplyingRightPanelLayout,
            !isDraggingRightDivider
        {
            let divT = contentSplitView.dividerThickness
            let usableW = max(0, contentSplitView.bounds.width - divT)
            let minRightW = effectivePreviewMinWidth
            if usableW >= minRightW && rightPanelContainer.frame.width < minRightW - 0.5 {
                let targetRightW = min(usableW, minRightW)
                let centerW = max(0, usableW - targetRightW)
                isApplyingRightPanelLayout = true
                contentSplitView.setPosition(centerW, ofDividerAt: 0)
                contentSplitView.layoutSubtreeIfNeeded()
                isApplyingRightPanelLayout = false
            }
        }
        syncBarColumnSplitMetrics()
    }

    private func currentColumnBarSplitMetrics() -> ColumnBarSplitMetrics {
        let w = rightColumnView.bounds.width
        let centerMinX: CGFloat = sidebarVisible ? 4 : DesignTokens.windowEdgeMargin
        let defaultMaxX = max(centerMinX + 80, floor(w - DesignTokens.windowEdgeMargin))
        let rightVisible =
            previewVisible
            && !rightPanelContainer.isHidden
            && !contentSplitView.isSubviewCollapsed(rightPanelContainer)
            && rightPanelContainer.frame.width > 0
            && workspaceContainer.frame.width > 0
        if rightVisible {
            let cMax = floor(workspaceContainer.frame.maxX)
            let rMin = floor(rightPanelContainer.frame.minX)
            let rMax = floor(rightPanelContainer.frame.maxX - DesignTokens.windowEdgeMargin)
            if cMax > centerMinX + 80 && rMax > rMin + 60 {
                return ColumnBarSplitMetrics(
                    centerMinX: centerMinX,
                    centerMaxX: cMax,
                    rightMinX: rMin,
                    rightMaxX: rMax
                )
            }
        }
        return ColumnBarSplitMetrics(
            centerMinX: centerMinX,
            centerMaxX: defaultMaxX,
            rightMinX: nil,
            rightMaxX: nil
        )
    }

    private func syncBarColumnSplitMetrics() {
        let metrics = currentColumnBarSplitMetrics()
        toolbarView.setColumnSplitMetrics(metrics)
        statusBar.setColumnSplitMetrics(metrics)
    }

    // MARK: - NSSplitViewDelegate（保证最小栏宽 & 记住用户拖拽宽度）

    private func minWidthsForSplitConstraint() -> (center: CGFloat, preview: CGFloat) {
        let winW = window?.contentView?.bounds.width ?? mainSplitView.bounds.width
        let compact = winW > 0 ? (winW < DesignTokens.compactWindowWidthThreshold) : isCompactWindowMode
        return compact
            ? (DesignTokens.centerCompactMinWidth, DesignTokens.previewCompactMinWidth)
            : (DesignTokens.centerMinWidth, DesignTokens.previewMinWidth)
    }

    public func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if splitView === mainSplitView {
            return DesignTokens.sidebarCompactRailWidth
        }
        return minWidthsForSplitConstraint().center
    }

    public func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let mins = minWidthsForSplitConstraint()
        if splitView === mainSplitView {
            let previewReserved = previewVisible ? (mins.preview + contentSplitView.dividerThickness) : 0
            let available = splitView.bounds.width - splitView.dividerThickness - mins.center - previewReserved
            return min(DesignTokens.sidebarMaxWidth, max(DesignTokens.sidebarCompactRailWidth, available))
        }
        return max(mins.center, splitView.bounds.width - splitView.dividerThickness - mins.preview)
    }

    public func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        let bounds = splitView.bounds
        guard bounds.width > 0 && bounds.height > 0 else {
            splitView.adjustSubviews()
            return
        }
        let divT = splitView.dividerThickness
        let mins = minWidthsForSplitConstraint()
        if splitView === mainSplitView {
            if !sidebarVisible || sidebarView.isHidden || (!isApplyingResponsiveLayout && splitView.isSubviewCollapsed(sidebarView)) {
                sidebarView.frame = NSRect(x: 0, y: 0, width: 0, height: bounds.height)
                rightColumnView.frame = bounds
                return
            }
            let totalW = bounds.width
            let previewReserved = previewVisible ? (mins.preview + contentSplitView.dividerThickness) : 0
            let maxSidebarW = min(
                DesignTokens.sidebarMaxWidth,
                max(DesignTokens.sidebarCompactRailWidth, totalW - divT - mins.center - previewReserved)
            )
            let currentSidebarW =
                sidebarView.frame.width > 0
                ? sidebarView.frame.width
                : preferredExpandedSidebarWidth()
            let clampedSidebarW = min(maxSidebarW, max(DesignTokens.sidebarCompactRailWidth, currentSidebarW))
            let rightW = max(0, totalW - divT - clampedSidebarW)
            sidebarView.frame = NSRect(x: 0, y: 0, width: clampedSidebarW, height: bounds.height)
            rightColumnView.frame = NSRect(x: clampedSidebarW + divT, y: 0, width: rightW, height: bounds.height)
            return
        }
        if splitView === contentSplitView {
            if !previewVisible || rightPanelContainer.isHidden
                || (!isApplyingRightPanelLayout && !isApplyingResponsiveLayout && splitView.isSubviewCollapsed(rightPanelContainer))
            {
                workspaceContainer.frame = bounds
                rightPanelContainer.frame = NSRect(x: bounds.width, y: 0, width: 0, height: bounds.height)
                return
            }
            let usableW = max(0, bounds.width - divT)
            let currentRightW =
                rightPanelContainer.frame.width > 0
                ? rightPanelContainer.frame.width
                : CGFloat(max(Double(mins.preview), state.settings.previewWidth))
            let minRightW = min(usableW, mins.preview)
            let maxRightW = min(DesignTokens.previewMaxWidth, max(minRightW, usableW - mins.center))
            let clampedRightW = min(usableW, max(minRightW, min(maxRightW, currentRightW)))
            let centerW = max(0, usableW - clampedRightW)
            workspaceContainer.frame = NSRect(x: 0, y: 0, width: centerW, height: bounds.height)
            rightPanelContainer.frame = NSRect(x: centerW + divT, y: 0, width: clampedRightW, height: bounds.height)
            return
        }
        splitView.adjustSubviews()
    }

    public func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        subview === sidebarView || subview === rightPanelContainer
    }

    public func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool {
        splitView === contentSplitView
    }

    public func splitView(
        _ splitView: NSSplitView,
        effectiveRect proposedEffectiveRect: NSRect,
        forDrawnRect drawnRect: NSRect,
        ofDividerAt dividerIndex: Int
    ) -> NSRect {
        if splitView === mainSplitView && dividerIndex == 0 && (mainSplitView.isSubviewCollapsed(sidebarView) || sidebarView.isHidden) {
            let topInset = effectiveToolbarHeight
            let h = max(0, splitView.bounds.height - topInset - 6)
            return NSRect(x: 0, y: topInset, width: max(proposedEffectiveRect.width, 14), height: h)
        }
        return proposedEffectiveRect
    }

    public func splitViewDidResizeSubviews(_ notification: Notification) {
        let resizedSplit = notification.object as? NSSplitView
        if resizedSplit === mainSplitView {
            if isDraggingSidebarDivider {
                sidebarDividerMovedDuringDrag = true
            }
            if !isApplyingResponsiveLayout && !isApplyingWorkspaceLayout {
                let isCollapsed = mainSplitView.isSubviewCollapsed(sidebarView) || sidebarView.isHidden
                let effectiveVisible = !isCollapsed
                if effectiveVisible != sidebarVisible {
                    sidebarVisible = effectiveVisible
                    toolbarView.setSidebarVisible(sidebarVisible)
                    statusBar.setSidebarVisible(sidebarVisible)
                    if !sidebarVisible {
                        sidebarView.dismissCompactSearchPopoverIfNeeded()
                    }
                    syncWorkspace()
                    window?.invalidateCursorRects(for: mainSplitView)
                }
            }
        }
        if resizedSplit === contentSplitView {
            if isDraggingRightDivider {
                rightDividerMovedDuringDrag = true
            }
            if !isApplyingRightPanelLayout && !isApplyingResponsiveLayout && !isApplyingWorkspaceLayout && !isDraggingRightDivider {
                let isRightCollapsed = contentSplitView.isSubviewCollapsed(rightPanelContainer) || rightPanelContainer.isHidden
                let effectiveRightVisible = !isRightCollapsed
                if effectiveRightVisible != previewVisible {
                    previewVisible = effectiveRightVisible
                    rightPanelContainer.isHidden = !previewVisible
                    rightPanelContainer.setContainerVisible(previewVisible)
                    if !previewVisible {
                        rightPanelAutoOpenedFromFileSelection = false
                        previewPanel.setPanelActive(false)
                    }
                    syncWorkspace()
                    syncToolbarAndStatus()
                    rebuildKeyViewLoop()
                }
            }
        }
        if sidebarVisible && !sidebarView.isHidden && sidebarView.bounds.width > 0 {
            let shouldBeCompactRail = sidebarView.bounds.width < DesignTokens.sidebarCompactRailSwitchThreshold
            sidebarView.setCompactRail(shouldBeCompactRail)
        }
        if resizedSplit === mainSplitView {
            layoutWorkspaceSwitcher()
            toolbarView.setTrafficLightsLeadingInset(effectiveToolbarLeadingInset)
        }
        if resizedSplit === mainSplitView || resizedSplit === contentSplitView {
            syncBarColumnSplitMetrics()
        }

        if isDraggingSidebarDivider || isSnappingSidebarWidth || isDraggingRightDivider {
            return
        }

        scheduleSplitSettingsPersistence(for: resizedSplit)
    }

    public var isRightPanelVisible: Bool {
        previewVisible && !rightPanelContainer.isHidden
    }

    public func stepSidebarSplit(delta: CGFloat) {
        hasCustomSidebarWidthOverride = true
        mainSplitView.stepDivider(at: 0, delta: delta)
    }

    public func setSidebarSplitRatio(_ ratio: CGFloat) {
        hasCustomSidebarWidthOverride = true
        mainSplitView.setDividerRatio(ratio, at: 0)
    }

    public func equalizeMainSplit() {
        hasCustomSidebarWidthOverride = true
        mainSplitView.equalizeDividers()
    }

    public func stepInspectorSplit(delta: CGFloat) {
        guard previewVisible, !rightPanelContainer.isHidden else { return }
        contentSplitView.stepDivider(at: 0, delta: -delta)
    }

    public func setInspectorSplitRatio(_ ratio: CGFloat) {
        guard previewVisible, !rightPanelContainer.isHidden else { return }
        contentSplitView.setDividerRatio(ratio, at: 0)
    }

    public func equalizeContentSplit() {
        guard previewVisible, !rightPanelContainer.isHidden else { return }
        contentSplitView.equalizeDividers()
    }

    private func handleProgrammaticSplitResize(_ splitView: GotooCanvasSplitView) {
        if splitView === mainSplitView {
            let isCollapsed = mainSplitView.isSubviewCollapsed(sidebarView) || sidebarView.isHidden
            let effectiveVisible = !isCollapsed
            if effectiveVisible != sidebarVisible {
                sidebarVisible = effectiveVisible
                toolbarView.setSidebarVisible(sidebarVisible)
                statusBar.setSidebarVisible(sidebarVisible)
                if !sidebarVisible {
                    sidebarView.dismissCompactSearchPopoverIfNeeded()
                }
                syncWorkspace()
                window?.invalidateCursorRects(for: mainSplitView)
            }
            if sidebarVisible && !sidebarView.isHidden && sidebarView.bounds.width > 0 {
                let shouldBeCompactRail = sidebarView.bounds.width < DesignTokens.sidebarCompactRailSwitchThreshold
                sidebarView.setCompactRail(shouldBeCompactRail)
            }
            layoutWorkspaceSwitcher()
            toolbarView.setTrafficLightsLeadingInset(effectiveToolbarLeadingInset)
            layoutRightColumn()
        }
        if splitView === mainSplitView || splitView === contentSplitView {
            syncBarColumnSplitMetrics()
        }
        scheduleSplitSettingsPersistence(for: splitView)
    }

    private func scheduleSplitSettingsPersistence(for resizedSplit: NSSplitView?) {
        let newShowSidebar: Bool? =
            (!isApplyingResponsiveLayout && !isApplyingWorkspaceLayout && resizedSplit === mainSplitView && sidebarVisible != state.settings.showSidebar)
            ? sidebarVisible : nil
        let newSidebarW: Double? =
            (!isApplyingResponsiveLayout && !isApplyingWorkspaceLayout && sidebarVisible && !isCompactWindowMode && !isAutoCompactColumnsMode
                && !sidebarView.isCompactRail
                && sidebarView.bounds.width >= DesignTokens.sidebarMinWidth)
            ? Double(sidebarView.bounds.width) : nil
        let newCompactRail: Bool? =
            (!isApplyingResponsiveLayout && !isApplyingWorkspaceLayout && !isAutoCompactColumnsMode && !isCompactWindowMode && sidebarVisible
                && !sidebarView.isHidden && sidebarView.bounds.width > 0
                && sidebarView.isCompactRail != state.settings.sidebarCompactRail)
            ? sidebarView.isCompactRail : nil
        let newShowPreview: Bool? =
            (!isApplyingRightPanelLayout && !isApplyingResponsiveLayout && !isApplyingWorkspaceLayout && resizedSplit === contentSplitView
                && previewVisible != state.settings.showPreview)
            ? previewVisible : nil
        let canPersistRightWidth =
            !isApplyingRightPanelLayout && !isApplyingResponsiveLayout && !isApplyingWorkspaceLayout && !isAutoCompactColumnsMode
            && !isCompactWindowMode && resizedSplit === contentSplitView && previewVisible && !rightPanelContainer.isHidden
            && !contentSplitView.isSubviewCollapsed(rightPanelContainer) && rightPanelContainer.bounds.width > 0
        let rightW = rightPanelContainer.bounds.width
        let newPreviewW: Double? =
            (canPersistRightWidth && rightW >= DesignTokens.previewCompactIconOnlyThreshold)
            ? Double(rightW) : nil
        let newPreviewCompact: Bool? =
            (canPersistRightWidth && (rightW < DesignTokens.previewCompactIconOnlyThreshold) != state.settings.previewCompactWidth)
            ? (rightW < DesignTokens.previewCompactIconOnlyThreshold) : nil
        guard
            newShowSidebar != nil || newSidebarW != nil || newCompactRail != nil || newShowPreview != nil || newPreviewW != nil
                || newPreviewCompact != nil
        else { return }

        splitSaveDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.state.updateSettings { s in
                if let ss = newShowSidebar { s.showSidebar = ss }
                if let sw = newSidebarW { s.sidebarWidth = sw }
                if let cr = newCompactRail { s.sidebarCompactRail = cr }
                if let sp = newShowPreview { s.showPreview = sp }
                if let pw = newPreviewW { s.previewWidth = pw }
                if let pc = newPreviewCompact { s.previewCompactWidth = pc }
            }
            if !self.isApplyingWorkspaceLayout {
                self.syncWorkspaceSwitcher()
            }
        }
        splitSaveDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func optimalSidebarFullWidth() -> CGFloat {
        let maxAllowed = splitView(mainSplitView, constrainMaxCoordinate: DesignTokens.sidebarMaxWidth, ofSubviewAt: 0)
        return min(maxAllowed, max(DesignTokens.sidebarCompactRailWidth, sidebarView.preferredFullWidth()))
    }

    private func preferredExpandedSidebarWidth() -> CGFloat {
        if hasCustomSidebarWidthOverride {
            let maxAllowed = splitView(mainSplitView, constrainMaxCoordinate: DesignTokens.sidebarMaxWidth, ofSubviewAt: 0)
            return min(maxAllowed, max(DesignTokens.sidebarMinWidth, CGFloat(state.settings.sidebarWidth)))
        }
        return max(DesignTokens.sidebarMinWidth, optimalSidebarFullWidth())
    }

    private func cancelSidebarSnapAnimation() {
        sidebarSnapTimer?.cancel()
        sidebarSnapTimer = nil
        sidebarSnapState = nil
        isSnappingSidebarWidth = false
    }

    private func handleSidebarInteractiveDragDidEnd() {
        hasCustomSidebarWidthOverride = false
        let didMove = sidebarDividerMovedDuringDrag
        isDraggingSidebarDivider = false
        sidebarDividerMovedDuringDrag = false

        let isCollapsed = mainSplitView.isSubviewCollapsed(sidebarView) || sidebarView.isHidden
        if isCollapsed {
            sidebarVisible = false
            sidebarView.isHidden = true
            toolbarView.setSidebarVisible(false)
            statusBar.setSidebarVisible(false)
            sidebarView.dismissCompactSearchPopoverIfNeeded()
            state.updateSettings { $0.showSidebar = false }
            layoutWorkspaceSwitcher()
            toolbarView.setTrafficLightsLeadingInset(effectiveToolbarLeadingInset)
            layoutRightColumn()
            syncSidebarZoomButton()
            syncWorkspace()
            if !isApplyingWorkspaceLayout {
                syncWorkspaceSwitcher()
            }
            syncToolbarAndStatus()
            window?.invalidateCursorRects(for: mainSplitView)
            return
        }

        guard didMove else { return }

        let currentW = sidebarView.bounds.width
        let idealFull = optimalSidebarFullWidth()
        let canExpandToFull = idealFull >= DesignTokens.sidebarCompactRailSwitchThreshold
        let targetW: CGFloat
        if currentW < DesignTokens.sidebarCompactRailSwitchThreshold {
            targetW = DesignTokens.sidebarCompactRailWidth
        } else {
            targetW = canExpandToFull ? idealFull : DesignTokens.sidebarCompactRailWidth
        }
        snapSidebar(to: targetW, animated: true)
    }

    private func handleRightPanelInteractiveDragDidEnd() {
        let didMove = rightDividerMovedDuringDrag
        isDraggingRightDivider = false
        rightDividerMovedDuringDrag = false

        let isCollapsed = contentSplitView.isSubviewCollapsed(rightPanelContainer) || rightPanelContainer.isHidden
        if isCollapsed {
            setRightPanelVisible(false)
            if !isApplyingWorkspaceLayout {
                syncWorkspaceSwitcher()
            }
            return
        }

        guard didMove else { return }

        let currentW = rightPanelContainer.bounds.width
        if currentW < DesignTokens.previewCompactIconOnlyThreshold {
            applyRightPanelWidth(effectivePreviewMinWidth)
            if !isAutoCompactColumnsMode {
                state.updateSettings { $0.previewCompactWidth = true }
            }
        } else if !isAutoCompactColumnsMode && !isCompactWindowMode {
            state.updateSettings { s in
                s.previewCompactWidth = false
                s.previewWidth = Double(currentW)
            }
        }
        syncBarColumnSplitMetrics()
        if !isApplyingWorkspaceLayout {
            syncWorkspaceSwitcher()
        }
        syncToolbarAndStatus()
    }

    public func setSidebarColumnState(_ target: ColumnDisplayState) {
        switch target {
        case .hidden:
            if sidebarVisible {
                toggleSidebar()
            }
        case .compactMin:
            setSidebarExpanded(false)
        case .optimal:
            setSidebarExpanded(true)
        }
    }

    public func setRightPanelColumnState(_ target: ColumnDisplayState) {
        switch target {
        case .hidden:
            setRightPanelVisible(false)
        case .compactMin:
            if !isAutoCompactColumnsMode {
                state.updateSettings { $0.previewCompactWidth = true }
            }
            if !previewVisible {
                setRightPanelVisible(true, forceCompactMin: true)
            } else {
                applyRightPanelWidth(effectivePreviewMinWidth)
                syncBarColumnSplitMetrics()
                syncToolbarAndStatus()
            }
        case .optimal:
            if !isAutoCompactColumnsMode {
                state.updateSettings { $0.previewCompactWidth = false }
            }
            if !previewVisible {
                setRightPanelVisible(true, forceCompactMin: false)
            } else {
                applyRightPanelWidth(preferredOptimalRightPanelWidth())
                syncBarColumnSplitMetrics()
                syncToolbarAndStatus()
            }
        }
    }

    public func toggleRightPanelOptimalWidth() {
        if !previewVisible || isRightPanelCompactMin {
            setRightPanelColumnState(.optimal)
        } else {
            setRightPanelColumnState(.compactMin)
        }
    }

    public func setSidebarExpanded(_ expanded: Bool) {
        hasCustomSidebarWidthOverride = false
        if expanded {
            let targetW = max(DesignTokens.sidebarMinWidth, optimalSidebarFullWidth())
            commitSidebarSnap(targetW: targetW)
        } else {
            commitSidebarSnap(targetW: DesignTokens.sidebarCompactRailWidth)
        }
    }

    private func expandSidebarToOptimalWidth(animated: Bool) {
        cancelSidebarSnapAnimation()
        hasCustomSidebarWidthOverride = false
        let idealFull = optimalSidebarFullWidth()
        let canExpandToFull = idealFull >= DesignTokens.sidebarCompactRailSwitchThreshold
        let targetW = canExpandToFull ? idealFull : DesignTokens.sidebarCompactRailWidth

        if !sidebarVisible || sidebarView.isHidden || mainSplitView.isSubviewCollapsed(sidebarView) {
            sidebarVisible = true
            sidebarView.isHidden = false
            toolbarView.setSidebarVisible(true)
            statusBar.setSidebarVisible(true)
            isApplyingResponsiveLayout = true
            mainSplitView.setPosition(DesignTokens.sidebarCompactRailWidth, ofDividerAt: 0)
            mainSplitView.layoutSubtreeIfNeeded()
            isApplyingResponsiveLayout = false
        }
        snapSidebar(to: targetW, animated: animated)
    }

    private func commitSidebarSnap(targetW: CGFloat) {
        cancelSidebarSnapAnimation()
        hasCustomSidebarWidthOverride = false
        let wasVisible = sidebarVisible && !sidebarView.isHidden
        let targetCompact = targetW < DesignTokens.sidebarCompactRailSwitchThreshold
        isApplyingResponsiveLayout = true
        sidebarView.isHidden = false
        mainSplitView.setPosition(targetW, ofDividerAt: 0)
        mainSplitView.layoutSubtreeIfNeeded()
        sidebarView.setCompactRail(targetCompact)
        sidebarView.layoutSubtreeIfNeeded()
        isApplyingResponsiveLayout = false
        sidebarVisible = true
        toolbarView.setSidebarVisible(true)
        statusBar.setSidebarVisible(true)

        state.updateSettings { s in
            s.showSidebar = true
            if !isAutoCompactColumnsMode {
                s.sidebarCompactRail = targetCompact
            }
            if !isCompactWindowMode && !isAutoCompactColumnsMode && !targetCompact && targetW >= DesignTokens.sidebarMinWidth {
                s.sidebarWidth = Double(targetW)
            }
        }

        layoutWorkspaceSwitcher()
        toolbarView.setTrafficLightsLeadingInset(effectiveToolbarLeadingInset)
        layoutRightColumn()
        syncSidebarZoomButton()
        syncWorkspace()
        if !isApplyingWorkspaceLayout {
            syncWorkspaceSwitcher()
        }
        syncToolbarAndStatus()
        window?.invalidateCursorRects(for: mainSplitView)
        if !wasVisible {
            rebuildKeyViewLoop()
        }
    }

    private func stepSidebarSnapAnimation() {
        guard let snap = sidebarSnapState else {
            cancelSidebarSnapAnimation()
            return
        }
        let elapsed = Date().timeIntervalSince(snap.startDate)
        let progress = min(1.0, elapsed / snap.duration)
        if progress >= 1.0 {
            commitSidebarSnap(targetW: snap.targetW)
            return
        }
        let eased = 1.0 - pow(1.0 - progress, 3.0)
        let w = snap.startW + (snap.targetW - snap.startW) * CGFloat(eased)
        isApplyingResponsiveLayout = true
        mainSplitView.setPosition(w, ofDividerAt: 0)
        mainSplitView.layoutSubtreeIfNeeded()
        isApplyingResponsiveLayout = false
        layoutWorkspaceSwitcher()
        toolbarView.setTrafficLightsLeadingInset(effectiveToolbarLeadingInset)
        layoutRightColumn()
        syncSidebarZoomButton()
    }

    private func snapSidebar(to targetW: CGFloat, animated: Bool) {
        cancelSidebarSnapAnimation()
        let startW = sidebarView.bounds.width
        let dur = animated ? state.settings.motionSpeed.effectiveDuration : 0
        if dur <= 0 || window?.isVisible != true || abs(targetW - startW) <= 1.0 {
            commitSidebarSnap(targetW: targetW)
            return
        }

        let animDuration = min(0.24, max(0.14, dur))
        isSnappingSidebarWidth = true
        sidebarSnapState = (startDate: Date(), duration: animDuration, startW: startW, targetW: targetW)
        let timer = DispatchSource.makeTimerSource(flags: [], queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(16), repeating: .milliseconds(16))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.stepSidebarSnapAnimation()
            }
        }
        sidebarSnapTimer = timer
        timer.resume()
    }

    // MARK: - 事件绑定

    private func wireUpEvents() {
        sidebarZoomButton.onClick = { [weak self] in
            self?.toggleSidebarOptimalWidth()
        }
        workspaceSwitcher.onClick = { [weak self] in
            self?.handleWorkspaceSwitcherClicked()
        }
        workspaceSwitcher.onHoverChanged = { [weak self] hovered in
            guard let self, self.state.settings.hoverBarMenusEnabled else { return }
            let pop = self.ensureWorkspacePopover()
            pop.handleAnchorHoverChanged(isHovered: hovered, from: self.workspaceSwitcher)
        }
        syncHoverBarMenusEnabled()
        toolbarView.onBack = { [weak self] in self?.goBack() }
        toolbarView.onForward = { [weak self] in self?.goForward() }
        toolbarView.onUp = { [weak self] in self?.goUp() }
        toolbarView.onViewModeChanged = { [weak self] mode in self?.setViewMode(mode) }
        toolbarView.onSortChanged = { [weak self] key in self?.sortBy(key) }
        toolbarView.onSortDirectionChanged = { [weak self] asc in self?.setSortAscending(asc) }
        toolbarView.onGroupByChanged = { [weak self] grp in self?.setGroupBy(grp) }
        toolbarView.onFolderPlacementChanged = { [weak self] fp in self?.setFolderPlacement(fp) }
        toolbarView.onToggleRememberFolderSort = { [weak self] in self?.toggleRememberFolderSort() }
        toolbarView.onSaveCurrentSortAsDefault = { [weak self] in self?.saveCurrentSortAsDefault() }
        toolbarView.onResetFolderSortToDefault = { [weak self] in self?.resetFolderSortToDefault() }
        toolbarView.onLayoutSelected = { [weak self] layout in self?.setPaneLayout(layout) }
        toolbarView.onStepSidebarWidth = { [weak self] delta in self?.stepSidebarSplit(delta: delta) }
        toolbarView.onSetSidebarRatio = { [weak self] ratio in self?.setSidebarSplitRatio(ratio) }
        toolbarView.onEqualizeMainSplit = { [weak self] in self?.equalizeMainSplit() }
        toolbarView.onSetSidebarColumnState = { [weak self] state in self?.setSidebarColumnState(state) }
        toolbarView.onStepInspectorWidth = { [weak self] delta in self?.stepInspectorSplit(delta: delta) }
        toolbarView.onSetInspectorRatio = { [weak self] ratio in self?.setInspectorSplitRatio(ratio) }
        toolbarView.onEqualizeContentSplit = { [weak self] in self?.equalizeContentSplit() }
        toolbarView.onSetRightPanelColumnState = { [weak self] state in self?.setRightPanelColumnState(state) }
        toolbarView.onToggleSyncBrowsing = { [weak self] in self?.state.toggleSyncBrowsing() }
        toolbarView.onToggleStash = { [weak self] in self?.toggleStashShelf() }
        toolbarView.onShare = { [weak self] anchor in self?.shareSelected(from: anchor) }
        toolbarView.onTogglePreview = { [weak self] in self?.togglePreview() }
        toolbarView.onToggleRightPlugin = { [weak self] in self?.toggleRightPlugin() }
        toolbarView.onSelectRightPlugin = { [weak self] id in self?.openRightPanelPlugin(id: id) }
        toolbarView.onOpenPluginPreferences = { [weak self] in self?.showPreferences(page: .plugins) }
        toolbarView.onReloadPlugins = { [weak self] in self?.reloadAllPlugins() }
        toolbarView.onOpenTerminal = { [weak self] in self?.invokeTerminalInCurrentFolder(toggleIfAlreadyActive: true) }
        toolbarView.onOpenEmbeddedTerminal = { [weak self] in self?.openEmbeddedTerminal(toggleIfAlreadyActive: false) }
        toolbarView.onOpenExternalTerminal = { [weak self] appPath in self?.openExternalTerminal(appPath: appPath) }
        toolbarView.onSelectTerminalLaunchMode = { [weak self] mode in
            guard let self else { return }
            self.state.updateSettings { $0.terminalLaunchMode = mode }
            self.state.notifyTerminalSettingsChanged()
            self.state.setStatus("默认终端调用方式：\(mode.localizedTitle)", severity: .info)
        }
        toolbarView.onSelectExternalTerminalApp = { [weak self] path in
            guard let self else { return }
            self.state.updateSettings {
                $0.customTerminalApp = path
                $0.terminalLaunchMode = .externalApp
            }
            self.state.notifyTerminalSettingsChanged()
            self.state.setStatus("已将默认终端设为：\(TerminalService.displayNameForApp(at: path))", severity: .success)
        }
        toolbarView.onBrowseCustomTerminalApp = { [weak self] in self?.browseCustomTerminalApp() }
        toolbarView.onOpenTerminalPreferences = { [weak self] in self?.showPreferences(page: .terminal) }
        toolbarView.onSSHQuickConnect = { [weak self] in self?.showSSHQuickConnectDialog() }
        toolbarView.onConnectTailscaleNode = { [weak self] node in
            self?.openEmbeddedSSHSession(
                target: .tailscaleNode(node, username: nil, useTailscaleSSH: node.supportsTailscaleSSH)
            )
        }
        toolbarView.onOpenTailscaleApp = { [weak self] in
            self?.showPreferences(page: .remoteHosts)
        }
        toolbarView.onRefreshTailscale = { [weak self] in
            self?.refreshTailscaleServers()
        }
        toolbarView.onToggleDarkMode = { [weak self] in self?.state.toggleDarkMode() }
        toolbarView.onSelectAppearance = { [weak self] mode in self?.state.applyTheme(appearance: mode) }
        toolbarView.onSelectThemePreset = { [weak self] preset in self?.state.applyTheme(preset: preset) }
        toolbarView.onNewFolder = { [weak self] in self?.newFolder() }
        toolbarView.onMoveToTrash = { [weak self] in _ = self?.moveToTrash() }
        toolbarView.onRename = { [weak self] in self?.renameSelected() }
        toolbarView.onCompress = { [weak self] in
            guard let self else { return }
            self.compressEntries(self.activeSelection)
        }
        toolbarView.onQuickLook = { [weak self] in self?.toggleQuickLookPanel() }
        toolbarView.onGetInfo = { [weak self] in self?.showInfoDialog() }
        toolbarView.onConnectServer = { [weak self] in self?.showConnectServer() }
        toolbarView.onToggleHiddenFiles = { [weak self] in self?.state.toggleShowHiddenFiles() }
        toolbarView.onNewTab = { [weak self] in self?.newTab() }
        toolbarView.onCustomizeToolbar = { [weak self] anchor in
            self?.showToolbarCustomizer(relativeTo: anchor)
        }
        toolbarView.onResetToolbarToDefault = {
            AppState.shared.updateSettings { $0.resetToolbarActionsToDefault() }
        }
        toolbarView.setConfiguredActionIDs(state.settings.toolbarActionIDs)

        tabBarView.onSelectTab = { [weak self] id in
            self?.state.selectTab(id: id)
            self?.restoreActivePaneFirstResponder()
            self?.dismissInactiveSearchFilterBarsIfNeeded()
        }
        tabBarView.onCloseTab = { [weak self] id in
            guard let self else { return }
            self.state.performBatch {
                self.state.closeTab(id: id)
                self.reloadAllVisiblePanes()
            }
            self.restoreActivePaneFirstResponder()
        }
        tabBarView.onDuplicateTab = { [weak self] id in
            guard let self else { return }
            self.state.performBatch {
                self.state.duplicateTab(id: id)
                self.reloadAllVisiblePanes()
            }
            self.restoreActivePaneFirstResponder()
        }
        tabBarView.onPinTab = { [weak self] id in self?.state.togglePinTab(id: id) }
        tabBarView.onRenameTab = { [weak self] id, title in
            self?.state.renameTab(id: id, title: title)
        }
        tabBarView.onRequestRenameTab = { [weak self] id in
            self?.promptRenameTab(id: id)
        }
        tabBarView.onSetTabTint = { [weak self] id, tintColor in
            self?.state.setTabTint(id: id, tintColor: tintColor)
        }
        tabBarView.onCloseOtherTabs = { [weak self] id in
            guard let self else { return }
            self.state.performBatch {
                self.state.closeOtherTabs(keeping: id)
                self.reloadAllVisiblePanes()
            }
            self.restoreActivePaneFirstResponder()
        }
        tabBarView.onCloseTabsToRight = { [weak self] id in
            guard let self else { return }
            self.state.performBatch {
                self.state.closeTabsToRight(of: id)
                self.reloadAllVisiblePanes()
            }
            self.restoreActivePaneFirstResponder()
        }
        tabBarView.onSaveTabGroup = { [weak self] in self?.promptSaveTabGroup() }
        tabBarView.onRestoreTabGroup = { [weak self] id in
            guard let self else { return }
            self.state.restoreTabGroup(id: id)
            self.restoreActivePaneFirstResponder()
        }
        tabBarView.onNewTab = { [weak self] in self?.newTab() }
        tabBarView.onMoveTab = { [weak self] f, t in self?.state.moveTab(from: f, to: t) }
        tabBarView.onDetachTabToNewWindow = { [weak self] tabID in
            guard let self,
                self.state.tabs.count > 1,
                let extracted = self.state.extractTab(id: tabID)
            else { return }
            let parentRoot = self.state.sharedParent ?? self.state
            _ = GotooWindowManager.shared.createWindow(
                withExtractedTab: extracted,
                sourceFrame: self.window?.frame,
                parent: parentRoot
            )
        }
        tabBarView.onCombineTabIntoActivePane = { [weak self] sourceTabID, edge in
            guard let self, let activeID = self.state.activeTabID else { return }
            self.state.combineTab(
                sourceTabID: sourceTabID,
                into: activeID,
                targetPaneID: self.state.activePane?.id,
                edge: edge
            )
            self.restoreActivePaneFirstResponder()
        }
        tabBarView.onBeginTabDrag = { [weak self] tab, index, title, symbol, tabRectInWin, winPt, screenPt in
            guard let self else { return }
            TabDragCoordinator.shared.beginDrag(
                tab: tab,
                originalIndex: index,
                tabTitle: title,
                tabSymbolName: symbol,
                sourceTabBar: self.tabBarView,
                sourceState: self.state,
                tabRectInWindow: tabRectInWin,
                windowPoint: winPt,
                screenPoint: screenPt,
                sourceController: self
            )
        }
        tabBarView.onUpdateTabDrag = { screenPt in
            TabDragCoordinator.shared.updateDrag(atScreenPoint: screenPt)
        }
        tabBarView.onEndTabDrag = { screenPt in
            TabDragCoordinator.shared.endDrag(atScreenPoint: screenPt)
        }
        tabBarView.onDropURLsToTab = { [weak self] tabID, urls, isCopy in
            guard let self,
                let tab = self.state.tabs.first(where: { $0.id == tabID }),
                let pane = tab.activePane
            else { return }
            self.handleDrop(urls: urls, to: pane.currentURL, forceCopy: isCopy, paneID: pane.id)
        }

        sidebarView.onSelectNode = { [weak self] node in self?.handleSidebarNode(node) }
        sidebarView.onOpenAboutThisMac = { [weak self] in self?.showAboutThisMac() }
        sidebarView.onSaveWorkspace = { [weak self] in self?.promptSaveWorkspace() }
        sidebarView.onDeleteWorkspace = { [weak self] id in self?.deleteWorkspace(id: id) }
        sidebarView.onRunSynclet = { [weak self] id in self?.runSynclet(id: id, trigger: .manual) }
        sidebarView.onEditSynclet = { [weak self] id in self?.showFolderSync(presetID: id) }
        sidebarView.onToggleSyncletSchedulePaused = { [weak self] id in self?.toggleSyncletSchedulePaused(id: id) }
        sidebarView.onCancelSynclet = { [weak self] id in self?.cancelSynclet(id: id) }
        sidebarView.onDeleteSynclet = { [weak self] id in self?.deleteSynclet(id: id) }
        sidebarView.onRenameSmartFolder = { [weak self] id in self?.promptRenameSmartFolder(id: id) }
        sidebarView.onEditSmartFolder = { [weak self] id in self?.promptEditSmartFolder(id: id) }
        sidebarView.onDuplicateSmartFolder = { [weak self] sf in self?.duplicateSmartFolder(sf) }
        sidebarView.onDeleteSmartFolder = { [weak self] id in self?.state.deleteSmartFolder(id: id) }
        sidebarView.onRemoveBookmark = { [weak self] id in self?.state.removeBookmark(id: id) }
        sidebarView.onAddBookmarkPath = { [weak self] url in self?.state.addBookmark(url: url) }
        sidebarView.onToggleBookmarkStar = { [weak self] id in self?.state.toggleBookmarkStar(id: id) }
        sidebarView.onCreateProjectHub = { [weak self] in self?.promptCreateProjectHub() }
        sidebarView.onRenameProjectHub = { [weak self] id in self?.promptRenameProjectHub(id: id) }
        sidebarView.onArchiveProjectHub = { [weak self] id in
            self?.state.archiveProjectHub(id: id)
            self?.syncWorkspace()
        }
        sidebarView.onRestoreProjectHub = { [weak self] id in
            self?.state.restoreProjectHub(id: id)
            self?.syncWorkspace()
        }
        sidebarView.onDeleteProjectHub = { [weak self] id in self?.deleteProjectHubAndHandleOpenPanes(id: id) }
        sidebarView.onDropToProjectHub = { [weak self] hubID, urls in self?.pinURLsToProjectHub(urls, hubID: hubID) }
        sidebarView.onAddServer = { [weak self] in self?.showConnectServer() }
        sidebarView.onConnectServer = { [weak self] id in self?.connectSavedServer(id: id) }
        sidebarView.onConnectServerSFTP = { [weak self] id in
            guard let self, var cfg = self.resolveServerConfig(id: id) else { return }
            cfg.kind = .sftp
            if cfg.basePath.isEmpty { cfg.basePath = "/" }
            self.openSFTPFromSSH(config: cfg)
        }
        sidebarView.onConnectServerSSH = { [weak self] id in
            guard let self, let cfg = self.resolveServerConfig(id: id) else { return }
            self.openEmbeddedSSHSession(target: .savedServer(cfg))
        }
        sidebarView.onOpenExternalSSHForServer = { [weak self] id in
            guard let self, let cfg = self.resolveServerConfig(id: id) else { return }
            self.launchExternalSSH(target: .savedServer(cfg))
        }
        sidebarView.onConnectSSHConfigHost = { [weak self] entry in
            self?.openEmbeddedSSHSession(target: .sshConfigHost(entry))
        }
        sidebarView.onOpenSFTPForSSHConfigHost = { [weak self] entry in
            if let cfg = SSHLaunchTarget.sshConfigHost(entry).sftpEquivalentConfig {
                self?.openSFTPFromSSH(config: cfg)
            }
        }
        sidebarView.onConnectTailscaleNode = { [weak self] node, useTS, openSFTP in
            guard let self else { return }
            if openSFTP {
                let target = SSHLaunchTarget.tailscaleNode(node, username: nil, useTailscaleSSH: useTS)
                if let cfg = target.sftpEquivalentConfig {
                    self.openSFTPFromSSH(config: cfg)
                }
            } else {
                self.openEmbeddedSSHSession(target: .tailscaleNode(node, username: nil, useTailscaleSSH: useTS))
            }
        }
        sidebarView.onOpenLocalForTailscaleNode = { [weak self] node in
            guard let self else { return }
            let home = FileManager.default.homeDirectoryForCurrentUser
            self.navigate(to: home)
            self.state.setStatus("「\(node.hostName)」为本机节点，已打开本地主目录", severity: .info)
        }
        sidebarView.onForceSSHTailscaleNode = { [weak self] node, useTS in
            self?.openEmbeddedSSHSession(
                target: .tailscaleNode(node, username: nil, useTailscaleSSH: useTS),
                forceRemoteSSH: true
            )
        }
        sidebarView.onConnectTailscaleSMB = { [weak self] node in
            guard let self else { return }
            let cfg = ServerConnectionConfig(
                name: node.hostName,
                kind: .smb,
                host: node.preferredConnectHost,
                port: 445
            )
            switch NetworkService.openNativeMount(config: cfg) {
            case .success:
                self.state.setStatus("已发起 SMB 挂载：\(node.hostName)", severity: .info)
            case .failure(let err):
                self.state.setStatus(err.message, severity: .error)
            }
        }
        sidebarView.onSaveTailscaleAsServer = { [weak self] node in
            self?.showConnectServer(prefillingTailscaleNode: node)
        }
        sidebarView.onRefreshTailscale = { [weak self] in
            self?.refreshTailscaleServers()
        }
        sidebarView.onOpenTailscaleApp = { [weak self] in
            _ = TailscaleService.openTailscaleApp()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self?.state.refreshTailscaleAndSSHAsync(force: true)
            }
        }
        sidebarView.onOpenTailscaleSettings = { [weak self] in
            self?.showPreferences(page: .remoteHosts)
        }
        sidebarView.onDeleteServer = { [weak self] id in self?.state.deleteServer(id: id) }
        sidebarView.onDropFiles = { [weak self] urls, node, isCopy in
            _ = self?.handleSidebarDrop(urls: urls, node: node, forceCopy: isCopy)
        }
        sidebarView.onAddCloudDrive = { [weak self] in self?.openConnectCloudDrive() }
        sidebarView.onSelectCloudAccount = { [weak self] accountID in self?.selectCloudAccount(id: accountID) }
        sidebarView.onRefreshCloudQuota = { [weak self] accountID in
            guard let self else { return }
            self.state.refreshCloudQuota(for: accountID)
            self.state.setStatus("正在刷新云端配额…", severity: .info)
        }
        sidebarView.onReconnectCloudAccount = { [weak self] accountID in
            guard let self, let account = self.state.cloudAccount(id: accountID) else { return }
            self.openConnectCloudDrive(editing: account)
        }
        sidebarView.onSignOutCloudAccount = { [weak self] accountID in
            self?.confirmAndSignOutCloudAccount(id: accountID)
        }
        sidebarView.onEjectVolume = { [weak self] url in
            self?.ejectVolume(at: url)
        }
        sidebarView.onEjectAllAppDiskImages = { [weak self] in
            self?.ejectAllAppDiskImages()
        }
        sidebarView.onSetLocationColor = { [weak self] key, hex in
            guard let self else { return }
            self.state.setLocationColor(hex, forLocationKey: key)
            self.syncWorkspace()
            self.syncToolbarAndStatus()
        }
        sidebarView.onDropToCloudAccount = { [weak self] accountID, urls in
            self?.handleDropToCloudAccount(accountID: accountID, urls: urls)
        }
        sidebarView.onOpenInNewTab = { [weak self] node in
            self?.openSidebarNodeInNewTab(node)
        }
        sidebarView.onShowVolumeInfo = { [weak self] url in
            let entry = FileService.makeEntry(for: url)
            self?.showInfoDialog(for: entry)
        }
        sidebarView.onEmptyTrash = { [weak self] in
            _ = self?.emptyTrash()
        }
        sidebarView.onNavigateRight = { [weak self] in
            self?.focusActivePaneFromSidebar()
        }
        sidebarView.onSearch = { [weak self] q, scope in self?.performSearch(query: q, scope: scope) }
        sidebarView.onExitSearch = { [weak self] in self?.exitSearch() }
        sidebarView.onSearchFocusChanged = { [weak self] focused in
            self?.handleSearchFocusChanged(focused)
        }
        sidebarView.onSearchScopeChanged = { [weak self] scope in
            self?.handleSearchScopeChangedFromBar(scope)
        }
        sidebarView.onSearchMatchContentChanged = { [weak self] matchContent in
            self?.handleSearchMatchContentChangedFromBar(matchContent)
        }
        sidebarView.onKeyViewLoopNeedsRebuild = { [weak self] in
            self?.rebuildKeyViewLoop()
        }
        sidebarView.isResponderInCompositeSearchRegion = { [weak self] responder in
            self?.isResponderInCompositeSearchRegion(responder) ?? false
        }

        paneProxy.onActivated = { [weak self] pid in
            self?.state.setActivePane(id: pid)
            self?.dismissInactiveSearchFilterBarsIfNeeded()
        }
        paneProxy.onNavigate = { [weak self] pid, url in self?.navigatePane(pid, to: url) }
        paneProxy.onBack = { [weak self] pid in self?.goBack(paneID: pid) }
        paneProxy.onForward = { [weak self] pid in self?.goForward(paneID: pid) }
        paneProxy.onUp = { [weak self] pid in self?.goUp(paneID: pid) }
        paneProxy.onViewModeChanged = { [weak self] pid, mode in self?.setViewMode(mode, paneID: pid) }
        paneProxy.onOpenEntry = { [weak self] pid, entry in self?.openEntry(entry, inPane: pid) }
        paneProxy.onOpenSelectedEntries = { [weak self] pid, entries in self?.openSelectedEntries(inPane: pid, entries: entries) }
        paneProxy.onSelectionChanged = { [weak self] pid, sel in self?.handleSelectionChanged(paneID: pid, entries: sel) }
        paneProxy.onSortChanged = { [weak self] pid, key in self?.sortBy(key, paneID: pid) }
        paneProxy.onInlineRename = { [weak self] pid, entry, newName in self?.commitInlineRename(entry: entry, to: newName, paneID: pid) }
        paneProxy.onInlineRenameInColumn = { [weak self] pid, entry, newName, depth in
            self?.commitInlineRenameInColumn(entry: entry, to: newName, paneID: pid, depth: depth)
        }
        paneProxy.onRenameRequested = { [weak self] _ in self?.renameSelected() }
        paneProxy.onRequestBatchRename = { [weak self] _ in self?.showBatchRename() }
        paneProxy.onCancelOrClearSelection = { [weak self] _ in
            self?.syncCutDimmingAcrossVisiblePanes()
            self?.syncToolbarAndStatus()
        }
        paneProxy.onQuickLook = { [weak self] _ in self?.toggleQuickLookPanel() }
        paneProxy.onDeleteRequested = { [weak self] pid in
            self?.state.setActivePane(id: pid)
            self?.moveToTrash()
        }
        paneProxy.onDropURLs = { [weak self] pid, urls, dest, isCopy in self?.handleDrop(urls: urls, to: dest, forceCopy: isCopy, paneID: pid) }
        paneProxy.onContextMenuRequested = { [weak self] pid, entries in self?.buildContextMenu(for: entries, paneID: pid) ?? NSMenu() }
        paneProxy.onQuickActionsBarRequested = { [weak self] pid, anchorRect in
            self?.showQuickActionsBar(anchorRect: anchorRect, paneID: pid)
        }
        paneProxy.onCopyToOtherPane = { [weak self] pid in self?.transferToOtherPane(from: pid, isMove: false) }
        paneProxy.onMoveToOtherPane = { [weak self] pid in self?.transferToOtherPane(from: pid, isMove: true) }
        workspaceGrid.onCyclePaneFromFooter = { [weak self] in self?.cycleActivePane() }
        paneProxy.onToggleMaximize = { [weak self] pid in
            self?.workspaceGrid.toggleMaximize(paneID: pid)
            self?.syncWorkspace()
        }
        paneProxy.onMovePane = { [weak self] pid, targetPaneID, edge, wrapRoot in
            guard let self, let activeTabID = self.state.activeTabID else { return }
            if self.state.movePane(
                paneID: pid,
                inTab: activeTabID,
                targetPaneID: targetPaneID,
                edge: edge,
                wrapRoot: wrapRoot
            ) {
                self.restoreActivePaneFirstResponder()
            }
        }
        paneProxy.onDetachPaneToTab = { [weak self] pid in
            guard let self else { return }
            self.state.detachPaneToNewTab(id: pid, activate: true)
            self.restoreActivePaneFirstResponder()
        }
        paneProxy.onDetachPaneToNewWindow = { [weak self] pid in
            guard let self, let extracted = self.state.extractPane(id: pid) else { return }
            let parentRoot = self.state.sharedParent ?? self.state
            _ = GotooWindowManager.shared.createWindow(
                withExtractedTab: extracted,
                sourceFrame: self.window?.frame,
                parent: parentRoot
            )
        }
        paneProxy.onClosePane = { [weak self] pid in
            _ = self?.closePane(id: pid)
        }
        paneProxy.onNewPaneTab = { [weak self] pid in
            self?.newPaneTab(inPane: pid)
        }
        paneProxy.onSelectPaneTab = { [weak self] pid, tabID in
            self?.selectPaneTab(id: tabID, inPane: pid)
        }
        paneProxy.onClosePaneTab = { [weak self] pid, tabID in
            self?.closePaneTab(id: tabID, inPane: pid)
        }
        paneProxy.onCloseOtherPaneTabs = { [weak self] pid, tabID in
            self?.closeOtherPaneTabs(keeping: tabID, inPane: pid)
        }
        paneProxy.onClosePaneTabsToRight = { [weak self] pid, tabID in
            self?.closePaneTabsToRight(of: tabID, inPane: pid)
        }
        paneProxy.onDuplicatePaneTab = { [weak self] pid, tabID in
            self?.duplicatePaneTab(id: tabID, inPane: pid)
        }
        paneProxy.onTogglePinPaneTab = { [weak self] pid, tabID in
            self?.togglePinPaneTab(id: tabID, inPane: pid)
        }
        paneProxy.onToggleLockPaneTab = { [weak self] pid, tabID in
            self?.toggleLockPaneTab(id: tabID, inPane: pid)
        }
        paneProxy.onDetachPaneTabToNewWindow = { [weak self] pid, tabID in
            self?.detachPaneTabToNewWindow(id: tabID, inPane: pid)
        }
        paneProxy.onMovePaneTab = { [weak self] pid, from, to in
            self?.movePaneTab(from: from, to: to, inPane: pid)
        }
        paneProxy.onRenamePaneTab = { [weak self] pid, tabID, title in
            self?.renamePaneTab(id: tabID, inPane: pid, title: title)
        }
        paneProxy.onRequestRenamePaneTab = { [weak self] pid, tabID in
            self?.promptRenamePaneTab(id: tabID, inPane: pid)
        }
        paneProxy.onSetPaneTabTint = { [weak self] pid, tabID, tintColor in
            self?.setPaneTabTint(id: tabID, inPane: pid, tintColor: tintColor)
        }
        paneProxy.onBeginPaneTabDrag = { [weak self] pid, tabID, index, tabRectInWindow, winPt, screenPt in
            guard let self,
                let activeTab = self.state.activeTab,
                let pane = activeTab.panes.first(where: { $0.id == pid }),
                let paneTab = pane.paneTabs.first(where: { $0.id == tabID }),
                let paneView = self.workspaceGrid.paneView(for: pid)
            else { return }
            let tabSymbol: String
            if let cloudID = paneTab.activeCloudAccountID {
                tabSymbol = self.state.cloudAccount(id: cloudID)?.provider.symbolName ?? "icloud.fill"
            } else if paneTab.activeServerID != nil {
                tabSymbol = "server.rack"
            } else if paneTab.activeArchiveURL != nil {
                tabSymbol = "doc.zipper"
            } else {
                tabSymbol = "folder.fill"
            }
            TabDragCoordinator.shared.beginPaneTabDrag(
                paneTab: paneTab,
                originalIndex: index,
                inPaneID: pid,
                inTabID: activeTab.id,
                sourceViewMode: pane.viewMode,
                tabTitle: paneTab.displayTitle,
                tabSymbolName: tabSymbol,
                sourceStrip: paneView.paneTabStrip,
                sourceState: self.state,
                tabRectInWindow: tabRectInWindow,
                windowPoint: winPt,
                screenPoint: screenPt,
                sourceController: self
            )
        }
        paneProxy.onUpdatePaneTabDrag = { screenPt in
            TabDragCoordinator.shared.updateDrag(atScreenPoint: screenPt)
        }
        paneProxy.onEndPaneTabDrag = { screenPt in
            TabDragCoordinator.shared.endDrag(atScreenPoint: screenPt)
        }
        paneProxy.onOpenHubItem = { [weak self] pid, item in
            self?.openProjectHubItem(item, inPane: pid)
        }
        paneProxy.onSelectHubItem = { [weak self] pid, item in
            self?.handleSelectProjectHubItem(item, inPane: pid)
        }
        paneProxy.onDropURLsToHub = { [weak self] hubID, urls in
            self?.pinURLsToProjectHub(urls, hubID: hubID)
        }
        paneProxy.onRemoveHubItem = { [weak self] hubID, itemID in
            self?.state.removeItem(itemID: itemID, fromHub: hubID)
            self?.syncWorkspace()
        }
        paneProxy.onToggleHubItemStar = { [weak self] hubID, itemID in
            self?.state.toggleStar(itemID: itemID, inHub: hubID)
            self?.syncWorkspace()
        }
        paneProxy.onLocateHubItem = { [weak self] hubID, itemID in
            self?.locateProjectHubItem(itemID: itemID, inHub: hubID)
        }
        paneProxy.onSetHubItemPinnedSlot = { [weak self] hubID, itemID, slot in
            self?.state.setPinnedSlot(slot, forItemID: itemID, inHub: hubID)
            self?.syncWorkspace()
        }
        paneProxy.onPinHubItemToNextSlot = { [weak self] hubID, itemID in
            self?.state.pinItemToNextAvailableSlot(itemID: itemID, inHub: hubID)
            self?.syncWorkspace()
        }
        paneProxy.onRevealHubActivityItem = { [weak self] pid, item in
            self?.revealProjectHubActivityItem(item, inPane: pid)
        }
        paneProxy.onPasteLinkToHub = { [weak self] hubID in
            self?.pasteClipboardToProjectHub(hubID: hubID)
        }
        paneProxy.onBeginPaneDrag = { [weak self] pid, winPt, screenPt in
            guard let self,
                let activeTab = self.state.activeTab,
                activeTab.visiblePaneCount > 1,
                let pane = activeTab.visiblePanes.first(where: { $0.id == pid }),
                let paneView = self.workspaceGrid.paneView(for: pid)
            else { return }
            let paneTitle = WindowTab(layout: .single, panes: [pane], activePaneID: pane.id).displayTitle
            let paneSymbol: String
            if let cloudID = pane.activeCloudAccountID {
                paneSymbol = self.state.cloudAccount(id: cloudID)?.provider.symbolName ?? "icloud.fill"
            } else if pane.activeServerID != nil {
                paneSymbol = "server.rack"
            } else if pane.isBrowsingArchive {
                paneSymbol = "doc.zipper"
            } else {
                paneSymbol = "folder.fill"
            }
            let paneRectInWindow = paneView.convert(paneView.bounds, to: nil)
            TabDragCoordinator.shared.beginPaneDrag(
                pane: pane,
                inTabID: activeTab.id,
                paneTitle: paneTitle,
                paneSymbolName: paneSymbol,
                sourcePaneView: paneView,
                sourceState: self.state,
                paneRectInWindow: paneRectInWindow,
                windowPoint: winPt,
                screenPoint: screenPt,
                sourceController: self
            )
        }
        paneProxy.onUpdatePaneDrag = { screenPt in
            TabDragCoordinator.shared.updateDrag(atScreenPoint: screenPt)
        }
        paneProxy.onEndPaneDrag = { screenPt in
            TabDragCoordinator.shared.endDrag(atScreenPoint: screenPt)
        }
        paneProxy.onCancelPaneDrag = {
            TabDragCoordinator.shared.cancelDrag()
        }
        paneProxy.onDirectoryChangedExternally = { [weak self] pid in self?.reloadPane(pid) }
        paneProxy.onOrganizeFolder = { [weak self] pid in
            guard let self else { return }
            self.state.setActivePane(id: pid)
            self.promptAIOrganizeActiveFolder()
        }
        paneProxy.onDedupeFolder = { [weak self] _ in self?.showDedupeStudio() }
        paneProxy.onStashEntries = { [weak self] ents in
            self?.recordStashUserInteraction()
            self?.state.addToStash(ents)
        }
        paneProxy.onMaterializeCluster = { [weak self] _, cl, dir in self?.materializeCluster(cl, in: dir) }
        paneProxy.onRequestSpatialRelations = { [weak self] pid, entry, dir in self?.refreshSpatialRelations(paneID: pid, focus: entry, directory: dir) }
        paneProxy.onNavigateToSidebar = { [weak self] _ in self?.focusSidebarFromActivePane() ?? false }
        paneProxy.onRetryLoad = { [weak self] pid in self?.reloadPane(pid) }
        paneProxy.onDownloadsGroupBySelected = { [weak self] pid, groupBy in
            self?.setGroupBy(groupBy, paneID: pid)
        }
        paneProxy.onDownloadsTidyRequested = { [weak self] pid in
            guard let self else { return }
            let paneURL = self.state.activeTab?.panes.first(where: { $0.id == pid })?.currentURL
            let targetDir = (paneURL.map(FileBrowserView.isDownloadsDirectory) == true) ? paneURL : nil
            self.tidyDownloads(in: targetDir)
        }
        paneProxy.onDownloadsTidyBarDismissed = { [weak self] _ in
            guard let self else { return }
            self.isDownloadsTidyBarDismissedForSession = true
            for pane in self.state.activeTab?.visiblePanes ?? [] {
                self.workspaceGrid.paneView(for: pane.id)?.browserView.isDownloadsTidyBarDismissed = true
            }
        }
        paneProxy.onOpenSystemSettings = { [weak self] in
            if let self {
                self.openPrivacyAndSecuritySettings()
            } else {
                FileService.openFullDiskAccessSettings()
            }
        }
        paneProxy.onSearchFilterQueryChanged = { [weak self] pid, query in
            guard let self else { return }
            self.state.setActivePane(id: pid)
            let scope = self.state.activeTab?.panes.first(where: { $0.id == pid })?.searchScope ?? .currentFolder
            self.syncSearchUI(query: query, scope: scope)
            self.performSearch(query: query, scope: scope, paneID: pid)
        }
        paneProxy.onSearchFilterScopeChanged = { [weak self] pid, scope in
            guard let self else { return }
            self.state.setActivePane(id: pid)
            let targetPane = self.state.activeTab?.panes.first(where: { $0.id == pid })
            let normalizedScope = (targetPane?.searchBackend ?? .local).normalizedScope(scope)
            let currentQuery = targetPane?.searchQuery ?? ""
            self.state.updatePane(id: pid) { p in
                p.searchScope = normalizedScope
                p.isSearchFilterBarVisible = true
            }
            self.syncSearchUI(query: currentQuery, scope: normalizedScope)
            if !currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.performSearch(query: currentQuery, scope: normalizedScope, paneID: pid)
            } else {
                self.syncWorkspace()
                self.syncToolbarAndStatus()
                if !self.isSearchInputFocused && !self.isResponderInCompositeSearchRegion(self.window?.firstResponder) {
                    self.focusSearchField()
                }
            }
        }
        paneProxy.onSearchFilterMatchContentChanged = { [weak self] pid, matchContent in
            guard let self else { return }
            self.state.setActivePane(id: pid)
            let pane = self.state.activeTab?.panes.first(where: { $0.id == pid })
            let currentQuery = pane?.searchQuery ?? ""
            let scope = pane?.searchScope ?? .currentFolder
            let hasQuery = !currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let keepVisible =
                matchContent
                || hasQuery
                || (pane?.activeSmartFolderID != nil)
                || self.isSearchInputFocused
                || self.isResponderInCompositeSearchRegion(self.window?.firstResponder)
            self.state.updatePane(id: pid) { p in
                p.searchMatchContent = matchContent
                p.isSearchFilterBarVisible = keepVisible
            }
            if hasQuery {
                self.performSearch(query: currentQuery, scope: scope, matchContent: matchContent, paneID: pid)
            } else {
                self.syncWorkspace()
            }
        }
        paneProxy.onSearchFilterMenuDidClose = { [weak self] _ in
            self?.scheduleCompositeSearchFocusCheck()
        }
        paneProxy.onSaveSmartFolderRequested = { [weak self] pid in
            self?.promptSaveSmartFolder(paneID: pid)
        }
        paneProxy.onEditSearchCriteriaRequested = { [weak self] pid in
            self?.promptEditSearchCriteria(paneID: pid)
        }
        paneProxy.onRetryRemoteLoad = { [weak self] pid in self?.retryRemoteLoad(inPane: pid) }
        paneProxy.onReconnectRemote = { [weak self] pid in self?.reconnectRemote(inPane: pid) }
        paneProxy.onLoadStateAction = { [weak self] pid, action in self?.handlePaneLoadAction(action, inPane: pid) }
        paneProxy.onHomeQuickLookEntry = { [weak self] pid, entry in
            guard let self else { return }
            self.state.setActivePane(id: pid)
            self.previewURLInQuickLook(entry.url)
        }
        paneProxy.onHomeTrashEntry = { [weak self] pid, entry in
            guard let self else { return }
            self.state.setActivePane(id: pid)
            let task = self.moveToTrash(entries: [entry])
            Task { @MainActor [weak self] in
                await task?.value
                self?.refreshHomeStartView(for: pid)
            }
        }
        paneProxy.onHomePerformSearch = { [weak self] pid, query in
            guard let self else { return }
            self.state.setActivePane(id: pid)
            self.syncSearchUI(query: query, scope: .spotlight)
            self.performSearch(query: query, scope: .spotlight, paneID: pid)
        }
        paneProxy.onOpenSmartClean = { [weak self] in
            self?.showSmartClean()
        }
        paneProxy.onAboutMacRefreshRequested = { [weak self] pid in
            self?.refreshAboutThisMacView(for: pid)
        }
        paneProxy.onAboutMacCopiedText = { [weak self] _ in
            self?.state.setStatus(
                GotooL10n.text("aboutMac.status.copied", defaultValue: "Copied hardware summary to clipboard"),
                severity: .success
            )
        }
        paneProxy.onHomeCustomizationChanged = { [weak self] pid, newCustomization in
            guard let self else { return }
            let previousPinnedPath = self.state.settings.homePinnedFolderPath
            self.state.updateSettings { $0.homeCustomization = newCustomization }
            if let tab = self.state.activeTab {
                for pane in tab.visiblePanes where pane.isShowingHome && pane.id != pid {
                    self.workspaceGrid.paneView(for: pane.id)?.browserView.homeStartView.applyCustomization(newCustomization)
                }
            }
            if previousPinnedPath != newCustomization.pinnedFolderPath {
                if let tab = self.state.activeTab {
                    for pane in tab.visiblePanes where pane.isShowingHome {
                        self.refreshHomeStartView(for: pane.id)
                    }
                }
            }
        }
        paneProxy.onEmptyStateAction = { [weak self] pid, action in self?.handlePaneEmptyAction(action, inPane: pid) }
        paneProxy.onKeyViewLoopNeedsRebuild = { [weak self] in self?.rebuildKeyViewLoop() }
        workspaceGrid.paneActionProxy = paneProxy

        previewPanel.onCalculateHash = { [weak self] entry in self?.showHashWindow(for: entry) }
        previewPanel.onSetTag = { [weak self] entries, tag in self?.applyTag(tag, to: entries) }
        previewPanel.onCommitTags = { [weak self] entries, previousCommon, newTags in
            self?.commitTokenFieldTags(previousCommon: previousCommon, newTags: newTags, to: entries)
        }
        previewPanel.onBatchRename = { [weak self] entries in self?.showBatchRename(entries: entries) }
        previewPanel.onCompress = { [weak self] entries in self?.compressEntries(entries) }
        previewPanel.onFindSimilar = { [weak self] _ in self?.findSimilarForSelection() }
        previewPanel.onDownloadForPreview = { [weak self] entry in self?.downloadForPreview(entry: entry) }
        previewPanel.onOpenMarkdownEditor = { [weak self] url in self?.showMarkdownEditor(for: url) }
        previewPanel.onDisableLiveQuickLookViewChanged = { [weak self] disabled in
            self?.workspaceGrid.disableLiveQuickLookView = disabled
        }
        workspaceGrid.disableLiveQuickLookView = previewPanel.disableLiveQuickLookView
        previewPanel.onShare = { [weak self] entries, anchor in self?.shareEntries(entries, from: anchor) }
        previewPanel.onQuickActions = { [weak self] entries, anchor in self?.presentQuickActionsMenu(for: entries, from: anchor) }
        previewPanel.onNavigateToURL = { [weak self] url in self?.navigate(to: url) }

        rightPanelContainer.pluginHostContext = self
        rightPanelContainer.onModeChanged = { [weak self] mode in
            self?.handleRightPanelModeChanged(mode)
        }
        rightPanelContainer.onActivePluginChanged = { [weak self] pluginID in
            guard let self else { return }
            self.rightPanelAutoOpenedFromFileSelection = false
            if self.state.settings.pluginSystem.activeRightPanelPluginID != pluginID {
                self.state.updateSettings { $0.pluginSystem.activeRightPanelPluginID = pluginID }
            }
            self.syncToolbarAndStatus()
        }
        rightPanelContainer.onPluginDirtyStateChanged = { [weak self] pluginID, dirtyState in
            guard let self else { return }
            if dirtyState.isDirty,
                self.rightPanelMode == .plugin,
                self.rightPanelContainer.activePluginID == pluginID
            {
                self.rightPanelAutoOpenedFromFileSelection = false
            }
        }
        terminalPanel.onOpenInExternalTerminal = { [weak self] dir in
            self?.openExternalTerminal(in: dir)
        }
        terminalPanel.onOpenExternalSSH = { [weak self] spec in
            self?.launchExternalSSH(spec: spec)
        }
        terminalPanel.onOpenSFTPForSSH = { [weak self] cfg in
            self?.openSFTPFromSSH(config: cfg)
        }
        terminalPanel.onRequestQuickConnectSSH = { [weak self] in
            self?.showSSHQuickConnectDialog()
        }
        terminalPanel.onRefreshTailscale = { [weak self] in
            self?.refreshTailscaleServers()
        }
        terminalPanel.onFontSizeChanged = { [weak self] size in
            self?.state.updateSettings { $0.embeddedTerminalFontSize = Double(size) }
        }
        terminalPanel.onCloseTabRequested = { [weak self] in
            self?.closeCurrentEmbeddedTerminalTab()
        }
        terminalPanel.canvasView.onPerformKeyEquivalent = { [weak self] event in
            self?.handleTerminalPerformKeyEquivalent(event) ?? false
        }
        terminalPanel.onSSHSessionsChanged = { [weak self] in
            guard let self else { return }
            self.state.activeSSHSessionCount = self.terminalPanel.activeSSHSessionCount
            self.state.activeSSHServerIDs = self.terminalPanel.activeSSHServerIDs
            self.state.rebuildSidebarNodes()
            self.syncToolbarAndStatus()
        }
        terminalPanel.onSSHSessionUnexpectedExit = { [weak self] displayTitle, code, isTailscaleSSH in
            guard let self else { return }
            let isViewingTerminal = self.previewVisible && self.rightPanelMode == .terminal && (NSApp?.isActive == true)
            let summary = code < 0 ? "SSH 连接启动失败：\(displayTitle)" : "SSH 会话已断开：\(displayTitle)（退出码 \(code)）"
            if !isViewingTerminal {
                self.state.recordSSHAlert(summary: summary)
            }
            self.state.setStatus(summary, severity: .error, category: .remoteServer)
            self.syncToolbarAndStatus()
            NotificationService.shared.notifyRemoteEvent(
                eventTitle: code < 0 ? "SSH 连接失败" : "SSH 会话已断开",
                body: "\(displayTitle)（退出码 \(code)）",
                subtitle: isTailscaleSSH ? "Tailscale SSH" : "SSH 远程终端",
                isError: true,
                activationAction: .openTerminal
            )
        }

        stashShelf.onCopyHere = { [weak self] in self?.transferStashHere(isMove: false) }
        stashShelf.onMoveHere = { [weak self] in self?.transferStashHere(isMove: true) }
        stashShelf.onCompress = { [weak self] in
            guard let self else { return }
            let items = self.state.stashEntries
            self.compressEntries(items)
        }
        stashShelf.onBatchRename = { [weak self] in
            guard let self else { return }
            self.showBatchRename(entries: self.state.stashEntries)
        }
        stashShelf.onCalculateHash = { [weak self] in
            guard let self else { return }
            if let first = self.state.stashEntries.first(where: { !$0.isDirectory && !$0.isRemote }) {
                self.showHashWindow(for: first)
            } else {
                self.state.setStatus("暂存架中没有可计算哈希值的本地文件", severity: .info)
            }
        }
        stashShelf.onShare = { [weak self] anchorView in
            guard let self else { return }
            let urls = self.state.stashEntries.filter { !$0.isRemote && $0.url.isFileURL }.map(\.url)
            guard !urls.isEmpty else {
                self.state.setStatus("暂存架中没有可分享的本地文件", severity: .info)
                return
            }
            let preferredEdge: NSRectEdge
            if let win = anchorView.window {
                let winRect = anchorView.convert(anchorView.bounds, to: nil)
                let screenRect = win.convertToScreen(winRect)
                let visible = (win.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
                preferredEdge = screenRect.midY < visible.midY ? .maxY : .minY
            } else {
                preferredEdge = .maxY
            }
            let picker = NSSharingServicePicker(items: urls)
            picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: preferredEdge)
        }
        stashShelf.onPasteClipboard = { [weak self] in
            self?.pasteClipboardIntoStash()
        }
        stashShelf.onClear = { [weak self] in self?.state.clearStash() }
        stashShelf.onRemoveItem = { [weak self] id in self?.state.removeFromStash(id: id) }
        stashShelf.onDropURLs = { [weak self] urls in
            let entries = urls.map { FileService.makeEntry(for: $0) }
            self?.state.addToStash(entries)
        }
        stashShelf.setAutoStashEnabled(state.settings.autoStashNewItems)
        stashShelf.onToggleAutoStash = { [weak self] enabled in
            self?.setAutoStashNewItems(enabled)
        }
        stashShelf.onAutoHideTriggered = { [weak self] in
            guard let self, self.stashOpenedByAutoDetect else { return }
            self.stashOpenedByAutoDetect = false
            self.setStashVisible(false)
        }
        stashShelf.onUserInteraction = { [weak self] in
            self?.stashOpenedByAutoDetect = false
            self?.state.touchStashInteraction()
        }
        stashShelf.onOpenStackPopover = { [weak self] anchor in
            self?.presentStashItemsPopover(anchoredTo: anchor)
        }
        stashShelf.onSmartClassify = { [weak self] anchor in
            self?.presentSmartClassifyStash(anchoredTo: anchor)
        }
        stashShelf.onOpenPreferencesForStash = { [weak self] in
            self?.showPreferences(page: .general, scrollToSection: "暂存架自动化")
        }
        stashShelf.onBuildFilesHoverController = { [weak self] in
            self?.buildStashFilesHoverController()
        }
        stashShelf.onRequestSmartClassifyHover = { [weak self] anchor, pinned, onReady in
            self?.loadSmartClassifyHoverController(anchoredTo: anchor, pinned: pinned, onReady: onReady)
        }

        statusBar.onNavigate = { [weak self] url in
            self?.navigate(to: url)
        }
        statusBar.onCommandRoute = { [weak self] route in
            self?.handlePathBarCommandRoute(route)
        }
        statusBar.onOpenGitTerminal = { [weak self] repoRoot in
            self?.invokeTerminalInCurrentFolder(targetDirectory: repoRoot, toggleIfAlreadyActive: false)
        }
        statusBar.onCopyGitBranch = { [weak self] branch in
            self?.state.setStatus(
                String(
                    format: GotooL10n.text(
                        "git.popover.copiedBranchStatus",
                        defaultValue: "Copied branch name: %@"
                    ),
                    branch
                ),
                severity: .success
            )
        }
        statusBar.onPathEditingEnded = { [weak self] in
            guard let self else { return }
            self.workspaceGrid.activePaneView(for: self.state.activeTab)?.browserView.focusContentView()
        }
        statusBar.onOpenFolderNote = { [weak self] anchor in
            self?.showFolderNotePopoverForActivePane(anchorView: anchor)
        }
        statusBar.onOpenTasks = { [weak self] in self?.showTaskList() }
        statusBar.onOpenTaskError = { [weak self] taskID in self?.showTaskList(selecting: taskID) }
        statusBar.onTasksInspected = { [weak self] in self?.state.markRemoteTransfersSeen() }
        statusBar.onSearch = { [weak self] q, scope in self?.performSearch(query: q, scope: scope) }
        statusBar.onExitSearch = { [weak self] in self?.exitSearch() }
        statusBar.onSearchFocusChanged = { [weak self] focused in
            self?.handleSearchFocusChanged(focused)
        }
        statusBar.onSearchScopeChanged = { [weak self] scope in
            self?.handleSearchScopeChangedFromBar(scope)
        }
        statusBar.onSearchMatchContentChanged = { [weak self] matchContent in
            self?.handleSearchMatchContentChangedFromBar(matchContent)
        }

        palette.onCommand = { [weak self] cmd in self?.executePaletteCommand(cmd) }
        palette.onStashFile = { [weak self] url in
            guard let self, url.isFileURL else { return }
            self.state.addToStash([FileService.makeEntry(for: url)])
        }
        palette.onQuickLookFile = { [weak self] url in
            self?.previewURLInQuickLook(url)
        }
        palette.onConnectCloudDrive = { [weak self] in self?.openConnectCloudDrive() }
        palette.onSelectCloudAccount = { [weak self] accountID in self?.selectCloudAccount(id: accountID) }
        palette.onEjectActiveVolume = { [weak self] in self?.ejectActiveVolume() }
        palette.onFallbackFocusRestore = { [weak self] _ in
            self?.focusActiveFileBrowserPane() ?? false
        }
        palette.onAsyncSemanticSearch = { [weak self] query in
            guard let self else { return [] }
            return await self.state.aiCoordinator.searchSemantic(query: query, scopeDirectory: nil, limit: 8)
        }
        palette.onProbeAIStatus = { [weak self] dir in
            guard let self else {
                return AIWorkspaceCoordinator.quickOrganizeReadiness(for: dir, settings: AppState.shared.settings.ai, cloudAPIKey: nil)
            }
            let cloudKey = KeychainHelper.loadPassword(account: "gotoo-ai-cloud-key")
            return await self.state.aiCoordinator.probeOrganizeReadiness(
                for: dir,
                settings: self.state.settings.ai,
                cloudAPIKey: cloudKey
            )
        }

        goToFolderPanel.onNavigate = { [weak self] url in
            self?.navigate(to: url)
        }
        goToFolderPanel.onOpenInNewTab = { [weak self] url in
            self?.openFolderInNewTab(url)
        }
        goToFolderPanel.onConnectServer = { [weak self] serverID in
            self?.connectSavedServer(id: serverID)
        }
        goToFolderPanel.onFallbackFocusRestore = { [weak self] _ in
            self?.focusActiveFileBrowserPane() ?? false
        }

        indexActivityObserverID = state.aiCoordinator.addIndexActivityObserver { [weak self] active in
            self?.toolbarView.setAIActivity(active)
        }
        state.aiCoordinator.onInboxUpdated = { [weak self] count in
            self?.state.cachedPendingInboxCount = count
            self?.autoInboxWindow?.reloadData()
        }
        state.aiCoordinator.onAutoExecutionCompleted = { [weak self] summary in
            guard let self else { return }
            if summary.succeededCount > 0 {
                self.state.recordAIAutoExecution(succeededCount: summary.succeededCount)
            }
            let message = Self.formatAutoExecutionStatusMessage(summary)
            let severity: StatusSeverity = summary.errors.isEmpty ? (summary.succeededCount > 0 ? .success : .info) : .error
            self.state.setStatus(message, severity: severity, category: .aiAutomation)
            self.timelineWindow?.reload()
            NotificationService.shared.notifyAIAutomationEvent(
                title: "AI 自动收件箱已执行",
                body: message,
                subtitle: "AI 自动收件箱",
                isError: false,
                requiresUserAction: false,
                activationAction: .openAITimeline
            )
        }
        state.aiCoordinator.onAutoInboxExecutionFailed = { [weak self] ruleName, report in
            guard let self else { return }
            let failedCount = max(report.failedOperations.count, report.errors.count)
            self.state.recordAIInboxFailure(count: failedCount)
            let firstDetail = report.failedOperations.first.map { "\($0.fileName) — \($0.reason)" } ?? report.errors.first ?? "执行失败"
            let message = "收件箱规则「\(ruleName)」失败 \(failedCount) 项：\(firstDetail)"
            self.state.setStatus(message, severity: .error, category: .aiAutomation)
            NotificationService.shared.notifyAIAutomationEvent(
                title: "自动收件箱规则执行失败",
                body: "「\(ruleName)」失败 \(failedCount) 项：\(firstDetail)",
                subtitle: "AI 自动收件箱",
                isError: true,
                activationAction: .openAIInbox
            )
        }
        state.aiCoordinator.onStorageHealthChanged = { [weak self] health in
            self?.syncAIStorageHealthUI(health)
        }

        contextMenuHelper.onAction = { [weak self] action in
            self?.handleContextAction(action)
        }

        state.clipboardService.onChange = { [weak self] in
            self?.syncCutDimmingAcrossVisiblePanes()
        }
        statusBar.onOpenAIInbox = { [weak self] in self?.toggleBottomAIPanel(.inbox) }
        statusBar.onOpenAIDedupe = { [weak self] in self?.toggleBottomAIPanel(.dedupe) }
        statusBar.onOpenAITimeline = { [weak self] in self?.toggleBottomAIPanel(.timeline) }
        statusBar.onOpenSmartClean = { [weak self] in self?.showSmartClean() }
        bottomAIPanel.onModeSelected = { [weak self] nextMode in
            self?.openBottomAIPanel(nextMode)
        }
        bottomAIPanel.onCollapseRequested = { [weak self] in
            self?.hideBottomAIPanel()
        }
        bottomAIPanel.onToggleExpandRequested = { [weak self] in
            self?.toggleBottomAIPanelExpanded()
        }
        bottomAIPanel.onHeightChanged = { [weak self] proposedHeight, ended in
            self?.handleBottomAIPanelResize(proposedHeight: proposedHeight, ended: ended)
        }
        bottomAIPanel.onResetHeightRequested = { [weak self] in
            guard let self else { return }
            self.isBottomAIPanelExpanded = false
            self.lastNonExpandedBottomAIHeight = BottomAIPanelView.defaultHeight
            self.bottomAIPanel.setExpandedState(false)
            self.state.updateSettings { $0.bottomAIPanelHeight = Double(BottomAIPanelView.defaultHeight) }
            let startH = self.bottomAIPanel.bounds.height
            self.animateBottomAIPanel(
                from: startH,
                to: BottomAIPanelView.defaultHeight,
                startAlpha: 1.0,
                targetAlpha: 1.0,
                hidingOnComplete: false,
                animated: true
            )
        }

        TaskQueue.shared.onDestinationUpdated = { [weak self] dest in
            self?.reloadVisiblePanesMatching(url: dest)
        }
        TaskQueue.shared.onTransferCompleted = { [weak self] kind, pairs in
            guard let self else { return }
            switch kind {
            case .move:
                self.state.undoService.record(.moves(pairs, label: "移动 \(pairs.count) 项"))
            case .copy:
                self.state.undoService.record(.createdCopies(pairs.map(\.to), label: "复制 \(pairs.count) 项"))
            case .compress:
                let created = pairs.map(\.to)
                let name = created.first?.lastPathComponent ?? "归档"
                self.state.undoService.record(.createdCopies(created, label: "压缩 \(name)"))
            case .extract:
                let created = pairs.map(\.to)
                let name = created.first?.lastPathComponent ?? "归档"
                self.state.undoService.record(.createdCopies(created, label: "解压 \(name)"))
            default:
                break
            }
        }
        TaskQueue.shared.onRemoteTransferFinished = { [weak self] _, succeeded in
            guard let self, succeeded else { return }
            self.state.recordRemoteTransferCompleted()
        }
        TaskQueue.shared.onTaskFailed = { [weak self] _, message in
            self?.state.setStatus(message, severity: .error)
            self?.syncStatusBarOnly()
        }
    }

    private func setupObservers() {
        observerIDs.append(
            state.observe(.theme) { [weak self] in
                self?.applyThemeToAll(includeRegisteredWindows: false)
            })
        observerIDs.append(
            state.observe(.terminalSettings) { [weak self] in
                guard let self else { return }
                self.terminalPanel.applyFont(
                    familyName: self.state.settings.terminalFontFamily,
                    size: CGFloat(self.state.settings.embeddedTerminalFontSize)
                )
                self.terminalPanel.syncCursorBlinkState()
                self.syncToolbarAndStatus()
            })
        observerIDs.append(
            state.observe(.shortcuts) { [weak self] in
                guard let self else { return }
                self.toolbarView.refreshShortcutTooltips()
                self.bottomAIPanel.refreshShortcutTooltips()
                self.statusBar.refreshShortcutTooltips()
                self.previewPanel.refreshShortcutTooltips()
                self.terminalPanel.refreshShortcutTooltips()
                self.stashShelf.refreshShortcutTooltips()
                self.sidebarView.refreshShortcutTooltips()
                self.workspaceGrid.refreshShortcutTooltips()
                self.syncSidebarZoomButton()
                self.syncWorkspace()
            })
        observerIDs.append(
            state.observe(.automationSettings) { [weak self] in
                guard let self else { return }
                self.stashShelf.setAutoStashEnabled(self.state.settings.autoStashNewItems)
                self.syncAutoStashService()
            })
        observerIDs.append(
            state.observe(.interactionSettings) { [weak self] in
                self?.syncHoverBarMenusEnabled()
            })
        observerIDs.append(
            state.observe(.pluginSettings) { [weak self] in
                self?.syncPluginRuntimeState()
            })
        pluginManagerObserverID = PluginManager.shared.observe { [weak self] in
            self?.syncPluginRuntimeState()
        }
        observerIDs.append(
            state.observe(.sidebar, fireImmediately: true) { [weak self] in
                guard let self else { return }
                self.sidebarView.setNodes(self.state.sidebarNodes)
                self.syncSidebarWidthToOptimalIfAuto()
            })
        observerIDs.append(
            state.observe([.tabs, .activeTab, .layout]) { [weak self] topics in
                guard let self else { return }
                if topics.contains(.layout) {
                    if self.state.activeTab?.syncBrowsing != true {
                        self.cancelAllSyncBrowseTasks()
                    }
                    self.reloadAllVisiblePanes()
                } else if let visible = self.state.activeTab?.visiblePanes {
                    for pane in visible where pane.loadState == .idle && pane.entries.isEmpty {
                        self.reloadPane(pane.id)
                    }
                }
                self.syncTabBar()
                self.syncWorkspace()
                self.syncToolbarAndStatus()
            })
        observerIDs.append(
            state.observe(.workspace) { [weak self] in
                self?.syncWorkspaceSwitcher()
            })
        observerIDs.append(
            state.observe(.status) { [weak self] in
                self?.syncStatusBarOnly()
            })
        observerIDs.append(
            state.observe(.stash) { [weak self] in
                guard let self else { return }
                self.stashShelf.setItems(self.state.stashItems)
                if self.state.stashItems.isEmpty && self.stashOpenedByAutoDetect {
                    self.stashOpenedByAutoDetect = false
                    self.stashShelf.cancelAutoHideCountdown()
                    if self.stashVisible {
                        self.setStashVisible(false)
                    }
                } else if !self.state.stashItems.isEmpty && !self.stashVisible {
                    self.setStashVisible(true)
                }
                self.syncToolbarAndStatus()
            })

        taskListenerID = TaskQueue.shared.addChangeListener { [weak self] in
            self?.syncStatusBarOnly()
        }

        filePromiseObserver = NotificationCenter.default.addObserver(
            forName: FileDragDrop.filePromiseDidCompleteNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let dest = note.userInfo?["destination"] as? URL
            let errorMessage = note.userInfo?["error"] as? String
            let wasCancelled = (note.userInfo?["cancelled"] as? Bool) == true
            MainActor.assumeIsolated {
                guard let self else { return }
                if wasCancelled {
                    self.state.setStatus(
                        GotooL10n.text("archive.add.status.cancelled", defaultValue: "Cancelled adding files to archive"),
                        severity: .info
                    )
                } else if let errorMessage, !errorMessage.isEmpty {
                    self.state.setStatus("拖出传输失败：\(errorMessage)", severity: .error)
                } else if let dest {
                    if let parsedArchive = ArchiveLocationURL.parse(dest) {
                        self.reloadVisibleArchivePanes(for: parsedArchive.archiveURL)
                        self.reloadVisiblePanesMatching(url: parsedArchive.archiveURL.deletingLastPathComponent())
                        self.state.setStatus("已添加到 \(parsedArchive.archiveURL.lastPathComponent)", severity: .success)
                    } else {
                        self.reloadVisiblePanesMatching(url: dest)
                        self.state.setStatus("已拖出保存到 \(dest.lastPathComponent)", severity: .success)
                    }
                }
            }
        }

        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let closedObjectID = note.object.map { ObjectIdentifier($0 as AnyObject) }
            MainActor.assumeIsolated {
                guard let self, let closedObjectID else { return }
                if self.batchRenameWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.batchRenameWindow = nil
                } else if self.hashWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.hashWindow = nil
                } else if self.matchSelectWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.matchSelectWindow = nil
                } else if self.syncSelectWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.syncSelectWindow = nil
                } else if self.compressWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.compressWindow = nil
                } else if self.serverWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.serverWindow = nil
                } else if self.cloudDriveController?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.cloudDriveController = nil
                } else if let closedKey = self.fileInfoWindows.first(where: { $0.value.window.map(ObjectIdentifier.init) == closedObjectID })?.key {
                    self.fileInfoWindows.removeValue(forKey: closedKey)
                    self.fileInfoWindowOrder.removeAll { $0 == closedKey }
                } else if self.inspectorWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.inspectorWindow = nil
                    self.lastInspectorSelectionKey = nil
                } else if self.convertImageWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.convertImageWindow = nil
                } else if self.ghostDiffWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.ghostDiffWindow = nil
                    self.presentNextQueuedGhostDiff()
                } else if self.executionErrorSheet?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.executionErrorSheet = nil
                } else if self.timelineWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.timelineWindow = nil
                } else if self.dedupeWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.dedupeWindow = nil
                } else if self.autoInboxWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.autoInboxWindow = nil
                } else if self.folderSyncWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.folderSyncWindow = nil
                } else if self.archiveInspectorWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.archiveInspectorWindow = nil
                } else if self.markdownEditorWindow?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.markdownEditorWindow = nil
                } else if self.markdownPeekPanel?.window.map(ObjectIdentifier.init) == closedObjectID {
                    self.markdownPeekPanel = nil
                }
            }
        }

        appDidBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadVisiblePanesWithPermissionErrors()
            }
        }
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.layoutWindowSubtree()
            }
        }
    }

    public func reloadVisiblePanesWithPermissionErrors() {
        guard let tab = state.activeTab else { return }
        for pane in tab.visiblePanes {
            if pane.localLoadError?.isPermissionDenied == true {
                reloadPane(pane.id)
            } else if pane.viewMode == .columns {
                workspaceGrid.paneView(for: pane.id)?.browserView.columnsView.reloadSubcolumnsWithPermissionErrors()
            }
        }
    }

    public func bootstrap() {
        state.undoService.journal = state.aiCoordinator.journal
        if PluginManager.shared.reloadGeneration == 0 {
            Task { @MainActor in
                await PluginManager.shared.ensureLoadedAsync()
            }
        }
        if state.tabs.isEmpty {
            if let activeWS = state.activeWorkspace {
                state.activateWorkspace(id: activeWS.id)
                if let wl = activeWS.windowLayout {
                    applyWorkspaceWindowLayout(wl)
                }
            } else {
                let startURL =
                    state.settings.openHomeOnNewWindow
                    ? HomeLocationURL.startURL
                    : state.settings.panePath(at: 0, fallback: FileManager.default.homeDirectoryForCurrentUser)
                state.addTab(url: startURL)
            }
        }
        layoutWindowSubtree()
        mainSplitView.layoutSubtreeIfNeeded()
        contentSplitView.layoutSubtreeIfNeeded()
        sessionBaselineTabs = state.currentWorkspaceTabsSnapshot()
        sessionBaselineLayout = captureCurrentWindowLayout()
        terminalPanel.applyFont(
            familyName: state.settings.terminalFontFamily,
            size: CGFloat(state.settings.embeddedTerminalFontSize)
        )
        applyThemeToAll()
        hasBootstrapped = true
        syncPluginRuntimeState()
        reloadAllVisiblePanes()
        syncTabBar()
        syncWorkspace()
        syncToolbarAndStatus()
        syncWorkspaceSwitcher()
        refreshSidebarMacSummary()
        if let activeURL = state.activePane?.currentURL {
            sidebarView.highlightMatching(path: activeURL.isFileURL ? activeURL.path : activeURL.absoluteString)
            if activeURL.isFileURL {
                state.aiCoordinator.scheduleBackgroundIndex(for: activeURL, settings: state.settings.ai)
            }
        }
        state.aiCoordinator.refreshAutoInboxWatchers(settings: state.settings.ai)
        stashShelf.setAutoStashEnabled(state.settings.autoStashNewItems)
        stashShelf.setItems(state.stashItems)
        syncAutoStashService()
        startStashExpiryLoopIfNeeded()
        SystemIntegrationService.shared.startWatchingPendingMCPPlans()
        SystemIntegrationService.shared.indexWorkspacesInSpotlight(state.settings.workspaces)
        publishExternalContext()
        if let window,
            window.firstResponder == nil
                || window.firstResponder === window
                || window.firstResponder === sidebarZoomButton
        {
            sidebarZoomButton.clearKeyboardFocusRing()
            workspaceGrid.activePaneView(for: state.activeTab)?.browserView.focusContentView()
        }
    }

    private func publishExternalContext() {
        let openDirs = state.tabs.flatMap { $0.visiblePanes.map(\.currentURL) }
        SystemIntegrationService.shared.publishWorkspaceContext(
            activeDirectory: state.activePane?.currentURL,
            selection: activeSelection,
            stash: state.stashEntries,
            openDirectories: openDirs
        )
    }

    // MARK: - 主题与 UI 同步

    public func applyThemeToAll(includeRegisteredWindows: Bool = true) {
        let theme = state.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        toolbarView.applyTheme()
        sidebarZoomButton.needsDisplay = true
        workspaceSwitcher.applyTheme()
        workspacePopover?.applyTheme()
        viewOptionsPanelController?.applyTheme()
        tabBarView.applyTheme()
        sidebarView.applyTheme()
        rightPanelContainer.applyTheme()
        stashShelf.applyTheme()
        bottomAIPanel.applyTheme()
        statusBar.applyTheme()
        GotooTooltipController.shared.refreshThemeIfVisible()
        let isMulti = state.activeTab?.isMultiPane == true
        workspaceGrid.applyTheme(isMultiPane: isMulti)
        palette.applyTheme()
        goToFolderPanel.applyTheme()
        quickActionsBarPanel.applyTheme()
        inWindowPeekController.applyTheme()
        mainSplitView.needsDisplay = true
        contentSplitView.needsDisplay = true
        executionErrorSheet?.applyTheme()
        terminalPanel.applyFont(
            familyName: state.settings.terminalFontFamily,
            size: CGFloat(state.settings.embeddedTerminalFontSize)
        )
        if let contentView = window?.contentView {
            DesignTokens.refreshFonts(in: contentView)
        }
        if let paletteContent = palette.contentView {
            DesignTokens.refreshFonts(in: paletteContent)
        }
        palette.applyTextScale()
        if let goToFolderContent = goToFolderPanel.contentView {
            DesignTokens.refreshFonts(in: goToFolderContent)
        }
        goToFolderPanel.applyTextScale()
        quickActionsBarPanel.applyTextScale()
        viewOptionsPanelController?.applyTextScale()
        if includeRegisteredWindows {
            GotooThemeRegistry.shared.applyThemeToAll(refreshFonts: true)
        }
        var refreshedRoots = Set<ObjectIdentifier>()
        if let mainRoot = window?.contentView {
            refreshedRoots.insert(ObjectIdentifier(mainRoot))
        }
        if let paletteRoot = palette.contentView {
            refreshedRoots.insert(ObjectIdentifier(paletteRoot))
        }
        if let goToFolderRoot = goToFolderPanel.contentView {
            refreshedRoots.insert(ObjectIdentifier(goToFolderRoot))
        }
        if let win = executionErrorSheet?.window {
            if let root = win.contentView, refreshedRoots.insert(ObjectIdentifier(root)).inserted {
                DesignTokens.refreshFonts(in: root)
            }
        }
        if let appWindows = NSApp?.windows {
            for win in appWindows {
                if let root = win.contentView, refreshedRoots.insert(ObjectIdentifier(root)).inserted {
                    DesignTokens.refreshFonts(in: root)
                }
                if let responsiveWindow = win as? any TextScaleResponsive, win !== palette, win !== goToFolderPanel {
                    responsiveWindow.applyTextScale()
                }
                if let responsiveVC = win.contentViewController as? any TextScaleResponsive {
                    responsiveVC.applyTextScale()
                }
                if let responsiveWC = win.windowController as? any TextScaleResponsive, responsiveWC !== self {
                    responsiveWC.applyTextScale()
                }
            }
        }
        if let wsView = workspacePopover?.view {
            DesignTokens.refreshFonts(in: wsView)
        }
        GotooTooltipController.shared.refreshThemeIfVisible()
        layoutWindowSubtree()
        syncWorkspace()
    }

    private func syncTabBar() {
        tabBarView.setTabs(state.tabs, activeID: state.activeTabID)
        layoutRightColumn()
    }

    private var isPreviewPanelActive: Bool {
        previewVisible && rightPanelMode == .preview
    }

    private func syncPreviewPanel(
        entries: [FileEntry]? = nil,
        suppressVisualPreviewForGallery: Bool? = nil,
        force: Bool = false
    ) {
        let activePane = state.activePane
        let resolvedSuppress = suppressVisualPreviewForGallery ?? (activePane?.viewMode == .gallery)
        let resolvedEntries = entries ?? activePane?.selectedEntries ?? []
        toolbarView.setSelectionState(makeToolbarSelectionState(entries: resolvedEntries))
        previewPanel.setSuppressVisualPreviewForGallery(resolvedSuppress)
        if isPreviewPanelActive {
            if !previewPanel.isPanelActive {
                previewPanel.setEntries(resolvedEntries, force: force)
                previewPanel.setPanelActive(true)
            } else {
                previewPanel.setEntries(resolvedEntries, force: force)
            }
        } else {
            previewPanel.setPanelActive(false)
            previewPanel.setEntries(resolvedEntries, force: force)
        }
        syncInspectorWindowIfVisible(entries: resolvedEntries, force: force)
    }

    private func syncWorkspace() {
        syncWorkspaceCountForTesting += 1
        guard let tab = state.activeTab else { return }
        workspaceGrid.sync(
            tab: tab,
            alwaysShowHeaders: state.settings.alwaysShowPaneHeaders,
            hasSidebar: sidebarVisible,
            hasPreview: previewVisible
        )
        let cutPaths = state.clipboardService.activeCutPaths
        for pane in tab.visiblePanes {
            if let pv = workspaceGrid.paneView(for: pane.id) {
                pv.browserView.cutPaths = cutPaths
                pv.browserView.isDownloadsTidyBarDismissed = isDownloadsTidyBarDismissedForSession
                let locKey = state.locationKey(forPane: pane)
                let colorHex = locKey.flatMap { state.locationColorHex(forLocationKey: $0) }
                pv.updateLocationAppearance(
                    colorHex: colorHex,
                    mode: state.settings.locationIndicationMode,
                    isExternalOrRemote: locKey != nil
                )
            }
        }
        syncPreviewPanel(
            entries: tab.activePane?.selectedEntries ?? [],
            suppressVisualPreviewForGallery: tab.activePane?.viewMode == .gallery
        )
        updateEmbeddedTerminalDirectoryIfNeeded(pane: tab.activePane)
        refreshFolderBriefForVisiblePanes(tab: tab)
        refreshSpatialClustersIfNeeded(tab: tab)
        schedulePruneClosedRemoteSessions()
        publishExternalContext()
        syncViewOptionsPanelIfVisible()
    }

    private func refreshSpatialClustersIfNeeded(tab: WindowTab) {
        let visiblePanes = tab.visiblePanes
        var activeSpatialPaneIDs = Set<UUID>()
        for pane in visiblePanes
        where pane.viewMode == .spatial
            && pane.activeCloudAccountID == nil
            && pane.activeServerID == nil
            && pane.currentURL.isFileURL
            && !pane.entries.isEmpty
        {
            activeSpatialPaneIDs.insert(pane.id)
        }

        for pid in Array(spatialClusterTasks.keys) where !activeSpatialPaneIDs.contains(pid) {
            if let task = spatialClusterTasks.removeValue(forKey: pid) {
                task.cancel()
            }
        }
        for pid in Array(lastSpatialClusterKeyByPane.keys) where !activeSpatialPaneIDs.contains(pid) {
            lastSpatialClusterKeyByPane.removeValue(forKey: pid)
        }

        for pane in visiblePanes where activeSpatialPaneIDs.contains(pane.id) {
            let pid = pane.id
            if case .degraded(let reason) = state.aiCoordinator.storageHealth {
                if let spatialView = workspaceGrid.paneView(for: pid)?.browserView.spatialView {
                    spatialView.onRetryStorageInit = { [weak self] in
                        self?.retryAIStorageInitialization()
                    }
                    spatialView.setStorageDegradedNotice(reason)
                }
                state.setStatus("语义索引库不可用：\(reason)", severity: .error)
                continue
            } else {
                workspaceGrid.paneView(for: pid)?.browserView.spatialView.setStorageDegradedNotice(nil)
            }
            let dir = pane.currentURL
            let key = PaneAIRequestKey(directory: dir, entries: pane.entries)
            if lastSpatialClusterKeyByPane[pid] == key {
                continue
            }
            if let existing = spatialClusterTasks.removeValue(forKey: pid) {
                existing.cancel()
            }
            lastSpatialClusterKeyByPane[pid] = key
            let urls = pane.entries.map(\.url)
            spatialClusterTaskSpawnCountForTesting += 1
            spatialClusterTasks[pid] = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                let clusters = await self.state.aiCoordinator.clusterFiles(urls: urls)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled,
                        self.lastSpatialClusterKeyByPane[pid] == key,
                        self.state.activeTab?.panes.first(where: { $0.id == pid })?.currentURL.standardizedFileURL.path == key.directoryPath
                    else {
                        return
                    }
                    self.spatialClusterTasks.removeValue(forKey: pid)
                    self.workspaceGrid.paneView(for: pid)?.browserView.spatialView.applyAsyncClusters(clusters)
                }
            }
        }
    }

    private func refreshSpatialRelations(paneID: UUID, focus: FileEntry, directory: URL) {
        Task { [weak self] in
            guard let self else { return }
            let edges = await self.state.aiCoordinator.findRelatedFiles(to: focus.url, inDirectory: directory, limit: 8)
            await MainActor.run {
                self.workspaceGrid.paneView(for: paneID)?.browserView.spatialView.applyAsyncRelations(edges, for: focus.url)
            }
        }
    }

    public static func buildMaterializePlan(for cluster: SemanticCluster, in directory: URL) -> AIActionPlan {
        let targetDir = directory.appendingPathComponent(cluster.suggestedFolderName, isDirectory: true)
        let dirExists = FileManager.default.fileExists(atPath: targetDir.path)
        let shortTag = cluster.suggestedShortTag
        var ops: [AIFileOperation] = []

        if !dirExists {
            ops.append(
                AIFileOperation(
                    kind: .createDirectory,
                    destinationURL: targetDir,
                    rationale: "物化语义簇「\(cluster.title)」目标目录",
                    confidence: 0.96
                ))
        }

        let existingTags: [String]
        if dirExists,
            let values = try? targetDir.resourceValues(forKeys: [.tagNamesKey]),
            let tags = values.tagNames
        {
            existingTags = tags
        } else {
            existingTags = []
        }

        if !shortTag.isEmpty && !existingTags.contains(shortTag) {
            ops.append(
                AIFileOperation(
                    kind: .updateFinderTags,
                    sourceURL: targetDir,
                    commentOrTags: existingTags + [shortTag],
                    rationale: "为新建目录自动添加超短识别标签「\(shortTag)」",
                    confidence: 0.96
                ))
        }

        for src in cluster.urls {
            ops.append(
                AIFileOperation(
                    kind: .move,
                    sourceURL: src,
                    destinationURL: targetDir.appendingPathComponent(src.lastPathComponent),
                    rationale: "将语义相关条目移入「\(cluster.suggestedFolderName)」",
                    confidence: 0.92
                ))
        }

        return AIActionPlan(
            origin: .spatialMaterialize,
            title: "物化语义簇：\(cluster.title)",
            summary: "拟在 \(directory.lastPathComponent) 创建「\(cluster.suggestedFolderName)」（标签：\(shortTag)）并归入 \(cluster.urls.count) 项",
            providerName: "Gotoo 空间语义引擎",
            isCloudSuggestion: false,
            operations: ops
        )
    }

    private func materializeCluster(_ cluster: SemanticCluster, in directory: URL) {
        let plan = Self.buildMaterializePlan(for: cluster, in: directory)
        presentGhostDiff(for: plan)
    }

    private func refreshFolderBriefForVisiblePanes(tab: WindowTab) {
        let visiblePanes = tab.visiblePanes
        guard state.settings.ai.showFolderBrief else {
            for task in folderBriefTasks.values {
                task.cancel()
            }
            folderBriefTasks.removeAll()
            lastFolderBriefKeyByPane.removeAll()
            cachedFolderBriefByPane.removeAll()
            for pid in folderBriefGenerationByPane.keys {
                folderBriefGenerationByPane[pid, default: 0] &+= 1
            }
            for pane in visiblePanes {
                workspaceGrid.paneView(for: pane.id)?.updateFolderBrief(nil)
            }
            return
        }

        let eligiblePanes = visiblePanes.filter { pane in
            !pane.isSearching
                && pane.activeServerID == nil
                && pane.activeCloudAccountID == nil
                && pane.currentURL.isFileURL
                && !pane.entries.isEmpty
        }
        let eligibleIDs = Set(eligiblePanes.map(\.id))

        for otherID in Array(folderBriefTasks.keys) where !eligibleIDs.contains(otherID) {
            if let task = folderBriefTasks.removeValue(forKey: otherID) {
                task.cancel()
            }
        }
        for otherID in Array(lastFolderBriefKeyByPane.keys) where !eligibleIDs.contains(otherID) {
            lastFolderBriefKeyByPane.removeValue(forKey: otherID)
            cachedFolderBriefByPane.removeValue(forKey: otherID)
            folderBriefGenerationByPane[otherID, default: 0] &+= 1
        }
        for pane in visiblePanes where !eligibleIDs.contains(pane.id) {
            workspaceGrid.paneView(for: pane.id)?.updateFolderBrief(nil)
        }

        for pane in eligiblePanes {
            let pid = pane.id
            let dir = pane.currentURL
            let key = PaneAIRequestKey(directory: dir, entries: pane.entries)
            if lastFolderBriefKeyByPane[pid] == key {
                if let cached = cachedFolderBriefByPane[pid] {
                    workspaceGrid.paneView(for: pid)?.updateFolderBrief(cached)
                }
                continue
            }

            if let existing = folderBriefTasks.removeValue(forKey: pid) {
                existing.cancel()
            }
            cachedFolderBriefByPane.removeValue(forKey: pid)
            workspaceGrid.paneView(for: pid)?.updateFolderBrief(nil)
            lastFolderBriefKeyByPane[pid] = key
            folderBriefGenerationByPane[pid, default: 0] &+= 1
            let gen = folderBriefGenerationByPane[pid, default: 0]
            let urls = pane.entries.map(\.url)
            folderBriefTaskSpawnCountForTesting += 1
            folderBriefTasks[pid] = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                let brief = await self.state.aiCoordinator.computeFolderBrief(for: dir, urls: urls)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled,
                        self.folderBriefGenerationByPane[pid] == gen,
                        self.lastFolderBriefKeyByPane[pid] == key,
                        let currentPane = self.state.activeTab?.panes.first(where: { $0.id == pid }),
                        currentPane.currentURL.standardizedFileURL.path == key.directoryPath
                    else { return }
                    self.folderBriefTasks.removeValue(forKey: pid)
                    self.cachedFolderBriefByPane[pid] = brief
                    self.workspaceGrid.paneView(for: pid)?.updateFolderBrief(brief)
                }
            }
        }
    }

    private func makeToolbarSelectionState(entries: [FileEntry]? = nil) -> ToolbarSelectionState {
        let pane = state.activePane
        let selection = entries ?? pane?.selectedEntries ?? []
        let isReadOnly = (pane == nil) || (pane?.isShowingHome == true) || (pane?.isBrowsingArchive == true)
        return ToolbarSelectionState(
            canCreateFolder: !isReadOnly,
            canTrashSelection: !isReadOnly && !selection.isEmpty,
            canRenameSelection: !isReadOnly && selection.count == 1,
            canCompressSelection: !isReadOnly && !selection.isEmpty,
            canQuickLookSelection: !selection.isEmpty,
            canGetInfoSelection: !selection.isEmpty || (pane != nil && pane?.isShowingHome == false),
            canShareSelection: !QuickActionsService.localMaterializedURLs(from: selection).isEmpty,
            showHiddenFiles: state.settings.showHiddenFiles
        )
    }

    private func syncToolbarAndStatus() {
        let pane = state.activePane
        let tab = state.activeTab
        let selectionState = makeToolbarSelectionState()
        toolbarView.setSidebarVisible(sidebarVisible)
        toolbarView.setConfiguredActionIDs(state.settings.toolbarActionIDs)
        statusBar.setSidebarVisible(sidebarVisible)
        toolbarView.sync(
            pane: pane,
            tab: tab,
            sidebarVisible: sidebarVisible,
            previewVisible: previewVisible,
            stashVisible: stashVisible,
            stashCount: state.stashEntries.count,
            rightPanelMode: rightPanelMode,
            rightPanelPlugins: PluginManager.shared.enabledRightPanelPlugins,
            activeRightPanelPluginID: rightPanelContainer.activePluginID ?? state.settings.pluginSystem.activeRightPanelPluginID,
            canShareSelection: selectionState.canShareSelection,
            selectionState: selectionState
        )
        if let pane {
            let searchBackend = pane.searchBackend
            let searchQuery = pane.searchQuery
            let searchScope = searchBackend.normalizedScope(pane.searchScope)
            let isSearching = pane.isSearching
            let searchMatchContent = searchBackend.allowsMatchContent ? pane.searchMatchContent : false
            let hasActiveSmartFolder = pane.activeSmartFolderID != nil
            sidebarView.syncSearchState(
                query: searchQuery,
                scope: searchScope,
                isSearching: isSearching,
                matchContent: searchMatchContent,
                hasActiveSmartFolder: hasActiveSmartFolder,
                searchBackend: searchBackend
            )
            statusBar.syncSearchState(
                query: searchQuery,
                scope: searchScope,
                isSearching: isSearching,
                matchContent: searchMatchContent,
                hasActiveSmartFolder: hasActiveSmartFolder,
                searchBackend: searchBackend
            )
            let highlightKey = pane.currentURL.isFileURL ? pane.currentURL.path : pane.currentURL.absoluteString
            sidebarView.highlightMatching(path: highlightKey)
            sidebarView.setAboutMacSelected(pane.isShowingAboutMac)
            window?.title = resolvedWindowTitle(for: pane)
        } else {
            sidebarView.syncSearchState(
                query: "",
                scope: .currentFolder,
                isSearching: false,
                matchContent: false,
                hasActiveSmartFolder: false,
                searchBackend: .local
            )
            statusBar.syncSearchState(
                query: "",
                scope: .currentFolder,
                isSearching: false,
                matchContent: false,
                hasActiveSmartFolder: false,
                searchBackend: .local
            )
            window?.title = "Gotoo"
        }
        syncWorkspaceSwitcher()
        syncStatusBarOnly()
        syncBottomAIPanelDirectoryContext()
    }

    private func resolvedWindowTitle(for pane: PaneState) -> String {
        if let smartName = pane.activeSmartFolderName, !smartName.isEmpty {
            return smartName
        }
        if pane.isShowingHome {
            return HomeLocationURL.localizedTitle
        }
        if pane.isShowingAboutMac {
            return AboutMacLocationURL.localizedTitle
        }
        if pane.activeCloudAccountID != nil {
            if let lastCrumb = pane.cloudBreadcrumbs.last?.name, !lastCrumb.isEmpty {
                return lastCrumb
            }
            return "云端存储"
        }
        if pane.activeServerID != nil {
            let remote = pane.remotePath ?? "/"
            let name = URL(fileURLWithPath: remote).lastPathComponent
            return name.isEmpty || name == "/" ? "远程服务器" : name
        }
        if let archiveURL = pane.activeArchiveURL {
            if pane.archiveInternalPath.isEmpty {
                return archiveURL.lastPathComponent
            }
            let name = URL(fileURLWithPath: pane.archiveInternalPath).lastPathComponent
            return name.isEmpty ? archiveURL.lastPathComponent : name
        }
        let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let stdPath = pane.currentURL.standardizedFileURL.path
        if stdPath == homePath {
            return "主目录"
        }
        let display = FileManager.default.displayName(atPath: stdPath)
        return display.isEmpty ? "Gotoo" : display
    }

    private func syncStatusBarOnly() {
        toolbarView.syncNotificationIndicators()
        statusBar.setActiveAIMode(bottomAIPanelVisible ? bottomAIPanel.mode : nil)
        bottomAIPanel.updatePendingInboxCount(state.cachedPendingInboxCount)
        statusBar.update(
            pane: state.activePane,
            statusText: state.statusMessage,
            activeTasks: TaskQueue.shared.activeCount,
            totalTasks: TaskQueue.shared.tasks.count,
            showHidden: state.settings.showHiddenFiles,
            statusAction: state.statusAction
        )
    }

    // MARK: - 导航与同步浏览

    public func navigate(to url: URL) {
        guard let pane = state.activePane else { return }
        navigatePane(pane.id, to: url)
    }

    public func handlePathBarCommandRoute(_ route: PathBarCommandRoute) {
        switch route {
        case .navigate(let url):
            navigate(to: url)
        case .openTerminal(let targetDirectory):
            invokeTerminalInCurrentFolder(targetDirectory: targetDirectory, toggleIfAlreadyActive: false)
        case .openEditor(_, let editorName, let appPath, let targetURL):
            _ = QuickLaunchService.openInEditor(urls: [targetURL], configuredPath: appPath)
            let displayTarget = targetURL.lastPathComponent.isEmpty ? targetURL.path : targetURL.lastPathComponent
            state.setStatus(
                String(
                    format: GotooL10n.text(
                        "pathbar.command.openedInEditor",
                        defaultValue: "Opened %1$@ in %2$@"
                    ),
                    displayTarget,
                    editorName
                ),
                severity: .success
            )
        case .launchQuickLaunchItem(let item, let targetDirectory):
            switch QuickLaunchService.launch(item, folder: targetDirectory, selection: [], stash: state.stashEntries) {
            case .success(let msg):
                state.setStatus(msg, severity: .success)
            case .failure(let err):
                state.setStatus(err.message, severity: .error)
            }
        case .error(let message):
            state.setStatus(message, severity: .info)
        }
    }

    @discardableResult
    private func beginPaneLoad(for paneID: UUID, preservePendingSelection: Bool = false) -> UUID {
        directoryLoadTaskByPane[paneID]?.cancel()
        directoryLoadTaskByPane.removeValue(forKey: paneID)
        syncBrowseTaskByPane[paneID]?.cancel()
        syncBrowseTaskByPane.removeValue(forKey: paneID)
        homeLoadTaskByPane[paneID]?.cancel()
        homeLoadTaskByPane.removeValue(forKey: paneID)
        aboutMacLoadTaskByPane[paneID]?.cancel()
        aboutMacLoadTaskByPane.removeValue(forKey: paneID)
        if !preservePendingSelection {
            pendingSelectionByPane.removeValue(forKey: paneID)
        }
        let token = UUID()
        remoteLoadTokenByPane[paneID] = token
        return token
    }

    public func waitForPendingDirectoryLoads() async {
        while true {
            let syncTasks = Array(syncBrowseTaskByPane.values)
            let loadTasks = Array(directoryLoadTaskByPane.values)
            if syncTasks.isEmpty && loadTasks.isEmpty {
                break
            }
            for task in syncTasks {
                await task.value
            }
            for task in loadTasks {
                await task.value
            }
        }
    }

    internal var onOpenSystemSettingsURLForTesting: ((URL) -> Bool)?

    public func openPrivacyAndSecuritySettings() {
        let primaryURL = FileService.fullDiskAccessSettingsURL
        let fallbackURL = FileService.privacySettingsFallbackURL
        let openURL: (URL) -> Bool = onOpenSystemSettingsURLForTesting ?? { NSWorkspace.shared.open($0) }
        if let primaryURL, openURL(primaryURL) {
            return
        }
        if let fallbackURL {
            _ = openURL(fallbackURL)
        }
    }

    private func reloadNestedViewsIfNeeded(for paneID: UUID, viewMode: ViewMode) {
        guard let browserView = workspaceGrid.paneView(for: paneID)?.browserView else { return }
        switch viewMode {
        case .columns:
            browserView.columnsView.reloadSubcolumns()
        case .list:
            browserView.listView.reloadExpandedFolders()
        case .icons, .gallery, .spatial:
            break
        }
    }

    private func scheduleLocalDirectoryLoad(
        for paneID: UUID,
        url: URL,
        sortKey: SortKey,
        ascending: Bool,
        folderPlacement: FolderPlacement,
        showHidden: Bool,
        customHiddenPatterns: [String],
        onlyUpdateIfChanged: Bool = false,
        reloadNestedViews: Bool = false,
        selecting pendingSelection: Set<URL>? = nil,
        updateStatusOnComplete: Bool = false,
        onLoaded: (@MainActor () -> Void)? = nil
    ) {
        let targetPath = url.standardizedFileURL.path
        let effectivePendingSelection: Set<URL>?
        if let pendingSelection, !pendingSelection.isEmpty {
            pendingSelectionByPane[paneID] = (targetPath: targetPath, urls: pendingSelection)
            effectivePendingSelection = pendingSelection
        } else if let inherited = pendingSelectionByPane[paneID], inherited.targetPath == targetPath {
            effectivePendingSelection = inherited.urls
        } else {
            pendingSelectionByPane.removeValue(forKey: paneID)
            effectivePendingSelection = nil
        }
        let token = beginPaneLoad(for: paneID, preservePendingSelection: effectivePendingSelection != nil)
        directoryLoadTaskByPane[paneID] = Task { @MainActor [weak self] in
            let loadResult = await FileService.loadEntriesWithMetadataResultAsync(
                at: url,
                showHidden: showHidden,
                sortKey: sortKey,
                ascending: ascending,
                folderPlacement: folderPlacement,
                customHiddenPatterns: customHiddenPatterns
            )
            guard let self else { return }
            defer {
                if self.remoteLoadTokenByPane[paneID] == token {
                    self.directoryLoadTaskByPane.removeValue(forKey: paneID)
                }
            }
            guard !Task.isCancelled, self.remoteLoadTokenByPane[paneID] == token else { return }

            guard let currentPane = self.state.activeTab?.panes.first(where: { $0.id == paneID }),
                currentPane.activeCloudAccountID == nil,
                currentPane.activeServerID == nil,
                !currentPane.isSearching,
                currentPane.currentURL.isFileURL,
                currentPane.currentURL.standardizedFileURL.path == targetPath
            else {
                self.pendingSelectionByPane.removeValue(forKey: paneID)
                return
            }

            switch loadResult {
            case .success(let payload):
                let loaded = payload.entries
                let hiddenCount = payload.hiddenItemCount
                let latestPlacement = self.state.settings.folderPlacement
                let finalEntries: [FileEntry]
                if currentPane.sortKey != sortKey || currentPane.sortAscending != ascending || latestPlacement != folderPlacement {
                    finalEntries = FileService.sortEntries(
                        loaded,
                        by: currentPane.sortKey,
                        ascending: currentPane.sortAscending,
                        folderPlacement: latestPlacement
                    )
                } else {
                    finalEntries = loaded
                }

                let wasInErrorState = currentPane.localLoadError != nil
                if onlyUpdateIfChanged
                    && !wasInErrorState
                    && effectivePendingSelection == nil
                    && currentPane.hiddenItemCount == hiddenCount
                    && FileEntry.listContentEquals(finalEntries, currentPane.entries)
                {
                    if reloadNestedViews {
                        self.reloadNestedViewsIfNeeded(for: paneID, viewMode: currentPane.viewMode)
                    }
                    return
                }

                var matchedSelectionURLs: Set<URL> = []
                var matchedEntries: [FileEntry] = []
                if let pendingSelection = effectivePendingSelection, !pendingSelection.isEmpty {
                    let exactKeys = Set(pendingSelection.map { $0.isFileURL ? $0.standardizedFileURL.path : $0.absoluteString })
                    let resolvedKeys = Set(pendingSelection.map { $0.isFileURL ? $0.resolvingSymlinksInPath().path : $0.absoluteString })
                    for entry in finalEntries {
                        let exactKey = entry.url.isFileURL ? entry.url.standardizedFileURL.path : entry.url.absoluteString
                        let resolvedKey = entry.url.isFileURL ? entry.url.resolvingSymlinksInPath().path : entry.url.absoluteString
                        if exactKeys.contains(exactKey) || resolvedKeys.contains(resolvedKey) {
                            matchedSelectionURLs.insert(entry.url)
                            matchedEntries.append(entry)
                        }
                    }
                    if matchedSelectionURLs.isEmpty {
                        matchedSelectionURLs = pendingSelection
                    }
                }

                self.pendingSelectionByPane.removeValue(forKey: paneID)
                self.state.updatePane(id: paneID) { p in
                    p.entries = finalEntries
                    p.hiddenItemCount = hiddenCount
                    p.searchSnippets = [:]
                    p.loadState = .idle
                    if !matchedSelectionURLs.isEmpty {
                        p.selection = matchedSelectionURLs
                        p.resolvedSelectedEntries = matchedEntries
                    }
                }
                self.syncWorkspace()
                if !matchedSelectionURLs.isEmpty {
                    self.workspaceGrid.paneView(for: paneID)?.browserView.selectURLs(matchedSelectionURLs)
                    if paneID == self.state.activePane?.id {
                        self.syncPreviewPanel(entries: matchedEntries)
                    }
                }
                if reloadNestedViews {
                    self.reloadNestedViewsIfNeeded(for: paneID, viewMode: currentPane.viewMode)
                }
                self.syncToolbarAndStatus()
                if paneID == self.state.activePane?.id {
                    self.rightPanelContainer.notifyWorkspaceSelectionChanged(
                        activeDirectory: self.activeLocalDirectory(),
                        selectedEntries: self.activeSelection
                    )
                    if matchedSelectionURLs.isEmpty && self.rightPanelAutoOpenedFromFileSelection {
                        self.handleFileAssociationRouting(for: self.activeSelection)
                    }
                    self.suppressFileAutoOpenForRevealCanonicalPath = nil
                }
                if (updateStatusOnComplete || wasInErrorState), paneID == self.state.activePane?.id {
                    self.state.setStatus("\(finalEntries.count) 个项目 · \(url.lastPathComponent)", severity: .info)
                }
                onLoaded?()

            case .failure(let error):
                self.pendingSelectionByPane.removeValue(forKey: paneID)
                let errorChanged = currentPane.localLoadError != error
                if onlyUpdateIfChanged && !errorChanged && currentPane.entries.isEmpty {
                    if reloadNestedViews {
                        self.reloadNestedViewsIfNeeded(for: paneID, viewMode: currentPane.viewMode)
                    }
                    return
                }

                let canGoUp = url.isFileURL && url.deletingLastPathComponent().path != url.path
                var actions: [PaneLoadAction] = []
                if error.showsPrivacySettingsAction {
                    actions.append(.openSystemSettings)
                }
                actions.append(.retry)
                if canGoUp {
                    actions.append(.goUp)
                }

                self.state.updatePane(id: paneID) { p in
                    p.entries = []
                    p.selection = []
                    p.resolvedSelectedEntries = []
                    p.loadState = .failed(
                        source: .localDirectory(error),
                        title: error.title,
                        message: error.detailMessage,
                        actions: actions
                    )
                }
                self.syncWorkspace()
                self.syncToolbarAndStatus()
                if (updateStatusOnComplete || errorChanged), paneID == self.state.activePane?.id {
                    self.state.setStatus(error.statusSummary, severity: .error)
                }
            }
            onLoaded?()
        }
    }

    public func navigatePane(
        _ paneID: UUID,
        to url: URL,
        recordHistory: Bool = true,
        propagateSync: Bool = true,
        fromSync: Bool = false,
        selecting pendingSelection: Set<URL>? = nil
    ) {
        var effectiveRecordHistory = recordHistory
        if let pane = state.activeTab?.panes.first(where: { $0.id == paneID })
            ?? state.tabs.lazy.flatMap(\.panes).first(where: { $0.id == paneID }),
            pane.activePaneTab.isLocked
        {
            let anchorURL = pane.activePaneTab.currentURL
            let sameLocation: Bool
            if anchorURL.isFileURL && url.isFileURL {
                sameLocation = anchorURL.standardizedFileURL.path == url.standardizedFileURL.path
            } else {
                sameLocation = anchorURL.absoluteString == url.absoluteString
            }
            if !sameLocation {
                if url.isFileURL {
                    let stdCheck = url.standardizedFileURL
                    var isDir: ObjCBool = false
                    let exists = FileManager.default.fileExists(atPath: stdCheck.path, isDirectory: &isDir)
                    if !exists && !FileService.isPathPermissionDenied(stdCheck.path) {
                        state.setStatus("路径不存在：\(stdCheck.path)", severity: .error)
                        return
                    }
                    if exists && !isDir.boolValue {
                        NSWorkspace.shared.open(stdCheck)
                        return
                    }
                }
                if state.addPaneTab(inPane: paneID, url: url, activate: true) != nil {
                    effectiveRecordHistory = false
                    syncWorkspace()
                    syncTabBar()
                }
            }
        }

        spotlightSession.stop()
        directorySearchCancellation?.cancel()
        directorySearchToken = UUID()
        syncBrowseTaskByPane[paneID]?.cancel()
        syncBrowseTaskByPane.removeValue(forKey: paneID)
        beginPaneLoad(for: paneID)

        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            NSWorkspace.shared.open(url)
            return
        }

        if let hubID = ProjectHubLocationURL.parse(url) {
            let hub = state.projectHub(id: hubID)
            var wasBrowsingArchive = false
            var hadSearchState = false
            state.updatePane(id: paneID) { pane in
                wasBrowsingArchive = pane.activeArchiveURL != nil
                hadSearchState = Self.hasActiveSearchUIState(pane)
                if recordHistory && pane.currentURL.absoluteString != url.absoluteString {
                    pane.backStack.append(pane.currentURL)
                    pane.forwardStack.removeAll()
                }
                pane.currentURL = url
                pane.resetSearchState()
                pane.selection = []
                pane.resolvedSelectedEntries = []
                pane.entries = []
                pane.activeServerID = nil
                pane.remotePath = nil
                pane.activeCloudAccountID = nil
                pane.cloudFolderID = nil
                pane.cloudBreadcrumbs = []
                pane.activeArchiveURL = nil
                pane.archiveInternalPath = ""
                pane.archiveAllEntries = []
                pane.loadState = .idle
                if let hubName = hub?.name {
                    pane.activePaneTab.customTitle = hubName
                }
            }
            if wasBrowsingArchive {
                ArchivePreviewCache.shared.evictSession(paneID)
                ArchiveSessionPasswordStore.shared.clearSession(paneID)
            }
            if !fromSync {
                state.setActivePane(id: paneID)
            }
            clearToolbarSearchIfNeeded(for: paneID, hadSearchState: hadSearchState)
            syncTabBar()
            syncWorkspace()
            syncToolbarAndStatus()
            return
        }

        if let parsed = CloudLocationURL.parse(url) {
            loadCloudDirectory(
                paneID: paneID,
                accountID: parsed.accountID,
                folderID: parsed.remoteID,
                folderName: nil,
                recordHistory: effectiveRecordHistory,
                propagateSync: propagateSync,
                fromSync: fromSync
            )
            return
        }

        if let parsedRemote = RemoteLocationURL.parse(url),
            let cfg = resolveServerConfig(id: parsedRemote.serverID)
        {
            loadRemoteDirectory(
                config: cfg,
                path: parsedRemote.remotePath,
                into: paneID,
                recordHistory: effectiveRecordHistory,
                propagateSync: propagateSync,
                fromSync: fromSync
            )
            return
        }

        if let parsedArchive = ArchiveLocationURL.parse(url) {
            loadArchiveDirectory(
                paneID: paneID,
                archiveURL: parsedArchive.archiveURL,
                internalPath: parsedArchive.internalPath,
                recordHistory: effectiveRecordHistory,
                fromSync: fromSync
            )
            return
        }

        if HomeLocationURL.isHomeURL(url) {
            let targetURL = HomeLocationURL.startURL
            state.updatePane(id: paneID) { pane in
                if recordHistory && pane.currentURL.absoluteString != targetURL.absoluteString {
                    pane.backStack.append(pane.currentURL)
                    pane.forwardStack.removeAll()
                }
                pane.currentURL = targetURL
                pane.activeCloudAccountID = nil
                pane.cloudFolderID = nil
                pane.cloudBreadcrumbs = []
                pane.activeServerID = nil
                pane.remotePath = nil
                pane.activeArchiveURL = nil
                pane.archiveInternalPath = ""
                pane.archiveAllEntries = []
                pane.resetSearchState()
                pane.entries = []
                pane.selection = []
                pane.resolvedSelectedEntries = []
                pane.loadState = .idle
            }
            syncTabBar()
            syncWorkspace()
            syncToolbarAndStatus()
            refreshHomeStartView(for: paneID)
            return
        }

        if AboutMacLocationURL.isAboutMacURL(url) {
            let targetURL = AboutMacLocationURL.overviewURL
            state.updatePane(id: paneID) { pane in
                if recordHistory && pane.currentURL.absoluteString != targetURL.absoluteString {
                    pane.backStack.append(pane.currentURL)
                    pane.forwardStack.removeAll()
                }
                pane.currentURL = targetURL
                pane.activeCloudAccountID = nil
                pane.cloudFolderID = nil
                pane.cloudBreadcrumbs = []
                pane.activeServerID = nil
                pane.remotePath = nil
                pane.activeArchiveURL = nil
                pane.archiveInternalPath = ""
                pane.archiveAllEntries = []
                pane.resetSearchState()
                pane.entries = []
                pane.selection = []
                pane.resolvedSelectedEntries = []
                pane.loadState = .idle
            }
            syncTabBar()
            syncWorkspace()
            syncToolbarAndStatus()
            refreshAboutThisMacView(for: paneID)
            return
        }

        let std = url.isFileURL ? url.standardizedFileURL : url
        if std.isFileURL {
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: std.path, isDirectory: &isDir)
            if !exists && !FileService.isPathPermissionDenied(std.path) {
                state.setStatus("路径不存在：\(std.path)", severity: .error)
                return
            }
            if exists && !isDir.boolValue {
                NSWorkspace.shared.open(std)
                return
            }
        }

        var paneSortKey: SortKey = .name
        var paneSortAscending: Bool = true
        var wasBrowsingArchive = false
        var hadSearchState = false
        state.updatePane(id: paneID) { pane in
            let prevPath = pane.currentURL.isFileURL ? pane.currentURL.standardizedFileURL.path : pane.currentURL.absoluteString
            let nextPath = std.isFileURL ? std.standardizedFileURL.path : std.absoluteString
            wasBrowsingArchive = pane.activeArchiveURL != nil
            hadSearchState = Self.hasActiveSearchUIState(pane)
            if effectiveRecordHistory && pane.currentURL.absoluteString != std.absoluteString {
                pane.backStack.append(pane.currentURL)
                pane.forwardStack.removeAll()
            }
            pane.currentURL = std
            pane.resetSearchState()
            if pane.searchScope == .remote {
                pane.searchScope = .currentFolder
            }
            pane.selection = []
            pane.resolvedSelectedEntries = []
            pane.activeServerID = nil
            pane.remotePath = nil
            pane.activeCloudAccountID = nil
            pane.cloudFolderID = nil
            pane.cloudBreadcrumbs = []
            pane.activeArchiveURL = nil
            pane.archiveInternalPath = ""
            pane.archiveAllEntries = []
            pane.loadState = .idle
            if state.settings.rememberFolderSort {
                let pref = state.settings.resolvedSortPreference(for: std)
                pane.sortKey = pref.sortKey
                pane.sortAscending = pref.sortAscending
                pane.groupBy = pref.groupBy
                pane.viewMode = state.settings.resolvedViewMode(for: std, fallback: pane.viewMode)
            }
            if prevPath != nextPath {
                pane.entries = []
            }
            paneSortKey = pane.sortKey
            paneSortAscending = pane.sortAscending
        }
        if wasBrowsingArchive {
            ArchivePreviewCache.shared.evictSession(paneID)
            ArchiveSessionPasswordStore.shared.clearSession(paneID)
        }
        if !fromSync {
            state.setActivePane(id: paneID)
        }
        clearToolbarSearchIfNeeded(for: paneID, hadSearchState: hadSearchState)
        if hadSearchState {
            syncTabBar()
            syncWorkspace()
            syncToolbarAndStatus()
        }
        state.recordRecentLocation(std)
        touchFolderPreferenceLRUIfNeeded(for: std)

        let settings = state.settings
        scheduleLocalDirectoryLoad(
            for: paneID,
            url: std,
            sortKey: paneSortKey,
            ascending: paneSortAscending,
            folderPlacement: settings.folderPlacement,
            showHidden: settings.showHiddenFiles,
            customHiddenPatterns: settings.customHiddenPatterns,
            selecting: pendingSelection,
            updateStatusOnComplete: true
        )

        // 双窗格同步浏览：基于锚点相对路径跨本地 / SFTP / WebDAV / FTP / 云盘异步探测并跟随导航（不抢占焦点）
        if propagateSync, std.isFileURL {
            propagateSyncBrowsing(from: paneID, currentLocation: .local(std))
        }

        workspaceGrid.paneView(for: paneID)?.browserView.columnsView.resetNavigationState()
        syncTabBar()
        syncWorkspace()
        syncToolbarAndStatus()
        if std.isFileURL {
            state.aiCoordinator.scheduleBackgroundIndex(for: std, settings: state.settings.ai)
            if paneID == state.activePane?.id {
                terminalPanel.updateActiveFolder(std, autoFollow: state.settings.embeddedTerminalFollowFolder)
            }
            let env = ProcessInfo.processInfo.environment
            let isRunningTests = env["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
            if shouldRunAutoStashWatcher && env["GOTOO_SNAPSHOT"] == nil && !isRunningTests {
                autoStashService.ensureWatchersActiveAndScan()
            }
        }
        let count = state.activePane?.entries.count ?? 0
        state.setStatus("\(count) 个项目 · \(std.lastPathComponent)", severity: .info)
    }

    public func reloadPane(_ paneID: UUID) {
        reloadPane(paneID, selecting: nil, onLoaded: nil)
    }

    public func handlePaneLoadAction(_ action: PaneLoadAction, inPane paneID: UUID) {
        guard let pane = state.activeTab?.panes.first(where: { $0.id == paneID }) else { return }
        state.setActivePane(id: paneID)
        switch action {
        case .retry:
            if case .failed(let source, _, _, _) = pane.loadState {
                switch source {
                case .cloudSearch(_, let query):
                    performSearch(query: query, scope: pane.searchScope, paneID: paneID)
                    return
                case .archiveSearch(_, _, let query):
                    performSearch(query: query, scope: pane.searchScope, paneID: paneID)
                    return
                default:
                    break
                }
            }
            if pane.isSearching, !pane.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                performSearch(query: pane.searchQuery, scope: pane.searchScope, paneID: paneID)
            } else {
                reloadPane(paneID)
            }
        case .clearSearch:
            exitSearch(paneID: paneID)
        case .reconnectCloud(let accountID):
            openConnectCloudDrive(editing: state.cloudAccount(id: accountID))
        case .editServer:
            showConnectServer()
        case .recoverSSHHostKey(let info):
            presentSSHHostKeyRecovery(info: info, forPane: paneID)
        case .viewProtocolTranscript:
            var userInfo: [AnyHashable: Any] = [:]
            if let serverID = pane.activeServerID,
                let cfg = transientRemoteServers[serverID] ?? state.settings.savedServers.first(where: { $0.id == serverID })
            {
                userInfo["host"] = cfg.host
                switch cfg.kind {
                case .sftp: userInfo["protocol"] = ProtocolTranscriptProtocol.sftp.rawValue
                case .ssh: userInfo["protocol"] = ProtocolTranscriptProtocol.ssh.rawValue
                case .ftp: userInfo["protocol"] = ProtocolTranscriptProtocol.ftp.rawValue
                case .webdav: userInfo["protocol"] = ProtocolTranscriptProtocol.webdav.rawValue
                case .smb: break
                }
            } else if pane.activeCloudAccountID != nil {
                userInfo["protocol"] = ProtocolTranscriptProtocol.cloud.rawValue
            }
            NotificationCenter.default.post(name: .gotooOpenProtocolTranscript, object: nil, userInfo: userInfo)
        case .goBack:
            goBack(paneID: paneID)
        case .openSystemSettings:
            openPrivacyAndSecuritySettings()
        case .goUp:
            goUp(paneID: paneID)
        }
    }

    public func handlePaneEmptyAction(_ action: PaneEmptyAction, inPane paneID: UUID) {
        guard let pane = state.activeTab?.panes.first(where: { $0.id == paneID }) else { return }
        state.setActivePane(id: paneID)
        switch action {
        case .newFolder:
            newFolder()
        case .newFile:
            newFile()
        case .paste:
            pasteHere()
        case .showHiddenFiles:
            if !state.settings.showHiddenFiles {
                state.toggleShowHiddenFiles()
            } else {
                reloadPane(paneID)
            }
        case .clearFilter:
            workspaceGrid.paneView(for: paneID)?.browserView.closeQuickFilter()
        case .searchThisMac:
            syncSearchUI(query: pane.searchQuery, scope: .spotlight)
            performSearch(
                query: pane.searchQuery,
                scope: .spotlight,
                matchContent: pane.searchMatchContent,
                paneID: paneID
            )
        case .enableContentSearch:
            performSearch(
                query: pane.searchQuery,
                scope: pane.searchScope,
                matchContent: true,
                paneID: paneID
            )
        }
    }

    private func reloadPane(
        _ paneID: UUID,
        selecting pendingSelection: Set<URL>?,
        forceReloadArchive: Bool = true,
        preserveSearchUIState: Bool = false,
        onLoaded: (@MainActor () -> Void)? = nil
    ) {
        guard let pane = state.activeTab?.panes.first(where: { $0.id == paneID }) else { return }
        if ProjectHubLocationURL.isHubURL(pane.currentURL) {
            syncWorkspace()
            syncToolbarAndStatus()
            onLoaded?()
            return
        }
        if let cloudID = pane.activeCloudAccountID {
            let folderID =
                pane.cloudFolderID
                ?? CloudLocationURL.parse(pane.currentURL)?.remoteID
                ?? state.cloudAccount(id: cloudID)?.rootFolderID
                ?? "root"
            loadCloudDirectory(
                paneID: paneID,
                accountID: cloudID,
                folderID: folderID,
                folderName: pane.cloudBreadcrumbs.last?.name,
                recordHistory: false,
                fromSync: true
            )
            return
        }
        if let srvID = pane.activeServerID,
            let cfg = resolveServerConfig(id: srvID)
        {
            loadRemoteDirectory(config: cfg, path: pane.remotePath ?? cfg.basePath, into: paneID)
            return
        }
        if pane.isSearching {
            performSearch(query: pane.searchQuery, scope: pane.searchScope, paneID: paneID)
            return
        }
        if let archiveURL = pane.activeArchiveURL {
            loadArchiveDirectory(
                paneID: paneID,
                archiveURL: archiveURL,
                internalPath: pane.archiveInternalPath,
                recordHistory: false,
                fromSync: true,
                forceReload: forceReloadArchive || pane.archiveAllEntries.isEmpty,
                preserveSearchUIState: preserveSearchUIState
            )
            return
        }
        if pane.isShowingHome {
            refreshHomeStartView(for: paneID, onLoaded: onLoaded)
            return
        }
        if pane.isShowingAboutMac {
            refreshAboutThisMacView(for: paneID, onLoaded: onLoaded)
            return
        }
        let settings = state.settings
        scheduleLocalDirectoryLoad(
            for: paneID,
            url: pane.currentURL,
            sortKey: pane.sortKey,
            ascending: pane.sortAscending,
            folderPlacement: settings.folderPlacement,
            showHidden: settings.showHiddenFiles,
            customHiddenPatterns: settings.customHiddenPatterns,
            reloadNestedViews: true,
            selecting: pendingSelection,
            updateStatusOnComplete: pane.localLoadError != nil,
            onLoaded: onLoaded
        )
    }

    private func refreshHomeStartView(for paneID: UUID, onLoaded: (@MainActor () -> Void)? = nil) {
        homeLoadTaskByPane[paneID]?.cancel()
        let recentPaths = state.settings.recentLocations
        let homeCustomization = state.settings.homeCustomization
        workspaceGrid.paneView(for: paneID)?.browserView.homeStartView.applyCustomization(homeCustomization)
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let snapshot = await HomeStartDataService.loadLocalModules(
                recentLocationPaths: recentPaths,
                pinnedFolderPath: homeCustomization.pinnedFolderPath
            )
            guard !Task.isCancelled else { return }
            guard let pane = self.state.activeTab?.panes.first(where: { $0.id == paneID }),
                pane.isShowingHome
            else { return }
            self.workspaceGrid.paneView(for: paneID)?.browserView.homeStartView.applySnapshot(snapshot)
            self.homeStartDataService.startRecentFilesQuery { [weak self] entries in
                guard let self,
                    let activePane = self.state.activeTab?.panes.first(where: { $0.id == paneID }),
                    activePane.isShowingHome
                else { return }
                self.workspaceGrid.paneView(for: paneID)?.browserView.homeStartView.updateRecentFiles(entries)
            }
            onLoaded?()
        }
        homeLoadTaskByPane[paneID] = task
    }

    public func showAboutThisMac() {
        guard let paneID = state.activePane?.id else { return }
        navigatePane(paneID, to: AboutMacLocationURL.overviewURL)
    }

    public func refreshSidebarMacSummary() {
        sidebarMacRefreshTask?.cancel()
        sidebarMacRefreshTask = Task { @MainActor [weak self] in
            let summary = await Task.detached(priority: .utility) {
                SystemDiagnosticsService.readSidebarSummary()
            }.value
            guard !Task.isCancelled, let self else { return }
            self.sidebarView.updateMacSummary(summary)
        }
    }

    private func refreshAboutThisMacView(for paneID: UUID, onLoaded: (@MainActor () -> Void)? = nil) {
        aboutMacLoadTaskByPane[paneID]?.cancel()
        let displays = SystemDiagnosticsService.captureDisplays()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let fastSnapshot = await Task.detached(priority: .userInitiated) {
                await SystemDiagnosticsService.loadFastDiagnostics(
                    displays: displays,
                    includeLoadingPackagesFlag: true
                )
            }.value
            guard !Task.isCancelled else { return }
            guard let pane = self.state.activeTab?.panes.first(where: { $0.id == paneID }),
                pane.isShowingAboutMac
            else { return }

            self.workspaceGrid.paneView(for: paneID)?.browserView.aboutThisMacView.applySnapshot(fastSnapshot)
            self.sidebarView.updateMacSummary(
                SidebarMacSummary(
                    hostName: fastSnapshot.hostName,
                    hasBattery: fastSnapshot.battery.hasBattery,
                    disk: fastSnapshot.disk,
                    memoryPressure: fastSnapshot.memory.pressureLevel,
                    battery: fastSnapshot.battery,
                    thermalState: fastSnapshot.chipThermal.thermalState
                )
            )
            onLoaded?()

            let packageReport = await Task.detached(priority: .utility) {
                await SystemDiagnosticsService.loadPackageReport()
            }.value
            guard !Task.isCancelled else { return }
            guard let activePane = self.state.activeTab?.panes.first(where: { $0.id == paneID }),
                activePane.isShowingAboutMac
            else { return }
            let updatedSoftware = SoftwareSnapshot(
                osVersionString: fastSnapshot.software.osVersionString,
                kernelVersion: fastSnapshot.software.kernelVersion,
                packageReport: packageReport,
                isLoadingPackages: false
            )
            self.workspaceGrid.paneView(for: paneID)?.browserView.aboutThisMacView.updateSoftware(updatedSoftware)
        }
        aboutMacLoadTaskByPane[paneID] = task
    }

    internal func resyncVisibleLocalPanes() {
        guard let tab = state.activeTab else { return }
        let settings = state.settings
        for pane in tab.visiblePanes {
            guard pane.activeCloudAccountID == nil,
                pane.activeServerID == nil,
                !pane.isSearching,
                pane.currentURL.isFileURL
            else { continue }
            scheduleLocalDirectoryLoad(
                for: pane.id,
                url: pane.currentURL,
                sortKey: pane.sortKey,
                ascending: pane.sortAscending,
                folderPlacement: settings.folderPlacement,
                showHidden: settings.showHiddenFiles,
                customHiddenPatterns: settings.customHiddenPatterns,
                onlyUpdateIfChanged: true,
                reloadNestedViews: true
            )
        }
    }

    public func reloadAllVisiblePanes() {
        reloadAllVisiblePanesCountForTesting += 1
        guard let tab = state.activeTab else { return }
        let settings = state.settings
        for pane in tab.visiblePanes {
            if pane.activeCloudAccountID != nil || pane.isShowingHome {
                reloadPane(pane.id)
            } else if pane.activeServerID == nil && !pane.isSearching && pane.currentURL.isFileURL {
                scheduleLocalDirectoryLoad(
                    for: pane.id,
                    url: pane.currentURL,
                    sortKey: pane.sortKey,
                    ascending: pane.sortAscending,
                    folderPlacement: settings.folderPlacement,
                    showHidden: settings.showHiddenFiles,
                    customHiddenPatterns: settings.customHiddenPatterns,
                    reloadNestedViews: true
                )
            } else {
                state.updatePane(id: pane.id) { p in
                    p.entries = FileService.sortEntries(
                        p.entries,
                        by: p.sortKey,
                        ascending: p.sortAscending,
                        folderPlacement: settings.folderPlacement
                    )
                }
            }
        }
    }

    private func reloadVisiblePanesMatching(url: URL) {
        guard let tab = state.activeTab else { return }
        if let parsed = CloudLocationURL.parse(url) {
            for pane in tab.visiblePanes {
                if pane.activeCloudAccountID == parsed.accountID,
                    (pane.cloudFolderID ?? CloudLocationURL.parse(pane.currentURL)?.remoteID) == parsed.remoteID
                {
                    reloadPane(pane.id)
                }
            }
            syncStatusBarOnly()
            return
        }
        let target = url.standardizedFileURL.path
        for pane in tab.visiblePanes {
            if let accID = pane.activeCloudAccountID {
                if target.contains("/CloudCache/\(accID.uuidString)/") {
                    reloadPane(pane.id)
                }
                continue
            }
            guard pane.currentURL.isFileURL else { continue }
            let cur = pane.currentURL.standardizedFileURL.path
            if cur == target || target.hasPrefix(cur) || cur.hasPrefix(target) {
                reloadPane(pane.id)
            }
            if pane.viewMode == .columns {
                workspaceGrid.paneView(for: pane.id)?.browserView.columnsView.reloadColumnsMatching(url: url)
            }
        }
        syncStatusBarOnly()
    }

    public func goBack(paneID: UUID? = nil) {
        let pid = paneID ?? state.activePane?.id
        guard let pid, let pane = state.activeTab?.panes.first(where: { $0.id == pid }),
            let prev = pane.backStack.last
        else { return }
        state.updatePane(id: pid) { p in
            p.forwardStack.append(p.currentURL)
            p.backStack.removeLast()
        }
        navigatePane(pid, to: prev, recordHistory: false)
    }

    public func goForward(paneID: UUID? = nil) {
        let pid = paneID ?? state.activePane?.id
        guard let pid, let pane = state.activeTab?.panes.first(where: { $0.id == pid }),
            let next = pane.forwardStack.last
        else { return }
        state.updatePane(id: pid) { p in
            p.backStack.append(p.currentURL)
            p.forwardStack.removeLast()
        }
        navigatePane(pid, to: next, recordHistory: false)
    }

    public func goUp(paneID: UUID? = nil) {
        let pid = paneID ?? state.activePane?.id
        guard let pid, let pane = state.activeTab?.panes.first(where: { $0.id == pid }) else { return }
        if let cloudID = pane.activeCloudAccountID, pane.cloudBreadcrumbs.count > 1 {
            let parentCrumb = pane.cloudBreadcrumbs[pane.cloudBreadcrumbs.count - 2]
            loadCloudDirectory(
                paneID: pid,
                accountID: cloudID,
                folderID: parentCrumb.id,
                folderName: parentCrumb.name,
                recordHistory: true
            )
            return
        }
        if let srvID = pane.activeServerID,
            let cfg = resolveServerConfig(id: srvID)
        {
            let curRemote = pane.remotePath ?? "/"
            let trimmed = curRemote == "/" ? "/" : (curRemote as NSString).deletingLastPathComponent
            let parentRemote = trimmed.isEmpty ? "/" : trimmed
            guard parentRemote != curRemote else { return }
            loadRemoteDirectory(config: cfg, path: parentRemote, into: pid)
            return
        }
        if pane.isBrowsingArchive, let parentURL = ArchiveLocationURL.parentURL(for: pane.currentURL) {
            navigatePane(pid, to: parentURL)
            return
        }
        guard pane.currentURL.isFileURL else { return }
        let parent = pane.currentURL.deletingLastPathComponent()
        guard parent.path != pane.currentURL.path else { return }
        navigatePane(pid, to: parent)
    }

    public func refresh() {
        guard let pid = state.activePane?.id else { return }
        reloadPane(pid)
        resyncVisibleLocalPanes()
        state.setStatus("已刷新", severity: .info)
    }

    public func openEntry(_ entry: FileEntry, inPane paneID: UUID, preferredApplicationURL: URL? = nil) {
        if ProjectHubLocationURL.isHubURL(entry.url) {
            navigatePane(paneID, to: entry.url)
            return
        }
        if let scheme = entry.url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            NSWorkspace.shared.open(entry.url)
            return
        }
        if let pane = state.activeTab?.panes.first(where: { $0.id == paneID }),
            let cloudID = pane.activeCloudAccountID ?? CloudLocationURL.parse(entry.url)?.accountID
        {
            openCloudEntry(entry, accountID: cloudID, inPane: paneID, preferredApplicationURL: preferredApplicationURL)
            return
        }
        if entry.isRemote {
            guard let pane = state.activeTab?.panes.first(where: { $0.id == paneID }),
                let srvID = pane.activeServerID,
                let cfg = resolveServerConfig(id: srvID)
            else { return }
            if entry.isDirectory {
                let remotePath = entry.url.path.isEmpty ? "/" : entry.url.path
                loadRemoteDirectory(config: cfg, path: remotePath, into: paneID)
            } else {
                openRemoteFilePreview(
                    entry: entry,
                    config: cfg,
                    paneID: paneID,
                    preferredApplicationURL: preferredApplicationURL
                )
            }
            return
        }
        if let parsedArchive = ArchiveLocationURL.parse(entry.url) {
            if entry.isDirectory {
                navigatePane(paneID, to: entry.url)
            } else {
                openArchiveMemberEntry(entry, parsed: parsedArchive, inPane: paneID)
            }
            return
        }
        if entry.isDirectory && !entry.isPackage {
            navigatePane(paneID, to: entry.url)
        } else if let appURL = preferredApplicationURL {
            let cfg = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([entry.url], withApplicationAt: appURL, configuration: cfg, completionHandler: nil)
        } else if !entry.isDirectory && !entry.isPackage && !entry.isRemote && entry.url.isFileURL
            && state.settings.openArchivesInline
            && ArchiveBrowseService.isSupportedArchive(entry.url)
        {
            navigatePane(paneID, to: ArchiveLocationURL.make(archiveURL: entry.url, internalPath: ""))
        } else if !entry.isDirectory && !entry.isPackage && !entry.isRemote && entry.url.isFileURL
            && openAssociatedFileInRightPanelPlugin(at: entry.url)
        {
            return
        } else {
            NSWorkspace.shared.open(entry.url)
        }
    }

    private func openMaterializedLocalFile(_ localURL: URL, preferredApplicationURL: URL? = nil) {
        let fm = FileManager.default
        if let appURL = preferredApplicationURL {
            let expandedAppPath = (appURL.path as NSString).expandingTildeInPath
            if !expandedAppPath.isEmpty && fm.fileExists(atPath: expandedAppPath) {
                let cfg = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.open(
                    [localURL],
                    withApplicationAt: URL(fileURLWithPath: expandedAppPath),
                    configuration: cfg,
                    completionHandler: nil
                )
                return
            }
        }
        let configuredEditor = state.settings.customEditorApp.trimmingCharacters(in: .whitespacesAndNewlines)
        if !configuredEditor.isEmpty {
            let expandedEditor = (configuredEditor as NSString).expandingTildeInPath
            if fm.fileExists(atPath: expandedEditor),
                QuickLaunchService.openInEditor(urls: [localURL], configuredPath: expandedEditor)
            {
                return
            }
        }
        NSWorkspace.shared.open(localURL)
    }

    private func resolvedDefaultEditorAppURL() -> URL? {
        let fm = FileManager.default
        let configuredEditor = state.settings.customEditorApp.trimmingCharacters(in: .whitespacesAndNewlines)
        if !configuredEditor.isEmpty {
            let expanded = (configuredEditor as NSString).expandingTildeInPath
            if fm.fileExists(atPath: expanded) {
                return URL(fileURLWithPath: expanded)
            }
        }
        let fallbackPath = QuickLaunchService.defaultEditorPath()
        guard fm.fileExists(atPath: fallbackPath) else { return nil }
        return URL(fileURLWithPath: fallbackPath)
    }

    private func openEntries(_ entries: [FileEntry], inPane paneID: UUID, withApplicationAt appURL: URL) {
        let files = entries.filter { !$0.isEffectiveFolder }
        guard !files.isEmpty else { return }
        var localURLs: [URL] = []
        var remoteOrCloudEntries: [FileEntry] = []
        for entry in files {
            if entry.isRemote || CloudLocationURL.parse(entry.url) != nil || !entry.url.isFileURL {
                remoteOrCloudEntries.append(entry)
            } else {
                localURLs.append(entry.url)
            }
        }
        if !localURLs.isEmpty {
            let cfg = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open(localURLs, withApplicationAt: appURL, configuration: cfg, completionHandler: nil)
        }
        for entry in remoteOrCloudEntries {
            openEntry(entry, inPane: paneID, preferredApplicationURL: appURL)
        }
    }

    public func openSelectedEntries(inPane paneID: UUID? = nil, entries overrideEntries: [FileEntry]? = nil) {
        guard let pid = paneID ?? state.activePane?.id else { return }
        let entries = overrideEntries ?? activeSelection
        guard !entries.isEmpty else { return }
        if entries.count == 1 {
            openEntry(entries[0], inPane: pid)
            return
        }

        var folderEntries: [FileEntry] = []
        var nonFolderLocalURLs: [URL] = []
        for item in entries {
            if item.isRemote || CloudLocationURL.parse(item.url) != nil || ArchiveLocationURL.isArchiveURL(item.url) {
                openEntry(item, inPane: pid)
            } else if item.isEffectiveFolder {
                folderEntries.append(item)
            } else {
                nonFolderLocalURLs.append(item.url)
            }
        }
        if !nonFolderLocalURLs.isEmpty {
            let cfg = NSWorkspace.OpenConfiguration()
            var groupedByApp: [URL: [URL]] = [:]
            var ungrouped: [URL] = []
            for url in nonFolderLocalURLs {
                if let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) {
                    groupedByApp[appURL, default: []].append(url)
                } else {
                    ungrouped.append(url)
                }
            }
            for (appURL, urls) in groupedByApp {
                NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: cfg) { _, _ in }
            }
            for url in ungrouped {
                NSWorkspace.shared.open(url)
            }
        }
        if !folderEntries.isEmpty {
            let cappedFolders = Array(folderEntries.prefix(10))
            var startNewTabIdx = 0
            if nonFolderLocalURLs.isEmpty, let firstFolder = cappedFolders.first {
                navigatePane(pid, to: firstFolder.url)
                startNewTabIdx = 1
            }
            for folder in cappedFolders.dropFirst(startNewTabIdx) {
                _ = state.addTab(url: folder.url, activate: false)
            }
            if cappedFolders.count > startNewTabIdx {
                reloadAllVisiblePanes()
                syncTabBar()
                syncWorkspace()
                syncToolbarAndStatus()
            }
        }
    }

    private func activateAndPresentMainWindowIfNeeded() {
        let isAutomatedEnv =
            ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard !isAutomatedEnv else { return }
        lastForegroundResyncAt = Date()
        if NSApp.isHidden {
            NSApp.unhide(nil)
        }
        if window?.isMiniaturized == true {
            window?.deminiaturize(nil)
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func isPlainLocalDirectoryPane(_ pane: PaneState, matchingPath path: String) -> Bool {
        pane.activeCloudAccountID == nil
            && pane.activeServerID == nil
            && pane.activeArchiveURL == nil
            && !pane.isSearching
            && pane.currentURL.isFileURL
            && pane.currentURL.standardizedFileURL.path == path
    }

    private func findTabWithActivePlainLocalPane(matchingPath path: String) -> WindowTab? {
        if let activeTab = state.activeTab,
            let activePane = activeTab.activePane,
            isPlainLocalDirectoryPane(activePane, matchingPath: path)
        {
            return activeTab
        }
        return state.tabs.first(where: { tab in
            guard let activePane = tab.activePane else { return false }
            return isPlainLocalDirectoryPane(activePane, matchingPath: path)
        })
    }

    private func findVisiblePlainLocalPane(matchingPath path: String) -> (tabID: UUID, paneID: UUID)? {
        if let activeTab = state.activeTab,
            let matchedPane = activeTab.visiblePanes.first(where: {
                isPlainLocalDirectoryPane($0, matchingPath: path)
            })
        {
            return (activeTab.id, matchedPane.id)
        }
        for tab in state.tabs {
            if let matchedPane = tab.visiblePanes.first(where: {
                isPlainLocalDirectoryPane($0, matchingPath: path)
            }) {
                return (tab.id, matchedPane.id)
            }
        }
        return nil
    }

    public func openExternalURLs(_ urls: [URL], preferCurrentPaneIfSingleLaunch: Bool = false) {
        activateAndPresentMainWindowIfNeeded()

        let fm = FileManager.default
        var folders: [URL] = []
        var seenFolders = Set<String>()
        var filesToReveal: [URL] = []
        var seenFiles = Set<String>()

        for rawURL in urls where rawURL.isFileURL {
            let std = AppDelegate.normalizeFileURL(rawURL)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: std.path, isDirectory: &isDir) {
                let rv = try? std.resourceValues(forKeys: [.isPackageKey])
                let isPackage = rv?.isPackage ?? false
                if isDir.boolValue && !isPackage {
                    if seenFolders.insert(std.path).inserted {
                        folders.append(std)
                    }
                } else {
                    if seenFiles.insert(std.path).inserted {
                        filesToReveal.append(std)
                    }
                }
            } else if (try? fm.attributesOfItem(atPath: std.path)) != nil {
                if seenFiles.insert(std.path).inserted {
                    filesToReveal.append(std)
                }
            }
        }

        for (idx, folder) in folders.enumerated() {
            if let existingTab = findTabWithActivePlainLocalPane(matchingPath: folder.path) {
                state.selectTab(id: existingTab.id)
                if let paneID = existingTab.activePane?.id {
                    reloadPane(paneID)
                }
                syncTabBar()
                syncWorkspace()
                syncToolbarAndStatus()
            } else if preferCurrentPaneIfSingleLaunch && idx == 0 && state.tabs.count == 1 {
                navigate(to: folder)
                syncTabBar()
            } else {
                _ = state.addTab(url: folder)
                reloadAllVisiblePanes()
                syncTabBar()
                syncWorkspace()
                syncToolbarAndStatus()
            }
        }

        if !filesToReveal.isEmpty {
            revealExternalURLs(filesToReveal)
        }
    }

    public func revealExternalURLs(_ urls: [URL]) {
        activateAndPresentMainWindowIfNeeded()

        let fm = FileManager.default
        var groupedByParent: [(parent: URL, items: [URL])] = []
        var groupIndexByPath: [String: Int] = [:]

        for rawURL in urls where rawURL.isFileURL {
            let std = AppDelegate.normalizeFileURL(rawURL)
            let exists = fm.fileExists(atPath: std.path) || (try? fm.attributesOfItem(atPath: std.path)) != nil
            guard exists else { continue }
            let parent = std.deletingLastPathComponent().standardizedFileURL
            if let existingIdx = groupIndexByPath[parent.path] {
                if !groupedByParent[existingIdx].items.contains(where: { $0.path == std.path }) {
                    groupedByParent[existingIdx].items.append(std)
                }
            } else {
                groupIndexByPath[parent.path] = groupedByParent.count
                groupedByParent.append((parent: parent, items: [std]))
            }
        }

        for group in groupedByParent {
            let targetPaneID: UUID?
            if let existingTab = findTabWithActivePlainLocalPane(matchingPath: group.parent.path) {
                state.selectTab(id: existingTab.id)
                targetPaneID = existingTab.activePane?.id
            } else if let matched = findVisiblePlainLocalPane(matchingPath: group.parent.path) {
                state.selectTab(id: matched.tabID)
                state.setActivePane(id: matched.paneID)
                targetPaneID = matched.paneID
            } else {
                let tab = state.addTab(url: group.parent)
                targetPaneID = tab.activePane?.id
            }
            syncTabBar()
            syncWorkspace()
            if let targetPaneID {
                reloadAndSelect(urls: group.items, inPane: targetPaneID, directory: group.parent)
            }
            syncTabBar()
            syncToolbarAndStatus()
        }
    }

    public func showPackageContents(for overrideEntry: FileEntry? = nil) {
        guard let pid = state.activePane?.id,
            let target = overrideEntry ?? activeSelection.first,
            target.isPackage,
            !target.isRemote,
            target.url.isFileURL
        else {
            return
        }
        navigatePane(pid, to: target.url)
    }

    public func showOriginal(for overrideEntry: FileEntry? = nil) {
        guard let pid = state.activePane?.id,
            let target = overrideEntry ?? activeSelection.first,
            !target.isRemote,
            let original = FileService.resolveOriginalURL(for: target.url)
        else {
            state.setStatus("未能解析原身路径", severity: .info)
            return
        }
        let parent = original.deletingLastPathComponent()
        navigatePane(pid, to: parent)
        if FileService.itemExistsAtPath(original.path) {
            let selection: Set<URL> = [original]
            state.updatePane(id: pid) { $0.selection = selection }
            workspaceGrid.paneView(for: pid)?.browserView.selectURLs(selection)
            syncWorkspace()
            syncToolbarAndStatus()
        }
    }

    public func navigateActivePane(to url: URL) {
        guard let pid = state.activePane?.id else { return }
        navigatePane(pid, to: url)
    }

    public func goHome() { navigateActivePane(to: FileManager.default.homeDirectoryForCurrentUser) }
    public func goDesktop() {
        if let u = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first {
            navigateActivePane(to: u)
        }
    }
    public func goDocuments() {
        if let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            navigateActivePane(to: u)
        }
    }
    public func goDownloads() {
        if let u = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            navigateActivePane(to: u)
        }
    }
    public func goApplications() {
        navigateActivePane(to: URL(fileURLWithPath: "/Applications"))
    }
    public func goUtilities() {
        navigateActivePane(to: URL(fileURLWithPath: "/Applications/Utilities"))
    }
    public func goComputer() {
        navigateActivePane(to: URL(fileURLWithPath: "/"))
    }
    public func goTrash() {
        navigateActivePane(to: FileService.defaultTrashURL())
    }

    public func zoomInIcons() {
        guard let pid = state.activePane?.id else { return }
        _ = workspaceGrid.paneView(for: pid)?.browserView.zoomInIcons()
        syncViewOptionsPanelIfVisible()
    }

    public func zoomOutIcons() {
        guard let pid = state.activePane?.id else { return }
        _ = workspaceGrid.paneView(for: pid)?.browserView.zoomOutIcons()
        syncViewOptionsPanelIfVisible()
    }

    public func resetIconZoom() {
        guard let pid = state.activePane?.id else { return }
        workspaceGrid.paneView(for: pid)?.browserView.resetIconZoom()
        syncViewOptionsPanelIfVisible()
    }

    @discardableResult
    public func handleMouseButtonNavigation(buttonNumber: Int) -> Bool {
        if buttonNumber == 3 {
            guard state.activePane?.canGoBack == true else { return false }
            goBack()
            return true
        }
        if buttonNumber == 4 {
            guard state.activePane?.canGoForward == true else { return false }
            goForward()
            return true
        }
        return false
    }

    @discardableResult
    public func handleSwipeNavigation(deltaX: CGFloat) -> Bool {
        if deltaX > 0 {
            guard state.activePane?.canGoBack == true else { return false }
            goBack()
            return true
        }
        if deltaX < 0 {
            guard state.activePane?.canGoForward == true else { return false }
            goForward()
            return true
        }
        return false
    }

    private func syncCutDimmingAcrossVisiblePanes() {
        guard let tab = state.activeTab else { return }
        let cutPaths = state.clipboardService.activeCutPaths
        for pane in tab.visiblePanes {
            workspaceGrid.paneView(for: pane.id)?.browserView.cutPaths = cutPaths
        }
    }

    private func activeTargetDirectory(for pane: PaneState) -> URL {
        if pane.viewMode == .columns,
            let pv = workspaceGrid.paneView(for: pane.id),
            let colDir = pv.browserView.columnsView.activeColumnDirectoryURL,
            colDir.isFileURL
        {
            return colDir
        }
        return pane.currentURL
    }

    private func reloadAndSelect(
        urls: [URL],
        inPane paneID: UUID,
        directory: URL,
        beginInlineRename: Bool = false
    ) {
        guard let pane = state.activeTab?.panes.first(where: { $0.id == paneID }) else { return }
        if pane.viewMode == .columns,
            directory.standardizedFileURL.path != pane.currentURL.standardizedFileURL.path,
            let pv = workspaceGrid.paneView(for: paneID)
        {
            let depth = pv.browserView.columnsView.activeColumnDepth
            pv.browserView.columnsView.reloadColumn(at: depth, directory: directory, selecting: urls.first)
            let updatedSelection = pv.browserView.columnsView.selectedEntries
            handleSelectionChanged(paneID: paneID, entries: updatedSelection)
            if beginInlineRename {
                activateInlineRenameOrFallback(for: urls.first, inPane: paneID)
            }
            return
        }
        let selection = Set(urls)
        let completion: (@MainActor () -> Void)?
        if beginInlineRename {
            completion = { [weak self] in
                self?.activateInlineRenameOrFallback(for: urls.first, inPane: paneID)
            }
        } else {
            completion = nil
        }
        reloadPane(paneID, selecting: selection.isEmpty ? nil : selection, onLoaded: completion)
        if !selection.isEmpty {
            state.updatePane(id: paneID) { $0.selection = selection }
            workspaceGrid.paneView(for: paneID)?.browserView.selectURLs(selection)
            syncWorkspace()
            syncToolbarAndStatus()
        }
    }

    private func supportsInlineCreationRename(in pane: PaneState) -> Bool {
        pane.activeCloudAccountID == nil
            && pane.activeServerID == nil
            && pane.currentURL.isFileURL
            && (pane.viewMode == .list || pane.viewMode == .icons || pane.viewMode == .columns)
    }

    private func activateInlineRenameOrFallback(for createdURL: URL?, inPane paneID: UUID) {
        guard let pv = workspaceGrid.paneView(for: paneID) else { return }
        pv.browserView.layoutSubtreeIfNeeded()
        if pv.browserView.startInlineRename() {
            return
        }
        guard let createdURL else { return }
        let entry = FileService.makeEntry(for: createdURL)
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard
                let newName = await self.promptTextSheet(
                    title: "重命名",
                    message: "当前名称：\(entry.name)",
                    initial: entry.name
                )
            else { return }
            self.commitInlineRename(entry: entry, to: newName, paneID: paneID)
        }
    }

    public func cycleActivePane(reverse: Bool = false) {
        state.cycleActivePane(reverse: reverse)
        workspaceGrid.activePaneView(for: state.activeTab)?.browserView.focusContentView()
    }

    public func swapDualPanes() {
        state.swapFirstTwoPanes()
    }

    public func syncFolderToOtherPane() {
        state.syncActiveFolderToOtherPane()
        reloadAllVisiblePanes()
        syncWorkspace()
        syncToolbarAndStatus()
    }

    public func canTransferSelectedToOtherPane(isMove: Bool) -> Bool {
        guard let tab = state.activeTab, tab.isMultiPane, workspaceGrid.maximizedPaneID == nil else {
            return false
        }
        let panes = tab.visiblePanes
        let activeID = tab.activePaneID
        guard let srcIdx = panes.firstIndex(where: { $0.id == activeID }),
            panes.count >= 2
        else {
            return false
        }
        let src = panes[srcIdx]
        let dst = panes[(srcIdx + 1) % panes.count]
        guard !src.selectedEntries.isEmpty, !dst.isBrowsingArchive else {
            return false
        }
        if src.isBrowsingArchive {
            if isMove { return false }
            return dst.activeServerID == nil && dst.activeCloudAccountID == nil && dst.currentURL.isFileURL
        }
        return true
    }

    public func copySelectedToOtherPane() {
        guard let tab = state.activeTab, tab.isMultiPane, workspaceGrid.maximizedPaneID == nil else { return }
        transferToOtherPane(from: tab.activePaneID, isMove: false)
    }

    public func moveSelectedToOtherPane() {
        guard let tab = state.activeTab, tab.isMultiPane, workspaceGrid.maximizedPaneID == nil else { return }
        transferToOtherPane(from: tab.activePaneID, isMove: true)
    }

    public func toggleMaximizeActivePane() {
        guard let pid = state.activePane?.id else { return }
        workspaceGrid.toggleMaximize(paneID: pid)
        syncWorkspace()
    }

    public func openQuickFilter() {
        workspaceGrid.activePaneView(for: state.activeTab)?.browserView.openQuickFilter()
    }

    // MARK: - 视图 / 排序 / 面板显隐

    public func setViewMode(_ mode: ViewMode, paneID: UUID? = nil) {
        guard let pid = paneID ?? state.activePane?.id else { return }
        var updatedPane: PaneState?
        state.updatePane(id: pid) {
            $0.viewMode = mode
            updatedPane = $0
        }
        if let pane = updatedPane,
            state.settings.rememberFolderSort,
            !pane.isSearching,
            pane.activeSmartFolderID == nil
        {
            let key = UserSettings.sortLocationKey(for: pane.currentURL)
            if state.settings.folderSortPreferences[key]?.alwaysOpenInViewMode == true {
                let targetURL = pane.currentURL
                state.updateSettings { s in
                    s.updateFolderPreference(for: targetURL) { pref in
                        pref.viewMode = mode
                        pref.alwaysOpenInViewMode = true
                    }
                }
            }
        }
        syncWorkspace()
        syncToolbarAndStatus()
    }

    private func touchFolderPreferenceLRUIfNeeded(for url: URL) {
        guard state.settings.rememberFolderSort, state.settings.hasCustomSortPreference(for: url) else { return }
        let key = UserSettings.sortLocationKey(for: url)
        guard state.settings.folderPreferenceLRUOrder.last != key else { return }
        state.updateSettings { s in
            s.touchFolderPreferenceAccess(for: url)
        }
    }

    private func persistSortPreferenceIfEnabled(for pane: PaneState) {
        guard state.settings.rememberFolderSort, !pane.isSearching, pane.activeSmartFolderID == nil else { return }
        let sortKey = pane.sortKey
        let sortAscending = pane.sortAscending
        let groupBy = pane.groupBy
        let targetURL = pane.currentURL
        state.updateSettings { s in
            s.updateFolderPreference(for: targetURL) { pref in
                pref.sortKey = sortKey
                pref.sortAscending = sortAscending
                pref.groupBy = groupBy
            }
        }
    }

    public func sortBy(_ key: SortKey, paneID: UUID? = nil) {
        guard let pid = paneID ?? state.activePane?.id else { return }
        var updatedPane: PaneState?
        state.updatePane(id: pid) { pane in
            if pane.sortKey == key {
                pane.sortAscending.toggle()
            } else {
                pane.sortKey = key
                pane.sortAscending = key.defaultAscending
            }
            pane.entries = FileService.sortEntries(
                pane.entries,
                by: pane.sortKey,
                ascending: pane.sortAscending,
                folderPlacement: state.settings.folderPlacement
            )
            updatedPane = pane
        }
        if let p = updatedPane {
            persistSortPreferenceIfEnabled(for: p)
        }
        syncWorkspace()
        syncToolbarAndStatus()
        if let p = state.activePane {
            state.setStatus("按\(p.sortKey.localizedTitle)\(p.sortAscending ? "升序" : "降序")", severity: .info)
        }
    }

    public func setSortAscending(_ ascending: Bool, paneID: UUID? = nil) {
        guard let pid = paneID ?? state.activePane?.id else { return }
        var updatedPane: PaneState?
        state.updatePane(id: pid) { pane in
            pane.sortAscending = ascending
            pane.entries = FileService.sortEntries(
                pane.entries,
                by: pane.sortKey,
                ascending: pane.sortAscending,
                folderPlacement: state.settings.folderPlacement
            )
            updatedPane = pane
        }
        if let p = updatedPane {
            persistSortPreferenceIfEnabled(for: p)
        }
        syncWorkspace()
        syncToolbarAndStatus()
        if let p = state.activePane {
            state.setStatus("按\(p.sortKey.localizedTitle)\(p.sortAscending ? "升序" : "降序")", severity: .info)
        }
    }

    public func toggleSortDirection(paneID: UUID? = nil) {
        guard let pid = paneID ?? state.activePane?.id,
            let current = state.activeTab?.panes.first(where: { $0.id == pid })
        else { return }
        setSortAscending(!current.sortAscending, paneID: pid)
    }

    public func setGroupBy(_ groupBy: GroupByKey, paneID: UUID? = nil) {
        guard let pid = paneID ?? state.activePane?.id else { return }
        var updatedPane: PaneState?
        state.updatePane(id: pid) { pane in
            pane.groupBy = groupBy
            updatedPane = pane
        }
        if let p = updatedPane {
            persistSortPreferenceIfEnabled(for: p)
        }
        syncWorkspace()
        syncToolbarAndStatus()
        state.setStatus(groupBy == .none ? "已取消分组显示" : "已按\(groupBy.localizedTitle)分组显示", severity: .info)
    }

    public func toggleGroupByKind(paneID: UUID? = nil) {
        guard let pid = paneID ?? state.activePane?.id,
            let current = state.activeTab?.panes.first(where: { $0.id == pid })
        else { return }
        setGroupBy(current.groupBy == .kind ? .none : .kind, paneID: pid)
    }

    public func setFolderPlacement(_ placement: FolderPlacement) {
        state.updateSettings { $0.folderPlacement = placement }
        reloadAllVisiblePanes()
        syncWorkspace()
        syncToolbarAndStatus()
        state.setStatus("文件夹位置：\(placement.localizedTitle)", severity: .info)
    }

    public func toggleRememberFolderSort() {
        state.updateSettings { $0.rememberFolderSort.toggle() }
        let on = state.settings.rememberFolderSort
        if on, let p = state.activePane {
            persistSortPreferenceIfEnabled(for: p)
        }
        state.setStatus(on ? "已开启按文件夹记住排序" : "已关闭按文件夹记住排序", severity: .info)
    }

    public func saveCurrentSortAsDefault() {
        guard let pane = state.activePane else { return }
        state.updateSettings { s in
            s.defaultSortKey = pane.sortKey
            s.defaultSortAscending = pane.sortAscending
            s.defaultGroupBy = pane.groupBy
        }
        state.applyGlobalSortDefaults(applyToActivePane: false)
        let grpText = pane.groupBy == .none ? "" : " · 按\(pane.groupBy.localizedTitle)分组"
        state.setStatus("已将「\(pane.sortKey.localizedTitle)\(pane.sortAscending ? "升序" : "降序")\(grpText)」设为全局默认", severity: .success)
    }

    public func resetFolderSortToDefault(paneID: UUID? = nil) {
        guard let pid = paneID ?? state.activePane?.id,
            let pane = state.activeTab?.panes.first(where: { $0.id == pid })
        else { return }
        let targetURL = pane.currentURL
        state.updateSettings { $0.clearFolderSortPreference(for: targetURL) }
        let def = state.settings.defaultSortPreference
        let defViewMode = state.settings.defaultViewMode
        state.updatePane(id: pid) { p in
            p.viewMode = defViewMode
            p.sortKey = def.sortKey
            p.sortAscending = def.sortAscending
            p.groupBy = def.groupBy
            p.entries = FileService.sortEntries(
                p.entries,
                by: p.sortKey,
                ascending: p.sortAscending,
                folderPlacement: state.settings.folderPlacement
            )
        }
        if let pv = workspaceGrid.paneView(for: pid) {
            pv.browserView.iconsView.syncIconScaleFromSettings(for: targetURL)
            pv.browserView.listView.refreshViewPreferencesFromSettings()
        }
        syncWorkspace()
        syncToolbarAndStatus()
        state.setStatus("已恢复当前目录为默认排序", severity: .info)
    }

    // MARK: - View Options Inspector (Command-J)

    public func toggleViewOptionsPanel() {
        let controller = ensureViewOptionsPanelController()
        controller.toggle(relativeTo: window, pane: state.activePane, settings: state.settings)
    }

    public func showViewOptionsPanel() {
        let controller = ensureViewOptionsPanelController()
        controller.show(relativeTo: window, pane: state.activePane, settings: state.settings)
    }

    public func hideViewOptionsPanel(restoreFocus: Bool = true) {
        viewOptionsPanelController?.close(restoreFocus: restoreFocus)
    }

    private func ensureViewOptionsPanelController() -> ViewOptionsPanelController {
        if let existing = viewOptionsPanelController {
            return existing
        }
        let controller = ViewOptionsPanelController()
        controller.onAlwaysOpenInViewModeChanged = { [weak self] alwaysOpen in
            self?.setAlwaysOpenInViewMode(alwaysOpen)
        }
        controller.onViewModeChanged = { [weak self] mode in
            self?.setViewMode(mode)
        }
        controller.onGroupByChanged = { [weak self] groupBy in
            self?.setGroupBy(groupBy)
        }
        controller.onSortKeyChanged = { [weak self] key in
            self?.setSortKeyFromViewOptions(key)
        }
        controller.onSortAscendingChanged = { [weak self] asc in
            self?.setSortAscending(asc)
        }
        controller.onIconScaleLevelChanged = { [weak self] level in
            self?.setFolderIconScaleLevel(level)
        }
        controller.onToggleListColumn = { [weak self] colID, visible in
            self?.setFolderListColumnVisible(colID, visible: visible)
        }
        controller.onCalculateAllSizesChanged = { [weak self] enabled in
            self?.setFolderCalculateAllSizes(enabled)
        }
        controller.onUseAsDefaults = { [weak self] in
            self?.applyActiveFolderViewOptionsAsDefaults()
        }
        controller.onResetFolderToDefaults = { [weak self] in
            self?.resetFolderSortToDefault()
        }
        viewOptionsPanelController = controller
        return controller
    }

    private func syncViewOptionsPanelIfVisible() {
        guard let controller = viewOptionsPanelController, controller.isVisible else { return }
        controller.sync(pane: state.activePane, settings: state.settings)
    }

    private func setSortKeyFromViewOptions(_ key: SortKey) {
        guard let pid = state.activePane?.id else { return }
        var updatedPane: PaneState?
        state.updatePane(id: pid) { pane in
            if pane.sortKey != key {
                pane.sortKey = key
                pane.sortAscending = key.defaultAscending
                pane.entries = FileService.sortEntries(
                    pane.entries,
                    by: pane.sortKey,
                    ascending: pane.sortAscending,
                    folderPlacement: state.settings.folderPlacement
                )
            }
            updatedPane = pane
        }
        if let p = updatedPane {
            persistSortPreferenceIfEnabled(for: p)
        }
        syncWorkspace()
        syncToolbarAndStatus()
    }

    public func setAlwaysOpenInViewMode(_ alwaysOpen: Bool, paneID: UUID? = nil) {
        guard let pid = paneID ?? state.activePane?.id,
            let pane = state.activeTab?.panes.first(where: { $0.id == pid }),
            !pane.isSearching,
            pane.activeSmartFolderID == nil
        else { return }
        let targetURL = pane.currentURL
        let currentMode = pane.viewMode
        state.updateSettings { s in
            s.updateFolderPreference(for: targetURL) { pref in
                pref.alwaysOpenInViewMode = alwaysOpen
                pref.viewMode = alwaysOpen ? currentMode : nil
            }
        }
        syncViewOptionsPanelIfVisible()
    }

    public func setFolderIconScaleLevel(_ level: Int, paneID: UUID? = nil) {
        guard let pid = paneID ?? state.activePane?.id,
            let pane = state.activeTab?.panes.first(where: { $0.id == pid }),
            !pane.isSearching,
            pane.activeSmartFolderID == nil
        else { return }
        let clamped = max(-2, min(4, level))
        let targetURL = pane.currentURL
        if state.settings.rememberFolderSort {
            state.updateSettings { s in
                s.updateFolderPreference(for: targetURL) { pref in
                    pref.iconScaleLevel = clamped
                }
            }
        } else {
            state.updateSettings { s in
                s.defaultIconScaleLevel = clamped
            }
        }
        if let pv = workspaceGrid.paneView(for: pid) {
            _ = pv.browserView.iconsView.setIconScaleLevel(clamped, persist: false)
        }
        syncViewOptionsPanelIfVisible()
    }

    public func setFolderListColumnVisible(_ columnID: String, visible: Bool, paneID: UUID? = nil) {
        guard columnID != "name",
            let pid = paneID ?? state.activePane?.id,
            let pane = state.activeTab?.panes.first(where: { $0.id == pid }),
            !pane.isSearching,
            pane.activeSmartFolderID == nil
        else { return }
        let targetURL = pane.currentURL
        if state.settings.rememberFolderSort {
            state.updateSettings { s in
                var cols = s.resolvedVisibleListColumns(for: targetURL)
                if !cols.contains("name") {
                    cols.insert("name", at: 0)
                }
                if visible {
                    if !cols.contains(columnID) {
                        cols.append(columnID)
                    }
                } else {
                    cols.removeAll { $0 == columnID }
                }
                s.updateFolderPreference(for: targetURL) { pref in
                    pref.visibleListColumns = cols
                }
            }
        } else {
            state.updateSettings { s in
                var cols = s.visibleListColumns
                if !cols.contains("name") {
                    cols.insert("name", at: 0)
                }
                if visible {
                    if !cols.contains(columnID) {
                        cols.append(columnID)
                    }
                } else {
                    cols.removeAll { $0 == columnID }
                }
                s.visibleListColumns = cols
            }
        }
        for visiblePane in state.activeTab?.visiblePanes ?? [] {
            workspaceGrid.paneView(for: visiblePane.id)?.browserView.listView.refreshViewPreferencesFromSettings()
        }
        syncViewOptionsPanelIfVisible()
    }

    public func setFolderCalculateAllSizes(_ enabled: Bool, paneID: UUID? = nil) {
        guard let pid = paneID ?? state.activePane?.id,
            let pane = state.activeTab?.panes.first(where: { $0.id == pid }),
            !pane.isSearching,
            pane.activeSmartFolderID == nil
        else { return }
        let targetURL = pane.currentURL
        if state.settings.rememberFolderSort {
            state.updateSettings { s in
                s.updateFolderPreference(for: targetURL) { pref in
                    pref.calculateAllFolderSizes = enabled
                }
            }
        } else {
            state.updateSettings { s in
                s.calculateAllFolderSizes = enabled
            }
        }
        for visiblePane in state.activeTab?.visiblePanes ?? [] {
            workspaceGrid.paneView(for: visiblePane.id)?.browserView.listView.refreshViewPreferencesFromSettings()
        }
        syncViewOptionsPanelIfVisible()
    }

    public func applyActiveFolderViewOptionsAsDefaults() {
        guard let pane = state.activePane, !pane.isSearching, pane.activeSmartFolderID == nil else { return }
        let targetURL = pane.currentURL
        let effectiveScale = state.settings.resolvedIconScaleLevel(for: targetURL)
        let effectiveCols = state.settings.resolvedVisibleListColumns(for: targetURL)
        let effectiveCalcSizes = state.settings.resolvedCalculateAllFolderSizes(for: targetURL)

        state.updateSettings { s in
            s.defaultViewMode = pane.viewMode
            s.defaultSortKey = pane.sortKey
            s.defaultSortAscending = pane.sortAscending
            s.defaultGroupBy = pane.groupBy
            s.defaultIconScaleLevel = effectiveScale
            s.visibleListColumns = effectiveCols
            s.calculateAllFolderSizes = effectiveCalcSizes
        }
        state.applyGlobalSortDefaults(applyToActivePane: false)
        for visiblePane in state.activeTab?.visiblePanes ?? [] {
            if let pv = workspaceGrid.paneView(for: visiblePane.id) {
                pv.browserView.iconsView.syncIconScaleFromSettings(for: visiblePane.currentURL)
                pv.browserView.listView.refreshViewPreferencesFromSettings()
            }
        }
        syncWorkspace()
        syncToolbarAndStatus()
        state.setStatus(
            GotooL10n.text("viewOptions.status.savedAsDefaults", defaultValue: "Saved current folder view options as global defaults"),
            severity: .success
        )
    }

    public func setPaneLayout(_ layout: PaneLayout) {
        state.setActiveTabLayout(layout)
        state.setStatus("窗格布局：\(layout.displayName)", severity: .info)
    }

    public func cyclePaneLayout() {
        let all = PaneLayout.allCases
        let current = state.activeTab?.layout ?? .single
        let idx = all.firstIndex(of: current) ?? 0
        let next = all[(idx + 1) % all.count]
        setPaneLayout(next)
    }

    public func toggleSidebar() {
        cancelSidebarSnapAnimation()
        sidebarVisible.toggle()
        state.updateSettings { $0.showSidebar = sidebarVisible }
        let dur = state.settings.motionSpeed.effectiveDuration
        if dur > 0 {
            NSAnimationContext.runAnimationGroup(
                { ctx in
                    ctx.duration = dur
                    sidebarView.animator().isHidden = !sidebarVisible
                },
                completionHandler: { [weak self] in
                    Task { @MainActor in
                        guard let self else { return }
                        self.window?.invalidateCursorRects(for: self.mainSplitView)
                    }
                })
        } else {
            sidebarView.isHidden = !sidebarVisible
        }
        if sidebarVisible {
            let wantCompact = state.settings.sidebarCompactRail || isAutoCompactColumnsMode
            sidebarView.setCompactRail(wantCompact)
            let targetW =
                wantCompact
                ? DesignTokens.sidebarCompactRailWidth
                : preferredExpandedSidebarWidth()
            mainSplitView.setPosition(targetW, ofDividerAt: 0)
        }
        toolbarView.setSidebarVisible(sidebarVisible)
        statusBar.setSidebarVisible(sidebarVisible)
        if !sidebarVisible {
            sidebarView.dismissCompactSearchPopoverIfNeeded()
        }
        layoutWorkspaceSwitcher()
        toolbarView.setTrafficLightsLeadingInset(effectiveToolbarLeadingInset)
        layoutRightColumn()
        syncSidebarZoomButton()
        syncWorkspace()
        syncToolbarAndStatus()
        window?.invalidateCursorRects(for: mainSplitView)
        rebuildKeyViewLoop()
    }

    private func syncSidebarWidthToOptimalIfAuto() {
        guard sidebarVisible,
            !sidebarView.isHidden,
            !mainSplitView.isSubviewCollapsed(sidebarView),
            !sidebarView.isCompactRail,
            !isCompactWindowMode,
            !isAutoCompactColumnsMode,
            !isDraggingSidebarDivider,
            !isSnappingSidebarWidth,
            !isApplyingResponsiveLayout,
            !isApplyingWorkspaceLayout,
            !hasCustomSidebarWidthOverride
        else {
            syncSidebarZoomButton()
            return
        }

        let targetW = max(DesignTokens.sidebarMinWidth, optimalSidebarFullWidth())
        guard targetW >= DesignTokens.sidebarCompactRailSwitchThreshold else {
            syncSidebarZoomButton()
            return
        }

        if abs(sidebarView.bounds.width - targetW) > 1.0 {
            isApplyingResponsiveLayout = true
            mainSplitView.setPosition(targetW, ofDividerAt: 0)
            mainSplitView.layoutSubtreeIfNeeded()
            sidebarView.setCompactRail(false)
            sidebarView.layoutSubtreeIfNeeded()
            isApplyingResponsiveLayout = false
            layoutWorkspaceSwitcher()
            toolbarView.setTrafficLightsLeadingInset(effectiveToolbarLeadingInset)
            layoutRightColumn()
            syncBarColumnSplitMetrics()
        } else {
            syncSidebarZoomButton()
        }

        if !AppState.isRunningUnitTests && abs(state.settings.sidebarWidth - Double(targetW)) > 1.0 {
            state.updateSettings { $0.sidebarWidth = Double(targetW) }
        }
    }

    public func toggleSidebarOptimalWidth() {
        cancelSidebarSnapAnimation()
        hasCustomSidebarWidthOverride = false
        let idealFull = optimalSidebarFullWidth()
        let canExpandToFull = idealFull >= DesignTokens.sidebarCompactRailSwitchThreshold

        let targetW: CGFloat
        if !sidebarVisible {
            sidebarVisible = true
            state.updateSettings { $0.showSidebar = true }
            sidebarView.isHidden = false
            toolbarView.setSidebarVisible(true)
            statusBar.setSidebarVisible(true)
            targetW = canExpandToFull ? idealFull : DesignTokens.sidebarCompactRailWidth
        } else if sidebarView.isCompactRail || abs(sidebarView.bounds.width - idealFull) > 8 {
            targetW = canExpandToFull ? idealFull : DesignTokens.sidebarCompactRailWidth
        } else {
            targetW = DesignTokens.sidebarCompactRailWidth
        }

        let targetCompact = targetW < DesignTokens.sidebarCompactRailSwitchThreshold
        isApplyingResponsiveLayout = true
        mainSplitView.setPosition(targetW, ofDividerAt: 0)
        mainSplitView.layoutSubtreeIfNeeded()
        sidebarView.setCompactRail(targetCompact)
        sidebarView.layoutSubtreeIfNeeded()
        isApplyingResponsiveLayout = false

        state.updateSettings { s in
            if !isAutoCompactColumnsMode {
                s.sidebarCompactRail = targetCompact
            }
            if !isCompactWindowMode && !isAutoCompactColumnsMode && !targetCompact && targetW >= DesignTokens.sidebarMinWidth {
                s.sidebarWidth = Double(targetW)
            }
        }

        layoutWorkspaceSwitcher()
        toolbarView.setTrafficLightsLeadingInset(effectiveToolbarLeadingInset)
        layoutRightColumn()
        syncSidebarZoomButton()
        syncWorkspace()
        if !isApplyingWorkspaceLayout {
            syncWorkspaceSwitcher()
        }
        syncToolbarAndStatus()
    }

    public func togglePreview() {
        rightPanelAutoOpenedFromFileSelection = false
        if previewVisible && (rightPanelMode == .terminal || rightPanelMode == .plugin) {
            let wasTerminal = (rightPanelMode == .terminal)
            rightPanelMode = .preview
            rightPanelContainer.setMode(.preview, notify: false)
            restoreFocusFromHiddenRightPanelIfNeeded(onlyIfInTerminal: wasTerminal)
            syncWorkspace()
            syncToolbarAndStatus()
            return
        }
        let nextVisible = !previewVisible
        if nextVisible {
            rightPanelMode = .preview
            rightPanelContainer.setMode(.preview, notify: false)
        }
        setRightPanelVisible(nextVisible)
    }

    public func toggleRightPlugin() {
        rightPanelAutoOpenedFromFileSelection = false
        if PluginManager.shared.reloadGeneration == 0 {
            Task { @MainActor [weak self] in
                await PluginManager.shared.ensureLoadedAsync()
                guard let self, PluginManager.shared.reloadGeneration > 0 else { return }
                self.toggleRightPlugin()
            }
            return
        }
        let enabled = PluginManager.shared.enabledRightPanelPlugins
        guard !enabled.isEmpty else {
            state.setStatus("当前暂无已启用的右栏插件，可在「偏好设置 → 插件与社区」开启", severity: .info)
            return
        }
        if previewVisible && rightPanelMode == .plugin {
            setRightPanelVisible(false)
            return
        }
        let targetID =
            state.settings.pluginSystem.activeRightPanelPluginID.flatMap { savedID in
                enabled.contains(where: { $0.id == savedID }) ? savedID : nil
            } ?? enabled[0].id
        openRightPanelPlugin(id: targetID)
    }

    public func openRightPanelPlugin(id pluginID: String) {
        rightPanelAutoOpenedFromFileSelection = false
        if PluginManager.shared.reloadGeneration == 0 {
            Task { @MainActor [weak self] in
                await PluginManager.shared.ensureLoadedAsync()
                guard let self, PluginManager.shared.reloadGeneration > 0 else { return }
                self.openRightPanelPlugin(id: pluginID)
            }
            return
        }
        let enabled = PluginManager.shared.enabledRightPanelPlugins
        rightPanelContainer.syncPlugins(
            enabled,
            pluginSystemSettings: state.settings.pluginSystem,
            preferredPluginID: pluginID,
            notifyOnFallback: false
        )
        guard let plugin = enabled.first(where: { $0.id == pluginID }) else {
            state.setStatus("未找到已启用的右栏插件：\(pluginID)", severity: .info)
            return
        }
        rightPanelMode = .plugin
        state.markPluginRemindersSeen()
        if state.settings.pluginSystem.activeRightPanelPluginID != plugin.id {
            state.updateSettings { $0.pluginSystem.activeRightPanelPluginID = plugin.id }
        }
        _ = rightPanelContainer.showPlugin(id: plugin.id, notify: false)
        let preferredWidth = plugin.manifest.widget?.preferredMinWidth.map { max(DesignTokens.previewMinWidth, CGFloat($0)) }
        setRightPanelVisible(true, preferredMinWidth: preferredWidth)
        rightPanelContainer.activePluginWebViewHost?.focusWebView()
    }

    public func reloadAllPlugins() {
        guard !rightPanelContainer.hasDirtyPluginHosts else {
            guard !isConfirmingTerminalClose else { return }
            isConfirmingTerminalClose = true
            pendingCloseConfirmationTaskForTesting = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    self.isConfirmingTerminalClose = false
                    self.pendingCloseConfirmationTaskForTesting = nil
                }
                let resolved = await self.resolveDirtyPluginEditsBeforeCloseOrQuit(
                    terminatingApp: false,
                    promptTitle: "重载插件前是否保存未保存的更改？"
                )
                guard !Task.isCancelled && resolved else { return }
                await PluginManager.shared.reloadAllAsync()
                let count = PluginManager.shared.enabledPlugins.count
                self.state.setStatus("已重载插件（当前已启用 \(count) 个）", severity: .info)
            }
            return
        }
        Task { @MainActor [weak self] in
            await PluginManager.shared.reloadAllAsync()
            guard let self else { return }
            let count = PluginManager.shared.enabledPlugins.count
            self.state.setStatus("已重载插件（当前已启用 \(count) 个）", severity: .info)
        }
    }

    @discardableResult
    private func openAssociatedFileInRightPanelPlugin(at fileURL: URL) -> Bool {
        if PluginManager.shared.reloadGeneration == 0 {
            Task { @MainActor in
                await PluginManager.shared.ensureLoadedAsync()
            }
        }
        guard let matchedPlugin = PluginManager.shared.pluginForFile(at: fileURL, requireAutoOpen: false) else {
            return false
        }
        let enabled = PluginManager.shared.enabledRightPanelPlugins
        guard enabled.contains(where: { $0.id == matchedPlugin.id }) else {
            return false
        }
        if !rightPanelContainer.pluginTabs.contains(where: { $0.id == matchedPlugin.id }) {
            rightPanelContainer.syncPlugins(
                enabled,
                pluginSystemSettings: state.settings.pluginSystem,
                preferredPluginID: matchedPlugin.id,
                notifyOnFallback: false
            )
        }
        guard rightPanelContainer.pluginTabs.contains(where: { $0.id == matchedPlugin.id }) else {
            return false
        }
        cancelPendingFileAssociationLoad()
        let token = fileAssociationLoadToken
        openRightPanelPlugin(id: matchedPlugin.id)
        let pluginID = matchedPlugin.id
        let customLoader = fileAssociationLoaderForTesting
        fileAssociationLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.rightPanelContainer.openFileInPluginAsync(
                at: fileURL,
                pluginID: pluginID,
                loader: customLoader
            )
            if self.fileAssociationLoadToken == token {
                self.fileAssociationLoadTask = nil
            }
        }
        return true
    }

    private func syncPluginRuntimeState() {
        let enabled = PluginManager.shared.enabledRightPanelPlugins
        let pluginSettings = state.settings.pluginSystem
        let previousMode = rightPanelMode
        rightPanelContainer.syncPlugins(
            enabled,
            pluginSystemSettings: pluginSettings,
            preferredPluginID: pluginSettings.activeRightPanelPluginID,
            notifyOnFallback: false
        )
        rightPanelMode = rightPanelContainer.mode
        if rightPanelMode == .plugin,
            let activeID = rightPanelContainer.activePluginID,
            pluginSettings.activeRightPanelPluginID != activeID
        {
            state.updateSettings { $0.pluginSystem.activeRightPanelPluginID = activeID }
        }
        if previousMode == .plugin && rightPanelMode == .preview {
            rightPanelAutoOpenedFromFileSelection = false
            restoreFocusFromHiddenRightPanelIfNeeded(onlyIfInTerminal: false)
        }
        if rightPanelMode != previousMode {
            syncPreviewPanel()
        }
        if hasBootstrapped || rightPanelMode != previousMode {
            syncToolbarAndStatus()
        }
    }

    // MARK: - PluginHostContext

    public func activeLocalDirectory() -> URL? {
        activeLocalDirectoryForTerminal(override: nil)
    }

    public func activeSelectedEntries() -> [FileEntry] {
        activeSelection
    }

    public func chooseFolder(defaultDirectory: URL?, title: String?) async -> URL? {
        let panel = NSOpenPanel()
        panel.title = title ?? "选择保存文件夹"
        panel.prompt = "选择"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL =
            defaultDirectory
            ?? activeLocalDirectory()
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard let url = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: window) else { return nil }
        return url.standardizedFileURL
    }

    public func revealFileInMiddlePane(at fileURL: URL) {
        guard fileURL.isFileURL else { return }
        let stdFile = fileURL.standardizedFileURL
        let parentDir = stdFile.deletingLastPathComponent().standardizedFileURL

        if rightPanelMode == .plugin {
            suppressFileAutoOpenForRevealCanonicalPath = PrivacyGuard.canonicalFileURL(stdFile)?.path ?? stdFile.path
        }

        if state.tabs.isEmpty {
            _ = state.addTab(url: parentDir)
        }
        guard let pane = state.activePane else { return }

        let paneIsPlainLocal =
            pane.activeCloudAccountID == nil
            && pane.activeServerID == nil
            && pane.activeArchiveURL == nil
            && !pane.isSearching
            && pane.currentURL.isFileURL

        let paneStdPath = pane.currentURL.standardizedFileURL.path
        let paneResolvedPath = pane.currentURL.resolvingSymlinksInPath().path
        let parentStdPath = parentDir.path
        let parentResolvedPath = parentDir.resolvingSymlinksInPath().path

        if paneIsPlainLocal && (paneStdPath == parentStdPath || paneResolvedPath == parentResolvedPath) {
            let anchoredTarget = pane.currentURL.standardizedFileURL
                .appendingPathComponent(stdFile.lastPathComponent)
                .standardizedFileURL
            reloadPane(pane.id, selecting: [anchoredTarget])
        } else {
            navigatePane(
                pane.id,
                to: parentDir,
                recordHistory: true,
                propagateSync: false,
                fromSync: false,
                selecting: [stdFile]
            )
        }
    }

    public func showStatus(message: String, severity: StatusSeverity) {
        state.setStatus(message, severity: severity)
    }

    public func writeClipboardText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    public var isShowingRightPanelPlugin: Bool {
        previewVisible && rightPanelMode == .plugin
    }

    public func notifyPluginReminder(
        pluginID: String,
        pluginName: String,
        title: String,
        body: String,
        revealURL: URL?,
        urgent: Bool
    ) -> PluginReminderDeliveryResult {
        NotificationService.shared.notifyPluginReminder(
            pluginID: pluginID,
            pluginName: pluginName,
            title: title,
            body: body,
            revealURL: revealURL,
            urgent: urgent
        )
    }

    public func pluginReminderPolicy() -> PluginReminderPolicySnapshot {
        NotificationService.shared.pluginReminderPolicy()
    }

    internal func setRightPanelVisible(_ visible: Bool, preferredMinWidth: CGFloat? = nil, forceCompactMin: Bool? = nil) {
        previewVisible = visible
        if !visible {
            rightPanelAutoOpenedFromFileSelection = false
            previewPanel.setPanelActive(false)
        }
        state.updateSettings { $0.showPreview = visible }
        isApplyingRightPanelLayout = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if visible {
            rightPanelContainer.isHidden = false
            rightPanelContainer.setContainerVisible(true)
            let divT = contentSplitView.dividerThickness
            let totalW = contentSplitView.bounds.width
            let clampedW = resolvedTargetRightPanelWidth(preferredMinWidth: preferredMinWidth, forceCompact: forceCompactMin)
            let centerW = max(effectiveCenterMinWidth, totalW - divT - clampedW)
            if totalW > divT, contentSplitView.isSubviewCollapsed(rightPanelContainer) || rightPanelContainer.frame.width <= 0 {
                workspaceContainer.frame = NSRect(x: 0, y: 0, width: max(0, centerW), height: contentSplitView.bounds.height)
                rightPanelContainer.frame = NSRect(
                    x: max(0, centerW) + divT,
                    y: 0,
                    width: max(0, totalW - divT - max(0, centerW)),
                    height: contentSplitView.bounds.height
                )
                contentSplitView.adjustSubviews()
            }
            contentSplitView.setPosition(centerW, ofDividerAt: 0)
        } else {
            rightPanelContainer.isHidden = true
            rightPanelContainer.setContainerVisible(false)
            contentSplitView.adjustSubviews()
        }
        syncWorkspace()
        contentSplitView.layoutSubtreeIfNeeded()
        workspaceGrid.layoutSubtreeIfNeeded()
        if visible {
            rightPanelContainer.layoutSubtreeIfNeeded()
        }
        CATransaction.commit()
        isApplyingRightPanelLayout = false
        syncBarColumnSplitMetrics()
        if !visible {
            restoreFocusFromHiddenRightPanelIfNeeded(onlyIfInTerminal: false)
        }
        syncToolbarAndStatus()
        rebuildKeyViewLoop()
    }

    @discardableResult
    public func focusActivePaneFromSidebar() -> Bool {
        guard let activePV = workspaceGrid.activePaneView(for: state.activeTab) else { return false }
        activePV.browserView.focusContentView(selectFirstIfEmpty: true)
        sidebarView.refreshFocusAppearance()
        workspaceGrid.refreshWindowFocusState()
        return true
    }

    @discardableResult
    public func focusSidebarFromActivePane() -> Bool {
        guard sidebarVisible,
            !sidebarView.isHidden,
            !mainSplitView.isSubviewCollapsed(sidebarView)
        else {
            return false
        }
        let focused = sidebarView.focusOutline()
        workspaceGrid.refreshWindowFocusState()
        return focused
    }

    @discardableResult
    public func focusActiveFileBrowserPane() -> Bool {
        guard let activeID = state.activePane?.id,
            let paneView = workspaceGrid.paneView(for: activeID)
        else {
            return false
        }
        paneView.browserView.focusContentView()
        workspaceGrid.refreshWindowFocusState()
        return true
    }

    @discardableResult
    public func exitTerminalFocusToActivePane() -> Bool {
        guard previewVisible && rightPanelMode == .terminal else { return false }
        if !focusActiveFileBrowserPane() {
            window?.makeFirstResponder(nil)
            return false
        }
        return true
    }

    public var isRightTerminalVisibleForTesting: Bool {
        previewVisible && rightPanelMode == .terminal && !rightPanelContainer.isHidden
    }

    private func restoreFocusFromHiddenRightPanelIfNeeded(onlyIfInTerminal: Bool) {
        guard let responderView = window?.firstResponder as? NSView else { return }
        let container: NSView = onlyIfInTerminal ? terminalPanel : rightPanelContainer
        guard responderView === container || responderView.isDescendant(of: container) else { return }
        if !focusActiveFileBrowserPane() {
            window?.makeFirstResponder(nil)
        }
    }

    private var isTextInputOrEditorFocused: Bool {
        guard let responder = window?.firstResponder else { return false }
        if responder is NSTextView || responder is NSTextField || responder is TerminalCanvasView {
            return true
        }
        if let responderView = responder as? NSView {
            if previewVisible && rightPanelMode == .terminal
                && (responderView === terminalPanel || responderView.isDescendant(of: terminalPanel))
            {
                return true
            }
            if previewVisible && rightPanelMode == .plugin
                && (responderView === rightPanelContainer || responderView.isDescendant(of: rightPanelContainer))
            {
                return true
            }
            if isResponderInCompositeSearchRegion(responder) {
                return true
            }
        }
        return false
    }

    func handleWindowKeyDownIntercept(_ event: NSEvent) -> Bool {
        guard window?.attachedSheet == nil else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()

        let isTerminalFocus: Bool = {
            guard previewVisible && rightPanelMode == .terminal,
                let responder = window?.firstResponder as? NSView
            else { return false }
            return responder === terminalPanel || responder.isDescendant(of: terminalPanel)
        }()

        // WCAG 2.1.2 / G21：在终端内按下当前生效的 cyclePane 快捷键时，将焦点迁回活动文件窗格且保持终端面板可见。
        if isTerminalFocus && !terminalPanel.canvasView.hasMarkedText() && state.binding(for: .cyclePane).matches(event: event) {
            if !event.isARepeat {
                exitTerminalFocusToActivePane()
            }
            return true
        }

        if mods.isEmpty && event.keyCode == 53 && !event.isARepeat
            && isResponderInCompositeSearchRegion(window?.firstResponder)
        {
            if sidebarView.hasActiveSearchMarkedText {
                return false
            }
            exitSearch()
            return true
        }

        let isNonCommandShortcut = !mods.contains(.command)
        let isNonASCIIGraveKey = (event.keyCode == 50 && chars != "`" && chars != "~")
        guard isNonCommandShortcut || isNonASCIIGraveKey else { return false }

        if previewVisible && rightPanelMode == .terminal && !terminalPanel.completionPopup.isHidden && terminalPanel.completionPopup.mode == .historySearch {
            if mods == [.control] && chars == "r" {
                if !event.isARepeat {
                    terminalPanel.completionPopup.toggleScopeFromKeyboard()
                }
                return true
            }
        }

        if isTerminalFocus && terminalPanel.activeSessionCount >= 2 && event.keyCode == 48 && (mods == [.control] || mods == [.control, .shift]) {
            if !event.isARepeat {
                if mods.contains(.shift) {
                    terminalPanel.selectPreviousSession()
                } else {
                    terminalPanel.selectNextSession()
                }
            }
            return true
        }

        if canCloseEmbeddedTerminalTab && state.binding(for: .closeTerminalSession).matches(event: event) {
            if !event.isARepeat {
                closeCurrentEmbeddedTerminalTab()
            }
            return true
        }

        if state.binding(for: .openTerminal).matches(event: event) {
            if !event.isARepeat {
                invokeTerminalInCurrentFolder(toggleIfAlreadyActive: true)
            }
            return true
        }
        if state.binding(for: .toggleRightTerminal).matches(event: event) {
            if !event.isARepeat {
                toggleRightTerminal()
            }
            return true
        }
        if state.binding(for: .newTerminalSession).matches(event: event) {
            if !event.isARepeat {
                openNewEmbeddedTerminalTab()
            }
            return true
        }
        if state.binding(for: .sshQuickConnect).matches(event: event) {
            if !event.isARepeat {
                showSSHQuickConnectDialog()
            }
            return true
        }

        if state.activeTab?.isMultiPane == true,
            workspaceGrid.maximizedPaneID == nil,
            !isTerminalFocus,
            !isTextInputOrEditorFocused
        {
            if state.binding(for: .copyToOtherPane).matches(event: event) {
                if !event.isARepeat {
                    copySelectedToOtherPane()
                }
                return true
            }
            if state.binding(for: .moveToOtherPane).matches(event: event) {
                if !event.isARepeat {
                    moveSelectedToOtherPane()
                }
                return true
            }
        }
        return false
    }

    private func handleTerminalPerformKeyEquivalent(_ event: NSEvent) -> Bool {
        guard previewVisible && rightPanelMode == .terminal else { return false }
        if let responder = window?.firstResponder as? NSView,
            responder === terminalPanel || responder.isDescendant(of: terminalPanel),
            !terminalPanel.canvasView.hasMarkedText(),
            state.binding(for: .cyclePane).matches(event: event)
        {
            if !event.isARepeat {
                exitTerminalFocusToActivePane()
            }
            return true
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if terminalPanel.activeSessionCount >= 2,
            event.keyCode == 48,
            mods == [.control] || mods == [.control, .shift]
        {
            if !event.isARepeat {
                if mods.contains(.shift) {
                    terminalPanel.selectPreviousSession()
                } else {
                    terminalPanel.selectNextSession()
                }
            }
            return true
        }
        if state.binding(for: .newTerminalSession).matches(event: event) {
            if !event.isARepeat {
                openNewEmbeddedTerminalTab()
            }
            return true
        }
        if canCloseEmbeddedTerminalTab && state.binding(for: .closeTerminalSession).matches(event: event) {
            if !event.isARepeat {
                closeCurrentEmbeddedTerminalTab()
            }
            return true
        }
        return false
    }

    public func toggleStashShelf() {
        let next = !stashVisible
        stashOpenedByAutoDetect = false
        stashShelf.cancelAutoHideCountdown()
        if next {
            state.touchStashInteraction()
        }
        setStashVisible(next)
    }

    public func showStashShelf() {
        stashOpenedByAutoDetect = false
        stashShelf.cancelAutoHideCountdown()
        state.touchStashInteraction()
        setStashVisible(true)
    }

    private func setStashVisible(_ visible: Bool) {
        if !visible {
            stashOpenedByAutoDetect = false
            stashShelf.cancelAutoHideCountdown()
            stashSmartClassifyRequestGeneration += 1
            stashShelf.dismissAllHoverPanels()
        }
        stashVisible = visible
        layoutWindowSubtree()
        if visible {
            stashShelf.layoutSubtreeIfNeeded()
            stashShelf.refreshHoverTrackingAfterReveal()
        }
        syncToolbarAndStatus()
        rebuildKeyViewLoop()
    }

    // MARK: - 搜索

    private var isSearchInputFocused: Bool {
        sidebarView.isSearchFocused || statusBar.isSearchFocused
    }

    private func syncSearchUI(query: String, scope: SearchScope? = nil) {
        sidebarView.setSearchQueryText(query, scope: scope)
        statusBar.setSearchQueryText(query, scope: scope)
    }

    private func resignAllSearchFocus() {
        sidebarView.resignSearchFocusIfNeeded()
        statusBar.resignSearchFocusIfNeeded()
    }

    private func handleSearchFocusChanged(_ focused: Bool) {
        if focused {
            pendingCompositeSearchFocusCheck = false
            guard let pid = state.activePane?.id else { return }
            state.updatePane(id: pid) { p in
                p.isSearchFilterBarVisible = true
            }
            syncWorkspace()
            rebuildKeyViewLoop()
        } else {
            scheduleCompositeSearchFocusCheck()
        }
    }

    private func handleWindowFirstResponderChanged(_ responder: NSResponder?) {
        if isResponderInCompositeSearchRegion(responder) {
            pendingCompositeSearchFocusCheck = false
            return
        }
        evaluateCompositeSearchFocusRegion()
    }

    private func scheduleCompositeSearchFocusCheck() {
        pendingCompositeSearchFocusCheck = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingCompositeSearchFocusCheck else { return }
            self.evaluateCompositeSearchFocusRegion()
        }
    }

    internal func evaluateCompositeSearchFocusRegion() {
        pendingCompositeSearchFocusCheck = false
        if isResponderInCompositeSearchRegion(window?.firstResponder) {
            return
        }
        sidebarView.collapseEmptyInlineSearchIfNeeded()
        dismissInactiveSearchFilterBarsIfNeeded()
    }

    internal func isResponderInCompositeSearchRegion(_ responder: NSResponder?) -> Bool {
        if sidebarView.isResponderInsideSearchContainer(responder) {
            return true
        }
        if let activeID = state.activePane?.id,
            let filterBar = workspaceGrid.paneView(for: activeID)?.browserView.searchFilterBar,
            !filterBar.isHidden
        {
            if filterBar.isAddFilterMenuOpen {
                return true
            }
            if let view = responder as? NSView,
                view === filterBar || view.isDescendant(of: filterBar)
            {
                return true
            }
        }
        return false
    }

    private func handleSearchScopeChangedFromBar(_ scope: SearchScope) {
        guard let pane = state.activePane else { return }
        let pid = pane.id
        let normalizedScope = pane.searchBackend.normalizedScope(scope)
        let currentQuery = pane.searchQuery
        state.updatePane(id: pid) { p in
            p.searchScope = normalizedScope
            p.isSearchFilterBarVisible = true
        }
        syncSearchUI(query: currentQuery, scope: normalizedScope)
        if !currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            performSearch(query: currentQuery, scope: normalizedScope, paneID: pid)
        } else {
            syncWorkspace()
            syncToolbarAndStatus()
        }
    }

    private func handleSearchMatchContentChangedFromBar(_ matchContent: Bool) {
        guard let pane = state.activePane else { return }
        let pid = pane.id
        let currentQuery = pane.searchQuery
        let scope = pane.searchScope
        let hasQuery = !currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let keepVisible =
            matchContent
            || hasQuery
            || (pane.activeSmartFolderID != nil)
            || isSearchInputFocused
            || isResponderInCompositeSearchRegion(window?.firstResponder)
        state.updatePane(id: pid) { p in
            p.searchMatchContent = matchContent
            p.isSearchFilterBarVisible = keepVisible
        }
        if hasQuery {
            performSearch(query: currentQuery, scope: scope, matchContent: matchContent, paneID: pid)
        } else {
            syncWorkspace()
            syncToolbarAndStatus()
        }
    }

    public func focusSearchField() {
        if sidebarVisible && !sidebarView.isHidden && !mainSplitView.isSubviewCollapsed(sidebarView) {
            sidebarView.focusSearch()
        } else {
            statusBar.focusSearch()
        }
    }
    public func focusPathEditor() {
        statusBar.beginPathEditing()
    }

    public override func cancelOperation(_ sender: Any?) {
        if let pane = state.activePane,
            pane.isSearching || pane.isSearchFilterBarVisible || pane.activeSmartFolderID != nil || sidebarView.isInlineSearchExpanded
        {
            exitSearch(paneID: pane.id)
            return
        }
        super.cancelOperation(sender)
    }

    private static func hasActiveSearchUIState(_ pane: PaneState) -> Bool {
        pane.isSearching
            || !pane.searchQuery.isEmpty
            || pane.searchMatchContent
            || pane.isSearchFilterBarVisible
            || pane.activeSmartFolderID != nil
    }

    private func clearToolbarSearchIfNeeded(for paneID: UUID, hadSearchState: Bool) {
        guard hadSearchState, paneID == state.activePane?.id else { return }
        resignAllSearchFocus()
        syncSearchUI(query: "")
    }

    private func isInteractingWithSearchFilterBar(paneID: UUID) -> Bool {
        guard let window,
            let filterBar = workspaceGrid.paneView(for: paneID)?.browserView.searchFilterBar,
            !filterBar.isHidden
        else { return false }
        if filterBar.isAddFilterMenuOpen {
            return true
        }
        if let responder = window.firstResponder as? NSView,
            responder === filterBar || responder.isDescendant(of: filterBar)
        {
            return true
        }
        return false
    }

    internal func dismissInactiveSearchFilterBarsIfNeeded() {
        var changed = false
        for tab in state.tabs {
            for pane in tab.panes where pane.isSearchFilterBarVisible {
                if pane.isSearching
                    || !pane.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || pane.activeSmartFolderID != nil
                    || pane.searchMatchContent
                {
                    continue
                }
                if (pane.id == state.activePane?.id && (isSearchInputFocused || isResponderInCompositeSearchRegion(window?.firstResponder)))
                    || isInteractingWithSearchFilterBar(paneID: pane.id)
                {
                    continue
                }
                state.updatePane(id: pane.id) { $0.isSearchFilterBarVisible = false }
                changed = true
            }
        }
        if changed {
            syncWorkspace()
            rebuildKeyViewLoop()
        }
    }

    public func exitSearch(paneID: UUID? = nil) {
        let targetID = paneID ?? state.activePane?.id
        guard let pid = targetID else { return }
        let wasInCompositeSearch = isResponderInCompositeSearchRegion(window?.firstResponder)
        pendingCompositeSearchFocusCheck = false
        spotlightSession.stop()
        directorySearchCancellation?.cancel()
        directorySearchToken = UUID()
        statusBar.clearInlineAction()
        state.updatePane(id: pid) { p in
            p.resetSearchState()
            p.loadState = .idle
        }
        if pid == state.activePane?.id {
            resignAllSearchFocus()
            syncSearchUI(query: "")
        }
        syncTabBar()
        syncWorkspace()
        syncToolbarAndStatus()
        reloadPane(pid, selecting: nil, forceReloadArchive: false, preserveSearchUIState: true)
        rebuildKeyViewLoop()
        if wasInCompositeSearch
            || window?.firstResponder == nil
            || window?.firstResponder === window
            || (window?.firstResponder as? NSView)?.isHiddenOrHasHiddenAncestor == true
        {
            restoreActivePaneFirstResponder()
        }
    }

    private enum SearchPaginationDefaults {
        static let localInitialLimit = 400
        static let localMaxLimit = 2_000
        static let localInitialDepth = 5
        static let localMaxDepth = 11

        static let remoteInitialLimit = 300
        static let remoteMaxLimit = 1_000
        static let remoteInitialDepth = 4
        static let remoteMaxDepth = 10

        static let spotlightInitialLimit = 300
        static let spotlightMaxLimit = 2_000
    }

    private func applySearchResultStatus(
        prefix: String,
        displayedCount: Int,
        page: SearchResultPage,
        currentLimit: Int,
        maxLimit: Int,
        currentDepth: Int? = nil,
        maxDepth: Int? = nil,
        onLoadMore: @escaping (Int, Int?) -> Void
    ) {
        guard page.isTruncated else {
            statusBar.clearInlineAction()
            state.setStatus("\(prefix)命中 \(displayedCount) 项", severity: .info)
            return
        }

        let nextLimit = page.reachedLimit ? min(currentLimit * 2, maxLimit) : currentLimit
        let nextDepth: Int? = {
            guard let currentDepth, let maxDepth else { return nil }
            return page.reachedDepthLimit ? min(currentDepth + 2, maxDepth) : currentDepth
        }()
        let canExpandLimit = nextLimit > currentLimit
        let canExpandDepth = (nextDepth ?? 0) > (currentDepth ?? 0)
        let canLoadMore = canExpandLimit || canExpandDepth

        let statusMessage: String
        if let total = page.totalAvailableCount, total > displayedCount {
            let suffix = canLoadMore ? "（结果已截断）" : "（已达最大显示上限）"
            statusMessage = "\(prefix)显示前 \(displayedCount) / 共 \(total) 项\(suffix)"
        } else if page.reachedLimit && page.reachedDepthLimit {
            let suffix = canLoadMore ? "（已达数量与深度上限）" : "（已达最大搜索上限）"
            statusMessage = "\(prefix)显示前 \(displayedCount) 项\(suffix)"
        } else if page.reachedLimit {
            let suffix = canLoadMore ? "（已达数量上限）" : "（已达最大显示上限）"
            statusMessage = "\(prefix)显示前 \(displayedCount) 项\(suffix)"
        } else if let currentDepth {
            let suffix = canLoadMore ? "（已达目录深度上限 \(currentDepth)）" : "（已达最大目录深度上限）"
            statusMessage = "\(prefix)命中 \(displayedCount) 项\(suffix)"
        } else {
            let suffix = canLoadMore ? "（结果已截断）" : "（已达最大显示上限）"
            statusMessage = "\(prefix)显示前 \(displayedCount) 项\(suffix)"
        }

        state.setStatus(statusMessage, severity: .info)
        if canLoadMore {
            statusBar.setInlineAction(title: "加载更多", tooltip: "扩大搜索上限并加载更多结果") {
                onLoadMore(nextLimit, nextDepth)
            }
        } else {
            statusBar.clearInlineAction()
        }
    }

    private func resolvedLocalSearchRootURL(for pane: PaneState) -> URL {
        if pane.currentURL.isFileURL {
            return pane.currentURL
        }
        return pane.backStack.last(where: \.isFileURL) ?? FileManager.default.homeDirectoryForCurrentUser
    }

    public func performSearch(
        query: String,
        scope: SearchScope,
        matchContent: Bool? = nil,
        smartFolder: SmartFolder? = nil,
        ruleGroup: SearchRuleGroup? = nil,
        paneID: UUID? = nil,
        limitOverride: Int? = nil,
        maxDepthOverride: Int? = nil
    ) {
        let targetPane: PaneState?
        if let paneID {
            targetPane = state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })
        } else {
            targetPane = state.activePane
        }
        guard let pane = targetPane else { return }
        let pid = pane.id
        let effectiveRuleGroup = ruleGroup ?? smartFolder?.ruleGroup
        let rawTrimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed: SearchQuery
        if let effectiveRuleGroup {
            parsed = SearchQuery(ruleGroup: effectiveRuleGroup, rawQuery: rawTrimmed.isEmpty ? nil : rawTrimmed)
        } else {
            parsed = SearchQuery(rawQuery: rawTrimmed)
        }
        let trimmed = rawTrimmed.isEmpty ? parsed.serializedQueryString() : rawTrimmed
        let effectiveScope = pane.searchBackend.normalizedScope(scope)
        let effectiveMatchContent = matchContent ?? pane.searchMatchContent

        if trimmed.isEmpty && parsed.isEmpty {
            let keepFilterBar = (pid == state.activePane?.id && isSearchInputFocused) || effectiveMatchContent
            spotlightSession.stop()
            directorySearchCancellation?.cancel()
            directorySearchToken = UUID()
            statusBar.clearInlineAction()
            state.updatePane(id: pid) { p in
                p.isSearching = false
                p.searchQuery = ""
                p.searchScope = effectiveScope
                p.searchSnippets = [:]
                p.isSearchFilterBarVisible = keepFilterBar
                p.activeSmartFolderID = nil
                p.activeSmartFolderName = nil
                p.activeSearchRuleGroup = nil
                p.activeRawSpotlightPredicate = nil
                p.activeRawSpotlightScopes = nil
                p.loadState = .idle
            }
            syncTabBar()
            syncWorkspace()
            syncToolbarAndStatus()
            reloadPane(pid, selecting: nil, forceReloadArchive: false, preserveSearchUIState: true)
            return
        }

        statusBar.clearInlineAction()
        let shouldPreserveSmartFolderPredicate =
            smartFolder == nil
            && effectiveScope == .spotlight
            && !(pane.activeRawSpotlightPredicate ?? "").isEmpty
        let resolvedSmartFolderID =
            smartFolder?.id ?? (shouldPreserveSmartFolderPredicate ? pane.activeSmartFolderID : nil)
        let resolvedSmartFolderName =
            smartFolder?.name ?? (shouldPreserveSmartFolderPredicate ? pane.activeSmartFolderName : nil)
        let resolvedRawSpotlightPredicate =
            smartFolder?.rawSpotlightPredicate
            ?? (shouldPreserveSmartFolderPredicate ? pane.activeRawSpotlightPredicate : nil)
        let resolvedRawSpotlightScopes =
            smartFolder?.rawSpotlightScopes
            ?? (shouldPreserveSmartFolderPredicate ? pane.activeRawSpotlightScopes : nil)

        state.updatePane(id: pid) { p in
            p.isSearching = true
            p.isSearchFilterBarVisible = true
            p.searchQuery = trimmed
            p.searchScope = effectiveScope
            p.searchMatchContent = effectiveMatchContent
            p.searchSnippets = [:]
            p.hiddenItemCount = 0
            p.activeSmartFolderID = resolvedSmartFolderID
            p.activeSmartFolderName = resolvedSmartFolderName
            p.activeSearchRuleGroup = effectiveRuleGroup
            p.activeRawSpotlightPredicate = resolvedRawSpotlightPredicate
            p.activeRawSpotlightScopes = resolvedRawSpotlightScopes
            p.loadState = .idle
        }

        if let cloudID = pane.activeCloudAccountID {
            let cloudQuery = parsed.cloudSearchQuery
            let cloudFolderID = pane.cloudFolderID
            let token = UUID()
            directorySearchToken = token
            directorySearchCancellation?.cancel()
            spotlightSession.stop()

            guard let account = state.cloudAccount(id: cloudID) else {
                state.updatePane(id: pid) { p in
                    p.entries = []
                    p.selection = []
                    p.resolvedSelectedEntries = []
                    p.loadState = .failed(
                        source: .cloudSearch(accountID: cloudID, query: trimmed),
                        title: "云端搜索失败",
                        message: "云盘账号不存在或已断开，请重新连接",
                        actions: [.reconnectCloud(accountID: cloudID), .clearSearch]
                    )
                }
                syncWorkspace()
                syncToolbarAndStatus()
                state.setStatus("云端搜索失败：云盘账号不存在或已断开", severity: .error)
                return
            }

            state.updatePane(id: pid) { p in
                p.entries = []
                p.selection = []
                p.resolvedSelectedEntries = []
                p.loadState = .loading(
                    source: .cloudSearch(accountID: account.id, query: trimmed),
                    message: "正在云端搜索「\(trimmed)」…"
                )
            }
            syncWorkspace()
            syncToolbarAndStatus()
            state.setStatus("正在云端搜索「\(trimmed)」…", severity: .info)
            Task { [weak self] in
                guard let self else { return }
                let res: Result<[FileEntry], FileOpError>
                if !cloudQuery.isEmpty {
                    res = await self.state.cloudDriveService.search(account: account, query: cloudQuery)
                } else {
                    res = await self.state.cloudDriveService.listDirectory(account: account, folderID: cloudFolderID)
                }
                await MainActor.run {
                    guard self.directorySearchToken == token else { return }
                    switch res {
                    case .success(let items):
                        let searchNow = Date()
                        let filtered = items.filter { parsed.matches($0, now: searchNow) }
                        let activeP = self.state.tabs.flatMap(\.panes).first(where: { $0.id == pid })
                        let sorted = FileService.sortEntries(
                            filtered,
                            by: activeP?.sortKey ?? self.state.settings.defaultSortKey,
                            ascending: activeP?.sortAscending ?? self.state.settings.defaultSortAscending,
                            folderPlacement: self.state.settings.folderPlacement
                        )
                        self.state.updatePane(id: pid) { p in
                            p.entries = sorted
                            p.loadState = .idle
                        }
                        self.syncWorkspace()
                        self.syncToolbarAndStatus()
                        self.state.setStatus("云端搜索「\(trimmed)」命中 \(sorted.count) 项", severity: .info)
                    case .failure(let err):
                        self.state.updatePane(id: pid) { p in
                            p.loadState = .failed(
                                source: .cloudSearch(accountID: account.id, query: trimmed),
                                title: "云端搜索失败",
                                message: err.message,
                                actions: [.retry, .clearSearch]
                            )
                        }
                        self.syncWorkspace()
                        self.syncToolbarAndStatus()
                        self.state.setStatus("云端搜索失败：\(err.message)", severity: .error)
                    }
                }
            }
            return
        }

        if effectiveScope == .remote,
            let serverID = pane.activeServerID,
            let cfg = resolveServerConfig(id: serverID),
            cfg.kind == .sftp || cfg.kind == .webdav || cfg.kind == .ftp
        {
            let activeLimit = min(
                max(1, limitOverride ?? SearchPaginationDefaults.remoteInitialLimit),
                SearchPaginationDefaults.remoteMaxLimit
            )
            let activeDepth = min(
                max(0, maxDepthOverride ?? SearchPaginationDefaults.remoteInitialDepth),
                SearchPaginationDefaults.remoteMaxDepth
            )
            let token = UUID()
            directorySearchToken = token
            directorySearchCancellation?.cancel()
            let cancelToken = CancellationToken()
            directorySearchCancellation = cancelToken
            spotlightSession.stop()
            let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
            let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)
            let rootRemotePath = pane.remotePath ?? cfg.basePath
            let showHidden = state.settings.showHiddenFiles
            state.setStatus("正在远程搜索「\(trimmed)」…", severity: .info)
            Task { [weak self] in
                let res = await SearchService.searchRemoteDirectoryPage(
                    config: cfg,
                    rootPath: rootRemotePath,
                    query: parsed,
                    password: pwd,
                    tailscaleRoute: tailscaleRoute,
                    maxDepth: activeDepth,
                    limit: activeLimit,
                    isCancelled: { cancelToken.isCancelled }
                )
                await MainActor.run { [weak self] in
                    guard let self, !cancelToken.isCancelled, self.directorySearchToken == token else { return }
                    switch res {
                    case .success(let page):
                        let visibleHits = showHidden ? page.entries : page.entries.filter { !$0.name.hasPrefix(".") }
                        let activeP = self.state.tabs.flatMap(\.panes).first(where: { $0.id == pid })
                        let sorted = FileService.sortEntries(
                            visibleHits,
                            by: activeP?.sortKey ?? self.state.settings.defaultSortKey,
                            ascending: activeP?.sortAscending ?? self.state.settings.defaultSortAscending,
                            folderPlacement: self.state.settings.folderPlacement
                        )
                        self.state.updatePane(id: pid) { $0.entries = sorted }
                        self.syncWorkspace()
                        self.syncToolbarAndStatus()
                        self.applySearchResultStatus(
                            prefix: "远程搜索「\(trimmed)」",
                            displayedCount: sorted.count,
                            page: page,
                            currentLimit: activeLimit,
                            maxLimit: SearchPaginationDefaults.remoteMaxLimit,
                            currentDepth: activeDepth,
                            maxDepth: SearchPaginationDefaults.remoteMaxDepth
                        ) { [weak self] nextLimit, nextDepth in
                            self?.performSearch(
                                query: trimmed,
                                scope: effectiveScope,
                                matchContent: effectiveMatchContent,
                                smartFolder: smartFolder,
                                paneID: pid,
                                limitOverride: nextLimit,
                                maxDepthOverride: nextDepth
                            )
                        }
                    case .failure(let err):
                        self.statusBar.clearInlineAction()
                        self.state.setStatus("远程搜索失败：\(err.message)", severity: .error)
                    }
                }
            }
            return
        }

        if let archiveURL = pane.activeArchiveURL {
            let token = UUID()
            directorySearchToken = token
            directorySearchCancellation?.cancel()
            let cancelToken = CancellationToken()
            directorySearchCancellation = cancelToken
            spotlightSession.stop()
            let cachedEntries = pane.archiveAllEntries
            let internalPath = pane.archiveInternalPath
            let showHidden = state.settings.showHiddenFiles
            let fallbackNotice: String?
            if effectiveMatchContent && effectiveScope == .semantic {
                fallbackNotice = GotooL10n.text(
                    "archive.search.fallback.semanticAndContent",
                    defaultValue: "Semantic and full-text content search are not supported inside archives yet; matched by path and metadata"
                )
            } else if effectiveMatchContent {
                fallbackNotice = GotooL10n.text(
                    "archive.search.fallback.content",
                    defaultValue: "Full-text content search is not supported inside archives yet; matched by path and metadata"
                )
            } else if effectiveScope == .semantic {
                fallbackNotice = GotooL10n.text(
                    "archive.search.fallback.semantic",
                    defaultValue: "Semantic search is not supported inside archives yet; matched by path and metadata"
                )
            } else {
                fallbackNotice = nil
            }

            let searchSource = PaneLoadSource.archiveSearch(
                archiveURL: archiveURL,
                internalPath: internalPath,
                query: trimmed
            )
            if cachedEntries.isEmpty {
                let loadingMessage = String(
                    format: GotooL10n.text("archive.search.status.loadingFormat", defaultValue: "Reading and searching archive: %@…"),
                    archiveURL.lastPathComponent
                )
                state.updatePane(id: pid) { p in
                    p.entries = []
                    p.selection = []
                    p.resolvedSelectedEntries = []
                    p.loadState = .loading(source: searchSource, message: loadingMessage)
                }
                syncWorkspace()
                syncToolbarAndStatus()
                state.setStatus(loadingMessage, severity: .info)
            }

            Task { [weak self] in
                guard let self else { return }
                let allEntries: [ArchiveEntry]
                if cachedEntries.isEmpty {
                    let loadResult = await self.runArchiveOperationWithPassword(archiveURL: archiveURL, sessionID: pid) { password in
                        await ArchiveBrowseService.listEntriesAsync(in: archiveURL, password: password)
                    }
                    guard !cancelToken.isCancelled else { return }
                    switch loadResult {
                    case .success(let loaded):
                        allEntries = loaded
                    case .failure(let err):
                        await MainActor.run {
                            guard !cancelToken.isCancelled, self.directorySearchToken == token else { return }
                            self.state.updatePane(id: pid) { p in
                                p.entries = []
                                p.selection = []
                                p.resolvedSelectedEntries = []
                                p.loadState = .failed(
                                    source: searchSource,
                                    title: GotooL10n.text("archive.search.error.title", defaultValue: "Archive search failed"),
                                    message: err.message,
                                    actions: [.retry, .clearSearch]
                                )
                            }
                            self.syncWorkspace()
                            self.syncToolbarAndStatus()
                            self.state.setStatus(
                                String(
                                    format: GotooL10n.text("archive.search.status.failedFormat", defaultValue: "Archive search failed: %@"),
                                    err.message
                                ),
                                severity: .error
                            )
                        }
                        return
                    }
                } else {
                    allEntries = cachedEntries
                }

                guard !cancelToken.isCancelled else { return }
                let hits = await Task.detached(priority: .userInitiated) {
                    SearchService.searchArchiveEntries(
                        allEntries,
                        in: archiveURL,
                        internalPath: internalPath,
                        query: parsed,
                        showHidden: showHidden,
                        isCancelled: { cancelToken.isCancelled }
                    )
                }.value

                await MainActor.run {
                    guard !cancelToken.isCancelled, self.directorySearchToken == token else { return }
                    guard let activeP = self.state.tabs.flatMap(\.panes).first(where: { $0.id == pid }),
                        activeP.activeArchiveURL?.standardizedFileURL.path == archiveURL.standardizedFileURL.path
                    else { return }
                    let sorted = FileService.sortEntries(
                        hits,
                        by: activeP.sortKey,
                        ascending: activeP.sortAscending,
                        folderPlacement: self.state.settings.folderPlacement
                    )
                    self.state.updatePane(id: pid) { p in
                        if p.archiveAllEntries.isEmpty && !allEntries.isEmpty {
                            p.archiveAllEntries = allEntries
                        }
                        p.entries = sorted
                        p.loadState = .idle
                    }
                    self.syncWorkspace()
                    self.syncToolbarAndStatus()
                    if let fallbackNotice {
                        self.state.setStatus(
                            String(
                                format: GotooL10n.text(
                                    "archive.search.status.resultsWithNoticeFormat",
                                    defaultValue: "Archive search \"%@\" matched %lld items (%@)"
                                ),
                                trimmed,
                                Int64(sorted.count),
                                fallbackNotice
                            ),
                            severity: .info
                        )
                    } else {
                        self.state.setStatus(
                            String(
                                format: GotooL10n.text(
                                    "archive.search.status.resultsFormat",
                                    defaultValue: "Archive search \"%@\" matched %lld items"
                                ),
                                trimmed,
                                Int64(sorted.count)
                            ),
                            severity: .info
                        )
                    }
                }
            }
            return
        }

        if effectiveScope == .spotlight {
            let activeLimit = min(
                max(1, limitOverride ?? SearchPaginationDefaults.spotlightInitialLimit),
                SearchPaginationDefaults.spotlightMaxLimit
            )
            let rawPred = resolvedRawSpotlightPredicate.flatMap { SearchQuery.spotlightPredicate(fromRawQuery: $0) }
            let scopeURLs = resolveSpotlightScopeURLs(resolvedRawSpotlightScopes ?? [])
            let token = UUID()
            directorySearchToken = token
            directorySearchCancellation?.cancel()
            spotlightSession.searchPage(
                queryText: trimmed,
                scopeURL: nil,
                searchQuery: parsed,
                matchContent: effectiveMatchContent,
                rawPredicate: rawPred,
                scopeURLs: scopeURLs,
                limit: activeLimit
            ) { [weak self] page in
                guard let self, self.directorySearchToken == token else { return }
                let activeP = self.state.tabs.flatMap(\.panes).first(where: { $0.id == pid })
                let combined = self.appendProjectHubAndBookmarkSearchMatches(to: page.entries, query: trimmed)
                let sorted = FileService.sortEntries(
                    combined,
                    by: activeP?.sortKey ?? self.state.settings.defaultSortKey,
                    ascending: activeP?.sortAscending ?? self.state.settings.defaultSortAscending,
                    folderPlacement: self.state.settings.folderPlacement
                )
                self.state.updatePane(id: pid) { p in
                    p.entries = sorted
                    p.searchSnippets = page.contentSnippets
                }
                self.syncWorkspace()
                self.syncToolbarAndStatus()
                self.applySearchResultStatus(
                    prefix: "Spotlight ",
                    displayedCount: sorted.count,
                    page: page,
                    currentLimit: activeLimit,
                    maxLimit: SearchPaginationDefaults.spotlightMaxLimit
                ) { [weak self] nextLimit, _ in
                    self?.performSearch(
                        query: trimmed,
                        scope: effectiveScope,
                        matchContent: effectiveMatchContent,
                        smartFolder: smartFolder,
                        paneID: pid,
                        limitOverride: nextLimit
                    )
                }
            }
        } else if effectiveScope == .semantic {
            if case .degraded(let reason) = state.aiCoordinator.storageHealth {
                state.setStatus("语义检索暂不可用：\(reason)", severity: .error)
                statusBar.setInlineAction(title: "重试", tooltip: "重新连接本地语义索引库") { [weak self] in
                    self?.retryAIStorageInitialization()
                }
                return
            }
            let rootURL = pane.currentURL
            let scopeDirectory = rootURL.isFileURL ? rootURL : nil
            let token = UUID()
            directorySearchToken = token
            directorySearchCancellation?.cancel()
            spotlightSession.stop()
            toolbarView.setAIActivity(true)
            Task { [weak self] in
                guard let self else { return }
                if let scopeDirectory {
                    await self.state.aiCoordinator.indexStore?.indexDirectory(
                        scopeDirectory, settings: self.state.settings.ai, recursive: true, maxFiles: 400, respectAllowedRoots: true
                    )
                }
                let hits = await self.state.aiCoordinator.searchSemantic(query: trimmed, scopeDirectory: scopeDirectory, limit: 80)
                let entries = hits.map { FileService.makeEntry(for: $0.url) }
                await MainActor.run {
                    self.toolbarView.setAIActivity(false)
                    guard self.directorySearchToken == token else { return }
                    self.state.updatePane(id: pid) { $0.entries = entries }
                    self.syncWorkspace()
                    self.syncToolbarAndStatus()
                    self.state.setStatus("语义检索「\(trimmed)」命中 \(entries.count) 项", severity: .info)
                }
            }
        } else if effectiveMatchContent {
            let localRootURL = resolvedLocalSearchRootURL(for: pane)
            let activeLimit = min(
                max(1, limitOverride ?? SearchPaginationDefaults.spotlightInitialLimit),
                SearchPaginationDefaults.spotlightMaxLimit
            )
            let token = UUID()
            directorySearchToken = token
            directorySearchCancellation?.cancel()
            spotlightSession.searchPage(
                queryText: trimmed,
                scopeURL: localRootURL,
                searchQuery: parsed,
                matchContent: true,
                limit: activeLimit
            ) { [weak self] page in
                guard let self, self.directorySearchToken == token else { return }
                let activeP = self.state.tabs.flatMap(\.panes).first(where: { $0.id == pid })
                let sorted = FileService.sortEntries(
                    page.entries,
                    by: activeP?.sortKey ?? self.state.settings.defaultSortKey,
                    ascending: activeP?.sortAscending ?? self.state.settings.defaultSortAscending,
                    folderPlacement: self.state.settings.folderPlacement
                )
                self.state.updatePane(id: pid) { p in
                    p.entries = sorted
                    p.searchSnippets = page.contentSnippets
                }
                self.syncWorkspace()
                self.syncToolbarAndStatus()
                self.applySearchResultStatus(
                    prefix: "全文搜索「\(trimmed)」",
                    displayedCount: sorted.count,
                    page: page,
                    currentLimit: activeLimit,
                    maxLimit: SearchPaginationDefaults.spotlightMaxLimit
                ) { [weak self] nextLimit, _ in
                    self?.performSearch(
                        query: trimmed,
                        scope: effectiveScope,
                        matchContent: true,
                        smartFolder: smartFolder,
                        paneID: pid,
                        limitOverride: nextLimit
                    )
                }
            }
        } else {
            let activeLimit = min(
                max(1, limitOverride ?? SearchPaginationDefaults.localInitialLimit),
                SearchPaginationDefaults.localMaxLimit
            )
            let activeDepth = min(
                max(0, maxDepthOverride ?? SearchPaginationDefaults.localInitialDepth),
                SearchPaginationDefaults.localMaxDepth
            )
            let token = UUID()
            directorySearchToken = token
            directorySearchCancellation?.cancel()
            let cancelToken = CancellationToken()
            directorySearchCancellation = cancelToken
            spotlightSession.stop()
            let rootURL = resolvedLocalSearchRootURL(for: pane)
            let showHidden = state.settings.showHiddenFiles
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let page = SearchService.searchDirectoryPage(
                    at: rootURL,
                    query: parsed,
                    showHidden: showHidden,
                    maxDepth: activeDepth,
                    limit: activeLimit,
                    isCancelled: { cancelToken.isCancelled }
                )
                DispatchQueue.main.async { [weak self] in
                    guard let self, !cancelToken.isCancelled, self.directorySearchToken == token else { return }
                    let activeP = self.state.tabs.flatMap(\.panes).first(where: { $0.id == pid })
                    let combined = self.appendProjectHubAndBookmarkSearchMatches(to: page.entries, query: trimmed)
                    let sorted = FileService.sortEntries(
                        combined,
                        by: activeP?.sortKey ?? self.state.settings.defaultSortKey,
                        ascending: activeP?.sortAscending ?? self.state.settings.defaultSortAscending,
                        folderPlacement: self.state.settings.folderPlacement
                    )
                    self.state.updatePane(id: pid) { $0.entries = sorted }
                    self.syncWorkspace()
                    self.syncToolbarAndStatus()
                    self.applySearchResultStatus(
                        prefix: "搜索「\(trimmed)」",
                        displayedCount: sorted.count,
                        page: page,
                        currentLimit: activeLimit,
                        maxLimit: SearchPaginationDefaults.localMaxLimit,
                        currentDepth: activeDepth,
                        maxDepth: SearchPaginationDefaults.localMaxDepth
                    ) { [weak self] nextLimit, nextDepth in
                        self?.performSearch(
                            query: trimmed,
                            scope: effectiveScope,
                            matchContent: effectiveMatchContent,
                            smartFolder: smartFolder,
                            paneID: pid,
                            limitOverride: nextLimit,
                            maxDepthOverride: nextDepth
                        )
                    }
                }
            }
        }
    }

    public func openSmartFolder(_ smartFolder: SmartFolder, in paneID: UUID, limitOverride: Int? = nil) {
        if let rawPredicate = smartFolder.rawSpotlightPredicate, !rawPredicate.isEmpty {
            let compiled = SearchQuery.spotlightPredicate(fromRawQuery: rawPredicate)
            let resolvedScopeURLs = resolveSpotlightScopeURLs(smartFolder.rawSpotlightScopes ?? [])
            let activeLimit = min(
                max(1, limitOverride ?? SearchPaginationDefaults.spotlightInitialLimit),
                SearchPaginationDefaults.spotlightMaxLimit
            )
            let token = UUID()
            directorySearchToken = token
            directorySearchCancellation?.cancel()
            statusBar.clearInlineAction()
            state.updatePane(id: paneID) { p in
                p.isSearching = true
                p.isSearchFilterBarVisible = true
                p.searchQuery = smartFolder.query
                p.searchScope = .spotlight
                p.searchMatchContent = smartFolder.matchContent
                p.activeSmartFolderID = smartFolder.id
                p.activeSmartFolderName = smartFolder.name
                p.activeRawSpotlightPredicate = rawPredicate
                p.activeRawSpotlightScopes = smartFolder.rawSpotlightScopes
                p.activeServerID = nil
                p.remotePath = nil
                p.activeCloudAccountID = nil
                p.cloudFolderID = nil
                p.cloudBreadcrumbs = []
                p.selection = []
                p.resolvedSelectedEntries = []
            }
            syncSearchUI(query: smartFolder.query, scope: .spotlight)
            syncTabBar()
            syncWorkspace()
            syncToolbarAndStatus()
            spotlightSession.searchPage(
                queryText: smartFolder.query,
                scopeURL: nil,
                matchContent: smartFolder.matchContent,
                rawPredicate: compiled,
                scopeURLs: resolvedScopeURLs,
                limit: activeLimit
            ) { [weak self] page in
                guard let self, self.directorySearchToken == token else { return }
                let activeP = self.state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })
                let sorted = FileService.sortEntries(
                    page.entries,
                    by: activeP?.sortKey ?? self.state.settings.defaultSortKey,
                    ascending: activeP?.sortAscending ?? self.state.settings.defaultSortAscending,
                    folderPlacement: self.state.settings.folderPlacement
                )
                self.state.updatePane(id: paneID) { p in
                    p.entries = sorted
                    p.searchSnippets = page.contentSnippets
                }
                self.syncWorkspace()
                self.syncToolbarAndStatus()
                self.applySearchResultStatus(
                    prefix: "智能文件夹「\(smartFolder.name)」",
                    displayedCount: sorted.count,
                    page: page,
                    currentLimit: activeLimit,
                    maxLimit: SearchPaginationDefaults.spotlightMaxLimit
                ) { [weak self] nextLimit, _ in
                    self?.openSmartFolder(smartFolder, in: paneID, limitOverride: nextLimit)
                }
            }
            return
        }

        if let scopePath = smartFolder.scopePath, !scopePath.isEmpty, smartFolder.scope == .currentFolder {
            let scopeURL = URL(fileURLWithPath: (scopePath as NSString).expandingTildeInPath)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: scopeURL.path, isDirectory: &isDir), isDir.boolValue {
                state.updatePane(id: paneID) { p in
                    p.currentURL = scopeURL
                    p.activeServerID = nil
                    p.remotePath = nil
                    p.activeCloudAccountID = nil
                    p.cloudFolderID = nil
                }
            }
        }
        syncSearchUI(query: smartFolder.query, scope: smartFolder.scope)
        performSearch(
            query: smartFolder.query,
            scope: smartFolder.scope,
            matchContent: smartFolder.matchContent,
            smartFolder: smartFolder,
            ruleGroup: smartFolder.ruleGroup,
            paneID: paneID,
            limitOverride: limitOverride
        )
        syncTabBar()
    }

    private func performTagSearch(tag: String, in paneID: UUID, limitOverride: Int? = nil) {
        let activeLimit = min(
            max(1, limitOverride ?? SearchPaginationDefaults.spotlightInitialLimit),
            SearchPaginationDefaults.spotlightMaxLimit
        )
        let token = UUID()
        directorySearchToken = token
        directorySearchCancellation?.cancel()
        statusBar.clearInlineAction()
        spotlightSession.searchPage(
            queryText: "",
            scopeURL: nil,
            tagFilter: tag,
            limit: activeLimit
        ) { [weak self] page in
            guard let self, self.directorySearchToken == token else { return }
            let activeP = self.state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })
            let sorted = FileService.sortEntries(
                page.entries,
                by: activeP?.sortKey ?? self.state.settings.defaultSortKey,
                ascending: activeP?.sortAscending ?? self.state.settings.defaultSortAscending,
                folderPlacement: self.state.settings.folderPlacement
            )
            self.state.updatePane(id: paneID) { p in
                p.isSearching = true
                p.isSearchFilterBarVisible = true
                p.searchQuery = "tag:\(tag)"
                p.searchScope = .spotlight
                p.selection = []
                p.resolvedSelectedEntries = []
                p.loadState = .idle
                p.entries = sorted
                p.searchSnippets = page.contentSnippets
            }
            self.syncWorkspace()
            self.syncToolbarAndStatus()
            self.applySearchResultStatus(
                prefix: "标签「\(tag)」",
                displayedCount: sorted.count,
                page: page,
                currentLimit: activeLimit,
                maxLimit: SearchPaginationDefaults.spotlightMaxLimit
            ) { [weak self] nextLimit, _ in
                self?.performTagSearch(tag: tag, in: paneID, limitOverride: nextLimit)
            }
        }
    }

    private func resolveSpotlightScopeURLs(_ scopes: [String]) -> [URL]? {
        guard !scopes.isEmpty else { return nil }
        var urls: [URL] = []
        for raw in scopes {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed == "kMDQueryScopeComputer" || trimmed == "kMDQueryScopeComputerIndexed" {
                return nil
            }
            if trimmed == "kMDQueryScopeHome" {
                urls.append(FileManager.default.homeDirectoryForCurrentUser)
            } else {
                let expanded = (trimmed as NSString).expandingTildeInPath
                urls.append(URL(fileURLWithPath: expanded))
            }
        }
        return urls.isEmpty ? nil : urls
    }

    public func promptSaveSmartFolder(paneID: UUID) {
        guard let pane = state.tabs.flatMap(\.panes).first(where: { $0.id == paneID }) else { return }
        let query = pane.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPred = pane.activeRawSpotlightPredicate
        guard !query.isEmpty || !(rawPred ?? "").isEmpty else {
            state.setStatus("请先输入搜索条件或添加筛选标签", severity: .info)
            return
        }
        let defaultName = pane.activeSmartFolderName ?? (query.isEmpty ? "新建智能文件夹" : query)
        let searchScope = pane.searchScope
        let scopePath: String? = (pane.searchScope == .currentFolder && pane.currentURL.isFileURL) ? pane.currentURL.path : nil
        let matchContent = pane.searchMatchContent
        let activeRuleGroup = pane.activeSearchRuleGroup
        let rawSpotlightScopes = pane.activeRawSpotlightScopes
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard
                let name = await self.promptTextSheet(
                    title: "保存为智能文件夹",
                    message: "将当前搜索条件保存至侧边栏「智能文件夹」分区，方便随时一键复用。",
                    initial: defaultName
                )
            else { return }
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { return }
            let folder = SmartFolder(
                name: trimmedName,
                query: query,
                ruleGroup: activeRuleGroup,
                scope: searchScope,
                scopePath: scopePath,
                matchContent: matchContent,
                rawSpotlightPredicate: rawPred,
                rawSpotlightScopes: rawSpotlightScopes,
                isReadOnly: false
            )
            self.state.addSmartFolder(folder)
            self.state.updatePane(id: paneID) { p in
                p.activeSmartFolderID = folder.id
                p.activeSmartFolderName = folder.name
            }
            self.syncTabBar()
            self.syncWorkspace()
            self.syncToolbarAndStatus()
            self.state.setStatus("已保存智能文件夹「\(trimmedName)」", severity: .success)
        }
    }

    private func promptRenameSmartFolder(id: UUID) {
        guard let sf = state.settings.smartFolders.first(where: { $0.id == id }) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard
                let name = await self.promptTextSheet(
                    title: "重命名智能文件夹",
                    message: "为智能文件夹设置新的显示名称：",
                    initial: sf.name
                )
            else { return }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            self.state.renameSmartFolder(id: id, name: trimmed)
            if let activePane = self.state.activePane, activePane.activeSmartFolderID == id {
                self.state.updatePane(id: activePane.id) { $0.activeSmartFolderName = trimmed }
                self.syncTabBar()
                self.syncToolbarAndStatus()
            }
        }
    }

    internal func promptEditSmartFolder(id: UUID) {
        guard var sf = state.settings.smartFolders.first(where: { $0.id == id }) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let decision = await SmartFolderPredicateSheetController.present(
                smartFolder: sf,
                isRemoteBackend: false,
                in: self.window
            )
            guard case .save(let draft) = decision else { return }
            let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty {
                sf.name = trimmedName
            }
            sf.scope = draft.scope
            sf.scopePath = draft.scopePath
            sf.matchContent = draft.matchContent
            if let preservedRaw = draft.rawSpotlightPredicate, !preservedRaw.isEmpty, !draft.didReplaceRawSpotlightPredicate {
                sf.rawSpotlightPredicate = preservedRaw
                sf.rawSpotlightScopes = draft.rawSpotlightScopes
            } else {
                sf.rawSpotlightPredicate = nil
                sf.rawSpotlightScopes = nil
                sf.ruleGroup = draft.ruleGroup
                let trimmedQuery = draft.serializedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedQuery.isEmpty {
                    sf.query = trimmedQuery
                }
            }
            self.state.updateSmartFolder(sf)
            if let activePane = self.state.activePane, activePane.activeSmartFolderID == id {
                self.openSmartFolder(sf, in: activePane.id)
            }
        }
    }

    internal func promptEditSearchCriteria(paneID: UUID) {
        guard let pane = state.tabs.flatMap(\.panes).first(where: { $0.id == paneID }) else { return }
        let isRemote = pane.searchBackend != .local
        let initialScopePath: String? = (pane.searchScope == .currentFolder && pane.currentURL.isFileURL) ? pane.currentURL.path : nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            let decision = await SmartFolderPredicateSheetController.presentForSearch(
                query: pane.searchQuery,
                ruleGroup: pane.activeSearchRuleGroup,
                scope: pane.searchScope,
                scopePath: initialScopePath,
                matchContent: pane.searchMatchContent,
                isRemoteBackend: isRemote,
                in: self.window
            )
            guard case .save(let draft) = decision else { return }
            if !isRemote, draft.scope == .currentFolder, let scopePath = draft.scopePath, !scopePath.isEmpty {
                let scopeURL = URL(fileURLWithPath: (scopePath as NSString).expandingTildeInPath)
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: scopeURL.path, isDirectory: &isDir), isDir.boolValue {
                    self.state.updatePane(id: paneID) { $0.currentURL = scopeURL }
                }
            }
            self.syncSearchUI(query: draft.serializedQuery, scope: draft.scope)
            self.performSearch(
                query: draft.serializedQuery,
                scope: draft.scope,
                matchContent: draft.matchContent,
                ruleGroup: draft.ruleGroup,
                paneID: paneID
            )
        }
    }

    private func duplicateSmartFolder(_ smartFolder: SmartFolder) {
        let copy = state.duplicateSmartFolder(smartFolder)
        state.setStatus("已复制为可编辑智能文件夹「\(copy.name)」", severity: .success)
    }

    private func openEnclosingFolder(for entry: FileEntry, in paneID: UUID) {
        if entry.isRemote, let parsed = RemoteLocationURL.parse(entry.url),
            let cfg = resolveServerConfig(id: parsed.serverID)
        {
            let parent = (parsed.remotePath as NSString).deletingLastPathComponent
            let normalizedParent = parent.isEmpty ? "/" : parent
            loadRemoteDirectory(config: cfg, path: normalizedParent, into: paneID)
            return
        }
        guard entry.url.isFileURL else { return }
        let parentURL = entry.url.deletingLastPathComponent()
        navigatePane(paneID, to: parentURL, selecting: [entry.url])
    }

    // MARK: - 选择与 Quick Look

    private func handleSelectionChanged(paneID: UUID, entries: [FileEntry]) {
        state.updatePane(id: paneID) {
            $0.selection = Set(entries.map(\.url))
            $0.resolvedSelectedEntries = entries
        }
        if let pane = state.activeTab?.panes.first(where: { $0.id == paneID }),
            let pv = workspaceGrid.paneView(for: paneID)
        {
            let summary =
                pane.localLoadError?.shortReason
                ?? PaneItemCountFormatter.format(totalCount: pane.entries.count, selectedEntries: entries)
            pv.header.updateSelectionSummary(summary, hasSelection: !entries.isEmpty)
        }
        workspaceGrid.updateDualPaneFooter(tab: state.activeTab)
        if paneID == state.activePane?.id {
            syncPreviewPanel(
                entries: entries,
                suppressVisualPreviewForGallery: state.activePane?.viewMode == .gallery
            )
            rightPanelContainer.notifyWorkspaceSelectionChanged(activeDirectory: activeLocalDirectory(), selectedEntries: entries)
            handleFileAssociationRouting(for: entries)
            syncStatusBarOnly()
            quickLookOverrideURLs = nil
            if isQuickLookPanelVisible() {
                cancelRemoteQuickLookDownload()
                if entries.contains(where: { !$0.isDirectory && ArchiveLocationURL.isArchiveURL($0.url) }) {
                    materializeArchiveSelectionForQuickLook(openPanelWhenReady: false)
                } else if hasRemoteQuickLookCandidate(in: entries) {
                    materializeRemoteSelectionForQuickLook(openPanelWhenReady: false)
                } else if resolvedQuickLookURLs().isEmpty {
                    if onQuickLookPanelEventForTesting == nil {
                        QLPreviewPanel.shared()?.orderOut(nil)
                    }
                } else if let onPanelEvent = onQuickLookPanelEventForTesting {
                    onPanelEvent(.reload(itemCount: resolvedQuickLookURLs().count))
                } else {
                    QLPreviewPanel.shared()?.reloadData()
                }
            } else if remoteQuickLookTask != nil {
                cancelRemoteQuickLookDownload()
            }
        }
    }

    internal var rightPanelAutoOpenedFromFileSelectionForTesting: Bool {
        rightPanelAutoOpenedFromFileSelection
    }

    internal func handleSelectionChangedForTesting(paneID: UUID, entries: [FileEntry]) {
        handleSelectionChanged(paneID: paneID, entries: entries)
    }

    internal func waitForPendingFileAssociationLoadForTesting() async {
        await fileAssociationLoadTask?.value
    }

    private func cancelPendingFileAssociationLoad() {
        fileAssociationLoadToken &+= 1
        fileAssociationLoadTask?.cancel()
        fileAssociationLoadTask = nil
    }

    private func restoreRightPanelAfterFileAssociationIfNeeded(entries: [FileEntry]) {
        if rightPanelAutoOpenedFromFileSelection && !rightPanelContainer.hasDirtyPluginHosts {
            let restoreMode = rightPanelModeBeforeFileAutoOpen
            rightPanelAutoOpenedFromFileSelection = false
            rightPanelMode = restoreMode
            rightPanelContainer.setMode(restoreMode, notify: false)
            syncPreviewPanel(entries: entries)
            restoreFocusFromHiddenRightPanelIfNeeded(onlyIfInTerminal: false)
            syncToolbarAndStatus()
        }
    }

    private func handleFileAssociationRouting(for entries: [FileEntry]) {
        guard previewVisible, !rightPanelContainer.isHidden else {
            cancelPendingFileAssociationLoad()
            return
        }
        guard rightPanelMode == .preview || rightPanelMode == .plugin else {
            cancelPendingFileAssociationLoad()
            return
        }

        if PluginManager.shared.reloadGeneration == 0 {
            Task { @MainActor in
                await PluginManager.shared.ensureLoadedAsync()
            }
        }

        if entries.count == 1,
            let entry = entries.first,
            !entry.isDirectory,
            entry.url.isFileURL,
            let matchedPlugin = PluginManager.shared.pluginForFile(at: entry.url, requireAutoOpen: true)
        {
            if let suppressedPath = suppressFileAutoOpenForRevealCanonicalPath {
                let selectedCanonical = PrivacyGuard.canonicalFileURL(entry.url)?.path ?? entry.url.standardizedFileURL.path
                suppressFileAutoOpenForRevealCanonicalPath = nil
                if suppressedPath == selectedCanonical,
                    rightPanelMode == .plugin,
                    rightPanelContainer.activePluginID == matchedPlugin.id
                {
                    cancelPendingFileAssociationLoad()
                    return
                }
            }

            if !rightPanelContainer.pluginTabs.contains(where: { $0.id == matchedPlugin.id }) {
                rightPanelContainer.syncPlugins(
                    PluginManager.shared.enabledRightPanelPlugins,
                    pluginSystemSettings: state.settings.pluginSystem,
                    preferredPluginID: matchedPlugin.id,
                    notifyOnFallback: false
                )
            }

            guard rightPanelContainer.pluginTabs.contains(where: { $0.id == matchedPlugin.id }) else {
                cancelPendingFileAssociationLoad()
                restoreRightPanelAfterFileAssociationIfNeeded(entries: entries)
                return
            }

            cancelPendingFileAssociationLoad()
            let token = fileAssociationLoadToken

            let modeBefore = rightPanelContainer.mode
            let didAutoOpenForThisLoad: Bool
            if modeBefore != .plugin {
                rightPanelModeBeforeFileAutoOpen = modeBefore
                rightPanelAutoOpenedFromFileSelection = true
                didAutoOpenForThisLoad = true
            } else {
                didAutoOpenForThisLoad = false
            }
            rightPanelMode = .plugin
            _ = rightPanelContainer.showPlugin(id: matchedPlugin.id, notify: false)
            syncPreviewPanel(entries: entries)
            syncToolbarAndStatus()

            let fileURL = entry.url
            let pluginID = matchedPlugin.id
            let customLoader = fileAssociationLoaderForTesting
            fileAssociationLoadTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let loaded = await self.rightPanelContainer.openFileInPluginAsync(
                    at: fileURL,
                    pluginID: pluginID,
                    loader: customLoader
                )
                guard !Task.isCancelled, self.fileAssociationLoadToken == token else {
                    return
                }
                self.fileAssociationLoadTask = nil
                if !loaded && (didAutoOpenForThisLoad || self.rightPanelAutoOpenedFromFileSelection) {
                    self.restoreRightPanelAfterFileAssociationIfNeeded(entries: entries)
                }
            }
            return
        } else {
            suppressFileAutoOpenForRevealCanonicalPath = nil
            cancelPendingFileAssociationLoad()
        }

        restoreRightPanelAfterFileAssociationIfNeeded(entries: entries)
    }

    public func selectAllEntries() {
        workspaceGrid.activePaneView(for: state.activeTab)?.browserView.selectAllEntries()
    }

    public func deselectAllEntries() {
        workspaceGrid.activePaneView(for: state.activeTab)?.browserView.deselectAllEntries()
    }

    public func invertSelection() {
        workspaceGrid.activePaneView(for: state.activeTab)?.browserView.invertSelection()
    }

    public func selectSameType() {
        workspaceGrid.activePaneView(for: state.activeTab)?.browserView.selectSameType()
    }

    public var isInWindowPeekVisible: Bool {
        inWindowPeekController.isVisible
    }

    internal var inWindowPeekOverlayControllerForTesting: InWindowPeekOverlayController {
        inWindowPeekController
    }

    internal var inWindowPeekOverlayViewForTesting: InWindowPeekOverlayView? {
        inWindowPeekController.overlayView
    }

    private func makeInWindowPeekController() -> InWindowPeekOverlayController {
        let controller = InWindowPeekOverlayController()
        controller.materializedLocalURLProvider = { [weak self] entry in
            self?.cachedLocalURLForPeek(entry: entry)
        }
        controller.onSelectionStepped = { [weak self] entry in
            guard let self, let paneID = self.state.activePane?.id else { return }
            if self.isPeekRemoteDownloadActive {
                self.cancelRemoteQuickLookDownload()
            }
            self.state.updatePane(id: paneID) { pane in
                pane.selection = [entry.url]
                pane.resolvedSelectedEntries = [entry]
            }
            self.workspaceGrid.activePaneView(for: self.state.activeTab)?.browserView.selectURLs([entry.url])
            self.handleSelectionChanged(paneID: paneID, entries: [entry])
            self.maybeMaterializeRemoteEntryForPeek(entry)
        }
        controller.onOpen = { [weak self] entry in
            guard let self else { return }
            self.inWindowPeekController.dismiss()
            if entry.cloudSyncState == .cloudOnly && !entry.isRemote && entry.url.isFileURL {
                try? FileManager.default.startDownloadingUbiquitousItem(at: entry.url)
            }
            self.openSelectedEntries(entries: [entry])
        }
        controller.onOpenWithApplication = { [weak self] entry, appURL in
            guard let self, let paneID = self.state.activePane?.id else { return }
            self.inWindowPeekController.dismiss()
            self.openEntries([entry], inPane: paneID, withApplicationAt: appURL)
        }
        controller.onOpenInMarkdownEditor = { [weak self] url in
            self?.showMarkdownEditor(for: url)
        }
        controller.onShare = { [weak self] entry, anchorView in
            self?.shareEntries([entry], from: anchorView)
        }
        controller.onAddToProjectHub = { [weak self] entry, hubID in
            self?.pinURLsToProjectHub([entry.url], hubID: hubID)
        }
        controller.onCreateProjectHub = { [weak self] in
            self?.promptCreateProjectHub()
        }
        controller.onRevealInFinder = { entry in
            guard !entry.isRemote && entry.url.isFileURL && !ArchiveLocationURL.isArchiveURL(entry.url) else { return }
            DefaultFileManagerService.shared.revealInFinder([entry.url])
        }
        controller.onRequestSystemQuickLook = { [weak self] in
            self?.toggleSystemQuickLookPanel()
        }
        controller.onDismissed = { [weak self] in
            guard let self else { return }
            if self.isPeekRemoteDownloadActive {
                self.cancelRemoteQuickLookDownload()
            }
            if let browserView = self.workspaceGrid.activePaneView(for: self.state.activeTab)?.browserView {
                self.window?.makeFirstResponder(browserView)
            }
        }
        return controller
    }

    public func toggleQuickLookPanel() {
        quickLookOverrideURLs = nil
        if inWindowPeekController.isVisible {
            inWindowPeekController.dismiss()
            return
        }
        if let peek = markdownPeekPanel, peek.window?.isVisible == true {
            peek.close()
            markdownPeekPanel = nil
            return
        }
        if QLPreviewPanel.sharedPreviewPanelExists(),
            let panel = QLPreviewPanel.shared(),
            panel.isVisible
        {
            cancelRemoteQuickLookDownload()
            archiveQuickLookTask?.cancel()
            panel.orderOut(nil)
            return
        }
        guard !activeSelection.isEmpty, let hostView = window?.contentView else { return }
        inWindowPeekController.disableLiveQuickLookView = previewPanel.disableLiveQuickLookView
        inWindowPeekController.present(
            in: hostView,
            selection: activeSelection,
            folderEntries: state.activePane?.entries ?? activeSelection
        )
        if let initial = inWindowPeekController.currentEntry {
            maybeMaterializeRemoteEntryForPeek(initial)
        }
    }

    public func toggleSystemQuickLookPanel() {
        quickLookOverrideURLs = nil
        if inWindowPeekController.isVisible {
            inWindowPeekController.dismiss()
        }
        if let peek = markdownPeekPanel, peek.window?.isVisible == true {
            peek.close()
            markdownPeekPanel = nil
        }
        if QLPreviewPanel.sharedPreviewPanelExists(),
            let panel = QLPreviewPanel.shared(),
            panel.isVisible
        {
            cancelRemoteQuickLookDownload()
            archiveQuickLookTask?.cancel()
            panel.orderOut(nil)
            return
        }
        let hasArchiveFiles = activeSelection.contains { !$0.isDirectory && ArchiveLocationURL.isArchiveURL($0.url) }
        if hasArchiveFiles {
            materializeArchiveSelectionForQuickLook(openPanelWhenReady: true)
            return
        }
        if hasRemoteQuickLookCandidate(in: activeSelection) {
            materializeRemoteSelectionForQuickLook(openPanelWhenReady: true)
            return
        }
        let urls = resolvedQuickLookURLs()
        guard !urls.isEmpty else { return }
        if let onPanelEvent = onQuickLookPanelEventForTesting {
            onPanelEvent(.open(itemCount: urls.count))
            return
        }
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.makeKeyAndOrderFront(nil)
    }

    public func previewURLInQuickLook(_ url: URL) {
        guard url.isFileURL else { return }
        quickLookOverrideURLs = [url]
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
            panel.reloadData()
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
            panel.reloadData()
        }
    }

    // MARK: - 文件操作（全量接入撤销栈与任务队列）

    private var activeSelection: [FileEntry] {
        state.activePane?.selectedEntries ?? []
    }

    public func newTab() {
        state.performBatch {
            if state.settings.openHomeOnNewTab {
                _ = state.addTab(url: HomeLocationURL.startURL)
                reloadAllVisiblePanes()
                return
            }
            let active = state.activePane
            let cur = active?.currentURL
            let tab = state.addTab(url: cur)
            if let active, let firstPaneID = tab.panes.first?.id {
                if active.activeCloudAccountID != nil || active.activeServerID != nil || active.activeArchiveURL != nil {
                    state.updatePane(id: firstPaneID) { p in
                        p.activeCloudAccountID = active.activeCloudAccountID
                        p.cloudFolderID = active.cloudFolderID
                        p.cloudBreadcrumbs = active.cloudBreadcrumbs
                        p.loadState = active.loadState.sanitizedForCopy
                        p.activeServerID = active.activeServerID
                        p.remotePath = active.remotePath
                        p.activeArchiveURL = active.activeArchiveURL
                        p.archiveInternalPath = active.archiveInternalPath
                        p.archiveAllEntries = active.archiveAllEntries
                        p.entries = active.entries
                    }
                }
            }
            reloadAllVisiblePanes()
        }
    }

    @discardableResult
    public func closePane(id paneID: UUID? = nil) -> Bool {
        guard let activeTab = state.activeTab, activeTab.isMultiPane else { return false }
        let targetID = paneID ?? activeTab.activePaneID
        guard state.closePane(id: targetID, inTab: activeTab.id) else { return false }
        syncWorkspace()
        syncTabBar()
        syncToolbarAndStatus()
        restoreActivePaneFirstResponder()
        return true
    }

    public func newPaneTabInActivePane(url: URL? = nil) {
        guard let paneID = state.activePane?.id else { return }
        newPaneTab(inPane: paneID, url: url)
    }

    public func newPaneTab(inPane paneID: UUID, url: URL? = nil) {
        state.setActivePane(id: paneID)
        guard state.addPaneTab(inPane: paneID, url: url, activate: true) != nil else { return }
        syncWorkspace()
        syncTabBar()
        syncToolbarAndStatus()
        reloadPane(paneID)
    }

    public func selectNextPaneTab() {
        guard let paneID = state.activePane?.id else { return }
        guard state.selectNextPaneTab(inPane: paneID) else { return }
        syncWorkspace()
        syncTabBar()
        syncToolbarAndStatus()
        reloadPane(paneID)
    }

    public func selectPreviousPaneTab() {
        guard let paneID = state.activePane?.id else { return }
        guard state.selectPreviousPaneTab(inPane: paneID) else { return }
        syncWorkspace()
        syncTabBar()
        syncToolbarAndStatus()
        reloadPane(paneID)
    }

    public func selectPaneTab(id paneTabID: UUID, inPane paneID: UUID) {
        state.setActivePane(id: paneID)
        guard state.selectPaneTab(id: paneTabID, inPane: paneID) else { return }
        syncWorkspace()
        syncTabBar()
        syncToolbarAndStatus()
        reloadPane(paneID)
    }

    public func closePaneTab(id paneTabID: UUID, inPane paneID: UUID) {
        guard let paneBefore = state.activeTab?.panes.first(where: { $0.id == paneID }) else { return }
        let wasActive = paneBefore.activePaneTabID == paneTabID
        guard state.closePaneTab(id: paneTabID, inPane: paneID) else { return }
        syncWorkspace()
        syncTabBar()
        syncToolbarAndStatus()
        if wasActive {
            reloadPane(paneID)
        }
    }

    public func closeOtherPaneTabs(keeping paneTabID: UUID, inPane paneID: UUID) {
        guard let paneBefore = state.activeTab?.panes.first(where: { $0.id == paneID }) else { return }
        let changedActive = paneBefore.activePaneTabID != paneTabID
        guard state.closeOtherPaneTabs(keeping: paneTabID, inPane: paneID) else { return }
        syncWorkspace()
        syncTabBar()
        syncToolbarAndStatus()
        if changedActive {
            reloadPane(paneID)
        }
    }

    public func movePaneTab(from sourceIndex: Int, to destinationIndex: Int, inPane paneID: UUID) {
        guard state.movePaneTab(from: sourceIndex, to: destinationIndex, inPane: paneID) else { return }
        syncWorkspace()
    }

    public func renamePaneTab(id paneTabID: UUID, inPane paneID: UUID, title: String?) {
        guard state.renamePaneTab(id: paneTabID, inPane: paneID, title: title) else { return }
        syncWorkspace()
    }

    public func setPaneTabTint(id paneTabID: UUID, inPane paneID: UUID, tintColor: TabTintColor?) {
        guard state.setPaneTabTint(id: paneTabID, inPane: paneID, tintColor: tintColor) else { return }
        syncWorkspace()
    }

    public func promptRenameTab(id tabID: UUID) {
        guard let tab = state.tabs.first(where: { $0.id == tabID }) else { return }
        let initial = tab.customTitle ?? tab.displayTitle
        Task { @MainActor [weak self] in
            guard let self else { return }
            let title = GotooL10n.text("tabBar.renameSheet.title", defaultValue: "Rename Tab")
            let message = GotooL10n.text("tabBar.renameSheet.message", defaultValue: "Enter a custom name for this tab (leave blank to reset).")
            let confirm = GotooL10n.text("tabBar.renameSheet.confirm", defaultValue: "Rename")
            guard let name = await self.promptTextSheet(title: title, message: message, initial: initial, confirmTitle: confirm) else { return }
            self.state.renameTab(id: tabID, title: name)
        }
    }

    public func promptRenamePaneTab(id paneTabID: UUID, inPane paneID: UUID) {
        guard let pane = state.tabs.flatMap(\.panes).first(where: { $0.id == paneID }),
            let paneTab = pane.paneTabs.first(where: { $0.id == paneTabID })
        else { return }
        let initial = paneTab.customTitle ?? paneTab.displayTitle
        Task { @MainActor [weak self] in
            guard let self else { return }
            let title = GotooL10n.text("tabBar.renameSheet.title", defaultValue: "Rename Tab")
            let message = GotooL10n.text("tabBar.renameSheet.message", defaultValue: "Enter a custom name for this tab (leave blank to reset).")
            let confirm = GotooL10n.text("tabBar.renameSheet.confirm", defaultValue: "Rename")
            guard let name = await self.promptTextSheet(title: title, message: message, initial: initial, confirmTitle: confirm) else { return }
            self.renamePaneTab(id: paneTabID, inPane: paneID, title: name)
        }
    }

    public func showFolderNotePopoverForActivePane(anchorView: NSView? = nil) {
        guard let pane = state.activePane,
            pane.activeCloudAccountID == nil,
            pane.activeServerID == nil,
            !pane.isBrowsingArchive,
            pane.currentURL.isFileURL
        else {
            state.setStatus(
                GotooL10n.text("folderNote.error.localOnly", defaultValue: "Folder notes are only supported on local folders"),
                severity: .info
            )
            return
        }
        let anchor: NSView
        if let anchorView, !anchorView.isHidden, anchorView.window != nil {
            anchor = anchorView
        } else if !statusBar.folderNoteChipForTesting.isHidden, statusBar.folderNoteChipForTesting.window != nil {
            anchor = statusBar.folderNoteChipForTesting
        } else if !statusBar.pathBarViewForTesting.isHidden, statusBar.pathBarViewForTesting.window != nil {
            anchor = statusBar.pathBarViewForTesting
        } else {
            anchor = workspaceContainer
        }
        showFolderNotePopover(for: pane.currentURL, anchorView: anchor)
    }

    public func showFolderNotePopover(for url: URL, anchorView: NSView) {
        guard url.isFileURL, !ArchiveLocationURL.isArchiveURL(url) else { return }
        folderNotePopover?.close()

        let existingNote = FileService.readFolderNote(for: url)
        let controller = FolderNotePopoverController(folderURL: url, note: existingNote)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = controller

        controller.onSave = { [weak self] updatedNote in
            guard let self else { return }
            switch FileService.writeFolderNote(updatedNote, for: url) {
            case .success:
                if self.state.activePane?.currentURL.standardizedFileURL == url.standardizedFileURL {
                    self.statusBar.setFolderNote(updatedNote, for: url)
                }
                self.reloadAllVisiblePanes()
            case .failure(let err):
                self.state.setStatus(err.message, severity: .error)
            }
        }
        controller.onRequestClose = { [weak popover] in
            popover?.performClose(nil)
        }
        folderNotePopover = popover

        let preferredEdge: NSRectEdge = (anchorView === workspaceContainer) ? .minY : .maxY
        let anchorRect: NSRect
        if anchorView === workspaceContainer, let win = window {
            let ptInWin = win.mouseLocationOutsideOfEventStream
            let ptInView = anchorView.convert(ptInWin, from: nil)
            if anchorView.bounds.contains(ptInView) {
                anchorRect = NSRect(x: ptInView.x - 4, y: ptInView.y - 4, width: 8, height: 8)
            } else {
                anchorRect = NSRect(x: anchorView.bounds.midX - 4, y: anchorView.bounds.midY - 4, width: 8, height: 8)
            }
        } else {
            anchorRect = anchorView.bounds
        }
        popover.show(relativeTo: anchorRect, of: anchorView, preferredEdge: preferredEdge)
    }

    public func closePaneTabsToRight(of paneTabID: UUID, inPane paneID: UUID) {
        guard let paneBefore = state.activeTab?.panes.first(where: { $0.id == paneID }) else { return }
        let oldActiveID = paneBefore.activePaneTabID
        guard state.closePaneTabsToRight(of: paneTabID, inPane: paneID) else { return }
        let newActiveID = state.activeTab?.panes.first(where: { $0.id == paneID })?.activePaneTabID
        syncWorkspace()
        syncTabBar()
        syncToolbarAndStatus()
        if newActiveID != oldActiveID {
            reloadPane(paneID)
        }
    }

    public func togglePinPaneTab(id paneTabID: UUID, inPane paneID: UUID) {
        guard state.togglePinPaneTab(id: paneTabID, inPane: paneID) else { return }
        syncWorkspace()
        syncTabBar()
        syncToolbarAndStatus()
    }

    public func toggleLockPaneTab(id paneTabID: UUID, inPane paneID: UUID) {
        guard state.toggleLockPaneTab(id: paneTabID, inPane: paneID) else { return }
        syncWorkspace()
        syncTabBar()
        syncToolbarAndStatus()
    }

    public func duplicatePaneTab(id paneTabID: UUID, inPane paneID: UUID) {
        state.setActivePane(id: paneID)
        guard state.duplicatePaneTab(id: paneTabID, inPane: paneID, activate: true) != nil else { return }
        syncWorkspace()
        syncTabBar()
        syncToolbarAndStatus()
        reloadPane(paneID)
    }

    public func detachPaneTabToNewWindow(id paneTabID: UUID, inPane paneID: UUID) {
        guard let extracted = state.extractPaneTab(id: paneTabID, fromPane: paneID) else { return }
        let newTab = state.makeWindowTab(from: extracted.tab, viewMode: extracted.viewMode)
        let parentRoot = state.sharedParent ?? state
        _ = GotooWindowManager.shared.createWindow(
            withExtractedTab: newTab,
            sourceFrame: window?.frame,
            parent: parentRoot
        )
        refreshAfterPaneTabMutation(reloadingPaneIDs: [paneID])
        GotooWindowManager.shared.closeEmptyWindowIfNeeded(self)
    }

    public func togglePinActivePaneTab() {
        guard let pane = state.activePane else { return }
        togglePinPaneTab(id: pane.activePaneTabID, inPane: pane.id)
    }

    public func toggleLockActivePaneTab() {
        guard let pane = state.activePane else { return }
        toggleLockPaneTab(id: pane.activePaneTabID, inPane: pane.id)
    }

    public func duplicateActivePaneTab() {
        guard let pane = state.activePane else { return }
        duplicatePaneTab(id: pane.activePaneTabID, inPane: pane.id)
    }

    internal func refreshAfterPaneTabMutation(reloadingPaneIDs: [UUID]) {
        syncWorkspace()
        syncTabBar()
        syncToolbarAndStatus()
        for paneID in reloadingPaneIDs where state.activeTab?.panes.contains(where: { $0.id == paneID }) == true {
            reloadPane(paneID)
        }
    }
    public func closeWindowWithConfirmation() {
        requestConfirmedWindowClose(terminatingApp: false)
    }

    public func closeCurrentPaneOrTab() {
        if let activePane = state.activePane {
            if activePane.activePaneTab.isProtected {
                state.setStatus(
                    GotooL10n.text(
                        "paneTab.status.protectedCannotClose",
                        defaultValue: "Current pane tab is pinned or locked. Unpin and unlock it before closing."
                    ),
                    severity: .info
                )
                return
            }
            if activePane.paneTabs.count > 1 {
                closePaneTab(id: activePane.activePaneTabID, inPane: activePane.id)
                return
            }
        }
        if let activeTab = state.activeTab, activeTab.isMultiPane {
            _ = closePane(id: activeTab.activePaneID)
            return
        }
        if state.tabs.count > 1 {
            closeCurrentTab()
            return
        }
        requestConfirmedWindowClose(terminatingApp: false)
    }

    public var hasDirtyPluginEdits: Bool {
        rightPanelContainer.hasDirtyPluginHosts
    }

    /// 在窗口关闭、应用退出或插件重载前检查并处理脏绑定文件（返回 `true` 表示可继续执行，`false` 表示取消或保存失败）。
    public func resolveDirtyPluginEditsBeforeCloseOrQuit(
        terminatingApp: Bool,
        promptTitle: String? = nil
    ) async -> Bool {
        let dirtyHosts = rightPanelContainer.dirtyPluginHosts
        guard !dirtyHosts.isEmpty else { return true }

        for host in dirtyHosts {
            await host.flushDirtyDrafts(timeoutSeconds: 1.0)
        }

        let fileNames = rightPanelContainer.dirtyPluginFileNames
        let summary = fileNames.isEmpty ? "计算文档" : fileNames.prefix(3).joined(separator: "、")
        let suffix = fileNames.count > 3 ? " 等" : ""
        let title =
            promptTitle
            ?? (terminatingApp
                ? "有未保存的计算文档更改，退出 Gotoo 前是否保存？"
                : "有未保存的计算文档更改，关闭窗口前是否保存？")
        let message = "以下文件包含未保存的修改：\(summary)\(suffix)。"

        let choice = await WindowSheetCoordinator.chooseSaveDiscardCancel(
            in: self.window,
            title: title,
            message: message
        )

        switch choice {
        case .cancel:
            return false
        case .discard:
            for host in dirtyHosts {
                await host.discardDirtyBoundFiles(timeoutSeconds: 1.5)
            }
            return true
        case .save:
            for host in dirtyHosts {
                let result = await host.saveDirtyBoundFiles(timeoutSeconds: 3.0)
                switch result {
                case .saved:
                    continue
                case .conflict:
                    openRightPanelPlugin(id: host.plugin.id)
                    state.setStatus("保存因外部文件冲突中止，请在计算器中处理冲突", severity: .error)
                    return false
                case .timedOut:
                    openRightPanelPlugin(id: host.plugin.id)
                    state.setStatus("插件保存响应超时，已取消操作以保护未保存修改", severity: .error)
                    return false
                case .failed(let errMsg):
                    openRightPanelPlugin(id: host.plugin.id)
                    state.setStatus("保存失败：\(errMsg)", severity: .error)
                    return false
                }
            }
            return true
        }
    }

    private func requestConfirmedWindowClose(terminatingApp: Bool) {
        let hasDirtyPlugins = rightPanelContainer.hasDirtyPluginHosts
        let tasks = terminalPanel.runningTaskDescriptions
        guard hasDirtyPlugins || !tasks.isEmpty else {
            performConfirmedClose(terminatingApp: terminatingApp)
            return
        }
        guard !isConfirmingTerminalClose else { return }
        isConfirmingTerminalClose = true

        pendingCloseConfirmationTaskForTesting = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isConfirmingTerminalClose = false
                self.pendingCloseConfirmationTaskForTesting = nil
            }
            if self.rightPanelContainer.hasDirtyPluginHosts {
                let dirtyResolved = await self.resolveDirtyPluginEditsBeforeCloseOrQuit(terminatingApp: terminatingApp)
                guard !Task.isCancelled && dirtyResolved else { return }
            }

            let remainingTasks = self.terminalPanel.runningTaskDescriptions
            if !remainingTasks.isEmpty {
                let previewTasks = remainingTasks.prefix(3).joined(separator: "、")
                let suffix = remainingTasks.count > 3 ? " 等" : ""
                let title =
                    terminatingApp
                    ? "终端仍有任务正在运行，确定关闭 Gotoo？"
                    : "终端仍有任务正在运行，确定关闭此窗口？"
                let message = "内置终端中仍有 \(remainingTasks.count) 个运行中的任务（\(previewTasks)\(suffix)），关闭将中断这些任务。"
                let confirmed = await WindowSheetCoordinator.confirm(
                    in: self.window,
                    title: title,
                    message: message,
                    confirmTitle: "仍要关闭",
                    cancelTitle: "取消",
                    style: .warning,
                    isDestructive: true
                )
                guard !Task.isCancelled && confirmed else { return }
            }

            self.performConfirmedClose(terminatingApp: terminatingApp)
        }
    }

    private func performConfirmedClose(terminatingApp: Bool) {
        allowCloseWithRunningTerminal = true
        window?.close()
        if terminatingApp {
            if let handler = Self.terminateAppHandlerForTesting {
                handler()
            } else if !AppState.isRunningUnitTests {
                NSApp.terminate(nil)
            }
        }
    }

    public func closeCurrentTab() {
        guard let id = state.activeTabID else { return }
        state.performBatch {
            state.closeTab(id: id)
            reloadAllVisiblePanes()
        }
        restoreActivePaneFirstResponder()
    }

    private func restoreActivePaneFirstResponder() {
        if let activePV = workspaceGrid.activePaneView(for: state.activeTab) {
            window?.makeFirstResponder(activePV.browserView)
        }
    }

    public func reopenClosedTab() {
        state.performBatch {
            guard state.reopenLastClosedTab() != nil else {
                state.setStatus("没有可恢复的已关闭标签页", severity: .info)
                return
            }
            syncWorkspace()
            syncTabBar()
            syncToolbarAndStatus()
            reloadAllVisiblePanes()
        }
    }

    public func selectNextTab() {
        guard state.tabs.count > 1 else { return }
        state.performBatch {
            state.selectNextTab()
            reloadAllVisiblePanes()
        }
    }

    public func selectPreviousTab() {
        guard state.tabs.count > 1 else { return }
        state.performBatch {
            state.selectPreviousTab()
            reloadAllVisiblePanes()
        }
    }

    public func newFolder() {
        guard let pane = state.activePane else { return }
        if pane.isBrowsingArchive {
            state.setStatus("压缩包为只读虚拟目录，无法新建文件夹", severity: .info)
            return
        }
        if let cloudID = pane.activeCloudAccountID,
            let account = state.cloudAccount(id: cloudID)
        {
            let parentID = pane.cloudFolderID ?? account.rootFolderID
            let paneID = pane.id
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let name = await self.promptTextSheet(title: "新建文件夹", message: "输入文件夹名称", initial: "新建文件夹") else { return }
                self.createCloudFolder(name: name, account: account, parentFolderID: parentID, paneID: paneID)
            }
            return
        }
        if let srvID = pane.activeServerID,
            let cfg = resolveServerConfig(id: srvID)
        {
            let parentRemotePath = pane.remotePath ?? "/"
            let paneID = pane.id
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let name = await self.promptTextSheet(title: "新建文件夹", message: "输入文件夹名称", initial: "新建文件夹") else { return }
                self.createRemoteDirectory(name: name, config: cfg, parentRemotePath: parentRemotePath, paneID: paneID)
            }
            return
        }
        let dir = activeTargetDirectory(for: pane)
        let paneID = pane.id
        if supportsInlineCreationRename(in: pane) {
            let uniqueName = FileService.uniqueTarget(dir, "新建文件夹").lastPathComponent
            switch FileService.createNewFolder(at: dir, name: uniqueName) {
            case .success(let created):
                state.undoService.record(.createdCopies([created], label: "新建文件夹 \(uniqueName)"))
                state.setStatus("已创建文件夹：\(uniqueName)", severity: .success)
                reloadAndSelect(urls: [created], inPane: paneID, directory: dir, beginInlineRename: true)
            case .failure(let err):
                state.setStatus(err.message, severity: .error)
            }
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let name = await self.promptTextSheet(title: "新建文件夹", message: "输入文件夹名称", initial: "新建文件夹") else { return }
            switch FileService.createNewFolder(at: dir, name: name) {
            case .success(let created):
                self.state.undoService.record(.createdCopies([created], label: "新建文件夹 \(name)"))
                self.state.setStatus("已创建文件夹：\(name)", severity: .success)
                self.reloadAndSelect(urls: [created], inPane: paneID, directory: dir)
            case .failure(let err):
                self.state.setStatus(err.message, severity: .error)
            }
        }
    }

    public func newFile() {
        guard let pane = state.activePane else { return }
        if pane.activeCloudAccountID != nil || pane.activeServerID != nil || !pane.currentURL.isFileURL {
            state.setStatus("云端/远程目录不支持直接新建空白文件，请上传本地文件", severity: .info)
            return
        }
        let dir = activeTargetDirectory(for: pane)
        let paneID = pane.id
        if supportsInlineCreationRename(in: pane) {
            let uniqueName = FileService.uniqueTarget(dir, "untitled.txt").lastPathComponent
            switch FileService.createNewFile(at: dir, name: uniqueName) {
            case .success(let created):
                state.undoService.record(.createdCopies([created], label: "新建文件 \(uniqueName)"))
                state.setStatus("已创建文件：\(uniqueName)", severity: .success)
                reloadAndSelect(urls: [created], inPane: paneID, directory: dir, beginInlineRename: true)
            case .failure(let err):
                state.setStatus(err.message, severity: .error)
            }
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let name = await self.promptTextSheet(title: "新建文件", message: "输入文件名（含扩展名）", initial: "untitled.txt") else { return }
            switch FileService.createNewFile(at: dir, name: name) {
            case .success(let created):
                self.state.undoService.record(.createdCopies([created], label: "新建文件 \(name)"))
                self.state.setStatus("已创建文件：\(name)", severity: .success)
                self.reloadAndSelect(urls: [created], inPane: paneID, directory: dir)
            case .failure(let err):
                self.state.setStatus(err.message, severity: .error)
            }
        }
    }

    public func newFolderWithSelection() {
        guard let pane = state.activePane else { return }
        if pane.activeCloudAccountID != nil || pane.activeServerID != nil || !pane.currentURL.isFileURL {
            state.setStatus("云端/远程目录暂不支持用所选项目新建文件夹", severity: .info)
            return
        }
        let sel = activeSelection
        guard !sel.isEmpty else { return }
        if supportsInlineCreationRename(in: pane) {
            newFolderWithSelection(named: "新建文件夹", beginInlineRename: true)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard
                let name = await self.promptTextSheet(
                    title: "用所选项目新建文件夹",
                    message: "将 \(sel.count) 项移入新文件夹：",
                    initial: "新建文件夹"
                )
            else { return }
            self.newFolderWithSelection(named: name)
        }
    }

    public func newFolderWithSelection(named folderName: String) {
        newFolderWithSelection(named: folderName, beginInlineRename: false)
    }

    private func newFolderWithSelection(named folderName: String, beginInlineRename: Bool) {
        guard let pane = state.activePane else { return }
        if pane.activeCloudAccountID != nil || pane.activeServerID != nil || !pane.currentURL.isFileURL {
            state.setStatus("云端/远程目录暂不支持用所选项目新建文件夹", severity: .info)
            return
        }
        let sel = activeSelection
        guard !sel.isEmpty else { return }
        let dir = activeTargetDirectory(for: pane)
        let paneID = pane.id
        switch FileService.newFolderWithSelectionMoving(sel, in: dir, folderName: folderName) {
        case .success(let result):
            let label = "用所选项目新建文件夹 \(result.folder.lastPathComponent)"
            if !result.moved.isEmpty {
                state.undoService.record(
                    .composite(
                        [
                            .createdCopies([result.folder], label: label),
                            .moves(result.moved, label: label),
                        ],
                        label: label
                    )
                )
            } else {
                state.undoService.record(.createdCopies([result.folder], label: label))
            }
            state.setStatus("已移入新文件夹：\(result.folder.lastPathComponent)", severity: .success)
            reloadAndSelect(urls: [result.folder], inPane: paneID, directory: dir, beginInlineRename: beginInlineRename)
        case .failure(let err):
            state.setStatus(err.message, severity: .error)
        }
    }

    public func renameSelected() {
        if let pane = state.activePane, pane.isBrowsingArchive {
            state.setStatus("压缩包为只读虚拟目录，无法重命名条目", severity: .info)
            return
        }
        if let pane = state.activePane,
            pane.activeCloudAccountID == nil,
            pane.activeServerID == nil,
            (pane.viewMode == .list || pane.viewMode == .icons || pane.viewMode == .columns || pane.viewMode == .gallery),
            let pv = workspaceGrid.activePaneView(for: state.activeTab),
            pv.browserView.startInlineRename()
        {
            return
        }
        if let pane = state.activePane, pane.activeServerID != nil {
            renameRemoteEntry()
            return
        }
        guard let first = activeSelection.first else {
            state.setStatus("请先选择要重命名的条目", severity: .error)
            return
        }
        if let pane = state.activePane,
            let cloudID = pane.activeCloudAccountID,
            let account = state.cloudAccount(id: cloudID)
        {
            let paneID = pane.id
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let newName = await self.promptTextSheet(title: "重命名云端项目", message: "当前名称：\(first.name)", initial: first.name) else {
                    return
                }
                self.renameCloudEntry(first, to: newName, account: account, paneID: paneID)
            }
            return
        }
        let paneID = state.activePane?.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let newName = await self.promptTextSheet(title: "重命名", message: "当前名称：\(first.name)", initial: first.name) else { return }
            self.commitInlineRename(entry: first, to: newName, paneID: paneID)
        }
    }

    private func commitInlineRename(entry: FileEntry, to newName: String, paneID: UUID?) {
        if entry.isArchiveMember || (paneID.flatMap { pid in state.activeTab?.panes.first(where: { $0.id == pid })?.isBrowsingArchive } == true) {
            state.setStatus("压缩包为只读虚拟目录，无法重命名条目", severity: .info)
            return
        }
        if let pid = paneID,
            let pane = state.activeTab?.panes.first(where: { $0.id == pid }),
            let cloudID = pane.activeCloudAccountID,
            let account = state.cloudAccount(id: cloudID)
        {
            renameCloudEntry(entry, to: newName, account: account, paneID: pid)
            return
        }
        if let parsed = CloudLocationURL.parse(entry.url),
            let account = state.cloudAccount(id: parsed.accountID)
        {
            renameCloudEntry(entry, to: newName, account: account, paneID: paneID)
            return
        }
        switch FileService.rename(entry, to: newName) {
        case .success(let newURL):
            state.undoService.record(.renames([(entry.url, newURL)], label: "重命名 \(entry.name)"))
            state.setStatus("已重命名：\(newURL.lastPathComponent)", severity: .success)
            if let pid = paneID {
                reloadAndSelect(urls: [newURL], inPane: pid, directory: newURL.deletingLastPathComponent())
            }
        case .failure(let err):
            state.setStatus(err.message, severity: .error)
        }
    }

    private func commitInlineRenameInColumn(entry: FileEntry, to newName: String, paneID: UUID, depth: Int) {
        if entry.isArchiveMember {
            state.setStatus("压缩包为只读虚拟目录，无法重命名条目", severity: .info)
            return
        }
        if depth == 0 {
            commitInlineRename(entry: entry, to: newName, paneID: paneID)
            return
        }
        switch FileService.rename(entry, to: newName) {
        case .success(let newURL):
            state.undoService.record(.renames([(entry.url, newURL)], label: "重命名 \(entry.name)"))
            state.setStatus("已重命名：\(newURL.lastPathComponent)", severity: .success)
            if let pv = workspaceGrid.paneView(for: paneID) {
                let parentDir = entry.url.deletingLastPathComponent()
                pv.browserView.columnsView.reloadColumn(at: depth, directory: parentDir, selecting: newURL)
                let updatedSelection = pv.browserView.columnsView.selectedEntries
                handleSelectionChanged(paneID: paneID, entries: updatedSelection)
            } else {
                reloadPane(paneID)
            }
        case .failure(let err):
            state.setStatus(err.message, severity: .error)
        }
    }

    public func copySelected() {
        let sel = activeSelection
        guard !sel.isEmpty else { return }
        state.clipboardService.copy(sel.map(\.url))
        state.setStatus("已拷贝 \(sel.count) 个项目", severity: .info)
    }

    public func cutSelected() {
        if state.activePane?.isBrowsingArchive == true {
            state.setStatus("压缩包为只读虚拟目录，无法剪切（请使用拷贝或解压）", severity: .info)
            return
        }
        let sel = activeSelection
        guard !sel.isEmpty else { return }
        state.clipboardService.cut(sel.map(\.url))
        state.setStatus("已剪切 \(sel.count) 个项目（粘贴时移动）", severity: .info)
    }

    public func pasteHere(forceMove: Bool = false) {
        guard let pane = state.activePane else { return }
        let destination: PasteDestination
        if let hubID = ProjectHubLocationURL.parse(pane.currentURL) {
            destination = .projectHub(hubID: hubID)
        } else if pane.isBrowsingArchive {
            destination = .archive(
                archiveURL: pane.activeArchiveURL ?? pane.currentURL,
                internalPath: pane.archiveInternalPath
            )
        } else if let cloudID = pane.activeCloudAccountID,
            let account = state.cloudAccount(id: cloudID)
        {
            destination = .cloud(accountID: cloudID, folderID: pane.cloudFolderID ?? account.rootFolderID)
        } else if let serverID = pane.activeServerID,
            let cfg = resolveServerConfig(id: serverID)
        {
            destination = .remote(serverID: serverID, kind: cfg.kind, remotePath: pane.remotePath ?? "/")
        } else if pane.currentURL.isFileURL {
            destination = .local(directory: activeTargetDirectory(for: pane))
        } else {
            state.setStatus(
                GotooL10n.text("paste.status.unsupportedDestination", defaultValue: "Clipboard paste is not supported in this folder"),
                severity: .info
            )
            return
        }

        let payload = state.clipboardService.readPayload()
        let mode = state.clipboardService.effectiveModeForPaste(forceMove: forceMove)
        let expectedCutPaths = (mode == .cut && state.clipboardService.mode == .cut) ? state.clipboardService.activeCutPaths : []
        let plan = PasteRoutingService.plan(payload: payload, destination: destination, mode: mode)

        switch plan {
        case .blocked(let reason):
            switch reason {
            case .readOnlyArchive:
                state.setStatus(
                    GotooL10n.text("paste.status.readOnlyArchive", defaultValue: "Archives are read-only and cannot accept pasted items"),
                    severity: .info
                )
            case .emptyClipboard:
                state.setStatus(
                    GotooL10n.text("paste.status.emptyClipboard", defaultValue: "Nothing on clipboard to paste"),
                    severity: .info
                )
            case .unsupportedRemoteProtocol(let kind):
                state.setStatus(
                    String(
                        format: GotooL10n.text(
                            "paste.status.unsupportedRemoteProtocol",
                            defaultValue: "Clipboard paste is not supported for %@ remote folders"
                        ),
                        kind.rawValue
                    ),
                    severity: .info
                )
            case .noSupportedSources:
                state.setStatus(
                    GotooL10n.text("paste.status.noSupportedSources", defaultValue: "Clipboard items cannot be pasted into this destination"),
                    severity: .info
                )
            }
            return

        case .execute(let actions):
            for action in actions {
                executePasteRouteAction(action, paneID: pane.id, expectedCutPaths: expectedCutPaths)
            }
        }
    }

    private func executePasteRouteAction(
        _ action: PasteRouteAction,
        paneID: UUID,
        expectedCutPaths: Set<String>
    ) {
        switch action {
        case .materializeMediaToLocal(let payload, let dir):
            materializeClipboardMediaToLocal(payload, destination: dir, paneID: paneID)

        case .materializeAndUploadMediaToRemote(let payload, let serverID, let remotePath):
            guard let cfg = resolveServerConfig(id: serverID) else {
                state.setStatus(
                    GotooL10n.text("paste.error.missingRemoteServer", defaultValue: "Target remote server configuration not found"),
                    severity: .error
                )
                return
            }
            materializeClipboardMediaToRemote(payload, config: cfg, remotePath: remotePath, paneID: paneID)

        case .materializeAndUploadMediaToCloud(let payload, let accountID, let folderID):
            guard let account = state.cloudAccount(id: accountID) else {
                state.setStatus(
                    GotooL10n.text("paste.error.missingCloudAccount", defaultValue: "Target cloud drive account not found"),
                    severity: .error
                )
                return
            }
            materializeClipboardMediaToCloud(payload, account: account, folderID: folderID, paneID: paneID)

        case .extractArchivesToLocal(let archiveURLs, let dir):
            extractArchiveVirtualURLs(archiveURLs, to: dir)

        case .downloadCloudToLocal(let sources, let dir, let deleteSourceOnSuccess):
            downloadCloudSourcesToLocal(
                sources,
                toLocalDirectory: dir,
                deleteSourceOnSuccess: deleteSourceOnSuccess,
                expectedCutPaths: expectedCutPaths,
                paneID: paneID
            )

        case .downloadRemoteToLocal(let sources, let dir, let deleteSourceOnSuccess):
            downloadRemoteSourcesToLocal(
                sources,
                toLocalDirectory: dir,
                deleteSourceOnSuccess: deleteSourceOnSuccess,
                expectedCutPaths: expectedCutPaths,
                paneID: paneID
            )

        case .transferLocalToLocal(let localURLs, let dir, let isMove):
            let entries = localURLs.map { FileService.makeEntry(for: $0) }
            let enqueuedTasks = enqueueTransferWithConflictCheck(
                entries: entries,
                isMove: isMove,
                destination: dir
            ) { [weak self] delayedTasks in
                guard let self, !delayedTasks.isEmpty else { return }
                let msg =
                    isMove
                    ? String(
                        format: GotooL10n.text("paste.status.queuedLocalMove", defaultValue: "Queued move of %lld items to %@"),
                        Int64(localURLs.count),
                        dir.lastPathComponent
                    )
                    : String(
                        format: GotooL10n.text("paste.status.queuedLocalPaste", defaultValue: "Queued paste of %lld items to %@"),
                        Int64(localURLs.count),
                        dir.lastPathComponent
                    )
                self.state.setStatus(msg, severity: .info)
                if !expectedCutPaths.isEmpty {
                    self.observeCutCompletion(for: delayedTasks, expectedCutPaths: expectedCutPaths)
                }
            }
            if !enqueuedTasks.isEmpty {
                let msg =
                    isMove
                    ? String(
                        format: GotooL10n.text("paste.status.queuedLocalMove", defaultValue: "Queued move of %lld items to %@"),
                        Int64(localURLs.count),
                        dir.lastPathComponent
                    )
                    : String(
                        format: GotooL10n.text("paste.status.queuedLocalPaste", defaultValue: "Queued paste of %lld items to %@"),
                        Int64(localURLs.count),
                        dir.lastPathComponent
                    )
                state.setStatus(msg, severity: .info)
                if !expectedCutPaths.isEmpty {
                    observeCutCompletion(for: enqueuedTasks, expectedCutPaths: expectedCutPaths)
                }
            }

        case .uploadLocalToRemote(let localURLs, let serverID, let remotePath, let deleteSourceOnSuccess):
            guard let cfg = resolveServerConfig(id: serverID) else {
                state.setStatus(
                    GotooL10n.text("paste.error.missingRemoteServer", defaultValue: "Target remote server configuration not found"),
                    severity: .error
                )
                return
            }
            let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
            let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)
            state.setStatus(
                GotooL10n.text("paste.status.checkingRemoteConflicts", defaultValue: "Checking remote folder conflicts…"),
                severity: .info
            )
            startRemoteUploadWithConflictCheck(
                urls: localURLs,
                config: cfg,
                parentPath: remotePath,
                password: pwd,
                tailscaleRoute: tailscaleRoute,
                paneID: paneID,
                policyOption: state.settings.defaultConflictPolicy,
                deleteSourceOnSuccess: deleteSourceOnSuccess,
                expectedCutPaths: expectedCutPaths
            )

        case .moveSameServerRemote(let sources, let serverID, let destRemotePath):
            guard let cfg = resolveServerConfig(id: serverID) else {
                state.setStatus(
                    GotooL10n.text("paste.error.missingRemoteServer", defaultValue: "Target remote server configuration not found"),
                    severity: .error
                )
                return
            }
            moveSameServerRemoteSources(
                sources,
                config: cfg,
                destinationRemotePath: destRemotePath,
                paneID: paneID,
                expectedCutPaths: expectedCutPaths
            )

        case .stagedCopyRemoteToRemote(let sources, let destServerID, let destRemotePath, let deleteSourceOnSuccess):
            guard let cfg = resolveServerConfig(id: destServerID) else {
                state.setStatus(
                    GotooL10n.text("paste.error.missingRemoteServer", defaultValue: "Target remote server configuration not found"),
                    severity: .error
                )
                return
            }
            stagedTransferRemoteToRemote(
                sources,
                destinationConfig: cfg,
                destinationRemotePath: destRemotePath,
                paneID: paneID,
                deleteSourceOnSuccess: deleteSourceOnSuccess,
                expectedCutPaths: expectedCutPaths
            )

        case .stagedCloudToRemote(let sources, let destServerID, let destRemotePath, let deleteSourceOnSuccess):
            guard let cfg = resolveServerConfig(id: destServerID) else {
                state.setStatus(
                    GotooL10n.text("paste.error.missingRemoteServer", defaultValue: "Target remote server configuration not found"),
                    severity: .error
                )
                return
            }
            stagedTransferCloudToRemote(
                sources,
                config: cfg,
                remotePath: destRemotePath,
                paneID: paneID,
                deleteSourceOnSuccess: deleteSourceOnSuccess,
                expectedCutPaths: expectedCutPaths
            )

        case .uploadLocalToCloud(let localURLs, let accountID, let folderID, let deleteSourceOnSuccess):
            guard let account = state.cloudAccount(id: accountID) else {
                state.setStatus(
                    GotooL10n.text("paste.error.missingCloudAccount", defaultValue: "Target cloud drive account not found"),
                    severity: .error
                )
                return
            }
            uploadLocalURLsToCloud(
                localURLs,
                account: account,
                folderID: folderID,
                paneID: paneID,
                deleteSourceOnSuccess: deleteSourceOnSuccess,
                expectedCutPaths: expectedCutPaths
            )

        case .copySameAccountCloud(let urls, let accountID, let folderID):
            guard let account = state.cloudAccount(id: accountID) else {
                state.setStatus(
                    GotooL10n.text("paste.error.missingCloudAccount", defaultValue: "Target cloud drive account not found"),
                    severity: .error
                )
                return
            }
            copyCloudURLs(urls, toAccount: account, folderID: folderID, paneID: paneID)

        case .moveSameAccountCloud(let urls, let accountID, let folderID):
            guard let account = state.cloudAccount(id: accountID) else {
                state.setStatus(
                    GotooL10n.text("paste.error.missingCloudAccount", defaultValue: "Target cloud drive account not found"),
                    severity: .error
                )
                return
            }
            moveCloudURLs(urls, toAccount: account, folderID: folderID, paneID: paneID) { [weak self] succeeded in
                guard let self else { return }
                self.consumeCutIfAllSucceeded(
                    completedCount: succeeded ? urls.count : 0,
                    totalCount: urls.count,
                    failedCount: succeeded ? 0 : 1,
                    wasCancelled: false,
                    expectedCutPaths: expectedCutPaths
                )
            }

        case .stagedCloudToCloud(let sources, let destAccountID, let destFolderID, let deleteSourceOnSuccess):
            guard let account = state.cloudAccount(id: destAccountID) else {
                state.setStatus(
                    GotooL10n.text("paste.error.missingCloudAccount", defaultValue: "Target cloud drive account not found"),
                    severity: .error
                )
                return
            }
            stagedTransferCloudToCloud(
                sources,
                destinationAccount: account,
                destinationFolderID: destFolderID,
                paneID: paneID,
                deleteSourceOnSuccess: deleteSourceOnSuccess,
                expectedCutPaths: expectedCutPaths
            )

        case .stagedRemoteToCloud(let sources, let destAccountID, let destFolderID, let deleteSourceOnSuccess):
            guard let account = state.cloudAccount(id: destAccountID) else {
                state.setStatus(
                    GotooL10n.text("paste.error.missingCloudAccount", defaultValue: "Target cloud drive account not found"),
                    severity: .error
                )
                return
            }
            stagedTransferRemoteToCloud(
                sources,
                account: account,
                folderID: destFolderID,
                paneID: paneID,
                deleteSourceOnSuccess: deleteSourceOnSuccess,
                expectedCutPaths: expectedCutPaths
            )

        case .pinURLsToProjectHub(let hubID, let urls):
            pinURLsToProjectHub(urls, hubID: hubID)

        case .addWebBookmarks(let urls, let collectionID):
            for url in urls {
                state.addBookmark(url: url, collectionID: collectionID)
            }
            if !urls.isEmpty {
                state.setStatus(
                    String(
                        format: GotooL10n.text("bookmark.status.addedLinksFormat", defaultValue: "Bookmarked %lld web link(s)"),
                        Int64(urls.count)
                    ),
                    severity: .info
                )
            }
        }
    }

    private func consumeCutIfAllSucceeded(
        completedCount: Int,
        totalCount: Int,
        failedCount: Int,
        wasCancelled: Bool,
        expectedCutPaths: Set<String>
    ) {
        if PasteRoutingService.shouldConsumeCut(
            completedCount: completedCount,
            totalCount: totalCount,
            failedCount: failedCount,
            wasCancelled: wasCancelled,
            expectedCutPaths: expectedCutPaths,
            currentCutPaths: state.clipboardService.activeCutPaths
        ) {
            state.clipboardService.consumeCut()
        }
    }

    private func resolveRemoteEntry(for source: RemotePasteSource) -> FileEntry {
        let allEntries = state.tabs.flatMap(\.panes).flatMap(\.entries)
        if let matched = allEntries.first(where: { $0.url == source.url }) {
            return matched
        }
        return FileEntry(
            url: source.url,
            name: source.filename,
            isDirectory: false,
            isRemote: true
        )
    }

    private func resolveCloudEntry(for source: CloudPasteSource) -> FileEntry {
        let allEntries = state.tabs.flatMap(\.panes).flatMap(\.entries)
        if let matched = allEntries.first(where: { $0.url == source.url }) {
            return matched
        }
        return FileEntry(
            url: source.url,
            name: source.remoteID,
            isDirectory: false,
            isRemote: true,
            remoteID: source.remoteID,
            cloudSyncState: .cloudOnly
        )
    }

    private func materializeClipboardMediaToLocal(_ payload: ClipboardPayload, destination: URL, paneID: UUID) {
        switch PasteRoutingService.materializeMedia(payload, in: destination) {
        case .success(let createdURL):
            let label = String(
                format: GotooL10n.text("paste.undo.clipboardFile", defaultValue: "Paste clipboard file %@"),
                createdURL.lastPathComponent
            )
            state.undoService.record(.createdCopies([createdURL], label: label))
            state.setStatus(
                String(
                    format: GotooL10n.text("paste.status.pastedClipboardMedia", defaultValue: "Pasted clipboard content: %@"),
                    createdURL.lastPathComponent
                ),
                severity: .success
            )
            reloadAndSelect(urls: [createdURL], inPane: paneID, directory: destination, beginInlineRename: false)
        case .failure(let err):
            state.setStatus(err.message, severity: .error)
        }
    }

    private func materializeClipboardMediaToRemote(
        _ payload: ClipboardPayload,
        config cfg: ServerConnectionConfig,
        remotePath: String,
        paneID: UUID
    ) {
        do {
            let stagingDir = try PasteRoutingService.makeTemporaryStagingDirectory(prefix: "GotooClipboardRemote")
            switch PasteRoutingService.materializeMedia(payload, in: stagingDir) {
            case .success(let stagedFile):
                let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
                let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)
                state.setStatus(
                    String(
                        format: GotooL10n.text("paste.status.uploadingClipboardMedia", defaultValue: "Uploading clipboard content: %@…"),
                        stagedFile.lastPathComponent
                    ),
                    severity: .info
                )
                startRemoteUploadWithConflictCheck(
                    urls: [stagedFile],
                    config: cfg,
                    parentPath: remotePath,
                    password: pwd,
                    tailscaleRoute: tailscaleRoute,
                    paneID: paneID,
                    policyOption: state.settings.defaultConflictPolicy,
                    cleanupStagingDir: stagingDir
                )
            case .failure(let err):
                PasteRoutingService.cleanupStagingDirectory(stagingDir)
                state.setStatus(err.message, severity: .error)
            }
        } catch {
            let action = GotooL10n.text("paste.action.prepareClipboardUpload", defaultValue: "Prepare clipboard upload")
            state.setStatus(UserFacingErrorMapper.fileOpError(from: error, action: action).message, severity: .error)
        }
    }

    private func materializeClipboardMediaToCloud(
        _ payload: ClipboardPayload,
        account: CloudDriveAccount,
        folderID: String,
        paneID: UUID
    ) {
        do {
            let stagingDir = try PasteRoutingService.makeTemporaryStagingDirectory(prefix: "GotooClipboardCloud")
            switch PasteRoutingService.materializeMedia(payload, in: stagingDir) {
            case .success(let stagedFile):
                let targetFolderID = folderID.isEmpty ? account.rootFolderID : folderID
                let service = state.cloudDriveService
                let destURL = CloudLocationURL.make(provider: account.provider, accountID: account.id, remoteID: targetFolderID)
                state.setStatus(
                    String(
                        format: GotooL10n.text("paste.status.uploadingClipboardMedia", defaultValue: "Uploading clipboard content: %@…"),
                        stagedFile.lastPathComponent
                    ),
                    severity: .info
                )
                let taskTitle = String(
                    format: GotooL10n.text("paste.task.uploadClipboardToCloud", defaultValue: "Upload clipboard content to %@: %@"),
                    account.displayName,
                    stagedFile.lastPathComponent
                )
                _ = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                    kind: .upload,
                    title: taskTitle,
                    destination: destURL
                ) { [weak self] taskItem, onProgress in
                    defer { PasteRoutingService.cleanupStagingDirectory(stagingDir) }
                    let res = await service.uploadFile(
                        account: account,
                        localURL: stagedFile,
                        parentFolderID: targetFolderID,
                        filename: stagedFile.lastPathComponent,
                        onProgress: onProgress,
                        onTaskCreated: { urlTask in
                            taskItem.bindURLSessionTask(urlTask)
                        }
                    )
                    let opRes = res.map { _ in () }
                    await MainActor.run { [weak self] in
                        guard let self, !taskItem.isCancelled else { return }
                        switch opRes {
                        case .success:
                            self.state.setStatus(
                                String(
                                    format: GotooL10n.text(
                                        "paste.status.uploadedClipboardMedia",
                                        defaultValue: "Uploaded clipboard content: %@"
                                    ),
                                    stagedFile.lastPathComponent
                                ),
                                severity: .success
                            )
                            self.reloadPane(paneID)
                        case .failure(let err):
                            self.state.setStatus(err.message, severity: .error)
                        }
                    }
                    return opRes
                }
            case .failure(let err):
                PasteRoutingService.cleanupStagingDirectory(stagingDir)
                state.setStatus(err.message, severity: .error)
            }
        } catch {
            let action = GotooL10n.text("paste.action.prepareClipboardUpload", defaultValue: "Prepare clipboard upload")
            state.setStatus(UserFacingErrorMapper.fileOpError(from: error, action: action).message, severity: .error)
        }
    }

    private func downloadRemoteSourcesToLocal(
        _ sources: [RemotePasteSource],
        toLocalDirectory destination: URL,
        deleteSourceOnSuccess: Bool,
        expectedCutPaths: Set<String>,
        paneID: UUID
    ) {
        struct DownloadItem: Sendable {
            let source: RemotePasteSource
            let entry: FileEntry
            let config: ServerConnectionConfig
            let password: String?
            let tailscaleRoute: TailscaleDialRoute?
        }

        let resolvedItems: [DownloadItem] = sources.compactMap { source in
            guard let cfg = resolveServerConfig(id: source.serverID) else { return nil }
            let entry = resolveRemoteEntry(for: source)
            let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
            let route = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)
            return DownloadItem(source: source, entry: entry, config: cfg, password: pwd, tailscaleRoute: route)
        }
        guard !resolvedItems.isEmpty else {
            state.setStatus(
                GotooL10n.text("paste.error.missingSourceRemoteServer", defaultValue: "Source remote server configuration not found"),
                severity: .error
            )
            return
        }

        let policyOption = state.settings.defaultConflictPolicy
        Task { @MainActor [weak self] in
            guard let self else { return }
            let existingByName = self.localExistingEntriesByName(in: destination)
            guard
                let planned = await RemoteTransferConflictPlanner.resolveAsync(
                    in: self.window,
                    items: resolvedItems,
                    nameForItem: { [weak self] item in
                        self?.sanitizedLocalDownloadFilename(item.entry.name) ?? item.source.filename
                    },
                    entryForItem: { $0.entry },
                    existingByName: existingByName,
                    policyOption: policyOption
                )
            else {
                self.state.setStatus(
                    GotooL10n.text("paste.status.downloadCancelled", defaultValue: "Paste download cancelled"),
                    severity: .info
                )
                return
            }
            guard !planned.isEmpty else {
                self.state.setStatus(
                    GotooL10n.text("paste.status.allDownloadsSkipped", defaultValue: "Skipped all conflicting download items"),
                    severity: .info
                )
                return
            }
            let queuedStatus =
                deleteSourceOnSuccess
                ? String(
                    format: GotooL10n.text("paste.status.queuedRemoteMoveToLocal", defaultValue: "Queued move of %lld remote items to %@"),
                    Int64(planned.count),
                    destination.lastPathComponent
                )
                : String(
                    format: GotooL10n.text(
                        "paste.status.queuedRemoteDownloadToLocal",
                        defaultValue: "Queued download of %lld remote items to %@"
                    ),
                    Int64(planned.count),
                    destination.lastPathComponent
                )
            self.state.setStatus(queuedStatus, severity: .info)
            _ = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                kind: .download,
                title: queuedStatus,
                destination: destination
            ) { [weak self] taskItem, onProgress in
                enum DownloadOutcome: Sendable {
                    case succeeded(DownloadItem)
                    case failed(message: String, errorEntry: TaskQueue.TaskErrorEntry?)
                    case cancelled
                }

                let outerLimit =
                    planned.map { PasteRoutingService.defaultBatchConcurrency(for: $0.item.config.kind) }.min()
                    ?? FTPService.defaultMaxConcurrency
                let effectiveOuterConcurrency = max(1, min(outerLimit, planned.count))
                let innerFolderConcurrency: Int? = effectiveOuterConcurrency > 1 ? 1 : nil
                let processRegistry = ActiveTransferRegistry<ObjectIdentifier, Process>.makeSubprocessRegistry()
                let urlTaskRegistry = ActiveTransferRegistry<Int, URLSessionTask>.makeURLSessionTaskRegistry()
                processRegistry.bind(to: taskItem)
                urlTaskRegistry.bind(to: taskItem)
                let progressAggregator = ConcurrentRatioProgressAggregator(itemCount: planned.count, onProgress: onProgress)

                var outcomes: [(index: Int, outcome: DownloadOutcome)] = []
                outcomes.reserveCapacity(planned.count)
                var nextIndex = 0
                var cancelled = false

                await withTaskGroup(of: (Int, DownloadOutcome).self) { group in
                    func waitWhilePaused() async -> Bool {
                        while taskItem.isPaused && !taskItem.isCancelled && !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(50))
                        }
                        return !taskItem.isCancelled && !Task.isCancelled
                    }

                    func enqueueOne(into group: inout TaskGroup<(Int, DownloadOutcome)>, index idx: Int) {
                        let plan = planned[idx]
                        group.addTask {
                            if taskItem.isCancelled || Task.isCancelled {
                                return (idx, .cancelled)
                            }
                            let localTarget = destination.appendingPathComponent(plan.resolvedName)
                            guard localTarget.deletingLastPathComponent().standardizedFileURL == destination.standardizedFileURL else {
                                let msg = String(
                                    format: GotooL10n.text("paste.error.unsafeTargetPath", defaultValue: "%@: unsafe target path"),
                                    plan.item.entry.name
                                )
                                return (idx, .failed(message: msg, errorEntry: nil))
                            }
                            let itemProgress: @Sendable (Double, Int64, Int64) -> Void = { ratio, done, bytes in
                                progressAggregator.update(index: idx, ratio: ratio, bytesCompleted: done, bytesTotal: bytes)
                            }
                            let res = await PasteRoutingService.downloadRemoteItem(
                                config: plan.item.config,
                                remotePath: plan.item.source.remotePath,
                                isDirectory: plan.item.entry.isDirectory,
                                password: plan.item.password,
                                tailscaleRoute: plan.item.tailscaleRoute,
                                to: localTarget,
                                taskItem: taskItem,
                                maxConcurrency: innerFolderConcurrency,
                                processRegistry: processRegistry,
                                urlTaskRegistry: urlTaskRegistry,
                                onProgress: itemProgress
                            )
                            if taskItem.isCancelled || Task.isCancelled {
                                return (idx, .cancelled)
                            }
                            switch res {
                            case .success:
                                progressAggregator.markCompleted(index: idx)
                                return (idx, .succeeded(plan.item))
                            case .failure(let err):
                                let entry = TaskQueue.TaskErrorEntry(
                                    itemName: plan.item.entry.name,
                                    sourcePath: plan.item.source.remotePath,
                                    message: err.message
                                )
                                return (idx, .failed(message: "\(plan.item.entry.name): \(err.message)", errorEntry: entry))
                            }
                        }
                    }

                    while nextIndex < effectiveOuterConcurrency && !taskItem.isCancelled && !Task.isCancelled {
                        guard await waitWhilePaused() else {
                            cancelled = true
                            break
                        }
                        enqueueOne(into: &group, index: nextIndex)
                        nextIndex += 1
                    }

                    while let pair = await group.next() {
                        outcomes.append(pair)
                        if taskItem.isCancelled || Task.isCancelled {
                            cancelled = true
                            group.cancelAll()
                            continue
                        }
                        if nextIndex < planned.count {
                            if await waitWhilePaused() {
                                enqueueOne(into: &group, index: nextIndex)
                                nextIndex += 1
                            } else {
                                cancelled = true
                                group.cancelAll()
                            }
                        }
                    }
                }

                if cancelled || taskItem.isCancelled || Task.isCancelled {
                    return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                }

                outcomes.sort { $0.index < $1.index }
                var succeededItems: [DownloadItem] = []
                var failures: [String] = []
                var errorEntries: [TaskQueue.TaskErrorEntry] = []
                for entry in outcomes {
                    switch entry.outcome {
                    case .succeeded(let item):
                        succeededItems.append(item)
                    case .failed(let message, let errorEntry):
                        failures.append(message)
                        if let errorEntry {
                            errorEntries.append(errorEntry)
                        }
                    case .cancelled:
                        return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                    }
                }

                if !failures.isEmpty {
                    taskItem.stagedErrorEntries = errorEntries
                    await MainActor.run { [weak self] in
                        if !taskItem.isCancelled {
                            self?.state.setStatus(
                                failures.first ?? GotooL10n.text("paste.error.remoteDownloadFailed", defaultValue: "Remote download failed"),
                                severity: .error
                            )
                            if !succeededItems.isEmpty {
                                self?.reloadPane(paneID)
                            }
                        }
                    }
                    return .failure(FileOpError(message: failures.joined(separator: "\n")))
                }

                if deleteSourceOnSuccess && !taskItem.isCancelled && !Task.isCancelled {
                    var serverOrder: [UUID] = []
                    var groupedByServer: [UUID: [DownloadItem]] = [:]
                    for item in succeededItems {
                        if groupedByServer[item.config.id] == nil {
                            serverOrder.append(item.config.id)
                        }
                        groupedByServer[item.config.id, default: []].append(item)
                    }
                    var deleteFailures: [String] = []
                    for serverID in serverOrder {
                        guard let groupItems = groupedByServer[serverID], let first = groupItems.first else { continue }
                        let targets = groupItems.map {
                            PasteRoutingService.RemoteDeleteTarget(
                                remotePath: $0.source.remotePath,
                                isDirectory: $0.entry.isDirectory,
                                isSymlink: $0.entry.isSymlink,
                                name: $0.entry.name
                            )
                        }
                        let delRes = await PasteRoutingService.deleteRemoteItemsBatch(
                            config: first.config,
                            targets: targets,
                            password: first.password,
                            tailscaleRoute: first.tailscaleRoute,
                            isCancelled: { taskItem.isCancelled }
                        )
                        if delRes.wasCancelled || taskItem.isCancelled || Task.isCancelled {
                            return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                        }
                        for failure in delRes.failures {
                            deleteFailures.append("\(failure.name): \(failure.error.message)")
                        }
                    }
                    if !deleteFailures.isEmpty {
                        await MainActor.run { [weak self] in
                            self?.reloadPane(paneID)
                            self?.state.setStatus(
                                String(
                                    format: GotooL10n.text(
                                        "paste.error.deleteRemoteSourceFailed",
                                        defaultValue: "Downloaded locally, but failed to delete remote source: %@"
                                    ),
                                    deleteFailures.first ?? ""
                                ),
                                severity: .error
                            )
                        }
                        return .failure(FileOpError(message: deleteFailures.joined(separator: "\n")))
                    }
                }

                progressAggregator.finishAll()
                await MainActor.run { [weak self] in
                    guard let self, !taskItem.isCancelled else { return }
                    if deleteSourceOnSuccess {
                        self.consumeCutIfAllSucceeded(
                            completedCount: succeededItems.count,
                            totalCount: planned.count,
                            failedCount: 0,
                            wasCancelled: taskItem.isCancelled,
                            expectedCutPaths: expectedCutPaths
                        )
                        self.reloadAllVisiblePanes()
                        self.state.setStatus(
                            String(
                                format: GotooL10n.text("paste.status.movedRemoteToLocal", defaultValue: "Moved %lld remote items to %@"),
                                Int64(succeededItems.count),
                                destination.lastPathComponent
                            ),
                            severity: .success
                        )
                    } else {
                        self.reloadPane(paneID)
                        self.state.setStatus(
                            String(
                                format: GotooL10n.text(
                                    "paste.status.downloadedRemoteToLocal",
                                    defaultValue: "Downloaded %lld remote items to %@"
                                ),
                                Int64(succeededItems.count),
                                destination.lastPathComponent
                            ),
                            severity: .success
                        )
                    }
                }
                return .success(())
            }
        }
    }

    private func moveSameServerRemoteSources(
        _ sources: [RemotePasteSource],
        config cfg: ServerConnectionConfig,
        destinationRemotePath: String,
        paneID: UUID,
        expectedCutPaths: Set<String>
    ) {
        struct MoveCandidate: Sendable {
            let source: RemotePasteSource
            let entry: FileEntry
        }

        let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
        let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)
        let policyOption = state.settings.defaultConflictPolicy
        let entriesBySource = sources.map { MoveCandidate(source: $0, entry: resolveRemoteEntry(for: $0)) }
        state.setStatus(
            GotooL10n.text("paste.status.checkingRemoteConflicts", defaultValue: "Checking remote folder conflicts…"),
            severity: .info
        )

        Task { [weak self] in
            let existingEntries = await PasteRoutingService.listRemoteEntries(
                config: cfg,
                remotePath: destinationRemotePath,
                password: pwd,
                tailscaleRoute: tailscaleRoute
            )
            await Task { @MainActor [weak self] in
                guard let self else { return }
                let existingByName = Dictionary(existingEntries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
                guard
                    let planned = await RemoteTransferConflictPlanner.resolveAsync(
                        in: self.window,
                        items: entriesBySource,
                        nameForItem: { $0.entry.name },
                        entryForItem: { $0.entry },
                        existingByName: existingByName,
                        policyOption: policyOption
                    )
                else {
                    self.state.setStatus(
                        GotooL10n.text("paste.status.remoteMoveCancelled", defaultValue: "Remote move cancelled"),
                        severity: .info
                    )
                    return
                }
                guard !planned.isEmpty else {
                    self.state.setStatus(
                        GotooL10n.text("paste.status.allMovesSkipped", defaultValue: "Skipped all conflicting move items"),
                        severity: .info
                    )
                    return
                }
                let moveTargets = planned.map {
                    (
                        fromPath: $0.item.source.remotePath,
                        toPath: self.joinedRemotePath(parent: destinationRemotePath, child: $0.resolvedName),
                        name: $0.item.entry.name
                    )
                }
                let moveTitle = String(
                    format: GotooL10n.text("paste.task.remoteMove", defaultValue: "Move %lld remote items in %@"),
                    Int64(moveTargets.count),
                    cfg.name
                )
                self.state.setStatus(moveTitle, severity: .info)
                _ = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                    kind: .move,
                    title: moveTitle,
                    destination: FileManager.default.temporaryDirectory
                ) { [weak self] taskItem, onProgress in
                    let batchTargets = moveTargets.map {
                        PasteRoutingService.RemoteMoveTarget(fromPath: $0.fromPath, toPath: $0.toPath, name: $0.name)
                    }
                    let batchResult = await PasteRoutingService.moveRemoteItemsBatch(
                        config: cfg,
                        targets: batchTargets,
                        password: pwd,
                        tailscaleRoute: tailscaleRoute,
                        taskItem: taskItem,
                        onProgress: onProgress
                    )
                    if batchResult.wasCancelled || taskItem.isCancelled || Task.isCancelled {
                        return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                    }
                    let completed = batchResult.succeededCount
                    let failures = batchResult.failures.map { "\($0.name): \($0.error.message)" }
                    let errorEntries = batchResult.failures.map {
                        TaskQueue.TaskErrorEntry(itemName: $0.name, sourcePath: $0.sourcePath, message: $0.error.message)
                    }
                    if !failures.isEmpty {
                        taskItem.stagedErrorEntries = errorEntries
                        await MainActor.run { [weak self] in
                            if !taskItem.isCancelled {
                                self?.state.setStatus(
                                    failures.first ?? GotooL10n.text("paste.error.remoteMoveFailed", defaultValue: "Remote move failed"),
                                    severity: .error
                                )
                                if completed > 0 {
                                    self?.reloadAllVisiblePanes()
                                }
                            }
                        }
                        return .failure(FileOpError(message: failures.joined(separator: "\n")))
                    }
                    await MainActor.run { [weak self] in
                        guard let self, !taskItem.isCancelled else { return }
                        self.consumeCutIfAllSucceeded(
                            completedCount: completed,
                            totalCount: moveTargets.count,
                            failedCount: 0,
                            wasCancelled: taskItem.isCancelled,
                            expectedCutPaths: expectedCutPaths
                        )
                        self.reloadAllVisiblePanes()
                        self.state.setStatus(
                            String(
                                format: GotooL10n.text("paste.status.remoteMoveCompleted", defaultValue: "Moved %lld items in %@"),
                                Int64(completed),
                                cfg.name
                            ),
                            severity: .success
                        )
                    }
                    return .success(())
                }
            }.value
        }
    }

    private struct PlannedRemoteStagedTarget<Item: Sendable>: Sendable {
        let item: Item
        let remoteTarget: String
        let stagedName: String
    }

    private enum StagedTransferProgressMode: Sendable {
        case direct
        case weightedTwoPhase
    }

    private struct StagedTransferConfiguration: Sendable {
        let stagingDirectoryPrefix: String
        let taskKind: TaskQueue.Kind
        let destinationURL: URL
        let destinationDisplayName: String
        let paneID: UUID
        let deleteSourceOnSuccess: Bool
        let expectedCutPaths: Set<String>
        let progressMode: StagedTransferProgressMode
        let trackStagedErrorEntries: Bool
        let reloadPaneOnPartialFailure: Bool
        let reportDeleteFailures: Bool
        let maxConcurrency: Int
    }

    private struct StagedTransferWorkerContext: Sendable {
        let taskItem: TaskQueue.TaskItem
        let innerConcurrency: Int?
        let processRegistry: ActiveTransferRegistry<ObjectIdentifier, Process>
        let urlTaskRegistry: ActiveTransferRegistry<Int, URLSessionTask>
    }

    private func planRemoteStagedTransfer<Item: Sendable>(
        items: [Item],
        entryForItem: @escaping @Sendable (Item) -> FileEntry,
        destinationConfig: ServerConnectionConfig,
        destinationRemotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        onPlanned: @escaping @MainActor ([PlannedRemoteStagedTarget<Item>]) -> Void
    ) {
        let policyOption = state.settings.defaultConflictPolicy
        state.setStatus(
            GotooL10n.text("paste.status.checkingRemoteConflicts", defaultValue: "Checking remote folder conflicts…"),
            severity: .info
        )

        Task { [weak self] in
            let existingEntries = await PasteRoutingService.listRemoteEntries(
                config: destinationConfig,
                remotePath: destinationRemotePath,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
            await Task { @MainActor [weak self] in
                guard let self else { return }
                let existingByName = Dictionary(existingEntries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
                guard
                    let planned = await RemoteTransferConflictPlanner.resolveAsync(
                        in: self.window,
                        items: items,
                        nameForItem: { entryForItem($0).name },
                        entryForItem: entryForItem,
                        existingByName: existingByName,
                        policyOption: policyOption
                    )
                else {
                    self.state.setStatus(
                        GotooL10n.text("paste.status.transferCancelled", defaultValue: "Transfer cancelled"),
                        severity: .info
                    )
                    return
                }
                guard !planned.isEmpty else {
                    self.state.setStatus(
                        GotooL10n.text("paste.status.allTransfersSkipped", defaultValue: "Skipped all conflicting transfer items"),
                        severity: .info
                    )
                    return
                }
                let targets = planned.map {
                    PlannedRemoteStagedTarget(
                        item: $0.item,
                        remoteTarget: self.joinedRemotePath(parent: destinationRemotePath, child: $0.resolvedName),
                        stagedName: self.sanitizedLocalDownloadFilename($0.resolvedName)
                    )
                }
                onPlanned(targets)
            }.value
        }
    }

    private enum StagedRemoteTransferOutcome<Item: Sendable>: Sendable {
        case succeeded(Item)
        case failed(message: String, errorEntry: TaskQueue.TaskErrorEntry?)
        case cancelled
    }

    private func enqueueStagedTransfer<Item: Sendable>(
        items: [Item],
        configuration: StagedTransferConfiguration,
        stagedFilename: @escaping @Sendable (Item) -> String,
        itemName: @escaping @Sendable (Item) -> String,
        sourcePath: (@Sendable (Item) -> String)? = nil,
        download: @escaping @Sendable (Item, URL, StagedTransferWorkerContext, @escaping @Sendable (Double, Int64, Int64) -> Void) async -> OpResult,
        upload: @escaping @Sendable (Item, URL, StagedTransferWorkerContext, @escaping @Sendable (Double, Int64, Int64) -> Void) async -> OpResult,
        deleteSource: (@Sendable (Item, TaskQueue.TaskItem) async -> OpResult)? = nil,
        deleteSourcesBatch: (@Sendable ([Item], TaskQueue.TaskItem) async -> (failures: [String], wasCancelled: Bool))? = nil
    ) {
        let transferTitle = String(
            format: GotooL10n.text("paste.task.stagedRemoteTransfer", defaultValue: "Transfer %lld items to %@"),
            Int64(items.count),
            configuration.destinationDisplayName
        )
        state.setStatus(transferTitle, severity: .info)

        _ = TaskQueue.shared.enqueueAsyncRemoteTransfer(
            kind: configuration.taskKind,
            title: transferTitle,
            destination: configuration.destinationURL
        ) { [weak self] taskItem, onProgress in
            typealias StagedOutcome = StagedRemoteTransferOutcome<Item>

            let stagingDir: URL
            do {
                stagingDir = try PasteRoutingService.makeTemporaryStagingDirectory(prefix: configuration.stagingDirectoryPrefix)
            } catch {
                let action = GotooL10n.text("paste.action.createStagingDir", defaultValue: "Create temporary staging folder")
                return .failure(UserFacingErrorMapper.fileOpError(from: error, action: action))
            }
            defer { PasteRoutingService.cleanupStagingDirectory(stagingDir) }

            let effectiveOuterConcurrency = max(1, min(configuration.maxConcurrency, items.count))
            let innerConcurrency: Int? = effectiveOuterConcurrency > 1 ? 1 : nil
            let processRegistry = ActiveTransferRegistry<ObjectIdentifier, Process>.makeSubprocessRegistry()
            let urlTaskRegistry = ActiveTransferRegistry<Int, URLSessionTask>.makeURLSessionTaskRegistry()
            processRegistry.bind(to: taskItem)
            urlTaskRegistry.bind(to: taskItem)
            let workerContext = StagedTransferWorkerContext(
                taskItem: taskItem,
                innerConcurrency: innerConcurrency,
                processRegistry: processRegistry,
                urlTaskRegistry: urlTaskRegistry
            )
            let progressAggregator = ConcurrentRatioProgressAggregator(itemCount: items.count, onProgress: onProgress)

            var outcomes: [(index: Int, outcome: StagedOutcome)] = []
            outcomes.reserveCapacity(items.count)
            var nextIndex = 0
            var cancelled = false

            await withTaskGroup(of: (Int, StagedOutcome).self) { group in
                func waitWhilePaused() async -> Bool {
                    while taskItem.isPaused && !taskItem.isCancelled && !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    return !taskItem.isCancelled && !Task.isCancelled
                }

                func enqueueOne(into group: inout TaskGroup<(Int, StagedOutcome)>, index idx: Int) {
                    let item = items[idx]
                    group.addTask {
                        if taskItem.isCancelled || Task.isCancelled {
                            return (idx, .cancelled)
                        }
                        let itemStagingDir = stagingDir.appendingPathComponent("item-\(idx)", isDirectory: true)
                        do {
                            try FileManager.default.createDirectory(at: itemStagingDir, withIntermediateDirectories: true)
                        } catch {
                            let name = itemName(item)
                            let action = GotooL10n.text("paste.action.createStagingDir", defaultValue: "Create temporary staging folder")
                            let err = UserFacingErrorMapper.fileOpError(from: error, action: action)
                            let entry =
                                configuration.trackStagedErrorEntries
                                ? TaskQueue.TaskErrorEntry(itemName: name, sourcePath: sourcePath?(item) ?? "", message: err.message)
                                : nil
                            return (idx, .failed(message: "\(name): \(err.message)", errorEntry: entry))
                        }
                        defer { try? FileManager.default.removeItem(at: itemStagingDir) }

                        guard
                            let stagedURL = MainWindowController.stagedTransferTargetURL(
                                in: itemStagingDir,
                                rawFilename: stagedFilename(item)
                            )
                        else {
                            let name = itemName(item)
                            let message = GotooL10n.text("paste.error.stagedTransferFailed", defaultValue: "Staged transfer failed")
                            let entry =
                                configuration.trackStagedErrorEntries
                                ? TaskQueue.TaskErrorEntry(itemName: name, sourcePath: sourcePath?(item) ?? "", message: message)
                                : nil
                            return (idx, .failed(message: "\(name): \(message)", errorEntry: entry))
                        }

                        let downProgress: @Sendable (Double, Int64, Int64) -> Void = { ratio, done, bytes in
                            progressAggregator.update(index: idx, ratio: ratio * 0.5, bytesCompleted: done, bytesTotal: bytes)
                        }
                        let upProgress: @Sendable (Double, Int64, Int64) -> Void = { ratio, done, bytes in
                            progressAggregator.update(index: idx, ratio: 0.5 + ratio * 0.5, bytesCompleted: done, bytesTotal: bytes)
                        }

                        let downRes = await download(item, stagedURL, workerContext, downProgress)
                        if taskItem.isCancelled || Task.isCancelled {
                            return (idx, .cancelled)
                        }
                        if case .failure(let err) = downRes {
                            let name = itemName(item)
                            let entry =
                                configuration.trackStagedErrorEntries
                                ? TaskQueue.TaskErrorEntry(itemName: name, sourcePath: sourcePath?(item) ?? "", message: err.message)
                                : nil
                            return (idx, .failed(message: "\(name): \(err.message)", errorEntry: entry))
                        }

                        let upRes = await upload(item, stagedURL, workerContext, upProgress)
                        if taskItem.isCancelled || Task.isCancelled {
                            return (idx, .cancelled)
                        }
                        if case .failure(let err) = upRes {
                            let name = itemName(item)
                            let entry =
                                configuration.trackStagedErrorEntries
                                ? TaskQueue.TaskErrorEntry(itemName: name, sourcePath: sourcePath?(item) ?? "", message: err.message)
                                : nil
                            return (idx, .failed(message: "\(name): \(err.message)", errorEntry: entry))
                        }

                        progressAggregator.markCompleted(index: idx)
                        return (idx, .succeeded(item))
                    }
                }

                while nextIndex < effectiveOuterConcurrency && !taskItem.isCancelled && !Task.isCancelled {
                    guard await waitWhilePaused() else {
                        cancelled = true
                        break
                    }
                    enqueueOne(into: &group, index: nextIndex)
                    nextIndex += 1
                }

                while let pair = await group.next() {
                    outcomes.append(pair)
                    if taskItem.isCancelled || Task.isCancelled {
                        cancelled = true
                        group.cancelAll()
                        continue
                    }
                    if nextIndex < items.count {
                        if await waitWhilePaused() {
                            enqueueOne(into: &group, index: nextIndex)
                            nextIndex += 1
                        } else {
                            cancelled = true
                            group.cancelAll()
                        }
                    }
                }
            }

            if cancelled || taskItem.isCancelled || Task.isCancelled {
                return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
            }

            outcomes.sort { $0.index < $1.index }
            var succeededItems: [Item] = []
            var failures: [String] = []
            var errorEntries: [TaskQueue.TaskErrorEntry] = []
            for entry in outcomes {
                switch entry.outcome {
                case .succeeded(let item):
                    succeededItems.append(item)
                case .failed(let message, let errorEntry):
                    failures.append(message)
                    if let errorEntry {
                        errorEntries.append(errorEntry)
                    }
                case .cancelled:
                    return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                }
            }

            if !failures.isEmpty {
                if configuration.trackStagedErrorEntries {
                    taskItem.stagedErrorEntries = errorEntries
                }
                let firstFailure = failures.first
                let hasPartialSuccess = !succeededItems.isEmpty
                await MainActor.run { [weak self] in
                    if !taskItem.isCancelled {
                        self?.state.setStatus(
                            firstFailure ?? GotooL10n.text("paste.error.stagedTransferFailed", defaultValue: "Staged transfer failed"),
                            severity: .error
                        )
                        if configuration.reloadPaneOnPartialFailure && hasPartialSuccess {
                            self?.reloadPane(configuration.paneID)
                        }
                    }
                }
                return .failure(FileOpError(message: failures.joined(separator: "\n")))
            }

            if configuration.deleteSourceOnSuccess && !taskItem.isCancelled && !Task.isCancelled {
                var deleteFailures: [String] = []
                if let deleteSourcesBatch {
                    let batchDelete = await deleteSourcesBatch(succeededItems, taskItem)
                    if batchDelete.wasCancelled || taskItem.isCancelled || Task.isCancelled {
                        return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                    }
                    if configuration.reportDeleteFailures {
                        deleteFailures = batchDelete.failures
                    }
                } else if let deleteSource {
                    let deleteLimit = max(1, min(configuration.maxConcurrency, succeededItems.count))
                    var deleteOutcomes: [(index: Int, result: OpResult)] = []
                    deleteOutcomes.reserveCapacity(succeededItems.count)
                    var nextDeleteIndex = 0
                    await withTaskGroup(of: (Int, OpResult).self) { group in
                        while nextDeleteIndex < deleteLimit && !taskItem.isCancelled && !Task.isCancelled {
                            let idx = nextDeleteIndex
                            let item = succeededItems[idx]
                            nextDeleteIndex += 1
                            group.addTask {
                                (idx, await deleteSource(item, taskItem))
                            }
                        }
                        while let pair = await group.next() {
                            deleteOutcomes.append(pair)
                            if taskItem.isCancelled || Task.isCancelled {
                                group.cancelAll()
                                continue
                            }
                            if nextDeleteIndex < succeededItems.count {
                                let idx = nextDeleteIndex
                                let item = succeededItems[idx]
                                nextDeleteIndex += 1
                                group.addTask {
                                    (idx, await deleteSource(item, taskItem))
                                }
                            }
                        }
                    }
                    if taskItem.isCancelled || Task.isCancelled {
                        return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                    }
                    if configuration.reportDeleteFailures {
                        deleteOutcomes.sort { $0.index < $1.index }
                        for entry in deleteOutcomes {
                            if case .failure(let err) = entry.result {
                                deleteFailures.append("\(itemName(succeededItems[entry.index])): \(err.message)")
                            }
                        }
                    }
                }
                if configuration.reportDeleteFailures && !deleteFailures.isEmpty {
                    let firstDeleteFailure = deleteFailures.first ?? ""
                    await MainActor.run { [weak self] in
                        self?.reloadAllVisiblePanes()
                        self?.state.setStatus(
                            String(
                                format: GotooL10n.text(
                                    "paste.error.deleteSourceAfterTransferFailed",
                                    defaultValue: "Transferred to destination, but failed to delete source: %@"
                                ),
                                firstDeleteFailure
                            ),
                            severity: .error
                        )
                    }
                    return .failure(FileOpError(message: deleteFailures.joined(separator: "\n")))
                }
            }

            progressAggregator.finishAll()
            let succeededCount = succeededItems.count
            let totalCount = items.count
            await MainActor.run { [weak self] in
                guard let self, !taskItem.isCancelled else { return }
                if configuration.deleteSourceOnSuccess {
                    self.consumeCutIfAllSucceeded(
                        completedCount: succeededCount,
                        totalCount: totalCount,
                        failedCount: 0,
                        wasCancelled: taskItem.isCancelled,
                        expectedCutPaths: configuration.expectedCutPaths
                    )
                    self.reloadAllVisiblePanes()
                } else {
                    self.reloadPane(configuration.paneID)
                }
                self.state.setStatus(
                    String(
                        format: GotooL10n.text("paste.status.stagedTransferCompleted", defaultValue: "Transferred %lld items to %@"),
                        Int64(succeededCount),
                        configuration.destinationDisplayName
                    ),
                    severity: .success
                )
            }
            return .success(())
        }
    }

    private func stagedTransferRemoteToRemote(
        _ sources: [RemotePasteSource],
        destinationConfig destCfg: ServerConnectionConfig,
        destinationRemotePath: String,
        paneID: UUID,
        deleteSourceOnSuccess: Bool,
        expectedCutPaths: Set<String>
    ) {
        struct StagedRemoteItem: Sendable {
            let source: RemotePasteSource
            let entry: FileEntry
            let sourceConfig: ServerConnectionConfig
            let sourcePassword: String?
            let sourceRoute: TailscaleDialRoute?
        }

        let resolved: [StagedRemoteItem] = sources.compactMap { source in
            guard let srcCfg = resolveServerConfig(id: source.serverID) else { return nil }
            return StagedRemoteItem(
                source: source,
                entry: resolveRemoteEntry(for: source),
                sourceConfig: srcCfg,
                sourcePassword: KeychainHelper.loadPassword(account: srcCfg.id.uuidString),
                sourceRoute: TailscaleService.resolveDialRoute(forHost: srcCfg.host, snapshot: state.tailscaleStatus)
            )
        }
        guard !resolved.isEmpty else {
            state.setStatus(
                GotooL10n.text("paste.error.missingSourceRemoteServer", defaultValue: "Source remote server configuration not found"),
                severity: .error
            )
            return
        }

        let destPassword = KeychainHelper.loadPassword(account: destCfg.id.uuidString)
        let destRoute = TailscaleService.resolveDialRoute(forHost: destCfg.host, snapshot: state.tailscaleStatus)
        let destConcurrency = PasteRoutingService.defaultBatchConcurrency(for: destCfg.kind)
        let sourceConcurrency = resolved.map { PasteRoutingService.defaultBatchConcurrency(for: $0.sourceConfig.kind) }.min() ?? destConcurrency
        let outerConcurrency = min(destConcurrency, sourceConcurrency)

        planRemoteStagedTransfer(
            items: resolved,
            entryForItem: { $0.entry },
            destinationConfig: destCfg,
            destinationRemotePath: destinationRemotePath,
            password: destPassword,
            tailscaleRoute: destRoute
        ) { [weak self] transferTargets in
            guard let self else { return }
            self.enqueueStagedTransfer(
                items: transferTargets,
                configuration: StagedTransferConfiguration(
                    stagingDirectoryPrefix: "GotooRemoteStaging",
                    taskKind: deleteSourceOnSuccess ? .move : .copy,
                    destinationURL: FileManager.default.temporaryDirectory,
                    destinationDisplayName: destCfg.name,
                    paneID: paneID,
                    deleteSourceOnSuccess: deleteSourceOnSuccess,
                    expectedCutPaths: expectedCutPaths,
                    progressMode: .weightedTwoPhase,
                    trackStagedErrorEntries: true,
                    reloadPaneOnPartialFailure: true,
                    reportDeleteFailures: true,
                    maxConcurrency: outerConcurrency
                ),
                stagedFilename: { $0.stagedName },
                itemName: { $0.item.entry.name },
                sourcePath: { $0.item.source.remotePath },
                download: { target, stagedURL, context, onProgress in
                    await PasteRoutingService.downloadRemoteItem(
                        config: target.item.sourceConfig,
                        remotePath: target.item.source.remotePath,
                        isDirectory: target.item.entry.isDirectory,
                        password: target.item.sourcePassword,
                        tailscaleRoute: target.item.sourceRoute,
                        to: stagedURL,
                        taskItem: context.taskItem,
                        maxConcurrency: context.innerConcurrency,
                        processRegistry: context.processRegistry,
                        urlTaskRegistry: context.urlTaskRegistry,
                        onProgress: onProgress
                    )
                },
                upload: { target, stagedURL, context, onProgress in
                    await PasteRoutingService.uploadLocalItemToRemote(
                        localURL: stagedURL,
                        config: destCfg,
                        remotePath: target.remoteTarget,
                        password: destPassword,
                        tailscaleRoute: destRoute,
                        taskItem: context.taskItem,
                        maxConcurrency: context.innerConcurrency,
                        processRegistry: context.processRegistry,
                        onProgress: onProgress
                    )
                },
                deleteSourcesBatch: { targets, taskItem in
                    var serverOrder: [UUID] = []
                    var groupedByServer: [UUID: [PlannedRemoteStagedTarget<StagedRemoteItem>]] = [:]
                    for target in targets {
                        let serverID = target.item.sourceConfig.id
                        if groupedByServer[serverID] == nil {
                            serverOrder.append(serverID)
                        }
                        groupedByServer[serverID, default: []].append(target)
                    }
                    var deleteFailures: [String] = []
                    for serverID in serverOrder {
                        guard let groupTargets = groupedByServer[serverID], let first = groupTargets.first else { continue }
                        let remoteTargets = groupTargets.map {
                            PasteRoutingService.RemoteDeleteTarget(
                                remotePath: $0.item.source.remotePath,
                                isDirectory: $0.item.entry.isDirectory,
                                isSymlink: $0.item.entry.isSymlink,
                                name: $0.item.entry.name
                            )
                        }
                        let res = await PasteRoutingService.deleteRemoteItemsBatch(
                            config: first.item.sourceConfig,
                            targets: remoteTargets,
                            password: first.item.sourcePassword,
                            tailscaleRoute: first.item.sourceRoute,
                            isCancelled: { taskItem.isCancelled }
                        )
                        if res.wasCancelled || taskItem.isCancelled || Task.isCancelled {
                            return (deleteFailures, true)
                        }
                        for failure in res.failures {
                            deleteFailures.append("\(failure.name): \(failure.error.message)")
                        }
                    }
                    return (deleteFailures, false)
                }
            )
        }
    }

    private func stagedTransferRemoteToCloud(
        _ sources: [RemotePasteSource],
        account: CloudDriveAccount,
        folderID: String,
        paneID: UUID,
        deleteSourceOnSuccess: Bool,
        expectedCutPaths: Set<String>
    ) {
        struct RemoteToCloudItem: Sendable {
            let source: RemotePasteSource
            let entry: FileEntry
            let config: ServerConnectionConfig
            let password: String?
            let route: TailscaleDialRoute?
        }

        let resolved: [RemoteToCloudItem] = sources.compactMap { source in
            guard let cfg = resolveServerConfig(id: source.serverID) else { return nil }
            return RemoteToCloudItem(
                source: source,
                entry: resolveRemoteEntry(for: source),
                config: cfg,
                password: KeychainHelper.loadPassword(account: cfg.id.uuidString),
                route: TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)
            )
        }
        guard !resolved.isEmpty else { return }

        let service = state.cloudDriveService
        let targetFolderID = folderID.isEmpty ? account.rootFolderID : folderID
        let destURL = CloudLocationURL.make(provider: account.provider, accountID: account.id, remoteID: targetFolderID)
        let sourceConcurrency =
            resolved.map { PasteRoutingService.defaultBatchConcurrency(for: $0.config.kind) }.min()
            ?? PasteRoutingService.defaultCloudBatchConcurrency
        let outerConcurrency = min(PasteRoutingService.defaultCloudBatchConcurrency, sourceConcurrency)

        enqueueStagedTransfer(
            items: resolved,
            configuration: StagedTransferConfiguration(
                stagingDirectoryPrefix: "GotooRemoteToCloud",
                taskKind: .upload,
                destinationURL: destURL,
                destinationDisplayName: account.displayName,
                paneID: paneID,
                deleteSourceOnSuccess: deleteSourceOnSuccess,
                expectedCutPaths: expectedCutPaths,
                progressMode: .direct,
                trackStagedErrorEntries: false,
                reloadPaneOnPartialFailure: false,
                reportDeleteFailures: false,
                maxConcurrency: outerConcurrency
            ),
            stagedFilename: { $0.source.filename },
            itemName: { $0.entry.name },
            download: { item, stagedURL, context, onProgress in
                await PasteRoutingService.downloadRemoteItem(
                    config: item.config,
                    remotePath: item.source.remotePath,
                    isDirectory: item.entry.isDirectory,
                    password: item.password,
                    tailscaleRoute: item.route,
                    to: stagedURL,
                    taskItem: context.taskItem,
                    maxConcurrency: context.innerConcurrency,
                    processRegistry: context.processRegistry,
                    urlTaskRegistry: context.urlTaskRegistry,
                    onProgress: onProgress
                )
            },
            upload: { item, stagedURL, context, onProgress in
                if item.entry.isDirectory {
                    return await service.uploadDirectoryTree(
                        account: account,
                        localURLs: [stagedURL],
                        parentFolderID: targetFolderID
                    ).map { _ in () }
                }
                let registeredID = StagedTaskIDBox()
                let res = await service.uploadFile(
                    account: account,
                    localURL: stagedURL,
                    parentFolderID: targetFolderID,
                    filename: item.entry.name,
                    onProgress: onProgress,
                    onTaskCreated: { urlTask in
                        let key = urlTask.taskIdentifier
                        if let prev = registeredID.replace(with: key) {
                            context.urlTaskRegistry.unregister(key: prev)
                        }
                        context.urlTaskRegistry.register(urlTask, key: key)
                    }
                ).map { _ in () }
                if let key = registeredID.value {
                    context.urlTaskRegistry.unregister(key: key)
                }
                return res
            },
            deleteSourcesBatch: { items, taskItem in
                var serverOrder: [UUID] = []
                var groupedByServer: [UUID: [RemoteToCloudItem]] = [:]
                for item in items {
                    if groupedByServer[item.config.id] == nil {
                        serverOrder.append(item.config.id)
                    }
                    groupedByServer[item.config.id, default: []].append(item)
                }
                var deleteFailures: [String] = []
                for serverID in serverOrder {
                    guard let groupItems = groupedByServer[serverID], let first = groupItems.first else { continue }
                    let remoteTargets = groupItems.map {
                        PasteRoutingService.RemoteDeleteTarget(
                            remotePath: $0.source.remotePath,
                            isDirectory: $0.entry.isDirectory,
                            isSymlink: $0.entry.isSymlink,
                            name: $0.entry.name
                        )
                    }
                    let res = await PasteRoutingService.deleteRemoteItemsBatch(
                        config: first.config,
                        targets: remoteTargets,
                        password: first.password,
                        tailscaleRoute: first.route,
                        isCancelled: { taskItem.isCancelled }
                    )
                    if res.wasCancelled || taskItem.isCancelled || Task.isCancelled {
                        return (deleteFailures, true)
                    }
                    for failure in res.failures {
                        deleteFailures.append("\(failure.name): \(failure.error.message)")
                    }
                }
                return (deleteFailures, false)
            }
        )
    }

    private func stagedTransferCloudToRemote(
        _ sources: [CloudPasteSource],
        config cfg: ServerConnectionConfig,
        remotePath: String,
        paneID: UUID,
        deleteSourceOnSuccess: Bool,
        expectedCutPaths: Set<String>
    ) {
        struct CloudToRemoteItem: Sendable {
            let source: CloudPasteSource
            let entry: FileEntry
            let account: CloudDriveAccount
        }

        let resolved: [CloudToRemoteItem] = sources.compactMap { source in
            guard let account = state.cloudAccount(id: source.accountID) else { return nil }
            return CloudToRemoteItem(source: source, entry: resolveCloudEntry(for: source), account: account)
        }
        guard !resolved.isEmpty else { return }

        let service = state.cloudDriveService
        let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
        let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)
        let outerConcurrency = min(
            PasteRoutingService.defaultCloudBatchConcurrency,
            PasteRoutingService.defaultBatchConcurrency(for: cfg.kind)
        )
        planRemoteStagedTransfer(
            items: resolved,
            entryForItem: { $0.entry },
            destinationConfig: cfg,
            destinationRemotePath: remotePath,
            password: pwd,
            tailscaleRoute: tailscaleRoute
        ) { [weak self] targets in
            guard let self else { return }
            self.enqueueStagedTransfer(
                items: targets,
                configuration: StagedTransferConfiguration(
                    stagingDirectoryPrefix: "GotooCloudToRemote",
                    taskKind: .upload,
                    destinationURL: FileManager.default.temporaryDirectory,
                    destinationDisplayName: cfg.name,
                    paneID: paneID,
                    deleteSourceOnSuccess: deleteSourceOnSuccess,
                    expectedCutPaths: expectedCutPaths,
                    progressMode: .direct,
                    trackStagedErrorEntries: false,
                    reloadPaneOnPartialFailure: false,
                    reportDeleteFailures: false,
                    maxConcurrency: outerConcurrency
                ),
                stagedFilename: { $0.stagedName },
                itemName: { $0.item.entry.name },
                download: { target, stagedURL, context, onProgress in
                    let registeredID = StagedTaskIDBox()
                    let res = await service.downloadFile(
                        account: target.item.account,
                        fileID: target.item.source.remoteID,
                        filename: target.item.entry.name,
                        mimeType: target.item.entry.mimeType,
                        to: stagedURL,
                        onProgress: onProgress,
                        onTaskCreated: { urlTask in
                            let key = urlTask.taskIdentifier
                            if let prev = registeredID.replace(with: key) {
                                context.urlTaskRegistry.unregister(key: prev)
                            }
                            context.urlTaskRegistry.register(urlTask, key: key)
                        }
                    )
                    if let key = registeredID.value {
                        context.urlTaskRegistry.unregister(key: key)
                    }
                    return res
                },
                upload: { target, stagedURL, context, onProgress in
                    await PasteRoutingService.uploadLocalItemToRemote(
                        localURL: stagedURL,
                        config: cfg,
                        remotePath: target.remoteTarget,
                        password: pwd,
                        tailscaleRoute: tailscaleRoute,
                        taskItem: context.taskItem,
                        maxConcurrency: context.innerConcurrency,
                        processRegistry: context.processRegistry,
                        onProgress: onProgress
                    )
                },
                deleteSource: { target, _ in
                    await service.trash(account: target.item.account, fileID: target.item.source.remoteID)
                }
            )
        }
    }

    private func stagedTransferCloudToCloud(
        _ sources: [CloudPasteSource],
        destinationAccount: CloudDriveAccount,
        destinationFolderID: String,
        paneID: UUID,
        deleteSourceOnSuccess: Bool,
        expectedCutPaths: Set<String>
    ) {
        struct CloudToCloudItem: Sendable {
            let source: CloudPasteSource
            let entry: FileEntry
            let sourceAccount: CloudDriveAccount
        }

        let resolved: [CloudToCloudItem] = sources.compactMap { source in
            guard let srcAccount = state.cloudAccount(id: source.accountID) else { return nil }
            return CloudToCloudItem(source: source, entry: resolveCloudEntry(for: source), sourceAccount: srcAccount)
        }
        guard !resolved.isEmpty else { return }

        let service = state.cloudDriveService
        let targetFolderID = destinationFolderID.isEmpty ? destinationAccount.rootFolderID : destinationFolderID
        let destURL = CloudLocationURL.make(provider: destinationAccount.provider, accountID: destinationAccount.id, remoteID: targetFolderID)
        enqueueStagedTransfer(
            items: resolved,
            configuration: StagedTransferConfiguration(
                stagingDirectoryPrefix: "GotooCloudToCloud",
                taskKind: .upload,
                destinationURL: destURL,
                destinationDisplayName: destinationAccount.displayName,
                paneID: paneID,
                deleteSourceOnSuccess: deleteSourceOnSuccess,
                expectedCutPaths: expectedCutPaths,
                progressMode: .direct,
                trackStagedErrorEntries: false,
                reloadPaneOnPartialFailure: false,
                reportDeleteFailures: false,
                maxConcurrency: PasteRoutingService.defaultCloudBatchConcurrency
            ),
            stagedFilename: { $0.entry.name },
            itemName: { $0.entry.name },
            download: { item, stagedURL, context, onProgress in
                let registeredID = StagedTaskIDBox()
                let res = await service.downloadFile(
                    account: item.sourceAccount,
                    fileID: item.source.remoteID,
                    filename: item.entry.name,
                    mimeType: item.entry.mimeType,
                    to: stagedURL,
                    onProgress: onProgress,
                    onTaskCreated: { urlTask in
                        let key = urlTask.taskIdentifier
                        if let prev = registeredID.replace(with: key) {
                            context.urlTaskRegistry.unregister(key: prev)
                        }
                        context.urlTaskRegistry.register(urlTask, key: key)
                    }
                )
                if let key = registeredID.value {
                    context.urlTaskRegistry.unregister(key: key)
                }
                return res
            },
            upload: { item, stagedURL, context, onProgress in
                let registeredID = StagedTaskIDBox()
                let res = await service.uploadFile(
                    account: destinationAccount,
                    localURL: stagedURL,
                    parentFolderID: targetFolderID,
                    filename: item.entry.name,
                    onProgress: onProgress,
                    onTaskCreated: { urlTask in
                        let key = urlTask.taskIdentifier
                        if let prev = registeredID.replace(with: key) {
                            context.urlTaskRegistry.unregister(key: prev)
                        }
                        context.urlTaskRegistry.register(urlTask, key: key)
                    }
                ).map { _ in () }
                if let key = registeredID.value {
                    context.urlTaskRegistry.unregister(key: key)
                }
                return res
            },
            deleteSource: { item, _ in
                await service.trash(account: item.sourceAccount, fileID: item.source.remoteID)
            }
        )
    }

    private final class StagedTaskIDBox: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Int?

        func replace(with next: Int) -> Int? {
            lock.withLock {
                let prev = current
                current = next
                return prev
            }
        }

        var value: Int? {
            lock.withLock { current }
        }
    }

    private func downloadCloudSourcesToLocal(
        _ sources: [CloudPasteSource],
        toLocalDirectory destination: URL,
        deleteSourceOnSuccess: Bool,
        expectedCutPaths: Set<String>,
        paneID: UUID
    ) {
        if !deleteSourceOnSuccess {
            downloadCloudURLs(sources.map(\.url), toLocalDirectory: destination)
            return
        }
        struct CloudDownloadCandidate: Sendable {
            let source: CloudPasteSource
            let entry: FileEntry
            let account: CloudDriveAccount
        }

        let resolved: [CloudDownloadCandidate] = sources.compactMap { source in
            guard let account = state.cloudAccount(id: source.accountID) else { return nil }
            return CloudDownloadCandidate(source: source, entry: resolveCloudEntry(for: source), account: account)
        }
        guard !resolved.isEmpty else { return }
        let service = state.cloudDriveService
        let policyOption = state.settings.defaultConflictPolicy
        Task { @MainActor [weak self] in
            guard let self else { return }
            let existingByName = self.localExistingEntriesByName(in: destination)
            guard
                let planned = await RemoteTransferConflictPlanner.resolveAsync(
                    in: self.window,
                    items: resolved,
                    nameForItem: { [weak self] item in
                        let raw = self?.state.cloudDriveService.resolvedDownloadFilename(account: item.account, entry: item.entry) ?? item.entry.name
                        return self?.sanitizedLocalDownloadFilename(raw) ?? item.entry.name
                    },
                    entryForItem: { $0.entry },
                    existingByName: existingByName,
                    policyOption: policyOption
                )
            else {
                self.state.setStatus(
                    GotooL10n.text("paste.status.transferCancelled", defaultValue: "Transfer cancelled"),
                    severity: .info
                )
                return
            }
            guard !planned.isEmpty else { return }
            let title = String(
                format: GotooL10n.text("paste.task.moveCloudToLocal", defaultValue: "Move %lld cloud items to %@"),
                Int64(planned.count),
                destination.lastPathComponent
            )
            self.state.setStatus(title, severity: .info)
            _ = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                kind: .download,
                title: title,
                destination: destination
            ) { [weak self] taskItem, onProgress in
                var succeeded: [(source: CloudPasteSource, account: CloudDriveAccount)] = []
                var failures: [String] = []
                for plan in planned {
                    if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled || Task.isCancelled {
                        return .failure(FileOpError(message: GotooL10n.text("paste.error.taskCancelled", defaultValue: "Task cancelled")))
                    }
                    let localTarget = destination.appendingPathComponent(plan.resolvedName)
                    let res = await service.downloadFile(
                        account: plan.item.account,
                        fileID: plan.item.source.remoteID,
                        filename: plan.item.entry.name,
                        mimeType: plan.item.entry.mimeType,
                        to: localTarget,
                        onProgress: onProgress,
                        onTaskCreated: { urlTask in
                            taskItem.bindURLSessionTask(urlTask)
                        }
                    )
                    switch res {
                    case .success:
                        succeeded.append((plan.item.source, plan.item.account))
                    case .failure(let err):
                        failures.append("\(plan.item.entry.name): \(err.message)")
                    }
                }
                if !failures.isEmpty {
                    await MainActor.run { [weak self] in
                        if !taskItem.isCancelled {
                            self?.state.setStatus(
                                failures.first ?? GotooL10n.text("paste.error.cloudDownloadFailed", defaultValue: "Cloud download failed"),
                                severity: .error
                            )
                        }
                    }
                    return .failure(FileOpError(message: failures.joined(separator: "\n")))
                }
                for item in succeeded {
                    _ = await service.trash(account: item.account, fileID: item.source.remoteID)
                }
                await MainActor.run { [weak self] in
                    guard let self, !taskItem.isCancelled else { return }
                    self.consumeCutIfAllSucceeded(
                        completedCount: succeeded.count,
                        totalCount: planned.count,
                        failedCount: 0,
                        wasCancelled: taskItem.isCancelled,
                        expectedCutPaths: expectedCutPaths
                    )
                    self.reloadAllVisiblePanes()
                    self.state.setStatus(
                        String(
                            format: GotooL10n.text("paste.status.movedCloudToLocal", defaultValue: "Moved %lld cloud items to %@"),
                            Int64(succeeded.count),
                            destination.lastPathComponent
                        ),
                        severity: .success
                    )
                }
                return .success(())
            }
        }
    }

    private func resolveTransferBatches(urls: [URL], destination: URL) async -> [(policy: ConflictPolicy, urls: [URL])] {
        if let fixed = state.settings.defaultConflictPolicy.directPolicy {
            return [(fixed, urls)]
        }
        let conflicts = FileService.detectConflicts(sources: urls, destination: destination)
        if conflicts.isEmpty {
            return [(.keepBoth, urls)]
        }

        let conflictMap = Dictionary(
            conflicts.map { ($0.source.standardizedFileURL.path, $0.existing) },
            uniquingKeysWith: { first, _ in first }
        )
        var buckets: [(ConflictPolicy, [URL])] = []
        var nonConflicting: [URL] = []
        for u in urls where conflictMap[u.standardizedFileURL.path] == nil {
            nonConflicting.append(u)
        }
        if !nonConflicting.isEmpty {
            buckets.append((.keepBoth, nonConflicting))
        }

        var remaining = conflicts.count - 1
        var cachedApplyAllPolicy: ConflictPolicy?
        for (src, existing) in conflicts {
            let policy: ConflictPolicy
            if let cached = cachedApplyAllPolicy {
                policy = cached
            } else {
                let res = await ConflictResolutionWindowController.presentSheet(
                    in: window,
                    source: src,
                    existing: existing,
                    remainingCount: remaining
                )
                let chosen: ConflictPolicy
                switch res.decision {
                case .cancel:
                    state.setStatus("已取消传输", severity: .info)
                    return []
                case .overwrite, .resume: chosen = .overwrite
                case .keepBoth: chosen = .keepBoth
                case .skip: chosen = .skip
                case .merge: chosen = .merge
                }
                if res.applyToAll {
                    cachedApplyAllPolicy = chosen
                }
                policy = chosen
            }
            if policy != .skip {
                buckets.append((policy, [src]))
            }
            remaining -= 1
        }
        return buckets
    }

    public func undoLastFileOp() {
        switch state.undoService.undo() {
        case .success(let msg):
            ThumbnailService.shared.clearFolderAppearanceCache()
            Task {
                await FolderAppearanceService.shared.clear()
            }
            state.setStatus(msg, severity: .success)
            reloadAllVisiblePanes()
            syncWorkspace()
        case .failure(let err):
            state.setStatus(err.message, severity: .error)
        }
    }

    public func redoLastFileOp() {
        switch state.undoService.redo() {
        case .success(let msg):
            ThumbnailService.shared.clearFolderAppearanceCache()
            Task {
                await FolderAppearanceService.shared.clear()
            }
            state.setStatus(msg, severity: .success)
            reloadAllVisiblePanes()
            syncWorkspace()
        case .failure(let err):
            state.setStatus(err.message, severity: .error)
        }
    }

    private func paneExists(id paneID: UUID) -> Bool {
        state.tabs.contains { tab in
            tab.panes.contains { $0.id == paneID }
        }
    }

    @discardableResult
    public func duplicateSelected() -> Task<Void, Never>? {
        if let pane = state.activePane, pane.isBrowsingArchive {
            state.setStatus("压缩包为只读虚拟目录，无法制作副本", severity: .info)
            return nil
        }
        if let pane = state.activePane,
            let cloudID = pane.activeCloudAccountID,
            let account = state.cloudAccount(id: cloudID)
        {
            let sel = activeSelection
            guard !sel.isEmpty else { return nil }
            let targetFolderID = pane.cloudFolderID ?? account.rootFolderID
            copyCloudEntries(sel, toAccount: account, folderID: targetFolderID, paneID: pane.id, appendCopySuffix: true)
            return nil
        }
        if let pane = state.activePane, pane.activeServerID != nil {
            state.setStatus("远程目录暂不支持制作副本", severity: .info)
            return nil
        }
        let sel = activeSelection
        guard !sel.isEmpty else { return nil }
        let targetPaneID = state.activePane?.id
        let fallbackDir = state.activePane.map { activeTargetDirectory(for: $0) }
        return Task.detached(priority: .userInitiated) { [weak self] in
            let result = FileService.duplicate(sel)
            await MainActor.run {
                guard let self else { return }
                switch result {
                case .success(let created):
                    self.state.undoService.record(.createdCopies(created, label: "制作副本 \(created.count) 项"))
                    self.state.setStatus("已制作副本 \(created.count) 项", severity: .success)
                    if let paneID = targetPaneID,
                        let pane = self.state.activeTab?.panes.first(where: { $0.id == paneID })
                    {
                        let dir = created.first?.deletingLastPathComponent() ?? fallbackDir ?? self.activeTargetDirectory(for: pane)
                        self.reloadAndSelect(urls: created, inPane: paneID, directory: dir)
                    } else {
                        self.refresh()
                    }
                case .failure(let err):
                    self.state.setStatus(err.message, severity: .error)
                }
            }
        }
    }

    @discardableResult
    public func moveToTrash(entries overrideEntries: [FileEntry]? = nil) -> Task<Void, Never>? {
        if state.activePane?.isBrowsingArchive == true || (overrideEntries?.first?.isArchiveMember == true) {
            let sel = overrideEntries ?? activeSelection
            let archiveURL =
                sel.first.flatMap { ArchiveLocationURL.parse($0.url)?.archiveURL }
                ?? state.activePane?.activeArchiveURL
            if let archiveURL, ArchiveBrowseService.isWritableArchive(archiveURL) {
                return deleteDirectly(entries: overrideEntries)
            }
            state.setStatus(
                GotooL10n.text(
                    "archive.delete.status.readOnly",
                    defaultValue: "This archive format is read-only and entries cannot be deleted"
                ),
                severity: .info
            )
            return nil
        }
        if let pane = state.activePane,
            let cloudID = pane.activeCloudAccountID,
            let account = state.cloudAccount(id: cloudID)
        {
            let sel = overrideEntries ?? activeSelection
            guard !sel.isEmpty else { return nil }
            trashCloudEntries(sel, account: account, paneID: pane.id)
            return nil
        }
        if let pane = state.activePane, pane.activeServerID != nil {
            deleteRemoteEntry(entries: overrideEntries)
            return nil
        }
        let sel = overrideEntries ?? activeSelection
        guard !sel.isEmpty else { return nil }
        let targetPaneID = state.activePane?.id
        let partitioned = appUninstallService.partitionInstalledApps(from: sel)
        if !partitioned.apps.isEmpty {
            if state.settings.promptAppUninstallCleanup {
                return uninstallApps(
                    entries: partitioned.apps,
                    accompanyingNonAppEntries: partitioned.others,
                    mode: .moveToTrash,
                    targetPaneID: targetPaneID
                )
            }
            if state.settings.confirmDelete {
                return Task { @MainActor [weak self] in
                    guard self != nil else { return }
                    let confirmed = await WindowSheetCoordinator.confirm(
                        in: self?.window,
                        title: GotooL10n.text("appUninstall.confirmTrash.title", defaultValue: "Move to Trash?"),
                        message: String(
                            format: GotooL10n.text(
                                "appUninstall.confirmTrash.message",
                                defaultValue: "Move %lld item(s) to Trash: %@"
                            ),
                            Int64(sel.count),
                            sel.prefix(5).map(\.name).joined(separator: ", ")
                        ),
                        confirmTitle: GotooL10n.text("appUninstall.sheet.moveToTrash", defaultValue: "Move to Trash"),
                        cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
                        style: .warning
                    )
                    guard confirmed else { return }
                    let task = self?.performAppOnlyUninstall(
                        partitioned.apps,
                        accompanyingNonAppEntries: partitioned.others,
                        mode: .moveToTrash,
                        targetPaneID: targetPaneID
                    )
                    await task?.value
                }
            }
            return performAppOnlyUninstall(
                partitioned.apps,
                accompanyingNonAppEntries: partitioned.others,
                mode: .moveToTrash,
                targetPaneID: targetPaneID
            )
        }
        if state.settings.confirmDelete {
            return Task { @MainActor [weak self] in
                guard self != nil else { return }
                let confirmed = await WindowSheetCoordinator.confirm(
                    in: self?.window,
                    title: "移到废纸篓？",
                    message: "将把 \(sel.count) 个项目移到废纸篓：\(sel.prefix(5).map(\.name).joined(separator: "、"))",
                    confirmTitle: "移到废纸篓",
                    cancelTitle: "取消",
                    style: .warning
                )
                guard confirmed else { return }
                let task = self?.performLocalMoveToTrash(sel, targetPaneID: targetPaneID)
                await task?.value
            }
        }
        return performLocalMoveToTrash(sel, targetPaneID: targetPaneID)
    }

    @discardableResult
    private func performLocalMoveToTrash(_ sel: [FileEntry], targetPaneID: UUID?) -> Task<Void, Never> {
        let urls = sel.map(\.url)
        let count = sel.count
        let parentDirs = Set(urls.map { $0.deletingLastPathComponent() })
        return Task.detached(priority: .userInitiated) { [weak self] in
            let result = FileService.trashURLsReturningTrashed(urls)
            await MainActor.run {
                guard let self else { return }
                switch result {
                case .success(let trashedPairs):
                    if !trashedPairs.isEmpty {
                        self.state.undoService.record(.trashed(trashedPairs, label: "移到废纸篓 \(trashedPairs.count) 项"))
                    }
                    if let pid = targetPaneID, self.paneExists(id: pid) {
                        self.state.updatePane(id: pid) {
                            $0.selection = []
                            $0.resolvedSelectedEntries = []
                        }
                    }
                    for dir in parentDirs {
                        self.reloadVisiblePanesMatching(url: dir)
                    }
                    if let pid = targetPaneID, self.paneExists(id: pid) {
                        self.reloadPane(pid)
                    }
                    self.resyncVisibleLocalPanes()
                    let undoAction: StatusAction? =
                        trashedPairs.isEmpty
                        ? nil
                        : StatusAction(title: "撤销") { [weak self] in
                            self?.undoLastFileOp()
                        }
                    self.state.setStatus("已移到废纸篓：\(count) 项", severity: .success, action: undoAction)
                case .failure(let err):
                    self.state.setStatus(err.inlineSummary, severity: .error)
                    UserFacingErrorMapper.presentAlert(title: "移到废纸篓失败", error: err, for: self.window)
                }
            }
        }
    }

    public func putBackSelectedTrashItems(entries overrideEntries: [FileEntry]? = nil) {
        if let pane = state.activePane, (pane.activeCloudAccountID != nil || pane.activeServerID != nil) {
            state.setStatus("云端/远程目录暂不支持废纸篓放回原处", severity: .info)
            return
        }
        let sel = (overrideEntries ?? activeSelection).filter {
            !$0.isRemote && FileService.isTrashDirectory($0.url.deletingLastPathComponent())
        }
        guard !sel.isEmpty else {
            state.setStatus("请选择废纸篓中的项目", severity: .info)
            return
        }

        let journal = state.aiCoordinator.journal ?? state.undoService.journal
        let urls = sel.map(\.url)
        var restoredPairs: [(from: URL, to: URL)] = []
        var finderRestoredURLs: [URL] = []
        var skippedURLs: [URL] = []
        var automationDenied = false
        var failures: [String] = []

        if let fixedPolicy = state.settings.defaultConflictPolicy.directPolicy {
            let res = FileService.putBackTrashItems(urls, journal: journal, conflictPolicy: fixedPolicy)
            restoredPairs = res.restoredPairs
            finderRestoredURLs = res.finderRestoredURLs
            skippedURLs = res.skippedURLs
            automationDenied = res.automationDenied
            failures = res.failures
        } else {
            let fm = FileManager.default
            var conflictItems: [(trashed: URL, existing: URL)] = []
            var nonConflictURLs: [URL] = []
            for url in urls {
                if let record = try? journal?.lookupOriginalPath(forTrashedPath: url.path),
                    FileService.itemExistsAtPath(record.srcPath, fm: fm)
                {
                    conflictItems.append((trashed: url, existing: URL(fileURLWithPath: record.srcPath)))
                } else {
                    nonConflictURLs.append(url)
                }
            }

            var batches: [(policy: ConflictPolicy, urls: [URL])] = []
            if !nonConflictURLs.isEmpty {
                batches.append((.keepBoth, nonConflictURLs))
            }
            var remaining = max(0, conflictItems.count - 1)
            Task { @MainActor [weak self] in
                guard let self else { return }
                var cachedApplyAllPolicy: ConflictPolicy?
                for item in conflictItems {
                    let policy: ConflictPolicy
                    if let cached = cachedApplyAllPolicy {
                        policy = cached
                    } else {
                        let res = await ConflictResolutionWindowController.presentSheet(
                            in: self.window,
                            source: item.trashed,
                            existing: item.existing,
                            remainingCount: remaining
                        )
                        let chosen: ConflictPolicy
                        switch res.decision {
                        case .cancel:
                            self.state.setStatus("已取消放回原处", severity: .info)
                            return
                        case .overwrite, .resume: chosen = .overwrite
                        case .keepBoth: chosen = .keepBoth
                        case .skip: chosen = .skip
                        case .merge: chosen = .merge
                        }
                        if res.applyToAll {
                            cachedApplyAllPolicy = chosen
                        }
                        policy = chosen
                    }
                    if policy == .skip {
                        skippedURLs.append(item.trashed)
                    } else {
                        batches.append((policy, [item.trashed]))
                    }
                    remaining = max(0, remaining - 1)
                }

                for (policy, batchURLs) in batches {
                    let res = FileService.putBackTrashItems(batchURLs, journal: journal, conflictPolicy: policy)
                    restoredPairs.append(contentsOf: res.restoredPairs)
                    finderRestoredURLs.append(contentsOf: res.finderRestoredURLs)
                    skippedURLs.append(contentsOf: res.skippedURLs)
                    automationDenied = automationDenied || res.automationDenied
                    failures.append(contentsOf: res.failures)
                }
                self.finishLocalPutBack(
                    restoredPairs: restoredPairs,
                    finderRestoredURLs: finderRestoredURLs,
                    skippedURLs: skippedURLs,
                    automationDenied: automationDenied,
                    failures: failures
                )
            }
            return
        }

        finishLocalPutBack(
            restoredPairs: restoredPairs,
            finderRestoredURLs: finderRestoredURLs,
            skippedURLs: skippedURLs,
            automationDenied: automationDenied,
            failures: failures
        )
    }

    private func finishLocalPutBack(
        restoredPairs: [(from: URL, to: URL)],
        finderRestoredURLs: [URL],
        skippedURLs: [URL],
        automationDenied: Bool,
        failures: [String]
    ) {

        if !restoredPairs.isEmpty {
            state.undoService.record(.moves(restoredPairs, label: "放回原处 \(restoredPairs.count) 项"))
        }

        let totalRestored = restoredPairs.count + finderRestoredURLs.count
        if automationDenied {
            state.setStatus("需要在「系统设置 → 隐私与安全性 → 自动化」中允许 Gotoo 控制「访达」以放回外部移入废纸篓的项目", severity: .error)
        } else if !failures.isEmpty {
            state.setStatus(failures.joined(separator: "；"), severity: .error)
        } else if totalRestored > 0 {
            state.setStatus("已放回原处：\(totalRestored) 项", severity: .success)
        } else if !skippedURLs.isEmpty {
            state.setStatus("已跳过 \(skippedURLs.count) 个同名项目", severity: .info)
        }

        if let pid = state.activePane?.id {
            state.updatePane(id: pid) {
                $0.selection = []
                $0.resolvedSelectedEntries = []
            }
        }
        let restoredParents = Set(restoredPairs.map { $0.to.deletingLastPathComponent() })
        for parent in restoredParents {
            reloadVisiblePanesMatching(url: parent)
        }
        reloadVisiblePanesMatching(url: FileService.defaultTrashURL())
        refresh()
    }

    @discardableResult
    public func emptyTrash(confirm: Bool = true) -> Task<Void, Never>? {
        emptyTrash(confirm: confirm, in: nil)
    }

    @discardableResult
    internal func emptyTrash(confirm: Bool = true, in trashURL: URL? = nil) -> Task<Void, Never>? {
        guard !isEmptyingTrash else {
            state.setStatus("正在清倒废纸篓…", severity: .info)
            return nil
        }
        isEmptyingTrash = true
        return Task { @MainActor [weak self] in
            let items = await Task.detached(priority: .userInitiated) {
                FileService.trashContents(in: trashURL)
            }.value
            if items.isEmpty {
                if let self {
                    self.isEmptyingTrash = false
                    self.state.setStatus("废纸篓已经是空的", severity: .info)
                }
                return
            }
            if confirm {
                guard self != nil else { return }
                let confirmed = await WindowSheetCoordinator.confirm(
                    in: self?.window,
                    title: "清倒废纸篓？",
                    message: "废纸篓中有 \(items.count) 个项目，清倒后将永久抹除且无法恢复。",
                    confirmTitle: "清倒废纸篓",
                    cancelTitle: "取消",
                    style: .critical,
                    isDestructive: true
                )
                guard confirmed else {
                    self?.isEmptyingTrash = false
                    return
                }
                guard self != nil else { return }
            } else if self == nil {
                return
            }
            let result = await Task.detached(priority: .userInitiated) {
                FileService.emptyTrash(in: trashURL)
            }.value
            guard let self else { return }
            self.isEmptyingTrash = false
            self.finishEmptyTrash(result, trashURL: trashURL)
        }
    }

    private func finishEmptyTrash(_ result: Result<Int, FileOpError>, trashURL: URL?) {
        switch result {
        case .success(let count):
            state.setStatus("已清倒废纸篓（移除 \(count) 项）", severity: .success)
            reloadVisiblePanesMatching(url: trashURL ?? FileService.defaultTrashURL())
            state.rebuildSidebarNodes()
            smartCleanWindow?.refreshVolumeCapacity()
        case .failure(let err):
            state.setStatus(err.inlineSummary, severity: .error)
        }
    }

    @discardableResult
    public func deleteDirectly(entries overrideEntries: [FileEntry]? = nil) -> Task<Void, Never>? {
        if state.activePane?.isBrowsingArchive == true || (overrideEntries?.first?.isArchiveMember == true) {
            let sel = overrideEntries ?? activeSelection
            guard !sel.isEmpty else { return nil }
            let archiveURL =
                sel.first.flatMap { ArchiveLocationURL.parse($0.url)?.archiveURL }
                ?? state.activePane?.activeArchiveURL
            guard let archiveURL, ArchiveBrowseService.isWritableArchive(archiveURL) else {
                state.setStatus("此归档格式为只读，无法删除条目", severity: .info)
                return nil
            }
            let internalPaths = sel.compactMap { ArchiveLocationURL.parse($0.url)?.internalPath }.filter { !$0.isEmpty }
            guard !internalPaths.isEmpty else { return nil }
            let targetPaneID = state.activePane?.id
            return Task { @MainActor [weak self] in
                guard let self else { return }
                let confirmed = await WindowSheetCoordinator.confirm(
                    in: self.window,
                    title: "从 \(archiveURL.lastPathComponent) 删除 \(internalPaths.count) 个项目？",
                    message: "此操作将直接更新压缩包内容，且无法撤销。",
                    confirmTitle: "立即删除",
                    cancelTitle: "取消",
                    style: .critical,
                    isDestructive: true
                )
                guard confirmed else { return }
                let task = self.performArchiveDelete(internalPaths, from: archiveURL, targetPaneID: targetPaneID)
                await task.value
            }
        }
        if let pane = state.activePane,
            let cloudID = pane.activeCloudAccountID,
            let account = state.cloudAccount(id: cloudID)
        {
            let sel = overrideEntries ?? activeSelection
            guard !sel.isEmpty else { return nil }
            deleteCloudEntriesPermanently(sel, account: account, paneID: pane.id)
            return nil
        }
        if let pane = state.activePane, pane.activeServerID != nil {
            deleteRemoteEntry(entries: overrideEntries)
            return nil
        }
        let sel = overrideEntries ?? activeSelection
        guard !sel.isEmpty else { return nil }
        let targetPaneID = state.activePane?.id
        let partitioned = appUninstallService.partitionInstalledApps(from: sel)
        if !partitioned.apps.isEmpty {
            if state.settings.promptAppUninstallCleanup {
                return uninstallApps(
                    entries: partitioned.apps,
                    accompanyingNonAppEntries: partitioned.others,
                    mode: .deleteImmediately,
                    targetPaneID: targetPaneID
                )
            }
            return Task { @MainActor [weak self] in
                guard self != nil else { return }
                let confirmed = await WindowSheetCoordinator.confirm(
                    in: self?.window,
                    title: String(
                        format: GotooL10n.text("appUninstall.confirmDelete.title", defaultValue: "Delete %lld item(s) permanently?"),
                        Int64(sel.count)
                    ),
                    message: GotooL10n.text(
                        "appUninstall.confirmDelete.message",
                        defaultValue: "This cannot be undone. Items will be erased directly from disk."
                    ),
                    confirmTitle: GotooL10n.text("appUninstall.sheet.deleteImmediately", defaultValue: "Delete Immediately"),
                    cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
                    style: .critical,
                    isDestructive: true
                )
                guard confirmed else { return }
                let task = self?.performAppOnlyUninstall(
                    partitioned.apps,
                    accompanyingNonAppEntries: partitioned.others,
                    mode: .deleteImmediately,
                    targetPaneID: targetPaneID
                )
                await task?.value
            }
        }
        return Task { @MainActor [weak self] in
            guard self != nil else { return }
            let confirmed = await WindowSheetCoordinator.confirm(
                in: self?.window,
                title: "永久删除 \(sel.count) 个项目？",
                message: "此操作不可恢复，将直接从磁盘抹除。",
                confirmTitle: "立即删除",
                cancelTitle: "取消",
                style: .critical,
                isDestructive: true
            )
            guard confirmed else { return }
            let task = self?.performDirectDelete(sel, targetPaneID: targetPaneID)
            await task?.value
        }
    }

    @discardableResult
    internal func performArchiveDelete(
        _ internalPaths: [String],
        from archiveURL: URL,
        targetPaneID: UUID? = nil
    ) -> Task<Void, Never> {
        let resolvedPaneID = targetPaneID ?? state.activePane?.id
        let cachedPassword = resolvedPaneID.flatMap {
            ArchiveSessionPasswordStore.shared.password(for: archiveURL, sessionID: $0)
        }
        state.setStatus("正在从 \(archiveURL.lastPathComponent) 删除 \(internalPaths.count) 项…", severity: .info)
        return Task { @MainActor [weak self] in
            let result = await ArchiveBrowseService.deleteEntriesAsync(
                internalPaths,
                fromZipArchive: archiveURL,
                password: cachedPassword
            )
            guard let self else { return }
            switch result {
            case .success:
                if let pid = resolvedPaneID, self.paneExists(id: pid) {
                    self.state.updatePane(id: pid) {
                        $0.selection = []
                        $0.resolvedSelectedEntries = []
                    }
                }
                self.reloadVisibleArchivePanes(for: archiveURL)
                self.reloadVisiblePanesMatching(url: archiveURL.deletingLastPathComponent())
                self.state.setStatus("已从 \(archiveURL.lastPathComponent) 删除 \(internalPaths.count) 项", severity: .success)
            case .failure(let err):
                self.state.setStatus(err.inlineSummary, severity: .error)
                UserFacingErrorMapper.presentAlert(title: "删除归档条目失败", error: err, for: self.window)
            }
        }
    }

    @discardableResult
    internal func performDirectDelete(_ sel: [FileEntry], targetPaneID: UUID? = nil) -> Task<Void, Never> {
        let resolvedPaneID = targetPaneID ?? state.activePane?.id
        let count = sel.count
        let parentDirs = Set(sel.map { $0.url.deletingLastPathComponent() })
        return Task.detached(priority: .userInitiated) { [weak self] in
            let result = FileService.delete(sel, directly: true)
            await MainActor.run {
                guard let self else { return }
                switch result {
                case .success:
                    if let pid = resolvedPaneID, self.paneExists(id: pid) {
                        self.state.updatePane(id: pid) {
                            $0.selection = []
                            $0.resolvedSelectedEntries = []
                        }
                    }
                    for dir in parentDirs {
                        self.reloadVisiblePanesMatching(url: dir)
                    }
                    if let pid = resolvedPaneID, self.paneExists(id: pid) {
                        self.reloadPane(pid)
                    }
                    self.resyncVisibleLocalPanes()
                    self.state.setStatus("已永久删除 \(count) 项", severity: .success)
                case .failure(let err):
                    self.state.setStatus(err.inlineSummary, severity: .error)
                    UserFacingErrorMapper.presentAlert(title: "永久删除失败", error: err, for: self.window)
                }
            }
        }
    }

    private func transferToOtherPane(from paneID: UUID, isMove: Bool) {
        guard let tab = state.activeTab, tab.isMultiPane else { return }
        let panes = tab.visiblePanes
        guard let srcIdx = panes.firstIndex(where: { $0.id == paneID }) else { return }
        let src = panes[srcIdx]
        let dst = panes[(srcIdx + 1) % panes.count]
        let entries = src.selectedEntries
        guard !entries.isEmpty else {
            state.setStatus("请先选择要传输的项目", severity: .error)
            return
        }

        if dst.isBrowsingArchive {
            state.setStatus("目标窗格为只读压缩包，无法写入", severity: .info)
            return
        }

        if let archiveURL = src.activeArchiveURL {
            if isMove {
                state.setStatus("压缩包为只读虚拟目录，无法移动（请使用解压到另一窗格）", severity: .info)
                return
            }
            guard dst.activeServerID == nil && dst.activeCloudAccountID == nil && dst.currentURL.isFileURL else {
                state.setStatus("目标窗格不是本地目录，无法解压", severity: .error)
                return
            }
            extractArchiveEntries(entries, from: archiveURL, allEntries: src.archiveAllEntries, to: dst.currentURL)
            return
        }

        // 云端目标：本地 -> 云端上传 或 同账号云端移动/复制
        if let dstCloudID = dst.activeCloudAccountID,
            let dstAccount = state.cloudAccount(id: dstCloudID)
        {
            let dstFolderID = dst.cloudFolderID ?? dstAccount.rootFolderID
            if src.activeCloudAccountID == nil && src.activeServerID == nil {
                uploadLocalURLsToCloud(entries.map(\.url), account: dstAccount, folderID: dstFolderID, paneID: dst.id)
                return
            }
            if src.activeCloudAccountID == dstCloudID {
                if isMove {
                    let sourceParentIDs: [String]? = {
                        guard !src.isSearching,
                            let srcFolder = src.cloudFolderID,
                            !srcFolder.isEmpty,
                            srcFolder != GoogleDriveClient.sharedDrivesVirtualID
                        else {
                            return nil
                        }
                        return [srcFolder]
                    }()
                    moveCloudEntries(
                        entries,
                        toAccount: dstAccount,
                        folderID: dstFolderID,
                        paneID: dst.id,
                        sourcePaneID: src.id,
                        currentParentIDs: sourceParentIDs
                    )
                } else {
                    copyCloudEntries(
                        entries,
                        toAccount: dstAccount,
                        folderID: dstFolderID,
                        paneID: dst.id,
                        appendCopySuffix: (src.cloudFolderID ?? dstAccount.rootFolderID) == dstFolderID
                    )
                }
                return
            }
            state.setStatus("暂不支持跨云端账号直接传输，请先下载到本地", severity: .info)
            return
        }

        // 云端源 -> 本地目标下载（支持递归文件夹）
        if let srcCloudID = src.activeCloudAccountID,
            let srcAccount = state.cloudAccount(id: srcCloudID)
        {
            guard dst.activeServerID == nil && dst.currentURL.isFileURL else {
                state.setStatus("目标窗格不支持接收云端下载", severity: .error)
                return
            }
            downloadCloudEntriesToLocal(entries, account: srcAccount, destination: dst.currentURL)
            return
        }

        guard dst.activeServerID == nil, dst.currentURL.isFileURL else {
            state.setStatus("目标窗格不是本地目录", severity: .error)
            return
        }
        enqueueTransferWithConflictCheck(entries: entries, isMove: isMove, destination: dst.currentURL)
        state.setStatus("已加入任务队列：\(isMove ? "移动" : "复制")到 \(dst.currentURL.lastPathComponent)", severity: .info)
    }

    private func transferStashHere(isMove: Bool) {
        transferStashEntries(state.stashEntries, isMove: isMove)
    }

    public func transferStashEntries(_ entries: [FileEntry], isMove: Bool) {
        guard let pane = state.activePane else { return }
        guard !entries.isEmpty else { return }
        if let cloudID = pane.activeCloudAccountID,
            let account = state.cloudAccount(id: cloudID)
        {
            let localEntries = entries.filter { !$0.isRemote && $0.url.isFileURL }
            let localURLs = localEntries.map(\.url)
            guard !localURLs.isEmpty else {
                state.setStatus("暂存架中没有可上传的本地文件", severity: .info)
                return
            }
            uploadLocalURLsToCloud(localURLs, account: account, folderID: pane.cloudFolderID ?? account.rootFolderID, paneID: pane.id)
            if isMove {
                for entry in localEntries {
                    state.removeFromStash(id: entry.id)
                }
            }
            return
        }
        guard pane.activeServerID == nil, pane.currentURL.isFileURL else {
            state.setStatus("当前远程目录不支持传输暂存架项目", severity: .info)
            return
        }
        let dir = pane.currentURL
        let cloudURLs = entries.map(\.url).filter { CloudLocationURL.parse($0) != nil }
        let localItems = entries.filter { $0.url.isFileURL && !$0.isRemote }
        if !cloudURLs.isEmpty {
            downloadCloudURLs(cloudURLs, toLocalDirectory: dir)
        }
        if !localItems.isEmpty {
            enqueueTransferWithConflictCheck(entries: localItems, isMove: isMove, destination: dir)
        }
        if isMove {
            for entry in entries {
                state.removeFromStash(id: entry.id)
            }
        }
        state.setStatus("暂存架 \(entries.count) 项已加入任务队列", severity: .info)
    }

    public func pasteClipboardIntoStash() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            !urls.isEmpty
        {
            let entries = urls.filter { FileManager.default.fileExists(atPath: $0.path) }.map { FileService.makeEntry(for: $0) }
            if !entries.isEmpty {
                recordStashUserInteraction()
                state.addToStash(entries)
                state.setStatus("已从剪贴板添加 \(entries.count) 个文件到暂存架", severity: .success)
                return
            }
        }
        if let img = NSImage(pasteboard: pb),
            let png = ClipboardService.pngData(from: img)
        {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("GotooStashClipboard", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyyMMdd_HHmmss"
            let url = FileService.uniqueTarget(dir, "剪贴板图片_\(df.string(from: Date())).png")
            do {
                try png.write(to: url, options: .atomic)
                recordStashUserInteraction()
                state.addToStash([FileService.makeEntry(for: url)])
                state.setStatus("已捕获剪贴板图片至暂存架：\(url.lastPathComponent)", severity: .success)
                return
            } catch {
                let mapped = UserFacingErrorMapper.map(error, action: "写入剪贴板图片")
                state.setStatus(mapped.inlineSummary, severity: .error)
                return
            }
        }
        state.setStatus("剪贴板中没有文件或图片可暂存", severity: .info)
    }

    private func handleDrop(urls: [URL], to dest: URL, forceCopy: Bool, paneID: UUID) {
        if let parsedDest = CloudLocationURL.parse(dest),
            let account = state.cloudAccount(id: parsedDest.accountID)
        {
            let localURLs = urls.filter(\.isFileURL)
            if !localURLs.isEmpty {
                uploadLocalURLsToCloud(localURLs, account: account, folderID: parsedDest.remoteID, paneID: paneID)
                return
            }
            let sameAccountCloud = urls.filter { CloudLocationURL.parse($0)?.accountID == parsedDest.accountID }
            if !sameAccountCloud.isEmpty {
                if forceCopy {
                    copyCloudURLs(sameAccountCloud, toAccount: account, folderID: parsedDest.remoteID, paneID: paneID)
                } else {
                    moveCloudURLs(sameAccountCloud, toAccount: account, folderID: parsedDest.remoteID, paneID: paneID)
                }
                return
            }
            return
        }

        if let pane = state.tabs.flatMap(\.panes).first(where: { $0.id == paneID }),
            let cloudID = pane.activeCloudAccountID,
            let account = state.cloudAccount(id: cloudID)
        {
            let folderID = pane.cloudFolderID ?? account.rootFolderID
            let localURLs = urls.filter(\.isFileURL)
            if !localURLs.isEmpty {
                uploadLocalURLsToCloud(localURLs, account: account, folderID: folderID, paneID: paneID)
            }
            return
        }

        if let parsedArchive = ArchiveLocationURL.parse(dest) {
            guard ArchiveBrowseService.isWritableArchive(parsedArchive.archiveURL) else {
                state.setStatus("此归档格式为只读，无法拖入添加文件", severity: .info)
                return
            }
            let localURLs = urls.filter(\.isFileURL)
            guard !localURLs.isEmpty else { return }
            addLocalFilesToArchive(
                localURLs,
                archiveURL: parsedArchive.archiveURL,
                internalDirectory: parsedArchive.internalPath,
                paneID: paneID
            )
            return
        }

        guard dest.isFileURL else { return }
        enqueueDroppedURLs(urls, to: dest, forceCopy: forceCopy)
    }

    @discardableResult
    internal func addLocalFilesToArchive(
        _ localURLs: [URL],
        archiveURL: URL,
        internalDirectory: String,
        paneID: UUID
    ) -> Task<Void, Never> {
        let stdArchive = archiveURL.standardizedFileURL
        let targetLabel =
            internalDirectory.isEmpty
            ? stdArchive.lastPathComponent
            : "\(stdArchive.lastPathComponent)/\(internalDirectory)"
        return Task { @MainActor [weak self] in
            guard let self else { return }
            var password = ArchiveSessionPasswordStore.shared.password(for: stdArchive, sessionID: paneID)
            if password == nil {
                let isEncrypted = await BlockingIOExecutor.run(qos: .userInitiated) {
                    ArchiveBrowseService.zipContainsEncryptedEntries(at: stdArchive)
                }
                if isEncrypted {
                    guard
                        let entered = await ArchivePasswordPromptSheetController.presentSheet(
                            in: self.window,
                            archiveName: stdArchive.lastPathComponent,
                            isRetry: false
                        )
                    else {
                        self.state.setStatus(
                            GotooL10n.text("archive.add.status.cancelled", defaultValue: "Cancelled adding files to archive"),
                            severity: .info
                        )
                        return
                    }
                    ArchiveSessionPasswordStore.shared.setPassword(entered, for: stdArchive, sessionID: paneID)
                    password = entered
                }
            }
            self.state.setStatus("正在向 \(targetLabel) 添加 \(localURLs.count) 项…", severity: .info)
            let result = await ArchiveBrowseService.addEntriesAsync(
                localURLs,
                toZipArchive: stdArchive,
                inInternalDirectory: internalDirectory,
                password: password
            )
            switch result {
            case .success:
                self.reloadVisibleArchivePanes(for: stdArchive)
                self.reloadVisiblePanesMatching(url: stdArchive.deletingLastPathComponent())
                self.state.setStatus("已向 \(targetLabel) 添加 \(localURLs.count) 项", severity: .success)
            case .failure(let err):
                self.state.setStatus("添加到归档失败：\(err.message)", severity: .error)
            }
        }
    }

    @discardableResult
    internal func handleSidebarDrop(urls: [URL], node: SidebarNode, forceCopy: Bool) -> Task<Void, Never>? {
        if node.kind == .cloudAccount, let accountID = node.cloudAccountID {
            handleDropToCloudAccount(accountID: accountID, urls: urls)
            return nil
        }
        if node.kind == .tag {
            let localURLs = urls.filter(\.isFileURL)
            guard !localURLs.isEmpty else {
                state.setStatus("远程或云端项目暂不支持 Finder 标签", severity: .info)
                return nil
            }
            let report = FileService.appendFinderTag(node.title, to: urls)
            state.recordUsedTags([node.title])
            reportTagOperation(report)
            refresh()
            return nil
        }
        if node.kind == .trash {
            let fileURLs = urls.filter(\.isFileURL)
            guard !fileURLs.isEmpty else {
                state.setStatus("云端项目请使用右键「移到云端废纸篓」", severity: .info)
                return nil
            }
            let dropEntries = fileURLs.map { FileService.makeEntry(for: $0) }
            let partitioned = appUninstallService.partitionInstalledApps(from: dropEntries)
            if !partitioned.apps.isEmpty {
                let targetPaneID = state.activePane?.id
                if state.settings.promptAppUninstallCleanup {
                    return uninstallApps(
                        entries: partitioned.apps,
                        accompanyingNonAppEntries: partitioned.others,
                        mode: .moveToTrash,
                        targetPaneID: targetPaneID
                    )
                }
                return performAppOnlyUninstall(
                    partitioned.apps,
                    accompanyingNonAppEntries: partitioned.others,
                    mode: .moveToTrash,
                    targetPaneID: targetPaneID
                )
            }
            return Task.detached(priority: .userInitiated) { [weak self] in
                let result = FileService.trashURLsReturningTrashed(fileURLs)
                await MainActor.run {
                    guard let self else { return }
                    switch result {
                    case .failure(let err):
                        self.state.setStatus(err.message, severity: .error)
                    case .success(let trashedPairs):
                        if !trashedPairs.isEmpty {
                            self.state.undoService.record(.trashed(trashedPairs, label: "移到废纸篓 \(trashedPairs.count) 项"))
                        }
                        self.state.setStatus("已移到废纸篓：\(fileURLs.count) 项", severity: .success)
                        self.reloadAllVisiblePanes()
                        self.syncWorkspace()
                        self.syncToolbarAndStatus()
                    }
                }
            }
        }
        guard let path = node.path else { return nil }
        enqueueDroppedURLs(urls, to: URL(fileURLWithPath: path), forceCopy: forceCopy)
        return nil
    }

    private func enqueueDroppedURLs(_ urls: [URL], to dest: URL, forceCopy: Bool) {
        let cloudURLs = urls.filter { CloudLocationURL.parse($0) != nil }
        if !cloudURLs.isEmpty {
            downloadCloudURLs(cloudURLs, toLocalDirectory: dest)
        }
        let localURLs = urls.filter(\.isFileURL)
        guard !localURLs.isEmpty else { return }
        let useMove = FileDragDrop.shouldUseMove(
            urls: localURLs,
            destination: dest,
            forceCopy: forceCopy,
            sameVolumeMove: state.settings.sameVolumeMove
        )
        let validURLs = localURLs.filter { src in
            if FileService.isSelfOrDescendant(source: src, destination: dest) {
                return false
            }
            if useMove && FileDragDrop.isSameParentDirectory(src, destination: dest) {
                return false
            }
            return true
        }
        guard !validURLs.isEmpty else {
            if localURLs.contains(where: { FileService.isSelfOrDescendant(source: $0, destination: dest) }) {
                state.setStatus("不能将文件夹\(useMove ? "移动" : "复制")到自身或子目录内", severity: .error)
            }
            return
        }
        let entries = validURLs.map { FileService.makeEntry(for: $0) }
        enqueueTransferWithConflictCheck(entries: entries, isMove: useMove, destination: dest)
        state.setStatus("\(useMove ? "移动" : "复制") \(entries.count) 项 → \(dest.lastPathComponent)", severity: .info)
    }

    @discardableResult
    private func enqueueTransferWithConflictCheck(
        entries: [FileEntry],
        isMove: Bool,
        destination: URL,
        onAsyncTasksEnqueued: (([TaskQueue.TaskItem]) -> Void)? = nil
    ) -> [TaskQueue.TaskItem] {
        var enqueued: [TaskQueue.TaskItem] = []
        let entriesForConflictCheck: [FileEntry]
        if isMove {
            entriesForConflictCheck = entries
        } else {
            let sameDirEntries = entries.filter { FileDragDrop.isSameParentDirectory($0.url, destination: destination) }
            if !sameDirEntries.isEmpty {
                enqueued.append(
                    TaskQueue.shared.enqueue(sameDirEntries, kind: .copy, destination: destination, conflictPolicy: .keepBoth)
                )
            }
            entriesForConflictCheck = entries.filter { !FileDragDrop.isSameParentDirectory($0.url, destination: destination) }
        }
        guard !entriesForConflictCheck.isEmpty else { return enqueued }
        let urls = entriesForConflictCheck.map(\.url)
        if let fixed = state.settings.defaultConflictPolicy.directPolicy {
            enqueued.append(
                TaskQueue.shared.enqueue(entriesForConflictCheck, kind: isMove ? .move : .copy, destination: destination, conflictPolicy: fixed)
            )
            return enqueued
        }
        if FileService.detectConflicts(sources: urls, destination: destination).isEmpty {
            enqueued.append(
                TaskQueue.shared.enqueue(entriesForConflictCheck, kind: isMove ? .move : .copy, destination: destination, conflictPolicy: .keepBoth)
            )
            return enqueued
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let batches = await self.resolveTransferBatches(urls: urls, destination: destination)
            let entryByPath = Dictionary(
                entriesForConflictCheck.map { ($0.url.standardizedFileURL.path, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            var delayed: [TaskQueue.TaskItem] = []
            for (policy, batchURLs) in batches {
                let batchEntries = batchURLs.compactMap { entryByPath[$0.standardizedFileURL.path] }
                if !batchEntries.isEmpty {
                    delayed.append(
                        TaskQueue.shared.enqueue(batchEntries, kind: isMove ? .move : .copy, destination: destination, conflictPolicy: policy)
                    )
                }
            }
            onAsyncTasksEnqueued?(delayed)
        }
        return enqueued
    }

    private final class CutCompletionListenerBox {
        var id: UUID?
    }

    private func observeTasksCompletion(
        for tasks: [TaskQueue.TaskItem],
        onAllSucceeded: @escaping () -> Void
    ) {
        guard !tasks.isEmpty else { return }
        let box = CutCompletionListenerBox()
        let evaluate: () -> Void = { [weak self] in
            guard self != nil else {
                if let id = box.id {
                    TaskQueue.shared.removeChangeListener(id)
                    box.id = nil
                }
                return
            }
            var allFinished = true
            var hadFailureOrCancel = false
            for task in tasks {
                switch task.state {
                case .waiting, .running, .paused:
                    allFinished = false
                case .finished:
                    break
                case .cancelled, .failed:
                    hadFailureOrCancel = true
                }
            }
            guard allFinished || hadFailureOrCancel else { return }
            if let id = box.id {
                TaskQueue.shared.removeChangeListener(id)
                box.id = nil
            }
            if !hadFailureOrCancel {
                onAllSucceeded()
            }
        }
        box.id = TaskQueue.shared.addChangeListener(evaluate)
        evaluate()
    }

    private func observeCutCompletion(for tasks: [TaskQueue.TaskItem], expectedCutPaths: Set<String>) {
        observeTasksCompletion(for: tasks) { [weak self] in
            guard let self else { return }
            if self.state.clipboardService.activeCutPaths == expectedCutPaths {
                self.state.clipboardService.consumeCut()
            }
        }
    }

    private func reportTagOperation(_ report: FileService.FinderTagOperationReport) {
        let skippedSuffix = report.skippedCount > 0 ? "（已跳过 \(report.skippedCount) 个远程项）" : ""
        if report.hasFailures {
            let firstErr = report.failures.first ?? "写入失败"
            if report.affectedCount > 0 {
                state.setStatus("部分标签写入失败（成功 \(report.affectedCount) 项，失败 \(report.failures.count) 项）：\(firstErr)", severity: .error)
            } else {
                state.setStatus("标签写入失败：\(firstErr)", severity: .error)
            }
            return
        }
        guard report.affectedCount > 0 else {
            if report.skippedCount > 0 {
                state.setStatus("远程或云端项目暂不支持 Finder 标签", severity: .info)
            }
            return
        }
        switch report.action {
        case .added(let name):
            let base = report.affectedCount > 1 ? "已为 \(report.affectedCount) 项添加标签「\(name)」" : "已添加标签「\(name)」"
            state.setStatus(base + skippedSuffix, severity: .success)
        case .removed(let name):
            let base = report.affectedCount > 1 ? "已从 \(report.affectedCount) 项移除标签「\(name)」" : "已移除标签「\(name)」"
            state.setStatus(base + skippedSuffix, severity: .success)
        case .updated:
            let base = report.affectedCount > 1 ? "已更新 \(report.affectedCount) 项标签" : "已更新标签"
            state.setStatus(base + skippedSuffix, severity: .success)
        case .cleared:
            let base = report.affectedCount > 1 ? "已清除 \(report.affectedCount) 项标签" : "已清除标签"
            state.setStatus(base + skippedSuffix, severity: .success)
        }
    }

    private func refreshedEntriesFromDisk(_ entries: [FileEntry]) -> [FileEntry] {
        entries.map { item in
            guard !item.isRemote && item.url.isFileURL else { return item }
            return FileService.makeEntry(for: item.url)
        }
    }

    private func recordTagChangesForUndo(_ previousSnapshots: [(url: URL, tags: [String])], action: FileService.FinderTagOperationReport.Action) {
        let changes = previousSnapshots.compactMap { item -> (url: URL, previous: [String], updated: [String])? in
            let updated = (try? item.url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
            guard item.tags != updated else { return nil }
            return (url: item.url, previous: item.tags, updated: updated)
        }
        guard !changes.isEmpty else { return }
        let label: String
        switch action {
        case .added(let name):
            label = "添加标签「\(name)」"
        case .removed(let name):
            label = "移除标签「\(name)」"
        case .updated:
            label = "编辑标签"
        case .cleared:
            label = "清除标签"
        }
        state.undoService.record(.tagChanges(changes, label: label))
    }

    private func applyTag(_ tag: String?, to entries: [FileEntry]) {
        let localURLs = FileService.localFileURLs(from: entries)
        let skipped = entries.count - localURLs.count
        let previousTags: [(url: URL, tags: [String])] = localURLs.map { url in
            let existing = (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
            return (url: url, tags: existing)
        }
        let report: FileService.FinderTagOperationReport
        if let tag {
            report = FileService.toggleFinderTag(tag, for: localURLs, skippedExternalCount: skipped)
            if case .added(let addedName) = report.action {
                state.recordUsedTags([addedName])
            }
        } else {
            report = FileService.clearFinderTags(for: localURLs, skippedExternalCount: skipped)
        }
        recordTagChangesForUndo(previousTags, action: report.action)
        reportTagOperation(report)
        if report.affectedCount > 0 || report.hasFailures {
            refresh()
        }
    }

    private func commitTokenFieldTags(previousCommon: [String], newTags: [String], to entries: [FileEntry]) {
        let localURLs = FileService.localFileURLs(from: entries)
        let skipped = entries.count - localURLs.count
        let previousTags: [(url: URL, tags: [String])] = localURLs.map { url in
            let existing = (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
            return (url: url, tags: existing)
        }
        let report = FileService.applyTokenFieldChanges(
            previousCommonTags: previousCommon,
            newTags: newTags,
            to: localURLs,
            skippedExternalCount: skipped
        )
        state.recordUsedTags(newTags)
        recordTagChangesForUndo(previousTags, action: report.action)
        reportTagOperation(report)
        if report.affectedCount > 0 || report.hasFailures {
            refresh()
        }
    }

    private func showFolderSymbolPicker(for entries: [FileEntry]) {
        let localFolders = entries.filter(FolderAppearanceService.isLocalFolderCandidate)
        guard let primary = localFolders.first else {
            state.setStatus(
                GotooL10n.text("folderAppearance.error.nonLocal", defaultValue: "Folder symbols and colors can only be customized for local folders."),
                severity: .info
            )
            return
        }
        let hostWindow = window
        let autoEnabled = state.settings.automaticFolderSymbolsEnabled
        Task { @MainActor [weak self] in
            guard let self else { return }
            let primaryAppearance =
                await FolderAppearanceService.shared.appearance(for: primary, automaticEnabled: autoEnabled)
                ?? FolderAppearanceService.classifyDirectory(at: primary.url, automaticEnabled: autoEnabled)
            let existingOverrides = localFolders.map { FolderAppearanceService.readOverride(for: $0.url) }
            let initialSymbol: String? =
                if let firstSym = existingOverrides.first??.symbolName,
                    existingOverrides.allSatisfy({ $0?.symbolName == firstSym })
                {
                    firstSym
                } else {
                    nil
                }
            let initialColor: String? =
                if let firstCol = existingOverrides.first??.colorHex,
                    existingOverrides.allSatisfy({ $0?.colorHex?.caseInsensitiveCompare(firstCol) == .orderedSame })
                {
                    firstCol
                } else {
                    nil
                }
            let initialOverride = FolderAppearanceOverride(symbolName: initialSymbol, colorHex: initialColor)
            let decision = await FolderSymbolPickerSheetController.present(
                entries: localFolders,
                primaryAppearance: primaryAppearance,
                initialOverride: initialOverride.isEmpty ? nil : initialOverride,
                in: hostWindow
            )
            switch decision {
            case .cancel:
                return
            case .automatic:
                self.resetFolderAppearance(for: localFolders)
            case .apply(let symbolName, let colorHex):
                let updated = FolderAppearanceOverride(symbolName: symbolName, colorHex: colorHex)
                self.applyFolderAppearanceUpdates(
                    entries: localFolders,
                    label: GotooL10n.text("folderAppearance.undo.changeSymbol", defaultValue: "Change Folder Symbol")
                ) { _ in
                    updated.isEmpty ? nil : updated
                }
            }
        }
    }

    private func applyFolderColor(_ colorHex: String?, to entries: [FileEntry]) {
        let localFolders = entries.filter(FolderAppearanceService.isLocalFolderCandidate)
        guard !localFolders.isEmpty else {
            state.setStatus(
                GotooL10n.text("folderAppearance.error.nonLocal", defaultValue: "Folder symbols and colors can only be customized for local folders."),
                severity: .info
            )
            return
        }
        let label =
            colorHex != nil
            ? GotooL10n.text("folderAppearance.undo.changeColor", defaultValue: "Change Folder Color")
            : GotooL10n.text("folderAppearance.undo.clearColor", defaultValue: "Clear Folder Color")
        applyFolderAppearanceUpdates(entries: localFolders, label: label) { existing in
            let next = FolderAppearanceOverride(symbolName: existing?.symbolName, colorHex: colorHex)
            return next.isEmpty ? nil : next
        }
    }

    private func resetFolderAppearance(for entries: [FileEntry]) {
        let localFolders = entries.filter(FolderAppearanceService.isLocalFolderCandidate)
        guard !localFolders.isEmpty else { return }
        applyFolderAppearanceUpdates(
            entries: localFolders,
            label: GotooL10n.text("folderAppearance.undo.resetAutomatic", defaultValue: "Reset Folder Symbol")
        ) { _ in nil }
    }

    private func applyFolderAppearanceUpdates(
        entries: [FileEntry],
        label: String,
        transform: (FolderAppearanceOverride?) -> FolderAppearanceOverride?
    ) {
        var changes: [(url: URL, previous: FolderAppearanceOverride?, updated: FolderAppearanceOverride?)] = []
        var firstError: String?

        for entry in entries {
            let previous = FolderAppearanceService.readOverride(for: entry.url)
            let updated = transform(previous)
            if previous == updated { continue }
            do {
                try FolderAppearanceService.writeOverride(updated, for: entry.url)
                changes.append((url: entry.url, previous: previous, updated: updated))
            } catch let opErr as FileOpError {
                if firstError == nil { firstError = opErr.message }
            } catch {
                if firstError == nil { firstError = error.localizedDescription }
            }
        }

        if !changes.isEmpty {
            state.undoService.record(.folderAppearanceChanges(changes, label: label))
            let affectedURLs = changes.map(\.url)
            ThumbnailService.shared.invalidateFolderAppearance(for: affectedURLs)
            Task {
                await FolderAppearanceService.shared.invalidate(urls: affectedURLs)
            }
            reloadAllVisiblePanes()
            syncWorkspace()
        }

        if let firstError {
            state.setStatus(firstError, severity: .error)
        } else if !changes.isEmpty {
            state.setStatus(label, severity: .success)
        }
    }

    private func showTagEditorPopover(for entries: [FileEntry]) {
        let localURLs = FileService.localFileURLs(from: entries)
        guard !localURLs.isEmpty else {
            state.setStatus("远程或云端项目暂不支持 Finder 标签", severity: .info)
            return
        }
        tagEditorPopover?.close()

        let currentEntries = refreshedEntriesFromDisk(entries)
        let controller = FinderTagPopoverController(entries: currentEntries)
        controller.onToggleTag = { [weak self] tagName in
            guard let self else { return currentEntries }
            self.applyTag(tagName, to: currentEntries)
            return self.refreshedEntriesFromDisk(currentEntries)
        }
        controller.onCommitTags = { [weak self] previousCommon, newTags in
            guard let self else { return currentEntries }
            self.commitTokenFieldTags(previousCommon: previousCommon, newTags: newTags, to: currentEntries)
            return self.refreshedEntriesFromDisk(currentEntries)
        }
        controller.onClearTags = { [weak self] in
            guard let self else { return currentEntries }
            self.applyTag(nil, to: currentEntries)
            return self.refreshedEntriesFromDisk(currentEntries)
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = controller
        controller.onRequestClose = { [weak popover] in
            popover?.performClose(nil)
        }
        tagEditorPopover = popover

        let anchorView: NSView = workspaceContainer
        let anchorRect: NSRect
        if let win = window {
            let ptInWin = win.mouseLocationOutsideOfEventStream
            let ptInView = anchorView.convert(ptInWin, from: nil)
            if anchorView.bounds.contains(ptInView) {
                anchorRect = NSRect(x: ptInView.x - 4, y: ptInView.y - 4, width: 8, height: 8)
            } else {
                anchorRect = NSRect(x: anchorView.bounds.midX - 4, y: anchorView.bounds.midY - 4, width: 8, height: 8)
            }
        } else {
            anchorRect = NSRect(x: anchorView.bounds.midX - 4, y: anchorView.bounds.midY - 4, width: 8, height: 8)
        }
        popover.show(relativeTo: anchorRect, of: anchorView, preferredEdge: .maxY)
    }

    public func compressEntries(_ entries: [FileEntry]) {
        guard !entries.isEmpty, let dir = state.activePane?.currentURL else { return }
        TaskQueue.shared.enqueue(entries, kind: .compress, destination: dir)
        state.setStatus("已加入压缩任务队列", severity: .info)
    }

    public func compressWithOptions() {
        let sel = activeSelection
        guard !sel.isEmpty, let dir = state.activePane?.currentURL else { return }
        let defName = sel.count == 1 ? sel[0].name : "GotooArchive"
        let win = CompressOptionsWindowController(defaultName: defName)
        win.onConfirm = { name, format, excludes, pwd in
            TaskQueue.shared.enqueue(sel, kind: .compress, destination: dir, archiveFormat: format, archiveName: name, excludePatterns: excludes, password: pwd)
        }
        compressWindow = win
        win.showWindow(nil)
        win.window?.makeKeyAndOrderFront(nil)
    }

    public func extractSelected() {
        guard let first = activeSelection.first, first.isArchive, let dir = state.activePane?.currentURL else {
            state.setStatus("请选择压缩归档文件", severity: .error)
            return
        }
        enqueueArchiveExtraction(first, to: dir)
    }

    public func extractToFolder() {
        guard let first = activeSelection.first, first.isArchive else {
            state.setStatus("请选择压缩归档文件", severity: .error)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "选择解压目标文件夹"
        panel.prompt = "解压到此处"
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let dest = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            self.enqueueArchiveExtraction(first, to: dest)
        }
    }

    private func enqueueArchiveExtraction(_ entry: FileEntry, to destination: URL) {
        let archiveURL = entry.url.standardizedFileURL
        let sessionID = state.activePane?.id
        let cachedPassword = sessionID.flatMap {
            ArchiveSessionPasswordStore.shared.password(for: archiveURL, sessionID: $0)
        }
        if cachedPassword == nil && ArchiveBrowseService.zipContainsEncryptedEntries(at: archiveURL) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard
                    let entered = await ArchivePasswordPromptSheetController.presentSheet(
                        in: self.window,
                        archiveName: archiveURL.lastPathComponent,
                        isRetry: false
                    )
                else {
                    return
                }
                if let sessionID {
                    ArchiveSessionPasswordStore.shared.setPassword(entered, for: archiveURL, sessionID: sessionID)
                }
                TaskQueue.shared.enqueue([entry], kind: .extract, destination: destination, password: entered)
                self.state.setStatus("已加入解压任务队列 → \(destination.lastPathComponent)", severity: .info)
            }
            return
        }
        TaskQueue.shared.enqueue([entry], kind: .extract, destination: destination, password: cachedPassword)
        state.setStatus("已加入解压任务队列 → \(destination.lastPathComponent)", severity: .info)
    }

    public var currentArchiveInspectorWindow: ArchiveInspectorWindowController? { archiveInspectorWindow }
    public var currentMarkdownEditorWindow: MarkdownEditorWindowController? { markdownEditorWindow }
    public var currentMarkdownPeekPanel: MarkdownPeekPanelController? { markdownPeekPanel }

    public func showMarkdownPeek(for url: URL) {
        guard url.isFileURL, MarkdownDocumentService.isMarkdownFile(for: url) else { return }
        markdownPeekPanel?.close()
        let panel = MarkdownPeekPanelController(fileURL: url)
        panel.onOpenInEditor = { [weak self] editorURL in
            self?.showMarkdownEditor(for: editorURL)
        }
        markdownPeekPanel = panel
        panel.showWindow(nil)
        panel.window?.makeKeyAndOrderFront(nil)
    }

    public func showMarkdownEditor(
        for url: URL? = nil,
        initialMode: MarkdownEditorWindowController.ViewMode = .split
    ) {
        let target: URL?
        if let url {
            target = url
        } else if let first = activeSelection.first,
            !first.isDirectory,
            !first.isRemote,
            first.url.isFileURL,
            MarkdownDocumentService.isMarkdownFile(for: first.url)
        {
            target = first.url
        } else {
            target = nil
        }
        guard let target else {
            state.setStatus(
                GotooL10n.text(
                    "markdown.editor.status.selectMarkdownFile",
                    defaultValue: "Please select a local Markdown file (.md, .markdown, .mdown, .mkd)"
                ),
                severity: .info
            )
            return
        }
        let standardized = target.standardizedFileURL
        if let existing = markdownEditorWindow, existing.fileURL == standardized {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let ctrl = MarkdownEditorWindowController(fileURL: standardized, initialMode: initialMode)
        ctrl.onDidSave = { [weak self] savedURL in
            guard let self else { return }
            self.state.setStatus(
                String(
                    format: GotooL10n.text(
                        "markdown.editor.status.savedFile",
                        defaultValue: "Saved %@"
                    ),
                    savedURL.lastPathComponent
                ),
                severity: .success
            )
            self.previewPanel.setEntries(self.activeSelection, force: true)
            self.refresh()
        }
        markdownEditorWindow = ctrl
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
    }

    public func browseArchive(for url: URL? = nil, inPane paneID: UUID? = nil) {
        let target: URL?
        if let url {
            target = url
        } else if let first = activeSelection.first, first.isArchive, !first.isRemote, first.url.isFileURL {
            target = first.url
        } else {
            target = nil
        }
        guard let target else {
            state.setStatus(
                GotooL10n.text(
                    "archive.browse.status.selectLocalArchive",
                    defaultValue: "Please select a local archive first (ZIP / TAR / TAR.GZ / TAR.BZ2 / TAR.XZ / 7Z / RAR)"
                ),
                severity: .info
            )
            return
        }
        guard ArchiveBrowseService.isSupportedArchive(target) else {
            state.setStatus(
                GotooL10n.text(
                    "archive.browse.status.unsupportedFormat",
                    defaultValue: "Browsing this archive format is not supported yet; use \"Extract Here\" to unpack"
                ),
                severity: .info
            )
            return
        }
        if state.settings.openArchivesInline,
            let targetPaneID = paneID ?? state.activePane?.id
        {
            navigatePane(targetPaneID, to: ArchiveLocationURL.make(archiveURL: target, internalPath: ""))
        } else {
            showArchiveInspector(for: target)
        }
    }

    public func showArchiveInspector(for url: URL? = nil) {
        let target: URL?
        if let url {
            target = url
        } else if let first = activeSelection.first, first.isArchive, !first.isRemote {
            target = first.url
        } else {
            target = nil
        }
        guard let target else {
            state.setStatus(
                GotooL10n.text(
                    "archive.browse.status.selectLocalArchive",
                    defaultValue: "Please select a local archive first (ZIP / TAR / TAR.GZ / TAR.BZ2 / TAR.XZ / 7Z / RAR)"
                ),
                severity: .info
            )
            return
        }
        guard ArchiveBrowseService.isSupportedArchive(target) else {
            state.setStatus(
                GotooL10n.text(
                    "archive.browse.status.unsupportedFormat",
                    defaultValue: "Browsing this archive format is not supported yet; use \"Extract Here\" to unpack"
                ),
                severity: .info
            )
            return
        }
        let ctrl = ArchiveInspectorWindowController(archiveURL: target)
        ctrl.onExtracted = { [weak self] msg in
            self?.state.setStatus(msg, severity: .success)
            self?.refresh()
        }
        archiveInspectorWindow = ctrl
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - 压缩包内联只读浏览、快速查看与按需解压

    private enum ArchiveExtractDestinationMode {
        case alongsideArchive
        case otherPane
        case chooseFolder
    }

    private func loadArchiveDirectory(
        paneID: UUID,
        archiveURL: URL,
        internalPath: String,
        recordHistory: Bool,
        fromSync: Bool = false,
        forceReload: Bool = false,
        preserveSearchUIState: Bool = false
    ) {
        let stdArchive = archiveURL.standardizedFileURL
        let trimmedInternal = internalPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let normalizedInternal = trimmedInternal.isEmpty ? "" : (ArchiveBrowseService.sanitizeRelativePath(trimmedInternal) ?? "")
        let targetURL = ArchiveLocationURL.make(archiveURL: stdArchive, internalPath: normalizedInternal)
        let loadSource = PaneLoadSource.archiveDirectory(archiveURL: stdArchive, internalPath: normalizedInternal)

        guard FileManager.default.fileExists(atPath: stdArchive.path) else {
            let notFoundMessage = String(
                format: GotooL10n.text("archive.load.error.notFoundFormat", defaultValue: "Archive not found: %@"),
                stdArchive.lastPathComponent
            )
            _ = beginPaneLoad(for: paneID)
            var hadSearchState = false
            state.updatePane(id: paneID) { pane in
                hadSearchState = Self.hasActiveSearchUIState(pane)
                if recordHistory && pane.currentURL.absoluteString != targetURL.absoluteString {
                    pane.backStack.append(pane.currentURL)
                    pane.forwardStack.removeAll()
                }
                pane.currentURL = targetURL
                pane.activeArchiveURL = stdArchive
                pane.archiveInternalPath = normalizedInternal
                pane.archiveAllEntries = []
                pane.entries = []
                pane.selection = []
                pane.resolvedSelectedEntries = []
                if !preserveSearchUIState {
                    pane.resetSearchState()
                }
                pane.activeServerID = nil
                pane.remotePath = nil
                pane.activeCloudAccountID = nil
                pane.cloudFolderID = nil
                pane.cloudBreadcrumbs = []
                var actions: [PaneLoadAction] = [.retry, .goUp]
                if pane.canGoBack {
                    actions.append(.goBack)
                }
                pane.loadState = .failed(
                    source: loadSource,
                    title: GotooL10n.text("archive.load.error.title", defaultValue: "Failed to open archive"),
                    message: notFoundMessage,
                    actions: actions
                )
            }
            if !fromSync {
                state.setActivePane(id: paneID)
            }
            if !preserveSearchUIState {
                clearToolbarSearchIfNeeded(for: paneID, hadSearchState: hadSearchState)
            }
            syncTabBar()
            syncWorkspace()
            syncToolbarAndStatus()
            state.setStatus(notFoundMessage, severity: .error)
            return
        }
        guard ArchiveBrowseService.isSupportedArchive(stdArchive) else {
            state.setStatus("暂不支持内联浏览该压缩格式：\(stdArchive.lastPathComponent)", severity: .error)
            return
        }

        let existingPane = state.activeTab?.panes.first(where: { $0.id == paneID })
        let sameArchive =
            existingPane?.activeArchiveURL?.standardizedFileURL.path == stdArchive.path
            && !(existingPane?.archiveAllEntries.isEmpty ?? true)
            && !forceReload

        if sameArchive, let existing = existingPane {
            let direct = ArchiveBrowseService.children(of: normalizedInternal, in: existing.archiveAllEntries)
            let mapped = direct.map { FileEntry.fromArchiveEntry($0, in: stdArchive) }
            let sorted = FileService.sortEntries(
                mapped,
                by: existing.sortKey,
                ascending: existing.sortAscending,
                folderPlacement: state.settings.folderPlacement
            )
            var hadSearchState = false
            state.updatePane(id: paneID) { pane in
                hadSearchState = Self.hasActiveSearchUIState(pane)
                if recordHistory && pane.currentURL.absoluteString != targetURL.absoluteString {
                    pane.backStack.append(pane.currentURL)
                    pane.forwardStack.removeAll()
                }
                pane.currentURL = targetURL
                pane.activeArchiveURL = stdArchive
                pane.archiveInternalPath = normalizedInternal
                pane.entries = sorted
                pane.selection = []
                pane.resolvedSelectedEntries = []
                if !preserveSearchUIState {
                    pane.resetSearchState()
                }
                pane.activeServerID = nil
                pane.remotePath = nil
                pane.activeCloudAccountID = nil
                pane.cloudFolderID = nil
                pane.cloudBreadcrumbs = []
                pane.loadState = .idle
            }
            if !fromSync {
                state.setActivePane(id: paneID)
            }
            if !preserveSearchUIState {
                clearToolbarSearchIfNeeded(for: paneID, hadSearchState: hadSearchState)
            }
            workspaceGrid.paneView(for: paneID)?.browserView.columnsView.resetNavigationState()
            syncTabBar()
            syncWorkspace()
            syncToolbarAndStatus()
            let suffix = normalizedInternal.isEmpty ? stdArchive.lastPathComponent : "\(stdArchive.lastPathComponent)/\(normalizedInternal)"
            let modeTag = ArchiveBrowseService.isWritableArchive(stdArchive) ? "可写 ZIP" : "只读归档"
            state.setStatus("\(sorted.count) 个项目 · \(suffix)（\(modeTag)）", severity: .info)
            return
        }

        let token = beginPaneLoad(for: paneID)
        let wasDifferentArchive =
            existingPane?.activeArchiveURL != nil
            && existingPane?.activeArchiveURL?.standardizedFileURL.path != stdArchive.path
        if wasDifferentArchive {
            ArchivePreviewCache.shared.evictSession(paneID)
            ArchiveSessionPasswordStore.shared.clearSession(paneID)
        }

        let loadingMessage = String(
            format: GotooL10n.text("archive.load.status.loadingFormat", defaultValue: "Reading archive: %@…"),
            stdArchive.lastPathComponent
        )
        var hadSearchState = false
        state.updatePane(id: paneID) { pane in
            hadSearchState = Self.hasActiveSearchUIState(pane)
            if recordHistory && pane.currentURL.absoluteString != targetURL.absoluteString {
                pane.backStack.append(pane.currentURL)
                pane.forwardStack.removeAll()
            }
            pane.currentURL = targetURL
            pane.activeArchiveURL = stdArchive
            pane.archiveInternalPath = normalizedInternal
            pane.archiveAllEntries = []
            pane.entries = []
            pane.selection = []
            pane.resolvedSelectedEntries = []
            pane.resetSearchState()
            pane.activeServerID = nil
            pane.remotePath = nil
            pane.activeCloudAccountID = nil
            pane.cloudFolderID = nil
            pane.cloudBreadcrumbs = []
            pane.loadState = .loading(source: loadSource, message: loadingMessage)
        }
        if !fromSync {
            state.setActivePane(id: paneID)
        }
        clearToolbarSearchIfNeeded(for: paneID, hadSearchState: hadSearchState)
        workspaceGrid.paneView(for: paneID)?.browserView.columnsView.resetNavigationState()
        syncTabBar()
        syncWorkspace()
        syncToolbarAndStatus()
        state.setStatus(loadingMessage, severity: .info)

        archiveListReloadCountForTesting += 1
        directoryLoadTaskByPane[paneID] = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.runArchiveOperationWithPassword(archiveURL: stdArchive, sessionID: paneID) { password in
                await ArchiveBrowseService.listEntriesAsync(in: stdArchive, password: password)
            }
            defer {
                if self.remoteLoadTokenByPane[paneID] == token {
                    self.directoryLoadTaskByPane.removeValue(forKey: paneID)
                }
            }
            guard !Task.isCancelled, self.remoteLoadTokenByPane[paneID] == token else { return }
            guard let currentPane = self.state.activeTab?.panes.first(where: { $0.id == paneID }),
                currentPane.activeArchiveURL?.standardizedFileURL.path == stdArchive.path
            else {
                return
            }

            switch result {
            case .success(let allEntries):
                let direct = ArchiveBrowseService.children(of: currentPane.archiveInternalPath, in: allEntries)
                let mapped = direct.map { FileEntry.fromArchiveEntry($0, in: stdArchive) }
                let sorted = FileService.sortEntries(
                    mapped,
                    by: currentPane.sortKey,
                    ascending: currentPane.sortAscending,
                    folderPlacement: self.state.settings.folderPlacement
                )
                self.state.updatePane(id: paneID) { p in
                    p.archiveAllEntries = allEntries
                    p.entries = sorted
                    p.loadState = .idle
                }
                self.syncWorkspace()
                self.syncToolbarAndStatus()
                if paneID == self.state.activePane?.id {
                    let modeTag = ArchiveBrowseService.isWritableArchive(stdArchive) ? "可写 ZIP" : "只读归档"
                    self.state.setStatus("\(sorted.count) 个项目 · \(stdArchive.lastPathComponent)（\(modeTag)）", severity: .info)
                }
            case .failure(let err):
                self.state.updatePane(id: paneID) { p in
                    p.archiveAllEntries = []
                    p.entries = []
                    var actions: [PaneLoadAction] = [.retry, .goUp]
                    if p.canGoBack {
                        actions.append(.goBack)
                    }
                    p.loadState = .failed(
                        source: .archiveDirectory(archiveURL: stdArchive, internalPath: currentPane.archiveInternalPath),
                        title: GotooL10n.text("archive.load.error.title", defaultValue: "Failed to open archive"),
                        message: err.message,
                        actions: actions
                    )
                }
                self.syncWorkspace()
                self.syncToolbarAndStatus()
                self.state.setStatus(err.message, severity: .error)
            }
        }
    }

    private func runArchiveOperationWithPassword<T>(
        archiveURL: URL,
        sessionID: UUID?,
        operation: @escaping (_ password: String?) async -> Result<T, FileOpError>
    ) async -> Result<T, FileOpError> {
        let stdArchive = archiveURL.standardizedFileURL
        var currentPassword = sessionID.flatMap {
            ArchiveSessionPasswordStore.shared.password(for: stdArchive, sessionID: $0)
        }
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
                if isRetry, let sessionID {
                    ArchiveSessionPasswordStore.shared.removePassword(for: stdArchive, sessionID: sessionID)
                }
                guard
                    let entered = await ArchivePasswordPromptSheetController.presentSheet(
                        in: window,
                        archiveName: stdArchive.lastPathComponent,
                        isRetry: isRetry,
                        errorMessage: isRetry ? err.message : nil
                    )
                else {
                    return .failure(err)
                }
                guard !Task.isCancelled else { return .failure(err) }
                currentPassword = entered
                if let sessionID {
                    ArchiveSessionPasswordStore.shared.setPassword(entered, for: stdArchive, sessionID: sessionID)
                }
            }
        }
        return .failure(FileOpError(message: "操作已取消"))
    }

    private func reloadVisibleArchivePanes(for archiveURL: URL) {
        let stdPath = archiveURL.standardizedFileURL.path
        let matchingPanes = (state.activeTab?.panes ?? []).filter {
            $0.activeArchiveURL?.standardizedFileURL.path == stdPath
        }
        for pane in matchingPanes {
            loadArchiveDirectory(
                paneID: pane.id,
                archiveURL: archiveURL,
                internalPath: pane.archiveInternalPath,
                recordHistory: false,
                forceReload: true
            )
        }
    }

    private func openArchiveMemberEntry(
        _ entry: FileEntry,
        parsed: (archiveURL: URL, internalPath: String),
        inPane paneID: UUID
    ) {
        state.setStatus("正在提取预览文件：\(entry.name)…", severity: .info)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.runArchiveOperationWithPassword(archiveURL: parsed.archiveURL, sessionID: paneID) { password in
                await ArchivePreviewCache.shared.materializeAsync(
                    entryPath: parsed.internalPath,
                    in: parsed.archiveURL,
                    sessionID: paneID,
                    password: password
                )
            }
            switch result {
            case .success(let localURL):
                if FileQuarantine.hasQuarantineAttribute(at: parsed.archiveURL) {
                    if case .failure(let err) = FileQuarantine.propagate(from: parsed.archiveURL, to: localURL) {
                        self.state.setStatus("安全隔离校验失败，已阻止打开：\(err.message)", severity: .error)
                        return
                    }
                    if case .failure(let err) = FileQuarantine.ensureQuarantined(at: localURL) {
                        self.state.setStatus("安全隔离校验失败，已阻止打开：\(err.message)", severity: .error)
                        return
                    }
                }
                NSWorkspace.shared.open(localURL)
                self.state.setStatus("已打开归档文件：\(entry.name)", severity: .info)
            case .failure(let err):
                self.state.setStatus("无法打开归档文件：\(err.message)", severity: .error)
            }
        }
    }

    private func materializeArchiveSelectionForQuickLook(openPanelWhenReady: Bool) {
        guard let pane = state.activePane else { return }
        let paneID = pane.id
        let targets: [(archiveURL: URL, internalPath: String)] = activeSelection.compactMap { entry in
            guard !entry.isDirectory, let parsed = ArchiveLocationURL.parse(entry.url) else { return nil }
            return parsed
        }
        guard !targets.isEmpty else {
            if openPanelWhenReady {
                QLPreviewPanel.shared()?.makeKeyAndOrderFront(nil)
            }
            return
        }

        let uncached = targets.filter {
            ArchivePreviewCache.shared.cachedFileURL(
                entryPath: $0.internalPath,
                in: $0.archiveURL
            ) == nil
        }

        if uncached.isEmpty {
            if let panel = QLPreviewPanel.shared() {
                if openPanelWhenReady {
                    panel.makeKeyAndOrderFront(nil)
                }
                panel.reloadData()
            }
            return
        }

        archiveQuickLookTask?.cancel()
        state.setStatus("正在准备快速查看（提取 \(uncached.count) 个归档文件）…", severity: .info)
        archiveQuickLookTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var firstError: String?
            for item in uncached {
                if Task.isCancelled { return }
                let res = await self.runArchiveOperationWithPassword(archiveURL: item.archiveURL, sessionID: paneID) { password in
                    await ArchivePreviewCache.shared.materializeAsync(
                        entryPath: item.internalPath,
                        in: item.archiveURL,
                        sessionID: paneID,
                        password: password
                    )
                }
                if case .failure(let err) = res, firstError == nil {
                    firstError = err.message
                }
            }
            guard !Task.isCancelled else { return }
            if let firstError, self.resolvedQuickLookURLs().isEmpty {
                self.state.setStatus("快速查看失败：\(firstError)", severity: .error)
                return
            }
            if let panel = QLPreviewPanel.shared() {
                if openPanelWhenReady && !panel.isVisible {
                    panel.makeKeyAndOrderFront(nil)
                }
                panel.reloadData()
            }
        }
    }

    private final class QuickLookTransferContinuationBox: Sendable {
        private let continuation: OSAllocatedUnfairLock<CheckedContinuation<OpResult, Never>?>

        init(_ continuation: CheckedContinuation<OpResult, Never>) {
            self.continuation = OSAllocatedUnfairLock(initialState: continuation)
        }

        func resume(returning result: OpResult) {
            let cont = continuation.withLock { state -> CheckedContinuation<OpResult, Never>? in
                let current = state
                state = nil
                return current
            }
            cont?.resume(returning: result)
        }
    }

    @MainActor
    private final class QuickLookListenerHandle {
        var id: UUID?

        func clear() {
            if let id {
                TaskQueue.shared.removeChangeListener(id)
                self.id = nil
            }
        }
    }

    private struct RemoteQuickLookDownloadOutcome: Sendable {
        let result: OpResult
        let pendingCacheKey: RemotePreviewCache.CacheKey?
        let pendingFileURL: URL?

        init(
            result: OpResult,
            pendingCacheKey: RemotePreviewCache.CacheKey? = nil,
            pendingFileURL: URL? = nil
        ) {
            self.result = result
            self.pendingCacheKey = pendingCacheKey
            self.pendingFileURL = pendingFileURL
        }
    }

    private nonisolated static let quickLookDownloadCancelledResult: OpResult = .failure(FileOpError(message: "已取消下载"))
    private nonisolated static let quickLookDownloadCancelledOutcome = RemoteQuickLookDownloadOutcome(
        result: quickLookDownloadCancelledResult
    )

    private enum RemoteQuickLookTarget: Sendable {
        case server(
            entry: FileEntry,
            config: ServerConnectionConfig,
            remotePath: String,
            cacheKey: RemotePreviewCache.CacheKey
        )
        case cloud(entry: FileEntry, account: CloudDriveAccount)
    }

    private func isQuickLookPanelVisible() -> Bool {
        if let override = quickLookPanelVisibilityOverrideForTesting {
            return override()
        }
        return QLPreviewPanel.sharedPreviewPanelExists() && (QLPreviewPanel.shared()?.isVisible == true)
    }

    private func presentOrReloadQuickLookPanel(
        openIfNotPresented: Bool,
        hasPresentedPanel: inout Bool
    ) {
        let resolvedCount = resolvedQuickLookURLs().count
        guard resolvedCount > 0 else { return }

        if let onPanelEvent = onQuickLookPanelEventForTesting {
            if openIfNotPresented && !hasPresentedPanel {
                hasPresentedPanel = true
                onPanelEvent(.open(itemCount: resolvedCount))
            } else if isQuickLookPanelVisible() {
                onPanelEvent(.reload(itemCount: resolvedCount))
            }
            return
        }

        guard let panel = QLPreviewPanel.shared() else { return }
        if openIfNotPresented && !hasPresentedPanel {
            if !panel.isVisible {
                panel.makeKeyAndOrderFront(nil)
            }
            panel.reloadData()
            hasPresentedPanel = true
        } else if panel.isVisible {
            panel.reloadData()
        }
    }

    private func cancelRemoteQuickLookDownload() {
        remoteQuickLookGeneration &+= 1
        remoteQuickLookTask?.cancel()
        remoteQuickLookTask = nil
        isPeekRemoteDownloadActive = false
        let activeTasks = Array(remoteQuickLookTaskItems.values)
        remoteQuickLookTaskItems.removeAll()
        for activeTask in activeTasks {
            TaskQueue.shared.cancel(activeTask)
        }
    }

    private func cachedLocalURLForPeek(entry: FileEntry) -> URL? {
        if entry.cloudSyncState == .cloudOnly {
            return nil
        }
        if entry.isRemote {
            if let parsed = CloudLocationURL.parse(entry.url),
                let acc = state.cloudAccount(id: parsed.accountID),
                state.cloudDriveService.isMaterialized(account: acc, entry: entry)
            {
                return state.cloudDriveService.cachedFileURL(account: acc, entry: entry)
            }
            if !entry.isDirectory,
                !ArchiveLocationURL.isArchiveURL(entry.url),
                let cfg = resolveRemoteServerConfig(for: entry, pane: state.activePane)
            {
                let key = Self.makeRemotePreviewCacheKey(for: entry, serverID: cfg.id)
                return RemotePreviewCache.shared.cachedFileURL(key: key)
            }
            return nil
        }
        return entry.url.isFileURL ? entry.url : nil
    }

    private func maybeMaterializeRemoteEntryForPeek(_ entry: FileEntry) {
        guard !entry.isDirectory, entry.isRemote, !ArchiveLocationURL.isArchiveURL(entry.url) else { return }
        guard cachedLocalURLForPeek(entry: entry) == nil else { return }
        guard let pane = state.activePane else { return }

        let maxAutoBytes = RemotePreviewCache.defaultMaxAutoDownloadBytes
        let limitMB = maxAutoBytes / (1024 * 1024)
        let target: RemoteQuickLookTarget?
        if let parsedCloud = CloudLocationURL.parse(entry.url),
            let account = state.cloudAccount(id: parsedCloud.accountID)
        {
            if !entry.isGoogleWorkspaceDoc, let size = entry.fileSize, size > maxAutoBytes {
                state.setStatus("文件「\(entry.name)」超过 \(limitMB) MB 快速查看自动下载限制，请手动下载后查看", severity: .info)
                inWindowPeekController.showRemoteDownloadState(for: entry, state: .oversized(limitMB: limitMB))
                return
            }
            target = .cloud(entry: entry, account: account)
        } else if let cfg = resolveRemoteServerConfig(for: entry, pane: pane),
            cfg.kind == .sftp || cfg.kind == .webdav || cfg.kind == .ftp
        {
            if let size = entry.fileSize, size > maxAutoBytes {
                state.setStatus("文件「\(entry.name)」超过 \(limitMB) MB 快速查看自动下载限制，请手动下载后查看", severity: .info)
                inWindowPeekController.showRemoteDownloadState(for: entry, state: .oversized(limitMB: limitMB))
                return
            }
            let key = Self.makeRemotePreviewCacheKey(for: entry, serverID: cfg.id)
            let remotePath = entry.url.path.isEmpty ? "/\(entry.name)" : entry.url.path
            target = .server(entry: entry, config: cfg, remotePath: remotePath, cacheKey: key)
        } else {
            target = nil
        }

        guard let target else { return }
        cancelRemoteQuickLookDownload()
        let generation = remoteQuickLookGeneration
        let paneID = pane.id
        isPeekRemoteDownloadActive = true
        state.setStatus("正在准备快速查看（下载 1 个远程文件）…", severity: .info)
        inWindowPeekController.showRemoteDownloadState(for: entry, state: .downloading)

        remoteQuickLookTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.downloadRemoteItemForQuickLook(target: target, paneID: paneID)
            guard !Task.isCancelled, self.remoteQuickLookGeneration == generation else {
                if let pendingFileURL = outcome.pendingFileURL {
                    RemotePreviewCache.shared.cleanupPartialFile(at: pendingFileURL)
                }
                return
            }
            self.remoteQuickLookTask = nil
            self.remoteQuickLookTaskItems.removeAll()
            self.isPeekRemoteDownloadActive = false

            switch outcome.result {
            case .success:
                if let cacheKey = outcome.pendingCacheKey, let fileURL = outcome.pendingFileURL {
                    RemotePreviewCache.shared.commitMaterializedFile(key: cacheKey, fileURL: fileURL, sessionID: paneID)
                }
                self.inWindowPeekController.refreshCurrentEntry(entry)
            case .failure(let err):
                self.state.setStatus("快速查看失败：\(err.message)", severity: .error)
                self.inWindowPeekController.showRemoteDownloadState(for: entry, state: .failed(message: err.message))
            }
        }
    }

    internal func registerTransientServerForTesting(_ config: ServerConnectionConfig) {
        transientRemoteServers[config.id] = config
    }

    internal func resolveTransientServerConfig(for entry: FileEntry) -> ServerConnectionConfig? {
        for tab in state.tabs {
            for pane in tab.panes {
                if let srvID = pane.activeServerID,
                    pane.entries.contains(where: { $0.id == entry.id }),
                    let cfg = resolveServerConfig(id: srvID)
                {
                    return cfg
                }
            }
        }
        if let pane = state.activePane,
            let srvID = pane.activeServerID,
            let cfg = resolveServerConfig(id: srvID)
        {
            return cfg
        }
        return nil
    }

    private func resolveRemoteServerConfig(for entry: FileEntry, pane: PaneState?) -> ServerConnectionConfig? {
        if let srvID = pane?.activeServerID, let cfg = resolveServerConfig(id: srvID) {
            return cfg
        }
        return FileDragDrop.resolveServerConfig(for: entry)
    }

    internal static func makeRemotePreviewCacheKey(for entry: FileEntry, serverID: UUID) -> RemotePreviewCache.CacheKey {
        let remotePath = entry.url.path.isEmpty ? "/\(entry.name)" : entry.url.path
        let mtimeMs = Int64((entry.modificationDate?.timeIntervalSince1970 ?? 0) * 1000)
        return RemotePreviewCache.CacheKey(
            sourceID: serverID.uuidString,
            remotePath: remotePath,
            modificationTimestampMs: mtimeMs,
            fileSize: entry.fileSize ?? -1
        )
    }

    private func hasRemoteQuickLookCandidate(in entries: [FileEntry]) -> Bool {
        entries.contains { entry in
            guard !entry.isDirectory else { return false }
            if let parsed = CloudLocationURL.parse(entry.url),
                let account = state.cloudAccount(id: parsed.accountID)
            {
                return !state.cloudDriveService.isMaterialized(account: account, entry: entry)
            }
            return entry.isRemote && !ArchiveLocationURL.isArchiveURL(entry.url)
        }
    }

    private func materializeRemoteSelectionForQuickLook(openPanelWhenReady: Bool) {
        guard let pane = state.activePane else { return }
        let paneID = pane.id
        let maxAutoBytes = RemotePreviewCache.defaultMaxAutoDownloadBytes
        var uncachedTargets: [RemoteQuickLookTarget] = []
        var oversizedNames: [String] = []

        for entry in activeSelection where !entry.isDirectory {
            if let parsedCloud = CloudLocationURL.parse(entry.url),
                let account = state.cloudAccount(id: parsedCloud.accountID)
            {
                if state.cloudDriveService.isMaterialized(account: account, entry: entry) {
                    continue
                }
                if !entry.isGoogleWorkspaceDoc, let size = entry.fileSize, size > maxAutoBytes {
                    oversizedNames.append(entry.name)
                    continue
                }
                uncachedTargets.append(.cloud(entry: entry, account: account))
            } else if entry.isRemote, let cfg = resolveRemoteServerConfig(for: entry, pane: pane),
                cfg.kind == .sftp || cfg.kind == .webdav || cfg.kind == .ftp
            {
                let key = Self.makeRemotePreviewCacheKey(for: entry, serverID: cfg.id)
                if RemotePreviewCache.shared.cachedFileURL(key: key) != nil {
                    continue
                }
                if let size = entry.fileSize, size > maxAutoBytes {
                    oversizedNames.append(entry.name)
                    continue
                }
                let remotePath = entry.url.path.isEmpty ? "/\(entry.name)" : entry.url.path
                uncachedTargets.append(.server(entry: entry, config: cfg, remotePath: remotePath, cacheKey: key))
            }
        }

        if uncachedTargets.isEmpty {
            if !oversizedNames.isEmpty && resolvedQuickLookURLs().isEmpty {
                let limitMB = maxAutoBytes / (1024 * 1024)
                state.setStatus("文件「\(oversizedNames[0])」超过 \(limitMB) MB 快速查看自动下载限制，请手动下载后查看", severity: .info)
                return
            }
            if let panel = QLPreviewPanel.shared(), !resolvedQuickLookURLs().isEmpty {
                if openPanelWhenReady && !panel.isVisible {
                    panel.makeKeyAndOrderFront(nil)
                }
                panel.reloadData()
            }
            return
        }

        cancelRemoteQuickLookDownload()
        let generation = remoteQuickLookGeneration
        state.setStatus("正在准备快速查看（下载 \(uncachedTargets.count) 个远程文件）…", severity: .info)

        remoteQuickLookTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var firstError: String?
            var hasPresentedPanel = false

            if !self.resolvedQuickLookURLs().isEmpty {
                self.presentOrReloadQuickLookPanel(
                    openIfNotPresented: openPanelWhenReady,
                    hasPresentedPanel: &hasPresentedPanel
                )
            }

            let maxConcurrency = max(1, TaskQueue.shared.maxConcurrent)
            var nextIndex = 0

            await withTaskGroup(of: RemoteQuickLookDownloadOutcome.self) { group in
                let initialCount = min(maxConcurrency, uncachedTargets.count)
                while nextIndex < initialCount {
                    guard !Task.isCancelled, self.remoteQuickLookGeneration == generation else {
                        group.cancelAll()
                        break
                    }
                    let target = uncachedTargets[nextIndex]
                    nextIndex += 1
                    group.addTask { [weak self] in
                        guard let self else {
                            return Self.quickLookDownloadCancelledOutcome
                        }
                        return await self.downloadRemoteItemForQuickLook(target: target, paneID: paneID)
                    }
                }

                for await outcome in group {
                    guard !Task.isCancelled, self.remoteQuickLookGeneration == generation else {
                        if let pendingFileURL = outcome.pendingFileURL {
                            RemotePreviewCache.shared.cleanupPartialFile(at: pendingFileURL)
                        }
                        group.cancelAll()
                        for await remaining in group {
                            if let remainingURL = remaining.pendingFileURL {
                                RemotePreviewCache.shared.cleanupPartialFile(at: remainingURL)
                            }
                        }
                        break
                    }
                    switch outcome.result {
                    case .success:
                        if let cacheKey = outcome.pendingCacheKey, let fileURL = outcome.pendingFileURL {
                            RemotePreviewCache.shared.commitMaterializedFile(key: cacheKey, fileURL: fileURL, sessionID: paneID)
                        }
                        if !self.resolvedQuickLookURLs().isEmpty {
                            self.presentOrReloadQuickLookPanel(
                                openIfNotPresented: openPanelWhenReady,
                                hasPresentedPanel: &hasPresentedPanel
                            )
                        }
                    case .failure(let err):
                        if firstError == nil {
                            firstError = err.message
                        }
                    }
                    if nextIndex < uncachedTargets.count,
                        !Task.isCancelled,
                        self.remoteQuickLookGeneration == generation
                    {
                        let target = uncachedTargets[nextIndex]
                        nextIndex += 1
                        group.addTask { [weak self] in
                            guard let self else {
                                return Self.quickLookDownloadCancelledOutcome
                            }
                            return await self.downloadRemoteItemForQuickLook(target: target, paneID: paneID)
                        }
                    }
                }
            }

            guard !Task.isCancelled, self.remoteQuickLookGeneration == generation else { return }
            self.remoteQuickLookTask = nil
            self.remoteQuickLookTaskItems.removeAll()

            let resolved = self.resolvedQuickLookURLs()
            if resolved.isEmpty {
                if let firstError {
                    self.state.setStatus("快速查看失败：\(firstError)", severity: .error)
                } else if let oversized = oversizedNames.first {
                    let limitMB = maxAutoBytes / (1024 * 1024)
                    self.state.setStatus("文件「\(oversized)」超过 \(limitMB) MB 快速查看自动下载限制，请手动下载后查看", severity: .info)
                }
                return
            }
            if let oversized = oversizedNames.first {
                let limitMB = maxAutoBytes / (1024 * 1024)
                self.state.setStatus("已跳过超过 \(limitMB) MB 的文件：\(oversized)", severity: .info)
            }
            if openPanelWhenReady && !hasPresentedPanel {
                self.presentOrReloadQuickLookPanel(
                    openIfNotPresented: true,
                    hasPresentedPanel: &hasPresentedPanel
                )
            }
        }
    }

    private func downloadRemoteItemForQuickLook(
        target: RemoteQuickLookTarget,
        paneID: UUID
    ) async -> RemoteQuickLookDownloadOutcome {
        guard !Task.isCancelled else {
            return Self.quickLookDownloadCancelledOutcome
        }
        switch target {
        case .server(let entry, let config, let remotePath, let cacheKey):
            let destURL = RemotePreviewCache.shared.allocateDestinationURL(
                for: cacheKey,
                filename: sanitizedLocalDownloadFilename(entry.name),
                sessionID: paneID
            )
            let password = KeychainHelper.loadPassword(account: config.id.uuidString)
            let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: config.host, snapshot: state.tailscaleStatus)
            let transferOverride = remoteQuickLookServerTransferOverrideForTesting
            var trackedTaskID: UUID?
            let res: OpResult = await withCheckedContinuation { continuation in
                let contBox = QuickLookTransferContinuationBox(continuation)
                let listenerHandle = QuickLookListenerHandle()
                let taskItem = TaskQueue.shared.enqueueRemoteTransfer(
                    kind: .download,
                    title: "快速查看 \(entry.name)",
                    destination: destURL
                ) { [weak self] item, onProgress in
                    let transferResult: OpResult
                    if let transferOverride {
                        transferResult = transferOverride(entry, config, remotePath, destURL, item)
                    } else {
                        switch config.kind {
                        case .webdav:
                            transferResult = NetworkService.downloadWebDAVStreaming(
                                config: config,
                                remotePath: remotePath,
                                password: password,
                                to: destURL,
                                tailscaleRoute: tailscaleRoute,
                                onProgress: onProgress,
                                onTaskCreated: { urlTask in
                                    item.bindURLSessionTask(urlTask)
                                }
                            )
                        case .sftp:
                            transferResult = NetworkService.downloadSFTP(
                                config: config,
                                remotePath: remotePath,
                                to: destURL,
                                password: password,
                                tailscaleRoute: tailscaleRoute,
                                onProgress: onProgress,
                                onProcessCreated: { proc in
                                    item.bindSubprocess(proc)
                                }
                            )
                        case .ftp:
                            let downloadRes = NetworkService.downloadFTP(
                                config: config,
                                remotePath: remotePath,
                                to: destURL,
                                password: password,
                                tailscaleRoute: tailscaleRoute,
                                isCancelled: { item.isCancelled },
                                isPaused: { item.isPaused },
                                waitIfPaused: { item.pauseGate.waitIfPaused() },
                                onProgress: onProgress,
                                onProcessCreated: { proc in
                                    item.bindSubprocess(proc, pauseMode: .cancelAndResume)
                                }
                            )
                            if case .success = downloadRes {
                                let sourceURL = NetworkService.buildFTPURL(config: config, remotePath: remotePath)
                                if case .failure(let quarantineError) = FileQuarantine.ensureQuarantined(at: destURL, sourceURL: sourceURL) {
                                    transferResult = .failure(quarantineError)
                                } else {
                                    transferResult = downloadRes
                                }
                            } else {
                                transferResult = downloadRes
                            }
                        default:
                            transferResult = .failure(FileOpError(message: "当前协议暂不支持快速查看"))
                        }
                    }
                    let wasCancelled = item.isCancelled
                    let itemID = item.id
                    Task { @MainActor in
                        listenerHandle.clear()
                        self?.remoteQuickLookTaskItems.removeValue(forKey: itemID)
                        if wasCancelled {
                            RemotePreviewCache.shared.cleanupPartialFile(at: destURL)
                            contBox.resume(returning: Self.quickLookDownloadCancelledResult)
                        } else {
                            contBox.resume(returning: transferResult)
                        }
                    }
                    return transferResult
                }
                trackedTaskID = taskItem.id
                self.remoteQuickLookTaskItems[taskItem.id] = taskItem
                listenerHandle.id = TaskQueue.shared.addChangeListener { [weak self, weak taskItem] in
                    guard let taskItem else {
                        listenerHandle.clear()
                        return
                    }
                    if case .cancelled = taskItem.state {
                        listenerHandle.clear()
                        self?.remoteQuickLookTaskItems.removeValue(forKey: taskItem.id)
                        RemotePreviewCache.shared.cleanupPartialFile(at: destURL)
                        contBox.resume(returning: Self.quickLookDownloadCancelledResult)
                    }
                }
            }
            if let trackedTaskID {
                remoteQuickLookTaskItems.removeValue(forKey: trackedTaskID)
            }
            if case .success = res, FileManager.default.fileExists(atPath: destURL.path) {
                return RemoteQuickLookDownloadOutcome(
                    result: .success(()),
                    pendingCacheKey: cacheKey,
                    pendingFileURL: destURL
                )
            }
            RemotePreviewCache.shared.cleanupPartialFile(at: destURL)
            return RemoteQuickLookDownloadOutcome(result: res)

        case .cloud(let entry, let account):
            let service = state.cloudDriveService
            let cachedURL = service.cachedFileURL(account: account, entry: entry)
            var trackedTaskID: UUID?
            let res: OpResult = await withCheckedContinuation { continuation in
                let contBox = QuickLookTransferContinuationBox(continuation)
                let listenerHandle = QuickLookListenerHandle()
                let taskItem = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                    kind: .download,
                    title: "快速查看 \(entry.name)",
                    destination: cachedURL
                ) { [weak self] item, onProgress in
                    let onTask: @Sendable (URLSessionTask) -> Void = { urlTask in
                        item.bindURLSessionTask(urlTask)
                    }
                    let matRes = await service.materializeToCache(
                        account: account,
                        entry: entry,
                        onProgress: onProgress,
                        onTaskCreated: onTask
                    )
                    let opRes = matRes.map { _ in () }
                    let wasCancelled = item.isCancelled
                    let itemID = item.id
                    await MainActor.run {
                        listenerHandle.clear()
                        self?.remoteQuickLookTaskItems.removeValue(forKey: itemID)
                        if wasCancelled {
                            try? FileManager.default.removeItem(at: cachedURL)
                            contBox.resume(returning: Self.quickLookDownloadCancelledResult)
                        } else {
                            contBox.resume(returning: opRes)
                        }
                    }
                    return opRes
                }
                trackedTaskID = taskItem.id
                self.remoteQuickLookTaskItems[taskItem.id] = taskItem
                listenerHandle.id = TaskQueue.shared.addChangeListener { [weak self, weak taskItem] in
                    guard let taskItem else {
                        listenerHandle.clear()
                        return
                    }
                    if case .cancelled = taskItem.state {
                        listenerHandle.clear()
                        self?.remoteQuickLookTaskItems.removeValue(forKey: taskItem.id)
                        try? FileManager.default.removeItem(at: cachedURL)
                        contBox.resume(returning: Self.quickLookDownloadCancelledResult)
                    }
                }
            }
            if let trackedTaskID {
                remoteQuickLookTaskItems.removeValue(forKey: trackedTaskID)
            }
            if case .failure = res {
                try? FileManager.default.removeItem(at: cachedURL)
            }
            return RemoteQuickLookDownloadOutcome(result: res)
        }
    }

    private func schedulePruneClosedRemoteSessions() {
        pruneRemoteSessionsWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pruneRemoteSessionsWork = nil
                GotooWindowManager.shared.pruneClosedRemoteSessions()
            }
        }
        pruneRemoteSessionsWork = work
        DispatchQueue.main.async(execute: work)
    }

    internal func handleIncomingExternalPlan(_ plan: AIActionPlan) {
        NotificationService.shared.notifyAIAutomationEvent(
            title: "收到外部 AI 待审批计划",
            body: "\(plan.summary)（共 \(plan.operations.count) 项变更）",
            subtitle: "AI 外部代理 · 待审批",
            requiresUserAction: true,
            activationAction: .openGhostDiff
        )
        presentGhostDiff(for: plan)
    }

    internal func handleRemoteEditSaved(_ session: RemoteEditSession) {
        let localPath = session.localURL.standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: localPath) else { return }
        onRemoteEditSavedObservedForTesting?(session)
        if activeSaveBackUploadPaths.contains(localPath) {
            pendingSaveBackSessionsByPath[localPath] = session
            return
        }
        activeSaveBackUploadPaths.insert(localPath)
        state.setStatus("检测到本地保存，正在自动回传：\(session.displayName)…", severity: .info, category: .remoteServer)

        let finishSaveBack: @MainActor @Sendable (OpResult, Bool) -> Void = { [weak self] result, isCancelled in
            guard let self else { return }
            self.activeSaveBackUploadPaths.remove(localPath)
            if !isCancelled {
                switch result {
                case .success:
                    self.state.setStatus("已自动回传远程文件：\(session.displayName)", severity: .success, category: .remoteServer)
                    if self.state.tabs.flatMap(\.panes).contains(where: { $0.id == session.paneID }) {
                        self.reloadPane(session.paneID)
                    }
                case .failure(let err):
                    self.state.setStatus("自动回传失败（\(session.displayName)）：\(err.message)", severity: .error, category: .remoteServer)
                }
            }
            if let queued = self.pendingSaveBackSessionsByPath.removeValue(forKey: localPath) {
                self.handleRemoteEditSaved(queued)
            }
        }

        switch session.target {
        case .sftp(let config, let remotePath, let password, let tailscaleRoute):
            let destURL = NetworkService.buildSFTPURL(config: config, remotePath: remotePath) ?? session.localURL
            _ = TaskQueue.shared.enqueueRemoteTransfer(
                kind: .upload,
                title: "自动回传 \(session.displayName)",
                destination: destURL,
                isSilentAutoSaveBack: true
            ) { item, onProgress in
                let res = NetworkService.uploadSFTP(
                    localURL: session.localURL,
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    onProgress: onProgress,
                    onProcessCreated: { proc in
                        item.bindSubprocess(proc)
                    }
                )
                let cancelled = item.isCancelled
                Task { @MainActor in
                    finishSaveBack(res, cancelled)
                }
                return res
            }

        case .webdav(let config, let remotePath, let password, let tailscaleRoute):
            let destURL = NetworkService.buildWebDAVURL(config: config, remotePath: remotePath) ?? session.localURL
            _ = TaskQueue.shared.enqueueRemoteTransfer(
                kind: .upload,
                title: "自动回传 \(session.displayName)",
                destination: destURL,
                isSilentAutoSaveBack: true
            ) { item, onProgress in
                let res = NetworkService.uploadWebDAVStreaming(
                    localURL: session.localURL,
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    onProgress: onProgress,
                    onTaskCreated: { urlTask in
                        item.bindURLSessionTask(urlTask)
                    }
                )
                let cancelled = item.isCancelled
                Task { @MainActor in
                    finishSaveBack(res, cancelled)
                }
                return res
            }

        case .ftp(let config, let remotePath, let password, let tailscaleRoute):
            let destURL = NetworkService.buildFTPURL(config: config, remotePath: remotePath) ?? session.localURL
            let saveBackTitle = String(
                format: GotooL10n.text("remoteEdit.autoSaveBackTitle", defaultValue: "Auto-upload %@"),
                session.displayName
            )
            _ = TaskQueue.shared.enqueueRemoteTransfer(
                kind: .upload,
                title: saveBackTitle,
                destination: destURL,
                isSilentAutoSaveBack: true
            ) { item, onProgress in
                let res = NetworkService.uploadFTP(
                    localURL: session.localURL,
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    isCancelled: { item.isCancelled },
                    isPaused: { item.isPaused },
                    waitIfPaused: { item.pauseGate.waitIfPaused() },
                    onProgress: onProgress,
                    onProcessCreated: { proc in
                        item.bindSubprocess(proc, pauseMode: .cancelAndResume)
                    }
                )
                let cancelled = item.isCancelled
                Task { @MainActor in
                    finishSaveBack(res, cancelled)
                }
                return res
            }

        case .cloud(let account, let parentFolderID, let filename, let mimeType):
            let service = state.cloudDriveService
            let destURL = CloudLocationURL.make(provider: account.provider, accountID: account.id, remoteID: parentFolderID)
            _ = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                kind: .upload,
                title: "自动回传 \(session.displayName)",
                destination: destURL,
                isSilentAutoSaveBack: true
            ) { item, onProgress in
                let onTask: @Sendable (URLSessionTask) -> Void = { urlTask in
                    item.bindURLSessionTask(urlTask)
                }
                let res = await service.uploadFile(
                    account: account,
                    localURL: session.localURL,
                    parentFolderID: parentFolderID,
                    filename: filename,
                    mimeType: mimeType,
                    onProgress: onProgress,
                    onTaskCreated: onTask
                )
                let opRes = res.map { _ in () }
                let cancelled = item.isCancelled
                await MainActor.run {
                    finishSaveBack(opRes, cancelled)
                }
                return opRes
            }
        }
    }

    private func extractActiveArchiveSelection(
        entries: [FileEntry],
        destinationMode: ArchiveExtractDestinationMode,
        paneID: UUID
    ) {
        guard let pane = state.activeTab?.panes.first(where: { $0.id == paneID }),
            let archiveURL = pane.activeArchiveURL
        else { return }

        let destination: URL
        switch destinationMode {
        case .alongsideArchive:
            destination = archiveURL.deletingLastPathComponent()
        case .otherPane:
            guard let tab = state.activeTab, tab.isMultiPane else {
                state.setStatus("当前为单窗格布局，无目标窗格", severity: .info)
                return
            }
            let panes = tab.visiblePanes
            guard let srcIdx = panes.firstIndex(where: { $0.id == paneID }) else { return }
            let dst = panes[(srcIdx + 1) % panes.count]
            guard !dst.isBrowsingArchive, dst.activeServerID == nil, dst.activeCloudAccountID == nil, dst.currentURL.isFileURL else {
                state.setStatus("另一窗格不是本地可写目录，无法解压", severity: .error)
                return
            }
            destination = dst.currentURL
        case .chooseFolder:
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.message = "选择解压目标文件夹"
            panel.prompt = "解压到此处"
            let allEntries = pane.archiveAllEntries
            let hostWindow = window
            Task { @MainActor [weak self] in
                guard let picked = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
                guard let self else { return }
                self.extractArchiveEntries(entries, from: archiveURL, allEntries: allEntries, to: picked)
            }
            return
        }

        extractArchiveEntries(entries, from: archiveURL, allEntries: pane.archiveAllEntries, to: destination)
    }

    private func extractArchiveEntries(
        _ entries: [FileEntry],
        from archiveURL: URL,
        allEntries: [ArchiveEntry],
        to destination: URL
    ) {
        let internalPaths: [String]
        if entries.isEmpty {
            internalPaths = []
        } else {
            let selectedPaths = entries.compactMap { ArchiveLocationURL.parse($0.url)?.internalPath }.filter { !$0.isEmpty }
            if allEntries.isEmpty {
                internalPaths = selectedPaths
            } else {
                var expanded: [String] = []
                for path in selectedPaths {
                    let prefix = path.hasSuffix("/") ? path : path + "/"
                    let children = allEntries.filter { !$0.isDirectory && ($0.path == path || $0.path.hasPrefix(prefix)) }
                    if children.isEmpty {
                        expanded.append(path)
                    } else {
                        expanded.append(contentsOf: children.map(\.path))
                    }
                }
                internalPaths = Array(Set(expanded)).sorted()
            }
        }

        let label = internalPaths.isEmpty ? "全部内容" : "\(entries.count) 个项目"
        let sessionID = state.activePane?.id
        state.setStatus("正在从 \(archiveURL.lastPathComponent) 解压 \(label) → \(destination.lastPathComponent)…", severity: .info)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.runArchiveOperationWithPassword(archiveURL: archiveURL, sessionID: sessionID) { password in
                await ArchiveBrowseService.extractSelectedAsync(
                    internalPaths,
                    from: archiveURL,
                    to: destination,
                    password: password
                )
            }
            switch result {
            case .success(let count):
                self.state.setStatus("已解压 \(count) 项到 \(destination.lastPathComponent)", severity: .success)
                self.reloadVisiblePanesMatching(url: destination)
            case .failure(let err):
                self.state.setStatus("解压失败：\(err.message)", severity: .error)
            }
        }
    }

    private func extractArchiveVirtualURLs(_ virtualURLs: [URL], to destination: URL) {
        var grouped: [URL: [String]] = [:]
        for url in virtualURLs {
            if let parsed = ArchiveLocationURL.parse(url), !parsed.internalPath.isEmpty {
                grouped[parsed.archiveURL.standardizedFileURL, default: []].append(parsed.internalPath)
            }
        }
        guard !grouped.isEmpty else { return }
        let sessionID = state.activePane?.id
        state.setStatus("正在从压缩包提取 \(virtualURLs.count) 项 → \(destination.lastPathComponent)…", severity: .info)
        Task { @MainActor [weak self] in
            guard let self else { return }
            var totalExtracted = 0
            var firstError: String?
            for (archiveURL, paths) in grouped {
                let res = await self.runArchiveOperationWithPassword(archiveURL: archiveURL, sessionID: sessionID) { password in
                    await ArchiveBrowseService.extractSelectedAsync(
                        paths,
                        from: archiveURL,
                        to: destination,
                        password: password
                    )
                }
                switch res {
                case .success(let count):
                    totalExtracted += count
                case .failure(let err):
                    if firstError == nil { firstError = err.message }
                }
            }
            if let firstError, totalExtracted == 0 {
                self.state.setStatus("粘贴提取失败：\(firstError)", severity: .error)
            } else {
                self.state.setStatus("已从压缩包提取 \(totalExtracted) 项到 \(destination.lastPathComponent)", severity: .success)
                self.reloadVisiblePanesMatching(url: destination)
            }
        }
    }

    // MARK: - 侧栏点击 & 远程服务器

    private func handleSidebarNode(_ node: SidebarNode) {
        switch node.kind {
        case .workspace:
            if let wid = node.workspaceID {
                activateWorkspace(id: wid)
            }
        case .projectHub:
            if let hubID = node.projectHubID {
                navigate(to: ProjectHubLocationURL.make(hubID: hubID))
            }
        case .synclet:
            if let presetID = node.syncPresetID {
                runSynclet(id: presetID, trigger: .manual)
            }
        case .bookmark:
            if let bm = node.bookmark, bm.isWebLink, let webURL = bm.resolvedWebURL {
                NSWorkspace.shared.open(webURL)
            } else if let path = node.path {
                navigate(to: URL(fileURLWithPath: path))
            }
        case .smartFolder:
            if let sf = node.smartFolder, let pid = state.activePane?.id {
                openSmartFolder(sf, in: pid)
            }
        case .tag:
            guard let pid = state.activePane?.id else { return }
            performTagSearch(tag: node.title, in: pid)
        case .server:
            if let sid = node.serverID {
                if let cfg = resolveServerConfig(id: sid), cfg.kind == .ssh {
                    openEmbeddedSSHSession(target: .savedServer(cfg))
                } else {
                    connectSavedServer(id: sid)
                }
            }
        case .sshConfigHost:
            if let alias = node.sshConfigAlias,
                let entry = state.sshConfigHosts.first(where: { $0.alias == alias })
            {
                openEmbeddedSSHSession(target: .sshConfigHost(entry))
            }
        case .tailscaleNode:
            if let tid = node.tailscaleNodeID,
                let tsNode = state.tailscaleStatus.peers.first(where: { $0.id == tid })
            {
                let localIdentity = LocalHostIdentity.current(tailscale: state.tailscaleStatus)
                if node.isLocalMachine || localIdentity.classify(tailscaleNode: tsNode).isLocal {
                    openEmbeddedSSHSession(
                        target: .tailscaleNode(tsNode, username: nil, useTailscaleSSH: tsNode.supportsTailscaleSSH)
                    )
                } else if tsNode.isOnline {
                    openEmbeddedSSHSession(
                        target: .tailscaleNode(tsNode, username: nil, useTailscaleSSH: tsNode.supportsTailscaleSSH)
                    )
                } else {
                    state.setStatus("Tailscale 设备「\(tsNode.hostName)」当前离线", severity: .info)
                }
            }
        case .tailscaleStatus:
            showPreferences(page: .remoteHosts)
        case .cloudAccount:
            if let accID = node.cloudAccountID {
                selectCloudAccount(id: accID)
            }
        case .aiInbox:
            showAutoInbox()
        case .aiDedupe:
            showDedupeStudio()
        case .aiTimeline:
            showTransactionTimeline()
        case .smartClean:
            showSmartClean()
        default:
            if let path = node.path {
                if path.hasPrefix("\(HomeLocationURL.scheme)://") {
                    navigate(to: HomeLocationURL.startURL)
                } else {
                    navigate(to: URL(fileURLWithPath: path))
                }
            }
        }
    }

    func resolveServerConfig(id: UUID) -> ServerConnectionConfig? {
        state.settings.savedServers.first(where: { $0.id == id }) ?? transientRemoteServers[id]
    }

    private func connectSavedServer(id: UUID) {
        guard let cfg = resolveServerConfig(id: id),
            let pid = state.activePane?.id
        else { return }
        if cfg.kind == .ssh {
            openEmbeddedSSHSession(target: .savedServer(cfg))
            return
        }
        loadRemoteDirectory(config: cfg, path: cfg.basePath, into: pid)
    }

    private enum SyncBrowseProbeTarget: Sendable {
        case local(paneID: UUID, targetURL: URL)
        case remote(
            paneID: UUID,
            config: ServerConnectionConfig,
            password: String?,
            tailscaleRoute: TailscaleDialRoute?,
            targetPath: String
        )
        case cloud(
            paneID: UUID,
            account: CloudDriveAccount,
            startFolderID: String,
            baseBreadcrumbs: [CloudBreadcrumb],
            downSegments: [String],
            cloudService: CloudDriveService
        )
    }

    private enum SyncBrowseResolvedTarget: Sendable {
        case local(paneID: UUID, url: URL)
        case remote(paneID: UUID, config: ServerConnectionConfig, path: String)
        case cloud(paneID: UUID, accountID: UUID, folderID: String, breadcrumbs: [CloudBreadcrumb])
    }

    private func cancelAllSyncBrowseTasks() {
        for task in syncBrowseTaskByPane.values {
            task.cancel()
        }
        syncBrowseTaskByPane.removeAll()
    }

    private func propagateSyncBrowsing(from sourcePaneID: UUID, currentLocation: SyncBrowseAnchor) {
        guard let tab = state.activeTab, tab.syncBrowsing, tab.isMultiPane else { return }
        let sourceAnchor: SyncBrowseAnchor
        if let existing = tab.syncBrowseAnchors[sourcePaneID] {
            sourceAnchor = existing
        } else {
            state.recordSyncBrowseAnchor(currentLocation, forPane: sourcePaneID)
            sourceAnchor = currentLocation
        }

        guard let delta = sourceAnchor.relativeDelta(to: currentLocation) else {
            state.recordSyncBrowseAnchor(currentLocation, forPane: sourcePaneID)
            return
        }

        var targets: [SyncBrowseProbeTarget] = []
        for other in tab.visiblePanes where other.id != sourcePaneID {
            let otherAnchor: SyncBrowseAnchor
            if let recorded = tab.syncBrowseAnchors[other.id] {
                otherAnchor = recorded
            } else if let inferred = SyncBrowseAnchor.from(pane: other) {
                state.recordSyncBrowseAnchor(inferred, forPane: other.id)
                otherAnchor = inferred
            } else {
                continue
            }

            switch otherAnchor {
            case .local:
                guard let targetURL = otherAnchor.applyingLocal(delta) else { continue }
                if other.activeServerID == nil,
                    other.activeCloudAccountID == nil,
                    other.currentURL.isFileURL,
                    other.currentURL.standardizedFileURL == targetURL
                {
                    continue
                }
                targets.append(.local(paneID: other.id, targetURL: targetURL))

            case .remote:
                guard let resolved = otherAnchor.applyingRemote(delta),
                    let cfg = resolveServerConfig(id: resolved.serverID),
                    cfg.kind == .sftp || cfg.kind == .webdav || cfg.kind == .ftp
                else { continue }
                if other.activeServerID == cfg.id,
                    SyncBrowseAnchor.normalizeRemotePath(other.remotePath ?? "/") == resolved.path
                {
                    continue
                }
                let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
                let route = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)
                targets.append(
                    .remote(
                        paneID: other.id,
                        config: cfg,
                        password: pwd,
                        tailscaleRoute: route,
                        targetPath: resolved.path
                    ))

            case .cloud:
                guard let resolved = otherAnchor.applyingCloud(delta),
                    let account = state.cloudAccount(id: resolved.accountID),
                    account.isEnabled
                else { continue }
                if resolved.downSegments.isEmpty,
                    other.activeCloudAccountID == account.id,
                    other.cloudFolderID == resolved.startFolderID
                {
                    continue
                }
                targets.append(
                    .cloud(
                        paneID: other.id,
                        account: account,
                        startFolderID: resolved.startFolderID,
                        baseBreadcrumbs: resolved.baseBreadcrumbs,
                        downSegments: resolved.downSegments,
                        cloudService: state.cloudDriveService
                    ))
            }
        }

        guard !targets.isEmpty else { return }

        let probeTargets = targets
        syncBrowseTaskByPane[sourcePaneID]?.cancel()
        let syncToken = remoteLoadTokenByPane[sourcePaneID]
        syncBrowseTaskByPane[sourcePaneID] = Task { @MainActor [weak self] in
            let probeTask = Task.detached(priority: .userInitiated) { [probeTargets] () async -> [SyncBrowseResolvedTarget] in
                var matches: [SyncBrowseResolvedTarget] = []
                for target in probeTargets {
                    if Task.isCancelled { return [] }
                    switch target {
                    case .local(let otherID, let targetURL):
                        let fm = FileManager()
                        var isDir: ObjCBool = false
                        if fm.fileExists(atPath: targetURL.path, isDirectory: &isDir), isDir.boolValue {
                            matches.append(.local(paneID: otherID, url: targetURL))
                        }

                    case .remote(let otherID, let cfg, let pwd, let route, let targetPath):
                        let exists: Bool
                        switch cfg.kind {
                        case .webdav:
                            let res = await NetworkService.listWebDAV(
                                config: cfg,
                                remotePath: targetPath,
                                password: pwd,
                                tailscaleRoute: route
                            )
                            if case .success = res {
                                exists = true
                            } else {
                                exists = false
                            }
                        case .sftp:
                            let res = NetworkService.listSFTP(
                                config: cfg,
                                remotePath: targetPath,
                                password: pwd,
                                tailscaleRoute: route
                            )
                            if case .success = res {
                                exists = true
                            } else {
                                exists = false
                            }
                        case .ftp:
                            let res = NetworkService.listFTP(
                                config: cfg,
                                remotePath: targetPath,
                                password: pwd,
                                tailscaleRoute: route
                            )
                            if case .success = res {
                                exists = true
                            } else {
                                exists = false
                            }
                        default:
                            exists = false
                        }
                        if Task.isCancelled { return [] }
                        if exists {
                            matches.append(.remote(paneID: otherID, config: cfg, path: targetPath))
                        }

                    case .cloud(let otherID, let account, let startFolderID, let baseBreadcrumbs, let downSegments, let cloudService):
                        if downSegments.isEmpty {
                            matches.append(
                                .cloud(
                                    paneID: otherID,
                                    accountID: account.id,
                                    folderID: startFolderID,
                                    breadcrumbs: baseBreadcrumbs
                                ))
                        } else {
                            var currentFolderID = startFolderID
                            var resolvedBreadcrumbs = baseBreadcrumbs
                            var matchedAll = true
                            for seg in downSegments {
                                if Task.isCancelled { return [] }
                                let listRes = await cloudService.listDirectory(account: account, folderID: currentFolderID)
                                guard case .success(let entries) = listRes,
                                    let child = entries.first(where: { $0.isDirectory && $0.name == seg }),
                                    let childID = child.remoteID ?? CloudLocationURL.parse(child.url)?.remoteID,
                                    !childID.isEmpty
                                else {
                                    matchedAll = false
                                    break
                                }
                                currentFolderID = childID
                                resolvedBreadcrumbs.append(CloudBreadcrumb(id: childID, name: child.name))
                            }
                            if Task.isCancelled { return [] }
                            if matchedAll {
                                matches.append(
                                    .cloud(
                                        paneID: otherID,
                                        accountID: account.id,
                                        folderID: currentFolderID,
                                        breadcrumbs: resolvedBreadcrumbs
                                    ))
                            }
                        }
                    }
                }
                return matches
            }

            let resolved = await withTaskCancellationHandler {
                await probeTask.value
            } onCancel: {
                probeTask.cancel()
            }

            guard let self else { return }
            defer {
                if self.remoteLoadTokenByPane[sourcePaneID] == syncToken {
                    self.syncBrowseTaskByPane.removeValue(forKey: sourcePaneID)
                }
            }
            guard !Task.isCancelled,
                self.remoteLoadTokenByPane[sourcePaneID] == syncToken,
                self.state.activeTab?.syncBrowsing == true
            else { return }

            for match in resolved {
                switch match {
                case .local(let otherID, let targetURL):
                    self.navigatePane(otherID, to: targetURL, recordHistory: true, propagateSync: false, fromSync: true)
                case .remote(let otherID, let cfg, let targetPath):
                    self.loadRemoteDirectory(
                        config: cfg,
                        path: targetPath,
                        into: otherID,
                        recordHistory: true,
                        propagateSync: false,
                        fromSync: true
                    )
                case .cloud(let otherID, let accountID, let folderID, let breadcrumbs):
                    self.loadCloudDirectory(
                        paneID: otherID,
                        accountID: accountID,
                        folderID: folderID,
                        folderName: breadcrumbs.last?.name,
                        breadcrumbsOverride: breadcrumbs,
                        recordHistory: true,
                        propagateSync: false,
                        fromSync: true
                    )
                }
            }
        }
    }

    private func loadRemoteDirectory(
        config: ServerConnectionConfig,
        path: String,
        into paneID: UUID,
        recordHistory: Bool = true,
        forceRemote: Bool = false,
        propagateSync: Bool = true,
        fromSync: Bool = false
    ) {
        syncBrowseTaskByPane[paneID]?.cancel()
        syncBrowseTaskByPane.removeValue(forKey: paneID)

        let localIdentity = LocalHostIdentity.current(tailscale: state.tailscaleStatus)
        if !forceRemote,
            (config.kind == .sftp || config.kind == .smb),
            case .local(let reason) = localIdentity.classify(serverConfig: config)
        {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            let localURL: URL
            if trimmed.isEmpty || trimmed == "~" || trimmed == "~/" {
                localURL = FileManager.default.homeDirectoryForCurrentUser
            } else {
                let expanded = (trimmed as NSString).expandingTildeInPath
                localURL = URL(fileURLWithPath: expanded)
            }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: localURL.path, isDirectory: &isDir), isDir.boolValue {
                navigatePane(paneID, to: localURL, recordHistory: recordHistory, propagateSync: propagateSync, fromSync: fromSync)
                state.setStatus("「\(config.name)」为本机地址（\(reason.displayDescription)），已直接打开本地目录", severity: .info)
                return
            }
        }

        let reqToken = beginPaneLoad(for: paneID)
        transientRemoteServers[config.id] = config
        let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: config.host, snapshot: state.tailscaleStatus)

        switch config.kind {
        case .ssh:
            openEmbeddedSSHSession(target: .savedServer(config), initialRemotePath: path == "/" ? nil : path)
            return

        case .smb:
            let res = NetworkService.openNativeMount(config: config)
            if case .failure(let err) = res {
                state.setRemoteServerHealth(.failed(err.message), for: config.id)
                state.setStatus(err.message, severity: .error, category: .remoteServer)
                NotificationService.shared.notifyRemoteEvent(
                    eventTitle: "SMB 挂载失败",
                    body: "\(config.name)：\(err.message)",
                    subtitle: "远程服务器",
                    isError: true
                )
            } else {
                state.setRemoteServerHealth(.connected, for: config.id)
                state.setStatus("已通过系统挂载：\(config.name)", severity: .info, category: .remoteServer)
            }

        case .ftp, .webdav, .sftp:
            let pwd = KeychainHelper.loadPassword(account: config.id.uuidString)
            let requestedPath = path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "/" : path
            let targetURL = RemoteLocationURL.make(serverID: config.id, remotePath: requestedPath)
            guard let descriptor = RemoteDirectoryLoadDescriptor.make(for: config, requestedPath: requestedPath) else {
                return
            }
            prepareRemoteDirectoryLoad(
                descriptor: descriptor,
                config: config,
                requestedPath: requestedPath,
                targetURL: targetURL,
                into: paneID,
                recordHistory: recordHistory,
                propagateSync: propagateSync
            )
            switch config.kind {
            case .ftp:
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let res = NetworkService.listFTP(
                        config: config,
                        remotePath: requestedPath,
                        password: pwd,
                        tailscaleRoute: tailscaleRoute
                    )
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        switch res {
                        case .success(let items):
                            self.completeRemoteDirectoryLoadSuccess(
                                descriptor: descriptor,
                                config: config,
                                paneID: paneID,
                                reqToken: reqToken,
                                resolvedPath: requestedPath,
                                resolvedURL: targetURL,
                                items: items,
                                propagateSync: propagateSync
                            )
                        case .failure(let err):
                            self.completeRemoteDirectoryLoadFailure(
                                descriptor: descriptor,
                                config: config,
                                paneID: paneID,
                                reqToken: reqToken,
                                error: err
                            )
                        }
                    }
                }

            case .webdav:
                Task { [weak self] in
                    let res = await NetworkService.listWebDAV(
                        config: config,
                        remotePath: requestedPath,
                        password: pwd,
                        tailscaleRoute: tailscaleRoute
                    )
                    guard let self else { return }
                    switch res {
                    case .success(let items):
                        self.completeRemoteDirectoryLoadSuccess(
                            descriptor: descriptor,
                            config: config,
                            paneID: paneID,
                            reqToken: reqToken,
                            resolvedPath: requestedPath,
                            resolvedURL: targetURL,
                            items: items,
                            propagateSync: propagateSync
                        )
                    case .failure(let err):
                        self.completeRemoteDirectoryLoadFailure(
                            descriptor: descriptor,
                            config: config,
                            paneID: paneID,
                            reqToken: reqToken,
                            error: err
                        )
                    }
                }

            case .sftp:
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let res = NetworkService.listSFTPWithResolvedPath(
                        config: config,
                        remotePath: path,
                        password: pwd,
                        tailscaleRoute: tailscaleRoute
                    )
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        switch res {
                        case .success(let payload):
                            let resolvedPath = payload.resolvedPath
                            let resolvedURL = RemoteLocationURL.make(serverID: config.id, remotePath: resolvedPath)
                            self.completeRemoteDirectoryLoadSuccess(
                                descriptor: descriptor,
                                config: config,
                                paneID: paneID,
                                reqToken: reqToken,
                                resolvedPath: resolvedPath,
                                resolvedURL: resolvedURL,
                                items: payload.entries,
                                propagateSync: propagateSync
                            )
                        case .failure(let err):
                            self.completeRemoteDirectoryLoadFailure(
                                descriptor: descriptor,
                                config: config,
                                paneID: paneID,
                                reqToken: reqToken,
                                error: err
                            )
                        }
                    }
                }

            case .ssh, .smb:
                break
            }
        }
    }

    private func prepareRemoteDirectoryLoad(
        descriptor: RemoteDirectoryLoadDescriptor,
        config: ServerConnectionConfig,
        requestedPath: String,
        targetURL: URL,
        into paneID: UUID,
        recordHistory: Bool,
        propagateSync: Bool
    ) {
        var hadSearchState = false
        state.updatePane(id: paneID) { p in
            hadSearchState = Self.hasActiveSearchUIState(p)
            let isChangingFolder =
                (descriptor.checksCurrentURLForFolderChange && p.currentURL.absoluteString != targetURL.absoluteString)
                || p.activeServerID != config.id
                || p.remotePath != requestedPath
                || p.isSearching
            if recordHistory && p.currentURL.absoluteString != targetURL.absoluteString {
                p.backStack.append(p.currentURL)
                p.forwardStack.removeAll()
            }
            p.currentURL = targetURL
            p.resetSearchState()
            if descriptor.setsRemoteSearchScope {
                p.searchScope = .remote
            }
            p.selection = []
            p.resolvedSelectedEntries = []
            p.activeServerID = config.id
            p.remotePath = requestedPath
            p.activeCloudAccountID = nil
            p.cloudFolderID = nil
            p.cloudBreadcrumbs = []
            if isChangingFolder {
                p.entries = []
            }
            p.loadState = .loading(source: descriptor.source, message: descriptor.loadingOverlayMessage)
        }
        clearToolbarSearchIfNeeded(for: paneID, hadSearchState: hadSearchState)
        if propagateSync && descriptor.propagatesSyncBeforeFetch {
            propagateSyncBrowsing(
                from: paneID,
                currentLocation: .remote(serverID: config.id, basePath: SyncBrowseAnchor.normalizeRemotePath(requestedPath))
            )
        }
        syncTabBar()
        syncWorkspace()
        syncToolbarAndStatus()
        state.setStatus(descriptor.loadingStatusMessage, severity: .info)
    }

    private func completeRemoteDirectoryLoadSuccess(
        descriptor: RemoteDirectoryLoadDescriptor,
        config: ServerConnectionConfig,
        paneID: UUID,
        reqToken: UUID,
        resolvedPath: String,
        resolvedURL: URL,
        items: [FileEntry],
        propagateSync: Bool
    ) {
        guard remoteLoadTokenByPane[paneID] == reqToken else { return }
        var resultCount = 0
        state.updatePane(id: paneID) { p in
            p.currentURL = resolvedURL
            p.resetSearchState()
            if descriptor.setsRemoteSearchScope {
                p.searchScope = .remote
            }
            p.selection = []
            p.resolvedSelectedEntries = []
            p.activeServerID = config.id
            p.remotePath = resolvedPath
            p.activeCloudAccountID = nil
            p.cloudFolderID = nil
            p.cloudBreadcrumbs = []
            if p.activeArchiveURL != nil {
                ArchivePreviewCache.shared.evictSession(paneID)
                ArchiveSessionPasswordStore.shared.clearSession(paneID)
            }
            p.activeArchiveURL = nil
            p.archiveInternalPath = ""
            p.archiveAllEntries = []
            p.loadState = .idle
            if state.settings.rememberFolderSort {
                let pref = state.settings.resolvedSortPreference(for: resolvedURL)
                p.sortKey = pref.sortKey
                p.sortAscending = pref.sortAscending
                p.groupBy = pref.groupBy
                p.viewMode = state.settings.resolvedViewMode(for: resolvedURL, fallback: p.viewMode)
            }
            let sorted = FileService.sortEntries(
                items,
                by: p.sortKey,
                ascending: p.sortAscending,
                folderPlacement: state.settings.folderPlacement
            )
            p.entries = sorted
            resultCount = sorted.count
        }
        state.setRemoteServerHealth(.connected, for: config.id)
        if propagateSync && !descriptor.propagatesSyncBeforeFetch {
            propagateSyncBrowsing(
                from: paneID,
                currentLocation: .remote(serverID: config.id, basePath: SyncBrowseAnchor.normalizeRemotePath(resolvedPath))
            )
        }
        syncTabBar()
        syncWorkspace()
        syncToolbarAndStatus()
        state.setStatus("\(descriptor.protocolDisplayName) 已连接 · \(resultCount) 项", severity: .success, category: .remoteServer)
    }

    private func completeRemoteDirectoryLoadFailure(
        descriptor: RemoteDirectoryLoadDescriptor,
        config: ServerConnectionConfig,
        paneID: UUID,
        reqToken: UUID,
        error: FileOpError
    ) {
        guard remoteLoadTokenByPane[paneID] == reqToken else { return }
        state.setRemoteServerHealth(.failed(error.message), for: config.id)
        state.updatePane(id: paneID) { p in
            var actions: [PaneLoadAction] = []
            if let mismatch = error.sshHostKeyMismatch {
                actions.append(.recoverSSHHostKey(mismatch))
            }
            actions.append(.retry)
            actions.append(.viewProtocolTranscript)
            actions.append(.editServer(serverID: config.id))
            if p.canGoBack {
                actions.append(.goBack)
            }
            p.loadState = .failed(
                source: descriptor.source,
                title: descriptor.failureOverlayTitle,
                message: error.message,
                actions: actions
            )
        }
        syncWorkspace()
        syncToolbarAndStatus()
        state.setStatus(error.message, severity: .error, category: .remoteServer)
        NotificationService.shared.notifyRemoteEvent(
            eventTitle: descriptor.failureNotificationTitle,
            body: "\(config.name)：\(error.message)",
            subtitle: "远程服务器",
            isError: true
        )
        if let mismatch = error.sshHostKeyMismatch,
            SSHHostKeyRecoverySheetController.presentationHandlerForTesting != nil || (window?.isVisible == true)
        {
            presentSSHHostKeyRecovery(info: mismatch, forPane: paneID)
        }
    }

    private func presentSSHHostKeyRecovery(info: SSHHostKeyMismatchInfo, forPane paneID: UUID) {
        let hostWindow = window
        Task { @MainActor [weak self] in
            let outcome = await SSHHostKeyRecoveryCoordinator.run(info: info, in: hostWindow)
            guard let self else { return }
            switch outcome {
            case .cancelled:
                break
            case .succeeded:
                self.reloadPane(paneID)
            case .failed(let err):
                self.state.setStatus(err.message, severity: .error, category: .remoteServer)
            }
        }
    }

    internal func beginPaneLoadForTesting(for paneID: UUID) -> UUID {
        beginPaneLoad(for: paneID)
    }

    internal func prepareRemoteDirectoryLoadForTesting(
        descriptor: RemoteDirectoryLoadDescriptor,
        config: ServerConnectionConfig,
        requestedPath: String,
        targetURL: URL,
        into paneID: UUID,
        recordHistory: Bool = true,
        propagateSync: Bool = false
    ) {
        prepareRemoteDirectoryLoad(
            descriptor: descriptor,
            config: config,
            requestedPath: requestedPath,
            targetURL: targetURL,
            into: paneID,
            recordHistory: recordHistory,
            propagateSync: propagateSync
        )
    }

    internal func completeRemoteDirectoryLoadSuccessForTesting(
        descriptor: RemoteDirectoryLoadDescriptor,
        config: ServerConnectionConfig,
        paneID: UUID,
        reqToken: UUID,
        resolvedPath: String,
        resolvedURL: URL,
        items: [FileEntry],
        propagateSync: Bool = false
    ) {
        completeRemoteDirectoryLoadSuccess(
            descriptor: descriptor,
            config: config,
            paneID: paneID,
            reqToken: reqToken,
            resolvedPath: resolvedPath,
            resolvedURL: resolvedURL,
            items: items,
            propagateSync: propagateSync
        )
    }

    internal func completeRemoteDirectoryLoadFailureForTesting(
        descriptor: RemoteDirectoryLoadDescriptor,
        config: ServerConnectionConfig,
        paneID: UUID,
        reqToken: UUID,
        error: FileOpError
    ) {
        completeRemoteDirectoryLoadFailure(
            descriptor: descriptor,
            config: config,
            paneID: paneID,
            reqToken: reqToken,
            error: error
        )
    }

    private func retryRemoteLoad(inPane paneID: UUID) {
        reloadPane(paneID)
    }

    private func reconnectRemote(inPane paneID: UUID) {
        guard let pane = state.activeTab?.panes.first(where: { $0.id == paneID }) else { return }
        if let cloudID = pane.activeCloudAccountID {
            let account = state.cloudAccount(id: cloudID)
            openConnectCloudDrive(editing: account, autoStartOAuth: account?.provider == .googleDrive)
            return
        }
        if let serverID = pane.activeServerID {
            NetworkService.disconnectSFTP(serverID: serverID)
            showConnectServer()
        }
    }

    // MARK: - 远程文件读写操作

    private func activeRemoteContext() -> (pane: PaneState, config: ServerConnectionConfig)? {
        guard let pane = state.activePane,
            let srvID = pane.activeServerID,
            let cfg = resolveServerConfig(id: srvID)
        else { return nil }
        return (pane, cfg)
    }

    private func joinedRemotePath(parent: String, child: String) -> String {
        let base = parent == "/" ? "" : (parent.hasSuffix("/") ? String(parent.dropLast()) : parent)
        return "\(base)/\(child)"
    }

    private func openRemoteFilePreview(
        entry: FileEntry,
        config: ServerConnectionConfig,
        paneID: UUID,
        preferredApplicationURL: URL? = nil
    ) {
        let remotePath = entry.url.path.isEmpty ? "/\(entry.name)" : entry.url.path
        let cacheKey = Self.makeRemotePreviewCacheKey(for: entry, serverID: config.id)
        let safeName = sanitizedLocalDownloadFilename(entry.name)
        let localURL = RemotePreviewCache.shared.allocateDestinationURL(
            for: cacheKey,
            filename: safeName,
            sessionID: paneID
        )
        let pwd = KeychainHelper.loadPassword(account: config.id.uuidString)
        let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: config.host, snapshot: state.tailscaleStatus)
        state.setStatus("已加入队列下载预览：\(entry.name)…", severity: .info)
        enqueueRemoteDownload(
            config: config,
            remotePath: remotePath,
            password: pwd,
            destination: localURL,
            title: "预览下载 \(entry.name)"
        ) { [weak self] res in
            guard let self else { return }
            switch res {
            case .success:
                let committedURL = RemotePreviewCache.shared.commitMaterializedFile(
                    key: cacheKey,
                    fileURL: localURL,
                    sessionID: paneID
                )
                let sourceURL: URL?
                switch config.kind {
                case .webdav:
                    sourceURL = NetworkService.buildWebDAVURL(config: config, remotePath: remotePath)
                case .sftp:
                    sourceURL = NetworkService.buildSFTPURL(config: config, remotePath: remotePath)
                case .ftp:
                    sourceURL = NetworkService.buildFTPURL(config: config, remotePath: remotePath)
                default:
                    sourceURL = entry.url
                }
                if case .failure(let err) = FileQuarantine.ensureQuarantined(at: committedURL, sourceURL: sourceURL) {
                    self.state.setStatus("安全隔离校验失败，已阻止打开：\(err.message)", severity: .error)
                    return
                }
                let editTarget: RemoteEditTarget?
                switch config.kind {
                case .sftp:
                    editTarget = .sftp(
                        config: config,
                        remotePath: remotePath,
                        password: pwd,
                        tailscaleRoute: tailscaleRoute
                    )
                case .webdav:
                    editTarget = .webdav(
                        config: config,
                        remotePath: remotePath,
                        password: pwd,
                        tailscaleRoute: tailscaleRoute
                    )
                case .ftp:
                    editTarget = .ftp(
                        config: config,
                        remotePath: remotePath,
                        password: pwd,
                        tailscaleRoute: tailscaleRoute
                    )
                default:
                    editTarget = nil
                }
                if let editTarget {
                    RemoteEditSessionWatcher.shared.register(
                        session: RemoteEditSession(
                            paneID: paneID,
                            localURL: committedURL,
                            displayName: entry.name,
                            target: editTarget,
                            isCachedInRemotePreviewCache: true
                        )
                    )
                    self.state.setStatus("已打开远程文件（保存将自动回传）：\(entry.name)", severity: .success)
                } else {
                    let previewOnlyStatus = String(
                        format: GotooL10n.text(
                            "remoteEdit.openedPreviewOnly",
                            defaultValue: "Opened remote file (preview only, auto-upload unavailable): %@"
                        ),
                        entry.name
                    )
                    self.state.setStatus(previewOnlyStatus, severity: .info)
                }
                self.openMaterializedLocalFile(committedURL, preferredApplicationURL: preferredApplicationURL)
            case .failure(let err):
                RemotePreviewCache.shared.cleanupPartialFile(at: localURL)
                self.state.setStatus(err.message, severity: .error)
            }
        }
    }

    private func localExistingEntriesByName(in directory: URL) -> [String: FileEntry] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: []) else {
            return [:]
        }
        var map: [String: FileEntry] = [:]
        map.reserveCapacity(urls.count)
        for url in urls {
            map[url.lastPathComponent] = FileService.makeEntry(for: url)
        }
        return map
    }

    private func downloadRemoteEntry(entries overrideEntries: [FileEntry]? = nil) {
        guard let (pane, cfg) = activeRemoteContext() else { return }
        let targets = overrideEntries ?? activeSelection
        guard !targets.isEmpty else { return }
        let parentPath = pane.remotePath ?? "/"
        let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)

        if targets.count == 1, let entry = targets.first, !entry.isDirectory {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = entry.name
            let policyOption = state.settings.defaultConflictPolicy
            let hostWindow = window
            Task { @MainActor [weak self] in
                guard let rawDestURL = await WindowSheetCoordinator.presentSavePanel(panel, in: hostWindow) else { return }
                guard let self else { return }
                let destDir = rawDestURL.deletingLastPathComponent()
                let existingByName = self.localExistingEntriesByName(in: destDir)
                let supportsResume = (cfg.kind == .sftp || cfg.kind == .ftp)
                guard
                    let planned = await RemoteTransferConflictPlanner.resolveAsync(
                        in: self.window,
                        items: [entry],
                        nameForItem: { _ in rawDestURL.lastPathComponent },
                        entryForItem: { $0 },
                        existingByName: existingByName,
                        policyOption: policyOption,
                        allowResume: supportsResume
                    )
                else {
                    self.state.setStatus("已取消下载", severity: .info)
                    return
                }
                guard let firstPlan = planned.first else {
                    self.state.setStatus("已跳过冲突下载项目：\(rawDestURL.lastPathComponent)", severity: .info)
                    return
                }
                let destURL = destDir.appendingPathComponent(firstPlan.resolvedName)
                let remotePath = entry.url.path.isEmpty ? self.joinedRemotePath(parent: parentPath, child: entry.name) : entry.url.path
                self.state.setStatus("已加入任务队列下载：\(entry.name)…", severity: .info)
                self.enqueueRemoteDownload(
                    config: cfg,
                    remotePath: remotePath,
                    password: pwd,
                    destination: destURL,
                    resumeExisting: firstPlan.policy == .resume,
                    title: "下载 \(entry.name)"
                ) { [weak self] res in
                    guard let self else { return }
                    switch res {
                    case .success: self.state.setStatus("已下载到：\(destURL.lastPathComponent)", severity: .success)
                    case .failure(let err): self.state.setStatus(err.message, severity: .error)
                    }
                }
            }
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择下载位置"
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let destDir = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }

            let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: self.state.tailscaleStatus)
            var enqueuedCount = 0
            for entry in targets {
                let remotePath = entry.url.path.isEmpty ? self.joinedRemotePath(parent: parentPath, child: entry.name) : entry.url.path
                let safeName = self.sanitizedLocalDownloadFilename(entry.name)
                let localTarget = FileService.uniqueTarget(destDir, safeName)
                guard localTarget.deletingLastPathComponent().standardizedFileURL == destDir.standardizedFileURL else {
                    continue
                }
                if entry.isDirectory && cfg.kind == .webdav {
                    self.enqueueWebDAVDirectoryDownload(
                        config: cfg,
                        remotePath: remotePath,
                        password: pwd,
                        tailscaleRoute: tailscaleRoute,
                        destinationDir: localTarget,
                        title: "下载目录 \(entry.name)"
                    )
                } else if entry.isDirectory && cfg.kind == .ftp {
                    let dirTitle = String(
                        format: GotooL10n.text("transfer.downloadFolderTitle", defaultValue: "Download folder %@"),
                        entry.name
                    )
                    self.enqueueFTPDirectoryDownload(
                        config: cfg,
                        remotePath: remotePath,
                        password: pwd,
                        tailscaleRoute: tailscaleRoute,
                        destinationDir: localTarget,
                        title: dirTitle
                    )
                } else {
                    self.enqueueRemoteDownload(
                        config: cfg,
                        remotePath: remotePath,
                        isDirectory: entry.isDirectory,
                        password: pwd,
                        destination: localTarget,
                        title: "下载 \(entry.name)"
                    ) { [weak self] res in
                        guard let self else { return }
                        if case .failure(let err) = res {
                            self.state.setStatus("下载 \(entry.name) 失败：\(err.message)", severity: .error)
                        }
                    }
                }
                enqueuedCount += 1
            }
            self.state.setStatus("已加入任务队列下载 \(enqueuedCount) 个远程项目 → \(destDir.lastPathComponent)", severity: .info)
        }
    }

    private func enqueueWebDAVDirectoryDownload(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        destinationDir: URL,
        title: String
    ) {
        let spec = PersistedTransferSpec(
            kind: .download,
            title: title,
            destinationPath: destinationDir.path,
            remoteServerID: config.id,
            remoteTargetKind: .serverDownload,
            remoteSourcePaths: [remotePath],
            isRemoteDirectory: true,
            requiresKeychainPassword: !(password?.isEmpty ?? true)
        )
        _ = TaskQueue.shared.enqueueAsyncRemoteTransfer(
            kind: .download,
            title: title,
            destination: destinationDir,
            persistedSpec: spec
        ) { [weak self] taskItem, report in
            let res = await NetworkService.downloadWebDAVDirectory(
                config: config,
                remotePath: remotePath,
                password: password,
                to: destinationDir,
                tailscaleRoute: tailscaleRoute,
                isCancelled: { taskItem.isCancelled },
                onProgress: report,
                onTaskCreated: { urlTask in
                    taskItem.bindURLSessionTask(urlTask)
                }
            )
            if case .failure(let err) = res {
                await MainActor.run { [weak self] in
                    self?.state.setStatus("下载远程目录失败：\(err.message)", severity: .error)
                }
                return .failure(err)
            }
            await MainActor.run { [weak self] in
                self?.state.setStatus("已下载远程目录：\(destinationDir.lastPathComponent)", severity: .success)
            }
            return .success(())
        }
    }

    private func enqueueFTPDirectoryDownload(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        destinationDir: URL,
        title: String
    ) {
        let spec = PersistedTransferSpec(
            kind: .download,
            title: title,
            destinationPath: destinationDir.path,
            remoteServerID: config.id,
            remoteTargetKind: .serverDownload,
            remoteSourcePaths: [remotePath],
            isRemoteDirectory: true,
            requiresKeychainPassword: !(password?.isEmpty ?? true)
        )
        _ = TaskQueue.shared.enqueueRemoteTransfer(
            kind: .download,
            title: title,
            destination: destinationDir,
            persistedSpec: spec
        ) { [weak self] taskItem, onProgress in
            let res = NetworkService.downloadFTPDirectory(
                config: config,
                remotePath: remotePath,
                to: destinationDir,
                password: password,
                tailscaleRoute: tailscaleRoute,
                isCancelled: { taskItem.isCancelled },
                isPaused: { taskItem.isPaused },
                waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                onProgress: onProgress,
                onProcessCreated: { proc in
                    taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                }
            )
            let wasCancelled = taskItem.isCancelled
            Task { @MainActor [weak self] in
                guard let self, !wasCancelled else { return }
                switch res {
                case .success:
                    let msg = String(
                        format: GotooL10n.text("transfer.downloadedRemoteFolder", defaultValue: "Downloaded remote folder: %@"),
                        destinationDir.lastPathComponent
                    )
                    self.state.setStatus(msg, severity: .success)
                case .failure(let err):
                    let msg = String(
                        format: GotooL10n.text("transfer.downloadRemoteFolderFailed", defaultValue: "Failed to download remote folder: %@"),
                        err.message
                    )
                    self.state.setStatus(msg, severity: .error)
                }
            }
            return res
        }
    }

    private func enqueueRemoteDownload(
        config: ServerConnectionConfig,
        remotePath: String,
        isDirectory: Bool = false,
        password: String?,
        destination: URL,
        resumeExisting: Bool = false,
        title: String,
        onComplete: @MainActor @Sendable @escaping (OpResult) -> Void
    ) {
        let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: config.host, snapshot: state.tailscaleStatus)
        let spec = PersistedTransferSpec(
            kind: .download,
            title: title,
            destinationPath: destination.path,
            remoteServerID: config.id,
            remoteTargetKind: .serverDownload,
            remoteSourcePaths: [remotePath],
            isRemoteDirectory: isDirectory,
            resumeExisting: resumeExisting && !isDirectory,
            requiresKeychainPassword: !(password?.isEmpty ?? true)
        )
        _ = TaskQueue.shared.enqueueRemoteTransfer(
            kind: .download,
            title: title,
            destination: destination,
            persistedSpec: spec
        ) { taskItem, onProgress in
            let res: OpResult
            switch config.kind {
            case .webdav:
                res = NetworkService.downloadWebDAVStreaming(
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    to: destination,
                    tailscaleRoute: tailscaleRoute,
                    onProgress: onProgress,
                    onTaskCreated: { urlTask in
                        taskItem.bindURLSessionTask(urlTask)
                    }
                )
            case .sftp:
                res = NetworkService.downloadSFTP(
                    config: config,
                    remotePath: remotePath,
                    to: destination,
                    isDirectory: isDirectory,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    resumeExisting: resumeExisting && !isDirectory,
                    isCancelled: { taskItem.isCancelled },
                    isPaused: { taskItem.isPaused },
                    waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                    onProgress: onProgress,
                    onProcessCreated: { proc in
                        taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                    }
                )
            case .ftp:
                if isDirectory {
                    res = NetworkService.downloadFTPDirectory(
                        config: config,
                        remotePath: remotePath,
                        to: destination,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        isCancelled: { taskItem.isCancelled },
                        isPaused: { taskItem.isPaused },
                        waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                        onProgress: onProgress,
                        onProcessCreated: { proc in
                            taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                        }
                    )
                } else {
                    res = NetworkService.downloadFTP(
                        config: config,
                        remotePath: remotePath,
                        to: destination,
                        password: password,
                        tailscaleRoute: tailscaleRoute,
                        resumeExisting: resumeExisting,
                        isCancelled: { taskItem.isCancelled },
                        isPaused: { taskItem.isPaused },
                        waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                        onProgress: onProgress,
                        onProcessCreated: { proc in
                            taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                        }
                    )
                }
            default:
                res = .failure(FileOpError(message: "当前协议请通过访达挂载卷下载"))
            }
            DispatchQueue.main.async {
                if !taskItem.isCancelled {
                    onComplete(res)
                }
            }
            return res
        }
    }

    private func uploadToRemoteDirectory() {
        guard let (pane, cfg) = activeRemoteContext() else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = (cfg.kind == .sftp || cfg.kind == .webdav || cfg.kind == .ftp)
        panel.allowsMultipleSelection = true
        panel.prompt = "上传"

        let parentPath = pane.remotePath ?? "/"
        let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
        let pid = pane.id
        let hostWindow = window

        Task { @MainActor [weak self] in
            guard let urls = await WindowSheetCoordinator.presentOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: self.state.tailscaleStatus)
            let policyOption = self.state.settings.defaultConflictPolicy
            self.state.setStatus("正在检查远程目录冲突…", severity: .info)
            self.startRemoteUploadWithConflictCheck(
                urls: urls,
                config: cfg,
                parentPath: parentPath,
                password: pwd,
                tailscaleRoute: tailscaleRoute,
                paneID: pid,
                policyOption: policyOption
            )
        }
    }

    private func startRemoteUploadWithConflictCheck(
        urls: [URL],
        config cfg: ServerConnectionConfig,
        parentPath: String,
        password pwd: String?,
        tailscaleRoute: TailscaleDialRoute?,
        paneID pid: UUID,
        policyOption: ConflictPolicyOption,
        deleteSourceOnSuccess: Bool = false,
        expectedCutPaths: Set<String> = [],
        cleanupStagingDir: URL? = nil
    ) {
        Task { [weak self] in
            let existingEntries = await PasteRoutingService.listRemoteEntries(
                config: cfg,
                remotePath: parentPath,
                password: pwd,
                tailscaleRoute: tailscaleRoute
            )
            await Task { @MainActor [weak self] in
                guard let self else {
                    PasteRoutingService.cleanupStagingDirectory(cleanupStagingDir)
                    return
                }
                let existingByName = Dictionary(existingEntries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
                let supportsResume = (cfg.kind == .sftp || cfg.kind == .ftp)
                guard
                    let planned = await RemoteTransferConflictPlanner.resolveAsync(
                        in: self.window,
                        items: urls,
                        nameForItem: { $0.lastPathComponent },
                        entryForItem: { FileService.makeEntry(for: $0) },
                        existingByName: existingByName,
                        policyOption: policyOption,
                        allowResume: supportsResume
                    )
                else {
                    PasteRoutingService.cleanupStagingDirectory(cleanupStagingDir)
                    self.state.setStatus("已取消上传", severity: .info)
                    return
                }
                guard !planned.isEmpty else {
                    PasteRoutingService.cleanupStagingDirectory(cleanupStagingDir)
                    self.state.setStatus("已跳过所有冲突上传项目", severity: .info)
                    return
                }
                let targets = planned.map {
                    (
                        localURL: $0.item,
                        remoteTarget: self.joinedRemotePath(parent: parentPath, child: $0.resolvedName),
                        resumeExisting: $0.policy == .resume
                    )
                }
                self.state.setStatus("已加入任务队列上传 \(targets.count) 个项目…", severity: .info)

                if cfg.kind == .webdav {
                    let uploadTitle = "上传 \(targets.count) 项 → \(cfg.name)"
                    let webdavSpec = PersistedTransferSpec(
                        kind: .upload,
                        title: uploadTitle,
                        sourcePaths: targets.map(\.localURL.path),
                        destinationPath: FileManager.default.temporaryDirectory.path,
                        remoteServerID: cfg.id,
                        remoteTargetKind: .serverUpload,
                        remoteSourcePaths: targets.map(\.remoteTarget),
                        remoteDestinationPath: parentPath,
                        requiresKeychainPassword: !(pwd?.isEmpty ?? true)
                    )
                    _ = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                        kind: .upload,
                        title: uploadTitle,
                        destination: FileManager.default.temporaryDirectory,
                        persistedSpec: webdavSpec
                    ) { [weak self] taskItem, onProgress in
                        defer { PasteRoutingService.cleanupStagingDirectory(cleanupStagingDir) }
                        let activeSkipRules = TransferSkipRuleEngine.resolveActiveRules(for: cfg)
                        var directoriesToCreate: [String] = []
                        var seenDirectories: Set<String> = []
                        var uploadItems: [NetworkService.WebDAVUploadItem] = []
                        for (localURL, remoteTarget, _) in targets {
                            if case .success(let plan) = LocalDirectoryUploadPlanner.plan(
                                localURL: localURL,
                                remoteRootPath: remoteTarget,
                                skipRules: activeSkipRules
                            ) {
                                if plan.skippedCount > 0 {
                                    taskItem.incrementSkippedCount(by: plan.skippedCount)
                                }
                                for dir in plan.directories where seenDirectories.insert(dir).inserted {
                                    directoriesToCreate.append(dir)
                                }
                                uploadItems.append(
                                    contentsOf: plan.files.map {
                                        NetworkService.WebDAVUploadItem(
                                            localURL: $0.localURL,
                                            remotePath: $0.remotePath,
                                            byteSize: $0.size
                                        )
                                    }
                                )
                            } else {
                                uploadItems.append(
                                    NetworkService.WebDAVUploadItem(localURL: localURL, remotePath: remoteTarget)
                                )
                            }
                        }

                        for remoteDir in directoriesToCreate {
                            if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled || Task.isCancelled {
                                return .failure(FileOpError(message: "任务已取消"))
                            }
                            let mkRes = await NetworkService.createWebDAVDirectory(
                                config: cfg,
                                remotePath: remoteDir,
                                password: pwd,
                                tailscaleRoute: tailscaleRoute,
                                allowExisting: true
                            )
                            if case .failure(let err) = mkRes {
                                taskItem.stagedErrorEntries = [
                                    TaskQueue.TaskErrorEntry(
                                        itemName: (remoteDir as NSString).lastPathComponent,
                                        sourcePath: nil,
                                        message: err.message
                                    )
                                ]
                                await MainActor.run { [weak self] in
                                    if !taskItem.isCancelled {
                                        self?.state.setStatus(err.message, severity: .error)
                                    }
                                }
                                return .failure(err)
                            }
                        }

                        let res = await NetworkService.uploadWebDAVBatch(
                            items: uploadItems,
                            config: cfg,
                            password: pwd,
                            tailscaleRoute: tailscaleRoute,
                            maxConcurrency: 4,
                            taskItem: taskItem,
                            onProgress: onProgress
                        )
                        switch res {
                        case .success:
                            if deleteSourceOnSuccess && !taskItem.isCancelled && !Task.isCancelled {
                                for (localURL, _, _) in targets {
                                    try? FileManager.default.removeItem(at: localURL)
                                }
                            }
                            await MainActor.run { [weak self] in
                                guard let self, !taskItem.isCancelled else { return }
                                if deleteSourceOnSuccess {
                                    self.consumeCutIfAllSucceeded(
                                        completedCount: targets.count,
                                        totalCount: targets.count,
                                        failedCount: 0,
                                        wasCancelled: taskItem.isCancelled,
                                        expectedCutPaths: expectedCutPaths
                                    )
                                    self.reloadAllVisiblePanes()
                                } else {
                                    self.reloadPane(pid)
                                }
                                self.state.setStatus("\(cfg.kind.rawValue) 上传完成：\(targets.count) 项", severity: .success)
                            }
                        case .failure(let err):
                            await MainActor.run { [weak self] in
                                if !taskItem.isCancelled {
                                    self?.state.setStatus(err.message, severity: .error)
                                }
                            }
                        }
                        return res
                    }
                    return
                }

                let uploadTitle = "上传 \(targets.count) 项 → \(cfg.name)"
                let remoteUploadSpec = PersistedTransferSpec(
                    kind: .upload,
                    title: uploadTitle,
                    sourcePaths: targets.map(\.localURL.path),
                    destinationPath: FileManager.default.temporaryDirectory.path,
                    remoteServerID: cfg.id,
                    remoteTargetKind: .serverUpload,
                    remoteSourcePaths: targets.map(\.remoteTarget),
                    remoteDestinationPath: parentPath,
                    resumeExisting: targets.contains(where: \.resumeExisting),
                    requiresKeychainPassword: !(pwd?.isEmpty ?? true)
                )
                _ = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                    kind: .upload,
                    title: uploadTitle,
                    destination: FileManager.default.temporaryDirectory,
                    persistedSpec: remoteUploadSpec
                ) { [weak self] taskItem, onProgress in
                    defer { PasteRoutingService.cleanupStagingDirectory(cleanupStagingDir) }
                    let activeSkipRules = TransferSkipRuleEngine.resolveActiveRules(for: cfg)
                    var uploadPlans: [(localURL: URL, remoteTarget: String, resumeExisting: Bool, plan: LocalDirectoryUploadPlanner.UploadPlan?)] = []
                    var totalBytesAll: Int64 = 0
                    for (localURL, remoteTarget, resumeExisting) in targets {
                        if cfg.kind == .ftp {
                            if case .success(let plan) = LocalDirectoryUploadPlanner.plan(
                                localURL: localURL,
                                remoteRootPath: remoteTarget,
                                skipRules: activeSkipRules
                            ) {
                                if plan.skippedCount > 0 {
                                    taskItem.incrementSkippedCount(by: plan.skippedCount)
                                }
                                uploadPlans.append((localURL, remoteTarget, resumeExisting, plan))
                                totalBytesAll += plan.totalBytes
                            } else {
                                let sz = FileService.totalByteSize(of: [localURL])
                                uploadPlans.append((localURL, remoteTarget, resumeExisting, nil))
                                totalBytesAll += max(0, sz)
                            }
                        } else if !activeSkipRules.isEmpty {
                            let rootCandidate = TransferSkipCandidate(localURL: localURL, relativePath: localURL.lastPathComponent)
                            if TransferSkipRuleEngine.shouldSkip(rootCandidate, rules: activeSkipRules) {
                                taskItem.incrementSkippedCount()
                                continue
                            }
                            if FileService.isRealDirectory(localURL)
                                && TransferSkipRuleEngine.directoryContainsSkippedItem(at: localURL, rules: activeSkipRules),
                                case .success(let plan) = LocalDirectoryUploadPlanner.plan(
                                    localURL: localURL,
                                    remoteRootPath: remoteTarget,
                                    skipRules: activeSkipRules
                                )
                            {
                                if plan.skippedCount > 0 {
                                    taskItem.incrementSkippedCount(by: plan.skippedCount)
                                }
                                uploadPlans.append((localURL, remoteTarget, resumeExisting, plan))
                                totalBytesAll += plan.totalBytes
                            } else {
                                let sz = FileService.totalByteSize(of: [localURL])
                                uploadPlans.append((localURL, remoteTarget, resumeExisting, nil))
                                totalBytesAll += max(0, sz)
                            }
                        } else {
                            let sz = FileService.totalByteSize(of: [localURL])
                            uploadPlans.append((localURL, remoteTarget, resumeExisting, nil))
                            totalBytesAll += max(0, sz)
                        }
                    }
                    let effectiveTotalBytes = max(1, totalBytesAll)
                    var completedBefore: Int64 = 0
                    var failures: [String] = []
                    var errorEntries: [TaskQueue.TaskErrorEntry] = []

                    if cfg.kind == .ftp {
                        var allDirectories: [String] = []
                        var uploadItems: [FTPService.FTPUploadItem] = []
                        for (localURL, remoteTarget, resumeExisting, maybePlan) in uploadPlans {
                            if let plan = maybePlan {
                                allDirectories.append(contentsOf: plan.directories)
                                uploadItems.append(
                                    contentsOf: plan.files.map {
                                        FTPService.FTPUploadItem(
                                            localURL: $0.localURL,
                                            remotePath: $0.remotePath,
                                            byteSize: $0.size,
                                            resumeExisting: resumeExisting && plan.directories.isEmpty
                                        )
                                    }
                                )
                            } else {
                                let itemSize = max(0, FileService.totalByteSize(of: [localURL]))
                                uploadItems.append(
                                    FTPService.FTPUploadItem(
                                        localURL: localURL,
                                        remotePath: remoteTarget,
                                        byteSize: itemSize,
                                        resumeExisting: resumeExisting
                                    )
                                )
                            }
                        }

                        if !allDirectories.isEmpty {
                            if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled || Task.isCancelled {
                                return .failure(FileOpError(message: "任务已取消"))
                            }
                            let directoriesToCreate = allDirectories
                            let mkRes = await BlockingIOExecutor.run {
                                NetworkService.createFTPDirectoriesBatch(
                                    config: cfg,
                                    remotePaths: directoriesToCreate,
                                    password: pwd,
                                    tailscaleRoute: tailscaleRoute,
                                    allowExisting: true,
                                    isCancelled: { taskItem.isCancelled }
                                )
                            }
                            if case .failure(let err) = mkRes {
                                if taskItem.isCancelled || Task.isCancelled {
                                    return .failure(FileOpError(message: "任务已取消"))
                                }
                                let firstDirName = (allDirectories.first as NSString?)?.lastPathComponent ?? cfg.name
                                taskItem.stagedErrorEntries = [
                                    TaskQueue.TaskErrorEntry(
                                        itemName: firstDirName,
                                        sourcePath: nil,
                                        message: err.message
                                    )
                                ]
                                return .failure(err)
                            }
                        }

                        let batchResult = await NetworkService.uploadFTPBatch(
                            items: uploadItems,
                            config: cfg,
                            password: pwd,
                            tailscaleRoute: tailscaleRoute,
                            maxConcurrency: FTPService.defaultMaxConcurrency,
                            taskItem: taskItem,
                            onProgress: onProgress
                        )
                        if batchResult.wasCancelled || taskItem.isCancelled || Task.isCancelled {
                            return .failure(FileOpError(message: "任务已取消"))
                        }
                        if !batchResult.failures.isEmpty {
                            let ftpErrors = batchResult.failures.map { failure in
                                TaskQueue.TaskErrorEntry(
                                    itemName: failure.item.localURL.lastPathComponent,
                                    sourcePath: failure.item.localURL.path,
                                    message: failure.error.message
                                )
                            }
                            let failureMessages = batchResult.failures.map {
                                "\($0.item.localURL.lastPathComponent)：\($0.error.message)"
                            }
                            taskItem.stagedErrorEntries = ftpErrors
                            return .failure(FileOpError(message: failureMessages.joined(separator: "\n")))
                        }
                    } else {
                        for (localURL, remoteTarget, resumeExisting, maybePlan) in uploadPlans {
                            if !taskItem.pauseGate.waitIfPaused() || taskItem.isCancelled || Task.isCancelled {
                                return .failure(FileOpError(message: "任务已取消"))
                            }

                            if let plan = maybePlan {
                                let sftpItems = [NetworkService.SFTPUploadItem(localURL: localURL, remotePath: remoteTarget, byteSize: plan.totalBytes)]
                                let baseBytes = completedBefore
                                let itemSize = max(0, plan.totalBytes)
                                let itemProgress: @Sendable (Double, Int64, Int64) -> Void = { _, itemDone, _ in
                                    let overallDone = baseBytes + min(itemSize, itemDone)
                                    let ratio = min(0.99, Double(overallDone) / Double(effectiveTotalBytes))
                                    onProgress(ratio, overallDone, effectiveTotalBytes)
                                }
                                let res = await Task.detached(priority: .userInitiated) {
                                    NetworkService.uploadSFTPBatch(
                                        items: sftpItems,
                                        config: cfg,
                                        password: pwd,
                                        tailscaleRoute: tailscaleRoute,
                                        skipRules: activeSkipRules,
                                        onProgress: itemProgress,
                                        onProcessCreated: { proc in
                                            taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                                        }
                                    )
                                }.value
                                if case .failure(let err) = res {
                                    failures.append("\(localURL.lastPathComponent)：\(err.message)")
                                    errorEntries.append(
                                        TaskQueue.TaskErrorEntry(
                                            itemName: localURL.lastPathComponent,
                                            sourcePath: localURL.path,
                                            message: err.message
                                        )
                                    )
                                    continue
                                }
                                completedBefore += itemSize
                                continue
                            }

                            let itemSize = max(0, FileService.totalByteSize(of: [localURL]))
                            let baseBytes = completedBefore
                            let itemProgress: @Sendable (Double, Int64, Int64) -> Void = { _, itemDone, _ in
                                let overallDone = baseBytes + min(itemSize, itemDone)
                                let ratio = min(0.99, Double(overallDone) / Double(effectiveTotalBytes))
                                onProgress(ratio, overallDone, effectiveTotalBytes)
                            }
                            let res = await Task.detached(priority: .userInitiated) {
                                NetworkService.uploadSFTP(
                                    localURL: localURL,
                                    config: cfg,
                                    remotePath: remoteTarget,
                                    password: pwd,
                                    tailscaleRoute: tailscaleRoute,
                                    resumeExisting: resumeExisting,
                                    isCancelled: { taskItem.isCancelled },
                                    isPaused: { taskItem.isPaused },
                                    waitIfPaused: { taskItem.pauseGate.waitIfPaused() },
                                    onProgress: itemProgress,
                                    onProcessCreated: { proc in
                                        taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                                    }
                                )
                            }.value
                            if case .failure(let err) = res {
                                failures.append("\(localURL.lastPathComponent)：\(err.message)")
                                errorEntries.append(
                                    TaskQueue.TaskErrorEntry(
                                        itemName: localURL.lastPathComponent,
                                        sourcePath: localURL.path,
                                        message: err.message
                                    )
                                )
                                continue
                            }
                            completedBefore += itemSize
                        }
                        if !failures.isEmpty {
                            taskItem.stagedErrorEntries = errorEntries
                            return .failure(FileOpError(message: failures.joined(separator: "\n")))
                        }
                    }
                    if deleteSourceOnSuccess && !taskItem.isCancelled && !Task.isCancelled {
                        for (localURL, _, _) in targets {
                            try? FileManager.default.removeItem(at: localURL)
                        }
                    }
                    onProgress(1.0, effectiveTotalBytes, effectiveTotalBytes)
                    await MainActor.run { [weak self] in
                        guard let self, !taskItem.isCancelled else { return }
                        if deleteSourceOnSuccess {
                            self.consumeCutIfAllSucceeded(
                                completedCount: targets.count,
                                totalCount: targets.count,
                                failedCount: 0,
                                wasCancelled: taskItem.isCancelled,
                                expectedCutPaths: expectedCutPaths
                            )
                            self.reloadAllVisiblePanes()
                        } else {
                            self.reloadPane(pid)
                        }
                        self.state.setStatus("\(cfg.kind.rawValue) 上传完成：\(targets.count) 项", severity: .success)
                    }
                    return .success(())
                }
            }.value
        }
    }

    private func createRemoteDirectory(name: String, config: ServerConnectionConfig, parentRemotePath: String, paneID: UUID) {
        let remoteTarget = joinedRemotePath(parent: parentRemotePath, child: name)
        let pwd = KeychainHelper.loadPassword(account: config.id.uuidString)
        let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: config.host, snapshot: state.tailscaleStatus)
        if config.kind == .webdav {
            Task { [weak self] in
                let res = await NetworkService.createWebDAVDirectory(
                    config: config,
                    remotePath: remoteTarget,
                    password: pwd,
                    tailscaleRoute: tailscaleRoute
                )
                guard let self else { return }
                switch res {
                case .success: self.state.setStatus("已创建远程文件夹：\(name)", severity: .success); self.reloadPane(paneID)
                case .failure(let err): self.state.setStatus(err.message, severity: .error)
                }
            }
        } else if config.kind == .sftp {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let res = NetworkService.createSFTPDirectory(
                    config: config,
                    remotePath: remoteTarget,
                    password: pwd,
                    tailscaleRoute: tailscaleRoute
                )
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    switch res {
                    case .success: self.state.setStatus("已创建远程文件夹：\(name)", severity: .success); self.reloadPane(paneID)
                    case .failure(let err): self.state.setStatus(err.message, severity: .error)
                    }
                }
            }
        } else if config.kind == .ftp {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let res = NetworkService.createFTPDirectory(
                    config: config,
                    remotePath: remoteTarget,
                    password: pwd,
                    tailscaleRoute: tailscaleRoute
                )
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    switch res {
                    case .success: self.state.setStatus("已创建远程文件夹：\(name)", severity: .success); self.reloadPane(paneID)
                    case .failure(let err): self.state.setStatus(err.message, severity: .error)
                    }
                }
            }
        }
    }

    private func renameRemoteEntry() {
        guard let (pane, cfg) = activeRemoteContext(), let entry = activeSelection.first else { return }
        let parentPath = pane.remotePath ?? "/"
        let fromPath = entry.url.path.isEmpty ? joinedRemotePath(parent: parentPath, child: entry.name) : entry.url.path
        let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
        let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)
        let pid = pane.id

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let newName = await self.promptTextSheet(title: "重命名远程项目", message: "当前名称：\(entry.name)", initial: entry.name) else {
                return
            }
            let toPath = self.joinedRemotePath(parent: parentPath, child: newName)
            if cfg.kind == .webdav {
                let res = await NetworkService.moveWebDAV(
                    config: cfg,
                    fromPath: fromPath,
                    toPath: toPath,
                    password: pwd,
                    tailscaleRoute: tailscaleRoute
                )
                switch res {
                case .success: self.state.setStatus("已重命名：\(newName)", severity: .success); self.reloadPane(pid)
                case .failure(let err): self.state.setStatus(err.message, severity: .error)
                }
            } else if cfg.kind == .sftp {
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let res = NetworkService.renameSFTP(
                        config: cfg,
                        fromPath: fromPath,
                        toPath: toPath,
                        password: pwd,
                        tailscaleRoute: tailscaleRoute
                    )
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        switch res {
                        case .success: self.state.setStatus("已重命名：\(newName)", severity: .success); self.reloadPane(pid)
                        case .failure(let err): self.state.setStatus(err.message, severity: .error)
                        }
                    }
                }
            } else if cfg.kind == .ftp {
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let res = NetworkService.renameFTP(
                        config: cfg,
                        fromPath: fromPath,
                        toPath: toPath,
                        password: pwd,
                        tailscaleRoute: tailscaleRoute
                    )
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        switch res {
                        case .success: self.state.setStatus("已重命名：\(newName)", severity: .success); self.reloadPane(pid)
                        case .failure(let err): self.state.setStatus(err.message, severity: .error)
                        }
                    }
                }
            }
        }
    }

    private func deleteRemoteEntry(entries overrideEntries: [FileEntry]? = nil) {
        guard let (pane, cfg) = activeRemoteContext() else { return }
        let targets = overrideEntries ?? activeSelection
        guard !targets.isEmpty else { return }
        let hasDirectories = targets.contains(where: \.isDirectory)
        let title: String
        let message: String
        if targets.count == 1, let first = targets.first {
            title = "删除远程项目「\(first.name)」？"
            message =
                hasDirectories
                ? "该文件夹及其全部内容将直接从远程服务器永久移除。"
                : "将直接从远程服务器移除。"
        } else {
            title = "删除 \(targets.count) 个远程项目？"
            let previewNames = targets.prefix(5).map(\.name).joined(separator: "、")
            let suffix = targets.count > 5 ? " 等 \(targets.count) 项" : ""
            message =
                hasDirectories
                ? "将从远程服务器永久移除 \(previewNames)\(suffix)（包含文件夹及其全部子项）。"
                : "将从远程服务器永久移除 \(previewNames)\(suffix)。"
        }

        let parentPath = pane.remotePath ?? "/"
        let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
        let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)
        let pid = pane.id
        let itemSpecs = targets.map { entry in
            (
                name: entry.name,
                path: entry.url.path.isEmpty ? joinedRemotePath(parent: parentPath, child: entry.name) : entry.url.path,
                isDirectory: entry.isDirectory,
                isSymlink: entry.isSymlink
            )
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let confirmed = await WindowSheetCoordinator.confirm(
                in: self.window,
                title: title,
                message: message,
                confirmTitle: "删除",
                cancelTitle: "取消",
                style: .warning,
                isDestructive: true
            )
            guard confirmed else { return }

            if cfg.kind == .webdav {
                var succeeded = 0
                var lastError: FileOpError?
                for spec in itemSpecs {
                    let res = await NetworkService.deleteWebDAV(
                        config: cfg,
                        remotePath: spec.path,
                        password: pwd,
                        tailscaleRoute: tailscaleRoute
                    )
                    switch res {
                    case .success: succeeded += 1
                    case .failure(let err): lastError = err
                    }
                }
                if let err = lastError {
                    self.state.setStatus(
                        succeeded > 0 ? "已删除 \(succeeded)/\(itemSpecs.count) 项，部分失败：\(err.message)" : err.message,
                        severity: .error
                    )
                } else {
                    self.state.setStatus(
                        itemSpecs.count == 1 ? "已删除远程项目：\(itemSpecs[0].name)" : "已删除 \(succeeded) 个远程项目",
                        severity: .success
                    )
                }
                if succeeded > 0 {
                    self.reloadPane(pid)
                }
            } else if cfg.kind == .sftp || cfg.kind == .ftp {
                let resSummary: (succeeded: Int, lastError: FileOpError?) = await BlockingIOExecutor.run {
                    if cfg.kind == .ftp {
                        let deleteTargets = itemSpecs.map {
                            FTPService.FTPDeleteTarget(
                                remotePath: $0.path,
                                isDirectory: $0.isDirectory,
                                isSymlink: $0.isSymlink
                            )
                        }
                        let batchRes = NetworkService.deleteFTPBatch(
                            config: cfg,
                            targets: deleteTargets,
                            password: pwd,
                            tailscaleRoute: tailscaleRoute
                        )
                        return (batchRes.succeededCount, batchRes.lastError)
                    }
                    var succeeded = 0
                    var lastError: FileOpError?
                    for spec in itemSpecs {
                        let res = NetworkService.deleteSFTP(
                            config: cfg,
                            remotePath: spec.path,
                            isDirectory: spec.isDirectory,
                            isSymlink: spec.isSymlink,
                            password: pwd,
                            tailscaleRoute: tailscaleRoute
                        )
                        switch res {
                        case .success: succeeded += 1
                        case .failure(let err): lastError = err
                        }
                    }
                    return (succeeded, lastError)
                }
                if let err = resSummary.lastError {
                    self.state.setStatus(
                        resSummary.succeeded > 0
                            ? "已删除 \(resSummary.succeeded)/\(itemSpecs.count) 项，部分失败：\(err.message)"
                            : err.message,
                        severity: .error
                    )
                } else {
                    self.state.setStatus(
                        itemSpecs.count == 1 ? "已删除远程项目：\(itemSpecs[0].name)" : "已删除 \(resSummary.succeeded) 个远程项目",
                        severity: .success
                    )
                }
                if resSummary.succeeded > 0 {
                    self.reloadPane(pid)
                }
            }
        }
    }

    // MARK: - 上下文菜单分派

    private func buildContextMenu(for entries: [FileEntry], paneID: UUID) -> NSMenu {
        contextMenuTarget = (paneID, entries)
        let tab = state.activeTab
        let pane = tab?.panes.first(where: { $0.id == paneID })
        let hasOther = tab?.isMultiPane == true
        let targetDir = pane.map { activeTargetDirectory(for: $0) }
        let canCompareOtherPane =
            entries.count == 1
            && entries.first.flatMap { resolveOtherPaneCompareTarget(for: $0, fromPaneID: paneID) } != nil
        let remoteServerKind = pane?.activeServerID.flatMap { resolveServerConfig(id: $0)?.kind }
        let supportsRemoteSSH = remoteServerKind == .sftp || remoteServerKind == .ssh
        return contextMenuHelper.buildMenu(
            for: entries,
            directory: targetDir,
            hasClipboard: state.clipboardService.hasPasteableContent,
            hasOtherPane: hasOther,
            canCompareWithOtherPane: canCompareOtherPane,
            isRemoteDirectory: pane?.activeServerID != nil,
            isCloudDirectory: pane?.activeCloudAccountID != nil,
            isArchiveDirectory: pane?.isBrowsingArchive == true,
            supportsRemoteSSH: supportsRemoteSSH,
            pane: pane,
            remoteServerKind: remoteServerKind
        )
    }

    private func handleContextAction(_ action: FileContextMenu.ContextAction) {
        let targetCtx = contextMenuTarget
        contextMenuTarget = nil
        if let targetPaneID = targetCtx?.paneID {
            state.setActivePane(id: targetPaneID)
        }
        guard let pid = targetCtx?.paneID ?? state.activePane?.id else { return }
        let sel = (targetCtx?.entries.isEmpty == false) ? (targetCtx?.entries ?? []) : activeSelection
        switch action {
        case .open:
            openSelectedEntries(inPane: pid, entries: sel)
        case .showPackageContents:
            showPackageContents(for: sel.first)
        case .showOriginal:
            showOriginal(for: sel.first)
        case .installToApplications:
            installPackages(at: sel.map(\.url))
        case .uninstallApp:
            uninstallApps(entries: sel, mode: .moveToTrash, targetPaneID: pid)
        case .openWithApp(let appURL):
            openEntries(sel, inPane: pid, withApplicationAt: appURL)
        case .openWithOther:
            openSelectedWithOtherApp(entries: sel, inPane: pid)
        case .openInNewTab:
            if let first = sel.first {
                let tab = state.addTab(url: first.url)
                if let firstPaneID = tab.panes.first?.id,
                    let parsed = CloudLocationURL.parse(first.url)
                {
                    loadCloudDirectory(
                        paneID: firstPaneID,
                        accountID: parsed.accountID,
                        folderID: parsed.remoteID,
                        folderName: first.name,
                        recordHistory: false
                    )
                } else {
                    reloadAllVisiblePanes()
                }
                syncTabBar(); syncWorkspace(); syncToolbarAndStatus()
            }
        case .openInNewPaneTab:
            if let first = sel.first {
                let targetPaneID = pid ?? state.activePane?.id
                if let targetPaneID {
                    state.setActivePane(id: targetPaneID)
                    if state.addPaneTab(inPane: targetPaneID, url: first.url, activate: true) != nil {
                        if let parsed = CloudLocationURL.parse(first.url) {
                            loadCloudDirectory(
                                paneID: targetPaneID,
                                accountID: parsed.accountID,
                                folderID: parsed.remoteID,
                                folderName: first.name,
                                recordHistory: false
                            )
                        } else {
                            reloadPane(targetPaneID)
                        }
                        syncTabBar(); syncWorkspace(); syncToolbarAndStatus()
                    }
                }
            }
        case .openInTerminal:
            if let dir = sel.first?.isDirectory == true ? sel.first?.url : state.activePane?.currentURL {
                openInTerminal(dir)
            }
        case .openInEmbeddedTerminal:
            if let dir = sel.first?.isDirectory == true ? sel.first?.url : state.activePane?.currentURL {
                openEmbeddedTerminal(in: dir, toggleIfAlreadyActive: false)
            }
        case .openInExternalTerminal:
            if let dir = sel.first?.isDirectory == true ? sel.first?.url : state.activePane?.currentURL {
                openExternalTerminal(in: dir)
            }
        case .openInEditor:
            openActiveOrSelectionInEditor(entries: sel, inPane: pid)
        case .compareSelectedFiles:
            compareSelectedFiles(sel)
        case .compareWithOtherPane:
            compareWithOtherPane(from: pid, selection: sel)
        case .runQuickLaunch(let id):
            runQuickLaunch(id: id)
        case .quickLook: toggleQuickLookPanel()
        case .rename: renameSelected()
        case .batchRename: showBatchRename(entries: sel)
        case .copy: copySelected()
        case .cut: cutSelected()
        case .paste: pasteHere()
        case .copyTo: copySelectedWithPanel()
        case .moveTo: moveSelectedWithPanel()
        case .copyToOtherPane: transferToOtherPane(from: pid, isMove: false)
        case .moveToOtherPane: transferToOtherPane(from: pid, isMove: true)
        case .duplicate: duplicateSelected()
        case .makeAlias:
            if let f = sel.first {
                switch FileService.makeAlias(f) {
                case .success(let created):
                    state.undoService.record(.createdCopies([created], label: "制作替身 \(created.lastPathComponent)"))
                    state.setStatus("已创建替身：\(created.lastPathComponent)", severity: .success)
                    refresh()
                case .failure(let err):
                    state.setStatus(err.message, severity: .error)
                }
            }
        case .makeSymlink:
            if let f = sel.first {
                switch FileService.makeSymbolicLink(f) {
                case .success(let created):
                    state.undoService.record(.createdCopies([created], label: "制作符号链接 \(created.lastPathComponent)"))
                    state.setStatus("已创建符号链接：\(created.lastPathComponent)", severity: .success)
                    refresh()
                case .failure(let err):
                    state.setStatus(err.message, severity: .error)
                }
            }
        case .makeHardlink:
            if let f = sel.first {
                switch FileService.makeHardLink(f) {
                case .success(let created):
                    state.undoService.record(.createdCopies([created], label: "制作硬链接 \(created.lastPathComponent)"))
                    state.setStatus("已创建硬链接：\(created.lastPathComponent)", severity: .success)
                    refresh()
                case .failure(let err):
                    state.setStatus(err.message, severity: .error)
                }
            }
        case .toggleExecutable:
            if let f = sel.first {
                switch FileService.toggleExecutable(f) {
                case .success(let isExec):
                    state.setStatus(isExec ? "已赋予可执行权限 (+x)" : "已移除可执行权限", severity: .success)
                    refresh()
                case .failure(let err): state.setStatus(err.message, severity: .error)
                }
            }
        case .touchDate:
            if case .success = FileService.touchModificationDate(sel) {
                state.setStatus("已更新修改时间", severity: .success)
                refresh()
            }
        case .newFolder: newFolder()
        case .newFile: newFile()
        case .newFileFromTemplate(let id): newFileFromTemplate(id: id)
        case .newFolderWithSelection: newFolderWithSelection()
        case .addToStash:
            recordStashUserInteraction()
            state.addToStash(sel)
        case .mergeFolders:
            mergeSelectedFolders(sel)
        case .flattenFolders:
            flattenSelectedFolders(sel)
        case .setTag(let tag): applyTag(tag, to: sel)
        case .editTags: showTagEditorPopover(for: sel)
        case .chooseFolderSymbol: showFolderSymbolPicker(for: sel)
        case .setFolderColor(let hex): applyFolderColor(hex, to: sel)
        case .resetFolderAppearance: resetFolderAppearance(for: sel)
        case .invertSelection: invertSelection()
        case .imageTransform(let tr): transformSelectedImages(tr)
        case .convertImages: showConvertImages(entries: sel)
        case .compress: compressEntries(sel)
        case .compressWithOptions: compressWithOptions()
        case .browseArchive:
            if let f = sel.first, !f.isRemote, f.url.isFileURL {
                browseArchive(for: f.url, inPane: pid)
            }
        case .openArchiveWithSystem:
            if let f = sel.first, f.url.isFileURL {
                NSWorkspace.shared.open(f.url)
            }
        case .extract: extractSelected()
        case .extractToFolder: extractToFolder()
        case .archiveExtractSelectedHere:
            extractActiveArchiveSelection(entries: sel, destinationMode: .alongsideArchive, paneID: pid)
        case .archiveExtractToOtherPane:
            extractActiveArchiveSelection(entries: sel, destinationMode: .otherPane, paneID: pid)
        case .archiveExtractToFolder:
            extractActiveArchiveSelection(entries: sel, destinationMode: .chooseFolder, paneID: pid)
        case .archiveCopyInternalPath:
            let paths = sel.map { entry -> String in
                if let parsed = ArchiveLocationURL.parse(entry.url), !parsed.internalPath.isEmpty {
                    return parsed.internalPath
                }
                return entry.name
            }
            let text = paths.joined(separator: "\n")
            if !text.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                state.setStatus("已复制归档内路径", severity: .success)
            }
        case .calculateHash:
            if let f = sel.first { showHashWindow(for: f) }
        case .copyPath(let style):
            let text = FileService.copyPathString(for: sel, style: style)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            state.setStatus("已复制路径", severity: .success)
        case .revealInFinder:
            DefaultFileManagerService.shared.revealInFinder(sel.map(\.url))
        case .openEnclosingFolder:
            if let entry = sel.first {
                openEnclosingFolder(for: entry, in: pid)
            }
        case .share:
            let anchor = workspaceGrid.activePaneView(for: state.activeTab)?.browserView
            shareEntries(sel, from: anchor)
        case .quickAction(let descriptor):
            runQuickAction(descriptor, on: sel)
        case .refreshQuickActions:
            QuickActionsService.shared.refreshExternalActionsAsync(force: true)
        case .showInfo: showInfoDialog()
        case .putBack: putBackSelectedTrashItems(entries: sel)
        case .moveToTrash: moveToTrash(entries: sel)
        case .deleteDirectly: deleteDirectly(entries: sel)
        case .emptyTrash: emptyTrash()
        case .refresh: refresh()
        case .addBookmark:
            if let dir = state.activePane?.currentURL { state.addBookmark(url: dir) }
        case .editFolderNote:
            showFolderNotePopoverForActivePane()
        case .sortBy(let key): sortBy(key)
        case .setSortAscending(let asc): setSortAscending(asc)
        case .setGroupBy(let grp): setGroupBy(grp)
        case .setFolderPlacement(let fp): setFolderPlacement(fp)
        case .toggleRememberFolderSort: toggleRememberFolderSort()
        case .saveCurrentSortAsDefault: saveCurrentSortAsDefault()
        case .resetFolderSortToDefault: resetFolderSortToDefault()
        case .showViewOptions: toggleViewOptionsPanel()
        case .toggleDualPane: cyclePaneLayout()
        case .detachPaneToTab:
            state.detachPaneToNewTab(id: pid, activate: true)
            restoreActivePaneFirstResponder()
        case .detachPaneToNewWindow:
            if let extracted = state.extractPane(id: pid) {
                _ = GotooWindowManager.shared.createWindow(
                    withExtractedTab: extracted,
                    sourceFrame: window?.frame,
                    parent: state.sharedParent ?? state
                )
            }
        case .closePane:
            _ = closePane(id: pid)
        case .aiOrganizeFolder: promptAIOrganizeActiveFolder()
        case .tidyDownloads: tidyDownloads()
        case .aiFindSimilar: findSimilarForSelection()
        case .aiDedupeStudio: showDedupeStudio()
        case .aiSemanticRename: showBatchRename(entries: sel.isEmpty ? state.activePane?.entries : sel)
        case .aiIndexFolder:
            if let dir = state.activePane?.currentURL {
                state.aiCoordinator.scheduleBackgroundIndex(for: dir, settings: state.settings.ai, force: true)
                state.setStatus("正在后台更新 \(dir.lastPathComponent) 多模态语义索引…", severity: .info)
            }
        case .setAIPathPermission(let folderURL, let permission):
            applyAIPathPermission(permission, for: folderURL)
        case .openAIPathPermissionPrefs:
            showPreferences(
                page: .ai,
                scrollToSection: GotooL10n.text("prefs.section.ai.pathPermissions", defaultValue: "Per-Path AI Permissions")
            )
        case .remoteDownload: downloadRemoteEntry(entries: sel)
        case .remoteUpload: uploadToRemoteDirectory()
        case .remoteNewFolder: newFolder()
        case .remoteRename: renameRemoteEntry()
        case .remoteDelete: deleteRemoteEntry(entries: sel)
        case .remoteChangePermissions:
            guard !sel.isEmpty else { return }
            showInfoDialog(forEntries: sel, focusPermissions: true)
        case .remoteCreateSymlink:
            createRemoteSymlink(entries: sel, paneID: pid)
        case .remoteCompress(let format):
            compressRemoteEntries(sel, format: format, paneID: pid)
        case .remoteExtract:
            extractRemoteEntry(sel.first, paneID: pid)
        case .cloudDownloadNow: downloadCloudEntriesNow(sel, paneID: pid)
        case .cloudRemoveDownload: evictCloudEntries(sel, paneID: pid)
        case .cloudUpload: uploadToCloudDirectory(paneID: pid)
        case .cloudNewFolder: newFolder()
        case .cloudDuplicate:
            if let pane = state.activeTab?.panes.first(where: { $0.id == pid }),
                let cloudID = pane.activeCloudAccountID,
                let account = state.cloudAccount(id: cloudID)
            {
                let folderID = pane.cloudFolderID ?? account.rootFolderID
                copyCloudEntries(sel, toAccount: account, folderID: folderID, paneID: pid, appendCopySuffix: true)
            }
        case .cloudRename: renameSelected()
        case .cloudTrash: moveToTrash(entries: sel)
        case .cloudDelete: deleteDirectly(entries: sel)
        }
    }

    internal func applyAIPathPermission(_ permission: AIPathPermission?, for folderURL: URL) {
        let normalizedPath = AISettings.normalizedPermissionPath(folderURL.path)
        state.updateSettings { s in
            if let permission {
                s.ai.setPathPermission(permission, forPath: normalizedPath)
            } else {
                s.ai.removePathPermission(forPath: normalizedPath)
            }
            s.ai.providerPreference = PreferencesWindowController.sanitizedAIProviderPreference(
                s.ai.providerPreference,
                for: s.ai.privacyMode,
                hasCloudPathRules: s.ai.hasAllowCloudPathRules
            )
        }
        let statusMessage = AIPathPermissionFormatter.statusMessage(
            for: folderURL,
            settings: state.settings.ai
        )
        state.setStatus(statusMessage, severity: .info)
    }

    internal func activeRemoteSSHTargetForTerminal(override: URL? = nil) -> (config: ServerConnectionConfig, remotePath: String)? {
        if let override {
            guard let parsed = RemoteLocationURL.parse(override),
                let cfg = resolveServerConfig(id: parsed.serverID),
                cfg.kind == .sftp || cfg.kind == .ssh
            else {
                return nil
            }
            return (cfg, parsed.remotePath)
        }
        guard let pane = state.activePane,
            pane.activeCloudAccountID == nil,
            let srvID = pane.activeServerID,
            let cfg = resolveServerConfig(id: srvID),
            cfg.kind == .sftp || cfg.kind == .ssh
        else {
            return nil
        }
        return (cfg, pane.remotePath ?? cfg.basePath)
    }

    private func activeLocalDirectoryForTerminal(override: URL? = nil) -> URL? {
        if let override {
            guard override.isFileURL else { return nil }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: override.path, isDirectory: &isDir), !isDir.boolValue {
                return override.deletingLastPathComponent().standardizedFileURL
            }
            return override.standardizedFileURL
        }
        guard let pane = state.activePane,
            pane.activeCloudAccountID == nil,
            pane.activeServerID == nil,
            pane.currentURL.isFileURL
        else {
            return nil
        }
        return pane.currentURL.standardizedFileURL
    }

    private func updateEmbeddedTerminalDirectoryIfNeeded(pane: PaneState?) {
        guard let pane,
            pane.activeCloudAccountID == nil,
            pane.activeServerID == nil,
            pane.currentURL.isFileURL
        else {
            return
        }
        terminalPanel.updateActiveFolder(pane.currentURL, autoFollow: state.settings.embeddedTerminalFollowFolder)
    }

    private func handleRightPanelModeChanged(_ mode: RightPanelMode) {
        rightPanelAutoOpenedFromFileSelection = false
        rightPanelMode = mode
        if mode == .terminal {
            state.markSSHAlertsSeen()
            let dir = activeLocalDirectoryForTerminal(override: nil) ?? FileManager.default.homeDirectoryForCurrentUser
            if !terminalPanel.isSessionRunning {
                terminalPanel.activate(
                    for: dir,
                    shell: state.settings.embeddedTerminalShell,
                    fontSize: CGFloat(state.settings.embeddedTerminalFontSize),
                    fontFamily: state.settings.terminalFontFamily,
                    forceChangeDirectory: false
                )
            } else {
                terminalPanel.updateActiveFolder(dir, autoFollow: state.settings.embeddedTerminalFollowFolder)
            }
            terminalPanel.focusTerminal()
        } else if mode == .plugin {
            state.markPluginRemindersSeen()
            if let activeID = rightPanelContainer.activePluginID,
                state.settings.pluginSystem.activeRightPanelPluginID != activeID
            {
                state.updateSettings { $0.pluginSystem.activeRightPanelPluginID = activeID }
            }
            if previewVisible {
                rightPanelContainer.activePluginWebViewHost?.focusWebView()
            }
        } else if mode == .preview {
            restoreFocusFromHiddenRightPanelIfNeeded(onlyIfInTerminal: false)
        }
        syncPreviewPanel()
        syncToolbarAndStatus()
    }

    public func invokeTerminalInCurrentFolder(targetDirectory: URL? = nil, toggleIfAlreadyActive: Bool = true) {
        switch state.settings.terminalLaunchMode {
        case .embedded:
            openEmbeddedTerminal(in: targetDirectory, toggleIfAlreadyActive: toggleIfAlreadyActive)
        case .externalApp, .customCommand:
            if let remoteTarget = activeRemoteSSHTargetForTerminal(override: targetDirectory) {
                launchExternalSSH(target: .savedServer(remoteTarget.config), initialRemotePath: remoteTarget.remotePath)
                return
            }
            guard let dir = activeLocalDirectoryForTerminal(override: targetDirectory) else {
                state.setStatus("仅支持在本地文件夹中调用外部终端", severity: .info)
                return
            }
            switch TerminalService.launchExternal(at: dir, settings: state.settings) {
            case .success(let msg):
                state.setStatus(msg, severity: .success)
            case .failure(let err):
                state.setStatus(err.message, severity: .error)
            }
        }
    }

    public func openEmbeddedTerminal(in directory: URL? = nil, toggleIfAlreadyActive: Bool = false) {
        if let remoteTarget = activeRemoteSSHTargetForTerminal(override: directory) {
            if directory == nil && toggleIfAlreadyActive && previewVisible && rightPanelMode == .terminal {
                setRightPanelVisible(false)
                return
            }
            openEmbeddedSSHSession(target: .savedServer(remoteTarget.config), initialRemotePath: remoteTarget.remotePath)
            return
        }

        let resolvedDir: URL
        if let local = activeLocalDirectoryForTerminal(override: directory) {
            resolvedDir = local
        } else {
            resolvedDir = FileManager.default.homeDirectoryForCurrentUser
            if directory != nil || state.activePane?.currentURL.isFileURL == false || state.activePane?.activeCloudAccountID != nil
                || state.activePane?.activeServerID != nil
            {
                state.setStatus("云端/远程目录暂不支持本地终端，已打开主目录终端", severity: .info)
            }
        }

        if toggleIfAlreadyActive && previewVisible && rightPanelMode == .terminal {
            if directory == nil {
                setRightPanelVisible(false)
                return
            }
            if terminalPanel.isSessionRunning,
                let curPath = terminalPanel.currentDirectoryPath,
                URL(fileURLWithPath: curPath).resolvingSymlinksInPath().path == resolvedDir.resolvingSymlinksInPath().path
            {
                setRightPanelVisible(false)
                return
            }
        }

        rightPanelAutoOpenedFromFileSelection = false
        rightPanelMode = .terminal
        state.markSSHAlertsSeen()
        rightPanelContainer.setMode(.terminal, notify: false)
        setRightPanelVisible(true, preferredMinWidth: 340)
        terminalPanel.activate(
            for: resolvedDir,
            shell: state.settings.embeddedTerminalShell,
            fontSize: CGFloat(state.settings.embeddedTerminalFontSize),
            fontFamily: state.settings.terminalFontFamily,
            forceChangeDirectory: true
        )
        terminalPanel.focusTerminal()
    }

    public var canCloseEmbeddedTerminalTab: Bool {
        previewVisible && rightPanelMode == .terminal && terminalPanel.activeSessionCount >= 1
    }

    public func closeCurrentEmbeddedTerminalTab() {
        guard canCloseEmbeddedTerminalTab else { return }
        if terminalPanel.activeSessionCount > 1 {
            terminalPanel.closeActiveSession()
            terminalPanel.focusTerminal()
        } else {
            terminalPanel.terminateSession()
            setRightPanelVisible(false)
        }
    }

    public func openNewEmbeddedTerminalTab() {
        let dir = activeLocalDirectoryForTerminal(override: nil) ?? FileManager.default.homeDirectoryForCurrentUser
        rightPanelAutoOpenedFromFileSelection = false
        rightPanelMode = .terminal
        state.markSSHAlertsSeen()
        rightPanelContainer.setMode(.terminal, notify: false)
        setRightPanelVisible(true, preferredMinWidth: 340)
        terminalPanel.applyFont(familyName: state.settings.terminalFontFamily, size: CGFloat(state.settings.embeddedTerminalFontSize))
        terminalPanel.openNewLocalSession(in: dir, shell: state.settings.embeddedTerminalShell)
        terminalPanel.focusTerminal()
    }

    @discardableResult
    public func openEmbeddedSSHSession(
        target: SSHLaunchTarget,
        initialRemotePath: String? = nil,
        forceRemoteSSH: Bool = false
    ) -> Bool {
        if let hook = embeddedSSHLauncherOverrideForTesting {
            return hook(target, initialRemotePath)
        }
        let localIdentity = LocalHostIdentity.current(tailscale: state.tailscaleStatus)
        if !forceRemoteSSH, case .local(let reason) = localIdentity.classify(target: target) {
            let dir: URL
            if let initialRemotePath, !initialRemotePath.isEmpty, initialRemotePath != "~", initialRemotePath != "~/" {
                let expanded = (initialRemotePath as NSString).expandingTildeInPath
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
                    dir = URL(fileURLWithPath: expanded)
                } else {
                    dir = FileManager.default.homeDirectoryForCurrentUser
                }
            } else {
                dir = FileManager.default.homeDirectoryForCurrentUser
            }
            openEmbeddedTerminal(in: dir, toggleIfAlreadyActive: false)
            state.setStatus("「\(target.displayName)」为本机地址（\(reason.displayDescription)），已打开本地终端", severity: .info)
            return true
        }

        let wasRightVisible = previewVisible
        let previousRightMode = rightPanelMode
        let hadSessionsBefore = terminalPanel.activeSessionCount > 0

        rightPanelAutoOpenedFromFileSelection = false
        rightPanelMode = .terminal
        rightPanelContainer.setMode(.terminal, notify: false)
        setRightPanelVisible(true, preferredMinWidth: 360)
        terminalPanel.applyFont(familyName: state.settings.terminalFontFamily, size: CGFloat(state.settings.embeddedTerminalFontSize))
        let started = terminalPanel.openSSHSession(target: target, initialRemotePath: initialRemotePath)
        if started {
            state.markSSHAlertsSeen()
            terminalPanel.focusTerminal()
            state.setStatus("已连接 SSH 会话：\(target.displayName)", severity: .info, category: .remoteServer)
        } else if !hadSessionsBefore && terminalPanel.activeSessionCount == 0 {
            rightPanelMode = previousRightMode
            rightPanelContainer.setMode(previousRightMode, notify: false)
            if !wasRightVisible {
                setRightPanelVisible(false)
            } else {
                syncPreviewPanel()
                syncToolbarAndStatus()
            }
        }
        return started
    }

    public func launchExternalSSH(target: SSHLaunchTarget, initialRemotePath: String? = nil, forceAppPath: String? = nil) {
        let preferredUser = state.settings.sshPreferredUsernames[target.hostKey] ?? state.settings.sshDefaultUsername
        let dialRoute = TailscaleService.resolveDialRoute(forHost: target.effectiveHost, snapshot: state.tailscaleStatus)
        switch SSHConnectionService.buildLaunchSpec(
            for: target,
            initialRemotePath: initialRemotePath,
            tailscaleCLIPath: state.settings.customTailscaleCLIPath.isEmpty ? nil : state.settings.customTailscaleCLIPath,
            fallbackUsername: preferredUser,
            tailscaleDialRoute: dialRoute,
            promptOnUnknownHostKey: state.settings.sshPromptOnUnknownHostKey
        ) {
        case .success(let spec):
            SSHConnectionService.recordLaunchTranscript(spec: spec)
            launchExternalSSH(spec: spec, forceAppPath: forceAppPath)
        case .failure(let err):
            state.setStatus(err.message, severity: .error)
        }
    }

    public func launchExternalSSH(spec: SSHProcessSpec, forceAppPath: String? = nil) {
        if let hook = externalSSHLauncherOverrideForTesting {
            switch hook(spec, forceAppPath) {
            case .success(let msg):
                state.setStatus(msg, severity: .success)
            case .failure(let err):
                state.setStatus(err.message, severity: .error)
            }
            return
        }
        switch TerminalService.launchExternalSSH(spec: spec, settings: state.settings, forceAppPath: forceAppPath) {
        case .success(let msg):
            state.setStatus(msg, severity: .success)
        case .failure(let err):
            state.setStatus(err.message, severity: .error)
        }
    }

    public func openSFTPFromSSH(config: ServerConnectionConfig) {
        guard let pid = state.activePane?.id else { return }
        var sftpConfig = config
        sftpConfig.kind = .sftp
        if state.settings.savedServers.contains(where: { $0.id == sftpConfig.id }) == false {
            transientRemoteServers[sftpConfig.id] = sftpConfig
        }
        loadRemoteDirectory(config: sftpConfig, path: sftpConfig.basePath.isEmpty ? "/" : sftpConfig.basePath, into: pid)
    }

    public func refreshTailscaleServers() {
        state.refreshTailscaleAndSSHAsync(force: true)
        state.setStatus("正在刷新 Tailscale 与 SSH 主机状态…", severity: .info)
    }

    public func showSSHQuickConnectDialog() {
        sshQuickConnectWindow?.close()
        let ctrl = SSHQuickConnectWindowController()
        ctrl.onConnectEmbedded = { [weak self] target, remotePath in
            self?.openEmbeddedSSHSession(target: target, initialRemotePath: remotePath)
        }
        ctrl.onConnectExternal = { [weak self] spec in
            self?.launchExternalSSH(spec: spec)
        }
        sshQuickConnectWindow = ctrl
        positionDockedWindow(ctrl.window)
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
    }

    public func toggleRightTerminal() {
        if previewVisible && rightPanelMode == .terminal {
            setRightPanelVisible(false)
        } else {
            openEmbeddedTerminal(in: nil, toggleIfAlreadyActive: false)
        }
    }

    public func openExternalTerminal(in directory: URL? = nil, appPath: String? = nil) {
        if let remoteTarget = activeRemoteSSHTargetForTerminal(override: directory) {
            launchExternalSSH(
                target: .savedServer(remoteTarget.config),
                initialRemotePath: remoteTarget.remotePath,
                forceAppPath: appPath
            )
            return
        }
        guard let dir = activeLocalDirectoryForTerminal(override: directory) else {
            state.setStatus("仅支持在本地文件夹中调用外部终端", severity: .info)
            return
        }
        switch TerminalService.launchExternal(at: dir, settings: state.settings, forceAppPath: appPath) {
        case .success(let msg):
            state.setStatus(msg, severity: .success)
        case .failure(let err):
            state.setStatus(err.message, severity: .error)
        }
    }

    public func browseCustomTerminalApp() {
        let panel = NSOpenPanel()
        panel.title = "选择自定义终端应用"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let url = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            self.state.updateSettings {
                $0.customTerminalApp = url.path
                $0.terminalLaunchMode = .externalApp
            }
            self.state.notifyTerminalSettingsChanged()
            self.state.setStatus("已将默认终端设为：\(TerminalService.displayNameForApp(at: url.path))", severity: .success)
        }
    }

    private func openInTerminal(_ url: URL) {
        invokeTerminalInCurrentFolder(targetDirectory: url, toggleIfAlreadyActive: false)
    }

    public func openActiveOrSelectionInEditor(entries overrideEntries: [FileEntry]? = nil, inPane paneID: UUID? = nil) {
        guard let pane = paneID.flatMap({ id in state.activeTab?.panes.first(where: { $0.id == id }) }) ?? state.activePane else {
            return
        }
        if pane.activeCloudAccountID != nil || pane.activeServerID != nil {
            let selectedFiles = (overrideEntries ?? activeSelection).filter { !$0.isEffectiveFolder }
            guard !selectedFiles.isEmpty else {
                state.setStatus(
                    GotooL10n.text(
                        "editor.selectRemoteOrCloudFile",
                        defaultValue: "Select a remote or cloud file to open in the editor"
                    ),
                    severity: .info
                )
                return
            }
            let editorURL = resolvedDefaultEditorAppURL()
            for entry in selectedFiles {
                openEntry(entry, inPane: pane.id, preferredApplicationURL: editorURL)
            }
            return
        }
        guard pane.currentURL.isFileURL else {
            state.setStatus("仅支持在编辑器中打开本地目录或文件", severity: .info)
            return
        }
        let localSel = (overrideEntries ?? activeSelection).filter { !$0.isRemote && $0.url.isFileURL }.map(\.url)
        let targets = localSel.isEmpty ? [pane.currentURL] : localSel
        _ = QuickLaunchService.openInEditor(urls: targets, configuredPath: state.settings.customEditorApp)
        state.setStatus("已在编辑器中打开 \(targets.count) 项", severity: .success)
    }

    internal func resolveOtherPaneCompareTarget(for entry: FileEntry, fromPaneID paneID: UUID) -> URL? {
        guard !entry.isRemote, !entry.isArchiveMember, !entry.isEffectiveFolder, entry.url.isFileURL else {
            return nil
        }
        guard let tab = state.activeTab, tab.isMultiPane else { return nil }
        let panes = tab.visiblePanes
        guard panes.count >= 2, let srcIdx = panes.firstIndex(where: { $0.id == paneID }) else { return nil }
        let other = panes[(srcIdx + 1) % panes.count]
        guard other.activeServerID == nil,
            other.activeCloudAccountID == nil,
            !other.isBrowsingArchive,
            other.currentURL.isFileURL
        else {
            return nil
        }

        let sourceStd = entry.url.standardizedFileURL
        if let sameName = other.entries.first(where: {
            $0.name == entry.name && !$0.isRemote && !$0.isArchiveMember && !$0.isEffectiveFolder && $0.url.isFileURL
        }), sameName.url.standardizedFileURL != sourceStd {
            return sameName.url
        }

        let otherSel = other.selectedEntries
        if otherSel.count == 1,
            let candidate = otherSel.first,
            !candidate.isRemote,
            !candidate.isArchiveMember,
            !candidate.isEffectiveFolder,
            candidate.url.isFileURL,
            candidate.url.standardizedFileURL != sourceStd
        {
            return candidate.url
        }

        return nil
    }

    private func compareSelectedFiles(_ selection: [FileEntry]) {
        let localFiles = selection.filter {
            !$0.isRemote && !$0.isArchiveMember && !$0.isEffectiveFolder && $0.url.isFileURL
        }
        guard localFiles.count == 2 else {
            state.setStatus(
                GotooL10n.text("diffTool.status.selectTwoFiles", defaultValue: "Select two local files to compare"),
                severity: .info
            )
            return
        }
        launchExternalDiff(left: localFiles[0].url, right: localFiles[1].url)
    }

    private func compareWithOtherPane(from paneID: UUID, selection: [FileEntry]) {
        guard selection.count == 1,
            let source = selection.first,
            let targetURL = resolveOtherPaneCompareTarget(for: source, fromPaneID: paneID)
        else {
            state.setStatus(
                GotooL10n.text("diffTool.status.noOtherPaneMatch", defaultValue: "No matching or selected local file found in the other pane"),
                severity: .info
            )
            return
        }
        launchExternalDiff(left: source.url, right: targetURL)
    }

    private func launchExternalDiff(left: URL, right: URL) {
        let settings = state.settings
        switch DiffToolService.launch(
            left: left,
            right: right,
            configuredTool: settings.diffToolPreset,
            customCommand: settings.customDiffToolCommand
        ) {
        case .success(let toolName):
            state.setStatus(
                String(
                    format: GotooL10n.text("diffTool.status.launched", defaultValue: "Opened comparison in %@"),
                    toolName
                ),
                severity: .success
            )
        case .failure(.notConfiguredOrInstalled):
            DiffToolService.presentMissingToolAlert(window: window) { [weak self] in
                self?.showPreferences(page: .general)
            }
        case .failure(let error):
            state.setStatus(error.localizedDescription, severity: .error)
        }
    }

    public func newFileFromTemplate(id: UUID) {
        guard let pane = state.activePane,
            pane.activeCloudAccountID == nil,
            pane.activeServerID == nil,
            pane.currentURL.isFileURL
        else {
            state.setStatus("云端/远程目录暂不支持模板创建文件", severity: .info)
            return
        }
        guard let template = state.settings.newFileTemplates.first(where: { $0.id == id }) else { return }
        let dir = activeTargetDirectory(for: pane)
        switch FileService.createFileFromTemplate(template, in: dir) {
        case .success(let created):
            state.undoService.record(.createdCopies([created], label: "新建文件 \(created.lastPathComponent)"))
            state.setStatus("已由模板「\(template.name)」创建：\(created.lastPathComponent)", severity: .success)
            reloadAndSelect(urls: [created], inPane: pane.id, directory: dir)
        case .failure(let err):
            state.setStatus(err.message, severity: .error)
        }
    }

    public func runQuickLaunch(id: UUID) {
        guard let pane = state.activePane,
            pane.activeCloudAccountID == nil,
            pane.activeServerID == nil,
            pane.currentURL.isFileURL
        else {
            state.setStatus("快捷启动仅支持本地工作区上下文", severity: .info)
            return
        }
        guard let item = state.settings.quickLaunchItems.first(where: { $0.id == id }) else { return }
        switch QuickLaunchService.launch(item, folder: pane.currentURL, selection: activeSelection, stash: state.stashEntries) {
        case .success(let msg):
            state.setStatus(msg, severity: .success)
        case .failure(let err):
            state.setStatus(err.message, severity: .error)
        }
    }

    private func openSelectedWithOtherApp(entries overrideEntries: [FileEntry]? = nil, inPane paneID: UUID? = nil) {
        let targetEntries = (overrideEntries ?? activeSelection).filter { !$0.isEffectiveFolder }
        guard !targetEntries.isEmpty, let pid = paneID ?? state.activePane?.id else { return }
        let panel = NSOpenPanel()
        panel.title = "选择打开方式应用"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let appURL = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            self.openEntries(targetEntries, inPane: pid, withApplicationAt: appURL)
        }
    }

    private func copySelectedWithPanel() {
        let sel = activeSelection
        guard !sel.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "选择复制目标文件夹"
        panel.prompt = "复制到此处"
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let dest = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            self.enqueueTransferWithConflictCheck(entries: sel, isMove: false, destination: dest)
        }
    }

    public override func validRequestor(
        forSendType sendType: NSPasteboard.PasteboardType?,
        returnType: NSPasteboard.PasteboardType?
    ) -> Any? {
        if returnType == nil,
            let sendType,
            (sendType == .fileURL || sendType == .string),
            !QuickActionsService.localMaterializedURLs(from: activeSelection).isEmpty
        {
            return self
        }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    public func shareSelected(from anchorView: NSView? = nil) {
        shareEntries(activeSelection, from: anchorView)
    }

    public func shareEntries(_ entries: [FileEntry], from anchorView: NSView? = nil) {
        let localURLs = QuickActionsService.localMaterializedURLs(from: entries)
        guard !localURLs.isEmpty else {
            state.setStatus(
                GotooL10n.text(
                    "status.share.noLocalSelection",
                    defaultValue: "Select local files or folders to share."
                ),
                severity: .info
            )
            return
        }
        guard
            let anchor = anchorView
                ?? workspaceGrid.activePaneView(for: state.activeTab)?.browserView
                ?? window?.contentView
        else { return }
        let picker = NSSharingServicePicker(items: localURLs)
        let rect = NSRect(x: anchor.bounds.midX - 1, y: anchor.bounds.midY - 1, width: 2, height: 2)
        picker.show(relativeTo: rect, of: anchor, preferredEdge: .minY)
    }

    public func showQuickActionsBar(anchorRect: NSRect? = nil, paneID: UUID? = nil) {
        if let paneID, state.activePane?.id != paneID {
            state.setActivePane(id: paneID)
        }
        let entries = activeSelection
        let localEntries = entries.filter { QuickActionsService.isLocalMaterializedEntry($0) }
        guard !localEntries.isEmpty else {
            state.setStatus(
                GotooL10n.text(
                    "quickActions.error.noLocalFiles",
                    defaultValue: "No local files selected."
                ),
                severity: .info
            )
            return
        }

        QuickActionsService.shared.refreshExternalActionsAsync()
        let serviceActions = contextMenuHelper.quickActionsProvider(localEntries)
        let resolved = QuickActionsCatalog.resolvePinnedActions(
            pinnedIDs: state.settings.pinnedQuickActionIDs,
            for: entries,
            directory: state.activePane?.currentURL,
            serviceActions: serviceActions
        )
        guard !resolved.isEmpty else {
            state.setStatus(
                GotooL10n.text(
                    "contextMenu.quickActionsNone",
                    defaultValue: "No Quick Actions Available"
                ),
                severity: .info
            )
            return
        }

        if let activePaneID = state.activePane?.id {
            contextMenuTarget = (activePaneID, entries)
        }

        let effectiveAnchor: NSRect
        if let anchorRect, !anchorRect.isEmpty {
            effectiveAnchor = anchorRect
        } else if let selectedRect = workspaceGrid.activePaneView(for: state.activeTab)?.browserView.selectedItemScreenRect() {
            effectiveAnchor = selectedRect
        } else if let win = window {
            effectiveAnchor = NSRect(x: win.frame.midX - 1, y: win.frame.midY - 1, width: 2, height: 2)
        } else {
            effectiveAnchor = NSRect(origin: NSEvent.mouseLocation, size: NSSize(width: 2, height: 2))
        }

        quickActionsBarPanel.present(
            actions: resolved,
            anchorRect: effectiveAnchor,
            relativeTo: window
        ) { [weak self] selected in
            self?.handleContextAction(selected.contextAction)
        }
    }

    public func presentQuickActionsMenu(for entries: [FileEntry], from anchorView: NSView) {
        let localEntries = entries.filter { QuickActionsService.isLocalMaterializedEntry($0) }
        guard !localEntries.isEmpty else {
            state.setStatus(
                GotooL10n.text(
                    "quickActions.error.noLocalFiles",
                    defaultValue: "No local files selected."
                ),
                severity: .info
            )
            return
        }
        if let paneID = state.activePane?.id {
            contextMenuTarget = (paneID, localEntries)
        }
        let menu = contextMenuHelper.buildQuickActionsMenu(for: localEntries, triggerRefresh: true)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchorView.bounds.height + 4), in: anchorView)
    }

    public func runQuickAction(_ action: QuickActionDescriptor, on entries: [FileEntry]) {
        let localURLs = QuickActionsService.localMaterializedURLs(from: entries)
        guard !localURLs.isEmpty else {
            state.setStatus(
                GotooL10n.text(
                    "quickActions.error.noLocalFiles",
                    defaultValue: "No local files selected."
                ),
                severity: .info
            )
            return
        }
        let runningMsg = String(
            format: GotooL10n.text(
                "quickActions.status.running",
                defaultValue: "Running Quick Action \"%@\"…"
            ),
            action.title
        )
        state.setStatus(runningMsg, severity: .info)

        Task { @MainActor [weak self] in
            let result = await QuickActionsService.shared.execute(action, on: localURLs)
            guard let self else { return }
            self.state.setStatus(result.message, severity: result.succeeded ? .success : .error)
            let affectedPaths = Set(result.affectedDirectories.map { $0.standardizedFileURL.path })
            var reloadedAny = false
            if !affectedPaths.isEmpty, let activeTab = self.state.activeTab {
                for pane in activeTab.panes where pane.activeServerID == nil && pane.activeCloudAccountID == nil && !pane.isBrowsingArchive {
                    if affectedPaths.contains(pane.currentURL.standardizedFileURL.path) {
                        self.reloadPane(pane.id)
                        reloadedAny = true
                    }
                }
            }
            if !reloadedAny {
                self.refresh()
            }
        }
    }

    private func moveSelectedWithPanel() {
        let sel = activeSelection
        guard !sel.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "选择目标文件夹"
        panel.prompt = "移动到此处"
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let dest = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            self.enqueueTransferWithConflictCheck(entries: sel, isMove: true, destination: dest)
        }
    }

    private func canonicalInfoKey(for entry: FileEntry) -> String {
        if entry.isRemote || !entry.url.isFileURL {
            return entry.url.absoluteString
        }
        return entry.url.standardizedFileURL.path
    }

    private func fileInfoWindowKey(for entries: [FileEntry]) -> String {
        if entries.count == 1, let single = entries.first {
            return "single:\(canonicalInfoKey(for: single))"
        }
        let sortedKeys = entries.map { canonicalInfoKey(for: $0) }.sorted()
        return "multi:\(sortedKeys.joined(separator: "|"))"
    }

    public func showInfoDialog(for overrideEntry: FileEntry? = nil, focusPermissions: Bool = false) {
        showInfoDialog(forEntries: overrideEntry.map { [$0] }, focusPermissions: focusPermissions)
    }

    public func showInfoDialog(forEntries overrideEntries: [FileEntry]?, focusPermissions: Bool = false) {
        let targetEntries: [FileEntry]
        if let overrideEntries, !overrideEntries.isEmpty {
            targetEntries = overrideEntries
        } else if !activeSelection.isEmpty {
            targetEntries = activeSelection
        } else if let pane = state.activePane, pane.activeCloudAccountID == nil, pane.activeServerID == nil, pane.currentURL.isFileURL {
            targetEntries = [FileService.makeEntry(for: activeTargetDirectory(for: pane))]
        } else {
            state.setStatus("请先选择项目", severity: .info)
            return
        }

        let key = fileInfoWindowKey(for: targetEntries)
        if let existing = fileInfoWindows[key] {
            fileInfoWindowOrder.removeAll { $0 == key }
            fileInfoWindowOrder.append(key)
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            if focusPermissions {
                existing.focusPermissionsSection()
            }
            return
        }

        let remotePermContext = makeRemotePermissionContext(for: targetEntries)
        let ctrl: FileInfoWindowController
        if targetEntries.count == 1, let single = targetEntries.first {
            ctrl = FileInfoWindowController(entry: single, remotePermissionContext: remotePermContext)
        } else {
            ctrl = FileInfoWindowController(entries: targetEntries, remotePermissionContext: remotePermContext)
        }
        ctrl.onRenamed = { [weak self] target, newName in
            self?.commitInlineRename(entry: target, to: newName, paneID: self?.state.activePane?.id)
        }
        ctrl.onMetadataChanged = { [weak self] in
            self?.refresh()
        }
        ctrl.onCalculateHash = { [weak self] target in
            self?.showHashWindow(for: target)
        }

        if let newWindow = ctrl.window {
            if let anchorWindow = currentFileInfoWindow?.window {
                let anchorFrame = anchorWindow.frame
                var origin = NSPoint(x: anchorFrame.origin.x + 28, y: anchorFrame.origin.y - 28)
                if let visible = (anchorWindow.screen ?? window?.screen ?? NSScreen.main)?.visibleFrame {
                    if origin.x + newWindow.frame.width > visible.maxX {
                        origin.x = visible.minX + 24
                    }
                    if origin.y < visible.minY {
                        origin.y = max(visible.minY, visible.maxY - newWindow.frame.height - 24)
                    }
                }
                newWindow.setFrameOrigin(origin)
            } else if let hostFrame = window?.frame {
                let origin = NSPoint(
                    x: hostFrame.midX - newWindow.frame.width / 2,
                    y: hostFrame.midY - newWindow.frame.height / 2
                )
                newWindow.setFrameOrigin(origin)
            }
        }

        fileInfoWindows[key] = ctrl
        fileInfoWindowOrder.removeAll { $0 == key }
        fileInfoWindowOrder.append(key)
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
        if focusPermissions {
            ctrl.focusPermissionsSection()
        }
    }

    public func toggleInspectorWindow() {
        if let existing = inspectorWindow, existing.window?.isVisible == true {
            existing.close()
            inspectorWindow = nil
            lastInspectorSelectionKey = nil
            return
        }
        showInspectorWindow()
    }

    public func showInspectorWindow() {
        let targetEntries = resolvedInspectorEntries(from: activeSelection)
        let remotePermContext = makeRemotePermissionContext(for: targetEntries)
        let selectionKey = inspectorSelectionKey(for: targetEntries)

        if let existing = inspectorWindow {
            existing.updateSelection(entries: targetEntries, remotePermissionContext: remotePermContext)
            lastInspectorSelectionKey = selectionKey
            existing.showWindow(nil)
            existing.window?.orderFront(nil)
            return
        }

        let ctrl = FileInfoWindowController(
            entries: targetEntries,
            remotePermissionContext: remotePermContext,
            isInspectorMode: true
        )
        ctrl.onRenamed = { [weak self] target, newName in
            self?.commitInlineRename(entry: target, to: newName, paneID: self?.state.activePane?.id)
        }
        ctrl.onMetadataChanged = { [weak self] in
            self?.refresh()
        }
        ctrl.onCalculateHash = { [weak self] target in
            self?.showHashWindow(for: target)
        }

        if let panel = ctrl.window, let hostFrame = window?.frame {
            var origin = NSPoint(
                x: hostFrame.maxX - panel.frame.width - 24,
                y: hostFrame.maxY - panel.frame.height - 56
            )
            if let visible = (window?.screen ?? NSScreen.main)?.visibleFrame {
                origin.x = min(max(origin.x, visible.minX + 16), visible.maxX - panel.frame.width - 16)
                origin.y = min(max(origin.y, visible.minY + 16), visible.maxY - panel.frame.height - 16)
            }
            panel.setFrameOrigin(origin)
        }

        inspectorWindow = ctrl
        lastInspectorSelectionKey = selectionKey
        ctrl.showWindow(nil)
        ctrl.window?.orderFront(nil)
    }

    private func resolvedInspectorEntries(from selectedEntries: [FileEntry]) -> [FileEntry] {
        if !selectedEntries.isEmpty {
            return selectedEntries
        }
        if let pane = state.activePane,
            pane.activeCloudAccountID == nil,
            pane.activeServerID == nil,
            pane.currentURL.isFileURL
        {
            return [FileService.makeEntry(for: activeTargetDirectory(for: pane))]
        }
        return []
    }

    private func inspectorSelectionKey(for entries: [FileEntry]) -> String {
        if entries.isEmpty {
            return "empty"
        }
        return fileInfoWindowKey(for: entries)
    }

    private func syncInspectorWindowIfVisible(entries selectedEntries: [FileEntry], force: Bool = false) {
        guard let inspector = inspectorWindow, inspector.window?.isVisible == true else { return }
        let targetEntries = resolvedInspectorEntries(from: selectedEntries)
        let newKey = inspectorSelectionKey(for: targetEntries)
        if !force && newKey == lastInspectorSelectionKey {
            return
        }
        lastInspectorSelectionKey = newKey
        let remotePermContext = makeRemotePermissionContext(for: targetEntries)
        inspector.updateSelection(entries: targetEntries, remotePermissionContext: remotePermContext)
    }

    private func makeRemotePermissionContext(for entries: [FileEntry]) -> FileInfoWindowController.RemotePermissionContext? {
        guard !entries.isEmpty,
            entries.allSatisfy({ $0.isRemote && !$0.isArchiveMember }),
            let pane = state.activePane
        else {
            return nil
        }

        var resolvedConfig: ServerConnectionConfig?
        var resolvedHostKey: String?
        let parentPath = pane.remotePath ?? "/"
        var targets: [(remotePath: String, name: String, isEffectiveFolder: Bool, isSymlink: Bool)] = []

        for entry in entries {
            guard let cfg = resolveRemoteServerConfig(for: entry, pane: pane),
                cfg.kind == .sftp || cfg.kind == .ftp
            else {
                return nil
            }
            if let existing = resolvedConfig, existing.id != cfg.id {
                return nil
            }
            let entryHostKey = "\(entry.url.scheme?.lowercased() ?? "")://\(entry.url.host?.lowercased() ?? ""):\(entry.url.port ?? cfg.port)"
            if let existingHost = resolvedHostKey, existingHost != entryHostKey {
                return nil
            }
            resolvedConfig = cfg
            resolvedHostKey = entryHostKey

            let remotePath = entry.url.path.isEmpty ? joinedRemotePath(parent: parentPath, child: entry.name) : entry.url.path
            targets.append((remotePath, entry.name, entry.isEffectiveFolder, entry.isSymlink))
        }

        guard let cfg = resolvedConfig else { return nil }
        let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
        let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)
        let immutableTargets = targets

        return FileInfoWindowController.RemotePermissionContext(
            serverKind: cfg.kind,
            supportsRecursiveChmod: cfg.kind == .sftp,
            onApplyPermissions: { mode, recursive in
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    let effectiveTargets =
                        recursive && immutableTargets.count > 1
                        ? immutableTargets.filter { $0.isEffectiveFolder && !$0.isSymlink }
                        : immutableTargets
                    var failures: [String] = []
                    for target in effectiveTargets {
                        let res: OpResult
                        if cfg.kind == .sftp {
                            res = NetworkService.chmodSFTP(
                                config: cfg,
                                remotePath: target.remotePath,
                                mode: mode,
                                recursive: recursive,
                                password: pwd,
                                tailscaleRoute: tailscaleRoute
                            )
                        } else {
                            res = NetworkService.chmodFTP(
                                config: cfg,
                                remotePath: target.remotePath,
                                mode: mode,
                                password: pwd,
                                tailscaleRoute: tailscaleRoute
                            )
                        }
                        if case .failure(let err) = res {
                            if effectiveTargets.count == 1 {
                                return .failure(err)
                            }
                            failures.append("\(target.name): \(err.message)")
                        }
                    }
                    return failures.isEmpty ? .success(()) : .failure(FileOpError(message: failures.joined(separator: "\n")))
                }
            }
        )
    }

    private func createRemoteSymlink(entries: [FileEntry], paneID: UUID) {
        guard let (pane, cfg) = activeRemoteContext(), cfg.kind == .sftp else { return }
        let parentPath = pane.remotePath ?? "/"
        let defaultTarget: String
        let defaultLinkName: String
        if let first = entries.first, entries.count == 1 {
            defaultTarget = first.url.path.isEmpty ? joinedRemotePath(parent: parentPath, child: first.name) : first.url.path
            defaultLinkName = "\(first.name)-link"
        } else {
            defaultTarget = ""
            defaultLinkName = "current"
        }
        let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
        let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard
                let targetPath = await WindowSheetCoordinator.promptText(
                    in: self.window,
                    title: GotooL10n.text("remoteSymlink.prompt.targetTitle", defaultValue: "Create Remote Symlink"),
                    message: GotooL10n.text("remoteSymlink.prompt.targetMessage", defaultValue: "Enter the remote target path for the symlink:"),
                    initialValue: defaultTarget,
                    placeholder: "/path/to/target",
                    confirmTitle: GotooL10n.text("common.next", defaultValue: "Next")
                )
            else {
                return
            }
            guard
                let linkName = await WindowSheetCoordinator.promptText(
                    in: self.window,
                    title: GotooL10n.text("remoteSymlink.prompt.linkTitle", defaultValue: "Create Remote Symlink"),
                    message: String(
                        format: GotooL10n.text("remoteSymlink.prompt.linkMessage", defaultValue: "Enter the symlink name (target: %@):"),
                        targetPath
                    ),
                    initialValue: defaultLinkName,
                    placeholder: "current",
                    confirmTitle: GotooL10n.text("common.create", defaultValue: "Create")
                )
            else {
                return
            }
            let linkPath = linkName.hasPrefix("/") ? linkName : self.joinedRemotePath(parent: parentPath, child: linkName)
            self.state.setStatus(
                GotooL10n.text("remoteSymlink.status.creating", defaultValue: "Creating remote symlink…"),
                severity: .info
            )
            let result = await BlockingIOExecutor.run(qos: .userInitiated) {
                NetworkService.createSFTPSymlink(
                    config: cfg,
                    targetPath: targetPath,
                    linkPath: linkPath,
                    password: pwd,
                    tailscaleRoute: tailscaleRoute
                )
            }
            switch result {
            case .success:
                self.state.setStatus(
                    String(
                        format: GotooL10n.text("remoteSymlink.status.created", defaultValue: "Created remote symlink: %@"),
                        linkName
                    ),
                    severity: .success
                )
                self.reloadPane(paneID)
            case .failure(let err):
                self.state.setStatus(err.message, severity: .error)
            }
        }
    }

    private func compressRemoteEntries(_ entries: [FileEntry], format: NetworkService.RemoteArchiveFormat, paneID: UUID) {
        guard let (pane, cfg) = activeRemoteContext(), cfg.kind == .sftp, !entries.isEmpty else { return }
        let parentPath = pane.remotePath ?? "/"
        let defaultName = entries.count == 1 ? "\(entries[0].name).\(format.rawValue)" : "Archive.\(format.rawValue)"
        let itemNames = entries.map(\.name)
        let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
        let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard
                let archiveName = await WindowSheetCoordinator.promptText(
                    in: self.window,
                    title: GotooL10n.text("remoteArchive.prompt.compressTitle", defaultValue: "Compress on Server"),
                    message: String(
                        format: GotooL10n.text("remoteArchive.prompt.compressMessage", defaultValue: "Enter archive filename (%@):"),
                        format.rawValue
                    ),
                    initialValue: defaultName,
                    placeholder: defaultName,
                    confirmTitle: GotooL10n.text("remoteArchive.action.compress", defaultValue: "Compress")
                )
            else {
                return
            }
            self.state.setStatus(
                String(
                    format: GotooL10n.text("remoteArchive.status.compressing", defaultValue: "Compressing on server: %@…"),
                    archiveName
                ),
                severity: .info
            )
            let result = await NetworkService.compressRemoteSFTP(
                config: cfg,
                directoryPath: parentPath,
                itemNames: itemNames,
                archiveName: archiveName,
                format: format,
                password: pwd,
                tailscaleRoute: tailscaleRoute
            )
            switch result {
            case .success:
                self.state.setStatus(
                    String(
                        format: GotooL10n.text("remoteArchive.status.compressed", defaultValue: "Created remote archive: %@"),
                        archiveName
                    ),
                    severity: .success
                )
                self.reloadPane(paneID)
            case .failure(let err):
                self.state.setStatus(err.message, severity: .error)
            }
        }
    }

    private func extractRemoteEntry(_ entry: FileEntry?, paneID: UUID) {
        guard let (pane, cfg) = activeRemoteContext(), cfg.kind == .sftp, let entry else { return }
        let parentPath = pane.remotePath ?? "/"
        let archivePath = entry.url.path.isEmpty ? joinedRemotePath(parent: parentPath, child: entry.name) : entry.url.path
        let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
        let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.state.setStatus(
                String(
                    format: GotooL10n.text("remoteArchive.status.extracting", defaultValue: "Extracting on server: %@…"),
                    entry.name
                ),
                severity: .info
            )
            let result = await NetworkService.extractRemoteSFTP(
                config: cfg,
                archivePath: archivePath,
                destinationDirectory: parentPath,
                password: pwd,
                tailscaleRoute: tailscaleRoute
            )
            switch result {
            case .success:
                self.state.setStatus(
                    String(
                        format: GotooL10n.text("remoteArchive.status.extracted", defaultValue: "Extracted remote archive: %@"),
                        entry.name
                    ),
                    severity: .success
                )
                self.reloadPane(paneID)
            case .failure(let err):
                self.state.setStatus(err.message, severity: .error)
            }
        }
    }

    internal static func conversionStatusMessage(
        for result: MediaConversionBatchResult,
        undoKey: String
    ) -> (message: String, severity: StatusSeverity) {
        if result.wasCancelled {
            if !result.failures.isEmpty {
                let msg = String(
                    format: GotooL10n.text(
                        "convert.status.cancelledWithErrors",
                        defaultValue: "Conversion cancelled (%lld completed, %lld failed)."
                    ),
                    Int64(result.processedCount),
                    Int64(result.failures.count)
                )
                return (msg, .error)
            }
            if result.processedCount > 0 || result.undoAction() != nil {
                let msg = String(
                    format: GotooL10n.text(
                        "convert.status.cancelledWithUndo",
                        defaultValue: "Conversion cancelled (%lld completed). Press %@ to undo."
                    ),
                    Int64(max(result.processedCount, result.createdURLs.count)),
                    undoKey
                )
                return (msg, .info)
            }
            return (
                GotooL10n.text(
                    "convert.status.cancelled",
                    defaultValue: "Conversion cancelled."
                ),
                .info
            )
        }

        if result.failures.isEmpty {
            let msg = String(
                format: GotooL10n.text(
                    "convert.status.completedWithUndo",
                    defaultValue: "Converted %lld item(s). Press %@ to undo."
                ),
                Int64(result.processedCount),
                undoKey
            )
            return (msg, .success)
        }

        if result.failures.count == 1 {
            let detail = result.failureDetails.first?.displayText ?? result.failures.first ?? ""
            let msg = String(
                format: GotooL10n.text(
                    "convert.status.completedWithErrors",
                    defaultValue: "Converted %lld item(s), %lld failed: %@"
                ),
                Int64(result.processedCount),
                Int64(result.failures.count),
                detail
            )
            return (msg, .error)
        }

        let msg = String(
            format: GotooL10n.text(
                "convert.status.completedWithMultipleErrors",
                defaultValue: "Converted %lld item(s), %lld failed. See details in Convert & Shrink window."
            ),
            Int64(result.processedCount),
            Int64(result.failures.count)
        )
        return (msg, .error)
    }

    public func showConvertImages(entries: [FileEntry]? = nil) {
        let sourceEntries = entries ?? activeSelection
        let targets = sourceEntries.filter(\.isConvertibleMedia)
        guard !targets.isEmpty else {
            state.setStatus(
                GotooL10n.text(
                    "convert.status.noSupportedSelection",
                    defaultValue: "Select local images, PDFs, or videos to convert."
                ),
                severity: .info
            )
            return
        }
        let ctrl = ConvertAndShrinkWindowController(entries: sourceEntries)
        ctrl.onBatchFinished = { [weak self] result in
            guard let self else { return }
            if let undoAction = result.undoAction() {
                self.state.undoService.record(undoAction)
            }
            let undoKey = self.state.binding(for: .undo).displayString
            let status = Self.conversionStatusMessage(for: result, undoKey: undoKey)
            self.state.setStatus(status.message, severity: status.severity)
            self.refresh()
        }
        convertImageWindow = ctrl
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
    }

    @discardableResult
    internal func mergeSelectedFolders(_ sel: [FileEntry]) -> Task<Void, Never>? {
        let dirs = sel.filter(\.isDirectory)
        guard let target = dirs.first?.url else { return nil }
        let sources = Array(dirs.dropFirst())
        return Task.detached(priority: .userInitiated) { [weak self] in
            let result = FileService.mergeFolders(sources, into: target, removeSources: true)
            await MainActor.run {
                guard let self else { return }
                switch result {
                case .success(let folderResult):
                    let label = "合并文件夹至 \(target.lastPathComponent)"
                    var steps: [UndoService.Action] = []
                    if let createdDest = folderResult.createdDestination {
                        steps.append(.createdCopies([createdDest], label: label))
                    }
                    if !folderResult.moved.isEmpty {
                        steps.append(.moves(folderResult.moved, label: label))
                    }
                    if !folderResult.trashedFolders.isEmpty {
                        steps.append(.trashed(folderResult.trashedFolders, label: label))
                    }
                    if !steps.isEmpty {
                        self.state.undoService.record(steps.count == 1 ? steps[0] : .composite(steps, label: label))
                    }
                    self.refresh()
                    self.state.setStatus("已合并 \(folderResult.moved.count) 个项目至 \(target.lastPathComponent)", severity: .success)
                case .failure(let err):
                    self.refresh()
                    self.state.setStatus(err.message, severity: .error)
                }
            }
        }
    }

    @discardableResult
    internal func flattenSelectedFolders(_ sel: [FileEntry]) -> Task<Void, Never>? {
        let dirCount = sel.filter(\.isDirectory).count
        return Task.detached(priority: .userInitiated) { [weak self] in
            let result = FileService.flattenFolders(sel)
            await MainActor.run {
                guard let self else { return }
                switch result {
                case .success(let folderResult):
                    let label = "解散文件夹 \(dirCount) 项"
                    var steps: [UndoService.Action] = []
                    if !folderResult.moved.isEmpty {
                        steps.append(.moves(folderResult.moved, label: label))
                    }
                    if !folderResult.trashedFolders.isEmpty {
                        steps.append(.trashed(folderResult.trashedFolders, label: label))
                    }
                    if !steps.isEmpty {
                        self.state.undoService.record(steps.count == 1 ? steps[0] : .composite(steps, label: label))
                    }
                    self.refresh()
                    self.state.setStatus("已扁平化提取 \(folderResult.moved.count) 个文件", severity: .success)
                case .failure(let err):
                    self.refresh()
                    self.state.setStatus(err.message, severity: .error)
                }
            }
        }
    }

    public func transformSelectedImages(_ transform: ImageTransform) {
        let imgs = activeSelection.filter { $0.isImage && !$0.isRemote }
        guard !imgs.isEmpty else {
            state.setStatus("请选择本地图片文件", severity: .info)
            return
        }
        let urls = imgs.map(\.url)
        state.setStatus("正在处理 \(urls.count) 张图片…", severity: .info)
        Task.detached(priority: .userInitiated) { [weak self] in
            var ok = 0
            for url in urls {
                if case .success = ImageToolsService.transformImage(at: url, transform: transform, overwrite: true) {
                    ok += 1
                }
            }
            await MainActor.run {
                guard let self else { return }
                self.state.setStatus("已\(transform.localizedTitle)：\(ok)/\(urls.count) 张图片", severity: ok > 0 ? .success : .error)
                self.refresh()
            }
        }
    }

    // MARK: - 工具窗口与弹层

    public func openPalette() {
        palette.open(
            relativeTo: window,
            activeEntries: state.activePane?.entries ?? [],
            activeDirectory: state.activePane?.currentURL
        )
    }

    public func openGoToFolder(initialInput: String = "") {
        goToFolderPanel.open(
            relativeTo: window,
            activeDirectory: state.activePane?.currentURL,
            initialInput: initialInput
        )
    }

    public func openFolderInNewTab(_ url: URL) {
        let targetURL = url.isFileURL ? url.standardizedFileURL : url
        if targetURL.isFileURL {
            state.recordRecentLocation(targetURL)
        }
        _ = state.addTab(url: targetURL)
        reloadAllVisiblePanes()
        syncTabBar()
        syncWorkspace()
        syncToolbarAndStatus()
    }

    internal func executePaletteCommand(_ cmd: CommandPaletteView.Command) {
        switch cmd.payload {
        case .navigate(let url): navigate(to: url)
        case .workspace(let id):
            activateWorkspace(id: id)
        case .viewMode(let m): setViewMode(m)
        case .sortKey(let k): sortBy(k)
        case .groupBy(let g): setGroupBy(g)
        case .folderPlacement(let fp): setFolderPlacement(fp)
        case .theme(let preset): state.applyTheme(preset: preset)
        case .appearance(let app): state.applyTheme(appearance: app)
        case .toggleDarkMode: state.toggleDarkMode()
        case .density(let d): state.applyDensity(d)
        case .layout(let l): setPaneLayout(l)
        case .aiIntent(let intent): runAIIntent(intent)
        case .customAICommand(let commandID):
            if let command = state.settings.ai.customAICommands.first(where: { $0.id == commandID && $0.isEnabled }) {
                runAIIntent(command.promptTemplate, customCommand: command)
            }
        case .action(let key):
            switch key {
            case "newFolder": newFolder()
            case "newFile": newFile()
            case "batchRename": showBatchRename()
            case "aiOrganize": promptAIOrganizeActiveFolder()
            case "tidyDownloads": tidyDownloads()
            case "aiDedupe": showDedupeStudio()
            case "aiInbox": showAutoInbox()
            case "aiTimeline": showTransactionTimeline()
            case "smartClean": showSmartClean()
            case "aboutThisMac": showAboutThisMac()
            case "cycleLayout": cyclePaneLayout()
            case "newPaneTab": newPaneTabInActivePane()
            case "nextPaneTab": selectNextPaneTab()
            case "previousPaneTab": selectPreviousPaneTab()
            case "cyclePane": cycleActivePane()
            case "swapPanes": swapDualPanes()
            case "syncPaneFolder": syncFolderToOtherPane()
            case "copyToOtherPane": copySelectedToOtherPane()
            case "moveToOtherPane": moveSelectedToOtherPane()
            case "maximizePane": toggleMaximizeActivePane()
            case "toggleSync": state.toggleSyncBrowsing()
            case "syncSelect": showSyncSelect()
            case "folderSync": showFolderSync()
            case "browseArchive": browseArchive()
            case "matchSelect": showMatchSelect()
            case "invertSelection": invertSelection()
            case "selectSameType": selectSameType()
            case "quickFilter": openQuickFilter()
            case "showInfo": showInfoDialog()
            case "showInspector": toggleInspectorWindow()
            case "convertImages": showConvertImages()
            case "rotateLeft": transformSelectedImages(.rotateLeft90)
            case "rotateRight": transformSelectedImages(.rotateRight90)
            case "toggleStash": toggleStashShelf()
            case "toggleAutoStash": toggleAutoStashNewItems()
            case "smartClassifyStash": presentSmartClassifyStash()
            case "installSelectedPackages": installSelectedPackages()
            case "toggleSidebar": toggleSidebar()
            case "showViewOptions": toggleViewOptionsPanel()
            case "togglePreview": togglePreview()
            case "toggleHidden": state.toggleShowHiddenFiles()
            case "connectServer": showConnectServer()
            case "connectCloudDrive": openConnectCloudDrive()
            case "ejectActiveVolume": ejectActiveVolume()
            case "ejectAllAppDiskImages": ejectAllAppDiskImages()
            case "showTasks": showTaskList()
            case "calcHash": if let f = activeSelection.first { showHashWindow(for: f) }
            case "saveWorkspace": promptSaveWorkspace()
            case "newProjectHub": promptCreateProjectHub()
            case "openPrefs": showPreferences()
            case "openAIPrefs": showPreferences(page: .ai)
            case "openPluginPrefs": showPreferences(page: .plugins)
            case "openDefaultFileManagerPrefs": showPreferences(page: .general)
            case "openNotificationPrefs": showPreferences(page: .notifications)
            case "openDeveloperPrefs": showPreferences(page: .developer)
            case "openServiceHubPrefs": showPreferences(page: .serviceHub)
            case "openTerminal": invokeTerminalInCurrentFolder(toggleIfAlreadyActive: true)
            case "newTerminalSession": openNewEmbeddedTerminalTab()
            case "closeTerminalSession": closeCurrentEmbeddedTerminalTab()
            case "sshQuickConnect": showSSHQuickConnectDialog()
            case "terminalHistorySearch":
                if !previewVisible || rightPanelMode != .terminal {
                    openEmbeddedTerminal(toggleIfAlreadyActive: false)
                }
                terminalPanel.openHistorySearch()
            case "refreshTailscale": refreshTailscaleServers()
            case "toggleRemoteSidebarSection":
                let visible = state.toggleSidebarSection(.remoteServers)
                state.setStatus("\(visible ? "已显示" : "已隐藏")侧栏「远程服务器」分组", severity: .info)
            case "toggleTailscaleSidebarSection":
                let visible = state.toggleSidebarSection(.tailscale)
                state.setStatus("\(visible ? "已显示" : "已隐藏")侧栏「Tailscale」分组", severity: .info)
            case "toggleShowHiddenSidebarItems":
                state.toggleShowHiddenSidebarItems()
            case "unhideAllSidebarItems":
                state.unhideAllSidebarItems()
            case "toggleRightPlugin": toggleRightPlugin()
            case "toggleRightTerminal": toggleRightTerminal()
            case "openExternalTerminal": openExternalTerminal()
            case "openEditor": openActiveOrSelectionInEditor()
            case "editPath": focusPathEditor()
            case "goToFolder": openGoToFolder()
            case "refresh": refresh()
            case "toggleSortDirection": toggleSortDirection()
            case "saveSortAsDefault": saveCurrentSortAsDefault()
            case "resetFolderSort": resetFolderSortToDefault()
            default:
                if key.hasPrefix("openPlugin:") {
                    let pluginID = String(key.dropFirst("openPlugin:".count))
                    openRightPanelPlugin(id: pluginID)
                } else if key.hasPrefix("runSynclet:"),
                    let id = UUID(uuidString: String(key.dropFirst("runSynclet:".count)))
                {
                    runSynclet(id: id, trigger: .manual)
                } else if key.hasPrefix("cloudAccount:"),
                    let id = UUID(uuidString: String(key.dropFirst("cloudAccount:".count)))
                {
                    selectCloudAccount(id: id)
                } else if key.hasPrefix("quickLaunch:"),
                    let id = UUID(uuidString: String(key.dropFirst("quickLaunch:".count)))
                {
                    runQuickLaunch(id: id)
                } else if key.hasPrefix("newTemplate:"),
                    let id = UUID(uuidString: String(key.dropFirst("newTemplate:".count)))
                {
                    newFileFromTemplate(id: id)
                } else if key.hasPrefix("tailscaleSSH:") {
                    let tid = String(key.dropFirst("tailscaleSSH:".count))
                    if let node = state.tailscaleStatus.peers.first(where: { $0.id == tid }) {
                        openEmbeddedSSHSession(
                            target: .tailscaleNode(node, username: nil, useTailscaleSSH: node.supportsTailscaleSSH)
                        )
                    }
                } else if key.hasPrefix("sshSavedServer:"),
                    let id = UUID(uuidString: String(key.dropFirst("sshSavedServer:".count))),
                    let srv = resolveServerConfig(id: id)
                {
                    openEmbeddedSSHSession(target: .savedServer(srv))
                } else if key.hasPrefix("sshConfig:") {
                    let alias = String(key.dropFirst("sshConfig:".count))
                    if let entry = state.sshConfigHosts.first(where: { $0.alias == alias }) {
                        openEmbeddedSSHSession(target: .sshConfigHost(entry))
                    }
                }
            }
        }
    }

    public func showBatchRename(entries: [FileEntry]? = nil) {
        let targets = entries ?? activeSelection
        guard !targets.isEmpty else {
            state.setStatus("请先选择要批量重命名的项目", severity: .info)
            return
        }

        let pane = state.activePane
        let paneID = pane?.id
        let activeCloudAccount = pane?.activeCloudAccountID.flatMap { state.cloudAccount(id: $0) }
        let origin = BatchRenameService.classifySelection(
            targets,
            activeRemoteServerID: pane?.activeServerID,
            activeCloudAccountID: activeCloudAccount?.id,
            activeCloudProvider: activeCloudAccount?.provider
        )

        let siblingNames = Set((pane?.entries ?? []).map(\.name))
        let targetContext: BatchRenameTargetContext
        switch origin {
        case .local:
            targetContext = .local(existingNames: siblingNames)
        case .remote:
            let resolvedConfig: ServerConnectionConfig?
            let parentPath: String
            if let (remotePane, cfg) = activeRemoteContext() {
                resolvedConfig = cfg
                parentPath = remotePane.remotePath ?? "/"
            } else if let first = targets.first,
                let parsed = RemoteLocationURL.parse(first.url),
                let cfg = resolveServerConfig(id: parsed.serverID)
            {
                resolvedConfig = cfg
                let dir = (parsed.remotePath as NSString).deletingLastPathComponent
                parentPath = dir.isEmpty ? "/" : dir
            } else {
                resolvedConfig = nil
                parentPath = "/"
            }
            guard let cfg = resolvedConfig, cfg.kind == .sftp || cfg.kind == .webdav || cfg.kind == .ftp else {
                state.setStatus(
                    GotooL10n.text(
                        "batchRename.error.unsupportedProtocol",
                        defaultValue: "Batch Rename is not supported for this server protocol"
                    ),
                    severity: .error
                )
                return
            }
            let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
            let tailscaleRoute = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)
            targetContext = .remote(
                config: cfg,
                parentPath: parentPath,
                password: pwd,
                tailscaleRoute: tailscaleRoute,
                existingNames: siblingNames
            )
        case .cloud(let accountID, _):
            guard let account = state.cloudAccount(id: accountID) else {
                state.setStatus(
                    GotooL10n.text(
                        "batchRename.error.mixedSelection",
                        defaultValue: "Batch Rename cannot run on mixed or unsupported selections"
                    ),
                    severity: .error
                )
                return
            }
            targetContext = .cloud(
                account: account,
                existingNames: siblingNames,
                service: state.cloudDriveService
            )
        case .mixed, .unsupported:
            state.setStatus(
                GotooL10n.text(
                    "batchRename.error.mixedSelection",
                    defaultValue: "Batch Rename cannot run on mixed or unsupported selections"
                ),
                severity: .error
            )
            return
        }

        let ctrl = BatchRenameWindowController(entries: targets, context: targetContext)
        ctrl.onBatchComplete = { [weak self] result in
            guard let self else { return }
            if result.isUndoable {
                self.state.undoService.record(.renames(result.urlPairs, label: "批量重命名 \(result.completed.count) 项"))
                self.state.setStatus("批量重命名完成：\(result.completed.count) 项", severity: .success)
                self.refresh()
            } else {
                let status = String(
                    format: GotooL10n.text(
                        "batchRename.status.remoteCompletedNoUndo",
                        defaultValue: "Batch rename completed (%lld items · remote/cloud renames cannot be undone with ⌘Z)"
                    ),
                    Int64(result.completed.count)
                )
                self.state.setStatus(status, severity: .success)
                if let paneID {
                    self.reloadPane(paneID)
                } else {
                    self.refresh()
                }
            }
        }
        batchRenameWindow = ctrl
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
    }

    public func showTaskList(selecting taskID: UUID? = nil) {
        state.markRemoteTransfersSeen()
        if taskListWindow == nil {
            taskListWindow = TaskListWindowController()
        }
        taskListWindow?.refresh()
        if let taskID {
            taskListWindow?.selectAndRevealTask(taskID)
        }
        taskListWindow?.showWindow(nil)
        taskListWindow?.window?.makeKeyAndOrderFront(nil)
    }

    public func showHashWindow(for entry: FileEntry? = nil) {
        guard let target = entry ?? activeSelection.first, !target.isDirectory else {
            state.setStatus("请选择单个普通文件计算哈希", severity: .info)
            return
        }
        let ctrl = FileHashWindowController(url: target.url)
        hashWindow = ctrl
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
    }

    public func showMatchSelect() {
        let ctrl = MatchSelectWindowController()
        ctrl.onApplySelection = { [weak self] query in
            guard let self, let pane = self.state.activePane else { return }
            let matched = Set(pane.entries.filter { query.matches($0) }.map(\.url))
            self.state.updatePane(id: pane.id) { $0.selection = matched }
            self.workspaceGrid.activePaneView(for: self.state.activeTab)?.browserView.selectURLs(matched)
            self.syncStatusBarOnly()
            self.state.setStatus("条件匹配选中 \(matched.count) 项", severity: .info)
        }
        matchSelectWindow = ctrl
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
    }

    public func showSyncSelect() {
        guard let tab = state.activeTab, tab.visiblePaneCount >= 2 else {
            state.setStatus("同步选择需要至少双窗格布局", severity: .info)
            return
        }
        let ctrl = SyncSelectWindowController()
        ctrl.onSelectCriterion = { [weak self] crit in
            guard let self, let t = self.state.activeTab else { return }
            let visible = t.visiblePanes
            guard visible.count >= 2 else { return }
            let left = visible[0]
            let right = visible[1]
            let leftEntries = left.entries
            let rightEntries = right.entries
            let leftID = left.id
            let rightID = right.id
            if crit == .differentContent {
                self.state.setStatus(
                    GotooL10n.text("fileTools.syncSelect.comparingContent", defaultValue: "Comparing file contents (SHA-256)…"),
                    severity: .info
                )
                Task { @MainActor [weak self] in
                    let res = await SyncCompareService.compareAsync(left: leftEntries, right: rightEntries, criterion: crit)
                    guard let self else { return }
                    self.state.updatePane(id: leftID) { $0.selection = res.leftSelection }
                    self.state.updatePane(id: rightID) { $0.selection = res.rightSelection }
                    self.workspaceGrid.paneViews[leftID]?.browserView.selectURLs(res.leftSelection)
                    self.workspaceGrid.paneViews[rightID]?.browserView.selectURLs(res.rightSelection)
                    self.state.setStatus(
                        String(
                            format: GotooL10n.text(
                                "fileTools.syncSelect.completed",
                                defaultValue: "Sync select complete: Left %lld / Right %lld"
                            ),
                            Int64(res.leftSelection.count),
                            Int64(res.rightSelection.count)
                        ),
                        severity: .success
                    )
                }
            } else {
                let res = SyncCompareService.compare(left: leftEntries, right: rightEntries, criterion: crit)
                self.state.updatePane(id: leftID) { $0.selection = res.leftSelection }
                self.state.updatePane(id: rightID) { $0.selection = res.rightSelection }
                self.workspaceGrid.paneViews[leftID]?.browserView.selectURLs(res.leftSelection)
                self.workspaceGrid.paneViews[rightID]?.browserView.selectURLs(res.rightSelection)
                self.state.setStatus("同步选择完成：左 \(res.leftSelection.count) 项 / 右 \(res.rightSelection.count) 项", severity: .success)
            }
        }
        syncSelectWindow = ctrl
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
    }

    public var currentFolderSyncWindow: FolderSyncWindowController? { folderSyncWindow }

    private func makeSyncEndpoint(for pane: PaneState) -> (any SyncEndpoint)? {
        if let cloudID = pane.activeCloudAccountID,
            let account = state.cloudAccount(id: cloudID)
        {
            let folderID = pane.cloudFolderID ?? account.rootFolderID
            let name = pane.cloudBreadcrumbs.last?.name ?? account.displayName
            return CloudSyncEndpoint(
                account: account,
                rootFolderID: folderID,
                displayName: name,
                service: state.cloudDriveService
            )
        }
        if let srvID = pane.activeServerID,
            let cfg = resolveServerConfig(id: srvID)
        {
            let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
            let route = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: state.tailscaleStatus)
            let remotePath = pane.remotePath ?? cfg.basePath
            switch cfg.kind {
            case .webdav:
                return WebDAVSyncEndpoint(config: cfg, basePath: remotePath, password: pwd, tailscaleRoute: route)
            case .sftp:
                return SFTPSyncEndpoint(config: cfg, basePath: remotePath, password: pwd, tailscaleRoute: route)
            case .ftp:
                return FTPSyncEndpoint(config: cfg, basePath: remotePath, password: pwd, tailscaleRoute: route)
            default:
                break
            }
        }
        if pane.currentURL.isFileURL {
            return LocalSyncEndpoint(rootURL: pane.currentURL)
        }
        return nil
    }

    public func showFolderSync(left: URL? = nil, right: URL? = nil, presetID: UUID? = nil) {
        let fallbackURL =
            (state.activePane?.currentURL.isFileURL == true ? state.activePane?.currentURL : nil)
            ?? FileManager.default.homeDirectoryForCurrentUser
        let panes = state.activeTab?.panes ?? []
        let leftEndpoint: any SyncEndpoint =
            left.map { LocalSyncEndpoint(rootURL: $0) }
            ?? panes.first.flatMap { makeSyncEndpoint(for: $0) }
            ?? LocalSyncEndpoint(rootURL: fallbackURL)
        let rightEndpoint: any SyncEndpoint =
            right.map { LocalSyncEndpoint(rootURL: $0) }
            ?? (panes.count >= 2 ? makeSyncEndpoint(for: panes[1]) : nil)
            ?? LocalSyncEndpoint(rootURL: (leftEndpoint.localRootURL ?? fallbackURL).deletingLastPathComponent())
        let ctrl = FolderSyncWindowController(leftEndpoint: leftEndpoint, rightEndpoint: rightEndpoint)
        ctrl.appState = state
        ctrl.presetFileURL = state.syncPresetFileURL
        ctrl.transientServerResolver = { [weak self] id in
            self?.resolveServerConfig(id: id)
        }
        ctrl.onOpenDiffToolSettings = { [weak self] in
            self?.showPreferences(page: .general)
        }
        ctrl.onPresetsChanged = { [weak self] in
            self?.state.reloadSyncPresets(rebuildSidebar: true)
        }
        ctrl.onSyncCompleted = { [weak self] result in
            guard let self else { return }
            self.state.setStatus("文件夹同步完成：成功 \(result.succeeded) 项，失败 \(result.failed) 项", severity: result.failed == 0 ? .success : .error)
            self.refresh()
        }
        if let presetID {
            _ = ctrl.applyPreset(id: presetID)
        }
        folderSyncWindow = ctrl
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
    }

    public func runSynclet(id: UUID, trigger: SyncletTriggerSource = .manual) {
        let service = SyncletService.shared
        service.appState = state
        service.presetFileURL = state.syncPresetFileURL
        service.transientServerResolver = { [weak self] srvID in
            self?.resolveServerConfig(id: srvID)
        }
        service.onStateChanged = { [weak self] in
            self?.state.reloadSyncPresets(rebuildSidebar: true)
        }
        service.onRunCompleted = { [weak self] preset, result in
            self?.handleSyncletRunCompleted(preset: preset, result: result)
        }
        if let preset = service.loadPresets().first(where: { $0.id == id }) {
            if !service.isRunning(presetID: id) {
                state.setStatus(
                    String(
                        format: GotooL10n.text("synclet.status.started", defaultValue: "Running Synclet \"%@\"…"),
                        preset.name
                    ),
                    severity: .info
                )
            }
            _ = service.startRunTask(for: preset, trigger: trigger)
        }
    }

    public func toggleSyncletSchedulePaused(id: UUID) {
        let service = SyncletService.shared
        service.presetFileURL = state.syncPresetFileURL
        guard let updated = service.toggleSchedulePaused(presetID: id) else { return }
        state.reloadSyncPresets(rebuildSidebar: true)
        let msg =
            updated.isSchedulePaused
            ? String(
                format: GotooL10n.text("synclet.status.schedulePaused", defaultValue: "Paused schedule for \"%@\""),
                updated.name
            )
            : String(
                format: GotooL10n.text("synclet.status.scheduleResumed", defaultValue: "Resumed schedule for \"%@\""),
                updated.name
            )
        state.setStatus(msg, severity: .info)
    }

    public func cancelSynclet(id: UUID) {
        let service = SyncletService.shared
        service.cancelRun(presetID: id)
        state.reloadSyncPresets(rebuildSidebar: true)
        state.setStatus(
            GotooL10n.text("synclet.status.cancelling", defaultValue: "Cancelling Synclet run…"),
            severity: .info
        )
    }

    public func deleteSynclet(id: UUID) {
        let service = SyncletService.shared
        service.presetFileURL = state.syncPresetFileURL
        let name = state.syncPresets.first(where: { $0.id == id })?.name ?? ""
        service.deletePreset(id: id)
        state.reloadSyncPresets(rebuildSidebar: true)
        if !name.isEmpty {
            state.setStatus(
                String(
                    format: GotooL10n.text("synclet.status.deleted", defaultValue: "Deleted Synclet \"%@\""),
                    name
                ),
                severity: .info
            )
        }
    }

    internal func handleSyncletRunCompleted(preset: SyncPreset, result: SyncletRunResult) {
        state.reloadSyncPresets(rebuildSidebar: true)
        if result.didModifyFiles {
            refresh()
        }
        let notificationService = state.notificationServiceForTesting ?? NotificationService.shared
        switch result.outcome.status {
        case .succeeded:
            state.setStatus(result.outcome.summary, severity: .success)
            notificationService.notifySyncletEvent(
                title: preset.name,
                body: result.outcome.summary,
                isRemote: preset.involvesRemoteEndpoint,
                isError: false,
                requiresUserAction: false,
                presetID: preset.id
            )
        case .noChanges:
            state.setStatus(result.outcome.summary, severity: .info)
            notificationService.notifySyncletEvent(
                title: preset.name,
                body: result.outcome.summary,
                isRemote: preset.involvesRemoteEndpoint,
                isError: false,
                requiresUserAction: false,
                presetID: preset.id
            )
        case .blockedRemoteDelete:
            let reviewAction = StatusAction(
                title: GotooL10n.text("synclet.action.reviewInStudio", defaultValue: "Review in Studio")
            ) { [weak self] in
                self?.showFolderSync(presetID: preset.id)
            }
            state.setStatus(result.outcome.summary, severity: .error, action: reviewAction)
            notificationService.notifySyncletEvent(
                title: GotooL10n.text("synclet.notification.reviewTitle", defaultValue: "Synclet Paused for Review"),
                body: result.outcome.summary,
                isRemote: preset.involvesRemoteEndpoint,
                isError: false,
                requiresUserAction: true,
                presetID: preset.id
            )
        case .failed:
            let openAction = StatusAction(
                title: GotooL10n.text("synclet.action.openStudio", defaultValue: "Open Studio")
            ) { [weak self] in
                self?.showFolderSync(presetID: preset.id)
            }
            state.setStatus(result.outcome.summary, severity: .error, action: openAction)
            notificationService.notifySyncletEvent(
                title: GotooL10n.text("synclet.notification.failedTitle", defaultValue: "Synclet Failed"),
                body: result.outcome.summary,
                isRemote: preset.involvesRemoteEndpoint,
                isError: true,
                requiresUserAction: true,
                presetID: preset.id
            )
        case .cancelled, .skipped, .idle:
            state.setStatus(result.outcome.summary, severity: .info)
        }
    }

    public func showConnectServer(prefillingTailscaleNode: TailscaleNode? = nil) {
        serverWindow?.close()
        let ctrl = ConnectServerWindowController()
        if let prefillingTailscaleNode {
            ctrl.prefill(from: prefillingTailscaleNode)
        }
        ctrl.onConnect = { [weak self] cfg, _ in
            guard let self, let pid = self.state.activePane?.id else { return }
            self.loadRemoteDirectory(config: cfg, path: cfg.basePath, into: pid)
        }
        ctrl.onOpenTailscaleSettings = { [weak self] in
            self?.showPreferences(page: .remoteHosts)
        }
        ctrl.onUserDidMove = { [weak self] in
            guard let self, !self.isRepositioningDockedDialog else { return }
            self.serverDockedToMainWindow = false
        }
        serverWindow = ctrl
        serverDockedToMainWindow = true
        positionDockedWindow(ctrl.window)
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
    }

    public static func preferencesDockedFrame(
        mainFrame: NSRect,
        dialogWidth: CGFloat,
        visibleScreenFrame: NSRect?
    ) -> NSRect {
        var x = mainFrame.maxX
        if let screen = visibleScreenFrame, x + dialogWidth > screen.maxX {
            x = max(screen.minX, screen.maxX - dialogWidth)
        }
        return NSRect(x: x, y: mainFrame.minY, width: dialogWidth, height: mainFrame.height)
    }

    internal static func clampedWindowFrame(
        _ rect: NSRect,
        minSize: NSSize,
        visibleScreenFrame: NSRect?
    ) -> NSRect {
        var clamped = rect
        clamped.size.width = max(minSize.width, clamped.size.width)
        clamped.size.height = max(minSize.height, clamped.size.height)
        if let visible = visibleScreenFrame {
            clamped.size.width = min(clamped.size.width, max(minSize.width, visible.width))
            clamped.size.height = min(clamped.size.height, max(minSize.height, visible.height))
            clamped.origin.x = max(visible.minX, min(clamped.origin.x, visible.maxX - clamped.width))
            clamped.origin.y = max(visible.minY, min(clamped.origin.y, visible.maxY - clamped.height))
        }
        return clamped
    }

    private func positionDockedWindow(_ win: NSWindow?) {
        guard let win, let mainWin = window else { return }
        let screen = mainWin.screen ?? NSScreen.main
        let targetFrame = Self.preferencesDockedFrame(
            mainFrame: mainWin.frame,
            dialogWidth: win.frame.width,
            visibleScreenFrame: screen?.visibleFrame
        )
        isRepositioningDockedDialog = true
        defer { isRepositioningDockedDialog = false }
        win.setFrame(targetFrame, display: win.isVisible)
    }

    private func positionCloudDriveWindow() {
        guard let ctrl = cloudDriveController, let win = ctrl.window, let mainWin = window else { return }
        let screen = mainWin.screen ?? NSScreen.main
        let targetFrame = Self.preferencesDockedFrame(
            mainFrame: mainWin.frame,
            dialogWidth: win.frame.width,
            visibleScreenFrame: screen?.visibleFrame
        )
        isRepositioningDockedDialog = true
        defer { isRepositioningDockedDialog = false }
        ctrl.applyDockedFrame(targetFrame)
    }

    private func syncDockedDialogs() {
        if preferencesDockedToMainWindow && preferencesWindow?.window?.isVisible == true {
            positionDockedWindow(preferencesWindow?.window)
        }
        if cloudDriveDockedToMainWindow && cloudDriveController?.window?.isVisible == true {
            positionCloudDriveWindow()
        }
        if serverDockedToMainWindow && serverWindow?.window?.isVisible == true {
            positionDockedWindow(serverWindow?.window)
        }
        if autoInboxDockedToMainWindow && autoInboxWindow?.window?.isVisible == true {
            positionDockedWindow(autoInboxWindow?.window)
        }
    }

    public func showPreferences(category: Int?) {
        let page = category.flatMap { PreferencesPageID.allCases[safe: $0] }
        showPreferences(page: page)
    }

    public func showPreferences(page: PreferencesPageID? = nil, scrollToSection: String? = nil) {
        if preferencesWindow == nil {
            let ctrl = PreferencesWindowController()
            ctrl.onOpenCloudDriveManager = { [weak self] in
                self?.openConnectCloudDrive()
            }
            ctrl.onOpenConnectServer = { [weak self] in
                self?.showConnectServer()
            }
            ctrl.onOpenSSHQuickConnect = { [weak self] in
                self?.showSSHQuickConnectDialog()
            }
            ctrl.onRebuildSemanticIndex = { [weak self] in
                guard let self, let url = self.state.activePane?.currentURL, url.isFileURL else { return }
                self.state.aiCoordinator.scheduleBackgroundIndex(for: url, settings: self.state.settings.ai, force: true)
            }
            ctrl.onOpenRightPanelPlugin = { [weak self] pluginID in
                self?.openRightPanelPlugin(id: pluginID)
            }
            ctrl.onUserDidMove = { [weak self] in
                guard let self, !self.isRepositioningDockedDialog else { return }
                self.preferencesDockedToMainWindow = false
            }
            preferencesWindow = ctrl
        }
        preferencesDockedToMainWindow = true
        positionDockedWindow(preferencesWindow?.window)
        preferencesWindow?.applyTheme()
        if let page {
            if let scrollToSection {
                preferencesWindow?.showPage(page, scrollToSection: scrollToSection)
            } else {
                preferencesWindow?.selectPage(page)
            }
        }
        preferencesWindow?.showWindow(nil)
        preferencesWindow?.window?.makeKeyAndOrderFront(nil)
        if preferencesDockedToMainWindow {
            positionDockedWindow(preferencesWindow?.window)
        }
    }

    public func bringGhostDiffToFrontIfNeeded() {
        ghostDiffWindow?.showWindow(nil)
        ghostDiffWindow?.window?.makeKeyAndOrderFront(nil)
    }

    public func presentGhostDiff(for plan: AIActionPlan, onAfterApprove: (@MainActor @Sendable (AIPlanExecutor.ExecutionReport) -> Void)? = nil) {
        let allowedRoots = PrivacyGuard.enforcedAllowedRoots(for: plan, settings: state.settings.ai)
        let validated = PrivacyGuard.validatePlan(plan, settings: state.settings.ai, allowedRoots: allowedRoots)
        guard !validated.operations.isEmpty else {
            state.setStatus("当前规划没有可执行的安全文件变更（已屏蔽敏感路径）", severity: .info)
            return
        }
        if ghostDiffWindow != nil {
            pendingGhostDiffQueue.append(PendingGhostDiffRequest(plan: plan, onAfterApprove: onAfterApprove))
            state.setStatus("已加入 Ghost-Diff 审批队列（待处理 \(pendingGhostDiffQueue.count) 项）", severity: .info)
            return
        }
        showGhostDiffWindow(for: validated, onAfterApprove: onAfterApprove)
    }

    private func presentNextQueuedGhostDiff() {
        while !pendingGhostDiffQueue.isEmpty {
            let next = pendingGhostDiffQueue.removeFirst()
            let allowedRoots = PrivacyGuard.enforcedAllowedRoots(for: next.plan, settings: state.settings.ai)
            let validated = PrivacyGuard.validatePlan(next.plan, settings: state.settings.ai, allowedRoots: allowedRoots)
            guard !validated.operations.isEmpty else {
                continue
            }
            showGhostDiffWindow(for: validated, onAfterApprove: next.onAfterApprove)
            return
        }
    }

    private func showGhostDiffWindow(for validated: AIActionPlan, onAfterApprove: (@MainActor @Sendable (AIPlanExecutor.ExecutionReport) -> Void)?) {
        let ctrl = GhostDiffWindowController(plan: validated)
        ctrl.onOpenAIPreferences = { [weak self] in
            self?.showPreferences(page: .ai)
        }
        ctrl.onApprove = { [weak self] approvedPlan in
            guard let self else { return }
            let journal = self.state.aiCoordinator.journal
            let aiSettings = self.state.settings.ai
            self.state.setStatus("正在执行批准的 \(approvedPlan.approvedCount) 项文件变更…", severity: .info)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let report = AIPlanExecutor.execute(
                    plan: approvedPlan,
                    journal: journal,
                    settings: aiSettings
                )
                DispatchQueue.main.async {
                    guard let self else { return }
                    if report.errors.isEmpty {
                        self.state.setStatus("已执行 \(report.succeededCount) 项变更并写入时间轴（可随时回滚）", severity: .success)
                    } else {
                        self.state.setStatus("完成 \(report.succeededCount) 项，失败 \(report.errors.count) 项", severity: .error)
                        self.presentExecutionErrorSheet(report: report, originalPlan: approvedPlan)
                    }
                    onAfterApprove?(report)
                    self.refresh()
                }
            }
        }
        ghostDiffWindow = ctrl
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
    }

    /// Builds a deterministic, local Downloads Tidy plan and opens `GhostDiffWindowController`.
    /// Approved plans commit to `TransactionJournal` and bridge into `UndoService` for instant `⌘Z` rollback.
    public func tidyDownloads(in directory: URL? = nil) {
        let targetDir =
            directory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        let aiSettings = state.settings.ai

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = DownloadsTidyPlanner.buildPlan(in: targetDir, settings: aiSettings)
            DispatchQueue.main.async {
                guard let self else { return }
                guard !result.plan.operations.isEmpty else {
                    if result.summary.totalSkippedProtectedCount > 0 {
                        let msg = String(
                            format: GotooL10n.text(
                                "downloadsTidy.status.allSkipped",
                                defaultValue: "Downloads is tidy (%d recent or active downloads protected)."
                            ),
                            result.summary.totalSkippedProtectedCount
                        )
                        self.state.setStatus(msg, severity: .info)
                    } else {
                        self.state.setStatus(
                            GotooL10n.text(
                                "downloadsTidy.status.nothingToTidy",
                                defaultValue: "Downloads is already tidy — no loose files to organize."
                            ),
                            severity: .info
                        )
                    }
                    return
                }

                let planTitle = result.plan.title
                self.presentGhostDiff(for: result.plan) { [weak self] report in
                    guard let self else { return }
                    if let txID = report.transactionID {
                        self.state.undoService.record(.journalTransaction(id: txID, label: planTitle))
                        if report.errors.isEmpty {
                            let undoHint = self.state.binding(for: .undo).displayString
                            let statusMsg = String(
                                format: GotooL10n.text(
                                    "downloadsTidy.status.completedUndoReady",
                                    defaultValue: "Tidied %d items into kind folders — Press %@ to Undo"
                                ),
                                report.succeededCount,
                                undoHint
                            )
                            self.state.setStatus(statusMsg, severity: .success)
                        }
                    }
                }
            }
        }
    }

    internal func presentExecutionErrorSheet(report: AIPlanExecutor.ExecutionReport, originalPlan: AIActionPlan) {
        guard !report.failedOperations.isEmpty else { return }
        executionErrorSheet?.close()
        let sheet = AIExecutionErrorSheetController(report: report, originalPlan: originalPlan)
        sheet.onRetryFailed = { [weak self] retryPlan in
            self?.executionErrorSheet = nil
            self?.presentGhostDiff(for: retryPlan)
        }
        sheet.onClose = { [weak self] in
            self?.executionErrorSheet = nil
        }
        executionErrorSheet = sheet
        if let mainFrame = window?.frame, let sheetWin = sheet.window {
            let x = mainFrame.maxX - sheetWin.frame.width - 20
            let y = mainFrame.minY + 36
            sheetWin.setFrameOrigin(NSPoint(x: max(mainFrame.minX + 16, x), y: max(mainFrame.minY + 16, y)))
        }
        sheet.showWindow(nil)
        sheet.window?.makeKeyAndOrderFront(nil)
    }

    private func syncAIStorageHealthUI(_ health: AIWorkspaceCoordinator.StorageHealth) {
        let visiblePanes = state.activeTab?.panes ?? []
        switch health {
        case .healthy:
            statusBar.clearInlineAction()
            for pane in visiblePanes {
                workspaceGrid.paneView(for: pane.id)?.browserView.spatialView.setStorageDegradedNotice(nil)
            }
            lastSpatialClusterKeyByPane.removeAll()
            if let tab = state.activeTab {
                refreshSpatialClustersIfNeeded(tab: tab)
            }
        case .degraded(let reason):
            for pane in visiblePanes {
                if let spatialView = workspaceGrid.paneView(for: pane.id)?.browserView.spatialView {
                    spatialView.onRetryStorageInit = { [weak self] in
                        self?.retryAIStorageInitialization()
                    }
                    spatialView.setStorageDegradedNotice(reason)
                }
            }
        }
    }

    @discardableResult
    public func retryAIStorageInitialization() -> Bool {
        let ok = state.aiCoordinator.retryStorageInitialization()
        if ok {
            statusBar.clearInlineAction()
            state.setStatus("本地语义索引库已重新连接", severity: .success)
            if let dir = state.activePane?.currentURL, dir.isFileURL {
                state.aiCoordinator.scheduleBackgroundIndex(for: dir, settings: state.settings.ai, force: false)
            }
        } else if let reason = state.aiCoordinator.storageHealth.errorMessage {
            state.setStatus("索引库重试失败：\(reason)", severity: .error)
            statusBar.setInlineAction(title: "重试", tooltip: "重新连接本地语义索引库") { [weak self] in
                self?.retryAIStorageInitialization()
            }
        }
        return ok
    }

    public func toggleBottomAIPanel(_ targetMode: BottomAIPanelMode) {
        if bottomAIPanelVisible && bottomAIPanel.mode == targetMode {
            hideBottomAIPanel()
        } else {
            openBottomAIPanel(targetMode)
        }
    }

    public func openBottomAIPanel(_ targetMode: BottomAIPanelMode) {
        switch targetMode {
        case .inbox:
            showAutoInbox()
        case .dedupe:
            showDedupeStudio()
        case .timeline:
            showTransactionTimeline()
        }
    }

    public func hideBottomAIPanel() {
        guard bottomAIPanelVisible else { return }
        dedupeWindow?.cancelActiveScan()
        cancelBottomAIPanelAnimation()
        pendingBottomAICollapse = false
        bottomAIPanel.setCollapsePreviewActive(false)
        bottomAIPanelVisible = false
        let startH =
            bottomAIPanel.bounds.height > 0
            ? bottomAIPanel.bounds.height
            : min(maxBottomAIPanelHeight(), max(BottomAIPanelView.minHeight, CGFloat(state.settings.bottomAIPanelHeight)))
        animateBottomAIPanel(
            from: startH,
            to: 0,
            startAlpha: bottomAIPanel.alphaValue,
            targetAlpha: 0.0,
            hidingOnComplete: true,
            animated: true
        )
        syncStatusBarOnly()
        syncBottomAIPanelDirectoryContext()
        bottomAIPanel.announcementService.announce(
            "已收起底部面板",
            priority: .medium,
            channel: .bottomAIPanel,
            element: window ?? bottomAIPanel
        )
        if let activePV = workspaceGrid.activePaneView(for: state.activeTab) {
            window?.makeFirstResponder(activePV.browserView)
        }
        rebuildKeyViewLoop()
    }

    public func toggleBottomAIPanelExpanded() {
        guard bottomAIPanelVisible else { return }
        let maxH = maxBottomAIPanelHeight()
        let expandedTarget = min(maxH, max(360, round(maxH * 0.80)))
        let currentH =
            liveBottomAIPanelHeight
            ?? (bottomAIPanel.bounds.height > 0 ? bottomAIPanel.bounds.height : CGFloat(state.settings.bottomAIPanelHeight))

        let targetH: CGFloat
        if isBottomAIPanelExpanded || currentH >= expandedTarget - 16 {
            let fallback =
                (lastNonExpandedBottomAIHeight >= BottomAIPanelView.minHeight && lastNonExpandedBottomAIHeight < expandedTarget - 20)
                ? lastNonExpandedBottomAIHeight
                : BottomAIPanelView.defaultHeight
            targetH = min(maxH, max(BottomAIPanelView.minHeight, round(fallback)))
            isBottomAIPanelExpanded = false
        } else {
            lastNonExpandedBottomAIHeight = min(maxH, max(BottomAIPanelView.minHeight, round(currentH)))
            targetH = expandedTarget
            isBottomAIPanelExpanded = true
        }
        bottomAIPanel.setExpandedState(isBottomAIPanelExpanded)
        state.updateSettings { $0.bottomAIPanelHeight = Double(targetH) }
        animateBottomAIPanel(
            from: currentH,
            to: targetH,
            startAlpha: 1.0,
            targetAlpha: 1.0,
            hidingOnComplete: false,
            animated: true
        )
    }

    public func simulateBottomAIPanelResizeForTesting(proposedHeight: CGFloat, ended: Bool) {
        handleBottomAIPanelResize(proposedHeight: proposedHeight, ended: ended)
    }

    private func presentBottomAIPanel(mode: BottomAIPanelMode, contextText: String = "") {
        switch mode {
        case .timeline:
            state.markAIAutoActionsSeen()
        case .inbox:
            state.markAIInboxErrorsSeen()
        case .dedupe:
            break
        }
        let wasVisible = bottomAIPanelVisible
        let wasAnimatingH = bottomAIAnimState != nil ? (liveBottomAIPanelHeight ?? 0) : 0
        cancelBottomAIPanelAnimation()
        pendingBottomAICollapse = false
        bottomAIPanel.setCollapsePreviewActive(false)
        bottomAIPanel.updatePendingInboxCount(state.cachedPendingInboxCount)
        let resolvedContext = contextText.isEmpty ? (state.activePane.map(resolvedWindowTitle(for:)) ?? "") : contextText
        bottomAIPanel.setContextText(resolvedContext)
        bottomAIPanel.setMode(mode, notify: false)
        if state.settings.bottomAIPanelMode != mode {
            state.updateSettings { $0.bottomAIPanelMode = mode }
        }
        if !wasVisible {
            bottomAIPanelVisible = true
        }
        let maxH = maxBottomAIPanelHeight()
        let targetH = min(maxH, max(BottomAIPanelView.minHeight, CGFloat(state.settings.bottomAIPanelHeight)))
        updateBottomAIExpandedFlag(for: targetH, maxH: maxH, announce: false)
        bottomAIPanel.setExpandedState(isBottomAIPanelExpanded, announce: false)
        if !wasVisible {
            bottomAIPanel.announcementService.announce(
                "已打开底部面板：\(mode.title)",
                priority: .medium,
                channel: .bottomAIPanel,
                element: window ?? bottomAIPanel
            )
            animateBottomAIPanel(
                from: wasAnimatingH,
                to: targetH,
                startAlpha: wasAnimatingH > 0 ? bottomAIPanel.alphaValue : 0.25,
                targetAlpha: 1.0,
                hidingOnComplete: false,
                animated: true
            )
        } else {
            liveBottomAIPanelHeight = nil
            bottomAIPanel.alphaValue = 1.0
            layoutRightColumn()
            bottomAIPanel.layoutSubtreeIfNeeded()
        }
        syncStatusBarOnly()
        syncBottomAIPanelDirectoryContext()
        rebuildKeyViewLoop()
    }

    private func updateBottomAIExpandedFlag(for height: CGFloat, maxH: CGFloat, announce: Bool = true) {
        let expandedTarget = min(maxH, max(360, round(maxH * 0.80)))
        isBottomAIPanelExpanded = (expandedTarget > BottomAIPanelView.defaultHeight + 24) && (height >= expandedTarget - 16)
        if !isBottomAIPanelExpanded {
            lastNonExpandedBottomAIHeight = height
        }
        bottomAIPanel.setExpandedState(isBottomAIPanelExpanded, announce: announce)
    }

    private func cancelBottomAIPanelAnimation() {
        bottomAIAnimTimer?.cancel()
        bottomAIAnimTimer = nil
        bottomAIAnimState = nil
    }

    private func commitBottomAIPanelAnimation(hidingOnComplete: Bool) {
        cancelBottomAIPanelAnimation()
        liveBottomAIPanelHeight = nil
        bottomAIPanel.alphaValue = 1.0
        if hidingOnComplete {
            bottomAIPanelVisible = false
        }
        layoutRightColumn()
        if !hidingOnComplete {
            bottomAIPanel.layoutSubtreeIfNeeded()
        }
    }

    private func stepBottomAIPanelAnimation() {
        guard let anim = bottomAIAnimState else {
            cancelBottomAIPanelAnimation()
            return
        }
        let elapsed = Date().timeIntervalSince(anim.startDate)
        let progress = min(1.0, elapsed / anim.duration)
        if progress >= 1.0 {
            commitBottomAIPanelAnimation(hidingOnComplete: anim.hidingOnComplete)
            return
        }
        let eased = CGFloat(1.0 - pow(1.0 - progress, 3.0))
        liveBottomAIPanelHeight = anim.startH + (anim.targetH - anim.startH) * eased
        bottomAIPanel.alphaValue = anim.startAlpha + (anim.targetAlpha - anim.startAlpha) * eased
        layoutRightColumn()
    }

    private func animateBottomAIPanel(
        from startH: CGFloat,
        to targetH: CGFloat,
        startAlpha: CGFloat,
        targetAlpha: CGFloat,
        hidingOnComplete: Bool,
        animated: Bool
    ) {
        cancelBottomAIPanelAnimation()
        let dur = animated ? state.settings.motionSpeed.effectiveDuration : 0
        if dur <= 0 || window?.isVisible != true || abs(targetH - startH) <= 1.0 {
            commitBottomAIPanelAnimation(hidingOnComplete: hidingOnComplete)
            return
        }
        let animDuration = min(0.22, max(0.14, dur))
        liveBottomAIPanelHeight = startH
        bottomAIPanel.alphaValue = startAlpha
        bottomAIAnimState = (
            startDate: Date(),
            duration: animDuration,
            startH: startH,
            targetH: targetH,
            startAlpha: startAlpha,
            targetAlpha: targetAlpha,
            hidingOnComplete: hidingOnComplete
        )
        layoutRightColumn()
        let timer = DispatchSource.makeTimerSource(flags: [], queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(16), repeating: .milliseconds(16))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.stepBottomAIPanelAnimation()
            }
        }
        bottomAIAnimTimer = timer
        timer.resume()
    }

    private func handleBottomAIPanelResize(proposedHeight: CGFloat, ended: Bool) {
        guard bottomAIPanelVisible else { return }
        cancelBottomAIPanelAnimation()
        let maxAIH = maxBottomAIPanelHeight()

        if !ended {
            if proposedHeight < BottomAIPanelView.collapseThresholdHeight {
                pendingBottomAICollapse = true
                liveBottomAIPanelHeight = BottomAIPanelView.minHeight
                bottomAIPanel.setCollapsePreviewActive(true)
            } else {
                pendingBottomAICollapse = false
                bottomAIPanel.setCollapsePreviewActive(false)
                let clamped = min(maxAIH, max(BottomAIPanelView.minHeight, round(proposedHeight)))
                liveBottomAIPanelHeight = clamped
            }
            layoutRightColumn()
            return
        }

        bottomAIPanel.setCollapsePreviewActive(false)
        if pendingBottomAICollapse || proposedHeight < BottomAIPanelView.collapseThresholdHeight {
            pendingBottomAICollapse = false
            liveBottomAIPanelHeight = nil
            hideBottomAIPanel()
            return
        }
        let clamped = min(maxAIH, max(BottomAIPanelView.minHeight, round(proposedHeight)))
        liveBottomAIPanelHeight = nil
        updateBottomAIExpandedFlag(for: clamped, maxH: maxAIH)
        state.updateSettings { $0.bottomAIPanelHeight = Double(clamped) }
        layoutRightColumn()
    }

    private func syncBottomAIPanelDirectoryContext() {
        if bottomAIPanelVisible, let pane = state.activePane {
            bottomAIPanel.setContextText(resolvedWindowTitle(for: pane))
        }
        guard bottomAIPanelVisible,
            bottomAIPanel.mode == .dedupe,
            let activeDir = state.activePane?.currentURL,
            activeDir.isFileURL
        else {
            dedupeWindow?.setPendingDirectoryHint(nil)
            return
        }
        dedupeWindow?.setPendingDirectoryHint(activeDir)
    }

    public func showTransactionTimeline() {
        guard let journal = state.aiCoordinator.journal else {
            state.setStatus("事务日志尚未初始化", severity: .error)
            return
        }
        if let existing = timelineWindow {
            existing.reload()
            bottomAIPanel.mountContentView(existing.rootView, for: .timeline)
            bottomAIPanel.mountHeaderAccessory(existing.embeddedHeaderAccessoryView, for: .timeline)
        } else {
            let ctrl = TransactionTimelineWindowController(journal: journal, embedded: true)
            ctrl.onRolledBack = { [weak self] msg in
                self?.state.setStatus(msg, severity: .success, announce: false)
                self?.refresh()
            }
            ctrl.onRequestClose = { [weak self] in
                self?.hideBottomAIPanel()
            }
            timelineWindow = ctrl
            bottomAIPanel.mountContentView(ctrl.rootView, for: .timeline)
            bottomAIPanel.mountHeaderAccessory(ctrl.embeddedHeaderAccessoryView, for: .timeline)
        }
        presentBottomAIPanel(mode: .timeline)
    }

    public func promptAIOrganizeActiveFolder() {
        guard let pane = state.activePane,
            !pane.isSearching,
            pane.activeServerID == nil,
            pane.activeCloudAccountID == nil,
            pane.currentURL.isFileURL
        else { return }
        palette.open(
            relativeTo: window,
            activeEntries: pane.entries,
            initialQuery: "> ",
            activeDirectory: pane.currentURL
        )
    }

    public func cancelActiveAIIntent() {
        activeAIIntentTask?.cancel()
        activeAIIntentTask = nil
        aiIntentGeneration &+= 1
        toolbarView.setAIActivity(false)
        statusBar.clearInlineAction()
        state.setStatus("已取消 AI 规划", severity: .info)
    }

    public func runAIIntent(_ intent: String, customCommand: CustomAICommand? = nil) {
        guard let pane = state.activePane else { return }
        let rawIntent = intent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawIntent.isEmpty else { return }

        let targetDir = pane.currentURL
        let selection = activeSelection
        let urls = selection.isEmpty ? pane.entries.map(\.url) : selection.map(\.url)
        let policyURLs = urls.isEmpty ? [targetDir] : urls

        // Persist only the raw prompt template and target folder metadata (never file contents or clipboard snapshots).
        state.updateSettings { settings in
            settings.ai.recordPromptHistory(rawIntent, targetFolder: targetDir)
        }

        let expandedIntent = AIPromptTemplateExpander.expand(
            rawIntent,
            folder: targetDir,
            selection: selection,
            stash: state.stashEntries
        )

        if activeAIIntentTask != nil {
            activeAIIntentTask?.cancel()
            activeAIIntentTask = nil
        }
        aiIntentGeneration &+= 1
        let gen = aiIntentGeneration
        let baseSettings = state.settings.ai
        let effectiveSettings = customCommand?.effectiveAISettings(base: baseSettings, targetURLs: policyURLs) ?? baseSettings
        let plannerOverride = aiIntentPlannerOverrideForTesting
        let statusTitle = customCommand?.title.isEmpty == false ? customCommand!.title : rawIntent

        toolbarView.setAIActivity(true)
        statusBar.setInlineAction(title: "取消", tooltip: "取消当前 AI 规划任务") { [weak self] in
            self?.cancelActiveAIIntent()
        }
        state.setStatus("AI 正在生成 Ghost-Diff 规划：\(statusTitle)…", severity: .info)
        activeAIIntentTask = Task { [weak self] in
            guard let self else { return }
            let plan: AIActionPlan
            if let plannerOverride {
                plan = await plannerOverride(expandedIntent, targetDir, urls)
            } else {
                plan = await self.state.aiCoordinator.planOrganization(
                    intent: expandedIntent,
                    targetDirectory: targetDir,
                    urls: urls,
                    origin: .intentOmnibar,
                    settings: effectiveSettings
                )
            }
            await MainActor.run {
                guard !Task.isCancelled, self.aiIntentGeneration == gen else { return }
                self.activeAIIntentTask = nil
                self.toolbarView.setAIActivity(false)
                self.statusBar.clearInlineAction()
                self.presentGhostDiff(for: plan)
            }
        }
    }

    public func showSmartClean() {
        if let existing = smartCleanWindow {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            existing.runScan()
            return
        }
        let ctrl = SmartCleanWindowController(undoService: state.undoService)
        ctrl.onRevealURL = { [weak self] url in
            guard let self, let pane = self.state.activePane else { return }
            let parent = url.deletingLastPathComponent()
            if pane.currentURL.standardizedFileURL.path != parent.standardizedFileURL.path {
                self.navigatePane(pane.id, to: parent)
            }
            let sel: Set<URL> = [url]
            self.state.updatePane(id: pane.id) { $0.selection = sel }
            self.workspaceGrid.paneView(for: pane.id)?.browserView.selectURLs(sel)
            self.syncWorkspace()
        }
        ctrl.onEmptyTrash = { [weak self] in
            self?.emptyTrash(confirm: true)
        }
        ctrl.onUninstallApp = { [weak self] appURL in
            guard let self else { return }
            let entry = FileService.makeEntry(for: appURL)
            self.uninstallApps(entries: [entry], mode: .moveToTrash)
        }
        ctrl.onCleanCompleted = { [weak self] result in
            guard let self else { return }
            if let err = result.errorMessage {
                let inlineError = err.replacingOccurrences(of: "\n", with: "; ")
                if !result.trashedPairs.isEmpty {
                    let msg = String(
                        format: GotooL10n.text(
                            "smartClean.status.partialCleanSummary",
                            defaultValue: "Moved %d items (%@) to Trash (⌘Z to Undo; Empty Trash to free space) · Failed: %@"
                        ),
                        result.trashedPairs.count,
                        FileSizeFormatter.formatSystem(result.reclaimedBytes),
                        inlineError
                    )
                    self.state.setStatus(msg, severity: .error)
                } else {
                    self.state.setStatus(inlineError, severity: .error)
                }
            } else if !result.trashedPairs.isEmpty {
                let msg = String(
                    format: GotooL10n.text(
                        "smartClean.status.cleanedSummary",
                        defaultValue: "Moved %d items (%@) to Trash · Empty Trash to free space (⌘Z to Undo)"
                    ),
                    result.trashedPairs.count,
                    FileSizeFormatter.formatSystem(result.reclaimedBytes)
                )
                self.state.setStatus(msg, severity: .success)
            } else if !result.skippedPaths.isEmpty {
                let msg = String(
                    format: GotooL10n.text(
                        "smartClean.status.skippedOnlySummary",
                        defaultValue: "%d selected items were already removed or unavailable — nothing moved to Trash"
                    ),
                    result.skippedPaths.count
                )
                self.state.setStatus(msg, severity: .info)
            }
            self.timelineWindow?.reload()
            self.refresh()
        }
        smartCleanWindow = ctrl
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
    }

    public func showDedupeStudio(directory: URL? = nil, precomputedGroups: [DuplicateGroup]? = nil) {
        guard let dir = directory ?? state.activePane?.currentURL else { return }
        if let existing = dedupeWindow {
            existing.setDirectory(dir, precomputedGroups: precomputedGroups, rescan: precomputedGroups == nil)
            bottomAIPanel.mountContentView(existing.rootView, for: .dedupe)
            bottomAIPanel.mountHeaderAccessory(existing.embeddedHeaderAccessoryView, for: .dedupe)
        } else {
            let ctrl = DedupeStudioWindowController(directory: dir, precomputedGroups: precomputedGroups, embedded: true)
            ctrl.onProposePlan = { [weak self] plan in
                self?.presentGhostDiff(for: plan) { _ in
                    self?.timelineWindow?.reload()
                }
            }
            ctrl.onRevealURL = { [weak self] url in
                guard let self, let pane = self.state.activePane else { return }
                let parent = url.deletingLastPathComponent()
                if pane.currentURL.standardizedFileURL.path != parent.standardizedFileURL.path {
                    self.navigatePane(pane.id, to: parent)
                }
                let sel: Set<URL> = [url]
                self.state.updatePane(id: pane.id) { $0.selection = sel }
                self.workspaceGrid.paneView(for: pane.id)?.browserView.selectURLs(sel)
                self.syncWorkspace()
            }
            ctrl.onSwitchToActiveDirectory = { [weak self] nextDir in
                self?.showDedupeStudio(directory: nextDir)
            }
            ctrl.onRequestClose = { [weak self] in
                self?.hideBottomAIPanel()
            }
            dedupeWindow = ctrl
            bottomAIPanel.mountContentView(ctrl.rootView, for: .dedupe)
            bottomAIPanel.mountHeaderAccessory(ctrl.embeddedHeaderAccessoryView, for: .dedupe)
        }
        presentBottomAIPanel(mode: .dedupe)
    }

    public func showAutoInbox(tabIndex: Int = 0) {
        guard let engine = state.aiCoordinator.inboxEngine else {
            state.setStatus("自动收件箱引擎尚未就绪", severity: .error)
            return
        }
        if let existing = autoInboxWindow {
            existing.reloadData()
            existing.switchTab(tabIndex)
            bottomAIPanel.mountContentView(existing.rootView, for: .inbox)
            bottomAIPanel.mountHeaderAccessory(existing.embeddedHeaderAccessoryView, for: .inbox)
        } else {
            let ctrl = AutoInboxRulesWindowController(engine: engine, embedded: true)
            ctrl.switchTab(tabIndex)
            ctrl.onProposePlan = { [weak self] plan in
                self?.presentGhostDiff(for: plan) { _ in
                    self?.timelineWindow?.reload()
                }
            }
            ctrl.onProposePendingPlan = { [weak self, weak engine] plan, itemOperationIDs in
                self?.presentGhostDiff(for: plan) { report in
                    guard let self, let engine else { return }
                    _ = try? engine.dismissSucceededPendingItems(
                        itemOperationIDs: itemOperationIDs,
                        succeededOperationIDs: report.succeededOperationIDs
                    )
                    self.state.cachedPendingInboxCount = engine.pendingCount()
                    self.autoInboxWindow?.reloadData()
                    self.timelineWindow?.reload()
                }
            }
            ctrl.onPendingChanged = { [weak self] in
                guard let self else { return }
                self.state.cachedPendingInboxCount = engine.pendingCount()
            }
            ctrl.onRulesChanged = { [weak self] in
                guard let self else { return }
                self.state.cachedPendingInboxCount = engine.pendingCount()
                self.state.aiCoordinator.refreshAutoInboxWatchers(
                    settings: self.state.settings.ai,
                    evaluateNewlyWatched: true
                )
            }
            ctrl.onAutoExecutionCompleted = { [weak self] summary in
                guard let self else { return }
                if summary.succeededCount > 0 {
                    self.state.recordAIAutoExecution(succeededCount: summary.succeededCount)
                }
                let message = Self.formatAutoExecutionStatusMessage(summary)
                let severity: StatusSeverity = summary.errors.isEmpty ? (summary.succeededCount > 0 ? .success : .info) : .error
                self.state.setStatus(message, severity: severity, category: .aiAutomation)
                self.timelineWindow?.reload()
            }
            ctrl.onRequestClose = { [weak self] in
                self?.hideBottomAIPanel()
            }
            autoInboxWindow = ctrl
            bottomAIPanel.mountContentView(ctrl.rootView, for: .inbox)
            bottomAIPanel.mountHeaderAccessory(ctrl.embeddedHeaderAccessoryView, for: .inbox)
        }
        presentBottomAIPanel(mode: .inbox)
    }

    internal static func formatAutoExecutionStatusMessage(
        _ summary: AIWorkspaceCoordinator.AutoExecutionSummary
    ) -> String {
        let base =
            "自动收件箱已执行：成功 \(summary.succeededCount) 项 · 跳过 \(summary.skippedCount) 项 · 失败 \(summary.errors.count) 项"
        guard let firstError = summary.errors.first else { return base }
        if summary.errors.count > 1 {
            return "\(base)（首个错误：\(firstError)，另 \(summary.errors.count - 1) 项）"
        }
        return "\(base)（\(firstError)）"
    }

    public func findSimilarForSelection() {
        guard let target = activeSelection.first, let pane = state.activePane else {
            state.setStatus("请先选择一个图片或文件", severity: .info)
            return
        }
        let pid = pane.id
        let isLocalDirectory =
            !pane.isSearching
            && pane.activeServerID == nil
            && pane.activeCloudAccountID == nil
            && pane.currentURL.isFileURL

        if !target.isImage && isLocalDirectory {
            let directory = pane.currentURL
            if pane.viewMode != .spatial {
                state.updatePane(id: pid) { p in
                    p.viewMode = .spatial
                }
                syncWorkspace()
                syncToolbarAndStatus()
            }
            if let spatialView = workspaceGrid.paneView(for: pid)?.browserView.spatialView {
                if spatialView.submode == .relationMap {
                    spatialView.selectURLs([target.url])
                } else {
                    spatialView.selectURLs([target.url])
                    spatialView.setSubmode(.relationMap)
                }
            } else {
                refreshSpatialRelations(paneID: pid, focus: target, directory: directory)
            }
            state.setStatus("已在空间关联星图中聚焦「\(target.name)」", severity: .info)
            return
        }

        let reqToken = UUID()
        similarSearchToken = reqToken
        let scopeDir = pane.currentURL
        toolbarView.setAIActivity(true)
        Task { [weak self] in
            guard let self else { return }
            let results: [FileEntry]
            let title: String
            if target.isImage {
                let hits = await self.state.aiCoordinator.findSimilarImages(to: target.url, limit: 24)
                results = await Task.detached(priority: .userInitiated) {
                    hits.map { FileService.makeEntry(for: $0.url) }
                }.value
                title = "视觉相似于 \(target.name)"
            } else {
                let edges = await self.state.aiCoordinator.findRelatedFiles(
                    to: target.url,
                    inDirectory: scopeDir,
                    limit: 24
                )
                results = await Task.detached(priority: .userInitiated) {
                    edges.map { FileService.makeEntry(for: $0.targetURL) }
                }.value
                title = "语义关联 \(target.name)"
            }
            await MainActor.run {
                self.toolbarView.setAIActivity(false)
                guard self.similarSearchToken == reqToken else { return }
                self.state.updatePane(id: pid) { p in
                    p.isSearching = true
                    p.searchQuery = title
                    p.loadState = .idle
                    p.entries = [target] + results
                }
                self.syncWorkspace()
                self.syncToolbarAndStatus()
                self.state.setStatus("找到 \(results.count) 个与「\(target.name)」相似或关联项目", severity: .info)
            }
        }
    }

    public func promptSaveWorkspace() {
        let initialName = state.activeWorkspace?.name ?? "我的工作区"
        let iconName = state.activeWorkspace?.iconName ?? SavedWorkspace.defaultIconName
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard
                let name = await self.promptTextSheet(
                    title: "保存当前工作区",
                    message: "将所有标签页、分栏与窗口布局保存为命名工作区",
                    initial: initialName
                )
            else { return }
            self.saveCurrentWorkspace(
                name: name,
                iconName: iconName
            )
        }
    }

    // MARK: - 工作区切换、布局记忆与变动恢复

    public func captureCurrentWindowLayout() -> WorkspaceWindowLayout {
        let rawSidebarW: Double =
            (sidebarVisible && !sidebarView.isCompactRail && sidebarView.bounds.width >= DesignTokens.sidebarMinWidth)
            ? Double(sidebarView.bounds.width)
            : state.settings.sidebarWidth
        let savedSidebarW = max(Double(DesignTokens.sidebarMinWidth), min(Double(DesignTokens.sidebarMaxWidth), rawSidebarW))
        let rawPreviewW: Double =
            (previewVisible && !isCompactWindowMode && !isAutoCompactColumnsMode
                && rightPanelContainer.bounds.width >= DesignTokens.previewCompactIconOnlyThreshold)
            ? Double(rightPanelContainer.bounds.width)
            : state.settings.previewWidth
        let savedPreviewW = max(Double(DesignTokens.previewOptimalMinWidth), min(Double(DesignTokens.previewMaxWidth), rawPreviewW))
        let savedCompactRail = isAutoCompactColumnsMode ? state.settings.sidebarCompactRail : sidebarView.isCompactRail
        let savedPreviewCompact = isAutoCompactColumnsMode ? state.settings.previewCompactWidth : isRightPanelCompactMin
        let activeTabIdx = state.activeTabIndex ?? 0
        let frame =
            (window != nil && !(window!.styleMask.contains(.fullScreen)))
            ? SavedWindowFrame(rect: window!.frame)
            : nil
        return WorkspaceWindowLayout(
            windowFrame: frame,
            showSidebar: sidebarVisible,
            sidebarWidth: savedSidebarW,
            sidebarCompactRail: savedCompactRail,
            showPreview: previewVisible,
            previewWidth: savedPreviewW,
            previewCompactWidth: savedPreviewCompact,
            rightPanelMode: rightPanelMode,
            showStash: stashVisible,
            activeTabIndex: activeTabIdx
        )
    }

    public func applyWorkspaceWindowLayout(
        _ layout: WorkspaceWindowLayout,
        preserveDesktopColumnPreferences: Bool = false
    ) {
        cancelSidebarSnapAnimation()
        isApplyingWorkspaceLayout = true
        defer { isApplyingWorkspaceLayout = false }

        let wasAutoCompactColumns = isAutoCompactColumnsMode
        if let savedFrame = layout.windowFrame,
            let window,
            !window.styleMask.contains(.fullScreen),
            !(preserveDesktopColumnPreferences && wasAutoCompactColumns)
        {
            let rect = Self.clampedWindowFrame(
                savedFrame.nsRect,
                minSize: window.minSize,
                visibleScreenFrame: (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            )
            window.setFrame(rect, display: true)
        }

        let targetSidebarW = max(Double(DesignTokens.sidebarMinWidth), min(Double(DesignTokens.sidebarMaxWidth), layout.sidebarWidth))
        let targetPreviewW = max(Double(DesignTokens.previewOptimalMinWidth), min(Double(DesignTokens.previewMaxWidth), layout.previewWidth))

        sidebarVisible = layout.showSidebar
        previewVisible = layout.showPreview
        rightPanelAutoOpenedFromFileSelection = false
        if PluginManager.shared.reloadGeneration == 0 {
            Task { @MainActor in
                await PluginManager.shared.ensureLoadedAsync()
            }
        }
        let enabledPlugins = PluginManager.shared.enabledRightPanelPlugins
        rightPanelContainer.syncPlugins(
            enabledPlugins,
            pluginSystemSettings: state.settings.pluginSystem,
            preferredPluginID: state.settings.pluginSystem.activeRightPanelPluginID,
            notifyOnFallback: false
        )
        if layout.rightPanelMode == .plugin && enabledPlugins.isEmpty {
            rightPanelMode = .preview
        } else {
            rightPanelMode = layout.rightPanelMode
        }
        stashVisible = layout.showStash
        stashOpenedByAutoDetect = false
        stashShelf.cancelAutoHideCountdown()

        let shouldPreserveDesktopWidths = preserveDesktopColumnPreferences || wasAutoCompactColumns || isAutoCompactColumnsMode
        state.updateSettings { s in
            s.showSidebar = layout.showSidebar
            s.showPreview = layout.showPreview
            if !shouldPreserveDesktopWidths {
                s.sidebarWidth = targetSidebarW
                s.sidebarCompactRail = layout.sidebarCompactRail
                s.previewWidth = targetPreviewW
                s.previewCompactWidth = layout.previewCompactWidth
            }
        }

        sidebarView.isHidden = !sidebarVisible
        rightPanelContainer.isHidden = !previewVisible
        rightPanelContainer.setContainerVisible(previewVisible)
        rightPanelContainer.setMode(rightPanelMode, notify: false)
        syncPreviewPanel()
        stashShelf.isHidden = !stashVisible
        toolbarView.setSidebarVisible(sidebarVisible)
        statusBar.setSidebarVisible(sidebarVisible)
        if !sidebarVisible {
            sidebarView.dismissCompactSearchPopoverIfNeeded()
        }

        layoutWindowSubtree()

        let finalCompact = layout.sidebarCompactRail || isAutoCompactColumnsMode
        isApplyingResponsiveLayout = true
        if sidebarVisible {
            let appliedW =
                finalCompact
                ? DesignTokens.sidebarCompactRailWidth
                : CGFloat(targetSidebarW)
            mainSplitView.setPosition(appliedW, ofDividerAt: 0)
        }
        mainSplitView.layoutSubtreeIfNeeded()
        sidebarView.setCompactRail(finalCompact)
        sidebarView.layoutSubtreeIfNeeded()
        isApplyingResponsiveLayout = false
        if !shouldPreserveDesktopWidths {
            hasCustomSidebarWidthOverride = !layout.sidebarCompactRail && abs(CGFloat(targetSidebarW) - optimalSidebarFullWidth()) > 2
        }
        layoutRightColumn()
        isApplyingRightPanelLayout = true
        if previewVisible {
            let divT = contentSplitView.dividerThickness
            let finalCompactRight = layout.previewCompactWidth || isAutoCompactColumnsMode
            let maxAllowed = max(effectivePreviewMinWidth, contentSplitView.bounds.width - effectiveCenterMinWidth - divT)
            let clampedW =
                finalCompactRight
                ? min(maxAllowed, effectivePreviewMinWidth)
                : min(maxAllowed, CGFloat(targetPreviewW))
            contentSplitView.setPosition(max(effectiveCenterMinWidth, contentSplitView.bounds.width - divT - clampedW), ofDividerAt: 0)
            contentSplitView.layoutSubtreeIfNeeded()
        } else {
            contentSplitView.adjustSubviews()
            contentSplitView.layoutSubtreeIfNeeded()
        }
        isApplyingRightPanelLayout = false
        syncBarColumnSplitMetrics()
        layoutWorkspaceSwitcher()
        toolbarView.setTrafficLightsLeadingInset(effectiveToolbarLeadingInset)
        syncSidebarZoomButton()
        if previewVisible && rightPanelMode == .terminal && window?.isVisible == true {
            let dir = activeLocalDirectoryForTerminal(override: nil) ?? FileManager.default.homeDirectoryForCurrentUser
            if !terminalPanel.isSessionRunning {
                terminalPanel.activate(
                    for: dir,
                    shell: state.settings.embeddedTerminalShell,
                    fontSize: CGFloat(state.settings.embeddedTerminalFontSize),
                    fontFamily: state.settings.terminalFontFamily,
                    forceChangeDirectory: false
                )
            } else {
                terminalPanel.updateActiveFolder(dir, autoFollow: state.settings.embeddedTerminalFollowFolder)
            }
        }
    }

    public func activateWorkspace(id: UUID) {
        let outgoingLayout = captureCurrentWindowLayout()
        state.performBatch {
            guard
                let result = state.activateWorkspaceWithDetails(
                    id: id,
                    outgoingWindowLayout: outgoingLayout,
                    useStashedTabs: true,
                    postDefaultStatus: false
                )
            else { return }
            if let wl = result.restoredWindowLayout {
                applyWorkspaceWindowLayout(
                    wl,
                    preserveDesktopColumnPreferences: result.restoredFromStash || isAutoCompactColumnsMode
                )
            }
            let statusText: String
            if result.restoredFromStash {
                statusText = String(
                    format: GotooL10n.text(
                        "workspace.status.switchedRestoredStashedFormat",
                        defaultValue: "Switched to workspace \"%@\" (restored stashed tabs)"
                    ),
                    result.workspace.name
                )
            } else {
                statusText = String(
                    format: GotooL10n.text(
                        "workspace.status.switchedFormat",
                        defaultValue: "Switched to workspace \"%@\""
                    ),
                    result.workspace.name
                )
            }
            let undoAction: StatusAction? =
                result.didCaptureUndo
                ? StatusAction(title: GotooL10n.text("common.undo", defaultValue: "Undo")) { [weak self] in
                    self?.undoLastWorkspaceTransition()
                }
                : nil
            state.setStatus(statusText, severity: .info, category: .general, action: undoAction, announce: true)
        }
    }

    @discardableResult
    public func deleteWorkspace(id: UUID) -> Bool {
        guard let record = state.deleteWorkspace(id: id) else { return false }
        syncWorkspaceSwitcher()
        let workspaceID = record.workspace.id
        let undoAction = StatusAction(
            title: GotooL10n.text("common.undo", defaultValue: "Undo")
        ) { [weak self] in
            self?.undoLastWorkspaceDeletion(expectedWorkspaceID: workspaceID)
        }
        state.setStatus(
            String(
                format: GotooL10n.text(
                    "workspace.status.deletedFormat",
                    defaultValue: "Deleted workspace \"%@\""
                ),
                record.workspace.name
            ),
            severity: .info,
            category: .general,
            action: undoAction,
            announce: true
        )
        return true
    }

    @discardableResult
    public func undoLastWorkspaceDeletion(expectedWorkspaceID: UUID? = nil) -> Bool {
        guard let restored = state.undoDeleteWorkspace(expectedWorkspaceID: expectedWorkspaceID) else {
            return false
        }
        syncWorkspaceSwitcher()
        state.setStatus(
            String(
                format: GotooL10n.text(
                    "workspace.status.restoredDeletedFormat",
                    defaultValue: "Restored workspace \"%@\""
                ),
                restored.name
            ),
            severity: .success,
            category: .general,
            action: nil,
            announce: true
        )
        return true
    }

    @discardableResult
    public func undoLastWorkspaceTransition() -> Bool {
        let outgoingLayout = captureCurrentWindowLayout()
        var restoredRecord: AppState.WorkspaceTransitionUndoRecord?
        state.performBatch {
            guard let record = state.undoWorkspaceTransition(outgoingWindowLayout: outgoingLayout) else {
                return
            }
            restoredRecord = record
            if let wl = record.previousSnapshot.windowLayout {
                applyWorkspaceWindowLayout(wl, preserveDesktopColumnPreferences: true)
            }
            let statusText: String
            switch record.kind {
            case .switchWorkspace:
                statusText = GotooL10n.text("workspace.status.undidSwitch", defaultValue: "Undid workspace switch")
            case .restoreWorkspace:
                statusText = GotooL10n.text("workspace.status.undidRestore", defaultValue: "Undid workspace restore")
            }
            state.setStatus(statusText, severity: .success, category: .general, action: nil, announce: true)
        }
        return restoredRecord != nil
    }

    public func switchToNextWorkspace() {
        let workspaces = state.settings.workspaces
        guard !workspaces.isEmpty else { return }
        if let activeID = state.settings.activeWorkspaceID,
            let idx = workspaces.firstIndex(where: { $0.id == activeID })
        {
            let nextIdx = (idx + 1) % workspaces.count
            activateWorkspace(id: workspaces[nextIdx].id)
        } else {
            activateWorkspace(id: workspaces[0].id)
        }
    }

    public func switchToPreviousWorkspace() {
        let workspaces = state.settings.workspaces
        guard !workspaces.isEmpty else { return }
        if let activeID = state.settings.activeWorkspaceID,
            let idx = workspaces.firstIndex(where: { $0.id == activeID })
        {
            let prevIdx = (idx - 1 + workspaces.count) % workspaces.count
            activateWorkspace(id: workspaces[prevIdx].id)
        } else {
            activateWorkspace(id: workspaces[workspaces.count - 1].id)
        }
    }

    public func switchToWorkspace(atIndex index: Int) {
        let workspaces = state.settings.workspaces
        guard workspaces.indices.contains(index) else { return }
        activateWorkspace(id: workspaces[index].id)
    }

    @discardableResult
    public func saveCurrentWorkspace(name: String, iconName: String = SavedWorkspace.defaultIconName) -> SavedWorkspace? {
        let layout = captureCurrentWindowLayout()
        let saved = state.saveCurrentWorkspace(name: name, iconName: iconName, windowLayout: layout)
        syncWorkspaceSwitcher()
        return saved
    }

    @discardableResult
    public func updateActiveWorkspace() -> SavedWorkspace? {
        let layout = captureCurrentWindowLayout()
        let updated = state.updateActiveWorkspace(windowLayout: layout)
        syncWorkspaceSwitcher()
        return updated
    }

    public func restoreWorkspaceChanges() {
        let outgoingLayout = captureCurrentWindowLayout()
        let hadOutgoingTabs = !state.tabs.isEmpty
        if let activeWS = state.activeWorkspace {
            let activeTabIndex = activeWS.windowLayout?.activeTabIndex ?? 0
            state.performBatch {
                state.revertToWorkspaceSnapshot(
                    tabs: activeWS.tabs,
                    activeTabIndex: activeTabIndex,
                    outgoingWindowLayout: outgoingLayout,
                    recordTransitionUndo: true,
                    clearActiveWorkspaceStash: true
                )
                if let wl = activeWS.windowLayout {
                    applyWorkspaceWindowLayout(wl, preserveDesktopColumnPreferences: isAutoCompactColumnsMode)
                }
                let undoAction: StatusAction? =
                    hadOutgoingTabs
                    ? StatusAction(title: GotooL10n.text("common.undo", defaultValue: "Undo")) { [weak self] in
                        self?.undoLastWorkspaceTransition()
                    }
                    : nil
                state.setStatus(
                    String(
                        format: GotooL10n.text(
                            "workspace.status.restoredSavedFormat",
                            defaultValue: "Restored workspace \"%@\" to saved layout"
                        ),
                        activeWS.name
                    ),
                    severity: .info,
                    category: .general,
                    action: undoAction,
                    announce: true
                )
            }
        } else if !sessionBaselineTabs.isEmpty {
            let activeTabIndex = sessionBaselineLayout?.activeTabIndex ?? 0
            state.performBatch {
                state.revertToWorkspaceSnapshot(
                    tabs: sessionBaselineTabs,
                    activeTabIndex: activeTabIndex,
                    outgoingWindowLayout: outgoingLayout,
                    recordTransitionUndo: true,
                    clearActiveWorkspaceStash: true
                )
                if let wl = sessionBaselineLayout {
                    applyWorkspaceWindowLayout(wl, preserveDesktopColumnPreferences: isAutoCompactColumnsMode)
                }
                let undoAction: StatusAction? =
                    hadOutgoingTabs
                    ? StatusAction(title: GotooL10n.text("common.undo", defaultValue: "Undo")) { [weak self] in
                        self?.undoLastWorkspaceTransition()
                    }
                    : nil
                state.setStatus(
                    GotooL10n.text("workspace.status.restoredBaseline", defaultValue: "Restored initial window layout"),
                    severity: .info,
                    category: .general,
                    action: undoAction,
                    announce: true
                )
            }
        }
    }

    public func currentWorkspaceChangeSummary() -> WorkspaceChangeSummary {
        let currentLayout = captureCurrentWindowLayout()
        if let activeWS = state.activeWorkspace {
            var expectedLayout = activeWS.windowLayout
            if let savedFrame = expectedLayout?.windowFrame,
                let window,
                !window.styleMask.contains(.fullScreen)
            {
                let clamped = Self.clampedWindowFrame(
                    savedFrame.nsRect,
                    minSize: window.minSize,
                    visibleScreenFrame: (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
                )
                expectedLayout?.windowFrame = SavedWindowFrame(rect: clamped)
            }
            return state.workspaceChangeSummary(
                against: activeWS.tabs,
                savedLayout: expectedLayout,
                currentLayout: currentLayout
            )
        }
        if !sessionBaselineTabs.isEmpty {
            var baselineLayout = sessionBaselineLayout
            baselineLayout?.windowFrame = nil
            return state.workspaceChangeSummary(
                against: sessionBaselineTabs,
                savedLayout: baselineLayout,
                currentLayout: currentLayout
            )
        }
        return WorkspaceChangeSummary()
    }

    private func currentLayoutSummaryText() -> String {
        let tabCount = max(1, state.tabs.count)
        let firstLayout = state.activeTab?.layout.displayName ?? PaneLayout.single.displayName
        var parts: [String] = ["\(tabCount) 标签", firstLayout]
        var panels: [String] = []
        if sidebarVisible { panels.append("侧栏") }
        if previewVisible {
            switch rightPanelMode {
            case .terminal:
                panels.append("终端")
            case .plugin:
                panels.append("插件")
            case .preview:
                panels.append("检查器")
            }
        }
        if stashVisible { panels.append("暂存架") }
        if !panels.isEmpty {
            parts.append(panels.joined(separator: "/"))
        }
        return parts.joined(separator: " · ")
    }

    public func syncWorkspaceSwitcher() {
        workspaceSwitcherSyncDebounceWork?.cancel()
        workspaceSwitcherSyncDebounceWork = nil
        pruneRemoteSessionsWork?.cancel()
        pruneRemoteSessionsWork = nil
        workspaceSwitcherSyncCountForTesting += 1
        let summary = currentWorkspaceChangeSummary()
        if let activeWS = state.activeWorkspace {
            workspaceSwitcher.configure(
                title: activeWS.name,
                iconName: activeWS.iconName,
                isNamedWorkspace: true,
                isModified: summary.hasChanges,
                changeHint: summary.hasChanges ? summary.shortDescription : nil
            )
        } else {
            workspaceSwitcher.configure(
                title: "工作区",
                iconName: SavedWorkspace.defaultIconName,
                isNamedWorkspace: false,
                isModified: summary.hasChanges,
                changeHint: summary.hasChanges ? summary.shortDescription : nil
            )
        }
        layoutWorkspaceSwitcher()
        toolbarView.setTrafficLightsLeadingInset(effectiveToolbarLeadingInset)
        if workspacePopover?.isShown == true {
            workspacePopover?.reloadData()
        }
    }

    private func syncHoverBarMenusEnabled() {
        let enabled = state.settings.hoverBarMenusEnabled
        toolbarView.hoverMenusEnabled = enabled
        toolbarView.setConfiguredActionIDs(state.settings.toolbarActionIDs)
        statusBar.hoverMenusEnabled = enabled
        workspaceSwitcher.suppressesHoverTooltip = enabled
        if !enabled {
            workspacePopover?.closePopover()
        }
    }

    public func showToolbarCustomizer(relativeTo anchorView: NSView? = nil) {
        toolbarView.dismissHoverMenus()
        if let existing = toolbarCustomizerPopover, existing.isShown {
            existing.closePopover()
            return
        }
        let popover = toolbarCustomizerPopover ?? ToolbarCustomizerPopoverController()
        toolbarCustomizerPopover = popover
        let targetView = anchorView ?? toolbarView
        let anchorRect: NSRect
        if targetView === toolbarView {
            anchorRect = NSRect(x: max(12, targetView.bounds.midX - 16), y: 2, width: 32, height: max(12, targetView.bounds.height - 4))
        } else {
            anchorRect = targetView.bounds
        }
        popover.show(relativeTo: anchorRect, of: targetView, preferredEdge: .minY)
    }

    internal func ensureWorkspacePopoverForTesting() -> WorkspacePopoverController {
        ensureWorkspacePopover()
    }

    private func ensureWorkspacePopover() -> WorkspacePopoverController {
        if let existing = workspacePopover {
            return existing
        }
        let pop = WorkspacePopoverController()
        pop.onActivateWorkspace = { [weak self] id in
            self?.activateWorkspace(id: id)
        }
        pop.onSaveNewWorkspace = { [weak self] name, iconName in
            self?.saveCurrentWorkspace(name: name, iconName: iconName)
        }
        pop.onUpdateActiveWorkspace = { [weak self] in
            self?.updateActiveWorkspace()
        }
        pop.onRestoreChanges = { [weak self] in
            self?.restoreWorkspaceChanges()
        }
        pop.onRenameWorkspace = { [weak self] id, name, iconName in
            self?.state.renameWorkspace(id: id, name: name, iconName: iconName)
            self?.syncWorkspaceSwitcher()
        }
        pop.onDeleteWorkspace = { [weak self] id in
            self?.deleteWorkspace(id: id)
        }
        pop.onOpenLinkedHub = { [weak self] hubID in
            self?.navigate(to: ProjectHubLocationURL.make(hubID: hubID))
        }
        pop.onLayoutSummaryRequested = { [weak self] in
            self?.currentLayoutSummaryText() ?? ""
        }
        pop.onChangeSummaryRequested = { [weak self] in
            self?.currentWorkspaceChangeSummary() ?? WorkspaceChangeSummary()
        }
        pop.onPopoverOpened = { [weak self] in
            self?.workspaceSwitcher.isPopoverOpen = true
        }
        pop.onPopoverClosed = { [weak self] in
            self?.workspaceSwitcher.isPopoverOpen = false
        }
        pop.onFallbackFocusRestore = { [weak self] _ in
            self?.focusActiveFileBrowserPane() ?? false
        }
        workspacePopover = pop
        return pop
    }

    private func handleWorkspaceSwitcherClicked() {
        let pop = ensureWorkspacePopover()
        pop.handleAnchorClicked(from: workspaceSwitcher)
        workspaceSwitcher.isPopoverOpen = pop.isShown
    }

    public func promptSaveTabGroup() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let name = await self.promptTextSheet(title: "保存标签页组", message: "为当前标签页集合命名", initial: "日常浏览") else { return }
            self.state.saveTabGroup(name: name)
        }
    }

    private func promptTextSheet(title: String, message: String, initial: String, confirmTitle: String = "确定") async -> String? {
        await WindowSheetCoordinator.promptText(
            in: window,
            title: title,
            message: message,
            initialValue: initial,
            confirmTitle: confirmTitle
        )
    }

    // MARK: - 供截屏自检调用的引用访问

    public var currentPreferencesWindow: PreferencesWindowController? { preferencesWindow }
    public var currentBatchRenameWindow: BatchRenameWindowController? { batchRenameWindow }
    public var currentFileInfoWindow: FileInfoWindowController? {
        if let keyCtrl = fileInfoWindows.values.first(where: { $0.window?.isKeyWindow == true }) {
            return keyCtrl
        }
        for key in fileInfoWindowOrder.reversed() {
            if let ctrl = fileInfoWindows[key] {
                return ctrl
            }
        }
        return fileInfoWindows.values.first
    }
    public var openFileInfoWindowCount: Int { fileInfoWindows.count }
    public var currentInspectorWindow: FileInfoWindowController? { inspectorWindow }
    public var currentHashWindow: FileHashWindowController? { hashWindow }
    public var currentConvertImageWindow: ConvertImageWindowController? { convertImageWindow }
    public var currentGhostDiffWindow: GhostDiffWindowController? { ghostDiffWindow }
    public var currentTimelineWindow: TransactionTimelineWindowController? { timelineWindow }
    public var currentDedupeWindow: DedupeStudioWindowController? { dedupeWindow }
    public var currentAutoInboxWindow: AutoInboxRulesWindowController? { autoInboxWindow }
    public var paletteForTesting: CommandPaletteView { palette }
    public var currentCloudDriveWindow: CloudDriveWindowController? { cloudDriveController }
    public var currentServerWindow: ConnectServerWindowController? { serverWindow }

    // MARK: - 云端存储管理与磁盘卷控制

    public func openConnectCloudDrive(editing account: CloudDriveAccount? = nil, autoStartOAuth: Bool = false) {
        cloudDriveController?.close()
        let ctrl = CloudDriveWindowController()
        let isEditing = (account != nil)
        if let account {
            ctrl.loadForEditing(account)
        }
        ctrl.onAccountSaved = { [weak self] savedAccount in
            guard let self else { return }
            self.state.saveCloudAccount(savedAccount)
            self.state.refreshCloudQuota(for: savedAccount.id)
            self.preferencesWindow?.applyTheme()
            if !isEditing || self.state.activePane?.activeCloudAccountID == savedAccount.id {
                let rootURL = CloudLocationURL.make(
                    provider: savedAccount.provider,
                    accountID: savedAccount.id,
                    remoteID: savedAccount.rootFolderID
                )
                self.navigate(to: rootURL)
            } else {
                self.syncWorkspace()
                self.syncToolbarAndStatus()
            }
        }
        ctrl.onUserDidMove = { [weak self] in
            guard let self, !self.isRepositioningDockedDialog else { return }
            self.cloudDriveDockedToMainWindow = false
        }
        cloudDriveController = ctrl
        cloudDriveDockedToMainWindow = true
        positionCloudDriveWindow()
        ctrl.showWindow(nil)
        ctrl.window?.makeKeyAndOrderFront(nil)
        if autoStartOAuth {
            ctrl.startGoogleOAuthIfReady()
        }
    }

    private func selectCloudAccount(id: UUID) {
        guard let account = state.cloudAccount(id: id) else {
            state.setStatus("未找到云盘账号配置", severity: .error)
            return
        }
        let rootURL = CloudLocationURL.make(
            provider: account.provider,
            accountID: account.id,
            remoteID: account.rootFolderID
        )
        navigate(to: rootURL)
    }

    private func loadCloudDirectory(
        paneID: UUID,
        accountID: UUID,
        folderID: String,
        folderName: String?,
        breadcrumbsOverride: [CloudBreadcrumb]? = nil,
        recordHistory: Bool,
        propagateSync: Bool = true,
        fromSync: Bool = false
    ) {
        syncBrowseTaskByPane[paneID]?.cancel()
        syncBrowseTaskByPane.removeValue(forKey: paneID)
        let reqToken = beginPaneLoad(for: paneID)

        guard let account = state.cloudAccount(id: accountID) else {
            let fallbackURL = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: folderID)
            var hadSearchState = false
            state.updatePane(id: paneID) { p in
                hadSearchState = Self.hasActiveSearchUIState(p)
                if recordHistory && p.currentURL.absoluteString != fallbackURL.absoluteString {
                    p.backStack.append(p.currentURL)
                    p.forwardStack.removeAll()
                }
                var actions: [PaneLoadAction] = [.reconnectCloud(accountID: accountID)]
                if p.canGoBack {
                    actions.append(.goBack)
                }
                p.currentURL = fallbackURL
                p.activeCloudAccountID = accountID
                p.cloudFolderID = folderID
                p.loadState = .failed(
                    source: .cloudDirectory(accountID: accountID, folderID: folderID),
                    title: "无法访问云盘账号",
                    message: "云盘账号不存在或已断开，请重新连接",
                    actions: actions
                )
                p.activeServerID = nil
                p.remotePath = nil
                p.resetSearchState()
                p.entries = []
                p.selection = []
                p.resolvedSelectedEntries = []
            }
            clearToolbarSearchIfNeeded(for: paneID, hadSearchState: hadSearchState)
            syncTabBar()
            syncWorkspace()
            syncToolbarAndStatus()
            state.setCloudAccountHealth(.failed("云盘账号不存在或已断开，请重新连接"), for: accountID)
            state.setStatus("云盘账号不存在或已断开，请重新连接", severity: .error, category: .remoteServer)
            return
        }

        let resolvedFolderID = folderID.isEmpty ? account.rootFolderID : folderID
        let targetURL = CloudLocationURL.make(provider: account.provider, accountID: account.id, remoteID: resolvedFolderID)
        let source = PaneLoadSource.cloudDirectory(accountID: account.id, folderID: resolvedFolderID)

        guard account.isEnabled else {
            var hadSearchState = false
            state.updatePane(id: paneID) { p in
                hadSearchState = Self.hasActiveSearchUIState(p)
                if recordHistory && p.currentURL.absoluteString != targetURL.absoluteString {
                    p.backStack.append(p.currentURL)
                    p.forwardStack.removeAll()
                }
                var actions: [PaneLoadAction] = [.reconnectCloud(accountID: account.id)]
                if p.canGoBack {
                    actions.append(.goBack)
                }
                p.currentURL = targetURL
                p.activeCloudAccountID = account.id
                p.cloudFolderID = resolvedFolderID
                p.cloudBreadcrumbs = [CloudBreadcrumb(id: account.rootFolderID, name: account.displayName)]
                p.loadState = .failed(
                    source: source,
                    title: "云盘账号已停用",
                    message: "云盘账号「\(account.displayName)」已断开或停用，请重新连接",
                    actions: actions
                )
                p.activeServerID = nil
                p.remotePath = nil
                p.resetSearchState()
                p.entries = []
                p.selection = []
                p.resolvedSelectedEntries = []
            }
            clearToolbarSearchIfNeeded(for: paneID, hadSearchState: hadSearchState)
            syncTabBar()
            syncWorkspace()
            syncToolbarAndStatus()
            state.setCloudAccountHealth(.needsAttention("云盘账号「\(account.displayName)」已停用，请重新连接"), for: account.id)
            state.setStatus("云盘账号「\(account.displayName)」已断开，请重新连接", severity: .error, category: .remoteServer)
            return
        }

        var nextBreadcrumbs: [CloudBreadcrumb] = []
        var hadSearchState = false
        state.updatePane(id: paneID) { p in
            hadSearchState = Self.hasActiveSearchUIState(p)
            let isChangingFolder =
                p.currentURL.absoluteString != targetURL.absoluteString
                || p.activeCloudAccountID != account.id
                || p.cloudFolderID != resolvedFolderID
                || p.isSearching
            if recordHistory && p.currentURL.absoluteString != targetURL.absoluteString {
                p.backStack.append(p.currentURL)
                p.forwardStack.removeAll()
            }
            let rootCrumb = CloudBreadcrumb(id: account.rootFolderID, name: account.displayName)
            let existing = (p.activeCloudAccountID == account.id) ? p.cloudBreadcrumbs : []
            if let breadcrumbsOverride, !breadcrumbsOverride.isEmpty {
                nextBreadcrumbs = breadcrumbsOverride
            } else if resolvedFolderID == account.rootFolderID {
                nextBreadcrumbs = [rootCrumb]
            } else if let idx = existing.firstIndex(where: { $0.id == resolvedFolderID }) {
                nextBreadcrumbs = Array(existing[0...idx])
            } else if resolvedFolderID == GoogleDriveClient.sharedDrivesVirtualID {
                nextBreadcrumbs = [rootCrumb, CloudBreadcrumb(id: resolvedFolderID, name: folderName ?? "共享云端硬盘")]
            } else if let folderName, !folderName.isEmpty {
                let base = existing.isEmpty ? [rootCrumb] : existing
                nextBreadcrumbs = base + [CloudBreadcrumb(id: resolvedFolderID, name: folderName)]
            } else {
                nextBreadcrumbs = [rootCrumb, CloudBreadcrumb(id: resolvedFolderID, name: resolvedFolderID)]
            }

            let folderTitle = nextBreadcrumbs.last?.name ?? account.displayName
            p.currentURL = targetURL
            if state.settings.rememberFolderSort {
                let pref = state.settings.resolvedSortPreference(for: targetURL)
                p.sortKey = pref.sortKey
                p.sortAscending = pref.sortAscending
                p.groupBy = pref.groupBy
                p.viewMode = state.settings.resolvedViewMode(for: targetURL, fallback: p.viewMode)
            }
            p.activeCloudAccountID = account.id
            p.cloudFolderID = resolvedFolderID
            p.cloudBreadcrumbs = nextBreadcrumbs
            p.activeServerID = nil
            p.remotePath = nil
            if p.activeArchiveURL != nil {
                ArchivePreviewCache.shared.evictSession(paneID)
                ArchiveSessionPasswordStore.shared.clearSession(paneID)
            }
            p.activeArchiveURL = nil
            p.archiveInternalPath = ""
            p.archiveAllEntries = []
            p.resetSearchState()
            p.selection = []
            p.resolvedSelectedEntries = []
            if isChangingFolder {
                p.entries = []
            }
            p.loadState = .loading(source: source, message: "正在读取 \(folderTitle)…")
        }

        if !fromSync {
            state.setActivePane(id: paneID)
        }
        if propagateSync {
            propagateSyncBrowsing(
                from: paneID,
                currentLocation: .cloud(accountID: account.id, rootFolderID: resolvedFolderID, breadcrumbs: nextBreadcrumbs)
            )
        }
        clearToolbarSearchIfNeeded(for: paneID, hadSearchState: hadSearchState)
        syncTabBar()
        syncWorkspace()
        syncToolbarAndStatus()
        state.setStatus("正在读取 \(nextBreadcrumbs.last?.name ?? account.displayName)…", severity: .info)

        if state.cloudQuotas[account.id] == nil {
            state.refreshCloudQuota(for: account.id)
        }

        let folderTitle = nextBreadcrumbs.last?.name ?? account.displayName
        directoryLoadTaskByPane[paneID] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.remoteLoadTokenByPane[paneID] == reqToken {
                    self.directoryLoadTaskByPane.removeValue(forKey: paneID)
                }
            }

            var accumulated: [FileEntry] = []
            var seenIDs = Set<String>()
            var receivedAnyPage = false

            do {
                let stream = self.state.cloudDriveService.listDirectoryPages(
                    account: account,
                    folderID: resolvedFolderID
                )
                for try await page in stream {
                    guard !Task.isCancelled, self.remoteLoadTokenByPane[paneID] == reqToken else { return }
                    receivedAnyPage = true
                    for entry in page where seenIDs.insert(entry.id).inserted {
                        accumulated.append(entry)
                    }
                    let pane = self.state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })
                    let sorted = FileService.sortEntries(
                        accumulated,
                        by: pane?.sortKey ?? self.state.settings.defaultSortKey,
                        ascending: pane?.sortAscending ?? self.state.settings.defaultSortAscending,
                        folderPlacement: self.state.settings.folderPlacement
                    )
                    self.state.updatePane(id: paneID) { p in
                        p.entries = sorted
                        p.loadState = .idle
                    }
                    self.syncTabBar()
                    self.syncWorkspace()
                    self.syncToolbarAndStatus()
                    self.state.setStatus("已加载 \(sorted.count) 个项目 · \(folderTitle)…", severity: .info)
                }

                guard !Task.isCancelled, self.remoteLoadTokenByPane[paneID] == reqToken else { return }
                self.state.setCloudAccountHealth(.connected, for: account.id)
                if !receivedAnyPage {
                    self.state.updatePane(id: paneID) { p in
                        p.entries = []
                        p.loadState = .idle
                    }
                    self.syncTabBar()
                    self.syncWorkspace()
                    self.syncToolbarAndStatus()
                }
                self.state.setStatus("\(accumulated.count) 个项目 · \(folderTitle)", severity: .info, category: .remoteServer)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.remoteLoadTokenByPane[paneID] == reqToken else { return }
                let err = (error as? FileOpError) ?? FileOpError.from(error, action: "读取云盘目录")
                self.failCloudDirectoryLoad(paneID: paneID, account: account, source: source, error: err)
            }
        }
    }

    private func failCloudDirectoryLoad(
        paneID: UUID,
        account: CloudDriveAccount,
        source: PaneLoadSource,
        error err: FileOpError
    ) {
        let needsReauth = err.message.contains("重新授权") || err.message.contains("授权") || err.message.contains("过期")
        state.setCloudAccountHealth(
            needsReauth ? .needsAttention(err.message) : .failed(err.message),
            for: account.id
        )
        state.updatePane(id: paneID) { p in
            var actions: [PaneLoadAction] = [.retry, .reconnectCloud(accountID: account.id)]
            if p.canGoBack {
                actions.append(.goBack)
            }
            p.loadState = .failed(
                source: source,
                title: "读取云端目录失败",
                message: err.message,
                actions: actions
            )
        }
        syncWorkspace()
        syncToolbarAndStatus()
        state.setStatus("读取云端目录失败：\(err.message)", severity: .error, category: .remoteServer)
        NotificationService.shared.notifyRemoteEvent(
            eventTitle: "云端目录访问失败",
            body: "\(account.displayName)：\(err.message)",
            subtitle: "云端存储",
            isError: true,
            requiresUserAction: needsReauth
        )
    }

    private func openCloudEntry(
        _ entry: FileEntry,
        accountID: UUID,
        inPane paneID: UUID,
        preferredApplicationURL: URL? = nil
    ) {
        guard let account = state.cloudAccount(id: accountID) else {
            state.setStatus("云盘账号不存在或已断开，请重新连接", severity: .error)
            return
        }
        let remoteID = entry.remoteID ?? CloudLocationURL.parse(entry.url)?.remoteID ?? account.rootFolderID
        if entry.isDirectory {
            loadCloudDirectory(
                paneID: paneID,
                accountID: accountID,
                folderID: remoteID,
                folderName: entry.name,
                recordHistory: true
            )
            return
        }

        let largeThreshold: Int64 = 256 * 1024 * 1024
        if (entry.fileSize ?? 0) > largeThreshold {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let confirmed = await WindowSheetCoordinator.confirm(
                    in: self.window,
                    title: "文件超过 256 MB，确定要下载并打开吗？",
                    message: "「\(entry.name)」大小为 \(entry.formattedSize)，下载将占用本地缓存空间。",
                    confirmTitle: "下载并打开",
                    cancelTitle: "取消",
                    style: .warning
                )
                guard confirmed else { return }
                self.continueOpeningCloudEntry(
                    entry,
                    account: account,
                    inPane: paneID,
                    preferredApplicationURL: preferredApplicationURL
                )
            }
            return
        }

        continueOpeningCloudEntry(
            entry,
            account: account,
            inPane: paneID,
            preferredApplicationURL: preferredApplicationURL
        )
    }

    private func continueOpeningCloudEntry(
        _ entry: FileEntry,
        account: CloudDriveAccount,
        inPane paneID: UUID,
        preferredApplicationURL: URL? = nil
    ) {
        let service = state.cloudDriveService
        let cloudSourceURL = Self.cloudQuarantineSourceURL(account: account, entry: entry)
        let parentFolderID =
            state.tabs.flatMap(\.panes).first(where: { $0.id == paneID })?.cloudFolderID
            ?? account.rootFolderID
        let registerCloudEditWatch: @MainActor @Sendable (URL) -> Void = { localURL in
            RemoteEditSessionWatcher.shared.register(
                session: RemoteEditSession(
                    paneID: paneID,
                    localURL: localURL,
                    displayName: entry.name,
                    target: .cloud(
                        account: account,
                        parentFolderID: parentFolderID,
                        filename: entry.name,
                        mimeType: entry.mimeType
                    ),
                    isCachedInRemotePreviewCache: false
                )
            )
        }
        if service.isMaterialized(account: account, entry: entry) {
            let cachedURL = service.cachedFileURL(account: account, entry: entry)
            if case .failure(let err) = FileQuarantine.ensureQuarantined(at: cachedURL, sourceURL: cloudSourceURL) {
                state.setStatus("安全隔离校验失败，已阻止打开：\(err.message)", severity: .error)
                return
            }
            registerCloudEditWatch(cachedURL)
            openMaterializedLocalFile(cachedURL, preferredApplicationURL: preferredApplicationURL)
            state.setStatus("已打开本地缓存文件（保存将自动回传）：\(entry.name)", severity: .success)
            return
        }

        let cachedURL = service.cachedFileURL(account: account, entry: entry)
        state.setStatus("正在下载并打开：\(entry.name)…", severity: .info)
        _ = TaskQueue.shared.enqueueAsyncRemoteTransfer(
            kind: .download,
            title: "打开云端文件 \(entry.name)",
            destination: cachedURL
        ) { [weak self] taskItem, report in
            let onTask: @Sendable (URLSessionTask) -> Void = { sessionTask in
                taskItem.bindURLSessionTask(sessionTask)
            }
            let res = await service.materializeToCache(
                account: account,
                entry: entry,
                onProgress: report,
                onTaskCreated: onTask
            )
            await MainActor.run { [weak self] in
                guard let self, !taskItem.isCancelled else { return }
                switch res {
                case .success(let localURL):
                    if case .failure(let err) = FileQuarantine.ensureQuarantined(at: localURL, sourceURL: cloudSourceURL) {
                        self.state.setStatus("安全隔离校验失败，已阻止打开：\(err.message)", severity: .error)
                        return
                    }
                    registerCloudEditWatch(localURL)
                    self.state.setStatus("已打开云端文件（保存将自动回传）：\(entry.name)", severity: .success)
                    self.reloadPane(paneID)
                    self.openMaterializedLocalFile(localURL, preferredApplicationURL: preferredApplicationURL)
                case .failure(let err):
                    self.state.setStatus("下载失败：\(err.message)", severity: .error)
                }
            }
            return res.map { _ in () }
        }
    }

    private static func cloudQuarantineSourceURL(account: CloudDriveAccount, entry: FileEntry) -> URL? {
        if let rawBase = account.customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines),
            !rawBase.isEmpty,
            let customURL = URL(string: rawBase)
        {
            return customURL
        }
        switch account.provider {
        case .googleDrive:
            return URL(string: GoogleDriveClient.defaultBaseURL) ?? entry.url
        case .cloud123:
            return URL(string: Pan123Client.defaultBaseURL) ?? entry.url
        }
    }

    private func downloadForPreview(entry: FileEntry) {
        let maxPreviewBytes: Int64 = 8 * 1024 * 1024
        if let parsed = CloudLocationURL.parse(entry.url) {
            guard !entry.isDirectory else { return }
            guard entry.isGoogleWorkspaceDoc || (entry.fileSize ?? 0) <= maxPreviewBytes else {
                state.setStatus("文件超过 8 MB 预览限制，请直接打开或下载到本地", severity: .info)
                return
            }
            guard let account = state.cloudAccount(id: parsed.accountID) else {
                state.setStatus("未找到对应的云盘账号配置", severity: .error)
                return
            }
            let service = state.cloudDriveService
            let cacheURL = service.cachedFileURL(account: account, entry: entry)
            let activePaneID = state.activePane?.id
            state.setStatus("正在下载预览：\(entry.name)…", severity: .info)
            _ = TaskQueue.shared.enqueueAsyncRemoteTransfer(
                kind: .download,
                title: "预览下载 \(entry.name)",
                destination: cacheURL
            ) { [weak self] taskItem, report in
                let onTask: @Sendable (URLSessionTask) -> Void = { sessionTask in
                    taskItem.bindURLSessionTask(sessionTask)
                }
                let res = await service.materializeToCache(
                    account: account,
                    entry: entry,
                    onProgress: report,
                    onTaskCreated: onTask
                )
                await MainActor.run { [weak self] in
                    guard let self, !taskItem.isCancelled else { return }
                    switch res {
                    case .success(let localURL):
                        let diskSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64)
                        let updatedEntry = FileEntry(
                            url: entry.url,
                            name: entry.name,
                            isDirectory: entry.isDirectory,
                            isPackage: entry.isPackage,
                            isSymlink: entry.isSymlink,
                            isHidden: entry.isHidden,
                            fileSize: entry.fileSize ?? diskSize,
                            modificationDate: entry.modificationDate,
                            creationDate: entry.creationDate,
                            localizedKind: entry.localizedKind,
                            tagNames: entry.tagNames,
                            isExecutable: entry.isExecutable,
                            isRemote: entry.isRemote,
                            remoteID: entry.remoteID,
                            mimeType: entry.mimeType,
                            cloudSyncState: .materialized,
                            sizeOnDisk: diskSize
                        )
                        self.state.setStatus("预览下载完成：\(entry.name)", severity: .success)
                        self.syncPreviewPanel(entries: [updatedEntry], force: true)
                        if let activePaneID {
                            self.reloadPane(activePaneID)
                        }
                    case .failure(let err):
                        self.state.setStatus("预览下载失败：\(err.message)", severity: .error)
                    }
                }
                return res.map { _ in () }
            }
            return
        }

        if !entry.isRemote && entry.cloudSyncState == .cloudOnly {
            do {
                try FileService.materializeCloudItem(at: entry.url)
                state.setStatus("已请求系统从 iCloud/云盘下载：\(entry.name)", severity: .info)
                if let pid = state.activePane?.id {
                    reloadPane(pid)
                }
                let refreshed = FileService.makeEntry(for: entry.url)
                syncPreviewPanel(entries: [refreshed], force: true)
            } catch {
                let mapped = UserFacingErrorMapper.map(error, action: "触发云端下载")
                state.setStatus(mapped.inlineSummary, severity: .error)
            }
            return
        }

        if entry.isRemote,
            let pane = state.activePane,
            let srvID = pane.activeServerID,
            let cfg = resolveServerConfig(id: srvID)
        {
            guard (entry.fileSize ?? 0) <= maxPreviewBytes else {
                state.setStatus("远程文件超过 8 MB 预览限制，请下载到本地后查看", severity: .info)
                return
            }
            let remotePath = entry.url.path.isEmpty ? "/\(entry.name)" : entry.url.path
            let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("GotooRemotePreview", isDirectory: true)
            let localURL = FileService.uniqueTarget(tempDir, sanitizedLocalDownloadFilename(entry.name))
            guard localURL.deletingLastPathComponent().standardizedFileURL == tempDir.standardizedFileURL else {
                state.setStatus("无效的远程文件名：\(entry.name)", severity: .error)
                return
            }
            let pwd = KeychainHelper.loadPassword(account: cfg.id.uuidString)
            state.setStatus("正在下载远程预览：\(entry.name)…", severity: .info)
            enqueueRemoteDownload(
                config: cfg,
                remotePath: remotePath,
                password: pwd,
                destination: localURL,
                title: "预览下载 \(entry.name)"
            ) { [weak self] res in
                guard let self else { return }
                switch res {
                case .success:
                    let localEntry = FileService.makeEntry(for: localURL)
                    self.syncPreviewPanel(entries: [localEntry], force: true)
                    self.state.setStatus("远程预览已就绪：\(entry.name)", severity: .success)
                case .failure(let err):
                    self.state.setStatus("远程预览下载失败：\(err.message)", severity: .error)
                }
            }
        }
    }

    private func downloadCloudEntriesNow(_ entries: [FileEntry], paneID: UUID) {
        guard !entries.isEmpty else { return }
        if let pane = state.activeTab?.panes.first(where: { $0.id == paneID }),
            let cloudID = pane.activeCloudAccountID,
            let account = state.cloudAccount(id: cloudID)
        {
            let hasDirectories = entries.contains(where: \.isDirectory)
            if !hasDirectories {
                for entry in entries {
                    state.cloudDriveService.materializeWithTaskQueue(account: account, entry: entry)
                }
                state.setStatus("已加入任务队列下载到本地：\(entries.count) 项", severity: .info)
                return
            }
            let service = state.cloudDriveService
            state.setStatus("正在扫描云端文件夹以准备本地下载…", severity: .info)
            Task { [weak self] in
                let stagingRoot = FileManager.default.temporaryDirectory
                    .appendingPathComponent("gotoo-materialize-plan", isDirectory: true)
                let planRes = await service.collectRecursiveDownloadPlan(
                    account: account,
                    entries: entries,
                    destinationRoot: stagingRoot
                )
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    switch planRes {
                    case .failure(let err):
                        self.state.setStatus("扫描云端文件夹失败：\(err.message)", severity: .error)
                    case .success(let plan):
                        guard !plan.files.isEmpty else {
                            self.state.setStatus("所选云端文件夹中没有可下载的文件", severity: .info)
                            return
                        }
                        for item in plan.files {
                            self.state.cloudDriveService.materializeWithTaskQueue(account: account, entry: item.entry)
                        }
                        self.state.setStatus("已加入任务队列下载到本地：\(plan.files.count) 个文件", severity: .info)
                    }
                }
            }
            return
        }

        var succeeded = 0
        var lastError: String?
        for entry in entries where entry.url.isFileURL {
            do {
                try FileService.materializeCloudItem(at: entry.url)
                succeeded += 1
            } catch {
                lastError = UserFacingErrorMapper.map(error).message
            }
        }
        if let lastError {
            state.setStatus("请求下载失败：\(lastError)", severity: .error)
        } else if succeeded > 0 {
            state.setStatus("已开始下载到本地：\(succeeded) 项", severity: .info)
            reloadPane(paneID)
        }
    }

    private func evictCloudEntries(_ entries: [FileEntry], paneID: UUID) {
        guard !entries.isEmpty else { return }
        if let pane = state.activeTab?.panes.first(where: { $0.id == paneID }),
            let cloudID = pane.activeCloudAccountID,
            let account = state.cloudAccount(id: cloudID)
        {
            var removed = 0
            for entry in entries {
                let remoteID = entry.remoteID ?? CloudLocationURL.parse(entry.url)?.remoteID ?? ""
                guard !remoteID.isEmpty else { continue }
                if case .success = state.cloudDriveService.evictFromCache(accountID: account.id, remoteID: remoteID) {
                    removed += 1
                }
            }
            reloadPane(paneID)
            state.setStatus("已移除本地缓存：\(removed) 项（云端保留）", severity: .success)
            return
        }

        var evicted = 0
        var lastError: String?
        for entry in entries where entry.url.isFileURL {
            do {
                try FileService.evictCloudItem(at: entry.url)
                evicted += 1
            } catch {
                lastError = UserFacingErrorMapper.map(error).message
            }
        }
        if let lastError {
            state.setStatus("移除本地下载失败：\(lastError)", severity: .error)
        } else if evicted > 0 {
            state.setStatus("已移除本地下载：\(evicted) 项", severity: .success)
            reloadPane(paneID)
        }
    }

    private func uploadToCloudDirectory(paneID: UUID) {
        guard let pane = state.activeTab?.panes.first(where: { $0.id == paneID }),
            let cloudID = pane.activeCloudAccountID,
            let account = state.cloudAccount(id: cloudID)
        else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "上传到云盘"
        let folderID = pane.cloudFolderID ?? account.rootFolderID
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let urls = await WindowSheetCoordinator.presentOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            guard self.state.activeTab?.panes.contains(where: { $0.id == paneID && $0.activeCloudAccountID == cloudID }) == true else { return }
            self.uploadLocalURLsToCloud(urls, account: account, folderID: folderID, paneID: paneID)
        }
    }

    private func uploadLocalURLsToCloud(
        _ urls: [URL],
        account: CloudDriveAccount,
        folderID: String,
        paneID: UUID?,
        deleteSourceOnSuccess: Bool = false,
        expectedCutPaths: Set<String> = []
    ) {
        let fm = FileManager.default
        let validURLs = urls.filter { url in
            url.isFileURL && fm.fileExists(atPath: url.path)
        }
        guard !validURLs.isEmpty else {
            state.setStatus("请选择要上传的本地文件或文件夹", severity: .info)
            return
        }
        let targetFolderID = folderID.isEmpty ? account.rootFolderID : folderID
        let hasDirectories = validURLs.contains { url in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        }
        let service = state.cloudDriveService
        if !hasDirectories {
            let policyOption = state.settings.defaultConflictPolicy
            state.setStatus("正在检查云端目录冲突…", severity: .info)

            Task { [weak self] in
                let listRes = await service.listDirectory(account: account, folderID: targetFolderID)
                let existingEntries = (try? listRes.get()) ?? []
                await Task { @MainActor [weak self] in
                    guard let self else { return }
                    let existingByName = Dictionary(existingEntries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
                    guard
                        let planned = await RemoteTransferConflictPlanner.resolveAsync(
                            in: self.window,
                            items: validURLs,
                            nameForItem: { $0.lastPathComponent },
                            entryForItem: { FileService.makeEntry(for: $0) },
                            existingByName: existingByName,
                            policyOption: policyOption
                        )
                    else {
                        self.state.setStatus("已取消云端上传", severity: .info)
                        return
                    }
                    guard !planned.isEmpty else {
                        self.state.setStatus("已跳过所有冲突上传项目", severity: .info)
                        return
                    }
                    var enqueuedTasks: [TaskQueue.TaskItem] = []
                    for plan in planned {
                        let task = self.state.cloudDriveService.uploadWithTaskQueue(
                            account: account,
                            localURL: plan.item,
                            parentFolderID: targetFolderID,
                            filename: plan.resolvedName
                        )
                        enqueuedTasks.append(task)
                    }
                    if deleteSourceOnSuccess && !enqueuedTasks.isEmpty {
                        let uploadedURLs = planned.map(\.item)
                        self.observeLocalMoveToCloudCompletion(
                            tasks: enqueuedTasks,
                            localURLs: uploadedURLs,
                            expectedCutPaths: expectedCutPaths
                        )
                    }
                    self.state.setStatus("已加入任务队列上传 \(planned.count) 个文件 → \(account.displayName)", severity: .info)
                }.value
            }
            return
        }

        state.setStatus("正在准备递归上传文件夹 → \(account.displayName)…", severity: .info)
        Task { [weak self] in
            let res = await service.uploadDirectoryTree(
                account: account,
                localURLs: validURLs,
                parentFolderID: targetFolderID
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                switch res {
                case .success(let summary):
                    self.state.setStatus(
                        "已创建 \(summary.foldersCreated) 个云端目录并加入队列上传 \(summary.filesEnqueued) 个文件 → \(account.displayName)",
                        severity: .info
                    )
                    if let paneID {
                        self.reloadPane(paneID)
                    }
                case .failure(let err):
                    self.state.setStatus("上传文件夹失败：\(err.message)", severity: .error)
                }
            }
        }
    }

    private func observeLocalMoveToCloudCompletion(
        tasks: [TaskQueue.TaskItem],
        localURLs: [URL],
        expectedCutPaths: Set<String>
    ) {
        observeTasksCompletion(for: tasks) { [weak self] in
            guard let self else { return }
            for url in localURLs {
                try? FileManager.default.removeItem(at: url)
            }
            self.consumeCutIfAllSucceeded(
                completedCount: tasks.count,
                totalCount: tasks.count,
                failedCount: 0,
                wasCancelled: false,
                expectedCutPaths: expectedCutPaths
            )
            self.reloadAllVisiblePanes()
        }
    }

    nonisolated internal static func stagedTransferTargetURL(
        in stagingDir: URL,
        rawFilename: String,
        fm: FileManager = .default
    ) -> URL? {
        let safeName = FileService.sanitizedSinglePathComponent(rawFilename)
        let resolvedDir = FileService.canonicalizedPathPreservingMissingTail(stagingDir, fm: fm)
        let stagedURL = FileService.uniqueTarget(resolvedDir, safeName, fm)
        guard FileService.isStrictlyContained(stagedURL, in: resolvedDir) else {
            return nil
        }
        return stagedURL
    }

    private func sanitizedLocalDownloadFilename(_ raw: String) -> String {
        FileService.sanitizedSinglePathComponent(raw)
    }

    private func downloadCloudEntriesToLocal(
        _ entries: [FileEntry],
        account: CloudDriveAccount,
        destination: URL
    ) {
        guard !entries.isEmpty else { return }
        let hasDirectories = entries.contains(where: \.isDirectory)
        if !hasDirectories {
            let policyOption = state.settings.defaultConflictPolicy
            Task { @MainActor [weak self] in
                guard let self else { return }
                let existingByName = self.localExistingEntriesByName(in: destination)
                guard
                    let planned = await RemoteTransferConflictPlanner.resolveAsync(
                        in: self.window,
                        items: entries,
                        nameForItem: { [weak self] entry in
                            let rawName = self?.state.cloudDriveService.resolvedDownloadFilename(account: account, entry: entry) ?? entry.name
                            return self?.sanitizedLocalDownloadFilename(rawName) ?? entry.name
                        },
                        entryForItem: { $0 },
                        existingByName: existingByName,
                        policyOption: policyOption
                    )
                else {
                    self.state.setStatus("已取消云端下载", severity: .info)
                    return
                }
                var count = 0
                for plan in planned {
                    let localTarget = destination.appendingPathComponent(plan.resolvedName)
                    guard localTarget.deletingLastPathComponent().standardizedFileURL == destination.standardizedFileURL else {
                        continue
                    }
                    self.state.cloudDriveService.downloadWithTaskQueue(account: account, entry: plan.item, to: localTarget)
                    count += 1
                }
                if count > 0 {
                    self.state.setStatus("已加入任务队列下载 \(count) 项 → \(destination.lastPathComponent)", severity: .info)
                } else {
                    self.state.setStatus("已跳过冲突下载项目", severity: .info)
                }
            }
            return
        }

        let service = state.cloudDriveService
        state.setStatus("正在扫描云端目录结构以准备下载…", severity: .info)
        Task { [weak self] in
            let planRes = await service.collectRecursiveDownloadPlan(
                account: account,
                entries: entries,
                destinationRoot: destination
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                switch planRes {
                case .failure(let err):
                    self.state.setStatus("扫描云端目录失败：\(err.message)", severity: .error)
                case .success(let plan):
                    let fm = FileManager.default
                    for dir in plan.directoriesToCreate {
                        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    }
                    var count = 0
                    for item in plan.files {
                        let parentDir = item.destination.deletingLastPathComponent()
                        try? fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                        let uniqueDest = FileService.uniqueTarget(parentDir, item.destination.lastPathComponent)
                        self.state.cloudDriveService.downloadWithTaskQueue(
                            account: account,
                            entry: item.entry,
                            to: uniqueDest
                        )
                        count += 1
                    }
                    self.state.setStatus(
                        "已创建 \(plan.directoriesToCreate.count) 个目录并加入队列下载 \(count) 个文件 → \(destination.lastPathComponent)",
                        severity: .info
                    )
                }
            }
        }
    }

    private func downloadCloudURLs(_ urls: [URL], toLocalDirectory destination: URL) {
        let allEntries = state.tabs.flatMap(\.panes).flatMap(\.entries)
        var grouped: [UUID: (account: CloudDriveAccount, entries: [FileEntry])] = [:]
        for url in urls {
            guard let parsed = CloudLocationURL.parse(url),
                let account = state.cloudAccount(id: parsed.accountID)
            else { continue }
            let matchedEntry =
                allEntries.first(where: { $0.url == url })
                ?? FileEntry(
                    url: url,
                    name: parsed.remoteID,
                    isDirectory: false,
                    isRemote: true,
                    remoteID: parsed.remoteID,
                    cloudSyncState: .cloudOnly
                )
            var bucket = grouped[account.id] ?? (account: account, entries: [])
            bucket.entries.append(matchedEntry)
            grouped[account.id] = bucket
        }
        for bucket in grouped.values {
            downloadCloudEntriesToLocal(bucket.entries, account: bucket.account, destination: destination)
        }
    }

    private func copyCloudURLs(_ urls: [URL], toAccount account: CloudDriveAccount, folderID: String, paneID: UUID) {
        let allEntries = state.tabs.flatMap(\.panes).flatMap(\.entries)
        let entries = urls.compactMap { url in
            allEntries.first(where: { $0.url == url })
                ?? CloudLocationURL.parse(url).map { parsed in
                    FileEntry(url: url, name: parsed.remoteID, isDirectory: false, isRemote: true, remoteID: parsed.remoteID)
                }
        }
        copyCloudEntries(entries, toAccount: account, folderID: folderID, paneID: paneID, appendCopySuffix: false)
    }

    internal struct CloudCopyBatchSummary: Sendable {
        let succeededCount: Int
        let lastError: FileOpError?
    }

    nonisolated internal static func runBoundedCloudCopyBatch(
        entries: [FileEntry],
        maxConcurrency: Int,
        operation: @escaping @Sendable (FileEntry) async -> Result<FileEntry, FileOpError>
    ) async -> CloudCopyBatchSummary {
        guard !entries.isEmpty else {
            return CloudCopyBatchSummary(succeededCount: 0, lastError: nil)
        }
        let cap = max(1, min(maxConcurrency, entries.count))
        return await withTaskGroup(of: (Int, Result<FileEntry, FileOpError>).self) { group in
            var nextIndex = 0
            while nextIndex < cap {
                let idx = nextIndex
                let entry = entries[idx]
                nextIndex += 1
                group.addTask {
                    (idx, await operation(entry))
                }
            }

            var outcomes: [(Int, Result<FileEntry, FileOpError>)] = []
            outcomes.reserveCapacity(entries.count)

            while let outcome = await group.next() {
                outcomes.append(outcome)
                if nextIndex < entries.count {
                    let idx = nextIndex
                    let entry = entries[idx]
                    nextIndex += 1
                    group.addTask {
                        (idx, await operation(entry))
                    }
                }
            }

            outcomes.sort { $0.0 < $1.0 }
            var succeeded = 0
            var lastError: FileOpError?
            for (_, res) in outcomes {
                switch res {
                case .success:
                    succeeded += 1
                case .failure(let err):
                    lastError = err
                }
            }
            return CloudCopyBatchSummary(succeededCount: succeeded, lastError: lastError)
        }
    }

    private func copyCloudEntries(
        _ entries: [FileEntry],
        toAccount account: CloudDriveAccount,
        folderID: String,
        paneID: UUID,
        appendCopySuffix: Bool
    ) {
        guard !entries.isEmpty else { return }
        let targetFolderID = folderID.isEmpty ? account.rootFolderID : folderID
        let service = state.cloudDriveService
        let maxConcurrency = CloudDriveService.fileCopyConcurrencyLimit(for: account.provider)
        state.setStatus("正在云端复制 \(entries.count) 个项目…", severity: .info)
        Task { [weak self] in
            let summary = await Self.runBoundedCloudCopyBatch(
                entries: entries,
                maxConcurrency: maxConcurrency
            ) { entry in
                let newName: String? = appendCopySuffix ? Self.cloudCopyName(for: entry) : nil
                return await service.copy(
                    account: account,
                    entry: entry,
                    toParentID: targetFolderID,
                    newName: newName
                )
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                let succeeded = summary.succeededCount
                if let err = summary.lastError {
                    self.state.setStatus(
                        succeeded > 0 ? "已复制 \(succeeded)/\(entries.count) 项，部分失败：\(err.message)" : "云端复制失败：\(err.message)",
                        severity: .error
                    )
                } else {
                    self.state.setStatus("已在云端复制 \(succeeded) 个项目", severity: .success)
                }
                if succeeded > 0 {
                    self.reloadPane(paneID)
                }
            }
        }
    }

    private nonisolated static func cloudCopyName(for entry: FileEntry) -> String {
        if entry.isDirectory {
            return "\(entry.name) 副本"
        }
        let ns = entry.name as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        if ext.isEmpty || stem.isEmpty {
            return "\(entry.name) 副本"
        }
        return "\(stem) 副本.\(ext)"
    }

    internal static func resolveCloudMoveInputs(
        urls: [URL],
        panes: [PaneState]
    ) -> (entries: [FileEntry], sourcePaneID: UUID?, fallbackParentIDs: [String]?) {
        var entryByURL: [URL: (entry: FileEntry, pane: PaneState)] = [:]
        for pane in panes {
            for entry in pane.entries where entryByURL[entry.url] == nil {
                entryByURL[entry.url] = (entry, pane)
            }
        }

        var entries: [FileEntry] = []
        entries.reserveCapacity(urls.count)
        var matchedPaneIDs = Set<UUID>()
        var matchedPane: PaneState?
        var matchedCount = 0

        for url in urls {
            if let matched = entryByURL[url] {
                entries.append(matched.entry)
                matchedPaneIDs.insert(matched.pane.id)
                matchedPane = matched.pane
                matchedCount += 1
            } else if let parsed = CloudLocationURL.parse(url) {
                entries.append(
                    FileEntry(url: url, name: parsed.remoteID, isDirectory: false, isRemote: true, remoteID: parsed.remoteID)
                )
            }
        }

        let singleMatchedPane = (matchedPaneIDs.count == 1) ? matchedPane : nil
        let sourcePaneID = singleMatchedPane?.id
        let fallbackParentIDs: [String]? = {
            guard matchedCount == entries.count,
                let pane = singleMatchedPane,
                !pane.isSearching,
                let folder = pane.cloudFolderID,
                !folder.isEmpty,
                folder != GoogleDriveClient.sharedDrivesVirtualID
            else {
                return nil
            }
            return [folder]
        }()
        return (entries, sourcePaneID, fallbackParentIDs)
    }

    internal static func parentIDsByFileID(from entries: [FileEntry]) -> [String: [String]] {
        var map: [String: [String]] = [:]
        for entry in entries {
            guard let fileID = entry.remoteID ?? CloudLocationURL.parse(entry.url)?.remoteID,
                let parents = entry.remoteParentIDs,
                !parents.isEmpty
            else {
                continue
            }
            map[fileID] = parents
        }
        return map
    }

    private func moveCloudURLs(
        _ urls: [URL],
        toAccount account: CloudDriveAccount,
        folderID: String,
        paneID: UUID,
        onComplete: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) {
        let resolved = Self.resolveCloudMoveInputs(urls: urls, panes: state.tabs.flatMap(\.panes))
        moveCloudEntries(
            resolved.entries,
            toAccount: account,
            folderID: folderID,
            paneID: paneID,
            sourcePaneID: resolved.sourcePaneID,
            currentParentIDs: resolved.fallbackParentIDs,
            onComplete: onComplete
        )
    }

    private func moveCloudEntries(
        _ entries: [FileEntry],
        toAccount account: CloudDriveAccount,
        folderID: String,
        paneID: UUID,
        sourcePaneID: UUID?,
        currentParentIDs: [String]? = nil,
        onComplete: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) {
        let targets = entries.compactMap { entry -> String? in
            entry.remoteID ?? CloudLocationURL.parse(entry.url)?.remoteID
        }
        guard !targets.isEmpty else {
            onComplete?(false)
            return
        }
        let perFileParentIDs = Self.parentIDsByFileID(from: entries)
        let resolvedParentIDs: [String]? =
            currentParentIDs
            ?? sourcePaneID.flatMap { id in
                guard let sourcePane = state.tabs.flatMap(\.panes).first(where: { $0.id == id }),
                    !sourcePane.isSearching,
                    let folder = sourcePane.cloudFolderID,
                    !folder.isEmpty,
                    folder != GoogleDriveClient.sharedDrivesVirtualID
                else {
                    return nil
                }
                return [folder]
            }
        state.setStatus("正在云端移动 \(targets.count) 项…", severity: .info)
        Task { [weak self] in
            guard let self else { return }
            let result = await self.state.cloudDriveService.move(
                account: account,
                fileIDs: targets,
                toParentID: folderID,
                currentParentIDs: resolvedParentIDs,
                parentIDsByFileID: perFileParentIDs.isEmpty ? nil : perFileParentIDs
            )
            await MainActor.run {
                let succeeded = (result.lastError == nil)
                if let lastError = result.lastError {
                    self.state.setStatus("云端移动失败：\(lastError.message)", severity: .error)
                } else {
                    self.state.setStatus("云端已移动 \(result.succeededCount) 项", severity: .success)
                }
                self.reloadPane(paneID)
                if let sourcePaneID, sourcePaneID != paneID {
                    self.reloadPane(sourcePaneID)
                }
                onComplete?(succeeded)
            }
        }
    }

    private func createCloudFolder(name: String, account: CloudDriveAccount, parentFolderID: String, paneID: UUID) {
        state.setStatus("正在云端创建文件夹「\(name)」…", severity: .info)
        Task { [weak self] in
            guard let self else { return }
            let res = await self.state.cloudDriveService.createFolder(
                account: account,
                parentFolderID: parentFolderID,
                name: name
            )
            await MainActor.run {
                switch res {
                case .success:
                    self.state.setStatus("已创建云端文件夹：\(name)", severity: .success)
                    self.reloadPane(paneID)
                case .failure(let err):
                    self.state.setStatus("创建云端文件夹失败：\(err.message)", severity: .error)
                }
            }
        }
    }

    private func renameCloudEntry(_ entry: FileEntry, to newName: String, account: CloudDriveAccount, paneID: UUID?) {
        guard let fileID = entry.remoteID ?? CloudLocationURL.parse(entry.url)?.remoteID else { return }
        state.setStatus("正在重命名云端项目…", severity: .info)
        Task { [weak self] in
            guard let self else { return }
            let res = await self.state.cloudDriveService.rename(account: account, fileID: fileID, newName: newName)
            await MainActor.run {
                switch res {
                case .success:
                    self.state.setStatus("已重命名：\(newName)", severity: .success)
                    if let paneID { self.reloadPane(paneID) }
                case .failure(let err):
                    self.state.setStatus("重命名失败：\(err.message)", severity: .error)
                }
            }
        }
    }

    private func trashCloudEntries(_ entries: [FileEntry], account: CloudDriveAccount, paneID: UUID) {
        if state.settings.confirmDelete {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let confirmed = await WindowSheetCoordinator.confirm(
                    in: self.window,
                    title: "移到云端废纸篓？",
                    message: "将把 \(entries.count) 个云端项目移到废纸篓：\(entries.prefix(5).map(\.name).joined(separator: "、"))",
                    confirmTitle: "移到废纸篓",
                    cancelTitle: "取消",
                    style: .warning
                )
                guard confirmed else { return }
                self.performTrashCloudEntries(entries, account: account, paneID: paneID)
            }
            return
        }
        performTrashCloudEntries(entries, account: account, paneID: paneID)
    }

    private func performTrashCloudEntries(_ entries: [FileEntry], account: CloudDriveAccount, paneID: UUID) {
        let ids = entries.compactMap { $0.remoteID ?? CloudLocationURL.parse($0.url)?.remoteID }
        guard !ids.isEmpty else { return }
        state.setStatus("正在移到云端废纸篓…", severity: .info)
        Task { [weak self] in
            guard let self else { return }
            let result = await self.state.cloudDriveService.trash(account: account, fileIDs: ids)
            await MainActor.run {
                if let lastError = result.lastError {
                    self.state.setStatus("移到云端废纸篓失败：\(lastError.message)", severity: .error)
                } else {
                    self.state.setStatus("已移到云端废纸篓：\(result.succeededCount) 项", severity: .success)
                }
                self.reloadPane(paneID)
            }
        }
    }

    private func deleteCloudEntriesPermanently(_ entries: [FileEntry], account: CloudDriveAccount, paneID: UUID) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let confirmed = await WindowSheetCoordinator.confirm(
                in: self.window,
                title: "永久删除 \(entries.count) 个云端项目？",
                message: "此操作将直接从云端彻底删除，不可恢复。",
                confirmTitle: "立即删除",
                cancelTitle: "取消",
                style: .critical,
                isDestructive: true
            )
            guard confirmed else { return }

            let ids = entries.compactMap { $0.remoteID ?? CloudLocationURL.parse($0.url)?.remoteID }
            guard !ids.isEmpty else { return }
            self.state.setStatus("正在永久删除云端项目…", severity: .info)
            let result = await self.state.cloudDriveService.deletePermanently(account: account, fileIDs: ids)
            if let lastError = result.lastError {
                self.state.setStatus("永久删除失败：\(lastError.message)", severity: .error)
            } else {
                self.state.setStatus("已永久删除云端项目：\(result.succeededCount) 项", severity: .success)
            }
            self.reloadPane(paneID)
        }
    }

    private func confirmAndSignOutCloudAccount(id: UUID) {
        guard let account = state.cloudAccount(id: id) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let confirmed = await WindowSheetCoordinator.confirm(
                in: self.window,
                title: "退出并移除云盘「\(account.displayName)」？",
                message: "将清除钥匙串中的授权令牌及本地离线缓存，云端文件不会被删除。",
                confirmTitle: "退出并移除",
                cancelTitle: "取消",
                style: .warning,
                isDestructive: true
            )
            guard confirmed else { return }

            self.state.deleteCloudAccount(id: id)
            let home = FileManager.default.homeDirectoryForCurrentUser
            let matchingPaneIDs = self.state.tabs.flatMap(\.panes)
                .filter { $0.activeCloudAccountID == id }
                .map(\.id)
            for pid in matchingPaneIDs {
                self.navigatePane(pid, to: home, recordHistory: false, propagateSync: false, fromSync: true)
            }
            self.state.setStatus("已退出并移除云盘账号：\(account.displayName)", severity: .info)
        }
    }

    private func ejectVolume(at url: URL) {
        let volumePath = url.standardizedFileURL.path
        let volumeName = url.lastPathComponent
        state.setStatus("正在推出磁盘 \(volumeName)…", severity: .info)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await FileService.ejectVolume(at: url)
                self.state.refreshVolumesAndCloudsAsync(force: true)
                let home = FileManager.default.homeDirectoryForCurrentUser
                let affectedPaneIDs = self.state.tabs.flatMap(\.panes).compactMap { pane -> UUID? in
                    guard pane.activeCloudAccountID == nil,
                        pane.activeServerID == nil,
                        pane.currentURL.isFileURL
                    else { return nil }
                    let p = pane.currentURL.standardizedFileURL.path
                    if p == volumePath || p.hasPrefix(volumePath + "/") {
                        return pane.id
                    }
                    return nil
                }
                for pid in affectedPaneIDs {
                    self.navigatePane(pid, to: home, recordHistory: false, propagateSync: false, fromSync: true)
                }
                self.state.setStatus("已安全推出磁盘：\(volumeName)", severity: .success)
            } catch {
                let mapped = UserFacingErrorMapper.map(error, action: "推出磁盘「\(volumeName)」")
                self.state.setStatus(mapped.inlineSummary, severity: .error)
                UserFacingErrorMapper.presentAlert(title: "无法推出磁盘「\(volumeName)」", mapped: mapped, for: self.window)
            }
        }
    }

    private func ejectActiveVolume() {
        guard let pane = state.activePane,
            pane.activeCloudAccountID == nil,
            pane.activeServerID == nil,
            pane.currentURL.isFileURL
        else {
            state.setStatus("当前窗格不在可推出的外接磁盘中", severity: .info)
            return
        }
        let panePath = pane.currentURL.standardizedFileURL.path
        let matched = state.cachedVolumeInfos
            .filter { vol in
                let vp = vol.url.standardizedFileURL.path
                if vp == "/" { return panePath.hasPrefix("/") }
                return panePath == vp || panePath.hasPrefix(vp + "/")
            }
            .max { $0.url.standardizedFileURL.path.count < $1.url.standardizedFileURL.path.count }
        guard let matched, matched.isEjectable && !matched.isStartupDisk else {
            state.setStatus("当前磁盘不可推出", severity: .info)
            return
        }
        ejectVolume(at: matched.url)
    }

    // MARK: - 自动化：自动暂存架 / 安装包自动安装 / 一键推出临时磁盘镜像

    private var shouldRunAutoStashWatcher: Bool {
        state.settings.autoStashNewItems || state.settings.autoInstallAppPackages
    }

    public func syncAutoStashService(forceStartInTests: Bool = false) {
        autoStashService.onNewEntriesReady = { [weak self] entries in
            guard let self, self.state.settings.autoStashNewItems, !entries.isEmpty else { return }
            let existingIDs = Set(self.state.stashEntries.map(\.id))
            let fresh = entries.filter { !existingIDs.contains($0.id) }
            guard !fresh.isEmpty else { return }
            let shouldAutoCountdown =
                !self.stashVisible
                || self.stashShelf.countdownState != .inactive
                || self.stashOpenedByAutoDetect
            // 自动弹出暂存架即作为无打扰提醒，不额外覆写状态栏通知
            self.state.addToStash(fresh, origin: .autoDetected, silent: true)
            if shouldAutoCountdown {
                self.stashOpenedByAutoDetect = true
                let hideSeconds = TimeInterval(self.state.settings.stashAutoHideSeconds)
                if hideSeconds > 0 {
                    self.stashShelf.startAutoHideCountdown(seconds: hideSeconds)
                }
            }
        }
        autoStashService.onNewURLsDetected = { [weak self] urls in
            guard let self, self.state.settings.autoInstallAppPackages else { return }
            let dmgs = urls.filter { AppInstallerService.isInstallableDiskImage($0) }
            guard !dmgs.isEmpty else { return }
            self.installPackages(at: dmgs, autoTriggered: true)
        }

        let env = ProcessInfo.processInfo.environment
        let skipLiveWatcher = !forceStartInTests && (env["GOTOO_SNAPSHOT"] != nil || env["XCTestConfigurationFilePath"] != nil)
        if shouldRunAutoStashWatcher && !skipLiveWatcher {
            autoStashService.configure(enabled: true, directoryPaths: state.settings.autoStashDirectories)
        } else {
            autoStashService.stop()
        }
    }

    private func startStashExpiryLoopIfNeeded() {
        stashExpiryTask?.cancel()
        stashExpiryTask = nil
        let env = ProcessInfo.processInfo.environment
        guard env["GOTOO_SNAPSHOT"] == nil, env["XCTestConfigurationFilePath"] == nil else { return }
        stashExpiryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { break }
                self.pruneExpiredStashAndHideIfEmpty()
            }
        }
    }

    @discardableResult
    public func pruneExpiredStashAndHideIfEmpty(now: Date = Date(), maxAge: TimeInterval? = nil) -> Int {
        let removed = state.pruneExpiredStashItems(now: now, maxAge: maxAge)
        if state.stashItems.isEmpty && stashVisible && stashOpenedByAutoDetect {
            stashOpenedByAutoDetect = false
            stashShelf.cancelAutoHideCountdown()
            setStashVisible(false)
        }
        return removed
    }

    private func recordStashUserInteraction() {
        stashOpenedByAutoDetect = false
        stashShelf.cancelAutoHideCountdown()
        state.touchStashInteraction()
    }

    public func buildStashFilesHoverController() -> NSViewController? {
        let items = state.stashItems
        guard !items.isEmpty else { return nil }
        return StashItemsPopoverController(
            items: items,
            expireMinutes: state.settings.stashAutoExpireMinutes,
            onRemoveItem: { [weak self] id in
                self?.recordStashUserInteraction()
                self?.state.removeFromStash(id: id)
            },
            onRevealItem: { [weak self] entry in
                guard let self else { return }
                self.recordStashUserInteraction()
                let dir = entry.isDirectory && !entry.isPackage ? entry.url : entry.url.deletingLastPathComponent()
                self.navigate(to: dir)
                if let pid = self.state.activePane?.id {
                    self.reloadAndSelect(urls: [entry.url], inPane: pid, directory: dir)
                }
            },
            onMoveItem: { [weak self] entry in
                self?.recordStashUserInteraction()
                self?.transferStashEntries([entry], isMove: true)
            },
            onCopyItem: { [weak self] entry in
                self?.recordStashUserInteraction()
                self?.transferStashEntries([entry], isMove: false)
            },
            onBeginItemDrag: { [weak self] in
                self?.recordStashUserInteraction()
                self?.stashShelf.dismissAllHoverPanels()
            },
            onClearAll: { [weak self] in
                self?.recordStashUserInteraction()
                self?.state.clearStash()
            },
            onClose: { [weak self] in
                self?.stashShelf.dismissAllHoverPanels()
            }
        )
    }

    public func presentStashItemsPopover(anchoredTo anchorView: NSView? = nil) {
        guard let vc = buildStashFilesHoverController() else {
            state.setStatus("暂存架为空", severity: .info)
            return
        }
        recordStashUserInteraction()
        if !stashVisible {
            setStashVisible(true)
        }
        let targetView = anchorView ?? stashShelf.stackSummaryViewForTesting
        stashShelf.hoverCoordinator.presentContent(
            vc,
            for: .files,
            anchor: targetView,
            alignment: .leading,
            pinned: true,
            isHoverOpen: false
        )
    }

    public func presentSmartClassifyStash(anchoredTo anchorView: NSView? = nil) {
        let entries = state.stashEntries
        guard !entries.isEmpty else {
            state.setStatus("暂存架当前没有可分类的项目", severity: .info)
            return
        }
        stashOpenedByAutoDetect = false
        stashShelf.cancelAutoHideCountdown()
        state.touchStashInteraction()
        if !stashVisible {
            setStashVisible(true)
        }

        let targetView = anchorView ?? stashShelf
        let loadingVC = StashHoverLoadingController(message: "正在分析智能归类建议…", symbol: "wand.and.stars")
        stashShelf.hoverCoordinator.presentContent(
            loadingVC,
            for: .smartClassify,
            anchor: targetView,
            alignment: .trailing,
            pinned: true,
            isHoverOpen: false
        )
        loadSmartClassifyHoverController(anchoredTo: targetView, pinned: true) { [weak self] readyVC in
            self?.stashShelf.hoverCoordinator.replaceActiveContent(with: readyVC, for: .smartClassify)
        }
    }

    private func loadSmartClassifyHoverController(
        anchoredTo anchorView: NSView,
        pinned: Bool,
        onReady: @escaping @MainActor (NSViewController) -> Void
    ) {
        let entries = state.stashEntries
        guard !entries.isEmpty else { return }
        stashSmartClassifyRequestGeneration += 1
        let requestGen = stashSmartClassifyRequestGeneration

        Task { @MainActor [weak self] in
            guard let self, self.stashSmartClassifyRequestGeneration == requestGen else { return }
            let localURLs = entries.filter { !$0.isRemote && $0.url.isFileURL }.map(\.url)
            let summaries = await self.state.aiCoordinator.buildContextSummaries(urls: localURLs)
            guard self.stashSmartClassifyRequestGeneration == requestGen else { return }

            var ocrByPath: [String: String] = [:]
            for s in summaries {
                if let snippet = s.ocrSnippet, !snippet.isEmpty {
                    ocrByPath[URL(fileURLWithPath: s.path).standardizedFileURL.path] = snippet
                }
            }
            let watchRules = (try? self.state.aiCoordinator.inboxEngine?.listRules()) ?? []
            let activeDir = (self.state.activePane?.currentURL.isFileURL == true) ? self.state.activePane?.currentURL : nil
            let bookmarks = self.state.settings.bookmarks
            let initialScope = self.state.settings.stashSmartClassifyScope
            let suggestions = self.stashSmartClassifier.suggestDestinations(
                for: entries,
                scope: initialScope,
                activeDirectory: activeDir,
                bookmarks: bookmarks,
                watchRules: watchRules,
                ocrSnippetsByPath: ocrByPath
            )
            guard !suggestions.isEmpty else {
                if self.stashShelf.hoverCoordinator.activeTrigger == .smartClassify {
                    self.stashShelf.dismissAllHoverPanels()
                }
                self.state.setStatus("暂存架中没有可移动的本地文件", severity: .info)
                return
            }

            weak var weakVC: StashSmartClassifyPopoverController?
            let vc = StashSmartClassifyPopoverController(
                suggestions: suggestions,
                currentScope: initialScope,
                onConfirm: { [weak self] chosen in
                    self?.recordStashUserInteraction()
                    self?.stashShelf.dismissAllHoverPanels()
                    Task { @MainActor in
                        await self?.executeSmartClassifySuggestions(chosen)
                    }
                },
                onOpenGhostDiff: { [weak self] chosen in
                    self?.recordStashUserInteraction()
                    self?.stashShelf.dismissAllHoverPanels()
                    guard let self else { return }
                    let plan = self.stashSmartClassifier.buildActionPlan(from: chosen)
                    self.presentGhostDiff(for: plan) { [weak self] _ in
                        guard let self else { return }
                        let fm = FileManager.default
                        for s in chosen where !fm.fileExists(atPath: s.entry.url.path) {
                            self.state.removeFromStash(id: s.entry.id)
                        }
                    }
                },
                onCancel: { [weak self] in
                    self?.stashShelf.dismissAllHoverPanels()
                },
                onScopeChanged: { [weak self] nextScope in
                    guard let self else { return }
                    self.state.updateSettings { $0.stashSmartClassifyScope = nextScope }
                    let updated = self.stashSmartClassifier.suggestDestinations(
                        for: entries,
                        scope: nextScope,
                        activeDirectory: activeDir,
                        bookmarks: bookmarks,
                        watchRules: watchRules,
                        ocrSnippetsByPath: ocrByPath
                    )
                    weakVC?.updateSuggestions(updated, scope: nextScope)
                },
                onInteractionPin: { [weak self] in
                    self?.recordStashUserInteraction()
                    self?.stashShelf.hoverCoordinator.pinActivePanel()
                },
                onModalPickerStateChanged: { [weak self] isActive in
                    self?.stashShelf.hoverCoordinator.setModalChildActive(isActive)
                }
            )
            weakVC = vc
            _ = anchorView
            _ = pinned
            onReady(vc)
        }
    }

    @discardableResult
    public func executeSmartClassifySuggestions(_ suggestions: [StashMoveSuggestion]) async -> Int {
        let selected = suggestions.filter(\.isSelected)
        guard !selected.isEmpty else { return 0 }

        var processedCount = 0
        let installItems = selected.filter(\.isInstallAction)
        if !installItems.isEmpty {
            let installResults = await installPackagesAsync(at: installItems.map(\.entry.url), autoTriggered: false)
            for (item, res) in zip(installItems, installResults) where res.succeeded {
                state.removeFromStash(id: item.entry.id)
                processedCount += 1
            }
        }

        let moveItems = selected.filter { !$0.isInstallAction }
        if !moveItems.isEmpty {
            let rawPlan = stashSmartClassifier.buildActionPlan(from: moveItems)
            let validated = PrivacyGuard.validatePlan(rawPlan, settings: state.settings.ai)
            if !validated.operations.isEmpty {
                let journal = state.aiCoordinator.journal
                let aiSettings = state.settings.ai
                let report = await Task.detached(priority: .userInitiated) {
                    AIPlanExecutor.execute(plan: validated, journal: journal, settings: aiSettings)
                }.value

                let fm = FileManager.default
                for item in moveItems where !fm.fileExists(atPath: item.entry.url.path) {
                    state.removeFromStash(id: item.entry.id)
                }
                processedCount += report.succeededCount
                if report.errors.isEmpty {
                    state.setStatus("已智能归类移动 \(processedCount) 项（支持 ⌘Z 撤回）", severity: .success)
                } else {
                    state.setStatus("已归类 \(processedCount) 项，\(report.errors.count) 项失败", severity: .error)
                    presentExecutionErrorSheet(report: report, originalPlan: validated)
                }
            } else {
                state.setStatus("所选项目已在建议目录或受隐私保护策略跳过", severity: .info)
            }
        }

        if state.stashItems.isEmpty && stashVisible && stashOpenedByAutoDetect {
            stashOpenedByAutoDetect = false
            stashShelf.cancelAutoHideCountdown()
            setStashVisible(false)
        }
        reloadAllVisiblePanes()
        return processedCount
    }

    public func setAutoStashNewItems(_ enabled: Bool) {
        if state.settings.autoStashNewItems != enabled {
            state.updateSettings { $0.autoStashNewItems = enabled }
        } else {
            stashShelf.setAutoStashEnabled(enabled)
            syncAutoStashService()
        }
        let dirsDesc: String
        if state.settings.autoStashDirectories.isEmpty {
            dirsDesc = "下载目录"
        } else {
            dirsDesc = state.settings.autoStashDirectories
                .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).lastPathComponent }
                .joined(separator: "、")
        }
        state.setStatus(
            enabled ? "已开启自动收入暂存架（监控：\(dirsDesc)）" : "已关闭新内容自动进入暂存架",
            severity: .info
        )
    }

    public func toggleAutoStashNewItems() {
        setAutoStashNewItems(!state.settings.autoStashNewItems)
    }

    // MARK: - App Uninstall & Leftover Cleanup

    private func makeUninstallCancelAction(for operationID: UUID) -> StatusAction {
        StatusAction(title: GotooL10n.text("common.cancel", defaultValue: "Cancel")) { [weak self] in
            self?.cancelActiveUninstall(id: operationID)
        }
    }

    private func cancelActiveUninstall(id: UUID) {
        guard activeUninstallID == id else { return }
        activeUninstallTask?.cancel()
        state.setStatus(
            GotooL10n.text("appUninstall.status.cancelling", defaultValue: "Cancelling uninstall…"),
            severity: .info
        )
    }

    private func runUninstallFlow(
        appEntries: [FileEntry],
        accompanyingNonAppEntries: [FileEntry],
        mode: AppUninstallMode,
        includeTraces: Bool,
        targetPaneID: UUID?,
        onRemovablePlans:
            @escaping @MainActor (
                MainWindowController,
                [AppUninstallPlan],
                [AppUninstallPlan],
                UUID?,
                StatusAction
            ) async -> Void
    ) -> Task<Void, Never> {
        let resolvedPaneID = targetPaneID ?? state.activePane?.id
        let service = appUninstallService
        let appURLs = appEntries.map(\.url)
        let operationID = UUID()
        activeUninstallID = operationID
        let cancelAction = makeUninstallCancelAction(for: operationID)
        state.setStatus(
            GotooL10n.text("appUninstall.status.scanning", defaultValue: "Scanning application leftovers…"),
            severity: .info,
            action: cancelAction
        )
        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.activeUninstallID == operationID {
                    self.activeUninstallID = nil
                    self.activeUninstallTask = nil
                }
            }
            let plans = await Task.detached(priority: .userInitiated) {
                service.scanPlans(for: appURLs, includeTraces: includeTraces)
            }.value
            guard let self else { return }
            if Task.isCancelled {
                self.state.setStatus(
                    GotooL10n.text("appUninstall.status.cancelled", defaultValue: "Uninstall cancelled"),
                    severity: .info
                )
                return
            }

            let blockedPlans = plans.filter { $0.app.protection != .none }
            let removablePlans = plans.filter { $0.app.protection == .none }

            if removablePlans.isEmpty {
                if !blockedPlans.isEmpty {
                    self.presentBlockedAppsNotice(blockedPlans)
                }
                if !accompanyingNonAppEntries.isEmpty {
                    await self.removeNonAppEntries(accompanyingNonAppEntries, mode: mode, targetPaneID: resolvedPaneID)
                }
                return
            }

            await onRemovablePlans(self, removablePlans, blockedPlans, resolvedPaneID, cancelAction)
        }
        activeUninstallTask = task
        return task
    }

    @discardableResult
    public func uninstallApps(
        entries: [FileEntry],
        accompanyingNonAppEntries: [FileEntry] = [],
        mode: AppUninstallMode = .moveToTrash,
        targetPaneID: UUID? = nil
    ) -> Task<Void, Never> {
        runUninstallFlow(
            appEntries: entries,
            accompanyingNonAppEntries: accompanyingNonAppEntries,
            mode: mode,
            includeTraces: true,
            targetPaneID: targetPaneID
        ) { controller, removablePlans, blockedPlans, resolvedPaneID, cancelAction in
            let decision = await AppUninstallSheetController.present(
                plans: removablePlans,
                accompanyingNonAppEntries: accompanyingNonAppEntries,
                mode: mode,
                in: controller.window
            )
            if Task.isCancelled {
                controller.state.setStatus(
                    GotooL10n.text("appUninstall.status.cancelled", defaultValue: "Uninstall cancelled"),
                    severity: .info
                )
                return
            }

            let selectedTraceURLsByPlanID: [String: [URL]]
            let confirmedNonAppKeys: Set<String>
            switch decision {
            case .cancel:
                controller.state.setStatus(
                    GotooL10n.text("appUninstall.status.cancelled", defaultValue: "Uninstall cancelled"),
                    severity: .info
                )
                return
            case .appOnly(let confirmedNonAppURLs):
                selectedTraceURLsByPlanID = [:]
                confirmedNonAppKeys = Set(confirmedNonAppURLs.map { AppUninstallService.normalizedPathKey(for: $0) })
            case .appAndTraces(let pickedURLs, let confirmedNonAppURLs):
                let pickedKeys = Set(pickedURLs.map { AppUninstallService.normalizedPathKey(for: $0) })
                var mapping: [String: [URL]] = [:]
                for plan in removablePlans {
                    let planKey = AppUninstallService.normalizedPathKey(for: plan.app.appURL)
                    mapping[planKey] = plan.traces.filter { pickedKeys.contains($0.id) }.map(\.url)
                }
                selectedTraceURLsByPlanID = mapping
                confirmedNonAppKeys = Set(confirmedNonAppURLs.map { AppUninstallService.normalizedPathKey(for: $0) })
            }
            let confirmedNonAppEntries = accompanyingNonAppEntries.filter {
                confirmedNonAppKeys.contains(AppUninstallService.normalizedPathKey(for: $0.url))
            }

            await controller.executeUninstallPlans(
                removablePlans: removablePlans,
                blockedPlans: blockedPlans,
                selectedTraceURLsByPlanID: selectedTraceURLsByPlanID,
                accompanyingNonAppEntries: confirmedNonAppEntries,
                mode: mode,
                targetPaneID: resolvedPaneID,
                cancelAction: cancelAction
            )
        }
    }

    @discardableResult
    public func performAppOnlyUninstall(
        _ appEntries: [FileEntry],
        accompanyingNonAppEntries: [FileEntry] = [],
        mode: AppUninstallMode = .moveToTrash,
        targetPaneID: UUID? = nil
    ) -> Task<Void, Never> {
        runUninstallFlow(
            appEntries: appEntries,
            accompanyingNonAppEntries: accompanyingNonAppEntries,
            mode: mode,
            includeTraces: false,
            targetPaneID: targetPaneID
        ) { controller, removablePlans, blockedPlans, resolvedPaneID, cancelAction in
            await controller.executeUninstallPlans(
                removablePlans: removablePlans,
                blockedPlans: blockedPlans,
                selectedTraceURLsByPlanID: [:],
                accompanyingNonAppEntries: accompanyingNonAppEntries,
                mode: mode,
                targetPaneID: resolvedPaneID,
                cancelAction: cancelAction
            )
        }
    }

    private func executeUninstallPlans(
        removablePlans: [AppUninstallPlan],
        blockedPlans: [AppUninstallPlan],
        selectedTraceURLsByPlanID: [String: [URL]],
        accompanyingNonAppEntries: [FileEntry],
        mode: AppUninstallMode,
        targetPaneID: UUID?,
        cancelAction: StatusAction? = nil
    ) async {
        let service = appUninstallService
        var plansToRun: [AppUninstallPlan] = []
        for plan in removablePlans {
            if Task.isCancelled {
                state.setStatus(
                    GotooL10n.text("appUninstall.status.cancelled", defaultValue: "Uninstall cancelled"),
                    severity: .info
                )
                return
            }
            let ready = await ensureAppNotRunning(plan.app, service: service, cancelAction: cancelAction)
            if Task.isCancelled {
                state.setStatus(
                    GotooL10n.text("appUninstall.status.cancelled", defaultValue: "Uninstall cancelled"),
                    severity: .info
                )
                return
            }
            if ready {
                plansToRun.append(plan)
            }
        }
        guard !plansToRun.isEmpty || !accompanyingNonAppEntries.isEmpty else {
            state.setStatus(
                GotooL10n.text("appUninstall.status.cancelled", defaultValue: "Uninstall cancelled"),
                severity: .info
            )
            return
        }

        let parentDirs = Set(
            plansToRun.map { $0.app.appURL.deletingLastPathComponent() }
                + accompanyingNonAppEntries.map { $0.url.deletingLastPathComponent() }
        )

        var results: [AppUninstallResult] = []
        var anyCancelled = false
        for plan in plansToRun {
            if Task.isCancelled {
                anyCancelled = true
                break
            }
            let planKey = AppUninstallService.normalizedPathKey(for: plan.app.appURL)
            let picked = selectedTraceURLsByPlanID[planKey] ?? []
            let removeStatus: String
            if picked.isEmpty {
                removeStatus = String(
                    format: GotooL10n.text("appUninstall.status.removingAppFormat", defaultValue: "Removing \"%@\"…"),
                    plan.app.displayName
                )
            } else {
                removeStatus = String(
                    format: GotooL10n.text(
                        "appUninstall.status.removingAppAndTracesFormat",
                        defaultValue: "Removing \"%@\" and %lld leftover item(s)…"
                    ),
                    plan.app.displayName,
                    Int64(picked.count)
                )
            }
            state.setStatus(removeStatus, severity: .info, action: cancelAction)
            let result = await Task.detached(priority: .userInitiated) {
                service.uninstall(plan: plan, selectedTraceURLs: picked, mode: mode)
            }.value
            results.append(result)
            if result.userCancelled || Task.isCancelled {
                anyCancelled = true
                break
            }
        }

        var allTrashedPairs: [(original: URL, trashed: URL)] = results.flatMap { res in
            res.trashedPairs.map { ($0.original, $0.trashed) }
        }
        var nonAppFailure: FileOpError?
        var removedNonAppCount = 0
        if !anyCancelled && !Task.isCancelled && !accompanyingNonAppEntries.isEmpty {
            let nonAppURLs = accompanyingNonAppEntries.map(\.url)
            state.setStatus(
                String(
                    format: GotooL10n.text(
                        "appUninstall.status.removingNonAppItemsFormat",
                        defaultValue: "Removing %lld co-selected item(s)…"
                    ),
                    Int64(nonAppURLs.count)
                ),
                severity: .info,
                action: cancelAction
            )
            if mode == .moveToTrash {
                let res = await Task.detached(priority: .userInitiated) {
                    FileService.trashURLsReturningTrashed(nonAppURLs)
                }.value
                switch res {
                case .success(let pairs):
                    removedNonAppCount = pairs.count
                    allTrashedPairs.append(contentsOf: pairs)
                case .failure(let err):
                    nonAppFailure = err
                }
            } else {
                let res = await Task.detached(priority: .userInitiated) {
                    FileService.deleteURLs(nonAppURLs, directly: true)
                }.value
                switch res {
                case .success:
                    removedNonAppCount = nonAppURLs.count
                case .failure(let err):
                    nonAppFailure = err
                }
            }
            if Task.isCancelled {
                anyCancelled = true
            }
        }

        if !allTrashedPairs.isEmpty {
            let undoLabel = String(
                format: GotooL10n.text("appUninstall.undo.label", defaultValue: "Move %lld item(s) to Trash"),
                Int64(allTrashedPairs.count)
            )
            state.undoService.record(.trashed(allTrashedPairs, label: undoLabel))
        }

        let undoAction: StatusAction? =
            allTrashedPairs.isEmpty
            ? nil
            : StatusAction(title: GotooL10n.text("common.undo", defaultValue: "Undo")) { [weak self] in
                self?.undoLastFileOp()
            }

        if let pid = targetPaneID, paneExists(id: pid) {
            state.updatePane(id: pid) {
                $0.selection = []
                $0.resolvedSelectedEntries = []
            }
        }
        for dir in parentDirs {
            reloadVisiblePanesMatching(url: dir)
        }
        if let pid = targetPaneID, paneExists(id: pid) {
            reloadPane(pid)
        }
        resyncVisibleLocalPanes()

        if anyCancelled {
            state.setStatus(
                GotooL10n.text("appUninstall.status.cancelled", defaultValue: "Uninstall cancelled"),
                severity: .info,
                action: undoAction
            )
            return
        }

        let removedAppCount = results.filter(\.appRemoved).count
        let removedTraceCount = results.reduce(0) { $0 + $1.removedTraceURLs.count }
        let totalSucceededCount = removedAppCount + removedTraceCount + removedNonAppCount

        let needsAppManagement = results.contains { $0.needsAppManagementPermission }
        let failedDetails = results.flatMap { res in
            res.failedItems.map { "\($0.url.lastPathComponent): \($0.errorMessage ?? GotooL10n.text("common.unknownError", defaultValue: "Unknown error"))" }
        }
        var allFailureLines = failedDetails
        if let nonAppFailure {
            allFailureLines.append(nonAppFailure.message)
        }

        if needsAppManagement {
            let additionalFailureLines =
                results.flatMap { res in
                    res.failedItems
                        .filter { !$0.needsAppManagementPermission }
                        .map { "\($0.url.lastPathComponent): \($0.errorMessage ?? GotooL10n.text("common.unknownError", defaultValue: "Unknown error"))" }
                } + (nonAppFailure.map { [$0.message] } ?? [])
            await presentAppManagementPermissionAlert(
                for: results,
                additionalFailureLines: additionalFailureLines,
                succeededCount: totalSucceededCount,
                undoAction: undoAction
            )
            return
        }

        if !allFailureLines.isEmpty {
            let message: String
            if totalSucceededCount > 0 {
                let header = String(
                    format: GotooL10n.text(
                        "appUninstall.alert.partialFailedHeaderFormat",
                        defaultValue: "Removed %lld item(s), but %lld item(s) failed:"
                    ),
                    Int64(totalSucceededCount),
                    Int64(allFailureLines.count)
                )
                message = ([header] + allFailureLines).joined(separator: "\n")
            } else {
                message = allFailureLines.joined(separator: "\n")
            }
            let err = FileOpError(message: message)
            state.setStatus(err.inlineSummary, severity: .error, action: undoAction)
            WindowSheetCoordinator.inform(
                in: window,
                title: GotooL10n.text("appUninstall.alert.failedTitle", defaultValue: "Uninstall Failed"),
                message: message,
                okTitle: GotooL10n.text("common.ok", defaultValue: "OK"),
                style: .warning
            )
            return
        }

        let summary: String
        if removedTraceCount > 0 && removedNonAppCount > 0 {
            summary = String(
                format: GotooL10n.text(
                    "appUninstall.status.succeededWithTracesAndNonApp",
                    defaultValue: "Removed %lld app(s), %lld leftover item(s), and %lld other item(s)"
                ),
                Int64(removedAppCount),
                Int64(removedTraceCount),
                Int64(removedNonAppCount)
            )
        } else if removedTraceCount > 0 {
            summary = String(
                format: GotooL10n.text(
                    "appUninstall.status.succeededWithTraces",
                    defaultValue: "Removed %lld app(s) and %lld leftover item(s)"
                ),
                Int64(removedAppCount),
                Int64(removedTraceCount)
            )
        } else if removedNonAppCount > 0 {
            summary = String(
                format: GotooL10n.text(
                    "appUninstall.status.succeededAppAndNonApp",
                    defaultValue: "Removed %lld app(s) and %lld other item(s)"
                ),
                Int64(removedAppCount),
                Int64(removedNonAppCount)
            )
        } else {
            summary = String(
                format: GotooL10n.text(
                    "appUninstall.status.succeededAppOnly",
                    defaultValue: "Removed %lld app(s)"
                ),
                Int64(removedAppCount)
            )
        }
        let finalStatus =
            blockedPlans.isEmpty
            ? summary
            : String(
                format: GotooL10n.text(
                    "appUninstall.status.skippedProtectedSuffix",
                    defaultValue: "%@ (skipped %lld protected app(s))"
                ),
                summary,
                Int64(blockedPlans.count)
            )
        state.setStatus(finalStatus, severity: .success, action: undoAction)
    }

    private func ensureAppNotRunning(
        _ app: AppBundleIdentity,
        service: AppUninstallService,
        cancelAction: StatusAction? = nil
    ) async -> Bool {
        let initialPIDs = service.backend.runningProcessIDs(forBundleIdentifier: app.bundleIdentifier, appURL: app.appURL)
        guard !initialPIDs.isEmpty else { return true }

        state.setStatus(
            String(
                format: GotooL10n.text("appUninstall.status.waitingForQuitFormat", defaultValue: "Waiting for \"%@\" to quit…"),
                app.displayName
            ),
            severity: .info,
            action: cancelAction
        )
        _ = service.backend.terminateRunningApps(bundleIdentifier: app.bundleIdentifier, appURL: app.appURL, force: false)
        for _ in 0..<14 {
            if Task.isCancelled { return false }
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch {
                return false
            }
            if Task.isCancelled { return false }
            if service.backend.runningProcessIDs(forBundleIdentifier: app.bundleIdentifier, appURL: app.appURL).isEmpty {
                return true
            }
        }
        if Task.isCancelled { return false }

        let confirmedForce = await WindowSheetCoordinator.confirm(
            in: window,
            title: String(
                format: GotooL10n.text("appUninstall.forceQuit.title", defaultValue: "\"%@\" is still running"),
                app.displayName
            ),
            message: GotooL10n.text(
                "appUninstall.forceQuit.message",
                defaultValue: "Force quit the app to continue uninstalling? Unsaved changes in that app may be lost."
            ),
            confirmTitle: GotooL10n.text("appUninstall.forceQuit.confirm", defaultValue: "Force Quit & Continue"),
            cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .warning,
            isDestructive: true
        )
        guard confirmedForce, !Task.isCancelled else { return false }

        state.setStatus(
            String(
                format: GotooL10n.text("appUninstall.status.waitingForQuitFormat", defaultValue: "Waiting for \"%@\" to quit…"),
                app.displayName
            ),
            severity: .info,
            action: cancelAction
        )
        _ = service.backend.terminateRunningApps(bundleIdentifier: app.bundleIdentifier, appURL: app.appURL, force: true)
        for _ in 0..<8 {
            if Task.isCancelled { return false }
            do {
                try await Task.sleep(for: .milliseconds(125))
            } catch {
                return false
            }
            if Task.isCancelled { return false }
            if service.backend.runningProcessIDs(forBundleIdentifier: app.bundleIdentifier, appURL: app.appURL).isEmpty {
                return true
            }
        }
        return !Task.isCancelled
    }

    private func removeNonAppEntries(_ entries: [FileEntry], mode: AppUninstallMode, targetPaneID: UUID?) async {
        switch mode {
        case .moveToTrash:
            let task = performLocalMoveToTrash(entries, targetPaneID: targetPaneID)
            await task.value
        case .deleteImmediately:
            let task = performDirectDelete(entries, targetPaneID: targetPaneID)
            await task.value
        }
    }

    private func presentBlockedAppsNotice(_ blockedPlans: [AppUninstallPlan]) {
        let hasSelf = blockedPlans.contains { $0.app.protection == .runningSelf }
        let title =
            hasSelf
            ? GotooL10n.text("appUninstall.blocked.selfTitle", defaultValue: "Cannot Uninstall Gotoo")
            : GotooL10n.text("appUninstall.blocked.sipTitle", defaultValue: "Protected by macOS")
        let names = blockedPlans.map(\.app.displayName).joined(separator: ", ")
        let message =
            hasSelf
            ? GotooL10n.text(
                "appUninstall.blocked.selfMessage",
                defaultValue: "Gotoo cannot uninstall itself while running. Quit Gotoo first and remove it from Finder."
            )
            : String(
                format: GotooL10n.text(
                    "appUninstall.blocked.sipMessage",
                    defaultValue: "%@ is protected by macOS System Integrity Protection and cannot be removed."
                ),
                names
            )
        state.setStatus(message, severity: .info)
        WindowSheetCoordinator.inform(
            in: window,
            title: title,
            message: message,
            okTitle: GotooL10n.text("common.ok", defaultValue: "OK"),
            style: .informational
        )
    }

    private func presentAppManagementPermissionAlert(
        for results: [AppUninstallResult],
        additionalFailureLines: [String] = [],
        succeededCount: Int = 0,
        undoAction: StatusAction? = nil
    ) async {
        let blockedNames = results.filter(\.needsAppManagementPermission).map(\.appDisplayName).joined(separator: ", ")
        let title = GotooL10n.text("appUninstall.permission.title", defaultValue: "App Management Permission Required")
        let baseMessage = String(
            format: GotooL10n.text(
                "appUninstall.permission.message",
                defaultValue:
                    "macOS blocked removal of %@. Enable Gotoo in System Settings > Privacy & Security > App Management, then try again."
            ),
            blockedNames.isEmpty ? "the app" : blockedNames
        )
        var messageParts: [String] = [baseMessage]
        if succeededCount > 0 {
            messageParts.append(
                String(
                    format: GotooL10n.text(
                        "appUninstall.permission.partialSucceededFormat",
                        defaultValue: "Removed %lld other item(s)."
                    ),
                    Int64(succeededCount)
                )
            )
        }
        if !additionalFailureLines.isEmpty {
            let extraHeader = GotooL10n.text(
                "appUninstall.permission.additionalFailuresHeader",
                defaultValue: "Additional errors:"
            )
            messageParts.append(([extraHeader] + additionalFailureLines).joined(separator: "\n"))
        }
        let fullMessage = messageParts.joined(separator: "\n\n")

        let settingsAction = StatusAction(
            title: GotooL10n.text("appUninstall.permission.openSettings", defaultValue: "Open App Management Settings")
        ) {
            FileService.openAppManagementSettings()
        }
        state.setStatus(baseMessage, severity: .error, action: undoAction ?? settingsAction)

        let openSettings = await WindowSheetCoordinator.confirm(
            in: window,
            title: title,
            message: fullMessage,
            confirmTitle: GotooL10n.text("appUninstall.permission.openSettings", defaultValue: "Open App Management Settings"),
            cancelTitle: GotooL10n.text("common.ok", defaultValue: "OK"),
            style: .warning,
            isDestructive: false
        )
        if openSettings {
            FileService.openAppManagementSettings()
        }
    }

    public func installSelectedPackages() {
        let urls =
            activeSelection
            .filter { !$0.isRemote && $0.url.isFileURL }
            .map(\.url)
        installPackages(at: urls, autoTriggered: false)
    }

    public func installPackages(at urls: [URL], autoTriggered: Bool = false) {
        Task { @MainActor [weak self] in
            _ = await self?.installPackagesAsync(at: urls, autoTriggered: autoTriggered)
        }
    }

    @discardableResult
    public func installPackagesAsync(at urls: [URL], autoTriggered: Bool = false) async -> [AppInstallResult] {
        let candidates = urls.filter { url in
            guard url.isFileURL, AppInstallerService.isInstallablePackage(url) else { return false }
            if AppInstallerService.isAppBundleURL(url),
                AppInstallerService.isURL(url, insideDirectory: AppInstallerService.defaultApplicationsDirectory)
            {
                return false
            }
            return true
        }
        guard !candidates.isEmpty else {
            if !autoTriggered {
                state.setStatus("请选择 .dmg、.zip 或 .app 安装包", severity: .info)
            }
            return []
        }

        let targetLabel =
            candidates.count == 1
            ? candidates[0].lastPathComponent
            : "\(candidates.count) 个安装包"
        state.setStatus("正在自动安装 \(targetLabel) 到「应用程序」…", severity: .info)

        let autoEject = state.settings.autoEjectAfterAppInstall
        var results: [AppInstallResult] = []
        for url in candidates {
            let res = await appInstallerService.installPackage(
                at: url,
                autoEjectDiskImage: autoEject
            )
            results.append(res)
        }

        let installedApps = results.flatMap(\.installedAppNames)
        if !installedApps.isEmpty {
            reloadVisiblePanesMatching(url: AppInstallerService.defaultApplicationsDirectory)
            state.refreshVolumesAndCloudsAsync(force: true)
        }

        if results.count == 1, let only = results.first {
            state.setStatus(only.summaryMessage, severity: only.succeeded ? .success : .error)
        } else {
            let okCount = results.filter(\.succeeded).count
            let failCount = results.count - okCount
            if failCount == 0 {
                let appList = installedApps.joined(separator: "、")
                state.setStatus("已自动安装 \(installedApps.count) 个应用到「应用程序」：\(appList)", severity: .success)
            } else if okCount == 0 {
                state.setStatus(results.first?.errorMessage ?? "安装包自动安装失败", severity: .error)
            } else {
                state.setStatus("已安装 \(okCount) 个安装包，\(failCount) 个失败", severity: .error)
            }
        }
        NotificationService.shared.notifyAutoInstallFinished(
            results: results,
            settings: state.settings.notifications
        )
        return results
    }

    @discardableResult
    public func ejectAllAppDiskImagesAsync() async -> DiskImageEjectReport {
        state.setStatus("正在扫描并推出应用程序临时挂载磁盘…", severity: .info)
        let report = await diskImageEjectService.ejectAllAppDiskImages()
        if !report.ejected.isEmpty {
            state.refreshVolumesAndCloudsAsync(force: true)
            let home = FileManager.default.homeDirectoryForCurrentUser
            let ejectedPaths = report.ejected.map { $0.mountPoint.standardizedFileURL.path }
            let affectedPaneIDs = state.tabs.flatMap(\.panes).compactMap { pane -> UUID? in
                guard pane.activeCloudAccountID == nil,
                    pane.activeServerID == nil,
                    pane.currentURL.isFileURL
                else { return nil }
                let p = pane.currentURL.standardizedFileURL.path
                if ejectedPaths.contains(where: { vp in p == vp || p.hasPrefix(vp + "/") }) {
                    return pane.id
                }
                return nil
            }
            for pid in affectedPaneIDs {
                navigatePane(pid, to: home, recordHistory: false, propagateSync: false, fromSync: true)
            }
        }
        let severity: StatusSeverity
        if report.attemptedCount == 0 {
            severity = .info
        } else if report.succeeded {
            severity = .success
        } else {
            severity = .error
        }
        state.setStatus(report.summaryMessage, severity: severity)
        return report
    }

    public func ejectAllAppDiskImages() {
        Task { @MainActor [weak self] in
            _ = await self?.ejectAllAppDiskImagesAsync()
        }
    }

    private func handleDropToCloudAccount(accountID: UUID, urls: [URL]) {
        guard let account = state.cloudAccount(id: accountID) else {
            state.setStatus("未找到云盘账号配置", severity: .error)
            return
        }
        uploadLocalURLsToCloud(urls, account: account, folderID: account.rootFolderID, paneID: state.activePane?.id)
    }

    private func openSidebarNodeInNewTab(_ node: SidebarNode) {
        if node.kind == .smartFolder, let sf = node.smartFolder {
            let baseURL: URL
            if let scopePath = sf.scopePath, !scopePath.isEmpty {
                baseURL = URL(fileURLWithPath: (scopePath as NSString).expandingTildeInPath)
            } else {
                baseURL = state.activePane?.currentURL ?? FileManager.default.homeDirectoryForCurrentUser
            }
            let tab = state.addTab(url: baseURL)
            if let firstPaneID = tab.panes.first?.id {
                openSmartFolder(sf, in: firstPaneID)
            }
            return
        }
        if node.kind == .cloudAccount, let accountID = node.cloudAccountID {
            guard let account = state.cloudAccount(id: accountID) else { return }
            let rootURL = CloudLocationURL.make(
                provider: account.provider,
                accountID: account.id,
                remoteID: account.rootFolderID
            )
            let tab = state.addTab(url: rootURL)
            if let firstPaneID = tab.panes.first?.id {
                loadCloudDirectory(
                    paneID: firstPaneID,
                    accountID: account.id,
                    folderID: account.rootFolderID,
                    folderName: account.displayName,
                    recordHistory: false
                )
            }
            return
        }
        if let path = node.path {
            let url =
                path.hasPrefix("\(HomeLocationURL.scheme)://")
                ? HomeLocationURL.startURL
                : URL(fileURLWithPath: path)
            state.addTab(url: url)
            reloadAllVisiblePanes()
            syncTabBar()
            syncWorkspace()
            syncToolbarAndStatus()
        }
    }
}

// MARK: - Spacebar QuickLook Panel Support

extension MainWindowController: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {

    public override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    public override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
        }
    }

    public override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            cancelRemoteQuickLookDownload()
            quickLookOverrideURLs = nil
            panel.dataSource = nil
            panel.delegate = nil
        }
    }

    internal func resolvedQuickLookURLs() -> [URL] {
        if let override = quickLookOverrideURLs, !override.isEmpty {
            return override
        }
        let currentPane = state.activePane
        return activeSelection.compactMap { entry in
            if let parsed = CloudLocationURL.parse(entry.url),
                let acc = state.cloudAccount(id: parsed.accountID),
                state.cloudDriveService.isMaterialized(account: acc, entry: entry)
            {
                return state.cloudDriveService.cachedFileURL(account: acc, entry: entry)
            }
            if let parsedArchive = ArchiveLocationURL.parse(entry.url),
                !entry.isDirectory
            {
                return ArchivePreviewCache.shared.cachedFileURL(
                    entryPath: parsedArchive.internalPath,
                    in: parsedArchive.archiveURL
                )
            }
            if entry.isRemote,
                !entry.isDirectory,
                let cfg = resolveRemoteServerConfig(for: entry, pane: currentPane)
            {
                let key = Self.makeRemotePreviewCacheKey(for: entry, serverID: cfg.id)
                return RemotePreviewCache.shared.cachedFileURL(key: key)
            }
            return (!entry.isRemote && entry.url.isFileURL) ? entry.url : nil
        }
    }

    public func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        resolvedQuickLookURLs().count
    }

    public func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        resolvedQuickLookURLs()[safe: index] as NSURL?
    }

    public func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown, (123...126).contains(event.keyCode) else {
            return false
        }
        guard let browserView = workspaceGrid.activePaneView(for: state.activeTab)?.browserView else {
            return false
        }
        return browserView.forwardQuickLookArrowKey(event)
    }
}

@MainActor
// MARK: - Project Hubs & Web Bookmarks

extension MainWindowController {
    public func promptCreateProjectHub() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let title = GotooL10n.text("hub.prompt.createTitle", defaultValue: "New Project Hub")
            let message = GotooL10n.text(
                "hub.prompt.createMessage",
                defaultValue: "Create a virtual project hub to pin folders, files, and web links without moving them on disk."
            )
            let initial = GotooL10n.text("hub.prompt.defaultName", defaultValue: "Project Hub")
            guard let name = await self.promptTextSheet(title: title, message: message, initial: initial) else { return }
            let hub = self.state.createProjectHub(name: name)
            self.navigate(to: hub.hubURL)
        }
    }

    public func promptRenameProjectHub(id: UUID) {
        guard let existing = state.projectHub(id: id) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let title = GotooL10n.text("hub.prompt.renameTitle", defaultValue: "Rename Project Hub")
            let message = GotooL10n.text("hub.prompt.renameMessage", defaultValue: "Enter a new name for this project hub.")
            guard let name = await self.promptTextSheet(title: title, message: message, initial: existing.name) else { return }
            self.state.renameProjectHub(id: id, name: name)
            self.syncTabBar()
            self.syncWorkspace()
            self.syncToolbarAndStatus()
        }
    }

    public func deleteProjectHubAndHandleOpenPanes(id: UUID) {
        let activePaneIsHub = state.activePane.flatMap { ProjectHubLocationURL.parse($0.currentURL) } == id
        state.deleteProjectHub(id: id)
        if activePaneIsHub, let pid = state.activePane?.id {
            navigatePane(pid, to: FileManager.default.homeDirectoryForCurrentUser)
        } else {
            syncWorkspace()
        }
    }

    public func pinURLsToProjectHub(_ urls: [URL], hubID: UUID) {
        let added = state.pinURLs(urls, toHub: hubID)
        if !added.isEmpty {
            state.setStatus(
                String(
                    format: GotooL10n.text("hub.status.pinnedItemsFormat", defaultValue: "Pinned %lld item(s) to Project Hub"),
                    Int64(added.count)
                ),
                severity: .info
            )
        }
        syncWorkspace()
    }

    public func pasteClipboardToProjectHub(hubID: UUID) {
        let payload = state.clipboardService.readPayload()
        let plan = PasteRoutingService.plan(payload: payload, destination: .projectHub(hubID: hubID), mode: .copy)
        switch plan {
        case .blocked:
            state.setStatus(
                GotooL10n.text("hub.status.noPasteableLinks", defaultValue: "Copy a web link or file first to paste into this hub"),
                severity: .info
            )
        case .execute(let actions):
            guard let paneID = state.activePane?.id else { return }
            for action in actions {
                executePasteRouteAction(action, paneID: paneID, expectedCutPaths: [])
            }
        }
    }

    public func openProjectHubItem(_ item: ProjectHubItem, inPane paneID: UUID) {
        guard let targetURL = item.resolvedURL else { return }
        if item.kind == .webLink {
            NSWorkspace.shared.open(targetURL)
            return
        }
        if targetURL.isFileURL {
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir)
            if !exists {
                let availability = item.resolveAvailability()
                switch availability {
                case .driveDisconnected(let volumeName):
                    state.setStatus(
                        String(
                            format: GotooL10n.text("hub.badge.driveDisconnectedFormat", defaultValue: "%@ isn't connected"),
                            volumeName
                        ),
                        severity: .info
                    )
                case .missingMoved, .available:
                    state.setStatus(
                        GotooL10n.text("hub.status.itemOffline", defaultValue: "Item is currently offline or unavailable"),
                        severity: .info
                    )
                }
                return
            }
            if isDir.boolValue {
                navigatePane(paneID, to: targetURL)
            } else {
                NSWorkspace.shared.open(targetURL)
            }
            return
        }
        navigatePane(paneID, to: targetURL)
    }

    public func locateProjectHubItem(itemID: UUID, inHub hubID: UUID) {
        guard let hub = state.projectHub(id: hubID),
            let item = hub.items.first(where: { $0.id == itemID })
        else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = !item.isDirectory
        panel.canChooseDirectories = item.isDirectory
        panel.allowsMultipleSelection = false
        panel.prompt = GotooL10n.text("hub.action.locatePrompt", defaultValue: "Locate")
        panel.message = String(
            format: GotooL10n.text("hub.locate.messageFormat", defaultValue: "Locate “%@” on disk to update its project hub link."),
            item.displayTitle
        )
        if let parentURL = item.resolvedURL?.deletingLastPathComponent(),
            FileManager.default.fileExists(atPath: parentURL.path)
        {
            panel.directoryURL = parentURL
        }
        Task { @MainActor [weak self] in
            guard let self,
                let selectedURL = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: self.window)
            else { return }
            self.state.relinkItem(itemID: itemID, inHub: hubID, to: selectedURL)
            self.syncWorkspace()
        }
    }

    public func revealProjectHubActivityItem(_ item: ProjectHubActivityItem, inPane paneID: UUID) {
        navigatePane(paneID, to: item.parentFolderURL, selecting: [item.fileURL])
    }

    public func canOpenActiveHubPinnedSlot(_ slot: Int) -> Bool {
        guard let pane = state.activePane,
            let hubID = ProjectHubLocationURL.parse(pane.currentURL),
            let hub = state.projectHub(id: hubID)
        else {
            return false
        }
        return hub.pinnedItem(forSlot: slot) != nil
    }

    @discardableResult
    public func openActiveHubPinnedSlot(_ slot: Int) -> Bool {
        guard let pane = state.activePane,
            let hubID = ProjectHubLocationURL.parse(pane.currentURL),
            let hub = state.projectHub(id: hubID),
            let item = hub.pinnedItem(forSlot: slot)
        else {
            return false
        }
        openProjectHubItem(item, inPane: pane.id)
        return true
    }

    public func handleSelectProjectHubItem(_ item: ProjectHubItem?, inPane paneID: UUID) {
        guard let item, let targetURL = item.resolvedURL else {
            syncPreviewPanel(entries: [], suppressVisualPreviewForGallery: false)
            return
        }
        if item.kind == .webLink {
            let entry = FileEntry(
                url: targetURL,
                name: item.displayTitle,
                isDirectory: false,
                fileSize: nil,
                modificationDate: item.addedAt,
                creationDate: item.addedAt,
                localizedKind: GotooL10n.text("preview.webLink.kind", defaultValue: "Web Link"),
                isRemote: false
            )
            syncPreviewPanel(entries: [entry], suppressVisualPreviewForGallery: false)
            return
        }
        if targetURL.isFileURL, FileManager.default.fileExists(atPath: targetURL.path) {
            let entry = FileService.makeEntry(for: targetURL)
            syncPreviewPanel(entries: [entry], suppressVisualPreviewForGallery: false)
            return
        }
        syncPreviewPanel(entries: [], suppressVisualPreviewForGallery: false)
    }

    internal func appendProjectHubAndBookmarkSearchMatches(to entries: [FileEntry], query: String) -> [FileEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return entries }

        var seen = Set(entries.map(\.url.absoluteString))
        var result = entries

        for hub in state.settings.projectHubs {
            if hub.name.lowercased().contains(needle), !seen.contains(hub.hubURL.absoluteString) {
                seen.insert(hub.hubURL.absoluteString)
                result.append(
                    FileEntry(
                        url: hub.hubURL,
                        name: hub.name,
                        isDirectory: true,
                        fileSize: nil,
                        modificationDate: hub.updatedAt,
                        creationDate: hub.createdAt,
                        localizedKind: GotooL10n.text("hub.kind.label", defaultValue: "Project Hub"),
                        isRemote: false
                    )
                )
            }
            for item in hub.items {
                let haystack = [
                    item.displayTitle,
                    item.displaySubtitle,
                    item.target,
                    item.tags.joined(separator: " "),
                ].joined(separator: " ").lowercased()
                guard haystack.contains(needle), let url = item.resolvedURL else { continue }
                guard !seen.contains(url.absoluteString) else { continue }
                seen.insert(url.absoluteString)
                if url.isFileURL, FileManager.default.fileExists(atPath: url.path) {
                    result.append(FileService.makeEntry(for: url))
                } else {
                    result.append(
                        FileEntry(
                            url: url,
                            name: item.displayTitle,
                            isDirectory: item.kind == .folder,
                            fileSize: nil,
                            modificationDate: item.addedAt,
                            creationDate: item.addedAt,
                            localizedKind: item.kind == .webLink
                                ? GotooL10n.text("preview.webLink.kind", defaultValue: "Web Link")
                                : hub.name,
                            isRemote: false
                        )
                    )
                }
            }
        }

        for bm in state.settings.bookmarks where bm.isWebLink {
            guard let url = bm.resolvedWebURL else { continue }
            let haystack = [
                bm.displayTitle,
                bm.displaySubtitle ?? "",
                bm.webURL ?? "",
                bm.tags.joined(separator: " "),
            ].joined(separator: " ").lowercased()
            guard haystack.contains(needle), !seen.contains(url.absoluteString) else { continue }
            seen.insert(url.absoluteString)
            result.append(
                FileEntry(
                    url: url,
                    name: bm.displayTitle,
                    isDirectory: false,
                    fileSize: nil,
                    modificationDate: bm.linkMetadata?.fetchedAt,
                    creationDate: bm.linkMetadata?.fetchedAt,
                    localizedKind: GotooL10n.text("preview.webLink.kind", defaultValue: "Web Link"),
                    isRemote: false
                )
            )
        }

        return result
    }
}

@MainActor
private final class RightColumnContainerView: NSView {
    var onDidLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onDidLayout?()
    }
}

@MainActor
private final class GotooMainWindow: NSWindow {
    var onMouseButtonNavigation: ((Int) -> Bool)?
    var onSwipeNavigation: ((CGFloat) -> Bool)?
    var onInterceptKeyDown: ((NSEvent) -> Bool)?
    var onDidChangeFirstResponder: ((NSResponder?) -> Void)?
    private var firstResponderTransitionDepth = 0

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        firstResponderTransitionDepth += 1
        let accepted = super.makeFirstResponder(responder)
        firstResponderTransitionDepth -= 1
        if accepted && firstResponderTransitionDepth == 0 {
            onDidChangeFirstResponder?(firstResponder)
        }
        return accepted
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onInterceptKeyDown?(event) == true {
            return
        }
        super.sendEvent(event)
    }

    override func otherMouseDown(with event: NSEvent) {
        if onMouseButtonNavigation?(event.buttonNumber) == true {
            return
        }
        super.otherMouseDown(with: event)
    }

    override func swipe(with event: NSEvent) {
        if abs(event.deltaX) > abs(event.deltaY), onSwipeNavigation?(event.deltaX) == true {
            return
        }
        super.swipe(with: event)
    }
}

internal struct RemoteDirectoryLoadDescriptor: Equatable, Sendable {
    let source: PaneLoadSource
    let protocolDisplayName: String
    let loadingOverlayMessage: String
    let loadingStatusMessage: String
    let failureOverlayTitle: String
    let failureNotificationTitle: String
    let setsRemoteSearchScope: Bool
    let checksCurrentURLForFolderChange: Bool
    let propagatesSyncBeforeFetch: Bool

    static func make(for config: ServerConnectionConfig, requestedPath: String) -> RemoteDirectoryLoadDescriptor? {
        switch config.kind {
        case .ftp:
            return RemoteDirectoryLoadDescriptor(
                source: .ftp(serverID: config.id, path: requestedPath),
                protocolDisplayName: "FTP",
                loadingOverlayMessage: "正在读取 FTP 目录：\(config.name)…",
                loadingStatusMessage: "正在读取 FTP 目录…",
                failureOverlayTitle: "FTP 读取失败",
                failureNotificationTitle: "FTP 连接失败",
                setsRemoteSearchScope: false,
                checksCurrentURLForFolderChange: true,
                propagatesSyncBeforeFetch: true
            )

        case .webdav:
            let loadingMessage = "正在连接 WebDAV：\(config.name)…"
            let failureTitle = "WebDAV 连接失败"
            return RemoteDirectoryLoadDescriptor(
                source: .webdav(serverID: config.id, path: requestedPath),
                protocolDisplayName: "WebDAV",
                loadingOverlayMessage: loadingMessage,
                loadingStatusMessage: loadingMessage,
                failureOverlayTitle: failureTitle,
                failureNotificationTitle: failureTitle,
                setsRemoteSearchScope: true,
                checksCurrentURLForFolderChange: true,
                propagatesSyncBeforeFetch: true
            )

        case .sftp:
            return RemoteDirectoryLoadDescriptor(
                source: .sftp(serverID: config.id, path: requestedPath),
                protocolDisplayName: "SFTP",
                loadingOverlayMessage: "正在读取 SFTP 目录：\(config.name)…",
                loadingStatusMessage: "正在读取 SFTP 目录…",
                failureOverlayTitle: "SFTP 读取失败",
                failureNotificationTitle: "SFTP 连接失败",
                setsRemoteSearchScope: true,
                checksCurrentURLForFolderChange: false,
                propagatesSyncBeforeFetch: false
            )

        case .ssh, .smb:
            return nil
        }
    }
}

extension MainWindowController: @preconcurrency NSServicesMenuRequestor {
    @objc public func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let localURLs = QuickActionsService.localMaterializedURLs(from: activeSelection)
        guard !localURLs.isEmpty else { return false }

        let wantsFileURL = types.contains(.fileURL)
        let wantsString = types.contains(.string)
        guard wantsFileURL || wantsString else { return false }

        pboard.clearContents()
        var wroteAny = false
        if wantsFileURL {
            wroteAny = pboard.writeObjects(localURLs as [NSURL])
        }
        if wantsString {
            let joinedPaths = localURLs.map(\.path).joined(separator: "\n")
            if !wantsFileURL {
                pboard.declareTypes([.string], owner: nil)
                wroteAny = pboard.setString(joinedPaths, forType: .string)
            } else if pboard.string(forType: .string) == nil {
                pboard.addTypes([.string], owner: nil)
                _ = pboard.setString(joinedPaths, forType: .string)
            }
        }
        return wroteAny
    }
}
