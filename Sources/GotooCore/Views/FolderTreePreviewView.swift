import AppKit

/// Interactive native AppKit folder preview card hosted inside `PreviewPanelView.quickLookContainer`.
/// Displays a clickable parent breadcrumb strip, a scrollable two-level subfolder tree with per-folder
/// item counts, and a trailing loose-file summary row.
@MainActor
public final class FolderTreePreviewView: NSView, TextScaleResponsive {
    private struct BreadcrumbLayoutSignature: Equatable {
        let breadcrumbs: [FolderBreadcrumbSegment]
        let typographyScale: TypographyScale
        let textScale: CGFloat
        let availWidth: CGFloat
        let barHeight: CGFloat
    }

    public var onSelectURL: ((URL) -> Void)?

    private let cardView = BackgroundView(frame: .zero)
    private let breadcrumbBar = NSView(frame: .zero)
    private var breadcrumbBarHeightConstraint: NSLayoutConstraint?
    private let breadcrumbDivider = HairlineView(frame: .zero)
    private let treeScroll = GotooScrollView(frame: .zero)
    private let treeDocView = FlippedView(frame: .zero)
    private let treeBottomFade = BottomFadeScrimView(frame: .zero)

    private var currentSnapshot: FolderPreviewTreeSnapshot?
    private var activeBreadcrumbs: [FolderBreadcrumbSegment] = []
    private var lastBreadcrumbLayoutSignature: BreadcrumbLayoutSignature?
    private var isLoading: Bool = false
    private var typographyScale: TypographyScale = DesignTokens.typography(for: .standard)

    private var breadcrumbItemViews: [FolderBreadcrumbSegmentView] = []
    private var breadcrumbChevronViews: [GotooCenteredSymbolView] = []
    private var treeRowViews: [FolderTreeRowView] = []
    private var summaryRowView: FolderTreeSummaryRowView?
    private var loadingLabel: NSTextField?

    // MARK: - Testing Hooks

    internal var displayedBreadcrumbTitlesForTesting: [String] {
        breadcrumbItemViews.filter { !$0.isHidden }.map(\.titleText)
    }

    internal var displayedTreeRowNamesForTesting: [String] {
        treeRowViews.map(\.folderName)
    }

    internal var displayedTreeRowCountsForTesting: [String] {
        treeRowViews.map(\.countText)
    }

    internal var displayedLooseFileSummaryForTesting: String? {
        summaryRowView?.summaryText
    }

    internal var breadcrumbFramesForTesting: [NSRect] {
        breadcrumbItemViews.filter { !$0.isHidden }.map(\.frame)
    }

    internal var treeRowFramesForTesting: [NSRect] {
        treeRowViews.map(\.frame)
    }

    internal var cardBorderWidthForTesting: CGFloat {
        cardView.borderWidth
    }

    internal var firstTreeRowViewForTesting: NSView? {
        treeRowViews.first
    }

    internal var breadcrumbBarWidthForTesting: CGFloat {
        breadcrumbBar.bounds.width
    }

    internal var breadcrumbBarHeightForTesting: CGFloat {
        breadcrumbBarHeightConstraint?.constant ?? breadcrumbBar.bounds.height
    }

    internal var treeDocumentWidthForTesting: CGFloat {
        treeDocView.bounds.width
    }

    internal var breadcrumbViewsForTesting: [GotooFocusableView] {
        breadcrumbItemViews.filter { !$0.isHidden }
    }

    internal var treeRowViewsForTesting: [GotooFocusableView] {
        treeRowViews
    }

    internal var summaryRowFrameForTesting: NSRect? {
        summaryRowView?.frame
    }

    internal func triggerBreadcrumbClickForTesting(at index: Int) {
        let visible = breadcrumbItemViews.filter { !$0.isHidden }
        guard index >= 0 && index < visible.count else { return }
        visible[index].triggerClickForTesting()
    }

    internal func triggerTreeRowClickForTesting(at index: Int) {
        guard index >= 0 && index < treeRowViews.count else { return }
        treeRowViews[index].triggerClickForTesting()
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

        cardView.cornerRadius = DesignTokens.radiusPanel
        cardView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(cardView)

        breadcrumbBar.clipsToBounds = true
        breadcrumbBar.translatesAutoresizingMaskIntoConstraints = false

        breadcrumbDivider.translatesAutoresizingMaskIntoConstraints = false

        treeScroll.documentView = treeDocView
        treeScroll.hasVerticalScroller = true
        treeScroll.hasHorizontalScroller = false
        treeScroll.drawsBackground = false
        treeScroll.borderType = .noBorder
        treeScroll.automaticallyAdjustsContentInsets = false
        treeScroll.contentInsets = NSEdgeInsets(top: 2, left: 0, bottom: 10, right: 0)
        treeScroll.translatesAutoresizingMaskIntoConstraints = false

        treeBottomFade.isHidden = true
        treeBottomFade.translatesAutoresizingMaskIntoConstraints = false
        treeBottomFade.attach(to: treeScroll) { [weak self] in
            guard let self, !self.isHidden else { return nil }
            return self.treeDocView.frame.height
        }

        cardView.addSubview(breadcrumbBar)
        cardView.addSubview(breadcrumbDivider)
        cardView.addSubview(treeScroll)
        cardView.addSubview(treeBottomFade)

        let barHeightConstraint = breadcrumbBar.heightAnchor.constraint(
            equalToConstant: max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(24))
        )
        breadcrumbBarHeightConstraint = barHeightConstraint

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: topAnchor),
            cardView.leadingAnchor.constraint(equalTo: leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor),
            cardView.bottomAnchor.constraint(equalTo: bottomAnchor),

            breadcrumbBar.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 4),
            breadcrumbBar.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 6),
            breadcrumbBar.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -6),
            barHeightConstraint,

            breadcrumbDivider.topAnchor.constraint(equalTo: breadcrumbBar.bottomAnchor, constant: 3),
            breadcrumbDivider.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 8),
            breadcrumbDivider.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -8),
            breadcrumbDivider.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),

            treeScroll.topAnchor.constraint(equalTo: breadcrumbDivider.bottomAnchor, constant: 2),
            treeScroll.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 4),
            treeScroll.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -4),
            treeScroll.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -4),

            treeBottomFade.leadingAnchor.constraint(equalTo: treeScroll.leadingAnchor),
            treeBottomFade.trailingAnchor.constraint(equalTo: treeScroll.trailingAnchor),
            treeBottomFade.bottomAnchor.constraint(equalTo: treeScroll.bottomAnchor),
            treeBottomFade.heightAnchor.constraint(equalToConstant: 18),
        ])

        applyTheme()
    }

    // MARK: - Public API

    public func showLoading(for url: URL) {
        currentSnapshot = nil
        isLoading = true
        activeBreadcrumbs = FolderPreviewTreeService.buildBreadcrumbs(for: url)
        rebuildTreeContent()
        layoutBreadcrumbs()
        layoutTreeRows()
        applyTheme()
    }

    public func display(snapshot: FolderPreviewTreeSnapshot) {
        currentSnapshot = snapshot
        isLoading = false
        activeBreadcrumbs = snapshot.breadcrumbs
        rebuildTreeContent()
        layoutBreadcrumbs()
        layoutTreeRows()
        applyTheme()
    }

    public func clear() {
        currentSnapshot = nil
        isLoading = false
        activeBreadcrumbs = []
        clearBreadcrumbViews()
        clearTreeViews()
        treeBottomFade.isHidden = true
    }

    public func applyTextScale() {
        applyTypography(typographyScale)
    }

    public func applyTypography(_ scale: TypographyScale) {
        typographyScale = scale
        breadcrumbBarHeightConstraint?.constant = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(24))
        for item in breadcrumbItemViews {
            item.applyTypography(scale)
        }
        for row in treeRowViews {
            row.applyTypography(scale)
        }
        summaryRowView?.applyTypography(scale)
        loadingLabel?.font = scale.microFont
        needsLayout = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        cardView.backgroundColor = theme.surfaceBackground
        if theme.isIncreasedContrast {
            cardView.borderWidth = DesignTokens.strokeRegular
            cardView.borderColor = theme.strokeStrong
        } else {
            cardView.borderWidth = DesignTokens.strokeHairline
            cardView.borderColor = theme.hairline
        }
        breadcrumbDivider.lineColor = theme.hairline.scalingAlpha(by: 0.75)
        treeScroll.applyThemeToScrollers()
        treeBottomFade.baseColor = theme.surfaceBackground

        for item in breadcrumbItemViews {
            item.applyTheme()
        }
        for chevron in breadcrumbChevronViews {
            chevron.tintColor = theme.inkTertiary
        }
        for row in treeRowViews {
            row.applyTheme()
        }
        summaryRowView?.applyTheme()
        loadingLabel?.textColor = theme.inkTertiary
        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        layoutBreadcrumbs()
        layoutTreeRows()
    }

    // MARK: - Breadcrumbs Layout (Zero Horizontal Overflow)

    private func clearBreadcrumbViews() {
        for v in breadcrumbItemViews { v.removeFromSuperview() }
        for v in breadcrumbChevronViews { v.removeFromSuperview() }
        breadcrumbItemViews.removeAll(keepingCapacity: true)
        breadcrumbChevronViews.removeAll(keepingCapacity: true)
        lastBreadcrumbLayoutSignature = nil
    }

    private static func collapsedBreadcrumbAccessibilityLabel(for targetURL: URL) -> String {
        let folderName = targetURL.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !folderName.isEmpty && folderName != "/" {
            let fmt = GotooL10n.text(
                "preview.folderTree.collapsedAncestorNamed",
                defaultValue: "Parent folder: %@"
            )
            return String(format: fmt, folderName)
        }
        return GotooL10n.text(
            "preview.folderTree.collapsedAncestor",
            defaultValue: "Parent folder"
        )
    }

    private func layoutBreadcrumbs() {
        guard !activeBreadcrumbs.isEmpty else {
            clearBreadcrumbViews()
            return
        }

        let fallbackW = cardView.bounds.width > 12 ? cardView.bounds.width - 12 : bounds.width - 12
        let availW = max(0, breadcrumbBar.bounds.width > 12 ? breadcrumbBar.bounds.width : fallbackW)
        let scaledBarH = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(24))
        let barH = breadcrumbBar.bounds.height > 0 ? breadcrumbBar.bounds.height : scaledBarH
        guard availW > 12 else {
            clearBreadcrumbViews()
            return
        }

        let signature = BreadcrumbLayoutSignature(
            breadcrumbs: activeBreadcrumbs,
            typographyScale: typographyScale,
            textScale: DesignTokens.activeTextScale,
            availWidth: (availW * 2).rounded() / 2,
            barHeight: (barH * 2).rounded() / 2
        )
        if signature == lastBreadcrumbLayoutSignature && !breadcrumbItemViews.isEmpty {
            return
        }

        clearBreadcrumbViews()
        lastBreadcrumbLayoutSignature = signature

        let theme = AppState.shared.resolvedTheme
        let minTarget = DesignTokens.minPointerTarget
        let chevronW: CGFloat = 10
        let gap: CGFloat = 2
        let sepW = chevronW + gap * 2
        let font = typographyScale.microFont

        func idealWidth(for title: String) -> CGFloat {
            let textW = ceil((title as NSString).size(withAttributes: [.font: font]).width)
            return max(minTarget, textW + 10)
        }

        struct DisplaySegment {
            let title: String
            let accessibilityLabel: String
            let url: URL
            let isCurrent: Bool
            let isCollapsed: Bool
        }

        // Determine visible segments, collapsing middle ancestors into an ellipsis if needed.
        var displaySegments: [DisplaySegment] = activeBreadcrumbs.map {
            DisplaySegment(
                title: $0.title,
                accessibilityLabel: $0.title,
                url: $0.url,
                isCurrent: $0.isCurrent,
                isCollapsed: false
            )
        }

        func totalWidth(for segs: [DisplaySegment]) -> CGFloat {
            guard !segs.isEmpty else { return 0 }
            let segSum = segs.reduce(CGFloat(0)) { $0 + idealWidth(for: $1.title) }
            let sepSum = CGFloat(max(0, segs.count - 1)) * sepW
            return segSum + sepSum
        }

        func minimumRequiredWidth(for count: Int) -> CGFloat {
            guard count > 0 else { return 0 }
            return CGFloat(count) * minTarget + CGFloat(max(0, count - 1)) * sepW
        }

        if totalWidth(for: displaySegments) > availW && displaySegments.count > 2 {
            let tail = Array(displaySegments.suffix(2))
            let collapsedTarget = displaySegments[displaySegments.count - 3].url
            let ellipsisSeg = DisplaySegment(
                title: "…",
                accessibilityLabel: Self.collapsedBreadcrumbAccessibilityLabel(for: collapsedTarget),
                url: collapsedTarget,
                isCurrent: false,
                isCollapsed: true
            )
            displaySegments = [ellipsisSeg] + tail
        }

        // Drop intermediate segments when availW cannot fit all segments at 24pt minimum plus chevrons.
        while displaySegments.count > 1 && minimumRequiredWidth(for: displaySegments.count) > availW {
            if displaySegments.count > 2 {
                let dropped = displaySegments.remove(at: displaySegments.count - 2)
                if displaySegments[0].isCollapsed {
                    displaySegments[0] = DisplaySegment(
                        title: "…",
                        accessibilityLabel: Self.collapsedBreadcrumbAccessibilityLabel(for: dropped.url),
                        url: dropped.url,
                        isCurrent: false,
                        isCollapsed: true
                    )
                }
            } else {
                displaySegments.removeFirst()
            }
        }

        // Allocate bounded widths guaranteeing >= 24pt per segment (when availW >= 24pt) and zero overflow.
        let sepCount = max(0, displaySegments.count - 1)
        let sepTotalW = CGFloat(sepCount) * sepW
        let contentBudget = max(0, availW - sepTotalW)
        let ideals = displaySegments.map { idealWidth(for: $0.title) }
        let sumIdeals = ideals.reduce(0, +)

        var widths: [CGFloat] = ideals
        if displaySegments.count == 1 {
            widths[0] = min(ideals[0], contentBudget)
        } else if sumIdeals > contentBudget && sumIdeals > 0 {
            var remainingBudget = contentBudget
            var flexibleIndices: [Int] = []
            for (idx, seg) in displaySegments.enumerated() {
                if seg.isCollapsed {
                    widths[idx] = minTarget
                    remainingBudget = max(0, remainingBudget - minTarget)
                } else {
                    flexibleIndices.append(idx)
                }
            }
            let flexCount = flexibleIndices.count
            if flexCount > 0 {
                let minFlexBudget = CGFloat(flexCount) * minTarget
                let extraBudget = max(0, remainingBudget - minFlexBudget)
                let flexExcessIdeals = flexibleIndices.map { max(0, ideals[$0] - minTarget) }
                let flexExcessSum = flexExcessIdeals.reduce(0, +)
                var allocatedExtra: CGFloat = 0
                for (pos, idx) in flexibleIndices.enumerated() {
                    let extraShare: CGFloat
                    if flexExcessSum > 0 {
                        extraShare = floor(extraBudget * (flexExcessIdeals[pos] / flexExcessSum))
                    } else {
                        extraShare = floor(extraBudget / CGFloat(flexCount))
                    }
                    widths[idx] = minTarget + extraShare
                    allocatedExtra += extraShare
                }
                let leftover = max(0, floor(extraBudget - allocatedExtra))
                if leftover > 0, let lastIdx = flexibleIndices.last {
                    widths[lastIdx] += leftover
                }
            }
        }

        var cursorX: CGFloat = 0
        for (idx, seg) in displaySegments.enumerated() {
            if idx > 0 {
                cursorX += gap
                let chevron = GotooCenteredSymbolView(
                    symbol: "chevron.right",
                    pointSize: 8.5,
                    weight: .semibold,
                    tintColor: theme.inkTertiary
                )
                chevron.frame = NSRect(x: cursorX, y: 0, width: chevronW, height: barH)
                breadcrumbBar.addSubview(chevron)
                breadcrumbChevronViews.append(chevron)
                cursorX += chevronW + gap
            }

            let segW = min(widths[idx], max(0, availW - cursorX))
            guard segW > 0 else { break }

            let btn = FolderBreadcrumbSegmentView(
                title: seg.title,
                accessibilityLabel: seg.accessibilityLabel,
                url: seg.url,
                isCurrent: seg.isCurrent,
                scale: typographyScale
            )
            btn.onClick = { [weak self] targetURL in
                self?.onSelectURL?(targetURL)
            }
            btn.frame = NSRect(x: cursorX, y: 0, width: segW, height: barH)
            breadcrumbBar.addSubview(btn)
            breadcrumbItemViews.append(btn)
            cursorX += segW
        }
    }

    // MARK: - Two-Level Subfolder Tree Content

    private func clearTreeViews() {
        for v in treeRowViews { v.removeFromSuperview() }
        treeRowViews.removeAll(keepingCapacity: true)
        summaryRowView?.removeFromSuperview()
        summaryRowView = nil
        loadingLabel?.removeFromSuperview()
        loadingLabel = nil
    }

    private func rebuildTreeContent() {
        clearTreeViews()

        if isLoading {
            let label = NSTextField.gotooOpticallyCenteredLabel(
                GotooL10n.text("preview.folderTree.loading", defaultValue: "Loading folder contents…"),
                font: typographyScale.microFont,
                textColor: AppState.shared.resolvedTheme.inkTertiary,
                alignment: .left,
                lineBreakMode: .byTruncatingTail
            )
            treeDocView.addSubview(label)
            loadingLabel = label
            return
        }

        guard let snapshot = currentSnapshot else { return }

        for l1 in snapshot.subfolders {
            let row1 = FolderTreeRowView(node: l1, scale: typographyScale)
            row1.onSelect = { [weak self] url in
                self?.onSelectURL?(url)
            }
            treeDocView.addSubview(row1)
            treeRowViews.append(row1)

            for l2 in l1.children {
                let row2 = FolderTreeRowView(node: l2, scale: typographyScale)
                row2.onSelect = { [weak self] url in
                    self?.onSelectURL?(url)
                }
                treeDocView.addSubview(row2)
                treeRowViews.append(row2)
            }
        }

        let summaryText = Self.formatSummary(for: snapshot)
        let isEmpty = snapshot.subfolders.isEmpty && snapshot.looseFileCount == 0
        let summary = FolderTreeSummaryRowView(text: summaryText, isEmptyFolder: isEmpty, scale: typographyScale)
        treeDocView.addSubview(summary)
        summaryRowView = summary
    }

    private func layoutTreeRows() {
        let fallbackW = max(120, cardView.bounds.width - 8)
        let scrollW = max(120, treeScroll.contentSize.width > 20 ? treeScroll.contentSize.width : fallbackW)
        let rowH: CGFloat = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(DesignTokens.minPointerTarget))
        let summaryH: CGFloat = DesignTokens.scaledDimension(22)
        let rowSpacing: CGFloat = 1

        var y: CGFloat = 2
        if let loadingLabel {
            loadingLabel.frame = NSRect(x: 8, y: y, width: max(40, scrollW - 16), height: summaryH)
            y += summaryH + 4
        } else {
            for row in treeRowViews {
                row.frame = NSRect(x: 2, y: y, width: max(40, scrollW - 4), height: rowH)
                row.layoutSubtreeIfNeeded()
                y += rowH + rowSpacing
            }
            if let summaryRowView {
                if !treeRowViews.isEmpty {
                    y += 2
                }
                summaryRowView.frame = NSRect(x: 2, y: y, width: max(40, scrollW - 4), height: summaryH)
                summaryRowView.layoutSubtreeIfNeeded()
                y += summaryH + 4
            }
        }

        let docH = max(treeScroll.contentSize.height, y)
        treeDocView.frame = NSRect(x: 0, y: 0, width: scrollW, height: docH)
        treeBottomFade.refreshVisibility()
    }

    private static func formatSummary(for snapshot: FolderPreviewTreeSnapshot) -> String {
        let extraFolders = max(0, snapshot.totalSubfolderCount - snapshot.subfolders.count)
        let filePart: String
        if snapshot.subfolders.isEmpty && snapshot.looseFileCount == 0 {
            return GotooL10n.text("preview.folderTree.empty", defaultValue: "Empty folder")
        } else if snapshot.looseFileCount == 0 {
            filePart = GotooL10n.text("preview.folderTree.noLooseFiles", defaultValue: "No loose files")
        } else if snapshot.looseFileCountTruncated {
            let fmt = GotooL10n.text("preview.folderTree.looseFilesTruncated", defaultValue: "%lld+ files")
            filePart = String(format: fmt, Int64(snapshot.looseFileCount))
        } else if snapshot.looseFileCount == 1 {
            filePart = GotooL10n.text("preview.folderTree.oneFile", defaultValue: "1 file")
        } else {
            let fmt = GotooL10n.text("preview.folderTree.filesCount", defaultValue: "%lld files")
            filePart = String(format: fmt, Int64(snapshot.looseFileCount))
        }

        if extraFolders > 0 {
            let moreFmt = GotooL10n.text("preview.folderTree.moreFolders", defaultValue: "+%lld more folders")
            let morePart = String(format: moreFmt, Int64(extraFolders))
            return "\(morePart) · \(filePart)"
        }
        return filePart
    }
}

// MARK: - Breadcrumb Segment View

@MainActor
private final class FolderBreadcrumbSegmentView: GotooFocusableView {
    let titleText: String
    let targetURL: URL
    let isCurrent: Bool
    var onClick: ((URL) -> Void)?

    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusMicro }

    private let label: NSTextField
    private var isHovered: Bool = false
    private var trackingAreaRef: NSTrackingArea?

    init(title: String, accessibilityLabel: String? = nil, url: URL, isCurrent: Bool, scale: TypographyScale) {
        self.titleText = title
        self.targetURL = url
        self.isCurrent = isCurrent
        self.label = NSTextField.gotooOpticallyCenteredLabel(
            title,
            font: isCurrent ? DesignTokens.fontMedium(scale.microSize) : scale.microFont,
            alignment: .left,
            lineBreakMode: .byTruncatingMiddle
        )
        super.init(frame: .zero)
        wantsLayer = true
        toolTip = url.path
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(accessibilityLabel ?? title)
        addSubview(label)
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func triggerClickForTesting() {
        onClick?(targetURL)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onClick?(targetURL)
        return true
    }

    func applyTypography(_ scale: TypographyScale) {
        label.font = isCurrent ? DesignTokens.fontMedium(scale.microSize) : scale.microFont
        needsLayout = true
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        label.textColor = isCurrent ? theme.inkPrimary : (isHovered ? theme.inkPrimary : theme.inkSecondary)
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let padX: CGFloat = 4
        label.frame = NSRect(x: padX, y: 0, width: max(4, bounds.width - padX * 2), height: bounds.height)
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
            onClick?(targetURL)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered {
            let theme = AppState.shared.resolvedTheme
            let rect = bounds.insetBy(dx: 0.5, dy: 2)
            let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            theme.controlHover.setFill()
            path.fill()
        }
        drawKeyboardFocusRingIfNeeded()
    }
}

// MARK: - Subfolder Tree Row View

@MainActor
private final class FolderTreeRowView: GotooFocusableView {
    let node: FolderTreeNode
    var folderName: String { node.name }
    var countText: String { countLabel.stringValue }
    var onSelect: ((URL) -> Void)?

    override var focusRingCornerRadius: CGFloat { DesignTokens.radiusMicro }

    private let iconView: GotooCenteredSymbolView
    private let nameLabel: NSTextField
    private let countLabel: NSTextField
    private var isHovered: Bool = false
    private var trackingAreaRef: NSTrackingArea?

    init(node: FolderTreeNode, scale: TypographyScale) {
        self.node = node
        let isRootChild = node.depth == 0
        self.iconView = GotooCenteredSymbolView(
            symbol: isRootChild ? "folder.fill" : "folder",
            pointSize: isRootChild ? 12.0 : 10.5,
            weight: .regular
        )
        self.nameLabel = NSTextField.gotooOpticallyCenteredLabel(
            node.name,
            font: isRootChild ? scale.metaFont : scale.microFont,
            alignment: .left,
            lineBreakMode: .byTruncatingMiddle
        )
        let countStr = node.itemCountTruncated ? "\(node.itemCount)+" : "\(node.itemCount)"
        self.countLabel = NSTextField.gotooOpticallyCenteredLabel(
            countStr,
            font: scale.microMonoFont,
            alignment: .right,
            lineBreakMode: .byClipping
        )
        super.init(frame: .zero)
        wantsLayer = true
        toolTip = node.url.path
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(node.name), \(countStr)")
        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(countLabel)
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func triggerClickForTesting() {
        onSelect?(node.url)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onSelect?(node.url)
        return true
    }

    func applyTypography(_ scale: TypographyScale) {
        nameLabel.font = node.depth == 0 ? scale.metaFont : scale.microFont
        countLabel.font = scale.microMonoFont
        needsLayout = true
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        iconView.tintColor = node.depth == 0 ? theme.accent : theme.inkSecondary
        nameLabel.textColor = node.depth == 0 ? theme.inkPrimary : theme.inkSecondary
        countLabel.textColor = theme.inkTertiary
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let indent: CGFloat = node.depth == 0 ? 6 : 20
        let iconW: CGFloat = 15
        let trailingPad: CGFloat = 6
        let countFont = countLabel.font ?? DesignTokens.fontMonoDigits(10, weight: .medium)
        let rawCountW = ceil((countLabel.stringValue as NSString).size(withAttributes: [.font: countFont]).width) + 4
        let countW = min(max(18, rawCountW), max(18, bounds.width * 0.28))

        iconView.frame = NSRect(x: indent, y: 0, width: iconW, height: h)
        let countX = max(indent + iconW + 6, bounds.width - trailingPad - countW)
        countLabel.frame = NSRect(x: countX, y: 0, width: max(0, bounds.width - trailingPad - countX), height: h)
        let nameX = indent + iconW + 5
        let nameW = max(12, countX - nameX - 4)
        nameLabel.frame = NSRect(x: nameX, y: 0, width: nameW, height: h)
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
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        NSCursor.arrow.set()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) {
            onSelect?(node.url)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovered {
            let theme = AppState.shared.resolvedTheme
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 0.5), xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            theme.rowHover.setFill()
            path.fill()
        }
        drawKeyboardFocusRingIfNeeded()
    }
}

// MARK: - Loose File Summary Row View

@MainActor
private final class FolderTreeSummaryRowView: NSView {
    let summaryText: String
    private let iconView: GotooCenteredSymbolView
    private let label: NSTextField

    init(text: String, isEmptyFolder: Bool, scale: TypographyScale) {
        self.summaryText = text
        self.iconView = GotooCenteredSymbolView(
            symbol: isEmptyFolder ? "folder" : "doc",
            pointSize: 10.5,
            weight: .regular
        )
        self.label = NSTextField.gotooOpticallyCenteredLabel(
            text,
            font: scale.microFont,
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(iconView)
        addSubview(label)
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyTypography(_ scale: TypographyScale) {
        label.font = scale.microFont
        needsLayout = true
    }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        iconView.tintColor = theme.inkTertiary
        label.textColor = theme.inkTertiary
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let indent: CGFloat = 6
        let iconW: CGFloat = 15
        iconView.frame = NSRect(x: indent, y: 0, width: iconW, height: h)
        let labelX = indent + iconW + 5
        label.frame = NSRect(x: labelX, y: 0, width: max(12, bounds.width - labelX - 6), height: h)
    }
}
