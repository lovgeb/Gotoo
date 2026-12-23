import AppKit

/// Contextual single-row action strip displayed inside `FileBrowserView` when browsing `~/Downloads`.
/// Hosts a `GotooSegmentedPill` for direct None / Kind / Date grouping, a collapsible loose-file summary,
/// a one-click `Tidy Downloads…` trigger, and a session dismiss button.
@MainActor
public final class DownloadsTidyBarView: NSView, GotooThemeable, TextScaleResponsive {

    public static let barHeight: CGFloat = 34
    public static let quickGroupModes: [GroupByKey] = [.none, .kind, .dateAdded]

    public var onGroupBySelected: ((GroupByKey) -> Void)?
    public var onTidyRequested: (() -> Void)?
    public var onDismissRequested: (() -> Void)?

    private let backgroundView = BackgroundView(frame: .zero)
    private let bottomDivider = NSView(frame: .zero)
    private let groupPill = GotooSegmentedPill(frame: .zero)
    private let summaryLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11.5),
        alignment: .left,
        lineBreakMode: .byTruncatingTail
    )
    private let tidyButton = GotooPillButton(
        title: GotooL10n.text("downloadsTidyBar.tidyButton.title", defaultValue: "Tidy Downloads…"),
        symbol: "sparkles",
        style: .accent,
        tooltip: GotooL10n.text("downloadsTidyBar.tidyButton.tooltip", defaultValue: "Preview and organize loose files into kind folders")
    )
    private let dismissButton = GotooHoverButton(title: "", target: nil, action: nil)

    public private(set) var currentGroupBy: GroupByKey = .none
    public private(set) var looseFileCount: Int = 0
    public private(set) var skippedProtectedCount: Int = 0
    public private(set) var typographyTier: TypographyTier = .standard

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        backgroundView.cornerRadius = DesignTokens.radiusNone
        backgroundView.borderWidth = 0
        addSubview(backgroundView)

        bottomDivider.wantsLayer = true
        addSubview(bottomDivider)

        groupPill.onSelect = { [weak self] idx in
            guard let self, Self.quickGroupModes.indices.contains(idx) else { return }
            let selected = Self.quickGroupModes[idx]
            self.currentGroupBy = selected
            self.onGroupBySelected?(selected)
        }
        groupPill.setAccessibilityLabel(
            GotooL10n.text("downloadsTidyBar.groupPill.accessibility", defaultValue: "Group Downloads by")
        )
        addSubview(groupPill)

        summaryLabel.setAccessibilityLabel(
            GotooL10n.text("downloadsTidyBar.summary.accessibility", defaultValue: "Downloads tidy summary")
        )
        addSubview(summaryLabel)

        tidyButton.font = DesignTokens.fontMedium(11.5)
        tidyButton.symbolPointSize = 11
        tidyButton.cornerRadius = DesignTokens.radiusControl
        tidyButton.visualHeight = 24
        tidyButton.horizontalPadding = 10
        tidyButton.verticalPadding = 2
        tidyButton.target = self
        tidyButton.action = #selector(handleTidyClicked)
        tidyButton.setAccessibilityLabel(
            GotooL10n.text("downloadsTidyBar.tidyButton.accessibility", defaultValue: "Tidy Downloads")
        )
        addSubview(tidyButton)

        dismissButton.isBordered = false
        dismissButton.title = ""
        let dismissLabel = GotooL10n.text(
            "downloadsTidyBar.dismissButton.accessibility",
            defaultValue: "Hide Downloads bar for this session"
        )
        if let closeImage = GotooSymbolMetrics.configuredImage(
            "xmark",
            pointSize: 10.5,
            weight: .medium,
            accessibilityDescription: dismissLabel
        ) {
            closeImage.isTemplate = true
            dismissButton.image = closeImage
        }
        dismissButton.toolTip = GotooL10n.text(
            "downloadsTidyBar.dismissButton.tooltip",
            defaultValue: "Hide Downloads bar for this session"
        )
        dismissButton.setAccessibilityLabel(dismissLabel)
        dismissButton.target = self
        dismissButton.action = #selector(handleDismissClicked)
        addSubview(dismissButton)

        rebuildShortcutLabels()
        updateSummaryText()
        applyTheme()
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        summaryLabel.font = scale.chromeTabRegularFont
        tidyButton.font = scale.chromeTabMediumFont
        groupPill.applyTextScale()
        needsLayout = true
    }

    public func applyTextScale() {
        let scale = DesignTokens.typography(for: typographyTier)
        summaryLabel.font = scale.chromeTabRegularFont
        tidyButton.font = scale.chromeTabMediumFont
        groupPill.applyTextScale()
        needsLayout = true
    }

    public func update(groupBy: GroupByKey, looseFileCount: Int, skippedProtectedCount: Int) {
        self.currentGroupBy = groupBy
        self.looseFileCount = max(0, looseFileCount)
        self.skippedProtectedCount = max(0, skippedProtectedCount)

        if let idx = Self.quickGroupModes.firstIndex(of: groupBy) {
            groupPill.selectedIndex = idx
        } else {
            groupPill.selectedIndex = -1
        }

        rebuildShortcutLabels()
        updateSummaryText()
        needsLayout = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        backgroundView.backgroundColor = theme.toolbarBackground
        bottomDivider.layer?.backgroundColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).cgColor
        summaryLabel.textColor = theme.inkSecondary
        dismissButton.contentTintColor = theme.inkSecondary
        groupPill.applyTheme()
        tidyButton.applyTheme()
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let padX: CGFloat = 12
        let theme = AppState.shared.resolvedTheme
        let dividerH = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline

        backgroundView.frame = bounds
        bottomDivider.frame = NSRect(x: 0, y: 0, width: bounds.width, height: dividerH)

        // Left: direct None / Kind / Date segmented pill
        let pillSize = groupPill.intrinsicContentSize
        let pillH = min(max(24, pillSize.height), max(24, h - 6))
        let pillW = max(136, min(pillSize.width, 224))
        groupPill.frame = NSRect(x: padX, y: floor((h - pillH) / 2), width: pillW, height: pillH)

        // Right: session dismiss button
        let dismissSide = DesignTokens.minPointerTarget
        let dismissX = max(padX, bounds.width - padX - dismissSide)
        dismissButton.frame = NSRect(
            x: dismissX,
            y: floor((h - dismissSide) / 2),
            width: dismissSide,
            height: dismissSide
        )

        // Right-of-center: Tidy Downloads button (falls back to icon-only only when ultra-narrow)
        tidyButton.compactIconOnly = false
        let fullTidyW = max(92, ceil(tidyButton.intrinsicContentSize.width))
        let spacing: CGFloat = 8
        let availableAfterPill = dismissButton.frame.minX - spacing - groupPill.frame.maxX - spacing
        let useIconOnlyTidy = availableAfterPill < fullTidyW
        tidyButton.compactIconOnly = useIconOnlyTidy
        let tidyW = useIconOnlyTidy ? DesignTokens.minPointerTarget : fullTidyW
        let tidyH: CGFloat = 26
        let tidyX = max(groupPill.frame.maxX + spacing, dismissButton.frame.minX - spacing - tidyW)
        tidyButton.frame = NSRect(x: tidyX, y: floor((h - tidyH) / 2), width: tidyW, height: tidyH)

        // Middle: loose-file summary collapses cleanly before truncating controls
        let summaryX = groupPill.frame.maxX + 10
        let summaryMaxX = tidyButton.frame.minX - 10
        let summaryW = summaryMaxX - summaryX
        if summaryW >= 80 && !summaryLabel.stringValue.isEmpty {
            summaryLabel.isHidden = false
            summaryLabel.frame = NSRect(x: summaryX, y: 0, width: summaryW, height: h)
        } else {
            summaryLabel.isHidden = true
            summaryLabel.frame = .zero
        }
    }

    // MARK: - Helpers

    private func rebuildShortcutLabels() {
        let noneShortcut = AppState.shared.binding(for: .groupByNone).displayString
        let kindShortcut = AppState.shared.binding(for: .groupByKind).displayString
        let dateShortcut = AppState.shared.binding(for: .groupByDateAdded).displayString
        let tidyShortcut = AppState.shared.binding(for: .tidyDownloads).displayString

        let noneTitle = GotooL10n.text("downloadsTidyBar.group.none", defaultValue: "None")
        let kindTitle = GotooL10n.text("downloadsTidyBar.group.kind", defaultValue: "Kind")
        let dateTitle = GotooL10n.text("downloadsTidyBar.group.date", defaultValue: "Date")

        let noneTip = Self.formatTooltip(
            GotooL10n.text("downloadsTidyBar.group.none.tooltip", defaultValue: "Do not group files"),
            shortcut: noneShortcut
        )
        let kindTip = Self.formatTooltip(
            GotooL10n.text("downloadsTidyBar.group.kind.tooltip", defaultValue: "Group Downloads by kind"),
            shortcut: kindShortcut
        )
        let dateTip = Self.formatTooltip(
            GotooL10n.text("downloadsTidyBar.group.date.tooltip", defaultValue: "Group Downloads by date added"),
            shortcut: dateShortcut
        )

        groupPill.configure(items: [
            GotooSegmentedPill.Item(title: noneTitle, tooltip: noneTip),
            GotooSegmentedPill.Item(title: kindTitle, tooltip: kindTip),
            GotooSegmentedPill.Item(title: dateTitle, tooltip: dateTip),
        ])
        if let idx = Self.quickGroupModes.firstIndex(of: currentGroupBy) {
            groupPill.selectedIndex = idx
        } else {
            groupPill.selectedIndex = -1
        }

        tidyButton.toolTip = Self.formatTooltip(
            GotooL10n.text("downloadsTidyBar.tidyButton.tooltip", defaultValue: "Preview and organize loose files into kind folders"),
            shortcut: tidyShortcut
        )
    }

    private func updateSummaryText() {
        let text: String
        if looseFileCount == 0 {
            if skippedProtectedCount > 0 {
                text = String(
                    format: GotooL10n.text(
                        "downloadsTidyBar.summary.onlyProtected",
                        defaultValue: "%d recent or active files protected"
                    ),
                    skippedProtectedCount
                )
            } else {
                text = GotooL10n.text("downloadsTidyBar.summary.clean", defaultValue: "Downloads is tidy")
            }
        } else if skippedProtectedCount > 0 {
            text = String(
                format: GotooL10n.text(
                    "downloadsTidyBar.summary.looseWithProtected",
                    defaultValue: "%d loose files · %d recent/active skipped"
                ),
                looseFileCount,
                skippedProtectedCount
            )
        } else if looseFileCount == 1 {
            text = GotooL10n.text("downloadsTidyBar.summary.oneLoose", defaultValue: "1 loose file ready to tidy")
        } else {
            text = String(
                format: GotooL10n.text(
                    "downloadsTidyBar.summary.manyLoose",
                    defaultValue: "%d loose files ready to tidy"
                ),
                looseFileCount
            )
        }
        summaryLabel.stringValue = text
    }

    private static func formatTooltip(_ base: String, shortcut: String) -> String {
        let trimmed = shortcut.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return "\(base)  \(trimmed)"
    }

    @objc private func handleTidyClicked() {
        onTidyRequested?()
    }

    @objc private func handleDismissClicked() {
        onDismissRequested?()
    }

    // MARK: - Testing Hooks

    internal var groupPillForTesting: GotooSegmentedPill { groupPill }
    internal var summaryLabelForTesting: NSTextField { summaryLabel }
    internal var tidyButtonForTesting: GotooPillButton { tidyButton }
    internal var dismissButtonForTesting: GotooHoverButton { dismissButton }
    internal var bottomDividerHeightForTesting: CGFloat { bottomDivider.frame.height }
}
