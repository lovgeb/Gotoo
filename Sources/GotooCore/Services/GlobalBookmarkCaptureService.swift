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
    private var hudPanel: NSPanel?
    private var hudDismissTask: Task<Void, Never>?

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
    internal var registerHotKeyOverrideForTesting: (() -> Bool)?
    internal private(set) var lastHUDMessageForTesting: String?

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
                symbol: "bookmark.fill",
                appState: appState,
                severity: .success
            )
        }
        return .saved(result.bookmark, source: candidate.source)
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
        symbol: String,
        appState: AppState,
        severity: StatusSeverity
    ) {
        lastHUDMessageForTesting = message
        if isAppActiveProvider() {
            appState.setStatus(message, severity: severity)
            return
        }
        hudDismissTask?.cancel()
        hudPanel?.orderOut(nil)

        let width: CGFloat = 320
        let height: CGFloat = 40
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let panelFrame = NSRect(
            x: round(screenFrame.midX - width / 2),
            y: round(screenFrame.maxY - height - 28),
            width: width,
            height: height
        )

        let panel = NSPanel(
            contentRect: panelFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let theme = AppState.shared.resolvedTheme
        let container = BackgroundView(frame: NSRect(origin: .zero, size: panelFrame.size))
        container.cornerRadius = DesignTokens.radiusPill
        container.backgroundColor = theme.surfaceRaised.withAlphaComponent(0.96)
        container.borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline
        container.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline

        let icon = GotooCenteredSymbolView(symbol: symbol, pointSize: 13, weight: .semibold)
        icon.tintColor = theme.accent
        icon.frame = NSRect(x: 14, y: 0, width: 18, height: height)
        container.addSubview(icon)

        let label = NSTextField.gotooOpticallyCenteredLabel(message, font: DesignTokens.fontSmall(12.5))
        label.textColor = theme.inkPrimary
        label.lineBreakMode = .byTruncatingTail
        label.frame = NSRect(x: 38, y: 0, width: width - 52, height: height)
        container.addSubview(label)

        panel.contentView = container
        panel.orderFrontRegardless()
        hudPanel = panel

        hudDismissTask = Task { @MainActor [weak self, weak panel] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            panel?.orderOut(nil)
            if self?.hudPanel === panel {
                self?.hudPanel = nil
            }
        }
    }
}
