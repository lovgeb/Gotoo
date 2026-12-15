import AppKit
import GotooAI

/// 安全事务执行器：将用户审批通过的 `AIActionPlan` 落地为真实 APFS 操作，并记录至 `TransactionJournal`。
public enum AIPlanExecutor {

    public struct ExecutionReport: Sendable {
        public let transactionID: UUID?
        public let succeededCount: Int
        public let skippedCount: Int
        public let errors: [String]
        public let succeededOperationIDs: Set<UUID>

        public init(
            transactionID: UUID?,
            succeededCount: Int,
            skippedCount: Int,
            errors: [String],
            succeededOperationIDs: Set<UUID> = []
        ) {
            self.transactionID = transactionID
            self.succeededCount = succeededCount
            self.skippedCount = skippedCount
            self.errors = errors
            self.succeededOperationIDs = succeededOperationIDs
        }
    }

    public static func execute(
        plan: AIActionPlan,
        journal: TransactionJournal?,
        settings: AISettings = AISettings(),
        allowedRoot: URL? = nil
    ) -> ExecutionReport {
        let effectiveRoots = allowedRoot.map { [$0] } ?? PrivacyGuard.enforcedAllowedRoots(for: plan, settings: settings)
        let safePlan = PrivacyGuard.validatePlan(plan, settings: settings, allowedRoots: effectiveRoots)
        let approvedOps = safePlan.operations.filter(\.isApproved)
        guard !approvedOps.isEmpty else {
            return ExecutionReport(
                transactionID: nil,
                succeededCount: 0,
                skippedCount: safePlan.operations.count,
                errors: [],
                succeededOperationIDs: []
            )
        }

        let fm = FileManager.default
        let txID = UUID()
        var executedRecords: [TransactionOpRecord] = []
        var succeededOperationIDs: Set<UUID> = []
        var errors: [String] = []
        var seq = 0

        for op in approvedOps {
            switch op.kind {
            case .createDirectory:
                guard let dst = op.destinationURL else { continue }
                guard
                    let canonicalDst = PrivacyGuard.validatedCanonicalURL(
                        dst,
                        settings: settings,
                        allowedRoots: effectiveRoots
                    )
                else {
                    errors.append("路径安全校验失败：\(dst.lastPathComponent)")
                    continue
                }
                var isExistingDir: ObjCBool = false
                if !fm.fileExists(atPath: canonicalDst.path, isDirectory: &isExistingDir) {
                    do {
                        try fm.createDirectory(at: canonicalDst, withIntermediateDirectories: true)
                        executedRecords.append(
                            TransactionOpRecord(
                                txID: txID, seq: seq, kind: .createDirectory, srcPath: nil, dstPath: canonicalDst.path
                            ))
                        succeededOperationIDs.insert(op.id)
                        seq += 1
                    } catch {
                        errors.append("\(dst.lastPathComponent)：\(error.localizedDescription)")
                    }
                } else if isExistingDir.boolValue {
                    succeededOperationIDs.insert(op.id)
                }

            case .move, .rename:
                guard let src = op.sourceURL, let dst = op.destinationURL else { continue }
                if op.kind == .rename && !PrivacyGuard.hasSameParentDirectory(src, dst) {
                    errors.append("重命名不允许跨目录：\(src.lastPathComponent)")
                    continue
                }
                guard
                    let canonicalSrc = PrivacyGuard.validatedCanonicalURL(
                        src,
                        settings: settings,
                        allowedRoots: effectiveRoots
                    ),
                    let canonicalDst = PrivacyGuard.validatedCanonicalURL(
                        dst,
                        settings: settings,
                        allowedRoots: effectiveRoots
                    )
                else {
                    errors.append("路径安全校验失败：\(dst.lastPathComponent)")
                    continue
                }
                guard fm.fileExists(atPath: canonicalSrc.path) else { continue }
                if fm.fileExists(atPath: canonicalDst.path) && canonicalSrc.path.lowercased() != canonicalDst.path.lowercased() {
                    errors.append("目标已存在：\(dst.lastPathComponent)")
                    continue
                }
                do {
                    let parentDir = canonicalDst.deletingLastPathComponent()
                    guard
                        PrivacyGuard.validatedCanonicalURL(
                            parentDir,
                            settings: settings,
                            allowedRoots: effectiveRoots
                        ) != nil
                    else {
                        errors.append("路径安全校验失败：\(dst.lastPathComponent)")
                        continue
                    }
                    try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                    guard
                        let finalSrc = PrivacyGuard.validatedCanonicalURL(
                            src,
                            settings: settings,
                            allowedRoots: effectiveRoots
                        ),
                        let finalDst = PrivacyGuard.validatedCanonicalURL(
                            dst,
                            settings: settings,
                            allowedRoots: effectiveRoots
                        )
                    else {
                        errors.append("路径安全校验失败：\(dst.lastPathComponent)")
                        continue
                    }
                    try fm.moveItem(at: finalSrc, to: finalDst)
                    executedRecords.append(
                        TransactionOpRecord(
                            txID: txID, seq: seq, kind: op.kind, srcPath: finalSrc.path, dstPath: finalDst.path
                        ))
                    succeededOperationIDs.insert(op.id)
                    seq += 1
                } catch {
                    errors.append("\(src.lastPathComponent)：\(error.localizedDescription)")
                }

            case .moveToTrash:
                guard let src = op.sourceURL, fm.fileExists(atPath: src.path) else { continue }
                do {
                    var resulting: NSURL?
                    try fm.trashItem(at: src, resultingItemURL: &resulting)
                    let trashedPath = (resulting as URL?)?.path
                    executedRecords.append(
                        TransactionOpRecord(
                            txID: txID, seq: seq, kind: .moveToTrash, srcPath: src.path, dstPath: nil, trashedPath: trashedPath
                        ))
                    succeededOperationIDs.insert(op.id)
                    seq += 1
                } catch {
                    errors.append("\(src.lastPathComponent)：\(error.localizedDescription)")
                }

            case .updateFinderTags:
                guard let src = op.sourceURL, fm.fileExists(atPath: src.path) else { continue }
                let oldTags = (try? src.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
                let prevJSON = (try? String(data: JSONEncoder().encode(oldTags), encoding: .utf8)) ?? "[]"
                let merged = Array(Set(oldTags + op.commentOrTags)).sorted()
                do {
                    try (src as NSURL).setResourceValue(merged, forKey: .tagNamesKey)
                    executedRecords.append(
                        TransactionOpRecord(
                            txID: txID, seq: seq, kind: .updateFinderTags, srcPath: src.path, dstPath: nil, prevMetadataJSON: prevJSON
                        ))
                    succeededOperationIDs.insert(op.id)
                    seq += 1
                } catch {
                    errors.append("\(src.lastPathComponent)：\(error.localizedDescription)")
                }

            case .updateFinderComment:
                guard let src = op.sourceURL, fm.fileExists(atPath: src.path) else { continue }
                let oldComment = FileService.readFinderComment(for: src)
                let newComment = op.commentOrTags.joined(separator: " ")
                switch FileService.writeFinderComment(newComment, for: src) {
                case .success:
                    executedRecords.append(
                        TransactionOpRecord(
                            txID: txID, seq: seq, kind: .updateFinderComment, srcPath: src.path, dstPath: nil, prevMetadataJSON: oldComment
                        ))
                    succeededOperationIDs.insert(op.id)
                    seq += 1
                case .failure(let err):
                    errors.append("\(src.lastPathComponent)：\(err.message)")
                }
            }
        }

        var recordedID: UUID?
        if let journal, !executedRecords.isEmpty {
            _ = try? journal.recordTransaction(
                id: txID,
                origin: plan.origin.displayTitle,
                title: plan.title,
                ops: executedRecords
            )
            recordedID = txID
        }

        let skipped = safePlan.operations.count - executedRecords.count - errors.count
        return ExecutionReport(
            transactionID: recordedID,
            succeededCount: executedRecords.count,
            skippedCount: max(0, skipped),
            errors: errors,
            succeededOperationIDs: succeededOperationIDs
        )
    }
}

/// Ghost-Diff Staging Canvas（Human-in-the-Loop 幽灵差异审阅画布）。
/// 任何 AI 规划、视觉去重或外部 MCP Agent 提案，一律经由此界面逐条确认后再落盘。
@MainActor
public final class GhostDiffWindowController: NSWindowController {

    private var plan: AIActionPlan
    public var onApprove: ((AIActionPlan) -> Void)?
    public var onOpenAIPreferences: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    public static let reviewAnnouncementDebounce: TimeInterval = 0.20

    private let originIconBg = BackgroundView(frame: .zero)
    private let originIconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let providerBadge = GotooStatusBadge(frame: .zero)
    private let cloudBadge = GotooStatusBadge(frame: .zero)
    private let providerBadgeStack = NSStackView()
    private let fallbackBanner = BackgroundView(frame: .zero)
    private let fallbackIcon = GotooCenteredSymbolView(symbol: "exclamationmark.triangle.fill", pointSize: 12.5, weight: .semibold, accessibilityLabel: "回退提示")
    private let fallbackLabel = NSTextField(wrappingLabelWithString: "")
    private let openAIPrefsBtn = GotooPillButton(title: "AI 设置…", style: .neutral)
    private let statsLabel = NSTextField(labelWithString: "")
    private let conflictBadge = GotooStatusBadge(frame: .zero)

    private let selectAllBtn = GotooPillButton(title: "全选", style: .neutral)
    private let safeOnlyBtn = GotooPillButton(title: "仅无冲突", style: .neutral)
    private let clearAllBtn = GotooPillButton(title: "清空", style: .neutral)
    private let batchStack = NSStackView()

    private let tableContainer = BackgroundView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let table = GhostDiffTableView(frame: .zero)
    private let footerDivider = HairlineView(frame: .zero)
    private let footerHint = NSTextField(labelWithString: "Space 切换勾选 · ⌘⏎ 执行 · 执行后可在时间轴一键回滚")
    private let cancelBtn = GotooPillButton(title: "取消", style: .neutral)
    private let applyBtn = GotooPillButton(title: "批准并执行", style: .accent)

    public var isSafeOnlyButtonHidden: Bool { safeOnlyBtn.isHidden }
    public var providerBadgeTextForTesting: String { providerBadge.text }
    public var isCloudBadgeHiddenForTesting: Bool { cloudBadge.isHidden }
    public var isFallbackBannerHiddenForTesting: Bool { fallbackBanner.isHidden }
    public var fallbackBannerTextForTesting: String { fallbackLabel.stringValue }
    public func triggerOpenAIPreferencesForTesting() { openAIPreferencesClicked() }

    private var hasFallbackReason: Bool {
        !(plan.fallbackReason ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(plan: AIActionPlan) {
        self.plan = plan
        let listH = CGFloat(max(2, min(plan.operations.count, 8))) * 54 + 6
        let bannerExtraH: CGFloat = !(plan.fallbackReason ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 52 : 0
        let initialH = min(660, max(400, 178 + bannerExtraH + listH))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: initialH),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Ghost-Diff 预演审批 — \(plan.origin.displayTitle)"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 620, height: 380)
        super.init(window: window)
        buildUI()
        refreshUI()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func symbolName(for origin: PlanOrigin) -> String {
        switch origin {
        case .spatialMaterialize: return "folder.badge.gearshape"
        case .intentOmnibar: return "wand.and.stars"
        case .autoInbox: return "tray.2.fill"
        case .dedupeStudio: return "square.on.square.dashed"
        case .mcpAgent: return "bolt.horizontal.circle"
        case .semanticRename: return "textformat.abc"
        case .manualBatch: return "checklist"
        }
    }

    private func buildUI() {
        guard let window, let root = window.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        window.appearance = theme.appearance
        window.backgroundColor = theme.windowBackground
        root.wantsLayer = true
        root.layer?.backgroundColor = theme.windowBackground.cgColor

        originIconBg.cornerRadius = 9
        originIconBg.backgroundColor = theme.accentSoft
        originIconView.imageScaling = .scaleProportionallyUpOrDown
        if let sym = NSImage(systemSymbolName: Self.symbolName(for: plan.origin), accessibilityDescription: plan.origin.displayTitle) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
            let styled = sym.withSymbolConfiguration(cfg) ?? sym
            styled.isTemplate = true
            originIconView.image = styled
        }
        originIconView.contentTintColor = theme.accent
        originIconView.translatesAutoresizingMaskIntoConstraints = false
        originIconBg.addSubview(originIconView)
        NSLayoutConstraint.activate([
            originIconView.centerXAnchor.constraint(equalTo: originIconBg.centerXAnchor),
            originIconView.centerYAnchor.constraint(equalTo: originIconBg.centerYAnchor),
            originIconView.widthAnchor.constraint(equalToConstant: 20),
            originIconView.heightAnchor.constraint(equalToConstant: 20),
        ])

        titleLabel.font = DesignTokens.fontTitle(16)
        titleLabel.textColor = theme.inkPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.stringValue = plan.title
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        providerBadge.setContentHuggingPriority(.required, for: .horizontal)
        providerBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        cloudBadge.setContentHuggingPriority(.required, for: .horizontal)
        cloudBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        providerBadgeStack.orientation = .horizontal
        providerBadgeStack.spacing = 6
        providerBadgeStack.detachesHiddenViews = true
        providerBadgeStack.addArrangedSubview(providerBadge)
        providerBadgeStack.addArrangedSubview(cloudBadge)

        summaryLabel.font = DesignTokens.fontSmall(12)
        summaryLabel.textColor = theme.inkTertiary
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.stringValue = plan.summary

        fallbackBanner.cornerRadius = 8
        fallbackBanner.borderWidth = 0.5
        fallbackBanner.isHidden = !hasFallbackReason

        fallbackLabel.font = DesignTokens.fontSmall(11.5)
        fallbackLabel.lineBreakMode = .byWordWrapping
        fallbackLabel.maximumNumberOfLines = 2
        fallbackLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if let reason = plan.fallbackReason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            fallbackLabel.stringValue = "已回退至本地规则引擎：\(reason)"
        }

        openAIPrefsBtn.controlSize = .small
        openAIPrefsBtn.font = DesignTokens.fontMicro(11)
        openAIPrefsBtn.horizontalPadding = 10
        openAIPrefsBtn.verticalPadding = 3
        openAIPrefsBtn.target = self
        openAIPrefsBtn.action = #selector(openAIPreferencesClicked)
        openAIPrefsBtn.setContentHuggingPriority(.required, for: .horizontal)
        openAIPrefsBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        for v: NSView in [fallbackIcon, fallbackLabel, openAIPrefsBtn] {
            v.translatesAutoresizingMaskIntoConstraints = false
            fallbackBanner.addSubview(v)
        }
        NSLayoutConstraint.activate([
            fallbackIcon.leadingAnchor.constraint(equalTo: fallbackBanner.leadingAnchor, constant: 10),
            fallbackIcon.centerYAnchor.constraint(equalTo: fallbackBanner.centerYAnchor),
            fallbackIcon.widthAnchor.constraint(equalToConstant: 16),
            fallbackIcon.heightAnchor.constraint(equalToConstant: 16),

            fallbackLabel.leadingAnchor.constraint(equalTo: fallbackIcon.trailingAnchor, constant: 8),
            fallbackLabel.topAnchor.constraint(equalTo: fallbackBanner.topAnchor, constant: 8),
            fallbackLabel.bottomAnchor.constraint(equalTo: fallbackBanner.bottomAnchor, constant: -8),
            fallbackLabel.trailingAnchor.constraint(lessThanOrEqualTo: openAIPrefsBtn.leadingAnchor, constant: -10),

            openAIPrefsBtn.trailingAnchor.constraint(equalTo: fallbackBanner.trailingAnchor, constant: -10),
            openAIPrefsBtn.centerYAnchor.constraint(equalTo: fallbackBanner.centerYAnchor),
            openAIPrefsBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.minPointerTarget),
        ])

        statsLabel.font = DesignTokens.fontMonoDigits(12, weight: .medium)
        statsLabel.textColor = theme.inkPrimary

        for b in [selectAllBtn, safeOnlyBtn, clearAllBtn] {
            b.controlSize = .small
            b.font = DesignTokens.fontMicro(11)
            b.horizontalPadding = 9
            b.verticalPadding = 3
            b.target = self
        }
        selectAllBtn.action = #selector(selectAllOps)
        safeOnlyBtn.action = #selector(selectSafeOpsOnly)
        clearAllBtn.action = #selector(clearAllOps)

        batchStack.orientation = .horizontal
        batchStack.spacing = 6
        batchStack.detachesHiddenViews = true
        batchStack.addArrangedSubview(selectAllBtn)
        batchStack.addArrangedSubview(safeOnlyBtn)
        batchStack.addArrangedSubview(clearAllBtn)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("diff"))
        col.width = 700
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.style = .plain
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 54
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = false
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.onSpacePressed = { [weak self] row in
            self?.toggleOperation(at: row)
        }

        tableContainer.cornerRadius = 10
        tableContainer.borderWidth = 0.5
        tableContainer.backgroundColor = theme.canvasBackground
        tableContainer.borderColor = theme.paneBorderOuter
        tableContainer.clipsToBounds = true

        let clipView = VerticalOnlyClipView()
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        tableContainer.addSubview(scrollView)

        footerDivider.lineColor = theme.hairline

        footerHint.font = DesignTokens.fontSmall(11)
        footerHint.textColor = theme.inkTertiary
        footerHint.lineBreakMode = .byTruncatingTail

        cancelBtn.keyEquivalent = "\u{1B}"
        cancelBtn.target = self
        cancelBtn.action = #selector(cancelPlan)

        applyBtn.keyEquivalent = "\r"
        applyBtn.keyEquivalentModifierMask = [.command]
        applyBtn.target = self
        applyBtn.action = #selector(approvePlan)

        for v: NSView in [
            originIconBg, titleLabel, providerBadgeStack, summaryLabel, fallbackBanner,
            statsLabel, conflictBadge, batchStack, tableContainer,
            footerDivider, footerHint, cancelBtn, applyBtn,
        ] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }

        var constraints: [NSLayoutConstraint] = [
            originIconBg.topAnchor.constraint(equalTo: root.topAnchor, constant: 34),
            originIconBg.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            originIconBg.widthAnchor.constraint(equalToConstant: 36),
            originIconBg.heightAnchor.constraint(equalToConstant: 36),

            titleLabel.topAnchor.constraint(equalTo: originIconBg.topAnchor, constant: -1),
            titleLabel.leadingAnchor.constraint(equalTo: originIconBg.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: providerBadgeStack.leadingAnchor, constant: -10),

            providerBadgeStack.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            providerBadgeStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            summaryLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            summaryLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            summaryLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            statsLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),

            conflictBadge.centerYAnchor.constraint(equalTo: statsLabel.centerYAnchor),
            conflictBadge.leadingAnchor.constraint(equalTo: statsLabel.trailingAnchor, constant: 8),

            batchStack.centerYAnchor.constraint(equalTo: statsLabel.centerYAnchor),
            batchStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            batchStack.leadingAnchor.constraint(greaterThanOrEqualTo: conflictBadge.trailingAnchor, constant: 12),

            tableContainer.topAnchor.constraint(equalTo: statsLabel.bottomAnchor, constant: 10),
            tableContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            tableContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            tableContainer.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -12),

            scrollView.topAnchor.constraint(equalTo: tableContainer.topAnchor, constant: 2),
            scrollView.leadingAnchor.constraint(equalTo: tableContainer.leadingAnchor, constant: 2),
            scrollView.trailingAnchor.constraint(equalTo: tableContainer.trailingAnchor, constant: -2),
            scrollView.bottomAnchor.constraint(equalTo: tableContainer.bottomAnchor, constant: -2),

            footerDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: applyBtn.topAnchor, constant: -12),
            footerDivider.heightAnchor.constraint(equalToConstant: 0.5),

            footerHint.centerYAnchor.constraint(equalTo: applyBtn.centerYAnchor),
            footerHint.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            footerHint.trailingAnchor.constraint(lessThanOrEqualTo: cancelBtn.leadingAnchor, constant: -12),

            applyBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            applyBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            cancelBtn.centerYAnchor.constraint(equalTo: applyBtn.centerYAnchor),
            cancelBtn.trailingAnchor.constraint(equalTo: applyBtn.leadingAnchor, constant: -8),
        ]

        if hasFallbackReason {
            constraints.append(contentsOf: [
                fallbackBanner.topAnchor.constraint(equalTo: originIconBg.bottomAnchor, constant: 10),
                fallbackBanner.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
                fallbackBanner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
                statsLabel.topAnchor.constraint(equalTo: fallbackBanner.bottomAnchor, constant: 12),
            ])
        } else {
            constraints.append(
                statsLabel.topAnchor.constraint(equalTo: originIconBg.bottomAnchor, constant: 14)
            )
        }
        NSLayoutConstraint.activate(constraints)
        updateAttributionAndBannerAppearance(theme: theme)
    }

    private func refreshUI(reloadRows: Bool = true, announce: Bool = false) {
        let theme = AppState.shared.resolvedTheme
        let approved = plan.approvedCount
        let total = plan.operations.count
        let conflicts = plan.conflictCount
        statsLabel.stringValue = "已选 \(approved) / \(total) 项"
        let conflictText: String
        if conflicts > 0 {
            conflictText = "\(conflicts) 项冲突"
            conflictBadge.configure(text: "⚠ \(conflictText)", tint: theme.warning)
        } else {
            conflictText = "零冲突"
            conflictBadge.configure(text: "✓ \(conflictText)", tint: theme.success)
        }
        safeOnlyBtn.isHidden = (conflicts == 0)
        applyBtn.title = "批准并执行 (\(approved))"
        applyBtn.isEnabled = approved > 0
        if reloadRows {
            table.reloadData()
        }
        if announce {
            let message = "已选 \(approved) / \(total) 项，\(conflictText)"
            announcementService.announce(
                message,
                priority: .medium,
                channel: .ghostDiff,
                debounceInterval: Self.reviewAnnouncementDebounce,
                element: window
            )
        }
    }

    private func updateAttributionAndBannerAppearance(theme: ResolvedTheme) {
        let providerLabel = plan.providerName.trimmingCharacters(in: .whitespacesAndNewlines)
        providerBadge.configure(
            text: providerLabel.isEmpty ? "Gotoo 本地引擎" : providerLabel,
            tint: plan.isCloudSuggestion ? theme.accent : theme.inkSecondary
        )
        if plan.isCloudSuggestion {
            cloudBadge.configure(text: "☁ 云端建议", tint: theme.warning)
            cloudBadge.isHidden = false
        } else {
            cloudBadge.configure(text: "", tint: theme.warning)
            cloudBadge.isHidden = true
        }

        let warnBg = theme.warning.scalingAlpha(by: theme.isDark ? 0.16 : 0.10)
        fallbackBanner.backgroundColor = warnBg
        fallbackBanner.borderColor = theme.warning.scalingAlpha(by: theme.isDark ? 0.42 : 0.30)
        let warnInk = theme.warning.blendedToEnsureContrast(
            over: warnBg.composited(over: theme.windowBackground),
            minimumRatio: 4.5,
            target: theme.inkPrimary
        )
        fallbackIcon.tintColor = warnInk
        fallbackLabel.textColor = warnInk
        openAIPrefsBtn.applyTheme()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        scrollView.applyThemeToScrollers()
        originIconBg.backgroundColor = theme.accentSoft
        originIconView.contentTintColor = theme.accent
        titleLabel.textColor = theme.inkPrimary
        summaryLabel.textColor = theme.inkSecondary
        statsLabel.textColor = theme.inkPrimary
        tableContainer.backgroundColor = theme.canvasBackground
        tableContainer.borderColor = theme.paneBorderOuter
        footerDivider.lineColor = theme.hairline
        footerHint.textColor = theme.inkTertiary
        updateAttributionAndBannerAppearance(theme: theme)
        for btn in [selectAllBtn, safeOnlyBtn, clearAllBtn, cancelBtn, applyBtn] {
            btn.applyTheme()
        }
        refreshUI()
    }

    public override func cancelOperation(_ sender: Any?) {
        announcementService.cancelPending(for: .ghostDiff)
        close()
    }

    @objc internal func selectAllOps() {
        for idx in plan.operations.indices { plan.operations[idx].isApproved = true }
        refreshUI(announce: true)
    }

    @objc internal func selectSafeOpsOnly() {
        for idx in plan.operations.indices {
            plan.operations[idx].isApproved = !plan.operations[idx].hasConflict
        }
        refreshUI(announce: true)
    }

    @objc internal func clearAllOps() {
        for idx in plan.operations.indices { plan.operations[idx].isApproved = false }
        refreshUI(announce: true)
    }

    @objc private func openAIPreferencesClicked() {
        onOpenAIPreferences?()
    }

    @objc private func cancelPlan() {
        announcementService.cancelPending(for: .ghostDiff)
        close()
    }

    @objc private func approvePlan() {
        announcementService.cancelPending(for: .ghostDiff)
        applyBtn.isEnabled = false
        let finalPlan = plan
        close()
        onApprove?(finalPlan)
    }

    @objc internal func toggleRowCheck(_ sender: GotooCheckBox) {
        let idx = sender.tag
        guard plan.operations.indices.contains(idx) else { return }
        plan.operations[idx].isApproved = sender.isChecked
        refreshUI(reloadRows: false, announce: true)
        table.reloadData(forRowIndexes: IndexSet(integer: idx), columnIndexes: IndexSet(integer: 0))
    }

    internal func toggleOperation(at row: Int) {
        guard plan.operations.indices.contains(row) else { return }
        plan.operations[row].isApproved.toggle()
        refreshUI(reloadRows: false, announce: true)
        table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
    }
}

private final class GhostDiffTableView: NSTableView {
    var onSpacePressed: ((Int) -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 && selectedRow >= 0 {
            onSpacePressed?(selectedRow)
            return
        }
        super.keyDown(with: event)
    }
}

extension GhostDiffWindowController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        plan.operations.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        Reuse.row(tableView, GhostDiffRowView.self)
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let op = plan.operations[safe: row] else { return nil }
        let cell = Reuse.cell(tableView, GhostDiffRowCell.self)
        cell.configure(
            op: op,
            rowIndex: row,
            isLastRow: row == plan.operations.count - 1,
            target: self,
            action: #selector(toggleRowCheck(_:))
        )
        return cell
    }
}

@MainActor
private final class GhostDiffRowView: NSTableRowView {
    private var hovered = false

    override var isSelected: Bool { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 4, dy: 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        if isSelected {
            theme.rowSelected.setFill()
            path.fill()
        } else if hovered {
            theme.rowHover.setFill()
            path.fill()
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {}
}

@MainActor
private final class GhostDiffRowCell: NSTableCellView {
    private let check = GotooCheckBox(title: "", isChecked: false)
    private let iconView = NSImageView()
    private let kindBadge = GotooStatusBadge(frame: .zero)
    private let pathLabel = NSTextField(labelWithString: "")
    private let rationaleLabel = NSTextField(labelWithString: "")
    private let confLabel = NSTextField(labelWithString: "")
    private let divider = HairlineView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        pathLabel.font = DesignTokens.fontMedium(13)
        pathLabel.lineBreakMode = .byTruncatingMiddle
        rationaleLabel.font = DesignTokens.fontSmall(11.5)
        rationaleLabel.lineBreakMode = .byTruncatingTail
        confLabel.font = DesignTokens.fontMonoDigits(11)
        confLabel.alignment = .right
        for v: NSView in [check, iconView, kindBadge, pathLabel, rationaleLabel, confLabel, divider] {
            addSubview(v)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let w = bounds.width
        let checkSize = DesignTokens.minPointerTarget
        check.frame = NSRect(x: 11, y: floor((bounds.height - checkSize) / 2), width: checkSize, height: checkSize)
        iconView.frame = NSRect(x: 40, y: 15, width: 24, height: 24)
        confLabel.frame = NSRect(x: w - 14 - 36, y: 20, width: 36, height: 14)
        let badgeW = max(54, kindBadge.intrinsicContentSize.width)
        kindBadge.frame = NSRect(x: confLabel.frame.minX - 8 - badgeW, y: 18, width: badgeW, height: 18)
        let textX: CGFloat = 74
        let textW = max(120, kindBadge.frame.minX - textX - 12)
        pathLabel.frame = NSRect(x: textX, y: 28, width: textW, height: 18)
        rationaleLabel.frame = NSRect(x: textX, y: 9, width: textW, height: 15)
        divider.frame = NSRect(x: textX, y: 0, width: max(0, w - textX - 14), height: 0.5)
    }

    private static func shortenPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home {
            return "~"
        }
        let homePrefix = home.hasSuffix("/") ? home : home + "/"
        if path.hasPrefix(homePrefix) {
            return "~/" + String(path.dropFirst(homePrefix.count))
        }
        return path
    }

    func configure(op: AIFileOperation, rowIndex: Int, isLastRow: Bool, target: AnyObject?, action: Selector) {
        let theme = AppState.shared.resolvedTheme
        check.isChecked = op.isApproved
        check.tag = rowIndex
        check.target = target
        check.action = action
        divider.lineColor = theme.hairline
        divider.isHidden = isLastRow

        let kindTint: NSColor
        switch op.kind {
        case .moveToTrash:
            kindTint = theme.danger
        case .createDirectory:
            kindTint = theme.success
        case .rename, .move:
            kindTint = theme.accent
        case .updateFinderTags:
            kindTint = theme.accent
        case .updateFinderComment:
            kindTint = theme.inkSecondary
        }
        kindBadge.configure(
            text: op.kind.displayName,
            tint: op.isApproved ? kindTint : (op.hasConflict ? kindTint : theme.inkTertiary)
        )

        if op.kind == .createDirectory {
            if let sym = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: "新建文件夹") {
                let cfg = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)
                let styled = sym.withSymbolConfiguration(cfg) ?? sym
                styled.isTemplate = true
                iconView.image = styled
            }
            iconView.contentTintColor = theme.success
        } else if op.kind == .updateFinderTags {
            if let sym = NSImage(systemSymbolName: "tag.fill", accessibilityDescription: "标签") {
                let cfg = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
                let styled = sym.withSymbolConfiguration(cfg) ?? sym
                styled.isTemplate = true
                iconView.image = styled
            }
            let firstTag = op.commentOrTags.first ?? ""
            let tagTint = FileService.finderTagColor(for: firstTag)
            iconView.contentTintColor = tagTint == .secondaryLabelColor ? theme.accent : tagTint
        } else if let src = op.sourceURL {
            if FileManager.default.fileExists(atPath: src.path) {
                iconView.image = NSWorkspace.shared.icon(forFile: src.path)
                iconView.contentTintColor = nil
            } else {
                iconView.image = ThumbnailService.shared.immediateIcon(for: FileEntry(url: src, isDirectory: false), size: 24)
                iconView.contentTintColor = nil
            }
        } else {
            iconView.image = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
            iconView.contentTintColor = theme.inkSecondary
        }

        let srcName = op.sourceURL?.lastPathComponent ?? ""
        let dstName = op.destinationURL?.lastPathComponent ?? ""
        let shortSrc = op.sourceURL.map { Self.shortenPath($0.path) } ?? srcName
        let shortDest = op.destinationURL.map { Self.shortenPath($0.path) } ?? ""
        let shortParent = op.destinationURL.map { Self.shortenPath($0.deletingLastPathComponent().path) } ?? ""
        let conflictPrefix = op.hasConflict ? "⚠ 同名冲突 · " : ""

        switch op.kind {
        case .createDirectory:
            pathLabel.stringValue = "新建文件夹「\(dstName)」"
            rationaleLabel.stringValue = "\(shortDest) · \(op.rationale)"
            toolTip = shortDest
        case .move:
            pathLabel.stringValue = srcName
            rationaleLabel.stringValue = "\(conflictPrefix)移至 \(shortParent)"
            toolTip = "\(shortSrc) → \(shortDest)"
        case .rename:
            pathLabel.stringValue = "\(srcName)  →  \(dstName)"
            let parentSummary = shortParent.isEmpty ? "" : "\(shortParent) · "
            rationaleLabel.stringValue = "\(conflictPrefix)\(parentSummary)\(op.rationale)"
            toolTip = "\(shortSrc) → \(shortDest)"
        case .moveToTrash:
            pathLabel.stringValue = srcName
            rationaleLabel.stringValue = "移入废纸篓 · \(shortSrc) · \(op.rationale)"
            toolTip = shortSrc
        case .updateFinderTags:
            let payload = op.commentOrTags.joined(separator: "、")
            pathLabel.stringValue = payload.isEmpty ? "「\(srcName)」更新标签" : "「\(srcName)」添加标签：\(payload)"
            rationaleLabel.stringValue = "\(shortSrc) · \(op.rationale)"
            toolTip = shortSrc
        case .updateFinderComment:
            pathLabel.stringValue = srcName
            let payload = op.commentOrTags.joined(separator: ", ")
            rationaleLabel.stringValue = payload.isEmpty ? "\(shortSrc) · \(op.rationale)" : "\(shortSrc) · \(payload) · \(op.rationale)"
            toolTip = shortSrc
        }

        let conflictTone = theme.warning.blendedToEnsureContrast(
            over: theme.surfaceRaised,
            minimumRatio: 4.6,
            target: theme.inkPrimary
        )
        let normalPrimary = op.isApproved ? theme.inkPrimary : theme.inkTertiary
        pathLabel.textColor = op.hasConflict ? conflictTone : normalPrimary
        rationaleLabel.textColor = op.hasConflict ? conflictTone : theme.inkTertiary

        confLabel.stringValue = "\(Int((op.confidence * 100).rounded()))%"
        confLabel.textColor = theme.inkTertiary

        iconView.alphaValue = op.isApproved ? 1.0 : (op.hasConflict ? 0.85 : 0.65)
        kindBadge.alphaValue = 1.0
        confLabel.alphaValue = 1.0
        pathLabel.alphaValue = 1.0
        rationaleLabel.alphaValue = 1.0
        needsLayout = true
    }
}
