import AppKit
import Foundation

/// Opt-in macOS menu bar status item & anchored `NSPopover` controller.
/// Attaches to `NSStatusBar.system` only when enabled via `UserSettings.menuBarEnabled`.
@MainActor
public final class MenuBarStatusController: NSObject, NSPopoverDelegate {

    public var onOpenGotoo: (() -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onOpenFolder: ((URL) -> Void)?
    public var onActivateWorkspace: ((UUID) -> Void)?
    public var onOpenStashInGotoo: (() -> Void)?

    private let appState: AppState
    private let announcementService: AccessibilityAnnouncementService
    private var statusItem: NSStatusItem?
    private var statusDropView: MenuBarStatusDropView?
    private var popover: NSPopover?
    private var popoverContentController: MenuBarPopoverViewController?
    private var activeDropBanner: MenuBarStashDropBanner?
    private var themeObserverID: UUID?
    private var stashObserverID: UUID?
    private var workspaceObserverID: UUID?
    private var menuBarObserverID: UUID?

    public var isStatusItemAttached: Bool {
        statusItem != nil
    }

    public var isPopoverShown: Bool {
        popover?.isShown == true
    }

    /// Screen-space frame of the attached `NSStatusItem` button when visible in the menu bar.
    public var statusItemScreenFrame: NSRect? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    internal var statusItemButtonForTesting: NSStatusBarButton? {
        statusItem?.button
    }

    internal var statusDropViewForTesting: NSView? {
        statusDropView
    }

    internal var popoverContentControllerForTesting: MenuBarPopoverViewController? {
        popoverContentController
    }

    public init(
        appState: AppState = .shared,
        announcementService: AccessibilityAnnouncementService = .shared
    ) {
        self.appState = appState
        self.announcementService = announcementService
        super.init()
    }

    /// Immediately attaches or removes the `NSStatusItem` without restarting Gotoo.
    public func setEnabled(_ enabled: Bool) {
        if enabled {
            attachStatusItemIfNeeded()
        } else {
            teardown()
        }
    }

    public func teardown() {
        closePopover()
        removeObservers()
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        statusDropView = nil
        activeDropBanner = nil
    }

    public func togglePopover() {
        if isPopoverShown {
            closePopover()
        } else {
            openPopover()
        }
    }

    public func openPopover() {
        guard let button = statusItem?.button else { return }
        let pop = ensurePopover()
        popoverContentController?.reloadContent(dropBanner: activeDropBanner)
        if !pop.isShown {
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            installObserversIfNeeded()
        }
        pop.contentViewController?.view.window?.makeKey()
        popoverContentController?.ensureKeyViewLoopAndInitialFocus()
    }

    public func closePopover() {
        popover?.performClose(nil)
    }

    public func popoverDidClose(_ notification: Notification) {
        activeDropBanner = nil
        removeObservers()
    }

    /// Handles file URLs dropped onto the menu bar status item button.
    @discardableResult
    public func handleDroppedFileURLs(_ urls: [URL], openPopoverOnResult: Bool = true) -> MenuBarStashDropBanner? {
        guard let banner = MenuBarPopoverService.stageDroppedURLs(urls, into: appState) else {
            return nil
        }
        activeDropBanner = banner
        if openPopoverOnResult {
            if isPopoverShown {
                popoverContentController?.reloadContent(dropBanner: activeDropBanner)
            } else {
                openPopover()
            }
        }
        announcementService.announce(
            Self.dropBannerMessage(for: banner),
            priority: .medium,
            channel: .stash,
            element: popoverContentController?.view.window ?? statusItem?.button
        )
        return banner
    }

    internal static func dropBannerMessage(for banner: MenuBarStashDropBanner) -> String {
        if banner.stagedCount > 0 && banner.skippedIncompleteCount > 0 {
            return String(
                format: GotooL10n.text("menubar.drop.addedAndSkipped", defaultValue: "Staged %lld · skipped %lld downloading"),
                Int64(banner.stagedCount),
                Int64(banner.skippedIncompleteCount)
            )
        }
        if banner.stagedCount > 0 {
            return String(
                format: GotooL10n.text("menubar.drop.addedCount", defaultValue: "Added %lld item(s) to Stash"),
                Int64(banner.stagedCount)
            )
        }
        return GotooL10n.text("menubar.drop.skippedOnly", defaultValue: "Skipped incomplete download(s)")
    }

    private func attachStatusItemIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let statusLabel = GotooL10n.text("menubar.statusItem.a11yLabel", defaultValue: "Gotoo Menu Bar")
            let statusHelp = GotooL10n.text(
                "menubar.statusItem.tooltip",
                defaultValue: "Gotoo Quick Access — Click to open or drop files to stage in Stash Shelf"
            )
            let symbol = NSImage(
                systemSymbolName: "square.stack.3d.up.fill",
                accessibilityDescription: statusLabel
            )
            symbol?.isTemplate = true
            button.image = symbol
            button.toolTip = statusHelp
            button.target = self
            button.action = #selector(statusItemButtonClicked)
            button.setAccessibilityLabel(statusLabel)
            button.setAccessibilityHelp(statusHelp)

            let dropView = MenuBarStatusDropView(frame: button.bounds)
            dropView.autoresizingMask = [.width, .height]
            dropView.onDropFiles = { [weak self] urls in
                self?.handleDroppedFileURLs(urls, openPopoverOnResult: true)
            }
            button.addSubview(dropView)
            statusDropView = dropView
        }
        statusItem = item
    }

    @objc private func statusItemButtonClicked() {
        togglePopover()
    }

    private func ensurePopover() -> NSPopover {
        if let popover {
            return popover
        }
        let content = MenuBarPopoverViewController(appState: appState)
        content.onOpenFile = { [weak self] url in
            NSWorkspace.shared.open(url)
            self?.closePopover()
        }
        content.onOpenFolder = { [weak self] url in
            self?.closePopover()
            self?.onOpenFolder?(url)
        }
        content.onActivateWorkspace = { [weak self] workspaceID in
            self?.closePopover()
            self?.onActivateWorkspace?(workspaceID)
        }
        content.onUndoDrop = { [weak self] banner in
            guard let self else { return }
            MenuBarPopoverService.undoDropBanner(banner, in: self.appState)
            self.activeDropBanner = nil
            self.popoverContentController?.reloadContent(dropBanner: nil)
            let undoMessage = String(
                format: GotooL10n.text("menubar.drop.undoAnnouncement", defaultValue: "Removed %lld item(s) from Stash"),
                Int64(banner.addedEntryIDs.count)
            )
            self.announcementService.announce(
                undoMessage,
                priority: .medium,
                channel: .stash,
                element: self.popoverContentController?.view.window ?? self.statusItem?.button
            )
        }
        content.onDismissDropBanner = { [weak self] in
            self?.activeDropBanner = nil
            self?.popoverContentController?.reloadContent(dropBanner: nil)
        }
        content.onOpenStashInGotoo = { [weak self] in
            self?.closePopover()
            self?.onOpenStashInGotoo?()
        }
        content.onOpenGotoo = { [weak self] in
            self?.closePopover()
            self?.onOpenGotoo?()
        }
        content.onOpenSettings = { [weak self] in
            self?.closePopover()
            self?.onOpenSettings?()
        }
        content.onCloseRequested = { [weak self] in
            self?.closePopover()
        }
        popoverContentController = content

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        pop.contentViewController = content
        popover = pop
        return pop
    }

    private func installObserversIfNeeded() {
        if themeObserverID == nil {
            themeObserverID = appState.observe(.theme) { [weak self] in
                guard let self, self.isPopoverShown else { return }
                self.popoverContentController?.reloadContent(dropBanner: self.activeDropBanner)
            }
        }
        if stashObserverID == nil {
            stashObserverID = appState.observe(.stash) { [weak self] in
                guard let self, self.isPopoverShown else { return }
                self.popoverContentController?.reloadContent(dropBanner: self.activeDropBanner)
            }
        }
        if workspaceObserverID == nil {
            workspaceObserverID = appState.observe(.workspace) { [weak self] in
                guard let self, self.isPopoverShown else { return }
                self.popoverContentController?.reloadContent(dropBanner: self.activeDropBanner)
            }
        }
        if menuBarObserverID == nil {
            menuBarObserverID = appState.observe(.menuBarSettings) { [weak self] in
                guard let self, self.isPopoverShown else { return }
                self.popoverContentController?.reloadContent(dropBanner: self.activeDropBanner)
            }
        }
    }

    private func removeObservers() {
        if let id = themeObserverID {
            appState.removeObserver(id)
            themeObserverID = nil
        }
        if let id = stashObserverID {
            appState.removeObserver(id)
            stashObserverID = nil
        }
        if let id = workspaceObserverID {
            appState.removeObserver(id)
            workspaceObserverID = nil
        }
        if let id = menuBarObserverID {
            appState.removeObserver(id)
            menuBarObserverID = nil
        }
    }
}

// MARK: - Drop-Accepting Status Item Overlay

@MainActor
private final class MenuBarStatusDropView: NSView {

    var onClick: (() -> Void)?
    var onDropFiles: (([URL]) -> Void)?

    private var isDragTargeted = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func isAccessibilityElement() -> Bool {
        false
    }

    override func mouseDown(with event: NSEvent) {
        if let button = superview as? NSButton {
            button.performClick(nil)
        } else {
            onClick?()
        }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let urls = extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        isDragTargeted = true
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        isDragTargeted = false
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        isDragTargeted = false
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isDragTargeted = false
        let urls = extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isDragTargeted else { return }
        let theme = AppState.shared.resolvedTheme
        let pill = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 4, yRadius: 4)
        theme.accentSoft.setFill()
        pill.fill()
    }

    private func extractFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        guard
            let objects = pasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL]
        else {
            return []
        }
        return objects.filter(\.isFileURL)
    }
}

// MARK: - Popover Content View Controller

@MainActor
internal final class MenuBarPopoverViewController: NSViewController, TextScaleResponsive {

    var onOpenFile: ((URL) -> Void)?
    var onOpenFolder: ((URL) -> Void)?
    var onActivateWorkspace: ((UUID) -> Void)?
    var onUndoDrop: ((MenuBarStashDropBanner) -> Void)?
    var onDismissDropBanner: (() -> Void)?
    var onOpenStashInGotoo: (() -> Void)?
    var onOpenGotoo: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onCloseRequested: (() -> Void)?

    internal var downloadsProvider: () -> [MenuBarDownloadItem] = {
        MenuBarPopoverService.recentDownloads()
    }
    internal var availableScreenWidthProvider: (() -> CGFloat?)?

    private let appState: AppState
    private let basePopoverWidth: CGFloat = 324
    private var rootView = MenuBarPopoverRootView(frame: .zero)
    private var currentDropBanner: MenuBarStashDropBanner?

    init(appState: AppState = .shared) {
        self.appState = appState
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        rootView.onEscape = { [weak self] in self?.onCloseRequested?() }
        rootView.onOpenSettingsShortcut = { [weak self] in self?.onOpenSettings?() }
        self.view = rootView
        reloadContent(dropBanner: currentDropBanner)
    }

    func applyTextScale() {
        reloadContent(dropBanner: currentDropBanner)
    }

    func ensureKeyViewLoopAndInitialFocus() {
        let currentFocus = captureFocusedControlState()
        _ = rebuildKeyViewLoop(
            restoringIdentifier: currentFocus.identifier,
            followingIdentifiers: currentFocus.followingIdentifiers,
            fallbackIndex: currentFocus.index,
            assignFirstResponder: !currentFocus.hadFocusInPopover
        )
    }

    private func effectivePopoverWidth() -> CGFloat {
        let scaled = DesignTokens.scaledDimension(basePopoverWidth)
        let visibleWidth = availableScreenWidthProvider?() ?? (rootView.window?.screen ?? NSScreen.main)?.visibleFrame.width
        if let visibleWidth, visibleWidth.isFinite, visibleWidth > 0 {
            let maxWidth = max(basePopoverWidth, floor(visibleWidth - 32))
            return min(scaled, maxWidth)
        }
        return scaled
    }

    private func captureFocusedControlState() -> (
        identifier: NSUserInterfaceItemIdentifier?,
        followingIdentifiers: [NSUserInterfaceItemIdentifier],
        index: Int?,
        hadFocusInPopover: Bool
    ) {
        guard let window = rootView.window, let firstResponderView = window.firstResponder as? NSView else {
            return (nil, [], nil, false)
        }
        guard firstResponderView.isDescendant(of: rootView) else {
            return (nil, [], nil, false)
        }
        let previousFocusables = GotooKeyViewLoop.focusableViews(in: rootView)
        var cursor: NSView? = firstResponderView
        while let current = cursor {
            if let idx = previousFocusables.firstIndex(where: { $0 === current }) {
                let following =
                    idx + 1 < previousFocusables.count
                    ? previousFocusables[(idx + 1)...].compactMap(\.identifier)
                    : []
                return (current.identifier, following, idx, true)
            }
            if current === rootView {
                break
            }
            cursor = current.superview
        }
        return (firstResponderView.identifier, [], nil, true)
    }

    @discardableResult
    private func rebuildKeyViewLoop(
        restoringIdentifier: NSUserInterfaceItemIdentifier?,
        followingIdentifiers: [NSUserInterfaceItemIdentifier],
        fallbackIndex: Int?,
        assignFirstResponder: Bool
    ) -> [NSView] {
        let candidates = GotooKeyViewLoop.focusableViews(in: rootView)
        var target: NSView?
        if let restoringIdentifier {
            target = candidates.first { $0.identifier == restoringIdentifier }
        }
        if target == nil {
            for nextID in followingIdentifiers {
                if let match = candidates.first(where: { $0.identifier == nextID }) {
                    target = match
                    break
                }
            }
        }
        if target == nil, let fallbackIndex, !candidates.isEmpty {
            let clampedIndex = min(max(0, fallbackIndex), candidates.count - 1)
            target = candidates[clampedIndex]
        }
        if target == nil {
            target = candidates.first
        }

        let rebuilt = GotooKeyViewLoop.rebuild(
            in: rootView.window,
            orderedRoots: [rootView],
            preferredInitialFirstResponder: target
        )
        if assignFirstResponder, let window = rootView.window, let focusTarget = target ?? rebuilt.first {
            window.makeFirstResponder(focusTarget)
        }
        return rebuilt
    }

    func reloadContent(dropBanner: MenuBarStashDropBanner?) {
        currentDropBanner = dropBanner
        let previousFocus = captureFocusedControlState()
        let theme = appState.resolvedTheme
        let downloads = downloadsProvider()
        let quickAccess = MenuBarPopoverService.quickAccessSnapshot(from: appState.settings)
        let stashCount = appState.stashItems.count
        let now = Date()

        rootView.subviews.forEach { $0.removeFromSuperview() }
        rootView.appearance = theme.appearance

        let popoverWidth = effectivePopoverWidth()
        let padX = DesignTokens.scaledDimension(12)
        let innerW = max(120, popoverWidth - padX * 2)
        var y = DesignTokens.scaledDimension(10)

        // 1. Drop confirmation banner (when a drop just happened)
        if let banner = dropBanner {
            let dismissLabel = GotooL10n.text("menubar.drop.dismiss", defaultValue: "Dismiss")
            let dismissTooltip = GotooL10n.text("menubar.drop.dismissTooltip", defaultValue: "Dismiss Stash notification")
            let dismissBtn = GotooPillButton(
                title: "",
                symbol: "xmark",
                style: .ghost,
                compactIconOnly: true,
                tooltip: dismissTooltip
            )
            dismissBtn.identifier = NSUserInterfaceItemIdentifier("menubar.drop.dismiss")
            dismissBtn.controlSize = .small
            dismissBtn.symbolPointSize = 10.5
            dismissBtn.horizontalPadding = 5
            dismissBtn.setAccessibilityLabel(dismissLabel)
            dismissBtn.sizeToFit()
            let dismissW = max(DesignTokens.minPointerTarget, ceil(dismissBtn.intrinsicContentSize.width))
            let dismissH = max(DesignTokens.minPointerTarget, ceil(dismissBtn.intrinsicContentSize.height))

            let undoBtn: GotooPillButton?
            let undoH: CGFloat
            if !banner.addedEntryIDs.isEmpty {
                let button = GotooPillButton(
                    title: GotooL10n.text("menubar.drop.undo", defaultValue: "Undo"),
                    symbol: "arrow.uturn.backward",
                    style: .neutral,
                    tooltip: GotooL10n.text("menubar.drop.undoTooltip", defaultValue: "Remove the dropped items from Stash Shelf")
                )
                button.identifier = NSUserInterfaceItemIdentifier("menubar.drop.undo")
                button.controlSize = .small
                button.font = DesignTokens.fontMedium(11)
                button.sizeToFit()
                undoBtn = button
                undoH = max(DesignTokens.minPointerTarget, ceil(button.intrinsicContentSize.height))
            } else {
                undoBtn = nil
                undoH = 0
            }

            let controlsH = max(dismissH, undoH)
            let bannerH = max(DesignTokens.scaledDimension(46), controlsH + 12)

            let card = NSView(frame: NSRect(x: padX, y: y, width: innerW, height: bannerH))
            card.wantsLayer = true
            card.layer?.backgroundColor = theme.accentSoft.cgColor
            card.layer?.cornerRadius = DesignTokens.radiusControl
            card.layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            card.layer?.borderColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).cgColor

            let iconX = DesignTokens.scaledDimension(10)
            let iconW = DesignTokens.scaledDimension(18)
            let icon = GotooCenteredSymbolView(
                symbol: "checkmark.circle.fill",
                pointSize: 13.5,
                weight: .semibold,
                tintColor: theme.accent
            )
            icon.frame = NSRect(x: iconX, y: 0, width: iconW, height: bannerH)
            card.addSubview(icon)

            let labelX = iconX + iconW + 4
            let trailingPad: CGFloat = 8
            let controlGap: CGFloat = 4
            let dismissX = innerW - trailingPad - dismissW
            dismissBtn.frame = NSRect(x: dismissX, y: floor((bannerH - dismissH) * 0.5), width: dismissW, height: dismissH)
            dismissBtn.target = self
            dismissBtn.action = #selector(dismissDropBannerClicked)

            var trailingControlMinX = dismissX
            if let undoBtn {
                let availableBeforeDismiss = max(0, dismissX - controlGap - labelX - 8)
                let maxUndoW = max(DesignTokens.minPointerTarget, min(floor(innerW * 0.45), availableBeforeDismiss))
                let undoW = min(max(DesignTokens.scaledDimension(62), ceil(undoBtn.frame.width)), maxUndoW)
                let undoX = max(labelX + 8, dismissX - controlGap - undoW)
                undoBtn.frame = NSRect(x: undoX, y: floor((bannerH - undoH) * 0.5), width: max(0, dismissX - controlGap - undoX), height: undoH)
                undoBtn.target = self
                undoBtn.action = #selector(undoDropClicked)
                card.addSubview(undoBtn)
                trailingControlMinX = undoBtn.frame.minX
            }
            card.addSubview(dismissBtn)

            let bannerText = MenuBarStatusController.dropBannerMessage(for: banner)
            let labelW = max(0, trailingControlMinX - labelX - 8)
            let msgLabel = NSTextField.gotooOpticallyCenteredLabel(
                bannerText,
                font: DesignTokens.fontMedium(11.5),
                textColor: theme.inkPrimary,
                alignment: .left,
                lineBreakMode: .byTruncatingTail
            )
            msgLabel.frame = NSRect(x: labelX, y: 0, width: labelW, height: bannerH)
            card.addSubview(msgLabel)

            rootView.addSubview(card)
            y += bannerH + DesignTokens.scaledDimension(8)
        }

        // Active Stash Shelf summary bar
        if stashCount > 0 {
            let openStashBtn = GotooPillButton(
                title: GotooL10n.text("menubar.stash.openInGotoo", defaultValue: "Open in Gotoo"),
                style: .accent,
                tooltip: GotooL10n.text("menubar.stash.openInGotooTooltip", defaultValue: "Open Stash Shelf in Gotoo")
            )
            openStashBtn.identifier = NSUserInterfaceItemIdentifier("menubar.stash.open")
            openStashBtn.controlSize = .small
            openStashBtn.font = DesignTokens.fontMedium(11)
            openStashBtn.sizeToFit()
            let btnH = max(DesignTokens.minPointerTarget, ceil(openStashBtn.intrinsicContentSize.height))
            let barH = max(DesignTokens.scaledDimension(32), btnH + 8)
            let btnW = min(max(DesignTokens.scaledDimension(88), ceil(openStashBtn.frame.width)), floor(innerW * 0.55))

            let bar = NSView(frame: NSRect(x: padX, y: y, width: innerW, height: barH))
            bar.wantsLayer = true
            bar.layer?.backgroundColor = theme.controlBg.cgColor
            bar.layer?.cornerRadius = DesignTokens.radiusControl
            bar.layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            bar.layer?.borderColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).cgColor

            let iconX = DesignTokens.scaledDimension(10)
            let iconW = DesignTokens.scaledDimension(16)
            let stashIcon = GotooCenteredSymbolView(
                symbol: "tray.and.arrow.down.fill",
                pointSize: 12,
                weight: .medium,
                tintColor: theme.accent
            )
            stashIcon.frame = NSRect(x: iconX, y: 0, width: iconW, height: barH)
            bar.addSubview(stashIcon)

            openStashBtn.frame = NSRect(x: innerW - btnW - 6, y: floor((barH - btnH) * 0.5), width: btnW, height: btnH)
            openStashBtn.target = self
            openStashBtn.action = #selector(openStashClicked)
            bar.addSubview(openStashBtn)

            let countText = String(
                format: GotooL10n.text("menubar.stash.countFormat", defaultValue: "Stash Shelf · %lld items"),
                Int64(stashCount)
            )
            let countLabel = NSTextField.gotooOpticallyCenteredLabel(
                countText,
                font: DesignTokens.fontMedium(11.5),
                textColor: theme.inkPrimary,
                alignment: .left,
                lineBreakMode: .byTruncatingTail
            )
            let countX = iconX + iconW + 4
            countLabel.frame = NSRect(x: countX, y: 0, width: max(60, openStashBtn.frame.minX - countX - 6), height: barH)
            bar.addSubview(countLabel)

            rootView.addSubview(bar)
            y += barH + DesignTokens.scaledDimension(10)
        }

        // 2. Latest Downloads section
        y = addSectionHeader(
            title: GotooL10n.text("menubar.section.latestDownloads", defaultValue: "Latest Downloads"),
            subtitle: GotooL10n.text("menubar.section.latestDownloadsHint", defaultValue: "Drag out or click"),
            atY: y,
            popoverWidth: popoverWidth,
            padX: padX,
            theme: theme
        )

        if downloads.isEmpty {
            y = addEmptyRow(
                text: GotooL10n.text("menubar.downloads.empty", defaultValue: "No completed files in ~/Downloads"),
                atY: y,
                popoverWidth: popoverWidth,
                padX: padX,
                theme: theme
            )
        } else {
            let rowH = max(DesignTokens.minPointerTarget, DesignTokens.scaledRowHeight(30))
            for item in downloads {
                let relTime = MenuBarPopoverService.relativeTimestamp(for: item.date, relativeTo: now)
                let row = MenuBarDownloadRowView(item: item, relativeTime: relTime, width: popoverWidth, height: rowH)
                row.identifier = NSUserInterfaceItemIdentifier("menubar.download.\(item.id)")
                row.frame = NSRect(x: 0, y: y, width: popoverWidth, height: rowH)
                row.onOpen = { [weak self] url in self?.onOpenFile?(url) }
                rootView.addSubview(row)
                y += rowH
            }
        }

        y += 6
        y = addHairlineDivider(atY: y, popoverWidth: popoverWidth, padX: padX, theme: theme)
        y += 6

        // 3. Quick Access section (Pinned Folders + Recent Folders + Workspaces)
        y = addSectionHeader(
            title: GotooL10n.text("menubar.section.quickAccess", defaultValue: "Quick Access"),
            subtitle: nil,
            atY: y,
            popoverWidth: popoverWidth,
            padX: padX,
            theme: theme
        )

        if quickAccess.isEmpty {
            y = addEmptyRow(
                text: GotooL10n.text("menubar.quickAccess.empty", defaultValue: "Pin folders or workspaces in Settings (⌘,)"),
                atY: y,
                popoverWidth: popoverWidth,
                padX: padX,
                theme: theme
            )
        } else {
            let rowH = max(DesignTokens.minPointerTarget, DesignTokens.scaledRowHeight(28))
            let folderHelp = GotooL10n.text("menubar.quickAccess.folderA11yHelp", defaultValue: "Open folder in Gotoo")
            let workspaceHelp = GotooL10n.text("menubar.quickAccess.workspaceA11yHelp", defaultValue: "Switch to workspace in Gotoo")
            for folder in quickAccess.pinnedFolders {
                let row = MenuBarQuickAccessRowView(
                    symbol: "folder.fill",
                    title: folder.name,
                    detail: folder.abbreviatedPath,
                    tooltip: "\(folder.abbreviatedPath) (↵)",
                    accessibilityHelp: folderHelp,
                    width: popoverWidth,
                    height: rowH
                )
                row.identifier = NSUserInterfaceItemIdentifier("menubar.pinned.\(folder.id)")
                row.frame = NSRect(x: 0, y: y, width: popoverWidth, height: rowH)
                row.onActivate = { [weak self] in self?.onOpenFolder?(folder.url) }
                rootView.addSubview(row)
                y += rowH
            }
            for folder in quickAccess.recentFolders {
                let row = MenuBarQuickAccessRowView(
                    symbol: "clock.arrow.circlepath",
                    title: folder.name,
                    detail: GotooL10n.text("menubar.quickAccess.recentBadge", defaultValue: "Recent"),
                    tooltip: "\(folder.abbreviatedPath) (↵)",
                    accessibilityHelp: folderHelp,
                    width: popoverWidth,
                    height: rowH
                )
                row.identifier = NSUserInterfaceItemIdentifier("menubar.recent.\(folder.id)")
                row.frame = NSRect(x: 0, y: y, width: popoverWidth, height: rowH)
                row.onActivate = { [weak self] in self?.onOpenFolder?(folder.url) }
                rootView.addSubview(row)
                y += rowH
            }
            for workspace in quickAccess.workspaces {
                let tabBadge = String(
                    format: GotooL10n.text("menubar.quickAccess.workspaceTabs", defaultValue: "%lld tabs"),
                    Int64(workspace.tabs.count)
                )
                let row = MenuBarQuickAccessRowView(
                    symbol: workspace.iconName,
                    title: workspace.name,
                    detail: tabBadge,
                    tooltip: "\(workspace.name) · \(tabBadge) (↵)",
                    accessibilityHelp: workspaceHelp,
                    width: popoverWidth,
                    height: rowH
                )
                row.identifier = NSUserInterfaceItemIdentifier("menubar.workspace.\(workspace.id.uuidString)")
                row.frame = NSRect(x: 0, y: y, width: popoverWidth, height: rowH)
                row.onActivate = { [weak self] in self?.onActivateWorkspace?(workspace.id) }
                rootView.addSubview(row)
                y += rowH
            }
        }

        y += 6
        y = addHairlineDivider(atY: y, popoverWidth: popoverWidth, padX: padX, theme: theme)

        // 4. Compact Footer
        let openBtn = GotooPillButton(
            title: GotooL10n.text("menubar.footer.openGotoo", defaultValue: "Open Gotoo"),
            symbol: "macwindow",
            style: .neutral,
            tooltip: GotooL10n.text("menubar.footer.openGotooTooltip", defaultValue: "Bring Gotoo window to front (↵)")
        )
        openBtn.identifier = NSUserInterfaceItemIdentifier("menubar.footer.openGotoo")
        openBtn.controlSize = .small
        openBtn.font = DesignTokens.fontMedium(11.5)
        openBtn.sizeToFit()

        let settingsBtn = GotooPillButton(
            title: GotooL10n.text("menubar.footer.settings", defaultValue: "Settings… ⌘,"),
            symbol: "gearshape",
            style: .ghost,
            tooltip: GotooL10n.text("menubar.footer.settingsTooltip", defaultValue: "Configure Menu Bar & Shortcuts (⌘,)")
        )
        settingsBtn.identifier = NSUserInterfaceItemIdentifier("menubar.footer.settings")
        settingsBtn.controlSize = .small
        settingsBtn.font = DesignTokens.fontSmall(11.5)
        settingsBtn.sizeToFit()

        let btnH = max(
            DesignTokens.minPointerTarget,
            ceil(max(openBtn.intrinsicContentSize.height, settingsBtn.intrinsicContentSize.height))
        )
        let footerH = max(DesignTokens.scaledDimension(38), btnH + 12)
        let footer = NSView(frame: NSRect(x: 0, y: y, width: popoverWidth, height: footerH))

        let maxButtonsW = max(120, innerW - 8)
        var openW = max(DesignTokens.scaledDimension(92), ceil(openBtn.frame.width))
        var settingsW = max(DesignTokens.scaledDimension(96), ceil(settingsBtn.frame.width))
        if openW + settingsW > maxButtonsW {
            let ratio = maxButtonsW / (openW + settingsW)
            openW = max(DesignTokens.minPointerTarget, floor(openW * ratio))
            settingsW = max(DesignTokens.minPointerTarget, maxButtonsW - openW)
        }

        openBtn.frame = NSRect(x: padX, y: floor((footerH - btnH) * 0.5), width: openW, height: btnH)
        openBtn.target = self
        openBtn.action = #selector(openGotooClicked)
        footer.addSubview(openBtn)

        settingsBtn.frame = NSRect(x: popoverWidth - padX - settingsW, y: floor((footerH - btnH) * 0.5), width: settingsW, height: btnH)
        settingsBtn.target = self
        settingsBtn.action = #selector(openSettingsClicked)
        footer.addSubview(settingsBtn)

        let hintX = openBtn.frame.maxX + 6
        let hintW = settingsBtn.frame.minX - hintX - 6
        if hintW >= 36 {
            let hintLabel = NSTextField.gotooOpticallyCenteredLabel(
                "Esc",
                font: DesignTokens.fontMonoDigits(10),
                textColor: theme.inkTertiary,
                alignment: .center,
                lineBreakMode: .byClipping
            )
            hintLabel.frame = NSRect(x: hintX, y: 0, width: hintW, height: footerH)
            hintLabel.toolTip = GotooL10n.text("menubar.footer.escHintTooltip", defaultValue: "Press Esc to close popover")
            footer.addSubview(hintLabel)
        }

        rootView.addSubview(footer)
        y += footerH

        let finalSize = NSSize(width: popoverWidth, height: y)
        rootView.frame = NSRect(origin: .zero, size: finalSize)
        preferredContentSize = finalSize

        _ = rebuildKeyViewLoop(
            restoringIdentifier: previousFocus.identifier,
            followingIdentifiers: previousFocus.followingIdentifiers,
            fallbackIndex: previousFocus.index,
            assignFirstResponder: previousFocus.hadFocusInPopover
        )
    }

    private func addSectionHeader(
        title: String,
        subtitle: String?,
        atY y: CGFloat,
        popoverWidth: CGFloat,
        padX: CGFloat,
        theme: ResolvedTheme
    ) -> CGFloat {
        let headerH = DesignTokens.scaledDimension(22)
        let innerW = max(80, popoverWidth - padX * 2)
        let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
            title.uppercased(),
            font: DesignTokens.fontSection(10),
            textColor: theme.inkTertiary,
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        if let subtitle, !subtitle.isEmpty {
            let subLabel = NSTextField.gotooOpticallyCenteredLabel(
                subtitle,
                font: DesignTokens.fontSmall(10),
                textColor: theme.inkTertiary,
                alignment: .right,
                lineBreakMode: .byTruncatingTail
            )
            let subW = min(DesignTokens.scaledDimension(128), floor(innerW * 0.45))
            subLabel.frame = NSRect(x: popoverWidth - padX - subW, y: y, width: subW, height: headerH)
            rootView.addSubview(subLabel)
            titleLabel.frame = NSRect(x: padX, y: y, width: max(60, innerW - subW - 6), height: headerH)
        } else {
            titleLabel.frame = NSRect(x: padX, y: y, width: innerW, height: headerH)
        }
        rootView.addSubview(titleLabel)
        return y + headerH + 2
    }

    private func addEmptyRow(
        text: String,
        atY y: CGFloat,
        popoverWidth: CGFloat,
        padX: CGFloat,
        theme: ResolvedTheme
    ) -> CGFloat {
        let rowH = DesignTokens.scaledRowHeight(26)
        let lbl = NSTextField.gotooOpticallyCenteredLabel(
            text,
            font: DesignTokens.fontSmall(11.5),
            textColor: theme.inkTertiary,
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        lbl.frame = NSRect(x: padX, y: y, width: max(80, popoverWidth - padX * 2), height: rowH)
        rootView.addSubview(lbl)
        return y + rowH
    }

    private func addHairlineDivider(
        atY y: CGFloat,
        popoverWidth: CGFloat,
        padX: CGFloat,
        theme: ResolvedTheme
    ) -> CGFloat {
        let dividerH = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let divider = HairlineView(frame: NSRect(x: padX, y: y, width: max(80, popoverWidth - padX * 2), height: dividerH))
        divider.lineColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        rootView.addSubview(divider)
        return y + dividerH
    }

    @objc private func undoDropClicked() {
        guard let banner = currentDropBanner else { return }
        onUndoDrop?(banner)
    }

    @objc private func dismissDropBannerClicked() {
        onDismissDropBanner?()
    }

    @objc private func openStashClicked() {
        onOpenStashInGotoo?()
    }

    @objc private func openGotooClicked() {
        onOpenGotoo?()
    }

    @objc private func openSettingsClicked() {
        onOpenSettings?()
    }
}

// MARK: - Popover Root View (Keyboard Shortcuts)

@MainActor
private final class MenuBarPopoverRootView: NSView {

    var onEscape: (() -> Void)?
    var onOpenSettingsShortcut: (() -> Void)?

    override var isFlipped: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command && event.charactersIgnoringModifiers == "," {
            onOpenSettingsShortcut?()
            return true
        }
        if event.keyCode == 53 {
            onEscape?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - Draggable Latest Downloads Row

@MainActor
private final class MenuBarDownloadRowView: GotooFocusableView, NSDraggingSource {

    let item: MenuBarDownloadItem
    var onOpen: ((URL) -> Void)?

    private let relativeTime: String
    private var isHovered = false
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false

    override var isFlipped: Bool { true }
    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusRow }
    override var focusRingRect: NSRect { bounds.insetBy(dx: 6, dy: 1) }

    init(item: MenuBarDownloadItem, relativeTime: String, width: CGFloat, height: CGFloat) {
        self.item = item
        self.relativeTime = relativeTime
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let theme = AppState.shared.resolvedTheme
        let padX = DesignTokens.scaledDimension(12)
        self.toolTip = "\(item.name) · \(relativeTime) (↵)"

        let iconSize = min(max(14, height - 8), DesignTokens.scaledDimension(18))
        let fileIcon = NSWorkspace.shared.icon(forFile: item.url.path)
        fileIcon.size = NSSize(width: iconSize, height: iconSize)
        let iconView = NSImageView(frame: NSRect(x: padX, y: floor((height - iconSize) * 0.5), width: iconSize, height: iconSize))
        iconView.image = fileIcon
        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        let timeW = min(DesignTokens.scaledDimension(66), floor(width * 0.32))
        let timeLabel = NSTextField.gotooOpticallyCenteredLabel(
            relativeTime,
            font: DesignTokens.fontMonoDigits(10.5),
            textColor: theme.inkTertiary,
            alignment: .right,
            lineBreakMode: .byTruncatingTail
        )
        timeLabel.frame = NSRect(x: width - padX - timeW, y: 0, width: timeW, height: height)
        addSubview(timeLabel)

        let nameX = padX + iconSize + 6
        let nameLabel = NSTextField.gotooOpticallyCenteredLabel(
            item.name,
            font: DesignTokens.fontBody(12),
            textColor: theme.inkPrimary,
            alignment: .left,
            lineBreakMode: .byTruncatingMiddle
        )
        nameLabel.frame = NSRect(x: nameX, y: 0, width: max(60, timeLabel.frame.minX - nameX - 8), height: height)
        addSubview(nameLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? {
        "\(item.name), \(relativeTime)"
    }

    override func accessibilityHelp() -> String? {
        GotooL10n.text("menubar.downloads.rowA11yHelp", defaultValue: "Open file or drag to another app")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        if isHovered {
            let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow)
            theme.rowHover.setFill()
            bg.fill()
        }
        drawKeyboardFocusRingIfNeeded()
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onOpen?(item.url)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard hypot(pt.x - start.x, pt.y - start.y) > 4 else { return }
        didStartDrag = true

        let dragItem = NSDraggingItem(pasteboardWriter: item.url as NSURL)
        let dragImage = NSWorkspace.shared.icon(forFile: item.url.path)
        dragImage.size = NSSize(width: 28, height: 28)
        dragItem.setDraggingFrame(NSRect(x: pt.x - 14, y: pt.y - 14, width: 28, height: 28), contents: dragImage)
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let started = didStartDrag
        mouseDownPoint = nil
        didStartDrag = false
        guard !started, bounds.contains(pt) else { return }
        onOpen?(item.url)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : [.copy, .move]
    }
}

// MARK: - Quick Access Row (Folder or SavedWorkspace)

@MainActor
private final class MenuBarQuickAccessRowView: GotooFocusableView {

    var onActivate: (() -> Void)?
    private let rowTitle: String
    private let rowDetail: String?
    private let rowHelp: String
    private var isHovered = false

    override var isFlipped: Bool { true }
    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusRow }
    override var focusRingRect: NSRect { bounds.insetBy(dx: 6, dy: 1) }

    init(
        symbol: String,
        title: String,
        detail: String?,
        tooltip: String,
        accessibilityHelp: String,
        width: CGFloat,
        height: CGFloat
    ) {
        self.rowTitle = title
        self.rowDetail = detail
        self.rowHelp = accessibilityHelp
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let theme = AppState.shared.resolvedTheme
        let padX = DesignTokens.scaledDimension(12)
        self.toolTip = tooltip

        let iconW = DesignTokens.scaledDimension(18)
        let icon = GotooCenteredSymbolView(
            symbol: symbol,
            pointSize: 13,
            weight: .medium,
            tintColor: theme.accent
        )
        icon.frame = NSRect(x: padX, y: 0, width: iconW, height: height)
        addSubview(icon)

        var rightEdge = width - padX
        if let detail, !detail.isEmpty {
            let detailW = min(DesignTokens.scaledDimension(94), floor(width * 0.36))
            let detailLabel = NSTextField.gotooOpticallyCenteredLabel(
                detail,
                font: DesignTokens.fontSmall(10.5),
                textColor: theme.inkTertiary,
                alignment: .right,
                lineBreakMode: .byTruncatingMiddle
            )
            detailLabel.frame = NSRect(x: rightEdge - detailW, y: 0, width: detailW, height: height)
            addSubview(detailLabel)
            rightEdge = detailLabel.frame.minX - 8
        }

        let titleX = padX + iconW + 6
        let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
            title,
            font: DesignTokens.fontBody(12),
            textColor: theme.inkPrimary,
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        titleLabel.frame = NSRect(x: titleX, y: 0, width: max(60, rightEdge - titleX), height: height)
        addSubview(titleLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityLabel() -> String? {
        if let rowDetail, !rowDetail.isEmpty {
            return "\(rowTitle), \(rowDetail)"
        }
        return rowTitle
    }

    override func accessibilityHelp() -> String? {
        rowHelp
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        if isHovered {
            let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow)
            theme.rowHover.setFill()
            bg.fill()
        }
        drawKeyboardFocusRingIfNeeded()
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onActivate?()
        return true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt) else { return }
        onActivate?()
    }
}
