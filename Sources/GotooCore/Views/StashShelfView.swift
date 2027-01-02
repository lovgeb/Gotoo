import AppKit

/// 底部暂存架（Stash Shelf）：
/// - 精简为「智能归类 / 放入此处 / 更多」3 枚主按钮 + 中央堆叠文件摘要，释放横向空间；
/// - 文件列表、智能归类、「放入此处」与「更多」均支持鼠标悬停智能（上/下）弹出交互面板；
/// - 支持 5 秒自动隐藏倒计时（鼠标悬停在暂存条或任一悬浮面板内均保持暂停，任意交互取消并固定展示）。
@MainActor
public final class StashShelfView: NSView, TextScaleResponsive {

    public enum AutoHideCountdownState: Equatable, Sendable {
        case inactive
        case running(remaining: TimeInterval, total: TimeInterval)
        case paused(remaining: TimeInterval, total: TimeInterval)
    }

    public var onCopyHere: (() -> Void)?
    public var onMoveHere: (() -> Void)?
    public var onCompress: (() -> Void)?
    public var onBatchRename: (() -> Void)?
    public var onCalculateHash: (() -> Void)?
    public var onShare: ((NSView) -> Void)?
    public var onPasteClipboard: (() -> Void)?
    public var onClear: (() -> Void)?
    public var onRemoveItem: ((String) -> Void)?
    public var onDropURLs: (([URL]) -> Void)?
    public var onToggleAutoStash: ((Bool) -> Void)?
    public var onSmartClassify: ((NSView) -> Void)?
    public var onOpenStackPopover: ((NSView) -> Void)?
    public var onOpenPreferencesForStash: (() -> Void)?
    public var onBuildFilesHoverController: (() -> NSViewController?)?
    public var onRequestSmartClassifyHover: ((NSView, Bool, @escaping @MainActor (NSViewController) -> Void) -> Void)?
    public var onAutoHideTriggered: (() -> Void)?
    public var onUserInteraction: (() -> Void)?

    public private(set) var isAutoStashEnabled: Bool = false
    public private(set) var countdownState: AutoHideCountdownState = .inactive
    public let hoverCoordinator = StashHoverCoordinator()
    internal var announcementService: AccessibilityAnnouncementService = .shared

    private let cardContainer = BackgroundView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("stash.shelf.title", defaultValue: "Stash"),
        font: DesignTokens.fontSection(11)
    )
    private let autoStashIndicator = StashAutoIndicatorView(frame: .zero)
    private let countdownBadge = StashCountdownBadgeView(frame: .zero)
    private let stackSummaryView = StashStackSummaryView(frame: .zero)
    private let emptyHint = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text(
            "stash.shelf.emptyHint",
            defaultValue: "Drag files here or right-click “Add to Stash” to organize across folders"
        ),
        font: DesignTokens.fontSmall(11)
    )

    private let smartClassifyBtn = GotooPillButton(
        title: GotooL10n.text("stash.shelf.smartClassify", defaultValue: "Smart Classify"),
        symbol: "wand.and.stars",
        style: .neutral,
        isToggleable: true
    )
    private let putHereBtn = GotooPillButton(
        title: GotooL10n.text("stash.shelf.putHere", defaultValue: "Put Here"),
        symbol: "tray.and.arrow.up",
        style: .neutral,
        isToggleable: true
    )
    private let moreBtn = GotooPillButton(
        title: GotooL10n.text("stash.shelf.more", defaultValue: "More"),
        symbol: "ellipsis.circle",
        style: .neutral,
        isToggleable: true
    )

    private var items: [StashItem] = []
    private var isDropHighlighted = false
    private var isMouseInsideShelf = false
    private var lastReconciledTrigger: StashHoverTrigger?
    nonisolated(unsafe) private var countdownTask: Task<Void, Never>?
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        applyTypographyFonts()
        needsLayout = true
    }

    private func applyTypographyFonts() {
        let scale = DesignTokens.typography(for: typographyTier)
        let titleFont = DesignTokens.fontSection(typographyTier == .standard ? 11.0 : scale.sectionSize)
        titleLabel.font = titleFont
        emptyHint.font = scale.metaFont
        let btnFont = DesignTokens.fontMedium(scale.metaSize)
        for btn in [smartClassifyBtn, putHereBtn, moreBtn] {
            btn.font = btnFont
            btn.needsDisplay = true
        }
        titleLabel.needsDisplay = true
        emptyHint.needsDisplay = true
    }

    public func applyTextScale() {
        applyTypographyFonts()
        autoStashIndicator.needsDisplay = true
        countdownBadge.needsDisplay = true
        stackSummaryView.needsDisplay = true
        needsLayout = true
        if !isHidden && bounds.width > 0 {
            layout()
        }
        hoverCoordinator.applyTextScale()
        needsDisplay = true
    }

    public var stackSummaryTitleForTesting: String { stackSummaryView.summaryTitleForTesting }
    public var countdownBadgeViewForTesting: NSView { countdownBadge }
    internal var stackSummaryViewForTesting: StashStackSummaryView { stackSummaryView }
    public var autoStashIndicatorViewForTesting: NSView { autoStashIndicator }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var emptyHintLabelForTesting: NSTextField { emptyHint }
    internal var smartClassifyButtonForTesting: GotooPillButton { smartClassifyBtn }
    internal var putHereButtonForTesting: GotooPillButton { putHereBtn }
    internal var moreButtonForTesting: GotooPillButton { moreBtn }
    public var activeHoverTriggerForTesting: StashHoverTrigger? { hoverCoordinator.activeTrigger }
    public var visibleActionButtonTitlesForTesting: [String] {
        [smartClassifyBtn, putHereBtn, moreBtn].filter { !$0.isHidden }.map(\.title)
    }
    public var putHereMenuItemsForTesting: [StashMenuActionItem] {
        buildPutHereMenuSections().flatMap(\.items)
    }
    public var moreMenuItemsForTesting: [StashMenuActionItem] {
        buildMoreMenuSections().flatMap(\.items)
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    deinit {
        countdownTask?.cancel()
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = false
        registerForDraggedTypes([.fileURL])

        cardContainer.cornerRadius = DesignTokens.paneCornerRadius
        cardContainer.borderWidth = 0.75
        addSubview(cardContainer)

        titleLabel.font = DesignTokens.fontSection(11)
        emptyHint.font = DesignTokens.fontSmall(11)

        autoStashIndicator.isHidden = true
        countdownBadge.isHidden = true
        countdownBadge.toolTip = GotooL10n.text(
            "stash.shelf.countdown.tooltip",
            defaultValue: "Hover over the stash shelf to pause auto-hide; any action pins it open"
        )

        stackSummaryView.isHidden = true
        stackSummaryView.onHoverChanged = { [weak self] hovered in
            guard let self, !self.items.isEmpty else { return }
            self.hoverCoordinator.handleTriggerHoverChanged(
                trigger: .files,
                anchor: self.stackSummaryView,
                alignment: .leading,
                isHovered: hovered
            ) { [weak self] in
                self?.makeFilesHoverController()
            }
        }
        stackSummaryView.onClick = { [weak self] anchor in
            guard let self else { return }
            self.recordUserAction()
            if self.onBuildFilesHoverController != nil {
                self.hoverCoordinator.handleTriggerClicked(
                    trigger: .files,
                    anchor: anchor,
                    alignment: .leading
                ) { [weak self] in
                    self?.makeFilesHoverController()
                }
            } else {
                self.onOpenStackPopover?(anchor)
            }
        }
        stackSummaryView.onDragStarted = { [weak self] in
            self?.recordUserAction()
            self?.dismissAllHoverPanels()
        }

        for btn in [smartClassifyBtn, putHereBtn, moreBtn] {
            btn.font = DesignTokens.fontMedium(11)
            btn.cornerRadius = DesignTokens.radiusControl
            btn.horizontalPadding = 7
            btn.verticalPadding = 3
            btn.symbolPointSize = 10.5
            btn.suppressesHoverTooltip = true
            btn.tracksHoverWhenInactive = true
            btn.target = self
        }

        let smartClassifyLabel = GotooL10n.text("stash.shelf.smartClassify", defaultValue: "Smart Organize")
        smartClassifyBtn.toolTip = smartClassifyLabel
        smartClassifyBtn.setAccessibilityLabel(smartClassifyLabel)

        let putHereLabel = GotooL10n.text("stash.shelf.putHere", defaultValue: "Put Here")
        putHereBtn.toolTip = putHereLabel
        putHereBtn.setAccessibilityLabel(putHereLabel)

        let moreLabel = GotooL10n.text("stash.shelf.more", defaultValue: "More")
        moreBtn.toolTip = moreLabel
        moreBtn.setAccessibilityLabel(moreLabel)

        stackSummaryView.onFocusChanged = makeFocusObserver(for: stackSummaryView)
        smartClassifyBtn.onFocusChanged = makeFocusObserver(for: smartClassifyBtn)
        putHereBtn.onFocusChanged = makeFocusObserver(for: putHereBtn)
        moreBtn.onFocusChanged = makeFocusObserver(for: moreBtn)

        smartClassifyBtn.action = #selector(actSmartClassify)
        smartClassifyBtn.onHoverChanged = { [weak self] hovered in
            guard let self else { return }
            if hovered && self.items.isEmpty { return }
            self.hoverCoordinator.handleTriggerHoverChanged(
                trigger: .smartClassify,
                anchor: self.smartClassifyBtn,
                alignment: .trailing,
                isHovered: hovered
            ) { [weak self] in
                self?.makeSmartClassifyHoverController(pinned: false)
            }
        }

        putHereBtn.action = #selector(actPutHereClicked)
        putHereBtn.onHoverChanged = { [weak self] hovered in
            guard let self else { return }
            if hovered && self.items.isEmpty { return }
            self.hoverCoordinator.handleTriggerHoverChanged(
                trigger: .putHere,
                anchor: self.putHereBtn,
                alignment: .trailing,
                isHovered: hovered
            ) { [weak self] in
                self?.makePutHereMenuController()
            }
        }

        moreBtn.action = #selector(actMoreClicked)
        moreBtn.onHoverChanged = { [weak self] hovered in
            guard let self else { return }
            self.hoverCoordinator.handleTriggerHoverChanged(
                trigger: .more,
                anchor: self.moreBtn,
                alignment: .trailing,
                isHovered: hovered
            ) { [weak self] in
                self?.makeMoreMenuController()
            }
        }

        hoverCoordinator.registerTriggerView(stackSummaryView)
        hoverCoordinator.registerTriggerView(smartClassifyBtn)
        hoverCoordinator.registerTriggerView(putHereBtn)
        hoverCoordinator.registerTriggerView(moreBtn)
        hoverCoordinator.onActiveTriggerChanged = { [weak self] active in
            guard let self else { return }
            self.stackSummaryView.isHoverMenuOpen = (active == .files)
            self.smartClassifyBtn.isToggledOn = (active == .smartClassify)
            self.putHereBtn.isToggledOn = (active == .putHere)
            self.moreBtn.isToggledOn = (active == .more)
            if active != nil {
                self.pauseCountdownIfRunning()
            } else if !self.isMouseInsideShelf
                && !self.isPointerCurrentlyInsideShelf()
                && !self.isKeyboardFocusInsideShelf()
            {
                self.resumeCountdownIfPaused()
            }
        }

        for v: NSView in [
            titleLabel, autoStashIndicator, countdownBadge, stackSummaryView, emptyHint,
            smartClassifyBtn, putHereBtn, moreBtn,
        ] {
            cardContainer.addSubview(v)
        }
        applyTheme()
        refreshShortcutTooltips()
        setAutoStashEnabled(AppState.shared.settings.autoStashNewItems)
        setItems([])
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    public override func mouseEntered(with event: NSEvent) {
        isMouseInsideShelf = true
        pauseCountdownIfRunning()
        let pt = convert(event.locationInWindow, from: nil)
        reconcileHoverTrigger(atLocalPoint: pt, immediateForTesting: false)
    }

    public override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        reconcileHoverTrigger(atLocalPoint: pt, immediateForTesting: false)
    }

    public override func mouseExited(with event: NSEvent) {
        isMouseInsideShelf = false
        if let prev = lastReconciledTrigger {
            lastReconciledTrigger = nil
            notifyTriggerHoverChanged(prev, hovered: false, immediateForTesting: false)
        }
        if !hoverCoordinator.isPanelVisible && !isKeyboardFocusInsideShelf() {
            resumeCountdownIfPaused()
        }
    }

    public func refreshHoverTrackingAfterReveal() {
        lastReconciledTrigger = nil
        refreshTriggerTrackingAreas()
        reconcileCurrentPointerIfInsideWindow(immediateForTesting: false)
    }

    public func triggerCenterPointForTesting(_ trigger: StashHoverTrigger) -> NSPoint {
        let target: NSView
        switch trigger {
        case .files: target = stackSummaryView
        case .smartClassify: target = smartClassifyBtn
        case .putHere: target = putHereBtn
        case .more: target = moreBtn
        }
        return convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), from: target)
    }

    public func reconcileHoverAtLocalPointForTesting(_ pt: NSPoint, immediate: Bool = true) {
        reconcileHoverTrigger(atLocalPoint: pt, immediateForTesting: immediate)
    }

    private func refreshTriggerTrackingAreas() {
        updateTrackingAreas()
        stackSummaryView.updateTrackingAreas()
        smartClassifyBtn.updateTrackingAreas()
        putHereBtn.updateTrackingAreas()
        moreBtn.updateTrackingAreas()
    }

    private func reconcileCurrentPointerIfInsideWindow(immediateForTesting: Bool) {
        guard !isHidden, let win = window, win.isVisible else { return }
        let screenPt = NSEvent.mouseLocation
        let winPt = win.convertPoint(fromScreen: screenPt)
        let localPt = convert(winPt, from: nil)
        if bounds.contains(localPt) {
            lastReconciledTrigger = nil
            reconcileHoverTrigger(atLocalPoint: localPt, immediateForTesting: immediateForTesting)
        }
    }

    private func trigger(atLocalPoint pt: NSPoint) -> StashHoverTrigger? {
        guard bounds.contains(pt) else { return nil }
        let cardPt = convert(pt, to: cardContainer)
        if !items.isEmpty && !stackSummaryView.isHidden && stackSummaryView.frame.contains(cardPt) {
            return .files
        }
        if !items.isEmpty && !smartClassifyBtn.isHidden && smartClassifyBtn.isEnabled && smartClassifyBtn.frame.contains(cardPt) {
            return .smartClassify
        }
        if !items.isEmpty && !putHereBtn.isHidden && putHereBtn.isEnabled && putHereBtn.frame.contains(cardPt) {
            return .putHere
        }
        if !moreBtn.isHidden && moreBtn.isEnabled && moreBtn.frame.contains(cardPt) {
            return .more
        }
        return nil
    }

    private func reconcileHoverTrigger(atLocalPoint pt: NSPoint, immediateForTesting: Bool) {
        let nextTrigger = trigger(atLocalPoint: pt)
        guard nextTrigger != lastReconciledTrigger else { return }
        if let prev = lastReconciledTrigger {
            notifyTriggerHoverChanged(prev, hovered: false, immediateForTesting: immediateForTesting)
        }
        lastReconciledTrigger = nextTrigger
        if let next = nextTrigger {
            notifyTriggerHoverChanged(next, hovered: true, immediateForTesting: immediateForTesting)
        }
    }

    private func notifyTriggerHoverChanged(_ trigger: StashHoverTrigger, hovered: Bool, immediateForTesting: Bool) {
        let anchor: NSView
        let alignment: StashHoverHorizontalAlignment
        let provider: @MainActor () -> NSViewController?

        switch trigger {
        case .files:
            if hovered && items.isEmpty { return }
            anchor = stackSummaryView
            alignment = .leading
            provider = { [weak self] in self?.makeFilesHoverController() }
        case .smartClassify:
            if hovered && items.isEmpty { return }
            anchor = smartClassifyBtn
            alignment = .trailing
            provider = { [weak self] in self?.makeSmartClassifyHoverController(pinned: false) }
        case .putHere:
            if hovered && items.isEmpty { return }
            anchor = putHereBtn
            alignment = .trailing
            provider = { [weak self] in self?.makePutHereMenuController() }
        case .more:
            anchor = moreBtn
            alignment = .trailing
            provider = { [weak self] in self?.makeMoreMenuController() }
        }

        hoverCoordinator.handleTriggerHoverChanged(
            trigger: trigger,
            anchor: anchor,
            alignment: alignment,
            isHovered: hovered,
            immediateForTesting: immediateForTesting,
            contentProvider: provider
        )
    }

    // MARK: - 5 秒倒计时控制（悬停暂停 / 任意操作取消）

    public func startAutoHideCountdown(seconds: TimeInterval = 5.0) {
        countdownTask?.cancel()
        countdownTask = nil

        guard seconds > 0 else {
            countdownState = .inactive
            updateCountdownBadgePresentation()
            return
        }

        if isPointerCurrentlyInsideShelf() || hoverCoordinator.isPanelVisible || isKeyboardFocusInsideShelf() {
            isMouseInsideShelf = isPointerCurrentlyInsideShelf()
            countdownState = .paused(remaining: seconds, total: seconds)
            updateCountdownBadgePresentation()
        } else {
            countdownState = .running(remaining: seconds, total: seconds)
            updateCountdownBadgePresentation()
            startCountdownTicker()
        }
    }

    public func pinShelf() {
        recordUserAction()
    }

    private func makeFocusObserver(for control: NSView) -> (Bool) -> Void {
        { [weak self, weak control] focused in
            guard let self else { return }
            if focused {
                self.pauseCountdownIfRunning()
            } else if !self.isMouseInsideShelf
                && !self.isPointerCurrentlyInsideShelf()
                && !self.hoverCoordinator.isPanelVisible
                && !self.isKeyboardFocusInsideShelf(excluding: control)
            {
                self.resumeCountdownIfPaused()
            }
        }
    }

    public func isKeyboardFocusInsideShelf(excluding excludedView: NSView? = nil) -> Bool {
        if let win = window,
            let responderView = win.firstResponder as? NSView,
            responderView !== excludedView,
            responderView === self || responderView.isDescendant(of: self)
        {
            return true
        }
        if hoverCoordinator.isPanelVisible,
            let panel = hoverCoordinator.panelForTesting
        {
            if panel.isKeyWindow || NSApp?.keyWindow === panel {
                return true
            }
            if let responderView = panel.firstResponder as? NSView,
                responderView !== excludedView,
                let contentView = panel.contentView,
                responderView === contentView || responderView.isDescendant(of: contentView)
            {
                return true
            }
        }
        return false
    }

    public func cancelAutoHideCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        guard countdownState != .inactive else { return }
        countdownState = .inactive
        updateCountdownBadgePresentation()
    }

    public func dismissAllHoverPanels() {
        hoverCoordinator.dismiss()
    }

    public func handleHoverChangedForTesting(isHovered: Bool) {
        isMouseInsideShelf = isHovered
        if isHovered {
            pauseCountdownIfRunning()
        } else if !hoverCoordinator.isPanelVisible && !isKeyboardFocusInsideShelf() {
            resumeCountdownIfPaused()
        }
    }

    public func simulateHoverTriggerForTesting(_ trigger: StashHoverTrigger, hovered: Bool, immediate: Bool = true) {
        hoverCoordinator.bypassAppActiveCheckForTesting = true
        notifyTriggerHoverChanged(trigger, hovered: hovered, immediateForTesting: immediate)
    }

    public func advanceCountdownForTesting(by delta: TimeInterval) {
        guard delta > 0 else { return }
        switch countdownState {
        case .running(let remaining, let total):
            let next = remaining - delta
            if next <= 0.001 {
                triggerAutoHideTimeout()
            } else {
                countdownState = .running(remaining: next, total: total)
                updateCountdownBadgePresentation()
            }
        case .paused, .inactive:
            break
        }
    }

    public func triggerSmartClassifyForTesting() {
        actSmartClassify()
    }

    private func isPointerCurrentlyInsideShelf() -> Bool {
        if isMouseInsideShelf { return true }
        guard let win = window, win.isVisible else { return false }
        let screenPoint = NSEvent.mouseLocation
        let winPoint = win.convertPoint(fromScreen: screenPoint)
        let localPoint = convert(winPoint, from: nil)
        return bounds.contains(localPoint)
    }

    private func pauseCountdownIfRunning() {
        if case .running(let remaining, let total) = countdownState {
            countdownTask?.cancel()
            countdownTask = nil
            countdownState = .paused(remaining: remaining, total: total)
            updateCountdownBadgePresentation()
        }
    }

    private func resumeCountdownIfPaused() {
        if case .paused(let remaining, let total) = countdownState {
            countdownState = .running(remaining: remaining, total: total)
            updateCountdownBadgePresentation()
            startCountdownTicker()
        }
    }

    private func startCountdownTicker() {
        countdownTask?.cancel()
        countdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { break }
                guard case .running(let remaining, let total) = self.countdownState else { break }
                let next = remaining - 0.1
                if next <= 0.05 {
                    self.triggerAutoHideTimeout()
                    break
                } else {
                    self.countdownState = .running(remaining: next, total: total)
                    self.countdownBadge.update(state: self.countdownState)
                }
            }
        }
    }

    private func triggerAutoHideTimeout() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownState = .inactive
        updateCountdownBadgePresentation()
        hoverCoordinator.dismiss()
        onAutoHideTriggered?()
    }

    private func updateCountdownBadgePresentation() {
        countdownBadge.update(state: countdownState)
        let shouldShow = countdownState != .inactive
        if countdownBadge.isHidden == shouldShow {
            countdownBadge.isHidden = !shouldShow
            needsLayout = true
            if !isHidden && bounds.width > 0 {
                layout()
            }
        }
    }

    private func recordUserAction() {
        cancelAutoHideCountdown()
        onUserInteraction?()
    }

    // MARK: - 悬浮面板内容构建

    private func makeFilesHoverController() -> NSViewController? {
        guard !items.isEmpty else { return nil }
        if let custom = onBuildFilesHoverController?() {
            return custom
        }
        return StashItemsPopoverController(
            items: items,
            expireMinutes: AppState.shared.settings.stashAutoExpireMinutes,
            onRemoveItem: { [weak self] id in
                self?.recordUserAction()
                self?.onRemoveItem?(id)
            },
            onRevealItem: { [weak self] _ in
                guard let self else { return }
                self.recordUserAction()
                self.onOpenStackPopover?(self.stackSummaryView)
            },
            onBeginItemDrag: { [weak self] in
                self?.recordUserAction()
                self?.dismissAllHoverPanels()
            },
            onClearAll: { [weak self] in
                self?.recordUserAction()
                self?.onClear?()
            },
            onClose: { [weak self] in
                self?.dismissAllHoverPanels()
            },
            announcementService: announcementService
        )
    }

    private func makeSmartClassifyHoverController(pinned: Bool) -> NSViewController? {
        guard !items.isEmpty else { return nil }
        if let requester = onRequestSmartClassifyHover {
            let loadingVC = StashHoverLoadingController(
                message: GotooL10n.text(
                    "stash.shelf.smartClassifyLoading",
                    defaultValue: "Analyzing smart classification suggestions…"
                ),
                symbol: "wand.and.stars",
                announcementService: announcementService
            )
            requester(smartClassifyBtn, pinned) { [weak self] readyController in
                guard let self, self.hoverCoordinator.activeTrigger == .smartClassify else { return }
                self.hoverCoordinator.replaceActiveContent(with: readyController, for: .smartClassify)
                if let smartVC = readyController as? StashSmartClassifyPopoverController {
                    let message = String(
                        format: GotooL10n.text(
                            "stash.a11y.smartClassifyReady",
                            defaultValue: "Smart Organize ready with %lld suggestions"
                        ),
                        Int64(smartVC.suggestionCount)
                    )
                    self.announcementService.announce(
                        message,
                        priority: .medium,
                        channel: .stash,
                        element: self.hoverCoordinator.panelForTesting ?? self.window ?? self
                    )
                }
            }
            return loadingVC
        }
        return nil
    }

    private func makePutHereMenuController() -> NSViewController? {
        guard !items.isEmpty else { return nil }
        return StashHoverActionMenuController(
            sections: buildPutHereMenuSections(),
            width: 248,
            footerHint: GotooL10n.text("stash.menu.footerHint", defaultValue: "↑↓ Select · ↵ Run · Esc Close"),
            onDismissRequested: { [weak self] in
                self?.dismissAllHoverPanels()
            }
        )
    }

    private func makeMoreMenuController() -> NSViewController {
        StashHoverActionMenuController(
            sections: buildMoreMenuSections(),
            width: 268,
            footerHint: GotooL10n.text("stash.menu.footerHint", defaultValue: "↑↓ Select · ↵ Run · Esc Close"),
            onDismissRequested: { [weak self] in
                self?.dismissAllHoverPanels()
            }
        )
    }

    private func buildPutHereMenuSections() -> [StashMenuActionSection] {
        let hasItems = !items.isEmpty
        let moveShortcut = AppState.shared.binding(for: .moveHere).displayString
        return [
            StashMenuActionSection(items: [
                StashMenuActionItem(
                    id: "stash.moveHere",
                    title: GotooL10n.text("stash.menu.moveHere", defaultValue: "Move Here"),
                    symbol: "arrow.right.doc.on.clipboard",
                    shortcut: moveShortcut.isEmpty ? nil : moveShortcut,
                    isEnabled: hasItems,
                    action: { [weak self] in
                        self?.actMoveHere()
                    }
                ),
                StashMenuActionItem(
                    id: "stash.copyHere",
                    title: GotooL10n.text("stash.menu.copyHere", defaultValue: "Copy Here"),
                    symbol: "doc.on.doc",
                    isEnabled: hasItems,
                    action: { [weak self] in
                        self?.actCopyHere()
                    }
                ),
                StashMenuActionItem(
                    id: "stash.compress",
                    title: GotooL10n.text("stash.menu.compress", defaultValue: "Compress into Archive"),
                    symbol: "archivebox",
                    isEnabled: hasItems,
                    action: { [weak self] in
                        self?.actCompress()
                    }
                ),
            ])
        ]
    }

    private func buildMoreMenuSections() -> [StashMenuActionSection] {
        let hasItems = !items.isEmpty
        let renameShortcut = AppState.shared.binding(for: .batchRename).displayString
        let hashShortcut = AppState.shared.binding(for: .calcHash).displayString
        var footerSectionItems: [StashMenuActionItem] = [
            StashMenuActionItem(
                id: "stash.clear",
                title: GotooL10n.text("stash.menu.clear", defaultValue: "Clear Stash"),
                symbol: "trash",
                isEnabled: hasItems,
                isDestructive: true,
                action: { [weak self] in
                    self?.actClear()
                }
            ),
            StashMenuActionItem(
                id: "stash.preferences",
                title: GotooL10n.text("stash.menu.preferences", defaultValue: "Stash Settings…"),
                symbol: "gearshape",
                isEnabled: true,
                action: { [weak self] in
                    self?.recordUserAction()
                    self?.onOpenPreferencesForStash?()
                }
            ),
        ]
        if countdownState != .inactive {
            footerSectionItems.append(
                StashMenuActionItem(
                    id: "stash.pinOpen",
                    title: GotooL10n.text("stash.shelf.pinOpen", defaultValue: "Keep Shelf Open"),
                    symbol: "pin",
                    isEnabled: true,
                    action: { [weak self] in
                        self?.pinShelf()
                    }
                )
            )
        }
        return [
            StashMenuActionSection(items: [
                StashMenuActionItem(
                    id: "stash.pasteClipboard",
                    title: GotooL10n.text("stash.menu.pasteClipboard", defaultValue: "Add from Clipboard"),
                    symbol: "doc.on.clipboard",
                    isEnabled: true,
                    action: { [weak self] in
                        self?.actPasteClipboard()
                    }
                ),
                StashMenuActionItem(
                    id: "stash.autoStash",
                    title: GotooL10n.text("stash.menu.autoStash", defaultValue: "Auto-Stash New Files"),
                    symbol: "tray.and.arrow.down",
                    badgeText: isAutoStashEnabled
                        ? GotooL10n.text("stash.a11y.autoStashIndicator.enabled", defaultValue: "On")
                        : GotooL10n.text("stash.a11y.autoStashIndicator.disabled", defaultValue: "Off"),
                    isToggledOn: isAutoStashEnabled,
                    isEnabled: true,
                    keepsOpenOnTrigger: true,
                    action: { [weak self] in
                        guard let self else { return }
                        self.actToggleAutoStash()
                        if self.hoverCoordinator.activeTrigger == .more,
                            let menuVC = self.hoverCoordinator.activeContentControllerForTesting as? StashHoverActionMenuController
                        {
                            menuVC.updateSections(self.buildMoreMenuSections())
                        }
                    }
                ),
            ]),
            StashMenuActionSection(items: [
                StashMenuActionItem(
                    id: "stash.batchRename",
                    title: GotooL10n.text("stash.menu.batchRename", defaultValue: "Batch Rename…"),
                    symbol: "textformat.abc",
                    shortcut: renameShortcut.isEmpty ? nil : renameShortcut,
                    isEnabled: hasItems,
                    action: { [weak self] in
                        self?.actRename()
                    }
                ),
                StashMenuActionItem(
                    id: "stash.calcHash",
                    title: GotooL10n.text("stash.menu.calcHash", defaultValue: "Calculate File Hashes…"),
                    symbol: "number.square",
                    shortcut: hashShortcut.isEmpty ? nil : hashShortcut,
                    isEnabled: hasItems,
                    action: { [weak self] in
                        self?.actHash()
                    }
                ),
                StashMenuActionItem(
                    id: "stash.share",
                    title: GotooL10n.text("stash.menu.share", defaultValue: "Share…"),
                    symbol: "square.and.arrow.up",
                    isEnabled: hasItems,
                    keepsOpenOnTrigger: true,
                    action: { [weak self] in
                        guard let self else { return }
                        self.dismissAllHoverPanels()
                        self.actShare()
                    }
                ),
            ]),
            StashMenuActionSection(items: footerSectionItems),
        ]
    }

    // MARK: - 外观与状态同步

    public func setAutoStashEnabled(_ enabled: Bool) {
        isAutoStashEnabled = enabled
        autoStashIndicator.isEnabledState = enabled
        autoStashIndicator.toolTip =
            enabled
            ? GotooL10n.text(
                "stash.shelf.autoStash.tooltip",
                defaultValue: "Auto-Stash is on: new files in watched folders (Downloads by default) are automatically added to the stash (toggle in More)"
            )
            : nil
        needsLayout = true
        if !isHidden && bounds.width > 0 {
            layout()
        }
        autoStashIndicator.needsDisplay = true
        if hoverCoordinator.activeTrigger == .more,
            let menuVC = hoverCoordinator.activeContentControllerForTesting as? StashHoverActionMenuController
        {
            menuVC.updateSections(buildMoreMenuSections())
        }
    }

    public func triggerAutoStashToggleForTesting() {
        actToggleAutoStash()
    }

    public func refreshShortcutTooltips() {
        if hoverCoordinator.activeTrigger == .putHere,
            let menuVC = hoverCoordinator.activeContentControllerForTesting as? StashHoverActionMenuController
        {
            menuVC.updateSections(buildPutHereMenuSections())
        } else if hoverCoordinator.activeTrigger == .more,
            let menuVC = hoverCoordinator.activeContentControllerForTesting as? StashHoverActionMenuController
        {
            menuVC.updateSections(buildMoreMenuSections())
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        cardContainer.backgroundColor =
            isDropHighlighted
            ? theme.accent.withAlphaComponent(0.08)
            : theme.surfaceBackground
        cardContainer.borderColor = isDropHighlighted ? theme.accent : theme.paneBorderOuter
        cardContainer.borderWidth = isDropHighlighted ? 1.8 : 0.75
        titleLabel.textColor = theme.inkSecondary
        emptyHint.textColor = theme.inkTertiary
        autoStashIndicator.needsDisplay = true
        countdownBadge.needsDisplay = true
        stackSummaryView.needsDisplay = true
        for btn in [smartClassifyBtn, putHereBtn, moreBtn] {
            btn.needsDisplay = true
        }
        hoverCoordinator.applyTheme()
        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        let minCardH = DesignTokens.scaledDimension(36)
        let cardFrame = NSRect(x: 8, y: 2, width: max(120, bounds.width - 8 - DesignTokens.windowEdgeMargin), height: max(minCardH, bounds.height - 4))
        cardContainer.frame = cardFrame
        let w = cardFrame.width
        let h = cardFrame.height
        let controlH = max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(24))
        let btnY = floor((h - controlH) / 2)
        let titleW = DesignTokens.scaledDimension(42)
        titleLabel.frame = NSRect(x: 12, y: btnY, width: titleW, height: controlH)

        var leftCursorX: CGFloat = titleLabel.frame.maxX + 2
        if isAutoStashEnabled {
            autoStashIndicator.isHidden = false
            let indW = DesignTokens.scaledDimension(12)
            let indH = DesignTokens.scaledDimension(14)
            autoStashIndicator.frame = NSRect(x: leftCursorX, y: floor((h - indH) / 2), width: indW, height: indH)
            leftCursorX = autoStashIndicator.frame.maxX + 4
        } else {
            autoStashIndicator.isHidden = true
        }

        if countdownState != .inactive && w >= 380 {
            countdownBadge.isHidden = false
            let badgeW = DesignTokens.scaledDimension(46)
            let badgeH = DesignTokens.scaledDimension(22)
            countdownBadge.frame = NSRect(x: leftCursorX, y: floor((h - badgeH) / 2), width: badgeW, height: badgeH)
            leftCursorX = countdownBadge.frame.maxX + 6
        } else {
            countdownBadge.isHidden = true
        }

        let wideThreshold = DesignTokens.scaledDimension(500)
        let mediumThreshold = DesignTokens.scaledDimension(380)
        let buttonSpecs: [(GotooPillButton, CGFloat)]
        if w >= wideThreshold {
            smartClassifyBtn.compactIconOnly = false
            smartClassifyBtn.title = GotooL10n.text("stash.shelf.smartClassify", defaultValue: "Smart Classify")
            smartClassifyBtn.symbolName = "wand.and.stars"
            putHereBtn.compactIconOnly = false
            putHereBtn.title = GotooL10n.text("stash.shelf.putHere", defaultValue: "Put Here")
            putHereBtn.symbolName = "tray.and.arrow.up"
            moreBtn.compactIconOnly = false
            moreBtn.title = GotooL10n.text("stash.shelf.more", defaultValue: "More")
            moreBtn.symbolName = "ellipsis.circle"
            buttonSpecs = [
                (moreBtn, DesignTokens.scaledDimension(56)),
                (putHereBtn, DesignTokens.scaledDimension(78)),
                (smartClassifyBtn, DesignTokens.scaledDimension(78)),
            ]
        } else if w >= mediumThreshold {
            smartClassifyBtn.compactIconOnly = false
            smartClassifyBtn.title = GotooL10n.text("stash.shelf.smartClassify", defaultValue: "Smart Classify")
            smartClassifyBtn.symbolName = "wand.and.stars"
            putHereBtn.compactIconOnly = false
            putHereBtn.title = GotooL10n.text("stash.shelf.putHere", defaultValue: "Put Here")
            putHereBtn.symbolName = "tray.and.arrow.up"
            moreBtn.compactIconOnly = true
            moreBtn.title = ""
            moreBtn.symbolName = "ellipsis"
            buttonSpecs = [
                (moreBtn, max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(28))),
                (putHereBtn, DesignTokens.scaledDimension(76)),
                (smartClassifyBtn, DesignTokens.scaledDimension(76)),
            ]
        } else {
            smartClassifyBtn.compactIconOnly = true
            smartClassifyBtn.title = ""
            smartClassifyBtn.symbolName = "wand.and.stars"
            putHereBtn.compactIconOnly = true
            putHereBtn.title = ""
            putHereBtn.symbolName = "tray.and.arrow.up"
            moreBtn.compactIconOnly = true
            moreBtn.title = ""
            moreBtn.symbolName = "ellipsis"
            let compactBtnW = max(DesignTokens.minPointerTargetSize, DesignTokens.scaledDimension(28))
            buttonSpecs = [
                (moreBtn, compactBtnW),
                (putHereBtn, compactBtnW),
                (smartClassifyBtn, compactBtnW),
            ]
        }

        var rx = w - 10
        for (btn, bw) in buttonSpecs {
            rx -= bw
            btn.isHidden = false
            btn.frame = NSRect(x: rx, y: btnY, width: bw, height: controlH)
            rx -= 6
        }

        let contentX = leftCursorX + 2
        let contentW = max(72, rx - contentX - 6)
        let hasItems = !items.isEmpty
        stackSummaryView.isHidden = !hasItems
        emptyHint.isHidden = hasItems
        let summaryH = DesignTokens.scaledDimension(32)
        stackSummaryView.frame = NSRect(x: contentX, y: floor((h - summaryH) / 2), width: contentW, height: summaryH)
        emptyHint.frame = NSRect(x: contentX + 2, y: btnY, width: max(0, contentW - 4), height: controlH)
    }

    public func setEntries(_ entries: [FileEntry]) {
        let now = Date()
        setItems(entries.map { StashItem(entry: $0, addedAt: now, lastInteractedAt: now, origin: .manual) })
    }

    public func setItems(_ newItems: [StashItem]) {
        let wasEmpty = items.isEmpty
        items = newItems
        let hasItems = !newItems.isEmpty
        smartClassifyBtn.isEnabled = hasItems
        putHereBtn.isEnabled = hasItems
        moreBtn.isEnabled = true

        if !hasItems {
            if let active = hoverCoordinator.activeTrigger,
                active == .files || active == .putHere || active == .smartClassify
            {
                hoverCoordinator.dismiss()
            }
        }
        if hoverCoordinator.activeTrigger == .putHere,
            let menuVC = hoverCoordinator.activeContentControllerForTesting as? StashHoverActionMenuController
        {
            menuVC.updateSections(buildPutHereMenuSections())
        } else if hoverCoordinator.activeTrigger == .more,
            let menuVC = hoverCoordinator.activeContentControllerForTesting as? StashHoverActionMenuController
        {
            menuVC.updateSections(buildMoreMenuSections())
        }

        stackSummaryView.setItems(newItems)
        needsLayout = true
        if !isHidden && bounds.width > 0 {
            layout()
        }
        refreshTriggerTrackingAreas()
        if wasEmpty && hasItems && !isHidden {
            reconcileCurrentPointerIfInsideWindow(immediateForTesting: false)
        }
    }

    // MARK: - 拖放接收

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        validateStashDrop(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateStashDrop(sender)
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

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { setDropHighlighted(false) }
        let urls = FileDragDrop.fileURLs(from: sender)
        guard !urls.isEmpty else {
            return false
        }
        recordUserAction()
        onDropURLs?(urls)
        return true
    }

    private func validateStashDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = FileDragDrop.fileURLs(from: sender)
        let valid = !urls.isEmpty
        setDropHighlighted(valid)
        return valid ? .copy : []
    }

    private func setDropHighlighted(_ highlighted: Bool) {
        guard isDropHighlighted != highlighted else { return }
        isDropHighlighted = highlighted
        let theme = AppState.shared.resolvedTheme
        cardContainer.backgroundColor =
            highlighted
            ? theme.accent.withAlphaComponent(0.08)
            : theme.surfaceBackground
        cardContainer.borderColor = highlighted ? theme.accent : theme.paneBorderOuter
        cardContainer.borderWidth = highlighted ? 1.8 : 0.75
    }

    // MARK: - 按钮动作

    @objc private func actSmartClassify() {
        recordUserAction()
        if onRequestSmartClassifyHover != nil {
            hoverCoordinator.handleTriggerClicked(
                trigger: .smartClassify,
                anchor: smartClassifyBtn,
                alignment: .trailing
            ) { [weak self] in
                self?.makeSmartClassifyHoverController(pinned: true)
            }
        } else {
            onSmartClassify?(smartClassifyBtn)
        }
    }

    @objc private func actPutHereClicked() {
        guard !items.isEmpty else { return }
        recordUserAction()
        hoverCoordinator.handleTriggerClicked(
            trigger: .putHere,
            anchor: putHereBtn,
            alignment: .trailing
        ) { [weak self] in
            self?.makePutHereMenuController()
        }
    }

    @objc private func actMoreClicked() {
        recordUserAction()
        hoverCoordinator.handleTriggerClicked(
            trigger: .more,
            anchor: moreBtn,
            alignment: .trailing
        ) { [weak self] in
            self?.makeMoreMenuController()
        }
    }

    @objc private func actToggleAutoStash() {
        recordUserAction()
        let next = !isAutoStashEnabled
        setAutoStashEnabled(next)
        onToggleAutoStash?(next)
    }

    @objc private func actCopyHere() {
        recordUserAction()
        onCopyHere?()
    }

    @objc private func actMoveHere() {
        recordUserAction()
        onMoveHere?()
    }

    @objc private func actCompress() {
        recordUserAction()
        onCompress?()
    }

    @objc private func actClear() {
        recordUserAction()
        onClear?()
    }

    @objc private func actPasteClipboard() {
        recordUserAction()
        onPasteClipboard?()
    }

    @objc private func actRename() {
        recordUserAction()
        onBatchRename?()
    }

    @objc private func actHash() {
        recordUserAction()
        onCalculateHash?()
    }

    @objc private func actShare() {
        recordUserAction()
        onShare?(moreBtn)
    }
}

// MARK: - 自动收入微状态圆点

@MainActor
private final class StashAutoIndicatorView: NSView {
    var isEnabledState: Bool = false

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let dotSize: CGFloat = 6
        let dotRect = NSRect(
            x: round((bounds.midX - dotSize / 2.0) * 2) / 2,
            y: round((bounds.midY - dotSize / 2.0) * 2) / 2,
            width: dotSize,
            height: dotSize
        )
        let path = NSBezierPath(ovalIn: dotRect)
        theme.accent.setFill()
        path.fill()
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    override func accessibilityLabel() -> String? {
        GotooL10n.text("stash.a11y.autoStashIndicator.label", defaultValue: "Auto-Add to Stash")
    }

    override func accessibilityValue() -> Any? {
        isEnabledState
            ? GotooL10n.text("stash.a11y.autoStashIndicator.enabled", defaultValue: "Enabled")
            : GotooL10n.text("stash.a11y.autoStashIndicator.disabled", defaultValue: "Disabled")
    }
}

// MARK: - 5 秒倒计时环徽标（严格遵循光学居中）

@MainActor
private final class StashCountdownBadgeView: NSView {

    private var state: StashShelfView.AutoHideCountdownState = .inactive

    func update(state: StashShelfView.AutoHideCountdownState) {
        self.state = state
        needsDisplay = true
    }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    override func accessibilityLabel() -> String? {
        GotooL10n.text("stash.a11y.countdownBadge.label", defaultValue: "Auto-Hide Countdown")
    }

    override func accessibilityValue() -> Any? {
        switch state {
        case .inactive:
            return nil
        case .running(let remaining, _):
            let secs = Int64(max(1, Int(ceil(remaining))))
            return String(
                format: GotooL10n.text("stash.a11y.countdownBadge.running", defaultValue: "%lld seconds remaining"),
                secs
            )
        case .paused(let remaining, _):
            let secs = Int64(max(1, Int(ceil(remaining))))
            return String(
                format: GotooL10n.text("stash.a11y.countdownBadge.paused", defaultValue: "Paused, %lld seconds remaining"),
                secs
            )
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let fraction: CGFloat
        let remainingSeconds: TimeInterval
        let isPaused: Bool

        switch state {
        case .inactive:
            return
        case .running(let remaining, let total):
            fraction = total > 0 ? CGFloat(max(0, min(1, remaining / total))) : 0
            remainingSeconds = remaining
            isPaused = false
        case .paused(let remaining, let total):
            fraction = total > 0 ? CGFloat(max(0, min(1, remaining / total))) : 0
            remainingSeconds = remaining
            isPaused = true
        }

        let theme = AppState.shared.resolvedTheme
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let bgRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let pill = NSBezierPath(roundedRect: bgRect, xRadius: bgRect.height / 2, yRadius: bgRect.height / 2)
        (isPaused ? theme.accentSoft : theme.controlBg).setFill()
        pill.fill()
        (isPaused ? theme.accent.withAlphaComponent(0.55) : theme.hairline).setStroke()
        pill.lineWidth = 0.6
        pill.stroke()

        let secInt = max(1, Int(ceil(remainingSeconds)))
        let text = "\(secInt)s"
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontMonoDigits(10.5),
            .foregroundColor: isPaused ? theme.accent : theme.inkSecondary,
        ]
        let ringDiameter = DesignTokens.scaledDimension(11.0)
        let spacing: CGFloat = 3.5
        let align: (CGFloat) -> CGFloat = { round($0 * scale) / scale }
        let textInk = GotooTextMetrics.opticalInkBounds(for: text, attributes: textAttrs)
        let textMeasuredW =
            textInk.width > 0
            ? textInk.width
            : ceil((text as NSString).size(withAttributes: textAttrs).width)
        let totalW = ringDiameter + spacing + textMeasuredW
        let startX = max(4, align(bounds.midX - totalW / 2.0))
        let textX =
            textInk.width > 0
            ? align(startX + ringDiameter + spacing - textInk.origin.x)
            : align(startX + ringDiameter + spacing)
        let textRect = NSRect(x: textX, y: 0, width: max(12, bounds.maxX - textX - 2), height: bounds.height)
        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            text,
            attributes: textAttrs,
            in: textRect,
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: scale
        )

        let ringCenter = NSPoint(x: align(startX + ringDiameter / 2.0), y: textMidY)
        let radius = (ringDiameter - 1.6) / 2.0

        let trackPath = NSBezierPath()
        trackPath.appendArc(withCenter: ringCenter, radius: radius, startAngle: 0, endAngle: 360, clockwise: false)
        trackPath.lineWidth = 1.6
        theme.hairline.scalingAlpha(by: 1.2).setStroke()
        trackPath.stroke()

        if fraction > 0.01 {
            let startAngle: CGFloat = 90
            let endAngle = 90 - 360 * fraction
            let arcPath = NSBezierPath()
            arcPath.appendArc(withCenter: ringCenter, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
            arcPath.lineWidth = 1.6
            arcPath.lineCapStyle = .round
            (isPaused ? theme.inkTertiary : theme.accent).setStroke()
            arcPath.stroke()
        }
    }
}

// MARK: - 缩略图堆叠 +「最新文件名 + 等」视图（支持悬停展开清单、整叠拖拽）

@MainActor
internal final class StashStackSummaryView: GotooFocusableView, NSDraggingSource {

    var onClick: ((NSView) -> Void)?
    var onDragStarted: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var isHoverMenuOpen: Bool = false {
        didSet {
            if isHoverMenuOpen != oldValue {
                needsDisplay = true
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
    }

    private var items: [StashItem] = []
    private var thumbnailsByID: [String: NSImage] = [:]
    private var isHovered = false
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false

    var summaryTitleForTesting: String {
        guard let latest = items.first else { return "" }
        return items.count > 1
            ? GotooL10n.format("stash.stack.summaryMultiple", defaultValue: "%@ and more", latest.entry.name)
            : latest.entry.name
    }

    override var isKeyboardFocusable: Bool { !items.isEmpty }
    override var focusRingCornerRadius: CGFloat { 7 }
    override var focusRingRect: NSRect { bounds.insetBy(dx: 0.5, dy: 2.5) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 125 {  // Down arrow opens stack popover
            guard !items.isEmpty else { return }
            onClick?(self)
            return
        }
        super.keyDown(with: event)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        guard !items.isEmpty else { return false }
        onClick?(self)
        return true
    }

    func setItems(_ newItems: [StashItem]) {
        items = newItems
        let visibleSlice = Array(newItems.prefix(3))
        var nextThumbs: [String: NSImage] = [:]
        for item in visibleSlice {
            nextThumbs[item.id] =
                thumbnailsByID[item.id]
                ?? ThumbnailService.shared.immediateIcon(for: item.entry, size: 22)
        }
        thumbnailsByID = nextThumbs

        for item in visibleSlice {
            let itemID = item.id
            ThumbnailService.shared.thumbnail(for: item.entry, size: 22, scale: 2.0) { [weak self] img in
                guard let self, self.items.prefix(3).contains(where: { $0.id == itemID }) else { return }
                self.thumbnailsByID[itemID] = img
                self.needsDisplay = true
            }
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
        onHoverChanged?(false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil && isHovered {
            isHovered = false
            needsDisplay = true
            onHoverChanged?(false)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !items.isEmpty else { return }

        let theme = AppState.shared.resolvedTheme
        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let cardRect = bounds.insetBy(dx: 0.5, dy: 2.5)
        let bgPath = NSBezierPath(roundedRect: cardRect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
        let activeHighlight = isHovered || isHoverMenuOpen
        (isHoverMenuOpen ? theme.accentSoft.withAlphaComponent(theme.isDark ? 0.45 : 0.35) : (activeHighlight ? theme.controlHover : theme.surfaceRaised))
            .setFill()
        bgPath.fill()
        (isHoverMenuOpen ? theme.accent.withAlphaComponent(0.45) : theme.hairline.scalingAlpha(by: activeHighlight ? 1.0 : 0.75)).setStroke()
        bgPath.lineWidth = 0.6
        bgPath.stroke()

        let stackSlice = Array(items.prefix(3))
        let stackCount = stackSlice.count
        let thumbSize: CGFloat = 20
        let staggerStep: CGFloat = 7
        let stackTotalW = thumbSize + CGFloat(max(0, stackCount - 1)) * staggerStep
        let stackStartX: CGFloat = 8

        let countBadgeText =
            items.count > 1
            ? GotooL10n.format("stash.stack.itemCount", defaultValue: "%lld items", items.count)
            : nil
        let countBadgeAttrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontMonoDigits(10.5),
            .foregroundColor: theme.inkSecondary,
        ]
        var countPillW: CGFloat = 0
        if let countBadgeText {
            let cw = ceil((countBadgeText as NSString).size(withAttributes: countBadgeAttrs).width)
            countPillW = cw + 12
        }

        let chevronAreaW: CGFloat = 14
        let chevronRightInset: CGFloat = 8
        let chevronMinX = bounds.width - chevronRightInset - 12
        let textX = stackStartX + stackTotalW + 8
        let trailingReserve: CGFloat = chevronAreaW + chevronRightInset + (countPillW > 0 ? (countPillW + 8) : 4)
        let textW = max(36, bounds.width - textX - trailingReserve)
        let titlePara = NSMutableParagraphStyle()
        titlePara.lineBreakMode = .byTruncatingMiddle
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontMedium(11.5),
            .foregroundColor: theme.inkPrimary,
            .paragraphStyle: titlePara,
        ]

        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            summaryTitleForTesting,
            attributes: titleAttrs,
            in: NSRect(x: textX, y: 0, width: textW, height: bounds.height),
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: scale
        )

        if let countBadgeText {
            let pillH = DesignTokens.scaledDimension(18)
            let pillRect = NSRect(
                x: chevronMinX - 6 - countPillW,
                y: round((textMidY - pillH / 2.0) * scale) / scale,
                width: countPillW,
                height: pillH
            )
            let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillRect.height / 2, yRadius: pillRect.height / 2)
            theme.controlBg.setFill()
            pillPath.fill()
            _ = GotooTextMetrics.drawOpticallyCenteredText(
                countBadgeText,
                attributes: countBadgeAttrs,
                in: pillRect,
                alignment: .center,
                isFlipped: isFlipped,
                backingScale: scale
            )
        }

        let chevronTint = isHoverMenuOpen ? theme.accent : (isHovered ? theme.inkSecondary : theme.inkTertiary)
        GotooSymbolMetrics.drawCenteredSymbol(
            "chevron.up.chevron.down",
            pointSize: 8.5,
            weight: .semibold,
            tint: chevronTint,
            in: NSRect(x: chevronMinX, y: textMidY - 7, width: 12, height: 14),
            accessibilityDescription: GotooL10n.text(
                "stash.stack.expandAccessibility",
                defaultValue: "Hover to expand stashed files"
            ),
            backingScale: scale,
            isFlipped: isFlipped
        )

        // 由旧到新绘制堆叠缩略图，使最新一项（index 0）居最顶层与最前方
        let thumbY = round((textMidY - thumbSize / 2.0) * scale) / scale
        for drawOrder in (0..<stackCount).reversed() {
            let item = stackSlice[drawOrder]
            let xOffset = CGFloat(stackCount - 1 - drawOrder) * staggerStep
            let thumbRect = NSRect(x: stackStartX + xOffset, y: thumbY, width: thumbSize, height: thumbSize)

            NSGraphicsContext.saveGraphicsState()
            let clipPath = NSBezierPath(roundedRect: thumbRect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            theme.surfaceRaised.setFill()
            clipPath.fill()
            clipPath.addClip()
            if let img = thumbnailsByID[item.id] {
                img.draw(in: thumbRect, from: .zero, operation: .sourceOver, fraction: drawOrder == 0 ? 1.0 : 0.90)
            }
            NSGraphicsContext.restoreGraphicsState()

            let borderPath = NSBezierPath(roundedRect: thumbRect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            theme.surfaceBackground.setStroke()
            borderPath.lineWidth = 1.2
            borderPath.stroke()
        }

        drawKeyboardFocusRingIfNeeded()
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint, !items.isEmpty else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard hypot(pt.x - start.x, pt.y - start.y) > 4 else { return }
        let localEntries = items.map(\.entry).filter { !$0.isRemote && $0.url.isFileURL }
        guard !localEntries.isEmpty else { return }

        didStartDrag = true
        onDragStarted?()
        let dragItems = localEntries.map { entry -> NSDraggingItem in
            let di = NSDraggingItem(pasteboardWriter: entry.url as NSURL)
            let img = ThumbnailService.shared.immediateIcon(for: entry, size: 28)
            di.setDraggingFrame(NSRect(x: pt.x - 14, y: pt.y - 14, width: 28, height: 28), contents: img)
            return di
        }
        beginDraggingSession(with: dragItems, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !didStartDrag, bounds.contains(pt), !items.isEmpty {
            onClick?(self)
        }
        mouseDownPoint = nil
        didStartDrag = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : [.copy, .move]
    }

    // MARK: - NSAccessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .popUpButton }
    override func accessibilityLabel() -> String? {
        guard !items.isEmpty else { return GotooL10n.text("stash.shelf.title", defaultValue: "Stash") }
        return GotooL10n.format(
            "stash.stack.a11yLabel",
            defaultValue: "%@, %lld items total",
            summaryTitleForTesting,
            items.count
        )
    }
    override func accessibilityValue() -> Any? {
        isHoverMenuOpen
            ? GotooL10n.text("common.expanded", defaultValue: "Expanded")
            : GotooL10n.text("common.collapsed", defaultValue: "Collapsed")
    }
    override func accessibilityPerformPress() -> Bool {
        guard !items.isEmpty else { return false }
        onClick?(self)
        return true
    }
}
