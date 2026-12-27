import AppKit
import Foundation

/// Pure AppKit Home start view hosted inside `FileBrowserView` for the virtual `gotoo-home://start` location.
/// Renders four responsive modules: Quick Launch Search & Filter Chips, Smart Recents, Downloads Inbox, and Disk Space.
@MainActor
public final class HomeStartView: NSView {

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
    public var onFocused: (() -> Void)?
    public var onKeyViewLoopNeedsRebuild: (() -> Void)?

    public private(set) var snapshot = HomeStartSnapshot()
    public private(set) var typographyTier: TypographyTier = .standard

    private let scrollView = GotooScrollView(frame: .zero)
    private let documentView = FlippedView(frame: .zero)

    private let searchCard = HomeCardView(frame: .zero)
    private let recentsCard = HomeCardView(frame: .zero)
    private let downloadsCard = HomeCardView(frame: .zero)
    private let diskCard = HomeCardView(frame: .zero)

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

    private let diskIcon = GotooCenteredSymbolView(symbol: "internaldrive", pointSize: 13, weight: .medium)
    private let diskTitleLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private let diskEmptyLabel = NSTextField.gotooOpticallyCenteredLabel("")
    private var volumeRows: [HomeVolumeRowView] = []

    private var activeThemeOverride: ResolvedTheme?
    private var isTwoColumnLayout = false

    internal var cardsForTesting: [HomeCardView] {
        [searchCard, recentsCard, downloadsCard, diskCard]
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

    internal var documentViewForTesting: NSView {
        documentView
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

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = documentView
        addSubview(scrollView)

        for card in [searchCard, recentsCard, downloadsCard, diskCard] {
            card.cornerRadius = DesignTokens.radiusCard
            documentView.addSubview(card)
        }

        setupSearchCard()
        setupRecentsCard()
        setupDownloadsCard()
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
        searchField.onCommandSelector = { [weak self] selector in
            guard let self else { return false }
            if selector == #selector(NSResponder.insertNewline(_:)) {
                let query = self.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty else { return true }
                self.onFocused?()
                self.onPerformSearch?(query)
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
        let cardBorderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let cardBorderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline

        layer?.backgroundColor = theme.canvasBackground.cgColor

        for card in [searchCard, recentsCard, downloadsCard, diskCard] {
            card.backgroundColor = theme.surfaceBackground
            card.borderColor = cardBorderColor
            card.borderWidth = cardBorderWidth
        }

        heroIcon.tintColor = theme.accent
        heroTitleLabel.font = DesignTokens.fontTitle(16)
        heroTitleLabel.textColor = theme.inkPrimary
        heroSubtitleLabel.font = scale.controlFont
        heroSubtitleLabel.textColor = theme.inkSecondary
        searchField.applyTheme()
        for chip in filterChipButtons {
            chip.applyTheme()
        }

        recentsIcon.tintColor = theme.accent
        recentsTitleLabel.font = DesignTokens.fontMedium(13)
        recentsTitleLabel.textColor = theme.inkPrimary
        recentFoldersHeaderLabel.font = DesignTokens.fontSection(10.5)
        recentFoldersHeaderLabel.textColor = theme.inkTertiary
        recentFilesHeaderLabel.font = DesignTokens.fontSection(10.5)
        recentFilesHeaderLabel.textColor = theme.inkTertiary
        recentsEmptyLabel.font = scale.controlFont
        recentsEmptyLabel.textColor = theme.inkTertiary

        downloadsIcon.tintColor = theme.accent
        downloadsTitleLabel.font = DesignTokens.fontMedium(13)
        downloadsTitleLabel.textColor = theme.inkPrimary
        downloadsOpenFolderButton.applyTheme()
        downloadsEmptyLabel.font = scale.controlFont
        downloadsEmptyLabel.textColor = theme.inkTertiary

        diskIcon.tintColor = theme.accent
        diskTitleLabel.font = DesignTokens.fontMedium(13)
        diskTitleLabel.textColor = theme.inkPrimary
        diskEmptyLabel.font = scale.controlFont
        diskEmptyLabel.textColor = theme.inkTertiary

        for row in recentFolderRows {
            row.applyTheme(theme)
        }
        for row in recentFileRows {
            row.applyTheme(theme)
        }
        for row in downloadRows {
            row.applyTheme(theme)
        }
        for row in volumeRows {
            row.applyTheme(theme)
        }
    }

    private func rebuildDynamicRows() {
        rebuildRecentsRows()
        rebuildDownloadsRows()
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
        scrollView.frame = bounds

        let viewportWidth = max(1, scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width)
        let outerInsetX: CGFloat = viewportWidth < 420 ? 12 : 20
        let outerInsetY: CGFloat = 16
        let cardGap: CGFloat = 12
        let availableWidth = max(0, viewportWidth - outerInsetX * 2)
        let contentWidth = min(availableWidth, 980)
        let originX = floor((viewportWidth - contentWidth) / 2)

        isTwoColumnLayout = contentWidth >= 600

        var cursorY = outerInsetY

        let searchHeight = layoutSearchCard(width: contentWidth)
        searchCard.frame = NSRect(x: originX, y: cursorY, width: contentWidth, height: searchHeight)
        cursorY += searchHeight + cardGap

        if isTwoColumnLayout {
            let columnWidth = floor((contentWidth - cardGap) / 2)
            let rightColumnWidth = contentWidth - columnWidth - cardGap
            let recentsHeight = layoutRecentsCard(width: columnWidth)
            let downloadsHeight = layoutDownloadsCard(width: rightColumnWidth)
            let pairedHeight = max(recentsHeight, downloadsHeight)
            recentsCard.frame = NSRect(x: originX, y: cursorY, width: columnWidth, height: pairedHeight)
            downloadsCard.frame = NSRect(
                x: originX + columnWidth + cardGap,
                y: cursorY,
                width: rightColumnWidth,
                height: pairedHeight
            )
            cursorY += pairedHeight + cardGap
        } else {
            let recentsHeight = layoutRecentsCard(width: contentWidth)
            recentsCard.frame = NSRect(x: originX, y: cursorY, width: contentWidth, height: recentsHeight)
            cursorY += recentsHeight + cardGap

            let downloadsHeight = layoutDownloadsCard(width: contentWidth)
            downloadsCard.frame = NSRect(x: originX, y: cursorY, width: contentWidth, height: downloadsHeight)
            cursorY += downloadsHeight + cardGap
        }

        let diskHeight = layoutDiskCard(width: contentWidth)
        diskCard.frame = NSRect(x: originX, y: cursorY, width: contentWidth, height: diskHeight)
        cursorY += diskHeight + outerInsetY

        let docHeight = max(bounds.height, cursorY)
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

    @objc private func filterChipClicked(_ sender: NSButton) {
        guard let spec = filterChipSpecs[safe: sender.tag] else { return }
        onFocused?()
        onPerformSearch?(spec.query)
    }

    @objc private func openDownloadsFolderClicked() {
        onFocused?()
        onNavigateURL?(AutoStashService.defaultWatchDirectory)
    }
}

// MARK: - Home Module Cards & Rows

@MainActor
internal final class HomeCardView: NSView {
    override var isFlipped: Bool { true }

    var backgroundColor: NSColor = .clear { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 0 { didSet { needsDisplay = true } }
    var borderColor: NSColor = .clear { didSet { needsDisplay = true } }
    var borderWidth: CGFloat = 0 { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
    }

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

    private let symbolView: GotooCenteredSymbolView?
    private let iconImageView: NSImageView?
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    private var isHovered = false
    private var currentTheme = AppState.shared.resolvedTheme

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

    func applyTheme(_ theme: ResolvedTheme) {
        currentTheme = theme
        symbolView?.tintColor = theme.accent
        titleLabel.font = DesignTokens.fontBody(12)
        titleLabel.textColor = theme.inkPrimary
        subtitleLabel.font = DesignTokens.fontSmall(10.5)
        subtitleLabel.textColor = theme.inkTertiary
        updateBackground()
    }

    private func updateBackground() {
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered {
            currentTheme.rowHover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow).fill()
        }
        drawKeyboardFocusRingIfNeeded()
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

    func applyTheme(_ theme: ResolvedTheme) {
        currentTheme = theme
        titleLabel.font = DesignTokens.fontBody(12)
        titleLabel.textColor = theme.inkPrimary
        sizeLabel.font = DesignTokens.fontMonoDigits(10.5)
        sizeLabel.textColor = theme.inkTertiary
        for btn in [openBtn, quickLookBtn, stashBtn, trashBtn] {
            btn.applyTheme()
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

    func applyTheme(_ theme: ResolvedTheme) {
        currentTheme = theme
        iconView.tintColor = theme.accent
        nameLabel.font = DesignTokens.fontMedium(12)
        nameLabel.textColor = theme.inkPrimary
        capacityLabel.font = DesignTokens.fontMonoDigits(10.5)
        capacityLabel.textColor = theme.inkSecondary
        barTrack.backgroundColor = theme.controlBg
        let fraction = volume.usageFraction ?? 0
        if fraction >= 0.92 {
            barFill.backgroundColor = theme.danger
        } else if fraction >= 0.80 {
            barFill.backgroundColor = theme.warning
        } else {
            barFill.backgroundColor = theme.accent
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
