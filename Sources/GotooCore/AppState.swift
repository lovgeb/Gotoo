import AppKit
import Foundation

public enum StatusSeverity: Sendable {
    case info
    case success
    case error
}

/// 状态栏内联快捷动作（如废纸篓撤销按钮），会在触发或下一条状态消息到达时自动清除。
@MainActor
public struct StatusAction {
    public let title: String
    public let handler: @MainActor () -> Void

    public init(title: String, handler: @escaping @MainActor () -> Void) {
        self.title = title
        self.handler = handler
    }
}

public enum StashOrigin: String, Codable, Sendable {
    case manual
    case autoDetected
}

/// 侧栏支持显隐切换的分组标识。
public enum SidebarToggleableSection: String, CaseIterable, Sendable {
    case cloud
    case volumes
    case remoteServers
    case tailscale

    public var sectionID: String {
        switch self {
        case .cloud: return "sec-cloud"
        case .volumes: return "sec-vol"
        case .remoteServers: return "sec-srv"
        case .tailscale: return "sec-tailscale"
        }
    }

    public var displayTitle: String {
        switch self {
        case .cloud: return "云端存储"
        case .volumes: return "磁盘卷"
        case .remoteServers: return "远程服务器"
        case .tailscale: return "Tailscale"
        }
    }

    public init?(sectionID: String) {
        switch sectionID {
        case "sec-cloud": self = .cloud
        case "sec-vol": self = .volumes
        case "sec-srv", "sec-loc": self = .remoteServers
        case "sec-tailscale": self = .tailscale
        default: return nil
        }
    }
}

/// 侧栏底部快捷添加菜单支持的按需激活集成项。
public enum SidebarIntegrationKind: String, CaseIterable, Sendable {
    case workspace
    case cloudDrive
    case remoteServer
    case tailscale
}

public struct StashItem: Identifiable, Equatable, Sendable {
    public var id: String { entry.id }
    public let entry: FileEntry
    public let addedAt: Date
    public var lastInteractedAt: Date
    public let origin: StashOrigin

    public init(
        entry: FileEntry,
        addedAt: Date = Date(),
        lastInteractedAt: Date = Date(),
        origin: StashOrigin = .manual
    ) {
        self.entry = entry
        self.addedAt = addedAt
        self.lastInteractedAt = lastInteractedAt
        self.origin = origin
    }
}

/// 全局应用状态（@MainActor 单一事实来源）。
/// 负责主题解析、标签页/多窗格状态、收藏/工作区/标签页组持久化、暂存架、撤销与剪贴板协调。
@MainActor
public final class AppState {

    internal static let isRunningUnitTests: Bool = SettingsStore.isRunningUnitTests

    public static let shared: AppState = {
        if isRunningUnitTests {
            let testDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("gotoo-xctest-appstate-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            var testDefaults = UserSettings()
            testDefaults.themePreset = .classic
            testDefaults.appearanceMode = .light
            return AppState(
                settingsURL: testDir.appendingPathComponent("settings.json"),
                initialSettings: testDefaults
            )
        }
        return AppState()
    }()

    public static weak var focusedWindowState: AppState?
    public static var activeWindowState: AppState { focusedWindowState ?? shared }
    public static let projectHubAvailabilityDidChangeNotification = Notification.Name("GotooProjectHubAvailabilityDidChange")

    public struct SyncletProgressUpdate: Equatable, Sendable {
        public let presetID: UUID
        public let text: String?

        public init(presetID: UUID, text: String?) {
            self.presetID = presetID
            self.text = text
        }
    }

    public enum ChangeTopic: Hashable {
        case theme
        case sidebar
        case syncletProgress
        case tabs
        case activeTab
        case status
        case stash
        case layout
        case workspace
        case shortcuts
        case aiSettings
        case terminalSettings
        case automationSettings
        case interactionSettings
        case tailscale
        case pluginSettings
        case menuBarSettings
        case spotlightSettings
        case profileSync
    }

    public private(set) var settings: UserSettings
    public private(set) var resolvedTheme: ResolvedTheme

    public private(set) var sidebarNodes: [SidebarNode] = []
    public private(set) var latestSyncletProgressUpdate: SyncletProgressUpdate?
    public var syncPresetFileURL: URL {
        didSet {
            reloadSyncPresets()
        }
    }
    public private(set) var syncPresets: [SyncPreset] = []
    private var syncPresetLoadGeneration: UInt64 = 0
    private var syncPresetLoadTask: Task<Void, Never>?
    private var isApplyingProfileSyncMerge = false
    public var sidebarFilter: String = "" {
        didSet { rebuildSidebarNodes() }
    }

    public struct ClosedPaneTabSnapshot: Sendable {
        public let windowTabID: UUID
        public let paneID: UUID
        public let item: PaneTabItem
        public let originalIndex: Int
    }

    public enum ClosedTabEntry: Sendable {
        case windowTab(WindowTab)
        case paneTab(ClosedPaneTabSnapshot)
    }

    public struct DeletedWorkspaceUndoRecord: Sendable {
        public let workspace: SavedWorkspace
        public let originalIndex: Int
        public let wasActive: Bool

        public init(workspace: SavedWorkspace, originalIndex: Int, wasActive: Bool) {
            self.workspace = workspace
            self.originalIndex = originalIndex
            self.wasActive = wasActive
        }
    }

    public struct WorkspaceLiveSnapshot: Sendable {
        public let workspaceID: UUID?
        public let tabs: [WindowTab]
        public let activeTabID: UUID?
        public let activeTabIndex: Int
        public let windowLayout: WorkspaceWindowLayout?
        public let capturedAt: Date

        public init(
            workspaceID: UUID?,
            tabs: [WindowTab],
            activeTabID: UUID?,
            activeTabIndex: Int,
            windowLayout: WorkspaceWindowLayout? = nil,
            capturedAt: Date = Date()
        ) {
            self.workspaceID = workspaceID
            self.tabs = tabs
            self.activeTabID = activeTabID
            self.activeTabIndex = activeTabIndex
            self.windowLayout = windowLayout
            self.capturedAt = capturedAt
        }
    }

    public enum WorkspaceTransitionKind: Sendable {
        case switchWorkspace
        case restoreWorkspace
    }

    public struct WorkspaceTransitionUndoRecord: Sendable {
        public let kind: WorkspaceTransitionKind
        public let previousSnapshot: WorkspaceLiveSnapshot
        public let targetWorkspaceID: UUID?

        public init(
            kind: WorkspaceTransitionKind,
            previousSnapshot: WorkspaceLiveSnapshot,
            targetWorkspaceID: UUID?
        ) {
            self.kind = kind
            self.previousSnapshot = previousSnapshot
            self.targetWorkspaceID = targetWorkspaceID
        }
    }

    public struct WorkspaceActivationResult: Sendable {
        public let workspace: SavedWorkspace
        public let restoredFromStash: Bool
        public let restoredWindowLayout: WorkspaceWindowLayout?
        public let didCaptureUndo: Bool

        public init(
            workspace: SavedWorkspace,
            restoredFromStash: Bool,
            restoredWindowLayout: WorkspaceWindowLayout?,
            didCaptureUndo: Bool
        ) {
            self.workspace = workspace
            self.restoredFromStash = restoredFromStash
            self.restoredWindowLayout = restoredWindowLayout
            self.didCaptureUndo = didCaptureUndo
        }
    }

    public static let maxStashedWorkspacesCount = 12

    private var _lastDeletedWorkspaceUndo: DeletedWorkspaceUndoRecord?
    public var lastDeletedWorkspaceUndo: DeletedWorkspaceUndoRecord? {
        sharedParent?.lastDeletedWorkspaceUndo ?? _lastDeletedWorkspaceUndo
    }
    public private(set) var lastWorkspaceTransitionUndo: WorkspaceTransitionUndoRecord?
    public private(set) var stashedWorkspaceStates: [UUID: WorkspaceLiveSnapshot] = [:]
    private var stashedWorkspaceOrder: [UUID] = []

    public private(set) var tabs: [WindowTab] = []
    public private(set) var closedTabHistory: [ClosedTabEntry] = []
    public var closedTabs: [WindowTab] {
        closedTabHistory.compactMap { entry in
            if case .windowTab(let tab) = entry { return tab }
            return nil
        }
    }
    public var hasClosedTabsToReopen: Bool {
        !closedTabHistory.isEmpty
    }
    public var activeTabID: UUID? {
        didSet { if activeTabID != oldValue { emit(.activeTab) } }
    }

    public private(set) var stashItems: [StashItem] = []
    public var stashEntries: [FileEntry] { stashItems.map(\.entry) }
    public private(set) var statusMessage: String = ""
    public private(set) var statusSeverity: StatusSeverity = .info
    public private(set) var statusCategory: StatusCategory = .general
    public private(set) var statusAction: StatusAction? = nil

    public private(set) var clipboardService = ClipboardService()
    public var announcementService: AccessibilityAnnouncementService = .shared
    public private(set) var undoService = UndoService()
    private var _aiCoordinator: AIWorkspaceCoordinator?
    public var aiCoordinator: AIWorkspaceCoordinator {
        if let sharedParent {
            return sharedParent.aiCoordinator
        }
        if let _aiCoordinator {
            return _aiCoordinator
        }
        let coordinator = AIWorkspaceCoordinator()
        _aiCoordinator = coordinator
        return coordinator
    }
    public var cachedPendingInboxCount: Int = 0 {
        didSet {
            if cachedPendingInboxCount != oldValue { emit(.status) }
        }
    }
    public var unreadAIAutoActionCount: Int = 0 {
        didSet {
            if unreadAIAutoActionCount != oldValue { emit(.status) }
        }
    }
    public var unreadAIInboxErrorCount: Int = 0 {
        didSet {
            if unreadAIInboxErrorCount != oldValue { emit(.status) }
        }
    }
    public var unreadRemoteTransferCompletedCount: Int = 0 {
        didSet {
            if unreadRemoteTransferCompletedCount != oldValue { emit(.status) }
        }
    }
    public var unreadPluginReminderCount: Int = 0 {
        didSet {
            if unreadPluginReminderCount != oldValue { emit(.status) }
        }
    }
    public var latestPluginReminderSummary: String? = nil
    public var activeSSHSessionCount: Int = 0 {
        didSet {
            if activeSSHSessionCount != oldValue { emit(.status) }
        }
    }
    public var unreadSSHAlertCount: Int = 0 {
        didSet {
            if unreadSSHAlertCount != oldValue { emit(.status) }
        }
    }
    public var latestSSHAlertSummary: String? = nil
    public var activeSSHServerIDs: Set<UUID> = []
    public var remoteServerHealth: [UUID: RemoteConnectionHealth] = [:]
    public var cloudAccountHealth: [UUID: RemoteConnectionHealth] = [:]
    internal var notificationServiceForTesting: NotificationService?
    internal var spotlightCoordinatorForTesting: SpotlightIndexCoordinator?
    private var hasObservedInitialTailscaleSnapshot = false
    private var lastNotifiedTailscaleStateKey: String?

    public private(set) var cloudDriveService: CloudDriveService
    public var cachedVolumeInfos: [VolumeInfo] = []
    public var cloudQuotas: [UUID: CloudQuotaInfo] = [:]
    public var sessionLocationColors: [String: String] = [:]
    public private(set) var tailscaleStatus: TailscaleStatusSnapshot = .empty
    public private(set) var isRefreshingTailscale = false
    public private(set) var sshConfigHosts: [SSHConfigHostEntry] = []
    public private(set) var cachedFinderFavorites: [FinderFavoriteEntry] = []
    public private(set) var settingsLoadFailure: SettingsLoadResult?
    public private(set) var discoveredCustomTags: [String] = []
    public private(set) var recentCustomTags: [String] = []
    private let tagCatalogDiscovery = FinderTagCatalogDiscovery()
    private var lastTagCatalogRefresh: Date?
    public private(set) var cachedFinderSmartFolders: [FinderSmartFolderEntry] = []
    private var lastTailscaleRefresh: Date?
    private var tailscalePollTask: Task<Void, Never>?
    internal var tailscaleStatusFetcherForTesting: (@Sendable () async -> TailscaleStatusSnapshot)?
    internal var sshConfigLoaderForTesting: (@Sendable () -> [SSHConfigHostEntry])?

    public func consumeSettingsLoadFailure() -> SettingsLoadResult? {
        let failure = settingsLoadFailure
        settingsLoadFailure = nil
        return failure
    }

    public var tagCatalog: [FileService.FinderTagCatalogEntry] {
        FileService.mergedTagCatalog(
            standardPalette: FileService.standardTagPalette,
            discoveredTags: discoveredCustomTags,
            recentTags: recentCustomTags
        )
    }

    private enum ObserverEntry {
        case single(id: UUID, topic: ChangeTopic, callback: () -> Void)
        case batch(id: UUID, topics: Set<ChangeTopic>, callback: (Set<ChangeTopic>) -> Void)

        var id: UUID {
            switch self {
            case .single(let id, _, _), .batch(let id, _, _):
                return id
            }
        }
    }

    private let settingsURL: URL
    private let monitorVolumes: Bool
    private var observers: [ObserverEntry] = []
    private var batchDepth: Int = 0
    private var pendingBatchTopicSet: Set<ChangeTopic> = []
    private var cachedCloudProviderRoots: [(name: String, url: URL, isICloud: Bool)] = []
    private var lastVolumesRefresh: Date?
    private var cachedPathExists: [String: Bool] = [:]
    private var isProbingPathAvailability = false
    private var pendingPathAvailabilityProbe = false
    private var pendingForcePathAvailabilityProbe = false
    internal var pathExistsProbeForTesting: (@Sendable (String) -> Bool)?
    internal var cachedPathExistsForTesting: [String: Bool] { cachedPathExists }
    private var isRefreshingVolumes = false
    private var isRefreshingFinderFavorites = false
    private var lastFinderFavoritesModDate: Date?
    private var lastFinderFavoritesRefresh: Date?
    private var recentSidebarRebuildScheduled = false
    private static let settingsSaveDebounceInterval: TimeInterval = 0.25
    private var deferredSettingsSaveWork: DispatchWorkItem?
    private var hasDirtySettingsSave = false
    nonisolated(unsafe) public private(set) weak var sharedParent: AppState?
    nonisolated(unsafe) private var parentObserverID: UUID?
    nonisolated(unsafe) private var workspaceObservers: [any NSObjectProtocol] = []
    nonisolated(unsafe) private var appActiveObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var localHostIdentityObserver: (any NSObjectProtocol)?

    public init(
        settingsURL: URL = SettingsStore.defaultFileURL,
        initialSettings: UserSettings? = nil,
        secretStore: any CloudSecretStore = KeychainCloudSecretStore(),
        transport: any CloudHTTPTransport = URLSessionCloudTransport(),
        cacheManager: CloudCacheManager = CloudCacheManager(),
        monitorVolumes: Bool = true
    ) {
        self.settingsURL = settingsURL
        self.syncPresetFileURL = settingsURL.deletingLastPathComponent().appendingPathComponent("sync-presets.json")
        self.monitorVolumes = monitorVolumes
        let loaded: UserSettings
        if let initialSettings {
            loaded = initialSettings
            self.settingsLoadFailure = nil
        } else {
            let loadResult = SettingsStore.loadWithStatus(from: settingsURL)
            loaded = loadResult.settings
            self.settingsLoadFailure = loadResult.didFailDecode ? loadResult : nil
        }
        self.settings = loaded
        DesignTokens.configureFonts(
            uiFontFamily: loaded.uiFontFamily,
            terminalFontFamily: loaded.terminalFontFamily
        )
        DesignTokens.configureTextScale(CGFloat(loaded.textScale))
        self.resolvedTheme = ResolvedTheme.resolve(preset: loaded.themePreset, appearanceMode: loaded.appearanceMode)
        self.cloudDriveService = CloudDriveService(
            transport: transport,
            secretStore: secretStore,
            cacheManager: cacheManager
        )
        for account in loaded.cloudAccounts {
            if let lastQuota = account.lastQuota {
                self.cloudQuotas[account.id] = lastQuota
            }
        }
        TaskQueue.shared.maxConcurrent = max(1, min(6, loaded.maxConcurrentTasks))
        TaskQueue.shared.uploadBandwidthLimitKBps = max(0, loaded.uploadBandwidthLimitKBps)
        TaskQueue.shared.downloadBandwidthLimitKBps = max(0, loaded.downloadBandwidthLimitKBps)
        TransferSkipRuleEngine.configureGlobal(enabled: loaded.transferSkipRulesEnabled, rules: loaded.transferSkipRules)
        TransferMetadataPolicy.configureGlobal(loaded.transferMetadataPolicy)
        TaskQueue.shared.autoRetryMaxAttempts = max(0, min(10, loaded.autoRetryMaxAttempts))
        TaskQueue.shared.autoRetryBaseDelaySeconds = min(60.0, max(0.5, loaded.autoRetryBaseDelaySeconds))
        TransferChecksumVerifier.isGlobalVerificationEnabled = loaded.verifyTransferChecksums
        SSHHostKeyService.isPromptOnUnknownHostKeyEnabled = loaded.sshPromptOnUnknownHostKey
        // 同步填充轻量默认根目录，并异步刷新挂载卷与云盘容量避免主线程阻塞
        let startupURL = URL(fileURLWithPath: "/")
        self.cachedPathExists[startupURL.path] = true
        self.cachedVolumeInfos = [
            VolumeInfo(
                id: "volume-session:/",
                name: "Macintosh HD",
                url: startupURL,
                volumeUUID: nil,
                isStartupDisk: true,
                isInternal: true,
                isEjectable: false,
                isRemovable: false,
                isReadOnly: false,
                fileSystem: nil,
                totalBytes: nil,
                availableBytes: nil
            )
        ]
        syncThemeAndAppAppearance()
        let icloud = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if FileManager.default.fileExists(atPath: icloud.path) {
            self.cachedCloudProviderRoots = [("iCloud Drive", icloud, true)]
            self.cachedPathExists[icloud.path] = true
        }
        localHostIdentityObserver = NotificationCenter.default.addObserver(
            forName: LocalHostIdentity.didUpdateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.rebuildSidebarNodes() }
        }
        self.syncPresets = SyncPresetStore.cachedPresets(for: self.syncPresetFileURL) ?? []
        rebuildSidebarNodes()
        if SyncPresetStore.cachedPresets(for: self.syncPresetFileURL) == nil {
            refreshSyncPresetsFromDiskAsync(rebuildSidebar: true)
        }
        let a11yToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshAccessibilityAppearanceIfNeeded() }
        }
        workspaceObservers.append(a11yToken)
        if monitorVolumes {
            refreshVolumesAndCloudsAsync(force: true)
            if !Self.isRunningUnitTests {
                refreshFinderFavoritesAsync(force: true)
                refreshTagCatalogAsync(force: true)
                appActiveObserver = NotificationCenter.default.addObserver(
                    forName: NSApplication.didBecomeActiveNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.refreshFinderFavoritesAsync(force: false)
                        self?.refreshTagCatalogAsync(force: false)
                        self?.refreshPathAvailabilityAsync(force: true)
                    }
                }
            }
            let isTestEnv =
                ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
                || ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] != nil
            if !isTestEnv && loaded.tailscaleEmbeddedEnabled && loaded.tailscaleConnectionMode != .systemApp {
                enableEmbeddedTailscale(authKey: nil)
            } else if loaded.showTailscaleInSidebar || loaded.showSSHConfigHosts {
                refreshTailscaleAndSSHAsync(force: true)
            }
            let center = NSWorkspace.shared.notificationCenter
            let names: [NSNotification.Name] = [
                NSWorkspace.didMountNotification,
                NSWorkspace.didUnmountNotification,
                NSWorkspace.didRenameVolumeNotification,
            ]
            for name in names {
                let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        self?.refreshVolumesAndCloudsAsync(force: true)
                        self?.refreshPathAvailabilityAsync(force: true)
                    }
                }
                workspaceObservers.append(token)
            }
        }
    }

    public convenience init(
        settingsStore: URL,
        secretStore: any CloudSecretStore = KeychainCloudSecretStore(),
        transport: any CloudHTTPTransport = URLSessionCloudTransport(),
        cacheManager: CloudCacheManager = CloudCacheManager(),
        monitorVolumes: Bool = true
    ) {
        self.init(
            settingsURL: settingsStore,
            initialSettings: nil,
            secretStore: secretStore,
            transport: transport,
            cacheManager: cacheManager,
            monitorVolumes: monitorVolumes
        )
    }

    deinit {
        if let parentObserverID, let sharedParent {
            Task { @MainActor [weak sharedParent] in
                sharedParent?.removeObserver(parentObserverID)
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            center.removeObserver(token)
        }
        if let appActiveObserver {
            NotificationCenter.default.removeObserver(appActiveObserver)
        }
        if let localHostIdentityObserver {
            NotificationCenter.default.removeObserver(localHostIdentityObserver)
        }
    }

    public static func makeWindowScoped(
        parent: AppState = .shared,
        initialTabs: [WindowTab],
        activeTabID: UUID? = nil
    ) -> AppState {
        let scoped = AppState(
            settingsURL: parent.settingsURL,
            initialSettings: parent.settings,
            secretStore: KeychainCloudSecretStore(),
            monitorVolumes: false
        )
        scoped.bindToSharedParent(parent)
        scoped.tabs = initialTabs
        if let activeTabID, initialTabs.contains(where: { $0.id == activeTabID }) {
            scoped.activeTabID = activeTabID
        } else {
            scoped.activeTabID = initialTabs.first?.id
        }
        return scoped
    }

    public func detachFromSharedParent() {
        if let parentObserverID, let sharedParent {
            sharedParent.removeObserver(parentObserverID)
        }
        parentObserverID = nil
        sharedParent = nil
    }

    private func bindToSharedParent(_ parent: AppState) {
        detachFromSharedParent()
        sharedParent = parent
        cloudDriveService = parent.cloudDriveService
        clipboardService = parent.clipboardService
        undoService = parent.undoService
        syncSharedState(from: parent)
        sidebarNodes = parent.sidebarNodes

        parentObserverID = parent.observe([
            .theme,
            .sidebar,
            .syncletProgress,
            .stash,
            .layout,
            .workspace,
            .shortcuts,
            .terminalSettings,
            .automationSettings,
            .interactionSettings,
            .tailscale,
            .pluginSettings,
            .status,
        ]) { [weak self, weak parent] topics in
            guard let self, let parent else { return }
            let previousSettings = self.settings
            self.syncSharedState(from: parent)
            if topics.contains(.sidebar) {
                if self.sidebarFilter.isEmpty {
                    self.sidebarNodes = parent.sidebarNodes
                    self.emit(.sidebar)
                } else {
                    self.rebuildSidebarNodes()
                }
            }
            if topics.contains(.syncletProgress), let update = parent.latestSyncletProgressUpdate {
                self.latestSyncletProgressUpdate = update
                self.applySyncletProgressToSidebarNodes(presetID: update.presetID, text: update.text)
                self.emit(.syncletProgress)
            }
            if topics.contains(.status), Self.activeWindowState === self {
                self.statusMessage = parent.statusMessage
                self.statusSeverity = parent.statusSeverity
                self.statusCategory = parent.statusCategory
                self.statusAction = parent.statusAction
                self.emit(.status)
            }
            let globalLayoutChanged =
                previousSettings.showHiddenFiles != parent.settings.showHiddenFiles
                || previousSettings.defaultSortPreference != parent.settings.defaultSortPreference
                || previousSettings.defaultViewMode != parent.settings.defaultViewMode
                || previousSettings.defaultIconScaleLevel != parent.settings.defaultIconScaleLevel
                || previousSettings.visibleListColumns != parent.settings.visibleListColumns
                || previousSettings.listColumnOrder != parent.settings.listColumnOrder
                || previousSettings.autoFitNameColumnOnOpen != parent.settings.autoFitNameColumnOnOpen
                || previousSettings.calculateAllFolderSizes != parent.settings.calculateAllFolderSizes
                || previousSettings.folderSortPreferences != parent.settings.folderSortPreferences
            let forwardedTopics: [ChangeTopic] = [
                .theme,
                .stash,
                .workspace,
                .shortcuts,
                .aiSettings,
                .terminalSettings,
                .automationSettings,
                .interactionSettings,
                .tailscale,
                .pluginSettings,
            ]
            for topic in forwardedTopics where topics.contains(topic) {
                self.emit(topic)
            }
            if topics.contains(.layout), globalLayoutChanged {
                self.emit(.layout)
            }
        }
    }

    private func syncSharedState(from parent: AppState) {
        settings = parent.settings
        resolvedTheme = parent.resolvedTheme
        stashItems = parent.stashItems
        cachedVolumeInfos = parent.cachedVolumeInfos
        cachedCloudProviderRoots = parent.cachedCloudProviderRoots
        cloudQuotas = parent.cloudQuotas
        sessionLocationColors = parent.sessionLocationColors
        tailscaleStatus = parent.tailscaleStatus
        isRefreshingTailscale = parent.isRefreshingTailscale
        sshConfigHosts = parent.sshConfigHosts
        cachedFinderFavorites = parent.cachedFinderFavorites
        discoveredCustomTags = parent.discoveredCustomTags
        recentCustomTags = parent.recentCustomTags
        cachedFinderSmartFolders = parent.cachedFinderSmartFolders
        cachedPendingInboxCount = parent.cachedPendingInboxCount
        unreadAIAutoActionCount = parent.unreadAIAutoActionCount
        unreadAIInboxErrorCount = parent.unreadAIInboxErrorCount
        unreadRemoteTransferCompletedCount = parent.unreadRemoteTransferCompletedCount
        unreadPluginReminderCount = parent.unreadPluginReminderCount
        latestPluginReminderSummary = parent.latestPluginReminderSummary
        remoteServerHealth = parent.remoteServerHealth
        cloudAccountHealth = parent.cloudAccountHealth
    }

    public func recordAIAutoExecution(succeededCount: Int) {
        guard succeededCount > 0 else { return }
        if let sharedParent {
            sharedParent.recordAIAutoExecution(succeededCount: succeededCount)
            return
        }
        unreadAIAutoActionCount += succeededCount
    }

    public func markAIAutoActionsSeen() {
        if let sharedParent {
            sharedParent.markAIAutoActionsSeen()
            return
        }
        if unreadAIAutoActionCount != 0 {
            unreadAIAutoActionCount = 0
        }
    }

    public func recordAIInboxFailure(count: Int) {
        guard count > 0 else { return }
        if let sharedParent {
            sharedParent.recordAIInboxFailure(count: count)
            return
        }
        unreadAIInboxErrorCount += count
    }

    public func markAIInboxErrorsSeen() {
        if let sharedParent {
            sharedParent.markAIInboxErrorsSeen()
            return
        }
        if unreadAIInboxErrorCount != 0 {
            unreadAIInboxErrorCount = 0
        }
    }

    public func recordRemoteTransferCompleted() {
        if let sharedParent {
            sharedParent.recordRemoteTransferCompleted()
            return
        }
        unreadRemoteTransferCompletedCount += 1
    }

    public func markRemoteTransfersSeen() {
        if let sharedParent {
            sharedParent.markRemoteTransfersSeen()
            return
        }
        if unreadRemoteTransferCompletedCount != 0 {
            unreadRemoteTransferCompletedCount = 0
        }
    }

    public func recordPluginReminder(summary: String) {
        if let sharedParent {
            sharedParent.recordPluginReminder(summary: summary)
            return
        }
        latestPluginReminderSummary = summary
        unreadPluginReminderCount += 1
    }

    public func markPluginRemindersSeen() {
        if let sharedParent {
            sharedParent.markPluginRemindersSeen()
            return
        }
        latestPluginReminderSummary = nil
        if unreadPluginReminderCount != 0 {
            unreadPluginReminderCount = 0
        }
    }

    public func recordSSHAlert(summary: String) {
        latestSSHAlertSummary = summary
        unreadSSHAlertCount += 1
    }

    public func markSSHAlertsSeen() {
        latestSSHAlertSummary = nil
        if unreadSSHAlertCount != 0 {
            unreadSSHAlertCount = 0
        }
    }

    public func setRemoteServerHealth(_ health: RemoteConnectionHealth, for serverID: UUID) {
        if let sharedParent {
            sharedParent.setRemoteServerHealth(health, for: serverID)
            return
        }
        if remoteServerHealth[serverID] != health {
            remoteServerHealth[serverID] = health
            rebuildSidebarNodes()
        }
    }

    public func setCloudAccountHealth(_ health: RemoteConnectionHealth, for accountID: UUID) {
        if let sharedParent {
            sharedParent.setCloudAccountHealth(health, for: accountID)
            return
        }
        if cloudAccountHealth[accountID] != health {
            cloudAccountHealth[accountID] = health
            rebuildSidebarNodes()
        }
    }

    public func recordUsedTags(_ tags: [String]) {
        if let sharedParent {
            sharedParent.recordUsedTags(tags)
            return
        }
        var changed = false
        for raw in tags {
            guard let normalized = FileService.normalizedTagName(raw) else { continue }
            guard !FileService.isStandardColorOnlyTag(normalized) else { continue }
            if !recentCustomTags.contains(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) {
                recentCustomTags.append(normalized)
                changed = true
            }
        }
        if changed {
            rebuildSidebarNodes()
        }
    }

    public func refreshTagCatalogAsync(force: Bool = false) {
        if let sharedParent {
            sharedParent.refreshTagCatalogAsync(force: force)
            return
        }
        if !force, let last = lastTagCatalogRefresh, Date().timeIntervalSince(last) < 10.0 {
            return
        }
        lastTagCatalogRefresh = Date()
        let debounce: TimeInterval = force ? 0.35 : 1.5
        tagCatalogDiscovery.scheduleDiscovery(debounceInterval: debounce) { [weak self] tags in
            guard let self else { return }
            let filtered = tags.filter { !FileService.isStandardColorOnlyTag($0) }
            if filtered != self.discoveredCustomTags {
                self.discoveredCustomTags = filtered
                self.rebuildSidebarNodes()
            }
        }
    }

    public func setDiscoveredCustomTagsForTesting(_ tags: [String], recent: [String] = []) {
        discoveredCustomTags = tags
        recentCustomTags = recent
        rebuildSidebarNodes()
    }

    internal func setRemoteDiscoveryForTesting(
        tailscale: TailscaleStatusSnapshot,
        sshConfigHosts: [SSHConfigHostEntry]
    ) {
        self.tailscaleStatus = tailscale
        self.sshConfigHosts = sshConfigHosts
        rebuildSidebarNodes()
        emit(.tailscale)
    }

    public func setFinderFavoritesForTesting(_ items: [FinderFavoriteEntry]) {
        self.cachedFinderFavorites = items
        rebuildSidebarNodes()
    }

    public func setCachedFinderSmartFoldersForTesting(_ items: [FinderSmartFolderEntry]) {
        self.cachedFinderSmartFolders = items
        rebuildSidebarNodes()
    }

    public func refreshFinderFavoritesAsync(force: Bool = false) {
        if let sharedParent {
            sharedParent.refreshFinderFavoritesAsync(force: force)
            return
        }
        if !force, let last = lastFinderFavoritesRefresh, Date().timeIntervalSince(last) < 15 { return }
        guard !isRefreshingFinderFavorites else { return }
        isRefreshingFinderFavorites = true
        let previousModDate = lastFinderFavoritesModDate
        let hasExistingRefresh = (lastFinderFavoritesRefresh != nil)

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let currentModDate = FinderFavoritesService.fileModificationDate()
            if !force && hasExistingRefresh && currentModDate == previousModDate {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.lastFinderFavoritesRefresh = Date()
                    self.isRefreshingFinderFavorites = false
                }
                return
            }

            let sidebarItems = FinderFavoritesService.loadFinderSidebarItems()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let changed =
                    self.cachedFinderFavorites != sidebarItems.favorites
                    || self.cachedFinderSmartFolders != sidebarItems.smartFolders
                self.cachedFinderFavorites = sidebarItems.favorites
                self.cachedFinderSmartFolders = sidebarItems.smartFolders
                for fav in sidebarItems.favorites {
                    let stdPath = URL(fileURLWithPath: fav.path).standardizedFileURL.path
                    self.cachedPathExists[stdPath] = true
                }
                self.lastFinderFavoritesModDate = currentModDate
                self.lastFinderFavoritesRefresh = Date()
                self.isRefreshingFinderFavorites = false
                if changed {
                    self.rebuildSidebarNodes()
                }
            }
        }
    }

    public func isSidebarSectionVisible(_ section: SidebarToggleableSection) -> Bool {
        switch section {
        case .cloud: return settings.showCloudLocations
        case .volumes: return settings.showVolumesSection
        case .remoteServers: return settings.showRemoteLocations
        case .tailscale: return settings.showTailscaleInSidebar
        }
    }

    public func setSidebarSectionVisible(_ section: SidebarToggleableSection, visible: Bool) {
        if let sharedParent {
            sharedParent.setSidebarSectionVisible(section, visible: visible)
            return
        }
        updateSettings {
            switch section {
            case .cloud: $0.showCloudLocations = visible
            case .volumes: $0.showVolumesSection = visible
            case .remoteServers: $0.showRemoteLocations = visible
            case .tailscale: $0.showTailscaleInSidebar = visible
            }
        }
        rebuildSidebarNodes()
        if visible && section == .tailscale && monitorVolumes && lastTailscaleRefresh == nil {
            refreshTailscaleAndSSHAsync(force: true)
        }
    }

    @discardableResult
    public func toggleSidebarSection(_ section: SidebarToggleableSection) -> Bool {
        let next = !isSidebarSectionVisible(section)
        setSidebarSectionVisible(section, visible: next)
        return next
    }

    public func activateSidebarIntegration(_ kind: SidebarIntegrationKind) {
        if let sharedParent {
            sharedParent.activateSidebarIntegration(kind)
            return
        }
        switch kind {
        case .workspace:
            break
        case .cloudDrive:
            updateSettings { $0.showCloudLocations = true }
            rebuildSidebarNodes()
            if monitorVolumes {
                refreshVolumesAndCloudsAsync(force: true)
            }
        case .remoteServer:
            updateSettings {
                $0.showRemoteLocations = true
                $0.showSSHConfigHosts = true
            }
            rebuildSidebarNodes()
            refreshTailscaleAndSSHAsync(force: true)
        case .tailscale:
            updateSettings { $0.showTailscaleInSidebar = true }
            rebuildSidebarNodes()
            refreshTailscaleAndSSHAsync(force: true)
        }
    }

    public func isSidebarItemHidden(key: String) -> Bool {
        settings.hiddenSidebarItemIDs.contains(key)
    }

    public func hideSidebarItem(key: String, title: String? = nil) {
        if let sharedParent {
            sharedParent.hideSidebarItem(key: key, title: title)
            return
        }
        updateSettings {
            if !$0.hiddenSidebarItemIDs.contains(key) {
                $0.hiddenSidebarItemIDs.append(key)
            }
        }
        rebuildSidebarNodes()
        setStatus("已隐藏「\(title ?? key)」（右键或「显示 › 侧栏分组」可显示隐藏项或恢复）", severity: .info)
    }

    public func unhideSidebarItem(key: String, title: String? = nil) {
        if let sharedParent {
            sharedParent.unhideSidebarItem(key: key, title: title)
            return
        }
        updateSettings {
            $0.hiddenSidebarItemIDs.removeAll { $0 == key }
        }
        rebuildSidebarNodes()
        setStatus("已恢复显示「\(title ?? key)」", severity: .info)
    }

    public func unhideAllSidebarItems() {
        if let sharedParent {
            sharedParent.unhideAllSidebarItems()
            return
        }
        updateSettings {
            $0.hiddenSidebarItemIDs.removeAll()
            $0.showHiddenSidebarItems = false
        }
        rebuildSidebarNodes()
        setStatus("已恢复全部隐藏的侧栏项目", severity: .info)
    }

    public func setShowHiddenSidebarItems(_ show: Bool) {
        if let sharedParent {
            sharedParent.setShowHiddenSidebarItems(show)
            return
        }
        updateSettings {
            $0.showHiddenSidebarItems = show
        }
        rebuildSidebarNodes()
    }

    public func setColorfulSidebarIcons(_ enabled: Bool) {
        if let sharedParent {
            sharedParent.setColorfulSidebarIcons(enabled)
            return
        }
        updateSettings {
            $0.colorfulSidebarIcons = enabled
        }
        emit(.theme)
    }

    @discardableResult
    public func toggleShowHiddenSidebarItems() -> Bool {
        let next = !settings.showHiddenSidebarItems
        setShowHiddenSidebarItems(next)
        setStatus(next ? "已显示侧栏已隐藏项目" : "已收起侧栏已隐藏项目", severity: .info)
        return next
    }

    public func hiddenSidebarItemCount(in section: SidebarToggleableSection? = nil) -> Int {
        guard let section else { return settings.hiddenSidebarItemIDs.count }
        switch section {
        case .cloud:
            return settings.hiddenSidebarItemIDs.filter { $0.hasPrefix("cloud-acc:") || $0.hasPrefix("cloud:") }.count
        case .volumes:
            return settings.hiddenSidebarItemIDs.filter { $0.hasPrefix("vol:") }.count
        case .remoteServers:
            return settings.hiddenSidebarItemIDs.filter { $0.hasPrefix("server:") || $0.hasPrefix("sshcfg:") }.count
        case .tailscale:
            return settings.hiddenSidebarItemIDs.filter { $0.hasPrefix("tailscale:") }.count
        }
    }

    public func refreshVolumesAndCloudsAsync(force: Bool = false) {
        if let sharedParent {
            sharedParent.refreshVolumesAndCloudsAsync(force: force)
            return
        }
        if !force, let last = lastVolumesRefresh, Date().timeIntervalSince(last) < 15 { return }
        guard !isRefreshingVolumes else { return }
        isRefreshingVolumes = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let volumeInfos = FileService.mountedVolumeInfos()
            let roots = FileService.cloudStorageProviderRoots()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.cachedVolumeInfos = volumeInfos
                self.cachedCloudProviderRoots = roots
                for vol in volumeInfos {
                    self.cachedPathExists[vol.url.path] = true
                }
                for root in roots {
                    self.cachedPathExists[root.url.path] = true
                }
                self.lastVolumesRefresh = Date()
                self.isRefreshingVolumes = false
                self.rebuildSidebarNodes()
                self.emit(.tabs)
                NotificationCenter.default.post(name: Self.projectHubAvailabilityDidChangeNotification, object: nil)
            }
        }
    }

    private func activeSidebarProbePaths() -> Set<String> {
        var paths = Set<String>()
        for fav in cachedFinderFavorites {
            paths.insert(URL(fileURLWithPath: fav.path).standardizedFileURL.path)
        }
        for bm in settings.bookmarks where !bm.isWebLink {
            paths.insert(bm.path)
        }
        for root in cachedCloudProviderRoots {
            paths.insert(root.url.path)
        }
        for vol in cachedVolumeInfos {
            paths.insert(vol.url.path)
        }
        for path in settings.recentLocations.prefix(5) {
            paths.insert(path)
        }
        return paths
    }

    private func pruneCachedPathExists(keeping activePaths: Set<String>? = nil) {
        let active = activePaths ?? activeSidebarProbePaths()
        cachedPathExists = cachedPathExists.filter { active.contains($0.key) }
    }

    public func refreshPathAvailabilityAsync(force: Bool = false) {
        let activePaths = activeSidebarProbePaths()
        if activePaths.isEmpty {
            cachedPathExists.removeAll(keepingCapacity: true)
            return
        }
        let pathsToProbe: [String] =
            force
            ? Array(activePaths)
            : activePaths.filter { cachedPathExists[$0] == nil }
        if pathsToProbe.isEmpty {
            pruneCachedPathExists(keeping: activePaths)
            return
        }
        if isProbingPathAvailability {
            pendingPathAvailabilityProbe = true
            if force {
                pendingForcePathAvailabilityProbe = true
            }
            return
        }
        isProbingPathAvailability = true
        let customProbe = pathExistsProbeForTesting

        DispatchQueue.global(qos: .utility).async { [weak self] in
            var results: [String: Bool] = [:]
            results.reserveCapacity(pathsToProbe.count)
            if let customProbe {
                for path in pathsToProbe {
                    results[path] = customProbe(path)
                }
            } else {
                let fm = FileManager.default
                for path in pathsToProbe {
                    results[path] = fm.fileExists(atPath: path)
                }
            }
            let probed = results
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let currentActive = self.activeSidebarProbePaths()
                    self.pruneCachedPathExists(keeping: currentActive)
                    var didChange = false
                    for (path, exists) in probed where currentActive.contains(path) {
                        let previousEffective = self.cachedPathExists[path] ?? true
                        self.cachedPathExists[path] = exists
                        if previousEffective != exists {
                            didChange = true
                        }
                    }
                    self.isProbingPathAvailability = false
                    let needsFollowUp = self.pendingPathAvailabilityProbe
                    let followUpForce = self.pendingForcePathAvailabilityProbe
                    self.pendingPathAvailabilityProbe = false
                    self.pendingForcePathAvailabilityProbe = false
                    if didChange {
                        self.rebuildSidebarNodes()
                    }
                    if needsFollowUp {
                        self.refreshPathAvailabilityAsync(force: followUpForce)
                    }
                }
            }
        }
    }

    public func refreshTailscaleAndSSHAsync(force: Bool = false) {
        if let sharedParent {
            sharedParent.refreshTailscaleAndSSHAsync(force: force)
            return
        }
        let shouldFetchTailscale = settings.showTailscaleInSidebar || settings.tailscaleEmbeddedEnabled
        let shouldLoadSSHConfig = settings.showSSHConfigHosts
        guard shouldFetchTailscale || shouldLoadSSHConfig else { return }
        if !force, let last = lastTailscaleRefresh, Date().timeIntervalSince(last) < 20 { return }
        guard !isRefreshingTailscale else { return }
        isRefreshingTailscale = true
        let mode = settings.tailscaleConnectionMode
        let embeddedEnabled = settings.tailscaleEmbeddedEnabled
        let customCLI = settings.customTailscaleCLIPath.isEmpty ? nil : settings.customTailscaleCLIPath
        let tailscaleFetcher = tailscaleStatusFetcherForTesting
        let sshConfigLoader = sshConfigLoaderForTesting
        Task { [weak self] in
            let tsSnapshot: TailscaleStatusSnapshot?
            let sshHosts: [SSHConfigHostEntry]?
            if shouldFetchTailscale && shouldLoadSSHConfig {
                async let tsTask: TailscaleStatusSnapshot = Self.resolveTailscaleSnapshot(
                    fetcher: tailscaleFetcher,
                    mode: mode,
                    embeddedEnabled: embeddedEnabled,
                    customCLIPath: customCLI
                )
                let sshTask = Task.detached(priority: .utility) {
                    sshConfigLoader?() ?? SSHConfigParser.loadUserSSHConfig()
                }
                let (ts, ssh) = await (tsTask, sshTask.value)
                tsSnapshot = ts
                sshHosts = ssh
            } else if shouldFetchTailscale {
                tsSnapshot = await Self.resolveTailscaleSnapshot(
                    fetcher: tailscaleFetcher,
                    mode: mode,
                    embeddedEnabled: embeddedEnabled,
                    customCLIPath: customCLI
                )
                sshHosts = nil
            } else {
                tsSnapshot = nil
                sshHosts = await Task.detached(priority: .utility) {
                    sshConfigLoader?() ?? SSHConfigParser.loadUserSSHConfig()
                }.value
            }
            guard let self else { return }
            self.applyTailscaleSnapshot(tsSnapshot ?? self.tailscaleStatus, sshHosts: sshHosts)
        }
    }

    private static func resolveTailscaleSnapshot(
        fetcher: (@Sendable () async -> TailscaleStatusSnapshot)?,
        mode: TailscaleConnectionMode,
        embeddedEnabled: Bool,
        customCLIPath: String?
    ) async -> TailscaleStatusSnapshot {
        if let fetcher {
            return await fetcher()
        }
        return await fetchTailscaleSnapshot(
            mode: mode,
            embeddedEnabled: embeddedEnabled,
            customCLIPath: customCLIPath
        )
    }

    private static func fetchTailscaleSnapshot(
        mode: TailscaleConnectionMode,
        embeddedEnabled: Bool,
        customCLIPath: String?
    ) async -> TailscaleStatusSnapshot {
        switch mode {
        case .embedded:
            return await TailscaleEmbeddedManager.shared.fetchStatus()
        case .systemApp:
            return await TailscaleService.fetchStatus(customCLIPath: customCLIPath)
        case .auto:
            if embeddedEnabled || TailscaleEmbeddedManager.shared.isDaemonRunning {
                let emb = await TailscaleEmbeddedManager.shared.fetchStatus()
                if emb.state != .notInstalled {
                    return emb
                }
            }
            return await TailscaleService.fetchStatus(customCLIPath: customCLIPath)
        }
    }

    private func applyTailscaleSnapshot(_ snapshot: TailscaleStatusSnapshot, sshHosts: [SSHConfigHostEntry]? = nil) {
        let previousState = self.tailscaleStatus.state
        let hadObservedInitial = self.hasObservedInitialTailscaleSnapshot
        let previousRoute = self.tailscaleStatus.activeDialRoute
        self.tailscaleStatus = snapshot
        if previousRoute != snapshot.activeDialRoute {
            NetworkService.invalidateWebDAVProxySessions()
        }
        if let sshHosts {
            self.sshConfigHosts = sshHosts
        }
        self.lastTailscaleRefresh = Date()
        self.isRefreshingTailscale = false
        self.rebuildSidebarNodes()
        self.emit(.sidebar)
        self.emit(.tailscale)
        self.syncTailscalePolling(for: snapshot)
        if hadObservedInitial && previousState != snapshot.state {
            handleTailscaleStateTransition(from: previousState, to: snapshot.state)
        }
        if snapshot != .empty {
            self.hasObservedInitialTailscaleSnapshot = true
        }
    }

    private func handleTailscaleStateTransition(from previous: TailscaleBackendState, to current: TailscaleBackendState) {
        let notif = notificationServiceForTesting ?? .shared
        switch current {
        case .needsLogin:
            let key = "needsAuth:login"
            guard lastNotifiedTailscaleStateKey != key else { return }
            lastNotifiedTailscaleStateKey = key
            notif.notifyRemoteEvent(
                eventTitle: "Tailscale 需要登录授权",
                body: "点击前往远程主机设置完成设备认证",
                subtitle: "Tailscale",
                isError: false,
                requiresUserAction: true,
                activationAction: .openTailscalePreferences
            )
        case .needsApproval:
            let key = "needsAuth:approval"
            guard lastNotifiedTailscaleStateKey != key else { return }
            lastNotifiedTailscaleStateKey = key
            notif.notifyRemoteEvent(
                eventTitle: "Tailscale 等待管理员批准",
                body: "点击前往远程主机设置查看节点审批状态",
                subtitle: "Tailscale",
                isError: false,
                requiresUserAction: true,
                activationAction: .openTailscalePreferences
            )
        case .error(let msg):
            let key = "error:\(msg)"
            guard lastNotifiedTailscaleStateKey != key else { return }
            lastNotifiedTailscaleStateKey = key
            let clean = msg.trimmingCharacters(in: .whitespacesAndNewlines)
            notif.notifyRemoteEvent(
                eventTitle: "Tailscale 连接异常",
                body: clean.isEmpty ? "Tailscale 连接出现异常，请检查状态" : clean,
                subtitle: "Tailscale",
                isError: true,
                activationAction: .openTailscalePreferences
            )
        case .stopped:
            if previous.isRunning && settings.tailscaleEmbeddedEnabled {
                let key = "unexpectedStop"
                guard lastNotifiedTailscaleStateKey != key else { return }
                lastNotifiedTailscaleStateKey = key
                notif.notifyRemoteEvent(
                    eventTitle: "Tailscale 连接已断开",
                    body: "内置 Tailscale 服务已停止，可前往远程主机设置重新连接",
                    subtitle: "Tailscale",
                    isError: true,
                    activationAction: .openTailscalePreferences
                )
            } else {
                lastNotifiedTailscaleStateKey = nil
            }
        case .running:
            if previous == .starting || previous == .needsLogin || previous == .needsApproval {
                let key = "running"
                guard lastNotifiedTailscaleStateKey != key else { return }
                lastNotifiedTailscaleStateKey = key
                notif.notifyRemoteEvent(
                    eventTitle: "Tailscale 已连接",
                    body: "可访问远程节点与 Tailscale SSH",
                    subtitle: "Tailscale",
                    isError: false,
                    requiresUserAction: false,
                    activationAction: .openTailscalePreferences
                )
            }
        case .notInstalled, .starting:
            break
        }
    }

    private func syncTailscalePolling(for snapshot: TailscaleStatusSnapshot) {
        guard snapshot.source == .embedded else {
            tailscalePollTask?.cancel()
            tailscalePollTask = nil
            return
        }
        switch snapshot.state {
        case .starting, .needsLogin, .needsApproval:
            guard tailscalePollTask == nil else { return }
            tailscalePollTask = Task { [weak self] in
                for _ in 0..<90 {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, let self else { return }
                    let snap = await TailscaleEmbeddedManager.shared.fetchStatus()
                    self.applyTailscaleSnapshot(snap)
                    switch snap.state {
                    case .starting, .needsLogin, .needsApproval:
                        continue
                    default:
                        self.tailscalePollTask = nil
                        return
                    }
                }
                self?.tailscalePollTask = nil
            }
        default:
            tailscalePollTask?.cancel()
            tailscalePollTask = nil
        }
    }

    public func enableEmbeddedTailscale(authKey: String? = nil) {
        if let sharedParent {
            sharedParent.enableEmbeddedTailscale(authKey: authKey)
            return
        }
        updateSettings {
            $0.tailscaleEmbeddedEnabled = true
            if $0.tailscaleConnectionMode == .systemApp {
                $0.tailscaleConnectionMode = .embedded
            }
        }
        let s = settings
        let rawHostname = s.tailscaleEmbeddedHostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostname = rawHostname.isEmpty ? TailscaleService.defaultEmbeddedHostname() : rawHostname
        if case .failure(let err) = TailscaleService.validateDNSLabel(hostname) {
            setStatus(err.message, severity: .error)
            return
        }
        let tags = s.tailscaleEmbeddedTags
            .split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let controlURL = s.tailscaleEmbeddedControlURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let outbound = s.tailscaleEmbeddedOutbound

        isRefreshingTailscale = true
        emit(.tailscale)
        Task { [weak self] in
            let snap = await TailscaleEmbeddedManager.shared.enable(
                hostname: hostname,
                controlURL: controlURL,
                authKey: authKey,
                tags: tags,
                enableOutbound: outbound
            )
            guard let self else { return }
            self.applyTailscaleSnapshot(snap)
            if snap.state.isRunning {
                self.setStatus("内置 Tailscale 已连接", severity: .success)
            } else if case .needsLogin = snap.state {
                self.setStatus("请在浏览器中完成 Tailscale 登录授权", severity: .info)
            } else if case .error(let msg) = snap.state {
                self.setStatus(msg, severity: .error)
            }
        }
    }

    public func disableEmbeddedTailscale() {
        if let sharedParent {
            sharedParent.disableEmbeddedTailscale()
            return
        }
        updateSettings { $0.tailscaleEmbeddedEnabled = false }
        tailscalePollTask?.cancel()
        tailscalePollTask = nil
        isRefreshingTailscale = true
        emit(.tailscale)
        Task { [weak self] in
            let snap = await TailscaleEmbeddedManager.shared.disable()
            guard let self else { return }
            self.applyTailscaleSnapshot(snap)
            self.setStatus("内置 Tailscale 已停止", severity: .info)
        }
    }

    public func requestEmbeddedTailscaleLogin() {
        if let sharedParent {
            sharedParent.requestEmbeddedTailscaleLogin()
            return
        }
        Task { [weak self] in
            let snap = await TailscaleEmbeddedManager.shared.requestLogin()
            guard let self else { return }
            self.applyTailscaleSnapshot(snap)
            if let rawAuthURL = snap.authURL {
                let allowedControlURL = snap.controlURL ?? self.settings.tailscaleEmbeddedControlURL
                if let url = TailscaleService.validatedAuthURL(rawAuthURL, allowedControlURL: allowedControlURL) {
                    NSWorkspace.shared.open(url)
                } else {
                    self.setStatus("已拦截不安全的 Tailscale 登录链接", severity: .error)
                }
            }
        }
    }

    public func logoutEmbeddedTailscale() {
        if let sharedParent {
            sharedParent.logoutEmbeddedTailscale()
            return
        }
        updateSettings { $0.tailscaleEmbeddedEnabled = false }
        tailscalePollTask?.cancel()
        tailscalePollTask = nil
        Task { [weak self] in
            let snap = await TailscaleEmbeddedManager.shared.logout()
            guard let self else { return }
            self.applyTailscaleSnapshot(snap)
            self.setStatus("已登出内置 Tailscale 节点", severity: .info)
        }
    }

    public func renameEmbeddedTailscale(hostname: String) {
        if let sharedParent {
            sharedParent.renameEmbeddedTailscale(hostname: hostname)
            return
        }
        let trimmed = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        switch TailscaleService.validateDNSLabel(trimmed) {
        case .failure(let err):
            setStatus(err.message, severity: .error)
            return
        case .success(let valid):
            updateSettings { $0.tailscaleEmbeddedHostname = valid }
            Task { [weak self] in
                let snap = await TailscaleEmbeddedManager.shared.rename(hostname: valid)
                guard let self else { return }
                self.applyTailscaleSnapshot(snap)
                if case .error(let msg) = snap.state {
                    self.setStatus(msg, severity: .error)
                } else {
                    self.setStatus("已将 Tailscale 节点重命名为 \(valid)", severity: .success)
                }
            }
        }
    }

    public func rememberSSHUsername(_ username: String, forHostKey key: String) {
        if let sharedParent {
            sharedParent.rememberSSHUsername(username, forHostKey: key)
            return
        }
        let clean = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !key.isEmpty else { return }
        updateSettings { $0.rememberSSHUsername(clean, forHostKey: key) }
    }

    // MARK: - 观察订阅

    @discardableResult
    public func observe(_ topic: ChangeTopic, fireImmediately: Bool = false, _ callback: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers.append(.single(id: id, topic: topic, callback: callback))
        if fireImmediately { callback() }
        return id
    }

    @discardableResult
    public func observe(_ topics: Set<ChangeTopic>, _ callback: @escaping (Set<ChangeTopic>) -> Void) -> UUID {
        let id = UUID()
        observers.append(.batch(id: id, topics: topics, callback: callback))
        return id
    }

    public func removeObserver(_ id: UUID) {
        observers.removeAll { $0.id == id }
    }

    public func performBatch<T>(_ body: () throws -> T) rethrows -> T {
        batchDepth += 1
        defer {
            batchDepth -= 1
            if batchDepth == 0 {
                flushPendingBatchTopics()
            }
        }
        return try body()
    }

    private func emit(_ topic: ChangeTopic) {
        if batchDepth > 0 {
            pendingBatchTopicSet.insert(topic)
            return
        }
        notifyObservers(for: [topic])
    }

    private func flushPendingBatchTopics() {
        guard !pendingBatchTopicSet.isEmpty else { return }
        let topicSet = pendingBatchTopicSet
        pendingBatchTopicSet.removeAll(keepingCapacity: true)
        notifyObservers(for: topicSet)
    }

    private func notifyObservers(for topicSet: Set<ChangeTopic>) {
        if topicSet.contains(.theme) {
            GotooThemeRegistry.shared.applyThemeToAll(refreshFonts: true)
        }
        let currentObservers = observers
        for entry in currentObservers {
            switch entry {
            case .single(_, let topic, let callback):
                if topicSet.contains(topic) {
                    callback()
                }
            case .batch(_, let topics, let callback):
                let matched = topics.intersection(topicSet)
                if !matched.isEmpty {
                    callback(matched)
                }
            }
        }
    }

    // MARK: - 主题 / 密度 / 动效 / 设置

    public func updateSettings(_ mutate: (inout UserSettings) -> Void) {
        if let sharedParent {
            sharedParent.updateSettings(mutate)
            syncSharedState(from: sharedParent)
            return
        }
        let prevAutoInstall = settings.autoInstallAppPackages
        let prevAutoEject = settings.autoEjectAfterAppInstall
        let prevAutoStash = settings.autoStashNewItems
        let prevAutoStashDirs = settings.autoStashDirectories
        let prevHoverBarMenus = settings.hoverBarMenusEnabled
        let prevToolbarActionIDs = settings.toolbarActionIDs
        let prevAboutMacLayoutMode = settings.aboutMacLayoutMode
        let prevShowSSHConfigHosts = settings.showSSHConfigHosts
        let prevMenuBarEnabled = settings.menuBarEnabled
        let prevMenuBarFolders = settings.menuBarQuickAccessFolders
        let prevMenuBarWorkspaces = settings.menuBarPinnedWorkspaceIDs
        let prevProfileSyncEnabled = settings.profileSyncEnabled
        let prevProfileSyncFolderPath = settings.profileSyncFolderPath
        let prevBookmarks = settings.bookmarks
        let prevBookmarkCollections = settings.bookmarkCollections
        let prevProjectHubs = settings.projectHubs
        let prevWorkspaces = settings.workspaces
        let prevSavedServers = settings.savedServers
        let prevSpotlightWorkspaces = settings.spotlightIndexWorkspaces
        let prevSpotlightProjectHubs = settings.spotlightIndexProjectHubs
        let prevSpotlightBookmarkCollections = settings.spotlightIndexBookmarkCollections
        let prevSpotlightSavedLinks = settings.spotlightIndexSavedLinks
        let prevAI = settings.ai
        mutate(&settings)
        let portableProfileChanged =
            isApplyingProfileSyncMerge
            ? false
            : reconcileProfileSyncMutations(
                prevBookmarks: prevBookmarks,
                prevBookmarkCollections: prevBookmarkCollections,
                prevWorkspaces: prevWorkspaces,
                prevSavedServers: prevSavedServers
            )
        TransferSkipRuleEngine.configureGlobal(enabled: settings.transferSkipRulesEnabled, rules: settings.transferSkipRules)
        TransferMetadataPolicy.configureGlobal(settings.transferMetadataPolicy)
        settings.toolbarActionIDs = ToolbarActionID.deduplicated(settings.toolbarActionIDs)
        SSHHostKeyService.isPromptOnUnknownHostKeyEnabled = settings.sshPromptOnUnknownHostKey
        scheduleDeferredSettingsSave()
        if settings.ai != prevAI {
            emit(.aiSettings)
        }
        if settings.autoInstallAppPackages != prevAutoInstall
            || settings.autoEjectAfterAppInstall != prevAutoEject
            || settings.autoStashNewItems != prevAutoStash
            || settings.autoStashDirectories != prevAutoStashDirs
        {
            emit(.automationSettings)
        }
        if settings.hoverBarMenusEnabled != prevHoverBarMenus
            || settings.toolbarActionIDs != prevToolbarActionIDs
            || settings.aboutMacLayoutMode != prevAboutMacLayoutMode
        {
            emit(.interactionSettings)
        }
        if settings.menuBarEnabled != prevMenuBarEnabled
            || settings.menuBarQuickAccessFolders != prevMenuBarFolders
            || settings.menuBarPinnedWorkspaceIDs != prevMenuBarWorkspaces
        {
            emit(.menuBarSettings)
        }
        reconcileSpotlightMutations(
            prevWorkspaces: prevWorkspaces,
            prevProjectHubs: prevProjectHubs,
            prevBookmarkCollections: prevBookmarkCollections,
            prevBookmarks: prevBookmarks,
            prevSpotlightWorkspaces: prevSpotlightWorkspaces,
            prevSpotlightProjectHubs: prevSpotlightProjectHubs,
            prevSpotlightBookmarkCollections: prevSpotlightBookmarkCollections,
            prevSpotlightSavedLinks: prevSpotlightSavedLinks
        )
        if settings.showSSHConfigHosts != prevShowSSHConfigHosts {
            rebuildSidebarNodes()
        }
        let profileSyncConfigChanged =
            settings.profileSyncEnabled != prevProfileSyncEnabled
            || settings.profileSyncFolderPath != prevProfileSyncFolderPath
        if profileSyncConfigChanged {
            emit(.profileSync)
            if self === AppState.shared {
                ProfileSyncCoordinator.shared.configureFromSettings()
            }
        } else if portableProfileChanged && self === AppState.shared {
            ProfileSyncCoordinator.shared.scheduleSyncIfEnabled()
        }
    }

    private func reconcileSpotlightMutations(
        prevWorkspaces: [SavedWorkspace],
        prevProjectHubs: [ProjectHub],
        prevBookmarkCollections: [BookmarkCollection],
        prevBookmarks: [SavedBookmark],
        prevSpotlightWorkspaces: Bool,
        prevSpotlightProjectHubs: Bool,
        prevSpotlightBookmarkCollections: Bool,
        prevSpotlightSavedLinks: Bool
    ) {
        let togglesChanged =
            settings.spotlightIndexWorkspaces != prevSpotlightWorkspaces
            || settings.spotlightIndexProjectHubs != prevSpotlightProjectHubs
            || settings.spotlightIndexBookmarkCollections != prevSpotlightBookmarkCollections
            || settings.spotlightIndexSavedLinks != prevSpotlightSavedLinks
        if togglesChanged {
            emit(.spotlightSettings)
        }

        let coordinator: SpotlightIndexCoordinator?
        if let injected = spotlightCoordinatorForTesting {
            coordinator = injected
        } else if self === AppState.shared {
            coordinator = SystemIntegrationService.shared.spotlightCoordinator
        } else {
            coordinator = nil
        }
        guard let coordinator else { return }

        var toggledDomains: Set<SpotlightDomain> = []
        let togglePairs: [(SpotlightDomain, Bool, Bool)] = [
            (.workspaces, prevSpotlightWorkspaces, settings.spotlightIndexWorkspaces),
            (.projectHubs, prevSpotlightProjectHubs, settings.spotlightIndexProjectHubs),
            (.bookmarkCollections, prevSpotlightBookmarkCollections, settings.spotlightIndexBookmarkCollections),
            (.savedLinks, prevSpotlightSavedLinks, settings.spotlightIndexSavedLinks),
        ]
        for (domain, wasEnabled, isEnabled) in togglePairs where wasEnabled != isEnabled {
            toggledDomains.insert(domain)
            if isEnabled {
                coordinator.syncDomain(domain, from: settings, immediate: true)
            } else {
                coordinator.disableDomain(domain)
            }
        }

        var mutatedDomains: Set<SpotlightDomain> = []
        if settings.spotlightIndexWorkspaces && !toggledDomains.contains(.workspaces) && settings.workspaces != prevWorkspaces {
            mutatedDomains.insert(.workspaces)
        }
        if settings.spotlightIndexProjectHubs && !toggledDomains.contains(.projectHubs) && settings.projectHubs != prevProjectHubs {
            mutatedDomains.insert(.projectHubs)
        }
        let bookmarksMutated = settings.bookmarks != prevBookmarks
        if settings.spotlightIndexBookmarkCollections
            && !toggledDomains.contains(.bookmarkCollections)
            && (settings.bookmarkCollections != prevBookmarkCollections || bookmarksMutated)
        {
            mutatedDomains.insert(.bookmarkCollections)
        }
        if settings.spotlightIndexSavedLinks && !toggledDomains.contains(.savedLinks) && bookmarksMutated {
            mutatedDomains.insert(.savedLinks)
        }

        if !mutatedDomains.isEmpty {
            coordinator.scheduleSync(for: mutatedDomains, settings: settings)
        }
    }

    private func reconcileProfileSyncMutations(
        prevBookmarks: [SavedBookmark],
        prevBookmarkCollections: [BookmarkCollection],
        prevWorkspaces: [SavedWorkspace],
        prevSavedServers: [ServerConnectionConfig]
    ) -> Bool {
        let now = Date()
        let coordinator = (self === AppState.shared) ? ProfileSyncCoordinator.shared : nil
        var anyChanged = false

        if settings.bookmarks != prevBookmarks {
            anyChanged = true
            let prevByID = Dictionary(uniqueKeysWithValues: prevBookmarks.map { ($0.id, $0) })
            let newIDs = Set(settings.bookmarks.map(\.id))
            for id in prevByID.keys where !newIDs.contains(id) {
                coordinator?.recordBookmarkDeletion(id: id, at: now)
            }
            for idx in settings.bookmarks.indices {
                let current = settings.bookmarks[idx]
                coordinator?.clearBookmarkTombstone(id: current.id)
                if let previous = prevByID[current.id] {
                    if previous != current && current.updatedAt == previous.updatedAt {
                        settings.bookmarks[idx].updatedAt = now
                    }
                } else if current.updatedAt == nil {
                    settings.bookmarks[idx].updatedAt = now
                }
            }
        }

        if settings.bookmarkCollections != prevBookmarkCollections {
            anyChanged = true
            let prevByID = Dictionary(uniqueKeysWithValues: prevBookmarkCollections.map { ($0.id, $0) })
            let newIDs = Set(settings.bookmarkCollections.map(\.id))
            for id in prevByID.keys where !newIDs.contains(id) {
                coordinator?.recordBookmarkCollectionDeletion(id: id, at: now)
            }
            for idx in settings.bookmarkCollections.indices {
                let current = settings.bookmarkCollections[idx]
                coordinator?.clearBookmarkCollectionTombstone(id: current.id)
                if let previous = prevByID[current.id], previous != current && current.updatedAt == previous.updatedAt {
                    settings.bookmarkCollections[idx].updatedAt = now
                }
            }
        }

        if settings.workspaces != prevWorkspaces {
            anyChanged = true
            let prevByID = Dictionary(uniqueKeysWithValues: prevWorkspaces.map { ($0.id, $0) })
            let newIDs = Set(settings.workspaces.map(\.id))
            for id in prevByID.keys where !newIDs.contains(id) {
                coordinator?.recordWorkspaceDeletion(id: id, at: now)
            }
            for idx in settings.workspaces.indices {
                let current = settings.workspaces[idx]
                coordinator?.clearWorkspaceTombstone(id: current.id)
                if let previous = prevByID[current.id], previous != current && current.updatedAt == previous.updatedAt {
                    settings.workspaces[idx].updatedAt = now
                }
            }
        }

        if settings.savedServers != prevSavedServers {
            anyChanged = true
            let prevByID = Dictionary(uniqueKeysWithValues: prevSavedServers.map { ($0.id, $0) })
            let newIDs = Set(settings.savedServers.map(\.id))
            for id in prevByID.keys where !newIDs.contains(id) {
                coordinator?.recordServerDeletion(id: id, at: now)
            }
            for idx in settings.savedServers.indices {
                let current = settings.savedServers[idx]
                coordinator?.clearServerTombstone(id: current.id)
                if let previous = prevByID[current.id] {
                    if previous != current && current.updatedAt == previous.updatedAt {
                        settings.savedServers[idx].updatedAt = now
                    }
                } else if current.updatedAt == nil {
                    settings.savedServers[idx].updatedAt = now
                }
            }
        }

        return anyChanged
    }

    public func applyProfileSyncMerge(_ snapshot: ProfileSyncSnapshot) {
        if let sharedParent {
            sharedParent.applyProfileSyncMerge(snapshot)
            syncSharedState(from: sharedParent)
            return
        }
        isApplyingProfileSyncMerge = true
        defer { isApplyingProfileSyncMerge = false }

        let settingsChanged =
            settings.bookmarks != snapshot.bookmarks
            || settings.bookmarkCollections != snapshot.bookmarkCollections
            || settings.workspaces != snapshot.workspaces
            || settings.savedServers != snapshot.savedServers

        if settingsChanged {
            updateSettings { s in
                s.bookmarks = snapshot.bookmarks
                s.bookmarkCollections = snapshot.bookmarkCollections
                s.workspaces = snapshot.workspaces
                s.savedServers = snapshot.savedServers
                if let activeID = s.activeWorkspaceID, !s.workspaces.contains(where: { $0.id == activeID }) {
                    s.activeWorkspaceID = nil
                }
            }
            SystemIntegrationService.shared.indexWorkspacesInSpotlight(settings.workspaces)
        }

        let targetPresetURL = syncPresetFileURL
        if syncPresets != snapshot.syncPresets {
            SyncPresetStore.updateCache(snapshot.syncPresets, for: targetPresetURL)
            applySyncPresets(snapshot.syncPresets, rebuildSidebar: false)
            if SyncletService.shared.presetFileURL.standardizedFileURL == targetPresetURL.standardizedFileURL {
                SyncletService.shared.seedCachedPresets(snapshot.syncPresets, for: targetPresetURL)
            }
            let presetsToWrite = snapshot.syncPresets
            Task.detached(priority: .utility) {
                _ = await SyncPresetPersistenceActor.shared.writeAll(presetsToWrite, to: targetPresetURL)
            }
        }

        rebuildSidebarNodes()
        if settingsChanged {
            emit(.workspace)
        }
        emit(.profileSync)
    }

    public func notifyAutomationSettingsChanged() {
        if let sharedParent {
            sharedParent.notifyAutomationSettingsChanged()
            return
        }
        emit(.automationSettings)
    }
    private func syncThemeAndAppAppearance() {
        if settings.appearanceMode == .system {
            NSApp?.appearance = nil
            resolvedTheme = ResolvedTheme.resolve(preset: settings.themePreset, appearanceMode: .system)
        } else {
            resolvedTheme = ResolvedTheme.resolve(preset: settings.themePreset, appearanceMode: settings.appearanceMode)
            NSApp?.appearance = resolvedTheme.appearance
        }
        for window in NSApp?.windows ?? [] {
            window.appearance = resolvedTheme.appearance
        }
    }

    public func syncAppearanceOnLaunch() {
        DesignTokens.configureFonts(
            uiFontFamily: settings.uiFontFamily,
            terminalFontFamily: settings.terminalFontFamily
        )
        DesignTokens.configureTextScale(CGFloat(settings.textScale))
        syncThemeAndAppAppearance()
    }

    public func applyTheme(preset: ThemePreset? = nil, appearance: AppearanceMode? = nil) {
        if let sharedParent {
            sharedParent.applyTheme(preset: preset, appearance: appearance)
            return
        }
        if let preset { settings.themePreset = preset }
        if let appearance { settings.appearanceMode = appearance }
        scheduleDeferredSettingsSave()
        syncThemeAndAppAppearance()
        emit(.theme)
    }

    public func toggleDarkMode() {
        applyTheme(appearance: resolvedTheme.isDark ? .light : .dark)
    }

    public func refreshSystemAppearanceIfNeeded() {
        if let sharedParent {
            sharedParent.refreshSystemAppearanceIfNeeded()
            return
        }
        guard settings.appearanceMode == .system else { return }
        NSApp?.appearance = nil
        let next = ResolvedTheme.resolve(preset: settings.themePreset, appearanceMode: .system)
        guard
            next.isDark != resolvedTheme.isDark
                || next.isIncreasedContrast != resolvedTheme.isIncreasedContrast
                || next.differentiateWithoutColor != resolvedTheme.differentiateWithoutColor
        else { return }
        resolvedTheme = next
        for window in NSApp?.windows ?? [] {
            window.appearance = resolvedTheme.appearance
        }
        emit(.theme)
    }

    public func refreshAccessibilityAppearanceIfNeeded() {
        if let sharedParent {
            sharedParent.refreshAccessibilityAppearanceIfNeeded()
            return
        }
        resolvedTheme = ResolvedTheme.resolve(preset: settings.themePreset, appearanceMode: settings.appearanceMode)
        emit(.theme)
    }

    public func setResolvedThemeForTesting(_ theme: ResolvedTheme) {
        resolvedTheme = theme
        emit(.theme)
    }

    public func applyDensity(_ density: DensityMode) {
        if let sharedParent {
            sharedParent.applyDensity(density)
            return
        }
        settings.density = density
        scheduleDeferredSettingsSave()
        emit(.theme)
    }

    public func applyTextScale(_ scale: Double) {
        if let sharedParent {
            sharedParent.applyTextScale(scale)
            return
        }
        let clamped = UserSettings.clampTextScale(scale)
        settings.textScale = clamped
        scheduleDeferredSettingsSave()
        DesignTokens.configureTextScale(CGFloat(clamped))
        emit(.theme)
    }

    public func zoomInTextScale() {
        let next = (round(settings.textScale * 10.0) + 1.0) / 10.0
        applyTextScale(next)
    }

    public func zoomOutTextScale() {
        let next = (round(settings.textScale * 10.0) - 1.0) / 10.0
        applyTextScale(next)
    }

    public func resetTextScale() {
        applyTextScale(1.0)
    }

    public func applyMotionSpeed(_ speed: MotionSpeed) {
        if let sharedParent {
            sharedParent.applyMotionSpeed(speed)
            return
        }
        settings.motionSpeed = speed
        scheduleDeferredSettingsSave()
        emit(.terminalSettings)
    }

    public func applyUIFontFamily(_ familyName: String) {
        if let sharedParent {
            sharedParent.applyUIFontFamily(familyName)
            return
        }
        let trimmed = familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.uiFontFamily = trimmed
        scheduleDeferredSettingsSave()
        DesignTokens.configureFonts(
            uiFontFamily: settings.uiFontFamily,
            terminalFontFamily: settings.terminalFontFamily
        )
        emit(.theme)
    }

    public func applyTerminalFontFamily(_ familyName: String) {
        if let sharedParent {
            sharedParent.applyTerminalFontFamily(familyName)
            return
        }
        let trimmed = familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.terminalFontFamily = trimmed
        scheduleDeferredSettingsSave()
        DesignTokens.configureFonts(
            uiFontFamily: settings.uiFontFamily,
            terminalFontFamily: settings.terminalFontFamily
        )
        emit(.terminalSettings)
        emit(.theme)
    }

    public func replaceSettings(_ newSettings: UserSettings) {
        if let sharedParent {
            sharedParent.replaceSettings(newSettings)
            return
        }
        var sanitized = SettingsStore.sanitizeImportedSettings(newSettings)
        sanitized.textScale = UserSettings.clampTextScale(sanitized.textScale)
        settings = sanitized
        scheduleDeferredSettingsSave()
        TaskQueue.shared.maxConcurrent = sanitized.maxConcurrentTasks
        TaskQueue.shared.uploadBandwidthLimitKBps = max(0, sanitized.uploadBandwidthLimitKBps)
        TaskQueue.shared.downloadBandwidthLimitKBps = max(0, sanitized.downloadBandwidthLimitKBps)
        TransferSkipRuleEngine.configureGlobal(enabled: sanitized.transferSkipRulesEnabled, rules: sanitized.transferSkipRules)
        TransferMetadataPolicy.configureGlobal(sanitized.transferMetadataPolicy)
        TaskQueue.shared.autoRetryMaxAttempts = max(0, min(10, sanitized.autoRetryMaxAttempts))
        TaskQueue.shared.autoRetryBaseDelaySeconds = min(60.0, max(0.5, sanitized.autoRetryBaseDelaySeconds))
        TransferChecksumVerifier.isGlobalVerificationEnabled = sanitized.verifyTransferChecksums
        SSHHostKeyService.isPromptOnUnknownHostKeyEnabled = sanitized.sshPromptOnUnknownHostKey
        DesignTokens.configureFonts(
            uiFontFamily: sanitized.uiFontFamily,
            terminalFontFamily: sanitized.terminalFontFamily
        )
        DesignTokens.configureTextScale(CGFloat(sanitized.textScale))
        syncThemeAndAppAppearance()
        rebuildSidebarNodes()
        emit(.terminalSettings)
        emit(.theme)
        emit(.layout)
    }

    public func toggleShowHiddenFiles() {
        if let sharedParent {
            sharedParent.toggleShowHiddenFiles()
            return
        }
        settings.showHiddenFiles.toggle()
        scheduleDeferredSettingsSave()
        emit(.layout)
        setStatus(settings.showHiddenFiles ? "已显示隐藏文件" : "已隐藏点文件", severity: .info)
    }

    public func notifySortSettingsChanged() {
        if let sharedParent {
            sharedParent.notifySortSettingsChanged()
            return
        }
        emit(.layout)
    }

    public func notifyTerminalSettingsChanged() {
        if let sharedParent {
            sharedParent.notifyTerminalSettingsChanged()
            return
        }
        emit(.terminalSettings)
    }

    public func notifyPluginSettingsChanged() {
        if let sharedParent {
            sharedParent.notifyPluginSettingsChanged()
            return
        }
        emit(.pluginSettings)
    }

    public func applyGlobalSortDefaults(applyToActivePane: Bool = false) {
        let def = settings.defaultSortPreference
        let activeID = activePane?.id
        var urlsToClear: [URL] = []

        for tIdx in tabs.indices {
            for pIdx in tabs[tIdx].panes.indices {
                let pane = tabs[tIdx].panes[pIdx]
                guard !pane.isSearching else { continue }
                let isActive = (pane.id == activeID)
                let shouldApply =
                    !settings.rememberFolderSort
                    || !settings.hasCustomSortPreference(for: pane.currentURL)
                    || (applyToActivePane && isActive)
                if shouldApply {
                    tabs[tIdx].panes[pIdx].sortKey = def.sortKey
                    tabs[tIdx].panes[pIdx].sortAscending = def.sortAscending
                    tabs[tIdx].panes[pIdx].groupBy = def.groupBy
                    if applyToActivePane && isActive && settings.hasCustomSortPreference(for: pane.currentURL) {
                        urlsToClear.append(pane.currentURL)
                    }
                }
            }
        }
        if !urlsToClear.isEmpty {
            updateSettings { s in
                for url in urlsToClear {
                    s.clearFolderSortPreference(for: url)
                }
            }
        }
        emit(.layout)
    }

    public func setStatus(
        _ message: String,
        severity: StatusSeverity = .info,
        category: StatusCategory = .general,
        action: StatusAction? = nil,
        announce: Bool = true
    ) {
        statusMessage = message
        statusSeverity = severity
        statusCategory = category
        statusAction = action
        emit(.status)

        guard announce else { return }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let activeSummary = activePane.map {
            PaneItemCountFormatter.format(totalCount: $0.entries.count, selectedEntries: $0.selectedEntries)
        }
        guard
            !AccessibilityAnnouncementService.isRedundantItemCountSummary(
                trimmed,
                severity: severity,
                paneSummaryText: activeSummary
            )
        else {
            return
        }
        announcementService.announceStatus(trimmed, severity: severity)
    }

    public func clearStatusAction() {
        guard statusAction != nil else { return }
        statusAction = nil
        emit(.status)
    }

    // MARK: - 标签页与多窗格管理

    public var activeTab: WindowTab? {
        tabs.first(where: { $0.id == activeTabID })
    }

    public var activeTabIndex: Int? {
        tabs.firstIndex(where: { $0.id == activeTabID })
    }

    public var activePane: PaneState? {
        activeTab?.activePane
    }

    private func makeInitialPane(url: URL, viewMode: ViewMode? = nil) -> PaneState {
        let pref = settings.resolvedSortPreference(for: url)
        return PaneState(
            currentURL: url,
            viewMode: viewMode ?? settings.resolvedViewMode(for: url),
            sortKey: pref.sortKey,
            sortAscending: pref.sortAscending,
            groupBy: pref.groupBy
        )
    }

    @discardableResult
    public func addTab(url: URL? = nil, layout: PaneLayout = .single, activate: Bool = true) -> WindowTab {
        performBatch {
            let defaultURL =
                settings.openHomeOnNewTab
                ? HomeLocationURL.startURL
                : settings.panePath(at: 0, fallback: FileManager.default.homeDirectoryForCurrentUser)
            let targetURL = url ?? defaultURL
            var panes: [PaneState] = []
            for idx in 0..<layout.paneCount {
                let pURL = idx == 0 ? targetURL : settings.panePath(at: idx, fallback: targetURL)
                panes.append(makeInitialPane(url: pURL))
            }
            let tab = WindowTab(layout: layout, panes: panes, activePaneID: panes.first?.id)
            tabs.append(tab)
            if activate {
                activeTabID = tab.id
            }
            emit(.tabs)
            return tab
        }
    }

    public func selectTab(id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        performBatch {
            activeTabID = id
            emit(.tabs)
        }
    }

    public func closeTab(id: UUID, force: Bool = false) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        if tabs[idx].isPinned && !force {
            setStatus("标签页已固定，再次按 ⌘W 或右键取消固定后可关闭", severity: .info)
            return
        }
        performBatch {
            if tabs.count == 1 {
                recordClosedTabSnapshot(tabs[idx])
                // 保留最后一个标签页并回到主目录（重置全部窗格状态）
                let home = FileManager.default.homeDirectoryForCurrentUser
                let pref = settings.resolvedSortPreference(for: home)
                let resolvedMode = settings.resolvedViewMode(for: home)
                updateActiveTab { tab in
                    tab.customTitle = nil
                    tab.isPinned = false
                    for pIdx in tab.panes.indices {
                        let resetTab = PaneTabItem(currentURL: home)
                        tab.panes[pIdx].paneTabs = [resetTab]
                        tab.panes[pIdx].activePaneTabID = resetTab.id
                        tab.panes[pIdx].resetSearchState()
                        tab.panes[pIdx].entries = []
                        tab.panes[pIdx].selection = []
                        tab.panes[pIdx].resolvedSelectedEntries = []
                        tab.panes[pIdx].loadState = .idle
                        tab.panes[pIdx].viewMode = resolvedMode
                        tab.panes[pIdx].sortKey = pref.sortKey
                        tab.panes[pIdx].sortAscending = pref.sortAscending
                        tab.panes[pIdx].groupBy = pref.groupBy
                    }
                }
                return
            }
            let closed = tabs.remove(at: idx)
            recordClosedTabSnapshot(closed)
            if activeTabID == id {
                let nextIdx = min(idx, tabs.count - 1)
                activeTabID = tabs[nextIdx].id
            }
            emit(.tabs)
        }
    }

    private func recordClosedTabSnapshot(_ tab: WindowTab) {
        let copy = clonedTabWithFreshIDs(tab, clearPin: true, preserveHistory: true)
        closedTabHistory.append(.windowTab(copy))
        trimClosedTabHistoryIfNeeded()
    }

    private func recordClosedPaneTabSnapshot(_ item: PaneTabItem, windowTabID: UUID, paneID: UUID, originalIndex: Int) {
        let copy = PaneTabItem(
            id: UUID(),
            currentURL: item.currentURL,
            backStack: item.backStack,
            forwardStack: item.forwardStack,
            customTitle: item.customTitle,
            activeServerID: item.activeServerID,
            remotePath: item.remotePath,
            activeCloudAccountID: item.activeCloudAccountID,
            cloudFolderID: item.cloudFolderID,
            cloudBreadcrumbs: item.cloudBreadcrumbs,
            activeArchiveURL: item.activeArchiveURL,
            archiveInternalPath: item.archiveInternalPath
        )
        closedTabHistory.append(
            .paneTab(
                ClosedPaneTabSnapshot(
                    windowTabID: windowTabID,
                    paneID: paneID,
                    item: copy,
                    originalIndex: originalIndex
                )
            )
        )
        trimClosedTabHistoryIfNeeded()
    }

    private func trimClosedTabHistoryIfNeeded() {
        if closedTabHistory.count > 20 {
            closedTabHistory.removeFirst(closedTabHistory.count - 20)
        }
    }

    private func clonedTabWithFreshIDs(
        _ src: WindowTab,
        clearPin: Bool = false,
        preserveHistory: Bool = false
    ) -> WindowTab {
        var idMap: [UUID: UUID] = [:]
        idMap.reserveCapacity(src.panes.count)
        let copiedPanes = src.panes.map { p -> PaneState in
            let newID = UUID()
            idMap[p.id] = newID
            var paneTabIDMap: [UUID: UUID] = [:]
            let copiedPaneTabs = p.paneTabs.map { item -> PaneTabItem in
                let freshTabID = UUID()
                paneTabIDMap[item.id] = freshTabID
                return PaneTabItem(
                    id: freshTabID,
                    currentURL: item.currentURL,
                    backStack: preserveHistory ? item.backStack : [],
                    forwardStack: preserveHistory ? item.forwardStack : [],
                    customTitle: item.customTitle,
                    tintColor: item.tintColor,
                    activeServerID: item.activeServerID,
                    remotePath: item.remotePath,
                    activeCloudAccountID: item.activeCloudAccountID,
                    cloudFolderID: item.cloudFolderID,
                    cloudBreadcrumbs: item.cloudBreadcrumbs,
                    activeArchiveURL: item.activeArchiveURL,
                    archiveInternalPath: item.archiveInternalPath,
                    isPinned: item.isPinned,
                    isLocked: item.isLocked
                )
            }
            let copiedActivePaneTabID = paneTabIDMap[p.activePaneTabID] ?? copiedPaneTabs.first?.id
            var copy = PaneState(
                id: newID,
                currentURL: p.currentURL,
                viewMode: p.viewMode,
                sortKey: p.sortKey,
                sortAscending: p.sortAscending,
                groupBy: p.groupBy,
                activeServerID: p.activeServerID,
                remotePath: p.remotePath,
                activeCloudAccountID: p.activeCloudAccountID,
                cloudFolderID: p.cloudFolderID,
                cloudBreadcrumbs: p.cloudBreadcrumbs,
                localLoadError: p.localLoadError,
                activeArchiveURL: p.activeArchiveURL,
                archiveInternalPath: p.archiveInternalPath,
                archiveAllEntries: p.archiveAllEntries,
                loadState: p.loadState.sanitizedForCopy,
                paneTabs: copiedPaneTabs,
                activePaneTabID: copiedActivePaneTabID
            )
            copy.searchScope = p.searchScope
            return copy
        }
        let copiedTree = src.customSplitTree?.remappingPaneIDs(idMap)
        let copiedActivePaneID = idMap[src.activePaneID] ?? copiedPanes.first?.id
        return WindowTab(
            customTitle: src.customTitle,
            tintColor: src.tintColor,
            isPinned: clearPin ? false : src.isPinned,
            layout: src.layout,
            panes: copiedPanes,
            activePaneID: copiedActivePaneID,
            syncBrowsing: src.syncBrowsing,
            customSplitTree: copiedTree
        )
    }

    @discardableResult
    public func reopenLastClosedTab() -> WindowTab? {
        guard let entry = closedTabHistory.popLast() else { return nil }
        return performBatch {
            switch entry {
            case .windowTab(let restored):
                tabs.append(restored)
                activeTabID = restored.id
                emit(.tabs)
                return restored
            case .paneTab(let snapshot):
                var targetTIdx: Int?
                var targetPIdx: Int?
                var matchedOriginalPane = false

                if let preferredTIdx = tabs.firstIndex(where: { $0.id == snapshot.windowTabID }),
                    let pIdx = tabs[preferredTIdx].panes.firstIndex(where: { $0.id == snapshot.paneID })
                {
                    targetTIdx = preferredTIdx
                    targetPIdx = pIdx
                    matchedOriginalPane = true
                } else {
                    for tIdx in tabs.indices {
                        if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == snapshot.paneID }) {
                            targetTIdx = tIdx
                            targetPIdx = pIdx
                            matchedOriginalPane = true
                            break
                        }
                    }
                }

                if targetTIdx == nil || targetPIdx == nil {
                    if let activeTIdx = activeTabIndex {
                        targetTIdx = activeTIdx
                        targetPIdx =
                            tabs[activeTIdx].panes.firstIndex(where: { $0.id == tabs[activeTIdx].activePaneID })
                            ?? (tabs[activeTIdx].panes.isEmpty ? nil : 0)
                    } else if !tabs.isEmpty {
                        targetTIdx = 0
                        targetPIdx = tabs[0].panes.isEmpty ? nil : 0
                    }
                }

                guard let tIdx = targetTIdx, let pIdx = targetPIdx else {
                    let pane = PaneState(
                        currentURL: snapshot.item.currentURL,
                        activeServerID: snapshot.item.activeServerID,
                        remotePath: snapshot.item.remotePath,
                        activeCloudAccountID: snapshot.item.activeCloudAccountID,
                        cloudFolderID: snapshot.item.cloudFolderID,
                        cloudBreadcrumbs: snapshot.item.cloudBreadcrumbs,
                        activeArchiveURL: snapshot.item.activeArchiveURL,
                        archiveInternalPath: snapshot.item.archiveInternalPath,
                        paneTabs: [snapshot.item],
                        activePaneTabID: snapshot.item.id
                    )
                    let tab = WindowTab(panes: [pane], activePaneID: pane.id)
                    tabs.append(tab)
                    activeTabID = tab.id
                    emit(.tabs)
                    return tab
                }

                let insertionIndex =
                    matchedOriginalPane
                    ? min(max(0, snapshot.originalIndex), tabs[tIdx].panes[pIdx].paneTabs.count)
                    : tabs[tIdx].panes[pIdx].paneTabs.count
                tabs[tIdx].panes[pIdx].paneTabs.insert(snapshot.item, at: insertionIndex)
                tabs[tIdx].panes[pIdx].activePaneTabID = snapshot.item.id
                tabs[tIdx].panes[pIdx].resetSearchState()
                tabs[tIdx].panes[pIdx].entries = []
                tabs[tIdx].panes[pIdx].selection = []
                tabs[tIdx].panes[pIdx].resolvedSelectedEntries = []
                tabs[tIdx].panes[pIdx].loadState = .idle
                tabs[tIdx].activePaneID = tabs[tIdx].panes[pIdx].id
                activeTabID = tabs[tIdx].id
                let updated = tabs[tIdx].panes[pIdx]
                if updated.activeServerID == nil && updated.activeCloudAccountID == nil && updated.currentURL.isFileURL {
                    settings.setPanePath(updated.currentURL.path, at: pIdx)
                    sharedParent?.settings.setPanePath(updated.currentURL.path, at: pIdx)
                }
                emit(.tabs)
                return tabs[tIdx]
            }
        }
    }

    public func selectNextTab() {
        guard tabs.count > 1,
            let curID = activeTabID,
            let idx = tabs.firstIndex(where: { $0.id == curID })
        else { return }
        performBatch {
            let nextIdx = (idx + 1) % tabs.count
            activeTabID = tabs[nextIdx].id
            emit(.tabs)
        }
    }

    public func selectPreviousTab() {
        guard tabs.count > 1,
            let curID = activeTabID,
            let idx = tabs.firstIndex(where: { $0.id == curID })
        else { return }
        performBatch {
            let prevIdx = (idx - 1 + tabs.count) % tabs.count
            activeTabID = tabs[prevIdx].id
            emit(.tabs)
        }
    }

    public func duplicateTab(id: UUID) {
        guard let src = tabs.first(where: { $0.id == id }) else { return }
        performBatch {
            let dup = clonedTabWithFreshIDs(src, clearPin: true, preserveHistory: false)
            tabs.append(dup)
            activeTabID = dup.id
            emit(.tabs)
        }
    }

    public func togglePinTab(id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[idx].isPinned.toggle()
        emit(.tabs)
    }

    public func closeOtherTabs(keeping id: UUID) {
        performBatch {
            var kept: [WindowTab] = []
            var removed: [WindowTab] = []
            for tab in tabs {
                if tab.id == id || tab.isPinned {
                    kept.append(tab)
                } else {
                    removed.append(tab)
                }
            }
            tabs = kept
            for tab in removed {
                recordClosedTabSnapshot(tab)
            }
            if !tabs.contains(where: { $0.id == activeTabID }) {
                activeTabID = tabs.first?.id
            }
            emit(.tabs)
        }
    }

    public func closeTabsToRight(of id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        performBatch {
            var kept: [WindowTab] = []
            var removed: [WindowTab] = []
            for (i, t) in tabs.enumerated() {
                if i <= idx || t.isPinned {
                    kept.append(t)
                } else {
                    removed.append(t)
                }
            }
            tabs = kept
            for tab in removed {
                recordClosedTabSnapshot(tab)
            }
            if !tabs.contains(where: { $0.id == activeTabID }) {
                activeTabID = tabs.last?.id
            }
            emit(.tabs)
        }
    }

    public func moveTab(from sourceIndex: Int, to destinationIndex: Int) {
        guard tabs.indices.contains(sourceIndex),
            tabs.indices.contains(destinationIndex),
            sourceIndex != destinationIndex
        else {
            return
        }
        guard let allowedRange = TabBarView.allowedMoveRange(forIndex: sourceIndex, in: tabs),
            allowedRange.contains(destinationIndex)
        else {
            return
        }
        let item = tabs.remove(at: sourceIndex)
        tabs.insert(item, at: destinationIndex)
        emit(.tabs)
    }

    public func updateActiveTab(_ mutate: (inout WindowTab) -> Void) {
        guard let idx = activeTabIndex else { return }
        mutate(&tabs[idx])
        emit(.tabs)
    }

    public func updatePane(id paneID: UUID, _ mutate: (inout PaneState) -> Void) {
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == paneID }) {
                mutate(&tabs[tIdx].panes[pIdx])
                let updated = tabs[tIdx].panes[pIdx]
                if updated.activeServerID == nil && updated.activeCloudAccountID == nil && updated.currentURL.isFileURL {
                    settings.setPanePath(updated.currentURL.path, at: pIdx)
                    sharedParent?.settings.setPanePath(updated.currentURL.path, at: pIdx)
                }
                return
            }
        }
    }

    public func setActivePane(id paneID: UUID) {
        guard let tIdx = activeTabIndex,
            tabs[tIdx].visiblePanes.contains(where: { $0.id == paneID })
                || tabs[tIdx].panes.contains(where: { $0.id == paneID })
        else { return }
        if tabs[tIdx].activePaneID == paneID { return }
        tabs[tIdx].activePaneID = paneID
        emit(.activeTab)
    }

    // MARK: - 窗格内独立标签页（Per-Pane Tabs）

    @discardableResult
    public func addPaneTab(inPane paneID: UUID, url: URL? = nil, activate: Bool = true) -> PaneTabItem? {
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == paneID }) {
                let sourcePane = tabs[tIdx].panes[pIdx]
                let targetURL = url ?? (settings.openHomeOnNewTab ? HomeLocationURL.startURL : sourcePane.currentURL)
                let newItem: PaneTabItem
                if let url {
                    newItem = PaneTabItem(currentURL: url)
                } else if settings.openHomeOnNewTab {
                    newItem = PaneTabItem(currentURL: HomeLocationURL.startURL)
                } else {
                    newItem = PaneTabItem(
                        currentURL: targetURL,
                        activeServerID: sourcePane.activeServerID,
                        remotePath: sourcePane.remotePath,
                        activeCloudAccountID: sourcePane.activeCloudAccountID,
                        cloudFolderID: sourcePane.cloudFolderID,
                        cloudBreadcrumbs: sourcePane.cloudBreadcrumbs,
                        activeArchiveURL: sourcePane.activeArchiveURL,
                        archiveInternalPath: sourcePane.archiveInternalPath
                    )
                }
                tabs[tIdx].panes[pIdx].paneTabs.append(newItem)
                if activate {
                    tabs[tIdx].panes[pIdx].activePaneTabID = newItem.id
                    tabs[tIdx].panes[pIdx].resetSearchState()
                    tabs[tIdx].panes[pIdx].entries = []
                    tabs[tIdx].panes[pIdx].selection = []
                    tabs[tIdx].panes[pIdx].resolvedSelectedEntries = []
                    tabs[tIdx].panes[pIdx].loadState = .idle
                }
                emit(.tabs)
                return newItem
            }
        }
        return nil
    }

    @discardableResult
    public func selectPaneTab(id paneTabID: UUID, inPane paneID: UUID) -> Bool {
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == paneID }) {
                guard tabs[tIdx].panes[pIdx].paneTabs.contains(where: { $0.id == paneTabID }) else {
                    return false
                }
                if tabs[tIdx].panes[pIdx].activePaneTabID == paneTabID {
                    return false
                }
                tabs[tIdx].panes[pIdx].activePaneTabID = paneTabID
                tabs[tIdx].panes[pIdx].resetSearchState()
                tabs[tIdx].panes[pIdx].entries = []
                tabs[tIdx].panes[pIdx].selection = []
                tabs[tIdx].panes[pIdx].resolvedSelectedEntries = []
                tabs[tIdx].panes[pIdx].loadState = .idle
                let updated = tabs[tIdx].panes[pIdx]
                if updated.activeServerID == nil && updated.activeCloudAccountID == nil && updated.currentURL.isFileURL {
                    settings.setPanePath(updated.currentURL.path, at: pIdx)
                    sharedParent?.settings.setPanePath(updated.currentURL.path, at: pIdx)
                }
                emit(.tabs)
                return true
            }
        }
        return false
    }

    @discardableResult
    public func closePaneTab(id paneTabID: UUID, inPane paneID: UUID) -> Bool {
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == paneID }) {
                guard tabs[tIdx].panes[pIdx].paneTabs.count > 1,
                    let itemIdx = tabs[tIdx].panes[pIdx].paneTabs.firstIndex(where: { $0.id == paneTabID }),
                    !tabs[tIdx].panes[pIdx].paneTabs[itemIdx].isProtected
                else {
                    return false
                }
                let wasActive = tabs[tIdx].panes[pIdx].activePaneTabID == paneTabID
                let removed = tabs[tIdx].panes[pIdx].paneTabs.remove(at: itemIdx)
                recordClosedPaneTabSnapshot(removed, windowTabID: tabs[tIdx].id, paneID: paneID, originalIndex: itemIdx)
                if wasActive {
                    let nextIdx = min(itemIdx, tabs[tIdx].panes[pIdx].paneTabs.count - 1)
                    tabs[tIdx].panes[pIdx].activePaneTabID = tabs[tIdx].panes[pIdx].paneTabs[nextIdx].id
                    tabs[tIdx].panes[pIdx].resetSearchState()
                    tabs[tIdx].panes[pIdx].entries = []
                    tabs[tIdx].panes[pIdx].selection = []
                    tabs[tIdx].panes[pIdx].resolvedSelectedEntries = []
                    tabs[tIdx].panes[pIdx].loadState = .idle
                }
                emit(.tabs)
                return true
            }
        }
        return false
    }

    @discardableResult
    public func closeOtherPaneTabs(keeping paneTabID: UUID, inPane paneID: UUID) -> Bool {
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == paneID }) {
                let existing = tabs[tIdx].panes[pIdx].paneTabs
                guard existing.count > 1,
                    existing.contains(where: { $0.id == paneTabID })
                else {
                    return false
                }
                var kept: [PaneTabItem] = []
                var removed: [(index: Int, item: PaneTabItem)] = []
                for (i, item) in existing.enumerated() {
                    if item.id == paneTabID || item.isProtected {
                        kept.append(item)
                    } else {
                        removed.append((i, item))
                    }
                }
                guard !removed.isEmpty else { return false }
                let windowTabID = tabs[tIdx].id
                for entry in removed {
                    recordClosedPaneTabSnapshot(entry.item, windowTabID: windowTabID, paneID: paneID, originalIndex: entry.index)
                }
                let oldActiveID = tabs[tIdx].panes[pIdx].activePaneTabID
                tabs[tIdx].panes[pIdx].paneTabs = kept
                let nextActiveID = kept.contains(where: { $0.id == oldActiveID }) ? oldActiveID : paneTabID
                let changedActive = nextActiveID != oldActiveID
                tabs[tIdx].panes[pIdx].activePaneTabID = nextActiveID
                if changedActive {
                    tabs[tIdx].panes[pIdx].resetSearchState()
                    tabs[tIdx].panes[pIdx].entries = []
                    tabs[tIdx].panes[pIdx].selection = []
                    tabs[tIdx].panes[pIdx].resolvedSelectedEntries = []
                    tabs[tIdx].panes[pIdx].loadState = .idle
                }
                emit(.tabs)
                return true
            }
        }
        return false
    }

    @discardableResult
    public func closePaneTabsToRight(of paneTabID: UUID, inPane paneID: UUID) -> Bool {
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == paneID }) {
                let existing = tabs[tIdx].panes[pIdx].paneTabs
                guard let idx = existing.firstIndex(where: { $0.id == paneTabID }) else {
                    return false
                }
                var kept: [PaneTabItem] = []
                var removed: [(index: Int, item: PaneTabItem)] = []
                for (i, item) in existing.enumerated() {
                    if i <= idx || item.isProtected {
                        kept.append(item)
                    } else {
                        removed.append((i, item))
                    }
                }
                guard !removed.isEmpty else { return false }
                let windowTabID = tabs[tIdx].id
                for entry in removed {
                    recordClosedPaneTabSnapshot(entry.item, windowTabID: windowTabID, paneID: paneID, originalIndex: entry.index)
                }
                let oldActiveID = tabs[tIdx].panes[pIdx].activePaneTabID
                tabs[tIdx].panes[pIdx].paneTabs = kept
                let nextActiveID = kept.contains(where: { $0.id == oldActiveID }) ? oldActiveID : (kept.last?.id ?? paneTabID)
                let changedActive = nextActiveID != oldActiveID
                tabs[tIdx].panes[pIdx].activePaneTabID = nextActiveID
                if changedActive {
                    tabs[tIdx].panes[pIdx].resetSearchState()
                    tabs[tIdx].panes[pIdx].entries = []
                    tabs[tIdx].panes[pIdx].selection = []
                    tabs[tIdx].panes[pIdx].resolvedSelectedEntries = []
                    tabs[tIdx].panes[pIdx].loadState = .idle
                }
                emit(.tabs)
                return true
            }
        }
        return false
    }

    @discardableResult
    public func togglePinPaneTab(id paneTabID: UUID, inPane paneID: UUID) -> Bool {
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == paneID }) {
                guard let itemIdx = tabs[tIdx].panes[pIdx].paneTabs.firstIndex(where: { $0.id == paneTabID }) else {
                    return false
                }
                var item = tabs[tIdx].panes[pIdx].paneTabs.remove(at: itemIdx)
                item.isPinned.toggle()
                let pinnedCount = tabs[tIdx].panes[pIdx].paneTabs.prefix(while: \.isPinned).count
                tabs[tIdx].panes[pIdx].paneTabs.insert(item, at: pinnedCount)
                emit(.tabs)
                return true
            }
        }
        return false
    }

    @discardableResult
    public func toggleLockPaneTab(id paneTabID: UUID, inPane paneID: UUID) -> Bool {
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == paneID }) {
                guard let itemIdx = tabs[tIdx].panes[pIdx].paneTabs.firstIndex(where: { $0.id == paneTabID }) else {
                    return false
                }
                tabs[tIdx].panes[pIdx].paneTabs[itemIdx].isLocked.toggle()
                emit(.tabs)
                return true
            }
        }
        return false
    }

    @discardableResult
    public func duplicatePaneTab(id paneTabID: UUID, inPane paneID: UUID, activate: Bool = true) -> PaneTabItem? {
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == paneID }) {
                guard let itemIdx = tabs[tIdx].panes[pIdx].paneTabs.firstIndex(where: { $0.id == paneTabID }) else {
                    return nil
                }
                let src = tabs[tIdx].panes[pIdx].paneTabs[itemIdx]
                let dup = PaneTabItem(
                    currentURL: src.currentURL,
                    backStack: [],
                    forwardStack: [],
                    customTitle: src.customTitle,
                    activeServerID: src.activeServerID,
                    remotePath: src.remotePath,
                    activeCloudAccountID: src.activeCloudAccountID,
                    cloudFolderID: src.cloudFolderID,
                    cloudBreadcrumbs: src.cloudBreadcrumbs,
                    activeArchiveURL: src.activeArchiveURL,
                    archiveInternalPath: src.archiveInternalPath,
                    isPinned: false,
                    isLocked: false
                )
                let pinnedCount = tabs[tIdx].panes[pIdx].paneTabs.prefix(while: \.isPinned).count
                let insertIdx = min(max(itemIdx + 1, pinnedCount), tabs[tIdx].panes[pIdx].paneTabs.count)
                tabs[tIdx].panes[pIdx].paneTabs.insert(dup, at: insertIdx)
                if activate {
                    tabs[tIdx].panes[pIdx].activePaneTabID = dup.id
                    tabs[tIdx].panes[pIdx].resetSearchState()
                    tabs[tIdx].panes[pIdx].entries = []
                    tabs[tIdx].panes[pIdx].selection = []
                    tabs[tIdx].panes[pIdx].resolvedSelectedEntries = []
                    tabs[tIdx].panes[pIdx].loadState = .idle
                }
                emit(.tabs)
                return dup
            }
        }
        return nil
    }

    @discardableResult
    public func movePaneTab(from sourceIndex: Int, to destinationIndex: Int, inPane paneID: UUID) -> Bool {
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == paneID }) {
                let paneTabs = tabs[tIdx].panes[pIdx].paneTabs
                let count = paneTabs.count
                guard sourceIndex != destinationIndex,
                    sourceIndex >= 0, sourceIndex < count,
                    destinationIndex >= 0, destinationIndex < count,
                    let allowedRange = PaneTabStripView.allowedMoveRange(forIndex: sourceIndex, in: paneTabs),
                    allowedRange.contains(destinationIndex)
                else {
                    return false
                }
                let moved = tabs[tIdx].panes[pIdx].paneTabs.remove(at: sourceIndex)
                tabs[tIdx].panes[pIdx].paneTabs.insert(moved, at: destinationIndex)
                emit(.tabs)
                return true
            }
        }
        return false
    }

    @discardableResult
    public func selectNextPaneTab(inPane paneID: UUID? = nil) -> Bool {
        cyclePaneTab(inPane: paneID, step: 1)
    }

    @discardableResult
    public func selectPreviousPaneTab(inPane paneID: UUID? = nil) -> Bool {
        cyclePaneTab(inPane: paneID, step: -1)
    }

    private func cyclePaneTab(inPane paneID: UUID?, step: Int) -> Bool {
        guard let targetPaneID = paneID ?? activePane?.id else { return false }
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == targetPaneID }) {
                let paneTabs = tabs[tIdx].panes[pIdx].paneTabs
                guard paneTabs.count > 1 else { return false }
                let curIdx = paneTabs.firstIndex(where: { $0.id == tabs[tIdx].panes[pIdx].activePaneTabID }) ?? 0
                let nextIdx = (curIdx + step + paneTabs.count) % paneTabs.count
                return selectPaneTab(id: paneTabs[nextIdx].id, inPane: targetPaneID)
            }
        }
        return false
    }

    public func renameTab(id: UUID, title: String?) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let normalized = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved: String? = (normalized?.isEmpty == false) ? normalized : nil
        guard tabs[idx].customTitle != resolved else { return }
        tabs[idx].customTitle = resolved
        emit(.tabs)
    }

    public func setTabTint(id: UUID, tintColor: TabTintColor?) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        guard tabs[idx].tintColor != tintColor else { return }
        tabs[idx].tintColor = tintColor
        emit(.tabs)
    }

    @discardableResult
    public func renamePaneTab(id paneTabID: UUID, inPane paneID: UUID, title: String?) -> Bool {
        let normalized = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved: String? = (normalized?.isEmpty == false) ? normalized : nil
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == paneID }),
                let itemIdx = tabs[tIdx].panes[pIdx].paneTabs.firstIndex(where: { $0.id == paneTabID })
            {
                guard tabs[tIdx].panes[pIdx].paneTabs[itemIdx].customTitle != resolved else { return true }
                tabs[tIdx].panes[pIdx].paneTabs[itemIdx].customTitle = resolved
                emit(.tabs)
                return true
            }
        }
        return false
    }

    @discardableResult
    public func setPaneTabTint(id paneTabID: UUID, inPane paneID: UUID, tintColor: TabTintColor?) -> Bool {
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == paneID }),
                let itemIdx = tabs[tIdx].panes[pIdx].paneTabs.firstIndex(where: { $0.id == paneTabID })
            {
                guard tabs[tIdx].panes[pIdx].paneTabs[itemIdx].tintColor != tintColor else { return true }
                tabs[tIdx].panes[pIdx].paneTabs[itemIdx].tintColor = tintColor
                emit(.tabs)
                return true
            }
        }
        return false
    }

    @discardableResult
    public func transferPaneTab(
        id paneTabID: UUID,
        fromPane sourcePaneID: UUID,
        toPane targetPaneID: UUID,
        at insertionIndex: Int? = nil,
        activate: Bool = true
    ) -> Bool {
        if sourcePaneID == targetPaneID {
            for tIdx in tabs.indices {
                if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == sourcePaneID }) {
                    guard let fromIdx = tabs[tIdx].panes[pIdx].paneTabs.firstIndex(where: { $0.id == paneTabID }) else {
                        return false
                    }
                    let rawTarget = insertionIndex ?? (tabs[tIdx].panes[pIdx].paneTabs.count - 1)
                    let adjusted = rawTarget > fromIdx ? rawTarget - 1 : rawTarget
                    let clamped = min(max(0, adjusted), max(0, tabs[tIdx].panes[pIdx].paneTabs.count - 1))
                    return movePaneTab(from: fromIdx, to: clamped, inPane: sourcePaneID)
                }
            }
            return false
        }

        return performBatch {
            guard findPaneLocation(paneID: targetPaneID) != nil,
                let extracted = extractPaneTab(id: paneTabID, fromPane: sourcePaneID, allowClosingPane: true)
            else {
                return false
            }
            return insertPaneTab(extracted.tab, intoPane: targetPaneID, at: insertionIndex, activate: activate)
        }
    }

    @discardableResult
    public func extractPaneTab(
        id paneTabID: UUID,
        fromPane paneID: UUID,
        allowClosingPane: Bool = true
    ) -> (tab: PaneTabItem, viewMode: ViewMode)? {
        guard let loc = findPaneLocation(paneID: paneID) else { return nil }
        let tIdx = loc.tabIndex
        let pIdx = loc.paneIndex
        guard let itemIdx = tabs[tIdx].panes[pIdx].paneTabs.firstIndex(where: { $0.id == paneTabID }) else {
            return nil
        }
        let item = tabs[tIdx].panes[pIdx].paneTabs[itemIdx]
        let viewMode = tabs[tIdx].panes[pIdx].viewMode

        if tabs[tIdx].panes[pIdx].paneTabs.count > 1 {
            return performBatch {
                let wasActive = tabs[tIdx].panes[pIdx].activePaneTabID == paneTabID
                tabs[tIdx].panes[pIdx].paneTabs.remove(at: itemIdx)
                if wasActive {
                    let nextIdx = min(itemIdx, tabs[tIdx].panes[pIdx].paneTabs.count - 1)
                    tabs[tIdx].panes[pIdx].activePaneTabID = tabs[tIdx].panes[pIdx].paneTabs[nextIdx].id
                    tabs[tIdx].panes[pIdx].resetSearchState()
                    tabs[tIdx].panes[pIdx].entries = []
                    tabs[tIdx].panes[pIdx].selection = []
                    tabs[tIdx].panes[pIdx].resolvedSelectedEntries = []
                    tabs[tIdx].panes[pIdx].loadState = .idle
                }
                emit(.tabs)
                return (item, viewMode)
            }
        }

        guard allowClosingPane else { return nil }
        let sourceWindowTabID = tabs[tIdx].id
        if tabs[tIdx].visiblePaneCount > 1 {
            guard closePane(id: paneID, inTab: sourceWindowTabID) else { return nil }
            return (item, viewMode)
        }
        if tabs.count > 1 {
            guard extractTab(id: sourceWindowTabID) != nil else { return nil }
            return (item, viewMode)
        }
        return nil
    }

    @discardableResult
    public func insertPaneTab(
        _ item: PaneTabItem,
        intoPane targetPaneID: UUID,
        at insertionIndex: Int? = nil,
        activate: Bool = true
    ) -> Bool {
        guard let loc = findPaneLocation(paneID: targetPaneID) else { return false }
        let tIdx = loc.tabIndex
        let pIdx = loc.paneIndex
        return performBatch {
            var normalized = item
            if tabs[tIdx].panes[pIdx].paneTabs.contains(where: { $0.id == normalized.id }) {
                normalized = PaneTabItem(
                    currentURL: item.currentURL,
                    backStack: item.backStack,
                    forwardStack: item.forwardStack,
                    customTitle: item.customTitle,
                    tintColor: item.tintColor,
                    activeServerID: item.activeServerID,
                    remotePath: item.remotePath,
                    activeCloudAccountID: item.activeCloudAccountID,
                    cloudFolderID: item.cloudFolderID,
                    cloudBreadcrumbs: item.cloudBreadcrumbs,
                    activeArchiveURL: item.activeArchiveURL,
                    archiveInternalPath: item.archiveInternalPath,
                    isPinned: item.isPinned,
                    isLocked: item.isLocked
                )
            }
            let pinnedCount = tabs[tIdx].panes[pIdx].paneTabs.prefix(while: \.isPinned).count
            let minIdx = normalized.isPinned ? 0 : pinnedCount
            let maxIdx = normalized.isPinned ? pinnedCount : tabs[tIdx].panes[pIdx].paneTabs.count
            let targetIndex: Int
            if let insertionIndex {
                targetIndex = min(max(insertionIndex, minIdx), max(minIdx, maxIdx))
            } else {
                targetIndex = maxIdx
            }
            tabs[tIdx].panes[pIdx].paneTabs.insert(normalized, at: targetIndex)
            if activate {
                tabs[tIdx].panes[pIdx].activePaneTabID = normalized.id
                tabs[tIdx].panes[pIdx].resetSearchState()
                tabs[tIdx].panes[pIdx].entries = []
                tabs[tIdx].panes[pIdx].selection = []
                tabs[tIdx].panes[pIdx].resolvedSelectedEntries = []
                tabs[tIdx].panes[pIdx].loadState = .idle
                let updated = tabs[tIdx].panes[pIdx]
                if updated.activeServerID == nil && updated.activeCloudAccountID == nil && updated.currentURL.isFileURL {
                    settings.setPanePath(updated.currentURL.path, at: pIdx)
                    sharedParent?.settings.setPanePath(updated.currentURL.path, at: pIdx)
                }
            }
            emit(.tabs)
            return true
        }
    }

    public func makeWindowTab(from paneTab: PaneTabItem, viewMode: ViewMode? = nil) -> WindowTab {
        var pane = PaneState(
            currentURL: paneTab.currentURL,
            viewMode: viewMode ?? settings.defaultViewMode,
            paneTabs: [paneTab],
            activePaneTabID: paneTab.id
        )
        pane.loadState = .idle
        return WindowTab(
            customTitle: paneTab.customTitle,
            tintColor: paneTab.tintColor,
            isPinned: false,
            layout: .single,
            panes: [pane],
            activePaneID: pane.id
        )
    }

    private func findPaneLocation(paneID: UUID) -> (tabIndex: Int, paneIndex: Int)? {
        for tIdx in tabs.indices {
            if let pIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == paneID }) {
                return (tIdx, pIdx)
            }
        }
        return nil
    }

    /// 切换多窗格布局：保留已有各格的独立目录路径，新增格位从记住的 lastPanePaths 初始化！
    public func setActiveTabLayout(_ layout: PaneLayout) {
        guard let tIdx = activeTabIndex else { return }
        var tab = tabs[tIdx]
        tab.layout = layout
        tab.customSplitTree = nil
        let needed = layout.paneCount
        let fallback = tab.activePane?.currentURL ?? FileManager.default.homeDirectoryForCurrentUser

        while tab.panes.count < needed {
            let paneIdx = tab.panes.count
            let initialURL = settings.panePath(at: paneIdx, fallback: fallback)
            tab.panes.append(makeInitialPane(url: initialURL))
        }
        if !tab.panes.prefix(needed).contains(where: { $0.id == tab.activePaneID }) {
            tab.activePaneID = tab.panes[0].id
        }
        tabs[tIdx] = tab
        emit(.layout)
    }

    public func toggleSyncBrowsing() {
        guard let tIdx = activeTabIndex else { return }
        tabs[tIdx].syncBrowsing.toggle()
        let on = tabs[tIdx].syncBrowsing
        if on {
            var anchors: [UUID: SyncBrowseAnchor] = [:]
            for pane in tabs[tIdx].visiblePanes {
                if let anchor = SyncBrowseAnchor.from(pane: pane) {
                    anchors[pane.id] = anchor
                }
            }
            tabs[tIdx].syncBrowseAnchors = anchors
        } else {
            tabs[tIdx].syncBrowseAnchors.removeAll()
        }
        setStatus(on ? "已开启双窗格同步浏览" : "已关闭同步浏览", severity: .info)
        emit(.layout)
    }

    public func recordSyncBrowseAnchor(_ anchor: SyncBrowseAnchor, forPane paneID: UUID) {
        guard let tIdx = activeTabIndex else { return }
        tabs[tIdx].syncBrowseAnchors[paneID] = anchor
    }

    public func cycleActivePane(reverse: Bool = false) {
        guard let tIdx = activeTabIndex else { return }
        let visible = tabs[tIdx].visiblePanes
        let count = visible.count
        guard count > 1 else { return }
        let currentIdx = visible.firstIndex(where: { $0.id == tabs[tIdx].activePaneID }) ?? 0
        let nextIdx = reverse ? (currentIdx - 1 + count) % count : (currentIdx + 1) % count
        tabs[tIdx].activePaneID = visible[nextIdx].id
        emit(.activeTab)
    }

    public func swapFirstTwoPanes() {
        guard let tIdx = activeTabIndex else { return }
        let visible = tabs[tIdx].visiblePanes
        guard visible.count >= 2,
            let firstIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == visible[0].id }),
            let secondIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == visible[1].id })
        else { return }
        var a = tabs[tIdx].panes[firstIdx]
        var b = tabs[tIdx].panes[secondIdx]
        swap(&a.paneTabs, &b.paneTabs)
        swap(&a.activePaneTabID, &b.activePaneTabID)
        swap(&a.sortKey, &b.sortKey)
        swap(&a.sortAscending, &b.sortAscending)
        swap(&a.groupBy, &b.groupBy)
        swap(&a.entries, &b.entries)
        swap(&a.selection, &b.selection)
        swap(&a.loadState, &b.loadState)
        tabs[tIdx].panes[firstIdx] = a
        tabs[tIdx].panes[secondIdx] = b
        if tabs[tIdx].syncBrowsing {
            let anchorA = tabs[tIdx].syncBrowseAnchors[a.id]
            let anchorB = tabs[tIdx].syncBrowseAnchors[b.id]
            tabs[tIdx].syncBrowseAnchors[a.id] = anchorB
            tabs[tIdx].syncBrowseAnchors[b.id] = anchorA
        }
        updateSettings { s in
            if a.currentURL.isFileURL && a.activeServerID == nil && a.activeCloudAccountID == nil {
                s.setPanePath(a.currentURL.path, at: firstIdx)
            }
            if b.currentURL.isFileURL && b.activeServerID == nil && b.activeCloudAccountID == nil {
                s.setPanePath(b.currentURL.path, at: secondIdx)
            }
        }
        setStatus("已交换双窗格目录", severity: .info)
        emit(.layout)
    }

    public func syncActiveFolderToOtherPane() {
        guard let tIdx = activeTabIndex else { return }
        let visible = tabs[tIdx].visiblePanes
        let count = visible.count
        guard count >= 2 else { return }
        let curVisIdx = visible.firstIndex(where: { $0.id == tabs[tIdx].activePaneID }) ?? 0
        let targetVisIdx = (curVisIdx + 1) % count
        guard let sourcePaneIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == visible[curVisIdx].id }),
            let targetPaneIdx = tabs[tIdx].panes.firstIndex(where: { $0.id == visible[targetVisIdx].id })
        else { return }
        let sourcePane = tabs[tIdx].panes[sourcePaneIdx]
        tabs[tIdx].panes[targetPaneIdx].currentURL = sourcePane.currentURL
        tabs[tIdx].panes[targetPaneIdx].activeServerID = sourcePane.activeServerID
        tabs[tIdx].panes[targetPaneIdx].remotePath = sourcePane.remotePath
        tabs[tIdx].panes[targetPaneIdx].activeCloudAccountID = sourcePane.activeCloudAccountID
        tabs[tIdx].panes[targetPaneIdx].cloudFolderID = sourcePane.cloudFolderID
        tabs[tIdx].panes[targetPaneIdx].cloudBreadcrumbs = sourcePane.cloudBreadcrumbs
        tabs[tIdx].panes[targetPaneIdx].localLoadError = sourcePane.localLoadError
        tabs[tIdx].panes[targetPaneIdx].loadState = sourcePane.loadState.sanitizedForCopy
        tabs[tIdx].panes[targetPaneIdx].selection = []
        if sourcePane.currentURL.isFileURL && sourcePane.activeServerID == nil && sourcePane.activeCloudAccountID == nil {
            updateSettings { s in
                s.setPanePath(sourcePane.currentURL.path, at: targetPaneIdx)
            }
        }
        setStatus("已将目录同步至下一窗格", severity: .info)
        emit(.layout)
    }

    @discardableResult
    public func extractTab(id: UUID) -> WindowTab? {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return nil }
        return performBatch {
            let extracted = tabs.remove(at: idx)
            if activeTabID == id {
                if tabs.isEmpty {
                    activeTabID = nil
                } else {
                    let nextIdx = min(idx, tabs.count - 1)
                    activeTabID = tabs[nextIdx].id
                }
            }
            emit(.tabs)
            return extracted
        }
    }

    public func insertTab(_ tab: WindowTab, at index: Int? = nil, activate: Bool = true) {
        performBatch {
            var normalized = tab
            if tabs.contains(where: { $0.id == normalized.id }) {
                normalized = clonedTabWithFreshIDs(normalized, clearPin: !normalized.isPinned, preserveHistory: true)
            }
            let pinnedCount = tabs.prefix(while: \.isPinned).count
            let insertionIndex: Int
            if let index {
                let minIdx = normalized.isPinned ? 0 : pinnedCount
                let maxIdx = normalized.isPinned ? pinnedCount : tabs.count
                insertionIndex = min(max(index, minIdx), max(minIdx, maxIdx))
            } else {
                insertionIndex = normalized.isPinned ? pinnedCount : tabs.count
            }
            tabs.insert(normalized, at: insertionIndex)
            if activate || activeTabID == nil {
                activeTabID = normalized.id
            }
            emit(.tabs)
        }
    }

    @discardableResult
    public func combineTab(
        sourceTabID: UUID,
        into targetTabID: UUID,
        targetPaneID: UUID? = nil,
        edge: PaneDropEdge,
        wrapRoot: Bool = false
    ) -> Bool {
        guard sourceTabID != targetTabID,
            let sourceIdx = tabs.firstIndex(where: { $0.id == sourceTabID }),
            let targetIdx = tabs.firstIndex(where: { $0.id == targetTabID })
        else { return false }
        let sourceTab = tabs[sourceIdx]
        guard
            let updatedTarget = performCombine(
                sourceTab: sourceTab,
                intoTargetIndex: targetIdx,
                targetPaneID: targetPaneID,
                edge: edge,
                wrapRoot: wrapRoot
            )
        else {
            return false
        }
        return performBatch {
            tabs[targetIdx] = updatedTarget
            tabs.remove(at: sourceIdx)
            activeTabID = updatedTarget.id
            emit(.tabs)
            emit(.layout)
            return true
        }
    }

    @discardableResult
    public func combineExternalTab(
        _ sourceTab: WindowTab,
        into targetTabID: UUID,
        targetPaneID: UUID? = nil,
        edge: PaneDropEdge,
        wrapRoot: Bool = false
    ) -> Bool {
        guard let targetIdx = tabs.firstIndex(where: { $0.id == targetTabID }) else { return false }
        guard
            let updatedTarget = performCombine(
                sourceTab: sourceTab,
                intoTargetIndex: targetIdx,
                targetPaneID: targetPaneID,
                edge: edge,
                wrapRoot: wrapRoot
            )
        else {
            return false
        }
        return performBatch {
            tabs[targetIdx] = updatedTarget
            activeTabID = updatedTarget.id
            emit(.tabs)
            emit(.layout)
            return true
        }
    }

    @discardableResult
    public func closePane(id paneID: UUID, inTab tabID: UUID? = nil) -> Bool {
        guard let tIdx = resolvedTabIndex(for: tabID) else { return false }
        var tab = tabs[tIdx]
        let visible = tab.visiblePanes
        guard visible.count > 1,
            visible.contains(where: { $0.id == paneID }),
            let reducedTree = tab.effectiveSplitTree.removing(paneID: paneID)
        else {
            return false
        }
        tab.panes = visible.filter { $0.id != paneID }
        applySplitTree(reducedTree, to: &tab)
        return performBatch {
            tabs[tIdx] = tab
            emit(.tabs)
            emit(.layout)
            return true
        }
    }

    @discardableResult
    public func extractPane(id paneID: UUID, fromTab tabID: UUID? = nil) -> WindowTab? {
        guard let tIdx = resolvedTabIndex(for: tabID) else { return nil }
        let visible = tabs[tIdx].visiblePanes
        guard visible.count > 1,
            let pane = visible.first(where: { $0.id == paneID }),
            closePane(id: paneID, inTab: tabs[tIdx].id)
        else {
            return nil
        }
        return WindowTab(layout: .single, panes: [pane], activePaneID: pane.id)
    }

    @discardableResult
    public func detachPaneToNewTab(
        id paneID: UUID,
        inTab tabID: UUID? = nil,
        activate: Bool = true
    ) -> WindowTab? {
        guard let tIdx = resolvedTabIndex(for: tabID) else { return nil }
        let targetTabID = tabs[tIdx].id
        return performBatch {
            guard let newTab = extractPane(id: paneID, fromTab: targetTabID) else { return nil }
            let currentIdx = tabs.firstIndex(where: { $0.id == targetTabID }) ?? tIdx
            let pinnedCount = tabs.prefix(while: \.isPinned).count
            let insertionIdx = max(currentIdx + 1, pinnedCount)
            tabs.insert(newTab, at: min(insertionIdx, tabs.count))
            if activate {
                activeTabID = newTab.id
            }
            emit(.tabs)
            emit(.layout)
            return newTab
        }
    }

    @discardableResult
    public func movePane(
        paneID: UUID,
        inTab tabID: UUID? = nil,
        targetPaneID: UUID?,
        edge: PaneDropEdge,
        wrapRoot: Bool = false
    ) -> Bool {
        guard let tIdx = resolvedTabIndex(for: tabID) else { return false }
        var tab = tabs[tIdx]
        let visible = tab.visiblePanes
        guard visible.count > 1,
            visible.contains(where: { $0.id == paneID })
        else {
            return false
        }

        if !wrapRoot {
            guard let targetPaneID,
                targetPaneID != paneID,
                visible.contains(where: { $0.id == targetPaneID })
            else {
                return false
            }
        }

        let originalTree = tab.effectiveSplitTree
        guard let reducedTree = originalTree.removing(paneID: paneID) else {
            return false
        }

        let updatedTree: PaneSplitNode
        if wrapRoot {
            updatedTree = reducedTree.wrappingRoot(with: .leaf(paneID), edge: edge)
        } else if let targetPaneID,
            let inserted = reducedTree.inserting(subtree: .leaf(paneID), relativeTo: targetPaneID, edge: edge)
        {
            updatedTree = inserted
        } else {
            return false
        }

        if updatedTree == originalTree {
            if tab.activePaneID != paneID {
                tab.activePaneID = paneID
                tabs[tIdx] = tab
                emit(.activeTab)
            }
            return false
        }

        applySplitTree(updatedTree, preferredActivePaneID: paneID, to: &tab)
        return performBatch {
            tabs[tIdx] = tab
            emit(.tabs)
            emit(.layout)
            return true
        }
    }

    private func resolvedTabIndex(for tabID: UUID?) -> Int? {
        if let tabID {
            return tabs.firstIndex(where: { $0.id == tabID })
        }
        return activeTabIndex
    }

    private func fallbackLayout(forPaneCount count: Int) -> PaneLayout {
        switch count {
        case ...1:
            return .single
        case 2:
            return .vertical
        case 3:
            return .leftOneRightTwo
        default:
            return .quartered
        }
    }

    private func applySplitTree(
        _ tree: PaneSplitNode,
        preferredActivePaneID: UUID? = nil,
        to tab: inout WindowTab
    ) {
        let paneByID = Dictionary(uniqueKeysWithValues: tab.panes.map { ($0.id, $0) })
        let orderedPanes = tree.leafPaneIDs.compactMap { paneByID[$0] }
        guard !orderedPanes.isEmpty else { return }
        tab.panes = orderedPanes

        if let preset = tree.matchingPresetLayout() {
            tab.layout = preset
            if PaneSplitNode.fromPreset(preset, paneIDs: orderedPanes.map(\.id)) == tree {
                tab.customSplitTree = nil
            } else {
                tab.customSplitTree = tree
            }
        } else {
            tab.layout = fallbackLayout(forPaneCount: orderedPanes.count)
            tab.customSplitTree = tree
        }

        if let preferredActivePaneID, orderedPanes.contains(where: { $0.id == preferredActivePaneID }) {
            tab.activePaneID = preferredActivePaneID
        } else if !orderedPanes.contains(where: { $0.id == tab.activePaneID }) {
            tab.activePaneID = orderedPanes[0].id
        }
    }

    private func performCombine(
        sourceTab: WindowTab,
        intoTargetIndex targetIdx: Int,
        targetPaneID: UUID?,
        edge: PaneDropEdge,
        wrapRoot: Bool
    ) -> WindowTab? {
        let targetTab = tabs[targetIdx]
        let targetVisible = targetTab.visiblePanes
        let sourceVisible = sourceTab.visiblePanes
        guard !targetVisible.isEmpty, !sourceVisible.isEmpty else { return nil }
        guard targetVisible.count + sourceVisible.count <= WindowTab.maxFreeLayoutPaneCount else {
            setStatus("单个标签页最多支持 \(WindowTab.maxFreeLayoutPaneCount) 个分栏窗格", severity: .info)
            return nil
        }

        let existingIDs = Set(targetVisible.map(\.id))
        let hasIDCollision = sourceVisible.contains(where: { existingIDs.contains($0.id) })
        let resolvedSource =
            hasIDCollision
            ? clonedTabWithFreshIDs(sourceTab, clearPin: false, preserveHistory: true)
            : sourceTab
        let sourcePanesToMerge = resolvedSource.visiblePanes
        let sourceSubtree = resolvedSource.effectiveSplitTree
        let baseTree = targetTab.effectiveSplitTree

        let mergedTree: PaneSplitNode
        if wrapRoot || targetVisible.count == 1 {
            mergedTree = baseTree.wrappingRoot(with: sourceSubtree, edge: edge)
        } else {
            let resolvedTargetPaneID: UUID
            if let targetPaneID, baseTree.contains(paneID: targetPaneID) {
                resolvedTargetPaneID = targetPaneID
            } else if baseTree.contains(paneID: targetTab.activePaneID) {
                resolvedTargetPaneID = targetTab.activePaneID
            } else if let firstID = baseTree.leafPaneIDs.first {
                resolvedTargetPaneID = firstID
            } else {
                return nil
            }
            guard
                let insertedTree = baseTree.inserting(
                    subtree: sourceSubtree,
                    relativeTo: resolvedTargetPaneID,
                    edge: edge
                )
            else {
                return nil
            }
            mergedTree = insertedTree
        }

        var updatedTarget = targetTab
        updatedTarget.panes = targetVisible + sourcePanesToMerge
        let preferredActive = resolvedSource.activePane?.id ?? sourcePanesToMerge.last?.id ?? targetTab.activePaneID
        applySplitTree(mergedTree, preferredActivePaneID: preferredActive, to: &updatedTarget)
        return updatedTarget
    }

    // MARK: - 书签 / 工作区 / 标签页组 / 暂存架

    public func addDirectoryHotlistEntry(_ entry: DirectoryHotlistEntry) {
        if let sharedParent {
            sharedParent.addDirectoryHotlistEntry(entry)
            return
        }
        updateSettings { $0.directoryHotlist.append(entry) }
    }

    public func updateDirectoryHotlistEntries(_ entries: [DirectoryHotlistEntry]) {
        if let sharedParent {
            sharedParent.updateDirectoryHotlistEntries(entries)
            return
        }
        updateSettings { $0.directoryHotlist = entries }
    }

    public func removeDirectoryHotlistEntry(id: UUID) {
        if let sharedParent {
            sharedParent.removeDirectoryHotlistEntry(id: id)
            return
        }
        updateSettings { settings in
            settings.directoryHotlist.removeAll { $0.id == id }
            for idx in settings.directoryHotlist.indices where settings.directoryHotlist[idx].groupID == id {
                settings.directoryHotlist[idx].groupID = nil
            }
        }
    }

    public static func isLeadingPinnedFavoriteNode(_ node: SidebarNode) -> Bool {
        node.id == "loc-home-start"
    }

    public static func isTrailingPinnedFavoriteNode(_ node: SidebarNode) -> Bool {
        node.id == "loc-trash" || node.id == "loc-smart-clean" || node.kind == .trash || node.kind == .smartClean
    }

    public static func isReorderableFavoriteNode(_ node: SidebarNode) -> Bool {
        !isLeadingPinnedFavoriteNode(node)
            && !isTrailingPinnedFavoriteNode(node)
            && (node.kind == .location || node.kind == .bookmark)
    }

    public func reorderFavorite(nodeID: String, toIndex: Int) {
        if let sharedParent {
            sharedParent.reorderFavorite(nodeID: nodeID, toIndex: toIndex)
            return
        }
        guard sidebarFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let favSection = sidebarNodes.first(where: { $0.id == "sec-fav" })
        else {
            return
        }
        let leadingPinnedCount = favSection.children.prefix(while: { Self.isLeadingPinnedFavoriteNode($0) }).count
        var reorderableIDs = favSection.children.filter { Self.isReorderableFavoriteNode($0) }.map(\.id)
        guard let fromIndex = reorderableIDs.firstIndex(of: nodeID) else { return }
        let rawTargetIndex = max(0, min(reorderableIDs.count, toIndex - leadingPinnedCount))
        let originalOrder = reorderableIDs
        reorderableIDs.remove(at: fromIndex)
        let insertIndex = fromIndex < rawTargetIndex ? rawTargetIndex - 1 : rawTargetIndex
        reorderableIDs.insert(nodeID, at: max(0, min(reorderableIDs.count, insertIndex)))
        guard reorderableIDs != originalOrder else { return }
        updateSettings { $0.sidebarFavoriteOrder = reorderableIDs }
        rebuildSidebarNodes()
    }

    public func setSidebarSectionCollapsed(id: String, collapsed: Bool) {
        if let sharedParent {
            sharedParent.setSidebarSectionCollapsed(id: id, collapsed: collapsed)
            return
        }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var next = settings.collapsedSidebarSectionIDs
        let currentlyCollapsed = next.contains(trimmed)
        guard currentlyCollapsed != collapsed else { return }
        if collapsed {
            next.append(trimmed)
        } else {
            next.removeAll { $0 == trimmed }
        }
        updateSettings { $0.collapsedSidebarSectionIDs = next }
    }

    public func addBookmark(url: URL, collectionID: UUID? = nil, atFavoriteIndex: Int? = nil) {
        if let sharedParent {
            sharedParent.addBookmark(url: url, collectionID: collectionID, atFavoriteIndex: atFavoriteIndex)
            return
        }
        if LinkMetadataService.isSupportedWebURL(url) {
            let abs = url.absoluteString
            guard !settings.bookmarks.contains(where: { $0.isWebLink && ($0.webURL == abs || $0.path == abs) }) else {
                setStatus(
                    String(
                        format: GotooL10n.text("bookmark.status.alreadyExists", defaultValue: "Bookmark already exists: %@"),
                        url.host ?? abs
                    ),
                    severity: .info
                )
                return
            }
            let now = Date()
            let fallbackMeta = LinkMetadataService.fallbackMetadata(for: url)
            let bm = SavedBookmark(
                title: fallbackMeta.displayTitle,
                path: abs,
                iconName: "globe",
                kind: .webLink,
                webURL: abs,
                collectionID: collectionID,
                linkMetadata: fallbackMeta,
                createdAt: now,
                updatedAt: now
            )
            updateSettings { $0.bookmarks.append(bm) }
            rebuildSidebarNodes()
            setStatus(
                String(
                    format: GotooL10n.text("bookmark.status.added", defaultValue: "Added bookmark: %@"),
                    bm.displayTitle
                ),
                severity: .success
            )
            enrichWebLinkMetadataAsync(for: url)
            return
        }

        let path = url.standardizedFileURL.path
        guard !settings.bookmarks.contains(where: { !$0.isWebLink && $0.path == path }) else {
            setStatus("书签中已存在：\(url.lastPathComponent)", severity: .info)
            return
        }
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        let isFolder = exists ? isDir.boolValue : url.hasDirectoryPath
        let bm = SavedBookmark(
            title: url.lastPathComponent.isEmpty ? path : url.lastPathComponent,
            path: path,
            iconName: isFolder ? "bookmark.fill" : "doc.fill",
            kind: isFolder ? .localFolder : .localFile,
            collectionID: collectionID
        )
        if let atFavoriteIndex,
            sidebarFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let favSection = sidebarNodes.first(where: { $0.id == "sec-fav" })
        {
            let leadingPinnedCount = favSection.children.prefix(while: { Self.isLeadingPinnedFavoriteNode($0) }).count
            var reorderableIDs = favSection.children.filter { Self.isReorderableFavoriteNode($0) }.map(\.id)
            let newNodeID = "bm-\(bm.id.uuidString)"
            reorderableIDs.removeAll { $0 == newNodeID }
            let insertIndex = max(0, min(reorderableIDs.count, atFavoriteIndex - leadingPinnedCount))
            reorderableIDs.insert(newNodeID, at: insertIndex)
            updateSettings { s in
                s.bookmarks.append(bm)
                s.sidebarFavoriteOrder = reorderableIDs
            }
        } else {
            updateSettings { $0.bookmarks.append(bm) }
        }
        rebuildSidebarNodes()
        refreshPathAvailabilityAsync(force: true)
        setStatus("已添加书签：\(bm.title)", severity: .success)
    }

    public func toggleBookmarkStar(id: UUID) {
        if let sharedParent {
            sharedParent.toggleBookmarkStar(id: id)
            return
        }
        updateSettings { s in
            guard let idx = s.bookmarks.firstIndex(where: { $0.id == id }) else { return }
            s.bookmarks[idx].isStarred.toggle()
        }
        rebuildSidebarNodes()
    }

    public func setBookmarkTags(id: UUID, tags: [String]) {
        if let sharedParent {
            sharedParent.setBookmarkTags(id: id, tags: tags)
            return
        }
        let cleaned = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        updateSettings { s in
            guard let idx = s.bookmarks.firstIndex(where: { $0.id == id }) else { return }
            s.bookmarks[idx].tags = cleaned
        }
        rebuildSidebarNodes()
    }

    @discardableResult
    public func createBookmarkCollection(name: String, iconName: String = BookmarkCollection.defaultIconName) -> BookmarkCollection {
        if let sharedParent {
            return sharedParent.createBookmarkCollection(name: name, iconName: iconName)
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let collection = BookmarkCollection(
            name: trimmed.isEmpty ? GotooL10n.text("bookmark.collection.untitled", defaultValue: "Untitled Collection") : trimmed,
            iconName: iconName
        )
        updateSettings { $0.bookmarkCollections.append(collection) }
        rebuildSidebarNodes()
        return collection
    }

    public func bookmarkCollection(id: UUID) -> BookmarkCollection? {
        if let sharedParent {
            return sharedParent.bookmarkCollection(id: id)
        }
        return settings.bookmarkCollections.first(where: { $0.id == id })
    }

    public func renameBookmarkCollection(id: UUID, name: String) {
        if let sharedParent {
            sharedParent.renameBookmarkCollection(id: id, name: name)
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateSettings { s in
            guard let idx = s.bookmarkCollections.firstIndex(where: { $0.id == id }) else { return }
            s.bookmarkCollections[idx].name = trimmed
            s.bookmarkCollections[idx].updatedAt = Date()
        }
        rebuildSidebarNodes()
    }

    public func renameBookmark(id: UUID, title: String) {
        if let sharedParent {
            sharedParent.renameBookmark(id: id, title: title)
            return
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateSettings { s in
            guard let idx = s.bookmarks.firstIndex(where: { $0.id == id }) else { return }
            s.bookmarks[idx].title = trimmed
            s.bookmarks[idx].hasCustomTitle = true
            s.bookmarks[idx].updatedAt = Date()
        }
        rebuildSidebarNodes()
    }

    public func assignBookmark(id: UUID, toCollection collectionID: UUID?) {
        if let sharedParent {
            sharedParent.assignBookmark(id: id, toCollection: collectionID)
            return
        }
        if let collectionID, !settings.bookmarkCollections.contains(where: { $0.id == collectionID }) {
            return
        }
        updateSettings { s in
            guard let idx = s.bookmarks.firstIndex(where: { $0.id == id }) else { return }
            s.bookmarks[idx].collectionID = collectionID
            s.bookmarks[idx].updatedAt = Date()
        }
        rebuildSidebarNodes()
    }

    public func setBookmarkCollections(id: UUID, collectionIDs: [UUID]) {
        if let sharedParent {
            sharedParent.setBookmarkCollections(id: id, collectionIDs: collectionIDs)
            return
        }
        let validIDs = Set(settings.bookmarkCollections.map(\.id))
        let filtered = SavedBookmark.deduplicatedCollectionIDs(collectionIDs.filter { validIDs.contains($0) })
        updateSettings { s in
            guard let idx = s.bookmarks.firstIndex(where: { $0.id == id }) else { return }
            s.bookmarks[idx].collectionIDs = filtered
            s.bookmarks[idx].updatedAt = Date()
        }
        rebuildSidebarNodes()
    }

    @discardableResult
    public func toggleBookmarkCollection(id: UUID, collectionID: UUID) -> Bool {
        if let sharedParent {
            return sharedParent.toggleBookmarkCollection(id: id, collectionID: collectionID)
        }
        guard settings.bookmarkCollections.contains(where: { $0.id == collectionID }) else {
            return false
        }
        var isNowMember = false
        updateSettings { s in
            guard let idx = s.bookmarks.firstIndex(where: { $0.id == id }) else { return }
            if s.bookmarks[idx].belongsToCollection(collectionID) {
                s.bookmarks[idx].collectionIDs.removeAll { $0 == collectionID }
                isNowMember = false
            } else {
                s.bookmarks[idx].collectionIDs = SavedBookmark.deduplicatedCollectionIDs(
                    s.bookmarks[idx].collectionIDs + [collectionID]
                )
                isNowMember = true
            }
            s.bookmarks[idx].updatedAt = Date()
        }
        rebuildSidebarNodes()
        return isNowMember
    }

    public func setBookmarksLayoutMode(_ mode: BookmarkLayoutMode) {
        if let sharedParent {
            sharedParent.setBookmarksLayoutMode(mode)
            return
        }
        guard settings.bookmarksLayoutMode != mode else { return }
        updateSettings { $0.bookmarksLayoutMode = mode }
    }

    public func setBookmarksSortOrder(_ order: BookmarkSortOrder) {
        if let sharedParent {
            sharedParent.setBookmarksSortOrder(order)
            return
        }
        guard settings.bookmarksSortOrder != order else { return }
        updateSettings { $0.bookmarksSortOrder = order }
    }

    public struct RemovedBookmarkSnapshot: Equatable, Sendable {
        public let bookmark: SavedBookmark
        public let index: Int
    }

    private var removedBookmarkUndoStack: [RemovedBookmarkSnapshot] = []
    private static let maxRemovedBookmarkUndoCount = 30

    public var canUndoBookmarkRemoval: Bool {
        if let sharedParent {
            return sharedParent.canUndoBookmarkRemoval
        }
        return !removedBookmarkUndoStack.isEmpty
    }

    public var nextUndoBookmarkRemovalTitle: String? {
        if let sharedParent {
            return sharedParent.nextUndoBookmarkRemovalTitle
        }
        guard let latest = removedBookmarkUndoStack.last else { return nil }
        return String(
            format: GotooL10n.text("bookmarks.undo.removeBookmark", defaultValue: "Remove \"%@\""),
            latest.bookmark.displayTitle
        )
    }

    @discardableResult
    public func setGlobalBookmarkCaptureEnabled(
        _ enabled: Bool,
        captureService: GlobalBookmarkCaptureService = .shared
    ) -> Bool {
        if let sharedParent {
            return sharedParent.setGlobalBookmarkCaptureEnabled(enabled, captureService: captureService)
        }
        if !enabled {
            _ = captureService.syncRegistration(enabled: false)
            updateSettings { $0.enableGlobalBookmarkCapture = false }
            return true
        }
        let registered = captureService.syncRegistration(enabled: true)
        if registered {
            updateSettings { $0.enableGlobalBookmarkCapture = true }
            setStatus(
                String(
                    format: GotooL10n.text(
                        "bookmarks.capture.enabledStatus",
                        defaultValue: "Global Bookmark Capture enabled (%@)"
                    ),
                    GlobalBookmarkCaptureService.hotKeyDisplayString
                ),
                severity: .success
            )
            return true
        }
        updateSettings { $0.enableGlobalBookmarkCapture = false }
        setStatus(
            String(
                format: GotooL10n.text(
                    "bookmarks.capture.registrationFailed",
                    defaultValue: "Could not register global shortcut %@ — it may be in use by another app."
                ),
                GlobalBookmarkCaptureService.hotKeyDisplayString
            ),
            severity: .error
        )
        return false
    }

    @discardableResult
    public func captureWebBookmark(
        url: URL,
        title: String? = nil,
        collectionID: UUID? = nil,
        enrichMetadata: Bool = true
    ) -> (bookmark: SavedBookmark, isDuplicate: Bool)? {
        if let sharedParent {
            return sharedParent.captureWebBookmark(
                url: url,
                title: title,
                collectionID: collectionID,
                enrichMetadata: enrichMetadata
            )
        }
        guard LinkMetadataService.isSupportedWebURL(url) else {
            return nil
        }
        let abs = url.absoluteString
        if let existingIdx = settings.bookmarks.firstIndex(where: { $0.isWebLink && ($0.webURL == abs || $0.path == abs) }) {
            if let collectionID,
                !settings.bookmarks[existingIdx].belongsToCollection(collectionID),
                settings.bookmarkCollections.contains(where: { $0.id == collectionID })
            {
                updateSettings { s in
                    s.bookmarks[existingIdx].collectionIDs = SavedBookmark.deduplicatedCollectionIDs(
                        s.bookmarks[existingIdx].collectionIDs + [collectionID]
                    )
                    s.bookmarks[existingIdx].updatedAt = Date()
                }
                rebuildSidebarNodes()
            }
            let existing = settings.bookmarks[existingIdx]
            setStatus(
                String(
                    format: GotooL10n.text("bookmark.status.alreadyExists", defaultValue: "Bookmark already exists: %@"),
                    existing.displayTitle
                ),
                severity: .info
            )
            return (existing, true)
        }
        let now = Date()
        var fallbackMeta = LinkMetadataService.fallbackMetadata(for: url)
        let cleanedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanedTitle, !cleanedTitle.isEmpty {
            fallbackMeta.title = cleanedTitle
        }
        let validCollectionID = collectionID.flatMap { id in
            settings.bookmarkCollections.contains(where: { $0.id == id }) ? id : nil
        }
        let bm = SavedBookmark(
            title: fallbackMeta.displayTitle,
            path: abs,
            iconName: "globe",
            kind: .webLink,
            webURL: abs,
            collectionID: validCollectionID,
            linkMetadata: fallbackMeta,
            createdAt: now,
            updatedAt: now
        )
        updateSettings { $0.bookmarks.append(bm) }
        rebuildSidebarNodes()
        setStatus(
            String(
                format: GotooL10n.text("bookmark.status.added", defaultValue: "Added bookmark: %@"),
                bm.displayTitle
            ),
            severity: .success
        )
        if enrichMetadata {
            enrichWebLinkMetadataAsync(for: url)
        }
        return (bm, false)
    }

    @discardableResult
    public func captureBookmarkFromClipboard(
        collectionID: UUID? = nil,
        pasteboard: NSPasteboard = .general
    ) -> SavedBookmark? {
        if let sharedParent {
            return sharedParent.captureBookmarkFromClipboard(collectionID: collectionID, pasteboard: pasteboard)
        }
        guard let url = GlobalBookmarkCaptureService.extractWebURL(from: pasteboard) else {
            setStatus(
                GotooL10n.text("bookmarks.status.noClipboardURL", defaultValue: "No valid http/https URL found on clipboard"),
                severity: .info
            )
            return nil
        }
        return captureWebBookmark(url: url, collectionID: collectionID)?.bookmark
    }

    public func deleteBookmarkCollection(id: UUID) {
        if let sharedParent {
            sharedParent.deleteBookmarkCollection(id: id)
            return
        }
        updateSettings { s in
            s.bookmarkCollections.removeAll { $0.id == id }
            for idx in s.bookmarks.indices where s.bookmarks[idx].belongsToCollection(id) {
                s.bookmarks[idx].collectionIDs.removeAll { $0 == id }
                s.bookmarks[idx].updatedAt = Date()
            }
        }
        rebuildSidebarNodes()
    }

    public func removeBookmark(id: UUID) {
        if let sharedParent {
            sharedParent.removeBookmark(id: id)
            return
        }
        guard let idx = settings.bookmarks.firstIndex(where: { $0.id == id }) else { return }
        let removed = settings.bookmarks[idx]
        removedBookmarkUndoStack.append(RemovedBookmarkSnapshot(bookmark: removed, index: idx))
        if removedBookmarkUndoStack.count > Self.maxRemovedBookmarkUndoCount {
            removedBookmarkUndoStack.removeFirst()
        }
        updateSettings { $0.bookmarks.removeAll { $0.id == id } }
        pruneCachedPathExists()
        rebuildSidebarNodes()
        let undoAction = StatusAction(title: GotooL10n.text("common.undo", defaultValue: "Undo")) { [weak self] in
            _ = self?.undoLastBookmarkRemoval()
        }
        setStatus(
            String(
                format: GotooL10n.text("bookmarks.status.removed", defaultValue: "Removed bookmark: %@"),
                removed.displayTitle
            ),
            severity: .info,
            category: .general,
            action: undoAction
        )
    }

    @discardableResult
    public func undoLastBookmarkRemoval() -> SavedBookmark? {
        if let sharedParent {
            return sharedParent.undoLastBookmarkRemoval()
        }
        guard let snapshot = removedBookmarkUndoStack.popLast() else { return nil }
        updateSettings { s in
            guard !s.bookmarks.contains(where: { $0.id == snapshot.bookmark.id }) else { return }
            let targetIndex = min(max(0, snapshot.index), s.bookmarks.count)
            s.bookmarks.insert(snapshot.bookmark, at: targetIndex)
        }
        pruneCachedPathExists()
        rebuildSidebarNodes()
        setStatus(
            String(
                format: GotooL10n.text("bookmarks.status.restored", defaultValue: "Restored bookmark: %@"),
                snapshot.bookmark.displayTitle
            ),
            severity: .success
        )
        return snapshot.bookmark
    }

    @discardableResult
    public func relocateBookmark(id: UUID, to newURL: URL) -> SavedBookmark? {
        if let sharedParent {
            return sharedParent.relocateBookmark(id: id, to: newURL)
        }
        let stdURL = newURL.standardizedFileURL
        let newPath = stdURL.path
        var updatedBookmark: SavedBookmark?
        updateSettings { s in
            guard let idx = s.bookmarks.firstIndex(where: { $0.id == id }) else { return }
            s.bookmarks[idx].path = newPath
            s.bookmarks[idx].updatedAt = Date()
            if s.bookmarks[idx].title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                s.bookmarks[idx].title = stdURL.lastPathComponent.isEmpty ? newPath : stdURL.lastPathComponent
            }
            updatedBookmark = s.bookmarks[idx]
        }
        guard let updatedBookmark else { return nil }
        pruneCachedPathExists()
        cachedPathExists[newPath] = true
        rebuildSidebarNodes()
        refreshPathAvailabilityAsync(force: true)
        setStatus(
            String(
                format: GotooL10n.text("sidebar.favorite.relocatedStatus", defaultValue: "Relocated favorite: %@"),
                updatedBookmark.displayTitle
            ),
            severity: .success
        )
        return updatedBookmark
    }

    @discardableResult
    public func relocateFinderFavorite(oldPath: String, title: String, to newURL: URL) -> SavedBookmark {
        if let sharedParent {
            return sharedParent.relocateFinderFavorite(oldPath: oldPath, title: title, to: newURL)
        }
        let oldStdPath = URL(fileURLWithPath: oldPath).standardizedFileURL.path
        let hideKey = SidebarNode.finderFavoriteHideKey(path: oldStdPath)
        let stdURL = newURL.standardizedFileURL
        let newPath = stdURL.path
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: newPath, isDirectory: &isDir)
        let isFolder = !exists || isDir.boolValue
        let resolvedTitle =
            title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (stdURL.lastPathComponent.isEmpty ? newPath : stdURL.lastPathComponent)
            : title
        var resultBookmark = SavedBookmark(
            title: resolvedTitle,
            path: newPath,
            iconName: isFolder ? "bookmark.fill" : "doc.fill",
            kind: isFolder ? .localFolder : .localFile
        )
        updateSettings { s in
            if !s.hiddenSidebarItemIDs.contains(hideKey) {
                s.hiddenSidebarItemIDs.append(hideKey)
            }
            if let existingIdx = s.bookmarks.firstIndex(where: { !$0.isWebLink && $0.path == newPath }) {
                resultBookmark = s.bookmarks[existingIdx]
            } else {
                s.bookmarks.append(resultBookmark)
            }
        }
        pruneCachedPathExists()
        cachedPathExists[newPath] = true
        rebuildSidebarNodes()
        refreshPathAvailabilityAsync(force: true)
        setStatus(
            String(
                format: GotooL10n.text("sidebar.favorite.relocatedStatus", defaultValue: "Relocated favorite: %@"),
                resultBookmark.displayTitle
            ),
            severity: .success
        )
        return resultBookmark
    }

    // MARK: - 项目集线器 (Project Hubs)

    public func projectHub(id: UUID) -> ProjectHub? {
        settings.projectHubs.first(where: { $0.id == id })
    }

    @discardableResult
    public func createProjectHub(name: String, iconName: String = ProjectHub.defaultIconName) -> ProjectHub {
        if let sharedParent {
            return sharedParent.createProjectHub(name: name, iconName: iconName)
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let hub = ProjectHub(
            name: trimmed.isEmpty ? GotooL10n.text("hub.defaultTitle", defaultValue: "Project Hub") : trimmed,
            iconName: iconName
        )
        updateSettings { $0.projectHubs.append(hub) }
        rebuildSidebarNodes()
        setStatus(
            String(
                format: GotooL10n.text("hub.status.created", defaultValue: "Created project hub: %@"),
                hub.name
            ),
            severity: .success
        )
        return hub
    }

    public func renameProjectHub(id: UUID, name: String, iconName: String? = nil) {
        if let sharedParent {
            sharedParent.renameProjectHub(id: id, name: name, iconName: iconName)
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateSettings { s in
            guard let idx = s.projectHubs.firstIndex(where: { $0.id == id }) else { return }
            s.projectHubs[idx].name = trimmed
            if let iconName, !iconName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                s.projectHubs[idx].iconName = iconName
            }
            s.projectHubs[idx].updatedAt = Date()
        }
        rebuildSidebarNodes()
    }

    public func deleteProjectHub(id: UUID) {
        if let sharedParent {
            sharedParent.deleteProjectHub(id: id)
            return
        }
        updateSettings { s in
            s.projectHubs.removeAll { $0.id == id }
            for idx in s.workspaces.indices where s.workspaces[idx].linkedHubID == id {
                s.workspaces[idx].linkedHubID = nil
            }
            for idx in s.bookmarks.indices where s.bookmarks[idx].linkedHubID == id {
                s.bookmarks[idx].linkedHubID = nil
            }
        }
        rebuildSidebarNodes()
    }

    @discardableResult
    public func pinURLs(_ urls: [URL], toHub hubID: UUID) -> [ProjectHubItem] {
        if let sharedParent {
            return sharedParent.pinURLs(urls, toHub: hubID)
        }
        guard !urls.isEmpty,
            let hubIndex = settings.projectHubs.firstIndex(where: { $0.id == hubID })
        else {
            return []
        }
        var existingTargets = Set(settings.projectHubs[hubIndex].items.map(\.target))
        var added: [ProjectHubItem] = []
        var webURLsToEnrich: [URL] = []

        for url in urls {
            guard let item = ProjectHubItem.from(url: url) else { continue }
            guard existingTargets.insert(item.target).inserted else { continue }
            added.append(item)
            if item.kind == .webLink {
                webURLsToEnrich.append(url)
            }
        }

        guard !added.isEmpty else {
            setStatus(
                GotooL10n.text("hub.status.alreadyPinned", defaultValue: "Item is already pinned in this project hub"),
                severity: .info
            )
            return []
        }

        updateSettings { s in
            guard let idx = s.projectHubs.firstIndex(where: { $0.id == hubID }) else { return }
            s.projectHubs[idx].items.append(contentsOf: added)
            s.projectHubs[idx].updatedAt = Date()
        }
        rebuildSidebarNodes()
        let hubName = settings.projectHubs.first(where: { $0.id == hubID })?.name ?? GotooL10n.text("hub.defaultTitle", defaultValue: "Project Hub")
        setStatus(
            String(
                format: GotooL10n.text("hub.status.pinnedCount", defaultValue: "Pinned %d item(s) to %@"),
                added.count,
                hubName
            ),
            severity: .success
        )
        for webURL in webURLsToEnrich {
            enrichWebLinkMetadataAsync(for: webURL)
        }
        return added
    }

    public func removeItem(itemID: UUID, fromHub hubID: UUID) {
        if let sharedParent {
            sharedParent.removeItem(itemID: itemID, fromHub: hubID)
            return
        }
        updateSettings { s in
            guard let idx = s.projectHubs.firstIndex(where: { $0.id == hubID }) else { return }
            s.projectHubs[idx].items.removeAll { $0.id == itemID }
            s.projectHubs[idx].updatedAt = Date()
        }
        rebuildSidebarNodes()
    }

    public func toggleStar(itemID: UUID, inHub hubID: UUID) {
        if let sharedParent {
            sharedParent.toggleStar(itemID: itemID, inHub: hubID)
            return
        }
        updateSettings { s in
            guard let hubIdx = s.projectHubs.firstIndex(where: { $0.id == hubID }),
                let itemIdx = s.projectHubs[hubIdx].items.firstIndex(where: { $0.id == itemID })
            else { return }
            s.projectHubs[hubIdx].items[itemIdx].isStarred.toggle()
            s.projectHubs[hubIdx].updatedAt = Date()
        }
    }

    public func relinkItem(itemID: UUID, inHub hubID: UUID, to url: URL) {
        if let sharedParent {
            sharedParent.relinkItem(itemID: itemID, inHub: hubID, to: url)
            return
        }
        guard url.isFileURL else { return }
        let std = url.standardizedFileURL
        let newPath = std.path
        var isDirObj: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: newPath, isDirectory: &isDirObj)
        let isDir = exists ? isDirObj.boolValue : std.hasDirectoryPath
        let ext = std.pathExtension.lowercased()
        let newKind: ProjectHubItemKind
        if isDir {
            newKind = .folder
        } else if ProjectHubItem.imageExtensions.contains(ext) {
            newKind = .image
        } else if ProjectHubItem.documentExtensions.contains(ext) {
            newKind = .document
        } else {
            newKind = .file
        }
        let volumeMeta = ProjectHubItem.extractVolumeMetadata(for: std)
        var relinkedTitle: String?

        updateSettings { s in
            guard let hubIdx = s.projectHubs.firstIndex(where: { $0.id == hubID }),
                let itemIdx = s.projectHubs[hubIdx].items.firstIndex(where: { $0.id == itemID })
            else { return }
            let oldLastName = (s.projectHubs[hubIdx].items[itemIdx].target as NSString).lastPathComponent
            let newLastName = std.lastPathComponent.isEmpty ? newPath : std.lastPathComponent
            if s.projectHubs[hubIdx].items[itemIdx].title.isEmpty
                || s.projectHubs[hubIdx].items[itemIdx].title == oldLastName
            {
                s.projectHubs[hubIdx].items[itemIdx].title = newLastName
            }
            s.projectHubs[hubIdx].items[itemIdx].kind = newKind
            s.projectHubs[hubIdx].items[itemIdx].target = newPath
            s.projectHubs[hubIdx].items[itemIdx].isDirectory = isDir
            s.projectHubs[hubIdx].items[itemIdx].volumeUUID = volumeMeta.volumeUUID
            s.projectHubs[hubIdx].items[itemIdx].volumeName = volumeMeta.volumeName
            s.projectHubs[hubIdx].items[itemIdx].bookmarkData = volumeMeta.bookmarkData
            s.projectHubs[hubIdx].updatedAt = Date()
            relinkedTitle = s.projectHubs[hubIdx].items[itemIdx].displayTitle
        }
        rebuildSidebarNodes()
        if let relinkedTitle {
            setStatus(
                String(
                    format: GotooL10n.text("hub.status.relinkedFormat", defaultValue: "Relinked: %@"),
                    relinkedTitle
                ),
                severity: .success
            )
        }
    }

    public func setPinnedSlot(_ slot: Int?, forItemID itemID: UUID, inHub hubID: UUID) {
        if let sharedParent {
            sharedParent.setPinnedSlot(slot, forItemID: itemID, inHub: hubID)
            return
        }
        if let slot, !(1...ProjectHubItem.maxPinnedSlots).contains(slot) {
            return
        }
        updateSettings { s in
            guard let hubIdx = s.projectHubs.firstIndex(where: { $0.id == hubID }),
                let itemIdx = s.projectHubs[hubIdx].items.firstIndex(where: { $0.id == itemID })
            else { return }
            let previousSlot = s.projectHubs[hubIdx].items[itemIdx].pinnedSlot
            if let targetSlot = slot {
                if let occupantIdx = s.projectHubs[hubIdx].items.firstIndex(where: {
                    $0.id != itemID && $0.pinnedSlot == targetSlot
                }) {
                    s.projectHubs[hubIdx].items[occupantIdx].pinnedSlot = previousSlot
                }
                s.projectHubs[hubIdx].items[itemIdx].pinnedSlot = targetSlot
            } else {
                s.projectHubs[hubIdx].items[itemIdx].pinnedSlot = nil
            }
            s.projectHubs[hubIdx].updatedAt = Date()
        }
    }

    @discardableResult
    public func pinItemToNextAvailableSlot(itemID: UUID, inHub hubID: UUID) -> Int? {
        if let sharedParent {
            return sharedParent.pinItemToNextAvailableSlot(itemID: itemID, inHub: hubID)
        }
        guard let hub = projectHub(id: hubID),
            let item = hub.items.first(where: { $0.id == itemID })
        else { return nil }
        if let existing = ProjectHubItem.sanitizedPinnedSlot(item.pinnedSlot) {
            return existing
        }
        let usedSlots = Set(hub.items.compactMap { ProjectHubItem.sanitizedPinnedSlot($0.pinnedSlot) })
        guard let nextSlot = (1...ProjectHubItem.maxPinnedSlots).first(where: { !usedSlots.contains($0) }) else {
            setStatus(
                GotooL10n.text("hub.status.pinSlotsFull", defaultValue: "All 6 pinned slots are in use. Unpin an item first."),
                severity: .info
            )
            return nil
        }
        setPinnedSlot(nextSlot, forItemID: itemID, inHub: hubID)
        return nextSlot
    }

    public func archiveProjectHub(id: UUID) {
        if let sharedParent {
            sharedParent.archiveProjectHub(id: id)
            return
        }
        var archivedName: String?
        updateSettings { s in
            guard let idx = s.projectHubs.firstIndex(where: { $0.id == id }) else { return }
            s.projectHubs[idx].isArchived = true
            s.projectHubs[idx].archivedAt = Date()
            s.projectHubs[idx].updatedAt = Date()
            archivedName = s.projectHubs[idx].name
        }
        rebuildSidebarNodes()
        if let archivedName {
            setStatus(
                String(
                    format: GotooL10n.text("hub.status.archivedFormat", defaultValue: "Archived project hub: %@"),
                    archivedName
                ),
                severity: .success
            )
        }
    }

    public func restoreProjectHub(id: UUID) {
        if let sharedParent {
            sharedParent.restoreProjectHub(id: id)
            return
        }
        var restoredName: String?
        updateSettings { s in
            guard let idx = s.projectHubs.firstIndex(where: { $0.id == id }) else { return }
            s.projectHubs[idx].isArchived = false
            s.projectHubs[idx].archivedAt = nil
            s.projectHubs[idx].updatedAt = Date()
            restoredName = s.projectHubs[idx].name
        }
        rebuildSidebarNodes()
        if let restoredName {
            setStatus(
                String(
                    format: GotooL10n.text("hub.status.restoredFormat", defaultValue: "Restored project hub: %@"),
                    restoredName
                ),
                severity: .success
            )
        }
    }

    public func linkHub(_ hubID: UUID?, toWorkspace workspaceID: UUID) {
        if let sharedParent {
            sharedParent.linkHub(hubID, toWorkspace: workspaceID)
            return
        }
        updateSettings { s in
            guard let idx = s.workspaces.firstIndex(where: { $0.id == workspaceID }) else { return }
            s.workspaces[idx].linkedHubID = hubID
            s.workspaces[idx].updatedAt = Date()
        }
    }

    public func updateLinkMetadata(_ metadata: WebLinkMetadata, forWebURL urlString: String) {
        if let sharedParent {
            sharedParent.updateLinkMetadata(metadata, forWebURL: urlString)
            return
        }
        var didChange = false
        updateSettings { s in
            for hIdx in s.projectHubs.indices {
                for iIdx in s.projectHubs[hIdx].items.indices {
                    if s.projectHubs[hIdx].items[iIdx].kind == .webLink
                        && s.projectHubs[hIdx].items[iIdx].target == urlString
                    {
                        s.projectHubs[hIdx].items[iIdx].linkMetadata = metadata
                        if let title = metadata.title, !title.isEmpty {
                            s.projectHubs[hIdx].items[iIdx].title = title
                        }
                        didChange = true
                    }
                }
            }
            for bIdx in s.bookmarks.indices {
                if s.bookmarks[bIdx].isWebLink
                    && (s.bookmarks[bIdx].webURL == urlString || s.bookmarks[bIdx].path == urlString)
                {
                    s.bookmarks[bIdx].linkMetadata = metadata
                    if !s.bookmarks[bIdx].hasCustomTitle, let title = metadata.title, !title.isEmpty {
                        s.bookmarks[bIdx].title = title
                    }
                    didChange = true
                }
            }
        }
        if didChange {
            rebuildSidebarNodes()
        }
    }

    private func enrichWebLinkMetadataAsync(for url: URL) {
        let targetString = url.absoluteString
        Task { [weak self] in
            let metadata = await LinkMetadataService.shared.fetchMetadata(for: url)
            await MainActor.run {
                self?.updateLinkMetadata(metadata, forWebURL: targetString)
            }
        }
    }

    // MARK: - 智能文件夹 (Smart Folders)

    @discardableResult
    public func addSmartFolder(_ folder: SmartFolder) -> SmartFolder {
        if let sharedParent {
            return sharedParent.addSmartFolder(folder)
        }
        var clean = folder
        let trimmedName = clean.name.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.name = trimmedName.isEmpty ? "未命名智能文件夹" : trimmedName
        clean.isReadOnly = false
        clean.updatedAt = Date()
        updateSettings { $0.smartFolders.append(clean) }
        rebuildSidebarNodes()
        setStatus("已保存智能文件夹：\(clean.name)", severity: .success)
        return clean
    }

    public func updateSmartFolder(_ folder: SmartFolder) {
        if let sharedParent {
            sharedParent.updateSmartFolder(folder)
            return
        }
        var clean = folder
        let trimmedName = clean.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            clean.name = trimmedName
        }
        clean.updatedAt = Date()
        updateSettings { s in
            if let idx = s.smartFolders.firstIndex(where: { $0.id == clean.id }) {
                s.smartFolders[idx] = clean
            }
        }
        rebuildSidebarNodes()
        setStatus("已更新智能文件夹：\(clean.name)", severity: .success)
    }

    public func renameSmartFolder(id: UUID, name: String) {
        if let sharedParent {
            sharedParent.renameSmartFolder(id: id, name: name)
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateSettings { s in
            if let idx = s.smartFolders.firstIndex(where: { $0.id == id }) {
                s.smartFolders[idx].name = trimmed
                s.smartFolders[idx].updatedAt = Date()
            }
        }
        rebuildSidebarNodes()
        setStatus("已重命名智能文件夹：\(trimmed)", severity: .success)
    }

    public func deleteSmartFolder(id: UUID) {
        if let sharedParent {
            sharedParent.deleteSmartFolder(id: id)
            return
        }
        let existingName = settings.smartFolders.first(where: { $0.id == id })?.name
        updateSettings { $0.smartFolders.removeAll { $0.id == id } }
        rebuildSidebarNodes()
        if let existingName {
            setStatus("已删除智能文件夹：\(existingName)", severity: .info)
        }
    }

    @discardableResult
    public func duplicateSmartFolder(_ source: SmartFolder, customName: String? = nil) -> SmartFolder {
        let baseName = customName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let copyName = (baseName?.isEmpty == false) ? (baseName ?? source.name) : "\(source.name) 副本"
        let duplicated = SmartFolder(
            id: UUID(),
            name: copyName,
            query: source.query,
            ruleGroup: source.ruleGroup,
            scope: source.scope,
            scopePath: source.scopePath,
            matchContent: source.matchContent,
            rawSpotlightPredicate: source.rawSpotlightPredicate,
            rawSpotlightScopes: source.rawSpotlightScopes,
            isReadOnly: false,
            sourceFilePath: nil,
            iconName: source.iconName,
            updatedAt: Date()
        )
        return addSmartFolder(duplicated)
    }

    public var activeWorkspaceID: UUID? {
        settings.activeWorkspaceID
    }

    public var activeWorkspace: SavedWorkspace? {
        guard let id = settings.activeWorkspaceID else { return nil }
        return settings.workspaces.first(where: { $0.id == id })
    }

    public func currentWorkspaceTabsSnapshot() -> [SavedWorkspaceTab] {
        tabs.map { tab -> SavedWorkspaceTab in
            let activePanes = tab.visiblePanes
            let activeIdx = activePanes.firstIndex(where: { $0.id == tab.activePaneID }) ?? 0
            let shouldSavePaneTabs = activePanes.contains { pane in
                pane.paneTabs.count > 1 || pane.paneTabs.contains(where: \.isProtected)
            }
            let savedPaneTabs: [[SavedPaneTab]]? =
                shouldSavePaneTabs
                ? activePanes.map { pane in
                    pane.paneTabs.map { item in
                        SavedPaneTab(
                            path: item.currentURL.isFileURL ? item.currentURL.path : item.currentURL.absoluteString,
                            customTitle: item.customTitle,
                            tintColor: item.tintColor,
                            isPinned: item.isPinned,
                            isLocked: item.isLocked
                        )
                    }
                }
                : nil
            let activePaneTabIndices: [Int]? =
                shouldSavePaneTabs
                ? activePanes.map { pane in
                    pane.paneTabs.firstIndex(where: { $0.id == pane.activePaneTabID }) ?? 0
                }
                : nil
            return SavedWorkspaceTab(
                layout: tab.effectiveSplitTree.matchingPresetLayout() ?? tab.layout,
                panePaths: activePanes.map { $0.currentURL.isFileURL ? $0.currentURL.path : $0.currentURL.absoluteString },
                customTitle: tab.customTitle,
                tintColor: tab.tintColor,
                viewModes: activePanes.map(\.viewMode),
                isPinned: tab.isPinned,
                syncBrowsing: tab.syncBrowsing,
                activePaneIndex: activeIdx,
                paneTabs: savedPaneTabs,
                activePaneTabIndices: activePaneTabIndices
            )
        }
    }

    @discardableResult
    public func saveCurrentWorkspace(
        name: String,
        iconName: String = SavedWorkspace.defaultIconName,
        windowLayout: WorkspaceWindowLayout? = nil
    ) -> SavedWorkspace? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let cleanIcon = iconName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedIcon = cleanIcon.isEmpty ? SavedWorkspace.defaultIconName : cleanIcon
        let savedTabs = currentWorkspaceTabsSnapshot()
        var result: SavedWorkspace?
        updateSettings { s in
            if let idx = s.workspaces.firstIndex(where: { $0.name == trimmed }) {
                var updated = s.workspaces[idx]
                updated.tabs = savedTabs
                updated.iconName = resolvedIcon
                updated.windowLayout = windowLayout ?? updated.windowLayout
                updated.updatedAt = Date()
                s.workspaces[idx] = updated
                s.activeWorkspaceID = updated.id
                result = updated
            } else {
                let ws = SavedWorkspace(
                    name: trimmed,
                    tabs: savedTabs,
                    iconName: resolvedIcon,
                    windowLayout: windowLayout
                )
                s.workspaces.append(ws)
                s.activeWorkspaceID = ws.id
                result = ws
            }
        }
        if let result {
            removeStashedWorkspaceState(for: result.id)
        }
        (sharedParent ?? self).rebuildSidebarNodes()
        (sharedParent ?? self).emit(.workspace)
        setStatus("已保存工作区「\(trimmed)」", severity: .success)
        return result
    }

    @discardableResult
    public func updateActiveWorkspace(windowLayout: WorkspaceWindowLayout? = nil) -> SavedWorkspace? {
        guard let id = settings.activeWorkspaceID else { return nil }
        let savedTabs = currentWorkspaceTabsSnapshot()
        var result: SavedWorkspace?
        updateSettings { s in
            guard let idx = s.workspaces.firstIndex(where: { $0.id == id }) else { return }
            var updated = s.workspaces[idx]
            updated.tabs = savedTabs
            if let windowLayout {
                updated.windowLayout = windowLayout
            }
            updated.updatedAt = Date()
            s.workspaces[idx] = updated
            result = updated
        }
        guard let result else { return nil }
        removeStashedWorkspaceState(for: result.id)
        (sharedParent ?? self).rebuildSidebarNodes()
        (sharedParent ?? self).emit(.workspace)
        setStatus("已保存工作区「\(result.name)」的变动", severity: .success)
        return result
    }

    public func renameWorkspace(id: UUID, name: String, iconName: String? = nil) {
        if let sharedParent {
            sharedParent.renameWorkspace(id: id, name: name, iconName: iconName)
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateSettings { s in
            guard let idx = s.workspaces.firstIndex(where: { $0.id == id }) else { return }
            s.workspaces[idx].name = trimmed
            if let iconName {
                let clean = iconName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    s.workspaces[idx].iconName = clean
                }
            }
            s.workspaces[idx].updatedAt = Date()
        }
        rebuildSidebarNodes()
        emit(.workspace)
        setStatus("已更新工作区「\(trimmed)」", severity: .success)
    }

    public func captureLiveWorkspaceSnapshot(windowLayout: WorkspaceWindowLayout? = nil) -> WorkspaceLiveSnapshot? {
        guard !tabs.isEmpty else { return nil }
        let currentActiveIdx = activeTabIndex ?? 0
        let clonedTabs = tabs.map { clonedTabWithFreshIDs($0, clearPin: false, preserveHistory: true) }
        let safeIndex = max(0, min(currentActiveIdx, clonedTabs.count - 1))
        return WorkspaceLiveSnapshot(
            workspaceID: settings.activeWorkspaceID,
            tabs: clonedTabs,
            activeTabID: clonedTabs[safe: safeIndex]?.id ?? clonedTabs.first?.id,
            activeTabIndex: safeIndex,
            windowLayout: windowLayout
        )
    }

    public func stashedWorkspaceState(for workspaceID: UUID) -> WorkspaceLiveSnapshot? {
        stashedWorkspaceStates[workspaceID]
    }

    public func stashCurrentWorkspaceState(for workspaceID: UUID, windowLayout: WorkspaceWindowLayout? = nil) {
        guard let snapshot = captureLiveWorkspaceSnapshot(windowLayout: windowLayout) else { return }
        storeStashedWorkspaceSnapshot(snapshot, for: workspaceID)
    }

    private func storeStashedWorkspaceSnapshot(_ snapshot: WorkspaceLiveSnapshot, for workspaceID: UUID) {
        stashedWorkspaceStates[workspaceID] = snapshot
        stashedWorkspaceOrder.removeAll { $0 == workspaceID }
        stashedWorkspaceOrder.append(workspaceID)
        while stashedWorkspaceOrder.count > Self.maxStashedWorkspacesCount {
            let evicted = stashedWorkspaceOrder.removeFirst()
            stashedWorkspaceStates.removeValue(forKey: evicted)
        }
    }

    public func removeStashedWorkspaceState(for workspaceID: UUID) {
        stashedWorkspaceStates.removeValue(forKey: workspaceID)
        stashedWorkspaceOrder.removeAll { $0 == workspaceID }
    }

    public func clearAllStashedWorkspaceStates() {
        stashedWorkspaceStates.removeAll()
        stashedWorkspaceOrder.removeAll()
    }

    private func normalizedWorkspacePath(_ raw: String) -> String {
        if raw.contains("://"), let url = URL(string: raw), !url.isFileURL {
            return raw
        }
        return URL(fileURLWithPath: raw).standardizedFileURL.path
    }

    private func tabHistoryFingerprint(for tab: WindowTab) -> String {
        let activePanes = tab.visiblePanes
        let layoutRaw = (tab.effectiveSplitTree.matchingPresetLayout() ?? tab.layout).rawValue
        let paths = activePanes.map { pane in
            let raw = pane.currentURL.isFileURL ? pane.currentURL.path : pane.currentURL.absoluteString
            return normalizedWorkspacePath(raw)
        }.joined(separator: "|")
        let paneTabPaths = activePanes.map { pane in
            pane.paneTabs.map { item in
                let raw = item.currentURL.isFileURL ? item.currentURL.path : item.currentURL.absoluteString
                return normalizedWorkspacePath(raw)
            }.joined(separator: ",")
        }.joined(separator: ";")
        return "\(layoutRaw)#\(tab.syncBrowsing)#\(tab.customTitle ?? "")#\(paths)#\(paneTabPaths)"
    }

    private func tabHistoryFingerprint(for savedTab: SavedWorkspaceTab) -> String {
        let paths = savedTab.panePaths.map { normalizedWorkspacePath($0) }.joined(separator: "|")
        let paneTabPaths: String
        if let savedPaneTabs = savedTab.paneTabs {
            paneTabPaths = savedPaneTabs.map { paneItems in
                paneItems.map { normalizedWorkspacePath($0.path) }.joined(separator: ",")
            }.joined(separator: ";")
        } else {
            paneTabPaths = savedTab.panePaths.map { normalizedWorkspacePath($0) }.joined(separator: ";")
        }
        return "\(savedTab.layout.rawValue)#\(savedTab.syncBrowsing)#\(savedTab.customTitle ?? "")#\(paths)#\(paneTabPaths)"
    }

    private func recordReplacedTabsToClosedHistory(outgoingTabs: [WindowTab], incomingFingerprints: Set<String>) {
        guard !outgoingTabs.isEmpty else { return }
        var seenFingerprints = incomingFingerprints
        for entry in closedTabHistory {
            if case .windowTab(let existingTab) = entry {
                seenFingerprints.insert(tabHistoryFingerprint(for: existingTab))
            }
        }
        for tab in outgoingTabs {
            let fingerprint = tabHistoryFingerprint(for: tab)
            guard seenFingerprints.insert(fingerprint).inserted else { continue }
            recordClosedTabSnapshot(tab)
        }
    }

    private func restoreLiveTabs(from snapshot: WorkspaceLiveSnapshot) {
        guard !snapshot.tabs.isEmpty else { return }
        performBatch {
            let restored = snapshot.tabs.map { clonedTabWithFreshIDs($0, clearPin: false, preserveHistory: true) }
            tabs = restored
            let safeIndex = max(0, min(snapshot.activeTabIndex, restored.count - 1))
            activeTabID = restored[safe: safeIndex]?.id ?? restored.first?.id
            emit(.tabs)
            emit(.layout)
        }
    }

    @discardableResult
    public func activateWorkspace(id: UUID) -> SavedWorkspace? {
        activateWorkspaceWithDetails(id: id, outgoingWindowLayout: nil, useStashedTabs: true, postDefaultStatus: true)?.workspace
    }

    @discardableResult
    public func activateWorkspaceWithDetails(
        id: UUID,
        outgoingWindowLayout: WorkspaceWindowLayout? = nil,
        useStashedTabs: Bool = true,
        postDefaultStatus: Bool = true
    ) -> WorkspaceActivationResult? {
        guard let ws = settings.workspaces.first(where: { $0.id == id }) else { return nil }
        return performBatch {
            let previousWorkspaceID = settings.activeWorkspaceID
            let outgoingTabs = tabs
            let isSwitchingToDifferentWorkspace = (previousWorkspaceID != ws.id)
            var didCaptureUndo = false
            var didStashOutgoing = false

            if !outgoingTabs.isEmpty,
                let previousSnapshot = captureLiveWorkspaceSnapshot(windowLayout: outgoingWindowLayout)
            {
                if isSwitchingToDifferentWorkspace, let previousWorkspaceID {
                    storeStashedWorkspaceSnapshot(previousSnapshot, for: previousWorkspaceID)
                    didStashOutgoing = true
                } else if !isSwitchingToDifferentWorkspace {
                    removeStashedWorkspaceState(for: ws.id)
                }
                lastWorkspaceTransitionUndo = WorkspaceTransitionUndoRecord(
                    kind: .switchWorkspace,
                    previousSnapshot: previousSnapshot,
                    targetWorkspaceID: ws.id
                )
                didCaptureUndo = true
            }

            updateSettings { $0.activeWorkspaceID = ws.id }

            let restoredFromStash: Bool
            let restoredWindowLayout: WorkspaceWindowLayout?
            if isSwitchingToDifferentWorkspace,
                useStashedTabs,
                let stashed = stashedWorkspaceStates[ws.id],
                !stashed.tabs.isEmpty
            {
                if !didStashOutgoing {
                    let incomingFingerprints = Set(stashed.tabs.map { tabHistoryFingerprint(for: $0) })
                    recordReplacedTabsToClosedHistory(outgoingTabs: outgoingTabs, incomingFingerprints: incomingFingerprints)
                }
                restoreLiveTabs(from: stashed)
                restoredFromStash = true
                restoredWindowLayout = stashed.windowLayout ?? ws.windowLayout
            } else {
                if !didStashOutgoing {
                    let incomingFingerprints = Set(ws.tabs.map { tabHistoryFingerprint(for: $0) })
                    recordReplacedTabsToClosedHistory(outgoingTabs: outgoingTabs, incomingFingerprints: incomingFingerprints)
                }
                restoreTabs(from: ws.tabs, activeTabIndex: ws.windowLayout?.activeTabIndex ?? 0)
                restoredFromStash = false
                restoredWindowLayout = ws.windowLayout
            }

            emit(.workspace)
            if postDefaultStatus {
                let statusText: String
                if restoredFromStash {
                    statusText = String(
                        format: GotooL10n.text(
                            "workspace.status.switchedRestoredStashedFormat",
                            defaultValue: "Switched to workspace \"%@\" (restored stashed tabs)"
                        ),
                        ws.name
                    )
                } else {
                    statusText = String(
                        format: GotooL10n.text(
                            "workspace.status.switchedFormat",
                            defaultValue: "Switched to workspace \"%@\""
                        ),
                        ws.name
                    )
                }
                let undoAction: StatusAction? =
                    didCaptureUndo
                    ? StatusAction(title: GotooL10n.text("common.undo", defaultValue: "Undo")) { [weak self] in
                        self?.undoWorkspaceTransition()
                    }
                    : nil
                setStatus(statusText, severity: .info, category: .general, action: undoAction, announce: true)
            }
            return WorkspaceActivationResult(
                workspace: ws,
                restoredFromStash: restoredFromStash,
                restoredWindowLayout: restoredWindowLayout,
                didCaptureUndo: didCaptureUndo
            )
        }
    }

    internal func setTabsForTesting(_ newTabs: [WindowTab], activeID: UUID? = nil) {
        tabs = newTabs
        if let activeID {
            activeTabID = activeID
        }
    }

    public func revertToWorkspaceSnapshot(
        tabs savedTabs: [SavedWorkspaceTab],
        activeTabIndex: Int = 0,
        outgoingWindowLayout: WorkspaceWindowLayout? = nil,
        recordTransitionUndo: Bool = true,
        clearActiveWorkspaceStash: Bool = true
    ) {
        guard !savedTabs.isEmpty else { return }
        performBatch {
            let outgoingTabs = tabs
            if !outgoingTabs.isEmpty {
                if recordTransitionUndo,
                    let previousSnapshot = captureLiveWorkspaceSnapshot(windowLayout: outgoingWindowLayout)
                {
                    lastWorkspaceTransitionUndo = WorkspaceTransitionUndoRecord(
                        kind: .restoreWorkspace,
                        previousSnapshot: previousSnapshot,
                        targetWorkspaceID: settings.activeWorkspaceID
                    )
                }
                if clearActiveWorkspaceStash, let activeID = settings.activeWorkspaceID {
                    removeStashedWorkspaceState(for: activeID)
                }
                let incomingFingerprints = Set(savedTabs.map { tabHistoryFingerprint(for: $0) })
                recordReplacedTabsToClosedHistory(outgoingTabs: outgoingTabs, incomingFingerprints: incomingFingerprints)
            }
            restoreTabs(from: savedTabs, activeTabIndex: activeTabIndex)
            emit(.workspace)
        }
    }

    @discardableResult
    public func undoWorkspaceTransition(outgoingWindowLayout: WorkspaceWindowLayout? = nil) -> WorkspaceTransitionUndoRecord? {
        guard let record = lastWorkspaceTransitionUndo else { return nil }
        lastWorkspaceTransitionUndo = nil
        return performBatch {
            if record.kind == .switchWorkspace,
                let currentWorkspaceID = settings.activeWorkspaceID,
                currentWorkspaceID != record.previousSnapshot.workspaceID,
                let currentSnapshot = captureLiveWorkspaceSnapshot(windowLayout: outgoingWindowLayout)
            {
                storeStashedWorkspaceSnapshot(currentSnapshot, for: currentWorkspaceID)
            }

            if record.kind == .switchWorkspace {
                let targetID = record.previousSnapshot.workspaceID
                let resolvedActiveID: UUID?
                if let targetID, settings.workspaces.contains(where: { $0.id == targetID }) {
                    resolvedActiveID = targetID
                } else {
                    resolvedActiveID = nil
                }
                updateSettings { $0.activeWorkspaceID = resolvedActiveID }
            }

            restoreLiveTabs(from: record.previousSnapshot)
            emit(.workspace)
            return record
        }
    }

    @discardableResult
    public func deleteWorkspace(id: UUID) -> DeletedWorkspaceUndoRecord? {
        if let sharedParent {
            let record = sharedParent.deleteWorkspace(id: id)
            removeStashedWorkspaceState(for: id)
            return record
        }
        guard let idx = settings.workspaces.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = settings.workspaces[idx]
        let wasActive = (settings.activeWorkspaceID == id)
        let record = DeletedWorkspaceUndoRecord(workspace: removed, originalIndex: idx, wasActive: wasActive)
        _lastDeletedWorkspaceUndo = record
        removeStashedWorkspaceState(for: id)
        updateSettings { s in
            s.workspaces.removeAll { $0.id == id }
            if s.activeWorkspaceID == id {
                s.activeWorkspaceID = nil
            }
        }
        rebuildSidebarNodes()
        emit(.workspace)
        return record
    }

    @discardableResult
    public func undoDeleteWorkspace(expectedWorkspaceID: UUID? = nil) -> SavedWorkspace? {
        if let sharedParent {
            return sharedParent.undoDeleteWorkspace(expectedWorkspaceID: expectedWorkspaceID)
        }
        guard let record = _lastDeletedWorkspaceUndo else { return nil }
        if let expectedWorkspaceID, record.workspace.id != expectedWorkspaceID {
            return nil
        }
        _lastDeletedWorkspaceUndo = nil
        updateSettings { s in
            s.workspaces.removeAll { $0.id == record.workspace.id }
            let clampedIndex = max(0, min(record.originalIndex, s.workspaces.count))
            s.workspaces.insert(record.workspace, at: clampedIndex)
            if record.wasActive {
                s.activeWorkspaceID = record.workspace.id
            }
        }
        rebuildSidebarNodes()
        emit(.workspace)
        return record.workspace
    }

    public func searchWorkspaces(query: String) -> [SavedWorkspace] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return settings.workspaces }
        return settings.workspaces.filter { ws in
            if ws.name.lowercased().contains(q) { return true }
            for tab in ws.tabs {
                if let title = tab.customTitle, title.lowercased().contains(q) {
                    return true
                }
                for path in tab.panePaths {
                    if path.lowercased().contains(q) { return true }
                    if URL(fileURLWithPath: path).lastPathComponent.lowercased().contains(q) {
                        return true
                    }
                }
            }
            return false
        }
    }

    public func workspaceChangeSummary(
        against savedTabs: [SavedWorkspaceTab],
        savedLayout: WorkspaceWindowLayout?,
        currentLayout: WorkspaceWindowLayout
    ) -> WorkspaceChangeSummary {
        let currentTabs = currentWorkspaceTabsSnapshot()
        let tabDelta = currentTabs.count - savedTabs.count

        func normalizedPath(_ raw: String) -> String {
            if raw.contains("://"), let url = URL(string: raw), !url.isFileURL {
                return raw
            }
            return URL(fileURLWithPath: raw).standardizedFileURL.path
        }

        var paneLayoutChanged = false
        var pathOrViewChanged = false
        for (cur, sav) in zip(currentTabs, savedTabs) {
            if cur.layout != sav.layout || cur.syncBrowsing != sav.syncBrowsing {
                paneLayoutChanged = true
            }
            if cur.panePaths.map(normalizedPath) != sav.panePaths.map(normalizedPath)
                || cur.customTitle != sav.customTitle
                || cur.tintColor != sav.tintColor
                || cur.paneTabs != sav.paneTabs
                || cur.activePaneTabIndices != sav.activePaneTabIndices
            {
                pathOrViewChanged = true
            }
            if !sav.viewModes.isEmpty && Array(cur.viewModes.prefix(sav.viewModes.count)) != sav.viewModes {
                pathOrViewChanged = true
            }
        }

        var windowLayoutChanged = false
        if let savedLayout {
            if savedLayout.showSidebar != currentLayout.showSidebar
                || (savedLayout.showSidebar && savedLayout.sidebarCompactRail != currentLayout.sidebarCompactRail)
                || savedLayout.showPreview != currentLayout.showPreview
                || (savedLayout.showPreview && savedLayout.previewCompactWidth != currentLayout.previewCompactWidth)
                || savedLayout.rightPanelMode != currentLayout.rightPanelMode
                || savedLayout.showStash != currentLayout.showStash
                || (savedLayout.showSidebar && abs(savedLayout.sidebarWidth - currentLayout.sidebarWidth) > 6.0)
                || (savedLayout.showPreview && abs(savedLayout.previewWidth - currentLayout.previewWidth) > 6.0)
            {
                windowLayoutChanged = true
            }
            if let savedFrame = savedLayout.windowFrame,
                let currentFrame = currentLayout.windowFrame,
                !savedFrame.isApproximatelyEqual(to: currentFrame, tolerance: 8.0)
            {
                windowLayoutChanged = true
            }
        }

        let hasChanges = tabDelta != 0 || paneLayoutChanged || pathOrViewChanged || windowLayoutChanged
        return WorkspaceChangeSummary(
            hasChanges: hasChanges,
            tabDelta: tabDelta,
            paneLayoutChanged: paneLayoutChanged,
            pathOrViewChanged: pathOrViewChanged,
            windowLayoutChanged: windowLayoutChanged
        )
    }

    public func saveTabGroup(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let savedTabs = currentWorkspaceTabsSnapshot()
        updateSettings { s in
            s.tabGroups.removeAll { $0.name == trimmed }
            s.tabGroups.append(SavedTabGroup(name: trimmed, tabs: savedTabs))
        }
        setStatus("已保存标签页组「\(trimmed)」", severity: .success)
    }

    public func restoreTabGroup(id: UUID) {
        guard let grp = settings.tabGroups.first(where: { $0.id == id }) else { return }
        performBatch {
            restoreTabs(from: grp.tabs)
            setStatus("已恢复标签页组「\(grp.name)」", severity: .info)
        }
    }

    private func makeRestoredPane(from savedPath: String, viewMode: ViewMode, home: URL) -> PaneState {
        if let cloudURL = URL(string: savedPath),
            let parsed = CloudLocationURL.parse(cloudURL)
        {
            var pane = makeInitialPane(url: cloudURL, viewMode: viewMode)
            pane.activeCloudAccountID = parsed.accountID
            pane.cloudFolderID = parsed.remoteID
            if let account = cloudAccount(id: parsed.accountID) {
                let rootCrumb = CloudBreadcrumb(id: account.rootFolderID, name: account.displayName)
                if parsed.remoteID == account.rootFolderID {
                    pane.cloudBreadcrumbs = [rootCrumb]
                } else if parsed.remoteID == GoogleDriveClient.sharedDrivesVirtualID {
                    pane.cloudBreadcrumbs = [rootCrumb, CloudBreadcrumb(id: parsed.remoteID, name: "共享云端硬盘")]
                } else {
                    pane.cloudBreadcrumbs = [rootCrumb, CloudBreadcrumb(id: parsed.remoteID, name: parsed.remoteID)]
                }
            } else {
                pane.cloudBreadcrumbs = [CloudBreadcrumb(id: parsed.remoteID, name: parsed.remoteID)]
            }
            return pane
        }
        let url = URL(fileURLWithPath: savedPath)
        let resolvedURL = FileManager.default.fileExists(atPath: url.path) ? url : home
        return makeInitialPane(url: resolvedURL, viewMode: viewMode)
    }

    private func makeRestoredPaneTabItem(from saved: SavedPaneTab, home: URL) -> PaneTabItem {
        if let cloudURL = URL(string: saved.path),
            let parsed = CloudLocationURL.parse(cloudURL)
        {
            var breadcrumbs: [CloudBreadcrumb]
            if let account = cloudAccount(id: parsed.accountID) {
                let rootCrumb = CloudBreadcrumb(id: account.rootFolderID, name: account.displayName)
                if parsed.remoteID == account.rootFolderID {
                    breadcrumbs = [rootCrumb]
                } else if parsed.remoteID == GoogleDriveClient.sharedDrivesVirtualID {
                    breadcrumbs = [rootCrumb, CloudBreadcrumb(id: parsed.remoteID, name: "共享云端硬盘")]
                } else {
                    breadcrumbs = [rootCrumb, CloudBreadcrumb(id: parsed.remoteID, name: parsed.remoteID)]
                }
            } else {
                breadcrumbs = [CloudBreadcrumb(id: parsed.remoteID, name: parsed.remoteID)]
            }
            return PaneTabItem(
                currentURL: cloudURL,
                customTitle: saved.customTitle,
                tintColor: saved.tintColor,
                activeCloudAccountID: parsed.accountID,
                cloudFolderID: parsed.remoteID,
                cloudBreadcrumbs: breadcrumbs,
                isPinned: saved.isPinned,
                isLocked: saved.isLocked
            )
        }
        let url = URL(fileURLWithPath: saved.path)
        let resolvedURL = FileManager.default.fileExists(atPath: url.path) ? url : home
        return PaneTabItem(
            currentURL: resolvedURL,
            customTitle: saved.customTitle,
            tintColor: saved.tintColor,
            isPinned: saved.isPinned,
            isLocked: saved.isLocked
        )
    }

    private func restoreTabs(from saved: [SavedWorkspaceTab], activeTabIndex: Int = 0) {
        guard !saved.isEmpty else { return }
        performBatch {
            var restored: [WindowTab] = []
            let home = FileManager.default.homeDirectoryForCurrentUser
            for item in saved {
                var panes: [PaneState] = []
                for (idx, path) in item.panePaths.enumerated() {
                    let mode = item.viewModes[safe: idx] ?? settings.defaultViewMode
                    var pane = makeRestoredPane(from: path, viewMode: mode, home: home)
                    if let savedTabsForPane = item.paneTabs?[safe: idx], !savedTabsForPane.isEmpty {
                        let restoredPaneTabs = savedTabsForPane.map { makeRestoredPaneTabItem(from: $0, home: home) }
                        let activeIdx = item.activePaneTabIndices?[safe: idx] ?? 0
                        pane.paneTabs = restoredPaneTabs
                        pane.activePaneTabID = restoredPaneTabs[safe: activeIdx]?.id ?? restoredPaneTabs[0].id
                    }
                    panes.append(pane)
                }
                if panes.isEmpty {
                    panes.append(makeInitialPane(url: home))
                }
                while panes.count < item.layout.paneCount {
                    let mode = item.viewModes[safe: panes.count] ?? settings.defaultViewMode
                    if let last = panes.last {
                        let fallbackPath = last.currentURL.isFileURL ? last.currentURL.path : last.currentURL.absoluteString
                        panes.append(makeRestoredPane(from: fallbackPath, viewMode: mode, home: home))
                    } else {
                        panes.append(makeInitialPane(url: home, viewMode: mode))
                    }
                }
                let activePaneID = panes[safe: item.activePaneIndex]?.id ?? panes.first?.id
                restored.append(
                    WindowTab(
                        customTitle: item.customTitle,
                        tintColor: item.tintColor,
                        isPinned: item.isPinned,
                        layout: item.layout,
                        panes: panes,
                        activePaneID: activePaneID,
                        syncBrowsing: item.syncBrowsing
                    ))
            }
            tabs = restored
            activeTabID = restored[safe: activeTabIndex]?.id ?? restored.first?.id
            emit(.tabs)
            emit(.layout)
        }
    }

    public func recordRecentLocation(_ url: URL) {
        if let sharedParent {
            sharedParent.recordRecentLocation(url)
            return
        }
        guard url.isFileURL else { return }
        let previous = settings.recentLocations
        settings.recordRecent(path: url.path)
        guard settings.recentLocations != previous else { return }

        if !recentSidebarRebuildScheduled {
            recentSidebarRebuildScheduled = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.recentSidebarRebuildScheduled = false
                    self.rebuildSidebarNodes()
                }
            }
        }
        scheduleDeferredSettingsSave()
    }

    /// Cancels any pending debounced settings save, synchronously persists dirty settings if needed,
    /// and drains `SettingsStore`'s serial I/O queue before returning.
    @discardableResult
    public func flushPendingSettingsSaveSync() -> Bool {
        if let sharedParent {
            return sharedParent.flushPendingSettingsSaveSync()
        }
        deferredSettingsSaveWork?.cancel()
        deferredSettingsSaveWork = nil
        var wrote = true
        if hasDirtySettingsSave {
            hasDirtySettingsSave = false
            wrote = SettingsStore.save(settings, to: settingsURL)
        }
        SettingsStore.flushPendingWrites()
        return wrote
    }

    private func scheduleDeferredSettingsSave() {
        hasDirtySettingsSave = true
        deferredSettingsSaveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.deferredSettingsSaveWork = nil
                guard self.hasDirtySettingsSave else { return }
                self.hasDirtySettingsSave = false
                let snapshot = self.settings
                let url = self.settingsURL
                SettingsStore.saveAsync(snapshot, to: url)
            }
        }
        deferredSettingsSaveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settingsSaveDebounceInterval, execute: work)
    }

    // MARK: - 暂存架 (Stash Shelf)

    public func addToStash(
        _ entries: [FileEntry],
        origin: StashOrigin = .manual,
        silent: Bool = false,
        now: Date = Date()
    ) {
        if let sharedParent {
            sharedParent.addToStash(entries, origin: origin, silent: silent, now: now)
            return
        }
        var added = 0
        for entry in entries.reversed() {
            if let existingIdx = stashItems.firstIndex(where: { $0.id == entry.id }) {
                stashItems.remove(at: existingIdx)
            } else {
                added += 1
            }
            let item = StashItem(
                entry: entry,
                addedAt: now,
                lastInteractedAt: now,
                origin: origin
            )
            stashItems.insert(item, at: 0)
        }
        emit(.stash)
        if !silent {
            setStatus("已添加 \(added) 项到暂存架（共 \(stashItems.count) 项）", severity: .info)
        }
    }

    public func touchStashInteraction(now: Date = Date()) {
        if let sharedParent {
            sharedParent.touchStashInteraction(now: now)
            return
        }
        guard !stashItems.isEmpty else { return }
        for idx in stashItems.indices {
            stashItems[idx].lastInteractedAt = now
        }
    }

    @discardableResult
    public func pruneExpiredStashItems(
        now: Date = Date(),
        maxAge: TimeInterval? = nil,
        verifyLocalFileExists: Bool = true
    ) -> Int {
        if let sharedParent {
            return sharedParent.pruneExpiredStashItems(
                now: now,
                maxAge: maxAge,
                verifyLocalFileExists: verifyLocalFileExists
            )
        }
        guard !stashItems.isEmpty else { return 0 }
        let effectiveMaxAge: TimeInterval? = {
            if let maxAge { return maxAge > 0 ? maxAge : nil }
            let mins = settings.stashAutoExpireMinutes
            return mins > 0 ? TimeInterval(mins * 60) : nil
        }()

        let before = stashItems.count
        let fm = FileManager.default
        stashItems.removeAll { item in
            if verifyLocalFileExists && !item.entry.isRemote && item.entry.url.isFileURL {
                if !fm.fileExists(atPath: item.entry.url.path) {
                    return true
                }
            }
            if let effectiveMaxAge, now.timeIntervalSince(item.lastInteractedAt) >= effectiveMaxAge {
                return true
            }
            return false
        }
        let removed = before - stashItems.count
        if removed > 0 {
            emit(.stash)
        }
        return removed
    }

    public func removeFromStash(id: String) {
        if let sharedParent {
            sharedParent.removeFromStash(id: id)
            return
        }
        stashItems.removeAll { $0.id == id }
        emit(.stash)
    }

    public func clearStash() {
        if let sharedParent {
            sharedParent.clearStash()
            return
        }
        stashItems.removeAll()
        emit(.stash)
    }

    // MARK: - 云端存储账号管理

    public func cloudAccount(id: UUID) -> CloudDriveAccount? {
        settings.cloudAccounts.first(where: { $0.id == id })
    }

    public func saveCloudAccount(_ account: CloudDriveAccount) {
        if let sharedParent {
            sharedParent.saveCloudAccount(account)
            return
        }
        updateSettings { s in
            if let idx = s.cloudAccounts.firstIndex(where: { $0.id == account.id }) {
                s.cloudAccounts[idx] = account
            } else {
                s.cloudAccounts.append(account)
            }
        }
        if let quota = account.lastQuota {
            cloudQuotas[account.id] = quota
        }
        rebuildSidebarNodes()
    }

    public func deleteCloudAccount(id: UUID) {
        if let sharedParent {
            sharedParent.deleteCloudAccount(id: id)
            return
        }
        if let existing = cloudAccount(id: id) {
            cloudDriveService.signOutAccount(existing)
        }
        let colorKey = "cloud:\(id.uuidString)"
        updateSettings { s in
            s.cloudAccounts.removeAll { $0.id == id }
            s.locationColors.removeValue(forKey: colorKey)
        }
        cloudQuotas.removeValue(forKey: id)
        sessionLocationColors.removeValue(forKey: colorKey)
        rebuildSidebarNodes()
        emit(.tabs)
    }

    public func refreshCloudQuota(for accountID: UUID) {
        if let sharedParent {
            sharedParent.refreshCloudQuota(for: accountID)
            return
        }
        guard let account = cloudAccount(id: accountID) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.cloudDriveService.fetchQuota(account: account)
            switch result {
            case .success(let quota):
                self.cloudQuotas[accountID] = quota
                self.updateSettings { s in
                    if let idx = s.cloudAccounts.firstIndex(where: { $0.id == accountID }) {
                        s.cloudAccounts[idx].lastQuota = quota
                    }
                }
                self.rebuildSidebarNodes()
                self.emit(.status)
            case .failure(let err):
                self.setStatus("刷新云端配额失败：\(err.message)", severity: .error)
            }
        }
    }

    // MARK: - 位置标识与位置颜色 (C6)

    public func locationKey(forPane pane: PaneState) -> String? {
        if let cloudID = pane.activeCloudAccountID {
            return "cloud:\(cloudID.uuidString)"
        }
        if let serverID = pane.activeServerID {
            return "server:\(serverID.uuidString)"
        }
        guard pane.currentURL.isFileURL else { return nil }
        let panePath = pane.currentURL.standardizedFileURL.path
        let matched =
            cachedVolumeInfos
            .filter { vol in
                let volPath = vol.url.standardizedFileURL.path
                if volPath == "/" {
                    return panePath.hasPrefix("/")
                }
                return panePath == volPath || panePath.hasPrefix(volPath + "/")
            }
            .max { lhs, rhs in
                lhs.url.standardizedFileURL.path.count < rhs.url.standardizedFileURL.path.count
            }
        guard let matched, !matched.isStartupDisk else { return nil }
        return matched.locationKey
    }

    public func locationColorHex(forLocationKey key: String) -> String? {
        settings.locationColors[key] ?? sessionLocationColors[key]
    }

    public func setLocationColor(_ hex: String?, forLocationKey key: String) {
        if let sharedParent {
            sharedParent.setLocationColor(hex, forLocationKey: key)
            return
        }
        let trimmed = hex?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHex = (trimmed?.isEmpty == false) ? trimmed : nil
        if key.hasPrefix("volume-session:") {
            if let cleanHex {
                sessionLocationColors[key] = cleanHex
            } else {
                sessionLocationColors.removeValue(forKey: key)
            }
        } else {
            updateSettings { s in
                if let cleanHex {
                    s.locationColors[key] = cleanHex
                } else {
                    s.locationColors.removeValue(forKey: key)
                }
            }
        }
        rebuildSidebarNodes()
        emit(.tabs)
    }

    // MARK: - 服务器配置

    public func saveServer(_ config: ServerConnectionConfig, password: String?) {
        if let sharedParent {
            sharedParent.saveServer(config, password: password)
            return
        }
        let previous = settings.savedServers.first(where: { $0.id == config.id })
        updateSettings { s in
            s.savedServers.removeAll { $0.id == config.id }
            s.savedServers.append(config)
        }
        if let previous, previous.kind == .webdav {
            NetworkService.invalidateWebDAVSessions(for: previous)
        }
        if config.kind == .webdav {
            NetworkService.invalidateWebDAVSessions(for: config)
        }
        if previous != nil || config.kind == .sftp || config.kind == .ssh {
            NetworkService.disconnectSFTP(serverID: config.id)
        }
        if let password, !password.isEmpty {
            KeychainHelper.savePassword(password, account: config.id.uuidString)
        }
        rebuildSidebarNodes()
    }

    public func deleteServer(id: UUID) {
        if let sharedParent {
            sharedParent.deleteServer(id: id)
            return
        }
        let removed = settings.savedServers.first(where: { $0.id == id })
        let colorKey = "server:\(id.uuidString)"
        updateSettings {
            $0.savedServers.removeAll { $0.id == id }
            $0.locationColors.removeValue(forKey: colorKey)
        }
        if let removed, removed.kind == .webdav {
            NetworkService.invalidateWebDAVSessions(for: removed)
        }
        sessionLocationColors.removeValue(forKey: colorKey)
        KeychainHelper.deletePassword(account: id.uuidString)
        KeychainHelper.deleteProxyPassword(for: id)
        NetworkService.disconnectSFTP(serverID: id)
        rebuildSidebarNodes()
        emit(.tabs)
    }

    @discardableResult
    public func importServers(
        _ candidates: [ImportedServerCandidate],
        duplicatePolicy: BookmarkDuplicatePolicy,
        savePasswords: Bool,
        targetGroupPrefix: [String] = []
    ) -> BookmarkImportPlanResult {
        if let sharedParent {
            return sharedParent.importServers(
                candidates,
                duplicatePolicy: duplicatePolicy,
                savePasswords: savePasswords,
                targetGroupPrefix: targetGroupPrefix
            )
        }
        let plan = ServerBookmarkImporter.applyImport(
            existing: settings.savedServers,
            candidates: candidates,
            policy: duplicatePolicy,
            savePasswords: savePasswords,
            targetGroupPrefix: targetGroupPrefix
        )
        let previousWebDAV = settings.savedServers.filter { $0.kind == .webdav }
        updateSettings { s in
            s.savedServers = plan.mergedServers
        }
        for srv in previousWebDAV {
            NetworkService.invalidateWebDAVSessions(for: srv)
        }
        if savePasswords {
            for item in plan.passwordsToSave where !item.password.isEmpty {
                KeychainHelper.savePassword(item.password, account: item.serverID.uuidString)
            }
        }
        rebuildSidebarNodes()
        emit(.tabs)
        setStatus(
            BookmarkImportOutcomeFormatter.summary(for: plan),
            severity: BookmarkImportOutcomeFormatter.statusSeverity(for: plan),
            category: .remoteServer
        )
        return plan
    }

    public static func buildGroupedServerSidebarNodes(
        items: [(server: ServerConnectionConfig, node: SidebarNode)]
    ) -> [SidebarNode] {
        final class GroupBucket {
            let name: String
            let path: [String]
            var subGroups: [String: GroupBucket] = [:]
            var servers: [SidebarNode] = []

            init(name: String, path: [String]) {
                self.name = name
                self.path = path
            }

            func totalServerCount() -> Int {
                servers.count + subGroups.values.reduce(0) { $0 + $1.totalServerCount() }
            }

            func toSidebarNode() -> SidebarNode {
                let sortedSubGroupNodes = subGroups.values
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    .map { $0.toSidebarNode() }
                let count = totalServerCount()
                let groupID = "srvgrp-\(path.map { $0.lowercased() }.joined(separator: "/"))"
                return SidebarNode(
                    id: groupID,
                    kind: .serverGroup,
                    title: name,
                    iconName: "folder",
                    subtitle: "\(count)",
                    serverGroupPath: path,
                    children: sortedSubGroupNodes + servers
                )
            }
        }

        var rootBuckets: [String: GroupBucket] = [:]
        var ungroupedNodes: [SidebarNode] = []

        for item in items {
            let normalizedPath = ServerConnectionConfig.normalizeGroupPath(item.server.groupPath)
            guard !normalizedPath.isEmpty else {
                ungroupedNodes.append(item.node)
                continue
            }
            var currentBucket: GroupBucket?
            var prefix: [String] = []
            for (depth, segment) in normalizedPath.enumerated() {
                prefix.append(segment)
                let key = segment.lowercased()
                if depth == 0 {
                    if let existing = rootBuckets[key] {
                        currentBucket = existing
                    } else {
                        let created = GroupBucket(name: segment, path: prefix)
                        rootBuckets[key] = created
                        currentBucket = created
                    }
                } else if let parent = currentBucket {
                    if let existing = parent.subGroups[key] {
                        currentBucket = existing
                    } else {
                        let created = GroupBucket(name: segment, path: prefix)
                        parent.subGroups[key] = created
                        currentBucket = created
                    }
                }
            }
            currentBucket?.servers.append(item.node)
        }

        let sortedGroupNodes = rootBuckets.values
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { $0.toSidebarNode() }
        return sortedGroupNodes + ungroupedNodes
    }

    // MARK: - 快捷键自定义

    public func binding(for action: ShortcutActionID) -> KeyBinding {
        ShortcutRegistry.effectiveBinding(
            for: action,
            preset: settings.shortcutPreset,
            custom: settings.customShortcuts
        )
    }

    public func setShortcut(_ binding: KeyBinding?, for action: ShortcutActionID, clearConflictingAction: ShortcutActionID? = nil) {
        if let sharedParent {
            sharedParent.setShortcut(binding, for: action, clearConflictingAction: clearConflictingAction)
            return
        }
        updateSettings { s in
            if let conflictID = clearConflictingAction {
                s.customShortcuts[conflictID.rawValue] = KeyBinding(key: "", modifiers: [])
            }
            if let binding, binding != ShortcutRegistry.defaultBinding(for: action, preset: s.shortcutPreset) {
                s.customShortcuts[action.rawValue] = binding
            } else {
                s.customShortcuts.removeValue(forKey: action.rawValue)
            }
        }
        emit(.shortcuts)
    }

    public func setShortcutPreset(_ preset: ShortcutPreset) {
        if let sharedParent {
            sharedParent.setShortcutPreset(preset)
            return
        }
        guard settings.shortcutPreset != preset else { return }
        updateSettings { s in
            s.shortcutPreset = preset
            var sanitized = s.customShortcuts
            for (rawKey, binding) in s.customShortcuts {
                guard let action = ShortcutActionID(rawValue: rawKey) else {
                    sanitized.removeValue(forKey: rawKey)
                    continue
                }
                if binding.keyEquivalent.isEmpty || binding == ShortcutRegistry.defaultBinding(for: action, preset: preset) {
                    sanitized.removeValue(forKey: rawKey)
                }
            }
            for rawKey in sanitized.keys.sorted() {
                guard let binding = sanitized[rawKey], let action = ShortcutActionID(rawValue: rawKey) else {
                    continue
                }
                if ShortcutRegistry.findConflict(for: binding, excluding: action, preset: preset, custom: sanitized) != nil {
                    sanitized.removeValue(forKey: rawKey)
                }
            }
            s.customShortcuts = sanitized
        }
        emit(.shortcuts)
    }

    public func resetAllShortcuts() {
        if let sharedParent {
            sharedParent.resetAllShortcuts()
            return
        }
        updateSettings { $0.customShortcuts.removeAll() }
        emit(.shortcuts)
    }

    // MARK: - 侧栏树构建

    public func applySyncPresets(_ presets: [SyncPreset], rebuildSidebar: Bool = true) {
        if let sharedParent {
            sharedParent.applySyncPresets(presets, rebuildSidebar: rebuildSidebar)
            return
        }
        syncPresets = presets
        if rebuildSidebar {
            rebuildSidebarNodes()
        }
    }

    public func updateSyncletProgress(presetID: UUID, text: String?) {
        if let sharedParent {
            sharedParent.updateSyncletProgress(presetID: presetID, text: text)
            return
        }
        latestSyncletProgressUpdate = SyncletProgressUpdate(presetID: presetID, text: text)
        applySyncletProgressToSidebarNodes(presetID: presetID, text: text)
        emit(.syncletProgress)
    }

    private func applySyncletProgressToSidebarNodes(presetID: UUID, text: String?) {
        let resolvedText = text ?? GotooL10n.text("synclet.status.syncing", defaultValue: "Syncing…")
        func updateMatching(in nodes: [SidebarNode]) {
            for node in nodes {
                if node.kind == .synclet && node.syncPresetID == presetID {
                    node.subtitle = resolvedText
                }
                if !node.children.isEmpty {
                    updateMatching(in: node.children)
                }
            }
        }
        updateMatching(in: sidebarNodes)
    }

    public func reloadSyncPresets(rebuildSidebar: Bool = true) {
        if let sharedParent {
            sharedParent.reloadSyncPresets(rebuildSidebar: rebuildSidebar)
            return
        }
        if let cached = SyncPresetStore.cachedPresets(for: syncPresetFileURL) {
            syncPresets = cached
            if rebuildSidebar {
                rebuildSidebarNodes()
            }
        } else {
            refreshSyncPresetsFromDiskAsync(rebuildSidebar: rebuildSidebar)
        }
    }

    private func refreshSyncPresetsFromDiskAsync(rebuildSidebar: Bool) {
        syncPresetLoadGeneration &+= 1
        let generation = syncPresetLoadGeneration
        let targetURL = syncPresetFileURL
        syncPresetLoadTask?.cancel()
        syncPresetLoadTask = Task { @MainActor [weak self] in
            if SyncletService.shared.presetFileURL.standardizedFileURL == targetURL.standardizedFileURL {
                await SyncletService.shared.awaitPendingWrites()
            }
            let loaded = await SyncPresetPersistenceActor.shared.loadAll(from: targetURL)
            guard let self,
                !Task.isCancelled,
                self.syncPresetLoadGeneration == generation,
                self.syncPresetFileURL.standardizedFileURL == targetURL.standardizedFileURL
            else { return }
            let changed = self.syncPresets != loaded
            self.syncPresets = loaded
            if rebuildSidebar && (changed || !loaded.isEmpty) {
                self.rebuildSidebarNodes()
            }
        }
    }

    public func rebuildSidebarNodes() {
        var missingCachedPaths = false
        func pathExists(_ path: String) -> Bool {
            if let cached = cachedPathExists[path] { return cached }
            missingCachedPaths = true
            return true
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let filter = sidebarFilter.trimmingCharacters(in: .whitespacesAndNewlines)

        func matches(_ text: String) -> Bool {
            filter.isEmpty || text.localizedCaseInsensitiveContains(filter)
        }

        let hiddenItemSet = Set(settings.hiddenSidebarItemIDs)
        let showHiddenItems = settings.showHiddenSidebarItems

        // 1. 收藏与常用位置（含 Finder 常用目录、同步的 Finder 自定义收藏与用户书签）
        let desktopURL = home.appendingPathComponent("Desktop")
        let docsURL = home.appendingPathComponent("Documents")
        let downloadsURL = home.appendingPathComponent("Downloads")
        let appsURL = URL(fileURLWithPath: "/Applications")
        let picturesURL = home.appendingPathComponent("Pictures")
        let moviesURL = home.appendingPathComponent("Movies")
        let musicURL = home.appendingPathComponent("Music")
        let trashURL = home.appendingPathComponent(".Trash")

        var leadingFavChildren: [SidebarNode] = []
        if settings.openHomeOnNewWindow || settings.openHomeOnNewTab {
            leadingFavChildren.append(
                SidebarNode(
                    id: "loc-home-start",
                    kind: .location,
                    title: HomeLocationURL.localizedTitle,
                    iconName: "sparkles.rectangle.stack",
                    path: HomeLocationURL.startURL.absoluteString
                )
            )
        }
        var reorderableFavChildren: [SidebarNode] = [
            SidebarNode(id: "loc-home", kind: .location, title: "主目录", iconName: "house.fill", path: home.path),
            SidebarNode(id: "loc-desktop", kind: .location, title: "桌面", iconName: "menubar.dock.rectangle", path: desktopURL.path),
            SidebarNode(id: "loc-docs", kind: .location, title: "文稿", iconName: "doc.fill", path: docsURL.path),
            SidebarNode(id: "loc-downloads", kind: .location, title: "下载", iconName: "arrow.down.circle.fill", path: downloadsURL.path),
            SidebarNode(id: "loc-apps", kind: .location, title: "应用程序", iconName: "square.grid.2x2.fill", path: appsURL.path),
            SidebarNode(id: "loc-pictures", kind: .location, title: "图片", iconName: "photo.fill", path: picturesURL.path),
            SidebarNode(id: "loc-movies", kind: .location, title: "影片", iconName: "film.fill", path: moviesURL.path),
            SidebarNode(id: "loc-music", kind: .location, title: "音乐", iconName: "music.note", path: musicURL.path),
        ]

        var seenFavPaths = Set<String>([
            home.standardizedFileURL.path,
            desktopURL.standardizedFileURL.path,
            docsURL.standardizedFileURL.path,
            downloadsURL.standardizedFileURL.path,
            appsURL.standardizedFileURL.path,
            picturesURL.standardizedFileURL.path,
            moviesURL.standardizedFileURL.path,
            musicURL.standardizedFileURL.path,
            trashURL.standardizedFileURL.path,
        ])
        for bm in settings.bookmarks where !bm.isWebLink {
            seenFavPaths.insert(URL(fileURLWithPath: bm.path).standardizedFileURL.path)
        }

        let missingFavoriteTooltip = GotooL10n.text(
            "sidebar.favorite.missingTooltip",
            defaultValue: "Item cannot be found. Click to locate…"
        )
        for fav in cachedFinderFavorites {
            let stdPath = URL(fileURLWithPath: fav.path).standardizedFileURL.path
            guard seenFavPaths.insert(stdPath).inserted else { continue }
            let hideKey = SidebarNode.finderFavoriteHideKey(path: stdPath)
            let isHidden = hiddenItemSet.contains(hideKey)
            if isHidden && !showHiddenItems { continue }
            let unavailable = !pathExists(stdPath)
            reorderableFavChildren.append(
                SidebarNode(
                    id: "finder-fav-\(stdPath)",
                    kind: .location,
                    title: fav.title,
                    iconName: fav.iconName,
                    path: stdPath,
                    subtitle: isHidden ? "已隐藏" : nil,
                    isUnavailable: unavailable,
                    isHiddenItem: isHidden,
                    statusIndicatorTone: unavailable ? .warning : nil,
                    statusSymbolName: unavailable ? "questionmark.circle" : nil,
                    statusTooltip: unavailable ? missingFavoriteTooltip : nil
                ))
        }

        for bm in settings.bookmarks where !bm.isWebLink {
            let unavailable = !pathExists(bm.path)
            reorderableFavChildren.append(
                SidebarNode(
                    id: "bm-\(bm.id.uuidString)",
                    kind: .bookmark,
                    title: bm.displayTitle,
                    iconName: bm.iconName,
                    path: bm.path,
                    subtitle: bm.displaySubtitle,
                    bookmarkID: bm.id,
                    bookmark: bm,
                    isUnavailable: unavailable,
                    statusIndicatorTone: unavailable ? .warning : nil,
                    statusSymbolName: unavailable ? "questionmark.circle" : nil,
                    statusTooltip: unavailable ? missingFavoriteTooltip : nil
                ))
        }

        if !settings.sidebarFavoriteOrder.isEmpty {
            var byID: [String: SidebarNode] = [:]
            byID.reserveCapacity(reorderableFavChildren.count)
            for node in reorderableFavChildren {
                byID[node.id] = node
            }
            var ordered: [SidebarNode] = []
            ordered.reserveCapacity(reorderableFavChildren.count)
            var seenIDs: Set<String> = []
            for id in settings.sidebarFavoriteOrder where seenIDs.insert(id).inserted {
                if let node = byID[id] {
                    ordered.append(node)
                }
            }
            for node in reorderableFavChildren where seenIDs.insert(node.id).inserted {
                ordered.append(node)
            }
            reorderableFavChildren = ordered
        }

        let trailingFavChildren: [SidebarNode] = [
            SidebarNode(id: "loc-trash", kind: .trash, title: "废纸篓", iconName: "trash.fill", path: trashURL.path),
            SidebarNode(
                id: "loc-smart-clean",
                kind: .smartClean,
                title: GotooL10n.text("sidebar.smartClean", defaultValue: "Smart Clean"),
                iconName: "sparkles.rectangle.stack"
            ),
        ]
        var favChildren = leadingFavChildren + reorderableFavChildren + trailingFavChildren
        favChildren = favChildren.filter {
            matches($0.title)
                || ($0.subtitle.map(matches) ?? false)
                || ($0.path.map { matches(URL(fileURLWithPath: $0).lastPathComponent) } ?? false)
        }

        // 1.25 网页书签（All Bookmarks / Favourites / 用户集合）
        let webBookmarks = settings.bookmarks.filter(\.isWebLink)
        let starredWebCount = webBookmarks.filter(\.isStarred).count
        var bookmarkChildren: [SidebarNode] = []
        let allBookmarksTitle = GotooL10n.text("bookmarks.scope.all", defaultValue: "All Bookmarks")
        if matches(allBookmarksTitle) || matches(BookmarksLocationURL.localizedTitle) {
            bookmarkChildren.append(
                SidebarNode(
                    id: "bm-scope-all",
                    kind: .location,
                    title: allBookmarksTitle,
                    iconName: "bookmark.fill",
                    path: BookmarksLocationURL.allURL.absoluteString,
                    subtitle: webBookmarks.isEmpty ? nil : "\(webBookmarks.count)"
                )
            )
        }
        let favouritesTitle = GotooL10n.text("bookmarks.scope.favourites", defaultValue: "Favourites")
        if matches(favouritesTitle) || matches(BookmarksLocationURL.localizedTitle) {
            bookmarkChildren.append(
                SidebarNode(
                    id: "bm-scope-fav",
                    kind: .location,
                    title: favouritesTitle,
                    iconName: "star.fill",
                    path: BookmarksLocationURL.favouritesURL.absoluteString,
                    subtitle: starredWebCount == 0 ? nil : "\(starredWebCount)"
                )
            )
        }
        for col in settings.bookmarkCollections {
            guard matches(col.name) else { continue }
            let count = webBookmarks.filter { $0.belongsToCollection(col.id) }.count
            bookmarkChildren.append(
                SidebarNode(
                    id: "bm-col-\(col.id.uuidString)",
                    kind: .bookmarkCollection,
                    title: col.name,
                    iconName: col.iconName,
                    path: BookmarksLocationURL.make(collectionID: col.id).absoluteString,
                    subtitle: count == 0 ? nil : "\(count)",
                    bookmarkCollectionID: col.id
                )
            )
        }

        // 1.5 项目集线器（可选分节，无项目时不显示；已归档项目独立归入可折叠分组）
        let makeHubNode: (ProjectHub) -> SidebarNode? = { hub in
            let itemMatch = hub.items.contains { matches($0.displayTitle) || matches($0.displaySubtitle) }
            guard matches(hub.name) || itemMatch else { return nil }
            return SidebarNode(
                id: "hub-\(hub.id.uuidString)",
                kind: .projectHub,
                title: hub.name,
                iconName: hub.iconName,
                path: hub.hubURL.absoluteString,
                subtitle: hub.items.isEmpty ? nil : "\(hub.items.count)",
                projectHubID: hub.id
            )
        }
        let hubChildren = settings.projectHubs.filter { !$0.isArchived }.compactMap(makeHubNode)
        let archivedHubChildren = settings.projectHubs.filter(\.isArchived).compactMap(makeHubNode)

        // 2. 工作区
        let wsChildren = settings.workspaces.compactMap { ws -> SidebarNode? in
            guard matches(ws.name) else { return nil }
            return SidebarNode(
                id: "ws-\(ws.id.uuidString)",
                kind: .workspace,
                title: ws.name,
                iconName: ws.iconName,
                subtitle: "\(ws.tabs.count) 标签",
                workspaceID: ws.id
            )
        }

        // 2.5 Synclets（侧栏一键同步预设）
        let effectiveSyncPresets = sharedParent?.syncPresets ?? syncPresets
        let syncletService = SyncletService.shared
        var activeSyncletCount = 0
        var syncletIssueCount = 0
        let syncletChildren: [SidebarNode] = effectiveSyncPresets.compactMap { preset in
            guard preset.showInSidebar else { return nil }
            guard matches(preset.name) || matches(preset.schedule.localizedTitle) else { return nil }
            let isRunning = syncletService.isRunning(presetID: preset.id)
            if isRunning {
                activeSyncletCount += 1
            }
            let subtitle: String?
            var statusTone: GotooIndicatorTone?
            var statusSymbol: String?
            var statusTooltip: String?
            if isRunning {
                subtitle = syncletService.activeStatusText(for: preset.id)
                statusTone = .accent
                statusSymbol = "arrow.triangle.2.circlepath"
                statusTooltip = GotooL10n.text("synclet.sidebar.tooltip.running", defaultValue: "Synclet is currently running")
            } else if preset.schedule.isAutomatic && preset.isSchedulePaused {
                subtitle = GotooL10n.text("synclet.sidebar.paused", defaultValue: "Paused")
                statusTone = .neutral
                statusSymbol = "pause.circle"
                statusTooltip = GotooL10n.text("synclet.sidebar.tooltip.paused", defaultValue: "Scheduled runs are paused")
            } else if let outcome = preset.lastRunOutcome {
                switch outcome.status {
                case .blockedRemoteDelete:
                    syncletIssueCount += 1
                    subtitle = GotooL10n.text("synclet.sidebar.reviewRequired", defaultValue: "Review")
                    statusTone = .warning
                    statusSymbol = "exclamationmark.triangle.fill"
                    statusTooltip = outcome.summary
                case .failed:
                    syncletIssueCount += 1
                    subtitle = GotooL10n.text("synclet.sidebar.failed", defaultValue: "Failed")
                    statusTone = .danger
                    statusSymbol = "exclamationmark.triangle.fill"
                    statusTooltip = outcome.summary
                case .idle, .succeeded, .noChanges, .cancelled, .skipped:
                    subtitle = preset.schedule.shortBadgeText
                    statusTooltip = outcome.summary
                }
            } else {
                subtitle = preset.schedule.shortBadgeText
                statusTooltip = preset.schedule.localizedTitle
            }
            return SidebarNode(
                id: "synclet-\(preset.id.uuidString)",
                kind: .synclet,
                title: preset.name,
                iconName: isRunning ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.triangle.2.circlepath",
                subtitle: subtitle,
                syncPresetID: preset.id,
                syncPreset: preset,
                statusIndicatorTone: statusTone,
                statusSymbolName: statusSymbol,
                statusTooltip: statusTooltip
            )
        }

        // 3. 云端存储 / 磁盘卷 / 远程服务器（分节展示，受 UserSettings 显隐开关控制）
        if monitorVolumes {
            refreshVolumesAndCloudsAsync(force: false)
        }

        var cloudChildren: [SidebarNode] = []
        var cloudIssueCount = 0
        var cloudFailedCount = 0
        if settings.showCloudLocations {
            let orderedAccounts =
                settings.cloudAccounts.filter { $0.provider == .googleDrive }
                + settings.cloudAccounts.filter { $0.provider != .googleDrive }
            for acc in orderedAccounts where matches(acc.displayName) || matches(acc.provider.rawValue) {
                let hideKey = SidebarNode.cloudAccountHideKey(id: acc.id)
                let isHidden = hiddenItemSet.contains(hideKey)
                if isHidden && !showHiddenItems { continue }
                let locKey = "cloud:\(acc.id.uuidString)"
                let quota = cloudQuotas[acc.id] ?? acc.lastQuota
                let baseSub: String
                if let quota {
                    let usedStr = FileSizeFormatter.formatSystem(quota.usedBytes)
                        .replacingOccurrences(of: " GB", with: "")
                        .replacingOccurrences(of: " MB", with: "")
                    if let total = quota.totalBytes, total > 0 {
                        let totalStr = FileSizeFormatter.formatSystem(total)
                        baseSub = "已用 \(usedStr)/\(totalStr)"
                    } else {
                        baseSub = "已用 " + FileSizeFormatter.formatSystem(quota.usedBytes)
                    }
                } else {
                    baseSub = acc.provider.rawValue
                }
                let sub = isHidden ? "已隐藏 · \(baseSub)" : baseSub
                let rootURL = CloudLocationURL.make(provider: acc.provider, accountID: acc.id, remoteID: acc.rootFolderID)
                var cloudTone: GotooIndicatorTone?
                var cloudSymbol: String?
                var cloudTip: String?
                if let health = cloudAccountHealth[acc.id] {
                    switch health {
                    case .needsAttention(let msg):
                        cloudIssueCount += 1
                        cloudTone = .warning
                        cloudSymbol = "key.fill"
                        cloudTip = msg
                    case .failed(let msg):
                        cloudIssueCount += 1
                        cloudFailedCount += 1
                        cloudTone = .danger
                        cloudSymbol = "exclamationmark.triangle.fill"
                        cloudTip = msg
                    case .idle, .connected:
                        break
                    }
                }
                cloudChildren.append(
                    SidebarNode(
                        id: "cloud-acc-\(acc.id.uuidString)",
                        kind: .cloudAccount,
                        title: acc.displayName,
                        iconName: acc.provider.symbolName,
                        path: rootURL.absoluteString,
                        subtitle: sub,
                        cloudAccountID: acc.id,
                        locationKey: locKey,
                        locationColorHex: locationColorHex(forLocationKey: locKey),
                        usageFraction: quota?.usageFraction,
                        isUnavailable: !acc.isEnabled,
                        isHiddenItem: isHidden,
                        statusIndicatorTone: cloudTone,
                        statusSymbolName: cloudSymbol,
                        statusTooltip: cloudTip
                    ))
            }

            let sortedRoots = cachedCloudProviderRoots.sorted { lhs, rhs in
                if lhs.isICloud != rhs.isICloud { return lhs.isICloud }
                return false
            }
            for root in sortedRoots where matches(root.name) {
                let hideKey = SidebarNode.cloudPathHideKey(path: root.url.path)
                let isHidden = hiddenItemSet.contains(hideKey)
                if isHidden && !showHiddenItems { continue }
                cloudChildren.append(
                    SidebarNode(
                        id: "cloud-\(root.url.path)",
                        kind: .cloud,
                        title: root.name,
                        iconName: root.isICloud ? "icloud.fill" : "externaldrive.badge.icloud",
                        path: root.url.path,
                        subtitle: isHidden ? "已隐藏" : nil,
                        isUnavailable: !pathExists(root.url.path),
                        isHiddenItem: isHidden
                    ))
            }
        }

        var volumeChildren: [SidebarNode] = []
        if settings.showVolumesSection {
            let orderedVolumes = cachedVolumeInfos.sorted { lhs, rhs in
                if lhs.isStartupDisk != rhs.isStartupDisk { return lhs.isStartupDisk }
                return false
            }
            for vol in orderedVolumes where matches(vol.name) {
                let hideKey: String? = vol.isStartupDisk ? nil : SidebarNode.volumeHideKey(locationKey: vol.locationKey)
                let isHidden = hideKey.map { hiddenItemSet.contains($0) } ?? false
                if isHidden && !showHiddenItems { continue }
                let locKey: String? = vol.isStartupDisk ? nil : vol.locationKey
                let colorHex: String? = locKey.flatMap { locationColorHex(forLocationKey: $0) }
                let baseFreeText: String?
                if let avail = vol.availableBytes, avail > 0 {
                    baseFreeText = "可用 " + FileSizeFormatter.formatSystem(avail)
                } else if vol.isReadOnly {
                    baseFreeText = "只读"
                } else {
                    baseFreeText = nil
                }
                let freeText: String? =
                    isHidden
                    ? (baseFreeText.map { "已隐藏 · \($0)" } ?? "已隐藏")
                    : baseFreeText
                volumeChildren.append(
                    SidebarNode(
                        id: "vol-\(vol.url.path)",
                        kind: .volume,
                        title: vol.name,
                        iconName: vol.isStartupDisk ? "internaldrive.fill" : "externaldrive.fill",
                        path: vol.url.path,
                        subtitle: freeText,
                        volumeInfo: vol,
                        locationKey: locKey,
                        locationColorHex: colorHex,
                        usageFraction: vol.usageFraction,
                        isEjectable: vol.isEjectable && !vol.isStartupDisk,
                        isUnavailable: !pathExists(vol.url.path),
                        isHiddenItem: isHidden
                    ))
            }
        }

        let localIdentity = LocalHostIdentity.current(tailscale: tailscaleStatus)
        let openConnectedServerIDs = Set(
            tabs.flatMap(\.panes).compactMap { pane -> UUID? in
                guard let sid = pane.activeServerID, pane.loadState == .idle else { return nil }
                return sid
            }
        )

        var serverChildren: [SidebarNode] = []
        var connectedServerCount = 0
        var failedServerCount = 0
        if settings.showRemoteLocations {
            var matchedServers: [(server: ServerConnectionConfig, node: SidebarNode)] = []
            for srv in settings.savedServers
            where matches(srv.name) || matches(srv.host) || srv.groupPath.contains(where: { matches($0) }) {
                let hideKey = SidebarNode.serverHideKey(id: srv.id)
                let isHidden = hiddenItemSet.contains(hideKey)
                if isHidden && !showHiddenItems { continue }
                let locKey = "server:\(srv.id.uuidString)"
                let icon = (srv.kind == .ssh) ? "terminal" : "server.rack"
                let isLocal = localIdentity.classify(serverConfig: srv).isLocal
                let cleanHost = srv.host.trimmingCharacters(in: .whitespacesAndNewlines)
                let hostSuffix =
                    (!cleanHost.isEmpty && cleanHost.caseInsensitiveCompare(srv.name) != .orderedSame)
                    ? " · \(cleanHost)"
                    : ""
                let baseSub =
                    isLocal
                    ? "本机 · \(srv.kind.rawValue)\(hostSuffix)"
                    : "\(srv.kind.rawValue)\(hostSuffix)"
                let subtitle = isHidden ? "已隐藏 · \(baseSub)" : baseSub
                var srvTone: GotooIndicatorTone?
                var srvSymbol: String?
                var srvTip: String?
                if case .failed(let msg) = remoteServerHealth[srv.id] {
                    failedServerCount += 1
                    srvTone = .danger
                    srvSymbol = "exclamationmark.triangle.fill"
                    srvTip = msg
                } else if remoteServerHealth[srv.id] == .connected
                    || activeSSHServerIDs.contains(srv.id)
                    || openConnectedServerIDs.contains(srv.id)
                {
                    connectedServerCount += 1
                    srvTone = .success
                    srvSymbol = "circle.fill"
                    srvTip = "已连接"
                }
                let node = SidebarNode(
                    id: "srv-\(srv.id.uuidString)",
                    kind: .server,
                    title: srv.name,
                    iconName: icon,
                    subtitle: subtitle,
                    serverID: srv.id,
                    locationKey: locKey,
                    locationColorHex: locationColorHex(forLocationKey: locKey),
                    isLocalMachine: isLocal,
                    isHiddenItem: isHidden,
                    statusIndicatorTone: srvTone,
                    statusSymbolName: srvSymbol,
                    statusTooltip: srvTip
                )
                matchedServers.append((server: srv, node: node))
            }
            serverChildren.append(contentsOf: Self.buildGroupedServerSidebarNodes(items: matchedServers))
            if settings.showSSHConfigHosts {
                let savedAliases = Set(settings.savedServers.map { $0.name.lowercased() })
                for hostEntry in sshConfigHosts where !savedAliases.contains(hostEntry.alias.lowercased()) {
                    guard !localIdentity.shouldExcludeFromRemoteDiscovery(sshConfigHost: hostEntry) else { continue }
                    guard matches(hostEntry.alias) || matches(hostEntry.effectiveHost) else { continue }
                    let hideKey = SidebarNode.sshConfigHideKey(alias: hostEntry.alias)
                    let isHidden = hiddenItemSet.contains(hideKey)
                    if isHidden && !showHiddenItems { continue }
                    let subtitle = isHidden ? "已隐藏 · \(hostEntry.subtitle)" : hostEntry.subtitle
                    serverChildren.append(
                        SidebarNode(
                            id: "sshcfg-\(hostEntry.alias)",
                            kind: .sshConfigHost,
                            title: hostEntry.alias,
                            iconName: "terminal.fill",
                            subtitle: subtitle,
                            sshConfigAlias: hostEntry.alias,
                            isLocalMachine: false,
                            isHiddenItem: isHidden
                        ))
                }
            }
        }

        var tailscaleChildren: [SidebarNode] = []
        if settings.showTailscaleInSidebar {
            if tailscaleStatus.state.isRunning {
                let remotePeers = tailscaleStatus.peers.filter {
                    !localIdentity.shouldExcludeFromRemoteDiscovery(tailscaleNode: $0)
                }
                var hiddenRemotePeerCount = 0
                let matchingPeers = remotePeers.filter { peer in
                    guard matches(peer.hostName) || matches(peer.dnsName) || matches(peer.ipv4 ?? "") else { return false }
                    let isHidden = hiddenItemSet.contains(SidebarNode.tailscaleHideKey(nodeID: peer.id))
                    if isHidden && !showHiddenItems {
                        hiddenRemotePeerCount += 1
                        return false
                    }
                    return true
                }.sorted { lhs, rhs in
                    if lhs.isOnline != rhs.isOnline { return lhs.isOnline && !rhs.isOnline }
                    if lhs.isActive != rhs.isActive { return lhs.isActive && !rhs.isActive }
                    return lhs.hostName.localizedStandardCompare(rhs.hostName) == .orderedAscending
                }
                if matchingPeers.isEmpty {
                    if filter.isEmpty {
                        let emptySub =
                            hiddenRemotePeerCount > 0
                            ? "已隐藏 \(hiddenRemotePeerCount) 项"
                            : (tailscaleStatus.source == .embedded ? "内置已连" : "已连接")
                        tailscaleChildren.append(
                            SidebarNode(
                                id: "ts-empty",
                                kind: .tailscaleStatus,
                                title: "暂无其他 Tailscale 设备",
                                iconName: "bolt.horizontal.circle",
                                subtitle: emptySub,
                                isUnavailable: false
                            ))
                    }
                } else {
                    for peer in matchingPeers {
                        let hideKey = SidebarNode.tailscaleHideKey(nodeID: peer.id)
                        let isHidden = hiddenItemSet.contains(hideKey)
                        let locKey = "tailscale:\(peer.id)"
                        let subtitle = isHidden ? "已隐藏 · \(peer.shortSubtitle)" : peer.shortSubtitle
                        tailscaleChildren.append(
                            SidebarNode(
                                id: "ts-\(peer.id)",
                                kind: .tailscaleNode,
                                title: peer.hostName,
                                iconName: peer.symbolName,
                                subtitle: subtitle,
                                locationKey: locKey,
                                locationColorHex: locationColorHex(forLocationKey: locKey),
                                isUnavailable: !peer.isOnline,
                                tailscaleNodeID: peer.id,
                                isOnline: peer.isOnline,
                                supportsTailscaleSSH: peer.supportsTailscaleSSH,
                                isLocalMachine: false,
                                isHiddenItem: isHidden
                            ))
                    }
                }
            } else if filter.isEmpty {
                let subtitle: String
                switch tailscaleStatus.state {
                case .needsLogin: subtitle = "点击登录"
                case .needsApproval: subtitle = "等待批准"
                case .starting: subtitle = "启动中…"
                case .stopped, .notInstalled: subtitle = "点击配置"
                case .error: subtitle = "点击检查"
                case .running: subtitle = "已连接"
                }
                tailscaleChildren.append(
                    SidebarNode(
                        id: "ts-status",
                        kind: .tailscaleStatus,
                        title: tailscaleStatus.state.statusDescription,
                        iconName: tailscaleStatus.state == .needsLogin ? "person.crop.circle.badge.exclamationmark" : "bolt.horizontal.circle",
                        subtitle: subtitle,
                        isUnavailable: false
                    ))
            }
        }

        // 4. Finder 标签（标准 7 色 + Spotlight 发现与最近使用的自定义标签）
        let tagChildren = tagCatalog.compactMap { entry -> SidebarNode? in
            guard matches(entry.name) else { return nil }
            return SidebarNode(
                id: "tag-\(entry.name)",
                kind: .tag,
                title: entry.name,
                iconName: entry.symbolName,
                tagColor: entry.color
            )
        }

        // 5. 最近位置（最多 5 条）
        let recentChildren = settings.recentLocations.prefix(5).compactMap { path -> SidebarNode? in
            let url = URL(fileURLWithPath: path)
            let title = url.lastPathComponent.isEmpty ? path : url.lastPathComponent
            guard matches(title) else { return nil }
            let exists = pathExists(path)
            return SidebarNode(
                id: "recent-\(path)",
                kind: .recent,
                title: title,
                iconName: "clock.arrow.circlepath",
                path: path,
                isUnavailable: !exists
            )
        }

        // 1b. 智能文件夹（用户保存的 Gotoo Smart Folders + 只读导入的 Finder .cannedsearch）
        var smartChildren: [SidebarNode] = []
        for sf in settings.smartFolders {
            guard matches(sf.name) || matches(sf.query) else { continue }
            smartChildren.append(
                SidebarNode(
                    id: "smart-\(sf.id.uuidString)",
                    kind: .smartFolder,
                    title: sf.name,
                    iconName: sf.iconName,
                    subtitle: sf.query.isEmpty ? nil : sf.query,
                    smartFolderID: sf.id,
                    smartFolder: sf
                )
            )
        }
        for finderSF in cachedFinderSmartFolders {
            guard matches(finderSF.title) || matches(finderSF.rawQuery) else { continue }
            let imported = SmartFolder(
                id: UUID(),
                name: finderSF.title,
                query: "",
                scope: .spotlight,
                scopePath: finderSF.scopePaths.first,
                matchContent: false,
                rawSpotlightPredicate: finderSF.rawQuery,
                rawSpotlightScopes: finderSF.scopePaths,
                isReadOnly: true,
                sourceFilePath: finderSF.path,
                iconName: SmartFolder.defaultIconName
            )
            smartChildren.append(
                SidebarNode(
                    id: "finder-smart-\(finderSF.path)",
                    kind: .smartFolder,
                    title: finderSF.title,
                    iconName: SmartFolder.defaultIconName,
                    path: finderSF.path,
                    subtitle: "Finder",
                    smartFolderID: imported.id,
                    smartFolder: imported
                )
            )
        }

        var sections: [SidebarNode] = []
        if !favChildren.isEmpty {
            sections.append(SidebarNode(id: "sec-fav", kind: .section, title: "个人收藏", children: favChildren))
        }
        if !bookmarkChildren.isEmpty {
            sections.append(
                SidebarNode(
                    id: "sec-bookmarks",
                    kind: .section,
                    title: BookmarksLocationURL.localizedTitle,
                    children: bookmarkChildren
                )
            )
        }
        if !hubChildren.isEmpty {
            sections.append(
                SidebarNode(
                    id: "sec-hub",
                    kind: .section,
                    title: GotooL10n.text("sidebar.section.projects", defaultValue: "Projects"),
                    children: hubChildren
                )
            )
        }
        if !archivedHubChildren.isEmpty {
            sections.append(
                SidebarNode(
                    id: "sec-hub-archived",
                    kind: .section,
                    title: GotooL10n.text("sidebar.section.archivedHubs", defaultValue: "Archived Hubs"),
                    children: archivedHubChildren
                )
            )
        }
        if !smartChildren.isEmpty {
            sections.append(SidebarNode(id: "sec-smart", kind: .section, title: "智能文件夹", children: smartChildren))
        }

        if !wsChildren.isEmpty {
            sections.append(SidebarNode(id: "sec-ws", kind: .section, title: "工作区", children: wsChildren))
        }
        if !syncletChildren.isEmpty {
            let syncletBadge: String?
            let syncletTone: GotooIndicatorTone?
            let syncletSym: String?
            if activeSyncletCount > 0 {
                syncletBadge = "\(activeSyncletCount)"
                syncletTone = .accent
                syncletSym = "arrow.triangle.2.circlepath"
            } else if syncletIssueCount > 0 {
                syncletBadge = "\(syncletIssueCount)"
                syncletTone = .warning
                syncletSym = "exclamationmark.triangle.fill"
            } else {
                syncletBadge = nil
                syncletTone = nil
                syncletSym = nil
            }
            sections.append(
                SidebarNode(
                    id: "sec-synclets",
                    kind: .section,
                    title: GotooL10n.text("sidebar.section.synclets", defaultValue: "Synclets"),
                    children: syncletChildren,
                    statusBadgeText: syncletBadge,
                    statusIndicatorTone: syncletTone,
                    statusSymbolName: syncletSym
                )
            )
        }
        if settings.showCloudLocations && !cloudChildren.isEmpty {
            let cloudBadge = cloudIssueCount > 0 ? "\(cloudIssueCount)" : nil
            let cloudTone: GotooIndicatorTone? =
                cloudFailedCount > 0 ? .danger : (cloudIssueCount > 0 ? .warning : nil)
            let cloudSym: String? =
                cloudFailedCount > 0 ? "exclamationmark.triangle.fill" : (cloudIssueCount > 0 ? "exclamationmark.circle.fill" : nil)
            let cloudTip: String? = cloudIssueCount > 0 ? "\(cloudIssueCount) 个云盘需要重新授权或检查" : nil
            sections.append(
                SidebarNode(
                    id: "sec-cloud",
                    kind: .section,
                    title: "云端存储",
                    children: cloudChildren,
                    statusBadgeText: cloudBadge,
                    statusIndicatorTone: cloudTone,
                    statusSymbolName: cloudSym,
                    statusTooltip: cloudTip
                ))
        }
        if settings.showVolumesSection && !volumeChildren.isEmpty {
            sections.append(SidebarNode(id: "sec-vol", kind: .section, title: "磁盘卷", children: volumeChildren))
        }
        if settings.showRemoteLocations && !serverChildren.isEmpty {
            let srvBadge: String?
            let srvTone: GotooIndicatorTone?
            let srvSym: String?
            let srvTip: String?
            if failedServerCount > 0 {
                srvBadge = "\(failedServerCount)"
                srvTone = .danger
                srvSym = "exclamationmark.triangle.fill"
                srvTip = "\(failedServerCount) 个远程服务器连接异常"
            } else if connectedServerCount > 0 {
                srvBadge = "\(connectedServerCount)"
                srvTone = .success
                srvSym = "circle.fill"
                srvTip = "\(connectedServerCount) 个远程服务器已连接"
            } else {
                srvBadge = nil
                srvTone = nil
                srvSym = nil
                srvTip = nil
            }
            sections.append(
                SidebarNode(
                    id: "sec-srv",
                    kind: .section,
                    title: "远程服务器",
                    children: serverChildren,
                    statusBadgeText: srvBadge,
                    statusIndicatorTone: srvTone,
                    statusSymbolName: srvSym,
                    statusTooltip: srvTip
                ))
        }
        if settings.showTailscaleInSidebar && !tailscaleChildren.isEmpty {
            let tsBadge: String?
            let tsTone: GotooIndicatorTone?
            let tsSym: String?
            let tsTip: String?
            if tailscaleStatus.state.isRunning {
                let onlineRemoteCount = tailscaleStatus.peers.filter {
                    $0.isOnline && !localIdentity.shouldExcludeFromRemoteDiscovery(tailscaleNode: $0)
                }.count
                if onlineRemoteCount > 0 {
                    tsBadge = "\(onlineRemoteCount)"
                    tsTone = .success
                    tsSym = "circle.fill"
                    tsTip = "\(onlineRemoteCount) 台 Tailscale 设备在线"
                } else {
                    tsBadge = nil
                    tsTone = nil
                    tsSym = nil
                    tsTip = nil
                }
            } else {
                switch tailscaleStatus.state {
                case .needsLogin, .needsApproval:
                    tsBadge = "!"
                    tsTone = .warning
                    tsSym = "exclamationmark.circle.fill"
                    tsTip = tailscaleStatus.state.statusDescription
                case .error(let msg):
                    tsBadge = "!"
                    tsTone = .danger
                    tsSym = "exclamationmark.triangle.fill"
                    tsTip = msg.isEmpty ? tailscaleStatus.state.statusDescription : msg
                case .notInstalled, .stopped, .starting, .running:
                    tsBadge = nil
                    tsTone = nil
                    tsSym = nil
                    tsTip = nil
                }
            }
            sections.append(
                SidebarNode(
                    id: "sec-tailscale",
                    kind: .section,
                    title: "Tailscale",
                    children: tailscaleChildren,
                    statusBadgeText: tsBadge,
                    statusIndicatorTone: tsTone,
                    statusSymbolName: tsSym,
                    statusTooltip: tsTip
                ))
        }
        if !tagChildren.isEmpty {
            sections.append(SidebarNode(id: "sec-tag", kind: .section, title: "标签", children: tagChildren))
        }
        if !recentChildren.isEmpty {
            sections.append(SidebarNode(id: "sec-recent", kind: .section, title: "最近访问", children: recentChildren))
        }

        sidebarNodes = sections
        emit(.sidebar)
        if missingCachedPaths {
            refreshPathAvailabilityAsync(force: false)
        }
    }
}
