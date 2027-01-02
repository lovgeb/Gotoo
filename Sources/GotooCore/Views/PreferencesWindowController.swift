import AppKit
import GotooAI
import UniformTypeIdentifiers

// MARK: - Gotoo 偏好设置窗口 (⌘,)

@MainActor
public final class PreferencesWindowController: NSWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public var onOpenCloudDriveManager: (() -> Void)?
    public var onOpenConnectServer: (() -> Void)?
    public var onOpenImportBookmarks: (() -> Void)?
    private var bookmarkImportController: BookmarkImportWindowController?
    public var onOpenSSHQuickConnect: (() -> Void)?
    public var onRebuildSemanticIndex: (() -> Void)?
    public var onOpenRightPanelPlugin: ((String) -> Void)?
    public var onUserDidMove: (() -> Void)?
    public var defaultFileManagerService: DefaultFileManagerService = .shared
    public var announcementService: AccessibilityAnnouncementService = .shared
    public var mcpProbeRunnerForTesting: (() async -> SystemIntegrationService.MCPProbeResult)?
    public var mcpClientHomeDirectoryForTesting: URL?
    public var mcpClientExecutablePathForTesting: String?
    public var mcpClientApplicationsDirectoriesForTesting: [URL]?
    public var mcpClientCLISearchDirectoriesForTesting: [URL]?
    public var openURLHandlerForTesting: ((URL) -> Void)?
    public var hardwareProfileOverrideForTesting: LocalHardwareProfile?
    public var localRuntimeDetectorForTesting: (() async -> [LocalModelRuntimeKind: LocalRuntimeStatus])?
    public var localRuntimeLauncherForTesting: ((_ status: LocalRuntimeStatus, _ model: String?) async -> Result<String, Error>)?
    public var modelDiscoveryRunnerForTesting: ((_ isCloud: Bool, _ baseURL: String, _ apiKey: String?) async -> OpenAICompatibleProvider.ModelDiscoveryResult)?
    public typealias OllamaPullRunner =
        (_ tag: String, _ baseURL: String, _ onProgress: @escaping @Sendable (OllamaPullProgress) -> Void) async throws -> Void
    public var ollamaPullRunnerForTesting: OllamaPullRunner?
    public var profileSyncStatusOverrideForTesting: ProfileSyncStatus?
    public var currentDefaultFileManagerSummaryText: String? { defaultFileManagerStatusLabel?.stringValue }
    public var currentBodyScrollY: CGFloat { bodyScroll.contentView.bounds.origin.y }
    public var currentEditorChoiceNamesForTesting: [String] { editorChoices.map(\.name) }
    internal var uploadBandwidthLimitFieldForTesting: GotooCapsuleTextField? { uploadBandwidthLimitField }
    internal var downloadBandwidthLimitFieldForTesting: GotooCapsuleTextField? { downloadBandwidthLimitField }
    internal var hiddenPatternsFieldForTesting: GotooCapsuleTextField? { hiddenPatternsField }
    internal var customTerminalCommandFieldForTesting: GotooCapsuleTextField? { customTerminalCommandField }
    internal var customDiffCommandFieldForTesting: GotooCapsuleTextField? { customDiffCommandField }
    internal var sshDefaultUsernameFieldForTesting: GotooCapsuleTextField? { sshDefaultUsernameField }
    internal var aiIgnoreFieldForTesting: GotooCapsuleTextField? { customIgnoreField }
    internal var tsControlURLFieldForTesting: GotooCapsuleTextField? { tsControlURLField }
    internal var tsTagsFieldForTesting: GotooCapsuleTextField? { tsTagsField }
    internal var tsCustomCLIFieldForTesting: GotooCapsuleTextField? { tsCustomCLIField }
    internal var ollamaURLFieldForTesting: GotooCapsuleTextField? { ollamaURLField }
    public var statusBannerForTesting: PreferencesStatusBannerView { statusBanner }
    public var isStatusBannerVisibleForTesting: Bool { !statusBanner.isHidden }
    public var statusBannerMessageForTesting: String { statusBanner.currentMessage }
    public var statusBannerSeverityForTesting: StatusSeverity? { statusBanner.isHidden ? nil : statusBanner.currentSeverity }
    internal var statusBannerAutoDismissDelayForTesting: Duration = .seconds(4)
    internal var pendingCloseConfirmationTaskForTesting: Task<Void, Never>? { pendingCloseConfirmationTask }
    internal var isOllamaPullActiveForTesting: Bool { ollamaPullTask != nil }

    internal func commitBandwidthLimitsForTesting(uploadText: String, downloadText: String) {
        uploadBandwidthLimitDebounce?.cancel()
        uploadBandwidthLimitDebounce = nil
        downloadBandwidthLimitDebounce?.cancel()
        downloadBandwidthLimitDebounce = nil
        uploadBandwidthLimitField?.stringValue = uploadText
        downloadBandwidthLimitField?.stringValue = downloadText
        let uploadLimit = Self.parsedBandwidthLimitKBps(from: uploadText)
        let downloadLimit = Self.parsedBandwidthLimitKBps(from: downloadText)
        isCommittingBandwidthLimits = true
        defer { isCommittingBandwidthLimits = false }
        AppState.shared.updateSettings {
            $0.uploadBandwidthLimitKBps = uploadLimit
            $0.downloadBandwidthLimitKBps = downloadLimit
        }
        TaskQueue.shared.uploadBandwidthLimitKBps = uploadLimit
        TaskQueue.shared.downloadBandwidthLimitKBps = downloadLimit
    }

    public var renderedTextsInBodyForTesting: [String] {
        var result: [String] = []
        func walk(_ view: NSView) {
            if let tf = view as? NSTextField, !tf.stringValue.isEmpty {
                result.append(tf.stringValue)
            } else if let badge = view as? GotooStatusBadge, !badge.isHidden, !badge.text.isEmpty {
                result.append(badge.text)
            }
            for sub in view.subviews {
                walk(sub)
            }
        }
        walk(bodyDoc)
        return result
    }

    public func scrollBodyToForTesting(y: CGFloat) {
        bodyScroll.layoutSubtreeIfNeeded()
        let maxScrollY = max(0, bodyDoc.frame.height - bodyScroll.contentView.bounds.height)
        let targetY = max(0, min(y, maxScrollY))
        bodyScroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        bodyScroll.reflectScrolledClipView(bodyScroll.contentView)
        bodyBottomFade.refreshVisibility()
    }

    public func toggleMaxYInBodyForTesting(accessibilityLabel: String) -> CGFloat? {
        bodyDoc.layoutSubtreeIfNeeded()
        func findSwitch(in view: NSView) -> GotooToggleSwitch? {
            if let sw = view as? GotooToggleSwitch, sw.accessibilityLabel() == accessibilityLabel {
                return sw
            }
            for sub in view.subviews {
                if let hit = findSwitch(in: sub) { return hit }
            }
            return nil
        }
        guard let sw = findSwitch(in: bodyDoc) else { return nil }
        return sw.convert(sw.bounds, to: bodyDoc).maxY
    }

    public func toggleIsEnabledInBodyForTesting(accessibilityLabel: String) -> Bool? {
        func findSwitch(in view: NSView) -> GotooToggleSwitch? {
            if let sw = view as? GotooToggleSwitch, sw.accessibilityLabel() == accessibilityLabel {
                return sw
            }
            for sub in view.subviews {
                if let hit = findSwitch(in: sub) { return hit }
            }
            return nil
        }
        return findSwitch(in: bodyDoc)?.isEnabled
    }

    public func segmentedIsEnabledInBodyForTesting(accessibilityLabel: String) -> Bool? {
        func findSegmented(in view: NSView) -> GotooSegmentedPill? {
            if let seg = view as? GotooSegmentedPill, seg.accessibilityLabel() == accessibilityLabel {
                return seg
            }
            for sub in view.subviews {
                if let hit = findSegmented(in: sub) { return hit }
            }
            return nil
        }
        return findSegmented(in: bodyDoc)?.isEnabled
    }

    public func buttonIsEnabledInBodyForTesting(title: String) -> Bool? {
        func findButton(in view: NSView) -> GotooPillButton? {
            if let btn = view as? GotooPillButton, btn.title == title {
                return btn
            }
            for sub in view.subviews {
                if let hit = findButton(in: sub) { return hit }
            }
            return nil
        }
        return findButton(in: bodyDoc)?.isEnabled
    }

    public func textFieldIsEnabledInBodyForTesting(placeholder: String) -> Bool? {
        func findField(in view: NSView) -> GotooCapsuleTextField? {
            if let field = view as? GotooCapsuleTextField, field.placeholderString == placeholder {
                return field
            }
            for sub in view.subviews {
                if let hit = findField(in: sub) { return hit }
            }
            return nil
        }
        return findField(in: bodyDoc)?.isEnabled
    }

    private let settingsSearchField = GotooCapsuleSearchField(frame: .zero)
    private let serviceStatusCard = PrefsServiceStatusCard(frame: .zero)
    private let searchEmptyLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("prefs.search.empty", defaultValue: "No matching settings"), font: DesignTokens.fontSmall(12), alignment: .center)
    private let sidebarTable = GotooAccessibleTableView(frame: .zero)
    private let sideScroll = GotooScrollView(frame: .zero)
    private let detailCard = GotooCardView(frame: .zero)
    private let detailContainer = NSView(frame: .zero)

    private let headerTitleLabel = NSTextField(labelWithString: "")
    private let headerSubtitleLabel = NSTextField(labelWithString: "")
    private let headerHairline = HairlineView(frame: .zero)
    private let statusBanner = PreferencesStatusBannerView(frame: .zero)
    private var statusBannerDismissTask: Task<Void, Never>?
    private var statusBannerTag: String?
    private static let aiURLValidationBannerTag = "ai.url.validation"
    private let bodyScroll = GotooScrollView(frame: .zero)
    private let bodyBottomFade = BottomFadeScrimView(frame: .zero)
    private let bodyDoc = FlippedView(frame: .zero)

    private enum SidebarRowItem {
        case page(PreferencesPageID)
        case groupSpacer
        case searchHit(PreferenceSearchEntry)
    }

    private static let lastPageDefaultsKey = "Gotoo.Preferences.LastSelectedPageID"
    private var selectedPage: PreferencesPageID = .general
    public var selectedPageID: PreferencesPageID { selectedPage }
    private var sidebarRows: [SidebarRowItem] = []
    private var isSuppressingSidebarSelection = false
    private var sectionYOffsets: [String: CGFloat] = [:]
    private var sectionGroupBoxes: [String: FlippedSettingsGroupBoxView] = [:]
    private var currentBuildingSectionTitle: String?
    private var controlIdentifierCounts: [String: Int] = [:]
    private var highlightClearWorkItem: DispatchWorkItem?
    private var bodyDocContentHeight: CGFloat = 0

    private struct DetailFocusSnapshot {
        let controlIdentifier: NSUserInterfaceItemIdentifier?
        let detailLoopIndex: Int?
    }

    public var settingsSearchFieldForTesting: GotooCapsuleSearchField { settingsSearchField }
    public var serviceStatusCardForTesting: PrefsServiceStatusCard { serviceStatusCard }
    public var sidebarTableForTesting: NSTableView { sidebarTable }
    public var detailContainerForTesting: NSView { detailContainer }
    public var bodyDocForTesting: NSView { bodyDoc }
    public var headerTitleLabelForTesting: NSTextField { headerTitleLabel }
    public var headerSubtitleLabelForTesting: NSTextField { headerSubtitleLabel }
    public var headerHairlineForTesting: NSView { headerHairline }
    internal var profileSyncStatusLabelForTesting: NSTextField? { profileSyncStatusLabel }
    internal var profileSyncNowButtonForTesting: GotooPillButton? { profileSyncNowBtn }
    public var searchResultPageIDsForTesting: [PreferencesPageID] {
        sidebarRows.compactMap {
            if case .searchHit(let entry) = $0 { return entry.pageID }
            return nil
        }
    }

    // 非快捷键页签动态引用的输入/状态控件（切页签即重建）
    private var cloudDriveFallbackWindow: CloudDriveWindowController?
    private var hiddenPatternsField: GotooCapsuleTextField?
    private var hiddenPatternsDebounce: DispatchWorkItem?
    private var terminalChoices: [(name: String, path: String)] = []
    private var shellChoices: [(name: String, path: String)] = []
    private var editorChoices: [(name: String, path: String)] = []
    private var diffToolChoices: [DetectedDiffTool] = []
    private var customTerminalCommandField: GotooCapsuleTextField?
    private var customTerminalCommandDebounce: DispatchWorkItem?
    private var customDiffCommandField: GotooCapsuleTextField?
    private var customDiffCommandDebounce: DispatchWorkItem?
    private var uploadBandwidthLimitField: GotooCapsuleTextField?
    private var uploadBandwidthLimitDebounce: DispatchWorkItem?
    private var downloadBandwidthLimitField: GotooCapsuleTextField?
    private var downloadBandwidthLimitDebounce: DispatchWorkItem?
    private var isCommittingBandwidthLimits = false
    private var defaultUploadFileModeField: GotooCapsuleTextField?
    private var defaultUploadFileModeDebounce: DispatchWorkItem?
    private var defaultUploadFolderModeField: GotooCapsuleTextField?
    private var defaultUploadFolderModeDebounce: DispatchWorkItem?
    private var sshDefaultUsernameField: GotooCapsuleTextField?
    private var sshDefaultUsernameDebounce: DispatchWorkItem?
    private var newColorRuleExtField: GotooCapsuleTextField?
    private var newSkipRulePatternField: GotooCapsuleTextField?
    private var newEditorRuleExtensionsField: GotooCapsuleTextField?
    private var newTemplatePatternField: GotooCapsuleTextField?
    private var newQuickLaunchNameField: GotooCapsuleTextField?
    private var newQuickLaunchTargetField: GotooCapsuleTextField?
    private var newQuickLaunchKind: QuickLaunchKind = .shellCommand
    private var availableQuickActionOptions: [PinnedQuickActionOption] = []
    private var selectedQuickActionAddIndex: Int = 0

    private var ollamaURLField: GotooCapsuleTextField?
    private var ollamaModelField: GotooCapsuleTextField?
    private var discoverLocalModelsBtn: GotooPillButton?
    private var localDiscoveryStatusLabel: NSTextField?
    private var cloudURLField: GotooCapsuleTextField?
    private var cloudModelField: GotooCapsuleTextField?
    private var cloudKeyField: GotooCapsuleTextField?
    private var discoverCloudModelsBtn: GotooPillButton?
    private var cloudDiscoveryStatusLabel: NSTextField?
    private var customIgnoreField: GotooCapsuleTextField?
    private var aiIgnoreDebounce: DispatchWorkItem?
    private var engineStatusLabel: NSTextField?
    private var probeEnginesBtn: GotooPillButton?
    private var engineProbeGeneration: UInt64 = 0
    private var localDiscoveryGeneration: UInt64 = 0
    private var cloudDiscoveryGeneration: UInt64 = 0
    private var discoveredLocalModels: [String] = []
    private var discoveredCloudModels: [String] = []
    private var selectedLocalRuntime: LocalModelRuntimeKind?
    private var localRuntimeStatuses: [LocalModelRuntimeKind: LocalRuntimeStatus] = [:]
    private var localRuntimeDetectGeneration: UInt64 = 0
    private var hasCompletedInitialLocalRuntimeDetect = false
    private var isDetectingLocalRuntimes = false
    private var pullingModelID: String?
    private var pullProgressText: String?
    private var pullProgressFraction: Double?
    private var lastPullProgressUIUpdate = Date.distantPast
    private var ollamaPullTask: Task<Void, Never>?
    private var allowCloseWithActivePull = false
    private var isConfirmingCloseWithActivePull = false
    private var pendingCloseConfirmationTask: Task<Void, Never>?
    private weak var activePullProgressTrack: BackgroundView?
    private weak var activePullProgressFill: BackgroundView?
    private weak var activePullProgressLabel: NSTextField?
    private var activePullProgressEntryID: String?
    private var lastPullAccessibilityPercent: Int?
    private var lastAnnouncedPullMilestoneBucket: Int?
    private var lastAnnouncedPullPhase: String?
    private struct PendingPulledModelActivation {
        let entryID: String
        let modelTag: String
        let baseURL: String
    }

    private enum EndpointResolution {
        case keepCurrent(String)
        case useTargetWithoutConfirmation(String)
        case confirmOverwrite(current: String, target: String)
    }

    private var localRuntimeActionMessage: String?
    private var localRuntimeActionIsError = false
    private var pendingPulledModelToActivate: PendingPulledModelActivation?
    private var hasDeferredAIPageRefresh = false
    private var isLaunchingLocalRuntime = false
    private var indexStatusLabel: NSTextField?
    private var serviceHubIndexStatusLabel: NSTextField?
    private var mcpStatusLabel: NSTextField?
    private var serviceHubMCPStatusLabel: NSTextField?
    private var testMCPBtn: GotooPillButton?
    private var serviceHubTestMCPBtn: GotooPillButton?
    private var selectedMCPClient: SystemIntegrationService.MCPClientKind = .claudeDesktop
    private var mcpClientStatuses: [SystemIntegrationService.MCPClientKind: SystemIntegrationService.MCPClientStatus] = [:]
    private var mcpStatusRefreshTask: Task<Void, Never>?
    private var mcpStatusRefreshGeneration: UInt64 = 0
    private var skipNextMCPStatusRefresh = false
    private var isMutatingMCPClientConfig = false
    private var lastMCPProbeResult: SystemIntegrationService.MCPProbeResult?
    private var mcpProbeGeneration: UInt64 = 0
    private var defaultFileManagerStatusLabel: NSTextField?
    private var setDefaultFileManagerBtn: GotooPillButton?
    private var restoreFinderDefaultBtn: GotooPillButton?
    private var profileSyncStatusLabel: NSTextField?
    private var profileSyncNowBtn: GotooPillButton?
    private var lastAnnouncedProfileSyncStatus: ProfileSyncStatus?
    private var currentProfileSyncStatus: ProfileSyncStatus {
        profileSyncStatusOverrideForTesting ?? ProfileSyncCoordinator.shared.status
    }
    private var lastRenderedDefaultFileManagerStatus: DefaultFileManagerStatus?
    private var isUpdatingDefaultFileManager = false
    private var automationObserverID: UUID?
    private var tailscaleObserverID: UUID?
    private var sidebarObserverID: UUID?
    private var aiIndexObserverID: UUID?
    private var pluginManagerObserverID: UUID?
    private var pluginSettingsObserverID: UUID?
    private var profileSyncObserverID: UUID?
    private var toolbarCustomizerPopover: ToolbarCustomizerPopoverController?
    private var isApplyingSidebarToggle = false
    private var fontPickerButtons: [GotooFontPickerButton] = []
    private var tsHostnameField: GotooCapsuleTextField?
    private var tsControlURLField: GotooCapsuleTextField?
    private var tsTagsField: GotooCapsuleTextField?
    private var tsAuthKeyField: GotooCapsuleTextField?
    private var tsCustomCLIField: GotooCapsuleTextField?
    private var tsControlURLDebounce: DispatchWorkItem?
    private var tsTagsDebounce: DispatchWorkItem?
    private var tsCustomCLIDebounce: DispatchWorkItem?

    // 快捷键页签持久控件
    private let shortcutPresetLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("prefs.shortcuts.presetLabel", defaultValue: "Keymap Preset"), font: DesignTokens.fontMedium(12))
    private let shortcutPresetSeg = GotooSegmentedPill(titles: ShortcutPreset.allCases.map(\.localizedTitle))
    private let shortcutSearchField = GotooCapsuleSearchField(frame: .zero)
    private let shortcutsContainer = BackgroundView(frame: .zero)
    private let shortcutsScroll = GotooScrollView(frame: .zero)
    private let shortcutsBottomFade = BottomFadeScrimView(frame: .zero)
    private let shortcutsTable = GotooAccessibleTableView(frame: .zero)
    private let resetShortcutsBtn = GotooPillButton(title: GotooL10n.text("prefs.shortcuts.resetAll", defaultValue: "Reset All"), style: .neutral)
    private let conflictBanner = BackgroundView(frame: .zero)
    private let conflictIcon = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle.fill", pointSize: 12, weight: .medium,
        accessibilityLabel: GotooL10n.text("prefs.shortcuts.conflictIcon", defaultValue: "Shortcut conflict"))
    private let conflictLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5))
    private let conflictOverrideBtn = GotooPillButton(title: GotooL10n.text("prefs.shortcuts.forceReplace", defaultValue: "Replace"), style: .accent)
    private let conflictCancelBtn = GotooPillButton(title: GotooL10n.text("prefs.common.cancel", defaultValue: "Cancel"), style: .neutral)
    private var filteredShortcuts: [ShortcutDescriptor] = ShortcutRegistry.allDescriptors
    private enum ShortcutDisplayRow {
        case section(String)
        case item(descriptor: ShortcutDescriptor, filteredIndex: Int)
    }
    private var shortcutDisplayRows: [ShortcutDisplayRow] = []
    private var recordingAction: ShortcutActionID?
    private var pendingConflict: (target: ShortcutActionID, conflict: ShortcutActionID, binding: KeyBinding)?
    private var shortcutMonitor: Any?

    public convenience init() {
        self.init(restoreLastCategory: true)
    }

    public init(restoreLastCategory: Bool) {
        let win = PreferencesPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 580),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("prefs.window.title", defaultValue: "Settings")
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        win.onCommandF = { [weak self] in
            self?.focusSettingsSearch()
        }
        win.onKeyDownIntercept = { [weak self] event in
            self?.handleSearchKeyboardEvent(event) ?? false
        }
        buildUI()
        registerForThemeUpdates()
        if PluginManager.shared.reloadGeneration == 0 {
            Task { @MainActor in
                await PluginManager.shared.ensureLoadedAsync()
            }
        }
        refreshServiceStatusCard()
        let isRunningTests = SettingsStore.isRunningUnitTests
        var initialPage: PreferencesPageID = .general
        if restoreLastCategory && !isRunningTests,
            let savedRaw = UserDefaults.standard.string(forKey: Self.lastPageDefaultsKey),
            let saved = PreferencesPageID(rawValue: savedRaw)
        {
            initialPage = saved
        }
        showPage(initialPage)
        automationObserverID = AppState.shared.observe(.automationSettings) { [weak self] in
            guard let self, self.selectedPage == .general, self.window?.isVisible == true else { return }
            self.showPage(.general, preserveScroll: true)
        }
        tailscaleObserverID = AppState.shared.observe(.tailscale) { [weak self] in
            guard let self else { return }
            self.refreshServiceStatusCard()
            guard (self.selectedPage == .remoteHosts || self.selectedPage == .serviceHub),
                self.window?.isVisible == true
            else { return }
            guard !self.isEditingTailscaleTextField() else { return }
            self.showPage(self.selectedPage, preserveScroll: true)
        }
        sidebarObserverID = AppState.shared.observe(.sidebar) { [weak self] in
            guard let self,
                !self.isApplyingSidebarToggle,
                self.window?.isVisible == true,
                self.selectedPage == .locations
            else { return }
            self.showPage(.locations, preserveScroll: true)
        }
        aiIndexObserverID = AppState.shared.aiCoordinator.addIndexActivityObserver { [weak self] active in
            guard let self else { return }
            if active {
                let text = GotooL10n.text("prefs.ai.updatingIndex", defaultValue: "Updating local file index; stats will refresh automatically…")
                let col = AppState.shared.resolvedTheme.accent
                self.indexStatusLabel?.stringValue = text
                self.indexStatusLabel?.textColor = col
                self.serviceHubIndexStatusLabel?.stringValue = text
                self.serviceHubIndexStatusLabel?.textColor = col
            } else {
                self.refreshIndexCountAsync()
            }
        }
        pluginManagerObserverID = PluginManager.shared.observe { [weak self] in
            self?.handlePluginStateChanged()
        }
        pluginSettingsObserverID = AppState.shared.observe(.pluginSettings) { [weak self] in
            self?.handlePluginStateChanged()
        }
        profileSyncObserverID = AppState.shared.observe(.profileSync) { [weak self] in
            guard let self, self.selectedPage == .locations, self.window?.isVisible == true else { return }
            self.showPage(.locations, preserveScroll: true)
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleProfileSyncStatusNotification),
            name: ProfileSyncCoordinator.statusDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleBandwidthLimitsDidChangeNotification),
            name: TaskQueue.bandwidthLimitsDidChangeNotification,
            object: nil
        )
    }

    private func handlePluginStateChanged() {
        refreshServiceStatusCard()
        guard window?.isVisible == true else { return }
        guard selectedPage == .serviceHub || selectedPage == .plugins || selectedPage == .developer else { return }
        showPage(selectedPage, preserveScroll: true)
    }

    private func setSidebarSectionVisibleFromPreferences(_ section: SidebarToggleableSection, visible: Bool) {
        isApplyingSidebarToggle = true
        AppState.shared.setSidebarSectionVisible(section, visible: visible)
        isApplyingSidebarToggle = false
    }

    private func setShowHiddenSidebarItemsFromPreferences(_ show: Bool) {
        isApplyingSidebarToggle = true
        AppState.shared.setShowHiddenSidebarItems(show)
        isApplyingSidebarToggle = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        let obs = [automationObserverID, tailscaleObserverID, sidebarObserverID, pluginSettingsObserverID, profileSyncObserverID].compactMap { $0 }
        let aiObs = aiIndexObserverID
        let pmObs = pluginManagerObserverID
        let pullTask = ollamaPullTask
        pullTask?.cancel()
        let mcpRefreshTask = mcpStatusRefreshTask
        mcpRefreshTask?.cancel()
        let bannerTask = statusBannerDismissTask
        bannerTask?.cancel()
        let closeConfirmTask = pendingCloseConfirmationTask
        closeConfirmTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        Task { @MainActor in
            for id in obs {
                AppState.shared.removeObserver(id)
            }
            if let aiObs {
                AppState.shared.aiCoordinator.removeIndexActivityObserver(aiObs)
            }
            if let pmObs {
                PluginManager.shared.removeObserver(pmObs)
            }
        }
    }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let sideW: CGFloat = 216
        let H = content.bounds.height
        let W = content.bounds.width

        settingsSearchField.placeholderString = GotooL10n.text("prefs.search.placeholder", defaultValue: "Search settings")
        settingsSearchField.toolTip = GotooL10n.text("prefs.search.tooltip", defaultValue: "Search settings, sections, or keywords (⌘F)")
        settingsSearchField.textField.toolTip = GotooL10n.text("prefs.search.tooltip", defaultValue: "Search settings, sections, or keywords (⌘F)")
        let searchH = DesignTokens.scaledDimension(26)
        settingsSearchField.frame = NSRect(x: 12, y: H - 40 - searchH, width: sideW - 24, height: searchH)
        settingsSearchField.autoresizingMask = [.minYMargin]
        settingsSearchField.onTextChanged = { [weak self] query in
            self?.applySettingsSearch(query)
        }
        content.addSubview(settingsSearchField)

        serviceStatusCard.frame = NSRect(x: 10, y: H - 124, width: sideW - 20, height: 50)
        serviceStatusCard.autoresizingMask = [.minYMargin]
        serviceStatusCard.onClick = { [weak self] in
            self?.showPage(.serviceHub)
        }
        content.addSubview(serviceStatusCard)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cat"))
        col.width = sideW - 12
        sidebarTable.addTableColumn(col)
        sidebarTable.headerView = nil
        sidebarTable.style = .plain
        sidebarTable.backgroundColor = .clear
        sidebarTable.selectionHighlightStyle = .none
        sidebarTable.rowHeight = DesignTokens.scaledRowHeight(32)
        sidebarTable.intercellSpacing = NSSize(width: 0, height: 2)
        sidebarTable.dataSource = self
        sidebarTable.delegate = self
        sidebarTable.target = self
        sidebarTable.action = #selector(sidebarTableRowClicked(_:))
        GotooAccessibilityHelpers.labelTable(
            sidebarTable,
            label: GotooL10n.text("prefs.accessibility.categoryList", defaultValue: "Settings Categories")
        )

        sideScroll.frame = NSRect(x: 0, y: 12, width: sideW, height: max(60, H - 144))
        sideScroll.documentView = sidebarTable
        sideScroll.drawsBackground = false
        sideScroll.borderType = .noBorder
        sideScroll.autoresizingMask = [.height]
        content.addSubview(sideScroll)

        searchEmptyLabel.textColor = theme.inkTertiary
        searchEmptyLabel.frame = NSRect(x: 16, y: floor(H * 0.48), width: sideW - 32, height: 24)
        searchEmptyLabel.isHidden = true
        content.addSubview(searchEmptyLabel)

        detailCard.useSheetCanvasSurface = true
        detailCard.showsShadow = false
        detailCard.frame = NSRect(x: sideW, y: 12, width: W - sideW - 12, height: H - 24)
        detailCard.autoresizingMask = [.width, .height]
        detailCard.layoutSubtreeIfNeeded()
        content.addSubview(detailCard)

        detailContainer.frame = detailCard.contentContainer.bounds
        detailContainer.autoresizingMask = [.width, .height]
        detailCard.contentContainer.addSubview(detailContainer)

        statusBanner.isHidden = true
        statusBanner.autoresizingMask = [.width, .minYMargin]
        statusBanner.onDismiss = { [weak self] in
            self?.dismissStatusBanner()
        }

        bodyBottomFade.attach(to: bodyScroll) { [weak self] in
            guard let self, self.selectedPage != .shortcuts else { return nil }
            return self.bodyDoc.frame.height
        }
        shortcutsBottomFade.attach(to: shortcutsScroll) { [weak self] in
            guard let self, self.selectedPage == .shortcuts, self.shortcutsTable.numberOfRows > 0 else { return nil }
            return self.shortcutsTable.rect(ofRow: self.shortcutsTable.numberOfRows - 1).maxY
        }

        rebuildSidebarRows()
        refreshServiceStatusCard()
        rebuildKeyViewLoop()
    }

    /// 按确定性逻辑顺序重建设置窗口键视图循环（搜索框 → 服务状态卡 → 分类列表 → 详情内容区）。
    public func rebuildKeyViewLoop() {
        guard let window else { return }
        GotooKeyViewLoop.rebuild(
            in: window,
            orderedRoots: [
                settingsSearchField.textField,
                serviceStatusCard,
                sidebarTable,
                detailContainer,
            ],
            preferredInitialFirstResponder: sidebarTable
        )
    }

    private func assignDeterministicIdentifier(to view: NSView, kind: String, key: String) {
        if let existing = view.identifier, !existing.rawValue.isEmpty {
            return
        }
        let section = currentBuildingSectionTitle ?? "page"
        let base = "prefs.\(selectedPage.rawValue).\(section).\(kind).\(key)"
        let count = controlIdentifierCounts[base, default: 0]
        controlIdentifierCounts[base] = count + 1
        let raw = count == 0 ? base : "\(base)#\(count)"
        view.identifier = NSUserInterfaceItemIdentifier(raw)
    }

    private func activeFocusableViewInDetailContainer() -> NSView? {
        guard let responder = window?.firstResponder else { return nil }
        let candidate: NSView?
        if let textView = responder as? NSTextView,
            let owningTextField = textView.delegate as? NSTextField
        {
            candidate = owningTextField
        } else if let view = responder as? NSView {
            candidate = view
        } else {
            candidate = nil
        }
        guard let resolved = candidate, resolved.isDescendant(of: detailContainer) else {
            return nil
        }
        return resolved
    }

    private func captureDetailFocusSnapshot() -> DetailFocusSnapshot? {
        guard let activeView = activeFocusableViewInDetailContainer() else { return nil }
        let detailLoop = GotooKeyViewLoop.focusableViews(in: detailContainer)
        let index = detailLoop.firstIndex(where: { $0 === activeView })
        return DetailFocusSnapshot(
            controlIdentifier: activeView.identifier,
            detailLoopIndex: index
        )
    }

    private func canReceiveRestoredFocus(_ view: NSView) -> Bool {
        guard !view.isHiddenOrHasHiddenAncestor, view.alphaValue > 0.01 else { return false }
        if let seg = view as? GotooSegmentedPill {
            return seg.isEnabled && seg.segmentCount > 0
        }
        if let pop = view as? GotooPopUpButton {
            return pop.isEnabled && !pop.items.isEmpty
        }
        if let picker = view as? GotooFontPickerButton {
            return picker.isEnabled
        }
        if let tf = view as? NSTextField {
            return tf.isEnabled && tf.isEditable && !tf.refusesFirstResponder
        }
        if let control = view as? NSControl {
            return control.isEnabled && control.acceptsFirstResponder
        }
        return view.acceptsFirstResponder
    }

    private func restoreDetailFocus(from snapshot: DetailFocusSnapshot) {
        guard let win = window else { return }
        let detailLoop = GotooKeyViewLoop.focusableViews(in: detailContainer)
        var target: NSView?

        if let id = snapshot.controlIdentifier, !id.rawValue.isEmpty {
            target = detailLoop.first(where: { $0.identifier == id && canReceiveRestoredFocus($0) })
            if target == nil, let mcpClient = MCPClientStatusRowView.settingsClientKind(fromActionIdentifier: id) {
                target = detailLoop.first(where: {
                    MCPClientStatusRowView.settingsClientKind(fromActionIdentifier: $0.identifier) == mcpClient
                        && canReceiveRestoredFocus($0)
                })
            }
        }

        if target == nil {
            let eligible = detailLoop.filter { canReceiveRestoredFocus($0) }
            if !eligible.isEmpty {
                let idx = snapshot.detailLoopIndex ?? 0
                let clamped = max(0, min(idx, eligible.count - 1))
                target = eligible[clamped]
            }
        }

        guard let target else { return }
        _ = win.makeFirstResponder(target)
        if target.isDescendant(of: bodyDoc) {
            let rectInDoc = target.convert(target.bounds, to: bodyDoc)
            let padded = rectInDoc.insetBy(dx: 0, dy: -12)
            bodyDoc.scrollToVisible(padded)
            bodyScroll.reflectScrolledClipView(bodyScroll.contentView)
            bodyBottomFade.refreshVisibility()
        }
    }

    public func applyTextScale() {
        sidebarTable.rowHeight = DesignTokens.scaledRowHeight(32)
        shortcutsTable.rowHeight = DesignTokens.scaledRowHeight(32)
        if sidebarTable.numberOfRows > 0 {
            sidebarTable.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<sidebarTable.numberOfRows))
        }
        if shortcutsTable.numberOfRows > 0 {
            shortcutsTable.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<shortcutsTable.numberOfRows))
        }
        layoutSidebarArea()
    }

    public func applyTheme() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.backgroundColor = theme.windowBackground
        content.layer?.backgroundColor = theme.windowBackground.cgColor
        settingsSearchField.applyTheme()
        DesignTokens.refreshFonts(in: settingsSearchField)
        searchEmptyLabel.textColor = theme.inkTertiary
        DesignTokens.refreshFonts(in: serviceStatusCard)
        serviceStatusCard.refreshColors()
        refreshServiceStatusCard()
        detailCard.applyTheme()
        statusBanner.applyTheme()
        statusBanner.applyTextScale()
        DesignTokens.refreshFonts(in: shortcutSearchField)
        sideScroll.applyThemeToScrollers()
        bodyScroll.applyThemeToScrollers()
        shortcutsScroll.applyThemeToScrollers()
        applyTextScale()
        sidebarTable.reloadData()
        showPage(selectedPage)
    }

    public func selectPage(_ page: PreferencesPageID) {
        showPage(page)
    }

    public func applySettingsSearchForTesting(_ query: String) {
        settingsSearchField.stringValue = query
        applySettingsSearch(query)
    }

    public func selectSearchHitForTesting(at index: Int) {
        let hits: [PreferenceSearchEntry] = sidebarRows.compactMap {
            if case .searchHit(let entry) = $0 { return entry }
            return nil
        }
        guard let entry = hits[safe: index] else { return }
        showPage(entry.pageID, preserveScroll: false, scrollToSection: entry.sectionTitle)
    }

    private func focusSettingsSearch() {
        guard let win = window else { return }
        win.makeFirstResponder(settingsSearchField.textField)
        settingsSearchField.textField.selectText(nil)
    }

    private func handleSearchKeyboardEvent(_ event: NSEvent) -> Bool {
        guard recordingAction == nil,
            let win = window,
            let responder = win.firstResponder as? NSView,
            responder.isDescendant(of: settingsSearchField)
        else {
            return false
        }
        let isSearching = !settingsSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if event.keyCode == 53 {  // Esc
            if isSearching {
                settingsSearchField.stringValue = ""
                applySettingsSearch("")
                return true
            }
            return false
        }
        guard isSearching else { return false }
        let hitIndices = sidebarRows.indices.filter {
            if case .searchHit = sidebarRows[$0] { return true }
            return false
        }
        guard !hitIndices.isEmpty else { return false }
        switch event.keyCode {
        case 125:  // Down Arrow
            let cur = sidebarTable.selectedRow
            let next = hitIndices.first(where: { $0 > cur }) ?? hitIndices[0]
            sidebarTable.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
            sidebarTable.scrollRowToVisible(next)
            refreshVisibleSearchHitSelection()
            return true
        case 126:  // Up Arrow
            let cur = sidebarTable.selectedRow
            let prev = hitIndices.last(where: { $0 < cur }) ?? hitIndices[hitIndices.count - 1]
            sidebarTable.selectRowIndexes(IndexSet(integer: prev), byExtendingSelection: false)
            sidebarTable.scrollRowToVisible(prev)
            refreshVisibleSearchHitSelection()
            return true
        case 36, 76:  // Return / Enter
            let targetRow = hitIndices.contains(sidebarTable.selectedRow) ? sidebarTable.selectedRow : hitIndices[0]
            if case .searchHit(let entry) = sidebarRows[targetRow] {
                showPage(entry.pageID, preserveScroll: false, scrollToSection: entry.sectionTitle)
            }
            return true
        default:
            return false
        }
    }

    private func applySettingsSearch(_ rawQuery: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        rebuildSidebarRows(query: trimmed)
        layoutSidebarArea()
    }

    private func rebuildSidebarRows(query: String? = nil) {
        let q = (query ?? settingsSearchField.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            var rows: [SidebarRowItem] = []
            for (groupIdx, group) in PreferencesPageID.sidebarGroups.enumerated() {
                if groupIdx > 0 {
                    rows.append(.groupSpacer)
                }
                for page in group {
                    rows.append(.page(page))
                }
            }
            sidebarRows = rows
            searchEmptyLabel.isHidden = true
        } else {
            let hits = PreferenceSearchIndex.search(q)
            sidebarRows = hits.map { .searchHit($0) }
            searchEmptyLabel.isHidden = !hits.isEmpty
        }
        isSuppressingSidebarSelection = true
        sidebarTable.reloadData()
        if q.isEmpty {
            if let rowIdx = sidebarRows.firstIndex(where: {
                if case .page(let id) = $0 { return id == selectedPage }
                return false
            }) {
                sidebarTable.selectRowIndexes(IndexSet(integer: rowIdx), byExtendingSelection: false)
            } else {
                sidebarTable.deselectAll(nil)
            }
        } else if !sidebarRows.isEmpty {
            sidebarTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        isSuppressingSidebarSelection = false
    }

    private func layoutSidebarArea() {
        guard let content = window?.contentView else { return }
        let sideW: CGFloat = 216
        let H = content.bounds.height
        let searchH = DesignTokens.scaledDimension(26)
        let searchY = H - 40 - searchH
        settingsSearchField.frame = NSRect(x: 12, y: searchY, width: sideW - 24, height: searchH)
        let cardH = DesignTokens.scaledDimension(50)
        let cardY = searchY - 8 - cardH
        serviceStatusCard.frame = NSRect(x: 10, y: cardY, width: sideW - 20, height: cardH)
        let isSearching = !settingsSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        serviceStatusCard.isHidden = isSearching
        if isSearching {
            sideScroll.frame = NSRect(x: 0, y: 12, width: sideW, height: max(60, searchY - 20))
        } else {
            sideScroll.frame = NSRect(x: 0, y: 12, width: sideW, height: max(60, cardY - 20))
        }
        let emptyH = DesignTokens.scaledDimension(24)
        searchEmptyLabel.frame = NSRect(x: 16, y: floor(H * 0.48), width: sideW - 32, height: emptyH)
    }

    private func refreshServiceStatusCard() {
        let settings = AppState.shared.settings
        let ts = AppState.shared.tailscaleStatus
        var parts: [String] = [GotooL10n.text("prefs.serviceCard.aiReady", defaultValue: "AI Ready")]
        if ts.state.isRunning {
            parts.append(GotooL10n.text("prefs.serviceCard.tailscaleOnline", defaultValue: "Tailscale Online"))
        } else if settings.tailscaleEmbeddedEnabled {
            parts.append("Tailscale \(ts.state.statusDescription)")
        } else {
            parts.append(GotooL10n.text("prefs.serviceCard.mcpReady", defaultValue: "MCP Ready"))
        }
        if settings.pluginSystem.enabled {
            parts.append(
                String(
                    format: GotooL10n.text("prefs.serviceCard.pluginsEnabled", defaultValue: "%lld plugins enabled"),
                    Int64(PluginManager.shared.enabledPlugins.count)))
        } else {
            parts.append(GotooL10n.text("prefs.serviceCard.pluginsDisabled", defaultValue: "Plugins Disabled"))
        }
        serviceStatusCard.statusSummaryText = parts.joined(separator: " · ")
        if case .error = ts.state {
            serviceStatusCard.isServiceHealthy = false
        } else {
            serviceStatusCard.isServiceHealthy = true
        }
        serviceStatusCard.isSelected = (selectedPage == .serviceHub)
        serviceStatusCard.refreshColors()
    }

    public func showPage(_ page: PreferencesPageID, preserveScroll: Bool? = nil, scrollToSection: String? = nil) {
        stopShortcutRecording()
        highlightClearWorkItem?.cancel()
        highlightClearWorkItem = nil

        let isInPlaceRefresh = (page == selectedPage && scrollToSection == nil && !detailContainer.subviews.isEmpty)
        let focusSnapshot = isInPlaceRefresh ? captureDetailFocusSnapshot() : nil
        let shouldPreserveScroll = preserveScroll ?? (page == selectedPage && page != .shortcuts && scrollToSection == nil && !bodyDoc.subviews.isEmpty)
        let savedScrollOrigin = shouldPreserveScroll ? bodyScroll.contentView.bounds.origin : .zero
        selectedPage = page
        if !SettingsStore.isRunningUnitTests {
            UserDefaults.standard.set(page.rawValue, forKey: Self.lastPageDefaultsKey)
        }
        window?.title = String(format: GotooL10n.text("prefs.window.pageTitleFormat", defaultValue: "%@ — Gotoo Settings"), page.title)

        serviceStatusCard.isSelected = (page == .serviceHub)
        serviceStatusCard.refreshColors()

        let isSearching = !settingsSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !isSearching {
            isSuppressingSidebarSelection = true
            if let rowIdx = sidebarRows.firstIndex(where: {
                if case .page(let id) = $0 { return id == page }
                return false
            }) {
                sidebarTable.selectRowIndexes(IndexSet(integer: rowIdx), byExtendingSelection: false)
            } else {
                sidebarTable.deselectAll(nil)
            }
            isSuppressingSidebarSelection = false
            for r in 0..<sidebarRows.count {
                if case .page(let p) = sidebarRows[r],
                    let cell = sidebarTable.view(atColumn: 0, row: r, makeIfNecessary: false) as? PrefsSidebarCell
                {
                    cell.configure(descriptor: p.descriptor, selected: p == page)
                }
            }
        }

        hasDeferredAIPageRefresh = false
        flushPendingFieldDebounces()
        clearTransientRefs()
        sectionYOffsets.removeAll()
        sectionGroupBoxes.removeAll()
        currentBuildingSectionTitle = nil
        controlIdentifierCounts.removeAll()
        detailContainer.subviews.forEach { $0.removeFromSuperview() }
        bodyDoc.subviews.forEach { $0.removeFromSuperview() }

        let theme = AppState.shared.resolvedTheme
        let settings = AppState.shared.settings
        detailCard.layoutSubtreeIfNeeded()
        if detailContainer.bounds.size != detailCard.contentContainer.bounds.size {
            detailContainer.frame = detailCard.contentContainer.bounds
        }

        let W = detailContainer.bounds.width
        let H = detailContainer.bounds.height

        // 固定顶部页头（按当前全局文本缩放与实测折行高度动态计算）
        let headerW = max(120, W - 48)
        let headerTitleFont = DesignTokens.fontTitle(16.5)
        let headerSubFont = DesignTokens.fontSmall(11.5)
        let headerTitleMetrics = Self.measuredTextHeight(
            page.title,
            font: headerTitleFont,
            width: headerW,
            maxLines: 0,
            baseLineHeight: 22
        )
        let headerSubMetrics = Self.measuredTextHeight(
            page.subtitle,
            font: headerSubFont,
            width: headerW,
            maxLines: 0,
            baseLineHeight: 16
        )
        let headerTopPad: CGFloat = 14
        let headerGap: CGFloat = 4
        let headerBottomPad: CGFloat = 12
        let headerH = headerTopPad + headerTitleMetrics.height + headerGap + headerSubMetrics.height + headerBottomPad
        let headerTitleY = H - headerTopPad - headerTitleMetrics.height
        let headerSubY = headerTitleY - headerGap - headerSubMetrics.height

        headerTitleLabel.stringValue = page.title
        headerTitleLabel.font = headerTitleFont
        headerTitleLabel.textColor = theme.inkPrimary
        Self.configureWrappingLabel(headerTitleLabel, wraps: headerTitleMetrics.wraps, maxWidth: headerW)
        headerTitleLabel.frame = NSRect(x: 24, y: headerTitleY, width: headerW, height: headerTitleMetrics.height)
        headerTitleLabel.autoresizingMask = [.width, .minYMargin]

        headerSubtitleLabel.stringValue = page.subtitle
        headerSubtitleLabel.font = headerSubFont
        headerSubtitleLabel.textColor = theme.inkSecondary
        Self.configureWrappingLabel(headerSubtitleLabel, wraps: headerSubMetrics.wraps, maxWidth: headerW)
        headerSubtitleLabel.frame = NSRect(x: 24, y: headerSubY, width: headerW, height: headerSubMetrics.height)
        headerSubtitleLabel.autoresizingMask = [.width, .minYMargin]

        headerHairline.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        headerHairline.frame = NSRect(x: 24, y: H - headerH, width: headerW, height: 0.5)
        headerHairline.autoresizingMask = [.width, .minYMargin]

        detailContainer.addSubview(headerTitleLabel)
        detailContainer.addSubview(headerSubtitleLabel)
        detailContainer.addSubview(headerHairline)
        detailContainer.addSubview(statusBanner)

        let bannerLayout = layoutStatusBanner(inWidth: W, headerBottomY: H - headerH)

        if page == .shortcuts {
            buildShortcutsPage(in: detailContainer, width: W, topY: bannerLayout.shortcutsTopY, theme: theme)
            rebuildKeyViewLoop()
            if let focusSnapshot {
                restoreDetailFocus(from: focusSnapshot)
            }
            return
        }

        bodyScroll.frame = NSRect(x: 0, y: 10, width: W, height: bannerLayout.bodyScrollHeight)
        bodyScroll.autoresizingMask = [.width, .height]
        bodyScroll.drawsBackground = false
        bodyScroll.borderType = .noBorder
        bodyScroll.hasVerticalScroller = true
        if bodyScroll.documentView !== bodyDoc {
            bodyScroll.documentView = bodyDoc
        }
        detailContainer.addSubview(bodyScroll)

        bodyBottomFade.baseColor = theme.surfaceBackground
        bodyBottomFade.frame = NSRect(x: 1, y: 10, width: max(0, W - 2), height: 24)
        bodyBottomFade.autoresizingMask = [.width, .maxYMargin]
        detailContainer.addSubview(bodyBottomFade)

        let docW = W
        let contentTop: CGFloat = 14
        let nextY: CGFloat
        switch page {
        case .serviceHub:
            nextY = buildServiceHubPage(in: bodyDoc, width: docW, startY: contentTop, theme: theme)
        case .general:
            nextY = buildGeneralPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .locations:
            nextY = buildLocationsPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .remoteHosts:
            nextY = buildRemoteHostsPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .interface:
            nextY = buildInterfacePage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .themes:
            nextY = buildThemesPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .terminal:
            nextY = buildTerminalPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .shortcuts:
            nextY = contentTop
        case .quickActions:
            nextY = buildQuickActionsPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .ai:
            nextY = buildAIPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .plugins:
            nextY = buildPluginsPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .notifications:
            nextY = buildNotificationsPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        case .developer:
            nextY = buildDeveloperPage(in: bodyDoc, width: docW, startY: contentTop, settings: settings, theme: theme)
        }

        bodyDocContentHeight = nextY + 24
        bodyDoc.frame = NSRect(x: 0, y: 0, width: docW, height: max(bodyScroll.bounds.height, bodyDocContentHeight))
        bodyScroll.layoutSubtreeIfNeeded()
        if let scrollToSection, let sectionY = sectionYOffsets[scrollToSection] {
            let maxScrollY = max(0, bodyDoc.frame.height - bodyScroll.contentView.bounds.height)
            let targetY = max(0, min(maxScrollY, sectionY - 12))
            bodyScroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            highlightSectionGroupBox(titled: scrollToSection, theme: theme)
        } else if shouldPreserveScroll {
            let maxScrollY = max(0, bodyDoc.frame.height - bodyScroll.contentView.bounds.height)
            let targetY = max(0, min(savedScrollOrigin.y, maxScrollY))
            bodyScroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        } else {
            bodyScroll.contentView.scroll(to: .zero)
        }
        bodyScroll.reflectScrolledClipView(bodyScroll.contentView)
        bodyBottomFade.refreshVisibility()
        rebuildKeyViewLoop()
        if let focusSnapshot {
            restoreDetailFocus(from: focusSnapshot)
        }
    }

    private func layoutStatusBanner(inWidth width: CGFloat, headerBottomY: CGFloat) -> (shortcutsTopY: CGFloat, bodyScrollHeight: CGFloat) {
        if !statusBanner.isHidden {
            let bannerW = max(120, width - 48)
            let bannerH = statusBanner.preferredHeight(forWidth: bannerW)
            let bannerY = headerBottomY - 8 - bannerH
            statusBanner.frame = NSRect(x: 24, y: bannerY, width: bannerW, height: bannerH)
            statusBanner.layoutSubtreeIfNeeded()
            return (
                shortcutsTopY: bannerY - 8,
                bodyScrollHeight: max(80, bannerY - 16)
            )
        }
        statusBanner.frame = .zero
        return (
            shortcutsTopY: headerBottomY - 12,
            bodyScrollHeight: max(80, headerBottomY - 12)
        )
    }

    private func layoutDetailContentForStatusBanner() {
        let W = detailContainer.bounds.width
        guard W > 0 else { return }
        let headerBottomY = headerHairline.frame.minY
        let bannerLayout = layoutStatusBanner(inWidth: W, headerBottomY: headerBottomY)
        if selectedPage == .shortcuts {
            layoutShortcutsPageControls(width: W, topY: bannerLayout.shortcutsTopY)
        } else {
            bodyScroll.frame = NSRect(x: 0, y: 10, width: W, height: bannerLayout.bodyScrollHeight)
            bodyDoc.frame = NSRect(x: 0, y: 0, width: W, height: max(bodyScroll.bounds.height, bodyDocContentHeight))
            bodyBottomFade.refreshVisibility()
        }
    }

    private func presentStatus(
        _ message: String,
        severity: StatusSeverity = .info,
        category: StatusCategory = .general,
        action: StatusAction? = nil,
        announce: Bool = true,
        tag: String? = nil
    ) {
        AppState.shared.setStatus(
            message,
            severity: severity,
            category: category,
            action: action,
            announce: announce
        )

        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            dismissStatusBanner()
            return
        }

        statusBannerDismissTask?.cancel()
        statusBannerDismissTask = nil
        statusBannerTag = tag

        let theme = AppState.shared.resolvedTheme
        statusBanner.configure(message: trimmed, severity: severity, theme: theme)
        statusBanner.isHidden = false
        if statusBanner.superview !== detailContainer {
            detailContainer.addSubview(statusBanner)
        }
        layoutDetailContentForStatusBanner()

        if severity != .error {
            let delay = statusBannerAutoDismissDelayForTesting
            statusBannerDismissTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: delay)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                self.dismissStatusBanner()
            }
        }
    }

    public func dismissStatusBanner() {
        statusBannerDismissTask?.cancel()
        statusBannerDismissTask = nil
        statusBannerTag = nil
        guard !statusBanner.isHidden else { return }
        statusBanner.isHidden = true
        layoutDetailContentForStatusBanner()
    }

    private func highlightSectionGroupBox(titled sectionTitle: String, theme: ResolvedTheme) {
        guard let box = sectionGroupBoxes[sectionTitle] else { return }
        let originalColor = box.borderColor
        let originalWidth = box.borderWidth
        box.borderColor = theme.accent.withAlphaComponent(0.85)
        box.borderWidth = 1.5
        let work = DispatchWorkItem { [weak box] in
            guard let box else { return }
            box.borderColor = originalColor
            box.borderWidth = originalWidth
        }
        highlightClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25, execute: work)
    }

    private func flushPendingFieldDebounces() {
        if let work = hiddenPatternsDebounce {
            work.cancel()
            hiddenPatternsDebounce = nil
            commitHiddenPatterns()
        }
        if let work = customTerminalCommandDebounce {
            work.cancel()
            customTerminalCommandDebounce = nil
            commitCustomTerminalCommand()
        }
        if let work = customDiffCommandDebounce {
            work.cancel()
            customDiffCommandDebounce = nil
            commitCustomDiffCommand()
        }
        if let work = uploadBandwidthLimitDebounce {
            work.cancel()
            uploadBandwidthLimitDebounce = nil
            commitUploadBandwidthLimit()
        }
        if let work = downloadBandwidthLimitDebounce {
            work.cancel()
            downloadBandwidthLimitDebounce = nil
            commitDownloadBandwidthLimit()
        }
        if let work = defaultUploadFileModeDebounce {
            work.cancel()
            defaultUploadFileModeDebounce = nil
            commitDefaultUploadFileMode(normalizeFieldText: true)
        }
        if let work = defaultUploadFolderModeDebounce {
            work.cancel()
            defaultUploadFolderModeDebounce = nil
            commitDefaultUploadFolderMode(normalizeFieldText: true)
        }
        if let work = sshDefaultUsernameDebounce {
            work.cancel()
            sshDefaultUsernameDebounce = nil
            commitSSHDefaultUsername()
        }
        if let work = aiIgnoreDebounce {
            work.cancel()
            aiIgnoreDebounce = nil
            commitAIIgnorePatterns()
        }
        if let work = tsControlURLDebounce {
            work.cancel()
            tsControlURLDebounce = nil
            commitEmbeddedControlURL()
        }
        if let work = tsTagsDebounce {
            work.cancel()
            tsTagsDebounce = nil
            commitEmbeddedTags()
        }
        if let work = tsCustomCLIDebounce {
            work.cancel()
            tsCustomCLIDebounce = nil
            commitCustomTailscaleCLI()
        }
    }

    private func hasActiveTextEditInBody(ignoring ignoredField: GotooCapsuleTextField? = nil) -> Bool {
        let ignoredTextField = ignoredField?.textField
        if let responder = window?.firstResponder {
            if let textView = responder as? NSTextView {
                if let owningTextField = textView.delegate as? NSTextField,
                    owningTextField !== ignoredTextField,
                    owningTextField.isDescendant(of: bodyDoc)
                {
                    return true
                }
                if textView.delegate == nil, textView.isDescendant(of: bodyDoc) {
                    return true
                }
            } else if let textField = responder as? NSTextField,
                textField !== ignoredTextField,
                textField.isEditable,
                textField.isDescendant(of: bodyDoc)
            {
                return true
            }
        }
        let trackedFields: [GotooCapsuleTextField?] = [
            ollamaURLField,
            ollamaModelField,
            cloudURLField,
            cloudModelField,
            cloudKeyField,
            customIgnoreField,
        ]
        return trackedFields.contains { field in
            guard let field, field.textField !== ignoredTextField else { return false }
            return field.textField.currentEditor() != nil
        }
    }

    private func refreshAIPageOrDeferIfEditing() {
        guard selectedPage == .ai else { return }
        if hasActiveTextEditInBody() {
            hasDeferredAIPageRefresh = true
            return
        }
        hasDeferredAIPageRefresh = false
        showPage(.ai, preserveScroll: true)
    }

    private func flushDeferredAIPageRefreshIfNeeded(endingField: GotooCapsuleTextField?) {
        guard hasDeferredAIPageRefresh, selectedPage == .ai else { return }
        guard !hasActiveTextEditInBody(ignoring: endingField) else { return }
        hasDeferredAIPageRefresh = false
        showPage(.ai, preserveScroll: true)
    }

    private func clearTransientRefs() {
        fontPickerButtons.forEach { $0.closePopover() }
        fontPickerButtons.removeAll()
        hiddenPatternsDebounce?.cancel()
        hiddenPatternsDebounce = nil
        customTerminalCommandDebounce?.cancel()
        customTerminalCommandDebounce = nil
        customDiffCommandDebounce?.cancel()
        customDiffCommandDebounce = nil
        uploadBandwidthLimitDebounce?.cancel()
        uploadBandwidthLimitDebounce = nil
        downloadBandwidthLimitDebounce?.cancel()
        downloadBandwidthLimitDebounce = nil
        defaultUploadFileModeDebounce?.cancel()
        defaultUploadFileModeDebounce = nil
        defaultUploadFolderModeDebounce?.cancel()
        defaultUploadFolderModeDebounce = nil
        sshDefaultUsernameDebounce?.cancel()
        sshDefaultUsernameDebounce = nil
        aiIgnoreDebounce?.cancel()
        aiIgnoreDebounce = nil
        hiddenPatternsField = nil
        customTerminalCommandField = nil
        customDiffCommandField = nil
        uploadBandwidthLimitField = nil
        downloadBandwidthLimitField = nil
        defaultUploadFileModeField = nil
        defaultUploadFolderModeField = nil
        sshDefaultUsernameField = nil
        ollamaURLField = nil
        ollamaModelField = nil
        discoverLocalModelsBtn = nil
        localDiscoveryStatusLabel = nil
        activePullProgressTrack = nil
        activePullProgressFill = nil
        activePullProgressLabel = nil
        activePullProgressEntryID = nil
        cloudURLField = nil
        cloudModelField = nil
        cloudKeyField = nil
        discoverCloudModelsBtn = nil
        cloudDiscoveryStatusLabel = nil
        customIgnoreField = nil
        engineStatusLabel = nil
        indexStatusLabel = nil
        serviceHubIndexStatusLabel = nil
        mcpStatusLabel = nil
        serviceHubMCPStatusLabel = nil
        testMCPBtn = nil
        serviceHubTestMCPBtn = nil
        defaultFileManagerStatusLabel = nil
        setDefaultFileManagerBtn = nil
        restoreFinderDefaultBtn = nil
        profileSyncStatusLabel = nil
        profileSyncNowBtn = nil
        lastRenderedDefaultFileManagerStatus = nil
        tsControlURLDebounce?.cancel()
        tsControlURLDebounce = nil
        tsTagsDebounce?.cancel()
        tsTagsDebounce = nil
        tsCustomCLIDebounce?.cancel()
        tsCustomCLIDebounce = nil
        tsHostnameField = nil
        tsControlURLField = nil
        tsTagsField = nil
        tsAuthKeyField = nil
        tsCustomCLIField = nil
    }

    // MARK: - 页签：服务中枢

    private func buildServiceHubPage(in doc: NSView, width: CGFloat, startY: CGFloat, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48
        let tsStatus = AppState.shared.tailscaleStatus

        y = addSectionHeading(
            GotooL10n.text("prefs.section.serviceHub.overview", defaultValue: "Runtime Overview"), to: doc, x: cardX, y: y, width: cardW, theme: theme)

        let aiIdxLbl = NSTextField(labelWithString: GotooL10n.text("prefs.ai.loadingIndexStats", defaultValue: "Loading local semantic index stats…"))
        aiIdxLbl.font = DesignTokens.fontSmall(11)
        aiIdxLbl.textColor = theme.inkTertiary
        aiIdxLbl.lineBreakMode = .byTruncatingTail
        self.serviceHubIndexStatusLabel = aiIdxLbl

        let goAIBtn = GotooPillButton(title: GotooL10n.text("prefs.serviceHub.openAI", defaultValue: "AI & Intelligence…"), symbol: "sparkles", style: .neutral)
        goAIBtn.controlSize = .small
        goAIBtn.target = self
        goAIBtn.action = #selector(openAIPageFromHubClicked)

        let reindexBtn = GotooPillButton(title: GotooL10n.text("prefs.serviceHub.indexNow", defaultValue: "Index Now"), style: .neutral)
        reindexBtn.controlSize = .small
        reindexBtn.target = self
        reindexBtn.action = #selector(rebuildIndexClicked)

        let tsLbl = NSTextField(labelWithString: tsStatus.state.statusDescription + (tsStatus.source == .none ? "" : " · \(tsStatus.source.displayName)"))
        tsLbl.font = DesignTokens.fontSmall(11)
        tsLbl.textColor = tsStatus.state.isRunning ? theme.success : theme.inkTertiary
        tsLbl.lineBreakMode = .byTruncatingTail

        let goTSBtn = GotooPillButton(
            title: GotooL10n.text("prefs.serviceHub.openRemoteHosts", defaultValue: "Remote Hosts…"), symbol: "globe", style: .neutral)
        goTSBtn.controlSize = .small
        goTSBtn.target = self
        goTSBtn.action = #selector(openTailscaleCategoryClicked)

        let mcpLbl = NSTextField(labelWithString: formattedMCPProbeSummary(lastMCPProbeResult))
        mcpLbl.font = DesignTokens.fontSmall(11)
        mcpLbl.textColor = mcpProbeStatusColor(lastMCPProbeResult, theme: theme)
        mcpLbl.lineBreakMode = .byTruncatingTail
        self.serviceHubMCPStatusLabel = mcpLbl

        let testMCPHubBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.testMcpBtn", defaultValue: "Test MCP"), symbol: "waveform.path.ecg", style: .neutral)
        testMCPHubBtn.controlSize = .small
        testMCPHubBtn.target = self
        testMCPHubBtn.action = #selector(testMCPClicked)
        self.serviceHubTestMCPBtn = testMCPHubBtn

        let mcpHelpBtn = GotooPillButton(
            title: GotooL10n.text("prefs.serviceHub.btn.mcpHelp", defaultValue: "MCP Help"), symbol: "questionmark.circle", style: .neutral)
        mcpHelpBtn.controlSize = .small
        mcpHelpBtn.target = self
        mcpHelpBtn.action = #selector(openMCPHelpSummaryClicked)

        let goMCPAIBtn = GotooPillButton(
            title: GotooL10n.text("prefs.serviceHub.openAI", defaultValue: "AI & Intelligence…"), symbol: "sparkles", style: .neutral)
        goMCPAIBtn.controlSize = .small
        goMCPAIBtn.target = self
        goMCPAIBtn.action = #selector(openAIPageFromHubClicked)

        let pluginSettings = AppState.shared.settings.pluginSystem
        let loadedPlugins = PluginManager.shared.plugins
        let enabledPlugins = PluginManager.shared.enabledPlugins
        let pluginDiagnostics = PluginManager.shared.diagnostics
        let pluginStatusText: String
        if !pluginSettings.enabled {
            pluginStatusText = String(
                format: GotooL10n.text("prefs.serviceHub.pluginsDisabledCount", defaultValue: "Plugins disabled (%lld discovered)"), Int64(loadedPlugins.count))
        } else if pluginDiagnostics.isEmpty {
            pluginStatusText = String(
                format: GotooL10n.text("prefs.serviceHub.pluginsEnabledCount", defaultValue: "%lld enabled · %lld discovered"), Int64(enabledPlugins.count),
                Int64(loadedPlugins.count))
        } else {
            pluginStatusText = String(
                format: GotooL10n.text("prefs.serviceHub.pluginsEnabledCountWithErrors", defaultValue: "%lld enabled · %lld discovered · %lld issues"),
                Int64(enabledPlugins.count), Int64(loadedPlugins.count), Int64(pluginDiagnostics.count))
        }
        let pluginLbl = NSTextField(labelWithString: pluginStatusText)
        pluginLbl.font = DesignTokens.fontSmall(11)
        pluginLbl.textColor = (pluginSettings.enabled && pluginDiagnostics.isEmpty) ? theme.success : theme.inkTertiary
        pluginLbl.lineBreakMode = .byTruncatingTail

        let reloadPluginsHubBtn = GotooPillButton(
            title: GotooL10n.text("prefs.serviceHub.reloadPlugins", defaultValue: "Reload Plugins"), symbol: "arrow.clockwise", style: .neutral)
        reloadPluginsHubBtn.controlSize = .small
        reloadPluginsHubBtn.target = self
        reloadPluginsHubBtn.action = #selector(reloadPluginsClicked)

        let goPluginsBtn = GotooPillButton(
            title: GotooL10n.text("prefs.serviceHub.openPlugins", defaultValue: "Plugins & Community…"), symbol: "puzzlepiece.extension", style: .neutral)
        goPluginsBtn.controlSize = .small
        goPluginsBtn.target = self
        goPluginsBtn.action = #selector(openPluginsPageFromHubClicked)

        let goDevBtn = GotooPillButton(
            title: GotooL10n.text("prefs.plugins.openDevBtn", defaultValue: "Developer Tools…"), symbol: "hammer", style: .neutral)
        goDevBtn.controlSize = .small
        goDevBtn.target = self
        goDevBtn.action = #selector(openPluginsDeveloperPageClicked)

        y = addSettingGroup(
            [
                .statusAction(
                    title: GotooL10n.text("prefs.serviceHub.row.ai", defaultValue: "Local AI & Semantic Index"), statusLabel: aiIdxLbl,
                    buttons: [reindexBtn, goAIBtn]),
                .statusAction(
                    title: GotooL10n.text("prefs.serviceHub.row.tailscale", defaultValue: "Tailscale Networking"), statusLabel: tsLbl, buttons: [goTSBtn]),
                .statusAction(
                    title: GotooL10n.text("prefs.serviceHub.row.mcp", defaultValue: "Gotoo MCP External Agent Interface"), statusLabel: mcpLbl,
                    buttons: [testMCPHubBtn, mcpHelpBtn, goMCPAIBtn]),
                .statusAction(
                    title: GotooL10n.text("prefs.serviceHub.row.plugins", defaultValue: "Plugin Runtime & Community"), statusLabel: pluginLbl,
                    buttons: [reloadPluginsHubBtn, goPluginsBtn]),
                .action(
                    title: GotooL10n.text("prefs.serviceHub.row.diagnosticsLink", defaultValue: "Data Folders & Diagnostics"),
                    subtitle: GotooL10n.text(
                        "prefs.serviceHub.row.diagnosticsLinkSub",
                        defaultValue: "Open data directories, inspect MCP pending queue, and export diagnostic bundles in Developer"
                    ),
                    buttons: [goDevBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        if !shouldSkipAutomaticLiveProbes {
            refreshIndexCountAsync()
        }
        if !shouldSkipAutomaticLiveProbes || mcpProbeRunnerForTesting != nil {
            probeMCPAsync()
        }
        return y
    }

    // MARK: - 页签：主题与字体

    private func buildThemesPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading(
            GotooL10n.text("prefs.section.themes.presets", defaultValue: "Theme Presets"), to: doc, x: cardX, y: y, width: cardW, theme: theme)

        // 5 主题微缩色卡组
        let groupBox = makeGroupBox(x: cardX, y: y, width: cardW, theme: theme)
        let pad: CGFloat = 12
        let gap: CGFloat = 10
        let presets = ThemePreset.allCases
        let swatchW = floor((cardW - pad * 2 - gap * CGFloat(presets.count - 1)) / CGFloat(presets.count))
        let swatchH: CGFloat = 68

        for (idx, preset) in presets.enumerated() {
            let sx = pad + CGFloat(idx) * (swatchW + gap)
            let isSelected = (preset == settings.themePreset)
            let swatch = ThemeSwatchButton(
                preset: preset,
                appearanceMode: settings.appearanceMode,
                isSelected: isSelected
            ) { [weak self] picked in
                AppState.shared.applyTheme(preset: picked)
                self?.applyTheme()
            }
            swatch.frame = NSRect(x: sx, y: pad, width: swatchW, height: swatchH)
            groupBox.addSubview(swatch)
        }

        let subtitleLbl = NSTextField(labelWithString: "\(settings.themePreset.localizedTitle)：\(settings.themePreset.subtitle)")
        subtitleLbl.font = DesignTokens.fontSmall(11)
        subtitleLbl.textColor = theme.inkSecondary
        subtitleLbl.lineBreakMode = .byTruncatingTail
        subtitleLbl.frame = NSRect(x: pad, y: pad + swatchH + 10, width: cardW - pad * 2, height: 15)
        groupBox.addSubview(subtitleLbl)

        let boxH = pad * 2 + swatchH + 28
        groupBox.frame.size.height = boxH
        doc.addSubview(groupBox)
        y += boxH + 16

        y = addSectionHeading(
            GotooL10n.text("prefs.section.themes.appearance", defaultValue: "Appearance & Material"), to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup(
            [
                .segmented(
                    title: GotooL10n.text("prefs.themes.appearanceMode.title", defaultValue: "Appearance"),
                    subtitle: GotooL10n.text("prefs.themes.appearanceMode.sub", defaultValue: "Light, Dark, or follow macOS system appearance"),
                    titles: AppearanceMode.allCases.map(\.localizedTitle),
                    selectedIndex: AppearanceMode.allCases.firstIndex(of: settings.appearanceMode) ?? 0
                ) { [weak self] idx in
                    guard let a = AppearanceMode.allCases[safe: idx] else { return }
                    AppState.shared.applyTheme(appearance: a)
                    self?.applyTheme()
                },
                .toggle(
                    title: GotooL10n.text("prefs.themes.glassMaterial.title", defaultValue: "Floating Glass Material"),
                    subtitle: GotooL10n.text(
                        "prefs.themes.glassMaterial.sub",
                        defaultValue:
                            "Use adaptive translucent material for Command Palette and approval overlays (Liquid Glass on macOS 26+, auto-fallback when Reduce Transparency is on)"
                    ),
                    isOn: settings.ai.enableLiquidGlass
                ) { _ in
                    AppState.shared.updateSettings { $0.ai.enableLiquidGlass.toggle() }
                    AppState.shared.applyTheme(preset: AppState.shared.settings.themePreset)
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(GotooL10n.text("prefs.section.themes.fonts", defaultValue: "Custom Fonts"), to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let uiFontMissing = !settings.uiFontFamily.isEmpty && !SystemFontCatalog.isFamilyInstalled(settings.uiFontFamily)
        let uiFontSubtitle =
            uiFontMissing
            ? String(
                format: GotooL10n.text(
                    "prefs.themes.uiFontMissing", defaultValue: "Selected font \"%@\" is not installed; falling back to system default font"),
                settings.uiFontFamily)
            : GotooL10n.text("prefs.themes.uiFont.sub", defaultValue: "Used for lists, sidebar, tab bar, dialogs, and tooltips")

        y = addSettingGroup(
            [
                makeFontPickerRow(
                    mode: .ui,
                    selectedFamily: settings.uiFontFamily,
                    title: GotooL10n.text("prefs.themes.uiFont.title", defaultValue: "Interface Font"),
                    subtitle: uiFontSubtitle,
                    subtitleHighlightedWarning: uiFontMissing,
                    width: cardW
                ) { [weak self] picked in
                    AppState.shared.applyUIFontFamily(picked)
                    self?.applyTheme()
                },
                makeFontPreviewRow(
                    mode: .ui,
                    familyName: settings.uiFontFamily,
                    fontSize: 12.5
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.themes.colorRules", defaultValue: "File Color Rules (List View Only)"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        var colorRows: [SettingRow] = [
            .toggle(
                title: GotooL10n.text("prefs.themes.colorRules.enableTitle", defaultValue: "Color Files and Folders by Rules"),
                subtitle: GotooL10n.text(
                    "prefs.themes.colorRules.enableSub",
                    defaultValue: "Automatically apply text and background tints by extension, size, or recent modification"),
                isOn: settings.fileColoringEnabled
            ) { _ in
                AppState.shared.updateSettings { $0.fileColoringEnabled.toggle() }
                AppState.shared.applyDensity(AppState.shared.settings.density)
            },
            .toggle(
                title: GotooL10n.text("prefs.themes.colorRules.ignoreSelectedTitle", defaultValue: "Ignore Custom Colors When Selected"),
                subtitle: GotooL10n.text(
                    "prefs.themes.colorRules.ignoreSelectedSub", defaultValue: "Restore standard high-contrast text on selected rows to avoid color clash"),
                isOn: settings.fileColoringIgnoreSelected
            ) { _ in
                AppState.shared.updateSettings { $0.fileColoringIgnoreSelected.toggle() }
                AppState.shared.applyDensity(AppState.shared.settings.density)
            },
        ]
        for rule in settings.fileColorRules {
            let descParts: [String] = [
                rule.extensions.isEmpty
                    ? nil
                    : String(
                        format: GotooL10n.text("prefs.themes.colorRule.extensionsFormat", defaultValue: "Extensions: %@"),
                        rule.extensions.joined(separator: ", ")),
                rule.namePattern.isEmpty
                    ? nil : String(format: GotooL10n.text("prefs.themes.colorRule.nameFormat", defaultValue: "Name: %@"), rule.namePattern),
                rule.minSizeBytes.map { "≥ \(FileSizeFormatter.formatSystem($0))" },
                rule.maxModifiedAgeHours.map {
                    String(format: GotooL10n.text("prefs.themes.colorRule.modifiedWithinHours", defaultValue: "Modified within %lldh"), Int64(Int($0)))
                },
            ].compactMap { $0 }
            let ruleSub = descParts.isEmpty ? rule.target.localizedTitle : "\(rule.target.localizedTitle) · \(descParts.joined(separator: " · "))"
            let ruleID = rule.id
            let hasSwatch = (rule.textColorHex != nil || rule.backgroundColorHex != nil)
            let manageRowH = scaledManageRowHeight(title: rule.name, subtitle: ruleSub, width: cardW, hasSwatch: hasSwatch)
            colorRows.append(
                .customView(height: manageRowH) { [weak self] rowView, rowW, t in
                    self?.populateManageRow(
                        in: rowView,
                        width: rowW,
                        height: manageRowH,
                        title: rule.name,
                        subtitle: ruleSub,
                        swatchHex: rule.textColorHex ?? rule.backgroundColorHex,
                        deleteKey: "color:\(ruleID.uuidString)",
                        isOn: rule.isEnabled,
                        onToggle: { on in
                            AppState.shared.updateSettings { s in
                                if let idx = s.fileColorRules.firstIndex(where: { $0.id == ruleID }) {
                                    s.fileColorRules[idx].isEnabled = on
                                }
                            }
                            AppState.shared.applyDensity(AppState.shared.settings.density)
                        },
                        theme: t
                    )
                })
        }

        let extAddField = GotooCapsuleTextField()
        extAddField.font = DesignTokens.fontMonoDigits(11.5)
        extAddField.placeholderString = GotooL10n.text("prefs.themes.colorRules.placeholder", defaultValue: "Quick-add extension rule, e.g. log, md, csv")
        extAddField.setAccessibilityLabel(
            GotooL10n.text("prefs.accessibility.newColorRuleExt", defaultValue: "New color rule extensions")
        )
        assignDeterministicIdentifier(to: extAddField.textField, kind: "textField", key: "newColorRuleExt")
        self.newColorRuleExtField = extAddField

        let addColorRuleBtn = GotooPillButton(title: GotooL10n.text("prefs.themes.colorRules.addBtn", defaultValue: "Add Rule"), style: .accent)
        addColorRuleBtn.controlSize = .small
        addColorRuleBtn.target = self
        addColorRuleBtn.action = #selector(addColorRuleClicked)
        assignDeterministicIdentifier(to: addColorRuleBtn, kind: "button", key: "addColorRule")

        let resetColorRulesBtn = GotooPillButton(title: GotooL10n.text("prefs.common.resetDefault", defaultValue: "Reset Default"), style: .neutral)
        resetColorRulesBtn.controlSize = .small
        resetColorRulesBtn.target = self
        resetColorRulesBtn.action = #selector(resetColorRulesClicked)
        assignDeterministicIdentifier(to: resetColorRulesBtn, kind: "button", key: "resetColorRules")

        let colorAddFieldH = max(DesignTokens.scaledDimension(28), ceil(extAddField.intrinsicContentSize.height))
        let colorAddBtnH = max(DesignTokens.scaledDimension(26), ceil(addColorRuleBtn.intrinsicContentSize.height))
        let colorAddRowH = max(DesignTokens.scaledDimension(44), max(colorAddFieldH, colorAddBtnH) + 16)
        colorRows.append(
            .customView(height: colorAddRowH) { rowView, rowW, _ in
                let resetW = max(72, ceil(resetColorRulesBtn.intrinsicContentSize.width) + 8)
                let addW = max(72, ceil(addColorRuleBtn.intrinsicContentSize.width) + 8)
                let btnY = max(4, floor((colorAddRowH - colorAddBtnH) / 2))
                let fieldY = max(4, floor((colorAddRowH - colorAddFieldH) / 2))
                resetColorRulesBtn.frame = NSRect(x: rowW - 14 - resetW, y: btnY, width: resetW, height: colorAddBtnH)
                addColorRuleBtn.frame = NSRect(x: rowW - 14 - resetW - 8 - addW, y: btnY, width: addW, height: colorAddBtnH)
                extAddField.frame = NSRect(
                    x: 14,
                    y: fieldY,
                    width: max(120, addColorRuleBtn.frame.minX - 10 - 14),
                    height: colorAddFieldH
                )
                rowView.addSubview(extAddField)
                rowView.addSubview(addColorRuleBtn)
                rowView.addSubview(resetColorRulesBtn)
            })
        y = addSettingGroup(colorRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：界面与浏览

    private func buildInterfacePage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading(
            GotooL10n.text("prefs.section.interface.viewAndMotion", defaultValue: "Default View & Motion"), to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let textScalePresets: [Double] = [1.0, 1.25, 1.5, 1.75, 2.0]
        let currentTextScalePct = Int(round(settings.textScale * 100.0))
        let nearestScaleIdx =
            textScalePresets.enumerated().min(by: {
                abs($0.element - settings.textScale) < abs($1.element - settings.textScale)
            })?.offset ?? 0
        let scaleTitleText = GotooL10n.text("prefs.interface.textScale.title", defaultValue: "Global Interface Text Scale")
        let scaleSubText = String(
            format: GotooL10n.text(
                "prefs.interface.textScaleSubtitle", defaultValue: "Current: %lld%% · Use ⌘= / ⌘- / ⌘0 in View menu to zoom live (100%%–200%%)"),
            Int64(currentTextScalePct))
        let scaleTextW = max(140, cardW - 28)
        let scaleTitleFont = DesignTokens.fontBody(13)
        let scaleSubFont = DesignTokens.fontSmall(11)
        let scaleTitleMeasured = Self.measuredTextHeight(scaleTitleText, font: scaleTitleFont, width: scaleTextW, maxLines: 0, baseLineHeight: 17)
        let scaleSubMeasured = Self.measuredTextHeight(scaleSubText, font: scaleSubFont, width: scaleTextW, maxLines: 0, baseLineHeight: 15)
        let scaleCtrlH = DesignTokens.scaledDimension(26)
        let scaleRowH = 10 + scaleTitleMeasured.height + 4 + scaleSubMeasured.height + 8 + scaleCtrlH + 10
        let textScaleRow: SettingRow = .customView(height: scaleRowH) { [weak self] rowView, rowW, t in
            let padX: CGFloat = 14
            let textW = max(140, rowW - padX * 2)
            let titleLbl = Self.makeWrappingLabel(
                scaleTitleText,
                font: scaleTitleFont,
                color: t.inkPrimary,
                wraps: scaleTitleMeasured.wraps,
                maxWidth: textW
            )
            titleLbl.frame = NSRect(x: padX, y: 10, width: textW, height: scaleTitleMeasured.height)
            rowView.addSubview(titleLbl)

            let subLbl = Self.makeWrappingLabel(
                scaleSubText,
                font: scaleSubFont,
                color: t.inkTertiary,
                wraps: scaleSubMeasured.wraps,
                maxWidth: textW
            )
            subLbl.frame = NSRect(x: padX, y: 10 + scaleTitleMeasured.height + 4, width: textW, height: scaleSubMeasured.height)
            rowView.addSubview(subLbl)

            let ctrlY = 10 + scaleTitleMeasured.height + 4 + scaleSubMeasured.height + 8
            let resetBtn = GotooPillButton(title: GotooL10n.text("prefs.common.reset", defaultValue: "Reset"), style: .neutral)
            resetBtn.controlSize = .small
            resetBtn.identifier = NSUserInterfaceItemIdentifier("prefs.interface.textScale.reset")
            resetBtn.setAccessibilityLabel(GotooL10n.text("prefs.interface.textScale.resetA11y", defaultValue: "Reset global interface text scale to 100%"))
            resetBtn.isEnabled = abs(settings.textScale - 1.0) > 0.001
            resetBtn.target = self
            resetBtn.action = #selector(PreferencesWindowController.resetTextScaleClicked)
            let resetW = max(60, ceil(resetBtn.intrinsicContentSize.width) + 8)

            let seg = GotooSegmentedPill(titles: textScalePresets.map { "\(Int(round($0 * 100)))%" })
            seg.identifier = NSUserInterfaceItemIdentifier("prefs.interface.textScale.seg")
            seg.setAccessibilityLabel(scaleTitleText)
            seg.selectedIndex = nearestScaleIdx
            seg.onSelect = { idx in
                let preset = textScalePresets[safe: idx] ?? 1.0
                AppState.shared.applyTextScale(preset)
            }
            let maxSegW = max(160, rowW - padX * 2 - resetW - 10)
            let segW = min(maxSegW, max(seg.intrinsicContentSize.width + 18, 260))
            seg.frame = NSRect(x: padX, y: ctrlY, width: segW, height: scaleCtrlH)
            resetBtn.frame = NSRect(x: rowW - padX - resetW, y: ctrlY, width: resetW, height: scaleCtrlH)
            rowView.addSubview(seg)
            rowView.addSubview(resetBtn)
        }

        y = addSettingGroup(
            [
                .segmented(
                    title: GotooL10n.text("prefs.interface.defaultView.title", defaultValue: "Default View for New Tabs & Panes"),
                    subtitle: GotooL10n.text(
                        "prefs.interface.defaultView.sub", defaultValue: "Choose the initial view mode when opening a new tab or split pane"),
                    titles: ViewMode.allCases.map(\.localizedTitle),
                    selectedIndex: ViewMode.allCases.firstIndex(of: settings.defaultViewMode) ?? 0
                ) { idx in
                    guard let mode = ViewMode.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.defaultViewMode = mode }
                },
                .segmented(
                    title: GotooL10n.text("prefs.interface.aboutMacLayout.title", defaultValue: "About This Mac Layout"),
                    subtitle: GotooL10n.text(
                        "prefs.interface.aboutMacLayout.sub",
                        defaultValue: "Choose between the shareable Mac Pass with prioritized Checkup or the seven-card Classic grid"),
                    titles: AboutMacLayoutMode.allCases.map(\.localizedTitle),
                    selectedIndex: AboutMacLayoutMode.allCases.firstIndex(of: settings.aboutMacLayoutMode) ?? 0
                ) { idx in
                    guard let mode = AboutMacLayoutMode.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.aboutMacLayoutMode = mode }
                },
                .segmented(
                    title: GotooL10n.text("prefs.interface.density.title", defaultValue: "List & Sidebar Density"),
                    subtitle: GotooL10n.text("prefs.interface.density.sub", defaultValue: "Compact fits more items; spacious provides larger click targets"),
                    titles: DensityMode.allCases.map(\.localizedTitle),
                    selectedIndex: DensityMode.allCases.firstIndex(of: settings.density) ?? 1
                ) { idx in
                    guard let d = DensityMode.allCases[safe: idx] else { return }
                    AppState.shared.applyDensity(d)
                },
                textScaleRow,
                .segmented(
                    title: GotooL10n.text("prefs.interface.motion.title", defaultValue: "Interface Motion"),
                    subtitle: GotooL10n.text(
                        "prefs.interface.motion.sub",
                        defaultValue: "Controls sidebar collapse and breathing indicators; automatically disabled when macOS Reduce Motion is enabled"),
                    titles: MotionSpeed.allCases.map(\.localizedTitle),
                    selectedIndex: MotionSpeed.allCases.firstIndex(of: settings.motionSpeed) ?? 0
                ) { idx in
                    guard let m = MotionSpeed.allCases[safe: idx] else { return }
                    AppState.shared.applyMotionSpeed(m)
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.interface.sortAndGroup", defaultValue: "Sorting & Grouping"), to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let clearSavedSortBtn = GotooPillButton(
            title: GotooL10n.text("prefs.interface.sort.clearAllBtn", defaultValue: "Clear All Folder Memory"), style: .neutral)
        clearSavedSortBtn.controlSize = .small
        clearSavedSortBtn.isEnabled = !settings.folderSortPreferences.isEmpty
        clearSavedSortBtn.target = self
        clearSavedSortBtn.action = #selector(clearFolderSortPreferencesClicked)

        y = addSettingGroup(
            [
                .popup(
                    title: GotooL10n.text("prefs.interface.sort.defaultKeyTitle", defaultValue: "Default Sort By"),
                    subtitle: GotooL10n.text("prefs.interface.sort.defaultKeySub", defaultValue: "Folders without a custom sort preference use this sort key"),
                    items: SortKey.allCases.map(\.localizedTitle),
                    selectedIndex: SortKey.allCases.firstIndex(of: settings.defaultSortKey) ?? 0
                ) { [weak self] idx, _ in
                    guard let key = SortKey.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings {
                        $0.defaultSortKey = key
                        $0.defaultSortAscending = key.defaultAscending
                    }
                    AppState.shared.applyGlobalSortDefaults(applyToActivePane: true)
                    self?.showPage(.interface)
                },
                .segmented(
                    title: GotooL10n.text("prefs.interface.sort.defaultOrderTitle", defaultValue: "Default Sort Order"),
                    subtitle: GotooL10n.text("prefs.interface.sort.defaultOrderSub", defaultValue: "Choose ascending or descending as the global default"),
                    titles: [settings.defaultSortKey.ascendingLabel, settings.defaultSortKey.descendingLabel],
                    selectedIndex: settings.defaultSortAscending ? 0 : 1
                ) { idx in
                    AppState.shared.updateSettings { $0.defaultSortAscending = (idx == 0) }
                    AppState.shared.applyGlobalSortDefaults(applyToActivePane: true)
                },
                .popup(
                    title: GotooL10n.text("prefs.interface.sort.defaultGroupTitle", defaultValue: "Default Grouping"),
                    subtitle: GotooL10n.text("prefs.interface.sort.defaultGroupSub", defaultValue: "Default grouping for List, Icon, and Column views"),
                    items: GroupByKey.allCases.map(\.localizedTitle),
                    selectedIndex: GroupByKey.allCases.firstIndex(of: settings.defaultGroupBy) ?? 0
                ) { idx, _ in
                    guard let grp = GroupByKey.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.defaultGroupBy = grp }
                    AppState.shared.applyGlobalSortDefaults(applyToActivePane: true)
                },
                .segmented(
                    title: GotooL10n.text("prefs.interface.sort.folderPlacementTitle", defaultValue: "Folder Placement"),
                    subtitle: GotooL10n.text(
                        "prefs.interface.sort.folderPlacementSub", defaultValue: "Control where folders appear relative to files (excluding .app bundles)"),
                    titles: FolderPlacement.allCases.map(\.localizedTitle),
                    selectedIndex: FolderPlacement.allCases.firstIndex(of: settings.folderPlacement) ?? 0
                ) { idx in
                    guard let fp = FolderPlacement.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.folderPlacement = fp }
                    AppState.shared.notifySortSettingsChanged()
                },
                .toggle(
                    title: GotooL10n.text("prefs.interface.sort.perFolderTitle", defaultValue: "Remember Sort Per Folder"),
                    subtitle: GotooL10n.text(
                        "prefs.interface.sort.perFolderSub", defaultValue: "Save sort key, direction, and grouping separately for each folder (e.g. Downloads)"),
                    isOn: settings.rememberFolderSort
                ) { _ in
                    AppState.shared.updateSettings { $0.rememberFolderSort.toggle() }
                },
                .action(
                    title: GotooL10n.text("prefs.interface.sort.rememberedTitle", defaultValue: "Remembered Folder Sorts"),
                    subtitle: settings.folderSortPreferences.isEmpty
                        ? GotooL10n.text("prefs.interface.sort.rememberedEmpty", defaultValue: "No per-folder sort preferences saved yet")
                        : String(
                            format: GotooL10n.text("prefs.interface.rememberedFoldersCount", defaultValue: "Remembered custom sort settings for %lld folders"),
                            Int64(settings.folderSortPreferences.count)),
                    buttons: [clearSavedSortBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.interface.listAndColumns", defaultValue: "File List & Pane Columns"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text("prefs.interface.list.showHiddenTitle", defaultValue: "Always Show Hidden Files (⇧⌘.)"),
                    subtitle: GotooL10n.text("prefs.interface.list.showHiddenSub", defaultValue: "Show dotfiles and files matching custom hide patterns"),
                    isOn: settings.showHiddenFiles
                ) { _ in
                    AppState.shared.toggleShowHiddenFiles()
                },
                .toggle(
                    title: GotooL10n.text("prefs.interface.list.showExtensionsTitle", defaultValue: "Show File Extensions"),
                    subtitle: GotooL10n.text(
                        "prefs.interface.list.showExtensionsSub", defaultValue: "Display full extensions such as .swift, .pdf, and .png in lists"),
                    isOn: settings.showFileExtensions
                ) { _ in
                    AppState.shared.updateSettings { $0.showFileExtensions.toggle() }
                    AppState.shared.applyDensity(AppState.shared.settings.density)
                },
                .toggle(
                    title: GotooL10n.text("prefs.interface.list.autoCloseColsTitle", defaultValue: "Auto-Hide Secondary Columns in Narrow Panes"),
                    subtitle: GotooL10n.text(
                        "prefs.interface.list.autoCloseColsSub", defaultValue: "Keep Name and Size in quad splits or narrow windows to prevent cramped headers"),
                    isOn: settings.autoCloseListColumns
                ) { _ in
                    AppState.shared.updateSettings { $0.autoCloseListColumns.toggle() }
                    AppState.shared.applyDensity(AppState.shared.settings.density)
                },
                .toggle(
                    title: GotooL10n.text("prefs.interface.list.autoFitNameOnOpenTitle", defaultValue: "Auto-Fit Name Column on Folder Open"),
                    subtitle: GotooL10n.text(
                        "prefs.interface.list.autoFitNameOnOpenSub",
                        defaultValue: "Automatically adjust the Name column width to fit filenames when opening a folder"),
                    isOn: settings.autoFitNameColumnOnOpen
                ) { _ in
                    AppState.shared.updateSettings { $0.autoFitNameColumnOnOpen.toggle() }
                    AppState.shared.applyDensity(AppState.shared.settings.density)
                },
                .toggle(
                    title: GotooL10n.text("prefs.interface.list.calcFolderSizesTitle", defaultValue: "Calculate All Folder Sizes"),
                    subtitle: GotooL10n.text(
                        "prefs.interface.list.calcFolderSizesSub",
                        defaultValue: "Asynchronously compute local folder sizes in List view and use them when sorting by size"),
                    isOn: settings.calculateAllFolderSizes
                ) { _ in
                    AppState.shared.updateSettings { $0.calculateAllFolderSizes.toggle() }
                    AppState.shared.applyDensity(AppState.shared.settings.density)
                },
                .toggle(
                    title: GotooL10n.text("prefs.interface.list.autoFolderSymbolsTitle", defaultValue: "Automatic Folder Symbols"),
                    subtitle: GotooL10n.text(
                        "prefs.interface.list.autoFolderSymbolsSub",
                        defaultValue: "Show semantic symbols on local folders automatically while preserving custom symbols and colors"),
                    isOn: settings.automaticFolderSymbolsEnabled
                ) { _ in
                    AppState.shared.updateSettings { $0.automaticFolderSymbolsEnabled.toggle() }
                    ThumbnailService.shared.clearFolderAppearanceCache()
                    Task {
                        await FolderAppearanceService.shared.clear()
                    }
                    AppState.shared.applyDensity(AppState.shared.settings.density)
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.interface.locationAndSpace", defaultValue: "Location Highlight & Capacity Display"), to: doc, x: cardX, y: y,
            width: cardW, theme: theme)
        y = addSettingGroup(
            [
                .segmented(
                    title: GotooL10n.text("prefs.interface.location.highlightTitle", defaultValue: "External & Cloud Pane Highlight"),
                    subtitle: GotooL10n.text(
                        "prefs.interface.location.highlightSub",
                        defaultValue: "Show a color-coded location indicator border for external volumes, cloud drives, and remote servers"),
                    titles: LocationIndicationMode.allCases.map(\.localizedTitle),
                    selectedIndex: LocationIndicationMode.allCases.firstIndex(of: settings.locationIndicationMode) ?? 1
                ) { idx in
                    guard let m = LocationIndicationMode.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.locationIndicationMode = m }
                    AppState.shared.applyDensity(AppState.shared.settings.density)
                },
                .segmented(
                    title: GotooL10n.text("prefs.interface.location.spaceStyleTitle", defaultValue: "Disk & Cloud Capacity Display"),
                    subtitle: GotooL10n.text(
                        "prefs.interface.location.spaceStyleSub",
                        defaultValue: "Choose how storage capacity is visualized next to volumes and cloud accounts in the sidebar"),
                    titles: VolumeSpaceDisplayMode.allCases.map(\.localizedTitle),
                    selectedIndex: VolumeSpaceDisplayMode.allCases.firstIndex(of: settings.volumeSpaceDisplay) ?? 0
                ) { idx in
                    guard let m = VolumeSpaceDisplayMode.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.volumeSpaceDisplay = m }
                    AppState.shared.rebuildSidebarNodes()
                    AppState.shared.applyDensity(AppState.shared.settings.density)
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：通用

    private func buildGeneralPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading(
            GotooL10n.text("prefs.section.general.defaultFileManager", defaultValue: "System Integration & Default File Manager"), to: doc, x: cardX, y: y,
            width: cardW, theme: theme)
        let fmStatus = defaultFileManagerService.currentStatus()
        self.lastRenderedDefaultFileManagerStatus = fmStatus
        let fmStatusLbl = NSTextField(labelWithString: fmStatus.summaryText)
        fmStatusLbl.font = DesignTokens.fontSmall(11)
        fmStatusLbl.textColor = fmStatus.isGotooDefault ? theme.accent : theme.inkTertiary
        fmStatusLbl.lineBreakMode = .byTruncatingTail
        self.defaultFileManagerStatusLabel = fmStatusLbl

        let setDefaultBtn = GotooPillButton(
            title: fmStatus.isPartiallyGotoo
                ? GotooL10n.text("prefs.general.defaultFM.resetBtn", defaultValue: "Set as Default Again")
                : GotooL10n.text("prefs.general.defaultFM.setBtn", defaultValue: "Set as Default"),
            symbol: "checkmark.seal",
            style: .accent
        )
        setDefaultBtn.controlSize = .small
        setDefaultBtn.toolTip = GotooL10n.text(
            "prefs.general.defaultFM.setTooltip", defaultValue: "Set Gotoo as the global NSFileViewer and default handler for folders (public.folder)")
        setDefaultBtn.target = self
        setDefaultBtn.action = #selector(setAsDefaultFileManagerClicked)
        setDefaultBtn.isEnabled = !isUpdatingDefaultFileManager
        self.setDefaultFileManagerBtn = setDefaultBtn

        let restoreFinderBtn = GotooPillButton(
            title: GotooL10n.text("prefs.general.defaultFM.restoreFinderBtn", defaultValue: "Restore Finder"),
            symbol: "arrow.uturn.backward",
            style: .neutral
        )
        restoreFinderBtn.controlSize = .small
        restoreFinderBtn.toolTip = GotooL10n.text(
            "prefs.general.defaultFM.restoreFinderTooltip",
            defaultValue: "Clear global NSFileViewer and restore Finder as the default handler for folders (public.folder)")
        restoreFinderBtn.target = self
        restoreFinderBtn.action = #selector(restoreFinderDefaultClicked)
        restoreFinderBtn.isEnabled = !isUpdatingDefaultFileManager
        self.restoreFinderDefaultBtn = restoreFinderBtn

        let fmButtons: [GotooPillButton]
        if fmStatus.isGotooDefault {
            fmButtons = [restoreFinderBtn]
        } else if fmStatus.isPartiallyGotoo || !fmStatus.isFinderDefault {
            fmButtons = [setDefaultBtn, restoreFinderBtn]
        } else {
            fmButtons = [setDefaultBtn]
        }

        y = addSettingGroup(
            [
                .statusAction(
                    title: GotooL10n.text("prefs.general.defaultFM.rowTitle", defaultValue: "Set as Default File Manager"), statusLabel: fmStatusLbl,
                    buttons: fmButtons),
                .info(
                    title: GotooL10n.text("prefs.general.defaultFM.scopeTitle", defaultValue: "Scope & Notes"),
                    subtitle: GotooL10n.text(
                        "prefs.general.defaultFM.scopeSub",
                        defaultValue: "Configures both global NSFileViewer and public.folder default handler; some running apps require a restart"),
                    valueText: fmStatus.badgeText
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.general.startup", defaultValue: "Home Start View"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text("prefs.general.startup.openHomeWindowTitle", defaultValue: "Open Home in New Windows"),
                    subtitle: GotooL10n.text(
                        "prefs.general.startup.openHomeWindowSub",
                        defaultValue: "Start new windows on the Home surface when no workspace is active (disabled by default to keep folder startup)"
                    ),
                    isOn: settings.openHomeOnNewWindow
                ) { _ in
                    AppState.shared.updateSettings { $0.openHomeOnNewWindow.toggle() }
                },
                .toggle(
                    title: GotooL10n.text("prefs.general.startup.openHomeTabTitle", defaultValue: "Open Home in New Tabs"),
                    subtitle: GotooL10n.text(
                        "prefs.general.startup.openHomeTabSub",
                        defaultValue: "Open new tabs on the Home surface for quick search, recents, Downloads triage, and disk status"
                    ),
                    isOn: settings.openHomeOnNewTab
                ) { _ in
                    AppState.shared.updateSettings { $0.openHomeOnNewTab.toggle() }
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.general.menuBar", defaultValue: "Menu Bar & Apple Shortcuts"),
            to: doc, x: cardX, y: y, width: cardW, theme: theme
        )
        let addMenuBarFolderBtn = GotooPillButton(
            title: GotooL10n.text("prefs.general.menuBar.addFolderBtn", defaultValue: "Add Folder…"),
            symbol: "plus",
            style: .neutral
        )
        addMenuBarFolderBtn.font = DesignTokens.fontSmall(11.5)
        addMenuBarFolderBtn.cornerRadius = DesignTokens.radiusControl
        addMenuBarFolderBtn.horizontalPadding = 10
        addMenuBarFolderBtn.verticalPadding = 3
        addMenuBarFolderBtn.toolTip = GotooL10n.text(
            "prefs.general.menuBar.addFolderTooltip",
            defaultValue: "Pin up to 6 folders to the Menu Bar Quick Access list"
        )
        addMenuBarFolderBtn.isEnabled = settings.menuBarQuickAccessFolders.count < UserSettings.maxMenuBarQuickAccessFolders
        addMenuBarFolderBtn.target = self
        addMenuBarFolderBtn.action = #selector(addMenuBarQuickAccessFolderClicked)

        var menuBarFolderButtons: [GotooPillButton] = [addMenuBarFolderBtn]
        if !settings.menuBarQuickAccessFolders.isEmpty {
            let clearMenuBarFoldersBtn = GotooPillButton(
                title: GotooL10n.text("prefs.common.resetDefault", defaultValue: "Reset Default"),
                style: .neutral
            )
            clearMenuBarFoldersBtn.font = DesignTokens.fontSmall(11.5)
            clearMenuBarFoldersBtn.cornerRadius = DesignTokens.radiusControl
            clearMenuBarFoldersBtn.horizontalPadding = 10
            clearMenuBarFoldersBtn.verticalPadding = 3
            clearMenuBarFoldersBtn.toolTip = GotooL10n.text(
                "prefs.general.menuBar.resetFoldersTooltip",
                defaultValue: "Clear all pinned Quick Access folders"
            )
            clearMenuBarFoldersBtn.target = self
            clearMenuBarFoldersBtn.action = #selector(resetMenuBarQuickAccessFoldersClicked)
            menuBarFolderButtons.append(clearMenuBarFoldersBtn)
        }

        let openShortcutsAppBtn = GotooPillButton(
            title: GotooL10n.text("prefs.general.shortcutsApp.openBtn", defaultValue: "Open Shortcuts App"),
            symbol: "bolt.horizontal.circle",
            style: .neutral
        )
        openShortcutsAppBtn.font = DesignTokens.fontSmall(11.5)
        openShortcutsAppBtn.cornerRadius = DesignTokens.radiusControl
        openShortcutsAppBtn.horizontalPadding = 10
        openShortcutsAppBtn.verticalPadding = 3
        openShortcutsAppBtn.toolTip = GotooL10n.text(
            "prefs.general.shortcutsApp.openTooltip",
            defaultValue: "Launch the macOS Shortcuts app to browse Gotoo actions"
        )
        openShortcutsAppBtn.target = self
        openShortcutsAppBtn.action = #selector(openAppleShortcutsAppClicked)

        var menuBarRows: [SettingRow] = [
            .toggle(
                title: GotooL10n.text("prefs.general.menuBar.enableTitle", defaultValue: "Show Gotoo in Menu Bar"),
                subtitle: GotooL10n.text(
                    "prefs.general.menuBar.enableSub",
                    defaultValue: "Access recent Downloads, Quick Access folders and workspaces, or drop files onto the icon to stage in Stash Shelf"
                ),
                isOn: settings.menuBarEnabled
            ) { _ in
                AppState.shared.updateSettings { $0.menuBarEnabled.toggle() }
            },
            .action(
                title: GotooL10n.text("prefs.general.menuBar.foldersTitle", defaultValue: "Quick Access Folders"),
                subtitle: settings.menuBarQuickAccessFolders.isEmpty
                    ? GotooL10n.text(
                        "prefs.general.menuBar.foldersEmptySub",
                        defaultValue: "Pin up to 6 folders (up to 2 recent folders are shown automatically)"
                    )
                    : String(
                        format: GotooL10n.text("prefs.general.menuBar.foldersCountSub", defaultValue: "%lld of 6 pinned folders"),
                        Int64(settings.menuBarQuickAccessFolders.count)
                    ),
                buttons: menuBarFolderButtons
            ),
        ]

        for (index, dirPath) in settings.menuBarQuickAccessFolders.enumerated() {
            let expanded = (dirPath as NSString).expandingTildeInPath
            let stdPath = URL(fileURLWithPath: expanded).standardizedFileURL.path
            let shortPath = (stdPath as NSString).abbreviatingWithTildeInPath
            let btnSize = max(24, DesignTokens.scaledDimension(24))
            let controlsW = btnSize * 3 + 12
            let rowMetrics = computeRowLayoutMetrics(
                title: shortPath,
                subtitle: nil,
                x: 14,
                textW: max(100, cardW - 14 - controlsW - 24),
                baseMinRowH: 36,
                minControlH: btnSize
            )
            let rowH = rowMetrics.rowHeight
            let isFirst = index == 0
            let isLast = index == settings.menuBarQuickAccessFolders.count - 1
            menuBarRows.append(
                .customView(height: rowH) { [weak self] rowView, rowW, t in
                    let removeBtn = GotooPillButton(
                        title: "", symbol: "trash", style: .ghost, compactIconOnly: true,
                        tooltip: GotooL10n.text("prefs.general.menuBar.removeFolderTooltip", defaultValue: "Remove Quick Access folder")
                    )
                    removeBtn.controlSize = .small
                    removeBtn.frame = NSRect(
                        x: rowW - 14 - btnSize,
                        y: rowMetrics.centeredY(forControlHeight: btnSize),
                        width: btnSize,
                        height: btnSize
                    )
                    removeBtn.identifier = NSUserInterfaceItemIdentifier("menubarfolder:\(stdPath)")
                    removeBtn.target = self
                    removeBtn.action = #selector(self?.deleteManageItemClicked(_:))
                    rowView.addSubview(removeBtn)

                    let downBtn = GotooPillButton(
                        title: "", symbol: "chevron.down", style: .ghost, compactIconOnly: true,
                        tooltip: GotooL10n.text("prefs.general.menuBar.moveDownTooltip", defaultValue: "Move folder down")
                    )
                    downBtn.controlSize = .small
                    downBtn.frame = NSRect(
                        x: removeBtn.frame.minX - 6 - btnSize,
                        y: rowMetrics.centeredY(forControlHeight: btnSize),
                        width: btnSize,
                        height: btnSize
                    )
                    downBtn.tag = index
                    downBtn.isEnabled = !isLast
                    downBtn.target = self
                    downBtn.action = #selector(self?.moveMenuBarFolderDownClicked(_:))
                    rowView.addSubview(downBtn)

                    let upBtn = GotooPillButton(
                        title: "", symbol: "chevron.up", style: .ghost, compactIconOnly: true,
                        tooltip: GotooL10n.text("prefs.general.menuBar.moveUpTooltip", defaultValue: "Move folder up")
                    )
                    upBtn.controlSize = .small
                    upBtn.frame = NSRect(
                        x: downBtn.frame.minX - 6 - btnSize,
                        y: rowMetrics.centeredY(forControlHeight: btnSize),
                        width: btnSize,
                        height: btnSize
                    )
                    upBtn.tag = index
                    upBtn.isEnabled = !isFirst
                    upBtn.target = self
                    upBtn.action = #selector(self?.moveMenuBarFolderUpClicked(_:))
                    rowView.addSubview(upBtn)

                    let textW = max(100, upBtn.frame.minX - 24)
                    self?.addRowLabelsFlipped(
                        title: shortPath,
                        subtitle: nil,
                        in: rowView,
                        x: 14,
                        rowH: rowH,
                        textW: textW,
                        theme: t
                    )
                }
            )
        }

        if settings.workspaces.isEmpty {
            menuBarRows.append(
                .info(
                    title: GotooL10n.text("prefs.general.menuBar.workspacesTitle", defaultValue: "Workspaces in Menu Bar"),
                    subtitle: GotooL10n.text(
                        "prefs.general.menuBar.workspacesEmptySub",
                        defaultValue: "Save a workspace first to pin up to 4 workspaces in the Menu Bar popover"
                    ),
                    valueText: "0 / 4"
                )
            )
        } else {
            let pinnedSet = Set(settings.menuBarPinnedWorkspaceIDs)
            for workspace in settings.workspaces {
                let isPinned = pinnedSet.contains(workspace.id)
                let workspaceID = workspace.id
                let tabSub = String(
                    format: GotooL10n.text("prefs.general.menuBar.workspaceItemSub", defaultValue: "Show in Menu Bar (%lld tabs, max 4 workspaces)"),
                    Int64(workspace.tabs.count)
                )
                menuBarRows.append(
                    .toggle(
                        title: workspace.name,
                        subtitle: tabSub,
                        isOn: isPinned
                    ) { [weak self] nextState in
                        AppState.shared.updateSettings { $0.setMenuBarWorkspacePinned(workspaceID, pinned: nextState) }
                        self?.showPage(.general, preserveScroll: true)
                    }
                )
            }
        }

        menuBarRows.append(
            .action(
                title: GotooL10n.text("prefs.general.shortcutsApp.title", defaultValue: "Apple Shortcuts & Siri"),
                subtitle: GotooL10n.text(
                    "prefs.general.shortcutsApp.sub",
                    defaultValue: "Use Workspaces, Folders, Stash, Dedupe Studio, Smart Clean, Bookmark Collections, and Saved Links actions in macOS Shortcuts"
                ),
                buttons: [openShortcutsAppBtn]
            )
        )

        y = addSettingGroup(menuBarRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.general.spotlight", defaultValue: "Spotlight Search"),
            to: doc, x: cardX, y: y, width: cardW, theme: theme
        )
        let spotlightRows: [SettingRow] = [
            .toggle(
                title: GotooL10n.text("prefs.general.spotlight.workspacesTitle", defaultValue: "Index Workspaces in Spotlight"),
                subtitle: GotooL10n.text(
                    "prefs.general.spotlight.workspacesSub",
                    defaultValue: "Search and launch saved Gotoo workspaces directly from macOS Spotlight"
                ),
                isOn: settings.spotlightIndexWorkspaces
            ) { nextState in
                AppState.shared.updateSettings { $0.spotlightIndexWorkspaces = nextState }
            },
            .toggle(
                title: GotooL10n.text("prefs.general.spotlight.projectHubsTitle", defaultValue: "Index Project Hubs in Spotlight"),
                subtitle: GotooL10n.text(
                    "prefs.general.spotlight.projectHubsSub",
                    defaultValue: "Search and open active Project Hubs from Spotlight (archived hubs are excluded)"
                ),
                isOn: settings.spotlightIndexProjectHubs
            ) { nextState in
                AppState.shared.updateSettings { $0.spotlightIndexProjectHubs = nextState }
            },
            .toggle(
                title: GotooL10n.text("prefs.general.spotlight.bookmarkCollectionsTitle", defaultValue: "Index Bookmark Collections in Spotlight"),
                subtitle: GotooL10n.text(
                    "prefs.general.spotlight.bookmarkCollectionsSub",
                    defaultValue: "Search and jump straight to Gotoo bookmark collections from Spotlight"
                ),
                isOn: settings.spotlightIndexBookmarkCollections
            ) { nextState in
                AppState.shared.updateSettings { $0.spotlightIndexBookmarkCollections = nextState }
            },
            .toggle(
                title: GotooL10n.text("prefs.general.spotlight.savedLinksTitle", defaultValue: "Index Saved Links in Spotlight"),
                subtitle: GotooL10n.text(
                    "prefs.general.spotlight.savedLinksSub",
                    defaultValue: "Search saved web bookmarks in Spotlight and open them in your default browser"
                ),
                isOn: settings.spotlightIndexSavedLinks
            ) { nextState in
                AppState.shared.updateSettings { $0.spotlightIndexSavedLinks = nextState }
            },
        ]
        y = addSettingGroup(spotlightRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.general.operations", defaultValue: "Operations & Conflict Policy"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        let customizeToolbarBtn = GotooPillButton(
            title: GotooL10n.text("toolbar.context.customize", defaultValue: "Customize Toolbar…"),
            symbol: "slider.horizontal.3",
            style: .neutral
        )
        customizeToolbarBtn.font = DesignTokens.fontSmall(11.5)
        customizeToolbarBtn.cornerRadius = DesignTokens.radiusControl
        customizeToolbarBtn.horizontalPadding = 10
        customizeToolbarBtn.verticalPadding = 3
        customizeToolbarBtn.target = self
        customizeToolbarBtn.action = #selector(customizeToolbarFromPrefsClicked(_:))

        let resetToolbarBtn = GotooPillButton(
            title: GotooL10n.text("prefs.common.reset", defaultValue: "Reset"),
            style: .neutral
        )
        resetToolbarBtn.font = DesignTokens.fontSmall(11.5)
        resetToolbarBtn.cornerRadius = DesignTokens.radiusControl
        resetToolbarBtn.horizontalPadding = 10
        resetToolbarBtn.verticalPadding = 3
        resetToolbarBtn.isEnabled = (settings.toolbarActionIDs != ToolbarActionID.defaultOrder)
        resetToolbarBtn.target = self
        resetToolbarBtn.action = #selector(resetToolbarFromPrefsClicked)

        y = addSettingGroup(
            [
                .action(
                    title: GotooL10n.text("prefs.general.ops.toolbarTitle", defaultValue: "Customize Top Toolbar"),
                    subtitle: GotooL10n.text(
                        "prefs.general.ops.toolbarSub",
                        defaultValue: "Add, remove, or reorder optional file and workspace actions in the top toolbar"
                    ),
                    buttons: [customizeToolbarBtn, resetToolbarBtn]
                ),
                .toggle(
                    title: GotooL10n.text("prefs.general.ops.hoverMenuTitle", defaultValue: "Auto-Open Toolbar & Bottom Bar Menus on Hover"),
                    subtitle: GotooL10n.text(
                        "prefs.general.ops.hoverMenuSub",
                        defaultValue:
                            "Automatically open menus when hovering Workspace, Sort, Layout, Theme, Terminal, and Task Queue buttons; disable to require clicks"
                    ),
                    isOn: settings.hoverBarMenusEnabled
                ) { _ in
                    AppState.shared.updateSettings { $0.hoverBarMenusEnabled.toggle() }
                },
                .toggle(
                    title: GotooL10n.text("prefs.general.ops.confirmDeleteTitle", defaultValue: "Confirm Before Moving to Trash"),
                    subtitle: GotooL10n.text("prefs.general.ops.confirmDeleteSub", defaultValue: "Prevent accidental file deletion from stray shortcuts"),
                    isOn: settings.confirmDelete
                ) { _ in
                    AppState.shared.updateSettings { $0.confirmDelete.toggle() }
                },
                .toggle(
                    title: GotooL10n.text("prefs.general.ops.promptAppUninstallTitle", defaultValue: "Prompt to Clean Leftovers When Deleting Apps"),
                    subtitle: GotooL10n.text(
                        "prefs.general.ops.promptAppUninstallSub",
                        defaultValue:
                            "Automatically scan associated Library traces and ask whether to remove them together when deleting apps in Applications"
                    ),
                    isOn: settings.promptAppUninstallCleanup
                ) { _ in
                    AppState.shared.updateSettings { $0.promptAppUninstallCleanup.toggle() }
                },
                .toggle(
                    title: GotooL10n.text("prefs.general.ops.sameVolumeMoveTitle", defaultValue: "Move on Same Volume, Copy Across Volumes"),
                    subtitle: GotooL10n.text("prefs.general.ops.sameVolumeMoveSub", defaultValue: "Hold ⌥ while dragging to force copy"),
                    isOn: settings.sameVolumeMove
                ) { _ in
                    AppState.shared.updateSettings { $0.sameVolumeMove.toggle() }
                },
                .toggle(
                    title: GotooL10n.text("prefs.general.ops.inlineArchiveTitle", defaultValue: "Browse Archives Inline on Double-Click"),
                    subtitle: GotooL10n.text(
                        "prefs.general.ops.inlineArchiveSub",
                        defaultValue:
                            "Open .zip / .tar / .7z / .rar archives as read-only virtual folders in the current pane; disable to hand off to Archive Utility"),
                    isOn: settings.openArchivesInline
                ) { _ in
                    AppState.shared.updateSettings { $0.openArchivesInline.toggle() }
                },
                .popup(
                    title: GotooL10n.text("prefs.general.ops.conflictTitle", defaultValue: "File Name Conflict Policy"),
                    subtitle: GotooL10n.text("prefs.general.ops.conflictSub", defaultValue: "Default behavior when copying or moving onto an existing item"),
                    items: ConflictPolicyOption.allCases.map(\.localizedTitle),
                    selectedIndex: ConflictPolicyOption.allCases.firstIndex(of: settings.defaultConflictPolicy) ?? 0
                ) { idx, _ in
                    guard let c = ConflictPolicyOption.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.defaultConflictPolicy = c }
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.general.skipRules", defaultValue: "Transfer Skip Rules"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        var skipRuleRows: [SettingRow] = [
            .toggle(
                title: GotooL10n.text("prefs.general.skipRules.enabledTitle", defaultValue: "Enable Transfer Skip Rules"),
                subtitle: GotooL10n.text(
                    "prefs.general.skipRules.enabledSub",
                    defaultValue: "Skip matching files and folders during copy, move, remote upload/download, archive, and folder sync"
                ),
                isOn: settings.transferSkipRulesEnabled
            ) { _ in
                AppState.shared.updateSettings { $0.transferSkipRulesEnabled.toggle() }
            }
        ]
        for rule in settings.transferSkipRules {
            let descParts: [String] = [
                rule.patterns.isEmpty
                    ? nil
                    : "\(rule.matchMode.localizedTitle) (\(rule.matchField.localizedTitle)): \(rule.patterns.joined(separator: ", "))",
                rule.minSizeBytes.map { "≥ \(FileSizeFormatter.formatSystem($0))" },
                rule.maxSizeBytes.map { "≤ \(FileSizeFormatter.formatSystem($0))" },
                rule.minModifiedAgeHours.map {
                    String(format: GotooL10n.text("prefs.general.skipRules.olderThanHours", defaultValue: "Older than %lldh"), Int64(Int($0)))
                },
                rule.maxModifiedAgeHours.map {
                    String(format: GotooL10n.text("prefs.general.skipRules.newerThanHours", defaultValue: "Modified within %lldh"), Int64(Int($0)))
                },
            ].compactMap { $0 }
            let ruleSub = descParts.isEmpty ? rule.target.localizedTitle : "\(rule.target.localizedTitle) · \(descParts.joined(separator: " · "))"
            let ruleID = rule.id
            let editExtraW = max(24, DesignTokens.scaledDimension(24)) + 6
            let manageRowH = scaledManageRowHeight(
                title: rule.name,
                subtitle: ruleSub,
                width: cardW,
                hasSwatch: false,
                extraTrailingWidth: editExtraW
            )
            skipRuleRows.append(
                .customView(height: manageRowH) { [weak self] rowView, rowW, t in
                    self?.populateSkipRuleManageRow(
                        in: rowView,
                        width: rowW,
                        height: manageRowH,
                        title: rule.name,
                        subtitle: ruleSub,
                        ruleID: ruleID,
                        isOn: rule.isEnabled,
                        onToggle: { on in
                            AppState.shared.updateSettings { s in
                                if let idx = s.transferSkipRules.firstIndex(where: { $0.id == ruleID }) {
                                    s.transferSkipRules[idx].isEnabled = on
                                }
                            }
                        },
                        theme: t
                    )
                })
        }

        let skipAddField = GotooCapsuleTextField()
        skipAddField.font = DesignTokens.fontMonoDigits(11.5)
        skipAddField.placeholderString = GotooL10n.text(
            "prefs.general.skipRules.placeholder",
            defaultValue: "Quick-add glob patterns, e.g. *.log, build, dist"
        )
        skipAddField.setAccessibilityLabel(
            GotooL10n.text("prefs.accessibility.newSkipRulePatterns", defaultValue: "New transfer skip rule patterns")
        )
        assignDeterministicIdentifier(to: skipAddField.textField, kind: "textField", key: "newSkipRulePatterns")
        self.newSkipRulePatternField = skipAddField

        let addSkipRuleBtn = GotooPillButton(title: GotooL10n.text("prefs.general.skipRules.addBtn", defaultValue: "Add Rule"), style: .accent)
        addSkipRuleBtn.controlSize = .small
        addSkipRuleBtn.target = self
        addSkipRuleBtn.action = #selector(addSkipRuleClicked)
        assignDeterministicIdentifier(to: addSkipRuleBtn, kind: "button", key: "addSkipRule")

        let resetSkipRulesBtn = GotooPillButton(title: GotooL10n.text("prefs.common.resetDefault", defaultValue: "Reset Default"), style: .neutral)
        resetSkipRulesBtn.controlSize = .small
        resetSkipRulesBtn.target = self
        resetSkipRulesBtn.action = #selector(resetSkipRulesClicked)
        assignDeterministicIdentifier(to: resetSkipRulesBtn, kind: "button", key: "resetSkipRules")

        let skipAddFieldH = max(DesignTokens.scaledDimension(28), ceil(skipAddField.intrinsicContentSize.height))
        let skipAddBtnH = max(DesignTokens.scaledDimension(26), ceil(addSkipRuleBtn.intrinsicContentSize.height))
        let skipAddRowH = max(DesignTokens.scaledDimension(44), max(skipAddFieldH, skipAddBtnH) + 16)
        skipRuleRows.append(
            .customView(height: skipAddRowH) { rowView, rowW, _ in
                let resetW = max(72, ceil(resetSkipRulesBtn.intrinsicContentSize.width) + 8)
                let addW = max(72, ceil(addSkipRuleBtn.intrinsicContentSize.width) + 8)
                let btnY = max(4, floor((skipAddRowH - skipAddBtnH) / 2))
                let fieldY = max(4, floor((skipAddRowH - skipAddFieldH) / 2))
                resetSkipRulesBtn.frame = NSRect(x: rowW - 14 - resetW, y: btnY, width: resetW, height: skipAddBtnH)
                addSkipRuleBtn.frame = NSRect(x: rowW - 14 - resetW - 8 - addW, y: btnY, width: addW, height: skipAddBtnH)
                skipAddField.frame = NSRect(
                    x: 14,
                    y: fieldY,
                    width: max(120, addSkipRuleBtn.frame.minX - 10 - 14),
                    height: skipAddFieldH
                )
                rowView.addSubview(skipAddField)
                rowView.addSubview(addSkipRuleBtn)
                rowView.addSubview(resetSkipRulesBtn)
            })
        y = addSettingGroup(skipRuleRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.general.transferMetadata", defaultValue: "Transfer Timestamps & Permissions"),
            to: doc, x: cardX, y: y, width: cardW, theme: theme
        )
        let uploadFileModeField = GotooCapsuleTextField(frame: NSRect(x: 0, y: 0, width: 160, height: 26))
        uploadFileModeField.font = DesignTokens.fontMonoDigits(11.5)
        uploadFileModeField.placeholderString = GotooL10n.text(
            "prefs.general.transferMetadata.fileModePlaceholder",
            defaultValue: "0644 (Leave blank for default)"
        )
        uploadFileModeField.stringValue = settings.defaultUploadFileMode ?? ""
        uploadFileModeField.onTextChanged = { [weak self] _ in
            self?.scheduleCommitDefaultUploadFileMode()
        }
        uploadFileModeField.onEndEditing = { [weak self] _ in
            self?.defaultUploadFileModeDebounce?.cancel()
            self?.commitDefaultUploadFileMode(normalizeFieldText: true)
        }
        self.defaultUploadFileModeField = uploadFileModeField

        let uploadFolderModeField = GotooCapsuleTextField(frame: NSRect(x: 0, y: 0, width: 160, height: 26))
        uploadFolderModeField.font = DesignTokens.fontMonoDigits(11.5)
        uploadFolderModeField.placeholderString = GotooL10n.text(
            "prefs.general.transferMetadata.folderModePlaceholder",
            defaultValue: "0755 (Leave blank for default)"
        )
        uploadFolderModeField.stringValue = settings.defaultUploadFolderMode ?? ""
        uploadFolderModeField.onTextChanged = { [weak self] _ in
            self?.scheduleCommitDefaultUploadFolderMode()
        }
        uploadFolderModeField.onEndEditing = { [weak self] _ in
            self?.defaultUploadFolderModeDebounce?.cancel()
            self?.commitDefaultUploadFolderMode(normalizeFieldText: true)
        }
        self.defaultUploadFolderModeField = uploadFolderModeField

        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text(
                        "prefs.general.transferMetadata.preserveTimestampsTitle",
                        defaultValue: "Preserve Modification Timestamps"
                    ),
                    subtitle: GotooL10n.text(
                        "prefs.general.transferMetadata.preserveTimestampsSub",
                        defaultValue:
                            "Keep original modification times across SFTP (-p), FTP (-R / MFMT), and WebDAV downloads (Last-Modified)"
                    ),
                    isOn: settings.preserveTransferTimestamps
                ) { on in
                    AppState.shared.updateSettings { $0.preserveTransferTimestamps = on }
                },
                .toggle(
                    title: GotooL10n.text(
                        "prefs.general.transferMetadata.preservePermissionsTitle",
                        defaultValue: "Preserve POSIX Permissions"
                    ),
                    subtitle: GotooL10n.text(
                        "prefs.general.transferMetadata.preservePermissionsSub",
                        defaultValue:
                            "Keep POSIX file modes on SFTP (-p) and FTP (SITE CHMOD) transfers when no custom upload mode is set"
                    ),
                    isOn: settings.preserveTransferPermissions
                ) { on in
                    AppState.shared.updateSettings { $0.preserveTransferPermissions = on }
                },
                .textField(
                    title: GotooL10n.text(
                        "prefs.general.transferMetadata.fileModeTitle",
                        defaultValue: "Default Upload File Mode (Octal)"
                    ),
                    subtitle: GotooL10n.text(
                        "prefs.general.transferMetadata.fileModeSub",
                        defaultValue:
                            "Optional 3- or 4-digit octal mode (e.g. 0644) applied after SFTP/FTP file uploads; leave blank to keep server default or preserved mode"
                    ),
                    field: uploadFileModeField
                ),
                .textField(
                    title: GotooL10n.text(
                        "prefs.general.transferMetadata.folderModeTitle",
                        defaultValue: "Default Upload Folder Mode (Octal)"
                    ),
                    subtitle: GotooL10n.text(
                        "prefs.general.transferMetadata.folderModeSub",
                        defaultValue:
                            "Optional 3- or 4-digit octal mode (e.g. 0755) applied after SFTP/FTP folder uploads; leave blank to keep server default or preserved mode"
                    ),
                    field: uploadFolderModeField
                ),
            ],
            to: doc, x: cardX, y: y, width: cardW, theme: theme
        )

        y = addSectionHeading(
            GotooL10n.text("prefs.section.general.installer", defaultValue: "Auto-Install Packages (DMG / ZIP / App)"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text("prefs.general.installer.autoInstallTitle", defaultValue: "Auto-Open Packages & Copy to Applications"),
                    subtitle: GotooL10n.text(
                        "prefs.general.installer.autoInstallSub",
                        defaultValue:
                            "Automatically mount new .dmg packages in watched folders and copy .app to /Applications (context menu install is always available)"
                    ),
                    isOn: settings.autoInstallAppPackages
                ) { _ in
                    AppState.shared.updateSettings { $0.autoInstallAppPackages.toggle() }
                },
                .toggle(
                    title: GotooL10n.text("prefs.general.installer.autoEjectTitle", defaultValue: "Auto-Eject Mounted Disk Image After Install"),
                    subtitle: GotooL10n.text(
                        "prefs.general.installer.autoEjectSub", defaultValue: "Safely eject the disk image after copying the app from .dmg to Applications"),
                    isOn: settings.autoEjectAfterAppInstall
                ) { _ in
                    AppState.shared.updateSettings { $0.autoEjectAfterAppInstall.toggle() }
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.general.stash", defaultValue: "Stash Shelf Automation"), to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let defaultDownloadsStdPath = AutoStashService.defaultWatchDirectory.standardizedFileURL.path
        let addAutoStashDirBtn = GotooPillButton(
            title: GotooL10n.text("prefs.general.stash.addDirBtn", defaultValue: "Add Folder…"), symbol: "plus", style: .neutral)
        addAutoStashDirBtn.font = DesignTokens.fontSmall(11.5)
        addAutoStashDirBtn.cornerRadius = DesignTokens.radiusControl
        addAutoStashDirBtn.horizontalPadding = 10
        addAutoStashDirBtn.verticalPadding = 3
        addAutoStashDirBtn.toolTip = GotooL10n.text("prefs.general.stash.addDirTooltip", defaultValue: "Add additional watched folders alongside ~/Downloads")
        addAutoStashDirBtn.target = self
        addAutoStashDirBtn.action = #selector(addAutoStashDirectoryClicked)

        var autoStashDirButtons: [GotooPillButton] = [addAutoStashDirBtn]
        if !settings.autoStashDirectories.isEmpty {
            let resetAutoStashBtn = GotooPillButton(title: GotooL10n.text("prefs.common.resetDefault", defaultValue: "Reset Default"), style: .neutral)
            resetAutoStashBtn.font = DesignTokens.fontSmall(11.5)
            resetAutoStashBtn.cornerRadius = DesignTokens.radiusControl
            resetAutoStashBtn.horizontalPadding = 10
            resetAutoStashBtn.verticalPadding = 3
            resetAutoStashBtn.toolTip = GotooL10n.text("prefs.general.stash.resetTooltip", defaultValue: "Reset watched folders to default (~/Downloads)")
            resetAutoStashBtn.target = self
            resetAutoStashBtn.action = #selector(resetAutoStashDirectoriesClicked)
            autoStashDirButtons.append(resetAutoStashBtn)
        }

        let hideSecondsOptions = [3, 5, 10, 0]
        let hideSecondsTitles = [
            GotooL10n.text("prefs.general.stash.hide3s", defaultValue: "3 sec"), GotooL10n.text("prefs.general.stash.hide5s", defaultValue: "5 sec"),
            GotooL10n.text("prefs.general.stash.hide10s", defaultValue: "10 sec"), GotooL10n.text("prefs.general.stash.hideNever", defaultValue: "Never"),
        ]
        let selectedHideIdx = hideSecondsOptions.firstIndex(of: settings.stashAutoHideSeconds) ?? 1

        let expireMinuteOptions = [15, 30, 60, 0]
        let expireMinuteTitles = [
            GotooL10n.text("prefs.general.stash.expire15m", defaultValue: "15 min"), GotooL10n.text("prefs.general.stash.expire30m", defaultValue: "30 min"),
            GotooL10n.text("prefs.general.stash.expire60m", defaultValue: "60 min"), GotooL10n.text("prefs.general.stash.expireNever", defaultValue: "Never"),
        ]
        let selectedExpireIdx = expireMinuteOptions.firstIndex(of: settings.stashAutoExpireMinutes) ?? 1

        var autoStashRows: [SettingRow] = [
            .toggle(
                title: GotooL10n.text("prefs.general.stash.autoIngestTitle", defaultValue: "Auto-Add New Downloads to Stash Shelf"),
                subtitle: GotooL10n.text(
                    "prefs.general.stash.autoIngestSub",
                    defaultValue: "Watches Downloads by default, filters in-progress temporary files, and pops open the shelf when ready"),
                isOn: settings.autoStashNewItems
            ) { _ in
                AppState.shared.updateSettings { $0.autoStashNewItems.toggle() }
            },
            .segmented(
                title: GotooL10n.text("prefs.general.stash.autoHideTitle", defaultValue: "Auto-Hide Countdown After Pop-Open"),
                subtitle: GotooL10n.text(
                    "prefs.general.stash.autoHideSub", defaultValue: "Pauses while hovering the shelf; stays pinned after any interaction"),
                titles: hideSecondsTitles,
                selectedIndex: selectedHideIdx
            ) { idx in
                let sec = hideSecondsOptions[safe: idx] ?? 5
                AppState.shared.updateSettings { $0.stashAutoHideSeconds = sec }
            },
            .segmented(
                title: GotooL10n.text("prefs.general.stash.expireTitle", defaultValue: "Auto-Remove After Inactivity"),
                subtitle: GotooL10n.text(
                    "prefs.general.stash.expireSub",
                    defaultValue: "Untouched items are removed from the shelf list after timeout (original files are never deleted)"),
                titles: expireMinuteTitles,
                selectedIndex: selectedExpireIdx
            ) { idx in
                let mins = expireMinuteOptions[safe: idx] ?? 30
                AppState.shared.updateSettings { $0.stashAutoExpireMinutes = mins }
            },
            .segmented(
                title: GotooL10n.text("prefs.general.stash.smartSortTitle", defaultValue: "Smart Organize Destination Policy"),
                subtitle: GotooL10n.text(
                    "prefs.general.stash.smartSortSub",
                    defaultValue: "Choose whether Smart Organize prefers standard system folders or subfolders of the current directory"),
                titles: StashClassifyScope.allCases.map(\.localizedTitle),
                selectedIndex: StashClassifyScope.allCases.firstIndex(of: settings.stashSmartClassifyScope) ?? 0
            ) { idx in
                guard let scope = StashClassifyScope.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.stashSmartClassifyScope = scope }
            },
            .action(
                title: GotooL10n.text("prefs.general.stash.watchedDirsTitle", defaultValue: "Watched Folders"),
                subtitle: settings.autoStashDirectories.isEmpty
                    ? GotooL10n.text("prefs.general.stash.defaultDownloads", defaultValue: "~/Downloads (Default)")
                    : String(
                        format: GotooL10n.text("prefs.general.autoStashMonitoredCount", defaultValue: "Monitoring %lld folders"),
                        Int64(settings.autoStashDirectories.count)),
                buttons: autoStashDirButtons
            ),
        ]

        if !settings.autoStashDirectories.isEmpty {
            for dirPath in settings.autoStashDirectories {
                let expanded = (dirPath as NSString).expandingTildeInPath
                let stdPath = URL(fileURLWithPath: expanded).standardizedFileURL.path
                let isDefaultDownloads = (stdPath == defaultDownloadsStdPath)
                let shortPath = (stdPath as NSString).abbreviatingWithTildeInPath
                let displayTitle =
                    isDefaultDownloads
                    ? String(format: GotooL10n.text("prefs.general.autoStashDefaultFolderFormat", defaultValue: "%@ (Default)"), shortPath) : shortPath
                let delSize = max(24, DesignTokens.scaledDimension(24))
                let stashRowMetrics = computeRowLayoutMetrics(
                    title: displayTitle,
                    subtitle: nil,
                    x: 14,
                    textW: max(100, cardW - 14 - delSize - 24),
                    baseMinRowH: 36,
                    minControlH: delSize
                )
                let stashRowH = stashRowMetrics.rowHeight
                autoStashRows.append(
                    .customView(height: stashRowH) { [weak self] rowView, rowW, t in
                        let removeBtn = GotooPillButton(
                            title: "", symbol: "trash", style: .ghost, compactIconOnly: true,
                            tooltip: GotooL10n.text("prefs.general.stash.removeDirTooltip", defaultValue: "Remove watched folder"))
                        removeBtn.controlSize = .small
                        removeBtn.frame = NSRect(
                            x: rowW - 14 - delSize,
                            y: stashRowMetrics.centeredY(forControlHeight: delSize),
                            width: delSize,
                            height: delSize
                        )
                        removeBtn.identifier = NSUserInterfaceItemIdentifier("autostash:\(stdPath)")
                        removeBtn.target = self
                        removeBtn.action = #selector(self?.deleteManageItemClicked(_:))
                        rowView.addSubview(removeBtn)

                        let textW = max(100, removeBtn.frame.minX - 24)
                        self?.addRowLabelsFlipped(
                            title: displayTitle,
                            subtitle: nil,
                            in: rowView,
                            x: 14,
                            rowH: stashRowH,
                            textW: textW,
                            theme: t
                        )
                    })
            }
        }

        y = addSettingGroup(autoStashRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.general.tasksAndEditor", defaultValue: "Task Queue & Editor Integration"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        editorChoices = QuickLaunchService.detectInstalledEditors(including: settings.customEditorApp)
        let resolvedEditorPath =
            settings.customEditorApp.isEmpty
            ? QuickLaunchService.defaultEditorPath()
            : (settings.customEditorApp as NSString).expandingTildeInPath
        let stdResolvedEditorPath = URL(fileURLWithPath: resolvedEditorPath).standardizedFileURL.path
        let abbreviatedEditorPath = (resolvedEditorPath as NSString).abbreviatingWithTildeInPath
        let selectedEditorIdx =
            editorChoices.firstIndex(where: {
                URL(fileURLWithPath: $0.path).standardizedFileURL.path == stdResolvedEditorPath
            }) ?? 0

        diffToolChoices = DiffToolService.detectInstalledTools()
        let autoDiffLabel: String = {
            if let detectedDefault = diffToolChoices.first {
                return String(
                    format: GotooL10n.text("prefs.general.diffTool.autoDetected", defaultValue: "Auto-Detect (%@)"),
                    detectedDefault.displayName
                )
            }
            return GotooL10n.text("prefs.general.diffTool.autoBuiltIn", defaultValue: "Auto-Detect (Built-in Viewer)")
        }()
        let builtInDiffLabel = DiffToolPreset.builtIn.localizedTitle
        let customDiffLabel = GotooL10n.text("prefs.general.diffTool.customOption", defaultValue: "Custom Command")
        let diffPopupItems = [autoDiffLabel, builtInDiffLabel] + diffToolChoices.map(\.displayName) + [customDiffLabel]
        let trimmedDiffPreset = settings.diffToolPreset.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedDiffIdx: Int = {
            if trimmedDiffPreset == DiffToolPreset.builtIn.rawValue {
                return 1
            }
            if trimmedDiffPreset == DiffToolPreset.custom.rawValue {
                return diffPopupItems.count - 1
            }
            if let preset = DiffToolPreset(rawValue: trimmedDiffPreset),
                let matchIdx = diffToolChoices.firstIndex(where: { $0.preset == preset })
            {
                return matchIdx + 2
            }
            return 0
        }()
        let diffToolSubtitle: String = {
            if trimmedDiffPreset == DiffToolPreset.builtIn.rawValue {
                return GotooL10n.text(
                    "prefs.general.diffTool.builtInSub",
                    defaultValue: "Native side-by-side and unified diff viewer (no external tool required)"
                )
            }
            if trimmedDiffPreset == DiffToolPreset.custom.rawValue {
                return settings.customDiffToolCommand.isEmpty
                    ? GotooL10n.text("prefs.general.diffTool.customEmptySub", defaultValue: "Enter a custom CLI command with $left and $right below")
                    : settings.customDiffToolCommand
            }
            if let preset = DiffToolPreset(rawValue: trimmedDiffPreset),
                let matched = diffToolChoices.first(where: { $0.preset == preset })
            {
                return (matched.executablePath as NSString).abbreviatingWithTildeInPath
            }
            if let detectedDefault = diffToolChoices.first {
                return (detectedDefault.executablePath as NSString).abbreviatingWithTildeInPath
            }
            return GotooL10n.text(
                "prefs.general.diffTool.autoBuiltInSub",
                defaultValue: "Using built-in diff viewer (no external diff tool detected)"
            )
        }()

        let diffCmdField = GotooCapsuleTextField()
        diffCmdField.font = DesignTokens.fontMonoDigits(11.5)
        diffCmdField.placeholderString = GotooL10n.text(
            "prefs.general.diffTool.customCmdPlaceholder",
            defaultValue: "e.g. /usr/local/bin/ksdiff $left $right"
        )
        diffCmdField.stringValue = settings.customDiffToolCommand
        diffCmdField.onTextChanged = { [weak self] _ in
            self?.scheduleCommitCustomDiffCommand()
        }
        diffCmdField.onEndEditing = { [weak self] _ in
            self?.customDiffCommandDebounce?.cancel()
            self?.commitCustomDiffCommand()
        }
        self.customDiffCommandField = diffCmdField

        let bandwidthPlaceholder = GotooL10n.text("prefs.general.tasks.bandwidthLimitPlaceholder", defaultValue: "0 (Unlimited)")
        let uploadLimitField = GotooCapsuleTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 26))
        uploadLimitField.placeholderString = bandwidthPlaceholder
        uploadLimitField.stringValue = settings.uploadBandwidthLimitKBps > 0 ? "\(settings.uploadBandwidthLimitKBps)" : ""
        uploadLimitField.onTextChanged = { [weak self] _ in
            self?.scheduleCommitUploadBandwidthLimit()
        }
        uploadLimitField.onEndEditing = { [weak self] _ in
            self?.uploadBandwidthLimitDebounce?.cancel()
            self?.commitUploadBandwidthLimit()
        }
        self.uploadBandwidthLimitField = uploadLimitField

        let downloadLimitField = GotooCapsuleTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 26))
        downloadLimitField.placeholderString = bandwidthPlaceholder
        downloadLimitField.stringValue = settings.downloadBandwidthLimitKBps > 0 ? "\(settings.downloadBandwidthLimitKBps)" : ""
        downloadLimitField.onTextChanged = { [weak self] _ in
            self?.scheduleCommitDownloadBandwidthLimit()
        }
        downloadLimitField.onEndEditing = { [weak self] _ in
            self?.downloadBandwidthLimitDebounce?.cancel()
            self?.commitDownloadBandwidthLimit()
        }
        self.downloadBandwidthLimitField = downloadLimitField

        let retryAttemptOptions = [0, 1, 2, 3, 5]
        let retryAttemptTitles = [
            GotooL10n.text("prefs.general.tasks.autoRetryOff", defaultValue: "Off"),
            "1",
            "2",
            "3",
            "5",
        ]
        let selectedRetryAttemptIdx = retryAttemptOptions.firstIndex(of: settings.autoRetryMaxAttempts) ?? 3

        let retryBaseDelayOptions: [Double] = [1.0, 2.0, 5.0, 10.0]
        let retryBaseDelayTitles = [
            GotooL10n.text("prefs.general.tasks.retryDelay1s", defaultValue: "1 sec"),
            GotooL10n.text("prefs.general.tasks.retryDelay2s", defaultValue: "2 sec"),
            GotooL10n.text("prefs.general.tasks.retryDelay5s", defaultValue: "5 sec"),
            GotooL10n.text("prefs.general.tasks.retryDelay10s", defaultValue: "10 sec"),
        ]
        let selectedRetryDelayIdx =
            retryBaseDelayOptions.enumerated().min(by: {
                abs($0.element - settings.autoRetryBaseDelaySeconds) < abs($1.element - settings.autoRetryBaseDelaySeconds)
            })?.offset ?? 1

        y = addSettingGroup(
            [
                .segmented(
                    title: GotooL10n.text("prefs.general.tasks.concurrencyTitle", defaultValue: "Max Concurrent Transfers & Archives"),
                    subtitle: GotooL10n.text(
                        "prefs.general.tasks.concurrencySub", defaultValue: "Number of simultaneous copy, cloud transfer, and archive tasks (1–6)"),
                    titles: (1...6).map { "\($0)" },
                    selectedIndex: max(0, min(5, settings.maxConcurrentTasks - 1))
                ) { idx in
                    let n = max(1, min(6, idx + 1))
                    AppState.shared.updateSettings { $0.maxConcurrentTasks = n }
                    TaskQueue.shared.maxConcurrent = n
                },
                .segmented(
                    title: GotooL10n.text("prefs.general.tasks.autoRetryAttemptsTitle", defaultValue: "Automatic Retry Attempts"),
                    subtitle: GotooL10n.text(
                        "prefs.general.tasks.autoRetryAttemptsSub",
                        defaultValue: "Automatically retry transient remote transfer failures with exponential backoff"
                    ),
                    titles: retryAttemptTitles,
                    selectedIndex: selectedRetryAttemptIdx
                ) { idx in
                    let attempts = retryAttemptOptions[safe: idx] ?? 3
                    AppState.shared.updateSettings { $0.autoRetryMaxAttempts = attempts }
                    TaskQueue.shared.autoRetryMaxAttempts = attempts
                },
                .segmented(
                    title: GotooL10n.text("prefs.general.tasks.autoRetryDelayTitle", defaultValue: "Retry Backoff Base Delay"),
                    subtitle: GotooL10n.text(
                        "prefs.general.tasks.autoRetryDelaySub",
                        defaultValue: "Initial wait before the first automatic retry; subsequent retries double exponentially"
                    ),
                    titles: retryBaseDelayTitles,
                    selectedIndex: selectedRetryDelayIdx
                ) { idx in
                    let delay = retryBaseDelayOptions[safe: idx] ?? 2.0
                    AppState.shared.updateSettings { $0.autoRetryBaseDelaySeconds = delay }
                    TaskQueue.shared.autoRetryBaseDelaySeconds = delay
                },
                .toggle(
                    title: GotooL10n.text(
                        "prefs.general.tasks.verifyChecksumsTitle",
                        defaultValue: "Verify Transfer Checksums"
                    ),
                    subtitle: GotooL10n.text(
                        "prefs.general.tasks.verifyChecksumsSub",
                        defaultValue:
                            "Compare server-native digests after SFTP, FTP, and WebDAV transfers (skips unsupported servers without re-downloading)"
                    ),
                    isOn: settings.verifyTransferChecksums
                ) { isOn in
                    AppState.shared.updateSettings { $0.verifyTransferChecksums = isOn }
                    TransferChecksumVerifier.isGlobalVerificationEnabled = isOn
                },
                .textField(
                    title: GotooL10n.text("prefs.general.tasks.uploadLimitTitle", defaultValue: "Upload Speed Limit (KB/s)"),
                    subtitle: GotooL10n.text(
                        "prefs.general.tasks.uploadLimitSub",
                        defaultValue: "Maximum upload bandwidth in KB/s for WebDAV, cloud drives, SFTP, and FTP; set 0 or leave blank for unlimited"
                    ),
                    field: uploadLimitField
                ),
                .textField(
                    title: GotooL10n.text("prefs.general.tasks.downloadLimitTitle", defaultValue: "Download Speed Limit (KB/s)"),
                    subtitle: GotooL10n.text(
                        "prefs.general.tasks.downloadLimitSub",
                        defaultValue: "Maximum download bandwidth in KB/s for WebDAV, cloud drives, SFTP, and FTP; set 0 or leave blank for unlimited"
                    ),
                    field: downloadLimitField
                ),
                .popup(
                    title: GotooL10n.text("prefs.general.editor.defaultAppTitle", defaultValue: "Default App for \"Open in Editor\""),
                    subtitle: abbreviatedEditorPath,
                    items: editorChoices.map(\.name) + [GotooL10n.text("prefs.general.editor.chooseOther", defaultValue: "Choose Another App…")],
                    selectedIndex: selectedEditorIdx
                ) { [weak self] idx, _ in
                    guard let self else { return }
                    if idx == self.editorChoices.count {
                        self.browseCustomEditorClicked()
                        return
                    }
                    guard let choice = self.editorChoices[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.customEditorApp = choice.path }
                    self.showPage(.general, preserveScroll: true)
                },
                .popup(
                    title: GotooL10n.text("prefs.general.diffTool.title", defaultValue: "External Diff Tool"),
                    subtitle: diffToolSubtitle,
                    items: diffPopupItems,
                    selectedIndex: selectedDiffIdx
                ) { [weak self] idx, _ in
                    guard let self else { return }
                    if idx == 0 {
                        AppState.shared.updateSettings { $0.diffToolPreset = "" }
                    } else if idx == 1 {
                        AppState.shared.updateSettings { $0.diffToolPreset = DiffToolPreset.builtIn.rawValue }
                    } else if idx == self.diffToolChoices.count + 2 {
                        AppState.shared.updateSettings { $0.diffToolPreset = DiffToolPreset.custom.rawValue }
                    } else if let choice = self.diffToolChoices[safe: idx - 2] {
                        AppState.shared.updateSettings { $0.diffToolPreset = choice.preset.rawValue }
                    }
                    self.showPage(.general, preserveScroll: true)
                },
                .textField(
                    title: GotooL10n.text("prefs.general.diffTool.customCmdTitle", defaultValue: "Custom Diff Command"),
                    subtitle: GotooL10n.text(
                        "prefs.general.diffTool.customCmdSub",
                        defaultValue: "Supports $left and $right placeholders; executed directly without shell interpolation"
                    ),
                    field: diffCmdField
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        var editorRuleRows: [SettingRow] = []
        let editorRulesHeaderTitle = GotooL10n.text(
            "prefs.general.editorRules.title",
            defaultValue: "Per-Extension Editor Rules"
        )
        let editorRulesHeaderSub = GotooL10n.text(
            "prefs.general.editorRules.subtitle",
            defaultValue: "Map file extensions (e.g. md, swift, sql) to specific apps for \"Open in Editor\". Unmatched files use the default editor above."
        )
        let editorRulesHeaderH = scaledManageRowHeight(
            title: editorRulesHeaderTitle,
            subtitle: editorRulesHeaderSub,
            width: cardW,
            hasSwatch: false,
            extraTrailingWidth: 0
        )
        editorRuleRows.append(
            .customView(height: editorRulesHeaderH) { [weak self] rowView, rowW, t in
                self?.addRowLabelsFlipped(
                    title: editorRulesHeaderTitle,
                    subtitle: editorRulesHeaderSub,
                    in: rowView,
                    x: 14,
                    rowH: editorRulesHeaderH,
                    textW: max(120, rowW - 28),
                    wrapSubtitle: true,
                    theme: t
                )
            }
        )

        for rule in settings.fileTypeEditorRules {
            let ruleID = rule.id
            let ruleTitle =
                rule.displayExtensions.isEmpty
                ? GotooL10n.text("prefs.general.editorRules.noExtensions", defaultValue: "(No extensions)")
                : rule.displayExtensions
            let expandedAppPath = (rule.applicationPath as NSString).expandingTildeInPath
            let abbreviatedAppPath = (expandedAppPath as NSString).abbreviatingWithTildeInPath
            let appExists = !expandedAppPath.isEmpty && FileManager.default.fileExists(atPath: expandedAppPath)
            let appDisplayName = QuickLaunchService.displayNameForApp(at: rule.applicationPath)
            let ruleSub: String
            if appExists {
                ruleSub = "\(appDisplayName) · \(abbreviatedAppPath)"
            } else {
                ruleSub = String(
                    format: GotooL10n.text(
                        "prefs.general.editorRules.missingAppSub",
                        defaultValue: "%@ (App not found — will fall back to default editor)"
                    ),
                    abbreviatedAppPath.isEmpty ? appDisplayName : abbreviatedAppPath
                )
            }
            let editExtraW = max(24, DesignTokens.scaledDimension(24)) + 6
            let manageRowH = scaledManageRowHeight(
                title: ruleTitle,
                subtitle: ruleSub,
                width: cardW,
                hasSwatch: false,
                extraTrailingWidth: editExtraW
            )
            editorRuleRows.append(
                .customView(height: manageRowH) { [weak self] rowView, rowW, t in
                    self?.populateEditorRuleManageRow(
                        in: rowView,
                        width: rowW,
                        height: manageRowH,
                        title: ruleTitle,
                        subtitle: ruleSub,
                        ruleID: ruleID,
                        isOn: rule.isEnabled,
                        onToggle: { on in
                            AppState.shared.updateSettings { s in
                                if let idx = s.fileTypeEditorRules.firstIndex(where: { $0.id == ruleID }) {
                                    s.fileTypeEditorRules[idx].isEnabled = on
                                }
                            }
                        },
                        theme: t
                    )
                }
            )
        }

        let editorRuleAddField = GotooCapsuleTextField()
        editorRuleAddField.font = DesignTokens.fontMonoDigits(11.5)
        editorRuleAddField.placeholderString = GotooL10n.text(
            "prefs.general.editorRules.placeholder",
            defaultValue: "Extensions, e.g. md, markdown, sql"
        )
        editorRuleAddField.setAccessibilityLabel(
            GotooL10n.text("prefs.accessibility.newEditorRuleExtensions", defaultValue: "New per-extension editor rule extensions")
        )
        assignDeterministicIdentifier(to: editorRuleAddField.textField, kind: "textField", key: "newEditorRuleExtensions")
        self.newEditorRuleExtensionsField = editorRuleAddField

        let addEditorRuleBtn = GotooPillButton(
            title: GotooL10n.text("prefs.general.editorRules.addBtn", defaultValue: "Choose App & Add…"),
            style: .accent
        )
        addEditorRuleBtn.controlSize = .small
        addEditorRuleBtn.target = self
        addEditorRuleBtn.action = #selector(addEditorRuleClicked)
        assignDeterministicIdentifier(to: addEditorRuleBtn, kind: "button", key: "addEditorRule")

        let editorAddFieldH = max(DesignTokens.scaledDimension(28), ceil(editorRuleAddField.intrinsicContentSize.height))
        let editorAddBtnH = max(DesignTokens.scaledDimension(26), ceil(addEditorRuleBtn.intrinsicContentSize.height))
        let editorAddRowH = max(DesignTokens.scaledDimension(44), max(editorAddFieldH, editorAddBtnH) + 16)
        editorRuleRows.append(
            .customView(height: editorAddRowH) { rowView, rowW, _ in
                let addW = max(112, ceil(addEditorRuleBtn.intrinsicContentSize.width) + 12)
                let btnY = max(4, floor((editorAddRowH - editorAddBtnH) / 2))
                let fieldY = max(4, floor((editorAddRowH - editorAddFieldH) / 2))
                addEditorRuleBtn.frame = NSRect(x: rowW - 14 - addW, y: btnY, width: addW, height: editorAddBtnH)
                editorRuleAddField.frame = NSRect(
                    x: 14,
                    y: fieldY,
                    width: max(120, addEditorRuleBtn.frame.minX - 10 - 14),
                    height: editorAddFieldH
                )
                rowView.addSubview(editorRuleAddField)
                rowView.addSubview(addEditorRuleBtn)
            }
        )
        y = addSettingGroup(editorRuleRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.general.accessibility", defaultValue: "Accessibility Announcements"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text("prefs.general.a11y.nonEssentialTitle", defaultValue: "Announce Non-Essential Background Updates (VoiceOver)"),
                    subtitle: GotooL10n.text(
                        "prefs.general.a11y.nonEssentialSub",
                        defaultValue:
                            "Disable to silence low-priority announcements such as folder briefs, intermediate progress, and command filtering; errors and key completions are still announced"
                    ),
                    isOn: settings.enableBackgroundAccessibilityAnnouncements
                ) { _ in
                    AppState.shared.updateSettings { $0.enableBackgroundAccessibilityAnnouncements.toggle() }
                }
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：终端

    private func buildTerminalPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading(
            GotooL10n.text("prefs.section.terminal.integration", defaultValue: "Terminal Integration & Customization"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        terminalChoices = TerminalService.installedTerminalApps(including: settings.customTerminalApp)
        let selectedTermIdx = terminalChoices.firstIndex(where: { $0.path == settings.customTerminalApp }) ?? 0
        shellChoices = TerminalService.availableShells()
        let selectedShellIdx = shellChoices.firstIndex(where: { $0.path == settings.embeddedTerminalShell }) ?? 0

        let browseTerminalBtn = GotooPillButton(title: GotooL10n.text("prefs.common.chooseApp", defaultValue: "Choose App…"), symbol: "folder", style: .neutral)
        browseTerminalBtn.font = DesignTokens.fontSmall(11.5)
        browseTerminalBtn.cornerRadius = DesignTokens.radiusControl
        browseTerminalBtn.horizontalPadding = 10
        browseTerminalBtn.verticalPadding = 3
        browseTerminalBtn.target = self
        browseTerminalBtn.action = #selector(browseCustomTerminalClicked)

        var termRows: [SettingRow] = [
            .segmented(
                title: GotooL10n.text("prefs.terminal.modeTitle", defaultValue: "Default Terminal Mode"),
                subtitle: GotooL10n.text("prefs.terminal.modeSub", defaultValue: "How Terminal opens from the toolbar, context menu, or ⌃`"),
                titles: TerminalLaunchMode.allCases.map(\.localizedTitle),
                selectedIndex: TerminalLaunchMode.allCases.firstIndex(of: settings.terminalLaunchMode) ?? 0
            ) { [weak self] idx in
                guard let mode = TerminalLaunchMode.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.terminalLaunchMode = mode }
                AppState.shared.notifyTerminalSettingsChanged()
                self?.showPage(.terminal)
            }
        ]

        switch settings.terminalLaunchMode {
        case .embedded:
            let fontSizes = [11, 12, 13, 14]
            let roundedFont = Int(round(settings.embeddedTerminalFontSize))
            let selectedFontIdx = fontSizes.firstIndex(of: roundedFont) ?? 1
            termRows.append(contentsOf: [
                .popup(
                    title: GotooL10n.text("prefs.terminal.shellTitle", defaultValue: "Built-in Terminal Default Shell"),
                    subtitle: GotooL10n.text(
                        "prefs.terminal.shellSub", defaultValue: "Login shell used when starting a built-in terminal session in the right panel"),
                    items: shellChoices.map(\.name),
                    selectedIndex: selectedShellIdx
                ) { [weak self] idx, _ in
                    guard let choice = self?.shellChoices[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.embeddedTerminalShell = choice.path }
                },
                .toggle(
                    title: GotooL10n.text("prefs.terminal.autoCdTitle", defaultValue: "Auto-Follow Active Folder"),
                    subtitle: GotooL10n.text(
                        "prefs.terminal.autoCdSub", defaultValue: "Automatically run cd when navigating local folders while the terminal is idle"),
                    isOn: settings.embeddedTerminalFollowFolder
                ) { _ in
                    AppState.shared.updateSettings { $0.embeddedTerminalFollowFolder.toggle() }
                },
                makeFontPickerRow(
                    mode: .terminal,
                    selectedFamily: settings.terminalFontFamily,
                    title: GotooL10n.text("prefs.terminal.fontTitle", defaultValue: "Built-in Terminal Font"),
                    subtitle: GotooL10n.text("prefs.terminal.fontSub", defaultValue: "Choose from installed fonts; monospace fonts are filtered by default"),
                    subtitleHighlightedWarning: !settings.terminalFontFamily.isEmpty && !SystemFontCatalog.isFamilyInstalled(settings.terminalFontFamily),
                    width: cardW
                ) { [weak self] picked in
                    AppState.shared.applyTerminalFontFamily(picked)
                    self?.showPage(.terminal, preserveScroll: true)
                },
                .segmented(
                    title: GotooL10n.text("prefs.terminal.fontSizeTitle", defaultValue: "Built-in Terminal Font Size"),
                    subtitle: GotooL10n.text("prefs.terminal.fontSizeSub", defaultValue: "Press ⌘+ / ⌘- inside the terminal to zoom live"),
                    titles: fontSizes.map { "\($0) pt" },
                    selectedIndex: selectedFontIdx
                ) { idx in
                    let pt = fontSizes[safe: idx] ?? 12
                    AppState.shared.updateSettings { $0.embeddedTerminalFontSize = Double(pt) }
                    AppState.shared.notifyTerminalSettingsChanged()
                },
                .toggle(
                    title: GotooL10n.text("prefs.terminal.cursorBlinkTitle", defaultValue: "Built-in Terminal Cursor Blink"),
                    subtitle: GotooL10n.text(
                        "prefs.terminal.cursorBlinkSub",
                        defaultValue: "Keep cursor steady when off; also disabled when Reduce Motion is active or motion is Off"),
                    isOn: settings.embeddedTerminalCursorBlink
                ) { isOn in
                    AppState.shared.updateSettings { $0.embeddedTerminalCursorBlink = isOn }
                    AppState.shared.notifyTerminalSettingsChanged()
                },
                .popup(
                    title: GotooL10n.text("prefs.terminal.externalFallbackTitle", defaultValue: "Fallback External Terminal"),
                    subtitle: GotooL10n.text("prefs.terminal.externalFallbackSub", defaultValue: "Target app used when choosing \"Open in External Terminal\""),
                    items: terminalChoices.map(\.name),
                    selectedIndex: selectedTermIdx
                ) { [weak self] idx, _ in
                    guard let choice = self?.terminalChoices[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.customTerminalApp = choice.path }
                    AppState.shared.notifyTerminalSettingsChanged()
                },
                .action(
                    title: GotooL10n.text("prefs.terminal.customExternalPathTitle", defaultValue: "Custom External Terminal Path"),
                    subtitle: settings.customTerminalApp,
                    buttons: [browseTerminalBtn]
                ),
            ])
        case .externalApp:
            termRows.append(contentsOf: [
                .popup(
                    title: GotooL10n.text("prefs.terminal.defaultAppTitle", defaultValue: "Default App for \"Open in Terminal\""),
                    subtitle: GotooL10n.text(
                        "prefs.terminal.defaultAppSub", defaultValue: "Supports Terminal, iTerm2, Warp, Ghostty, WezTerm, Alacritty, Kitty, and more"),
                    items: terminalChoices.map(\.name),
                    selectedIndex: selectedTermIdx
                ) { [weak self] idx, _ in
                    guard let choice = self?.terminalChoices[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.customTerminalApp = choice.path }
                    AppState.shared.notifyTerminalSettingsChanged()
                },
                .action(
                    title: GotooL10n.text("prefs.terminal.browseAppTitle", defaultValue: "Browse Other Terminal App (.app)"),
                    subtitle: settings.customTerminalApp,
                    buttons: [browseTerminalBtn]
                ),
            ])
        case .customCommand:
            let cmdField = GotooCapsuleTextField()
            cmdField.font = DesignTokens.fontMonoDigits(11.5)
            cmdField.placeholderString = GotooL10n.text(
                "prefs.terminal.customCmdPlaceholder", defaultValue: "e.g. open -na Ghostty --args --working-directory=$folder")
            cmdField.stringValue = settings.customTerminalCommand
            cmdField.onTextChanged = { [weak self] _ in
                self?.scheduleCommitCustomTerminalCommand()
            }
            cmdField.onEndEditing = { [weak self] _ in
                self?.customTerminalCommandDebounce?.cancel()
                self?.commitCustomTerminalCommand()
            }
            self.customTerminalCommandField = cmdField
            termRows.append(
                .textField(
                    title: GotooL10n.text("prefs.terminal.customCmdTitle", defaultValue: "Custom Terminal Command"),
                    subtitle: GotooL10n.text(
                        "prefs.terminal.customCmdSub", defaultValue: "Supports $folder (current path) and $name (folder name), executed in the current folder"),
                    field: cmdField
                )
            )
        }

        y = addSettingGroup(termRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.terminal.autocomplete", defaultValue: "Command Memory & Autocomplete"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        let clearTermMemBtn = GotooPillButton(title: GotooL10n.text("prefs.terminal.clearMemoryBtn", defaultValue: "Clear Memory"), style: .destructive)
        clearTermMemBtn.font = DesignTokens.fontSmall(11.5)
        clearTermMemBtn.cornerRadius = DesignTokens.radiusControl
        clearTermMemBtn.horizontalPadding = 10
        clearTermMemBtn.verticalPadding = 3
        clearTermMemBtn.target = self
        clearTermMemBtn.action = #selector(clearTerminalMemoryClicked)

        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text("prefs.terminal.memoryEnableTitle", defaultValue: "Enable Command Memory & Ghost Autocomplete"),
                    subtitle: GotooL10n.text(
                        "prefs.terminal.memoryEnableSub",
                        defaultValue: "Remembers frequent commands per folder and SSH host with → accept, ⌥→ word-accept, and ⌃R search"),
                    isOn: settings.embeddedTerminalAutocompleteEnabled
                ) { _ in
                    AppState.shared.updateSettings { $0.embeddedTerminalAutocompleteEnabled.toggle() }
                },
                .toggle(
                    title: GotooL10n.text("prefs.terminal.popupEnableTitle", defaultValue: "Show Lightweight Suggestion Popup While Typing"),
                    subtitle: GotooL10n.text(
                        "prefs.terminal.popupEnableSub", defaultValue: "Show history suggestions near the cursor after ≥ 2 chars; ⌃N/⌃P to select, ⌥↵ to run"),
                    isOn: settings.embeddedTerminalShowSuggestionPopup
                ) { _ in
                    AppState.shared.updateSettings { $0.embeddedTerminalShowSuggestionPopup.toggle() }
                },
                .toggle(
                    title: GotooL10n.text("prefs.terminal.importHistoryTitle", defaultValue: "Import Local Shell History (zsh / bash / fish)"),
                    subtitle: GotooL10n.text(
                        "prefs.terminal.importHistorySub",
                        defaultValue: "Read-only import from ~/.zsh_history, ~/.bash_history, and fish_history; automatically filters credentials"),
                    isOn: settings.embeddedTerminalImportShellHistory
                ) { _ in
                    AppState.shared.updateSettings { $0.embeddedTerminalImportShellHistory.toggle() }
                    if AppState.shared.settings.embeddedTerminalImportShellHistory {
                        TerminalCommandMemoryStore.shared.loadAsync(importShellHistory: true)
                    }
                },
                .action(
                    title: GotooL10n.text("prefs.terminal.memoryStoreTitle", defaultValue: "Local Terminal Command Memory"),
                    subtitle: String(
                        format: GotooL10n.text("prefs.terminal.memoryCount", defaultValue: "Currently storing %lld non-sensitive command records"),
                        Int64(TerminalCommandMemoryStore.shared.recordCount)),
                    buttons: [clearTermMemBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：位置与工作区

    private func buildLocationsPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading(
            GotooL10n.text("prefs.section.locations.sidebarVisibility", defaultValue: "Sidebar Section Visibility"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        var sidebarVisRows: [SettingRow] = [
            .toggle(
                title: GotooL10n.text("prefs.locations.showRemoteTitle", defaultValue: "Show \"Remote Servers\" Section in Sidebar"),
                subtitle: GotooL10n.text(
                    "prefs.locations.showRemoteSub",
                    defaultValue: "Turn off to hide Remote Servers in the sidebar (can be re-enabled here or from the context menu)"),
                isOn: settings.showRemoteLocations
            ) { [weak self] visible in
                self?.setSidebarSectionVisibleFromPreferences(.remoteServers, visible: visible)
            },
            .toggle(
                title: GotooL10n.text("prefs.locations.showTailscaleTitle", defaultValue: "Show \"Tailscale\" Section in Sidebar"),
                subtitle: GotooL10n.text(
                    "prefs.locations.showTailscaleSub", defaultValue: "Turn off to hide Tailscale in the sidebar (local host is auto-filtered)"),
                isOn: settings.showTailscaleInSidebar
            ) { [weak self] visible in
                self?.setSidebarSectionVisibleFromPreferences(.tailscale, visible: visible)
            },
            .toggle(
                title: GotooL10n.text("prefs.locations.showCloudTitle", defaultValue: "Show \"Cloud Storage\" Section in Sidebar"), subtitle: nil,
                isOn: settings.showCloudLocations
            ) { [weak self] visible in
                self?.setSidebarSectionVisibleFromPreferences(.cloud, visible: visible)
            },
            .toggle(
                title: GotooL10n.text("prefs.locations.showVolumesTitle", defaultValue: "Show \"Volumes\" Section in Sidebar"), subtitle: nil,
                isOn: settings.showVolumesSection
            ) { [weak self] visible in
                self?.setSidebarSectionVisibleFromPreferences(.volumes, visible: visible)
            },
            .toggle(
                title: GotooL10n.text("prefs.locations.showHiddenItemsTitle", defaultValue: "Show Individually Hidden Sidebar Items"),
                subtitle: GotooL10n.text(
                    "prefs.locations.showHiddenItemsSub",
                    defaultValue: "Display hidden hosts/devices dimly in the sidebar so you can unhide them via right-click"),
                isOn: settings.showHiddenSidebarItems
            ) { [weak self] visible in
                self?.setShowHiddenSidebarItemsFromPreferences(visible)
            },
            .toggle(
                title: GotooL10n.text("prefs.locations.colorfulSidebarIconsTitle", defaultValue: "Colourful Sidebar Icons"),
                subtitle: GotooL10n.text(
                    "prefs.locations.colorfulSidebarIconsSub",
                    defaultValue: "Tint sidebar locations, volumes, and smart sections with semantic colours while keeping custom folder and tag colours"
                ),
                isOn: settings.colorfulSidebarIcons
            ) { enabled in
                AppState.shared.setColorfulSidebarIcons(enabled)
            },
        ]
        if !settings.hiddenSidebarItemIDs.isEmpty {
            let restoreAllBtn = GotooPillButton(title: GotooL10n.text("prefs.locations.restoreAllHiddenBtn", defaultValue: "Restore All"), style: .neutral)
            restoreAllBtn.controlSize = .small
            restoreAllBtn.target = self
            restoreAllBtn.action = #selector(unhideAllSidebarItemsClicked)
            sidebarVisRows.append(
                .action(
                    title: GotooL10n.text("prefs.locations.hiddenItemsTitle", defaultValue: "Individually Hidden Sidebar Items"),
                    subtitle: String(
                        format: GotooL10n.text(
                            "prefs.locations.hiddenItemsCount", defaultValue: "%lld items hidden; enable the toggle above to view or restore all"),
                        Int64(settings.hiddenSidebarItemIDs.count)),
                    buttons: [restoreAllBtn]
                ))
        }
        y = addSettingGroup(sidebarVisRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        let gCount = settings.cloudAccounts.filter { $0.provider == .googleDrive }.count
        let pCount = settings.cloudAccounts.filter { $0.provider == .cloud123 }.count
        let cloudSub: String
        if settings.cloudAccounts.isEmpty {
            cloudSub = GotooL10n.text(
                "prefs.locations.cloudEmptySub", defaultValue: "No cloud drives connected · Supports Google Drive and 123Pan (Keychain storage)")
        } else {
            let names = settings.cloudAccounts.prefix(3).map(\.displayName).joined(separator: GotooL10n.text("prefs.plugins.listSeparator", defaultValue: ", "))
            cloudSub = String(
                format: GotooL10n.text("prefs.locations.cloudConnectedSummary", defaultValue: "Connected %lld accounts (Google Drive %lld · 123Pan %lld): %@"),
                Int64(settings.cloudAccounts.count), Int64(gCount), Int64(pCount), names)
        }

        let cloudBtn = GotooPillButton(
            title: GotooL10n.text("prefs.locations.manageCloudBtn", defaultValue: "Connect / Manage Cloud…"), symbol: "icloud.and.arrow.up", style: .neutral)
        cloudBtn.controlSize = .small
        cloudBtn.target = self
        cloudBtn.action = #selector(openCloudDriveManagerClicked)

        let srvSub =
            settings.savedServers.isEmpty
            ? GotooL10n.text("prefs.locations.serversEmptySub", defaultValue: "Supports SFTP (with ~/.ssh key permission checks) and WebDAV / HTTPS")
            : String(
                format: GotooL10n.text("prefs.locations.savedServersSummary", defaultValue: "%lld saved server profiles; passwords stored in Keychain only"),
                Int64(settings.savedServers.count))
        let srvBtn = GotooPillButton(
            title: GotooL10n.text("prefs.locations.connectServerBtn", defaultValue: "Connect Server…"), symbol: "server.rack", style: .neutral)
        srvBtn.controlSize = .small
        srvBtn.target = self
        srvBtn.action = #selector(openConnectServerClicked)

        let importBookmarksBtn = GotooPillButton(
            title: GotooL10n.text("prefs.locations.importBookmarksBtn", defaultValue: "Import Bookmarks…"),
            symbol: "square.and.arrow.down",
            style: .neutral
        )
        importBookmarksBtn.controlSize = .small
        importBookmarksBtn.target = self
        importBookmarksBtn.action = #selector(openImportBookmarksClicked)

        let tsSummary = AppState.shared.tailscaleStatus
        let tsLocSub: String
        if tsSummary.state.isRunning {
            let remoteCount = tsSummary.onlinePeers.count
            tsLocSub = String(
                format: GotooL10n.text("prefs.locations.tailscaleConnectedSummary", defaultValue: "%@ · Connected (%lld online devices)"),
                tsSummary.source.displayName, Int64(remoteCount))
        } else {
            tsLocSub = String(
                format: GotooL10n.text(
                    "prefs.locations.tailscaleDisconnectedSummary", defaultValue: "%@ · Built-in service supported (no Tailscale.app required)"),
                tsSummary.state.statusDescription)
        }
        let tsCfgBtn = GotooPillButton(
            title: GotooL10n.text("prefs.locations.configureTailscaleBtn", defaultValue: "Configure Tailscale…"), symbol: "network", style: .neutral)
        tsCfgBtn.controlSize = .small
        tsCfgBtn.target = self
        tsCfgBtn.action = #selector(openTailscaleCategoryClicked)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.locations.cloudAndRemote", defaultValue: "Cloud Storage & Remote Connections"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        y = addSettingGroup(
            [
                .action(
                    title: GotooL10n.text("prefs.locations.cloudAccountsTitle", defaultValue: "Cloud Drive Accounts"), subtitle: cloudSub, buttons: [cloudBtn]),
                .action(
                    title: GotooL10n.text("prefs.locations.remoteServersTitle", defaultValue: "Remote File Servers"), subtitle: srvSub,
                    buttons: [srvBtn, importBookmarksBtn]),
                .action(
                    title: GotooL10n.text("prefs.locations.tailscaleRowTitle", defaultValue: "Tailscale Networking & Local Host Detection"), subtitle: tsLocSub,
                    buttons: [tsCfgBtn]),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.locations.workspaces", defaultValue: "Workspaces, Bookmarks & History"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        let clearRecentsBtn = GotooPillButton(title: GotooL10n.text("prefs.locations.clearRecentsBtn", defaultValue: "Clear Recents"), style: .neutral)
        clearRecentsBtn.controlSize = .small
        clearRecentsBtn.isEnabled = !settings.recentLocations.isEmpty
        clearRecentsBtn.target = self
        clearRecentsBtn.action = #selector(clearRecentLocationsClicked)

        y = addSettingGroup(
            [
                .info(
                    title: GotooL10n.text("prefs.locations.workspacesTitle", defaultValue: "Workspaces & Tab Groups"),
                    subtitle: String(
                        format: GotooL10n.text("prefs.locations.workspacesSummary", defaultValue: "%lld workspaces · %lld tab groups · %lld sidebar bookmarks"),
                        Int64(settings.workspaces.count), Int64(settings.tabGroups.count), Int64(settings.bookmarks.count)),
                    valueText: String(
                        format: GotooL10n.text("prefs.locations.itemsCount", defaultValue: "%lld items"),
                        Int64(settings.workspaces.count + settings.bookmarks.count + settings.tabGroups.count))
                ),
                .action(
                    title: GotooL10n.text("prefs.locations.recentsTitle", defaultValue: "Recent Locations"),
                    subtitle: String(
                        format: GotooL10n.text("prefs.locations.recentCount", defaultValue: "Currently tracking %lld recent paths (up to 12)"),
                        Int64(settings.recentLocations.count)),
                    buttons: [clearRecentsBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.locations.hiddenPatterns", defaultValue: "File List Hide Rules"), to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let patternsField = GotooCapsuleTextField()
        patternsField.font = DesignTokens.fontMonoDigits(11.5)
        patternsField.placeholderString = GotooL10n.text("prefs.locations.hiddenPatternsPlaceholder", defaultValue: "e.g. *.tmp, node_modules, .DS_Store")
        patternsField.stringValue = settings.customHiddenPatterns.joined(separator: ", ")
        patternsField.onTextChanged = { [weak self] _ in
            self?.scheduleCommitHiddenPatterns()
        }
        patternsField.onEndEditing = { [weak self] _ in
            self?.hiddenPatternsDebounce?.cancel()
            self?.commitHiddenPatterns()
        }
        self.hiddenPatternsField = patternsField

        y = addSettingGroup(
            [
                .textField(
                    title: GotooL10n.text("prefs.locations.hiddenPatternsTitle", defaultValue: "Custom Hide Patterns"),
                    subtitle: GotooL10n.text(
                        "prefs.locations.hiddenPatternsSub",
                        defaultValue: "Supports * and ? wildcards, comma-separated; temporarily revealed when Show Hidden Files (⇧⌘.) is enabled"),
                    field: patternsField
                )
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.locations.templates", defaultValue: "New File Templates (Supports $date(yyyy-MM-dd))"), to: doc, x: cardX, y: y,
            width: cardW, theme: theme)
        var tplRows: [SettingRow] = []
        for tpl in settings.newFileTemplates {
            let tplID = tpl.id
            let sub =
                tpl.makeExecutable
                ? String(format: GotooL10n.text("prefs.locations.templateExecutableFormat", defaultValue: "%@ · Auto +x executable"), tpl.fileNamePattern)
                : tpl.fileNamePattern
            let tplRowH = scaledManageRowHeight(title: tpl.name, subtitle: sub, width: cardW, hasSwatch: false)
            tplRows.append(
                .customView(height: tplRowH) { [weak self] rowView, rowW, t in
                    self?.populateManageRow(
                        in: rowView,
                        width: rowW,
                        height: tplRowH,
                        title: tpl.name,
                        subtitle: sub,
                        swatchHex: nil,
                        deleteKey: "tpl:\(tplID.uuidString)",
                        isOn: tpl.isEnabled,
                        onToggle: { on in
                            AppState.shared.updateSettings { s in
                                if let idx = s.newFileTemplates.firstIndex(where: { $0.id == tplID }) {
                                    s.newFileTemplates[idx].isEnabled = on
                                }
                            }
                        },
                        theme: t
                    )
                })
        }
        let tplField = GotooCapsuleTextField()
        tplField.font = DesignTokens.fontMonoDigits(11.5)
        tplField.placeholderString = GotooL10n.text("prefs.locations.templatePlaceholder", defaultValue: "e.g. Report_$date(yyyy-MM-dd).md")
        tplField.setAccessibilityLabel(
            GotooL10n.text("prefs.accessibility.newTemplateName", defaultValue: "New file template name")
        )
        assignDeterministicIdentifier(to: tplField.textField, kind: "textField", key: "newTemplatePattern")
        self.newTemplatePatternField = tplField
        let addTplBtn = GotooPillButton(title: GotooL10n.text("prefs.locations.addTemplateBtn", defaultValue: "Add Template"), style: .accent)
        addTplBtn.controlSize = .small
        addTplBtn.target = self
        addTplBtn.action = #selector(addTemplateClicked)
        assignDeterministicIdentifier(to: addTplBtn, kind: "button", key: "addTemplate")
        let resetTplBtn = GotooPillButton(title: GotooL10n.text("prefs.common.resetDefault", defaultValue: "Reset Default"), style: .neutral)
        resetTplBtn.controlSize = .small
        resetTplBtn.target = self
        resetTplBtn.action = #selector(resetTemplatesClicked)
        assignDeterministicIdentifier(to: resetTplBtn, kind: "button", key: "resetTemplates")
        let tplFieldH = max(DesignTokens.scaledDimension(28), ceil(tplField.intrinsicContentSize.height))
        let tplBtnH = max(DesignTokens.scaledDimension(26), ceil(addTplBtn.intrinsicContentSize.height))
        let tplAddRowH = max(DesignTokens.scaledDimension(44), max(tplFieldH, tplBtnH) + 16)
        tplRows.append(
            .customView(height: tplAddRowH) { rowView, rowW, _ in
                let resetW = max(72, ceil(resetTplBtn.intrinsicContentSize.width) + 8)
                let addW = max(72, ceil(addTplBtn.intrinsicContentSize.width) + 8)
                let btnY = max(4, floor((tplAddRowH - tplBtnH) / 2))
                let fieldY = max(4, floor((tplAddRowH - tplFieldH) / 2))
                resetTplBtn.frame = NSRect(x: rowW - 14 - resetW, y: btnY, width: resetW, height: tplBtnH)
                addTplBtn.frame = NSRect(x: rowW - 14 - resetW - 8 - addW, y: btnY, width: addW, height: tplBtnH)
                tplField.frame = NSRect(x: 14, y: fieldY, width: max(120, addTplBtn.frame.minX - 10 - 14), height: tplFieldH)
                rowView.addSubview(tplField)
                rowView.addSubview(addTplBtn)
                rowView.addSubview(resetTplBtn)
            })
        y = addSettingGroup(tplRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text(
                "prefs.section.locations.quickLaunch",
                defaultValue: "Quick Launch (Supports $folder / $file / $target_folder / $stash_items)"
            ),
            to: doc, x: cardX,
            y: y, width: cardW, theme: theme)
        var qlRows: [SettingRow] = []
        for item in settings.quickLaunchItems {
            let itemID = item.id
            var subParts: [String] = [item.kind.localizedTitle]
            if item.kind == .shellCommand {
                subParts.append(item.executionMode.localizedTitle)
            }
            if let shortcut = item.shortcut, !shortcut.keyEquivalent.isEmpty {
                subParts.append(shortcut.displayString)
            }
            let targetDisplay =
                item.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? item.target
                : "\(item.target) \(item.arguments)"
            subParts.append(targetDisplay)
            let qlSub = subParts.joined(separator: " · ")
            let qlRowH = scaledManageRowHeight(title: item.name, subtitle: qlSub, width: cardW, hasSwatch: false)
            qlRows.append(
                .customView(height: qlRowH) { [weak self] rowView, rowW, t in
                    self?.populateQuickLaunchManageRow(
                        in: rowView,
                        width: rowW,
                        height: qlRowH,
                        title: item.name,
                        subtitle: qlSub,
                        itemID: itemID,
                        isOn: item.isEnabled,
                        onToggle: { on in
                            AppState.shared.updateSettings { s in
                                if let idx = s.quickLaunchItems.firstIndex(where: { $0.id == itemID }) {
                                    s.quickLaunchItems[idx].isEnabled = on
                                }
                            }
                        },
                        theme: t
                    )
                })
        }
        let qlNameField = GotooCapsuleTextField()
        qlNameField.placeholderString = GotooL10n.text(
            "prefs.locations.quickLaunchNamePlaceholder", defaultValue: "Display name, e.g. Git Status / Preview Script")
        qlNameField.setAccessibilityLabel(
            GotooL10n.text("prefs.accessibility.newQuickLaunchName", defaultValue: "New quick launch item name")
        )
        assignDeterministicIdentifier(to: qlNameField.textField, kind: "textField", key: "newQuickLaunchName")
        self.newQuickLaunchNameField = qlNameField
        let qlTargetField = GotooCapsuleTextField()
        qlTargetField.font = DesignTokens.fontMonoDigits(11.5)
        qlTargetField.placeholderString = GotooL10n.text(
            "prefs.locations.quickLaunchTargetPlaceholder", defaultValue: "Command or app path, e.g. open -a Fork $folder")
        qlTargetField.setAccessibilityLabel(
            GotooL10n.text("prefs.accessibility.newQuickLaunchTarget", defaultValue: "New quick launch command or path")
        )
        assignDeterministicIdentifier(to: qlTargetField.textField, kind: "textField", key: "newQuickLaunchTarget")
        self.newQuickLaunchTargetField = qlTargetField
        let qlKindSeg = GotooSegmentedPill(titles: [QuickLaunchKind.shellCommand.localizedTitle, QuickLaunchKind.application.localizedTitle])
        qlKindSeg.setAccessibilityLabel(
            GotooL10n.text("prefs.accessibility.newQuickLaunchKind", defaultValue: "New quick launch item type")
        )
        assignDeterministicIdentifier(to: qlKindSeg, kind: "segmented", key: "newQuickLaunchKind")
        qlKindSeg.selectedIndex = (newQuickLaunchKind == .application) ? 1 : 0
        qlKindSeg.onSelect = { [weak self] idx in
            self?.newQuickLaunchKind = (idx == 1) ? .application : .shellCommand
        }
        let addQLBtn = GotooPillButton(title: GotooL10n.text("prefs.locations.addQuickLaunchBtn", defaultValue: "Add Item"), style: .accent)
        addQLBtn.controlSize = .small
        addQLBtn.target = self
        addQLBtn.action = #selector(addQuickLaunchClicked)
        assignDeterministicIdentifier(to: addQLBtn, kind: "button", key: "addQuickLaunch")
        let qlFieldH = max(DesignTokens.scaledDimension(28), ceil(qlNameField.intrinsicContentSize.height))
        let qlCtrlH = max(DesignTokens.scaledDimension(26), max(ceil(qlKindSeg.intrinsicContentSize.height), ceil(addQLBtn.intrinsicContentSize.height)))
        let qlLineH = max(qlFieldH, qlCtrlH)
        let qlAddRowH = max(DesignTokens.scaledDimension(78), 8 + qlLineH + 6 + qlLineH + 8)
        qlRows.append(
            .customView(height: qlAddRowH) { rowView, rowW, _ in
                let segW = max(116, ceil(qlKindSeg.intrinsicContentSize.width) + 12)
                let addW = max(86, ceil(addQLBtn.intrinsicContentSize.width) + 8)
                let row1Y: CGFloat = 8
                let row2Y = row1Y + qlLineH + 6
                qlKindSeg.frame = NSRect(x: rowW - 14 - segW, y: row1Y + max(0, floor((qlLineH - qlCtrlH) / 2)), width: segW, height: qlCtrlH)
                qlNameField.frame = NSRect(
                    x: 14,
                    y: row1Y + max(0, floor((qlLineH - qlFieldH) / 2)),
                    width: max(120, qlKindSeg.frame.minX - 10 - 14),
                    height: qlFieldH
                )
                addQLBtn.frame = NSRect(x: rowW - 14 - addW, y: row2Y + max(0, floor((qlLineH - qlCtrlH) / 2)), width: addW, height: qlCtrlH)
                qlTargetField.frame = NSRect(
                    x: 14,
                    y: row2Y + max(0, floor((qlLineH - qlFieldH) / 2)),
                    width: max(120, addQLBtn.frame.minX - 10 - 14),
                    height: qlFieldH
                )
                rowView.addSubview(qlNameField)
                rowView.addSubview(qlKindSeg)
                rowView.addSubview(qlTargetField)
                rowView.addSubview(addQLBtn)
            })
        y = addSettingGroup(qlRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.locations.backup", defaultValue: "Configuration Backup & Migration"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)

        let configuredSyncPath = settings.profileSyncFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSyncURL = ProfileSyncCoordinator.resolvedFolderURL(for: configuredSyncPath)
        let folderDisplaySubtitle: String
        if configuredSyncPath.isEmpty {
            folderDisplaySubtitle = String(
                format: GotooL10n.text(
                    "prefs.locations.profileSync.defaultFolderSub",
                    defaultValue: "iCloud Drive (Default): %@"
                ),
                (resolvedSyncURL.path as NSString).abbreviatingWithTildeInPath
            )
        } else {
            folderDisplaySubtitle = (resolvedSyncURL.path as NSString).abbreviatingWithTildeInPath
        }

        let chooseSyncFolderBtn = GotooPillButton(
            title: GotooL10n.text("prefs.locations.profileSync.chooseFolderBtn", defaultValue: "Choose Folder…"),
            symbol: "folder",
            style: .neutral
        )
        chooseSyncFolderBtn.controlSize = .small
        chooseSyncFolderBtn.target = self
        chooseSyncFolderBtn.action = #selector(chooseProfileSyncFolderClicked)

        var syncFolderButtons: [GotooPillButton] = []
        if !configuredSyncPath.isEmpty {
            let resetFolderBtn = GotooPillButton(
                title: GotooL10n.text("prefs.locations.profileSync.useDefaultBtn", defaultValue: "Use iCloud Drive"),
                symbol: "icloud",
                style: .neutral
            )
            resetFolderBtn.controlSize = .small
            resetFolderBtn.target = self
            resetFolderBtn.action = #selector(resetProfileSyncFolderClicked)
            syncFolderButtons.append(resetFolderBtn)
        }
        syncFolderButtons.append(chooseSyncFolderBtn)

        let syncStatus = currentProfileSyncStatus
        let syncStatusLbl = NSTextField(labelWithString: syncStatus.localizedDescription)
        syncStatusLbl.font = DesignTokens.fontSmall(11)
        syncStatusLbl.textColor = profileSyncStatusColor(for: syncStatus, theme: theme)
        syncStatusLbl.lineBreakMode = .byTruncatingTail
        syncStatusLbl.toolTip = syncStatus.localizedDescription
        self.profileSyncStatusLabel = syncStatusLbl
        self.lastAnnouncedProfileSyncStatus = syncStatus

        let syncNowBtn = GotooPillButton(
            title: GotooL10n.text("prefs.locations.profileSync.syncNowBtn", defaultValue: "Sync Now"),
            symbol: "arrow.triangle.2.circlepath",
            style: .neutral
        )
        syncNowBtn.controlSize = .small
        syncNowBtn.target = self
        syncNowBtn.action = #selector(syncProfileNowClicked)
        syncNowBtn.isEnabled = settings.profileSyncEnabled && syncStatus != .syncing
        self.profileSyncNowBtn = syncNowBtn

        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text("prefs.locations.profileSync.enableTitle", defaultValue: "Cross-Mac Folder Sync"),
                    subtitle: GotooL10n.text(
                        "prefs.locations.profileSync.enableSub",
                        defaultValue:
                            "Sync bookmarks, collections, workspaces, saved servers, and sync presets via iCloud Drive or any synced folder (secrets stay in local Keychain)"
                    ),
                    isOn: settings.profileSyncEnabled
                ) { [weak self] on in
                    AppState.shared.updateSettings { $0.profileSyncEnabled = on }
                    self?.showPage(.locations, preserveScroll: true)
                },
                .action(
                    title: GotooL10n.text("prefs.locations.profileSync.folderTitle", defaultValue: "Sync Folder"),
                    subtitle: folderDisplaySubtitle,
                    buttons: syncFolderButtons
                ),
                .statusAction(
                    title: GotooL10n.text("prefs.locations.profileSync.statusTitle", defaultValue: "Sync Status"),
                    statusLabel: syncStatusLbl,
                    buttons: [syncNowBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        let exportBtn = GotooPillButton(
            title: GotooL10n.text("prefs.locations.exportBackupBtn", defaultValue: "Export Backup…"), symbol: "square.and.arrow.up", style: .neutral)
        exportBtn.controlSize = .small
        exportBtn.target = self
        exportBtn.action = #selector(exportSettings)

        let importBtn = GotooPillButton(
            title: GotooL10n.text("prefs.locations.importBackupBtn", defaultValue: "Restore Backup…"), symbol: "square.and.arrow.down", style: .neutral)
        importBtn.controlSize = .small
        importBtn.target = self
        importBtn.action = #selector(importSettings)

        y = addSettingGroup(
            [
                .action(
                    title: GotooL10n.text("prefs.locations.jsonBackupTitle", defaultValue: "JSON Settings Profile"),
                    subtitle: GotooL10n.text(
                        "prefs.locations.jsonBackupSub",
                        defaultValue: "Export or restore appearance, shortcuts, and rules (secrets stay in Keychain and are never exported)"),
                    buttons: [importBtn, exportBtn]
                )
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：远程主机（Tailscale + 本机识别 + SSH）

    private func buildRemoteHostsPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48
        let tsStatus = AppState.shared.tailscaleStatus
        let localIdentity = LocalHostIdentity.current(tailscale: tsStatus)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.remoteHosts.tailscaleStatus", defaultValue: "Tailscale Status & Connection Mode"), to: doc, x: cardX, y: y,
            width: cardW, theme: theme)

        let statusLbl = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), alignment: .left)
        statusLbl.lineBreakMode = .byTruncatingTail
        var summaryParts: [String] = [tsStatus.state.statusDescription]
        if tsStatus.source != .none {
            summaryParts.append(tsStatus.source.displayName)
        }
        if let tailnet = tsStatus.tailnetName, !tailnet.isEmpty {
            summaryParts.append(tailnet)
        }
        if let selfIP = tsStatus.selfNode?.ipv4, !selfIP.isEmpty {
            summaryParts.append(selfIP)
        }
        if tsStatus.state.isRunning {
            let remoteOnline = tsStatus.onlinePeers.filter { !localIdentity.classify(tailscaleNode: $0).isLocal }.count
            summaryParts.append(String(format: GotooL10n.text("prefs.remoteHosts.onlinePeersCount", defaultValue: "%lld remote online"), Int64(remoteOnline)))
        }
        statusLbl.stringValue = summaryParts.joined(separator: " · ")
        switch tsStatus.state {
        case .running: statusLbl.textColor = theme.success
        case .needsLogin, .needsApproval, .starting: statusLbl.textColor = theme.warning
        case .error: statusLbl.textColor = theme.danger
        case .stopped, .notInstalled: statusLbl.textColor = theme.inkTertiary
        }

        var statusButtons: [GotooPillButton] = []
        let refreshBtn = GotooPillButton(
            title: GotooL10n.text("prefs.remoteHosts.refreshBtn", defaultValue: "Refresh Status"), symbol: "arrow.clockwise", style: .neutral)
        refreshBtn.controlSize = .small
        refreshBtn.target = self
        refreshBtn.action = #selector(refreshTailscaleClicked)

        switch tsStatus.state {
        case .needsLogin:
            statusButtons.append(refreshBtn)
            if let authURL = tsStatus.authURL, !authURL.isEmpty {
                let copyAuthBtn = GotooPillButton(title: GotooL10n.text("prefs.remoteHosts.copyAuthBtn", defaultValue: "Copy Login Link"), style: .neutral)
                copyAuthBtn.controlSize = .small
                copyAuthBtn.target = self
                copyAuthBtn.action = #selector(copyTailscaleAuthURLClicked)
                statusButtons.append(copyAuthBtn)

                let signInBtn = GotooPillButton(
                    title: GotooL10n.text("prefs.remoteHosts.signInBrowserBtn", defaultValue: "Sign In in Browser"), symbol: "safari", style: .accent)
                signInBtn.controlSize = .small
                signInBtn.target = self
                signInBtn.action = #selector(openTailscaleLoginURLClicked)
                statusButtons.append(signInBtn)
            } else {
                let reqLoginBtn = GotooPillButton(title: GotooL10n.text("prefs.remoteHosts.getLoginLinkBtn", defaultValue: "Get Login Link"), style: .accent)
                reqLoginBtn.controlSize = .small
                reqLoginBtn.target = self
                reqLoginBtn.action = #selector(requestEmbeddedLoginClicked)
                statusButtons.append(reqLoginBtn)
            }
        case .needsApproval:
            statusButtons.append(refreshBtn)
            let adminBtn = GotooPillButton(title: GotooL10n.text("prefs.remoteHosts.openAdminBtn", defaultValue: "Approve in Admin"), style: .accent)
            adminBtn.controlSize = .small
            adminBtn.target = self
            adminBtn.action = #selector(openTailscaleAdminMachinesClicked)
            statusButtons.append(adminBtn)
        case .running:
            statusButtons.append(refreshBtn)
            if let selfAddr = tsStatus.selfNode?.preferredConnectHost, !selfAddr.isEmpty {
                let copyAddrBtn = GotooPillButton(title: GotooL10n.text("prefs.remoteHosts.copyAddrBtn", defaultValue: "Copy Node Address"), style: .neutral)
                copyAddrBtn.controlSize = .small
                copyAddrBtn.target = self
                copyAddrBtn.action = #selector(copyTailscaleSelfAddressClicked)
                statusButtons.append(copyAddrBtn)
            }
            if tsStatus.source == .embedded {
                let logoutBtn = GotooPillButton(title: GotooL10n.text("prefs.remoteHosts.logoutBtn", defaultValue: "Log Out Node"), style: .destructive)
                logoutBtn.controlSize = .small
                logoutBtn.target = self
                logoutBtn.action = #selector(logoutEmbeddedTailscaleClicked)
                statusButtons.append(logoutBtn)
            }
        case .error:
            let retryBtn = GotooPillButton(title: GotooL10n.text("prefs.remoteHosts.retryBtn", defaultValue: "Retry"), style: .accent)
            retryBtn.controlSize = .small
            retryBtn.target = self
            retryBtn.action = #selector(retryTailscaleClicked)
            let copyErrBtn = GotooPillButton(title: GotooL10n.text("prefs.remoteHosts.copyErrBtn", defaultValue: "Copy Error"), style: .neutral)
            copyErrBtn.controlSize = .small
            copyErrBtn.target = self
            copyErrBtn.action = #selector(copyTailscaleErrorClicked)
            statusButtons.append(copyErrBtn)
            statusButtons.append(retryBtn)
        case .starting:
            statusButtons.append(refreshBtn)
        case .stopped, .notInstalled:
            statusButtons.append(refreshBtn)
            if TailscaleService.discoverCLIPath(customPath: settings.customTailscaleCLIPath.isEmpty ? nil : settings.customTailscaleCLIPath) != nil {
                let openAppBtn = GotooPillButton(
                    title: GotooL10n.text("prefs.remoteHosts.openSystemAppBtn", defaultValue: "Open System Tailscale"), style: .neutral)
                openAppBtn.controlSize = .small
                openAppBtn.target = self
                openAppBtn.action = #selector(openSystemTailscaleAppClicked)
                statusButtons.append(openAppBtn)
            }
        }

        let modes = TailscaleConnectionMode.allCases
        let modeIdx = modes.firstIndex(of: settings.tailscaleConnectionMode) ?? 0
        let remoteTopRows: [SettingRow] = [
            .statusAction(
                title: GotooL10n.text("prefs.remoteHosts.serviceStatusTitle", defaultValue: "Current Service Status"), statusLabel: statusLbl,
                buttons: statusButtons),
            .popup(
                title: GotooL10n.text("prefs.remoteHosts.connectionModeTitle", defaultValue: "Connection Mode"),
                subtitle: GotooL10n.text(
                    "prefs.remoteHosts.connectionModeSub",
                    defaultValue: "Auto prefers the built-in Tailscale networking service and falls back to Tailscale.app when disabled"
                ),
                items: modes.map(\.localizedTitle),
                selectedIndex: modeIdx
            ) { [weak self] idx, _ in
                guard let chosen = TailscaleConnectionMode.allCases[safe: idx] else { return }
                AppState.shared.updateSettings { $0.tailscaleConnectionMode = chosen }
                AppState.shared.refreshTailscaleAndSSHAsync(force: true)
                self?.showPage(.remoteHosts, preserveScroll: true)
            },
        ]
        y = addSettingGroup(remoteTopRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.remoteHosts.embeddedTailscale", defaultValue: "Built-in Tailscale Service (No Tailscale.app Required)"), to: doc,
            x: cardX, y: y, width: cardW, theme: theme)

        let hostField = GotooCapsuleTextField()
        hostField.font = DesignTokens.fontMonoDigits(11.5)
        hostField.placeholderString = TailscaleService.defaultEmbeddedHostname()
        hostField.stringValue = settings.tailscaleEmbeddedHostname
        hostField.onEndEditing = { [weak self] _ in
            self?.commitEmbeddedHostnameOnly()
        }
        self.tsHostnameField = hostField

        let renameBtn = GotooPillButton(
            title: tsStatus.source == .embedded && tsStatus.state.isRunning
                ? GotooL10n.text("prefs.remoteHosts.renameBtn", defaultValue: "Rename") : GotooL10n.text("prefs.remoteHosts.saveBtn", defaultValue: "Save"),
            style: .neutral)
        renameBtn.controlSize = .small
        renameBtn.target = self
        renameBtn.action = #selector(renameEmbeddedTailscaleClicked)

        let controlField = GotooCapsuleTextField()
        controlField.font = DesignTokens.fontMonoDigits(11.5)
        controlField.placeholderString = GotooL10n.text(
            "prefs.remoteHosts.controlUrlPlaceholder", defaultValue: "Leave blank for official Tailscale (supports self-hosted Headscale URL)")
        controlField.stringValue = settings.tailscaleEmbeddedControlURL
        controlField.onTextChanged = { [weak self] _ in self?.scheduleCommitEmbeddedControlURL() }
        controlField.onEndEditing = { [weak self] _ in
            self?.tsControlURLDebounce?.cancel()
            self?.commitEmbeddedControlURL()
        }
        self.tsControlURLField = controlField

        let tagsField = GotooCapsuleTextField()
        tagsField.font = DesignTokens.fontMonoDigits(11.5)
        tagsField.placeholderString = GotooL10n.text(
            "prefs.remoteHosts.tagsPlaceholder", defaultValue: "Optional ACL tags, comma-separated, e.g. tag:workstation")
        tagsField.stringValue = settings.tailscaleEmbeddedTags
        tagsField.onTextChanged = { [weak self] _ in self?.scheduleCommitEmbeddedTags() }
        tagsField.onEndEditing = { [weak self] _ in
            self?.tsTagsDebounce?.cancel()
            self?.commitEmbeddedTags()
        }
        self.tsTagsField = tagsField

        let authKeyField = GotooCapsuleTextField(secure: true)
        authKeyField.font = DesignTokens.fontMonoDigits(11.5)
        authKeyField.placeholderString = GotooL10n.text(
            "prefs.remoteHosts.authKeyPlaceholder", defaultValue: "Optional one-time tskey-auth-... (used once, never saved to disk)")
        self.tsAuthKeyField = authKeyField

        let enrollBtn = GotooPillButton(title: GotooL10n.text("prefs.remoteHosts.enrollBtn", defaultValue: "Enroll with Key"), style: .accent)
        enrollBtn.controlSize = .small
        enrollBtn.target = self
        enrollBtn.action = #selector(enrollEmbeddedWithAuthKeyClicked)

        let helperAvailable = TailscaleEmbeddedManager.discoverHelperBinaryPath() != nil
        let enableSubtitle =
            helperAvailable
            ? GotooL10n.text(
                "prefs.remoteHosts.embeddedReadySub",
                defaultValue: "Embedded standalone Tailscale node connecting to Tailnet or Headscale with background login")
            : GotooL10n.text(
                "prefs.remoteHosts.embeddedMissingSub",
                defaultValue: "Built-in remote networking component is unavailable in this build; use Tailscale.app or reinstall the complete app package"
            )

        let hostnameTitle = GotooL10n.text("prefs.remoteHosts.hostnameLabel", defaultValue: "Node Hostname")
        let hostnameSub = GotooL10n.text("prefs.remoteHosts.hostnameSub", defaultValue: "1–63 ASCII letters, digits, or hyphens; can be renamed while running")
        let hostnameFieldH = max(DesignTokens.scaledDimension(28), ceil(hostField.intrinsicContentSize.height))
        let hostnameBtnH = max(DesignTokens.scaledDimension(24), ceil(renameBtn.intrinsicContentSize.height))
        let hostnameSubMeasured = Self.measuredTextHeight(
            hostnameSub,
            font: DesignTokens.fontSmall(11),
            width: max(140, cardW - 28),
            maxLines: 0,
            baseLineHeight: 16
        )
        let hostnameTopH = max(hostnameFieldH, hostnameBtnH)
        let hostnameRowH = max(DesignTokens.scaledDimension(66), 8 + hostnameTopH + 6 + hostnameSubMeasured.height + 10)
        assignDeterministicIdentifier(to: hostField.textField, kind: "textField", key: "tailscaleHostname")
        assignDeterministicIdentifier(to: renameBtn, kind: "button", key: "tailscaleRename")

        let authKeyTitle = GotooL10n.text("prefs.remoteHosts.authKeyLabel", defaultValue: "Auth Key Enrollment")
        let authKeySub = GotooL10n.text(
            "prefs.remoteHosts.authKeySub",
            defaultValue: "Submitted once over a protected local socket; never written to config files or CLI arguments")
        let authKeyFieldH = max(DesignTokens.scaledDimension(28), ceil(authKeyField.intrinsicContentSize.height))
        let authKeyBtnH = max(DesignTokens.scaledDimension(24), ceil(enrollBtn.intrinsicContentSize.height))
        let authKeySubMeasured = Self.measuredTextHeight(
            authKeySub,
            font: DesignTokens.fontSmall(11),
            width: max(140, cardW - 28),
            maxLines: 0,
            baseLineHeight: 16
        )
        let authKeyTopH = max(authKeyFieldH, authKeyBtnH)
        let authKeyRowH = max(DesignTokens.scaledDimension(66), 8 + authKeyTopH + 6 + authKeySubMeasured.height + 10)
        assignDeterministicIdentifier(to: authKeyField.textField, kind: "textField", key: "tailscaleAuthKey")
        assignDeterministicIdentifier(to: enrollBtn, kind: "button", key: "tailscaleEnroll")

        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text("prefs.remoteHosts.enableEmbeddedTitle", defaultValue: "Enable Built-in Tailscale Service"),
                    subtitle: enableSubtitle,
                    isOn: settings.tailscaleEmbeddedEnabled
                ) { [weak self] enabled in
                    self?.commitEmbeddedControlURL()
                    self?.commitEmbeddedTags()
                    self?.commitEmbeddedHostnameOnly()
                    if enabled {
                        AppState.shared.enableEmbeddedTailscale(authKey: nil)
                    } else {
                        AppState.shared.disableEmbeddedTailscale()
                    }
                    self?.showPage(.remoteHosts, preserveScroll: true)
                },
                .toggle(
                    title: GotooL10n.text("prefs.remoteHosts.outboundTitle", defaultValue: "Allow Outbound Access to Tailnet Devices (SSH / SFTP / WebDAV)"),
                    subtitle: GotooL10n.text(
                        "prefs.remoteHosts.outboundSub",
                        defaultValue: "Built-in SSH, SFTP, and WebDAV requests dial directly through the embedded Tailnet tunnel"),
                    isOn: settings.tailscaleEmbeddedOutbound
                ) { [weak self] enabled in
                    AppState.shared.updateSettings { $0.tailscaleEmbeddedOutbound = enabled }
                    if AppState.shared.settings.tailscaleEmbeddedEnabled {
                        AppState.shared.enableEmbeddedTailscale(authKey: nil)
                    }
                    self?.showPage(.remoteHosts, preserveScroll: true)
                },
                .customView(height: hostnameRowH) { rowView, rowW, t in
                    let lbl = NSTextField.gotooOpticallyCenteredLabel(hostnameTitle, font: DesignTokens.fontBody(12.5), alignment: .left)
                    lbl.textColor = t.inkPrimary
                    let lblW: CGFloat = min(floor(rowW * 0.32), max(150, ceil(lbl.intrinsicContentSize.width) + 6))
                    lbl.frame = NSRect(x: 14, y: 8, width: lblW, height: hostnameTopH)
                    rowView.addSubview(lbl)

                    let btnW: CGFloat = max(74, ceil(renameBtn.intrinsicContentSize.width) + 8)
                    renameBtn.frame = NSRect(
                        x: rowW - 14 - btnW,
                        y: 8 + max(0, floor((hostnameTopH - hostnameBtnH) / 2)),
                        width: btnW,
                        height: hostnameBtnH
                    )
                    rowView.addSubview(renameBtn)

                    let fieldX = 14 + lblW + 8
                    hostField.frame = NSRect(
                        x: fieldX,
                        y: 8 + max(0, floor((hostnameTopH - hostnameFieldH) / 2)),
                        width: max(120, renameBtn.frame.minX - fieldX - 8),
                        height: hostnameFieldH
                    )
                    rowView.addSubview(hostField)
                    GotooAccessibilityHelpers.associateLabel(lbl, with: hostField, fallbackLabel: hostnameTitle)

                    let sub = Self.makeWrappingLabel(
                        hostnameSub,
                        font: DesignTokens.fontSmall(11),
                        color: t.inkTertiary,
                        wraps: hostnameSubMeasured.wraps,
                        maxWidth: rowW - 28
                    )
                    sub.frame = NSRect(x: 14, y: 8 + hostnameTopH + 6, width: rowW - 28, height: hostnameSubMeasured.height)
                    rowView.addSubview(sub)
                },
                .textField(
                    title: GotooL10n.text("prefs.remoteHosts.controlUrlTitle", defaultValue: "Control Server URL"),
                    subtitle: GotooL10n.text(
                        "prefs.remoteHosts.controlUrlSub",
                        defaultValue: "Leave blank for official Tailscale; Headscale login state is isolated per control server"),
                    field: controlField
                ),
                .textField(
                    title: GotooL10n.text("prefs.remoteHosts.aclTagsTitle", defaultValue: "ACL Tags"),
                    subtitle: GotooL10n.text(
                        "prefs.remoteHosts.aclTagsSub", defaultValue: "Declare device tags during initial enrollment; log out first to change tags"),
                    field: tagsField
                ),
                .customView(height: authKeyRowH) { rowView, rowW, t in
                    let lbl = NSTextField.gotooOpticallyCenteredLabel(authKeyTitle, font: DesignTokens.fontBody(12.5), alignment: .left)
                    lbl.textColor = t.inkPrimary
                    let lblW: CGFloat = min(floor(rowW * 0.32), max(150, ceil(lbl.intrinsicContentSize.width) + 6))
                    lbl.frame = NSRect(x: 14, y: 8, width: lblW, height: authKeyTopH)
                    rowView.addSubview(lbl)

                    let btnW: CGFloat = max(104, ceil(enrollBtn.intrinsicContentSize.width) + 8)
                    enrollBtn.frame = NSRect(
                        x: rowW - 14 - btnW,
                        y: 8 + max(0, floor((authKeyTopH - authKeyBtnH) / 2)),
                        width: btnW,
                        height: authKeyBtnH
                    )
                    rowView.addSubview(enrollBtn)

                    let fieldX = 14 + lblW + 8
                    authKeyField.frame = NSRect(
                        x: fieldX,
                        y: 8 + max(0, floor((authKeyTopH - authKeyFieldH) / 2)),
                        width: max(120, enrollBtn.frame.minX - fieldX - 8),
                        height: authKeyFieldH
                    )
                    rowView.addSubview(authKeyField)
                    GotooAccessibilityHelpers.associateLabel(lbl, with: authKeyField, fallbackLabel: authKeyTitle)

                    let sub = Self.makeWrappingLabel(
                        authKeySub,
                        font: DesignTokens.fontSmall(11),
                        color: t.inkTertiary,
                        wraps: authKeySubMeasured.wraps,
                        maxWidth: rowW - 28
                    )
                    sub.frame = NSRect(x: 14, y: 8 + authKeyTopH + 6, width: rowW - 28, height: authKeySubMeasured.height)
                    rowView.addSubview(sub)
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.remoteHosts.localAndSSH", defaultValue: "Local Host Filtering, System Client & SSH"), to: doc, x: cardX, y: y,
            width: cardW, theme: theme)

        let sshUserField = GotooCapsuleTextField()
        sshUserField.font = DesignTokens.fontMonoDigits(11.5)
        sshUserField.placeholderString = String(
            format: GotooL10n.text("prefs.remoteHosts.sshUserPlaceholder", defaultValue: "Leave blank to use current user (%@)"), NSUserName())
        sshUserField.stringValue = settings.sshDefaultUsername
        sshUserField.onTextChanged = { [weak self] _ in self?.scheduleCommitSSHDefaultUsername() }
        sshUserField.onEndEditing = { [weak self] _ in
            self?.sshDefaultUsernameDebounce?.cancel()
            self?.commitSSHDefaultUsername()
        }
        self.sshDefaultUsernameField = sshUserField

        let customCLIField = GotooCapsuleTextField()
        customCLIField.font = DesignTokens.fontMonoDigits(11.5)
        customCLIField.placeholderString = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
        customCLIField.stringValue = settings.customTailscaleCLIPath
        customCLIField.onTextChanged = { [weak self] _ in self?.scheduleCommitCustomTailscaleCLI() }
        customCLIField.onEndEditing = { [weak self] _ in
            self?.tsCustomCLIDebounce?.cancel()
            self?.commitCustomTailscaleCLI()
        }
        self.tsCustomCLIField = customCLIField

        let localPeerCount = tsStatus.peers.filter { localIdentity.classify(tailscaleNode: $0).isLocal }.count
        let remotePeerCount = max(0, tsStatus.peers.count - localPeerCount)
        let selfLabelText = localIdentity.localDNSLabel.isEmpty ? ProcessInfo.processInfo.hostName : localIdentity.localDNSLabel
        let selfTSIP = tsStatus.selfNode?.ipv4 ?? GotooL10n.text("prefs.remoteHosts.unassigned", defaultValue: "Unassigned")

        let openServerBtn = GotooPillButton(
            title: GotooL10n.text("prefs.locations.connectServerBtn", defaultValue: "Connect Server…"), symbol: "server.rack", style: .neutral)
        openServerBtn.controlSize = .small
        openServerBtn.target = self
        openServerBtn.action = #selector(openConnectServerClicked)

        let openSSHQuickBtn = GotooPillButton(
            title: GotooL10n.text("prefs.remoteHosts.sshQuickConnectBtn", defaultValue: "SSH Quick Connect…"), symbol: "terminal", style: .neutral)
        openSSHQuickBtn.controlSize = .small
        openSSHQuickBtn.target = self
        openSSHQuickBtn.action = #selector(openSSHQuickConnectClicked)

        y = addSettingGroup(
            [
                .info(
                    title: GotooL10n.text("prefs.remoteHosts.localDetectionTitle", defaultValue: "Local Host & Companion Node Detection"),
                    subtitle: String(
                        format: GotooL10n.text(
                            "prefs.remoteHosts.localNodeSubtitle",
                            defaultValue:
                                "Detected local host (%@ · Tailscale IP: %@); local & companion peers are auto-filtered from Remote and Tailscale lists"),
                        selfLabelText, selfTSIP),
                    valueText: String(
                        format: GotooL10n.text("prefs.remoteHosts.localPeerFilterCount", defaultValue: "Filtered local %lld · Remote %lld"),
                        Int64(localPeerCount), Int64(remotePeerCount))
                ),
                .toggle(
                    title: GotooL10n.text("prefs.remoteHosts.sshConfigTitle", defaultValue: "Auto-Discover ~/.ssh/config Hosts"),
                    subtitle: GotooL10n.text(
                        "prefs.remoteHosts.sshConfigSub",
                        defaultValue: "Parse local SSH host aliases and show them in the sidebar, Command Palette, and terminal connector"),
                    isOn: settings.showSSHConfigHosts
                ) { _ in
                    AppState.shared.updateSettings { $0.showSSHConfigHosts.toggle() }
                    AppState.shared.refreshTailscaleAndSSHAsync(force: true)
                },
                .toggle(
                    title: GotooL10n.text("prefs.remoteHosts.sshPromptUnknownHostKeyTitle", defaultValue: "Verify Unknown SSH Host Keys on First Connect"),
                    subtitle: GotooL10n.text(
                        "prefs.remoteHosts.sshPromptUnknownHostKeySub",
                        defaultValue: "Prompt to verify the server SHA-256 fingerprint before trusting a new host instead of silently accepting it"),
                    isOn: settings.sshPromptOnUnknownHostKey
                ) { _ in
                    AppState.shared.updateSettings { $0.sshPromptOnUnknownHostKey.toggle() }
                },
                .textField(
                    title: GotooL10n.text("prefs.remoteHosts.sshUserTitle", defaultValue: "Default SSH / Tailscale Username"),
                    subtitle: GotooL10n.text(
                        "prefs.remoteHosts.sshUserSub", defaultValue: "Default login username when connecting to hosts without one specified"),
                    field: sshUserField
                ),
                .textField(
                    title: GotooL10n.text("prefs.remoteHosts.cliPathTitle", defaultValue: "System Tailscale CLI Path"),
                    subtitle: GotooL10n.text(
                        "prefs.remoteHosts.cliPathSub", defaultValue: "Leave blank to auto-detect /Applications/Tailscale.app and Homebrew paths"),
                    field: customCLIField
                ),
                .action(
                    title: GotooL10n.text("prefs.remoteHosts.toolsTitle", defaultValue: "Remote Connection Tools"),
                    subtitle: GotooL10n.text(
                        "prefs.remoteHosts.toolsSub", defaultValue: "Quickly configure WebDAV / SFTP / SSH servers or open the terminal quick-connect sheet"),
                    buttons: [openSSHQuickBtn, openServerBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    private func isEditingTailscaleTextField() -> Bool {
        guard let win = window,
            let editor = win.firstResponder as? NSTextView
        else {
            return false
        }
        let fields: [NSView?] = [tsHostnameField, tsControlURLField, tsTagsField, tsAuthKeyField, tsCustomCLIField, sshDefaultUsernameField]
        return fields.compactMap { $0 }.contains { editor.isDescendant(of: $0) }
    }

    private func buildAIPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48
        let isHybrid = (settings.ai.privacyMode == .hybridOptIn)
        let hasCloudPathRules = settings.ai.hasAllowCloudPathRules
        let canUseCloudAnywhere = isHybrid || hasCloudPathRules
        let effectiveProviderPref = Self.sanitizedAIProviderPreference(
            settings.ai.providerPreference,
            for: settings.ai.privacyMode,
            hasCloudPathRules: hasCloudPathRules
        )
        let showsOllamaConfig = (effectiveProviderPref == .auto || effectiveProviderPref == .localOpenAICompatible)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.ai.privacyAndRouting", defaultValue: "Privacy Boundary & Inference Routing"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        let privacyHint =
            isHybrid
            ? GotooL10n.text(
                "prefs.ai.privacyHybridSub",
                defaultValue:
                    "Allow redacted summaries from authorized folders to be sent to the custom cloud endpoint below (sensitive files remain strictly blocked)")
            : GotooL10n.text(
                "prefs.ai.privacyLocalSub", defaultValue: "Strictly local: file contents, OCR, and embeddings stay on this Mac with zero outbound requests")
        let probeBtn = GotooPillButton(title: GotooL10n.text("prefs.ai.reprobeBtn", defaultValue: "Re-check"), symbol: "cpu", style: .neutral)
        probeBtn.controlSize = .small
        probeBtn.target = self
        probeBtn.action = #selector(probeEnginesClicked)
        self.probeEnginesBtn = probeBtn

        let engLbl = NSTextField(labelWithString: GotooL10n.text("prefs.ai.probingEngines", defaultValue: "Checking available AI engines…"))
        engLbl.font = DesignTokens.fontSmall(11)
        engLbl.textColor = theme.inkTertiary
        engLbl.lineBreakMode = .byTruncatingTail
        self.engineStatusLabel = engLbl

        let providerLabels = AIProviderPreference.allCases.map(Self.providerDisplayLabel(for:))
        var disabledProviderIndices: Set<Int> = []
        if !canUseCloudAnywhere, let cloudIdx = AIProviderPreference.allCases.firstIndex(of: .cloudBYOK) {
            disabledProviderIndices.insert(cloudIdx)
        }

        y = addSettingGroup(
            [
                .segmented(
                    title: GotooL10n.text("prefs.ai.privacyModeTitle", defaultValue: "Privacy Routing Boundary"),
                    subtitle: privacyHint,
                    titles: [
                        GotooL10n.text("prefs.ai.privacyLocalOnly", defaultValue: "Local Only"),
                        GotooL10n.text("prefs.ai.privacyAuthorizedCloud", defaultValue: "Authorized Cloud"),
                    ],
                    selectedIndex: isHybrid ? 1 : 0
                ) { [weak self] idx in
                    let mode: AIPrivacyMode = (idx == 1) ? .hybridOptIn : .strictLocal
                    AppState.shared.updateSettings { s in
                        s.ai.privacyMode = mode
                        s.ai.providerPreference = Self.sanitizedAIProviderPreference(
                            s.ai.providerPreference,
                            for: mode,
                            hasCloudPathRules: s.ai.hasAllowCloudPathRules
                        )
                    }
                    self?.showPage(.ai)
                },
                .popup(
                    title: GotooL10n.text("prefs.ai.engineTitle", defaultValue: "Planning & Inference Engine"),
                    subtitle: GotooL10n.text("prefs.ai.engineSub", defaultValue: "Determines priority order for ⌘K intent planning and semantic renaming"),
                    items: providerLabels,
                    selectedIndex: AIProviderPreference.allCases.firstIndex(of: effectiveProviderPref) ?? 0,
                    disabledIndices: disabledProviderIndices
                ) { [weak self] idx, _ in
                    guard let pref = AIProviderPreference.allCases[safe: idx] else { return }
                    guard !disabledProviderIndices.contains(idx) else { return }
                    AppState.shared.updateSettings { $0.ai.providerPreference = pref }
                    self?.showPage(.ai)
                },
                .statusAction(
                    title: GotooL10n.text("prefs.ai.engineProbeTitle", defaultValue: "Current Engine Status"), statusLabel: engLbl, buttons: [probeBtn]),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.ai.pathPermissions", defaultValue: "Per-Path AI Permissions"),
            to: doc, x: cardX, y: y, width: cardW, theme: theme
        )
        let addCloudPathBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.pathPerm.addCloudBtn", defaultValue: "Add Cloud Allowed…"),
            symbol: "plus",
            style: .neutral
        )
        addCloudPathBtn.controlSize = .small
        addCloudPathBtn.font = DesignTokens.fontSmall(11.5)
        addCloudPathBtn.setAccessibilityLabel(
            GotooL10n.text("prefs.ai.pathPerm.addCloudBtn", defaultValue: "Add Cloud Allowed…")
        )
        addCloudPathBtn.target = self
        addCloudPathBtn.action = #selector(addCloudAIPathRuleClicked)

        let addLocalPathBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.pathPerm.addLocalBtn", defaultValue: "Add Local Only…"),
            symbol: "lock.fill",
            style: .neutral
        )
        addLocalPathBtn.controlSize = .small
        addLocalPathBtn.font = DesignTokens.fontSmall(11.5)
        addLocalPathBtn.setAccessibilityLabel(
            GotooL10n.text("prefs.ai.pathPerm.addLocalBtn", defaultValue: "Add Local Only…")
        )
        addLocalPathBtn.target = self
        addLocalPathBtn.action = #selector(addLocalOnlyAIPathRuleClicked)

        var pathPermRows: [SettingRow] = [
            .action(
                title: GotooL10n.text("prefs.ai.pathPerm.rulesTitle", defaultValue: "Per-Path AI Permission Rules"),
                subtitle: settings.ai.pathPermissionRules.isEmpty
                    ? GotooL10n.text(
                        "prefs.ai.pathPerm.summarySub",
                        defaultValue:
                            "Override the global privacy boundary per folder: allow cloud AI for specific workspaces, or lock sensitive folders to local AI only."
                    )
                    : String(
                        format: GotooL10n.text(
                            "prefs.ai.pathPerm.countSub",
                            defaultValue: "%lld path rules configured (most specific parent path wins; sensitive files always blocked)"
                        ),
                        Int64(settings.ai.pathPermissionRules.count)
                    ),
                buttons: [addCloudPathBtn, addLocalPathBtn]
            )
        ]

        let sortedPathRules = settings.ai.pathPermissionRules.sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
        let permTitles = [
            GotooL10n.text("prefs.ai.pathPerm.localOnlyShort", defaultValue: "Local Only"),
            GotooL10n.text("prefs.ai.pathPerm.allowCloudShort", defaultValue: "Cloud AI"),
        ]
        for rule in sortedPathRules {
            let ruleID = rule.id
            let rulePath = rule.path
            let shortPath = (rulePath as NSString).abbreviatingWithTildeInPath
            let folderTitle = URL(fileURLWithPath: rulePath).lastPathComponent
            let displayTitle = folderTitle.isEmpty ? shortPath : folderTitle
            let selectedPermIdx = (rule.permission == .allowCloud) ? 1 : 0

            let permPill = GotooSegmentedPill(titles: permTitles)
            permPill.selectedIndex = selectedPermIdx
            permPill.identifier = NSUserInterfaceItemIdentifier("aipathrule.perm:\(ruleID.uuidString)")
            permPill.onSelect = { [weak self] idx in
                let newPerm: AIPathPermission = (idx == 1) ? .allowCloud : .localOnly
                AppState.shared.updateSettings { s in
                    s.ai.setPathPermission(newPerm, forPath: rulePath)
                    s.ai.providerPreference = Self.sanitizedAIProviderPreference(
                        s.ai.providerPreference,
                        for: s.ai.privacyMode,
                        hasCloudPathRules: s.ai.hasAllowCloudPathRules
                    )
                }
                self?.showPage(.ai, preserveScroll: true)
            }
            permPill.setAccessibilityLabel(
                String(
                    format: GotooL10n.text("prefs.ai.pathPerm.rulePickerA11y", defaultValue: "AI Permission for %@"),
                    displayTitle
                )
            )

            let delSize = max(24, DesignTokens.scaledDimension(24))
            let pillW = max(148, ceil(permPill.intrinsicContentSize.width) + 12)
            let pillH = max(DesignTokens.scaledDimension(26), ceil(permPill.intrinsicContentSize.height))
            let controlsW = delSize + 10 + pillW
            let inlineTextW = cardW - 28 - controlsW - 10
            let removeA11yLabel = String(
                format: GotooL10n.text("prefs.ai.pathPerm.removeBtnA11y", defaultValue: "Remove Path AI Permission Rule for %@"),
                displayTitle
            )

            if inlineTextW < 140 {
                let fullTextW = max(140, cardW - 28)
                let titleFont = DesignTokens.fontBody(13)
                let subFont = DesignTokens.fontSmall(11)
                let titleMeasured = Self.measuredTextHeight(displayTitle, font: titleFont, width: fullTextW, maxLines: 0, baseLineHeight: 17)
                let subMeasured = Self.measuredTextHeight(shortPath, font: subFont, width: fullTextW, maxLines: 0, baseLineHeight: 15)
                let topPad: CGFloat = 10
                let subY = topPad + titleMeasured.height + 2
                let ctrlY = subY + subMeasured.height + 8
                let ctrlH = max(pillH, delSize)
                let rowH = max(DesignTokens.scaledDimension(46), ctrlY + ctrlH + 10)
                pathPermRows.append(
                    .customView(height: rowH) { [weak self] rowView, rowW, t in
                        let textW = max(140, rowW - 28)
                        let titleLbl = Self.makeWrappingLabel(
                            displayTitle,
                            font: titleFont,
                            color: t.inkPrimary,
                            wraps: titleMeasured.wraps,
                            maxWidth: textW
                        )
                        titleLbl.frame = NSRect(x: 14, y: topPad, width: textW, height: titleMeasured.height)
                        rowView.addSubview(titleLbl)

                        let subLbl = Self.makeWrappingLabel(
                            shortPath,
                            font: subFont,
                            color: t.inkTertiary,
                            wraps: subMeasured.wraps,
                            maxWidth: textW
                        )
                        subLbl.frame = NSRect(x: 14, y: subY, width: textW, height: subMeasured.height)
                        rowView.addSubview(subLbl)

                        let delBtn = GotooPillButton(
                            title: "",
                            symbol: "trash",
                            style: .ghost,
                            compactIconOnly: true,
                            tooltip: GotooL10n.text("prefs.ai.pathPerm.removeBtnTooltip", defaultValue: "Remove Path AI Permission Rule")
                        )
                        delBtn.controlSize = .small
                        delBtn.frame = NSRect(
                            x: rowW - 14 - delSize,
                            y: ctrlY + max(0, floor((ctrlH - delSize) / 2)),
                            width: delSize,
                            height: delSize
                        )
                        delBtn.identifier = NSUserInterfaceItemIdentifier("aipathrule:\(ruleID.uuidString)")
                        delBtn.setAccessibilityLabel(removeA11yLabel)
                        delBtn.target = self
                        delBtn.action = #selector(self?.deleteManageItemClicked(_:))
                        rowView.addSubview(delBtn)

                        let actualPillW = min(max(120, delBtn.frame.minX - 10 - 14), pillW)
                        permPill.frame = NSRect(
                            x: 14,
                            y: ctrlY + max(0, floor((ctrlH - pillH) / 2)),
                            width: actualPillW,
                            height: pillH
                        )
                        rowView.addSubview(permPill)
                    }
                )
            } else {
                let metrics = computeRowLayoutMetrics(
                    title: displayTitle,
                    subtitle: shortPath,
                    x: 14,
                    textW: max(100, inlineTextW),
                    baseMinRowH: 46,
                    minControlH: max(pillH, delSize)
                )
                let rowH = metrics.rowHeight
                pathPermRows.append(
                    .customView(height: rowH) { [weak self] rowView, rowW, t in
                        let delBtn = GotooPillButton(
                            title: "",
                            symbol: "trash",
                            style: .ghost,
                            compactIconOnly: true,
                            tooltip: GotooL10n.text("prefs.ai.pathPerm.removeBtnTooltip", defaultValue: "Remove Path AI Permission Rule")
                        )
                        delBtn.controlSize = .small
                        delBtn.frame = NSRect(x: rowW - 14 - delSize, y: metrics.centeredY(forControlHeight: delSize), width: delSize, height: delSize)
                        delBtn.identifier = NSUserInterfaceItemIdentifier("aipathrule:\(ruleID.uuidString)")
                        delBtn.setAccessibilityLabel(removeA11yLabel)
                        delBtn.target = self
                        delBtn.action = #selector(self?.deleteManageItemClicked(_:))
                        rowView.addSubview(delBtn)

                        permPill.frame = NSRect(
                            x: delBtn.frame.minX - 10 - pillW,
                            y: metrics.centeredY(forControlHeight: pillH),
                            width: pillW,
                            height: pillH
                        )
                        rowView.addSubview(permPill)

                        let textW = max(100, permPill.frame.minX - 14 - 10)
                        self?.addRowLabelsFlipped(
                            title: displayTitle,
                            subtitle: shortPath,
                            in: rowView,
                            x: 14,
                            rowH: rowH,
                            textW: textW,
                            wrapSubtitle: true,
                            theme: t
                        )
                    }
                )
            }
        }
        y = addSettingGroup(pathPermRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        if showsOllamaConfig {
            y = buildLocalModelServiceSections(
                in: doc,
                cardX: cardX,
                startY: y,
                cardW: cardW,
                settings: settings,
                theme: theme
            )
        }

        if canUseCloudAnywhere {
            y = addSectionHeading(
                GotooL10n.text("prefs.section.ai.cloudModel", defaultValue: "Custom Cloud Model"), to: doc, x: cardX, y: y, width: cardW, theme: theme)
            let normalizedCloudURL = settings.ai.cloudBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(
                in: CharacterSet(charactersIn: "/"))
            let openAIPresetBtn = GotooPillButton(
                title: AIProviderPreset.openAI.displayName,
                style: normalizedCloudURL == AIProviderPreset.openAI.baseURL ? .accent : .neutral
            )
            openAIPresetBtn.controlSize = .small
            openAIPresetBtn.identifier = NSUserInterfaceItemIdentifier("aipreset:\(AIProviderPreset.openAI.rawValue)")
            openAIPresetBtn.target = self
            openAIPresetBtn.action = #selector(applyAIProviderPresetClicked(_:))

            let openRouterPresetBtn = GotooPillButton(
                title: AIProviderPreset.openRouter.displayName,
                style: normalizedCloudURL == AIProviderPreset.openRouter.baseURL ? .accent : .neutral
            )
            openRouterPresetBtn.controlSize = .small
            openRouterPresetBtn.identifier = NSUserInterfaceItemIdentifier("aipreset:\(AIProviderPreset.openRouter.rawValue)")
            openRouterPresetBtn.target = self
            openRouterPresetBtn.action = #selector(applyAIProviderPresetClicked(_:))

            let cURLField = GotooCapsuleTextField()
            cURLField.font = DesignTokens.fontMonoDigits(11.5)
            cURLField.stringValue = settings.ai.cloudBaseURL
            cURLField.placeholderString = "https://api.openai.com/v1"
            cURLField.onTextChanged = { [weak self] _ in self?.commitAIServerFields() }
            cURLField.onEndEditing = { [weak self, weak cURLField] _ in
                self?.commitAIServerFields()
                self?.flushDeferredAIPageRefreshIfNeeded(endingField: cURLField)
            }
            self.cloudURLField = cURLField

            let cModelField = GotooCapsuleTextField()
            cModelField.font = DesignTokens.fontMonoDigits(11.5)
            cModelField.stringValue = settings.ai.cloudModel
            cModelField.placeholderString = "gpt-4o-mini"
            cModelField.onTextChanged = { [weak self] _ in self?.commitAIServerFields() }
            cModelField.onEndEditing = { [weak self, weak cModelField] _ in
                self?.commitAIServerFields()
                self?.flushDeferredAIPageRefreshIfNeeded(endingField: cModelField)
            }
            self.cloudModelField = cModelField

            let cKeyField = GotooCapsuleTextField(secure: true)
            cKeyField.font = DesignTokens.fontMonoDigits(11.5)
            cKeyField.stringValue = KeychainHelper.loadPassword(account: "gotoo-ai-cloud-key") ?? ""
            cKeyField.placeholderString = GotooL10n.text("prefs.ai.cloudKeyPlaceholder", defaultValue: "Stored in macOS Keychain only")
            cKeyField.onTextChanged = { [weak self] _ in self?.saveCloudAPIKey() }
            cKeyField.onEndEditing = { [weak self, weak cKeyField] _ in
                self?.saveCloudAPIKey()
                self?.flushDeferredAIPageRefreshIfNeeded(endingField: cKeyField)
            }
            self.cloudKeyField = cKeyField

            let discoverCloudBtn = GotooPillButton(
                title: GotooL10n.text("prefs.ai.discoverModelsBtn", defaultValue: "Discover Models"),
                symbol: "magnifyingglass",
                style: .neutral
            )
            discoverCloudBtn.controlSize = .small
            discoverCloudBtn.target = self
            discoverCloudBtn.action = #selector(discoverCloudModelsClicked)
            self.discoverCloudModelsBtn = discoverCloudBtn

            let cloudDiscoveryText: String =
                discoveredCloudModels.isEmpty
                ? GotooL10n.text("prefs.ai.discoverCloudIdle", defaultValue: "Query HTTPS /v1/models with your API key to populate available models")
                : String(
                    format: GotooL10n.text("prefs.ai.discoveredModelsCount", defaultValue: "Discovered %lld models"),
                    Int64(discoveredCloudModels.count))
            let cloudDiscLbl = NSTextField(labelWithString: cloudDiscoveryText)
            cloudDiscLbl.font = DesignTokens.fontSmall(11)
            cloudDiscLbl.textColor = discoveredCloudModels.isEmpty ? theme.inkTertiary : theme.success
            cloudDiscLbl.lineBreakMode = .byTruncatingTail
            self.cloudDiscoveryStatusLabel = cloudDiscLbl

            let cloudPickerItems = Self.modelPickerItems(currentModel: settings.ai.cloudModel, discovered: discoveredCloudModels)
            let cloudSelectedIdx = cloudPickerItems.firstIndex(where: { $0.caseInsensitiveCompare(settings.ai.cloudModel) == .orderedSame }) ?? 0

            y = addSettingGroup(
                [
                    .action(
                        title: GotooL10n.text("prefs.ai.providerPresetTitle", defaultValue: "Provider Preset"),
                        subtitle: GotooL10n.text("prefs.ai.cloudPresetSub", defaultValue: "Fill standard HTTPS endpoint for OpenAI or OpenRouter"),
                        buttons: [openRouterPresetBtn, openAIPresetBtn]
                    ),
                    .textField(title: GotooL10n.text("prefs.ai.cloudUrlTitle", defaultValue: "Cloud Server URL"), subtitle: nil, field: cURLField),
                    .textField(title: GotooL10n.text("prefs.ai.cloudKeyTitle", defaultValue: "API Key (Keychain)"), subtitle: nil, field: cKeyField),
                    .statusAction(
                        title: GotooL10n.text("prefs.ai.discoverCloudTitle", defaultValue: "Discover Cloud Models"),
                        statusLabel: cloudDiscLbl,
                        buttons: [discoverCloudBtn]
                    ),
                    .popup(
                        title: GotooL10n.text("prefs.ai.modelPickerTitle", defaultValue: "Discovered Model"),
                        subtitle: nil,
                        items: cloudPickerItems,
                        selectedIndex: cloudSelectedIdx
                    ) { [weak self] _, title in
                        guard !title.isEmpty else { return }
                        self?.cloudModelField?.stringValue = title
                        AppState.shared.updateSettings { $0.ai.cloudModel = title }
                    },
                    .textField(title: GotooL10n.text("prefs.ai.cloudModelTitle", defaultValue: "Cloud Model Name"), subtitle: nil, field: cModelField),
                ], to: doc, x: cardX, y: y, width: cardW, theme: theme)
        }

        y = buildCustomAICommandsSection(
            in: doc,
            cardX: cardX,
            startY: y,
            cardW: cardW,
            settings: settings,
            theme: theme
        )

        y = addSectionHeading(
            GotooL10n.text("prefs.section.ai.summaryAndIndex", defaultValue: "Folder Smart Summary & Semantic Index"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        let idxLbl = NSTextField(labelWithString: GotooL10n.text("prefs.ai.loadingIndexStats", defaultValue: "Loading local semantic index stats…"))
        idxLbl.font = DesignTokens.fontSmall(11)
        idxLbl.textColor = theme.inkTertiary
        idxLbl.lineBreakMode = .byTruncatingTail
        self.indexStatusLabel = idxLbl

        let reindexBtn = GotooPillButton(title: GotooL10n.text("prefs.ai.reindexCurrentBtn", defaultValue: "Index Current Folder"), style: .neutral)
        reindexBtn.controlSize = .small
        reindexBtn.target = self
        reindexBtn.action = #selector(rebuildIndexClicked)

        let clearIndexBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.clearIndexBtn", defaultValue: "Clear Index"), style: .neutral,
            tooltip: GotooL10n.text("prefs.ai.clearIndexTooltip", defaultValue: "Clear the local semantic index database"))
        clearIndexBtn.controlSize = .small
        clearIndexBtn.target = self
        clearIndexBtn.action = #selector(clearIndexClicked)

        let ignoreField = GotooCapsuleTextField()
        ignoreField.font = DesignTokens.fontMonoDigits(11.5)
        ignoreField.placeholderString = GotooL10n.text("prefs.ai.ignorePlaceholder", defaultValue: "e.g. *.secret, private/, secrets.json")
        ignoreField.stringValue = settings.ai.customIgnorePatterns.joined(separator: ", ")
        ignoreField.onTextChanged = { [weak self] _ in self?.scheduleCommitAIIgnorePatterns() }
        ignoreField.onEndEditing = { [weak self, weak ignoreField] _ in
            self?.aiIgnoreDebounce?.cancel()
            self?.aiIgnoreDebounce = nil
            self?.commitAIIgnorePatterns()
            self?.flushDeferredAIPageRefreshIfNeeded(endingField: ignoreField)
        }
        self.customIgnoreField = ignoreField

        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text("prefs.ai.folderBriefTitle", defaultValue: "Show Folder Smart Brief in Status Bar"),
                    subtitle: GotooL10n.text(
                        "prefs.ai.folderBriefSub",
                        defaultValue:
                            "Display a single-line summary of folder composition, recent updates, and similar photos in the status bar (AI Organize remains available)"
                    ),
                    isOn: settings.ai.showFolderBrief
                ) { _ in
                    AppState.shared.updateSettings { $0.ai.showFolderBrief.toggle() }
                    AppState.shared.applyDensity(AppState.shared.settings.density)
                },
                .toggle(
                    title: GotooL10n.text("prefs.ai.backgroundIndexTitle", defaultValue: "Background Low-Power Semantic Indexing"),
                    subtitle: GotooL10n.text(
                        "prefs.ai.backgroundIndexSub",
                        defaultValue: "Index Desktop, Documents, and Downloads locally while idle for full-text, semantic, and image search"),
                    isOn: settings.ai.backgroundIndexingEnabled
                ) { _ in
                    AppState.shared.updateSettings { $0.ai.backgroundIndexingEnabled.toggle() }
                },
                .statusAction(
                    title: GotooL10n.text("prefs.ai.indexDbTitle", defaultValue: "Local Index Database"), statusLabel: idxLbl,
                    buttons: [clearIndexBtn, reindexBtn]),
                .textField(
                    title: GotooL10n.text("prefs.ai.ignorePatternsTitle", defaultValue: "Custom AI Exclude Rules"),
                    subtitle: GotooL10n.text(
                        "prefs.ai.ignorePatternsSub",
                        defaultValue: "Exclude additional paths from indexing and AI analysis (.ssh, .env, .git, and Keychains are always blocked)"),
                    field: ignoreField
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.ai.indexedRoots", defaultValue: "Indexed Roots & .gotooignore"),
            to: doc, x: cardX, y: y, width: cardW, theme: theme
        )
        let addRootBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.indexedRoots.addBtn", defaultValue: "Add Folder…"),
            symbol: "plus",
            style: .accent
        )
        addRootBtn.controlSize = .small
        addRootBtn.target = self
        addRootBtn.action = #selector(addIndexedRootClicked)

        let resetRootsBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.indexedRoots.resetBtn", defaultValue: "Reset Defaults"),
            style: .neutral
        )
        resetRootsBtn.controlSize = .small
        resetRootsBtn.target = self
        resetRootsBtn.action = #selector(resetIndexedRootsClicked)

        let rootsSubtitle: String =
            settings.ai.indexedRoots.isEmpty
            ? GotooL10n.text(
                "prefs.ai.indexedRoots.emptyWarning",
                defaultValue: "No indexed roots configured — MCP file plans will be rejected until at least one folder is added"
            )
            : String(
                format: GotooL10n.text(
                    "prefs.ai.indexedRoots.countSub",
                    defaultValue: "%lld folders indexed locally and allowed for MCP file plans (edit .gotooignore per folder to exclude subpaths)"
                ),
                Int64(settings.ai.indexedRoots.count)
            )

        var rootRows: [SettingRow] = [
            .action(
                title: GotooL10n.text("prefs.ai.indexedRoots.title", defaultValue: "Indexed Roots & MCP Allowed Folders"),
                subtitle: rootsSubtitle,
                buttons: [resetRootsBtn, addRootBtn]
            )
        ]

        for rawRoot in settings.ai.indexedRoots {
            let rootPath = AISettings.normalizedPermissionPath(rawRoot)
            let shortPath = (rootPath as NSString).abbreviatingWithTildeInPath
            let folderName = URL(fileURLWithPath: rootPath).lastPathComponent
            let displayTitle = folderName.isEmpty ? shortPath : folderName
            let ignoreBtn = GotooPillButton(
                title: ".gotooignore",
                symbol: "eye.slash",
                style: .neutral,
                tooltip: GotooL10n.text(
                    "prefs.ai.indexedRoots.ignoreTooltip",
                    defaultValue: "Create or open .gotooignore in this folder")
            )
            ignoreBtn.controlSize = .small
            ignoreBtn.identifier = NSUserInterfaceItemIdentifier("indexedrootignore:\(rootPath)")
            ignoreBtn.target = self
            ignoreBtn.action = #selector(openGotooIgnoreClicked(_:))
            let delSize = max(24, DesignTokens.scaledDimension(24))
            let ignoreW = max(104, ceil(ignoreBtn.intrinsicContentSize.width) + 10)
            let ignoreH = max(DesignTokens.scaledDimension(24), ceil(ignoreBtn.intrinsicContentSize.height))
            let rootTextW = max(100, cardW - 28 - delSize - 8 - ignoreW - 10)
            let rootMetrics = computeRowLayoutMetrics(
                title: displayTitle,
                subtitle: shortPath,
                x: 14,
                textW: rootTextW,
                baseMinRowH: 46,
                minControlH: max(ignoreH, delSize)
            )
            let rootRowH = rootMetrics.rowHeight
            rootRows.append(
                .customView(height: rootRowH) { [weak self] rowView, rowW, t in
                    let delBtn = GotooPillButton(
                        title: "",
                        symbol: "trash",
                        style: .ghost,
                        compactIconOnly: true,
                        tooltip: GotooL10n.text("prefs.ai.indexedRoots.removeTooltip", defaultValue: "Remove Indexed Root")
                    )
                    delBtn.controlSize = .small
                    delBtn.frame = NSRect(x: rowW - 14 - delSize, y: rootMetrics.centeredY(forControlHeight: delSize), width: delSize, height: delSize)
                    delBtn.identifier = NSUserInterfaceItemIdentifier("indexedrootremove:\(rootPath)")
                    delBtn.setAccessibilityLabel(
                        GotooL10n.text("prefs.ai.indexedRoots.removeTooltip", defaultValue: "Remove Indexed Root")
                    )
                    delBtn.target = self
                    delBtn.action = #selector(self?.removeIndexedRootClicked(_:))
                    rowView.addSubview(delBtn)

                    ignoreBtn.frame = NSRect(
                        x: delBtn.frame.minX - 8 - ignoreW,
                        y: rootMetrics.centeredY(forControlHeight: ignoreH),
                        width: ignoreW,
                        height: ignoreH
                    )
                    rowView.addSubview(ignoreBtn)

                    let textW = max(100, ignoreBtn.frame.minX - 14 - 10)
                    self?.addRowLabelsFlipped(
                        title: displayTitle,
                        subtitle: shortPath,
                        in: rowView,
                        x: 14,
                        rowH: rootRowH,
                        textW: textW,
                        wrapSubtitle: true,
                        theme: t
                    )
                }
            )
        }
        y = addSettingGroup(rootRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.ai.externalAssistant", defaultValue: "External AI Assistant Access"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        let mcpLbl = NSTextField(labelWithString: formattedMCPProbeSummary(lastMCPProbeResult))
        mcpLbl.font = DesignTokens.fontSmall(11)
        mcpLbl.textColor = mcpProbeStatusColor(lastMCPProbeResult, theme: theme)
        mcpLbl.lineBreakMode = .byTruncatingTail
        self.mcpStatusLabel = mcpLbl

        let testMCPAIBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.testMcpBtn", defaultValue: "Test MCP"), symbol: "waveform.path.ecg", style: .neutral)
        testMCPAIBtn.controlSize = .small
        testMCPAIBtn.target = self
        testMCPAIBtn.action = #selector(testMCPClicked)
        self.testMCPBtn = testMCPAIBtn

        let copyMCPBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.copyMcpBtn", defaultValue: "Copy Connection Config"), symbol: "doc.on.doc", style: .neutral)
        copyMCPBtn.controlSize = .small
        copyMCPBtn.target = self
        copyMCPBtn.action = #selector(copyMCPConfig)

        let revealMCPBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.revealMcpConfigBtn", defaultValue: "Reveal Config File"), symbol: "folder", style: .neutral)
        revealMCPBtn.controlSize = .small
        revealMCPBtn.target = self
        revealMCPBtn.action = #selector(revealMCPConfigClicked)

        let mcpExe = SystemIntegrationService.mcpExecutablePath(bundleExecutablePath: mcpClientExecutablePathForTesting)
        let mcpOutsideApps = !SystemIntegrationService.isExecutableInApplicationsApp(executablePath: mcpExe)
        let mcpBinarySubtitle =
            mcpOutsideApps
            ? "\(mcpExe) --mcp-stdio · "
                + GotooL10n.text(
                    "prefs.ai.mcpOutsideAppsWarning",
                    defaultValue: "Outside /Applications/Gotoo.app — move app to /Applications for a stable MCP path")
            : "\(mcpExe) --mcp-stdio"
        let effectiveHome = mcpClientHomeDirectoryForTesting ?? FileManager.default.homeDirectoryForCurrentUser
        let selectedConfigPath =
            (SystemIntegrationService.mcpConfigFileURL(for: selectedMCPClient, homeDirectory: effectiveHome).path as NSString).abbreviatingWithTildeInPath
        let clientTitles = SystemIntegrationService.MCPClientKind.allCases.map(\.displayName)
        let selectedClientIdx = SystemIntegrationService.MCPClientKind.allCases.firstIndex(of: selectedMCPClient) ?? 0

        if skipNextMCPStatusRefresh {
            skipNextMCPStatusRefresh = false
        } else if !shouldSkipAutomaticLiveProbes || mcpClientHomeDirectoryForTesting != nil {
            refreshMCPClientStatuses()
        }

        var mcpRows: [SettingRow] = [
            .statusAction(
                title: GotooL10n.text("prefs.ai.mcpLiveStatusTitle", defaultValue: "MCP Server Status (--mcp-stdio)"),
                statusLabel: mcpLbl,
                buttons: [testMCPAIBtn]
            ),
            .segmented(
                title: GotooL10n.text("prefs.ai.mcpClientPickerTitle", defaultValue: "Target MCP Client"),
                subtitle: selectedConfigPath,
                titles: clientTitles,
                selectedIndex: selectedClientIdx
            ) { [weak self] idx in
                guard let client = SystemIntegrationService.MCPClientKind.allCases[safe: idx] else { return }
                self?.selectMCPClient(client)
            },
            .action(
                title: GotooL10n.text("prefs.ai.externalAssistantTitle", defaultValue: "External Assistant Setup"),
                subtitle: mcpBinarySubtitle,
                buttons: [revealMCPBtn, copyMCPBtn]
            ),
        ]

        for client in SystemIntegrationService.MCPClientKind.allCases {
            let status =
                mcpClientStatuses[client]
                ?? SystemIntegrationService.MCPClientStatus(
                    client: client,
                    state: .notInstalled,
                    configURL: client.configFileURL(homeDirectory: effectiveHome),
                    configFileExists: false,
                    configuredCommand: nil,
                    configuredArgs: [],
                    expectedCommand: mcpExe
                )
            let mcpRowView = MCPClientStatusRowView(client: client, mode: .detailedSettings)
            mcpRowView.update(status: status, isBusy: isMutatingMCPClientConfig)
            mcpRowView.applyTheme(theme)
            mcpRowView.onAction = { [weak self] targetClient, action in
                Task { @MainActor [weak self] in
                    await self?.performMCPClientAction(client: targetClient, action: action)
                }
            }
            let clientRowH = mcpRowView.preferredHeight(forWidth: cardW)
            mcpRows.append(
                .customView(height: clientRowH) { rowView, rowWidth, _ in
                    mcpRowView.frame = NSRect(x: 0, y: 0, width: rowWidth, height: clientRowH)
                    rowView.addSubview(mcpRowView)
                    mcpRowView.layoutSubtree()
                }
            )
        }

        y = addSettingGroup(mcpRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        if !shouldSkipAutomaticLiveProbes {
            refreshIndexCountAsync()
            probeEnginesAsync()
        }
        if !shouldSkipAutomaticLiveProbes || mcpProbeRunnerForTesting != nil {
            probeMCPAsync()
        }
        if showsOllamaConfig && !hasCompletedInitialLocalRuntimeDetect && !isDetectingLocalRuntimes
            && (!shouldSkipAutomaticLiveProbes || localRuntimeDetectorForTesting != nil)
        {
            detectLocalRuntimesAsync(force: false)
        }
        return y
    }

    // MARK: - 页签：插件与社区

    private func buildPluginsPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        if PluginManager.shared.reloadGeneration == 0 {
            Task { @MainActor in
                await PluginManager.shared.ensureLoadedAsync()
            }
        }
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48
        let pluginSettings = settings.pluginSystem

        y = addSectionHeading(
            GotooL10n.text("prefs.section.plugins.system", defaultValue: "Plugin System & Local Folder"), to: doc, x: cardX, y: y, width: cardW, theme: theme)

        let revealPluginsDirBtn = GotooPillButton(title: GotooL10n.text("prefs.plugins.revealInFinderBtn", defaultValue: "Show in Finder"), style: .neutral)
        revealPluginsDirBtn.controlSize = .small
        revealPluginsDirBtn.identifier = NSUserInterfaceItemIdentifier("datadir:plugins")
        revealPluginsDirBtn.target = self
        revealPluginsDirBtn.action = #selector(openSupportSubdirClicked(_:))

        let installLocalBtn = GotooPillButton(
            title: GotooL10n.text("prefs.plugins.installLocalBtn", defaultValue: "Install Local Plugin…"), symbol: "plus", style: .accent)
        installLocalBtn.controlSize = .small
        installLocalBtn.target = self
        installLocalBtn.action = #selector(installLocalPluginClicked)

        let rescanBtn = GotooPillButton(title: GotooL10n.text("prefs.plugins.rescanBtn", defaultValue: "Rescan"), symbol: "arrow.clockwise", style: .neutral)
        rescanBtn.controlSize = .small
        rescanBtn.target = self
        rescanBtn.action = #selector(reloadPluginsClicked)

        let pluginsShortPath = (SettingsStore.defaultPluginsDirectory.path as NSString).abbreviatingWithTildeInPath

        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text("prefs.plugins.enableSystemTitle", defaultValue: "Enable Gotoo Plugin System"),
                    subtitle: GotooL10n.text(
                        "prefs.plugins.enableSystemSub",
                        defaultValue: "Automatically load built-in, installed, and local dev plugins in the right panel and Command Palette"),
                    isOn: pluginSettings.enabled
                ) { [weak self] isOn in
                    PluginManager.shared.setPluginSystemEnabled(isOn)
                    AppState.shared.notifyPluginSettingsChanged()
                    self?.refreshServiceStatusCard()
                    self?.showPage(.plugins, preserveScroll: true)
                },
                .action(
                    title: GotooL10n.text("prefs.plugins.localDirTitle", defaultValue: "Local Plugin Storage Folder"),
                    subtitle: pluginsShortPath,
                    buttons: [rescanBtn, installLocalBtn, revealPluginsDirBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.plugins.loaded", defaultValue: "Loaded Plugins"), to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let loadedPlugins = PluginManager.shared.plugins
        if loadedPlugins.isEmpty {
            y = addSettingGroup(
                [
                    .info(
                        title: GotooL10n.text("prefs.plugins.noneLoadedTitle", defaultValue: "No Loaded Plugins"),
                        subtitle: GotooL10n.text(
                            "prefs.plugins.noneLoadedSub",
                            defaultValue:
                                "Click \"Install Local Plugin…\" above to install a folder or .zip package, or click \"Rescan\" to check built-in plugins"),
                        valueText: GotooL10n.text("prefs.plugins.zeroCount", defaultValue: "0")
                    )
                ], to: doc, x: cardX, y: y, width: cardW, theme: theme)
        } else {
            let pluginRows: [SettingRow] = loadedPlugins.map { plugin in
                let descText = plugin.localizedDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let hasDesc = !descText.isEmpty
                let rowH = DesignTokens.scaledDimension(hasDesc ? 94 : 74)
                return .customView(height: rowH) { [weak self] rowView, rowW, t in
                    let padX: CGFloat = 14
                    let iconBg = BackgroundView(frame: NSRect(x: padX, y: 14, width: 32, height: 32))
                    iconBg.cornerRadius = DesignTokens.radiusControl
                    iconBg.backgroundColor = plugin.isEnabled ? t.accentSoft : t.controlBg
                    iconBg.borderColor = t.hairline.scalingAlpha(by: 0.7)
                    iconBg.borderWidth = DesignTokens.strokeHairline
                    let iconView = GotooCenteredSymbolView(
                        symbol: plugin.resolvedSymbolName,
                        pointSize: 15,
                        weight: .medium,
                        accessibilityLabel: plugin.localizedName
                    )
                    iconView.tintColor = plugin.isEnabled ? t.accent : t.inkTertiary
                    iconView.frame = iconBg.bounds
                    iconBg.addSubview(iconView)
                    rowView.addSubview(iconBg)

                    // 右侧控制区（从右向左排布：启停开关、打开按钮、卸载按钮）
                    let btnH = DesignTokens.scaledDimension(24)
                    var rightCursor = rowW - padX
                    let sw = GotooToggleSwitch(isOn: plugin.isEnabled) { [weak self] isOn in
                        PluginManager.shared.setPluginEnabled(plugin.id, enabled: isOn)
                        AppState.shared.notifyPluginSettingsChanged()
                        self?.refreshServiceStatusCard()
                        self?.showPage(.plugins, preserveScroll: true)
                    }
                    sw.isEnabled = pluginSettings.enabled
                    sw.identifier = NSUserInterfaceItemIdentifier("plugintoggle:\(plugin.id)")
                    sw.setAccessibilityLabel(
                        String(format: GotooL10n.text("prefs.plugins.enableToggleAccessibility", defaultValue: "Enable plugin: %@"), plugin.localizedName))
                    rightCursor -= 36
                    sw.frame = NSRect(x: rightCursor, y: 18, width: 36, height: 20)
                    rowView.addSubview(sw)

                    if plugin.hasRightPanelTab {
                        let openBtn = GotooPillButton(title: GotooL10n.text("prefs.plugins.openBtn", defaultValue: "Open"), style: .neutral)
                        openBtn.controlSize = .small
                        openBtn.isEnabled = plugin.isEnabled
                        openBtn.identifier = NSUserInterfaceItemIdentifier("pluginopen:\(plugin.id)")
                        openBtn.target = self
                        openBtn.action = #selector(PreferencesWindowController.openRightPanelPluginFromPrefsClicked(_:))
                        let btnW = max(46, ceil(openBtn.intrinsicContentSize.width) + 2)
                        rightCursor -= 8 + btnW
                        openBtn.frame = NSRect(x: rightCursor, y: 16, width: btnW, height: btnH)
                        rowView.addSubview(openBtn)
                    }

                    if plugin.source == .installed {
                        let uninstallBtn = GotooPillButton(title: GotooL10n.text("prefs.plugins.uninstallBtn", defaultValue: "Uninstall"), style: .destructive)
                        uninstallBtn.controlSize = .small
                        uninstallBtn.identifier = NSUserInterfaceItemIdentifier("pluginuninstall:\(plugin.id)")
                        uninstallBtn.target = self
                        uninstallBtn.action = #selector(PreferencesWindowController.uninstallPluginClicked(_:))
                        let btnW = max(46, ceil(uninstallBtn.intrinsicContentSize.width) + 2)
                        rightCursor -= 8 + btnW
                        uninstallBtn.frame = NSRect(x: rightCursor, y: 16, width: btnW, height: btnH)
                        rowView.addSubview(uninstallBtn)

                        if !pluginSettings.unapprovedPermissions(for: plugin).isEmpty {
                            let approveBtn = GotooPillButton(
                                title: GotooL10n.text("prefs.plugins.approvePermissionsBtn", defaultValue: "Approve Permissions"),
                                style: .neutral
                            )
                            approveBtn.controlSize = .small
                            approveBtn.identifier = NSUserInterfaceItemIdentifier("pluginapprove:\(plugin.id)")
                            approveBtn.target = self
                            approveBtn.action = #selector(PreferencesWindowController.approvePluginPermissionsClicked(_:))
                            let approveW = max(72, ceil(approveBtn.intrinsicContentSize.width) + 2)
                            rightCursor -= 8 + approveW
                            approveBtn.frame = NSRect(x: rightCursor, y: 16, width: approveW, height: btnH)
                            rowView.addSubview(approveBtn)
                        }
                    }

                    // 标题行：插件名称 + 版本 + 来源徽标
                    let textX = padX + 42
                    let titleMaxRight = max(textX + 80, rightCursor - 10)
                    let nameH = DesignTokens.scaledDimension(20)
                    let verH = DesignTokens.scaledDimension(18)
                    let nameLbl = NSTextField.gotooOpticallyCenteredLabel(plugin.localizedName, font: DesignTokens.fontMedium(13))
                    nameLbl.textColor = t.inkPrimary
                    nameLbl.lineBreakMode = .byTruncatingTail
                    let nameW = min(max(60, titleMaxRight - textX - 110), ceil(nameLbl.intrinsicContentSize.width) + 4)
                    nameLbl.frame = NSRect(x: textX, y: 11, width: nameW, height: nameH)
                    rowView.addSubview(nameLbl)

                    let versionText = "v\(plugin.manifest.version)"
                    let verLbl = NSTextField.gotooOpticallyCenteredLabel(versionText, font: DesignTokens.fontMonoDigits(10.5))
                    verLbl.textColor = t.inkTertiary
                    let verW = ceil(verLbl.intrinsicContentSize.width) + 4
                    verLbl.frame = NSRect(x: nameLbl.frame.maxX + 6, y: 12, width: verW, height: verH)
                    rowView.addSubview(verLbl)

                    if let badge = self?.makePreviewBadge(text: plugin.source.displayTitle, theme: t) {
                        badge.view.frame = NSRect(
                            x: verLbl.frame.maxX + 6,
                            y: 12,
                            width: badge.width,
                            height: max(badge.view.frame.height, DesignTokens.scaledDimension(18))
                        )
                        rowView.addSubview(badge.view)
                    }

                    let fullTextW = max(120, rowW - textX - padX)
                    var metaY = DesignTokens.scaledDimension(34)
                    if hasDesc {
                        let descLbl = NSTextField(labelWithString: descText)
                        descLbl.font = DesignTokens.fontSmall(11)
                        descLbl.textColor = t.inkSecondary
                        descLbl.lineBreakMode = .byTruncatingTail
                        descLbl.frame = NSRect(x: textX, y: metaY, width: fullTextW, height: DesignTokens.scaledDimension(16))
                        rowView.addSubview(descLbl)
                        metaY += DesignTokens.scaledDimension(19)
                    }

                    let slotSummary = Self.formatPluginSlotsSummary(plugin.manifest.slots)
                    let permSummary = Self.formatPluginPermissionsSummary(plugin.manifest.permissions)
                    let baseMetaLine = String(
                        format: GotooL10n.text("prefs.plugins.metaLineFormat", defaultValue: "ID: %@ · Slots: %@ · Permissions: %@"), plugin.id, slotSummary,
                        permSummary)
                    let metaLine: String
                    if let fileAssocSummary = Self.formatPluginFileAssociationsSummary(plugin.manifest.fileAssociations) {
                        metaLine = String(
                            format: GotooL10n.text("prefs.plugins.metaLineWithFilesFormat", defaultValue: "%@ · File Associations: %@"),
                            baseMetaLine,
                            fileAssocSummary
                        )
                    } else {
                        metaLine = baseMetaLine
                    }
                    let metaLbl = NSTextField(labelWithString: metaLine)
                    metaLbl.font = DesignTokens.fontSmall(10.5)
                    metaLbl.textColor = t.inkTertiary
                    metaLbl.lineBreakMode = .byTruncatingTail
                    metaLbl.toolTip = metaLine
                    metaLbl.frame = NSRect(x: textX, y: metaY, width: fullTextW, height: DesignTokens.scaledDimension(15))
                    rowView.addSubview(metaLbl)
                }
            }
            y = addSettingGroup(pluginRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)
        }

        let diagnostics = PluginManager.shared.diagnostics
        if !diagnostics.isEmpty {
            y = addSectionHeading(
                GotooL10n.text("prefs.section.plugins.loadDiagnostics", defaultValue: "Load Error Diagnostics"), to: doc, x: cardX, y: y, width: cardW,
                theme: theme)
            let diagRows: [SettingRow] = diagnostics.map { diag in
                let shortPath = (diag.path as NSString).abbreviatingWithTildeInPath
                let displayMessage =
                    UserFacingErrorCore.looksLikeRawSystemError(diag.message)
                    ? UserFacingErrorMapper.map(PluginValidationError.ioError(diag.message)).inlineSummary
                    : diag.message
                return .info(
                    title: "[\(diag.source.displayTitle)] \(shortPath)",
                    subtitle: displayMessage,
                    valueText: GotooL10n.text("prefs.plugins.validationFailed", defaultValue: "Validation Failed")
                )
            }
            y = addSettingGroup(diagRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)
        }

        y = addSectionHeading(
            GotooL10n.text("prefs.section.plugins.developerAndSpec", defaultValue: "Developer Tools & Specification"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        let openDevBtn = GotooPillButton(title: GotooL10n.text("prefs.plugins.openDevBtn", defaultValue: "Developer Tools…"), symbol: "hammer", style: .neutral)
        openDevBtn.controlSize = .small
        openDevBtn.target = self
        openDevBtn.action = #selector(openPluginsDeveloperPageClicked)

        let openSpecBtn = makeOpenPluginSpecButton()

        y = addSettingGroup(
            [
                .action(
                    title: GotooL10n.text("prefs.plugins.devAndSpecTitle", defaultValue: "Developer Tools & Plugin Spec"),
                    subtitle: GotooL10n.text(
                        "prefs.plugins.devAndSpecSub",
                        defaultValue: "Open developer hot-reload debugging or view the plugin architecture spec"),
                    buttons: [openSpecBtn, openDevBtn]
                )
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    private static func formatPluginSlotsSummary(_ slots: [PluginSlot]) -> String {
        guard !slots.isEmpty else { return GotooL10n.text("prefs.plugins.slot.none", defaultValue: "None") }
        return slots.map { slot in
            switch slot {
            case .rightPanelTab: return GotooL10n.text("prefs.plugins.slot.rightPanelTab", defaultValue: "Right Panel Tab")
            case .previewBackground: return GotooL10n.text("prefs.plugins.slot.previewBackground", defaultValue: "Preview Background")
            case .companionAdaptive: return GotooL10n.text("prefs.plugins.slot.companionAdaptive", defaultValue: "Companion")
            case .sidebarFooter: return GotooL10n.text("prefs.plugins.slot.sidebarFooter", defaultValue: "Sidebar Footer")
            case .commandPaletteActions: return GotooL10n.text("prefs.plugins.slot.commandPalette", defaultValue: "Command Palette")
            case .mcpTools: return GotooL10n.text("prefs.plugins.slot.mcpTools", defaultValue: "MCP Tools")
            }
        }.joined(separator: GotooL10n.text("prefs.plugins.listSeparator", defaultValue: ", "))
    }

    private static func formatPluginPermissionsSummary(_ permissions: [PluginPermission]) -> String {
        guard !permissions.isEmpty else { return GotooL10n.text("prefs.plugins.perm.sandboxOnly", defaultValue: "Sandboxed Static View Only") }
        let titles = permissions.map(\.displayTitle)
        if titles.count <= 3 {
            return titles.joined(separator: GotooL10n.text("prefs.plugins.listSeparator", defaultValue: ", "))
        }
        return String(
            format: GotooL10n.text("prefs.plugins.permissionsMoreFormat", defaultValue: "%@ (%lld total)"),
            titles.prefix(3).joined(separator: GotooL10n.text("prefs.plugins.listSeparator", defaultValue: ", ")), Int64(titles.count))
    }

    private static func formatPluginFileAssociationsSummary(_ associations: [PluginFileAssociation]) -> String? {
        var suffixes: [String] = []
        var seen: Set<String> = []
        for association in associations {
            for suffix in association.suffixes where seen.insert(suffix).inserted {
                suffixes.append(suffix)
            }
        }
        guard !suffixes.isEmpty else { return nil }
        return suffixes.joined(separator: GotooL10n.text("prefs.plugins.listSeparator", defaultValue: ", "))
    }

    // MARK: - 页签：通知与提醒

    private func buildNotificationsPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48

        y = addSectionHeading(
            GotooL10n.text("prefs.section.notifications.tasks", defaultValue: "File & Task Notifications"), to: doc, x: cardX, y: y, width: cardW, theme: theme)
        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text("prefs.notifications.batchTasksTitle", defaultValue: "Notify When Batch File Tasks Finish"),
                    subtitle: GotooL10n.text(
                        "prefs.notifications.batchTasksSub",
                        defaultValue: "Show a notification when cross-volume copies, cloud transfers, or archive jobs finish"),
                    isOn: settings.notifications.notifyOnTaskCompletion
                ) { isOn in
                    AppState.shared.updateSettings { $0.notifications.notifyOnTaskCompletion = isOn }
                    if isOn {
                        NotificationService.shared.requestAuthorizationIfNeeded()
                    }
                },
                .toggle(
                    title: GotooL10n.text("prefs.notifications.autoInstallTitle", defaultValue: "Notify After Auto-Installing Packages"),
                    subtitle: GotooL10n.text(
                        "prefs.notifications.autoInstallSub", defaultValue: "Show the installation result after auto-opening DMG/ZIP packages into Applications"
                    ),
                    isOn: settings.notifications.notifyOnAutoInstall
                ) { isOn in
                    AppState.shared.updateSettings { $0.notifications.notifyOnAutoInstall = isOn }
                    if isOn {
                        NotificationService.shared.requestAuthorizationIfNeeded()
                    }
                },
                .toggle(
                    title: GotooL10n.text(
                        "prefs.notifications.suppressForegroundTitle",
                        defaultValue: "Use In-App Badges Instead of Banners When Active"
                    ),
                    subtitle: GotooL10n.text(
                        "prefs.notifications.suppressForegroundSub",
                        defaultValue:
                            "Suppress redundant macOS Notification Center banners while Gotoo is focused, showing badges and status bar cues instead"
                    ),
                    isOn: settings.notifications.suppressSystemNotificationsWhenActive
                ) { isOn in
                    AppState.shared.updateSettings { $0.notifications.suppressSystemNotificationsWhenActive = isOn }
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text(
                "prefs.section.notifications.important",
                defaultValue: "Remote Connections, Servers & AI Automation"
            ),
            to: doc,
            x: cardX,
            y: y,
            width: cardW,
            theme: theme
        )
        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text(
                        "prefs.notifications.remoteEventsTitle",
                        defaultValue: "Notify on Remote Server, SSH & Tailscale Events"
                    ),
                    subtitle: GotooL10n.text(
                        "prefs.notifications.remoteEventsSub",
                        defaultValue:
                            "Send alerts when SSH sessions drop, servers fail, or Tailscale needs login (active sessions and online peers always update in-app badges)"
                    ),
                    isOn: settings.notifications.notifyOnRemoteEvents
                ) { isOn in
                    AppState.shared.updateSettings { $0.notifications.notifyOnRemoteEvents = isOn }
                    if isOn {
                        NotificationService.shared.requestAuthorizationIfNeeded()
                    }
                },
                .toggle(
                    title: GotooL10n.text(
                        "prefs.notifications.aiAutomationTitle",
                        defaultValue: "Notify on AI Automation Actions Needing Review or Failing"
                    ),
                    subtitle: GotooL10n.text(
                        "prefs.notifications.aiAutomationSub",
                        defaultValue:
                            "Notify when an external AI plan requires approval or an Auto-Inbox rule fails (routine auto-execution stays silent with a timeline badge)"
                    ),
                    isOn: settings.notifications.notifyOnAIAutomation
                ) { isOn in
                    AppState.shared.updateSettings { $0.notifications.notifyOnAIAutomation = isOn }
                    if isOn {
                        NotificationService.shared.requestAuthorizationIfNeeded()
                    }
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.notifications.pluginReminders", defaultValue: "Plugin Smart Reminder Routing"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text("prefs.notifications.pluginRemindersTitle", defaultValue: "Allow Plugin Scheduled & Smart Reminders"),
                    subtitle: GotooL10n.text(
                        "prefs.notifications.pluginRemindersSub",
                        defaultValue: "Control whether plugins with reminders.schedule permission can send scheduled, to-do, and status reminders"),
                    isOn: settings.notifications.allowPluginReminders
                ) { isOn in
                    AppState.shared.updateSettings { $0.notifications.allowPluginReminders = isOn }
                    if isOn {
                        NotificationService.shared.requestAuthorizationIfNeeded()
                    }
                },
                .segmented(
                    title: GotooL10n.text("prefs.notifications.deliveryStyleTitle", defaultValue: "Reminder Delivery Style"),
                    subtitle: GotooL10n.text(
                        "prefs.notifications.deliveryStyleSub",
                        defaultValue: "Choose whether plugin reminders use in-app toasts, macOS Notification Center, or silent badges"),
                    titles: ReminderDeliveryStyle.allCases.map(\.localizedTitle),
                    selectedIndex: ReminderDeliveryStyle.allCases.firstIndex(of: settings.notifications.reminderDeliveryStyle) ?? 0
                ) { idx in
                    guard let style = ReminderDeliveryStyle.allCases[safe: idx] else { return }
                    AppState.shared.updateSettings { $0.notifications.reminderDeliveryStyle = style }
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.notifications.quietHours", defaultValue: "Quiet Hours"), to: doc, x: cardX, y: y, width: cardW, theme: theme)
        let hourItems = (0..<24).map { String(format: "%02d:00", $0) }
        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text("prefs.notifications.dndEnableTitle", defaultValue: "Enable Quiet Hours"),
                    subtitle: GotooL10n.text(
                        "prefs.notifications.dndEnableSub",
                        defaultValue:
                            "Automatically silence non-urgent notification banners during scheduled hours (supports overnight ranges like 22:00 to 08:00)"),
                    isOn: settings.notifications.quietHoursEnabled
                ) { _ in
                    AppState.shared.updateSettings { $0.notifications.quietHoursEnabled.toggle() }
                },
                .popup(
                    title: GotooL10n.text("prefs.notifications.dndStartTitle", defaultValue: "Quiet Hours Start"),
                    subtitle: GotooL10n.text("prefs.notifications.dndStartSub", defaultValue: "Time when quiet hours begin"),
                    items: hourItems,
                    selectedIndex: min(23, max(0, settings.notifications.quietHoursStartHour))
                ) { idx, _ in
                    AppState.shared.updateSettings { $0.notifications.quietHoursStartHour = min(23, max(0, idx)) }
                },
                .popup(
                    title: GotooL10n.text("prefs.notifications.dndEndTitle", defaultValue: "Quiet Hours End"),
                    subtitle: GotooL10n.text("prefs.notifications.dndEndSub", defaultValue: "Time when reminders resume"),
                    items: hourItems,
                    selectedIndex: min(23, max(0, settings.notifications.quietHoursEndHour))
                ) { idx, _ in
                    AppState.shared.updateSettings { $0.notifications.quietHoursEndHour = min(23, max(0, idx)) }
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：快捷操作与右键菜单

    private func buildQuickActionsPage(
        in doc: NSView,
        width: CGFloat,
        startY: CGFloat,
        settings: UserSettings,
        theme: ResolvedTheme
    ) -> CGFloat {
        QuickActionsService.shared.refreshExternalActionsAsync()

        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48
        let pinnedIDs = settings.pinnedQuickActionIDs
        let allOptions = QuickActionsCatalog.allSelectableOptions()
        let unpinnedOptions = allOptions.filter { !pinnedIDs.contains($0.id) }
        availableQuickActionOptions = unpinnedOptions
        if unpinnedOptions.isEmpty {
            selectedQuickActionAddIndex = 0
        } else {
            selectedQuickActionAddIndex = min(selectedQuickActionAddIndex, unpinnedOptions.count - 1)
        }

        let shortcutDisplay = AppState.shared.binding(for: .showQuickActionsBar).displayString
        let pinnedCountSub = String(
            format: GotooL10n.text(
                "prefs.quickActions.pinned.summarySub",
                defaultValue: "%lld of 6 pinned · Press %@ or hold primary click for 0.5s on a selected file"
            ),
            Int64(pinnedIDs.count),
            shortcutDisplay
        )

        let resetBtn = GotooPillButton(
            title: GotooL10n.text("prefs.quickActions.resetAllBtn", defaultValue: "Reset to Defaults"),
            style: .neutral
        )
        resetBtn.font = DesignTokens.fontSmall(11.5)
        resetBtn.cornerRadius = DesignTokens.radiusControl
        resetBtn.horizontalPadding = 10
        resetBtn.verticalPadding = 3
        resetBtn.toolTip = GotooL10n.text(
            "prefs.quickActions.resetAllTooltip",
            defaultValue: "Restore default pinned Quick Actions and right-click context menu visibility and order"
        )
        resetBtn.target = self
        resetBtn.action = #selector(resetQuickActionsAndContextMenuClicked)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.quickActions.pinned", defaultValue: "Pinned Quick Actions"),
            to: doc,
            x: cardX,
            y: y,
            width: cardW,
            theme: theme
        )

        var pinnedRows: [SettingRow] = [
            .action(
                title: GotooL10n.text("prefs.quickActions.pinned.headerTitle", defaultValue: "Quick Actions Bar & Menu Strip"),
                subtitle: pinnedCountSub,
                buttons: [resetBtn]
            )
        ]

        let canAddMore = pinnedIDs.count < UserSettings.maxPinnedQuickActions && !unpinnedOptions.isEmpty
        let pickerRowH = max(DesignTokens.scaledDimension(44), 44)
        pinnedRows.append(
            .customView(height: pickerRowH) { [weak self] rowView, rowW, t in
                guard let self else { return }
                let padX: CGFloat = 14
                let addBtn = GotooPillButton(
                    title: GotooL10n.text("prefs.quickActions.pinned.addBtn", defaultValue: "Pin Action"),
                    symbol: "plus",
                    style: .accent
                )
                addBtn.font = DesignTokens.fontSmall(11.5)
                addBtn.cornerRadius = DesignTokens.radiusControl
                addBtn.horizontalPadding = 10
                addBtn.verticalPadding = 3
                addBtn.isEnabled = canAddMore
                addBtn.toolTip =
                    pinnedIDs.count >= UserSettings.maxPinnedQuickActions
                    ? GotooL10n.text("prefs.quickActions.pinned.maxReachedTooltip", defaultValue: "Maximum of 6 pinned actions reached")
                    : GotooL10n.text("prefs.quickActions.pinned.addTooltip", defaultValue: "Pin the selected action to the Quick Actions bar")
                addBtn.target = self
                addBtn.action = #selector(self.addPinnedQuickActionClicked)
                let addSize = addBtn.intrinsicContentSize
                let addW = max(92, ceil(addSize.width))
                let addH = max(26, ceil(addSize.height))
                addBtn.frame = NSRect(
                    x: rowW - padX - addW,
                    y: floor((pickerRowH - addH) / 2),
                    width: addW,
                    height: addH
                )
                rowView.addSubview(addBtn)

                let pop = GotooPopUpButton(frame: .zero)
                let popItems =
                    unpinnedOptions.isEmpty
                    ? [GotooL10n.text("prefs.quickActions.pinned.noneAvailable", defaultValue: "All actions are pinned")]
                    : unpinnedOptions.map { $0.title }
                pop.setItems(popItems, selectedIndex: self.selectedQuickActionAddIndex)
                pop.isEnabled = canAddMore
                pop.setAccessibilityLabel(GotooL10n.text("prefs.quickActions.pinned.addBtn", defaultValue: "Pin Action"))
                pop.onSelect = { [weak self] index, _ in
                    self?.selectedQuickActionAddIndex = index
                }
                let popH = max(DesignTokens.scaledDimension(26), ceil(pop.intrinsicContentSize.height))
                let popW = max(140, addBtn.frame.minX - padX - 10)
                pop.frame = NSRect(
                    x: padX,
                    y: floor((pickerRowH - popH) / 2),
                    width: popW,
                    height: popH
                )
                rowView.addSubview(pop)
                _ = t
            }
        )

        for (index, actionID) in pinnedIDs.enumerated() {
            let option = QuickActionsCatalog.displayOption(for: actionID)
            let btnSize = max(24, DesignTokens.scaledDimension(24))
            let controlsW = btnSize * 3 + 12
            let subtitle: String? = {
                switch option.source {
                case .core: return nil
                case .service(.builtIn):
                    return GotooL10n.text("prefs.quickActions.category.builtInTransform", defaultValue: "Built-in Quick Action")
                case .service(.automator):
                    return GotooL10n.text("prefs.quickActions.category.automator", defaultValue: "Automator Workflow")
                case .service(.shortcut):
                    return GotooL10n.text("prefs.quickActions.category.shortcut", defaultValue: "macOS Shortcut")
                }
            }()
            let rowMetrics = computeRowLayoutMetrics(
                title: option.title,
                subtitle: subtitle,
                x: 38,
                textW: max(100, cardW - 38 - controlsW - 24),
                baseMinRowH: subtitle == nil ? 38 : 48,
                minControlH: btnSize
            )
            let rowH = rowMetrics.rowHeight
            let isFirst = index == 0
            let isLast = index == pinnedIDs.count - 1
            pinnedRows.append(
                .customView(height: rowH) { [weak self] rowView, rowW, t in
                    guard let self else { return }
                    let iconSize: CGFloat = 18
                    let iconView = GotooCenteredSymbolView(
                        symbol: option.symbolName,
                        pointSize: 13,
                        weight: .medium,
                        tintColor: t.inkSecondary,
                        accessibilityLabel: option.title
                    )
                    iconView.frame = NSRect(
                        x: 14,
                        y: rowMetrics.centeredY(forControlHeight: iconSize),
                        width: iconSize,
                        height: iconSize
                    )
                    rowView.addSubview(iconView)

                    let removeBtn = GotooPillButton(
                        title: "",
                        symbol: "trash",
                        style: .ghost,
                        compactIconOnly: true,
                        tooltip: GotooL10n.text("prefs.quickActions.pinned.removeTooltip", defaultValue: "Unpin action")
                    )
                    removeBtn.controlSize = .small
                    removeBtn.frame = NSRect(
                        x: rowW - 14 - btnSize,
                        y: rowMetrics.centeredY(forControlHeight: btnSize),
                        width: btnSize,
                        height: btnSize
                    )
                    removeBtn.tag = index
                    removeBtn.target = self
                    removeBtn.action = #selector(self.removePinnedQuickActionClicked(_:))
                    rowView.addSubview(removeBtn)

                    let downBtn = GotooPillButton(
                        title: "",
                        symbol: "chevron.down",
                        style: .ghost,
                        compactIconOnly: true,
                        tooltip: GotooL10n.text("prefs.quickActions.pinned.moveDownTooltip", defaultValue: "Move action down")
                    )
                    downBtn.controlSize = .small
                    downBtn.frame = NSRect(
                        x: removeBtn.frame.minX - 6 - btnSize,
                        y: rowMetrics.centeredY(forControlHeight: btnSize),
                        width: btnSize,
                        height: btnSize
                    )
                    downBtn.tag = index
                    downBtn.isEnabled = !isLast
                    downBtn.target = self
                    downBtn.action = #selector(self.movePinnedQuickActionDownClicked(_:))
                    rowView.addSubview(downBtn)

                    let upBtn = GotooPillButton(
                        title: "",
                        symbol: "chevron.up",
                        style: .ghost,
                        compactIconOnly: true,
                        tooltip: GotooL10n.text("prefs.quickActions.pinned.moveUpTooltip", defaultValue: "Move action up")
                    )
                    upBtn.controlSize = .small
                    upBtn.frame = NSRect(
                        x: downBtn.frame.minX - 6 - btnSize,
                        y: rowMetrics.centeredY(forControlHeight: btnSize),
                        width: btnSize,
                        height: btnSize
                    )
                    upBtn.tag = index
                    upBtn.isEnabled = !isFirst
                    upBtn.target = self
                    upBtn.action = #selector(self.movePinnedQuickActionUpClicked(_:))
                    rowView.addSubview(upBtn)

                    let textW = max(100, upBtn.frame.minX - 46)
                    self.addRowLabelsFlipped(
                        title: option.title,
                        subtitle: subtitle,
                        in: rowView,
                        x: 38,
                        rowH: rowH,
                        textW: textW,
                        theme: t
                    )
                }
            )
        }

        y = addSettingGroup(pinnedRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        // 右键菜单自定义分区
        y = addSectionHeading(
            GotooL10n.text("prefs.section.quickActions.contextMenu", defaultValue: "Right-Click Context Menu"),
            to: doc,
            x: cardX,
            y: y,
            width: cardW,
            theme: theme
        )

        let orderedItems = QuickActionsCatalog.resolvedContextMenuOrder(savedOrder: settings.contextMenuItemOrder)
        var menuRows: [SettingRow] = []

        for (index, item) in orderedItems.enumerated() {
            let isVisible = QuickActionsCatalog.isContextMenuItemVisible(
                item,
                hiddenIDs: Set(settings.hiddenContextMenuItemIDs)
            )
            let btnSize = max(24, DesignTokens.scaledDimension(24))
            let switchW: CGFloat = 36
            let switchH: CGFloat = 20
            let controlsW = switchW + btnSize * 2 + 18
            let subtitle: String? =
                item.isHideable
                ? nil
                : GotooL10n.text("prefs.quickActions.contextMenu.requiredSub", defaultValue: "Always visible for safety")
            let rowMetrics = computeRowLayoutMetrics(
                title: item.localizedTitle,
                subtitle: subtitle,
                x: 38,
                textW: max(100, cardW - 38 - controlsW - 24),
                baseMinRowH: subtitle == nil ? 38 : 48,
                minControlH: max(btnSize, switchH)
            )
            let rowH = rowMetrics.rowHeight
            let isFirst = index == 0
            let isLast = index == orderedItems.count - 1
            menuRows.append(
                .customView(height: rowH) { [weak self] rowView, rowW, t in
                    guard let self else { return }
                    let iconSize: CGFloat = 18
                    let iconView = GotooCenteredSymbolView(
                        symbol: item.symbolName,
                        pointSize: 13,
                        weight: .medium,
                        tintColor: isVisible ? t.inkSecondary : t.inkTertiary,
                        accessibilityLabel: item.localizedTitle
                    )
                    iconView.frame = NSRect(
                        x: 14,
                        y: rowMetrics.centeredY(forControlHeight: iconSize),
                        width: iconSize,
                        height: iconSize
                    )
                    rowView.addSubview(iconView)

                    let toggleSwitch = GotooToggleSwitch(isOn: isVisible) { [weak self] newValue in
                        AppState.shared.updateSettings {
                            $0.setContextMenuItem(item, hidden: !newValue)
                        }
                        self?.showPage(.quickActions, preserveScroll: true)
                    }
                    toggleSwitch.isEnabled = item.isHideable
                    toggleSwitch.setAccessibilityLabel(item.localizedTitle)
                    toggleSwitch.frame = NSRect(
                        x: rowW - 14 - switchW,
                        y: rowMetrics.centeredY(forControlHeight: switchH),
                        width: switchW,
                        height: switchH
                    )
                    rowView.addSubview(toggleSwitch)

                    let downBtn = GotooPillButton(
                        title: "",
                        symbol: "chevron.down",
                        style: .ghost,
                        compactIconOnly: true,
                        tooltip: GotooL10n.text("prefs.quickActions.contextMenu.moveDownTooltip", defaultValue: "Move menu item down")
                    )
                    downBtn.controlSize = .small
                    downBtn.frame = NSRect(
                        x: toggleSwitch.frame.minX - 10 - btnSize,
                        y: rowMetrics.centeredY(forControlHeight: btnSize),
                        width: btnSize,
                        height: btnSize
                    )
                    downBtn.tag = index
                    downBtn.isEnabled = !isLast
                    downBtn.target = self
                    downBtn.action = #selector(self.moveContextMenuItemDownClicked(_:))
                    rowView.addSubview(downBtn)

                    let upBtn = GotooPillButton(
                        title: "",
                        symbol: "chevron.up",
                        style: .ghost,
                        compactIconOnly: true,
                        tooltip: GotooL10n.text("prefs.quickActions.contextMenu.moveUpTooltip", defaultValue: "Move menu item up")
                    )
                    upBtn.controlSize = .small
                    upBtn.frame = NSRect(
                        x: downBtn.frame.minX - 6 - btnSize,
                        y: rowMetrics.centeredY(forControlHeight: btnSize),
                        width: btnSize,
                        height: btnSize
                    )
                    upBtn.tag = index
                    upBtn.isEnabled = !isFirst
                    upBtn.target = self
                    upBtn.action = #selector(self.moveContextMenuItemUpClicked(_:))
                    rowView.addSubview(upBtn)

                    let textW = max(100, upBtn.frame.minX - 46)
                    let titleLbl = self.addRowLabelsFlipped(
                        title: item.localizedTitle,
                        subtitle: subtitle,
                        in: rowView,
                        x: 38,
                        rowH: rowH,
                        textW: textW,
                        theme: t
                    )
                    GotooAccessibilityHelpers.associateLabel(titleLbl, with: toggleSwitch, fallbackLabel: item.localizedTitle)
                }
            )
        }

        y = addSettingGroup(menuRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)
        return y
    }

    // MARK: - 页签：开发者

    private func buildDeveloperPage(in doc: NSView, width: CGFloat, startY: CGFloat, settings: UserSettings, theme: ResolvedTheme) -> CGFloat {
        if PluginManager.shared.reloadGeneration == 0 {
            Task { @MainActor in
                await PluginManager.shared.ensureLoadedAsync()
            }
        }
        var y = startY
        let cardX: CGFloat = 24
        let cardW = width - 48
        let pluginSettings = settings.pluginSystem

        y = addSectionHeading(
            GotooL10n.text("prefs.section.developer.debugging", defaultValue: "Plugin Development & Debugging"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        y = addSettingGroup(
            [
                .toggle(
                    title: GotooL10n.text("prefs.developer.enableModeTitle", defaultValue: "Enable Plugin Developer Mode"),
                    subtitle: GotooL10n.text(
                        "prefs.developer.enableModeSub",
                        defaultValue:
                            "Mount unpacked local plugin folders (taking precedence over installed and built-in plugins) with hot reload and a reload button in the right panel"
                    ),
                    isOn: pluginSettings.developerModeEnabled
                ) { [weak self] isOn in
                    PluginManager.shared.setDeveloperModeEnabled(isOn)
                    AppState.shared.notifyPluginSettingsChanged()
                    self?.refreshServiceStatusCard()
                    self?.showPage(.developer, preserveScroll: true)
                },
                .toggle(
                    title: GotooL10n.text("prefs.developer.webInspectorTitle", defaultValue: "Allow WKWebView Inspector (Inspect Element)"),
                    subtitle: GotooL10n.text(
                        "prefs.developer.webInspectorSub",
                        defaultValue: "Allow right-click \"Inspect Element\" and Safari Web Inspector debugging in plugin views when Developer Mode is on"),
                    isOn: pluginSettings.enableWebViewInspector
                ) { isOn in
                    AppState.shared.updateSettings { $0.pluginSystem.enableWebViewInspector = isOn }
                    AppState.shared.notifyPluginSettingsChanged()
                },
                .toggle(
                    title: GotooL10n.text("prefs.developer.verboseLogTitle", defaultValue: "Verbose Plugin Runtime Logging"),
                    subtitle: GotooL10n.text(
                        "prefs.developer.verboseLogSub",
                        defaultValue: "Log Bridge messages, permission checks, asset loads, and reloads to the unified system log"),
                    isOn: pluginSettings.verbosePluginLogging
                ) { isOn in
                    AppState.shared.updateSettings { $0.pluginSystem.verbosePluginLogging = isOn }
                    AppState.shared.notifyPluginSettingsChanged()
                },
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.developer.localDirs", defaultValue: "Local Dev Plugin Folders (Hot Reload)"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)
        let addDevPluginBtn = GotooPillButton(
            title: GotooL10n.text("prefs.developer.addLocalDirBtn", defaultValue: "Add Local Folder…"), symbol: "plus", style: .accent)
        addDevPluginBtn.controlSize = .small
        addDevPluginBtn.target = self
        addDevPluginBtn.action = #selector(addLocalDevPluginDirClicked)

        let reloadAllDevBtn = GotooPillButton(
            title: GotooL10n.text("prefs.developer.reloadAllBtn", defaultValue: "Reload All Now"), symbol: "arrow.clockwise", style: .neutral)
        reloadAllDevBtn.controlSize = .small
        reloadAllDevBtn.target = self
        reloadAllDevBtn.action = #selector(reloadPluginsClicked)

        let localDevPlugins = PluginManager.shared.plugins.filter { $0.source == .localDev }
        let localDevDiagnostics = PluginManager.shared.diagnostics.filter { $0.source == .localDev }
        let devSummary: String
        if !pluginSettings.developerModeEnabled {
            devSummary = String(
                format: GotooL10n.text("prefs.developer.devModeOffSummary", defaultValue: "Developer mode is off (%lld folders saved; mounted when enabled)"),
                Int64(pluginSettings.localDevPluginPaths.count))
        } else if pluginSettings.localDevPluginPaths.isEmpty {
            devSummary = GotooL10n.text(
                "prefs.developer.noLocalDirs", defaultValue: "No local plugin folders mounted yet (folder must contain manifest.json or plugin subfolders)")
        } else {
            devSummary =
                String(
                    format: GotooL10n.text("prefs.developer.mountedSummary", defaultValue: "Mounted %lld folders · Loaded %lld dev plugins"),
                    Int64(pluginSettings.localDevPluginPaths.count),
                    Int64(localDevPlugins.count)
                )
                + (localDevDiagnostics.isEmpty
                    ? ""
                    : String(format: GotooL10n.text("prefs.developer.mountedIssuesSuffix", defaultValue: " · %lld issues"), Int64(localDevDiagnostics.count)))
                + String(format: GotooL10n.text("prefs.developer.generationSuffix", defaultValue: " · Gen #%lld"), Int64(PluginManager.shared.reloadGeneration))
        }

        var devPluginRows: [SettingRow] = [
            .action(
                title: GotooL10n.text("prefs.developer.unpackedDirsTitle", defaultValue: "Unpacked Plugin Folders"),
                subtitle: devSummary,
                buttons: [reloadAllDevBtn, addDevPluginBtn]
            )
        ]

        for rawPath in pluginSettings.localDevPluginPaths {
            let stdPath = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).standardizedFileURL.path
            let shortPath = (stdPath as NSString).abbreviatingWithTildeInPath
            let matchedCount = localDevPlugins.filter { $0.rootURL.path == stdPath || $0.rootURL.path.hasPrefix(stdPath + "/") }.count
            let hasDiag = localDevDiagnostics.contains { $0.path == stdPath || $0.path.hasPrefix(stdPath + "/") }
            let statusBadgeText: String
            if !pluginSettings.developerModeEnabled {
                statusBadgeText = GotooL10n.text("prefs.developer.badgePending", defaultValue: "Inactive")
            } else if matchedCount > 0 {
                statusBadgeText = String(format: GotooL10n.text("prefs.developer.badgeLoadedCount", defaultValue: "Loaded %lld"), Int64(matchedCount))
            } else if hasDiag {
                statusBadgeText = GotooL10n.text("prefs.developer.badgeError", defaultValue: "Error")
            } else {
                statusBadgeText = GotooL10n.text("prefs.developer.badgeNoManifest", defaultValue: "No Manifest")
            }

            let devBtnH = DesignTokens.scaledDimension(24)
            let devRowH = max(DesignTokens.scaledDimension(38), devBtnH + 14)
            devPluginRows.append(
                .customView(height: devRowH) { [weak self] rowView, rowW, t in
                    let padX: CGFloat = 14
                    let btnY = max(2, floor((devRowH - devBtnH) / 2))
                    let removeBtn = GotooPillButton(title: GotooL10n.text("prefs.common.remove", defaultValue: "Remove"), style: .destructive)
                    removeBtn.controlSize = .small
                    removeBtn.identifier = NSUserInterfaceItemIdentifier("devpluginremove:\(stdPath)")
                    removeBtn.target = self
                    removeBtn.action = #selector(PreferencesWindowController.removeLocalDevPluginDirClicked(_:))
                    let removeW = max(48, ceil(removeBtn.intrinsicContentSize.width) + 2)
                    removeBtn.frame = NSRect(x: rowW - padX - removeW, y: btnY, width: removeW, height: devBtnH)
                    rowView.addSubview(removeBtn)

                    let revealBtn = GotooPillButton(title: GotooL10n.text("prefs.common.finder", defaultValue: "Finder"), style: .neutral)
                    revealBtn.controlSize = .small
                    revealBtn.identifier = NSUserInterfaceItemIdentifier("devpluginreveal:\(stdPath)")
                    revealBtn.target = self
                    revealBtn.action = #selector(PreferencesWindowController.revealLocalDevPluginDirClicked(_:))
                    let revealW = max(46, ceil(revealBtn.intrinsicContentSize.width) + 2)
                    revealBtn.frame = NSRect(x: removeBtn.frame.minX - 6 - revealW, y: btnY, width: revealW, height: devBtnH)
                    rowView.addSubview(revealBtn)

                    var badgeLeft = revealBtn.frame.minX - 8
                    if let badge = self?.makePreviewBadge(text: statusBadgeText, theme: t) {
                        badgeLeft = revealBtn.frame.minX - 8 - badge.width
                        badge.view.frame = NSRect(
                            x: badgeLeft,
                            y: max(2, floor((devRowH - badge.view.frame.height) / 2)),
                            width: badge.width,
                            height: badge.view.frame.height
                        )
                        rowView.addSubview(badge.view)
                    }

                    let pathLbl = NSTextField.gotooOpticallyCenteredLabel(shortPath, font: DesignTokens.fontMonoDigits(11.5))
                    pathLbl.textColor = t.inkPrimary
                    pathLbl.lineBreakMode = .byTruncatingMiddle
                    pathLbl.toolTip = stdPath
                    pathLbl.frame = NSRect(x: padX, y: 0, width: max(80, badgeLeft - padX - 8), height: devRowH)
                    rowView.addSubview(pathLbl)
                }
            )
        }
        y = addSettingGroup(devPluginRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        y = addSectionHeading(
            GotooL10n.text("prefs.section.serviceHub.dataAndMcp", defaultValue: "Data Folders & MCP Diagnostics"), to: doc, x: cardX, y: y, width: cardW,
            theme: theme)

        let openSupportBtn = GotooPillButton(title: GotooL10n.text("prefs.serviceHub.btn.configDir", defaultValue: "Config Folder"), style: .neutral)
        openSupportBtn.controlSize = .small
        openSupportBtn.identifier = NSUserInterfaceItemIdentifier("datadir:support")
        openSupportBtn.target = self
        openSupportBtn.action = #selector(openSupportSubdirClicked(_:))

        let openPluginsDirBtn = GotooPillButton(title: GotooL10n.text("prefs.developer.btn.pluginsDir", defaultValue: "Plugins Folder"), style: .neutral)
        openPluginsDirBtn.controlSize = .small
        openPluginsDirBtn.identifier = NSUserInterfaceItemIdentifier("datadir:plugins")
        openPluginsDirBtn.target = self
        openPluginsDirBtn.action = #selector(openSupportSubdirClicked(_:))

        let openPluginDataDirBtn = GotooPillButton(title: GotooL10n.text("prefs.developer.btn.pluginDataDir", defaultValue: "Plugin Data"), style: .neutral)
        openPluginDataDirBtn.controlSize = .small
        openPluginDataDirBtn.identifier = NSUserInterfaceItemIdentifier("datadir:plugindata")
        openPluginDataDirBtn.target = self
        openPluginDataDirBtn.action = #selector(openSupportSubdirClicked(_:))

        let openIndexDirBtn = GotooPillButton(title: GotooL10n.text("prefs.serviceHub.btn.indexDir", defaultValue: "Semantic Index"), style: .neutral)
        openIndexDirBtn.controlSize = .small
        openIndexDirBtn.identifier = NSUserInterfaceItemIdentifier("datadir:index")
        openIndexDirBtn.target = self
        openIndexDirBtn.action = #selector(openSupportSubdirClicked(_:))

        let openPendingDirBtn = GotooPillButton(title: GotooL10n.text("prefs.serviceHub.btn.mcpPending", defaultValue: "MCP Pending"), style: .neutral)
        openPendingDirBtn.controlSize = .small
        openPendingDirBtn.identifier = NSUserInterfaceItemIdentifier("datadir:pending")
        openPendingDirBtn.target = self
        openPendingDirBtn.action = #selector(openSupportSubdirClicked(_:))

        let openAIBtn = GotooPillButton(
            title: GotooL10n.text("prefs.serviceHub.openAI", defaultValue: "AI & Intelligence…"), symbol: "sparkles", style: .neutral)
        openAIBtn.controlSize = .small
        openAIBtn.target = self
        openAIBtn.action = #selector(openAIPageFromHubClicked)

        let exportDiagBtn = GotooPillButton(
            title: GotooL10n.text("prefs.serviceHub.btn.exportDiag", defaultValue: "Export Diagnostics…"), symbol: "square.and.arrow.up", style: .neutral)
        exportDiagBtn.controlSize = .small
        exportDiagBtn.target = self
        exportDiagBtn.action = #selector(exportDiagnosticsClicked)

        y = addSettingGroup(
            [
                .action(
                    title: GotooL10n.text("prefs.developer.row.dataDirs", defaultValue: "Config, Plugins & Data Folders"),
                    subtitle: (SettingsStore.defaultDirectory.path as NSString).abbreviatingWithTildeInPath,
                    buttons: [openPluginDataDirBtn, openPluginsDirBtn, openSupportBtn]
                ),
                .action(
                    title: GotooL10n.text("prefs.developer.row.indexAndPending", defaultValue: "Semantic Index & Pending Change Proposals"),
                    subtitle: GotooL10n.text(
                        "prefs.developer.row.indexAndPendingSub",
                        defaultValue: "Open the local search index and pending change proposals from external AI tools in Finder"
                    ),
                    buttons: [openPendingDirBtn, openIndexDirBtn]
                ),
                .action(
                    title: GotooL10n.text("prefs.developer.row.mcpCmd", defaultValue: "Local AI Connector Command (MCP)"),
                    subtitle: GotooL10n.text(
                        "prefs.developer.row.mcpCmdSub",
                        defaultValue: "Copy the ready-to-use local command configuration for external AI clients"
                    ),
                    buttons: [openAIBtn]
                ),
                .action(
                    title: GotooL10n.text("prefs.serviceHub.row.diagBundle", defaultValue: "System & Log Diagnostic Bundle"),
                    subtitle: GotooL10n.text(
                        "prefs.developer.row.diagBundleSub",
                        defaultValue: "Export app version, macOS environment, recent logs, and redacted config summary (no secrets or raw paths)"),
                    buttons: [exportDiagBtn]
                ),
            ], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        return y
    }

    // MARK: - 页签：快捷键编辑器

    private func buildShortcutsPage(in container: NSView, width: CGFloat, topY: CGFloat, theme: ResolvedTheme) {
        let presetLabelText = GotooL10n.text("prefs.shortcuts.presetLabel", defaultValue: "Keymap Preset")
        shortcutPresetLabel.stringValue = presetLabelText
        shortcutPresetLabel.font = DesignTokens.fontMedium(12)
        shortcutPresetLabel.textColor = theme.inkSecondary
        shortcutPresetSeg.configure(titles: ShortcutPreset.allCases.map(\.localizedTitle))
        shortcutPresetSeg.selectedIndex = ShortcutPreset.allCases.firstIndex(of: AppState.shared.settings.shortcutPreset) ?? 0
        shortcutPresetSeg.identifier = NSUserInterfaceItemIdentifier("prefs.shortcuts.presetSeg")
        shortcutPresetSeg.setAccessibilityLabel(presetLabelText)
        shortcutSearchField.textField.identifier = NSUserInterfaceItemIdentifier("prefs.shortcuts.searchField")
        resetShortcutsBtn.identifier = NSUserInterfaceItemIdentifier("prefs.shortcuts.resetAllBtn")
        GotooAccessibilityHelpers.associateLabel(shortcutPresetLabel, with: shortcutPresetSeg, fallbackLabel: presetLabelText)
        shortcutPresetSeg.onSelect = { [weak self] idx in
            guard let preset = ShortcutPreset.allCases[safe: idx] else { return }
            self?.stopShortcutRecording()
            self?.pendingConflict = nil
            AppState.shared.setShortcutPreset(preset)
            self?.showPage(.shortcuts)
        }
        shortcutPresetSeg.applyTheme()
        let presetH = max(DesignTokens.scaledDimension(26), ceil(shortcutPresetSeg.intrinsicContentSize.height))
        let presetW = min(max(180, ceil(shortcutPresetSeg.intrinsicContentSize.width)), max(180, width - 48))
        let presetY = topY - presetH
        let presetLabelW = max(80, width - 48 - presetW - 10)
        shortcutPresetLabel.frame = NSRect(x: 24, y: presetY, width: presetLabelW, height: presetH)
        shortcutPresetLabel.autoresizingMask = [.width, .minYMargin]
        container.addSubview(shortcutPresetLabel)

        shortcutPresetSeg.frame = NSRect(x: width - 24 - presetW, y: presetY, width: presetW, height: presetH)
        shortcutPresetSeg.autoresizingMask = [.minXMargin, .minYMargin]
        container.addSubview(shortcutPresetSeg)

        let searchH = DesignTokens.scaledDimension(26)
        let searchY = presetY - 8 - searchH
        shortcutSearchField.placeholderString = GotooL10n.text("prefs.shortcuts.searchPlaceholder", defaultValue: "Search commands, categories, or shortcuts")
        shortcutSearchField.onTextChanged = { [weak self] _ in
            self?.refreshShortcutsFilter()
        }
        shortcutSearchField.applyTheme()
        resetShortcutsBtn.controlSize = .small
        resetShortcutsBtn.target = self
        resetShortcutsBtn.action = #selector(resetAllShortcutsClicked)
        resetShortcutsBtn.applyTheme()
        let resetShortcutsW = max(102, ceil(resetShortcutsBtn.intrinsicContentSize.width) + 8)

        shortcutSearchField.frame = NSRect(x: 24, y: searchY, width: max(140, width - 58 - resetShortcutsW), height: searchH)
        shortcutSearchField.autoresizingMask = [.width, .minYMargin]
        container.addSubview(shortcutSearchField)

        resetShortcutsBtn.frame = NSRect(x: width - 24 - resetShortcutsW, y: searchY, width: resetShortcutsW, height: searchH)
        resetShortcutsBtn.autoresizingMask = [.minXMargin, .minYMargin]
        container.addSubview(resetShortcutsBtn)

        if shortcutsTable.tableColumns.isEmpty {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("shortcut"))
            col.resizingMask = .autoresizingMask
            shortcutsTable.addTableColumn(col)
            shortcutsTable.style = .plain
            shortcutsTable.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
            shortcutsTable.headerView = nil
            shortcutsTable.rowHeight = DesignTokens.scaledRowHeight(32)
            shortcutsTable.intercellSpacing = NSSize(width: 0, height: 1)
            shortcutsTable.selectionHighlightStyle = .none
            shortcutsTable.backgroundColor = .clear
            shortcutsTable.dataSource = self
            shortcutsTable.delegate = self
            GotooAccessibilityHelpers.labelTable(
                shortcutsTable,
                label: GotooL10n.text("prefs.accessibility.shortcutsList", defaultValue: "Shortcuts List")
            )
        } else {
            shortcutsTable.rowHeight = DesignTokens.scaledRowHeight(32)
        }

        let conflictBannerH = DesignTokens.scaledDimension(30)
        conflictBanner.isHidden = (pendingConflict == nil)
        conflictBanner.cornerRadius = DesignTokens.radiusControl
        conflictBanner.borderWidth = 0.75
        conflictBanner.backgroundColor = theme.warning.withAlphaComponent(0.14)
        conflictBanner.borderColor = theme.warning.withAlphaComponent(0.55)
        conflictBanner.frame = NSRect(x: 24, y: 14, width: width - 48, height: conflictBannerH)
        conflictBanner.autoresizingMask = [.width, .maxYMargin]
        conflictIcon.tintColor = theme.warning
        conflictIcon.frame = NSRect(x: 10, y: 0, width: 16, height: conflictBannerH)
        conflictLabel.font = DesignTokens.fontSmall(11.5)
        conflictLabel.textColor = theme.inkPrimary
        conflictLabel.lineBreakMode = .byTruncatingTail
        let conflictBtnH = DesignTokens.scaledDimension(20)
        let conflictBtnY = floor((conflictBannerH - conflictBtnH) / 2)
        conflictOverrideBtn.controlSize = .mini
        conflictOverrideBtn.font = DesignTokens.fontMedium(10.5)
        conflictOverrideBtn.target = self
        conflictOverrideBtn.action = #selector(confirmConflictOverride)
        conflictOverrideBtn.applyTheme()
        conflictCancelBtn.controlSize = .mini
        conflictCancelBtn.font = DesignTokens.fontMedium(10.5)
        conflictCancelBtn.target = self
        conflictCancelBtn.action = #selector(cancelConflictOverride)
        conflictCancelBtn.applyTheme()
        let bannerW = width - 48
        let cancelW = max(54, ceil(conflictCancelBtn.intrinsicContentSize.width) + 6)
        let overrideW = max(68, ceil(conflictOverrideBtn.intrinsicContentSize.width) + 6)
        let cancelX = bannerW - 8 - cancelW
        let overrideX = cancelX - 6 - overrideW
        conflictCancelBtn.frame = NSRect(x: cancelX, y: conflictBtnY, width: cancelW, height: conflictBtnH)
        conflictOverrideBtn.frame = NSRect(x: overrideX, y: conflictBtnY, width: overrideW, height: conflictBtnH)
        conflictLabel.frame = NSRect(x: 30, y: 0, width: max(100, overrideX - 36), height: conflictBannerH)
        conflictBanner.subviews.forEach { $0.removeFromSuperview() }
        conflictBanner.addSubview(conflictIcon)
        conflictBanner.addSubview(conflictLabel)
        conflictBanner.addSubview(conflictOverrideBtn)
        conflictBanner.addSubview(conflictCancelBtn)
        container.addSubview(conflictBanner)

        shortcutsContainer.cornerRadius = DesignTokens.radiusPanel
        shortcutsContainer.borderWidth = DesignTokens.strokeHairline
        shortcutsContainer.backgroundColor = theme.surfaceRaised
        shortcutsContainer.borderColor =
            theme.isDark
            ? theme.strokeStrong.withAlphaComponent(0.42)
            : theme.hairline.scalingAlpha(by: 0.90)
        shortcutsContainer.autoresizingMask = [.width, .height]
        container.addSubview(shortcutsContainer)
        layoutShortcutsPageControls(width: width, topY: topY)

        shortcutsScroll.frame = NSRect(x: 0, y: 1, width: shortcutsContainer.bounds.width, height: max(20, shortcutsContainer.bounds.height - 2))
        shortcutsScroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 12, right: 0)
        shortcutsScroll.autoresizingMask = [.width, .height]
        shortcutsScroll.documentView = shortcutsTable
        shortcutsScroll.hasVerticalScroller = true
        shortcutsScroll.drawsBackground = false
        shortcutsScroll.borderType = .noBorder
        shortcutsScroll.applyThemeToScrollers()
        shortcutsContainer.subviews.forEach { $0.removeFromSuperview() }
        shortcutsContainer.addSubview(shortcutsScroll)

        shortcutsBottomFade.baseColor = theme.surfaceRaised
        shortcutsBottomFade.frame = NSRect(x: 1, y: 1, width: max(0, shortcutsContainer.bounds.width - 2), height: 18)
        shortcutsBottomFade.autoresizingMask = [.width, .maxYMargin]
        shortcutsContainer.addSubview(shortcutsBottomFade)
        let contentW = max(200, shortcutsScroll.contentSize.width)
        if let col = shortcutsTable.tableColumns.first {
            col.width = contentW
        }
        shortcutsTable.frame.size.width = contentW
        refreshShortcutsFilter()
        shortcutsTable.layoutSubtreeIfNeeded()
        for r in 0..<shortcutsTable.numberOfRows {
            shortcutsTable.view(atColumn: 0, row: r, makeIfNecessary: false)?.needsLayout = true
        }
    }

    // MARK: - 声明式设置分组构建器

    private enum SettingRow {
        case toggle(title: String, subtitle: String?, isOn: Bool, isEnabled: Bool = true, badgeText: String? = nil, onChange: (Bool) -> Void)
        case segmented(
            title: String,
            subtitle: String?,
            titles: [String],
            selectedIndex: Int,
            isEnabled: Bool = true,
            badgeText: String? = nil,
            onChange: (Int) -> Void
        )
        case popup(title: String, subtitle: String?, items: [String], selectedIndex: Int, disabledIndices: Set<Int> = [], onSelect: (Int, String) -> Void)
        case textField(title: String, subtitle: String?, field: GotooCapsuleTextField, badgeText: String? = nil)
        case action(title: String, subtitle: String?, buttons: [GotooPillButton], badgeText: String? = nil)
        case statusAction(title: String, statusLabel: NSTextField, buttons: [GotooPillButton])
        case info(title: String, subtitle: String?, valueText: String)
        case customView(height: CGFloat, build: (NSView, CGFloat, ResolvedTheme) -> Void)
    }

    private struct RowLayoutMetrics {
        let rowHeight: CGFloat
        let titleFrame: NSRect
        let subtitleFrame: NSRect?
        let titleWraps: Bool
        let subtitleWraps: Bool
        let usesCenteredSingleLineTitle: Bool

        func centeredY(forControlHeight height: CGFloat) -> CGFloat {
            max(2, floor((rowHeight - height) / 2))
        }
    }

    private static func measuredTextHeight(
        _ text: String,
        font: NSFont,
        width: CGFloat,
        maxLines: Int,
        baseLineHeight: CGFloat
    ) -> (height: CGFloat, wraps: Bool) {
        let singleLineH = max(
            DesignTokens.scaledDimension(baseLineHeight),
            ceil((text as NSString).size(withAttributes: [.font: font]).height)
        )
        guard !text.isEmpty else { return (0, false) }
        let effectiveWidth = max(40, width)
        let singleLineW = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let allowsWrap = (maxLines == 0 || maxLines > 1)
        let wraps = allowsWrap && singleLineW > effectiveWidth - 2
        guard wraps else {
            return (singleLineH, false)
        }
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: effectiveWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        var measuredH = max(singleLineH, ceil(rect.height) + 2)
        if maxLines > 0 {
            measuredH = min(measuredH, singleLineH * CGFloat(maxLines) + 2)
        }
        return (measuredH, true)
    }

    private static func configureWrappingLabel(
        _ label: NSTextField,
        wraps: Bool,
        maxWidth: CGFloat
    ) {
        label.usesSingleLineMode = !wraps
        label.cell?.wraps = wraps
        label.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        label.maximumNumberOfLines = wraps ? 0 : 1
        label.preferredMaxLayoutWidth = maxWidth
    }

    private static func makeWrappingLabel(
        _ text: String,
        font: NSFont,
        color: NSColor,
        wraps: Bool,
        maxWidth: CGFloat
    ) -> NSTextField {
        let label = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        configureWrappingLabel(label, wraps: wraps, maxWidth: maxWidth)
        return label
    }

    private func computeRowLayoutMetrics(
        title: String,
        subtitle: String?,
        x: CGFloat,
        textW: CGFloat,
        baseMinRowH: CGFloat,
        minControlH: CGFloat,
        allowTitleWrap: Bool = true,
        allowSubtitleWrap: Bool = true,
        titleFont: NSFont? = nil,
        subtitleFont: NSFont? = nil
    ) -> RowLayoutMetrics {
        let resolvedTitleFont = titleFont ?? DesignTokens.fontBody(13)
        let resolvedSubFont = subtitleFont ?? DesignTokens.fontSmall(11)
        let hasSub = (subtitle?.isEmpty == false)
        let titleMeasured = Self.measuredTextHeight(
            title,
            font: resolvedTitleFont,
            width: textW,
            maxLines: allowTitleWrap ? 0 : 1,
            baseLineHeight: 17
        )
        let subMeasured: (height: CGFloat, wraps: Bool) =
            hasSub
            ? Self.measuredTextHeight(
                subtitle ?? "",
                font: resolvedSubFont,
                width: textW,
                maxLines: allowSubtitleWrap ? 0 : 1,
                baseLineHeight: 15
            )
            : (0, false)
        let gap: CGFloat = hasSub ? 2 : 0
        let blockH = titleMeasured.height + gap + subMeasured.height
        let verticalPad: CGFloat = (hasSub || titleMeasured.wraps) ? 8 : 6
        let scaledMinRowH = DesignTokens.scaledDimension(baseMinRowH)
        let rowH = max(scaledMinRowH, max(blockH + verticalPad * 2, minControlH + 12))

        if !hasSub && !titleMeasured.wraps {
            return RowLayoutMetrics(
                rowHeight: rowH,
                titleFrame: NSRect(x: x, y: 0, width: textW, height: rowH),
                subtitleFrame: nil,
                titleWraps: false,
                subtitleWraps: false,
                usesCenteredSingleLineTitle: true
            )
        }

        let topY = max(verticalPad, floor((rowH - blockH) / 2))
        let titleFrame = NSRect(x: x, y: topY, width: textW, height: titleMeasured.height)
        let subtitleFrame: NSRect? =
            hasSub
            ? NSRect(x: x, y: topY + titleMeasured.height + gap, width: textW, height: subMeasured.height)
            : nil
        return RowLayoutMetrics(
            rowHeight: rowH,
            titleFrame: titleFrame,
            subtitleFrame: subtitleFrame,
            titleWraps: titleMeasured.wraps,
            subtitleWraps: subMeasured.wraps,
            usesCenteredSingleLineTitle: false
        )
    }

    private func computeStackedButtonFrames(
        buttons: [GotooPillButton],
        minButtonWidth: CGFloat,
        startX: CGFloat,
        startY: CGFloat,
        maxWidth: CGFloat
    ) -> (frames: [NSRect], totalHeight: CGFloat) {
        guard !buttons.isEmpty else { return ([], 0) }
        var frames: [NSRect] = []
        var curX = startX
        var curY = startY
        var lineH: CGFloat = 0
        let maxRight = startX + maxWidth

        for btn in buttons {
            let sz = btn.intrinsicContentSize
            let btnW = min(maxWidth, max(minButtonWidth, ceil(sz.width) + 4))
            let btnH = max(DesignTokens.scaledDimension(26), ceil(sz.height))
            if curX > startX && curX + btnW > maxRight {
                curX = startX
                curY += lineH + 6
                lineH = 0
            }
            frames.append(NSRect(x: curX, y: curY, width: btnW, height: btnH))
            curX += btnW + 8
            lineH = max(lineH, btnH)
        }
        return (frames, (curY - startY) + lineH)
    }

    private func scaledManageRowHeight(
        title: String,
        subtitle: String,
        width: CGFloat,
        hasSwatch: Bool,
        extraTrailingWidth: CGFloat = 0
    ) -> CGFloat {
        let padX: CGFloat = 14
        let delSize = max(24, DesignTokens.scaledDimension(24))
        let swW: CGFloat = 36
        let textX: CGFloat = hasSwatch ? 32 : padX
        let trailingReserve = delSize + 10 + swW + 10 + extraTrailingWidth
        let textW = max(100, width - textX - padX - trailingReserve)
        return computeRowLayoutMetrics(
            title: title,
            subtitle: subtitle,
            x: textX,
            textW: textW,
            baseMinRowH: 46,
            minControlH: max(20, delSize),
            allowSubtitleWrap: true
        ).rowHeight
    }

    private func makePreviewBadge(text: String, theme: ResolvedTheme) -> (view: BackgroundView, width: CGFloat) {
        let lbl = NSTextField.gotooOpticallyCenteredLabel(
            text,
            font: DesignTokens.fontMedium(10.5),
            alignment: .center
        )
        lbl.textColor = theme.inkSecondary
        let badgeW = max(46, ceil(lbl.intrinsicContentSize.width) + 12)
        let badgeH = DesignTokens.scaledDimension(18)
        let pill = BackgroundView(frame: NSRect(x: 0, y: 0, width: badgeW, height: badgeH))
        pill.backgroundColor = theme.controlBg
        pill.borderColor = theme.hairline
        pill.borderWidth = DesignTokens.strokeHairline
        pill.cornerRadius = badgeH / 2
        lbl.frame = NSRect(x: 0, y: 0, width: badgeW, height: badgeH)
        pill.addSubview(lbl)
        return (pill, badgeW)
    }

    private func addSectionHeading(_ title: String, to doc: NSView, x: CGFloat, y: CGFloat, width: CGFloat, theme: ResolvedTheme) -> CGFloat {
        sectionYOffsets[title] = y
        currentBuildingSectionTitle = title
        let headingH = max(15, ceil(15 * DesignTokens.activeTextScale))
        let lbl = NSTextField(labelWithString: title)
        lbl.font = DesignTokens.fontSmall(11.5)
        lbl.textColor = theme.inkSecondary
        lbl.frame = NSRect(x: x + 4, y: y, width: width - 8, height: headingH)
        doc.addSubview(lbl)
        return y + headingH + 3
    }

    private func makeGroupBox(x: CGFloat, y: CGFloat, width: CGFloat, theme: ResolvedTheme) -> FlippedSettingsGroupBoxView {
        let box = FlippedSettingsGroupBoxView(frame: NSRect(x: x, y: y, width: width, height: 40))
        box.cornerRadius = DesignTokens.radiusPanel
        box.borderWidth = DesignTokens.strokeHairline
        box.backgroundColor = theme.surfaceRaised
        box.borderColor =
            theme.isDark
            ? theme.strokeStrong.withAlphaComponent(0.42)
            : theme.hairline.scalingAlpha(by: 0.90)
        return box
    }

    private func addSettingGroup(_ rows: [SettingRow], to doc: NSView, x: CGFloat, y: CGFloat, width: CGFloat, theme: ResolvedTheme) -> CGFloat {
        guard !rows.isEmpty else { return y }
        let groupBox = makeGroupBox(x: x, y: y, width: width, theme: theme)
        var curY: CGFloat = 0

        for (idx, row) in rows.enumerated() {
            let rowH = buildSettingRow(row, in: groupBox, y: curY, width: width, theme: theme)
            curY += rowH
            if idx < rows.count - 1 {
                let line = HairlineView(frame: NSRect(x: 14, y: curY - 0.5, width: width - 28, height: 0.5))
                line.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.15 : 0.75)
                groupBox.addSubview(line)
            }
        }

        groupBox.frame.size.height = curY
        doc.addSubview(groupBox)
        if let secTitle = currentBuildingSectionTitle {
            sectionGroupBoxes[secTitle] = groupBox
            currentBuildingSectionTitle = nil
        }
        return y + curY + 11
    }

    private func buildSettingRow(_ row: SettingRow, in container: NSView, y: CGFloat, width: CGFloat, theme: ResolvedTheme) -> CGFloat {
        let padX: CGFloat = 14
        switch row {
        case .toggle(let title, let subtitle, let isOn, let isEnabled, let badgeText, let onChange):
            let badge = badgeText.map { makePreviewBadge(text: $0, theme: theme) }
            let badgeReserve: CGFloat = badge.map { $0.width + 8 } ?? 0
            let textW = max(120, width - padX * 2 - 48 - badgeReserve)
            let hasSub = (subtitle?.isEmpty == false)
            let swH: CGFloat = 20
            let minCtrlH = max(swH, badge?.view.frame.height ?? 0)
            let metrics = computeRowLayoutMetrics(
                title: title,
                subtitle: subtitle,
                x: padX,
                textW: textW,
                baseMinRowH: hasSub ? 50 : 38,
                minControlH: minCtrlH
            )
            let rowH = metrics.rowHeight
            let sw = GotooToggleSwitch(isOn: isOn, onToggle: onChange)
            sw.isEnabled = isEnabled
            sw.setAccessibilityLabel(title)
            assignDeterministicIdentifier(to: sw, kind: "toggle", key: title)
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                let swX = width - padX - 36
                sw.frame = NSRect(x: swX, y: metrics.centeredY(forControlHeight: swH), width: 36, height: swH)
                rowView.addSubview(sw)
                if let badge {
                    badge.view.frame = NSRect(
                        x: swX - 8 - badge.width,
                        y: metrics.centeredY(forControlHeight: badge.view.frame.height),
                        width: badge.width,
                        height: badge.view.frame.height
                    )
                    rowView.addSubview(badge.view)
                }
                let titleLbl = addRowLabelsFlipped(
                    title: title,
                    subtitle: subtitle,
                    metrics: metrics,
                    in: rowView,
                    theme: theme
                )
                GotooAccessibilityHelpers.associateLabel(titleLbl, with: sw, fallbackLabel: title)
            }

        case .segmented(let title, let subtitle, let titles, let selectedIndex, let isEnabled, let badgeText, let onChange):
            let seg = GotooSegmentedPill(titles: titles)
            seg.setAccessibilityLabel(title)
            seg.selectedIndex = max(0, min(max(0, titles.count - 1), selectedIndex))
            seg.isEnabled = isEnabled
            seg.onSelect = onChange
            assignDeterministicIdentifier(to: seg, kind: "segmented", key: title)
            let badge = badgeText.map { makePreviewBadge(text: $0, theme: theme) }
            let naturalSegW = seg.intrinsicContentSize.width
            let segH = max(DesignTokens.scaledDimension(26), ceil(seg.intrinsicContentSize.height))
            let hasSub = (subtitle?.isEmpty == false)

            // 宽分段（如 5 项视图 / 6 项并发 / 4 项冲突）拆成三层：标题 -> 说明 -> 分段条
            if naturalSegW > width * 0.48 {
                let textW = max(140, width - padX * 2)
                let titleW = max(100, textW - (badge.map { $0.width + 8 } ?? 0))
                let titleFont = DesignTokens.fontBody(13)
                let subFont = DesignTokens.fontSmall(11)
                let titleMeasured = Self.measuredTextHeight(title, font: titleFont, width: titleW, maxLines: 0, baseLineHeight: 17)
                let subMeasured: (height: CGFloat, wraps: Bool) =
                    hasSub
                    ? Self.measuredTextHeight(subtitle ?? "", font: subFont, width: textW, maxLines: 0, baseLineHeight: 15)
                    : (0, false)
                let topPad: CGFloat = 10
                let titleY = topPad
                let subY = titleY + titleMeasured.height + 2
                let segY = hasSub ? (subY + subMeasured.height + 8) : (titleY + titleMeasured.height + 6)
                let rowH = max(DesignTokens.scaledDimension(hasSub ? 80 : 64), segY + segH + 10)
                return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                    let titleLbl = Self.makeWrappingLabel(
                        title,
                        font: titleFont,
                        color: theme.inkPrimary,
                        wraps: titleMeasured.wraps,
                        maxWidth: titleW
                    )
                    titleLbl.frame = NSRect(x: padX, y: titleY, width: titleW, height: titleMeasured.height)
                    rowView.addSubview(titleLbl)

                    if let badge {
                        let badgeY = titleY + max(0, floor((titleMeasured.height - badge.view.frame.height) / 2))
                        badge.view.frame = NSRect(
                            x: width - padX - badge.width,
                            y: badgeY,
                            width: badge.width,
                            height: badge.view.frame.height
                        )
                        rowView.addSubview(badge.view)
                    }

                    if let subtitle, !subtitle.isEmpty {
                        let subLbl = Self.makeWrappingLabel(
                            subtitle,
                            font: subFont,
                            color: theme.inkTertiary,
                            wraps: subMeasured.wraps,
                            maxWidth: textW
                        )
                        subLbl.frame = NSRect(x: padX, y: subY, width: textW, height: subMeasured.height)
                        rowView.addSubview(subLbl)
                    }

                    let segW = min(width - padX * 2, max(naturalSegW + 18, 280))
                    seg.frame = NSRect(x: padX, y: segY, width: segW, height: segH)
                    rowView.addSubview(seg)
                    GotooAccessibilityHelpers.associateLabel(titleLbl, with: seg, fallbackLabel: title)
                }
            } else {
                let segW = min(width * 0.52, naturalSegW)
                let badgeReserve: CGFloat = badge.map { $0.width + 8 } ?? 0
                let textW = max(100, width - padX * 2 - segW - 14 - badgeReserve)
                let minCtrlH = max(segH, badge?.view.frame.height ?? 0)
                let metrics = computeRowLayoutMetrics(
                    title: title,
                    subtitle: subtitle,
                    x: padX,
                    textW: textW,
                    baseMinRowH: hasSub ? 52 : 40,
                    minControlH: minCtrlH
                )
                let rowH = metrics.rowHeight
                return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                    let segX = width - padX - segW
                    seg.frame = NSRect(x: segX, y: metrics.centeredY(forControlHeight: segH), width: segW, height: segH)
                    rowView.addSubview(seg)
                    if let badge {
                        badge.view.frame = NSRect(
                            x: segX - 8 - badge.width,
                            y: metrics.centeredY(forControlHeight: badge.view.frame.height),
                            width: badge.width,
                            height: badge.view.frame.height
                        )
                        rowView.addSubview(badge.view)
                    }
                    let titleLbl = addRowLabelsFlipped(
                        title: title,
                        subtitle: subtitle,
                        metrics: metrics,
                        in: rowView,
                        theme: theme
                    )
                    GotooAccessibilityHelpers.associateLabel(titleLbl, with: seg, fallbackLabel: title)
                }
            }

        case .popup(let title, let subtitle, let items, let selectedIndex, let disabledIndices, let onSelect):
            let pop = GotooPopUpButton(frame: .zero)
            pop.setItems(items, selectedIndex: selectedIndex, disabledIndices: disabledIndices)
            pop.onSelect = onSelect
            assignDeterministicIdentifier(to: pop, kind: "popup", key: title)
            let popH = max(DesignTokens.scaledDimension(26), ceil(pop.intrinsicContentSize.height))
            let popW: CGFloat = min(268, floor(width * 0.50))
            let textW = max(100, width - padX * 2 - popW - 14)
            let hasSub = (subtitle?.isEmpty == false)
            let metrics = computeRowLayoutMetrics(
                title: title,
                subtitle: subtitle,
                x: padX,
                textW: textW,
                baseMinRowH: hasSub ? 54 : 42,
                minControlH: popH
            )
            let rowH = metrics.rowHeight
            pop.frame = NSRect(x: width - padX - popW, y: metrics.centeredY(forControlHeight: popH), width: popW, height: popH)
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                rowView.addSubview(pop)
                let titleLbl = addRowLabelsFlipped(
                    title: title,
                    subtitle: subtitle,
                    metrics: metrics,
                    in: rowView,
                    theme: theme
                )
                GotooAccessibilityHelpers.associateLabel(titleLbl, with: pop, fallbackLabel: title)
            }

        case .textField(let title, let subtitle, let field, let badgeText):
            assignDeterministicIdentifier(to: field.textField, kind: "textField", key: title)
            let badge = badgeText.map { makePreviewBadge(text: $0, theme: theme) }
            let fieldH = max(DesignTokens.scaledDimension(28), ceil(field.intrinsicContentSize.height))
            let hasSub = (subtitle?.isEmpty == false)
            if hasSub {
                let textW = max(140, width - padX * 2)
                let titleW = max(100, textW - (badge.map { $0.width + 8 } ?? 0))
                let titleFont = DesignTokens.fontBody(13)
                let subFont = DesignTokens.fontSmall(11)
                let titleMeasured = Self.measuredTextHeight(title, font: titleFont, width: titleW, maxLines: 0, baseLineHeight: 17)
                let subMeasured = Self.measuredTextHeight(subtitle ?? "", font: subFont, width: textW, maxLines: 0, baseLineHeight: 15)
                let titleY: CGFloat = 10
                let fieldY = titleY + titleMeasured.height + 5
                let subY = fieldY + fieldH + 5
                let rowH = max(DesignTokens.scaledDimension(88), subY + subMeasured.height + 8)
                return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                    let lbl = Self.makeWrappingLabel(
                        title,
                        font: titleFont,
                        color: theme.inkPrimary,
                        wraps: titleMeasured.wraps,
                        maxWidth: titleW
                    )
                    lbl.frame = NSRect(x: padX, y: titleY, width: titleW, height: titleMeasured.height)
                    rowView.addSubview(lbl)

                    if let badge {
                        let badgeY = titleY + max(0, floor((titleMeasured.height - badge.view.frame.height) / 2))
                        badge.view.frame = NSRect(
                            x: width - padX - badge.width,
                            y: badgeY,
                            width: badge.width,
                            height: badge.view.frame.height
                        )
                        rowView.addSubview(badge.view)
                    }

                    field.frame = NSRect(x: padX, y: fieldY, width: textW, height: fieldH)
                    rowView.addSubview(field)
                    GotooAccessibilityHelpers.associateLabel(lbl, with: field, fallbackLabel: title)

                    if let subtitle, !subtitle.isEmpty {
                        let sub = Self.makeWrappingLabel(
                            subtitle,
                            font: subFont,
                            color: theme.inkTertiary,
                            wraps: subMeasured.wraps,
                            maxWidth: textW
                        )
                        sub.frame = NSRect(x: padX, y: subY, width: textW, height: subMeasured.height)
                        rowView.addSubview(sub)
                    }
                }
            } else {
                let labelFont = DesignTokens.fontBody(12.5)
                let naturalLabelW = ceil((title as NSString).size(withAttributes: [.font: labelFont]).width) + 8
                let labelW = min(floor(width * 0.42), max(156, naturalLabelW))
                let fieldX = padX + labelW + 6
                let titleMeasured = Self.measuredTextHeight(title, font: labelFont, width: labelW, maxLines: 0, baseLineHeight: 17)
                let rowH = max(DesignTokens.scaledDimension(42), max(fieldH + 14, titleMeasured.height + 12))
                return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                    let lbl: NSTextField
                    if titleMeasured.wraps {
                        let wrapping = Self.makeWrappingLabel(
                            title,
                            font: labelFont,
                            color: theme.inkPrimary,
                            wraps: true,
                            maxWidth: labelW
                        )
                        wrapping.frame = NSRect(x: padX, y: max(6, floor((rowH - titleMeasured.height) / 2)), width: labelW, height: titleMeasured.height)
                        lbl = wrapping
                    } else {
                        let single = NSTextField.gotooOpticallyCenteredLabel(title, font: labelFont)
                        single.textColor = theme.inkPrimary
                        single.frame = NSRect(x: padX, y: 0, width: labelW, height: rowH)
                        lbl = single
                    }
                    rowView.addSubview(lbl)

                    field.frame = NSRect(
                        x: fieldX,
                        y: max(4, floor((rowH - fieldH) / 2)),
                        width: max(120, width - fieldX - padX),
                        height: fieldH
                    )
                    rowView.addSubview(field)
                    GotooAccessibilityHelpers.associateLabel(lbl, with: field, fallbackLabel: title)
                }
            }

        case .action(let title, let subtitle, let buttons, let badgeText):
            for btn in buttons {
                let btnKey = btn.title.isEmpty ? (btn.accessibilityLabel() ?? "btn") : btn.title
                assignDeterministicIdentifier(to: btn, kind: "button", key: "\(title).\(btnKey)")
            }
            let badge = badgeText.map { makePreviewBadge(text: $0, theme: theme) }
            var usedBtnW: CGFloat = 0
            var maxBtnH: CGFloat = DesignTokens.scaledDimension(26)
            for btn in buttons {
                let sz = btn.intrinsicContentSize
                let btnW = max(68, ceil(sz.width) + 4)
                let btnH = max(DesignTokens.scaledDimension(26), ceil(sz.height))
                usedBtnW += btnW + 8
                maxBtnH = max(maxBtnH, btnH)
            }
            if let badge {
                usedBtnW += badge.width + 8
                maxBtnH = max(maxBtnH, badge.view.frame.height)
            }
            let availableInlineTextW = width - padX * 2 - usedBtnW
            let hasSub = (subtitle?.isEmpty == false)
            if availableInlineTextW < 140 && !buttons.isEmpty {
                let textW = max(140, width - padX * 2)
                let titleW = max(100, textW - (badge.map { $0.width + 8 } ?? 0))
                let titleFont = DesignTokens.fontBody(13)
                let subFont = DesignTokens.fontSmall(11)
                let titleMeasured = Self.measuredTextHeight(title, font: titleFont, width: titleW, maxLines: 0, baseLineHeight: 17)
                let subMeasured: (height: CGFloat, wraps: Bool) =
                    hasSub
                    ? Self.measuredTextHeight(subtitle ?? "", font: subFont, width: textW, maxLines: 0, baseLineHeight: 15)
                    : (0, false)
                let topPad: CGFloat = 10
                let subY = topPad + titleMeasured.height + 2
                let btnsY = hasSub ? (subY + subMeasured.height + 8) : (topPad + titleMeasured.height + 8)
                let stackedButtons = computeStackedButtonFrames(
                    buttons: buttons,
                    minButtonWidth: 68,
                    startX: padX,
                    startY: btnsY,
                    maxWidth: textW
                )
                let rowH = max(DesignTokens.scaledDimension(hasSub ? 58 : 42), btnsY + stackedButtons.totalHeight + 10)
                return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                    let titleLbl = Self.makeWrappingLabel(
                        title,
                        font: titleFont,
                        color: theme.inkPrimary,
                        wraps: titleMeasured.wraps,
                        maxWidth: titleW
                    )
                    titleLbl.frame = NSRect(x: padX, y: topPad, width: titleW, height: titleMeasured.height)
                    rowView.addSubview(titleLbl)

                    if let badge {
                        badge.view.frame = NSRect(
                            x: width - padX - badge.width,
                            y: topPad + max(0, floor((titleMeasured.height - badge.view.frame.height) / 2)),
                            width: badge.width,
                            height: badge.view.frame.height
                        )
                        rowView.addSubview(badge.view)
                    }

                    if let subtitle, !subtitle.isEmpty {
                        let subLbl = Self.makeWrappingLabel(
                            subtitle,
                            font: subFont,
                            color: theme.inkTertiary,
                            wraps: subMeasured.wraps,
                            maxWidth: textW
                        )
                        subLbl.frame = NSRect(x: padX, y: subY, width: textW, height: subMeasured.height)
                        rowView.addSubview(subLbl)
                    }

                    for (btn, frame) in zip(buttons, stackedButtons.frames) {
                        btn.frame = frame
                        rowView.addSubview(btn)
                    }
                }
            }

            let textW = max(120, availableInlineTextW)
            let metrics = computeRowLayoutMetrics(
                title: title,
                subtitle: subtitle,
                x: padX,
                textW: textW,
                baseMinRowH: hasSub ? 58 : 42,
                minControlH: maxBtnH
            )
            let rowH = metrics.rowHeight
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                var rightEdge = width - padX
                for btn in buttons {
                    let sz = btn.intrinsicContentSize
                    let btnW = max(68, ceil(sz.width) + 4)
                    let btnH = max(DesignTokens.scaledDimension(26), ceil(sz.height))
                    rightEdge -= btnW
                    btn.frame = NSRect(x: rightEdge, y: metrics.centeredY(forControlHeight: btnH), width: btnW, height: btnH)
                    rowView.addSubview(btn)
                    rightEdge -= 8
                }
                if let badge {
                    rightEdge -= badge.width
                    badge.view.frame = NSRect(
                        x: rightEdge,
                        y: metrics.centeredY(forControlHeight: badge.view.frame.height),
                        width: badge.width,
                        height: badge.view.frame.height
                    )
                    rowView.addSubview(badge.view)
                    rightEdge -= 8
                }
                let finalTextW = max(100, rightEdge - padX)
                let finalMetrics =
                    abs(finalTextW - textW) > 1
                    ? computeRowLayoutMetrics(
                        title: title,
                        subtitle: subtitle,
                        x: padX,
                        textW: finalTextW,
                        baseMinRowH: hasSub ? 58 : 42,
                        minControlH: maxBtnH
                    )
                    : metrics
                addRowLabelsFlipped(
                    title: title,
                    subtitle: subtitle,
                    metrics: RowLayoutMetrics(
                        rowHeight: rowH,
                        titleFrame: finalMetrics.titleFrame,
                        subtitleFrame: finalMetrics.subtitleFrame,
                        titleWraps: finalMetrics.titleWraps,
                        subtitleWraps: finalMetrics.subtitleWraps,
                        usesCenteredSingleLineTitle: finalMetrics.usesCenteredSingleLineTitle
                    ),
                    in: rowView,
                    theme: theme
                )
            }

        case .statusAction(let title, let statusLabel, let buttons):
            for btn in buttons {
                let btnKey = btn.title.isEmpty ? (btn.accessibilityLabel() ?? "btn") : btn.title
                assignDeterministicIdentifier(to: btn, kind: "button", key: "\(title).\(btnKey)")
            }
            var usedBtnW: CGFloat = 0
            var maxBtnH: CGFloat = DesignTokens.scaledDimension(26)
            for btn in buttons {
                let sz = btn.intrinsicContentSize
                let btnW = max(64, ceil(sz.width) + 4)
                let btnH = max(DesignTokens.scaledDimension(26), ceil(sz.height))
                usedBtnW += btnW + 8
                maxBtnH = max(maxBtnH, btnH)
            }
            let titleFont = DesignTokens.fontBody(13)
            let statusFont = statusLabel.font ?? DesignTokens.fontSmall(11)
            let statusText = statusLabel.stringValue
            let availableInlineTextW = width - padX * 2 - usedBtnW
            if availableInlineTextW < 140 && !buttons.isEmpty {
                let textW = max(140, width - padX * 2)
                let titleMeasured = Self.measuredTextHeight(title, font: titleFont, width: textW, maxLines: 0, baseLineHeight: 17)
                let statusMeasured = Self.measuredTextHeight(statusText, font: statusFont, width: textW, maxLines: 0, baseLineHeight: 15)
                let topPad: CGFloat = 9
                let statusY = topPad + titleMeasured.height + 3
                let btnsY = statusY + max(statusMeasured.height, DesignTokens.scaledDimension(15)) + 8
                let stackedButtons = computeStackedButtonFrames(
                    buttons: buttons,
                    minButtonWidth: 64,
                    startX: padX,
                    startY: btnsY,
                    maxWidth: textW
                )
                let rowH = max(DesignTokens.scaledDimension(54), btnsY + stackedButtons.totalHeight + 10)
                return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                    let titleLbl = Self.makeWrappingLabel(
                        title,
                        font: titleFont,
                        color: theme.inkPrimary,
                        wraps: titleMeasured.wraps,
                        maxWidth: textW
                    )
                    titleLbl.frame = NSRect(x: padX, y: topPad, width: textW, height: titleMeasured.height)
                    rowView.addSubview(titleLbl)

                    Self.configureWrappingLabel(statusLabel, wraps: statusMeasured.wraps, maxWidth: textW)
                    statusLabel.frame = NSRect(
                        x: padX,
                        y: statusY,
                        width: textW,
                        height: max(statusMeasured.height, DesignTokens.scaledDimension(15))
                    )
                    rowView.addSubview(statusLabel)

                    for (btn, frame) in zip(buttons, stackedButtons.frames) {
                        btn.frame = frame
                        rowView.addSubview(btn)
                    }
                }
            }

            let textW = max(100, availableInlineTextW)
            let metrics = computeRowLayoutMetrics(
                title: title,
                subtitle: statusText.isEmpty ? " " : statusText,
                x: padX,
                textW: textW,
                baseMinRowH: 54,
                minControlH: maxBtnH,
                titleFont: titleFont,
                subtitleFont: statusFont
            )
            let rowH = metrics.rowHeight
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                var rightEdge = width - padX
                for btn in buttons {
                    let sz = btn.intrinsicContentSize
                    let btnW = max(64, ceil(sz.width) + 4)
                    let btnH = max(DesignTokens.scaledDimension(26), ceil(sz.height))
                    rightEdge -= btnW
                    btn.frame = NSRect(x: rightEdge, y: metrics.centeredY(forControlHeight: btnH), width: btnW, height: btnH)
                    rowView.addSubview(btn)
                    rightEdge -= 8
                }
                let finalTextW = max(100, rightEdge - padX)
                let titleLbl = Self.makeWrappingLabel(
                    title,
                    font: titleFont,
                    color: theme.inkPrimary,
                    wraps: metrics.titleWraps,
                    maxWidth: finalTextW
                )
                titleLbl.frame = NSRect(
                    x: padX,
                    y: metrics.titleFrame.minY,
                    width: finalTextW,
                    height: metrics.titleFrame.height
                )
                rowView.addSubview(titleLbl)

                let subFrame =
                    metrics.subtitleFrame
                    ?? NSRect(
                        x: padX,
                        y: metrics.titleFrame.maxY + 2,
                        width: finalTextW,
                        height: DesignTokens.scaledDimension(15)
                    )
                Self.configureWrappingLabel(statusLabel, wraps: metrics.subtitleWraps, maxWidth: finalTextW)
                statusLabel.frame = NSRect(x: padX, y: subFrame.minY, width: finalTextW, height: subFrame.height)
                rowView.addSubview(statusLabel)
            }

        case .info(let title, let subtitle, let valueText):
            let valLbl = NSTextField.gotooOpticallyCenteredLabel(
                valueText,
                font: DesignTokens.fontSmall(11.5),
                alignment: .right
            )
            valLbl.textColor = theme.inkTertiary
            let valW = max(36, ceil(valLbl.intrinsicContentSize.width) + 4)
            let valH = max(DesignTokens.scaledDimension(18), ceil(valLbl.intrinsicContentSize.height))
            let textW = max(120, width - padX * 2 - valW - 14)
            let hasSub = (subtitle?.isEmpty == false)
            let metrics = computeRowLayoutMetrics(
                title: title,
                subtitle: subtitle,
                x: padX,
                textW: textW,
                baseMinRowH: hasSub ? 52 : 38,
                minControlH: valH
            )
            let rowH = metrics.rowHeight
            return layoutFlippedRow(in: container, y: y, width: width, height: rowH) { rowView in
                valLbl.frame = NSRect(x: width - padX - valW, y: 0, width: valW, height: rowH)
                rowView.addSubview(valLbl)
                addRowLabelsFlipped(
                    title: title,
                    subtitle: subtitle,
                    metrics: metrics,
                    in: rowView,
                    theme: theme
                )
            }

        case .customView(let height, let build):
            return layoutFlippedRow(in: container, y: y, width: width, height: height) { rowView in
                build(rowView, width, theme)
            }
        }
    }

    private func populateManageRow(
        in rowView: NSView,
        width: CGFloat,
        height: CGFloat,
        title: String,
        subtitle: String,
        swatchHex: String?,
        deleteKey: String,
        isOn: Bool,
        onToggle: @escaping (Bool) -> Void,
        theme: ResolvedTheme
    ) {
        let delSize = max(24, DesignTokens.scaledDimension(24))
        let swH: CGFloat = 20
        let sw = GotooToggleSwitch(isOn: isOn, onToggle: onToggle)
        sw.setAccessibilityLabel(title)
        sw.identifier = NSUserInterfaceItemIdentifier("\(deleteKey).toggle")
        sw.frame = NSRect(x: width - 14 - delSize - 10 - 36, y: max(2, floor((height - swH) / 2)), width: 36, height: swH)
        rowView.addSubview(sw)

        let delBtn = GotooPillButton(
            title: "", symbol: "trash", style: .ghost, compactIconOnly: true, tooltip: GotooL10n.text("prefs.common.remove", defaultValue: "Remove"))
        delBtn.controlSize = .small
        delBtn.frame = NSRect(x: width - 14 - delSize, y: max(2, floor((height - delSize) / 2)), width: delSize, height: delSize)
        delBtn.identifier = NSUserInterfaceItemIdentifier(deleteKey)
        delBtn.target = self
        delBtn.action = #selector(deleteManageItemClicked(_:))
        rowView.addSubview(delBtn)

        var textX: CGFloat = 14
        if let hex = swatchHex, let col = LocationColorPalette.nsColor(fromHex: hex) {
            let dot = BackgroundView(frame: NSRect(x: 14, y: max(2, floor((height - 10) / 2)), width: 10, height: 10))
            dot.backgroundColor = col
            dot.cornerRadius = DesignTokens.radiusControl
            rowView.addSubview(dot)
            textX = 32
        }
        let textW = max(100, sw.frame.minX - textX - 10)
        addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: textX, rowH: height, textW: textW, wrapSubtitle: true, theme: theme)
    }

    private func populateSkipRuleManageRow(
        in rowView: NSView,
        width: CGFloat,
        height: CGFloat,
        title: String,
        subtitle: String,
        ruleID: UUID,
        isOn: Bool,
        onToggle: @escaping (Bool) -> Void,
        theme: ResolvedTheme
    ) {
        let btnSize = max(24, DesignTokens.scaledDimension(24))
        let swH: CGFloat = 20

        let delBtn = GotooPillButton(
            title: "", symbol: "trash", style: .ghost, compactIconOnly: true,
            tooltip: GotooL10n.text("prefs.common.remove", defaultValue: "Remove"))
        delBtn.controlSize = .small
        delBtn.frame = NSRect(x: width - 14 - btnSize, y: max(2, floor((height - btnSize) / 2)), width: btnSize, height: btnSize)
        delBtn.identifier = NSUserInterfaceItemIdentifier("skiprule:\(ruleID.uuidString)")
        delBtn.target = self
        delBtn.action = #selector(deleteManageItemClicked(_:))
        rowView.addSubview(delBtn)

        let editBtn = GotooPillButton(
            title: "", symbol: "pencil", style: .ghost, compactIconOnly: true,
            tooltip: GotooL10n.text("prefs.general.skipRules.editTooltip", defaultValue: "Edit skip rule"))
        editBtn.controlSize = .small
        editBtn.frame = NSRect(x: delBtn.frame.minX - 6 - btnSize, y: max(2, floor((height - btnSize) / 2)), width: btnSize, height: btnSize)
        editBtn.identifier = NSUserInterfaceItemIdentifier("skipruleedit:\(ruleID.uuidString)")
        editBtn.target = self
        editBtn.action = #selector(editSkipRuleClicked(_:))
        rowView.addSubview(editBtn)

        let sw = GotooToggleSwitch(isOn: isOn, onToggle: onToggle)
        sw.setAccessibilityLabel(title)
        sw.identifier = NSUserInterfaceItemIdentifier("skiprule:\(ruleID.uuidString).toggle")
        sw.frame = NSRect(x: editBtn.frame.minX - 10 - 36, y: max(2, floor((height - swH) / 2)), width: 36, height: swH)
        rowView.addSubview(sw)

        let textW = max(100, sw.frame.minX - 14 - 10)
        addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: 14, rowH: height, textW: textW, wrapSubtitle: true, theme: theme)
    }

    private func populateQuickLaunchManageRow(
        in rowView: NSView,
        width: CGFloat,
        height: CGFloat,
        title: String,
        subtitle: String,
        itemID: UUID,
        isOn: Bool,
        onToggle: @escaping (Bool) -> Void,
        theme: ResolvedTheme
    ) {
        let btnSize = max(24, DesignTokens.scaledDimension(24))
        let swH: CGFloat = 20

        let delBtn = GotooPillButton(
            title: "", symbol: "trash", style: .ghost, compactIconOnly: true,
            tooltip: GotooL10n.text("prefs.common.remove", defaultValue: "Remove"))
        delBtn.controlSize = .small
        delBtn.frame = NSRect(x: width - 14 - btnSize, y: max(2, floor((height - btnSize) / 2)), width: btnSize, height: btnSize)
        delBtn.identifier = NSUserInterfaceItemIdentifier("ql:\(itemID.uuidString)")
        delBtn.target = self
        delBtn.action = #selector(deleteManageItemClicked(_:))
        rowView.addSubview(delBtn)

        let editBtn = GotooPillButton(
            title: "", symbol: "pencil", style: .ghost, compactIconOnly: true,
            tooltip: GotooL10n.text("prefs.locations.quickLaunchEditTooltip", defaultValue: "Edit Quick Launch item"))
        editBtn.controlSize = .small
        editBtn.frame = NSRect(x: delBtn.frame.minX - 6 - btnSize, y: max(2, floor((height - btnSize) / 2)), width: btnSize, height: btnSize)
        editBtn.identifier = NSUserInterfaceItemIdentifier("qledit:\(itemID.uuidString)")
        editBtn.target = self
        editBtn.action = #selector(editQuickLaunchClicked(_:))
        rowView.addSubview(editBtn)

        let sw = GotooToggleSwitch(isOn: isOn, onToggle: onToggle)
        sw.setAccessibilityLabel(title)
        sw.identifier = NSUserInterfaceItemIdentifier("ql:\(itemID.uuidString).toggle")
        sw.frame = NSRect(x: editBtn.frame.minX - 10 - 36, y: max(2, floor((height - swH) / 2)), width: 36, height: swH)
        rowView.addSubview(sw)

        let textW = max(100, sw.frame.minX - 14 - 10)
        addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: 14, rowH: height, textW: textW, wrapSubtitle: true, theme: theme)
    }

    private func populateEditorRuleManageRow(
        in rowView: NSView,
        width: CGFloat,
        height: CGFloat,
        title: String,
        subtitle: String,
        ruleID: UUID,
        isOn: Bool,
        onToggle: @escaping (Bool) -> Void,
        theme: ResolvedTheme
    ) {
        let btnSize = max(24, DesignTokens.scaledDimension(24))
        let swH: CGFloat = 20

        let delBtn = GotooPillButton(
            title: "", symbol: "trash", style: .ghost, compactIconOnly: true,
            tooltip: GotooL10n.text("prefs.common.remove", defaultValue: "Remove"))
        delBtn.controlSize = .small
        delBtn.frame = NSRect(x: width - 14 - btnSize, y: max(2, floor((height - btnSize) / 2)), width: btnSize, height: btnSize)
        delBtn.identifier = NSUserInterfaceItemIdentifier("editorrule:\(ruleID.uuidString)")
        delBtn.target = self
        delBtn.action = #selector(deleteManageItemClicked(_:))
        rowView.addSubview(delBtn)

        let editBtn = GotooPillButton(
            title: "", symbol: "pencil", style: .ghost, compactIconOnly: true,
            tooltip: GotooL10n.text("prefs.general.editorRules.editTooltip", defaultValue: "Edit editor rule"))
        editBtn.controlSize = .small
        editBtn.frame = NSRect(x: delBtn.frame.minX - 6 - btnSize, y: max(2, floor((height - btnSize) / 2)), width: btnSize, height: btnSize)
        editBtn.identifier = NSUserInterfaceItemIdentifier("editorruleedit:\(ruleID.uuidString)")
        editBtn.target = self
        editBtn.action = #selector(editEditorRuleClicked(_:))
        rowView.addSubview(editBtn)

        let sw = GotooToggleSwitch(isOn: isOn, onToggle: onToggle)
        sw.setAccessibilityLabel(title)
        sw.identifier = NSUserInterfaceItemIdentifier("editorrule:\(ruleID.uuidString).toggle")
        sw.frame = NSRect(x: editBtn.frame.minX - 10 - 36, y: max(2, floor((height - swH) / 2)), width: 36, height: swH)
        rowView.addSubview(sw)

        let textW = max(100, sw.frame.minX - 14 - 10)
        addRowLabelsFlipped(title: title, subtitle: subtitle, in: rowView, x: 14, rowH: height, textW: textW, wrapSubtitle: true, theme: theme)
    }

    private func layoutFlippedRow(
        in container: NSView,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        populate: (NSView) -> Void
    ) -> CGFloat {
        let rowView = FlippedView(frame: NSRect(x: 0, y: y, width: width, height: height))
        populate(rowView)
        container.addSubview(rowView)
        return height
    }

    private func makeFontPickerRow(
        mode: FontPickerMode,
        selectedFamily: String,
        title: String,
        subtitle: String,
        subtitleHighlightedWarning: Bool,
        width: CGFloat = 540,
        onSelect: @escaping (String) -> Void
    ) -> SettingRow {
        let modeKey = (mode == .ui) ? "ui" : "terminal"
        let picker = GotooFontPickerButton(mode: mode, selectedFamily: selectedFamily)
        picker.identifier = NSUserInterfaceItemIdentifier("fontpicker.\(modeKey)")
        picker.onSelectFont = onSelect
        fontPickerButtons.append(picker)

        let resetBtn = GotooPillButton(title: GotooL10n.text("prefs.common.resetDefault", defaultValue: "Reset Default"), style: .neutral)
        resetBtn.controlSize = .small
        resetBtn.isEnabled = !selectedFamily.isEmpty
        resetBtn.identifier = NSUserInterfaceItemIdentifier("fontpicker.\(modeKey).reset")
        resetBtn.toolTip = GotooL10n.text("prefs.themes.resetFontTooltip", defaultValue: "Reset to system default font")
        resetBtn.target = self
        resetBtn.action = (mode == .ui) ? #selector(resetUIFontClicked) : #selector(resetTerminalFontClicked)

        let padX: CGFloat = 14
        let ctrlH = max(DesignTokens.scaledDimension(26), ceil(resetBtn.intrinsicContentSize.height))
        let resetW: CGFloat = max(68, ceil(resetBtn.intrinsicContentSize.width) + 8)
        let pickerW: CGFloat = min(204, max(140, floor(width * 0.34)))
        let controlsW = pickerW + 8 + resetW
        let inlineTextW = width - padX * 2 - controlsW - 12

        if inlineTextW < 140 {
            let fullTextW = max(140, width - padX * 2)
            let titleFont = DesignTokens.fontBody(13)
            let subFont = DesignTokens.fontSmall(11)
            let titleMeasured = Self.measuredTextHeight(title, font: titleFont, width: fullTextW, maxLines: 0, baseLineHeight: 17)
            let subMeasured = Self.measuredTextHeight(subtitle, font: subFont, width: fullTextW, maxLines: 0, baseLineHeight: 15)
            let topPad: CGFloat = 10
            let subY = topPad + titleMeasured.height + 2
            let ctrlY = subY + subMeasured.height + 8
            let rowH = max(DesignTokens.scaledDimension(54), ctrlY + ctrlH + 10)
            return .customView(height: rowH) { rowView, rowW, t in
                let textW = max(140, rowW - padX * 2)
                let titleLbl = Self.makeWrappingLabel(
                    title,
                    font: titleFont,
                    color: t.inkPrimary,
                    wraps: titleMeasured.wraps,
                    maxWidth: textW
                )
                titleLbl.frame = NSRect(x: padX, y: topPad, width: textW, height: titleMeasured.height)
                rowView.addSubview(titleLbl)

                let subLbl = Self.makeWrappingLabel(
                    subtitle,
                    font: subFont,
                    color: subtitleHighlightedWarning ? t.warning : t.inkTertiary,
                    wraps: subMeasured.wraps,
                    maxWidth: textW
                )
                subLbl.frame = NSRect(x: padX, y: subY, width: textW, height: subMeasured.height)
                rowView.addSubview(subLbl)

                let actualPickerW = min(max(120, textW - resetW - 8), pickerW)
                picker.frame = NSRect(x: padX, y: ctrlY, width: actualPickerW, height: ctrlH)
                resetBtn.frame = NSRect(x: rowW - padX - resetW, y: ctrlY, width: resetW, height: ctrlH)
                rowView.addSubview(picker)
                rowView.addSubview(resetBtn)
                GotooAccessibilityHelpers.associateLabel(titleLbl, with: picker, fallbackLabel: title)
            }
        }

        let metrics = computeRowLayoutMetrics(
            title: title,
            subtitle: subtitle,
            x: padX,
            textW: max(120, inlineTextW),
            baseMinRowH: 54,
            minControlH: ctrlH
        )
        let rowH = metrics.rowHeight
        return .customView(height: rowH) { [weak self] rowView, rowW, t in
            let actualPickerW: CGFloat = min(204, max(140, floor(rowW * 0.34)))
            let actualTextW = max(120, rowW - padX * 2 - actualPickerW - 8 - resetW - 12)
            let ctrlY = metrics.centeredY(forControlHeight: ctrlH)

            resetBtn.frame = NSRect(x: rowW - padX - resetW, y: ctrlY, width: resetW, height: ctrlH)
            picker.frame = NSRect(x: rowW - padX - resetW - 8 - actualPickerW, y: ctrlY, width: actualPickerW, height: ctrlH)
            rowView.addSubview(picker)
            rowView.addSubview(resetBtn)

            if let self {
                let titleLbl = self.addRowLabelsFlipped(
                    title: title,
                    subtitle: subtitle,
                    in: rowView,
                    x: padX,
                    rowH: rowH,
                    textW: actualTextW,
                    wrapSubtitle: true,
                    theme: t
                )
                GotooAccessibilityHelpers.associateLabel(titleLbl, with: picker, fallbackLabel: title)
            }
            if subtitleHighlightedWarning,
                let subLbl = rowView.subviews.compactMap({ $0 as? NSTextField }).last
            {
                subLbl.textColor = t.warning
            }
        }
    }

    private func makeFontPreviewRow(
        mode: FontPickerMode,
        familyName: String,
        fontSize: CGFloat
    ) -> SettingRow {
        let stripH = DesignTokens.scaledDimension(32)
        let rowH = max(DesignTokens.scaledDimension(44), stripH + 12)
        return .customView(height: rowH) { rowView, rowW, _ in
            let padX: CGFloat = 14
            let previewStrip = GotooFontPreviewStripView(
                mode: mode,
                familyName: familyName,
                fontSize: fontSize,
                frame: NSRect(x: padX, y: max(4, floor((rowH - stripH) / 2)), width: rowW - padX * 2, height: stripH)
            )
            rowView.addSubview(previewStrip)
        }
    }

    @objc private func resetUIFontClicked() {
        AppState.shared.applyUIFontFamily("")
        applyTheme()
    }

    @objc private func resetTerminalFontClicked() {
        AppState.shared.applyTerminalFontFamily("")
        showPage(selectedPage, preserveScroll: true)
    }

    @discardableResult
    private func addRowLabelsFlipped(
        title: String,
        subtitle: String?,
        metrics: RowLayoutMetrics,
        in rowView: NSView,
        theme: ResolvedTheme
    ) -> NSTextField {
        if metrics.usesCenteredSingleLineTitle {
            let titleLbl = NSTextField.gotooOpticallyCenteredLabel(
                title,
                font: DesignTokens.fontBody(13),
                lineBreakMode: .byTruncatingTail
            )
            titleLbl.textColor = theme.inkPrimary
            titleLbl.frame = metrics.titleFrame
            rowView.addSubview(titleLbl)
            return titleLbl
        }

        let titleLbl = Self.makeWrappingLabel(
            title,
            font: DesignTokens.fontBody(13),
            color: theme.inkPrimary,
            wraps: metrics.titleWraps,
            maxWidth: metrics.titleFrame.width
        )
        titleLbl.frame = metrics.titleFrame
        rowView.addSubview(titleLbl)

        if let subtitle, !subtitle.isEmpty, let subFrame = metrics.subtitleFrame {
            let subLbl = Self.makeWrappingLabel(
                subtitle,
                font: DesignTokens.fontSmall(11),
                color: theme.inkTertiary,
                wraps: metrics.subtitleWraps,
                maxWidth: subFrame.width
            )
            subLbl.frame = subFrame
            rowView.addSubview(subLbl)
        }
        return titleLbl
    }

    @discardableResult
    private func addRowLabelsFlipped(
        title: String,
        subtitle: String?,
        in rowView: NSView,
        x: CGFloat,
        rowH: CGFloat,
        textW: CGFloat,
        wrapSubtitle: Bool = false,
        theme: ResolvedTheme
    ) -> NSTextField {
        let computed = computeRowLayoutMetrics(
            title: title,
            subtitle: subtitle,
            x: x,
            textW: textW,
            baseMinRowH: 38,
            minControlH: 0,
            allowSubtitleWrap: wrapSubtitle
        )
        let titleFrame: NSRect
        let subtitleFrame: NSRect?
        if computed.usesCenteredSingleLineTitle {
            titleFrame = NSRect(x: x, y: 0, width: textW, height: rowH)
            subtitleFrame = nil
        } else {
            let gap: CGFloat = computed.subtitleFrame != nil ? 2 : 0
            let subH = computed.subtitleFrame?.height ?? 0
            let blockH = computed.titleFrame.height + gap + subH
            let topY = max(2, floor((rowH - blockH) / 2))
            titleFrame = NSRect(x: x, y: topY, width: textW, height: computed.titleFrame.height)
            subtitleFrame =
                computed.subtitleFrame != nil
                ? NSRect(x: x, y: topY + computed.titleFrame.height + gap, width: textW, height: subH)
                : nil
        }
        return addRowLabelsFlipped(
            title: title,
            subtitle: subtitle,
            metrics: RowLayoutMetrics(
                rowHeight: rowH,
                titleFrame: titleFrame,
                subtitleFrame: subtitleFrame,
                titleWraps: computed.titleWraps,
                subtitleWraps: computed.subtitleWraps,
                usesCenteredSingleLineTitle: computed.usesCenteredSingleLineTitle
            ),
            in: rowView,
            theme: theme
        )
    }

    // MARK: - 快捷键与异步回调处理

    private func refreshShortcutsFilter() {
        let preset = AppState.shared.settings.shortcutPreset
        let custom = AppState.shared.settings.customShortcuts
        let q = shortcutSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        filteredShortcuts = ShortcutRegistry.allDescriptors.filter { desc in
            if q.isEmpty { return true }
            let cur = ShortcutRegistry.effectiveBinding(for: desc.action, preset: preset, custom: custom).displayString
            return desc.title.localizedCaseInsensitiveContains(q)
                || desc.category.localizedCaseInsensitiveContains(q)
                || cur.localizedCaseInsensitiveContains(q)
        }
        var rebuilt: [ShortcutDisplayRow] = []
        var lastCategory: String?
        for (idx, desc) in filteredShortcuts.enumerated() {
            if desc.category != lastCategory {
                rebuilt.append(.section(desc.category))
                lastCategory = desc.category
            }
            rebuilt.append(.item(descriptor: desc, filteredIndex: idx))
        }
        shortcutDisplayRows = rebuilt
        shortcutsTable.reloadData()
        shortcutsBottomFade.refreshVisibility()
    }

    private static func providerDisplayLabel(for pref: AIProviderPreference) -> String {
        switch pref {
        case .auto: return GotooL10n.text("prefs.ai.engineOption.auto", defaultValue: "Auto Route (Apple → Local → Rules)")
        case .appleOnDevice: return GotooL10n.text("prefs.ai.engineOption.apple", defaultValue: "Apple On-Device Model (macOS 26+)")
        case .localOpenAICompatible: return GotooL10n.text("prefs.ai.engineOption.local", defaultValue: "Local Ollama / MLX")
        case .cloudBYOK: return GotooL10n.text("prefs.section.ai.cloudModel", defaultValue: "Custom Cloud Model")
        }
    }

    internal static func sanitizedAIProviderPreference(
        _ pref: AIProviderPreference,
        for mode: AIPrivacyMode,
        hasCloudPathRules: Bool = false
    ) -> AIProviderPreference {
        if mode == .strictLocal && !hasCloudPathRules && pref == .cloudBYOK {
            return .auto
        }
        return pref
    }

    private func stopShortcutRecording() {
        if let mon = shortcutMonitor {
            NSEvent.removeMonitor(mon)
            shortcutMonitor = nil
        }
        recordingAction = nil
    }

    public func windowDidResize(_ notification: Notification) {
        layoutSidebarArea()
        detailCard.layoutSubtreeIfNeeded()
        if detailContainer.bounds.size != detailCard.contentContainer.bounds.size {
            detailContainer.frame = detailCard.contentContainer.bounds
        }
        layoutDetailContentForStatusBanner()
        if selectedPage == .shortcuts {
            let contentW = max(200, shortcutsScroll.contentSize.width)
            if let col = shortcutsTable.tableColumns.first {
                col.width = contentW
            }
            shortcutsTable.frame.size.width = contentW
            shortcutsBottomFade.refreshVisibility()
        }
    }

    private func layoutShortcutsPageControls(width: CGFloat, topY: CGFloat) {
        let presetH = max(DesignTokens.scaledDimension(26), ceil(shortcutPresetSeg.intrinsicContentSize.height))
        let presetW = min(max(180, ceil(shortcutPresetSeg.intrinsicContentSize.width)), max(180, width - 48))
        let presetY = topY - presetH
        let presetLabelW = max(80, width - 48 - presetW - 10)
        shortcutPresetLabel.frame = NSRect(x: 24, y: presetY, width: presetLabelW, height: presetH)
        shortcutPresetSeg.frame = NSRect(x: width - 24 - presetW, y: presetY, width: presetW, height: presetH)

        let searchH = DesignTokens.scaledDimension(26)
        let searchY = presetY - 8 - searchH
        let resetShortcutsW = max(102, ceil(resetShortcutsBtn.intrinsicContentSize.width) + 8)
        shortcutSearchField.frame = NSRect(x: 24, y: searchY, width: max(140, width - 58 - resetShortcutsW), height: searchH)
        resetShortcutsBtn.frame = NSRect(x: width - 24 - resetShortcutsW, y: searchY, width: resetShortcutsW, height: searchH)

        let conflictBannerH = DesignTokens.scaledDimension(30)
        let conflictH: CGFloat = pendingConflict == nil ? 0 : conflictBannerH + 8
        let tableBottom: CGFloat = 16 + conflictH
        let tableH = max(80, (searchY - 10) - tableBottom)
        shortcutsContainer.frame = NSRect(x: 24, y: tableBottom, width: max(120, width - 48), height: tableH)
        shortcutsBottomFade.refreshVisibility()
    }

    public func windowDidMove(_ notification: Notification) {
        onUserDidMove?()
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        guard selectedPage == .general, !isUpdatingDefaultFileManager else { return }
        let latest = defaultFileManagerService.currentStatus()
        if latest != lastRenderedDefaultFileManagerStatus {
            showPage(.general, preserveScroll: true)
        }
    }

    private func endActiveFieldEditingAndFlushDebounces() {
        if let win = window, win.firstResponder is NSTextView || win.firstResponder is NSTextField {
            _ = win.makeFirstResponder(nil)
        }
        flushPendingFieldDebounces()
    }

    private func cancelActiveOllamaPullForClose() {
        ollamaPullTask?.cancel()
        ollamaPullTask = nil
        pullingModelID = nil
        pullProgressText = nil
        pullProgressFraction = nil
        lastPullAccessibilityPercent = nil
        lastAnnouncedPullMilestoneBucket = nil
        lastAnnouncedPullPhase = nil
    }

    private func requestCloseConfirmationForActiveOllamaPull() {
        guard !isConfirmingCloseWithActivePull else { return }
        isConfirmingCloseWithActivePull = true

        let activeModelName: String? = pullingModelID.flatMap { id in
            LocalModelCatalog.entries.first(where: { $0.id == id })?.displayName
        }
        let title = GotooL10n.text(
            "prefs.ai.models.closeConfirmTitle",
            defaultValue: "Model Download in Progress"
        )
        let message: String
        if let activeModelName, !activeModelName.isEmpty {
            message = String(
                format: GotooL10n.text(
                    "prefs.ai.models.closeConfirmMessageNamed",
                    defaultValue: "Closing Settings will cancel the active download for %@. Do you want to cancel the download and close Settings?"
                ),
                activeModelName
            )
        } else {
            message = GotooL10n.text(
                "prefs.ai.models.closeConfirmMessageGeneric",
                defaultValue: "Closing Settings will cancel the active Ollama model download. Do you want to cancel the download and close Settings?"
            )
        }
        let confirmTitle = GotooL10n.text(
            "prefs.ai.models.closeConfirmCancelDownload",
            defaultValue: "Cancel Download & Close"
        )
        let cancelTitle = GotooL10n.text(
            "prefs.ai.models.closeConfirmKeepDownloading",
            defaultValue: "Keep Downloading"
        )

        pendingCloseConfirmationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isConfirmingCloseWithActivePull = false
                self.pendingCloseConfirmationTask = nil
            }
            let confirmed = await WindowSheetCoordinator.confirm(
                in: self.window,
                title: title,
                message: message,
                confirmTitle: confirmTitle,
                cancelTitle: cancelTitle,
                style: .warning,
                isDestructive: true
            )
            guard !Task.isCancelled, confirmed else { return }
            self.cancelActiveOllamaPullForClose()
            self.allowCloseWithActivePull = true
            self.window?.close()
        }
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        endActiveFieldEditingAndFlushDebounces()
        if allowCloseWithActivePull || ollamaPullTask == nil {
            return true
        }
        requestCloseConfirmationForActiveOllamaPull()
        return false
    }

    public func windowWillClose(_ notification: Notification) {
        endActiveFieldEditingAndFlushDebounces()
        statusBannerDismissTask?.cancel()
        statusBannerDismissTask = nil
        pendingCloseConfirmationTask?.cancel()
        pendingCloseConfirmationTask = nil
        isConfirmingCloseWithActivePull = false
        allowCloseWithActivePull = false
        fontPickerButtons.forEach { $0.closePopover() }
        stopShortcutRecording()
        pendingConflict = nil
        cancelActiveOllamaPullForClose()
        mcpStatusRefreshTask?.cancel()
        mcpStatusRefreshTask = nil
        mcpStatusRefreshGeneration &+= 1
        engineProbeGeneration &+= 1
        mcpProbeGeneration &+= 1
        localRuntimeDetectGeneration &+= 1
        isDetectingLocalRuntimes = false
    }

    public override func cancelOperation(_ sender: Any?) {
        if !settingsSearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            settingsSearchField.stringValue = ""
            applySettingsSearch("")
            return
        }
        if let win = window {
            win.performClose(sender)
        } else {
            close()
        }
    }

    private func saveCloudAPIKey() {
        guard let cloudKeyField else { return }
        let key = cloudKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            KeychainHelper.deletePassword(account: "gotoo-ai-cloud-key")
        } else {
            KeychainHelper.savePassword(key, account: "gotoo-ai-cloud-key")
        }
    }

    private func commitAIServerFields(validateOnEndEditing: Bool = false) {
        var rejectedStrictLocalURL: String?
        var warnedNonHTTPSHybridURL = false
        var preservedOllamaURL: String?

        AppState.shared.updateSettings { s in
            if let ollamaURLField {
                let candidate = ollamaURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if s.ai.privacyMode == .strictLocal && !PrivacyGuard.isLoopbackEndpoint(candidate) {
                    rejectedStrictLocalURL = candidate
                    preservedOllamaURL = s.ai.ollamaBaseURL
                } else {
                    s.ai.ollamaBaseURL = candidate
                    if s.ai.privacyMode == .hybridOptIn,
                        !candidate.isEmpty,
                        !PrivacyGuard.isLoopbackEndpoint(candidate),
                        URLComponents(string: candidate)?.scheme?.lowercased() != "https"
                    {
                        warnedNonHTTPSHybridURL = true
                    }
                }
            }
            if let ollamaModelField {
                s.ai.ollamaModel = ollamaModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let cloudURLField {
                s.ai.cloudBaseURL = cloudURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let cloudModelField {
                s.ai.cloudModel = cloudModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        if validateOnEndEditing {
            if rejectedStrictLocalURL != nil {
                if let preservedOllamaURL {
                    ollamaURLField?.stringValue = preservedOllamaURL
                }
                presentStatus(
                    GotooL10n.text(
                        "prefs.ai.error.localOnlyLoopback",
                        defaultValue: "Local-only mode allows loopback addresses only (localhost / 127.0.0.1 / ::1); previous setting kept"),
                    severity: .error,
                    tag: Self.aiURLValidationBannerTag)
            } else if warnedNonHTTPSHybridURL {
                presentStatus(
                    GotooL10n.text("prefs.ai.error.hybridRequiresHttps", defaultValue: "Non-loopback model endpoints must use HTTPS in hybrid mode"),
                    severity: .error,
                    tag: Self.aiURLValidationBannerTag)
            } else if statusBannerTag == Self.aiURLValidationBannerTag {
                dismissStatusBanner()
            }
        } else if rejectedStrictLocalURL == nil, !warnedNonHTTPSHybridURL, statusBannerTag == Self.aiURLValidationBannerTag {
            dismissStatusBanner()
        }
    }

    private func scheduleCommitHiddenPatterns() {
        hiddenPatternsDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.hiddenPatternsDebounce = nil
            self?.commitHiddenPatterns()
        }
        hiddenPatternsDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func scheduleCommitSSHDefaultUsername() {
        sshDefaultUsernameDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.sshDefaultUsernameDebounce = nil
            self?.commitSSHDefaultUsername()
        }
        sshDefaultUsernameDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func commitSSHDefaultUsername() {
        sshDefaultUsernameDebounce = nil
        guard let sshDefaultUsernameField else { return }
        let clean = sshDefaultUsernameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings { $0.sshDefaultUsername = clean }
    }

    @objc private func clearTerminalMemoryClicked() {
        TerminalCommandMemoryStore.shared.clearAll()
        presentStatus(GotooL10n.text("prefs.status.terminalMemoryCleared", defaultValue: "Cleared local terminal command memory"), severity: .info)
        showPage(.terminal, preserveScroll: true)
    }

    @objc private func refreshTailscaleClicked() {
        AppState.shared.refreshTailscaleAndSSHAsync(force: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            self.refreshServiceStatusCard()
            if self.selectedPage == .remoteHosts || self.selectedPage == .serviceHub {
                self.showPage(self.selectedPage, preserveScroll: true)
            }
        }
    }

    @objc private func openTailscaleCategoryClicked() {
        showPage(.remoteHosts)
    }

    @objc private func openAIPageFromHubClicked() {
        showPage(.ai)
    }

    @objc private func openPluginsPageFromHubClicked() {
        showPage(.plugins)
    }

    @objc private func openPluginsDeveloperPageClicked() {
        showPage(.developer)
    }

    @objc private func reloadPluginsClicked() {
        Task { @MainActor [weak self] in
            await PluginManager.shared.reloadAllAsync()
            guard let self else { return }
            self.refreshServiceStatusCard()
            let count = PluginManager.shared.enabledPlugins.count
            self.presentStatus(
                String(format: GotooL10n.text("prefs.status.pluginsReloaded", defaultValue: "Plugins reloaded (%lld enabled)"), Int64(count)),
                severity: .info
            )
            if self.selectedPage == .serviceHub || self.selectedPage == .plugins || self.selectedPage == .developer {
                self.showPage(self.selectedPage, preserveScroll: true)
            }
        }
    }

    internal struct PluginInstallConfirmationPrompt: Equatable, Sendable {
        let title: String
        let message: String
        let confirmTitle: String
        let isWarning: Bool
        let isDestructive: Bool
    }

    internal static func makePluginInstallConfirmationPrompt(
        for inspection: PluginInstallInspection
    ) -> PluginInstallConfirmationPrompt {
        let manifest = inspection.manifest
        let pluginName = manifest.localizedName()
        let title: String
        let confirmTitle: String
        if inspection.willReplaceExisting {
            title = String(
                format: GotooL10n.text("prefs.plugins.confirm.replaceTitle", defaultValue: "Replace Plugin \"%@\"?"),
                pluginName
            )
            confirmTitle = GotooL10n.text("prefs.plugins.confirm.replaceButton", defaultValue: "Replace & Install")
        } else {
            title = String(
                format: GotooL10n.text("prefs.plugins.confirm.installTitle", defaultValue: "Install Plugin \"%@\"?"),
                pluginName
            )
            confirmTitle = GotooL10n.text("prefs.panel.installPrompt", defaultValue: "Install")
        }

        var lines: [String] = []
        lines.append(
            String(
                format: GotooL10n.text("prefs.plugins.confirm.idAndVersion", defaultValue: "Plugin ID: %@ (v%@)"),
                manifest.id,
                manifest.version
            )
        )
        if inspection.willReplaceExisting {
            if let existingVersion = inspection.existingVersion, !existingVersion.isEmpty {
                lines.append(
                    String(
                        format: GotooL10n.text(
                            "prefs.plugins.confirm.replaceWarningVersion",
                            defaultValue: "Warning: This will overwrite the currently installed version (v%@)."
                        ),
                        existingVersion
                    )
                )
            } else {
                lines.append(
                    GotooL10n.text(
                        "prefs.plugins.confirm.replaceWarningGeneric",
                        defaultValue: "Warning: This will overwrite the existing installed plugin with the same ID."
                    )
                )
            }
        }

        let slotSummary = formatPluginSlotsSummary(manifest.slots)
        lines.append(
            String(
                format: GotooL10n.text("prefs.plugins.confirm.slotsLine", defaultValue: "Slots: %@"),
                slotSummary
            )
        )

        let sensitivePermissions = manifest.permissions.filter(\.isSensitive)
        if !sensitivePermissions.isEmpty {
            let sensitiveList = sensitivePermissions.map(\.rawValue).joined(
                separator: GotooL10n.text("prefs.plugins.listSeparator", defaultValue: ", ")
            )
            lines.append(
                String(
                    format: GotooL10n.text(
                        "prefs.plugins.confirm.sensitiveWarning",
                        defaultValue: "Sensitive permissions requested: %@"
                    ),
                    sensitiveList
                )
            )
        }

        if manifest.permissions.isEmpty {
            lines.append(
                String(
                    format: GotooL10n.text("prefs.plugins.confirm.permissionsLine", defaultValue: "Declared permissions: %@"),
                    GotooL10n.text("prefs.plugins.perm.sandboxOnly", defaultValue: "Sandboxed Static View Only")
                )
            )
        } else {
            lines.append(GotooL10n.text("prefs.plugins.confirm.permissionsHeading", defaultValue: "Declared permissions:"))
            for permission in manifest.permissions {
                if permission.isSensitive {
                    lines.append(
                        String(
                            format: GotooL10n.text(
                                "prefs.plugins.confirm.sensitivePermissionBullet",
                                defaultValue: "• [Sensitive] %@ (%@)"
                            ),
                            permission.displayTitle,
                            permission.rawValue
                        )
                    )
                } else {
                    lines.append(
                        String(
                            format: GotooL10n.text(
                                "prefs.plugins.confirm.permissionBullet",
                                defaultValue: "• %@ (%@)"
                            ),
                            permission.displayTitle,
                            permission.rawValue
                        )
                    )
                }
            }
        }

        return PluginInstallConfirmationPrompt(
            title: title,
            message: lines.joined(separator: "\n"),
            confirmTitle: confirmTitle,
            isWarning: inspection.willReplaceExisting || !sensitivePermissions.isEmpty,
            isDestructive: inspection.willReplaceExisting
        )
    }

    @objc private func installLocalPluginClicked() {
        let panel = NSOpenPanel()
        panel.title = GotooL10n.text("prefs.panel.installPluginTitle", defaultValue: "Install Local Plugin (Select Folder or .zip Archive)")
        panel.prompt = GotooL10n.text("prefs.panel.installPrompt", defaultValue: "Install")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.folder, .zip]
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let url = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            await self.performLocalPluginInstall(from: url)
        }
    }

    internal func performLocalPluginInstall(
        from url: URL,
        pluginManager: PluginManager = .shared
    ) async {
        let hostWindow = window
        let inspection: PluginInstallInspection
        switch await pluginManager.inspectPluginPackageAsync(at: url) {
        case .success(let result):
            inspection = result
        case .failure(let err):
            let mapped = UserFacingErrorMapper.map(
                err,
                action: GotooL10n.text("prefs.plugins.action.install", defaultValue: "Install plugin")
            )
            presentStatus(mapped.inlineSummary, severity: .error)
            WindowSheetCoordinator.inform(
                in: hostWindow,
                title: GotooL10n.text("prefs.plugins.error.installTitle", defaultValue: "Could Not Install Plugin"),
                message: mapped.alertInformativeText,
                okTitle: GotooL10n.text("prefs.common.ok", defaultValue: "OK"),
                style: .warning
            )
            showPage(.plugins, preserveScroll: true)
            return
        }

        let prompt = Self.makePluginInstallConfirmationPrompt(for: inspection)
        let confirmed = await WindowSheetCoordinator.confirm(
            in: hostWindow,
            title: prompt.title,
            message: prompt.message,
            confirmTitle: prompt.confirmTitle,
            style: prompt.isWarning ? .warning : .informational,
            isDestructive: prompt.isDestructive
        )
        guard confirmed else { return }

        switch await pluginManager.installPluginAsync(
            from: url,
            expectedSHA256: inspection.sha256,
            allowReplace: inspection.willReplaceExisting,
            approvedPermissions: inspection.manifest.permissions
        ) {
        case .success(let res):
            AppState.shared.notifyPluginSettingsChanged()
            refreshServiceStatusCard()
            presentStatus(
                String(format: GotooL10n.text("prefs.status.pluginInstalled", defaultValue: "Installed plugin %@ v%@"), res.pluginID, res.version),
                severity: .success)
            showPage(.plugins, preserveScroll: true)
        case .failure(let err):
            let mapped = UserFacingErrorMapper.map(
                err,
                action: GotooL10n.text("prefs.plugins.action.install", defaultValue: "Install plugin")
            )
            presentStatus(mapped.inlineSummary, severity: .error)
            WindowSheetCoordinator.inform(
                in: hostWindow,
                title: GotooL10n.text("prefs.plugins.error.installTitle", defaultValue: "Could Not Install Plugin"),
                message: mapped.alertInformativeText,
                okTitle: GotooL10n.text("prefs.common.ok", defaultValue: "OK"),
                style: .warning
            )
            showPage(.plugins, preserveScroll: true)
        }
    }

    @objc private func approvePluginPermissionsClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, raw.hasPrefix("pluginapprove:") else { return }
        let pluginID = String(raw.dropFirst("pluginapprove:".count))
        guard let plugin = PluginManager.shared.plugin(id: pluginID), plugin.source == .installed else { return }
        let hostWindow = window
        let inspection = PluginInstallInspection(manifest: plugin.manifest, willReplaceExisting: false)
        let basePrompt = Self.makePluginInstallConfirmationPrompt(for: inspection)
        let title = String(
            format: GotooL10n.text("prefs.plugins.confirm.approveTitle", defaultValue: "Approve Permissions for \"%@\"?"),
            plugin.localizedName
        )
        let confirmTitle = GotooL10n.text("prefs.plugins.approvePermissionsBtn", defaultValue: "Approve Permissions")
        Task { @MainActor [weak self] in
            let confirmed = await WindowSheetCoordinator.confirm(
                in: hostWindow,
                title: title,
                message: basePrompt.message,
                confirmTitle: confirmTitle,
                style: basePrompt.isWarning ? .warning : .informational,
                isDestructive: false
            )
            guard confirmed, let self else { return }
            AppState.shared.updateSettings { settings in
                settings.pluginSystem.setApprovedPermissions(plugin.manifest.permissions, for: plugin.id)
            }
            AppState.shared.notifyPluginSettingsChanged()
            self.refreshServiceStatusCard()
            self.presentStatus(
                String(
                    format: GotooL10n.text("prefs.status.pluginPermissionsApproved", defaultValue: "Approved permissions for plugin: %@"),
                    plugin.id
                ),
                severity: .success
            )
            self.showPage(.plugins, preserveScroll: true)
        }
    }

    @objc private func openRightPanelPluginFromPrefsClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, raw.hasPrefix("pluginopen:") else { return }
        let pluginID = String(raw.dropFirst("pluginopen:".count))
        onOpenRightPanelPlugin?(pluginID)
    }

    @objc private func uninstallPluginClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, raw.hasPrefix("pluginuninstall:") else { return }
        let pluginID = String(raw.dropFirst("pluginuninstall:".count))
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performPluginUninstall(pluginID: pluginID)
        }
    }

    internal func performPluginUninstall(
        pluginID: String,
        pluginManager: PluginManager = .shared,
        rightPanelContainers: [RightPanelContainerView]? = nil
    ) async {
        let hostWindow = window
        let pluginName = pluginManager.plugin(id: pluginID)?.localizedName ?? pluginID
        let containers = rightPanelContainers ?? GotooWindowManager.shared.allControllers.map(\.rightPanelContainer)

        let dirtyResolved = await RightPanelContainerView.resolveDirtyPluginHostsBeforeUninstall(
            for: pluginID,
            pluginName: pluginName,
            containers: containers,
            in: hostWindow
        )
        guard dirtyResolved else { return }

        let confirmed = await WindowSheetCoordinator.confirm(
            in: hostWindow,
            title: String(
                format: GotooL10n.text("prefs.plugins.confirm.uninstallTitle", defaultValue: "Uninstall Plugin \"%@\"?"),
                pluginName
            ),
            message: String(
                format: GotooL10n.text(
                    "prefs.plugins.confirm.uninstallMessage",
                    defaultValue: "This will remove \"%@\" (%@) from your installed plugins folder. This action cannot be undone."
                ),
                pluginName,
                pluginID
            ),
            confirmTitle: GotooL10n.text("prefs.plugins.uninstallBtn", defaultValue: "Uninstall"),
            cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .warning,
            isDestructive: true
        )
        guard confirmed else { return }

        let result = await pluginManager.uninstallPluginAsync(id: pluginID)
        switch result {
        case .success:
            AppState.shared.notifyPluginSettingsChanged()
            refreshServiceStatusCard()
            presentStatus(
                String(format: GotooL10n.text("prefs.status.pluginUninstalled", defaultValue: "Uninstalled plugin: %@"), pluginID),
                severity: .info
            )
            showPage(.plugins, preserveScroll: true)
        case .failure(let err):
            let mapped = UserFacingErrorMapper.map(
                err,
                action: GotooL10n.text("prefs.plugins.action.uninstall", defaultValue: "Uninstall plugin")
            )
            presentStatus(mapped.inlineSummary, severity: .error)
            WindowSheetCoordinator.inform(
                in: hostWindow,
                title: GotooL10n.text("prefs.plugins.error.uninstallTitle", defaultValue: "Could Not Uninstall Plugin"),
                message: mapped.alertInformativeText,
                okTitle: GotooL10n.text("prefs.common.ok", defaultValue: "OK"),
                style: .warning
            )
        }
    }

    @objc private func addLocalDevPluginDirClicked() {
        let panel = NSOpenPanel()
        panel.title = GotooL10n.text("prefs.panel.mountDevPluginTitle", defaultValue: "Select Unpacked Local Plugin Folder")
        panel.prompt = GotooL10n.text("prefs.panel.mountPrompt", defaultValue: "Mount")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let urls = await WindowSheetCoordinator.presentOpenPanel(panel, in: hostWindow) else { return }
            let paths = urls.map(\.path)
            guard !paths.isEmpty, let self else { return }
            AppState.shared.updateSettings { $0.pluginSystem.addLocalDevPluginPaths(paths) }
            await PluginManager.shared.reloadAllAsync()
            AppState.shared.notifyPluginSettingsChanged()
            self.refreshServiceStatusCard()
            self.showPage(.developer, preserveScroll: true)
        }
    }

    @objc private func removeLocalDevPluginDirClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, raw.hasPrefix("devpluginremove:") else { return }
        let targetPath = String(raw.dropFirst("devpluginremove:".count))
        AppState.shared.updateSettings { $0.pluginSystem.removeLocalDevPluginPath(targetPath) }
        Task { @MainActor [weak self] in
            await PluginManager.shared.reloadAllAsync()
            AppState.shared.notifyPluginSettingsChanged()
            self?.refreshServiceStatusCard()
            self?.showPage(.developer, preserveScroll: true)
        }
    }

    @objc private func revealLocalDevPluginDirClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, raw.hasPrefix("devpluginreveal:") else { return }
        let targetPath = String(raw.dropFirst("devpluginreveal:".count))
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: targetPath)])
    }

    @objc private func openSupportSubdirClicked(_ sender: NSButton) {
        let fm = FileManager.default
        let rawID = sender.identifier?.rawValue ?? "datadir:support"
        let target: URL
        switch rawID {
        case "datadir:index":
            target = SQLiteDatabase.defaultDatabaseURL.deletingLastPathComponent()
        case "datadir:pending":
            target = MCPServerBridge.defaultPendingPlansDirectory
        case "datadir:plugins":
            target = SettingsStore.defaultPluginsDirectory
        case "datadir:plugindata":
            target = SettingsStore.defaultPluginDataDirectory
        default:
            target = SettingsStore.defaultDirectory
        }
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    @objc private func exportDiagnosticsClicked() {
        let panel = NSSavePanel()
        panel.title = GotooL10n.text("prefs.panel.exportDiagTitle", defaultValue: "Export Gotoo Diagnostics")
        panel.nameFieldStringValue = DiagnosticsService.defaultExportFilename()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let destinationURL = await WindowSheetCoordinator.presentSavePanel(panel, in: hostWindow) else { return }
            do {
                try DiagnosticsService.exportDiagnosticsBundle(
                    settings: AppState.shared.settings,
                    to: destinationURL
                )
                NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
                self?.presentStatus(
                    String(
                        format: GotooL10n.text("prefs.status.diagnosticsExported", defaultValue: "Exported diagnostics: %@"), destinationURL.lastPathComponent),
                    severity: .success)
            } catch {
                DiagnosticsService.diagnosticsLogger.error(
                    "Preferences diagnostics export failed: \(error.localizedDescription, privacy: .public)"
                )
                let mapped = UserFacingErrorMapper.map(
                    error,
                    action: GotooL10n.text("diagnostics.action.export", defaultValue: "Export diagnostics")
                )
                self?.presentStatus(mapped.inlineSummary, severity: .error)
            }
        }
    }

    private func makeOpenPluginSpecButton() -> GotooPillButton {
        let btn = GotooPillButton(
            title: GotooL10n.text("prefs.serviceHub.btn.openSpec", defaultValue: "Open Spec"),
            symbol: "doc.text",
            style: .neutral
        )
        btn.controlSize = .small
        btn.target = self
        btn.action = #selector(openPluginArchSpecClicked)
        return btn
    }

    @objc private func openPluginArchSpecClicked() {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let bundleSpec = Bundle.main.url(forResource: "plugin-architecture-spec", withExtension: "md") {
            candidates.append(bundleSpec)
        }
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("docs/plugin-architecture-spec.md"))

        if let existing = candidates.first(where: { fm.fileExists(atPath: $0.path) }) {
            NSWorkspace.shared.open(existing)
        } else {
            presentStatus(
                GotooL10n.text("prefs.status.specPathHint", defaultValue: "Specification is located at docs/plugin-architecture-spec.md in the repository"),
                severity: .info)
        }
    }

    @objc private func openMCPHelpSummaryClicked() {
        WindowSheetCoordinator.inform(
            in: window,
            title: GotooL10n.text("prefs.serviceHub.mcpHelpTitle", defaultValue: "Gotoo MCP Setup Summary"),
            message: SystemIntegrationService.mcpHelpSummaryText(),
            okTitle: GotooL10n.text("prefs.common.ok", defaultValue: "OK")
        )
    }

    @objc private func openTailscaleLoginURLClicked() {
        let status = AppState.shared.tailscaleStatus
        guard let raw = status.authURL, !raw.isEmpty else { return }
        let allowedControlURL: String? =
            status.source == .embedded
            ? (status.controlURL ?? AppState.shared.settings.tailscaleEmbeddedControlURL)
            : nil
        guard let url = TailscaleService.validatedAuthURL(raw, allowedControlURL: allowedControlURL) else {
            presentStatus(
                GotooL10n.text(
                    "prefs.status.blockedUnsafeTailscaleLogin",
                    defaultValue: "Blocked unsafe Tailscale login link"
                ),
                severity: .error
            )
            return
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func copyTailscaleAuthURLClicked() {
        guard let raw = AppState.shared.tailscaleStatus.authURL, !raw.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(raw, forType: .string)
        presentStatus(GotooL10n.text("prefs.status.copiedTailscaleLogin", defaultValue: "Copied Tailscale login link"), severity: .info)
    }

    @objc private func requestEmbeddedLoginClicked() {
        AppState.shared.requestEmbeddedTailscaleLogin()
    }

    @objc private func openTailscaleAdminMachinesClicked() {
        if let url = URL(string: "https://login.tailscale.com/admin/machines") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func copyTailscaleSelfAddressClicked() {
        guard let addr = AppState.shared.tailscaleStatus.selfNode?.preferredConnectHost, !addr.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(addr, forType: .string)
        presentStatus(
            String(format: GotooL10n.text("prefs.status.copiedTailscaleAddr", defaultValue: "Copied local Tailscale address: %@"), addr), severity: .info)
    }

    @objc private func logoutEmbeddedTailscaleClicked() {
        AppState.shared.logoutEmbeddedTailscale()
        showPage(.remoteHosts, preserveScroll: true)
    }

    @objc private func retryTailscaleClicked() {
        if AppState.shared.settings.tailscaleEmbeddedEnabled && AppState.shared.settings.tailscaleConnectionMode != .systemApp {
            AppState.shared.enableEmbeddedTailscale(authKey: nil)
        } else {
            AppState.shared.refreshTailscaleAndSSHAsync(force: true)
        }
    }

    @objc private func copyTailscaleErrorClicked() {
        let msg = AppState.shared.tailscaleStatus.state.statusDescription
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(msg, forType: .string)
        presentStatus(GotooL10n.text("prefs.status.copiedError", defaultValue: "Copied error message"), severity: .info)
    }

    @objc private func openSystemTailscaleAppClicked() {
        _ = TailscaleService.openTailscaleApp()
    }

    private func commitEmbeddedHostnameOnly() {
        guard let tsHostnameField else { return }
        let clean = tsHostnameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings { $0.tailscaleEmbeddedHostname = clean }
    }

    @objc private func renameEmbeddedTailscaleClicked() {
        guard let tsHostnameField else { return }
        let raw = tsHostnameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetName = raw.isEmpty ? TailscaleService.defaultEmbeddedHostname() : raw
        if AppState.shared.tailscaleStatus.source == .embedded && AppState.shared.tailscaleStatus.state.isRunning {
            AppState.shared.renameEmbeddedTailscale(hostname: targetName)
        } else {
            switch TailscaleService.validateDNSLabel(targetName) {
            case .success(let valid):
                AppState.shared.updateSettings { $0.tailscaleEmbeddedHostname = valid }
                presentStatus(
                    String(format: GotooL10n.text("prefs.status.savedTailscaleHostname", defaultValue: "Saved Tailscale hostname: %@"), valid),
                    severity: .success)
            case .failure(let err):
                presentStatus(err.message, severity: .error)
            }
        }
    }

    private func scheduleCommitEmbeddedControlURL() {
        tsControlURLDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.tsControlURLDebounce = nil
            self?.commitEmbeddedControlURL()
        }
        tsControlURLDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func commitEmbeddedControlURL() {
        tsControlURLDebounce = nil
        guard let tsControlURLField else { return }
        let clean = tsControlURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings { $0.tailscaleEmbeddedControlURL = clean }
    }

    private func scheduleCommitEmbeddedTags() {
        tsTagsDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.tsTagsDebounce = nil
            self?.commitEmbeddedTags()
        }
        tsTagsDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func commitEmbeddedTags() {
        tsTagsDebounce = nil
        guard let tsTagsField else { return }
        let clean = tsTagsField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings { $0.tailscaleEmbeddedTags = clean }
    }

    private func scheduleCommitCustomTailscaleCLI() {
        tsCustomCLIDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.tsCustomCLIDebounce = nil
            self?.commitCustomTailscaleCLI()
        }
        tsCustomCLIDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func commitCustomTailscaleCLI() {
        tsCustomCLIDebounce = nil
        guard let tsCustomCLIField else { return }
        let clean = tsCustomCLIField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings { $0.customTailscaleCLIPath = clean }
    }

    @objc private func enrollEmbeddedWithAuthKeyClicked() {
        commitEmbeddedHostnameOnly()
        commitEmbeddedControlURL()
        commitEmbeddedTags()
        let key = tsAuthKeyField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else {
            presentStatus(
                GotooL10n.text("prefs.status.enterAuthKeyFirst", defaultValue: "Please enter a one-time Tailscale Auth Key first"), severity: .error)
            return
        }
        tsAuthKeyField?.stringValue = ""
        AppState.shared.enableEmbeddedTailscale(authKey: key)
    }

    @objc private func openSSHQuickConnectClicked() {
        if let onOpenSSHQuickConnect {
            onOpenSSHQuickConnect()
        } else {
            let ctrl = SSHQuickConnectWindowController()
            ctrl.showWindow(nil)
            ctrl.window?.makeKeyAndOrderFront(nil)
        }
    }

    private func commitHiddenPatterns() {
        hiddenPatternsDebounce = nil
        guard let hiddenPatternsField else { return }
        let parsed = hiddenPatternsField.stringValue
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        AppState.shared.updateSettings { $0.customHiddenPatterns = parsed }
        AppState.shared.applyDensity(AppState.shared.settings.density)
    }

    private func scheduleCommitCustomTerminalCommand() {
        customTerminalCommandDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.customTerminalCommandDebounce = nil
            self?.commitCustomTerminalCommand()
        }
        customTerminalCommandDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func commitCustomTerminalCommand() {
        customTerminalCommandDebounce = nil
        guard let customTerminalCommandField else { return }
        let cmd = customTerminalCommandField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings { $0.customTerminalCommand = cmd }
        AppState.shared.notifyTerminalSettingsChanged()
    }

    private func scheduleCommitCustomDiffCommand() {
        customDiffCommandDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.customDiffCommandDebounce = nil
            self?.commitCustomDiffCommand()
        }
        customDiffCommandDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func commitCustomDiffCommand() {
        customDiffCommandDebounce = nil
        guard let customDiffCommandField else { return }
        let cmd = customDiffCommandField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppState.shared.updateSettings {
            $0.customDiffToolCommand = cmd
            if !cmd.isEmpty && $0.diffToolPreset.isEmpty {
                $0.diffToolPreset = DiffToolPreset.custom.rawValue
            }
        }
    }

    private static func parsedBandwidthLimitKBps(from rawText: String) -> Int {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = Int(trimmed) else { return 0 }
        return max(0, parsed)
    }

    private func scheduleCommitUploadBandwidthLimit() {
        uploadBandwidthLimitDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.uploadBandwidthLimitDebounce = nil
            self?.commitUploadBandwidthLimit()
        }
        uploadBandwidthLimitDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func commitUploadBandwidthLimit() {
        uploadBandwidthLimitDebounce = nil
        guard let uploadBandwidthLimitField else { return }
        let limit = Self.parsedBandwidthLimitKBps(from: uploadBandwidthLimitField.stringValue)
        isCommittingBandwidthLimits = true
        defer { isCommittingBandwidthLimits = false }
        AppState.shared.updateSettings { $0.uploadBandwidthLimitKBps = limit }
        TaskQueue.shared.uploadBandwidthLimitKBps = limit
    }

    private func scheduleCommitDownloadBandwidthLimit() {
        downloadBandwidthLimitDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.downloadBandwidthLimitDebounce = nil
            self?.commitDownloadBandwidthLimit()
        }
        downloadBandwidthLimitDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    @objc private func handleBandwidthLimitsDidChangeNotification() {
        syncBandwidthLimitFieldsFromTaskQueue()
    }

    private func syncBandwidthLimitFieldsFromTaskQueue() {
        guard !isCommittingBandwidthLimits else { return }
        let up = TaskQueue.shared.uploadBandwidthLimitKBps
        let down = TaskQueue.shared.downloadBandwidthLimitKBps
        if let field = uploadBandwidthLimitField, uploadBandwidthLimitDebounce == nil, !isEditingCapsuleField(field) {
            let expected = up > 0 ? "\(up)" : ""
            if field.stringValue != expected {
                field.stringValue = expected
            }
        }
        if let field = downloadBandwidthLimitField, downloadBandwidthLimitDebounce == nil, !isEditingCapsuleField(field) {
            let expected = down > 0 ? "\(down)" : ""
            if field.stringValue != expected {
                field.stringValue = expected
            }
        }
    }

    private func isEditingCapsuleField(_ capsule: GotooCapsuleTextField) -> Bool {
        guard let editor = capsule.window?.firstResponder as? NSTextView else { return false }
        return editor.delegate as AnyObject? === capsule.textField
    }

    private func scheduleCommitDefaultUploadFileMode() {
        defaultUploadFileModeDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.defaultUploadFileModeDebounce = nil
            self?.commitDefaultUploadFileMode(normalizeFieldText: false)
        }
        defaultUploadFileModeDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func commitDefaultUploadFileMode(normalizeFieldText: Bool) {
        defaultUploadFileModeDebounce = nil
        guard let field = defaultUploadFileModeField else { return }
        let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            AppState.shared.updateSettings { $0.defaultUploadFileMode = nil }
            if normalizeFieldText, !field.stringValue.isEmpty {
                field.stringValue = ""
            }
            return
        }
        if let normalized = TransferMetadataPolicy.normalizeOctalMode(raw) {
            AppState.shared.updateSettings { $0.defaultUploadFileMode = normalized }
            if normalizeFieldText, field.stringValue != normalized {
                field.stringValue = normalized
            }
        } else if normalizeFieldText {
            field.stringValue = AppState.shared.settings.defaultUploadFileMode ?? ""
        }
    }

    private func scheduleCommitDefaultUploadFolderMode() {
        defaultUploadFolderModeDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.defaultUploadFolderModeDebounce = nil
            self?.commitDefaultUploadFolderMode(normalizeFieldText: false)
        }
        defaultUploadFolderModeDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func commitDefaultUploadFolderMode(normalizeFieldText: Bool) {
        defaultUploadFolderModeDebounce = nil
        guard let field = defaultUploadFolderModeField else { return }
        let raw = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            AppState.shared.updateSettings { $0.defaultUploadFolderMode = nil }
            if normalizeFieldText, !field.stringValue.isEmpty {
                field.stringValue = ""
            }
            return
        }
        if let normalized = TransferMetadataPolicy.normalizeOctalMode(raw) {
            AppState.shared.updateSettings { $0.defaultUploadFolderMode = normalized }
            if normalizeFieldText, field.stringValue != normalized {
                field.stringValue = normalized
            }
        } else if normalizeFieldText {
            field.stringValue = AppState.shared.settings.defaultUploadFolderMode ?? ""
        }
    }

    private func commitDownloadBandwidthLimit() {
        downloadBandwidthLimitDebounce = nil
        guard let downloadBandwidthLimitField else { return }
        let limit = Self.parsedBandwidthLimitKBps(from: downloadBandwidthLimitField.stringValue)
        isCommittingBandwidthLimits = true
        defer { isCommittingBandwidthLimits = false }
        AppState.shared.updateSettings { $0.downloadBandwidthLimitKBps = limit }
        TaskQueue.shared.downloadBandwidthLimitKBps = limit
    }

    @objc private func setAsDefaultFileManagerClicked() {
        guard !isUpdatingDefaultFileManager else { return }
        isUpdatingDefaultFileManager = true
        setDefaultFileManagerBtn?.isEnabled = false
        restoreFinderDefaultBtn?.isEnabled = false
        defaultFileManagerStatusLabel?.stringValue = GotooL10n.text("prefs.general.defaultFM.updating", defaultValue: "Updating default file manager setting…")
        defaultFileManagerStatusLabel?.textColor = AppState.shared.resolvedTheme.inkSecondary

        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.defaultFileManagerService.setGotooAsDefault()
            self.finishDefaultFileManagerUpdate(
                result: result,
                successStatus: GotooL10n.text(
                    "prefs.general.defaultFM.setSuccess", defaultValue: "Gotoo is now the default file manager (some running apps require a restart)")
            )
        }
    }

    @objc private func restoreFinderDefaultClicked() {
        guard !isUpdatingDefaultFileManager else { return }
        isUpdatingDefaultFileManager = true
        setDefaultFileManagerBtn?.isEnabled = false
        restoreFinderDefaultBtn?.isEnabled = false
        defaultFileManagerStatusLabel?.stringValue = GotooL10n.text(
            "prefs.general.defaultFM.restoring", defaultValue: "Restoring default file manager setting…")
        defaultFileManagerStatusLabel?.textColor = AppState.shared.resolvedTheme.inkSecondary

        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.defaultFileManagerService.restoreFinderAsDefault()
            self.finishDefaultFileManagerUpdate(
                result: result,
                successStatus: GotooL10n.text("prefs.general.defaultFM.restoreSuccess", defaultValue: "Restored Finder as the default file manager")
            )
        }
    }

    private func finishDefaultFileManagerUpdate(result: DefaultFileManagerChangeResult, successStatus: String) {
        isUpdatingDefaultFileManager = false
        if result.succeeded {
            presentStatus(successStatus, severity: .success)
        } else if let warning = result.warningMessage {
            presentStatus(warning, severity: .info)
        } else if let error = result.errorMessage {
            presentStatus(error, severity: .error)
        }

        if selectedPage == .general {
            showPage(.general)
            let theme = AppState.shared.resolvedTheme
            if let warning = result.warningMessage {
                defaultFileManagerStatusLabel?.stringValue = warning
                defaultFileManagerStatusLabel?.textColor = theme.warning
            } else if let error = result.errorMessage {
                defaultFileManagerStatusLabel?.stringValue = error
                defaultFileManagerStatusLabel?.textColor = theme.danger
            }
        }
    }

    @objc private func browseCustomEditorClicked() {
        let panel = NSOpenPanel()
        panel.title = GotooL10n.text("prefs.panel.chooseEditorTitle", defaultValue: "Choose Custom Editor App")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        let hostWindow = window
        Task { @MainActor [weak self] in
            if let url = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) {
                AppState.shared.updateSettings { $0.customEditorApp = url.path }
                self?.presentStatus(
                    String(
                        format: GotooL10n.text("prefs.status.defaultEditorSet", defaultValue: "Default editor set to \"%@\""),
                        QuickLaunchService.displayNameForApp(at: url.path)),
                    severity: .success
                )
            }
            self?.showPage(.general, preserveScroll: true)
        }
    }

    @objc private func browseCustomTerminalClicked() {
        let panel = NSOpenPanel()
        panel.title = GotooL10n.text("prefs.panel.chooseTerminalTitle", defaultValue: "Choose Custom Terminal App")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let url = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            AppState.shared.updateSettings { $0.customTerminalApp = url.path }
            AppState.shared.notifyTerminalSettingsChanged()
            self?.showPage(.terminal, preserveScroll: true)
        }
    }

    @objc private func addAutoStashDirectoryClicked() {
        let panel = NSOpenPanel()
        panel.title = GotooL10n.text("prefs.panel.addAutoStashDirTitle", defaultValue: "Add Watched Folder for Auto-Stash")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = AutoStashService.defaultWatchDirectory
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let urls = await WindowSheetCoordinator.presentOpenPanel(panel, in: hostWindow) else { return }
            let paths = urls.map { $0.standardizedFileURL.path }
            AppState.shared.updateSettings { $0.addAutoStashDirectories(paths) }
            self?.showPage(.general, preserveScroll: true)
        }
    }

    @objc private func resetAutoStashDirectoriesClicked() {
        AppState.shared.updateSettings { $0.autoStashDirectories = [] }
        showPage(.general, preserveScroll: true)
    }

    @objc private func addMenuBarQuickAccessFolderClicked() {
        let panel = NSOpenPanel()
        panel.title = GotooL10n.text("prefs.panel.addMenuBarFolderTitle", defaultValue: "Add Quick Access Folder for Menu Bar")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let urls = await WindowSheetCoordinator.presentOpenPanel(panel, in: hostWindow) else { return }
            let paths = urls.map { $0.standardizedFileURL.path }
            AppState.shared.updateSettings { $0.addMenuBarQuickAccessFolders(paths) }
            self?.showPage(.general, preserveScroll: true)
        }
    }

    @objc private func resetMenuBarQuickAccessFoldersClicked() {
        AppState.shared.updateSettings { $0.menuBarQuickAccessFolders = [] }
        showPage(.general, preserveScroll: true)
    }

    @objc private func moveMenuBarFolderUpClicked(_ sender: NSButton) {
        let index = sender.tag
        guard index > 0 else { return }
        AppState.shared.updateSettings { $0.moveMenuBarQuickAccessFolder(from: index, to: index - 1) }
        showPage(.general, preserveScroll: true)
    }

    @objc private func moveMenuBarFolderDownClicked(_ sender: NSButton) {
        let index = sender.tag
        guard index + 1 < AppState.shared.settings.menuBarQuickAccessFolders.count else { return }
        AppState.shared.updateSettings { $0.moveMenuBarQuickAccessFolder(from: index, to: index + 1) }
        showPage(.general, preserveScroll: true)
    }

    @objc private func addPinnedQuickActionClicked() {
        guard availableQuickActionOptions.indices.contains(selectedQuickActionAddIndex) else { return }
        let option = availableQuickActionOptions[selectedQuickActionAddIndex]
        AppState.shared.updateSettings { $0.pinQuickAction(option.id) }
        showPage(.quickActions, preserveScroll: true)
    }

    @objc private func removePinnedQuickActionClicked(_ sender: NSButton) {
        let index = sender.tag
        let pinned = AppState.shared.settings.pinnedQuickActionIDs
        guard pinned.indices.contains(index) else { return }
        let actionID = pinned[index]
        AppState.shared.updateSettings { $0.unpinQuickAction(actionID) }
        showPage(.quickActions, preserveScroll: true)
    }

    @objc private func movePinnedQuickActionUpClicked(_ sender: NSButton) {
        let index = sender.tag
        guard index > 0 else { return }
        AppState.shared.updateSettings { $0.movePinnedQuickAction(from: index, to: index - 1) }
        showPage(.quickActions, preserveScroll: true)
    }

    @objc private func movePinnedQuickActionDownClicked(_ sender: NSButton) {
        let index = sender.tag
        guard index + 1 < AppState.shared.settings.pinnedQuickActionIDs.count else { return }
        AppState.shared.updateSettings { $0.movePinnedQuickAction(from: index, to: index + 1) }
        showPage(.quickActions, preserveScroll: true)
    }

    @objc private func moveContextMenuItemUpClicked(_ sender: NSButton) {
        let index = sender.tag
        guard index > 0 else { return }
        AppState.shared.updateSettings { $0.moveContextMenuItem(from: index, to: index - 1) }
        showPage(.quickActions, preserveScroll: true)
    }

    @objc private func moveContextMenuItemDownClicked(_ sender: NSButton) {
        let index = sender.tag
        guard index + 1 < ContextMenuItemID.allCases.count else { return }
        AppState.shared.updateSettings { $0.moveContextMenuItem(from: index, to: index + 1) }
        showPage(.quickActions, preserveScroll: true)
    }

    @objc private func resetQuickActionsAndContextMenuClicked() {
        AppState.shared.updateSettings { $0.resetQuickActionsAndContextMenuToDefaults() }
        showPage(.quickActions, preserveScroll: true)
    }

    @objc private func openAppleShortcutsAppClicked() {
        let shortcutsAppURL = URL(fileURLWithPath: "/System/Applications/Shortcuts.app")
        if FileManager.default.fileExists(atPath: shortcutsAppURL.path) {
            NSWorkspace.shared.openApplication(at: shortcutsAppURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        } else if let schemeURL = URL(string: "shortcuts://") {
            NSWorkspace.shared.open(schemeURL)
        }
    }

    @objc private func customizeToolbarFromPrefsClicked(_ sender: NSView) {
        if let existing = toolbarCustomizerPopover, existing.isShown {
            existing.closePopover()
            return
        }
        let popover = toolbarCustomizerPopover ?? ToolbarCustomizerPopoverController()
        popover.onDidClose = { [weak self] in
            self?.showPage(.general, preserveScroll: true)
        }
        toolbarCustomizerPopover = popover
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    @objc private func resetToolbarFromPrefsClicked() {
        AppState.shared.updateSettings { $0.resetToolbarActionsToDefault() }
        showPage(.general, preserveScroll: true)
    }

    @objc private func addCloudAIPathRuleClicked() {
        presentAddAIPathRulePanel(permission: .allowCloud)
    }

    @objc private func addLocalOnlyAIPathRuleClicked() {
        presentAddAIPathRulePanel(permission: .localOnly)
    }

    private func presentAddAIPathRulePanel(permission: AIPathPermission) {
        let panel = NSOpenPanel()
        panel.title =
            (permission == .allowCloud)
            ? GotooL10n.text("prefs.panel.addAIPathRuleAllowCloudTitle", defaultValue: "Choose Folder Allowed for Cloud AI")
            : GotooL10n.text("prefs.panel.addAIPathRuleLocalOnlyTitle", defaultValue: "Choose Folder Restricted to Local AI Only")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let urls = await WindowSheetCoordinator.presentOpenPanel(panel, in: hostWindow) else { return }
            AppState.shared.updateSettings { s in
                for url in urls {
                    s.ai.setPathPermission(permission, forPath: url.standardizedFileURL.path)
                }
                s.ai.providerPreference = Self.sanitizedAIProviderPreference(
                    s.ai.providerPreference,
                    for: s.ai.privacyMode,
                    hasCloudPathRules: s.ai.hasAllowCloudPathRules
                )
            }
            self?.showPage(.ai, preserveScroll: true)
        }
    }

    private func scheduleCommitAIIgnorePatterns() {
        aiIgnoreDebounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.aiIgnoreDebounce = nil
            self?.commitAIIgnorePatterns()
        }
        aiIgnoreDebounce = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: item)
    }

    private func commitAIIgnorePatterns() {
        aiIgnoreDebounce = nil
        guard let customIgnoreField else { return }
        let parsed = customIgnoreField.stringValue
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        AppState.shared.updateSettings { $0.ai.customIgnorePatterns = parsed }
    }

    private func refreshIndexCountAsync() {
        Task { @MainActor [weak self] in
            let count = await AppState.shared.aiCoordinator.indexedDocumentCount()
            let text = String(
                format: GotooL10n.text(
                    "prefs.ai.indexedFilesCount", defaultValue: "Currently indexed %lld local files (full-text, semantic, and image search)"), Int64(count))
            let col = AppState.shared.resolvedTheme.inkSecondary
            self?.indexStatusLabel?.stringValue = text
            self?.indexStatusLabel?.textColor = col
            self?.serviceHubIndexStatusLabel?.stringValue = text
            self?.serviceHubIndexStatusLabel?.textColor = col
        }
    }

    private var shouldSkipAutomaticLiveProbes: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["GOTOO_SNAPSHOT"] != nil || env["CI"] != nil || SettingsStore.isRunningUnitTests
    }

    private func probeEnginesAsync(force: Bool = false) {
        if shouldSkipAutomaticLiveProbes && !force {
            return
        }
        engineProbeGeneration &+= 1
        let gen = engineProbeGeneration
        probeEnginesBtn?.isEnabled = false
        let theme = AppState.shared.resolvedTheme
        let aiSettings = AppState.shared.settings.ai
        engineStatusLabel?.stringValue =
            (aiSettings.privacyMode == .hybridOptIn || aiSettings.hasAllowCloudPathRules)
            ? GotooL10n.text("prefs.ai.probingAll", defaultValue: "Checking on-device, local model, and cloud BYOK connectivity…")
            : GotooL10n.text("prefs.ai.probingLocal", defaultValue: "Checking on-device and local model connectivity…")
        engineStatusLabel?.textColor = theme.inkSecondary
        let cloudKey = KeychainHelper.loadPassword(account: "gotoo-ai-cloud-key")
        Task { @MainActor [weak self] in
            let status = await AppState.shared.aiCoordinator.probeEngineStatus(settings: aiSettings, cloudAPIKey: cloudKey)
            guard let self, self.engineProbeGeneration == gen else { return }
            self.probeEnginesBtn?.isEnabled = true
            self.engineStatusLabel?.stringValue = status
            self.engineStatusLabel?.textColor = AppState.shared.resolvedTheme.inkPrimary
        }
    }

    @objc private func probeEnginesClicked(_ sender: NSButton) {
        probeEnginesAsync(force: true)
    }

    @objc private func rebuildIndexClicked() {
        let text = GotooL10n.text("prefs.ai.updatingIndex", defaultValue: "Updating local file index; stats will refresh automatically…")
        let col = AppState.shared.resolvedTheme.accent
        indexStatusLabel?.stringValue = text
        indexStatusLabel?.textColor = col
        serviceHubIndexStatusLabel?.stringValue = text
        serviceHubIndexStatusLabel?.textColor = col
        if let onRebuildSemanticIndex {
            onRebuildSemanticIndex()
        } else {
            let root = AppState.activeWindowState.activePane?.currentURL ?? FileManager.default.homeDirectoryForCurrentUser
            AppState.shared.aiCoordinator.scheduleBackgroundIndex(for: root, settings: AppState.shared.settings.ai, force: true)
        }
    }

    @objc private func clearIndexClicked() {
        Task { @MainActor [weak self] in
            let ok = await AppState.shared.aiCoordinator.clearSemanticIndex()
            let theme = AppState.shared.resolvedTheme
            if ok {
                self?.indexStatusLabel?.stringValue = GotooL10n.text("prefs.ai.indexCleared", defaultValue: "Local semantic index cleared (0 files)")
                self?.indexStatusLabel?.textColor = theme.success
            } else {
                self?.indexStatusLabel?.stringValue = GotooL10n.text(
                    "prefs.ai.indexClearFailed", defaultValue: "Index database is not initialized or failed to clear")
                self?.indexStatusLabel?.textColor = theme.warning
            }
        }
    }

    @objc private func openCloudDriveManagerClicked() {
        if let onOpenCloudDriveManager {
            onOpenCloudDriveManager()
        } else {
            let ctrl = CloudDriveWindowController()
            ctrl.onAccountSaved = { [weak self] _ in
                guard let self else { return }
                self.showPage(self.selectedPage)
            }
            cloudDriveFallbackWindow = ctrl
            ctrl.showWindow(nil)
            ctrl.window?.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func openConnectServerClicked() {
        if let onOpenConnectServer {
            onOpenConnectServer()
        } else {
            let ctrl = ConnectServerWindowController()
            ctrl.showWindow(nil)
            ctrl.window?.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func openImportBookmarksClicked() {
        if let onOpenImportBookmarks {
            onOpenImportBookmarks()
        } else {
            let ctrl = BookmarkImportWindowController()
            ctrl.onImportCompleted = { [weak self] plan in
                self?.handleBookmarkImportCompleted(plan)
            }
            bookmarkImportController = ctrl
            ctrl.showWindow(nil)
            ctrl.window?.makeKeyAndOrderFront(nil)
        }
    }

    internal func handleBookmarkImportCompleted(_ plan: BookmarkImportPlanResult) {
        showPage(.locations, preserveScroll: true)
        announcementService.announce(
            BookmarkImportOutcomeFormatter.summary(for: plan),
            priority: .medium,
            channel: .bookmarkImport,
            element: window
        )
    }

    @objc private func clearRecentLocationsClicked() {
        AppState.shared.updateSettings { $0.recentLocations.removeAll() }
        AppState.shared.rebuildSidebarNodes()
        showPage(.locations)
    }

    @objc private func clearFolderSortPreferencesClicked() {
        AppState.shared.updateSettings { $0.clearAllFolderPreferences() }
        AppState.shared.applyGlobalSortDefaults(applyToActivePane: true)
        showPage(.interface)
    }

    @objc private func resetTextScaleClicked() {
        AppState.shared.resetTextScale()
    }

    @objc private func addColorRuleClicked() {
        let raw = newColorRuleExtField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let exts = raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty }
        guard !exts.isEmpty else { return }
        let paletteIdx = AppState.shared.settings.fileColorRules.count % LocationColorPalette.options.count
        let chosen = LocationColorPalette.options[paletteIdx]
        let rule = FileColorRule(
            name: String(format: GotooL10n.text("prefs.themes.customColorRuleName", defaultValue: "Custom: .%@"), exts.joined(separator: "/.")),
            isEnabled: true,
            target: .filesOnly,
            extensions: exts,
            textColorHex: chosen.hex,
            backgroundColorHex: chosen.hex
        )
        AppState.shared.updateSettings {
            $0.fileColoringEnabled = true
            $0.fileColorRules.append(rule)
        }
        AppState.shared.applyDensity(AppState.shared.settings.density)
        showPage(.themes)
    }

    @objc private func resetColorRulesClicked() {
        AppState.shared.updateSettings {
            $0.fileColorRules = FileColoringService.defaultPresetRules
        }
        AppState.shared.applyDensity(AppState.shared.settings.density)
        showPage(.themes)
    }

    @objc private func addSkipRuleClicked() {
        let raw = newSkipRulePatternField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let patterns = raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !patterns.isEmpty else { return }
        let rule = TransferSkipRule(
            name: String(
                format: GotooL10n.text("prefs.general.skipRules.customRuleName", defaultValue: "Custom: %@"),
                patterns.joined(separator: ", ")
            ),
            isEnabled: true,
            target: .any,
            matchField: .name,
            matchMode: .glob,
            patterns: patterns
        )
        AppState.shared.updateSettings {
            $0.transferSkipRulesEnabled = true
            $0.transferSkipRules.append(rule)
        }
        showPage(.general, preserveScroll: true)
    }

    @objc private func resetSkipRulesClicked() {
        AppState.shared.updateSettings {
            $0.transferSkipRules = TransferSkipRuleEngine.defaultPresetRules
        }
        showPage(.general, preserveScroll: true)
    }

    internal static func makeSkipRuleAccessoryForm(
        for existing: TransferSkipRule
    ) -> (
        form: GotooAccessoryFormView,
        nameField: NSTextField,
        patternsField: NSTextField,
        targetPop: NSPopUpButton,
        fieldPop: NSPopUpButton,
        modePop: NSPopUpButton,
        minSizeField: NSTextField,
        maxSizeField: NSTextField
    ) {
        let form = GotooAccessoryFormView(
            baseWidth: 380,
            maxWidth: 500,
            baseLabelWidth: 112,
            baseControlHeight: 26,
            baseRowSpacing: 8,
            baseVerticalPadding: 6,
            baseFontSize: 11.5,
            labelAlignment: .right
        )

        let nameField = form.addLabeledTextField(
            labelText: GotooL10n.text("prefs.general.skipRules.fieldName", defaultValue: "Rule Name"),
            value: existing.name,
            placeholder: GotooL10n.text("prefs.general.skipRules.fieldNamePlaceholder", defaultValue: "e.g. Build Artifacts")
        )
        let patternsField = form.addLabeledTextField(
            labelText: GotooL10n.text("prefs.general.skipRules.fieldPatterns", defaultValue: "Patterns"),
            value: existing.patterns.joined(separator: ", "),
            placeholder: "*.tmp, node_modules"
        )
        let targetPop = form.addLabeledPopUp(
            labelText: GotooL10n.text("prefs.general.skipRules.fieldTarget", defaultValue: "Target"),
            titles: TransferSkipRuleTarget.allCases.map(\.localizedTitle),
            selectedIndex: TransferSkipRuleTarget.allCases.firstIndex(of: existing.target) ?? 0
        )
        let fieldPop = form.addLabeledPopUp(
            labelText: GotooL10n.text("prefs.general.skipRules.fieldMatchField", defaultValue: "Match On"),
            titles: TransferSkipMatchField.allCases.map(\.localizedTitle),
            selectedIndex: TransferSkipMatchField.allCases.firstIndex(of: existing.matchField) ?? 0
        )
        let modePop = form.addLabeledPopUp(
            labelText: GotooL10n.text("prefs.general.skipRules.fieldMatchMode", defaultValue: "Match Mode"),
            titles: TransferSkipMatchMode.allCases.map(\.localizedTitle),
            selectedIndex: TransferSkipMatchMode.allCases.firstIndex(of: existing.matchMode) ?? 0
        )

        let minMBStr = existing.minSizeBytes.map { String(format: "%.2f", Double($0) / 1_048_576.0) } ?? ""
        let maxMBStr = existing.maxSizeBytes.map { String(format: "%.2f", Double($0) / 1_048_576.0) } ?? ""
        let minSizeField = form.addLabeledTextField(
            labelText: GotooL10n.text("prefs.general.skipRules.fieldMinSize", defaultValue: "Min Size (MB)"),
            value: minMBStr,
            placeholder: ""
        )
        let maxSizeField = form.addLabeledTextField(
            labelText: GotooL10n.text("prefs.general.skipRules.fieldMaxSize", defaultValue: "Max Size (MB)"),
            value: maxMBStr,
            placeholder: ""
        )

        return (form, nameField, patternsField, targetPop, fieldPop, modePop, minSizeField, maxSizeField)
    }

    @objc private func editSkipRuleClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
            raw.hasPrefix("skipruleedit:"),
            let ruleID = UUID(uuidString: String(raw.dropFirst("skipruleedit:".count))),
            let existing = AppState.shared.settings.transferSkipRules.first(where: { $0.id == ruleID })
        else { return }

        let alert = NSAlert()
        alert.messageText = GotooL10n.text("prefs.general.skipRules.editTitle", defaultValue: "Edit Transfer Skip Rule")
        alert.informativeText = GotooL10n.text(
            "prefs.general.skipRules.editSub",
            defaultValue: "Separate multiple patterns with commas. Leave size or age fields blank to disable thresholds."
        )
        alert.addButton(withTitle: GotooL10n.text("prefs.common.save", defaultValue: "Save"))
        alert.addButton(withTitle: GotooL10n.text("prefs.common.cancel", defaultValue: "Cancel"))

        let (container, nameField, patternsField, targetPop, fieldPop, modePop, minSizeField, maxSizeField) =
            Self.makeSkipRuleAccessoryForm(for: existing)
        alert.accessoryView = container

        let applyEdit: () -> Void = { [weak self] in
            let updatedName = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let updatedPatterns = patternsField.stringValue
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let target = TransferSkipRuleTarget.allCases[safe: targetPop.indexOfSelectedItem] ?? existing.target
            let matchField = TransferSkipMatchField.allCases[safe: fieldPop.indexOfSelectedItem] ?? existing.matchField
            let matchMode = TransferSkipMatchMode.allCases[safe: modePop.indexOfSelectedItem] ?? existing.matchMode

            if matchMode == .regex, let bad = updatedPatterns.first(where: { !TransferSkipRuleEngine.isValidRegex($0) }) {
                let errTitle = GotooL10n.text("prefs.general.skipRules.invalidRegexTitle", defaultValue: "Invalid Regular Expression")
                let errMessage = String(
                    format: GotooL10n.text("prefs.general.skipRules.invalidRegexSub", defaultValue: "Pattern \"%@\" is not a valid regular expression."),
                    bad
                )
                WindowSheetCoordinator.inform(in: self?.window, title: errTitle, message: errMessage, style: .warning)
                return
            }

            let minBytes: Int64? = Double(minSizeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0 >= 0 ? Int64($0 * 1_048_576.0) : nil
            }
            let maxBytes: Int64? = Double(maxSizeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0 >= 0 ? Int64($0 * 1_048_576.0) : nil
            }

            AppState.shared.updateSettings { s in
                if let idx = s.transferSkipRules.firstIndex(where: { $0.id == ruleID }) {
                    s.transferSkipRules[idx].name = updatedName.isEmpty ? existing.name : updatedName
                    s.transferSkipRules[idx].patterns = updatedPatterns
                    s.transferSkipRules[idx].target = target
                    s.transferSkipRules[idx].matchField = matchField
                    s.transferSkipRules[idx].matchMode = matchMode
                    s.transferSkipRules[idx].minSizeBytes = minBytes
                    s.transferSkipRules[idx].maxSizeBytes = maxBytes
                }
            }
            self?.showPage(.general, preserveScroll: true)
        }

        Task { @MainActor [weak self] in
            let response = await WindowSheetCoordinator.presentConfiguredAlert(alert, in: self?.window)
            if response == .alertFirstButtonReturn {
                applyEdit()
            }
        }
    }

    @objc private func addEditorRuleClicked() {
        let raw = newEditorRuleExtensionsField?.stringValue ?? ""
        let parsedExtensions = FileTypeEditorRule.parseExtensions(raw)
        if parsedExtensions.isEmpty {
            presentEditorRuleModal(existingRule: nil, initialExtensions: "")
            return
        }
        let panel = NSOpenPanel()
        panel.title = GotooL10n.text("prefs.general.editorRules.chooseAppTitle", defaultValue: "Choose Editor App for Rule")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let appURL = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            let rule = FileTypeEditorRule(extensions: parsedExtensions, applicationPath: appURL.path, isEnabled: true)
            AppState.shared.updateSettings { $0.fileTypeEditorRules.append(rule) }
            self?.showPage(.general, preserveScroll: true)
        }
    }

    @objc private func editEditorRuleClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
            raw.hasPrefix("editorruleedit:"),
            let ruleID = UUID(uuidString: String(raw.dropFirst("editorruleedit:".count))),
            let existing = AppState.shared.settings.fileTypeEditorRules.first(where: { $0.id == ruleID })
        else { return }
        presentEditorRuleModal(existingRule: existing, initialExtensions: existing.extensions.joined(separator: ", "))
    }

    internal static func makeEditorRuleAccessoryForm(
        existingRule: FileTypeEditorRule?,
        initialExtensions: String,
        choices: [(name: String, path: String)]
    ) -> (form: GotooAccessoryFormView, extField: NSTextField, appPop: NSPopUpButton) {
        let form = GotooAccessoryFormView(
            baseWidth: 380,
            maxWidth: 500,
            baseLabelWidth: 100,
            baseControlHeight: 26,
            baseRowSpacing: 8,
            baseVerticalPadding: 6,
            baseFontSize: 11.5,
            labelAlignment: .right
        )

        let extField = form.addLabeledTextField(
            labelText: GotooL10n.text("prefs.general.editorRules.fieldExtensions", defaultValue: "Extensions"),
            value: initialExtensions,
            placeholder: "md, markdown, txt"
        )

        let titles = choices.map(\.name) + [GotooL10n.text("prefs.general.editor.chooseOther", defaultValue: "Choose Another App…")]
        var selectedIndex = 0
        if let existingPath = existingRule?.applicationPath, !existingPath.isEmpty {
            let stdExisting = URL(fileURLWithPath: (existingPath as NSString).expandingTildeInPath).standardizedFileURL.path
            if let idx = choices.firstIndex(where: { URL(fileURLWithPath: $0.path).standardizedFileURL.path == stdExisting }) {
                selectedIndex = idx
            }
        }
        let appPop = form.addLabeledPopUp(
            labelText: GotooL10n.text("prefs.general.editorRules.fieldApp", defaultValue: "Application"),
            titles: titles,
            selectedIndex: selectedIndex
        )

        return (form, extField, appPop)
    }

    private func presentEditorRuleModal(existingRule: FileTypeEditorRule?, initialExtensions: String) {
        let alert = NSAlert()
        alert.messageText =
            existingRule == nil
            ? GotooL10n.text("prefs.general.editorRules.addModalTitle", defaultValue: "Add Per-Extension Editor Rule")
            : GotooL10n.text("prefs.general.editorRules.editModalTitle", defaultValue: "Edit Per-Extension Editor Rule")
        alert.informativeText = GotooL10n.text(
            "prefs.general.editorRules.modalSub",
            defaultValue: "Separate multiple file extensions with commas (leading dots are optional)."
        )
        alert.addButton(withTitle: GotooL10n.text("prefs.common.save", defaultValue: "Save"))
        alert.addButton(withTitle: GotooL10n.text("prefs.common.cancel", defaultValue: "Cancel"))

        let choices = QuickLaunchService.detectInstalledEditors(including: existingRule?.applicationPath ?? AppState.shared.settings.customEditorApp)
        let (container, extField, appPop) = Self.makeEditorRuleAccessoryForm(
            existingRule: existingRule,
            initialExtensions: initialExtensions,
            choices: choices
        )
        alert.accessoryView = container

        let hostWindow = window
        Task { @MainActor [weak self] in
            let response = await WindowSheetCoordinator.presentConfiguredAlert(alert, in: hostWindow)
            guard response == .alertFirstButtonReturn else { return }
            let parsed = FileTypeEditorRule.parseExtensions(extField.stringValue)
            guard !parsed.isEmpty else {
                WindowSheetCoordinator.inform(
                    in: self?.window,
                    title: GotooL10n.text("prefs.general.editorRules.invalidExtTitle", defaultValue: "Enter at Least One Extension"),
                    message: GotooL10n.text(
                        "prefs.general.editorRules.invalidExtSub",
                        defaultValue: "Please specify one or more file extensions such as md, swift, or sql."
                    ),
                    style: .warning
                )
                return
            }

            let selectedIdx = appPop.indexOfSelectedItem
            let resolvedAppPath: String
            if selectedIdx == choices.count {
                let panel = NSOpenPanel()
                panel.title = GotooL10n.text("prefs.general.editorRules.chooseAppTitle", defaultValue: "Choose Editor App for Rule")
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                panel.allowsMultipleSelection = false
                panel.treatsFilePackagesAsDirectories = false
                panel.allowedContentTypes = [.applicationBundle]
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                guard let appURL = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
                resolvedAppPath = appURL.path
            } else if let choice = choices[safe: selectedIdx] {
                resolvedAppPath = choice.path
            } else {
                return
            }

            AppState.shared.updateSettings { s in
                if let existingID = existingRule?.id,
                    let idx = s.fileTypeEditorRules.firstIndex(where: { $0.id == existingID })
                {
                    s.fileTypeEditorRules[idx].extensions = parsed
                    s.fileTypeEditorRules[idx].applicationPath = resolvedAppPath
                } else {
                    s.fileTypeEditorRules.append(
                        FileTypeEditorRule(extensions: parsed, applicationPath: resolvedAppPath, isEnabled: true)
                    )
                }
            }
            self?.showPage(.general, preserveScroll: true)
        }
    }

    @objc private func addTemplateClicked() {
        let pat = newTemplatePatternField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !pat.isEmpty else { return }
        let ext = (pat as NSString).pathExtension.lowercased()
        let tpl = NewFileTemplate(
            name: pat,
            fileNamePattern: pat,
            defaultContent: ext == "md" ? "# \(pat)\n\n" : "",
            makeExecutable: ext == "sh"
        )
        AppState.shared.updateSettings { $0.newFileTemplates.append(tpl) }
        showPage(.locations, preserveScroll: true)
    }

    @objc private func resetTemplatesClicked() {
        AppState.shared.updateSettings { $0.newFileTemplates = NewFileTemplate.builtInDefaults }
        showPage(.locations, preserveScroll: true)
    }

    @objc private func addQuickLaunchClicked() {
        let name = newQuickLaunchNameField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let target = newQuickLaunchTargetField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty, !target.isEmpty else { return }
        let sym = (newQuickLaunchKind == .application) ? "app.badge" : "terminal.fill"
        let item = QuickLaunchItem(name: name, kind: newQuickLaunchKind, target: target, symbolName: sym)
        AppState.shared.updateSettings { $0.quickLaunchItems.append(item) }
        showPage(.locations, preserveScroll: true)
    }

    @objc private func editQuickLaunchClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
            raw.hasPrefix("qledit:"),
            let id = UUID(uuidString: String(raw.dropFirst("qledit:".count))),
            let existing = AppState.shared.settings.quickLaunchItems.first(where: { $0.id == id })
        else { return }
        let hostWindow = window
        let allItems = AppState.shared.settings.quickLaunchItems
        Task { @MainActor [weak self] in
            guard let self, let hostWindow else { return }
            let controller = QuickLaunchEditorSheetController(existing: existing, allQuickLaunchItems: allItems)
            guard let sheetWindow = controller.window else { return }
            let response = await WindowSheetCoordinator.presentCustomSheet(sheetWindow, in: hostWindow)
            guard response == .OK, let updated = controller.resultItem else { return }
            AppState.shared.updateSettings { s in
                if let idx = s.quickLaunchItems.firstIndex(where: { $0.id == updated.id }) {
                    s.quickLaunchItems[idx] = updated
                }
            }
            self.showPage(.locations, preserveScroll: true)
        }
    }

    @objc private func deleteManageItemClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        if raw.hasPrefix("color:"), let id = UUID(uuidString: String(raw.dropFirst("color:".count))) {
            AppState.shared.updateSettings { $0.fileColorRules.removeAll { $0.id == id } }
            AppState.shared.applyDensity(AppState.shared.settings.density)
            showPage(.themes, preserveScroll: true)
        } else if raw.hasPrefix("skiprule:"), let id = UUID(uuidString: String(raw.dropFirst("skiprule:".count))) {
            AppState.shared.updateSettings { $0.transferSkipRules.removeAll { $0.id == id } }
            showPage(.general, preserveScroll: true)
        } else if raw.hasPrefix("editorrule:"), let id = UUID(uuidString: String(raw.dropFirst("editorrule:".count))) {
            AppState.shared.updateSettings { $0.fileTypeEditorRules.removeAll { $0.id == id } }
            showPage(.general, preserveScroll: true)
        } else if raw.hasPrefix("tpl:"), let id = UUID(uuidString: String(raw.dropFirst("tpl:".count))) {
            AppState.shared.updateSettings { $0.newFileTemplates.removeAll { $0.id == id } }
            showPage(.locations, preserveScroll: true)
        } else if raw.hasPrefix("ql:"), let id = UUID(uuidString: String(raw.dropFirst("ql:".count))) {
            AppState.shared.updateSettings { $0.quickLaunchItems.removeAll { $0.id == id } }
            showPage(.locations, preserveScroll: true)
        } else if raw.hasPrefix("autostash:") {
            let path = String(raw.dropFirst("autostash:".count))
            AppState.shared.updateSettings { $0.removeAutoStashDirectory(path) }
            showPage(.general, preserveScroll: true)
        } else if raw.hasPrefix("menubarfolder:") {
            let path = String(raw.dropFirst("menubarfolder:".count))
            AppState.shared.updateSettings { $0.removeMenuBarQuickAccessFolder(path) }
            showPage(.general, preserveScroll: true)
        } else if raw.hasPrefix("aipathrule:"), let id = UUID(uuidString: String(raw.dropFirst("aipathrule:".count))) {
            AppState.shared.updateSettings { s in
                s.ai.removePathPermission(id: id)
                s.ai.providerPreference = Self.sanitizedAIProviderPreference(
                    s.ai.providerPreference,
                    for: s.ai.privacyMode,
                    hasCloudPathRules: s.ai.hasAllowCloudPathRules
                )
            }
            showPage(.ai, preserveScroll: true)
        } else if raw.hasPrefix("customaicmd:"), let id = UUID(uuidString: String(raw.dropFirst("customaicmd:".count))) {
            AppState.shared.updateSettings { $0.ai.removeCustomAICommand(id: id) }
            showPage(.ai, preserveScroll: true)
        }
    }

    private func buildCustomAICommandsSection(
        in doc: NSView,
        cardX: CGFloat,
        startY: CGFloat,
        cardW: CGFloat,
        settings: UserSettings,
        theme: ResolvedTheme
    ) -> CGFloat {
        var y = addSectionHeading(
            GotooL10n.text("prefs.section.ai.customCommands", defaultValue: "Custom AI Commands"),
            to: doc,
            x: cardX,
            y: startY,
            width: cardW,
            theme: theme
        )

        let addCmdBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.customCommands.addBtn", defaultValue: "Add Command…"),
            symbol: "plus",
            style: .accent
        )
        addCmdBtn.controlSize = .small
        addCmdBtn.target = self
        addCmdBtn.action = #selector(addCustomAICommandClicked)
        assignDeterministicIdentifier(to: addCmdBtn, kind: "button", key: "addCustomAICommand")

        let importCmdsBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.customCommands.importBtn", defaultValue: "Import JSON…"),
            symbol: "square.and.arrow.down",
            style: .neutral
        )
        importCmdsBtn.controlSize = .small
        importCmdsBtn.target = self
        importCmdsBtn.action = #selector(importCustomAICommandsClicked)
        assignDeterministicIdentifier(to: importCmdsBtn, kind: "button", key: "importCustomAICommands")

        let exportCmdsBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.customCommands.exportBtn", defaultValue: "Export JSON…"),
            symbol: "square.and.arrow.up",
            style: .neutral
        )
        exportCmdsBtn.controlSize = .small
        exportCmdsBtn.isEnabled = !settings.ai.customAICommands.isEmpty
        exportCmdsBtn.target = self
        exportCmdsBtn.action = #selector(exportCustomAICommandsClicked)
        assignDeterministicIdentifier(to: exportCmdsBtn, kind: "button", key: "exportCustomAICommands")

        let headerSub: String =
            settings.ai.customAICommands.isEmpty
            ? String(
                format: GotooL10n.text(
                    "prefs.ai.customCommands.emptySub",
                    defaultValue: "Save reusable AI prompts for Root Search and > mode. Supports %@"
                ),
                AIPromptTemplateExpander.supportedVariablesSummary
            )
            : String(
                format: GotooL10n.text(
                    "prefs.ai.customCommands.countSub",
                    defaultValue: "%lld saved commands · Variables: %@"
                ),
                Int64(settings.ai.customAICommands.count),
                AIPromptTemplateExpander.supportedVariablesSummary
            )

        var cmdRows: [SettingRow] = [
            .action(
                title: GotooL10n.text("prefs.ai.customCommands.listTitle", defaultValue: "Saved AI Commands"),
                subtitle: headerSub,
                buttons: [exportCmdsBtn, importCmdsBtn, addCmdBtn]
            )
        ]

        for command in settings.ai.customAICommands {
            let cmdID = command.id
            var metaParts: [String] = []
            if let provider = command.preferredProvider {
                metaParts.append(provider.localizedTitle)
            }
            if let model = command.preferredModel, !model.isEmpty {
                metaParts.append(model)
            }
            let subtitle: String =
                metaParts.isEmpty
                ? command.promptTemplate
                : "[\(metaParts.joined(separator: " · "))] \(command.promptTemplate)"

            let btnSize = max(24, DesignTokens.scaledDimension(24))
            let swW: CGFloat = 36
            let swH: CGFloat = 20
            let controlsW = btnSize * 3 + swW + 8 * 3
            let textW = max(100, cardW - 28 - controlsW - 10)
            let metrics = computeRowLayoutMetrics(
                title: command.title,
                subtitle: subtitle,
                x: 14,
                textW: textW,
                baseMinRowH: 48,
                minControlH: max(btnSize, swH)
            )
            let rowH = metrics.rowHeight
            cmdRows.append(
                .customView(height: rowH) { [weak self] rowView, rowW, t in
                    let delBtn = GotooPillButton(
                        title: "",
                        symbol: "trash",
                        style: .ghost,
                        compactIconOnly: true,
                        tooltip: GotooL10n.text("prefs.common.remove", defaultValue: "Remove")
                    )
                    delBtn.controlSize = .small
                    delBtn.frame = NSRect(x: rowW - 14 - btnSize, y: metrics.centeredY(forControlHeight: btnSize), width: btnSize, height: btnSize)
                    delBtn.identifier = NSUserInterfaceItemIdentifier("customaicmd:\(cmdID.uuidString)")
                    delBtn.target = self
                    delBtn.action = #selector(self?.deleteManageItemClicked(_:))
                    rowView.addSubview(delBtn)

                    let dupBtn = GotooPillButton(
                        title: "",
                        symbol: "doc.on.doc",
                        style: .ghost,
                        compactIconOnly: true,
                        tooltip: GotooL10n.text("prefs.ai.customCommands.duplicateTooltip", defaultValue: "Duplicate Command")
                    )
                    dupBtn.controlSize = .small
                    dupBtn.frame = NSRect(
                        x: delBtn.frame.minX - 6 - btnSize,
                        y: metrics.centeredY(forControlHeight: btnSize),
                        width: btnSize,
                        height: btnSize
                    )
                    dupBtn.identifier = NSUserInterfaceItemIdentifier("customaicmd.dup:\(cmdID.uuidString)")
                    dupBtn.target = self
                    dupBtn.action = #selector(self?.duplicateCustomAICommandClicked(_:))
                    rowView.addSubview(dupBtn)

                    let editBtn = GotooPillButton(
                        title: "",
                        symbol: "pencil",
                        style: .ghost,
                        compactIconOnly: true,
                        tooltip: GotooL10n.text("prefs.ai.customCommands.editTooltip", defaultValue: "Edit Command")
                    )
                    editBtn.controlSize = .small
                    editBtn.frame = NSRect(
                        x: dupBtn.frame.minX - 6 - btnSize,
                        y: metrics.centeredY(forControlHeight: btnSize),
                        width: btnSize,
                        height: btnSize
                    )
                    editBtn.identifier = NSUserInterfaceItemIdentifier("customaicmd.edit:\(cmdID.uuidString)")
                    editBtn.target = self
                    editBtn.action = #selector(self?.editCustomAICommandClicked(_:))
                    rowView.addSubview(editBtn)

                    let sw = GotooToggleSwitch(isOn: command.isEnabled) { on in
                        AppState.shared.updateSettings { s in
                            if let idx = s.ai.customAICommands.firstIndex(where: { $0.id == cmdID }) {
                                s.ai.customAICommands[idx].isEnabled = on
                                s.ai.customAICommands[idx].updatedAt = Date()
                            }
                        }
                    }
                    sw.setAccessibilityLabel(command.title)
                    sw.identifier = NSUserInterfaceItemIdentifier("customaicmd.toggle:\(cmdID.uuidString)")
                    sw.frame = NSRect(
                        x: editBtn.frame.minX - 8 - swW,
                        y: metrics.centeredY(forControlHeight: swH),
                        width: swW,
                        height: swH
                    )
                    rowView.addSubview(sw)

                    let availableTextW = max(100, sw.frame.minX - 14 - 10)
                    self?.addRowLabelsFlipped(
                        title: command.title,
                        subtitle: subtitle,
                        in: rowView,
                        x: 14,
                        rowH: rowH,
                        textW: availableTextW,
                        wrapSubtitle: true,
                        theme: t
                    )
                }
            )
        }

        y = addSettingGroup(cmdRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)
        return y
    }

    @objc private func addCustomAICommandClicked() {
        presentCustomAICommandEditor(existing: nil)
    }

    @objc private func editCustomAICommandClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
            raw.hasPrefix("customaicmd.edit:"),
            let id = UUID(uuidString: String(raw.dropFirst("customaicmd.edit:".count))),
            let existing = AppState.shared.settings.ai.customAICommands.first(where: { $0.id == id })
        else { return }
        presentCustomAICommandEditor(existing: existing)
    }

    @objc private func duplicateCustomAICommandClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
            raw.hasPrefix("customaicmd.dup:"),
            let id = UUID(uuidString: String(raw.dropFirst("customaicmd.dup:".count)))
        else { return }
        let suffix = GotooL10n.text("prefs.ai.customCommands.copySuffix", defaultValue: " Copy")
        AppState.shared.updateSettings { s in
            _ = s.ai.duplicateCustomAICommand(id: id, titleSuffix: suffix)
        }
        showPage(.ai, preserveScroll: true)
    }

    private func presentCustomAICommandEditor(existing: CustomAICommand?) {
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let self, let hostWindow else { return }
            let controller = CustomAICommandEditorSheetController(existing: existing)
            guard let sheetWindow = controller.window else { return }
            let response = await WindowSheetCoordinator.presentCustomSheet(sheetWindow, in: hostWindow)
            guard response == .OK, let command = controller.resultCommand else { return }
            AppState.shared.updateSettings { s in
                s.ai.upsertCustomAICommand(command)
            }
            self.showPage(.ai, preserveScroll: true)
        }
    }

    @objc private func exportCustomAICommandsClicked() {
        let commands = AppState.shared.settings.ai.customAICommands
        guard !commands.isEmpty else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Gotoo-AI-Commands.json"
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let dest = await WindowSheetCoordinator.presentSavePanel(panel, in: hostWindow) else { return }
            switch SettingsStore.exportCustomAICommandsJSON(commands, to: dest) {
            case .success:
                self?.presentStatus(
                    String(
                        format: GotooL10n.text(
                            "prefs.ai.customCommands.exportedStatus",
                            defaultValue: "Exported %d custom AI commands to %@"
                        ),
                        commands.count,
                        dest.lastPathComponent
                    ),
                    severity: .success
                )
            case .failure(let err):
                self?.presentStatus(err.message, severity: .error)
            }
        }
    }

    @objc private func importCustomAICommandsClicked() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let src = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            await self.handleImportedCustomAICommandsFile(at: src)
        }
    }

    private func handleImportedCustomAICommandsFile(at src: URL) async {
        switch SettingsStore.importCustomAICommandsJSON(from: src) {
        case .success(let imported):
            guard !imported.isEmpty else {
                presentStatus(
                    GotooL10n.text("prefs.ai.customCommands.importEmptyStatus", defaultValue: "No valid custom AI commands found in JSON file"),
                    severity: .info
                )
                return
            }
            let reviewLines = SettingsStore.sensitiveImportDescriptions(for: imported)
            let message =
                GotooL10n.text(
                    "prefs.ai.customCommands.importConfirmMessage",
                    defaultValue:
                        "Review the custom AI prompts below before importing. All commands still preview via Ghost-Diff and respect PrivacyGuard:\n\n• "
                )
                + reviewLines.joined(separator: "\n• ")
            let confirmed = await WindowSheetCoordinator.confirm(
                in: window,
                title: GotooL10n.text("prefs.ai.customCommands.importConfirmTitle", defaultValue: "Import Custom AI Commands?"),
                message: message,
                confirmTitle: GotooL10n.text("prefs.backup.confirmBtn", defaultValue: "Import"),
                cancelTitle: GotooL10n.text("prefs.common.cancel", defaultValue: "Cancel"),
                style: .warning
            )
            guard confirmed else {
                presentStatus(
                    GotooL10n.text("prefs.ai.customCommands.importCancelledStatus", defaultValue: "Custom AI commands import cancelled"),
                    severity: .info
                )
                return
            }
            AppState.shared.updateSettings { s in
                for cmd in imported {
                    s.ai.upsertCustomAICommand(cmd)
                }
            }
            presentStatus(
                String(
                    format: GotooL10n.text("prefs.ai.customCommands.importedStatus", defaultValue: "Imported %d custom AI commands"),
                    imported.count
                ),
                severity: .success
            )
            showPage(.ai, preserveScroll: true)
        case .failure(let err):
            presentStatus(err.message, severity: .error)
        }
    }

    @objc private func exportSettings() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Gotoo-Settings-Backup.json"
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let dest = await WindowSheetCoordinator.presentSavePanel(panel, in: hostWindow) else { return }
            switch SettingsStore.exportJSON(AppState.shared.settings, to: dest) {
            case .success:
                self?.presentStatus(
                    String(format: GotooL10n.text("prefs.status.settingsExported", defaultValue: "Exported settings backup: %@"), dest.lastPathComponent),
                    severity: .success)
            case .failure(let err): self?.presentStatus(err.message, severity: .error)
            }
        }
    }

    @objc private func importSettings() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let src = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            await self.handleImportedSettingsFile(at: src)
        }
    }

    private func handleImportedSettingsFile(at src: URL) async {
        switch SettingsStore.importJSONWithReport(from: src) {
        case .success(let report):
            let restored = report.settings
            let strippedFields = report.strippedFields
            let sensitiveItems = SettingsStore.sensitiveImportDescriptions(for: restored)
            if !sensitiveItems.isEmpty {
                var message =
                    GotooL10n.text(
                        "prefs.backup.sensitiveWarningPrefix",
                        defaultValue:
                            "This backup contains settings that may affect privacy or command execution. Confirm you trust the source before applying:\n\n• "
                    )
                    + sensitiveItems.joined(separator: "\n• ")
                if !strippedFields.isEmpty {
                    message +=
                        GotooL10n.text(
                            "prefs.backup.strippedFieldsPrefix",
                            defaultValue: "\n\nThe following local paths or unsafe options were automatically reset during import:\n• "
                        )
                        + strippedFields.joined(separator: "\n• ")
                }
                let confirmed = await WindowSheetCoordinator.confirm(
                    in: window,
                    title: GotooL10n.text("prefs.backup.confirmTitle", defaultValue: "Import Settings Containing Network Endpoints or Commands?"),
                    message: message,
                    confirmTitle: GotooL10n.text("prefs.backup.confirmBtn", defaultValue: "Import"),
                    cancelTitle: GotooL10n.text("prefs.common.cancel", defaultValue: "Cancel"),
                    style: .warning
                )
                guard confirmed else {
                    presentStatus(GotooL10n.text("prefs.status.importCancelled", defaultValue: "Settings import cancelled"), severity: .info)
                    return
                }
                applyRestoredSettings(restored, strippedFields: strippedFields)
                return
            }
            applyRestoredSettings(restored, strippedFields: strippedFields)
        case .failure(let err):
            presentStatus(err.message, severity: .error)
        }
    }

    private func applyRestoredSettings(_ restored: UserSettings, strippedFields: [String] = []) {
        AppState.shared.replaceSettings(restored)
        applyTheme()
        showPage(selectedPage, preserveScroll: true)
        if strippedFields.isEmpty {
            presentStatus(
                GotooL10n.text("prefs.status.settingsRestored", defaultValue: "Settings restored from backup"),
                severity: .success
            )
        } else {
            let sep = GotooL10n.text("prefs.common.listSeparator", defaultValue: ", ")
            presentStatus(
                String(
                    format: GotooL10n.text(
                        "prefs.status.settingsRestoredWithStripped",
                        defaultValue: "Settings restored from backup (reset local or high-risk items: %@)"
                    ),
                    strippedFields.joined(separator: sep)
                ),
                severity: .info
            )
        }
    }

    internal func profileSyncStatusColor(for status: ProfileSyncStatus, theme: ResolvedTheme) -> NSColor {
        switch status {
        case .synced:
            return theme.accent
        case .syncing:
            return theme.inkSecondary
        case .error:
            return theme.danger
        case .disabled, .idle:
            return theme.inkTertiary
        }
    }

    internal static func profileSyncAnnouncementPriority(for status: ProfileSyncStatus) -> NSAccessibilityPriorityLevel {
        switch status {
        case .error:
            return .high
        case .syncing, .synced:
            return .medium
        case .idle, .disabled:
            return .low
        }
    }

    @objc private func handleProfileSyncStatusNotification() {
        refreshProfileSyncStatusUI()
    }

    internal func refreshProfileSyncStatusUIForTesting() {
        refreshProfileSyncStatusUI()
    }

    private func refreshProfileSyncStatusUI() {
        let status = currentProfileSyncStatus
        let theme = AppState.shared.resolvedTheme
        let statusText = status.localizedDescription
        let shouldAnnounce =
            window?.isVisible == true
            && selectedPage == .locations
            && status != lastAnnouncedProfileSyncStatus
        if shouldAnnounce {
            lastAnnouncedProfileSyncStatus = status
        }
        profileSyncStatusLabel?.setAccessibleStatus(
            statusText,
            priority: Self.profileSyncAnnouncementPriority(for: status),
            channel: .folderSync,
            service: announcementService,
            element: window,
            announce: shouldAnnounce
        )
        profileSyncStatusLabel?.textColor = profileSyncStatusColor(for: status, theme: theme)
        profileSyncStatusLabel?.toolTip = statusText
        profileSyncNowBtn?.isEnabled = AppState.shared.settings.profileSyncEnabled && status != .syncing

        let needsRelayout: Bool
        if let label = profileSyncStatusLabel, label.frame.width > 0 {
            let statusFont = label.font ?? DesignTokens.fontSmall(11)
            let measured = Self.measuredTextHeight(
                statusText,
                font: statusFont,
                width: label.frame.width,
                maxLines: 0,
                baseLineHeight: 15
            )
            let currentlyWraps = !label.usesSingleLineMode
            needsRelayout = measured.wraps != currentlyWraps || abs(measured.height - label.frame.height) > 1.0
        } else {
            needsRelayout = false
        }
        if needsRelayout && selectedPage == .locations {
            showPage(.locations, preserveScroll: true)
        }
    }

    @objc private func chooseProfileSyncFolderClicked() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = GotooL10n.text("prefs.locations.profileSync.choosePrompt", defaultValue: "Select Sync Folder")
        let currentURL = ProfileSyncCoordinator.resolvedFolderURL(for: AppState.shared.settings.profileSyncFolderPath)
        if FileManager.default.fileExists(atPath: currentURL.path) {
            panel.directoryURL = currentURL
        }
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let chosen = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            let path = chosen.standardizedFileURL.path
            AppState.shared.updateSettings { s in
                s.profileSyncFolderPath = path
            }
            self?.presentStatus(
                String(
                    format: GotooL10n.text("prefs.locations.profileSync.folderUpdatedStatus", defaultValue: "Updated sync folder: %@"),
                    (path as NSString).abbreviatingWithTildeInPath
                ),
                severity: .success
            )
            self?.showPage(.locations, preserveScroll: true)
        }
    }

    @objc private func resetProfileSyncFolderClicked() {
        AppState.shared.updateSettings { s in
            s.profileSyncFolderPath = ""
        }
        presentStatus(
            GotooL10n.text("prefs.locations.profileSync.folderResetStatus", defaultValue: "Switched sync folder back to iCloud Drive"),
            severity: .info
        )
        showPage(.locations, preserveScroll: true)
    }

    @objc private func syncProfileNowClicked() {
        guard AppState.shared.settings.profileSyncEnabled else { return }
        profileSyncNowBtn?.isEnabled = false
        Task { @MainActor [weak self] in
            let result = await ProfileSyncCoordinator.shared.syncNow()
            if let errorMessage = result.errorDescription {
                self?.presentStatus(
                    String(
                        format: GotooL10n.text("prefs.locations.profileSync.syncFailedStatus", defaultValue: "Cross-Mac sync failed: %@"),
                        errorMessage
                    ),
                    severity: .error
                )
            } else if result.didRecoverFromCorruption {
                self?.presentStatus(
                    GotooL10n.text(
                        "prefs.locations.profileSync.recoveredStatus",
                        defaultValue: "Recovered from corrupted sync bundle (backup saved) and synced"
                    ),
                    severity: .info
                )
            } else if result.hadConflictBackup {
                self?.presentStatus(
                    GotooL10n.text(
                        "prefs.locations.profileSync.conflictBackupStatus",
                        defaultValue: "Merged profile sync changes (saved timestamped conflict backup)"
                    ),
                    severity: .info
                )
            } else {
                self?.presentStatus(
                    GotooL10n.text("prefs.locations.profileSync.syncedStatus", defaultValue: "Cross-Mac profile sync completed"),
                    severity: .success
                )
            }
            self?.refreshProfileSyncStatusUI()
        }
    }

    @objc private func unhideAllSidebarItemsClicked() {
        isApplyingSidebarToggle = true
        AppState.shared.unhideAllSidebarItems()
        isApplyingSidebarToggle = false
        showPage(selectedPage, preserveScroll: true)
    }

    @objc private func copyMCPConfig() {
        let snippet = SystemIntegrationService.mcpConfigSnippet(
            for: selectedMCPClient,
            executablePath: mcpClientExecutablePathForTesting
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
        let statusText: String
        if selectedMCPClient.configFormat == .toml {
            statusText = String(
                format: GotooL10n.text("prefs.ai.mcpCopiedTOMLForClientStatus", defaultValue: "✓ Copied %@ MCP config TOML to clipboard"),
                selectedMCPClient.displayName
            )
        } else {
            statusText = String(
                format: GotooL10n.text("prefs.ai.mcpCopiedForClientStatus", defaultValue: "✓ Copied %@ MCP config JSON to clipboard"),
                selectedMCPClient.displayName
            )
        }
        let col = AppState.shared.resolvedTheme.success
        mcpStatusLabel?.stringValue = statusText
        mcpStatusLabel?.textColor = col
        serviceHubMCPStatusLabel?.stringValue = statusText
        serviceHubMCPStatusLabel?.textColor = col
        presentStatus(statusText, severity: .success)
    }

    public func refreshMCPClientStatuses() {
        mcpStatusRefreshGeneration &+= 1
        let generation = mcpStatusRefreshGeneration
        let effectiveHome = mcpClientHomeDirectoryForTesting ?? FileManager.default.homeDirectoryForCurrentUser
        let executablePath = mcpClientExecutablePathForTesting
        let applicationsDirectories = mcpClientApplicationsDirectoriesForTesting
        let cliSearchDirectories = mcpClientCLISearchDirectoriesForTesting

        mcpStatusRefreshTask?.cancel()
        mcpStatusRefreshTask = Task { @MainActor [weak self] in
            let statuses = await Task.detached(priority: .utility) {
                SystemIntegrationService.detectAllMCPClientStatuses(
                    executablePath: executablePath,
                    homeDirectory: effectiveHome,
                    applicationsDirectories: applicationsDirectories,
                    cliSearchDirectories: cliSearchDirectories
                )
            }.value
            guard let self, !Task.isCancelled, self.mcpStatusRefreshGeneration == generation else { return }
            let updated = Dictionary(uniqueKeysWithValues: statuses.map { ($0.client, $0) })
            guard updated != self.mcpClientStatuses else { return }
            self.mcpClientStatuses = updated
            if self.selectedPage == .ai {
                self.skipNextMCPStatusRefresh = true
                self.showPage(.ai, preserveScroll: true)
            }
        }
    }

    internal func performMCPClientAction(
        client: SystemIntegrationService.MCPClientKind,
        action: SystemIntegrationService.MCPConfigMutationAction
    ) async {
        guard !isMutatingMCPClientConfig else { return }
        let effectiveHome = mcpClientHomeDirectoryForTesting ?? FileManager.default.homeDirectoryForCurrentUser
        let targetURL = SystemIntegrationService.mcpConfigFileURL(for: client, homeDirectory: effectiveHome)
        let targetDisplay = (targetURL.path as NSString).abbreviatingWithTildeInPath

        let confirmTitle: String
        let confirmMessage: String
        let confirmButtonTitle: String
        let alertStyle: NSAlert.Style

        switch action {
        case .install:
            confirmTitle = String(
                format: GotooL10n.text("prefs.ai.mcp.confirm.installTitle", defaultValue: "Install Gotoo MCP for %@?"),
                client.displayName
            )
            confirmMessage = String(
                format: GotooL10n.text(
                    "prefs.ai.mcp.confirm.installMessage",
                    defaultValue: """
                        Gotoo will update only the "gotoo" MCP server entry in:
                        %@

                        Existing settings, sibling MCP servers, and comments will be preserved, \
                        and a backup will be created if the file already exists.
                        """
                ),
                targetDisplay
            )
            confirmButtonTitle = GotooL10n.text("prefs.ai.mcp.btn.install", defaultValue: "Install")
            alertStyle = .informational

        case .updatePath:
            confirmTitle = String(
                format: GotooL10n.text("prefs.ai.mcp.confirm.updateTitle", defaultValue: "Update Gotoo MCP Path for %@?"),
                client.displayName
            )
            confirmMessage = String(
                format: GotooL10n.text(
                    "prefs.ai.mcp.confirm.updateMessage",
                    defaultValue: """
                        Gotoo will update the "gotoo" executable path in:
                        %@

                        All other settings and MCP servers will be preserved, \
                        and a backup will be created before writing.
                        """
                ),
                targetDisplay
            )
            confirmButtonTitle = GotooL10n.text("prefs.ai.mcp.btn.updatePath", defaultValue: "Update Path")
            alertStyle = .informational

        case .uninstall:
            confirmTitle = String(
                format: GotooL10n.text("prefs.ai.mcp.confirm.uninstallTitle", defaultValue: "Uninstall Gotoo MCP from %@?"),
                client.displayName
            )
            confirmMessage = String(
                format: GotooL10n.text(
                    "prefs.ai.mcp.confirm.uninstallMessage",
                    defaultValue: """
                        Gotoo will remove only the "gotoo" entry from:
                        %@

                        All other settings and sibling MCP servers will remain intact, \
                        and a backup will be created before writing.
                        """
                ),
                targetDisplay
            )
            confirmButtonTitle = GotooL10n.text("prefs.ai.mcp.btn.uninstall", defaultValue: "Uninstall")
            alertStyle = .warning
        }

        let confirmed = await WindowSheetCoordinator.confirm(
            in: window,
            title: confirmTitle,
            message: confirmMessage,
            confirmTitle: confirmButtonTitle,
            cancelTitle: GotooL10n.text("prefs.common.cancel", defaultValue: "Cancel"),
            style: alertStyle,
            isDestructive: action == .uninstall
        )
        guard confirmed else { return }

        isMutatingMCPClientConfig = true
        defer { isMutatingMCPClientConfig = false }

        do {
            let result = try SystemIntegrationService.mutateMCPClientConfig(
                client: client,
                action: action,
                executablePath: mcpClientExecutablePathForTesting,
                homeDirectory: effectiveHome,
                applicationsDirectories: mcpClientApplicationsDirectoriesForTesting,
                cliSearchDirectories: mcpClientCLISearchDirectoriesForTesting
            )
            mcpClientStatuses[client] = result.updatedStatus
            let statusMessage: String
            switch action {
            case .install:
                statusMessage = String(
                    format: GotooL10n.text("prefs.ai.mcp.status.installedSuccess", defaultValue: "✓ Installed Gotoo MCP for %@"),
                    client.displayName
                )
            case .updatePath:
                statusMessage = String(
                    format: GotooL10n.text("prefs.ai.mcp.status.updatedSuccess", defaultValue: "✓ Updated Gotoo MCP path for %@"),
                    client.displayName
                )
            case .uninstall:
                statusMessage = String(
                    format: GotooL10n.text("prefs.ai.mcp.status.uninstalledSuccess", defaultValue: "✓ Removed Gotoo MCP from %@"),
                    client.displayName
                )
            }
            presentStatus(statusMessage, severity: .success)
            if selectedPage == .ai {
                showPage(.ai, preserveScroll: true)
            }
            let col = AppState.shared.resolvedTheme.success
            mcpStatusLabel?.stringValue = statusMessage
            mcpStatusLabel?.textColor = col
            serviceHubMCPStatusLabel?.stringValue = statusMessage
            serviceHubMCPStatusLabel?.textColor = col
            announcementService.announce(
                statusMessage,
                priority: .medium,
                channel: .aiActivity,
                element: window
            )
        } catch {
            let errorMessage = String(
                format: GotooL10n.text("prefs.ai.mcp.status.mutationFailed", defaultValue: "✕ %@ MCP update failed: %@"),
                client.displayName,
                error.localizedDescription
            )
            let col = AppState.shared.resolvedTheme.danger
            mcpStatusLabel?.stringValue = errorMessage
            mcpStatusLabel?.textColor = col
            serviceHubMCPStatusLabel?.stringValue = errorMessage
            serviceHubMCPStatusLabel?.textColor = col
            presentStatus(errorMessage, severity: .error)
            announcementService.announce(
                errorMessage,
                priority: .high,
                channel: .aiActivity,
                element: window
            )
        }
    }

    public func selectMCPClient(_ client: SystemIntegrationService.MCPClientKind) {
        selectedMCPClient = client
        if selectedPage == .ai || selectedPage == .serviceHub {
            showPage(selectedPage, preserveScroll: true)
        }
    }

    @objc private func revealMCPConfigClicked() {
        revealSelectedMCPConfig()
    }

    public func revealSelectedMCPConfig() {
        let effectiveHome = mcpClientHomeDirectoryForTesting ?? FileManager.default.homeDirectoryForCurrentUser
        let target = SystemIntegrationService.revealTargetURLForMCPConfig(for: selectedMCPClient, homeDirectory: effectiveHome)
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    @objc private func testMCPClicked() {
        probeMCPAsync(force: true)
    }

    private func formattedMCPProbeSummary(_ result: SystemIntegrationService.MCPProbeResult?) -> String {
        let outsideApps = result?.isOutsideApplications ?? !SystemIntegrationService.isExecutableInApplicationsApp()
        let warningSuffix =
            outsideApps
            ? " · "
                + GotooL10n.text(
                    "prefs.ai.mcpOutsideAppsShortWarning",
                    defaultValue: "⚠ Running outside /Applications/Gotoo.app")
            : ""
        guard let result else {
            return GotooL10n.text("prefs.ai.mcpProbingStatus", defaultValue: "Probing --mcp-stdio handshake…") + warningSuffix
        }
        if result.passed {
            return String(
                format: GotooL10n.text("prefs.ai.mcpProbePassedFormat", defaultValue: "✓ --mcp-stdio ready (%lld tools)"),
                Int64(result.toolCount)
            ) + warningSuffix
        }
        return String(
            format: GotooL10n.text("prefs.ai.mcpProbeFailedFormat", defaultValue: "✕ --mcp-stdio probe failed (%@)"),
            result.detail
        ) + warningSuffix
    }

    private func mcpProbeStatusColor(_ result: SystemIntegrationService.MCPProbeResult?, theme: ResolvedTheme) -> NSColor {
        guard let result else { return theme.inkTertiary }
        if !result.passed { return theme.danger }
        return result.isOutsideApplications ? theme.warning : theme.success
    }

    private func probeMCPAsync(force: Bool = false) {
        if shouldSkipAutomaticLiveProbes && mcpProbeRunnerForTesting == nil && !force {
            return
        }
        mcpProbeGeneration &+= 1
        let gen = mcpProbeGeneration
        testMCPBtn?.isEnabled = false
        serviceHubTestMCPBtn?.isEnabled = false
        let theme = AppState.shared.resolvedTheme
        let probingText = formattedMCPProbeSummary(nil)
        mcpStatusLabel?.stringValue = probingText
        mcpStatusLabel?.textColor = theme.inkSecondary
        serviceHubMCPStatusLabel?.stringValue = probingText
        serviceHubMCPStatusLabel?.textColor = theme.inkSecondary

        let customRunner = mcpProbeRunnerForTesting
        Task { @MainActor [weak self] in
            let result: SystemIntegrationService.MCPProbeResult
            if let customRunner {
                result = await customRunner()
            } else {
                result = await SystemIntegrationService.probeMCPStdioHandshake(timeout: 2.0)
            }
            guard let self, self.mcpProbeGeneration == gen else { return }
            self.lastMCPProbeResult = result
            self.testMCPBtn?.isEnabled = true
            self.serviceHubTestMCPBtn?.isEnabled = true
            let t = AppState.shared.resolvedTheme
            let summary = self.formattedMCPProbeSummary(result)
            let col = self.mcpProbeStatusColor(result, theme: t)
            self.mcpStatusLabel?.stringValue = summary
            self.mcpStatusLabel?.textColor = col
            self.serviceHubMCPStatusLabel?.stringValue = summary
            self.serviceHubMCPStatusLabel?.textColor = col
        }
    }

    private static func modelPickerItems(currentModel: String, discovered: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        let trimmedCurrent = currentModel.trimmingCharacters(in: .whitespacesAndNewlines)
        for item in discovered + (trimmedCurrent.isEmpty ? [] : [trimmedCurrent]) {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }
        return result.isEmpty ? ["qwen2.5:7b"] : result
    }

    @objc private func applyAIProviderPresetClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
            raw.hasPrefix("aipreset:"),
            let preset = AIProviderPreset(rawValue: String(raw.dropFirst("aipreset:".count)))
        else {
            return
        }
        if preset.isCloud {
            AppState.shared.updateSettings { $0.ai.cloudBaseURL = preset.baseURL }
            cloudURLField?.stringValue = preset.baseURL
            discoveredCloudModels = []
        } else {
            AppState.shared.updateSettings { $0.ai.ollamaBaseURL = preset.baseURL }
            ollamaURLField?.stringValue = preset.baseURL
            selectedLocalRuntime = LocalRuntimeDetector.inferRuntime(fromBaseURL: preset.baseURL)
            if let runtime = selectedLocalRuntime, let cachedModels = localRuntimeStatuses[runtime]?.discoveredModels {
                discoveredLocalModels = cachedModels
            } else {
                discoveredLocalModels = []
            }
        }
        showPage(.ai, preserveScroll: true)
    }

    // MARK: - 本地模型运行时、本机硬件与推荐模型

    private var activeLocalRuntime: LocalModelRuntimeKind {
        if let selectedLocalRuntime {
            return selectedLocalRuntime
        }
        return LocalRuntimeDetector.inferRuntime(fromBaseURL: AppState.shared.settings.ai.ollamaBaseURL)
    }

    private func resolvedLocalHardwareProfile() -> LocalHardwareProfile {
        hardwareProfileOverrideForTesting ?? LocalHardwareProfile.current()
    }

    private func buildLocalModelServiceSections(
        in doc: NSView,
        cardX: CGFloat,
        startY: CGFloat,
        cardW: CGFloat,
        settings: UserSettings,
        theme: ResolvedTheme
    ) -> CGFloat {
        var y = startY
        let runtime = activeLocalRuntime
        let status =
            localRuntimeStatuses[runtime]
            ?? LocalRuntimeStatus(
                runtime: runtime,
                installState: .notInstalled,
                endpointURL: runtime.defaultBaseURL
            )
        let hardware = resolvedLocalHardwareProfile()
        let recommendedID = LocalModelCatalog.recommendedEntryID(for: hardware)

        // 1. Local Runtime
        y = addSectionHeading(
            GotooL10n.text("prefs.section.ai.localRuntime", defaultValue: "Local Runtime"),
            to: doc,
            x: cardX,
            y: y,
            width: cardW,
            theme: theme
        )
        let runtimeCases = LocalModelRuntimeKind.allCases
        let runtimeTitles = runtimeCases.map(\.displayName)
        let runtimeSelectedIdx = runtimeCases.firstIndex(of: runtime) ?? 0
        let runtimeCardRow = buildLocalRuntimeStatusCardRow(
            runtime: runtime,
            status: status,
            cardW: cardW,
            theme: theme
        )
        let runtimeSegmented = SettingRow.segmented(
            title: GotooL10n.text("prefs.ai.runtime.switcherTitle", defaultValue: "Local Inference Backend"),
            subtitle: GotooL10n.text(
                "prefs.ai.runtime.switcherSub",
                defaultValue: "Switch between Ollama, LM Studio, or Apple Silicon MLX; existing local services are auto-detected"
            ),
            titles: runtimeTitles,
            selectedIndex: runtimeSelectedIdx
        ) { [weak self] idx in
            guard let self, let picked = runtimeCases[safe: idx] else { return }
            self.switchSelectedLocalRuntime(to: picked)
        }
        y = addSettingGroup([runtimeSegmented, runtimeCardRow], to: doc, x: cardX, y: y, width: cardW, theme: theme)
        assignDeterministicIdentifierIfSegmented(in: doc, title: GotooL10n.text("prefs.ai.runtime.switcherTitle", defaultValue: "Local Inference Backend"))

        // 2. This Mac Hardware
        y = addSectionHeading(
            GotooL10n.text("prefs.section.ai.localHardware", defaultValue: "This Mac Hardware"),
            to: doc,
            x: cardX,
            y: y,
            width: cardW,
            theme: theme
        )
        let hardwareRow = buildLocalHardwareRow(hardware: hardware, cardW: cardW, theme: theme)
        y = addSettingGroup([hardwareRow], to: doc, x: cardX, y: y, width: cardW, theme: theme)

        // 3. Recommended Models
        y = addSectionHeading(
            GotooL10n.text("prefs.section.ai.recommendedModels", defaultValue: "Recommended Models"),
            to: doc,
            x: cardX,
            y: y,
            width: cardW,
            theme: theme
        )
        let modelRows = LocalModelCatalog.entries.map { entry in
            buildRecommendedModelRow(
                entry: entry,
                runtime: runtime,
                runtimeStatus: status,
                hardware: hardware,
                isRecommended: entry.id == recommendedID,
                activeModelName: settings.ai.ollamaModel,
                cardW: cardW,
                theme: theme
            )
        }
        y = addSettingGroup(modelRows, to: doc, x: cardX, y: y, width: cardW, theme: theme)

        // 4. Connection & Manual Override (preserves all existing controls & test contracts)
        y = addSectionHeading(
            GotooL10n.text("prefs.section.ai.localModelOllamaMlx", defaultValue: "Local Model Service (Ollama / MLX)"),
            to: doc,
            x: cardX,
            y: y,
            width: cardW,
            theme: theme
        )
        let normalizedLocalURL = settings.ai.ollamaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(
            in: CharacterSet(charactersIn: "/"))
        let ollamaPresetBtn = GotooPillButton(
            title: AIProviderPreset.ollama.displayName,
            style: normalizedLocalURL == AIProviderPreset.ollama.baseURL ? .accent : .neutral
        )
        ollamaPresetBtn.controlSize = .small
        ollamaPresetBtn.identifier = NSUserInterfaceItemIdentifier("aipreset:\(AIProviderPreset.ollama.rawValue)")
        ollamaPresetBtn.target = self
        ollamaPresetBtn.action = #selector(applyAIProviderPresetClicked(_:))

        let mlxPresetBtn = GotooPillButton(
            title: AIProviderPreset.mlxLMStudio.displayName,
            style: normalizedLocalURL == AIProviderPreset.mlxLMStudio.baseURL ? .accent : .neutral
        )
        mlxPresetBtn.controlSize = .small
        mlxPresetBtn.identifier = NSUserInterfaceItemIdentifier("aipreset:\(AIProviderPreset.mlxLMStudio.rawValue)")
        mlxPresetBtn.target = self
        mlxPresetBtn.action = #selector(applyAIProviderPresetClicked(_:))

        let urlField = GotooCapsuleTextField()
        urlField.font = DesignTokens.fontMonoDigits(11.5)
        urlField.stringValue = settings.ai.ollamaBaseURL
        urlField.placeholderString = "http://127.0.0.1:11434/v1"
        urlField.onTextChanged = { [weak self] _ in self?.commitAIServerFields(validateOnEndEditing: false) }
        urlField.onEndEditing = { [weak self, weak urlField] _ in
            self?.commitAIServerFields(validateOnEndEditing: true)
            self?.flushDeferredAIPageRefreshIfNeeded(endingField: urlField)
        }
        self.ollamaURLField = urlField

        let discoverLocalBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.discoverModelsBtn", defaultValue: "Discover Models"),
            symbol: "magnifyingglass",
            style: .neutral
        )
        discoverLocalBtn.controlSize = .small
        discoverLocalBtn.target = self
        discoverLocalBtn.action = #selector(discoverLocalModelsClicked)
        self.discoverLocalModelsBtn = discoverLocalBtn

        let localDiscoveryText: String =
            discoveredLocalModels.isEmpty
            ? GotooL10n.text("prefs.ai.discoverLocalIdle", defaultValue: "Query /v1/models or Ollama /api/tags to populate the model picker")
            : String(
                format: GotooL10n.text("prefs.ai.discoveredModelsCount", defaultValue: "Discovered %lld models"),
                Int64(discoveredLocalModels.count))
        let localDiscLbl = NSTextField(labelWithString: localDiscoveryText)
        localDiscLbl.font = DesignTokens.fontSmall(11)
        localDiscLbl.textColor = discoveredLocalModels.isEmpty ? theme.inkTertiary : theme.success
        localDiscLbl.lineBreakMode = .byTruncatingTail
        self.localDiscoveryStatusLabel = localDiscLbl

        let localPickerItems = Self.modelPickerItems(currentModel: settings.ai.ollamaModel, discovered: discoveredLocalModels)
        let localSelectedIdx = localPickerItems.firstIndex(where: { $0.caseInsensitiveCompare(settings.ai.ollamaModel) == .orderedSame }) ?? 0

        let modelField = GotooCapsuleTextField()
        modelField.font = DesignTokens.fontMonoDigits(11.5)
        modelField.stringValue = settings.ai.ollamaModel
        modelField.placeholderString = "qwen2.5:7b"
        modelField.onTextChanged = { [weak self] _ in self?.commitAIServerFields() }
        modelField.onEndEditing = { [weak self, weak modelField] _ in
            self?.commitAIServerFields()
            self?.flushDeferredAIPageRefreshIfNeeded(endingField: modelField)
        }
        self.ollamaModelField = modelField

        y = addSettingGroup(
            [
                .action(
                    title: GotooL10n.text("prefs.ai.providerPresetTitle", defaultValue: "Provider Preset"),
                    subtitle: GotooL10n.text("prefs.ai.localPresetSub", defaultValue: "Fill standard loopback endpoint for Ollama or MLX / LM Studio"),
                    buttons: [mlxPresetBtn, ollamaPresetBtn]
                ),
                .textField(title: GotooL10n.text("prefs.ai.localUrlTitle", defaultValue: "Local Server URL"), subtitle: nil, field: urlField),
                .statusAction(
                    title: GotooL10n.text("prefs.ai.discoverLocalTitle", defaultValue: "Discover Local Models"),
                    statusLabel: localDiscLbl,
                    buttons: [discoverLocalBtn]
                ),
                .popup(
                    title: GotooL10n.text("prefs.ai.modelPickerTitle", defaultValue: "Discovered Model"),
                    subtitle: nil,
                    items: localPickerItems,
                    selectedIndex: localSelectedIdx
                ) { [weak self] _, title in
                    guard !title.isEmpty else { return }
                    self?.ollamaModelField?.stringValue = title
                    AppState.shared.updateSettings { $0.ai.ollamaModel = title }
                },
                .textField(title: GotooL10n.text("prefs.ai.localModelTitle", defaultValue: "Local Model Name"), subtitle: nil, field: modelField),
            ],
            to: doc,
            x: cardX,
            y: y,
            width: cardW,
            theme: theme
        )
        return y
    }

    private func assignDeterministicIdentifierIfSegmented(in doc: NSView, title: String) {
        func findSegmented(in view: NSView) -> GotooSegmentedPill? {
            if let seg = view as? GotooSegmentedPill, seg.accessibilityLabel() == title {
                return seg
            }
            for sub in view.subviews {
                if let hit = findSegmented(in: sub) { return hit }
            }
            return nil
        }
        if let seg = findSegmented(in: doc) {
            seg.identifier = NSUserInterfaceItemIdentifier("prefs.ai.localRuntime.seg")
        }
    }

    internal func makeCompactInfoChip(
        text: String,
        symbol: String? = nil,
        tone: SemanticChipTone,
        surface: SemanticChipSurface = .surfaceRaised,
        tooltip: String? = nil
    ) -> (view: GotooStatusBadge, width: CGFloat, height: CGFloat) {
        let chip = GotooStatusBadge(frame: .zero)
        chip.identifier = NSUserInterfaceItemIdentifier("prefs.ai.infochip")
        chip.configure(
            text: text,
            tone: tone,
            symbol: symbol,
            surface: surface,
            style: .compact,
            showsDefaultHairline: false,
            cornerRadius: DesignTokens.radiusControl,
            tooltip: tooltip
        )
        let size = chip.intrinsicContentSize
        chip.frame = NSRect(origin: .zero, size: size)
        return (chip, size.width, size.height)
    }

    private func layoutWrappingChips(
        _ chips: [(view: GotooStatusBadge, width: CGFloat, height: CGFloat)],
        startX: CGFloat,
        startY: CGFloat,
        maxWidth: CGFloat,
        gapX: CGFloat = 6,
        gapY: CGFloat = 6
    ) -> (frames: [NSRect], totalHeight: CGFloat) {
        guard !chips.isEmpty else { return ([], 0) }
        var frames: [NSRect] = []
        var curX = startX
        var curY = startY
        var rowH: CGFloat = 0
        let maxRight = startX + max(60, maxWidth)

        for chip in chips {
            let w = min(max(60, maxWidth), chip.width)
            if curX > startX && curX + w > maxRight {
                curX = startX
                curY += rowH + gapY
                rowH = 0
            }
            frames.append(NSRect(x: curX, y: curY, width: w, height: chip.height))
            curX += w + gapX
            rowH = max(rowH, chip.height)
        }
        return (frames, (curY - startY) + rowH)
    }

    private func buildLocalRuntimeStatusCardRow(
        runtime: LocalModelRuntimeKind,
        status: LocalRuntimeStatus,
        cardW: CGFloat,
        theme: ResolvedTheme
    ) -> SettingRow {
        let padX: CGFloat = 14
        let isDetecting = isDetectingLocalRuntimes && !hasCompletedInitialLocalRuntimeDetect
        let titleText: String
        let statusChipText: String
        let statusChipTone: SemanticChipTone
        let subtitleText: String

        if isDetecting {
            titleText = String(
                format: GotooL10n.text("prefs.ai.runtime.detectingTitle", defaultValue: "Detecting %@ Runtime…"),
                runtime.displayName
            )
            statusChipText = GotooL10n.text("prefs.ai.runtime.badge.checking", defaultValue: "Checking")
            statusChipTone = .neutralSecondary
            subtitleText = GotooL10n.text("prefs.ai.runtime.detectingSub", defaultValue: "Checking local installation and loopback endpoint")
        } else {
            switch status.installState {
            case .running:
                titleText = String(
                    format: GotooL10n.text("prefs.ai.runtime.runningTitle", defaultValue: "%@ Runtime Running"),
                    runtime.displayName
                )
                statusChipText = String(
                    format: GotooL10n.text("prefs.ai.runtime.badge.running", defaultValue: "Ready · %@"),
                    runtime.backendBadge
                )
                statusChipTone = .success
                let modelCount = status.discoveredModels.count
                subtitleText = String(
                    format: GotooL10n.text("prefs.ai.runtime.runningSub", defaultValue: "Connected to %@ (%lld models discovered)"),
                    status.endpointURL,
                    Int64(modelCount)
                )
            case .installedStopped:
                titleText = String(
                    format: GotooL10n.text("prefs.ai.runtime.installedTitle", defaultValue: "%@ Runtime Installed"),
                    runtime.displayName
                )
                statusChipText = GotooL10n.text("prefs.ai.runtime.badge.stopped", defaultValue: "Installed · Stopped")
                statusChipTone = .warning
                subtitleText = String(
                    format: GotooL10n.text("prefs.ai.runtime.installedSub", defaultValue: "Detected locally at %@ — start it to serve models"),
                    status.appBundlePath ?? status.cliExecutablePath ?? status.endpointURL
                )
            case .notInstalled:
                titleText = String(
                    format: GotooL10n.text("prefs.ai.runtime.missingTitle", defaultValue: "%@ Runtime Not Installed"),
                    runtime.displayName
                )
                statusChipText = GotooL10n.text("prefs.ai.runtime.badge.notInstalled", defaultValue: "Not Installed")
                statusChipTone = .neutralSecondary
                subtitleText = String(
                    format: GotooL10n.text(
                        "prefs.ai.runtime.missingSub",
                        defaultValue: "Install %@ locally to run private offline models on this Mac"
                    ),
                    runtime.displayName
                )
            }
        }

        let isManagedRunning = LocalRuntimeActionService.shared.isManagedProcessRunning(runtime)
        var actionButtons: [GotooPillButton] = []
        switch status.installState {
        case .notInstalled:
            let dlBtn = GotooPillButton(
                title: GotooL10n.text("prefs.ai.runtime.downloadBtn", defaultValue: "Download"),
                symbol: "arrow.down.circle",
                style: .accent,
                tooltip: status.runtime.officialDownloadURL.absoluteString
            )
            dlBtn.controlSize = .small
            dlBtn.identifier = NSUserInterfaceItemIdentifier("localruntime.download")
            dlBtn.target = self
            dlBtn.action = #selector(downloadLocalRuntimeClicked)
            actionButtons.append(dlBtn)
        case .installedStopped:
            let startBtn = GotooPillButton(
                title: isLaunchingLocalRuntime
                    ? GotooL10n.text("prefs.ai.runtime.startingBtn", defaultValue: "Starting…")
                    : GotooL10n.text("prefs.ai.runtime.startBtn", defaultValue: "Start"),
                symbol: "bolt.fill",
                style: .accent,
                tooltip: GotooL10n.text("prefs.ai.runtime.startTooltip", defaultValue: "Start the detected local runtime")
            )
            startBtn.controlSize = .small
            startBtn.isEnabled = !isLaunchingLocalRuntime
            startBtn.identifier = NSUserInterfaceItemIdentifier("localruntime.start")
            startBtn.target = self
            startBtn.action = #selector(startLocalRuntimeClicked)
            actionButtons.append(startBtn)
        case .running:
            if isManagedRunning {
                let stopBtn = GotooPillButton(
                    title: GotooL10n.text("prefs.ai.runtime.stopBtn", defaultValue: "Stop"),
                    symbol: "stop.fill",
                    style: .neutral,
                    tooltip: GotooL10n.text("prefs.ai.runtime.stopTooltip", defaultValue: "Stop the runtime process started by Gotoo")
                )
                stopBtn.controlSize = .small
                stopBtn.identifier = NSUserInterfaceItemIdentifier("localruntime.stop")
                stopBtn.target = self
                stopBtn.action = #selector(stopLocalRuntimeClicked)
                actionButtons.append(stopBtn)
            }
        }

        if Self.normalizedEndpointURL(AppState.shared.settings.ai.ollamaBaseURL) != Self.normalizedEndpointURL(runtime.defaultBaseURL) {
            let useDefaultBtn = GotooPillButton(
                title: GotooL10n.text("prefs.ai.runtime.useDefaultEndpointBtn", defaultValue: "Use Default Endpoint"),
                symbol: "link",
                style: .neutral,
                tooltip: String(
                    format: GotooL10n.text("prefs.ai.runtime.useDefaultEndpointTooltip", defaultValue: "Set Local Server URL to %@"),
                    runtime.defaultBaseURL
                )
            )
            useDefaultBtn.controlSize = .small
            useDefaultBtn.identifier = NSUserInterfaceItemIdentifier("localruntime.useDefaultEndpoint")
            useDefaultBtn.target = self
            useDefaultBtn.action = #selector(useSelectedRuntimeDefaultEndpointClicked)
            actionButtons.append(useDefaultBtn)
        }

        let recheckBtn = GotooPillButton(
            title: status.installState == .running
                ? GotooL10n.text("prefs.ai.runtime.refreshBtn", defaultValue: "Refresh")
                : GotooL10n.text("prefs.ai.runtime.recheckBtn", defaultValue: "Re-check"),
            symbol: "arrow.clockwise",
            style: .neutral,
            tooltip: GotooL10n.text("prefs.ai.runtime.recheckTooltip", defaultValue: "Re-detect local runtime installation and endpoint status")
        )
        recheckBtn.controlSize = .small
        recheckBtn.isEnabled = !isDetectingLocalRuntimes
        recheckBtn.identifier = NSUserInterfaceItemIdentifier("localruntime.recheck")
        recheckBtn.target = self
        recheckBtn.action = #selector(recheckLocalRuntimesClicked)
        actionButtons.append(recheckBtn)

        let totalButtonsW: CGFloat =
            actionButtons.reduce(0) { sum, btn in
                sum + max(68, ceil(btn.intrinsicContentSize.width) + 4)
            } + CGFloat(max(0, actionButtons.count - 1)) * 8
        let fullTextW = max(140, cardW - padX * 2)
        let inlineTextW = cardW - padX * 2 - totalButtonsW - 12
        let shouldStackButtons = inlineTextW < 180 || DesignTokens.activeTextScale >= 1.5
        let headerTextW = shouldStackButtons ? fullTextW : inlineTextW

        let titleFont = DesignTokens.fontMedium(13)
        let subFont = DesignTokens.fontSmall(11)
        let titleMeasured = Self.measuredTextHeight(titleText, font: titleFont, width: headerTextW, maxLines: 0, baseLineHeight: 18)
        let subMeasured = Self.measuredTextHeight(subtitleText, font: subFont, width: headerTextW, maxLines: 0, baseLineHeight: 15)

        let statusChip = makeCompactInfoChip(
            text: statusChipText,
            tone: statusChipTone
        )
        let versionChip = status.versionString.map {
            makeCompactInfoChip(
                text: $0,
                tone: .neutralSecondary
            )
        }
        var headerChips = [statusChip]
        if let versionChip {
            headerChips.append(versionChip)
        }
        let chipsLayout = layoutWrappingChips(headerChips, startX: padX, startY: 0, maxWidth: headerTextW)

        let showInstallCmd = !isDetecting && status.installState == .notInstalled
        let installCmd = runtime.installCommand(hasHomebrew: status.hasHomebrew)
        let copyBtn = GotooPillButton(
            title: GotooL10n.text("prefs.ai.runtime.copyBtn", defaultValue: "Copy"),
            symbol: "doc.on.doc",
            style: .neutral,
            tooltip: GotooL10n.text("prefs.ai.runtime.copyInstallTooltip", defaultValue: "Copy install command")
        )
        copyBtn.controlSize = .small
        copyBtn.identifier = NSUserInterfaceItemIdentifier("localruntime.copyinstall")
        copyBtn.target = self
        copyBtn.action = #selector(copyLocalRuntimeInstallCommandClicked)

        let cmdCopyW = max(62, ceil(copyBtn.intrinsicContentSize.width) + 4)
        let cmdBoxW = fullTextW
        let cmdFont = DesignTokens.fontMonoDigits(11)
        let cmdTextW = max(80, cmdBoxW - 12 - 8 - cmdCopyW - 8)
        let cmdMeasured = Self.measuredTextHeight(installCmd, font: cmdFont, width: cmdTextW, maxLines: 0, baseLineHeight: 16)
        let cmdBoxH = max(DesignTokens.scaledDimension(32), cmdMeasured.height + 12)

        let rawActionMsg = localRuntimeActionMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let actionErrorCue = localRuntimeActionIsError ? DesignTokens.statusCue(for: .error) : nil
        let actionMsg: String
        if let actionErrorCue, !rawActionMsg.isEmpty {
            actionMsg =
                rawActionMsg.hasPrefix(actionErrorCue.textPrefix)
                ? rawActionMsg
                : "\(actionErrorCue.textPrefix)\(rawActionMsg)"
        } else {
            actionMsg = rawActionMsg
        }
        let actionErrorIconSize = DesignTokens.scaledDimension(12)
        let actionErrorIconGap: CGFloat = 5
        let actionMsgMeasureW =
            actionErrorCue != nil
            ? max(120, fullTextW - actionErrorIconSize - actionErrorIconGap)
            : fullTextW
        let actionMsgMeasured =
            actionMsg.isEmpty
            ? (height: CGFloat(0), wraps: false)
            : Self.measuredTextHeight(actionMsg, font: subFont, width: actionMsgMeasureW, maxLines: 0, baseLineHeight: 15)

        let topPad: CGFloat = 12
        var curY = topPad + titleMeasured.height + 5
        curY += chipsLayout.totalHeight + 6
        curY += subMeasured.height

        var stackedBtnFrames: [NSRect] = []
        if shouldStackButtons {
            let stacked = computeStackedButtonFrames(
                buttons: actionButtons,
                minButtonWidth: 68,
                startX: padX,
                startY: curY + 8,
                maxWidth: fullTextW
            )
            stackedBtnFrames = stacked.frames
            curY += 8 + stacked.totalHeight
        }

        let cmdBoxY = curY + 8
        if showInstallCmd {
            curY = cmdBoxY + cmdBoxH
        }
        let pendingActivation: PendingPulledModelActivation?
        if runtime == .ollama,
            let pending = pendingPulledModelToActivate,
            !OpenAICompatibleProvider.isModelInstalled(AppState.shared.settings.ai.ollamaModel, in: [pending.modelTag])
        {
            pendingActivation = pending
        } else {
            pendingActivation = nil
        }
        var activatePulledBtn: GotooPillButton?
        if let pending = pendingActivation {
            let btn = GotooPillButton(
                title: String(
                    format: GotooL10n.text("prefs.ai.models.activatePulledBtn", defaultValue: "Activate %@"),
                    pending.modelTag
                ),
                symbol: "checkmark.circle",
                style: .accent,
                tooltip: pending.modelTag
            )
            btn.controlSize = .small
            btn.identifier = NSUserInterfaceItemIdentifier("localruntime.activatePulledModel")
            btn.target = self
            btn.action = #selector(activatePendingPulledModelClicked)
            activatePulledBtn = btn
        }

        let actionMsgY = curY + 6
        if !actionMsg.isEmpty {
            curY = actionMsgY + actionMsgMeasured.height
        }
        let activatePulledBtnY = curY + 8
        let activatePulledBtnW: CGFloat
        let activatePulledBtnH: CGFloat
        if let btn = activatePulledBtn {
            activatePulledBtnW = min(fullTextW, max(92, ceil(btn.intrinsicContentSize.width) + 6))
            activatePulledBtnH = max(DesignTokens.scaledDimension(26), ceil(btn.intrinsicContentSize.height))
            curY = activatePulledBtnY + activatePulledBtnH
        } else {
            activatePulledBtnW = 0
            activatePulledBtnH = 0
        }
        let rowH = max(DesignTokens.scaledDimension(72), curY + 12)

        return .customView(height: rowH) { rowView, rowW, t in
            let availableHeaderW = shouldStackButtons ? max(140, rowW - padX * 2) : max(140, rowW - padX * 2 - totalButtonsW - 12)

            let titleLbl = Self.makeWrappingLabel(
                titleText,
                font: titleFont,
                color: t.inkPrimary,
                wraps: titleMeasured.wraps,
                maxWidth: availableHeaderW
            )
            titleLbl.frame = NSRect(x: padX, y: topPad, width: availableHeaderW, height: titleMeasured.height)
            rowView.addSubview(titleLbl)

            let chipStartY = titleLbl.frame.maxY + 5
            let resolvedChipLayout = self.layoutWrappingChips(headerChips, startX: padX, startY: chipStartY, maxWidth: availableHeaderW)
            for (idx, chip) in headerChips.enumerated() {
                chip.view.frame = resolvedChipLayout.frames[idx]
                rowView.addSubview(chip.view)
            }

            let subY = chipStartY + resolvedChipLayout.totalHeight + 6
            let subLbl = Self.makeWrappingLabel(
                subtitleText,
                font: subFont,
                color: t.inkSecondary,
                wraps: subMeasured.wraps,
                maxWidth: availableHeaderW
            )
            subLbl.frame = NSRect(x: padX, y: subY, width: availableHeaderW, height: subMeasured.height)
            rowView.addSubview(subLbl)

            if shouldStackButtons {
                for (idx, btn) in actionButtons.enumerated() {
                    btn.frame = stackedBtnFrames[idx]
                    rowView.addSubview(btn)
                }
            } else {
                var rightX = rowW - padX
                for btn in actionButtons.reversed() {
                    let btnW = max(68, ceil(btn.intrinsicContentSize.width) + 4)
                    let btnH = max(DesignTokens.scaledDimension(26), ceil(btn.intrinsicContentSize.height))
                    rightX -= btnW
                    btn.frame = NSRect(x: rightX, y: topPad + 2, width: btnW, height: btnH)
                    rowView.addSubview(btn)
                    rightX -= 8
                }
            }

            if showInstallCmd {
                let boxW = max(140, rowW - padX * 2)
                let box = BackgroundView(frame: NSRect(x: padX, y: cmdBoxY, width: boxW, height: cmdBoxH))
                box.backgroundColor = t.controlBg
                box.borderColor = t.hairline.scalingAlpha(by: t.isDark ? 1.0 : 0.75)
                box.borderWidth = DesignTokens.strokeHairline
                box.cornerRadius = DesignTokens.radiusControl
                rowView.addSubview(box)

                let copyH = max(DesignTokens.scaledDimension(22), min(cmdBoxH - 6, ceil(copyBtn.intrinsicContentSize.height)))
                copyBtn.frame = NSRect(
                    x: boxW - 8 - cmdCopyW,
                    y: max(2, floor((cmdBoxH - copyH) / 2)),
                    width: cmdCopyW,
                    height: copyH
                )
                box.addSubview(copyBtn)

                let labelW = max(80, copyBtn.frame.minX - 18)
                let cmdLbl: NSTextField
                if cmdMeasured.wraps {
                    cmdLbl = Self.makeWrappingLabel(
                        installCmd,
                        font: cmdFont,
                        color: t.inkPrimary,
                        wraps: true,
                        maxWidth: labelW
                    )
                    cmdLbl.frame = NSRect(x: 10, y: max(4, floor((cmdBoxH - cmdMeasured.height) / 2)), width: labelW, height: cmdMeasured.height)
                } else {
                    cmdLbl = NSTextField.gotooOpticallyCenteredLabel(installCmd, font: cmdFont, lineBreakMode: .byTruncatingMiddle)
                    cmdLbl.font = cmdFont
                    cmdLbl.textColor = t.inkPrimary
                    cmdLbl.frame = NSRect(x: 10, y: 0, width: labelW, height: cmdBoxH)
                }
                cmdLbl.isSelectable = true
                box.addSubview(cmdLbl)
            }

            if !actionMsg.isEmpty {
                let availMsgW = max(140, rowW - padX * 2)
                var msgX = padX
                var msgW = availMsgW
                if let actionErrorCue {
                    let iconView = GotooCenteredSymbolView(
                        symbol: actionErrorCue.symbolName,
                        pointSize: DesignTokens.scaledDimension(11),
                        weight: .medium
                    )
                    iconView.identifier = NSUserInterfaceItemIdentifier("localruntime.actionErrorIcon")
                    iconView.tintColor = t.danger
                    iconView.setAccessibilityElement(false)
                    iconView.frame = NSRect(
                        x: padX,
                        y: actionMsgY,
                        width: actionErrorIconSize,
                        height: DesignTokens.scaledDimension(15)
                    )
                    rowView.addSubview(iconView)
                    msgX = padX + actionErrorIconSize + actionErrorIconGap
                    msgW = max(120, availMsgW - actionErrorIconSize - actionErrorIconGap)
                }
                let msgLbl = Self.makeWrappingLabel(
                    actionMsg,
                    font: subFont,
                    color: self.localRuntimeActionIsError ? t.danger : t.inkSecondary,
                    wraps: actionMsgMeasured.wraps,
                    maxWidth: msgW
                )
                msgLbl.identifier = NSUserInterfaceItemIdentifier("localruntime.actionMessage")
                msgLbl.frame = NSRect(x: msgX, y: actionMsgY, width: msgW, height: actionMsgMeasured.height)
                rowView.addSubview(msgLbl)
            }

            if let btn = activatePulledBtn {
                let maxBtnW = max(140, rowW - padX * 2)
                btn.frame = NSRect(x: padX, y: activatePulledBtnY, width: min(maxBtnW, activatePulledBtnW), height: activatePulledBtnH)
                rowView.addSubview(btn)
            }
        }
    }

    private func buildLocalHardwareRow(
        hardware: LocalHardwareProfile,
        cardW: CGFloat,
        theme: ResolvedTheme
    ) -> SettingRow {
        let padX: CGFloat = 14
        var chips: [(view: GotooStatusBadge, width: CGFloat, height: CGFloat)] = []
        if hardware.gpuBudgetGB > 0 {
            chips.append(
                makeCompactInfoChip(
                    text: String(
                        format: GotooL10n.text("prefs.ai.hardware.gpuMemory", defaultValue: "%@ GPU Memory"),
                        LocalHardwareProfile.formattedGB(hardware.gpuBudgetGB)
                    ),
                    symbol: "cpu",
                    tone: .neutral,
                    tooltip: GotooL10n.text(
                        "prefs.ai.hardware.gpuMemoryTooltip",
                        defaultValue: "Recommended maximum Metal GPU working set available for local model weights"
                    )
                )
            )
        }
        chips.append(
            makeCompactInfoChip(
                text: String(
                    format: GotooL10n.text("prefs.ai.hardware.systemMemory", defaultValue: "%@ Memory"),
                    LocalHardwareProfile.formattedGB(hardware.physicalMemoryGB)
                ),
                symbol: "memorychip",
                tone: .neutral
            )
        )
        if hardware.hasUnifiedMemory {
            chips.append(
                makeCompactInfoChip(
                    text: GotooL10n.text("prefs.ai.hardware.unifiedMemory", defaultValue: "Unified Memory"),
                    tone: .accent
                )
            )
        }
        if let gpuName = hardware.gpuName, !gpuName.isEmpty {
            chips.append(
                makeCompactInfoChip(
                    text: gpuName,
                    tone: .neutralSecondary
                )
            )
        }
        let maxW = max(140, cardW - padX * 2)
        let layout = layoutWrappingChips(chips, startX: padX, startY: 12, maxWidth: maxW, gapX: 8, gapY: 8)
        let rowH = max(DesignTokens.scaledDimension(44), layout.totalHeight + 24)
        return .customView(height: rowH) { rowView, rowW, _ in
            let availableW = max(140, rowW - padX * 2)
            let actual = self.layoutWrappingChips(chips, startX: padX, startY: 12, maxWidth: availableW, gapX: 8, gapY: 8)
            for (idx, chip) in chips.enumerated() {
                chip.view.frame = actual.frames[idx]
                rowView.addSubview(chip.view)
            }
        }
    }

    private func buildRecommendedModelRow(
        entry: LocalModelCatalogEntry,
        runtime: LocalModelRuntimeKind,
        runtimeStatus: LocalRuntimeStatus,
        hardware: LocalHardwareProfile,
        isRecommended: Bool,
        activeModelName: String,
        cardW: CGFloat,
        theme: ResolvedTheme
    ) -> SettingRow {
        let padX: CGFloat = 14
        let modelID = entry.modelIdentifier(for: runtime)
        let isInstalled = OpenAICompatibleProvider.isModelInstalled(modelID, in: discoveredLocalModels)
        let isActive = OpenAICompatibleProvider.isModelInstalled(activeModelName, in: [modelID])
        let isPulling = pullingModelID == entry.id

        let buttonTitle: String
        let buttonSymbol: String?
        let buttonStyle: GotooPillButton.Style
        let buttonEnabled: Bool
        let buttonTooltip: String
        if isPulling {
            buttonTitle = GotooL10n.text("prefs.ai.models.cancelBtn", defaultValue: "Cancel")
            buttonSymbol = "xmark"
            buttonStyle = .neutral
            buttonEnabled = true
            buttonTooltip = GotooL10n.text("prefs.ai.models.cancelTooltip", defaultValue: "Cancel active model download")
        } else if isInstalled && isActive {
            buttonTitle = GotooL10n.text("prefs.ai.models.activeBtn", defaultValue: "Active")
            buttonSymbol = "checkmark"
            buttonStyle = .ghost
            buttonEnabled = false
            buttonTooltip = GotooL10n.text("prefs.ai.models.activeTooltip", defaultValue: "Currently selected local model")
        } else if isInstalled {
            buttonTitle = GotooL10n.text("prefs.ai.models.useBtn", defaultValue: "Use Model")
            buttonSymbol = "checkmark.circle"
            buttonStyle = .accent
            buttonEnabled = true
            buttonTooltip = modelID
        } else if runtime == .ollama && runtimeStatus.installState == .running {
            buttonTitle = String(
                format: GotooL10n.text("prefs.ai.models.downloadSizeBtn", defaultValue: "Download · %.1f GB"),
                entry.downloadSizeGB
            )
            buttonSymbol = "arrow.down.to.line"
            buttonStyle = .neutral
            buttonEnabled = pullingModelID == nil
            buttonTooltip = entry.pullCommand(for: runtime)
        } else if runtime == .mlx && runtimeStatus.installState != .notInstalled {
            buttonTitle = GotooL10n.text("prefs.ai.models.startModelBtn", defaultValue: "Start Model")
            buttonSymbol = "play.fill"
            buttonStyle = .neutral
            buttonEnabled = !isLaunchingLocalRuntime
            buttonTooltip = entry.pullCommand(for: runtime)
        } else {
            buttonTitle = String(
                format: GotooL10n.text("prefs.ai.models.copyCmdSizeBtn", defaultValue: "Copy Command · %.1f GB"),
                entry.downloadSizeGB
            )
            buttonSymbol = "doc.on.doc"
            buttonStyle = .neutral
            buttonEnabled = true
            buttonTooltip = entry.pullCommand(for: runtime)
        }

        let actionBtn = GotooPillButton(
            title: buttonTitle,
            symbol: buttonSymbol,
            style: buttonStyle,
            tooltip: buttonTooltip
        )
        actionBtn.controlSize = .small
        actionBtn.isEnabled = buttonEnabled
        actionBtn.identifier = NSUserInterfaceItemIdentifier("localmodel.action:\(entry.id)")
        actionBtn.target = self
        actionBtn.action = #selector(recommendedModelActionClicked(_:))

        let btnW = max(92, ceil(actionBtn.intrinsicContentSize.width) + 6)
        let btnH = max(DesignTokens.scaledDimension(26), ceil(actionBtn.intrinsicContentSize.height))
        let fullTextW = max(140, cardW - padX * 2)
        let inlineTextW = cardW - padX * 2 - btnW - 14
        let shouldStack = inlineTextW < 200 || DesignTokens.activeTextScale >= 1.5
        let textW = shouldStack ? fullTextW : inlineTextW

        let titleFont = DesignTokens.fontMedium(13)
        let subFont = DesignTokens.fontSmall(11)
        let titleMeasured = Self.measuredTextHeight(entry.displayName, font: titleFont, width: textW, maxLines: 0, baseLineHeight: 18)
        let summaryMeasured = Self.measuredTextHeight(entry.summary, font: subFont, width: textW, maxLines: 0, baseLineHeight: 15)

        var titleBadges: [(view: GotooStatusBadge, width: CGFloat, height: CGFloat)] = []
        if isRecommended {
            titleBadges.append(
                makeCompactInfoChip(
                    text: GotooL10n.text("prefs.ai.models.badge.recommended", defaultValue: "Recommended"),
                    tone: .accent
                )
            )
        }
        if isActive {
            titleBadges.append(
                makeCompactInfoChip(
                    text: GotooL10n.text("prefs.ai.models.badge.active", defaultValue: "Active"),
                    tone: .success
                )
            )
        }

        let fitTier = entry.fitTier(for: hardware)
        let fitChip: (view: GotooStatusBadge, width: CGFloat, height: CGFloat)
        switch fitTier {
        case .fullGPU:
            fitChip = makeCompactInfoChip(
                text: GotooL10n.text("prefs.ai.models.fit.fullGPU", defaultValue: "Runs Fully on GPU"),
                symbol: "cpu",
                tone: .success
            )
        case .tightGPU:
            fitChip = makeCompactInfoChip(
                text: GotooL10n.text("prefs.ai.models.fit.tightGPU", defaultValue: "Tight Memory"),
                symbol: "exclamationmark.triangle",
                tone: .warning
            )
        case .tooLarge:
            fitChip = makeCompactInfoChip(
                text: GotooL10n.text("prefs.ai.models.fit.tooLarge", defaultValue: "Exceeds GPU Memory"),
                symbol: "xmark.circle",
                tone: .danger
            )
        }

        var metaChips = [
            fitChip,
            makeCompactInfoChip(
                text: String(
                    format: GotooL10n.text("prefs.ai.models.contextBadge", defaultValue: "%lldK Context"),
                    Int64(entry.contextWindowK)
                ),
                tone: .neutralSecondary
            ),
        ]
        if entry.supportsVision {
            metaChips.append(
                makeCompactInfoChip(
                    text: GotooL10n.text("prefs.ai.models.visionBadge", defaultValue: "Vision"),
                    tone: .accent
                )
            )
        }

        let topPad: CGFloat = 11
        let singleLineTitleW = ceil((entry.displayName as NSString).size(withAttributes: [.font: titleFont]).width) + 2
        let badgesInlineW: CGFloat =
            titleBadges.reduce(0) { $0 + $1.width } + CGFloat(max(0, titleBadges.count - 1)) * 6
        let placeTitleBadgesInline =
            !titleBadges.isEmpty && !titleMeasured.wraps && (singleLineTitleW + 8 + badgesInlineW <= textW)
        let titleBadgesMaxH = titleBadges.map(\.height).max() ?? 0
        let titleHeaderH =
            placeTitleBadgesInline ? max(titleMeasured.height, titleBadgesMaxH) : titleMeasured.height
        let badgeLayout = layoutWrappingChips(titleBadges, startX: padX, startY: 0, maxWidth: textW)
        let metaLayout = layoutWrappingChips(metaChips, startX: padX, startY: 0, maxWidth: textW)
        var curY = topPad + titleHeaderH
        if !titleBadges.isEmpty && !placeTitleBadgesInline {
            curY += 4 + badgeLayout.totalHeight
        }
        curY += 4 + summaryMeasured.height + 6 + metaLayout.totalHeight

        let progressLabelText = isPulling ? (pullProgressText ?? GotooL10n.text("prefs.ai.models.pulling", defaultValue: "Downloading…")) : ""
        let progressMeasured =
            isPulling
            ? Self.measuredTextHeight(progressLabelText, font: DesignTokens.fontSmall(10.5), width: textW, maxLines: 1, baseLineHeight: 14)
            : (height: CGFloat(0), wraps: false)
        if isPulling {
            curY += 8 + 4 + 4 + progressMeasured.height
        }
        if shouldStack {
            curY += 10 + btnH
        }
        let rowH = max(DesignTokens.scaledDimension(78), curY + 11)

        return .customView(height: rowH) { rowView, rowW, t in
            let availTextW = shouldStack ? max(140, rowW - padX * 2) : max(140, rowW - padX * 2 - btnW - 14)

            let titleLbl = Self.makeWrappingLabel(
                entry.displayName,
                font: titleFont,
                color: t.inkPrimary,
                wraps: titleMeasured.wraps,
                maxWidth: availTextW
            )
            let titleWidth = placeTitleBadgesInline ? min(singleLineTitleW, availTextW) : availTextW
            let titleY =
                placeTitleBadgesInline
                ? topPad + max(0, floor((titleHeaderH - titleMeasured.height) / 2))
                : topPad
            titleLbl.frame = NSRect(x: padX, y: titleY, width: titleWidth, height: titleMeasured.height)
            rowView.addSubview(titleLbl)

            var innerY = topPad + titleHeaderH
            if placeTitleBadgesInline {
                var badgeX = titleLbl.frame.maxX + 8
                for chip in titleBadges {
                    let badgeY = topPad + max(0, floor((titleHeaderH - chip.height) / 2))
                    chip.view.frame = NSRect(x: badgeX, y: badgeY, width: chip.width, height: chip.height)
                    rowView.addSubview(chip.view)
                    badgeX += chip.width + 6
                }
            } else if !titleBadges.isEmpty {
                innerY += 4
                let placedBadges = self.layoutWrappingChips(titleBadges, startX: padX, startY: innerY, maxWidth: availTextW)
                for (idx, chip) in titleBadges.enumerated() {
                    chip.view.frame = placedBadges.frames[idx]
                    rowView.addSubview(chip.view)
                }
                innerY += placedBadges.totalHeight
            }

            innerY += 4
            let subLbl = Self.makeWrappingLabel(
                entry.summary,
                font: subFont,
                color: t.inkSecondary,
                wraps: summaryMeasured.wraps,
                maxWidth: availTextW
            )
            subLbl.frame = NSRect(x: padX, y: innerY, width: availTextW, height: summaryMeasured.height)
            rowView.addSubview(subLbl)

            innerY += summaryMeasured.height + 6
            let placedMeta = self.layoutWrappingChips(metaChips, startX: padX, startY: innerY, maxWidth: availTextW)
            for (idx, chip) in metaChips.enumerated() {
                chip.view.frame = placedMeta.frames[idx]
                rowView.addSubview(chip.view)
            }
            innerY += placedMeta.totalHeight

            if isPulling {
                innerY += 8
                let track = BackgroundView(frame: NSRect(x: padX, y: innerY, width: availTextW, height: 4))
                track.identifier = NSUserInterfaceItemIdentifier("localmodel.progress:\(entry.id)")
                track.backgroundColor = t.progressTrack
                track.cornerRadius = 2
                if t.isIncreasedContrast {
                    track.borderColor = t.controlBorder
                    track.borderWidth = DesignTokens.strokeRegular
                } else {
                    track.borderColor = .clear
                    track.borderWidth = 0
                }
                track.setAccessibilityElement(true)
                track.setAccessibilityRole(.progressIndicator)
                track.setAccessibilityLabel(
                    String(
                        format: GotooL10n.text("prefs.ai.models.pullProgressA11yLabel", defaultValue: "%@ download progress"),
                        entry.displayName
                    )
                )
                track.setAccessibilityMinValue(0)
                track.setAccessibilityMaxValue(100)
                if let actualFraction = self.pullProgressFraction {
                    let pct = max(0, min(100, Int(round(actualFraction * 100))))
                    track.setAccessibilityValue(pct)
                } else {
                    track.setAccessibilityValue(nil)
                }
                track.setAccessibilityValueDescription(progressLabelText)
                rowView.addSubview(track)

                let fraction = CGFloat(max(0.05, min(1.0, self.pullProgressFraction ?? 0.12)))
                let fill = BackgroundView(frame: NSRect(x: 0, y: 0, width: max(8, availTextW * fraction), height: 4))
                fill.identifier = NSUserInterfaceItemIdentifier("localmodel.progressFill:\(entry.id)")
                fill.backgroundColor = t.accent
                fill.cornerRadius = 2
                fill.setAccessibilityElement(false)
                track.addSubview(fill)

                innerY += 8
                let pLbl = NSTextField(labelWithString: progressLabelText)
                pLbl.identifier = NSUserInterfaceItemIdentifier("localmodel.progressLabel:\(entry.id)")
                pLbl.font = DesignTokens.fontSmall(10.5)
                pLbl.textColor = t.inkSecondary
                pLbl.lineBreakMode = .byTruncatingTail
                pLbl.frame = NSRect(x: padX, y: innerY, width: availTextW, height: progressMeasured.height)
                rowView.addSubview(pLbl)
                innerY += progressMeasured.height

                self.activePullProgressTrack = track
                self.activePullProgressFill = fill
                self.activePullProgressLabel = pLbl
                self.activePullProgressEntryID = entry.id
            }

            if shouldStack {
                actionBtn.frame = NSRect(x: padX, y: innerY + 10, width: min(max(140, rowW - padX * 2), btnW), height: btnH)
            } else {
                actionBtn.frame = NSRect(x: rowW - padX - btnW, y: max(12, floor((rowH - btnH) / 2)), width: btnW, height: btnH)
            }
            rowView.addSubview(actionBtn)
        }
    }

    private static func normalizedEndpointURL(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
    }

    private func resolveEndpointForRuntimeAction(
        runtime: LocalModelRuntimeKind,
        targetEndpoint: String
    ) -> EndpointResolution {
        let currentURL = AppState.shared.settings.ai.ollamaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetURL = targetEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !currentURL.isEmpty else {
            return .useTargetWithoutConfirmation(targetURL)
        }
        if Self.normalizedEndpointURL(currentURL) == Self.normalizedEndpointURL(targetURL) {
            return .keepCurrent(currentURL)
        }
        let isCustom = !LocalModelRuntimeKind.allCases.contains {
            Self.normalizedEndpointURL($0.defaultBaseURL) == Self.normalizedEndpointURL(currentURL)
        }
        let isLoopback = PrivacyGuard.isLoopbackEndpoint(currentURL)
        let configuredRuntime = LocalRuntimeDetector.inferRuntime(fromBaseURL: currentURL)
        if isCustom && isLoopback && configuredRuntime == runtime {
            return .keepCurrent(currentURL)
        }
        if isCustom {
            return .confirmOverwrite(current: currentURL, target: targetURL)
        }
        return .useTargetWithoutConfirmation(targetURL)
    }

    private func confirmEndpointOverwrite(
        runtime: LocalModelRuntimeKind,
        current: String,
        target: String
    ) async -> Bool {
        await WindowSheetCoordinator.confirm(
            in: window,
            title: String(
                format: GotooL10n.text("prefs.ai.runtime.confirmEndpointTitle", defaultValue: "Replace Custom Local Server URL for %@?"),
                runtime.displayName
            ),
            message: String(
                format: GotooL10n.text(
                    "prefs.ai.runtime.confirmEndpointMessage",
                    defaultValue: "Your Local Server URL is currently set to %@. Replace it with %@ to use this %@ model?"
                ),
                current,
                target,
                runtime.displayName
            ),
            confirmTitle: GotooL10n.text("prefs.ai.runtime.confirmEndpointBtn", defaultValue: "Replace Endpoint"),
            cancelTitle: GotooL10n.text("prefs.common.cancel", defaultValue: "Cancel"),
            style: .warning
        )
    }

    private func switchSelectedLocalRuntime(to runtime: LocalModelRuntimeKind) {
        selectedLocalRuntime = runtime
        localRuntimeActionMessage = nil
        localRuntimeActionIsError = false
        discoveredLocalModels = localRuntimeStatuses[runtime]?.discoveredModels ?? []
        showPage(.ai, preserveScroll: true)
    }

    @objc private func useSelectedRuntimeDefaultEndpointClicked() {
        let runtime = activeLocalRuntime
        let defaultURL = runtime.defaultBaseURL
        AppState.shared.updateSettings { $0.ai.ollamaBaseURL = defaultURL }
        ollamaURLField?.stringValue = defaultURL
        localRuntimeActionIsError = false
        let message = String(
            format: GotooL10n.text("prefs.ai.runtime.defaultEndpointApplied", defaultValue: "Local Server URL set to %@"),
            defaultURL
        )
        localRuntimeActionMessage = message
        announcementService.announce(message, priority: .medium, channel: .aiActivity, element: window)
        probeEnginesAsync()
        showPage(.ai, preserveScroll: true)
    }

    @objc private func activatePendingPulledModelClicked() {
        guard let pending = pendingPulledModelToActivate else { return }
        switch resolveEndpointForRuntimeAction(runtime: .ollama, targetEndpoint: pending.baseURL) {
        case .keepCurrent(let endpoint), .useTargetWithoutConfirmation(let endpoint):
            pendingPulledModelToActivate = nil
            applySelectedLocalModel(modelID: pending.modelTag, endpoint: endpoint)
        case .confirmOverwrite(let current, let target):
            Task { @MainActor [weak self] in
                guard let self else { return }
                let confirmed = await self.confirmEndpointOverwrite(runtime: .ollama, current: current, target: target)
                guard confirmed else { return }
                self.pendingPulledModelToActivate = nil
                self.applySelectedLocalModel(modelID: pending.modelTag, endpoint: target)
            }
        }
    }

    private func applySelectedLocalModel(modelID: String, endpoint: String) {
        AppState.shared.updateSettings { s in
            s.ai.ollamaBaseURL = endpoint
            s.ai.ollamaModel = modelID
        }
        localRuntimeActionIsError = false
        let selectedMessage = String(
            format: GotooL10n.text("prefs.ai.models.selectedMsg", defaultValue: "Active local model set to %@"),
            modelID
        )
        localRuntimeActionMessage = selectedMessage
        announcementService.announce(selectedMessage, priority: .medium, channel: .aiActivity, element: window)
        probeEnginesAsync()
        showPage(.ai, preserveScroll: true)
    }

    private func openExternalURL(_ url: URL) {
        if let handler = openURLHandlerForTesting {
            handler(url)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    public func detectLocalRuntimesAsync(force: Bool = false) {
        if shouldSkipAutomaticLiveProbes && localRuntimeDetectorForTesting == nil && !force {
            return
        }
        if !force && isDetectingLocalRuntimes {
            return
        }
        localRuntimeDetectGeneration &+= 1
        let gen = localRuntimeDetectGeneration
        isDetectingLocalRuntimes = true
        let activeEndpoint = AppState.shared.settings.ai.ollamaBaseURL
        let detectorOverride = localRuntimeDetectorForTesting

        Task { @MainActor [weak self] in
            let detected: [LocalModelRuntimeKind: LocalRuntimeStatus]
            if let detectorOverride {
                detected = await detectorOverride()
            } else {
                detected = await LocalRuntimeDetector.detectAll(activeEndpointURL: activeEndpoint)
            }
            guard let self, self.localRuntimeDetectGeneration == gen else { return }
            self.isDetectingLocalRuntimes = false
            let wasInitial = !self.hasCompletedInitialLocalRuntimeDetect
            let previousActiveStatus = self.localRuntimeStatuses[self.activeLocalRuntime]
            let changed = (detected != self.localRuntimeStatuses)
            self.hasCompletedInitialLocalRuntimeDetect = true
            self.localRuntimeStatuses = detected
            let activeStatus = detected[self.activeLocalRuntime]
            if let activeStatus, activeStatus.installState == .running {
                self.discoveredLocalModels = activeStatus.discoveredModels
            }
            if self.selectedPage == .ai && (force || wasInitial || changed) {
                self.refreshAIPageOrDeferIfEditing()
            }
            let activeStatusChanged = (activeStatus != previousActiveStatus)
            if self.selectedPage == .ai, let activeStatus, force || (!wasInitial && activeStatusChanged) {
                self.announceLocalRuntimeStatus(activeStatus)
            }
        }
    }

    @objc private func recheckLocalRuntimesClicked() {
        localRuntimeActionMessage = nil
        localRuntimeActionIsError = false
        detectLocalRuntimesAsync(force: true)
    }

    @objc private func downloadLocalRuntimeClicked() {
        let runtime = activeLocalRuntime
        openExternalURL(runtime.officialDownloadURL)
        localRuntimeActionIsError = false
        let message = String(
            format: GotooL10n.text("prefs.ai.runtime.openedDownload", defaultValue: "Opened %@ download page"),
            runtime.displayName
        )
        localRuntimeActionMessage = message
        announcementService.announce(message, priority: .medium, channel: .aiActivity, element: window)
        showPage(.ai, preserveScroll: true)
    }

    @objc private func copyLocalRuntimeInstallCommandClicked() {
        let runtime = activeLocalRuntime
        let hasBrew = localRuntimeStatuses[runtime]?.hasHomebrew ?? false
        let cmd = runtime.installCommand(hasHomebrew: hasBrew)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        localRuntimeActionIsError = false
        localRuntimeActionMessage = GotooL10n.text("prefs.ai.runtime.copiedInstall", defaultValue: "Install command copied to clipboard")
        presentStatus(localRuntimeActionMessage ?? "", severity: .info)
        showPage(.ai, preserveScroll: true)
    }

    @objc private func startLocalRuntimeClicked() {
        let runtime = activeLocalRuntime
        let status =
            localRuntimeStatuses[runtime]
            ?? LocalRuntimeStatus(runtime: runtime, installState: .notInstalled, endpointURL: runtime.defaultBaseURL)
        launchLocalRuntime(status, preferredModel: AppState.shared.settings.ai.ollamaModel)
    }

    @objc private func stopLocalRuntimeClicked() {
        let runtime = activeLocalRuntime
        LocalRuntimeActionService.shared.stopManagedRuntime(runtime)
        localRuntimeActionIsError = false
        let message = String(
            format: GotooL10n.text("prefs.ai.runtime.stoppedMsg", defaultValue: "Stopped managed %@ runtime"),
            runtime.displayName
        )
        localRuntimeActionMessage = message
        announcementService.announce(message, priority: .medium, channel: .aiActivity, element: window)
        detectLocalRuntimesAsync(force: true)
    }

    private func launchLocalRuntime(_ status: LocalRuntimeStatus, preferredModel: String?) {
        guard !isLaunchingLocalRuntime else { return }
        isLaunchingLocalRuntime = true
        localRuntimeActionMessage = nil
        localRuntimeActionIsError = false
        let launcherOverride = localRuntimeLauncherForTesting
        refreshAIPageOrDeferIfEditing()

        Task { @MainActor [weak self] in
            let result: Result<String, Error>
            if let launcherOverride {
                result = await launcherOverride(status, preferredModel)
            } else {
                result = await LocalRuntimeActionService.shared.launchRuntime(status, preferredModel: preferredModel)
            }
            guard let self else { return }
            self.isLaunchingLocalRuntime = false
            switch result {
            case .success(let msg):
                self.localRuntimeActionIsError = false
                self.localRuntimeActionMessage = msg
                self.presentStatus(msg, severity: .success)
            case .failure(let err):
                self.localRuntimeActionIsError = true
                self.localRuntimeActionMessage = err.localizedDescription
                self.presentStatus(err.localizedDescription, severity: .error)
            }
            self.detectLocalRuntimesAsync(force: true)
        }
    }

    @objc private func recommendedModelActionClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
            raw.hasPrefix("localmodel.action:")
        else { return }
        let entryID = String(raw.dropFirst("localmodel.action:".count))
        guard let entry = LocalModelCatalog.entries.first(where: { $0.id == entryID }) else { return }
        performRecommendedModelAction(for: entry)
    }

    public func performRecommendedModelAction(for entry: LocalModelCatalogEntry) {
        let runtime = activeLocalRuntime
        let status =
            localRuntimeStatuses[runtime]
            ?? LocalRuntimeStatus(runtime: runtime, installState: .notInstalled, endpointURL: runtime.defaultBaseURL)
        let modelID = entry.modelIdentifier(for: runtime)

        if pullingModelID == entry.id {
            ollamaPullTask?.cancel()
            ollamaPullTask = nil
            pullingModelID = nil
            pullProgressText = nil
            pullProgressFraction = nil
            lastPullAccessibilityPercent = nil
            lastAnnouncedPullMilestoneBucket = nil
            lastAnnouncedPullPhase = nil
            localRuntimeActionIsError = false
            let cancelMessage = GotooL10n.text("prefs.ai.models.pullCancelled", defaultValue: "Model download cancelled")
            localRuntimeActionMessage = cancelMessage
            announcementService.announce(cancelMessage, priority: .medium, channel: .aiActivity, element: window)
            showPage(.ai, preserveScroll: true)
            return
        }

        let isInstalled = OpenAICompatibleProvider.isModelInstalled(modelID, in: discoveredLocalModels)
        if isInstalled {
            switch resolveEndpointForRuntimeAction(runtime: runtime, targetEndpoint: status.endpointURL) {
            case .keepCurrent(let endpoint), .useTargetWithoutConfirmation(let endpoint):
                if pendingPulledModelToActivate?.entryID == entry.id {
                    pendingPulledModelToActivate = nil
                }
                applySelectedLocalModel(modelID: modelID, endpoint: endpoint)
            case .confirmOverwrite(let current, let target):
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let confirmed = await self.confirmEndpointOverwrite(runtime: runtime, current: current, target: target)
                    guard confirmed else { return }
                    if self.pendingPulledModelToActivate?.entryID == entry.id {
                        self.pendingPulledModelToActivate = nil
                    }
                    self.applySelectedLocalModel(modelID: modelID, endpoint: target)
                }
            }
            return
        }

        if runtime == .ollama && status.installState == .running {
            switch resolveEndpointForRuntimeAction(runtime: runtime, targetEndpoint: status.endpointURL) {
            case .keepCurrent(let endpoint), .useTargetWithoutConfirmation(let endpoint):
                startOllamaPull(entry: entry, baseURL: endpoint)
            case .confirmOverwrite(let current, let target):
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let confirmed = await self.confirmEndpointOverwrite(runtime: runtime, current: current, target: target)
                    guard confirmed else { return }
                    AppState.shared.updateSettings { $0.ai.ollamaBaseURL = target }
                    self.startOllamaPull(entry: entry, baseURL: target)
                }
            }
            return
        }

        if runtime == .mlx && status.installState != .notInstalled {
            switch resolveEndpointForRuntimeAction(runtime: runtime, targetEndpoint: status.endpointURL) {
            case .keepCurrent(let endpoint), .useTargetWithoutConfirmation(let endpoint):
                AppState.shared.updateSettings { s in
                    s.ai.ollamaBaseURL = endpoint
                    s.ai.ollamaModel = modelID
                }
                launchLocalRuntime(status, preferredModel: modelID)
            case .confirmOverwrite(let current, let target):
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let confirmed = await self.confirmEndpointOverwrite(runtime: runtime, current: current, target: target)
                    guard confirmed else { return }
                    AppState.shared.updateSettings { s in
                        s.ai.ollamaBaseURL = target
                        s.ai.ollamaModel = modelID
                    }
                    self.launchLocalRuntime(status, preferredModel: modelID)
                }
            }
            return
        }

        let cmd = entry.pullCommand(for: runtime)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        localRuntimeActionIsError = false
        localRuntimeActionMessage = String(
            format: GotooL10n.text("prefs.ai.models.copiedPullCmd", defaultValue: "Copied command: %@"),
            cmd
        )
        presentStatus(localRuntimeActionMessage ?? "", severity: .info)
        showPage(.ai, preserveScroll: true)
    }

    private func startOllamaPull(entry: LocalModelCatalogEntry, baseURL: String) {
        ollamaPullTask?.cancel()
        let startStatus = GotooL10n.text("prefs.ai.models.pulling", defaultValue: "Downloading…")
        let modelAtPullStart = AppState.shared.settings.ai.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines)
        pullingModelID = entry.id
        pullProgressText = startStatus
        pullProgressFraction = nil
        lastPullAccessibilityPercent = nil
        lastAnnouncedPullMilestoneBucket = 0
        lastAnnouncedPullPhase = startStatus
        localRuntimeActionMessage = nil
        localRuntimeActionIsError = false
        pendingPulledModelToActivate = nil
        announcementService.announce(
            "\(entry.displayName) · \(startStatus)",
            priority: .medium,
            channel: .aiActivity,
            element: window
        )
        showPage(.ai, preserveScroll: true)

        let tag = entry.ollamaTag
        let pullRunner = ollamaPullRunnerForTesting
        lastPullProgressUIUpdate = Date.distantPast
        ollamaPullTask = Task { @MainActor [weak self] in
            let progressHandler: @Sendable (OllamaPullProgress) -> Void = { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.pullingModelID == entry.id else { return }
                    let now = self.announcementService.now()
                    if !progress.isComplete && now.timeIntervalSince(self.lastPullProgressUIUpdate) < 0.12 {
                        return
                    }
                    self.lastPullProgressUIUpdate = now
                    self.updateActivePullProgressInPlace(entry: entry, progress: progress)
                }
            }

            do {
                if let pullRunner {
                    try await pullRunner(tag, baseURL, progressHandler)
                } else {
                    try await OllamaModelPullService.pullModel(tag: tag, baseURL: baseURL, onProgress: progressHandler)
                }
                guard let self, self.pullingModelID == entry.id else { return }
                self.ollamaPullTask = nil
                self.pullingModelID = nil
                self.pullProgressText = nil
                self.pullProgressFraction = nil
                self.lastPullAccessibilityPercent = nil
                self.lastAnnouncedPullMilestoneBucket = nil
                self.lastAnnouncedPullPhase = nil
                if !OpenAICompatibleProvider.isModelInstalled(tag, in: self.discoveredLocalModels) {
                    self.discoveredLocalModels.append(tag)
                }
                let currentModel = AppState.shared.settings.ai.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines)
                let userChangedModelDuringPull = !currentModel.isEmpty && currentModel != modelAtPullStart
                let endpointResolution = self.resolveEndpointForRuntimeAction(runtime: .ollama, targetEndpoint: baseURL)

                switch endpointResolution {
                case .keepCurrent(let effectiveEndpoint), .useTargetWithoutConfirmation(let effectiveEndpoint):
                    if userChangedModelDuringPull {
                        self.pendingPulledModelToActivate = PendingPulledModelActivation(
                            entryID: entry.id,
                            modelTag: tag,
                            baseURL: effectiveEndpoint
                        )
                        self.localRuntimeActionIsError = false
                        self.localRuntimeActionMessage = String(
                            format: GotooL10n.text(
                                "prefs.ai.models.pullReadyToActivate",
                                defaultValue: "Downloaded %@. Your active model was kept."
                            ),
                            tag
                        )
                        self.presentStatus(self.localRuntimeActionMessage ?? "", severity: .success)
                    } else {
                        self.pendingPulledModelToActivate = nil
                        AppState.shared.updateSettings { s in
                            s.ai.ollamaBaseURL = effectiveEndpoint
                            s.ai.ollamaModel = tag
                        }
                        self.localRuntimeActionIsError = false
                        self.localRuntimeActionMessage = String(
                            format: GotooL10n.text("prefs.ai.models.pullSucceeded", defaultValue: "Downloaded and activated %@"),
                            tag
                        )
                        self.presentStatus(self.localRuntimeActionMessage ?? "", severity: .success)
                    }
                case .confirmOverwrite:
                    self.pendingPulledModelToActivate = PendingPulledModelActivation(
                        entryID: entry.id,
                        modelTag: tag,
                        baseURL: baseURL
                    )
                    self.localRuntimeActionIsError = false
                    self.localRuntimeActionMessage = String(
                        format: GotooL10n.text(
                            "prefs.ai.models.pullReadyToActivate",
                            defaultValue: "Downloaded %@. Your active model was kept."
                        ),
                        tag
                    )
                    self.presentStatus(self.localRuntimeActionMessage ?? "", severity: .success)
                }
                self.probeEnginesAsync()
                self.detectLocalRuntimesAsync(force: true)
                self.refreshAIPageOrDeferIfEditing()
            } catch {
                guard let self, self.pullingModelID == entry.id else { return }
                self.ollamaPullTask = nil
                self.pullingModelID = nil
                self.pullProgressText = nil
                self.pullProgressFraction = nil
                self.lastPullAccessibilityPercent = nil
                self.lastAnnouncedPullMilestoneBucket = nil
                self.lastAnnouncedPullPhase = nil
                if case OllamaPullError.cancelled = error {
                    self.localRuntimeActionIsError = false
                    self.localRuntimeActionMessage = error.localizedDescription
                    self.announcementService.announce(
                        error.localizedDescription,
                        priority: .medium,
                        channel: .aiActivity,
                        element: self.window
                    )
                } else {
                    self.localRuntimeActionIsError = true
                    self.localRuntimeActionMessage = error.localizedDescription
                    self.presentStatus(error.localizedDescription, severity: .error)
                }
                self.refreshAIPageOrDeferIfEditing()
            }
        }
    }

    private func announceLocalRuntimeStatus(_ status: LocalRuntimeStatus) {
        let message: String
        switch status.installState {
        case .running:
            message = String(
                format: GotooL10n.text("prefs.ai.runtime.runningTitle", defaultValue: "%@ Runtime Running"),
                status.runtime.displayName
            )
        case .installedStopped:
            message = String(
                format: GotooL10n.text("prefs.ai.runtime.installedTitle", defaultValue: "%@ Runtime Installed"),
                status.runtime.displayName
            )
        case .notInstalled:
            message = String(
                format: GotooL10n.text("prefs.ai.runtime.missingTitle", defaultValue: "%@ Runtime Not Installed"),
                status.runtime.displayName
            )
        }
        announcementService.announce(message, priority: .medium, channel: .aiActivity, element: window)
    }

    private func updateActivePullProgressInPlace(
        entry: LocalModelCatalogEntry,
        progress: OllamaPullProgress
    ) {
        let fallbackStatus = GotooL10n.text("prefs.ai.models.pulling", defaultValue: "Downloading…")
        let rawStatus = progress.status.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseStatus = rawStatus.isEmpty ? fallbackStatus : rawStatus

        let newPercent: Int?
        if let frac = progress.fraction {
            let clamped = max(0.0, min(1.0, frac))
            let pct = Int(round(clamped * 100))
            pullProgressFraction = clamped
            pullProgressText = "\(baseStatus) · \(pct)%"
            newPercent = pct
        } else {
            pullProgressFraction = nil
            pullProgressText = baseStatus
            newPercent = nil
        }

        let labelText = pullProgressText ?? fallbackStatus
        if selectedPage == .ai {
            if let track = activePullProgressTrack,
                let fill = activePullProgressFill,
                let label = activePullProgressLabel,
                activePullProgressEntryID == entry.id,
                track.superview != nil,
                label.superview != nil
            {
                let visualFraction = CGFloat(max(0.05, min(1.0, pullProgressFraction ?? 0.12)))
                let trackWidth = track.bounds.width
                fill.frame = NSRect(x: 0, y: 0, width: max(8, trackWidth * visualFraction), height: track.bounds.height)
                label.stringValue = labelText

                track.setAccessibilityValue(newPercent)
                track.setAccessibilityValueDescription(labelText)
                if newPercent != lastPullAccessibilityPercent {
                    lastPullAccessibilityPercent = newPercent
                    NSAccessibility.post(element: track, notification: .valueChanged)
                }
            } else {
                lastPullAccessibilityPercent = newPercent
                showPage(.ai, preserveScroll: true)
            }
        }

        announcePullProgressIfNeeded(
            entry: entry,
            baseStatus: baseStatus,
            percent: newPercent,
            isComplete: progress.isComplete
        )
    }

    private func announcePullProgressIfNeeded(
        entry: LocalModelCatalogEntry,
        baseStatus: String,
        percent: Int?,
        isComplete: Bool
    ) {
        guard !isComplete else { return }
        if let percent {
            let bucket = (percent / 25) * 25
            if bucket >= 25 && bucket != lastAnnouncedPullMilestoneBucket {
                lastAnnouncedPullMilestoneBucket = bucket
                lastAnnouncedPullPhase = baseStatus
                announcementService.announce(
                    "\(entry.displayName) · \(baseStatus) · \(bucket)%",
                    priority: .medium,
                    channel: .aiActivity,
                    element: window
                )
                return
            }
        }
        if baseStatus != lastAnnouncedPullPhase {
            lastAnnouncedPullPhase = baseStatus
            let message: String
            if let percent {
                message = "\(entry.displayName) · \(baseStatus) · \(percent)%"
            } else {
                message = "\(entry.displayName) · \(baseStatus)"
            }
            announcementService.announce(
                message,
                priority: .medium,
                channel: .aiActivity,
                element: window
            )
        }
    }

    @objc private func discoverLocalModelsClicked() {
        discoverModels(isCloud: false)
    }

    @objc private func discoverCloudModelsClicked() {
        discoverModels(isCloud: true)
    }

    public func discoverModels(isCloud: Bool) {
        commitAIServerFields(validateOnEndEditing: true)
        let aiSettings = AppState.shared.settings.ai
        let theme = AppState.shared.resolvedTheme

        if isCloud {
            let allowCloud = aiSettings.privacyMode == .hybridOptIn || aiSettings.hasAllowCloudPathRules
            guard allowCloud else {
                let msg = GotooL10n.text(
                    "prefs.ai.error.localOnlyLoopback",
                    defaultValue: "Local-only mode allows loopback addresses only (localhost / 127.0.0.1 / ::1); previous setting kept")
                cloudDiscoveryStatusLabel?.stringValue = msg
                cloudDiscoveryStatusLabel?.textColor = theme.danger
                presentStatus(msg, severity: .error)
                return
            }
            let baseURL = (cloudURLField?.stringValue ?? aiSettings.cloudBaseURL).trimmingCharacters(in: .whitespacesAndNewlines)
            let apiKey = KeychainHelper.loadPassword(account: "gotoo-ai-cloud-key")
            cloudDiscoveryGeneration &+= 1
            let gen = cloudDiscoveryGeneration
            discoverCloudModelsBtn?.isEnabled = false
            cloudDiscoveryStatusLabel?.stringValue = GotooL10n.text("prefs.ai.discoveringModels", defaultValue: "Discovering models…")
            cloudDiscoveryStatusLabel?.textColor = theme.inkSecondary
            let discoveryOverride = modelDiscoveryRunnerForTesting
            Task { @MainActor [weak self] in
                let result: OpenAICompatibleProvider.ModelDiscoveryResult
                if let discoveryOverride {
                    result = await discoveryOverride(true, baseURL, apiKey)
                } else {
                    let provider = OpenAICompatibleProvider(
                        providerID: "cloud-byok",
                        displayName: "Cloud BYOK",
                        isCloud: true,
                        baseURL: baseURL,
                        modelName: aiSettings.cloudModel,
                        apiKey: apiKey
                    )
                    result = await provider.discoverModels()
                }
                guard let self, self.cloudDiscoveryGeneration == gen else { return }
                self.discoverCloudModelsBtn?.isEnabled = true
                if result.isSuccess {
                    self.discoveredCloudModels = result.models
                    if let first = result.models.first,
                        AppState.shared.settings.ai.cloudModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    {
                        AppState.shared.updateSettings { $0.ai.cloudModel = first }
                    }
                    self.refreshAIPageOrDeferIfEditing()
                } else {
                    self.cloudDiscoveryStatusLabel?.stringValue = result.errorMessage ?? ""
                    self.cloudDiscoveryStatusLabel?.textColor = AppState.shared.resolvedTheme.danger
                }
            }
        } else {
            let baseURL = (ollamaURLField?.stringValue ?? aiSettings.ollamaBaseURL).trimmingCharacters(in: .whitespacesAndNewlines)
            let isLoopback = PrivacyGuard.isLoopbackEndpoint(baseURL)
            if aiSettings.privacyMode == .strictLocal && !isLoopback {
                let msg = GotooL10n.text(
                    "prefs.ai.error.localOnlyLoopback",
                    defaultValue: "Local-only mode allows loopback addresses only (localhost / 127.0.0.1 / ::1); previous setting kept")
                localDiscoveryStatusLabel?.stringValue = msg
                localDiscoveryStatusLabel?.textColor = theme.danger
                presentStatus(msg, severity: .error)
                return
            }
            localDiscoveryGeneration &+= 1
            let gen = localDiscoveryGeneration
            discoverLocalModelsBtn?.isEnabled = false
            localDiscoveryStatusLabel?.stringValue = GotooL10n.text("prefs.ai.discoveringModels", defaultValue: "Discovering models…")
            localDiscoveryStatusLabel?.textColor = theme.inkSecondary
            let discoveryOverride = modelDiscoveryRunnerForTesting
            Task { @MainActor [weak self] in
                let result: OpenAICompatibleProvider.ModelDiscoveryResult
                if let discoveryOverride {
                    result = await discoveryOverride(false, baseURL, nil)
                } else {
                    let provider = OpenAICompatibleProvider(
                        providerID: "local-openai",
                        displayName: "Local Model",
                        isCloud: !isLoopback,
                        baseURL: baseURL,
                        modelName: aiSettings.ollamaModel,
                        apiKey: nil
                    )
                    result = await provider.discoverModels()
                }
                guard let self, self.localDiscoveryGeneration == gen else { return }
                self.discoverLocalModelsBtn?.isEnabled = true
                if result.isSuccess {
                    self.discoveredLocalModels = result.models
                    if let first = result.models.first,
                        AppState.shared.settings.ai.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    {
                        AppState.shared.updateSettings { $0.ai.ollamaModel = first }
                    }
                    self.refreshAIPageOrDeferIfEditing()
                } else {
                    self.localDiscoveryStatusLabel?.stringValue = result.errorMessage ?? ""
                    self.localDiscoveryStatusLabel?.textColor = AppState.shared.resolvedTheme.danger
                }
            }
        }
    }

    @objc private func addIndexedRootClicked() {
        let panel = NSOpenPanel()
        panel.title = GotooL10n.text("prefs.panel.addIndexedRootTitle", defaultValue: "Choose Folder to Index & Allow for MCP")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let urls = await WindowSheetCoordinator.presentOpenPanel(panel, in: self.window), !urls.isEmpty else {
                return
            }
            for url in urls {
                self.addIndexedRootURL(url)
            }
        }
    }

    public func addIndexedRootURL(_ url: URL) {
        let stdURL = url.standardizedFileURL
        var added = false
        AppState.shared.updateSettings { s in
            added = s.ai.addIndexedRoot(stdURL.path)
        }
        if added {
            AppState.shared.aiCoordinator.scheduleBackgroundIndex(for: stdURL, settings: AppState.shared.settings.ai)
        }
        if selectedPage == .ai {
            showPage(.ai, preserveScroll: true)
        }
    }

    @objc private func removeIndexedRootClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, raw.hasPrefix("indexedrootremove:") else { return }
        let targetPath = String(raw.dropFirst("indexedrootremove:".count))
        removeIndexedRootPath(targetPath)
    }

    public func removeIndexedRootPath(_ path: String) {
        let currentRoots = AppState.shared.settings.ai.indexedRoots
        if currentRoots.count <= 1 {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let confirmed = await WindowSheetCoordinator.confirm(
                    in: self.window,
                    title: GotooL10n.text("prefs.ai.indexedRoots.removeLastTitle", defaultValue: "Remove Last Indexed Root?"),
                    message: GotooL10n.text(
                        "prefs.ai.indexedRoots.removeLastMessage",
                        defaultValue: """
                            Removing the last indexed root leaves indexedRoots empty. \
                            Gotoo MCP will reject file plan proposals until a folder is added.
                            """
                    ),
                    confirmTitle: GotooL10n.text("prefs.common.remove", defaultValue: "Remove"),
                    cancelTitle: GotooL10n.text("prefs.common.cancel", defaultValue: "Cancel"),
                    style: .warning,
                    isDestructive: true
                )
                guard confirmed else { return }
                AppState.shared.updateSettings { $0.ai.removeIndexedRoot(path) }
                if self.selectedPage == .ai {
                    self.showPage(.ai, preserveScroll: true)
                }
            }
            return
        }
        AppState.shared.updateSettings { $0.ai.removeIndexedRoot(path) }
        if selectedPage == .ai {
            showPage(.ai, preserveScroll: true)
        }
    }

    @objc private func resetIndexedRootsClicked() {
        AppState.shared.updateSettings { $0.ai.resetIndexedRootsToDefaults() }
        if selectedPage == .ai {
            showPage(.ai, preserveScroll: true)
        }
    }

    @objc private func openGotooIgnoreClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, raw.hasPrefix("indexedrootignore:") else { return }
        let rootPath = String(raw.dropFirst("indexedrootignore:".count))
        openGotooIgnore(forRootPath: rootPath)
    }

    public func openGotooIgnore(forRootPath path: String) {
        let dirURL = URL(fileURLWithPath: path, isDirectory: true)
        do {
            let ignoreURL = try PrivacyGuard.ensureGotooIgnoreFile(in: dirURL)
            if let handler = openURLHandlerForTesting {
                handler(ignoreURL)
            } else {
                NSWorkspace.shared.open(ignoreURL)
            }
        } catch {
            presentStatus(
                String(
                    format: GotooL10n.text("prefs.ai.indexedRoots.ignoreOpenFailed", defaultValue: "Failed to create or open .gotooignore: %@"),
                    error.localizedDescription
                ),
                severity: .error
            )
        }
    }

    @objc private func shortcutPillClicked(_ sender: NSButton) {
        guard let desc = filteredShortcuts[safe: sender.tag] else { return }
        if recordingAction == desc.action {
            stopShortcutRecording()
            shortcutsTable.reloadData()
            return
        }
        stopShortcutRecording()
        pendingConflict = nil
        recordingAction = desc.action
        shortcutsTable.reloadData()

        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let action = self.recordingAction else { return event }
            if event.keyCode == 53 {  // Esc 取消录制
                self.stopShortcutRecording()
                self.shortcutsTable.reloadData()
                return nil
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 51 && flags.isEmpty {  // 裸退格键恢复默认
                self.stopShortcutRecording()
                AppState.shared.setShortcut(nil, for: action)
                self.showPage(.shortcuts)
                return nil
            }
            guard let binding = KeyBinding.from(event: event) else {
                NSSound.beep()
                return nil
            }
            self.stopShortcutRecording()
            let preset = AppState.shared.settings.shortcutPreset
            let custom = AppState.shared.settings.customShortcuts
            if let conflictID = ShortcutRegistry.findConflict(for: binding, excluding: action, preset: preset, custom: custom) {
                let conflictTitle = ShortcutRegistry.descriptor(for: conflictID).title
                let targetTitle = ShortcutRegistry.descriptor(for: action).title
                self.pendingConflict = (action, conflictID, binding)
                let conflictText = String(
                    format: GotooL10n.text("prefs.shortcuts.conflictMessage", defaultValue: "%@ is already assigned to \"%@\". Replace with \"%@\"?"),
                    binding.displayString, conflictTitle, targetTitle)
                self.conflictLabel.stringValue = conflictText
                self.showPage(.shortcuts)
                self.conflictLabel.stringValue = conflictText
            } else {
                AppState.shared.setShortcut(binding, for: action)
                self.shortcutsTable.reloadData()
            }
            return nil
        }
    }

    @objc private func confirmConflictOverride() {
        guard let pending = pendingConflict else { return }
        pendingConflict = nil
        AppState.shared.setShortcut(pending.binding, for: pending.target, clearConflictingAction: pending.conflict)
        showPage(.shortcuts)
    }

    @objc private func cancelConflictOverride() {
        pendingConflict = nil
        showPage(.shortcuts)
    }

    @objc private func resetAllShortcutsClicked() {
        stopShortcutRecording()
        pendingConflict = nil
        AppState.shared.resetAllShortcuts()
        showPage(.shortcuts)
    }

    @objc private func sidebarTableRowClicked(_ sender: Any?) {
        let row = sidebarTable.clickedRow
        guard row >= 0, case .searchHit(let entry)? = sidebarRows[safe: row] else { return }
        refreshVisibleSearchHitSelection()
        showPage(entry.pageID, preserveScroll: false, scrollToSection: entry.sectionTitle)
    }

    private func refreshVisibleSearchHitSelection() {
        let selectedRow = sidebarTable.selectedRow
        for r in 0..<sidebarRows.count {
            if case .searchHit(let entry) = sidebarRows[r],
                let cell = sidebarTable.view(atColumn: 0, row: r, makeIfNecessary: false) as? PrefsSearchHitCell
            {
                cell.configure(entry: entry, selected: r == selectedRow)
            }
        }
    }
}

extension PreferencesWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === shortcutsTable ? shortcutDisplayRows.count : sidebarRows.count
    }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if tableView === shortcutsTable {
            guard let displayRow = shortcutDisplayRows[safe: row] else { return DesignTokens.scaledRowHeight(32) }
            switch displayRow {
            case .section: return DesignTokens.scaledRowHeight(26)
            case .item: return DesignTokens.scaledRowHeight(32)
            }
        }
        guard let item = sidebarRows[safe: row] else { return DesignTokens.scaledRowHeight(32) }
        switch item {
        case .page: return DesignTokens.scaledRowHeight(32)
        case .groupSpacer: return DesignTokens.scaledRowHeight(14)
        case .searchHit: return DesignTokens.scaledRowHeight(44)
        }
    }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if tableView === shortcutsTable {
            guard let displayRow = shortcutDisplayRows[safe: row] else { return false }
            if case .section = displayRow { return false }
            return true
        }
        guard let item = sidebarRows[safe: row] else { return false }
        if case .groupSpacer = item {
            return false
        }
        return true
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === shortcutsTable {
            guard let displayRow = shortcutDisplayRows[safe: row] else { return nil }
            switch displayRow {
            case .section(let title):
                let cell = Reuse.cell(tableView, ShortcutSectionHeaderCell.self)
                cell.configure(title: title, isFirstSection: row == 0)
                return cell
            case .item(let desc, let filteredIndex):
                let cell = Reuse.cell(tableView, ShortcutRowCell.self)
                let preset = AppState.shared.settings.shortcutPreset
                let custom = AppState.shared.settings.customShortcuts
                let binding = ShortcutRegistry.effectiveBinding(for: desc.action, preset: preset, custom: custom)
                let showDivider: Bool
                if case .item? = shortcutDisplayRows[safe: row + 1] {
                    showDivider = true
                } else {
                    showDivider = false
                }
                cell.configure(
                    descriptor: desc,
                    binding: binding,
                    isRecording: recordingAction == desc.action,
                    isCustomized: ShortcutRegistry.isCustomized(desc.action, preset: preset, custom: custom),
                    showDivider: showDivider,
                    rowIndex: filteredIndex,
                    target: self,
                    action: #selector(shortcutPillClicked(_:))
                )
                return cell
            }
        }
        guard let item = sidebarRows[safe: row] else { return nil }
        switch item {
        case .page(let pageID):
            let cell = Reuse.cell(tableView, PrefsSidebarCell.self)
            cell.configure(descriptor: pageID.descriptor, selected: pageID == selectedPage)
            return cell
        case .searchHit(let entry):
            let cell = Reuse.cell(tableView, PrefsSearchHitCell.self)
            cell.configure(entry: entry, selected: row == sidebarTable.selectedRow)
            return cell
        case .groupSpacer:
            return NSTableCellView(frame: .zero)
        }
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if tableView === sidebarTable {
            if case .groupSpacer? = sidebarRows[safe: row] {
                return NSTableRowView(frame: .zero)
            }
            return Reuse.row(tableView, PrefsSidebarRowView.self)
        }
        if tableView === shortcutsTable {
            let rowView = Reuse.row(tableView, GotooAccessibleTableRowView.self)
            rowView.drawsSelectionBackground = true
            return rowView
        }
        return nil
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSuppressingSidebarSelection,
            (notification.object as? NSTableView) === sidebarTable
        else { return }
        let row = sidebarTable.selectedRow
        guard let item = sidebarRows[safe: row] else { return }
        switch item {
        case .page(let pageID):
            if pageID != selectedPage {
                showPage(pageID)
            }
        case .searchHit(let entry):
            refreshVisibleSearchHitSelection()
            showPage(entry.pageID, preserveScroll: false, scrollToSection: entry.sectionTitle)
        case .groupSpacer:
            break
        }
    }
}

// MARK: - 辅助子视图

@MainActor
private final class PreferencesPanelWindow: NSWindow {
    var onCommandF: (() -> Void)?
    var onKeyDownIntercept: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == [.command], event.charactersIgnoringModifiers?.lowercased() == "f" {
            onCommandF?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDownIntercept?(event) == true {
            return
        }
        super.sendEvent(event)
    }
}

private final class FlippedSettingsGroupBoxView: NSView {
    var backgroundColor: NSColor = .clear { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 8 { didSet { needsDisplay = true } }
    var borderColor: NSColor = .clear { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = 0 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        if backgroundColor.alphaComponent > 0 {
            backgroundColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
        if borderWidth > 0 && borderColor.alphaComponent > 0 {
            let inset = borderWidth / 2
            let rect = bounds.insetBy(dx: inset, dy: inset)
            let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
            path.lineWidth = borderWidth
            borderColor.setStroke()
            path.stroke()
        }
    }
}

/// 5 主题微缩配色预览按钮（绘制侧栏 + 浮动内容卡 + 强调色点）。
@MainActor
internal final class ThemeSwatchButton: GotooFocusableView {
    private let preset: ThemePreset
    private let appearanceMode: AppearanceMode
    private let isSelectedSwatch: Bool
    private let onPick: (ThemePreset) -> Void
    private var isHovered = false

    init(preset: ThemePreset, appearanceMode: AppearanceMode, isSelected: Bool, onPick: @escaping (ThemePreset) -> Void) {
        self.preset = preset
        self.appearanceMode = appearanceMode
        self.isSelectedSwatch = isSelected
        self.onPick = onPick
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var focusRingCornerRadius: CGFloat { 8 }
    override var focusRingRect: NSRect { bounds.insetBy(dx: 1, dy: 1) }

    override func handleKeyboardPrimaryAction() -> Bool {
        onPick(preset)
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        onPick(preset)
    }

    override func draw(_ dirtyRect: NSRect) {
        let activeTheme = AppState.shared.resolvedTheme
        let previewTheme = ResolvedTheme.resolve(preset: preset, appearanceMode: appearanceMode)

        let cardRect = bounds.insetBy(dx: 1, dy: 1)
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: DesignTokens.radiusPanel, yRadius: DesignTokens.radiusPanel)
        previewTheme.windowBackground.setFill()
        cardPath.fill()

        // 迷你界面构图（侧栏高亮项 + 主视图画布 + 选中行预览 + 强调色标识条）
        let inner = NSRect(x: cardRect.minX + 6, y: cardRect.minY + 20, width: cardRect.width - 12, height: cardRect.height - 26)
        let sideRect = NSRect(x: inner.minX, y: inner.minY, width: floor(inner.width * 0.30), height: inner.height)
        previewTheme.sidebarBackground.setFill()
        NSBezierPath(roundedRect: sideRect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro).fill()

        let sideSel = NSRect(x: sideRect.minX + 2.5, y: sideRect.maxY - 10, width: sideRect.width - 5, height: 5)
        previewTheme.sidebarSelected.setFill()
        NSBezierPath(roundedRect: sideSel, xRadius: sideSel.height / 2, yRadius: sideSel.height / 2).fill()

        let sideBar2 = NSRect(x: sideRect.minX + 3, y: sideRect.maxY - 17, width: sideRect.width - 8, height: 3)
        previewTheme.inkTertiary.withAlphaComponent(0.45).setFill()
        NSBezierPath(roundedRect: sideBar2, xRadius: sideBar2.height / 2, yRadius: sideBar2.height / 2).fill()

        let paneRect = NSRect(x: sideRect.maxX + 4, y: inner.minY, width: inner.maxX - sideRect.maxX - 4, height: inner.height)
        let panePath = NSBezierPath(roundedRect: paneRect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
        previewTheme.canvasBackground.setFill()
        panePath.fill()
        previewTheme.paneBorderOuter.setStroke()
        panePath.lineWidth = 0.75
        panePath.stroke()

        let accentPill = NSRect(x: paneRect.minX + 5, y: paneRect.maxY - 9, width: 14, height: 4.5)
        previewTheme.accent.setFill()
        NSBezierPath(roundedRect: accentPill, xRadius: accentPill.height / 2, yRadius: accentPill.height / 2).fill()

        let rowSel = NSRect(x: paneRect.minX + 4, y: paneRect.maxY - 19, width: paneRect.width - 8, height: 6)
        previewTheme.rowSelected.setFill()
        NSBezierPath(roundedRect: rowSel, xRadius: rowSel.height / 2, yRadius: rowSel.height / 2).fill()

        let row2 = NSRect(x: paneRect.minX + 4, y: paneRect.maxY - 28, width: (paneRect.width - 12) * 0.72, height: 4)
        previewTheme.inkSecondary.withAlphaComponent(0.28).setFill()
        NSBezierPath(roundedRect: row2, xRadius: row2.height / 2, yRadius: row2.height / 2).fill()

        // 标题栏（画在底端 y: 4..18，居中排版）
        let titlePara = NSMutableParagraphStyle()
        titlePara.alignment = .center
        titlePara.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: isSelectedSwatch ? DesignTokens.fontMedium(10.5) : DesignTokens.fontSmall(10.5),
            .foregroundColor: isSelectedSwatch ? activeTheme.accent : previewTheme.inkPrimary,
            .paragraphStyle: titlePara,
        ]
        let labelStr = preset.localizedTitle as NSString
        labelStr.draw(
            with: NSRect(x: cardRect.minX + 4, y: cardRect.minY + 3, width: cardRect.width - 8, height: 14),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attrs
        )

        if isSelectedSwatch {
            activeTheme.accent.setStroke()
            cardPath.lineWidth = 1.75
            cardPath.stroke()
        } else {
            (isHovered ? activeTheme.strokeStrong : activeTheme.hairline).setStroke()
            cardPath.lineWidth = DesignTokens.strokeHairline
            cardPath.stroke()
        }

        drawKeyboardFocusRingIfNeeded()
    }

    // MARK: - NSAccessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityLabel() -> String? { preset.localizedTitle }
    override func accessibilityValue() -> Any? { isSelectedSwatch ? 1 : 0 }
    override func isAccessibilitySelected() -> Bool { isSelectedSwatch }
    override func accessibilityPerformPress() -> Bool {
        onPick(preset)
        return true
    }
}

@MainActor
private final class PrefsSidebarCell: NSTableCellView {
    private let iconView = GotooCenteredSymbolView(symbol: "gearshape", pointSize: 13.5, weight: .medium)
    private let titleLbl = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontBody(13), centerByInkContent: true)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(iconView)
        addSubview(titleLbl)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = NSRect(x: 16, y: 0, width: 22, height: h)
        titleLbl.frame = NSRect(x: 45, y: 0, width: max(60, bounds.width - 55), height: h)
    }

    func configure(descriptor: PreferencesPageDescriptor, selected: Bool) {
        let theme = AppState.shared.resolvedTheme
        iconView.symbolName = descriptor.symbolName
        iconView.pointSize = 13.5
        iconView.weight = selected ? .semibold : .medium
        iconView.tintColor = selected ? theme.accent : theme.inkSecondary
        iconView.accessibilityLabel = descriptor.title
        titleLbl.stringValue = descriptor.title
        titleLbl.font = selected ? DesignTokens.fontMedium(13) : DesignTokens.fontBody(13)
        titleLbl.textColor = theme.inkPrimary
    }
}

@MainActor
private final class PrefsSearchHitCell: NSTableCellView {
    private let iconView = GotooCenteredSymbolView(symbol: "gearshape", pointSize: 13.0, weight: .medium)
    private let titleLbl = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMedium(12), centerByInkContent: true)
    private let pathLbl = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(10.5), centerByInkContent: true)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.lineBreakMode = .byTruncatingTail
        pathLbl.lineBreakMode = .byTruncatingTail
        addSubview(iconView)
        addSubview(titleLbl)
        addSubview(pathLbl)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = NSRect(x: 16, y: 0, width: 22, height: h)
        let textX: CGFloat = 45
        let textW = max(60, bounds.width - textX - 12)
        let titleH = max(18, ceil(titleLbl.intrinsicContentSize.height))
        let pathH = max(16, ceil(pathLbl.intrinsicContentSize.height))
        let bottomY = max(1, round(((h - (titleH + pathH)) / 2) * 2) / 2)
        pathLbl.frame = NSRect(x: textX, y: bottomY, width: textW, height: pathH)
        titleLbl.frame = NSRect(x: textX, y: bottomY + pathH, width: textW, height: titleH)
    }

    func configure(entry: PreferenceSearchEntry, selected: Bool) {
        let theme = AppState.shared.resolvedTheme
        let desc = entry.pageID.descriptor
        iconView.symbolName = desc.symbolName
        iconView.pointSize = 13.0
        iconView.weight = selected ? .semibold : .medium
        iconView.tintColor = selected ? theme.accent : theme.inkSecondary
        iconView.accessibilityLabel = entry.itemTitle
        titleLbl.stringValue = entry.itemTitle
        titleLbl.textColor = theme.inkPrimary
        pathLbl.stringValue = "\(desc.title) › \(entry.sectionTitle)"
        pathLbl.textColor = theme.inkSecondary
    }
}

@MainActor
private final class ShortcutSectionHeaderCell: NSTableCellView {
    private let bgFill = BackgroundView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSection(11.5))
    private let bottomLine = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(bgFill)
        addSubview(titleLabel)
        addSubview(bottomLine)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        bgFill.frame = bounds
        titleLabel.frame = NSRect(x: 14, y: 1, width: max(60, w - 28), height: max(18, h - 2))
        bottomLine.frame = NSRect(x: 12, y: 0, width: max(40, w - 24), height: 0.5)
    }

    func configure(title: String, isFirstSection: Bool) {
        let theme = AppState.shared.resolvedTheme
        bgFill.backgroundColor =
            theme.isDark
            ? theme.inkPrimary.withAlphaComponent(0.06)
            : theme.windowBackground
        titleLabel.stringValue = title
        titleLabel.textColor = theme.inkSecondary
        bottomLine.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 0.95 : 0.65)
        bottomLine.isHidden = false
        _ = isFirstSection
        needsLayout = true
    }
}

@MainActor
private final class ShortcutRowCell: NSTableCellView {
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontBody(12.5))
    private let pillBtn = GotooPillButton(title: "", style: .neutral, isToggleable: true)
    private let dividerLine = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pillBtn.controlSize = .small
        pillBtn.font = DesignTokens.fontMonoDigits(11)
        pillBtn.horizontalPadding = 8
        for v: NSView in [titleLabel, pillBtn, dividerLine] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let pillSize = pillBtn.intrinsicContentSize
        let maxPillW = max(136, floor(w * 0.45))
        let pillW = min(maxPillW, max(38, ceil(pillSize.width) + 2))
        let pillH = min(h - 4, max(22, ceil(pillSize.height)))
        pillBtn.frame = NSRect(x: w - 12 - pillW, y: round(((h - pillH) / 2) * 2) / 2, width: pillW, height: pillH)
        titleLabel.frame = NSRect(x: 14, y: 0, width: max(80, pillBtn.frame.minX - 24), height: h)
        dividerLine.frame = NSRect(x: 14, y: 0, width: max(40, w - 28), height: 0.5)
    }

    func configure(
        descriptor: ShortcutDescriptor,
        binding: KeyBinding,
        isRecording: Bool,
        isCustomized: Bool,
        showDivider: Bool,
        rowIndex: Int,
        target: AnyObject?,
        action: Selector
    ) {
        let theme = AppState.shared.resolvedTheme
        titleLabel.stringValue = descriptor.title
        titleLabel.textColor = theme.inkPrimary
        dividerLine.isHidden = !showDivider
        dividerLine.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 0.8 : 0.48)

        if isRecording {
            pillBtn.style = .accent
            pillBtn.isToggledOn = false
            pillBtn.title = GotooL10n.text("prefs.shortcuts.pressKeys", defaultValue: "Press shortcut…")
        } else if binding.keyEquivalent.isEmpty {
            pillBtn.style = .neutral
            pillBtn.isToggledOn = false
            pillBtn.title = GotooL10n.text("prefs.shortcuts.clickToRecord", defaultValue: "Click to record")
        } else {
            pillBtn.style = .neutral
            pillBtn.isToggledOn = isCustomized
            pillBtn.title = binding.displayString
        }
        pillBtn.tag = rowIndex
        pillBtn.target = target
        pillBtn.action = action
        pillBtn.applyTheme()
        needsLayout = true
    }
}

@MainActor
private final class PrefsSidebarRowView: GotooAccessibleTableRowView {
    private var hovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingInset = NSSize(width: 10, height: 2)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        focusRingInset = NSSize(width: 10, height: 2)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovered = false
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func pillFillColor(for theme: ResolvedTheme) -> NSColor? {
        if isSelected {
            return theme.sidebarSelected
        }
        if hovered {
            return theme.rowHover
        }
        return nil
    }
}
