import AppKit
import GotooAI

/// 第五视图（⌘5）：空间语义聚类 & 局部关系星图画布（物理 APFS 目录零锁定，支持一键物化为真实目录）。
@MainActor
public final class SpatialCanvasView: NSView, TextScaleResponsive {

    public enum Submode: Int, CaseIterable, Sendable {
        case smartClusters = 0
        case relationMap = 1
    }

    public var onOpen: ((FileEntry) -> Void)?
    public var onSelectionChanged: (([FileEntry]) -> Void)?
    public var onQuickLook: (() -> Void)?
    public var onFocused: (() -> Void)?
    public var onStashEntries: (([FileEntry]) -> Void)?
    public var onMaterializeCluster: ((SemanticCluster, URL) -> Void)?
    public var onRequestRelations: ((FileEntry, URL) -> Void)?
    public var onDropURLs: (([URL], URL, Bool) -> Void)?
    public var onNavigateToSidebar: (() -> Bool)?
    public var onRetryStorageInit: (() -> Void)?

    public override var acceptsFirstResponder: Bool { true }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 123 && mods.isEmpty && onNavigateToSidebar?() == true {
            return
        }
        super.keyDown(with: event)
    }

    public var currentDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    private var isDropHighlighted = false
    private var hasLoadedOnce = false

    internal private(set) var buildInstantClustersCountForTesting: Int = 0
    internal private(set) var rebuildClusterCardsCountForTesting: Int = 0
    internal private(set) var refreshFallbackRelationsCountForTesting: Int = 0
    internal var displayedRelationCountForTesting: Int { relationCanvas.displayedCount }
    internal var clustersForTesting: [SemanticCluster] { clusters }
    internal var focusEntryForTesting: FileEntry? { focusEntry }

    internal func resetPerformanceCountersForTesting() {
        buildInstantClustersCountForTesting = 0
        rebuildClusterCardsCountForTesting = 0
        refreshFallbackRelationsCountForTesting = 0
    }

    private var entries: [FileEntry] = []
    private var entryByPath: [String: FileEntry] = [:]
    private var clusters: [SemanticCluster] = []
    private var selectedEntriesList: [FileEntry] = []
    private var focusEntry: FileEntry?
    public private(set) var submode: Submode = .smartClusters

    private let headerBar = BackgroundView(frame: .zero)
    private let modeSeg = GotooSegmentedPill(titles: [
        GotooL10n.text("spatial.mode.smartClusters", defaultValue: "Smart Clusters"),
        GotooL10n.text("spatial.mode.relationMap", defaultValue: "Relation Map"),
    ])
    private let infoLabel = NSTextField(labelWithString: "")
    private let zoomOutBtn = IconToolButton(
        symbol: "minus.magnifyingglass",
        tooltip: GotooL10n.text("spatial.zoom.out", defaultValue: "Zoom Out Relation Map")
    )
    private let zoomResetBtn = IconToolButton(
        symbol: "",
        tooltip: GotooL10n.text("spatial.zoom.resetTooltip", defaultValue: "Reset Zoom & Position (⌘0)")
    )
    private let zoomInBtn = IconToolButton(
        symbol: "plus.magnifyingglass",
        tooltip: GotooL10n.text("spatial.zoom.in", defaultValue: "Zoom In Relation Map")
    )
    private let headerHairline = HairlineView(frame: .zero)
    private let storageNoticeBar = BackgroundView(frame: .zero)
    private let storageNoticeIcon = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle",
        pointSize: 12,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("spatial.storage.warningA11y", defaultValue: "Index storage warning")
    )
    private let storageNoticeLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5))
    private let storageRetryBtn = GotooPillButton(
        title: GotooL10n.text("spatial.storage.retry", defaultValue: "Retry Connection"),
        style: .neutral
    )
    private var storageDegradedReason: String?

    public var announcementService: AccessibilityAnnouncementService = .shared
    public var isStorageNoticeHiddenForTesting: Bool { storageNoticeBar.isHidden }

    internal var headerBarForTesting: NSView { headerBar }
    internal var storageNoticeBarForTesting: NSView { storageNoticeBar }
    internal var storageNoticeLabelForTesting: NSTextField { storageNoticeLabel }
    internal var storageRetryButtonForTesting: GotooPillButton { storageRetryBtn }
    internal var relationCanvasForTesting: RelationMapCanvasView { relationCanvas }
    internal var clusterCardViewsForTesting: [ClusterCardView] { clusterCardViews }
    internal var zoomOutButtonForTesting: IconToolButton { zoomOutBtn }
    internal var zoomResetButtonForTesting: IconToolButton { zoomResetBtn }
    internal var zoomInButtonForTesting: IconToolButton { zoomInBtn }
    internal var panUpButtonForTesting: IconToolButton { relationCanvas.panUpBtn }
    internal var panDownButtonForTesting: IconToolButton { relationCanvas.panDownBtn }
    internal var panLeftButtonForTesting: IconToolButton { relationCanvas.panLeftBtn }
    internal var panRightButtonForTesting: IconToolButton { relationCanvas.panRightBtn }
    internal var panCenterButtonForTesting: IconToolButton { relationCanvas.panCenterBtn }
    internal var relationZoomForTesting: CGFloat { relationCanvas.currentZoom }
    internal var relationPanOffsetForTesting: NSPoint { relationCanvas.currentPanOffset }
    internal func relationNodeTextLayoutForTesting(atZoom zoom: CGFloat, isFocus: Bool) -> RelationMapCanvasView.NodeCardTextLayout {
        relationCanvas.nodeCardTextLayoutForTesting(atZoom: zoom, isFocus: isFocus)
    }

    public var onEmptyStateAction: ((PaneEmptyAction) -> Void)?
    internal var emptyStateViewForTesting: EmptyFolderView { emptyView }
    private let clusterScroll = GotooScrollView(frame: .zero)
    private let clusterDoc = FlippedView(frame: .zero)
    private let clusterBottomFade = BottomFadeScrimView(frame: .zero)
    private var clusterCardViews: [ClusterCardView] = []
    private let emptyView = EmptyFolderView(frame: .zero)
    private var lastEmptyState: PaneEmptyState?

    private let relationCanvas = RelationMapCanvasView(frame: .zero)

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true
        registerForDraggedTypes([.fileURL])

        modeSeg.selectedIndex = 0
        modeSeg.onSelect = { [weak self] idx in
            guard let self else { return }
            self.onFocused?()
            self.setSubmode(Submode(rawValue: idx) ?? .smartClusters)
        }

        infoLabel.font = DesignTokens.fontSmall(11)
        infoLabel.lineBreakMode = .byTruncatingTail

        zoomOutBtn.symbolPointSize = 11.5
        zoomOutBtn.acceptsKeyboardFocus = true
        zoomOutBtn.setAccessibilityLabel(GotooL10n.text("spatial.zoom.out", defaultValue: "Zoom Out Relation Map"))
        zoomOutBtn.onClick = { [weak self] in
            self?.onFocused?()
            self?.relationCanvas.zoomOut()
        }

        zoomResetBtn.title = "100%"
        zoomResetBtn.titleFont = DesignTokens.fontMonoDigits(10.5)
        zoomResetBtn.acceptsKeyboardFocus = true
        zoomResetBtn.setAccessibilityLabel(
            GotooL10n.format("spatial.zoom.resetA11yFormat", defaultValue: "Reset zoom, currently %lld%%", Int64(100))
        )
        zoomResetBtn.onClick = { [weak self] in
            self?.onFocused?()
            self?.relationCanvas.resetViewport()
        }

        zoomInBtn.symbolPointSize = 11.5
        zoomInBtn.acceptsKeyboardFocus = true
        zoomInBtn.setAccessibilityLabel(GotooL10n.text("spatial.zoom.in", defaultValue: "Zoom In Relation Map"))
        zoomInBtn.onClick = { [weak self] in
            self?.onFocused?()
            self?.relationCanvas.zoomIn()
        }

        for btn in [zoomOutBtn, zoomResetBtn, zoomInBtn] {
            btn.isHidden = true
            headerBar.addSubview(btn)
        }

        headerBar.addSubview(modeSeg)
        headerBar.addSubview(infoLabel)
        headerBar.addSubview(headerHairline)

        clusterScroll.documentView = clusterDoc
        clusterScroll.hasVerticalScroller = true
        clusterScroll.drawsBackground = false
        clusterScroll.borderType = .noBorder
        clusterBottomFade.isHidden = true
        clusterBottomFade.attach(to: clusterScroll) { [weak self] in
            guard let self, !self.clusterScroll.isHidden, !self.clusterCardViews.isEmpty else { return nil }
            return self.clusterDoc.frame.height
        }

        relationCanvas.isHidden = true
        relationCanvas.onSelectEntry = { [weak self] entry in
            guard let self else { return }
            self.onFocused?()
            self.selectedEntriesList = [entry]
            self.onSelectionChanged?([entry])
        }
        relationCanvas.onFocusEntry = { [weak self] entry in
            guard let self else { return }
            self.focusEntry = entry
            self.selectedEntriesList = [entry]
            self.onSelectionChanged?([entry])
            self.refreshFallbackRelations(for: entry)
            self.onRequestRelations?(entry, self.currentDirectory)
        }
        relationCanvas.onOpenEntry = { [weak self] entry in self?.onOpen?(entry) }
        relationCanvas.onQuickLook = { [weak self] in self?.onQuickLook?() }
        relationCanvas.onZoomChanged = { [weak self] zoom in
            self?.syncZoomControls(zoom: zoom)
        }
        relationCanvas.onNavigateToSidebar = { [weak self] in
            self?.onNavigateToSidebar?() ?? false
        }

        storageNoticeBar.cornerRadius = 8
        storageNoticeBar.borderWidth = 0.6
        storageNoticeBar.isHidden = true
        storageNoticeLabel.lineBreakMode = .byTruncatingTail
        storageRetryBtn.controlSize = .small
        storageRetryBtn.font = DesignTokens.fontMicro(11)
        storageRetryBtn.horizontalPadding = 9
        storageRetryBtn.verticalPadding = 2
        storageRetryBtn.target = self
        storageRetryBtn.action = #selector(retryStorageInit)
        storageNoticeBar.addSubview(storageNoticeIcon)
        storageNoticeBar.addSubview(storageNoticeLabel)
        storageNoticeBar.addSubview(storageRetryBtn)

        addSubview(clusterScroll)
        addSubview(clusterBottomFade)
        addSubview(relationCanvas)
        addSubview(emptyView)
        addSubview(storageNoticeBar)
        addSubview(headerBar)
        emptyView.isHidden = true
        emptyView.onAction = { [weak self] action in
            self?.onEmptyStateAction?(action)
        }
        applyTheme()
    }

    public func setStorageDegradedNotice(_ reason: String?) {
        let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        let didChange = normalized != storageDegradedReason
        storageDegradedReason = normalized
        if let msg = storageDegradedReason {
            let fullMessage = GotooL10n.format(
                "spatial.storage.unavailableFormat",
                defaultValue: "Local semantic index unavailable: %@",
                msg
            )
            storageNoticeLabel.setAccessibleStatus(
                fullMessage,
                priority: .high,
                channel: .status,
                service: announcementService,
                announce: didChange
            )
            storageNoticeLabel.toolTip = fullMessage
            storageNoticeBar.isHidden = false
        } else {
            storageNoticeLabel.setAccessibleStatus(
                "",
                priority: .low,
                channel: .status,
                service: announcementService,
                announce: false
            )
            storageNoticeLabel.toolTip = nil
            storageNoticeBar.isHidden = true
        }
        needsLayout = true
        needsDisplay = true
    }

    public func applyTextScale() {
        modeSeg.applyTextScale()
        infoLabel.font = DesignTokens.fontSmall(11)
        infoLabel.invalidateIntrinsicContentSize()
        zoomResetBtn.titleFont = DesignTokens.fontMonoDigits(10.5)
        zoomResetBtn.invalidateIntrinsicContentSize()
        storageNoticeLabel.font = DesignTokens.fontSmall(11.5)
        storageNoticeLabel.invalidateIntrinsicContentSize()
        storageRetryBtn.font = DesignTokens.fontMicro(11)
        storageRetryBtn.invalidateIntrinsicContentSize()
        for card in clusterCardViews {
            card.applyTextScale()
        }
        relationCanvas.applyTextScale()
        needsLayout = true
        needsDisplay = true
    }

    @objc private func retryStorageInit() {
        onRetryStorageInit?()
    }

    public override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let showZoomControls = submode == .relationMap && w >= 240
        let zoomBtnSize: CGFloat =
            DesignTokens.activeTextScale <= 1.0
            ? DesignTokens.minPointerTargetSize
            : max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(24))
        let zoomBtnGap = DesignTokens.compactControlGap
        let zoomResetW: CGFloat =
            DesignTokens.activeTextScale <= 1.0
            ? 44
            : max(44, ceil(zoomResetBtn.intrinsicContentSize.width))
        let zoomGroupW: CGFloat = showZoomControls ? (zoomBtnSize * 2 + zoomResetW + zoomBtnGap * 2) : 0

        let segSize = modeSeg.intrinsicContentSize
        let segH = max(DesignTokens.minPointerTargetSize, ceil(segSize.height))
        let infoH = max(16, ceil(infoLabel.intrinsicContentSize.height))
        let hh = max(DesignTokens.scaledDimension(34), segH + 10, infoH + 12, zoomBtnSize + 10)
        headerBar.frame = NSRect(x: 0, y: h - hh, width: w, height: hh)
        headerHairline.frame = NSRect(x: 0, y: 0, width: w, height: 0.5)

        let maxSegW = max(136, w - (showZoomControls ? zoomGroupW + 32 : 24))
        let segW: CGFloat = min(maxSegW, max(136, ceil(segSize.width)))
        modeSeg.frame = NSRect(x: 12, y: floor((hh - segH) / 2), width: segW, height: segH)

        for btn in [zoomOutBtn, zoomResetBtn, zoomInBtn] {
            btn.isHidden = !showZoomControls
        }
        if showZoomControls {
            let rightEdge = w - 12
            let btnY = floor((hh - zoomBtnSize) / 2)
            zoomInBtn.frame = NSRect(x: rightEdge - zoomBtnSize, y: btnY, width: zoomBtnSize, height: zoomBtnSize)
            zoomResetBtn.frame = NSRect(x: zoomInBtn.frame.minX - zoomBtnGap - zoomResetW, y: btnY, width: zoomResetW, height: zoomBtnSize)
            zoomOutBtn.frame = NSRect(x: zoomResetBtn.frame.minX - zoomBtnGap - zoomBtnSize, y: btnY, width: zoomBtnSize, height: zoomBtnSize)
        }
        let infoX = 12 + segW + 12
        let infoRight: CGFloat = zoomGroupW > 0 ? (zoomGroupW + 20) : 14
        let infoW = w - infoX - infoRight
        infoLabel.isHidden = infoW < 64
        infoLabel.frame = NSRect(x: infoX, y: floor((hh - infoH) / 2), width: max(40, infoW), height: infoH)

        let noticeMargin: CGFloat = 10
        let retrySize = storageRetryBtn.intrinsicContentSize
        let retryH = max(DesignTokens.minPointerTargetSize, ceil(retrySize.height))
        let noticeLabelH = max(16, ceil(storageNoticeLabel.intrinsicContentSize.height))
        let noticeH: CGFloat =
            storageNoticeBar.isHidden
            ? 0
            : max(DesignTokens.scaledDimension(34), retryH + 10, noticeLabelH + 10)
        let noticeReserved: CGFloat = storageNoticeBar.isHidden ? 0 : (noticeH + 8)
        if !storageNoticeBar.isHidden {
            let barW = max(120, w - noticeMargin * 2)
            storageNoticeBar.frame = NSRect(x: noticeMargin, y: h - hh - noticeH - 6, width: barW, height: noticeH)
            let maxRetryW = max(48, floor(barW * 0.45))
            let retryW = min(maxRetryW, max(68, ceil(retrySize.width)))
            storageRetryBtn.frame = NSRect(x: barW - 10 - retryW, y: floor((noticeH - retryH) / 2), width: retryW, height: retryH)
            storageNoticeIcon.frame = NSRect(x: 10, y: 0, width: 16, height: noticeH)
            let lblX: CGFloat = 32
            let lblW = max(0, storageRetryBtn.frame.minX - lblX - 8)
            storageNoticeLabel.frame = NSRect(x: lblX, y: 0, width: lblW, height: noticeH)
        } else {
            storageNoticeBar.frame = .zero
        }

        let bodyFrame = NSRect(x: 0, y: 0, width: w, height: max(0, h - hh - noticeReserved))
        clusterScroll.frame = bodyFrame
        clusterBottomFade.frame = NSRect(x: 0, y: 0, width: w, height: min(12, bodyFrame.height))
        relationCanvas.frame = bodyFrame
        emptyView.frame = bodyFrame
        layoutClusterCards()
        clusterBottomFade.refreshVisibility()
    }

    // MARK: - 拖放接收

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateCanvasDrop(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateCanvasDrop(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        setDropHighlighted(false)
    }

    public override func draggingEnded(_ sender: any NSDraggingInfo) {
        setDropHighlighted(false)
    }

    public override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        setDropHighlighted(false)
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { setDropHighlighted(false) }
        let urls = FileDragDrop.fileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        guard !FileDragDrop.resolveDropOperation(urls: urls, destination: currentDirectory, forceCopy: isCopy).isEmpty else {
            return false
        }
        onDropURLs?(urls, currentDirectory, isCopy)
        return true
    }

    private func validateCanvasDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = FileDragDrop.fileURLs(from: sender)
        guard !urls.isEmpty else {
            setDropHighlighted(false)
            return []
        }
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        let op = FileDragDrop.resolveDropOperation(urls: urls, destination: currentDirectory, forceCopy: isCopy)
        setDropHighlighted(!op.isEmpty)
        return op
    }

    private func setDropHighlighted(_ highlighted: Bool) {
        guard isDropHighlighted != highlighted else { return }
        isDropHighlighted = highlighted
        if highlighted {
            layer?.borderWidth = 2
            layer?.borderColor = AppState.shared.resolvedTheme.accent.cgColor
        } else {
            layer?.borderWidth = 0
        }
    }

    public func setSubmode(_ newMode: Submode) {
        submode = newMode
        modeSeg.selectedIndex = newMode.rawValue
        let hasEntries = !entries.isEmpty
        clusterScroll.isHidden = !hasEntries || (newMode != .smartClusters)
        relationCanvas.isHidden = !hasEntries || (newMode != .relationMap)
        emptyView.isHidden = hasEntries
        if newMode == .relationMap {
            if focusEntry == nil {
                focusEntry = selectedEntriesList.first ?? entries.first(where: { !$0.isDirectory }) ?? entries.first
            }
            if let focus = focusEntry {
                selectedEntriesList = [focus]
                refreshFallbackRelations(for: focus)
                onSelectionChanged?([focus])
                onRequestRelations?(focus, currentDirectory)
            } else {
                selectedEntriesList = []
                relationCanvas.update(focus: nil, neighbors: [])
                onSelectionChanged?([])
            }
        } else {
            syncClusterSelections()
            onSelectionChanged?(selectedEntriesList)
        }
        updateInfoLabel()
        needsLayout = true
    }

    public func setEntries(_ newEntries: [FileEntry], directory: URL, emptyState: PaneEmptyState? = nil) {
        if hasLoadedOnce,
            currentDirectory.standardizedFileURL == directory.standardizedFileURL,
            FileEntry.listContentEquals(newEntries, entries),
            lastEmptyState == emptyState
        {
            return
        }
        hasLoadedOnce = true
        currentDirectory = directory
        lastEmptyState = emptyState
        entries = newEntries
        entryByPath = Dictionary(
            newEntries.map { ($0.url.standardizedFileURL.path, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        if let curFocus = focusEntry, entryByPath[curFocus.url.standardizedFileURL.path] == nil {
            focusEntry = nil
        }
        if focusEntry == nil {
            focusEntry = newEntries.first(where: { !$0.isDirectory }) ?? newEntries.first
        }

        // 先构建瞬时确定性聚类保证零空白延迟
        clusters = buildInstantClusters(from: newEntries)
        rebuildClusterCards()
        updateInfoLabel()
        let hasEntries = !newEntries.isEmpty
        clusterScroll.isHidden = !hasEntries || (submode != .smartClusters)
        relationCanvas.isHidden = !hasEntries || (submode != .relationMap)
        emptyView.isHidden = hasEntries
        if !hasEntries {
            emptyView.configure(state: emptyState ?? .emptyFolder(canPaste: false))
        }
        if submode == .relationMap {
            if let focus = focusEntry {
                refreshFallbackRelations(for: focus)
            } else {
                relationCanvas.update(focus: nil, neighbors: [])
            }
        }
    }

    public func applyAsyncClusters(_ asyncClusters: [SemanticCluster]) {
        guard !asyncClusters.isEmpty else { return }
        guard asyncClusters != clusters else { return }
        clusters = asyncClusters
        rebuildClusterCards()
        updateInfoLabel()
    }

    public func applyAsyncRelations(_ edges: [RelationEdge], for targetURL: URL) {
        guard focusEntry?.url.standardizedFileURL == targetURL.standardizedFileURL else { return }
        guard !edges.isEmpty else { return }
        let pairs: [(FileEntry, RelationEdge)] = edges.compactMap { edge in
            let entry = entryByPath[edge.targetURL.standardizedFileURL.path] ?? FileService.makeEntry(for: edge.targetURL)
            return (entry, edge)
        }
        relationCanvas.update(focus: focusEntry, neighbors: pairs)
        updateInfoLabel()
    }

    public func selectURLs(_ urls: Set<URL>) {
        let targetPaths = Set(urls.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        selectedEntriesList = entries.filter { targetPaths.contains($0.url.resolvingSymlinksInPath().standardizedFileURL.path) }
        if let first = selectedEntriesList.first {
            focusEntry = first
            if submode == .relationMap {
                refreshFallbackRelations(for: first)
                onRequestRelations?(first, currentDirectory)
            }
        }
        let selURLSet = Set(selectedEntriesList.map(\.url))
        for card in clusterCardViews {
            card.updateSelection(selectedURLs: selURLSet)
        }
    }

    public var selectedEntries: [FileEntry] { selectedEntriesList }

    public func selectAllEntries() {
        selectedEntriesList = entries
        syncClusterSelections()
        onSelectionChanged?(selectedEntriesList)
    }

    public func deselectAllEntries() {
        selectedEntriesList = []
        syncClusterSelections()
        onSelectionChanged?([])
    }

    public func invertSelection() {
        let cur = Set(selectedEntriesList.map(\.url))
        selectedEntriesList = entries.filter { !cur.contains($0.url) }
        syncClusterSelections()
        onSelectionChanged?(selectedEntriesList)
    }

    public func selectSameType() {
        guard !selectedEntriesList.isEmpty else { return }
        let wantDirs = selectedEntriesList.contains(where: \.isDirectory)
        let exts = Set(selectedEntriesList.filter { !$0.isDirectory }.map(\.fileExtension))
        selectedEntriesList = entries.filter { ($0.isDirectory && wantDirs) || (!$0.isDirectory && exts.contains($0.fileExtension)) }
        syncClusterSelections()
        onSelectionChanged?(selectedEntriesList)
    }

    private func syncClusterSelections() {
        let selURLSet = Set(selectedEntriesList.map(\.url))
        for card in clusterCardViews {
            card.updateSelection(selectedURLs: selURLSet)
        }
    }

    public func focusCanvas(selectFirstIfEmpty: Bool = false) {
        window?.makeFirstResponder(submode == .relationMap ? relationCanvas : self)
        if selectFirstIfEmpty && selectedEntriesList.isEmpty, let first = entries.first {
            selectURLs([first.url])
            onSelectionChanged?(selectedEntriesList)
        }
    }

    internal func forwardKeyDown(_ event: NSEvent) {
        if submode == .relationMap {
            relationCanvas.keyDown(with: event)
        } else {
            keyDown(with: event)
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        headerBar.backgroundColor = theme.surfaceBackground
        headerHairline.lineColor = theme.hairline
        modeSeg.applyTheme()
        infoLabel.textColor = theme.inkSecondary
        let warningBg = theme.warning.scalingAlpha(by: theme.isDark ? 0.18 : 0.12)
        storageNoticeBar.backgroundColor = warningBg
        storageNoticeBar.borderColor = theme.warning.scalingAlpha(by: theme.isDark ? 0.42 : 0.34)
        let warningInk = theme.warning.blendedToEnsureContrast(
            over: warningBg.composited(over: theme.canvasBackground),
            minimumRatio: 4.5,
            target: theme.inkPrimary
        )
        storageNoticeIcon.tintColor = warningInk
        storageNoticeLabel.textColor = warningInk
        storageRetryBtn.applyTheme()
        for btn in [zoomOutBtn, zoomResetBtn, zoomInBtn] {
            btn.needsDisplay = true
        }
        clusterScroll.applyThemeToScrollers()
        clusterBottomFade.baseColor = theme.canvasBackground
        for card in clusterCardViews { card.applyTheme() }
        emptyView.applyTheme()
        relationCanvas.applyTheme()
        needsDisplay = true
    }

    private func syncZoomControls(zoom: CGFloat) {
        let pct = Int((zoom * 100).rounded())
        zoomResetBtn.title = "\(pct)%"
        zoomResetBtn.setAccessibilityLabel(
            GotooL10n.format("spatial.zoom.resetA11yFormat", defaultValue: "Reset zoom, currently %lld%%", Int64(pct))
        )
        zoomOutBtn.isEnabled = zoom > RelationMapCanvasView.minZoom + 0.001
        zoomInBtn.isEnabled = zoom < RelationMapCanvasView.maxZoom - 0.001
    }

    private func updateInfoLabel() {
        switch submode {
        case .smartClusters:
            infoLabel.stringValue = GotooL10n.format(
                "spatial.info.smartClustersFormat",
                defaultValue: "%lld clusters · %lld items · Non-destructive",
                Int64(clusters.count),
                Int64(entries.count)
            )
        case .relationMap:
            infoLabel.stringValue = GotooL10n.format(
                "spatial.info.relationMapFormat",
                defaultValue: "Focus relations · Showing %lld / %lld items",
                Int64(relationCanvas.displayedCount),
                Int64(entries.count)
            )
        }
    }

    private func refreshFallbackRelations(for focus: FileEntry) {
        refreshFallbackRelationsCountForTesting += 1
        let focusExt = focus.fileExtension.lowercased()
        let focusKind = ContentExtractor.classifyKind(for: focus.url, isDirectory: focus.isDirectory)
        let focusTokens = Set(focus.name.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 2 })

        let candidates = entries.filter { $0.url != focus.url }.map { other -> (FileEntry, RelationEdge) in
            let otherTokens = Set(other.name.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 2 })
            let overlap = focusTokens.intersection(otherTokens).count
            var score: Double
            var label: String
            if !focus.isDirectory && !other.isDirectory {
                score = 0.34 + Double(overlap) * 0.18
                label = GotooL10n.text("spatial.relation.siblingDoc", defaultValue: "Sibling project file")
                let otherKind = ContentExtractor.classifyKind(for: other.url, isDirectory: false)
                if !focusExt.isEmpty && other.fileExtension.lowercased() == focusExt {
                    score += 0.34
                    label = GotooL10n.format("spatial.relation.sameFormatFormat", defaultValue: "Same format (.%@)", focusExt)
                } else if focusKind == otherKind {
                    score += 0.24
                    label = GotooL10n.text("spatial.relation.sameSemanticKind", defaultValue: "Same semantic kind")
                } else if Set(["code", "doc"]).contains(focusKind) && Set(["code", "doc"]).contains(otherKind) {
                    score += 0.16
                    label = GotooL10n.text("spatial.relation.sameProjectDoc", defaultValue: "Same project doc")
                }
            } else if focus.isDirectory && other.isDirectory {
                score = 0.32 + Double(overlap) * 0.16
                label = GotooL10n.text("spatial.relation.siblingFolder", defaultValue: "Sibling folder")
            } else {
                score = 0.14 + Double(overlap) * 0.14
                label =
                    overlap > 0
                    ? GotooL10n.text("spatial.relation.nameMatch", defaultValue: "Name match")
                    : GotooL10n.text("spatial.relation.nearbyFolder", defaultValue: "Nearby in folder")
            }
            let edge = RelationEdge(
                targetURL: other.url, targetName: other.name,
                affinity: min(0.96, score), relationLabel: label
            )
            return (other, edge)
        }
        .sorted { $0.1.affinity > $1.1.affinity }
        .prefix(8)

        relationCanvas.update(focus: focus, neighbors: Array(candidates))
        updateInfoLabel()
    }

    private func buildInstantClusters(from items: [FileEntry]) -> [SemanticCluster] {
        buildInstantClustersCountForTesting += 1
        struct Bucket {
            let id: String
            let title: String
            let subtitle: String
            let symbol: String
            let folder: String
            var urls: [URL] = []
            var bytes: Int64 = 0
        }
        var map: [String: Bucket] = [
            "finance": Bucket(
                id: "finance",
                title: GotooL10n.text("spatial.cluster.finance.title", defaultValue: "Invoices & Contracts"),
                subtitle: GotooL10n.text("spatial.cluster.finance.subtitle", defaultValue: "Bills, contracts, and quotes"),
                symbol: "doc.text.magnifyingglass",
                folder: "Finance & Contracts"
            ),
            "design": Bucket(
                id: "design",
                title: GotooL10n.text("spatial.cluster.design.title", defaultValue: "Images & Visual Assets"),
                subtitle: GotooL10n.text("spatial.cluster.design.subtitle", defaultValue: "Screenshots, designs, and photos"),
                symbol: "photo.on.rectangle.angled",
                folder: "Design & Images"
            ),
            "docs": Bucket(
                id: "docs",
                title: GotooL10n.text("spatial.cluster.docs.title", defaultValue: "Documents & Reading"),
                subtitle: GotooL10n.text("spatial.cluster.docs.subtitle", defaultValue: "PDFs, Markdown, and documents"),
                symbol: "book.closed",
                folder: "Documents"
            ),
            "code": Bucket(
                id: "code",
                title: GotooL10n.text("spatial.cluster.code.title", defaultValue: "Code & Configs"),
                subtitle: GotooL10n.text("spatial.cluster.code.subtitle", defaultValue: "Source files, scripts, and project configs"),
                symbol: "chevron.left.forwardslash.chevron.right",
                folder: "Source & Configs"
            ),
            "archives": Bucket(
                id: "archives",
                title: GotooL10n.text("spatial.cluster.archives.title", defaultValue: "Archives & Installers"),
                subtitle: GotooL10n.text("spatial.cluster.archives.subtitle", defaultValue: "ZIP / TAR / DMG archives"),
                symbol: "archivebox",
                folder: "Archives"
            ),
            "folders": Bucket(
                id: "folders",
                title: GotooL10n.text("spatial.cluster.folders.title", defaultValue: "Subfolders"),
                subtitle: GotooL10n.text("spatial.cluster.folders.subtitle", defaultValue: "Nested directory entries"),
                symbol: "folder",
                folder: "Subfolders"
            ),
            "other": Bucket(
                id: "other",
                title: GotooL10n.text("spatial.cluster.other.title", defaultValue: "Other Files"),
                subtitle: GotooL10n.text("spatial.cluster.other.subtitle", defaultValue: "General ungrouped items"),
                symbol: "doc",
                folder: "Misc"
            ),
        ]

        let finKeys = ["invoice", "receipt", "bill", "contract", "quote", "发票", "收据", "合同", "报价"]  // l10n-ignore: filename classification keywords
        for item in items {
            let lower = item.name.lowercased()
            let key: String
            if item.isDirectory {
                key = "folders"
            } else if finKeys.contains(where: { lower.contains($0) }) {
                key = "finance"
            } else {
                let kind = ContentExtractor.classifyKind(for: item.url, isDirectory: false)
                switch kind {
                case "image": key = "design"
                case "pdf", "doc": key = "docs"
                case "code": key = "code"
                case "archive": key = "archives"
                default: key = "other"
                }
            }
            map[key]?.urls.append(item.url)
            map[key]?.bytes += item.fileSize ?? 0
        }

        let order = ["finance", "design", "docs", "code", "archives", "folders", "other"]
        return order.compactMap { k in
            guard let b = map[k], !b.urls.isEmpty else { return nil }
            return SemanticCluster(
                id: b.id, title: b.title, subtitle: b.subtitle,
                symbolName: b.symbol, suggestedFolderName: b.folder,
                urls: b.urls, totalBytes: b.bytes
            )
        }
    }

    private func rebuildClusterCards() {
        rebuildClusterCardsCountForTesting += 1
        clusterCardViews.forEach { $0.removeFromSuperview() }
        clusterCardViews.removeAll()

        for cluster in clusters {
            let clusterEntries = cluster.urls.compactMap { entryByPath[$0.standardizedFileURL.path] ?? FileService.makeEntry(for: $0) }
            let card = ClusterCardView(cluster: cluster, entries: clusterEntries)
            card.onSelectEntry = { [weak self] entry in
                guard let self else { return }
                self.onFocused?()
                self.selectedEntriesList = [entry]
                self.focusEntry = entry
                self.onSelectionChanged?([entry])
                let selSet = Set([entry.url])
                self.clusterCardViews.forEach { $0.updateSelection(selectedURLs: selSet) }
            }
            card.onOpenEntry = { [weak self] entry in self?.onOpen?(entry) }
            card.onStashCluster = { [weak self] ents in self?.onStashEntries?(ents) }
            card.onMaterialize = { [weak self] cl in
                guard let self else { return }
                self.onMaterializeCluster?(cl, self.currentDirectory)
            }
            clusterDoc.addSubview(card)
            clusterCardViews.append(card)
        }
        layoutClusterCards()
    }

    private func layoutClusterCards() {
        let w = max(320, clusterScroll.contentSize.width > 20 ? clusterScroll.contentSize.width : bounds.width)
        let pad: CGFloat = 14
        let gap: CGFloat = 12
        let cols = w >= 860 ? 3 : (w >= 540 ? 2 : 1)
        let cardW = floor((w - pad * 2 - gap * CGFloat(cols - 1)) / CGFloat(cols))

        var colYs = Array(repeating: pad, count: cols)
        for card in clusterCardViews {
            var bestCol = 0
            for col in 1..<cols where colYs[col] < colYs[bestCol] {
                bestCol = col
            }
            let cardH = card.preferredHeight
            let x = pad + CGFloat(bestCol) * (cardW + gap)
            card.frame = NSRect(x: x, y: colYs[bestCol], width: cardW, height: cardH)
            colYs[bestCol] += cardH + gap
        }

        let maxColY = colYs.max() ?? pad
        let contentH = clusterCardViews.isEmpty ? pad * 2 : (maxColY - gap + pad)
        let totalH = max(clusterScroll.bounds.height, contentH)
        clusterDoc.frame = NSRect(x: 0, y: 0, width: w, height: totalH)
        clusterBottomFade.refreshVisibility()
    }
}

// MARK: - 语义聚类卡片

@MainActor
final class ClusterCardView: NSView, TextScaleResponsive {
    let cluster: SemanticCluster
    let entries: [FileEntry]

    var onSelectEntry: ((FileEntry) -> Void)?
    var onOpenEntry: ((FileEntry) -> Void)?
    var onStashCluster: (([FileEntry]) -> Void)?
    var onMaterialize: ((SemanticCluster) -> Void)?

    private let backdrop = BackgroundView(frame: .zero)
    private let iconView = NSImageView()
    private let titleLbl = NSTextField(labelWithString: "")
    private let countLbl = NSTextField(labelWithString: "")
    private let subLbl = NSTextField(labelWithString: "")
    private let moreLbl = NSTextField(labelWithString: "")
    private var rowButtons: [(btn: ClusterItemButton, entry: FileEntry)] = []
    private let stashBtn = GotooPillButton(title: GotooL10n.text("spatial.cluster.stash", defaultValue: "Stash"), style: .neutral)
    private let materializeBtn = GotooPillButton(title: GotooL10n.text("spatial.cluster.materialize", defaultValue: "Create Folder"), style: .neutral)

    var rowButtonsForTesting: [ClusterItemButton] { rowButtons.map(\.btn) }
    var stashButtonForTesting: GotooPillButton { stashBtn }
    var materializeButtonForTesting: GotooPillButton { materializeBtn }
    var titleLabelForTesting: NSTextField { titleLbl }
    var subtitleLabelForTesting: NSTextField { subLbl }

    init(cluster: SemanticCluster, entries: [FileEntry]) {
        self.cluster = cluster
        self.entries = entries
        super.init(frame: .zero)
        wantsLayer = true
        backdrop.cornerRadius = DesignTokens.paneCornerRadius
        backdrop.borderWidth = DesignTokens.strokeHairline
        backdrop.autoresizingMask = [.width, .height]
        addSubview(backdrop)
        setupUI()
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupUI() {
        iconView.image = NSImage(systemSymbolName: cluster.symbolName, accessibilityDescription: cluster.title)
        iconView.imageScaling = .scaleProportionallyUpOrDown

        titleLbl.stringValue = cluster.title
        titleLbl.font = DesignTokens.fontTitle(13)
        titleLbl.lineBreakMode = .byTruncatingTail

        let sizeTxt =
            cluster.totalBytes > 0
            ? " · " + FileSizeFormatter.formatSystem(cluster.totalBytes)
            : ""
        countLbl.stringValue = GotooL10n.format(
            "spatial.cluster.itemCountFormat",
            defaultValue: "%lld items%@",
            Int64(cluster.urls.count),
            sizeTxt
        )
        countLbl.font = DesignTokens.fontMonoDigits(10.5)
        countLbl.alignment = .right

        subLbl.stringValue = cluster.subtitle
        subLbl.font = DesignTokens.fontSmall(10.5)
        subLbl.lineBreakMode = .byTruncatingTail

        addSubview(iconView)
        addSubview(titleLbl)
        addSubview(countLbl)
        addSubview(subLbl)

        for (idx, entry) in entries.prefix(5).enumerated() {
            let btn = ClusterItemButton(title: " " + entry.name, target: self, action: #selector(itemClicked(_:)))
            btn.isBordered = false
            btn.alignment = .left
            btn.image = ThumbnailService.shared.immediateIcon(for: entry, size: 14)
            btn.imagePosition = .imageLeading
            btn.imageScaling = .scaleProportionallyDown
            btn.font = DesignTokens.fontSmall(11.5)
            btn.lineBreakMode = .byTruncatingMiddle
            btn.tag = idx
            btn.onOpenAction = { [weak self] in
                self?.onOpenEntry?(entry)
            }
            addSubview(btn)
            rowButtons.append((btn, entry))
        }

        moreLbl.font = DesignTokens.fontSmall(10.5)
        moreLbl.isHidden = entries.count <= 5
        if entries.count > 5 {
            moreLbl.stringValue = GotooL10n.format("spatial.cluster.moreItemsFormat", defaultValue: "+ %lld more", Int64(entries.count - 5))
        }
        addSubview(moreLbl)

        stashBtn.controlSize = .small
        stashBtn.font = DesignTokens.fontMedium(11)
        stashBtn.target = self
        stashBtn.action = #selector(stashClicked)

        materializeBtn.isToggledOn = false
        materializeBtn.controlSize = .small
        materializeBtn.font = DesignTokens.fontMedium(11)
        materializeBtn.target = self
        materializeBtn.action = #selector(materializeClicked)
        materializeBtn.isHidden = (cluster.id == "folders")

        addSubview(stashBtn)
        addSubview(materializeBtn)
    }

    private struct CardMetrics {
        let topPad: CGFloat
        let headerRowH: CGFloat
        let titleH: CGFloat
        let countH: CGFloat
        let headerSubGap: CGFloat
        let subH: CGFloat
        let subToRowsGap: CGFloat
        let rowH: CGFloat
        let rowGap: CGFloat
        let rowPitch: CGFloat
        let moreGap: CGFloat
        let moreH: CGFloat
        let rowsToActionsGap: CGFloat
        let actionH: CGFloat
        let bottomPad: CGFloat
    }

    private func computeCardMetrics() -> CardMetrics {
        let topPad: CGFloat = 12
        let titleH = max(18, ceil(titleLbl.intrinsicContentSize.height))
        let countH = max(16, ceil(countLbl.intrinsicContentSize.height))
        let headerRowH = max(18, titleH, countH)
        let headerSubGap: CGFloat = 2
        let subH = max(14, ceil(subLbl.intrinsicContentSize.height))
        let subToRowsGap: CGFloat = 8
        let rowFont = DesignTokens.fontSmall(11.5)
        let rowTextH = ceil(rowFont.ascender - rowFont.descender + rowFont.leading)
        let rowH = max(
            DesignTokens.minPointerTargetSize,
            DesignTokens.scaledRowHeight(DesignTokens.minPointerTargetSize),
            rowTextH + 6
        )
        let rowGap: CGFloat = 2
        let rowPitch = rowH + rowGap
        let moreGap: CGFloat = 4
        let moreH = max(15, ceil(moreLbl.intrinsicContentSize.height))
        let rowsToActionsGap: CGFloat = 10
        let actionH = max(
            DesignTokens.minPointerTargetSize,
            ceil(max(stashBtn.intrinsicContentSize.height, materializeBtn.intrinsicContentSize.height))
        )
        let bottomPad: CGFloat = 10
        return CardMetrics(
            topPad: topPad,
            headerRowH: headerRowH,
            titleH: titleH,
            countH: countH,
            headerSubGap: headerSubGap,
            subH: subH,
            subToRowsGap: subToRowsGap,
            rowH: rowH,
            rowGap: rowGap,
            rowPitch: rowPitch,
            moreGap: moreGap,
            moreH: moreH,
            rowsToActionsGap: rowsToActionsGap,
            actionH: actionH,
            bottomPad: bottomPad
        )
    }

    func applyTextScale() {
        titleLbl.font = DesignTokens.fontTitle(13)
        countLbl.font = DesignTokens.fontMonoDigits(10.5)
        subLbl.font = DesignTokens.fontSmall(10.5)
        moreLbl.font = DesignTokens.fontSmall(10.5)
        for pair in rowButtons {
            pair.btn.font = DesignTokens.fontSmall(11.5)
            pair.btn.invalidateIntrinsicContentSize()
        }
        stashBtn.font = DesignTokens.fontMedium(11)
        stashBtn.invalidateIntrinsicContentSize()
        materializeBtn.font = DesignTokens.fontMedium(11)
        materializeBtn.invalidateIntrinsicContentSize()
        for label in [titleLbl, countLbl, subLbl, moreLbl] {
            label.invalidateIntrinsicContentSize()
        }
        needsLayout = true
        needsDisplay = true
    }

    var preferredHeight: CGFloat {
        let m = computeCardMetrics()
        let visibleCount = min(5, entries.count)
        let hasOverflow = entries.count > 5
        let rowsBlockH: CGFloat = visibleCount > 0 ? (CGFloat(visibleCount) * m.rowPitch - m.rowGap) : 0
        let overflowBlockH: CGFloat = hasOverflow ? (m.moreGap + m.moreH) : 0
        let total =
            m.topPad + m.headerRowH + m.headerSubGap + m.subH + m.subToRowsGap
            + rowsBlockH + overflowBlockH + m.rowsToActionsGap + m.actionH + m.bottomPad
        return max(108, ceil(total))
    }

    override func layout() {
        super.layout()
        backdrop.frame = bounds
        let w = bounds.width
        let h = bounds.height
        let m = computeCardMetrics()

        let headerY = h - m.topPad - m.headerRowH
        let iconSize: CGFloat = 16
        iconView.frame = NSRect(x: 12, y: headerY + floor((m.headerRowH - iconSize) / 2), width: iconSize, height: iconSize)

        let countW = min(max(64, ceil(countLbl.intrinsicContentSize.width) + 4), max(64, floor(w * 0.42)))
        countLbl.frame = NSRect(x: w - 12 - countW, y: headerY + floor((m.headerRowH - m.countH) / 2), width: countW, height: m.countH)

        let titleX = iconView.frame.maxX + 6
        let titleW = max(40, countLbl.frame.minX - titleX - 8)
        titleLbl.frame = NSRect(x: titleX, y: headerY + floor((m.headerRowH - m.titleH) / 2), width: titleW, height: m.titleH)

        let subY = headerY - m.headerSubGap - m.subH
        subLbl.frame = NSRect(x: 12, y: subY, width: max(40, w - 24), height: m.subH)

        var rowY = subY - m.subToRowsGap - m.rowH
        for pair in rowButtons {
            pair.btn.frame = NSRect(x: 10, y: rowY, width: max(60, w - 20), height: m.rowH)
            rowY -= m.rowPitch
        }
        if !moreLbl.isHidden {
            let lastRowBottom = rowY + m.rowPitch
            let moreY = max(m.bottomPad + m.actionH + 4, lastRowBottom - m.moreGap - m.moreH)
            moreLbl.frame = NSRect(x: 16, y: moreY, width: max(60, w - 32), height: m.moreH)
        }

        let buttonGap: CGFloat = 8
        let desiredStashW = max(58, ceil(stashBtn.intrinsicContentSize.width))
        if !materializeBtn.isHidden {
            let desiredMatW = max(76, ceil(materializeBtn.intrinsicContentSize.width))
            let availW = max(80, w - 24 - buttonGap)
            let finalMatW: CGFloat
            let finalStashW: CGFloat
            if desiredMatW + desiredStashW <= availW {
                finalMatW = desiredMatW
                finalStashW = desiredStashW
            } else {
                let scale = availW / max(1, desiredMatW + desiredStashW)
                finalMatW = max(40, floor(desiredMatW * scale))
                finalStashW = max(36, availW - finalMatW)
            }
            materializeBtn.frame = NSRect(x: w - 12 - finalMatW, y: m.bottomPad, width: finalMatW, height: m.actionH)
            stashBtn.frame = NSRect(x: materializeBtn.frame.minX - buttonGap - finalStashW, y: m.bottomPad, width: finalStashW, height: m.actionH)
        } else {
            let finalStashW = min(max(58, w - 24), desiredStashW)
            stashBtn.frame = NSRect(x: w - 12 - finalStashW, y: m.bottomPad, width: finalStashW, height: m.actionH)
        }
    }

    func updateSelection(selectedURLs: Set<URL>) {
        let theme = AppState.shared.resolvedTheme
        for pair in rowButtons {
            let sel = selectedURLs.contains(pair.entry.url)
            pair.btn.isRowSelected = sel
            pair.btn.contentTintColor = sel ? theme.accent : theme.inkPrimary
        }
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        backdrop.backgroundColor = theme.surfaceRaised
        backdrop.borderColor = theme.paneBorderOuter
        backdrop.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        iconView.contentTintColor = theme.accent
        titleLbl.textColor = theme.inkPrimary
        countLbl.textColor = theme.inkTertiary
        subLbl.textColor = theme.inkSecondary
        moreLbl.textColor = theme.inkTertiary
        for pair in rowButtons {
            pair.btn.contentTintColor = pair.btn.isRowSelected ? theme.accent : theme.inkPrimary
            pair.btn.refreshBackgroundColor()
        }
        stashBtn.applyTheme()
        materializeBtn.applyTheme()
        needsDisplay = true
    }

    @objc private func itemClicked(_ sender: NSButton) {
        guard let item = rowButtons[safe: sender.tag] else { return }
        if let event = NSApp.currentEvent {
            if (event.type == .leftMouseUp || event.type == .leftMouseDown) && event.clickCount == 2 {
                onOpenEntry?(item.entry)
                return
            }
            if event.type == .keyDown && (event.keyCode == 36 || event.keyCode == 76) {
                onOpenEntry?(item.entry)
                return
            }
        }
        onSelectEntry?(item.entry)
    }

    @objc private func stashClicked() { onStashCluster?(entries) }
    @objc private func materializeClicked() { onMaterialize?(cluster) }
}

// MARK: - 局部关系星图画布（支持 ⌘+滚轮缩放与贝塞尔语义关联线）

@MainActor
final class RelationMapCanvasView: GotooFocusableView {

    var onSelectEntry: ((FileEntry) -> Void)?
    var onFocusEntry: ((FileEntry) -> Void)?
    var onOpenEntry: ((FileEntry) -> Void)?
    var onQuickLook: (() -> Void)?
    var onZoomChanged: ((CGFloat) -> Void)?
    var onNavigateToSidebar: (() -> Bool)?

    static let minZoom: CGFloat = 0.6
    static let maxZoom: CGFloat = 1.8
    static let zoomStep: CGFloat = 0.2
    static let panStep: CGFloat = 48

    struct NodeCardTextLayout {
        let cardRect: NSRect
        let iconRect: NSRect?
        let titleRect: NSRect
        let subtitleRect: NSRect
        let titleFontSize: CGFloat
        let subtitleFontSize: CGFloat
        let titleFont: NSFont
        let subtitleFont: NSFont
        let iconSize: CGFloat
        let lineGap: CGFloat
        let cornerRadius: CGFloat
    }

    private var focus: FileEntry?
    private var neighbors: [(entry: FileEntry, edge: RelationEdge)] = []
    private var selectedIndex: Int = -1  // -1 表示选中中心焦点
    private var zoom: CGFloat = 1.0
    private var panOffset: NSPoint = .zero
    private var nodeRects: [(index: Int, entry: FileEntry, rect: NSRect)] = []

    private let panPadContainer = BackgroundView(frame: .zero)
    let panUpBtn = IconToolButton(symbol: "chevron.up", tooltip: GotooL10n.text("spatial.pan.upTooltip", defaultValue: "Pan Canvas Up"))
    let panDownBtn = IconToolButton(symbol: "chevron.down", tooltip: GotooL10n.text("spatial.pan.downTooltip", defaultValue: "Pan Canvas Down"))
    let panLeftBtn = IconToolButton(symbol: "chevron.left", tooltip: GotooL10n.text("spatial.pan.leftTooltip", defaultValue: "Pan Canvas Left"))
    let panRightBtn = IconToolButton(symbol: "chevron.right", tooltip: GotooL10n.text("spatial.pan.rightTooltip", defaultValue: "Pan Canvas Right"))
    let panCenterBtn = IconToolButton(symbol: "scope", tooltip: GotooL10n.text("spatial.pan.centerTooltip", defaultValue: "Center & Reset Canvas (⌘0)"))

    var currentZoom: CGFloat { zoom }
    var currentPanOffset: NSPoint { panOffset }
    var panPadContainerForTesting: NSView { panPadContainer }
    var unfocusedCardBorderWidthForTesting: CGFloat {
        AppState.shared.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
    }

    var displayedCount: Int {
        (focus != nil ? 1 : 0) + neighbors.count
    }

    override var requiresFullKeyboardAccess: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupPanPad()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupPanPad() {
        panPadContainer.cornerRadius = DesignTokens.radiusPanel
        panPadContainer.borderWidth = DesignTokens.strokeHairline

        let padButtons: [(IconToolButton, String, () -> Void)] = [
            (panUpBtn, GotooL10n.text("spatial.pan.upA11y", defaultValue: "Pan Up"), { [weak self] in self?.panBy(dx: 0, dy: -Self.panStep) }),
            (panDownBtn, GotooL10n.text("spatial.pan.downA11y", defaultValue: "Pan Down"), { [weak self] in self?.panBy(dx: 0, dy: Self.panStep) }),
            (panLeftBtn, GotooL10n.text("spatial.pan.leftA11y", defaultValue: "Pan Left"), { [weak self] in self?.panBy(dx: Self.panStep, dy: 0) }),
            (panRightBtn, GotooL10n.text("spatial.pan.rightA11y", defaultValue: "Pan Right"), { [weak self] in self?.panBy(dx: -Self.panStep, dy: 0) }),
            (panCenterBtn, GotooL10n.text("spatial.pan.centerA11y", defaultValue: "Center & Reset Canvas"), { [weak self] in self?.resetViewport() }),
        ]
        for (btn, label, action) in padButtons {
            btn.symbolPointSize = 10.5
            btn.cornerRadius = DesignTokens.radiusControl
            btn.acceptsKeyboardFocus = true
            btn.setAccessibilityLabel(label)
            btn.onClick = action
            panPadContainer.addSubview(btn)
        }
        addSubview(panPadContainer)
        applyTheme()
    }

    override func layout() {
        super.layout()
        let padSize: CGFloat = 82
        let margin: CGFloat = 12
        let showPad = bounds.width >= 160 && bounds.height >= 120
        panPadContainer.isHidden = !showPad
        if showPad {
            panPadContainer.frame = NSRect(
                x: bounds.width - padSize - margin,
                y: margin,
                width: padSize,
                height: padSize
            )
            let cell = DesignTokens.minPointerTargetSize
            let gap: CGFloat = 2
            let inset: CGFloat = 3
            panUpBtn.frame = NSRect(x: inset + cell + gap, y: inset + (cell + gap) * 2, width: cell, height: cell)
            panLeftBtn.frame = NSRect(x: inset, y: inset + cell + gap, width: cell, height: cell)
            panCenterBtn.frame = NSRect(x: inset + cell + gap, y: inset + cell + gap, width: cell, height: cell)
            panRightBtn.frame = NSRect(x: inset + (cell + gap) * 2, y: inset + cell + gap, width: cell, height: cell)
            panDownBtn.frame = NSRect(x: inset + cell + gap, y: inset, width: cell, height: cell)
        }
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        panPadContainer.backgroundColor = theme.surfaceRaised.withAlphaComponent(0.92)
        panPadContainer.borderColor = theme.hairline
        for btn in [panUpBtn, panDownBtn, panLeftBtn, panRightBtn, panCenterBtn] {
            btn.needsDisplay = true
        }
        needsDisplay = true
    }

    func applyTextScale() {
        recomputeNodeRects()
        needsLayout = true
        needsDisplay = true
    }

    func setZoom(_ newZoom: CGFloat) {
        let clamped = max(Self.minZoom, min(Self.maxZoom, newZoom))
        zoom = (clamped * 1000).rounded() / 1000
        onZoomChanged?(zoom)
        needsDisplay = true
    }

    func zoomIn() {
        setZoom(zoom + Self.zoomStep)
    }

    func zoomOut() {
        setZoom(zoom - Self.zoomStep)
    }

    func panBy(dx: CGFloat, dy: CGFloat) {
        let maxPan = max(480, max(bounds.width, bounds.height) * 1.5)
        panOffset.x = max(-maxPan, min(maxPan, panOffset.x + dx))
        panOffset.y = max(-maxPan, min(maxPan, panOffset.y + dy))
        needsDisplay = true
    }

    func resetViewport() {
        zoom = 1.0
        panOffset = .zero
        onZoomChanged?(zoom)
        needsDisplay = true
    }

    func update(focus: FileEntry?, neighbors: [(FileEntry, RelationEdge)]) {
        self.focus = focus
        self.neighbors = neighbors
        self.selectedIndex = -1
        recomputeNodeRects()
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .layoutChanged)
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
    }

    private static func halfPoint(_ value: CGFloat) -> CGFloat {
        (value * 2).rounded() / 2
    }

    private func cardGeometrySpec(forZoom targetZoom: CGFloat, isFocus: Bool) -> (
        scale: CGFloat,
        width: CGFloat,
        minHeight: CGFloat,
        titleFontSize: CGFloat,
        subtitleFontSize: CGFloat,
        titleFont: NSFont,
        subtitleFont: NSFont,
        lineGap: CGFloat,
        padY: CGFloat,
        hPad: CGFloat,
        iconGap: CGFloat,
        iconSize: CGFloat,
        cornerRadius: CGFloat
    ) {
        let scale =
            isFocus
            ? min(1.15, max(0.84, targetZoom))
            : min(1.15, max(0.78, targetZoom))
        let titleFontSize =
            isFocus
            ? max(10.5, Self.halfPoint(12.5 * scale))
            : max(9.5, Self.halfPoint(11.5 * scale))
        let subtitleFontSize =
            isFocus
            ? max(9.0, Self.halfPoint(10.0 * scale))
            : max(8.5, Self.halfPoint(9.5 * scale))
        let titleFont = isFocus ? DesignTokens.fontMedium(titleFontSize) : DesignTokens.fontSmall(titleFontSize)
        let subtitleFont = DesignTokens.fontMicro(subtitleFontSize)
        let lineGap =
            isFocus
            ? max(2.5, Self.halfPoint(3.0 * scale))
            : max(2.0, Self.halfPoint(2.5 * scale))
        let padY =
            isFocus
            ? max(6.0, Self.halfPoint(7.0 * scale))
            : max(5.0, Self.halfPoint(6.0 * scale))
        let hPad = max(8.0, (10.0 * scale).rounded())
        let iconGap = max(5.0, (6.0 * scale).rounded())
        let iconSize = max(13.0, min(18.0, (16.0 * scale).rounded()))
        let cornerRadius = max(8.0, Self.halfPoint(10.0 * scale))

        let titleLineH = ceil(("文件Ag" as NSString).size(withAttributes: [.font: titleFont]).height)  // l10n-ignore: CJK+Latin line height probe
        let subLineH = ceil(("关联 90% · 12 KB" as NSString).size(withAttributes: [.font: subtitleFont]).height)  // l10n-ignore: CJK+Latin line height probe
        let requiredH = ceil(titleLineH + lineGap + subLineH + padY * 2)

        let baseWidth: CGFloat =
            isFocus
            ? min(188, max(150, bounds.width * 0.25))
            : min(156, max(124, bounds.width * 0.21))
        let baseHeight: CGFloat = isFocus ? 50 : 42
        let width = (baseWidth * scale).rounded()
        let height = max(ceil(baseHeight * scale), requiredH)

        return (
            scale,
            width,
            height,
            titleFontSize,
            subtitleFontSize,
            titleFont,
            subtitleFont,
            lineGap,
            padY,
            hPad,
            iconGap,
            iconSize,
            cornerRadius
        )
    }

    private func computeCardTextLayout(
        in rect: NSRect,
        hasIcon: Bool,
        isFocus: Bool,
        zoom targetZoom: CGFloat
    ) -> NodeCardTextLayout {
        let spec = cardGeometrySpec(forZoom: targetZoom, isFocus: isFocus)
        let titleLineH = ceil(("文件Ag" as NSString).size(withAttributes: [.font: spec.titleFont]).height)  // l10n-ignore: CJK+Latin line height probe
        let subLineH = ceil(("关联 90% · 12 KB" as NSString).size(withAttributes: [.font: spec.subtitleFont]).height)  // l10n-ignore: CJK+Latin line height probe

        let iconRect: NSRect?
        let textLeading: CGFloat
        if hasIcon {
            let iconY = floor((rect.midY - spec.iconSize / 2) * 2) / 2
            iconRect = NSRect(x: rect.minX + spec.hPad, y: iconY, width: spec.iconSize, height: spec.iconSize)
            textLeading = spec.hPad + spec.iconSize + spec.iconGap
        } else {
            iconRect = nil
            textLeading = spec.hPad
        }

        let textW = max(20, rect.width - textLeading - spec.hPad)
        let totalTextH = titleLineH + spec.lineGap + subLineH
        let blockMinY = floor((rect.midY - totalTextH / 2) * 2) / 2
        let subtitleRect = NSRect(x: rect.minX + textLeading, y: blockMinY, width: textW, height: subLineH)
        let titleRect = NSRect(x: rect.minX + textLeading, y: subtitleRect.maxY + spec.lineGap, width: textW, height: titleLineH)

        return NodeCardTextLayout(
            cardRect: rect,
            iconRect: iconRect,
            titleRect: titleRect,
            subtitleRect: subtitleRect,
            titleFontSize: spec.titleFontSize,
            subtitleFontSize: spec.subtitleFontSize,
            titleFont: spec.titleFont,
            subtitleFont: spec.subtitleFont,
            iconSize: spec.iconSize,
            lineGap: spec.lineGap,
            cornerRadius: spec.cornerRadius
        )
    }

    func nodeCardTextLayoutForTesting(atZoom targetZoom: CGFloat, isFocus: Bool) -> NodeCardTextLayout {
        let spec = cardGeometrySpec(forZoom: targetZoom, isFocus: isFocus)
        let cardRect = NSRect(x: 0, y: 0, width: spec.width, height: spec.minHeight)
        return computeCardTextLayout(in: cardRect, hasIcon: true, isFocus: isFocus, zoom: targetZoom)
    }

    private func computeNodeLayoutGeometry() -> (
        centerPt: NSPoint,
        centerRect: NSRect,
        centerIconSize: CGFloat,
        neighborIconSize: CGFloat,
        positions: [(index: Int, entry: FileEntry, edge: RelationEdge, pt: NSPoint, rect: NSRect)]
    ) {
        let centerPt = NSPoint(x: bounds.midX + panOffset.x, y: bounds.midY + panOffset.y)
        let neighborSpec = cardGeometrySpec(forZoom: zoom, isFocus: false)
        let focusSpec = cardGeometrySpec(forZoom: zoom, isFocus: true)

        let nodeW = neighborSpec.width
        let nodeH = neighborSpec.minHeight
        let centerW = focusSpec.width
        let centerH = focusSpec.minHeight
        let centerRect = NSRect(
            x: centerPt.x - centerW / 2,
            y: centerPt.y - centerH / 2,
            width: centerW,
            height: centerH
        )

        let maxRadiusX = max(56, bounds.width * 0.5 - nodeW * 0.5 - 16)
        let maxRadiusY = max(48, bounds.height * 0.5 - nodeH * 0.5 - 16)
        let desiredBase = min(bounds.width * 0.36, bounds.height * 0.36) * zoom
        let radiusX = min(maxRadiusX, max(desiredBase * 1.25, centerW * 0.5 + nodeW * 0.5 + 32))
        let radiusY = min(maxRadiusY, desiredBase)

        var positions: [(index: Int, entry: FileEntry, edge: RelationEdge, pt: NSPoint, rect: NSRect)] = []
        let count = max(1, neighbors.count)
        for (i, pair) in neighbors.enumerated() {
            let angle = (CGFloat(i) / CGFloat(count)) * .pi * 2.0 - .pi / 2.0
            let pt = NSPoint(x: centerPt.x + cos(angle) * radiusX, y: centerPt.y + sin(angle) * radiusY)
            let rect = NSRect(x: pt.x - nodeW / 2, y: pt.y - nodeH / 2, width: nodeW, height: nodeH)
            positions.append((i, pair.entry, pair.edge, pt, rect))
        }
        return (centerPt, centerRect, focusSpec.iconSize, neighborSpec.iconSize, positions)
    }

    private func recomputeNodeRects() {
        nodeRects.removeAll()
        guard let focus else { return }

        let geom = computeNodeLayoutGeometry()
        for item in geom.positions {
            nodeRects.append((item.index, item.entry, item.rect))
        }
        nodeRects.append((-1, focus, geom.centerRect))
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        theme.canvasBackground.setFill()
        bounds.fill()

        nodeRects.removeAll()
        guard let focus else {
            if isKeyboardFocused {
                let ringRect = bounds.insetBy(dx: 2, dy: 2)
                if ringRect.width > 1, ringRect.height > 1 {
                    Self.drawFocusRing(in: ringRect, cornerRadius: DesignTokens.radiusPanel, lineWidth: 1.5)
                }
            }
            return
        }

        let geom = computeNodeLayoutGeometry()
        let centerPt = geom.centerPt
        let centerRect = geom.centerRect
        let computedPositions = geom.positions

        // 1. 先绘制所有连接弧，并计算可见弧段中点胶囊（避免与焦点卡、外围卡及其他胶囊碰撞）
        struct RelationBadgeCandidate {
            let rect: NSRect
            let text: NSString
            let attrs: [NSAttributedString.Key: Any]
        }
        var pendingBadges: [RelationBadgeCandidate] = []
        for (_, _, edge, pt, nodeRect) in computedPositions {
            let path = NSBezierPath()
            path.move(to: centerPt)
            let midX = (centerPt.x + pt.x) / 2
            let ctrl1 = NSPoint(x: midX, y: centerPt.y)
            let ctrl2 = NSPoint(x: midX, y: pt.y)
            path.curve(to: pt, controlPoint1: ctrl1, controlPoint2: ctrl2)
            path.lineWidth = max(1.0, CGFloat(edge.affinity) * 2.2)
            theme.accent.withAlphaComponent(0.22 + CGFloat(edge.affinity) * 0.35).setStroke()
            path.stroke()

            guard edge.affinity >= 0.35 else { continue }

            let dx = pt.x - centerPt.x
            let dy = pt.y - centerPt.y
            let tStart = min(
                abs(dx) > 0.001 ? (centerRect.width * 0.5) / abs(dx) : 1.0,
                abs(dy) > 0.001 ? (centerRect.height * 0.5) / abs(dy) : 1.0
            )
            let tEndDelta = min(
                abs(dx) > 0.001 ? (nodeRect.width * 0.5) / abs(dx) : 1.0,
                abs(dy) > 0.001 ? (nodeRect.height * 0.5) / abs(dy) : 1.0
            )
            let t0 = min(0.95, tStart)
            let t1 = max(t0, 1.0 - tEndDelta)
            let visibleChordLen = hypot(dx * (t1 - t0), dy * (t1 - t0))

            let badgeText = "\(edge.relationLabel)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: DesignTokens.fontMicro(10),
                .foregroundColor: theme.inkSecondary,
            ]
            let ts = badgeText.size(withAttributes: attrs)
            let badgeW = ts.width + 12
            guard visibleChordLen >= badgeW + 2 else { continue }

            let tMid = (t0 + t1) * 0.5
            let mt = 1.0 - tMid
            let labelPos = NSPoint(
                x: mt * mt * mt * centerPt.x + 3 * mt * mt * tMid * ctrl1.x + 3 * mt * tMid * tMid * ctrl2.x + tMid * tMid * tMid * pt.x,
                y: mt * mt * mt * centerPt.y + 3 * mt * mt * tMid * ctrl1.y + 3 * mt * tMid * tMid * ctrl2.y + tMid * tMid * tMid * pt.y
            )
            let bRect = NSRect(x: labelPos.x - badgeW / 2, y: labelPos.y - ts.height / 2 - 2.5, width: badgeW, height: ts.height + 5)
            pendingBadges.append(RelationBadgeCandidate(rect: bRect, text: badgeText, attrs: attrs))
        }

        // 2. 绘制外围关联节点
        for (i, entry, edge, _, rect) in computedPositions {
            let isSel = (selectedIndex == i)
            let rightPart =
                entry.isDirectory
                ? GotooL10n.text("spatial.canvas.folder", defaultValue: "Folder")
                : entry.formattedSize
            let subtitleText = GotooL10n.format(
                "spatial.canvas.relation_subtitle",
                defaultValue: "Related %lld%% · %@",
                Int64((edge.affinity * 100).rounded()),
                rightPart
            )
            drawNodeCard(
                rect: rect,
                icon: ThumbnailService.shared.immediateIcon(for: entry, size: geom.neighborIconSize),
                title: entry.name,
                subtitle: subtitleText,
                isFocus: false,
                isSelected: isSel,
                theme: theme
            )
            nodeRects.append((i, entry, rect))
        }

        // 3. 在可见边中点绘制非重叠关系胶囊
        let allCardRects = [centerRect] + computedPositions.map(\.4)
        var placedBadgeRects: [NSRect] = []
        for badge in pendingBadges {
            let padded = badge.rect.insetBy(dx: -1.5, dy: -1.5)
            let hitsCard = allCardRects.contains { $0.intersects(padded) }
            let hitsBadge = placedBadgeRects.contains { $0.intersects(padded) }
            guard !hitsCard && !hitsBadge else { continue }
            placedBadgeRects.append(badge.rect)
            let bPath = NSBezierPath(roundedRect: badge.rect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
            (theme.isDark ? theme.surfaceRaised.withAlphaComponent(0.95) : theme.surfaceRaised).setFill()
            bPath.fill()
            theme.hairline.scalingAlpha(by: theme.isDark ? 1.0 : 0.85).setStroke()
            bPath.lineWidth = 0.75
            bPath.stroke()
            badge.text.draw(at: NSPoint(x: badge.rect.minX + 6, y: badge.rect.minY + 2.5), withAttributes: badge.attrs)
        }

        // 4. 绘制中心焦点节点
        drawNodeCard(
            rect: centerRect,
            icon: ThumbnailService.shared.immediateIcon(for: focus, size: geom.centerIconSize),
            title: focus.name,
            subtitle: "\(focus.localizedKind) · \(focus.formattedSize)",
            isFocus: true,
            isSelected: selectedIndex == -1,
            theme: theme
        )
        nodeRects.append((-1, focus, centerRect))

        if isKeyboardFocused {
            let selectedRect = nodeRects.first(where: { $0.index == selectedIndex })?.rect ?? centerRect
            let selectedCornerRadius = cardGeometrySpec(forZoom: zoom, isFocus: selectedIndex == -1).cornerRadius
            let focusRingTarget = selectedRect.insetBy(dx: -1.5, dy: -1.5)
            if focusRingTarget.width > 1, focusRingTarget.height > 1 {
                Self.drawFocusRing(in: focusRingTarget, cornerRadius: selectedCornerRadius + 1.5, lineWidth: 1.5)
            }
        }
    }

    private func drawNodeCard(rect: NSRect, icon: NSImage?, title: String, subtitle: String, isFocus: Bool, isSelected: Bool, theme: ResolvedTheme) {
        let layout = computeCardTextLayout(in: rect, hasIcon: icon != nil, isFocus: isFocus, zoom: zoom)
        let path = NSBezierPath(roundedRect: rect, xRadius: layout.cornerRadius, yRadius: layout.cornerRadius)
        if isFocus {
            theme.surfaceRaised.setFill()
        } else if isSelected {
            theme.rowSelected.setFill()
        } else {
            (theme.isDark ? theme.surfaceRaised.withAlphaComponent(0.88) : theme.surfaceBackground).setFill()
        }
        path.fill()
        if isFocus || isSelected {
            theme.accent.withAlphaComponent(isFocus ? 0.72 : 0.60).setStroke()
            path.lineWidth = isFocus ? 1.2 : 1.0
        } else if theme.isIncreasedContrast {
            theme.strokeStrong.setStroke()
            path.lineWidth = DesignTokens.strokeRegular
        } else {
            (theme.isDark ? theme.strokeStrong.withAlphaComponent(0.75) : theme.hairline).setStroke()
            path.lineWidth = DesignTokens.strokeHairline
        }
        path.stroke()

        if let icon, let iconRect = layout.iconRect {
            icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        }

        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingMiddle
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: layout.titleFont,
            .foregroundColor: theme.inkPrimary,
            .paragraphStyle: para,
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: layout.subtitleFont,
            .foregroundColor: theme.inkSecondary,
            .paragraphStyle: para,
        ]
        (title as NSString).draw(with: layout.titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: titleAttrs)
        (subtitle as NSString).draw(with: layout.subtitleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: subAttrs)
    }

    override func magnify(with event: NSEvent) {
        setZoom(zoom * (1.0 + event.magnification))
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            let delta = event.scrollingDeltaY * 0.015
            setZoom(zoom + delta)
        } else {
            panBy(dx: event.scrollingDeltaX, dy: -event.scrollingDeltaY)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        clearKeyboardFocusRing()
        let pt = convert(event.locationInWindow, from: nil)
        for node in nodeRects.reversed() where node.rect.contains(pt) {
            selectedIndex = node.index
            needsDisplay = true
            if event.clickCount == 2 {
                onOpenEntry?(node.entry)
            } else {
                onSelectEntry?(node.entry)
            }
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
            return
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "0" {
            resetViewport()
            return
        }
        if event.charactersIgnoringModifiers == " " {
            onQuickLook?()
            return
        }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 123 && mods.isEmpty && (neighbors.isEmpty || selectedIndex <= -1) {
            if onNavigateToSidebar?() == true {
                return
            }
        }
        guard !neighbors.isEmpty else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 124, 125:  // Right / Down
            selectedIndex = (selectedIndex + 1) >= neighbors.count ? -1 : (selectedIndex + 1)
            let chosen = selectedIndex == -1 ? focus : neighbors[safe: selectedIndex]?.entry
            if let chosen { onSelectEntry?(chosen) }
            needsDisplay = true
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        case 123, 126:  // Left / Up
            selectedIndex = selectedIndex <= -1 ? (neighbors.count - 1) : (selectedIndex - 1)
            let chosen = selectedIndex == -1 ? focus : neighbors[safe: selectedIndex]?.entry
            if let chosen { onSelectEntry?(chosen) }
            needsDisplay = true
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        case 36:  // Return
            if selectedIndex >= 0, let entry = neighbors[safe: selectedIndex]?.entry {
                onFocusEntry?(entry)
            } else if let focus {
                onOpenEntry?(focus)
            }
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: - NSAccessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? {
        GotooL10n.text("spatial.canvas.a11y", defaultValue: "File Relation Map")
    }

    override func accessibilityChildren() -> [Any]? {
        var children: [Any] = []
        if let focus {
            if nodeRects.count != displayedCount {
                recomputeNodeRects()
            }
            let openActionTitle = GotooL10n.text("menu.file.open", defaultValue: "Open")
            let focusActionTitle = GotooL10n.text("spatial.relation.action.focus", defaultValue: "Focus on item")
            let focusProxy = GotooAccessibilityProxyElement(
                hostView: self,
                role: .button,
                localFrame: { [weak self] in
                    self?.nodeRects.first(where: { $0.index == -1 })?.rect ?? .zero
                },
                label: {
                    GotooL10n.format(
                        "spatial.canvas.a11y.focusFormat",
                        defaultValue: "%@, center focus, %@",
                        focus.name,
                        focus.localizedKind
                    )
                },
                value: { [weak self] in (self?.selectedIndex == -1) ? 1 : 0 },
                isSelected: { [weak self] in self?.selectedIndex == -1 },
                onPress: { [weak self] in
                    guard let self else { return false }
                    self.selectedIndex = -1
                    self.needsDisplay = true
                    self.onSelectEntry?(focus)
                    NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
                    return true
                },
                customActions: { [weak self] in
                    [
                        NSAccessibilityCustomAction(name: openActionTitle) { [weak self] in
                            MainActor.assumeIsolated {
                                guard let self else { return false }
                                self.selectedIndex = -1
                                self.needsDisplay = true
                                self.onOpenEntry?(focus)
                                return true
                            }
                        }
                    ]
                }
            )
            children.append(focusProxy)

            for (i, pair) in neighbors.enumerated() {
                let entry = pair.entry
                let edge = pair.edge
                let affinityPercent = Int((edge.affinity * 100).rounded())
                let neighborProxy = GotooAccessibilityProxyElement(
                    hostView: self,
                    role: .button,
                    localFrame: { [weak self] in
                        self?.nodeRects.first(where: { $0.index == i })?.rect ?? .zero
                    },
                    label: {
                        GotooL10n.format(
                            "spatial.canvas.a11y.nodeFormat",
                            defaultValue: "%@, %@, affinity %lld%%",
                            entry.name,
                            edge.relationLabel,
                            Int64(affinityPercent)
                        )
                    },
                    value: { [weak self] in (self?.selectedIndex == i) ? 1 : 0 },
                    isSelected: { [weak self] in self?.selectedIndex == i },
                    onPress: { [weak self] in
                        guard let self else { return false }
                        self.selectedIndex = i
                        self.needsDisplay = true
                        self.onSelectEntry?(entry)
                        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
                        return true
                    },
                    customActions: { [weak self] in
                        [
                            NSAccessibilityCustomAction(name: focusActionTitle) { [weak self] in
                                MainActor.assumeIsolated {
                                    guard let self else { return false }
                                    self.selectedIndex = -1
                                    self.needsDisplay = true
                                    self.onFocusEntry?(entry)
                                    return true
                                }
                            },
                            NSAccessibilityCustomAction(name: openActionTitle) { [weak self] in
                                MainActor.assumeIsolated {
                                    guard let self else { return false }
                                    self.selectedIndex = i
                                    self.needsDisplay = true
                                    self.onOpenEntry?(entry)
                                    return true
                                }
                            },
                        ]
                    }
                )
                children.append(neighborProxy)
            }
        }

        if !panPadContainer.isHidden {
            children.append(panPadContainer)
        }

        return children
    }
}

@MainActor
final class ClusterItemButton: NSButton {
    var onOpenAction: (() -> Void)?
    var isRowSelected = false {
        didSet {
            if isRowSelected != oldValue {
                refreshBackgroundColor()
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
    }
    private var isHovered = false {
        didSet {
            if isHovered != oldValue {
                refreshBackgroundColor()
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.radiusControl
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
        super.mouseEntered(with: event)
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
    }

    func refreshBackgroundColor() {
        let theme = AppState.shared.resolvedTheme
        let bg: NSColor
        if isRowSelected {
            bg = theme.rowSelected
        } else if isHovered {
            bg = theme.controlHover
        } else {
            bg = .clear
        }
        layer?.backgroundColor = bg.cgColor
    }

    override func accessibilityLabel() -> String? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty { return trimmedTitle }
        if let tt = toolTip?.trimmingCharacters(in: .whitespacesAndNewlines), !tt.isEmpty {
            return tt
        }
        if let superLabel = super.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines), !superLabel.isEmpty {
            return superLabel
        }
        return GotooL10n.text("spatial.cluster.itemA11yFallback", defaultValue: "Cluster item")
    }

    override func accessibilityValue() -> Any? {
        isRowSelected ? 1 : 0
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods.isEmpty && (event.keyCode == 36 || event.keyCode == 76) {
            onOpenAction?()
            return
        }
        super.keyDown(with: event)
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard onOpenAction != nil else { return nil }
        let openActionTitle = GotooL10n.text("menu.file.open", defaultValue: "Open")
        return [
            NSAccessibilityCustomAction(name: openActionTitle) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let onOpenAction = self.onOpenAction else { return false }
                    onOpenAction()
                    return true
                }
            }
        ]
    }

    override func isAccessibilitySelected() -> Bool {
        isRowSelected
    }
}
