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

    public init(appState: AppState = .shared) {
        self.appState = appState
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
    }

    public func closePopover() {
        popover?.performClose(nil)
    }

    public func popoverDidClose(_ notification: Notification) {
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
        return banner
    }

    private func attachStatusItemIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let symbol = NSImage(
                systemSymbolName: "square.stack.3d.up.fill",
                accessibilityDescription: GotooL10n.text("menubar.statusItem.a11yLabel", defaultValue: "Gotoo Menu Bar")
            )
            symbol?.isTemplate = true
            button.image = symbol
            button.toolTip = GotooL10n.text(
                "menubar.statusItem.tooltip",
                defaultValue: "Gotoo Quick Access — Click to open or drop files to stage in Stash Shelf"
            )

            let dropView = MenuBarStatusDropView(frame: button.bounds)
            dropView.autoresizingMask = [.width, .height]
            dropView.onClick = { [weak self] in
                self?.togglePopover()
            }
            dropView.onDropFiles = { [weak self] urls in
                self?.handleDroppedFileURLs(urls, openPopoverOnResult: true)
            }
            button.addSubview(dropView)
            statusDropView = dropView
        }
        statusItem = item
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
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {
        onClick?()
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
internal final class MenuBarPopoverViewController: NSViewController {

    var onOpenFile: ((URL) -> Void)?
    var onOpenFolder: ((URL) -> Void)?
    var onActivateWorkspace: ((UUID) -> Void)?
    var onUndoDrop: ((MenuBarStashDropBanner) -> Void)?
    var onDismissDropBanner: (() -> Void)?
    var onOpenStashInGotoo: (() -> Void)?
    var onOpenGotoo: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onCloseRequested: (() -> Void)?

    private let appState: AppState
    private let popoverWidth: CGFloat = 324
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
        reloadContent(dropBanner: nil)
    }

    func reloadContent(dropBanner: MenuBarStashDropBanner?) {
        currentDropBanner = dropBanner
        let theme = appState.resolvedTheme
        let downloads = MenuBarPopoverService.recentDownloads()
        let quickAccess = MenuBarPopoverService.quickAccessSnapshot(from: appState.settings)
        let stashCount = appState.stashItems.count
        let now = Date()

        rootView.subviews.forEach { $0.removeFromSuperview() }
        rootView.appearance = theme.appearance

        var y: CGFloat = 10
        let padX: CGFloat = 12
        let innerW = popoverWidth - padX * 2

        // 1. Drop confirmation banner (when a drop just happened)
        if let banner = dropBanner {
            let bannerH: CGFloat = 46
            let card = NSView(frame: NSRect(x: padX, y: y, width: innerW, height: bannerH))
            card.wantsLayer = true
            card.layer?.backgroundColor = theme.accentSoft.cgColor
            card.layer?.cornerRadius = DesignTokens.radiusControl
            card.layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            card.layer?.borderColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).cgColor

            let icon = GotooCenteredSymbolView(
                symbol: "checkmark.circle.fill",
                pointSize: 13.5,
                weight: .semibold,
                tintColor: theme.accent
            )
            icon.frame = NSRect(x: 10, y: 0, width: 18, height: bannerH)
            card.addSubview(icon)

            let undoBtn = GotooPillButton(
                title: GotooL10n.text("menubar.drop.undo", defaultValue: "Undo"),
                symbol: "arrow.uturn.backward",
                style: .neutral,
                tooltip: GotooL10n.text("menubar.drop.undoTooltip", defaultValue: "Remove the dropped items from Stash Shelf")
            )
            undoBtn.controlSize = .small
            undoBtn.font = DesignTokens.fontMedium(11)
            undoBtn.sizeToFit()
            let undoW = max(62, undoBtn.frame.width)
            let undoH: CGFloat = 24
            undoBtn.frame = NSRect(x: innerW - undoW - 8, y: floor((bannerH - undoH) * 0.5), width: undoW, height: undoH)
            undoBtn.target = self
            undoBtn.action = #selector(undoDropClicked)
            undoBtn.isEnabled = !banner.addedEntryIDs.isEmpty
            card.addSubview(undoBtn)

            let bannerText: String
            if banner.stagedCount > 0 && banner.skippedIncompleteCount > 0 {
                bannerText = String(
                    format: GotooL10n.text("menubar.drop.addedAndSkipped", defaultValue: "Staged %lld · skipped %lld downloading"),
                    Int64(banner.stagedCount),
                    Int64(banner.skippedIncompleteCount)
                )
            } else if banner.stagedCount > 0 {
                bannerText = String(
                    format: GotooL10n.text("menubar.drop.addedCount", defaultValue: "Added %lld item(s) to Stash"),
                    Int64(banner.stagedCount)
                )
            } else {
                bannerText = GotooL10n.text("menubar.drop.skippedOnly", defaultValue: "Skipped incomplete download(s)")
            }

            let labelX: CGFloat = 32
            let labelW = max(80, undoBtn.frame.minX - labelX - 8)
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
            y += bannerH + 8
        }

        // Active Stash Shelf summary bar
        if stashCount > 0 || dropBanner != nil {
            let barH: CGFloat = 32
            let bar = NSView(frame: NSRect(x: padX, y: y, width: innerW, height: barH))
            bar.wantsLayer = true
            bar.layer?.backgroundColor = theme.controlBg.cgColor
            bar.layer?.cornerRadius = DesignTokens.radiusControl
            bar.layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            bar.layer?.borderColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).cgColor

            let stashIcon = GotooCenteredSymbolView(
                symbol: "tray.and.arrow.down.fill",
                pointSize: 12,
                weight: .medium,
                tintColor: theme.accent
            )
            stashIcon.frame = NSRect(x: 10, y: 0, width: 16, height: barH)
            bar.addSubview(stashIcon)

            let openStashBtn = GotooPillButton(
                title: GotooL10n.text("menubar.stash.openInGotoo", defaultValue: "Open in Gotoo"),
                style: .accent,
                tooltip: GotooL10n.text("menubar.stash.openInGotooTooltip", defaultValue: "Open Stash Shelf in Gotoo")
            )
            openStashBtn.controlSize = .small
            openStashBtn.font = DesignTokens.fontMedium(11)
            openStashBtn.sizeToFit()
            let btnW = max(88, openStashBtn.frame.width)
            let btnH: CGFloat = 22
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
            countLabel.frame = NSRect(x: 30, y: 0, width: max(80, openStashBtn.frame.minX - 36), height: barH)
            bar.addSubview(countLabel)

            rootView.addSubview(bar)
            y += barH + 10
        }

        // 2. Latest Downloads section
        y = addSectionHeader(
            title: GotooL10n.text("menubar.section.latestDownloads", defaultValue: "Latest Downloads"),
            subtitle: GotooL10n.text("menubar.section.latestDownloadsHint", defaultValue: "Drag out or click"),
            atY: y,
            theme: theme
        )

        if downloads.isEmpty {
            y = addEmptyRow(
                text: GotooL10n.text("menubar.downloads.empty", defaultValue: "No completed files in ~/Downloads"),
                atY: y,
                theme: theme
            )
        } else {
            let rowH: CGFloat = 30
            for item in downloads {
                let relTime = MenuBarPopoverService.relativeTimestamp(for: item.date, relativeTo: now)
                let row = MenuBarDownloadRowView(item: item, relativeTime: relTime, width: popoverWidth, height: rowH)
                row.frame = NSRect(x: 0, y: y, width: popoverWidth, height: rowH)
                row.onOpen = { [weak self] url in self?.onOpenFile?(url) }
                rootView.addSubview(row)
                y += rowH
            }
        }

        y += 6
        y = addHairlineDivider(atY: y, theme: theme)
        y += 6

        // 3. Quick Access section (Pinned Folders + Recent Folders + Workspaces)
        y = addSectionHeader(
            title: GotooL10n.text("menubar.section.quickAccess", defaultValue: "Quick Access"),
            subtitle: nil,
            atY: y,
            theme: theme
        )

        if quickAccess.isEmpty {
            y = addEmptyRow(
                text: GotooL10n.text("menubar.quickAccess.empty", defaultValue: "Pin folders or workspaces in Settings (⌘,)"),
                atY: y,
                theme: theme
            )
        } else {
            let rowH: CGFloat = 28
            for folder in quickAccess.pinnedFolders {
                let row = MenuBarQuickAccessRowView(
                    symbol: "folder.fill",
                    title: folder.name,
                    detail: folder.abbreviatedPath,
                    tooltip: "\(folder.abbreviatedPath) (↵)",
                    width: popoverWidth,
                    height: rowH
                )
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
                    width: popoverWidth,
                    height: rowH
                )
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
                    width: popoverWidth,
                    height: rowH
                )
                row.frame = NSRect(x: 0, y: y, width: popoverWidth, height: rowH)
                row.onActivate = { [weak self] in self?.onActivateWorkspace?(workspace.id) }
                rootView.addSubview(row)
                y += rowH
            }
        }

        y += 6
        y = addHairlineDivider(atY: y, theme: theme)

        // 4. Compact Footer
        let footerH: CGFloat = 38
        let footer = NSView(frame: NSRect(x: 0, y: y, width: popoverWidth, height: footerH))

        let openBtn = GotooPillButton(
            title: GotooL10n.text("menubar.footer.openGotoo", defaultValue: "Open Gotoo"),
            symbol: "macwindow",
            style: .neutral,
            tooltip: GotooL10n.text("menubar.footer.openGotooTooltip", defaultValue: "Bring Gotoo window to front (↵)")
        )
        openBtn.controlSize = .small
        openBtn.font = DesignTokens.fontMedium(11.5)
        openBtn.sizeToFit()
        let openW = max(92, openBtn.frame.width)
        let btnH: CGFloat = 24
        openBtn.frame = NSRect(x: padX, y: floor((footerH - btnH) * 0.5), width: openW, height: btnH)
        openBtn.target = self
        openBtn.action = #selector(openGotooClicked)
        footer.addSubview(openBtn)

        let settingsBtn = GotooPillButton(
            title: GotooL10n.text("menubar.footer.settings", defaultValue: "Settings… ⌘,"),
            symbol: "gearshape",
            style: .ghost,
            tooltip: GotooL10n.text("menubar.footer.settingsTooltip", defaultValue: "Configure Menu Bar & Shortcuts (⌘,)")
        )
        settingsBtn.controlSize = .small
        settingsBtn.font = DesignTokens.fontSmall(11.5)
        settingsBtn.sizeToFit()
        let settingsW = max(96, settingsBtn.frame.width)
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
    }

    private func addSectionHeader(title: String, subtitle: String?, atY y: CGFloat, theme: ResolvedTheme) -> CGFloat {
        let headerH: CGFloat = 22
        let padX: CGFloat = 12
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
            let subW: CGFloat = 128
            subLabel.frame = NSRect(x: popoverWidth - padX - subW, y: y, width: subW, height: headerH)
            rootView.addSubview(subLabel)
            titleLabel.frame = NSRect(x: padX, y: y, width: popoverWidth - padX * 2 - subW - 6, height: headerH)
        } else {
            titleLabel.frame = NSRect(x: padX, y: y, width: popoverWidth - padX * 2, height: headerH)
        }
        rootView.addSubview(titleLabel)
        return y + headerH + 2
    }

    private func addEmptyRow(text: String, atY y: CGFloat, theme: ResolvedTheme) -> CGFloat {
        let rowH: CGFloat = 26
        let lbl = NSTextField.gotooOpticallyCenteredLabel(
            text,
            font: DesignTokens.fontSmall(11.5),
            textColor: theme.inkTertiary,
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        lbl.frame = NSRect(x: 12, y: y, width: popoverWidth - 24, height: rowH)
        rootView.addSubview(lbl)
        return y + rowH
    }

    private func addHairlineDivider(atY y: CGFloat, theme: ResolvedTheme) -> CGFloat {
        let dividerH = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let divider = HairlineView(frame: NSRect(x: 12, y: y, width: popoverWidth - 24, height: dividerH))
        divider.lineColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        rootView.addSubview(divider)
        return y + dividerH
    }

    @objc private func undoDropClicked() {
        guard let banner = currentDropBanner else { return }
        onUndoDrop?(banner)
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

    private var isHovered = false
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false

    override var isFlipped: Bool { true }
    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusRow }
    override var focusRingRect: NSRect { bounds.insetBy(dx: 6, dy: 1) }

    init(item: MenuBarDownloadItem, relativeTime: String, width: CGFloat, height: CGFloat) {
        self.item = item
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let theme = AppState.shared.resolvedTheme
        self.toolTip = "\(item.name) · \(relativeTime) (↵)"

        let iconSize: CGFloat = 18
        let fileIcon = NSWorkspace.shared.icon(forFile: item.url.path)
        fileIcon.size = NSSize(width: iconSize, height: iconSize)
        let iconView = NSImageView(frame: NSRect(x: 12, y: floor((height - iconSize) * 0.5), width: iconSize, height: iconSize))
        iconView.image = fileIcon
        iconView.imageScaling = .scaleProportionallyDown
        addSubview(iconView)

        let timeW: CGFloat = 66
        let timeLabel = NSTextField.gotooOpticallyCenteredLabel(
            relativeTime,
            font: DesignTokens.fontMonoDigits(10.5),
            textColor: theme.inkTertiary,
            alignment: .right,
            lineBreakMode: .byTruncatingTail
        )
        timeLabel.frame = NSRect(x: width - 12 - timeW, y: 0, width: timeW, height: height)
        addSubview(timeLabel)

        let nameX: CGFloat = 36
        let nameLabel = NSTextField.gotooOpticallyCenteredLabel(
            item.name,
            font: DesignTokens.fontBody(12),
            textColor: theme.inkPrimary,
            alignment: .left,
            lineBreakMode: .byTruncatingMiddle
        )
        nameLabel.frame = NSRect(x: nameX, y: 0, width: max(80, timeLabel.frame.minX - nameX - 8), height: height)
        addSubview(nameLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
    private var isHovered = false

    override var isFlipped: Bool { true }
    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusRow }
    override var focusRingRect: NSRect { bounds.insetBy(dx: 6, dy: 1) }

    init(symbol: String, title: String, detail: String?, tooltip: String, width: CGFloat, height: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))

        let theme = AppState.shared.resolvedTheme
        self.toolTip = tooltip

        let icon = GotooCenteredSymbolView(
            symbol: symbol,
            pointSize: 13,
            weight: .medium,
            tintColor: theme.accent
        )
        icon.frame = NSRect(x: 12, y: 0, width: 18, height: height)
        addSubview(icon)

        var rightEdge = width - 12
        if let detail, !detail.isEmpty {
            let detailW: CGFloat = 94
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

        let titleX: CGFloat = 36
        let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
            title,
            font: DesignTokens.fontBody(12),
            textColor: theme.inkPrimary,
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        titleLabel.frame = NSRect(x: titleX, y: 0, width: max(80, rightEdge - titleX), height: height)
        addSubview(titleLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
