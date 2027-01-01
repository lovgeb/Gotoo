import AppKit
import GotooAI

/// 安全事务执行器：将用户审批通过的 `AIActionPlan` 落地为真实 APFS 操作，并记录至 `TransactionJournal`。
public enum AIPlanExecutor {

    public struct FailedOperation: Sendable, Equatable {
        public let operation: AIFileOperation
        public let fileName: String
        public let reason: String

        public init(operation: AIFileOperation, fileName: String, reason: String) {
            self.operation = operation
            self.fileName = fileName
            self.reason = reason
        }
    }

    public struct ExecutionReport: Sendable {
        public let transactionID: UUID?
        public let succeededCount: Int
        public let skippedCount: Int
        public let errors: [String]
        public let succeededOperationIDs: Set<UUID>
        public let failedOperations: [FailedOperation]

        public init(
            transactionID: UUID?,
            succeededCount: Int,
            skippedCount: Int,
            errors: [String],
            succeededOperationIDs: Set<UUID> = [],
            failedOperations: [FailedOperation] = []
        ) {
            self.transactionID = transactionID
            self.succeededCount = succeededCount
            self.skippedCount = skippedCount
            self.errors = errors
            self.succeededOperationIDs = succeededOperationIDs
            self.failedOperations = failedOperations
        }

        public func makeRetryPlan(from originalPlan: AIActionPlan) -> AIActionPlan? {
            guard !failedOperations.isEmpty else { return nil }
            let retryOps = failedOperations.map { item -> AIFileOperation in
                var op = item.operation
                op.isApproved = true
                return op
            }
            return AIActionPlan(
                origin: originalPlan.origin,
                title: String(
                    format: GotooL10n.text("ghostDiff.retryPlan.title", defaultValue: "Retry Failed Items — %@"),
                    originalPlan.title
                ),
                summary: String(
                    format: GotooL10n.text(
                        "ghostDiff.retryPlan.summary",
                        defaultValue: "Contains only the %d failed file operations from the previous run for re-confirmation"
                    ),
                    retryOps.count
                ),
                providerName: originalPlan.providerName,
                isCloudSuggestion: originalPlan.isCloudSuggestion,
                operations: retryOps,
                fallbackReason: originalPlan.fallbackReason,
                attemptedProviders: originalPlan.attemptedProviders,
                privacySkippedCount: originalPlan.privacySkippedCount
            )
        }
    }

    public static func execute(
        plan: AIActionPlan,
        journal: TransactionJournal?,
        settings: AISettings = AISettings(),
        allowedRoot: URL? = nil
    ) -> ExecutionReport {
        let effectiveRoots = allowedRoot.map { [$0] } ?? PrivacyGuard.enforcedAllowedRoots(for: plan, settings: settings)
        let safePlan = PrivacyGuard.validatePlan(
            plan,
            settings: settings,
            allowedRoots: effectiveRoots,
            requireExistingSource: false
        )
        let approvedOps = safePlan.operations.filter(\.isApproved)
        guard !approvedOps.isEmpty else {
            return ExecutionReport(
                transactionID: nil,
                succeededCount: 0,
                skippedCount: safePlan.operations.count,
                errors: [],
                succeededOperationIDs: [],
                failedOperations: []
            )
        }

        let fm = FileManager.default
        let txID = UUID()
        var executedRecords: [TransactionOpRecord] = []
        var succeededOperationIDs: Set<UUID> = []
        var errors: [String] = []
        var failedOperations: [FailedOperation] = []
        var seq = 0

        func recordFailure(op: AIFileOperation, fileName: String, reason: String, legacyError: String) {
            errors.append(legacyError)
            failedOperations.append(FailedOperation(operation: op, fileName: fileName, reason: reason))
        }

        for op in approvedOps {
            switch op.kind {
            case .createDirectory:
                guard let dst = op.destinationURL else { continue }
                guard
                    let canonicalDst = validatedCanonicalURL(
                        dst,
                        for: op,
                        fileName: dst.lastPathComponent,
                        settings: settings,
                        allowedRoots: effectiveRoots,
                        recordFailure: recordFailure
                    )
                else { continue }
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
                        recordMappedError(
                            error,
                            for: op,
                            fileName: dst.lastPathComponent,
                            recordFailure: recordFailure
                        )
                    }
                } else if isExistingDir.boolValue {
                    succeededOperationIDs.insert(op.id)
                }

            case .move, .rename:
                guard let src = op.sourceURL, let dst = op.destinationURL else { continue }
                if op.kind == .rename && !PrivacyGuard.hasSameParentDirectory(src, dst) {
                    recordFailure(
                        op: op,
                        fileName: src.lastPathComponent,
                        reason: GotooL10n.text(
                            "ghostDiff.error.renameCrossDirReason",
                            defaultValue: "Rename cannot move across folders"
                        ),
                        legacyError: String(
                            format: GotooL10n.text(
                                "ghostDiff.error.renameCrossDirLegacy",
                                defaultValue: "Rename cannot move across folders: %@"
                            ),
                            src.lastPathComponent
                        )
                    )
                    continue
                }
                guard
                    let canonicalSrc = validatedCanonicalURL(
                        src,
                        for: op,
                        fileName: dst.lastPathComponent,
                        settings: settings,
                        allowedRoots: effectiveRoots,
                        recordFailure: recordFailure
                    ),
                    let canonicalDst = validatedCanonicalURL(
                        dst,
                        for: op,
                        fileName: dst.lastPathComponent,
                        settings: settings,
                        allowedRoots: effectiveRoots,
                        recordFailure: recordFailure
                    )
                else { continue }
                guard
                    ensureSourceExists(
                        at: canonicalSrc.path,
                        for: op,
                        fileName: src.lastPathComponent,
                        fileManager: fm,
                        recordFailure: recordFailure
                    )
                else { continue }
                if fm.fileExists(atPath: canonicalDst.path) && canonicalSrc.path.lowercased() != canonicalDst.path.lowercased() {
                    recordFailure(
                        op: op,
                        fileName: dst.lastPathComponent,
                        reason: GotooL10n.text(
                            "ghostDiff.error.destExistsReason",
                            defaultValue: "Destination file already exists"
                        ),
                        legacyError: String(
                            format: GotooL10n.text(
                                "ghostDiff.error.destExistsLegacy",
                                defaultValue: "Destination already exists: %@"
                            ),
                            dst.lastPathComponent
                        )
                    )
                    continue
                }
                do {
                    let parentDir = canonicalDst.deletingLastPathComponent()
                    guard
                        validatedCanonicalURL(
                            parentDir,
                            for: op,
                            fileName: dst.lastPathComponent,
                            settings: settings,
                            allowedRoots: effectiveRoots,
                            reasonKey: "ghostDiff.error.destDirSecurityReason",
                            reasonDefault: "Destination folder security check failed",
                            recordFailure: recordFailure
                        ) != nil
                    else { continue }
                    try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                    guard
                        let finalSrc = validatedCanonicalURL(
                            src,
                            for: op,
                            fileName: dst.lastPathComponent,
                            settings: settings,
                            allowedRoots: effectiveRoots,
                            recordFailure: recordFailure
                        ),
                        let finalDst = validatedCanonicalURL(
                            dst,
                            for: op,
                            fileName: dst.lastPathComponent,
                            settings: settings,
                            allowedRoots: effectiveRoots,
                            recordFailure: recordFailure
                        )
                    else { continue }
                    try fm.moveItem(at: finalSrc, to: finalDst)
                    executedRecords.append(
                        TransactionOpRecord(
                            txID: txID, seq: seq, kind: op.kind, srcPath: finalSrc.path, dstPath: finalDst.path
                        ))
                    succeededOperationIDs.insert(op.id)
                    seq += 1
                } catch {
                    recordMappedError(
                        error,
                        for: op,
                        fileName: src.lastPathComponent,
                        recordFailure: recordFailure
                    )
                }

            case .moveToTrash:
                guard let src = op.sourceURL else { continue }
                guard
                    ensureSourceExists(
                        at: src.path,
                        for: op,
                        fileName: src.lastPathComponent,
                        fileManager: fm,
                        recordFailure: recordFailure
                    )
                else { continue }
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
                    recordMappedError(
                        error,
                        for: op,
                        fileName: src.lastPathComponent,
                        recordFailure: recordFailure
                    )
                }

            case .updateFinderTags:
                guard let src = op.sourceURL else { continue }
                guard
                    ensureSourceExists(
                        at: src.path,
                        for: op,
                        fileName: src.lastPathComponent,
                        fileManager: fm,
                        recordFailure: recordFailure
                    )
                else { continue }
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
                    recordMappedError(
                        error,
                        for: op,
                        fileName: src.lastPathComponent,
                        recordFailure: recordFailure
                    )
                }

            case .updateFinderComment:
                guard let src = op.sourceURL else { continue }
                guard
                    ensureSourceExists(
                        at: src.path,
                        for: op,
                        fileName: src.lastPathComponent,
                        fileManager: fm,
                        recordFailure: recordFailure
                    )
                else { continue }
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
                    recordFormattedFailure(
                        op: op,
                        fileName: src.lastPathComponent,
                        reason: err.message,
                        recordFailure: recordFailure
                    )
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
            succeededOperationIDs: succeededOperationIDs,
            failedOperations: failedOperations
        )
    }

    private static func validatedCanonicalURL(
        _ url: URL,
        for op: AIFileOperation,
        fileName: String,
        settings: AISettings,
        allowedRoots: [URL]?,
        reasonKey: StaticString = "ghostDiff.error.pathSecurityReason",
        reasonDefault: String.LocalizationValue = "Path security check failed",
        recordFailure: (AIFileOperation, String, String, String) -> Void
    ) -> URL? {
        guard
            let canonical = PrivacyGuard.validatedCanonicalURL(
                url,
                settings: settings,
                allowedRoots: allowedRoots
            )
        else {
            recordFailure(
                op,
                fileName,
                GotooL10n.text(reasonKey, defaultValue: reasonDefault),
                String(
                    format: GotooL10n.text(
                        "ghostDiff.error.pathSecurityLegacy",
                        defaultValue: "Path security check failed: %@"
                    ),
                    fileName
                )
            )
            return nil
        }
        return canonical
    }

    private static func ensureSourceExists(
        at path: String,
        for op: AIFileOperation,
        fileName: String,
        fileManager: FileManager,
        recordFailure: (AIFileOperation, String, String, String) -> Void
    ) -> Bool {
        guard fileManager.fileExists(atPath: path) else {
            recordFailure(
                op,
                fileName,
                GotooL10n.text(
                    "ghostDiff.error.sourceMissingReason",
                    defaultValue: "Source file not found"
                ),
                String(
                    format: GotooL10n.text(
                        "ghostDiff.error.sourceMissingLegacy",
                        defaultValue: "Source file not found: %@"
                    ),
                    fileName
                )
            )
            return false
        }
        return true
    }

    private static func recordFormattedFailure(
        op: AIFileOperation,
        fileName: String,
        reason: String,
        recordFailure: (AIFileOperation, String, String, String) -> Void
    ) {
        recordFailure(
            op,
            fileName,
            reason,
            String(
                format: GotooL10n.text("ghostDiff.error.fileReasonLegacy", defaultValue: "%@: %@"),
                fileName,
                reason
            )
        )
    }

    private static func recordMappedError(
        _ error: Error,
        for op: AIFileOperation,
        fileName: String,
        recordFailure: (AIFileOperation, String, String, String) -> Void
    ) {
        recordFormattedFailure(
            op: op,
            fileName: fileName,
            reason: UserFacingErrorMapper.map(error).message,
            recordFailure: recordFailure
        )
    }
}

/// Ghost-Diff Staging Canvas（Human-in-the-Loop 幽灵差异审阅画布）。
/// 任何 AI 规划、视觉去重或外部 MCP Agent 提案，一律经由此界面逐条确认后再落盘。
@MainActor
public final class GhostDiffWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    private var plan: AIActionPlan
    public var onApprove: ((AIActionPlan) -> Void)?
    public var onOpenAIPreferences: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    public static let reviewAnnouncementDebounce: TimeInterval = 0.20

    private let originIconBg = BackgroundView(frame: .zero)
    private let originIconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let provenancePill = BackgroundView(frame: .zero)
    private let provenanceIcon = GotooCenteredSymbolView(
        symbol: "lock",
        pointSize: 10.5,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("ghostDiff.provenance.accessibilityLabel", defaultValue: "Inference engine")
    )
    private let provenanceLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMicro(11))

    private let fallbackBanner = BackgroundView(frame: .zero)
    private let fallbackIcon = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle",
        pointSize: 12,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("ghostDiff.fallback.accessibilityLabel", defaultValue: "Fallback notice")
    )
    private let fallbackLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5))
    private let aiPrefsBtn = GotooPillButton(
        title: GotooL10n.text("ghostDiff.aiPreferences", defaultValue: "AI Preferences"),
        style: .neutral
    )
    private let statsLabel = NSTextField(labelWithString: "")
    private let conflictBadge = GotooStatusBadge(frame: .zero)

    private let selectAllBtn = GotooPillButton(
        title: GotooL10n.text("ghostDiff.selectAll", defaultValue: "Select All"),
        style: .neutral
    )
    private let safeOnlyBtn = GotooPillButton(
        title: GotooL10n.text("ghostDiff.safeOnly", defaultValue: "No Conflicts Only"),
        style: .neutral
    )
    private let clearAllBtn = GotooPillButton(
        title: GotooL10n.text("ghostDiff.clearAll", defaultValue: "Clear"),
        style: .neutral
    )
    private let batchStack = NSStackView()

    private let tableContainer = BackgroundView(frame: .zero)
    private let scrollView = GotooScrollView(frame: .zero)
    private let table = GhostDiffTableView(frame: .zero)
    private let footerDivider = HairlineView(frame: .zero)
    private let footerHint = NSTextField(
        labelWithString: GotooL10n.text(
            "ghostDiff.footerHint",
            defaultValue: "Space to toggle · ⌘⏎ to apply · Undo anytime in Activity Timeline"
        )
    )
    private let cancelBtn = GotooPillButton(
        title: GotooL10n.text("ghostDiff.cancel", defaultValue: "Cancel"),
        style: .neutral
    )
    private let applyBtn = GotooPillButton(
        title: GotooL10n.text("ghostDiff.approveAndApply", defaultValue: "Approve & Apply"),
        style: .accent
    )

    public var isSafeOnlyButtonHidden: Bool { safeOnlyBtn.isHidden }
    public var provenanceTextForTesting: String { provenanceLabel.stringValue }
    public var providerBadgeTextForTesting: String {
        let providerLabel = plan.providerName.trimmingCharacters(in: .whitespacesAndNewlines)
        return providerLabel.isEmpty
            ? GotooL10n.text("ghostDiff.defaultProviderName", defaultValue: "Gotoo Local Engine")
            : providerLabel
    }
    public var isCloudBadgeHiddenForTesting: Bool { !plan.isCloudSuggestion }
    public var isFallbackBannerHidden: Bool { fallbackBanner.isHidden }
    public var isFallbackBannerHiddenForTesting: Bool { fallbackBanner.isHidden }
    public var fallbackReasonTextForTesting: String { fallbackLabel.stringValue }
    public var fallbackBannerTextForTesting: String { fallbackLabel.stringValue }
    internal var provenancePillForTesting: NSView { provenancePill }
    internal var provenanceLabelForTesting: NSTextField { provenanceLabel }
    internal var fallbackBannerForTesting: NSView { fallbackBanner }
    internal var fallbackLabelForTesting: NSTextField { fallbackLabel }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var summaryLabelForTesting: NSTextField { summaryLabel }
    internal var statsLabelForTesting: NSTextField { statsLabel }
    internal var conflictBadgeForTesting: GotooStatusBadge { conflictBadge }
    internal var batchStackForTesting: NSStackView { batchStack }
    internal var tableForTesting: GhostDiffTableView { table }

    private var headerInlineConstraints: [NSLayoutConstraint] = []
    private var headerStackedConstraints: [NSLayoutConstraint] = []
    private var actionBarInlineConstraints: [NSLayoutConstraint] = []
    private var actionBarStackedConstraints: [NSLayoutConstraint] = []
    private var isHeaderStacked = false
    private var isActionBarStacked = false
    private var hasAppliedResponsiveLayout = false

    private var hasFallbackBanner: Bool {
        !(plan.fallbackReason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    public init(plan: AIActionPlan) {
        self.plan = plan
        let listH = CGFloat(max(2, min(plan.operations.count, 8))) * 54 + 6
        let bannerExtra: CGFloat = !(plan.fallbackReason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) ? 46 : 0
        let initialH = min(660, max(400, 178 + bannerExtra + listH))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 740, height: initialH),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = String(
            format: GotooL10n.text("ghostDiff.windowTitle", defaultValue: "Review & Approve Changes — %@"),
            plan.origin.displayTitle
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 620, height: 380)
        super.init(window: window)
        window.delegate = self
        buildUI()
        registerForThemeUpdates()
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

        originIconBg.cornerRadius = DesignTokens.radiusPanel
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
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        summaryLabel.font = DesignTokens.fontSmall(12)
        summaryLabel.textColor = theme.inkSecondary
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.stringValue = plan.summary
        summaryLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let enginePrefix =
            plan.isCloudSuggestion
            ? GotooL10n.text("ghostDiff.engine.cloud", defaultValue: "Cloud Engine")
            : GotooL10n.text("ghostDiff.engine.local", defaultValue: "Local Engine")
        provenancePill.cornerRadius = 11
        provenancePill.borderWidth = 0.6
        provenancePill.backgroundColor = theme.surfaceRaised
        provenancePill.borderColor = theme.hairline
        provenanceIcon.symbolName = plan.isCloudSuggestion ? "cloud" : "lock"
        provenanceIcon.tintColor = plan.isCloudSuggestion ? theme.warning : theme.accent
        provenanceIcon.accessibilityLabel = enginePrefix
        provenanceLabel.stringValue = "\(enginePrefix) · \(plan.providerName)"
        provenanceLabel.textColor = theme.inkSecondary
        provenanceLabel.lineBreakMode = .byTruncatingTail
        provenanceLabel.toolTip = provenanceLabel.stringValue
        provenanceIcon.translatesAutoresizingMaskIntoConstraints = false
        provenanceLabel.translatesAutoresizingMaskIntoConstraints = false
        provenancePill.addSubview(provenanceIcon)
        provenancePill.addSubview(provenanceLabel)
        provenancePill.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        provenanceLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        provenancePill.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        provenanceLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        NSLayoutConstraint.activate([
            provenancePill.heightAnchor.constraint(greaterThanOrEqualToConstant: 22),
            provenanceIcon.leadingAnchor.constraint(equalTo: provenancePill.leadingAnchor, constant: 8),
            provenanceIcon.topAnchor.constraint(equalTo: provenancePill.topAnchor, constant: 3),
            provenanceIcon.bottomAnchor.constraint(equalTo: provenancePill.bottomAnchor, constant: -3),
            provenanceIcon.widthAnchor.constraint(equalToConstant: 13),
            provenanceLabel.leadingAnchor.constraint(equalTo: provenanceIcon.trailingAnchor, constant: 4),
            provenanceLabel.trailingAnchor.constraint(equalTo: provenancePill.trailingAnchor, constant: -9),
            provenanceLabel.topAnchor.constraint(equalTo: provenancePill.topAnchor, constant: 3),
            provenanceLabel.bottomAnchor.constraint(equalTo: provenancePill.bottomAnchor, constant: -3),
        ])

        let bannerBg = theme.warning.scalingAlpha(by: theme.isDark ? 0.18 : 0.12)
        let bannerInk = theme.warning.blendedToEnsureContrast(
            over: bannerBg.composited(over: theme.windowBackground),
            minimumRatio: 4.5,
            target: theme.inkPrimary
        )
        fallbackBanner.cornerRadius = 8
        fallbackBanner.borderWidth = 0.6
        fallbackBanner.backgroundColor = bannerBg
        fallbackBanner.borderColor = theme.warning.scalingAlpha(by: theme.isDark ? 0.42 : 0.34)
        fallbackBanner.isHidden = !hasFallbackBanner
        fallbackIcon.tintColor = bannerInk
        fallbackLabel.stringValue = plan.fallbackReason ?? ""
        fallbackLabel.textColor = bannerInk
        fallbackLabel.toolTip = plan.fallbackReason
        aiPrefsBtn.controlSize = .small
        aiPrefsBtn.font = DesignTokens.fontMicro(11)
        aiPrefsBtn.horizontalPadding = 9
        aiPrefsBtn.verticalPadding = 3
        aiPrefsBtn.target = self
        aiPrefsBtn.action = #selector(openAIPreferences)
        for sub: NSView in [fallbackIcon, fallbackLabel, aiPrefsBtn] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            fallbackBanner.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            fallbackBanner.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            fallbackIcon.leadingAnchor.constraint(equalTo: fallbackBanner.leadingAnchor, constant: 10),
            fallbackIcon.topAnchor.constraint(equalTo: fallbackBanner.topAnchor, constant: 6),
            fallbackIcon.bottomAnchor.constraint(equalTo: fallbackBanner.bottomAnchor, constant: -6),
            fallbackIcon.widthAnchor.constraint(equalToConstant: 16),
            aiPrefsBtn.trailingAnchor.constraint(equalTo: fallbackBanner.trailingAnchor, constant: -8),
            aiPrefsBtn.centerYAnchor.constraint(equalTo: fallbackBanner.centerYAnchor),
            aiPrefsBtn.topAnchor.constraint(greaterThanOrEqualTo: fallbackBanner.topAnchor, constant: 4),
            aiPrefsBtn.bottomAnchor.constraint(lessThanOrEqualTo: fallbackBanner.bottomAnchor, constant: -4),
            fallbackLabel.leadingAnchor.constraint(equalTo: fallbackIcon.trailingAnchor, constant: 6),
            fallbackLabel.trailingAnchor.constraint(lessThanOrEqualTo: aiPrefsBtn.leadingAnchor, constant: -10),
            fallbackLabel.topAnchor.constraint(equalTo: fallbackBanner.topAnchor, constant: 6),
            fallbackLabel.bottomAnchor.constraint(equalTo: fallbackBanner.bottomAnchor, constant: -6),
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
        DesignTokens.configureScaledRowHeight(54, for: table)
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = false
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.onSpacePressed = { [weak self] row in
            self?.toggleOperation(at: row)
        }
        GotooAccessibilityHelpers.labelTable(
            table,
            label: String(
                format: GotooL10n.text("ghostDiff.windowTitle", defaultValue: "Review & Approve Changes — %@"),
                plan.origin.displayTitle
            ),
            help: GotooL10n.text(
                "ghostDiff.footerHint",
                defaultValue: "Space to toggle · ⌘⏎ to apply · Undo anytime in Activity Timeline"
            )
        )

        tableContainer.cornerRadius = DesignTokens.paneCornerRadius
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
            originIconBg, titleLabel, summaryLabel, provenancePill, fallbackBanner,
            statsLabel, conflictBadge, batchStack, tableContainer,
            footerDivider, footerHint, cancelBtn, applyBtn,
        ] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }

        let fallbackPreferredTop = fallbackBanner.topAnchor.constraint(equalTo: originIconBg.bottomAnchor, constant: 12)
        fallbackPreferredTop.priority = .defaultLow
        let tablePreferredTop = tableContainer.topAnchor.constraint(equalTo: statsLabel.bottomAnchor, constant: 10)
        tablePreferredTop.priority = .defaultLow

        var constraints: [NSLayoutConstraint] = [
            originIconBg.topAnchor.constraint(equalTo: root.topAnchor, constant: 34),
            originIconBg.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            originIconBg.widthAnchor.constraint(equalToConstant: 36),
            originIconBg.heightAnchor.constraint(equalToConstant: 36),

            titleLabel.topAnchor.constraint(equalTo: originIconBg.topAnchor, constant: -1),
            titleLabel.leadingAnchor.constraint(equalTo: originIconBg.trailingAnchor, constant: 12),

            summaryLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            summaryLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),

            fallbackBanner.topAnchor.constraint(greaterThanOrEqualTo: originIconBg.bottomAnchor, constant: 12),
            fallbackBanner.topAnchor.constraint(greaterThanOrEqualTo: summaryLabel.bottomAnchor, constant: 8),
            fallbackBanner.topAnchor.constraint(greaterThanOrEqualTo: provenancePill.bottomAnchor, constant: 8),
            fallbackPreferredTop,
            fallbackBanner.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            fallbackBanner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

            statsLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),

            conflictBadge.centerYAnchor.constraint(equalTo: statsLabel.centerYAnchor),
            conflictBadge.leadingAnchor.constraint(equalTo: statsLabel.trailingAnchor, constant: 8),
            conflictBadge.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),

            tableContainer.topAnchor.constraint(greaterThanOrEqualTo: statsLabel.bottomAnchor, constant: 10),
            tableContainer.topAnchor.constraint(greaterThanOrEqualTo: conflictBadge.bottomAnchor, constant: 10),
            tableContainer.topAnchor.constraint(greaterThanOrEqualTo: batchStack.bottomAnchor, constant: 10),
            tablePreferredTop,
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
            footerDivider.bottomAnchor.constraint(lessThanOrEqualTo: footerHint.topAnchor, constant: -8),
            footerDivider.heightAnchor.constraint(equalToConstant: 0.5),

            footerHint.centerYAnchor.constraint(equalTo: applyBtn.centerYAnchor),
            footerHint.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            footerHint.trailingAnchor.constraint(lessThanOrEqualTo: cancelBtn.leadingAnchor, constant: -12),

            applyBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            applyBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            cancelBtn.centerYAnchor.constraint(equalTo: applyBtn.centerYAnchor),
            cancelBtn.trailingAnchor.constraint(equalTo: applyBtn.leadingAnchor, constant: -8),
        ]
        if hasFallbackBanner {
            constraints.append(statsLabel.topAnchor.constraint(equalTo: fallbackBanner.bottomAnchor, constant: 12))
        } else {
            let statsPreferredTop = statsLabel.topAnchor.constraint(equalTo: originIconBg.bottomAnchor, constant: 14)
            statsPreferredTop.priority = .defaultLow
            constraints.append(contentsOf: [
                statsLabel.topAnchor.constraint(greaterThanOrEqualTo: originIconBg.bottomAnchor, constant: 14),
                statsLabel.topAnchor.constraint(greaterThanOrEqualTo: summaryLabel.bottomAnchor, constant: 10),
                statsLabel.topAnchor.constraint(greaterThanOrEqualTo: provenancePill.bottomAnchor, constant: 10),
                statsPreferredTop,
            ])
        }
        NSLayoutConstraint.activate(constraints)

        headerInlineConstraints = [
            provenancePill.centerYAnchor.constraint(equalTo: originIconBg.centerYAnchor),
            provenancePill.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            titleLabel.trailingAnchor.constraint(equalTo: provenancePill.leadingAnchor, constant: -12),
            summaryLabel.trailingAnchor.constraint(equalTo: provenancePill.leadingAnchor, constant: -12),
        ]
        let provenancePreferredTop = provenancePill.topAnchor.constraint(equalTo: summaryLabel.bottomAnchor, constant: 6)
        provenancePreferredTop.priority = .defaultLow
        headerStackedConstraints = [
            titleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            summaryLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            provenancePill.topAnchor.constraint(greaterThanOrEqualTo: summaryLabel.bottomAnchor, constant: 6),
            provenancePill.topAnchor.constraint(greaterThanOrEqualTo: originIconBg.bottomAnchor, constant: 6),
            provenancePreferredTop,
            provenancePill.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            provenancePill.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
        ]

        actionBarInlineConstraints = [
            batchStack.centerYAnchor.constraint(equalTo: statsLabel.centerYAnchor),
            batchStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            batchStack.leadingAnchor.constraint(greaterThanOrEqualTo: conflictBadge.trailingAnchor, constant: 12),
        ]
        let batchPreferredTop = batchStack.topAnchor.constraint(equalTo: statsLabel.bottomAnchor, constant: 8)
        batchPreferredTop.priority = .defaultLow
        actionBarStackedConstraints = [
            batchStack.topAnchor.constraint(greaterThanOrEqualTo: statsLabel.bottomAnchor, constant: 8),
            batchStack.topAnchor.constraint(greaterThanOrEqualTo: conflictBadge.bottomAnchor, constant: 8),
            batchPreferredTop,
            batchStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            batchStack.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -20),
        ]

        updateResponsiveLayout(force: true)
    }

    private func updateResponsiveLayout(force: Bool = false) {
        let rawWidth = window?.contentView?.bounds.width ?? 0
        let contentWidth = rawWidth > 0 ? rawWidth : (window?.contentRect(forFrameRect: window?.frame ?? .zero).width ?? 740)
        let usableWidth = max(200, contentWidth - 40)
        let scale = DesignTokens.clampedTextScale(DesignTokens.activeTextScale)

        let pillNeededWidth = ceil(provenanceLabel.intrinsicContentSize.width) + 34
        let titleNeededWidth = max(ceil(titleLabel.intrinsicContentSize.width), ceil(summaryLabel.intrinsicContentSize.width))
        let minHeaderTextSpace = min(max(180 * scale, titleNeededWidth), 320)
        let shouldStackHeader = (48 + minHeaderTextSpace + 12 + pillNeededWidth) > usableWidth

        let statsWidth = ceil(statsLabel.intrinsicContentSize.width)
        let badgeWidth = ceil(conflictBadge.intrinsicContentSize.width)
        let visibleBatchButtons = [selectAllBtn, safeOnlyBtn, clearAllBtn].filter { !$0.isHidden }
        let batchWidth =
            visibleBatchButtons.reduce(CGFloat(0)) { $0 + ceil($1.intrinsicContentSize.width) }
            + CGFloat(max(0, visibleBatchButtons.count - 1)) * batchStack.spacing
        let shouldStackActionBar = (statsWidth + 8 + badgeWidth + 12 + batchWidth) > usableWidth

        if force || !hasAppliedResponsiveLayout || shouldStackHeader != isHeaderStacked {
            NSLayoutConstraint.deactivate(shouldStackHeader ? headerInlineConstraints : headerStackedConstraints)
            NSLayoutConstraint.activate(shouldStackHeader ? headerStackedConstraints : headerInlineConstraints)
            isHeaderStacked = shouldStackHeader
        }
        if force || !hasAppliedResponsiveLayout || shouldStackActionBar != isActionBarStacked {
            NSLayoutConstraint.deactivate(shouldStackActionBar ? actionBarInlineConstraints : actionBarStackedConstraints)
            NSLayoutConstraint.activate(shouldStackActionBar ? actionBarStackedConstraints : actionBarInlineConstraints)
            isActionBarStacked = shouldStackActionBar
        }
        hasAppliedResponsiveLayout = true
    }

    public func windowDidResize(_ notification: Notification) {
        updateResponsiveLayout()
        window?.contentView?.needsLayout = true
    }

    private func refreshUI(reloadRows: Bool = true, announce: Bool = false) {
        let theme = AppState.shared.resolvedTheme
        let approved = plan.approvedCount
        let total = plan.operations.count
        let conflicts = plan.conflictCount
        statsLabel.stringValue = String(
            format: GotooL10n.text("ghostDiff.stats.selected", defaultValue: "Selected %d / %d"),
            approved,
            total
        )
        let conflictText: String
        if conflicts > 0 {
            conflictText = String(
                format: GotooL10n.text("ghostDiff.stats.conflicts", defaultValue: "%d conflicts"),
                conflicts
            )
            conflictBadge.configure(text: "⚠ \(conflictText)", tint: theme.warning)
        } else {
            conflictText = GotooL10n.text("ghostDiff.stats.noConflicts", defaultValue: "No conflicts")
            conflictBadge.configure(text: "✓ \(conflictText)", tint: theme.success)
        }
        safeOnlyBtn.isHidden = (conflicts == 0)
        applyBtn.title = String(
            format: GotooL10n.text("ghostDiff.approveAndApplyCount", defaultValue: "Approve & Apply (%d)"),
            approved
        )
        applyBtn.isEnabled = approved > 0
        updateResponsiveLayout()
        rebuildKeyViewLoop()
        if reloadRows {
            table.reloadData()
        }
        if announce {
            let message = String(
                format: GotooL10n.text("ghostDiff.stats.announcement", defaultValue: "Selected %d of %d, %@"),
                approved,
                total,
                conflictText
            )
            announcementService.announce(
                message,
                priority: .medium,
                channel: .ghostDiff,
                debounceInterval: Self.reviewAnnouncementDebounce,
                element: window
            )
        }
    }

    public func applyTextScale() {
        titleLabel.font = DesignTokens.fontTitle(16)
        summaryLabel.font = DesignTokens.fontSmall(12)
        provenanceLabel.font = DesignTokens.fontMicro(11)
        fallbackLabel.font = DesignTokens.fontSmall(11.5)
        statsLabel.font = DesignTokens.fontMonoDigits(12, weight: .medium)
        footerHint.font = DesignTokens.fontSmall(11)
        for btn in [aiPrefsBtn, selectAllBtn, safeOnlyBtn, clearAllBtn] {
            btn.font = DesignTokens.fontMicro(11)
            btn.invalidateIntrinsicContentSize()
        }
        for btn in [cancelBtn, applyBtn] {
            btn.font = DesignTokens.fontMedium(11)
            btn.invalidateIntrinsicContentSize()
        }
        table.rowHeight = DesignTokens.scaledRowHeight(54)
        if table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }
        conflictBadge.applyTextScale()
        updateResponsiveLayout()
        table.reloadData()
        window?.contentView?.needsLayout = true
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
        provenancePill.backgroundColor = theme.surfaceRaised
        provenancePill.borderColor = theme.hairline
        provenanceIcon.tintColor = plan.isCloudSuggestion ? theme.warning : theme.accent
        provenanceLabel.textColor = theme.inkSecondary
        let bannerBg = theme.warning.scalingAlpha(by: theme.isDark ? 0.18 : 0.12)
        let bannerInk = theme.warning.blendedToEnsureContrast(
            over: bannerBg.composited(over: theme.windowBackground),
            minimumRatio: 4.5,
            target: theme.inkPrimary
        )
        fallbackBanner.backgroundColor = bannerBg
        fallbackBanner.borderColor = theme.warning.scalingAlpha(by: theme.isDark ? 0.42 : 0.34)
        fallbackIcon.tintColor = bannerInk
        fallbackLabel.textColor = bannerInk
        statsLabel.textColor = theme.inkPrimary
        tableContainer.backgroundColor = theme.canvasBackground
        tableContainer.borderColor = theme.paneBorderOuter
        footerDivider.lineColor = theme.hairline
        footerHint.textColor = theme.inkTertiary
        for btn in [aiPrefsBtn, selectAllBtn, safeOnlyBtn, clearAllBtn, cancelBtn, applyBtn] {
            btn.applyTheme()
        }
        applyTextScale()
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

    @objc private func openAIPreferences() {
        onOpenAIPreferences?()
    }

    public func triggerOpenAIPreferencesForTesting() {
        openAIPreferences()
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

@MainActor
internal final class GhostDiffTableView: GotooAccessibleTableView {}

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
internal final class GhostDiffRowView: GotooAccessibleTableRowView {
    private var hovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingInset = NSSize(width: 4, height: 2)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        focusRingInset = NSSize(width: 4, height: 2)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovered = false
    }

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

    override func pillFillColor(for theme: ResolvedTheme) -> NSColor? {
        if isSelected {
            return theme.rowSelected
        }
        if hovered {
            return theme.rowHover
        }
        return nil
    }
}

@MainActor
internal final class GhostDiffRowCell: NSTableCellView {
    private let check = GotooCheckBox(title: "", isChecked: false)
    private let iconView = NSImageView()
    private let kindBadge = GotooStatusBadge(frame: .zero)
    private let pathLabel = NSTextField(labelWithString: "")
    private let rationaleLabel = NSTextField(labelWithString: "")
    private let confLabel = NSTextField(labelWithString: "")
    private let divider = HairlineView(frame: .zero)

    internal var iconViewForTesting: NSImageView { iconView }
    internal var confidenceLabelForTesting: NSTextField { confLabel }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityElement(false)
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
        let h = bounds.height
        let checkSize = DesignTokens.minPointerTarget
        check.frame = NSRect(x: 11, y: floor((h - checkSize) / 2), width: checkSize, height: checkSize)
        iconView.frame = NSRect(x: 40, y: floor((h - 24) / 2), width: 24, height: 24)
        let confSize = confLabel.intrinsicContentSize
        let confW = max(36, ceil(confSize.width) + 2)
        let confH = max(14, ceil(confSize.height))
        confLabel.frame = NSRect(x: w - 14 - confW, y: floor((h - confH) / 2), width: confW, height: confH)
        let badgeSize = kindBadge.intrinsicContentSize
        let badgeW = max(54, ceil(badgeSize.width))
        let badgeH = max(18, ceil(badgeSize.height))
        kindBadge.frame = NSRect(x: confLabel.frame.minX - 8 - badgeW, y: floor((h - badgeH) / 2), width: badgeW, height: badgeH)
        let textX: CGFloat = 74
        let textW = max(120, kindBadge.frame.minX - textX - 12)
        let pathH = max(18, ceil(pathLabel.intrinsicContentSize.height))
        let rationaleH = max(15, ceil(rationaleLabel.intrinsicContentSize.height))
        let gap: CGFloat = 4
        let totalTextH = pathH + gap + rationaleH
        let bottomY = max(2, floor((h - totalTextH) / 2))
        rationaleLabel.frame = NSRect(x: textX, y: bottomY, width: textW, height: rationaleH)
        pathLabel.frame = NSRect(x: textX, y: bottomY + rationaleH + gap, width: textW, height: pathH)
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

    func applyTextScale() {
        pathLabel.font = DesignTokens.fontMedium(13)
        rationaleLabel.font = DesignTokens.fontSmall(11.5)
        confLabel.font = DesignTokens.fontMonoDigits(11)
        kindBadge.applyTextScale()
        check.applyTextScale()
        needsLayout = true
    }

    func configure(op: AIFileOperation, rowIndex: Int, isLastRow: Bool, target: AnyObject?, action: Selector) {
        let theme = AppState.shared.resolvedTheme
        applyTextScale()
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
            if let sym = NSImage(
                systemSymbolName: "folder.badge.plus",
                accessibilityDescription: GotooL10n.text("ghostDiff.row.newFolderAccessibility", defaultValue: "New Folder")
            ) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)
                let styled = sym.withSymbolConfiguration(cfg) ?? sym
                styled.isTemplate = true
                iconView.image = styled
            }
            iconView.contentTintColor = theme.success
        } else if op.kind == .updateFinderTags {
            if let sym = NSImage(
                systemSymbolName: "tag.fill",
                accessibilityDescription: GotooL10n.text("ghostDiff.row.tagAccessibility", defaultValue: "Tag")
            ) {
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
        let conflictPrefix =
            op.hasConflict
            ? GotooL10n.text("ghostDiff.row.conflictPrefix", defaultValue: "⚠ Name conflict · ")
            : ""

        let targetName: String
        switch op.kind {
        case .createDirectory:
            targetName = dstName.isEmpty ? srcName : dstName
        case .rename:
            if !srcName.isEmpty && !dstName.isEmpty {
                targetName = "\(srcName) → \(dstName)"
            } else {
                targetName = srcName.isEmpty ? dstName : srcName
            }
        case .move, .moveToTrash, .updateFinderTags, .updateFinderComment:
            targetName = srcName.isEmpty ? dstName : srcName
        }
        var checkboxLabelParts: [String] = [op.kind.displayName]
        if !targetName.isEmpty {
            checkboxLabelParts.append(targetName)
        }
        if op.hasConflict {
            checkboxLabelParts.append(
                GotooL10n.text("ghostDiff.row.conflictStatus", defaultValue: "Conflict")
            )
        }
        check.setAccessibilityLabel(checkboxLabelParts.joined(separator: ", "))

        switch op.kind {
        case .createDirectory:
            pathLabel.stringValue = String(
                format: GotooL10n.text("ghostDiff.row.createDirectory", defaultValue: "New folder \"%@\""),
                dstName
            )
            rationaleLabel.stringValue = "\(shortDest) · \(op.rationale)"
            toolTip = shortDest
        case .move:
            pathLabel.stringValue = srcName
            rationaleLabel.stringValue = String(
                format: GotooL10n.text("ghostDiff.row.moveTo", defaultValue: "%@Move to %@"),
                conflictPrefix,
                shortParent
            )
            toolTip = "\(shortSrc) → \(shortDest)"
        case .rename:
            pathLabel.stringValue = "\(srcName)  →  \(dstName)"
            let parentSummary = shortParent.isEmpty ? "" : "\(shortParent) · "
            rationaleLabel.stringValue = "\(conflictPrefix)\(parentSummary)\(op.rationale)"
            toolTip = "\(shortSrc) → \(shortDest)"
        case .moveToTrash:
            pathLabel.stringValue = srcName
            rationaleLabel.stringValue = String(
                format: GotooL10n.text("ghostDiff.row.moveToTrash", defaultValue: "Move to Trash · %@ · %@"),
                shortSrc,
                op.rationale
            )
            toolTip = shortSrc
        case .updateFinderTags:
            let payload = op.commentOrTags.joined(
                separator: GotooL10n.text("ghostDiff.row.tagSeparator", defaultValue: ", ")
            )
            pathLabel.stringValue =
                payload.isEmpty
                ? String(
                    format: GotooL10n.text("ghostDiff.row.updateTagsEmpty", defaultValue: "Update tags for \"%@\""),
                    srcName
                )
                : String(
                    format: GotooL10n.text("ghostDiff.row.addTags", defaultValue: "Add tags to \"%@\": %@"),
                    srcName,
                    payload
                )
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

        let confidencePercent = Int((op.confidence * 100).rounded())
        confLabel.stringValue = "\(confidencePercent)%"
        confLabel.setAccessibilityLabel(
            String(
                format: String(
                    localized: "ghostDiff.row.confidenceAccessibility",
                    defaultValue: "Confidence: %d%%",
                    bundle: .module
                ),
                confidencePercent
            )
        )
        confLabel.textColor = theme.inkTertiary

        iconView.alphaValue = op.isApproved ? 1.0 : (op.hasConflict ? 0.85 : 0.65)
        kindBadge.alphaValue = 1.0
        confLabel.alphaValue = 1.0
        pathLabel.alphaValue = 1.0
        rationaleLabel.alphaValue = 1.0
        needsLayout = true
    }
}

/// 精简执行错误恢复浮层：列出每项失败的文件名与原因，提供「复制错误」与「重试失败项」动作。
@MainActor
public final class AIExecutionErrorSheetController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    private let report: AIPlanExecutor.ExecutionReport
    private let originalPlan: AIActionPlan
    public var onRetryFailed: ((AIActionPlan) -> Void)?
    public var onClose: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    private let headerBg = BackgroundView(frame: .zero)
    private let headerIcon = GotooCenteredSymbolView(
        symbol: "exclamationmark.circle.fill",
        pointSize: 13.5,
        weight: .semibold,
        accessibilityLabel: GotooL10n.text(
            "ghostDiff.errorSheet.partialFailureAccessibility",
            defaultValue: "Partially failed"
        )
    )
    private static let baseSheetWidth: CGFloat = 420
    private static let minSheetSize = NSSize(width: 380, height: 128)

    private let headerLabel = NSTextField(wrappingLabelWithString: "")
    private let closeBtn = IconToolButton(
        symbol: "xmark",
        tooltip: GotooL10n.text("ghostDiff.errorSheet.closeTooltip", defaultValue: "Close")
    )
    private let headerDivider = HairlineView(frame: .zero)

    private let scrollView = GotooScrollView(frame: .zero)
    private let rowsStack = NSStackView()
    private let footerDivider = HairlineView(frame: .zero)
    private let footerBg = BackgroundView(frame: .zero)
    private let copyBtn = GotooPillButton(
        title: GotooL10n.text("ghostDiff.errorSheet.copyErrors", defaultValue: "Copy Errors"),
        style: .neutral
    )
    private let retryBtn = GotooPillButton(
        title: GotooL10n.text("ghostDiff.errorSheet.retryFailed", defaultValue: "Retry Failed"),
        style: .accent
    )

    private var rowLabels: [NSTextField] = []
    private var rowIcons: [GotooCenteredSymbolView] = []
    private var rowDividers: [HairlineView] = []
    private var rowMinHeightConstraints: [NSLayoutConstraint] = []
    private var copyResetWork: DispatchWorkItem?

    internal var headerBackgroundForTesting: NSView { headerBg }
    internal var footerBackgroundForTesting: NSView { footerBg }
    internal var headerLabelForTesting: NSTextField { headerLabel }
    internal var rowLabelsForTesting: [NSTextField] { rowLabels }
    internal var scrollViewForTesting: NSScrollView { scrollView }

    public init(report: AIPlanExecutor.ExecutionReport, originalPlan: AIActionPlan) {
        self.report = report
        self.originalPlan = originalPlan
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.baseSheetWidth, height: Self.minSheetSize.height),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = GotooL10n.text("ghostDiff.errorSheet.windowTitle", defaultValue: "Execution Report")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.minSize = Self.minSheetSize
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.standardWindowButton(.closeButton)?.isHidden = true
        super.init(window: window)
        window.delegate = self
        buildUI()
        registerForThemeUpdates()
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        guard let window, let root = window.contentView else { return }
        root.wantsLayer = true

        let failedCount = report.failedOperations.count
        headerLabel.stringValue = String(
            format: GotooL10n.text(
                "ghostDiff.errorSheet.headerSummary",
                defaultValue: "Completed: %d succeeded, %d failed"
            ),
            report.succeededCount,
            failedCount
        )
        headerLabel.font = DesignTokens.fontMedium(12.5)
        headerLabel.maximumNumberOfLines = 0
        headerLabel.lineBreakMode = .byWordWrapping
        headerLabel.cell?.wraps = true
        headerLabel.cell?.isScrollable = false
        headerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        closeBtn.symbolPointSize = 11
        closeBtn.onClick = { [weak self] in
            self?.dismissSheet()
        }

        for v: NSView in [headerIcon, headerLabel, closeBtn] {
            v.translatesAutoresizingMaskIntoConstraints = false
            headerBg.addSubview(v)
        }
        NSLayoutConstraint.activate([
            headerBg.heightAnchor.constraint(greaterThanOrEqualToConstant: 38),
            headerIcon.leadingAnchor.constraint(equalTo: headerBg.leadingAnchor, constant: 12),
            headerIcon.topAnchor.constraint(equalTo: headerBg.topAnchor, constant: 6),
            headerIcon.bottomAnchor.constraint(equalTo: headerBg.bottomAnchor, constant: -6),
            headerIcon.widthAnchor.constraint(equalToConstant: 18),
            closeBtn.trailingAnchor.constraint(equalTo: headerBg.trailingAnchor, constant: -8),
            closeBtn.centerYAnchor.constraint(equalTo: headerBg.centerYAnchor),
            closeBtn.topAnchor.constraint(greaterThanOrEqualTo: headerBg.topAnchor, constant: 6),
            closeBtn.bottomAnchor.constraint(lessThanOrEqualTo: headerBg.bottomAnchor, constant: -6),
            closeBtn.widthAnchor.constraint(equalToConstant: 24),
            closeBtn.heightAnchor.constraint(equalToConstant: 24),
            headerLabel.leadingAnchor.constraint(equalTo: headerIcon.trailingAnchor, constant: 6),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeBtn.leadingAnchor, constant: -8),
            headerLabel.topAnchor.constraint(equalTo: headerBg.topAnchor, constant: 6),
            headerLabel.bottomAnchor.constraint(equalTo: headerBg.bottomAnchor, constant: -6),
        ])

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 0
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        let items = report.failedOperations
        for (idx, item) in items.enumerated() {
            let row = NSView(frame: .zero)
            row.translatesAutoresizingMaskIntoConstraints = false
            let text = "\(item.fileName) — \(item.reason)"
            let label = NSTextField(wrappingLabelWithString: text)
            label.font = DesignTokens.fontSmall(12)
            label.maximumNumberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.cell?.wraps = true
            label.cell?.isScrollable = false
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.toolTip = text
            let isPerm =
                item.reason.contains("权限")  // l10n-ignore: bilingual permission error keyword match
                || item.reason.lowercased().contains("permission")
            let icon = GotooCenteredSymbolView(
                symbol: isPerm ? "lock" : "exclamationmark.triangle",
                pointSize: 12,
                weight: .medium,
                accessibilityLabel: isPerm
                    ? GotooL10n.text("ghostDiff.errorSheet.permissionErrorAccessibility", defaultValue: "Permission error")
                    : GotooL10n.text("ghostDiff.errorSheet.conflictErrorAccessibility", defaultValue: "Operation conflict")
            )
            label.translatesAutoresizingMaskIntoConstraints = false
            icon.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(label)
            row.addSubview(icon)
            rowLabels.append(label)
            rowIcons.append(icon)

            let rowMinH = row.heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.scaledRowHeight(36))
            rowMinHeightConstraints.append(rowMinH)
            NSLayoutConstraint.activate([
                rowMinH,
                icon.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
                icon.topAnchor.constraint(equalTo: row.topAnchor, constant: 6),
                icon.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -6),
                icon.widthAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
                label.trailingAnchor.constraint(lessThanOrEqualTo: icon.leadingAnchor, constant: -10),
                label.topAnchor.constraint(equalTo: row.topAnchor, constant: 6),
                label.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -6),
            ])

            if idx < items.count - 1 {
                let div = HairlineView(frame: .zero)
                div.translatesAutoresizingMaskIntoConstraints = false
                row.addSubview(div)
                rowDividers.append(div)
                NSLayoutConstraint.activate([
                    div.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
                    div.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
                    div.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                    div.heightAnchor.constraint(equalToConstant: 0.5),
                ])
            }

            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }

        let docContainer = NSView(frame: .zero)
        docContainer.translatesAutoresizingMaskIntoConstraints = false
        docContainer.addSubview(rowsStack)
        NSLayoutConstraint.activate([
            rowsStack.topAnchor.constraint(equalTo: docContainer.topAnchor),
            rowsStack.leadingAnchor.constraint(equalTo: docContainer.leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: docContainer.trailingAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: docContainer.bottomAnchor),
        ])

        let clipView = VerticalOnlyClipView()
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        scrollView.documentView = docContainer
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        copyBtn.controlSize = .small
        copyBtn.font = DesignTokens.fontSmall(11.5)
        copyBtn.horizontalPadding = 10
        copyBtn.verticalPadding = 4
        copyBtn.target = self
        copyBtn.action = #selector(copyErrors)

        retryBtn.title = String(
            format: GotooL10n.text("ghostDiff.errorSheet.retryFailedCount", defaultValue: "Retry Failed (%d)"),
            failedCount
        )
        retryBtn.controlSize = .small
        retryBtn.font = DesignTokens.fontSmall(11.5)
        retryBtn.horizontalPadding = 12
        retryBtn.verticalPadding = 4
        retryBtn.isEnabled = failedCount > 0
        retryBtn.target = self
        retryBtn.action = #selector(retryFailed)

        for btn: NSView in [copyBtn, retryBtn] {
            btn.translatesAutoresizingMaskIntoConstraints = false
            footerBg.addSubview(btn)
        }
        NSLayoutConstraint.activate([
            footerBg.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            retryBtn.trailingAnchor.constraint(equalTo: footerBg.trailingAnchor, constant: -12),
            retryBtn.centerYAnchor.constraint(equalTo: footerBg.centerYAnchor),
            retryBtn.topAnchor.constraint(greaterThanOrEqualTo: footerBg.topAnchor, constant: 6),
            retryBtn.bottomAnchor.constraint(lessThanOrEqualTo: footerBg.bottomAnchor, constant: -6),
            copyBtn.leadingAnchor.constraint(greaterThanOrEqualTo: footerBg.leadingAnchor, constant: 12),
            copyBtn.trailingAnchor.constraint(equalTo: retryBtn.leadingAnchor, constant: -8),
            copyBtn.centerYAnchor.constraint(equalTo: footerBg.centerYAnchor),
            copyBtn.topAnchor.constraint(greaterThanOrEqualTo: footerBg.topAnchor, constant: 6),
            copyBtn.bottomAnchor.constraint(lessThanOrEqualTo: footerBg.bottomAnchor, constant: -6),
        ])

        for v: NSView in [headerBg, headerDivider, scrollView, footerDivider, footerBg] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            headerBg.topAnchor.constraint(equalTo: root.topAnchor),
            headerBg.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            headerBg.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            headerDivider.topAnchor.constraint(equalTo: headerBg.bottomAnchor),
            headerDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: 0.5),

            scrollView.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),
            docContainer.widthAnchor.constraint(equalTo: scrollView.widthAnchor),

            footerDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: footerBg.topAnchor),
            footerDivider.heightAnchor.constraint(equalToConstant: 0.5),

            footerBg.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerBg.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerBg.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
    }

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        announcementService.announce(
            headerLabel.stringValue,
            priority: .high,
            channel: .aiExecutionError,
            element: window
        )
    }

    private func updateWrappingWidths(forContentWidth width: CGFloat) {
        let effectiveWidth = max(Self.minSheetSize.width, width)
        let headerMaxW = max(120, effectiveWidth - 76)
        let rowMaxW = max(120, effectiveWidth - 54)
        if abs(headerLabel.preferredMaxLayoutWidth - headerMaxW) > 0.5 {
            headerLabel.preferredMaxLayoutWidth = headerMaxW
            headerLabel.invalidateIntrinsicContentSize()
        }
        for label in rowLabels {
            if abs(label.preferredMaxLayoutWidth - rowMaxW) > 0.5 {
                label.preferredMaxLayoutWidth = rowMaxW
                label.invalidateIntrinsicContentSize()
            }
        }
    }

    public func windowDidResize(_ notification: Notification) {
        guard let window else { return }
        let width = window.contentView?.bounds.width ?? window.contentRect(forFrameRect: window.frame).width
        updateWrappingWidths(forContentWidth: width)
        window.contentView?.needsLayout = true
    }

    public func applyTextScale() {
        let headerFont = DesignTokens.fontMedium(12.5)
        let rowFont = DesignTokens.fontSmall(12)
        headerLabel.font = headerFont
        let scaledRowH = DesignTokens.scaledRowHeight(36)
        for label in rowLabels {
            label.font = rowFont
        }
        for constraint in rowMinHeightConstraints {
            constraint.constant = scaledRowH
        }
        for btn in [copyBtn, retryBtn] {
            btn.font = DesignTokens.fontSmall(11.5)
            btn.invalidateIntrinsicContentSize()
        }
        guard let window else { return }

        let scale = DesignTokens.clampedTextScale(DesignTokens.activeTextScale)
        let scaledBaseWidth =
            scale <= 1.0
            ? Self.baseSheetWidth
            : min(680, GotooScaledSheetLayout.textHeight(Self.baseSheetWidth, textScale: scale))
        let footerButtonsWidth =
            24
            + ceil(copyBtn.intrinsicContentSize.width)
            + 8
            + ceil(retryBtn.intrinsicContentSize.width)
        let desiredWidth = max(scaledBaseWidth, footerButtonsWidth)
        let widthBounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredWidth, height: Self.minSheetSize.height),
            minSize: Self.minSheetSize,
            for: window
        )

        let headerTextW = max(120, widthBounded.width - 76)
        let rowTextW = max(120, widthBounded.width - 54)
        let headerH = max(
            38,
            GotooScaledSheetLayout.wrappingTextHeight(
                for: headerLabel.stringValue,
                font: headerFont,
                width: headerTextW,
                minimum: GotooScaledSheetLayout.singleLineHeight(for: headerFont, minimum: 18)
            ) + 12
        )
        let visibleRowCount = max(1, min(rowLabels.count, 6))
        let visibleRowsHeight: CGFloat =
            if rowLabels.isEmpty {
                scaledRowH
            } else {
                rowLabels.prefix(visibleRowCount).reduce(CGFloat(0)) { total, label in
                    let textH = GotooScaledSheetLayout.wrappingTextHeight(
                        for: label.stringValue,
                        font: rowFont,
                        width: rowTextW,
                        minimum: GotooScaledSheetLayout.singleLineHeight(for: rowFont, minimum: 16)
                    )
                    return total + max(scaledRowH, textH + 12)
                }
            }
        let footerH = max(
            44,
            ceil(max(copyBtn.intrinsicContentSize.height, retryBtn.intrinsicContentSize.height)) + 12
        )
        let desiredHeight = headerH + 1 + visibleRowsHeight + footerH
        let maxPreferredHeight: CGFloat = scale <= 1.0 ? 360 : 560
        let bounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredWidth, height: min(maxPreferredHeight, desiredHeight)),
            minSize: Self.minSheetSize,
            for: window
        )
        GotooScaledSheetLayout.applyContentSize(bounded, to: window)
        updateWrappingWidths(forContentWidth: bounded.width)
        window.contentView?.needsLayout = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.surfaceRaised
        window?.contentView?.layer?.backgroundColor = theme.surfaceRaised.cgColor

        let headerTintBg = theme.danger.scalingAlpha(by: theme.isDark ? 0.22 : 0.12)
        let headerInk = theme.danger.blendedToEnsureContrast(
            over: headerTintBg.composited(over: theme.surfaceRaised),
            minimumRatio: 4.5,
            target: theme.inkPrimary
        )
        headerBg.backgroundColor = headerTintBg
        headerIcon.tintColor = theme.danger
        headerLabel.textColor = headerInk
        headerDivider.lineColor = theme.danger.scalingAlpha(by: 0.25)

        for label in rowLabels {
            label.textColor = theme.inkPrimary
        }
        for icon in rowIcons {
            icon.tintColor = theme.danger
        }
        for div in rowDividers {
            div.lineColor = theme.hairline
        }

        scrollView.applyThemeToScrollers()
        footerDivider.lineColor = theme.hairline
        footerBg.backgroundColor = theme.windowBackground
        copyBtn.applyTheme()
        retryBtn.applyTheme()
        applyTextScale()
    }

    public func formattedErrorSummary() -> String {
        report.failedOperations.map { "\($0.fileName) — \($0.reason)" }.joined(separator: "\n")
    }

    public override func cancelOperation(_ sender: Any?) {
        dismissSheet()
    }

    @objc internal func copyErrors() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(formattedErrorSummary(), forType: .string)
        copyBtn.title = GotooL10n.text("ghostDiff.errorSheet.copied", defaultValue: "Copied")
        announcementService.announce(
            GotooL10n.text("prefs.status.copiedError", defaultValue: "Copied error message"),
            priority: .medium,
            channel: .aiExecutionError,
            element: window
        )
        copyResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.copyBtn.title = GotooL10n.text("ghostDiff.errorSheet.copyErrors", defaultValue: "Copy Errors")
        }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    @objc private func retryFailed() {
        guard let retryPlan = report.makeRetryPlan(from: originalPlan) else {
            dismissSheet()
            return
        }
        dismissSheet()
        onRetryFailed?(retryPlan)
    }

    public func windowWillClose(_ notification: Notification) {
        cleanupPendingWork()
    }

    private func cleanupPendingWork() {
        announcementService.cancelPending(for: .aiExecutionError)
        copyResetWork?.cancel()
        copyResetWork = nil
    }

    internal func dismissSheet() {
        cleanupPendingWork()
        close()
        onClose?()
    }
}
