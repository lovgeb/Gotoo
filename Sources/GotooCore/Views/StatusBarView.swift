import AppKit
import GotooAI

public enum StatusBarHoverTrigger: Equatable, Hashable, Sendable {
    case tasks
}

/// 窗格当前位置在底栏路径条中展示与编辑所需的解析结果。
@MainActor
public struct PanePathDisplayInfo: Equatable {
    public let url: URL
    public let displayPath: String
    public let editablePath: String
    public let locationSymbol: String
    public let locationColorHex: String?
    public let isExternalOrRemote: Bool
    public let isReadOnlyArchive: Bool
    public let isWritableArchive: Bool
    public let activeServerID: UUID?
    public let cloudAccountID: UUID?
    public let cloudProvider: CloudProviderKind?
    public let cloudBreadcrumbs: [CloudBreadcrumb]

    public init(
        url: URL,
        displayPath: String,
        editablePath: String,
        locationSymbol: String,
        locationColorHex: String? = nil,
        isExternalOrRemote: Bool = false,
        isReadOnlyArchive: Bool = false,
        isWritableArchive: Bool = false,
        activeServerID: UUID? = nil,
        cloudAccountID: UUID? = nil,
        cloudProvider: CloudProviderKind? = nil,
        cloudBreadcrumbs: [CloudBreadcrumb] = []
    ) {
        self.url = url
        self.displayPath = displayPath
        self.editablePath = editablePath
        self.locationSymbol = locationSymbol
        self.locationColorHex = locationColorHex
        self.isExternalOrRemote = isExternalOrRemote
        self.isReadOnlyArchive = isReadOnlyArchive
        self.isWritableArchive = isWritableArchive
        self.activeServerID = activeServerID
        self.cloudAccountID = cloudAccountID
        self.cloudProvider = cloudProvider
        self.cloudBreadcrumbs = cloudBreadcrumbs
    }

    public static func resolve(for pane: PaneState, state: AppState = .shared) -> PanePathDisplayInfo {
        let cloudProvider = pane.activeCloudAccountID.flatMap { state.cloudAccount(id: $0)?.provider }
        let locationSymbol: String
        let displayPath: String
        let editablePath: String
        if pane.activeCloudAccountID != nil {
            locationSymbol = cloudProvider?.symbolName ?? "icloud.fill"
            let crumbs = pane.cloudBreadcrumbs.map(\.name)
            displayPath = crumbs.isEmpty ? pane.currentURL.absoluteString : crumbs.joined(separator: " / ")
            editablePath = pane.currentURL.absoluteString
        } else if let sid = pane.activeServerID {
            locationSymbol = "server.rack"
            let server = state.settings.savedServers.first(where: { $0.id == sid })
            let serverTitle = (server?.name.isEmpty == false ? server!.name : nil)
            let remotePath = pane.remotePath ?? "/"
            displayPath = serverTitle.map { "\($0):\(remotePath)" } ?? remotePath
            editablePath = remotePath
        } else if let archiveURL = pane.activeArchiveURL {
            locationSymbol = "doc.zipper"
            let archiveName = archiveURL.lastPathComponent
            displayPath = pane.archiveInternalPath.isEmpty ? archiveName : "\(archiveName) / \(pane.archiveInternalPath)"
            editablePath = pane.currentURL.absoluteString
        } else {
            locationSymbol = "folder"
            displayPath =
                pane.currentURL.isFileURL
                ? pane.currentURL.standardizedFileURL.path
                : pane.currentURL.absoluteString
            editablePath = displayPath
        }

        let locKey = state.locationKey(forPane: pane)
        let colorHex = locKey.flatMap { state.locationColorHex(forLocationKey: $0) }
        let resolvedArchiveURL = pane.activeArchiveURL ?? ArchiveLocationURL.parse(pane.currentURL)?.archiveURL
        let isWritableArchive = resolvedArchiveURL.map(ArchiveBrowseService.isWritableArchive) ?? false
        let isReadOnlyArchive = resolvedArchiveURL != nil && !isWritableArchive
        return PanePathDisplayInfo(
            url: pane.currentURL,
            displayPath: displayPath,
            editablePath: editablePath,
            locationSymbol: locationSymbol,
            locationColorHex: colorHex,
            isExternalOrRemote: locKey != nil,
            isReadOnlyArchive: isReadOnlyArchive,
            isWritableArchive: isWritableArchive,
            activeServerID: pane.activeServerID,
            cloudAccountID: pane.activeCloudAccountID,
            cloudProvider: cloudProvider,
            cloudBreadcrumbs: pane.cloudBreadcrumbs
        )
    }
}

/// 窗口底栏左侧实时路径状态栏（支持点击或 ⌘L 原地编辑路径、Tab 补全、拖拽目录直达）。
@MainActor
public final class StatusBarPathView: GotooFocusableView, NSTextFieldDelegate {

    public var onNavigate: ((URL) -> Void)?
    public var onCommandRoute: ((PathBarCommandRoute) -> Void)?
    public var onOpenGitTerminal: ((URL) -> Void)?
    public var onCopyGitBranch: ((String) -> Void)?
    public var onSelectGitFile: ((URL) -> Void)?
    public var onRevealFile: ((URL) -> Void)?
    public var onSelectCloudFolder: ((UUID, String) -> Void)?
    public var onDropURLsToDirectory: (([URL], URL, Bool) -> Void)?
    public var onPathEditingEnded: (() -> Void)?
    public var onEditingStateChanged: ((Bool) -> Void)?
    public var onPresentSiblingMenuForTesting: ((NSMenu, NSView) -> Void)?
    public var onPresentAncestorMenuForTesting: ((NSMenu, NSView) -> Void)?
    public var gitStatusService: GitRepositoryStatusService {
        get { gitStatusController.service }
        set { gitStatusController.service = newValue }
    }

    private let locationIconView = GotooCenteredSymbolView(
        symbol: "folder",
        pointSize: 11.0,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("statusBar.path.iconA11y", defaultValue: "Current Path")
    )
    private let breadcrumbContainer = NSView(frame: .zero)
    private let ellipsisButton = StatusBarBreadcrumbEllipsisButton(frame: .zero)
    private var segmentViews: [StatusBarBreadcrumbSegmentView] = []
    private var truncatedAncestors: [PathBarView.AncestorItem] = []
    private var overflowAncestors: [PathBarView.AncestorItem] = []
    private var lastResolvedChain: PathBarBreadcrumbChain?
    private var lastPlacedContentMaxX: CGFloat = 0
    private var siblingMenuToken: UInt64 = 0
    private var siblingMenuTask: Task<Void, Never>?
    private let pathEditor = NSTextField(frame: .zero)
    private let gitStatusChip = GitStatusChipButton(frame: .zero)
    private let gitStatusController = PathBarGitStatusController()
    private let submissionCoordinator = PathBarSubmissionCoordinator()
    private let suggestionCoordinator = PathBarSuggestionCoordinator()
    public var gitStatus: GitRepositoryStatus? { gitStatusController.gitStatus }
    public var isShowingGitStatusChip: Bool { !gitStatusChip.isHidden && gitStatus != nil }
    public var gitStatusChipForTesting: GitStatusChipButton { gitStatusChip }
    public var gitPopoverPresenterForTesting: GitStatusPopoverPresenter { gitStatusController.gitPopoverPresenter }
    public var recoveryPopoverPresenterForTesting: PathRecoveryPopoverPresenter { submissionCoordinator.recoveryPopoverPresenter }
    public var suggestionPopoverPresenterForTesting: PathBarSuggestionPopoverPresenter { suggestionCoordinator.popoverPresenter }
    public var suggestionDebounceIntervalForTesting: Duration {
        get { suggestionCoordinator.debounceInterval }
        set { suggestionCoordinator.debounceInterval = newValue }
    }
    public var installedEditorsProviderForTesting: ((String?) -> [(name: String, path: String)])? {
        get { suggestionCoordinator.installedEditorsProvider }
        set { suggestionCoordinator.installedEditorsProvider = newValue }
    }
    public var quickLaunchItemsProviderForTesting: () -> [QuickLaunchItem] {
        get { suggestionCoordinator.quickLaunchItemsProvider }
        set { suggestionCoordinator.quickLaunchItemsProvider = newValue }
    }
    public var homeDirectoryProvider: () -> URL {
        get { submissionCoordinator.homeDirectoryProvider }
        set {
            submissionCoordinator.homeDirectoryProvider = newValue
            suggestionCoordinator.homeDirectoryProvider = newValue
        }
    }

    private var currentURL: URL = FileManager.default.homeDirectoryForCurrentUser
    private var configuredDisplayPath: String = ""
    private var editablePathString: String = FileManager.default.homeDirectoryForCurrentUser.path
    private var activeServerID: UUID?
    private var typographyTier: TypographyTier = .standard
    private var pathTooltipText: String = GotooTooltipController.tooltipText(
        GotooL10n.text("statusBar.path.clickToEdit", defaultValue: "Click to edit path"),
        action: .focusPath
    )
    private var isPathHovered = false
    private var isDropHighlighted = false
    private var isReadOnlyArchive = false
    private var isWritableArchive = false
    private var isStartingPathEdit = false
    public private(set) var isEditingPath = false
    public private(set) var locationColorHex: String?
    public private(set) var isExternalOrRemoteLocation: Bool = false

    public var currentDisplayPath: String { configuredDisplayPath }
    public var pathEditorText: String { pathEditor.stringValue }
    public var pathTooltipTextForTesting: String { pathTooltipText }
    public var pathTextFieldForTesting: NSTextField { pathEditor }
    public var hasConfiguredPath: Bool { !configuredDisplayPath.isEmpty || isEditingPath }
    public var hiddenAncestors: [PathBarView.AncestorItem] { truncatedAncestors + overflowAncestors }
    public var visibleSegmentTitles: [String] {
        segmentViews.compactMap { $0.isHidden ? nil : $0.segmentTitle }
    }
    internal var visibleSegmentButtonsForTesting: [StatusBarBreadcrumbSegmentView] {
        segmentViews.filter { !$0.isHidden }
    }
    internal var ellipsisButtonForTesting: StatusBarBreadcrumbEllipsisButton? {
        (!ellipsisButton.isHidden && ellipsisButton.superview === breadcrumbContainer) ? ellipsisButton : nil
    }
    public var trailingEditRectForTesting: NSRect { trailingEditRect }

    private var trailingEditRect: NSRect {
        let contentStartX = max(25, breadcrumbContainer.frame.minX + lastPlacedContentMaxX)
        let maxX: CGFloat
        if !gitStatusChip.isHidden && gitStatusChip.frame.width > 0 {
            maxX = max(contentStartX, gitStatusChip.frame.minX - 4)
        } else {
            maxX = max(contentStartX, bounds.width)
        }
        return NSRect(x: contentStartX, y: 0, width: max(0, maxX - contentStartX), height: bounds.height)
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true
        registerForDraggedTypes([.fileURL])

        breadcrumbContainer.wantsLayer = true
        breadcrumbContainer.clipsToBounds = true

        ellipsisButton.onClick = { [weak self] anchor in
            self?.showAncestorMenu(anchor: anchor)
        }
        ellipsisButton.onValidateDrag = { [weak self] sender in
            self?.validateAncestorDrop(sender) ?? []
        }
        ellipsisButton.onDragHoverTriggered = { [weak self] urls, isCopy, anchor in
            self?.showAncestorDropMenu(urls: urls, isCopy: isCopy, anchor: anchor)
        }
        ellipsisButton.onPerformDrop = { [weak self] urls, isCopy, anchor in
            guard let self else { return false }
            let targets = PathBarBreadcrumbHelper.droppableAncestors(from: self.hiddenAncestors, urls: urls, isCopy: isCopy)
            guard !targets.isEmpty else { return false }
            self.showAncestorDropMenu(urls: urls, isCopy: isCopy, anchor: anchor)
            return true
        }

        pathEditor.cell = VerticallyCenteredTextFieldCell(textCell: "")
        pathEditor.isEditable = true
        pathEditor.isSelectable = true
        pathEditor.isBordered = false
        pathEditor.drawsBackground = false
        pathEditor.focusRingType = .none
        pathEditor.cell?.lineBreakMode = .byTruncatingHead
        pathEditor.font = DesignTokens.fontSmall(11.5)
        pathEditor.isHidden = true
        pathEditor.delegate = self
        pathEditor.setAccessibilityLabel(GotooL10n.text("statusBar.path.editorA11y", defaultValue: "Working Path Input"))

        gitStatusController.onStatusChange = { [weak self] status, changed in
            guard let self else { return }
            self.gitStatusChip.configure(with: status)
            if changed {
                self.needsLayout = true
                self.needsDisplay = true
                self.superview?.needsLayout = true
            }
        }
        gitStatusChip.onClick = { [weak self] anchor in
            self?.toggleGitStatusPopover(anchor: anchor)
        }

        for v: NSView in [locationIconView, breadcrumbContainer, pathEditor, gitStatusChip] {
            addSubview(v)
        }
        refreshShortcutTooltips()
    }

    public override var isKeyboardFocusable: Bool { !isEditingPath }
    public override var focusRingCornerRadius: CGFloat { DesignTokens.radiusControl }

    public override func handleKeyboardPrimaryAction() -> Bool {
        guard !isEditingPath else { return false }
        beginPathEditing()
        return true
    }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if !isEditingPath && mods.isEmpty && (event.keyCode == 124 || event.keyCode == 125) {
            if let first = focusableBreadcrumbViews().first {
                window?.makeFirstResponder(first)
                return
            }
        }
        super.keyDown(with: event)
    }

    public func refreshShortcutTooltips() {
        pathTooltipText = GotooTooltipController.tooltipText(
            GotooL10n.text("statusBar.path.clickToEdit", defaultValue: "Click to edit path"),
            action: .focusPath
        )
        needsLayout = true
        needsDisplay = true
    }

    public func applyTheme() {
        let textFont = DesignTokens.fontSmall(typographyTier == .standard ? 11.5 : 10.5)
        pathEditor.font = textFont
        locationIconView.pointSize = (typographyTier == .standard) ? 11.0 : 10.0
        ellipsisButton.typographyTier = typographyTier
        ellipsisButton.invalidateIntrinsicContentSize()
        ellipsisButton.needsDisplay = true
        for seg in segmentViews {
            seg.typographyTier = typographyTier
            seg.invalidateIntrinsicContentSize()
            seg.needsDisplay = true
        }
        gitStatusChip.typographyTier = typographyTier
        gitStatusChip.applyTheme()
        if isEditingPath {
            pathEditor.textColor = AppState.shared.resolvedTheme.inkPrimary
        }
        locationIconView.needsDisplay = true
        needsLayout = true
        needsDisplay = true
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        applyTheme()
    }

    public func configure(with info: PanePathDisplayInfo) {
        let urlChanged = currentURL != info.url
        currentURL = info.url
        configuredDisplayPath = info.displayPath
        editablePathString = info.editablePath
        activeServerID = info.activeServerID
        locationColorHex = info.locationColorHex
        isExternalOrRemoteLocation = info.isExternalOrRemote
        isReadOnlyArchive = info.isReadOnlyArchive
        isWritableArchive = info.isWritableArchive

        locationIconView.symbolName = info.locationSymbol
        pathTooltipText = GotooTooltipController.tooltipText(
            GotooL10n.text("statusBar.path.clickToEdit", defaultValue: "Click to edit path"),
            action: .focusPath
        )

        if urlChanged {
            siblingMenuToken &+= 1
            siblingMenuTask?.cancel()
            siblingMenuTask = nil
            gitStatusController.closePopover()
            submissionCoordinator.cancelPendingValidation()
            suggestionCoordinator.dismiss()
        }

        let resolvedChain = resolveBreadcrumbChain(for: info)
        if resolvedChain != lastResolvedChain {
            lastResolvedChain = resolvedChain
            rebuildBreadcrumbSegments(from: resolvedChain)
        }

        gitStatusController.refresh(
            url: info.url,
            activeServerID: info.activeServerID,
            isExternalOrRemote: info.isExternalOrRemote,
            isReadOnlyArchive: info.isReadOnlyArchive,
            currentURLProvider: { [weak self] in self?.currentURL }
        )

        needsLayout = true
        needsDisplay = true
    }

    private func resolveBreadcrumbChain(for info: PanePathDisplayInfo) -> PathBarBreadcrumbChain {
        let url = info.url
        let parsedCloud = CloudLocationURL.parse(url)
        let activeCloudID = info.cloudAccountID ?? parsedCloud?.accountID
        if let activeCloudID {
            let provider = info.cloudProvider ?? parsedCloud?.provider
            let fallbackTitle =
                provider?.localizedTitle
                ?? GotooL10n.text("statusBar.path.cloudStorage", defaultValue: "Cloud Storage")
            return PathBarBreadcrumbHelper.resolveCloudChain(
                url: url,
                accountID: activeCloudID,
                provider: provider,
                breadcrumbs: info.cloudBreadcrumbs,
                fallbackTitle: fallbackTitle
            )
        }

        if let parsedRemote = RemoteLocationURL.parse(url) {
            let server = AppState.shared.settings.savedServers.first(where: { $0.id == parsedRemote.serverID })
            let serverTitle =
                (server?.name.isEmpty == false ? server!.name : nil)
                ?? GotooL10n.text("statusBar.path.remoteServer", defaultValue: "Remote Server")
            return PathBarBreadcrumbHelper.resolveRemoteChain(
                serverID: parsedRemote.serverID,
                serverTitle: serverTitle,
                remotePath: parsedRemote.remotePath
            )
        }

        if let serverID = info.activeServerID {
            let server = AppState.shared.settings.savedServers.first(where: { $0.id == serverID })
            let serverTitle =
                (server?.name.isEmpty == false ? server!.name : nil)
                ?? GotooL10n.text("statusBar.path.remoteServer", defaultValue: "Remote Server")
            return PathBarBreadcrumbHelper.resolveRemoteChain(
                serverID: serverID,
                serverTitle: serverTitle,
                remotePath: info.editablePath
            )
        }

        if let hubID = ProjectHubLocationURL.parse(url) {
            let title = AppState.shared.projectHub(id: hubID)?.name ?? GotooL10n.text("hub.defaultTitle", defaultValue: "Project Hub")
            return PathBarBreadcrumbChain(visibleSegments: [PathBarBreadcrumbSegment(title: title, url: url)])
        }

        if HomeLocationURL.isHomeURL(url) {
            return PathBarBreadcrumbChain(
                visibleSegments: [PathBarBreadcrumbSegment(title: HomeLocationURL.localizedTitle, url: HomeLocationURL.startURL)]
            )
        }

        if AboutMacLocationURL.isAboutMacURL(url) {
            return PathBarBreadcrumbChain(
                visibleSegments: [PathBarBreadcrumbSegment(title: AboutMacLocationURL.localizedTitle, url: AboutMacLocationURL.overviewURL)]
            )
        }

        if let target = BookmarksLocationURL.parse(url) {
            var segments: [PathBarBreadcrumbSegment] = [
                PathBarBreadcrumbSegment(title: BookmarksLocationURL.localizedTitle, url: BookmarksLocationURL.allURL)
            ]
            switch target {
            case .all:
                break
            case .favourites:
                segments.append(
                    PathBarBreadcrumbSegment(title: BookmarksLocationURL.localizedFavouritesTitle, url: BookmarksLocationURL.favouritesURL)
                )
            case .collection(let colID):
                let name =
                    AppState.shared.bookmarkCollection(id: colID)?.name
                    ?? GotooL10n.text("bookmark.collection.untitled", defaultValue: "Untitled Collection")
                segments.append(PathBarBreadcrumbSegment(title: name, url: BookmarksLocationURL.make(collectionID: colID)))
            }
            return PathBarBreadcrumbChain(visibleSegments: segments)
        }

        if let parsedArchive = ArchiveLocationURL.parse(url) {
            return PathBarBreadcrumbHelper.resolveArchiveChain(
                archiveURL: parsedArchive.archiveURL,
                internalPath: parsedArchive.internalPath,
                homeTitle: GotooL10n.text("statusBar.path.home", defaultValue: "Home"),
                includeDroppedHostInTruncated: true
            )
        }

        if url.isFileURL {
            return PathBarBreadcrumbHelper.resolveLocalChain(
                for: url,
                homeTitle: GotooL10n.text("statusBar.path.home", defaultValue: "Home")
            )
        }

        let fallbackLabel = info.displayPath.isEmpty ? url.absoluteString : info.displayPath
        return PathBarBreadcrumbChain(visibleSegments: [PathBarBreadcrumbSegment(title: fallbackLabel, url: url)])
    }

    private func rebuildBreadcrumbSegments(from chain: PathBarBreadcrumbChain) {
        segmentViews.forEach { $0.removeFromSuperview() }
        segmentViews.removeAll()
        overflowAncestors.removeAll()
        ellipsisButton.cancelPendingDragHover()
        ellipsisButton.removeFromSuperview()

        truncatedAncestors = chain.truncatedAncestors.map(\.ancestorItem)
        let initialOpticalRef = PathBarBreadcrumbHelper.opticalReferenceText(for: chain.visibleSegments.map(\.title))
        ellipsisButton.opticalReferenceText = initialOpticalRef
        let theme = AppState.shared.resolvedTheme
        let archiveTint = isWritableArchive ? theme.accent : theme.warning

        for (index, item) in chain.visibleSegments.enumerated() {
            let isLast = (index == chain.visibleSegments.count - 1)
            let segmentView = StatusBarBreadcrumbSegmentView(
                title: item.title,
                url: item.url,
                isLast: isLast,
                hasSiblingMenu: item.hasSiblingMenu,
                cloudAccountID: item.cloudAccountID,
                cloudFolderID: item.cloudFolderID,
                leadingSymbol: item.leadingSymbol,
                leadingSymbolTint: item.isArchiveRoot ? archiveTint : nil
            )
            segmentView.typographyTier = typographyTier
            segmentView.opticalReferenceText = initialOpticalRef
            let cloudID = item.cloudAccountID
            let folderID = item.cloudFolderID
            segmentView.onClick = { [weak self] targetURL in
                guard let self else { return }
                if let cloudID, let folderID, let onSelectCloudFolder = self.onSelectCloudFolder {
                    onSelectCloudFolder(cloudID, folderID)
                } else {
                    self.onNavigate?(targetURL)
                }
            }
            if item.hasSiblingMenu {
                segmentView.onShowSiblings = { [weak self] targetURL, anchor in
                    self?.showSiblingMenu(for: targetURL, anchor: anchor)
                }
            }
            segmentView.onDropFiles = { [weak self] urls, destination, isCopy in
                self?.onDropURLsToDirectory?(urls, destination, isCopy)
            }
            breadcrumbContainer.addSubview(segmentView)
            segmentViews.append(segmentView)
        }
    }

    public func setGitStatus(_ status: GitRepositoryStatus?) {
        gitStatusController.setGitStatus(status)
    }

    internal func waitForPendingGitStatusForTesting() async {
        await gitStatusController.waitForPendingStatusForTesting()
    }

    public func toggleGitStatusPopover(anchor: NSView? = nil) {
        gitStatusController.togglePopover(
            relativeTo: anchor ?? gitStatusChip,
            preferredEdge: .maxY,
            onOpenInTerminal: { [weak self] repoRoot in
                self?.onOpenGitTerminal?(repoRoot)
            },
            onCopyBranchName: { [weak self] branch in
                self?.onCopyGitBranch?(branch)
            },
            onSelectFile: { [weak self] fileURL in
                self?.onSelectGitFile?(fileURL)
            }
        )
    }

    public func clearPath() {
        guard !isEditingPath else { return }
        siblingMenuToken &+= 1
        siblingMenuTask?.cancel()
        siblingMenuTask = nil
        gitStatusController.clear()
        if !configuredDisplayPath.isEmpty || !segmentViews.isEmpty {
            configuredDisplayPath = ""
            lastResolvedChain = nil
            truncatedAncestors.removeAll()
            overflowAncestors.removeAll()
            segmentViews.forEach { $0.removeFromSuperview() }
            segmentViews.removeAll()
            ellipsisButton.cancelPendingDragHover()
            ellipsisButton.removeFromSuperview()
            lastPlacedContentMaxX = 0
            needsLayout = true
            needsDisplay = true
        }
    }

    public func idealDisplayWidth(maxWidth: CGFloat) -> CGFloat {
        let clampedMax = max(0, floor(maxWidth))
        guard clampedMax > 0 else { return 0 }
        let leftPad: CGFloat = 6
        let iconW: CGFloat = 14
        let iconGap: CGFloat = 5
        let trailingEditPad: CGFloat = segmentViews.isEmpty ? 6 : 24

        var contentW: CGFloat = 0
        if !truncatedAncestors.isEmpty {
            contentW += max(DesignTokens.minPointerTarget, ceil(ellipsisButton.intrinsicContentSize.width)) + 2
        }
        if segmentViews.isEmpty {
            let pathFont = DesignTokens.fontSmall(typographyTier == .standard ? 11.5 : 10.5)
            let measuredTextW = ceil((configuredDisplayPath as NSString).size(withAttributes: [.font: pathFont]).width) + 4
            contentW += max(24, measuredTextW)
        } else {
            for (idx, seg) in segmentViews.enumerated() {
                let segW = max(24, ceil(seg.intrinsicContentSize.width))
                contentW += segW + (idx < segmentViews.count - 1 ? 2 : 0)
            }
        }

        var desired = leftPad + iconW + iconGap + contentW + trailingEditPad
        if !isEditingPath, gitStatus != nil, clampedMax >= 180 {
            let chipW = gitStatusChip.idealWidth(maxWidth: 148)
            if chipW > 0 {
                desired += 6 + chipW
            }
        }
        return min(clampedMax, max(min(clampedMax, 68), desired))
    }

    public func beginPathEditing() {
        isStartingPathEdit = true
        defer { isStartingPathEdit = false }
        GotooTooltipController.shared.hide(for: self)
        gitStatusController.closePopover()
        isEditingPath = true
        submissionCoordinator.cancelPendingValidation()
        suggestionCoordinator.dismiss()
        isPathHovered = false
        breadcrumbContainer.isHidden = true
        gitStatusChip.isHidden = true
        pathEditor.isHidden = false
        pathEditor.stringValue = editablePathString
        let textFont = DesignTokens.fontSmall(typographyTier == .standard ? 11.5 : 10.5)
        pathEditor.font = textFont
        pathEditor.textColor = AppState.shared.resolvedTheme.inkPrimary
        onEditingStateChanged?(true)
        needsLayout = true
        layoutSubtreeIfNeeded()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        if let window {
            window.makeFirstResponder(pathEditor)
            if let editor = pathEditor.currentEditor() {
                editor.selectAll(nil)
            } else {
                pathEditor.selectText(nil)
            }
        }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    public func endPathEditing(restoreBrowserFocus: Bool = false) {
        submissionCoordinator.cancelPendingValidation()
        suggestionCoordinator.dismiss()
        isEditingPath = false
        pathEditor.isHidden = true
        breadcrumbContainer.isHidden = false
        onEditingStateChanged?(false)
        needsLayout = true
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        if restoreBrowserFocus {
            onPathEditingEnded?()
        }
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    // MARK: - NSAccessibility

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .group }
    public override func accessibilityLabel() -> String? {
        GotooL10n.text("statusBar.path.barA11y", defaultValue: "Path Bar")
    }

    public override func accessibilityPerformPress() -> Bool {
        guard !isEditingPath else { return false }
        beginPathEditing()
        return true
    }

    public override func accessibilityChildren() -> [Any]? {
        var children: [Any] = []
        if isEditingPath {
            children.append(pathEditor)
            return children
        }
        if !ellipsisButton.isHidden && ellipsisButton.superview === breadcrumbContainer {
            children.append(ellipsisButton)
        }
        children.append(contentsOf: visibleSegmentButtonsForTesting)
        if !gitStatusChip.isHidden {
            children.append(gitStatusChip)
        }
        let editTrigger = GotooAccessibilityProxyElement(
            hostView: self,
            role: .button,
            localFrame: { [weak self] in
                guard let self else { return .zero }
                let rect = self.trailingEditRect
                return rect.width > 0 ? rect : self.bounds
            },
            label: { [weak self] in
                guard let self else {
                    return GotooL10n.text("statusBar.path.editA11y", defaultValue: "Edit Path")
                }
                let path = self.currentDisplayPath.trimmingCharacters(in: .whitespacesAndNewlines)
                return path.isEmpty
                    ? GotooL10n.text("statusBar.path.editA11y", defaultValue: "Edit Path")
                    : String(
                        format: GotooL10n.text("statusBar.path.editWithPathA11y", defaultValue: "Edit Path: %@"),
                        path
                    )
            },
            help: { [weak self] in self?.pathTooltipText },
            onPress: { [weak self] in
                guard let self, !self.isEditingPath else { return false }
                self.beginPathEditing()
                return true
            }
        )
        children.append(editTrigger)
        return children
    }

    // MARK: - Breadcrumb Menus & Testing Triggers

    public func triggerEllipsisMenuForTesting() {
        showAncestorMenu(anchor: ellipsisButton)
    }

    public func triggerEllipsisDragHoverForTesting(urls: [URL], isCopy: Bool = false) {
        showAncestorDropMenu(urls: urls, isCopy: isCopy, anchor: ellipsisButton)
    }

    public func triggerSiblingMenuForTesting(for url: URL, anchor: NSView) {
        showSiblingMenu(for: url, anchor: anchor)
    }

    public func waitForPendingSiblingMenuLoad() async {
        while let task = siblingMenuTask {
            await task.value
            if siblingMenuTask == nil {
                break
            }
        }
    }

    private func focusableBreadcrumbViews() -> [GotooFocusableView] {
        var views: [GotooFocusableView] = []
        if !ellipsisButton.isHidden && ellipsisButton.superview === breadcrumbContainer {
            views.append(ellipsisButton)
        }
        views.append(contentsOf: visibleSegmentButtonsForTesting)
        return views
    }

    private func moveSegmentFocus(from index: Int, delta: Int) {
        let focusables = focusableBreadcrumbViews()
        guard !focusables.isEmpty else { return }
        let nextIndex = (index + delta + focusables.count) % focusables.count
        window?.makeFirstResponder(focusables[nextIndex])
    }

    private func showSiblingMenu(for url: URL, anchor: NSView) {
        let parent = url.deletingLastPathComponent()
        let showHidden = AppState.shared.settings.showHiddenFiles
        siblingMenuToken &+= 1
        let token = siblingMenuToken
        siblingMenuTask?.cancel()
        siblingMenuTask = Task { @MainActor [weak self, weak anchor] in
            let result = await FileService.loadSiblingDirectoriesResultAsync(
                in: parent,
                showHidden: showHidden,
                limit: 30
            )
            guard let self else { return }
            defer {
                if self.siblingMenuToken == token {
                    self.siblingMenuTask = nil
                }
            }
            guard !Task.isCancelled,
                self.siblingMenuToken == token,
                let anchor,
                anchor.window != nil || self.onPresentSiblingMenuForTesting != nil
            else {
                return
            }

            let menu = NSMenu()
            switch result {
            case .success(let siblings):
                guard !siblings.isEmpty else { return }
                for entry in siblings {
                    let item = NSMenuItem(title: entry.name, action: #selector(self.siblingPicked(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = entry.url
                    item.image = ThumbnailService.shared.immediateIcon(for: entry, size: 14)
                    if entry.url.standardizedFileURL.path == url.standardizedFileURL.path {
                        item.state = .on
                    }
                    menu.addItem(item)
                }
            case .failure(let readError):
                menu.autoenablesItems = false
                let item = NSMenuItem(
                    title: String(
                        format: GotooL10n.text(
                            "statusBar.path.siblingMenuError",
                            defaultValue: "Unable to load sibling folders: %@"
                        ),
                        readError.shortReason
                    ),
                    action: nil,
                    keyEquivalent: ""
                )
                item.isEnabled = false
                if let img = GotooSymbolMetrics.configuredImage(
                    readError.symbolName,
                    pointSize: 12,
                    weight: .medium,
                    accessibilityDescription: readError.title
                ) {
                    img.isTemplate = true
                    item.image = img
                }
                menu.addItem(item)
            }
            if let presenter = self.onPresentSiblingMenuForTesting {
                presenter(menu, anchor)
            } else {
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
            }
        }
    }

    @objc private func siblingPicked(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        onNavigate?(url)
    }

    private func showAncestorMenu(anchor: NSView) {
        let ancestors = hiddenAncestors
        guard !ancestors.isEmpty else { return }
        let menu = NSMenu()
        for ancestor in ancestors {
            let item = NSMenuItem(title: ancestor.title, action: #selector(ancestorPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = StatusBarAncestorMenuPayload(item: ancestor)
            item.image = menuImage(for: ancestor)
            menu.addItem(item)
        }
        if let presenter = onPresentAncestorMenuForTesting {
            presenter(menu, anchor)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
        }
    }

    private func validateAncestorDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = FileDragDrop.fileURLs(from: sender)
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        return PathBarBreadcrumbHelper.validateOverflowAncestorDrop(ancestors: hiddenAncestors, urls: urls, isCopy: isCopy)
    }

    private func showAncestorDropMenu(urls: [URL], isCopy: Bool, anchor: NSView) {
        let targets = PathBarBreadcrumbHelper.droppableAncestors(from: hiddenAncestors, urls: urls, isCopy: isCopy)
        guard !targets.isEmpty else { return }
        let menu = NSMenu()
        for ancestor in targets {
            let item = NSMenuItem(title: ancestor.title, action: #selector(ancestorDropPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = StatusBarAncestorDropPayload(urls: urls, destination: ancestor.url, isCopy: isCopy)
            item.image = menuImage(for: ancestor)
            menu.addItem(item)
        }
        if let presenter = onPresentAncestorMenuForTesting {
            presenter(menu, anchor)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
        }
    }

    private func menuImage(for ancestor: PathBarView.AncestorItem) -> NSImage? {
        if ancestor.cloudAccountID != nil {
            let img = NSImage(systemSymbolName: "folder", accessibilityDescription: ancestor.title)
            img?.size = NSSize(width: 14, height: 14)
            return img
        }
        if ancestor.url.isFileURL {
            let icon = NSWorkspace.shared.icon(forFile: ancestor.url.path)
            icon.size = NSSize(width: 14, height: 14)
            return icon
        }
        let img = NSImage(systemSymbolName: "folder", accessibilityDescription: ancestor.title)
        img?.size = NSSize(width: 14, height: 14)
        return img
    }

    @objc private func ancestorPicked(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? StatusBarAncestorMenuPayload else { return }
        let item = payload.item
        if let cloudID = item.cloudAccountID, let folderID = item.cloudFolderID, let onSelectCloudFolder {
            onSelectCloudFolder(cloudID, folderID)
        } else {
            onNavigate?(item.url)
        }
    }

    @objc private func ancestorDropPicked(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? StatusBarAncestorDropPayload else { return }
        guard PathBarBreadcrumbHelper.canAcceptFileDrop(urls: payload.urls, destination: payload.destination, isCopy: payload.isCopy) else {
            return
        }
        onDropURLsToDirectory?(payload.urls, payload.destination, payload.isCopy)
    }

    private var isCurrentLocationLocal: Bool {
        currentURL.isFileURL
            && !isExternalOrRemoteLocation
            && !isReadOnlyArchive
            && activeServerID == nil
    }

    private func refreshLiveSuggestions() {
        guard isEditingPath else { return }
        suggestionCoordinator.scheduleRefresh(
            rawInput: pathEditor.stringValue,
            currentURL: currentURL,
            isLocalLocation: isCurrentLocationLocal,
            anchorView: pathEditor,
            preferredEdge: .maxY,
            onSelectItem: { [weak self] item in
                self?.activateSuggestion(item)
            }
        )
    }

    private func activateSuggestion(_ item: PathBarSuggestionItem) {
        let isLocal = isCurrentLocationLocal
        let baseURL = currentURL
        suggestionCoordinator.dismiss()
        guard let route = PathBarSuggestionCoordinator.resolveRoute(for: item, currentURL: baseURL, isLocalLocation: isLocal) else {
            endPathEditing(restoreBrowserFocus: true)
            return
        }
        endPathEditing(restoreBrowserFocus: true)
        PathBarSubmissionCoordinator.dispatchRoute(
            route,
            onCommandRoute: onCommandRoute,
            onNavigate: onNavigate
        )
    }

    public func submitEditedPath(_ rawInput: String) {
        suggestionCoordinator.dismiss()
        let isLocal = isCurrentLocationLocal
        submissionCoordinator.submit(
            rawInput: rawInput,
            currentURL: currentURL,
            activeServerID: activeServerID,
            isLocalLocation: isLocal,
            anchorView: pathEditor,
            preferredEdge: .maxY,
            onEndEditing: { [weak self] in
                self?.endPathEditing(restoreBrowserFocus: true)
            },
            onUpdateInputText: { [weak self] formatted in
                self?.pathEditor.stringValue = formatted
            },
            onDispatchRoute: { [weak self] route in
                guard let self else { return }
                PathBarSubmissionCoordinator.dispatchRoute(
                    route,
                    onCommandRoute: self.onCommandRoute,
                    onNavigate: self.onNavigate
                )
            }
        )
    }

    public func waitForPendingPathValidationForTesting() async {
        await submissionCoordinator.waitForPendingValidationForTesting()
    }

    public func waitForPendingSuggestionsForTesting() async {
        await suggestionCoordinator.waitForPendingRefreshForTesting()
    }

    public func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === pathEditor {
            submissionCoordinator.cancelPendingValidation()
            refreshLiveSuggestions()
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === pathEditor else { return false }
        if commandSelector == #selector(NSResponder.moveUp(_:)) {
            return suggestionCoordinator.moveSelection(delta: -1)
        }
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            return suggestionCoordinator.moveSelection(delta: 1)
        }
        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            if let completed = suggestionCoordinator.tabCompletionText(for: pathEditor.stringValue)
                ?? PathBarView.completePathPrefix(
                    pathEditor.stringValue,
                    baseURL: currentURL,
                    quickLaunchItems: AppState.shared.settings.quickLaunchItems,
                    includeHiddenFiles: AppState.shared.settings.showHiddenFiles
                )
            {
                pathEditor.stringValue = completed
                if let editor = window?.fieldEditor(false, for: pathEditor) {
                    editor.selectedRange = NSRange(location: (completed as NSString).length, length: 0)
                }
                refreshLiveSuggestions()
            }
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if let selected = suggestionCoordinator.selectedSuggestion {
                activateSuggestion(selected)
                return true
            }
            suggestionCoordinator.dismiss()
            submitEditedPath(pathEditor.stringValue)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            suggestionCoordinator.dismiss()
            endPathEditing(restoreBrowserFocus: true)
            return true
        }
        return false
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === pathEditor,
            isEditingPath,
            !isStartingPathEdit,
            !submissionCoordinator.isRecoveryPopoverActive,
            !suggestionCoordinator.isPresentingPopover
        {
            endPathEditing(restoreBrowserFocus: false)
        }
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if isEditingPath {
            return super.hitTest(point)
        }
        if !gitStatusChip.isHidden && gitStatusChip.frame.contains(local) {
            return gitStatusChip
        }
        if !breadcrumbContainer.isHidden && breadcrumbContainer.frame.contains(local) {
            let containerPt = breadcrumbContainer.convert(local, from: self)
            if !ellipsisButton.isHidden && ellipsisButton.superview === breadcrumbContainer && ellipsisButton.frame.contains(containerPt) {
                return ellipsisButton
            }
            for seg in segmentViews where !seg.isHidden && seg.frame.contains(containerPt) {
                return seg
            }
        }
        return self
    }

    public override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        GotooTooltipController.shared.hide(for: self)
        guard !isEditingPath else {
            super.mouseDown(with: event)
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        if !gitStatusChip.isHidden && gitStatusChip.frame.contains(local) {
            super.mouseDown(with: event)
            return
        }
        if !breadcrumbContainer.isHidden && breadcrumbContainer.frame.contains(local) {
            let containerPt = breadcrumbContainer.convert(local, from: self)
            if !ellipsisButton.isHidden && ellipsisButton.superview === breadcrumbContainer && ellipsisButton.frame.contains(containerPt) {
                super.mouseDown(with: event)
                return
            }
            if segmentViews.contains(where: { !$0.isHidden && $0.frame.contains(containerPt) }) {
                super.mouseDown(with: event)
                return
            }
        }
        beginPathEditing()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        if !isEditingPath && bounds.width > 0 && bounds.height > 0 {
            let iconEditRect = NSRect(x: 0, y: 0, width: min(25, bounds.width), height: bounds.height)
            if iconEditRect.width > 0 {
                addCursorRect(iconEditRect, cursor: .iBeam)
            }
            let trailing = trailingEditRect
            if trailing.width > 0 {
                addCursorRect(trailing, cursor: .iBeam)
            }
        }
    }

    public override func mouseEntered(with event: NSEvent) {
        updateHoverState(for: convert(event.locationInWindow, from: nil))
    }

    public override func mouseMoved(with event: NSEvent) {
        updateHoverState(for: convert(event.locationInWindow, from: nil))
    }

    public override func mouseExited(with event: NSEvent) {
        if isPathHovered {
            isPathHovered = false
            needsDisplay = true
        }
        GotooTooltipController.shared.scheduleHoverHide(for: self)
    }

    private func isPointOverInteractiveSubcontrol(_ point: NSPoint) -> Bool {
        if !gitStatusChip.isHidden && gitStatusChip.frame.contains(point) {
            return true
        }
        if !breadcrumbContainer.isHidden && breadcrumbContainer.frame.contains(point) {
            let containerPt = breadcrumbContainer.convert(point, from: self)
            if !ellipsisButton.isHidden && ellipsisButton.superview === breadcrumbContainer && ellipsisButton.frame.contains(containerPt) {
                return true
            }
            if segmentViews.contains(where: { !$0.isHidden && $0.frame.contains(containerPt) }) {
                return true
            }
        }
        return false
    }

    private func updateHoverState(for point: NSPoint) {
        let nextHover = !isEditingPath && !isPointOverInteractiveSubcontrol(point) && bounds.contains(point)
        if isPathHovered != nextHover {
            isPathHovered = nextHover
            needsDisplay = true
            if nextHover {
                let anchorRect = trailingEditRect.width > 0 ? trailingEditRect : bounds
                GotooTooltipController.shared.schedule(text: pathTooltipText, for: self, anchorRect: anchorRect)
            } else {
                GotooTooltipController.shared.scheduleHoverHide(for: self)
            }
        }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            isPathHovered = false
            siblingMenuToken &+= 1
            siblingMenuTask?.cancel()
            siblingMenuTask = nil
            ellipsisButton.cancelPendingDragHover()
            gitStatusController.tearDown()
            submissionCoordinator.tearDown()
            suggestionCoordinator.tearDown()
            GotooTooltipController.shared.hide(for: self)
        }
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        validateFolderDrop(sender)
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        validateFolderDrop(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        isDropHighlighted = false
        needsDisplay = true
    }

    public override func draggingEnded(_ sender: any NSDraggingInfo) {
        isDropHighlighted = false
        needsDisplay = true
    }

    public override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        isDropHighlighted = false
        needsDisplay = true
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropHighlighted = false
        needsDisplay = true
        guard let target = PathBarBreadcrumbHelper.singlePathBarDropTarget(from: sender) else {
            return false
        }
        switch target {
        case .navigateFolder(let dir):
            onNavigate?(dir)
        case .revealFile(let fileURL):
            onRevealFile?(fileURL)
        }
        return true
    }

    private func validateFolderDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = PathBarBreadcrumbHelper.validateSinglePathBarDrop(sender)
        let nextHighlight = !op.isEmpty
        if isDropHighlighted != nextHighlight {
            isDropHighlighted = nextHighlight
            needsDisplay = true
        }
        return op
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let leftPad: CGFloat = 6
        let rightPad: CGFloat = 6
        let iconW: CGFloat = 14
        let iconGap: CGFloat = 5
        locationIconView.frame = NSRect(x: leftPad, y: 0, width: iconW, height: h)
        let textX = leftPad + iconW + iconGap

        if isEditingPath {
            breadcrumbContainer.isHidden = true
            breadcrumbContainer.frame = .zero
            gitStatusChip.isHidden = true
            gitStatusChip.frame = .zero
            pathEditor.isHidden = false
            pathEditor.frame = NSRect(x: textX, y: 0, width: max(40, bounds.width - textX - rightPad), height: h)
            lastPlacedContentMaxX = 0
        } else {
            pathEditor.isHidden = true
            breadcrumbContainer.isHidden = false
            let containerMaxX: CGFloat
            if gitStatus != nil && bounds.width >= 180 {
                let maxChipW = min(148, floor((bounds.width - textX - rightPad) * 0.45))
                let chipW = gitStatusChip.idealWidth(maxWidth: maxChipW)
                if chipW > 0 {
                    let preferredChipH = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(24))
                    let chipH: CGFloat
                    if h >= DesignTokens.minPointerTarget {
                        chipH = min(h, max(DesignTokens.minPointerTarget, min(preferredChipH, h - 2)))
                    } else {
                        chipH = max(0, h)
                    }
                    let chipY = floor((h - chipH) / 2)
                    let chipX = bounds.width - rightPad - chipW
                    gitStatusChip.isHidden = false
                    gitStatusChip.frame = NSRect(x: chipX, y: chipY, width: chipW, height: chipH)
                    containerMaxX = max(textX, chipX - 6)
                } else {
                    gitStatusChip.isHidden = true
                    gitStatusChip.frame = .zero
                    containerMaxX = max(textX, bounds.width - rightPad)
                }
            } else {
                gitStatusChip.isHidden = true
                gitStatusChip.frame = .zero
                containerMaxX = max(textX, bounds.width - rightPad)
            }
            let containerW = max(0, containerMaxX - textX)
            breadcrumbContainer.frame = NSRect(x: textX, y: 0, width: containerW, height: h)
            layoutBreadcrumbSegments(availableWidth: containerW, height: h)
        }
        window?.invalidateCursorRects(for: self)
    }

    private func layoutBreadcrumbSegments(availableWidth: CGFloat, height: CGFloat) {
        overflowAncestors.removeAll()
        lastPlacedContentMaxX = 0
        guard !segmentViews.isEmpty, availableWidth > 0 else {
            ellipsisButton.isHidden = true
            ellipsisButton.frame = .zero
            ellipsisButton.removeFromSuperview()
            return
        }

        let desiredWidths = segmentViews.map { max(24, ceil($0.intrinsicContentSize.width)) }
        let ellipsisW = max(DesignTokens.minPointerTarget, ceil(ellipsisButton.intrinsicContentSize.width))
        let ellipsisStride = ellipsisW + 2
        var needsEllipsis = !truncatedAncestors.isEmpty
        var totalW = desiredWidths.dropLast().reduce(CGFloat(0)) { $0 + $1 + 2 } + (desiredWidths.last ?? 0)
        if needsEllipsis {
            totalW += ellipsisStride
        }

        var visibleIndices = Set(segmentViews.indices)
        if totalW > availableWidth, segmentViews.count > 1 {
            for idx in 0..<(segmentViews.count - 1) {
                if totalW <= availableWidth { break }
                if !needsEllipsis {
                    needsEllipsis = true
                    totalW += ellipsisStride
                }
                visibleIndices.remove(idx)
                totalW -= (desiredWidths[idx] + 2)
            }
        }

        var x: CGFloat = 0
        var placedEllipsis = false

        func placeEllipsisIfNeeded() {
            guard needsEllipsis && !placedEllipsis else { return }
            let remaining = availableWidth - x
            guard remaining >= ellipsisW + 2 + 24 else {
                ellipsisButton.isHidden = true
                ellipsisButton.frame = .zero
                ellipsisButton.removeFromSuperview()
                placedEllipsis = true
                return
            }
            if ellipsisButton.superview !== breadcrumbContainer {
                breadcrumbContainer.addSubview(ellipsisButton)
            }
            ellipsisButton.isHidden = false
            ellipsisButton.frame = NSRect(x: x, y: 0, width: ellipsisW, height: height)
            x += ellipsisW + 2
            lastPlacedContentMaxX = ellipsisButton.frame.maxX
            placedEllipsis = true
        }

        placeEllipsisIfNeeded()

        let orderedVisible = segmentViews.indices.filter { visibleIndices.contains($0) }
        for (pos, idx) in orderedVisible.enumerated() {
            let seg = segmentViews[idx]
            let isLastVisible = (pos == orderedVisible.count - 1)
            let remaining = availableWidth - x
            let minRequired: CGFloat = isLastVisible ? 24 : 32
            if remaining < minRequired {
                seg.isHidden = true
                seg.frame = .zero
                visibleIndices.remove(idx)
                continue
            }
            let segW = min(desiredWidths[idx], remaining)
            seg.isHidden = false
            seg.frame = NSRect(x: x, y: 0, width: segW, height: height)
            lastPlacedContentMaxX = seg.frame.maxX
            x += segW + 2
        }

        for idx in segmentViews.indices where !visibleIndices.contains(idx) {
            let seg = segmentViews[idx]
            seg.isHidden = true
            seg.frame = .zero
            overflowAncestors.append(
                PathBarView.AncestorItem(
                    title: seg.segmentTitle,
                    url: seg.url,
                    cloudAccountID: seg.cloudAccountID,
                    cloudFolderID: seg.cloudFolderID
                )
            )
        }

        if hiddenAncestors.isEmpty {
            ellipsisButton.isHidden = true
            ellipsisButton.frame = .zero
            ellipsisButton.removeFromSuperview()
        } else if !placedEllipsis {
            needsEllipsis = true
            placeEllipsisIfNeeded()
        }

        let visibleOpticalRef = PathBarBreadcrumbHelper.opticalReferenceText(for: visibleSegmentTitles)
        ellipsisButton.opticalReferenceText = visibleOpticalRef
        for seg in segmentViews where !seg.isHidden {
            seg.opticalReferenceText = visibleOpticalRef
        }

        let focusables = focusableBreadcrumbViews()
        for (idx, view) in focusables.enumerated() {
            if let seg = view as? StatusBarBreadcrumbSegmentView {
                seg.onMoveFocus = { [weak self] delta in
                    self?.moveSegmentFocus(from: idx, delta: delta)
                }
            } else if let ellipsis = view as? StatusBarBreadcrumbEllipsisButton {
                ellipsis.onMoveFocus = { [weak self] delta in
                    self?.moveSegmentFocus(from: idx, delta: delta)
                }
            }
        }
        GotooKeyViewLoop.chain([self] + focusables)
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        if bounds.width > 2 && bounds.height > 2 {
            let capsule = NSBezierPath(
                roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                xRadius: DesignTokens.radiusControl,
                yRadius: DesignTokens.radiusControl
            )
            if isEditingPath {
                theme.surfaceRaised.setFill()
                capsule.fill()
                theme.accent.setStroke()
                capsule.lineWidth = 1.2
                capsule.stroke()
            } else if isDropHighlighted {
                theme.accent.withAlphaComponent(0.16).setFill()
                capsule.fill()
                theme.accent.setStroke()
                capsule.lineWidth = 1.2
                capsule.stroke()
            } else if isPathHovered {
                theme.controlHover.setFill()
                capsule.fill()
            }
        }

        let baseAccent =
            locationColorHex.flatMap { LocationColorPalette.nsColor(fromHex: $0) }
            ?? theme.accent.withAlphaComponent(0.85)
        if isEditingPath {
            locationIconView.tintColor = theme.accent
        } else if isReadOnlyArchive {
            locationIconView.tintColor = theme.warning.withAlphaComponent(0.95)
        } else if isWritableArchive {
            locationIconView.tintColor = theme.accent.withAlphaComponent(0.95)
        } else if isExternalOrRemoteLocation {
            locationIconView.tintColor = baseAccent.withAlphaComponent(0.95)
        } else {
            locationIconView.tintColor = theme.inkSecondary
        }

        if !isEditingPath {
            drawKeyboardFocusRingIfNeeded()
        }
    }
}

/// 底部状态栏（26pt 高，融入画布底色）：左侧交互路径栏、中间瞬态消息与操作胶囊、右侧 AI 三按钮、右栏任务队列与磁盘可用空间。
@MainActor
public final class StatusBarView: NSView {

    public static let taskHoverOpenDelay: TimeInterval = 0.18
    public static let taskMilestoneInterval: TimeInterval = 10.0

    public weak var stateOverride: AppState?
    private var windowState: AppState { stateOverride ?? AppState.activeWindowState }

    public var announcementService: AccessibilityAnnouncementService = .shared
    public var taskQueue: TaskQueue = .shared
    public let hoverCoordinator = HoverMenuCoordinator<StatusBarHoverTrigger>(preferAbove: true)

    public var hoverMenusEnabled: Bool = AppState.shared.settings.hoverBarMenusEnabled {
        didSet {
            if !hoverMenusEnabled {
                hoverCoordinator.dismiss()
            }
        }
    }

    public var onNavigate: ((URL) -> Void)? {
        didSet { pathBarView.onNavigate = onNavigate }
    }
    public var onCommandRoute: ((PathBarCommandRoute) -> Void)? {
        didSet { pathBarView.onCommandRoute = onCommandRoute }
    }
    public var onOpenGitTerminal: ((URL) -> Void)? {
        didSet { pathBarView.onOpenGitTerminal = onOpenGitTerminal }
    }
    public var onCopyGitBranch: ((String) -> Void)? {
        didSet { pathBarView.onCopyGitBranch = onCopyGitBranch }
    }
    public var onSelectGitFile: ((URL) -> Void)? {
        didSet { pathBarView.onSelectGitFile = onSelectGitFile }
    }
    public var onRevealFile: ((URL) -> Void)? {
        didSet { pathBarView.onRevealFile = onRevealFile }
    }
    public var onSelectCloudFolder: ((UUID, String) -> Void)? {
        didSet { pathBarView.onSelectCloudFolder = onSelectCloudFolder }
    }
    public var onDropURLsToDirectory: (([URL], URL, Bool) -> Void)? {
        didSet { pathBarView.onDropURLsToDirectory = onDropURLsToDirectory }
    }
    public var currentGitStatus: GitRepositoryStatus? { pathBarView.gitStatus }
    public var onPathEditingEnded: (() -> Void)? {
        didSet { pathBarView.onPathEditingEnded = onPathEditingEnded }
    }
    public var onOpenFolderNote: ((NSView) -> Void)?
    public var onOpenTasks: (() -> Void)?
    public var onOpenTaskError: ((UUID) -> Void)?
    public var onOpenAIInbox: (() -> Void)?
    public var onOpenAIDedupe: (() -> Void)?
    public var onOpenAITimeline: (() -> Void)?
    public var onOpenSmartClean: (() -> Void)?
    public var onTasksInspected: (() -> Void)?
    public var onSearch: ((String, SearchScope) -> Void)?
    public var onExitSearch: (() -> Void)?
    public var onSearchFocusChanged: ((Bool) -> Void)?
    public var onSearchScopeChanged: ((SearchScope) -> Void)?
    public var onSearchMatchContentChanged: ((Bool) -> Void)?

    private let searchTriggerBtn = GotooPillButton(
        title: "",
        symbol: "magnifyingglass",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooL10n.text("statusBar.search.tooltip", defaultValue: "Search Files"),
        isToggleable: true
    )
    private let searchClearBtn = SidebarSearchClearButton(
        symbol: "xmark.circle.fill",
        pointSize: 10.5,
        weight: .medium,
        tooltip: GotooL10n.text("statusBar.search.clearTooltip", defaultValue: "Clear Search")
    )
    private lazy var compactSearchHost = CompactSearchPopoverHost(
        configuration: CompactSearchPopoverHost.Configuration(
            placement: { .above },
            shouldForwardFocus: { [weak self] in
                self?.isSidebarVisible == false
            },
            onApplyQueryText: { [weak self] query, scope in
                self?.setSearchQueryText(query, scope: scope)
            },
            onSearch: { [weak self] query, scope in
                self?.onSearch?(query, scope)
            },
            onExitSearch: { [weak self] in
                self?.exitSearchFromStatusBar()
            },
            onScopeChanged: { [weak self] scope in
                self?.onSearchScopeChanged?(scope)
            },
            onMatchContentChanged: { [weak self] matchContent in
                self?.onSearchMatchContentChanged?(matchContent)
            },
            onFocusChanged: { [weak self] focused in
                self?.onSearchFocusChanged?(focused)
            },
            onRefreshUI: { [weak self] in
                guard let self else { return }
                self.applyCompactButtonAppearance()
                self.needsLayout = true
            }
        )
    )
    private var isSidebarVisible: Bool = true
    internal var searchDebounceInterval: TimeInterval {
        get { compactSearchHost.searchDebounceInterval }
        set { compactSearchHost.searchDebounceInterval = newValue }
    }
    private let summaryLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11))
    private let pathBarView = StatusBarPathView(frame: .zero)
    private let folderNoteChip = FolderNoteChipButton(frame: .zero)
    private var lastFolderNotePath: String = ""
    private var isCurrentLocationLocalNoteEligible = false
    private let messageIconView = NSImageView(frame: .zero)
    private let messageLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11), alignment: .center)
    private let messageActionButton = GotooPillButton(title: "", style: .neutral)
    private var inlineActionTitle: String?
    private var inlineActionTooltip: String?
    private var inlineActionHandler: (() -> Void)?
    private let taskProgress = NSProgressIndicator(frame: .zero)
    private let taskButton = GotooPillButton(
        title: "",
        symbol: "checklist",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooTooltipController.tooltipText(
            GotooL10n.text("statusBar.tasks.tooltip", defaultValue: "Task Queue"),
            action: .showTasks
        ),
        isToggleable: true
    )
    private let freeSpaceButton = GotooPillButton(title: "", style: .ghost)
    private let aiInboxBtn = GotooPillButton(
        title: "",
        symbol: "tray.2.fill",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooTooltipController.tooltipText(
            GotooL10n.text("statusBar.aiInbox.tooltip", defaultValue: "AI Smart Inbox"),
            action: .aiAutoInbox
        ),
        isToggleable: true
    )
    private let aiDedupeBtn = GotooPillButton(
        title: "",
        symbol: "square.on.square.dashed",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooTooltipController.tooltipText(
            GotooL10n.text("statusBar.aiDedupe.tooltip", defaultValue: "Visual & Byte Deduplication"),
            action: .aiDedupe
        ),
        isToggleable: true
    )
    private let aiTimelineBtn = GotooPillButton(
        title: "",
        symbol: "clock.arrow.2.circlepath",
        style: .ghost,
        compactIconOnly: true,
        tooltip: GotooTooltipController.tooltipText(
            GotooL10n.text("statusBar.aiTimeline.tooltip", defaultValue: "Action Timeline"),
            action: .aiTimeline
        ),
        isToggleable: true
    )
    private let aiClusterSep = HairlineView(frame: .zero)
    private var lastPendingInboxCount = 0
    private var lastUnreadAIAutoActionCount = 0
    private var lastUnreadAIInboxErrorCount = 0
    private var lastUnreadRemoteTransferCompletedCount = 0
    private var lastCapacityPath: String = ""
    private var capacityGeneration: UInt64 = 0
    private var columnSplitMetrics: ColumnBarSplitMetrics?
    private var lastPaneSummaryText: String = ""
    private var activeAIMode: BottomAIPanelMode?
    private var lastActiveTasks = 0
    private var lastTotalTasks = 0
    private var lastFailedTasks = 0
    private var lastPausedTasks = 0
    private var lastActiveTaskTooltipSummary: String?
    private var rawStatusText: String = ""
    private var currentStatusAction: StatusAction?
    private var currentMessageSymbolName: String = ""
    private var lastTaskMilestoneAnnouncementAt: Date?
    private var lastAnnouncedTaskPercent: Int?
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        refreshFontsForCurrentTier()
    }

    private func refreshFontsForCurrentTier() {
        let tier = typographyTier
        let scale = DesignTokens.typography(for: tier)
        let labelFont = DesignTokens.fontMonoDigits(tier == .standard ? 11.0 : 10.0)
        for l in [summaryLabel, messageLabel] {
            l.font = labelFont
            l.needsDisplay = true
        }
        freeSpaceButton.font = labelFont
        freeSpaceButton.needsDisplay = true
        let btnFont = (tier == .standard) ? DesignTokens.fontMicro(10.5) : scale.microFont
        let taskFont = DesignTokens.fontMonoDigits(tier == .standard ? 10.5 : scale.microSize, weight: .medium)
        messageActionButton.font = btnFont
        taskButton.font = taskFont
        for btn in [searchTriggerBtn, aiInboxBtn, aiDedupeBtn, aiTimelineBtn] {
            btn.font = btnFont
            btn.needsDisplay = true
        }
        compactSearchHost.setTypographyTier(tier)
        pathBarView.setTypographyTier(tier)
        folderNoteChip.setTypographyTier(tier)
        messageActionButton.needsDisplay = true
        taskButton.needsDisplay = true
        updateMessageAppearance()
        needsLayout = true
        needsDisplay = true
    }

    public var visibleSummaryFrame: NSRect { .zero }
    public var pathBarViewForTesting: StatusBarPathView { pathBarView }
    public var folderNoteChipForTesting: FolderNoteChipButton { folderNoteChip }
    public var visibleFolderNoteChipFrame: NSRect { folderNoteChip.isHidden ? .zero : folderNoteChip.frame }
    public var visiblePathBarFrame: NSRect { pathBarView.isHidden ? .zero : pathBarView.frame }
    public var currentDisplayPath: String { pathBarView.currentDisplayPath }
    public var pathTooltipTextForTesting: String { pathBarView.pathTooltipTextForTesting }
    public var isEditingPath: Bool { pathBarView.isEditingPath }
    public var visibleMessageIconFrame: NSRect { messageIconView.isHidden ? .zero : messageIconView.frame }
    public var visibleMessageFrame: NSRect { messageLabel.isHidden ? .zero : messageLabel.frame }
    public var statusActionButtonForTesting: GotooPillButton { messageActionButton }
    public var visibleMessageActionButtonFrame: NSRect { messageActionButton.isHidden ? .zero : messageActionButton.frame }
    public var visibleMessageActionTitleForTesting: String { messageActionButton.isHidden ? "" : messageActionButton.title }
    public var isInlineActionButtonHiddenForTesting: Bool { messageActionButton.isHidden }
    public var inlineActionButtonTitleForTesting: String { visibleMessageActionTitleForTesting }
    public var visibleMessageIconSymbolNameForTesting: String { messageIconView.isHidden ? "" : currentMessageSymbolName }
    public var visibleMessageIconAccessibilityLabelForTesting: String? { messageIconView.accessibilityLabel() }
    public var visibleMessageTextForTesting: String { messageLabel.stringValue }
    public var visibleTaskButtonFrame: NSRect { taskButton.frame }
    public var visibleFreeSpaceFrame: NSRect { freeSpaceButton.isHidden ? .zero : freeSpaceButton.frame }
    public var freeSpaceButtonForTesting: GotooPillButton { freeSpaceButton }
    public var searchTriggerButtonForTesting: GotooPillButton { searchTriggerBtn }
    public var searchClearButtonForTesting: NSView { searchClearBtn }
    internal var compactSearchPopoverForTesting: CompactSearchPopoverController? { compactSearchHost.popover }
    public var isCompactSearchPopoverShownForTesting: Bool { compactSearchHost.isShown }
    public var isSearchFocused: Bool { compactSearchHost.isShown }
    private var hasActiveSearch: Bool { compactSearchHost.hasActiveSearch }
    public var visibleAIInboxButtonFrame: NSRect { aiInboxBtn.isHidden ? .zero : aiInboxBtn.frame }
    public var visibleAIDedupeButtonFrame: NSRect { aiDedupeBtn.isHidden ? .zero : aiDedupeBtn.frame }
    public var visibleAITimelineButtonFrame: NSRect { aiTimelineBtn.isHidden ? .zero : aiTimelineBtn.frame }
    public var visibleAIClusterFrame: NSRect { aiInboxBtn.frame.union(aiDedupeBtn.frame).union(aiTimelineBtn.frame) }
    public var failedTaskCountForTesting: Int { lastFailedTasks }
    public var taskButtonStyleForTesting: GotooPillButton.Style { taskButton.style }
    public var aiInboxBadgeCountForTesting: Int { aiInboxBtn.badgeCount }
    public var aiInboxBadgeToneForTesting: GotooIndicatorTone { aiInboxBtn.badgeTone }
    public var aiTimelineBadgeCountForTesting: Int { aiTimelineBtn.badgeCount }
    public var taskBadgeCountForTesting: Int { taskButton.badgeCount }
    public var taskShowsIndicatorDotForTesting: Bool { taskButton.showsIndicatorDot }
    internal var taskButtonForTesting: GotooPillButton { taskButton }

    public func setFreeSpaceTextForTesting(_ text: String) {
        freeSpaceButton.title = text
        needsLayout = true
    }

    public func setColumnSplitMetrics(_ metrics: ColumnBarSplitMetrics?) {
        guard columnSplitMetrics != metrics else { return }
        columnSplitMetrics = metrics
        needsLayout = true
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        for l in [summaryLabel, messageLabel] {
            l.font = DesignTokens.fontMonoDigits(11)
            l.lineBreakMode = .byTruncatingMiddle
        }
        summaryLabel.isHidden = true
        summaryLabel.setAccessibilityLabel(GotooL10n.text("statusBar.a11y.summary", defaultValue: "Directory Item Summary"))
        pathBarView.isHidden = true
        pathBarView.onNavigate = { [weak self] url in
            self?.onNavigate?(url)
        }
        pathBarView.onCommandRoute = { [weak self] route in
            if let onCommandRoute = self?.onCommandRoute {
                onCommandRoute(route)
            } else if case .navigate(let url) = route {
                self?.onNavigate?(url)
            }
        }
        pathBarView.onOpenGitTerminal = { [weak self] dir in
            self?.onOpenGitTerminal?(dir)
        }
        pathBarView.onCopyGitBranch = { [weak self] branch in
            self?.onCopyGitBranch?(branch)
        }
        pathBarView.onSelectGitFile = { [weak self] fileURL in
            self?.onSelectGitFile?(fileURL)
        }
        pathBarView.onRevealFile = { [weak self] fileURL in
            self?.onRevealFile?(fileURL)
        }
        pathBarView.onSelectCloudFolder = { [weak self] accountID, folderID in
            self?.onSelectCloudFolder?(accountID, folderID)
        }
        pathBarView.onDropURLsToDirectory = { [weak self] urls, destination, isCopy in
            self?.onDropURLsToDirectory?(urls, destination, isCopy)
        }
        pathBarView.onPathEditingEnded = { [weak self] in
            self?.onPathEditingEnded?()
        }
        pathBarView.onEditingStateChanged = { [weak self] _ in
            guard let self else { return }
            self.needsLayout = true
            self.layoutSubtreeIfNeeded()
        }
        messageIconView.imageScaling = .scaleProportionallyDown
        messageIconView.isHidden = true
        messageIconView.setAccessibilityElement(true)
        messageLabel.alignment = .center
        messageLabel.setAccessibilityLabel(GotooL10n.text("statusBar.a11y.statusMessage", defaultValue: "Status Message"))
        messageActionButton.font = DesignTokens.fontMicro(10.5)
        messageActionButton.style = .neutral
        messageActionButton.isToggledOn = true
        messageActionButton.cornerRadius = 10
        messageActionButton.compactIconOnly = false
        messageActionButton.horizontalPadding = 8
        messageActionButton.verticalPadding = 2
        messageActionButton.isHidden = true
        messageActionButton.target = self
        messageActionButton.action = #selector(triggerStatusAction)
        freeSpaceButton.font = DesignTokens.fontMonoDigits(11)
        freeSpaceButton.cornerRadius = DesignTokens.radiusControl
        freeSpaceButton.horizontalPadding = 6
        freeSpaceButton.verticalPadding = 2
        freeSpaceButton.setAccessibilityLabel(GotooL10n.text("statusBar.a11y.freeSpace", defaultValue: "Available Disk Space"))
        freeSpaceButton.target = self
        freeSpaceButton.action = #selector(openSmartClean)

        taskProgress.style = .bar
        taskProgress.controlSize = .small
        taskProgress.minValue = 0
        taskProgress.maxValue = 1
        taskProgress.isHidden = true
        taskProgress.setAccessibilityLabel(GotooL10n.text("statusBar.a11y.taskProgress", defaultValue: "Background Task Progress"))

        taskButton.font = DesignTokens.fontMonoDigits(10.5, weight: .medium)
        taskButton.cornerRadius = DesignTokens.radiusControl
        taskButton.compactIconOnly = true
        taskButton.horizontalPadding = 5
        taskButton.verticalPadding = 2
        taskButton.symbolPointSize = 10.5
        taskButton.target = self
        taskButton.action = #selector(openTasks)
        taskButton.tracksHoverWhenInactive = true
        taskButton.onHoverChanged = { [weak self] hovered in
            guard let self, self.hoverMenusEnabled else { return }
            if hovered {
                self.onTasksInspected?()
            }
            self.hoverCoordinator.handleTriggerHoverChanged(
                trigger: .tasks,
                anchor: self.taskButton,
                alignment: .trailing,
                isHovered: hovered,
                customOpenDelay: Self.taskHoverOpenDelay
            ) { [weak self] in
                self?.makeTasksHoverMenuController()
            }
        }
        taskButton.onRightClick = { [weak self] _ in
            guard let self else { return }
            self.hoverCoordinator.presentPinned(
                self.makeTasksHoverMenuController(),
                for: .tasks,
                anchor: self.taskButton,
                alignment: .trailing
            )
        }
        hoverCoordinator.openDelay = Self.taskHoverOpenDelay
        hoverCoordinator.closeDelay = 0.22
        hoverCoordinator.registerTriggerView(taskButton)
        hoverCoordinator.onActiveTriggerChanged = { [weak self] active in
            guard let self else { return }
            self.taskButton.isToggledOn = (self.lastActiveTasks > 0) || (active == .tasks)
        }

        for (btn, sel) in [
            (aiInboxBtn, #selector(openAIInbox)),
            (aiDedupeBtn, #selector(openAIDedupe)),
            (aiTimelineBtn, #selector(openAITimeline)),
        ] {
            btn.font = DesignTokens.fontMicro(10.5)
            btn.cornerRadius = DesignTokens.radiusControl
            btn.compactIconOnly = true
            btn.horizontalPadding = 5
            btn.verticalPadding = 2
            btn.symbolPointSize = 10.5
            btn.target = self
            btn.action = sel
        }
        searchTriggerBtn.font = DesignTokens.fontMicro(10.5)
        searchTriggerBtn.cornerRadius = DesignTokens.radiusControl
        searchTriggerBtn.compactIconOnly = true
        searchTriggerBtn.horizontalPadding = 5
        searchTriggerBtn.verticalPadding = 2
        searchTriggerBtn.symbolPointSize = 10.5
        searchTriggerBtn.setAccessibilityLabel(GotooL10n.text("statusBar.search.tooltip", defaultValue: "Search Files"))
        searchTriggerBtn.isHidden = true
        searchTriggerBtn.target = self
        searchTriggerBtn.action = #selector(searchTriggerClicked)

        searchClearBtn.isHidden = true
        searchClearBtn.onClick = { [weak self] in
            self?.exitSearchFromStatusBar()
        }

        folderNoteChip.isHidden = true
        folderNoteChip.onClick = { [weak self] in
            guard let self else { return }
            self.onOpenFolderNote?(self.folderNoteChip)
        }

        aiClusterSep.isHidden = true
        for v: NSView in [
            searchTriggerBtn, searchClearBtn,
            summaryLabel, pathBarView, folderNoteChip, messageIconView, messageLabel, messageActionButton, aiInboxBtn, aiDedupeBtn, aiTimelineBtn,
            aiClusterSep, taskProgress, taskButton, freeSpaceButton,
        ] {
            addSubview(v)
        }
        applyTheme()
        refreshShortcutTooltips()
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        compactSearchHost.handleViewWillMove(toWindow: newWindow)
    }

    public override func viewDidHide() {
        super.viewDidHide()
        compactSearchHost.handleViewDidHide()
    }

    public func setSidebarVisible(_ visible: Bool) {
        if visible {
            compactSearchHost.dismissIfShown(reason: .hostWindowEvent)
        }
        guard isSidebarVisible != visible else { return }
        isSidebarVisible = visible
        needsLayout = true
    }

    public func syncSearchState(
        query: String,
        scope: SearchScope,
        isSearching: Bool,
        matchContent: Bool,
        hasActiveSmartFolder: Bool,
        searchBackend: PaneSearchBackend,
        activeProjectHubName: String? = nil
    ) {
        compactSearchHost.syncSearchState(
            query: query,
            scope: scope,
            isSearching: isSearching,
            matchContent: matchContent,
            hasActiveSmartFolder: hasActiveSmartFolder,
            searchBackend: searchBackend,
            activeProjectHubName: activeProjectHubName
        )
        applyCompactButtonAppearance()
        refreshShortcutTooltips()
        needsLayout = true
    }

    public func syncSearchState(
        query: String,
        scope: SearchScope,
        isSearching: Bool,
        matchContent: Bool,
        hasActiveSmartFolder: Bool,
        isRemotePane: Bool
    ) {
        syncSearchState(
            query: query,
            scope: scope,
            isSearching: isSearching,
            matchContent: matchContent,
            hasActiveSmartFolder: hasActiveSmartFolder,
            searchBackend: isRemotePane ? .remote : .local
        )
    }

    public func setSearchQueryText(_ text: String, scope: SearchScope? = nil) {
        compactSearchHost.setSearchQueryText(text, scope: scope)
        applyCompactButtonAppearance()
        refreshShortcutTooltips()
        needsLayout = true
    }

    public func focusSearch() {
        guard !isSidebarVisible else { return }
        compactSearchHost.present(from: searchTriggerBtn)
    }

    public func resignSearchFocusIfNeeded() {
        compactSearchHost.dismissIfShown(reason: .hostWindowEvent)
    }

    @objc private func searchTriggerClicked() {
        compactSearchHost.handleTriggerClick(from: searchTriggerBtn)
    }

    private func exitSearchFromStatusBar() {
        compactSearchHost.clearForExit()
        applyCompactButtonAppearance()
        refreshShortcutTooltips()
        needsLayout = true
        if let onExitSearch {
            onExitSearch()
        } else {
            onSearch?("", compactSearchHost.state.scope)
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        refreshFontsForCurrentTier()
        summaryLabel.textColor = theme.inkSecondary
        freeSpaceButton.needsDisplay = true
        aiClusterSep.lineColor = theme.hairline
        pathBarView.applyTheme()
        folderNoteChip.applyTheme()
        compactSearchHost.applyThemeAndRefreshFonts()
        searchTriggerBtn.needsDisplay = true
        searchClearBtn.needsDisplay = true
        messageActionButton.needsDisplay = true
        aiInboxBtn.needsDisplay = true
        aiDedupeBtn.needsDisplay = true
        aiTimelineBtn.needsDisplay = true
        taskButton.needsDisplay = true
        hoverCoordinator.applyTheme()
        updateMessageAppearance()
        needsLayout = true
        needsDisplay = true
    }

    public func beginPathEditing() {
        pathBarView.isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        pathBarView.beginPathEditing()
    }

    public func endPathEditing(restoreBrowserFocus: Bool = false) {
        pathBarView.endPathEditing(restoreBrowserFocus: restoreBrowserFocus)
    }

    public func dismissHoverMenus() {
        hoverCoordinator.dismiss()
    }

    private func updateMessageAppearance() {
        let theme = windowState.resolvedTheme
        let severity = windowState.statusSeverity
        let category = windowState.statusCategory
        let cue = DesignTokens.statusCue(for: severity, category: category)
        let tint: NSColor
        switch severity {
        case .info:
            switch category {
            case .remoteServer, .aiAutomation, .plugin:
                tint = theme.accent
            case .general, .fileOp:
                tint = theme.inkSecondary
            }
        case .success: tint = theme.success
        case .error: tint = theme.danger
        }
        messageLabel.textColor = tint
        if rawStatusText.isEmpty {
            messageLabel.stringValue = ""
            messageLabel.toolTip = nil
            messageIconView.image = nil
            messageIconView.toolTip = nil
            messageIconView.setAccessibilityLabel(nil)
            currentMessageSymbolName = ""
            return
        }
        let displayText: String
        if theme.differentiateWithoutColor && !rawStatusText.hasPrefix(cue.textPrefix) {
            displayText = cue.textPrefix + rawStatusText
        } else {
            displayText = rawStatusText
        }
        messageLabel.stringValue = displayText
        messageLabel.toolTip = displayText
        let pointSize: CGFloat = (typographyTier == .standard) ? 11.0 : 10.0
        messageIconView.image = GotooSymbolMetrics.opticallyCenteredTemplateImage(
            cue.symbolName,
            pointSize: pointSize,
            weight: .medium,
            canvasSize: NSSize(width: 14, height: 20),
            accessibilityDescription: cue.accessibilityLabel
        )
        messageIconView.contentTintColor = tint
        messageIconView.toolTip = cue.accessibilityLabel
        messageIconView.setAccessibilityLabel(cue.accessibilityLabel)
        currentMessageSymbolName = cue.symbolName
    }

    private func applyCompactButtonAppearance() {
        for btn in [searchTriggerBtn, taskButton, aiInboxBtn, aiDedupeBtn, aiTimelineBtn] {
            btn.compactIconOnly = true
            btn.horizontalPadding = 5
            btn.title = ""
        }
        searchTriggerBtn.isToggledOn = hasActiveSearch || compactSearchHost.isShown
        searchClearBtn.isHidden = isSidebarVisible || !hasActiveSearch
        searchClearBtn.needsDisplay = true
        aiInboxBtn.style = (activeAIMode != .inbox && (lastPendingInboxCount > 0 || lastUnreadAIInboxErrorCount > 0)) ? .neutral : .ghost
        aiInboxBtn.isToggledOn = (activeAIMode == .inbox)
        if lastUnreadAIInboxErrorCount > 0 {
            aiInboxBtn.badgeCount = lastUnreadAIInboxErrorCount
            aiInboxBtn.badgeTone = .danger
            aiInboxBtn.showsIndicatorDot = false
        } else if lastPendingInboxCount > 0 {
            aiInboxBtn.badgeCount = lastPendingInboxCount
            aiInboxBtn.badgeTone = .accent
            aiInboxBtn.showsIndicatorDot = false
        } else {
            aiInboxBtn.badgeCount = 0
            aiInboxBtn.showsIndicatorDot = false
        }

        aiDedupeBtn.isToggledOn = (activeAIMode == .dedupe)
        aiDedupeBtn.badgeCount = 0
        aiDedupeBtn.showsIndicatorDot = false

        aiTimelineBtn.isToggledOn = (activeAIMode == .timeline)
        aiTimelineBtn.badgeCount = lastUnreadAIAutoActionCount
        aiTimelineBtn.badgeTone = .accent
        aiTimelineBtn.showsIndicatorDot = false

        if lastFailedTasks > 0 {
            taskButton.badgeCount = lastFailedTasks
            taskButton.badgeTone = .danger
            taskButton.showsIndicatorDot = false
        } else if lastActiveTasks > 0 {
            taskButton.badgeCount = lastActiveTasks
            taskButton.badgeTone = .accent
            taskButton.showsIndicatorDot = false
        } else if lastUnreadRemoteTransferCompletedCount > 0 {
            taskButton.badgeCount = 0
            taskButton.showsIndicatorDot = true
            taskButton.indicatorDotTone = .success
        } else {
            taskButton.badgeCount = 0
            taskButton.showsIndicatorDot = false
        }
    }

    public static func compactBriefText(for brief: FolderBrief) -> String {
        if brief.visualDuplicateHintCount > 0 {
            return String(
                format: GotooL10n.text("statusBar.brief.similar", defaultValue: "%d items · %d similar groups"),
                brief.totalCount,
                brief.visualDuplicateHintCount
            )
        }
        if brief.recentCount > 0 {
            return String(
                format: GotooL10n.text("statusBar.brief.recent7Days", defaultValue: "%d items · %d in last 7 days"),
                brief.totalCount,
                brief.recentCount
            )
        }
        if let top = brief.topCategories.first {
            return String(
                format: GotooL10n.text("statusBar.brief.topCategory", defaultValue: "%d items · %d %@"),
                brief.totalCount,
                top.count,
                top.label
            )
        }
        return String(
            format: GotooL10n.text("statusBar.brief.total", defaultValue: "%d items"),
            brief.totalCount
        )
    }

    private func syncUnifiedActionButton() {
        if inlineActionHandler != nil, let title = inlineActionTitle, !title.isEmpty {
            messageActionButton.title = title
            messageActionButton.toolTip = inlineActionTooltip
            messageActionButton.setAccessibilityLabel(title)
            messageActionButton.isHidden = false
        } else if !rawStatusText.isEmpty, let action = currentStatusAction, !action.title.isEmpty {
            messageActionButton.title = action.title
            messageActionButton.toolTip = action.title
            messageActionButton.setAccessibilityLabel(action.title)
            messageActionButton.isHidden = false
        } else {
            messageActionButton.title = ""
            messageActionButton.toolTip = nil
            messageActionButton.isHidden = true
            messageActionButton.frame = .zero
        }
    }

    public func setInlineAction(title: String, tooltip: String? = nil, action: @escaping () -> Void) {
        inlineActionTitle = title
        inlineActionTooltip = tooltip
        inlineActionHandler = action
        syncUnifiedActionButton()
        needsLayout = true
        needsDisplay = true
    }

    public func clearInlineAction() {
        inlineActionHandler = nil
        inlineActionTitle = nil
        inlineActionTooltip = nil
        syncUnifiedActionButton()
        needsLayout = true
        needsDisplay = true
    }

    public func triggerInlineActionForTesting() {
        triggerStatusAction()
    }

    public func setActiveAIMode(_ mode: BottomAIPanelMode?) {
        guard activeAIMode != mode else { return }
        activeAIMode = mode
        applyCompactButtonAppearance()
        refreshShortcutTooltips()
    }

    public override func layout() {
        let w = bounds.width
        let h = bounds.height

        summaryLabel.isHidden = true
        summaryLabel.frame = .zero
        aiClusterSep.isHidden = true
        aiClusterSep.frame = .zero

        let labelFont = freeSpaceButton.font ?? DesignTokens.fontMonoDigits(11)
        let fontLineH = ceil(labelFont.ascender - labelFont.descender + labelFont.leading)
        let scaledBaseH = max(20, ceil(20 * DesignTokens.activeTextScale))
        let itemH = min(max(20, h - 2), max(scaledBaseH, fontLineH + 4))
        let btnY = floor((h - itemH) / 2)
        let pathExtraPad = min(1, btnY)
        let pathY = btnY - pathExtraPad
        let pathH = itemH + pathExtraPad * 2
        let noteChipH: CGFloat = h >= DesignTokens.minPointerTarget ? min(h, max(pathH, DesignTokens.minPointerTarget)) : pathH
        let noteChipY: CGFloat = floor((h - noteChipH) / 2)
        let iconBtnW: CGFloat = max(24, ceil(24 * DesignTokens.activeTextScale))
        let aiGap: CGFloat = 4

        func layoutStatusMessage(msgX: CGFloat, msgMaxW: CGFloat, btnY: CGFloat) {
            let hasInlineAction = (inlineActionHandler != nil) && !(inlineActionTitle?.isEmpty ?? true)
            let hasStatusAction = !rawStatusText.isEmpty && (currentStatusAction != nil) && !(currentStatusAction?.title.isEmpty ?? true)
            let hasAction = (hasInlineAction || hasStatusAction) && !messageActionButton.title.isEmpty
            let actionW: CGFloat = hasAction ? max(40, ceil(messageActionButton.intrinsicContentSize.width)) : 0
            let actionGap: CGFloat = hasAction ? 6 : 0

            if !messageLabel.stringValue.isEmpty && msgMaxW >= 56 {
                let iconW: CGFloat = 14
                let iconGap: CGFloat = 3
                let showAction = hasAction && (msgMaxW >= iconW + iconGap + 36 + actionGap + actionW)
                let reservedActionW: CGFloat = showAction ? (actionW + actionGap) : 0
                let maxTextW = max(0, msgMaxW - iconW - iconGap - reservedActionW)
                let desiredTextW = ceil(messageLabel.intrinsicContentSize.width) + 8
                let textW = min(maxTextW, desiredTextW)
                let groupW = iconW + iconGap + textW + reservedActionW
                let groupX = msgX + floor(max(0, (msgMaxW - groupW) / 2))
                messageIconView.isHidden = false
                messageIconView.frame = NSRect(x: groupX, y: btnY, width: iconW, height: itemH)
                messageLabel.isHidden = false
                messageLabel.frame = NSRect(x: groupX + iconW + iconGap, y: btnY, width: textW, height: itemH)
                if showAction {
                    messageActionButton.isHidden = false
                    messageActionButton.cornerRadius = floor(itemH / 2)
                    messageActionButton.frame = NSRect(
                        x: messageLabel.frame.maxX + actionGap,
                        y: btnY,
                        width: actionW,
                        height: itemH
                    )
                } else {
                    messageActionButton.isHidden = true
                    messageActionButton.frame = .zero
                }
            } else if hasInlineAction && msgMaxW >= actionW {
                messageIconView.isHidden = true
                messageIconView.frame = .zero
                messageLabel.isHidden = true
                messageLabel.frame = .zero
                messageActionButton.isHidden = false
                messageActionButton.cornerRadius = floor(itemH / 2)
                let actionX = msgX + floor(max(0, (msgMaxW - actionW) / 2))
                messageActionButton.frame = NSRect(x: actionX, y: btnY, width: actionW, height: itemH)
            } else {
                messageIconView.isHidden = true
                messageIconView.frame = .zero
                messageLabel.isHidden = true
                messageLabel.frame = .zero
                messageActionButton.isHidden = true
                messageActionButton.frame = .zero
            }
        }

        func hideStatusMessage() {
            messageIconView.isHidden = true
            messageIconView.frame = .zero
            messageLabel.isHidden = true
            messageLabel.frame = .zero
            messageActionButton.isHidden = true
            messageActionButton.frame = .zero
        }

        func hideFolderNoteChip() {
            folderNoteChip.isHidden = true
            folderNoteChip.frame = .zero
        }

        func layoutCenterContent(leftEdge: CGFloat, rightEdge: CGFloat) {
            // AI 三纯图标按钮右对齐至中栏右端，从左到右保持 收件箱 → 去重 → 时间轴
            aiTimelineBtn.frame = NSRect(x: rightEdge - iconBtnW, y: btnY, width: iconBtnW, height: itemH)
            aiDedupeBtn.frame = NSRect(x: aiTimelineBtn.frame.minX - aiGap - iconBtnW, y: btnY, width: iconBtnW, height: itemH)
            aiInboxBtn.frame = NSRect(x: aiDedupeBtn.frame.minX - aiGap - iconBtnW, y: btnY, width: iconBtnW, height: itemH)

            let contentMaxX = aiInboxBtn.frame.minX - 8
            let availW = max(0, contentMaxX - leftEdge)

            if pathBarView.isEditingPath {
                hideStatusMessage()
                hideFolderNoteChip()
                pathBarView.isHidden = false
                pathBarView.frame = NSRect(x: leftEdge, y: pathY, width: max(80, availW), height: pathH)
                return
            }

            let hasInlineAction = (inlineActionHandler != nil) && !(inlineActionTitle?.isEmpty ?? true)
            let hasStatusAction = !rawStatusText.isEmpty && (currentStatusAction != nil) && !(currentStatusAction?.title.isEmpty ?? true)
            let hasAction = (hasInlineAction || hasStatusAction) && !messageActionButton.title.isEmpty
            let actionW: CGFloat = hasAction ? max(40, ceil(messageActionButton.intrinsicContentSize.width)) : 0
            let actionGap: CGFloat = hasAction ? 6 : 0
            let hasText = !messageLabel.stringValue.isEmpty
            let hasMsgContent = hasText || hasInlineAction
            let hasFolderNote = isCurrentLocationLocalNoteEligible && (folderNoteChip.note?.isEmpty == false)
            let noteGap: CGFloat = 6
            let minNoteW: CGFloat = 64

            if !pathBarView.hasConfiguredPath {
                pathBarView.isHidden = true
                pathBarView.frame = .zero
                hideFolderNoteChip()
                layoutStatusMessage(msgX: leftEdge, msgMaxW: availW, btnY: btnY)
                return
            }

            if !hasMsgContent {
                hideStatusMessage()
                if hasFolderNote {
                    let idealPathW = pathBarView.idealDisplayWidth(maxWidth: availW)
                    let idealNoteW = folderNoteChip.idealWidth(maxWidth: max(0, availW - noteGap - 68))
                    if idealNoteW >= minNoteW && idealPathW + noteGap + idealNoteW <= availW {
                        pathBarView.isHidden = false
                        pathBarView.frame = NSRect(x: leftEdge, y: pathY, width: idealPathW, height: pathH)
                        folderNoteChip.isHidden = false
                        folderNoteChip.frame = NSRect(x: pathBarView.frame.maxX + noteGap, y: noteChipY, width: idealNoteW, height: noteChipH)
                        return
                    } else if availW >= 96 + noteGap + minNoteW {
                        let noteAllocW = min(idealNoteW, max(minNoteW, floor((availW - noteGap) * 0.36)))
                        let pathAllocW = pathBarView.idealDisplayWidth(maxWidth: availW - noteGap - noteAllocW)
                        if pathAllocW > 0 && noteAllocW >= minNoteW {
                            pathBarView.isHidden = false
                            pathBarView.frame = NSRect(x: leftEdge, y: pathY, width: pathAllocW, height: pathH)
                            folderNoteChip.isHidden = false
                            folderNoteChip.frame = NSRect(x: pathBarView.frame.maxX + noteGap, y: noteChipY, width: noteAllocW, height: noteChipH)
                            return
                        }
                    }
                }
                hideFolderNoteChip()
                let pathW = pathBarView.idealDisplayWidth(maxWidth: availW)
                if availW >= 40 && pathW > 0 {
                    pathBarView.isHidden = false
                    pathBarView.frame = NSRect(x: leftEdge, y: pathY, width: pathW, height: pathH)
                } else {
                    pathBarView.isHidden = true
                    pathBarView.frame = .zero
                }
                return
            }

            let desiredMsgW: CGFloat
            let minMsgW: CGFloat
            if hasText {
                let iconW: CGFloat = 14
                let iconGap: CGFloat = 3
                let reservedActionW = hasAction ? (actionGap + actionW) : 0
                desiredMsgW = iconW + iconGap + ceil(messageLabel.intrinsicContentSize.width) + 8 + reservedActionW
                minMsgW = max(56, hasAction ? (iconW + iconGap + 36 + actionGap + actionW) : 56)
            } else {
                desiredMsgW = actionW
                minMsgW = actionW
            }

            let idealPathW = pathBarView.idealDisplayWidth(maxWidth: availW)
            if hasFolderNote {
                let remainingForNote = availW - idealPathW - noteGap - 8 - desiredMsgW
                let idealNoteW = folderNoteChip.idealWidth(maxWidth: remainingForNote)
                if idealNoteW >= minNoteW && idealPathW + noteGap + idealNoteW + 8 + desiredMsgW <= availW {
                    pathBarView.isHidden = false
                    pathBarView.frame = NSRect(x: leftEdge, y: pathY, width: idealPathW, height: pathH)
                    folderNoteChip.isHidden = false
                    folderNoteChip.frame = NSRect(x: pathBarView.frame.maxX + noteGap, y: noteChipY, width: idealNoteW, height: noteChipH)
                    let msgX = folderNoteChip.frame.maxX + 8
                    layoutStatusMessage(msgX: msgX, msgMaxW: contentMaxX - msgX, btnY: btnY)
                    return
                }
            }
            hideFolderNoteChip()
            if idealPathW + 8 + desiredMsgW <= availW {
                pathBarView.isHidden = false
                pathBarView.frame = NSRect(x: leftEdge, y: pathY, width: idealPathW, height: pathH)
                let msgX = pathBarView.frame.maxX + 8
                layoutStatusMessage(msgX: msgX, msgMaxW: contentMaxX - msgX, btnY: btnY)
            } else if availW >= 96 + 8 + minMsgW {
                let msgAllocW = min(desiredMsgW, max(minMsgW, floor((availW - 8) * 0.48)))
                let pathAllocW = pathBarView.idealDisplayWidth(maxWidth: availW - 8 - msgAllocW)
                pathBarView.isHidden = false
                pathBarView.frame = NSRect(x: leftEdge, y: pathY, width: pathAllocW, height: pathH)
                let msgX = pathBarView.frame.maxX + 8
                layoutStatusMessage(msgX: msgX, msgMaxW: contentMaxX - msgX, btnY: btnY)
            } else {
                pathBarView.isHidden = true
                pathBarView.frame = .zero
                layoutStatusMessage(msgX: leftEdge, msgMaxW: availW, btnY: btnY)
            }
        }

        func layoutBottomLeftSearch(at baseLeftEdge: CGFloat) -> CGFloat {
            guard !isSidebarVisible else {
                searchTriggerBtn.isHidden = true
                searchTriggerBtn.frame = .zero
                searchClearBtn.isHidden = true
                searchClearBtn.frame = .zero
                return baseLeftEdge
            }
            searchTriggerBtn.isHidden = false
            searchTriggerBtn.frame = NSRect(x: baseLeftEdge, y: btnY, width: iconBtnW, height: itemH)
            if hasActiveSearch {
                searchClearBtn.isHidden = false
                searchClearBtn.frame = NSRect(x: searchTriggerBtn.frame.maxX + 2, y: btnY, width: iconBtnW, height: itemH)
                return searchClearBtn.frame.maxX + 6
            }
            searchClearBtn.isHidden = true
            searchClearBtn.frame = .zero
            return searchTriggerBtn.frame.maxX + 6
        }

        if let m = columnSplitMetrics, m.hasRightColumn, let rightMinX = m.rightMinX, let rightMaxX = m.rightMaxX {
            let centerMinX = floor(m.centerMinX)
            let centerMaxX = floor(m.centerMaxX)
            let rMinX = floor(rightMinX)
            let rMaxX = floor(rightMaxX)
            let rightW = max(80, rMaxX - rMinX)
            let desiredSpaceW: CGFloat =
                freeSpaceButton.title.isEmpty
                ? 0
                : min(max(180, ceil(180 * DesignTokens.activeTextScale)), ceil(freeSpaceButton.intrinsicContentSize.width) + 4)

            super.layout()

            let effectiveLeftEdge = layoutBottomLeftSearch(at: centerMinX)
            layoutCenterContent(leftEdge: effectiveLeftEdge, rightEdge: centerMaxX)

            // 右栏：左端对齐任务队列纯图标按钮，右端对齐磁盘可用空间
            taskButton.frame = NSRect(x: rMinX, y: btnY, width: min(rightW, iconBtnW), height: itemH)

            let showProg = lastActiveTasks > 0 && (rightW - iconBtnW - min(desiredSpaceW, 110) - 16 >= 42)
            taskProgress.isHidden = !showProg
            if showProg {
                taskProgress.frame = NSRect(x: taskButton.frame.maxX + 5, y: floor((h - 10) / 2), width: 44, height: 10)
            }

            let spaceMinX = (showProg ? taskProgress.frame.maxX : taskButton.frame.maxX) + 6
            let availSpaceW = rMaxX - spaceMinX
            if !freeSpaceButton.title.isEmpty && availSpaceW >= 54 {
                freeSpaceButton.isHidden = false
                let spaceW = min(availSpaceW, max(54, desiredSpaceW))
                freeSpaceButton.frame = NSRect(x: rMaxX - spaceW, y: btnY, width: spaceW, height: itemH)
            } else {
                freeSpaceButton.isHidden = true
                freeSpaceButton.frame = .zero
            }
            return
        }

        // 双栏或独立模式：右侧保留任务队列与可用空间，AI 三纯图标按钮右对齐于任务按钮左侧，路径栏左顶格对齐
        let leftEdge = floor(columnSplitMetrics?.centerMinX ?? 4)
        let rightEdge = floor(columnSplitMetrics?.centerMaxX ?? (w - DesignTokens.windowEdgeMargin))
        let compactBar = w > 0 && w < 680
        super.layout()

        let showFreeSpace = w >= 420 && !freeSpaceButton.title.isEmpty
        freeSpaceButton.isHidden = !showFreeSpace
        let maxSpaceW = compactBar ? 136 : max(220, ceil(220 * DesignTokens.activeTextScale))
        let spaceW: CGFloat =
            showFreeSpace
            ? min(maxSpaceW, max(92, ceil(freeSpaceButton.intrinsicContentSize.width) + 6))
            : 0
        let spaceGap: CGFloat = spaceW > 0 ? 8 : 0
        freeSpaceButton.frame = NSRect(x: rightEdge - spaceW, y: btnY, width: spaceW, height: itemH)

        let taskX = rightEdge - spaceW - spaceGap - iconBtnW
        taskButton.frame = NSRect(x: taskX, y: btnY, width: iconBtnW, height: itemH)

        let showProg = lastActiveTasks > 0 && w >= 520
        taskProgress.isHidden = !showProg
        let progW: CGFloat = showProg ? 46 : 0
        if showProg {
            taskProgress.frame = NSRect(x: taskX - 52, y: floor((h - 10) / 2), width: 46, height: 10)
        }

        let clusterRightEdge = taskX - 10 - (progW > 0 ? progW + 4 : 0)
        let effectiveLeftEdge = layoutBottomLeftSearch(at: leftEdge)
        layoutCenterContent(leftEdge: effectiveLeftEdge, rightEdge: clusterRightEdge)
    }

    public func setFolderNote(_ note: FolderNote?, for url: URL?) {
        lastFolderNotePath = url?.path ?? ""
        isCurrentLocationLocalNoteEligible = (url?.isFileURL == true) && !(url.map(ArchiveLocationURL.isArchiveURL) ?? false)
        folderNoteChip.configure(note: isCurrentLocationLocalNoteEligible ? note : nil)
        needsLayout = true
    }

    public func refreshFolderNote(for pane: PaneState?) {
        guard let pane,
            pane.activeCloudAccountID == nil,
            pane.activeServerID == nil,
            !pane.isBrowsingArchive,
            pane.currentURL.isFileURL
        else {
            lastFolderNotePath = ""
            isCurrentLocationLocalNoteEligible = false
            folderNoteChip.configure(note: nil)
            needsLayout = true
            return
        }
        let targetURL = pane.currentURL
        isCurrentLocationLocalNoteEligible = true
        lastFolderNotePath = targetURL.path
        let note = FileService.readFolderNote(for: targetURL)
        folderNoteChip.configure(note: note)
        needsLayout = true
    }

    public func update(
        pane: PaneState?,
        statusText: String,
        activeTasks: Int,
        totalTasks: Int,
        showHidden: Bool = false,
        statusAction: StatusAction? = nil
    ) {
        if let pane {
            pathBarView.configure(with: PanePathDisplayInfo.resolve(for: pane, state: windowState))
            let isLocalEligible =
                pane.activeCloudAccountID == nil
                && pane.activeServerID == nil
                && !pane.isBrowsingArchive
                && pane.currentURL.isFileURL
            if isLocalEligible {
                let notePath = pane.currentURL.path
                if !isCurrentLocationLocalNoteEligible || notePath != lastFolderNotePath {
                    refreshFolderNote(for: pane)
                }
            } else if isCurrentLocationLocalNoteEligible || folderNoteChip.note != nil {
                refreshFolderNote(for: nil)
            }
            if let readError = pane.localLoadError {
                lastPaneSummaryText = readError.shortReason
            } else {
                lastPaneSummaryText = PaneItemCountFormatter.format(totalCount: pane.entries.count, selectedEntries: pane.selectedEntries)
            }

            if let accountID = pane.activeCloudAccountID {
                capacityGeneration &+= 1
                lastCapacityPath = pane.currentURL.absoluteString
                let state = AppState.shared
                let quota = state.cloudQuotas[accountID] ?? state.cloudAccount(id: accountID)?.lastQuota
                if let quota {
                    let usedStr = FileSizeFormatter.formatSystem(quota.usedBytes)
                    if let total = quota.totalBytes, total > 0 {
                        let totalStr = FileSizeFormatter.formatSystem(total)
                        freeSpaceButton.title = String(
                            format: GotooL10n.text("statusBar.capacity.cloudUsedOfTotal", defaultValue: "Cloud %@ / %@"),
                            usedStr,
                            totalStr
                        )
                    } else {
                        freeSpaceButton.title = String(
                            format: GotooL10n.text("statusBar.capacity.cloudUsed", defaultValue: "Cloud %@ used"),
                            usedStr
                        )
                    }
                } else {
                    freeSpaceButton.title = GotooL10n.text("statusBar.capacity.cloudStorage", defaultValue: "Cloud Storage")
                }
            } else if pane.isBrowsingArchive {
                capacityGeneration &+= 1
                lastCapacityPath = pane.currentURL.absoluteString
                let totalBytes = pane.entries.reduce(Int64(0)) { $0 + max(0, $1.fileSize ?? 0) }
                if totalBytes > 0 {
                    freeSpaceButton.title = String(
                        format: GotooL10n.text("statusBar.capacity.readOnlyArchiveSize", defaultValue: "Read-Only Archive · %@"),
                        FileSizeFormatter.formatSystem(totalBytes)
                    )
                } else {
                    freeSpaceButton.title = GotooL10n.text("statusBar.capacity.readOnlyArchive", defaultValue: "Read-Only Archive")
                }
            } else if pane.activeServerID != nil || !pane.currentURL.isFileURL {
                capacityGeneration &+= 1
                lastCapacityPath = pane.currentURL.absoluteString
                freeSpaceButton.title = ""
            } else {
                let targetURL = pane.currentURL
                let path = targetURL.path
                if path != lastCapacityPath || freeSpaceButton.title.isEmpty {
                    lastCapacityPath = path
                    capacityGeneration &+= 1
                    let gen = capacityGeneration
                    DispatchQueue.global(qos: .utility).async { [weak self] in
                        let cap = FileService.volumeCapacityInfo(for: targetURL)
                        DispatchQueue.main.async {
                            guard let self, self.capacityGeneration == gen else { return }
                            if let cap {
                                self.freeSpaceButton.title = String(
                                    format: GotooL10n.text("statusBar.capacity.available", defaultValue: "%@ available"),
                                    FileSizeFormatter.formatSystem(cap.available)
                                )
                            } else {
                                self.freeSpaceButton.title = ""
                            }
                            self.needsLayout = true
                        }
                    }
                }
            }
        } else {
            pathBarView.clearPath()
            refreshFolderNote(for: nil)
        }
        let isRedundantSummary = AccessibilityAnnouncementService.isRedundantItemCountSummary(
            statusText,
            severity: windowState.statusSeverity,
            paneSummaryText: lastPaneSummaryText
        )
        rawStatusText = isRedundantSummary ? "" : statusText
        if rawStatusText.isEmpty {
            currentStatusAction = nil
        } else if let action = statusAction, !action.title.isEmpty {
            currentStatusAction = action
        } else {
            currentStatusAction = nil
        }
        syncUnifiedActionButton()
        updateMessageAppearance()

        let previousActiveTasks = lastActiveTasks
        lastActiveTasks = activeTasks
        lastPendingInboxCount = windowState.cachedPendingInboxCount
        lastUnreadAIAutoActionCount = windowState.unreadAIAutoActionCount
        lastUnreadAIInboxErrorCount = windowState.unreadAIInboxErrorCount
        lastUnreadRemoteTransferCompletedCount = windowState.unreadRemoteTransferCompletedCount
        lastTotalTasks = totalTasks
        lastFailedTasks = taskQueue.failedCount
        lastPausedTasks = taskQueue.pausedCount

        let activeItems = taskQueue.tasks.filter { $0.state.isActive }
        let avgProg = activeItems.map(\.progress).reduce(0, +) / Double(max(1, activeItems.count))
        if activeTasks > 0 {
            taskButton.style = .neutral
            taskButton.symbolName = (lastPausedTasks == activeTasks) ? "pause.circle" : "checklist"
            taskButton.isToggledOn = true
            taskButton.alphaValue = 1.0
            taskProgress.isIndeterminate = avgProg <= 0.01 && lastPausedTasks < activeTasks
            if taskProgress.isIndeterminate {
                taskProgress.startAnimation(nil)
            } else {
                taskProgress.stopAnimation(nil)
                taskProgress.doubleValue = avgProg
            }
            taskProgress.isHidden = false
            lastActiveTaskTooltipSummary =
                activeItems.first?.transferSummary
                ?? String(
                    format: GotooL10n.text("statusBar.tasks.activeCount", defaultValue: "Active Tasks (%d)"),
                    activeTasks
                )
        } else if lastFailedTasks > 0 {
            taskButton.style = .destructive
            taskButton.symbolName = "exclamationmark.triangle.fill"
            taskButton.isToggledOn = true
            taskButton.alphaValue = 1.0
            taskProgress.stopAnimation(nil)
            taskProgress.isHidden = true
            lastActiveTaskTooltipSummary = nil
        } else {
            taskButton.style = .ghost
            taskButton.symbolName = "checklist"
            taskButton.isToggledOn = (hoverCoordinator.activeTrigger == .tasks)
            taskButton.alphaValue = 1.0
            taskProgress.stopAnimation(nil)
            taskProgress.isHidden = true
            lastActiveTaskTooltipSummary = nil
        }
        announceTaskLifecycleTransition(
            previousActive: previousActiveTasks,
            currentActive: activeTasks,
            firstActiveTitle: activeItems.first?.title,
            averageProgress: avgProg
        )
        refreshShortcutTooltips()
        applyCompactButtonAppearance()
        if hoverCoordinator.activeTrigger == .tasks {
            hoverCoordinator.replaceActiveContent(with: makeTasksHoverMenuController(), for: .tasks)
        }
        needsLayout = true
    }

    public func refreshShortcutTooltips() {
        pathBarView.refreshShortcutTooltips()
        let trimmedQuery = compactSearchHost.state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty {
            searchTriggerBtn.toolTip = String(
                format: GotooL10n.text("statusBar.search.activeTooltip", defaultValue: "Searching: \"%@\" · Click to edit"),
                trimmedQuery
            )
        } else if let hubName = compactSearchHost.state.activeProjectHubName, !hubName.isEmpty {
            searchTriggerBtn.toolTip = GotooTooltipController.tooltipText(
                String(
                    format: GotooL10n.text("statusBar.search.tooltipInHubFormat", defaultValue: "Search in %@"),
                    hubName
                ),
                action: .focusSearch
            )
        } else {
            searchTriggerBtn.toolTip = GotooTooltipController.tooltipText(
                GotooL10n.text("statusBar.search.tooltip", defaultValue: "Search Files"),
                action: .focusSearch
            )
        }
        searchClearBtn.toolTip = GotooL10n.text("statusBar.search.clearTooltipEsc", defaultValue: "Clear Search (Esc)")
        let remoteCompletedSuffix: String? =
            lastUnreadRemoteTransferCompletedCount > 0
            ? String(
                format: GotooL10n.text(
                    "statusbar.tasks.remoteTransferCompletedSuffix",
                    defaultValue: "%d remote transfer(s) completed"
                ),
                lastUnreadRemoteTransferCompletedCount
            )
            : nil
        if lastActiveTasks > 0 {
            let base =
                lastActiveTaskTooltipSummary
                ?? String(
                    format: GotooL10n.text("statusBar.tasks.activeCount", defaultValue: "Active Tasks (%d)"),
                    lastActiveTasks
                )
            var parts = [base]
            if lastFailedTasks > 0 {
                parts.append(
                    String(
                        format: GotooL10n.text("statusBar.tasks.failedSuffix", defaultValue: "%d failed"),
                        lastFailedTasks
                    )
                )
            }
            if let remoteCompletedSuffix {
                parts.append(remoteCompletedSuffix)
            }
            taskButton.toolTip = GotooTooltipController.tooltipText(parts.joined(separator: " · "), action: .showTasks)
        } else if lastFailedTasks > 0 {
            var text = String(
                format: GotooL10n.text("statusBar.tasks.failedTooltip", defaultValue: "Task Queue (%d failed)"),
                lastFailedTasks
            )
            if let remoteCompletedSuffix {
                text += " · \(remoteCompletedSuffix)"
            }
            taskButton.toolTip = GotooTooltipController.tooltipText(text, action: .showTasks)
        } else if lastUnreadRemoteTransferCompletedCount > 0 {
            let text = String(
                format: GotooL10n.text(
                    "statusbar.tasks.remoteTransferCompleted",
                    defaultValue: "Task Queue (%d remote transfer(s) completed)"
                ),
                lastUnreadRemoteTransferCompletedCount
            )
            taskButton.toolTip = GotooTooltipController.tooltipText(text, action: .showTasks)
        } else if lastTotalTasks > 0 {
            taskButton.toolTip = GotooTooltipController.tooltipText(
                String(
                    format: GotooL10n.text("statusBar.tasks.totalRecordsTooltip", defaultValue: "Task Queue (%d records)"),
                    lastTotalTasks
                ),
                action: .showTasks
            )
        } else {
            taskButton.toolTip = GotooTooltipController.tooltipText(
                GotooL10n.text("statusBar.tasks.tooltip", defaultValue: "Task Queue"),
                action: .showTasks
            )
        }
        let inboxBase: String
        if lastUnreadAIInboxErrorCount > 0 {
            inboxBase = String(
                format: GotooL10n.text("statusBar.aiInbox.errorTooltip", defaultValue: "AI Smart Inbox (%d execution errors)"),
                lastUnreadAIInboxErrorCount
            )
        } else if lastPendingInboxCount > 0 {
            inboxBase = String(
                format: GotooL10n.text("statusBar.aiInbox.pendingTooltip", defaultValue: "AI Smart Inbox (%d pending)"),
                lastPendingInboxCount
            )
        } else {
            inboxBase = GotooL10n.text("statusBar.aiInbox.tooltip", defaultValue: "AI Smart Inbox")
        }
        aiInboxBtn.toolTip = GotooTooltipController.tooltipText(
            activeAIMode == .inbox
                ? String(
                    format: GotooL10n.text("statusBar.panel.clickToCollapse", defaultValue: "%@ · Click to collapse"),
                    inboxBase
                )
                : inboxBase,
            action: .aiAutoInbox
        )
        let dedupeTitle = GotooL10n.text("statusBar.aiDedupe.tooltip", defaultValue: "Visual & Byte Deduplication")
        aiDedupeBtn.toolTip = GotooTooltipController.tooltipText(
            activeAIMode == .dedupe
                ? String(
                    format: GotooL10n.text("statusBar.panel.clickToCollapse", defaultValue: "%@ · Click to collapse"),
                    dedupeTitle
                )
                : dedupeTitle,
            action: .aiDedupe
        )
        let timelineBase =
            lastUnreadAIAutoActionCount > 0
            ? String(
                format: GotooL10n.text("statusBar.aiTimeline.autoActionsTooltip", defaultValue: "Action Timeline · %d auto-applied by AI"),
                lastUnreadAIAutoActionCount
            )
            : GotooL10n.text("statusBar.aiTimeline.tooltip", defaultValue: "Action Timeline")
        aiTimelineBtn.toolTip = GotooTooltipController.tooltipText(
            activeAIMode == .timeline
                ? String(
                    format: GotooL10n.text("statusBar.panel.clickToCollapse", defaultValue: "%@ · Click to collapse"),
                    timelineBase
                )
                : timelineBase,
            action: .aiTimeline
        )
        freeSpaceButton.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("statusBar.freeSpace.tooltip", defaultValue: "Smart Clean — Inspect Storage & Clean Caches"),
            action: .smartClean
        )
    }

    @objc private func openAIInbox() { onOpenAIInbox?() }
    @objc private func openAIDedupe() { onOpenAIDedupe?() }
    @objc private func openAITimeline() { onOpenAITimeline?() }
    @objc private func openSmartClean() { onOpenSmartClean?() }
    @objc private func triggerStatusAction() {
        if let inlineHandler = inlineActionHandler {
            inlineHandler()
            return
        }
        guard let action = currentStatusAction else { return }
        currentStatusAction = nil
        syncUnifiedActionButton()
        needsLayout = true
        AppState.shared.clearStatusAction()
        action.handler()
    }
    @objc private func openTasks() {
        onTasksInspected?()
        hoverCoordinator.handleDualModePrimaryClick { [weak self] in
            self?.onOpenTasks?()
        }
    }

    // MARK: - 任务队列轻量悬停预览菜单

    private static func symbolName(for kind: TaskQueue.Kind) -> String {
        switch kind {
        case .copy: return "doc.on.doc"
        case .move: return "arrow.right.doc.on.clipboard"
        case .compress: return "archivebox"
        case .extract: return "doc.zipper"
        case .download: return "arrow.down.circle"
        case .upload: return "arrow.up.circle"
        case .split: return "scissors"
        case .combine: return "doc.on.doc.fill"
        }
    }

    private func makeTasksHoverMenuController() -> HoverActionMenuController {
        let allTasks = taskQueue.tasks
        let counts = taskQueue.statusCountsSnapshot()
        let activeItems = allTasks.filter { $0.state.isActive }
        let finishedItems = Array(allTasks.filter { !$0.state.isActive }.suffix(4).reversed())
        let hasClearableFinished = counts.clearableFinished > 0
        let hasFailed = counts.failed > 0

        var sections: [HoverMenuActionSection] = []

        if !activeItems.isEmpty {
            let activeMenuItems = activeItems.map { task -> HoverMenuActionItem in
                let badge: String
                let subtitle: String
                switch task.state {
                case .waiting:
                    badge = GotooL10n.text("statusBar.tasks.badge.waiting", defaultValue: "Waiting")
                    subtitle = String(
                        format: GotooL10n.text("statusBar.tasks.subtitle.clickPause", defaultValue: "%@ · Click to pause"),
                        task.stateText
                    )
                case .running:
                    badge =
                        task.progress > 0.01
                        ? "\(Int(round(task.progress * 100)))%"
                        : GotooL10n.text("statusBar.tasks.badge.running", defaultValue: "Running")
                    subtitle = String(
                        format: GotooL10n.text("statusBar.tasks.subtitle.clickPause", defaultValue: "%@ · Click to pause"),
                        task.stateText
                    )
                case .paused:
                    badge = GotooL10n.text("statusBar.tasks.badge.paused", defaultValue: "Paused")
                    subtitle = String(
                        format: GotooL10n.text("statusBar.tasks.subtitle.clickResume", defaultValue: "%@ · Click to resume"),
                        task.stateText
                    )
                default:
                    badge = task.stateText
                    subtitle = task.stateText
                }
                return HoverMenuActionItem(
                    id: "task-active-\(task.id.uuidString)",
                    title: task.title,
                    symbol: Self.symbolName(for: task.kind),
                    badgeText: badge,
                    isToggledOn: true,
                    keepsOpenOnTrigger: true,
                    subtitle: subtitle
                ) { [weak self] in
                    switch task.state {
                    case .running, .waiting:
                        self?.taskQueue.pause(task)
                    case .paused:
                        self?.taskQueue.resume(task)
                    default:
                        break
                    }
                    if let self, self.hoverCoordinator.activeTrigger == .tasks {
                        self.hoverCoordinator.replaceActiveContent(with: self.makeTasksHoverMenuController(), for: .tasks)
                    }
                }
            }
            sections.append(
                HoverMenuActionSection(
                    title: GotooL10n.text("statusBar.tasks.section.active", defaultValue: "Active Tasks"),
                    items: activeMenuItems
                )
            )
        }

        if !finishedItems.isEmpty {
            let recentMenuItems = finishedItems.map { task -> HoverMenuActionItem in
                let badge: String
                let isFailed: Bool
                let canInteract: Bool
                let subtitle: String
                let keepsOpen: Bool
                switch task.state {
                case .finished:
                    badge = GotooL10n.text("statusBar.tasks.badge.finished", defaultValue: "Completed")
                    isFailed = false
                    canInteract = false
                    keepsOpen = false
                    subtitle = task.durationText == "—" ? task.stateText : "\(task.stateText) · \(task.durationText)"
                case .cancelled:
                    badge = GotooL10n.text("statusBar.tasks.badge.cancelled", defaultValue: "Cancelled")
                    isFailed = false
                    canInteract = task.canRetry
                    keepsOpen = task.canRetry
                    subtitle =
                        task.canRetry
                        ? GotooL10n.text("statusBar.tasks.subtitle.cancelledRetry", defaultValue: "Cancelled · Click to retry")
                        : task.stateText
                case .failed:
                    badge = GotooL10n.text("statusBar.tasks.badge.failed", defaultValue: "Failed")
                    isFailed = true
                    canInteract = true
                    keepsOpen = false
                    subtitle = String(
                        format: GotooL10n.text("statusBar.tasks.subtitle.failedInspect", defaultValue: "%@ · Click for error details"),
                        task.stateText
                    )
                default:
                    badge = task.stateText
                    isFailed = false
                    canInteract = false
                    keepsOpen = false
                    subtitle = task.stateText
                }
                return HoverMenuActionItem(
                    id: "task-recent-\(task.id.uuidString)",
                    title: task.title,
                    symbol: Self.symbolName(for: task.kind),
                    badgeText: badge,
                    isEnabled: canInteract,
                    isDestructive: isFailed,
                    keepsOpenOnTrigger: keepsOpen,
                    subtitle: subtitle
                ) { [weak self] in
                    switch task.state {
                    case .failed:
                        if let onOpenTaskError = self?.onOpenTaskError {
                            onOpenTaskError(task.id)
                        } else {
                            self?.onOpenTasks?()
                        }
                    case .cancelled where task.canRetry:
                        _ = self?.taskQueue.retry(task)
                        if let self, self.hoverCoordinator.activeTrigger == .tasks {
                            self.hoverCoordinator.replaceActiveContent(with: self.makeTasksHoverMenuController(), for: .tasks)
                        }
                    default:
                        break
                    }
                }
            }
            sections.append(
                HoverMenuActionSection(
                    title: GotooL10n.text("statusBar.tasks.section.recent", defaultValue: "Recent"),
                    items: recentMenuItems
                )
            )
        } else if activeItems.isEmpty {
            sections.append(
                HoverMenuActionSection(
                    title: GotooL10n.text("statusBar.tasks.section.status", defaultValue: "Task Status"),
                    items: [
                        HoverMenuActionItem(
                            id: "task-empty",
                            title: GotooL10n.text("statusBar.tasks.empty", defaultValue: "No background tasks"),
                            symbol: "checkmark.circle",
                            isEnabled: false
                        ) {}
                    ]
                )
            )
        }

        let sc = AppState.shared.binding(for: .showTasks).displayString
        var actionItems: [HoverMenuActionItem] = [
            HoverMenuActionItem(
                id: "task-open-window",
                title: GotooL10n.text("statusBar.tasks.openWindow", defaultValue: "Open Task Queue Window"),
                symbol: "checklist",
                shortcut: sc.isEmpty ? nil : sc
            ) { [weak self] in
                self?.onOpenTasks?()
            }
        ]
        if counts.retryableFailed > 0 {
            actionItems.append(
                HoverMenuActionItem(
                    id: "task-retry-failed",
                    title: String(
                        format: GotooL10n.text("statusBar.tasks.retryFailed", defaultValue: "Retry Failed Tasks (%d)"),
                        counts.retryableFailed
                    ),
                    symbol: "arrow.clockwise",
                    keepsOpenOnTrigger: true
                ) { [weak self] in
                    _ = self?.taskQueue.retryAllFailed()
                    if let self, self.hoverCoordinator.activeTrigger == .tasks {
                        self.hoverCoordinator.replaceActiveContent(with: self.makeTasksHoverMenuController(), for: .tasks)
                    }
                }
            )
        }
        if hasClearableFinished {
            actionItems.append(
                HoverMenuActionItem(
                    id: "task-clear-finished",
                    title: GotooL10n.text("statusBar.tasks.clearFinished", defaultValue: "Clear Completed Tasks"),
                    symbol: "trash",
                    keepsOpenOnTrigger: true
                ) { [weak self] in
                    self?.taskQueue.clearFinished()
                    if let self, self.hoverCoordinator.activeTrigger == .tasks {
                        self.hoverCoordinator.replaceActiveContent(with: self.makeTasksHoverMenuController(), for: .tasks)
                    }
                }
            )
        }
        if hasFailed {
            actionItems.append(
                HoverMenuActionItem(
                    id: "task-clear-failed",
                    title: GotooL10n.text("statusBar.tasks.clearFailed", defaultValue: "Clear Failed Tasks"),
                    symbol: "trash",
                    isDestructive: true,
                    keepsOpenOnTrigger: false
                ) { [weak self] in
                    guard let self else { return }
                    let hostWindow = self.window
                    let queue = self.taskQueue
                    Task { @MainActor [weak self] in
                        let cleared = await queue.confirmAndClearFailed(in: hostWindow)
                        guard cleared else { return }
                        if let self, self.hoverCoordinator.activeTrigger == .tasks {
                            self.hoverCoordinator.replaceActiveContent(with: self.makeTasksHoverMenuController(), for: .tasks)
                        }
                    }
                }
            )
        }
        sections.append(HoverMenuActionSection(items: actionItems))

        return HoverActionMenuController(
            sections: sections,
            width: 288,
            onDismissRequested: { [weak self] in self?.hoverCoordinator.dismiss() }
        )
    }

    private func announceTaskLifecycleTransition(
        previousActive: Int,
        currentActive: Int,
        firstActiveTitle: String?,
        averageProgress: Double
    ) {
        let now = announcementService.now()

        if previousActive == 0 && currentActive > 0 {
            let message: String
            if currentActive == 1, let title = firstActiveTitle, !title.isEmpty {
                message = String(
                    format: GotooL10n.text("statusBar.a11y.taskStartedNamed", defaultValue: "Background task started: %@"),
                    title
                )
            } else {
                message = String(
                    format: GotooL10n.text("statusBar.a11y.taskStartedCount", defaultValue: "Background tasks started, %d active"),
                    currentActive
                )
            }
            lastTaskMilestoneAnnouncementAt = now
            lastAnnouncedTaskPercent = nil
            announcementService.announce(
                message,
                priority: .medium,
                channel: .tasks,
                debounceInterval: 0,
                element: window
            )
            return
        }

        if previousActive > 0 && currentActive == 0 {
            lastTaskMilestoneAnnouncementAt = nil
            lastAnnouncedTaskPercent = nil
            announcementService.announce(
                GotooL10n.text("statusBar.a11y.allTasksFinished", defaultValue: "All background tasks completed"),
                priority: .medium,
                channel: .tasks,
                debounceInterval: 0,
                element: window
            )
            return
        }

        guard previousActive > 0 && currentActive > 0 else { return }
        if let lastAt = lastTaskMilestoneAnnouncementAt,
            now.timeIntervalSince(lastAt) < Self.taskMilestoneInterval
        {
            return
        }

        if averageProgress > 0.01 {
            let percent = min(100, max(1, Int(round(averageProgress * 100))))
            if lastAnnouncedTaskPercent == percent {
                return
            }
            lastTaskMilestoneAnnouncementAt = now
            lastAnnouncedTaskPercent = percent
            announcementService.announce(
                String(
                    format: GotooL10n.text("statusBar.a11y.taskProgressPercent", defaultValue: "Background task progress %d%%, %d active"),
                    percent,
                    currentActive
                ),
                priority: .low,
                channel: .tasks,
                debounceInterval: 0,
                element: window
            )
        } else {
            lastTaskMilestoneAnnouncementAt = now
            announcementService.announce(
                String(
                    format: GotooL10n.text("statusBar.a11y.taskInProgressCount", defaultValue: "Background tasks running, %d active"),
                    currentActive
                ),
                priority: .low,
                channel: .tasks,
                debounceInterval: 0,
                element: window
            )
        }
    }

    // MARK: - 悬停测试钩子

    public var accessibilityLabelsForTesting: (summary: String?, message: String?, freeSpace: String?, taskProgress: String?) {
        (
            summaryLabel.accessibilityLabel(),
            messageLabel.accessibilityLabel(),
            freeSpaceButton.accessibilityLabel(),
            taskProgress.accessibilityLabel()
        )
    }

    internal func simulateTaskLifecycleTickForTesting(
        activeTasks: Int,
        firstActiveTitle: String? = nil,
        averageProgress: Double = 0
    ) {
        let previous = lastActiveTasks
        lastActiveTasks = activeTasks
        announceTaskLifecycleTransition(
            previousActive: previous,
            currentActive: activeTasks,
            firstActiveTitle: firstActiveTitle,
            averageProgress: averageProgress
        )
    }

    public var activeHoverTriggerForTesting: StatusBarHoverTrigger? {
        hoverCoordinator.activeTrigger
    }

    public func simulateTaskHoverForTesting(_ hovered: Bool, immediate: Bool = true) {
        guard hoverMenusEnabled || !hovered else { return }
        hoverCoordinator.handleTriggerHoverChanged(
            trigger: .tasks,
            anchor: taskButton,
            alignment: .trailing,
            isHovered: hovered,
            customOpenDelay: Self.taskHoverOpenDelay,
            immediateForTesting: immediate
        ) { [weak self] in
            self?.makeTasksHoverMenuController()
        }
    }

    public func clickTaskButtonForTesting() {
        openTasks()
    }

    public func clickStatusActionForTesting() {
        triggerStatusAction()
    }

    public func rightClickTaskButtonForTesting() {
        taskButton.onRightClick?(NSEvent())
    }

    public func hoverMenuItemsForTesting() -> [HoverMenuActionItem] {
        (hoverCoordinator.activeContentControllerForTesting as? HoverActionMenuController)?.menuItemsForTesting ?? []
    }

    public func simulateNonHoverButtonHoverForTesting(_ id: String) {
        switch id {
        case "aiInbox": aiInboxBtn.onHoverChanged?(true)
        case "aiDedupe": aiDedupeBtn.onHoverChanged?(true)
        case "aiTimeline": aiTimelineBtn.onHoverChanged?(true)
        default: break
        }
    }
}
