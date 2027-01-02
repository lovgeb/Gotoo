import AppKit
import GotooAI

/// Zero-selection folder overview hosted inside `PreviewPanelView.quickLookContainer`.
/// Displays folder summary, asynchronous total size, clickable space breakdown, cleanup suggestions,
/// and universal Tidy Folder controls for eligible local folders.
@MainActor
public final class FolderInsightsView: NSView, GotooThemeable, TextScaleResponsive {

    public var onSelectURLs: ((Set<URL>) -> Void)?
    public var onTidyFolder: ((URL, DownloadsTidyOptions) -> Void)?

    private let scrollView = GotooScrollView(frame: .zero)
    private let docView = FlippedView(frame: .zero)
    private let rootStack = NSStackView()

    // Header
    private let headerRow = NSView(frame: .zero)
    private let folderIconView = GotooCenteredSymbolView(symbol: "folder.fill", pointSize: 18, weight: .medium)
    private let folderNameLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontTitle(13.5),
        alignment: .left,
        lineBreakMode: .byTruncatingMiddle
    )
    private let folderMetaLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11),
        alignment: .left,
        lineBreakMode: .byTruncatingTail
    )
    private let totalSizeLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMonoDigits(12),
        alignment: .right,
        lineBreakMode: .byTruncatingTail
    )
    private let headerDivider = HairlineView(frame: .zero)

    // Breakdown section
    private let breakdownHeaderLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("folderInsights.section.spaceBreakdown", defaultValue: "Space Breakdown"),
        font: DesignTokens.fontSection(11),
        alignment: .left,
        lineBreakMode: .byTruncatingTail
    )
    private let breakdownCard = BackgroundView(frame: .zero)
    private let breakdownStack = NSStackView()
    private var breakdownRowViews: [FolderInsightBreakdownRow] = []

    // Suggestions section
    private let suggestionsHeaderLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("folderInsights.section.suggestions", defaultValue: "Suggestions"),
        font: DesignTokens.fontSection(11),
        alignment: .left,
        lineBreakMode: .byTruncatingTail
    )
    private let suggestionsCard = BackgroundView(frame: .zero)
    private let suggestionsStack = NSStackView()
    private var suggestionRowViews: [FolderInsightSuggestionRow] = []

    // Tidy section (local folders only)
    private let tidyDivider = HairlineView(frame: .zero)
    private let tidySectionStack = NSStackView()
    private let routeScreenshotsCheckBox = GotooCheckBox(
        title: GotooL10n.text(
            "folderInsights.tidy.option.routeScreenshots",
            defaultValue: "Screenshots → Pictures/Screenshots"
        ),
        isChecked: false
    )
    private let trashInstallersCheckBox = GotooCheckBox(
        title: GotooL10n.text(
            "folderInsights.tidy.option.trashInstallers",
            defaultValue: "Trash installed .dmg installers"
        ),
        isChecked: false
    )
    private let tidyFolderBtn = GotooPillButton(
        title: GotooL10n.text("folderInsights.action.tidyFolder", defaultValue: "Tidy Folder…"),
        symbol: "sparkles",
        style: .accent,
        tooltip: GotooL10n.text("folderInsights.action.tidyFolderTooltip", defaultValue: "Organize loose files in this folder")
    )

    // Empty / non-local note
    private let emptyNoticeLabel = NSTextField(wrappingLabelWithString: "")

    private var currentSnapshot: FolderInsightsSnapshot?
    private var isCompactIconOnly: Bool = false
    private var typographyTier: TypographyTier = .standard

    // MARK: - Testing Hooks

    internal var displayedFolderNameForTesting: String { folderNameLabel.stringValue }
    internal var displayedTotalSizeForTesting: String { totalSizeLabel.stringValue }
    internal var displayedMetaTextForTesting: String { folderMetaLabel.stringValue }
    internal var breakdownRowCountForTesting: Int { breakdownRowViews.count }
    internal var suggestionRowCountForTesting: Int { suggestionRowViews.count }
    internal var tidyButtonForTesting: GotooPillButton { tidyFolderBtn }
    internal var isTidySectionVisibleForTesting: Bool { !tidySectionStack.isHidden }
    internal var routeScreenshotsCheckBoxForTesting: GotooCheckBox { routeScreenshotsCheckBox }
    internal var trashInstallersCheckBoxForTesting: GotooCheckBox { trashInstallersCheckBox }
    internal var breakdownCardBorderWidthForTesting: CGFloat { breakdownCard.borderWidth }
    internal var suggestionsCardBorderWidthForTesting: CGFloat { suggestionsCard.borderWidth }
    internal var folderNameLabelForTesting: NSTextField { folderNameLabel }

    internal func triggerBreakdownClickForTesting(at index: Int) {
        guard breakdownRowViews.indices.contains(index) else { return }
        breakdownRowViews[index].triggerClickForTesting()
    }

    internal func triggerSuggestionClickForTesting(at index: Int) {
        guard suggestionRowViews.indices.contains(index) else { return }
        suggestionRowViews[index].triggerClickForTesting()
    }

    public var currentTidyOptions: DownloadsTidyOptions {
        DownloadsTidyOptions(
            routeScreenshotsToPictures: routeScreenshotsCheckBox.isChecked,
            moveInstalledInstallersToTrash: trashInstallersCheckBox.isChecked
        )
    }

    // MARK: - Lifecycle

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        scrollView.documentView = docView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 8
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(rootStack)

        // Header row
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        folderIconView.translatesAutoresizingMaskIntoConstraints = false
        folderNameLabel.translatesAutoresizingMaskIntoConstraints = false
        folderMetaLabel.translatesAutoresizingMaskIntoConstraints = false
        totalSizeLabel.translatesAutoresizingMaskIntoConstraints = false

        folderNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        folderMetaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        totalSizeLabel.setContentHuggingPriority(.required, for: .horizontal)
        totalSizeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        headerRow.addSubview(folderIconView)
        headerRow.addSubview(folderNameLabel)
        headerRow.addSubview(folderMetaLabel)
        headerRow.addSubview(totalSizeLabel)

        NSLayoutConstraint.activate([
            headerRow.heightAnchor.constraint(equalToConstant: 40),

            folderIconView.leadingAnchor.constraint(equalTo: headerRow.leadingAnchor),
            folderIconView.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            folderIconView.widthAnchor.constraint(equalToConstant: 24),
            folderIconView.heightAnchor.constraint(equalToConstant: 24),

            folderNameLabel.topAnchor.constraint(equalTo: headerRow.topAnchor, constant: 2),
            folderNameLabel.leadingAnchor.constraint(equalTo: folderIconView.trailingAnchor, constant: 8),
            folderNameLabel.trailingAnchor.constraint(lessThanOrEqualTo: totalSizeLabel.leadingAnchor, constant: -6),
            folderNameLabel.heightAnchor.constraint(equalToConstant: 20),

            folderMetaLabel.topAnchor.constraint(equalTo: folderNameLabel.bottomAnchor, constant: 1),
            folderMetaLabel.leadingAnchor.constraint(equalTo: folderNameLabel.leadingAnchor),
            folderMetaLabel.trailingAnchor.constraint(lessThanOrEqualTo: totalSizeLabel.leadingAnchor, constant: -6),
            folderMetaLabel.heightAnchor.constraint(equalToConstant: 16),

            totalSizeLabel.trailingAnchor.constraint(equalTo: headerRow.trailingAnchor),
            totalSizeLabel.centerYAnchor.constraint(equalTo: headerRow.centerYAnchor),
            totalSizeLabel.heightAnchor.constraint(equalToConstant: 20),
        ])

        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        headerDivider.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline).isActive = true

        // Breakdown card
        breakdownHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        breakdownHeaderLabel.heightAnchor.constraint(equalToConstant: 16).isActive = true

        breakdownCard.cornerRadius = DesignTokens.radiusControl
        breakdownCard.translatesAutoresizingMaskIntoConstraints = false

        breakdownStack.orientation = .vertical
        breakdownStack.alignment = .leading
        breakdownStack.spacing = 2
        breakdownStack.translatesAutoresizingMaskIntoConstraints = false
        breakdownCard.addSubview(breakdownStack)
        NSLayoutConstraint.activate([
            breakdownStack.topAnchor.constraint(equalTo: breakdownCard.topAnchor, constant: 4),
            breakdownStack.leadingAnchor.constraint(equalTo: breakdownCard.leadingAnchor, constant: 4),
            breakdownStack.trailingAnchor.constraint(equalTo: breakdownCard.trailingAnchor, constant: -4),
            breakdownStack.bottomAnchor.constraint(equalTo: breakdownCard.bottomAnchor, constant: -4),
        ])

        // Suggestions card
        suggestionsHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        suggestionsHeaderLabel.heightAnchor.constraint(equalToConstant: 16).isActive = true

        suggestionsCard.cornerRadius = DesignTokens.radiusControl
        suggestionsCard.translatesAutoresizingMaskIntoConstraints = false

        suggestionsStack.orientation = .vertical
        suggestionsStack.alignment = .leading
        suggestionsStack.spacing = 2
        suggestionsStack.translatesAutoresizingMaskIntoConstraints = false
        suggestionsCard.addSubview(suggestionsStack)
        NSLayoutConstraint.activate([
            suggestionsStack.topAnchor.constraint(equalTo: suggestionsCard.topAnchor, constant: 4),
            suggestionsStack.leadingAnchor.constraint(equalTo: suggestionsCard.leadingAnchor, constant: 4),
            suggestionsStack.trailingAnchor.constraint(equalTo: suggestionsCard.trailingAnchor, constant: -4),
            suggestionsStack.bottomAnchor.constraint(equalTo: suggestionsCard.bottomAnchor, constant: -4),
        ])

        // Empty / non-local notice
        emptyNoticeLabel.font = DesignTokens.fontSmall(11)
        emptyNoticeLabel.lineBreakMode = .byWordWrapping
        emptyNoticeLabel.maximumNumberOfLines = 0
        emptyNoticeLabel.isHidden = true
        emptyNoticeLabel.translatesAutoresizingMaskIntoConstraints = false

        // Tidy section
        tidyDivider.translatesAutoresizingMaskIntoConstraints = false
        tidyDivider.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline).isActive = true

        tidySectionStack.orientation = .vertical
        tidySectionStack.alignment = .leading
        tidySectionStack.spacing = 6
        tidySectionStack.translatesAutoresizingMaskIntoConstraints = false

        routeScreenshotsCheckBox.titleFont = DesignTokens.fontSmall(11)
        routeScreenshotsCheckBox.toolTip = GotooL10n.text(
            "folderInsights.tidy.option.routeScreenshotsTooltip",
            defaultValue: "Move detected screenshots into ~/Pictures/Screenshots during Tidy Folder"
        )
        routeScreenshotsCheckBox.translatesAutoresizingMaskIntoConstraints = false

        trashInstallersCheckBox.titleFont = DesignTokens.fontSmall(11)
        trashInstallersCheckBox.toolTip = GotooL10n.text(
            "folderInsights.tidy.option.trashInstallersTooltip",
            defaultValue: "Move already-installed .dmg installers to Trash during Tidy Folder (reversible via Undo)"
        )
        trashInstallersCheckBox.translatesAutoresizingMaskIntoConstraints = false

        tidyFolderBtn.font = DesignTokens.fontMedium(11.5)
        tidyFolderBtn.symbolPointSize = 11.5
        tidyFolderBtn.cornerRadius = DesignTokens.radiusControl
        tidyFolderBtn.horizontalPadding = 12
        tidyFolderBtn.verticalPadding = 5
        tidyFolderBtn.target = self
        tidyFolderBtn.action = #selector(handleTidyFolderClicked)
        tidyFolderBtn.translatesAutoresizingMaskIntoConstraints = false
        tidyFolderBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.minPointerTarget).isActive = true
        updateTidyButtonTooltip()

        tidySectionStack.addArrangedSubview(routeScreenshotsCheckBox)
        tidySectionStack.addArrangedSubview(trashInstallersCheckBox)
        tidySectionStack.addArrangedSubview(tidyFolderBtn)

        let sections: [NSView] = [
            headerRow,
            headerDivider,
            breakdownHeaderLabel,
            breakdownCard,
            suggestionsHeaderLabel,
            suggestionsCard,
            emptyNoticeLabel,
            tidyDivider,
            tidySectionStack,
        ]
        for section in sections {
            rootStack.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            rootStack.topAnchor.constraint(equalTo: docView.topAnchor, constant: 4),
            rootStack.leadingAnchor.constraint(equalTo: docView.leadingAnchor, constant: 2),
            rootStack.trailingAnchor.constraint(equalTo: docView.trailingAnchor, constant: -2),
            rootStack.bottomAnchor.constraint(lessThanOrEqualTo: docView.bottomAnchor, constant: -6),

            routeScreenshotsCheckBox.widthAnchor.constraint(lessThanOrEqualTo: tidySectionStack.widthAnchor),
            trashInstallersCheckBox.widthAnchor.constraint(lessThanOrEqualTo: tidySectionStack.widthAnchor),
            tidyFolderBtn.widthAnchor.constraint(lessThanOrEqualTo: tidySectionStack.widthAnchor),
        ])

        applyTheme()
    }

    // MARK: - Public API

    public func display(snapshot: FolderInsightsSnapshot) {
        currentSnapshot = snapshot

        folderIconView.symbolName = resolvedHeaderSymbol(for: snapshot)
        folderNameLabel.stringValue = snapshot.displayName
        folderNameLabel.toolTip = snapshot.folderURL.path

        folderMetaLabel.stringValue = formattedItemCountSummary(snapshot)
        if snapshot.isCalculatingSize {
            totalSizeLabel.stringValue = GotooL10n.text("folderInsights.size.calculating", defaultValue: "Calculating…")
        } else if snapshot.isLocalFolder {
            totalSizeLabel.stringValue = FileSizeFormatter.formatSystem(snapshot.effectiveTotalBytes)
        } else if snapshot.immediateKnownBytes > 0 {
            totalSizeLabel.stringValue = FileSizeFormatter.formatSystem(snapshot.immediateKnownBytes)
        } else {
            totalSizeLabel.stringValue = "—"
        }

        rebuildBreakdownRows(snapshot.breakdown)
        rebuildSuggestionRows(snapshot.suggestions)

        let showBreakdown = !snapshot.breakdown.isEmpty
        breakdownHeaderLabel.isHidden = !showBreakdown
        breakdownCard.isHidden = !showBreakdown

        let showSuggestions = !snapshot.suggestions.isEmpty
        suggestionsHeaderLabel.isHidden = !showSuggestions
        suggestionsCard.isHidden = !showSuggestions

        if !snapshot.isLocalFolder {
            emptyNoticeLabel.stringValue =
                snapshot.isArchive
                ? GotooL10n.text(
                    "folderInsights.notice.archive",
                    defaultValue: "Archive folder summary (recursive local scan skipped)."
                )
                : GotooL10n.text(
                    "folderInsights.notice.remote",
                    defaultValue: "Remote folder summary (recursive local scan skipped)."
                )
            emptyNoticeLabel.isHidden = false
        } else if snapshot.totalItemCount == 0 {
            emptyNoticeLabel.stringValue = GotooL10n.text(
                "folderInsights.notice.emptyFolder",
                defaultValue: "This folder is empty."
            )
            emptyNoticeLabel.isHidden = false
        } else {
            emptyNoticeLabel.isHidden = true
        }

        let showTidy = snapshot.isLocalFolder
        tidyDivider.isHidden = !showTidy
        tidySectionStack.isHidden = !showTidy
        tidyFolderBtn.isEnabled = snapshot.hasLooseFiles || snapshot.totalItemCount > 0
        updateTidyButtonTooltip()

        applyTheme()
        syncDocumentSize()
    }

    public func clear() {
        currentSnapshot = nil
        rebuildBreakdownRows([])
        rebuildSuggestionRows([])
    }

    public func setCompactIconOnly(_ compact: Bool) {
        guard isCompactIconOnly != compact else { return }
        isCompactIconOnly = compact
        tidyFolderBtn.compactIconOnly = compact
        tidyFolderBtn.horizontalPadding = compact ? 8 : 12
        tidyFolderBtn.invalidateIntrinsicContentSize()
        tidyFolderBtn.needsDisplay = true
        updateTidyButtonTooltip()
        syncDocumentSize()
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        applyTextScale()
    }

    public func applyTextScale() {
        let scale = DesignTokens.typography(for: typographyTier)
        folderNameLabel.font = DesignTokens.fontTitle(max(12.5, scale.bodySize + 0.5))
        folderMetaLabel.font = scale.metaFont
        totalSizeLabel.font = DesignTokens.fontMonoDigits(max(11.0, scale.metaSize))
        breakdownHeaderLabel.font = scale.sectionFont
        suggestionsHeaderLabel.font = scale.sectionFont
        emptyNoticeLabel.font = scale.metaFont
        routeScreenshotsCheckBox.titleFont = scale.metaFont
        trashInstallersCheckBox.titleFont = scale.metaFont
        tidyFolderBtn.font = DesignTokens.fontMedium(max(11.0, scale.metaSize))
        for row in breakdownRowViews {
            row.applyTypography(scale)
        }
        for row in suggestionRowViews {
            row.applyTypography(scale)
        }
        syncDocumentSize()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        let strokeWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let cardBorderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline

        folderIconView.tintColor = theme.accent
        folderNameLabel.textColor = theme.inkPrimary
        folderMetaLabel.textColor = theme.inkSecondary
        totalSizeLabel.textColor = theme.inkPrimary

        headerDivider.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        tidyDivider.lineColor = theme.hairline.scalingAlpha(by: 0.75)

        breakdownHeaderLabel.textColor = theme.sidebarSectionTitle
        breakdownCard.backgroundColor = theme.surfaceBackground
        breakdownCard.borderColor = cardBorderColor
        breakdownCard.borderWidth = strokeWidth

        suggestionsHeaderLabel.textColor = theme.sidebarSectionTitle
        suggestionsCard.backgroundColor = theme.surfaceBackground
        suggestionsCard.borderColor = cardBorderColor
        suggestionsCard.borderWidth = strokeWidth

        emptyNoticeLabel.textColor = theme.inkTertiary

        routeScreenshotsCheckBox.applyTheme()
        trashInstallersCheckBox.applyTheme()
        tidyFolderBtn.applyTheme()

        for row in breakdownRowViews {
            row.applyTheme()
        }
        for row in suggestionRowViews {
            row.applyTheme()
        }
        scrollView.applyThemeToScrollers()
        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        syncDocumentSize()
    }

    public func syncDocumentSize() {
        let scrollW = max(
            140,
            scrollView.contentSize.width > 20 ? scrollView.contentSize.width : bounds.width
        )
        let viewportH = max(
            0,
            scrollView.contentSize.height > 0 ? scrollView.contentSize.height : bounds.height
        )
        let noticeWidth = max(100, scrollW - 12)
        if abs(emptyNoticeLabel.preferredMaxLayoutWidth - noticeWidth) > 0.5 {
            emptyNoticeLabel.preferredMaxLayoutWidth = noticeWidth
        }
        if abs(docView.frame.width - scrollW) > 0.5 {
            docView.frame.size.width = scrollW
        }
        docView.layoutSubtreeIfNeeded()
        let contentH = ceil(rootStack.fittingSize.height) + 12
        let docH = max(viewportH, contentH)
        if abs(docView.frame.width - scrollW) > 0.5 || abs(docView.frame.height - docH) > 0.5 {
            docView.frame = NSRect(x: 0, y: 0, width: scrollW, height: docH)
            docView.layoutSubtreeIfNeeded()
        }
    }

    // MARK: - Private Helpers

    private func resolvedHeaderSymbol(for snapshot: FolderInsightsSnapshot) -> String {
        if snapshot.isArchive {
            return "doc.zipper"
        }
        if snapshot.isRemote {
            return "icloud"
        }
        return "folder.fill"
    }

    private func formattedItemCountSummary(_ snapshot: FolderInsightsSnapshot) -> String {
        if snapshot.totalItemCount == 0 {
            return GotooL10n.text("folderInsights.meta.empty", defaultValue: "0 items")
        }
        if snapshot.folderCount > 0 && snapshot.fileCount > 0 {
            return String(
                format: GotooL10n.text("folderInsights.meta.foldersAndFiles", defaultValue: "%lld folders · %lld files"),
                Int64(snapshot.folderCount),
                Int64(snapshot.fileCount)
            )
        }
        return String(
            format: GotooL10n.text("folderInsights.meta.itemCount", defaultValue: "%lld items"),
            Int64(snapshot.totalItemCount)
        )
    }

    private func updateTidyButtonTooltip() {
        let base = GotooL10n.text(
            "folderInsights.action.tidyFolderTooltip",
            defaultValue: "Organize loose files in this folder"
        )
        let shortcut = AppState.shared.binding(for: .tidyDownloads).displayString
        if shortcut.isEmpty {
            tidyFolderBtn.toolTip = base
        } else {
            tidyFolderBtn.toolTip = "\(base) (\(shortcut))"
        }
        tidyFolderBtn.setAccessibilityLabel(
            GotooL10n.text("folderInsights.action.tidyFolder", defaultValue: "Tidy Folder…")
        )
    }

    private func rebuildBreakdownRows(_ items: [FolderSpaceBreakdownItem]) {
        for view in breakdownRowViews {
            breakdownStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        breakdownRowViews.removeAll()

        let scale = DesignTokens.typography(for: typographyTier)
        for item in items {
            let row = FolderInsightBreakdownRow(item: item, scale: scale)
            row.translatesAutoresizingMaskIntoConstraints = false
            row.onSelect = { [weak self] urls in
                self?.onSelectURLs?(urls)
            }
            breakdownStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: breakdownStack.widthAnchor).isActive = true
            breakdownRowViews.append(row)
        }
    }

    private func rebuildSuggestionRows(_ items: [FolderCleanupSuggestion]) {
        for view in suggestionRowViews {
            suggestionsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        suggestionRowViews.removeAll()

        let scale = DesignTokens.typography(for: typographyTier)
        for item in items {
            let row = FolderInsightSuggestionRow(item: item, scale: scale)
            row.translatesAutoresizingMaskIntoConstraints = false
            row.onSelect = { [weak self] urls in
                self?.onSelectURLs?(urls)
            }
            suggestionsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: suggestionsStack.widthAnchor).isActive = true
            suggestionRowViews.append(row)
        }
    }

    @objc
    private func handleTidyFolderClicked() {
        guard let snapshot = currentSnapshot, snapshot.isLocalFolder else { return }
        onTidyFolder?(snapshot.folderURL, currentTidyOptions)
    }
}

// MARK: - Breakdown Row

@MainActor
private final class FolderInsightBreakdownRow: GotooFocusableView {
    let item: FolderSpaceBreakdownItem
    var onSelect: ((Set<URL>) -> Void)?

    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusMicro }

    private let iconView: GotooCenteredSymbolView
    private let titleLabel: NSTextField
    private let sizeLabel: NSTextField
    private var isHovered: Bool = false
    private var trackingAreaRef: NSTrackingArea?

    init(item: FolderSpaceBreakdownItem, scale: TypographyScale) {
        self.item = item
        self.iconView = GotooCenteredSymbolView(symbol: item.symbolName, pointSize: 11.5, weight: .medium)
        self.titleLabel = NSTextField.gotooOpticallyCenteredLabel(
            item.title,
            font: scale.metaFont,
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        self.sizeLabel = NSTextField.gotooOpticallyCenteredLabel(
            FileSizeFormatter.formatSystem(item.bytes),
            font: DesignTokens.fontMonoDigits(max(10.0, scale.microSize)),
            alignment: .right,
            lineBreakMode: .byTruncatingTail
        )
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        toolTip = String(
            format: GotooL10n.text(
                "folderInsights.breakdown.rowTooltip",
                defaultValue: "Select %@ (%lld items · %@)"
            ),
            item.title,
            Int64(item.itemCount),
            FileSizeFormatter.formatSystem(item.bytes)
        )
        setAccessibilityRole(.button)
        setAccessibilityLabel(toolTip)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        sizeLabel.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sizeLabel.setContentHuggingPriority(.required, for: .horizontal)
        sizeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(sizeLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.topAnchor.constraint(equalTo: topAnchor),
            iconView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            iconView.widthAnchor.constraint(equalToConstant: 16),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -6),
            titleLabel.topAnchor.constraint(equalTo: topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),

            sizeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            sizeLabel.topAnchor.constraint(equalTo: topAnchor),
            sizeLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])

        applyTheme()
    }

    func applyTypography(_ scale: TypographyScale) {
        titleLabel.font = scale.metaFont
        sizeLabel.font = DesignTokens.fontMonoDigits(max(10.0, scale.microSize))
        needsLayout = true
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        iconView.tintColor = theme.accent
        titleLabel.textColor = isHovered ? theme.inkPrimary : theme.inkSecondary
        sizeLabel.textColor = theme.inkTertiary
        needsDisplay = true
    }

    func triggerClickForTesting() {
        onSelect?(item.matchingURLs)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.pointingHand.set()
        applyTheme()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
        applyTheme()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onSelect?(item.matchingURLs)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 {
            onSelect?(item.matchingURLs)
            return
        }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        if isHovered {
            let hoverRect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: hoverRect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            theme.controlHover.setFill()
            path.fill()
        }

        // Subtle proportional bar along bottom edge
        let barInsetX: CGFloat = 6
        let barWidth = max(0, bounds.width - barInsetX * 2)
        if barWidth > 4 {
            let trackRect = NSRect(x: barInsetX, y: 2, width: barWidth, height: 2)
            let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: 1, yRadius: 1)
            theme.progressTrack.setFill()
            trackPath.fill()

            let fillWidth = max(2, barWidth * CGFloat(item.shareFraction))
            let fillRect = NSRect(x: barInsetX, y: 2, width: min(barWidth, fillWidth), height: 2)
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 1, yRadius: 1)
            theme.accent.withAlphaComponent(0.7).setFill()
            fillPath.fill()
        }

        drawKeyboardFocusRingIfNeeded()
    }
}

// MARK: - Suggestion Row

@MainActor
private final class FolderInsightSuggestionRow: GotooFocusableView {
    let item: FolderCleanupSuggestion
    var onSelect: ((Set<URL>) -> Void)?

    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusMicro }

    private let iconView: GotooCenteredSymbolView
    private let titleLabel: NSTextField
    private let detailLabel: NSTextField
    private var isHovered: Bool = false
    private var trackingAreaRef: NSTrackingArea?

    init(item: FolderCleanupSuggestion, scale: TypographyScale) {
        self.item = item
        self.iconView = GotooCenteredSymbolView(symbol: item.symbolName, pointSize: 11.5, weight: .medium)
        self.titleLabel = NSTextField.gotooOpticallyCenteredLabel(
            item.title,
            font: DesignTokens.fontMedium(max(10.5, scale.metaSize - 0.5)),
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        self.detailLabel = NSTextField.gotooOpticallyCenteredLabel(
            item.detail,
            font: scale.microFont,
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        toolTip = "\(item.title) — \(item.detail)"
        setAccessibilityRole(.button)
        setAccessibilityLabel(toolTip)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(detailLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),

            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            titleLabel.heightAnchor.constraint(equalToConstant: 16),

            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            detailLabel.heightAnchor.constraint(equalToConstant: 14),
        ])

        applyTheme()
    }

    func applyTypography(_ scale: TypographyScale) {
        titleLabel.font = DesignTokens.fontMedium(max(10.5, scale.metaSize - 0.5))
        detailLabel.font = scale.microFont
        needsLayout = true
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        if case .installedInstallers = item.kind {
            iconView.tintColor = theme.warning
        } else {
            iconView.tintColor = theme.accent
        }
        titleLabel.textColor = theme.inkPrimary
        detailLabel.textColor = theme.inkSecondary
        needsDisplay = true
    }

    func triggerClickForTesting() {
        onSelect?(item.matchingURLs)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        NSCursor.pointingHand.set()
        applyTheme()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
        applyTheme()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onSelect?(item.matchingURLs)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 {
            onSelect?(item.matchingURLs)
            return
        }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered {
            let theme = AppState.shared.resolvedTheme
            let hoverRect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: hoverRect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            theme.controlHover.setFill()
            path.fill()
        }
        drawKeyboardFocusRingIfNeeded()
    }
}
