import AppKit
import GotooAI
import QuartzCore

/// 单个文件浏览窗格：激活指示条 + 窗格微顶栏 + 全视图 FileBrowserView + 目录监听。
@MainActor
public final class PaneView: NSView {

    public let paneID: UUID

    public var onActivated: ((UUID) -> Void)?
    public var onNavigate: ((UUID, URL) -> Void)?
    public var onBack: ((UUID) -> Void)?
    public var onForward: ((UUID) -> Void)?
    public var onUp: ((UUID) -> Void)?
    public var onViewModeChanged: ((UUID, ViewMode) -> Void)?
    public var onOpenEntry: ((UUID, FileEntry) -> Void)?
    public var onOpenSelectedEntries: ((UUID, [FileEntry]) -> Void)?
    public var onSelectionChanged: ((UUID, [FileEntry]) -> Void)?
    public var onSortChanged: ((UUID, SortKey) -> Void)?
    public var onInlineRename: ((UUID, FileEntry, String) -> Void)?
    public var onInlineRenameInColumn: ((UUID, FileEntry, String, Int) -> Void)?
    public var onRenameRequested: ((UUID) -> Void)?
    public var onRequestBatchRename: ((UUID) -> Void)?
    public var onCancelOrClearSelection: ((UUID) -> Void)?
    public var onQuickLook: ((UUID) -> Void)?
    public var onDeleteRequested: ((UUID) -> Void)?
    public var onDropURLs: ((UUID, [URL], URL, Bool) -> Void)?
    public var onContextMenuRequested: ((UUID, [FileEntry]) -> NSMenu)?
    public var onCopyToOtherPane: ((UUID) -> Void)?
    public var onMoveToOtherPane: ((UUID) -> Void)?
    public var onToggleMaximize: ((UUID) -> Void)?
    public var onDirectoryChangedExternally: ((UUID) -> Void)?
    public var onOrganizeFolder: ((UUID) -> Void)?
    public var onDedupeFolder: ((UUID) -> Void)?
    public var onStashEntries: (([FileEntry]) -> Void)?
    public var onMaterializeCluster: ((UUID, SemanticCluster, URL) -> Void)?
    public var onRequestSpatialRelations: ((UUID, FileEntry, URL) -> Void)?
    public var onNavigateToSidebar: ((UUID) -> Bool)?

    public let header = PaneHeaderBar(frame: .zero)
    public let browserView = FileBrowserView(frame: .zero)
    private let shadowHost = NSView(frame: .zero)
    private let cardContainer = NSView(frame: .zero)
    private let inactiveOverlay = BackgroundView(frame: .zero)
    private let innerRimLayer = CALayer()
    private let glowBorderLayer = CALayer()
    private let watcher = DirectoryWatcher()

    private var headerVisible = false
    private var isActivePane = true
    public private(set) var locationColorHex: String?
    public private(set) var locationIndicationMode: LocationIndicationMode = .outline
    public private(set) var isExternalOrRemoteLocation: Bool = false

    public init(paneID: UUID) {
        self.paneID = paneID
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.cornerRadius = DesignTokens.paneCornerRadius

        shadowHost.wantsLayer = true
        shadowHost.layer?.masksToBounds = false
        shadowHost.layer?.cornerRadius = DesignTokens.paneCornerRadius

        cardContainer.wantsLayer = true
        cardContainer.layer?.cornerRadius = DesignTokens.paneCornerRadius
        cardContainer.layer?.masksToBounds = true

        inactiveOverlay.isHidden = true
        inactiveOverlay.ignoresHitTest = true

        header.onBack = { [weak self] in guard let self else { return }; self.onBack?(self.paneID) }
        header.onForward = { [weak self] in guard let self else { return }; self.onForward?(self.paneID) }
        header.onUp = { [weak self] in guard let self else { return }; self.onUp?(self.paneID) }
        header.onCopyOther = { [weak self] in guard let self else { return }; self.onCopyToOtherPane?(self.paneID) }
        header.onMoveOther = { [weak self] in guard let self else { return }; self.onMoveToOtherPane?(self.paneID) }
        header.onToggleMaximize = { [weak self] in guard let self else { return }; self.onToggleMaximize?(self.paneID) }

        browserView.onOpen = { [weak self] e in guard let self else { return }; self.onOpenEntry?(self.paneID, e) }
        browserView.onOpenSelectedEntries = { [weak self] ents in guard let self else { return }; self.onOpenSelectedEntries?(self.paneID, ents) }
        browserView.onSelectionChanged = { [weak self] sel in guard let self else { return }; self.onSelectionChanged?(self.paneID, sel) }
        browserView.onSortChanged = { [weak self] k in guard let self else { return }; self.onSortChanged?(self.paneID, k) }
        browserView.onInlineRename = { [weak self] e, n in guard let self else { return }; self.onInlineRename?(self.paneID, e, n) }
        browserView.onInlineRenameInColumn = { [weak self] e, n, depth in guard let self else { return }; self.onInlineRenameInColumn?(self.paneID, e, n, depth) }
        browserView.onRenameRequested = { [weak self] in guard let self else { return }; self.onRenameRequested?(self.paneID) }
        browserView.onRequestBatchRename = { [weak self] in guard let self else { return }; self.onRequestBatchRename?(self.paneID) }
        browserView.onCancelOrClearSelection = { [weak self] in guard let self else { return }; self.onCancelOrClearSelection?(self.paneID) }
        browserView.onQuickLook = { [weak self] in guard let self else { return }; self.onQuickLook?(self.paneID) }
        browserView.onGoUp = { [weak self] in guard let self else { return }; self.onUp?(self.paneID) }
        browserView.onDeleteRequested = { [weak self] in guard let self else { return }; self.onDeleteRequested?(self.paneID) }
        browserView.onDropURLs = { [weak self] u, d, c in guard let self else { return }; self.onDropURLs?(self.paneID, u, d, c) }
        browserView.onContextMenuRequested = { [weak self] t in guard let self else { return NSMenu() }; return self.onContextMenuRequested?(self.paneID, t) ?? NSMenu() }
        browserView.onFocused = { [weak self] in guard let self else { return }; self.onActivated?(self.paneID) }
        browserView.onOrganizeFolder = { [weak self] in guard let self else { return }; self.onOrganizeFolder?(self.paneID) }
        browserView.onDedupeFolder = { [weak self] in guard let self else { return }; self.onDedupeFolder?(self.paneID) }
        browserView.onStashEntries = { [weak self] ents in self?.onStashEntries?(ents) }
        browserView.onMaterializeCluster = { [weak self] cl, dir in
            guard let self else { return }
            self.onMaterializeCluster?(self.paneID, cl, dir)
        }
        browserView.onRequestSpatialRelations = { [weak self] entry, dir in
            guard let self else { return }
            self.onRequestSpatialRelations?(self.paneID, entry, dir)
        }
        browserView.onNavigateToSidebar = { [weak self] in
            guard let self else { return false }
            return self.onNavigateToSidebar?(self.paneID) ?? false
        }

        watcher.onChange = { [weak self] in
            guard let self else { return }
            self.onDirectoryChangedExternally?(self.paneID)
        }

        addSubview(shadowHost)
        shadowHost.addSubview(cardContainer)
        cardContainer.addSubview(header)
        cardContainer.addSubview(browserView)
        cardContainer.addSubview(inactiveOverlay)

        innerRimLayer.cornerRadius = max(0, DesignTokens.paneCornerRadius - 0.75)
        innerRimLayer.borderWidth = 0.75
        cardContainer.layer?.addSublayer(innerRimLayer)

        glowBorderLayer.isHidden = true
        glowBorderLayer.borderWidth = 0
        glowBorderLayer.cornerRadius = max(0, DesignTokens.paneCornerRadius - 1)
        cardContainer.layer?.addSublayer(glowBorderLayer)
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowHost.frame = bounds
        cardContainer.frame = shadowHost.bounds
        let hh: CGFloat = headerVisible ? DesignTokens.paneHeaderHeight : 0
        header.isHidden = !headerVisible
        header.frame = NSRect(x: 0, y: bounds.height - hh, width: bounds.width, height: hh)
        browserView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - hh))
        inactiveOverlay.frame = bounds
        innerRimLayer.frame = cardContainer.bounds.insetBy(dx: 0.75, dy: 0.75)
        glowBorderLayer.frame = cardContainer.bounds.insetBy(dx: 1, dy: 1)
        let r = DesignTokens.paneCornerRadius
        let roundedPath = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        shadowHost.layer?.shadowPath = roundedPath
        layer?.shadowPath = roundedPath
        if !glowBorderLayer.isHidden {
            glowBorderLayer.shadowPath = CGPath(roundedRect: glowBorderLayer.bounds, cornerWidth: max(0, r - 1), cornerHeight: max(0, r - 1), transform: nil)
        }
        CATransaction.commit()
    }

    public func configure(
        pane: PaneState,
        isActive: Bool,
        showHeader: Bool,
        isMultiPane: Bool,
        isMaximized: Bool,
        syncOn: Bool
    ) {
        self.isActivePane = isActive
        self.headerVisible = showHeader

        let displayPath: String?
        if pane.activeCloudAccountID != nil {
            let crumbs = pane.cloudBreadcrumbs.map(\.name)
            displayPath = crumbs.isEmpty ? pane.currentURL.absoluteString : crumbs.joined(separator: " / ")
        } else if pane.activeServerID != nil {
            displayPath = pane.remotePath ?? pane.currentURL.absoluteString
        } else {
            displayPath = nil
        }

        let canUp: Bool
        if pane.activeCloudAccountID != nil {
            canUp = pane.cloudBreadcrumbs.count > 1
        } else if pane.activeServerID != nil {
            canUp = (pane.remotePath ?? "/") != "/"
        } else {
            canUp = pane.currentURL.path != "/"
        }

        header.configure(
            url: pane.currentURL,
            canBack: pane.canGoBack,
            canForward: pane.canGoForward,
            isActive: isActive,
            isMultiPane: isMultiPane,
            isMaximized: isMaximized,
            syncOn: syncOn,
            hasSelection: !pane.selectedEntries.isEmpty,
            displayPath: displayPath,
            canUp: canUp
        )
        isMultiPaneLayout = isMultiPane
        browserView.setActivePane(isActive)
        browserView.setMultiPane(isMultiPane)
        browserView.update(pane: pane)

        if !pane.isSearching && pane.currentURL.isFileURL && !pane.currentURL.path.isEmpty && pane.activeServerID == nil && pane.activeCloudAccountID == nil {
            watcher.watch(url: pane.currentURL)
        } else {
            watcher.stop()
        }

        let state = AppState.shared
        let locKey = state.locationKey(forPane: pane)
        let colorHex = locKey.flatMap { state.locationColorHex(forLocationKey: $0) }
        updateLocationAppearance(
            colorHex: colorHex,
            mode: state.settings.locationIndicationMode,
            isExternalOrRemote: locKey != nil
        )

        applyActiveAppearance(isMultiPane: isMultiPane)
        needsLayout = true
    }

    public func updateLocationAppearance(
        colorHex: String?,
        mode: LocationIndicationMode,
        isExternalOrRemote: Bool
    ) {
        self.locationColorHex = colorHex
        self.locationIndicationMode = mode
        self.isExternalOrRemoteLocation = isExternalOrRemote

        header.updateLocationAppearance(colorHex: colorHex, isExternalOrRemote: isExternalOrRemote)
        applyLocationRingAppearance()
    }

    private func applyLocationRingAppearance() {
        let theme = AppState.shared.resolvedTheme
        let r = DesignTokens.paneCornerRadius
        let roundedPath = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        cardContainer.layer?.backgroundColor = theme.canvasBackground.cgColor
        innerRimLayer.borderColor = theme.paneInnerRim.cgColor
        shadowHost.layer?.shadowColor = NSColor.black.cgColor
        shadowHost.layer?.shadowOpacity = theme.paneShadowOpacity
        shadowHost.layer?.shadowRadius = 4.5
        shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -2)
        shadowHost.layer?.shadowPath = roundedPath

        guard isExternalOrRemoteLocation, locationIndicationMode != .off else {
            layer?.borderWidth = 0
            layer?.borderColor = nil
            layer?.shadowOpacity = 0
            layer?.shadowRadius = 0

            cardContainer.layer?.borderWidth = DesignTokens.strokeHairline
            cardContainer.layer?.borderColor = (theme.isDark ? theme.hairline.scalingAlpha(by: 0.75) : theme.hairline).cgColor
            glowBorderLayer.isHidden = true
            glowBorderLayer.borderWidth = 0
            glowBorderLayer.shadowOpacity = 0
            return
        }

        let baseColor = locationColorHex.flatMap { LocationColorPalette.nsColor(fromHex: $0) } ?? theme.accent
        let borderAlpha: CGFloat = isActivePane ? 0.85 : 0.45

        switch locationIndicationMode {
        case .off:
            break
        case .outline:
            cardContainer.layer?.borderWidth = 0
            layer?.borderWidth = 1.5
            layer?.borderColor = baseColor.withAlphaComponent(borderAlpha).cgColor
            layer?.shadowOpacity = 0
            layer?.shadowRadius = 0
            glowBorderLayer.isHidden = true
            glowBorderLayer.borderWidth = 0
            glowBorderLayer.shadowOpacity = 0
        case .softGlow:
            cardContainer.layer?.borderWidth = 0
            layer?.borderWidth = 1.5
            layer?.borderColor = baseColor.withAlphaComponent(isActivePane ? 0.92 : 0.50).cgColor
            layer?.shadowColor = baseColor.cgColor
            layer?.shadowOpacity = isActivePane ? 0.35 : 0.16
            layer?.shadowRadius = isActivePane ? 7.0 : 4.0
            layer?.shadowOffset = .zero
            layer?.shadowPath = roundedPath

            glowBorderLayer.isHidden = false
            glowBorderLayer.frame = cardContainer.bounds.insetBy(dx: 1, dy: 1)
            glowBorderLayer.borderWidth = 1.5
            glowBorderLayer.borderColor = baseColor.withAlphaComponent(isActivePane ? 0.30 : 0.14).cgColor
            glowBorderLayer.shadowColor = baseColor.cgColor
            glowBorderLayer.shadowOpacity = isActivePane ? 0.40 : 0.18
            glowBorderLayer.shadowRadius = isActivePane ? 7.0 : 3.5
            glowBorderLayer.shadowOffset = .zero
            glowBorderLayer.shadowPath = CGPath(roundedRect: glowBorderLayer.bounds, cornerWidth: max(0, r - 1), cornerHeight: max(0, r - 1), transform: nil)
        }
    }

    public func applyTheme(isMultiPane: Bool) {
        browserView.applyTheme()
        header.applyTheme()
        applyActiveAppearance(isMultiPane: isMultiPane)
        self.locationIndicationMode = AppState.shared.settings.locationIndicationMode
        applyLocationRingAppearance()
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        header.setTypographyTier(tier)
        browserView.setTypographyTier(tier)
    }

    public func refreshWindowFocusState() {
        browserView.refreshWindowFocusState()
    }

    private var isMultiPaneLayout = false

    private func applyActiveAppearance(isMultiPane: Bool) {
        isMultiPaneLayout = isMultiPane
        applyLocationRingAppearance()
        let theme = AppState.shared.resolvedTheme
        if isMultiPane && !isActivePane {
            inactiveOverlay.isHidden = false
            inactiveOverlay.backgroundColor = theme.paneInactiveDim
        } else {
            inactiveOverlay.isHidden = true
        }
    }

    public override func mouseDown(with event: NSEvent) {
        onActivated?(paneID)
        super.mouseDown(with: event)
    }
}

/// 窗格顶栏（激活指示条 + 微型导航 + 跨窗格传输 + 最大化）。
@MainActor
public final class PaneHeaderBar: NSView {

    public var onBack: (() -> Void)?
    public var onForward: (() -> Void)?
    public var onUp: (() -> Void)?
    public var onCopyOther: (() -> Void)?
    public var onMoveOther: (() -> Void)?
    public var onToggleMaximize: (() -> Void)?

    private let backBtn = IconToolButton(symbol: "chevron.left", tooltip: "窗格后退 (⌘[)")
    private let fwdBtn = IconToolButton(symbol: "chevron.right", tooltip: "窗格前进 (⌘])")
    private let upBtn = IconToolButton(symbol: "arrow.up", tooltip: "上一级 (⌘↑)")
    private let pathLabel = NSTextField.gotooOpticallyCenteredLabel("", lineBreakMode: .byTruncatingHead)
    private let syncBadge = NSTextField.gotooOpticallyCenteredLabel("同步", alignment: .center)
    private let copyOtherBtn = IconToolButton(symbol: "doc.on.doc", tooltip: "复制到另一窗格")
    private let moveOtherBtn = IconToolButton(symbol: "arrow.right.doc.on.clipboard", tooltip: "移动到另一窗格")
    private let maxBtn = IconToolButton(symbol: "arrow.up.left.and.arrow.down.right", tooltip: "最大化/还原窗格 (⇧⌘M)")

    private var isActive = true
    private var isMultiPane = false
    private var syncOn = false
    public var locationColorHex: String?
    public var isExternalOrRemoteLocation: Bool = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        backBtn.onClick = { [weak self] in self?.onBack?() }
        fwdBtn.onClick = { [weak self] in self?.onForward?() }
        upBtn.onClick = { [weak self] in self?.onUp?() }
        copyOtherBtn.onClick = { [weak self] in self?.onCopyOther?() }
        moveOtherBtn.onClick = { [weak self] in self?.onMoveOther?() }
        maxBtn.onClick = { [weak self] in self?.onToggleMaximize?() }

        pathLabel.font = DesignTokens.fontSmall(11)
        pathLabel.lineBreakMode = .byTruncatingHead
        syncBadge.font = DesignTokens.fontMicro(10)
        syncBadge.isHidden = true
        for v: NSView in [backBtn, fwdBtn, upBtn, pathLabel, syncBadge, copyOtherBtn, moveOtherBtn, maxBtn] {
            addSubview(v)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func applyTheme() {
        for btn in [backBtn, fwdBtn, upBtn, copyOtherBtn, moveOtherBtn, maxBtn] {
            btn.needsDisplay = true
        }
        needsDisplay = true
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        let scale = DesignTokens.typography(for: tier)
        pathLabel.font = scale.metaFont
        syncBadge.font = scale.microFont
        needsLayout = true
    }

    public func updateLocationAppearance(colorHex: String?, isExternalOrRemote: Bool) {
        self.locationColorHex = colorHex
        self.isExternalOrRemoteLocation = isExternalOrRemote
        needsDisplay = true
    }

    public func configure(
        url: URL,
        canBack: Bool,
        canForward: Bool,
        isActive: Bool,
        isMultiPane: Bool,
        isMaximized: Bool,
        syncOn: Bool,
        hasSelection: Bool = true,
        displayPath: String? = nil,
        canUp: Bool = true
    ) {
        self.isActive = isActive
        self.isMultiPane = isMultiPane
        self.syncOn = syncOn

        if let displayPath, !displayPath.isEmpty {
            pathLabel.stringValue = displayPath
        } else if !url.isFileURL {
            pathLabel.stringValue = url.absoluteString
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let p = url.path
            pathLabel.stringValue = p.hasPrefix(home) ? ("~" + p.dropFirst(home.count)) : p
        }
        backBtn.isEnabled = canBack
        fwdBtn.isEnabled = canForward
        upBtn.isEnabled = canUp
        backBtn.toolTip = GotooTooltipController.tooltipText("窗格后退", action: .goBack)
        fwdBtn.toolTip = GotooTooltipController.tooltipText("窗格前进", action: .goForward)
        upBtn.toolTip = GotooTooltipController.tooltipText("上一级", action: .goUp)
        maxBtn.toolTip = GotooTooltipController.tooltipText(isMaximized ? "还原窗格" : "最大化窗格", action: .maximizePane)
        let showTransferBtns = isMultiPane && isActive
        copyOtherBtn.isHidden = !showTransferBtns
        moveOtherBtn.isHidden = !showTransferBtns
        copyOtherBtn.isEnabled = hasSelection
        moveOtherBtn.isEnabled = hasSelection
        maxBtn.isHidden = !isMultiPane
        syncBadge.isHidden = !(isMultiPane && syncOn)
        for b in [backBtn, fwdBtn, upBtn] {
            b.isHidden = true
        }
        maxBtn.symbolName = isMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        let ctrlAlpha: CGFloat = isActive ? 1.0 : 0.55
        for b in [backBtn, fwdBtn, upBtn, maxBtn] {
            b.alphaValue = ctrlAlpha
        }
        needsLayout = true
        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let y = (h - 20) / 2
        let x: CGFloat = 12
        for b in [backBtn, fwdBtn, upBtn] {
            b.frame = .zero
        }

        var rx = bounds.width - 10
        if isMultiPane {
            rx -= 22
            maxBtn.frame = NSRect(x: rx, y: y, width: 20, height: 20)
            if isActive {
                rx -= 24
                moveOtherBtn.frame = NSRect(x: rx, y: y, width: 20, height: 20)
                rx -= 22
                copyOtherBtn.frame = NSRect(x: rx, y: y, width: 20, height: 20)
            }
            if syncOn {
                rx -= 30
                syncBadge.frame = NSRect(x: rx, y: 0, width: 26, height: h)
            }
        }
        let dotOffset: CGFloat = isExternalOrRemoteLocation ? 12 : 0
        pathLabel.frame = NSRect(x: x + dotOffset, y: 0, width: max(40, rx - x - 8 - dotOffset), height: h)
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        (isActive ? theme.surfaceBackground : theme.surfaceBackground.withAlphaComponent(0.65)).setFill()
        bounds.fill()

        pathLabel.textColor = isActive ? theme.inkPrimary : theme.inkSecondary
        syncBadge.textColor = theme.accent

        // 位置颜色精致圆点指示器 + 柔和顶部柔线（外接磁盘 / 云端 / 远程服务器 / 多窗格焦点）
        if isExternalOrRemoteLocation {
            let accentColor = locationColorHex.flatMap { LocationColorPalette.nsColor(fromHex: $0) }
                ?? theme.accent.withAlphaComponent(isActive ? 0.85 : 0.45)
            accentColor.withAlphaComponent(isActive ? 0.95 : 0.55).setFill()
            let dotY = (bounds.height - 6) / 2
            let dotX: CGFloat = 12
            NSBezierPath(ovalIn: NSRect(x: dotX, y: dotY, width: 6, height: 6)).fill()
            accentColor.withAlphaComponent(isActive ? 0.60 : 0.25).setFill()
            let topH: CGFloat = (isMultiPane && isActive) ? 2.0 : 1.5
            NSRect(x: 0, y: bounds.height - topH, width: bounds.width, height: topH).fill()
        } else if isMultiPane && isActive {
            theme.accent.withAlphaComponent(theme.isDark ? 0.65 : 0.68).setFill()
            NSRect(x: 0, y: bounds.height - 2.0, width: bounds.width, height: 2.0).fill()
        }
        theme.hairline.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 0.5).fill()
    }
}

/// 统一工作区多窗格容器（使用 GotooCanvasSplitView 实现 1 / 垂直2 / 水平2 / 三分屏（左一右二 / 左二右一 / 上一下二 / 上二下一） / 四分屏 可拖拽圆角卡片布局 + 最大化）。
@MainActor
public final class WorkspaceGridView: NSView, NSSplitViewDelegate {

    public var paneActionProxy: PaneViewActionProxy?
    public private(set) var paneViews: [UUID: PaneView] = [:]
    public private(set) var maximizedPaneID: UUID?

    private var rootSplit: NSSplitView?
    private var secondarySplits: [NSSplitView] = []
    private var layoutSignature: String = ""
    private var needsInitialDividerBalance = false
    private var hasSidebar = true
    private var hasPreview = true
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        for pv in paneViews.values {
            pv.setTypographyTier(tier)
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var contentInsetFrame: NSRect {
        let leftPad: CGFloat = hasSidebar ? 4 : DesignTokens.windowEdgeMargin
        let rightPad: CGFloat = hasPreview ? 0 : DesignTokens.windowEdgeMargin
        let topPad: CGFloat = 2
        let bottomPad: CGFloat = 2
        return NSRect(
            x: leftPad,
            y: bottomPad,
            width: max(120, bounds.width - leftPad - rightPad),
            height: max(80, bounds.height - topPad - bottomPad)
        )
    }

    public override func layout() {
        super.layout()
        let gridFrame = contentInsetFrame
        for sub in subviews {
            sub.frame = gridFrame
        }
        if needsInitialDividerBalance && gridFrame.width > 120 && gridFrame.height > 120 {
            needsInitialDividerBalance = false
            balanceSplitDividers()
        }
    }

    private func balanceSplitDividers() {
        let gridFrame = contentInsetFrame
        if let rootSplit {
            rootSplit.adjustSubviews()
            let total = rootSplit.isVertical ? gridFrame.width : gridFrame.height
            let pos = floor((total - rootSplit.dividerThickness) / 2)
            rootSplit.setPosition(pos, ofDividerAt: 0)
        }
        for subSplit in secondarySplits {
            subSplit.adjustSubviews()
            let total = subSplit.isVertical ? gridFrame.width : gridFrame.height
            subSplit.setPosition(floor((total - subSplit.dividerThickness) / 2), ofDividerAt: 0)
        }
    }

    public func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let total = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
        guard total >= 320 else { return proposedMinimumPosition }
        return min(proposedMinimumPosition + 160, max(proposedMinimumPosition, total - 160))
    }

    public func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let total = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
        guard total >= 320 else { return proposedMaximumPosition }
        return max(min(proposedMaximumPosition, 160), proposedMaximumPosition - 160)
    }

    public func toggleMaximize(paneID: UUID) {
        maximizedPaneID = (maximizedPaneID == paneID) ? nil : paneID
    }

    public func sync(
        tab: WindowTab,
        alwaysShowHeaders: Bool,
        hasSidebar: Bool = true,
        hasPreview: Bool = true
    ) {
        let paddingChanged = (self.hasSidebar != hasSidebar) || (self.hasPreview != hasPreview)
        self.hasSidebar = hasSidebar
        self.hasPreview = hasPreview
        if paddingChanged {
            needsLayout = true
        }

        let count = tab.layout.paneCount
        let activePanes = Array(tab.panes.prefix(count))
        let isMulti = count > 1

        // 创建或复用 PaneView
        let activeIDs = Set(activePanes.map(\.id))
        for (id, view) in paneViews where !activeIDs.contains(id) {
            view.removeFromSuperview()
            paneViews[id] = nil
        }

        var orderedViews: [PaneView] = []
        for pane in activePanes {
            let pv: PaneView
            if let existing = paneViews[pane.id] {
                pv = existing
            } else {
                pv = makePaneView(for: pane.id)
                paneViews[pane.id] = pv
            }
            orderedViews.append(pv)
        }

        if let maxID = maximizedPaneID, !activeIDs.contains(maxID) {
            maximizedPaneID = nil
        }

        let sig = "\(tab.layout.rawValue)|\(maximizedPaneID?.uuidString ?? "")|\(activePanes.map(\.id.uuidString).joined(separator: ","))"
        if sig != layoutSignature {
            layoutSignature = sig
            rebuildLayoutTree(layout: tab.layout, orderedViews: orderedViews)
        }

        for (pv, pane) in zip(orderedViews, activePanes) {
            pv.configure(
                pane: pane,
                isActive: pane.id == tab.activePaneID,
                showHeader: isMulti || alwaysShowHeaders,
                isMultiPane: isMulti,
                isMaximized: maximizedPaneID == pane.id,
                syncOn: tab.syncBrowsing
            )
        }
    }

    public func applyTheme(isMultiPane: Bool) {
        for pv in paneViews.values {
            pv.applyTheme(isMultiPane: isMultiPane)
        }
    }

    public func refreshWindowFocusState() {
        for pv in paneViews.values {
            pv.refreshWindowFocusState()
        }
    }

    public func activePaneView(for tab: WindowTab?) -> PaneView? {
        guard let id = tab?.activePaneID else { return paneViews.values.first }
        return paneViews[id]
    }

    public func paneView(for id: UUID) -> PaneView? {
        paneViews[id]
    }

    private func rebuildLayoutTree(layout: PaneLayout, orderedViews: [PaneView]) {
        for pv in paneViews.values {
            pv.removeFromSuperview()
            pv.translatesAutoresizingMaskIntoConstraints = true
        }
        subviews.forEach { $0.removeFromSuperview() }
        rootSplit = nil
        secondarySplits.removeAll()

        let gridFrame = contentInsetFrame
        if let maxID = maximizedPaneID, let maxView = paneViews[maxID] {
            maxView.frame = gridFrame
            maxView.autoresizingMask = [.width, .height]
            addSubview(maxView)
            return
        }

        switch layout {
        case .single:
            needsInitialDividerBalance = false
            if let first = orderedViews.first {
                first.frame = gridFrame
                first.autoresizingMask = [.width, .height]
                addSubview(first)
            }

        case .vertical:
            guard orderedViews.count >= 2 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            orderedViews[0].frame = NSRect(x: 0, y: 0, width: floor(w / 2), height: h)
            orderedViews[1].frame = NSRect(x: floor(w / 2) + 1, y: 0, width: ceil(w / 2), height: h)
            let split = makeSplitView(vertical: true)
            split.addArrangedSubview(orderedViews[0])
            split.addArrangedSubview(orderedViews[1])
            split.frame = gridFrame
            split.autoresizingMask = [.width, .height]
            addSubview(split)
            rootSplit = split
            needsInitialDividerBalance = true
            split.adjustSubviews()
            split.setPosition(floor((w - split.dividerThickness) / 2), ofDividerAt: 0)

        case .horizontal:
            guard orderedViews.count >= 2 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            orderedViews[0].frame = NSRect(x: 0, y: 0, width: w, height: floor(h / 2))
            orderedViews[1].frame = NSRect(x: 0, y: floor(h / 2) + 1, width: w, height: ceil(h / 2))
            let split = makeSplitView(vertical: false)
            split.addArrangedSubview(orderedViews[0])
            split.addArrangedSubview(orderedViews[1])
            split.frame = gridFrame
            split.autoresizingMask = [.width, .height]
            addSubview(split)
            rootSplit = split
            needsInitialDividerBalance = true
            split.adjustSubviews()
            split.setPosition(floor((h - split.dividerThickness) / 2), ofDividerAt: 0)

        case .leftOneRightTwo:
            guard orderedViews.count >= 3 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            let halfW = floor(w / 2)
            let halfH = floor(h / 2)
            orderedViews[0].frame = NSRect(x: 0, y: 0, width: halfW, height: h)
            orderedViews[1].frame = NSRect(x: 0, y: 0, width: ceil(w / 2), height: halfH)
            orderedViews[2].frame = NSRect(x: 0, y: halfH + 1, width: ceil(w / 2), height: ceil(h / 2))

            let right = makeSplitView(vertical: false)
            right.frame = NSRect(x: halfW + 1, y: 0, width: ceil(w / 2), height: h)
            right.addArrangedSubview(orderedViews[1])
            right.addArrangedSubview(orderedViews[2])

            let outer = makeSplitView(vertical: true)
            outer.addArrangedSubview(orderedViews[0])
            outer.addArrangedSubview(right)
            outer.frame = gridFrame
            outer.autoresizingMask = [.width, .height]
            addSubview(outer)

            rootSplit = outer
            secondarySplits = [right]
            needsInitialDividerBalance = true
            outer.adjustSubviews()
            outer.setPosition(floor((w - outer.dividerThickness) / 2), ofDividerAt: 0)
            right.adjustSubviews()
            right.setPosition(floor((h - right.dividerThickness) / 2), ofDividerAt: 0)

        case .leftTwoRightOne:
            guard orderedViews.count >= 3 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            let halfW = floor(w / 2)
            let halfH = floor(h / 2)
            orderedViews[0].frame = NSRect(x: 0, y: 0, width: halfW, height: halfH)
            orderedViews[1].frame = NSRect(x: 0, y: halfH + 1, width: halfW, height: ceil(h / 2))
            orderedViews[2].frame = NSRect(x: halfW + 1, y: 0, width: ceil(w / 2), height: h)

            let left = makeSplitView(vertical: false)
            left.frame = NSRect(x: 0, y: 0, width: halfW, height: h)
            left.addArrangedSubview(orderedViews[0])
            left.addArrangedSubview(orderedViews[1])

            let outer = makeSplitView(vertical: true)
            outer.addArrangedSubview(left)
            outer.addArrangedSubview(orderedViews[2])
            outer.frame = gridFrame
            outer.autoresizingMask = [.width, .height]
            addSubview(outer)

            rootSplit = outer
            secondarySplits = [left]
            needsInitialDividerBalance = true
            outer.adjustSubviews()
            outer.setPosition(floor((w - outer.dividerThickness) / 2), ofDividerAt: 0)
            left.adjustSubviews()
            left.setPosition(floor((h - left.dividerThickness) / 2), ofDividerAt: 0)

        case .topOneBottomTwo:
            guard orderedViews.count >= 3 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            let halfW = floor(w / 2)
            let halfH = floor(h / 2)
            orderedViews[0].frame = NSRect(x: 0, y: 0, width: w, height: halfH)
            orderedViews[1].frame = NSRect(x: 0, y: 0, width: halfW, height: halfH)
            orderedViews[2].frame = NSRect(x: halfW + 1, y: 0, width: ceil(w / 2), height: halfH)

            let bottom = makeSplitView(vertical: true)
            bottom.frame = NSRect(x: 0, y: halfH + 1, width: w, height: ceil(h / 2))
            bottom.addArrangedSubview(orderedViews[1])
            bottom.addArrangedSubview(orderedViews[2])

            let outer = makeSplitView(vertical: false)
            outer.addArrangedSubview(orderedViews[0])
            outer.addArrangedSubview(bottom)
            outer.frame = gridFrame
            outer.autoresizingMask = [.width, .height]
            addSubview(outer)

            rootSplit = outer
            secondarySplits = [bottom]
            needsInitialDividerBalance = true
            outer.adjustSubviews()
            outer.setPosition(floor((h - outer.dividerThickness) / 2), ofDividerAt: 0)
            bottom.adjustSubviews()
            bottom.setPosition(floor((w - bottom.dividerThickness) / 2), ofDividerAt: 0)

        case .topTwoBottomOne:
            guard orderedViews.count >= 3 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            let halfW = floor(w / 2)
            let halfH = floor(h / 2)
            orderedViews[0].frame = NSRect(x: 0, y: 0, width: halfW, height: halfH)
            orderedViews[1].frame = NSRect(x: halfW + 1, y: 0, width: ceil(w / 2), height: halfH)
            orderedViews[2].frame = NSRect(x: 0, y: halfH + 1, width: w, height: ceil(h / 2))

            let top = makeSplitView(vertical: true)
            top.frame = NSRect(x: 0, y: 0, width: w, height: halfH)
            top.addArrangedSubview(orderedViews[0])
            top.addArrangedSubview(orderedViews[1])

            let outer = makeSplitView(vertical: false)
            outer.addArrangedSubview(top)
            outer.addArrangedSubview(orderedViews[2])
            outer.frame = gridFrame
            outer.autoresizingMask = [.width, .height]
            addSubview(outer)

            rootSplit = outer
            secondarySplits = [top]
            needsInitialDividerBalance = true
            outer.adjustSubviews()
            outer.setPosition(floor((h - outer.dividerThickness) / 2), ofDividerAt: 0)
            top.adjustSubviews()
            top.setPosition(floor((w - top.dividerThickness) / 2), ofDividerAt: 0)

        case .quartered:
            guard orderedViews.count >= 4 else { return }
            let w = max(320, gridFrame.width)
            let h = max(200, gridFrame.height)
            let halfW = floor(w / 2)
            let halfH = floor(h / 2)
            for v in orderedViews {
                v.frame = NSRect(x: 0, y: 0, width: halfW, height: halfH)
            }
            let top = makeSplitView(vertical: true)
            top.frame = NSRect(x: 0, y: 0, width: w, height: halfH)
            top.addArrangedSubview(orderedViews[0])
            top.addArrangedSubview(orderedViews[1])

            let bottom = makeSplitView(vertical: true)
            bottom.frame = NSRect(x: 0, y: halfH + 1, width: w, height: halfH)
            bottom.addArrangedSubview(orderedViews[2])
            bottom.addArrangedSubview(orderedViews[3])

            let outer = makeSplitView(vertical: false)
            outer.addArrangedSubview(top)
            outer.addArrangedSubview(bottom)
            outer.frame = gridFrame
            outer.autoresizingMask = [.width, .height]
            addSubview(outer)

            rootSplit = outer
            secondarySplits = [top, bottom]
            needsInitialDividerBalance = true
            outer.adjustSubviews()
            outer.setPosition(floor((h - outer.dividerThickness) / 2), ofDividerAt: 0)
            top.adjustSubviews()
            top.setPosition(floor((w - top.dividerThickness) / 2), ofDividerAt: 0)
            bottom.adjustSubviews()
            bottom.setPosition(floor((w - bottom.dividerThickness) / 2), ofDividerAt: 0)
        }
    }

    private func makeSplitView(vertical: Bool) -> GotooCanvasSplitView {
        let s = GotooCanvasSplitView(frame: contentInsetFrame, dividerThickness: DesignTokens.paneGutter)
        s.isVertical = vertical
        s.dividerStyle = .thin
        s.delegate = self
        return s
    }

    private func makePaneView(for id: UUID) -> PaneView {
        let pv = PaneView(paneID: id)
        pv.onActivated = { [weak self] pid in self?.paneActionProxy?.onActivated?(pid) }
        pv.onNavigate = { [weak self] pid, url in self?.paneActionProxy?.onNavigate?(pid, url) }
        pv.onBack = { [weak self] pid in self?.paneActionProxy?.onBack?(pid) }
        pv.onForward = { [weak self] pid in self?.paneActionProxy?.onForward?(pid) }
        pv.onUp = { [weak self] pid in self?.paneActionProxy?.onUp?(pid) }
        pv.onViewModeChanged = { [weak self] pid, m in self?.paneActionProxy?.onViewModeChanged?(pid, m) }
        pv.onOpenEntry = { [weak self] pid, e in self?.paneActionProxy?.onOpenEntry?(pid, e) }
        pv.onOpenSelectedEntries = { [weak self] pid, ents in self?.paneActionProxy?.onOpenSelectedEntries?(pid, ents) }
        pv.onSelectionChanged = { [weak self] pid, s in self?.paneActionProxy?.onSelectionChanged?(pid, s) }
        pv.onSortChanged = { [weak self] pid, k in self?.paneActionProxy?.onSortChanged?(pid, k) }
        pv.onInlineRename = { [weak self] pid, e, n in self?.paneActionProxy?.onInlineRename?(pid, e, n) }
        pv.onInlineRenameInColumn = { [weak self] pid, e, n, depth in self?.paneActionProxy?.onInlineRenameInColumn?(pid, e, n, depth) }
        pv.onRenameRequested = { [weak self] pid in self?.paneActionProxy?.onRenameRequested?(pid) }
        pv.onRequestBatchRename = { [weak self] pid in self?.paneActionProxy?.onRequestBatchRename?(pid) }
        pv.onCancelOrClearSelection = { [weak self] pid in self?.paneActionProxy?.onCancelOrClearSelection?(pid) }
        pv.onQuickLook = { [weak self] pid in self?.paneActionProxy?.onQuickLook?(pid) }
        pv.onDeleteRequested = { [weak self] pid in self?.paneActionProxy?.onDeleteRequested?(pid) }
        pv.onDropURLs = { [weak self] pid, u, d, c in self?.paneActionProxy?.onDropURLs?(pid, u, d, c) }
        pv.onContextMenuRequested = { [weak self] pid, t in self?.paneActionProxy?.onContextMenuRequested?(pid, t) ?? NSMenu() }
        pv.onCopyToOtherPane = { [weak self] pid in self?.paneActionProxy?.onCopyToOtherPane?(pid) }
        pv.onMoveToOtherPane = { [weak self] pid in self?.paneActionProxy?.onMoveToOtherPane?(pid) }
        pv.onToggleMaximize = { [weak self] pid in self?.paneActionProxy?.onToggleMaximize?(pid) }
        pv.onDirectoryChangedExternally = { [weak self] pid in self?.paneActionProxy?.onDirectoryChangedExternally?(pid) }
        pv.onOrganizeFolder = { [weak self] pid in self?.paneActionProxy?.onOrganizeFolder?(pid) }
        pv.onDedupeFolder = { [weak self] pid in self?.paneActionProxy?.onDedupeFolder?(pid) }
        pv.onStashEntries = { [weak self] ents in self?.paneActionProxy?.onStashEntries?(ents) }
        pv.onMaterializeCluster = { [weak self] pid, cl, dir in self?.paneActionProxy?.onMaterializeCluster?(pid, cl, dir) }
        pv.onRequestSpatialRelations = { [weak self] pid, entry, dir in self?.paneActionProxy?.onRequestSpatialRelations?(pid, entry, dir) }
        pv.onNavigateToSidebar = { [weak self] pid in self?.paneActionProxy?.onNavigateToSidebar?(pid) ?? false }
        pv.setTypographyTier(typographyTier)
        return pv
    }
}

@MainActor
public final class PaneViewActionProxy {
    public var onActivated: ((UUID) -> Void)?
    public var onNavigate: ((UUID, URL) -> Void)?
    public var onBack: ((UUID) -> Void)?
    public var onForward: ((UUID) -> Void)?
    public var onUp: ((UUID) -> Void)?
    public var onViewModeChanged: ((UUID, ViewMode) -> Void)?
    public var onOpenEntry: ((UUID, FileEntry) -> Void)?
    public var onOpenSelectedEntries: ((UUID, [FileEntry]) -> Void)?
    public var onSelectionChanged: ((UUID, [FileEntry]) -> Void)?
    public var onSortChanged: ((UUID, SortKey) -> Void)?
    public var onInlineRename: ((UUID, FileEntry, String) -> Void)?
    public var onInlineRenameInColumn: ((UUID, FileEntry, String, Int) -> Void)?
    public var onRenameRequested: ((UUID) -> Void)?
    public var onRequestBatchRename: ((UUID) -> Void)?
    public var onCancelOrClearSelection: ((UUID) -> Void)?
    public var onQuickLook: ((UUID) -> Void)?
    public var onDeleteRequested: ((UUID) -> Void)?
    public var onDropURLs: ((UUID, [URL], URL, Bool) -> Void)?
    public var onContextMenuRequested: ((UUID, [FileEntry]) -> NSMenu)?
    public var onCopyToOtherPane: ((UUID) -> Void)?
    public var onMoveToOtherPane: ((UUID) -> Void)?
    public var onToggleMaximize: ((UUID) -> Void)?
    public var onDirectoryChangedExternally: ((UUID) -> Void)?
    public var onOrganizeFolder: ((UUID) -> Void)?
    public var onDedupeFolder: ((UUID) -> Void)?
    public var onStashEntries: (([FileEntry]) -> Void)?
    public var onMaterializeCluster: ((UUID, SemanticCluster, URL) -> Void)?
    public var onRequestSpatialRelations: ((UUID, FileEntry, URL) -> Void)?
    public var onNavigateToSidebar: ((UUID) -> Bool)?

    public init() {}
}

/// 自定义细分割线 NSSplitView（极简发丝分割线风格）。
public final class HairlineSplitView: NSSplitView {
    public override var dividerThickness: CGFloat { 1.0 }
    public override var dividerColor: NSColor {
        MainActor.assumeIsolated { AppState.shared.resolvedTheme.hairline }
    }
}
