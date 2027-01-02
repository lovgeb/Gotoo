import AppKit

/// A single live folder or command suggestion shown in the inline path-bar popover.
public struct PathBarSuggestionItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case directory(URL)
        case command(PathBarCommandSuggestion)
        case commandArgument(command: String, targetURL: URL)
    }

    public let id: String
    public let title: String
    public let subtitle: String
    public let completionText: String
    public let symbolName: String
    public let badge: String
    public let score: Int
    public let kind: Kind

    public init(
        id: String,
        title: String,
        subtitle: String,
        completionText: String,
        symbolName: String,
        badge: String,
        score: Int,
        kind: Kind
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.completionText = completionText
        self.symbolName = symbolName
        self.badge = badge
        self.score = score
        self.kind = kind
    }
}

/// Transient popover content controller displaying live folder and command suggestions
/// for both `PathBarView` and `StatusBarPathView`.
@MainActor
public final class PathBarSuggestionPopoverController: NSViewController {

    public static let rowHeight: CGFloat = 30
    public static let footerHeight: CGFloat = 26
    public static let maxVisibleRows = 7
    public static let defaultPopoverWidth: CGFloat = 380

    public private(set) var items: [PathBarSuggestionItem] = []
    public private(set) var selectedIndex: Int = 0
    public var onSelectItem: ((PathBarSuggestionItem) -> Void)?

    private let scrollView = NSScrollView(frame: .zero)
    private let listDocumentView = FlippedPathSuggestionView(frame: .zero)
    private var rowViews: [PathBarSuggestionRowView] = []
    private let footerDivider = NSView(frame: .zero)
    private let footerHintLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMicro(10.5),
        alignment: .center,
        lineBreakMode: .byTruncatingTail
    )
    private var popoverWidth: CGFloat = defaultPopoverWidth

    public var itemsForTesting: [PathBarSuggestionItem] { items }
    public var selectedIndexForTesting: Int { selectedIndex }
    public var rowViewsForTesting: [NSView] { rowViews }
    public var footerHintTextForTesting: String { footerHintLabel.stringValue }

    public init(
        items: [PathBarSuggestionItem],
        selectedIndex: Int = 0,
        width: CGFloat = defaultPopoverWidth
    ) {
        self.items = items
        self.selectedIndex = items.isEmpty ? 0 : min(max(0, selectedIndex), items.count - 1)
        self.popoverWidth = max(280, min(520, width))
        super.init(nibName: nil, bundle: nil)
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
        let initialHeight = computePreferredHeight(forCount: items.count)
        let root = FlippedPathSuggestionView(frame: NSRect(x: 0, y: 0, width: popoverWidth, height: initialHeight))
        root.wantsLayer = true
        root.setAccessibilityElement(false)
        root.setAccessibilityLabel(
            GotooL10n.text("pathBar.suggestion.popoverA11y", defaultValue: "Path Suggestions")
        )
        self.view = root

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = listDocumentView
        scrollView.setAccessibilityLabel(
            GotooL10n.text("pathBar.suggestion.listA11y", defaultValue: "Matching folders and commands")
        )

        footerDivider.wantsLayer = true

        footerHintLabel.stringValue = GotooL10n.text(
            "pathBar.suggestion.footerHint",
            defaultValue: "↑↓ Select  ·  Tab Complete  ·  ↵ Open  ·  Esc Close"
        )

        root.addSubview(scrollView)
        root.addSubview(footerDivider)
        root.addSubview(footerHintLabel)

        rebuildRows()
        applyTheme()
        layoutContent()
    }

    public func update(
        items: [PathBarSuggestionItem],
        selectedIndex: Int,
        width: CGFloat? = nil,
        onSelectItem: ((PathBarSuggestionItem) -> Void)? = nil
    ) {
        self.items = items
        self.selectedIndex = items.isEmpty ? 0 : min(max(0, selectedIndex), items.count - 1)
        if let width {
            self.popoverWidth = max(280, min(520, width))
        }
        if let onSelectItem {
            self.onSelectItem = onSelectItem
        }
        if isViewLoaded {
            rebuildRows()
            applyTheme()
            layoutContent()
        }
    }

    public func setSelectedIndex(_ index: Int) {
        guard !items.isEmpty else { return }
        let clamped = min(max(0, index), items.count - 1)
        selectedIndex = clamped
        for (idx, row) in rowViews.enumerated() {
            row.setSelected(idx == clamped)
        }
        if clamped < rowViews.count {
            listDocumentView.scrollToVisible(rowViews[clamped].frame.insetBy(dx: 0, dy: -4))
        }
    }

    public func triggerRowClickForTesting(at index: Int) {
        guard index >= 0, index < items.count else { return }
        onSelectItem?(items[index])
    }

    private func rebuildRows() {
        rowViews.forEach { $0.removeFromSuperview() }
        rowViews.removeAll()

        for (index, item) in items.enumerated() {
            let row = PathBarSuggestionRowView(frame: .zero)
            row.configure(item: item, isSelected: index == selectedIndex)
            row.onClick = { [weak self] in
                guard let self, index < self.items.count else { return }
                self.onSelectItem?(self.items[index])
            }
            listDocumentView.addSubview(row)
            rowViews.append(row)
        }
    }

    private func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        view.layer?.backgroundColor = theme.surfaceRaised.cgColor
        let dividerColor = theme.isIncreasedContrast ? theme.controlBorder : theme.hairline
        footerDivider.layer?.backgroundColor = dividerColor.cgColor
        footerHintLabel.textColor = theme.inkTertiary
        for (index, row) in rowViews.enumerated() {
            row.applyTheme(isSelected: index == selectedIndex)
        }
    }

    private func computePreferredHeight(forCount count: Int) -> CGFloat {
        let visibleCount = max(1, min(Self.maxVisibleRows, count))
        let topPad: CGFloat = 6
        let bottomPad: CGFloat = 6
        let listHeight = topPad + bottomPad + CGFloat(visibleCount) * Self.rowHeight
        let dividerH =
            AppState.shared.resolvedTheme.isIncreasedContrast
            ? DesignTokens.strokeRegular
            : DesignTokens.strokeHairline
        return listHeight + dividerH + Self.footerHeight
    }

    private func layoutContent() {
        let totalHeight = computePreferredHeight(forCount: items.count)
        let theme = AppState.shared.resolvedTheme
        let dividerH = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let listAreaHeight = max(Self.rowHeight, totalHeight - Self.footerHeight - dividerH)

        view.frame = NSRect(x: 0, y: 0, width: popoverWidth, height: totalHeight)
        scrollView.frame = NSRect(x: 0, y: 0, width: popoverWidth, height: listAreaHeight)

        let topPad: CGFloat = 6
        let bottomPad: CGFloat = 6
        let docHeight = max(listAreaHeight, topPad + bottomPad + CGFloat(rowViews.count) * Self.rowHeight)
        listDocumentView.frame = NSRect(x: 0, y: 0, width: popoverWidth, height: docHeight)

        for (index, row) in rowViews.enumerated() {
            let y = topPad + CGFloat(index) * Self.rowHeight
            row.frame = NSRect(x: 6, y: y, width: popoverWidth - 12, height: Self.rowHeight)
            row.layoutSubtreeIfNeeded()
        }

        footerDivider.frame = NSRect(x: 0, y: listAreaHeight, width: popoverWidth, height: dividerH)
        footerHintLabel.frame = NSRect(
            x: 10,
            y: listAreaHeight + dividerH,
            width: popoverWidth - 20,
            height: Self.footerHeight
        )

        preferredContentSize = NSSize(width: popoverWidth, height: totalHeight)
    }
}

/// Manages presentation, live in-place updates, and dismissal of the inline path-bar suggestion `NSPopover`.
@MainActor
public final class PathBarSuggestionPopoverPresenter: NSObject, NSPopoverDelegate {

    public private(set) var activePopover: NSPopover?
    public private(set) var activeController: PathBarSuggestionPopoverController?
    private weak var activeAnchorView: NSView?
    private var onDidClose: (() -> Void)?

    public var isShown: Bool {
        activePopover?.isShown == true || activeController != nil
    }

    public func presentOrUpdate(
        items: [PathBarSuggestionItem],
        selectedIndex: Int,
        relativeTo anchorView: NSView,
        preferredEdge: NSRectEdge,
        onSelectItem: @escaping (PathBarSuggestionItem) -> Void,
        onDidClose: (() -> Void)? = nil
    ) {
        guard !items.isEmpty else {
            close()
            return
        }

        let desiredWidth = max(320, min(520, anchorView.bounds.width > 0 ? anchorView.bounds.width : PathBarSuggestionPopoverController.defaultPopoverWidth))

        if let existingController = activeController,
            let existingPopover = activePopover,
            activeAnchorView === anchorView,
            existingPopover.isShown || anchorView.window == nil
        {
            self.onDidClose = onDidClose
            existingController.update(
                items: items,
                selectedIndex: selectedIndex,
                width: desiredWidth,
                onSelectItem: onSelectItem
            )
            existingPopover.contentSize = existingController.preferredContentSize
            return
        }

        close()

        let controller = PathBarSuggestionPopoverController(
            items: items,
            selectedIndex: selectedIndex,
            width: desiredWidth
        )
        controller.onSelectItem = onSelectItem

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = controller

        self.onDidClose = onDidClose
        activePopover = popover
        activeController = controller
        activeAnchorView = anchorView

        if anchorView.window != nil {
            popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: preferredEdge)
        } else {
            _ = controller.view
        }
    }

    public func close() {
        let existing = activePopover
        let closeHandler = onDidClose
        activePopover = nil
        activeController = nil
        activeAnchorView = nil
        onDidClose = nil
        existing?.performClose(nil)
        closeHandler?()
    }

    public func popoverDidClose(_ notification: Notification) {
        let closeHandler = onDidClose
        activePopover = nil
        activeController = nil
        activeAnchorView = nil
        onDidClose = nil
        closeHandler?()
    }
}

@MainActor
private final class FlippedPathSuggestionView: NSView {
    override var isFlipped: Bool { true }
}

/// Optically aligned suggestion row displaying a leading symbol, title, optional muted subtitle,
/// and a right-aligned hairline pill badge.
@MainActor
private final class PathBarSuggestionRowView: NSView {

    var onClick: (() -> Void)?

    private let iconView = GotooCenteredSymbolView(symbol: "folder.fill", pointSize: 12.5, weight: .medium)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(12),
        lineBreakMode: .byTruncatingTail
    )
    private let subtitleLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMicro(10.5),
        lineBreakMode: .byTruncatingMiddle
    )
    private let badgeContainer = NSView(frame: .zero)
    private let badgeLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMicro(10),
        alignment: .center,
        lineBreakMode: .byTruncatingTail
    )
    private var isSelected = false
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        badgeContainer.wantsLayer = true
        badgeContainer.layer?.cornerRadius = 5
        badgeContainer.addSubview(badgeLabel)

        for subview: NSView in [iconView, titleLabel, subtitleLabel, badgeContainer] {
            addSubview(subview)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(item: PathBarSuggestionItem, isSelected: Bool) {
        self.isSelected = isSelected
        iconView.symbolName = item.symbolName
        iconView.accessibilityLabel = item.title
        titleLabel.stringValue = item.title
        subtitleLabel.stringValue = item.subtitle
        subtitleLabel.isHidden = item.subtitle.isEmpty
        badgeLabel.stringValue = item.badge
        badgeContainer.isHidden = item.badge.isEmpty
        toolTip = item.subtitle.isEmpty ? item.title : "\(item.title) — \(item.subtitle)"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(
            String(
                format: GotooL10n.text("pathBar.suggestion.rowA11yFormat", defaultValue: "%@, %@"),
                item.title,
                item.badge
            )
        )
        applyTheme(isSelected: isSelected)
        needsLayout = true
    }

    func setSelected(_ selected: Bool) {
        guard isSelected != selected else { return }
        isSelected = selected
        applyTheme(isSelected: selected)
    }

    func applyTheme(isSelected: Bool) {
        self.isSelected = isSelected
        let theme = AppState.shared.resolvedTheme
        iconView.tintColor = isSelected ? theme.accent : theme.inkSecondary
        titleLabel.textColor = theme.inkPrimary
        subtitleLabel.textColor = isSelected ? theme.inkSecondary : theme.inkTertiary
        badgeLabel.textColor = isSelected ? theme.accent : theme.inkSecondary
        badgeContainer.layer?.backgroundColor =
            (isSelected ? theme.accent.withAlphaComponent(theme.isDark ? 0.18 : 0.12) : theme.controlBg).cgColor
        badgeContainer.layer?.borderColor =
            (theme.isIncreasedContrast ? theme.controlBorder : theme.hairline).cgColor
        badgeContainer.layer?.borderWidth =
            theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        guard isSelected || isHovered else { return }
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
        let fillColor =
            isSelected
            ? theme.accent.withAlphaComponent(theme.isDark ? 0.22 : 0.14)
            : theme.controlBg.withAlphaComponent(0.75)
        fillColor.setFill()
        path.fill()
        if isSelected && theme.isIncreasedContrast {
            theme.accent.setStroke()
            path.lineWidth = DesignTokens.strokeRegular
            path.stroke()
        }
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let leftPad: CGFloat = 8
        let rightPad: CGFloat = 8
        let iconW: CGFloat = 16
        let iconGap: CGFloat = 6

        iconView.frame = NSRect(x: leftPad, y: 0, width: iconW, height: h)

        var trailingLimit = bounds.width - rightPad
        if !badgeContainer.isHidden {
            let badgeTextW = ceil(badgeLabel.intrinsicContentSize.width)
            let badgeW = min(84, max(38, badgeTextW + 12))
            let badgeH: CGFloat = 18
            let badgeY = floor((h - badgeH) / 2)
            let badgeX = max(leftPad + iconW + iconGap + 40, trailingLimit - badgeW)
            badgeContainer.frame = NSRect(x: badgeX, y: badgeY, width: badgeW, height: badgeH)
            badgeLabel.frame = NSRect(x: 4, y: 0, width: max(12, badgeW - 8), height: badgeH)
            trailingLimit = badgeX - 8
        } else {
            badgeContainer.frame = .zero
            badgeLabel.frame = .zero
        }

        let textStartX = leftPad + iconW + iconGap
        let availableTextW = max(40, trailingLimit - textStartX)

        if subtitleLabel.isHidden {
            titleLabel.frame = NSRect(x: textStartX, y: 0, width: availableTextW, height: h)
            subtitleLabel.frame = .zero
        } else {
            let titleDesiredW = ceil(titleLabel.intrinsicContentSize.width) + 2
            let maxTitleW = min(titleDesiredW, floor(availableTextW * 0.56))
            let titleW = max(36, maxTitleW)
            let gap: CGFloat = 8
            titleLabel.frame = NSRect(x: textStartX, y: 0, width: titleW, height: h)
            let subX = textStartX + titleW + gap
            let subW = max(0, trailingLimit - subX)
            if subW >= 24 {
                subtitleLabel.isHidden = false
                subtitleLabel.frame = NSRect(x: subX, y: 0, width: subW, height: h)
            } else {
                subtitleLabel.frame = .zero
            }
        }
    }
}
