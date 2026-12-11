import AppKit
import Foundation

// MARK: - 暂存架堆叠明细浮层（30 分钟生命周期清单）

@MainActor
public final class StashItemsPopoverController: NSViewController {

    private var items: [StashItem]
    private let expireMinutes: Int
    private let onRemoveItem: (String) -> Void
    private let onRevealItem: (FileEntry) -> Void
    private let onClearAll: () -> Void
    private let onClose: () -> Void

    private let listDoc = FlippedPopoverDocView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let titleLabel = NSTextField(labelWithString: "")
    private let clearAllBtn = GotooPillButton(title: "清空全部", style: .ghost)
    private let footerHintLabel = NSTextField(labelWithString: "")

    public init(
        items: [StashItem],
        expireMinutes: Int,
        onRemoveItem: @escaping (String) -> Void,
        onRevealItem: @escaping (FileEntry) -> Void,
        onClearAll: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.items = items
        self.expireMinutes = expireMinutes
        self.onRemoveItem = onRemoveItem
        self.onRevealItem = onRevealItem
        self.onClearAll = onClearAll
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func loadView() {
        let width: CGFloat = 372
        let headerH: CGFloat = 38
        let footerH: CGFloat = 30
        let rowH: CGFloat = 44
        let listH = min(240, max(rowH, CGFloat(items.count) * rowH))
        let totalH = headerH + listH + footerH

        let root = BackgroundView(frame: NSRect(x: 0, y: 0, width: width, height: totalH))
        let theme = AppState.shared.resolvedTheme
        root.backgroundColor = theme.surfaceBackground

        titleLabel.stringValue = "暂存架内容（\(items.count) 项）"
        titleLabel.font = DesignTokens.fontSection(12)
        titleLabel.textColor = theme.inkPrimary
        titleLabel.frame = NSRect(x: 14, y: totalH - 27, width: 220, height: 17)
        root.addSubview(titleLabel)

        clearAllBtn.font = DesignTokens.fontSmall(11)
        clearAllBtn.cornerRadius = 6
        clearAllBtn.horizontalPadding = 8
        clearAllBtn.verticalPadding = 2
        clearAllBtn.toolTip = "清空暂存架中的所有项目"
        clearAllBtn.target = self
        clearAllBtn.action = #selector(clearAllClicked)
        clearAllBtn.frame = NSRect(x: width - 12 - 68, y: totalH - 30, width: 68, height: 22)
        root.addSubview(clearAllBtn)

        let topLine = HairlineView(frame: NSRect(x: 12, y: totalH - headerH, width: width - 24, height: 0.5))
        topLine.lineColor = theme.hairline
        root.addSubview(topLine)

        scrollView.frame = NSRect(x: 0, y: footerH, width: width, height: listH)
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.documentView = listDoc
        root.addSubview(scrollView)

        let bottomLine = HairlineView(frame: NSRect(x: 12, y: footerH, width: width - 24, height: 0.5))
        bottomLine.lineColor = theme.hairline
        root.addSubview(bottomLine)

        let expireDesc = expireMinutes > 0 ? "超过 \(expireMinutes) 分钟无操作将自动移出" : "当前已关闭自动移出"
        footerHintLabel.stringValue = "\(expireDesc) · 点击项目可直达目录"
        footerHintLabel.font = DesignTokens.fontSmall(10.5)
        footerHintLabel.textColor = theme.inkTertiary
        footerHintLabel.lineBreakMode = .byTruncatingTail
        footerHintLabel.frame = NSRect(x: 14, y: 7, width: width - 28, height: 15)
        root.addSubview(footerHintLabel)

        self.view = root
        self.preferredContentSize = NSSize(width: width, height: totalH)
        rebuildRows(width: width)
    }

    private func rebuildRows(width: CGFloat) {
        let theme = AppState.shared.resolvedTheme
        let rowH: CGFloat = 44
        listDoc.subviews.forEach { $0.removeFromSuperview() }
        let now = Date()

        for (idx, item) in items.enumerated() {
            let y = CGFloat(idx) * rowH
            let row = FlippedPopoverDocView(frame: NSRect(x: 0, y: y, width: width, height: rowH))

            let iconView = NSImageView(frame: NSRect(x: 14, y: 10, width: 24, height: 24))
            iconView.imageScaling = .scaleProportionallyUpOrDown
            iconView.image = ThumbnailService.shared.immediateIcon(for: item.entry, size: 24)
            ThumbnailService.shared.thumbnail(for: item.entry, size: 24, scale: 2.0) { [weak iconView] img in
                iconView?.image = img
            }
            row.addSubview(iconView)

            let removeBtn = GotooPillButton(title: "", symbol: "xmark", style: .ghost, compactIconOnly: true, tooltip: "从暂存架移出")
            removeBtn.symbolPointSize = 9.5
            removeBtn.horizontalPadding = 4
            removeBtn.verticalPadding = 4
            removeBtn.frame = NSRect(x: width - 12 - 22, y: 11, width: 22, height: 22)
            removeBtn.identifier = NSUserInterfaceItemIdentifier(item.id)
            removeBtn.target = self
            removeBtn.action = #selector(removeRowClicked(_:))
            row.addSubview(removeBtn)

            let revealBtn = GotooPillButton(title: "定位", style: .neutral, tooltip: "在当前窗格打开所在位置")
            revealBtn.font = DesignTokens.fontSmall(10.5)
            revealBtn.cornerRadius = 6
            revealBtn.horizontalPadding = 7
            revealBtn.verticalPadding = 2
            revealBtn.frame = NSRect(x: removeBtn.frame.minX - 6 - 44, y: 11, width: 44, height: 22)
            revealBtn.tag = idx
            revealBtn.target = self
            revealBtn.action = #selector(revealRowClicked(_:))
            row.addSubview(revealBtn)

            let textW = max(90, revealBtn.frame.minX - 46 - 8)
            let nameLbl = NSTextField(labelWithString: item.entry.name)
            nameLbl.font = DesignTokens.fontBody(12)
            nameLbl.textColor = theme.inkPrimary
            nameLbl.lineBreakMode = .byTruncatingMiddle
            nameLbl.frame = NSRect(x: 46, y: 6, width: textW, height: 16)
            row.addSubview(nameLbl)

            let parentAbbr = (item.entry.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
            let remainText = Self.remainingLifetimeText(for: item, expireMinutes: expireMinutes, now: now)
            let subLbl = NSTextField(labelWithString: "\(parentAbbr) · \(remainText)")
            subLbl.font = DesignTokens.fontSmall(10.5)
            subLbl.textColor = theme.inkTertiary
            subLbl.lineBreakMode = .byTruncatingMiddle
            subLbl.frame = NSRect(x: 46, y: 23, width: textW, height: 14)
            row.addSubview(subLbl)

            if idx < items.count - 1 {
                let sep = HairlineView(frame: NSRect(x: 14, y: rowH - 0.5, width: width - 28, height: 0.5))
                sep.lineColor = theme.hairline.scalingAlpha(by: 0.65)
                row.addSubview(sep)
            }

            listDoc.addSubview(row)
        }

        let docH = max(scrollView.bounds.height, CGFloat(items.count) * rowH)
        listDoc.frame = NSRect(x: 0, y: 0, width: width, height: docH)
    }

    private static func remainingLifetimeText(for item: StashItem, expireMinutes: Int, now: Date) -> String {
        guard expireMinutes > 0 else { return "常驻暂存" }
        let total = TimeInterval(expireMinutes * 60)
        let remaining = max(0, total - now.timeIntervalSince(item.lastInteractedAt))
        let mins = Int(ceil(remaining / 60.0))
        if mins <= 1 { return "1 分钟内移出" }
        return "\(mins) 分钟后移出"
    }

    @objc private func removeRowClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        items.removeAll { $0.id == id }
        onRemoveItem(id)
        if items.isEmpty {
            onClose()
            return
        }
        titleLabel.stringValue = "暂存架内容（\(items.count) 项）"
        rebuildRows(width: view.bounds.width)
    }

    @objc private func revealRowClicked(_ sender: NSButton) {
        guard let item = items[safe: sender.tag] else { return }
        onRevealItem(item.entry)
        onClose()
    }

    @objc private func clearAllClicked() {
        onClearAll()
        onClose()
    }
}

// MARK: - 暂存架智能分类移动建议浮层

@MainActor
public final class StashSmartClassifyPopoverController: NSViewController {

    private var suggestions: [StashMoveSuggestion]
    private let onConfirm: ([StashMoveSuggestion]) -> Void
    private let onOpenGhostDiff: ([StashMoveSuggestion]) -> Void
    private let onCancel: () -> Void

    private let listDoc = FlippedPopoverDocView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let confirmBtn = GotooPillButton(title: "确认移动 ↵", symbol: "wand.and.stars", style: .accent)
    private let ghostDiffBtn = GotooPillButton(title: "Ghost-Diff 审阅", style: .neutral)
    private let hintLabel = NSTextField(labelWithString: "↵ 确认移动 · Esc 关闭")
    nonisolated(unsafe) private var keyMonitor: Any?

    public init(
        suggestions: [StashMoveSuggestion],
        onConfirm: @escaping ([StashMoveSuggestion]) -> Void,
        onOpenGhostDiff: @escaping ([StashMoveSuggestion]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.suggestions = suggestions
        self.onConfirm = onConfirm
        self.onOpenGhostDiff = onOpenGhostDiff
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }

    public override func loadView() {
        let width: CGFloat = 486
        let headerH: CGFloat = 54
        let footerH: CGFloat = 46
        let rowH: CGFloat = 54
        let listH = min(270, max(rowH, CGFloat(suggestions.count) * rowH))
        let totalH = headerH + listH + footerH

        let root = BackgroundView(frame: NSRect(x: 0, y: 0, width: width, height: totalH))
        let theme = AppState.shared.resolvedTheme
        root.backgroundColor = theme.surfaceBackground

        titleLabel.stringValue = "智能分类移动建议（\(suggestions.count) 项）"
        titleLabel.font = DesignTokens.fontSection(12.5)
        titleLabel.textColor = theme.inkPrimary
        titleLabel.frame = NSRect(x: 16, y: totalH - 26, width: width - 32, height: 17)
        root.addSubview(titleLabel)

        subtitleLabel.stringValue = "已按文件类型、OCR 特征、书签与安装包规则匹配建议目录，支持单条改选且可 ⌘Z 撤回"
        subtitleLabel.font = DesignTokens.fontSmall(10.5)
        subtitleLabel.textColor = theme.inkTertiary
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.frame = NSRect(x: 16, y: totalH - 44, width: width - 32, height: 14)
        root.addSubview(subtitleLabel)

        let topLine = HairlineView(frame: NSRect(x: 12, y: totalH - headerH, width: width - 24, height: 0.5))
        topLine.lineColor = theme.hairline
        root.addSubview(topLine)

        scrollView.frame = NSRect(x: 0, y: footerH, width: width, height: listH)
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.documentView = listDoc
        root.addSubview(scrollView)

        let bottomLine = HairlineView(frame: NSRect(x: 12, y: footerH, width: width - 24, height: 0.5))
        bottomLine.lineColor = theme.hairline
        root.addSubview(bottomLine)

        hintLabel.font = DesignTokens.fontSmall(10.5)
        hintLabel.textColor = theme.inkTertiary
        hintLabel.frame = NSRect(x: 16, y: 15, width: 150, height: 15)
        root.addSubview(hintLabel)

        confirmBtn.font = DesignTokens.fontMedium(11.5)
        confirmBtn.cornerRadius = 7
        confirmBtn.horizontalPadding = 12
        confirmBtn.verticalPadding = 4
        confirmBtn.toolTip = "将所选项目批量移动到建议目录并记入时间轴 (↵)"
        confirmBtn.target = self
        confirmBtn.action = #selector(confirmClicked)
        confirmBtn.frame = NSRect(x: width - 14 - 114, y: 10, width: 114, height: 26)
        root.addSubview(confirmBtn)

        ghostDiffBtn.font = DesignTokens.fontMedium(11.5)
        ghostDiffBtn.cornerRadius = 7
        ghostDiffBtn.horizontalPadding = 10
        ghostDiffBtn.verticalPadding = 4
        ghostDiffBtn.toolTip = "在 Ghost-Diff 窗口中逐项审阅移动计划"
        ghostDiffBtn.target = self
        ghostDiffBtn.action = #selector(ghostDiffClicked)
        ghostDiffBtn.frame = NSRect(x: confirmBtn.frame.minX - 8 - 114, y: 10, width: 114, height: 26)
        root.addSubview(ghostDiffBtn)

        self.view = root
        self.preferredContentSize = NSSize(width: width, height: totalH)
        rebuildRows(width: width)
        updateFooterButtonStates()
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        installKeyMonitorIfNeeded()
    }

    public override func viewWillDisappear() {
        super.viewWillDisappear()
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.view.window?.isVisible == true else { return event }
            if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
                self.confirmClicked()
                return nil
            }
            if event.keyCode == 53 { // Escape
                self.onCancel()
                return nil
            }
            return event
        }
    }

    private func rebuildRows(width: CGFloat) {
        let theme = AppState.shared.resolvedTheme
        let rowH: CGFloat = 54
        listDoc.subviews.forEach { $0.removeFromSuperview() }

        for (idx, item) in suggestions.enumerated() {
            let y = CGFloat(idx) * rowH
            let row = FlippedPopoverDocView(frame: NSRect(x: 0, y: y, width: width, height: rowH))

            let checkBtn = GotooPillButton(
                title: "",
                symbol: item.isSelected ? "checkmark" : nil,
                style: item.isSelected ? .accent : .neutral,
                compactIconOnly: true,
                tooltip: item.isSelected ? "取消勾选此项" : "勾选此项"
            )
            checkBtn.symbolPointSize = 9.5
            checkBtn.cornerRadius = 5
            checkBtn.frame = NSRect(x: 14, y: 17, width: 20, height: 20)
            checkBtn.tag = idx
            checkBtn.target = self
            checkBtn.action = #selector(toggleRowClicked(_:))
            row.addSubview(checkBtn)

            let iconView = NSImageView(frame: NSRect(x: 42, y: 15, width: 24, height: 24))
            iconView.imageScaling = .scaleProportionallyUpOrDown
            iconView.image = ThumbnailService.shared.immediateIcon(for: item.entry, size: 24)
            row.addSubview(iconView)

            let pickBtn = GotooPillButton(title: "改选…", style: .neutral, tooltip: "手动选择目标文件夹")
            pickBtn.font = DesignTokens.fontSmall(10.5)
            pickBtn.cornerRadius = 6
            pickBtn.horizontalPadding = 8
            pickBtn.verticalPadding = 2
            pickBtn.frame = NSRect(x: width - 14 - 54, y: 15, width: 54, height: 24)
            pickBtn.tag = idx
            pickBtn.target = self
            pickBtn.action = #selector(pickCustomFolderClicked(_:))
            row.addSubview(pickBtn)

            let textW = max(120, pickBtn.frame.minX - 74 - 10)
            let titleLbl = NSTextField(labelWithString: "\(item.entry.name)  →  \(item.displayDestinationPath)")
            titleLbl.font = DesignTokens.fontBody(12)
            titleLbl.textColor = item.isSelected ? theme.inkPrimary : theme.inkTertiary
            titleLbl.lineBreakMode = .byTruncatingMiddle
            titleLbl.frame = NSRect(x: 74, y: 8, width: textW, height: 17)
            row.addSubview(titleLbl)

            let subLbl = NSTextField(labelWithString: "\(item.categoryName) · \(item.rationale)")
            subLbl.font = DesignTokens.fontSmall(10.5)
            subLbl.textColor = theme.inkTertiary
            subLbl.lineBreakMode = .byTruncatingTail
            subLbl.frame = NSRect(x: 74, y: 29, width: textW, height: 15)
            row.addSubview(subLbl)

            if idx < suggestions.count - 1 {
                let sep = HairlineView(frame: NSRect(x: 14, y: rowH - 0.5, width: width - 28, height: 0.5))
                sep.lineColor = theme.hairline.scalingAlpha(by: 0.65)
                row.addSubview(sep)
            }
            listDoc.addSubview(row)
        }

        let docH = max(scrollView.bounds.height, CGFloat(suggestions.count) * rowH)
        listDoc.frame = NSRect(x: 0, y: 0, width: width, height: docH)
    }

    private func updateFooterButtonStates() {
        let selected = suggestions.filter(\.isSelected)
        confirmBtn.isEnabled = !selected.isEmpty
        ghostDiffBtn.isEnabled = selected.contains(where: { !$0.isInstallAction })
    }

    @objc private func toggleRowClicked(_ sender: NSButton) {
        let idx = sender.tag
        guard suggestions.indices.contains(idx) else { return }
        suggestions[idx].isSelected.toggle()
        rebuildRows(width: view.bounds.width)
        updateFooterButtonStates()
    }

    @objc private func pickCustomFolderClicked(_ sender: NSButton) {
        let idx = sender.tag
        guard suggestions.indices.contains(idx) else { return }
        let panel = NSOpenPanel()
        panel.title = "为「\(suggestions[idx].entry.name)」选择目标文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = suggestions[idx].effectiveDestinationDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        suggestions[idx].customDestinationDirectory = url.standardizedFileURL
        suggestions[idx].isSelected = true
        rebuildRows(width: view.bounds.width)
        updateFooterButtonStates()
    }

    @objc private func confirmClicked() {
        let selected = suggestions.filter(\.isSelected)
        guard !selected.isEmpty else { return }
        onConfirm(selected)
    }

    @objc private func ghostDiffClicked() {
        let selected = suggestions.filter(\.isSelected)
        guard !selected.isEmpty else { return }
        onOpenGhostDiff(selected)
    }
}

private final class FlippedPopoverDocView: NSView {
    override var isFlipped: Bool { true }
}
