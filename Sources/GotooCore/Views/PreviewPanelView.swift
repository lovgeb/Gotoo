import AppKit
import GotooAI

public enum PreviewRemoteDownloadState: Equatable, Sendable {
    case idle
    case downloading(progress: Double?)
    case failed(message: String)
}

/// 右侧预览与检查器面板（QuickLook + 文本/代码内联预览 + 图像尺寸/POSIX权限 + Finder 标签 + 异步文件夹大小 + 多选摘要）。
@MainActor
public final class PreviewPanelView: NSView {

    public var onCalculateHash: ((FileEntry) -> Void)?
    public var onCalculateHashes: (([FileEntry]) -> Void)?
    public var onSetTag: (([FileEntry], String?) -> Void)?
    public var onCommitTags: (([FileEntry], [String], [String]) -> Void)?
    public var onBatchRename: (([FileEntry]) -> Void)?
    public var onCompress: (([FileEntry]) -> Void)?
    public var onFindSimilar: ((FileEntry) -> Void)?
    public var onDownloadForPreview: ((FileEntry) -> Void)?
    public var onCalculateRemoteDirectorySize: ((FileEntry) async -> Result<NetworkService.RemoteDirectorySizeResult, FileOpError>)?
    public var onOpenMarkdownEditor: ((URL) -> Void)?
    public var onShare: (([FileEntry], NSView) -> Void)?
    public var onQuickActions: (([FileEntry], NSView) -> Void)?
    public var onNavigateToURL: ((URL) -> Void)?
    public var onShowInfo: (([FileEntry]) -> Void)?
    public var onSelectInsightURLs: ((Set<URL>) -> Void)?
    public var onTidyFolder: ((URL, DownloadsTidyOptions) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    /// Optional provider resolving already-cached local preview URLs (e.g. `RemotePreviewCache`).
    public var materializedLocalURLProvider: ((FileEntry) -> URL?)? {
        didSet {
            previewSurface.materializedLocalURLProvider = materializedLocalURLProvider
        }
    }

    private struct LoadedPreviewState: Equatable {
        let entries: [FileEntry]
        let materializedURL: URL?
        let folderContext: FolderInsightsContext?

        static func == (lhs: LoadedPreviewState, rhs: LoadedPreviewState) -> Bool {
            lhs.materializedURL == rhs.materializedURL
                && lhs.folderContext == rhs.folderContext
                && FileEntry.listContentEquals(lhs.entries, rhs.entries)
        }
    }

    public private(set) var isPanelActive: Bool = true
    private var currentEntries: [FileEntry] = []
    private var currentFolderContext: FolderInsightsContext?
    private var lastLoadedState: LoadedPreviewState?
    private var pendingEntries: [FileEntry]?
    private var pendingFolderContext: FolderInsightsContext?
    private var pendingForce: Bool = false
    private var sizeToken = UUID()
    private var folderInsightsToken = UUID()
    nonisolated(unsafe) private var sizeCancellationToken: CancellationToken?
    nonisolated(unsafe) private var sizeTask: Task<Void, Never>?
    nonisolated(unsafe) private var remoteSizeTask: Task<Void, Never>?
    nonisolated(unsafe) private var folderInsightsTask: Task<Void, Never>?
    private var isCalculatingRemoteSize = false
    private var remoteDownloadStates: [String: PreviewRemoteDownloadState] = [:]

    private let panelCard = FramedPanelCardView(frame: .zero)
    private var cardContainer: NSView { panelCard.contentContainer }
    private let headerIcon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: GotooL10n.text("preview.title.inspector", defaultValue: "Inspector"))
    private let subtitleLabel = NSTextField(labelWithString: GotooL10n.text("preview.empty.noSelection", defaultValue: "No Selection"))
    private let quickLookContainer = BackgroundView(frame: .zero)
    private let previewSurface = InlineQuickLookSurface(frame: .zero)
    private let folderTreeView = FolderTreePreviewView(frame: .zero)
    private let folderInsightsView = FolderInsightsView(frame: .zero)
    private let emptyPreviewBox = NSView(frame: .zero)
    private let emptyPreviewIcon = NSImageView()
    private let emptyPreviewLabel = NSTextField(labelWithString: GotooL10n.text("preview.empty.selectToPreview", defaultValue: "Select an item to preview"))
    private let lazyPreviewBox = NSView(frame: .zero)
    private let lazyPreviewScrollView = GotooScrollView(frame: .zero)
    private let lazyPreviewDocView = FlippedView(frame: .zero)
    private let lazyPreviewStack = NSStackView()
    private let lazyActionContainer = NSStackView()
    private let lazyCloudIcon = NSImageView()
    private let lazyProgressSpinner = NSProgressIndicator(frame: .zero)
    private let lazyStatusLabel = NSTextField(wrappingLabelWithString: "")
    private static var idleDownloadTitle: String {
        GotooL10n.text("preview.download.button.idle", defaultValue: "Download & Preview (≤ 8 MB)")
    }
    private static var idleDownloadTooltip: String {
        GotooL10n.text("preview.download.tooltip.idle", defaultValue: "Download cloud file and preview in Inspector (≤ 8 MB)")
    }
    private static var idleDownloadStatus: String {
        GotooL10n.text("preview.download.status.idle", defaultValue: "Not downloaded locally to save bandwidth and storage")
    }

    private let downloadPreviewBtn = GotooPillButton(title: PreviewPanelView.idleDownloadTitle, symbol: "icloud.and.arrow.down", style: .accent)
    private let calculateRemoteSizeBtn = GotooPillButton(
        title: GotooL10n.text("preview.remoteSize.calculate", defaultValue: "Calculate Size"),
        symbol: "arrow.clockwise",
        style: .accent
    )
    private let openWebLinkBtn = GotooPillButton(
        title: GotooL10n.text("preview.webLink.openInBrowser", defaultValue: "Open in Browser"),
        symbol: "safari",
        style: .accent
    )

    // 内联 Markdown 预览卡（普通文本片段与 Quick Look 由 previewSurface 承载）
    private let codeCard = BackgroundView(frame: .zero)
    private let codeHeaderRow = NSView(frame: .zero)
    private let codeHeaderLabel = NSTextField(labelWithString: "")
    private let markdownHeaderControls = NSStackView()
    private let markdownSourceToggleBtn = GotooPillButton(
        title: GotooL10n.text("markdown.inspector.action.source", defaultValue: "Source"),
        symbol: "chevron.left.forwardslash.chevron.right",
        style: .neutral,
        tooltip: GotooL10n.text("markdown.inspector.tooltip.source", defaultValue: "Toggle Markdown Source"),
        isToggleable: true
    )
    private let markdownOutlineBtn = GotooPillButton(
        title: GotooL10n.text("markdown.inspector.action.outline", defaultValue: "Outline"),
        symbol: "list.bullet.indent",
        style: .neutral,
        tooltip: GotooL10n.text("markdown.inspector.tooltip.outline", defaultValue: "Jump to Heading")
    )
    private let markdownEditBtn = GotooPillButton(
        title: GotooL10n.text("markdown.inspector.action.edit", defaultValue: "Edit"),
        symbol: "square.and.pencil",
        style: .accent,
        tooltip: GotooL10n.text("markdown.inspector.tooltip.openEditor", defaultValue: "Open in Markdown Editor")
    )
    private let codeScroll = GotooScrollView(frame: .zero)
    private let codeBottomFade = BottomFadeScrimView(frame: .zero)
    private let codeDocView = FlippedView(frame: .zero)
    private let codeLabel = NSTextField(wrappingLabelWithString: "")
    private let markdownTextView = NSTextView(frame: .zero)
    private let markdownLinkDelegate = MarkdownPreviewLinkDelegate()
    private var markdownOutlinePopover: NSPopover?
    private var activeMarkdownDocument: MarkdownLoadedDocument?
    private var activeMarkdownHeadings: [MarkdownHeadingItem] = []
    private var isShowingMarkdownSource: Bool = false
    private let metaCard = BackgroundView(frame: .zero)
    private let metaDivider = HairlineView(frame: .zero)
    private let actionDivider = HairlineView(frame: .zero)
    private let metaStack = FullWidthStackView(frame: .zero)
    private let kindRow = MetaRowView(key: GotooL10n.text("preview.meta.kind", defaultValue: "Kind"))
    private let tagsRow = MetaRowView(key: GotooL10n.text("preview.meta.tags", defaultValue: "Tags"))
    private let sizeRow = MetaRowView(key: GotooL10n.text("preview.meta.size", defaultValue: "Size"))
    private let availabilityRow = MetaRowView(key: GotooL10n.text("preview.meta.availability", defaultValue: "Availability"))
    private let sizeOnDiskRow = MetaRowView(key: GotooL10n.text("preview.meta.sizeOnDisk", defaultValue: "Size on Disk"))
    private let dimsRow = MetaRowView(key: GotooL10n.text("preview.meta.dimensions", defaultValue: "Dimensions"))
    private let cameraRow = MetaRowView(key: GotooL10n.text("preview.meta.camera", defaultValue: "Camera"))
    private let lensRow = MetaRowView(key: GotooL10n.text("preview.meta.lens", defaultValue: "Lens"))
    private let colorProfileRow = MetaRowView(key: GotooL10n.text("preview.meta.colorProfile", defaultValue: "Color Profile"))
    private let capturedRow = MetaRowView(key: GotooL10n.text("preview.meta.captured", defaultValue: "Taken"))
    private let pdfPagesRow = MetaRowView(key: GotooL10n.text("preview.meta.pdfPages", defaultValue: "Pages"))
    private let pdfTitleRow = MetaRowView(key: GotooL10n.text("preview.meta.pdfTitle", defaultValue: "Title"))
    private let pdfAuthorRow = MetaRowView(key: GotooL10n.text("preview.meta.pdfAuthor", defaultValue: "Author"))
    private let pdfCreatorRow = MetaRowView(key: GotooL10n.text("preview.meta.pdfCreator", defaultValue: "Creator"))
    private let videoDurationRow = MetaRowView(key: GotooL10n.text("preview.meta.videoDuration", defaultValue: "Duration"))
    private let videoResolutionRow = MetaRowView(key: GotooL10n.text("preview.meta.videoResolution", defaultValue: "Resolution"))
    private let videoFrameRateRow = MetaRowView(key: GotooL10n.text("preview.meta.videoFrameRate", defaultValue: "Frame Rate"))
    private let textStatsRow = MetaRowView(key: GotooL10n.text("preview.meta.textStatsLabel", defaultValue: "Content"))
    private let appVersionRow = MetaRowView(key: GotooL10n.text("preview.meta.appVersion", defaultValue: "Version"))
    private let whereFromRow = MetaRowView(key: GotooL10n.text("preview.meta.whereFrom", defaultValue: "Where from"))
    private let quarantineRow = MetaRowView(
        key: GotooL10n.text("preview.meta.quarantine", defaultValue: "Quarantine"),
        emphasizeWarning: true
    )
    private let xattrCountRow = MetaRowView(key: GotooL10n.text("preview.meta.xattrs", defaultValue: "Xattrs"))
    private let permRow = MetaRowView(key: GotooL10n.text("preview.meta.permissions", defaultValue: "Permissions"))
    private let modifiedRow = MetaRowView(key: GotooL10n.text("preview.meta.modified", defaultValue: "Modified"))
    private let createdRow = MetaRowView(key: GotooL10n.text("preview.meta.created", defaultValue: "Created"))
    private let pathRow = MetaRowView(key: GotooL10n.text("preview.meta.path", defaultValue: "Path"))

    private let tagBar = NSStackView()
    private var dotButtons: [(button: GotooHoverButton, name: String, color: NSColor)] = []
    private let clearTagBtn = GotooPillButton(
        title: GotooL10n.text("preview.tags.clear", defaultValue: "Clear"),
        style: .neutral,
        tooltip: GotooL10n.text("preview.tags.clearTooltip", defaultValue: "Clear Tags")
    )
    private let tagTokenField = FinderTagTokenField(frame: .zero)
    private var previousCommonTags: [String] = []
    private let actionBar = NSStackView()
    private let shareBtn = GotooPillButton(
        title: GotooL10n.text("inspector.action.share", defaultValue: "Share"),
        symbol: "square.and.arrow.up",
        style: .neutral,
        tooltip: GotooL10n.text("inspector.action.shareTooltip", defaultValue: "Share selected items")
    )
    private let quickActionsBtn = GotooPillButton(
        title: GotooL10n.text("inspector.action.quickActions", defaultValue: "Quick Actions"),
        symbol: "wand.and.stars",
        style: .neutral,
        tooltip: GotooL10n.text("inspector.action.quickActionsTooltip", defaultValue: "Run Quick Actions")
    )
    private let hashBtn = GotooPillButton(
        title: GotooL10n.text("inspector.action.hash", defaultValue: "Hash"),
        symbol: "number",
        style: .neutral,
        tooltip: GotooL10n.text("inspector.action.hashInitialTooltip", defaultValue: "Hash (⌥⌘H)")
    )
    private let hexBtn = GotooPillButton(
        title: GotooL10n.text("hex.action.hex", defaultValue: "Hex"),
        symbol: "number.square",
        style: .neutral,
        tooltip: GotooL10n.text("hex.inspector.tooltip.toggle", defaultValue: "Toggle Hex View"),
        isToggleable: true
    )
    private let similarBtn = GotooPillButton(
        title: GotooL10n.text("inspector.action.findSimilar", defaultValue: "Find Similar"),
        symbol: "sparkles",
        style: .neutral,
        tooltip: GotooL10n.text("inspector.action.findSimilarTooltip", defaultValue: "Find Similar Files")
    )
    private var isHexModeEnabled = false
    private var actionBarHeightConstraints: [NSLayoutConstraint] = []
    private var headerIconTopConstraint: NSLayoutConstraint?
    private var headerIconWidthConstraint: NSLayoutConstraint?
    private var headerIconHeightConstraint: NSLayoutConstraint?
    private var titleLabelTopConstraint: NSLayoutConstraint?
    private var subtitleTopConstraint: NSLayoutConstraint?
    private var metaStackTopConstraint: NSLayoutConstraint?
    private var metaStackBottomConstraint: NSLayoutConstraint?
    private var verticalLayoutConstraints: [NSLayoutConstraint] = []
    private var lastVerticalSignature: VerticalLayoutSignature?
    private var headerWantedVisible = false
    private var dataVisibleMetaRowIDs: Set<ObjectIdentifier> = []
    private var isCompactInspector = false
    private var suppressVisualPreviewForGallery = false
    private var windowTypographyTier: TypographyTier = .standard
    private var isBottomPanelVisible: Bool = false
    private var inspectorTypographyTier: TypographyTier = .standard

    private struct VerticalLayoutSignature: Equatable {
        let showHeader: Bool
        let showPreview: Bool
        let showMetaCard: Bool
        let showTagBar: Bool
        let showCustomTagField: Bool
        let showActionBar: Bool
        let edgePad: CGFloat
        let gap: CGFloat
        let metaPadV: CGFloat
        let metaRowSpacing: CGFloat
        let minPreviewH: CGFloat
        let visibleRowMask: Int
        let typographyTier: TypographyTier
        let isEmptySelection: Bool
        let suppressPreviewForGallery: Bool
    }

    public var isCompactInspectorMode: Bool { isCompactInspector }

    public var tagButtonStatesForTesting: [(name: String, symbolName: String, title: String, accessibilityLabel: String?)] {
        dotButtons.map { pair in
            (
                name: pair.name,
                symbolName: FileService.finderTagSymbolName(for: pair.name),
                title: pair.button.attributedTitle.string,
                accessibilityLabel: pair.button.accessibilityLabel()
            )
        }
    }
    public var tagSelectionStatesForTesting: [String: FileService.FinderTagSelectionState] {
        var result: [String: FileService.FinderTagSelectionState] = [:]
        for pair in dotButtons {
            result[pair.name] = pair.button.tagSelectionState
        }
        return result
    }
    public var isCustomTagFieldVisibleForTesting: Bool { !tagTokenField.isHidden }
    public var activeTypographyTier: TypographyTier { inspectorTypographyTier }
    public var titleFontSize: CGFloat { titleLabel.font?.pointSize ?? 0 }
    public var subtitleFontSize: CGFloat { subtitleLabel.font?.pointSize ?? 0 }
    public var codeFontSize: CGFloat { previewSurface.codeFontSize }
    public var metaFontSize: CGFloat { kindRow.valueFontSize }
    public var headerIconDimension: CGFloat { headerIconWidthConstraint?.constant ?? headerIcon.bounds.width }
    public var isHeaderVisible: Bool { !headerIcon.isHidden && !titleLabel.isHidden && !subtitleLabel.isHidden }
    public var isPreviewSectionVisible: Bool { !quickLookContainer.isHidden }
    public var isMetaCardVisible: Bool { !metaCard.isHidden }
    public var isTagBarVisible: Bool { !tagBar.isHidden }
    public var isActionBarVisible: Bool { !actionBar.isHidden }
    public var visibleMetaRowCount: Int { prioritizedMetaRows.filter { !$0.isHidden }.count }
    public var visibleMetaRowFramesInCard: [NSRect] {
        guard !metaCard.isHidden else { return [] }
        return prioritizedMetaRows.compactMap { row in
            guard !row.isHidden else { return nil }
            return row.convert(row.bounds, to: cardContainer)
        }
    }
    public var visibleSectionFramesInCard: [NSRect] {
        var frames: [NSRect] = []
        if isHeaderVisible {
            frames.append(headerIcon.frame.union(titleLabel.frame).union(subtitleLabel.frame))
        }
        if !quickLookContainer.isHidden { frames.append(quickLookContainer.frame) }
        if !metaCard.isHidden { frames.append(metaCard.frame) }
        if !tagBar.isHidden { frames.append(tagBar.frame) }
        if !tagTokenField.isHidden { frames.append(tagTokenField.frame) }
        if !actionBar.isHidden { frames.append(actionBar.frame) }
        return frames
    }
    public var isActionBarCompactIconOnly: Bool {
        shareBtn.compactIconOnly
            && quickActionsBtn.compactIconOnly
            && hashBtn.compactIconOnly
            && hexBtn.compactIconOnly
            && similarBtn.compactIconOnly
    }
    public var isHexModeActiveForTesting: Bool { isHexModeEnabled }
    internal var inlineQuickLookSurfaceForTesting: InlineQuickLookSurface { previewSurface }
    internal var shareButtonForTesting: GotooPillButton { shareBtn }
    internal var quickActionsButtonForTesting: GotooPillButton { quickActionsBtn }
    internal var hashButtonForTesting: GotooPillButton { hashBtn }
    internal var hexButtonForTesting: GotooPillButton { hexBtn }
    internal var similarButtonForTesting: GotooPillButton { similarBtn }
    public var isDownloadButtonCompactIconOnlyForTesting: Bool { downloadPreviewBtn.compactIconOnly }
    public var isCalculateRemoteSizeButtonCompactIconOnlyForTesting: Bool { calculateRemoteSizeBtn.compactIconOnly }
    public var isCalculateRemoteSizeButtonVisibleForTesting: Bool { !lazyPreviewBox.isHidden && !calculateRemoteSizeBtn.isHidden }
    public var isCalculatingRemoteSizeForTesting: Bool { isCalculatingRemoteSize }
    internal var calculateRemoteSizeButtonForTesting: GotooPillButton { calculateRemoteSizeBtn }
    internal var downloadPreviewButtonForTesting: GotooPillButton { downloadPreviewBtn }
    internal var openWebLinkButtonForTesting: GotooPillButton { openWebLinkBtn }
    internal var lazyPreviewBoxForTesting: NSView { lazyPreviewBox }
    internal var lazyPreviewScrollViewForTesting: NSScrollView { lazyPreviewScrollView }
    internal var lazyPreviewDocumentViewForTesting: NSView { lazyPreviewDocView }
    internal var lazyPreviewStackForTesting: NSStackView { lazyPreviewStack }
    internal var lazyStatusLabelForTesting: NSTextField { lazyStatusLabel }
    internal var lazyProgressSpinnerForTesting: NSProgressIndicator { lazyProgressSpinner }
    internal var sizeRowTextForTesting: String { sizeRow.valueText }
    internal var pathRowTextForTesting: String { pathRow.valueText }
    internal var lazyStatusTextForTesting: String { lazyStatusLabel.stringValue }
    internal private(set) var remoteDownloadStateUpdateCountForTesting: Int = 0
    internal func resetRemoteDownloadStateUpdateCountForTesting() {
        remoteDownloadStateUpdateCountForTesting = 0
    }
    public func remoteDownloadState(for entryID: String) -> PreviewRemoteDownloadState {
        remoteDownloadStates[entryID] ?? .idle
    }
    public func setRemoteDownloadState(_ state: PreviewRemoteDownloadState, for entryID: String) {
        remoteDownloadStateUpdateCountForTesting += 1
        let previous = remoteDownloadStates[entryID] ?? .idle
        if state == .idle {
            remoteDownloadStates.removeValue(forKey: entryID)
        } else {
            remoteDownloadStates[entryID] = state
        }
        guard previous != state else { return }
        if currentEntries.count == 1,
            currentEntries[0].id == entryID,
            !lazyPreviewBox.isHidden,
            !downloadPreviewBtn.isHidden
        {
            applyLazyDownloadUIState(for: currentEntries[0])
            syncLazyPreviewDocumentSize()
        }
    }
    public func clearRemoteDownloadState(for entryID: String) {
        setRemoteDownloadState(.idle, for: entryID)
    }
    public func triggerDownloadForPreviewForTesting() { actDownloadForPreview() }
    public func triggerCalculateRemoteSizeForTesting() { actCalculateRemoteSize() }
    public func waitForRemoteSizeTaskForTesting() async { await remoteSizeTask?.value }
    public var isClearTagButtonCompactIconOnlyForTesting: Bool { clearTagBtn.compactIconOnly }
    public var isMarkdownPreviewActiveForTesting: Bool { activeMarkdownDocument != nil && !codeCard.isHidden }
    public var isMarkdownSourceModeForTesting: Bool { isShowingMarkdownSource }
    public var markdownHeadingCountForTesting: Int { activeMarkdownHeadings.count }
    public var isMarkdownControlsCompactIconOnlyForTesting: Bool {
        markdownSourceToggleBtn.compactIconOnly
            && markdownOutlineBtn.compactIconOnly
            && markdownEditBtn.compactIconOnly
    }
    public var markdownControlFramesInCardForTesting: [NSRect] {
        [markdownSourceToggleBtn, markdownOutlineBtn, markdownEditBtn].map {
            $0.convert($0.bounds, to: codeCard)
        }
    }
    public var markdownDisplayedStringForTesting: String { markdownTextView.string }
    internal var markdownTextViewForTesting: NSTextView { markdownTextView }
    internal var markdownLinkDelegateForTesting: MarkdownPreviewLinkDelegate { markdownLinkDelegate }
    public func toggleMarkdownSourceForTesting() { actToggleMarkdownSource() }
    public func jumpToMarkdownHeadingForTesting(at index: Int) { jumpToMarkdownHeading(at: index) }
    public var tagBarFittingMaxX: CGFloat { tagBar.frame.maxX }
    internal var tagDotFramesForTesting: [NSRect] { dotButtons.map { $0.button.frame } }
    internal private(set) var backgroundTaskSpawnCountForTesting: Int = 0
    internal private(set) var directoryScanCountForTesting: Int = 0
    internal private(set) var backgroundTaskCancelCountForTesting: Int = 0
    internal private(set) var setEntriesLoadCountForTesting: Int = 0
    internal private(set) var folderInsightsTaskSpawnCountForTesting: Int = 0
    internal private(set) var folderInsightsTaskCancelCountForTesting: Int = 0
    internal var isFolderInsightsVisibleForTesting: Bool { !folderInsightsView.isHidden }
    internal var isEmptyPreviewBoxVisibleForTesting: Bool { !emptyPreviewBox.isHidden }
    internal var folderInsightsViewForTesting: FolderInsightsView { folderInsightsView }
    internal var isPanelActiveForTesting: Bool { isPanelActive }
    internal var titleTextForTesting: String { titleLabel.stringValue }
    internal var tagsTextForTesting: String { tagsRow.valueText }
    public var cardContainerWidth: CGFloat { panelCard.cardContainerBounds.width }
    public var innerRimFrame: NSRect { panelCard.innerRimFrame }
    public var cardContainerBounds: NSRect { panelCard.cardContainerBounds }

    internal func resetPerformanceCountersForTesting() {
        backgroundTaskSpawnCountForTesting = 0
        directoryScanCountForTesting = 0
        backgroundTaskCancelCountForTesting = 0
        setEntriesLoadCountForTesting = 0
        folderInsightsTaskSpawnCountForTesting = 0
        folderInsightsTaskCancelCountForTesting = 0
    }

    private var richMetaRows: [MetaRowView] {
        [
            cameraRow,
            lensRow,
            colorProfileRow,
            capturedRow,
            pdfPagesRow,
            pdfTitleRow,
            pdfAuthorRow,
            pdfCreatorRow,
            videoDurationRow,
            videoResolutionRow,
            videoFrameRateRow,
            textStatsRow,
            appVersionRow,
            whereFromRow,
            quarantineRow,
            xattrCountRow,
        ]
    }

    private var prioritizedMetaRows: [MetaRowView] {
        [
            kindRow,
            sizeRow,
            modifiedRow,
            availabilityRow,
            dimsRow,
            cameraRow,
            lensRow,
            colorProfileRow,
            capturedRow,
            pdfPagesRow,
            pdfTitleRow,
            pdfAuthorRow,
            pdfCreatorRow,
            videoDurationRow,
            videoResolutionRow,
            videoFrameRateRow,
            textStatsRow,
            appVersionRow,
            whereFromRow,
            quarantineRow,
            xattrCountRow,
            pathRow,
            tagsRow,
            createdRow,
            sizeOnDiskRow,
            permRow,
        ]
    }

    internal var folderTreeViewForTesting: FolderTreePreviewView { folderTreeView }
    internal var isFolderTreeVisibleForTesting: Bool { !folderTreeView.isHidden }
    internal var isLazyPreviewVisibleForTesting: Bool { !lazyPreviewBox.isHidden }
    internal var quarantineRowTextForTesting: String {
        dataVisibleMetaRowIDs.contains(ObjectIdentifier(quarantineRow)) ? quarantineRow.valueText : ""
    }
    internal var xattrCountRowTextForTesting: String {
        dataVisibleMetaRowIDs.contains(ObjectIdentifier(xattrCountRow)) ? xattrCountRow.valueText : ""
    }
    public func triggerOpenInfoFromXattrForTesting() { actOpenInfoForExtendedAttributes() }
    internal var richMetaValuesForTesting: [String: String] {
        let pairs: [(String, MetaRowView)] = [
            ("dims", dimsRow),
            ("camera", cameraRow),
            ("lens", lensRow),
            ("colorProfile", colorProfileRow),
            ("captured", capturedRow),
            ("pdfPages", pdfPagesRow),
            ("pdfTitle", pdfTitleRow),
            ("pdfAuthor", pdfAuthorRow),
            ("pdfCreator", pdfCreatorRow),
            ("videoDuration", videoDurationRow),
            ("videoResolution", videoResolutionRow),
            ("videoFrameRate", videoFrameRateRow),
            ("textStats", textStatsRow),
            ("appVersion", appVersionRow),
            ("whereFrom", whereFromRow),
            ("quarantine", quarantineRow),
            ("xattrCount", xattrCountRow),
        ]
        var out: [String: String] = [:]
        for (key, row) in pairs where dataVisibleMetaRowIDs.contains(ObjectIdentifier(row)) {
            out[key] = row.valueText
        }
        return out
    }

    /// 无头截图模式禁用 QLPreviewView 渲染避免系统沙盒/WindowServer 挂起，改用高分缩略图与文本代码预览。
    public var disableLiveQuickLookView: Bool = false {
        didSet {
            previewSurface.disableLiveQuickLookView = disableLiveQuickLookView
            onDisableLiveQuickLookViewChanged?(disableLiveQuickLookView)
        }
    }
    internal var onDisableLiveQuickLookViewChanged: ((Bool) -> Void)?
    internal var previewSurfaceForTesting: InlineQuickLookSurface { previewSurface }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
        sizeCancellationToken?.cancel()
        sizeTask?.cancel()
        remoteSizeTask?.cancel()
        folderInsightsTask?.cancel()
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = false

        panelCard.cornerRadius = DesignTokens.paneCornerRadius
        panelCard.translatesAutoresizingMaskIntoConstraints = false
        addSubview(panelCard)

        headerIcon.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.font = DesignTokens.fontTitle(14)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.font = DesignTokens.fontSmall(11)
        subtitleLabel.lineBreakMode = .byTruncatingTail

        quickLookContainer.cornerRadius = DesignTokens.radiusPanel
        quickLookContainer.borderWidth = 0

        previewSurface.prefersHighResolutionThumbnailSize = 180
        previewSurface.showsCodeHeader = true
        previewSurface.autoLoadTextSnippet = false
        previewSurface.codeFont = DesignTokens.fontMonospace(10.5)
        previewSurface.codeHeaderFont = DesignTokens.fontMicro(10)
        previewSurface.translatesAutoresizingMaskIntoConstraints = false
        quickLookContainer.addSubview(previewSurface)

        folderTreeView.isHidden = true
        folderTreeView.translatesAutoresizingMaskIntoConstraints = false
        folderTreeView.onSelectURL = { [weak self] url in
            self?.onNavigateToURL?(url)
        }
        quickLookContainer.addSubview(folderTreeView)

        folderInsightsView.isHidden = true
        folderInsightsView.translatesAutoresizingMaskIntoConstraints = false
        folderInsightsView.onSelectURLs = { [weak self] urls in
            self?.onSelectInsightURLs?(urls)
        }
        folderInsightsView.onTidyFolder = { [weak self] url, options in
            self?.onTidyFolder?(url, options)
        }
        quickLookContainer.addSubview(folderInsightsView)

        emptyPreviewBox.translatesAutoresizingMaskIntoConstraints = false
        emptyPreviewIcon.image = NSImage(
            systemSymbolName: "doc.text.magnifyingglass",
            accessibilityDescription: GotooL10n.text("preview.empty.noSelection", defaultValue: "No Selection")
        )
        emptyPreviewIcon.imageScaling = .scaleProportionallyUpOrDown
        emptyPreviewIcon.translatesAutoresizingMaskIntoConstraints = false
        emptyPreviewLabel.alignment = .center
        emptyPreviewLabel.font = DesignTokens.fontSmall(11.5)
        emptyPreviewLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyPreviewBox.addSubview(emptyPreviewIcon)
        emptyPreviewBox.addSubview(emptyPreviewLabel)
        quickLookContainer.addSubview(emptyPreviewBox)

        lazyPreviewBox.isHidden = true
        lazyPreviewBox.translatesAutoresizingMaskIntoConstraints = false

        lazyPreviewScrollView.documentView = lazyPreviewDocView
        lazyPreviewScrollView.hasVerticalScroller = true
        lazyPreviewScrollView.hasHorizontalScroller = false
        lazyPreviewScrollView.drawsBackground = false
        lazyPreviewScrollView.borderType = .noBorder
        lazyPreviewScrollView.automaticallyAdjustsContentInsets = false
        lazyPreviewScrollView.translatesAutoresizingMaskIntoConstraints = false

        lazyPreviewStack.orientation = .vertical
        lazyPreviewStack.alignment = .centerX
        lazyPreviewStack.spacing = 8
        lazyPreviewStack.detachesHiddenViews = true
        lazyPreviewStack.translatesAutoresizingMaskIntoConstraints = false

        lazyActionContainer.orientation = .vertical
        lazyActionContainer.alignment = .centerX
        lazyActionContainer.spacing = 0
        lazyActionContainer.detachesHiddenViews = true
        lazyActionContainer.translatesAutoresizingMaskIntoConstraints = false

        lazyCloudIcon.image = NSImage(
            systemSymbolName: "icloud.and.arrow.down",
            accessibilityDescription: GotooL10n.text("preview.cloud.fileA11y", defaultValue: "Cloud file")
        )
        lazyCloudIcon.imageScaling = .scaleProportionallyUpOrDown
        lazyCloudIcon.translatesAutoresizingMaskIntoConstraints = false
        lazyCloudIcon.setContentHuggingPriority(.required, for: .vertical)
        lazyCloudIcon.setContentCompressionResistancePriority(.required, for: .vertical)

        lazyProgressSpinner.style = .spinning
        lazyProgressSpinner.controlSize = .small
        lazyProgressSpinner.isIndeterminate = true
        lazyProgressSpinner.isDisplayedWhenStopped = false
        lazyProgressSpinner.isHidden = true
        lazyProgressSpinner.translatesAutoresizingMaskIntoConstraints = false
        lazyProgressSpinner.setContentHuggingPriority(.required, for: .vertical)
        lazyProgressSpinner.setContentCompressionResistancePriority(.required, for: .vertical)

        lazyStatusLabel.alignment = .center
        lazyStatusLabel.font = DesignTokens.fontSmall(11.5)
        lazyStatusLabel.lineBreakMode = .byWordWrapping
        lazyStatusLabel.maximumNumberOfLines = 0
        lazyStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        lazyStatusLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        downloadPreviewBtn.font = DesignTokens.fontSmall(11.5)
        downloadPreviewBtn.cornerRadius = DesignTokens.radiusControl
        downloadPreviewBtn.horizontalPadding = 12
        downloadPreviewBtn.verticalPadding = 5
        downloadPreviewBtn.toolTip = Self.idleDownloadTooltip
        downloadPreviewBtn.target = self
        downloadPreviewBtn.action = #selector(actDownloadForPreview)
        downloadPreviewBtn.translatesAutoresizingMaskIntoConstraints = false

        calculateRemoteSizeBtn.font = DesignTokens.fontSmall(11.5)
        calculateRemoteSizeBtn.cornerRadius = DesignTokens.radiusControl
        calculateRemoteSizeBtn.horizontalPadding = 12
        calculateRemoteSizeBtn.verticalPadding = 5
        calculateRemoteSizeBtn.toolTip = GotooL10n.text("preview.remoteSize.tooltip", defaultValue: "Calculate remote folder size")
        calculateRemoteSizeBtn.target = self
        calculateRemoteSizeBtn.action = #selector(actCalculateRemoteSize)
        calculateRemoteSizeBtn.isHidden = true
        calculateRemoteSizeBtn.translatesAutoresizingMaskIntoConstraints = false

        openWebLinkBtn.font = DesignTokens.fontSmall(11.5)
        openWebLinkBtn.cornerRadius = DesignTokens.radiusControl
        openWebLinkBtn.horizontalPadding = 12
        openWebLinkBtn.verticalPadding = 5
        openWebLinkBtn.toolTip = GotooL10n.text("preview.webLink.openInBrowser", defaultValue: "Open in Browser")
        openWebLinkBtn.target = self
        openWebLinkBtn.action = #selector(actOpenWebLink)
        openWebLinkBtn.isHidden = true
        openWebLinkBtn.translatesAutoresizingMaskIntoConstraints = false

        lazyActionContainer.addArrangedSubview(downloadPreviewBtn)
        lazyActionContainer.addArrangedSubview(calculateRemoteSizeBtn)
        lazyActionContainer.addArrangedSubview(openWebLinkBtn)

        lazyPreviewStack.addArrangedSubview(lazyCloudIcon)
        lazyPreviewStack.addArrangedSubview(lazyProgressSpinner)
        lazyPreviewStack.addArrangedSubview(lazyStatusLabel)
        lazyPreviewStack.addArrangedSubview(lazyActionContainer)
        lazyPreviewStack.setCustomSpacing(10, after: lazyStatusLabel)

        lazyPreviewDocView.addSubview(lazyPreviewStack)
        lazyPreviewBox.addSubview(lazyPreviewScrollView)
        quickLookContainer.addSubview(lazyPreviewBox)

        codeCard.cornerRadius = DesignTokens.radiusPanel
        codeCard.borderWidth = 0
        codeCard.isHidden = true
        codeCard.translatesAutoresizingMaskIntoConstraints = false

        codeHeaderRow.translatesAutoresizingMaskIntoConstraints = false
        codeHeaderLabel.font = DesignTokens.fontMicro(10)
        codeHeaderLabel.lineBreakMode = .byTruncatingTail
        codeHeaderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        codeHeaderLabel.translatesAutoresizingMaskIntoConstraints = false

        markdownHeaderControls.orientation = .horizontal
        markdownHeaderControls.alignment = .centerY
        markdownHeaderControls.spacing = 4
        markdownHeaderControls.isHidden = true
        markdownHeaderControls.setContentHuggingPriority(.required, for: .horizontal)
        markdownHeaderControls.setContentCompressionResistancePriority(.required, for: .horizontal)
        markdownHeaderControls.translatesAutoresizingMaskIntoConstraints = false

        markdownSourceToggleBtn.font = DesignTokens.fontMicro(10.5)
        markdownSourceToggleBtn.symbolPointSize = 10.5
        markdownSourceToggleBtn.horizontalPadding = 6
        markdownSourceToggleBtn.verticalPadding = 2
        markdownSourceToggleBtn.target = self
        markdownSourceToggleBtn.action = #selector(actToggleMarkdownSource)

        markdownOutlineBtn.font = DesignTokens.fontMicro(10.5)
        markdownOutlineBtn.symbolPointSize = 10.5
        markdownOutlineBtn.horizontalPadding = 6
        markdownOutlineBtn.verticalPadding = 2
        markdownOutlineBtn.target = self
        markdownOutlineBtn.action = #selector(actShowMarkdownOutline)

        markdownEditBtn.font = DesignTokens.fontMicro(10.5)
        markdownEditBtn.symbolPointSize = 10.5
        markdownEditBtn.horizontalPadding = 6
        markdownEditBtn.verticalPadding = 2
        markdownEditBtn.target = self
        markdownEditBtn.action = #selector(actOpenMarkdownEditor)

        for btn in [markdownSourceToggleBtn, markdownOutlineBtn, markdownEditBtn] {
            btn.setContentHuggingPriority(.required, for: .horizontal)
            btn.setContentCompressionResistancePriority(.required, for: .horizontal)
            btn.heightAnchor.constraint(equalToConstant: DesignTokens.minPointerTarget).isActive = true
            markdownHeaderControls.addArrangedSubview(btn)
        }

        codeHeaderRow.addSubview(codeHeaderLabel)
        codeHeaderRow.addSubview(markdownHeaderControls)

        codeLabel.isEditable = false
        codeLabel.isSelectable = true
        codeLabel.font = DesignTokens.fontMonospace(10.5)
        codeLabel.lineBreakMode = .byWordWrapping
        codeLabel.usesSingleLineMode = false
        codeLabel.translatesAutoresizingMaskIntoConstraints = false
        codeDocView.addSubview(codeLabel)

        markdownTextView.isEditable = false
        markdownTextView.isSelectable = true
        markdownTextView.isRichText = true
        markdownTextView.drawsBackground = false
        markdownTextView.isVerticallyResizable = true
        markdownTextView.isHorizontallyResizable = false
        markdownTextView.autoresizingMask = [.width]
        markdownTextView.textContainerInset = NSSize(width: 8, height: 6)
        markdownTextView.textContainer?.widthTracksTextView = true
        markdownTextView.textContainer?.containerSize = NSSize(width: 240, height: CGFloat.greatestFiniteMagnitude)
        markdownTextView.delegate = markdownLinkDelegate

        codeScroll.documentView = codeDocView
        codeScroll.hasVerticalScroller = true
        codeScroll.hasHorizontalScroller = false
        codeScroll.drawsBackground = false
        codeScroll.borderType = .noBorder
        codeScroll.automaticallyAdjustsContentInsets = false
        codeScroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 14, right: 0)
        codeScroll.translatesAutoresizingMaskIntoConstraints = false

        codeBottomFade.isHidden = true
        codeBottomFade.translatesAutoresizingMaskIntoConstraints = false
        codeBottomFade.attach(to: codeScroll) { [weak self] in
            guard let self, !self.codeCard.isHidden else { return nil }
            if self.activeMarkdownDocument != nil {
                return self.markdownTextView.frame.height
            }
            return self.codeDocView.frame.height
        }

        codeCard.addSubview(codeHeaderRow)
        codeCard.addSubview(codeScroll)
        codeCard.addSubview(codeBottomFade)
        quickLookContainer.addSubview(codeCard)
        NSLayoutConstraint.activate([
            previewSurface.topAnchor.constraint(equalTo: quickLookContainer.topAnchor),
            previewSurface.leadingAnchor.constraint(equalTo: quickLookContainer.leadingAnchor),
            previewSurface.trailingAnchor.constraint(equalTo: quickLookContainer.trailingAnchor),
            previewSurface.bottomAnchor.constraint(equalTo: quickLookContainer.bottomAnchor),

            folderTreeView.topAnchor.constraint(equalTo: quickLookContainer.topAnchor),
            folderTreeView.leadingAnchor.constraint(equalTo: quickLookContainer.leadingAnchor),
            folderTreeView.trailingAnchor.constraint(equalTo: quickLookContainer.trailingAnchor),
            folderTreeView.bottomAnchor.constraint(equalTo: quickLookContainer.bottomAnchor),

            folderInsightsView.topAnchor.constraint(equalTo: quickLookContainer.topAnchor),
            folderInsightsView.leadingAnchor.constraint(equalTo: quickLookContainer.leadingAnchor),
            folderInsightsView.trailingAnchor.constraint(equalTo: quickLookContainer.trailingAnchor),
            folderInsightsView.bottomAnchor.constraint(equalTo: quickLookContainer.bottomAnchor),

            emptyPreviewBox.topAnchor.constraint(equalTo: quickLookContainer.topAnchor),
            emptyPreviewBox.leadingAnchor.constraint(equalTo: quickLookContainer.leadingAnchor),
            emptyPreviewBox.trailingAnchor.constraint(equalTo: quickLookContainer.trailingAnchor),
            emptyPreviewBox.bottomAnchor.constraint(equalTo: quickLookContainer.bottomAnchor),

            emptyPreviewIcon.centerXAnchor.constraint(equalTo: emptyPreviewBox.centerXAnchor),
            emptyPreviewIcon.centerYAnchor.constraint(equalTo: emptyPreviewBox.centerYAnchor, constant: -12),
            emptyPreviewIcon.widthAnchor.constraint(equalToConstant: 26),
            emptyPreviewIcon.heightAnchor.constraint(equalToConstant: 26),

            emptyPreviewLabel.topAnchor.constraint(equalTo: emptyPreviewIcon.bottomAnchor, constant: 8),
            emptyPreviewLabel.leadingAnchor.constraint(greaterThanOrEqualTo: emptyPreviewBox.leadingAnchor, constant: 12),
            emptyPreviewLabel.trailingAnchor.constraint(lessThanOrEqualTo: emptyPreviewBox.trailingAnchor, constant: -12),
            emptyPreviewLabel.centerXAnchor.constraint(equalTo: emptyPreviewBox.centerXAnchor),

            lazyPreviewBox.topAnchor.constraint(equalTo: quickLookContainer.topAnchor),
            lazyPreviewBox.leadingAnchor.constraint(equalTo: quickLookContainer.leadingAnchor),
            lazyPreviewBox.trailingAnchor.constraint(equalTo: quickLookContainer.trailingAnchor),
            lazyPreviewBox.bottomAnchor.constraint(equalTo: quickLookContainer.bottomAnchor),

            lazyPreviewScrollView.topAnchor.constraint(equalTo: lazyPreviewBox.topAnchor),
            lazyPreviewScrollView.leadingAnchor.constraint(equalTo: lazyPreviewBox.leadingAnchor),
            lazyPreviewScrollView.trailingAnchor.constraint(equalTo: lazyPreviewBox.trailingAnchor),
            lazyPreviewScrollView.bottomAnchor.constraint(equalTo: lazyPreviewBox.bottomAnchor),

            lazyPreviewStack.leadingAnchor.constraint(equalTo: lazyPreviewDocView.leadingAnchor, constant: 14),
            lazyPreviewStack.trailingAnchor.constraint(equalTo: lazyPreviewDocView.trailingAnchor, constant: -14),
            lazyPreviewStack.topAnchor.constraint(greaterThanOrEqualTo: lazyPreviewDocView.topAnchor, constant: 10),
            lazyPreviewStack.bottomAnchor.constraint(lessThanOrEqualTo: lazyPreviewDocView.bottomAnchor, constant: -10),

            lazyCloudIcon.widthAnchor.constraint(equalToConstant: 32),
            lazyCloudIcon.heightAnchor.constraint(equalToConstant: 32),

            lazyStatusLabel.widthAnchor.constraint(equalTo: lazyPreviewStack.widthAnchor),

            codeCard.topAnchor.constraint(equalTo: quickLookContainer.topAnchor),
            codeCard.leadingAnchor.constraint(equalTo: quickLookContainer.leadingAnchor),
            codeCard.trailingAnchor.constraint(equalTo: quickLookContainer.trailingAnchor),
            codeCard.bottomAnchor.constraint(equalTo: quickLookContainer.bottomAnchor),

            codeHeaderRow.topAnchor.constraint(equalTo: codeCard.topAnchor, constant: 6),
            codeHeaderRow.leadingAnchor.constraint(equalTo: codeCard.leadingAnchor, constant: 8),
            codeHeaderRow.trailingAnchor.constraint(equalTo: codeCard.trailingAnchor, constant: -8),
            codeHeaderRow.heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.minPointerTarget),

            codeHeaderLabel.leadingAnchor.constraint(equalTo: codeHeaderRow.leadingAnchor, constant: 2),
            codeHeaderLabel.centerYAnchor.constraint(equalTo: codeHeaderRow.centerYAnchor),
            codeHeaderLabel.trailingAnchor.constraint(lessThanOrEqualTo: markdownHeaderControls.leadingAnchor, constant: -6),

            markdownHeaderControls.trailingAnchor.constraint(equalTo: codeHeaderRow.trailingAnchor),
            markdownHeaderControls.centerYAnchor.constraint(equalTo: codeHeaderRow.centerYAnchor),
            markdownHeaderControls.topAnchor.constraint(greaterThanOrEqualTo: codeHeaderRow.topAnchor),
            markdownHeaderControls.bottomAnchor.constraint(lessThanOrEqualTo: codeHeaderRow.bottomAnchor),

            codeScroll.topAnchor.constraint(equalTo: codeHeaderRow.bottomAnchor, constant: 4),
            codeScroll.leadingAnchor.constraint(equalTo: codeCard.leadingAnchor, constant: 4),
            codeScroll.trailingAnchor.constraint(equalTo: codeCard.trailingAnchor, constant: -4),
            codeScroll.bottomAnchor.constraint(equalTo: codeCard.bottomAnchor, constant: -6),

            codeBottomFade.leadingAnchor.constraint(equalTo: codeScroll.leadingAnchor),
            codeBottomFade.trailingAnchor.constraint(equalTo: codeScroll.trailingAnchor),
            codeBottomFade.bottomAnchor.constraint(equalTo: codeScroll.bottomAnchor),
            codeBottomFade.heightAnchor.constraint(equalToConstant: 22),

            codeLabel.topAnchor.constraint(equalTo: codeDocView.topAnchor, constant: 6),
            codeLabel.leadingAnchor.constraint(equalTo: codeDocView.leadingAnchor, constant: 6),
            codeLabel.trailingAnchor.constraint(equalTo: codeDocView.trailingAnchor, constant: -6),
            codeLabel.bottomAnchor.constraint(equalTo: codeDocView.bottomAnchor, constant: -6),
        ])

        let lazyStackCenterY = lazyPreviewStack.centerYAnchor.constraint(equalTo: lazyPreviewDocView.centerYAnchor)
        lazyStackCenterY.priority = .defaultHigh
        lazyStackCenterY.isActive = true

        quickLookContainer.setContentHuggingPriority(.defaultLow, for: .vertical)
        quickLookContainer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        metaCard.cornerRadius = DesignTokens.radiusNone
        metaCard.borderWidth = 0
        metaCard.clipsToBounds = true
        metaCard.setContentHuggingPriority(.required, for: .vertical)
        metaCard.setContentCompressionResistancePriority(.required, for: .vertical)

        for row in [
            kindRow, tagsRow, sizeRow, availabilityRow, sizeOnDiskRow, dimsRow,
            cameraRow, lensRow, colorProfileRow, capturedRow,
            pdfPagesRow, pdfTitleRow, pdfAuthorRow, pdfCreatorRow,
            videoDurationRow, videoResolutionRow, videoFrameRateRow,
            textStatsRow, appVersionRow, whereFromRow, quarantineRow, xattrCountRow,
            permRow, modifiedRow, createdRow, pathRow,
        ] {
            metaStack.addArrangedSubview(row)
        }
        let xattrInspectTooltip = GotooL10n.text(
            "preview.meta.xattrInspectTooltip",
            defaultValue: "Inspect Extended Attributes in Get Info (⌘I)"
        )
        let openGetInfoA11y = GotooL10n.text("preview.meta.openGetInfo", defaultValue: "Open Get Info")
        quarantineRow.setAction(
            symbolName: "info.circle",
            tooltip: xattrInspectTooltip,
            accessibilityLabel: openGetInfoA11y
        ) { [weak self] in
            self?.actOpenInfoForExtendedAttributes()
        }
        xattrCountRow.setAction(
            symbolName: "info.circle",
            tooltip: xattrInspectTooltip,
            accessibilityLabel: openGetInfoA11y
        ) { [weak self] in
            self?.actOpenInfoForExtendedAttributes()
        }
        setMetaRow(kindRow, dataVisible: true)
        setMetaRow(tagsRow, dataVisible: false)
        setMetaRow(sizeRow, dataVisible: true)
        setMetaRow(availabilityRow, dataVisible: false)
        setMetaRow(sizeOnDiskRow, dataVisible: false)
        setMetaRow(dimsRow, dataVisible: false)
        hideAllRichMetaRows()
        setMetaRow(permRow, dataVisible: false)
        setMetaRow(modifiedRow, dataVisible: true)
        setMetaRow(createdRow, dataVisible: true)
        setMetaRow(pathRow, dataVisible: true)

        metaStack.orientation = .vertical
        metaStack.spacing = 5
        metaStack.alignment = .leading
        metaStack.setContentHuggingPriority(.required, for: .vertical)
        metaStack.setContentCompressionResistancePriority(.required, for: .vertical)
        metaStack.translatesAutoresizingMaskIntoConstraints = false
        metaCard.addSubview(metaStack)
        let mTop = metaStack.topAnchor.constraint(equalTo: metaCard.topAnchor, constant: 6)
        let mBot = metaStack.bottomAnchor.constraint(equalTo: metaCard.bottomAnchor, constant: -6)
        metaStackTopConstraint = mTop
        metaStackBottomConstraint = mBot
        NSLayoutConstraint.activate([
            mTop,
            metaStack.leadingAnchor.constraint(equalTo: metaCard.leadingAnchor, constant: 10),
            metaStack.trailingAnchor.constraint(equalTo: metaCard.trailingAnchor, constant: -10),
            mBot,
        ])

        tagBar.orientation = .horizontal
        tagBar.spacing = 2
        tagBar.alignment = .centerY
        tagBar.setContentHuggingPriority(.required, for: .vertical)
        tagBar.setContentCompressionResistancePriority(.required, for: .vertical)
        for pair in FileService.standardTagPalette {
            let dotBtn = GotooHoverButton(title: "", target: self, action: #selector(tagClicked(_:)))
            dotBtn.isBordered = false
            dotBtn.imagePosition = .imageOnly
            dotBtn.minimumTargetSize = NSSize(width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget)
            dotBtn.toolTip = pair.name
            dotBtn.setAccessibilityLabel(FileService.finderTagAccessibilityLabel(for: pair.name))
            dotBtn.identifier = NSUserInterfaceItemIdentifier(pair.name)
            dotButtons.append((dotBtn, pair.name, pair.color))
            tagBar.addArrangedSubview(dotBtn)
        }
        refreshTagButtonsAppearance(compact: isCompactInspector)
        clearTagBtn.font = DesignTokens.fontMicro(10)
        clearTagBtn.cornerRadius = DesignTokens.radiusControl
        clearTagBtn.horizontalPadding = 6
        clearTagBtn.verticalPadding = 2
        clearTagBtn.target = self
        clearTagBtn.action = #selector(clearTagsClicked)
        tagBar.addArrangedSubview(clearTagBtn)

        tagTokenField.setContentHuggingPriority(.required, for: .vertical)
        tagTokenField.setContentCompressionResistancePriority(.required, for: .vertical)
        tagTokenField.onCommitTags = { [weak self] newTags in
            guard let self, !self.currentEntries.isEmpty else { return }
            let prev = self.previousCommonTags
            self.previousCommonTags = newTags
            self.onCommitTags?(self.currentEntries, prev, newTags)
        }
        tagTokenField.isHidden = true

        actionBar.orientation = .horizontal
        actionBar.spacing = 5
        actionBar.distribution = .fillEqually
        actionBar.setContentHuggingPriority(.required, for: .vertical)
        actionBar.setContentCompressionResistancePriority(.required, for: .vertical)
        actionBar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var barHeights: [NSLayoutConstraint] = []
        for (btn, sel) in [
            (shareBtn, #selector(actShare)),
            (quickActionsBtn, #selector(actQuickActions)),
            (hashBtn, #selector(actHash)),
            (hexBtn, #selector(actToggleHex)),
            (similarBtn, #selector(actSimilar)),
        ] {
            btn.font = DesignTokens.fontMedium(11)
            btn.cornerRadius = DesignTokens.radiusControl
            btn.verticalPadding = 4
            btn.horizontalPadding = 8
            btn.symbolPointSize = 11.5
            btn.target = self
            btn.action = sel
            btn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            btn.translatesAutoresizingMaskIntoConstraints = false
            actionBar.addArrangedSubview(btn)
            let h = btn.heightAnchor.constraint(equalToConstant: 26)
            barHeights.append(h)
        }
        actionBarHeightConstraints = barHeights
        NSLayoutConstraint.activate(barHeights)

        for v: NSView in [headerIcon, titleLabel, subtitleLabel, quickLookContainer, metaDivider, metaCard, tagBar, tagTokenField, actionDivider, actionBar] {
            v.translatesAutoresizingMaskIntoConstraints = false
            cardContainer.addSubview(v)
        }
        metaDivider.isHidden = true
        actionDivider.isHidden = true

        let headerIconTop = headerIcon.topAnchor.constraint(equalTo: cardContainer.topAnchor, constant: 12)
        let headerIconW = headerIcon.widthAnchor.constraint(equalToConstant: 28)
        let headerIconH = headerIcon.heightAnchor.constraint(equalToConstant: 28)
        let titleTop = titleLabel.topAnchor.constraint(equalTo: cardContainer.topAnchor, constant: 10)
        let subtitleTop = subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2)
        headerIconTopConstraint = headerIconTop
        headerIconWidthConstraint = headerIconW
        headerIconHeightConstraint = headerIconH
        titleLabelTopConstraint = titleTop
        subtitleTopConstraint = subtitleTop

        NSLayoutConstraint.activate([
            panelCard.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            panelCard.leadingAnchor.constraint(equalTo: leadingAnchor),
            panelCard.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.windowEdgeMargin),
            panelCard.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),

            headerIconTop,
            headerIcon.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            headerIconW,
            headerIconH,

            titleTop,
            titleLabel.leadingAnchor.constraint(equalTo: headerIcon.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -12),

            subtitleTop,
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            quickLookContainer.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            quickLookContainer.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -12),

            metaCard.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            metaCard.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -12),

            metaDivider.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            metaDivider.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -12),
            metaDivider.heightAnchor.constraint(equalToConstant: 0.5),

            tagBar.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 8),
            tagBar.trailingAnchor.constraint(lessThanOrEqualTo: cardContainer.trailingAnchor, constant: -8),

            tagTokenField.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            tagTokenField.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -12),
            tagTokenField.heightAnchor.constraint(greaterThanOrEqualToConstant: 22),

            actionDivider.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            actionDivider.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -12),
            actionDivider.heightAnchor.constraint(equalToConstant: 0.5),

            actionBar.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            actionBar.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -12),
        ])

        setHeaderVisible(false)
        updateTagBarEnabled(false)
        applyTheme()
        refreshShortcutTooltips()
    }

    public func refreshShortcutTooltips() {
        shareBtn.toolTip = GotooL10n.text("inspector.action.shareTooltip", defaultValue: "Share selected items")
        quickActionsBtn.toolTip = GotooL10n.text("inspector.action.quickActionsTooltip", defaultValue: "Run Quick Actions")
        hashBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("inspector.action.hash", defaultValue: "Hash"),
            action: .calcHash
        )
        similarBtn.toolTip = GotooL10n.text("inspector.action.findSimilarTooltip", defaultValue: "Find Similar Files")
    }

    private func setMetaRow(_ row: MetaRowView, dataVisible: Bool) {
        let id = ObjectIdentifier(row)
        if dataVisible {
            dataVisibleMetaRowIDs.insert(id)
        } else {
            dataVisibleMetaRowIDs.remove(id)
        }
    }

    private func hideAllRichMetaRows() {
        for row in richMetaRows {
            setMetaRow(row, dataVisible: false)
        }
    }

    private func currentCardWidth() -> CGFloat {
        if bounds.width > 20 {
            return max(0, bounds.width - DesignTokens.windowEdgeMargin)
        }
        return cardContainer.bounds.width
    }

    private func currentCardHeight() -> CGFloat {
        if cardContainer.bounds.height > 20 {
            return cardContainer.bounds.height
        }
        return bounds.height > 20 ? max(0, bounds.height - 10) : 0
    }

    public func setWindowTypographyTier(_ tier: TypographyTier) {
        guard windowTypographyTier != tier else { return }
        windowTypographyTier = tier
        refreshAdaptiveTypographyAndLayout()
    }

    public func setBottomPanelVisible(_ visible: Bool) {
        guard isBottomPanelVisible != visible else { return }
        isBottomPanelVisible = visible
        refreshAdaptiveTypographyAndLayout()
    }

    public func setSuppressVisualPreviewForGallery(_ suppress: Bool) {
        guard suppressVisualPreviewForGallery != suppress else { return }
        suppressVisualPreviewForGallery = suppress
        refreshAdaptiveTypographyAndLayout()
    }

    private func resolvedInspectorTypographyTier(cardWidth: CGFloat, cardHeight: CGFloat) -> TypographyTier {
        if cardHeight > 20 && cardHeight < 300 {
            return .tight
        }
        if cardWidth > 20 && cardHeight > 20 && cardWidth < 236 && cardHeight < 350 {
            return .tight
        }
        if windowTypographyTier != .standard
            || (cardWidth > 20 && cardWidth < DesignTokens.previewCompactIconOnlyThreshold)
            || (cardHeight > 20 && cardHeight < 380)
            || (isBottomPanelVisible && (cardHeight <= 20 || cardHeight < 500))
        {
            return .compact
        }
        return .standard
    }

    private func applyInspectorTypographyTier(_ tier: TypographyTier) {
        let scale = DesignTokens.typography(for: tier)
        titleLabel.font = scale.panelTitleFont
        subtitleLabel.font = scale.metaFont
        headerIconWidthConstraint?.constant = scale.inspectorHeaderIconSize
        headerIconHeightConstraint?.constant = scale.inspectorHeaderIconSize
        subtitleTopConstraint?.constant = (tier == .standard) ? 2 : 1

        codeHeaderLabel.font = scale.microFont
        codeLabel.font = scale.codeFont
        for btn in [markdownSourceToggleBtn, markdownOutlineBtn, markdownEditBtn] {
            btn.font = scale.microFont
            btn.symbolPointSize = (tier == .standard) ? 10.5 : 10.0
            btn.needsDisplay = true
        }
        previewSurface.codeHeaderFont = scale.microFont
        previewSurface.codeFont = scale.codeFont
        emptyPreviewLabel.font = scale.metaFont
        lazyStatusLabel.font = scale.metaFont
        let btnFontSize: CGFloat = (tier == .standard) ? 11.0 : 10.5
        let btnFont = DesignTokens.fontMedium(btnFontSize)
        downloadPreviewBtn.font = (tier == .standard) ? DesignTokens.fontSmall(11.5) : btnFont
        downloadPreviewBtn.symbolPointSize = (tier == .standard) ? 11.5 : 11.0
        downloadPreviewBtn.needsDisplay = true
        calculateRemoteSizeBtn.font = (tier == .standard) ? DesignTokens.fontSmall(11.5) : btnFont
        calculateRemoteSizeBtn.symbolPointSize = (tier == .standard) ? 11.5 : 11.0
        calculateRemoteSizeBtn.needsDisplay = true
        openWebLinkBtn.font = (tier == .standard) ? DesignTokens.fontSmall(11.5) : btnFont
        openWebLinkBtn.symbolPointSize = (tier == .standard) ? 11.5 : 11.0
        openWebLinkBtn.needsDisplay = true
        clearTagBtn.font = scale.microFont

        let symPt: CGFloat = (tier == .standard) ? 11.5 : 11.0
        for btn in [shareBtn, quickActionsBtn, hashBtn, hexBtn, similarBtn] {
            btn.font = btnFont
            btn.symbolPointSize = symPt
            btn.needsDisplay = true
        }
        for c in actionBarHeightConstraints {
            c.constant = scale.inspectorActionBarHeight
        }
        for row in prioritizedMetaRows {
            row.applyTypography(scale)
        }
        folderTreeView.applyTypography(scale)
        folderInsightsView.setTypographyTier(tier)
        if !codeCard.isHidden {
            if activeMarkdownDocument != nil {
                renderActiveMarkdown()
            } else {
                syncCodeDocumentSize()
            }
        }
        if previewSurface.displayMode == .textSnippet {
            previewSurface.syncCodeDocumentSize()
        }
        if !lazyPreviewBox.isHidden {
            syncLazyPreviewDocumentSize()
        }
    }

    private func refreshAdaptiveTypographyAndLayout() {
        let cardW = currentCardWidth()
        let cardH = currentCardHeight()
        let nextTier = resolvedInspectorTypographyTier(cardWidth: cardW, cardHeight: cardH)
        if nextTier != inspectorTypographyTier {
            inspectorTypographyTier = nextTier
            applyInspectorTypographyTier(nextTier)
        }
        applyVerticalAdaptiveLayout(availableCardHeight: cardH)
        needsLayout = true
    }

    private func setHeaderVisible(_ visible: Bool) {
        headerWantedVisible = visible
        headerIcon.isHidden = !visible
        titleLabel.isHidden = !visible
        subtitleLabel.isHidden = !visible
        refreshAdaptiveVerticalLayout()
    }

    private func refreshAdaptiveVerticalLayout() {
        refreshAdaptiveTypographyAndLayout()
    }

    private func applyVerticalAdaptiveLayout(availableCardHeight cardH: CGFloat) {
        let scale = DesignTokens.typography(for: inspectorTypographyTier)
        if currentEntries.isEmpty {
            for row in prioritizedMetaRows { row.isHidden = true }
            headerIcon.isHidden = true
            titleLabel.isHidden = true
            subtitleLabel.isHidden = true
            quickLookContainer.isHidden = false
            quickLookContainer.backgroundColor = .clear
            metaDivider.isHidden = true
            metaCard.isHidden = true
            tagBar.isHidden = true
            tagTokenField.isHidden = true
            actionDivider.isHidden = true
            actionBar.isHidden = true
            let sig = VerticalLayoutSignature(
                showHeader: false,
                showPreview: true,
                showMetaCard: false,
                showTagBar: false,
                showCustomTagField: false,
                showActionBar: false,
                edgePad: 12,
                gap: 10,
                metaPadV: 6,
                metaRowSpacing: 5,
                minPreviewH: 96,
                visibleRowMask: 0,
                typographyTier: inspectorTypographyTier,
                isEmptySelection: true,
                suppressPreviewForGallery: suppressVisualPreviewForGallery
            )
            applyVerticalSignature(sig)
            return
        }

        let useTransparentPreviewCard = (currentEntries.count == 1 && currentEntries[0].isDirectory)
        quickLookContainer.backgroundColor = useTransparentPreviewCard ? .clear : AppState.shared.resolvedTheme.surfaceBackground

        let hasLocalSelection = !FileService.localFileURLs(from: currentEntries).isEmpty
        if cardH <= 20 {
            let showCustomTagField = !isCompactInspector && hasLocalSelection
            headerIcon.isHidden = !headerWantedVisible
            titleLabel.isHidden = !headerWantedVisible
            subtitleLabel.isHidden = !headerWantedVisible
            quickLookContainer.isHidden = suppressVisualPreviewForGallery
            metaCard.isHidden = false
            metaDivider.isHidden = suppressVisualPreviewForGallery
            tagBar.isHidden = false
            tagTokenField.isHidden = !showCustomTagField
            actionDivider.isHidden = false
            actionBar.isHidden = false
            var mask = 0
            for (idx, row) in prioritizedMetaRows.enumerated() {
                let visible = dataVisibleMetaRowIDs.contains(ObjectIdentifier(row))
                row.isHidden = !visible
                if visible { mask |= (1 << idx) }
            }
            let sig = VerticalLayoutSignature(
                showHeader: headerWantedVisible,
                showPreview: !suppressVisualPreviewForGallery,
                showMetaCard: true,
                showTagBar: true,
                showCustomTagField: showCustomTagField,
                showActionBar: true,
                edgePad: 12,
                gap: 10,
                metaPadV: 6,
                metaRowSpacing: 5,
                minPreviewH: 96,
                visibleRowMask: mask,
                typographyTier: inspectorTypographyTier,
                isEmptySelection: false,
                suppressPreviewForGallery: suppressVisualPreviewForGallery
            )
            applyVerticalSignature(sig)
            return
        }

        let edgePad: CGFloat = cardH < 240 ? 8 : 12
        let gap: CGFloat = cardH < 260 ? 6 : 10
        let metaPadV: CGFloat = cardH < 260 ? 4 : 6
        let metaRowSpacing: CGFloat = cardH < 260 ? 3 : 5
        let rowH: CGFloat = scale.inspectorMetaRowHeightEstimate

        func metaHeight(for count: Int) -> CGFloat {
            guard count > 0 else { return 0 }
            return metaPadV * 2 + CGFloat(count) * rowH + CGFloat(max(0, count - 1)) * metaRowSpacing
        }

        let availableH = max(0, cardH - edgePad * 2)
        let candidates = prioritizedMetaRows.filter { dataVisibleMetaRowIDs.contains(ObjectIdentifier($0)) }
        let headerH: CGFloat = scale.inspectorHeaderHeightEstimate
        let tagBarH: CGFloat = DesignTokens.minPointerTarget
        let actionBarH: CGFloat = scale.inspectorActionBarHeight
        let minPreviewH: CGFloat = !lazyPreviewBox.isHidden ? 108 : (headerWantedVisible ? 72 : 68)
        let comfortPreviewH: CGFloat = !lazyPreviewBox.isHidden ? 116 : 96

        let showHeader = headerWantedVisible
        var showActionBar = false
        var showTagBar = false
        var showPreview = false
        var keptCount = 0

        if showHeader {
            showActionBar = availableH >= (headerH + gap + actionBarH)
            var rem = availableH - headerH - (showActionBar ? (actionBarH + gap) : 0)
            let minCoreCount = min(candidates.count, 2)
            let keyCount = min(candidates.count, 3)

            let allowPreview = !suppressVisualPreviewForGallery
            let tagThreshold =
                (allowPreview ? (comfortPreviewH + gap) : 0)
                + (keyCount > 0 ? metaHeight(for: keyCount) + gap : 0)
                + (tagBarH + gap)
            if rem >= tagThreshold {
                showTagBar = true
                rem -= (tagBarH + gap)
            }

            let minCoreNeed = (minPreviewH + gap) + (minCoreCount > 0 ? metaHeight(for: minCoreCount) + gap : 0)
            if allowPreview && rem >= minCoreNeed {
                showPreview = true
                keptCount = minCoreCount
                if candidates.count > minCoreCount {
                    for k in (minCoreCount + 1)...candidates.count {
                        let previewFloor = (k <= keyCount) ? minPreviewH : comfortPreviewH
                        let needed = (metaHeight(for: k) + gap) + (previewFloor + gap)
                        if rem >= needed {
                            keptCount = k
                        } else {
                            break
                        }
                    }
                }
            } else {
                showPreview = false
                for k in stride(from: candidates.count, through: 0, by: -1) {
                    if k == 0 || (metaHeight(for: k) + gap) <= rem {
                        keptCount = k
                        break
                    }
                }
            }
        } else if currentEntries.isEmpty {
            showActionBar = false
            showTagBar = false
            keptCount = 0
            showPreview = !suppressVisualPreviewForGallery && availableH >= minPreviewH
        } else {
            showActionBar = availableH >= (minPreviewH + gap + actionBarH)
            var rem = availableH - (showActionBar ? (actionBarH + gap) : 0)
            let keyCount = min(candidates.count, 3)
            let tagThreshold =
                (comfortPreviewH + gap)
                + (keyCount > 0 ? metaHeight(for: keyCount) + gap : 0)
                + (tagBarH + gap)
            if rem >= tagThreshold {
                showTagBar = true
                rem -= (tagBarH + gap)
            }

            showPreview = !suppressVisualPreviewForGallery && availableH >= minPreviewH
            if showPreview {
                let minEmptyMetaCount = min(candidates.count, 2)
                if minEmptyMetaCount >= 2 && candidates.count >= minEmptyMetaCount {
                    for k in minEmptyMetaCount...candidates.count {
                        let previewFloor = (k <= 3) ? minPreviewH : comfortPreviewH
                        if rem - (metaHeight(for: k) + gap) >= previewFloor {
                            keptCount = k
                        } else {
                            break
                        }
                    }
                }
            }
        }

        let showMetaCard = keptCount > 0
        let keptSet = Set(candidates.prefix(keptCount).map { ObjectIdentifier($0) })
        var mask = 0
        for (idx, row) in prioritizedMetaRows.enumerated() {
            let visible = keptSet.contains(ObjectIdentifier(row))
            row.isHidden = !visible
            if visible { mask |= (1 << idx) }
        }

        let showCustomTagField = showTagBar && !isCompactInspector && hasLocalSelection && cardH >= 320
        headerIcon.isHidden = !showHeader
        titleLabel.isHidden = !showHeader
        subtitleLabel.isHidden = !showHeader
        quickLookContainer.isHidden = !showPreview
        metaCard.isHidden = !showMetaCard
        metaDivider.isHidden = !(showPreview && showMetaCard)
        tagBar.isHidden = !showTagBar
        tagTokenField.isHidden = !showCustomTagField
        actionDivider.isHidden = !(showActionBar && (showMetaCard || showTagBar))
        actionBar.isHidden = !showActionBar

        let sig = VerticalLayoutSignature(
            showHeader: showHeader,
            showPreview: showPreview,
            showMetaCard: showMetaCard,
            showTagBar: showTagBar,
            showCustomTagField: showCustomTagField,
            showActionBar: showActionBar,
            edgePad: edgePad,
            gap: gap,
            metaPadV: metaPadV,
            metaRowSpacing: metaRowSpacing,
            minPreviewH: minPreviewH,
            visibleRowMask: mask,
            typographyTier: inspectorTypographyTier,
            isEmptySelection: false,
            suppressPreviewForGallery: suppressVisualPreviewForGallery
        )
        applyVerticalSignature(sig)
    }

    private func applyVerticalSignature(_ sig: VerticalLayoutSignature) {
        guard sig != lastVerticalSignature else { return }
        lastVerticalSignature = sig

        metaStack.spacing = sig.metaRowSpacing
        metaStackTopConstraint?.constant = sig.metaPadV
        metaStackBottomConstraint?.constant = -sig.metaPadV
        if sig.typographyTier == .standard {
            headerIconTopConstraint?.constant = sig.edgePad
            titleLabelTopConstraint?.constant = max(6, sig.edgePad - 2)
        } else {
            headerIconTopConstraint?.constant = sig.edgePad + 2
            titleLabelTopConstraint?.constant = max(6, sig.edgePad - 1)
        }

        NSLayoutConstraint.deactivate(verticalLayoutConstraints)
        var next: [NSLayoutConstraint] = []

        func anchorBelowHeader(_ view: NSView) {
            next.append(view.topAnchor.constraint(greaterThanOrEqualTo: headerIcon.bottomAnchor, constant: sig.gap))
            next.append(view.topAnchor.constraint(greaterThanOrEqualTo: subtitleLabel.bottomAnchor, constant: sig.gap))
            let preferred = view.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: sig.gap)
            preferred.priority = .defaultHigh
            next.append(preferred)
        }

        if sig.showPreview {
            if sig.showHeader {
                anchorBelowHeader(quickLookContainer)
            } else {
                next.append(quickLookContainer.topAnchor.constraint(equalTo: cardContainer.topAnchor, constant: sig.edgePad))
            }
            let minH = quickLookContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: sig.minPreviewH)
            minH.priority = .defaultHigh
            next.append(minH)

            var prevBottom: NSLayoutYAxisAnchor = quickLookContainer.bottomAnchor
            if sig.showMetaCard {
                let divOffset = max(3, floor(sig.gap / 2))
                next.append(metaDivider.topAnchor.constraint(equalTo: prevBottom, constant: divOffset))
                next.append(metaCard.topAnchor.constraint(equalTo: metaDivider.bottomAnchor, constant: divOffset))
                prevBottom = metaCard.bottomAnchor
            }
            if sig.showTagBar {
                next.append(tagBar.topAnchor.constraint(equalTo: prevBottom, constant: sig.gap))
                prevBottom = tagBar.bottomAnchor
                if sig.showCustomTagField {
                    next.append(tagTokenField.topAnchor.constraint(equalTo: prevBottom, constant: max(4, floor(sig.gap * 0.5))))
                    prevBottom = tagTokenField.bottomAnchor
                }
            }
            if sig.showActionBar {
                if !actionDivider.isHidden {
                    let divOffset = max(3, floor(sig.gap / 2))
                    next.append(actionDivider.topAnchor.constraint(equalTo: prevBottom, constant: divOffset))
                    next.append(actionBar.topAnchor.constraint(equalTo: actionDivider.bottomAnchor, constant: divOffset))
                } else {
                    next.append(actionBar.topAnchor.constraint(equalTo: prevBottom, constant: sig.gap))
                }
                prevBottom = actionBar.bottomAnchor
            }
            next.append(prevBottom.constraint(equalTo: cardContainer.bottomAnchor, constant: -sig.edgePad))
        } else {
            var topSections: [NSView] = []
            if sig.showMetaCard { topSections.append(metaCard) }
            if sig.showTagBar { topSections.append(tagBar) }
            if sig.showTagBar && sig.showCustomTagField { topSections.append(tagTokenField) }

            var lastTopBottom: NSLayoutYAxisAnchor?
            var hasHeaderOnlyAnchor = false
            for (idx, section) in topSections.enumerated() {
                if idx == 0 {
                    if sig.showHeader {
                        anchorBelowHeader(section)
                    } else {
                        next.append(section.topAnchor.constraint(equalTo: cardContainer.topAnchor, constant: sig.edgePad))
                    }
                } else if let prev = lastTopBottom {
                    next.append(section.topAnchor.constraint(equalTo: prev, constant: sig.gap))
                }
                lastTopBottom = section.bottomAnchor
            }
            if topSections.isEmpty && sig.showHeader {
                hasHeaderOnlyAnchor = true
            }

            if sig.showActionBar {
                if sig.suppressPreviewForGallery, let prev = lastTopBottom {
                    let divOffset = max(6, floor(sig.gap * 0.7))
                    if !actionDivider.isHidden {
                        next.append(actionDivider.topAnchor.constraint(equalTo: prev, constant: divOffset + 4))
                        next.append(actionBar.topAnchor.constraint(equalTo: actionDivider.bottomAnchor, constant: divOffset))
                    } else {
                        next.append(actionBar.topAnchor.constraint(equalTo: prev, constant: sig.gap + 4))
                    }
                    next.append(actionBar.bottomAnchor.constraint(lessThanOrEqualTo: cardContainer.bottomAnchor, constant: -sig.edgePad))
                } else {
                    next.append(actionBar.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor, constant: -sig.edgePad))
                    if let prev = lastTopBottom {
                        if !actionDivider.isHidden {
                            next.append(actionDivider.topAnchor.constraint(greaterThanOrEqualTo: prev, constant: 4))
                            next.append(actionBar.topAnchor.constraint(equalTo: actionDivider.bottomAnchor, constant: max(4, floor(sig.gap / 2))))
                        } else {
                            next.append(actionBar.topAnchor.constraint(greaterThanOrEqualTo: prev, constant: sig.gap))
                        }
                    } else if hasHeaderOnlyAnchor {
                        next.append(actionBar.topAnchor.constraint(greaterThanOrEqualTo: headerIcon.bottomAnchor, constant: sig.gap))
                        next.append(actionBar.topAnchor.constraint(greaterThanOrEqualTo: subtitleLabel.bottomAnchor, constant: sig.gap))
                    } else {
                        next.append(actionBar.topAnchor.constraint(greaterThanOrEqualTo: cardContainer.topAnchor, constant: sig.edgePad))
                    }
                }
            } else if let prev = lastTopBottom {
                next.append(prev.constraint(lessThanOrEqualTo: cardContainer.bottomAnchor, constant: -sig.edgePad))
            } else if hasHeaderOnlyAnchor {
                next.append(headerIcon.bottomAnchor.constraint(lessThanOrEqualTo: cardContainer.bottomAnchor, constant: -sig.edgePad))
                next.append(subtitleLabel.bottomAnchor.constraint(lessThanOrEqualTo: cardContainer.bottomAnchor, constant: -sig.edgePad))
            }
        }

        verticalLayoutConstraints = next
        NSLayoutConstraint.activate(next)
    }

    public override func layout() {
        let cardW = bounds.width > 20 ? max(0, bounds.width - DesignTokens.windowEdgeMargin) : cardContainer.bounds.width
        if cardW > 20 {
            let compact = cardW < DesignTokens.previewCompactIconOnlyThreshold
            if compact != isCompactInspector {
                isCompactInspector = compact
                applyCompactInspectorMode(compact)
            }
        }
        let cardH = bounds.height > 20 ? max(0, bounds.height - 10) : cardContainer.bounds.height
        let nextTier = resolvedInspectorTypographyTier(cardWidth: cardW, cardHeight: cardH)
        if nextTier != inspectorTypographyTier {
            inspectorTypographyTier = nextTier
            applyInspectorTypographyTier(nextTier)
        }
        applyVerticalAdaptiveLayout(availableCardHeight: cardH)
        super.layout()
        if previewSurface.displayMode == .textSnippet {
            previewSurface.syncCodeDocumentSize()
        }
        if !lazyPreviewBox.isHidden {
            syncLazyPreviewDocumentSize()
        }
        if !folderInsightsView.isHidden {
            folderInsightsView.syncDocumentSize()
        }
    }

    private func applyCompactInspectorMode(_ compact: Bool) {
        refreshTagButtonsAppearance(compact: compact)
        folderInsightsView.setCompactIconOnly(compact)
        if compact {
            clearTagBtn.symbolName = "xmark"
            clearTagBtn.symbolPointSize = 9.5
            clearTagBtn.compactIconOnly = true
            clearTagBtn.horizontalPadding = 4

            downloadPreviewBtn.compactIconOnly = true
            downloadPreviewBtn.horizontalPadding = 8
            calculateRemoteSizeBtn.compactIconOnly = true
            calculateRemoteSizeBtn.horizontalPadding = 8
            openWebLinkBtn.compactIconOnly = true
            openWebLinkBtn.horizontalPadding = 8

            actionBar.distribution = .fillEqually
            for btn in [shareBtn, quickActionsBtn, hashBtn, hexBtn, similarBtn] {
                btn.compactIconOnly = true
                btn.horizontalPadding = 5
            }
            previewSurface.setHexCompactRows(true)
            for btn in [markdownSourceToggleBtn, markdownOutlineBtn, markdownEditBtn] {
                btn.compactIconOnly = true
                btn.horizontalPadding = 4
                btn.symbolPointSize = 10.5
            }
        } else {
            clearTagBtn.symbolName = nil
            clearTagBtn.compactIconOnly = false
            clearTagBtn.horizontalPadding = 6

            downloadPreviewBtn.compactIconOnly = false
            downloadPreviewBtn.horizontalPadding = 12
            calculateRemoteSizeBtn.compactIconOnly = false
            calculateRemoteSizeBtn.horizontalPadding = 12
            openWebLinkBtn.compactIconOnly = false
            openWebLinkBtn.horizontalPadding = 12

            actionBar.distribution = .fillEqually
            for btn in [shareBtn, quickActionsBtn, hashBtn, hexBtn, similarBtn] {
                btn.compactIconOnly = false
                btn.horizontalPadding = 8
            }
            previewSurface.setHexCompactRows(false)
            for btn in [markdownSourceToggleBtn, markdownOutlineBtn, markdownEditBtn] {
                btn.compactIconOnly = false
                btn.horizontalPadding = 6
                btn.symbolPointSize = 10.5
            }
        }
        downloadPreviewBtn.invalidateIntrinsicContentSize()
        downloadPreviewBtn.needsDisplay = true
        calculateRemoteSizeBtn.invalidateIntrinsicContentSize()
        calculateRemoteSizeBtn.needsDisplay = true
        for btn in [markdownSourceToggleBtn, markdownOutlineBtn, markdownEditBtn] {
            btn.invalidateIntrinsicContentSize()
            btn.needsDisplay = true
        }
        openWebLinkBtn.invalidateIntrinsicContentSize()
        openWebLinkBtn.needsDisplay = true
        applyVerticalAdaptiveLayout(availableCardHeight: currentCardHeight())
        if !lazyPreviewBox.isHidden {
            syncLazyPreviewDocumentSize()
        }
    }

    private func syncLazyPreviewDocumentSize() {
        guard !lazyPreviewBox.isHidden else { return }
        let scrollW = max(
            140,
            lazyPreviewScrollView.contentSize.width > 20
                ? lazyPreviewScrollView.contentSize.width
                : (lazyPreviewBox.bounds.width > 20 ? lazyPreviewBox.bounds.width : quickLookContainer.bounds.width)
        )
        let viewportH = max(
            0,
            lazyPreviewScrollView.contentSize.height > 0
                ? lazyPreviewScrollView.contentSize.height
                : lazyPreviewBox.bounds.height
        )
        let labelWidth = max(80, scrollW - 28)
        if abs(lazyStatusLabel.preferredMaxLayoutWidth - labelWidth) > 0.5 {
            lazyStatusLabel.preferredMaxLayoutWidth = labelWidth
        }
        lazyActionContainer.isHidden =
            downloadPreviewBtn.isHidden
            && calculateRemoteSizeBtn.isHidden
            && openWebLinkBtn.isHidden

        if abs(lazyPreviewDocView.frame.width - scrollW) > 0.5 {
            lazyPreviewDocView.frame.size.width = scrollW
        }
        lazyPreviewDocView.layoutSubtreeIfNeeded()
        let contentH = ceil(lazyPreviewStack.fittingSize.height) + 20
        let docH = max(viewportH, contentH)
        if abs(lazyPreviewDocView.frame.width - scrollW) > 0.5
            || abs(lazyPreviewDocView.frame.height - docH) > 0.5
        {
            lazyPreviewDocView.frame = NSRect(x: 0, y: 0, width: scrollW, height: docH)
            lazyPreviewDocView.layoutSubtreeIfNeeded()
        }
    }

    private func syncCodeDocumentSize() {
        let scrollW = max(140, codeScroll.contentSize.width > 20 ? codeScroll.contentSize.width : (quickLookContainer.bounds.width - 8))
        if activeMarkdownDocument != nil {
            markdownTextView.frame.size.width = scrollW
            if let tc = markdownTextView.textContainer, let lm = markdownTextView.layoutManager {
                tc.containerSize = NSSize(width: max(120, scrollW - 16), height: CGFloat.greatestFiniteMagnitude)
                lm.ensureLayout(for: tc)
                let used = lm.usedRect(for: tc)
                let docH = max(codeScroll.contentSize.height, ceil(used.height) + 20)
                markdownTextView.frame = NSRect(x: 0, y: 0, width: scrollW, height: docH)
            }
            codeBottomFade.refreshVisibility()
            return
        }
        codeLabel.preferredMaxLayoutWidth = max(120, scrollW - 14)
        codeLabel.sizeToFit()
        let fitting = codeLabel.fittingSize
        let docH = max(codeScroll.contentSize.height, ceil(fitting.height) + 22)
        codeDocView.frame = NSRect(x: 0, y: 0, width: scrollW, height: docH)
        codeBottomFade.refreshVisibility()
    }
    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        panelCard.applyTheme(theme, style: .dockedHairline, surfaceColor: theme.canvasBackground)

        titleLabel.textColor = theme.inkPrimary
        subtitleLabel.textColor = theme.inkSecondary
        let useTransparentPreviewCard = currentEntries.isEmpty || (currentEntries.count == 1 && currentEntries[0].isDirectory)
        quickLookContainer.backgroundColor = useTransparentPreviewCard ? .clear : theme.surfaceBackground
        quickLookContainer.borderColor = .clear
        emptyPreviewIcon.contentTintColor = theme.inkTertiary.withAlphaComponent(0.55)
        emptyPreviewLabel.textColor = theme.inkTertiary
        codeCard.backgroundColor = theme.surfaceBackground
        codeCard.borderColor = .clear
        codeScroll.applyThemeToScrollers()
        lazyPreviewScrollView.applyThemeToScrollers()
        codeBottomFade.baseColor = theme.surfaceBackground
        codeHeaderLabel.textColor = theme.inkTertiary
        codeLabel.textColor = theme.inkPrimary
        markdownTextView.linkTextAttributes = [
            .foregroundColor: theme.accent,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        for btn in [markdownSourceToggleBtn, markdownOutlineBtn, markdownEditBtn] {
            btn.applyTheme()
        }
        if activeMarkdownDocument != nil {
            renderActiveMarkdown()
        }
        previewSurface.applyTheme()
        folderTreeView.applyTheme()
        folderInsightsView.applyTheme()
        lazyCloudIcon.contentTintColor = theme.inkSecondary
        lazyStatusLabel.textColor = theme.inkSecondary
        if currentEntries.count == 1,
            !lazyPreviewBox.isHidden,
            !downloadPreviewBtn.isHidden,
            case .failed = remoteDownloadState(for: currentEntries[0].id)
        {
            lazyCloudIcon.contentTintColor = theme.danger
            lazyStatusLabel.textColor = theme.danger
        }
        metaCard.backgroundColor = .clear
        metaCard.borderColor = .clear
        metaDivider.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        actionDivider.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        for row in prioritizedMetaRows {
            row.applyTheme()
        }
        refreshTagButtonsAppearance(compact: isCompactInspector)
        tagTokenField.applyTheme()
        updateTagBarEnabled(!FileService.localFileURLs(from: currentEntries).isEmpty)
        for btn in [downloadPreviewBtn, calculateRemoteSizeBtn, openWebLinkBtn, clearTagBtn, shareBtn, quickActionsBtn, hashBtn, hexBtn, similarBtn] {
            btn.needsDisplay = true
        }
        needsDisplay = true
    }

    private func cancelFolderInsightsWork() {
        if folderInsightsTask != nil {
            folderInsightsTask?.cancel()
            folderInsightsTask = nil
            folderInsightsTaskCancelCountForTesting += 1
        }
        folderInsightsToken = UUID()
    }

    public func setPanelActive(_ active: Bool) {
        guard isPanelActive != active else { return }
        isPanelActive = active
        if !active {
            let hadInFlightBackgroundWork = (sizeCancellationToken != nil) || (folderInsightsTask != nil)
            if let existing = sizeCancellationToken {
                existing.cancel()
                backgroundTaskCancelCountForTesting += 1
                sizeCancellationToken = nil
            }
            sizeTask?.cancel()
            sizeTask = nil
            cancelRemoteSizeCalculation()
            cancelFolderInsightsWork()
            sizeToken = UUID()
            if hadInFlightBackgroundWork {
                lastLoadedState = nil
                pendingEntries = currentEntries
                pendingFolderContext = currentFolderContext
                pendingForce = false
            }
        } else if let pending = pendingEntries {
            let shouldForce = pendingForce
            let pendingFolder = pendingFolderContext
            pendingEntries = nil
            pendingFolderContext = nil
            pendingForce = false
            setEntries(pending, folderContext: pendingFolder, force: shouldForce)
        }
    }

    public func setEntries(_ entries: [FileEntry], folderContext: FolderInsightsContext? = nil, force: Bool = false) {
        guard isPanelActive else {
            pendingEntries = entries
            pendingFolderContext = folderContext
            pendingForce = pendingForce || force
            return
        }

        let localMaterializedURL = (entries.count == 1) ? resolvedLocalMaterializedURL(for: entries[0]) : nil
        let effectiveFolderContext = entries.isEmpty ? folderContext : nil
        let targetState = LoadedPreviewState(
            entries: entries,
            materializedURL: localMaterializedURL,
            folderContext: effectiveFolderContext
        )
        if !force, lastLoadedState == targetState {
            return
        }

        lastLoadedState = targetState
        pendingEntries = nil
        pendingFolderContext = nil
        pendingForce = false
        setEntriesLoadCountForTesting += 1

        if let existing = sizeCancellationToken {
            existing.cancel()
            backgroundTaskCancelCountForTesting += 1
            sizeCancellationToken = nil
        }
        sizeTask?.cancel()
        sizeTask = nil
        cancelRemoteSizeCalculation()
        cancelFolderInsightsWork()
        let token = UUID()
        sizeToken = token
        currentEntries = entries
        currentFolderContext = effectiveFolderContext

        guard !entries.isEmpty else {
            clearMarkdownPreviewState()
            setHeaderVisible(false)
            titleLabel.stringValue = GotooL10n.text("preview.title.inspector", defaultValue: "Inspector")
            titleLabel.toolTip = nil
            subtitleLabel.stringValue = GotooL10n.text("preview.empty.noSelection", defaultValue: "No Selection")
            headerIcon.image = NSImage(systemSymbolName: "doc.text.magnifyingglass", accessibilityDescription: nil)
            previewSurface.clear()
            previewSurface.isHidden = true
            folderTreeView.clear()
            folderTreeView.isHidden = true
            stopLazyProgressSpinner()
            lazyPreviewBox.isHidden = true
            if let folderContext {
                emptyPreviewBox.isHidden = true
                folderInsightsView.isHidden = false
                folderInsightsView.setCompactIconOnly(isCompactInspector)
                let immediate = FolderInsightsService.buildImmediateSnapshot(for: folderContext)
                folderInsightsView.display(snapshot: immediate)
                if folderContext.isLocalFolder {
                    let insightsToken = folderInsightsToken
                    folderInsightsTaskSpawnCountForTesting += 1
                    folderInsightsTask = Task { @MainActor [weak self] in
                        let enriched = await FolderInsightsService.computeEnrichedSnapshot(for: folderContext)
                        guard let self,
                            !Task.isCancelled,
                            self.folderInsightsToken == insightsToken,
                            self.currentEntries.isEmpty,
                            let enriched
                        else {
                            return
                        }
                        self.folderInsightsTask = nil
                        self.folderInsightsView.display(snapshot: enriched)
                    }
                }
            } else {
                folderInsightsView.clear()
                folderInsightsView.isHidden = true
                emptyPreviewBox.isHidden = false
            }
            for row in prioritizedMetaRows {
                setMetaRow(row, dataVisible: false)
            }
            refreshAdaptiveVerticalLayout()
            updateTagBarEnabled(false)
            shareBtn.isEnabled = false
            quickActionsBtn.isEnabled = false
            hashBtn.isEnabled = false
            hexBtn.isEnabled = false
            isHexModeEnabled = false
            hexBtn.isToggledOn = false
            similarBtn.isEnabled = false
            return
        }

        setHeaderVisible(true)
        emptyPreviewBox.isHidden = true
        folderInsightsView.isHidden = true
        updateTagBarEnabled(!FileService.localFileURLs(from: entries).isEmpty)

        let useTransparentPreviewCard = (entries.count == 1 && entries[0].isDirectory)
        quickLookContainer.backgroundColor = useTransparentPreviewCard ? .clear : AppState.shared.resolvedTheme.surfaceBackground

        if entries.count > 1 {
            clearMarkdownPreviewState()
            titleLabel.stringValue = String(
                format: GotooL10n.text("preview.multiSelect.titleFormat", defaultValue: "%lld items selected"),
                Int64(entries.count)
            )
            titleLabel.toolTip = nil
            let dirs = entries.filter(\.isDirectory).count
            let files = entries.count - dirs
            subtitleLabel.stringValue = String(
                format: GotooL10n.text("preview.multiSelect.subtitleFormat", defaultValue: "%lld folders · %lld files"),
                Int64(dirs),
                Int64(files)
            )
            headerIcon.image = NSImage(systemSymbolName: "square.stack.fill", accessibilityDescription: nil)
            previewSurface.isHidden = false
            previewSurface.showFallbackImage(NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil))
            folderTreeView.clear()
            folderTreeView.isHidden = true
            stopLazyProgressSpinner()
            lazyPreviewBox.isHidden = true
            let knownBytes = entries.compactMap(\.fileSize).reduce(0, +)
            kindRow.setValue(GotooL10n.text("preview.multiSelect.kind", defaultValue: "Multiple Selection"))
            setMetaRow(kindRow, dataVisible: true)
            setMetaRow(tagsRow, dataVisible: false)
            sizeRow.setValue(FileSizeFormatter.formatSystem(knownBytes))
            setMetaRow(sizeRow, dataVisible: true)
            setMetaRow(availabilityRow, dataVisible: false)
            setMetaRow(sizeOnDiskRow, dataVisible: false)
            setMetaRow(dimsRow, dataVisible: false)
            hideAllRichMetaRows()
            setMetaRow(permRow, dataVisible: false)
            modifiedRow.setValue("—")
            setMetaRow(modifiedRow, dataVisible: true)
            createdRow.setValue("—")
            setMetaRow(createdRow, dataVisible: true)
            pathRow.setValue(entries[0].parent.map { Self.displayPath(for: $0) } ?? "—")
            setMetaRow(pathRow, dataVisible: true)
            refreshAdaptiveVerticalLayout()
            let hasLocalMaterialized = !QuickActionsService.localMaterializedURLs(from: entries).isEmpty
            shareBtn.isEnabled = hasLocalMaterialized
            quickActionsBtn.isEnabled = hasLocalMaterialized
            hashBtn.isEnabled = entries.contains(where: \.isHashableItem)
            hexBtn.isEnabled = false
            isHexModeEnabled = false
            hexBtn.isToggledOn = false
            similarBtn.isEnabled = false
            return
        }

        let entry = entries[0]
        if !entry.isRemote, let scheme = entry.url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            let webTitle = entry.name.isEmpty ? (entry.url.host ?? entry.url.absoluteString) : entry.name
            titleLabel.stringValue = webTitle
            titleLabel.toolTip = webTitle
            subtitleLabel.stringValue = entry.url.host ?? entry.url.absoluteString
            headerIcon.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
            kindRow.setValue(GotooL10n.text("preview.webLink.kind", defaultValue: "Web Link"))
            setMetaRow(kindRow, dataVisible: true)
            setMetaRow(tagsRow, dataVisible: false)
            setMetaRow(sizeRow, dataVisible: false)
            setMetaRow(availabilityRow, dataVisible: false)
            setMetaRow(sizeOnDiskRow, dataVisible: false)
            setMetaRow(permRow, dataVisible: false)
            setMetaRow(dimsRow, dataVisible: false)
            hideAllRichMetaRows()
            modifiedRow.setValue(entry.formattedDate)
            setMetaRow(modifiedRow, dataVisible: true)
            createdRow.setValue(entry.formattedCreatedDate)
            setMetaRow(createdRow, dataVisible: false)
            pathRow.setValue(entry.url.absoluteString)
            setMetaRow(pathRow, dataVisible: true)

            hashBtn.isEnabled = false
            hexBtn.isEnabled = false
            isHexModeEnabled = false
            hexBtn.isToggledOn = false
            similarBtn.isEnabled = false
            codeCard.isHidden = true
            folderTreeView.clear()
            folderTreeView.isHidden = true

            let cachedPreviewPath = cachedWebPreviewImagePath(for: entry.url)
            if let imgPath = cachedPreviewPath, let img = NSImage(contentsOfFile: imgPath) {
                previewSurface.isHidden = false
                previewSurface.showFallbackImage(img)
                stopLazyProgressSpinner()
                lazyPreviewBox.isHidden = true
            } else {
                previewSurface.clear()
                previewSurface.isHidden = true
                stopLazyProgressSpinner()
                lazyPreviewBox.isHidden = false
                lazyCloudIcon.isHidden = false
                lazyCloudIcon.contentTintColor = AppState.shared.resolvedTheme.inkSecondary
                lazyCloudIcon.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
                lazyStatusLabel.textColor = AppState.shared.resolvedTheme.inkSecondary
                lazyStatusLabel.stringValue = entry.url.host ?? entry.url.absoluteString
                downloadPreviewBtn.isHidden = true
                calculateRemoteSizeBtn.isHidden = true
                openWebLinkBtn.isHidden = false
                lazyPreviewScrollView.documentView?.scroll(.zero)
            }
            refreshAdaptiveVerticalLayout()
            syncLazyPreviewDocumentSize()
            return
        }

        openWebLinkBtn.isHidden = true
        titleLabel.stringValue = entry.name
        titleLabel.toolTip = entry.name
        subtitleLabel.stringValue = entry.localizedKind
        headerIcon.image = ThumbnailService.shared.immediateIcon(for: entry, size: 28)

        kindRow.setValue(entry.localizedKind)
        setMetaRow(kindRow, dataVisible: true)
        if entry.tagNames.isEmpty {
            setMetaRow(tagsRow, dataVisible: false)
        } else {
            tagsRow.setValue(entry.tagNames.joined(separator: "、"))
            setMetaRow(tagsRow, dataVisible: true)
        }
        modifiedRow.setValue(entry.formattedDate)
        setMetaRow(modifiedRow, dataVisible: true)
        createdRow.setValue(entry.formattedCreatedDate)
        setMetaRow(createdRow, dataVisible: true)
        pathRow.setValue(Self.displayPath(for: entry.url))
        setMetaRow(pathRow, dataVisible: true)
        setMetaRow(sizeRow, dataVisible: true)

        let showCloudMeta = (entry.cloudSyncState != nil || entry.isRemote)
        if showCloudMeta {
            availabilityRow.setValue(entry.availabilityText)
            sizeOnDiskRow.setValue(entry.formattedSizeOnDisk)
            setMetaRow(availabilityRow, dataVisible: true)
            setMetaRow(sizeOnDiskRow, dataVisible: true)
        } else {
            setMetaRow(availabilityRow, dataVisible: false)
            setMetaRow(sizeOnDiskRow, dataVisible: false)
        }

        setMetaRow(permRow, dataVisible: false)
        setMetaRow(dimsRow, dataVisible: false)
        hideAllRichMetaRows()

        let isUncachedCloudOrRemote = (localMaterializedURL == nil)

        let isLocalMaterialized = QuickActionsService.isLocalMaterializedEntry(entry)
        let canInspectHex =
            !entry.isDirectory
            && !entry.isEffectiveFolder
            && !entry.isSymlink
            && localMaterializedURL != nil
            && (localMaterializedURL?.isFileURL == true)
        shareBtn.isEnabled = isLocalMaterialized
        quickActionsBtn.isEnabled = isLocalMaterialized
        hashBtn.isEnabled = entry.isHashableItem
        hexBtn.isEnabled = canInspectHex
        if !canInspectHex {
            isHexModeEnabled = false
            hexBtn.isToggledOn = false
        }
        similarBtn.isEnabled = !entry.isDirectory && !entry.isRemote

        if entry.isDirectory {
            sizeRow.setValue(
                entry.isRemote
                    ? "—"
                    : GotooL10n.text("preview.size.calculating", defaultValue: "Calculating…")
            )
        } else {
            sizeRow.setValue(entry.formattedSize)
        }

        // 先显示缩略图/图标占位，同时后台异步提取尺寸、权限与文本片段，避免快速切换阻塞主线程
        clearMarkdownPreviewState()
        codeCard.isHidden = true
        if isUncachedCloudOrRemote {
            previewSurface.clear()
            previewSurface.isHidden = true
            folderTreeView.clear()
            folderTreeView.isHidden = true
            lazyPreviewBox.isHidden = false
            let maxPreviewBytes: Int64 = 8 * 1024 * 1024
            if entry.isDirectory {
                let canCalculateRemoteSize =
                    entry.isRemote
                    && !entry.isArchiveMember
                    && !CloudLocationURL.isCloudURL(entry.url)
                stopLazyProgressSpinner()
                lazyCloudIcon.isHidden = false
                lazyCloudIcon.contentTintColor = AppState.shared.resolvedTheme.inkSecondary
                lazyCloudIcon.image = NSImage(
                    systemSymbolName: "icloud",
                    accessibilityDescription: GotooL10n.text("preview.cloud.folderA11y", defaultValue: "Cloud folder")
                )
                lazyStatusLabel.textColor = AppState.shared.resolvedTheme.inkSecondary
                lazyStatusLabel.stringValue =
                    canCalculateRemoteSize
                    ? GotooL10n.text("preview.remoteSize.folderPrompt", defaultValue: "Remote folder — double-click to open")
                    : GotooL10n.text("preview.cloud.folderPrompt", defaultValue: "Cloud folder — double-click to view contents")
                downloadPreviewBtn.isHidden = true
                calculateRemoteSizeBtn.isHidden = !canCalculateRemoteSize
                syncCalculateRemoteSizeButtonState()
            } else if entry.isGoogleWorkspaceDoc || (entry.fileSize ?? 0) <= maxPreviewBytes {
                downloadPreviewBtn.isHidden = false
                calculateRemoteSizeBtn.isHidden = true
                applyLazyDownloadUIState(for: entry)
            } else {
                stopLazyProgressSpinner()
                lazyCloudIcon.isHidden = false
                lazyCloudIcon.contentTintColor = AppState.shared.resolvedTheme.inkSecondary
                lazyCloudIcon.image = NSImage(
                    systemSymbolName: "exclamationmark.icloud",
                    accessibilityDescription: GotooL10n.text("preview.cloud.largeFileA11y", defaultValue: "Large file")
                )
                lazyStatusLabel.textColor = AppState.shared.resolvedTheme.inkSecondary
                lazyStatusLabel.stringValue = GotooL10n.text(
                    "preview.cloud.largeFilePrompt",
                    defaultValue: "File is too large to preview — double-click or right-click to download"
                )
                downloadPreviewBtn.isHidden = true
                calculateRemoteSizeBtn.isHidden = true
            }
            lazyPreviewScrollView.documentView?.scroll(.zero)
            refreshAdaptiveVerticalLayout()
            syncLazyPreviewDocumentSize()
            return
        }

        remoteDownloadStates.removeValue(forKey: entry.id)
        stopLazyProgressSpinner()
        lazyPreviewBox.isHidden = true
        let previewURL = localMaterializedURL ?? entry.url
        let showFolderTree =
            entry.isEffectiveFolder
            && !entry.isRemote
            && !entry.isArchiveMember
            && !entry.isSymlink
            && FolderPreviewTreeService.isEligibleFolder(at: previewURL)

        let isMarkdown = !entry.isDirectory && MarkdownDocumentService.isMarkdownFile(for: previewURL)
        let likelyText = !entry.isDirectory && !isMarkdown && FileService.isLikelyTextPreview(for: previewURL)
        previewSurface.disableLiveQuickLookView = disableLiveQuickLookView
        if showFolderTree {
            previewSurface.clear()
            previewSurface.isHidden = true
            folderTreeView.isHidden = false
            folderTreeView.showLoading(for: previewURL)
        } else if isHexModeEnabled && canInspectHex {
            folderTreeView.clear()
            folderTreeView.isHidden = true
            codeCard.isHidden = true
            previewSurface.isHidden = false
            previewSurface.setHexCompactRows(isCompactInspector)
            let targetEntryID = entry.id
            if !previewSurface.displayHex(
                for: entry,
                onLoadFailure: { [weak self] in
                    guard let self, self.currentEntries.first?.id == targetEntryID else { return }
                    self.isHexModeEnabled = false
                    self.hexBtn.isToggledOn = false
                }
            ) {
                isHexModeEnabled = false
                hexBtn.isToggledOn = false
            }
        } else {
            folderTreeView.clear()
            folderTreeView.isHidden = true
            previewSurface.isHidden = false
            if isMarkdown {
                previewSurface.showFallbackImage(ThumbnailService.shared.immediateIcon(for: entry, size: 128))
            } else {
                previewSurface.display(entry: entry)
            }
        }
        refreshAdaptiveVerticalLayout()

        let cancelToken = CancellationToken()
        sizeCancellationToken = cancelToken
        let entryID = entry.id
        let isRemote = entry.isRemote
        let isArchiveMember = entry.isArchiveMember
        let isDirectory = entry.isDirectory
        let isPackage = entry.isPackage
        let isImage = entry.isImage
        let showHidden = AppState.shared.settings.showHiddenFiles
        backgroundTaskSpawnCountForTesting += 1
        if isDirectory && !isRemote {
            directoryScanCountForTesting += 1
        }
        sizeTask = Task { @MainActor [weak self] in
            async let metaTask:
                (
                    posix: Int?,
                    snippet: (text: String, lineCount: Int, truncated: Bool)?,
                    markdownDoc: MarkdownLoadedDocument?
                ) = Task.detached(priority: .userInitiated) {
                    if cancelToken.isCancelled || Task.isCancelled {
                        return (nil, nil, nil)
                    }
                    let posix = !isRemote ? FileService.readPOSIXPermissions(for: previewURL) : nil
                    if isMarkdown {
                        let mdDoc = try? MarkdownDocumentService.loadDocument(from: previewURL)
                        return (posix, nil, mdDoc)
                    }
                    let snippet = !isDirectory ? FileService.readTextSnippet(for: previewURL) : nil
                    return (posix, snippet, nil)
                }.value

            async let richMetaTask: RichFileMetadata = Task.detached(priority: .userInitiated) {
                guard !isRemote && !isArchiveMember else { return .empty }
                return await RichMetadataService.extract(
                    for: previewURL,
                    isDirectory: isDirectory,
                    isPackage: isPackage,
                    isImage: isImage,
                    isCancelled: { cancelToken.isCancelled }
                )
            }.value

            async let folderTreeTask: FolderPreviewTreeSnapshot? =
                showFolderTree
                ? FolderPreviewTreeService.shared.tree(for: previewURL, showHidden: showHidden)
                : nil

            let dirStats: DirectorySizeResult? =
                (isDirectory && !isRemote)
                ? await DirectorySizeCache.shared.size(for: previewURL)
                : nil
            let meta = await metaTask
            let richMeta = await richMetaTask
            let folderTree = await folderTreeTask

            guard let self, !cancelToken.isCancelled, !Task.isCancelled, self.sizeToken == token, self.currentEntries.first?.id == entryID else {
                return
            }
            if self.sizeCancellationToken === cancelToken {
                self.sizeCancellationToken = nil
            }
            self.sizeTask = nil
            var metaVisibilityChanged = false
            if let posix = meta.posix {
                self.permRow.setValue(FileService.formatPOSIXPermissions(posix))
                self.setMetaRow(self.permRow, dataVisible: true)
                metaVisibilityChanged = true
            }
            if self.applyRichMetadata(richMeta) {
                metaVisibilityChanged = true
            }
            if metaVisibilityChanged {
                self.refreshAdaptiveVerticalLayout()
            }
            if let dirStats {
                let sizeTxt = FileSizeFormatter.formatSystem(dirStats.bytes)
                self.sizeRow.setValue(
                    String(
                        format: GotooL10n.text("preview.size.folderWithCountFormat", defaultValue: "%@ (%lld items)"),
                        sizeTxt,
                        Int64(dirStats.itemCount)
                    )
                )
            } else if isDirectory && !isRemote {
                self.sizeRow.setValue("—")
            }
            if self.isHexModeEnabled {
                return
            }
            if showFolderTree {
                if let folderTree {
                    self.folderTreeView.display(snapshot: folderTree)
                } else {
                    self.folderTreeView.clear()
                    self.folderTreeView.isHidden = true
                    self.previewSurface.isHidden = false
                    self.previewSurface.display(entry: entry)
                }
            } else if let markdownDoc = meta.markdownDoc {
                self.presentMarkdownDocument(markdownDoc)
            } else {
                self.clearMarkdownPreviewState()
                self.codeCard.isHidden = true
                self.previewSurface.isHidden = false
                self.previewSurface.applyTextSnippet(meta.snippet, fallbackURL: previewURL, likelyText: (likelyText || isMarkdown) && !isDirectory)
            }
        }
    }

    private func applyRichMetadata(_ meta: RichFileMetadata) -> Bool {
        var changed = false

        func apply(_ row: MetaRowView, value: String?) {
            if let value, !value.isEmpty {
                row.setValue(value)
                setMetaRow(row, dataVisible: true)
                changed = true
            }
        }

        apply(dimsRow, value: meta.imageSummary ?? meta.imageDimensions)
        apply(cameraRow, value: meta.cameraModel)
        apply(lensRow, value: meta.lensModel)
        apply(colorProfileRow, value: meta.colorProfile)
        apply(capturedRow, value: meta.formattedCaptureDate)

        if let pages = meta.pdfPageCount {
            apply(pdfPagesRow, value: "\(pages)")
        }
        apply(pdfTitleRow, value: meta.pdfTitle)
        apply(pdfAuthorRow, value: meta.pdfAuthor)
        apply(pdfCreatorRow, value: meta.pdfCreator)

        apply(videoDurationRow, value: meta.formattedVideoDuration)
        apply(videoResolutionRow, value: meta.formattedVideoResolution)
        apply(videoFrameRateRow, value: meta.formattedVideoFrameRate)

        apply(textStatsRow, value: meta.formattedTextStats)
        apply(appVersionRow, value: meta.formattedAppVersion)
        apply(whereFromRow, value: meta.whereFrom)
        apply(quarantineRow, value: meta.quarantineSummary)
        apply(xattrCountRow, value: meta.formattedExtendedAttributeCount)

        return changed
    }

    private func clearMarkdownPreviewState() {
        markdownOutlinePopover?.close()
        markdownOutlinePopover = nil
        activeMarkdownDocument = nil
        activeMarkdownHeadings = []
        isShowingMarkdownSource = false
        markdownSourceToggleBtn.isToggledOn = false
        markdownHeaderControls.isHidden = true
    }

    private func presentMarkdownDocument(_ document: MarkdownLoadedDocument) {
        activeMarkdownDocument = document
        isShowingMarkdownSource = false
        markdownSourceToggleBtn.isToggledOn = false
        markdownHeaderControls.isHidden = false
        previewSurface.clear()
        previewSurface.isHidden = true
        codeCard.isHidden = false
        if codeScroll.documentView !== markdownTextView {
            codeScroll.documentView = markdownTextView
        }
        renderActiveMarkdown()
    }

    private func renderActiveMarkdown() {
        guard let document = activeMarkdownDocument else { return }
        let theme = AppState.shared.resolvedTheme
        let scale = DesignTokens.typography(for: inspectorTypographyTier)
        let notice =
            document.isTruncatedLargeFile
            ? MarkdownDocumentService.largeFileNotice(fileSizeBytes: document.fileSizeBytes)
            : nil
        let rendered = MarkdownDocumentService.render(
            document.text,
            theme: theme,
            baseFontSize: max(11.0, scale.bodySize - 1.0),
            largeFileNotice: notice
        )
        activeMarkdownHeadings = rendered.headings
        markdownOutlineBtn.isEnabled = !activeMarkdownHeadings.isEmpty

        if document.isTruncatedLargeFile {
            codeHeaderLabel.stringValue = GotooL10n.text(
                "markdown.inspector.header.truncated",
                defaultValue: "Markdown · Read-only (> 5 MB)"
            )
        } else {
            codeHeaderLabel.stringValue = String(
                format: GotooL10n.text(
                    "markdown.inspector.header.lines",
                    defaultValue: "Markdown · %d lines"
                ),
                document.lineCount
            )
        }

        if isShowingMarkdownSource {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 2.0
            let attrs: [NSAttributedString.Key: Any] = [
                .font: scale.codeFont,
                .foregroundColor: theme.inkPrimary,
                .paragraphStyle: style,
            ]
            markdownTextView.textStorage?.setAttributedString(NSAttributedString(string: document.text, attributes: attrs))
        } else {
            markdownTextView.textStorage?.setAttributedString(rendered.attributedString)
        }
        syncCodeDocumentSize()
    }

    @objc
    private func actToggleMarkdownSource() {
        guard activeMarkdownDocument != nil else { return }
        isShowingMarkdownSource.toggle()
        markdownSourceToggleBtn.isToggledOn = isShowingMarkdownSource
        renderActiveMarkdown()
    }

    @objc
    private func actShowMarkdownOutline() {
        guard !activeMarkdownHeadings.isEmpty else { return }
        if let existing = markdownOutlinePopover, existing.isShown {
            existing.close()
            markdownOutlinePopover = nil
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        let controller = MarkdownOutlinePopoverController(headings: activeMarkdownHeadings) { [weak self] index in
            self?.jumpToMarkdownHeading(at: index)
            self?.markdownOutlinePopover?.close()
            self?.markdownOutlinePopover = nil
        }
        popover.contentViewController = controller
        popover.show(relativeTo: markdownOutlineBtn.bounds, of: markdownOutlineBtn, preferredEdge: .minY)
        markdownOutlinePopover = popover
    }

    @objc
    private func actOpenMarkdownEditor() {
        guard let url = activeMarkdownDocument?.url else { return }
        onOpenMarkdownEditor?(url)
    }

    private func jumpToMarkdownHeading(at index: Int) {
        guard index >= 0 && index < activeMarkdownHeadings.count else { return }
        let heading = activeMarkdownHeadings[index]
        let targetRange = isShowingMarkdownSource ? heading.sourceRange : heading.renderedRange
        let textLen = (markdownTextView.string as NSString).length
        guard textLen > 0 else { return }
        let loc = min(targetRange.location, max(0, textLen - 1))
        let len = min(targetRange.length, max(0, textLen - loc))
        let clamped = NSRange(location: loc, length: len)
        markdownTextView.scrollRangeToVisible(clamped)
        if window?.isVisible == true {
            markdownTextView.showFindIndicator(for: clamped)
        }
    }

    private func resolvedLocalMaterializedURL(for entry: FileEntry) -> URL? {
        if let provided = materializedLocalURLProvider?(entry) {
            return provided
        }
        return InlineQuickLookSurface.resolvedLocalMaterializedURL(for: entry)
    }

    private func stopLazyProgressSpinner() {
        lazyProgressSpinner.stopAnimation(nil)
        lazyProgressSpinner.isHidden = true
    }

    private func applyLazyDownloadUIState(for entry: FileEntry) {
        let theme = AppState.shared.resolvedTheme
        let state = remoteDownloadState(for: entry.id)
        switch state {
        case .idle:
            stopLazyProgressSpinner()
            lazyCloudIcon.isHidden = false
            lazyCloudIcon.contentTintColor = theme.inkSecondary
            lazyCloudIcon.image = NSImage(
                systemSymbolName: "icloud.and.arrow.down",
                accessibilityDescription: GotooL10n.text("preview.cloud.fileA11y", defaultValue: "Cloud file")
            )
            lazyStatusLabel.textColor = theme.inkSecondary
            lazyStatusLabel.stringValue = Self.idleDownloadStatus
            downloadPreviewBtn.isEnabled = true
            downloadPreviewBtn.title = Self.idleDownloadTitle
            downloadPreviewBtn.symbolName = "icloud.and.arrow.down"
            downloadPreviewBtn.toolTip = Self.idleDownloadTooltip
            downloadPreviewBtn.setAccessibilityLabel(Self.idleDownloadTooltip)
        case .downloading(let progress):
            lazyCloudIcon.isHidden = true
            lazyProgressSpinner.isHidden = false
            lazyProgressSpinner.startAnimation(nil)
            lazyStatusLabel.textColor = theme.inkSecondary
            if let progress {
                let percent = Int((min(max(progress, 0), 1) * 100).rounded())
                lazyStatusLabel.stringValue = String(
                    format: GotooL10n.text(
                        "preview.download.downloadingPercent",
                        defaultValue: "Downloading preview… %d%%"
                    ),
                    percent
                )
            } else {
                lazyStatusLabel.stringValue = GotooL10n.text(
                    "preview.download.downloading",
                    defaultValue: "Downloading preview…"
                )
            }
            downloadPreviewBtn.isEnabled = false
            downloadPreviewBtn.title = GotooL10n.text(
                "preview.download.button.downloading",
                defaultValue: "Downloading…"
            )
            downloadPreviewBtn.symbolName = "arrow.down.circle"
            let downloadingTip = GotooL10n.text(
                "preview.download.tooltip.downloading",
                defaultValue: "Downloading preview…"
            )
            downloadPreviewBtn.toolTip = downloadingTip
            downloadPreviewBtn.setAccessibilityLabel(downloadingTip)
        case .failed(let message):
            stopLazyProgressSpinner()
            lazyCloudIcon.isHidden = false
            lazyCloudIcon.contentTintColor = theme.danger
            lazyCloudIcon.image = NSImage(
                systemSymbolName: "exclamationmark.triangle",
                accessibilityDescription: GotooL10n.text(
                    "preview.download.error.iconA11y",
                    defaultValue: "Preview download failed"
                )
            )
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            lazyStatusLabel.textColor = theme.danger
            lazyStatusLabel.stringValue =
                trimmed.isEmpty
                ? GotooL10n.text(
                    "preview.download.error.generic",
                    defaultValue: "Preview download failed. Click to retry."
                )
                : trimmed
            downloadPreviewBtn.isEnabled = true
            downloadPreviewBtn.title = GotooL10n.text(
                "preview.download.button.retry",
                defaultValue: "Retry Download"
            )
            downloadPreviewBtn.symbolName = "arrow.clockwise"
            let retryTip = GotooL10n.text(
                "preview.download.tooltip.retry",
                defaultValue: "Retry downloading preview (≤ 8 MB)"
            )
            downloadPreviewBtn.toolTip = retryTip
            downloadPreviewBtn.setAccessibilityLabel(retryTip)
        }
        downloadPreviewBtn.invalidateIntrinsicContentSize()
        downloadPreviewBtn.needsDisplay = true
    }

    private static func displayPath(for url: URL) -> String {
        guard url.isFileURL else { return url.absoluteString }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    private func updateTagBarEnabled(_ enabled: Bool) {
        let isDark = AppState.shared.resolvedTheme.isDark
        let dotAlpha: CGFloat = enabled ? 1.0 : (isDark ? 0.36 : 0.48)
        let localEntries = currentEntries.filter { !$0.isRemote && $0.url.isFileURL }
        let hasAnyTags = localEntries.contains { !$0.tagNames.isEmpty }
        for pair in dotButtons {
            let state = enabled ? FileService.tagState(for: pair.name, in: localEntries) : .off
            pair.button.isEnabled = enabled
            pair.button.alphaValue = dotAlpha
            pair.button.tagSelectionState = state
            pair.button.tagRingColor = pair.color
            switch state {
            case .on:
                pair.button.setAccessibilityValue(GotooL10n.text("tag.state.selected", defaultValue: "Selected"))
            case .mixed:
                pair.button.setAccessibilityValue(GotooL10n.text("tag.state.mixed", defaultValue: "Partially selected"))
            case .off:
                pair.button.setAccessibilityValue(GotooL10n.text("tag.state.unselected", defaultValue: "Not selected"))
            }
        }
        let common = enabled ? FileService.commonTagNames(in: localEntries) : []
        previousCommonTags = common
        tagTokenField.isEnabled = enabled
        tagTokenField.setTags(common)
        clearTagBtn.isEnabled = enabled
        clearTagBtn.isHidden = !enabled
        clearTagBtn.alphaValue = (enabled && hasAnyTags) ? 1.0 : (isDark ? 0.45 : 0.56)
    }

    private func refreshTagButtonsAppearance(compact: Bool? = nil) {
        let isCompact = compact ?? isCompactInspector
        let theme = AppState.shared.resolvedTheme
        let showTextCue = theme.differentiateWithoutColor
        tagBar.spacing = isCompact ? 0 : 2
        let iconSize: CGFloat = isCompact ? (showTextCue ? 9.5 : 11) : (showTextCue ? 10.5 : 12.5)
        let textFont = DesignTokens.fontMicro(isCompact ? 9 : 9.5)
        for pair in dotButtons {
            let symbolName = FileService.finderTagSymbolName(for: pair.name)
            let a11yLabel = FileService.finderTagAccessibilityLabel(for: pair.name)
            if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: a11yLabel) {
                let cfg = NSImage.SymbolConfiguration(pointSize: iconSize, weight: .medium)
                let configured = img.withSymbolConfiguration(cfg) ?? img
                configured.isTemplate = true
                pair.button.image = configured
            }
            pair.button.contentTintColor = pair.color
            pair.button.toolTip = pair.name
            pair.button.setAccessibilityLabel(a11yLabel)
            if showTextCue {
                let shortText = FileService.finderTagShortLabel(for: pair.name)
                pair.button.imagePosition = .imageLeading
                pair.button.font = textFont
                pair.button.attributedTitle = NSAttributedString(
                    string: shortText,
                    attributes: [
                        .font: textFont,
                        .foregroundColor: theme.inkPrimary,
                    ]
                )
            } else {
                pair.button.imagePosition = .imageOnly
                pair.button.attributedTitle = NSAttributedString(string: "")
                pair.button.title = ""
            }
            pair.button.invalidateIntrinsicContentSize()
            pair.button.needsDisplay = true
        }
    }

    @objc private func tagClicked(_ sender: NSButton) {
        guard !currentEntries.isEmpty, let name = sender.identifier?.rawValue else { return }
        onSetTag?(currentEntries, name)
    }

    @objc private func clearTagsClicked() {
        guard currentEntries.contains(where: { !$0.isRemote && $0.url.isFileURL && !$0.tagNames.isEmpty }) else {
            return
        }
        onSetTag?(currentEntries, nil)
    }

    @objc private func actShare() {
        guard !currentEntries.isEmpty else { return }
        onShare?(currentEntries, shareBtn)
    }
    @objc private func actQuickActions() {
        guard !currentEntries.isEmpty else { return }
        onQuickActions?(currentEntries, quickActionsBtn)
    }
    @objc private func actHash() {
        if let onCalculateHashes {
            onCalculateHashes(currentEntries)
        } else if let first = currentEntries.first {
            onCalculateHash?(first)
        }
    }
    @objc private func actSimilar() { if let first = currentEntries.first { onFindSimilar?(first) } }

    public func setHexModeEnabled(_ enabled: Bool) {
        guard currentEntries.count == 1, let entry = currentEntries.first else {
            isHexModeEnabled = false
            hexBtn.isToggledOn = false
            return
        }
        let localURL = resolvedLocalMaterializedURL(for: entry)
        let canInspectHex = !entry.isDirectory && !entry.isEffectiveFolder && !entry.isSymlink && localURL != nil && (localURL?.isFileURL == true)
        guard canInspectHex else {
            isHexModeEnabled = false
            hexBtn.isToggledOn = false
            return
        }
        isHexModeEnabled = enabled
        hexBtn.isToggledOn = enabled
        if enabled {
            clearMarkdownPreviewState()
            codeCard.isHidden = true
            folderTreeView.clear()
            folderTreeView.isHidden = true
            lazyPreviewBox.isHidden = true
            previewSurface.isHidden = false
            previewSurface.setHexCompactRows(isCompactInspector)
            let targetEntryID = entry.id
            if !previewSurface.displayHex(
                for: entry,
                onLoadFailure: { [weak self] in
                    guard let self, self.currentEntries.first?.id == targetEntryID else { return }
                    self.isHexModeEnabled = false
                    self.hexBtn.isToggledOn = false
                }
            ) {
                isHexModeEnabled = false
                hexBtn.isToggledOn = false
            }
            refreshAdaptiveVerticalLayout()
        } else {
            setEntries(currentEntries, force: true)
        }
    }

    @objc private func actToggleHex() {
        setHexModeEnabled(!isHexModeEnabled)
    }
    @objc private func actDownloadForPreview() {
        guard currentEntries.count == 1, let first = currentEntries.first else { return }
        if case .downloading = remoteDownloadState(for: first.id) {
            return
        }
        setRemoteDownloadState(.downloading(progress: nil), for: first.id)
        onDownloadForPreview?(first)
    }

    private func actOpenInfoForExtendedAttributes() {
        guard !currentEntries.isEmpty else { return }
        if let onShowInfo {
            onShowInfo(currentEntries)
        } else if let mwc = window?.windowController as? MainWindowController {
            mwc.showInfoDialog(forEntries: currentEntries)
        }
    }

    private func cancelRemoteSizeCalculation() {
        remoteSizeTask?.cancel()
        remoteSizeTask = nil
        if isCalculatingRemoteSize {
            isCalculatingRemoteSize = false
            syncCalculateRemoteSizeButtonState()
        }
    }

    private func syncCalculateRemoteSizeButtonState() {
        if isCalculatingRemoteSize {
            calculateRemoteSizeBtn.title = GotooL10n.text("remoteSize.action.cancel", defaultValue: "Cancel")
            calculateRemoteSizeBtn.symbolName = "xmark"
            let cancelTip = GotooL10n.text("remoteSize.tooltip.cancel", defaultValue: "Cancel remote folder size calculation")
            calculateRemoteSizeBtn.toolTip = cancelTip
            calculateRemoteSizeBtn.setAccessibilityLabel(cancelTip)
        } else {
            calculateRemoteSizeBtn.title = GotooL10n.text("preview.remoteSize.calculate", defaultValue: "Calculate Size")
            calculateRemoteSizeBtn.symbolName = "arrow.clockwise"
            let calcTip = GotooL10n.text("preview.remoteSize.tooltip", defaultValue: "Calculate remote folder size")
            calculateRemoteSizeBtn.toolTip = calcTip
            calculateRemoteSizeBtn.setAccessibilityLabel(calcTip)
        }
        calculateRemoteSizeBtn.invalidateIntrinsicContentSize()
        calculateRemoteSizeBtn.needsDisplay = true
    }

    @objc private func actCalculateRemoteSize() {
        if isCalculatingRemoteSize {
            cancelRemoteSizeCalculation()
            sizeRow.setValue("—")
            lazyStatusLabel.stringValue = GotooL10n.text(
                "remoteSize.error.cancelled",
                defaultValue: "Remote folder size calculation was cancelled"
            )
            syncLazyPreviewDocumentSize()
            announcementService.announceRemoteFolderSize(
                .cancelled,
                element: window ?? lazyStatusLabel
            )
            return
        }

        guard let entry = currentEntries.first,
            entry.isDirectory,
            entry.isRemote,
            !entry.isArchiveMember,
            let calculator = onCalculateRemoteDirectorySize
        else { return }

        remoteSizeTask?.cancel()
        isCalculatingRemoteSize = true
        let token = sizeToken
        let entryID = entry.id
        sizeRow.setValue(GotooL10n.text("remoteSize.status.calculating", defaultValue: "Calculating…"))
        lazyStatusLabel.stringValue = GotooL10n.text("preview.remoteSize.calculating", defaultValue: "Calculating remote folder size…")
        syncCalculateRemoteSizeButtonState()
        syncLazyPreviewDocumentSize()
        announcementService.announceRemoteFolderSize(
            .started,
            element: window ?? lazyStatusLabel
        )

        remoteSizeTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.sizeToken == token {
                    self.remoteSizeTask = nil
                    self.isCalculatingRemoteSize = false
                    self.syncCalculateRemoteSizeButtonState()
                }
            }
            let result = await calculator(entry)
            guard let self, !Task.isCancelled, self.sizeToken == token, self.currentEntries.first?.id == entryID else {
                return
            }
            switch result {
            case .success(let stats):
                let formatted = FileSizeFormatter.formatSystem(stats.bytes)
                if let itemCount = stats.itemCount {
                    self.sizeRow.setValue(
                        String(
                            format: GotooL10n.text("preview.remoteSize.resultWithItems", defaultValue: "%@ (%d items)"),
                            formatted,
                            itemCount
                        )
                    )
                } else {
                    self.sizeRow.setValue(formatted)
                }
                self.lazyStatusLabel.stringValue = GotooL10n.text(
                    "preview.remoteSize.folderPrompt",
                    defaultValue: "Remote folder — double-click to open"
                )
                self.syncLazyPreviewDocumentSize()
                self.announcementService.announceRemoteFolderSize(
                    .completed(formattedSize: formatted, itemCount: stats.itemCount),
                    element: self.window ?? self.lazyStatusLabel
                )
            case .failure(let err):
                self.sizeRow.setValue("—")
                self.lazyStatusLabel.stringValue = err.message
                self.syncLazyPreviewDocumentSize()
                self.announcementService.announceRemoteFolderSize(
                    .failed(message: err.message),
                    element: self.window ?? self.lazyStatusLabel
                )
            }
        }
    }

    @objc private func actOpenWebLink() {
        guard let first = currentEntries.first,
            let scheme = first.url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else { return }
        NSWorkspace.shared.open(first.url)
    }

    private func cachedWebPreviewImagePath(for url: URL) -> String? {
        let target = url.absoluteString
        for hub in AppState.shared.settings.projectHubs {
            if let item = hub.items.first(where: { $0.target == target }),
                let path = item.linkMetadata?.previewImagePath,
                FileManager.default.fileExists(atPath: path)
            {
                return path
            }
        }
        if let bm = AppState.shared.settings.bookmarks.first(where: { $0.webURL == target }),
            let path = bm.linkMetadata?.previewImagePath,
            FileManager.default.fileExists(atPath: path)
        {
            return path
        }
        return nil
    }
}

@MainActor
private final class MetaRowView: NSView {
    private let keyLabel = NSTextField(labelWithString: "")
    private let valLabel = NSTextField(labelWithString: "—")
    private let actionBtn = NSButton(frame: .zero)
    private let emphasizeWarning: Bool
    private var keyWidthConstraint: NSLayoutConstraint?
    private var valTrailingToEdgeConstraint: NSLayoutConstraint?
    private var valTrailingToActionConstraint: NSLayoutConstraint?
    private var actionRowMinHeightConstraint: NSLayoutConstraint?
    private var onAction: (() -> Void)?

    var valueFontSize: CGFloat { valLabel.font?.pointSize ?? 0 }
    var valueText: String { valLabel.stringValue }

    init(key: String, emphasizeWarning: Bool = false) {
        self.emphasizeWarning = emphasizeWarning
        super.init(frame: .zero)
        keyLabel.stringValue = key
        keyLabel.font = DesignTokens.fontSmall(11)
        keyLabel.setContentHuggingPriority(.required, for: .vertical)
        keyLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        valLabel.font = DesignTokens.fontMonoDigits(11)
        valLabel.lineBreakMode = .byTruncatingMiddle
        valLabel.usesSingleLineMode = true
        valLabel.cell?.truncatesLastVisibleLine = true
        valLabel.alignment = .right
        valLabel.isSelectable = true
        valLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        valLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        valLabel.setContentHuggingPriority(.required, for: .vertical)
        valLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        actionBtn.isBordered = false
        actionBtn.bezelStyle = .inline
        actionBtn.imagePosition = .imageOnly
        actionBtn.imageScaling = .scaleProportionallyDown
        actionBtn.isHidden = true
        actionBtn.target = self
        actionBtn.action = #selector(actionClicked)
        actionBtn.setContentHuggingPriority(.required, for: .horizontal)
        actionBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)

        keyLabel.translatesAutoresizingMaskIntoConstraints = false
        valLabel.translatesAutoresizingMaskIntoConstraints = false
        actionBtn.translatesAutoresizingMaskIntoConstraints = false
        addSubview(keyLabel)
        addSubview(valLabel)
        addSubview(actionBtn)
        let keyW = keyLabel.widthAnchor.constraint(equalToConstant: 56)
        keyWidthConstraint = keyW
        let valToEdge = valLabel.trailingAnchor.constraint(equalTo: trailingAnchor)
        let valToAction = valLabel.trailingAnchor.constraint(equalTo: actionBtn.leadingAnchor, constant: -2)
        valToAction.isActive = false
        let actionMinH = heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.minPointerTarget)
        actionMinH.isActive = false
        valTrailingToEdgeConstraint = valToEdge
        valTrailingToActionConstraint = valToAction
        actionRowMinHeightConstraint = actionMinH
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 14),
            keyLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            keyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            keyLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            keyLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            keyW,
            valLabel.leadingAnchor.constraint(equalTo: keyLabel.trailingAnchor, constant: 6),
            valToEdge,
            valLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            valLabel.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            valLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            actionBtn.trailingAnchor.constraint(equalTo: trailingAnchor),
            actionBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            actionBtn.widthAnchor.constraint(equalToConstant: DesignTokens.minPointerTarget),
            actionBtn.heightAnchor.constraint(equalToConstant: DesignTokens.minPointerTarget),
        ])
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setAction(symbolName: String, tooltip: String, accessibilityLabel: String, handler: @escaping () -> Void) {
        onAction = handler
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .regular)
            let configured = img.withSymbolConfiguration(cfg) ?? img
            configured.isTemplate = true
            actionBtn.image = configured
        }
        actionBtn.toolTip = tooltip
        actionBtn.setAccessibilityLabel(accessibilityLabel)
        actionBtn.isHidden = false
        valTrailingToEdgeConstraint?.isActive = false
        valTrailingToActionConstraint?.isActive = true
        actionRowMinHeightConstraint?.isActive = true
        applyTheme()
    }

    @objc private func actionClicked() {
        onAction?()
    }

    func applyTypography(_ scale: TypographyScale) {
        keyLabel.font = scale.metaFont
        valLabel.font = scale.metaMonoFont
        keyWidthConstraint?.constant = scale.inspectorMetaKeyWidth
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        keyLabel.textColor = theme.inkTertiary
        valLabel.textColor = emphasizeWarning ? theme.warning : theme.inkPrimary
        actionBtn.contentTintColor = emphasizeWarning ? theme.warning : theme.inkTertiary
    }

    func setValue(_ text: String) {
        valLabel.stringValue = text
    }
}

@MainActor
private final class FullWidthStackView: NSStackView {
    private var rowWidthConstraints: [ObjectIdentifier: NSLayoutConstraint] = [:]

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        installWidthConstraint(for: subview)
    }

    override func addArrangedSubview(_ view: NSView) {
        super.addArrangedSubview(view)
        if view.superview === self {
            installWidthConstraint(for: view)
        }
    }

    override func willRemoveSubview(_ subview: NSView) {
        if let constraint = rowWidthConstraints.removeValue(forKey: ObjectIdentifier(subview)) {
            constraint.isActive = false
        }
        super.willRemoveSubview(subview)
    }

    private func installWidthConstraint(for view: NSView) {
        guard arrangedSubviews.contains(view), view.superview === self else { return }
        let id = ObjectIdentifier(view)
        rowWidthConstraints[id]?.isActive = false
        let constraint = view.widthAnchor.constraint(equalTo: widthAnchor)
        constraint.isActive = true
        rowWidthConstraints[id] = constraint
    }
}

@MainActor
private final class MarkdownOutlinePopoverController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let headings: [MarkdownHeadingItem]
    private let onSelect: (Int) -> Void
    private let scrollView = GotooScrollView(frame: .zero)
    private let tableView = GotooAccessibleTableView(frame: .zero)
    private let headerLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("markdown.outline.title", defaultValue: "On this page"),
        font: DesignTokens.fontSection(11.0),
        lineBreakMode: .byTruncatingTail
    )

    init(headings: [MarkdownHeadingItem], onSelect: @escaping (Int) -> Void) {
        self.headings = headings
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let width: CGFloat = 240
        let height: CGFloat = min(320, max(120, CGFloat(headings.count) * 26 + 44))
        let root = BackgroundView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let theme = AppState.shared.resolvedTheme
        root.backgroundColor = theme.surfaceBackground
        root.borderColor = .clear

        headerLabel.textColor = theme.sidebarSectionTitle
        headerLabel.translatesAutoresizingMaskIntoConstraints = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("outline"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.rowHeight = 26
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(headerLabel)
        root.addSubview(scrollView)

        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            headerLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            headerLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            headerLabel.heightAnchor.constraint(equalToConstant: 18),

            scrollView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -4),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
        ])

        self.view = root
        self.preferredContentSize = NSSize(width: width, height: height)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        headings.count
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = Reuse.row(tableView, GotooAccessibleTableRowView.self)
        rowView.drawsSelectionBackground = true
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0 && row < headings.count else { return nil }
        let heading = headings[row]
        let cell = Reuse.cell(tableView, MarkdownPopoverOutlineCell.self)
        cell.configure(heading: heading)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard row >= 0 && row < headings.count else { return }
        onSelect(row)
    }
}

@MainActor
private final class MarkdownPopoverOutlineCell: NSTableCellView {
    private let label = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11.5),
        lineBreakMode: .byTruncatingTail
    )
    private var indent: CGFloat = 10

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: indent, y: 0, width: max(40, bounds.width - indent - 8), height: bounds.height)
    }

    func configure(heading: MarkdownHeadingItem) {
        let theme = AppState.shared.resolvedTheme
        indent = 10 + CGFloat(max(0, heading.level - 1)) * 10
        label.stringValue = heading.title
        label.font = heading.level <= 2 ? DesignTokens.fontMedium(11.5) : DesignTokens.fontSmall(11.0)
        label.textColor = heading.level <= 2 ? theme.inkPrimary : theme.inkSecondary
        needsLayout = true
    }
}
