import AppKit
import GotooAI

/// 双层智能去重工作室：支持字节完全一致（SHA-256）+ Apple Vision 视觉近似度聚类与推荐保留，一键送入 Ghost-Diff 安全清理。
@MainActor
public final class DedupeStudioWindowController: NSWindowController {

    private let targetDirectory: URL
    public var onProposePlan: ((AIActionPlan) -> Void)?

    private var groups: [DuplicateGroup] = []
    private var rows: [DisplayRow] = []

    private enum DisplayRow {
        case header(groupIndex: Int, DuplicateGroup)
        case item(groupIndex: Int, itemIndex: Int, DuplicateGroup.Item)
    }

    private let headerLabel = NSTextField(labelWithString: "")
    private let thresholdLabel = NSTextField(labelWithString: "视觉相似度阈值：86%")
    private let thresholdSlider = NSSlider(value: 86, minValue: 75, maxValue: 99, target: nil, action: nil)
    private let rescanBtn = GotooPillButton(title: "重新扫描", symbol: "arrow.clockwise", style: .neutral)
    private let recursiveSwitch = GotooToggleSwitch(isOn: false)
    private let recursiveLabel = NSTextField(labelWithString: "包含子目录")

    private let listCard = GotooCardView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let table = NSTableView(frame: .zero)
    private let statusLabel = NSTextField(labelWithString: "")
    private let cancelBtn = GotooPillButton(title: "关闭", style: .neutral)
    private let sendToDiffBtn = GotooPillButton(title: "预览并移入废纸篓", symbol: "trash", style: .accent)

    public init(directory: URL, precomputedGroups: [DuplicateGroup]? = nil) {
        self.targetDirectory = directory
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "视觉与字节去重工作室 — \(directory.lastPathComponent)"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 620, height: 400)
        super.init(window: window)
        buildUI()
        if let precomputedGroups {
            loadPrecomputedGroups(precomputedGroups)
        } else {
            runScan()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        guard let window, let root = window.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        window.appearance = theme.appearance
        window.titlebarAppearsTransparent = true
        window.backgroundColor = theme.windowBackground
        root.wantsLayer = true
        root.layer?.backgroundColor = theme.windowBackground.cgColor

        headerLabel.font = DesignTokens.fontMedium(13)
        headerLabel.textColor = theme.inkPrimary
        headerLabel.stringValue = "扫描目录：\(targetDirectory.path)"

        thresholdLabel.font = DesignTokens.fontMonoDigits(11.5)
        thresholdLabel.textColor = theme.inkSecondary

        thresholdSlider.cell = AccentFillSliderCell()
        thresholdSlider.minValue = 75
        thresholdSlider.maxValue = 99
        thresholdSlider.doubleValue = 86
        thresholdSlider.isContinuous = true
        thresholdSlider.trackFillColor = theme.accent
        thresholdSlider.target = self
        thresholdSlider.action = #selector(sliderChanged)

        recursiveLabel.font = DesignTokens.fontSmall(11.5)
        recursiveLabel.textColor = theme.inkPrimary
        rescanBtn.controlSize = .small
        rescanBtn.target = self
        rescanBtn.action = #selector(rescanClicked)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("dedupe"))
        col.width = 710
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        listCard.contentContainer.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: listCard.contentContainer.topAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: listCard.contentContainer.leadingAnchor, constant: 2),
            scrollView.trailingAnchor.constraint(equalTo: listCard.contentContainer.trailingAnchor, constant: -2),
            scrollView.bottomAnchor.constraint(equalTo: listCard.contentContainer.bottomAnchor, constant: -4),
        ])

        statusLabel.font = DesignTokens.fontSmall(11.5)
        statusLabel.textColor = theme.inkSecondary

        cancelBtn.target = self
        cancelBtn.action = #selector(closeWindow)

        sendToDiffBtn.keyEquivalent = "\r"
        sendToDiffBtn.target = self
        sendToDiffBtn.action = #selector(sendToGhostDiff)

        for v: NSView in [headerLabel, thresholdLabel, thresholdSlider, recursiveSwitch, recursiveLabel, rescanBtn,
                          listCard, statusLabel, cancelBtn, sendToDiffBtn] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }

        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            headerLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            headerLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            thresholdLabel.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 10),
            thresholdLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            thresholdSlider.centerYAnchor.constraint(equalTo: thresholdLabel.centerYAnchor),
            thresholdSlider.leadingAnchor.constraint(equalTo: thresholdLabel.trailingAnchor, constant: 8),
            thresholdSlider.widthAnchor.constraint(equalToConstant: 140),

            recursiveSwitch.centerYAnchor.constraint(equalTo: thresholdLabel.centerYAnchor),
            recursiveSwitch.leadingAnchor.constraint(equalTo: thresholdSlider.trailingAnchor, constant: 16),
            recursiveSwitch.widthAnchor.constraint(equalToConstant: 34),
            recursiveSwitch.heightAnchor.constraint(equalToConstant: 19),
            recursiveLabel.centerYAnchor.constraint(equalTo: recursiveSwitch.centerYAnchor),
            recursiveLabel.leadingAnchor.constraint(equalTo: recursiveSwitch.trailingAnchor, constant: 6),

            rescanBtn.centerYAnchor.constraint(equalTo: thresholdLabel.centerYAnchor),
            rescanBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            listCard.topAnchor.constraint(equalTo: thresholdLabel.bottomAnchor, constant: 10),
            listCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            listCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            listCard.bottomAnchor.constraint(equalTo: sendToDiffBtn.topAnchor, constant: -12),

            statusLabel.centerYAnchor.constraint(equalTo: sendToDiffBtn.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),

            sendToDiffBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            sendToDiffBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            cancelBtn.centerYAnchor.constraint(equalTo: sendToDiffBtn.centerYAnchor),
            cancelBtn.trailingAnchor.constraint(equalTo: sendToDiffBtn.leadingAnchor, constant: -8),
        ])
    }

    public func loadPrecomputedGroups(_ precomputed: [DuplicateGroup]) {
        groups = precomputed
        rebuildDisplayRows()
    }

    @objc private func sliderChanged() {
        let val = Int(thresholdSlider.doubleValue.rounded())
        thresholdLabel.stringValue = "视觉相似度阈值：\(val)%"
    }

    @objc private func rescanClicked() {
        runScan()
    }

    private func runScan() {
        let dir = targetDirectory
        let recursive = recursiveSwitch.isOn
        let threshold = thresholdSlider.doubleValue / 100.0
        statusLabel.stringValue = "正在计算 SHA-256 与 Vision 视觉指纹…"
        rescanBtn.isEnabled = false
        sendToDiffBtn.isEnabled = false

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let found = DedupeAnalyzer.analyze(
                directory: dir,
                recursive: recursive,
                visualSimilarityThreshold: threshold
            )
            DispatchQueue.main.async {
                guard let self else { return }
                self.rescanBtn.isEnabled = true
                self.groups = found
                self.rebuildDisplayRows()
            }
        }
    }

    private func rebuildDisplayRows(reloadAll: Bool = true) {
        if reloadAll {
            rows.removeAll()
            for (gi, g) in groups.enumerated() {
                rows.append(.header(groupIndex: gi, g))
                for (ii, item) in g.items.enumerated() {
                    rows.append(.item(groupIndex: gi, itemIndex: ii, item))
                }
            }
            table.reloadData()
        }

        let trashCount = groups.flatMap(\.items).filter(\.selectedForTrash).count
        let trashBytes = groups.flatMap(\.items).filter(\.selectedForTrash).reduce(0) { $0 + $1.sizeBytes }
        if groups.isEmpty {
            statusLabel.stringValue = "未检测到完全重复或视觉高度相似文件"
        } else {
            let sizeStr = ByteCountFormatter.string(fromByteCount: trashBytes, countStyle: .file)
            statusLabel.stringValue = "共发现 \(groups.count) 组冗余 · 已勾选 \(trashCount) 项移入废纸篓（释放 \(sizeStr)）"
        }
        sendToDiffBtn.isEnabled = trashCount > 0
    }

    public override func cancelOperation(_ sender: Any?) {
        close()
    }

    @objc private func toggleTrashItem(_ sender: GotooCheckBox) {
        let rIdx = sender.tag
        guard case .item(let gi, let ii, _)? = rows[safe: rIdx],
              groups.indices.contains(gi), groups[gi].items.indices.contains(ii) else { return }
        groups[gi].items[ii].selectedForTrash = sender.isChecked
        rows[rIdx] = .item(groupIndex: gi, itemIndex: ii, groups[gi].items[ii])
        table.reloadData(forRowIndexes: IndexSet(integer: rIdx), columnIndexes: IndexSet(integer: 0))
        rebuildDisplayRows(reloadAll: false)
    }

    @objc private func closeWindow() {
        close()
    }

    @objc private func sendToGhostDiff() {
        let plan = DedupeAnalyzer.buildTrashPlan(from: groups)
        guard !plan.operations.isEmpty else { return }
        close()
        onProposePlan?(plan)
    }
}

extension DedupeStudioWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[safe: row] {
        case .header: return 28
        case .item, .none: return 54
        }
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let theme = AppState.shared.resolvedTheme
        switch rows[safe: row] {
        case .header(_, let group):
            let cell = Reuse.cell(tableView, DedupeHeaderCell.self)
            cell.configure(group: group, theme: theme)
            return cell
        case .item(_, _, let item):
            let cell = Reuse.cell(tableView, DedupeItemCell.self)
            cell.configure(item: item, rowIndex: row, isLastRow: row == rows.count - 1, target: self, action: #selector(toggleTrashItem(_:)), theme: theme)
            return cell
        case .none:
            return nil
        }
    }
}

@MainActor
private final class DedupeHeaderCell: NSTableCellView {
    private let titleLbl = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLbl.font = DesignTokens.fontSection(11)
        addSubview(titleLbl)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        titleLbl.frame = NSRect(x: 14, y: 5, width: max(80, bounds.width - 28), height: 18)
    }

    func configure(group: DuplicateGroup, theme: ResolvedTheme) {
        titleLbl.stringValue = "\(group.kind.rawValue) · \(group.title)"
        titleLbl.textColor = theme.accent
        needsLayout = true
    }
}

@MainActor
private final class DedupeItemCell: NSTableCellView {
    private let check = GotooCheckBox(title: "", isChecked: false)
    private let thumbView = NSImageView()
    private let nameLbl = NSTextField(labelWithString: "")
    private let metaLbl = NSTextField(labelWithString: "")
    private let badge = GotooStatusBadge(frame: .zero)
    private let divider = HairlineView(frame: .zero)
    private var currentURL: URL?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        thumbView.wantsLayer = true
        thumbView.layer?.cornerRadius = 6
        thumbView.layer?.masksToBounds = true
        thumbView.imageScaling = .scaleProportionallyUpOrDown
        nameLbl.font = DesignTokens.fontBody(12.5)
        nameLbl.lineBreakMode = .byTruncatingMiddle
        metaLbl.font = DesignTokens.fontSmall(10.5)
        metaLbl.lineBreakMode = .byTruncatingTail
        for v: NSView in [check, thumbView, nameLbl, metaLbl, badge, divider] {
            addSubview(v)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        check.frame = NSRect(x: 14, y: 19, width: 18, height: 16)
        thumbView.frame = NSRect(x: 40, y: 7, width: 40, height: 40)
        let badgeW = max(84, badge.intrinsicContentSize.width)
        badge.frame = NSRect(x: w - 14 - badgeW, y: 18, width: badgeW, height: 18)
        let textX: CGFloat = 90
        let textW = max(120, badge.frame.minX - textX - 12)
        nameLbl.frame = NSRect(x: textX, y: 27, width: textW, height: 17)
        metaLbl.frame = NSRect(x: textX, y: 8, width: textW, height: 14)
        divider.frame = NSRect(x: textX, y: 0, width: max(0, w - textX - 14), height: 0.5)
    }

    func configure(item: DuplicateGroup.Item, rowIndex: Int, isLastRow: Bool, target: AnyObject?, action: Selector, theme: ResolvedTheme) {
        check.isChecked = item.selectedForTrash
        check.tag = rowIndex
        check.target = target
        check.action = action
        divider.isHidden = isLastRow
        divider.lineColor = theme.hairline.scalingAlpha(by: 0.55)

        let url = item.url
        currentURL = url
        let entry = FileEntry(url: url, isDirectory: false, fileSize: item.sizeBytes)
        thumbView.image = ThumbnailService.shared.immediateIcon(for: entry, size: 40)
        ThumbnailService.shared.thumbnail(for: entry, size: 80) { [weak self] img in
            guard let self, self.currentURL == url else { return }
            self.thumbView.image = img
        }

        let name = url.lastPathComponent
        if item.selectedForTrash {
            let attr = NSAttributedString(string: name, attributes: [
                .font: DesignTokens.fontBody(12.5),
                .foregroundColor: theme.inkSecondary,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
            ])
            nameLbl.attributedStringValue = attr
        } else {
            nameLbl.attributedStringValue = NSAttributedString(string: name, attributes: [
                .font: DesignTokens.fontBody(12.5),
                .foregroundColor: theme.inkPrimary,
            ])
        }

        let sizeStr = item.sizeBytes < 1000
            ? "\(item.sizeBytes) B"
            : ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file)
        let dims = item.pixelWidth > 0 ? " · \(item.pixelWidth)×\(item.pixelHeight)" : ""
        metaLbl.stringValue = "\(sizeStr)\(dims) · \(url.deletingLastPathComponent().lastPathComponent)/"
        metaLbl.textColor = theme.inkSecondary

        if item.isRecommendedKeeper {
            badge.configure(text: "建议保留", tint: theme.success)
        } else if item.selectedForTrash {
            badge.configure(text: "移入废纸篓 · \(Int((item.similarity * 100).rounded()))%", tint: theme.danger)
        } else {
            badge.configure(text: "相似 \(Int((item.similarity * 100).rounded()))%", tint: theme.inkSecondary)
        }
        needsLayout = true
    }
}

@MainActor
private final class AccentFillSliderCell: NSSliderCell {
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let theme = AppState.shared.resolvedTheme
        let barH: CGFloat = 4
        let barRect = NSRect(x: rect.minX, y: floor(rect.midY - barH * 0.5), width: rect.width, height: barH)
        let trackPath = NSBezierPath(roundedRect: barRect, xRadius: 2, yRadius: 2)
        theme.controlPressed.setFill()
        trackPath.fill()

        let span = max(0.0001, maxValue - minValue)
        let ratio = CGFloat(max(0, min(1, (doubleValue - minValue) / span)))
        let fillW = barRect.width * ratio
        if fillW > 1 {
            let fillRect = NSRect(x: barRect.minX, y: barRect.minY, width: fillW, height: barH)
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 2, yRadius: 2)
            (isEnabled ? theme.accent : theme.inkTertiary).setFill()
            fillPath.fill()
        }
    }
}
