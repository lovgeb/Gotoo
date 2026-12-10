import AppKit
import Quartz

/// 右侧预览与检查器面板（QuickLook + 文本/代码内联预览 + 图像尺寸/POSIX权限 + Finder 标签 + 异步文件夹大小 + 多选摘要）。
@MainActor
public final class PreviewPanelView: NSView {

    public var onOpenEntry: ((FileEntry) -> Void)?
    public var onQuickLook: (() -> Void)?
    public var onCalculateHash: ((FileEntry) -> Void)?
    public var onShowInfo: ((FileEntry) -> Void)?
    public var onSetTag: (([FileEntry], String?) -> Void)?
    public var onBatchRename: (([FileEntry]) -> Void)?
    public var onCompress: (([FileEntry]) -> Void)?
    public var onFindSimilar: ((FileEntry) -> Void)?
    public var onDownloadForPreview: ((FileEntry) -> Void)?

    private var currentEntries: [FileEntry] = []
    private var sizeToken = UUID()
    nonisolated(unsafe) private var sizeCancellationToken: CancellationToken?

    private let shadowHost = ShadowCardHostView(frame: .zero)
    private let cardContainer = InnerRimCardView(frame: .zero)
    private let headerIcon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "检查器")
    private let subtitleLabel = NSTextField(labelWithString: "未选择项目")
    private let quickLookContainer = BackgroundView(frame: .zero)
    private var quickLook: QLPreviewView?
    private let fallbackImageView = NSImageView()
    private let emptyPreviewBox = NSView(frame: .zero)
    private let emptyPreviewIcon = NSImageView()
    private let emptyPreviewLabel = NSTextField(labelWithString: "选择项目以预览")
    private let lazyPreviewBox = NSView(frame: .zero)
    private let lazyCloudIcon = NSImageView()
    private let lazyStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let downloadPreviewBtn = GotooPillButton(title: "下载并预览 (≤ 8 MB)", symbol: "icloud.and.arrow.down", style: .accent)

    // 内联文本/代码片段预览卡
    private let codeCard = BackgroundView(frame: .zero)
    private let codeHeaderLabel = NSTextField(labelWithString: "")
    private let codeScroll = GotooScrollView(frame: .zero)
    private let codeBottomFade = BottomFadeScrimView(frame: .zero)
    private let codeDocView = FlippedCodeDocView(frame: .zero)
    private let codeLabel = NSTextField(wrappingLabelWithString: "")

    private let metaCard = BackgroundView(frame: .zero)
    private let kindRow = MetaRowView(key: "类型")
    private let tagsRow = MetaRowView(key: "标签")
    private let sizeRow = MetaRowView(key: "大小")
    private let availabilityRow = MetaRowView(key: "可用性")
    private let sizeOnDiskRow = MetaRowView(key: "占用空间")
    private let dimsRow = MetaRowView(key: "尺寸")
    private let permRow = MetaRowView(key: "权限")
    private let modifiedRow = MetaRowView(key: "修改时间")
    private let createdRow = MetaRowView(key: "创建时间")
    private let pathRow = MetaRowView(key: "路径")

    private let tagBar = NSStackView()
    private var dotButtons: [(button: GotooHoverButton, color: NSColor)] = []
    private let clearTagBtn = GotooPillButton(title: "清除", style: .ghost, tooltip: "清除标签")
    private let actionBar = NSStackView()
    private let openBtn = GotooPillButton(title: "打开", symbol: "arrow.up.forward.square", style: .neutral, tooltip: "打开 (⌘O)")
    private let qlBtn = GotooPillButton(title: "预览", symbol: "eye", style: .neutral, tooltip: "快速查看 (Space)")
    private let infoBtn = GotooPillButton(title: "", symbol: "info.circle", style: .neutral, compactIconOnly: true, tooltip: "简介 (⌘I)")
    private let hashBtn = GotooPillButton(title: "", symbol: "number", style: .neutral, compactIconOnly: true, tooltip: "哈希 (⌥⌘H)")
    private let similarBtn = GotooPillButton(title: "", symbol: "sparkles", style: .neutral, compactIconOnly: true, tooltip: "查找相似文件")
    private var actionIconWidthConstraints: [NSLayoutConstraint] = []
    private var openQlEqualWidthConstraint: NSLayoutConstraint?
    private var quickLookTopWithHeaderConstraint: NSLayoutConstraint?
    private var quickLookTopNoHeaderConstraint: NSLayoutConstraint?
    private var isCompactInspector = false

    public var isCompactInspectorMode: Bool { isCompactInspector }
    public var isHeaderVisible: Bool { !headerIcon.isHidden && !titleLabel.isHidden && !subtitleLabel.isHidden }
    public var isActionBarCompactIconOnly: Bool { openBtn.compactIconOnly }
    public var tagBarFittingMaxX: CGFloat { tagBar.frame.maxX }
    public var cardContainerWidth: CGFloat { cardContainer.bounds.width }
    public var innerRimFrame: NSRect { cardContainer.innerRimLayer.frame }
    public var cardContainerBounds: NSRect { cardContainer.bounds }

    /// 无头截图模式禁用 QLPreviewView 渲染避免系统沙盒/WindowServer 挂起，改用高分缩略图与文本代码预览。
    public var disableLiveQuickLookView: Bool = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
        sizeCancellationToken?.cancel()
    }

    private func setup() {
        wantsLayer = true
        clipsToBounds = false

        shadowHost.cornerRadius = DesignTokens.paneCornerRadius
        shadowHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shadowHost)

        cardContainer.cornerRadius = DesignTokens.paneCornerRadius
        cardContainer.translatesAutoresizingMaskIntoConstraints = false
        shadowHost.addSubview(cardContainer)

        headerIcon.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.font = DesignTokens.fontTitle(14)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.font = DesignTokens.fontSmall(11)
        subtitleLabel.lineBreakMode = .byTruncatingTail

        quickLookContainer.cornerRadius = DesignTokens.radiusPanel
        quickLookContainer.borderWidth = 0.5

        fallbackImageView.imageScaling = .scaleProportionallyUpOrDown
        fallbackImageView.translatesAutoresizingMaskIntoConstraints = false
        quickLookContainer.addSubview(fallbackImageView)

        emptyPreviewBox.translatesAutoresizingMaskIntoConstraints = false
        emptyPreviewIcon.image = NSImage(systemSymbolName: "doc.text.magnifyingglass", accessibilityDescription: "未选择项目")
        emptyPreviewIcon.imageScaling = .scaleProportionallyUpOrDown
        emptyPreviewIcon.translatesAutoresizingMaskIntoConstraints = false
        emptyPreviewLabel.alignment = .center
        emptyPreviewLabel.font = DesignTokens.fontSmall(11.5)
        emptyPreviewLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyPreviewBox.addSubview(emptyPreviewIcon)
        emptyPreviewBox.addSubview(emptyPreviewLabel)
        quickLookContainer.addSubview(emptyPreviewBox)

        lazyPreviewBox.isHidden = true
        lazyPreviewBox.translatesAutoresizingMaskIntoConstraints = false
        lazyCloudIcon.image = NSImage(systemSymbolName: "icloud.and.arrow.down", accessibilityDescription: "云端文件")
        lazyCloudIcon.imageScaling = .scaleProportionallyUpOrDown
        lazyCloudIcon.translatesAutoresizingMaskIntoConstraints = false

        lazyStatusLabel.alignment = .center
        lazyStatusLabel.font = DesignTokens.fontSmall(11.5)
        lazyStatusLabel.translatesAutoresizingMaskIntoConstraints = false

        downloadPreviewBtn.font = DesignTokens.fontSmall(11.5)
        downloadPreviewBtn.cornerRadius = 7
        downloadPreviewBtn.horizontalPadding = 12
        downloadPreviewBtn.verticalPadding = 5
        downloadPreviewBtn.target = self
        downloadPreviewBtn.action = #selector(actDownloadForPreview)
        downloadPreviewBtn.translatesAutoresizingMaskIntoConstraints = false

        lazyPreviewBox.addSubview(lazyCloudIcon)
        lazyPreviewBox.addSubview(lazyStatusLabel)
        lazyPreviewBox.addSubview(downloadPreviewBtn)
        quickLookContainer.addSubview(lazyPreviewBox)

        codeCard.cornerRadius = DesignTokens.radiusPanel
        codeCard.borderWidth = 0.5
        codeCard.isHidden = true
        codeCard.translatesAutoresizingMaskIntoConstraints = false
        codeHeaderLabel.font = DesignTokens.fontMicro(10)
        codeHeaderLabel.translatesAutoresizingMaskIntoConstraints = false

        codeLabel.isEditable = false
        codeLabel.isSelectable = true
        codeLabel.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        codeLabel.lineBreakMode = .byWordWrapping
        codeLabel.translatesAutoresizingMaskIntoConstraints = false
        codeDocView.addSubview(codeLabel)

        codeScroll.documentView = codeDocView
        codeScroll.hasVerticalScroller = true
        codeScroll.drawsBackground = false
        codeScroll.borderType = .noBorder
        codeScroll.contentView.postsBoundsChangedNotifications = true
        codeScroll.translatesAutoresizingMaskIntoConstraints = false
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleCodeScrollChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: codeScroll.contentView
        )

        codeBottomFade.isHidden = true
        codeBottomFade.translatesAutoresizingMaskIntoConstraints = false

        codeCard.addSubview(codeHeaderLabel)
        codeCard.addSubview(codeScroll)
        codeCard.addSubview(codeBottomFade)
        quickLookContainer.addSubview(codeCard)

        NSLayoutConstraint.activate([
            fallbackImageView.centerXAnchor.constraint(equalTo: quickLookContainer.centerXAnchor),
            fallbackImageView.centerYAnchor.constraint(equalTo: quickLookContainer.centerYAnchor),
            fallbackImageView.widthAnchor.constraint(lessThanOrEqualTo: quickLookContainer.widthAnchor, constant: -24),
            fallbackImageView.heightAnchor.constraint(lessThanOrEqualTo: quickLookContainer.heightAnchor, constant: -24),

            emptyPreviewBox.topAnchor.constraint(equalTo: quickLookContainer.topAnchor),
            emptyPreviewBox.leadingAnchor.constraint(equalTo: quickLookContainer.leadingAnchor),
            emptyPreviewBox.trailingAnchor.constraint(equalTo: quickLookContainer.trailingAnchor),
            emptyPreviewBox.bottomAnchor.constraint(equalTo: quickLookContainer.bottomAnchor),

            emptyPreviewIcon.centerXAnchor.constraint(equalTo: emptyPreviewBox.centerXAnchor),
            emptyPreviewIcon.centerYAnchor.constraint(equalTo: emptyPreviewBox.centerYAnchor, constant: -12),
            emptyPreviewIcon.widthAnchor.constraint(equalToConstant: 26),
            emptyPreviewIcon.heightAnchor.constraint(equalToConstant: 26),

            emptyPreviewLabel.topAnchor.constraint(equalTo: emptyPreviewIcon.bottomAnchor, constant: 8),
            emptyPreviewLabel.leadingAnchor.constraint(greaterThanOrEqualTo: emptyPreviewBox.leadingAnchor, constant: 12),
            emptyPreviewLabel.trailingAnchor.constraint(lessThanOrEqualTo: emptyPreviewBox.trailingAnchor, constant: -12),
            emptyPreviewLabel.centerXAnchor.constraint(equalTo: emptyPreviewBox.centerXAnchor),

            lazyPreviewBox.topAnchor.constraint(equalTo: quickLookContainer.topAnchor),
            lazyPreviewBox.leadingAnchor.constraint(equalTo: quickLookContainer.leadingAnchor),
            lazyPreviewBox.trailingAnchor.constraint(equalTo: quickLookContainer.trailingAnchor),
            lazyPreviewBox.bottomAnchor.constraint(equalTo: quickLookContainer.bottomAnchor),

            lazyCloudIcon.centerXAnchor.constraint(equalTo: lazyPreviewBox.centerXAnchor),
            lazyCloudIcon.centerYAnchor.constraint(equalTo: lazyPreviewBox.centerYAnchor, constant: -26),
            lazyCloudIcon.widthAnchor.constraint(equalToConstant: 32),
            lazyCloudIcon.heightAnchor.constraint(equalToConstant: 32),

            lazyStatusLabel.topAnchor.constraint(equalTo: lazyCloudIcon.bottomAnchor, constant: 8),
            lazyStatusLabel.leadingAnchor.constraint(equalTo: lazyPreviewBox.leadingAnchor, constant: 14),
            lazyStatusLabel.trailingAnchor.constraint(equalTo: lazyPreviewBox.trailingAnchor, constant: -14),

            downloadPreviewBtn.topAnchor.constraint(equalTo: lazyStatusLabel.bottomAnchor, constant: 10),
            downloadPreviewBtn.centerXAnchor.constraint(equalTo: lazyPreviewBox.centerXAnchor),

            codeCard.topAnchor.constraint(equalTo: quickLookContainer.topAnchor),
            codeCard.leadingAnchor.constraint(equalTo: quickLookContainer.leadingAnchor),
            codeCard.trailingAnchor.constraint(equalTo: quickLookContainer.trailingAnchor),
            codeCard.bottomAnchor.constraint(equalTo: quickLookContainer.bottomAnchor),

            codeHeaderLabel.topAnchor.constraint(equalTo: codeCard.topAnchor, constant: 6),
            codeHeaderLabel.leadingAnchor.constraint(equalTo: codeCard.leadingAnchor, constant: 10),
            codeHeaderLabel.trailingAnchor.constraint(equalTo: codeCard.trailingAnchor, constant: -10),

            codeScroll.topAnchor.constraint(equalTo: codeHeaderLabel.bottomAnchor, constant: 4),
            codeScroll.leadingAnchor.constraint(equalTo: codeCard.leadingAnchor, constant: 4),
            codeScroll.trailingAnchor.constraint(equalTo: codeCard.trailingAnchor, constant: -4),
            codeScroll.bottomAnchor.constraint(equalTo: codeCard.bottomAnchor, constant: -6),

            codeBottomFade.leadingAnchor.constraint(equalTo: codeScroll.leadingAnchor),
            codeBottomFade.trailingAnchor.constraint(equalTo: codeScroll.trailingAnchor),
            codeBottomFade.bottomAnchor.constraint(equalTo: codeScroll.bottomAnchor),
            codeBottomFade.heightAnchor.constraint(equalToConstant: 12),

            codeLabel.topAnchor.constraint(equalTo: codeDocView.topAnchor, constant: 6),
            codeLabel.leadingAnchor.constraint(equalTo: codeDocView.leadingAnchor, constant: 6),
            codeLabel.trailingAnchor.constraint(equalTo: codeDocView.trailingAnchor, constant: -6),
            codeLabel.bottomAnchor.constraint(equalTo: codeDocView.bottomAnchor, constant: -6),
        ])

        metaCard.cornerRadius = DesignTokens.radiusPanel
        metaCard.borderWidth = 0.5
        tagsRow.isHidden = true
        availabilityRow.isHidden = true
        sizeOnDiskRow.isHidden = true
        dimsRow.isHidden = true
        permRow.isHidden = true
        let metaStack = FullWidthStackView(views: [kindRow, tagsRow, sizeRow, availabilityRow, sizeOnDiskRow, dimsRow, permRow, modifiedRow, createdRow, pathRow])
        metaStack.orientation = .vertical
        metaStack.spacing = 5
        metaStack.alignment = .leading
        metaStack.translatesAutoresizingMaskIntoConstraints = false
        metaCard.addSubview(metaStack)
        NSLayoutConstraint.activate([
            metaStack.topAnchor.constraint(equalTo: metaCard.topAnchor, constant: 10),
            metaStack.leadingAnchor.constraint(equalTo: metaCard.leadingAnchor, constant: 10),
            metaStack.trailingAnchor.constraint(equalTo: metaCard.trailingAnchor, constant: -10),
            metaStack.bottomAnchor.constraint(equalTo: metaCard.bottomAnchor, constant: -10),
        ])

        tagBar.orientation = .horizontal
        tagBar.spacing = 6
        tagBar.alignment = .centerY
        for pair in FileService.standardTagPalette {
            let dotBtn = GotooHoverButton(title: "", target: self, action: #selector(tagClicked(_:)))
            dotBtn.isBordered = false
            dotBtn.toolTip = pair.name
            dotBtn.identifier = NSUserInterfaceItemIdentifier(pair.name)
            dotBtn.image = circleImage(color: pair.color, size: 13)
            dotButtons.append((dotBtn, pair.color))
            tagBar.addArrangedSubview(dotBtn)
        }
        clearTagBtn.font = DesignTokens.fontMicro(10)
        clearTagBtn.cornerRadius = 5
        clearTagBtn.horizontalPadding = 6
        clearTagBtn.verticalPadding = 2
        clearTagBtn.target = self
        clearTagBtn.action = #selector(clearTagsClicked)
        tagBar.addArrangedSubview(clearTagBtn)

        actionBar.orientation = .horizontal
        actionBar.spacing = 5
        actionBar.distribution = .fill
        for (btn, sel) in [
            (openBtn, #selector(actOpen)),
            (qlBtn, #selector(actQuickLook)),
            (infoBtn, #selector(actInfo)),
            (hashBtn, #selector(actHash)),
            (similarBtn, #selector(actSimilar)),
        ] {
            btn.font = DesignTokens.fontMedium(11)
            btn.cornerRadius = 7
            btn.verticalPadding = 4
            btn.target = self
            btn.action = sel
            btn.translatesAutoresizingMaskIntoConstraints = false
            actionBar.addArrangedSubview(btn)
        }
        openBtn.horizontalPadding = 8
        qlBtn.horizontalPadding = 8
        actionIconWidthConstraints = [infoBtn, hashBtn, similarBtn].map { iconBtn in
            iconBtn.horizontalPadding = 6
            iconBtn.symbolPointSize = 11.5
            let w = iconBtn.widthAnchor.constraint(equalToConstant: 28)
            let h = iconBtn.heightAnchor.constraint(equalToConstant: 26)
            NSLayoutConstraint.activate([w, h])
            return w
        }
        let eqWidth = openBtn.widthAnchor.constraint(equalTo: qlBtn.widthAnchor)
        openQlEqualWidthConstraint = eqWidth
        NSLayoutConstraint.activate([
            openBtn.heightAnchor.constraint(equalToConstant: 26),
            qlBtn.heightAnchor.constraint(equalToConstant: 26),
            eqWidth,
        ])

        for v: NSView in [headerIcon, titleLabel, subtitleLabel, quickLookContainer, metaCard, tagBar, actionBar] {
            v.translatesAutoresizingMaskIntoConstraints = false
            cardContainer.addSubview(v)
        }

        let topWithHeader = quickLookContainer.topAnchor.constraint(equalTo: headerIcon.bottomAnchor, constant: 10)
        let topNoHeader = quickLookContainer.topAnchor.constraint(equalTo: cardContainer.topAnchor, constant: 12)
        quickLookTopWithHeaderConstraint = topWithHeader
        quickLookTopNoHeaderConstraint = topNoHeader

        NSLayoutConstraint.activate([
            shadowHost.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            shadowHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            shadowHost.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.windowEdgeMargin),
            shadowHost.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),

            cardContainer.topAnchor.constraint(equalTo: shadowHost.topAnchor),
            cardContainer.leadingAnchor.constraint(equalTo: shadowHost.leadingAnchor),
            cardContainer.trailingAnchor.constraint(equalTo: shadowHost.trailingAnchor),
            cardContainer.bottomAnchor.constraint(equalTo: shadowHost.bottomAnchor),

            headerIcon.topAnchor.constraint(equalTo: cardContainer.topAnchor, constant: 12),
            headerIcon.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            headerIcon.widthAnchor.constraint(equalToConstant: 28),
            headerIcon.heightAnchor.constraint(equalToConstant: 28),

            titleLabel.topAnchor.constraint(equalTo: cardContainer.topAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: headerIcon.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -12),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            topNoHeader,
            quickLookContainer.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            quickLookContainer.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -12),
            quickLookContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 96),

            metaCard.topAnchor.constraint(equalTo: quickLookContainer.bottomAnchor, constant: 10),
            metaCard.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            metaCard.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -12),

            tagBar.topAnchor.constraint(equalTo: metaCard.bottomAnchor, constant: 10),
            tagBar.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            tagBar.trailingAnchor.constraint(lessThanOrEqualTo: cardContainer.trailingAnchor, constant: -12),

            actionBar.topAnchor.constraint(equalTo: tagBar.bottomAnchor, constant: 10),
            actionBar.leadingAnchor.constraint(equalTo: cardContainer.leadingAnchor, constant: 12),
            actionBar.trailingAnchor.constraint(equalTo: cardContainer.trailingAnchor, constant: -12),
            actionBar.bottomAnchor.constraint(equalTo: cardContainer.bottomAnchor, constant: -12),
        ])

        setHeaderVisible(false)
        updateTagBarEnabled(false)
        applyTheme()
    }

    private func setHeaderVisible(_ visible: Bool) {
        headerIcon.isHidden = !visible
        titleLabel.isHidden = !visible
        subtitleLabel.isHidden = !visible
        if visible {
            quickLookTopNoHeaderConstraint?.isActive = false
            quickLookTopWithHeaderConstraint?.isActive = true
        } else {
            quickLookTopWithHeaderConstraint?.isActive = false
            quickLookTopNoHeaderConstraint?.isActive = true
        }
    }

    public override func layout() {
        let cardW = bounds.width > 20 ? max(0, bounds.width - DesignTokens.windowEdgeMargin) : cardContainer.bounds.width
        if cardW > 20 {
            let compact = cardW < 246
            if compact != isCompactInspector {
                isCompactInspector = compact
                applyCompactInspectorMode(compact)
            }
        }
        super.layout()
        syncCodeDocumentSize()
    }

    private func applyCompactInspectorMode(_ compact: Bool) {
        if compact {
            tagBar.spacing = 4
            for pair in dotButtons {
                pair.button.image = circleImage(color: pair.color, size: 11)
            }
            clearTagBtn.symbolName = "xmark"
            clearTagBtn.symbolPointSize = 9.5
            clearTagBtn.compactIconOnly = true
            clearTagBtn.horizontalPadding = 4

            for c in actionIconWidthConstraints { c.isActive = false }
            openQlEqualWidthConstraint?.isActive = false
            actionBar.distribution = .fillEqually
            openBtn.compactIconOnly = true
            openBtn.horizontalPadding = 5
            qlBtn.compactIconOnly = true
            qlBtn.horizontalPadding = 5
            for iconBtn in [infoBtn, hashBtn, similarBtn] {
                iconBtn.horizontalPadding = 5
            }
        } else {
            tagBar.spacing = 6
            for pair in dotButtons {
                pair.button.image = circleImage(color: pair.color, size: 13)
            }
            clearTagBtn.symbolName = nil
            clearTagBtn.compactIconOnly = false
            clearTagBtn.horizontalPadding = 6

            actionBar.distribution = .fill
            for c in actionIconWidthConstraints { c.isActive = true }
            openQlEqualWidthConstraint?.isActive = true
            openBtn.compactIconOnly = false
            openBtn.horizontalPadding = 8
            qlBtn.compactIconOnly = false
            qlBtn.horizontalPadding = 8
            for iconBtn in [infoBtn, hashBtn, similarBtn] {
                iconBtn.horizontalPadding = 6
            }
        }
    }

    private func syncCodeDocumentSize() {
        let w = max(140, codeScroll.contentSize.width > 20 ? codeScroll.contentSize.width : (quickLookContainer.bounds.width - 8))
        codeLabel.preferredMaxLayoutWidth = max(120, w - 12)
        let fitting = codeLabel.fittingSize
        codeDocView.frame = NSRect(x: 0, y: 0, width: w, height: max(codeScroll.contentSize.height, fitting.height + 12))
        updateCodeBottomFade()
    }

    @objc private func handleCodeScrollChanged(_ notification: Notification) {
        updateCodeBottomFade()
    }

    private func updateCodeBottomFade() {
        guard !codeCard.isHidden, codeScroll.frame.height > 20 else {
            codeBottomFade.isHidden = true
            return
        }
        let contentMaxY = codeDocView.frame.height
        let visibleMaxY = codeScroll.contentView.bounds.maxY
        codeBottomFade.isHidden = (contentMaxY - visibleMaxY) <= 1.0
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = NSColor.clear.cgColor
        shadowHost.layer?.shadowColor = NSColor.black.cgColor
        shadowHost.layer?.shadowOpacity = theme.paneShadowOpacity
        shadowHost.layer?.shadowRadius = 4.5
        shadowHost.layer?.shadowOffset = CGSize(width: 0, height: -2)

        cardContainer.layer?.backgroundColor = theme.canvasBackground.cgColor
        cardContainer.layer?.borderWidth = 0.75
        cardContainer.layer?.borderColor = theme.paneBorderOuter.cgColor
        cardContainer.innerRimLayer.borderColor = theme.paneInnerRim.cgColor

        titleLabel.textColor = theme.inkPrimary
        subtitleLabel.textColor = theme.inkSecondary
        quickLookContainer.backgroundColor = theme.surfaceBackground
        quickLookContainer.borderColor = theme.hairline
        emptyPreviewIcon.contentTintColor = theme.inkTertiary.withAlphaComponent(0.55)
        emptyPreviewLabel.textColor = theme.inkTertiary
        codeCard.backgroundColor = theme.surfaceBackground
        codeCard.borderColor = theme.hairline
        codeScroll.applyThemeToScrollers()
        codeBottomFade.baseColor = theme.surfaceBackground
        codeHeaderLabel.textColor = theme.inkTertiary
        codeLabel.textColor = theme.inkPrimary
        lazyCloudIcon.contentTintColor = theme.inkSecondary
        lazyStatusLabel.textColor = theme.inkSecondary
        metaCard.backgroundColor = theme.surfaceBackground
        metaCard.borderColor = theme.hairline
        for row in [kindRow, tagsRow, sizeRow, availabilityRow, sizeOnDiskRow, dimsRow, permRow, modifiedRow, createdRow, pathRow] {
            row.applyTheme()
        }
        updateTagBarEnabled(!currentEntries.isEmpty)
        for btn in [downloadPreviewBtn, clearTagBtn, openBtn, qlBtn, infoBtn, hashBtn, similarBtn] {
            btn.needsDisplay = true
        }
        needsDisplay = true
    }

    public func setEntries(_ entries: [FileEntry]) {
        sizeCancellationToken?.cancel()
        sizeCancellationToken = nil
        let token = UUID()
        sizeToken = token
        currentEntries = entries

        guard !entries.isEmpty else {
            setHeaderVisible(false)
            titleLabel.stringValue = "检查器"
            subtitleLabel.stringValue = "未选择项目"
            headerIcon.image = NSImage(systemSymbolName: "doc.text.magnifyingglass", accessibilityDescription: nil)
            fallbackImageView.image = nil
            fallbackImageView.isHidden = true
            emptyPreviewBox.isHidden = false
            lazyPreviewBox.isHidden = true
            codeCard.isHidden = true
            quickLook?.isHidden = true
            quickLook?.previewItem = nil
            kindRow.setValue("—")
            tagsRow.isHidden = true
            sizeRow.setValue("—")
            availabilityRow.isHidden = true
            sizeOnDiskRow.isHidden = true
            dimsRow.isHidden = true
            permRow.isHidden = true
            modifiedRow.setValue("—")
            createdRow.setValue("—")
            pathRow.setValue("—")
            updateTagBarEnabled(false)
            openBtn.isEnabled = false
            qlBtn.isEnabled = false
            infoBtn.isEnabled = false
            hashBtn.isEnabled = false
            similarBtn.isEnabled = false
            return
        }

        setHeaderVisible(true)
        emptyPreviewBox.isHidden = true
        updateTagBarEnabled(true)

        if entries.count > 1 {
            titleLabel.stringValue = "已选择 \(entries.count) 个项目"
            let dirs = entries.filter(\.isDirectory).count
            let files = entries.count - dirs
            subtitleLabel.stringValue = "\(dirs) 个文件夹 · \(files) 个文件"
            headerIcon.image = NSImage(systemSymbolName: "square.stack.fill", accessibilityDescription: nil)
            fallbackImageView.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)
            fallbackImageView.isHidden = false
            lazyPreviewBox.isHidden = true
            codeCard.isHidden = true
            quickLook?.isHidden = true
            quickLook?.previewItem = nil
            let knownBytes = entries.compactMap(\.fileSize).reduce(0, +)
            kindRow.setValue("多项选择")
            tagsRow.isHidden = true
            sizeRow.setValue(ByteCountFormatter.string(fromByteCount: knownBytes, countStyle: .file))
            availabilityRow.isHidden = true
            sizeOnDiskRow.isHidden = true
            dimsRow.isHidden = true
            permRow.isHidden = true
            modifiedRow.setValue("—")
            createdRow.setValue("—")
            pathRow.setValue(entries[0].parent.map { Self.displayPath(for: $0) } ?? "—")
            openBtn.isEnabled = false
            qlBtn.isEnabled = true
            infoBtn.isEnabled = false
            hashBtn.isEnabled = false
            similarBtn.isEnabled = false
            return
        }

        let entry = entries[0]
        titleLabel.stringValue = entry.name
        subtitleLabel.stringValue = entry.localizedKind
        headerIcon.image = ThumbnailService.shared.immediateIcon(for: entry, size: 28)

        kindRow.setValue(entry.localizedKind)
        if entry.tagNames.isEmpty {
            tagsRow.isHidden = true
        } else {
            tagsRow.setValue(entry.tagNames.joined(separator: "、"))
            tagsRow.isHidden = false
        }
        modifiedRow.setValue(entry.formattedDate)
        createdRow.setValue(entry.formattedCreatedDate)
        pathRow.setValue(Self.displayPath(for: entry.url))

        let showCloudMeta = (entry.cloudSyncState != nil || entry.isRemote)
        if showCloudMeta {
            availabilityRow.setValue(entry.availabilityText)
            sizeOnDiskRow.setValue(entry.formattedSizeOnDisk)
            availabilityRow.isHidden = false
            sizeOnDiskRow.isHidden = false
        } else {
            availabilityRow.isHidden = true
            sizeOnDiskRow.isHidden = true
        }

        permRow.isHidden = true
        dimsRow.isHidden = true

        let localMaterializedURL = resolvedLocalMaterializedURL(for: entry)
        let isUncachedCloudOrRemote = (localMaterializedURL == nil)

        openBtn.isEnabled = true
        qlBtn.isEnabled = (localMaterializedURL != nil) && !entry.isDirectory
        infoBtn.isEnabled = !entry.isRemote
        hashBtn.isEnabled = !entry.isDirectory && (localMaterializedURL != nil)
        similarBtn.isEnabled = !entry.isDirectory && !entry.isRemote

        if entry.isDirectory {
            sizeRow.setValue(entry.isRemote ? "—" : "计算中…")
        } else {
            sizeRow.setValue(entry.formattedSize)
        }

        // 先显示缩略图/图标占位，同时后台异步提取尺寸、权限与文本片段，避免快速切换阻塞主线程
        codeCard.isHidden = true

        if isUncachedCloudOrRemote {
            quickLook?.isHidden = true
            quickLook?.previewItem = nil
            fallbackImageView.isHidden = true
            lazyPreviewBox.isHidden = false
            let maxPreviewBytes: Int64 = 8 * 1024 * 1024
            if entry.isDirectory {
                lazyCloudIcon.image = NSImage(systemSymbolName: "icloud", accessibilityDescription: "云端文件夹")
                lazyStatusLabel.stringValue = "云端文件夹，双击打开查看内容"
                downloadPreviewBtn.isHidden = true
            } else if entry.isGoogleWorkspaceDoc || (entry.fileSize ?? 0) <= maxPreviewBytes {
                lazyCloudIcon.image = NSImage(systemSymbolName: "icloud.and.arrow.down", accessibilityDescription: "云端文件")
                lazyStatusLabel.stringValue = "未下载到本地，不自动下载以节省流量与空间"
                downloadPreviewBtn.isHidden = false
            } else {
                lazyCloudIcon.image = NSImage(systemSymbolName: "exclamationmark.icloud", accessibilityDescription: "大文件")
                lazyStatusLabel.stringValue = "文件较大，请双击或右键下载后查看"
                downloadPreviewBtn.isHidden = true
            }
            return
        }

        lazyPreviewBox.isHidden = true
        let previewURL = localMaterializedURL ?? entry.url
        let previewEntry = (previewURL == entry.url)
            ? entry
            : FileEntry(
                url: previewURL,
                name: entry.name,
                isDirectory: entry.isDirectory,
                fileSize: entry.fileSize,
                modificationDate: entry.modificationDate,
                creationDate: entry.creationDate,
                localizedKind: entry.localizedKind,
                isRemote: false
            )

        ThumbnailService.shared.thumbnail(for: previewEntry, size: 180) { [weak self] img in
            guard let self, self.currentEntries.first?.id == entry.id else { return }
            self.fallbackImageView.image = img
        }

        let likelyText = !entry.isDirectory && FileService.isLikelyTextPreview(for: previewURL)
        if disableLiveQuickLookView || entry.isDirectory || likelyText {
            quickLook?.isHidden = true
            quickLook?.previewItem = nil
            fallbackImageView.isHidden = false
        } else {
            ensureQuickLookView()
            quickLook?.isHidden = false
            fallbackImageView.isHidden = true
            quickLook?.previewItem = previewURL as NSURL
        }

        let cancelToken = CancellationToken()
        sizeCancellationToken = cancelToken
        let entryID = entry.id
        let isRemote = entry.isRemote
        let isDirectory = entry.isDirectory
        let isImage = entry.isImage
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let posix = !isRemote ? FileService.readPOSIXPermissions(for: previewURL) : nil
            let imgMeta = isImage ? ImageToolsService.metadata(for: previewURL) : nil
            let dirStats = (isDirectory && !isRemote)
                ? FileService.calculateDirectorySize(at: previewURL, isCancelled: { cancelToken.isCancelled })
                : nil
            let snippet = !isDirectory ? FileService.readTextSnippet(for: previewURL) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self, !cancelToken.isCancelled, self.sizeToken == token, self.currentEntries.first?.id == entryID else { return }
                if let posix {
                    self.permRow.setValue(FileService.formatPOSIXPermissions(posix))
                    self.permRow.isHidden = false
                }
                if let imgMeta {
                    self.dimsRow.setValue(imgMeta.formattedSummary)
                    self.dimsRow.isHidden = false
                }
                if let dirStats {
                    let sizeTxt = ByteCountFormatter.string(fromByteCount: dirStats.bytes, countStyle: .file)
                    self.sizeRow.setValue("\(sizeTxt) (\(dirStats.itemCount) 项)")
                }
                if let snippet {
                    self.codeCard.isHidden = false
                    self.fallbackImageView.isHidden = true
                    self.quickLook?.isHidden = true
                    self.quickLook?.previewItem = nil
                    self.codeHeaderLabel.stringValue = snippet.truncated
                        ? "UTF-8 · 前 \(snippet.lineCount) 行（已截断）"
                        : "UTF-8 · \(snippet.lineCount) 行"
                    self.codeLabel.stringValue = snippet.text
                    self.codeLabel.textColor = AppState.shared.resolvedTheme.inkPrimary
                    self.syncCodeDocumentSize()
                } else if likelyText && !isDirectory {
                    if !self.disableLiveQuickLookView {
                        self.ensureQuickLookView()
                        if let ql = self.quickLook {
                            ql.isHidden = false
                            self.fallbackImageView.isHidden = true
                            ql.previewItem = previewURL as NSURL
                        } else {
                            self.fallbackImageView.isHidden = false
                        }
                    } else {
                        self.fallbackImageView.isHidden = false
                    }
                }
            }
        }
    }

    private func resolvedLocalMaterializedURL(for entry: FileEntry) -> URL? {
        if entry.cloudSyncState == .cloudOnly {
            return nil
        }
        if entry.isRemote {
            if let parsed = CloudLocationURL.parse(entry.url),
               let acc = AppState.shared.cloudAccount(id: parsed.accountID),
               AppState.shared.cloudDriveService.isMaterialized(account: acc, entry: entry) {
                return AppState.shared.cloudDriveService.cachedFileURL(account: acc, entry: entry)
            }
            return nil
        }
        return entry.url.isFileURL ? entry.url : nil
    }

    private func ensureQuickLookView() {
        guard quickLook == nil else { return }
        let ql = QLPreviewView(frame: quickLookContainer.bounds, style: .normal)
        ql?.autoresizingMask = [.width, .height]
        if let ql {
            quickLookContainer.addSubview(ql)
            quickLook = ql
        }
    }

    private static func displayPath(for url: URL) -> String {
        guard url.isFileURL else { return url.absoluteString }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    private func updateTagBarEnabled(_ enabled: Bool) {
        let isDark = AppState.shared.resolvedTheme.isDark
        let dotAlpha: CGFloat = enabled ? 1.0 : (isDark ? 0.36 : 0.48)
        for pair in dotButtons {
            pair.button.isEnabled = enabled
            pair.button.alphaValue = dotAlpha
        }
        clearTagBtn.isEnabled = enabled
        clearTagBtn.alphaValue = enabled ? 1.0 : (isDark ? 0.45 : 0.56)
    }

    private func circleImage(color: NSColor, size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: size - 2, height: size - 2)).fill()
            return true
        }
    }

    @objc private func tagClicked(_ sender: NSButton) {
        guard !currentEntries.isEmpty, let name = sender.identifier?.rawValue else { return }
        onSetTag?(currentEntries, name)
    }

    @objc private func clearTagsClicked() {
        guard !currentEntries.isEmpty else { return }
        onSetTag?(currentEntries, nil)
    }

    @objc private func actOpen() { if let first = currentEntries.first { onOpenEntry?(first) } }
    @objc private func actQuickLook() { onQuickLook?() }
    @objc private func actInfo() { if let first = currentEntries.first { onShowInfo?(first) } }
    @objc private func actHash() { if let first = currentEntries.first { onCalculateHash?(first) } }
    @objc private func actSimilar() { if let first = currentEntries.first { onFindSimilar?(first) } }
    @objc private func actDownloadForPreview() { if let first = currentEntries.first { onDownloadForPreview?(first) } }
}

@MainActor
private final class MetaRowView: NSView {
    private let keyLabel = NSTextField(labelWithString: "")
    private let valLabel = NSTextField(labelWithString: "—")

    init(key: String) {
        super.init(frame: .zero)
        keyLabel.stringValue = key
        keyLabel.font = DesignTokens.fontSmall(11)
        valLabel.font = DesignTokens.fontMonoDigits(11)
        valLabel.lineBreakMode = .byTruncatingMiddle
        valLabel.usesSingleLineMode = true
        valLabel.cell?.truncatesLastVisibleLine = true
        valLabel.alignment = .right
        valLabel.isSelectable = true
        valLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        valLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        keyLabel.translatesAutoresizingMaskIntoConstraints = false
        valLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(keyLabel)
        addSubview(valLabel)
        NSLayoutConstraint.activate([
            keyLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            keyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            keyLabel.widthAnchor.constraint(equalToConstant: 56),
            valLabel.leadingAnchor.constraint(equalTo: keyLabel.trailingAnchor, constant: 6),
            valLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            valLabel.topAnchor.constraint(equalTo: topAnchor),
            valLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        keyLabel.textColor = theme.inkTertiary
        valLabel.textColor = theme.inkPrimary
    }

    func setValue(_ text: String) {
        valLabel.stringValue = text
    }
}

@MainActor
private final class FullWidthStackView: NSStackView {
    private var rowWidthConstraints: [ObjectIdentifier: NSLayoutConstraint] = [:]

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        installWidthConstraint(for: subview)
    }

    override func addArrangedSubview(_ view: NSView) {
        super.addArrangedSubview(view)
        if view.superview === self {
            installWidthConstraint(for: view)
        }
    }

    override func willRemoveSubview(_ subview: NSView) {
        if let constraint = rowWidthConstraints.removeValue(forKey: ObjectIdentifier(subview)) {
            constraint.isActive = false
        }
        super.willRemoveSubview(subview)
    }

    private func installWidthConstraint(for view: NSView) {
        guard arrangedSubviews.contains(view), view.superview === self else { return }
        let id = ObjectIdentifier(view)
        rowWidthConstraints[id]?.isActive = false
        let constraint = view.widthAnchor.constraint(equalTo: widthAnchor)
        constraint.isActive = true
        rowWidthConstraints[id] = constraint
    }
}

private final class FlippedCodeDocView: NSView {
    override var isFlipped: Bool { true }
}
