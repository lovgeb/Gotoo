import AppKit
import Foundation
import UniformTypeIdentifiers

/// Pure AppKit Home start view hosted inside `FileBrowserView` for the virtual `gotoo-home://start` location.
/// Renders customizable responsive modules (Quick Launch & Live Inline Search, Smart Recents, Downloads Inbox,
/// Pinned Folder, and Disk Space) with optional procedural/custom backgrounds and automatic WCAG text contrast.
@MainActor
public final class HomeStartView: NSView {

    public static let maxInlineSearchResults: Int = 15

    public struct FilterChipSpec: Equatable, Sendable {
        public let title: String
        public let symbol: String
        public let query: String

        public init(title: String, symbol: String, query: String) {
            self.title = title
            self.symbol = symbol
            self.query = query
        }
    }

    public var onNavigateURL: ((URL) -> Void)?
    public var onOpenEntry: ((FileEntry) -> Void)?
    public var onQuickLookEntry: ((FileEntry) -> Void)?
    public var onStashEntry: ((FileEntry) -> Void)?
    public var onTrashEntry: ((FileEntry) -> Void)?
    public var onPerformSearch: ((String) -> Void)?
    public var onCustomizationChanged: ((HomeCustomizationSettings) -> Void)?
    public var onCustomBackgroundSampleChanged: ((HomeBackdropColorSample?) -> Void)?
    public var onFocused: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?

    public private(set) var snapshot = HomeStartSnapshot()
    public private(set) var customization = HomeCustomizationSettings()
    public private(set) var typographyTier: TypographyTier = .standard
    public private(set) var isInlineSearchActive: Bool = false
    public private(set) var isInlineSearchLoading: Bool = false
    public private(set) var inlineSearchResults: [FileEntry] = []
    public private(set) var selectedInlineResultIndex: Int?
    public private(set) var surfaceStyle: HomeSurfaceStyle = HomeBackgroundRenderer.resolveSurfaceStyle(
        baseTheme: AppState.shared.resolvedTheme,
        config: HomeBackgroundConfig(),
        customImageLoaded: false,
        customAverageRGB: nil
    )

    private let backdropView = HomeBackdropView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let documentView = FlippedView(frame: .zero)
    private let dropOverlayView = HomeWallpaperDropOverlayView(frame: .zero)
    public private(set) var isDropHighlightVisible: Bool = false

    private let searchCard = HomeCardView(frame: .zero)
    private let recentsCard = HomeCardView(frame: .zero)
    private let downloadsCard = HomeCardView(frame: .zero)
    private let pinnedFolderCard = HomeCardView(frame: .zero)
    private let diskCard = HomeCardView(frame: .zero)

    private let customizeButton = GotooPillButton(
        title: "",
        symbol: "slider.horizontal.3",
        style: .neutral
    )
    private let customizePopoverPresenter = HomeCustomizePopoverPresenter()

    private let inlineSearchService = SpotlightSearchSession()
    private let inlineSearchDebouncer = SearchQueryDebouncer()
    private var inlineSearchGeneration: Int = 0
    internal var inlineSearchHandlerForTesting: ((String, Int, @escaping @MainActor ([FileEntry]) -> Void) -> Void)?

    internal static let defaultCustomBackgroundBlurDebounce: Duration = .milliseconds(60)
    internal var customBackgroundBlurDebounceForTesting: Duration = defaultCustomBackgroundBlurDebounce

    private var customBackgroundLoadTask: Task<Void, Never>?
    private var pinnedFolderLoadTask: Task<Void, Never>?
    private var loadedCustomBackgroundImage: CGImage?
    private var loadedCustomBackgroundAverageRGB: HomeBackgroundRGB?
    private var loadedCustomBackgroundBrightestRGB: HomeBackgroundRGB?
    private var loadedCustomBackgroundDarkestRGB: HomeBackgroundRGB?
    private var loadedCustomBackgroundCacheKey: String = ""
    private var pendingCustomBackgroundCacheKey: String = ""
    private var loadedCustomBackgroundPath: String = ""

    private let heroIcon = GotooCenteredSymbolView(
        symbol: "sparkles.rectangle.stack",
        pointSize: 15,
        weight: .medium
    )
    private let heroTitleLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let heroSubtitleLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let searchField = GotooCapsuleSearchField(frame: .zero)
    private var filterChipButtons: [GotooPillButton] = []
    private var filterChipSpecs: [FilterChipSpec] = []

    private let inlineSearchDivider = BackgroundView(frame: .zero)
    private let inlineSearchStatusLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let viewAllResultsButton = GotooPillButton(
        title: "",
        symbol: "arrow.up.right.square",
        style: .neutral
    )
    private let inlineSearchEmptyLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let inlineSearchHintLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private var inlineSearchRows: [HomeActionRowView] = []

    private let recentsIcon = GotooCenteredSymbolView(symbol: "clock.arrow.circlepath", pointSize: 13, weight: .medium)
    private let recentsTitleLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let recentFoldersHeaderLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let recentFilesHeaderLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let recentsEmptyLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private var recentFolderRows: [HomeActionRowView] = []
    private var recentFileRows: [HomeActionRowView] = []

    private let downloadsIcon = GotooCenteredSymbolView(symbol: "arrow.down.circle", pointSize: 13, weight: .medium)
    private let downloadsTitleLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let downloadsOpenFolderButton = GotooPillButton(
        title: "",
        symbol: "folder",
        style: .ghost
    )
    private let downloadsEmptyLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private var downloadRows: [HomeDownloadRowView] = []

    private let pinnedIcon = GotooCenteredSymbolView(symbol: "pin", pointSize: 13, weight: .medium)
    private let pinnedTitleLabel = NSTextField.gotooOpticallyCenteredLabel("", lineBreakMode: .byTruncatingMiddle)
    private let pinnedOpenFolderButton = GotooPillButton(
        title: "",
        symbol: "folder",
        style: .ghost
    )
    private let pinnedChooseFolderButton = GotooPillButton(
        title: "",
        symbol: "folder.badge.plus",
        style: .neutral
    )
    private let pinnedEmptyLabel = NSTextField.gotooOpticallyCenteredLabel("", lineBreakMode: .byWordWrapping)
    private var pinnedRows: [HomeActionRowView] = []

    private let diskIcon = GotooCenteredSymbolView(symbol: "internaldrive", pointSize: 13, weight: .medium)
    private let diskTitleLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let diskEmptyLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private var volumeRows: [HomeVolumeRowView] = []

    private var activeThemeOverride: ResolvedTheme?
    private var isTwoColumnLayout = false

    internal var cardsForTesting: [HomeCardView] {
        var visible: [HomeCardView] = [searchCard]
        if !isInlineSearchActive {
            if customization.showSmartRecents { visible.append(recentsCard) }
            if customization.showDownloadsInbox { visible.append(downloadsCard) }
            if customization.showPinnedFolder { visible.append(pinnedFolderCard) }
            if customization.showDiskSpace { visible.append(diskCard) }
        }
        return visible
    }

    internal var recentsCardForTesting: HomeCardView { recentsCard }
    internal var downloadsCardForTesting: HomeCardView { downloadsCard }
    internal var pinnedFolderCardForTesting: HomeCardView { pinnedFolderCard }
    internal var diskCardForTesting: HomeCardView { diskCard }
    internal var customizeButtonForTesting: GotooPillButton { customizeButton }
    internal var customizePopoverPresenterForTesting: HomeCustomizePopoverPresenter { customizePopoverPresenter }
    internal var viewAllResultsButtonForTesting: GotooPillButton { viewAllResultsButton }
    internal var inlineSearchRowsForTesting: [HomeActionRowView] { inlineSearchRows }
    internal var pinnedRowsForTesting: [HomeActionRowView] { pinnedRows }
    internal var pinnedChooseFolderButtonForTesting: GotooPillButton { pinnedChooseFolderButton }
    internal var pinnedOpenFolderButtonForTesting: GotooPillButton { pinnedOpenFolderButton }
    internal var downloadsOpenFolderButtonForTesting: GotooPillButton { downloadsOpenFolderButton }
    internal var isCustomBackgroundLoadedForTesting: Bool { loadedCustomBackgroundImage != nil }
    internal var loadedCustomBackgroundCacheKeyForTesting: String { loadedCustomBackgroundCacheKey }
    internal var dropOverlayViewForTesting: NSView { dropOverlayView }

    public var loadedCustomBackgroundSample: HomeBackdropColorSample? {
        guard loadedCustomBackgroundImage != nil, let average = loadedCustomBackgroundAverageRGB else { return nil }
        return HomeBackdropColorSample(
            averageRGB: average,
            brightestRGB: loadedCustomBackgroundBrightestRGB ?? average,
            darkestRGB: loadedCustomBackgroundDarkestRGB ?? average
        )
    }

    internal var searchFieldForTesting: GotooCapsuleSearchField {
        searchField
    }

    internal var filterChipButtonsForTesting: [GotooPillButton] {
        filterChipButtons
    }

    internal var isTwoColumnLayoutForTesting: Bool {
        isTwoColumnLayout
    }

    internal var recentFolderRowsForTesting: [HomeActionRowView] {
        recentFolderRows
    }

    internal var recentFileRowsForTesting: [HomeActionRowView] {
        recentFileRows
    }

    internal var downloadRowsForTesting: [HomeDownloadRowView] {
        downloadRows
    }

    internal var volumeRowsForTesting: [HomeVolumeRowView] {
        volumeRows
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        addSubview(backdropView)

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = documentView
        addSubview(scrollView)

        for card in [searchCard, recentsCard, downloadsCard, pinnedFolderCard, diskCard] {
            card.cornerRadius = DesignTokens.radiusCard
            documentView.addSubview(card)
        }

        customizeButton.title = GotooL10n.text("home.customize.button", defaultValue: "Customize")
        customizeButton.toolTip = GotooL10n.text(
            "home.customize.buttonTooltip",
            defaultValue: "Customize Home widgets and background"
        )
        customizeButton.cornerRadius = DesignTokens.radiusPill
        customizeButton.horizontalPadding = 12
        customizeButton.verticalPadding = 4
        customizeButton.symbolPointSize = 11
        customizeButton.target = self
        customizeButton.action = #selector(customizeButtonClicked)
        customizeButton.setAccessibilityLabel(customizeButton.title)
        addSubview(customizeButton)
        addSubview(dropOverlayView)

        registerForDraggedTypes([.fileURL])

        inlineSearchDebouncer.onFire = { [weak self] query, _ in
            self?.executeDebouncedInlineSearch(rawQuery: query)
        }

        setupSearchCard()
        setupRecentsCard()
        setupDownloadsCard()
        setupPinnedFolderCard()
        setupDiskCard()

        applyTheme()
        rebuildDynamicRows()
    }

    private func setupSearchCard() {
        heroTitleLabel.stringValue = GotooL10n.text("home.title", defaultValue: "Home")
        heroSubtitleLabel.stringValue = GotooL10n.text(
            "home.subtitle",
            defaultValue: "Search files, jump into recents, triage Downloads, and check disk space"
        )
        heroIcon.setAccessibilityLabel(GotooL10n.text("home.title", defaultValue: "Home"))

        searchField.placeholderString = GotooL10n.text(
            "home.search.placeholder",
            defaultValue: "Search files, folders, or syntax (kind:, ext:, modified:7d)..."
        )
        searchField.textField.setAccessibilityLabel(
            GotooL10n.text("home.search.a11y", defaultValue: "Quick Launch Search")
        )
        searchField.onTextChanged = { [weak self] text in
            guard let self else { return }
            self.onFocused?()
            self.inlineSearchDebouncer.schedule(query: text, scope: .spotlight)
        }
        searchField.onCommandSelector = { [weak self] selector in
            guard let self else { return false }
            if selector == #selector(NSResponder.moveDown(_:)) {
                return self.moveInlineSearchSelection(delta: 1)
            }
            if selector == #selector(NSResponder.moveUp(_:)) {
                return self.moveInlineSearchSelection(delta: -1)
            }
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                if self.isInlineSearchActive || !self.searchField.stringValue.isEmpty {
                    self.clearInlineSearch(clearFieldText: true)
                    return true
                }
                return false
            }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                let query = self.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty else { return true }
                self.onFocused?()
                if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                    self.handOffToFullSearch()
                    return true
                }
                if self.isInlineSearchActive,
                    let idx = self.selectedInlineResultIndex ?? (self.inlineSearchResults.isEmpty ? nil : 0),
                    let entry = self.inlineSearchResults[safe: idx]
                {
                    self.openInlineSearchEntry(entry)
                    return true
                }
                self.handOffToFullSearch()
                return true
            }
            return false
        }

        filterChipSpecs = [
            FilterChipSpec(
                title: GotooL10n.text("home.chip.images", defaultValue: "Images"),
                symbol: "photo",
                query: "kind:image"
            ),
            FilterChipSpec(
                title: GotooL10n.text("home.chip.documents", defaultValue: "Documents"),
                symbol: "doc.text",
                query: "kind:document"
            ),
            FilterChipSpec(
                title: GotooL10n.text("home.chip.archives", defaultValue: "Archives"),
                symbol: "doc.zipper",
                query: "kind:archive"
            ),
            FilterChipSpec(
                title: GotooL10n.text("home.chip.code", defaultValue: "Code"),
                symbol: "chevron.left.forwardslash.chevron.right",
                query: "kind:code"
            ),
            FilterChipSpec(
                title: GotooL10n.text("home.chip.recent7d", defaultValue: "Last 7 Days"),
                symbol: "calendar",
                query: "modified:7d"
            ),
            FilterChipSpec(
                title: GotooL10n.text("home.chip.largeFiles", defaultValue: "Large (>50MB)"),
                symbol: "externaldrive.badge.timemachine",
                query: "size:>50MB"
            ),
        ]

        searchCard.addSubview(heroIcon)
        searchCard.addSubview(heroTitleLabel)
        searchCard.addSubview(heroSubtitleLabel)
        searchCard.addSubview(searchField)

        for (index, spec) in filterChipSpecs.enumerated() {
            let chip = GotooPillButton(
                title: spec.title,
                symbol: spec.symbol,
                style: .neutral,
                tooltip: spec.query
            )
            chip.cornerRadius = DesignTokens.radiusPill
            chip.horizontalPadding = 9
            chip.verticalPadding = 3
            chip.symbolPointSize = 10.5
            chip.tag = index
            chip.target = self
            chip.action = #selector(filterChipClicked(_:))
            chip.setAccessibilityLabel(spec.title)
            searchCard.addSubview(chip)
            filterChipButtons.append(chip)
        }

        viewAllResultsButton.title = GotooL10n.text("home.search.viewAll", defaultValue: "View All Results")
        viewAllResultsButton.toolTip = GotooL10n.text(
            "home.search.viewAllTooltip",
            defaultValue: "Open full search results (⌘↵)"
        )
        viewAllResultsButton.horizontalPadding = 9
        viewAllResultsButton.verticalPadding = 3
        viewAllResultsButton.symbolPointSize = 10.5
        viewAllResultsButton.target = self
        viewAllResultsButton.action = #selector(viewAllResultsClicked)
        viewAllResultsButton.setAccessibilityLabel(viewAllResultsButton.title)

        inlineSearchEmptyLabel.stringValue = GotooL10n.text(
            "home.search.inlineEmpty",
            defaultValue: "No matching files found."
        )
        inlineSearchHintLabel.stringValue = GotooL10n.text(
            "home.search.inlineHint",
            defaultValue: "↑↓ Navigate · ↵ Open · Space Quick Look · ⌘↵ View All · Esc Clear"
        )

        for subview: NSView in [
            inlineSearchDivider,
            inlineSearchStatusLabel,
            viewAllResultsButton,
            inlineSearchEmptyLabel,
            inlineSearchHintLabel,
        ] {
            subview.isHidden = true
            searchCard.addSubview(subview)
        }
    }

    private func setupRecentsCard() {
        recentsTitleLabel.stringValue = GotooL10n.text("home.section.recents", defaultValue: "Smart Recents")
        recentFoldersHeaderLabel.stringValue = GotooL10n.text("home.recents.folders", defaultValue: "Recent Folders")
        recentFilesHeaderLabel.stringValue = GotooL10n.text("home.recents.files", defaultValue: "Recent Files")
        recentsEmptyLabel.stringValue = GotooL10n.text(
            "home.recents.empty",
            defaultValue: "Visited folders and recently used files will appear here."
        )
        recentsIcon.setAccessibilityLabel(recentsTitleLabel.stringValue)

        recentsCard.addSubview(recentsIcon)
        recentsCard.addSubview(recentsTitleLabel)
        recentsCard.addSubview(recentFoldersHeaderLabel)
        recentsCard.addSubview(recentFilesHeaderLabel)
        recentsCard.addSubview(recentsEmptyLabel)
    }

    private func setupDownloadsCard() {
        downloadsTitleLabel.stringValue = GotooL10n.text("home.section.downloads", defaultValue: "Downloads Inbox")
        downloadsOpenFolderButton.title = GotooL10n.text("home.downloads.openFolder", defaultValue: "Open Folder")
        downloadsOpenFolderButton.toolTip = GotooL10n.text(
            "home.downloads.openFolderTooltip",
            defaultValue: "Open Downloads folder"
        )
        downloadsOpenFolderButton.horizontalPadding = 8
        downloadsOpenFolderButton.verticalPadding = 2
        downloadsOpenFolderButton.symbolPointSize = 10.5
        downloadsOpenFolderButton.target = self
        downloadsOpenFolderButton.action = #selector(openDownloadsFolderClicked)
        downloadsOpenFolderButton.setAccessibilityLabel(downloadsOpenFolderButton.title)

        downloadsEmptyLabel.stringValue = GotooL10n.text(
            "home.downloads.empty",
            defaultValue: "Downloads is clear. Newly settled files will appear here for quick triage."
        )
        downloadsIcon.setAccessibilityLabel(downloadsTitleLabel.stringValue)

        downloadsCard.addSubview(downloadsIcon)
        downloadsCard.addSubview(downloadsTitleLabel)
        downloadsCard.addSubview(downloadsOpenFolderButton)
        downloadsCard.addSubview(downloadsEmptyLabel)
    }

    private func setupPinnedFolderCard() {
        pinnedTitleLabel.stringValue = GotooL10n.text("home.section.pinnedFolder", defaultValue: "Pinned Folder")
        pinnedOpenFolderButton.title = GotooL10n.text("home.pinnedFolder.open", defaultValue: "Open")
        pinnedOpenFolderButton.toolTip = GotooL10n.text(
            "home.pinnedFolder.openTooltip",
            defaultValue: "Open pinned folder"
        )
        pinnedOpenFolderButton.horizontalPadding = 8
        pinnedOpenFolderButton.verticalPadding = 2
        pinnedOpenFolderButton.symbolPointSize = 10.5
        pinnedOpenFolderButton.target = self
        pinnedOpenFolderButton.action = #selector(openPinnedFolderClicked)
        pinnedOpenFolderButton.setAccessibilityLabel(pinnedOpenFolderButton.title)

        pinnedChooseFolderButton.title = GotooL10n.text("home.pinnedFolder.chooseFolder", defaultValue: "Choose Folder…")
        pinnedChooseFolderButton.toolTip = GotooL10n.text(
            "home.pinnedFolder.chooseTooltip",
            defaultValue: "Choose a local folder to pin on Home"
        )
        pinnedChooseFolderButton.horizontalPadding = 9
        pinnedChooseFolderButton.verticalPadding = 3
        pinnedChooseFolderButton.symbolPointSize = 10.5
        pinnedChooseFolderButton.target = self
        pinnedChooseFolderButton.action = #selector(choosePinnedFolderClicked)
        pinnedChooseFolderButton.setAccessibilityLabel(pinnedChooseFolderButton.title)

        pinnedEmptyLabel.stringValue = GotooL10n.text(
            "home.pinnedFolder.emptyUnconfigured",
            defaultValue: "Pin a local folder for one-click access to its top files."
        )
        pinnedIcon.setAccessibilityLabel(pinnedTitleLabel.stringValue)

        pinnedFolderCard.addSubview(pinnedIcon)
        pinnedFolderCard.addSubview(pinnedTitleLabel)
        pinnedFolderCard.addSubview(pinnedOpenFolderButton)
        pinnedFolderCard.addSubview(pinnedChooseFolderButton)
        pinnedFolderCard.addSubview(pinnedEmptyLabel)
    }

    private func setupDiskCard() {
        diskTitleLabel.stringValue = GotooL10n.text("home.section.diskSpace", defaultValue: "Disk Space")
        diskEmptyLabel.stringValue = GotooL10n.text(
            "home.diskSpace.empty",
            defaultValue: "No mounted volumes available."
        )
        diskIcon.setAccessibilityLabel(diskTitleLabel.stringValue)

        diskCard.addSubview(diskIcon)
        diskCard.addSubview(diskTitleLabel)
        diskCard.addSubview(diskEmptyLabel)
    }

    public func applySnapshot(_ newSnapshot: HomeStartSnapshot) {
        snapshot = newSnapshot
        rebuildDynamicRows()
        applyTheme(activeThemeOverride)
        needsLayout = true
        onKeyViewLoopNeedsRebuild?()
    }

    public func updateRecentFiles(_ entries: [FileEntry]) {
        snapshot.recentFiles = entries
        rebuildRecentsRows()
        applyTheme(activeThemeOverride)
        needsLayout = true
        onKeyViewLoopNeedsRebuild?()
    }

    public func applyCustomization(_ newCustomization: HomeCustomizationSettings) {
        let previousBackground = customization.background
        let previousPinnedPath = customization.pinnedFolderPath
        customization = newCustomization
        customizePopoverPresenter.activeController?.updateCustomization(newCustomization)

        if previousBackground != newCustomization.background {
            syncCustomBackgroundIfNeeded()
        }
        if previousPinnedPath != newCustomization.pinnedFolderPath {
            reloadPinnedFolderAsync(path: newCustomization.pinnedFolderPath)
        }

        applyTheme(activeThemeOverride)
        needsLayout = true
        onKeyViewLoopNeedsRebuild?()
    }

    public func reloadPinnedFolderAsync(path: String) {
        pinnedFolderLoadTask?.cancel()
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            snapshot.pinnedFolderURL = nil
            snapshot.pinnedFolderItems = []
            snapshot.pinnedFolderStatus = .unconfigured
            rebuildPinnedFolderRows()
            applyTheme(activeThemeOverride)
            needsLayout = true
            onKeyViewLoopNeedsRebuild?()
            return
        }
        pinnedFolderLoadTask = Task { @MainActor [weak self] in
            let result = await HomeStartDataService.loadPinnedFolder(path: trimmed)
            guard !Task.isCancelled, let self else { return }
            self.snapshot.pinnedFolderURL = result.url
            self.snapshot.pinnedFolderItems = result.items
            self.snapshot.pinnedFolderStatus = result.status
            self.rebuildPinnedFolderRows()
            self.applyTheme(self.activeThemeOverride)
            self.needsLayout = true
            self.onKeyViewLoopNeedsRebuild?()
        }
    }

    /// Synchronously reloads custom image background (used for immediate deterministic testing and fallback verification).
    private static func customBackgroundCacheKey(
        path: String,
        roundedBlur: Int,
        imageStyle: HomeBackgroundImageStyle
    ) -> String {
        switch imageStyle {
        case .photo:
            return "\(path)|\(roundedBlur)"
        case .mosaic:
            return "\(path)|\(roundedBlur)|mosaic"
        }
    }

    internal func reloadCustomBackgroundSynchronouslyForTesting() {
        customBackgroundLoadTask?.cancel()
        customBackgroundLoadTask = nil
        pendingCustomBackgroundCacheKey = ""
        let bg = customization.background
        guard bg.mode == .customImage, !bg.customImagePath.isEmpty else {
            loadedCustomBackgroundImage = nil
            loadedCustomBackgroundAverageRGB = nil
            loadedCustomBackgroundBrightestRGB = nil
            loadedCustomBackgroundDarkestRGB = nil
            loadedCustomBackgroundCacheKey = ""
            loadedCustomBackgroundPath = ""
            backdropView.customImage = nil
            backdropView.config = bg
            applyTheme(activeThemeOverride)
            onCustomBackgroundSampleChanged?(nil)
            return
        }
        let roundedBlur = Int(HomeBackgroundConfig.clampBlurRadius(bg.blurRadius).rounded())
        let cacheKey = Self.customBackgroundCacheKey(
            path: bg.customImagePath,
            roundedBlur: roundedBlur,
            imageStyle: bg.imageStyle
        )
        if let result = HomeBackgroundRenderer.loadCustomImageSync(
            path: bg.customImagePath,
            blurRadius: bg.blurRadius,
            imageStyle: bg.imageStyle
        ) {
            loadedCustomBackgroundImage = result.cgImage
            loadedCustomBackgroundAverageRGB = result.averageRGB
            loadedCustomBackgroundBrightestRGB = result.brightestRGB
            loadedCustomBackgroundDarkestRGB = result.darkestRGB
            loadedCustomBackgroundCacheKey = cacheKey
            loadedCustomBackgroundPath = bg.customImagePath
            backdropView.customImage = result.cgImage
            backdropView.customImageIsDark = HomeBackgroundRenderer.relativeLuminance(of: result.averageRGB) < 0.45
        } else {
            loadedCustomBackgroundImage = nil
            loadedCustomBackgroundAverageRGB = nil
            loadedCustomBackgroundBrightestRGB = nil
            loadedCustomBackgroundDarkestRGB = nil
            loadedCustomBackgroundCacheKey = ""
            loadedCustomBackgroundPath = ""
            backdropView.customImage = nil
        }
        backdropView.config = bg
        applyTheme(activeThemeOverride)
        onCustomBackgroundSampleChanged?(loadedCustomBackgroundSample)
    }

    private func syncCustomBackgroundIfNeeded() {
        let bg = customization.background
        backdropView.config = bg
        guard bg.mode == .customImage, !bg.customImagePath.isEmpty else {
            customBackgroundLoadTask?.cancel()
            customBackgroundLoadTask = nil
            pendingCustomBackgroundCacheKey = ""
            let hadLoaded = loadedCustomBackgroundImage != nil
            loadedCustomBackgroundImage = nil
            loadedCustomBackgroundAverageRGB = nil
            loadedCustomBackgroundBrightestRGB = nil
            loadedCustomBackgroundDarkestRGB = nil
            loadedCustomBackgroundCacheKey = ""
            loadedCustomBackgroundPath = ""
            backdropView.customImage = nil
            if hadLoaded {
                onCustomBackgroundSampleChanged?(nil)
            }
            return
        }
        let roundedBlur = Int(HomeBackgroundConfig.clampBlurRadius(bg.blurRadius).rounded())
        let cacheKey = Self.customBackgroundCacheKey(
            path: bg.customImagePath,
            roundedBlur: roundedBlur,
            imageStyle: bg.imageStyle
        )
        if cacheKey == loadedCustomBackgroundCacheKey, loadedCustomBackgroundImage != nil {
            customBackgroundLoadTask?.cancel()
            customBackgroundLoadTask = nil
            pendingCustomBackgroundCacheKey = ""
            return
        }
        if cacheKey == pendingCustomBackgroundCacheKey, customBackgroundLoadTask != nil {
            return
        }
        customBackgroundLoadTask?.cancel()
        let path = bg.customImagePath
        let blur = Double(roundedBlur)
        let style = bg.imageStyle
        let shouldDebounce = loadedCustomBackgroundImage != nil && loadedCustomBackgroundPath == path
        let debounceDuration = shouldDebounce ? customBackgroundBlurDebounceForTesting : .zero
        pendingCustomBackgroundCacheKey = cacheKey
        customBackgroundLoadTask = Task { @MainActor [weak self] in
            if debounceDuration > .zero {
                try? await Task.sleep(for: debounceDuration)
                guard !Task.isCancelled else { return }
            }
            let loaded = await HomeBackgroundRenderer.loadCustomImage(
                path: path,
                blurRadius: blur,
                imageStyle: style
            )
            guard !Task.isCancelled, let self else { return }
            if self.pendingCustomBackgroundCacheKey == cacheKey {
                self.pendingCustomBackgroundCacheKey = ""
                self.customBackgroundLoadTask = nil
            }
            guard self.customization.background.mode == .customImage,
                self.customization.background.customImagePath == path,
                self.customization.background.imageStyle == style
            else { return }
            if let loaded {
                self.loadedCustomBackgroundImage = loaded.cgImage
                self.loadedCustomBackgroundAverageRGB = loaded.averageRGB
                self.loadedCustomBackgroundBrightestRGB = loaded.brightestRGB
                self.loadedCustomBackgroundDarkestRGB = loaded.darkestRGB
                self.loadedCustomBackgroundCacheKey = cacheKey
                self.loadedCustomBackgroundPath = path
                self.backdropView.customImage = loaded.cgImage
                self.backdropView.customImageIsDark = HomeBackgroundRenderer.relativeLuminance(of: loaded.averageRGB) < 0.45
            } else {
                // Graceful fallback to None when custom image moved, was deleted, or failed to decode.
                self.loadedCustomBackgroundImage = nil
                self.loadedCustomBackgroundAverageRGB = nil
                self.loadedCustomBackgroundBrightestRGB = nil
                self.loadedCustomBackgroundDarkestRGB = nil
                self.loadedCustomBackgroundCacheKey = ""
                self.loadedCustomBackgroundPath = ""
                self.backdropView.customImage = nil
            }
            self.backdropView.config = self.customization.background
            self.applyTheme(self.activeThemeOverride)
            self.onCustomBackgroundSampleChanged?(self.loadedCustomBackgroundSample)
        }
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        applyTheme(activeThemeOverride)
        needsLayout = true
    }

    public func focusSearchField() {
        onFocused?()
        window?.makeFirstResponder(searchField.textField)
    }

    public func applyTheme(_ overrideTheme: ResolvedTheme? = nil) {
        activeThemeOverride = overrideTheme
        let theme = overrideTheme ?? AppState.shared.resolvedTheme
        let scale = DesignTokens.typography(for: typographyTier)
        let style = HomeBackgroundRenderer.resolveSurfaceStyle(
            baseTheme: theme,
            config: customization.background,
            customImageLoaded: loadedCustomBackgroundImage != nil,
            customAverageRGB: loadedCustomBackgroundAverageRGB,
            customBrightestRGB: loadedCustomBackgroundBrightestRGB,
            customDarkestRGB: loadedCustomBackgroundDarkestRGB
        )
        surfaceStyle = style

        layer?.backgroundColor = theme.canvasBackground.cgColor
        backdropView.config = customization.background

        for card in [searchCard, recentsCard, downloadsCard, pinnedFolderCard, diskCard] {
            card.usesFrostedMaterial = style.usesFrostedCards
            card.visualEffectMaterial = style.visualEffectMaterial
            card.visualEffectAppearance = NSAppearance(named: style.visualEffectAppearanceName)
            card.backgroundColor = style.cardTintColor
            card.borderColor = style.cardBorderColor
            card.borderWidth = style.cardBorderWidth
        }

        customizeButton.applyTheme(style.surfaceTheme)
        customizePopoverPresenter.activeController?.applyTheme(theme)
        dropOverlayView.applyTheme(theme, surfaceStyle: style)

        heroIcon.tintColor = style.accent
        heroTitleLabel.font = DesignTokens.fontTitle(16)
        heroTitleLabel.textColor = style.inkPrimary
        heroSubtitleLabel.font = scale.controlFont
        heroSubtitleLabel.textColor = style.inkSecondary
        searchField.applyTheme(style.surfaceTheme)
        for chip in filterChipButtons {
            chip.applyTheme(style.surfaceTheme)
        }

        inlineSearchDivider.backgroundColor = style.cardBorderColor
        inlineSearchStatusLabel.font = DesignTokens.fontSection(10.5)
        inlineSearchStatusLabel.textColor = style.inkSecondary
        viewAllResultsButton.applyTheme(style.surfaceTheme)
        inlineSearchEmptyLabel.font = scale.controlFont
        inlineSearchEmptyLabel.textColor = style.inkTertiary
        inlineSearchHintLabel.font = DesignTokens.fontSmall(10.5)
        inlineSearchHintLabel.textColor = style.inkTertiary
        for row in inlineSearchRows {
            row.applyTheme(theme, surfaceStyle: style)
        }

        recentsIcon.tintColor = style.accent
        recentsTitleLabel.font = DesignTokens.fontMedium(13)
        recentsTitleLabel.textColor = style.inkPrimary
        recentFoldersHeaderLabel.font = DesignTokens.fontSection(10.5)
        recentFoldersHeaderLabel.textColor = style.inkTertiary
        recentFilesHeaderLabel.font = DesignTokens.fontSection(10.5)
        recentFilesHeaderLabel.textColor = style.inkTertiary
        recentsEmptyLabel.font = scale.controlFont
        recentsEmptyLabel.textColor = style.inkTertiary

        downloadsIcon.tintColor = style.accent
        downloadsTitleLabel.font = DesignTokens.fontMedium(13)
        downloadsTitleLabel.textColor = style.inkPrimary
        downloadsOpenFolderButton.applyTheme(style.surfaceTheme)
        downloadsEmptyLabel.font = scale.controlFont
        downloadsEmptyLabel.textColor = style.inkTertiary

        pinnedIcon.tintColor = style.accent
        pinnedTitleLabel.font = DesignTokens.fontMedium(13)
        pinnedTitleLabel.textColor = style.inkPrimary
        pinnedOpenFolderButton.applyTheme(style.surfaceTheme)
        pinnedChooseFolderButton.applyTheme(style.surfaceTheme)
        pinnedEmptyLabel.font = scale.controlFont
        pinnedEmptyLabel.textColor = style.inkTertiary

        diskIcon.tintColor = style.accent
        diskTitleLabel.font = DesignTokens.fontMedium(13)
        diskTitleLabel.textColor = style.inkPrimary
        diskEmptyLabel.font = scale.controlFont
        diskEmptyLabel.textColor = style.inkTertiary

        for row in recentFolderRows {
            row.applyTheme(theme, surfaceStyle: style)
        }
        for row in recentFileRows {
            row.applyTheme(theme, surfaceStyle: style)
        }
        for row in downloadRows {
            row.applyTheme(theme, surfaceStyle: style)
        }
        for row in pinnedRows {
            row.applyTheme(theme, surfaceStyle: style)
        }
        for row in volumeRows {
            row.applyTheme(theme, surfaceStyle: style)
        }
    }

    private func rebuildDynamicRows() {
        rebuildRecentsRows()
        rebuildDownloadsRows()
        rebuildPinnedFolderRows()
        rebuildVolumeRows()
    }

    private func rebuildRecentsRows() {
        for row in recentFolderRows {
            row.removeFromSuperview()
        }
        recentFolderRows.removeAll()

        for row in recentFileRows {
            row.removeFromSuperview()
        }
        recentFileRows.removeAll()

        let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        for folderURL in snapshot.recentFolders {
            let stdPath = folderURL.standardizedFileURL.path
            let title = folderURL.lastPathComponent.isEmpty ? stdPath : folderURL.lastPathComponent
            let subtitle: String
            if stdPath == homePath {
                subtitle = "~"
            } else if stdPath.hasPrefix(homePath + "/") {
                subtitle = "~" + String(stdPath.dropFirst(homePath.count))
            } else {
                subtitle = stdPath
            }
            let row = HomeActionRowView(
                title: title,
                subtitle: subtitle,
                symbol: "folder",
                iconImage: nil,
                tooltip: stdPath
            )
            row.onClick = { [weak self] in
                self?.onFocused?()
                self?.onNavigateURL?(folderURL)
            }
            recentsCard.addSubview(row)
            recentFolderRows.append(row)
        }

        for entry in snapshot.recentFiles {
            let icon = NSWorkspace.shared.icon(forFile: entry.url.path)
            let row = HomeActionRowView(
                title: entry.name,
                subtitle: entry.formattedSize,
                symbol: nil,
                iconImage: icon,
                tooltip: entry.url.path
            )
            row.onClick = { [weak self] in
                self?.onFocused?()
                self?.onOpenEntry?(entry)
            }
            recentsCard.addSubview(row)
            recentFileRows.append(row)
        }
    }

    private func rebuildDownloadsRows() {
        for row in downloadRows {
            row.removeFromSuperview()
        }
        downloadRows.removeAll()

        for entry in snapshot.downloadsItems {
            let row = HomeDownloadRowView(entry: entry)
            row.onOpen = { [weak self] item in
                self?.onFocused?()
                self?.onOpenEntry?(item)
            }
            row.onQuickLook = { [weak self] item in
                self?.onFocused?()
                self?.onQuickLookEntry?(item)
            }
            row.onStash = { [weak self] item in
                self?.onFocused?()
                self?.onStashEntry?(item)
            }
            row.onTrash = { [weak self] item in
                self?.onFocused?()
                self?.onTrashEntry?(item)
            }
            downloadsCard.addSubview(row)
            downloadRows.append(row)
        }
    }

    private func rebuildPinnedFolderRows() {
        for row in pinnedRows {
            row.removeFromSuperview()
        }
        pinnedRows.removeAll()

        if let pinnedURL = snapshot.pinnedFolderURL {
            let folderName = pinnedURL.lastPathComponent.isEmpty ? pinnedURL.path : pinnedURL.lastPathComponent
            pinnedTitleLabel.stringValue = folderName
            pinnedTitleLabel.toolTip = pinnedURL.path
        } else {
            pinnedTitleLabel.stringValue = GotooL10n.text("home.section.pinnedFolder", defaultValue: "Pinned Folder")
            pinnedTitleLabel.toolTip = nil
        }

        switch snapshot.pinnedFolderStatus {
        case .unconfigured:
            pinnedEmptyLabel.stringValue = GotooL10n.text(
                "home.pinnedFolder.emptyUnconfigured",
                defaultValue: "Pin a local folder for one-click access to its top files."
            )
        case .missing:
            pinnedEmptyLabel.stringValue = GotooL10n.text(
                "home.pinnedFolder.emptyMissing",
                defaultValue: "Pinned folder is missing or moved. Choose another folder."
            )
        case .unreadable:
            pinnedEmptyLabel.stringValue = GotooL10n.text(
                "home.pinnedFolder.emptyUnreadable",
                defaultValue: "Unable to read the pinned folder."
            )
        case .ready:
            pinnedEmptyLabel.stringValue = GotooL10n.text(
                "home.pinnedFolder.emptyFolder",
                defaultValue: "This folder is empty."
            )
        }

        for entry in snapshot.pinnedFolderItems {
            let icon = entry.isDirectory ? nil : NSWorkspace.shared.icon(forFile: entry.url.path)
            let symbol = entry.isDirectory ? "folder" : nil
            let subtitle = entry.isDirectory ? "" : entry.formattedSize
            let row = HomeActionRowView(
                title: entry.name,
                subtitle: subtitle,
                symbol: symbol,
                iconImage: icon,
                tooltip: entry.url.path
            )
            row.onClick = { [weak self] in
                self?.onFocused?()
                if entry.isDirectory {
                    self?.onNavigateURL?(entry.url)
                } else {
                    self?.onOpenEntry?(entry)
                }
            }
            pinnedFolderCard.addSubview(row)
            pinnedRows.append(row)
        }
    }

    private func rebuildInlineSearchRows() {
        for row in inlineSearchRows {
            row.removeFromSuperview()
        }
        inlineSearchRows.removeAll()

        let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        for (idx, entry) in inlineSearchResults.enumerated() {
            let parentPath = entry.url.deletingLastPathComponent().standardizedFileURL.path
            let subtitle: String
            if parentPath == homePath {
                subtitle = "~"
            } else if parentPath.hasPrefix(homePath + "/") {
                subtitle = "~" + String(parentPath.dropFirst(homePath.count))
            } else {
                subtitle = parentPath
            }
            let icon = entry.isDirectory ? nil : NSWorkspace.shared.icon(forFile: entry.url.path)
            let symbol = entry.isDirectory ? "folder" : nil
            let row = HomeActionRowView(
                title: entry.name,
                subtitle: subtitle,
                symbol: symbol,
                iconImage: icon,
                tooltip: entry.url.path
            )
            row.isSelected = (selectedInlineResultIndex == idx)
            row.onClick = { [weak self] in
                self?.selectedInlineResultIndex = idx
                self?.syncInlineSelectionVisuals()
                self?.openInlineSearchEntry(entry)
            }
            row.onQuickLook = { [weak self] in
                self?.selectedInlineResultIndex = idx
                self?.syncInlineSelectionVisuals()
                self?.onFocused?()
                self?.onQuickLookEntry?(entry)
            }
            searchCard.addSubview(row)
            inlineSearchRows.append(row)
        }
    }

    private func rebuildVolumeRows() {
        for row in volumeRows {
            row.removeFromSuperview()
        }
        volumeRows.removeAll()

        for volume in snapshot.volumes {
            let row = HomeVolumeRowView(volume: volume)
            row.onClick = { [weak self] targetVolume in
                self?.onFocused?()
                self?.onNavigateURL?(targetVolume.url)
            }
            diskCard.addSubview(row)
            volumeRows.append(row)
        }
    }

    public override func layout() {
        super.layout()
        backdropView.frame = bounds
        scrollView.frame = bounds
        dropOverlayView.frame = bounds

        let customizeH = max(28, DesignTokens.minPointerTargetSize)
        let customizeW = min(max(96, ceil(customizeButton.intrinsicContentSize.width)), max(96, bounds.width - 24))
        customizeButton.frame = NSRect(
            x: max(12, bounds.width - customizeW - 16),
            y: 14,
            width: customizeW,
            height: customizeH
        )

        let viewportWidth = max(1, scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width)
        let outerInsetX: CGFloat = viewportWidth < 420 ? 12 : 20
        let outerInsetY: CGFloat = 16
        let bottomClearance: CGFloat = outerInsetY + customizeH + 16
        let cardGap: CGFloat = 12
        let availableWidth = max(0, viewportWidth - outerInsetX * 2)
        let contentWidth = min(availableWidth, 980)
        let originX = floor((viewportWidth - contentWidth) / 2)

        isTwoColumnLayout = contentWidth >= 600

        var cursorY = outerInsetY

        searchCard.isHidden = false
        let searchHeight = layoutSearchCard(width: contentWidth)
        searchCard.frame = NSRect(x: originX, y: cursorY, width: contentWidth, height: searchHeight)
        cursorY += searchHeight + cardGap

        let allModuleCards: [HomeCardView] = [recentsCard, downloadsCard, pinnedFolderCard, diskCard]
        if isInlineSearchActive {
            for card in allModuleCards {
                card.isHidden = true
                card.frame = .zero
            }
        } else {
            var visibleModules: [(card: HomeCardView, layoutHeight: (CGFloat) -> CGFloat)] = []
            if customization.showSmartRecents {
                visibleModules.append((recentsCard, { self.layoutRecentsCard(width: $0) }))
            }
            if customization.showDownloadsInbox {
                visibleModules.append((downloadsCard, { self.layoutDownloadsCard(width: $0) }))
            }
            if customization.showPinnedFolder {
                visibleModules.append((pinnedFolderCard, { self.layoutPinnedFolderCard(width: $0) }))
            }
            if customization.showDiskSpace {
                visibleModules.append((diskCard, { self.layoutDiskCard(width: $0) }))
            }

            let visibleSet = Set(visibleModules.map { ObjectIdentifier($0.card) })
            for card in allModuleCards {
                let isVisible = visibleSet.contains(ObjectIdentifier(card))
                card.isHidden = !isVisible
                if !isVisible {
                    card.frame = .zero
                }
            }

            if isTwoColumnLayout {
                let columnWidth = floor((contentWidth - cardGap) / 2)
                let rightColumnWidth = contentWidth - columnWidth - cardGap
                var index = 0
                while index < visibleModules.count {
                    if index + 1 < visibleModules.count {
                        let left = visibleModules[index]
                        let right = visibleModules[index + 1]
                        let leftH = left.layoutHeight(columnWidth)
                        let rightH = right.layoutHeight(rightColumnWidth)
                        let pairedH = max(leftH, rightH)
                        left.card.frame = NSRect(x: originX, y: cursorY, width: columnWidth, height: pairedH)
                        right.card.frame = NSRect(
                            x: originX + columnWidth + cardGap,
                            y: cursorY,
                            width: rightColumnWidth,
                            height: pairedH
                        )
                        cursorY += pairedH + cardGap
                        index += 2
                    } else {
                        let single = visibleModules[index]
                        let singleH = single.layoutHeight(contentWidth)
                        single.card.frame = NSRect(x: originX, y: cursorY, width: contentWidth, height: singleH)
                        cursorY += singleH + cardGap
                        index += 1
                    }
                }
            } else {
                for module in visibleModules {
                    let moduleH = module.layoutHeight(contentWidth)
                    module.card.frame = NSRect(x: originX, y: cursorY, width: contentWidth, height: moduleH)
                    cursorY += moduleH + cardGap
                }
            }
        }

        let docHeight = max(bounds.height, cursorY + bottomClearance)
        documentView.frame = NSRect(x: 0, y: 0, width: viewportWidth, height: docHeight)
    }

    private func layoutSearchCard(width: CGFloat) -> CGFloat {
        let pad: CGFloat = width < 360 ? 12 : 16
        let innerW = max(0, width - pad * 2)
        var y = pad

        let headerH: CGFloat = 22
        heroIcon.frame = NSRect(x: pad, y: y, width: 18, height: headerH)
        heroTitleLabel.frame = NSRect(x: pad + 24, y: y, width: max(0, innerW - 24), height: headerH)
        y += headerH + 2

        let subH: CGFloat = 18
        heroSubtitleLabel.frame = NSRect(x: pad, y: y, width: innerW, height: subH)
        y += subH + 10

        let searchH = max(30, searchField.intrinsicContentSize.height)
        searchField.frame = NSRect(x: pad, y: y, width: innerW, height: searchH)
        y += searchH + 10

        let chipSpacingX: CGFloat = 6
        let chipSpacingY: CGFloat = 6
        let chipH: CGFloat = DesignTokens.minPointerTargetSize
        var chipX = pad
        var chipY = y
        let maxChipRight = pad + innerW

        for chip in filterChipButtons {
            let intrinsicW = ceil(chip.intrinsicContentSize.width)
            let clampedW = min(max(44, intrinsicW), innerW)
            if chipX > pad && chipX + clampedW > maxChipRight {
                chipX = pad
                chipY += chipH + chipSpacingY
            }
            chip.frame = NSRect(x: chipX, y: chipY, width: clampedW, height: chipH)
            chipX += clampedW + chipSpacingX
        }

        if !filterChipButtons.isEmpty {
            y = chipY + chipH
        }

        let showInline = isInlineSearchActive
        inlineSearchDivider.isHidden = !showInline
        inlineSearchStatusLabel.isHidden = !showInline
        viewAllResultsButton.isHidden = !showInline
        inlineSearchHintLabel.isHidden = !showInline

        if showInline {
            y += 12
            inlineSearchDivider.frame = NSRect(x: pad, y: y, width: innerW, height: DesignTokens.strokeHairline)
            y += 10

            let barH: CGFloat = DesignTokens.minPointerTargetSize
            let viewAllW = min(max(112, ceil(viewAllResultsButton.intrinsicContentSize.width)), max(112, floor(innerW * 0.55)))
            viewAllResultsButton.frame = NSRect(x: pad + innerW - viewAllW, y: y, width: viewAllW, height: barH)
            let statusW = max(0, viewAllResultsButton.frame.minX - pad - 8)
            inlineSearchStatusLabel.frame = NSRect(x: pad, y: y, width: statusW, height: barH)
            y += barH + 8

            let showEmpty = !isInlineSearchLoading && inlineSearchRows.isEmpty
            inlineSearchEmptyLabel.isHidden = !showEmpty
            if showEmpty {
                inlineSearchEmptyLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 22)
                y += 26
            } else {
                let rowH: CGFloat = 30
                for row in inlineSearchRows {
                    row.isHidden = false
                    row.frame = NSRect(x: pad, y: y, width: innerW, height: rowH)
                    y += rowH + 4
                }
            }

            y += 4
            inlineSearchHintLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 16)
            y += 16
        } else {
            inlineSearchEmptyLabel.isHidden = true
            for row in inlineSearchRows {
                row.isHidden = true
                row.frame = .zero
            }
        }

        return y + pad
    }

    private func layoutRecentsCard(width: CGFloat) -> CGFloat {
        let pad: CGFloat = width < 360 ? 12 : 14
        let innerW = max(0, width - pad * 2)
        var y = pad

        let headerH: CGFloat = 22
        recentsIcon.frame = NSRect(x: pad, y: y, width: 16, height: headerH)
        recentsTitleLabel.frame = NSRect(x: pad + 22, y: y, width: max(0, innerW - 22), height: headerH)
        y += headerH + 8

        let hasFolders = !recentFolderRows.isEmpty
        let hasFiles = !recentFileRows.isEmpty
        recentsEmptyLabel.isHidden = hasFolders || hasFiles

        if !hasFolders && !hasFiles {
            recentFoldersHeaderLabel.isHidden = true
            recentFilesHeaderLabel.isHidden = true
            recentsEmptyLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 22)
            return y + 22 + pad
        }

        let rowH: CGFloat = 30
        recentFoldersHeaderLabel.isHidden = !hasFolders
        if hasFolders {
            recentFoldersHeaderLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 16)
            y += 18
            for row in recentFolderRows {
                row.frame = NSRect(x: pad, y: y, width: innerW, height: rowH)
                y += rowH + 4
            }
            y += 4
        }

        recentFilesHeaderLabel.isHidden = !hasFiles
        if hasFiles {
            recentFilesHeaderLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 16)
            y += 18
            for row in recentFileRows {
                row.frame = NSRect(x: pad, y: y, width: innerW, height: rowH)
                y += rowH + 4
            }
        }

        return y + pad
    }

    private func layoutDownloadsCard(width: CGFloat) -> CGFloat {
        let pad: CGFloat = width < 360 ? 12 : 14
        let innerW = max(0, width - pad * 2)
        var y = pad

        let headerH: CGFloat = 24
        let openBtnW = min(max(68, ceil(downloadsOpenFolderButton.intrinsicContentSize.width)), max(68, floor(innerW * 0.45)))
        downloadsIcon.frame = NSRect(x: pad, y: y, width: 16, height: headerH)
        downloadsOpenFolderButton.frame = NSRect(
            x: pad + innerW - openBtnW,
            y: y,
            width: openBtnW,
            height: headerH
        )
        let titleW = max(0, downloadsOpenFolderButton.frame.minX - (pad + 22) - 6)
        downloadsTitleLabel.frame = NSRect(x: pad + 22, y: y, width: titleW, height: headerH)
        y += headerH + 8

        let isEmpty = downloadRows.isEmpty
        downloadsEmptyLabel.isHidden = !isEmpty
        if isEmpty {
            downloadsEmptyLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 22)
            return y + 22 + pad
        }

        let rowH: CGFloat = 32
        for row in downloadRows {
            row.frame = NSRect(x: pad, y: y, width: innerW, height: rowH)
            y += rowH + 4
        }

        return y + pad
    }

    private func layoutPinnedFolderCard(width: CGFloat) -> CGFloat {
        let pad: CGFloat = width < 360 ? 12 : 14
        let innerW = max(0, width - pad * 2)
        var y = pad

        let headerH: CGFloat = 24
        pinnedIcon.frame = NSRect(x: pad, y: y, width: 16, height: headerH)
        let hasValidFolder = snapshot.pinnedFolderStatus == .ready && snapshot.pinnedFolderURL != nil
        pinnedOpenFolderButton.isHidden = !hasValidFolder
        if hasValidFolder {
            let openBtnW = min(max(58, ceil(pinnedOpenFolderButton.intrinsicContentSize.width)), max(58, floor(innerW * 0.40)))
            pinnedOpenFolderButton.frame = NSRect(x: pad + innerW - openBtnW, y: y, width: openBtnW, height: headerH)
            let titleW = max(0, pinnedOpenFolderButton.frame.minX - (pad + 22) - 6)
            pinnedTitleLabel.frame = NSRect(x: pad + 22, y: y, width: titleW, height: headerH)
        } else {
            pinnedOpenFolderButton.frame = .zero
            pinnedTitleLabel.frame = NSRect(x: pad + 22, y: y, width: max(0, innerW - 22), height: headerH)
        }
        y += headerH + 8

        let needsPickerCTA = snapshot.pinnedFolderStatus != .ready
        let showEmpty = needsPickerCTA || pinnedRows.isEmpty
        pinnedEmptyLabel.isHidden = !showEmpty
        pinnedChooseFolderButton.isHidden = !needsPickerCTA

        if showEmpty {
            pinnedEmptyLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 22)
            y += 26
            if needsPickerCTA {
                let chooseW = min(innerW, max(110, ceil(pinnedChooseFolderButton.intrinsicContentSize.width)))
                pinnedChooseFolderButton.frame = NSRect(x: pad, y: y, width: chooseW, height: DesignTokens.minPointerTargetSize)
                y += DesignTokens.minPointerTargetSize
            } else {
                pinnedChooseFolderButton.frame = .zero
            }
            return y + pad
        }

        pinnedChooseFolderButton.frame = .zero
        let rowH: CGFloat = 30
        for row in pinnedRows {
            row.frame = NSRect(x: pad, y: y, width: innerW, height: rowH)
            y += rowH + 4
        }
        return y + pad
    }

    private func layoutDiskCard(width: CGFloat) -> CGFloat {
        let pad: CGFloat = width < 360 ? 12 : 14
        let innerW = max(0, width - pad * 2)
        var y = pad

        let headerH: CGFloat = 22
        diskIcon.frame = NSRect(x: pad, y: y, width: 16, height: headerH)
        diskTitleLabel.frame = NSRect(x: pad + 22, y: y, width: max(0, innerW - 22), height: headerH)
        y += headerH + 8

        let isEmpty = volumeRows.isEmpty
        diskEmptyLabel.isHidden = !isEmpty
        if isEmpty {
            diskEmptyLabel.frame = NSRect(x: pad, y: y, width: innerW, height: 22)
            return y + 22 + pad
        }

        let rowH: CGFloat = 46
        let useVolumeGrid = innerW >= 540 && volumeRows.count > 1
        if useVolumeGrid {
            let gap: CGFloat = 10
            let colW = floor((innerW - gap) / 2)
            let rightW = innerW - colW - gap
            for (idx, row) in volumeRows.enumerated() {
                let col = idx % 2
                let gridRow = idx / 2
                let rx = col == 0 ? pad : pad + colW + gap
                let rw = col == 0 ? colW : rightW
                let ry = y + CGFloat(gridRow) * (rowH + 8)
                row.frame = NSRect(x: rx, y: ry, width: rw, height: rowH)
            }
            let totalRows = (volumeRows.count + 1) / 2
            y += CGFloat(totalRows) * (rowH + 8)
        } else {
            for row in volumeRows {
                row.frame = NSRect(x: pad, y: y, width: innerW, height: rowH)
                y += rowH + 6
            }
        }

        return y + pad
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isInlineSearchActive else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command && (event.keyCode == 36 || event.keyCode == 76) {
            handOffToFullSearch()
            return true
        }
        if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "y" {
            return quickLookSelectedInlineResult()
        }
        if flags.isEmpty && event.keyCode == 53 {
            clearInlineSearch(clearFieldText: true)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        if isInlineSearchActive,
            event.keyCode == 49,
            !(window?.firstResponder is NSTextView),
            quickLookSelectedInlineResult()
        {
            return
        }
        super.keyDown(with: event)
    }

    private func executeDebouncedInlineSearch(rawQuery: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearInlineSearch(clearFieldText: false)
            return
        }
        startInlineSearch(query: trimmed)
    }

    private func startInlineSearch(query: String) {
        inlineSearchService.stop()
        inlineSearchGeneration += 1
        let generation = inlineSearchGeneration
        isInlineSearchActive = true
        isInlineSearchLoading = true
        selectedInlineResultIndex = nil
        inlineSearchStatusLabel.stringValue = GotooL10n.text(
            "home.search.inlineSearching",
            defaultValue: "Searching…"
        )
        needsLayout = true

        let completion: @MainActor ([FileEntry]) -> Void = { [weak self] entries in
            guard let self, self.inlineSearchGeneration == generation, self.isInlineSearchActive else { return }
            let bounded = Array(entries.prefix(Self.maxInlineSearchResults))
            self.isInlineSearchLoading = false
            self.inlineSearchResults = bounded
            self.selectedInlineResultIndex = bounded.isEmpty ? nil : 0
            if bounded.isEmpty {
                self.inlineSearchStatusLabel.stringValue = GotooL10n.text(
                    "home.search.inlineNoResults",
                    defaultValue: "No results"
                )
            } else {
                self.inlineSearchStatusLabel.stringValue = String(
                    format: GotooL10n.text("home.search.inlineCount", defaultValue: "%d results"),
                    bounded.count
                )
            }
            self.rebuildInlineSearchRows()
            self.applyTheme(self.activeThemeOverride)
            self.needsLayout = true
            self.onKeyViewLoopNeedsRebuild?()
        }

        if let handler = inlineSearchHandlerForTesting {
            handler(query, Self.maxInlineSearchResults, completion)
        } else {
            inlineSearchService.search(
                queryText: query,
                scopeURL: nil,
                limit: Self.maxInlineSearchResults,
                onComplete: completion
            )
        }
    }

    public func clearInlineSearch(clearFieldText: Bool = true) {
        inlineSearchDebouncer.cancel()
        inlineSearchService.stop()
        inlineSearchGeneration += 1
        isInlineSearchActive = false
        isInlineSearchLoading = false
        inlineSearchResults = []
        selectedInlineResultIndex = nil
        if clearFieldText && !searchField.stringValue.isEmpty {
            searchField.stringValue = ""
        }
        rebuildInlineSearchRows()
        needsLayout = true
        onKeyViewLoopNeedsRebuild?()
    }

    @discardableResult
    internal func moveInlineSearchSelection(delta: Int) -> Bool {
        guard isInlineSearchActive, !inlineSearchResults.isEmpty else { return false }
        let count = inlineSearchResults.count
        let current = selectedInlineResultIndex ?? (delta > 0 ? -1 : count)
        let next = max(0, min(count - 1, current + delta))
        selectedInlineResultIndex = next
        syncInlineSelectionVisuals()
        return true
    }

    private func syncInlineSelectionVisuals() {
        for (idx, row) in inlineSearchRows.enumerated() {
            row.isSelected = (selectedInlineResultIndex == idx)
        }
    }

    @discardableResult
    internal func quickLookSelectedInlineResult() -> Bool {
        guard isInlineSearchActive,
            let idx = selectedInlineResultIndex ?? (inlineSearchResults.isEmpty ? nil : 0),
            let entry = inlineSearchResults[safe: idx]
        else { return false }
        onFocused?()
        onQuickLookEntry?(entry)
        return true
    }

    private func openInlineSearchEntry(_ entry: FileEntry) {
        onFocused?()
        if entry.isDirectory {
            onNavigateURL?(entry.url)
        } else {
            onOpenEntry?(entry)
        }
    }

    internal func handOffToFullSearch() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        onFocused?()
        onPerformSearch?(query)
    }

    @objc private func filterChipClicked(_ sender: NSButton) {
        guard let spec = filterChipSpecs[safe: sender.tag] else { return }
        onFocused?()
        searchField.stringValue = spec.query
        inlineSearchDebouncer.schedule(query: spec.query, scope: .spotlight)
    }

    @objc private func viewAllResultsClicked() {
        handOffToFullSearch()
    }

    @objc private func openDownloadsFolderClicked() {
        onFocused?()
        onNavigateURL?(AutoStashService.defaultWatchDirectory)
    }

    @objc private func openPinnedFolderClicked() {
        guard let url = snapshot.pinnedFolderURL else { return }
        onFocused?()
        onNavigateURL?(url)
    }

    @objc private func choosePinnedFolderClicked() {
        onFocused?()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = GotooL10n.text("home.pinnedFolder.panelPrompt", defaultValue: "Pin Folder")
        panel.message = GotooL10n.text(
            "home.pinnedFolder.panelMessage",
            defaultValue: "Choose a local folder to display on Home"
        )
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let self,
                let selectedURL = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow)
            else { return }
            var updated = self.customization
            updated.pinnedFolderPath = selectedURL.standardizedFileURL.path
            updated.showPinnedFolder = true
            self.applyCustomization(updated)
            self.onCustomizationChanged?(updated)
        }
    }

    @objc private func customizeButtonClicked() {
        onFocused?()
        customizePopoverPresenter.toggle(
            customization: customization,
            relativeTo: customizeButton,
            preferredEdge: .maxY
        ) { [weak self] updated in
            guard let self else { return }
            self.applyCustomization(updated)
            self.onCustomizationChanged?(updated)
        }
    }

    // MARK: - Wallpaper Drag & Drop

    /// Returns the first existing, readable, non-directory local file URL matching `UTType.image`.
    public static func firstValidDroppedImageURL(from urls: [URL]) -> URL? {
        let fm = FileManager.default
        for url in urls {
            guard url.isFileURL else { continue }
            let standardized = url.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: standardized.path, isDirectory: &isDir),
                !isDir.boolValue,
                fm.isReadableFile(atPath: standardized.path)
            else { continue }
            let contentType =
                (try? standardized.resourceValues(forKeys: [.contentTypeKey]).contentType)
                ?? (standardized.pathExtension.isEmpty ? nil : UTType(filenameExtension: standardized.pathExtension))
            if let contentType, contentType.conforms(to: .image) {
                return standardized
            }
        }
        return nil
    }

    private static func extractDroppedFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }

    private func setDropHighlightVisible(_ visible: Bool) {
        isDropHighlightVisible = visible
        dropOverlayView.isHidden = !visible
        dropOverlayView.needsDisplay = true
    }

    internal func applyDroppedWallpaperImage(at url: URL) {
        var updated = customization
        updated.background.mode = .customImage
        updated.background.customImagePath = url.standardizedFileURL.path
        applyCustomization(updated)
        onCustomizationChanged?(updated)
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = Self.extractDroppedFileURLs(from: sender.draggingPasteboard)
        guard Self.firstValidDroppedImageURL(from: urls) != nil else {
            setDropHighlightVisible(false)
            return []
        }
        setDropHighlightVisible(true)
        return .copy
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = Self.extractDroppedFileURLs(from: sender.draggingPasteboard)
        guard Self.firstValidDroppedImageURL(from: urls) != nil else {
            setDropHighlightVisible(false)
            return []
        }
        setDropHighlightVisible(true)
        return .copy
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        setDropHighlightVisible(false)
    }

    public override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        setDropHighlightVisible(false)
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setDropHighlightVisible(false)
        let urls = Self.extractDroppedFileURLs(from: sender.draggingPasteboard)
        guard let imageURL = Self.firstValidDroppedImageURL(from: urls) else {
            return false
        }
        applyDroppedWallpaperImage(at: imageURL)
        return true
    }
}

/// Non-interactive drop highlight overlay displayed while dragging a valid wallpaper image over `HomeStartView`.
@MainActor
private final class HomeWallpaperDropOverlayView: NSView {

    private let badgeView = BackgroundView(frame: .zero)
    private let iconView = GotooCenteredSymbolView(symbol: "photo.badge.plus", pointSize: 15, weight: .medium)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("home.background.dropHint", defaultValue: "Drop image to set Home wallpaper")
    )
    private var borderWidth: CGFloat = DesignTokens.strokeHairline
    private var borderColor: NSColor = NSColor.controlAccentColor.withAlphaComponent(0.65)
    private var overlayFillColor: NSColor = NSColor.controlAccentColor.withAlphaComponent(0.08)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isHidden = true
        badgeView.cornerRadius = DesignTokens.radiusPill
        badgeView.addSubview(iconView)
        badgeView.addSubview(titleLabel)
        addSubview(badgeView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func applyTheme(_ theme: ResolvedTheme, surfaceStyle: HomeSurfaceStyle) {
        borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        borderColor = surfaceStyle.accent.withAlphaComponent(theme.isIncreasedContrast ? 0.90 : 0.65)
        overlayFillColor = surfaceStyle.accent.withAlphaComponent(theme.isDark ? 0.14 : 0.08)

        badgeView.backgroundColor = theme.surfaceRaised.withAlphaComponent(0.94)
        badgeView.borderColor = borderColor
        badgeView.borderWidth = borderWidth
        iconView.tintColor = surfaceStyle.accent
        titleLabel.font = DesignTokens.fontMedium(12.5)
        titleLabel.textColor = theme.inkPrimary
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let padX: CGFloat = 14
        let iconW: CGFloat = 18
        let gap: CGFloat = 8
        let textW = ceil(titleLabel.intrinsicContentSize.width)
        let badgeH = max(34, ceil(titleLabel.intrinsicContentSize.height) + 12)
        let badgeW = min(max(120, bounds.width - 32), padX * 2 + iconW + gap + textW)
        badgeView.frame = NSRect(
            x: floor((bounds.width - badgeW) / 2),
            y: floor((bounds.height - badgeH) / 2),
            width: badgeW,
            height: badgeH
        )
        iconView.frame = NSRect(x: padX, y: 0, width: iconW, height: badgeH)
        titleLabel.frame = NSRect(
            x: padX + iconW + gap,
            y: 0,
            width: max(0, badgeW - padX * 2 - iconW - gap),
            height: badgeH
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let insetRect = bounds.insetBy(dx: 8, dy: 8)
        guard insetRect.width > 4, insetRect.height > 4 else { return }
        let path = NSBezierPath(
            roundedRect: insetRect,
            xRadius: DesignTokens.radiusCard,
            yRadius: DesignTokens.radiusCard
        )
        overlayFillColor.setFill()
        path.fill()
        path.lineWidth = borderWidth
        borderColor.setStroke()
        path.stroke()
    }
}

// MARK: - Home Module Cards & Rows

@MainActor
internal final class HomeCardView: NSView {
    override var isFlipped: Bool { true }

    var backgroundColor: NSColor = .clear { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 0 {
        didSet {
            visualEffectView.layer?.cornerRadius = cornerRadius
            needsDisplay = true
        }
    }
    var borderColor: NSColor = .clear { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = 0 { didSet { needsDisplay = true } }
    var usesFrostedMaterial: Bool = false {
        didSet {
            visualEffectView.isHidden = !usesFrostedMaterial
            needsDisplay = true
        }
    }
    var visualEffectMaterial: NSVisualEffectView.Material = .popover {
        didSet { visualEffectView.material = visualEffectMaterial }
    }
    var visualEffectAppearance: NSAppearance? {
        didSet { visualEffectView.appearance = visualEffectAppearance }
    }

    private let visualEffectView = NSVisualEffectView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
        visualEffectView.blendingMode = .withinWindow
        visualEffectView.state = .active
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.masksToBounds = true
        visualEffectView.isHidden = true
        addSubview(visualEffectView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        visualEffectView.frame = bounds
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
        if borderWidth > 0 && borderColor.alphaComponent > 0 {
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
internal final class HomeActionRowView: GotooFocusableView {

    override var isFlipped: Bool { true }
    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusRow }
    var onClick: (() -> Void)?
    var onQuickLook: (() -> Void)?
    var isSelected: Bool = false {
        didSet {
            if isSelected != oldValue {
                needsDisplay = true
            }
        }
    }

    private let symbolView: GotooCenteredSymbolView?
    private let iconImageView: NSImageView?
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    private var isHovered = false
    private var currentTheme = AppState.shared.resolvedTheme

    internal var effectiveThemeForTesting: ResolvedTheme { currentTheme }

    init(title: String, subtitle: String, symbol: String?, iconImage: NSImage?, tooltip: String) {
        self.symbolView = symbol.map { GotooCenteredSymbolView(symbol: $0, pointSize: 12.5, weight: .medium) }
        if let iconImage {
            let iv = NSImageView(frame: .zero)
            iv.image = iconImage
            iv.imageScaling = .scaleProportionallyDown
            self.iconImageView = iv
        } else {
            self.iconImageView = nil
        }
        self.titleLabel = NSTextField.gotooOpticallyCenteredLabel(title, lineBreakMode: .byTruncatingMiddle)
        self.subtitleLabel = NSTextField.gotooOpticallyCenteredLabel(
            subtitle,
            alignment: .right,
            lineBreakMode: .byTruncatingMiddle
        )
        super.init(frame: .zero)
        toolTip = tooltip
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
        if let symbolView {
            addSubview(symbolView)
        }
        if let iconImageView {
            addSubview(iconImageView)
        }
        addSubview(titleLabel)
        addSubview(subtitleLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(_ theme: ResolvedTheme, surfaceStyle: HomeSurfaceStyle? = nil) {
        let resolvedTheme = surfaceStyle?.surfaceTheme ?? theme
        currentTheme = resolvedTheme
        symbolView?.tintColor = surfaceStyle?.accent ?? resolvedTheme.accent
        titleLabel.font = DesignTokens.fontBody(12)
        titleLabel.textColor = surfaceStyle?.inkPrimary ?? resolvedTheme.inkPrimary
        subtitleLabel.font = DesignTokens.fontSmall(10.5)
        subtitleLabel.textColor = surfaceStyle?.inkTertiary ?? resolvedTheme.inkTertiary
        updateBackground()
    }

    private func updateBackground() {
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isSelected {
            currentTheme.rowSelected.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow).fill()
        } else if isHovered {
            currentTheme.rowHover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow).fill()
        }
        drawKeyboardFocusRingIfNeeded()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, let onQuickLook {
            onQuickLook()
            return
        }
        super.keyDown(with: event)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onClick?()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateBackground()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onClick?()
        }
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let leftPad: CGFloat = 8
        let rightPad: CGFloat = 8
        let iconSize: CGFloat = 16
        let iconFrame = NSRect(x: leftPad, y: floor((h - iconSize) / 2), width: iconSize, height: iconSize)
        symbolView?.frame = NSRect(x: leftPad, y: 0, width: iconSize, height: h)
        iconImageView?.frame = iconFrame

        let textStartX = leftPad + iconSize + 8
        let showSubtitle = bounds.width >= 230 && !subtitleLabel.stringValue.isEmpty
        subtitleLabel.isHidden = !showSubtitle
        if showSubtitle {
            let subW = min(110, max(54, floor(bounds.width * 0.32)))
            subtitleLabel.frame = NSRect(x: bounds.width - rightPad - subW, y: 0, width: subW, height: h)
            let titleW = max(0, subtitleLabel.frame.minX - textStartX - 6)
            titleLabel.frame = NSRect(x: textStartX, y: 0, width: titleW, height: h)
        } else {
            let titleW = max(0, bounds.width - textStartX - rightPad)
            titleLabel.frame = NSRect(x: textStartX, y: 0, width: titleW, height: h)
        }
    }
}

@MainActor
internal final class HomeDownloadRowView: NSView {

    override var isFlipped: Bool { true }
    let entry: FileEntry
    var onOpen: ((FileEntry) -> Void)?
    var onQuickLook: ((FileEntry) -> Void)?
    var onStash: ((FileEntry) -> Void)?
    var onTrash: ((FileEntry) -> Void)?

    private let bgView = BackgroundView(frame: .zero)
    private let iconImageView = NSImageView(frame: .zero)
    private let titleLabel: NSTextField
    private let sizeLabel: NSTextField
    private let openBtn: GotooPillButton
    private let quickLookBtn: GotooPillButton
    private let stashBtn: GotooPillButton
    private let trashBtn: GotooPillButton
    private var isHovered = false
    private var currentTheme = AppState.shared.resolvedTheme

    internal var actionButtonsForTesting: [GotooPillButton] {
        [openBtn, quickLookBtn, stashBtn, trashBtn]
    }

    internal var effectiveThemeForTesting: ResolvedTheme { currentTheme }

    init(entry: FileEntry) {
        self.entry = entry
        self.titleLabel = NSTextField.gotooOpticallyCenteredLabel(entry.name, lineBreakMode: .byTruncatingMiddle)
        self.sizeLabel = NSTextField.gotooOpticallyCenteredLabel(entry.formattedSize, alignment: .right)
        let openTitle = GotooL10n.text("home.downloads.action.open", defaultValue: "Open")
        let qlTitle = GotooL10n.text("home.downloads.action.quickLook", defaultValue: "Quick Look")
        let stashTitle = GotooL10n.text("home.downloads.action.stash", defaultValue: "Stash")
        let trashTitle = GotooL10n.text("home.downloads.action.trash", defaultValue: "Move to Trash")

        self.openBtn = GotooPillButton(
            title: "",
            symbol: "arrow.up.right.square",
            style: .ghost,
            compactIconOnly: true,
            tooltip: openTitle
        )
        self.quickLookBtn = GotooPillButton(
            title: "",
            symbol: "eye",
            style: .ghost,
            compactIconOnly: true,
            tooltip: qlTitle
        )
        self.stashBtn = GotooPillButton(
            title: "",
            symbol: "tray.and.arrow.down",
            style: .ghost,
            compactIconOnly: true,
            tooltip: stashTitle
        )
        self.trashBtn = GotooPillButton(
            title: "",
            symbol: "trash",
            style: .ghost,
            compactIconOnly: true,
            tooltip: trashTitle
        )
        super.init(frame: .zero)

        bgView.cornerRadius = DesignTokens.radiusRow
        bgView.ignoresHitTest = true
        addSubview(bgView)

        iconImageView.image = NSWorkspace.shared.icon(forFile: entry.url.path)
        iconImageView.imageScaling = .scaleProportionallyDown
        addSubview(iconImageView)
        addSubview(titleLabel)
        addSubview(sizeLabel)

        openBtn.setAccessibilityLabel("\(openTitle): \(entry.name)")
        quickLookBtn.setAccessibilityLabel("\(qlTitle): \(entry.name)")
        stashBtn.setAccessibilityLabel("\(stashTitle): \(entry.name)")
        trashBtn.setAccessibilityLabel("\(trashTitle): \(entry.name)")

        openBtn.target = self
        openBtn.action = #selector(openClicked)
        quickLookBtn.target = self
        quickLookBtn.action = #selector(quickLookClicked)
        stashBtn.target = self
        stashBtn.action = #selector(stashClicked)
        trashBtn.target = self
        trashBtn.action = #selector(trashClicked)

        for btn in [openBtn, quickLookBtn, stashBtn, trashBtn] {
            btn.symbolPointSize = 11
            btn.horizontalPadding = 3
            btn.verticalPadding = 2
            addSubview(btn)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme(_ theme: ResolvedTheme, surfaceStyle: HomeSurfaceStyle? = nil) {
        let resolvedTheme = surfaceStyle?.surfaceTheme ?? theme
        currentTheme = resolvedTheme
        titleLabel.font = DesignTokens.fontBody(12)
        titleLabel.textColor = surfaceStyle?.inkPrimary ?? resolvedTheme.inkPrimary
        sizeLabel.font = DesignTokens.fontMonoDigits(10.5)
        sizeLabel.textColor = surfaceStyle?.inkTertiary ?? resolvedTheme.inkTertiary
        for btn in [openBtn, quickLookBtn, stashBtn, trashBtn] {
            btn.applyTheme(resolvedTheme)
        }
        updateBackground()
    }

    private func updateBackground() {
        bgView.backgroundColor = isHovered ? currentTheme.rowHover : .clear
        bgView.borderWidth = 0
        bgView.borderColor = .clear
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateBackground()
    }

    override func layout() {
        super.layout()
        bgView.frame = bounds
        let h = bounds.height
        let leftPad: CGFloat = 6
        let rightPad: CGFloat = 4
        let iconSize: CGFloat = 16
        iconImageView.frame = NSRect(x: leftPad, y: floor((h - iconSize) / 2), width: iconSize, height: iconSize)

        let btnSide: CGFloat = DesignTokens.minPointerTargetSize
        let btnGap: CGFloat = 2
        let btnY = floor((h - btnSide) / 2)
        var rightCursor = bounds.width - rightPad

        for btn in [trashBtn, stashBtn, quickLookBtn, openBtn] {
            rightCursor -= btnSide
            btn.frame = NSRect(x: max(leftPad, rightCursor), y: btnY, width: btnSide, height: btnSide)
            rightCursor -= btnGap
        }

        let textStartX = leftPad + iconSize + 6
        let showSize = bounds.width >= 300
        sizeLabel.isHidden = !showSize
        if showSize {
            let sizeW: CGFloat = 54
            let sizeX = max(textStartX, rightCursor - sizeW - 4)
            sizeLabel.frame = NSRect(x: sizeX, y: 0, width: sizeW, height: h)
            let titleW = max(0, sizeLabel.frame.minX - textStartX - 6)
            titleLabel.frame = NSRect(x: textStartX, y: 0, width: titleW, height: h)
        } else {
            let titleW = max(0, rightCursor - textStartX - 4)
            titleLabel.frame = NSRect(x: textStartX, y: 0, width: titleW, height: h)
        }
    }

    @objc private func openClicked() {
        onOpen?(entry)
    }

    @objc private func quickLookClicked() {
        onQuickLook?(entry)
    }

    @objc private func stashClicked() {
        onStash?(entry)
    }

    @objc private func trashClicked() {
        onTrash?(entry)
    }
}

@MainActor
internal final class HomeVolumeRowView: GotooFocusableView {

    override var isFlipped: Bool { true }
    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusControl }
    let volume: VolumeInfo
    var onClick: ((VolumeInfo) -> Void)?

    private let iconView: GotooCenteredSymbolView
    private let nameLabel: NSTextField
    private let capacityLabel: NSTextField
    private let barTrack = BackgroundView(frame: .zero)
    private let barFill = BackgroundView(frame: .zero)
    private var isHovered = false
    private var currentTheme = AppState.shared.resolvedTheme

    internal var borderWidthForTesting: CGFloat {
        currentTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
    }

    internal var effectiveThemeForTesting: ResolvedTheme { currentTheme }

    init(volume: VolumeInfo) {
        self.volume = volume
        let symbolName = volume.isInternal ? "internaldrive" : "externaldrive"
        self.iconView = GotooCenteredSymbolView(symbol: symbolName, pointSize: 13, weight: .medium)
        self.nameLabel = NSTextField.gotooOpticallyCenteredLabel(volume.name, lineBreakMode: .byTruncatingTail)
        self.capacityLabel = NSTextField.gotooOpticallyCenteredLabel(
            Self.capacitySummary(for: volume),
            alignment: .right,
            lineBreakMode: .byTruncatingTail
        )
        super.init(frame: .zero)

        toolTip = volume.url.path
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(volume.name)
        setAccessibilityValue(Self.accessibilityCapacityValue(for: volume))

        barTrack.cornerRadius = 3
        barTrack.ignoresHitTest = true
        barFill.cornerRadius = 3
        barFill.ignoresHitTest = true

        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(capacityLabel)
        addSubview(barTrack)
        barTrack.addSubview(barFill)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func capacitySummary(for volume: VolumeInfo) -> String {
        guard let total = volume.totalBytes, let available = volume.availableBytes else {
            return ""
        }
        let availText = ByteCountFormatter.string(fromByteCount: available, countStyle: .file)
        let totalText = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
        return String(
            format: GotooL10n.text("home.diskSpace.availableOfTotal", defaultValue: "%@ free of %@"),
            availText,
            totalText
        )
    }

    private static func accessibilityCapacityValue(for volume: VolumeInfo) -> String? {
        let summary = capacitySummary(for: volume)
        let percentText = volume.usageFraction.map {
            "\(Int((min(1.0, max(0.0, $0)) * 100).rounded()))%"
        }
        switch (summary.isEmpty, percentText) {
        case (false, let pct?):
            return "\(summary) (\(pct))"
        case (false, nil):
            return summary
        case (true, let pct?):
            return pct
        case (true, nil):
            return nil
        }
    }

    func applyTheme(_ theme: ResolvedTheme, surfaceStyle: HomeSurfaceStyle? = nil) {
        let resolvedTheme = surfaceStyle?.surfaceTheme ?? theme
        currentTheme = resolvedTheme
        iconView.tintColor = surfaceStyle?.accent ?? resolvedTheme.accent
        nameLabel.font = DesignTokens.fontMedium(12)
        nameLabel.textColor = surfaceStyle?.inkPrimary ?? resolvedTheme.inkPrimary
        capacityLabel.font = DesignTokens.fontMonoDigits(10.5)
        capacityLabel.textColor = surfaceStyle?.inkSecondary ?? resolvedTheme.inkSecondary
        barTrack.backgroundColor = resolvedTheme.controlBg
        let fraction = volume.usageFraction ?? 0
        if fraction >= 0.92 {
            barFill.backgroundColor = resolvedTheme.danger
        } else if fraction >= 0.80 {
            barFill.backgroundColor = resolvedTheme.warning
        } else {
            barFill.backgroundColor = surfaceStyle?.accent ?? resolvedTheme.accent
        }
        updateBackground()
    }

    private func updateBackground() {
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let fillColor = isHovered ? currentTheme.rowHover : currentTheme.controlBg.withAlphaComponent(0.45)
        fillColor.setFill()
        NSBezierPath(
            roundedRect: bounds,
            xRadius: DesignTokens.radiusControl,
            yRadius: DesignTokens.radiusControl
        ).fill()

        let borderWidth = currentTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let borderColor = currentTheme.isIncreasedContrast ? currentTheme.strokeStrong : currentTheme.hairline
        let inset = borderWidth / 2
        let borderRect = bounds.insetBy(dx: inset, dy: inset)
        let borderPath = NSBezierPath(
            roundedRect: borderRect,
            xRadius: DesignTokens.radiusControl,
            yRadius: DesignTokens.radiusControl
        )
        borderPath.lineWidth = borderWidth
        borderColor.setStroke()
        borderPath.stroke()

        drawKeyboardFocusRingIfNeeded()
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onClick?(volume)
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateBackground()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onClick?(volume)
        }
    }

    override func layout() {
        super.layout()
        let padX: CGFloat = 10
        let topH: CGFloat = 22
        let topY: CGFloat = 5
        iconView.frame = NSRect(x: padX, y: topY, width: 16, height: topH)

        let capW = min(132, max(0, floor((bounds.width - padX * 2 - 22) * 0.5)))
        let showCapacity = bounds.width >= 210 && !capacityLabel.stringValue.isEmpty
        capacityLabel.isHidden = !showCapacity
        if showCapacity {
            capacityLabel.frame = NSRect(x: bounds.width - padX - capW, y: topY, width: capW, height: topH)
            let nameW = max(0, capacityLabel.frame.minX - (padX + 22) - 6)
            nameLabel.frame = NSRect(x: padX + 22, y: topY, width: nameW, height: topH)
        } else {
            let nameW = max(0, bounds.width - (padX + 22) - padX)
            nameLabel.frame = NSRect(x: padX + 22, y: topY, width: nameW, height: topH)
        }

        let barY = topY + topH + 6
        let barW = max(0, bounds.width - padX * 2)
        let barH: CGFloat = 6
        barTrack.frame = NSRect(x: padX, y: barY, width: barW, height: barH)
        let fraction = CGFloat(volume.usageFraction ?? 0)
        barFill.frame = NSRect(x: 0, y: 0, width: max(fraction > 0 ? 4 : 0, floor(barW * fraction)), height: barH)
    }
}
