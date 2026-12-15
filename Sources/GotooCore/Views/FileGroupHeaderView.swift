import AppKit

/// 列表、图标与分栏浏览模式共享的分组表头视图（同时兼容 `NSTableView` 与 `NSCollectionView` 复用池）。
@MainActor
final class FileGroupHeaderView: NSTableCellView, NSCollectionViewElement {
    struct HorizontalInsets: Equatable, Sendable {
        let leading: CGFloat
        let trailing: CGFloat

        static let list = HorizontalInsets(
            leading: DesignTokens.listPillInset + DesignTokens.listInnerPadding,
            trailing: DesignTokens.listPillInset
        )

        static let icons = HorizontalInsets(leading: 14, trailing: 14)
    }

    static let supplementaryReuseIdentifier = NSUserInterfaceItemIdentifier("FileGroupHeaderView")

    let titleLabel = NSTextField(labelWithString: "")
    let countBadge = BackgroundView(frame: .zero)
    let countLabel = NSTextField(labelWithString: "")
    let line = HairlineView(frame: .zero)

    private(set) var horizontalInsets: HorizontalInsets = .list

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let scale = DesignTokens.typography(for: .standard)

        let titleCell = OpticallyCenteredTextFieldCell(textCell: "")
        titleCell.lineBreakMode = .byTruncatingTail
        titleLabel.cell = titleCell
        titleLabel.font = scale.groupHeaderFont
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.usesSingleLineMode = true
        titleLabel.maximumNumberOfLines = 1

        countBadge.cornerRadius = DesignTokens.radiusControl
        let countCell = OpticallyCenteredTextFieldCell(textCell: "")
        countCell.alignment = .center
        countLabel.cell = countCell
        countLabel.font = scale.microMonoFont
        countLabel.alignment = .center
        countBadge.addSubview(countLabel)

        addSubview(titleLabel)
        addSubview(countBadge)
        addSubview(line)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        titleLabel.stringValue = ""
        titleLabel.toolTip = nil
        countLabel.stringValue = ""
        horizontalInsets = .list
    }

    override func layout() {
        super.layout()
        layoutContent()
    }

    private func layoutContent() {
        let h = bounds.height
        guard h > 0, bounds.width > 0 else { return }
        let left = horizontalInsets.leading
        let rightMargin = horizontalInsets.trailing

        let rawCountW =
            countLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 200, height: 15)).width
            ?? countLabel.intrinsicContentSize.width
        let cntW = max(22, ceil(rawCountW) + 10)

        let maxTitleW = max(24, bounds.width - left - cntW - rightMargin - 14)
        let measuredTitleSize =
            titleLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 24))
            ?? NSSize(width: titleLabel.intrinsicContentSize.width + 6, height: 16)
        let titleW = min(max(20, ceil(measuredTitleSize.width) + 4), maxTitleW)
        titleLabel.frame = NSRect(x: left, y: 0, width: titleW, height: h)

        let badgeX = left + titleW + 6
        let badgeY = round(((h - 15) / 2) * 2) / 2
        countBadge.frame = NSRect(x: badgeX, y: badgeY, width: cntW, height: 15)
        countLabel.frame = NSRect(x: 0, y: 0, width: cntW, height: 15)

        let lineX = badgeX + cntW + 10
        let lineW = max(0, bounds.width - lineX - rightMargin)
        line.isHidden = lineW < 8
        line.frame = NSRect(x: lineX, y: round(((h - 0.5) / 2) * 2) / 2, width: lineW, height: 0.5)
    }

    func configure(
        title: String,
        count: Int,
        typographyTier: TypographyTier = .standard,
        horizontalInsets: HorizontalInsets = .list
    ) {
        self.horizontalInsets = horizontalInsets
        let theme = AppState.shared.resolvedTheme
        let scale = DesignTokens.typography(for: typographyTier)
        titleLabel.font = scale.groupHeaderFont
        countLabel.font = scale.microMonoFont
        titleLabel.stringValue = title
        titleLabel.toolTip = title
        titleLabel.textColor = theme.inkPrimary
        countLabel.stringValue = "\(count)"
        countLabel.textColor = theme.inkSecondary
        countBadge.backgroundColor = theme.controlBg
        line.lineColor = theme.hairline
        needsLayout = true
        if bounds.width > 0 {
            layoutContent()
        }
    }
}
