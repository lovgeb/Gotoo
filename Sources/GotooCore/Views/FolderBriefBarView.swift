import AppKit
import GotooAI

/// 克制的单行 Living Folder Brief 摘要条：嵌入浏览器底部，惰性显示目录构成与重复提示。
@MainActor
public final class FolderBriefBarView: NSView {

    public var onOrganizeClicked: (() -> Void)?
    public var onDedupeClicked: (() -> Void)?
    public var onDismissClicked: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    private var lastAnnouncedBriefSignature: String?

    private let iconView = GotooCenteredSymbolView(
        symbol: "sparkles",
        pointSize: 12,
        weight: .medium,
        accessibilityLabel: "目录简报"
    )
    private let summaryLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11.5),
        lineBreakMode: .byTruncatingTail
    )
    private let organizeBtn = GotooPillButton(title: "AI 整理", style: .ghost)
    private let dedupeBtn = GotooPillButton(title: "去重", style: .ghost)
    private let closeBtn = GotooPillButton(title: "", symbol: "xmark", style: .ghost, compactIconOnly: true, tooltip: "收起")
    private let topHairline = HairlineView(frame: .zero)
    public private(set) var typographyTier: TypographyTier = .standard

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        let scale = DesignTokens.typography(for: tier)
        summaryLabel.font = scale.listMetaFont
        for b in [organizeBtn, dedupeBtn, closeBtn] {
            b.font = scale.microFont
            b.needsDisplay = true
        }
        needsLayout = true
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true

        for (b, sel) in [
            (organizeBtn, #selector(actOrganize)),
            (dedupeBtn, #selector(actDedupe)),
            (closeBtn, #selector(actClose)),
        ] {
            b.font = DesignTokens.fontMicro(10)
            b.cornerRadius = DesignTokens.radiusControl
            b.horizontalPadding = 7
            b.verticalPadding = 2
            b.target = self
            b.action = sel
        }
        closeBtn.symbolPointSize = 9.5
        closeBtn.horizontalPadding = 4

        for v: NSView in [iconView, summaryLabel, organizeBtn, dedupeBtn, closeBtn, topHairline] {
            addSubview(v)
        }
        applyTheme()
        refreshShortcutTooltips()
    }

    public func refreshShortcutTooltips() {
        organizeBtn.toolTip = GotooTooltipController.tooltipText("AI 整理当前目录", action: .aiOrganize)
        dedupeBtn.toolTip = GotooTooltipController.tooltipText("视觉与字节去重", action: .aiDedupe)
        closeBtn.toolTip = "收起目录简报"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        let left = DesignTokens.listPillInset + DesignTokens.listInnerPadding
        topHairline.frame = NSRect(x: 0, y: max(0, h - 0.5), width: w, height: 0.5)
        iconView.frame = NSRect(x: left, y: 0, width: 14, height: h)
        let btnY = round(((h - 20) / 2) * 2) / 2
        closeBtn.frame = NSRect(x: w - 30, y: btnY, width: 20, height: 20)
        let labelX = left + 14 + 6
        if dedupeBtn.isHidden {
            organizeBtn.frame = NSRect(x: w - 94, y: btnY, width: 58, height: 20)
            summaryLabel.frame = NSRect(x: labelX, y: 0, width: max(40, organizeBtn.frame.minX - labelX - 8), height: h)
        } else {
            dedupeBtn.frame = NSRect(x: w - 78, y: btnY, width: 44, height: 20)
            organizeBtn.frame = NSRect(x: dedupeBtn.frame.minX - 64, y: btnY, width: 58, height: 20)
            summaryLabel.frame = NSRect(x: labelX, y: 0, width: max(40, organizeBtn.frame.minX - labelX - 8), height: h)
        }
    }

    public func update(brief: FolderBrief?) {
        guard let brief else {
            summaryLabel.stringValue = ""
            lastAnnouncedBriefSignature = nil
            return
        }
        summaryLabel.stringValue = brief.summaryText
        dedupeBtn.isHidden = brief.visualDuplicateHintCount == 0
        needsLayout = true

        let trimmed = brief.summaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastAnnouncedBriefSignature = nil
            return
        }
        let announcement: String
        if !dedupeBtn.isHidden {
            announcement = "\(trimmed)，发现 \(brief.visualDuplicateHintCount) 组重复项"
        } else {
            announcement = trimmed
        }
        guard announcement != lastAnnouncedBriefSignature else { return }
        lastAnnouncedBriefSignature = announcement
        announcementService.announce(
            announcement,
            priority: .low,
            channel: .folderBrief,
            element: window
        )
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.canvasBackground.cgColor
        iconView.tintColor = theme.inkSecondary
        summaryLabel.textColor = theme.inkSecondary
        closeBtn.needsDisplay = true
        organizeBtn.needsDisplay = true
        dedupeBtn.needsDisplay = true
        topHairline.lineColor = theme.hairline
        needsDisplay = true
    }

    @objc private func actOrganize() { onOrganizeClicked?() }
    @objc private func actDedupe() { onDedupeClicked?() }
    @objc private func actClose() { onDismissClicked?() }
}
