import AppKit
import GotooAI

// MARK: - 1. 哈希计算与对比窗口 (⌥⌘H)

@MainActor
public final class FileHashWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            operationBar.announcementService = announcementService
        }
    }
    private let fileURL: URL
    private var result: FileHashResult?

    private let resultCard = GotooCardView(frame: .zero)
    private let fileIconView = NSImageView(frame: .zero)
    private let fileNameLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMedium(13),
        alignment: .left,
        lineBreakMode: .byTruncatingMiddle
    )
    private let statusLabel = NSTextField.gotooOpticallyCenteredLabel("正在计算哈希…", font: DesignTokens.fontSmall(11.5), alignment: .left)
    private var valueFields: [(String, GotooCapsuleTextField)] = []
    private var secondaryLabels: [NSTextField] = []
    private let cmpDivider = HairlineView(frame: .zero)
    private let footerDivider = HairlineView(frame: .zero)
    private let compareField = GotooCapsuleTextField(frame: .zero)
    private let matchBadge = GotooStatusBadge(frame: .zero)
    private let operationBar = ToolOperationBar(frame: .zero)
    private let closeBtn = GotooPillButton(title: "关闭", style: .neutral)
    private let copyAllBtn = GotooPillButton(title: "复制全部报告", symbol: "doc.on.doc", style: .accent)
    private var appliedExtraFooterHeight: CGFloat = 0
    private var hashTask: Task<Void, Never>?
    private var hashCancelToken: ToolOperationCancelToken?
    private var hashGeneration: UInt64 = 0

    public init(url: URL) {
        self.fileURL = url
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 422),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "文件哈希值 · \(url.lastPathComponent)"
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI()
        registerForThemeUpdates()
        applyTheme()
        rebuildKeyViewLoop()
        computeAsync()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        fileNameLabel.textColor = theme.inkPrimary
        statusLabel.textColor = theme.inkTertiary
        for label in secondaryLabels {
            label.textColor = theme.inkSecondary
        }
        for (_, field) in valueFields {
            field.applyTheme()
        }
        compareField.applyTheme()
        let dividerColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        cmpDivider.lineColor = dividerColor
        footerDivider.lineColor = dividerColor
        operationBar.applyTheme()
        resultCard.needsDisplay = true
        evaluateComparison(announce: false)
        applyTextScale()
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    public func applyTextScale() {
        operationBar.applyTextScale()
        guard let win = window, let content = win.contentView else { return }

        let width = content.bounds.width
        let footerBottom: CGFloat = 14
        let footerTop: CGFloat = 8
        let baseFooterHeight: CGFloat = 50
        let barHeight = operationBar.preferredHeight()
        let footerHeight = footerBottom + barHeight + footerTop
        let extraFooter = max(0, footerHeight - baseFooterHeight)

        if abs(extraFooter - appliedExtraFooterHeight) > 0.5 {
            let delta = extraFooter - appliedExtraFooterHeight
            let footerViews: Set<ObjectIdentifier> = [
                ObjectIdentifier(footerDivider),
                ObjectIdentifier(operationBar),
                ObjectIdentifier(closeBtn),
                ObjectIdentifier(copyAllBtn),
            ]
            for subview in content.subviews where !footerViews.contains(ObjectIdentifier(subview)) {
                subview.frame.origin.y += delta
            }
            win.setContentSize(NSSize(width: width, height: 422 + extraFooter))
            appliedExtraFooterHeight = extraFooter
        }

        footerDivider.frame = NSRect(x: 0, y: footerHeight, width: width, height: DesignTokens.strokeHairline)
        let copyAllWidth = max(114, ceil(copyAllBtn.intrinsicContentSize.width))
        let closeWidth = max(72, ceil(closeBtn.intrinsicContentSize.width))
        copyAllBtn.frame = NSRect(x: width - 16 - copyAllWidth, y: footerBottom, width: copyAllWidth, height: barHeight)
        closeBtn.frame = NSRect(x: copyAllBtn.frame.minX - 8 - closeWidth, y: footerBottom, width: closeWidth, height: barHeight)
        operationBar.frame = NSRect(
            x: 16,
            y: footerBottom,
            width: max(120, closeBtn.frame.minX - 10 - 16),
            height: barHeight
        )
        operationBar.needsLayout = true
        content.needsLayout = true
        content.needsDisplay = true
    }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        let H = content.bounds.height

        fileIconView.imageScaling = .scaleProportionallyUpOrDown
        fileIconView.image = ThumbnailService.shared.immediateIcon(for: FileEntry(url: fileURL, isDirectory: false), size: 22)
        fileIconView.frame = NSRect(x: 18, y: H - 44, width: 22, height: 22)
        content.addSubview(fileIconView)

        fileNameLabel.stringValue = fileURL.lastPathComponent
        fileNameLabel.font = DesignTokens.fontMedium(13)
        fileNameLabel.textColor = theme.inkPrimary
        fileNameLabel.lineBreakMode = .byTruncatingMiddle
        fileNameLabel.frame = NSRect(x: 48, y: H - 34, width: W - 66, height: 17)
        content.addSubview(fileNameLabel)

        statusLabel.font = DesignTokens.fontSmall(11.5)
        statusLabel.textColor = theme.inkTertiary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.frame = NSRect(x: 48, y: H - 51, width: W - 66, height: 15)
        content.addSubview(statusLabel)

        resultCard.showsShadow = false
        resultCard.frame = NSRect(x: 16, y: 60, width: W - 32, height: H - 122)
        content.addSubview(resultCard)

        let algos = ["MD5", "SHA-1", "SHA-256", "SHA-384", "SHA-512", "CRC32"]
        var y = H - 96
        for (idx, algo) in algos.enumerated() {
            let lbl = NSTextField.gotooOpticallyCenteredLabel(algo, font: DesignTokens.fontSmall(11.5), alignment: .right)
            lbl.textColor = theme.inkSecondary
            lbl.frame = NSRect(x: 20, y: y, width: 64, height: 25)
            secondaryLabels.append(lbl)
            content.addSubview(lbl)

            let tf = GotooCapsuleTextField(frame: NSRect(x: 90, y: y, width: W - 182, height: 25))
            tf.isEditable = false
            tf.borderlessReadOnly = true
            tf.isTextSelectable = true
            tf.font = DesignTokens.fontMonospace(10.5)
            tf.lineBreakMode = .byTruncatingMiddle
            GotooAccessibilityHelpers.associateLabel(lbl, with: tf, fallbackLabel: algo)
            content.addSubview(tf)
            valueFields.append((algo, tf))

            let copyBtn = GotooPillButton(title: "复制", style: .neutral)
            copyBtn.controlSize = .small
            copyBtn.tag = idx
            copyBtn.target = self
            copyBtn.action = #selector(copyHash(_:))
            copyBtn.frame = NSRect(x: W - 84, y: y, width: 56, height: 25)
            content.addSubview(copyBtn)
            y -= 32
        }

        cmpDivider.frame = NSRect(x: 28, y: 146, width: W - 56, height: 0.5)
        cmpDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        content.addSubview(cmpDivider)

        let cmpLbl = NSTextField.gotooOpticallyCenteredLabel("校验比对", font: DesignTokens.fontSmall(11.5), alignment: .right)
        cmpLbl.textColor = theme.inkSecondary
        cmpLbl.frame = NSRect(x: 20, y: 108, width: 64, height: 26)
        secondaryLabels.append(cmpLbl)
        content.addSubview(cmpLbl)

        compareField.placeholderString = "粘贴期望的 MD5 / SHA / CRC32 进行自动比对"
        compareField.font = DesignTokens.fontMonospace(10.5)
        compareField.lineBreakMode = .byTruncatingMiddle
        compareField.frame = NSRect(x: 90, y: 108, width: W - 118, height: 26)
        compareField.onTextChanged = { [weak self] _ in
            self?.evaluateComparison()
        }
        GotooAccessibilityHelpers.associateLabel(cmpLbl, with: compareField)
        content.addSubview(compareField)

        matchBadge.frame = NSRect(x: 90, y: 74, width: 156, height: 18)
        content.addSubview(matchBadge)

        footerDivider.frame = NSRect(x: 0, y: 50, width: W, height: 0.5)
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        content.addSubview(footerDivider)

        operationBar.announcementService = announcementService
        operationBar.announcementChannel = .fileTools
        operationBar.announcementElementProvider = { [weak self] in self?.window }
        operationBar.frame = NSRect(x: 16, y: 14, width: W - 236, height: 28)
        operationBar.onCancel = { [weak self] in
            self?.cancelHashing()
        }
        content.addSubview(operationBar)

        closeBtn.target = self
        closeBtn.action = #selector(closeWin)
        closeBtn.frame = NSRect(x: W - 210, y: 14, width: 72, height: 28)
        content.addSubview(closeBtn)

        copyAllBtn.target = self
        copyAllBtn.action = #selector(copyAllHashes)
        copyAllBtn.frame = NSRect(x: W - 130, y: 14, width: 114, height: 28)
        content.addSubview(copyAllBtn)
    }

    public func windowWillClose(_ notification: Notification) {
        stopActiveHashTask()
        announcementService.cancelPending(for: .fileTools)
    }

    public override func cancelOperation(_ sender: Any?) {
        stopActiveHashTask()
        announcementService.cancelPending(for: .fileTools)
        window?.close()
    }

    @objc private func closeWin() {
        stopActiveHashTask()
        announcementService.cancelPending(for: .fileTools)
        window?.close()
    }

    private func stopActiveHashTask() {
        hashCancelToken?.cancel()
        hashCancelToken = nil
        hashTask?.cancel()
        hashTask = nil
        hashGeneration &+= 1
        operationBar.stop(hide: true)
    }

    public func cancelHashing() {
        guard operationBar.isRunning || hashTask != nil else { return }
        stopActiveHashTask()
        statusLabel.textColor = AppState.shared.resolvedTheme.inkTertiary
        statusLabel.setAccessibleStatus(
            "已取消计算",
            priority: .medium,
            channel: .fileTools,
            service: announcementService,
            element: window
        )
    }

    public func setCompareText(_ text: String) {
        compareField.stringValue = text
        evaluateComparison()
    }

    internal var operationBarForTesting: ToolOperationBar { operationBar }
    internal var hasActiveHashTaskForTesting: Bool { hashTask != nil }

    internal func applyHashResultForTesting(_ res: Result<FileHashResult, FileOpError>) {
        stopActiveHashTask()
        handleHashResult(res)
    }

    private func computeAsync() {
        stopActiveHashTask()
        let url = fileURL
        let generation = hashGeneration
        let token = ToolOperationCancelToken()
        let throttler = ToolOperationProgressThrottler(minInterval: 0.05)
        hashCancelToken = token
        operationBar.startDeterminate(status: "正在计算哈希…", fraction: 0.0)

        hashTask = Task { @MainActor [weak self] in
            let res = await BlockingIOExecutor.run(qos: .userInitiated) {
                FileService.computeHashes(
                    for: url,
                    isCancelled: token.isCancelledClosure,
                    onProgress: { bytesRead, totalBytes in
                        let progressText =
                            totalBytes > 0
                            ? "\(FileSizeFormatter.formatCompact(bytesRead)) / \(FileSizeFormatter.formatCompact(totalBytes))"
                            : FileSizeFormatter.formatCompact(bytesRead)
                        let snapshot = ToolOperationProgress.determinate(
                            completed: bytesRead,
                            total: totalBytes,
                            message: progressText
                        )
                        throttler.emit(snapshot) { progress in
                            guard let self, !token.isCancelled, self.hashGeneration == generation else { return }
                            self.operationBar.update(progress: progress)
                        }
                    }
                )
            }
            guard let self, !token.isCancelled, !Task.isCancelled, self.hashGeneration == generation else { return }
            self.hashTask = nil
            self.hashCancelToken = nil
            self.operationBar.stop(hide: true)
            self.handleHashResult(res)
        }
    }

    private func handleHashResult(_ res: Result<FileHashResult, FileOpError>) {
        switch res {
        case .success(let h):
            result = h
            let sz = FileSizeFormatter.formatCompact(h.byteCount)
            statusLabel.setAccessibleStatus(
                "大小：\(sz) · 6 项算法已完成",
                priority: .medium,
                channel: .fileTools,
                service: announcementService,
                element: window
            )
            let map = [h.md5, h.sha1, h.sha256, h.sha384, h.sha512, h.crc32]
            for (i, pair) in valueFields.enumerated() {
                pair.1.stringValue = map[safe: i] ?? ""
            }
            evaluateComparison(announce: !compareField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        case .failure(let err):
            statusLabel.setAccessibleStatus(
                "计算失败：\(err.message)",
                priority: .high,
                channel: .fileTools,
                service: announcementService,
                element: window
            )
            statusLabel.textColor = AppState.shared.resolvedTheme.danger
        }
    }

    private func evaluateComparison(announce: Bool = true) {
        let theme = AppState.shared.resolvedTheme
        let needle = compareField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, let r = result else {
            matchBadge.configure(text: "", tint: theme.inkSecondary)
            if announce {
                announcementService.cancelPending(for: .fileTools)
            }
            return
        }
        if let matched = r.matchingAlgorithm(for: needle) {
            matchBadge.configure(text: "✓ 匹配 \(matched)", tint: theme.success)
            matchBadge.frame.size.width = max(72, ceil(matchBadge.intrinsicContentSize.width) + 4)
            if announce {
                announcementService.announce(
                    "校验匹配 \(matched)",
                    priority: .medium,
                    channel: .fileTools,
                    element: window
                )
            }
        } else {
            matchBadge.configure(text: "✕ 不匹配", tint: theme.danger)
            matchBadge.frame.size.width = max(72, ceil(matchBadge.intrinsicContentSize.width) + 4)
            if announce {
                announcementService.announce(
                    "校验不匹配",
                    priority: .high,
                    channel: .fileTools,
                    element: window
                )
            }
        }
    }

    @objc private func copyAllHashes() {
        guard let h = result else { return }
        let txt = """
            文件: \(h.fileName)
            大小: \(h.byteCount) 字节
            MD5: \(h.md5)
            SHA-1: \(h.sha1)
            SHA-256: \(h.sha256)
            SHA-384: \(h.sha384)
            SHA-512: \(h.sha512)
            CRC32: \(h.crc32)
            """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(txt, forType: .string)
        AppState.shared.setStatus("已复制全部 6 项哈希报告", severity: .success)
    }

    @objc private func copyHash(_ sender: NSButton) {
        guard let text = valueFields[safe: sender.tag]?.1.stringValue, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        AppState.shared.setStatus("已复制 \(valueFields[sender.tag].0) 哈希值", severity: .success)
    }
}

// MARK: - 2. 按条件选择窗口 (⌥⌘F)

@MainActor
public final class MatchSelectWindowController: GotooAccessibleWindowController, GotooThemeable {

    public var onApplySelection: ((SearchQuery) -> Void)?
    private let formCard = GotooCardView(frame: .zero)
    private let queryField = GotooCapsuleTextField(frame: .zero)
    private let kindPopUp = GotooPopUpButton(frame: .zero)
    private var secondaryLabels: [NSTextField] = []

    public init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 468, height: 210),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("fileTools.matchSelect.title", defaultValue: "Match & Select")
        win.isReleasedWhenClosed = false
        super.init(window: win)
        buildUI()
        registerForThemeUpdates()
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func preferredInitialFirstResponder() -> NSView? {
        queryField.textField
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        for label in secondaryLabels {
            label.textColor = theme.inkSecondary
        }
        queryField.applyTheme()
        formCard.needsDisplay = true
        kindPopUp.needsDisplay = true
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        formCard.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(formCard)

        let hint = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text(
                "fileTools.matchSelect.syntaxHint",
                defaultValue: "Syntax: ext:swift  -exclude  /regex/  size:>1MB  modified:7d"
            ),
            font: DesignTokens.fontSmall(11),
            alignment: .left
        )
        hint.textColor = theme.inkSecondary
        hint.translatesAutoresizingMaskIntoConstraints = false
        secondaryLabels.append(hint)
        content.addSubview(hint)

        queryField.placeholderString = GotooL10n.text(
            "fileTools.matchSelect.queryPlaceholder",
            defaultValue: "e.g. ext:png -thumb or /report_\\d+/"
        )
        queryField.font = DesignTokens.fontBody(13)
        queryField.translatesAutoresizingMaskIntoConstraints = false
        queryField.onSubmit = { [weak self] _ in self?.apply() }
        GotooAccessibilityHelpers.associateLabel(hint, with: queryField, fallbackLabel: "匹配条件")
        content.addSubview(queryField)

        let kindLbl = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("fileTools.matchSelect.quickType", defaultValue: "Quick Type"),
            font: DesignTokens.fontSmall(11.5),
            alignment: .left
        )
        kindLbl.textColor = theme.inkSecondary
        kindLbl.translatesAutoresizingMaskIntoConstraints = false
        kindLbl.setContentHuggingPriority(.required, for: .horizontal)
        kindLbl.setContentCompressionResistancePriority(.required, for: .horizontal)
        secondaryLabels.append(kindLbl)
        content.addSubview(kindLbl)

        kindPopUp.setItems(
            [
                GotooL10n.text("fileTools.matchSelect.kind.any", defaultValue: "Any"),
                GotooL10n.text("fileTools.matchSelect.kind.folder", defaultValue: "Folders Only (kind:folder)"),
                GotooL10n.text("fileTools.matchSelect.kind.image", defaultValue: "Images (kind:image)"),
                GotooL10n.text("fileTools.matchSelect.kind.video", defaultValue: "Videos (kind:video)"),
                GotooL10n.text("fileTools.matchSelect.kind.code", defaultValue: "Code (kind:code)"),
                GotooL10n.text("fileTools.matchSelect.kind.archive", defaultValue: "Archives (kind:archive)"),
            ],
            selectedIndex: 0
        )
        kindPopUp.translatesAutoresizingMaskIntoConstraints = false
        GotooAccessibilityHelpers.associateLabel(kindLbl, with: kindPopUp)
        content.addSubview(kindPopUp)

        let cancelBtn = GotooPillButton(
            title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .neutral
        )
        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false
        cancelBtn.setContentHuggingPriority(.required, for: .horizontal)
        cancelBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        content.addSubview(cancelBtn)

        let okBtn = GotooPillButton(
            title: GotooL10n.text("fileTools.matchSelect.apply", defaultValue: "Select Matches"),
            style: .accent
        )
        okBtn.target = self
        okBtn.action = #selector(apply)
        okBtn.keyEquivalent = "\r"
        okBtn.translatesAutoresizingMaskIntoConstraints = false
        okBtn.setContentHuggingPriority(.required, for: .horizontal)
        okBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        content.addSubview(okBtn)

        NSLayoutConstraint.activate([
            formCard.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            formCard.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            formCard.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            formCard.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -54),

            hint.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: 12),
            hint.trailingAnchor.constraint(equalTo: formCard.trailingAnchor, constant: -12),
            hint.topAnchor.constraint(equalTo: formCard.topAnchor, constant: 12),

            queryField.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: 12),
            queryField.trailingAnchor.constraint(equalTo: formCard.trailingAnchor, constant: -12),
            queryField.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 12),
            queryField.heightAnchor.constraint(equalToConstant: 28),

            kindLbl.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: 12),
            kindLbl.centerYAnchor.constraint(equalTo: kindPopUp.centerYAnchor),

            kindPopUp.leadingAnchor.constraint(equalTo: kindLbl.trailingAnchor, constant: 10),
            kindPopUp.trailingAnchor.constraint(lessThanOrEqualTo: formCard.trailingAnchor, constant: -12),
            kindPopUp.topAnchor.constraint(equalTo: queryField.bottomAnchor, constant: 16),
            kindPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 224),
            kindPopUp.heightAnchor.constraint(equalToConstant: 26),

            okBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            okBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            okBtn.heightAnchor.constraint(equalToConstant: 28),
            okBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 84),

            cancelBtn.trailingAnchor.constraint(equalTo: okBtn.leadingAnchor, constant: -8),
            cancelBtn.centerYAnchor.constraint(equalTo: okBtn.centerYAnchor),
            cancelBtn.heightAnchor.constraint(equalToConstant: 28),
            cancelBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
        ])
        content.layoutSubtreeIfNeeded()
    }

    public override func cancelOperation(_ sender: Any?) { window?.close() }
    @objc private func cancel() { window?.close() }

    @objc private func apply() {
        var parts = [queryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)]
        switch kindPopUp.indexOfSelectedItem {
        case 1: parts.append("kind:folder")
        case 2: parts.append("kind:image")
        case 3: parts.append("kind:video")
        case 4: parts.append("kind:code")
        case 5: parts.append("kind:archive")
        default: break
        }
        let raw = parts.filter { !$0.isEmpty }.joined(separator: " ")
        onApplySelection?(SearchQuery(rawQuery: raw))
        window?.close()
    }
}

// MARK: - 3. 双窗格同步选择窗口

@MainActor
public final class SyncSelectWindowController: GotooAccessibleWindowController, GotooThemeable {
    public var onSelectCriterion: ((SyncCompareCriterion) -> Void)?
    private let formCard = GotooCardView(frame: .zero)
    private let descLabel = NSTextField.gotooOpticallyCenteredLabel(
        "对比前两个窗格中的文件与文件夹并自动选中差异项：",
        font: DesignTokens.fontSmall(11.5),
        alignment: .left
    )
    private let criterionPopUp = GotooPopUpButton(frame: .zero)

    public init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 392, height: 164),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("fileTools.syncSelect.title", defaultValue: "Dual-Pane Sync Select")
        win.isReleasedWhenClosed = false
        super.init(window: win)
        guard let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        formCard.frame = NSRect(x: 16, y: 54, width: W - 32, height: 92)
        content.addSubview(formCard)

        descLabel.stringValue = GotooL10n.text(
            "fileTools.syncSelect.description",
            defaultValue: "Compare the first two panes and select matching items:"
        )
        descLabel.font = DesignTokens.fontSmall(11.5)
        descLabel.textColor = theme.inkSecondary
        descLabel.frame = NSRect(x: 28, y: 116, width: W - 56, height: 18)
        content.addSubview(descLabel)

        criterionPopUp.setCases(SyncCompareCriterion.allCases, selected: .onlyInLeft, title: \.localizedTitle)
        criterionPopUp.frame = NSRect(x: 28, y: 72, width: W - 56, height: 28)
        GotooAccessibilityHelpers.associateLabel(descLabel, with: criterionPopUp)
        content.addSubview(criterionPopUp)

        let cancelBtn = GotooPillButton(
            title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .neutral
        )
        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        let applyBtn = GotooPillButton(
            title: GotooL10n.text("fileTools.syncSelect.apply", defaultValue: "Compare"),
            style: .accent
        )
        applyBtn.target = self
        applyBtn.action = #selector(apply)
        applyBtn.keyEquivalent = "\r"
        let applyW = max(84, ceil(applyBtn.intrinsicContentSize.width) + 8)
        let cancelW = max(76, ceil(cancelBtn.intrinsicContentSize.width) + 8)
        applyBtn.frame = NSRect(x: W - applyW - 16, y: 14, width: applyW, height: 28)
        cancelBtn.frame = NSRect(x: applyBtn.frame.minX - cancelW - 8, y: 14, width: cancelW, height: 28)
        content.addSubview(cancelBtn)
        content.addSubview(applyBtn)

        registerForThemeUpdates()
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        descLabel.textColor = theme.inkSecondary
        formCard.needsDisplay = true
        criterionPopUp.needsDisplay = true
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    public override func cancelOperation(_ sender: Any?) { window?.close() }
    @objc private func cancel() { window?.close() }
    @objc private func apply() {
        if let crit = criterionPopUp.selectedCase(from: SyncCompareCriterion.allCases) {
            onSelectCriterion?(crit)
        }
        window?.close()
    }
}

// MARK: - 4. 压缩选项窗口

@MainActor
public final class CompressOptionsWindowController: GotooAccessibleWindowController, GotooThemeable {
    public var onConfirm: ((_ name: String, _ format: ArchiveFormat, _ excludes: [String], _ password: String?) -> Void)?

    private let formCard = GotooCardView(frame: .zero)
    private let nameField = GotooCapsuleTextField(frame: .zero)
    private let formatPopUp = GotooPopUpButton(frame: .zero)
    private let ignoreMetaCheck = GotooCheckBox(
        title: GotooL10n.text("fileTools.compress.ignoreMeta", defaultValue: "Ignore .DS_Store / __MACOSX / .git"),
        isChecked: true
    )
    private let passwordField = GotooCapsuleTextField(secure: true, frame: .zero)
    private var formLabels: [NSTextField] = []

    public init(defaultName: String) {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 452, height: 248),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("fileTools.compress.title", defaultValue: "Archive Options")
        win.isReleasedWhenClosed = false
        super.init(window: win)
        guard let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        formCard.frame = NSRect(x: 16, y: 54, width: W - 32, height: 176)
        content.addSubview(formCard)

        let labelSpecs: [(String, CGFloat)] = [
            (GotooL10n.text("fileTools.compress.label.name", defaultValue: "Archive Name"), 188),
            (GotooL10n.text("fileTools.compress.label.format", defaultValue: "Format"), 150),
            (GotooL10n.text("fileTools.compress.label.password", defaultValue: "Password"), 72),
        ]
        var labelViews: [NSTextField] = []
        var maxLabelW: CGFloat = 74
        for (title, _) in labelSpecs {
            let l = NSTextField.gotooOpticallyCenteredLabel(title, font: DesignTokens.fontSmall(11.5), alignment: .right)
            l.textColor = theme.inkSecondary
            maxLabelW = max(maxLabelW, ceil(l.intrinsicContentSize.width) + 4)
            labelViews.append(l)
        }
        let fieldX = 24 + maxLabelW + 10
        let fieldW = max(180, W - fieldX - 28)
        for (idx, (_, y)) in labelSpecs.enumerated() {
            let l = labelViews[idx]
            l.frame = NSRect(x: 24, y: y, width: maxLabelW, height: 26)
            formLabels.append(l)
            content.addSubview(l)
        }

        nameField.stringValue = defaultName
        nameField.frame = NSRect(x: fieldX, y: 188, width: fieldW, height: 26)
        formatPopUp.setCases(ArchiveFormat.allCases, selected: .zip, title: \.rawValue)
        formatPopUp.frame = NSRect(x: fieldX, y: 150, width: min(210, fieldW), height: 26)
        ignoreMetaCheck.frame = NSRect(x: fieldX, y: 114, width: max(fieldW, ceil(ignoreMetaCheck.intrinsicContentSize.width) + 8), height: 20)
        passwordField.placeholderString = GotooL10n.text(
            "fileTools.compress.passwordPlaceholder",
            defaultValue: "Optional password (ZIP only)"
        )
        passwordField.frame = NSRect(x: fieldX, y: 72, width: fieldW, height: 26)
        passwordField.onSubmit = { [weak self] _ in self?.confirm() }
        if labelViews.count >= 3 {
            GotooAccessibilityHelpers.associateLabel(labelViews[0], with: nameField)
            GotooAccessibilityHelpers.associateLabel(labelViews[1], with: formatPopUp)
            GotooAccessibilityHelpers.associateLabel(labelViews[2], with: passwordField)
        }

        for v: NSView in [nameField, formatPopUp, ignoreMetaCheck, passwordField] { content.addSubview(v) }

        let cancelBtn = GotooPillButton(
            title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .neutral
        )
        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        let okBtn = GotooPillButton(
            title: GotooL10n.text("fileTools.compress.apply", defaultValue: "Compress"),
            style: .accent
        )
        okBtn.target = self
        okBtn.action = #selector(confirm)
        okBtn.keyEquivalent = "\r"
        let okW = max(84, ceil(okBtn.intrinsicContentSize.width) + 8)
        let cancelW = max(76, ceil(cancelBtn.intrinsicContentSize.width) + 8)
        okBtn.frame = NSRect(x: W - okW - 16, y: 14, width: okW, height: 28)
        cancelBtn.frame = NSRect(x: okBtn.frame.minX - cancelW - 8, y: 14, width: cancelW, height: 28)
        content.addSubview(cancelBtn)
        content.addSubview(okBtn)

        registerForThemeUpdates()
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func preferredInitialFirstResponder() -> NSView? {
        nameField.textField
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        for label in formLabels {
            label.textColor = theme.inkSecondary
        }
        nameField.applyTheme()
        passwordField.applyTheme()
        formCard.needsDisplay = true
        formatPopUp.needsDisplay = true
        ignoreMetaCheck.needsDisplay = true
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    public override func cancelOperation(_ sender: Any?) { window?.close() }
    @objc private func cancel() { window?.close() }
    @objc private func confirm() {
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let fmt = formatPopUp.selectedCase(from: ArchiveFormat.allCases) ?? .zip
        let excludes = ignoreMetaCheck.isChecked ? [".DS_Store", "__MACOSX", "*/.DS_Store", ".git", "*/.git/*"] : []
        let pwd = passwordField.stringValue.isEmpty ? nil : passwordField.stringValue
        onConfirm?(name.isEmpty ? "GotooArchive" : name, fmt, excludes, pwd)
        window?.close()
    }
}

// MARK: - 5. 连接远程服务器窗口 (⇧⌘K)

@MainActor
public final class ConnectServerWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable {

    public var onConnect: ((ServerConnectionConfig, String?) -> Void)?
    public var onOpenTailscaleSettings: (() -> Void)?
    public var onUserDidMove: (() -> Void)?

    private let formCard = GotooCardView(frame: .zero)
    private let savedPopUp = GotooPopUpButton(frame: .zero)
    private let deleteServerBtn = GotooPillButton(title: "删除", style: .neutral)
    private let tailscalePopUp = GotooPopUpButton(frame: .zero)
    private let tailscaleSettingsBtn = GotooPillButton(title: "Tailscale 设置", style: .neutral, tooltip: "打开 Tailscale 与远程设置")
    private let nameField = GotooCapsuleTextField(frame: .zero)
    private let groupField = GotooCapsuleTextField(frame: .zero)
    private let kindPopUp = GotooPopUpButton(frame: .zero)
    private let hostField = GotooCapsuleTextField(frame: .zero)
    private let portField = GotooCapsuleTextField(frame: .zero)
    private let userField = GotooCapsuleTextField(frame: .zero)
    private let passField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let pathField = GotooCapsuleTextField(frame: .zero)
    private let proxyJumpLabel = NSTextField.gotooOpticallyCenteredLabel("跳板机", font: DesignTokens.fontSmall(11.5), alignment: .right)
    private let proxyJumpField = GotooCapsuleTextField(frame: .zero)
    private let skipModeLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.skipRulesLabel", defaultValue: "Skip Rules"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let skipModePopUp = GotooPopUpButton(frame: .zero)
    private let skipCustomLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.customSkipLabel", defaultValue: "Extra Skip"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let skipCustomField = GotooCapsuleTextField(frame: .zero)
    private let tlsCheck = GotooCheckBox(title: "使用 TLS / HTTPS", isChecked: true)
    let allowInsecureTLSCheck = GotooCheckBox(title: "允许自签名证书", isChecked: false)
    private let tsSSHCheck = GotooCheckBox(title: "使用 Tailscale SSH", isChecked: false)

    private let sshKeyLabel = NSTextField.gotooOpticallyCenteredLabel("SSH 私钥", font: DesignTokens.fontSmall(11.5), alignment: .right)
    private let sshKeyPopUp = GotooPopUpButton(frame: .zero)
    private let sshPermLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(10.5), alignment: .left)
    private let sshFixPermBtn = GotooPillButton(title: "修复权限", style: .accent)
    let statusLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), alignment: .left)
    let testConnectionBtn = GotooPillButton(title: "测试连接", style: .neutral, tooltip: "探测服务器连通性与认证状态")
    let importBookmarksBtn = GotooPillButton(
        title: GotooL10n.text("connectServer.importBookmarksBtn", defaultValue: "Import Bookmarks…"),
        symbol: "square.and.arrow.down",
        style: .neutral,
        tooltip: GotooL10n.text(
            "connectServer.importBookmarksTip",
            defaultValue: "Import bookmarks from FileZilla, Cyberduck, Transmit, ForkLift, or ~/.ssh/config"
        )
    )
    public var announcementService: AccessibilityAnnouncementService = .shared
    public private(set) var lastValidationError: String?

    private var savedServers: [ServerConnectionConfig] = []
    private var savedPopUpEntries: [ServerConnectionConfig?] = [nil]
    private var bookmarkImportController: BookmarkImportWindowController?
    private var tailscaleNodes: [TailscaleNode] = []
    private var editingServerID: UUID?
    private var editingDisabledSkipPresetKeys: [String] = []
    private var editingCustomSkipRules: [TransferSkipRule] = []
    private var sshCandidates: [NetworkService.SSHIdentityCandidate] = []
    private var selectedSSHKeyPath: String?
    private var isTestingConnection = false
    private var headerTitleLabel: NSTextField?
    private var headerSubLabel: NSTextField?
    private var formLabels: [NSTextField] = []
    private let savedDivider = HairlineView(frame: .zero)
    private let footerDivider = HairlineView(frame: .zero)
    public let viewTranscriptBtn = GotooPillButton(
        title: GotooL10n.text("connectServer.button.viewTranscript", defaultValue: "View Transcript"),
        symbol: "doc.text.magnifyingglass",
        style: .ghost,
        tooltip: GotooL10n.text("connectServer.button.viewTranscriptTooltip", defaultValue: "Open the live Protocol Transcript window")
    )

    public init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 516, height: 654),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "连接服务器"
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI()
        registerForThemeUpdates()
        applyTheme()
        reloadSaved()
        reloadTailscaleNodes()
        reloadSSHKeys(selecting: nil, announce: false)
        updateProtocolControls(announce: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        headerTitleLabel?.textColor = theme.inkPrimary
        headerSubLabel?.textColor = theme.inkTertiary
        for label in formLabels {
            label.textColor = theme.inkSecondary
        }
        sshKeyLabel.textColor = theme.inkSecondary
        proxyJumpLabel.textColor = theme.inkSecondary
        skipModeLabel.textColor = theme.inkSecondary
        skipCustomLabel.textColor = theme.inkSecondary
        let dividerColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        savedDivider.lineColor = dividerColor
        footerDivider.lineColor = dividerColor
        for field in [nameField, groupField, hostField, portField, userField, passField, pathField, proxyJumpField, skipCustomField] {
            field.applyTheme()
        }
        formCard.needsDisplay = true
        updateSSHPermissionBadge(announce: false)
        if lastValidationError != nil {
            statusLabel.textColor = theme.danger
        } else {
            refreshLocalityStatusHint(announce: false)
        }
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    public func windowDidMove(_ notification: Notification) {
        onUserDidMove?()
    }

    public func windowWillClose(_ notification: Notification) {
        announcementService.cancelPending(for: .fileTools)
    }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        let H = content.bounds.height

        let headerTitle = NSTextField.gotooOpticallyCenteredLabel("连接远程服务器", font: DesignTokens.fontTitle(15), alignment: .left)
        headerTitle.textColor = theme.inkPrimary
        headerTitle.frame = NSRect(x: 20, y: H - 30, width: W - 40, height: 20)
        headerTitle.autoresizingMask = [.width, .minYMargin]
        headerTitleLabel = headerTitle
        content.addSubview(headerTitle)

        let headerSub = NSTextField.gotooOpticallyCenteredLabel(
            "支持 WebDAV / SFTP / SSH / SMB / FTP 与 Tailscale 节点，密码与密钥安全存储", font: DesignTokens.fontSmall(11), alignment: .left)
        headerSub.textColor = theme.inkTertiary
        headerSub.frame = NSRect(x: 20, y: H - 48, width: W - 40, height: 15)
        headerSub.autoresizingMask = [.width, .minYMargin]
        headerSubLabel = headerSub
        content.addSubview(headerSub)

        formCard.showsShadow = false
        formCard.frame = NSRect(x: 16, y: 58, width: W - 32, height: H - 116)
        formCard.autoresizingMask = [.width, .height]
        content.addSubview(formCard)

        savedPopUp.onSelect = { [weak self] _, _ in self?.pickSaved() }
        tailscalePopUp.onSelect = { [weak self] _, _ in self?.pickTailscaleNode() }
        deleteServerBtn.controlSize = .small
        deleteServerBtn.font = DesignTokens.fontSmall(11.5)
        deleteServerBtn.target = self
        deleteServerBtn.action = #selector(deleteSaved)
        deleteServerBtn.isEnabled = false

        tailscaleSettingsBtn.controlSize = .small
        tailscaleSettingsBtn.font = DesignTokens.fontSmall(11.5)
        tailscaleSettingsBtn.target = self
        tailscaleSettingsBtn.action = #selector(openTailscaleSettingsClicked)

        kindPopUp.setCases(ServerProtocolKind.allCases, selected: .webdav, title: \.rawValue)
        kindPopUp.onSelect = { [weak self] _, _ in self?.kindChanged() }

        tlsCheck.onToggle = { [weak self] _ in self?.updateProtocolControls() }
        sshKeyPopUp.onSelect = { [weak self] _, _ in self?.sshKeyChanged() }

        sshPermLabel.textColor = theme.inkSecondary
        sshFixPermBtn.controlSize = .mini
        sshFixPermBtn.font = DesignTokens.fontMicro(10)
        sshFixPermBtn.target = self
        sshFixPermBtn.action = #selector(fixSSHPermissions)
        sshFixPermBtn.isHidden = true

        nameField.placeholderString = "例如：生产服务器"
        groupField.placeholderString = GotooL10n.text("connectServer.groupPlaceholder", defaultValue: "Optional, e.g. Production / EU")
        hostField.placeholderString = "files.example.com"
        portField.stringValue = "443"
        userField.placeholderString = "例如：root 或 ubuntu"
        passField.placeholderString = "可选（使用 SSH 私钥时留空）"
        pathField.stringValue = "/"
        pathField.placeholderString = "例如：/ 或 /srv/data"
        proxyJumpField.placeholderString = "可选，例如：bastion 或 user@jump:22"
        skipModePopUp.setCases(ServerSkipRuleOverrideMode.allCases, selected: .inherit, title: \.localizedTitle)
        skipModePopUp.onSelect = { [weak self] _, _ in self?.updateSkipOverrideControls() }
        skipCustomField.placeholderString = GotooL10n.text(
            "connectServer.customSkipPlaceholder",
            defaultValue: "Optional server glob patterns, e.g. *.log, .env"
        )

        hostField.onTextChanged = { [weak self] _ in self?.refreshLocalityStatusHint() }
        portField.onTextChanged = { [weak self] _ in self?.refreshLocalityStatusHint() }
        proxyJumpField.onTextChanged = { [weak self] _ in self?.refreshLocalityStatusHint() }

        savedDivider.frame = NSRect(x: 28, y: 502, width: W - 56, height: 0.5)
        savedDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        savedDivider.autoresizingMask = [.width, .minYMargin]
        content.addSubview(savedDivider)

        let rows: [(String, NSView, CGFloat, CGFloat)] = [
            ("已存配置", savedPopUp, 550, W - 234),
            ("Tailscale", tailscalePopUp, 514, W - 234),
            ("连接名称", nameField, 464, W - 138),
            (GotooL10n.text("connectServer.groupLabel", defaultValue: "Group"), groupField, 428, W - 138),
            ("协议", kindPopUp, 392, 232),
            ("主机地址", hostField, 356, W - 246),
            ("用户名", userField, 320, W - 138),
            ("密码", passField, 284, W - 138),
            ("根路径", pathField, 248, W - 138),
        ]
        for (title, control, y, w) in rows {
            let l = NSTextField.gotooOpticallyCenteredLabel(title, font: DesignTokens.fontSmall(11.5), alignment: .right)
            l.textColor = theme.inkSecondary
            l.frame = NSRect(x: 24, y: y, width: 76, height: 26)
            l.autoresizingMask = [.minYMargin]
            formLabels.append(l)
            content.addSubview(l)

            control.frame = NSRect(x: 108, y: y, width: w, height: 26)
            control.autoresizingMask = [.minYMargin]
            GotooAccessibilityHelpers.associateLabel(l, with: control, fallbackLabel: title)
            content.addSubview(control)
        }

        let portLbl = NSTextField.gotooOpticallyCenteredLabel("端口", font: DesignTokens.fontSmall(11.5), alignment: .right)
        portLbl.textColor = theme.inkSecondary
        portLbl.frame = NSRect(x: W - 132, y: 356, width: 32, height: 26)
        portLbl.autoresizingMask = [.minYMargin]
        formLabels.append(portLbl)
        content.addSubview(portLbl)

        portField.frame = NSRect(x: W - 94, y: 356, width: 64, height: 26)
        portField.autoresizingMask = [.minYMargin]
        GotooAccessibilityHelpers.associateLabel(portLbl, with: portField)
        content.addSubview(portField)

        deleteServerBtn.frame = NSRect(x: W - 118, y: 550, width: 88, height: 26)
        deleteServerBtn.autoresizingMask = [.minYMargin]
        content.addSubview(deleteServerBtn)

        tailscaleSettingsBtn.frame = NSRect(x: W - 118, y: 514, width: 88, height: 26)
        tailscaleSettingsBtn.autoresizingMask = [.minYMargin]
        content.addSubview(tailscaleSettingsBtn)

        tlsCheck.frame = NSRect(x: 348, y: 395, width: max(128, W - 368), height: 20)
        tlsCheck.autoresizingMask = [.minYMargin]
        content.addSubview(tlsCheck)

        tsSSHCheck.frame = NSRect(x: 348, y: 395, width: max(128, W - 368), height: 20)
        tsSSHCheck.autoresizingMask = [.minYMargin]
        tsSSHCheck.isHidden = true
        content.addSubview(tsSSHCheck)

        sshKeyLabel.textColor = theme.inkSecondary
        sshKeyLabel.frame = NSRect(x: 24, y: 212, width: 76, height: 26)
        sshKeyLabel.autoresizingMask = [.minYMargin]
        content.addSubview(sshKeyLabel)
        sshKeyPopUp.frame = NSRect(x: 108, y: 212, width: W - 138, height: 26)
        sshKeyPopUp.autoresizingMask = [.minYMargin]
        GotooAccessibilityHelpers.associateLabel(sshKeyLabel, with: sshKeyPopUp)
        content.addSubview(sshKeyPopUp)

        allowInsecureTLSCheck.frame = NSRect(x: 108, y: 215, width: 180, height: 20)
        allowInsecureTLSCheck.autoresizingMask = [.minYMargin]
        allowInsecureTLSCheck.isHidden = true
        content.addSubview(allowInsecureTLSCheck)

        sshPermLabel.frame = NSRect(x: 108, y: 188, width: W - 234, height: 18)
        sshPermLabel.autoresizingMask = [.minYMargin]
        sshFixPermBtn.frame = NSRect(x: W - 118, y: 186, width: 88, height: 22)
        sshFixPermBtn.autoresizingMask = [.minYMargin]
        content.addSubview(sshPermLabel)
        content.addSubview(sshFixPermBtn)

        proxyJumpLabel.textColor = theme.inkSecondary
        proxyJumpLabel.frame = NSRect(x: 24, y: 152, width: 76, height: 26)
        proxyJumpLabel.autoresizingMask = [.minYMargin]
        content.addSubview(proxyJumpLabel)
        proxyJumpField.frame = NSRect(x: 108, y: 152, width: W - 138, height: 26)
        proxyJumpField.autoresizingMask = [.minYMargin]
        GotooAccessibilityHelpers.associateLabel(proxyJumpLabel, with: proxyJumpField)
        content.addSubview(proxyJumpField)

        skipModeLabel.textColor = theme.inkSecondary
        skipModeLabel.frame = NSRect(x: 24, y: 116, width: 76, height: 26)
        skipModeLabel.autoresizingMask = [.minYMargin]
        content.addSubview(skipModeLabel)
        skipModePopUp.frame = NSRect(x: 108, y: 116, width: W - 138, height: 26)
        skipModePopUp.autoresizingMask = [.minYMargin]
        GotooAccessibilityHelpers.associateLabel(skipModeLabel, with: skipModePopUp)
        content.addSubview(skipModePopUp)

        skipCustomLabel.textColor = theme.inkSecondary
        skipCustomLabel.frame = NSRect(x: 24, y: 80, width: 76, height: 26)
        skipCustomLabel.autoresizingMask = [.minYMargin]
        content.addSubview(skipCustomLabel)
        skipCustomField.frame = NSRect(x: 108, y: 80, width: W - 138, height: 26)
        skipCustomField.autoresizingMask = [.minYMargin]
        GotooAccessibilityHelpers.associateLabel(skipCustomLabel, with: skipCustomField)
        content.addSubview(skipCustomField)

        statusLabel.textColor = theme.inkSecondary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.frame = NSRect(x: 108, y: 59, width: W - 260, height: 18)
        statusLabel.autoresizingMask = [.minYMargin]
        statusLabel.isHidden = true
        content.addSubview(statusLabel)

        viewTranscriptBtn.target = self
        viewTranscriptBtn.action = #selector(viewTranscriptClicked)
        viewTranscriptBtn.frame = NSRect(x: W - 144, y: 56, width: 120, height: 22)
        viewTranscriptBtn.autoresizingMask = [.minYMargin]
        viewTranscriptBtn.isHidden = true
        content.addSubview(viewTranscriptBtn)

        footerDivider.frame = NSRect(x: 0, y: 50, width: W, height: 0.5)
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        footerDivider.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(footerDivider)

        testConnectionBtn.target = self
        testConnectionBtn.action = #selector(testConnectionClicked)
        testConnectionBtn.frame = NSRect(x: 16, y: 11, width: 92, height: 28)

        importBookmarksBtn.target = self
        importBookmarksBtn.action = #selector(openImportBookmarksClicked)
        importBookmarksBtn.frame = NSRect(x: 116, y: 11, width: 136, height: 28)

        let cancelBtn = GotooPillButton(title: "取消", style: .neutral)
        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        cancelBtn.frame = NSRect(x: W - 190, y: 11, width: 82, height: 28)
        let connectBtn = GotooPillButton(title: "连接", style: .accent)
        connectBtn.target = self
        connectBtn.action = #selector(connect)
        connectBtn.keyEquivalent = "\r"
        connectBtn.frame = NSRect(x: W - 100, y: 11, width: 84, height: 28)
        content.addSubview(testConnectionBtn)
        content.addSubview(importBookmarksBtn)
        content.addSubview(cancelBtn)
        content.addSubview(connectBtn)
    }

    public func selectProtocol(_ kind: ServerProtocolKind) {
        kindPopUp.selectCase(kind, in: ServerProtocolKind.allCases)
        kindChanged()
    }

    public func setHostInputForTesting(_ host: String) {
        hostField.stringValue = host
        refreshLocalityStatusHint()
    }

    public func setPortInputForTesting(_ port: String) {
        portField.stringValue = port
        refreshLocalityStatusHint()
    }

    public var savedPopUpItemsForTesting: [String] { savedPopUp.items }
    public var savedPopUpDisabledIndicesForTesting: Set<Int> { savedPopUp.disabledIndices }

    public func triggerConnectForTesting() {
        connect()
    }

    public func prefill(from tailscaleNode: TailscaleNode) {
        editingServerID = nil
        savedPopUp.selectItem(at: 0)
        deleteServerBtn.isEnabled = false
        nameField.stringValue = tailscaleNode.hostName
        groupField.stringValue = ""
        kindPopUp.selectCase(.ssh, in: ServerProtocolKind.allCases)
        hostField.stringValue = tailscaleNode.preferredConnectHost
        portField.stringValue = "22"
        let hostKey = "ts:\(tailscaleNode.id.lowercased())"
        let remembered = AppState.shared.settings.sshPreferredUsernames[hostKey] ?? AppState.shared.settings.sshDefaultUsername
        userField.stringValue = remembered
        pathField.stringValue = ""
        tsSSHCheck.isChecked = tailscaleNode.supportsTailscaleSSH
        updateProtocolControls()
        refreshLocalityStatusHint()
    }

    private func reloadTailscaleNodes() {
        let tsStatus = AppState.shared.tailscaleStatus
        let localIdentity = LocalHostIdentity.current(tailscale: tsStatus)
        tailscaleNodes = tsStatus.peers
            .filter { !localIdentity.shouldExcludeFromRemoteDiscovery(tailscaleNode: $0) }
            .sorted { lhs, rhs in
                if lhs.isOnline != rhs.isOnline { return lhs.isOnline && !rhs.isOnline }
                return lhs.hostName.localizedStandardCompare(rhs.hostName) == .orderedAscending
            }
        var titles = ["从 Tailscale 节点快速填入…"]
        if tailscaleNodes.isEmpty {
            switch tsStatus.state {
            case .notInstalled:
                titles[0] = "Tailscale 未启用（点击右侧设置启用内置服务）"
            case .needsLogin:
                titles[0] = "Tailscale 等待登录（点击右侧设置完成登录）"
            default:
                titles[0] = "暂无可用远程 Tailscale 节点"
            }
            tailscalePopUp.setItems(titles, selectedIndex: 0)
            return
        }
        for node in tailscaleNodes {
            let status = node.isOnline ? (node.ipv4 ?? "在线") : "离线"
            titles.append("\(node.hostName)  [\(status)]")
        }
        tailscalePopUp.setItems(titles, selectedIndex: 0)
    }

    private func pickTailscaleNode() {
        let idx = tailscalePopUp.indexOfSelectedItem - 1
        guard idx >= 0, let node = tailscaleNodes[safe: idx] else { return }
        prefill(from: node)
    }

    public func reloadSaved() {
        savedServers = AppState.shared.settings.savedServers
        var titles: [String] = ["新建服务器配置"]
        var entries: [ServerConnectionConfig?] = [nil]
        var disabledIndices: Set<Int> = []

        let ungrouped = savedServers.filter { $0.groupPath.isEmpty }
        var groupedByKey: [String: (display: String, servers: [ServerConnectionConfig])] = [:]
        for srv in savedServers where !srv.groupPath.isEmpty {
            let display = srv.groupPathDisplayString
            let key = display.lowercased()
            if var bucket = groupedByKey[key] {
                bucket.servers.append(srv)
                groupedByKey[key] = bucket
            } else {
                groupedByKey[key] = (display: display, servers: [srv])
            }
        }

        let sortedGroups = groupedByKey.values.sorted {
            $0.display.localizedStandardCompare($1.display) == .orderedAscending
        }

        for group in sortedGroups {
            disabledIndices.insert(titles.count)
            titles.append("── \(group.display) ──")
            entries.append(nil)
            for srv in group.servers {
                titles.append("    \(srv.name) (\(srv.kind.rawValue))")
                entries.append(srv)
            }
        }

        if !ungrouped.isEmpty {
            if !sortedGroups.isEmpty {
                disabledIndices.insert(titles.count)
                titles.append(
                    "── \(GotooL10n.text("connectServer.ungroupedHeader", defaultValue: "Ungrouped")) ──"
                )
                entries.append(nil)
            }
            for srv in ungrouped {
                let prefix = sortedGroups.isEmpty ? "" : "    "
                titles.append("\(prefix)\(srv.name) (\(srv.kind.rawValue))")
                entries.append(srv)
            }
        }

        savedPopUpEntries = entries
        savedPopUp.setItems(titles, selectedIndex: 0, disabledIndices: disabledIndices)
        deleteServerBtn.isEnabled = false
    }

    @objc private func openImportBookmarksClicked() {
        let controller = BookmarkImportWindowController()
        controller.onImportCompleted = { [weak self] _ in
            self?.reloadSaved()
        }
        bookmarkImportController = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    private func reloadSSHKeys(selecting path: String?, announce: Bool = true) {
        sshCandidates = NetworkService.discoverSSHIdentityFiles()
        selectedSSHKeyPath = path
        var titles = ["不使用私钥（改用密码或系统代理）"]
        for cand in sshCandidates {
            let badge = cand.isPermissionsSecure ? "安全" : "权限过宽"
            titles.append("~/.ssh/\(cand.name)  [\(badge)]")
        }
        if let path, !path.isEmpty, !sshCandidates.contains(where: { $0.path == path }) {
            let name = URL(fileURLWithPath: path).lastPathComponent
            titles.append("自定义：\(name) (\(path))")
            sshCandidates.append(
                NetworkService.SSHIdentityCandidate(
                    path: path,
                    name: name,
                    posixPermissions: FileService.readPOSIXPermissions(for: URL(fileURLWithPath: path)),
                    isPermissionsSecure: ((FileService.readPOSIXPermissions(for: URL(fileURLWithPath: path)) ?? 0o644) & 0o077) == 0
                ))
        }
        titles.append("浏览其他私钥文件…")

        let selIdx: Int
        if let path, let idx = sshCandidates.firstIndex(where: { $0.path == path }) {
            selIdx = idx + 1
        } else {
            selIdx = 0
        }
        sshKeyPopUp.setItems(titles, selectedIndex: selIdx)
        updateSSHPermissionBadge(announce: announce)
    }

    private func updateSSHPermissionBadge(announce: Bool = true) {
        let theme = AppState.shared.resolvedTheme
        guard let keyPath = selectedSSHKeyPath, !keyPath.isEmpty else {
            sshPermLabel.stringValue = "可选从 ~/.ssh/ 选择 id_ed25519 / id_rsa 等私钥"
            sshPermLabel.textColor = theme.inkTertiary
            sshFixPermBtn.isHidden = true
            return
        }
        let perm = FileService.readPOSIXPermissions(for: URL(fileURLWithPath: keyPath))
        let secure = perm.map { ($0 & 0o077) == 0 } ?? false
        if secure {
            sshPermLabel.setAccessibleStatus(
                "✓ 私钥文件权限安全（仅当前用户可读）",
                priority: .medium,
                channel: .fileTools,
                service: announcementService,
                element: window,
                announce: announce
            )
            sshPermLabel.textColor = theme.success
            sshFixPermBtn.isHidden = true
        } else {
            sshPermLabel.setAccessibleStatus(
                "⚠ 私钥文件权限过宽，远程服务器将拒绝连接",
                priority: .high,
                channel: .fileTools,
                service: announcementService,
                element: window,
                announce: announce
            )
            sshPermLabel.textColor = theme.warning
            sshFixPermBtn.isHidden = false
        }
    }

    private func updateProtocolControls(announce: Bool = true) {
        let k = kindPopUp.selectedCase(from: ServerProtocolKind.allCases) ?? .webdav
        let supportsTLS = (k == .webdav || k == .ftp)
        tlsCheck.isHidden = !supportsTLS
        allowInsecureTLSCheck.isHidden = !(supportsTLS && tlsCheck.isChecked)
        tsSSHCheck.isHidden = (k != .ssh)
        let usesSSH = (k == .sftp || k == .ssh)
        sshKeyLabel.isHidden = !usesSSH
        sshKeyPopUp.isHidden = !usesSSH
        proxyJumpLabel.isHidden = !usesSSH
        proxyJumpField.isHidden = !usesSSH
        sshPermLabel.isHidden = !usesSSH
        sshFixPermBtn.isHidden =
            !usesSSH || (selectedSSHKeyPath == nil) || (sshCandidates.first(where: { $0.path == selectedSSHKeyPath })?.isPermissionsSecure ?? true)
        pathField.placeholderString = (k == .ssh) ? "可选初始工作目录（如 ~/projects）" : "例如：/ 或 /srv/data"
        if usesSSH {
            updateSSHPermissionBadge(announce: announce)
        }
        refreshLocalityStatusHint(announce: announce)
        rebuildKeyViewLoop()
    }

    private func refreshLocalityStatusHint(announce: Bool = true) {
        let theme = AppState.shared.resolvedTheme
        let host = hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            if lastValidationError == nil {
                statusLabel.isHidden = true
            }
            return
        }
        let k = kindPopUp.selectedCase(from: ServerProtocolKind.allCases) ?? .webdav
        let port = Int(portField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)) ?? k.defaultPort
        let jump = proxyJumpField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let localIdentity = LocalHostIdentity.current(tailscale: AppState.shared.tailscaleStatus)
        if case .local(let reason) = localIdentity.classifyHost(
            host,
            port: port,
            defaultStandardPort: k.defaultPort,
            proxyJump: jump.isEmpty ? nil : jump
        ), (k == .ssh || k == .sftp || k == .smb) {
            lastValidationError = nil
            statusLabel.setAccessibleStatus(
                "检测到本机地址（\(reason.displayDescription)）· 将直接打开本地目录/终端",
                priority: .low,
                channel: .fileTools,
                service: announcementService,
                element: window,
                announce: announce
            )
            statusLabel.textColor = theme.accent
            statusLabel.isHidden = false
        } else if lastValidationError == nil && !isTestingConnection {
            statusLabel.isHidden = true
        }
    }

    private func showStatus(
        _ message: String,
        color: NSColor,
        isError: Bool = false,
        priority: NSAccessibilityPriorityLevel? = nil
    ) {
        lastValidationError = isError ? message : nil
        let effectivePriority = priority ?? (isError ? .high : .medium)
        statusLabel.setAccessibleStatus(
            message,
            priority: effectivePriority,
            channel: .fileTools,
            service: announcementService,
            element: window
        )
        statusLabel.toolTip = message
        statusLabel.textColor = color
        statusLabel.isHidden = false
        viewTranscriptBtn.isHidden = !isError
    }

    @objc private func viewTranscriptClicked() {
        var userInfo: [AnyHashable: Any] = [:]
        let host = hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !host.isEmpty {
            userInfo["host"] = host
        }
        let kind = kindPopUp.selectedCase(from: ServerProtocolKind.allCases) ?? .webdav
        switch kind {
        case .sftp: userInfo["protocol"] = ProtocolTranscriptProtocol.sftp.rawValue
        case .ssh: userInfo["protocol"] = ProtocolTranscriptProtocol.ssh.rawValue
        case .ftp: userInfo["protocol"] = ProtocolTranscriptProtocol.ftp.rawValue
        case .webdav: userInfo["protocol"] = ProtocolTranscriptProtocol.webdav.rawValue
        case .smb: break
        }
        NotificationCenter.default.post(name: .gotooOpenProtocolTranscript, object: nil, userInfo: userInfo)
    }

    private func buildValidatedConfig() -> Result<(ServerConnectionConfig, String?), FileOpError> {
        let host = hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            return .failure(FileOpError(message: "请输入主机地址或域名"))
        }
        let kind = kindPopUp.selectedCase(from: ServerProtocolKind.allCases) ?? .webdav
        let trimmedPort = portField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let port: Int
        if trimmedPort.isEmpty {
            port = kind.defaultPort
        } else if let parsed = Int(trimmedPort), (1...65535).contains(parsed) {
            port = parsed
        } else {
            return .failure(FileOpError(message: "端口无效，请输入 1–65535 之间的数字"))
        }

        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let usesSSH = (kind == .sftp || kind == .ssh)
        let cleanJump = proxyJumpField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPath = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let basePath = rawPath.isEmpty ? (kind == .ssh ? "" : "/") : rawPath
        let skipMode = skipModePopUp.selectedCase(from: ServerSkipRuleOverrideMode.allCases) ?? .inherit
        let customPatterns = skipCustomField.stringValue
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let resolvedCustomRules: [TransferSkipRule]
        if customPatterns.isEmpty {
            resolvedCustomRules = []
        } else if editingCustomSkipRules.count == 1,
            editingCustomSkipRules[0].patterns == customPatterns
        {
            resolvedCustomRules = editingCustomSkipRules
        } else {
            resolvedCustomRules = [
                TransferSkipRule(
                    name: GotooL10n.text("connectServer.customSkipRuleName", defaultValue: "Server Custom Skip"),
                    isEnabled: true,
                    target: .any,
                    matchField: .name,
                    matchMode: .glob,
                    patterns: customPatterns
                )
            ]
        }
        let cfg = ServerConnectionConfig(
            id: editingServerID ?? UUID(),
            name: name.isEmpty ? host : name,
            kind: kind,
            host: host,
            port: port,
            username: userField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            basePath: basePath,
            useTLS: tlsCheck.isChecked,
            allowInsecureTLS: ((kind == .webdav || kind == .ftp) && tlsCheck.isChecked) && allowInsecureTLSCheck.isChecked,
            sshIdentityFile: usesSSH ? selectedSSHKeyPath : nil,
            proxyJump: (usesSSH && !cleanJump.isEmpty) ? cleanJump : nil,
            useTailscaleSSH: (kind == .ssh) && tsSSHCheck.isChecked,
            groupPath: ServerConnectionConfig.parseGroupPath(groupField.stringValue),
            skipRuleOverrideMode: skipMode,
            disabledSkipPresetKeys: editingDisabledSkipPresetKeys,
            customSkipRules: resolvedCustomRules
        )
        let pwd = passField.stringValue.isEmpty ? nil : passField.stringValue
        return .success((cfg, pwd))
    }

    @objc private func openTailscaleSettingsClicked() {
        onOpenTailscaleSettings?()
    }

    @objc private func testConnectionClicked() {
        let theme = AppState.shared.resolvedTheme
        switch buildValidatedConfig() {
        case .failure(let err):
            showStatus(err.message, color: theme.danger, isError: true)
            return
        case .success(let (cfg, pwd)):
            isTestingConnection = true
            testConnectionBtn.isEnabled = false
            showStatus("正在测试 \(cfg.kind.rawValue) 连接…", color: theme.inkSecondary, priority: .low)
            let tsStatus = AppState.shared.tailscaleStatus
            let route = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: tsStatus)
            let localIdentity = LocalHostIdentity.current(tailscale: tsStatus)
            Task { @MainActor [weak self] in
                let res = await NetworkService.testConnection(
                    config: cfg,
                    password: pwd,
                    tailscaleRoute: route,
                    localIdentity: localIdentity
                )
                guard let self else { return }
                self.isTestingConnection = false
                self.testConnectionBtn.isEnabled = true
                let t = AppState.shared.resolvedTheme
                switch res {
                case .success(let summary):
                    self.showStatus("✓ \(summary)", color: t.success, priority: .medium)
                case .failure(let err):
                    self.showStatus("✗ \(err.message)", color: t.danger, isError: true)
                    if let mismatch = err.sshHostKeyMismatch {
                        let decision = await SSHHostKeyRecoverySheetController.present(
                            info: mismatch,
                            in: self.window,
                            onViewTranscript: { [weak self] in
                                self?.viewTranscriptClicked()
                            }
                        )
                        switch decision {
                        case .cancel:
                            break
                        case .replaceKeyAndReconnect:
                            let removed = await SSHHostKeyService.removeKnownHostKey(
                                host: mismatch.host,
                                port: mismatch.port
                            )
                            switch removed {
                            case .success:
                                self.testConnectionClicked()
                            case .failure(let removeErr):
                                self.showStatus("✗ \(removeErr.message)", color: AppState.shared.resolvedTheme.danger, isError: true)
                            }
                        case .trustUnknownKeyAndConnect(let fingerprints):
                            let trusted = SSHHostKeyService.trustUnknownHostKey(
                                host: mismatch.host,
                                port: mismatch.port,
                                fingerprints: fingerprints
                            )
                            switch trusted {
                            case .success:
                                self.testConnectionClicked()
                            case .failure(let trustErr):
                                self.showStatus("✗ \(trustErr.message)", color: AppState.shared.resolvedTheme.danger, isError: true)
                            }
                        }
                    }
                }
            }
        }
    }

    private func updateSkipOverrideControls() {
        let mode = skipModePopUp.selectedCase(from: ServerSkipRuleOverrideMode.allCases) ?? .inherit
        let enabled = (mode != .disableAll)
        skipCustomField.textField.isEnabled = enabled
        skipCustomField.alphaValue = enabled ? 1.0 : 0.5
    }

    @objc private func pickSaved() {
        let idx = savedPopUp.indexOfSelectedItem
        guard idx >= 0, let entry = savedPopUpEntries[safe: idx], let cfg = entry else {
            editingServerID = nil
            editingDisabledSkipPresetKeys = []
            editingCustomSkipRules = []
            groupField.stringValue = ""
            skipModePopUp.selectCase(.inherit, in: ServerSkipRuleOverrideMode.allCases)
            skipCustomField.stringValue = ""
            updateSkipOverrideControls()
            deleteServerBtn.isEnabled = false
            return
        }
        editingServerID = cfg.id
        editingDisabledSkipPresetKeys = cfg.disabledSkipPresetKeys
        editingCustomSkipRules = cfg.customSkipRules
        deleteServerBtn.isEnabled = true
        nameField.stringValue = cfg.name
        groupField.stringValue = cfg.groupPathDisplayString
        kindPopUp.selectCase(cfg.kind, in: ServerProtocolKind.allCases)
        hostField.stringValue = cfg.host
        portField.stringValue = "\(cfg.port)"
        userField.stringValue = cfg.username
        pathField.stringValue = cfg.basePath
        proxyJumpField.stringValue = cfg.proxyJump ?? ""
        skipModePopUp.selectCase(cfg.skipRuleOverrideMode, in: ServerSkipRuleOverrideMode.allCases)
        skipCustomField.stringValue = cfg.customSkipRules.flatMap(\.patterns).joined(separator: ", ")
        updateSkipOverrideControls()
        tlsCheck.isChecked = cfg.useTLS
        allowInsecureTLSCheck.isChecked = cfg.allowInsecureTLS
        tsSSHCheck.isChecked = cfg.useTailscaleSSH
        passField.stringValue = KeychainHelper.loadPassword(account: cfg.id.uuidString) ?? ""
        reloadSSHKeys(selecting: cfg.sshIdentityFile)
        updateProtocolControls()
    }

    @objc private func deleteSaved() {
        guard let id = editingServerID else { return }
        AppState.shared.deleteServer(id: id)
        editingServerID = nil
        editingDisabledSkipPresetKeys = []
        editingCustomSkipRules = []
        nameField.stringValue = ""
        groupField.stringValue = ""
        hostField.stringValue = ""
        userField.stringValue = ""
        passField.stringValue = ""
        pathField.stringValue = "/"
        skipModePopUp.selectCase(.inherit, in: ServerSkipRuleOverrideMode.allCases)
        skipCustomField.stringValue = ""
        updateSkipOverrideControls()
        allowInsecureTLSCheck.isChecked = false
        reloadSaved()
        refreshLocalityStatusHint()
    }

    @objc private func kindChanged() {
        let k = kindPopUp.selectedCase(from: ServerProtocolKind.allCases) ?? .webdav
        portField.stringValue = "\(k.defaultPort)"
        if k == .webdav {
            tlsCheck.isChecked = true
        } else if k == .ftp {
            tlsCheck.isChecked = false
        }
        if k == .ssh && pathField.stringValue == "/" {
            pathField.stringValue = ""
        } else if k != .ssh && pathField.stringValue.isEmpty {
            pathField.stringValue = "/"
        }
        updateProtocolControls()
    }

    @objc private func sshKeyChanged() {
        let idx = sshKeyPopUp.indexOfSelectedItem
        if idx == sshKeyPopUp.items.count - 1 {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.showsHiddenFiles = true
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
            let previousPath = selectedSSHKeyPath
            let hostWindow = window
            Task { @MainActor [weak self] in
                let url = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow)
                guard let self else { return }
                if let url {
                    self.reloadSSHKeys(selecting: url.path)
                } else {
                    self.reloadSSHKeys(selecting: self.selectedSSHKeyPath ?? previousPath)
                }
            }
            return
        }
        let candIdx = idx - 1
        selectedSSHKeyPath = (candIdx >= 0) ? sshCandidates[safe: candIdx]?.path : nil
        updateSSHPermissionBadge()
    }

    @objc private func fixSSHPermissions() {
        guard let path = selectedSSHKeyPath else { return }
        switch NetworkService.fixSSHKeyPermissions(path: path) {
        case .success:
            reloadSSHKeys(selecting: path)
        case .failure(let err):
            sshPermLabel.setAccessibleStatus(
                err.message,
                priority: .high,
                channel: .fileTools,
                service: announcementService,
                element: window
            )
            sshPermLabel.textColor = AppState.shared.resolvedTheme.danger
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        announcementService.cancelPending(for: .fileTools)
        window?.close()
    }

    @objc private func cancel() {
        announcementService.cancelPending(for: .fileTools)
        window?.close()
    }

    @objc private func connect() {
        let theme = AppState.shared.resolvedTheme
        switch buildValidatedConfig() {
        case .failure(let err):
            showStatus(err.message, color: theme.danger, isError: true)
            return
        case .success(let (cfg, pwd)):
            lastValidationError = nil
            AppState.shared.saveServer(cfg, password: pwd)
            onConnect?(cfg, pwd)
            window?.close()
        }
    }
}

// MARK: - SSH 快速连接弹窗（支持 user@host[:port]、Tailscale 节点与 ~/.ssh/config）

@MainActor
public final class SSHQuickConnectWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable {

    public var onConnectEmbedded: ((SSHLaunchTarget, String?) -> Void)?
    public var onConnectExternal: ((SSHProcessSpec) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    private let card = GotooCardView(frame: .zero)
    let presetPopUp = GotooPopUpButton(frame: .zero)
    let targetField = GotooCapsuleTextField(frame: .zero)
    let portField = GotooCapsuleTextField(frame: .zero)
    let keyPopUp = GotooPopUpButton(frame: .zero)
    let jumpField = GotooCapsuleTextField(frame: .zero)
    let remotePathField = GotooCapsuleTextField(frame: .zero)
    let tsSSHCheck = GotooCheckBox(title: "优先使用 Tailscale SSH", isChecked: false)
    let errorLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), alignment: .left)
    let cancelBtn = GotooPillButton(title: "取消", style: .neutral, tooltip: "取消 (Esc)")
    let extBtn = GotooPillButton(title: "外部终端", style: .neutral, tooltip: "在外部终端打开 SSH")
    let embBtn = GotooPillButton(title: "内置终端连接", style: .accent, tooltip: "在内置终端连接 (↵)")
    public private(set) var formRowViews: [(label: NSTextField, control: NSView)] = []
    public private(set) var lastValidationError: String?

    private var presetTargets: [(label: String, target: SSHLaunchTarget)] = []
    private var sshKeys: [NetworkService.SSHIdentityCandidate] = []
    private var selectedPresetTarget: SSHLaunchTarget?
    private var selectedPresetDefaultKeyPath: String?
    private var headerTitleLabel: NSTextField?
    private var headerSubLabel: NSTextField?

    public init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 472, height: 344),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "SSH 快速连接"
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI()
        registerForThemeUpdates()
        applyTheme()
        reloadPresetsAndKeys()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func preferredInitialFirstResponder() -> NSView? {
        targetField.textField
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        headerTitleLabel?.textColor = theme.inkPrimary
        headerSubLabel?.textColor = theme.inkTertiary
        for row in formRowViews {
            row.label.textColor = theme.inkSecondary
        }
        errorLabel.textColor = theme.danger
        for field in [targetField, portField, jumpField, remotePathField] {
            field.applyTheme()
        }
        card.needsDisplay = true
        presetPopUp.needsDisplay = true
        keyPopUp.needsDisplay = true
        tsSSHCheck.needsDisplay = true
        cancelBtn.needsDisplay = true
        extBtn.needsDisplay = true
        embBtn.needsDisplay = true
    }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let W = content.bounds.width
        let H = content.bounds.height

        let title = NSTextField.gotooOpticallyCenteredLabel("SSH 快速连接", font: DesignTokens.fontTitle(15), alignment: .left)
        title.textColor = theme.inkPrimary
        title.frame = NSRect(x: 20, y: H - 30, width: W - 40, height: 20)
        headerTitleLabel = title
        content.addSubview(title)

        let sub = NSTextField.gotooOpticallyCenteredLabel(
            "输入 user@host[:port]，或直接选择 Tailscale / ~/.ssh/config 主机", font: DesignTokens.fontSmall(11), alignment: .left)
        sub.textColor = theme.inkTertiary
        sub.frame = NSRect(x: 20, y: H - 48, width: W - 40, height: 16)
        headerSubLabel = sub
        content.addSubview(sub)

        card.frame = NSRect(x: 16, y: 52, width: W - 32, height: H - 110)
        content.addSubview(card)

        presetPopUp.onSelect = { [weak self] _, _ in self?.presetPicked() }
        targetField.placeholderString = "例如：ubuntu@prod-server 或 100.64.0.10"
        portField.stringValue = "22"
        jumpField.placeholderString = "可选 ProxyJump，例如：bastion"
        remotePathField.placeholderString = "可选初始远程目录，例如：~/workspace"

        formRowViews.removeAll()
        let rows: [(String, NSView, CGFloat, CGFloat)] = [
            ("快速选择", presetPopUp, 246, W - 138),
            ("连接目标", targetField, 210, W - 246),
            ("SSH 私钥", keyPopUp, 174, W - 138),
            ("跳板机", jumpField, 138, W - 138),
            ("初始路径", remotePathField, 102, W - 138),
        ]
        for (labelText, control, y, w) in rows {
            let l = NSTextField.gotooOpticallyCenteredLabel(
                labelText,
                font: DesignTokens.fontSmall(11.5),
                alignment: .right
            )
            l.textColor = theme.inkSecondary
            l.frame = NSRect(x: 24, y: y, width: 76, height: 26)
            content.addSubview(l)

            control.frame = NSRect(x: 108, y: y, width: w, height: 26)
            GotooAccessibilityHelpers.associateLabel(l, with: control, fallbackLabel: labelText)
            content.addSubview(control)
            formRowViews.append((label: l, control: control))
        }

        let portLbl = NSTextField.gotooOpticallyCenteredLabel(
            "端口",
            font: DesignTokens.fontSmall(11.5),
            alignment: .right
        )
        portLbl.textColor = theme.inkSecondary
        portLbl.frame = NSRect(x: W - 132, y: 210, width: 32, height: 26)
        content.addSubview(portLbl)

        portField.frame = NSRect(x: W - 94, y: 210, width: 64, height: 26)
        GotooAccessibilityHelpers.associateLabel(portLbl, with: portField)
        content.addSubview(portField)
        formRowViews.append((label: portLbl, control: portField))

        tsSSHCheck.frame = NSRect(x: 108, y: 68, width: 220, height: 20)
        content.addSubview(tsSSHCheck)

        errorLabel.textColor = theme.danger
        errorLabel.isHidden = true
        errorLabel.frame = NSRect(x: 16, y: 14, width: max(60, W - 322), height: 28)
        content.addSubview(errorLabel)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        cancelBtn.toolTip = "取消 (Esc)"
        cancelBtn.frame = NSRect(x: W - 300, y: 14, width: 74, height: 28)

        extBtn.target = self
        extBtn.action = #selector(connectExternal)
        extBtn.toolTip = "在外部终端打开 SSH"
        extBtn.frame = NSRect(x: W - 218, y: 14, width: 92, height: 28)

        embBtn.target = self
        embBtn.action = #selector(connectEmbedded)
        embBtn.keyEquivalent = "\r"
        embBtn.toolTip = "在内置终端连接 (↵)"
        embBtn.frame = NSRect(x: W - 118, y: 14, width: 102, height: 28)

        content.addSubview(cancelBtn)
        content.addSubview(extBtn)
        content.addSubview(embBtn)
    }

    private func reloadPresetsAndKeys() {
        presetTargets.removeAll()
        var titles = ["手动输入连接信息"]

        let tsStatus = AppState.shared.tailscaleStatus
        let localIdentity = LocalHostIdentity.current(tailscale: tsStatus)
        let sortedOnlinePeers = tsStatus.onlinePeers
            .filter { !localIdentity.shouldExcludeFromRemoteDiscovery(tailscaleNode: $0) }
            .sorted { lhs, rhs in
                lhs.hostName.localizedStandardCompare(rhs.hostName) == .orderedAscending
            }

        for node in sortedOnlinePeers {
            let tag = node.supportsTailscaleSSH ? "Tailscale SSH" : (node.ipv4 ?? "Tailscale")
            let target = SSHLaunchTarget.tailscaleNode(node, username: nil, useTailscaleSSH: node.supportsTailscaleSSH)
            presetTargets.append(("\(node.hostName) (\(tag))", target))
            titles.append("Tailscale · \(node.hostName) (\(tag))")
        }
        for srv in AppState.shared.settings.savedServers where srv.kind == .ssh || srv.kind == .sftp {
            let target = SSHLaunchTarget.savedServer(srv)
            let suffix = localIdentity.classify(serverConfig: srv).isLocal ? "本机 · \(srv.host)" : srv.host
            presetTargets.append((srv.name, target))
            titles.append("已存 · \(srv.name) (\(suffix))")
        }
        for entry in AppState.shared.sshConfigHosts where !localIdentity.shouldExcludeFromRemoteDiscovery(sshConfigHost: entry) {
            let target = SSHLaunchTarget.sshConfigHost(entry)
            presetTargets.append((entry.alias, target))
            titles.append("SSH Config · \(entry.alias) (\(entry.subtitle))")
        }
        presetPopUp.setItems(titles, selectedIndex: 0)

        sshKeys = NetworkService.discoverSSHIdentityFiles()
        rebuildKeyPopUpItems(selectingPath: nil)
    }

    private func rebuildKeyPopUpItems(selectingPath: String?) {
        var keyTitles = ["自动 / ssh-agent"]
        for cand in sshKeys {
            keyTitles.append("~/.ssh/\(cand.name)")
        }
        var selectedIdx = 0
        if let raw = selectingPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let expanded = (raw as NSString).expandingTildeInPath
            if let existingIdx = sshKeys.firstIndex(where: {
                ($0.path as NSString).expandingTildeInPath == expanded || $0.path == raw
            }) {
                selectedIdx = existingIdx + 1
            } else {
                let customName = URL(fileURLWithPath: expanded).lastPathComponent
                let customCand = NetworkService.SSHIdentityCandidate(
                    path: expanded,
                    name: customName,
                    posixPermissions: nil,
                    isPermissionsSecure: true
                )
                sshKeys.append(customCand)
                keyTitles.append(raw)
                selectedIdx = sshKeys.count
            }
        }
        keyPopUp.setItems(keyTitles, selectedIndex: selectedIdx)
    }

    func selectPresetTarget(_ target: SSHLaunchTarget) {
        selectedPresetTarget = target
        applyPresetFields(for: target)
    }

    func presetPicked() {
        clearValidationError()
        let idx = presetPopUp.indexOfSelectedItem - 1
        guard idx >= 0, let chosen = presetTargets[safe: idx] else {
            selectedPresetTarget = nil
            selectedPresetDefaultKeyPath = nil
            keyPopUp.selectItem(at: 0)
            return
        }
        selectedPresetTarget = chosen.target
        applyPresetFields(for: chosen.target)
    }

    private func applyPresetFields(for target: SSHLaunchTarget) {
        switch target {
        case .tailscaleNode(let node, let overrideUser, let useTS):
            let remembered = overrideUser ?? AppState.shared.settings.sshPreferredUsernames[target.hostKey] ?? AppState.shared.settings.sshDefaultUsername
            targetField.stringValue = remembered.isEmpty ? node.preferredConnectHost : "\(remembered)@\(node.preferredConnectHost)"
            portField.stringValue = "22"
            jumpField.stringValue = ""
            tsSSHCheck.isChecked = useTS
            rebuildKeyPopUpItems(selectingPath: nil)
            selectedPresetDefaultKeyPath = nil
        case .savedServer(let cfg):
            targetField.stringValue = cfg.username.isEmpty ? cfg.host : "\(cfg.username)@\(cfg.host)"
            portField.stringValue = "\(cfg.port)"
            jumpField.stringValue = cfg.proxyJump ?? ""
            tsSSHCheck.isChecked = cfg.useTailscaleSSH
            if remotePathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !cfg.basePath.isEmpty, cfg.basePath != "/"
            {
                remotePathField.stringValue = cfg.basePath
            }
            rebuildKeyPopUpItems(selectingPath: cfg.sshIdentityFile)
            let keyIdx = keyPopUp.indexOfSelectedItem - 1
            selectedPresetDefaultKeyPath = (keyIdx >= 0) ? sshKeys[safe: keyIdx]?.path : nil
        case .sshConfigHost(let entry):
            targetField.stringValue = entry.alias
            portField.stringValue = "\(entry.port ?? 22)"
            jumpField.stringValue = entry.proxyJump ?? ""
            tsSSHCheck.isChecked = false
            rebuildKeyPopUpItems(selectingPath: entry.identityFile)
            let keyIdx = keyPopUp.indexOfSelectedItem - 1
            selectedPresetDefaultKeyPath = (keyIdx >= 0) ? sshKeys[safe: keyIdx]?.path : nil
        case .quickConnect:
            selectedPresetDefaultKeyPath = nil
        }
    }

    func resolveTarget() -> (SSHLaunchTarget, String?)? {
        let rawTarget = targetField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawTarget.isEmpty else { return nil }
        let trimmedPort = portField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = trimmedPort.isEmpty ? 22 : Int(trimmedPort), (1...65535).contains(port) else {
            return nil
        }
        let keyIdx = keyPopUp.indexOfSelectedItem - 1
        let selectedKey = (keyIdx >= 0) ? sshKeys[safe: keyIdx]?.path : nil
        let jump = jumpField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let remotePath = remotePathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPath = remotePath.isEmpty ? nil : remotePath

        if case .tailscaleNode(let node, _, _) = selectedPresetTarget,
            let parsed = SSHConnectionService.parseQuickConnectSpec(rawTarget, defaultPort: port),
            parsed.host == node.preferredConnectHost || parsed.host == node.hostName,
            parsed.port == 22,
            selectedKey == nil,
            jump.isEmpty
        {
            if !parsed.username.isEmpty {
                AppState.shared.rememberSSHUsername(parsed.username, forHostKey: selectedPresetTarget!.hostKey)
            }
            return (.tailscaleNode(node, username: parsed.username.isEmpty ? nil : parsed.username, useTailscaleSSH: tsSSHCheck.isChecked), cleanPath)
        }

        if case .sshConfigHost(let entry) = selectedPresetTarget,
            rawTarget == entry.alias,
            port == (entry.port ?? 22),
            selectedKey == selectedPresetDefaultKeyPath,
            jump == (entry.proxyJump ?? ""),
            !tsSSHCheck.isChecked
        {
            return (.sshConfigHost(entry), cleanPath)
        }

        if case .savedServer(let cfg) = selectedPresetTarget,
            let parsed = SSHConnectionService.parseQuickConnectSpec(rawTarget, defaultPort: port),
            parsed.host == cfg.host,
            parsed.port == cfg.port,
            parsed.username == cfg.username,
            selectedKey == selectedPresetDefaultKeyPath,
            jump == (cfg.proxyJump ?? ""),
            tsSSHCheck.isChecked == cfg.useTailscaleSSH
        {
            return (.savedServer(cfg), cleanPath)
        }

        guard let parsed = SSHConnectionService.parseQuickConnectSpec(rawTarget, defaultPort: port) else {
            return nil
        }
        let target = SSHLaunchTarget.quickConnect(
            host: parsed.host,
            port: parsed.port,
            username: parsed.username,
            identityFile: selectedKey,
            proxyJump: jump.isEmpty ? nil : jump,
            remotePath: cleanPath
        )
        if !parsed.username.isEmpty {
            AppState.shared.rememberSSHUsername(parsed.username, forHostKey: target.hostKey)
        }
        return (target, cleanPath)
    }

    private func showValidationError(_ message: String, announce: Bool = true) {
        lastValidationError = message
        errorLabel.setAccessibleStatus(
            message,
            priority: .high,
            channel: .fileTools,
            service: announcementService,
            element: window,
            announce: announce
        )
        errorLabel.toolTip = message
        errorLabel.isHidden = false
    }

    private func clearValidationError() {
        lastValidationError = nil
        errorLabel.stringValue = ""
        errorLabel.toolTip = nil
        errorLabel.isHidden = true
    }

    public func windowWillClose(_ notification: Notification) {
        announcementService.cancelPending(for: .fileTools)
    }

    public override func cancelOperation(_ sender: Any?) {
        announcementService.cancelPending(for: .fileTools)
        window?.close()
    }

    @objc private func cancel() {
        announcementService.cancelPending(for: .fileTools)
        window?.close()
    }

    @objc func connectEmbedded() {
        guard let (target, remotePath) = resolveTarget() else {
            showValidationError("请输入有效的连接目标与端口")
            return
        }
        let settings = AppState.shared.settings
        let tsStatus = AppState.shared.tailscaleStatus
        let preferredUser = settings.sshPreferredUsernames[target.hostKey] ?? settings.sshDefaultUsername
        let dialRoute = TailscaleService.resolveDialRoute(forHost: target.effectiveHost, snapshot: tsStatus)
        switch SSHConnectionService.buildLaunchSpec(
            for: target,
            initialRemotePath: remotePath,
            tailscaleCLIPath: settings.customTailscaleCLIPath.isEmpty ? nil : settings.customTailscaleCLIPath,
            fallbackUsername: preferredUser,
            tailscaleDialRoute: dialRoute
        ) {
        case .success:
            clearValidationError()
            window?.close()
            onConnectEmbedded?(target, remotePath)
        case .failure(let err):
            showValidationError(err.message)
            AppState.shared.setStatus(err.message, severity: .error, announce: false)
        }
    }

    @objc func connectExternal() {
        guard let (target, remotePath) = resolveTarget() else {
            showValidationError("请输入有效的连接目标与端口")
            return
        }
        let settings = AppState.shared.settings
        let tsStatus = AppState.shared.tailscaleStatus
        let preferredUser = settings.sshPreferredUsernames[target.hostKey] ?? settings.sshDefaultUsername
        let dialRoute = TailscaleService.resolveDialRoute(forHost: target.effectiveHost, snapshot: tsStatus)
        switch SSHConnectionService.buildLaunchSpec(
            for: target,
            initialRemotePath: remotePath,
            tailscaleCLIPath: settings.customTailscaleCLIPath.isEmpty ? nil : settings.customTailscaleCLIPath,
            fallbackUsername: preferredUser,
            tailscaleDialRoute: dialRoute
        ) {
        case .success(let spec):
            clearValidationError()
            window?.close()
            onConnectExternal?(spec)
        case .failure(let err):
            showValidationError(err.message)
            AppState.shared.setStatus(err.message, severity: .error, announce: false)
        }
    }
}

// MARK: - 9. 加密归档密码输入表

@MainActor
public final class ArchivePasswordPromptSheetController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable {

    internal static var testPasswordProvider: (@MainActor (_ archiveName: String, _ isRetry: Bool) -> String?)?

    public var announcementService: AccessibilityAnnouncementService = .shared
    public var onComplete: ((String?) -> Void)?

    private let archiveName: String
    private let formCard = GotooCardView(frame: .zero)
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField
    private let passwordLabel: NSTextField
    private let passwordField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let errorLabel: NSTextField
    private let footerDivider = HairlineView(frame: .zero)
    private let cancelBtn: GotooPillButton
    private let confirmBtn: GotooPillButton
    private var didComplete = false

    public init(archiveName: String, isRetry: Bool = false, errorMessage: String? = nil) {
        self.archiveName = archiveName
        let titleText = GotooL10n.text(
            "archive.password.title",
            defaultValue: "Enter Archive Password"
        )
        let subtitleText = String(
            format: GotooL10n.text(
                "archive.password.subtitle",
                defaultValue: "“%@” is password-protected. The password is kept in memory for this session only."
            ),
            archiveName
        )
        let labelText = GotooL10n.text("archive.password.label", defaultValue: "Password")
        self.titleLabel = NSTextField.gotooOpticallyCenteredLabel(
            titleText,
            font: DesignTokens.fontSection(13),
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        self.subtitleLabel = NSTextField(wrappingLabelWithString: subtitleText)
        self.passwordLabel = NSTextField.gotooOpticallyCenteredLabel(
            labelText,
            font: DesignTokens.fontSmall(11.5),
            alignment: .right
        )
        self.errorLabel = NSTextField.gotooOpticallyCenteredLabel(
            "",
            font: DesignTokens.fontSmall(11),
            alignment: .left,
            lineBreakMode: .byTruncatingTail
        )
        self.cancelBtn = GotooPillButton(
            title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .neutral
        )
        self.confirmBtn = GotooPillButton(
            title: GotooL10n.text("archive.password.unlock", defaultValue: "Unlock"),
            style: .accent
        )

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 204),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = titleText
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self

        buildUI()
        if let errorMessage, !errorMessage.isEmpty {
            showError(errorMessage, announce: false)
        } else if isRetry {
            showError(
                GotooL10n.text(
                    "archive.password.retryMessage",
                    defaultValue: "Incorrect password. Please try again."
                ),
                announce: false
            )
        }
        registerForThemeUpdates()
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func preferredInitialFirstResponder() -> NSView? {
        passwordField.textField
    }

    public static func presentSheet(
        in parentWindow: NSWindow?,
        archiveName: String,
        isRetry: Bool = false,
        errorMessage: String? = nil
    ) async -> String? {
        if let provider = testPasswordProvider {
            return provider(archiveName, isRetry)
        }

        let controller = ArchivePasswordPromptSheetController(
            archiveName: archiveName,
            isRetry: isRetry,
            errorMessage: errorMessage
        )
        guard let sheetWindow = controller.window else { return nil }

        if let parentWindow, WindowSheetCoordinator.hasVisibleHostWindow(preferred: parentWindow) {
            var submittedPassword: String?
            controller.onComplete = { [weak sheetWindow] password in
                submittedPassword = password
                if let sheetWindow {
                    WindowSheetCoordinator.endSheet(
                        sheetWindow,
                        returnCode: password != nil ? .OK : .cancel
                    )
                }
            }
            let response = await WindowSheetCoordinator.presentCustomSheet(sheetWindow, in: parentWindow)
            if response != .OK {
                controller.finish(with: nil)
                return nil
            }
            return submittedPassword
        }

        return await withCheckedContinuation { continuation in
            var resumed = false
            controller.onComplete = { [weak sheetWindow] password in
                guard !resumed else { return }
                resumed = true
                sheetWindow?.orderOut(nil)
                _ = controller
                continuation.resume(returning: password)
            }

            controller.showWindow(nil)
            sheetWindow.center()
            sheetWindow.makeKeyAndOrderFront(nil)
            sheetWindow.makeFirstResponder(controller.preferredInitialFirstResponder())
        }
    }

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        let w = content.bounds.width
        let h = content.bounds.height

        formCard.showsShadow = false
        formCard.frame = NSRect(x: 16, y: 54, width: w - 32, height: h - 70)
        content.addSubview(formCard)

        titleLabel.frame = NSRect(x: 28, y: h - 46, width: w - 56, height: 18)
        content.addSubview(titleLabel)

        subtitleLabel.font = DesignTokens.fontSmall(11.5)
        subtitleLabel.frame = NSRect(x: 28, y: h - 84, width: w - 56, height: 34)
        content.addSubview(subtitleLabel)

        let labelW = max(64, ceil(passwordLabel.intrinsicContentSize.width) + 4)
        let fieldX = 28 + labelW + 10
        let fieldW = max(180, w - fieldX - 28)

        passwordLabel.frame = NSRect(x: 28, y: 86, width: labelW, height: 26)
        content.addSubview(passwordLabel)

        passwordField.placeholderString = GotooL10n.text(
            "archive.password.placeholder",
            defaultValue: "Enter archive password"
        )
        passwordField.frame = NSRect(x: fieldX, y: 86, width: fieldW, height: 26)
        passwordField.onTextChanged = { [weak self] _ in
            self?.clearError()
        }
        passwordField.onSubmit = { [weak self] _ in
            self?.confirmClicked()
        }
        GotooAccessibilityHelpers.associateLabel(passwordLabel, with: passwordField)
        content.addSubview(passwordField)

        errorLabel.frame = NSRect(x: fieldX, y: 62, width: fieldW, height: 18)
        errorLabel.isHidden = true
        content.addSubview(errorLabel)

        footerDivider.frame = NSRect(x: 0, y: 46, width: w, height: 0.5)
        content.addSubview(footerDivider)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancelClicked)
        confirmBtn.target = self
        confirmBtn.action = #selector(confirmClicked)
        confirmBtn.keyEquivalent = "\r"

        let okW = max(84, ceil(confirmBtn.intrinsicContentSize.width) + 10)
        let cancelW = max(76, ceil(cancelBtn.intrinsicContentSize.width) + 10)
        confirmBtn.frame = NSRect(x: w - okW - 16, y: 10, width: okW, height: 28)
        cancelBtn.frame = NSRect(x: confirmBtn.frame.minX - cancelW - 8, y: 10, width: cancelW, height: 28)
        content.addSubview(cancelBtn)
        content.addSubview(confirmBtn)
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        titleLabel.textColor = theme.inkPrimary
        subtitleLabel.textColor = theme.inkSecondary
        passwordLabel.textColor = theme.inkSecondary
        errorLabel.textColor = theme.danger
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        passwordField.applyTheme()
        formCard.needsDisplay = true
        cancelBtn.needsDisplay = true
        confirmBtn.needsDisplay = true
    }

    private func showError(_ message: String, announce: Bool) {
        errorLabel.setAccessibleStatus(
            message,
            priority: .high,
            channel: .fileTools,
            service: announcementService,
            element: window,
            announce: announce
        )
        errorLabel.toolTip = message
        errorLabel.isHidden = false
    }

    private func clearError() {
        errorLabel.stringValue = ""
        errorLabel.toolTip = nil
        errorLabel.isHidden = true
    }

    private func finish(with password: String?) {
        guard !didComplete else { return }
        didComplete = true
        passwordField.stringValue = ""
        announcementService.cancelPending(for: .fileTools)
        let completion = onComplete
        onComplete = nil
        completion?(password)
    }

    public func windowWillClose(_ notification: Notification) {
        finish(with: nil)
    }

    public override func cancelOperation(_ sender: Any?) {
        finish(with: nil)
    }

    @objc private func cancelClicked() {
        finish(with: nil)
    }

    @objc private func confirmClicked() {
        let entered = passwordField.stringValue
        guard !entered.isEmpty else {
            showError(
                GotooL10n.text("archive.password.emptyError", defaultValue: "Please enter a password."),
                announce: true
            )
            return
        }
        finish(with: entered)
    }
}
