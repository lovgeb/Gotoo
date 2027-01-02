import AppKit
import GotooAI
import QuartzCore

/// 单个窗格顶部居中拖拽把手（鼠标移至分栏窗格顶部浮现短横条，悬停横条加宽并切换抓手光标，拖动可调整分栏/拆分/新窗口）。
@MainActor
public final class PaneTopDragHandleView: GotooFocusableView {
    public static let compactPillSize = NSSize(width: 28, height: 4)
    public static let expandedPillSize = NSSize(width: 52, height: 4.5)
    public static let draggingPillSize = NSSize(width: 56, height: 5)
    private static let hiddenPillSize = NSSize(width: 22, height: 3.5)
    private static let pillCenterYOffsetFromTop: CGFloat = 6.5

    internal enum PillVisualState: Equatable, Sendable {
        case hidden
        case compact
        case expanded
        case focused
        case dragging
    }

    public var onActivatePane: (() -> Void)?
    public var onBeginDrag: ((NSPoint, NSPoint) -> Void)?
    public var onUpdateDrag: ((NSPoint) -> Void)?
    public var onEndDrag: ((NSPoint) -> Void)?
    public var onOpenLayoutMenu: (() -> Void)?

    public private(set) var isEnabled: Bool = false
    public private(set) var isPaneTopHovered: Bool = false
    public private(set) var isHandleHovered: Bool = false
    public private(set) var isDragging: Bool = false
    private var isPressed: Bool = false
    private var mouseDownWindowPoint: NSPoint?
    private var didBeginDrag: Bool = false
    private let pillLayer = CALayer()
    private var handleTrackingArea: NSTrackingArea?
    private var currentPillRect: NSRect = .zero

    internal var isPillVisibleForTesting: Bool {
        isEnabled && !isHidden && pillLayer.opacity > 0.01
    }

    internal var isPillExpandedForTesting: Bool {
        isEnabled && (isHandleHovered || isDragging || isKeyboardFocused)
    }

    internal var pillRectForTesting: NSRect {
        currentPillRect
    }

    internal var pillBorderWidthForTesting: CGFloat {
        pillLayer.borderWidth
    }

    public override var isFlipped: Bool { false }

    public override var isKeyboardFocusable: Bool {
        isEnabled && !isHidden
    }

    public override var focusRingCornerRadius: CGFloat {
        DesignTokens.radiusControl
    }

    public override var focusRingRect: NSRect {
        handleHitRect.insetBy(dx: 1, dy: 1)
    }

    public var handleHitRect: NSRect {
        let w = min(68, bounds.width)
        let h = min(DesignTokens.minPointerTarget, bounds.height)
        return NSRect(
            x: floor((bounds.width - w) * 0.5),
            y: max(0, bounds.height - h),
            width: w,
            height: h
        )
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        isHidden = true
        layer?.masksToBounds = false

        pillLayer.opacity = 0
        pillLayer.cornerRadius = Self.compactPillSize.height * 0.5
        layer?.addSublayer(pillLayer)

        let dragTooltip = GotooL10n.text("workspace.pane.dragHandle", defaultValue: "Drag to reposition pane")
        toolTip = dragTooltip
        setAccessibilityElement(true)
        setAccessibilityRole(.handle)
        setAccessibilityLabel(dragTooltip)
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawKeyboardFocusRingIfNeeded()
    }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            updatePillAppearance(animated: true, assumeKeyboardFocused: showsKeyboardFocusRing)
        }
        return accepted
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            updatePillAppearance(animated: true)
        }
        return resigned
    }

    private func triggerLayoutMenuAction() -> Bool {
        guard isEnabled, !isHidden else { return false }
        onActivatePane?()
        onOpenLayoutMenu?()
        return true
    }

    public override func handleKeyboardPrimaryAction() -> Bool {
        triggerLayoutMenuAction()
    }

    public override func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        triggerLayoutMenuAction()
    }

    public override func accessibilityPerformShowMenu() -> Bool {
        if triggerLayoutMenuAction() {
            return true
        }
        return super.accessibilityPerformShowMenu()
    }

    public func refreshWindowFocusState() {
        updatePillAppearance(animated: false)
        needsDisplay = true
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard isEnabled, !isHidden, bounds.width > 8, bounds.height > 8 else { return nil }
        let local = superview != nil ? convert(point, from: superview) : point
        return handleHitRect.contains(local) ? self : nil
    }

    public override func layout() {
        super.layout()
        updateTrackingAreas()
        updatePillAppearance(animated: false)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = handleTrackingArea {
            removeTrackingArea(existing)
            handleTrackingArea = nil
        }
        guard isEnabled, !isHidden, handleHitRect.width > 4, handleHitRect.height > 4 else { return }
        let area = NSTrackingArea(
            rect: handleHitRect,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        handleTrackingArea = area
    }

    public override func resetCursorRects() {
        super.resetCursorRects()
        guard isEnabled, !isHidden, handleHitRect.width > 4, handleHitRect.height > 4 else { return }
        let cursor: NSCursor = (isDragging || isPressed) ? .closedHand : .openHand
        addCursorRect(handleHitRect, cursor: cursor)
    }

    public override func cursorUpdate(with event: NSEvent) {
        if isEnabled, !isHidden {
            let local = convert(event.locationInWindow, from: nil)
            if handleHitRect.contains(local) || isDragging || isPressed {
                ((isDragging || isPressed) ? NSCursor.closedHand : NSCursor.openHand).set()
                return
            }
        }
        super.cursorUpdate(with: event)
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard isEnabled else { return }
        isHandleHovered = true
        updatePillAppearance(animated: true)
        (isDragging || isPressed ? NSCursor.closedHand : NSCursor.openHand).set()
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard isEnabled else { return }
        let local = convert(event.locationInWindow, from: nil)
        let inside = handleHitRect.contains(local)
        if inside != isHandleHovered {
            isHandleHovered = inside
            updatePillAppearance(animated: true)
        }
        if inside {
            (isDragging || isPressed ? NSCursor.closedHand : NSCursor.openHand).set()
        }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard !isPressed && !isDragging else { return }
        if isHandleHovered {
            isHandleHovered = false
            updatePillAppearance(animated: true)
        }
        NSCursor.arrow.set()
        window?.invalidateCursorRects(for: self)
    }

    public override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        guard isEnabled else {
            super.mouseDown(with: event)
            return
        }
        onActivatePane?()
        isPressed = true
        didBeginDrag = false
        mouseDownWindowPoint = event.locationInWindow
        NSCursor.closedHand.set()
        window?.invalidateCursorRects(for: self)
        updatePillAppearance(animated: true)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isEnabled, isPressed, let startWinPt = mouseDownWindowPoint else {
            super.mouseDragged(with: event)
            return
        }
        NSCursor.closedHand.set()
        let curWinPt = event.locationInWindow
        let screenPt = window?.convertPoint(toScreen: curWinPt) ?? NSEvent.mouseLocation

        if !didBeginDrag {
            let dx = curWinPt.x - startWinPt.x
            let dy = curWinPt.y - startWinPt.y
            if hypot(dx, dy) >= TabDragGeometry.dragThreshold {
                didBeginDrag = true
                isDragging = true
                updatePillAppearance(animated: true)
                onBeginDrag?(curWinPt, screenPt)
            }
        } else {
            onUpdateDrag?(screenPt)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        guard isPressed || isDragging else {
            super.mouseUp(with: event)
            return
        }
        let wasDragging = didBeginDrag
        let curWinPt = event.locationInWindow
        let screenPt = window?.convertPoint(toScreen: curWinPt) ?? NSEvent.mouseLocation

        isPressed = false
        didBeginDrag = false
        isDragging = false
        mouseDownWindowPoint = nil

        if wasDragging {
            onEndDrag?(screenPt)
        } else {
            let localPt = convert(curWinPt, from: nil)
            if handleHitRect.contains(localPt) {
                onOpenLayoutMenu?()
            }
        }

        syncHoverFromWindowPointer()
        window?.invalidateCursorRects(for: self)
        if isHandleHovered && isEnabled {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
        updatePillAppearance(animated: true)
    }

    public func setEnabled(_ enabled: Bool) {
        let changed = (isEnabled != enabled)
        isEnabled = enabled
        isHidden = !enabled
        if !enabled {
            isPaneTopHovered = false
            isHandleHovered = false
            isPressed = false
            isDragging = false
            didBeginDrag = false
            mouseDownWindowPoint = nil
            clearKeyboardFocusRing()
        }
        if changed {
            updateTrackingAreas()
            window?.invalidateCursorRects(for: self)
        }
        updatePillAppearance(animated: false)
    }

    public func setPaneTopHovered(_ hovered: Bool) {
        let effective = hovered && isEnabled
        guard isPaneTopHovered != effective else { return }
        isPaneTopHovered = effective
        if !effective && !isPressed && !isDragging {
            isHandleHovered = false
        }
        updatePillAppearance(animated: true)
    }

    public func applyTheme() {
        updatePillAppearance(animated: false)
    }

    public func resetDragState() {
        isPressed = false
        didBeginDrag = false
        isDragging = false
        mouseDownWindowPoint = nil
        syncHoverFromWindowPointer()
        window?.invalidateCursorRects(for: self)
        if isHandleHovered && isEnabled {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
        updatePillAppearance(animated: true)
    }

    internal func setPaneTopHoveredForTesting(_ hovered: Bool) {
        setPaneTopHovered(hovered)
    }

    internal func setHandleHoveredForTesting(_ hovered: Bool) {
        let effective = hovered && isEnabled
        isHandleHovered = effective
        if effective {
            isPaneTopHovered = true
        }
        updatePillAppearance(animated: false)
    }

    private func syncHoverFromWindowPointer() {
        guard isEnabled, let window else {
            isHandleHovered = false
            return
        }
        let local = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        isHandleHovered = handleHitRect.contains(local)
    }

    internal static func pillColor(for state: PillVisualState, theme: ResolvedTheme) -> NSColor {
        let contrastTarget: NSColor = theme.isDark ? .white : .black
        switch state {
        case .hidden:
            return theme.isDark ? NSColor.white.withAlphaComponent(0.28) : NSColor.black.withAlphaComponent(0.20)
        case .compact:
            let base = theme.isDark ? NSColor.white.withAlphaComponent(0.48) : NSColor.black.withAlphaComponent(0.46)
            return base.blendedToEnsureContrast(over: theme.canvasBackground, minimumRatio: 3.0, target: contrastTarget)
        case .expanded:
            let base = theme.isDark ? NSColor.white.withAlphaComponent(0.64) : NSColor.black.withAlphaComponent(0.60)
            return base.blendedToEnsureContrast(over: theme.canvasBackground, minimumRatio: 3.0, target: contrastTarget)
        case .focused:
            return theme.accent.blendedToEnsureContrast(over: theme.canvasBackground, minimumRatio: 3.0, target: contrastTarget)
        case .dragging:
            return theme.accent.withAlphaComponent(0.88)
                .blendedToEnsureContrast(over: theme.canvasBackground, minimumRatio: 3.0, target: contrastTarget)
        }
    }

    private func updatePillAppearance(animated: Bool, assumeKeyboardFocused: Bool = false) {
        let keyboardFocused =
            isKeyboardFocused
            || (assumeKeyboardFocused && showsKeyboardFocusRing && isKeyboardFocusable && window?.isKeyWindow == true)
        let visible = isEnabled && !isHidden && (isPaneTopHovered || isHandleHovered || isDragging || keyboardFocused)
        let targetSize: NSSize
        let theme = AppState.shared.resolvedTheme
        let visualState: PillVisualState
        if !visible {
            targetSize = Self.hiddenPillSize
            visualState = .hidden
        } else if isDragging {
            targetSize = Self.draggingPillSize
            visualState = .dragging
        } else if keyboardFocused {
            targetSize = Self.expandedPillSize
            visualState = .focused
        } else if isHandleHovered {
            targetSize = Self.expandedPillSize
            visualState = .expanded
        } else {
            targetSize = Self.compactPillSize
            visualState = .compact
        }
        let targetColor = Self.pillColor(for: visualState, theme: theme)

        let scale = max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        let align: (CGFloat) -> CGFloat = { round($0 * scale) / scale }
        let x = align(bounds.midX - targetSize.width * 0.5)
        let centerY = bounds.height - Self.pillCenterYOffsetFromTop
        let y = align(centerY - targetSize.height * 0.5)
        let targetFrame = NSRect(x: x, y: y, width: targetSize.width, height: targetSize.height)
        currentPillRect = targetFrame

        let duration: CFTimeInterval
        if !animated || AppState.isRunningUnitTests || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            duration = 0
        } else {
            duration = 0.15
        }

        CATransaction.begin()
        CATransaction.setDisableActions(duration <= 0)
        CATransaction.setAnimationDuration(duration)
        pillLayer.frame = targetFrame
        pillLayer.cornerRadius = targetSize.height * 0.5
        pillLayer.backgroundColor = targetColor.cgColor
        pillLayer.opacity = visible ? 1 : 0
        CATransaction.commit()
    }
}

/// 单个文件浏览窗格：激活指示条 + 窗格微顶栏 + 全视图 FileBrowserView + 目录监听。
@MainActor
public final class PaneView: GotooFocusableView {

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
    public var onInspectEntry: ((UUID, FileEntry) -> Void)?
    public var onQuickActionsBarRequested: ((UUID, NSRect) -> Void)?
    public var onCopyToOtherPane: ((UUID) -> Void)?
    public var onMoveToOtherPane: ((UUID) -> Void)?
    public var onToggleMaximize: ((UUID) -> Void)?
    public var onClosePane: ((UUID) -> Void)?
    public var onRequestSplitLayoutMenu: ((UUID) -> NSMenu?)?
    public var onDirectoryChangedExternally: ((UUID) -> Void)?
    public var onOrganizeFolder: ((UUID) -> Void)?
    public var onDedupeFolder: ((UUID) -> Void)?
    public var onStashEntries: (([FileEntry]) -> Void)?
    public var onMaterializeCluster: ((UUID, SemanticCluster, URL) -> Void)?
    public var onRequestSpatialRelations: ((UUID, FileEntry, URL) -> Void)?
    public var onNavigateToSidebar: ((UUID) -> Bool)?
    public var onRetryLoad: ((UUID) -> Void)?
    public var onOpenSystemSettings: (() -> Void)?
    public var onSearchFilterQueryChanged: ((UUID, String) -> Void)?
    public var onSearchFilterScopeChanged: ((UUID, SearchScope) -> Void)?
    public var onSearchFilterMatchContentChanged: ((UUID, Bool) -> Void)?
    public var onSearchFilterMenuDidClose: ((UUID) -> Void)?
    public var onSaveSmartFolderRequested: ((UUID) -> Void)?
    public var onEditSearchCriteriaRequested: ((UUID) -> Void)?
    public var onRetryRemoteLoad: ((UUID) -> Void)?
    public var onReconnectRemote: ((UUID) -> Void)?
    public var onLoadStateAction: ((UUID, PaneLoadAction) -> Void)?
    public var onHomeQuickLookEntry: ((UUID, FileEntry) -> Void)?
    public var onHomeTrashEntry: ((UUID, FileEntry) -> Void)?
    public var onHomePerformSearch: ((UUID, String) -> Void)?
    public var onOpenSmartClean: (() -> Void)?
    public var onAboutMacRefreshRequested: ((UUID) -> Void)?
    public var onAboutMacCopiedText: ((String) -> Void)?
    public var onAboutMacCopiedPicture: ((Data) -> Void)?
    public var onAboutMacSavedPNG: ((URL) -> Void)?
    public var onAboutMacSavePNGFailed: ((String) -> Void)?
    public var onAboutMacLayoutModeChanged: ((AboutMacLayoutMode) -> Void)?
    public var onHomeCustomizationChanged: ((UUID, HomeCustomizationSettings) -> Void)?
    public var onHomeCustomBackgroundSampleChanged: ((UUID, HomeBackdropColorSample?) -> Void)?
    public var onEmptyStateAction: ((UUID, PaneEmptyAction) -> Void)?
    public var onBeginPaneDrag: ((UUID, NSPoint, NSPoint) -> Void)?
    public var onUpdatePaneDrag: ((NSPoint) -> Void)?
    public var onEndPaneDrag: ((NSPoint) -> Void)?
    public var onCancelPaneDrag: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?
    public var onNewPaneTab: ((UUID) -> Void)?
    public var onSelectPaneTab: ((UUID, UUID) -> Void)?
    public var onClosePaneTab: ((UUID, UUID) -> Void)?
    public var onCloseOtherPaneTabs: ((UUID, UUID) -> Void)?
    public var onClosePaneTabsToRight: ((UUID, UUID) -> Void)?
    public var onDuplicatePaneTab: ((UUID, UUID) -> Void)?
    public var onTogglePinPaneTab: ((UUID, UUID) -> Void)?
    public var onToggleLockPaneTab: ((UUID, UUID) -> Void)?
    public var onDetachPaneTabToNewWindow: ((UUID, UUID) -> Void)?
    public var onMovePaneTab: ((UUID, Int, Int) -> Void)?
    public var onRenamePaneTab: ((UUID, UUID, String?) -> Void)?
    public var onRequestRenamePaneTab: ((UUID, UUID) -> Void)?
    public var onSetPaneTabTint: ((UUID, UUID, TabTintColor?) -> Void)?
    public var onDownloadsGroupBySelected: ((UUID, GroupByKey) -> Void)?
    public var onDownloadsTidyRequested: ((UUID) -> Void)?
    public var onDownloadsTidyBarDismissed: ((UUID) -> Void)?
    public var onExitFlatViewRequested: ((UUID) -> Void)?
    public var onBeginPaneTabDrag: ((UUID, UUID, Int, NSRect, NSPoint, NSPoint) -> Void)?
    public var onUpdatePaneTabDrag: ((NSPoint) -> Void)?
    public var onEndPaneTabDrag: ((NSPoint) -> Void)?
    public var onOpenHubItem: ((UUID, ProjectHubItem) -> Void)?
    public var onSelectHubItem: ((UUID, ProjectHubItem?) -> Void)?
    public var onDropURLsToHub: ((UUID, [URL]) -> Void)?
    public var onRemoveHubItem: ((UUID, UUID) -> Void)?
    public var onToggleHubItemStar: ((UUID, UUID) -> Void)?
    public var onLocateHubItem: ((UUID, UUID) -> Void)?
    public var onSetHubItemPinnedSlot: ((UUID, UUID, Int?) -> Void)?
    public var onPinHubItemToNextSlot: ((UUID, UUID) -> Void)?
    public var onRevealHubActivityItem: ((UUID, ProjectHubActivityItem) -> Void)?
    public var onAddItemsToHub: ((UUID) -> Void)?
    public var onPasteLinkToHub: ((UUID) -> Void)?
    public var onPerformHubItemAction: ((UUID, ProjectHubItem, ProjectHubItemAction) -> Void)?

    public let paneTabStrip = PaneTabStripView(frame: .zero)
    public let header = PaneHeaderBar(frame: .zero)
    public let browserView = FileBrowserView(frame: .zero)
    public var disableLiveQuickLookView: Bool = false {
        didSet {
            browserView.disableLiveQuickLookView = disableLiveQuickLookView
        }
    }
    public let topDragHandle = PaneTopDragHandleView(frame: .zero)
    private let shadowHost = NSView(frame: .zero)
    private let cardContainer = NSView(frame: .zero)
    private let inactiveOverlay = BackgroundView(frame: .zero)
    private let innerRimLayer = CALayer()
    private let glowBorderLayer = CALayer()
    private let watcher = DirectoryWatcher()

    private var headerVisible = false
    private var paneTabStripVisible = false
    private var isActivePane = true
    private var isMaximizedPane = false
    private var isDragSourceDimmed = false
    private var topHoverTrackingArea: NSTrackingArea?
    private var firstResponderObservation: NSKeyValueObservation?
    public private(set) var locationColorHex: String?
    public private(set) var locationIndicationMode: LocationIndicationMode = .outline
    public private(set) var isExternalOrRemoteLocation: Bool = false

    internal var isDragSourceDimmedForTesting: Bool { isDragSourceDimmed }

    public init(paneID: UUID) {
        self.paneID = paneID
        super.init(frame: .zero)
        setup()
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var focusRingCornerRadius: CGFloat { DesignTokens.paneCornerRadius }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            firstResponderObservation?.invalidate()
            firstResponderObservation = nil
            topDragHandle.setPaneTopHovered(false)
            topDragHandle.resetDragState()
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        firstResponderObservation?.invalidate()
        firstResponderObservation = nil
        guard let window else { return }
        firstResponderObservation = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleWindowFirstResponderChanged()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleWindowFirstResponderChanged()
                }
            }
        }
    }

    private func handleWindowFirstResponderChanged() {
        guard let responder = window?.firstResponder as? NSView else { return }
        if responder === self || responder.isDescendant(of: self) {
            if !isActivePane {
                onActivated?(paneID)
            }
        }
    }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onActivated?(paneID)
        }
        return accepted
    }

    public override func handleKeyboardPrimaryAction() -> Bool {
        onActivated?(paneID)
        browserView.focusContentView()
        return true
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        drawKeyboardFocusRingIfNeeded()
    }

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
        inactiveOverlay.setAccessibilityElement(false)

        header.onCopyOther = { [weak self] in
            guard let self else { return }; self.onCopyToOtherPane?(self.paneID)
        }
        header.onMoveOther = { [weak self] in
            guard let self else { return }; self.onMoveToOtherPane?(self.paneID)
        }
        header.onToggleMaximize = { [weak self] in
            guard let self else { return }; self.onToggleMaximize?(self.paneID)
        }
        header.onClosePane = { [weak self] in
            guard let self else { return }; self.onClosePane?(self.paneID)
        }
        header.onNewPaneTab = { [weak self] in
            guard let self else { return }; self.onNewPaneTab?(self.paneID)
        }
        header.onRequestSplitLayoutMenu = { [weak self] in
            guard let self else { return nil }; return self.onRequestSplitLayoutMenu?(self.paneID)
        }
        header.onOrganizeFolder = { [weak self] in
            guard let self else { return }; self.onOrganizeFolder?(self.paneID)
        }
        header.onActivatePane = { [weak self] in
            guard let self else { return }; self.onActivated?(self.paneID)
        }

        browserView.onOpen = { [weak self] e in
            guard let self else { return }; self.onOpenEntry?(self.paneID, e)
        }
        browserView.onOpenSelectedEntries = { [weak self] ents in
            guard let self else { return }; self.onOpenSelectedEntries?(self.paneID, ents)
        }
        browserView.onSelectionChanged = { [weak self] sel in
            guard let self else { return }; self.onSelectionChanged?(self.paneID, sel)
        }
        browserView.onSortChanged = { [weak self] k in
            guard let self else { return }; self.onSortChanged?(self.paneID, k)
        }
        browserView.onInlineRename = { [weak self] e, n in
            guard let self else { return }; self.onInlineRename?(self.paneID, e, n)
        }
        browserView.onInlineRenameInColumn = { [weak self] e, n, depth in
            guard let self else { return }; self.onInlineRenameInColumn?(self.paneID, e, n, depth)
        }
        browserView.onRenameRequested = { [weak self] in
            guard let self else { return }; self.onRenameRequested?(self.paneID)
        }
        browserView.onRequestBatchRename = { [weak self] in
            guard let self else { return }; self.onRequestBatchRename?(self.paneID)
        }
        browserView.onCancelOrClearSelection = { [weak self] in
            guard let self else { return }; self.onCancelOrClearSelection?(self.paneID)
        }
        browserView.onQuickLook = { [weak self] in
            guard let self else { return }; self.onQuickLook?(self.paneID)
        }
        browserView.onGoUp = { [weak self] in
            guard let self else { return }; self.onUp?(self.paneID)
        }
        browserView.onDeleteRequested = { [weak self] in
            guard let self else { return }; self.onDeleteRequested?(self.paneID)
        }
        browserView.onDropURLs = { [weak self] u, d, c in
            guard let self else { return }; self.onDropURLs?(self.paneID, u, d, c)
        }
        browserView.onContextMenuRequested = { [weak self] t in
            guard let self else { return NSMenu() }; return self.onContextMenuRequested?(self.paneID, t) ?? NSMenu()
        }
        browserView.onInspectEntry = { [weak self] entry in
            guard let self else { return }; self.onInspectEntry?(self.paneID, entry)
        }
        browserView.onQuickActionsBarRequested = { [weak self] rect in
            guard let self else { return }; self.onQuickActionsBarRequested?(self.paneID, rect)
        }
        browserView.onFocused = { [weak self] in
            guard let self else { return }; self.onActivated?(self.paneID)
        }
        browserView.onOrganizeFolder = { [weak self] in
            guard let self else { return }; self.onOrganizeFolder?(self.paneID)
        }
        browserView.onDedupeFolder = { [weak self] in
            guard let self else { return }; self.onDedupeFolder?(self.paneID)
        }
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
        browserView.onRetryLoad = { [weak self] in
            guard let self else { return }
            self.onRetryLoad?(self.paneID)
        }
        browserView.onOpenSystemSettings = { [weak self] in
            if let handler = self?.onOpenSystemSettings {
                handler()
            } else {
                FileService.openFullDiskAccessSettings()
            }
        }
        browserView.onSearchFilterQueryChanged = { [weak self] q in
            guard let self else { return }
            self.onSearchFilterQueryChanged?(self.paneID, q)
        }
        browserView.onSearchFilterScopeChanged = { [weak self] scope in
            guard let self else { return }
            self.onSearchFilterScopeChanged?(self.paneID, scope)
        }
        browserView.onSearchFilterMatchContentChanged = { [weak self] matchContent in
            guard let self else { return }
            self.onSearchFilterMatchContentChanged?(self.paneID, matchContent)
        }
        browserView.onSearchFilterMenuDidClose = { [weak self] in
            guard let self else { return }
            self.onSearchFilterMenuDidClose?(self.paneID)
        }
        browserView.onSaveSmartFolderRequested = { [weak self] in
            guard let self else { return }
            self.onSaveSmartFolderRequested?(self.paneID)
        }
        browserView.onEditSearchCriteriaRequested = { [weak self] in
            guard let self else { return }
            self.onEditSearchCriteriaRequested?(self.paneID)
        }
        browserView.onDownloadsGroupBySelected = { [weak self] groupBy in
            guard let self else { return }
            self.onDownloadsGroupBySelected?(self.paneID, groupBy)
        }
        browserView.onDownloadsTidyRequested = { [weak self] in
            guard let self else { return }
            self.onDownloadsTidyRequested?(self.paneID)
        }
        browserView.onDownloadsTidyBarDismissed = { [weak self] in
            guard let self else { return }
            self.onDownloadsTidyBarDismissed?(self.paneID)
        }
        browserView.onExitFlatViewRequested = { [weak self] in
            guard let self else { return }
            self.onExitFlatViewRequested?(self.paneID)
        }
        browserView.onRetryRemoteLoad = { [weak self] in
            guard let self else { return }
            self.onRetryRemoteLoad?(self.paneID)
        }
        browserView.onReconnectRemote = { [weak self] in
            guard let self else { return }
            self.onReconnectRemote?(self.paneID)
        }
        browserView.onLoadStateAction = { [weak self] action in
            guard let self else { return }
            self.onLoadStateAction?(self.paneID, action)
        }
        browserView.onOpenHubItem = { [weak self] item in
            guard let self else { return }
            self.onOpenHubItem?(self.paneID, item)
        }
        browserView.onSelectHubItem = { [weak self] item in
            guard let self else { return }
            self.onSelectHubItem?(self.paneID, item)
        }
        browserView.onDropURLsToHub = { [weak self] hubID, urls in
            self?.onDropURLsToHub?(hubID, urls)
        }
        browserView.onRemoveHubItem = { [weak self] hubID, itemID in
            self?.onRemoveHubItem?(hubID, itemID)
        }
        browserView.onToggleHubItemStar = { [weak self] hubID, itemID in
            self?.onToggleHubItemStar?(hubID, itemID)
        }
        browserView.onLocateHubItem = { [weak self] hubID, itemID in
            self?.onLocateHubItem?(hubID, itemID)
        }
        browserView.onSetHubItemPinnedSlot = { [weak self] hubID, itemID, slot in
            self?.onSetHubItemPinnedSlot?(hubID, itemID, slot)
        }
        browserView.onPinHubItemToNextSlot = { [weak self] hubID, itemID in
            self?.onPinHubItemToNextSlot?(hubID, itemID)
        }
        browserView.onRevealHubActivityItem = { [weak self] item in
            guard let self else { return }
            self.onRevealHubActivityItem?(self.paneID, item)
        }
        browserView.onAddItemsToHub = { [weak self] hubID in
            self?.onAddItemsToHub?(hubID)
        }
        browserView.onPasteLinkToHub = { [weak self] hubID in
            self?.onPasteLinkToHub?(hubID)
        }
        browserView.onPerformHubItemAction = { [weak self] item, action in
            guard let self else { return }
            self.onPerformHubItemAction?(self.paneID, item, action)
        }
        browserView.onEmptyStateAction = { [weak self] action in
            guard let self else { return }
            self.onEmptyStateAction?(self.paneID, action)
        }
        browserView.onKeyViewLoopNeedsRebuild = { [weak self] in
            self?.onKeyViewLoopNeedsRebuild?()
        }
        browserView.onHomeNavigateURL = { [weak self] url in
            guard let self else { return }
            self.onNavigate?(self.paneID, url)
        }
        browserView.onHomeQuickLookEntry = { [weak self] entry in
            guard let self else { return }
            self.onHomeQuickLookEntry?(self.paneID, entry)
        }
        browserView.onHomeTrashEntry = { [weak self] entry in
            guard let self else { return }
            self.onHomeTrashEntry?(self.paneID, entry)
        }
        browserView.onHomePerformSearch = { [weak self] query in
            guard let self else { return }
            self.onHomePerformSearch?(self.paneID, query)
        }
        browserView.onOpenSmartClean = { [weak self] in
            self?.onOpenSmartClean?()
        }
        browserView.onAboutMacRefreshRequested = { [weak self] in
            guard let self else { return }
            self.onAboutMacRefreshRequested?(self.paneID)
        }
        browserView.onAboutMacCopiedText = { [weak self] text in
            self?.onAboutMacCopiedText?(text)
        }
        browserView.onAboutMacCopiedPicture = { [weak self] data in
            self?.onAboutMacCopiedPicture?(data)
        }
        browserView.onAboutMacSavedPNG = { [weak self] url in
            self?.onAboutMacSavedPNG?(url)
        }
        browserView.onAboutMacSavePNGFailed = { [weak self] message in
            self?.onAboutMacSavePNGFailed?(message)
        }
        browserView.onAboutMacLayoutModeChanged = { [weak self] mode in
            self?.onAboutMacLayoutModeChanged?(mode)
        }
        browserView.onHomeCustomizationChanged = { [weak self] settings in
            guard let self else { return }
            self.onHomeCustomizationChanged?(self.paneID, settings)
        }
        browserView.onHomeCustomBackgroundSampleChanged = { [weak self] sample in
            guard let self else { return }
            self.onHomeCustomBackgroundSampleChanged?(self.paneID, sample)
        }

        watcher.onChange = { [weak self] in
            guard let self else { return }
            self.onDirectoryChangedExternally?(self.paneID)
        }

        topDragHandle.onActivatePane = { [weak self] in
            guard let self else { return }
            self.onActivated?(self.paneID)
        }
        topDragHandle.onBeginDrag = { [weak self] winPt, screenPt in
            guard let self else { return }
            self.onBeginPaneDrag?(self.paneID, winPt, screenPt)
        }
        topDragHandle.onUpdateDrag = { [weak self] screenPt in
            self?.onUpdatePaneDrag?(screenPt)
        }
        topDragHandle.onEndDrag = { [weak self] screenPt in
            self?.onEndPaneDrag?(screenPt)
        }
        topDragHandle.onOpenLayoutMenu = { [weak self] in
            guard let self, let menu = self.onRequestSplitLayoutMenu?(self.paneID) else { return }
            let anchor = NSPoint(x: self.topDragHandle.handleHitRect.minX, y: self.topDragHandle.handleHitRect.minY)
            menu.popUp(positioning: nil, at: anchor, in: self.topDragHandle)
        }

        paneTabStrip.isHidden = true
        paneTabStrip.onActivatePane = { [weak self] in
            guard let self else { return }
            self.onActivated?(self.paneID)
        }
        paneTabStrip.onNewPaneTab = { [weak self] in
            guard let self else { return }
            self.onNewPaneTab?(self.paneID)
        }
        paneTabStrip.onSelectPaneTab = { [weak self] tabID in
            guard let self else { return }
            self.onSelectPaneTab?(self.paneID, tabID)
        }
        paneTabStrip.onClosePaneTab = { [weak self] tabID in
            guard let self else { return }
            self.onClosePaneTab?(self.paneID, tabID)
        }
        paneTabStrip.onCloseOtherPaneTabs = { [weak self] tabID in
            guard let self else { return }
            self.onCloseOtherPaneTabs?(self.paneID, tabID)
        }
        paneTabStrip.onClosePaneTabsToRight = { [weak self] tabID in
            guard let self else { return }
            self.onClosePaneTabsToRight?(self.paneID, tabID)
        }
        paneTabStrip.onDuplicatePaneTab = { [weak self] tabID in
            guard let self else { return }
            self.onDuplicatePaneTab?(self.paneID, tabID)
        }
        paneTabStrip.onTogglePinPaneTab = { [weak self] tabID in
            guard let self else { return }
            self.onTogglePinPaneTab?(self.paneID, tabID)
        }
        paneTabStrip.onToggleLockPaneTab = { [weak self] tabID in
            guard let self else { return }
            self.onToggleLockPaneTab?(self.paneID, tabID)
        }
        paneTabStrip.onDetachPaneTabToNewWindow = { [weak self] tabID in
            guard let self else { return }
            self.onDetachPaneTabToNewWindow?(self.paneID, tabID)
        }
        paneTabStrip.onMovePaneTab = { [weak self] from, to in
            guard let self else { return }
            self.onMovePaneTab?(self.paneID, from, to)
        }
        paneTabStrip.onRenamePaneTab = { [weak self] tabID, title in
            guard let self else { return }
            self.onRenamePaneTab?(self.paneID, tabID, title)
        }
        paneTabStrip.onRequestRenamePaneTab = { [weak self] tabID in
            guard let self else { return }
            self.onRequestRenamePaneTab?(self.paneID, tabID)
        }
        paneTabStrip.onSetPaneTabTint = { [weak self] tabID, tintColor in
            guard let self else { return }
            self.onSetPaneTabTint?(self.paneID, tabID, tintColor)
        }
        paneTabStrip.onBeginPaneTabDrag = { [weak self] tabID, index, rectInWin, winPt, screenPt in
            guard let self else { return }
            self.onBeginPaneTabDrag?(self.paneID, tabID, index, rectInWin, winPt, screenPt)
        }
        paneTabStrip.onUpdatePaneTabDrag = { [weak self] screenPt in
            self?.onUpdatePaneTabDrag?(screenPt)
        }
        paneTabStrip.onEndPaneTabDrag = { [weak self] screenPt in
            self?.onEndPaneTabDrag?(screenPt)
        }

        addSubview(shadowHost)
        shadowHost.addSubview(cardContainer)
        cardContainer.addSubview(paneTabStrip)
        cardContainer.addSubview(header)
        cardContainer.addSubview(browserView)
        cardContainer.addSubview(inactiveOverlay)
        cardContainer.addSubview(topDragHandle)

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
        let hh: CGFloat = headerVisible ? DesignTokens.scaledPaneHeaderHeight : 0
        let tabStripH: CGFloat = paneTabStripVisible ? PaneTabStripView.scaledPreferredHeight : 0
        paneTabStrip.isHidden = !paneTabStripVisible
        paneTabStrip.frame = NSRect(x: 0, y: max(0, bounds.height - tabStripH), width: bounds.width, height: tabStripH)
        header.isHidden = !headerVisible
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: hh)
        browserView.frame = NSRect(x: 0, y: hh, width: bounds.width, height: max(0, bounds.height - hh - tabStripH))
        inactiveOverlay.frame = bounds
        let handleW = min(88, max(48, cardContainer.bounds.width - 120))
        let handleH: CGFloat = DesignTokens.minPointerTarget
        topDragHandle.frame = NSRect(
            x: floor((cardContainer.bounds.width - handleW) * 0.5),
            y: max(0, cardContainer.bounds.height - tabStripH - handleH),
            width: handleW,
            height: handleH
        )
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

    public func updateFolderBrief(_ brief: FolderBrief?) {
        header.updateFolderBrief(brief)
    }

    public func refreshShortcutTooltips() {
        header.refreshShortcutTooltips()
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
        self.headerVisible = true
        let wasPaneTabStripVisible = self.paneTabStripVisible
        self.paneTabStripVisible = PaneTabStripView.shouldShowStrip(for: pane.paneTabs)
        paneTabStrip.canDetachSingleTab = isMultiPane || AppState.activeWindowState.tabs.count > 1
        paneTabStrip.update(tabs: pane.paneTabs, activeID: pane.activePaneTabID)
        if wasPaneTabStripVisible != self.paneTabStripVisible {
            onKeyViewLoopNeedsRebuild?()
        }

        let state = AppState.shared
        let pathInfo = PanePathDisplayInfo.resolve(for: pane, state: state)
        let canShowAIOrganize =
            !pane.isSearching
            && pane.activeServerID == nil
            && pane.activeCloudAccountID == nil
            && pane.currentURL.isFileURL
        let itemSummary: String
        if let readError = pane.localLoadError {
            itemSummary = readError.shortReason
        } else {
            itemSummary = PaneItemCountFormatter.format(totalCount: pane.entries.count, selectedEntries: pane.selectedEntries)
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
            displayPath: pathInfo.displayPath,
            canUp: true,
            editablePath: pathInfo.editablePath,
            locationSymbol: pathInfo.locationSymbol,
            activeServerID: pathInfo.activeServerID,
            isReadOnlyArchive: pathInfo.isReadOnlyArchive,
            isWritableArchive: pathInfo.isWritableArchive,
            itemSummary: itemSummary,
            canShowAIOrganize: canShowAIOrganize
        )
        isMultiPaneLayout = isMultiPane
        isMaximizedPane = isMaximized
        let wasTopDragHandleEnabled = topDragHandle.isEnabled
        topDragHandle.setEnabled(isMultiPane && !isMaximized)
        if wasTopDragHandleEnabled != topDragHandle.isEnabled {
            onKeyViewLoopNeedsRebuild?()
        }
        updateTrackingAreas()
        browserView.setActivePane(isActive)
        browserView.setMultiPane(isMultiPane)
        browserView.update(pane: pane)

        if !pane.isSearching && !pane.isBrowsingArchive && pane.currentURL.isFileURL && !pane.currentURL.path.isEmpty && pane.activeServerID == nil
            && pane.activeCloudAccountID == nil
        {
            watcher.watch(url: pane.currentURL)
        } else {
            watcher.stop()
        }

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
        shadowHost.layer?.shadowColor = theme.shadowColor.cgColor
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
        paneTabStrip.applyTheme()
        browserView.applyTheme()
        header.applyTheme()
        topDragHandle.applyTheme()
        applyActiveAppearance(isMultiPane: isMultiPane)
        self.locationIndicationMode = AppState.shared.settings.locationIndicationMode
        applyLocationRingAppearance()
        needsLayout = true
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        paneTabStrip.setTypographyTier(tier)
        header.setTypographyTier(tier)
        browserView.setTypographyTier(tier)
    }

    public func stopWatching() {
        watcher.stop()
        browserView.projectHubView.stopActivityMonitoring()
    }

    public func refreshWindowFocusState() {
        browserView.refreshWindowFocusState()
        topDragHandle.refreshWindowFocusState()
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

    public func setDragSourceDimmed(_ dimmed: Bool) {
        isDragSourceDimmed = dimmed
        cardContainer.alphaValue = dimmed ? 0.55 : 1.0
    }

    public func resetTopDragHandleAfterDrag() {
        topDragHandle.resetDragState()
        guard let window, isMultiPaneLayout, !isMaximizedPane else {
            topDragHandle.setPaneTopHovered(false)
            return
        }
        let localPt = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let inTop = topHoverZoneRect.contains(localPt)
        topDragHandle.setPaneTopHovered(inTop)
    }

    private var topHoverZoneRect: NSRect {
        let zoneH = min(56, bounds.height)
        return NSRect(x: 0, y: max(0, bounds.height - zoneH), width: bounds.width, height: zoneH)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = topHoverTrackingArea {
            removeTrackingArea(existing)
            topHoverTrackingArea = nil
        }
        guard isMultiPaneLayout, !isMaximizedPane, bounds.width > 40, bounds.height > 44 else {
            return
        }
        let area = NSTrackingArea(
            rect: topHoverZoneRect,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        topHoverTrackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === topHoverTrackingArea, isMultiPaneLayout {
            topDragHandle.setPaneTopHovered(!isMaximizedPane)
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard isMultiPaneLayout else { return }
        let localPt = convert(event.locationInWindow, from: nil)
        let inside = topHoverZoneRect.contains(localPt)
        if inside || !topDragHandle.isDragging {
            topDragHandle.setPaneTopHovered(!isMaximizedPane && inside)
        }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === topHoverTrackingArea, !topDragHandle.isDragging {
            topDragHandle.setPaneTopHovered(false)
        }
    }

    public override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        onActivated?(paneID)
        super.mouseDown(with: event)
    }

    // MARK: - NSAccessibility

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .group }
    public override func accessibilityLabel() -> String? {
        let statePrefix =
            isActivePane
            ? GotooL10n.text("workspace.pane.a11y.active", defaultValue: "Active Pane")
            : GotooL10n.text("workspace.pane.a11y.inactive", defaultValue: "Inactive Pane")
        let displayPath = header.currentDisplayPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return displayPath.isEmpty
            ? statePrefix
            : GotooL10n.format("workspace.pane.a11y.withPath", defaultValue: "%@: %@", statePrefix, displayPath)
    }
    public override func accessibilityPerformPress() -> Bool {
        onActivated?(paneID)
        return true
    }
}

/// 窗格底部栏：多窗格模式下左侧展示当前位置图标与目录名，随后展示项目统计/AI 简报，右侧展示「AI 整理」按钮与多窗格控制条。
@MainActor
public final class PaneHeaderBar: GotooFocusableView {

    public var onCopyOther: (() -> Void)?
    public var onMoveOther: (() -> Void)?
    public var onToggleMaximize: (() -> Void)?
    public var onClosePane: (() -> Void)?
    public var onNewPaneTab: (() -> Void)?
    public var onRequestSplitLayoutMenu: (() -> NSMenu?)?
    public var onOrganizeFolder: (() -> Void)?
    public var onActivatePane: (() -> Void)?

    private let locationIconView = GotooCenteredSymbolView(
        symbol: "folder",
        pointSize: 10.5,
        weight: .medium
    )
    private let locationLabel = NSTextField.gotooOpticallyCenteredLabel(
        "", font: DesignTokens.fontMedium(11), alignment: .left, lineBreakMode: .byTruncatingTail, centerByInkContent: true)
    private let statsLabel = NSTextField.gotooOpticallyCenteredLabel(
        "", font: DesignTokens.fontMonoDigits(11), alignment: .left, lineBreakMode: .byTruncatingTail, centerByInkContent: true)
    private let aiOrganizeBtn = GotooPillButton(
        title: GotooL10n.text("paneHeader.aiOrganize.title", defaultValue: "AI Organize"),
        symbol: "sparkles",
        style: .ghost,
        compactIconOnly: false,
        tooltip: GotooL10n.text("paneHeader.aiOrganize.tooltipWithShortcut", defaultValue: "AI Organize Current Folder (⌥⌘O)")
    )
    private let readOnlyArchiveBadge = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("archive.badge.readOnly", defaultValue: "Read-Only Archive"),
        font: DesignTokens.fontMicro(10),
        alignment: .center
    )
    private let writableArchiveBadge = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("archive.badge.writableZip", defaultValue: "Writable ZIP"),
        font: DesignTokens.fontMicro(10),
        alignment: .center
    )
    private let syncBadge = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("paneHeader.badge.sync", defaultValue: "Sync"),
        alignment: .center
    )
    private let copyOtherBtn = IconToolButton(
        symbol: "doc.on.doc",
        tooltip: GotooL10n.text("paneHeader.tooltip.copyToOtherPane", defaultValue: "Copy to Other Pane")
    )
    private let moveOtherBtn = IconToolButton(
        symbol: "arrow.right.doc.on.clipboard",
        tooltip: GotooL10n.text("paneHeader.tooltip.moveToOtherPane", defaultValue: "Move to Other Pane")
    )
    private let newPaneTabBtn = IconToolButton(
        symbol: "plus.rectangle.on.rectangle",
        tooltip: GotooL10n.text("paneTab.new.title", defaultValue: "New Tab in This Pane")
    )
    private let splitLayoutBtn = IconToolButton(
        symbol: "rectangle.split.2x1",
        tooltip: GotooL10n.text("paneHeader.tooltip.adjustSplitRatio", defaultValue: "Adjust Split Ratio")
    )
    private let maxBtn = IconToolButton(
        symbol: "arrow.up.left.and.arrow.down.right",
        tooltip: GotooL10n.text("paneHeader.tooltip.maximizeRestoreWithShortcut", defaultValue: "Maximize/Restore Pane (⇧⌘M)")
    )
    private let closeBtn = IconToolButton(
        symbol: "xmark",
        tooltip: GotooL10n.text("paneHeader.tooltip.closePaneWithShortcut", defaultValue: "Close Current Pane (⌘W)")
    )

    private var currentURL: URL = FileManager.default.homeDirectoryForCurrentUser
    private var currentBrief: FolderBrief?
    private var baseItemSummary: String = ""
    private var hasSelection = false
    private var canShowAIOrganize = false
    private var typographyTier: TypographyTier = .standard
    private var isActive = true
    private var isMultiPane = false
    private var syncOn = false
    private var isReadOnlyArchive = false
    private var locationSeparatorX: CGFloat?
    private var isWritableArchive = false
    public private(set) var currentDisplayPath: String = ""
    public var isShowingReadOnlyArchiveBadge: Bool { !readOnlyArchiveBadge.isHidden }
    public var isShowingWritableArchiveBadge: Bool { !writableArchiveBadge.isHidden }
    public var locationColorHex: String?
    public var isExternalOrRemoteLocation: Bool = false

    public var visibleLocationIconFrame: NSRect { locationIconView.isHidden ? .zero : locationIconView.frame }
    public var visibleLocationLabelFrame: NSRect { locationLabel.isHidden ? .zero : locationLabel.frame }
    public var visibleLocationTextForTesting: String { locationLabel.isHidden ? "" : locationLabel.stringValue }
    public var locationSymbolForTesting: String { locationIconView.symbolName }
    public var locationTooltipForTesting: String? { locationLabel.toolTip }
    public var locationLabelForTesting: NSTextField { locationLabel }
    public var locationIconViewForTesting: GotooCenteredSymbolView { locationIconView }
    public var visibleStatsLabelFrame: NSRect { statsLabel.isHidden ? .zero : statsLabel.frame }
    public var visibleAIOrganizeButtonFrame: NSRect { aiOrganizeBtn.isHidden ? .zero : aiOrganizeBtn.frame }
    public var visibleStatsTextForTesting: String { statsLabel.stringValue }
    public var aiOrganizeButtonForTesting: GotooPillButton { aiOrganizeBtn }
    public var newPaneTabButtonForTesting: IconToolButton { newPaneTabBtn }
    public var splitLayoutButtonForTesting: IconToolButton { splitLayoutBtn }
    public var maxButtonForTesting: IconToolButton { maxBtn }
    public var closeButtonForTesting: IconToolButton { closeBtn }
    internal var copyOtherButtonFrameForTesting: NSRect { copyOtherBtn.frame }
    internal var moveOtherButtonFrameForTesting: NSRect { moveOtherBtn.frame }
    internal var newPaneTabButtonFrameForTesting: NSRect { newPaneTabBtn.frame }
    internal var maxButtonFrameForTesting: NSRect { maxBtn.frame }
    internal var closeButtonFrameForTesting: NSRect { closeBtn.frame }

    /// 从完整 `displayPath` 与 `url` 提取适合在多窗格底栏展示的紧凑叶目录或位置名称。
    public static func compactLocationTitle(displayPath: String, url: URL) -> String {
        let trimmed = displayPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if url.isFileURL {
                let name = url.standardizedFileURL.lastPathComponent
                return name.isEmpty ? url.standardizedFileURL.path : name
            }
            let name = url.lastPathComponent
            return name.isEmpty ? url.absoluteString : name
        }

        // Cloud breadcrumbs ("Google Drive / Projects / Q4") or archive paths ("release.zip / docs/assets")
        if trimmed.contains(" / ") {
            let segments = trimmed.components(separatedBy: " / ")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if let lastSegment = segments.last {
                let stripped = lastSegment.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if stripped.contains("/") {
                    let parts = stripped.split(separator: "/").filter { !$0.isEmpty }
                    if let leaf = parts.last {
                        return String(leaf)
                    }
                }
                if !stripped.isEmpty {
                    return stripped
                }
                if let first = segments.first, !first.isEmpty {
                    return first
                }
            }
        }

        // Named remote server path ("Prod:/var/www/app" or "Prod:/")
        if !trimmed.contains("://"), let colonSlashRange = trimmed.range(of: ":/") {
            let serverName = String(trimmed[..<colonSlashRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let remotePathStart = trimmed.index(after: colonSlashRange.lowerBound)
            let remotePath = String(trimmed[remotePathStart...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if remotePath.isEmpty {
                return serverName.isEmpty ? "/" : serverName
            }
            let parts = remotePath.split(separator: "/").filter { !$0.isEmpty }
            if let leaf = parts.last {
                return String(leaf)
            }
            return serverName.isEmpty ? "/" : serverName
        }

        // Fallback URL string ("gotoo-cloud://...", "sftp://...")
        if trimmed.contains("://"), let parsedURL = URL(string: trimmed) {
            let leaf = parsedURL.lastPathComponent
            if !leaf.isEmpty && leaf != "/" {
                return leaf
            }
            if let host = parsedURL.host, !host.isEmpty {
                return host
            }
            return trimmed
        }

        // POSIX local path or unnamed remote path ("/Users/alice/Reports", "/")
        if trimmed.hasPrefix("/") {
            let stripped = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if stripped.isEmpty {
                return "/"
            }
            let parts = stripped.split(separator: "/").filter { !$0.isEmpty }
            if let leaf = parts.last {
                return String(leaf)
            }
            return "/"
        }

        let stripped = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return stripped.isEmpty ? trimmed : stripped
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true

        locationIconView.isHidden = true
        locationLabel.font = DesignTokens.fontMedium(11)
        locationLabel.lineBreakMode = .byTruncatingTail
        locationLabel.isHidden = true
        locationLabel.setAccessibilityLabel(GotooL10n.text("workspace.paneHeader.location", defaultValue: "Pane Location"))

        statsLabel.font = DesignTokens.fontMonoDigits(11)
        statsLabel.lineBreakMode = .byTruncatingTail
        statsLabel.setAccessibilityLabel(GotooL10n.text("paneHeader.a11y.folderStats", defaultValue: "Folder Item Summary"))

        aiOrganizeBtn.font = DesignTokens.fontMicro(10.5)
        aiOrganizeBtn.cornerRadius = DesignTokens.radiusControl
        aiOrganizeBtn.compactIconOnly = false
        aiOrganizeBtn.horizontalPadding = 6
        aiOrganizeBtn.verticalPadding = 2
        aiOrganizeBtn.symbolPointSize = 10
        aiOrganizeBtn.isHidden = true
        aiOrganizeBtn.target = self
        aiOrganizeBtn.action = #selector(organizeFolder)

        copyOtherBtn.onClick = { [weak self] in self?.onCopyOther?() }
        moveOtherBtn.onClick = { [weak self] in self?.onMoveOther?() }
        newPaneTabBtn.acceptsKeyboardFocus = true
        newPaneTabBtn.symbolPointSize = 11.0
        newPaneTabBtn.setAccessibilityLabel(GotooL10n.text("paneTab.new.accessibility", defaultValue: "New Tab in This Pane"))
        newPaneTabBtn.onClick = { [weak self] in
            self?.onActivatePane?()
            self?.onNewPaneTab?()
        }
        splitLayoutBtn.acceptsKeyboardFocus = true
        splitLayoutBtn.symbolPointSize = 11.5
        splitLayoutBtn.setAccessibilityLabel(
            GotooL10n.text("paneHeader.tooltip.adjustSplitRatio", defaultValue: "Adjust Split Ratio")
        )
        splitLayoutBtn.onClick = { [weak self] in
            guard let self, let menu = self.onRequestSplitLayoutMenu?() else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: self.splitLayoutBtn.bounds.height + 2), in: self.splitLayoutBtn)
        }
        maxBtn.onClick = { [weak self] in self?.onToggleMaximize?() }
        closeBtn.acceptsKeyboardFocus = true
        closeBtn.symbolPointSize = 10.5
        closeBtn.setAccessibilityLabel(GotooL10n.text("paneHeader.tooltip.closePane", defaultValue: "Close Current Pane"))
        closeBtn.onClick = { [weak self] in self?.onClosePane?() }

        readOnlyArchiveBadge.wantsLayer = true
        readOnlyArchiveBadge.layer?.cornerRadius = 5
        readOnlyArchiveBadge.layer?.borderWidth = DesignTokens.strokeHairline
        readOnlyArchiveBadge.isHidden = true
        readOnlyArchiveBadge.setAccessibilityLabel(
            GotooL10n.text("archive.badge.readOnly", defaultValue: "Read-Only Archive")
        )
        readOnlyArchiveBadge.toolTip = GotooL10n.text(
            "archive.badge.readOnly.tooltip",
            defaultValue: "Currently browsing archive contents in read-only mode"
        )

        writableArchiveBadge.wantsLayer = true
        writableArchiveBadge.layer?.cornerRadius = 5
        writableArchiveBadge.layer?.borderWidth = DesignTokens.strokeHairline
        writableArchiveBadge.isHidden = true
        writableArchiveBadge.setAccessibilityLabel(
            GotooL10n.text("archive.badge.writableZip", defaultValue: "Writable ZIP")
        )
        writableArchiveBadge.toolTip = GotooL10n.text(
            "archive.badge.writableZip.tooltip",
            defaultValue: "Writable ZIP archive: drop files to add or press ⌘⌫ to delete entries"
        )
        syncBadge.font = DesignTokens.fontMicro(10)
        syncBadge.isHidden = true

        for v: NSView in [
            locationIconView, locationLabel, statsLabel, aiOrganizeBtn, readOnlyArchiveBadge, writableArchiveBadge, syncBadge,
            copyOtherBtn, moveOtherBtn, newPaneTabBtn, splitLayoutBtn, maxBtn, closeBtn,
        ] {
            addSubview(v)
        }
        refreshShortcutTooltips()
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var isKeyboardFocusable: Bool { true }
    public override var focusRingCornerRadius: CGFloat { 6 }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onActivatePane?()
        }
        return accepted
    }

    public override func handleKeyboardPrimaryAction() -> Bool {
        onActivatePane?()
        return true
    }

    public func refreshShortcutTooltips() {
        aiOrganizeBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("paneHeader.aiOrganize.tooltip", defaultValue: "AI Organize Current Folder"),
            action: .aiOrganize
        )
        newPaneTabBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("paneTab.new.title", defaultValue: "New Tab in This Pane"),
            action: .newPaneTab
        )
        closeBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("paneHeader.tooltip.closePane", defaultValue: "Close Current Pane"),
            action: .closeTab
        )
        copyOtherBtn.toolTip = GotooTooltipController.tooltipText(
            isReadOnlyArchive
                ? GotooL10n.text("paneHeader.tooltip.extractToOtherPane", defaultValue: "Extract to Other Pane")
                : GotooL10n.text("paneHeader.tooltip.copyToOtherPane", defaultValue: "Copy to Other Pane"),
            action: .copyToOtherPane
        )
        moveOtherBtn.toolTip =
            isReadOnlyArchive
            ? GotooL10n.text("paneHeader.tooltip.archiveReadOnlyMove", defaultValue: "Archive is read-only and cannot be moved")
            : GotooTooltipController.tooltipText(
                GotooL10n.text("paneHeader.tooltip.moveToOtherPane", defaultValue: "Move to Other Pane"),
                action: .moveToOtherPane
            )
        needsLayout = true
        needsDisplay = true
    }

    private func updateLocationColors() {
        let theme = AppState.shared.resolvedTheme
        let nextLabelColor = isActive ? theme.inkPrimary : theme.inkSecondary
        if locationLabel.textColor != nextLabelColor {
            locationLabel.textColor = nextLabelColor
        }

        let baseAccent =
            locationColorHex.flatMap { LocationColorPalette.nsColor(fromHex: $0) }
            ?? theme.accent.withAlphaComponent(isActive ? 0.85 : 0.45)
        let nextTint: NSColor
        if isReadOnlyArchive {
            nextTint = theme.warning.withAlphaComponent(isActive ? 0.95 : 0.65)
        } else if isExternalOrRemoteLocation {
            nextTint = baseAccent.withAlphaComponent(isActive ? 0.95 : 0.65)
        } else {
            nextTint = isActive ? theme.inkSecondary : theme.inkTertiary
        }
        if locationIconView.tintColor != nextTint {
            locationIconView.tintColor = nextTint
        }
    }

    public func applyTheme() {
        let scale = DesignTokens.typography(for: typographyTier)
        locationLabel.font = DesignTokens.fontMedium(typographyTier == .standard ? 11.0 : 10.0)
        locationIconView.pointSize = (typographyTier == .standard) ? 10.5 : 9.5
        statsLabel.font = DesignTokens.fontMonoDigits(typographyTier == .standard ? 11.0 : 10.0)
        aiOrganizeBtn.font = (typographyTier == .standard) ? DesignTokens.fontMicro(10.5) : scale.microFont
        readOnlyArchiveBadge.font = scale.microFont
        writableArchiveBadge.font = scale.microFont
        syncBadge.font = scale.microFont
        updateLocationColors()
        locationIconView.needsDisplay = true
        aiOrganizeBtn.needsDisplay = true
        for btn in [copyOtherBtn, moveOtherBtn, newPaneTabBtn, splitLayoutBtn, maxBtn, closeBtn] {
            btn.needsDisplay = true
        }
        needsLayout = true
        needsDisplay = true
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        applyTheme()
    }

    public func updateLocationAppearance(colorHex: String?, isExternalOrRemote: Bool) {
        self.locationColorHex = colorHex
        self.isExternalOrRemoteLocation = isExternalOrRemote
        updateLocationColors()
        needsDisplay = true
    }

    private func refreshStatsDisplay() {
        if hasSelection {
            statsLabel.stringValue = baseItemSummary
            statsLabel.toolTip = currentBrief?.summaryText ?? (baseItemSummary.isEmpty ? nil : baseItemSummary)
        } else if let brief = currentBrief, brief.totalCount > 0 {
            statsLabel.stringValue = StatusBarView.compactBriefText(for: brief)
            statsLabel.toolTip = brief.summaryText
        } else {
            statsLabel.stringValue = baseItemSummary
            statsLabel.toolTip = baseItemSummary.isEmpty ? nil : baseItemSummary
        }
    }

    public func updateFolderBrief(_ brief: FolderBrief?) {
        if let brief, brief.totalCount > 0 {
            currentBrief = brief
        } else {
            currentBrief = nil
        }
        refreshStatsDisplay()
        needsLayout = true
        needsDisplay = true
    }

    public func updateSelectionSummary(_ itemSummary: String, hasSelection: Bool) {
        self.baseItemSummary = itemSummary
        self.hasSelection = hasSelection
        let showTransferBtns = isMultiPane && isActive
        copyOtherBtn.isHidden = !showTransferBtns
        moveOtherBtn.isHidden = !showTransferBtns
        copyOtherBtn.isEnabled = hasSelection
        moveOtherBtn.isEnabled = hasSelection && !isReadOnlyArchive && !isWritableArchive
        refreshStatsDisplay()
        needsLayout = true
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
        canUp: Bool = true,
        editablePath: String? = nil,
        locationSymbol: String = "folder",
        activeServerID: UUID? = nil,
        isReadOnlyArchive: Bool = false,
        isWritableArchive: Bool = false,
        itemSummary: String = "",
        canShowAIOrganize: Bool? = nil
    ) {
        let isArchive = isReadOnlyArchive || isWritableArchive
        let resolvedCanShowOrganize = canShowAIOrganize ?? (!isArchive && activeServerID == nil && url.isFileURL)
        if url != currentURL || !resolvedCanShowOrganize {
            currentBrief = nil
        }
        self.currentURL = url
        self.isActive = isActive
        self.isMultiPane = isMultiPane
        self.syncOn = syncOn
        self.isReadOnlyArchive = isReadOnlyArchive
        self.isWritableArchive = isWritableArchive
        self.hasSelection = hasSelection
        self.baseItemSummary = itemSummary
        self.canShowAIOrganize = resolvedCanShowOrganize

        if let displayPath, !displayPath.isEmpty {
            currentDisplayPath = displayPath
        } else if !url.isFileURL {
            currentDisplayPath = url.absoluteString
        } else {
            currentDisplayPath = url.standardizedFileURL.path
        }

        locationIconView.symbolName = locationSymbol.isEmpty ? "folder" : locationSymbol
        let compactTitle = Self.compactLocationTitle(displayPath: currentDisplayPath, url: url)
        locationLabel.stringValue = compactTitle
        let fullPathTooltip = currentDisplayPath.isEmpty ? nil : currentDisplayPath
        locationIconView.toolTip = fullPathTooltip
        locationLabel.toolTip = fullPathTooltip
        locationLabel.setAccessibilityHelp(fullPathTooltip)
        updateLocationColors()

        refreshStatsDisplay()

        aiOrganizeBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("paneHeader.aiOrganize.tooltip", defaultValue: "AI Organize Current Folder"),
            action: .aiOrganize
        )
        newPaneTabBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("paneTab.new.title", defaultValue: "New Tab in This Pane"),
            action: .newPaneTab
        )
        maxBtn.toolTip = GotooTooltipController.tooltipText(
            isMaximized
                ? GotooL10n.text("paneHeader.tooltip.restorePane", defaultValue: "Restore Pane")
                : GotooL10n.text("paneHeader.tooltip.maximizePane", defaultValue: "Maximize Pane"),
            action: .maximizePane
        )
        closeBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("paneHeader.tooltip.closePane", defaultValue: "Close Current Pane"),
            action: .closeTab
        )

        let showTransferBtns = isMultiPane && isActive
        copyOtherBtn.isHidden = !showTransferBtns
        moveOtherBtn.isHidden = !showTransferBtns
        copyOtherBtn.isEnabled = hasSelection
        copyOtherBtn.toolTip = GotooTooltipController.tooltipText(
            isArchive
                ? GotooL10n.text("paneHeader.tooltip.extractToOtherPane", defaultValue: "Extract to Other Pane")
                : GotooL10n.text("paneHeader.tooltip.copyToOtherPane", defaultValue: "Copy to Other Pane"),
            action: .copyToOtherPane
        )
        moveOtherBtn.isEnabled = hasSelection && !isArchive
        if isReadOnlyArchive {
            moveOtherBtn.toolTip = GotooL10n.text(
                "paneHeader.tooltip.archiveReadOnlyMove",
                defaultValue: "Archive is read-only and cannot be moved"
            )
        } else if isWritableArchive {
            moveOtherBtn.toolTip = GotooL10n.text(
                "archive.header.moveDisabledWritableTooltip",
                defaultValue: "Direct move from a ZIP archive is not supported; extract or delete entries instead"
            )
        } else {
            moveOtherBtn.toolTip = GotooTooltipController.tooltipText(
                GotooL10n.text("paneHeader.tooltip.moveToOtherPane", defaultValue: "Move to Other Pane"),
                action: .moveToOtherPane
            )
        }
        readOnlyArchiveBadge.isHidden = !isReadOnlyArchive
        writableArchiveBadge.isHidden = !isWritableArchive
        newPaneTabBtn.isHidden = !isMultiPane
        splitLayoutBtn.isHidden = !isMultiPane || isMaximized
        maxBtn.isHidden = !isMultiPane
        closeBtn.isHidden = !isMultiPane
        syncBadge.isHidden = !(isMultiPane && syncOn)
        maxBtn.symbolName = isMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        let ctrlAlpha: CGFloat = isActive ? 1.0 : 0.55
        for b in [newPaneTabBtn, splitLayoutBtn, maxBtn, closeBtn] {
            b.alphaValue = ctrlAlpha
        }
        aiOrganizeBtn.alphaValue = isActive ? 1.0 : 0.65
        needsLayout = true
        needsDisplay = true
    }

    @objc private func organizeFolder() {
        onActivatePane?()
        onOrganizeFolder?()
    }

    // MARK: - NSAccessibility

    public override func isAccessibilityElement() -> Bool { true }
    public override func accessibilityRole() -> NSAccessibility.Role? { .group }
    public override func accessibilityLabel() -> String? {
        GotooL10n.text("paneHeader.a11y.statusBar", defaultValue: "Pane Status Bar")
    }

    public override func accessibilityPerformPress() -> Bool {
        onActivatePane?()
        return true
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        for btn: NSView in [aiOrganizeBtn, copyOtherBtn, moveOtherBtn, newPaneTabBtn, splitLayoutBtn, maxBtn, closeBtn]
        where !btn.isHidden && btn.frame.contains(local) {
            return super.hitTest(point)
        }
        return self
    }

    public override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        onActivatePane?()
        super.mouseDown(with: event)
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let btnSize = min(
            max(DesignTokens.minPointerTarget, ceil(DesignTokens.minPointerTarget * DesignTokens.activeTextScale)),
            max(DesignTokens.minPointerTarget, h - 4)
        )
        let btnGap: CGFloat = 2
        let btnY = round(((h - btnSize) / 2) * 2) / 2
        locationSeparatorX = nil

        let leftPad = DesignTokens.listPillInset + DesignTokens.listInnerPadding
        let shouldShowOrganize = canShowAIOrganize || currentBrief != nil
        let hasLocation = isMultiPane && !locationLabel.stringValue.isEmpty
        var rx = bounds.width - 10
        if isMultiPane {
            let minLocReserve: CGFloat = hasLocation ? 54 : 0
            let minOrgReserve: CGFloat = shouldShowOrganize ? (btnSize + 4) : 0
            let secondaryFloor = leftPad + minLocReserve + minOrgReserve

            rx -= btnSize
            closeBtn.isHidden = false
            closeBtn.frame = NSRect(x: max(0, rx), y: btnY, width: btnSize, height: btnSize)
            if rx - (btnGap + btnSize) >= leftPad {
                rx -= (btnGap + btnSize)
                maxBtn.isHidden = false
                maxBtn.frame = NSRect(x: rx, y: btnY, width: btnSize, height: btnSize)
            } else {
                maxBtn.isHidden = true
                maxBtn.frame = .zero
            }
            if !splitLayoutBtn.isHidden && rx - (btnGap + btnSize) >= leftPad {
                rx -= (btnGap + btnSize)
                splitLayoutBtn.frame = NSRect(x: rx, y: btnY, width: btnSize, height: btnSize)
            } else {
                splitLayoutBtn.frame = .zero
            }
            if rx - (btnGap + btnSize) >= leftPad {
                rx -= (btnGap + btnSize)
                newPaneTabBtn.isHidden = false
                newPaneTabBtn.frame = NSRect(x: rx, y: btnY, width: btnSize, height: btnSize)
            } else {
                newPaneTabBtn.isHidden = true
                newPaneTabBtn.frame = .zero
            }
            if isActive && rx - (btnGap + btnSize) * 2 >= secondaryFloor {
                rx -= (btnGap + btnSize)
                moveOtherBtn.isHidden = false
                moveOtherBtn.frame = NSRect(x: rx, y: btnY, width: btnSize, height: btnSize)
                rx -= (btnGap + btnSize)
                copyOtherBtn.isHidden = false
                copyOtherBtn.frame = NSRect(x: rx, y: btnY, width: btnSize, height: btnSize)
            } else {
                moveOtherBtn.isHidden = true
                copyOtherBtn.isHidden = true
                moveOtherBtn.frame = .zero
                copyOtherBtn.frame = .zero
            }
            if syncOn {
                let badgeW = max(26, ceil(26 * DesignTokens.activeTextScale))
                if rx - (badgeW + 4) >= leftPad {
                    rx -= (badgeW + 4)
                    syncBadge.isHidden = false
                    syncBadge.frame = NSRect(x: rx, y: 0, width: badgeW, height: h)
                } else {
                    syncBadge.isHidden = true
                    syncBadge.frame = .zero
                }
            } else {
                syncBadge.frame = .zero
            }
        } else {
            closeBtn.frame = .zero
            maxBtn.frame = .zero
            splitLayoutBtn.frame = .zero
            newPaneTabBtn.isHidden = true
            newPaneTabBtn.frame = .zero
            moveOtherBtn.frame = .zero
            copyOtherBtn.frame = .zero
            syncBadge.frame = .zero
        }

        let activeArchiveBadge: NSTextField?
        if isReadOnlyArchive {
            activeArchiveBadge = readOnlyArchiveBadge
            writableArchiveBadge.isHidden = true
            writableArchiveBadge.frame = .zero
        } else if isWritableArchive {
            activeArchiveBadge = writableArchiveBadge
            readOnlyArchiveBadge.isHidden = true
            readOnlyArchiveBadge.frame = .zero
        } else {
            activeArchiveBadge = nil
            readOnlyArchiveBadge.isHidden = true
            readOnlyArchiveBadge.frame = .zero
            writableArchiveBadge.isHidden = true
            writableArchiveBadge.frame = .zero
        }

        if let badge = activeArchiveBadge {
            let badgeFont = badge.font ?? DesignTokens.typography(for: typographyTier).microFont
            let textW = ceil((badge.stringValue as NSString).size(withAttributes: [.font: badgeFont]).width)
            let badgeW = max(52, textW + 14)
            let badgeH = min(20, max(16, h - 8))
            rx -= (badgeW + 4)
            badge.isHidden = false
            badge.frame = NSRect(x: rx, y: floor((h - badgeH) / 2), width: badgeW, height: badgeH)
        }

        let hasStats = !statsLabel.stringValue.isEmpty
        let aiOrganizeTitle = GotooL10n.text("paneHeader.aiOrganize.title", defaultValue: "AI Organize")

        if !isMultiPane {
            locationIconView.isHidden = true
            locationIconView.frame = .zero
            locationLabel.isHidden = true
            locationLabel.frame = .zero

            if shouldShowOrganize {
                let orgGap: CGFloat = (rx < bounds.width - 10) ? 4 : 0
                aiOrganizeBtn.compactIconOnly = false
                aiOrganizeBtn.horizontalPadding = 6
                aiOrganizeBtn.title = aiOrganizeTitle
                let fullBtnW = max(62, ceil(aiOrganizeBtn.intrinsicContentSize.width))
                let availForOrganize = rx - orgGap - leftPad
                let minStatsReserve: CGFloat = hasStats ? 48 : 0
                if availForOrganize >= fullBtnW + minStatsReserve {
                    rx -= orgGap
                    aiOrganizeBtn.isHidden = false
                    aiOrganizeBtn.frame = NSRect(x: rx - fullBtnW, y: btnY, width: fullBtnW, height: btnSize)
                    rx -= fullBtnW
                } else if availForOrganize >= btnSize {
                    rx -= orgGap
                    aiOrganizeBtn.compactIconOnly = true
                    aiOrganizeBtn.horizontalPadding = 5
                    aiOrganizeBtn.title = ""
                    aiOrganizeBtn.isHidden = false
                    aiOrganizeBtn.frame = NSRect(x: rx - btnSize, y: btnY, width: btnSize, height: btnSize)
                    rx -= btnSize
                } else {
                    aiOrganizeBtn.isHidden = true
                    aiOrganizeBtn.frame = .zero
                }
            } else {
                aiOrganizeBtn.isHidden = true
                aiOrganizeBtn.frame = .zero
            }

            let statsRightLimit = rx - (rx < bounds.width - 10 ? 8 : 0)
            let statsW = max(0, statsRightLimit - leftPad)
            if hasStats && statsW >= 32 {
                statsLabel.isHidden = false
                statsLabel.frame = NSRect(x: leftPad, y: 0, width: statsW, height: h)
            } else {
                statsLabel.isHidden = true
                statsLabel.frame = .zero
            }
            return
        }

        // Multi-pane mode: reserve leading location indicator before statsLabel / full aiOrganizeBtn
        let locIconW: CGFloat = 13
        let locIconGap: CGFloat = 4
        let locGapAfter: CGFloat = 10
        let locRightGap: CGFloat = 8
        let minStatsVisibleW: CGFloat = 32

        let locFont = locationLabel.font ?? DesignTokens.fontMedium(typographyTier == .standard ? 11.0 : 10.0)
        let idealLocTextW: CGFloat =
            hasLocation
            ? ceil((locationLabel.stringValue as NSString).size(withAttributes: [.font: locFont]).width) + 2
            : 0
        let idealLocTotalW: CGFloat = hasLocation ? (locIconW + locIconGap + idealLocTextW) : 0
        let minLocTextW: CGFloat = min(idealLocTextW, 36)
        let minLocTotalW: CGFloat = hasLocation ? (locIconW + locIconGap + minLocTextW) : 0

        if shouldShowOrganize {
            let orgGap: CGFloat = (rx < bounds.width - 10) ? 4 : 0
            aiOrganizeBtn.compactIconOnly = false
            aiOrganizeBtn.horizontalPadding = 6
            aiOrganizeBtn.title = aiOrganizeTitle
            let fullBtnW = max(62, ceil(aiOrganizeBtn.intrinsicContentSize.width))
            let availForOrganize = rx - orgGap - leftPad
            let locReserveForFull: CGFloat = hasLocation ? (minLocTotalW + locRightGap) : 0
            let statsReserveForFull: CGFloat = hasStats ? ((hasLocation ? locGapAfter : 0) + 48) : 0
            if availForOrganize >= fullBtnW + locReserveForFull + statsReserveForFull {
                rx -= orgGap
                aiOrganizeBtn.isHidden = false
                aiOrganizeBtn.frame = NSRect(x: rx - fullBtnW, y: btnY, width: fullBtnW, height: btnSize)
                rx -= fullBtnW
            } else if availForOrganize >= btnSize {
                rx -= orgGap
                aiOrganizeBtn.compactIconOnly = true
                aiOrganizeBtn.horizontalPadding = 5
                aiOrganizeBtn.title = ""
                aiOrganizeBtn.isHidden = false
                aiOrganizeBtn.frame = NSRect(x: rx - btnSize, y: btnY, width: btnSize, height: btnSize)
                rx -= btnSize
            } else {
                aiOrganizeBtn.isHidden = true
                aiOrganizeBtn.frame = .zero
            }
        } else {
            aiOrganizeBtn.isHidden = true
            aiOrganizeBtn.frame = .zero
        }

        let leftRightLimit = rx - (rx < bounds.width - 10 ? locRightGap : 0)
        let leftBudget = max(0, leftRightLimit - leftPad)

        if hasLocation {
            let statsFont = statsLabel.font ?? DesignTokens.fontMonoDigits(typographyTier == .standard ? 11.0 : 10.0)
            let idealStatsW: CGFloat =
                hasStats
                ? ceil((statsLabel.stringValue as NSString).size(withAttributes: [.font: statsFont]).width) + 2
                : 0
            let canShowStatsWithLoc = hasStats && leftBudget >= minLocTotalW + locGapAfter + minStatsVisibleW

            if canShowStatsWithLoc {
                let locW: CGFloat
                if idealLocTotalW + locGapAfter + idealStatsW <= leftBudget {
                    locW = idealLocTotalW
                } else {
                    let reservedForStats = min(idealStatsW, max(minStatsVisibleW, floor((leftBudget - locGapAfter) * 0.35)))
                    let maxLocW = max(minLocTotalW, leftBudget - locGapAfter - reservedForStats)
                    locW = min(idealLocTotalW, maxLocW)
                }
                let locTextW = max(0, locW - locIconW - locIconGap)
                locationIconView.isHidden = false
                locationIconView.frame = NSRect(x: leftPad, y: 0, width: locIconW, height: h)
                locationLabel.isHidden = false
                locationLabel.frame = NSRect(x: leftPad + locIconW + locIconGap, y: 0, width: locTextW, height: h)

                let statsX = leftPad + locW + locGapAfter
                let statsW = max(0, leftRightLimit - statsX)
                statsLabel.isHidden = false
                statsLabel.frame = NSRect(x: statsX, y: 0, width: statsW, height: h)
                locationSeparatorX = floor(statsX - locGapAfter / 2)
            } else {
                statsLabel.isHidden = true
                statsLabel.frame = .zero

                let minReadableLocTextW = min(idealLocTextW, 18)
                if leftBudget >= locIconW + locIconGap + minReadableLocTextW {
                    let locW = min(idealLocTotalW, leftBudget)
                    let locTextW = max(0, locW - locIconW - locIconGap)
                    locationIconView.isHidden = false
                    locationIconView.frame = NSRect(x: leftPad, y: 0, width: locIconW, height: h)
                    locationLabel.isHidden = false
                    locationLabel.frame = NSRect(x: leftPad + locIconW + locIconGap, y: 0, width: locTextW, height: h)
                } else if leftBudget >= locIconW {
                    locationIconView.isHidden = false
                    locationIconView.frame = NSRect(x: leftPad, y: 0, width: locIconW, height: h)
                    locationLabel.isHidden = true
                    locationLabel.frame = .zero
                } else {
                    locationIconView.isHidden = true
                    locationIconView.frame = .zero
                    locationLabel.isHidden = true
                    locationLabel.frame = .zero
                }
            }
        } else {
            locationIconView.isHidden = true
            locationIconView.frame = .zero
            locationLabel.isHidden = true
            locationLabel.frame = .zero

            if hasStats && leftBudget >= minStatsVisibleW {
                statsLabel.isHidden = false
                statsLabel.frame = NSRect(x: leftPad, y: 0, width: leftBudget, height: h)
            } else {
                statsLabel.isHidden = true
                statsLabel.frame = .zero
            }
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        (isActive ? theme.surfaceBackground : theme.surfaceBackground.withAlphaComponent(0.65)).setFill()
        bounds.fill()

        updateLocationColors()
        statsLabel.textColor = isActive ? theme.inkSecondary : theme.inkTertiary
        syncBadge.textColor = theme.accent
        if !readOnlyArchiveBadge.isHidden {
            readOnlyArchiveBadge.textColor = theme.inkSecondary
            readOnlyArchiveBadge.layer?.backgroundColor = theme.warning.withAlphaComponent(theme.isDark ? 0.18 : 0.12).cgColor
            readOnlyArchiveBadge.layer?.borderColor = theme.warning.withAlphaComponent(theme.isDark ? 0.38 : 0.28).cgColor
            readOnlyArchiveBadge.layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        }
        if !writableArchiveBadge.isHidden {
            writableArchiveBadge.textColor = theme.inkSecondary
            writableArchiveBadge.layer?.backgroundColor = theme.accent.withAlphaComponent(theme.isDark ? 0.16 : 0.10).cgColor
            writableArchiveBadge.layer?.borderColor = theme.accent.withAlphaComponent(theme.isDark ? 0.34 : 0.24).cgColor
            writableArchiveBadge.layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        }

        if let sepX = locationSeparatorX {
            let sepH = min(11, max(8, bounds.height - 18))
            let sepY = round(((bounds.height - sepH) / 2) * 2) / 2
            theme.hairline.setFill()
            NSRect(x: sepX, y: sepY, width: DesignTokens.strokeHairline, height: sepH).fill()
        }

        let baseAccent =
            locationColorHex.flatMap { LocationColorPalette.nsColor(fromHex: $0) }
            ?? theme.accent.withAlphaComponent(isActive ? 0.85 : 0.45)

        if isReadOnlyArchive || isWritableArchive {
            if isMultiPane && isActive {
                theme.accent.withAlphaComponent(theme.isDark ? 0.65 : 0.68).setFill()
                NSRect(x: 0, y: 0, width: bounds.width, height: 2.0).fill()
            }
        } else if isExternalOrRemoteLocation {
            baseAccent.withAlphaComponent(isActive ? 0.60 : 0.25).setFill()
            let accentH: CGFloat = (isMultiPane && isActive) ? 2.0 : 1.5
            NSRect(x: 0, y: 0, width: bounds.width, height: accentH).fill()
        } else if isMultiPane && isActive {
            theme.accent.withAlphaComponent(theme.isDark ? 0.65 : 0.68).setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: 2.0).fill()
        }

        theme.hairline.setFill()
        NSRect(x: 0, y: max(0, bounds.height - 0.5), width: bounds.width, height: 0.5).fill()

        drawKeyboardFocusRingIfNeeded()
    }
}

@MainActor
internal final class DualPaneFooterActionButton: GotooFocusableView {
    var symbolName: String { didSet { needsDisplay = true } }
    var title: String = "" { didSet { needsDisplay = true } }
    var font: NSFont = DesignTokens.fontMedium(10.5) { didSet { needsDisplay = true } }
    var symbolPointSize: CGFloat = 10.0 { didSet { needsDisplay = true } }
    var isEnabled: Bool = true {
        didSet {
            if !isEnabled {
                isHovered = false
                isPressed = false
                clearKeyboardFocusRing()
            }
            needsDisplay = true
        }
    }
    var onClick: (() -> Void)?

    override var isKeyboardFocusable: Bool { isEnabled }
    override var focusRingCornerRadius: CGFloat { 4 }
    override var focusRingRect: NSRect { bounds.insetBy(dx: 1, dy: 2) }

    private var isHovered = false
    private var isPressed = false
    private var hoverTrackingArea: NSTrackingArea?

    init(symbolName: String, title: String = "") {
        self.symbolName = symbolName
        self.title = title
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func preferredWidth() -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let textW = (title as NSString).size(withAttributes: attrs).width
        let symbolW: CGFloat = symbolPointSize + 2
        return ceil(6 + symbolW + 4 + textW + 6)
    }

    func triggerActionIfEnabled() {
        guard isEnabled else { return }
        onClick?()
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        guard isEnabled else { return false }
        triggerActionIfEnabled()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        guard isEnabled else { return }
        isPressed = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = isPressed
        isPressed = false
        needsDisplay = true
        guard isEnabled, wasPressed else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onClick?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        if isEnabled && (isPressed || isHovered) {
            let pillRect = bounds.insetBy(dx: 0.5, dy: 2)
            let path = NSBezierPath(roundedRect: pillRect, xRadius: 4, yRadius: 4)
            (isPressed ? theme.controlPressed : theme.controlHover).setFill()
            path.fill()
            if theme.isIncreasedContrast {
                theme.controlBorderHover.setStroke()
                path.lineWidth = DesignTokens.strokeRegular
                path.stroke()
            }
        }

        let inkColor: NSColor
        if !isEnabled {
            inkColor = theme.inkTertiary.withAlphaComponent(0.55)
        } else if isHovered || isPressed {
            inkColor = theme.inkPrimary
        } else {
            inkColor = theme.inkSecondary
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: inkColor,
        ]
        GotooTextMetrics.drawOpticallyCenteredIconAndText(
            symbolName: symbolName,
            symbolPointSize: symbolPointSize,
            symbolWeight: .medium,
            title: title,
            attributes: attrs,
            tint: inkColor,
            in: bounds,
            horizontalInset: 6,
            spacing: 4,
            accessibilityDescription: title,
            isFlipped: false,
            backingScale: window?.backingScaleFactor ?? 2.0
        )

        drawKeyboardFocusRingIfNeeded()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityTitle() -> String? { title }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func accessibilityPerformPress() -> Bool {
        handleKeyboardPrimaryAction()
    }
}

/// Subtle multi-pane footer hint bar showing live F5/F6/switch shortcuts and the opposite pane's target folder name.
@MainActor
public final class DualPaneHintFooterView: NSView {
    public static let barHeight: CGFloat = 24

    public var onCopyToOtherPane: (() -> Void)?
    public var onMoveToOtherPane: (() -> Void)?
    public var onCyclePane: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?

    private let copyButton = DualPaneFooterActionButton(symbolName: "doc.on.doc")
    private let moveButton = DualPaneFooterActionButton(symbolName: "arrow.right.doc.on.clipboard")
    private let switchButton = DualPaneFooterActionButton(symbolName: "arrow.right.square")
    private let targetArrowView = GotooCenteredSymbolView(symbol: "arrow.right", pointSize: 9.5, weight: .semibold)
    private let targetFolderLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMedium(10.5),
        alignment: .right,
        lineBreakMode: .byTruncatingMiddle,
        centerByInkContent: true
    )

    private var typographyTier: TypographyTier = .standard
    private var sourceIsReadOnlyArchive = false
    private var targetIsReadOnlyArchive = false
    private var targetFolderName: String = ""

    internal var copyButtonFrameForTesting: NSRect { copyButton.frame }
    internal var moveButtonFrameForTesting: NSRect { moveButton.frame }
    internal var switchButtonFrameForTesting: NSRect { switchButton.isHidden ? .zero : switchButton.frame }
    internal var targetArrowFrameForTesting: NSRect { targetArrowView.isHidden ? .zero : targetArrowView.frame }
    internal var targetLabelFrameForTesting: NSRect { targetFolderLabel.isHidden ? .zero : targetFolderLabel.frame }
    internal var isCopyEnabledForTesting: Bool { copyButton.isEnabled }
    internal var isMoveEnabledForTesting: Bool { moveButton.isEnabled }
    internal var copyButtonTitleForTesting: String { copyButton.title }
    internal var moveButtonTitleForTesting: String { moveButton.title }
    internal var targetLabelLineBreakModeForTesting: NSLineBreakMode { targetFolderLabel.lineBreakMode }
    internal var copyButtonForTesting: DualPaneFooterActionButton { copyButton }
    internal var moveButtonForTesting: DualPaneFooterActionButton { moveButton }
    internal var switchButtonForTesting: DualPaneFooterActionButton { switchButton }
    internal func simulateCopyClickForTesting() { copyButton.triggerActionIfEnabled() }
    internal func simulateMoveClickForTesting() { moveButton.triggerActionIfEnabled() }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true

        copyButton.onClick = { [weak self] in self?.onCopyToOtherPane?() }
        moveButton.onClick = { [weak self] in self?.onMoveToOtherPane?() }
        switchButton.onClick = { [weak self] in self?.onCyclePane?() }

        for view: NSView in [copyButton, moveButton, switchButton, targetArrowView, targetFolderLabel] {
            addSubview(view)
        }
        applyTheme()
        refreshShortcuts()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        applyTheme()
    }

    public func configure(
        targetFolderName: String,
        hasSelection: Bool,
        sourceIsReadOnlyArchive: Bool,
        targetIsReadOnlyArchive: Bool,
        targetIsLocal: Bool
    ) {
        self.targetFolderName = targetFolderName
        self.sourceIsReadOnlyArchive = sourceIsReadOnlyArchive
        self.targetIsReadOnlyArchive = targetIsReadOnlyArchive

        let canCopy: Bool
        if !hasSelection || targetIsReadOnlyArchive {
            canCopy = false
        } else if sourceIsReadOnlyArchive {
            canCopy = targetIsLocal
        } else {
            canCopy = true
        }
        let canMove = hasSelection && !sourceIsReadOnlyArchive && !targetIsReadOnlyArchive

        let focusabilityChanged = copyButton.isEnabled != canCopy || moveButton.isEnabled != canMove
        copyButton.isEnabled = canCopy
        moveButton.isEnabled = canMove
        switchButton.isEnabled = true

        targetArrowView.symbolName = targetIsReadOnlyArchive ? "lock.fill" : "arrow.right"
        targetFolderLabel.stringValue = targetFolderName
        if targetIsReadOnlyArchive {
            targetFolderLabel.toolTip = String(
                format: GotooL10n.text("dualPaneFooter.readOnlyTarget", defaultValue: "Target pane: %@ (read-only archive)"),
                targetFolderName
            )
        } else {
            targetFolderLabel.toolTip = String(
                format: GotooL10n.text("dualPaneFooter.targetTooltip", defaultValue: "Target pane: %@"),
                targetFolderName
            )
        }

        refreshShortcuts()
        needsLayout = true
        needsDisplay = true
        if focusabilityChanged {
            onKeyViewLoopNeedsRebuild?()
        }
    }

    public func refreshShortcuts() {
        let state = AppState.shared
        let copyKey = state.binding(for: .copyToOtherPane).displayString
        let moveKey = state.binding(for: .moveToOtherPane).displayString
        let switchKey = state.binding(for: .cyclePane).displayString

        let copyWord =
            sourceIsReadOnlyArchive
            ? GotooL10n.text("dualPaneFooter.extract", defaultValue: "Extract")
            : GotooL10n.text("dualPaneFooter.copy", defaultValue: "Copy")
        let moveWord = GotooL10n.text("dualPaneFooter.move", defaultValue: "Move")
        let switchWord = GotooL10n.text("dualPaneFooter.switchPane", defaultValue: "Switch")

        copyButton.title = copyKey.isEmpty ? copyWord : "\(copyKey) \(copyWord)"
        moveButton.title = moveKey.isEmpty ? moveWord : "\(moveKey) \(moveWord)"
        switchButton.title = switchKey.isEmpty ? switchWord : "\(switchKey) \(switchWord)"

        copyButton.toolTip = GotooTooltipController.tooltipText(
            sourceIsReadOnlyArchive
                ? GotooL10n.text("paneHeader.tooltip.extractToOtherPane", defaultValue: "Extract to Other Pane")
                : GotooL10n.text("paneHeader.tooltip.copyToOtherPane", defaultValue: "Copy to Other Pane"),
            action: .copyToOtherPane
        )
        moveButton.toolTip =
            sourceIsReadOnlyArchive
            ? GotooL10n.text("paneHeader.tooltip.archiveReadOnlyMove", defaultValue: "Archive is read-only and cannot be moved")
            : GotooTooltipController.tooltipText(
                GotooL10n.text("paneHeader.tooltip.moveToOtherPane", defaultValue: "Move to Other Pane"),
                action: .moveToOtherPane
            )
        switchButton.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("shortcuts.action.cyclePane", defaultValue: "Switch Active Pane"),
            action: .cyclePane
        )
        needsLayout = true
        needsDisplay = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        let fontSize: CGFloat = typographyTier == .standard ? 10.5 : 10.0
        let font = DesignTokens.fontMedium(fontSize)
        let symbolSize: CGFloat = typographyTier == .standard ? 10.0 : 9.5

        copyButton.font = font
        copyButton.symbolPointSize = symbolSize
        moveButton.font = font
        moveButton.symbolPointSize = symbolSize
        switchButton.font = font
        switchButton.symbolPointSize = symbolSize

        targetArrowView.pointSize = typographyTier == .standard ? 9.5 : 9.0
        targetArrowView.tintColor = theme.inkTertiary
        targetFolderLabel.font = font
        targetFolderLabel.textColor = theme.inkSecondary

        needsLayout = true
        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let leftPad: CGFloat = 6
        let rightPad: CGFloat = 8
        let gap: CGFloat = 4
        let switchGap: CGFloat = 8
        let arrowW: CGFloat = 12
        let arrowGap: CGFloat = 4

        let copyW = copyButton.preferredWidth()
        let moveW = moveButton.preferredWidth()
        let switchW = switchButton.preferredWidth()

        copyButton.frame = NSRect(x: leftPad, y: 0, width: copyW, height: h)
        moveButton.frame = NSRect(x: copyButton.frame.maxX + gap, y: 0, width: moveW, height: h)

        let minTargetForSwitch: CGFloat = 84
        let neededForSwitch = moveButton.frame.maxX + switchGap + switchW + 8 + arrowW + arrowGap + minTargetForSwitch + rightPad
        let leftMaxX: CGFloat
        if bounds.width >= neededForSwitch {
            switchButton.isHidden = false
            switchButton.frame = NSRect(x: moveButton.frame.maxX + switchGap, y: 0, width: switchW, height: h)
            leftMaxX = switchButton.frame.maxX
        } else {
            switchButton.isHidden = true
            switchButton.frame = .zero
            leftMaxX = moveButton.frame.maxX
        }

        let targetAvailW = bounds.width - rightPad - (leftMaxX + 8) - arrowW - arrowGap
        if targetAvailW >= 24 && !targetFolderName.isEmpty {
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: targetFolderLabel.font ?? DesignTokens.fontMedium(10.5)
            ]
            let naturalW = ceil((targetFolderName as NSString).size(withAttributes: labelAttrs).width) + 4
            let targetW = min(targetAvailW, naturalW)
            let labelX = bounds.width - rightPad - targetW
            targetFolderLabel.isHidden = false
            targetFolderLabel.frame = NSRect(x: labelX, y: 0, width: targetW, height: h)
            targetArrowView.isHidden = false
            targetArrowView.frame = NSRect(x: labelX - arrowGap - arrowW, y: 0, width: arrowW, height: h)
        } else {
            targetArrowView.isHidden = true
            targetArrowView.frame = .zero
            targetFolderLabel.isHidden = true
            targetFolderLabel.frame = .zero
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let strokeW: CGFloat = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let inset = strokeW / 2
        let bgRect = bounds.insetBy(dx: inset, dy: inset)
        let path = NSBezierPath(roundedRect: bgRect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
        theme.surfaceRaised.withAlphaComponent(theme.isDark ? 0.72 : 0.85).setFill()
        path.fill()
        (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).setStroke()
        path.lineWidth = strokeW
        path.stroke()
    }
}

/// 统一工作区多窗格容器（使用 GotooCanvasSplitView 实现 1 / 垂直2 / 水平2 / 三分屏（左一右二 / 左二右一 / 上一下二 / 上二下一） / 四分屏 可拖拽圆角卡片布局 + 最大化）。
@MainActor
public final class WorkspaceGridView: NSView, NSSplitViewDelegate {

    public var paneActionProxy: PaneViewActionProxy?
    public var onLayoutTreeDidRebuild: (() -> Void)?
    public var onCyclePaneFromFooter: (() -> Void)?
    public private(set) var paneViews: [UUID: PaneView] = [:]
    public private(set) var maximizedPaneID: UUID?

    private enum GridSplitMenuAction {
        case step(paneID: UUID, vertical: Bool, delta: CGFloat)
        case ratio(paneID: UUID, vertical: Bool, ratio: CGFloat)
        case balanceAll
        case movePane(paneID: UUID, targetPaneID: UUID?, edge: PaneDropEdge, wrapRoot: Bool)
        case newPaneTab(paneID: UUID)
        case detachToTab(paneID: UUID)
        case detachToNewWindow(paneID: UUID)
        case closePane(paneID: UUID)
    }

    private let dockOverlayView = WorkspaceDockOverlayView(frame: .zero)
    private let dualPaneHintFooter = DualPaneHintFooterView(frame: .zero)
    private var rootSplit: GotooCanvasSplitView?
    private var secondarySplits: [GotooCanvasSplitView] = []
    private var pendingCustomTreeForLayout: PaneSplitNode?
    internal var rootSplitForTesting: GotooCanvasSplitView? { rootSplit }
    internal var dockOverlayViewForTesting: WorkspaceDockOverlayView { dockOverlayView }
    internal var dualPaneHintFooterForTesting: DualPaneHintFooterView { dualPaneHintFooter }
    private var activePaneIDForFooter: UUID?
    private var layoutSignature: String = ""
    private var needsInitialDividerBalance = false
    private var hasSidebar = true
    private var hasPreview = true
    public private(set) var typographyTier: TypographyTier = .standard

    public var disableLiveQuickLookView: Bool = false {
        didSet {
            for pv in paneViews.values {
                pv.disableLiveQuickLookView = disableLiveQuickLookView
            }
        }
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        dualPaneHintFooter.setTypographyTier(tier)
        for pv in paneViews.values {
            pv.setTypographyTier(tier)
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = false
        dualPaneHintFooter.isHidden = true
        dualPaneHintFooter.onCopyToOtherPane = { [weak self] in
            guard let self, let pid = self.activePaneIDForFooter else { return }
            self.paneActionProxy?.onCopyToOtherPane?(pid)
        }
        dualPaneHintFooter.onMoveToOtherPane = { [weak self] in
            guard let self, let pid = self.activePaneIDForFooter else { return }
            self.paneActionProxy?.onMoveToOtherPane?(pid)
        }
        dualPaneHintFooter.onCyclePane = { [weak self] in
            self?.onCyclePaneFromFooter?()
        }
        dualPaneHintFooter.onKeyViewLoopNeedsRebuild = { [weak self] in
            self?.paneActionProxy?.onKeyViewLoopNeedsRebuild?()
        }
        addSubview(dualPaneHintFooter)
        dockOverlayView.frame = bounds
        dockOverlayView.autoresizingMask = [.width, .height]
        addSubview(dockOverlayView)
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

    private var paneGridContentFrame: NSRect {
        let inset = contentInsetFrame
        guard !dualPaneHintFooter.isHidden else { return inset }
        let footerH = DesignTokens.scaledDimension(DualPaneHintFooterView.barHeight)
        let footerGap: CGFloat = 4
        let reserved = footerH + footerGap
        return NSRect(
            x: inset.minX,
            y: inset.minY + reserved,
            width: inset.width,
            height: max(80, inset.height - reserved)
        )
    }

    public override func layout() {
        super.layout()
        let inset = contentInsetFrame
        let gridFrame = paneGridContentFrame
        if !dualPaneHintFooter.isHidden {
            let footerH = DesignTokens.scaledDimension(DualPaneHintFooterView.barHeight)
            dualPaneHintFooter.frame = NSRect(x: inset.minX, y: inset.minY, width: inset.width, height: footerH)
        }
        for sub in subviews {
            if sub === dockOverlayView {
                sub.frame = bounds
            } else if sub === dualPaneHintFooter {
                continue
            } else {
                sub.frame = gridFrame
            }
        }
        if gridFrame.width > 120 && gridFrame.height > 120 {
            if needsInitialDividerBalance {
                needsInitialDividerBalance = false
                balanceSplitDividers()
            } else if let pendingTree = pendingCustomTreeForLayout, let rootSplit {
                pendingCustomTreeForLayout = nil
                applyCustomSplitDividerPositions(node: pendingTree, view: rootSplit)
            }
        }
    }

    public func contentDropBounds() -> NSRect {
        paneGridContentFrame
    }

    public func visiblePaneRectsInGrid() -> [(paneID: UUID, rect: NSRect)] {
        paneViews.compactMap { id, view in
            guard view.superview != nil, !view.isHidden, view.frame.width > 0, view.frame.height > 0 else {
                return nil
            }
            return (paneID: id, rect: view.convert(view.bounds, to: self))
        }
        .sorted { lhs, rhs in
            if abs(lhs.rect.minX - rhs.rect.minX) > 4 {
                return lhs.rect.minX < rhs.rect.minX
            }
            return lhs.rect.maxY > rhs.rect.maxY
        }
    }

    public func updateDockPreview(
        rect: NSRect?,
        edge: PaneDropEdge?,
        isOuterWrap: Bool,
        theme: ResolvedTheme
    ) {
        ensureDockOverlayTopmost()
        dockOverlayView.frame = bounds
        dockOverlayView.setPreview(rect: rect, edge: edge, isOuterWrap: isOuterWrap, theme: theme)
    }

    public func clearDockPreview() {
        dockOverlayView.clearPreview()
    }

    private func ensureDockOverlayTopmost() {
        if dockOverlayView.superview !== self {
            dockOverlayView.frame = bounds
            dockOverlayView.autoresizingMask = [.width, .height]
            addSubview(dockOverlayView)
        } else if subviews.last !== dockOverlayView {
            addSubview(dockOverlayView, positioned: .above, relativeTo: nil)
        }
    }

    public func balanceSplitDividers() {
        if let rootSplit {
            rootSplit.adjustSubviews()
            rootSplit.equalizeDividers()
        }
        for subSplit in secondarySplits {
            subSplit.adjustSubviews()
            subSplit.equalizeDividers()
        }
    }

    private func ancestorSplit(for paneID: UUID, vertical: Bool) -> (split: GotooCanvasSplitView, isLeading: Bool)? {
        guard let paneView = paneViews[paneID] else { return nil }
        var current: NSView? = paneView
        while let view = current, view !== self {
            if let split = view.superview as? GotooCanvasSplitView, split.isVertical == vertical {
                if let idx = split.arrangedSubviews.firstIndex(where: { $0 === view }) {
                    return (split, idx == 0)
                }
            }
            current = view.superview
        }
        return nil
    }

    @discardableResult
    public func stepSplit(for paneID: UUID, vertical: Bool, delta: CGFloat) -> CGFloat? {
        guard let target = ancestorSplit(for: paneID, vertical: vertical) else { return nil }
        let signedDelta = target.isLeading ? delta : -delta
        return target.split.stepDivider(at: 0, delta: signedDelta)
    }

    @discardableResult
    public func setSplitRatio(for paneID: UUID, vertical: Bool, ratio: CGFloat) -> CGFloat? {
        guard let target = ancestorSplit(for: paneID, vertical: vertical) else { return nil }
        let targetRatio = target.isLeading ? ratio : (1.0 - ratio)
        return target.split.setDividerRatio(targetRatio, at: 0)
    }

    public func splitLayoutMenu(for paneID: UUID) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let step: CGFloat = 40
        let hasHorizontalSplit = ancestorSplit(for: paneID, vertical: true) != nil
        let hasVerticalSplit = ancestorSplit(for: paneID, vertical: false) != nil

        if hasHorizontalSplit {
            let widen = NSMenuItem(
                title: GotooL10n.text("workspace.splitMenu.widenPane", defaultValue: "Widen Current Pane (40pt)"),
                action: #selector(handleGridSplitMenuAction(_:)),
                keyEquivalent: ""
            )
            widen.target = self
            widen.representedObject = GridSplitMenuAction.step(paneID: paneID, vertical: true, delta: step)
            widen.toolTip = GotooL10n.text(
                "workspace.splitMenu.widenPane.tooltip",
                defaultValue: "Widen the current pane by 40pt"
            )
            menu.addItem(widen)

            let narrow = NSMenuItem(
                title: GotooL10n.text("workspace.splitMenu.narrowPane", defaultValue: "Narrow Current Pane (40pt)"),
                action: #selector(handleGridSplitMenuAction(_:)),
                keyEquivalent: ""
            )
            narrow.target = self
            narrow.representedObject = GridSplitMenuAction.step(paneID: paneID, vertical: true, delta: -step)
            narrow.toolTip = GotooL10n.text(
                "workspace.splitMenu.narrowPane.tooltip",
                defaultValue: "Narrow the current pane by 40pt"
            )
            menu.addItem(narrow)

            let ratioItems: [(String, CGFloat)] = [
                (GotooL10n.text("workspace.splitMenu.width33", defaultValue: "Set Width to 33%"), 1.0 / 3.0),
                (GotooL10n.text("workspace.splitMenu.width50", defaultValue: "Set Width to 50%"), 0.5),
                (GotooL10n.text("workspace.splitMenu.width67", defaultValue: "Set Width to 67%"), 2.0 / 3.0),
            ]
            for (title, ratio) in ratioItems {
                let item = NSMenuItem(title: title, action: #selector(handleGridSplitMenuAction(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = GridSplitMenuAction.ratio(paneID: paneID, vertical: true, ratio: ratio)
                item.toolTip = title
                menu.addItem(item)
            }
        }

        if hasHorizontalSplit && hasVerticalSplit {
            menu.addItem(.separator())
        }

        if hasVerticalSplit {
            let taller = NSMenuItem(
                title: GotooL10n.text("workspace.splitMenu.tallerPane", defaultValue: "Make Current Pane Taller (40pt)"),
                action: #selector(handleGridSplitMenuAction(_:)),
                keyEquivalent: ""
            )
            taller.target = self
            taller.representedObject = GridSplitMenuAction.step(paneID: paneID, vertical: false, delta: step)
            taller.toolTip = GotooL10n.text(
                "workspace.splitMenu.tallerPane.tooltip",
                defaultValue: "Increase the current pane height by 40pt"
            )
            menu.addItem(taller)

            let shorter = NSMenuItem(
                title: GotooL10n.text("workspace.splitMenu.shorterPane", defaultValue: "Make Current Pane Shorter (40pt)"),
                action: #selector(handleGridSplitMenuAction(_:)),
                keyEquivalent: ""
            )
            shorter.target = self
            shorter.representedObject = GridSplitMenuAction.step(paneID: paneID, vertical: false, delta: -step)
            shorter.toolTip = GotooL10n.text(
                "workspace.splitMenu.shorterPane.tooltip",
                defaultValue: "Decrease the current pane height by 40pt"
            )
            menu.addItem(shorter)

            let ratioItems: [(String, CGFloat)] = [
                (GotooL10n.text("workspace.splitMenu.height33", defaultValue: "Set Height to 33%"), 1.0 / 3.0),
                (GotooL10n.text("workspace.splitMenu.height50", defaultValue: "Set Height to 50%"), 0.5),
                (GotooL10n.text("workspace.splitMenu.height67", defaultValue: "Set Height to 67%"), 2.0 / 3.0),
            ]
            for (title, ratio) in ratioItems {
                let item = NSMenuItem(title: title, action: #selector(handleGridSplitMenuAction(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = GridSplitMenuAction.ratio(paneID: paneID, vertical: false, ratio: ratio)
                item.toolTip = title
                menu.addItem(item)
            }
        }

        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }
        let balance = NSMenuItem(
            title: GotooL10n.text("workspace.splitMenu.balanceAll", defaultValue: "Balance All Panes"),
            action: #selector(handleGridSplitMenuAction(_:)),
            keyEquivalent: ""
        )
        balance.target = self
        balance.representedObject = GridSplitMenuAction.balanceAll
        balance.toolTip = GotooL10n.text(
            "workspace.splitMenu.balanceAll.tooltip",
            defaultValue: "Restore equal split proportions across all panes"
        )
        menu.addItem(balance)

        let newPaneTabItem = NSMenuItem(
            title: GotooL10n.text("paneTab.menu.new", defaultValue: "New Tab in This Pane"),
            action: #selector(handleGridSplitMenuAction(_:)),
            keyEquivalent: ""
        )
        newPaneTabItem.target = self
        newPaneTabItem.applyShortcut(.newPaneTab)
        newPaneTabItem.representedObject = GridSplitMenuAction.newPaneTab(paneID: paneID)
        newPaneTabItem.toolTip = GotooL10n.text(
            "paneTab.menu.new.tooltip",
            defaultValue: "Open an independent tab inside this pane without affecting other panes"
        )
        menu.addItem(newPaneTabItem)

        if paneViews.count > 1 {
            menu.addItem(.separator())

            if maximizedPaneID == nil {
                let moveRootItem = NSMenuItem(
                    title: GotooL10n.text("workspace.splitMenu.movePane", defaultValue: "Move Pane"),
                    action: nil,
                    keyEquivalent: ""
                )
                moveRootItem.toolTip = GotooL10n.text(
                    "workspace.splitMenu.movePane.tooltip",
                    defaultValue: "Move or re-dock this pane in the split layout"
                )
                let moveSubmenu = NSMenu(title: moveRootItem.title)
                moveSubmenu.autoenablesItems = false

                for edge in PaneDropEdge.allCases {
                    let edgeItem = NSMenuItem(
                        title: rootMoveTitle(for: edge),
                        action: #selector(handleGridSplitMenuAction(_:)),
                        keyEquivalent: ""
                    )
                    edgeItem.target = self
                    edgeItem.representedObject = GridSplitMenuAction.movePane(
                        paneID: paneID,
                        targetPaneID: nil,
                        edge: edge,
                        wrapRoot: true
                    )
                    moveSubmenu.addItem(edgeItem)
                }

                let otherPaneIDs = otherVisiblePaneIDs(excluding: paneID)
                if !otherPaneIDs.isEmpty {
                    moveSubmenu.addItem(.separator())
                    for (idx, targetPaneID) in otherPaneIDs.enumerated() {
                        let paneLabel = paneMoveLabel(for: targetPaneID, index: idx)
                        let besideTitle = String(
                            format: GotooL10n.text("workspace.splitMenu.moveBesidePane", defaultValue: "Move Beside %@"),
                            paneLabel
                        )
                        let targetItem = NSMenuItem(title: besideTitle, action: nil, keyEquivalent: "")
                        let targetSubmenu = NSMenu(title: besideTitle)
                        targetSubmenu.autoenablesItems = false
                        for edge in PaneDropEdge.allCases {
                            let relItem = NSMenuItem(
                                title: relativeMoveTitle(for: edge),
                                action: #selector(handleGridSplitMenuAction(_:)),
                                keyEquivalent: ""
                            )
                            relItem.target = self
                            relItem.representedObject = GridSplitMenuAction.movePane(
                                paneID: paneID,
                                targetPaneID: targetPaneID,
                                edge: edge,
                                wrapRoot: false
                            )
                            targetSubmenu.addItem(relItem)
                        }
                        targetItem.submenu = targetSubmenu
                        moveSubmenu.addItem(targetItem)
                    }
                }

                moveRootItem.submenu = moveSubmenu
                menu.addItem(moveRootItem)
            }

            let detachToTab = NSMenuItem(
                title: GotooL10n.text("contextMenu.detachPaneToTab", defaultValue: "Move Pane to New Tab"),
                action: #selector(handleGridSplitMenuAction(_:)),
                keyEquivalent: ""
            )
            detachToTab.target = self
            detachToTab.representedObject = GridSplitMenuAction.detachToTab(paneID: paneID)
            detachToTab.toolTip = GotooL10n.text(
                "workspace.splitMenu.detachToTab.tooltip",
                defaultValue: "Detach this pane into a new tab in the current window"
            )
            menu.addItem(detachToTab)

            let detachToWindow = NSMenuItem(
                title: GotooL10n.text("contextMenu.detachPaneToNewWindow", defaultValue: "Move to New Window"),
                action: #selector(handleGridSplitMenuAction(_:)),
                keyEquivalent: ""
            )
            detachToWindow.target = self
            detachToWindow.representedObject = GridSplitMenuAction.detachToNewWindow(paneID: paneID)
            detachToWindow.toolTip = GotooL10n.text(
                "workspace.splitMenu.detachToWindow.tooltip",
                defaultValue: "Detach this pane into a separate window"
            )
            menu.addItem(detachToWindow)

            let closeItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.closePane", defaultValue: "Close This Pane"),
                action: #selector(handleGridSplitMenuAction(_:)),
                keyEquivalent: ""
            )
            closeItem.target = self
            closeItem.representedObject = GridSplitMenuAction.closePane(paneID: paneID)
            closeItem.applyShortcut(.closeTab)
            closeItem.toolTip = GotooL10n.text(
                "workspace.splitMenu.closePane.tooltip",
                defaultValue: "Close the current split pane"
            )
            menu.addItem(closeItem)
        }

        return menu
    }

    @objc private func handleGridSplitMenuAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? GridSplitMenuAction else { return }
        switch action {
        case .step(let paneID, let vertical, let delta):
            stepSplit(for: paneID, vertical: vertical, delta: delta)
        case .ratio(let paneID, let vertical, let ratio):
            setSplitRatio(for: paneID, vertical: vertical, ratio: ratio)
        case .balanceAll:
            balanceSplitDividers()
        case .movePane(let paneID, let targetPaneID, let edge, let wrapRoot):
            paneActionProxy?.onMovePane?(paneID, targetPaneID, edge, wrapRoot)
        case .newPaneTab(let paneID):
            paneActionProxy?.onNewPaneTab?(paneID)
        case .detachToTab(let paneID):
            paneActionProxy?.onDetachPaneToTab?(paneID)
        case .detachToNewWindow(let paneID):
            paneActionProxy?.onDetachPaneToNewWindow?(paneID)
        case .closePane(let paneID):
            paneActionProxy?.onClosePane?(paneID)
        }
    }

    private func otherVisiblePaneIDs(excluding paneID: UUID) -> [UUID] {
        let spatial = visiblePaneRectsInGrid().map(\.paneID).filter { $0 != paneID }
        if !spatial.isEmpty {
            return spatial
        }
        return paneViews.keys
            .filter { $0 != paneID }
            .sorted { $0.uuidString < $1.uuidString }
    }

    private func paneMoveLabel(for paneID: UUID, index: Int) -> String {
        let displayPath =
            paneViews[paneID]?.header.currentDisplayPath
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let shortName: String
        if displayPath.isEmpty {
            shortName = ""
        } else if displayPath == "/" {
            shortName = "/"
        } else {
            let candidate = URL(fileURLWithPath: displayPath).lastPathComponent
            shortName = candidate.isEmpty ? displayPath : candidate
        }
        if shortName.isEmpty {
            return String(
                format: GotooL10n.text("workspace.splitMenu.paneNumber", defaultValue: "Pane %d"),
                index + 1
            )
        }
        return String(
            format: GotooL10n.text("workspace.splitMenu.paneLabelWithIndex", defaultValue: "Pane %d · %@"),
            index + 1,
            shortName
        )
    }

    private func rootMoveTitle(for edge: PaneDropEdge) -> String {
        switch edge {
        case .left:
            return GotooL10n.text("workspace.splitMenu.moveRoot.left", defaultValue: "Move to Left Edge")
        case .right:
            return GotooL10n.text("workspace.splitMenu.moveRoot.right", defaultValue: "Move to Right Edge")
        case .top:
            return GotooL10n.text("workspace.splitMenu.moveRoot.top", defaultValue: "Move to Top Edge")
        case .bottom:
            return GotooL10n.text("workspace.splitMenu.moveRoot.bottom", defaultValue: "Move to Bottom Edge")
        }
    }

    private func relativeMoveTitle(for edge: PaneDropEdge) -> String {
        switch edge {
        case .left:
            return GotooL10n.text("workspace.splitMenu.moveRelative.left", defaultValue: "Place on Left")
        case .right:
            return GotooL10n.text("workspace.splitMenu.moveRelative.right", defaultValue: "Place on Right")
        case .top:
            return GotooL10n.text("workspace.splitMenu.moveRelative.top", defaultValue: "Place Above")
        case .bottom:
            return GotooL10n.text("workspace.splitMenu.moveRelative.bottom", defaultValue: "Place Below")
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

        let activePanes = tab.visiblePanes
        let isMulti = tab.isMultiPane

        // 创建或复用 PaneView
        let activeIDs = Set(activePanes.map(\.id))
        for (id, view) in paneViews where !activeIDs.contains(id) {
            view.stopWatching()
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

        updateDualPaneFooter(tab: tab)

        let splitTree = tab.effectiveSplitTree
        let sig = "\(splitTree.signature)|\(maximizedPaneID?.uuidString ?? "")"
        if sig != layoutSignature {
            layoutSignature = sig
            rebuildLayoutTree(tab: tab, orderedViews: orderedViews)
            onLayoutTreeDidRebuild?()
        }

        for (pv, pane) in zip(orderedViews, activePanes) {
            pv.configure(
                pane: pane,
                isActive: pane.id == tab.activePaneID,
                showHeader: true,
                isMultiPane: isMulti,
                isMaximized: maximizedPaneID == pane.id,
                syncOn: tab.syncBrowsing
            )
        }
    }

    public func updateDualPaneFooter(tab: WindowTab?) {
        let shouldShow: Bool
        if let tab, tab.isMultiPane, maximizedPaneID == nil {
            let panes = tab.visiblePanes
            let activeID = tab.activePaneID
            if let srcIdx = panes.firstIndex(where: { $0.id == activeID }),
                panes.count >= 2
            {
                let src = panes[srcIdx]
                let dst = panes[(srcIdx + 1) % panes.count]
                activePaneIDForFooter = src.id
                let targetName = Self.resolvedFolderDisplayName(for: dst)
                let targetIsLocal = dst.activeServerID == nil && dst.activeCloudAccountID == nil && dst.currentURL.isFileURL
                dualPaneHintFooter.configure(
                    targetFolderName: targetName,
                    hasSelection: !src.selectedEntries.isEmpty,
                    sourceIsReadOnlyArchive: src.isBrowsingArchive,
                    targetIsReadOnlyArchive: dst.isBrowsingArchive,
                    targetIsLocal: targetIsLocal
                )
                shouldShow = true
            } else {
                activePaneIDForFooter = nil
                shouldShow = false
            }
        } else {
            activePaneIDForFooter = nil
            shouldShow = false
        }

        let visibilityChanged = dualPaneHintFooter.isHidden == shouldShow
        dualPaneHintFooter.isHidden = !shouldShow
        if visibilityChanged {
            needsLayout = true
            paneActionProxy?.onKeyViewLoopNeedsRebuild?()
        }
    }

    private static func resolvedFolderDisplayName(for pane: PaneState) -> String {
        if pane.activeCloudAccountID != nil, let last = pane.cloudBreadcrumbs.last?.name, !last.isEmpty {
            return last
        }
        if pane.activeServerID != nil {
            let remotePath = pane.remotePath ?? "/"
            if remotePath == "/" { return "/" }
            let name = URL(fileURLWithPath: remotePath).lastPathComponent
            return name.isEmpty ? remotePath : name
        }
        if let archiveURL = pane.activeArchiveURL {
            if pane.archiveInternalPath.isEmpty {
                return archiveURL.lastPathComponent
            }
            let inner = URL(fileURLWithPath: pane.archiveInternalPath).lastPathComponent
            return inner.isEmpty ? archiveURL.lastPathComponent : inner
        }
        if pane.currentURL.isFileURL {
            let stdPath = pane.currentURL.standardizedFileURL.path
            if stdPath == "/" { return "/" }
            let name = pane.currentURL.lastPathComponent
            return name.isEmpty ? stdPath : name
        }
        return PanePathDisplayInfo.resolve(for: pane, state: .shared).displayPath
    }

    public func refreshShortcutTooltips() {
        dualPaneHintFooter.refreshShortcuts()
        for pv in paneViews.values {
            pv.refreshShortcutTooltips()
        }
    }

    public func applyTheme(isMultiPane: Bool) {
        dualPaneHintFooter.applyTheme()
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

    private func rebuildLayoutTree(tab: WindowTab, orderedViews: [PaneView]) {
        for pv in paneViews.values {
            pv.removeFromSuperview()
            pv.translatesAutoresizingMaskIntoConstraints = true
        }
        subviews.filter { $0 !== dockOverlayView && $0 !== dualPaneHintFooter }.forEach { $0.removeFromSuperview() }
        rootSplit = nil
        secondarySplits.removeAll()
        pendingCustomTreeForLayout = nil

        let gridFrame = paneGridContentFrame
        if let maxID = maximizedPaneID, let maxView = paneViews[maxID] {
            maxView.frame = gridFrame
            maxView.autoresizingMask = [.width, .height]
            addSubview(maxView, positioned: .below, relativeTo: dualPaneHintFooter)
            ensureDockOverlayTopmost()
            return
        }

        if let customTree = tab.customSplitTree {
            defer { ensureDockOverlayTopmost() }
            rebuildCustomSplitTree(node: customTree, gridFrame: gridFrame)
            return
        }

        defer { ensureDockOverlayTopmost() }
        let layout = tab.layout

        switch layout {
        case .single:
            needsInitialDividerBalance = false
            if let first = orderedViews.first {
                first.frame = gridFrame
                first.autoresizingMask = [.width, .height]
                addSubview(first, positioned: .below, relativeTo: dualPaneHintFooter)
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
            addSubview(split, positioned: .below, relativeTo: dualPaneHintFooter)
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
            addSubview(split, positioned: .below, relativeTo: dualPaneHintFooter)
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
            addSubview(outer, positioned: .below, relativeTo: dualPaneHintFooter)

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
            addSubview(outer, positioned: .below, relativeTo: dualPaneHintFooter)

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
            addSubview(outer, positioned: .below, relativeTo: dualPaneHintFooter)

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
            addSubview(outer, positioned: .below, relativeTo: dualPaneHintFooter)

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
            addSubview(outer, positioned: .below, relativeTo: dualPaneHintFooter)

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

    private func rebuildCustomSplitTree(node: PaneSplitNode, gridFrame: NSRect) {
        let targetFrame = NSRect(
            x: gridFrame.minX,
            y: gridFrame.minY,
            width: max(320, gridFrame.width),
            height: max(200, gridFrame.height)
        )
        guard let rootView = buildCustomSplitView(node: node, inSize: targetFrame.size) else {
            return
        }
        rootView.frame = gridFrame
        rootView.autoresizingMask = [.width, .height]
        addSubview(rootView, positioned: .below, relativeTo: dualPaneHintFooter)

        if let split = rootView as? GotooCanvasSplitView {
            rootSplit = split
            secondarySplits.removeAll { $0 === split }
            needsInitialDividerBalance = false
            pendingCustomTreeForLayout = node
            applyCustomSplitDividerPositions(node: node, view: split)
        } else {
            rootSplit = nil
            needsInitialDividerBalance = false
        }
    }

    private func buildCustomSplitView(node: PaneSplitNode, inSize size: NSSize) -> NSView? {
        switch node {
        case .leaf(let paneID):
            guard let pv = paneViews[paneID] else { return nil }
            pv.frame = NSRect(origin: .zero, size: size)
            return pv

        case .split(let axis, let ratio, let first, let second):
            let isVerticalDivider = (axis == .horizontal)
            let split = makeSplitView(vertical: isVerticalDivider)
            split.frame = NSRect(origin: .zero, size: size)
            let clamped = CGFloat(PaneSplitNode.clampedRatio(ratio))

            let firstSize: NSSize
            let secondSize: NSSize
            let dividerPos: CGFloat
            if isVerticalDivider {
                let usableW = max(160, size.width - split.dividerThickness)
                let w1 = floor(usableW * clamped)
                let w2 = max(80, usableW - w1)
                firstSize = NSSize(width: w1, height: size.height)
                secondSize = NSSize(width: w2, height: size.height)
                dividerPos = w1
            } else {
                let usableH = max(120, size.height - split.dividerThickness)
                let h1 = floor(usableH * clamped)
                let h2 = max(60, usableH - h1)
                firstSize = NSSize(width: size.width, height: h1)
                secondSize = NSSize(width: size.width, height: h2)
                dividerPos = h1
            }

            let firstView = buildCustomSplitView(node: first, inSize: firstSize)
            let secondView = buildCustomSplitView(node: second, inSize: secondSize)
            if let firstView, let secondView {
                split.addArrangedSubview(firstView)
                split.addArrangedSubview(secondView)
                secondarySplits.append(split)
                split.adjustSubviews()
                split.setPosition(dividerPos, ofDividerAt: 0)
                return split
            }
            return firstView ?? secondView
        }
    }

    private func applyCustomSplitDividerPositions(node: PaneSplitNode, view: NSView) {
        guard case .split(let axis, let ratio, let first, let second) = node,
            let split = view as? GotooCanvasSplitView,
            split.arrangedSubviews.count >= 2
        else {
            return
        }
        split.adjustSubviews()
        let isVerticalDivider = (axis == .horizontal)
        let span = isVerticalDivider ? split.bounds.width : split.bounds.height
        let usable = max(1, span - split.dividerThickness)
        let pos = floor(usable * CGFloat(PaneSplitNode.clampedRatio(ratio)))
        split.setPosition(pos, ofDividerAt: 0)

        applyCustomSplitDividerPositions(node: first, view: split.arrangedSubviews[0])
        applyCustomSplitDividerPositions(node: second, view: split.arrangedSubviews[1])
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
        pv.disableLiveQuickLookView = disableLiveQuickLookView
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
        pv.onInspectEntry = { [weak self] pid, entry in self?.paneActionProxy?.onInspectEntry?(pid, entry) }
        pv.onQuickActionsBarRequested = { [weak self] pid, rect in self?.paneActionProxy?.onQuickActionsBarRequested?(pid, rect) }
        pv.onCopyToOtherPane = { [weak self] pid in self?.paneActionProxy?.onCopyToOtherPane?(pid) }
        pv.onMoveToOtherPane = { [weak self] pid in self?.paneActionProxy?.onMoveToOtherPane?(pid) }
        pv.onToggleMaximize = { [weak self] pid in self?.paneActionProxy?.onToggleMaximize?(pid) }
        pv.onClosePane = { [weak self] pid in self?.paneActionProxy?.onClosePane?(pid) }
        pv.onRequestSplitLayoutMenu = { [weak self] pid in self?.splitLayoutMenu(for: pid) }
        pv.onDirectoryChangedExternally = { [weak self] pid in self?.paneActionProxy?.onDirectoryChangedExternally?(pid) }
        pv.onOrganizeFolder = { [weak self] pid in self?.paneActionProxy?.onOrganizeFolder?(pid) }
        pv.onDedupeFolder = { [weak self] pid in self?.paneActionProxy?.onDedupeFolder?(pid) }
        pv.onStashEntries = { [weak self] ents in self?.paneActionProxy?.onStashEntries?(ents) }
        pv.onMaterializeCluster = { [weak self] pid, cl, dir in self?.paneActionProxy?.onMaterializeCluster?(pid, cl, dir) }
        pv.onRequestSpatialRelations = { [weak self] pid, entry, dir in self?.paneActionProxy?.onRequestSpatialRelations?(pid, entry, dir) }
        pv.onNavigateToSidebar = { [weak self] pid in self?.paneActionProxy?.onNavigateToSidebar?(pid) ?? false }
        pv.onRetryLoad = { [weak self] pid in self?.paneActionProxy?.onRetryLoad?(pid) }
        pv.onOpenSystemSettings = { [weak self] in
            if let handler = self?.paneActionProxy?.onOpenSystemSettings {
                handler()
            } else {
                FileService.openFullDiskAccessSettings()
            }
        }
        pv.onSearchFilterQueryChanged = { [weak self] pid, q in self?.paneActionProxy?.onSearchFilterQueryChanged?(pid, q) }
        pv.onSearchFilterScopeChanged = { [weak self] pid, scope in self?.paneActionProxy?.onSearchFilterScopeChanged?(pid, scope) }
        pv.onSearchFilterMatchContentChanged = { [weak self] pid, matchContent in
            self?.paneActionProxy?.onSearchFilterMatchContentChanged?(pid, matchContent)
        }
        pv.onSaveSmartFolderRequested = { [weak self] pid in self?.paneActionProxy?.onSaveSmartFolderRequested?(pid) }
        pv.onEditSearchCriteriaRequested = { [weak self] pid in self?.paneActionProxy?.onEditSearchCriteriaRequested?(pid) }
        pv.onDownloadsGroupBySelected = { [weak self] pid, groupBy in
            self?.paneActionProxy?.onDownloadsGroupBySelected?(pid, groupBy)
        }
        pv.onDownloadsTidyRequested = { [weak self] pid in
            self?.paneActionProxy?.onDownloadsTidyRequested?(pid)
        }
        pv.onDownloadsTidyBarDismissed = { [weak self] pid in
            self?.paneActionProxy?.onDownloadsTidyBarDismissed?(pid)
        }
        pv.onExitFlatViewRequested = { [weak self] pid in
            self?.paneActionProxy?.onExitFlatViewRequested?(pid)
        }
        pv.onRetryRemoteLoad = { [weak self] pid in self?.paneActionProxy?.onRetryRemoteLoad?(pid) }
        pv.onReconnectRemote = { [weak self] pid in self?.paneActionProxy?.onReconnectRemote?(pid) }
        pv.onLoadStateAction = { [weak self] pid, action in self?.paneActionProxy?.onLoadStateAction?(pid, action) }
        pv.onOpenHubItem = { [weak self] pid, item in self?.paneActionProxy?.onOpenHubItem?(pid, item) }
        pv.onSelectHubItem = { [weak self] pid, item in self?.paneActionProxy?.onSelectHubItem?(pid, item) }
        pv.onDropURLsToHub = { [weak self] hubID, urls in self?.paneActionProxy?.onDropURLsToHub?(hubID, urls) }
        pv.onRemoveHubItem = { [weak self] hubID, itemID in self?.paneActionProxy?.onRemoveHubItem?(hubID, itemID) }
        pv.onToggleHubItemStar = { [weak self] hubID, itemID in self?.paneActionProxy?.onToggleHubItemStar?(hubID, itemID) }
        pv.onLocateHubItem = { [weak self] hubID, itemID in self?.paneActionProxy?.onLocateHubItem?(hubID, itemID) }
        pv.onSetHubItemPinnedSlot = { [weak self] hubID, itemID, slot in self?.paneActionProxy?.onSetHubItemPinnedSlot?(hubID, itemID, slot) }
        pv.onPinHubItemToNextSlot = { [weak self] hubID, itemID in self?.paneActionProxy?.onPinHubItemToNextSlot?(hubID, itemID) }
        pv.onRevealHubActivityItem = { [weak self] pid, item in self?.paneActionProxy?.onRevealHubActivityItem?(pid, item) }
        pv.onAddItemsToHub = { [weak self] hubID in self?.paneActionProxy?.onAddItemsToHub?(hubID) }
        pv.onPasteLinkToHub = { [weak self] hubID in self?.paneActionProxy?.onPasteLinkToHub?(hubID) }
        pv.onPerformHubItemAction = { [weak self] pid, item, action in
            self?.paneActionProxy?.onPerformHubItemAction?(pid, item, action)
        }
        pv.onHomeQuickLookEntry = { [weak self] pid, entry in self?.paneActionProxy?.onHomeQuickLookEntry?(pid, entry) }
        pv.onHomeTrashEntry = { [weak self] pid, entry in self?.paneActionProxy?.onHomeTrashEntry?(pid, entry) }
        pv.onHomePerformSearch = { [weak self] pid, query in self?.paneActionProxy?.onHomePerformSearch?(pid, query) }
        pv.onOpenSmartClean = { [weak self] in self?.paneActionProxy?.onOpenSmartClean?() }
        pv.onAboutMacRefreshRequested = { [weak self] pid in self?.paneActionProxy?.onAboutMacRefreshRequested?(pid) }
        pv.onAboutMacCopiedText = { [weak self] text in self?.paneActionProxy?.onAboutMacCopiedText?(text) }
        pv.onAboutMacCopiedPicture = { [weak self] data in self?.paneActionProxy?.onAboutMacCopiedPicture?(data) }
        pv.onAboutMacSavedPNG = { [weak self] url in self?.paneActionProxy?.onAboutMacSavedPNG?(url) }
        pv.onAboutMacSavePNGFailed = { [weak self] message in self?.paneActionProxy?.onAboutMacSavePNGFailed?(message) }
        pv.onAboutMacLayoutModeChanged = { [weak self] mode in self?.paneActionProxy?.onAboutMacLayoutModeChanged?(mode) }
        pv.onHomeCustomizationChanged = { [weak self] pid, settings in
            self?.paneActionProxy?.onHomeCustomizationChanged?(pid, settings)
        }
        pv.onHomeCustomBackgroundSampleChanged = { [weak self] pid, sample in
            self?.paneActionProxy?.onHomeCustomBackgroundSampleChanged?(pid, sample)
        }
        pv.onEmptyStateAction = { [weak self] pid, action in self?.paneActionProxy?.onEmptyStateAction?(pid, action) }
        pv.onBeginPaneDrag = { [weak self] pid, winPt, screenPt in
            self?.paneActionProxy?.onBeginPaneDrag?(pid, winPt, screenPt)
        }
        pv.onUpdatePaneDrag = { [weak self] screenPt in
            self?.paneActionProxy?.onUpdatePaneDrag?(screenPt)
        }
        pv.onEndPaneDrag = { [weak self] screenPt in
            self?.paneActionProxy?.onEndPaneDrag?(screenPt)
        }
        pv.onCancelPaneDrag = { [weak self] in
            self?.paneActionProxy?.onCancelPaneDrag?()
        }
        pv.onKeyViewLoopNeedsRebuild = { [weak self] in
            if let handler = self?.paneActionProxy?.onKeyViewLoopNeedsRebuild {
                handler()
            } else {
                self?.onLayoutTreeDidRebuild?()
            }
        }
        pv.onSearchFilterMenuDidClose = { [weak self] pid in
            self?.paneActionProxy?.onSearchFilterMenuDidClose?(pid)
        }
        pv.onNewPaneTab = { [weak self] pid in self?.paneActionProxy?.onNewPaneTab?(pid) }
        pv.onSelectPaneTab = { [weak self] pid, tid in self?.paneActionProxy?.onSelectPaneTab?(pid, tid) }
        pv.onClosePaneTab = { [weak self] pid, tid in self?.paneActionProxy?.onClosePaneTab?(pid, tid) }
        pv.onCloseOtherPaneTabs = { [weak self] pid, tid in self?.paneActionProxy?.onCloseOtherPaneTabs?(pid, tid) }
        pv.onClosePaneTabsToRight = { [weak self] pid, tid in self?.paneActionProxy?.onClosePaneTabsToRight?(pid, tid) }
        pv.onDuplicatePaneTab = { [weak self] pid, tid in self?.paneActionProxy?.onDuplicatePaneTab?(pid, tid) }
        pv.onTogglePinPaneTab = { [weak self] pid, tid in self?.paneActionProxy?.onTogglePinPaneTab?(pid, tid) }
        pv.onToggleLockPaneTab = { [weak self] pid, tid in self?.paneActionProxy?.onToggleLockPaneTab?(pid, tid) }
        pv.onDetachPaneTabToNewWindow = { [weak self] pid, tid in self?.paneActionProxy?.onDetachPaneTabToNewWindow?(pid, tid) }
        pv.onMovePaneTab = { [weak self] pid, from, to in self?.paneActionProxy?.onMovePaneTab?(pid, from, to) }
        pv.onRenamePaneTab = { [weak self] pid, tid, title in self?.paneActionProxy?.onRenamePaneTab?(pid, tid, title) }
        pv.onRequestRenamePaneTab = { [weak self] pid, tid in self?.paneActionProxy?.onRequestRenamePaneTab?(pid, tid) }
        pv.onSetPaneTabTint = { [weak self] pid, tid, tint in self?.paneActionProxy?.onSetPaneTabTint?(pid, tid, tint) }
        pv.onBeginPaneTabDrag = { [weak self] pid, tid, idx, rectInWin, winPt, screenPt in
            self?.paneActionProxy?.onBeginPaneTabDrag?(pid, tid, idx, rectInWin, winPt, screenPt)
        }
        pv.onUpdatePaneTabDrag = { [weak self] screenPt in
            self?.paneActionProxy?.onUpdatePaneTabDrag?(screenPt)
        }
        pv.onEndPaneTabDrag = { [weak self] screenPt in
            self?.paneActionProxy?.onEndPaneTabDrag?(screenPt)
        }
        pv.setTypographyTier(typographyTier)
        return pv
    }

    public func stopAllWatchers() {
        for pv in paneViews.values {
            pv.stopWatching()
        }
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
    public var onInspectEntry: ((UUID, FileEntry) -> Void)?
    public var onQuickActionsBarRequested: ((UUID, NSRect) -> Void)?
    public var onCopyToOtherPane: ((UUID) -> Void)?
    public var onMoveToOtherPane: ((UUID) -> Void)?
    public var onToggleMaximize: ((UUID) -> Void)?
    public var onMovePane: ((UUID, UUID?, PaneDropEdge, Bool) -> Void)?
    public var onDetachPaneToTab: ((UUID) -> Void)?
    public var onDetachPaneToNewWindow: ((UUID) -> Void)?
    public var onClosePane: ((UUID) -> Void)?
    public var onDirectoryChangedExternally: ((UUID) -> Void)?
    public var onOrganizeFolder: ((UUID) -> Void)?
    public var onDedupeFolder: ((UUID) -> Void)?
    public var onStashEntries: (([FileEntry]) -> Void)?
    public var onMaterializeCluster: ((UUID, SemanticCluster, URL) -> Void)?
    public var onRequestSpatialRelations: ((UUID, FileEntry, URL) -> Void)?
    public var onNavigateToSidebar: ((UUID) -> Bool)?
    public var onRetryLoad: ((UUID) -> Void)?
    public var onOpenSystemSettings: (() -> Void)?
    public var onSearchFilterQueryChanged: ((UUID, String) -> Void)?
    public var onSearchFilterScopeChanged: ((UUID, SearchScope) -> Void)?
    public var onSearchFilterMatchContentChanged: ((UUID, Bool) -> Void)?
    public var onSearchFilterMenuDidClose: ((UUID) -> Void)?
    public var onSaveSmartFolderRequested: ((UUID) -> Void)?
    public var onEditSearchCriteriaRequested: ((UUID) -> Void)?
    public var onDownloadsGroupBySelected: ((UUID, GroupByKey) -> Void)?
    public var onDownloadsTidyRequested: ((UUID) -> Void)?
    public var onDownloadsTidyBarDismissed: ((UUID) -> Void)?
    public var onExitFlatViewRequested: ((UUID) -> Void)?
    public var onRetryRemoteLoad: ((UUID) -> Void)?
    public var onReconnectRemote: ((UUID) -> Void)?
    public var onLoadStateAction: ((UUID, PaneLoadAction) -> Void)?
    public var onHomeQuickLookEntry: ((UUID, FileEntry) -> Void)?
    public var onHomeTrashEntry: ((UUID, FileEntry) -> Void)?
    public var onHomePerformSearch: ((UUID, String) -> Void)?
    public var onOpenSmartClean: (() -> Void)?
    public var onAboutMacRefreshRequested: ((UUID) -> Void)?
    public var onAboutMacCopiedText: ((String) -> Void)?
    public var onAboutMacCopiedPicture: ((Data) -> Void)?
    public var onAboutMacSavedPNG: ((URL) -> Void)?
    public var onAboutMacSavePNGFailed: ((String) -> Void)?
    public var onAboutMacLayoutModeChanged: ((AboutMacLayoutMode) -> Void)?
    public var onHomeCustomizationChanged: ((UUID, HomeCustomizationSettings) -> Void)?
    public var onHomeCustomBackgroundSampleChanged: ((UUID, HomeBackdropColorSample?) -> Void)?
    public var onEmptyStateAction: ((UUID, PaneEmptyAction) -> Void)?
    public var onBeginPaneDrag: ((UUID, NSPoint, NSPoint) -> Void)?
    public var onUpdatePaneDrag: ((NSPoint) -> Void)?
    public var onEndPaneDrag: ((NSPoint) -> Void)?
    public var onCancelPaneDrag: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?
    public var onNewPaneTab: ((UUID) -> Void)?
    public var onSelectPaneTab: ((UUID, UUID) -> Void)?
    public var onClosePaneTab: ((UUID, UUID) -> Void)?
    public var onCloseOtherPaneTabs: ((UUID, UUID) -> Void)?
    public var onClosePaneTabsToRight: ((UUID, UUID) -> Void)?
    public var onDuplicatePaneTab: ((UUID, UUID) -> Void)?
    public var onTogglePinPaneTab: ((UUID, UUID) -> Void)?
    public var onToggleLockPaneTab: ((UUID, UUID) -> Void)?
    public var onDetachPaneTabToNewWindow: ((UUID, UUID) -> Void)?
    public var onMovePaneTab: ((UUID, Int, Int) -> Void)?
    public var onRenamePaneTab: ((UUID, UUID, String?) -> Void)?
    public var onRequestRenamePaneTab: ((UUID, UUID) -> Void)?
    public var onSetPaneTabTint: ((UUID, UUID, TabTintColor?) -> Void)?
    public var onBeginPaneTabDrag: ((UUID, UUID, Int, NSRect, NSPoint, NSPoint) -> Void)?
    public var onUpdatePaneTabDrag: ((NSPoint) -> Void)?
    public var onEndPaneTabDrag: ((NSPoint) -> Void)?
    public var onOpenHubItem: ((UUID, ProjectHubItem) -> Void)?
    public var onSelectHubItem: ((UUID, ProjectHubItem?) -> Void)?
    public var onDropURLsToHub: ((UUID, [URL]) -> Void)?
    public var onRemoveHubItem: ((UUID, UUID) -> Void)?
    public var onToggleHubItemStar: ((UUID, UUID) -> Void)?
    public var onLocateHubItem: ((UUID, UUID) -> Void)?
    public var onSetHubItemPinnedSlot: ((UUID, UUID, Int?) -> Void)?
    public var onPinHubItemToNextSlot: ((UUID, UUID) -> Void)?
    public var onRevealHubActivityItem: ((UUID, ProjectHubActivityItem) -> Void)?
    public var onAddItemsToHub: ((UUID) -> Void)?
    public var onPasteLinkToHub: ((UUID) -> Void)?
    public var onPerformHubItemAction: ((UUID, ProjectHubItem, ProjectHubItemAction) -> Void)?

    public init() {}
}
