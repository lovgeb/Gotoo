import AppKit
import GotooAI

/// Standalone non-blocking first-run Welcome window with live setup checks for
/// Full Disk Access, Shortcut Preset, Default File Manager, and Local AI runtimes.
@MainActor
public final class WelcomeWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public typealias FullDiskAccessChecker = @MainActor () -> Bool
    public typealias FullDiskAccessSettingsOpener = @MainActor () -> Bool
    public typealias LocalRuntimeDetectorClosure = @Sendable () async -> [LocalModelRuntimeKind: LocalRuntimeStatus]
    public typealias MCPClientDetectorClosure = @Sendable () async -> [SystemIntegrationService.MCPClientStatus]
    public typealias MCPClientInstallerClosure =
        @Sendable (
            SystemIntegrationService.MCPClientKind,
            SystemIntegrationService.MCPConfigMutationAction
        ) throws -> SystemIntegrationService.MCPConfigMutationResult
    public typealias BookmarkSourceDetectorClosure = @Sendable () async -> [DetectedBookmarkSource]
    public typealias BookmarkImportOpenerClosure = @MainActor (URL?, @escaping @MainActor (BookmarkImportPlanResult) -> Void) -> Void

    private final class FlippedContentView: NSView {
        var onCancel: (() -> Void)?

        override var isFlipped: Bool { true }

        override func cancelOperation(_ sender: Any?) {
            onCancel?()
        }
    }

    private final class SetupCardView: NSView {
        override var isFlipped: Bool { true }
    }

    private final class RuntimeRowView: NSView {
        let runtime: LocalModelRuntimeKind
        let nameLabel = NSTextField.gotooOpticallyCenteredLabel()
        let statusBadge = GotooStatusBadge(frame: .zero)

        init(runtime: LocalModelRuntimeKind) {
            self.runtime = runtime
            super.init(frame: .zero)
            wantsLayer = true

            nameLabel.stringValue = runtime.displayName
            addSubview(nameLabel)
            addSubview(statusBadge)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isFlipped: Bool { true }

        func update(status: LocalRuntimeStatus?, isChecking: Bool) {
            let text: String
            let tone: SemanticChipTone
            if isChecking && status == nil {
                text = GotooL10n.text(
                    "welcome.ai.status.checking",
                    defaultValue: "Checking…"
                )
                tone = .neutralSecondary
            } else if let status {
                switch status.installState {
                case .running:
                    if status.discoveredModels.isEmpty {
                        text = GotooL10n.text(
                            "welcome.ai.status.running",
                            defaultValue: "Running"
                        )
                    } else {
                        text = String(
                            format: GotooL10n.text(
                                "welcome.ai.status.runningModels",
                                defaultValue: "Running · %lld"
                            ),
                            Int64(status.discoveredModels.count)
                        )
                    }
                    tone = .success
                case .installedStopped:
                    text = GotooL10n.text(
                        "welcome.ai.status.installed",
                        defaultValue: "Installed"
                    )
                    tone = .accent
                case .notInstalled:
                    text = GotooL10n.text(
                        "welcome.ai.status.notInstalled",
                        defaultValue: "Not Installed"
                    )
                    tone = .neutralSecondary
                }
            } else {
                text = GotooL10n.text(
                    "welcome.ai.status.notInstalled",
                    defaultValue: "Not Installed"
                )
                tone = .neutralSecondary
            }
            statusBadge.configure(
                text: text,
                tone: tone,
                surface: .surfaceRaised,
                style: .compact,
                showsDefaultHairline: false,
                cornerRadius: 5,
                accessibilityLabel: "\(runtime.displayName) — \(text)"
            )
            layoutSubtree()
        }

        func layoutSubtree() {
            let h = bounds.height
            let badgeSize = statusBadge.intrinsicContentSize
            let badgeW = min(max(78, ceil(badgeSize.width)), max(78, bounds.width * 0.55))
            let badgeH = min(h, max(DesignTokens.scaledDimension(20), ceil(badgeSize.height)))
            let badgeY = floor((h - badgeH) / 2)
            statusBadge.frame = NSRect(x: bounds.width - badgeW, y: badgeY, width: badgeW, height: badgeH)
            nameLabel.frame = NSRect(x: 0, y: 0, width: max(60, statusBadge.frame.minX - 8), height: h)
        }

        func applyTheme(_ theme: ResolvedTheme) {
            nameLabel.font = DesignTokens.fontMedium(12)
            nameLabel.textColor = theme.inkPrimary
            statusBadge.applyTheme()
            layoutSubtree()
        }
    }

    private final class DetectedBookmarkSourceRowView: NSView {
        let source: DetectedBookmarkSource
        let titleLabel = NSTextField.gotooOpticallyCenteredLabel()
        let pathLabel = NSTextField.gotooOpticallyCenteredLabel()
        let importButton: GotooPillButton
        var onImport: ((DetectedBookmarkSource) -> Void)?

        init(source: DetectedBookmarkSource) {
            self.source = source
            self.importButton = GotooPillButton(
                title: GotooL10n.text("welcome.bookmarks.importRowButton", defaultValue: "Import"),
                symbol: "square.and.arrow.down",
                style: .neutral,
                tooltip: String(
                    format: GotooL10n.text(
                        "welcome.bookmarks.importRowTooltip",
                        defaultValue: "Preview and import bookmarks from %@"
                    ),
                    source.format.localizedTitle
                )
            )
            super.init(frame: .zero)
            wantsLayer = true

            if let count = source.estimatedItemCount, count > 0 {
                titleLabel.stringValue = String(
                    format: GotooL10n.text(
                        "welcome.bookmarks.rowTitleWithCount",
                        defaultValue: "%@ · %lld"
                    ),
                    source.format.localizedTitle,
                    Int64(count)
                )
            } else {
                titleLabel.stringValue = source.format.localizedTitle
            }
            titleLabel.lineBreakMode = .byTruncatingTail
            pathLabel.stringValue = source.displayPath
            pathLabel.lineBreakMode = .byTruncatingMiddle
            pathLabel.toolTip = source.displayPath

            importButton.controlSize = .small
            importButton.identifier = NSUserInterfaceItemIdentifier("welcome.bookmarks.import.\(source.format.rawValue)")
            importButton.setAccessibilityLabel(
                String(
                    format: GotooL10n.text(
                        "welcome.bookmarks.importRowA11yLabel",
                        defaultValue: "Import bookmarks from %@"
                    ),
                    source.format.localizedTitle
                )
            )
            importButton.target = self
            importButton.action = #selector(importClicked)

            addSubview(titleLabel)
            addSubview(pathLabel)
            addSubview(importButton)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isFlipped: Bool { true }

        @objc private func importClicked() {
            onImport?(source)
        }

        func preferredHeight(forWidth _: CGFloat) -> CGFloat {
            let titleH = max(16, DesignTokens.scaledDimension(17))
            let pathH = max(14, DesignTokens.scaledDimension(15))
            let btnH = max(24, DesignTokens.scaledDimension(24))
            return max(btnH + 4, titleH + pathH + 2)
        }

        func layoutSubtree() {
            let h = bounds.height
            let btnH = min(h, max(24, DesignTokens.scaledDimension(24)))
            let btnW = min(max(78, ceil(importButton.intrinsicContentSize.width) + 14), max(78, bounds.width * 0.42))
            let btnY = floor((h - btnH) / 2)
            importButton.frame = NSRect(x: bounds.width - btnW, y: btnY, width: btnW, height: btnH)

            let textW = max(80, importButton.frame.minX - 10)
            let titleH = max(16, DesignTokens.scaledDimension(17))
            let pathH = max(14, DesignTokens.scaledDimension(15))
            let stackH = titleH + pathH + 2
            let startY = max(0, floor((h - stackH) / 2))
            titleLabel.frame = NSRect(x: 0, y: startY, width: textW, height: titleH)
            pathLabel.frame = NSRect(x: 0, y: startY + titleH + 2, width: textW, height: pathH)
        }

        func applyTheme(_ theme: ResolvedTheme) {
            titleLabel.font = DesignTokens.fontMedium(12)
            titleLabel.textColor = theme.inkPrimary
            pathLabel.font = DesignTokens.fontMicro(10.5)
            pathLabel.textColor = theme.inkTertiary
            importButton.font = DesignTokens.fontSmall(11.5)
            importButton.applyTheme()
            layoutSubtree()
        }
    }

    private let state: AppState
    private let defaultFileManagerService: DefaultFileManagerService
    private let fullDiskAccessChecker: FullDiskAccessChecker
    private let openFullDiskAccessSettingsAction: FullDiskAccessSettingsOpener
    private let localRuntimeDetector: LocalRuntimeDetectorClosure
    private let mcpClientDetector: MCPClientDetectorClosure
    private let mcpClientInstaller: MCPClientInstallerClosure
    private let bookmarkSourceDetector: BookmarkSourceDetectorClosure

    public var announcementService: AccessibilityAnnouncementService = .shared
    public var onOpenAIPreferences: (() -> Void)?
    public var onOpenBookmarkImport: BookmarkImportOpenerClosure?
    public var onDismissed: (() -> Void)?

    private var fallbackBookmarkImportController: BookmarkImportWindowController?

    private var hasFullDiskAccess: Bool = false
    private var fdaFeedback: String?
    private var fdaFeedbackIsError: Bool = false
    private var defaultFileManagerStatus: DefaultFileManagerStatus
    private var defaultFileManagerFeedback: String?
    private var defaultFileManagerFeedbackIsError: Bool = false
    private var isUpdatingDefaultFileManager: Bool = false
    private var localRuntimeStatuses: [LocalModelRuntimeKind: LocalRuntimeStatus] = [:]
    private var isDetectingLocalRuntimes: Bool = false
    private var hasCompletedLocalRuntimeDetection: Bool = false
    private var localRuntimeDetectGeneration: UInt64 = 0
    private var lastObservedOllamaBaseURL: String
    private var mcpClientStatuses: [SystemIntegrationService.MCPClientStatus] = []
    private var isDetectingMCPClients: Bool = false
    private var hasCompletedMCPClientDetection: Bool = false
    private var isMutatingMCPClient: Bool = false
    private var mcpClientDetectGeneration: UInt64 = 0
    private var mcpFeedback: String?
    private var mcpFeedbackIsError: Bool = false
    private var detectedBookmarkSources: [DetectedBookmarkSource] = []
    private var isDetectingBookmarkSources: Bool = false
    private var hasCompletedBookmarkSourceDetection: Bool = false
    private var bookmarkDetectGeneration: UInt64 = 0
    private var didPersistCompletion: Bool = false

    nonisolated(unsafe) private var appDidBecomeActiveObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var shortcutsObserverID: UUID?
    nonisolated(unsafe) private var aiSettingsObserverID: UUID?
    nonisolated(unsafe) private var observedState: AppState?
    nonisolated(unsafe) private var localAIDetectionTask: Task<Void, Never>?
    nonisolated(unsafe) private var mcpDetectionTask: Task<Void, Never>?
    nonisolated(unsafe) private var bookmarkDetectionTask: Task<Void, Never>?
    private var defaultFileManagerTask: Task<Void, Never>?
    private var mcpMutationTask: Task<Void, Never>?

    private let rootView = FlippedContentView(frame: .zero)
    private let scrollView = NSScrollView(frame: .zero)
    private let documentView = FlippedContentView(frame: .zero)
    private let footerDivider = NSView(frame: .zero)

    // Header
    private let appIconView = NSImageView(frame: .zero)
    private let headerTitleLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let headerSubtitleLabel = NSTextField(wrappingLabelWithString: "")

    // Card 1: Full Disk Access
    private let fdaCard = SetupCardView(frame: .zero)
    private let fdaIconView = GotooCenteredSymbolView(symbol: "lock.shield", pointSize: 15, weight: .medium)
    private let fdaTitleLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let fdaBadge = GotooStatusBadge(frame: .zero)
    private let fdaDescriptionLabel = NSTextField(wrappingLabelWithString: "")
    private let fdaFeedbackLabel = NSTextField(wrappingLabelWithString: "")
    private let fdaOpenSettingsButton: GotooPillButton

    // Card 2: Shortcut Preset
    private let shortcutCard = SetupCardView(frame: .zero)
    private let shortcutIconView = GotooCenteredSymbolView(symbol: "keyboard", pointSize: 15, weight: .medium)
    private let shortcutTitleLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let shortcutPresetSeg = GotooSegmentedPill(frame: .zero)
    private let shortcutSummaryLabel = NSTextField(wrappingLabelWithString: "")

    // Card 3: Default File Manager
    private let defaultFMCard = SetupCardView(frame: .zero)
    private let defaultFMIconView = GotooCenteredSymbolView(symbol: "folder.badge.gearshape", pointSize: 15, weight: .medium)
    private let defaultFMTitleLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let defaultFMBadge = GotooStatusBadge(frame: .zero)
    private let defaultFMDescriptionLabel = NSTextField(wrappingLabelWithString: "")
    private let defaultFMFeedbackLabel = NSTextField(wrappingLabelWithString: "")
    private let setDefaultFMButton: GotooPillButton

    // Card 4: Local AI Readiness
    private let aiCard = SetupCardView(frame: .zero)
    private let aiIconView = GotooCenteredSymbolView(symbol: "cpu", pointSize: 15, weight: .medium)
    private let aiTitleLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let aiDescriptionLabel = NSTextField(wrappingLabelWithString: "")
    private let aiRuntimeRows: [RuntimeRowView]
    private let openAIPrefsButton: GotooPillButton
    private let refreshLocalAIButton: GotooPillButton

    // Card 5: MCP Clients
    private let mcpCard = SetupCardView(frame: .zero)
    private let mcpIconView = GotooCenteredSymbolView(symbol: "bolt.horizontal.circle", pointSize: 15, weight: .medium)
    private let mcpTitleLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let mcpDescriptionLabel = NSTextField(wrappingLabelWithString: "")
    private let mcpEmptyOrLoadingLabel = NSTextField(wrappingLabelWithString: "")
    private let mcpFeedbackLabel = NSTextField(wrappingLabelWithString: "")
    private var mcpClientRows: [MCPClientStatusRowView] = []
    private let openMCPPrefsButton: GotooPillButton
    private let refreshMCPButton: GotooPillButton

    // Card 6: Remote Servers & Bookmarks
    private let bookmarkCard = SetupCardView(frame: .zero)
    private let bookmarkIconView = GotooCenteredSymbolView(symbol: "server.rack", pointSize: 15, weight: .medium)
    private let bookmarkTitleLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let bookmarkCountBadge = GotooStatusBadge(frame: .zero)
    private let bookmarkDescriptionLabel = NSTextField(wrappingLabelWithString: "")
    private let bookmarkEmptyOrLoadingLabel = NSTextField(wrappingLabelWithString: "")
    private var bookmarkSourceRows: [DetectedBookmarkSourceRowView] = []
    private let importBookmarksButton: GotooPillButton
    private let refreshBookmarksButton: GotooPillButton

    // Footer
    private let skipButton: GotooPillButton
    private let getStartedButton: GotooPillButton

    // MARK: - Testing Seams

    internal var isFullDiskAccessGrantedForTesting: Bool { hasFullDiskAccess }
    internal var fullDiskAccessBadgeTextForTesting: String { fdaBadge.text }
    internal var fullDiskAccessDescriptionForTesting: String { fdaDescriptionLabel.stringValue }
    internal var fullDiskAccessFeedbackTextForTesting: String? { fdaFeedback }
    internal var fdaFeedbackLabelForTesting: NSTextField { fdaFeedbackLabel }
    internal var defaultFileManagerStatusTextForTesting: String { defaultFMBadge.text }
    internal var defaultFileManagerFeedbackTextForTesting: String? { defaultFileManagerFeedback }
    internal var localRuntimeStatusesForTesting: [LocalModelRuntimeKind: LocalRuntimeStatus] { localRuntimeStatuses }
    internal var fdaBadgeForTesting: GotooStatusBadge { fdaBadge }
    internal var defaultFMBadgeForTesting: GotooStatusBadge { defaultFMBadge }
    internal var localRuntimeBadgesForTesting: [LocalModelRuntimeKind: GotooStatusBadge] {
        Dictionary(uniqueKeysWithValues: aiRuntimeRows.map { ($0.runtime, $0.statusBadge) })
    }
    internal var fdaOpenSettingsButtonForTesting: GotooPillButton { fdaOpenSettingsButton }
    internal var setDefaultFMButtonForTesting: GotooPillButton { setDefaultFMButton }
    internal var openAIPrefsButtonForTesting: GotooPillButton { openAIPrefsButton }
    internal var refreshLocalAIButtonForTesting: GotooPillButton { refreshLocalAIButton }
    internal var mcpClientBadgesForTesting: [SystemIntegrationService.MCPClientKind: GotooStatusBadge] {
        Dictionary(uniqueKeysWithValues: mcpClientRows.map { ($0.client, $0.statusBadge) })
    }
    internal var mcpClientActionButtonsForTesting: [SystemIntegrationService.MCPClientKind: GotooPillButton] {
        Dictionary(
            uniqueKeysWithValues: mcpClientRows.compactMap { row in
                row.primaryActionButton.map { (row.client, $0) }
            }
        )
    }
    internal var mcpClientRowsForTesting: [MCPClientStatusRowView] { mcpClientRows }
    internal var mcpCardForTesting: NSView { mcpCard }
    internal var scrollViewForTesting: NSScrollView { scrollView }
    internal var footerDividerForTesting: NSView { footerDivider }
    internal var skipButtonForTesting: GotooPillButton { skipButton }
    internal var getStartedButtonForTesting: GotooPillButton { getStartedButton }
    internal var fdaCardForTesting: NSView { fdaCard }
    internal var shortcutCardForTesting: NSView { shortcutCard }
    internal var shortcutTitleLabelForTesting: NSTextField { shortcutTitleLabel }
    internal var shortcutPresetSegForTesting: GotooSegmentedPill { shortcutPresetSeg }
    internal var defaultFMCardForTesting: NSView { defaultFMCard }
    internal var defaultFMFeedbackLabelForTesting: NSTextField { defaultFMFeedbackLabel }
    internal var aiCardForTesting: NSView { aiCard }
    internal var mcpFeedbackLabelForTesting: NSTextField { mcpFeedbackLabel }
    internal var bookmarkCardForTesting: NSView { bookmarkCard }
    internal var openMCPPrefsButtonForTesting: GotooPillButton { openMCPPrefsButton }
    internal var refreshMCPButtonForTesting: GotooPillButton { refreshMCPButton }
    internal var isMutatingMCPClientForTesting: Bool { isMutatingMCPClient }
    internal var mcpFeedbackTextForTesting: String? { mcpFeedback }
    internal var bookmarkCountBadgeForTesting: GotooStatusBadge { bookmarkCountBadge }
    internal var detectedBookmarkSourcesForTesting: [DetectedBookmarkSource] { detectedBookmarkSources }
    internal var bookmarkSourceButtonsForTesting: [BookmarkImportSourceFormat: GotooPillButton] {
        Dictionary(uniqueKeysWithValues: bookmarkSourceRows.map { ($0.source.format, $0.importButton) })
    }
    internal var importBookmarksButtonForTesting: GotooPillButton { importBookmarksButton }
    internal var refreshBookmarksButtonForTesting: GotooPillButton { refreshBookmarksButton }

    internal func triggerOpenFullDiskAccessSettingsForTesting() {
        openFullDiskAccessSettingsClicked()
    }

    internal func selectShortcutPresetForTesting(_ preset: ShortcutPreset) {
        guard let idx = ShortcutPreset.allCases.firstIndex(of: preset) else { return }
        shortcutPresetSeg.selectedIndex = idx
        applySelectedShortcutPreset(preset)
    }

    internal func triggerSetDefaultFileManagerForTesting() async {
        await performSetDefaultFileManager()
    }

    internal func triggerOpenAIPreferencesForTesting() {
        openAIPreferencesClicked()
    }

    internal func triggerSkipForTesting() {
        skipClicked()
    }

    internal func triggerGetStartedForTesting() {
        getStartedClicked()
    }

    internal func waitForLocalRuntimeDetectionForTesting() async {
        if let task = localAIDetectionTask {
            await task.value
        }
    }

    internal func waitForMCPClientDetectionForTesting() async {
        if let task = mcpDetectionTask {
            await task.value
        }
    }

    internal func waitForBookmarkSourceDetectionForTesting() async {
        if let task = bookmarkDetectionTask {
            await task.value
        }
    }

    internal func triggerImportDetectedSourceForTesting(_ format: BookmarkImportSourceFormat) {
        guard let source = detectedBookmarkSources.first(where: { $0.format == format }) else { return }
        openBookmarkImport(preloadingURL: source.url)
    }

    internal func triggerManualBookmarkImportForTesting() {
        openBookmarkImport(preloadingURL: nil)
    }

    internal func triggerConnectMCPClientForTesting(
        _ client: SystemIntegrationService.MCPClientKind,
        action: SystemIntegrationService.MCPConfigMutationAction = .install
    ) async {
        await performMCPClientConnect(client: client, action: action)
    }

    internal func triggerConnectMCPClientClickForTesting(
        _ client: SystemIntegrationService.MCPClientKind,
        action: SystemIntegrationService.MCPConfigMutationAction = .install
    ) {
        connectMCPClientClicked(client: client, action: action)
    }

    internal func waitForMCPMutationForTesting() async {
        if let task = mcpMutationTask {
            await task.value
        }
    }

    // MARK: - Init

    public init(
        state: AppState = .shared,
        defaultFileManagerService: DefaultFileManagerService = .shared,
        fullDiskAccessChecker: @escaping FullDiskAccessChecker = { FileService.hasFullDiskAccess() },
        openFullDiskAccessSettingsAction: @escaping FullDiskAccessSettingsOpener = { FileService.openFullDiskAccessSettings() },
        localRuntimeDetector: LocalRuntimeDetectorClosure? = nil,
        announcementService: AccessibilityAnnouncementService = .shared,
        onOpenAIPreferences: (() -> Void)? = nil,
        onDismissed: (() -> Void)? = nil,
        mcpClientDetector: MCPClientDetectorClosure? = nil,
        mcpClientInstaller: MCPClientInstallerClosure? = nil,
        bookmarkSourceDetector: BookmarkSourceDetectorClosure? = nil,
        onOpenBookmarkImport: BookmarkImportOpenerClosure? = nil
    ) {
        self.state = state
        self.defaultFileManagerService = defaultFileManagerService
        self.fullDiskAccessChecker = fullDiskAccessChecker
        self.openFullDiskAccessSettingsAction = openFullDiskAccessSettingsAction
        self.announcementService = announcementService
        self.lastObservedOllamaBaseURL = state.settings.ai.ollamaBaseURL
        self.localRuntimeDetector =
            localRuntimeDetector
            ?? { [weak state] in
                let activeEndpoint = await MainActor.run {
                    state?.settings.ai.ollamaBaseURL ?? LocalModelRuntimeKind.ollama.defaultBaseURL
                }
                return await LocalRuntimeDetector.detectAll(activeEndpointURL: activeEndpoint)
            }
        self.mcpClientDetector =
            mcpClientDetector
            ?? {
                await Task.detached(priority: .utility) {
                    SystemIntegrationService.detectAllMCPClientStatuses()
                }.value
            }
        self.mcpClientInstaller =
            mcpClientInstaller
            ?? { client, action in
                try SystemIntegrationService.mutateMCPClientConfig(client: client, action: action)
            }
        self.bookmarkSourceDetector =
            bookmarkSourceDetector
            ?? {
                await Task.detached(priority: .utility) {
                    ServerBookmarkImporter.detectInstalledBookmarkSources()
                }.value
            }
        self.onOpenAIPreferences = onOpenAIPreferences
        self.onOpenBookmarkImport = onOpenBookmarkImport
        self.onDismissed = onDismissed
        self.defaultFileManagerStatus = defaultFileManagerService.currentStatus()

        self.fdaOpenSettingsButton = GotooPillButton(
            title: GotooL10n.text("welcome.fda.openSettings", defaultValue: "Open System Settings"),
            symbol: "gearshape",
            style: .neutral,
            tooltip: GotooL10n.text(
                "welcome.fda.openSettingsTooltip",
                defaultValue: "Open System Settings > Privacy & Security > Full Disk Access"
            )
        )
        self.setDefaultFMButton = GotooPillButton(
            title: GotooL10n.text("welcome.defaultFM.setButton", defaultValue: "Set as Default"),
            symbol: "checkmark.circle",
            style: .neutral,
            tooltip: GotooL10n.text(
                "welcome.defaultFM.setButtonTooltip",
                defaultValue: "Register Gotoo as the default folder handler and file viewer"
            )
        )
        self.openAIPrefsButton = GotooPillButton(
            title: GotooL10n.text("welcome.ai.openPrefsButton", defaultValue: "Open AI Settings…"),
            symbol: "slider.horizontal.3",
            style: .neutral,
            tooltip: GotooL10n.text(
                "welcome.ai.openPrefsTooltip",
                defaultValue: "Configure local or cloud AI providers in Settings"
            )
        )
        self.refreshLocalAIButton = GotooPillButton(
            title: GotooL10n.text("welcome.ai.refreshButton", defaultValue: "Refresh"),
            symbol: "arrow.clockwise",
            style: .neutral,
            tooltip: GotooL10n.text(
                "welcome.ai.refreshTooltip",
                defaultValue: "Re-check local AI runtimes on this Mac"
            )
        )
        self.openMCPPrefsButton = GotooPillButton(
            title: GotooL10n.text("welcome.mcp.openPrefsButton", defaultValue: "Open AI Settings…"),
            symbol: "slider.horizontal.3",
            style: .neutral,
            tooltip: GotooL10n.text(
                "welcome.mcp.openPrefsTooltip",
                defaultValue: "Manage all MCP clients, config snippets, and live handshake tests in AI Settings"
            )
        )
        self.refreshMCPButton = GotooPillButton(
            title: GotooL10n.text("welcome.mcp.refreshButton", defaultValue: "Refresh"),
            symbol: "arrow.clockwise",
            style: .neutral,
            tooltip: GotooL10n.text(
                "welcome.mcp.refreshTooltip",
                defaultValue: "Re-check installed MCP clients"
            )
        )
        self.importBookmarksButton = GotooPillButton(
            title: GotooL10n.text("welcome.bookmarks.importButton", defaultValue: "Import Bookmarks…"),
            symbol: "square.and.arrow.down",
            style: .neutral,
            tooltip: GotooL10n.text(
                "welcome.bookmarks.importButtonTooltip",
                defaultValue: "Choose a FileZilla, Cyberduck, Transmit, ForkLift export, or ~/.ssh/config file"
            )
        )
        self.refreshBookmarksButton = GotooPillButton(
            title: GotooL10n.text("welcome.bookmarks.refreshButton", defaultValue: "Refresh"),
            symbol: "arrow.clockwise",
            style: .neutral,
            tooltip: GotooL10n.text(
                "welcome.bookmarks.refreshTooltip",
                defaultValue: "Re-check installed bookmark stores"
            )
        )
        self.skipButton = GotooPillButton(
            title: GotooL10n.text("welcome.button.skip", defaultValue: "Skip for Now"),
            style: .ghost,
            tooltip: GotooL10n.text("welcome.button.skipTooltip", defaultValue: "Close setup guide and browse files (Esc)")
        )
        self.getStartedButton = GotooPillButton(
            title: GotooL10n.text("welcome.button.getStarted", defaultValue: "Get Started"),
            style: .accent,
            tooltip: GotooL10n.text("welcome.button.getStartedTooltip", defaultValue: "Finish setup and start using Gotoo")
        )
        self.aiRuntimeRows = LocalModelRuntimeKind.allCases.map { RuntimeRowView(runtime: $0) }

        let windowRect = NSRect(x: 0, y: 0, width: 580, height: 640)
        let win = NSWindow(
            contentRect: windowRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.minSize = NSSize(width: 520, height: 520)
        win.title = GotooL10n.text("welcome.windowTitle", defaultValue: "Welcome to Gotoo")
        win.isReleasedWhenClosed = false
        win.center()

        super.init(window: win)
        win.delegate = self

        buildUI()
        registerForThemeUpdates()
        installObservers()
        refreshLiveStatus()
        detectLocalRuntimesAsync()
        detectMCPClientsAsync()
        detectBookmarkSourcesAsync()
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let observer = appDidBecomeActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        localAIDetectionTask?.cancel()
        mcpDetectionTask?.cancel()
        bookmarkDetectionTask?.cancel()
        if let id = shortcutsObserverID, let stateRef = observedState {
            Task { @MainActor in
                stateRef.removeObserver(id)
            }
        }
        if let id = aiSettingsObserverID, let stateRef = observedState {
            Task { @MainActor in
                stateRef.removeObserver(id)
            }
        }
    }

    // MARK: - Window Lifecycle & Accessibility

    public override func keyViewLoopRoots() -> [NSView] {
        var roots: [NSView] = [
            fdaOpenSettingsButton,
            shortcutPresetSeg,
            setDefaultFMButton,
            openAIPrefsButton,
            refreshLocalAIButton,
        ]
        for row in mcpClientRows {
            roots.append(contentsOf: row.focusableActionButtons)
        }
        roots.append(openMCPPrefsButton)
        roots.append(refreshMCPButton)
        for row in bookmarkSourceRows {
            roots.append(row.importButton)
        }
        roots.append(importBookmarksButton)
        roots.append(refreshBookmarksButton)
        roots.append(skipButton)
        roots.append(getStartedButton)
        return roots
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        fdaOpenSettingsButton
    }

    public func windowDidResize(_ notification: Notification) {
        layoutAll()
    }

    public func windowWillClose(_ notification: Notification) {
        markOnboardingCompletedIfNeeded()
        localAIDetectionTask?.cancel()
        localAIDetectionTask = nil
        mcpDetectionTask?.cancel()
        mcpDetectionTask = nil
        bookmarkDetectionTask?.cancel()
        bookmarkDetectionTask = nil
        defaultFileManagerTask?.cancel()
        defaultFileManagerTask = nil
        mcpMutationTask?.cancel()
        mcpMutationTask = nil
        announcementService.cancelPending(for: .welcome)
        cleanupObservers()
        onDismissed?()
    }

    // MARK: - Live Status Refresh

    public func refreshLiveStatus() {
        hasFullDiskAccess = fullDiskAccessChecker()
        defaultFileManagerStatus = defaultFileManagerService.currentStatus()
        updateFullDiskAccessUI()
        updateShortcutPresetUI()
        updateDefaultFileManagerUI()
        updateBookmarkCountBadgeUI()
        layoutAll()
    }

    public func detectLocalRuntimesAsync() {
        runLocalRuntimeDetection(announceOnlyOnChange: false)
    }

    private func runLocalRuntimeDetection(announceOnlyOnChange: Bool) {
        localRuntimeDetectGeneration &+= 1
        let generation = localRuntimeDetectGeneration
        isDetectingLocalRuntimes = true
        updateLocalAIRuntimesUI()

        localAIDetectionTask?.cancel()
        let detector = localRuntimeDetector
        localAIDetectionTask = Task { @MainActor [weak self] in
            let detected = await detector()
            guard let self, !Task.isCancelled, self.localRuntimeDetectGeneration == generation else { return }
            let previousStatuses = self.localRuntimeStatuses
            let hadCompleted = self.hasCompletedLocalRuntimeDetection
            self.isDetectingLocalRuntimes = false
            self.hasCompletedLocalRuntimeDetection = true
            self.localRuntimeStatuses = detected
            self.updateLocalAIRuntimesUI()
            self.applyTheme()
            if !announceOnlyOnChange || !hadCompleted || detected != previousStatuses {
                self.announceLocalRuntimeDetectionSummary(detected)
            }
        }
    }

    public func detectMCPClientsAsync() {
        runMCPClientDetection(announceOnlyOnChange: false)
    }

    private func runMCPClientDetection(announceOnlyOnChange: Bool) {
        mcpClientDetectGeneration &+= 1
        let generation = mcpClientDetectGeneration
        isDetectingMCPClients = true
        updateMCPClientsUI()

        mcpDetectionTask?.cancel()
        let detector = mcpClientDetector
        mcpDetectionTask = Task { @MainActor [weak self] in
            let detected = await detector()
            guard let self, !Task.isCancelled, self.mcpClientDetectGeneration == generation else { return }
            let previousStatuses = self.mcpClientStatuses
            let hadCompleted = self.hasCompletedMCPClientDetection
            self.isDetectingMCPClients = false
            self.hasCompletedMCPClientDetection = true
            self.mcpClientStatuses = detected
            self.updateMCPClientsUI()
            self.applyTheme()
            self.rebuildKeyViewLoop()
            if !announceOnlyOnChange || !hadCompleted || detected != previousStatuses {
                self.announceMCPClientDetectionSummary(detected)
            }
        }
    }

    public func detectBookmarkSourcesAsync() {
        runBookmarkSourceDetection(announceOnlyOnChange: false)
    }

    private func runBookmarkSourceDetection(announceOnlyOnChange: Bool) {
        bookmarkDetectGeneration &+= 1
        let generation = bookmarkDetectGeneration
        isDetectingBookmarkSources = true
        updateBookmarkSourcesUI()

        bookmarkDetectionTask?.cancel()
        let detector = bookmarkSourceDetector
        bookmarkDetectionTask = Task { @MainActor [weak self] in
            let detected = await detector()
            guard let self, !Task.isCancelled, self.bookmarkDetectGeneration == generation else { return }
            let previousSources = self.detectedBookmarkSources
            let hadCompleted = self.hasCompletedBookmarkSourceDetection
            self.isDetectingBookmarkSources = false
            self.hasCompletedBookmarkSourceDetection = true
            self.detectedBookmarkSources = detected
            self.updateBookmarkSourcesUI()
            self.applyTheme()
            self.rebuildKeyViewLoop()
            if !announceOnlyOnChange || !hadCompleted || detected != previousSources {
                self.announceBookmarkSourceDetectionSummary(detected)
            }
        }
    }

    // MARK: - Theme & Text Scale

    public func applyTheme() {
        guard let win = window else { return }
        let theme = state.resolvedTheme
        win.appearance = theme.appearance
        win.backgroundColor = theme.windowBackground

        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = theme.windowBackground.cgColor
        documentView.wantsLayer = true
        documentView.layer?.backgroundColor = theme.windowBackground.cgColor

        headerTitleLabel.font = DesignTokens.fontTitle(18)
        headerTitleLabel.textColor = theme.inkPrimary
        headerSubtitleLabel.font = DesignTokens.fontBody(12.5)
        headerSubtitleLabel.textColor = theme.inkSecondary

        let cardBorderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let cardBorderColor = theme.isIncreasedContrast ? theme.strokeStrong.cgColor : theme.hairline.cgColor
        for card in [fdaCard, shortcutCard, defaultFMCard, aiCard, mcpCard, bookmarkCard] {
            card.wantsLayer = true
            card.layer?.cornerRadius = DesignTokens.radiusCard
            card.layer?.backgroundColor = theme.surfaceRaised.cgColor
            card.layer?.borderWidth = cardBorderWidth
            card.layer?.borderColor = cardBorderColor
        }

        // Full Disk Access card
        fdaIconView.tintColor = hasFullDiskAccess ? theme.success : theme.accent
        fdaTitleLabel.font = DesignTokens.fontMedium(13)
        fdaTitleLabel.textColor = theme.inkPrimary
        fdaDescriptionLabel.font = DesignTokens.fontBody(12)
        fdaDescriptionLabel.textColor = theme.inkSecondary
        fdaFeedbackLabel.font = DesignTokens.fontSmall(11.5)
        fdaFeedbackLabel.textColor = theme.accessibleTextColor(
            fdaFeedbackIsError ? theme.danger : theme.inkSecondary,
            over: theme.surfaceRaised
        )
        fdaBadge.applyTheme()
        fdaOpenSettingsButton.applyTheme()

        // Shortcut Preset card
        shortcutIconView.tintColor = theme.accent
        shortcutTitleLabel.font = DesignTokens.fontMedium(13)
        shortcutTitleLabel.textColor = theme.inkPrimary
        shortcutSummaryLabel.font = DesignTokens.fontBody(12)
        shortcutSummaryLabel.textColor = theme.inkSecondary
        shortcutPresetSeg.applyTheme()

        // Default File Manager card
        defaultFMIconView.tintColor = defaultFileManagerStatus.isGotooDefault ? theme.success : theme.accent
        defaultFMTitleLabel.font = DesignTokens.fontMedium(13)
        defaultFMTitleLabel.textColor = theme.inkPrimary
        defaultFMDescriptionLabel.font = DesignTokens.fontBody(12)
        defaultFMDescriptionLabel.textColor = theme.inkSecondary
        defaultFMFeedbackLabel.font = DesignTokens.fontSmall(11.5)
        defaultFMFeedbackLabel.textColor = theme.accessibleTextColor(
            defaultFileManagerFeedbackIsError ? theme.danger : theme.inkSecondary,
            over: theme.surfaceRaised
        )
        defaultFMBadge.applyTheme()
        setDefaultFMButton.applyTheme()

        // Local AI card
        aiIconView.tintColor = theme.accent
        aiTitleLabel.font = DesignTokens.fontMedium(13)
        aiTitleLabel.textColor = theme.inkPrimary
        aiDescriptionLabel.font = DesignTokens.fontBody(12)
        aiDescriptionLabel.textColor = theme.inkSecondary
        for row in aiRuntimeRows {
            row.applyTheme(theme)
        }
        openAIPrefsButton.applyTheme()
        refreshLocalAIButton.applyTheme()

        // MCP Clients card
        mcpIconView.tintColor = theme.accent
        mcpTitleLabel.font = DesignTokens.fontMedium(13)
        mcpTitleLabel.textColor = theme.inkPrimary
        mcpDescriptionLabel.font = DesignTokens.fontBody(12)
        mcpDescriptionLabel.textColor = theme.inkSecondary
        mcpEmptyOrLoadingLabel.font = DesignTokens.fontSmall(11.5)
        mcpEmptyOrLoadingLabel.textColor = theme.inkSecondary
        mcpFeedbackLabel.font = DesignTokens.fontSmall(11.5)
        mcpFeedbackLabel.textColor = theme.accessibleTextColor(
            mcpFeedbackIsError ? theme.danger : theme.success,
            over: theme.surfaceRaised
        )
        for row in mcpClientRows {
            row.applyTheme(theme)
        }
        openMCPPrefsButton.applyTheme()
        refreshMCPButton.applyTheme()

        // Remote Servers & Bookmarks card
        bookmarkIconView.tintColor = state.settings.savedServers.isEmpty ? theme.accent : theme.success
        bookmarkTitleLabel.font = DesignTokens.fontMedium(13)
        bookmarkTitleLabel.textColor = theme.inkPrimary
        bookmarkDescriptionLabel.font = DesignTokens.fontBody(12)
        bookmarkDescriptionLabel.textColor = theme.inkSecondary
        bookmarkEmptyOrLoadingLabel.font = DesignTokens.fontSmall(11.5)
        bookmarkEmptyOrLoadingLabel.textColor = theme.inkSecondary
        bookmarkCountBadge.applyTheme()
        for row in bookmarkSourceRows {
            row.applyTheme(theme)
        }
        importBookmarksButton.applyTheme()
        refreshBookmarksButton.applyTheme()

        // Footer
        footerDivider.wantsLayer = true
        footerDivider.layer?.backgroundColor = theme.hairline.cgColor
        skipButton.applyTheme()
        getStartedButton.applyTheme()

        layoutAll()
    }

    public func applyTextScale() {
        applyTheme()
    }

    // MARK: - Build UI

    private func buildUI() {
        guard let win = window else { return }

        rootView.frame = NSRect(origin: .zero, size: win.contentRect(forFrameRect: win.frame).size)
        rootView.onCancel = { [weak self] in
            self?.skipClicked()
        }
        win.contentView = rootView

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = documentView
        rootView.addSubview(scrollView)

        // Header
        appIconView.image = NSApp.applicationIconImage
        appIconView.imageScaling = .scaleProportionallyUpOrDown
        appIconView.setAccessibilityElement(false)
        documentView.addSubview(appIconView)

        headerTitleLabel.stringValue = GotooL10n.text("welcome.header.title", defaultValue: "Welcome to Gotoo")
        documentView.addSubview(headerTitleLabel)

        headerSubtitleLabel.stringValue = GotooL10n.text(
            "welcome.header.subtitle",
            defaultValue: "Configure permissions, shortcuts, and local tools now, or skip and start browsing immediately."
        )
        documentView.addSubview(headerSubtitleLabel)

        // Card 1: Full Disk Access
        fdaTitleLabel.stringValue = GotooL10n.text("welcome.fda.title", defaultValue: "Full Disk Access")
        fdaDescriptionLabel.stringValue = GotooL10n.text(
            "welcome.fda.description",
            defaultValue:
                "Allow Gotoo to browse Desktop, Documents, Downloads, external drives, and clean up leftover app files smoothly. Status updates automatically when you return to Gotoo."
        )
        fdaOpenSettingsButton.target = self
        fdaOpenSettingsButton.action = #selector(openFullDiskAccessSettingsClicked)
        fdaOpenSettingsButton.identifier = NSUserInterfaceItemIdentifier("welcome.fda.openSettingsBtn")
        fdaFeedbackLabel.isHidden = true
        fdaCard.addSubview(fdaIconView)
        fdaCard.addSubview(fdaTitleLabel)
        fdaCard.addSubview(fdaBadge)
        fdaCard.addSubview(fdaDescriptionLabel)
        fdaCard.addSubview(fdaFeedbackLabel)
        fdaCard.addSubview(fdaOpenSettingsButton)
        documentView.addSubview(fdaCard)

        // Card 2: Shortcut Preset
        shortcutTitleLabel.stringValue = GotooL10n.text("welcome.shortcuts.title", defaultValue: "Keyboard Shortcuts")
        shortcutPresetSeg.configure(titles: ShortcutPreset.allCases.map(\.localizedTitle))
        shortcutPresetSeg.identifier = NSUserInterfaceItemIdentifier("welcome.shortcuts.presetSeg")
        shortcutPresetSeg.onSelect = { [weak self] idx in
            guard let self, let preset = ShortcutPreset.allCases[safe: idx] else { return }
            self.applySelectedShortcutPreset(preset)
        }
        GotooAccessibilityHelpers.associateLabel(
            shortcutTitleLabel,
            with: shortcutPresetSeg,
            fallbackLabel: shortcutTitleLabel.stringValue
        )
        shortcutCard.addSubview(shortcutIconView)
        shortcutCard.addSubview(shortcutTitleLabel)
        shortcutCard.addSubview(shortcutPresetSeg)
        shortcutCard.addSubview(shortcutSummaryLabel)
        documentView.addSubview(shortcutCard)

        // Card 3: Default File Manager
        defaultFMTitleLabel.stringValue = GotooL10n.text("welcome.defaultFM.title", defaultValue: "Default File Manager")
        setDefaultFMButton.target = self
        setDefaultFMButton.action = #selector(setDefaultFileManagerClicked)
        setDefaultFMButton.identifier = NSUserInterfaceItemIdentifier("welcome.defaultFM.setBtn")
        defaultFMFeedbackLabel.isHidden = true
        defaultFMCard.addSubview(defaultFMIconView)
        defaultFMCard.addSubview(defaultFMTitleLabel)
        defaultFMCard.addSubview(defaultFMBadge)
        defaultFMCard.addSubview(defaultFMDescriptionLabel)
        defaultFMCard.addSubview(defaultFMFeedbackLabel)
        defaultFMCard.addSubview(setDefaultFMButton)
        documentView.addSubview(defaultFMCard)

        // Card 4: Local AI Readiness
        aiTitleLabel.stringValue = GotooL10n.text("welcome.ai.title", defaultValue: "Local AI Readiness")
        aiDescriptionLabel.stringValue = GotooL10n.text(
            "welcome.ai.description",
            defaultValue: "Gotoo detects local runtimes on this Mac so you can use private, on-device AI workflows."
        )
        openAIPrefsButton.target = self
        openAIPrefsButton.action = #selector(openAIPreferencesClicked)
        openAIPrefsButton.identifier = NSUserInterfaceItemIdentifier("welcome.ai.openPrefsBtn")
        refreshLocalAIButton.target = self
        refreshLocalAIButton.action = #selector(refreshLocalAIClicked)
        refreshLocalAIButton.identifier = NSUserInterfaceItemIdentifier("welcome.ai.refreshBtn")
        refreshLocalAIButton.setAccessibilityLabel(
            GotooL10n.text("welcome.ai.refreshA11yLabel", defaultValue: "Refresh Local AI Readiness")
        )
        aiCard.addSubview(aiIconView)
        aiCard.addSubview(aiTitleLabel)
        aiCard.addSubview(aiDescriptionLabel)
        for row in aiRuntimeRows {
            aiCard.addSubview(row)
        }
        aiCard.addSubview(openAIPrefsButton)
        aiCard.addSubview(refreshLocalAIButton)
        documentView.addSubview(aiCard)

        // Card 5: MCP Clients
        mcpTitleLabel.stringValue = GotooL10n.text("welcome.mcp.title", defaultValue: "MCP Clients")
        mcpDescriptionLabel.stringValue = GotooL10n.text(
            "welcome.mcp.description",
            defaultValue: "Connect detected AI assistants to Gotoo's local --mcp-stdio server with one click."
        )
        mcpEmptyOrLoadingLabel.stringValue = GotooL10n.text(
            "welcome.mcp.checking",
            defaultValue: "Checking installed MCP clients…"
        )
        mcpFeedbackLabel.isHidden = true
        openMCPPrefsButton.target = self
        openMCPPrefsButton.action = #selector(openAIPreferencesClicked)
        openMCPPrefsButton.identifier = NSUserInterfaceItemIdentifier("welcome.mcp.openPrefsBtn")
        refreshMCPButton.target = self
        refreshMCPButton.action = #selector(refreshMCPClientsClicked)
        refreshMCPButton.identifier = NSUserInterfaceItemIdentifier("welcome.mcp.refreshBtn")
        refreshMCPButton.setAccessibilityLabel(
            GotooL10n.text("welcome.mcp.refreshA11yLabel", defaultValue: "Refresh MCP Clients")
        )
        mcpCard.addSubview(mcpIconView)
        mcpCard.addSubview(mcpTitleLabel)
        mcpCard.addSubview(mcpDescriptionLabel)
        mcpCard.addSubview(mcpEmptyOrLoadingLabel)
        mcpCard.addSubview(mcpFeedbackLabel)
        mcpCard.addSubview(openMCPPrefsButton)
        mcpCard.addSubview(refreshMCPButton)
        documentView.addSubview(mcpCard)

        // Card 6: Remote Servers & Bookmarks
        bookmarkTitleLabel.stringValue = GotooL10n.text(
            "welcome.bookmarks.title",
            defaultValue: "Remote Servers & Bookmarks"
        )
        bookmarkDescriptionLabel.stringValue = GotooL10n.text(
            "welcome.bookmarks.description",
            defaultValue: "Migrate saved SFTP, WebDAV, SMB, FTP, and SSH bookmarks from FileZilla, Cyberduck, Transmit, ForkLift, or ~/.ssh/config."
        )
        bookmarkEmptyOrLoadingLabel.stringValue = GotooL10n.text(
            "welcome.bookmarks.checking",
            defaultValue: "Checking installed bookmark stores…"
        )
        importBookmarksButton.target = self
        importBookmarksButton.action = #selector(importBookmarksClicked)
        importBookmarksButton.identifier = NSUserInterfaceItemIdentifier("welcome.bookmarks.importBtn")
        refreshBookmarksButton.target = self
        refreshBookmarksButton.action = #selector(refreshBookmarkSourcesClicked)
        refreshBookmarksButton.identifier = NSUserInterfaceItemIdentifier("welcome.bookmarks.refreshBtn")
        refreshBookmarksButton.setAccessibilityLabel(
            GotooL10n.text("welcome.bookmarks.refreshA11yLabel", defaultValue: "Refresh Remote Servers & Bookmarks")
        )
        bookmarkCard.addSubview(bookmarkIconView)
        bookmarkCard.addSubview(bookmarkTitleLabel)
        bookmarkCard.addSubview(bookmarkCountBadge)
        bookmarkCard.addSubview(bookmarkDescriptionLabel)
        bookmarkCard.addSubview(bookmarkEmptyOrLoadingLabel)
        bookmarkCard.addSubview(importBookmarksButton)
        bookmarkCard.addSubview(refreshBookmarksButton)
        documentView.addSubview(bookmarkCard)

        // Footer
        skipButton.target = self
        skipButton.action = #selector(skipClicked)
        skipButton.identifier = NSUserInterfaceItemIdentifier("welcome.skipBtn")
        getStartedButton.target = self
        getStartedButton.action = #selector(getStartedClicked)
        getStartedButton.identifier = NSUserInterfaceItemIdentifier("welcome.getStartedBtn")
        rootView.addSubview(footerDivider)
        rootView.addSubview(skipButton)
        rootView.addSubview(getStartedButton)
    }

    private func layoutAll() {
        let contentBounds = rootView.bounds
        let buttonH = max(28, DesignTokens.scaledDimension(28))
        let footerH = max(56, buttonH + 24)
        let padX: CGFloat = 22
        let cardPad: CGFloat = 14
        let cardGap: CGFloat = 12

        scrollView.frame = NSRect(x: 0, y: 0, width: contentBounds.width, height: max(0, contentBounds.height - footerH))
        footerDivider.frame = NSRect(x: 0, y: contentBounds.height - footerH, width: contentBounds.width, height: DesignTokens.strokeHairline)

        let footerY = contentBounds.height - footerH + floor((footerH - buttonH) / 2)
        let availableFooterW = max(160, contentBounds.width - padX * 2)
        let footerGap: CGFloat = 12
        var getStartedW = min(availableFooterW, max(112, ceil(getStartedButton.intrinsicContentSize.width) + 20))
        var skipW = min(availableFooterW, max(100, ceil(skipButton.intrinsicContentSize.width) + 18))
        if skipW + footerGap + getStartedW > availableFooterW {
            let maxEach = max(80, floor((availableFooterW - footerGap) / 2))
            getStartedW = min(getStartedW, maxEach)
            skipW = min(skipW, max(80, availableFooterW - footerGap - getStartedW))
        }
        getStartedButton.frame = NSRect(x: contentBounds.width - padX - getStartedW, y: footerY, width: getStartedW, height: buttonH)
        skipButton.frame = NSRect(x: padX, y: footerY, width: skipW, height: buttonH)

        let docW = scrollView.contentSize.width > 0 ? scrollView.contentSize.width : contentBounds.width
        let cardW = max(240, docW - padX * 2)
        var y: CGFloat = 18

        // Header
        let iconSize: CGFloat = 44
        appIconView.frame = NSRect(x: padX, y: y, width: iconSize, height: iconSize)
        let headerTextX = padX + iconSize + 12
        let headerTextW = max(140, docW - headerTextX - padX)
        headerTitleLabel.frame = NSRect(x: headerTextX, y: y, width: headerTextW, height: DesignTokens.scaledDimension(24))
        let subtitleH = measuredWrappingHeight(headerSubtitleLabel, width: headerTextW)
        headerSubtitleLabel.frame = NSRect(x: headerTextX, y: headerTitleLabel.frame.maxY + 2, width: headerTextW, height: subtitleH)
        y = max(appIconView.frame.maxY, headerSubtitleLabel.frame.maxY) + 16

        // Card 1: Full Disk Access
        y = layoutFullDiskAccessCard(x: padX, y: y, width: cardW, pad: cardPad) + cardGap

        // Card 2: Shortcut Preset
        y = layoutShortcutPresetCard(x: padX, y: y, width: cardW, pad: cardPad) + cardGap

        // Card 3: Default File Manager
        y = layoutDefaultFileManagerCard(x: padX, y: y, width: cardW, pad: cardPad) + cardGap

        // Card 4: Local AI Readiness
        y = layoutLocalAICard(x: padX, y: y, width: cardW, pad: cardPad) + cardGap

        // Card 5: MCP Clients
        y = layoutMCPClientsCard(x: padX, y: y, width: cardW, pad: cardPad) + cardGap

        // Card 6: Remote Servers & Bookmarks
        y = layoutRemoteServersCard(x: padX, y: y, width: cardW, pad: cardPad) + 18

        documentView.frame = NSRect(x: 0, y: 0, width: docW, height: max(scrollView.bounds.height, y))
    }

    private func layoutFullDiskAccessCard(x: CGFloat, y: CGFloat, width: CGFloat, pad: CGFloat) -> CGFloat {
        let innerW = width - pad * 2
        let badgeSize = fdaBadge.intrinsicContentSize
        let badgeW = min(max(76, ceil(badgeSize.width)), innerW * 0.45)
        let badgeH = max(DesignTokens.scaledDimension(20), ceil(badgeSize.height))
        let titleRowH = max(badgeH, DesignTokens.scaledDimension(22))

        fdaIconView.frame = NSRect(x: pad, y: pad, width: 18, height: titleRowH)
        fdaBadge.frame = NSRect(
            x: width - pad - badgeW,
            y: pad + floor((titleRowH - badgeH) / 2),
            width: badgeW,
            height: badgeH
        )
        fdaTitleLabel.frame = NSRect(
            x: fdaIconView.frame.maxX + 8,
            y: pad,
            width: max(80, fdaBadge.frame.minX - (fdaIconView.frame.maxX + 16)),
            height: titleRowH
        )

        var cursorY = pad + titleRowH + 6
        let descH = measuredWrappingHeight(fdaDescriptionLabel, width: innerW)
        fdaDescriptionLabel.frame = NSRect(x: pad, y: cursorY, width: innerW, height: descH)
        cursorY += descH

        if let feedback = fdaFeedback, !feedback.isEmpty {
            fdaFeedbackLabel.isHidden = false
            fdaFeedbackLabel.stringValue = feedback
            cursorY += 6
            let feedbackH = measuredWrappingHeight(fdaFeedbackLabel, width: innerW)
            fdaFeedbackLabel.frame = NSRect(x: pad, y: cursorY, width: innerW, height: feedbackH)
            cursorY += feedbackH
        } else {
            fdaFeedbackLabel.isHidden = true
            fdaFeedbackLabel.frame = .zero
        }

        let btnH = max(26, DesignTokens.scaledDimension(26))
        let btnW = min(innerW, max(140, ceil(fdaOpenSettingsButton.intrinsicContentSize.width) + 18))
        cursorY += 10
        fdaOpenSettingsButton.frame = NSRect(x: pad, y: cursorY, width: btnW, height: btnH)

        let cardH = cursorY + btnH + pad
        fdaCard.frame = NSRect(x: x, y: y, width: width, height: cardH)
        return y + cardH
    }

    private func layoutShortcutPresetCard(x: CGFloat, y: CGFloat, width: CGFloat, pad: CGFloat) -> CGFloat {
        let innerW = width - pad * 2
        let segH = max(DesignTokens.scaledDimension(26), ceil(shortcutPresetSeg.intrinsicContentSize.height))
        let segNaturalW = max(196, ceil(shortcutPresetSeg.intrinsicContentSize.width) + 8)
        let titleNeededW = ceil(shortcutTitleLabel.intrinsicContentSize.width)
        let iconAndGapW: CGFloat = 18 + 8
        let titleSegGap: CGFloat = 12

        let summaryY: CGFloat
        if iconAndGapW + titleNeededW + titleSegGap + segNaturalW <= innerW {
            let titleRowH = max(segH, DesignTokens.scaledDimension(22))
            shortcutIconView.frame = NSRect(x: pad, y: pad, width: 18, height: titleRowH)
            shortcutPresetSeg.frame = NSRect(
                x: width - pad - segNaturalW,
                y: pad + floor((titleRowH - segH) / 2),
                width: segNaturalW,
                height: segH
            )
            shortcutTitleLabel.frame = NSRect(
                x: shortcutIconView.frame.maxX + 8,
                y: pad,
                width: max(80, shortcutPresetSeg.frame.minX - (shortcutIconView.frame.maxX + titleSegGap)),
                height: titleRowH
            )
            summaryY = pad + titleRowH + 6
        } else {
            let titleRowH = max(22, DesignTokens.scaledDimension(22))
            shortcutIconView.frame = NSRect(x: pad, y: pad, width: 18, height: titleRowH)
            shortcutTitleLabel.frame = NSRect(
                x: shortcutIconView.frame.maxX + 8,
                y: pad,
                width: max(80, innerW - iconAndGapW),
                height: titleRowH
            )
            let segY = pad + titleRowH + 8
            let segW = min(innerW, segNaturalW)
            shortcutPresetSeg.frame = NSRect(x: pad, y: segY, width: segW, height: segH)
            summaryY = segY + segH + 8
        }

        let summaryH = measuredWrappingHeight(shortcutSummaryLabel, width: innerW)
        shortcutSummaryLabel.frame = NSRect(x: pad, y: summaryY, width: innerW, height: summaryH)

        let cardH = summaryY + summaryH + pad
        shortcutCard.frame = NSRect(x: x, y: y, width: width, height: cardH)
        return y + cardH
    }

    private func layoutDefaultFileManagerCard(x: CGFloat, y: CGFloat, width: CGFloat, pad: CGFloat) -> CGFloat {
        let innerW = width - pad * 2
        let badgeSize = defaultFMBadge.intrinsicContentSize
        let badgeW = min(max(76, ceil(badgeSize.width)), innerW * 0.45)
        let badgeH = max(DesignTokens.scaledDimension(20), ceil(badgeSize.height))
        let titleRowH = max(badgeH, DesignTokens.scaledDimension(22))

        defaultFMIconView.frame = NSRect(x: pad, y: pad, width: 18, height: titleRowH)
        defaultFMBadge.frame = NSRect(
            x: width - pad - badgeW,
            y: pad + floor((titleRowH - badgeH) / 2),
            width: badgeW,
            height: badgeH
        )
        defaultFMTitleLabel.frame = NSRect(
            x: defaultFMIconView.frame.maxX + 8,
            y: pad,
            width: max(80, defaultFMBadge.frame.minX - (defaultFMIconView.frame.maxX + 16)),
            height: titleRowH
        )

        var cursorY = pad + titleRowH + 6
        let descH = measuredWrappingHeight(defaultFMDescriptionLabel, width: innerW)
        defaultFMDescriptionLabel.frame = NSRect(x: pad, y: cursorY, width: innerW, height: descH)
        cursorY += descH

        if let feedback = defaultFileManagerFeedback, !feedback.isEmpty {
            defaultFMFeedbackLabel.isHidden = false
            defaultFMFeedbackLabel.stringValue = feedback
            cursorY += 6
            let feedbackH = measuredWrappingHeight(defaultFMFeedbackLabel, width: innerW)
            defaultFMFeedbackLabel.frame = NSRect(x: pad, y: cursorY, width: innerW, height: feedbackH)
            cursorY += feedbackH
        } else {
            defaultFMFeedbackLabel.isHidden = true
            defaultFMFeedbackLabel.frame = .zero
        }

        let btnH = max(26, DesignTokens.scaledDimension(26))
        let btnW = min(innerW, max(124, ceil(setDefaultFMButton.intrinsicContentSize.width) + 18))
        cursorY += 10
        setDefaultFMButton.frame = NSRect(x: pad, y: cursorY, width: btnW, height: btnH)

        let cardH = cursorY + btnH + pad
        defaultFMCard.frame = NSRect(x: x, y: y, width: width, height: cardH)
        return y + cardH
    }

    private func layoutLocalAICard(x: CGFloat, y: CGFloat, width: CGFloat, pad: CGFloat) -> CGFloat {
        let innerW = width - pad * 2
        let titleRowH = max(22, DesignTokens.scaledDimension(22))

        aiIconView.frame = NSRect(x: pad, y: pad, width: 18, height: titleRowH)
        aiTitleLabel.frame = NSRect(
            x: aiIconView.frame.maxX + 8,
            y: pad,
            width: max(80, innerW - 26),
            height: titleRowH
        )

        var cursorY = pad + titleRowH + 6
        let descH = measuredWrappingHeight(aiDescriptionLabel, width: innerW)
        aiDescriptionLabel.frame = NSRect(x: pad, y: cursorY, width: innerW, height: descH)
        cursorY += descH + 8

        let rowH = max(24, DesignTokens.scaledDimension(24))
        for row in aiRuntimeRows {
            row.frame = NSRect(x: pad, y: cursorY, width: innerW, height: rowH)
            row.layoutSubtree()
            cursorY += rowH + 4
        }

        cursorY += 6
        let actionsBottomY = layoutCardActionRow(
            primaryButton: openAIPrefsButton,
            secondaryButton: refreshLocalAIButton,
            pad: pad,
            innerW: innerW,
            startY: cursorY,
            minPrimaryWidth: 136
        )

        let cardH = actionsBottomY + pad
        aiCard.frame = NSRect(x: x, y: y, width: width, height: cardH)
        return y + cardH
    }

    private func layoutMCPClientsCard(x: CGFloat, y: CGFloat, width: CGFloat, pad: CGFloat) -> CGFloat {
        let innerW = width - pad * 2
        let titleRowH = max(22, DesignTokens.scaledDimension(22))

        mcpIconView.frame = NSRect(x: pad, y: pad, width: 18, height: titleRowH)
        mcpTitleLabel.frame = NSRect(
            x: mcpIconView.frame.maxX + 8,
            y: pad,
            width: max(80, innerW - 26),
            height: titleRowH
        )

        var cursorY = pad + titleRowH + 6
        let descH = measuredWrappingHeight(mcpDescriptionLabel, width: innerW)
        mcpDescriptionLabel.frame = NSRect(x: pad, y: cursorY, width: innerW, height: descH)
        cursorY += descH + 8

        if mcpClientRows.isEmpty {
            mcpEmptyOrLoadingLabel.isHidden = false
            let emptyH = measuredWrappingHeight(mcpEmptyOrLoadingLabel, width: innerW)
            mcpEmptyOrLoadingLabel.frame = NSRect(x: pad, y: cursorY, width: innerW, height: emptyH)
            cursorY += emptyH + 6
        } else {
            mcpEmptyOrLoadingLabel.isHidden = true
            mcpEmptyOrLoadingLabel.frame = .zero
            for row in mcpClientRows {
                let rowH = row.preferredHeight(forWidth: innerW)
                row.frame = NSRect(x: pad, y: cursorY, width: innerW, height: rowH)
                row.layoutSubtree()
                cursorY += rowH + 4
            }
        }

        if let feedback = mcpFeedback, !feedback.isEmpty {
            mcpFeedbackLabel.isHidden = false
            mcpFeedbackLabel.stringValue = feedback
            cursorY += 4
            let feedbackH = measuredWrappingHeight(mcpFeedbackLabel, width: innerW)
            mcpFeedbackLabel.frame = NSRect(x: pad, y: cursorY, width: innerW, height: feedbackH)
            cursorY += feedbackH + 4
        } else {
            mcpFeedbackLabel.isHidden = true
            mcpFeedbackLabel.frame = .zero
        }

        cursorY += 4
        let actionsBottomY = layoutCardActionRow(
            primaryButton: openMCPPrefsButton,
            secondaryButton: refreshMCPButton,
            pad: pad,
            innerW: innerW,
            startY: cursorY,
            minPrimaryWidth: 144
        )

        let cardH = actionsBottomY + pad
        mcpCard.frame = NSRect(x: x, y: y, width: width, height: cardH)
        return y + cardH
    }

    private func layoutRemoteServersCard(x: CGFloat, y: CGFloat, width: CGFloat, pad: CGFloat) -> CGFloat {
        let innerW = width - pad * 2
        let badgeSize = bookmarkCountBadge.intrinsicContentSize
        let badgeW = min(max(76, ceil(badgeSize.width)), innerW * 0.45)
        let badgeH = max(DesignTokens.scaledDimension(20), ceil(badgeSize.height))
        let titleRowH = max(badgeH, DesignTokens.scaledDimension(22))

        bookmarkIconView.frame = NSRect(x: pad, y: pad, width: 18, height: titleRowH)
        bookmarkCountBadge.frame = NSRect(
            x: width - pad - badgeW,
            y: pad + floor((titleRowH - badgeH) / 2),
            width: badgeW,
            height: badgeH
        )
        bookmarkTitleLabel.frame = NSRect(
            x: bookmarkIconView.frame.maxX + 8,
            y: pad,
            width: max(80, bookmarkCountBadge.frame.minX - (bookmarkIconView.frame.maxX + 16)),
            height: titleRowH
        )

        var cursorY = pad + titleRowH + 6
        let descH = measuredWrappingHeight(bookmarkDescriptionLabel, width: innerW)
        bookmarkDescriptionLabel.frame = NSRect(x: pad, y: cursorY, width: innerW, height: descH)
        cursorY += descH + 8

        if bookmarkSourceRows.isEmpty {
            bookmarkEmptyOrLoadingLabel.isHidden = false
            let emptyH = measuredWrappingHeight(bookmarkEmptyOrLoadingLabel, width: innerW)
            bookmarkEmptyOrLoadingLabel.frame = NSRect(x: pad, y: cursorY, width: innerW, height: emptyH)
            cursorY += emptyH + 6
        } else {
            bookmarkEmptyOrLoadingLabel.isHidden = true
            bookmarkEmptyOrLoadingLabel.frame = .zero
            for row in bookmarkSourceRows {
                let rowH = row.preferredHeight(forWidth: innerW)
                row.frame = NSRect(x: pad, y: cursorY, width: innerW, height: rowH)
                row.layoutSubtree()
                cursorY += rowH + 6
            }
        }

        cursorY += 4
        let actionsBottomY = layoutCardActionRow(
            primaryButton: importBookmarksButton,
            secondaryButton: refreshBookmarksButton,
            pad: pad,
            innerW: innerW,
            startY: cursorY,
            minPrimaryWidth: 144
        )

        let cardH = actionsBottomY + pad
        bookmarkCard.frame = NSRect(x: x, y: y, width: width, height: cardH)
        return y + cardH
    }

    private func layoutCardActionRow(
        primaryButton: GotooPillButton,
        secondaryButton: GotooPillButton,
        pad: CGFloat,
        innerW: CGFloat,
        startY: CGFloat,
        minPrimaryWidth: CGFloat
    ) -> CGFloat {
        let btnH = max(26, DesignTokens.scaledDimension(26))
        let gap: CGFloat = 8
        let primaryW = min(innerW, max(minPrimaryWidth, ceil(primaryButton.intrinsicContentSize.width) + 18))
        let secondaryW = min(innerW, max(82, ceil(secondaryButton.intrinsicContentSize.width) + 18))

        primaryButton.frame = NSRect(x: pad, y: startY, width: primaryW, height: btnH)
        if primaryW + gap + secondaryW <= innerW {
            secondaryButton.frame = NSRect(x: pad + primaryW + gap, y: startY, width: secondaryW, height: btnH)
            return startY + btnH
        }
        let secondRowY = startY + btnH + 6
        secondaryButton.frame = NSRect(x: pad, y: secondRowY, width: secondaryW, height: btnH)
        return secondRowY + btnH
    }

    private func measuredWrappingHeight(_ label: NSTextField, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 18 }
        label.preferredMaxLayoutWidth = width
        let size = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)) ?? .zero
        return max(16, ceil(size.height) + 2)
    }

    // MARK: - Observers

    private func installObservers() {
        observedState = state
        appDidBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let previousFullDiskAccess = self.hasFullDiskAccess
                self.refreshLiveStatus()
                self.applyTheme()
                if self.hasFullDiskAccess != previousFullDiskAccess {
                    let message =
                        self.hasFullDiskAccess
                        ? GotooL10n.text(
                            "welcome.a11y.fdaGranted",
                            defaultValue: "Full Disk Access granted."
                        )
                        : GotooL10n.text(
                            "welcome.a11y.fdaNotGranted",
                            defaultValue: "Full Disk Access not granted."
                        )
                    self.announcementService.announce(
                        message,
                        priority: .medium,
                        channel: .welcome,
                        element: self.window
                    )
                }
                if self.window?.isVisible == true {
                    self.runLocalRuntimeDetection(announceOnlyOnChange: true)
                    if !self.isMutatingMCPClient {
                        self.runMCPClientDetection(announceOnlyOnChange: true)
                    }
                    self.runBookmarkSourceDetection(announceOnlyOnChange: true)
                }
            }
        }
        shortcutsObserverID = state.observe(.shortcuts) { [weak self] in
            self?.updateShortcutPresetUI()
            self?.layoutAll()
        }
        aiSettingsObserverID = state.observe(.aiSettings) { [weak self] in
            guard let self else { return }
            let currentURL = self.state.settings.ai.ollamaBaseURL
            guard currentURL != self.lastObservedOllamaBaseURL else { return }
            self.lastObservedOllamaBaseURL = currentURL
            self.detectLocalRuntimesAsync()
        }
    }

    private func cleanupObservers() {
        if let observer = appDidBecomeActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            appDidBecomeActiveObserver = nil
        }
        if let id = shortcutsObserverID {
            state.removeObserver(id)
            shortcutsObserverID = nil
        }
        if let id = aiSettingsObserverID {
            state.removeObserver(id)
            aiSettingsObserverID = nil
        }
        observedState = nil
    }

    // MARK: - State -> UI Updates

    private func updateFullDiskAccessUI() {
        let fdaTitle = GotooL10n.text("welcome.fda.title", defaultValue: "Full Disk Access")
        if hasFullDiskAccess {
            fdaFeedback = nil
            fdaFeedbackIsError = false
            let badgeText = GotooL10n.text("welcome.fda.status.granted", defaultValue: "Granted")
            fdaBadge.configure(
                text: badgeText,
                tone: .success,
                surface: .surfaceRaised,
                style: .compact,
                showsDefaultHairline: false,
                cornerRadius: 5,
                accessibilityLabel: "\(fdaTitle) — \(badgeText)"
            )
            fdaOpenSettingsButton.title = GotooL10n.text("welcome.fda.openSettingsGranted", defaultValue: "Review in System Settings")
        } else {
            let badgeText = GotooL10n.text("welcome.fda.status.notGranted", defaultValue: "Not Granted")
            fdaBadge.configure(
                text: badgeText,
                tone: .warning,
                surface: .surfaceRaised,
                style: .compact,
                showsDefaultHairline: false,
                cornerRadius: 5,
                accessibilityLabel: "\(fdaTitle) — \(badgeText)"
            )
            fdaOpenSettingsButton.title = GotooL10n.text("welcome.fda.openSettings", defaultValue: "Open System Settings")
        }
    }

    private func updateShortcutPresetUI() {
        let preset = state.settings.shortcutPreset
        shortcutPresetSeg.selectedIndex = ShortcutPreset.allCases.firstIndex(of: preset) ?? 0
        switch preset {
        case .gotooDefault:
            shortcutSummaryLabel.stringValue = GotooL10n.text(
                "welcome.shortcuts.summary.gotooDefault",
                defaultValue: "Gotoo Default maps ⌘D to Cycle Pane Layout, ⇧⌘D to Toggle Dark Mode, and ⌥⌘B to Duplicate."
            )
        case .finderCompatible:
            shortcutSummaryLabel.stringValue = GotooL10n.text(
                "welcome.shortcuts.summary.finderCompatible",
                defaultValue: "Finder Compatible maps ⌘D to Duplicate, ⇧⌘D to Desktop, ⌥⌘B to Cycle Pane Layout, and ⌥⇧⌘D to Toggle Dark Mode."
            )
        }
    }

    private func updateDefaultFileManagerUI() {
        let status = defaultFileManagerStatus
        let wasEnabled = setDefaultFMButton.isEnabled
        let wasFocused = (window?.firstResponder === setDefaultFMButton)
        let cardTitle = GotooL10n.text("welcome.defaultFM.title", defaultValue: "Default File Manager")
        if status.isGotooDefault {
            let badgeText = GotooL10n.text("welcome.defaultFM.status.active", defaultValue: "Active")
            defaultFMBadge.configure(
                text: badgeText,
                tone: .success,
                surface: .surfaceRaised,
                style: .compact,
                showsDefaultHairline: false,
                cornerRadius: 5,
                accessibilityLabel: "\(cardTitle) — \(badgeText)"
            )
            defaultFMDescriptionLabel.stringValue = GotooL10n.text(
                "welcome.defaultFM.summary.active",
                defaultValue: "Gotoo is registered as your default folder handler and Reveal in Finder viewer."
            )
            setDefaultFMButton.title = GotooL10n.text("welcome.defaultFM.alreadyDefault", defaultValue: "Gotoo Is Default")
            setDefaultFMButton.isEnabled = false
        } else if status.isPartiallyGotoo {
            let badgeText = GotooL10n.text("welcome.defaultFM.status.partial", defaultValue: "Partial")
            defaultFMBadge.configure(
                text: badgeText,
                tone: .warning,
                surface: .surfaceRaised,
                style: .compact,
                showsDefaultHairline: false,
                cornerRadius: 5,
                accessibilityLabel: "\(cardTitle) — \(badgeText)"
            )
            defaultFMDescriptionLabel.stringValue = GotooL10n.text(
                "welcome.defaultFM.summary.partial",
                defaultValue: "Gotoo handles part of system file reveal actions. Click below to complete registration."
            )
            setDefaultFMButton.title = GotooL10n.text("welcome.defaultFM.setButton", defaultValue: "Set as Default")
            setDefaultFMButton.isEnabled = !isUpdatingDefaultFileManager
        } else {
            let badgeText = GotooL10n.text("welcome.defaultFM.status.finder", defaultValue: "Not Set")
            defaultFMBadge.configure(
                text: badgeText,
                tone: .neutralSecondary,
                surface: .surfaceRaised,
                style: .compact,
                showsDefaultHairline: false,
                cornerRadius: 5,
                accessibilityLabel: "\(cardTitle) — \(badgeText)"
            )
            defaultFMDescriptionLabel.stringValue = GotooL10n.text(
                "welcome.defaultFM.summary.notSet",
                defaultValue: "Open folders and Reveal in Finder requests from other apps directly in Gotoo."
            )
            setDefaultFMButton.title = GotooL10n.text("welcome.defaultFM.setButton", defaultValue: "Set as Default")
            setDefaultFMButton.isEnabled = !isUpdatingDefaultFileManager
        }

        if setDefaultFMButton.isEnabled != wasEnabled {
            let loop = rebuildKeyViewLoop()
            if !setDefaultFMButton.isEnabled && wasFocused {
                let fallback = loop.contains(where: { $0 === openAIPrefsButton }) ? openAIPrefsButton : loop.first
                if let fallback {
                    window?.makeFirstResponder(fallback)
                }
            }
        }
    }

    private func updateLocalAIRuntimesUI() {
        for row in aiRuntimeRows {
            row.update(status: localRuntimeStatuses[row.runtime], isChecking: isDetectingLocalRuntimes)
        }
    }

    private func updateBookmarkCountBadgeUI() {
        let count = state.settings.savedServers.count
        let text: String
        let tone: SemanticChipTone
        if count > 0 {
            text = String(
                format: GotooL10n.text(
                    "welcome.bookmarks.savedCountBadge",
                    defaultValue: "%lld Saved"
                ),
                Int64(count)
            )
            tone = .success
        } else {
            text = GotooL10n.text(
                "welcome.bookmarks.noneSavedBadge",
                defaultValue: "0 Saved"
            )
            tone = .neutralSecondary
        }
        let cardTitle = GotooL10n.text(
            "welcome.bookmarks.title",
            defaultValue: "Remote Servers & Bookmarks"
        )
        bookmarkCountBadge.configure(
            text: text,
            tone: tone,
            surface: .surfaceRaised,
            style: .compact,
            showsDefaultHairline: false,
            cornerRadius: 5,
            accessibilityLabel: "\(cardTitle) — \(text)"
        )
    }

    private func updateBookmarkSourcesUI() {
        if isDetectingBookmarkSources && detectedBookmarkSources.isEmpty {
            for row in bookmarkSourceRows {
                row.removeFromSuperview()
            }
            bookmarkSourceRows.removeAll()
            bookmarkEmptyOrLoadingLabel.stringValue = GotooL10n.text(
                "welcome.bookmarks.checking",
                defaultValue: "Checking installed bookmark stores…"
            )
            return
        }

        if detectedBookmarkSources.isEmpty {
            for row in bookmarkSourceRows {
                row.removeFromSuperview()
            }
            bookmarkSourceRows.removeAll()
            bookmarkEmptyOrLoadingLabel.stringValue = GotooL10n.text(
                "welcome.bookmarks.noneDetected",
                defaultValue: "No local bookmark stores detected. Use Import Bookmarks to select an exported ForkLift, Transmit, FileZilla, or Cyberduck file."
            )
            return
        }

        let theme = state.resolvedTheme
        for row in bookmarkSourceRows {
            row.removeFromSuperview()
        }
        bookmarkSourceRows.removeAll()

        for source in detectedBookmarkSources {
            let row = DetectedBookmarkSourceRowView(source: source)
            row.applyTheme(theme)
            row.onImport = { [weak self] selectedSource in
                self?.openBookmarkImport(preloadingURL: selectedSource.url)
            }
            bookmarkCard.addSubview(row)
            bookmarkSourceRows.append(row)
        }
    }

    private func updateMCPClientsUI() {
        refreshMCPButton.isEnabled = !isMutatingMCPClient
        if isDetectingMCPClients && mcpClientStatuses.isEmpty {
            for row in mcpClientRows {
                row.removeFromSuperview()
            }
            mcpClientRows.removeAll()
            mcpEmptyOrLoadingLabel.stringValue = GotooL10n.text(
                "welcome.mcp.checking",
                defaultValue: "Checking installed MCP clients…"
            )
            return
        }

        let detected = mcpClientStatuses.filter { $0.state != .notInstalled }
        if detected.isEmpty {
            for row in mcpClientRows {
                row.removeFromSuperview()
            }
            mcpClientRows.removeAll()
            mcpEmptyOrLoadingLabel.stringValue = GotooL10n.text(
                "welcome.mcp.noneDetected",
                defaultValue: "No supported MCP clients detected yet. You can configure any client later in AI Settings."
            )
            return
        }

        let theme = state.resolvedTheme
        if mcpClientRows.map(\.client) == detected.map(\.client) {
            for (row, status) in zip(mcpClientRows, detected) {
                row.update(status: status, isBusy: isMutatingMCPClient)
                row.applyTheme(theme)
            }
            return
        }

        for row in mcpClientRows {
            row.removeFromSuperview()
        }
        mcpClientRows.removeAll()

        for status in detected {
            let row = MCPClientStatusRowView(client: status.client, mode: .compactOnboarding)
            row.update(status: status, isBusy: isMutatingMCPClient)
            row.applyTheme(theme)
            row.onAction = { [weak self] client, action in
                self?.connectMCPClientClicked(client: client, action: action)
            }
            mcpCard.addSubview(row)
            mcpClientRows.append(row)
        }
    }

    private func connectMCPClientClicked(
        client: SystemIntegrationService.MCPClientKind,
        action: SystemIntegrationService.MCPConfigMutationAction
    ) {
        guard !isMutatingMCPClient, mcpMutationTask == nil else { return }
        mcpMutationTask = Task { @MainActor [weak self] in
            await self?.performMCPClientConnect(client: client, action: action)
        }
    }

    private func performMCPClientConnect(
        client: SystemIntegrationService.MCPClientKind,
        action: SystemIntegrationService.MCPConfigMutationAction
    ) async {
        guard !isMutatingMCPClient else { return }
        isMutatingMCPClient = true
        updateMCPClientsUI()
        applyTheme()

        var shouldRestoreFocus = false
        defer {
            isMutatingMCPClient = false
            mcpMutationTask = nil
            updateMCPClientsUI()
            applyTheme()
            let loop = rebuildKeyViewLoop()
            if shouldRestoreFocus && !Task.isCancelled {
                restoreMCPFocus(preferredClient: client, in: loop)
            }
        }

        let targetURL =
            mcpClientStatuses.first(where: { $0.client == client })?.configURL
            ?? SystemIntegrationService.mcpConfigFileURL(for: client)
        let targetDisplay = (targetURL.path as NSString).abbreviatingWithTildeInPath

        let confirmTitle: String
        let confirmMessage: String
        let confirmButtonTitle: String
        if action == .updatePath {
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
        } else {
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
            confirmButtonTitle = GotooL10n.text("welcome.mcp.connectButton", defaultValue: "Connect")
        }

        let confirmed = await WindowSheetCoordinator.confirm(
            in: window,
            title: confirmTitle,
            message: confirmMessage,
            confirmTitle: confirmButtonTitle,
            cancelTitle: GotooL10n.text("prefs.common.cancel", defaultValue: "Cancel"),
            style: .informational
        )
        guard confirmed, !Task.isCancelled else { return }

        let installer = mcpClientInstaller
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try installer(client, action)
            }.value
            guard !Task.isCancelled else { return }
            if let idx = mcpClientStatuses.firstIndex(where: { $0.client == client }) {
                mcpClientStatuses[idx] = result.updatedStatus
            } else {
                mcpClientStatuses.append(result.updatedStatus)
            }
            mcpFeedbackIsError = false
            mcpFeedback = String(
                format: GotooL10n.text("welcome.mcp.connectedFeedback", defaultValue: "Connected %@ to Gotoo MCP."),
                client.displayName
            )
            shouldRestoreFocus = true
        } catch {
            guard !Task.isCancelled else { return }
            mcpFeedbackIsError = true
            mcpFeedback = String(
                format: GotooL10n.text("prefs.ai.mcp.status.mutationFailed", defaultValue: "✕ %@ MCP update failed: %@"),
                client.displayName,
                error.localizedDescription
            )
            shouldRestoreFocus = true
        }

        if !Task.isCancelled, let feedback = mcpFeedback, !feedback.isEmpty {
            announcementService.announce(
                feedback,
                priority: mcpFeedbackIsError ? .high : .medium,
                channel: .welcome,
                element: window
            )
        }
    }

    private func restoreMCPFocus(
        preferredClient: SystemIntegrationService.MCPClientKind,
        in loop: [NSView]
    ) {
        guard let win = window, !loop.isEmpty else { return }

        if let sameRow = mcpClientRows.first(where: { $0.client == preferredClient }),
            let sameButton = sameRow.focusableActionButtons.first(where: { btn in
                loop.contains(where: { $0 === btn })
            })
        {
            _ = win.makeFirstResponder(sameButton)
            return
        }

        if let currentIndex = mcpClientRows.firstIndex(where: { $0.client == preferredClient }) {
            let followingRows = mcpClientRows[(currentIndex + 1)...]
            for row in followingRows {
                if let nextButton = row.focusableActionButtons.first(where: { btn in
                    loop.contains(where: { $0 === btn })
                }) {
                    _ = win.makeFirstResponder(nextButton)
                    return
                }
            }
        }

        for row in mcpClientRows {
            if let fallbackButton = row.focusableActionButtons.first(where: { btn in
                loop.contains(where: { $0 === btn })
            }) {
                _ = win.makeFirstResponder(fallbackButton)
                return
            }
        }

        if loop.contains(where: { $0 === openMCPPrefsButton }) {
            _ = win.makeFirstResponder(openMCPPrefsButton)
            return
        }

        if let first = loop.first {
            _ = win.makeFirstResponder(first)
        }
    }

    private func announceMCPClientDetectionSummary(_ detected: [SystemIntegrationService.MCPClientStatus]) {
        let activeCount = detected.filter { $0.state != .notInstalled }.count
        let summary: String
        if activeCount > 0 {
            summary = String(
                format: GotooL10n.text(
                    "welcome.a11y.mcpClientsDetected",
                    defaultValue: "MCP client check complete: %lld detected."
                ),
                Int64(activeCount)
            )
        } else {
            summary = GotooL10n.text(
                "welcome.a11y.mcpClientsNone",
                defaultValue: "MCP client check complete: no supported MCP clients detected."
            )
        }

        announcementService.announce(
            summary,
            priority: .low,
            channel: .welcome,
            element: window
        )
    }

    private func announceLocalRuntimeDetectionSummary(_ detected: [LocalModelRuntimeKind: LocalRuntimeStatus]) {
        let runningCount = LocalModelRuntimeKind.allCases.filter { detected[$0]?.installState == .running }.count
        let installedCount = LocalModelRuntimeKind.allCases.filter { detected[$0]?.installState == .installedStopped }.count

        let summary: String
        if runningCount > 0 && installedCount > 0 {
            summary = String(
                format: GotooL10n.text(
                    "welcome.a11y.localAIRuntimesRunningAndInstalled",
                    defaultValue: "Local AI check complete: %lld running, %lld installed."
                ),
                Int64(runningCount),
                Int64(installedCount)
            )
        } else if runningCount > 0 {
            summary = String(
                format: GotooL10n.text(
                    "welcome.a11y.localAIRuntimesRunning",
                    defaultValue: "Local AI check complete: %lld running."
                ),
                Int64(runningCount)
            )
        } else if installedCount > 0 {
            summary = String(
                format: GotooL10n.text(
                    "welcome.a11y.localAIRuntimesInstalled",
                    defaultValue: "Local AI check complete: %lld installed."
                ),
                Int64(installedCount)
            )
        } else {
            summary = GotooL10n.text(
                "welcome.a11y.localAIRuntimesNone",
                defaultValue: "Local AI check complete: no local runtimes detected."
            )
        }

        announcementService.announce(
            summary,
            priority: .low,
            channel: .welcome,
            element: window
        )
    }

    private func announceBookmarkSourceDetectionSummary(_ detected: [DetectedBookmarkSource]) {
        let summary: String
        if detected.isEmpty {
            summary = GotooL10n.text(
                "welcome.a11y.bookmarkSourcesNone",
                defaultValue: "Bookmark source check complete: no local stores detected."
            )
        } else {
            summary = String(
                format: GotooL10n.text(
                    "welcome.a11y.bookmarkSourcesDetected",
                    defaultValue: "Bookmark source check complete: %lld detected."
                ),
                Int64(detected.count)
            )
        }
        announcementService.announce(
            summary,
            priority: .low,
            channel: .welcome,
            element: window
        )
    }

    // MARK: - Actions

    @objc private func openFullDiskAccessSettingsClicked() {
        if openFullDiskAccessSettingsAction() {
            if fdaFeedback != nil || fdaFeedbackIsError {
                fdaFeedback = nil
                fdaFeedbackIsError = false
                applyTheme()
            }
        } else {
            let message = GotooL10n.text(
                "welcome.fda.openSettingsFailed",
                defaultValue:
                    "Could not open System Settings automatically. Open System Settings > Privacy & Security > Full Disk Access and enable Gotoo."
            )
            fdaFeedback = message
            fdaFeedbackIsError = true
            applyTheme()
            announcementService.announce(
                message,
                priority: .high,
                channel: .welcome,
                element: window
            )
        }
    }

    private func applySelectedShortcutPreset(_ preset: ShortcutPreset) {
        state.setShortcutPreset(preset)
        updateShortcutPresetUI()
        layoutAll()
    }

    @objc private func setDefaultFileManagerClicked() {
        guard !isUpdatingDefaultFileManager else { return }
        defaultFileManagerTask?.cancel()
        defaultFileManagerTask = Task { @MainActor [weak self] in
            await self?.performSetDefaultFileManager()
        }
    }

    private func performSetDefaultFileManager() async {
        guard !isUpdatingDefaultFileManager else { return }
        isUpdatingDefaultFileManager = true
        defaultFileManagerFeedback = GotooL10n.text(
            "welcome.defaultFM.updating",
            defaultValue: "Updating default file manager setting…"
        )
        defaultFileManagerFeedbackIsError = false
        updateDefaultFileManagerUI()
        applyTheme()

        let result = await defaultFileManagerService.setGotooAsDefault()
        isUpdatingDefaultFileManager = false
        defaultFileManagerStatus = result.status

        if result.succeeded {
            defaultFileManagerFeedbackIsError = false
            defaultFileManagerFeedback = GotooL10n.text(
                "welcome.defaultFM.success",
                defaultValue: "Gotoo is now set as your default file manager. Some running apps may need a restart."
            )
        } else if result.status.resolvedGotooAppURL == nil {
            defaultFileManagerFeedbackIsError = true
            defaultFileManagerFeedback = GotooL10n.text(
                "welcome.defaultFM.missingApp",
                defaultValue: "Gotoo.app was not found in /Applications. Move Gotoo.app into /Applications and try again."
            )
        } else if let warning = result.warningMessage {
            defaultFileManagerFeedbackIsError = false
            defaultFileManagerFeedback = warning
        } else if let error = result.errorMessage {
            defaultFileManagerFeedbackIsError = true
            defaultFileManagerFeedback = error
        } else {
            defaultFileManagerFeedbackIsError = true
            defaultFileManagerFeedback = GotooL10n.text(
                "welcome.defaultFM.failed",
                defaultValue: "Could not update the default file manager setting."
            )
        }

        updateDefaultFileManagerUI()
        applyTheme()

        if !Task.isCancelled, let feedback = defaultFileManagerFeedback, !feedback.isEmpty {
            announcementService.announce(
                feedback,
                priority: defaultFileManagerFeedbackIsError ? .high : .medium,
                channel: .welcome,
                element: window
            )
        }
    }

    @objc private func openAIPreferencesClicked() {
        onOpenAIPreferences?()
    }

    @objc private func refreshLocalAIClicked() {
        detectLocalRuntimesAsync()
    }

    @objc private func refreshMCPClientsClicked() {
        guard !isMutatingMCPClient else { return }
        detectMCPClientsAsync()
    }

    @objc private func refreshBookmarkSourcesClicked() {
        detectBookmarkSourcesAsync()
    }

    @objc private func importBookmarksClicked() {
        openBookmarkImport(preloadingURL: nil)
    }

    private func openBookmarkImport(preloadingURL: URL?) {
        let handleCompleted: @MainActor (BookmarkImportPlanResult) -> Void = { [weak self] plan in
            guard let self else { return }
            self.updateBookmarkCountBadgeUI()
            self.applyTheme()
            let importedCount = plan.addedCount + plan.overwrittenCount
            if importedCount > 0 {
                let message = String(
                    format: GotooL10n.text(
                        "welcome.a11y.bookmarksImported",
                        defaultValue: "Imported %lld server bookmark(s)."
                    ),
                    Int64(importedCount)
                )
                self.announcementService.announce(
                    message,
                    priority: .medium,
                    channel: .welcome,
                    element: self.window
                )
            }
        }

        if let onOpenBookmarkImport {
            onOpenBookmarkImport(preloadingURL, handleCompleted)
            return
        }

        fallbackBookmarkImportController?.close()
        let controller = BookmarkImportWindowController(announcementService: announcementService)
        controller.onImportCompleted = handleCompleted
        fallbackBookmarkImportController = controller
        if let preloadingURL {
            controller.loadFromURL(preloadingURL)
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func skipClicked() {
        markOnboardingCompletedIfNeeded()
        close()
    }

    @objc private func getStartedClicked() {
        markOnboardingCompletedIfNeeded()
        close()
    }

    private func markOnboardingCompletedIfNeeded() {
        guard !didPersistCompletion else { return }
        didPersistCompletion = true
        if !state.settings.hasCompletedPermissionOnboarding {
            state.updateSettings { settings in
                settings.hasCompletedPermissionOnboarding = true
            }
        }
    }
}
