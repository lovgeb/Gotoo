import AppKit

/// Compact single-row status bar displayed inside `FileBrowserView` when per-pane Flat View is active.
/// Shows the active flat view scope (current folder or selected folders), item count, and an Exit Flat View control.
@MainActor
public final class FlatViewBarView: NSView, GotooThemeable, TextScaleResponsive {

    public static let barHeight: CGFloat = 32

    public var onExitRequested: (() -> Void)?

    private let backgroundView = BackgroundView(frame: .zero)
    private let bottomDivider = NSView(frame: .zero)
    private let iconView = GotooCenteredSymbolView(
        symbol: "list.bullet.indent",
        pointSize: 12.5,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("flatViewBar.icon.accessibility", defaultValue: "Flat View")
    )
    private let summaryLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMedium(11.5),
        alignment: .left,
        lineBreakMode: .byTruncatingTail
    )
    private let exitButton = GotooPillButton(
        title: GotooL10n.text("flatViewBar.exitButton.title", defaultValue: "Exit Flat View"),
        symbol: "xmark",
        style: .secondary,
        tooltip: GotooL10n.text("flatViewBar.exitButton.tooltip", defaultValue: "Exit Flat View")
    )

    public private(set) var currentScope: FlatViewScope = .currentFolder
    public private(set) var itemCount: Int = 0
    public private(set) var rootFolderName: String = ""
    public private(set) var isTruncated: Bool = false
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

        addSubview(iconView)

        summaryLabel.setAccessibilityLabel(
            GotooL10n.text("flatViewBar.summary.accessibility", defaultValue: "Flat View status")
        )
        addSubview(summaryLabel)

        exitButton.font = DesignTokens.fontMedium(11.5)
        exitButton.symbolPointSize = 10
        exitButton.cornerRadius = DesignTokens.radiusControl
        exitButton.visualHeight = 22
        exitButton.horizontalPadding = 9
        exitButton.verticalPadding = 2
        exitButton.target = self
        exitButton.action = #selector(handleExitClicked)
        exitButton.setAccessibilityLabel(
            GotooL10n.text("flatViewBar.exitButton.accessibility", defaultValue: "Exit Flat View")
        )
        addSubview(exitButton)

        refreshShortcutLabels()
        updateSummaryText()
        applyTheme()
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        summaryLabel.font = scale.chromeTabMediumFont
        exitButton.font = scale.chromeTabMediumFont
        needsLayout = true
    }

    public func applyTextScale() {
        let scale = DesignTokens.typography(for: typographyTier)
        summaryLabel.font = scale.chromeTabMediumFont
        exitButton.font = scale.chromeTabMediumFont
        needsLayout = true
    }

    public func update(
        scope: FlatViewScope,
        rootFolderName: String,
        itemCount: Int,
        isTruncated: Bool
    ) {
        self.currentScope = scope
        self.rootFolderName = rootFolderName
        self.itemCount = max(0, itemCount)
        self.isTruncated = isTruncated
        refreshShortcutLabels()
        updateSummaryText()
        needsLayout = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        backgroundView.backgroundColor = theme.toolbarBackground
        bottomDivider.layer?.backgroundColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).cgColor
        iconView.tintColor = theme.accent
        summaryLabel.textColor = theme.inkPrimary
        exitButton.applyTheme()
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

        let iconW: CGFloat = 16
        iconView.frame = NSRect(x: padX, y: 0, width: iconW, height: h)

        exitButton.compactIconOnly = false
        let fullExitW = max(84, ceil(exitButton.intrinsicContentSize.width))
        let spacing: CGFloat = 8
        let availableAfterIcon = bounds.width - padX - (padX + iconW + spacing)
        let useIconOnly = availableAfterIcon < fullExitW + 72
        exitButton.compactIconOnly = useIconOnly
        let exitW = useIconOnly ? DesignTokens.minPointerTarget : fullExitW
        let exitH: CGFloat = 24
        let exitX = max(padX + iconW + spacing, bounds.width - padX - exitW)
        exitButton.frame = NSRect(x: exitX, y: floor((h - exitH) / 2), width: exitW, height: exitH)

        let summaryX = iconView.frame.maxX + 6
        let summaryW = max(0, exitButton.frame.minX - spacing - summaryX)
        summaryLabel.isHidden = summaryW < 24
        summaryLabel.frame = summaryLabel.isHidden ? .zero : NSRect(x: summaryX, y: 0, width: summaryW, height: h)
    }

    private func refreshShortcutLabels() {
        let exitShortcut = AppState.shared.binding(for: .toggleFlatView).displayString
        let baseTip = GotooL10n.text("flatViewBar.exitButton.tooltip", defaultValue: "Exit Flat View")
        exitButton.toolTip = exitShortcut.isEmpty ? baseTip : "\(baseTip) (\(exitShortcut))"
    }

    private func updateSummaryText() {
        let scopeText: String
        switch currentScope {
        case .currentFolder:
            let folderLabel = rootFolderName.isEmpty ? "/" : rootFolderName
            scopeText = String(
                format: GotooL10n.text("flatViewBar.scope.currentFolder", defaultValue: "Flat View: %@"),
                folderLabel
            )
        case .selectedFolders(let urls):
            if urls.count == 1, let only = urls.first {
                scopeText = String(
                    format: GotooL10n.text("flatViewBar.scope.oneSelectedFolder", defaultValue: "Flat View: %@"),
                    only.lastPathComponent
                )
            } else {
                scopeText = String(
                    format: GotooL10n.text("flatViewBar.scope.selectedFolders", defaultValue: "Flat View: %lld selected folders"),
                    Int64(urls.count)
                )
            }
        }

        let countText: String
        if itemCount == 1 {
            countText = GotooL10n.text("flatViewBar.count.one", defaultValue: "1 item")
        } else {
            countText = String(
                format: GotooL10n.text("flatViewBar.count.other", defaultValue: "%lld items"),
                Int64(itemCount)
            )
        }

        if isTruncated {
            let truncatedTag = GotooL10n.text("flatViewBar.truncatedBadge", defaultValue: "truncated")
            summaryLabel.stringValue = "\(scopeText) · \(countText) (\(truncatedTag))"
        } else {
            summaryLabel.stringValue = "\(scopeText) · \(countText)"
        }
    }

    @objc private func handleExitClicked() {
        onExitRequested?()
    }

    internal var summaryLabelForTesting: NSTextField { summaryLabel }
    internal var exitButtonForTesting: GotooPillButton { exitButton }
}
