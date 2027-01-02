import AppKit
import CoreSpotlight
import UniformTypeIdentifiers

/// 可测试模块入口：由 GotooApp 的 @main 调用。
@MainActor
public enum GotooLauncher {
    private static var retainedDelegate: AppDelegate?

    public static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

/// 应用委托：标准 macOS 菜单栏、无冲突快捷键、文本输入响应链透传。
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {

    private let state: AppState

    public override init() {
        self.state = AppState.shared
        super.init()
    }

    internal init(state: AppState) {
        self.state = state
        super.init()
    }

    private var mainController: MainWindowController?
    private var welcomeController: WelcomeWindowController?
    private var bookmarkImportController: BookmarkImportWindowController?
    private var protocolTranscriptController: ProtocolTranscriptWindowController?
    private var protocolTranscriptOpenObserver: NSObjectProtocol?
    private var activeController: MainWindowController? {
        if let keyWin = NSApp?.keyWindow {
            if let peekOwner = GotooWindowManager.shared.allControllers.first(where: { $0.isPeekWindow(keyWin) }) {
                return peekOwner
            }
            if let main = mainController, main.isPeekWindow(keyWin) {
                return main
            }
        }
        return GotooWindowManager.shared.activeController ?? mainController
    }
    private var activeState: AppState {
        activeController?.state ?? AppState.activeWindowState
    }
    private var shortcutMenuItems: [ShortcutActionID: NSMenuItem] = [:]
    private var menuBarController: MenuBarStatusController?
    private var menuBarObserverID: UUID?
    private var sortSubMenu = NSMenu(title: GotooL10n.text("menu.view.sort", defaultValue: "Sort By", comment: "Sort submenu title"))
    private var groupSubMenu = NSMenu(title: GotooL10n.text("menu.view.group", defaultValue: "Group By", comment: "Group submenu title"))
    private var sortKeyMenuItems: [(SortKey, NSMenuItem)] = []
    private var sortAscMenuItem: NSMenuItem?
    private var sortDescMenuItem: NSMenuItem?
    private var folderPlacementMenuItems: [(FolderPlacement, NSMenuItem)] = []
    private var rememberFolderSortMenuItem: NSMenuItem?
    private var resetFolderSortMenuItem: NSMenuItem?
    private var groupByMenuItems: [(GroupByKey, NSMenuItem)] = []
    private var themeSubMenu = NSMenu(title: GotooL10n.text("menu.view.themeAndAppearance", defaultValue: "Theme & Appearance", comment: "Theme submenu title"))
    private var themePresetMenuItems: [(ThemePreset, NSMenuItem)] = []
    private var appearanceMenuItems: [(AppearanceMode, NSMenuItem)] = []
    private var layoutSubMenu = NSMenu(title: GotooL10n.text("menu.view.paneLayout", defaultValue: "Pane Layout", comment: "Pane layout submenu title"))
    private var layoutMenuItems: [(PaneLayout, NSMenuItem)] = []
    private var sidebarSectionsSubMenu = NSMenu(
        title: GotooL10n.text("menu.view.sidebarSections", defaultValue: "Sidebar Sections", comment: "Sidebar sections submenu title"))
    private var sidebarSectionMenuItems: [(SidebarToggleableSection, NSMenuItem)] = []
    private var showHiddenSidebarItemsMenuItem: NSMenuItem?
    private var unhideAllSidebarItemsMenuItem: NSMenuItem?
    private var systemAppearanceObservation: NSKeyValueObservation?
    private var pendingExternalOpenURLs: [URL] = []
    private var pendingExternalRevealURLs: [URL] = []
    private var pendingDropletUploadURLs: [URL] = []
    private var pendingSpotlightIdentifiers: [String] = []
    private var dropletUploadDispatcher: DropletUploadDispatcher?
    private var hasFinishedLaunching = false
    private var isConfirmingTermination = false
    internal var firstResponderOverrideForTesting: NSResponder?
    internal var replyToApplicationShouldTerminateOverrideForTesting: ((Bool) -> Void)?
    internal var pendingTerminationTaskForTesting: Task<Void, Never>?
    internal var onHandleDropletUploadURLForTesting: ((URL) -> Void)?
    internal var destinationRouterForTesting: SystemDestinationRouter?
    internal var isWarmLaunchOverrideForTesting: Bool?
    internal var pendingExternalOpenURLsForTesting: [URL] { pendingExternalOpenURLs }
    internal var pendingDropletUploadURLsForTesting: [URL] { pendingDropletUploadURLs }
    internal var pendingSpotlightIdentifiersForTesting: [String] { pendingSpotlightIdentifiers }

    internal func setMainControllerForTesting(_ controller: MainWindowController?) {
        mainController = controller
    }

    public func applicationWillFinishLaunching(_ notification: Notification) {
        let appleEventManager = NSAppleEventManager.shared()
        appleEventManager.setEventHandler(
            self,
            andSelector: #selector(handleRevealAppleEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kAEMiscStandards),
            andEventID: AEEventID(kAEMakeObjectsVisible)
        )
        appleEventManager.setEventHandler(
            self,
            andSelector: #selector(handleRevealAppleEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kAEMiscStandards),
            andEventID: AEEventID(kAESelect)
        )
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        state.syncAppearanceOnLaunch()
        systemAppearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            Task { @MainActor in
                AppState.shared.refreshSystemAppearanceIfNeeded()
            }
        }
        GotooWindowManager.shared.installSharedCallbacksIfNeeded()
        let controller = MainWindowController()
        GotooWindowManager.shared.registerRetained(controller)
        mainController = controller
        hasFinishedLaunching = true
        protocolTranscriptOpenObserver = NotificationCenter.default.addObserver(
            forName: .gotooOpenProtocolTranscript,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let host = notification.userInfo?["host"] as? String
            let rawProto = notification.userInfo?["protocol"] as? String
            let proto = rawProto.flatMap(ProtocolTranscriptProtocol.init(rawValue:))
            Task { @MainActor [weak self] in
                self?.openProtocolTranscriptWindow(protocolFilter: proto, hostFilter: host)
            }
        }
        NotificationService.shared.registerDelegate()
        NotificationService.shared.onActivateRevealURL = { [weak self] url in
            guard let self else { return }
            let targetController = self.ensurePrimaryController()
            targetController.openExternalURLs([url], preferCurrentPaneIfSingleLaunch: true)
        }
        NotificationService.shared.onActivateAction = { [weak self] action in
            guard let self else { return }
            let targetController = self.ensurePrimaryController()
            switch action {
            case .revealURL(let url):
                targetController.openExternalURLs([url], preferCurrentPaneIfSingleLaunch: true)
            case .openTerminal:
                targetController.openEmbeddedTerminal(in: nil, toggleIfAlreadyActive: false)
            case .openAIInbox:
                targetController.openBottomAIPanel(.inbox)
            case .openAITimeline:
                targetController.openBottomAIPanel(.timeline)
            case .openGhostDiff:
                targetController.bringGhostDiffToFrontIfNeeded()
            case .openTailscalePreferences:
                targetController.showPreferences(page: .remoteHosts)
            case .openTasks:
                targetController.showTaskList()
            case .openSyncPreset(let presetID):
                targetController.showFolderSync(presetID: presetID)
            case .openConnectServer:
                targetController.showConnectServer()
            }
        }
        NotificationService.shared.onPluginBadgeReminder = { [weak self] _, pluginName, title, body, _ in
            guard let self else { return }
            let prefix = pluginName.isEmpty ? "Plugin" : pluginName
            let summary = body.isEmpty ? title : "\(title) · \(body)"
            self.activeState.recordPluginReminder(summary: "[\(prefix)] \(summary)")
        }
        NotificationService.shared.onPluginInAppReminder = { [weak self] _, pluginName, title, body, revealURL in
            guard let self else { return }
            let prefix = pluginName.isEmpty ? "Plugin" : pluginName
            let summary = body.isEmpty ? title : "\(title) · \(body)"
            let message = "[\(prefix)] \(summary)"
            if self.activeController?.isShowingRightPanelPlugin != true {
                self.activeState.recordPluginReminder(summary: message)
            }
            if let revealURL {
                let actionTitle = GotooL10n.text(
                    "plugin.reminder.revealAction",
                    defaultValue: "Reveal",
                    comment: "Reveal file button title for in-app plugin reminder"
                )
                let action = StatusAction(title: actionTitle) { [weak self] in
                    self?.ensurePrimaryController().revealFileInMiddlePane(at: revealURL)
                }
                self.activeState.setStatus(message, severity: .info, category: .plugin, action: action)
            } else {
                self.activeState.setStatus(message, severity: .info, category: .plugin)
            }
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        PluginManager.shared.triggerReloadAllAsync()
        controller.bootstrap()
        TaskQueue.shared.restoreFromJournal()

        buildMainMenu()
        NSApplication.shared.registerServicesMenuSendTypes([.fileURL, .string], returnTypes: [])
        QuickActionsService.shared.refreshExternalActionsAsync()
        state.observe(.shortcuts) { [weak self] in
            self?.applyShortcuts(from: AppState.shared.settings)
        }
        setupMenuBarStatusController()

        if !pendingExternalOpenURLs.isEmpty {
            let urls = pendingExternalOpenURLs
            pendingExternalOpenURLs.removeAll()
            controller.openExternalURLs(urls, preferCurrentPaneIfSingleLaunch: true)
        }
        if !pendingExternalRevealURLs.isEmpty {
            let urls = pendingExternalRevealURLs
            pendingExternalRevealURLs.removeAll()
            controller.revealExternalURLs(urls)
        }
        if !pendingDropletUploadURLs.isEmpty {
            let dropletURLs = pendingDropletUploadURLs
            pendingDropletUploadURLs.removeAll()
            dispatchDropletUploadURLs(dropletURLs)
        }
        replayPendingSpotlightIdentifiers()

        if let snapshotPrefix = ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] {
            DebugCapture.runVerificationAndCapture(controller: controller, prefix: snapshotPrefix)
        } else {
            NSApp.activate()
            let didPresentRecovery = presentSettingsRecoveryAlertIfNeeded()
            presentWelcomeWindowIfNeeded(didPresentSettingsRecovery: didPresentRecovery)
            configureAndStartSyncletScheduler()
            SystemIntegrationService.shared.spotlightCoordinator.syncAll(from: state.settings, immediate: true)
        }
    }

    private func configureAndStartSyncletScheduler() {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let service = SyncletService.shared
        service.appState = state
        service.presetFileURL = state.syncPresetFileURL
        if !state.syncPresets.isEmpty {
            service.seedCachedPresets(state.syncPresets, for: state.syncPresetFileURL)
        }
        service.transientServerResolver = { [weak self] id in
            self?.activeController?.resolveServerConfig(id: id)
        }
        service.onStateChanged = { [weak self] in
            self?.state.applySyncPresets(SyncletService.shared.cachedPresetsSnapshot(), rebuildSidebar: true)
        }
        service.onProgressChanged = { [weak self] presetID, text in
            self?.state.updateSyncletProgress(presetID: presetID, text: text)
        }
        service.onRunCompleted = { [weak self] preset, result in
            guard let self else { return }
            self.activeController?.handleSyncletRunCompleted(preset: preset, result: result)
        }
        service.startScheduler()
        ProfileSyncCoordinator.shared.configureFromSettings()
        if state.settings.enableGlobalBookmarkCapture {
            _ = state.setGlobalBookmarkCaptureEnabled(true)
        } else {
            _ = GlobalBookmarkCaptureService.shared.syncRegistration(enabled: false)
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        var controllers = GotooWindowManager.shared.allControllers
        if let mainController, !controllers.contains(where: { $0 === mainController }) {
            controllers.append(mainController)
        }
        let dirtyControllers = controllers.filter(\.hasDirtyPluginEdits)
        guard !dirtyControllers.isEmpty else {
            return .terminateNow
        }
        guard !isConfirmingTermination else {
            return .terminateLater
        }
        isConfirmingTermination = true
        pendingTerminationTaskForTesting = Task { @MainActor [weak self] in
            guard let self else { return }
            var shouldTerminate = true
            for controller in dirtyControllers {
                controller.showWindow(nil)
                controller.window?.makeKeyAndOrderFront(nil)
                let resolved = await controller.resolveDirtyPluginEditsBeforeCloseOrQuit(terminatingApp: true)
                if !resolved {
                    shouldTerminate = false
                    break
                }
            }
            self.isConfirmingTermination = false
            self.pendingTerminationTaskForTesting = nil
            if let override = self.replyToApplicationShouldTerminateOverrideForTesting {
                override(shouldTerminate)
            } else {
                sender.reply(toApplicationShouldTerminate: shouldTerminate)
            }
        }
        return .terminateLater
    }

    public func applicationWillTerminate(_ notification: Notification) {
        if let id = menuBarObserverID {
            state.removeObserver(id)
            menuBarObserverID = nil
        }
        menuBarController?.teardown()
        menuBarController = nil
        state.flushPendingSettingsSaveSync()
        TaskQueue.shared.persistJournalSync()
        RemoteEditSessionWatcher.shared.stopAll()
        SyncletService.shared.stopScheduler()
        ProfileSyncCoordinator.shared.stop()
        RemotePreviewCache.shared.clearAll()
        ArchivePreviewCache.shared.clearAll()
        NetworkService.disconnectAllSFTP()
        LocalRuntimeActionService.shared.stopAllManagedRuntimes()
        TailscaleEmbeddedManager.shared.shutdownSync()
        GlobalBookmarkCaptureService.shared.unregister()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            let controller = ensurePrimaryController()
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    public static func normalizeFileURL(_ url: URL) -> URL {
        ((url as NSURL).filePathURL ?? url).standardizedFileURL
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        let dropletURLs = urls.filter(DropletUploadDispatcher.isDropletUploadURL)
        if !dropletURLs.isEmpty {
            if hasFinishedLaunching || mainController != nil || GotooWindowManager.shared.primaryController != nil || onHandleDropletUploadURLForTesting != nil
            {
                dispatchDropletUploadURLs(dropletURLs)
            } else {
                pendingDropletUploadURLs.append(contentsOf: dropletURLs)
            }
        }

        let fileURLs = urls.filter(\.isFileURL).map(Self.normalizeFileURL)
        guard !fileURLs.isEmpty else { return }
        if hasFinishedLaunching || mainController != nil || GotooWindowManager.shared.primaryController != nil {
            let controller = ensurePrimaryController()
            controller.openExternalURLs(fileURLs)
        } else {
            pendingExternalOpenURLs.append(contentsOf: fileURLs)
        }
    }

    public func application(
        _ application: NSApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        guard userActivity.activityType == CSSearchableItemActionType,
            let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
            SpotlightItemIdentifier.parse(identifier) != nil
        else {
            return false
        }
        let isWarm =
            isWarmLaunchOverrideForTesting
            ?? (hasFinishedLaunching || mainController != nil || GotooWindowManager.shared.primaryController != nil)
        if isWarm {
            let router = destinationRouterForTesting ?? SystemDestinationRouter.shared
            return router.openSpotlightIdentifier(identifier)
        } else {
            pendingSpotlightIdentifiers.append(identifier)
            return true
        }
    }

    internal func replayPendingSpotlightIdentifiers() {
        guard !pendingSpotlightIdentifiers.isEmpty else { return }
        let identifiers = pendingSpotlightIdentifiers
        pendingSpotlightIdentifiers.removeAll()
        let router = destinationRouterForTesting ?? SystemDestinationRouter.shared
        for identifier in identifiers {
            _ = router.openSpotlightIdentifier(identifier)
        }
    }

    private func resolveDropletUploadDispatcher() -> DropletUploadDispatcher {
        if let existing = dropletUploadDispatcher {
            return existing
        }
        let dispatcher = DropletUploadDispatcher(
            savedServersProvider: { [weak self] in
                (self?.state ?? AppState.shared).settings.savedServers
            },
            tailscaleStatusProvider: { [weak self] in
                (self?.state ?? AppState.shared).tailscaleStatus
            },
            statusReporter: { [weak self] message, severity, action in
                self?.activeState.setStatus(message, severity: severity, action: action)
            },
            onOpenConnectServer: { [weak self] in
                guard let self else { return }
                let target = self.ensurePrimaryController()
                target.showWindow(nil)
                target.window?.makeKeyAndOrderFront(nil)
                target.showConnectServer()
            },
            hostWindowProvider: { [weak self] in
                self?.activeController?.window
            }
        )
        dropletUploadDispatcher = dispatcher
        return dispatcher
    }

    private func dispatchDropletUploadURLs(_ urls: [URL]) {
        if let testHandler = onHandleDropletUploadURLForTesting {
            for url in urls {
                testHandler(url)
            }
            return
        }
        let dispatcher = resolveDropletUploadDispatcher()
        for url in urls {
            Task { @MainActor in
                _ = await dispatcher.handleURL(url)
            }
        }
    }

    @objc private func handleRevealAppleEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let directObj = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else { return }
        let urls = Self.extractFileURLs(from: directObj)
        guard !urls.isEmpty else { return }
        if hasFinishedLaunching || mainController != nil || GotooWindowManager.shared.primaryController != nil {
            let controller = ensurePrimaryController()
            controller.revealExternalURLs(urls)
        } else {
            pendingExternalRevealURLs.append(contentsOf: urls)
        }
    }

    private func ensurePrimaryController() -> MainWindowController {
        if let existing = GotooWindowManager.shared.primaryController {
            mainController = existing
            return existing
        }
        if let existing = mainController,
            existing.window?.isVisible == true
        {
            GotooWindowManager.shared.registerRetained(existing)
            return existing
        }
        mainController = nil
        let created = GotooWindowManager.shared.createNewWindow(parent: .shared)
        mainController = created
        if !created.hasBootstrapped {
            created.bootstrap()
        }
        return created
    }

    private func setupMenuBarStatusController() {
        let controller = MenuBarStatusController(appState: state)
        controller.onOpenGotoo = { [weak self] in
            guard let self else { return }
            let primary = self.ensurePrimaryController()
            primary.showWindow(nil)
            primary.window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        controller.onOpenSettings = { [weak self] in
            guard let self else { return }
            let primary = self.ensurePrimaryController()
            primary.showWindow(nil)
            primary.window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
            primary.showPreferences(
                page: .general,
                scrollToSection: GotooL10n.text("prefs.section.general.menuBar", defaultValue: "Menu Bar & Apple Shortcuts")
            )
        }
        controller.onOpenFolder = { [weak self] url in
            guard let self else { return }
            let primary = self.ensurePrimaryController()
            primary.showWindow(nil)
            primary.window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
            primary.openExternalURLs([url], preferCurrentPaneIfSingleLaunch: true)
        }
        controller.onActivateWorkspace = { [weak self] workspaceID in
            guard let self else { return }
            let primary = self.ensurePrimaryController()
            primary.showWindow(nil)
            primary.window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
            primary.activateWorkspace(id: workspaceID)
        }
        controller.onOpenStashInGotoo = { [weak self] in
            guard let self else { return }
            let primary = self.ensurePrimaryController()
            primary.showWindow(nil)
            primary.window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
            primary.showStashShelf()
        }
        menuBarController = controller
        GlobalBookmarkCaptureService.shared.menuBarAnchorRectProvider = { [weak self] in
            guard let self, self.state.settings.menuBarEnabled else { return nil }
            return self.menuBarController?.statusItemScreenFrame
        }
        if ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] == nil {
            controller.setEnabled(state.settings.menuBarEnabled)
        }
        menuBarObserverID = state.observe(.menuBarSettings) { [weak self] in
            guard let self else { return }
            guard ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] == nil else { return }
            self.menuBarController?.setEnabled(self.state.settings.menuBarEnabled)
        }
    }

    public static func extractFileURLs(from descriptor: NSAppleEventDescriptor) -> [URL] {
        var seenPaths = Set<String>()
        var urls: [URL] = []
        collectFileURLs(from: descriptor, depth: 0, seenPaths: &seenPaths, into: &urls)
        return urls
    }

    private static func collectFileURLs(
        from descriptor: NSAppleEventDescriptor,
        depth: Int,
        seenPaths: inout Set<String>,
        into urls: inout [URL]
    ) {
        guard depth <= 4 else { return }
        if descriptor.descriptorType == DescType(typeAEList) {
            let count = descriptor.numberOfItems
            if count > 0 {
                for idx in 1...count {
                    if let item = descriptor.atIndex(idx) {
                        collectFileURLs(from: item, depth: depth + 1, seenPaths: &seenPaths, into: &urls)
                    }
                }
            }
            return
        }
        if descriptor.descriptorType == DescType(typeObjectSpecifier),
            let keyData = descriptor.paramDescriptor(forKeyword: AEKeyword(keyAEKeyData))
        {
            collectFileURLs(from: keyData, depth: depth + 1, seenPaths: &seenPaths, into: &urls)
            return
        }
        guard let resolvedURL = resolveSingleFileURL(from: descriptor), resolvedURL.isFileURL else {
            return
        }
        let normalized = normalizeFileURL(resolvedURL)
        if seenPaths.insert(normalized.path).inserted {
            urls.append(normalized)
        }
    }

    private static func resolveSingleFileURL(from descriptor: NSAppleEventDescriptor) -> URL? {
        let descriptorType = descriptor.descriptorType
        if descriptorType == DescType(typeFileURL) {
            return descriptor.fileURLValue
        }
        if descriptorType == DescType(typeBookmarkData) {
            var isStale = false
            if let bookmarkedURL = try? URL(
                resolvingBookmarkData: descriptor.data,
                options: [.withoutUI, .withoutMounting],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                return bookmarkedURL
            }
            return nil
        }
        let textTypes: Set<DescType> = [
            DescType(typeUnicodeText),
            DescType(typeUTF8Text),
            DescType(typeChar),
            DescType(typeUTF16ExternalRepresentation),
        ]
        if textTypes.contains(descriptorType) {
            guard let str = descriptor.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                !str.isEmpty
            else {
                return nil
            }
            if str.hasPrefix("/") {
                return URL(fileURLWithPath: str)
            }
            if str.lowercased().hasPrefix("file://"), let parsed = URL(string: str), parsed.isFileURL {
                return parsed
            }
            return nil
        }
        return descriptor.fileURLValue
            ?? descriptor.coerce(toDescriptorType: DescType(typeFileURL))?.fileURLValue
    }

    // MARK: - 菜单构建（统一使用小写 keyEquivalent + 显式 modifierMask）

    @discardableResult
    public func buildMainMenuForTesting() -> NSMenu {
        let app = NSApplication.shared
        buildMainMenu()
        return app.mainMenu ?? NSMenu()
    }

    private func buildMainMenu() {
        let app = NSApplication.shared
        shortcutMenuItems.removeAll()
        sortSubMenu = NSMenu(title: GotooL10n.text("menu.view.sort", defaultValue: "Sort By", comment: "Sort submenu title"))
        groupSubMenu = NSMenu(title: GotooL10n.text("menu.view.group", defaultValue: "Group By", comment: "Group submenu title"))
        themeSubMenu = NSMenu(title: GotooL10n.text("menu.view.themeAndAppearance", defaultValue: "Theme & Appearance", comment: "Theme submenu title"))
        layoutSubMenu = NSMenu(title: GotooL10n.text("menu.view.paneLayout", defaultValue: "Pane Layout", comment: "Pane layout submenu title"))
        sidebarSectionsSubMenu = NSMenu(
            title: GotooL10n.text("menu.view.sidebarSections", defaultValue: "Sidebar Sections", comment: "Sidebar sections submenu title"))
        let mainMenu = NSMenu()

        // 0. App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Gotoo")
        appMenu.addItem(makeItem(GotooL10n.text("menu.app.about", defaultValue: "About Gotoo", comment: "About Gotoo menu item"), #selector(showAbout)))
        appMenu.addItem(
            makeItem(
                GotooL10n.text("menu.app.aboutThisMac", defaultValue: "About This Mac", comment: "About This Mac menu item"),
                #selector(showAboutThisMac)))
        appMenu.addItem(.separator())
        appMenu.addItem(
            makeItem(
                GotooL10n.text("menu.app.preferences", defaultValue: "Settings…", comment: "Settings menu item"), #selector(openPreferences), key: ",",
                mods: [.command], actionID: .openPreferences))
        appMenu.addItem(.separator())
        appMenu.addItem(
            makeItem(
                GotooL10n.text("menu.app.emptyTrash", defaultValue: "Empty Trash…", comment: "Empty trash menu item"), #selector(emptyTrash), key: "\u{8}",
                mods: [.command, .shift], actionID: .emptyTrash))
        appMenu.addItem(.separator())
        let servicesTitle = GotooL10n.text("menu.app.services", defaultValue: "Services", comment: "Services submenu title")
        let servicesMenuItem = NSMenuItem(
            title: servicesTitle,
            action: nil,
            keyEquivalent: ""
        )
        let servicesMenu: NSMenu
        if let existing = app.servicesMenu {
            if let parentMenu = existing.supermenu {
                for item in parentMenu.items where item.submenu === existing {
                    item.submenu = nil
                }
            }
            existing.removeAllItems()
            existing.title = servicesTitle
            servicesMenu = existing
        } else {
            servicesMenu = NSMenu(title: servicesTitle)
        }
        servicesMenuItem.submenu = servicesMenu
        appMenu.addItem(servicesMenuItem)
        if app.servicesMenu !== servicesMenu {
            app.servicesMenu = servicesMenu
        }
        appMenu.addItem(.separator())
        appMenu.addItem(
            makeItem(
                GotooL10n.text("menu.app.hide", defaultValue: "Hide Gotoo", comment: "Hide Gotoo menu item"), #selector(NSApplication.hide(_:)), key: "h",
                mods: [.command], target: app))
        appMenu.addItem(
            makeItem(
                GotooL10n.text("menu.app.hideOthers", defaultValue: "Hide Others", comment: "Hide others menu item"),
                #selector(NSApplication.hideOtherApplications(_:)), key: "h", mods: [.command, .option], target: app))
        appMenu.addItem(
            makeItem(
                GotooL10n.text("menu.app.showAll", defaultValue: "Show All", comment: "Show all menu item"), #selector(NSApplication.unhideAllApplications(_:)),
                target: app))
        appMenu.addItem(.separator())
        appMenu.addItem(
            makeItem(
                GotooL10n.text("menu.app.quit", defaultValue: "Quit Gotoo", comment: "Quit Gotoo menu item"), #selector(NSApplication.terminate(_:)), key: "q",
                mods: [.command], target: app))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // 1. File menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: GotooL10n.text("menu.file", defaultValue: "File", comment: "File menu title"))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.newWindow", defaultValue: "New Window", comment: "New window menu item"), #selector(newWindow), key: "n",
                mods: [.command], actionID: .newWindow))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.newTab", defaultValue: "New Tab", comment: "New tab menu item"), #selector(newTab), key: "t", mods: [.command],
                actionID: .newTab))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.newPaneTab", defaultValue: "New Tab in Active Pane", comment: "New tab in active pane menu item"),
                #selector(newPaneTab), key: "t", mods: [.control, .command], actionID: .newPaneTab))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.reopenClosedTab", defaultValue: "Reopen Closed Tab", comment: "Reopen closed tab menu item"),
                #selector(reopenClosedTab), key: "t", mods: [.command, .shift], actionID: .reopenClosedTab))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.closeTab", defaultValue: "Close Tab", comment: "Close tab menu item"), #selector(closeTab), key: "w",
                mods: [.command], actionID: .closeTab))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.closeWindow", defaultValue: "Close Window", comment: "Close window menu item"),
                #selector(closeWindow), key: "w", mods: [.command, .shift], actionID: .closeWindow))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.closeWholeTab", defaultValue: "Close Entire Tab", comment: "Close entire tab menu item"),
                #selector(closeWholeTab), key: "w", mods: [.command, .option]))
        fileMenu.addItem(.separator())
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.newFolder", defaultValue: "New Folder", comment: "New folder menu item"), #selector(newFolder), key: "n",
                mods: [.command, .shift], actionID: .newFolder))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.newFile", defaultValue: "New File…", comment: "New file menu item"), #selector(newFile), key: "n",
                mods: [.command, .option], actionID: .newFile))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.newFolderWithSelection", defaultValue: "New Folder with Selection", comment: "New folder with selection menu item"),
                #selector(newFolderWithSelection), key: "n", mods: [.command, .control], actionID: .newFolderWithSelection))
        fileMenu.addItem(.separator())
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.open", defaultValue: "Open", comment: "Open menu item"), #selector(openSelected), key: "o", mods: [.command],
                actionID: .openSelected))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.peek", defaultValue: "Peek", comment: "In-window Peek menu item"), #selector(quickLook), key: " ", mods: [],
                actionID: .quickLook))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.systemQuickLook", defaultValue: "System Quick Look", comment: "System Quick Look menu item"),
                #selector(systemQuickLook), key: "y", mods: [.command], actionID: .systemQuickLook))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.getInfo", defaultValue: "Get Info", comment: "Get info menu item"), #selector(showInfo), key: "i", mods: [.command],
                actionID: .showInfo))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.showInspector", defaultValue: "Show Inspector", comment: "Show inspector menu item"), #selector(showInspector),
                key: "i", mods: [.command, .option], actionID: .showInspector))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.showOriginal", defaultValue: "Show Original", comment: "Show original menu item"), #selector(showOriginal), key: "l",
                mods: [.control, .command], actionID: .showOriginal))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.makeSymlink", defaultValue: "Make Symlink…", comment: "Make symlink menu item"), #selector(makeSymlink), key: "l",
                mods: [.command, .option, .shift], actionID: .makeSymlink))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.makeHardlink", defaultValue: "Make Hardlink…", comment: "Make hardlink menu item"), #selector(makeHardlink), key: "h",
                mods: [.control, .command], actionID: .makeHardlink))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.editSymlinkTarget", defaultValue: "Edit Symlink Target…", comment: "Edit symlink target menu item"),
                #selector(editSymlinkTarget),
                key: "l",
                mods: [.control, .shift],
                actionID: .editSymlinkTarget))
        fileMenu.addItem(makeItem(GotooL10n.text("menu.file.share", defaultValue: "Share…", comment: "Share menu item"), #selector(shareSelected)))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.airDrop", defaultValue: "AirDrop…", comment: "AirDrop menu item"),
                #selector(airDropSelected),
                key: "r",
                mods: [.command, .shift],
                actionID: .airDrop
            )
        )
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.showQuickActionsBar", defaultValue: "Quick Actions Bar", comment: "Show floating Quick Actions bar menu item"),
                #selector(showQuickActionsBar),
                key: ".",
                mods: [.command],
                actionID: .showQuickActionsBar
            )
        )
        fileMenu.addItem(.separator())
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.compressZip", defaultValue: "Compress to ZIP", comment: "Compress to ZIP menu item"), #selector(compressSelected)))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.compressOptions", defaultValue: "Compression Options…", comment: "Compression options menu item"),
                #selector(compressWithOptions)))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.extractSelected", defaultValue: "Extract Selected", comment: "Extract selected menu item"), #selector(extractSelected)
            ))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.extractToFolder", defaultValue: "Extract to Folder…", comment: "Extract to folder menu item"),
                #selector(extractToFolder)))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text(
                    "menu.file.testArchiveIntegrity",
                    defaultValue: "Test Archive Integrity",
                    comment: "Test archive integrity menu item"
                ),
                #selector(testSelectedArchives)))
        fileMenu.addItem(.separator())
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.convertMedia", defaultValue: "Convert…", comment: "Convert media menu item"),
                #selector(convertImages), key: "c", mods: [.control, .command], actionID: .convertMedia))
        fileMenu.addItem(
            makeItem(
                GotooL10n.text(
                    "menu.file.exportDirectoryListing",
                    defaultValue: "Export Directory Listing…",
                    comment: "Export directory listing menu item"
                ),
                #selector(exportDirectoryListing)))
        fileMenu.addItem(.separator())
        fileMenu.addItem(
            makeItem(
                GotooL10n.text("menu.file.installToApplications", defaultValue: "Install to Applications", comment: "Install to Applications menu item"),
                #selector(installSelectedPackages)))
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // 2. Edit menu
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: GotooL10n.text("menu.edit", defaultValue: "Edit", comment: "Edit menu title"))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.undo", defaultValue: "Undo", comment: "Undo menu item"), #selector(smartUndo), key: "z", mods: [.command],
                actionID: .undo))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.redo", defaultValue: "Redo", comment: "Redo menu item"), #selector(smartRedo), key: "z", mods: [.command, .shift],
                actionID: .redo))
        editMenu.addItem(.separator())
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.cut", defaultValue: "Cut", comment: "Cut menu item"), #selector(smartCut), key: "x", mods: [.command], actionID: .cut)
        )
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.copy", defaultValue: "Copy", comment: "Copy menu item"), #selector(smartCopy), key: "c", mods: [.command],
                actionID: .copy))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.copyFileDetails", defaultValue: "Copy File Details", comment: "Copy file details menu item"),
                #selector(copyFileDetails)))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.paste", defaultValue: "Paste", comment: "Paste menu item"), #selector(smartPaste), key: "v", mods: [.command],
                actionID: .paste))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.moveHere", defaultValue: "Move Item Here", comment: "Move item here menu item"), #selector(moveHere), key: "v",
                mods: [.command, .option], actionID: .moveHere))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.duplicate", defaultValue: "Duplicate", comment: "Duplicate menu item"), #selector(duplicateSelected), key: "b",
                mods: [.command, .shift], actionID: .duplicate))
        editMenu.addItem(.separator())
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.rename", defaultValue: "Rename", comment: "Rename menu item"), #selector(renameSelected), key: "\u{F705}",
                mods: [], actionID: .rename))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.batchRename", defaultValue: "Batch Rename…", comment: "Batch rename menu item"), #selector(batchRename), key: "r",
                mods: [.command, .option], actionID: .batchRename))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.putBack", defaultValue: "Put Back", comment: "Put back from trash menu item"), #selector(putBackFromTrash),
                key: "\u{8}", mods: [.command, .control], actionID: .putBack))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.moveToTrash", defaultValue: "Move to Trash", comment: "Move to trash menu item"), #selector(moveToTrash),
                key: "\u{8}", mods: [.command], actionID: .moveToTrash))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.deleteImmediately", defaultValue: "Delete Immediately…", comment: "Delete immediately menu item"),
                #selector(deleteDirectly), key: "\u{8}", mods: [.command, .option], actionID: .deleteDirectly))
        editMenu.addItem(.separator())
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.selectAll", defaultValue: "Select All", comment: "Select all menu item"), #selector(smartSelectAll), key: "a",
                mods: [.command], actionID: .selectAll))
        editMenu.addItem(
            makeItem(GotooL10n.text("menu.edit.deselectAll", defaultValue: "Deselect All", comment: "Deselect all menu item"), #selector(deselectAll)))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.invertSelection", defaultValue: "Invert Selection", comment: "Invert selection menu item"),
                #selector(invertSelection), key: "a", mods: [.command, .option, .shift], actionID: .invertSelection))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.selectSameType", defaultValue: "Select Same Type", comment: "Select same type menu item"), #selector(selectSameType),
                key: "e", mods: [.command, .option], actionID: .selectSameType))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.matchSelect", defaultValue: "Match & Select…", comment: "Match and select menu item"), #selector(matchSelect),
                key: "f", mods: [.command, .option], actionID: .matchSelect))
        editMenu.addItem(
            makeItem(
                GotooL10n.text(
                    "menu.edit.deselectByPattern", defaultValue: "Deselect by Pattern…", comment: "Deselect by pattern menu item"
                ),
                #selector(deselectByPattern), key: "f", mods: [.command, .option, .shift], actionID: .deselectByPattern))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.quickFilter", defaultValue: "Inline Quick Filter", comment: "Inline quick filter menu item"),
                #selector(openQuickFilter), key: "/", mods: [], actionID: .quickFilter))
        editMenu.addItem(
            makeItem(
                GotooL10n.text("menu.edit.focusSearch", defaultValue: "Focus Search Field", comment: "Focus search field menu item"), #selector(focusSearch),
                key: "f", mods: [.command], actionID: .focusSearch))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // 3. View menu
        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: GotooL10n.text("menu.view", defaultValue: "View", comment: "View menu title"))
        let viewActions: [ShortcutActionID] = [.viewList, .viewIcons, .viewGallery, .viewColumns, .viewSpatial]
        let viewModeFormat = GotooL10n.text("menu.view.modeFormat", defaultValue: "%@ View", comment: "View mode menu item format")
        for (idx, mode) in ViewMode.allCases.enumerated() {
            let item = makeItem(
                String(format: viewModeFormat, mode.localizedTitle), #selector(switchView(_:)), key: "\(idx + 1)", mods: [.command],
                actionID: viewActions[safe: idx])
            item.tag = idx
            viewMenu.addItem(item)
        }
        viewMenu.addItem(.separator())
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.flatView", defaultValue: "Flat View", comment: "Toggle flat view menu item"),
                #selector(toggleFlatView), key: "b", mods: [.control], actionID: .toggleFlatView))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text(
                    "menu.view.flatViewSelectedFolders",
                    defaultValue: "Flat View for Selected Folders",
                    comment: "Flat view for selected folders menu item"
                ),
                #selector(toggleFlatViewSelectedFolders), key: "b", mods: [.control, .shift], actionID: .toggleFlatViewSelected))
        viewMenu.addItem(.separator())
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.zoomInIcons", defaultValue: "Zoom In Icons", comment: "Zoom in icons menu item"), #selector(zoomInIcons), key: "=",
                mods: [.command], actionID: .zoomIn))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.zoomOutIcons", defaultValue: "Zoom Out Icons", comment: "Zoom out icons menu item"), #selector(zoomOutIcons),
                key: "-", mods: [.command], actionID: .zoomOut))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.resetIconZoom", defaultValue: "Reset Icon Size", comment: "Reset icon size menu item"), #selector(resetIconZoom),
                key: "0", mods: [.command], actionID: .zoomReset))
        viewMenu.addItem(.separator())
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.zoomInText", defaultValue: "Larger Text", comment: "Larger text menu item"), #selector(zoomInText), key: "=",
                mods: [.control, .command], actionID: .zoomInText))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.zoomOutText", defaultValue: "Smaller Text", comment: "Smaller text menu item"), #selector(zoomOutText), key: "-",
                mods: [.control, .command], actionID: .zoomOutText))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.resetTextSize", defaultValue: "Actual Size", comment: "Actual text size menu item"), #selector(resetTextSize),
                key: "0", mods: [.control, .command], actionID: .resetTextSize))
        viewMenu.addItem(.separator())
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.cycleLayout", defaultValue: "Cycle Pane Layout", comment: "Cycle pane layout menu item"), #selector(cycleLayout),
                key: "d", mods: [.command], actionID: .cycleLayout))
        layoutSubMenu.removeAllItems()
        layoutMenuItems.removeAll()
        layoutSubMenu.delegate = self
        for layout in PaneLayout.allCases {
            if layout == .leftOneRightTwo {
                layoutSubMenu.addItem(.separator())
            }
            let li = makeItem(layout.localizedTitle, #selector(selectPaneLayout(_:)))
            li.representedObject = layout.rawValue
            if let img = GotooSymbolMetrics.configuredImage(
                layout.symbol,
                pointSize: 13,
                weight: .medium,
                accessibilityDescription: layout.localizedTitle
            ) {
                img.isTemplate = true
                li.image = img
            }
            layoutMenuItems.append((layout, li))
            layoutSubMenu.addItem(li)
        }
        let layoutMenuItem = NSMenuItem(
            title: GotooL10n.text("menu.view.paneLayout", defaultValue: "Pane Layout", comment: "Pane layout submenu title"), action: nil, keyEquivalent: "")
        layoutMenuItem.submenu = layoutSubMenu
        viewMenu.addItem(layoutMenuItem)
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.cyclePane", defaultValue: "Switch Active Pane", comment: "Switch active pane menu item"), #selector(cyclePane),
                key: "\t", mods: [.control], actionID: .cyclePane))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.swapPanes", defaultValue: "Swap Dual Pane Folders", comment: "Swap dual pane folders menu item"),
                #selector(swapPanes), key: "\\", mods: [.command], actionID: .swapPanes))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.syncPaneFolder", defaultValue: "Sync Folder to Other Pane", comment: "Sync folder to other pane menu item"),
                #selector(syncPaneFolder), key: "=", mods: [.command, .option], actionID: .syncPaneFolder))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.copyToOtherPane", defaultValue: "Copy to Other Pane", comment: "Copy selected items to other pane menu item"),
                #selector(copyToOtherPane), key: "\u{F708}", mods: [], actionID: .copyToOtherPane))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.moveToOtherPane", defaultValue: "Move to Other Pane", comment: "Move selected items to other pane menu item"),
                #selector(moveToOtherPane), key: "\u{F709}", mods: [], actionID: .moveToOtherPane))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.maximizePane", defaultValue: "Maximize / Restore Pane", comment: "Maximize or restore pane menu item"),
                #selector(maximizePane), key: "m", mods: [.command, .shift], actionID: .maximizePane))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.closePane", defaultValue: "Close Active Pane", comment: "Close active pane menu item"),
                #selector(closeActivePane)))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.syncBrowsing", defaultValue: "Dual-Pane Sync Browsing", comment: "Dual-pane sync browsing menu item"),
                #selector(toggleSyncBrowsing), key: "d", mods: [.command, .option], actionID: .toggleSyncBrowsing))
        viewMenu.addItem(.separator())
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.toggleSidebar", defaultValue: "Show/Hide Sidebar", comment: "Toggle sidebar menu item"), #selector(toggleSidebar),
                key: "s", mods: [.command, .option], actionID: .toggleSidebar))
        let ratioPresets: [(String, CGFloat)] = [
            ("25% / 75%", 0.25),
            ("33% / 67%", 1.0 / 3.0),
            ("50% / 50%", 0.5),
            ("67% / 33%", 2.0 / 3.0),
            ("75% / 25%", 0.75),
        ]
        let resizeSidebarTitle = GotooL10n.text("menu.view.resizeSidebar", defaultValue: "Resize Sidebar", comment: "Resize sidebar submenu title")
        let resizeSidebarMenu = NSMenu(title: resizeSidebarTitle)
        let narrowSidebarItem = makeItem(
            GotooL10n.text("menu.view.narrowSidebar", defaultValue: "Narrow Sidebar (-40pt)", comment: "Narrow sidebar menu item"),
            #selector(stepSidebarWidthMenuItem(_:)))
        narrowSidebarItem.representedObject = NSNumber(value: -40.0)
        resizeSidebarMenu.addItem(narrowSidebarItem)
        let widenSidebarItem = makeItem(
            GotooL10n.text("menu.view.widenSidebar", defaultValue: "Widen Sidebar (+40pt)", comment: "Widen sidebar menu item"),
            #selector(stepSidebarWidthMenuItem(_:)))
        widenSidebarItem.representedObject = NSNumber(value: 40.0)
        resizeSidebarMenu.addItem(widenSidebarItem)
        resizeSidebarMenu.addItem(.separator())
        let sidebarRatioFormat = GotooL10n.text(
            "menu.view.sidebarRatioFormat", defaultValue: "Sidebar Ratio %@", comment: "Sidebar ratio menu item format")
        for (label, ratio) in ratioPresets {
            let item = makeItem(String(format: sidebarRatioFormat, label), #selector(setSidebarRatioMenuItem(_:)))
            item.representedObject = NSNumber(value: Double(ratio))
            resizeSidebarMenu.addItem(item)
        }
        resizeSidebarMenu.addItem(.separator())
        resizeSidebarMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.equalizeMainSplit", defaultValue: "Equalize Main Split", comment: "Equalize main split menu item"),
                #selector(equalizeMainSplitMenuItem)))
        resizeSidebarMenu.addItem(.separator())
        resizeSidebarMenu.addItem(
            makeItem(
                GotooL10n.text(
                    "menu.view.sidebarCompactMin", defaultValue: "Minimum Width (Compact Rail)",
                    comment: "Set sidebar to compact minimum rail width menu item"),
                #selector(setSidebarCompactMinMenuItem)))
        resizeSidebarMenu.addItem(
            makeItem(
                GotooL10n.text(
                    "menu.view.sidebarOptimalWidth", defaultValue: "Optimal Width",
                    comment: "Set sidebar to optimal width menu item"),
                #selector(setSidebarOptimalWidthMenuItem)))
        let resizeSidebarMenuItem = NSMenuItem(title: resizeSidebarTitle, action: nil, keyEquivalent: "")
        resizeSidebarMenuItem.submenu = resizeSidebarMenu
        viewMenu.addItem(resizeSidebarMenuItem)
        sidebarSectionsSubMenu.removeAllItems()
        sidebarSectionMenuItems.removeAll()
        sidebarSectionsSubMenu.autoenablesItems = false
        sidebarSectionsSubMenu.delegate = self
        for sec in SidebarToggleableSection.allCases {
            let item = makeItem(sec.displayTitle, #selector(toggleSidebarSectionMenuItem(_:)))
            item.representedObject = sec.rawValue
            sidebarSectionMenuItems.append((sec, item))
            sidebarSectionsSubMenu.addItem(item)
        }
        sidebarSectionsSubMenu.addItem(.separator())
        let showHiddenItem = makeItem(
            GotooL10n.text("menu.view.showHiddenSidebarItems", defaultValue: "Show Hidden Items", comment: "Show hidden sidebar items menu item"),
            #selector(toggleShowHiddenSidebarItems))
        showHiddenSidebarItemsMenuItem = showHiddenItem
        sidebarSectionsSubMenu.addItem(showHiddenItem)
        let unhideAllItem = makeItem(
            GotooL10n.text("menu.view.unhideAllSidebarItems", defaultValue: "Restore All Hidden Items", comment: "Restore all hidden sidebar items menu item"),
            #selector(unhideAllSidebarItems))
        unhideAllSidebarItemsMenuItem = unhideAllItem
        sidebarSectionsSubMenu.addItem(unhideAllItem)
        let sidebarSectionsMenuItem = NSMenuItem(
            title: GotooL10n.text("menu.view.sidebarSections", defaultValue: "Sidebar Sections", comment: "Sidebar sections submenu title"), action: nil,
            keyEquivalent: "")
        sidebarSectionsMenuItem.submenu = sidebarSectionsSubMenu
        viewMenu.addItem(sidebarSectionsMenuItem)
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.togglePreview", defaultValue: "Show/Hide Preview Inspector", comment: "Toggle preview inspector menu item"),
                #selector(togglePreview), key: "p", mods: [.command, .shift], actionID: .togglePreview))
        let resizeInspectorTitle = GotooL10n.text(
            "menu.view.resizeInspector", defaultValue: "Resize Right Inspector", comment: "Resize right inspector submenu title")
        let resizeInspectorMenu = NSMenu(title: resizeInspectorTitle)
        let narrowInspectorItem = makeItem(
            GotooL10n.text("menu.view.narrowInspector", defaultValue: "Narrow Right Inspector (-40pt)", comment: "Narrow right inspector menu item"),
            #selector(stepInspectorWidthMenuItem(_:)))
        narrowInspectorItem.representedObject = NSNumber(value: -40.0)
        resizeInspectorMenu.addItem(narrowInspectorItem)
        let widenInspectorItem = makeItem(
            GotooL10n.text("menu.view.widenInspector", defaultValue: "Widen Right Inspector (+40pt)", comment: "Widen right inspector menu item"),
            #selector(stepInspectorWidthMenuItem(_:)))
        widenInspectorItem.representedObject = NSNumber(value: 40.0)
        resizeInspectorMenu.addItem(widenInspectorItem)
        resizeInspectorMenu.addItem(.separator())
        let inspectorRatioFormat = GotooL10n.text(
            "menu.view.inspectorRatioFormat", defaultValue: "Right Inspector Ratio %@", comment: "Right inspector ratio menu item format")
        for (label, ratio) in ratioPresets {
            let item = makeItem(String(format: inspectorRatioFormat, label), #selector(setInspectorRatioMenuItem(_:)))
            item.representedObject = NSNumber(value: Double(ratio))
            resizeInspectorMenu.addItem(item)
        }
        resizeInspectorMenu.addItem(.separator())
        resizeInspectorMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.equalizeContentSplit", defaultValue: "Equalize Right Split", comment: "Equalize right split menu item"),
                #selector(equalizeContentSplitMenuItem)))
        resizeInspectorMenu.addItem(.separator())
        resizeInspectorMenu.addItem(
            makeItem(
                GotooL10n.text(
                    "menu.view.inspectorCompactMin", defaultValue: "Minimum Width",
                    comment: "Set right inspector to minimum width menu item"),
                #selector(setInspectorCompactMinMenuItem)))
        resizeInspectorMenu.addItem(
            makeItem(
                GotooL10n.text(
                    "menu.view.inspectorOptimalWidth", defaultValue: "Optimal Width",
                    comment: "Set right inspector to optimal width menu item"),
                #selector(setInspectorOptimalWidthMenuItem)))
        let resizeInspectorMenuItem = NSMenuItem(title: resizeInspectorTitle, action: nil, keyEquivalent: "")
        resizeInspectorMenuItem.submenu = resizeInspectorMenu
        viewMenu.addItem(resizeInspectorMenuItem)
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.toggleRightPlugin", defaultValue: "Show/Hide Right Plugin", comment: "Toggle right panel plugin menu item"),
                #selector(toggleRightPlugin), key: "p", mods: [.command, .option], actionID: .toggleRightPlugin))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.toggleRightTerminal", defaultValue: "Show/Hide Right Terminal", comment: "Toggle right terminal menu item"),
                #selector(toggleRightTerminal), key: "`", mods: [.control, .shift], actionID: .toggleRightTerminal))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.toggleStash", defaultValue: "Show/Hide Stash Shelf", comment: "Toggle stash shelf menu item"), #selector(toggleStash),
                key: "s", mods: [.command, .shift], actionID: .toggleStash))
        viewMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.toggleHidden", defaultValue: "Show/Hide Hidden Files", comment: "Toggle hidden files menu item"),
                #selector(toggleHidden), key: ".", mods: [.command, .shift], actionID: .toggleHidden))
        viewMenu.addItem(.separator())

        sortSubMenu.removeAllItems()
        sortKeyMenuItems.removeAll()
        folderPlacementMenuItems.removeAll()
        groupByMenuItems.removeAll()
        sortSubMenu.autoenablesItems = false
        sortSubMenu.delegate = self

        let sortActionMap: [SortKey: ShortcutActionID] = [
            .name: .sortByName,
            .kind: .sortByKind,
            .date: .sortByDate,
            .size: .sortBySize,
        ]
        for key in SortKey.allCases {
            let item = makeItem(key.localizedTitle, #selector(sortByMenuItem(_:)), actionID: sortActionMap[key])
            item.representedObject = key.rawValue
            item.image = NSImage(systemSymbolName: key.symbolName, accessibilityDescription: key.localizedTitle)
            sortKeyMenuItems.append((key, item))
            sortSubMenu.addItem(item)
        }
        sortSubMenu.addItem(.separator())
        let ascItem = makeItem(SortKey.name.ascendingLabel, #selector(sortDirectionMenuItem(_:)))
        ascItem.tag = 1
        sortAscMenuItem = ascItem
        sortSubMenu.addItem(ascItem)

        let descItem = makeItem(SortKey.name.descendingLabel, #selector(sortDirectionMenuItem(_:)))
        descItem.tag = 0
        sortDescMenuItem = descItem
        sortSubMenu.addItem(descItem)

        sortSubMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.toggleSortDirection", defaultValue: "Reverse Sort Order", comment: "Reverse sort order menu item"),
                #selector(toggleSortDirection), key: "r", mods: [.control, .command], actionID: .toggleSortDirection))
        sortSubMenu.addItem(.separator())

        let folderPlacementTitle = GotooL10n.text("menu.view.folderPlacement", defaultValue: "Folder Placement", comment: "Folder placement submenu title")
        let placeParent = NSMenuItem(title: folderPlacementTitle, action: nil, keyEquivalent: "")
        let placeSub = NSMenu(title: folderPlacementTitle)
        for fp in FolderPlacement.allCases {
            let fi = makeItem(fp.localizedTitle, #selector(folderPlacementMenuItem(_:)))
            fi.representedObject = fp.rawValue
            folderPlacementMenuItems.append((fp, fi))
            placeSub.addItem(fi)
        }
        placeParent.submenu = placeSub
        sortSubMenu.addItem(placeParent)

        sortSubMenu.addItem(.separator())
        let remItem = makeItem(
            GotooL10n.text("menu.view.rememberFolderSort", defaultValue: "Remember Sort per Folder", comment: "Remember sort per folder menu item"),
            #selector(toggleRememberFolderSort))
        rememberFolderSortMenuItem = remItem
        sortSubMenu.addItem(remItem)
        sortSubMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.saveSortAsDefault", defaultValue: "Use Current Sort as Default", comment: "Save current sort as default menu item"),
                #selector(saveCurrentSortAsDefault)))
        let resetSortItem = makeItem(
            GotooL10n.text("menu.view.resetFolderSort", defaultValue: "Reset Folder to Default Sort", comment: "Reset folder sort menu item"),
            #selector(resetFolderSortToDefault))
        resetFolderSortMenuItem = resetSortItem
        sortSubMenu.addItem(resetSortItem)

        let sortMenuItem = NSMenuItem(
            title: GotooL10n.text("menu.view.sort", defaultValue: "Sort By", comment: "Sort submenu title"), action: nil, keyEquivalent: "")
        sortMenuItem.submenu = sortSubMenu
        viewMenu.addItem(sortMenuItem)

        groupSubMenu.removeAllItems()
        groupSubMenu.delegate = self
        for g in GroupByKey.allCases {
            let groupActionID: ShortcutActionID?
            let groupKey: String
            let groupMods: NSEvent.ModifierFlags
            switch g {
            case .none:
                groupActionID = .groupByNone
                groupKey = "0"
                groupMods = [.control, .option, .command]
            case .kind:
                groupActionID = .groupByKind
                groupKey = "1"
                groupMods = [.control, .option, .command]
            case .dateAdded:
                groupActionID = .groupByDateAdded
                groupKey = "2"
                groupMods = [.control, .option, .command]
            default:
                groupActionID = nil
                groupKey = ""
                groupMods = []
            }
            let gi = makeItem(
                g.localizedTitle,
                #selector(groupByMenuItem(_:)),
                key: groupKey,
                mods: groupMods,
                actionID: groupActionID
            )
            gi.representedObject = g.rawValue
            gi.image = NSImage(systemSymbolName: g.symbolName, accessibilityDescription: g.localizedTitle)
            groupByMenuItems.append((g, gi))
            groupSubMenu.addItem(gi)
        }
        groupSubMenu.addItem(.separator())
        groupSubMenu.addItem(
            makeItem(
                GotooL10n.text("menu.view.toggleGroupByKind", defaultValue: "Group / Ungroup by Kind", comment: "Toggle group by kind menu item"),
                #selector(toggleGroupByKind), key: "g", mods: [.control, .command], actionID: .toggleGroupByKind))

        let groupMenuItem = NSMenuItem(
            title: GotooL10n.text("menu.view.group", defaultValue: "Group By", comment: "Group submenu title"), action: nil, keyEquivalent: "")
        groupMenuItem.submenu = groupSubMenu
        viewMenu.addItem(groupMenuItem)

        viewMenu.addItem(.separator())

        let viewOptionsItem = makeItem(
            GotooL10n.text("menu.view.showViewOptions", defaultValue: "Show View Options", comment: "Show view options menu item"),
            #selector(toggleViewOptions),
            key: "j",
            mods: [.command],
            actionID: .showViewOptions
        )
        viewMenu.addItem(viewOptionsItem)

        viewMenu.addItem(.separator())

        let darkItem = makeItem(
            GotooL10n.text("menu.view.toggleDarkMode", defaultValue: "Toggle Dark Mode", comment: "Toggle dark mode menu item"), #selector(toggleDarkMode),
            key: "d", mods: [.command, .shift], actionID: .toggleDarkMode)
        viewMenu.addItem(darkItem)

        let themeMenuItem = NSMenuItem(
            title: GotooL10n.text("menu.view.themeAndAppearance", defaultValue: "Theme & Appearance", comment: "Theme submenu title"), action: nil,
            keyEquivalent: "")
        themeSubMenu.delegate = self
        themeSubMenu.removeAllItems()
        themePresetMenuItems.removeAll()
        appearanceMenuItems.removeAll()
        for (idx, preset) in ThemePreset.allCases.enumerated() {
            let ti = makeItem(preset.localizedTitle, #selector(selectThemePreset(_:)))
            ti.tag = idx
            themeSubMenu.addItem(ti)
            themePresetMenuItems.append((preset, ti))
        }
        themeSubMenu.addItem(.separator())
        let appearanceFormat = GotooL10n.text("menu.view.appearanceFormat", defaultValue: "Appearance: %@", comment: "Appearance menu item format")
        for (idx, appMode) in AppearanceMode.allCases.enumerated() {
            let ai = makeItem(String(format: appearanceFormat, appMode.localizedTitle), #selector(selectAppearance(_:)))
            ai.tag = idx
            themeSubMenu.addItem(ai)
            appearanceMenuItems.append((appMode, ai))
        }
        themeMenuItem.submenu = themeSubMenu
        viewMenu.addItem(themeMenuItem)

        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // 4. Go menu
        let goMenuItem = NSMenuItem()
        let goMenu = NSMenu(title: GotooL10n.text("menu.go", defaultValue: "Go", comment: "Go menu title"))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.back", defaultValue: "Back", comment: "Back menu item"), #selector(goBack), key: "[", mods: [.command],
                actionID: .goBack))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.forward", defaultValue: "Forward", comment: "Forward menu item"), #selector(goForward), key: "]", mods: [.command],
                actionID: .goForward))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.enclosingFolder", defaultValue: "Enclosing Folder", comment: "Enclosing folder menu item"), #selector(goUp),
                key: "\u{F700}", mods: [.command], actionID: .goUp))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.refresh", defaultValue: "Refresh", comment: "Refresh menu item"), #selector(refresh), key: "r", mods: [.command],
                actionID: .refresh))
        goMenu.addItem(.separator())
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.home", defaultValue: "Home", comment: "Home menu item"), #selector(goHome), key: "h", mods: [.command, .shift],
                actionID: .goHome))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.bookmarks", defaultValue: "Bookmarks", comment: "Bookmarks workspace menu item"), #selector(openBookmarks), key: "b",
                mods: [.command, .option], actionID: .openBookmarks))
        goMenu.addItem(
            makeItem(
                GotooL10n.text(
                    "menu.go.globalBookmarkCapture",
                    defaultValue: "Enable Global Bookmark Capture (⌃⌥⌘B)",
                    comment: "Toggle opt-in global bookmark capture hotkey"
                ),
                #selector(toggleGlobalBookmarkCapture)
            ))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.desktop", defaultValue: "Desktop", comment: "Desktop menu item"), #selector(goDesktop), key: "d",
                mods: [.command, .option, .shift], actionID: .goDesktop))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.documents", defaultValue: "Documents", comment: "Documents menu item"), #selector(goDocuments), key: "o",
                mods: [.command, .shift], actionID: .goDocuments))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.downloads", defaultValue: "Downloads", comment: "Downloads menu item"), #selector(goDownloads), key: "l",
                mods: [.command, .option], actionID: .goDownloads))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.applications", defaultValue: "Applications", comment: "Applications menu item"), #selector(goApplications), key: "a",
                mods: [.command, .shift], actionID: .goApplications))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.utilities", defaultValue: "Utilities", comment: "Utilities menu item"), #selector(goUtilities), key: "u",
                mods: [.command, .shift], actionID: .goUtilities))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.computer", defaultValue: "Computer", comment: "Computer menu item"), #selector(goComputer), key: "c",
                mods: [.command, .shift], actionID: .goComputer))
        goMenu.addItem(makeItem(GotooL10n.text("menu.go.trash", defaultValue: "Trash", comment: "Trash menu item"), #selector(goTrash)))
        goMenu.addItem(.separator())
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.editPath", defaultValue: "Edit Path", comment: "Edit path menu item"), #selector(focusPath), key: "l", mods: [.command],
                actionID: .focusPath))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.goToFolder", defaultValue: "Go to Folder…", comment: "Go to folder menu item"), #selector(openGoToFolder), key: "g",
                mods: [.command, .shift], actionID: .goToFolder))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.directoryHotlist", defaultValue: "Directory Hotlist…", comment: "Directory hotlist menu item"),
                #selector(openDirectoryHotlist), key: "d", mods: [.control], actionID: .openDirectoryHotlist))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.connectServer", defaultValue: "Connect to Server…", comment: "Connect to server menu item"), #selector(connectServer),
                key: "k", mods: [.command, .shift], actionID: .connectServer))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.connectCloudDrive", defaultValue: "Connect to Cloud Drive…", comment: "Connect to cloud drive menu item"),
                #selector(connectCloudDrive), key: "k", mods: [.command, .option, .shift], actionID: .connectCloudDrive))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.ejectTempDisks", defaultValue: "Eject Temporary Disks", comment: "Eject temporary disks menu item"),
                #selector(ejectAllAppDiskImages), key: "e", mods: [.command, .shift], actionID: .ejectAllAppDiskImages))
        goMenu.addItem(
            makeItem(
                GotooL10n.text("menu.go.commandPalette", defaultValue: "Command Palette (Go to Anything)", comment: "Command palette menu item"),
                #selector(openPalette), key: "k", mods: [.command], actionID: .commandPalette))
        goMenuItem.submenu = goMenu
        mainMenu.addItem(goMenuItem)

        // 5. Tools menu
        let toolsMenuItem = NSMenuItem()
        let toolsMenu = NSMenu(title: GotooL10n.text("menu.tools", defaultValue: "Tools", comment: "Tools menu title"))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.openTerminal", defaultValue: "Open Terminal Here", comment: "Open terminal here menu item"), #selector(openTerminal),
                key: "`", mods: [.control], actionID: .openTerminal))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.newTerminalTab", defaultValue: "New Terminal Tab", comment: "New terminal tab menu item"),
                #selector(newTerminalSession), key: "t", mods: [.control, .shift], actionID: .newTerminalSession))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.closeTerminalTab", defaultValue: "Close Terminal Tab", comment: "Close terminal tab menu item"),
                #selector(closeTerminalSession), key: "w", mods: [.control, .shift], actionID: .closeTerminalSession))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.sshQuickConnect", defaultValue: "SSH Quick Connect…", comment: "SSH quick connect menu item"),
                #selector(sshQuickConnect), key: "s", mods: [.control, .shift], actionID: .sshQuickConnect))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.openExternalTerminal", defaultValue: "Open in External Terminal", comment: "Open in external terminal menu item"),
                #selector(openExternalTerminal)))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.refreshTailscale", defaultValue: "Refresh Tailscale Servers", comment: "Refresh Tailscale servers menu item"),
                #selector(refreshTailscale)))
        toolsMenu.addItem(.separator())
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.taskQueue", defaultValue: "Task Queue", comment: "Task queue menu item"), #selector(showTasks), key: "l",
                mods: [.command, .shift], actionID: .showTasks))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.calcHash", defaultValue: "Calculate File Hash…", comment: "Calculate file hash menu item"), #selector(calcHash),
                key: "h", mods: [.command, .option, .shift], actionID: .calcHash))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.convertMedia", defaultValue: "Convert & Shrink…", comment: "Convert and shrink menu item"),
                #selector(convertImages)))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.rotateImageLeft", defaultValue: "Rotate Selected Images Left 90°", comment: "Rotate images left menu item"),
                #selector(rotateImageLeft)))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.rotateImageRight", defaultValue: "Rotate Selected Images Right 90°", comment: "Rotate images right menu item"),
                #selector(rotateImageRight)))
        toolsMenu.addItem(
            makeItem(GotooL10n.text("menu.tools.syncSelect", defaultValue: "Dual-Pane Sync Select…", comment: "Sync select menu item"), #selector(syncSelect)))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.folderSync", defaultValue: "Folder Sync Studio…", comment: "Folder sync studio menu item"),
                #selector(showFolderSync), key: "s", mods: [.command, .option, .shift], actionID: .folderSync))
        toolsMenu.addItem(.separator())
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.aiOrganize", defaultValue: "AI Organize Current Folder…", comment: "AI organize menu item"),
                #selector(aiOrganizeFolder), key: "o", mods: [.command, .option], actionID: .aiOrganize))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.tidyDownloads", defaultValue: "Tidy Downloads…", comment: "Tidy Downloads menu item"),
                #selector(tidyDownloads), key: "t", mods: [.command, .option, .shift], actionID: .tidyDownloads))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.aiDedupe", defaultValue: "Visual & Byte Dedupe Studio…", comment: "AI dedupe studio menu item"),
                #selector(aiDedupeStudio), key: "u", mods: [.command, .option], actionID: .aiDedupe))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.aiAutoInbox", defaultValue: "AI Auto-Inbox…", comment: "AI auto-inbox menu item"), #selector(aiAutoInbox), key: "i",
                mods: [.command, .option, .shift], actionID: .aiAutoInbox))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.aiTimeline", defaultValue: "Action Timeline (Time-Travel Undo)…", comment: "AI timeline menu item"),
                #selector(aiTimeline), key: "t", mods: [.command, .option], actionID: .aiTimeline))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.smartClean", defaultValue: "Smart Clean…", comment: "Smart Clean menu item"),
                #selector(showSmartClean), key: "k", mods: [.command, .option], actionID: .smartClean))
        toolsMenu.addItem(.separator())
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.saveWorkspace", defaultValue: "Save Current Workspace…", comment: "Save workspace menu item"),
                #selector(saveWorkspace)))
        toolsMenu.addItem(
            makeItem(
                GotooL10n.text("menu.tools.saveTabGroup", defaultValue: "Save Current Tab Group…", comment: "Save tab group menu item"), #selector(saveTabGroup)
            ))
        toolsMenuItem.submenu = toolsMenu
        mainMenu.addItem(toolsMenuItem)

        // 6. Window menu
        let winMenuItem = NSMenuItem()
        let winMenu = NSMenu(title: GotooL10n.text("menu.window", defaultValue: "Window", comment: "Window menu title"))
        winMenu.addItem(
            makeItem(
                GotooL10n.text("menu.window.minimize", defaultValue: "Minimize", comment: "Minimize window menu item"),
                #selector(NSWindow.performMiniaturize(_:)), key: "m", mods: [.command], target: nil))
        winMenu.addItem(
            makeItem(
                GotooL10n.text("menu.window.zoom", defaultValue: "Zoom", comment: "Zoom window menu item"), #selector(NSWindow.performZoom(_:)), target: nil))
        winMenu.addItem(.separator())
        winMenu.addItem(
            makeItem(
                GotooL10n.text("menu.window.nextTab", defaultValue: "Next Tab", comment: "Next tab menu item"), #selector(nextTab), key: "]",
                mods: [.command, .shift], actionID: .nextTab))
        winMenu.addItem(
            makeItem(
                GotooL10n.text("menu.window.previousTab", defaultValue: "Previous Tab", comment: "Previous tab menu item"), #selector(previousTab), key: "[",
                mods: [.command, .shift], actionID: .previousTab))
        winMenu.addItem(
            makeItem(
                GotooL10n.text("menu.window.nextPaneTab", defaultValue: "Next Pane Tab", comment: "Next pane tab menu item"), #selector(nextPaneTab),
                key: "]", mods: [.command, .option], actionID: .nextPaneTab))
        winMenu.addItem(
            makeItem(
                GotooL10n.text("menu.window.previousPaneTab", defaultValue: "Previous Pane Tab", comment: "Previous pane tab menu item"),
                #selector(previousPaneTab), key: "[", mods: [.command, .option], actionID: .previousPaneTab))
        winMenu.addItem(.separator())
        winMenu.addItem(
            makeItem(
                GotooL10n.text("menu.window.duplicatePaneTab", defaultValue: "Duplicate Pane Tab", comment: "Duplicate active pane tab menu item"),
                #selector(duplicateActivePaneTab), key: "t", mods: [.control, .option], actionID: .duplicatePaneTab))
        winMenu.addItem(
            makeItem(
                GotooL10n.text("menu.window.togglePinPaneTab", defaultValue: "Pin / Unpin Pane Tab", comment: "Toggle pin on active pane tab menu item"),
                #selector(togglePinActivePaneTab), key: "p", mods: [.control, .option], actionID: .togglePinPaneTab))
        winMenu.addItem(
            makeItem(
                GotooL10n.text("menu.window.toggleLockPaneTab", defaultValue: "Lock / Unlock Pane Tab", comment: "Toggle lock on active pane tab menu item"),
                #selector(toggleLockActivePaneTab), key: "l", mods: [.control, .option], actionID: .toggleLockPaneTab))
        winMenu.addItem(.separator())
        let workspaceMenuItem = NSMenuItem(
            title: GotooL10n.text("menu.window.workspaces", defaultValue: "Workspaces", comment: "Workspaces submenu title"),
            action: nil,
            keyEquivalent: ""
        )
        let workspaceSubmenu = NSMenu(title: workspaceMenuItem.title)
        workspaceSubmenu.addItem(
            makeItem(
                GotooL10n.text("menu.window.previousWorkspace", defaultValue: "Previous Workspace", comment: "Previous workspace menu item"),
                #selector(previousWorkspace), key: "[", mods: [.control, .option], actionID: .previousWorkspace))
        workspaceSubmenu.addItem(
            makeItem(
                GotooL10n.text("menu.window.nextWorkspace", defaultValue: "Next Workspace", comment: "Next workspace menu item"),
                #selector(nextWorkspace), key: "]", mods: [.control, .option], actionID: .nextWorkspace))
        workspaceSubmenu.addItem(.separator())
        let switchWorkspaceActions: [ShortcutActionID] = [
            .switchWorkspace1,
            .switchWorkspace2,
            .switchWorkspace3,
            .switchWorkspace4,
            .switchWorkspace5,
            .switchWorkspace6,
            .switchWorkspace7,
            .switchWorkspace8,
            .switchWorkspace9,
        ]
        let switchWorkspaceFormat = GotooL10n.text(
            "menu.window.switchWorkspaceSlotFormat",
            defaultValue: "Switch to Workspace %d",
            comment: "Switch to saved workspace slot menu item format"
        )
        for (idx, actionID) in switchWorkspaceActions.enumerated() {
            let item = makeItem(
                String(format: switchWorkspaceFormat, idx + 1),
                #selector(switchWorkspaceBySlot(_:)),
                key: "\(idx + 1)",
                mods: [.control, .option],
                actionID: actionID
            )
            item.tag = idx
            workspaceSubmenu.addItem(item)
        }
        workspaceMenuItem.submenu = workspaceSubmenu
        winMenu.addItem(workspaceMenuItem)
        winMenu.addItem(.separator())
        winMenu.addItem(
            makeItem(
                GotooL10n.text("menu.window.protocolTranscript", defaultValue: "Protocol Transcript", comment: "Protocol Transcript window menu item"),
                #selector(showProtocolTranscript(_:))))
        winMenu.addItem(.separator())
        winMenu.addItem(
            makeItem(
                GotooL10n.text("menu.window.bringAllToFront", defaultValue: "Bring All to Front", comment: "Bring all to front menu item"),
                #selector(NSApplication.arrangeInFront(_:)), target: app))
        winMenuItem.submenu = winMenu
        mainMenu.addItem(winMenuItem)
        app.windowsMenu = winMenu

        // 7. 帮助菜单
        let helpMenuItem = NSMenuItem()
        let helpMenu = NSMenu(title: GotooL10n.text("menu.help.title", defaultValue: "Help", comment: "Help menu title"))
        helpMenu.addItem(
            makeItem(
                GotooL10n.text("menu.help.setupGuide", defaultValue: "Setup Guide…", comment: "Setup guide menu item"),
                #selector(openWelcomeWindow)))
        helpMenu.addItem(.separator())
        helpMenu.addItem(
            makeItem(
                GotooL10n.text("menu.help.documentation", defaultValue: "Gotoo Documentation", comment: "Documentation menu item"), #selector(openDocumentation)
            ))
        helpMenu.addItem(
            makeItem(
                GotooL10n.text("menu.help.reportIssue", defaultValue: "Report Issue (GitHub Issues)…", comment: "GitHub Issues menu item"),
                #selector(openGitHubIssues)))
        helpMenu.addItem(.separator())
        helpMenu.addItem(
            makeItem(
                GotooL10n.text("menu.help.exportDiagnostics", defaultValue: "Export Diagnostics…", comment: "Export diagnostics menu item"),
                #selector(exportDiagnostics)))
        helpMenu.addItem(
            makeItem(
                GotooL10n.text("menu.help.openDataDirectory", defaultValue: "Open Data Directory", comment: "Open data directory menu item"),
                #selector(openDataDirectory)))
        helpMenuItem.submenu = helpMenu
        mainMenu.addItem(helpMenuItem)
        app.helpMenu = helpMenu

        app.mainMenu = mainMenu
        applyShortcuts(from: state.settings)
    }

    public func applyShortcuts(from settings: UserSettings) {
        for (actionID, item) in shortcutMenuItems {
            let binding = ShortcutRegistry.effectiveBinding(
                for: actionID,
                preset: settings.shortcutPreset,
                custom: settings.customShortcuts
            )
            item.keyEquivalent = binding.menuKeyEquivalent
            item.keyEquivalentModifierMask = binding.modifierFlags
        }
    }

    private func makeItem(
        _ title: String,
        _ action: Selector,
        key: String = "",
        mods: NSEvent.ModifierFlags = [],
        target: AnyObject? = nil,
        actionID: ShortcutActionID? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = target ?? self
        if target == nil && action == #selector(NSWindow.performMiniaturize(_:)) { item.target = nil }
        if target == nil && action == #selector(NSWindow.performZoom(_:)) { item.target = nil }
        if let actionID {
            shortcutMenuItems[actionID] = item
        }
        return item
    }

    // MARK: - 文本输入响应链检查

    private var activeFirstResponder: NSResponder? {
        firstResponderOverrideForTesting ?? NSApp.keyWindow?.firstResponder
    }

    private var isTerminalFocused: Bool {
        activeFirstResponder is TerminalCanvasView
    }

    private var isPluginWebViewFocused: Bool {
        guard let view = activeFirstResponder as? NSView else { return false }
        return Self.isResponderInsideVisiblePluginWebView(view)
    }

    internal static func isResponderInsideVisiblePluginWebView(_ view: NSView) -> Bool {
        var cursor: NSView? = view
        while let current = cursor {
            if current is PluginWebViewHost {
                return !current.isHiddenOrHasHiddenAncestor
            }
            cursor = current.superview
        }
        return false
    }

    private var isEditingText: Bool {
        guard let responder = activeFirstResponder else { return false }
        return responder is NSTextView || responder is NSTextField || responder is TerminalCanvasView || isPluginWebViewFocused
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        let currentState = activeState
        let settings = currentState.settings
        let activePane = currentState.activePane
        let currentSort = activePane?.sortKey ?? settings.defaultSortKey
        let currentAsc = activePane?.sortAscending ?? settings.defaultSortAscending
        let currentGroup = activePane?.groupBy ?? settings.defaultGroupBy

        if menu === sortSubMenu {
            for (k, item) in sortKeyMenuItems {
                item.state = (k == currentSort) ? .on : .off
            }
            sortAscMenuItem?.title = currentSort.ascendingLabel
            sortAscMenuItem?.state = currentAsc ? .on : .off
            sortDescMenuItem?.title = currentSort.descendingLabel
            sortDescMenuItem?.state = !currentAsc ? .on : .off
            for (fp, item) in folderPlacementMenuItems {
                item.state = (fp == settings.folderPlacement) ? .on : .off
            }
            rememberFolderSortMenuItem?.state = settings.rememberFolderSort ? .on : .off
            if let pane = activePane {
                resetFolderSortMenuItem?.isEnabled = settings.hasCustomSortPreference(for: pane.currentURL)
            } else {
                resetFolderSortMenuItem?.isEnabled = false
            }
        } else if menu === groupSubMenu {
            for (g, item) in groupByMenuItems {
                item.state = (g == currentGroup) ? .on : .off
            }
        } else if menu === layoutSubMenu {
            let activeTab = currentState.activeTab
            let currentLayout = activeTab?.customSplitTree == nil ? activeTab?.layout : nil
            for (layout, item) in layoutMenuItems {
                item.state = (layout == currentLayout) ? .on : .off
            }
        } else if menu === themeSubMenu {
            for (preset, item) in themePresetMenuItems {
                item.state = (preset == settings.themePreset) ? .on : .off
            }
            for (appMode, item) in appearanceMenuItems {
                item.state = (appMode == settings.appearanceMode) ? .on : .off
            }
        } else if menu === sidebarSectionsSubMenu {
            for (sec, item) in sidebarSectionMenuItems {
                item.state = state.isSidebarSectionVisible(sec) ? .on : .off
            }
            let hiddenCount = state.settings.hiddenSidebarItemIDs.count
            showHiddenSidebarItemsMenuItem?.title =
                hiddenCount > 0
                ? String(
                    format: GotooL10n.text(
                        "menu.view.showHiddenSidebarItemsCount",
                        defaultValue: "Show Hidden Items (%d)",
                        comment: "Show hidden sidebar items menu item with count"
                    ),
                    hiddenCount
                )
                : GotooL10n.text("menu.view.showHiddenSidebarItems", defaultValue: "Show Hidden Items", comment: "Show hidden sidebar items menu item")
            showHiddenSidebarItemsMenuItem?.state = state.settings.showHiddenSidebarItems ? .on : .off
            unhideAllSidebarItemsMenuItem?.title =
                hiddenCount > 0
                ? String(
                    format: GotooL10n.text(
                        "menu.view.unhideAllSidebarItemsCount",
                        defaultValue: "Restore All Hidden Items (%d)",
                        comment: "Restore all hidden sidebar items menu item with count"
                    ),
                    hiddenCount
                )
                : GotooL10n.text(
                    "menu.view.unhideAllSidebarItems", defaultValue: "Restore All Hidden Items", comment: "Restore all hidden sidebar items menu item")
            unhideAllSidebarItemsMenuItem?.isEnabled = hiddenCount > 0
        }
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let action = menuItem.action else { return true }
        if action == #selector(toggleDarkMode) {
            menuItem.title =
                state.resolvedTheme.isDark
                ? GotooL10n.text("menu.view.switchToLightMode", defaultValue: "Switch to Light Mode", comment: "Switch to light mode menu item")
                : GotooL10n.text("menu.view.switchToDarkMode", defaultValue: "Switch to Dark Mode", comment: "Switch to dark mode menu item")
            return true
        }
        if action == #selector(toggleGlobalBookmarkCapture) {
            menuItem.state =
                (state.settings.enableGlobalBookmarkCapture && GlobalBookmarkCaptureService.shared.isRegistered)
                ? .on
                : .off
            return true
        }

        let editing = isEditingText
        let currentState = activeState
        let pane = currentState.activePane
        let sel = pane?.selectedEntries ?? []
        let hasSel = !sel.isEmpty

        if action == #selector(smartUndo) {
            let baseUndo = GotooL10n.text("menu.edit.undo", defaultValue: "Undo", comment: "Undo menu item")
            if editing && !isTerminalFocused {
                menuItem.title = baseUndo
                return true
            }
            if isTerminalFocused {
                menuItem.title = baseUndo
                return false
            }
            if currentState.undoService.isOperationInFlight {
                if currentState.undoService.inFlightOperation == .undo {
                    menuItem.title = GotooL10n.text(
                        "menu.edit.undoing",
                        defaultValue: "Undoing…",
                        comment: "Undo in-progress menu item"
                    )
                } else {
                    menuItem.title = baseUndo
                }
                return false
            }
            if currentState.activePane?.isShowingBookmarks == true,
                let bookmarkUndoTitle = currentState.nextUndoBookmarkRemovalTitle
            {
                menuItem.title = String(
                    format: GotooL10n.text("menu.edit.undoNamed", defaultValue: "Undo \"%@\"", comment: "Undo named action menu item"),
                    bookmarkUndoTitle
                )
                return true
            }
            if let title = currentState.undoService.nextUndoTitle {
                menuItem.title = String(
                    format: GotooL10n.text("menu.edit.undoNamed", defaultValue: "Undo \"%@\"", comment: "Undo named action menu item"),
                    title
                )
                return currentState.undoService.canUndo
            }
            if let bookmarkUndoTitle = currentState.nextUndoBookmarkRemovalTitle {
                menuItem.title = String(
                    format: GotooL10n.text("menu.edit.undoNamed", defaultValue: "Undo \"%@\"", comment: "Undo named action menu item"),
                    bookmarkUndoTitle
                )
                return true
            }
            menuItem.title = baseUndo
            return false
        }
        if action == #selector(smartRedo) {
            let baseRedo = GotooL10n.text("menu.edit.redo", defaultValue: "Redo", comment: "Redo menu item")
            if editing && !isTerminalFocused {
                menuItem.title = baseRedo
                return true
            }
            if isTerminalFocused {
                menuItem.title = baseRedo
                return false
            }
            if currentState.undoService.isOperationInFlight {
                if currentState.undoService.inFlightOperation == .redo {
                    menuItem.title = GotooL10n.text(
                        "menu.edit.redoing",
                        defaultValue: "Redoing…",
                        comment: "Redo in-progress menu item"
                    )
                } else {
                    menuItem.title = baseRedo
                }
                return false
            }
            if let title = currentState.undoService.nextRedoTitle {
                menuItem.title = String(
                    format: GotooL10n.text("menu.edit.redoNamed", defaultValue: "Redo \"%@\"", comment: "Redo named action menu item"),
                    title
                )
            } else {
                menuItem.title = baseRedo
            }
            return currentState.undoService.canRedo
        }

        if isTerminalFocused {
            let terminalBlockedActions: Set<Selector> = [
                #selector(putBackFromTrash),
                #selector(moveToTrash),
                #selector(deleteDirectly),
                #selector(smartCut),
                #selector(moveHere),
                #selector(duplicateSelected),
                #selector(renameSelected),
                #selector(batchRename),
            ]
            if terminalBlockedActions.contains(action) {
                return false
            }
            if action == #selector(smartCopy) {
                return (NSApp.keyWindow?.firstResponder as? TerminalCanvasView)?.hasSelection ?? false
            }
            if action == #selector(smartPaste) {
                return NSPasteboard.general.string(forType: .string)?.isEmpty == false
            }
        }

        if isPluginWebViewFocused {
            let pluginBlockedActions: Set<Selector> = [
                #selector(putBackFromTrash),
                #selector(moveToTrash),
                #selector(deleteDirectly),
                #selector(moveHere),
                #selector(duplicateSelected),
                #selector(renameSelected),
                #selector(batchRename),
            ]
            if pluginBlockedActions.contains(action) {
                return false
            }
        }

        if action == #selector(smartCopy) || action == #selector(smartCut) || action == #selector(smartSelectAll) {
            if editing { return true }
            if action == #selector(smartSelectAll) {
                return !(pane?.entries.isEmpty ?? true)
            }
            return hasSel
        }
        if action == #selector(smartPaste) {
            if editing { return true }
            return currentState.clipboardService.hasPasteableContent
        }

        if action == #selector(quickLook) || action == #selector(openQuickFilter) {
            if action == #selector(quickLook) {
                if activeController?.isInWindowPeekVisible == true {
                    return true
                }
                if let keyWin = NSApp.keyWindow,
                    GotooWindowManager.shared.allControllers.contains(where: { $0.isPeekWindow(keyWin) })
                        || mainController?.isPeekWindow(keyWin) == true
                {
                    return true
                }
            }
            if editing { return false }
            if let keyWin = NSApp.keyWindow {
                let isManagedMainWin = GotooWindowManager.shared.controller(for: keyWin) != nil || keyWin === mainController?.window
                if !isManagedMainWin || keyWin.attachedSheet != nil {
                    return false
                }
                if let resp = keyWin.firstResponder,
                    resp is NSButton || resp is NSPopUpButton || resp is NSSearchField || resp is NSComboBox
                {
                    return false
                }
            }
            if action == #selector(quickLook) { return hasSel }
            return pane != nil
        }

        if action == #selector(systemQuickLook) {
            if editing { return false }
            return hasSel
        }

        switch action {
        case #selector(showInfo):
            menuItem.title =
                sel.count > 1
                ? String(
                    format: GotooL10n.text("menu.file.getInfoMultiple", defaultValue: "Get Info (%d Items)", comment: "Get info for multiple items"),
                    sel.count
                )
                : GotooL10n.text("menu.file.getInfo", defaultValue: "Get Info", comment: "Get info menu item")
            if !sel.isEmpty { return true }
            return pane?.currentURL.isFileURL == true && pane?.activeServerID == nil && pane?.activeCloudAccountID == nil
        case #selector(showInspector):
            return activeController != nil
        case #selector(putBackFromTrash):
            guard hasSel, pane?.activeServerID == nil, pane?.activeCloudAccountID == nil else { return false }
            return sel.allSatisfy { !$0.isRemote && FileService.isTrashDirectory($0.url.deletingLastPathComponent()) }
        case #selector(moveToTrash):
            guard hasSel else { return false }
            if pane?.activeServerID != nil || pane?.activeCloudAccountID != nil { return true }
            return sel.contains { $0.isRemote || !FileService.isTrashDirectory($0.url.deletingLastPathComponent()) }
        case #selector(openSelected),
            #selector(deleteDirectly),
            #selector(newFolderWithSelection),
            #selector(compressSelected),
            #selector(compressWithOptions),
            #selector(deselectAll),
            #selector(invertSelection),
            #selector(selectSameType),
            #selector(duplicateSelected),
            #selector(batchRename):
            if action == #selector(batchRename) { return sel.count > 1 }
            return hasSel
        case #selector(renameSelected):
            return sel.count == 1
        case #selector(toggleFlatView):
            guard let pane else {
                menuItem.state = .off
                return false
            }
            menuItem.state = pane.isFlatViewActive ? .on : .off
            return pane.isLocalDirectoryPane
        case #selector(toggleFlatViewSelectedFolders):
            guard let pane, pane.isLocalDirectoryPane else {
                menuItem.state = .off
                return false
            }
            let isSelectedFlat = pane.isFlatViewActive && (pane.flatViewState?.scope.isSelectedFolders == true)
            menuItem.state = isSelectedFlat ? .on : .off
            if isSelectedFlat { return true }
            return sel.contains { $0.isDirectory && !$0.isPackage && !$0.isRemote && $0.url.isFileURL }
        case #selector(stepInspectorWidthMenuItem(_:)),
            #selector(setInspectorRatioMenuItem(_:)),
            #selector(equalizeContentSplitMenuItem):
            return activeController?.isRightPanelVisible == true
        case #selector(shareSelected):
            return sel.contains { !$0.isRemote && $0.url.isFileURL }
        case #selector(airDropSelected):
            return !QuickActionsService.airDropEligibleURLs(from: sel).isEmpty
        case #selector(showQuickActionsBar):
            return !QuickActionsService.localMaterializedURLs(from: sel).isEmpty
        case #selector(showOriginal):
            guard sel.count == 1, let first = sel.first, !first.isRemote else { return false }
            return first.isSymlink || FileService.isAliasFile(at: first.url)
        case #selector(makeSymlink):
            guard let pane, pane.isLocalDirectoryPane else { return false }
            return sel.contains { !$0.isRemote && !$0.isArchiveMember && $0.url.isFileURL }
        case #selector(makeHardlink):
            guard let pane, pane.isLocalDirectoryPane else { return false }
            return sel.contains { !$0.isRemote && !$0.isArchiveMember && $0.url.isFileURL && !$0.isDirectory }
        case #selector(editSymlinkTarget):
            guard let pane, pane.isLocalDirectoryPane,
                sel.count == 1,
                let first = sel.first,
                !first.isRemote,
                !first.isArchiveMember,
                first.url.isFileURL,
                first.isSymlink
            else {
                menuItem.title = GotooL10n.text(
                    "menu.file.editSymlinkTarget",
                    defaultValue: "Edit Symlink Target…",
                    comment: "Edit symlink target menu item"
                )
                return false
            }
            menuItem.title =
                first.isBrokenSymlink
                ? GotooL10n.text(
                    "menu.file.repairBrokenSymlink",
                    defaultValue: "Repair Broken Symlink…",
                    comment: "Repair broken symlink menu item"
                )
                : GotooL10n.text(
                    "menu.file.editSymlinkTarget",
                    defaultValue: "Edit Symlink Target…",
                    comment: "Edit symlink target menu item"
                )
            return true
        case #selector(extractSelected), #selector(extractToFolder), #selector(testSelectedArchives):
            return sel.contains { $0.isArchive && !$0.isRemote }
        case #selector(installSelectedPackages):
            return sel.contains { entry in
                guard !entry.isRemote, entry.url.isFileURL else { return false }
                guard AppInstallerService.isInstallablePackage(entry.url) else { return false }
                if AppInstallerService.isAppBundleURL(entry.url),
                    AppInstallerService.isURL(entry.url, insideDirectory: AppInstallerService.defaultApplicationsDirectory)
                {
                    return false
                }
                return true
            }
        case #selector(calcHash):
            return sel.contains(where: \.isHashableItem)
        case #selector(copyFileDetails), #selector(exportDirectoryListing):
            guard let pane else { return false }
            return !pane.selectedEntries.isEmpty || !pane.entries.isEmpty
        case #selector(convertImages):
            return sel.contains(where: \.isConvertibleMedia)
        case #selector(rotateImageLeft), #selector(rotateImageRight):
            return sel.contains { $0.isImage && !$0.isRemote }
        case #selector(moveHere):
            return currentState.clipboardService.hasItems
        case #selector(emptyTrash):
            return FileService.hasTrashItems()
        case #selector(goBack):
            return pane?.canGoBack == true
        case #selector(goForward):
            return pane?.canGoForward == true
        case #selector(goUp):
            guard let pane else { return false }
            if pane.activeCloudAccountID != nil { return pane.cloudBreadcrumbs.count > 1 }
            if pane.activeServerID != nil { return (pane.remotePath ?? "/") != "/" }
            return pane.currentURL.path != "/"
        case #selector(reopenClosedTab):
            return currentState.hasClosedTabsToReopen
        case #selector(newPaneTab):
            return currentState.activePane != nil
        case #selector(closeTab):
            if let keyWin = NSApp.keyWindow,
                GotooWindowManager.shared.controller(for: keyWin) == nil,
                keyWin !== mainController?.window
            {
                menuItem.title = GotooL10n.text("menu.file.closeWindow", defaultValue: "Close Window", comment: "Close window menu item")
                return true
            }
            if let activePane = currentState.activePane, activePane.paneTabs.count > 1 {
                menuItem.title = GotooL10n.text("menu.file.closeTab", defaultValue: "Close Tab", comment: "Close tab menu item")
                return true
            }
            if currentState.activeTab?.isMultiPane == true {
                menuItem.title = GotooL10n.text("menu.file.closePane", defaultValue: "Close Pane", comment: "Close active split pane menu item")
                return true
            }
            if currentState.tabs.count <= 1 {
                menuItem.title = GotooL10n.text("menu.file.closeWindow", defaultValue: "Close Window", comment: "Close window menu item")
                return true
            }
            menuItem.title = GotooL10n.text("menu.file.closeTab", defaultValue: "Close Tab", comment: "Close tab menu item")
            return true
        case #selector(closeWindow):
            return NSApp.keyWindow != nil || activeController != nil
        case #selector(closeWholeTab):
            return currentState.activeTab?.isMultiPane == true || currentState.tabs.count > 1
        case #selector(closeActivePane):
            return currentState.activeTab?.isMultiPane == true
        case #selector(copyToOtherPane):
            guard !editing else { return false }
            return activeController?.canTransferSelectedToOtherPane(isMove: false) == true
        case #selector(moveToOtherPane):
            guard !editing else { return false }
            return activeController?.canTransferSelectedToOtherPane(isMove: true) == true
        case #selector(nextTab), #selector(previousTab):
            return currentState.tabs.count > 1
        case #selector(nextPaneTab), #selector(previousPaneTab):
            return (currentState.activePane?.paneTabs.count ?? 0) > 1
        case #selector(duplicateActivePaneTab), #selector(togglePinActivePaneTab), #selector(toggleLockActivePaneTab):
            return pane != nil
        case #selector(nextWorkspace), #selector(previousWorkspace):
            return !currentState.settings.workspaces.isEmpty
        case #selector(switchWorkspaceBySlot(_:)):
            if (0..<ProjectHubItem.maxPinnedSlots).contains(menuItem.tag),
                activeController?.canOpenActiveHubPinnedSlot(menuItem.tag + 1) == true
            {
                return true
            }
            return currentState.settings.workspaces.indices.contains(menuItem.tag)
        case #selector(closeTerminalSession):
            return activeController?.canCloseEmbeddedTerminalTab == true
        case #selector(zoomInIcons), #selector(zoomOutIcons), #selector(resetIconZoom):
            return pane?.viewMode == .icons
        case #selector(toggleViewOptions):
            let isOpen = activeController?.isViewOptionsPanelVisible == true
            menuItem.title =
                isOpen
                ? GotooL10n.text("menu.view.hideViewOptions", defaultValue: "Hide View Options", comment: "Hide view options menu item")
                : GotooL10n.text("menu.view.showViewOptions", defaultValue: "Show View Options", comment: "Show view options menu item")
            return activeController != nil
        case #selector(zoomInText):
            return currentState.settings.textScale < 2.0 - 0.001
        case #selector(zoomOutText):
            return currentState.settings.textScale > 1.0 + 0.001
        case #selector(resetTextSize):
            return abs(currentState.settings.textScale - 1.0) > 0.001
        default:
            return true
        }
    }

    @objc private func smartUndo() {
        if isEditingText { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil); return }
        let currentState = activeState
        if (currentState.activePane?.isShowingBookmarks == true && currentState.canUndoBookmarkRemoval)
            || (!currentState.undoService.canUndo && currentState.canUndoBookmarkRemoval)
        {
            _ = currentState.undoLastBookmarkRemoval()
            return
        }
        activeController?.undoLastFileOp()
    }
    @objc private func smartRedo() {
        if isEditingText { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil); return }
        activeController?.redoLastFileOp()
    }
    @objc private func smartCopy() {
        if isEditingText { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil); return }
        activeController?.copySelected()
    }
    @objc private func smartCut() {
        if isEditingText { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil); return }
        activeController?.cutSelected()
    }
    @objc private func smartPaste() {
        if isEditingText { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil); return }
        activeController?.pasteHere(forceMove: false)
    }
    @objc private func smartSelectAll() {
        if isEditingText { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil); return }
        activeController?.selectAllEntries()
    }

    // MARK: - 菜单动作转发

    @objc private func openPreferences() { activeController?.showPreferences() }
    @objc private func newWindow() {
        let sourceFrame = activeController?.window?.frame
        let parentRoot = activeState.sharedParent ?? activeState
        let controller = GotooWindowManager.shared.createNewWindow(sourceFrame: sourceFrame, parent: parentRoot)
        if !controller.hasBootstrapped {
            controller.bootstrap()
        }
        if mainController == nil {
            mainController = controller
        }
    }
    @objc private func newTab() { activeController?.newTab() }
    @objc private func newPaneTab() { activeController?.newPaneTabInActivePane() }
    @objc private func reopenClosedTab() { activeController?.reopenClosedTab() }
    @objc private func closeTab() {
        if let keyWin = NSApp.keyWindow,
            GotooWindowManager.shared.controller(for: keyWin) == nil,
            keyWin !== mainController?.window
        {
            keyWin.performClose(nil)
            return
        }
        activeController?.closeCurrentPaneOrTab()
    }
    @objc private func closeWindow() {
        if let keyWin = NSApp.keyWindow {
            if let controller = GotooWindowManager.shared.controller(for: keyWin) {
                controller.closeWindowWithConfirmation()
                return
            }
            if keyWin !== mainController?.window {
                keyWin.performClose(nil)
                return
            }
        }
        activeController?.closeWindowWithConfirmation()
    }
    @objc private func closeWholeTab() { activeController?.closeCurrentTab() }
    @objc private func nextTab() { activeController?.selectNextTab() }
    @objc private func previousTab() { activeController?.selectPreviousTab() }
    @objc private func nextPaneTab() { activeController?.selectNextPaneTab() }
    @objc private func previousPaneTab() { activeController?.selectPreviousPaneTab() }
    @objc private func duplicateActivePaneTab() { activeController?.duplicateActivePaneTab() }
    @objc private func togglePinActivePaneTab() { activeController?.togglePinActivePaneTab() }
    @objc private func toggleLockActivePaneTab() { activeController?.toggleLockActivePaneTab() }
    @objc private func nextWorkspace() { activeController?.switchToNextWorkspace() }
    @objc private func previousWorkspace() { activeController?.switchToPreviousWorkspace() }
    @objc private func switchWorkspaceBySlot(_ sender: NSMenuItem) {
        if (0..<ProjectHubItem.maxPinnedSlots).contains(sender.tag),
            activeController?.openActiveHubPinnedSlot(sender.tag + 1) == true
        {
            return
        }
        activeController?.switchToWorkspace(atIndex: sender.tag)
    }
    @objc private func newFolder() { activeController?.newFolder() }
    @objc private func newFile() { activeController?.newFile() }
    @objc private func newFolderWithSelection() { activeController?.newFolderWithSelection() }
    @objc private func openSelected() { activeController?.openSelectedEntries() }
    @objc private func quickLook() { activeController?.toggleQuickLookPanel() }
    @objc private func systemQuickLook() { activeController?.toggleSystemQuickLookPanel() }
    @objc private func showInfo() { activeController?.showInfoDialog() }
    @objc private func showInspector() { activeController?.toggleInspectorWindow() }
    @objc private func showOriginal() { activeController?.showOriginal() }
    @objc private func makeSymlink() { activeController?.showLinkCreationSheet(kind: .symlink) }
    @objc private func makeHardlink() { activeController?.showLinkCreationSheet(kind: .hardlink) }
    @objc private func editSymlinkTarget() { activeController?.showEditSymlinkTargetSheet() }
    @objc private func shareSelected() { activeController?.shareSelected() }
    @objc private func airDropSelected() { activeController?.airDropSelected() }
    @objc private func showQuickActionsBar() { activeController?.showQuickActionsBar() }
    @objc private func emptyTrash() { activeController?.emptyTrash() }
    @objc private func compressSelected() {
        if let sel = activeState.activePane?.selectedEntries { activeController?.compressEntries(sel) }
    }
    @objc private func compressWithOptions() { activeController?.compressWithOptions() }
    @objc private func extractSelected() { activeController?.extractSelected() }
    @objc private func extractToFolder() { activeController?.extractToFolder() }
    @objc private func testSelectedArchives() { activeController?.testSelectedArchives() }
    @objc private func installSelectedPackages() { activeController?.installSelectedPackages() }
    @objc private func moveHere() { activeController?.pasteHere(forceMove: true) }
    @objc private func duplicateSelected() { activeController?.duplicateSelected() }
    @objc private func renameSelected() { activeController?.renameSelected() }
    @objc private func batchRename() { activeController?.showBatchRename() }
    @objc private func putBackFromTrash() { activeController?.putBackSelectedTrashItems() }
    @objc private func moveToTrash() { activeController?.moveToTrash() }
    @objc private func deleteDirectly() { activeController?.deleteDirectly() }
    @objc private func deselectAll() { activeController?.deselectAllEntries() }
    @objc private func invertSelection() { activeController?.invertSelection() }
    @objc private func selectSameType() { activeController?.selectSameType() }
    @objc private func openQuickFilter() { activeController?.openQuickFilter() }
    @objc private func matchSelect() { activeController?.showMatchSelect(initialMode: .replace) }
    @objc private func deselectByPattern() { activeController?.showMatchSelect(initialMode: .deselect) }
    @objc private func focusSearch() { activeController?.focusSearchField() }
    @objc private func switchView(_ sender: NSMenuItem) {
        if let m = ViewMode.allCases[safe: sender.tag] { activeController?.setViewMode(m) }
    }
    @objc private func toggleFlatView() { activeController?.toggleFlatView() }
    @objc private func toggleFlatViewSelectedFolders() { activeController?.toggleFlatViewForSelectedFolders() }
    @objc private func zoomInIcons() { activeController?.zoomInIcons() }
    @objc private func zoomOutIcons() { activeController?.zoomOutIcons() }
    @objc private func resetIconZoom() { activeController?.resetIconZoom() }
    @objc private func toggleViewOptions() { activeController?.toggleViewOptionsPanel() }
    @objc private func zoomInText() { activeState.zoomInTextScale() }
    @objc private func zoomOutText() { activeState.zoomOutTextScale() }
    @objc private func resetTextSize() { activeState.resetTextScale() }
    @objc private func cycleLayout() { activeController?.cyclePaneLayout() }
    @objc private func selectPaneLayout(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let layout = PaneLayout(rawValue: raw) {
            activeController?.setPaneLayout(layout)
        }
    }
    @objc private func cyclePane() { activeController?.cycleActivePane() }
    @objc private func swapPanes() { activeController?.swapDualPanes() }
    @objc private func syncPaneFolder() { activeController?.syncFolderToOtherPane() }
    @objc private func copyToOtherPane() { activeController?.copySelectedToOtherPane() }
    @objc private func moveToOtherPane() { activeController?.moveSelectedToOtherPane() }
    @objc private func maximizePane() { activeController?.toggleMaximizeActivePane() }
    @objc private func closeActivePane() { _ = activeController?.closePane() }
    @objc private func toggleSyncBrowsing() { activeState.toggleSyncBrowsing() }
    @objc private func toggleSidebar() { activeController?.toggleSidebar() }
    @objc private func stepSidebarWidthMenuItem(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        activeController?.stepSidebarSplit(delta: CGFloat(num.doubleValue))
    }
    @objc private func setSidebarRatioMenuItem(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        activeController?.setSidebarSplitRatio(CGFloat(num.doubleValue))
    }
    @objc private func equalizeMainSplitMenuItem() {
        activeController?.equalizeMainSplit()
    }
    @objc private func setSidebarCompactMinMenuItem() {
        activeController?.setSidebarColumnState(.compactMin)
    }
    @objc private func setSidebarOptimalWidthMenuItem() {
        activeController?.setSidebarColumnState(.optimal)
    }
    @objc private func stepInspectorWidthMenuItem(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        activeController?.stepInspectorSplit(delta: CGFloat(num.doubleValue))
    }
    @objc private func setInspectorRatioMenuItem(_ sender: NSMenuItem) {
        guard let num = sender.representedObject as? NSNumber else { return }
        activeController?.setInspectorSplitRatio(CGFloat(num.doubleValue))
    }
    @objc private func equalizeContentSplitMenuItem() {
        activeController?.equalizeContentSplit()
    }
    @objc private func setInspectorCompactMinMenuItem() {
        activeController?.setRightPanelColumnState(.compactMin)
    }
    @objc private func setInspectorOptimalWidthMenuItem() {
        activeController?.setRightPanelColumnState(.optimal)
    }
    @objc private func toggleSidebarSectionMenuItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
            let sec = SidebarToggleableSection(rawValue: raw)
        else { return }
        let visible = activeState.toggleSidebarSection(sec)
        let format =
            visible
            ? GotooL10n.text("status.sidebarSection.shown", defaultValue: "Shown sidebar section \"%@\"", comment: "Status message when sidebar section shown")
            : GotooL10n.text(
                "status.sidebarSection.hidden", defaultValue: "Hidden sidebar section \"%@\"", comment: "Status message when sidebar section hidden")
        activeState.setStatus(String(format: format, sec.displayTitle), severity: .info)
    }
    @objc private func toggleShowHiddenSidebarItems() {
        activeState.toggleShowHiddenSidebarItems()
    }
    @objc private func unhideAllSidebarItems() {
        activeState.unhideAllSidebarItems()
    }
    @objc private func togglePreview() { activeController?.togglePreview() }
    @objc private func toggleRightPlugin() { activeController?.toggleRightPlugin() }
    @objc private func toggleRightTerminal() { activeController?.toggleRightTerminal() }
    @objc private func toggleStash() { activeController?.toggleStashShelf() }
    @objc private func toggleHidden() { activeState.toggleShowHiddenFiles() }
    @objc private func sortByMenuItem(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let key = SortKey(rawValue: raw) {
            activeController?.sortBy(key)
        }
    }
    @objc private func sortDirectionMenuItem(_ sender: NSMenuItem) {
        activeController?.setSortAscending(sender.tag == 1)
    }
    @objc private func toggleSortDirection() { activeController?.toggleSortDirection() }
    @objc private func folderPlacementMenuItem(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let fp = FolderPlacement(rawValue: raw) {
            activeController?.setFolderPlacement(fp)
        }
    }
    @objc private func groupByMenuItem(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let g = GroupByKey(rawValue: raw) {
            activeController?.setGroupBy(g)
        }
    }
    @objc private func toggleGroupByKind() { activeController?.toggleGroupByKind() }
    @objc private func toggleRememberFolderSort() { activeController?.toggleRememberFolderSort() }
    @objc private func saveCurrentSortAsDefault() { activeController?.saveCurrentSortAsDefault() }
    @objc private func resetFolderSortToDefault() { activeController?.resetFolderSortToDefault() }
    @objc private func selectThemePreset(_ sender: NSMenuItem) {
        if let p = ThemePreset.allCases[safe: sender.tag] { activeState.applyTheme(preset: p) }
    }
    @objc private func selectAppearance(_ sender: NSMenuItem) {
        if let a = AppearanceMode.allCases[safe: sender.tag] { activeState.applyTheme(appearance: a) }
    }
    @objc private func toggleDarkMode() { activeState.toggleDarkMode() }
    @objc private func goBack() { activeController?.goBack() }
    @objc private func goForward() { activeController?.goForward() }
    @objc private func goUp() { activeController?.goUp() }
    @objc private func goHome() { activeController?.goHome() }
    @objc private func openBookmarks() { activeController?.openBookmarks() }
    @objc private func toggleGlobalBookmarkCapture() {
        let isCurrentlyActive =
            activeState.settings.enableGlobalBookmarkCapture && GlobalBookmarkCaptureService.shared.isRegistered
        activeState.setGlobalBookmarkCaptureEnabled(!isCurrentlyActive)
    }
    @objc private func goDesktop() { activeController?.goDesktop() }
    @objc private func goDocuments() { activeController?.goDocuments() }
    @objc private func goDownloads() { activeController?.goDownloads() }
    @objc private func goApplications() { activeController?.goApplications() }
    @objc private func goUtilities() { activeController?.goUtilities() }
    @objc private func goComputer() { activeController?.goComputer() }
    @objc private func goTrash() { activeController?.goTrash() }
    @objc private func refresh() { activeController?.refresh() }
    @objc private func focusPath() { activeController?.focusPathEditor() }
    @objc private func openGoToFolder() { activeController?.openGoToFolder() }
    @objc private func openDirectoryHotlist() { activeController?.openDirectoryHotlist() }
    @objc private func connectServer() { activeController?.showConnectServer() }
    @objc private func connectCloudDrive() { activeController?.openConnectCloudDrive() }
    @objc private func ejectAllAppDiskImages() { activeController?.ejectAllAppDiskImages() }
    @objc private func openPalette() { activeController?.openPalette() }
    @objc private func openTerminal() { activeController?.invokeTerminalInCurrentFolder(toggleIfAlreadyActive: true) }
    @objc private func newTerminalSession() { activeController?.openNewEmbeddedTerminalTab() }
    @objc private func closeTerminalSession() { activeController?.closeCurrentEmbeddedTerminalTab() }
    @objc private func sshQuickConnect() { activeController?.showSSHQuickConnectDialog() }
    @objc private func openExternalTerminal() { activeController?.openExternalTerminal() }
    @objc private func refreshTailscale() { activeController?.refreshTailscaleServers() }
    @objc private func showTasks() { activeController?.showTaskList() }
    @objc private func calcHash() { activeController?.showHashWindow() }
    @objc private func copyFileDetails() { activeController?.copyDirectoryListingToClipboard() }
    @objc private func exportDirectoryListing() { activeController?.exportDirectoryListing() }
    @objc private func convertImages() { activeController?.showConvertImages() }
    @objc private func rotateImageLeft() { activeController?.transformSelectedImages(.rotateLeft90) }
    @objc private func rotateImageRight() { activeController?.transformSelectedImages(.rotateRight90) }
    @objc private func syncSelect() { activeController?.showSyncSelect() }
    @objc private func showFolderSync() { activeController?.showFolderSync() }
    @objc private func aiOrganizeFolder() { activeController?.promptAIOrganizeActiveFolder() }
    @objc private func tidyDownloads() { activeController?.tidyDownloads() }
    @objc private func aiDedupeStudio() { activeController?.toggleBottomAIPanel(.dedupe) }
    @objc private func aiAutoInbox() { activeController?.toggleBottomAIPanel(.inbox) }
    @objc private func aiTimeline() { activeController?.toggleBottomAIPanel(.timeline) }
    @objc private func showSmartClean() { activeController?.showSmartClean() }
    @objc private func showAboutThisMac() { activeController?.showAboutThisMac() }
    @objc private func saveWorkspace() { activeController?.promptSaveWorkspace() }
    @objc private func saveTabGroup() { activeController?.promptSaveTabGroup() }

    @objc private func openDocumentation() {
        if let url = URL(string: DiagnosticsService.documentationURLString) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openGitHubIssues() {
        if let url = URL(string: DiagnosticsService.issuesURLString) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc public func showProtocolTranscript(_ sender: Any? = nil) {
        openProtocolTranscriptWindow()
    }

    public func openProtocolTranscriptWindow(
        protocolFilter: ProtocolTranscriptProtocol? = nil,
        hostFilter: String? = nil
    ) {
        let controller: ProtocolTranscriptWindowController
        if let existing = protocolTranscriptController {
            controller = existing
        } else {
            let created = ProtocolTranscriptWindowController(store: .shared)
            protocolTranscriptController = created
            controller = created
        }
        if protocolFilter != nil || hostFilter != nil {
            controller.applyInitialFilter(protocolKind: protocolFilter, host: hostFilter)
        } else {
            controller.reloadTranscript(scrollToBottom: !controller.isPaused)
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.title = GotooL10n.text("diagnostics.savePanel.title", defaultValue: "Export Gotoo Diagnostics", comment: "Save diagnostics panel title")
        panel.nameFieldStringValue = DiagnosticsService.defaultExportFilename()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        let hostWindow = activeController?.window ?? NSApp.keyWindow ?? NSApp.mainWindow
        Task { @MainActor [weak self] in
            guard let destinationURL = await WindowSheetCoordinator.presentSavePanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            do {
                try DiagnosticsService.exportDiagnosticsBundle(settings: self.state.settings, to: destinationURL)
                NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
                self.state.setStatus(
                    String(
                        format: GotooL10n.text("diagnostics.status.exported", defaultValue: "Exported diagnostics: %@", comment: "Diagnostics exported status"),
                        destinationURL.lastPathComponent
                    ),
                    severity: .success
                )
            } catch {
                DiagnosticsService.diagnosticsLogger.error("Diagnostics export failed: \(error.localizedDescription, privacy: .public)")
                let alertHost = self.activeController?.window ?? NSApp.keyWindow ?? NSApp.mainWindow
                UserFacingErrorMapper.presentAlert(
                    title: GotooL10n.text(
                        "diagnostics.alert.exportFailed.title",
                        defaultValue: "Failed to Export Diagnostics",
                        comment: "Export diagnostics failed title"
                    ),
                    error: error,
                    action: GotooL10n.text("diagnostics.action.export", defaultValue: "Export diagnostics"),
                    style: .warning,
                    for: alertHost
                )
            }
        }
    }

    @objc private func openDataDirectory() {
        let dir = SettingsStore.defaultDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    internal static func shouldAutoPresentWelcomeWindow(
        hasCompletedOnboarding: Bool,
        snapshotEnvironmentValue: String?,
        didPresentSettingsRecovery: Bool
    ) -> Bool {
        if hasCompletedOnboarding || didPresentSettingsRecovery || snapshotEnvironmentValue != nil {
            return false
        }
        return true
    }

    private func presentWelcomeWindowIfNeeded(didPresentSettingsRecovery: Bool) {
        let shouldShow = Self.shouldAutoPresentWelcomeWindow(
            hasCompletedOnboarding: state.settings.hasCompletedPermissionOnboarding,
            snapshotEnvironmentValue: ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"],
            didPresentSettingsRecovery: didPresentSettingsRecovery
        )
        guard shouldShow else { return }
        showWelcomeWindow()
    }

    internal func showWelcomeWindow() {
        if let existing = welcomeController {
            existing.refreshLiveStatus()
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = WelcomeWindowController(
            state: state,
            onOpenAIPreferences: { [weak self] in
                self?.ensurePrimaryController().showPreferences(page: .ai)
            },
            onDismissed: { [weak self] in
                self?.welcomeController = nil
            },
            onOpenBookmarkImport: { [weak self] url, onCompleted in
                self?.showBookmarkImportWindow(preloadingURL: url, onImportCompleted: onCompleted)
            }
        )
        welcomeController = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    public func showBookmarkImportWindow(
        preloadingURL: URL? = nil,
        onImportCompleted: (@MainActor (BookmarkImportPlanResult) -> Void)? = nil
    ) {
        bookmarkImportController?.close()
        let controller = BookmarkImportWindowController()
        controller.onImportCompleted = { plan in
            onImportCompleted?(plan)
        }
        bookmarkImportController = controller
        if let preloadingURL {
            controller.loadFromURL(preloadingURL)
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func openWelcomeWindow() {
        showWelcomeWindow()
    }

    @discardableResult
    private func presentSettingsRecoveryAlertIfNeeded() -> Bool {
        guard let failure = state.consumeSettingsLoadFailure() else { return false }
        let hostWindow = activeController?.window ?? NSApp.keyWindow ?? NSApp.mainWindow
        let title = GotooL10n.text(
            "settings.recovery.alert.title", defaultValue: "Failed to Parse Settings, Restored Defaults", comment: "Settings recovery alert title")
        if let backupURL = failure.backupURL {
            let message = String(
                format: GotooL10n.text(
                    "settings.recovery.alert.messageWithBackup",
                    defaultValue:
                        "An error occurred while reading settings.json. Gotoo started with default settings and backed up the corrupted file as:\n%@\n\nYou can inspect the backup file to manually restore custom settings.",
                    comment: "Settings recovery alert message with backup"
                ),
                backupURL.lastPathComponent
            )
            let buttons = [
                GotooL10n.text("common.ok", defaultValue: "OK", comment: "OK button title"),
                GotooL10n.text("settings.recovery.button.revealBackup", defaultValue: "Reveal Backup in Finder", comment: "Reveal backup button"),
                GotooL10n.text("settings.recovery.button.openDataDir", defaultValue: "Open Data Folder", comment: "Open data folder button"),
            ]
            let statusFallback = String(
                format: GotooL10n.text(
                    "settings.recovery.status.backedUp", defaultValue: "Settings parse failed; backed up to %@", comment: "Settings backed up status"),
                backupURL.lastPathComponent
            )
            if WindowSheetCoordinator.alertHandlerForTesting == nil,
                !WindowSheetCoordinator.hasVisibleHostWindow(preferred: hostWindow)
            {
                state.setStatus(statusFallback, severity: .error)
            } else {
                Task { @MainActor [weak self] in
                    let response = await WindowSheetCoordinator.presentAlert(
                        in: hostWindow,
                        title: title,
                        message: message,
                        buttons: buttons,
                        style: .warning
                    )
                    guard let response else {
                        self?.state.setStatus(statusFallback, severity: .error)
                        return
                    }
                    if response == .alertSecondButtonReturn {
                        NSWorkspace.shared.activateFileViewerSelecting([backupURL])
                    } else if response == .alertThirdButtonReturn {
                        self?.openDataDirectory()
                    }
                }
            }
        } else {
            let message = GotooL10n.text(
                "settings.recovery.alert.messageNoBackup",
                defaultValue:
                    "An error occurred while reading settings.json. Gotoo started with default settings. You can open the data folder to inspect the configuration file.",
                comment: "Settings recovery alert message without backup"
            )
            let buttons = [
                GotooL10n.text("common.ok", defaultValue: "OK", comment: "OK button title"),
                GotooL10n.text("settings.recovery.button.openDataDir", defaultValue: "Open Data Folder", comment: "Open data folder button"),
            ]
            let statusFallback = GotooL10n.text(
                "settings.recovery.status.reset", defaultValue: "Settings parse failed; restored default settings", comment: "Settings reset status")
            if WindowSheetCoordinator.alertHandlerForTesting == nil,
                !WindowSheetCoordinator.hasVisibleHostWindow(preferred: hostWindow)
            {
                state.setStatus(statusFallback, severity: .error)
            } else {
                Task { @MainActor [weak self] in
                    let response = await WindowSheetCoordinator.presentAlert(
                        in: hostWindow,
                        title: title,
                        message: message,
                        buttons: buttons,
                        style: .warning
                    )
                    guard let response else {
                        self?.state.setStatus(statusFallback, severity: .error)
                        return
                    }
                    if response == .alertSecondButtonReturn {
                        self?.openDataDirectory()
                    }
                }
            }
        }
        return true
    }

    @objc private func showAbout() {
        let versionInfo = DiagnosticsService.appVersionInfo()
        let copyableInfo = DiagnosticsService.aboutCopyableSummary()
        let aboutSummary = GotooL10n.text(
            "about.credits.summary",
            defaultValue:
                "Local-first intelligent file workspace built with pure Swift 6 + AppKit.\n\nCore capabilities: multi-pane workspace, 5 view modes (including ⌘5 Spatial Semantic View), Stash Shelf, background transfer queue, direct Cloud & remote server connections, local semantic search, reviewable file organization, Auto-Inbox, similar image deduplication, and one-click undo.\nPrivacy: files and indexes are processed locally by default, and all batch changes require your approval first.",
            comment: "About panel credits body"
        )
        let creditsText = "\(copyableInfo)\n\n\(aboutSummary)"
        let credits = NSAttributedString(
            string: creditsText,
            attributes: [
                .font: DesignTokens.fontSmall(11),
                .foregroundColor: AppState.shared.resolvedTheme.inkSecondary,
            ]
        )
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Gotoo",
            .applicationVersion: versionInfo.displayTitle,
            .credits: credits,
        ])
    }
}
