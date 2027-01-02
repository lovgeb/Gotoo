import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Resolved content presentation mode for an item inside `InWindowPeekOverlayView`.
public enum InWindowPeekContentKind: Equatable, Sendable {
    case activeDownload
    case cloudOnly
    case unmaterializedRemote
    case unmaterializedArchive
    case folder
    case markdown(URL)
    case quickLook(URL)
    case hex(URL)

    public var isNonDownloadingPlaceholder: Bool {
        switch self {
        case .activeDownload, .cloudOnly, .unmaterializedRemote, .unmaterializedArchive:
            return true
        case .folder, .markdown, .quickLook, .hex:
            return false
        }
    }
}

/// Remote preview download state displayed inside `InWindowPeekOverlayView` when materializing a remote file.
public enum InWindowPeekRemoteDownloadState: Equatable, Sendable {
    case downloading
    case oversized(limitMB: Int64)
    case failed(message: String)
}

/// Pure policy and formatting helpers for the in-window Peek overlay.
public enum InWindowPeekPolicy {
    /// Card width threshold below which top action bar buttons collapse to icon-only controls.
    public static let narrowActionBarThreshold: CGFloat = 700
    /// Default dimensions for the standalone Peek window.
    public static let defaultWindowSize = NSSize(width: 840, height: 620)
    /// Minimum resizable dimensions for the standalone Peek window.
    public static let minWindowSize = NSSize(width: 480, height: 360)

    /// Returns the localized label for a `PeekSizingMode`.
    public static func sizingModeTitle(for mode: PeekSizingMode) -> String {
        switch mode {
        case .fixed:
            return GotooL10n.text("peek.sizingMode.fixed", defaultValue: "Stays as you set it")
        case .perFile:
            return GotooL10n.text("peek.sizingMode.perFile", defaultValue: "Each file's own size")
        }
    }

    /// Clamps a candidate Peek window frame to the visible screen bounds while honoring minimum dimensions.
    public static func clampWindowFrame(
        _ frame: NSRect,
        to visibleFrame: NSRect,
        minSize: NSSize = minWindowSize
    ) -> NSRect {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else {
            return frame
        }
        let effectiveMinW = min(minSize.width, visibleFrame.width)
        let effectiveMinH = min(minSize.height, visibleFrame.height)
        let clampedW = min(visibleFrame.width, max(effectiveMinW, frame.width))
        let clampedH = min(visibleFrame.height, max(effectiveMinH, frame.height))
        let maxX = visibleFrame.maxX - clampedW
        let maxY = visibleFrame.maxY - clampedH
        let clampedX = min(max(frame.origin.x, visibleFrame.minX), max(visibleFrame.minX, maxX))
        let clampedY = min(max(frame.origin.y, visibleFrame.minY), max(visibleFrame.minY, maxY))
        return NSRect(x: round(clampedX), y: round(clampedY), width: round(clampedW), height: round(clampedH))
    }

    /// Returns whether a sibling entry can safely request an asynchronous QuickLook thumbnail in the filmstrip
    /// without triggering iCloud, remote, or archive downloads.
    public static func isEligibleForFilmstripThumbnail(_ entry: FileEntry) -> Bool {
        guard !entry.isRemote,
            !entry.isEffectiveFolder,
            entry.url.isFileURL,
            !ArchiveLocationURL.isArchiveURL(entry.url)
        else {
            return false
        }
        let ext = (entry.fileExtension.isEmpty ? entry.url.pathExtension : entry.fileExtension).lowercased()
        if !ext.isEmpty && AutoStashService.transientExtensions.contains(ext) {
            return false
        }
        if let state = entry.cloudSyncState {
            switch state {
            case .cloudOnly, .downloading:
                return false
            case .local, .materialized, .uploading, .conflict, .error:
                break
            }
        } else if isCloudManagedPath(entry.url) {
            return false
        }
        return true
    }

    /// Reads natural content dimensions for local materialized files without triggering downloads.
    public static func naturalMediaSizeWithoutDownloading(
        for entry: FileEntry,
        contentKind: InWindowPeekContentKind
    ) -> NSSize? {
        switch contentKind {
        case .activeDownload, .cloudOnly, .unmaterializedRemote, .unmaterializedArchive:
            return NSSize(width: 560, height: 420)
        case .folder:
            return NSSize(width: 560, height: 420)
        case .markdown:
            return NSSize(width: 760, height: 680)
        case .hex:
            return NSSize(width: 820, height: 620)
        case .quickLook(let url):
            guard !entry.isRemote,
                entry.cloudSyncState != .cloudOnly,
                url.isFileURL,
                !ArchiveLocationURL.isArchiveURL(url)
            else {
                return nil
            }
            let ext = url.pathExtension.lowercased()
            let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "tiff", "tif", "heic", "heif", "bmp"]
            guard imageExts.contains(ext),
                let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let pixelW = props[kCGImagePropertyPixelWidth] as? CGFloat,
                let pixelH = props[kCGImagePropertyPixelHeight] as? CGFloat,
                pixelW > 0,
                pixelH > 0
            else {
                return nil
            }
            let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
            if (5...8).contains(orientation) {
                return NSSize(width: pixelH, height: pixelW)
            }
            return NSSize(width: pixelW, height: pixelH)
        }
    }

    /// Computes the target standalone Peek window frame for the active entry and sizing mode.
    public static func preferredWindowFrame(
        for entry: FileEntry,
        contentKind: InWindowPeekContentKind,
        sizingMode: PeekSizingMode,
        savedFrame: SavedWindowFrame?,
        currentFrame: NSRect?,
        anchorFrame: NSRect?,
        visibleFrame: NSRect,
        chromeHeight: CGFloat,
        naturalContentSize: NSSize? = nil
    ) -> NSRect {
        let referenceRect = currentFrame ?? anchorFrame ?? visibleFrame
        switch sizingMode {
        case .fixed:
            if let currentFrame {
                return clampWindowFrame(currentFrame, to: visibleFrame)
            }
            if let savedFrame {
                return clampWindowFrame(savedFrame.nsRect, to: visibleFrame)
            }
            let size = defaultWindowSize
            let origin = NSPoint(
                x: referenceRect.midX - size.width / 2,
                y: referenceRect.midY - size.height / 2
            )
            return clampWindowFrame(NSRect(origin: origin, size: size), to: visibleFrame)
        case .perFile:
            let maxW = max(minWindowSize.width, floor(visibleFrame.width * 0.84))
            let maxH = max(minWindowSize.height, floor(visibleFrame.height * 0.84))
            let targetSize: NSSize
            if let natural = naturalContentSize ?? naturalMediaSizeWithoutDownloading(for: entry, contentKind: contentKind),
                natural.width > 0,
                natural.height > 0
            {
                let maxContentH = max(160, maxH - chromeHeight)
                let scale = min(1.0, min(maxW / natural.width, maxContentH / natural.height))
                let fittedW = max(minWindowSize.width, round(natural.width * scale))
                let fittedH = max(minWindowSize.height, round(natural.height * scale) + chromeHeight)
                targetSize = NSSize(width: min(maxW, fittedW), height: min(maxH, fittedH))
            } else {
                targetSize = NSSize(width: min(maxW, defaultWindowSize.width), height: min(maxH, defaultWindowSize.height))
            }
            let origin = NSPoint(
                x: referenceRect.midX - targetSize.width / 2,
                y: referenceRect.midY - targetSize.height / 2
            )
            return clampWindowFrame(NSRect(origin: origin, size: targetSize), to: visibleFrame)
        }
    }

    /// Returns true if `url` resides inside a macOS iCloud Drive or FileProvider CloudStorage container.
    public static func isCloudManagedPath(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let path = url.path
        return path.contains("/Library/Mobile Documents/") || path.contains("/Library/CloudStorage/")
    }

    /// Determines whether an entry represents an active download, cloud-only stub,
    /// unmaterialized remote/archive item, folder, Markdown file, or general local file
    /// without triggering any network or disk download.
    public static func resolveContentKind(
        for entry: FileEntry,
        ubiquitousStateProvider: (URL) -> CloudSyncState? = { FileService.ubiquitousSyncState(for: $0) },
        materializedLocalURLProvider: (FileEntry) -> URL? = { resolvedMaterializedURLWithoutDownloading(for: $0) }
    ) -> InWindowPeekContentKind {
        let ext = (entry.fileExtension.isEmpty ? entry.url.pathExtension : entry.fileExtension).lowercased()
        if !ext.isEmpty && AutoStashService.transientExtensions.contains(ext) {
            return .activeDownload
        }

        if let state = entry.cloudSyncState {
            switch state {
            case .downloading:
                return .activeDownload
            case .cloudOnly:
                return .cloudOnly
            case .local, .materialized, .uploading, .conflict, .error:
                break
            }
        }

        if !entry.isRemote && entry.url.isFileURL && !ArchiveLocationURL.isArchiveURL(entry.url) {
            if let probed = ubiquitousStateProvider(entry.url) {
                switch probed {
                case .downloading:
                    return .activeDownload
                case .cloudOnly:
                    return .cloudOnly
                case .local, .materialized, .uploading, .conflict, .error:
                    break
                }
            }
        }

        if let parsedArchive = ArchiveLocationURL.parse(entry.url) {
            if entry.isDirectory {
                return .unmaterializedArchive
            }
            if let cached = ArchivePreviewCache.shared.cachedFileURL(
                entryPath: parsedArchive.internalPath,
                in: parsedArchive.archiveURL
            ) {
                if MarkdownDocumentService.hasMarkdownExtension(for: cached) {
                    return .markdown(cached)
                }
                return .quickLook(cached)
            }
            return .unmaterializedArchive
        }

        if entry.isRemote {
            if let materialized = materializedLocalURLProvider(entry) {
                if !entry.isEffectiveFolder && MarkdownDocumentService.hasMarkdownExtension(for: materialized) {
                    return .markdown(materialized)
                }
                return .quickLook(materialized)
            }
            return .unmaterializedRemote
        }

        if entry.isEffectiveFolder {
            return .folder
        }

        if let resolved = materializedLocalURLProvider(entry) {
            if MarkdownDocumentService.hasMarkdownExtension(for: resolved) {
                return .markdown(resolved)
            }
            return .quickLook(resolved)
        }

        return .cloudOnly
    }

    /// Resolves a local file URL only if already materialized on disk (never triggers downloads).
    public static func resolvedMaterializedURLWithoutDownloading(for entry: FileEntry) -> URL? {
        if entry.cloudSyncState == .cloudOnly {
            return nil
        }
        if entry.isRemote {
            if let parsed = CloudLocationURL.parse(entry.url) {
                return MainActor.assumeIsolated {
                    guard let acc = AppState.shared.cloudAccount(id: parsed.accountID),
                        AppState.shared.cloudDriveService.isMaterialized(account: acc, entry: entry)
                    else { return nil }
                    return AppState.shared.cloudDriveService.cachedFileURL(account: acc, entry: entry)
                }
            }
            return nil
        }
        return entry.url.isFileURL ? entry.url : nil
    }

    /// Computes the ordered stepping list and starting index for Peek navigation.
    /// Multi-selection steps across selected items; single selection steps across all items in the active folder.
    public static func steppingList(
        selection: [FileEntry],
        folderEntries: [FileEntry]
    ) -> (entries: [FileEntry], initialIndex: Int) {
        guard !selection.isEmpty else { return ([], 0) }
        if selection.count > 1 {
            return (selection, 0)
        }
        let target = selection[0]
        if let idx = folderEntries.firstIndex(where: { $0.id == target.id || $0.url == target.url }) {
            return (folderEntries, idx)
        }
        return ([target], 0)
    }

    /// Returns whether the top action bar should collapse labeled buttons into icon-only controls.
    public static func shouldCollapseActionBar(
        cardWidth: CGFloat,
        textScale: CGFloat = 1.0,
        requiredExpandedWidth: CGFloat? = nil
    ) -> Bool {
        let scaledThreshold = ceil(narrowActionBarThreshold * DesignTokens.clampedTextScale(textScale))
        if cardWidth < scaledThreshold {
            return true
        }
        if let requiredExpandedWidth {
            return requiredExpandedWidth > cardWidth
        }
        return false
    }

    /// Formats the bottom counter (`N of M`).
    public static func formatCounter(index: Int, total: Int) -> String {
        guard total > 0 else { return "" }
        let clampedIndex = max(0, min(total - 1, index))
        let format = GotooL10n.text("peek.counter.format", defaultValue: "%lld of %lld")
        return String(format: format, Int64(clampedIndex + 1), Int64(total))
    }

    /// Formats POSIX permissions as symbolic + octal string (e.g. `rwxr-xr-x (755)`).
    public static func formatPOSIXPermissions(_ mode: Int?) -> String {
        guard let mode else { return "—" }
        let masked = mode & 0o777
        let triplets = [
            (masked >> 6) & 0o7,
            (masked >> 3) & 0o7,
            masked & 0o7,
        ]
        let symbolic = triplets.map { bits -> String in
            let r = (bits & 4) != 0 ? "r" : "-"
            let w = (bits & 2) != 0 ? "w" : "-"
            let x = (bits & 1) != 0 ? "x" : "-"
            return r + w + x
        }.joined()
        let octal = String(format: "%03o", masked)
        return "\(symbolic) (\(octal))"
    }

    /// Returns a localized availability description for the Info drawer.
    public static func availabilityLabel(for entry: FileEntry, contentKind: InWindowPeekContentKind) -> String {
        switch contentKind {
        case .activeDownload:
            return GotooL10n.text("peek.availability.downloading", defaultValue: "Downloading")
        case .cloudOnly:
            return GotooL10n.text("peek.availability.cloudOnly", defaultValue: "In iCloud only")
        case .unmaterializedRemote:
            return GotooL10n.text("peek.availability.remote", defaultValue: "Remote only")
        case .unmaterializedArchive:
            return GotooL10n.text("peek.availability.archive", defaultValue: "Inside archive")
        case .folder, .markdown, .quickLook, .hex:
            if entry.cloudSyncState == .materialized {
                return GotooL10n.text("peek.availability.downloaded", defaultValue: "Downloaded")
            }
            return GotooL10n.text("peek.availability.local", defaultValue: "On this Mac")
        }
    }

    /// Returns a materialized local regular file URL eligible for Hex mode without triggering downloads.
    public static func hexEligibleURL(
        for entry: FileEntry,
        defaultKind: InWindowPeekContentKind
    ) -> URL? {
        guard !entry.isSymlink, !entry.isEffectiveFolder, !entry.isDirectory else {
            return nil
        }
        switch defaultKind {
        case .quickLook(let url), .markdown(let url), .hex(let url):
            return url.isFileURL ? url : nil
        case .activeDownload, .cloudOnly, .unmaterializedRemote, .unmaterializedArchive, .folder:
            return nil
        }
    }
}

/// Native in-window Peek overlay view mounted over `MainWindowController`'s window content view.
@MainActor
public final class InWindowPeekOverlayView: NSView, TextScaleResponsive {

    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            hexViewer.announcementService = announcementService
        }
    }

    public var disableLiveQuickLookView: Bool = false {
        didSet {
            quickLookSurface.disableLiveQuickLookView = disableLiveQuickLookView
        }
    }

    /// Injectable hook for deterministic unit tests without hitting FileProvider/iCloud APIs.
    internal var ubiquitousStateProviderForTesting: (@Sendable (URL) -> CloudSyncState?)?
    /// Injectable hook for deterministic unit tests without hitting `FileManager.attributesOfItem`.
    internal var posixPermissionsProviderForTesting: (@Sendable (URL) -> Int?)?
    /// Injectable hook for deterministic unit tests simulating slow or custom Markdown disk reads.
    internal var markdownDocumentLoaderForTesting: (@Sendable (URL) throws -> MarkdownLoadedDocument)?
    /// Injectable hook for deterministic unit tests without blocking on modal `NSMenu.popUp`.
    internal var menuPresenterForTesting: ((NSMenu, NSView) -> Void)?
    /// Optional provider resolving already-cached local preview URLs (e.g. `RemotePreviewCache`).
    public var materializedLocalURLProvider: ((FileEntry) -> URL?)?

    public var onDismiss: (() -> Void)?
    public var onStepPrevious: (() -> Void)?
    public var onStepNext: (() -> Void)?
    public var onJumpToIndex: ((Int) -> Void)?
    public var onSizingModeChanged: ((PeekSizingMode) -> Void)?
    public var onOpen: ((FileEntry) -> Void)?
    public var onOpenWithApplication: ((FileEntry, URL) -> Void)?
    public var onOpenInMarkdownEditor: ((URL) -> Void)?
    public var onShare: ((FileEntry, NSView) -> Void)?
    public var onAddToProjectHub: ((FileEntry, UUID) -> Void)?
    public var onCreateProjectHub: (() -> Void)?
    public var onRevealInFinder: ((FileEntry) -> Void)?
    public var onRequestSystemQuickLook: (() -> Void)?

    public var isStandaloneWindowMode: Bool = false {
        didSet {
            if isStandaloneWindowMode != oldValue {
                mainCard.cornerRadius = isStandaloneWindowMode ? 0 : DesignTokens.radiusCard
                mainCard.showsShadow = !isStandaloneWindowMode
                if !isStandaloneWindowMode {
                    cancelTopBarFadeTask()
                    revealTopBar(animated: false)
                }
                applyTheme()
                needsLayout = true
            }
        }
    }

    public private(set) var currentEntry: FileEntry?
    public private(set) var currentContentKind: InWindowPeekContentKind?
    public private(set) var currentIndex: Int = 0
    public private(set) var totalCount: Int = 0
    public private(set) var currentSizingMode: PeekSizingMode = .fixed
    public private(set) var isInfoDrawerVisible: Bool = false
    public private(set) var isShowingMarkdownSource: Bool = false
    public private(set) var isHexModeActive: Bool = false
    public private(set) var isActionBarCompactIconOnly: Bool = false
    public private(set) var isTopBarFaded: Bool = false
    public private(set) var filmstripEntries: [FileEntry] = []

    public var topBarIdleFadeDelay: Duration = .seconds(2.5)

    private var defaultContentKind: InWindowPeekContentKind?

    private var markdownRawText: String = ""
    private var markdownIsTruncatedLargeFile: Bool = false
    private var markdownFileSizeBytes: Int64 = 0
    private var isMarkdownDocumentLoaded: Bool = false
    private var isAwaitingCloudProbe: Bool = false
    private var loadedPermissionsEntryID: String?
    private var displayToken = UUID()
    private var folderCountToken = UUID()
    private var permissionsToken = UUID()
    private var markdownRenderToken = UUID()
    nonisolated(unsafe) private var folderCountTask: Task<Void, Never>?
    nonisolated(unsafe) private var cloudProbeTask: Task<Void, Never>?
    nonisolated(unsafe) private var permissionsTask: Task<Void, Never>?
    nonisolated(unsafe) private var markdownLoadTask: Task<Void, Never>?
    nonisolated(unsafe) private var markdownRenderTask: Task<Void, Never>?
    nonisolated(unsafe) private var topBarFadeTask: Task<Void, Never>?
    nonisolated(unsafe) private var firstResponderObservation: NSKeyValueObservation?
    private var pointerTrackingArea: NSTrackingArea?
    private var isPointerInsideTopBar: Bool = false
    private var isMenuOpen: Bool = false
    private var isSyncingFilmstripSelection: Bool = false
    private var activeMenuTargetEntry: FileEntry?

    // MARK: - Subviews

    private let mainCard = GotooCardView(frame: .zero)

    // Top bar
    private let topBar = BackgroundView(frame: .zero)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontTitle(13.0),
        lineBreakMode: .byTruncatingMiddle
    )
    private let sizingModeBtn = GotooPillButton(
        title: GotooL10n.text("peek.sizingMode.label", defaultValue: "Window Size"),
        symbol: "aspectratio",
        style: .neutral
    )
    private let markdownSourceBtn = GotooPillButton(
        title: "</>",
        symbol: "chevron.left.forwardslash.chevron.right",
        style: .neutral,
        tooltip: GotooL10n.text("markdown.peek.tooltip.toggleSource", defaultValue: "Toggle Markdown Source"),
        isToggleable: true
    )
    private let hexToggleBtn = GotooPillButton(
        title: GotooL10n.text("hex.action.hex", defaultValue: "Hex"),
        symbol: "number.square",
        style: .neutral,
        tooltip: GotooL10n.text("hex.peek.tooltip.toggle", defaultValue: "Hex View (⌘2)"),
        isToggleable: true
    )
    private let markdownEditBtn = GotooPillButton(
        title: GotooL10n.text("markdown.inspector.action.edit", defaultValue: "Edit"),
        symbol: "square.and.pencil",
        style: .accent,
        tooltip: GotooL10n.text("markdown.inspector.tooltip.openEditor", defaultValue: "Open in Markdown Editor")
    )
    private let openBtn = GotooPillButton(
        title: GotooL10n.text("peek.action.open", defaultValue: "Open"),
        symbol: "arrow.up.forward.app",
        style: .neutral
    )
    private let openWithBtn = GotooPillButton(
        title: GotooL10n.text("peek.action.openWith", defaultValue: "Open With"),
        symbol: "macwindow.on.rectangle",
        style: .neutral
    )
    private let shareBtn = GotooPillButton(
        title: GotooL10n.text("peek.action.share", defaultValue: "Share"),
        symbol: "square.and.arrow.up",
        style: .neutral
    )
    private let addToHubBtn = GotooPillButton(
        title: GotooL10n.text("peek.action.addToHub", defaultValue: "Add to Project Hub"),
        symbol: "folder.badge.plus",
        style: .neutral
    )
    private let revealBtn = GotooPillButton(
        title: GotooL10n.text("peek.action.showInFinder", defaultValue: "Show in Finder"),
        symbol: "folder",
        style: .neutral
    )
    private let infoBtn = GotooPillButton(
        title: GotooL10n.text("peek.action.info", defaultValue: "Info"),
        symbol: "info.circle",
        style: .neutral,
        isToggleable: true
    )
    private let closeBtn = GotooPillButton(
        title: "",
        symbol: "xmark",
        style: .ghost,
        compactIconOnly: true
    )
    private let topDivider = HairlineView(frame: .zero)

    // Content area
    private let contentHost = NSView(frame: .zero)
    private let quickLookSurface = InlineQuickLookSurface(frame: .zero)
    private let hexViewer = HexViewerView(frame: .zero)

    // Markdown preview surface
    private let markdownScrollView = GotooScrollView(frame: .zero)
    private let markdownTextView = NSTextView(frame: .zero)
    private let markdownLinkDelegate = MarkdownPreviewLinkDelegate()

    // Folder summary card
    private let folderSummaryView = NSView(frame: .zero)
    private let folderIconView = NSImageView(frame: .zero)
    private let folderNameLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontTitle(16.0),
        alignment: .center,
        lineBreakMode: .byTruncatingMiddle
    )
    private let folderCountLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontBody(12.5),
        alignment: .center,
        lineBreakMode: .byTruncatingTail
    )
    private let folderPathLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11.0),
        alignment: .center,
        lineBreakMode: .byTruncatingMiddle
    )

    // Non-downloading placeholder card
    private let placeholderView = NSView(frame: .zero)
    private let placeholderSymbolView = GotooCenteredSymbolView(
        symbol: "icloud.and.arrow.down",
        pointSize: 34,
        weight: .regular
    )
    private let placeholderTitleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontTitle(14.0),
        alignment: .center,
        lineBreakMode: .byTruncatingTail
    )
    private let placeholderSubtitleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11.5),
        alignment: .center,
        lineBreakMode: .byTruncatingMiddle
    )
    private let placeholderActionBtn = GotooPillButton(
        title: GotooL10n.text("peek.action.open", defaultValue: "Open"),
        symbol: "arrow.down.circle",
        style: .accent
    )

    // Right-side Info drawer
    private let infoDivider = HairlineView(frame: .zero)
    private let infoDrawerScroll = GotooScrollView(frame: .zero)
    private let infoDrawerDoc = FlippedView(frame: .zero)
    private let infoHeaderLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("peek.info.header", defaultValue: "Information"),
        font: DesignTokens.fontSection(12.0),
        lineBreakMode: .byTruncatingTail
    )
    private let kindRow = PeekInfoRowView(key: GotooL10n.text("peek.info.kind", defaultValue: "Kind"))
    private let sizeRow = PeekInfoRowView(key: GotooL10n.text("peek.info.size", defaultValue: "Size"))
    private let availabilityRow = PeekInfoRowView(key: GotooL10n.text("peek.info.availability", defaultValue: "Availability"))
    private let modifiedRow = PeekInfoRowView(key: GotooL10n.text("peek.info.modified", defaultValue: "Modified"))
    private let createdRow = PeekInfoRowView(key: GotooL10n.text("peek.info.created", defaultValue: "Created"))
    private let pathRow = PeekInfoRowView(key: GotooL10n.text("peek.info.path", defaultValue: "Path"))
    private let tagsRow = PeekInfoRowView(key: GotooL10n.text("peek.info.tags", defaultValue: "Finder Tags"))
    private let permissionsRow = PeekInfoRowView(key: GotooL10n.text("peek.info.permissions", defaultValue: "Permissions"))

    // Bottom sibling filmstrip
    private let filmstripDivider = HairlineView(frame: .zero)
    private let filmstripContainer = NSView(frame: .zero)
    private let filmstripScrollView = NSScrollView(frame: .zero)
    private let filmstripCollectionView = PeekFilmstripCollectionView(frame: .zero)

    // Bottom stepping bar
    private let bottomDivider = HairlineView(frame: .zero)
    private let bottomBar = NSView(frame: .zero)
    private let stepPrevBtn = GotooPillButton(
        title: "",
        symbol: "chevron.left",
        style: .neutral,
        compactIconOnly: true
    )
    private let counterLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMonoDigits(12.0),
        alignment: .center,
        lineBreakMode: .byClipping
    )
    private let stepNextBtn = GotooPillButton(
        title: "",
        symbol: "chevron.right",
        style: .neutral,
        compactIconOnly: true
    )

    private static let infoDateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateStyle = .medium
        fmt.timeStyle = .short
        return fmt
    }()

    // MARK: - Testing Accessors

    internal var inlineQuickLookSurfaceForTesting: InlineQuickLookSurface { quickLookSurface }
    internal var counterTextForTesting: String { counterLabel.stringValue }
    internal var placeholderTitleForTesting: String { placeholderTitleLabel.stringValue }
    internal var folderItemCountTextForTesting: String { folderCountLabel.stringValue }
    internal var markdownDisplayedStringForTesting: String { markdownTextView.string }
    internal var topBarActionButtonsForTesting: [GotooPillButton] {
        [openBtn, openWithBtn, shareBtn, addToHubBtn, revealBtn, infoBtn]
    }
    internal var sizingModeButtonForTesting: GotooPillButton { sizingModeBtn }
    internal var closeButtonForTesting: GotooPillButton { closeBtn }
    internal var visibleTopBarButtonsInVisualOrderForTesting: [GotooPillButton] {
        trailingTopBarButtons.reversed().filter { !$0.isHidden }
    }
    internal var filmstripContainerForTesting: NSView { filmstripContainer }
    internal var filmstripCollectionViewForTesting: NSCollectionView { filmstripCollectionView }
    internal var isFilmstripKeyboardFocusedForTesting: Bool { filmstripCollectionView.isKeyboardFocused }
    internal var filmstripShowsKeyboardFocusRingForTesting: Bool { filmstripCollectionView.showsKeyboardFocusRing }
    internal var filmstripEntriesForTesting: [FileEntry] { filmstripEntries }
    internal var stepPreviousButtonForTesting: GotooPillButton { stepPrevBtn }
    internal var stepNextButtonForTesting: GotooPillButton { stepNextBtn }
    internal var counterLabelForTesting: NSTextField { counterLabel }
    internal var bottomBarViewForTesting: NSView { bottomBar }
    internal var markdownSourceButtonForTesting: GotooPillButton { markdownSourceBtn }
    internal var hexToggleButtonForTesting: GotooPillButton { hexToggleBtn }
    internal var hexViewerForTesting: HexViewerView { hexViewer }
    internal var topBarViewForTesting: NSView { topBar }
    internal var isMenuOpenForTesting: Bool { isMenuOpen }
    internal var hasPendingTopBarFadeTaskForTesting: Bool { topBarFadeTask != nil }
    internal var hasFirstResponderObservationForTesting: Bool { firstResponderObservation != nil }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var folderNameLabelForTesting: NSTextField { folderNameLabel }
    internal var folderCountLabelForTesting: NSTextField { folderCountLabel }
    internal var folderPathLabelForTesting: NSTextField { folderPathLabel }
    internal var placeholderTitleLabelForTesting: NSTextField { placeholderTitleLabel }
    internal var placeholderSubtitleLabelForTesting: NSTextField { placeholderSubtitleLabel }
    internal var placeholderActionButtonForTesting: GotooPillButton { placeholderActionBtn }
    internal var infoHeaderLabelForTesting: NSTextField { infoHeaderLabel }
    internal var infoRowsForTesting: [NSView] { allInfoRows }
    internal var infoRowLabelsForTesting: [(key: NSTextField, value: NSTextField)] {
        allInfoRows.map { ($0.keyLabelView, $0.valueLabelView) }
    }
    internal var topDividerViewForTesting: NSView { topDivider }
    internal var bottomDividerViewForTesting: NSView { bottomDivider }
    internal var infoDividerViewForTesting: NSView { infoDivider }
    internal var infoValuesForTesting: [String: String] {
        [
            "kind": kindRow.valueText,
            "size": sizeRow.valueText,
            "availability": availabilityRow.valueText,
            "modified": modifiedRow.valueText,
            "created": createdRow.valueText,
            "path": pathRow.valueText,
            "tags": tagsRow.valueText,
            "permissions": permissionsRow.valueText,
        ]
    }

    public override var acceptsFirstResponder: Bool { true }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        folderCountTask?.cancel()
        cloudProbeTask?.cancel()
        permissionsTask?.cancel()
        markdownLoadTask?.cancel()
        markdownRenderTask?.cancel()
        topBarFadeTask?.cancel()
        firstResponderObservation?.invalidate()
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            firstResponderObservation?.invalidate()
            firstResponderObservation = nil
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
        handleWindowFirstResponderChanged()
    }

    // MARK: - Setup

    private func setup() {
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.sheet)
        setAccessibilitySubrole(.dialog)
        setAccessibilityModal(true)
        setAccessibilityTitleUIElement(titleLabel)
        setAccessibilityLabel(GotooL10n.text("peek.overlay.a11y.label", defaultValue: "Quick Look Preview"))

        mainCard.cornerRadius = DesignTokens.radiusCard
        mainCard.showsShadow = true
        addSubview(mainCard)

        let card = mainCard.contentContainer

        // Top bar
        topBar.wantsLayer = true
        configureActionButton(sizingModeBtn, action: #selector(actShowSizingModeMenu), horizontalPadding: 8)
        configureActionButton(markdownSourceBtn, action: #selector(actToggleMarkdownSource), horizontalPadding: 8)
        markdownSourceBtn.setAccessibilityLabel(
            GotooL10n.text("markdown.peek.tooltip.toggleSource", defaultValue: "Toggle Markdown Source")
        )
        configureActionButton(hexToggleBtn, action: #selector(actToggleHexMode), horizontalPadding: 8)
        hexToggleBtn.setAccessibilityLabel(
            GotooL10n.text("hex.peek.tooltip.toggle", defaultValue: "Hex View (⌘2)")
        )
        configureActionButton(markdownEditBtn, action: #selector(actEditMarkdown), horizontalPadding: 9)
        configureActionButton(openBtn, action: #selector(actOpen), horizontalPadding: 8)
        configureActionButton(openWithBtn, action: #selector(actOpenWith), horizontalPadding: 8)
        configureActionButton(shareBtn, action: #selector(actShare), horizontalPadding: 8)
        configureActionButton(addToHubBtn, action: #selector(actAddToHub), horizontalPadding: 8)
        configureActionButton(revealBtn, action: #selector(actRevealInFinder), horizontalPadding: 8)
        configureActionButton(infoBtn, action: #selector(actToggleInfoDrawer), horizontalPadding: 8)
        configureActionButton(closeBtn, action: #selector(actDismiss), horizontalPadding: 6)

        markdownSourceBtn.isHidden = true
        markdownEditBtn.isHidden = true
        hexToggleBtn.isHidden = true

        topBar.addSubview(titleLabel)
        for button in trailingTopBarButtons.reversed() {
            topBar.addSubview(button)
        }

        // Content host
        quickLookSurface.onNavigationKeyDown = { [weak self] event in
            self?.handleKeyEvent(event) ?? false
        }
        contentHost.addSubview(quickLookSurface)

        hexViewer.showsToolbar = true
        hexViewer.layoutMode = .standard16
        hexViewer.isHidden = true
        hexViewer.announcementService = announcementService
        hexViewer.onNavigationKeyDown = { [weak self] event in
            self?.handleKeyEvent(event) ?? false
        }
        contentHost.addSubview(hexViewer)

        // Markdown view
        markdownTextView.isEditable = false
        markdownTextView.isSelectable = true
        markdownTextView.isRichText = true
        markdownTextView.drawsBackground = false
        markdownTextView.isVerticallyResizable = true
        markdownTextView.isHorizontallyResizable = false
        markdownTextView.autoresizingMask = [.width]
        markdownTextView.textContainerInset = NSSize(width: 20, height: 16)
        markdownTextView.textContainer?.widthTracksTextView = true
        markdownTextView.delegate = markdownLinkDelegate

        markdownScrollView.documentView = markdownTextView
        markdownScrollView.hasVerticalScroller = true
        markdownScrollView.hasHorizontalScroller = false
        markdownScrollView.drawsBackground = true
        markdownScrollView.borderType = .noBorder
        markdownScrollView.isHidden = true
        contentHost.addSubview(markdownScrollView)

        // Folder summary view
        folderIconView.imageScaling = .scaleProportionallyUpOrDown
        folderSummaryView.isHidden = true
        folderSummaryView.addSubview(folderIconView)
        folderSummaryView.addSubview(folderNameLabel)
        folderSummaryView.addSubview(folderCountLabel)
        folderSummaryView.addSubview(folderPathLabel)
        contentHost.addSubview(folderSummaryView)

        // Placeholder view
        configureActionButton(placeholderActionBtn, action: #selector(actOpen), horizontalPadding: 12)
        placeholderView.isHidden = true
        placeholderView.addSubview(placeholderSymbolView)
        placeholderView.addSubview(placeholderTitleLabel)
        placeholderView.addSubview(placeholderSubtitleLabel)
        placeholderView.addSubview(placeholderActionBtn)
        contentHost.addSubview(placeholderView)

        // Info drawer
        infoDrawerScroll.documentView = infoDrawerDoc
        infoDrawerScroll.hasVerticalScroller = true
        infoDrawerScroll.hasHorizontalScroller = false
        infoDrawerScroll.drawsBackground = false
        infoDrawerScroll.borderType = .noBorder
        infoDrawerScroll.isHidden = true
        infoDivider.isHidden = true

        infoDrawerDoc.addSubview(infoHeaderLabel)
        for row in allInfoRows {
            infoDrawerDoc.addSubview(row)
        }

        // Bottom sibling filmstrip
        let filmstripFlow = NSCollectionViewFlowLayout()
        filmstripFlow.scrollDirection = .horizontal
        filmstripFlow.itemSize = resolvedFilmstripItemSize()
        filmstripFlow.minimumLineSpacing = 6
        filmstripFlow.minimumInteritemSpacing = 6
        filmstripFlow.sectionInset = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)

        filmstripCollectionView.collectionViewLayout = filmstripFlow
        filmstripCollectionView.dataSource = self
        filmstripCollectionView.delegate = self
        filmstripCollectionView.isSelectable = true
        filmstripCollectionView.allowsEmptySelection = false
        filmstripCollectionView.allowsMultipleSelection = false
        filmstripCollectionView.backgroundColors = [.clear]
        filmstripCollectionView.setAccessibilityRole(.list)
        filmstripCollectionView.setAccessibilityLabel(
            GotooL10n.text("peek.filmstrip.a11y.label", defaultValue: "Sibling Files Filmstrip")
        )
        filmstripCollectionView.register(
            PeekFilmstripItem.self,
            forItemWithIdentifier: PeekFilmstripItem.reuseIdentifier
        )
        filmstripCollectionView.onKeyboardFocusChanged = { [weak self] _ in
            self?.updateFilmstripKeyboardFocusIndicators()
        }

        filmstripScrollView.documentView = filmstripCollectionView
        filmstripScrollView.hasHorizontalScroller = true
        filmstripScrollView.hasVerticalScroller = false
        filmstripScrollView.autohidesScrollers = true
        filmstripScrollView.drawsBackground = false
        filmstripScrollView.borderType = .noBorder
        filmstripContainer.addSubview(filmstripScrollView)
        filmstripContainer.isHidden = true
        filmstripDivider.isHidden = true

        // Bottom bar
        configureActionButton(stepPrevBtn, action: #selector(actStepPrevious), horizontalPadding: 6)
        configureActionButton(stepNextBtn, action: #selector(actStepNext), horizontalPadding: 6)
        bottomBar.addSubview(stepPrevBtn)
        bottomBar.addSubview(counterLabel)
        bottomBar.addSubview(stepNextBtn)

        card.addSubview(contentHost)
        card.addSubview(infoDivider)
        card.addSubview(infoDrawerScroll)
        card.addSubview(filmstripDivider)
        card.addSubview(filmstripContainer)
        card.addSubview(bottomDivider)
        card.addSubview(bottomBar)
        card.addSubview(topBar)
        card.addSubview(topDivider)

        refreshTooltips()
        applyTheme()
    }

    private var allInfoRows: [PeekInfoRowView] {
        [kindRow, sizeRow, availabilityRow, modifiedRow, createdRow, pathRow, tagsRow, permissionsRow]
    }

    private func configureActionButton(_ button: GotooPillButton, action: Selector, horizontalPadding: CGFloat) {
        button.horizontalPadding = horizontalPadding
        button.verticalPadding = 3
        button.target = self
        button.action = action
    }

    // MARK: - Key-View Loop & Announcements

    internal var keyViewLoopRootsForContainer: [NSView] {
        [topBar, contentHost, infoDrawerScroll, filmstripContainer, bottomBar]
    }

    @discardableResult
    public func rebuildKeyViewLoop() -> [NSView] {
        let loop = GotooKeyViewLoop.rebuild(
            in: window,
            orderedRoots: keyViewLoopRootsForContainer,
            allowZeroAlphaSubtrees: [topBar],
            preferredInitialFirstResponder: self
        )
        if let firstControl = loop.first, firstControl !== self {
            self.nextKeyView = firstControl
        }
        if let win = window,
            let currentFR = win.firstResponder as? NSView,
            currentFR.isDescendant(of: self),
            currentFR !== self
        {
            let isDisabledControl = (currentFR as? NSControl)?.isEnabled == false
            if currentFR.isHiddenOrHasHiddenAncestor || isDisabledControl {
                win.makeFirstResponder(self)
            }
        }
        return loop
    }

    private func postAnnouncement(_ message: String, priority: NSAccessibilityPriorityLevel = .medium) {
        announcementService.announce(
            message,
            priority: priority,
            channel: .inWindowPeek,
            element: window ?? self
        )
    }

    // MARK: - Tooltips

    public func refreshTooltips() {
        let modeTitle = InWindowPeekPolicy.sizingModeTitle(for: currentSizingMode)
        sizingModeBtn.toolTip = "\(GotooL10n.text("peek.sizingMode.tooltip", defaultValue: "Window Sizing Mode")): \(modeTitle)"
        sizingModeBtn.setAccessibilityLabel(
            "\(GotooL10n.text("peek.sizingMode.tooltip", defaultValue: "Window Sizing Mode")), \(modeTitle)"
        )
        openBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("peek.action.open", defaultValue: "Open"),
            action: .openSelected
        )
        openWithBtn.toolTip = GotooL10n.text("peek.action.openWith", defaultValue: "Open With")
        shareBtn.toolTip = GotooL10n.text("peek.action.share", defaultValue: "Share")
        addToHubBtn.toolTip = GotooL10n.text("peek.action.addToHub", defaultValue: "Add to Project Hub")
        revealBtn.toolTip = GotooL10n.text("peek.action.showInFinder", defaultValue: "Show in Finder")
        infoBtn.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("peek.action.info", defaultValue: "Info"),
            action: .showInfo
        )
        closeBtn.toolTip = "\(GotooL10n.text("peek.action.close", defaultValue: "Close")) (Esc)"
        hexToggleBtn.toolTip =
            isHexModeActive
            ? GotooL10n.text("hex.peek.tooltip.defaultView", defaultValue: "Default Preview (⌘1)")
            : GotooL10n.text("hex.peek.tooltip.toggle", defaultValue: "Hex View (⌘2)")
        stepPrevBtn.toolTip = "\(GotooL10n.text("peek.nav.previous", defaultValue: "Previous Item")) (←)"
        stepNextBtn.toolTip = "\(GotooL10n.text("peek.nav.next", defaultValue: "Next Item")) (→)"
    }

    public func setSizingMode(_ mode: PeekSizingMode) {
        currentSizingMode = mode
        refreshTooltips()
    }

    public func setFilmstripEntries(_ entries: [FileEntry], activeIndex: Int) {
        filmstripEntries = entries
        let showFilmstrip = entries.count > 1
        filmstripContainer.isHidden = !showFilmstrip
        filmstripDivider.isHidden = !showFilmstrip
        filmstripCollectionView.reloadData()
        syncFilmstripSelection(to: activeIndex, scrollIntoView: true)
        needsLayout = true
    }

    private func syncFilmstripSelection(to index: Int, scrollIntoView: Bool) {
        guard filmstripEntries.indices.contains(index) else { return }
        let ip = IndexPath(item: index, section: 0)
        isSyncingFilmstripSelection = true
        filmstripCollectionView.selectionIndexPaths = [ip]
        isSyncingFilmstripSelection = false
        let showFocusRing = filmstripCollectionView.showsKeyboardFocusRing
        for visibleIP in filmstripCollectionView.indexPathsForVisibleItems() {
            if let cell = filmstripCollectionView.item(at: visibleIP) as? PeekFilmstripItem,
                let entry = filmstripEntries[safe: visibleIP.item]
            {
                let isSelectedItem = visibleIP == ip
                cell.updateSelected(isSelectedItem, entry: entry, keyboardFocused: showFocusRing && isSelectedItem)
            }
        }
        if scrollIntoView {
            filmstripCollectionView.scrollToItems(at: [ip], scrollPosition: .centeredHorizontally)
        }
    }

    private func updateFilmstripKeyboardFocusIndicators() {
        let showFocusRing = filmstripCollectionView.showsKeyboardFocusRing
        let selectedIPs = filmstripCollectionView.selectionIndexPaths
        for visibleIP in filmstripCollectionView.indexPathsForVisibleItems() {
            if let cell = filmstripCollectionView.item(at: visibleIP) as? PeekFilmstripItem {
                cell.setKeyboardFocused(showFocusRing && selectedIPs.contains(visibleIP))
            }
        }
    }

    internal func simulateFilmstripClickForTesting(index: Int) {
        guard filmstripEntries.indices.contains(index) else { return }
        let ip = IndexPath(item: index, section: 0)
        collectionView(filmstripCollectionView, didSelectItemsAt: [ip])
    }

    public func revealTopBar(animated: Bool = true) {
        isTopBarFaded = false
        let apply = {
            self.topBar.alphaValue = 1.0
            self.topDivider.alphaValue = 1.0
        }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.allowsImplicitAnimation = true
                self.topBar.animator().alphaValue = 1.0
                self.topDivider.animator().alphaValue = 1.0
            }
        } else {
            apply()
        }
        scheduleTopBarIdleFadeIfNeeded()
    }

    public func fadeTopBarForIdle(animated: Bool = true) {
        guard isStandaloneWindowMode, !isPointerInsideTopBar, !isMenuOpen, !isTopBarKeyboardFocused else {
            return
        }
        isTopBarFaded = true
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.24
                ctx.allowsImplicitAnimation = true
                self.topBar.animator().alphaValue = 0.0
                self.topDivider.animator().alphaValue = 0.0
            }
        } else {
            topBar.alphaValue = 0.0
            topDivider.alphaValue = 0.0
        }
    }

    private var isTopBarKeyboardFocused: Bool {
        guard let fr = window?.firstResponder as? NSView else { return false }
        return fr.isDescendant(of: topBar)
    }

    private func handleWindowFirstResponderChanged() {
        guard isStandaloneWindowMode else { return }
        if isTopBarKeyboardFocused {
            revealTopBar(animated: isTopBarFaded)
        } else if !isTopBarFaded {
            scheduleTopBarIdleFadeIfNeeded()
        }
    }

    private func scheduleTopBarIdleFadeIfNeeded() {
        cancelTopBarFadeTask()
        guard isStandaloneWindowMode, !isPointerInsideTopBar, !isMenuOpen, !isTopBarKeyboardFocused else { return }
        let delay = topBarIdleFadeDelay
        topBarFadeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.fadeTopBarForIdle(animated: true)
        }
    }

    private func cancelTopBarFadeTask() {
        topBarFadeTask?.cancel()
        topBarFadeTask = nil
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = pointerTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        pointerTrackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        handlePointerActivity(atWindowPoint: event.locationInWindow)
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        handlePointerActivity(atWindowPoint: event.locationInWindow)
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isPointerInsideTopBar = false
        if isStandaloneWindowMode {
            scheduleTopBarIdleFadeIfNeeded()
        }
    }

    private func handlePointerActivity(atWindowPoint windowPoint: NSPoint) {
        let localPoint = topBar.superview?.convert(windowPoint, from: nil) ?? .zero
        isPointerInsideTopBar = topBar.frame.contains(localPoint)
        if isStandaloneWindowMode {
            revealTopBar(animated: isTopBarFaded)
        }
    }

    // MARK: - Display & State Updates

    public func display(entry: FileEntry, index: Int, total: Int, preferHexMode: Bool = false) {
        cancelAllBackgroundTasks()
        currentEntry = entry
        currentIndex = index
        totalCount = total
        isShowingMarkdownSource = false
        markdownSourceBtn.isToggledOn = false
        isHexModeActive = false
        hexToggleBtn.isToggledOn = false
        loadedPermissionsEntryID = nil
        markdownRawText = ""
        markdownIsTruncatedLargeFile = false
        markdownFileSizeBytes = 0

        titleLabel.stringValue = entry.name
        counterLabel.stringValue = InWindowPeekPolicy.formatCounter(index: index, total: total)
        stepPrevBtn.isEnabled = index > 0
        stepNextBtn.isEnabled = index + 1 < total
        if filmstripEntries.indices.contains(index) {
            syncFilmstripSelection(to: index, scrollIntoView: true)
        }
        if isStandaloneWindowMode {
            revealTopBar(animated: false)
        }

        let resolvedDefaultKind = InWindowPeekPolicy.resolveContentKind(
            for: entry,
            ubiquitousStateProvider: { _ in nil },
            materializedLocalURLProvider: materializedLocalURLProvider
                ?? { InWindowPeekPolicy.resolvedMaterializedURLWithoutDownloading(for: $0) }
        )
        defaultContentKind = resolvedDefaultKind
        let initialKind: InWindowPeekContentKind
        if preferHexMode, let hexURL = InWindowPeekPolicy.hexEligibleURL(for: entry, defaultKind: resolvedDefaultKind) {
            initialKind = .hex(hexURL)
        } else {
            initialKind = resolvedDefaultKind
        }
        currentContentKind = initialKind
        applyActionButtonStates(for: entry, contentKind: initialKind)
        hideAllContentSurfaces()

        let needsCloudProbe =
            entry.cloudSyncState == nil
            && !entry.isRemote
            && entry.url.isFileURL
            && !ArchiveLocationURL.isArchiveURL(entry.url)
            && !initialKind.isNonDownloadingPlaceholder

        let deferPresentationForCloudProbe: Bool
        switch initialKind {
        case .markdown, .quickLook, .hex:
            deferPresentationForCloudProbe = needsCloudProbe && InWindowPeekPolicy.isCloudManagedPath(entry.url)
        case .activeDownload, .cloudOnly, .unmaterializedRemote, .unmaterializedArchive, .folder:
            deferPresentationForCloudProbe = false
        }

        if deferPresentationForCloudProbe {
            isAwaitingCloudProbe = true
            markdownSourceBtn.isHidden = true
            markdownEditBtn.isHidden = true
            hexToggleBtn.isHidden = true
        } else {
            presentContent(for: entry, kind: initialKind)
        }

        updateInfoDrawer(for: entry, contentKind: initialKind, folderItemCount: nil)
        if needsCloudProbe {
            startCloudProbe(
                for: entry,
                initialKind: initialKind,
                deferredPresentation: deferPresentationForCloudProbe
            )
        }
        refreshTooltips()
        needsLayout = true
        rebuildKeyViewLoop()

        let counterText = counterLabel.stringValue
        let baseMessage = counterText.isEmpty ? entry.name : "\(entry.name), \(counterText)"
        if !deferPresentationForCloudProbe,
            initialKind.isNonDownloadingPlaceholder,
            !placeholderTitleLabel.stringValue.isEmpty
        {
            postAnnouncement("\(baseMessage). \(placeholderTitleLabel.stringValue)")
        } else {
            postAnnouncement(baseMessage)
        }
    }

    private func applyActionButtonStates(for entry: FileEntry, contentKind: InWindowPeekContentKind) {
        let canReveal = !entry.isRemote && entry.url.isFileURL && !ArchiveLocationURL.isArchiveURL(entry.url)
        revealBtn.isEnabled = canReveal
        let canShare =
            !entry.isRemote
            && entry.url.isFileURL
            && !ArchiveLocationURL.isArchiveURL(entry.url)
            && !contentKind.isNonDownloadingPlaceholder
        shareBtn.isEnabled = canShare
        openWithBtn.isEnabled = !entry.isEffectiveFolder && contentKind != .activeDownload
        openBtn.isEnabled = contentKind != .activeDownload
    }

    private func presentContent(for entry: FileEntry, kind: InWindowPeekContentKind) {
        let baseKind = defaultContentKind ?? kind
        let canUseHex = InWindowPeekPolicy.hexEligibleURL(for: entry, defaultKind: baseKind) != nil
        switch kind {
        case .activeDownload:
            markdownSourceBtn.isHidden = true
            markdownEditBtn.isHidden = true
            hexToggleBtn.isHidden = true
            isHexModeActive = false
            hexToggleBtn.isToggledOn = false
            showPlaceholder(
                symbol: "arrow.down.circle",
                title: GotooL10n.text("peek.placeholder.downloading.title", defaultValue: "Still downloading"),
                subtitle: entry.name,
                actionTitle: nil
            )
        case .cloudOnly:
            markdownSourceBtn.isHidden = true
            markdownEditBtn.isHidden = true
            hexToggleBtn.isHidden = true
            isHexModeActive = false
            hexToggleBtn.isToggledOn = false
            showPlaceholder(
                symbol: "icloud.and.arrow.down",
                title: GotooL10n.text("peek.placeholder.cloudOnly.title", defaultValue: "In iCloud only. Open it to download it."),
                subtitle: entry.name,
                actionTitle: GotooL10n.text("peek.action.open", defaultValue: "Open")
            )
        case .unmaterializedRemote:
            markdownSourceBtn.isHidden = true
            markdownEditBtn.isHidden = true
            hexToggleBtn.isHidden = true
            isHexModeActive = false
            hexToggleBtn.isToggledOn = false
            showPlaceholder(
                symbol: "icloud.and.arrow.down",
                title: GotooL10n.text("peek.placeholder.remote.title", defaultValue: "Stored remotely. Open it to download it."),
                subtitle: entry.name,
                actionTitle: GotooL10n.text("peek.action.open", defaultValue: "Open")
            )
        case .unmaterializedArchive:
            markdownSourceBtn.isHidden = true
            markdownEditBtn.isHidden = true
            hexToggleBtn.isHidden = true
            isHexModeActive = false
            hexToggleBtn.isToggledOn = false
            showPlaceholder(
                symbol: "doc.zipper",
                title: GotooL10n.text("peek.placeholder.archive.title", defaultValue: "Inside archive. Open it to extract it."),
                subtitle: entry.name,
                actionTitle: GotooL10n.text("peek.action.open", defaultValue: "Open")
            )
        case .folder:
            markdownSourceBtn.isHidden = true
            markdownEditBtn.isHidden = true
            hexToggleBtn.isHidden = true
            isHexModeActive = false
            hexToggleBtn.isToggledOn = false
            showFolderSummary(for: entry)
        case .markdown(let mdURL):
            markdownSourceBtn.isHidden = false
            markdownEditBtn.isHidden = false
            hexToggleBtn.isHidden = !canUseHex
            isHexModeActive = false
            hexToggleBtn.isToggledOn = false
            showMarkdownPreview(for: mdURL)
        case .quickLook:
            markdownSourceBtn.isHidden = true
            markdownEditBtn.isHidden = true
            hexToggleBtn.isHidden = !canUseHex
            isHexModeActive = false
            hexToggleBtn.isToggledOn = false
            quickLookSurface.isHidden = false
            quickLookSurface.display(entry: entry)
        case .hex(let hexURL):
            markdownSourceBtn.isHidden = true
            markdownEditBtn.isHidden = true
            hexToggleBtn.isHidden = false
            isHexModeActive = true
            hexToggleBtn.isToggledOn = true
            hexViewer.isHidden = false
            _ = hexViewer.load(url: hexURL)
        }
    }

    private func startCloudProbe(
        for entry: FileEntry,
        initialKind: InWindowPeekContentKind,
        deferredPresentation: Bool
    ) {
        let token = displayToken
        let entryID = entry.id
        let probeURL = entry.url
        let provider = ubiquitousStateProviderForTesting ?? { FileService.ubiquitousSyncState(for: $0) }
        cloudProbeTask = Task { @MainActor [weak self] in
            let detached = Task.detached(priority: .userInitiated) { () -> CloudSyncState? in
                if Task.isCancelled { return nil }
                return provider(probeURL)
            }
            let probed = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }
            guard let self, !Task.isCancelled, self.displayToken == token, self.currentEntry?.id == entryID else {
                return
            }
            self.cloudProbeTask = nil
            self.isAwaitingCloudProbe = false

            let placeholderKind: InWindowPeekContentKind?
            switch probed {
            case .downloading:
                placeholderKind = .activeDownload
            case .cloudOnly:
                placeholderKind = .cloudOnly
            case .none, .local, .materialized, .uploading, .conflict, .error:
                placeholderKind = nil
            }

            if let placeholderKind {
                self.cancelFolderCountTask()
                self.cancelPermissionsTask()
                self.cancelMarkdownTasks()
                self.currentContentKind = placeholderKind
                self.applyActionButtonStates(for: entry, contentKind: placeholderKind)
                self.hideAllContentSurfaces()
                self.presentContent(for: entry, kind: placeholderKind)
                self.availabilityRow.setValue(InWindowPeekPolicy.availabilityLabel(for: entry, contentKind: placeholderKind))
                if entry.posixPermissions == nil {
                    self.permissionsRow.setValue("—")
                    self.loadedPermissionsEntryID = nil
                }
                self.needsLayout = true
                self.rebuildKeyViewLoop()
                return
            }

            if deferredPresentation {
                self.presentContent(for: entry, kind: initialKind)
                if self.isInfoDrawerVisible {
                    self.loadPOSIXPermissionsIfNeeded()
                }
                self.needsLayout = true
                self.rebuildKeyViewLoop()
            }
        }
    }

    public func setInfoDrawerVisible(_ visible: Bool) {
        guard isInfoDrawerVisible != visible else { return }
        isInfoDrawerVisible = visible
        infoBtn.isToggledOn = visible
        infoDivider.isHidden = !visible
        infoDrawerScroll.isHidden = !visible
        if visible {
            loadPOSIXPermissionsIfNeeded()
        } else {
            cancelPermissionsTask()
        }
        if isStandaloneWindowMode {
            revealTopBar(animated: isTopBarFaded)
        }
        needsLayout = true
        rebuildKeyViewLoop()
        postAnnouncement(
            visible
                ? GotooL10n.text("peek.a11y.infoDrawerShown", defaultValue: "Information drawer shown")
                : GotooL10n.text("peek.a11y.infoDrawerHidden", defaultValue: "Information drawer hidden")
        )
    }

    public func toggleInfoDrawer() {
        setInfoDrawerVisible(!isInfoDrawerVisible)
    }

    public func setShowingMarkdownSource(_ showSource: Bool) {
        let changed = isShowingMarkdownSource != showSource
        isShowingMarkdownSource = showSource
        markdownSourceBtn.isToggledOn = showSource
        renderMarkdownContent()
        if changed {
            postAnnouncement(
                showSource
                    ? GotooL10n.text("markdown.peek.a11y.showingSource", defaultValue: "Showing Markdown source")
                    : GotooL10n.text("markdown.peek.a11y.showingPreview", defaultValue: "Showing Markdown preview")
            )
        }
    }

    public func toggleMarkdownSource() {
        setShowingMarkdownSource(!isShowingMarkdownSource)
    }

    public func setHexMode(_ enabled: Bool) {
        guard let entry = currentEntry, !isAwaitingCloudProbe else { return }
        let baseKind = defaultContentKind ?? currentContentKind ?? .folder
        if enabled {
            guard let hexURL = InWindowPeekPolicy.hexEligibleURL(for: entry, defaultKind: baseKind) else {
                return
            }
            if isHexModeActive, case .hex(let activeURL) = currentContentKind, activeURL == hexURL {
                return
            }
            cancelMarkdownTasks()
            hideAllContentSurfaces()
            currentContentKind = .hex(hexURL)
            presentContent(for: entry, kind: .hex(hexURL))
            refreshTooltips()
            needsLayout = true
            rebuildKeyViewLoop()
            postAnnouncement(GotooL10n.text("hex.peek.a11y.showingHex", defaultValue: "Showing Hex view"))
        } else {
            guard isHexModeActive else { return }
            hideAllContentSurfaces()
            currentContentKind = baseKind
            presentContent(for: entry, kind: baseKind)
            refreshTooltips()
            needsLayout = true
            rebuildKeyViewLoop()
            postAnnouncement(GotooL10n.text("hex.peek.a11y.showingDefault", defaultValue: "Showing default preview"))
        }
    }

    public func toggleHexMode() {
        setHexMode(!isHexModeActive)
    }

    private func hideAllContentSurfaces() {
        quickLookSurface.clear()
        quickLookSurface.isHidden = true
        hexViewer.clear()
        hexViewer.isHidden = true
        markdownScrollView.isHidden = true
        folderSummaryView.isHidden = true
        placeholderView.isHidden = true
    }

    public func showRemoteDownloadState(for entry: FileEntry, state: InWindowPeekRemoteDownloadState) {
        guard currentEntry?.id == entry.id else { return }
        hideAllContentSurfaces()
        markdownSourceBtn.isHidden = true
        markdownEditBtn.isHidden = true
        hexToggleBtn.isHidden = true
        isHexModeActive = false
        hexToggleBtn.isToggledOn = false
        switch state {
        case .downloading:
            let title = GotooL10n.text("peek.placeholder.remote.downloading.title", defaultValue: "Downloading preview…")
            showPlaceholder(
                symbol: "arrow.down.circle",
                title: title,
                subtitle: entry.name,
                actionTitle: nil
            )
            postAnnouncement("\(title) \(entry.name)", priority: .medium)
        case .oversized(let limitMB):
            let fmt = GotooL10n.text(
                "peek.placeholder.remote.oversized.titleFormat",
                defaultValue: "Exceeds %lld MB Quick Look auto-download limit. Open to download manually."
            )
            let title = String(format: fmt, limitMB)
            showPlaceholder(
                symbol: "icloud.and.arrow.down",
                title: title,
                subtitle: entry.name,
                actionTitle: GotooL10n.text("peek.action.open", defaultValue: "Open")
            )
            postAnnouncement(title, priority: .medium)
        case .failed(let message):
            let title = GotooL10n.text("peek.placeholder.remote.failed.title", defaultValue: "Quick Look download failed")
            showPlaceholder(
                symbol: "exclamationmark.triangle",
                title: title,
                subtitle: message.isEmpty ? entry.name : message,
                actionTitle: GotooL10n.text("peek.action.open", defaultValue: "Open")
            )
            let spoken = message.isEmpty ? title : "\(title): \(message)"
            postAnnouncement(spoken, priority: .high)
        }
        needsLayout = true
        rebuildKeyViewLoop()
    }

    private func showPlaceholder(symbol: String, title: String, subtitle: String, actionTitle: String?) {
        placeholderSymbolView.symbolName = symbol
        placeholderTitleLabel.stringValue = title
        placeholderSubtitleLabel.stringValue = subtitle
        if let actionTitle {
            placeholderActionBtn.title = actionTitle
            placeholderActionBtn.isHidden = false
        } else {
            placeholderActionBtn.isHidden = true
        }
        placeholderView.isHidden = false
    }

    private func showFolderSummary(for entry: FileEntry) {
        folderIconView.image = ThumbnailService.shared.immediateIcon(for: entry, size: 128)
        folderNameLabel.stringValue = entry.name
        folderPathLabel.stringValue = displayPath(for: entry)
        folderCountLabel.stringValue = GotooL10n.text("peek.folder.counting", defaultValue: "Counting items…")
        folderSummaryView.isHidden = false

        let token = UUID()
        folderCountToken = token
        let stepToken = displayToken
        let folderURL = entry.url
        folderCountTask = Task { @MainActor [weak self] in
            let detached = Task.detached(priority: .userInitiated) { () -> Int? in
                if Task.isCancelled { return nil }
                let contents = try? FileManager.default.contentsOfDirectory(
                    at: folderURL,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )
                return contents?.count
            }
            let count = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }
            guard let self, !Task.isCancelled, self.displayToken == stepToken, self.folderCountToken == token, self.currentEntry?.id == entry.id else {
                return
            }
            self.folderCountTask = nil
            if let count {
                let format =
                    count == 1
                    ? GotooL10n.text("peek.folder.itemCount.singular", defaultValue: "%lld item")
                    : GotooL10n.text("peek.folder.itemCount.plural", defaultValue: "%lld items")
                let formatted = String(format: format, Int64(count))
                self.folderCountLabel.stringValue = formatted
                self.sizeRow.setValue(formatted)
                self.postAnnouncement("\(entry.name), \(formatted)", priority: .medium)
            } else {
                let unavailable = GotooL10n.text("peek.folder.itemCount.unavailable", defaultValue: "Items unavailable")
                self.folderCountLabel.stringValue = unavailable
                self.postAnnouncement("\(entry.name), \(unavailable)", priority: .medium)
            }
        }
    }

    private func showMarkdownPreview(for url: URL) {
        cancelMarkdownTasks()
        markdownRawText = ""
        markdownIsTruncatedLargeFile = false
        markdownFileSizeBytes = 0
        isMarkdownDocumentLoaded = false
        markdownTextView.textStorage?.setAttributedString(NSAttributedString())
        markdownScrollView.isHidden = false

        let token = displayToken
        let entryID = currentEntry?.id
        let loader = markdownDocumentLoaderForTesting ?? { try MarkdownDocumentService.loadDocument(from: $0) }
        markdownLoadTask = Task { @MainActor [weak self] in
            let detached = Task.detached(priority: .userInitiated) { () -> Result<MarkdownLoadedDocument, Error>? in
                if Task.isCancelled { return nil }
                do {
                    return .success(try loader(url))
                } catch {
                    return .failure(error)
                }
            }
            let loadedResult = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }
            guard let self, !Task.isCancelled, self.displayToken == token, self.currentEntry?.id == entryID,
                let loadedResult
            else {
                return
            }
            self.markdownLoadTask = nil
            switch loadedResult {
            case .success(let loaded):
                self.markdownRawText = loaded.text
                self.markdownIsTruncatedLargeFile = loaded.isTruncatedLargeFile
                self.markdownFileSizeBytes = loaded.fileSizeBytes
            case .failure(let error):
                self.markdownRawText = error.localizedDescription
                self.markdownIsTruncatedLargeFile = false
                self.markdownFileSizeBytes = 0
            }
            self.isMarkdownDocumentLoaded = true
            self.renderMarkdownContent()
        }
    }

    private func renderMarkdownContent() {
        cancelMarkdownRenderTask()
        guard isMarkdownDocumentLoaded, !markdownScrollView.isHidden else { return }

        let token = displayToken
        let renderToken = UUID()
        markdownRenderToken = renderToken
        let entryID = currentEntry?.id
        let rawText = markdownRawText
        let isTruncated = markdownIsTruncatedLargeFile
        let fileSizeBytes = markdownFileSizeBytes
        let showSource = isShowingMarkdownSource
        let theme = AppState.shared.resolvedTheme
        let fonts = MarkdownDocumentService.RenderFontSet.resolve(baseFontSize: 13.0)

        markdownRenderTask = Task { @MainActor [weak self] in
            let detached = Task.detached(priority: .userInitiated) { () -> MarkdownBackgroundRenderResult? in
                if Task.isCancelled { return nil }
                if showSource {
                    return MarkdownDocumentService.renderSourceInBackground(
                        rawText,
                        theme: theme,
                        baseFontSize: 13.0,
                        fonts: fonts
                    )
                }
                let notice =
                    isTruncated
                    ? MarkdownDocumentService.largeFileNotice(fileSizeBytes: fileSizeBytes)
                    : nil
                return MarkdownDocumentService.renderInBackground(
                    rawText,
                    theme: theme,
                    baseFontSize: 13.0,
                    fonts: fonts,
                    largeFileNotice: notice
                )
            }
            let rendered = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }
            guard let self,
                !Task.isCancelled,
                self.displayToken == token,
                self.markdownRenderToken == renderToken,
                self.currentEntry?.id == entryID,
                let rendered
            else {
                return
            }
            self.markdownRenderTask = nil
            self.markdownTextView.textStorage?.setAttributedString(rendered.attributedString)
        }
    }

    private func updateInfoDrawer(for entry: FileEntry, contentKind: InWindowPeekContentKind, folderItemCount: Int?) {
        kindRow.setValue(entry.localizedKind)
        if entry.isEffectiveFolder {
            if let folderItemCount {
                let format =
                    folderItemCount == 1
                    ? GotooL10n.text("peek.folder.itemCount.singular", defaultValue: "%lld item")
                    : GotooL10n.text("peek.folder.itemCount.plural", defaultValue: "%lld items")
                sizeRow.setValue(String(format: format, Int64(folderItemCount)))
            } else {
                sizeRow.setValue("—")
            }
        } else {
            sizeRow.setValue(FileSizeFormatter.formatCompact(entry.fileSize))
        }

        availabilityRow.setValue(InWindowPeekPolicy.availabilityLabel(for: entry, contentKind: contentKind))
        modifiedRow.setValue(entry.modificationDate.map { Self.infoDateFormatter.string(from: $0) } ?? "—")
        createdRow.setValue(entry.creationDate.map { Self.infoDateFormatter.string(from: $0) } ?? "—")
        pathRow.setValue(displayPath(for: entry))
        tagsRow.setValue(entry.tagNames.isEmpty ? "—" : entry.tagNames.joined(separator: ", "))

        if let existing = entry.posixPermissions {
            loadedPermissionsEntryID = entry.id
            permissionsRow.setValue(InWindowPeekPolicy.formatPOSIXPermissions(existing))
        } else {
            permissionsRow.setValue("—")
            if isInfoDrawerVisible {
                loadPOSIXPermissionsIfNeeded()
            }
        }
    }

    private func loadPOSIXPermissionsIfNeeded() {
        guard isInfoDrawerVisible,
            !isAwaitingCloudProbe,
            let entry = currentEntry,
            let contentKind = currentContentKind,
            entry.posixPermissions == nil,
            loadedPermissionsEntryID != entry.id,
            !contentKind.isNonDownloadingPlaceholder,
            !entry.isRemote,
            entry.url.isFileURL,
            !ArchiveLocationURL.isArchiveURL(entry.url)
        else {
            return
        }
        cancelPermissionsTask()
        let token = displayToken
        let permToken = UUID()
        permissionsToken = permToken
        let entryID = entry.id
        let targetURL = entry.url
        let provider = posixPermissionsProviderForTesting ?? { FileService.readPOSIXPermissions(for: $0) }
        permissionsTask = Task { @MainActor [weak self] in
            let detached = Task.detached(priority: .userInitiated) { () -> Int? in
                if Task.isCancelled { return nil }
                return provider(targetURL)
            }
            let permissions = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }
            guard let self,
                !Task.isCancelled,
                self.displayToken == token,
                self.permissionsToken == permToken,
                self.currentEntry?.id == entryID,
                self.isInfoDrawerVisible
            else {
                return
            }
            self.permissionsTask = nil
            self.loadedPermissionsEntryID = entryID
            self.permissionsRow.setValue(InWindowPeekPolicy.formatPOSIXPermissions(permissions))
        }
    }

    private func displayPath(for entry: FileEntry) -> String {
        if entry.url.isFileURL {
            return (entry.url.path as NSString).abbreviatingWithTildeInPath
        }
        return entry.url.absoluteString
    }

    internal func cancelAllBackgroundTasks() {
        displayToken = UUID()
        hexViewer.cancelSearch()
        cancelFolderCountTask()
        cancelCloudProbeTask()
        cancelPermissionsTask()
        cancelMarkdownTasks()
        cancelTopBarFadeTask()
    }

    private func cancelFolderCountTask() {
        folderCountToken = UUID()
        folderCountTask?.cancel()
        folderCountTask = nil
    }

    private func cancelCloudProbeTask() {
        cloudProbeTask?.cancel()
        cloudProbeTask = nil
        isAwaitingCloudProbe = false
    }

    private func cancelPermissionsTask() {
        permissionsToken = UUID()
        permissionsTask?.cancel()
        permissionsTask = nil
    }

    private func cancelMarkdownTasks() {
        markdownLoadTask?.cancel()
        markdownLoadTask = nil
        isMarkdownDocumentLoaded = false
        cancelMarkdownRenderTask()
    }

    private func cancelMarkdownRenderTask() {
        markdownRenderToken = UUID()
        markdownRenderTask?.cancel()
        markdownRenderTask = nil
    }

    // MARK: - Layout

    private static func lineHeightFloor(
        for label: NSTextField,
        fallbackFont: NSFont,
        extraPadding: CGFloat = 2
    ) -> CGFloat {
        let font = label.font ?? fallbackFont
        return ceil(font.ascender - font.descender) + extraPadding
    }

    private var trailingTopBarButtons: [GotooPillButton] {
        [
            closeBtn,
            infoBtn,
            sizingModeBtn,
            revealBtn,
            addToHubBtn,
            shareBtn,
            openWithBtn,
            openBtn,
            markdownEditBtn,
            markdownSourceBtn,
            hexToggleBtn,
        ]
    }

    private func resolvedFilmstripItemSize() -> NSSize {
        let side = DesignTokens.scaledDimension(48)
        return NSSize(width: side, height: side)
    }

    private var collapsibleTopBarButtons: [GotooPillButton] {
        [
            hexToggleBtn,
            markdownSourceBtn,
            markdownEditBtn,
            openBtn,
            openWithBtn,
            shareBtn,
            addToHubBtn,
            revealBtn,
            sizingModeBtn,
            infoBtn,
        ]
    }

    private struct TopBarLayoutMetrics {
        let shouldCollapse: Bool
        let wrapsButtons: Bool
        let buttonHeight: CGFloat
        let titleRowHeight: CGFloat
        let totalHeight: CGFloat
        let buttonRows: [[(button: GotooPillButton, width: CGFloat)]]
    }

    private func measuredTopBarButtonSize(for button: GotooPillButton, compactIconOnly: Bool) -> NSSize {
        let effectiveCompact = (button === closeBtn) ? true : compactIconOnly
        if button.compactIconOnly == effectiveCompact {
            return button.intrinsicContentSize
        }
        let previous = button.compactIconOnly
        button.compactIconOnly = effectiveCompact
        let size = button.intrinsicContentSize
        button.compactIconOnly = previous
        return size
    }

    private func resolvedTopBarLayoutMetrics(forWidth width: CGFloat, applyCompactState: Bool) -> TopBarLayoutMetrics {
        let visibleTrailing = trailingTopBarButtons.filter { !$0.isHidden }
        let gap: CGFloat = 6
        let horizontalPad: CGFloat = 12
        let titleX: CGFloat = 14
        let titleGap: CGFloat = 8
        let minTitleWidth: CGFloat = max(100, DesignTokens.scaledDimension(80))
        let baseBtnH = DesignTokens.scaledDimension(24)

        let expandedIntrinsicSizes = visibleTrailing.map { measuredTopBarButtonSize(for: $0, compactIconOnly: false) }
        let expandedBtnH = max(baseBtnH, expandedIntrinsicSizes.map { ceil($0.height) }.max() ?? baseBtnH)
        let expandedButtonsWidth: CGFloat =
            expandedIntrinsicSizes.reduce(0) { partial, size in
                partial + max(DesignTokens.minPointerTargetSize, max(expandedBtnH, ceil(size.width)))
            } + gap * CGFloat(max(0, visibleTrailing.count - 1))
        let requiredExpandedWidth = titleX + minTitleWidth + titleGap + expandedButtonsWidth + horizontalPad

        let shouldCollapse = InWindowPeekPolicy.shouldCollapseActionBar(
            cardWidth: width,
            textScale: DesignTokens.activeTextScale,
            requiredExpandedWidth: requiredExpandedWidth
        )
        if applyCompactState {
            if isActionBarCompactIconOnly != shouldCollapse {
                isActionBarCompactIconOnly = shouldCollapse
            }
            for btn in collapsibleTopBarButtons {
                btn.compactIconOnly = shouldCollapse
            }
        }

        let resolvedSizes = visibleTrailing.map { measuredTopBarButtonSize(for: $0, compactIconOnly: shouldCollapse) }
        let btnH = max(baseBtnH, resolvedSizes.map { ceil($0.height) }.max() ?? baseBtnH)
        let resolvedWidths: [(button: GotooPillButton, width: CGFloat)] = zip(visibleTrailing, resolvedSizes).map { button, size in
            (button, max(DesignTokens.minPointerTargetSize, max(btnH, ceil(size.width))))
        }
        let totalButtonsWidth: CGFloat =
            resolvedWidths.reduce(0) { $0 + $1.width } + gap * CGFloat(max(0, resolvedWidths.count - 1))
        let singleRowNeededWidth = titleX + minTitleWidth + titleGap + totalButtonsWidth + horizontalPad
        let wrapsButtons = !resolvedWidths.isEmpty && singleRowNeededWidth > width

        let titleFloor = Self.lineHeightFloor(for: titleLabel, fallbackFont: DesignTokens.fontTitle(13.0), extraPadding: 8)
        let singleRowHeight = max(DesignTokens.scaledDimension(40), max(titleFloor, btnH + 12))

        if !wrapsButtons {
            return TopBarLayoutMetrics(
                shouldCollapse: shouldCollapse,
                wrapsButtons: false,
                buttonHeight: btnH,
                titleRowHeight: singleRowHeight,
                totalHeight: singleRowHeight,
                buttonRows: [resolvedWidths]
            )
        }

        let maxRowWidth = max(btnH, width - horizontalPad * 2)
        var rows: [[(button: GotooPillButton, width: CGFloat)]] = []
        var currentRow: [(button: GotooPillButton, width: CGFloat)] = []
        var currentRowWidth: CGFloat = 0

        for item in resolvedWidths.reversed() {
            let nextWidth = currentRow.isEmpty ? item.width : (currentRowWidth + gap + item.width)
            if !currentRow.isEmpty && nextWidth > maxRowWidth {
                rows.append(currentRow)
                currentRow = [item]
                currentRowWidth = item.width
            } else {
                currentRow.append(item)
                currentRowWidth = nextWidth
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }

        let titleRowH = max(DesignTokens.scaledDimension(26), titleFloor)
        let verticalPad: CGFloat = 6
        let rowGap: CGFloat = 6
        let buttonRowsH = CGFloat(rows.count) * btnH + CGFloat(max(0, rows.count - 1)) * rowGap
        let totalHeight = max(singleRowHeight, verticalPad + titleRowH + rowGap + buttonRowsH + verticalPad)
        return TopBarLayoutMetrics(
            shouldCollapse: shouldCollapse,
            wrapsButtons: true,
            buttonHeight: btnH,
            titleRowHeight: titleRowH,
            totalHeight: totalHeight,
            buttonRows: rows
        )
    }

    internal var currentChromeHeight: CGFloat {
        let referenceWidth: CGFloat
        if mainCard.contentContainer.bounds.width > 40 {
            referenceWidth = mainCard.contentContainer.bounds.width
        } else if bounds.width > 40 {
            referenceWidth = bounds.width
        } else {
            referenceWidth = InWindowPeekPolicy.defaultWindowSize.width
        }
        let topH = resolvedTopBarLayoutMetrics(forWidth: referenceWidth, applyCompactState: false).totalHeight
        let bottomBtnH = scaledBottomBarButtonHeight()
        let counterFloor = Self.lineHeightFloor(for: counterLabel, fallbackFont: DesignTokens.fontMonoDigits(12.0), extraPadding: 8)
        let bottomH = max(DesignTokens.scaledDimension(36), max(counterFloor, bottomBtnH + 12))
        let filmstripH: CGFloat = filmstripContainer.isHidden ? 0 : (resolvedFilmstripItemSize().height + 12 + DesignTokens.strokeHairline)
        return (isStandaloneWindowMode ? 0 : topH + DesignTokens.strokeHairline) + bottomH + DesignTokens.strokeHairline + filmstripH
    }

    private func scaledBottomBarButtonHeight() -> CGFloat {
        let baseH = DesignTokens.scaledDimension(24)
        let intrinsicMax = ceil(max(stepPrevBtn.intrinsicContentSize.height, stepNextBtn.intrinsicContentSize.height))
        return max(baseH, intrinsicMax)
    }

    public override func layout() {
        super.layout()
        let b = bounds
        guard b.width > 40, b.height > 40 else { return }

        if isStandaloneWindowMode {
            mainCard.frame = b
        } else {
            let insetX: CGFloat = min(36, max(12, round(b.width * 0.04)))
            let insetY: CGFloat = min(32, max(12, round(b.height * 0.04)))
            let cardW = max(320, b.width - insetX * 2)
            let cardH = max(240, b.height - insetY * 2)
            mainCard.frame = NSRect(
                x: round((b.width - cardW) / 2),
                y: round((b.height - cardH) / 2),
                width: cardW,
                height: cardH
            )
        }

        let cardBounds = mainCard.contentContainer.bounds
        let cw = cardBounds.width
        let ch = cardBounds.height
        let topMetrics = resolvedTopBarLayoutMetrics(forWidth: cw, applyCompactState: true)
        let topH = topMetrics.totalHeight
        let bottomBtnH = scaledBottomBarButtonHeight()
        let counterFloor = Self.lineHeightFloor(for: counterLabel, fallbackFont: DesignTokens.fontMonoDigits(12.0), extraPadding: 8)
        let bottomH = max(DesignTokens.scaledDimension(36), max(counterFloor, bottomBtnH + 12))
        let hairline: CGFloat = DesignTokens.strokeHairline

        topBar.frame = NSRect(x: 0, y: ch - topH, width: cw, height: topH)
        topDivider.frame = NSRect(x: 0, y: ch - topH - hairline, width: cw, height: hairline)
        bottomBar.frame = NSRect(x: 0, y: 0, width: cw, height: bottomH)
        bottomDivider.frame = NSRect(x: 0, y: bottomH, width: cw, height: hairline)

        let showFilmstrip = !filmstripContainer.isHidden
        let filmstripH: CGFloat = showFilmstrip ? (resolvedFilmstripItemSize().height + 12) : 0
        if showFilmstrip {
            filmstripContainer.frame = NSRect(x: 0, y: bottomH + hairline, width: cw, height: filmstripH)
            filmstripScrollView.frame = filmstripContainer.bounds
            filmstripDivider.frame = NSRect(x: 0, y: bottomH + hairline + filmstripH, width: cw, height: hairline)
            if let flow = filmstripCollectionView.collectionViewLayout as? NSCollectionViewFlowLayout {
                let targetItemSize = resolvedFilmstripItemSize()
                if flow.itemSize != targetItemSize {
                    flow.itemSize = targetItemSize
                    flow.invalidateLayout()
                }
            }
        } else {
            filmstripContainer.frame = .zero
            filmstripDivider.frame = .zero
        }

        layoutTopBar(width: cw, height: topH, metrics: topMetrics)
        layoutBottomBar(width: cw, height: bottomH, buttonHeight: bottomBtnH)

        let bodyY = bottomH + hairline + (showFilmstrip ? filmstripH + hairline : 0)
        let bodyTop = isStandaloneWindowMode ? ch : (ch - topH - hairline)
        let bodyH = max(0, bodyTop - bodyY)
        let drawerTop = ch - topH - hairline
        let drawerH = max(0, drawerTop - bodyY)
        let drawerW: CGFloat = isInfoDrawerVisible ? min(248, max(180, floor(cw * 0.32))) : 0

        if isInfoDrawerVisible {
            let contentW = max(0, cw - drawerW - hairline)
            contentHost.frame = NSRect(x: 0, y: bodyY, width: contentW, height: bodyH)
            infoDivider.frame = NSRect(x: contentW, y: bodyY, width: hairline, height: drawerH)
            infoDrawerScroll.frame = NSRect(x: contentW + hairline, y: bodyY, width: drawerW, height: drawerH)
            layoutInfoDrawer(width: drawerW, minHeight: drawerH)
        } else {
            contentHost.frame = NSRect(x: 0, y: bodyY, width: cw, height: bodyH)
            infoDivider.frame = .zero
            infoDrawerScroll.frame = .zero
        }

        markdownScrollView.automaticallyAdjustsContentInsets = false
        markdownScrollView.contentInsets = NSEdgeInsets(
            top: isStandaloneWindowMode ? topH : 0,
            left: 0,
            bottom: 0,
            right: 0
        )

        layoutContentHost()
    }

    private func layoutTopBar(width: CGFloat, height: CGFloat, metrics: TopBarLayoutMetrics) {
        let btnH = metrics.buttonHeight
        let gap: CGFloat = 6
        let horizontalPad: CGFloat = 12
        let titleX: CGFloat = 14

        if !metrics.wrapsButtons {
            let btnY = round((height - btnH) / 2)
            var cursorX = width - horizontalPad
            for item in metrics.buttonRows.first ?? [] {
                cursorX -= item.width
                item.button.frame = NSRect(x: cursorX, y: btnY, width: item.width, height: btnH)
                cursorX -= gap
            }
            let titleW = max(40, cursorX - titleX - 4)
            titleLabel.frame = NSRect(x: titleX, y: 0, width: titleW, height: height)
            return
        }

        let verticalPad: CGFloat = 6
        let rowGap: CGFloat = 6
        let titleY = height - verticalPad - metrics.titleRowHeight
        let titleW = max(40, width - titleX - horizontalPad)
        titleLabel.frame = NSRect(x: titleX, y: titleY, width: titleW, height: metrics.titleRowHeight)

        var rowTopY = titleY - rowGap
        for row in metrics.buttonRows {
            let btnY = rowTopY - btnH
            var cursorX = horizontalPad
            for item in row {
                item.button.frame = NSRect(x: cursorX, y: btnY, width: item.width, height: btnH)
                cursorX += item.width + gap
            }
            rowTopY = btnY - rowGap
        }
    }

    private func layoutBottomBar(width: CGFloat, height: CGFloat, buttonHeight: CGFloat) {
        let btnH = buttonHeight
        let btnW = max(DesignTokens.scaledDimension(28), btnH)
        let btnY = round((height - btnH) / 2)
        let gap: CGFloat = 10
        let counterFont = counterLabel.font ?? DesignTokens.fontMonoDigits(12.0)
        let counterTextW = ceil((counterLabel.stringValue as NSString).size(withAttributes: [.font: counterFont]).width) + 12
        let desiredCounterW = max(DesignTokens.scaledDimension(96), counterTextW)
        let maxAvailableCounterW = max(48, width - (btnW + gap) * 2 - 24)
        let counterW = min(desiredCounterW, maxAvailableCounterW)
        let totalW = btnW + gap + counterW + gap + btnW
        let startX = round((width - totalW) / 2)

        stepPrevBtn.frame = NSRect(x: startX, y: btnY, width: btnW, height: btnH)
        counterLabel.frame = NSRect(x: startX + btnW + gap, y: 0, width: counterW, height: height)
        stepNextBtn.frame = NSRect(x: startX + btnW + gap + counterW + gap, y: btnY, width: btnW, height: btnH)
    }

    private func layoutContentHost() {
        let b = contentHost.bounds
        quickLookSurface.frame = b
        hexViewer.frame = b
        markdownScrollView.frame = b
        markdownTextView.textContainer?.containerSize = NSSize(
            width: max(200, b.width - 40),
            height: CGFloat.greatestFiniteMagnitude
        )

        folderSummaryView.frame = b
        let iconSize: CGFloat = 84
        let folderPathH = max(
            DesignTokens.scaledDimension(18),
            Self.lineHeightFloor(for: folderPathLabel, fallbackFont: DesignTokens.fontSmall(11.0))
        )
        let folderCountH = max(
            DesignTokens.scaledDimension(20),
            Self.lineHeightFloor(for: folderCountLabel, fallbackFont: DesignTokens.fontBody(12.5))
        )
        let folderNameH = max(
            DesignTokens.scaledDimension(24),
            Self.lineHeightFloor(for: folderNameLabel, fallbackFont: DesignTokens.fontTitle(16.0))
        )
        let folderGap: CGFloat = 6
        let folderIconGap: CGFloat = 12
        let folderBlockH = iconSize + folderIconGap + folderNameH + folderGap + folderCountH + folderGap + folderPathH
        let folderBaseY = round((b.height - folderBlockH) / 2)
        let textW = max(160, b.width - 48)
        let textX = round((b.width - textW) / 2)
        var folderY = folderBaseY
        folderPathLabel.frame = NSRect(x: textX, y: folderY, width: textW, height: folderPathH)
        folderY += folderPathH + folderGap
        folderCountLabel.frame = NSRect(x: textX, y: folderY, width: textW, height: folderCountH)
        folderY += folderCountH + folderGap
        folderNameLabel.frame = NSRect(x: textX, y: folderY, width: textW, height: folderNameH)
        folderY += folderNameH + folderIconGap
        folderIconView.frame = NSRect(
            x: round((b.width - iconSize) / 2),
            y: folderY,
            width: iconSize,
            height: iconSize
        )

        placeholderView.frame = b
        let showAction = !placeholderActionBtn.isHidden
        let actionH: CGFloat =
            showAction
            ? max(DesignTokens.scaledDimension(28), ceil(placeholderActionBtn.intrinsicContentSize.height))
            : 0
        let actionGap: CGFloat = showAction ? 14 : 0
        let phSubtitleH = max(
            DesignTokens.scaledDimension(18),
            Self.lineHeightFloor(for: placeholderSubtitleLabel, fallbackFont: DesignTokens.fontSmall(11.5))
        )
        let phTitleH = max(
            DesignTokens.scaledDimension(22),
            Self.lineHeightFloor(for: placeholderTitleLabel, fallbackFont: DesignTokens.fontTitle(14.0))
        )
        let phTextGap: CGFloat = 6
        let phSymbolGap: CGFloat = 12
        let phSymbolH: CGFloat = 44
        let phBlockH: CGFloat = phSymbolH + phSymbolGap + phTitleH + phTextGap + phSubtitleH + actionGap + actionH
        var phY = round((b.height - phBlockH) / 2)
        if showAction {
            let btnW = max(DesignTokens.scaledDimension(96), ceil(placeholderActionBtn.intrinsicContentSize.width))
            placeholderActionBtn.frame = NSRect(x: round((b.width - btnW) / 2), y: phY, width: btnW, height: actionH)
            phY += actionH + actionGap
        }
        placeholderSubtitleLabel.frame = NSRect(x: textX, y: phY, width: textW, height: phSubtitleH)
        phY += phSubtitleH + phTextGap
        placeholderTitleLabel.frame = NSRect(x: textX, y: phY, width: textW, height: phTitleH)
        phY += phTitleH + phSymbolGap
        placeholderSymbolView.frame = NSRect(x: round((b.width - 48) / 2), y: phY, width: 48, height: phSymbolH)
    }

    private func layoutInfoDrawer(width: CGFloat, minHeight: CGFloat) {
        let padX: CGFloat = 14
        let contentW = max(120, width - padX * 2)
        var y: CGFloat = 12
        let headerH = max(
            DesignTokens.scaledDimension(20),
            Self.lineHeightFloor(for: infoHeaderLabel, fallbackFont: DesignTokens.fontSection(12.0))
        )
        infoHeaderLabel.frame = NSRect(x: padX, y: y, width: contentW, height: headerH)
        y += headerH + 8

        let rowH = PeekInfoRowView.preferredRowHeight
        for row in allInfoRows {
            row.frame = NSRect(x: padX, y: y, width: contentW, height: rowH)
            y += rowH + 6
        }

        infoDrawerDoc.frame = NSRect(x: 0, y: 0, width: width, height: max(minHeight, y + 12))
    }

    // MARK: - Text Scale & Theme

    public func applyTextScale() {
        titleLabel.font = DesignTokens.fontTitle(13.0)
        counterLabel.font = DesignTokens.fontMonoDigits(12.0)

        folderNameLabel.font = DesignTokens.fontTitle(16.0)
        folderCountLabel.font = DesignTokens.fontBody(12.5)
        folderPathLabel.font = DesignTokens.fontSmall(11.0)

        placeholderTitleLabel.font = DesignTokens.fontTitle(14.0)
        placeholderSubtitleLabel.font = DesignTokens.fontSmall(11.5)

        infoHeaderLabel.font = DesignTokens.fontSection(12.0)
        for row in allInfoRows {
            row.applyTextScale()
        }

        for btn in [
            sizingModeBtn,
            hexToggleBtn,
            markdownSourceBtn,
            markdownEditBtn,
            openBtn,
            openWithBtn,
            shareBtn,
            addToHubBtn,
            revealBtn,
            infoBtn,
            closeBtn,
            placeholderActionBtn,
            stepPrevBtn,
            stepNextBtn,
        ] {
            btn.invalidateIntrinsicContentSize()
            btn.needsDisplay = true
        }

        if let flow = filmstripCollectionView.collectionViewLayout as? NSCollectionViewFlowLayout {
            flow.itemSize = resolvedFilmstripItemSize()
            flow.invalidateLayout()
        }
        if !filmstripEntries.isEmpty {
            filmstripCollectionView.reloadData()
            syncFilmstripSelection(to: currentIndex, scrollIntoView: false)
        }

        if !markdownScrollView.isHidden {
            renderMarkdownContent()
        }
        hexViewer.applyTextScale()
        needsLayout = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor =
            isStandaloneWindowMode
            ? theme.surfaceBackground.cgColor
            : NSColor.black.withAlphaComponent(theme.isDark ? 0.56 : 0.36).cgColor

        mainCard.applyTheme()
        topBar.backgroundColor =
            isStandaloneWindowMode
            ? theme.surfaceBackground.withAlphaComponent(theme.isDark ? 0.84 : 0.88)
            : .clear
        topDivider.lineColor = theme.hairline
        filmstripDivider.lineColor = theme.hairline
        bottomDivider.lineColor = theme.hairline
        infoDivider.lineColor = theme.hairline

        titleLabel.textColor = theme.inkPrimary
        counterLabel.textColor = theme.inkSecondary

        folderNameLabel.textColor = theme.inkPrimary
        folderCountLabel.textColor = theme.inkSecondary
        folderPathLabel.textColor = theme.inkTertiary

        placeholderSymbolView.tintColor = theme.inkSecondary
        placeholderTitleLabel.textColor = theme.inkPrimary
        placeholderSubtitleLabel.textColor = theme.inkSecondary
        placeholderActionBtn.applyTheme()

        infoHeaderLabel.textColor = theme.inkSecondary
        infoDrawerScroll.applyThemeToScrollers()
        for row in allInfoRows {
            row.applyTheme()
        }

        markdownScrollView.backgroundColor = theme.surfaceBackground
        markdownScrollView.applyThemeToScrollers()
        markdownTextView.linkTextAttributes = [
            .foregroundColor: theme.accent,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]

        quickLookSurface.applyTheme()
        hexViewer.applyTheme()

        for btn in [
            sizingModeBtn,
            hexToggleBtn,
            markdownSourceBtn,
            markdownEditBtn,
            openBtn,
            openWithBtn,
            shareBtn,
            addToHubBtn,
            revealBtn,
            infoBtn,
            closeBtn,
            stepPrevBtn,
            stepNextBtn,
        ] {
            btn.applyTheme()
        }

        for visibleIP in filmstripCollectionView.indexPathsForVisibleItems() {
            if let cell = filmstripCollectionView.item(at: visibleIP) as? PeekFilmstripItem,
                let entry = filmstripEntries[safe: visibleIP.item]
            {
                cell.updateSelected(visibleIP.item == currentIndex, entry: entry)
            }
        }

        applyTextScale()
    }

    // MARK: - Mouse & Keyboard Handling

    public override func mouseDown(with event: NSEvent) {
        if !isStandaloneWindowMode {
            let point = convert(event.locationInWindow, from: nil)
            if !mainCard.frame.contains(point) {
                onDismiss?()
                return
            }
        }
        super.mouseDown(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        if handleKeyEvent(event) {
            return
        }
        super.keyDown(with: event)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleKeyEvent(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func cancelOperation(_ sender: Any?) {
        onDismiss?()
    }

    private var isFocusableControlFocused: Bool {
        guard let responder = window?.firstResponder as? NSView,
            responder !== self,
            responder.isDescendant(of: self)
        else {
            return false
        }
        return responder is NSControl || responder is GotooFocusableView
    }

    @discardableResult
    internal func handleKeyEvent(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let editingHexInput = !hexViewer.isHidden && hexViewer.isEditingTextInput
        let hexTableFocused = !hexViewer.isHidden && hexViewer.isByteTableFirstResponder
        if mods.isEmpty {
            switch event.keyCode {
            case 53:  // Esc
                onDismiss?()
                return true
            case 49:  // Space
                if editingHexInput || isFocusableControlFocused { return false }
                onDismiss?()
                return true
            case 123:  // Left arrow
                if editingHexInput || hexTableFocused { return false }
                onStepPrevious?()
                return true
            case 124:  // Right arrow
                if editingHexInput || hexTableFocused { return false }
                onStepNext?()
                return true
            default:
                break
            }
        }
        if mods == .command, let ch = event.charactersIgnoringModifiers?.lowercased() {
            if ch == "1" {
                setHexMode(false)
                return true
            }
            if ch == "2" {
                setHexMode(true)
                return true
            }
            if ch == "y" {
                onRequestSystemQuickLook?()
                return true
            }
            if ch == "i" {
                toggleInfoDrawer()
                return true
            }
        }
        return false
    }

    // MARK: - Actions

    @objc private func actDismiss() {
        onDismiss?()
    }

    @objc private func actStepPrevious() {
        onStepPrevious?()
    }

    @objc private func actStepNext() {
        onStepNext?()
    }

    private func presentTopBarMenu(_ menu: NSMenu, from anchorView: NSView) {
        isMenuOpen = true
        cancelTopBarFadeTask()
        if isStandaloneWindowMode && isTopBarFaded {
            revealTopBar(animated: false)
        }
        defer {
            isMenuOpen = false
            scheduleTopBarIdleFadeIfNeeded()
        }
        if let menuPresenterForTesting {
            menuPresenterForTesting(menu, anchorView)
            return
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchorView.bounds.minY - 4), in: anchorView)
    }

    @objc private func actShowSizingModeMenu() {
        let menu = NSMenu(title: GotooL10n.text("peek.sizingMode.tooltip", defaultValue: "Window Sizing Mode"))
        for mode in PeekSizingMode.allCases {
            let item = NSMenuItem(
                title: InWindowPeekPolicy.sizingModeTitle(for: mode),
                action: #selector(actSelectSizingMode(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (mode == currentSizingMode) ? .on : .off
            menu.addItem(item)
        }
        presentTopBarMenu(menu, from: sizingModeBtn)
    }

    @objc private func actSelectSizingMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
            let mode = PeekSizingMode(rawValue: raw)
        else {
            return
        }
        let changed = mode != currentSizingMode
        setSizingMode(mode)
        onSizingModeChanged?(mode)
        if changed {
            let prefix = GotooL10n.text("peek.sizingMode.tooltip", defaultValue: "Window Sizing Mode")
            let modeTitle = InWindowPeekPolicy.sizingModeTitle(for: mode)
            postAnnouncement("\(prefix): \(modeTitle)")
        }
    }

    @objc private func actToggleInfoDrawer() {
        toggleInfoDrawer()
    }

    @objc private func actToggleMarkdownSource() {
        toggleMarkdownSource()
    }

    @objc private func actToggleHexMode() {
        toggleHexMode()
    }

    @objc private func actEditMarkdown() {
        guard case .markdown(let url) = currentContentKind else { return }
        onDismiss?()
        onOpenInMarkdownEditor?(url)
    }

    @objc private func actOpen() {
        guard let entry = currentEntry else { return }
        onOpen?(entry)
    }

    @objc private func actShare() {
        guard let entry = currentEntry else { return }
        onShare?(entry, shareBtn)
    }

    @objc private func actRevealInFinder() {
        guard let entry = currentEntry else { return }
        onRevealInFinder?(entry)
    }

    @objc private func actOpenWith() {
        guard let entry = currentEntry else { return }
        activeMenuTargetEntry = entry
        let menu = NSMenu(title: GotooL10n.text("peek.action.openWith", defaultValue: "Open With"))
        let apps = applicationsForOpenWith(entry: entry)
        if apps.isEmpty {
            let emptyItem = NSMenuItem(
                title: GotooL10n.text("peek.openWith.noApps", defaultValue: "No Applications Available"),
                action: nil,
                keyEquivalent: ""
            )
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            for appURL in apps {
                let appName = appURL.deletingPathExtension().lastPathComponent
                let item = NSMenuItem(title: appName, action: #selector(actSelectOpenWithApp(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = appURL
                let icon = NSWorkspace.shared.icon(forFile: appURL.path)
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
                menu.addItem(item)
            }
        }
        presentTopBarMenu(menu, from: openWithBtn)
    }

    @objc private func actSelectOpenWithApp(_ sender: NSMenuItem) {
        guard let entry = activeMenuTargetEntry ?? currentEntry,
            let appURL = sender.representedObject as? URL
        else { return }
        onOpenWithApplication?(entry, appURL)
    }

    @objc private func actAddToHub() {
        guard let entry = currentEntry else { return }
        activeMenuTargetEntry = entry
        let hubs = AppState.shared.settings.projectHubs
        let menu = NSMenu(title: GotooL10n.text("peek.action.addToHub", defaultValue: "Add to Project Hub"))
        if hubs.isEmpty {
            let createItem = NSMenuItem(
                title: GotooL10n.text("peek.hub.createNew", defaultValue: "New Project Hub…"),
                action: #selector(actCreateNewProjectHub),
                keyEquivalent: ""
            )
            createItem.target = self
            menu.addItem(createItem)
        } else {
            for hub in hubs {
                let item = NSMenuItem(title: hub.name, action: #selector(actSelectProjectHub(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = hub.id
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let createItem = NSMenuItem(
                title: GotooL10n.text("peek.hub.createNew", defaultValue: "New Project Hub…"),
                action: #selector(actCreateNewProjectHub),
                keyEquivalent: ""
            )
            createItem.target = self
            menu.addItem(createItem)
        }
        presentTopBarMenu(menu, from: addToHubBtn)
    }

    @objc private func actSelectProjectHub(_ sender: NSMenuItem) {
        guard let entry = activeMenuTargetEntry ?? currentEntry,
            let hubID = sender.representedObject as? UUID
        else { return }
        onAddToProjectHub?(entry, hubID)
    }

    @objc private func actCreateNewProjectHub() {
        onDismiss?()
        onCreateProjectHub?()
    }

    private func applicationsForOpenWith(entry: FileEntry) -> [URL] {
        let isLocalFile = !entry.isRemote && entry.url.isFileURL && !ArchiveLocationURL.isArchiveURL(entry.url)
        if isLocalFile {
            return NSWorkspace.shared.urlsForApplications(toOpen: entry.url)
        }
        let rawExt = (entry.fileExtension.isEmpty ? entry.url.pathExtension : entry.fileExtension).lowercased()
        let contentType: UTType = rawExt.isEmpty ? .plainText : (UTType(filenameExtension: rawExt) ?? .plainText)
        let resolved = NSWorkspace.shared.urlsForApplications(toOpen: contentType)
        if !resolved.isEmpty {
            return resolved
        }
        return NSWorkspace.shared.urlsForApplications(toOpen: .plainText)
    }
}

extension InWindowPeekOverlayView: NSCollectionViewDataSource, NSCollectionViewDelegate {
    public func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        filmstripEntries.count
    }

    public func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let item = collectionView.makeItem(
            withIdentifier: PeekFilmstripItem.reuseIdentifier,
            for: indexPath
        )
        guard let cell = item as? PeekFilmstripItem,
            let entry = filmstripEntries[safe: indexPath.item]
        else {
            return item
        }
        let isSelectedItem = indexPath.item == currentIndex
        cell.configure(
            entry: entry,
            selected: isSelectedItem,
            keyboardFocused: filmstripCollectionView.showsKeyboardFocusRing && isSelectedItem
        )
        return cell
    }

    public func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard !isSyncingFilmstripSelection,
            let target = indexPaths.sorted().first,
            filmstripEntries.indices.contains(target.item)
        else {
            return
        }
        syncFilmstripSelection(to: target.item, scrollIntoView: true)
        onJumpToIndex?(target.item)
    }
}

@MainActor
internal final class PeekFilmstripCollectionView: NSCollectionView {
    private(set) var showsKeyboardFocusRing: Bool = false
    var onKeyboardFocusChanged: ((Bool) -> Void)?

    var isKeyboardFocused: Bool {
        showsKeyboardFocusRing
            && window?.isKeyWindow == true
            && window?.firstResponder === self
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            showsKeyboardFocusRing = !isCurrentEventMouseClick()
            needsDisplay = true
            onKeyboardFocusChanged?(showsKeyboardFocusRing)
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            showsKeyboardFocusRing = false
            needsDisplay = true
            onKeyboardFocusChanged?(false)
        }
        return resigned
    }

    override func mouseDown(with event: NSEvent) {
        if showsKeyboardFocusRing {
            showsKeyboardFocusRing = false
            needsDisplay = true
            onKeyboardFocusChanged?(false)
        }
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if isKeyboardFocused && selectionIndexPaths.isEmpty {
            let rect = bounds.insetBy(dx: 1.5, dy: 1.5)
            if rect.width > 1, rect.height > 1 {
                GotooFocusableView.drawFocusRing(in: rect, cornerRadius: DesignTokens.radiusControl)
            }
        }
    }
}

@MainActor
private final class PeekFilmstripCardView: NSView {
    var backgroundColor: NSColor = .clear { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 0 { didSet { needsDisplay = true } }
    var borderColor: NSColor = .clear { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = 0 { didSet { needsDisplay = true } }
    var showsKeyboardFocusRing: Bool = false {
        didSet {
            if showsKeyboardFocusRing != oldValue {
                needsDisplay = true
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        if backgroundColor.alphaComponent > 0 {
            backgroundColor.setFill()
            if cornerRadius > 0 {
                NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            } else {
                bounds.fill()
            }
        }
        if showsKeyboardFocusRing {
            let focusRect = bounds.insetBy(dx: 1.5, dy: 1.5)
            if focusRect.width > 1, focusRect.height > 1 {
                GotooFocusableView.drawFocusRing(
                    in: focusRect,
                    cornerRadius: max(1, cornerRadius - 0.5),
                    lineWidth: 2.0
                )
            }
        } else if borderWidth > 0 && borderColor.alphaComponent > 0 {
            let inset = borderWidth / 2
            let rect = bounds.insetBy(dx: inset, dy: inset)
            let path =
                cornerRadius > 0
                ? NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
                : NSBezierPath(rect: rect)
            path.lineWidth = borderWidth
            borderColor.setStroke()
            path.stroke()
        }
    }
}

@MainActor
public final class PeekFilmstripItem: NSCollectionViewItem {
    public static let reuseIdentifier = NSUserInterfaceItemIdentifier("PeekFilmstripItem")

    private let card = PeekFilmstripCardView(frame: .zero)
    private let thumb = NSImageView(frame: .zero)
    private var currentEntryID: String = ""
    private var currentEntry: FileEntry?

    internal var thumbViewForTesting: NSImageView { thumb }
    internal var showsKeyboardFocusRingForTesting: Bool { card.showsKeyboardFocusRing }

    public override var isSelected: Bool {
        didSet {
            if isSelected != oldValue {
                applySelectionAppearance()
            }
        }
    }

    public override func loadView() {
        view = card
        card.cornerRadius = DesignTokens.radiusControl
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.cell)
        card.setAccessibilityHelp(
            GotooL10n.text(
                "peek.filmstrip.a11y.itemHelp",
                defaultValue: "Click to preview this file, or use Left and Right Arrow keys to step."
            )
        )

        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.setAccessibilityElement(false)
        thumb.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(thumb)

        NSLayoutConstraint.activate([
            thumb.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            thumb.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),
            thumb.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            thumb.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
        ])
    }

    public func configure(entry: FileEntry, selected: Bool, keyboardFocused: Bool = false) {
        currentEntryID = entry.id
        currentEntry = entry
        let targetID = entry.id
        thumb.image = ThumbnailService.shared.immediateIcon(for: entry, size: 36)
        if InWindowPeekPolicy.isEligibleForFilmstripThumbnail(entry) {
            ThumbnailService.shared.thumbnail(for: entry, size: 72) { [weak self] img in
                guard let self, self.currentEntryID == targetID else { return }
                self.thumb.image = img
            }
        }
        card.toolTip = entry.name
        updateSelected(selected, entry: entry, keyboardFocused: keyboardFocused)
    }

    public func updateSelected(_ selected: Bool, entry: FileEntry, keyboardFocused: Bool = false) {
        currentEntry = entry
        card.showsKeyboardFocusRing = keyboardFocused && selected
        if isSelected != selected {
            isSelected = selected
        } else {
            applySelectionAppearance()
        }
        updateAccessibilitySemantics()
    }

    public func setKeyboardFocused(_ focused: Bool) {
        card.showsKeyboardFocusRing = focused && isSelected
    }

    private func applySelectionAppearance() {
        let theme = AppState.shared.resolvedTheme
        card.backgroundColor = isSelected ? theme.rowSelected : .clear
        card.borderWidth = isSelected ? DesignTokens.strokeHairline : 0
        card.borderColor = isSelected ? theme.accent : .clear
        if !isSelected {
            card.showsKeyboardFocusRing = false
        }
        card.setAccessibilitySelected(isSelected)
    }

    private func updateAccessibilitySemantics() {
        guard let entry = currentEntry else {
            card.setAccessibilityLabel(nil)
            card.setAccessibilitySelected(isSelected)
            return
        }
        let kind = entry.localizedKind.trimmingCharacters(in: .whitespacesAndNewlines)
        card.setAccessibilityLabel(kind.isEmpty ? entry.name : "\(entry.name), \(kind)")
        card.setAccessibilitySelected(isSelected)
    }
}

@MainActor
private final class PeekInfoRowView: NSView, TextScaleResponsive {
    private let keyLabel: NSTextField
    private let valueLabel: NSTextField

    var valueText: String { valueLabel.stringValue }
    var keyLabelView: NSTextField { keyLabel }
    var valueLabelView: NSTextField { valueLabel }

    static var keyLabelHeight: CGFloat {
        let font = DesignTokens.fontSmall(10.5)
        return max(DesignTokens.scaledDimension(16), ceil(font.ascender - font.descender) + 2)
    }

    static var valueLabelHeight: CGFloat {
        let font = DesignTokens.fontMonoDigits(11.5)
        return max(DesignTokens.scaledDimension(18), ceil(font.ascender - font.descender) + 2)
    }

    static var rowGap: CGFloat { 2 }

    static var preferredRowHeight: CGFloat {
        max(DesignTokens.scaledDimension(38), keyLabelHeight + rowGap + valueLabelHeight + 2)
    }

    init(key: String) {
        keyLabel = NSTextField.gotooOpticallyCenteredLabel(
            key,
            font: DesignTokens.fontSmall(10.5),
            lineBreakMode: .byTruncatingTail
        )
        valueLabel = NSTextField.gotooOpticallyCenteredLabel(
            "—",
            font: DesignTokens.fontMonoDigits(11.5),
            lineBreakMode: .byTruncatingMiddle
        )
        valueLabel.isSelectable = true
        super.init(frame: .zero)
        GotooAccessibilityHelpers.associateLabel(keyLabel, with: valueLabel)
        addSubview(keyLabel)
        addSubview(valueLabel)
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setValue(_ text: String) {
        valueLabel.stringValue = text
        valueLabel.toolTip = text
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let keyH = Self.keyLabelHeight
        let valueH = Self.valueLabelHeight
        valueLabel.frame = NSRect(x: 0, y: 0, width: w, height: valueH)
        keyLabel.frame = NSRect(x: 0, y: valueH + Self.rowGap, width: w, height: keyH)
    }

    func applyTextScale() {
        keyLabel.font = DesignTokens.fontSmall(10.5)
        valueLabel.font = DesignTokens.fontMonoDigits(11.5)
        needsLayout = true
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        keyLabel.textColor = theme.inkTertiary
        valueLabel.textColor = theme.inkPrimary
    }
}

/// Source-compatible alias for the standalone `PeekWindowController`.
public typealias InWindowPeekOverlayController = PeekWindowController
