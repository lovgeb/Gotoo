import AppKit
import Foundation

/// Movable, resizable floating `NSPanel` hosting Gotoo's standalone Spacebar Peek preview.
@MainActor
public final class PeekFloatingPanel: AccessibleFloatingPanel {
    public var onHandleKeyEvent: ((NSEvent) -> Bool)?

    public override func keyDown(with event: NSEvent) {
        if onHandleKeyEvent?(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onHandleKeyEvent?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Standalone window controller managing the movable, resizable Spacebar Peek `NSPanel`,
/// sizing mode persistence, screen-bounds clamping, and sibling filmstrip navigation.
@MainActor
public final class PeekWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {
    public private(set) var overlayView: InWindowPeekOverlayView?
    public private(set) var entries: [FileEntry] = []
    public private(set) var currentIndex: Int = 0

    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            overlayView?.announcementService = announcementService
        }
    }

    public var disableLiveQuickLookView: Bool = false {
        didSet {
            overlayView?.disableLiveQuickLookView = disableLiveQuickLookView
        }
    }

    public var materializedLocalURLProvider: ((FileEntry) -> URL?)? {
        didSet {
            overlayView?.materializedLocalURLProvider = materializedLocalURLProvider
        }
    }

    /// Optional override for deterministic screen-bounds clamping in unit tests.
    internal var screenVisibleFrameProviderForTesting: (() -> NSRect)?

    public var isVisible: Bool {
        window?.isVisible == true && overlayView != nil
    }

    public var currentEntry: FileEntry? {
        entries[safe: currentIndex]
    }

    public var sizingMode: PeekSizingMode {
        AppState.shared.settings.peekSizingMode
    }

    public var onSelectionStepped: ((FileEntry) -> Void)?
    public var onOpen: ((FileEntry) -> Void)?
    public var onOpenWithApplication: ((FileEntry, URL) -> Void)?
    public var onOpenInMarkdownEditor: ((URL) -> Void)?
    public var onShare: ((FileEntry, NSView) -> Void)?
    public var onAddToProjectHub: ((FileEntry, UUID) -> Void)?
    public var onCreateProjectHub: (() -> Void)?
    public var onRevealInFinder: ((FileEntry) -> Void)?
    public var onRequestSystemQuickLook: (() -> Void)?
    public var onDismissed: (() -> Void)?

    private let panel: PeekFloatingPanel
    private var isApplyingProgrammaticFrame = false
    private var isDismissing = false

    public init() {
        let initialRect = NSRect(origin: .zero, size: InWindowPeekPolicy.defaultWindowSize)
        let p = PeekFloatingPanel(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = false
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.titlebarAppearsTransparent = true
        p.titleVisibility = .hidden
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        p.minSize = InWindowPeekPolicy.minWindowSize
        p.title = GotooL10n.text("peek.window.a11y.title", defaultValue: "Quick Look Preview")
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        self.panel = p
        super.init(window: p)

        p.delegate = self
        p.onCancelOperation = { [weak self] in
            self?.dismiss()
        }
        p.onHandleKeyEvent = { [weak self] event in
            self?.overlayView?.handleKeyEvent(event) ?? false
        }
        applyTheme()
        registerForThemeUpdates()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func keyViewLoopRoots() -> [NSView] {
        guard let overlayView else { return [] }
        return overlayView.keyViewLoopRootsForContainer
    }

    @discardableResult
    public override func rebuildKeyViewLoop() -> [NSView] {
        guard let overlayView else {
            return super.rebuildKeyViewLoop()
        }
        return overlayView.rebuildKeyViewLoop()
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        overlayView
    }

    // MARK: - Presentation & Lifecycle

    public func present(
        in hostView: NSView,
        selection: [FileEntry],
        folderEntries: [FileEntry],
        initialHexMode: Bool = false
    ) {
        present(
            relativeTo: hostView.window,
            selection: selection,
            folderEntries: folderEntries,
            initialHexMode: initialHexMode
        )
    }

    public func present(
        relativeTo anchorWindow: NSWindow?,
        selection: [FileEntry],
        folderEntries: [FileEntry],
        initialHexMode: Bool = false
    ) {
        let resolved = InWindowPeekPolicy.steppingList(selection: selection, folderEntries: folderEntries)
        guard !resolved.entries.isEmpty else { return }

        entries = resolved.entries
        currentIndex = resolved.initialIndex

        let view = ensureOverlayView()
        view.isStandaloneWindowMode = true
        view.announcementService = announcementService
        view.disableLiveQuickLookView = disableLiveQuickLookView
        view.materializedLocalURLProvider = materializedLocalURLProvider
        view.setSizingMode(sizingMode)
        view.setFilmstripEntries(entries, activeIndex: currentIndex)

        if panel.contentView !== view {
            panel.contentView = view
        }

        let initialEntry = entries[currentIndex]
        panel.title = initialEntry.name
        view.display(entry: initialEntry, index: currentIndex, total: entries.count, preferHexMode: initialHexMode)

        let wasVisible = panel.isVisible
        if !wasVisible {
            panel.captureHostFocus(from: anchorWindow)
        }

        let visibleFrame = resolvedVisibleScreenFrame(anchorWindow: anchorWindow)
        let targetFrame = InWindowPeekPolicy.preferredWindowFrame(
            for: initialEntry,
            contentKind: view.currentContentKind ?? .folder,
            sizingMode: sizingMode,
            savedFrame: AppState.shared.settings.peekWindowFrame,
            currentFrame: wasVisible ? panel.frame : nil,
            anchorFrame: anchorWindow?.frame,
            visibleFrame: visibleFrame,
            chromeHeight: view.currentChromeHeight
        )
        applyPanelFrame(targetFrame, animated: false)

        view.frame = NSRect(origin: .zero, size: panel.contentLayoutRect.size)
        view.autoresizingMask = [.width, .height]
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        view.rebuildKeyViewLoop()

        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
    }

    public func dismiss() {
        guard !isDismissing else { return }
        guard panel.isVisible || !entries.isEmpty else { return }
        isDismissing = true
        defer { isDismissing = false }

        if panel.isVisible && sizingMode == .fixed {
            persistWindowFrame(panel.frame)
        }

        announcementService.cancelPending(for: .inWindowPeek)
        if let view = overlayView {
            view.cancelAllBackgroundTasks()
            view.inlineQuickLookSurfaceForTesting.clear()
        }
        entries = []
        currentIndex = 0
        panel.dismissRestoringFocus()
        onDismissed?()
    }

    @discardableResult
    public func stepPrevious() -> Bool {
        jumpToIndex(currentIndex - 1)
    }

    @discardableResult
    public func stepNext() -> Bool {
        jumpToIndex(currentIndex + 1)
    }

    @discardableResult
    public func jumpToIndex(_ index: Int) -> Bool {
        guard entries.indices.contains(index), index != currentIndex else { return false }
        currentIndex = index
        let entry = entries[index]
        panel.title = entry.name
        overlayView?.display(entry: entry, index: currentIndex, total: entries.count)
        adaptFrameForCurrentEntryIfNeeded(animated: true)
        onSelectionStepped?(entry)
        return true
    }

    public func setSizingMode(_ mode: PeekSizingMode) {
        if AppState.shared.settings.peekSizingMode != mode {
            AppState.shared.updateSettings { settings in
                settings.peekSizingMode = mode
            }
        }
        overlayView?.setSizingMode(mode)
        guard isVisible, let entry = currentEntry, let view = overlayView else { return }
        let visibleFrame = resolvedVisibleScreenFrame(anchorWindow: nil)
        let targetFrame = InWindowPeekPolicy.preferredWindowFrame(
            for: entry,
            contentKind: view.currentContentKind ?? .folder,
            sizingMode: mode,
            savedFrame: AppState.shared.settings.peekWindowFrame,
            currentFrame: mode == .fixed ? nil : panel.frame,
            anchorFrame: panel.frame,
            visibleFrame: visibleFrame,
            chromeHeight: view.currentChromeHeight
        )
        applyPanelFrame(targetFrame, animated: true)
    }

    public func showRemoteDownloadState(for entry: FileEntry, state: InWindowPeekRemoteDownloadState) {
        overlayView?.showRemoteDownloadState(for: entry, state: state)
    }

    public func refreshCurrentEntry(_ entry: FileEntry) {
        guard isVisible, currentEntry?.id == entry.id else { return }
        panel.title = entry.name
        overlayView?.display(entry: entry, index: currentIndex, total: entries.count)
        adaptFrameForCurrentEntryIfNeeded(animated: false)
        overlayView?.needsLayout = true
        overlayView?.layoutSubtreeIfNeeded()
    }

    // MARK: - Theme & Text Scale

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        panel.appearance = theme.appearance
        panel.backgroundColor = theme.surfaceBackground
        overlayView?.applyTheme()
    }

    public func applyTextScale() {
        overlayView?.applyTextScale()
    }

    // MARK: - NSWindowDelegate

    public func windowDidMove(_ notification: Notification) {
        guard !isApplyingProgrammaticFrame, panel.isVisible else { return }
        let visibleFrame = resolvedVisibleScreenFrame(anchorWindow: nil)
        let clamped = InWindowPeekPolicy.clampWindowFrame(panel.frame, to: visibleFrame)
        if !panel.frame.equalTo(clamped) {
            applyPanelFrame(clamped, animated: false)
        }
        persistWindowFrame(panel.frame)
    }

    public func windowDidResize(_ notification: Notification) {
        guard !isApplyingProgrammaticFrame, panel.isVisible else { return }
        persistWindowFrame(panel.frame)
    }

    public func windowWillClose(_ notification: Notification) {
        guard !isDismissing else { return }
        dismiss()
    }

    // MARK: - Private Helpers

    private func adaptFrameForCurrentEntryIfNeeded(animated: Bool) {
        guard sizingMode == .perFile, let entry = currentEntry, let view = overlayView else { return }
        let visibleFrame = resolvedVisibleScreenFrame(anchorWindow: nil)
        let targetFrame = InWindowPeekPolicy.preferredWindowFrame(
            for: entry,
            contentKind: view.currentContentKind ?? .folder,
            sizingMode: .perFile,
            savedFrame: AppState.shared.settings.peekWindowFrame,
            currentFrame: panel.frame,
            anchorFrame: panel.frame,
            visibleFrame: visibleFrame,
            chromeHeight: view.currentChromeHeight
        )
        applyPanelFrame(targetFrame, animated: animated)
    }

    private func applyPanelFrame(_ frame: NSRect, animated: Bool) {
        isApplyingProgrammaticFrame = true
        panel.setFrame(frame, display: true, animate: animated)
        isApplyingProgrammaticFrame = false
    }

    private func persistWindowFrame(_ frame: NSRect) {
        let saved = SavedWindowFrame(rect: frame)
        if AppState.shared.settings.peekWindowFrame != saved {
            AppState.shared.updateSettings { settings in
                settings.peekWindowFrame = saved
            }
        }
    }

    private func resolvedVisibleScreenFrame(anchorWindow: NSWindow?) -> NSRect {
        if let provider = screenVisibleFrameProviderForTesting {
            return provider()
        }
        if let screen = panel.screen ?? anchorWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first {
            return screen.visibleFrame
        }
        return NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func ensureOverlayView() -> InWindowPeekOverlayView {
        if let existing = overlayView {
            return existing
        }
        let view = InWindowPeekOverlayView(frame: NSRect(origin: .zero, size: InWindowPeekPolicy.defaultWindowSize))
        view.isStandaloneWindowMode = true
        view.onDismiss = { [weak self] in
            self?.dismiss()
        }
        view.onStepPrevious = { [weak self] in
            self?.stepPrevious()
        }
        view.onStepNext = { [weak self] in
            self?.stepNext()
        }
        view.onJumpToIndex = { [weak self] index in
            self?.jumpToIndex(index)
        }
        view.onSizingModeChanged = { [weak self] mode in
            self?.setSizingMode(mode)
        }
        view.onOpen = { [weak self] entry in
            self?.onOpen?(entry)
        }
        view.onOpenWithApplication = { [weak self] entry, appURL in
            self?.onOpenWithApplication?(entry, appURL)
        }
        view.onOpenInMarkdownEditor = { [weak self] url in
            self?.onOpenInMarkdownEditor?(url)
        }
        view.onShare = { [weak self] entry, anchor in
            self?.onShare?(entry, anchor)
        }
        view.onAddToProjectHub = { [weak self] entry, hubID in
            self?.onAddToProjectHub?(entry, hubID)
        }
        view.onCreateProjectHub = { [weak self] in
            self?.onCreateProjectHub?()
        }
        view.onRevealInFinder = { [weak self] entry in
            self?.onRevealInFinder?(entry)
        }
        view.onRequestSystemQuickLook = { [weak self] in
            self?.onRequestSystemQuickLook?()
        }
        overlayView = view
        return view
    }
}
