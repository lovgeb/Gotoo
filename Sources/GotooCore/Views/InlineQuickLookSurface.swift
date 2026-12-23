import AppKit
import Quartz

/// Reusable inline Quick Look surface hosting `QLPreviewView` with materialized cloud URL resolution,
/// high-resolution thumbnail fallback, text snippet fallback, non-focus-stealing key forwarding,
/// and a shared `disableLiveQuickLookView` gate for headless tests.
@MainActor
public final class InlineQuickLookSurface: NSView {

    public enum DisplayMode: Equatable, Sendable {
        case empty
        case thumbnail
        case textSnippet
        case liveQuickLook
    }

    /// Headless snapshot/unit-test gate to avoid instantiating live `QLPreviewView` instances.
    public var disableLiveQuickLookView: Bool = false {
        didSet {
            guard disableLiveQuickLookView != oldValue else { return }
            if disableLiveQuickLookView {
                teardownLiveQuickLookIfActive()
            } else if let entry = currentEntry {
                display(entry: entry)
            }
        }
    }

    public var prefersHighResolutionThumbnailSize: CGFloat = 320
    public var showsCodeHeader: Bool = false {
        didSet {
            codeHeaderLabel.isHidden = !showsCodeHeader
            needsLayout = true
        }
    }
    public var autoLoadTextSnippet: Bool = true
    public var textSnippetMaxBytes: Int = 16 * 1024
    public var textSnippetMaxLines: Int = 120
    public var codeCardBackgroundColor: NSColor? {
        didSet {
            applyTheme()
        }
    }
    public var onNavigationKeyDown: ((NSEvent) -> Bool)? {
        didSet {
            quickLook?.onNavigationKeyDown = onNavigationKeyDown
        }
    }

    public var codeFont: NSFont = DesignTokens.fontMonospace(11.5) {
        didSet {
            codeLabel.font = codeFont
            if !codeCard.isHidden {
                syncCodeDocumentSize()
            }
        }
    }

    public var codeHeaderFont: NSFont = DesignTokens.fontMicro(10) {
        didSet {
            codeHeaderLabel.font = codeHeaderFont
            needsLayout = true
        }
    }

    public var codeFontSize: CGFloat {
        codeLabel.font?.pointSize ?? 0
    }

    public private(set) var displayMode: DisplayMode = .empty

    internal var isLiveQuickLookActiveForTesting: Bool {
        quickLook != nil && quickLook?.isHidden == false && quickLook?.previewItem != nil
    }

    internal var hasInstantiatedQuickLookViewForTesting: Bool {
        quickLook != nil
    }

    internal var currentPreviewItemURLForTesting: URL? {
        quickLook?.previewItem?.previewItemURL
    }

    internal var displayedTextSnippetForTesting: String? {
        codeCard.isHidden ? nil : codeLabel.stringValue
    }

    internal var displayedFallbackImageForTesting: NSImage? {
        fallbackImageView.isHidden ? nil : fallbackImageView.image
    }

    private var quickLook: NonStealingQLPreviewView?
    private let fallbackImageView = NSImageView()
    private let codeCard = BackgroundView(frame: .zero)
    private let codeHeaderLabel = NSTextField(labelWithString: "")
    private let codeScroll = GotooScrollView(frame: .zero)
    private let codeBottomFade = BottomFadeScrimView(frame: .zero)
    private let codeDocView = FlippedView(frame: .zero)
    private let codeLabel = NSTextField(wrappingLabelWithString: "")

    private var currentEntry: FileEntry?
    private var currentEntryID: String?
    private var previewToken = UUID()
    nonisolated(unsafe) private var currentSnippetTask: Task<Void, Never>?

    public override var acceptsFirstResponder: Bool { false }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        currentSnippetTask?.cancel()
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        fallbackImageView.imageScaling = .scaleProportionallyUpOrDown
        fallbackImageView.isHidden = true
        addSubview(fallbackImageView)

        codeCard.cornerRadius = DesignTokens.radiusPanel
        codeCard.borderWidth = 0
        codeCard.isHidden = true

        codeHeaderLabel.font = codeHeaderFont
        codeHeaderLabel.isHidden = !showsCodeHeader

        codeLabel.isEditable = false
        codeLabel.isSelectable = true
        codeLabel.font = codeFont
        codeLabel.lineBreakMode = .byWordWrapping
        codeLabel.usesSingleLineMode = false
        codeDocView.addSubview(codeLabel)

        codeScroll.documentView = codeDocView
        codeScroll.hasVerticalScroller = true
        codeScroll.hasHorizontalScroller = false
        codeScroll.drawsBackground = false
        codeScroll.borderType = .noBorder
        codeScroll.automaticallyAdjustsContentInsets = false
        codeScroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 14, right: 0)

        codeBottomFade.isHidden = true
        codeBottomFade.attach(to: codeScroll) { [weak self] in
            guard let self, !self.codeCard.isHidden else { return nil }
            return self.codeDocView.frame.height
        }

        codeCard.addSubview(codeHeaderLabel)
        codeCard.addSubview(codeScroll)
        codeCard.addSubview(codeBottomFade)
        addSubview(codeCard)

        applyTheme()
    }

    public override func layout() {
        super.layout()
        let b = bounds
        quickLook?.frame = b

        let pad: CGFloat = min(12, max(0, min(b.width, b.height) * 0.06))
        fallbackImageView.frame = b.insetBy(dx: pad, dy: pad)

        codeCard.frame = b
        let cardBounds = codeCard.bounds
        let scrollTopInset: CGFloat
        if showsCodeHeader {
            let headerH: CGFloat = 15
            codeHeaderLabel.frame = NSRect(
                x: 10,
                y: max(0, cardBounds.height - 6 - headerH),
                width: max(0, cardBounds.width - 20),
                height: headerH
            )
            scrollTopInset = 6 + headerH + 4
        } else {
            codeHeaderLabel.frame = .zero
            scrollTopInset = 6
        }
        let scrollH = max(0, cardBounds.height - scrollTopInset - 4)
        codeScroll.frame = NSRect(x: 4, y: 4, width: max(0, cardBounds.width - 8), height: scrollH)
        codeBottomFade.frame = NSRect(x: 4, y: 4, width: max(0, cardBounds.width - 8), height: min(16, scrollH))

        if !codeCard.isHidden {
            syncCodeDocumentSize()
        }
    }

    public override func keyDown(with event: NSEvent) {
        if Self.shouldForwardNavigationKey(event), onNavigationKeyDown?(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if Self.shouldForwardNavigationKey(event), onNavigationKeyDown?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    public static func resolvedLocalMaterializedURL(for entry: FileEntry) -> URL? {
        if entry.cloudSyncState == .cloudOnly {
            return nil
        }
        if entry.isRemote {
            if let parsed = CloudLocationURL.parse(entry.url),
                let acc = AppState.shared.cloudAccount(id: parsed.accountID),
                AppState.shared.cloudDriveService.isMaterialized(account: acc, entry: entry)
            {
                return AppState.shared.cloudDriveService.cachedFileURL(account: acc, entry: entry)
            }
            return nil
        }
        return entry.url.isFileURL ? entry.url : nil
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        let bg = codeCardBackgroundColor ?? theme.surfaceBackground
        codeCard.backgroundColor = bg
        codeCard.borderColor = .clear
        codeScroll.applyThemeToScrollers()
        codeBottomFade.baseColor = bg
        codeHeaderLabel.textColor = theme.inkTertiary
        codeLabel.textColor = theme.inkPrimary
    }

    public func clear() {
        cancelPendingWork()
        currentEntry = nil
        currentEntryID = nil
        quickLook?.isHidden = true
        quickLook?.previewItem = nil
        codeCard.isHidden = true
        codeBottomFade.isHidden = true
        fallbackImageView.image = nil
        fallbackImageView.isHidden = true
        displayMode = .empty
    }

    public func showPlaceholderSymbol(_ symbolName: String, accessibilityDescription: String? = nil) {
        cancelPendingWork()
        currentEntry = nil
        currentEntryID = nil
        quickLook?.isHidden = true
        quickLook?.previewItem = nil
        codeCard.isHidden = true
        codeBottomFade.isHidden = true
        fallbackImageView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityDescription)
        fallbackImageView.isHidden = false
        displayMode = .empty
    }

    public func showFallbackImage(_ image: NSImage?) {
        cancelPendingWork()
        currentEntry = nil
        currentEntryID = nil
        quickLook?.isHidden = true
        quickLook?.previewItem = nil
        codeCard.isHidden = true
        codeBottomFade.isHidden = true
        fallbackImageView.image = image
        fallbackImageView.isHidden = (image == nil)
        displayMode = (image == nil) ? .empty : .thumbnail
    }

    public func display(entry: FileEntry?) {
        cancelPendingWork()
        guard let entry else {
            clear()
            return
        }

        currentEntry = entry
        currentEntryID = entry.id
        let token = previewToken
        let targetID = entry.id

        codeCard.isHidden = true
        codeBottomFade.isHidden = true

        let materializedURL = Self.resolvedLocalMaterializedURL(for: entry)
        guard let previewURL = materializedURL else {
            quickLook?.isHidden = true
            quickLook?.previewItem = nil
            fallbackImageView.isHidden = false
            fallbackImageView.image = ThumbnailService.shared.immediateIcon(for: entry, size: 128)
            let thumbSize = prefersHighResolutionThumbnailSize
            ThumbnailService.shared.thumbnail(for: entry, size: thumbSize) { [weak self] img in
                guard let self, self.currentEntryID == targetID else { return }
                self.fallbackImageView.image = img
            }
            displayMode = .thumbnail
            return
        }

        let previewEntry =
            (previewURL == entry.url)
            ? entry
            : FileEntry(
                url: previewURL,
                name: entry.name,
                isDirectory: entry.isDirectory,
                fileSize: entry.fileSize,
                modificationDate: entry.modificationDate,
                creationDate: entry.creationDate,
                localizedKind: entry.localizedKind,
                isRemote: false
            )

        fallbackImageView.image = ThumbnailService.shared.immediateIcon(for: previewEntry, size: 128)
        let thumbSize = prefersHighResolutionThumbnailSize
        ThumbnailService.shared.thumbnail(for: previewEntry, size: thumbSize) { [weak self] img in
            guard let self, self.currentEntryID == targetID else { return }
            self.fallbackImageView.image = img
        }

        let likelyText = !entry.isDirectory && FileService.isLikelyTextPreview(for: previewURL)
        if disableLiveQuickLookView || entry.isDirectory || likelyText {
            quickLook?.isHidden = true
            quickLook?.previewItem = nil
            fallbackImageView.isHidden = false
            displayMode = .thumbnail
        } else {
            activateLiveQuickLook(for: previewURL)
        }

        if autoLoadTextSnippet && likelyText {
            let maxBytes = textSnippetMaxBytes
            let maxLines = textSnippetMaxLines
            currentSnippetTask = Task { @MainActor [weak self] in
                let snippet = await Task.detached(priority: .userInitiated) {
                    FileService.readTextSnippet(for: previewURL, maxBytes: maxBytes, maxLines: maxLines)
                }.value
                guard let self, !Task.isCancelled, self.previewToken == token, self.currentEntryID == targetID else {
                    return
                }
                self.applyTextSnippet(snippet, fallbackURL: previewURL, likelyText: likelyText)
            }
        }
    }

    public func applyTextSnippet(
        _ snippet: (text: String, lineCount: Int, truncated: Bool)?,
        fallbackURL: URL,
        likelyText: Bool
    ) {
        if let snippet {
            codeCard.isHidden = false
            fallbackImageView.isHidden = true
            quickLook?.isHidden = true
            quickLook?.previewItem = nil
            if showsCodeHeader {
                let format =
                    snippet.truncated
                    ? GotooL10n.text(
                        "preview.codeHeader.truncated",
                        defaultValue: "UTF-8 · First %lld lines (truncated)"
                    )
                    : GotooL10n.text(
                        "preview.codeHeader.lines",
                        defaultValue: "UTF-8 · %lld lines"
                    )
                codeHeaderLabel.stringValue = String(format: format, Int64(snippet.lineCount))
            }
            codeLabel.stringValue = snippet.text
            codeLabel.textColor = AppState.shared.resolvedTheme.inkPrimary
            displayMode = .textSnippet
            needsLayout = true
            syncCodeDocumentSize()
        } else if likelyText {
            if !disableLiveQuickLookView {
                activateLiveQuickLook(for: fallbackURL)
            } else {
                quickLook?.isHidden = true
                quickLook?.previewItem = nil
                codeCard.isHidden = true
                codeBottomFade.isHidden = true
                fallbackImageView.isHidden = false
                displayMode = .thumbnail
            }
        }
    }

    public func syncCodeDocumentSize() {
        let fallbackW = max(140, bounds.width - 8)
        let scrollW = max(140, codeScroll.contentSize.width > 20 ? codeScroll.contentSize.width : fallbackW)
        let insetX: CGFloat = showsCodeHeader ? 14 : 20
        codeLabel.preferredMaxLayoutWidth = max(120, scrollW - insetX)
        codeLabel.sizeToFit()
        let fitting = codeLabel.fittingSize
        let docH = max(codeScroll.contentSize.height, ceil(fitting.height) + 22)
        codeDocView.frame = NSRect(x: 0, y: 0, width: scrollW, height: docH)
        codeLabel.frame = NSRect(x: showsCodeHeader ? 7 : 10, y: 8, width: max(120, scrollW - insetX), height: ceil(fitting.height))
        codeBottomFade.refreshVisibility()
    }

    private func cancelPendingWork() {
        previewToken = UUID()
        currentSnippetTask?.cancel()
        currentSnippetTask = nil
    }

    private func teardownLiveQuickLookIfActive() {
        guard quickLook != nil else { return }
        quickLook?.isHidden = true
        quickLook?.previewItem = nil
        if displayMode == .liveQuickLook {
            fallbackImageView.isHidden = false
            displayMode = (currentEntry == nil) ? .empty : .thumbnail
        }
    }

    private func activateLiveQuickLook(for url: URL) {
        ensureQuickLookView()
        if let ql = quickLook {
            ql.frame = bounds
            ql.isHidden = false
            fallbackImageView.isHidden = true
            codeCard.isHidden = true
            codeBottomFade.isHidden = true
            ql.previewItem = url as NSURL
            displayMode = .liveQuickLook
        } else {
            fallbackImageView.isHidden = false
            displayMode = .thumbnail
        }
    }

    private func ensureQuickLookView() {
        guard quickLook == nil else { return }
        guard let ql = NonStealingQLPreviewView(frame: bounds, style: .normal) else { return }
        ql.autoresizingMask = [.width, .height]
        ql.onNavigationKeyDown = onNavigationKeyDown
        addSubview(ql)
        quickLook = ql
    }

    internal static func shouldForwardNavigationKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 123, 124, 125, 126:
            return mods.isEmpty || mods == .shift || mods == .command
        case 49, 36, 76, 53, 115, 119:
            return mods.isEmpty
        case 44:
            return mods.isEmpty
        case 51:
            return mods.contains(.command)
        default:
            if mods.isEmpty || mods == .shift {
                if let chars = event.charactersIgnoringModifiers,
                    chars.count == 1,
                    let scalar = chars.unicodeScalars.first,
                    CharacterSet.alphanumerics.contains(scalar)
                {
                    return true
                }
            }
            return false
        }
    }
}

@MainActor
private final class NonStealingQLPreviewView: QLPreviewView {
    var onNavigationKeyDown: ((NSEvent) -> Bool)?

    override var acceptsFirstResponder: Bool { false }

    override func keyDown(with event: NSEvent) {
        if InlineQuickLookSurface.shouldForwardNavigationKey(event), onNavigationKeyDown?(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if InlineQuickLookSurface.shouldForwardNavigationKey(event), onNavigationKeyDown?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
