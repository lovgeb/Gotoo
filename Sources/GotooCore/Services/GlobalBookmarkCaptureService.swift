import AppKit
import Carbon.HIToolbox
import Foundation

/// Opt-in global bookmark capture service (`Ctrl+Opt+Cmd+B`) powered by Carbon `RegisterEventHotKey`.
/// Does not require macOS Accessibility or Input Monitoring permissions, and degrades cleanly to
/// clipboard URL capture when Safari Automation permission is unavailable.
@MainActor
public final class GlobalBookmarkCaptureService {
    public static let shared = GlobalBookmarkCaptureService()

    public static let hotKeyDisplayString = "⌃⌥⌘B"
    nonisolated private static let hotKeySignature: OSType = 0x4754_424B  // "GTBK"
    nonisolated private static let hotKeyIDValue: UInt32 = 1

    public struct CapturedLink: Equatable, Sendable {
        public let url: URL
        public let title: String?
        public let source: Source

        public enum Source: Equatable, Sendable {
            case safari
            case clipboard
        }
    }

    public enum CaptureOutcome: Equatable, Sendable {
        case saved(SavedBookmark, source: CapturedLink.Source)
        case duplicate(SavedBookmark, source: CapturedLink.Source)
        case noValidURL
    }

    public private(set) var isRegistered: Bool = false

    nonisolated(unsafe) private var hotKeyRef: EventHotKeyRef?
    nonisolated(unsafe) private var eventHandlerRef: EventHandlerRef?
    private var hudPanel: CaptureTriagePanel?
    private var activeCapturePanelView: BookmarkCapturePanelView?
    private var activeCapturedBookmarkID: UUID?
    private weak var activeCaptureAppState: AppState?
    private var hudDismissTask: Task<Void, Never>?
    private var isEditingNewCollection: Bool = false

    /// Injectable hooks for deterministic unit testing without Carbon or AppleEvents side effects.
    public var frontmostBundleIDProvider: () -> String? = {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }
    public var safariTabProvider: () -> (url: URL, title: String?)? = {
        GlobalBookmarkCaptureService.queryFrontSafariTab()
    }
    public var isAppActiveProvider: () -> Bool = {
        NSApp?.isActive ?? false
    }
    public var menuBarAnchorRectProvider: () -> NSRect? = { nil }
    internal var registerHotKeyOverrideForTesting: (() -> Bool)?
    internal private(set) var lastHUDMessageForTesting: String?
    internal private(set) var isPanelHoveredForTesting: Bool = false
    internal var autoDismissDurationForTesting: Duration = .seconds(3.5)
    internal var activeCapturePanelForTesting: NSPanel? { hudPanel }
    internal var isDismissTimerScheduledForTesting: Bool {
        guard let task = hudDismissTask else { return false }
        return !task.isCancelled
    }

    public init() {}

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    /// Synchronizes Carbon hotkey registration with the opt-in user setting.
    @discardableResult
    public func syncRegistration(enabled: Bool) -> Bool {
        if enabled {
            return register()
        } else {
            unregister()
            return true
        }
    }

    @discardableResult
    public func register() -> Bool {
        guard !isRegistered else { return true }
        if let override = registerHotKeyOverrideForTesting {
            let ok = override()
            isRegistered = ok
            return ok
        }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var handlerRef: EventHandlerRef?
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, _ -> OSStatus in
                guard let eventRef else { return OSStatus(eventNotHandledErr) }
                var incomingID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &incomingID
                )
                guard status == noErr,
                    incomingID.signature == GlobalBookmarkCaptureService.hotKeySignature,
                    incomingID.id == GlobalBookmarkCaptureService.hotKeyIDValue
                else {
                    return OSStatus(eventNotHandledErr)
                }
                Task { @MainActor in
                    GlobalBookmarkCaptureService.shared.handleHotKeyPressed()
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &handlerRef
        )
        guard installStatus == noErr, let handlerRef else {
            return false
        }

        let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: Self.hotKeyIDValue)
        var registeredRef: EventHotKeyRef?
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        let regStatus = RegisterEventHotKey(
            UInt32(kVK_ANSI_B),
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &registeredRef
        )
        guard regStatus == noErr, let registeredRef else {
            RemoveEventHandler(handlerRef)
            return false
        }
        eventHandlerRef = handlerRef
        hotKeyRef = registeredRef
        isRegistered = true
        return true
    }

    public func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        isRegistered = false
    }

    /// Extracts a valid `http` or `https` URL from the given pasteboard.
    public static func extractWebURL(from pasteboard: NSPasteboard = .general) -> URL? {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            for candidate in urls where LinkMetadataService.isSupportedWebURL(candidate) {
                return candidate
            }
        }
        if let rawURL = pasteboard.string(forType: .URL),
            let parsed = parseWebURL(from: rawURL)
        {
            return parsed
        }
        if let rawText = pasteboard.string(forType: .string),
            let parsed = parseWebURL(from: rawText)
        {
            return parsed
        }
        return nil
    }

    /// Parses a single `http` or `https` URL from trimmed or multi-line text.
    public static func parseWebURL(from rawText: String) -> URL? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let direct = URL(string: trimmed), LinkMetadataService.isSupportedWebURL(direct) {
            return direct
        }
        for token in trimmed.components(separatedBy: .whitespacesAndNewlines) {
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: "<>()[]\"',;"))
            if let candidate = URL(string: cleaned), LinkMetadataService.isSupportedWebURL(candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Resolves the best link from frontmost Safari (when permitted) or falls back to the clipboard.
    public func resolveCaptureCandidate(pasteboard: NSPasteboard = .general) -> CapturedLink? {
        if frontmostBundleIDProvider() == "com.apple.Safari",
            let safariTab = safariTabProvider(),
            LinkMetadataService.isSupportedWebURL(safariTab.url)
        {
            return CapturedLink(url: safariTab.url, title: safariTab.title, source: .safari)
        }
        if let clipboardURL = Self.extractWebURL(from: pasteboard) {
            return CapturedLink(url: clipboardURL, title: nil, source: .clipboard)
        }
        return nil
    }

    /// Executes a capture against `appState` without stealing focus from the frontmost application.
    @discardableResult
    public func captureCurrentContext(
        into appState: AppState = .shared,
        pasteboard: NSPasteboard = .general,
        collectionID: UUID? = nil,
        enrichMetadata: Bool = true,
        showHUD: Bool = true
    ) -> CaptureOutcome {
        guard let candidate = resolveCaptureCandidate(pasteboard: pasteboard),
            let result = appState.captureWebBookmark(
                url: candidate.url,
                title: candidate.title,
                collectionID: collectionID,
                enrichMetadata: enrichMetadata
            )
        else {
            let noURLMessage = GotooL10n.text(
                "bookmarks.capture.noURL",
                defaultValue: "No http/https URL found to save"
            )
            if showHUD {
                showNonActivatingConfirmation(
                    message: noURLMessage,
                    symbol: "exclamationmark.circle",
                    appState: appState,
                    severity: .info
                )
            } else if isAppActiveProvider() {
                appState.setStatus(noURLMessage, severity: .info)
            }
            return .noValidURL
        }

        if result.isDuplicate {
            let duplicateMessage = String(
                format: GotooL10n.text("bookmarks.capture.alreadySaved", defaultValue: "Already bookmarked: %@"),
                result.bookmark.displayTitle
            )
            if showHUD {
                showNonActivatingConfirmation(
                    message: duplicateMessage,
                    headerTitle: GotooL10n.text("bookmarks.capture.panelAlreadySaved", defaultValue: "Already Bookmarked"),
                    bookmark: result.bookmark,
                    symbol: "bookmark.fill",
                    appState: appState,
                    severity: .info
                )
            }
            return .duplicate(result.bookmark, source: candidate.source)
        }

        let savedMessage = String(
            format: GotooL10n.text("bookmarks.capture.saved", defaultValue: "Saved to Bookmarks: %@"),
            result.bookmark.displayTitle
        )
        if showHUD {
            showNonActivatingConfirmation(
                message: savedMessage,
                headerTitle: GotooL10n.text("bookmarks.capture.panelSaved", defaultValue: "Saved to Bookmarks"),
                bookmark: result.bookmark,
                symbol: "bookmark.fill",
                appState: appState,
                severity: .success
            )
        }
        return .saved(result.bookmark, source: candidate.source)
    }

    public func dismissCapturePanel() {
        hudDismissTask?.cancel()
        hudDismissTask = nil
        hudPanel?.orderOut(nil)
        hudPanel = nil
        activeCapturePanelView = nil
        activeCapturedBookmarkID = nil
        activeCaptureAppState = nil
        isPanelHoveredForTesting = false
        isEditingNewCollection = false
    }

    public static func computePanelFrame(
        size: NSSize,
        anchorRect: NSRect?,
        screenFrame: NSRect
    ) -> NSRect {
        let margin: CGFloat = 12
        if let anchorRect {
            let rawX = anchorRect.midX - size.width * 0.5
            let minX = screenFrame.minX + margin
            let maxX = max(minX, screenFrame.maxX - size.width - margin)
            let clampedX = round(min(max(rawX, minX), maxX))
            let preferredY = min(anchorRect.minY - size.height - 8, screenFrame.maxY - size.height - 8)
            let clampedY = round(max(screenFrame.minY + margin, preferredY))
            return NSRect(x: clampedX, y: clampedY, width: size.width, height: size.height)
        }
        let x = round(screenFrame.midX - size.width * 0.5)
        let y = round(max(screenFrame.minY + margin, screenFrame.maxY - size.height - 28))
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    internal func setPanelHoveredForTesting(_ hovered: Bool) {
        handlePanelHoverChanged(hovered)
    }

    internal func simulateToggleCollectionInPanelForTesting(_ collectionID: UUID) {
        toggleCollectionInActivePanel(collectionID)
    }

    @discardableResult
    internal func simulateCreateCollectionInPanelForTesting(name: String) -> BookmarkCollection? {
        createCollectionInActivePanel(name: name)
    }

    private func handleHotKeyPressed() {
        _ = captureCurrentContext(into: .shared, pasteboard: .general, collectionID: nil, enrichMetadata: true, showHUD: true)
    }

    private static func queryFrontSafariTab() -> (url: URL, title: String?)? {
        let source = """
            tell application "Safari"
                if (count of documents) > 0 then
                    set tabURL to URL of front document
                    set tabTitle to name of front document
                    return tabURL & linefeed & tabTitle
                end if
            end tell
            """
        guard let script = NSAppleScript(source: source) else { return nil }
        var errorDict: NSDictionary?
        let output = script.executeAndReturnError(&errorDict)
        guard errorDict == nil, let raw = output.stringValue else {
            return nil
        }
        let lines = raw.components(separatedBy: .newlines)
        guard let urlLine = lines.first,
            let url = parseWebURL(from: urlLine)
        else {
            return nil
        }
        let title = lines.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return (url, title.isEmpty ? nil : title)
    }

    private func showNonActivatingConfirmation(
        message: String,
        headerTitle: String? = nil,
        bookmark: SavedBookmark? = nil,
        symbol: String,
        appState: AppState,
        severity: StatusSeverity
    ) {
        lastHUDMessageForTesting = message
        if isAppActiveProvider() {
            appState.setStatus(message, severity: severity)
            return
        }
        dismissCapturePanel()

        let panelWidth: CGFloat = bookmark != nil ? 336 : 320
        let contentView = BookmarkCapturePanelView(
            width: panelWidth,
            headerTitle: headerTitle ?? message,
            bookmark: bookmark,
            collections: appState.settings.bookmarkCollections,
            symbol: symbol,
            statusSummary: bookmark.map { Self.collectionStatusSummary(for: $0, collections: appState.settings.bookmarkCollections) }
        )
        let panelSize = NSSize(width: panelWidth, height: contentView.preferredHeight())

        let anchorRect = appState.settings.menuBarEnabled ? menuBarAnchorRectProvider() : nil
        let screenFrame: NSRect
        if let anchorRect,
            let matchingScreen = NSScreen.screens.first(where: { $0.frame.intersects(anchorRect) })
        {
            screenFrame = matchingScreen.visibleFrame
        } else {
            screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        }
        let panelFrame = Self.computePanelFrame(size: panelSize, anchorRect: anchorRect, screenFrame: screenFrame)

        let panel = CaptureTriagePanel(
            contentRect: panelFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        contentView.frame = NSRect(origin: .zero, size: panelFrame.size)
        contentView.onHoverChanged = { [weak self] hovered in
            self?.handlePanelHoverChanged(hovered)
        }
        contentView.onToggleCollection = { [weak self] collectionID in
            self?.toggleCollectionInActivePanel(collectionID)
        }
        contentView.onCreateCollection = { [weak self] name in
            _ = self?.createCollectionInActivePanel(name: name)
        }
        contentView.onEditingStateChanged = { [weak self] editing in
            self?.handlePanelEditingChanged(editing)
        }
        contentView.onLayoutHeightChanged = { [weak self] newHeight in
            self?.resizeActivePanel(toHeight: newHeight)
        }

        panel.contentView = contentView
        panel.orderFrontRegardless()
        hudPanel = panel
        activeCapturePanelView = contentView
        activeCapturedBookmarkID = bookmark?.id
        activeCaptureAppState = appState

        let duration: Duration = bookmark != nil ? autoDismissDurationForTesting : .seconds(2.2)
        schedulePanelDismiss(after: duration)
    }

    private func handlePanelHoverChanged(_ hovered: Bool) {
        isPanelHoveredForTesting = hovered
        if hovered {
            hudDismissTask?.cancel()
            hudDismissTask = nil
        } else if !isEditingNewCollection {
            let duration: Duration = activeCapturedBookmarkID != nil ? autoDismissDurationForTesting : .seconds(2.2)
            schedulePanelDismiss(after: duration)
        }
    }

    private func handlePanelEditingChanged(_ editing: Bool) {
        isEditingNewCollection = editing
        hudPanel?.allowsKeyInput = editing
        if editing {
            hudDismissTask?.cancel()
            hudDismissTask = nil
            hudPanel?.makeKey()
        } else if !isPanelHoveredForTesting {
            schedulePanelDismiss(after: autoDismissDurationForTesting)
        }
    }

    private func toggleCollectionInActivePanel(_ collectionID: UUID) {
        guard let appState = activeCaptureAppState,
            let bookmarkID = activeCapturedBookmarkID
        else { return }
        _ = appState.toggleBookmarkCollection(id: bookmarkID, collectionID: collectionID)
        refreshActivePanelContent()
    }

    @discardableResult
    private func createCollectionInActivePanel(name: String) -> BookmarkCollection? {
        guard let appState = activeCaptureAppState,
            let bookmarkID = activeCapturedBookmarkID
        else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let created = appState.createBookmarkCollection(name: trimmed)
        _ = appState.toggleBookmarkCollection(id: bookmarkID, collectionID: created.id)
        isEditingNewCollection = false
        hudPanel?.allowsKeyInput = false
        refreshActivePanelContent()
        return created
    }

    private func refreshActivePanelContent() {
        guard let appState = activeCaptureAppState,
            let bookmarkID = activeCapturedBookmarkID,
            let updatedBookmark = appState.settings.bookmarks.first(where: { $0.id == bookmarkID }),
            let contentView = activeCapturePanelView
        else { return }
        let collections = appState.settings.bookmarkCollections
        let summary = Self.collectionStatusSummary(for: updatedBookmark, collections: collections)
        contentView.update(bookmark: updatedBookmark, collections: collections, statusSummary: summary)
        resizeActivePanel(toHeight: contentView.preferredHeight())
    }

    private func resizeActivePanel(toHeight newHeight: CGFloat) {
        guard let panel = hudPanel, let contentView = activeCapturePanelView else { return }
        let roundedHeight = ceil(newHeight)
        guard abs(panel.frame.height - roundedHeight) > 0.5 else { return }
        let topY = panel.frame.maxY
        let newFrame = NSRect(
            x: panel.frame.origin.x,
            y: round(topY - roundedHeight),
            width: panel.frame.width,
            height: roundedHeight
        )
        panel.setFrame(newFrame, display: true)
        contentView.frame = NSRect(origin: .zero, size: newFrame.size)
        contentView.needsLayout = true
    }

    private func schedulePanelDismiss(after duration: Duration) {
        hudDismissTask?.cancel()
        guard let panel = hudPanel else {
            hudDismissTask = nil
            return
        }
        hudDismissTask = Task { @MainActor [weak self, weak panel] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            guard let self, self.hudPanel === panel, !self.isPanelHoveredForTesting, !self.isEditingNewCollection else {
                return
            }
            self.dismissCapturePanel()
        }
    }

    private static func collectionStatusSummary(for bookmark: SavedBookmark, collections: [BookmarkCollection]) -> String {
        let matchedNames = bookmark.collectionIDs.compactMap { id in
            collections.first(where: { $0.id == id })?.name
        }
        if matchedNames.isEmpty {
            return GotooL10n.text("bookmarks.capture.statusUnsorted", defaultValue: "Unsorted")
        }
        if matchedNames.count == 1, let name = matchedNames.first {
            return String(
                format: GotooL10n.text("bookmarks.capture.statusSingleCollection", defaultValue: "In %@"),
                name
            )
        }
        return String(
            format: GotooL10n.text("bookmarks.capture.statusMultipleCollections", defaultValue: "In %lld collections"),
            Int64(matchedNames.count)
        )
    }
}

@MainActor
private final class CaptureTriagePanel: NSPanel {
    var allowsKeyInput: Bool = false

    override var canBecomeKey: Bool { allowsKeyInput }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class BookmarkCapturePanelView: NSView, NSTextFieldDelegate {
    var onHoverChanged: ((Bool) -> Void)?
    var onToggleCollection: ((UUID) -> Void)?
    var onCreateCollection: ((String) -> Void)?
    var onEditingStateChanged: ((Bool) -> Void)?
    var onLayoutHeightChanged: ((CGFloat) -> Void)?

    private let panelWidth: CGFloat
    private var bookmark: SavedBookmark?
    private var collections: [BookmarkCollection]
    private var isCreatingCollection: Bool = false
    private var hoverTrackingArea: NSTrackingArea?

    private let backgroundView = BackgroundView(frame: .zero)
    private let iconView: GotooCenteredSymbolView
    private let headerLabel: NSTextField
    private let statusLabel: NSTextField
    private let bookmarkTitleLabel: NSTextField
    private let pillsContainer = FlippedView(frame: .zero)
    private var collectionButtons: [(id: UUID, button: GotooPillButton)] = []
    private let newCollectionBtn: GotooPillButton

    private let inlineCreateContainer = BackgroundView(frame: .zero)
    private let inlineNameField = GotooFocusAwareTextField(frame: .zero)
    private let inlineConfirmBtn: GotooPillButton
    private let inlineCancelBtn: GotooPillButton

    override var isFlipped: Bool { true }

    init(
        width: CGFloat,
        headerTitle: String,
        bookmark: SavedBookmark?,
        collections: [BookmarkCollection],
        symbol: String,
        statusSummary: String?
    ) {
        self.panelWidth = width
        self.bookmark = bookmark
        self.collections = collections
        self.iconView = GotooCenteredSymbolView(symbol: symbol, pointSize: 13.5, weight: .semibold)
        self.headerLabel = NSTextField.gotooOpticallyCenteredLabel(
            headerTitle,
            font: DesignTokens.fontMedium(12)
        )
        self.statusLabel = NSTextField.gotooOpticallyCenteredLabel(
            statusSummary ?? "",
            font: DesignTokens.fontSmall(11),
            alignment: .right
        )
        self.bookmarkTitleLabel = NSTextField.gotooOpticallyCenteredLabel(
            bookmark?.displayTitle ?? "",
            font: DesignTokens.fontSmall(12)
        )
        self.newCollectionBtn = GotooPillButton(
            title: GotooL10n.text("bookmarks.capture.newCollection", defaultValue: "New Collection"),
            symbol: "plus",
            style: .ghost,
            tooltip: GotooL10n.text("bookmarks.capture.newCollection.tooltip", defaultValue: "Create a collection and assign this bookmark")
        )
        self.inlineConfirmBtn = GotooPillButton(
            title: GotooL10n.text("common.add", defaultValue: "Add"),
            symbol: nil,
            style: .accent,
            tooltip: GotooL10n.text("bookmarks.capture.createCollectionTooltip", defaultValue: "Create collection and assign bookmark")
        )
        self.inlineCancelBtn = GotooPillButton(
            title: "",
            symbol: "xmark",
            style: .ghost,
            compactIconOnly: true,
            tooltip: GotooL10n.text("common.cancel", defaultValue: "Cancel")
        )
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        wantsLayer = true

        let theme = AppState.shared.resolvedTheme
        backgroundView.cornerRadius = bookmark != nil ? DesignTokens.radiusPanel : DesignTokens.radiusPill
        backgroundView.backgroundColor = theme.surfaceRaised.withAlphaComponent(0.96)
        backgroundView.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        backgroundView.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        addSubview(backgroundView)

        iconView.tintColor = theme.accent
        backgroundView.addSubview(iconView)

        headerLabel.textColor = theme.inkPrimary
        headerLabel.lineBreakMode = .byTruncatingTail
        backgroundView.addSubview(headerLabel)

        statusLabel.textColor = theme.inkSecondary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.isHidden = (bookmark == nil)
        backgroundView.addSubview(statusLabel)

        bookmarkTitleLabel.textColor = theme.inkSecondary
        bookmarkTitleLabel.lineBreakMode = .byTruncatingTail
        bookmarkTitleLabel.isHidden = (bookmark == nil)
        backgroundView.addSubview(bookmarkTitleLabel)

        pillsContainer.isHidden = (bookmark == nil)
        backgroundView.addSubview(pillsContainer)

        newCollectionBtn.controlSize = .small
        newCollectionBtn.font = DesignTokens.fontMedium(11)
        newCollectionBtn.target = self
        newCollectionBtn.action = #selector(handleNewCollectionClicked)
        newCollectionBtn.setAccessibilityLabel(
            GotooL10n.text("bookmarks.capture.newCollection", defaultValue: "New Collection")
        )

        inlineCreateContainer.cornerRadius = DesignTokens.radiusControl
        inlineCreateContainer.backgroundColor = theme.controlBg
        inlineCreateContainer.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        inlineCreateContainer.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        inlineCreateContainer.isHidden = true
        backgroundView.addSubview(inlineCreateContainer)

        inlineNameField.font = DesignTokens.fontSmall(12)
        inlineNameField.placeholderString = GotooL10n.text(
            "bookmarks.capture.newCollectionPlaceholder",
            defaultValue: "Collection name…"
        )
        inlineNameField.setAccessibilityLabel(
            GotooL10n.text("bookmarks.capture.newCollectionPlaceholder", defaultValue: "Collection name…")
        )
        inlineNameField.delegate = self
        inlineCreateContainer.addSubview(inlineNameField)

        inlineConfirmBtn.controlSize = .small
        inlineConfirmBtn.font = DesignTokens.fontMedium(11)
        inlineConfirmBtn.target = self
        inlineConfirmBtn.action = #selector(handleConfirmNewCollection)
        inlineConfirmBtn.setAccessibilityLabel(GotooL10n.text("common.add", defaultValue: "Add"))
        inlineCreateContainer.addSubview(inlineConfirmBtn)

        inlineCancelBtn.controlSize = .small
        inlineCancelBtn.symbolPointSize = 10.5
        inlineCancelBtn.target = self
        inlineCancelBtn.action = #selector(handleCancelNewCollection)
        inlineCancelBtn.setAccessibilityLabel(GotooL10n.text("common.cancel", defaultValue: "Cancel"))
        inlineCreateContainer.addSubview(inlineCancelBtn)

        rebuildCollectionPills()
    }

    func update(bookmark: SavedBookmark, collections: [BookmarkCollection], statusSummary: String) {
        self.bookmark = bookmark
        self.collections = collections
        self.isCreatingCollection = false
        self.inlineNameField.stringValue = ""
        self.inlineCreateContainer.isHidden = true
        self.bookmarkTitleLabel.stringValue = bookmark.displayTitle
        self.statusLabel.stringValue = statusSummary
        rebuildCollectionPills()
        needsLayout = true
    }

    private func rebuildCollectionPills() {
        for entry in collectionButtons {
            entry.button.removeFromSuperview()
        }
        collectionButtons.removeAll()
        newCollectionBtn.removeFromSuperview()

        guard let bookmark else { return }
        for (index, col) in collections.enumerated() {
            let isMember = bookmark.belongsToCollection(col.id)
            let pill = GotooPillButton(
                title: col.name,
                symbol: isMember ? "checkmark" : col.iconName,
                style: isMember ? .accent : .neutral,
                tooltip: col.name,
                isToggleable: true
            )
            pill.controlSize = .small
            pill.font = DesignTokens.fontMedium(11)
            pill.isToggledOn = isMember
            pill.tag = index
            pill.target = self
            pill.action = #selector(handleCollectionPillClicked(_:))
            pill.setAccessibilityLabel(col.name)
            pillsContainer.addSubview(pill)
            collectionButtons.append((col.id, pill))
        }
        pillsContainer.addSubview(newCollectionBtn)
    }

    func preferredHeight() -> CGFloat {
        guard bookmark != nil else { return 40 }
        let padX: CGFloat = 12
        let innerW = panelWidth - padX * 2
        let pillsHeight = layoutPills(inWidth: innerW, applyFrames: false)
        var total: CGFloat = 10  // top padding
        total += 20  // header row
        total += 4
        total += 18  // bookmark title row
        total += 8
        total += pillsHeight
        if isCreatingCollection {
            total += 8 + 30
        }
        total += 10  // bottom padding
        return total
    }

    @discardableResult
    private func layoutPills(inWidth width: CGFloat, applyFrames: Bool) -> CGFloat {
        let pillH: CGFloat = 24
        let gapX: CGFloat = 6
        let gapY: CGFloat = 6
        var x: CGFloat = 0
        var y: CGFloat = 0

        let allButtons: [GotooPillButton] = collectionButtons.map(\.button) + [newCollectionBtn]
        for button in allButtons {
            let bw = min(width, max(48, ceil(button.fittingSize.width)))
            if x > 0 && x + bw > width {
                x = 0
                y += pillH + gapY
            }
            if applyFrames {
                button.frame = NSRect(x: x, y: y, width: bw, height: pillH)
            }
            x += bw + gapX
        }
        return y + pillH
    }

    override func layout() {
        super.layout()
        backgroundView.frame = bounds
        let w = bounds.width
        let h = bounds.height
        guard w > 0, h > 0 else { return }

        guard bookmark != nil else {
            iconView.frame = NSRect(x: 14, y: 0, width: 18, height: h)
            headerLabel.frame = NSRect(x: 38, y: 0, width: max(40, w - 52), height: h)
            return
        }

        let padX: CGFloat = 12
        let innerW = max(120, w - padX * 2)
        var y: CGFloat = 10

        let headerH: CGFloat = 20
        iconView.frame = NSRect(x: padX, y: y, width: 16, height: headerH)
        let statusW = min(130, max(54, ceil(statusLabel.intrinsicContentSize.width) + 6))
        statusLabel.frame = NSRect(x: w - padX - statusW, y: y, width: statusW, height: headerH)
        let headerX = padX + 20
        headerLabel.frame = NSRect(x: headerX, y: y, width: max(40, statusLabel.frame.minX - headerX - 6), height: headerH)
        y += headerH + 4

        let titleH: CGFloat = 18
        bookmarkTitleLabel.frame = NSRect(x: padX, y: y, width: innerW, height: titleH)
        y += titleH + 8

        let pillsH = layoutPills(inWidth: innerW, applyFrames: true)
        pillsContainer.frame = NSRect(x: padX, y: y, width: innerW, height: pillsH)
        y += pillsH

        if isCreatingCollection {
            y += 8
            let rowH: CGFloat = 30
            inlineCreateContainer.frame = NSRect(x: padX, y: y, width: innerW, height: rowH)
            let cancelW: CGFloat = 24
            let confirmW = max(44, ceil(inlineConfirmBtn.fittingSize.width))
            let btnH: CGFloat = 22
            let btnY = floor((rowH - btnH) * 0.5)
            inlineCancelBtn.frame = NSRect(x: innerW - cancelW - 4, y: btnY, width: cancelW, height: btnH)
            inlineConfirmBtn.frame = NSRect(x: inlineCancelBtn.frame.minX - confirmW - 4, y: btnY, width: confirmW, height: btnH)
            inlineNameField.frame = NSRect(x: 8, y: 0, width: max(40, inlineConfirmBtn.frame.minX - 14), height: rowH)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    @objc private func handleCollectionPillClicked(_ sender: GotooPillButton) {
        guard sender.tag >= 0, sender.tag < collectionButtons.count else { return }
        onToggleCollection?(collectionButtons[sender.tag].id)
    }

    @objc private func handleNewCollectionClicked() {
        isCreatingCollection = true
        inlineCreateContainer.isHidden = false
        onEditingStateChanged?(true)
        onLayoutHeightChanged?(preferredHeight())
        needsLayout = true
        window?.makeFirstResponder(inlineNameField)
    }

    @objc private func handleConfirmNewCollection() {
        let trimmed = inlineNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            handleCancelNewCollection()
            return
        }
        onCreateCollection?(trimmed)
    }

    @objc private func handleCancelNewCollection() {
        isCreatingCollection = false
        inlineNameField.stringValue = ""
        inlineCreateContainer.isHidden = true
        onEditingStateChanged?(false)
        onLayoutHeightChanged?(preferredHeight())
        needsLayout = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === inlineNameField else { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            handleConfirmNewCollection()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            handleCancelNewCollection()
            return true
        }
        return false
    }
}
