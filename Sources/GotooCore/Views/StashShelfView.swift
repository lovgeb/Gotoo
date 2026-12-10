import AppKit

/// 底部暂存架（Stash Shelf）：跨目录收集文件，一键复制/移动/打包/重命名到当前目标目录。
@MainActor
public final class StashShelfView: NSView {

    public var onCopyHere: (() -> Void)?
    public var onMoveHere: (() -> Void)?
    public var onCompress: (() -> Void)?
    public var onBatchRename: (() -> Void)?
    public var onCalculateHash: (() -> Void)?
    public var onShare: ((NSView) -> Void)?
    public var onPasteClipboard: (() -> Void)?
    public var onClear: (() -> Void)?
    public var onRemoveItem: ((String) -> Void)?
    public var onDropURLs: (([URL]) -> Void)?

    private let cardContainer = BackgroundView(frame: .zero)
    private let titleLabel = NSTextField(labelWithString: "暂存架")
    private let scrollView = GotooScrollView()
    private let stackView = NSStackView()
    private let emptyHint = NSTextField(labelWithString: "拖拽文件到此处，或右键「添加到暂存架」，跨目录统一处理")

    private let pasteClipBtn = GotooPillButton(title: "", symbol: "doc.on.clipboard", style: .neutral, compactIconOnly: true, tooltip: "粘贴剪贴板文件或图片到暂存架")
    private let renameBtn = GotooPillButton(title: "", symbol: "textformat.abc", style: .neutral, compactIconOnly: true, tooltip: "批量重命名暂存项目")
    private let hashBtn = GotooPillButton(title: "", symbol: "number.square", style: .neutral, compactIconOnly: true, tooltip: "计算首个暂存文件哈希值")
    private let shareBtn = GotooPillButton(title: "", symbol: "square.and.arrow.up", style: .neutral, compactIconOnly: true, tooltip: "通过系统共享菜单发送暂存项目")
    private let copyHereBtn = GotooPillButton(title: "复制到此处", symbol: "doc.on.doc", style: .neutral)
    private let moveHereBtn = GotooPillButton(title: "移动到此处", symbol: "arrow.right.doc.on.clipboard", style: .neutral)
    private let compressBtn = GotooPillButton(title: "打包", symbol: "archivebox", style: .neutral)
    private let clearBtn = GotooPillButton(title: "清空", style: .ghost)

    private var entries: [FileEntry] = []
    private var isDropHighlighted = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = false
        registerForDraggedTypes([.fileURL])

        cardContainer.cornerRadius = DesignTokens.paneCornerRadius
        cardContainer.borderWidth = 0.75
        addSubview(cardContainer)

        titleLabel.font = DesignTokens.fontSection(11)
        emptyHint.font = DesignTokens.fontSmall(11)

        stackView.orientation = .horizontal
        stackView.spacing = 6
        stackView.alignment = .centerY

        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.drawsBackground = false
        scrollView.documentView = stackView

        for btn in [copyHereBtn, moveHereBtn, compressBtn, clearBtn, renameBtn, hashBtn, shareBtn, pasteClipBtn] {
            btn.font = DesignTokens.fontMedium(11)
            btn.cornerRadius = 6
            btn.horizontalPadding = btn === pasteClipBtn || btn === renameBtn || btn === hashBtn || btn === shareBtn ? 5 : 8
            btn.verticalPadding = 3
            btn.target = self
        }
        copyHereBtn.action = #selector(actCopyHere)
        moveHereBtn.action = #selector(actMoveHere)
        compressBtn.action = #selector(actCompress)
        clearBtn.action = #selector(actClear)
        pasteClipBtn.action = #selector(actPasteClipboard)
        renameBtn.action = #selector(actRename)
        hashBtn.action = #selector(actHash)
        shareBtn.action = #selector(actShare)

        for v: NSView in [titleLabel, scrollView, emptyHint, pasteClipBtn, renameBtn, hashBtn, shareBtn, copyHereBtn, moveHereBtn, compressBtn, clearBtn] {
            cardContainer.addSubview(v)
        }
        applyTheme()
        setEntries([])
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        cardContainer.backgroundColor = isDropHighlighted
            ? theme.accent.withAlphaComponent(0.08)
            : theme.surfaceBackground
        cardContainer.borderColor = isDropHighlighted ? theme.accent : theme.paneBorderOuter
        cardContainer.borderWidth = isDropHighlighted ? 1.8 : 0.75
        titleLabel.textColor = theme.inkSecondary
        emptyHint.textColor = theme.inkTertiary
        scrollView.applyThemeToScrollers()
        for btn in [copyHereBtn, moveHereBtn, compressBtn, clearBtn, pasteClipBtn, renameBtn, hashBtn, shareBtn] {
            btn.needsDisplay = true
        }
        needsDisplay = true
    }

    public override func layout() {
        super.layout()
        let cardFrame = NSRect(x: 8, y: 2, width: max(120, bounds.width - 8 - DesignTokens.windowEdgeMargin), height: max(36, bounds.height - 4))
        cardContainer.frame = cardFrame
        let w = cardFrame.width
        let h = cardFrame.height
        titleLabel.frame = NSRect(x: 12, y: (h - 14) / 2, width: 46, height: 14)

        let secondaryButtons: [GotooPillButton] = [shareBtn, hashBtn, renameBtn, pasteClipBtn]
        let showSecondary = w >= 580
        for btn in secondaryButtons {
            btn.isHidden = !showSecondary
        }

        var rx = w - 10
        let buttons: [(GotooPillButton, CGFloat)] = showSecondary
            ? [
                (clearBtn, 46),
                (shareBtn, 26),
                (hashBtn, 26),
                (renameBtn, 32),
                (compressBtn, 56),
                (moveHereBtn, 90),
                (copyHereBtn, 90),
                (pasteClipBtn, 26),
            ]
            : [
                (clearBtn, 46),
                (compressBtn, 56),
                (moveHereBtn, 90),
                (copyHereBtn, 90),
            ]
        for (btn, bw) in buttons {
            rx -= bw
            btn.frame = NSRect(x: rx, y: (h - 24) / 2, width: bw, height: 24)
            rx -= 5
        }

        let contentX: CGFloat = 62
        let contentW = max(80, rx - contentX - 6)
        scrollView.frame = NSRect(x: contentX, y: 6, width: contentW, height: h - 12)
        emptyHint.frame = NSRect(x: contentX + 4, y: (h - 15) / 2, width: contentW - 8, height: 15)
        stackView.frame = NSRect(x: 0, y: 0, width: max(contentW, stackView.fittingSize.width), height: h - 12)
    }

    public func setEntries(_ items: [FileEntry]) {
        entries = items
        stackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        emptyHint.isHidden = !items.isEmpty
        let hasItems = !items.isEmpty
        copyHereBtn.isEnabled = hasItems
        moveHereBtn.isEnabled = hasItems
        compressBtn.isEnabled = hasItems
        renameBtn.isEnabled = hasItems
        hashBtn.isEnabled = hasItems
        shareBtn.isEnabled = hasItems
        clearBtn.isEnabled = hasItems
        pasteClipBtn.isEnabled = true

        for entry in items {
            let chip = StashChipView(entry: entry)
            chip.onRemove = { [weak self] id in self?.onRemoveItem?(id) }
            stackView.addArrangedSubview(chip)
        }
        needsLayout = true
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        validateStashDrop(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        validateStashDrop(sender)
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        setDropHighlighted(false)
    }

    public override func draggingEnded(_ sender: any NSDraggingInfo) {
        setDropHighlighted(false)
    }

    public override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        setDropHighlighted(false)
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { setDropHighlighted(false) }
        let urls = FileDragDrop.fileURLs(from: sender)
        guard !urls.isEmpty else {
            return false
        }
        onDropURLs?(urls)
        return true
    }

    private func validateStashDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = FileDragDrop.fileURLs(from: sender)
        let valid = !urls.isEmpty
        setDropHighlighted(valid)
        return valid ? .copy : []
    }

    private func setDropHighlighted(_ highlighted: Bool) {
        guard isDropHighlighted != highlighted else { return }
        isDropHighlighted = highlighted
        let theme = AppState.shared.resolvedTheme
        cardContainer.backgroundColor = highlighted
            ? theme.accent.withAlphaComponent(0.08)
            : theme.surfaceBackground
        cardContainer.borderColor = highlighted ? theme.accent : theme.paneBorderOuter
        cardContainer.borderWidth = highlighted ? 1.8 : 0.75
    }

    @objc private func actCopyHere() { onCopyHere?() }
    @objc private func actMoveHere() { onMoveHere?() }
    @objc private func actCompress() { onCompress?() }
    @objc private func actClear() { onClear?() }
    @objc private func actPasteClipboard() { onPasteClipboard?() }
    @objc private func actRename() { onBatchRename?() }
    @objc private func actHash() { onCalculateHash?() }
    @objc private func actShare() { onShare?(shareBtn) }
}

@MainActor
private final class StashChipView: NSView, NSDraggingSource {
    private let entry: FileEntry
    var onRemove: ((String) -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let closeBtn = GotooPillButton(title: "", symbol: "xmark", style: .ghost, compactIconOnly: true, tooltip: "从暂存架移除")
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false

    init(entry: FileEntry) {
        self.entry = entry
        super.init(frame: .zero)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        let theme = AppState.shared.resolvedTheme
        iconView.image = ThumbnailService.shared.immediateIcon(for: entry, size: 14)
        titleLabel.stringValue = entry.name
        titleLabel.font = DesignTokens.fontSmall(11)
        titleLabel.textColor = theme.inkPrimary
        titleLabel.lineBreakMode = .byTruncatingMiddle

        closeBtn.symbolPointSize = 9
        closeBtn.horizontalPadding = 3
        closeBtn.target = self
        closeBtn.action = #selector(removeSelf)

        for v: NSView in [iconView, titleLabel, closeBtn] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            widthAnchor.constraint(lessThanOrEqualToConstant: 170),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeBtn.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
            closeBtn.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            closeBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeBtn.widthAnchor.constraint(equalToConstant: 16),
        ])
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: DesignTokens.radiusControl, yRadius: DesignTokens.radiusControl)
        theme.surfaceRaised.setFill()
        path.fill()
        theme.hairline.setStroke()
        path.lineWidth = 0.5
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if closeBtn.frame.contains(pt) {
            mouseDownPoint = nil
            super.mouseDown(with: event)
            return
        }
        mouseDownPoint = pt
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint, !entry.isRemote else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard hypot(pt.x - start.x, pt.y - start.y) >= 4 else { return }
        didStartDrag = true
        let item = NSDraggingItem(pasteboardWriter: entry.url as NSURL)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            let snapshot = NSImage(size: bounds.size)
            snapshot.addRepresentation(rep)
            item.setDraggingFrame(bounds, contents: snapshot)
        } else {
            let icon = ThumbnailService.shared.immediateIcon(for: entry, size: 18)
            item.setDraggingFrame(NSRect(x: 4, y: 4, width: 18, height: 18), contents: icon)
        }
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
        didStartDrag = false
        super.mouseUp(with: event)
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? FileDragDrop.localSourceOperationMask : FileDragDrop.externalSourceOperationMask
    }

    @objc private func removeSelf() {
        onRemove?(entry.id)
    }
}
