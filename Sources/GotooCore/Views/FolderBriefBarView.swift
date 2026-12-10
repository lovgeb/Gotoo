import AppKit
import GotooAI

/// 克制的单行 Living Folder Brief 摘要条：嵌入浏览器顶部，惰性显示目录构成与重复提示。
@MainActor
public final class FolderBriefBarView: NSView {

    public var onOrganizeClicked: (() -> Void)?
    public var onDedupeClicked: (() -> Void)?
    public var onDismissClicked: (() -> Void)?

    private let iconView = NSImageView()
    private let summaryLabel = NSTextField(labelWithString: "")
    private let organizeBtn = GotooPillButton(title: "AI 整理", style: .neutral)
    private let dedupeBtn = GotooPillButton(title: "去重", style: .neutral)
    private let closeBtn = GotooPillButton(title: "", symbol: "xmark", style: .ghost, compactIconOnly: true, tooltip: "收起")
    private let bottomHairline = HairlineView(frame: .zero)

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true

        iconView.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "目录简报")
        iconView.imageScaling = .scaleProportionallyUpOrDown

        summaryLabel.font = DesignTokens.fontSmall(11.5)
        summaryLabel.lineBreakMode = .byTruncatingTail

        for (b, sel) in [
            (organizeBtn, #selector(actOrganize)),
            (dedupeBtn, #selector(actDedupe)),
            (closeBtn, #selector(actClose)),
        ] {
            b.font = DesignTokens.fontMicro(10)
            b.cornerRadius = 5
            b.horizontalPadding = 7
            b.verticalPadding = 2
            b.target = self
            b.action = sel
        }
        closeBtn.symbolPointSize = 9.5
        closeBtn.horizontalPadding = 4

        for v: NSView in [iconView, summaryLabel, organizeBtn, dedupeBtn, closeBtn, bottomHairline] {
            addSubview(v)
        }
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        let left = DesignTokens.listPillInset + DesignTokens.listInnerPadding
        bottomHairline.frame = NSRect(x: 0, y: 0, width: w, height: 0.5)
        iconView.frame = NSRect(x: left, y: (h - 13) / 2, width: 13, height: 13)
        closeBtn.frame = NSRect(x: w - 28, y: (h - 18) / 2, width: 18, height: 18)
        let labelX = left + 13 + 6
        if dedupeBtn.isHidden {
            organizeBtn.frame = NSRect(x: w - 90, y: (h - 18) / 2, width: 56, height: 18)
            summaryLabel.frame = NSRect(x: labelX, y: (h - 15) / 2, width: max(40, organizeBtn.frame.minX - labelX - 8), height: 15)
        } else {
            dedupeBtn.frame = NSRect(x: w - 76, y: (h - 18) / 2, width: 42, height: 18)
            organizeBtn.frame = NSRect(x: dedupeBtn.frame.minX - 62, y: (h - 18) / 2, width: 56, height: 18)
            summaryLabel.frame = NSRect(x: labelX, y: (h - 15) / 2, width: max(40, organizeBtn.frame.minX - labelX - 8), height: 15)
        }
    }

    public func update(brief: FolderBrief?) {
        guard let brief else {
            summaryLabel.stringValue = ""
            return
        }
        summaryLabel.stringValue = brief.summaryText
        dedupeBtn.isHidden = brief.visualDuplicateHintCount == 0
        needsLayout = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.surfaceBackground.cgColor
        iconView.contentTintColor = theme.accent
        summaryLabel.textColor = theme.inkSecondary
        closeBtn.needsDisplay = true
        organizeBtn.needsDisplay = true
        dedupeBtn.needsDisplay = true
        bottomHairline.lineColor = theme.hairline
        needsDisplay = true
    }

    @objc private func actOrganize() { onOrganizeClicked?() }
    @objc private func actDedupe() { onDedupeClicked?() }
    @objc private func actClose() { onDismissClicked?() }
}
