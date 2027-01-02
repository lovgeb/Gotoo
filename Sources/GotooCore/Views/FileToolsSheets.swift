import AppKit
import GotooAI
import os

// MARK: - 1. 哈希计算与对比窗口 (⌥⌘H)

public enum BatchHashVerificationState: Equatable, Sendable {
    case pending
    case computed
    case match
    case mismatch
    case missing
    case error(String)

    public var isProblemState: Bool {
        switch self {
        case .mismatch, .missing, .error:
            return true
        case .pending, .computed, .match:
            return false
        }
    }
}

public struct BatchHashRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let url: URL?
    public let relativePath: String
    public var byteCount: Int64?
    public var hashResult: FileHashResult?
    public var expectedDigest: String?
    public var expectedAlgorithm: ChecksumAlgorithm?
    public var state: BatchHashVerificationState

    public init(
        id: String,
        url: URL?,
        relativePath: String,
        byteCount: Int64? = nil,
        hashResult: FileHashResult? = nil,
        expectedDigest: String? = nil,
        expectedAlgorithm: ChecksumAlgorithm? = nil,
        state: BatchHashVerificationState = .pending
    ) {
        self.id = id
        self.url = url
        self.relativePath = relativePath
        self.byteCount = byteCount
        self.hashResult = hashResult
        self.expectedDigest = expectedDigest
        self.expectedAlgorithm = expectedAlgorithm
        self.state = state
    }

    public func digestText(for algorithm: ChecksumAlgorithm) -> String {
        guard let hashResult else { return "—" }
        let digest = algorithm.digest(from: hashResult)
        return digest.isEmpty ? "—" : digest
    }
}

private final class BatchItemUpdateCoalescer: Sendable {
    struct Entry: Sendable {
        let rowIndex: Int
        let item: BatchHashItemResult
    }

    private struct State: Sendable {
        var pending: [Entry] = []
        var flushScheduled: Bool = false
        var lastFlushUptimeNanos: UInt64 = 0
        var invalidated: Bool = false
    }

    private let minIntervalNanos: UInt64
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(minInterval: TimeInterval = 0.05) {
        let clamped = max(0, minInterval)
        self.minIntervalNanos = UInt64((clamped * 1_000_000_000.0).rounded())
    }

    func enqueue(
        rowIndex: Int,
        item: BatchHashItemResult,
        flushHandler: @escaping @MainActor @Sendable ([Entry]) -> Void
    ) {
        let now = DispatchTime.now().uptimeNanoseconds
        let minIntervalNanos = self.minIntervalNanos
        let delayNanos: UInt64? = state.withLock { current in
            guard !current.invalidated else { return nil }
            current.pending.append(Entry(rowIndex: rowIndex, item: item))
            guard !current.flushScheduled else { return nil }
            current.flushScheduled = true
            if current.lastFlushUptimeNanos == 0 {
                return 0
            }
            let elapsed = now >= current.lastFlushUptimeNanos ? now - current.lastFlushUptimeNanos : 0
            return elapsed >= minIntervalNanos ? 0 : minIntervalNanos - elapsed
        }

        guard let delayNanos else { return }
        Task { @MainActor [self] in
            if delayNanos > 0 {
                try? await Task.sleep(for: .nanoseconds(delayNanos))
            }
            let batch = self.drainPendingForFlush()
            guard !batch.isEmpty else { return }
            flushHandler(batch)
        }
    }

    func cancelAndClear() {
        state.withLock { current in
            current.invalidated = true
            current.flushScheduled = false
            current.pending.removeAll()
        }
    }

    private func drainPendingForFlush() -> [Entry] {
        state.withLock { current in
            current.flushScheduled = false
            guard !current.invalidated, !current.pending.isEmpty else {
                return []
            }
            current.lastFlushUptimeNanos = DispatchTime.now().uptimeNanoseconds
            let drained = current.pending
            current.pending.removeAll(keepingCapacity: true)
            return drained
        }
    }
}

@MainActor
public final class FileHashWindowController:
    GotooAccessibleWindowController,
    NSWindowDelegate,
    GotooThemeable,
    TextScaleResponsive,
    NSTableViewDataSource,
    NSTableViewDelegate
{

    private enum BatchColumnID {
        static let path = NSUserInterfaceItemIdentifier("batchHash.path")
        static let size = NSUserInterfaceItemIdentifier("batchHash.size")
        static let digest = NSUserInterfaceItemIdentifier("batchHash.digest")
        static let status = NSUserInterfaceItemIdentifier("batchHash.status")
    }

    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            operationBar.announcementService = announcementService
        }
    }

    public let isBatchMode: Bool
    private let fileURL: URL
    private let sourceURLs: [URL]
    private let singleTarget: HashTarget
    private let sourceTargets: [HashTarget]
    private var batchRootURL: URL
    private var activeManifestURL: URL?
    private var result: FileHashResult?
    private var remoteResult: RemoteChecksumService.RemoteChecksumResult?

    public private(set) var selectedAlgorithm: ChecksumAlgorithm = .sha256
    public private(set) var showMismatchesOnly: Bool = false
    public private(set) var batchRows: [BatchHashRow] = []
    public private(set) var displayedBatchRows: [BatchHashRow] = []
    private var batchRemoteTargetByRowID: [String: HashTarget] = [:]
    private var batchRemoteDigestsByRowID: [String: [ChecksumAlgorithm: String]] = [:]
    private var attemptedRemoteAlgorithmsByRowID: [String: Set<ChecksumAlgorithm>] = [:]

    private let resultCard = GotooCardView(frame: .zero)
    private let fileIconView = NSImageView(frame: .zero)
    private let fileNameLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMedium(13),
        alignment: .left,
        lineBreakMode: .byTruncatingMiddle
    )
    private let statusLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.hash.computing", defaultValue: "Computing hashes…"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .left
    )
    private var valueFields: [(String, GotooCapsuleTextField)] = []
    private var secondaryLabels: [NSTextField] = []
    private let cmpDivider = HairlineView(frame: .zero)
    private let footerDivider = HairlineView(frame: .zero)
    private let compareField = GotooCapsuleTextField(frame: .zero)
    private let matchBadge = GotooStatusBadge(frame: .zero)
    private let streamFallbackBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.hash.remote.streamLocally", defaultValue: "Stream & Hash Locally"),
        symbol: "arrow.down.circle",
        style: .neutral
    )
    private let operationBar = ToolOperationBar(frame: .zero)
    private let closeBtn = GotooPillButton(title: GotooL10n.text("common.close", defaultValue: "Close"), style: .neutral)
    private let copyAllBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.hash.copyAllReport", defaultValue: "Copy Full Report"),
        symbol: "doc.on.doc",
        style: .accent
    )

    // Batch-mode controls
    private let algorithmLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.hash.batch.algorithm", defaultValue: "Algorithm"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .left
    )
    private let algorithmPopUp = GotooPopUpButton(frame: .zero)
    private let mismatchesOnlyCheck = GotooCheckBox(
        title: GotooL10n.text("fileTools.hash.batch.mismatchesOnly", defaultValue: "Mismatches Only"),
        isChecked: false
    )
    private let importManifestBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.hash.batch.importManifest", defaultValue: "Import Manifest…"),
        symbol: "doc.text.magnifyingglass",
        style: .neutral
    )
    private let exportManifestBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.hash.batch.exportManifest", defaultValue: "Export Manifest…"),
        symbol: "square.and.arrow.up",
        style: .neutral
    )
    private let batchScrollView = NSScrollView(frame: .zero)
    private let batchTableView = GotooAccessibleTableView(frame: .zero)
    private let selectedDetailLabel = NSTextField(wrappingLabelWithString: "")

    internal var visibleScreenFrameOverrideForTesting: NSRect?

    private var appliedExtraFooterHeight: CGFloat = 0
    private var hashTask: Task<Void, Never>?
    private var hashCancelToken: ToolOperationCancelToken?
    private var activeBatchItemCoalescer: BatchItemUpdateCoalescer?
    private var hashGeneration: UInt64 = 0

    public convenience init(url: URL) {
        self.init(singleFileURL: url)
    }

    public convenience init(target: HashTarget) {
        self.init(targets: [target])
    }

    public convenience init(urls: [URL]) {
        let localTargets = urls.filter(\.isFileURL).map { HashTarget.local(url: $0) }
        self.init(targets: localTargets)
    }

    public init(targets: [HashTarget]) {
        if targets.count == 1,
            let single = targets.first,
            !single.isDirectory,
            !(single.localURL.map(ChecksumManifestService.isRecognizedManifestURL) ?? false)
        {
            self.isBatchMode = false
            self.singleTarget = single
            self.sourceTargets = [single]
            self.fileURL = single.url
            self.sourceURLs = single.isRemote ? [] : [single.url]
            self.batchRootURL = single.localURL?.deletingLastPathComponent() ?? URL(fileURLWithPath: "/")
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 680, height: 422),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            win.title = "\(GotooL10n.text("fileTools.hash.windowTitlePrefix", defaultValue: "File Hash")) · \(single.displayName)"
            win.isReleasedWhenClosed = false
            super.init(window: win)
            win.delegate = self
            buildUI()
            registerForThemeUpdates()
            applyTheme()
            rebuildKeyViewLoop()
            if single.isRemote {
                computeRemoteAsync()
            } else {
                computeAsync()
            }
            return
        }

        self.isBatchMode = true
        let localURLs = targets.compactMap { target -> URL? in
            if case .local(let url, _) = target.location {
                return url
            }
            return nil
        }
        let fallbackURL = targets.first?.url ?? URL(fileURLWithPath: "/")
        self.singleTarget = targets.first ?? HashTarget.local(url: fallbackURL, isDirectory: false)
        self.sourceTargets = targets
        self.fileURL = fallbackURL
        self.sourceURLs = localURLs
        if targets.count == 1, let only = localURLs.first {
            if ChecksumManifestService.isRecognizedManifestURL(only) {
                self.activeManifestURL = only
                self.batchRootURL = only.deletingLastPathComponent()
            } else if Self.isDirectoryURL(only) {
                self.batchRootURL = only
            } else {
                self.batchRootURL = only.deletingLastPathComponent()
            }
        } else if let firstLocal = localURLs.first {
            self.batchRootURL = firstLocal.deletingLastPathComponent()
        } else {
            self.batchRootURL = FileManager.default.homeDirectoryForCurrentUser
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 540),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.minSize = NSSize(width: 720, height: 420)
        win.title = GotooL10n.text("fileTools.hash.batch.windowTitle", defaultValue: "Batch Checksums & Manifest Verification")
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildBatchUI()
        registerForThemeUpdates()
        applyTheme()
        rebuildKeyViewLoop()

        if let manifestURL = activeManifestURL {
            importManifest(from: manifestURL)
        } else {
            startBatchHashingAsync()
        }
    }

    private init(singleFileURL url: URL) {
        let target = HashTarget.local(url: url, isDirectory: false)
        self.isBatchMode = false
        self.singleTarget = target
        self.sourceTargets = [target]
        self.fileURL = url
        self.sourceURLs = [url]
        self.batchRootURL = url.deletingLastPathComponent()
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 422),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.format("fileTools.hash.windowTitleFormat", defaultValue: "File Checksums · %@", url.lastPathComponent)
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

    private static func isDirectoryURL(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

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
        let dividerColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        footerDivider.lineColor = dividerColor
        operationBar.applyTheme()
        resultCard.needsDisplay = true

        if isBatchMode {
            algorithmLabel.textColor = theme.inkSecondary
            selectedDetailLabel.textColor = theme.danger
            algorithmPopUp.applyTheme()
            mismatchesOnlyCheck.needsDisplay = true
            batchTableView.backgroundColor = .clear
            reloadBatchTableData()
        } else {
            for (_, field) in valueFields {
                field.applyTheme()
            }
            compareField.applyTheme()
            cmpDivider.lineColor = dividerColor
            evaluateComparison(announce: false)
        }

        applyTextScale()
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    public func applyTextScale() {
        operationBar.applyTextScale()
        if isBatchMode {
            let titleFont = DesignTokens.fontMedium(13)
            let secondaryFont = DesignTokens.fontSmall(11.5)
            let detailFont = DesignTokens.fontSmall(11)
            let buttonFont = DesignTokens.fontMedium(11)

            fileNameLabel.font = titleFont
            statusLabel.font = secondaryFont
            algorithmLabel.font = secondaryFont
            selectedDetailLabel.font = detailFont
            closeBtn.font = buttonFont
            copyAllBtn.font = buttonFont
            importManifestBtn.font = buttonFont
            exportManifestBtn.font = buttonFont

            algorithmPopUp.applyTextScale()
            mismatchesOnlyCheck.applyTextScale()
            DesignTokens.configureScaledRowHeight(28, for: batchTableView)
            updateBatchTableColumnWidths()
            batchTableView.reloadData()
            updateSelectedRowDetail(relayout: false)
            layoutBatchUI(resizeWindowToFit: true)
            rebuildKeyViewLoop()
            return
        }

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

    public func windowDidResize(_ notification: Notification) {
        if isBatchMode {
            layoutBatchUI(resizeWindowToFit: false)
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

        let W = content.bounds.width
        let H = content.bounds.height

        fileIconView.imageScaling = .scaleProportionallyUpOrDown
        fileIconView.image = ThumbnailService.shared.immediateIcon(
            for: FileEntry(url: fileURL, name: singleTarget.displayName, isDirectory: false, isRemote: singleTarget.isRemote),
            size: 22
        )
        fileIconView.frame = NSRect(x: 18, y: H - 44, width: 22, height: 22)
        content.addSubview(fileIconView)

        fileNameLabel.stringValue = singleTarget.displayName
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

            let copyBtn = GotooPillButton(title: GotooL10n.text("common.copy", defaultValue: "Copy"), style: .neutral)
            copyBtn.controlSize = .small
            copyBtn.tag = idx
            copyBtn.target = self
            copyBtn.action = #selector(copyHash(_:))
            copyBtn.frame = NSRect(x: W - 84, y: y, width: 56, height: 25)
            content.addSubview(copyBtn)
            y -= 32
        }

        cmpDivider.frame = NSRect(x: 28, y: 146, width: W - 56, height: DesignTokens.strokeHairline)
        cmpDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        content.addSubview(cmpDivider)

        let cmpLbl = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("fileTools.hash.compareLabel", defaultValue: "Verify"),
            font: DesignTokens.fontSmall(11.5),
            alignment: .right
        )
        cmpLbl.textColor = theme.inkSecondary
        cmpLbl.frame = NSRect(x: 20, y: 108, width: 64, height: 26)
        secondaryLabels.append(cmpLbl)
        content.addSubview(cmpLbl)

        compareField.placeholderString = GotooL10n.text(
            "fileTools.hash.comparePlaceholder",
            defaultValue: "Paste expected MD5 / SHA / CRC32 to verify automatically"
        )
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

        streamFallbackBtn.controlSize = .small
        streamFallbackBtn.target = self
        streamFallbackBtn.action = #selector(startStreamingFallback)
        let streamBtnW = max(148, ceil(streamFallbackBtn.intrinsicContentSize.width) + 12)
        streamFallbackBtn.frame = NSRect(x: W - 28 - streamBtnW, y: 70, width: streamBtnW, height: 24)
        streamFallbackBtn.isHidden = true
        content.addSubview(streamFallbackBtn)

        footerDivider.frame = NSRect(x: 0, y: 50, width: W, height: DesignTokens.strokeHairline)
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

    private func buildBatchUI() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        fileIconView.imageScaling = .scaleProportionallyUpOrDown
        let iconIsDir = sourceURLs.count == 1 && Self.isDirectoryURL(fileURL)
        fileIconView.image = ThumbnailService.shared.immediateIcon(for: FileEntry(url: fileURL, isDirectory: iconIsDir), size: 22)
        content.addSubview(fileIconView)

        fileNameLabel.stringValue = batchHeaderTitle()
        fileNameLabel.font = DesignTokens.fontMedium(13)
        fileNameLabel.textColor = theme.inkPrimary
        fileNameLabel.lineBreakMode = .byTruncatingMiddle
        content.addSubview(fileNameLabel)

        statusLabel.stringValue = GotooL10n.text("fileTools.hash.batch.status.scanning", defaultValue: "Scanning files…")
        statusLabel.font = DesignTokens.fontSmall(11.5)
        statusLabel.textColor = theme.inkTertiary
        statusLabel.lineBreakMode = .byTruncatingTail
        content.addSubview(statusLabel)

        algorithmLabel.textColor = theme.inkSecondary
        content.addSubview(algorithmLabel)

        algorithmPopUp.setCases(ChecksumAlgorithm.allCases, selected: selectedAlgorithm, title: \.displayName)
        algorithmPopUp.onSelect = { [weak self] index, _ in
            guard let self, let algo = ChecksumAlgorithm.allCases[safe: index] else { return }
            self.setAlgorithm(algo)
        }
        GotooAccessibilityHelpers.associateLabel(algorithmLabel, with: algorithmPopUp)
        content.addSubview(algorithmPopUp)

        mismatchesOnlyCheck.isChecked = showMismatchesOnly
        mismatchesOnlyCheck.onToggle = { [weak self] checked in
            self?.setShowMismatchesOnly(checked)
        }
        content.addSubview(mismatchesOnlyCheck)

        importManifestBtn.target = self
        importManifestBtn.action = #selector(importManifestClicked)
        content.addSubview(importManifestBtn)

        exportManifestBtn.target = self
        exportManifestBtn.action = #selector(exportManifestClicked)
        content.addSubview(exportManifestBtn)

        resultCard.showsShadow = false
        content.addSubview(resultCard)

        configureBatchTableView()
        batchScrollView.documentView = batchTableView
        batchScrollView.hasVerticalScroller = true
        batchScrollView.hasHorizontalScroller = false
        batchScrollView.autohidesScrollers = true
        batchScrollView.drawsBackground = false
        batchScrollView.borderType = .noBorder
        resultCard.addSubview(batchScrollView)

        selectedDetailLabel.isEditable = false
        selectedDetailLabel.isSelectable = false
        selectedDetailLabel.isBordered = false
        selectedDetailLabel.drawsBackground = false
        selectedDetailLabel.font = DesignTokens.fontSmall(11)
        selectedDetailLabel.textColor = theme.danger
        selectedDetailLabel.lineBreakMode = .byWordWrapping
        selectedDetailLabel.maximumNumberOfLines = 3
        selectedDetailLabel.isHidden = true
        content.addSubview(selectedDetailLabel)

        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        content.addSubview(footerDivider)

        operationBar.announcementService = announcementService
        operationBar.announcementChannel = .fileTools
        operationBar.announcementElementProvider = { [weak self] in self?.window }
        operationBar.onCancel = { [weak self] in
            self?.cancelHashing()
        }
        content.addSubview(operationBar)

        closeBtn.title = GotooL10n.text("common.close", defaultValue: "Close")
        closeBtn.target = self
        closeBtn.action = #selector(closeWin)
        content.addSubview(closeBtn)

        copyAllBtn.title = GotooL10n.text("fileTools.hash.batch.copyReport", defaultValue: "Copy Report")
        copyAllBtn.target = self
        copyAllBtn.action = #selector(copyAllHashes)
        content.addSubview(copyAllBtn)

        layoutBatchUI(resizeWindowToFit: true)
    }

    private func configureBatchTableView() {
        let pathCol = NSTableColumn(identifier: BatchColumnID.path)
        pathCol.title = GotooL10n.text("fileTools.hash.batch.col.path", defaultValue: "Relative Path")
        pathCol.width = 250
        pathCol.minWidth = 140
        pathCol.resizingMask = [.autoresizingMask, .userResizingMask]

        let sizeCol = NSTableColumn(identifier: BatchColumnID.size)
        sizeCol.title = GotooL10n.text("fileTools.hash.batch.col.size", defaultValue: "Size")
        sizeCol.width = 76
        sizeCol.minWidth = 60
        sizeCol.maxWidth = 120
        sizeCol.resizingMask = .userResizingMask

        let digestCol = NSTableColumn(identifier: BatchColumnID.digest)
        digestCol.title = batchDigestColumnTitle(for: selectedAlgorithm)
        digestCol.width = 340
        digestCol.minWidth = 160
        digestCol.resizingMask = [.autoresizingMask, .userResizingMask]

        let statusCol = NSTableColumn(identifier: BatchColumnID.status)
        statusCol.title = GotooL10n.text("fileTools.hash.batch.col.status", defaultValue: "Status")
        statusCol.width = 120
        statusCol.minWidth = 96
        statusCol.maxWidth = 160
        statusCol.resizingMask = .userResizingMask

        batchTableView.addTableColumn(pathCol)
        batchTableView.addTableColumn(sizeCol)
        batchTableView.addTableColumn(digestCol)
        batchTableView.addTableColumn(statusCol)
        updateBatchTableColumnWidths()
        batchTableView.headerView = NSTableHeaderView()
        batchTableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        batchTableView.backgroundColor = .clear
        batchTableView.usesAlternatingRowBackgroundColors = false
        batchTableView.selectionHighlightStyle = .regular
        batchTableView.intercellSpacing = NSSize(width: 8, height: 2)
        DesignTokens.configureScaledRowHeight(28, for: batchTableView)
        batchTableView.setAccessibilityLabel(
            GotooL10n.text("fileTools.hash.batch.tableAccessibilityLabel", defaultValue: "Batch checksum results")
        )
        batchTableView.dataSource = self
        batchTableView.delegate = self
    }

    private func batchDigestColumnTitle(for algorithm: ChecksumAlgorithm) -> String {
        let baseTitle = GotooL10n.text("fileTools.hash.batch.col.digest", defaultValue: "Digest")
        return "\(baseTitle) (\(algorithm.displayName))"
    }

    private func updateDigestColumnHeader() {
        if let digestCol = batchTableView.tableColumn(withIdentifier: BatchColumnID.digest) {
            digestCol.title = batchDigestColumnTitle(for: selectedAlgorithm)
            batchTableView.headerView?.needsDisplay = true
        }
    }

    private func updateBatchTableColumnWidths() {
        if let sizeCol = batchTableView.tableColumn(withIdentifier: BatchColumnID.size) {
            let minW = GotooScaledSheetLayout.textHeight(60)
            let maxW = GotooScaledSheetLayout.textHeight(120)
            sizeCol.minWidth = minW
            sizeCol.maxWidth = maxW
            sizeCol.width = max(minW, min(maxW, GotooScaledSheetLayout.textHeight(76)))
        }
        if let statusCol = batchTableView.tableColumn(withIdentifier: BatchColumnID.status) {
            let minW = GotooScaledSheetLayout.textHeight(96)
            let maxW = GotooScaledSheetLayout.textHeight(160)
            statusCol.minWidth = minW
            statusCol.maxWidth = maxW
            statusCol.width = max(minW, min(maxW, GotooScaledSheetLayout.textHeight(120)))
        }
    }

    private func scaledAlgorithmPopUpWidth() -> CGFloat {
        let font = DesignTokens.fontSmall(12)
        let widestTitle =
            ChecksumAlgorithm.allCases
            .map { ceil(($0.displayName as NSString).size(withAttributes: [.font: font]).width) }
            .max() ?? 0
        let paddedWidth = widestTitle + GotooScaledSheetLayout.textHeight(36)
        return max(GotooScaledSheetLayout.textHeight(104), paddedWidth)
    }

    private func layoutBatchUI(resizeWindowToFit: Bool = false) {
        guard let win = window, let content = win.contentView else { return }
        let margin: CGFloat = 16
        let controlGap: CGFloat = 8
        let clusterGap: CGFloat = 12

        let titleFont = fileNameLabel.font ?? DesignTokens.fontMedium(13)
        let statusFont = statusLabel.font ?? DesignTokens.fontSmall(11.5)
        let algoFont = algorithmLabel.font ?? DesignTokens.fontSmall(11.5)
        let detailFont = selectedDetailLabel.font ?? DesignTokens.fontSmall(11)

        let headerTopPad = GotooScaledSheetLayout.rowSpacing(12)
        let headerGap = GotooScaledSheetLayout.rowSpacing(2)
        let headerTitleH = GotooScaledSheetLayout.singleLineHeight(
            for: titleFont,
            minimum: GotooScaledSheetLayout.textHeight(17)
        )
        let headerStatusH = GotooScaledSheetLayout.singleLineHeight(
            for: statusFont,
            minimum: GotooScaledSheetLayout.textHeight(15)
        )
        let headerBlockH = headerTitleH + headerGap + headerStatusH
        let iconSize = min(headerBlockH, GotooScaledSheetLayout.textHeight(22))

        let toolbarGapFromHeader = GotooScaledSheetLayout.rowSpacing(8)
        let toolbarRowGap = GotooScaledSheetLayout.rowSpacing(8)
        let algoLabelH = GotooScaledSheetLayout.singleLineHeight(
            for: algoFont,
            minimum: GotooScaledSheetLayout.textHeight(16)
        )
        let toolbarControlH = max(
            GotooScaledSheetLayout.controlHeight(28),
            max(
                max(ceil(algorithmPopUp.intrinsicContentSize.height), ceil(mismatchesOnlyCheck.intrinsicContentSize.height)),
                max(
                    max(ceil(importManifestBtn.intrinsicContentSize.height), ceil(exportManifestBtn.intrinsicContentSize.height)),
                    algoLabelH
                )
            )
        )

        let algoLabelW = max(
            GotooScaledSheetLayout.textHeight(56),
            ceil(algorithmLabel.intrinsicContentSize.width) + 6
        )
        let popUpW = scaledAlgorithmPopUpWidth()
        let checkW = max(
            GotooScaledSheetLayout.textHeight(116),
            ceil(mismatchesOnlyCheck.intrinsicContentSize.width) + 6
        )
        let importW = GotooScaledSheetLayout.buttonWidth(for: importManifestBtn, minimum: 124, extraPadding: 10)
        let exportW = GotooScaledSheetLayout.buttonWidth(for: exportManifestBtn, minimum: 124, extraPadding: 10)

        let leftClusterW = algoLabelW + 6 + popUpW + clusterGap + checkW
        let rightClusterW = importW + controlGap + exportW

        let footerBottom = GotooScaledSheetLayout.rowSpacing(12)
        let footerTop = GotooScaledSheetLayout.rowSpacing(8)
        let copyAllW = GotooScaledSheetLayout.buttonWidth(for: copyAllBtn, minimum: 114, extraPadding: 10)
        let closeW = GotooScaledSheetLayout.buttonWidth(for: closeBtn, minimum: 72, extraPadding: 10)
        let barHeight = max(
            GotooScaledSheetLayout.controlHeight(28),
            max(
                operationBar.preferredHeight(),
                max(ceil(copyAllBtn.intrinsicContentSize.height), ceil(closeBtn.intrinsicContentSize.height))
            )
        )
        let footerHeight = footerBottom + barHeight + footerTop

        let sectionGap = GotooScaledSheetLayout.rowSpacing(10)
        let minToolbarW = margin * 2 + max(leftClusterW, rightClusterW)
        let minFooterW = margin * 2 + GotooScaledSheetLayout.textHeight(120) + 10 + closeW + controlGap + copyAllW
        let rawMinW = max(720, max(minToolbarW, minFooterW))
        let twoRowToolbarH = toolbarControlH * 2 + toolbarRowGap
        let minTableH = GotooScaledSheetLayout.textHeight(120)
        let rawMinH = max(
            420,
            headerTopPad + headerBlockH + toolbarGapFromHeader + twoRowToolbarH + sectionGap + minTableH + sectionGap + footerHeight
        )

        let visibleFrame = visibleScreenFrameOverrideForTesting ?? win.screen?.visibleFrame
        let clampedMinSize: NSSize
        if let visibleFrame, visibleFrame.width > 0, visibleFrame.height > 0 {
            clampedMinSize = NSSize(
                width: min(rawMinW, max(520, floor(visibleFrame.width - 48))),
                height: min(rawMinH, max(360, floor(visibleFrame.height - 48)))
            )
        } else {
            clampedMinSize = NSSize(width: rawMinW, height: rawMinH)
        }
        win.minSize = clampedMinSize

        if resizeWindowToFit {
            let desiredSize = NSSize(
                width: max(860, max(GotooScaledSheetLayout.textHeight(860), clampedMinSize.width)),
                height: max(540, max(GotooScaledSheetLayout.textHeight(540), clampedMinSize.height))
            )
            let bounded: NSSize
            if let overrideFrame = visibleScreenFrameOverrideForTesting {
                bounded = GotooScaledSheetLayout.boundedSheetSize(
                    desired: desiredSize,
                    minSize: clampedMinSize,
                    screenVisibleFrame: overrideFrame
                )
            } else {
                bounded = GotooScaledSheetLayout.boundedSheetSize(
                    desired: desiredSize,
                    minSize: clampedMinSize,
                    for: win
                )
            }
            GotooScaledSheetLayout.applyContentSize(bounded, to: win)
        }

        let width = content.bounds.width
        let height = content.bounds.height

        let headerTitleY = height - headerTopPad - headerTitleH
        let headerStatusY = headerTitleY - headerGap - headerStatusH
        let headerBottomY = headerStatusY
        let iconY = headerBottomY + floor((headerBlockH - iconSize) / 2)
        let headerTextX = margin + iconSize + 8
        let headerTextW = max(120, width - headerTextX - margin)

        fileIconView.frame = NSRect(x: margin, y: iconY, width: iconSize, height: iconSize)
        fileNameLabel.frame = NSRect(x: headerTextX, y: headerTitleY, width: headerTextW, height: headerTitleH)
        statusLabel.frame = NSRect(x: headerTextX, y: headerStatusY, width: headerTextW, height: headerStatusH)

        let availableToolbarW = max(200, width - margin * 2)
        let wrapsToolbar = (leftClusterW + clusterGap + rightClusterW) > availableToolbarW
        let toolbarRow1Y = headerBottomY - toolbarGapFromHeader - toolbarControlH

        algorithmLabel.frame = NSRect(x: margin, y: toolbarRow1Y, width: algoLabelW, height: toolbarControlH)
        algorithmPopUp.frame = NSRect(
            x: algorithmLabel.frame.maxX + 6,
            y: toolbarRow1Y,
            width: popUpW,
            height: toolbarControlH
        )
        let checkX = algorithmPopUp.frame.maxX + clusterGap
        let maxCheckW = max(DesignTokens.minPointerTargetSize, width - margin - checkX)
        mismatchesOnlyCheck.frame = NSRect(
            x: checkX,
            y: toolbarRow1Y,
            width: min(checkW, maxCheckW),
            height: toolbarControlH
        )

        let toolbarBottomY: CGFloat
        if wrapsToolbar {
            let toolbarRow2Y = toolbarRow1Y - toolbarRowGap - toolbarControlH
            importManifestBtn.frame = NSRect(
                x: margin,
                y: toolbarRow2Y,
                width: importW,
                height: toolbarControlH
            )
            exportManifestBtn.frame = NSRect(
                x: importManifestBtn.frame.maxX + controlGap,
                y: toolbarRow2Y,
                width: exportW,
                height: toolbarControlH
            )
            toolbarBottomY = toolbarRow2Y
        } else {
            exportManifestBtn.frame = NSRect(
                x: width - margin - exportW,
                y: toolbarRow1Y,
                width: exportW,
                height: toolbarControlH
            )
            importManifestBtn.frame = NSRect(
                x: exportManifestBtn.frame.minX - controlGap - importW,
                y: toolbarRow1Y,
                width: importW,
                height: toolbarControlH
            )
            toolbarBottomY = toolbarRow1Y
        }

        let cardBottom: CGFloat
        if !selectedDetailLabel.isHidden, !selectedDetailLabel.stringValue.isEmpty {
            let detailGap = GotooScaledSheetLayout.rowSpacing(6)
            let detailW = max(200, width - margin * 2)
            let minDetailH = GotooScaledSheetLayout.singleLineHeight(
                for: detailFont,
                minimum: GotooScaledSheetLayout.textHeight(16)
            )
            let detailH = GotooScaledSheetLayout.wrappingTextHeight(
                for: selectedDetailLabel.stringValue,
                font: detailFont,
                width: detailW,
                minimum: minDetailH
            )
            selectedDetailLabel.frame = NSRect(
                x: margin,
                y: footerHeight + detailGap,
                width: detailW,
                height: detailH
            )
            cardBottom = selectedDetailLabel.frame.maxY + detailGap
        } else {
            selectedDetailLabel.frame = .zero
            cardBottom = footerHeight + sectionGap
        }

        let cardTop = toolbarBottomY - sectionGap
        let cardHeight = max(80, cardTop - cardBottom)
        resultCard.frame = NSRect(x: margin, y: cardBottom, width: max(200, width - margin * 2), height: cardHeight)
        batchScrollView.frame = NSRect(
            x: 1,
            y: 1,
            width: max(0, resultCard.bounds.width - 2),
            height: max(0, resultCard.bounds.height - 2)
        )

        footerDivider.frame = NSRect(x: 0, y: footerHeight, width: width, height: DesignTokens.strokeHairline)
        copyAllBtn.frame = NSRect(x: width - margin - copyAllW, y: footerBottom, width: copyAllW, height: barHeight)
        closeBtn.frame = NSRect(x: copyAllBtn.frame.minX - controlGap - closeW, y: footerBottom, width: closeW, height: barHeight)
        operationBar.frame = NSRect(
            x: margin,
            y: footerBottom,
            width: max(120, closeBtn.frame.minX - 10 - margin),
            height: barHeight
        )
        operationBar.needsLayout = true
        content.needsLayout = true
        content.needsDisplay = true
    }

    private func batchHeaderTitle() -> String {
        if let manifestURL = activeManifestURL {
            return manifestURL.lastPathComponent
        }
        if sourceTargets.count == 1, let only = sourceTargets.first {
            return only.displayName
        }
        return String(
            format: GotooL10n.text("fileTools.hash.batch.headerItemsFormat", defaultValue: "%lld Selected Items"),
            Int64(sourceTargets.count)
        )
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

    private func stopActiveHashTask(stopOperationBar: Bool = true) {
        activeBatchItemCoalescer?.cancelAndClear()
        activeBatchItemCoalescer = nil
        hashCancelToken?.cancel()
        hashCancelToken = nil
        hashTask?.cancel()
        hashTask = nil
        hashGeneration &+= 1
        if stopOperationBar {
            operationBar.stop(hide: true)
        }
    }

    public func cancelHashing() {
        guard operationBar.isRunning || hashTask != nil else { return }
        stopActiveHashTask()
        statusLabel.textColor = AppState.shared.resolvedTheme.inkTertiary
        if isBatchMode {
            statusLabel.setAccessibleStatus(
                GotooL10n.text("fileTools.hash.batch.status.cancelled", defaultValue: "Hash calculation cancelled"),
                priority: .medium,
                channel: .fileTools,
                service: announcementService,
                element: window
            )
        } else {
            statusLabel.setAccessibleStatus(
                GotooL10n.text("fileTools.hash.cancelled", defaultValue: "Calculation cancelled"),
                priority: .medium,
                channel: .fileTools,
                service: announcementService,
                element: window
            )
        }
    }

    public func setCompareText(_ text: String) {
        compareField.stringValue = text
        evaluateComparison()
    }

    public func setAlgorithm(_ algorithm: ChecksumAlgorithm) {
        selectedAlgorithm = algorithm
        algorithmPopUp.selectCase(algorithm, in: ChecksumAlgorithm.allCases)
        if isBatchMode {
            updateDigestColumnHeader()
            reloadBatchTableData()
            let algorithmTitle = GotooL10n.text("fileTools.hash.batch.algorithm", defaultValue: "Algorithm")
            announcementService.announce(
                "\(algorithmTitle): \(algorithm.displayName)",
                priority: .medium,
                channel: .fileTools,
                element: window
            )
            backfillMissingLocalDigestsIfNeeded(for: algorithm)
            fetchMissingRemoteDigestsIfNeeded(for: algorithm)
        }
    }

    public func setShowMismatchesOnly(_ enabled: Bool) {
        showMismatchesOnly = enabled
        mismatchesOnlyCheck.isChecked = enabled
        rebuildDisplayedBatchRows()
        if isBatchMode {
            reloadBatchTableData()
            updateSelectedRowDetail(relayout: true)
            if enabled {
                let filterTitle = GotooL10n.text("fileTools.hash.batch.mismatchesOnly", defaultValue: "Mismatches Only")
                let filteredCount = displayedBatchRows.count
                let totalCount = batchRows.count
                let theme = AppState.shared.resolvedTheme
                statusLabel.textColor = filteredCount > 0 ? theme.danger : theme.inkTertiary
                statusLabel.setAccessibleStatus(
                    "\(filterTitle): \(filteredCount) / \(totalCount)",
                    priority: .medium,
                    channel: .fileTools,
                    service: announcementService,
                    element: window
                )
            } else {
                updateBatchSummaryStatus(announce: true)
            }
        }
    }

    internal var operationBarForTesting: ToolOperationBar { operationBar }
    internal var hasActiveHashTaskForTesting: Bool { hashTask != nil }
    internal var batchTableViewForTesting: NSTableView { batchTableView }
    internal var statusTextForTesting: String { statusLabel.stringValue }
    internal var statusLabelForTesting: NSTextField { statusLabel }
    internal var selectedDetailLabelForTesting: NSTextField { selectedDetailLabel }
    internal var algorithmLabelForTesting: NSTextField { algorithmLabel }
    internal var algorithmPopUpForTesting: GotooPopUpButton { algorithmPopUp }
    internal var mismatchesOnlyCheckForTesting: GotooCheckBox { mismatchesOnlyCheck }
    internal var importManifestBtnForTesting: GotooPillButton { importManifestBtn }
    internal var exportManifestBtnForTesting: GotooPillButton { exportManifestBtn }
    internal var closeBtnForTesting: GotooPillButton { closeBtn }
    internal var copyAllBtnForTesting: GotooPillButton { copyAllBtn }
    internal var streamFallbackBtnForTesting: GotooPillButton { streamFallbackBtn }
    internal var remoteResultForTesting: RemoteChecksumService.RemoteChecksumResult? { remoteResult }
    internal private(set) var batchTableReloadCountForTesting: Int = 0
    internal var sftpBatchChecksumResolverForTesting: (@Sendable ([HashTarget], [ChecksumAlgorithm]) async -> [RemoteChecksumService.RemoteChecksumResolution])?
    internal var batchRowCountForTesting: Int { batchRows.count }
    internal var computedBatchRowCountForTesting: Int {
        batchRows.filter {
            if case .computed = $0.state {
                return true
            }
            return false
        }.count
    }

    internal func waitForActiveHashTaskForTesting() async {
        await hashTask?.value
    }

    internal func batchRowSHA256ForTesting(named relativePath: String) -> String? {
        batchRows.first(where: { $0.relativePath == relativePath })?.hashResult?.sha256
    }

    internal func startBatchHashingForTesting() {
        startBatchHashingAsync()
    }

    internal func applyRemoteResolutionForTesting(_ resolution: RemoteChecksumService.RemoteChecksumResolution) {
        stopActiveHashTask()
        handleRemoteResolution(resolution)
    }

    internal func copyAllHashesForTesting() {
        copyAllHashes()
    }

    private func rebuildDisplayedBatchRows() {
        if showMismatchesOnly {
            displayedBatchRows = batchRows.filter { $0.state.isProblemState }
        } else {
            displayedBatchRows = batchRows
        }
    }

    private func reloadBatchTableData() {
        batchTableReloadCountForTesting += 1
        batchTableView.reloadData()
    }

    private func rebuildDisplayedBatchRowsAndReload() {
        rebuildDisplayedBatchRows()
        reloadBatchTableData()
    }

    internal func applyHashResultForTesting(_ res: Result<FileHashResult, FileOpError>) {
        stopActiveHashTask()
        handleHashResult(res)
    }

    // MARK: - Single-File Computation

    private func computeRemoteAsync() {
        stopActiveHashTask()
        let target = singleTarget
        let generation = hashGeneration
        let token = ToolOperationCancelToken()
        hashCancelToken = token
        streamFallbackBtn.isHidden = true

        let queryStatus = String(
            format: GotooL10n.text("fileTools.hash.remote.queryingFormat", defaultValue: "Querying %@ server checksum…"),
            target.protocolLabel
        )
        statusLabel.textColor = AppState.shared.resolvedTheme.inkTertiary
        statusLabel.stringValue = queryStatus
        operationBar.startIndeterminate(status: queryStatus)

        hashTask = Task { @MainActor [weak self] in
            let resolution = await RemoteChecksumService.resolveChecksums(
                for: target,
                isCancelled: token.isCancelledClosure
            )
            guard let self, !token.isCancelled, !Task.isCancelled, self.hashGeneration == generation else { return }
            self.hashTask = nil
            self.hashCancelToken = nil
            self.operationBar.stop(hide: true)
            self.handleRemoteResolution(resolution)
        }
    }

    @objc public func startStreamingFallback() {
        guard !isBatchMode else { return }
        stopActiveHashTask()
        let target = singleTarget
        let generation = hashGeneration
        let token = ToolOperationCancelToken()
        let throttler = ToolOperationProgressThrottler(minInterval: 0.05)
        hashCancelToken = token
        streamFallbackBtn.isHidden = true

        let streamingStatus = GotooL10n.text(
            "fileTools.hash.remote.streamingStatus",
            defaultValue: "Streaming remote file for local hashing…"
        )
        statusLabel.textColor = AppState.shared.resolvedTheme.inkTertiary
        statusLabel.stringValue = streamingStatus
        operationBar.startDeterminate(status: streamingStatus, fraction: 0.0)

        hashTask = Task { @MainActor [weak self] in
            let resolution = await RemoteChecksumService.computeViaStreamingFallback(
                for: target,
                isCancelled: token.isCancelledClosure,
                onProgress: { completedBytes, totalBytes in
                    let progressText =
                        totalBytes > 0
                        ? "\(FileSizeFormatter.formatCompact(completedBytes)) / \(FileSizeFormatter.formatCompact(totalBytes))"
                        : FileSizeFormatter.formatCompact(completedBytes)
                    let snapshot = ToolOperationProgress.determinate(
                        completed: completedBytes,
                        total: totalBytes,
                        message: progressText
                    )
                    throttler.emit(snapshot) { progress in
                        guard let self, !token.isCancelled, self.hashGeneration == generation else { return }
                        self.operationBar.update(progress: progress)
                    }
                }
            )
            guard let self, !token.isCancelled, !Task.isCancelled, self.hashGeneration == generation else { return }
            self.hashTask = nil
            self.hashCancelToken = nil
            self.operationBar.stop(hide: true)
            self.handleRemoteResolution(resolution)
        }
    }

    private func handleRemoteResolution(_ resolution: RemoteChecksumService.RemoteChecksumResolution) {
        let theme = AppState.shared.resolvedTheme
        switch resolution {
        case .resolved(let remoteRes):
            remoteResult = remoteRes
            result = remoteRes.asFileHashResult
            let orderedAlgos: [ChecksumAlgorithm] = [.md5, .sha1, .sha256, .sha384, .sha512, .crc32]
            let unavailableText = GotooL10n.text("fileTools.hash.remote.unavailableOnServer", defaultValue: "Unavailable on server")
            for (i, pair) in valueFields.enumerated() {
                if let algo = orderedAlgos[safe: i], let digest = remoteRes.digest(for: algo) {
                    pair.1.stringValue = digest
                } else {
                    pair.1.stringValue = unavailableText
                }
            }
            let sizePart = remoteRes.byteCount.map { "\(FileSizeFormatter.formatCompact($0)) · " } ?? ""
            let summary = String(
                format: GotooL10n.text("fileTools.hash.remote.resolvedSummaryFormat", defaultValue: "%@%@ · %lld/6 algorithms"),
                sizePart,
                remoteRes.source.badgeText,
                Int64(remoteRes.digests.count)
            )
            statusLabel.textColor = theme.inkTertiary
            statusLabel.setAccessibleStatus(
                summary,
                priority: .medium,
                channel: .fileTools,
                service: announcementService,
                element: window
            )
            streamFallbackBtn.isHidden = remoteRes.isComplete
            streamFallbackBtn.toolTip = remoteRes.unavailableReason
            evaluateComparison(announce: !compareField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        case .serverUnsupported(let reason):
            remoteResult = nil
            result = nil
            let unavailableText = GotooL10n.text("fileTools.hash.remote.unavailableOnServer", defaultValue: "Unavailable on server")
            for pair in valueFields {
                pair.1.stringValue = unavailableText
            }
            statusLabel.textColor = theme.inkSecondary
            statusLabel.setAccessibleStatus(
                reason,
                priority: .medium,
                channel: .fileTools,
                service: announcementService,
                element: window
            )
            streamFallbackBtn.isHidden = false
            streamFallbackBtn.toolTip = reason

        case .cancelled:
            statusLabel.textColor = theme.inkTertiary
            statusLabel.setAccessibleStatus(
                GotooL10n.text("fileTools.hash.batch.status.cancelled", defaultValue: "Hash calculation cancelled"),
                priority: .medium,
                channel: .fileTools,
                service: announcementService,
                element: window
            )
            streamFallbackBtn.isHidden = !singleTarget.isRemote

        case .failed(let err):
            statusLabel.textColor = theme.danger
            statusLabel.setAccessibleStatus(
                String(
                    format: GotooL10n.text("fileTools.hash.remote.failedFormat", defaultValue: "Hash calculation failed: %@"),
                    err.message
                ),
                priority: .high,
                channel: .fileTools,
                service: announcementService,
                element: window
            )
            streamFallbackBtn.isHidden = !singleTarget.isRemote
        }
        rebuildKeyViewLoop()
    }

    private func computeAsync() {
        stopActiveHashTask()
        let url = fileURL
        let generation = hashGeneration
        let token = ToolOperationCancelToken()
        let throttler = ToolOperationProgressThrottler(minInterval: 0.05)
        hashCancelToken = token
        operationBar.startDeterminate(
            status: GotooL10n.text("fileTools.hash.computing", defaultValue: "Computing hashes…"),
            fraction: 0.0
        )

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
                GotooL10n.format("fileTools.hash.completedSummaryFormat", defaultValue: "Size: %@ · 6 algorithms completed", sz),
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
                GotooL10n.format("fileTools.hash.failedFormat", defaultValue: "Calculation failed: %@", err.message),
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
        let matchedName: String?
        if let remote = remoteResult {
            matchedName = remote.matchingAlgorithm(for: needle)?.displayName
        } else if let r = result {
            matchedName = r.matchingAlgorithm(for: needle)
        } else {
            matchBadge.configure(text: "", tint: theme.inkSecondary)
            if announce {
                announcementService.cancelPending(for: .fileTools)
            }
            return
        }
        guard !needle.isEmpty else {
            matchBadge.configure(text: "", tint: theme.inkSecondary)
            if announce {
                announcementService.cancelPending(for: .fileTools)
            }
            return
        }
        if let matched = matchedName {
            matchBadge.configure(
                text: GotooL10n.format("fileTools.hash.matchBadgeFormat", defaultValue: "✓ Matches %@", matched),
                tint: theme.success
            )
            matchBadge.frame.size.width = max(72, ceil(matchBadge.intrinsicContentSize.width) + 4)
            if announce {
                announcementService.announce(
                    GotooL10n.format("fileTools.hash.a11y.matchedFormat", defaultValue: "Checksum matches %@", matched),
                    priority: .medium,
                    channel: .fileTools,
                    element: window
                )
            }
        } else {
            matchBadge.configure(
                text: GotooL10n.text("fileTools.hash.mismatchBadge", defaultValue: "✕ Mismatch"),
                tint: theme.danger
            )
            matchBadge.frame.size.width = max(72, ceil(matchBadge.intrinsicContentSize.width) + 4)
            if announce {
                announcementService.announce(
                    GotooL10n.text("fileTools.hash.a11y.mismatch", defaultValue: "Checksum mismatch"),
                    priority: .high,
                    channel: .fileTools,
                    element: window
                )
            }
        }
    }

    // MARK: - Batch Hashing & Manifest Verification

    private func startBatchHashingAsync() {
        stopActiveHashTask()
        let inputs = sourceURLs
        let remoteTargets = sourceTargets.filter(\.isRemote)
        let activeAlgorithm = selectedAlgorithm
        let generation = hashGeneration
        let token = ToolOperationCancelToken()
        let throttler = ToolOperationProgressThrottler(minInterval: 0.05)
        hashCancelToken = token
        batchRemoteTargetByRowID = [:]
        batchRemoteDigestsByRowID = [:]
        attemptedRemoteAlgorithmsByRowID = [:]

        statusLabel.textColor = AppState.shared.resolvedTheme.inkTertiary
        statusLabel.stringValue = GotooL10n.text("fileTools.hash.batch.status.scanning", defaultValue: "Scanning files…")
        operationBar.startIndeterminate(
            status: GotooL10n.text("fileTools.hash.batch.status.scanning", defaultValue: "Scanning files…")
        )

        hashTask = Task { @MainActor [weak self] in
            let enumeration: BatchHashEnumerationResult
            if !inputs.isEmpty {
                enumeration = await BlockingIOExecutor.run(qos: .userInitiated) {
                    FileService.enumerateHashableFiles(from: inputs, isCancelled: token.isCancelledClosure)
                }
            } else {
                enumeration = BatchHashEnumerationResult(
                    rootURL: self?.batchRootURL ?? FileManager.default.homeDirectoryForCurrentUser,
                    targets: [],
                    errors: [],
                    wasCancelled: false
                )
            }
            guard let self, !token.isCancelled, !Task.isCancelled, self.hashGeneration == generation else { return }

            if !inputs.isEmpty {
                self.batchRootURL = enumeration.rootURL
            }
            var initialRows: [BatchHashRow] = enumeration.targets.enumerated().map { idx, target in
                BatchHashRow(
                    id: "target-\(idx)-\(target.relativePath)",
                    url: target.url,
                    relativePath: target.relativePath,
                    byteCount: target.byteCount,
                    state: .pending
                )
            }
            let remoteRowStartIndex = initialRows.count
            var remoteTargetMap: [String: HashTarget] = [:]
            remoteTargetMap.reserveCapacity(remoteTargets.count)
            for (remoteIdx, remoteTarget) in remoteTargets.enumerated() {
                let rowID = "remote-\(remoteIdx)-\(remoteTarget.id)"
                remoteTargetMap[rowID] = remoteTarget
                initialRows.append(
                    BatchHashRow(
                        id: rowID,
                        url: remoteTarget.url,
                        relativePath: remoteTarget.displayName,
                        byteCount: remoteTarget.byteCount,
                        state: .pending
                    )
                )
            }
            self.batchRemoteTargetByRowID = remoteTargetMap
            for (errIdx, enumErr) in enumeration.errors.enumerated() {
                initialRows.append(
                    BatchHashRow(
                        id: "enum-error-\(errIdx)-\(enumErr.relativePath)",
                        url: enumErr.url,
                        relativePath: enumErr.relativePath,
                        byteCount: nil,
                        state: .error(enumErr.error.message)
                    )
                )
            }
            self.batchRows = initialRows
            self.rebuildDisplayedBatchRowsAndReload()

            guard !enumeration.targets.isEmpty || !remoteTargets.isEmpty else {
                self.hashTask = nil
                self.hashCancelToken = nil
                self.operationBar.stop(hide: true)
                self.updateBatchSummaryStatus(announce: true)
                return
            }

            if !enumeration.targets.isEmpty {
                let targets = enumeration.targets
                let itemCoalescer = BatchItemUpdateCoalescer(minInterval: 0.05)
                self.activeBatchItemCoalescer = itemCoalescer
                self.operationBar.startDeterminate(
                    status: GotooL10n.text("fileTools.hash.batch.status.hashing", defaultValue: "Calculating batch hashes…"),
                    fraction: 0.0
                )

                let progressHandler: @MainActor @Sendable (ToolOperationProgress) -> Void = { [weak self] snap in
                    guard let self, !token.isCancelled, self.hashGeneration == generation else { return }
                    self.operationBar.update(progress: snap)
                }
                let batchFlushHandler: @MainActor @Sendable ([BatchItemUpdateCoalescer.Entry]) -> Void = { [weak self] batch in
                    guard let self, !token.isCancelled, self.hashGeneration == generation else { return }
                    for entry in batch {
                        self.applyBatchItemResult(entry.item, atRowIndex: entry.rowIndex)
                    }
                    self.rebuildDisplayedBatchRowsAndReload()
                }
                let results = await FileService.computeBatchHashesAsync(
                    for: targets,
                    algorithms: Set(ChecksumAlgorithm.allCases),
                    isCancelled: token.isCancelledClosure,
                    onProgress: { progress in
                        let message = String(
                            format: GotooL10n.text(
                                "fileTools.hash.batch.progressFormat",
                                defaultValue: "%lld / %lld · %@"
                            ),
                            Int64(progress.completedFiles),
                            Int64(progress.totalFiles),
                            progress.currentRelativePath
                        )
                        let completedUnit = progress.totalBytes > 0 ? progress.completedBytes : Int64(progress.completedFiles)
                        let totalUnit = progress.totalBytes > 0 ? progress.totalBytes : Int64(progress.totalFiles)
                        let snapshot = ToolOperationProgress.determinate(
                            completed: completedUnit,
                            total: totalUnit,
                            message: message
                        )
                        throttler.emit(snapshot, handler: progressHandler)
                    },
                    onItemCompleted: { idx, item in
                        itemCoalescer.enqueue(rowIndex: idx, item: item, flushHandler: batchFlushHandler)
                    }
                )

                guard !token.isCancelled, !Task.isCancelled, self.hashGeneration == generation else { return }
                itemCoalescer.cancelAndClear()
                if self.activeBatchItemCoalescer === itemCoalescer {
                    self.activeBatchItemCoalescer = nil
                }
                for (idx, item) in results.enumerated() {
                    self.applyBatchItemResult(item, atRowIndex: idx)
                }
            }

            if !remoteTargets.isEmpty {
                let totalRemote = remoteTargets.count
                self.operationBar.startDeterminate(
                    status: GotooL10n.text("fileTools.hash.batch.status.hashing", defaultValue: "Calculating batch hashes…"),
                    fraction: 0.0
                )

                let completedRemoteIndices = OSAllocatedUnfairLock<Set<Int>>(initialState: Set<Int>())
                let updateRemoteProgress: @MainActor (Int, String) -> Void = { idx, displayName in
                    let completedRemote = completedRemoteIndices.withLock { indices -> Int in
                        indices.insert(idx)
                        return indices.count
                    }
                    let message = String(
                        format: GotooL10n.text(
                            "fileTools.hash.batch.progressFormat",
                            defaultValue: "%lld / %lld · %@"
                        ),
                        Int64(completedRemote),
                        Int64(totalRemote),
                        displayName
                    )
                    self.operationBar.update(
                        progress: ToolOperationProgress.determinate(
                            completed: Int64(completedRemote),
                            total: Int64(totalRemote),
                            message: message
                        )
                    )
                }

                struct FTPBatchServerGroupKey: Hashable, Sendable {
                    let capabilityKey: RemoteChecksumService.FTPServerCapabilityKey
                    let password: String?
                }

                struct FTPBatchEntry: Sendable {
                    let remoteIndex: Int
                    let item: RemoteChecksumService.FTPBatchChecksumItem
                    let displayName: String
                }

                struct FTPBatchServerGroup {
                    let config: ServerConnectionConfig
                    let password: String?
                    let tailscaleRoute: TailscaleDialRoute?
                    var entries: [FTPBatchEntry]
                }

                var sftpEntries: [(remoteIndex: Int, rowIndex: Int, target: HashTarget)] = []
                var ftpGroupOrder: [FTPBatchServerGroupKey] = []
                var ftpGroups: [FTPBatchServerGroupKey: FTPBatchServerGroup] = [:]
                var individualRemoteTargets: [(remoteIndex: Int, target: HashTarget)] = []

                for (idx, target) in remoteTargets.enumerated() {
                    switch target.location {
                    case .sftp:
                        sftpEntries.append((remoteIndex: idx, rowIndex: remoteRowStartIndex + idx, target: target))
                    case .ftp(let config, let remotePath, let password, let tailscaleRoute):
                        let groupKey = FTPBatchServerGroupKey(
                            capabilityKey: RemoteChecksumService.FTPServerCapabilityKey(
                                config: config,
                                tailscaleRoute: tailscaleRoute
                            ),
                            password: password
                        )
                        let item = RemoteChecksumService.FTPBatchChecksumItem(
                            remotePath: remotePath,
                            displayName: target.displayName,
                            byteCount: target.byteCount
                        )
                        let entry = FTPBatchEntry(remoteIndex: idx, item: item, displayName: target.displayName)
                        if ftpGroups[groupKey] == nil {
                            ftpGroupOrder.append(groupKey)
                            ftpGroups[groupKey] = FTPBatchServerGroup(
                                config: config,
                                password: password,
                                tailscaleRoute: tailscaleRoute,
                                entries: [entry]
                            )
                        } else {
                            ftpGroups[groupKey]?.entries.append(entry)
                        }
                    default:
                        individualRemoteTargets.append((remoteIndex: idx, target: target))
                    }
                }

                if !sftpEntries.isEmpty {
                    _ = await self.resolveSFTPBatchEntries(
                        sftpEntries.map { (rowIndex: $0.rowIndex, target: $0.target) },
                        algorithms: [activeAlgorithm],
                        completedBefore: 0,
                        totalRemote: totalRemote,
                        preserveExistingOnFailure: false,
                        generation: generation,
                        token: token
                    )
                    guard !token.isCancelled, !Task.isCancelled, self.hashGeneration == generation else { return }
                    let sftpRemoteIndices = sftpEntries.map(\.remoteIndex)
                    completedRemoteIndices.withLock { indices in
                        for remoteIndex in sftpRemoteIndices {
                            indices.insert(remoteIndex)
                        }
                    }
                }

                for groupKey in ftpGroupOrder {
                    if token.isCancelled || Task.isCancelled || self.hashGeneration != generation {
                        break
                    }
                    guard let group = ftpGroups[groupKey] else { continue }
                    let entries = group.entries
                    let finalResolutions = await RemoteChecksumService.resolveFTPChecksumsBatch(
                        config: group.config,
                        items: entries.map(\.item),
                        password: group.password,
                        tailscaleRoute: group.tailscaleRoute,
                        algorithms: [activeAlgorithm],
                        isCancelled: token.isCancelledClosure,
                        onChunkCompleted: { [weak self] chunkUpdates in
                            await MainActor.run {
                                guard let self, !token.isCancelled, !Task.isCancelled, self.hashGeneration == generation else {
                                    return
                                }
                                var lastDisplayName: String?
                                var completedRemote = 0
                                for update in chunkUpdates {
                                    guard entries.indices.contains(update.index) else { continue }
                                    let entry = entries[update.index]
                                    let rowIndex = remoteRowStartIndex + entry.remoteIndex
                                    self.applyRemoteBatchResolution(update.resolution, atRowIndex: rowIndex)
                                    completedRemote = completedRemoteIndices.withLock { indices -> Int in
                                        indices.insert(entry.remoteIndex)
                                        return indices.count
                                    }
                                    lastDisplayName = entry.displayName
                                }
                                if let lastDisplayName {
                                    let message = String(
                                        format: GotooL10n.text(
                                            "fileTools.hash.batch.progressFormat",
                                            defaultValue: "%lld / %lld · %@"
                                        ),
                                        Int64(completedRemote),
                                        Int64(totalRemote),
                                        lastDisplayName
                                    )
                                    self.operationBar.update(
                                        progress: ToolOperationProgress.determinate(
                                            completed: Int64(completedRemote),
                                            total: Int64(totalRemote),
                                            message: message
                                        )
                                    )
                                }
                                self.rebuildDisplayedBatchRowsAndReload()
                            }
                        }
                    )
                    if token.isCancelled || Task.isCancelled || self.hashGeneration != generation {
                        break
                    }
                    for (localIdx, resolution) in finalResolutions.enumerated() {
                        guard entries.indices.contains(localIdx) else { continue }
                        let entry = entries[localIdx]
                        let rowIndex = remoteRowStartIndex + entry.remoteIndex
                        self.applyRemoteBatchResolution(resolution, atRowIndex: rowIndex)
                        updateRemoteProgress(entry.remoteIndex, entry.displayName)
                    }
                    self.rebuildDisplayedBatchRowsAndReload()
                }

                if !individualRemoteTargets.isEmpty,
                    !token.isCancelled,
                    !Task.isCancelled,
                    self.hashGeneration == generation
                {
                    let maxConcurrent = min(4, individualRemoteTargets.count)
                    await withTaskGroup(of: (Int, RemoteChecksumService.RemoteChecksumResolution).self) { group in
                        var nextIndex = 0
                        while nextIndex < maxConcurrent {
                            let entry = individualRemoteTargets[nextIndex]
                            nextIndex += 1
                            group.addTask {
                                let res = await RemoteChecksumService.resolveChecksums(
                                    for: entry.target,
                                    algorithms: [activeAlgorithm],
                                    isCancelled: token.isCancelledClosure
                                )
                                return (entry.remoteIndex, res)
                            }
                        }

                        for await (idx, resolution) in group {
                            if token.isCancelled || Task.isCancelled || self.hashGeneration != generation {
                                group.cancelAll()
                                break
                            }
                            let rowIndex = remoteRowStartIndex + idx
                            self.applyRemoteBatchResolution(resolution, atRowIndex: rowIndex)
                            updateRemoteProgress(idx, remoteTargets[idx].displayName)
                            self.rebuildDisplayedBatchRowsAndReload()

                            if nextIndex < individualRemoteTargets.count {
                                let nextEntry = individualRemoteTargets[nextIndex]
                                nextIndex += 1
                                group.addTask {
                                    let res = await RemoteChecksumService.resolveChecksums(
                                        for: nextEntry.target,
                                        algorithms: [activeAlgorithm],
                                        isCancelled: token.isCancelledClosure
                                    )
                                    return (nextEntry.remoteIndex, res)
                                }
                            }
                        }
                    }
                }
            }

            guard !token.isCancelled, !Task.isCancelled, self.hashGeneration == generation else { return }
            self.hashTask = nil
            self.hashCancelToken = nil
            self.operationBar.stop(hide: true)
            self.rebuildDisplayedBatchRowsAndReload()
            self.updateSelectedRowDetail(relayout: true)
            self.updateBatchSummaryStatus(announce: true)
            if self.selectedAlgorithm != activeAlgorithm {
                self.fetchMissingRemoteDigestsIfNeeded(for: self.selectedAlgorithm)
            }
        }
    }

    private func fetchMissingRemoteDigestsIfNeeded(for algorithm: ChecksumAlgorithm) {
        guard hashTask == nil else { return }
        var missingSFTPEntries: [(rowIndex: Int, target: HashTarget)] = []
        for (rowIndex, row) in batchRows.enumerated() {
            guard let target = batchRemoteTargetByRowID[row.id],
                case .sftp = target.location,
                row.hashResult != nil,
                batchRemoteDigestsByRowID[row.id]?[algorithm] == nil,
                !(attemptedRemoteAlgorithmsByRowID[row.id]?.contains(algorithm) ?? false)
            else {
                continue
            }
            missingSFTPEntries.append((rowIndex: rowIndex, target: target))
        }
        guard !missingSFTPEntries.isEmpty else { return }

        stopActiveHashTask()
        let generation = hashGeneration
        let token = ToolOperationCancelToken()
        hashCancelToken = token

        operationBar.startDeterminate(
            status: GotooL10n.text("fileTools.hash.batch.status.hashing", defaultValue: "Calculating batch hashes…"),
            fraction: 0.0
        )

        hashTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.resolveSFTPBatchEntries(
                missingSFTPEntries,
                algorithms: [algorithm],
                completedBefore: 0,
                totalRemote: missingSFTPEntries.count,
                preserveExistingOnFailure: true,
                generation: generation,
                token: token
            )
            guard !token.isCancelled, !Task.isCancelled, self.hashGeneration == generation else { return }
            self.hashTask = nil
            self.hashCancelToken = nil
            self.operationBar.stop(hide: true)
            self.rebuildDisplayedBatchRowsAndReload()
            self.updateSelectedRowDetail(relayout: true)
            self.updateBatchSummaryStatus(announce: true)
            if self.selectedAlgorithm != algorithm {
                self.fetchMissingRemoteDigestsIfNeeded(for: self.selectedAlgorithm)
            }
        }
    }

    private func resolveSFTPBatchEntries(
        _ entries: [(rowIndex: Int, target: HashTarget)],
        algorithms: [ChecksumAlgorithm],
        completedBefore: Int,
        totalRemote: Int,
        preserveExistingOnFailure: Bool,
        generation: UInt64,
        token: ToolOperationCancelToken
    ) async -> Int {
        var completedRemote = completedBefore
        let customBatchResolver = sftpBatchChecksumResolverForTesting

        if let customBatchResolver {
            let chunkSize = RemoteChecksumService.defaultSFTPBatchMaxPaths
            var start = 0
            while start < entries.count {
                if token.isCancelled || Task.isCancelled || hashGeneration != generation {
                    break
                }
                let end = min(start + chunkSize, entries.count)
                let chunk = Array(entries[start..<end])
                start = end

                let chunkResolutions = await customBatchResolver(chunk.map(\.target), algorithms)
                if token.isCancelled || Task.isCancelled || hashGeneration != generation {
                    break
                }
                var lastName = chunk.last?.target.displayName ?? ""
                for (offset, entry) in chunk.enumerated() {
                    let resolution = chunkResolutions[safe: offset] ?? .cancelled
                    applyRemoteBatchResolution(
                        resolution,
                        atRowIndex: entry.rowIndex,
                        attemptedAlgorithms: algorithms,
                        preserveExistingOnFailure: preserveExistingOnFailure
                    )
                    completedRemote += 1
                    lastName = entry.target.displayName
                }
                let message = String(
                    format: GotooL10n.text(
                        "fileTools.hash.batch.progressFormat",
                        defaultValue: "%lld / %lld · %@"
                    ),
                    Int64(completedRemote),
                    Int64(totalRemote),
                    lastName
                )
                operationBar.update(
                    progress: ToolOperationProgress.determinate(
                        completed: Int64(completedRemote),
                        total: Int64(totalRemote),
                        message: message
                    )
                )
                rebuildDisplayedBatchRowsAndReload()
            }
            return completedRemote
        }

        let completedCounter = OSAllocatedUnfairLock(initialState: completedRemote)
        let rowIndices = entries.map(\.rowIndex)
        let displayNames = entries.map(\.target.displayName)
        _ = await RemoteChecksumService.resolveSFTPChecksumsBatch(
            targets: entries.map(\.target),
            algorithms: algorithms,
            isCancelled: token.isCancelledClosure,
            onChunkCompleted: { [weak self] chunkPairs in
                await MainActor.run {
                    guard let self, !token.isCancelled, !Task.isCancelled, self.hashGeneration == generation else { return }
                    var lastName = ""
                    for pair in chunkPairs {
                        guard let rowIndex = rowIndices[safe: pair.index] else { continue }
                        self.applyRemoteBatchResolution(
                            pair.resolution,
                            atRowIndex: rowIndex,
                            attemptedAlgorithms: algorithms,
                            preserveExistingOnFailure: preserveExistingOnFailure
                        )
                        if let name = displayNames[safe: pair.index] {
                            lastName = name
                        }
                    }
                    let updatedCompleted = completedCounter.withLock { value -> Int in
                        value += chunkPairs.count
                        return value
                    }
                    let message = String(
                        format: GotooL10n.text(
                            "fileTools.hash.batch.progressFormat",
                            defaultValue: "%lld / %lld · %@"
                        ),
                        Int64(updatedCompleted),
                        Int64(totalRemote),
                        lastName
                    )
                    self.operationBar.update(
                        progress: ToolOperationProgress.determinate(
                            completed: Int64(updatedCompleted),
                            total: Int64(totalRemote),
                            message: message
                        )
                    )
                    self.rebuildDisplayedBatchRowsAndReload()
                }
            }
        )
        return completedCounter.withLock { $0 }
    }

    private func applyRemoteBatchResolution(
        _ resolution: RemoteChecksumService.RemoteChecksumResolution,
        atRowIndex rowIndex: Int,
        attemptedAlgorithms: [ChecksumAlgorithm] = [],
        preserveExistingOnFailure: Bool = false
    ) {
        guard batchRows.indices.contains(rowIndex) else { return }
        let rowID = batchRows[rowIndex].id
        if case .cancelled = resolution {
            return
        }
        if !attemptedAlgorithms.isEmpty {
            attemptedRemoteAlgorithmsByRowID[rowID, default: []].formUnion(attemptedAlgorithms)
        }
        switch resolution {
        case .resolved(let remoteRes):
            var mergedDigests = batchRemoteDigestsByRowID[rowID] ?? [:]
            for (algo, digest) in remoteRes.digests {
                mergedDigests[algo] = digest
            }
            batchRemoteDigestsByRowID[rowID] = mergedDigests
            let mergedResult = RemoteChecksumService.RemoteChecksumResult(
                fileName: remoteRes.fileName,
                byteCount: remoteRes.byteCount ?? batchRows[rowIndex].byteCount,
                digests: mergedDigests,
                source: remoteRes.source,
                unavailableReason: remoteRes.unavailableReason
            )
            batchRows[rowIndex].hashResult = mergedResult.asFileHashResult
            batchRows[rowIndex].byteCount = mergedResult.byteCount ?? batchRows[rowIndex].byteCount
            batchRows[rowIndex].state = .computed
        case .serverUnsupported(let reason):
            if preserveExistingOnFailure, batchRows[rowIndex].hashResult != nil {
                return
            }
            batchRows[rowIndex].state = .error(reason)
        case .failed(let err):
            if preserveExistingOnFailure, batchRows[rowIndex].hashResult != nil {
                return
            }
            batchRows[rowIndex].state = .error(err.message)
        case .cancelled:
            break
        }
    }

    private enum ManifestPreparationResult: Sendable {
        case cancelled
        case readFailure(String)
        case empty(primaryAlgorithm: ChecksumAlgorithm?)
        case ready(
            primaryAlgorithm: ChecksumAlgorithm?,
            rows: [BatchHashRow],
            targets: [BatchHashTarget],
            rowIndexByTargetIndex: [Int]
        )
    }

    private nonisolated static func prepareManifestImport(
        from manifestURL: URL,
        rootURL: URL,
        defaultAlgorithm: ChecksumAlgorithm,
        isCancelled: @Sendable () -> Bool
    ) -> ManifestPreparationResult {
        if isCancelled() { return .cancelled }

        let data: Data
        do {
            data = try Data(contentsOf: manifestURL)
        } catch {
            return .readFailure(FileOpError.from(error).message)
        }

        if isCancelled() { return .cancelled }

        let contents = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        let parsed = ChecksumManifestService.parse(
            contents: contents,
            fileName: manifestURL.lastPathComponent,
            defaultAlgorithm: defaultAlgorithm
        )

        if isCancelled() { return .cancelled }

        guard !parsed.entries.isEmpty else {
            return .empty(primaryAlgorithm: parsed.primaryAlgorithm)
        }

        let canonicalRootURL = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let fm = FileManager.default
        var rows: [BatchHashRow] = []
        rows.reserveCapacity(parsed.entries.count)
        var targets: [BatchHashTarget] = []
        var rowIndexByTargetIndex: [Int] = []

        for (idx, entry) in parsed.entries.enumerated() {
            if isCancelled() { return .cancelled }

            let rowID = "manifest-\(idx)-\(entry.lineNumber)-\(entry.relativePath)"
            if let pathError = entry.pathError {
                rows.append(
                    BatchHashRow(
                        id: rowID,
                        url: nil,
                        relativePath: entry.relativePath,
                        byteCount: nil,
                        expectedDigest: entry.expectedDigest,
                        expectedAlgorithm: entry.algorithm,
                        state: .error(pathError.localizedReason)
                    )
                )
                continue
            }

            switch ChecksumManifestService.resolveEntryURL(
                relativePath: entry.relativePath,
                canonicalRootURL: canonicalRootURL
            ) {
            case .failure(let pathError):
                rows.append(
                    BatchHashRow(
                        id: rowID,
                        url: nil,
                        relativePath: entry.relativePath,
                        byteCount: nil,
                        expectedDigest: entry.expectedDigest,
                        expectedAlgorithm: entry.algorithm,
                        state: .error(pathError.localizedReason)
                    )
                )
            case .success(let resolvedURL):
                var isDir: ObjCBool = false
                if !fm.fileExists(atPath: resolvedURL.path, isDirectory: &isDir) {
                    rows.append(
                        BatchHashRow(
                            id: rowID,
                            url: resolvedURL,
                            relativePath: entry.relativePath,
                            byteCount: nil,
                            expectedDigest: entry.expectedDigest,
                            expectedAlgorithm: entry.algorithm,
                            state: .missing
                        )
                    )
                    continue
                }
                if isDir.boolValue {
                    rows.append(
                        BatchHashRow(
                            id: rowID,
                            url: resolvedURL,
                            relativePath: entry.relativePath,
                            byteCount: nil,
                            expectedDigest: entry.expectedDigest,
                            expectedAlgorithm: entry.algorithm,
                            state: .error(
                                GotooL10n.text(
                                    "fileTools.hash.error.targetIsDirectory",
                                    defaultValue: "Manifest target is a directory"
                                )
                            )
                        )
                    )
                    continue
                }
                let values = try? resolvedURL.resourceValues(forKeys: [.fileSizeKey, .ubiquitousItemDownloadingStatusKey])
                if values?.ubiquitousItemDownloadingStatus == .notDownloaded {
                    rows.append(
                        BatchHashRow(
                            id: rowID,
                            url: resolvedURL,
                            relativePath: entry.relativePath,
                            byteCount: nil,
                            expectedDigest: entry.expectedDigest,
                            expectedAlgorithm: entry.algorithm,
                            state: .error(
                                GotooL10n.text(
                                    "fileTools.hash.error.cloudPlaceholder",
                                    defaultValue: "Skipped cloud-only placeholder (not downloaded locally)"
                                )
                            )
                        )
                    )
                    continue
                }

                let size = max(0, Int64(values?.fileSize ?? 0))
                let rowIndex = rows.count
                rows.append(
                    BatchHashRow(
                        id: rowID,
                        url: resolvedURL,
                        relativePath: entry.relativePath,
                        byteCount: size,
                        expectedDigest: entry.expectedDigest,
                        expectedAlgorithm: entry.algorithm,
                        state: .pending
                    )
                )
                rowIndexByTargetIndex.append(rowIndex)
                targets.append(
                    BatchHashTarget(
                        url: resolvedURL,
                        relativePath: entry.relativePath,
                        rootURL: rootURL,
                        byteCount: size
                    )
                )
            }
        }

        if isCancelled() { return .cancelled }

        return .ready(
            primaryAlgorithm: parsed.primaryAlgorithm,
            rows: rows,
            targets: targets,
            rowIndexByTargetIndex: rowIndexByTargetIndex
        )
    }

    public func importManifest(from manifestURL: URL) {
        stopActiveHashTask()
        let generation = hashGeneration
        let defaultAlgorithm = selectedAlgorithm
        let manifestRootURL = manifestURL.deletingLastPathComponent()
        let token = ToolOperationCancelToken()
        let throttler = ToolOperationProgressThrottler(minInterval: 0.05)
        let itemCoalescer = BatchItemUpdateCoalescer(minInterval: 0.05)
        hashCancelToken = token
        activeBatchItemCoalescer = itemCoalescer

        let verifyingStatus = GotooL10n.text("fileTools.hash.batch.status.verifying", defaultValue: "Verifying manifest…")
        statusLabel.textColor = AppState.shared.resolvedTheme.inkTertiary
        statusLabel.stringValue = verifyingStatus
        operationBar.startIndeterminate(status: verifyingStatus)

        hashTask = Task { @MainActor [weak self] in
            let preparation = await BlockingIOExecutor.run(qos: .userInitiated) {
                Self.prepareManifestImport(
                    from: manifestURL,
                    rootURL: manifestRootURL,
                    defaultAlgorithm: defaultAlgorithm,
                    isCancelled: token.isCancelledClosure
                )
            }
            guard let self, !token.isCancelled, !Task.isCancelled, self.hashGeneration == generation else { return }

            let targets: [BatchHashTarget]
            let rowIndexByTargetIndex: [Int]

            switch preparation {
            case .cancelled:
                itemCoalescer.cancelAndClear()
                if self.activeBatchItemCoalescer === itemCoalescer {
                    self.activeBatchItemCoalescer = nil
                }
                self.hashTask = nil
                self.hashCancelToken = nil
                self.operationBar.stop(hide: true)
                return

            case .readFailure(let reason):
                itemCoalescer.cancelAndClear()
                if self.activeBatchItemCoalescer === itemCoalescer {
                    self.activeBatchItemCoalescer = nil
                }
                self.hashTask = nil
                self.hashCancelToken = nil
                self.operationBar.stop(hide: true)
                self.statusLabel.textColor = AppState.shared.resolvedTheme.danger
                self.statusLabel.setAccessibleStatus(
                    String(
                        format: GotooL10n.text("fileTools.hash.batch.status.manifestReadError", defaultValue: "Failed to read manifest: %@"),
                        reason
                    ),
                    priority: .high,
                    channel: .fileTools,
                    service: self.announcementService,
                    element: self.window
                )
                return

            case .empty(let primaryAlgorithm):
                itemCoalescer.cancelAndClear()
                if self.activeBatchItemCoalescer === itemCoalescer {
                    self.activeBatchItemCoalescer = nil
                }
                self.activeManifestURL = manifestURL
                self.batchRootURL = manifestRootURL
                self.fileNameLabel.stringValue = self.batchHeaderTitle()
                if let primary = primaryAlgorithm {
                    self.setAlgorithm(primary)
                }
                self.batchRows = []
                self.rebuildDisplayedBatchRowsAndReload()
                self.updateSelectedRowDetail(relayout: true)
                self.hashTask = nil
                self.hashCancelToken = nil
                self.operationBar.stop(hide: true)
                self.statusLabel.textColor = AppState.shared.resolvedTheme.inkTertiary
                self.statusLabel.setAccessibleStatus(
                    GotooL10n.text("fileTools.hash.batch.status.emptyManifest", defaultValue: "No checksum entries found in manifest."),
                    priority: .medium,
                    channel: .fileTools,
                    service: self.announcementService,
                    element: self.window
                )
                return

            case .ready(let primaryAlgorithm, let rows, let preparedTargets, let preparedRowIndices):
                self.activeManifestURL = manifestURL
                self.batchRootURL = manifestRootURL
                self.fileNameLabel.stringValue = self.batchHeaderTitle()
                if let primary = primaryAlgorithm {
                    self.setAlgorithm(primary)
                }
                self.batchRows = rows
                self.rebuildDisplayedBatchRowsAndReload()

                guard !preparedTargets.isEmpty else {
                    itemCoalescer.cancelAndClear()
                    if self.activeBatchItemCoalescer === itemCoalescer {
                        self.activeBatchItemCoalescer = nil
                    }
                    self.hashTask = nil
                    self.hashCancelToken = nil
                    self.operationBar.stop(hide: true)
                    self.updateBatchSummaryStatus(announce: true)
                    return
                }
                targets = preparedTargets
                rowIndexByTargetIndex = preparedRowIndices
            }

            self.operationBar.startDeterminate(
                status: verifyingStatus,
                fraction: 0.0
            )

            let progressHandler: @MainActor @Sendable (ToolOperationProgress) -> Void = { [weak self] snap in
                guard let self, !token.isCancelled, self.hashGeneration == generation else { return }
                self.operationBar.update(progress: snap)
            }
            let batchFlushHandler: @MainActor @Sendable ([BatchItemUpdateCoalescer.Entry]) -> Void = { [weak self] batch in
                guard let self, !token.isCancelled, self.hashGeneration == generation else { return }
                for entry in batch {
                    self.applyBatchItemResult(entry.item, atRowIndex: entry.rowIndex)
                }
                self.rebuildDisplayedBatchRowsAndReload()
            }

            var requiredAlgorithms: Set<ChecksumAlgorithm> = []
            for rowIndex in rowIndexByTargetIndex {
                if let expectedAlgorithm = self.batchRows[safe: rowIndex]?.expectedAlgorithm {
                    requiredAlgorithms.insert(expectedAlgorithm)
                } else {
                    requiredAlgorithms.insert(self.selectedAlgorithm)
                }
            }
            if requiredAlgorithms.isEmpty {
                requiredAlgorithms.insert(self.selectedAlgorithm)
            }

            let results = await FileService.computeBatchHashesAsync(
                for: targets,
                algorithms: requiredAlgorithms,
                isCancelled: token.isCancelledClosure,
                onProgress: { progress in
                    let message = String(
                        format: GotooL10n.text(
                            "fileTools.hash.batch.progressFormat",
                            defaultValue: "%lld / %lld · %@"
                        ),
                        Int64(progress.completedFiles),
                        Int64(progress.totalFiles),
                        progress.currentRelativePath
                    )
                    let completedUnit = progress.totalBytes > 0 ? progress.completedBytes : Int64(progress.completedFiles)
                    let totalUnit = progress.totalBytes > 0 ? progress.totalBytes : Int64(progress.totalFiles)
                    let snapshot = ToolOperationProgress.determinate(
                        completed: completedUnit,
                        total: totalUnit,
                        message: message
                    )
                    throttler.emit(snapshot, handler: progressHandler)
                },
                onItemCompleted: { targetIdx, item in
                    guard let rowIndex = rowIndexByTargetIndex[safe: targetIdx] else { return }
                    itemCoalescer.enqueue(rowIndex: rowIndex, item: item, flushHandler: batchFlushHandler)
                }
            )

            guard !token.isCancelled, !Task.isCancelled, self.hashGeneration == generation else { return }
            itemCoalescer.cancelAndClear()
            if self.activeBatchItemCoalescer === itemCoalescer {
                self.activeBatchItemCoalescer = nil
            }
            for (targetIdx, item) in results.enumerated() {
                if let rowIndex = rowIndexByTargetIndex[safe: targetIdx] {
                    self.applyBatchItemResult(item, atRowIndex: rowIndex)
                }
            }
            self.hashTask = nil
            self.hashCancelToken = nil
            self.operationBar.stop(hide: true)
            self.rebuildDisplayedBatchRowsAndReload()
            self.updateSelectedRowDetail(relayout: true)
            self.updateBatchSummaryStatus(announce: true)
            if !requiredAlgorithms.contains(self.selectedAlgorithm) {
                self.backfillMissingLocalDigestsIfNeeded(for: self.selectedAlgorithm)
            }
        }
    }

    private func backfillMissingLocalDigestsIfNeeded(for algorithm: ChecksumAlgorithm) {
        guard hashTask == nil else { return }

        var targets: [BatchHashTarget] = []
        var rowIndexByTargetIndex: [Int] = []
        for (rowIndex, row) in batchRows.enumerated() {
            guard batchRemoteTargetByRowID[row.id] == nil,
                let url = row.url,
                url.isFileURL,
                let existing = row.hashResult,
                algorithm.digest(from: existing).isEmpty
            else {
                continue
            }
            rowIndexByTargetIndex.append(rowIndex)
            targets.append(
                BatchHashTarget(
                    url: url,
                    relativePath: row.relativePath,
                    rootURL: batchRootURL,
                    byteCount: max(0, row.byteCount ?? existing.byteCount)
                )
            )
        }
        guard !targets.isEmpty else { return }

        let targetsSnapshot = targets
        let rowIndices = rowIndexByTargetIndex

        stopActiveHashTask(stopOperationBar: false)
        let generation = hashGeneration
        let token = ToolOperationCancelToken()
        let throttler = ToolOperationProgressThrottler(minInterval: 0.05)
        let itemCoalescer = BatchItemUpdateCoalescer(minInterval: 0.05)
        hashCancelToken = token
        activeBatchItemCoalescer = itemCoalescer

        operationBar.startDeterminate(
            status: GotooL10n.text("fileTools.hash.batch.status.hashing", defaultValue: "Calculating batch hashes…"),
            fraction: 0.0,
            announce: false
        )

        let progressHandler: @MainActor @Sendable (ToolOperationProgress) -> Void = { [weak self] snap in
            guard let self, !token.isCancelled, self.hashGeneration == generation else { return }
            self.operationBar.update(progress: snap)
        }
        let batchFlushHandler: @MainActor @Sendable ([BatchItemUpdateCoalescer.Entry]) -> Void = { [weak self] batch in
            guard let self, !token.isCancelled, self.hashGeneration == generation else { return }
            for entry in batch {
                self.applyBatchItemResult(entry.item, atRowIndex: entry.rowIndex, preserveExistingOnFailure: true)
            }
            self.rebuildDisplayedBatchRowsAndReload()
        }

        hashTask = Task { @MainActor [weak self] in
            let results = await FileService.computeBatchHashesAsync(
                for: targetsSnapshot,
                algorithms: [algorithm],
                isCancelled: token.isCancelledClosure,
                onProgress: { progress in
                    let message = String(
                        format: GotooL10n.text(
                            "fileTools.hash.batch.progressFormat",
                            defaultValue: "%lld / %lld · %@"
                        ),
                        Int64(progress.completedFiles),
                        Int64(progress.totalFiles),
                        progress.currentRelativePath
                    )
                    let completedUnit = progress.totalBytes > 0 ? progress.completedBytes : Int64(progress.completedFiles)
                    let totalUnit = progress.totalBytes > 0 ? progress.totalBytes : Int64(progress.totalFiles)
                    let snapshot = ToolOperationProgress.determinate(
                        completed: completedUnit,
                        total: totalUnit,
                        message: message
                    )
                    throttler.emit(snapshot, handler: progressHandler)
                },
                onItemCompleted: { targetIdx, item in
                    guard let rowIndex = rowIndices[safe: targetIdx] else { return }
                    itemCoalescer.enqueue(rowIndex: rowIndex, item: item, flushHandler: batchFlushHandler)
                }
            )

            guard let self, !token.isCancelled, !Task.isCancelled, self.hashGeneration == generation else { return }
            itemCoalescer.cancelAndClear()
            if self.activeBatchItemCoalescer === itemCoalescer {
                self.activeBatchItemCoalescer = nil
            }
            for (targetIdx, item) in results.enumerated() {
                if let rowIndex = rowIndices[safe: targetIdx] {
                    self.applyBatchItemResult(item, atRowIndex: rowIndex, preserveExistingOnFailure: true)
                }
            }
            self.hashTask = nil
            self.hashCancelToken = nil
            self.operationBar.stop(hide: true)
            self.rebuildDisplayedBatchRowsAndReload()
            self.updateSelectedRowDetail(relayout: true)
            if !self.showMismatchesOnly {
                self.updateBatchSummaryStatus(announce: false)
            }
            if self.selectedAlgorithm != algorithm {
                self.backfillMissingLocalDigestsIfNeeded(for: self.selectedAlgorithm)
                self.fetchMissingRemoteDigestsIfNeeded(for: self.selectedAlgorithm)
            }
        }
    }

    private func applyBatchItemResult(
        _ item: BatchHashItemResult,
        atRowIndex rowIndex: Int,
        preserveExistingOnFailure: Bool = false
    ) {
        guard batchRows.indices.contains(rowIndex) else { return }
        switch item.result {
        case .success(let hash):
            let mergedHash: FileHashResult
            if let existing = batchRows[rowIndex].hashResult {
                mergedHash = existing.merging(hash)
            } else {
                mergedHash = hash
            }
            batchRows[rowIndex].hashResult = mergedHash
            batchRows[rowIndex].byteCount = mergedHash.byteCount
            if let expected = batchRows[rowIndex].expectedDigest {
                let algo = batchRows[rowIndex].expectedAlgorithm ?? selectedAlgorithm
                let actual = algo.digest(from: mergedHash).lowercased()
                batchRows[rowIndex].state = actual == expected.lowercased() ? .match : .mismatch
            } else {
                batchRows[rowIndex].state = .computed
            }
        case .failure(let err):
            if preserveExistingOnFailure, batchRows[rowIndex].hashResult != nil {
                return
            }
            batchRows[rowIndex].state = .error(err.message)
        }
    }

    private func updateBatchSummaryStatus(announce: Bool) {
        let total = batchRows.count
        var matchCount = 0
        var mismatchCount = 0
        var missingCount = 0
        var errorCount = 0
        var computedCount = 0

        for row in batchRows {
            switch row.state {
            case .match: matchCount += 1
            case .mismatch: mismatchCount += 1
            case .missing: missingCount += 1
            case .error: errorCount += 1
            case .computed: computedCount += 1
            case .pending: break
            }
        }

        let problemCount = mismatchCount + missingCount + errorCount
        let summary: String
        if activeManifestURL != nil {
            summary = String(
                format: GotooL10n.text(
                    "fileTools.hash.batch.status.verifySummaryFormat",
                    defaultValue: "%lld files · %lld matched · %lld mismatched · %lld missing · %lld errors"
                ),
                Int64(total),
                Int64(matchCount),
                Int64(mismatchCount),
                Int64(missingCount),
                Int64(errorCount)
            )
        } else if errorCount > 0 {
            summary = String(
                format: GotooL10n.text(
                    "fileTools.hash.batch.status.computeWithErrorsFormat",
                    defaultValue: "%lld files hashed · %lld errors"
                ),
                Int64(computedCount),
                Int64(errorCount)
            )
        } else {
            let totalBytes = batchRows.reduce(Int64(0)) { $0 + max(0, $1.byteCount ?? 0) }
            summary = String(
                format: GotooL10n.text(
                    "fileTools.hash.batch.status.computeSummaryFormat",
                    defaultValue: "%lld files · %@ · Completed"
                ),
                Int64(total),
                FileSizeFormatter.formatCompact(totalBytes)
            )
        }

        let theme = AppState.shared.resolvedTheme
        statusLabel.textColor = problemCount > 0 ? theme.danger : theme.inkTertiary
        if announce {
            statusLabel.setAccessibleStatus(
                summary,
                priority: problemCount > 0 ? .high : .medium,
                channel: .fileTools,
                service: announcementService,
                element: window
            )
        } else {
            statusLabel.stringValue = summary
        }
    }

    public func exportManifest(to destinationURL: URL) -> Result<Int, FileOpError> {
        let exportable: [(relativePath: String, digest: String)] = batchRows.compactMap { row in
            guard let hash = row.hashResult else { return nil }
            let digest = selectedAlgorithm.digest(from: hash)
            guard !digest.isEmpty else { return nil }
            return (row.relativePath, digest)
        }
        guard !exportable.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileTools.hash.batch.error.noExportableHashes",
                        defaultValue: "No computed hashes available to export."
                    )
                )
            )
        }
        let content = ChecksumManifestService.formatManifest(entries: exportable, algorithm: selectedAlgorithm)
        do {
            try content.write(to: destinationURL, atomically: true, encoding: .utf8)
            return .success(exportable.count)
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    public func formattedBatchReport() -> String {
        let rows = displayedBatchRows
        var lines: [String] = []
        lines.reserveCapacity(rows.count + 2)
        lines.append("# \(batchHeaderTitle()) (\(selectedAlgorithm.displayName))")
        for row in rows {
            let statusTag: String
            switch row.state {
            case .pending: statusTag = "PENDING"
            case .computed: statusTag = "OK"
            case .match: statusTag = "MATCH"
            case .mismatch: statusTag = "MISMATCH"
            case .missing: statusTag = "MISSING"
            case .error(let msg): statusTag = "ERROR(\(msg))"
            }
            lines.append("[\(statusTag)] \(row.digestText(for: selectedAlgorithm))  \(row.relativePath)")
        }
        return lines.joined(separator: "\n")
    }

    @objc private func importManifestClicked() {
        let panel = NSOpenPanel()
        panel.title = GotooL10n.text("fileTools.hash.batch.importPanelTitle", defaultValue: "Choose Checksum Manifest")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = batchRootURL
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let url = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: self.window) {
                self.importManifest(from: url)
            }
        }
    }

    @objc private func exportManifestClicked() {
        let panel = NSSavePanel()
        panel.title = GotooL10n.text("fileTools.hash.batch.exportPanelTitle", defaultValue: "Export Checksum Manifest")
        panel.nameFieldStringValue = selectedAlgorithm.defaultManifestFileName
        panel.directoryURL = batchRootURL
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let url = await WindowSheetCoordinator.presentSavePanel(panel, in: self.window) else { return }
            switch self.exportManifest(to: url) {
            case .success(let count):
                let msg = String(
                    format: GotooL10n.text(
                        "fileTools.hash.batch.status.exportedFormat",
                        defaultValue: "Exported %lld checksums to %@"
                    ),
                    Int64(count),
                    url.lastPathComponent
                )
                AppState.shared.setStatus(msg, severity: .success)
                self.announcementService.announce(msg, priority: .medium, channel: .fileTools, element: self.window)
            case .failure(let err):
                AppState.shared.setStatus(err.message, severity: .error)
                self.announcementService.announce(err.message, priority: .high, channel: .fileTools, element: self.window)
            }
        }
    }

    @objc private func copyAllHashes() {
        if isBatchMode {
            let report = formattedBatchReport()
            guard !report.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
            let copiedMessage = GotooL10n.text(
                "fileTools.hash.batch.status.copiedReport",
                defaultValue: "Copied batch checksum report"
            )
            AppState.shared.setStatus(copiedMessage, severity: .success)
            announcementService.announce(copiedMessage, priority: .medium, channel: .fileTools, element: window)
            return
        }

        if let remote = remoteResult {
            let unavailableText = GotooL10n.text("fileTools.hash.remote.unavailableOnServer", defaultValue: "Unavailable on server")
            let fileLabel = GotooL10n.text("fileTools.hash.report.fileLabel", defaultValue: "File")
            let sourceLabel = GotooL10n.text("fileTools.hash.report.sourceLabel", defaultValue: "Source")
            let txt = """
                \(fileLabel): \(remote.fileName)
                \(sourceLabel): \(remote.source.badgeText)
                MD5: \(remote.digest(for: .md5) ?? unavailableText)
                SHA-1: \(remote.digest(for: .sha1) ?? unavailableText)
                SHA-256: \(remote.digest(for: .sha256) ?? unavailableText)
                SHA-384: \(remote.digest(for: .sha384) ?? unavailableText)
                SHA-512: \(remote.digest(for: .sha512) ?? unavailableText)
                CRC32: \(remote.digest(for: .crc32) ?? unavailableText)
                """
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(txt, forType: .string)
            AppState.shared.setStatus(
                GotooL10n.text("fileTools.hash.report.copiedAll", defaultValue: "Copied checksum report"),
                severity: .success
            )
            return
        }

        guard let h = result else { return }
        let fileLine = GotooL10n.format("fileTools.hash.report.fileLineFormat", defaultValue: "File: %@", h.fileName)
        let sizeLine = GotooL10n.format("fileTools.hash.report.sizeLineFormat", defaultValue: "Size: %lld bytes", Int64(h.byteCount))
        let txt = """
            \(fileLine)
            \(sizeLine)
            MD5: \(h.md5)
            SHA-1: \(h.sha1)
            SHA-256: \(h.sha256)
            SHA-384: \(h.sha384)
            SHA-512: \(h.sha512)
            CRC32: \(h.crc32)
            """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(txt, forType: .string)
        AppState.shared.setStatus(
            GotooL10n.text("fileTools.hash.report.copiedAllSix", defaultValue: "Copied all 6 checksums"),
            severity: .success
        )
    }

    @objc private func copyHash(_ sender: NSButton) {
        let unavailableText = GotooL10n.text("fileTools.hash.remote.unavailableOnServer", defaultValue: "Unavailable on server")
        guard let text = valueFields[safe: sender.tag]?.1.stringValue,
            !text.isEmpty,
            text != unavailableText
        else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        AppState.shared.setStatus(
            GotooL10n.format("fileTools.hash.copiedSingleFormat", defaultValue: "Copied %@ checksum", valueFields[sender.tag].0),
            severity: .success
        )
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate (Batch Mode)

    public func numberOfRows(in tableView: NSTableView) -> Int {
        displayedBatchRows.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = Reuse.row(tableView, GotooAccessibleTableRowView.self)
        rowView.drawsSelectionBackground = true
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let columnID = tableColumn?.identifier, let item = displayedBatchRows[safe: row] else {
            return nil
        }
        let theme = AppState.shared.resolvedTheme

        if columnID == BatchColumnID.status {
            let cell =
                (tableView.makeView(withIdentifier: columnID, owner: self) as? NSTableCellView)
                ?? {
                    let v = NSTableCellView(frame: .zero)
                    v.identifier = columnID
                    let badge = GotooStatusBadge(frame: .zero)
                    badge.translatesAutoresizingMaskIntoConstraints = false
                    v.addSubview(badge)
                    NSLayoutConstraint.activate([
                        badge.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4),
                        badge.centerYAnchor.constraint(equalTo: v.centerYAnchor),
                        badge.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -4),
                    ])
                    return v
                }()

            if let badge = cell.subviews.compactMap({ $0 as? GotooStatusBadge }).first {
                configureStatusBadge(badge, for: item)
            }
            return cell
        }

        let cell =
            (tableView.makeView(withIdentifier: columnID, owner: self) as? NSTableCellView)
            ?? {
                let v = NSTableCellView(frame: .zero)
                v.identifier = columnID
                let alignment: NSTextAlignment = columnID == BatchColumnID.size ? .right : .left
                let font: NSFont
                switch columnID {
                case BatchColumnID.size:
                    font = DesignTokens.fontMonoDigits(11)
                case BatchColumnID.digest:
                    font = DesignTokens.fontMonospace(10.5)
                default:
                    font = DesignTokens.fontSmall(11.5)
                }
                let tf = NSTextField.gotooOpticallyCenteredLabel(
                    "",
                    font: font,
                    alignment: alignment,
                    lineBreakMode: .byTruncatingMiddle
                )
                tf.isSelectable = columnID == BatchColumnID.digest
                tf.translatesAutoresizingMaskIntoConstraints = false
                v.textField = tf
                v.addSubview(tf)
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4),
                    tf.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4),
                    tf.topAnchor.constraint(equalTo: v.topAnchor),
                    tf.bottomAnchor.constraint(equalTo: v.bottomAnchor),
                ])
                return v
            }()

        guard let tf = cell.textField else { return cell }
        switch columnID {
        case BatchColumnID.path:
            tf.font = DesignTokens.fontSmall(11.5)
            tf.stringValue = item.relativePath
            tf.textColor = theme.inkPrimary
            tf.toolTip = item.relativePath
        case BatchColumnID.size:
            tf.font = DesignTokens.fontMonoDigits(11)
            tf.stringValue = item.byteCount.map { FileSizeFormatter.formatCompact($0) } ?? "—"
            tf.textColor = theme.inkSecondary
        case BatchColumnID.digest:
            tf.font = DesignTokens.fontMonospace(10.5)
            let digest = item.digestText(for: selectedAlgorithm)
            tf.stringValue = digest
            tf.textColor = item.state == .mismatch ? theme.danger : theme.inkPrimary
            tf.toolTip = digest
        default:
            break
        }
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        updateSelectedRowDetail(relayout: true)
    }

    private func problemDetailText(for item: BatchHashRow) -> String? {
        switch item.state {
        case .mismatch:
            guard let expected = item.expectedDigest, !expected.isEmpty else { return nil }
            let expectedText = String(
                format: GotooL10n.text("fileTools.hash.batch.state.mismatchTooltip", defaultValue: "Expected: %@"),
                expected
            )
            return "\(item.relativePath) · \(expectedText)"
        case .error(let reason):
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return "\(item.relativePath) · \(trimmed)"
        case .pending, .computed, .match, .missing:
            return nil
        }
    }

    private func updateSelectedRowDetail(relayout: Bool) {
        let selectedRow = batchTableView.selectedRow
        let detailText: String?
        if let item = displayedBatchRows[safe: selectedRow] {
            detailText = problemDetailText(for: item)
        } else {
            detailText = nil
        }

        let wasHidden = selectedDetailLabel.isHidden
        let previousText = selectedDetailLabel.stringValue
        if let detailText {
            selectedDetailLabel.stringValue = detailText
            selectedDetailLabel.textColor = AppState.shared.resolvedTheme.danger
            selectedDetailLabel.isHidden = false
        } else {
            selectedDetailLabel.stringValue = ""
            selectedDetailLabel.isHidden = true
        }

        if relayout && (wasHidden != selectedDetailLabel.isHidden || previousText != selectedDetailLabel.stringValue) {
            layoutBatchUI(resizeWindowToFit: false)
        }
    }

    private func configureStatusBadge(_ badge: GotooStatusBadge, for item: BatchHashRow) {
        switch item.state {
        case .pending:
            badge.configure(
                text: GotooL10n.text("fileTools.hash.batch.state.pending", defaultValue: "Pending"),
                tone: .neutralSecondary,
                surface: .surfaceRaised,
                style: .compact
            )
        case .computed:
            badge.configure(
                text: GotooL10n.text("fileTools.hash.batch.state.computed", defaultValue: "Hashed"),
                tone: .accent,
                symbol: "checkmark",
                surface: .surfaceRaised,
                style: .compact
            )
        case .match:
            badge.configure(
                text: GotooL10n.text("fileTools.hash.batch.state.match", defaultValue: "Match"),
                tone: .success,
                symbol: "checkmark.circle.fill",
                surface: .surfaceRaised,
                style: .compact
            )
        case .mismatch:
            let statusText = GotooL10n.text("fileTools.hash.batch.state.mismatch", defaultValue: "Mismatch")
            let tooltip = item.expectedDigest.map {
                String(
                    format: GotooL10n.text("fileTools.hash.batch.state.mismatchTooltip", defaultValue: "Expected: %@"),
                    $0
                )
            }
            let accessibilityLabel = tooltip.map { "\(statusText), \($0)" } ?? statusText
            badge.configure(
                text: statusText,
                tone: .danger,
                symbol: "xmark.circle.fill",
                surface: .surfaceRaised,
                style: .compact,
                tooltip: tooltip,
                accessibilityLabel: accessibilityLabel
            )
        case .missing:
            badge.configure(
                text: GotooL10n.text("fileTools.hash.batch.state.missing", defaultValue: "Missing"),
                tone: .warning,
                symbol: "questionmark.circle.fill",
                surface: .surfaceRaised,
                style: .compact
            )
        case .error(let reason):
            let statusText = GotooL10n.text("fileTools.hash.batch.state.error", defaultValue: "Error")
            let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            let accessibilityLabel = trimmedReason.isEmpty ? statusText : "\(statusText): \(trimmedReason)"
            badge.configure(
                text: statusText,
                tone: .danger,
                symbol: "exclamationmark.triangle.fill",
                surface: .surfaceRaised,
                style: .compact,
                tooltip: reason,
                accessibilityLabel: accessibilityLabel
            )
        }
    }
}

// MARK: - 2. 按条件选择窗口 (⌥⌘F)

public enum MatchSelectMode: String, CaseIterable, Sendable {
    case replace
    case add
    case deselect

    public var localizedTitle: String {
        switch self {
        case .replace:
            return GotooL10n.text("fileTools.matchSelect.mode.replace", defaultValue: "Replace")
        case .add:
            return GotooL10n.text("fileTools.matchSelect.mode.add", defaultValue: "Add")
        case .deselect:
            return GotooL10n.text("fileTools.matchSelect.mode.deselect", defaultValue: "Deselect")
        }
    }

    public var applyButtonTitle: String {
        switch self {
        case .replace:
            return GotooL10n.text("fileTools.matchSelect.apply", defaultValue: "Select Matches")
        case .add:
            return GotooL10n.text("fileTools.matchSelect.applyAdd", defaultValue: "Add Matches")
        case .deselect:
            return GotooL10n.text("fileTools.matchSelect.applyDeselect", defaultValue: "Deselect Matches")
        }
    }

    public var windowTitle: String {
        switch self {
        case .replace, .add:
            return GotooL10n.text("fileTools.matchSelect.title", defaultValue: "Match & Select")
        case .deselect:
            return GotooL10n.text("fileTools.matchSelect.deselectTitle", defaultValue: "Deselect by Pattern")
        }
    }

    public struct SelectionDelta: Equatable, Sendable {
        public let updatedSelection: Set<URL>
        public let addedCount: Int
        public let removedCount: Int

        public init(updatedSelection: Set<URL>, addedCount: Int, removedCount: Int) {
            self.updatedSelection = updatedSelection
            self.addedCount = addedCount
            self.removedCount = removedCount
        }
    }

    public static func evaluateSelection(
        mode: MatchSelectMode,
        currentSelection: Set<URL>,
        matched: Set<URL>
    ) -> SelectionDelta {
        switch mode {
        case .replace:
            return SelectionDelta(
                updatedSelection: matched,
                addedCount: matched.subtracting(currentSelection).count,
                removedCount: currentSelection.subtracting(matched).count
            )
        case .add:
            let newlyAdded = matched.subtracting(currentSelection)
            return SelectionDelta(
                updatedSelection: currentSelection.union(matched),
                addedCount: newlyAdded.count,
                removedCount: 0
            )
        case .deselect:
            let removed = currentSelection.intersection(matched)
            return SelectionDelta(
                updatedSelection: currentSelection.subtracting(matched),
                addedCount: 0,
                removedCount: removed.count
            )
        }
    }

    public static func applySelection(
        mode: MatchSelectMode,
        currentSelection: Set<URL>,
        matched: Set<URL>
    ) -> Set<URL> {
        evaluateSelection(mode: mode, currentSelection: currentSelection, matched: matched).updatedSelection
    }
}

@MainActor
public final class MatchSelectWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public static let recentPatternsDefaultsKey = "Gotoo.MatchSelect.RecentPatterns"
    public static let maxRecentPatterns = 15

    public var onApplySelection: ((SearchQuery, MatchSelectMode) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    public private(set) var selectedMode: MatchSelectMode
    private let entries: [FileEntry]
    private let currentSelection: Set<URL>
    private let defaults: UserDefaults
    private var recentPatterns: [String] = []
    private var isShowingQueryError = false

    private let formCard = GotooCardView(frame: .zero)
    private let modeLabel: NSTextField
    private let modeControl: GotooSegmentedPill
    private let hintLabel: NSTextField
    private let queryField = GotooCapsuleTextField(frame: .zero)
    private let kindLabel: NSTextField
    private let kindPopUp = GotooPopUpButton(frame: .zero)
    private let recentLabel: NSTextField
    private let recentPopUp = GotooPopUpButton(frame: .zero)
    private let matchCountLabel: NSTextField
    private let cancelBtn: GotooPillButton
    private let okBtn: GotooPillButton
    private var secondaryLabels: [NSTextField] = []

    internal var modeControlForTesting: GotooSegmentedPill { modeControl }
    internal var queryFieldForTesting: GotooCapsuleTextField { queryField }
    internal var kindPopUpForTesting: GotooPopUpButton { kindPopUp }
    internal var recentPopUpForTesting: GotooPopUpButton { recentPopUp }
    internal var matchCountLabelForTesting: NSTextField { matchCountLabel }
    internal var cancelBtnForTesting: GotooPillButton { cancelBtn }
    internal var okBtnForTesting: GotooPillButton { okBtn }

    private var formCardTopConstraint: NSLayoutConstraint?
    private var formCardBottomConstraint: NSLayoutConstraint?
    private var modeLabelHeightConstraint: NSLayoutConstraint?
    private var modeControlTopConstraint: NSLayoutConstraint?
    private var modeControlHeightConstraint: NSLayoutConstraint?
    private var hintTopConstraint: NSLayoutConstraint?
    private var queryFieldTopConstraint: NSLayoutConstraint?
    private var queryFieldHeightConstraint: NSLayoutConstraint?
    private var kindLabelHeightConstraint: NSLayoutConstraint?
    private var kindPopUpTopConstraint: NSLayoutConstraint?
    private var kindPopUpHeightConstraint: NSLayoutConstraint?
    private var kindPopUpMinWidthConstraint: NSLayoutConstraint?
    private var recentLabelHeightConstraint: NSLayoutConstraint?
    private var recentPopUpTopConstraint: NSLayoutConstraint?
    private var recentPopUpHeightConstraint: NSLayoutConstraint?
    private var recentPopUpMinWidthConstraint: NSLayoutConstraint?
    private var matchCountTopConstraint: NSLayoutConstraint?
    private var matchCountHeightConstraint: NSLayoutConstraint?
    private var okBtnBottomConstraint: NSLayoutConstraint?
    private var okBtnHeightConstraint: NSLayoutConstraint?
    private var okBtnMinWidthConstraint: NSLayoutConstraint?
    private var cancelBtnHeightConstraint: NSLayoutConstraint?
    private var cancelBtnMinWidthConstraint: NSLayoutConstraint?

    public init(
        initialMode: MatchSelectMode = .replace,
        entries: [FileEntry] = [],
        currentSelection: Set<URL> = [],
        defaults: UserDefaults = .standard
    ) {
        self.selectedMode = initialMode
        self.entries = entries
        self.currentSelection = currentSelection
        self.defaults = defaults
        self.modeLabel = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("fileTools.matchSelect.modeLabel", defaultValue: "Mode"),
            font: DesignTokens.fontSmall(11.5),
            alignment: .left
        )
        self.modeControl = GotooSegmentedPill(
            titles: MatchSelectMode.allCases.map(\.localizedTitle)
        )
        self.hintLabel = NSTextField(
            wrappingLabelWithString: GotooL10n.text(
                "fileTools.matchSelect.syntaxHint",
                defaultValue: "Syntax: *.log  IMG_??.png  ext:swift  -exclude  /regex/  size:>1MB  modified:7d"
            )
        )
        self.kindLabel = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("fileTools.matchSelect.quickType", defaultValue: "Quick Type"),
            font: DesignTokens.fontSmall(11.5),
            alignment: .left
        )
        self.recentLabel = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("fileTools.matchSelect.recentLabel", defaultValue: "Recent"),
            font: DesignTokens.fontSmall(11.5),
            alignment: .left
        )
        self.matchCountLabel = NSTextField(wrappingLabelWithString: "")
        self.cancelBtn = GotooPillButton(
            title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .neutral
        )
        self.okBtn = GotooPillButton(
            title: initialMode.applyButtonTitle,
            style: .accent
        )

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 492, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = initialMode.windowTitle
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI()
        reloadRecentPatterns(rebuildLoop: false)
        updateModeUI()
        updateLiveMatchCount(announce: false)
        registerForThemeUpdates()
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public static func matchedURLs(
        for query: SearchQuery,
        in entries: [FileEntry],
        now: Date = Date()
    ) -> Set<URL> {
        guard !query.isEmpty else { return [] }
        let evaluator = query.prepared(now: now)
        return Set(entries.filter { evaluator.matches($0) }.map(\.url))
    }

    public static func loadRecentPatterns(from defaults: UserDefaults = .standard) -> [String] {
        let raw = defaults.stringArray(forKey: recentPatternsDefaultsKey) ?? []
        var deduped: [String] = []
        for item in raw {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !deduped.contains(trimmed) {
                deduped.append(trimmed)
                if deduped.count >= maxRecentPatterns {
                    break
                }
            }
        }
        return deduped
    }

    public static func recordRecentPattern(_ pattern: String, in defaults: UserDefaults = .standard) {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = loadRecentPatterns(from: defaults)
        list.removeAll { $0 == trimmed }
        list.insert(trimmed, at: 0)
        if list.count > maxRecentPatterns {
            list = Array(list.prefix(maxRecentPatterns))
        }
        defaults.set(list, forKey: recentPatternsDefaultsKey)
    }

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
        matchCountLabel.textColor = isShowingQueryError ? theme.danger : theme.inkTertiary
        queryField.applyTheme()
        formCard.needsDisplay = true
        modeControl.needsDisplay = true
        kindPopUp.needsDisplay = true
        recentPopUp.needsDisplay = true
        applyTextScale()
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    public func applyTextScale() {
        guard let win = window, let content = win.contentView else { return }

        let hintFont = DesignTokens.fontSmall(11)
        let labelFont = DesignTokens.fontSmall(11.5)
        let countFont = DesignTokens.fontSmall(11)
        let buttonFont = DesignTokens.fontMedium(11)

        modeLabel.font = labelFont
        hintLabel.font = hintFont
        kindLabel.font = labelFont
        recentLabel.font = labelFont
        matchCountLabel.font = countFont
        queryField.font = DesignTokens.fontBody(13)
        modeControl.applyTextScale()
        queryField.applyTextScale()
        kindPopUp.applyTextScale()
        recentPopUp.applyTextScale()
        cancelBtn.font = buttonFont
        okBtn.font = buttonFont

        let modeH = GotooScaledSheetLayout.controlHeight(26)
        let fieldH = GotooScaledSheetLayout.controlHeight(28)
        let popUpH = GotooScaledSheetLayout.controlHeight(26)
        let countMinH = GotooScaledSheetLayout.singleLineHeight(for: countFont, minimum: 16)
        let btnH = GotooScaledSheetLayout.controlHeight(28)
        let cardTop = GotooScaledSheetLayout.rowSpacing(16)
        let cardPad = GotooScaledSheetLayout.rowSpacing(12)
        let rowGap = GotooScaledSheetLayout.rowSpacing(10)
        let sectionGap = GotooScaledSheetLayout.rowSpacing(12)
        let footerBottom = GotooScaledSheetLayout.rowSpacing(14)
        let footerGap = GotooScaledSheetLayout.rowSpacing(12)
        let footerHeight = footerBottom + btnH + footerGap

        let okMinW = GotooScaledSheetLayout.buttonWidth(for: okBtn, minimum: 96, extraPadding: 8)
        let cancelMinW = GotooScaledSheetLayout.buttonWidth(for: cancelBtn, minimum: 76, extraPadding: 8)
        let modeLblW = ceil(modeLabel.intrinsicContentSize.width)
        let kindLblW = ceil(kindLabel.intrinsicContentSize.width)
        let recentLblW = ceil(recentLabel.intrinsicContentSize.width)
        let maxLblW = max(modeLblW, max(kindLblW, recentLblW))
        let modeCtrlW = ceil(modeControl.intrinsicContentSize.width)
        let desiredPopMinW = max(
            GotooScaledSheetLayout.popUpWidth(for: kindPopUp, minimum: 224),
            GotooScaledSheetLayout.popUpWidth(for: recentPopUp, minimum: 224)
        )
        let desiredW = max(
            GotooScaledSheetLayout.textHeight(492),
            max(
                32 + 24 + maxLblW + 10 + max(desiredPopMinW, modeCtrlW),
                32 + cancelMinW + 8 + okMinW
            )
        )
        let widthBounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: 300),
            minSize: NSSize(width: 492, height: 300),
            for: win
        )
        let innerCardW = max(160, widthBounded.width - 32 - 24)
        hintLabel.preferredMaxLayoutWidth = innerCardW
        matchCountLabel.preferredMaxLayoutWidth = innerCardW
        let hintH = GotooScaledSheetLayout.wrappingTextHeight(
            for: hintLabel.stringValue,
            font: hintFont,
            width: innerCardW,
            minimum: GotooScaledSheetLayout.singleLineHeight(for: hintFont, minimum: 16)
        )
        let countH = GotooScaledSheetLayout.wrappingTextHeight(
            for: matchCountLabel.stringValue,
            font: countFont,
            width: innerCardW,
            minimum: countMinH
        )
        let labelH = GotooScaledSheetLayout.singleLineHeight(for: labelFont, minimum: 18)
        let modeRowH = max(modeH, labelH)
        let kindRowH = max(popUpH, labelH)
        let recentRowH = max(popUpH, labelH)
        let desiredH = max(
            300,
            cardTop + cardPad + modeRowH + rowGap + hintH + rowGap + fieldH + sectionGap
                + kindRowH + rowGap + recentRowH + rowGap + countH + cardPad + footerHeight
        )
        let bounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: desiredH),
            minSize: NSSize(width: 492, height: 300),
            for: win
        )

        let availablePopW = max(120, bounded.width - 32 - 24 - maxLblW - 10)
        formCardTopConstraint?.constant = cardTop
        formCardBottomConstraint?.constant = -footerHeight
        modeLabelHeightConstraint?.constant = labelH
        modeControlTopConstraint?.constant = cardPad
        modeControlHeightConstraint?.constant = modeH
        hintTopConstraint?.constant = rowGap
        queryFieldTopConstraint?.constant = rowGap
        queryFieldHeightConstraint?.constant = fieldH
        kindLabelHeightConstraint?.constant = labelH
        kindPopUpTopConstraint?.constant = sectionGap
        kindPopUpHeightConstraint?.constant = popUpH
        kindPopUpMinWidthConstraint?.constant = min(desiredPopMinW, availablePopW)
        recentLabelHeightConstraint?.constant = labelH
        recentPopUpTopConstraint?.constant = rowGap
        recentPopUpHeightConstraint?.constant = popUpH
        recentPopUpMinWidthConstraint?.constant = min(desiredPopMinW, availablePopW)
        matchCountTopConstraint?.constant = rowGap
        matchCountHeightConstraint?.constant = countH
        okBtnBottomConstraint?.constant = -footerBottom
        okBtnHeightConstraint?.constant = btnH
        okBtnMinWidthConstraint?.constant = okMinW
        cancelBtnHeightConstraint?.constant = btnH
        cancelBtnMinWidthConstraint?.constant = cancelMinW

        GotooScaledSheetLayout.applyContentSize(bounded, to: win)
        let finalInnerCardW = max(160, content.bounds.width - 32 - 24)
        hintLabel.preferredMaxLayoutWidth = finalInnerCardW
        matchCountLabel.preferredMaxLayoutWidth = finalInnerCardW
        modeLabel.invalidateIntrinsicContentSize()
        hintLabel.invalidateIntrinsicContentSize()
        kindLabel.invalidateIntrinsicContentSize()
        recentLabel.invalidateIntrinsicContentSize()
        matchCountLabel.invalidateIntrinsicContentSize()
        content.needsLayout = true
        content.layoutSubtreeIfNeeded()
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

        formCard.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(formCard)

        modeLabel.textColor = theme.inkSecondary
        modeLabel.translatesAutoresizingMaskIntoConstraints = false
        modeLabel.setContentHuggingPriority(.required, for: .horizontal)
        modeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        secondaryLabels.append(modeLabel)
        content.addSubview(modeLabel)

        modeControl.selectedIndex = MatchSelectMode.allCases.firstIndex(of: selectedMode) ?? 0
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        modeControl.onSelect = { [weak self] idx in
            guard let self, let mode = MatchSelectMode.allCases[safe: idx] else { return }
            self.selectedMode = mode
            self.updateModeUI()
            self.updateLiveMatchCount()
        }
        GotooAccessibilityHelpers.associateLabel(modeLabel, with: modeControl)
        content.addSubview(modeControl)

        hintLabel.font = DesignTokens.fontSmall(11)
        hintLabel.textColor = theme.inkSecondary
        hintLabel.alignment = .left
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        secondaryLabels.append(hintLabel)
        content.addSubview(hintLabel)

        queryField.placeholderString = GotooL10n.text(
            "fileTools.matchSelect.queryPlaceholder",
            defaultValue: "e.g. *.png -thumb, IMG_??.jpg, or /report_\\d+/"
        )
        queryField.font = DesignTokens.fontBody(13)
        queryField.translatesAutoresizingMaskIntoConstraints = false
        queryField.onTextChanged = { [weak self] _ in self?.updateLiveMatchCount() }
        queryField.onSubmit = { [weak self] _ in self?.apply() }
        GotooAccessibilityHelpers.associateLabel(
            hintLabel,
            with: queryField,
            fallbackLabel: GotooL10n.text("fileTools.matchSelect.queryFieldA11y", defaultValue: "Match criteria")
        )
        content.addSubview(queryField)

        kindLabel.textColor = theme.inkSecondary
        kindLabel.translatesAutoresizingMaskIntoConstraints = false
        kindLabel.setContentHuggingPriority(.required, for: .horizontal)
        kindLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        secondaryLabels.append(kindLabel)
        content.addSubview(kindLabel)

        kindPopUp.setItems(
            [
                GotooL10n.text("fileTools.matchSelect.kind.any", defaultValue: "Any"),
                GotooL10n.text("fileTools.matchSelect.kind.filesOnly", defaultValue: "Files Only (-kind:folder)"),
                GotooL10n.text("fileTools.matchSelect.kind.folder", defaultValue: "Folders Only (kind:folder)"),
                GotooL10n.text("fileTools.matchSelect.kind.image", defaultValue: "Images (kind:image)"),
                GotooL10n.text("fileTools.matchSelect.kind.video", defaultValue: "Videos (kind:video)"),
                GotooL10n.text("fileTools.matchSelect.kind.code", defaultValue: "Code (kind:code)"),
                GotooL10n.text("fileTools.matchSelect.kind.archive", defaultValue: "Archives (kind:archive)"),
            ],
            selectedIndex: 0
        )
        kindPopUp.translatesAutoresizingMaskIntoConstraints = false
        kindPopUp.onSelect = { [weak self] _, _ in self?.updateLiveMatchCount() }
        GotooAccessibilityHelpers.associateLabel(kindLabel, with: kindPopUp)
        content.addSubview(kindPopUp)

        recentLabel.textColor = theme.inkSecondary
        recentLabel.translatesAutoresizingMaskIntoConstraints = false
        recentLabel.setContentHuggingPriority(.required, for: .horizontal)
        recentLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        secondaryLabels.append(recentLabel)
        content.addSubview(recentLabel)

        recentPopUp.translatesAutoresizingMaskIntoConstraints = false
        recentPopUp.onSelect = { [weak self] idx, _ in
            guard let self, idx > 0, let pattern = self.recentPatterns[safe: idx - 1] else { return }
            self.queryField.stringValue = pattern
            self.kindPopUp.selectItem(at: 0)
            self.recentPopUp.selectItem(at: 0)
            self.updateLiveMatchCount()
        }
        GotooAccessibilityHelpers.associateLabel(recentLabel, with: recentPopUp)
        content.addSubview(recentPopUp)

        matchCountLabel.font = DesignTokens.fontSmall(11)
        matchCountLabel.textColor = theme.inkTertiary
        matchCountLabel.alignment = .left
        matchCountLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(matchCountLabel)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false
        cancelBtn.setContentHuggingPriority(.required, for: .horizontal)
        cancelBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        content.addSubview(cancelBtn)

        okBtn.target = self
        okBtn.action = #selector(apply)
        okBtn.keyEquivalent = "\r"
        okBtn.translatesAutoresizingMaskIntoConstraints = false
        okBtn.setContentHuggingPriority(.required, for: .horizontal)
        okBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
        content.addSubview(okBtn)

        let cardTop = formCard.topAnchor.constraint(equalTo: content.topAnchor, constant: 16)
        let cardBottom = formCard.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -54)
        let modeLblH = modeLabel.heightAnchor.constraint(equalToConstant: 18)
        let modeTop = modeControl.topAnchor.constraint(equalTo: formCard.topAnchor, constant: 12)
        let modeH = modeControl.heightAnchor.constraint(equalToConstant: 26)
        let hintTop = hintLabel.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 10)
        let queryTop = queryField.topAnchor.constraint(equalTo: hintLabel.bottomAnchor, constant: 10)
        let queryH = queryField.heightAnchor.constraint(equalToConstant: 28)
        let kindLblH = kindLabel.heightAnchor.constraint(equalToConstant: 18)
        let popTop = kindPopUp.topAnchor.constraint(equalTo: queryField.bottomAnchor, constant: 12)
        let popMinW = kindPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 224)
        let popH = kindPopUp.heightAnchor.constraint(equalToConstant: 26)
        let recentLblH = recentLabel.heightAnchor.constraint(equalToConstant: 18)
        let recentTop = recentPopUp.topAnchor.constraint(equalTo: kindPopUp.bottomAnchor, constant: 10)
        let recentMinW = recentPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 224)
        let recentH = recentPopUp.heightAnchor.constraint(equalToConstant: 26)
        let countTop = matchCountLabel.topAnchor.constraint(equalTo: recentPopUp.bottomAnchor, constant: 10)
        let countH = matchCountLabel.heightAnchor.constraint(equalToConstant: 16)
        let okBottom = okBtn.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14)
        let okH = okBtn.heightAnchor.constraint(equalToConstant: 28)
        let okMinW = okBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 96)
        let cancelH = cancelBtn.heightAnchor.constraint(equalToConstant: 28)
        let cancelMinW = cancelBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 76)

        formCardTopConstraint = cardTop
        formCardBottomConstraint = cardBottom
        modeLabelHeightConstraint = modeLblH
        modeControlTopConstraint = modeTop
        modeControlHeightConstraint = modeH
        hintTopConstraint = hintTop
        queryFieldTopConstraint = queryTop
        queryFieldHeightConstraint = queryH
        kindLabelHeightConstraint = kindLblH
        kindPopUpTopConstraint = popTop
        kindPopUpMinWidthConstraint = popMinW
        kindPopUpHeightConstraint = popH
        recentLabelHeightConstraint = recentLblH
        recentPopUpTopConstraint = recentTop
        recentPopUpMinWidthConstraint = recentMinW
        recentPopUpHeightConstraint = recentH
        matchCountTopConstraint = countTop
        matchCountHeightConstraint = countH
        okBtnBottomConstraint = okBottom
        okBtnHeightConstraint = okH
        okBtnMinWidthConstraint = okMinW
        cancelBtnHeightConstraint = cancelH
        cancelBtnMinWidthConstraint = cancelMinW

        let popLeadingPreferred = kindPopUp.leadingAnchor.constraint(equalTo: kindLabel.trailingAnchor, constant: 10)
        popLeadingPreferred.priority = .defaultHigh

        NSLayoutConstraint.activate([
            formCard.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            formCard.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            cardTop,
            cardBottom,

            modeLabel.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: 12),
            modeLabel.centerYAnchor.constraint(equalTo: modeControl.centerYAnchor),
            modeLblH,

            modeControl.leadingAnchor.constraint(equalTo: kindPopUp.leadingAnchor),
            modeControl.trailingAnchor.constraint(lessThanOrEqualTo: formCard.trailingAnchor, constant: -12),
            modeTop,
            modeH,

            hintLabel.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: 12),
            hintLabel.trailingAnchor.constraint(equalTo: formCard.trailingAnchor, constant: -12),
            hintTop,

            queryField.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: 12),
            queryField.trailingAnchor.constraint(equalTo: formCard.trailingAnchor, constant: -12),
            queryTop,
            queryH,

            kindLabel.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: 12),
            kindLabel.centerYAnchor.constraint(equalTo: kindPopUp.centerYAnchor),
            kindLblH,

            kindPopUp.leadingAnchor.constraint(greaterThanOrEqualTo: modeLabel.trailingAnchor, constant: 10),
            kindPopUp.leadingAnchor.constraint(greaterThanOrEqualTo: kindLabel.trailingAnchor, constant: 10),
            kindPopUp.leadingAnchor.constraint(greaterThanOrEqualTo: recentLabel.trailingAnchor, constant: 10),
            popLeadingPreferred,
            kindPopUp.trailingAnchor.constraint(lessThanOrEqualTo: formCard.trailingAnchor, constant: -12),
            popTop,
            popMinW,
            popH,

            recentLabel.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: 12),
            recentLabel.centerYAnchor.constraint(equalTo: recentPopUp.centerYAnchor),
            recentLblH,

            recentPopUp.leadingAnchor.constraint(equalTo: kindPopUp.leadingAnchor),
            recentPopUp.trailingAnchor.constraint(lessThanOrEqualTo: formCard.trailingAnchor, constant: -12),
            recentTop,
            recentMinW,
            recentH,

            matchCountLabel.leadingAnchor.constraint(equalTo: formCard.leadingAnchor, constant: 12),
            matchCountLabel.trailingAnchor.constraint(equalTo: formCard.trailingAnchor, constant: -12),
            countTop,
            countH,

            okBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            okBottom,
            okH,
            okMinW,

            cancelBtn.trailingAnchor.constraint(equalTo: okBtn.leadingAnchor, constant: -8),
            cancelBtn.centerYAnchor.constraint(equalTo: okBtn.centerYAnchor),
            cancelH,
            cancelMinW,
        ])
        content.layoutSubtreeIfNeeded()
    }

    internal func reloadRecentPatternsForTesting() {
        reloadRecentPatterns(rebuildLoop: true)
    }

    private func reloadRecentPatterns(rebuildLoop: Bool = true) {
        let updateRecent = {
            self.recentPatterns = Self.loadRecentPatterns(from: self.defaults)
            if self.recentPatterns.isEmpty {
                self.recentPopUp.setItems(
                    [GotooL10n.text("fileTools.matchSelect.recentEmpty", defaultValue: "No Recent Patterns")],
                    selectedIndex: 0
                )
                self.recentPopUp.isEnabled = false
            } else {
                let placeholder = GotooL10n.text("fileTools.matchSelect.recentPlaceholder", defaultValue: "Choose a recent pattern…")
                self.recentPopUp.setItems([placeholder] + self.recentPatterns, selectedIndex: 0)
                self.recentPopUp.isEnabled = true
            }
        }
        if rebuildLoop {
            performFocusPreservingMutation(
                fallbackFirstResponders: [queryField.textField, kindPopUp],
                updateRecent
            )
        } else {
            updateRecent()
        }
    }

    private func updateModeUI() {
        window?.title = selectedMode.windowTitle
        okBtn.title = selectedMode.applyButtonTitle
        let okMinW = GotooScaledSheetLayout.buttonWidth(for: okBtn, minimum: 96, extraPadding: 8)
        okBtnMinWidthConstraint?.constant = okMinW
    }

    private func currentRawQuery() -> String {
        var parts = [queryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)]
        switch kindPopUp.indexOfSelectedItem {
        case 1: parts.append("-kind:folder")
        case 2: parts.append("kind:folder")
        case 3: parts.append("kind:image")
        case 4: parts.append("kind:video")
        case 5: parts.append("kind:code")
        case 6: parts.append("kind:archive")
        default: break
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private func updateLiveMatchCount(announce: Bool = true) {
        let raw = currentRawQuery()
        let query = SearchQuery(rawQuery: raw)
        let theme = AppState.shared.resolvedTheme
        let statusText: String
        let hasError: Bool
        if query.isEmpty {
            hasError = false
            statusText = GotooL10n.text(
                "fileTools.matchSelect.liveCountEmpty",
                defaultValue: "Enter a pattern or choose a type to preview matches"
            )
        } else if let regexError = query.regexErrors.first {
            hasError = true
            statusText = String(
                format: GotooL10n.text(
                    "fileTools.matchSelect.invalidRegexFormat",
                    defaultValue: "Invalid regular expression /%@/: %@"
                ),
                regexError.pattern,
                regexError.reason
            )
        } else {
            hasError = false
            let matched = Self.matchedURLs(for: query, in: entries)
            let delta = MatchSelectMode.evaluateSelection(
                mode: selectedMode,
                currentSelection: currentSelection,
                matched: matched
            )
            switch selectedMode {
            case .replace:
                statusText = String(
                    format: GotooL10n.text(
                        "fileTools.matchSelect.liveCountFormat",
                        defaultValue: "%lld of %lld items match"
                    ),
                    Int64(matched.count),
                    Int64(entries.count)
                )
            case .add:
                statusText = String(
                    format: GotooL10n.text(
                        "fileTools.matchSelect.liveCountAddFormat",
                        defaultValue: "Will add %lld items (%lld selected)"
                    ),
                    Int64(delta.addedCount),
                    Int64(delta.updatedSelection.count)
                )
            case .deselect:
                statusText = String(
                    format: GotooL10n.text(
                        "fileTools.matchSelect.liveCountDeselectFormat",
                        defaultValue: "Will deselect %lld items (%lld remaining)"
                    ),
                    Int64(delta.removedCount),
                    Int64(delta.updatedSelection.count)
                )
            }
        }
        isShowingQueryError = hasError
        matchCountLabel.textColor = hasError ? theme.danger : theme.inkTertiary

        let canApply = !query.isEmpty && !query.hasRegexErrors
        if okBtn.isEnabled != canApply {
            if announce {
                performFocusPreservingMutation(
                    fallbackFirstResponders: [queryField.textField, cancelBtn]
                ) {
                    self.okBtn.isEnabled = canApply
                }
            } else {
                okBtn.isEnabled = canApply
            }
        }

        matchCountLabel.setAccessibleStatus(
            statusText,
            priority: .medium,
            channel: .fileTools,
            service: announcementService,
            element: window,
            announce: announce
        )
        if announce {
            applyTextScale()
        }
    }

    public func windowWillClose(_ notification: Notification) {
        announcementService.cancelPending(for: .fileTools)
    }

    public override func cancelOperation(_ sender: Any?) { window?.close() }
    @objc private func cancel() { window?.close() }

    internal func applyForTesting() {
        apply()
    }

    @objc private func apply() {
        let raw = currentRawQuery()
        let query = SearchQuery(rawQuery: raw)
        guard !query.isEmpty, !query.hasRegexErrors else {
            updateLiveMatchCount(announce: true)
            window?.makeFirstResponder(queryField.textField)
            return
        }
        Self.recordRecentPattern(raw, in: defaults)
        onApplySelection?(query, selectedMode)
        window?.close()
    }
}

// MARK: - 3. 双窗格同步选择窗口

@MainActor
public final class SyncSelectWindowController: GotooAccessibleWindowController, GotooThemeable, TextScaleResponsive {
    public var onSelectCriterion: ((SyncCompareCriterion) -> Void)?
    private let formCard = GotooCardView(frame: .zero)
    private let descLabel = NSTextField(
        wrappingLabelWithString: GotooL10n.text(
            "fileTools.syncSelect.description",
            defaultValue: "Compare the first two panes and select matching items:"
        )
    )
    private let criterionPopUp = GotooPopUpButton(frame: .zero)
    private let cancelBtn = GotooPillButton(
        title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        style: .neutral
    )
    private let applyBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.syncSelect.apply", defaultValue: "Compare"),
        style: .accent
    )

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

        content.addSubview(formCard)

        descLabel.font = DesignTokens.fontSmall(11.5)
        descLabel.textColor = theme.inkSecondary
        descLabel.alignment = .left
        content.addSubview(descLabel)

        criterionPopUp.setCases(SyncCompareCriterion.allCases, selected: .onlyInLeft, title: \.localizedTitle)
        GotooAccessibilityHelpers.associateLabel(descLabel, with: criterionPopUp)
        content.addSubview(criterionPopUp)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        applyBtn.target = self
        applyBtn.action = #selector(apply)
        applyBtn.keyEquivalent = "\r"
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
        applyTextScale()
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    public func applyTextScale() {
        guard let win = window, let content = win.contentView else { return }

        let descFont = DesignTokens.fontSmall(11.5)
        let buttonFont = DesignTokens.fontMedium(11)
        descLabel.font = descFont
        criterionPopUp.applyTextScale()
        cancelBtn.font = buttonFont
        applyBtn.font = buttonFont

        let popUpH = GotooScaledSheetLayout.controlHeight(28)
        let btnH = GotooScaledSheetLayout.controlHeight(28)
        let footerBottom = GotooScaledSheetLayout.rowSpacing(14)
        let footerGap = GotooScaledSheetLayout.rowSpacing(12)
        let footerHeight = footerBottom + btnH + footerGap
        let cardPad = GotooScaledSheetLayout.rowSpacing(14)
        let rowGap = GotooScaledSheetLayout.rowSpacing(12)
        let topMargin = GotooScaledSheetLayout.rowSpacing(18)

        let applyW = GotooScaledSheetLayout.buttonWidth(for: applyBtn, minimum: 84, extraPadding: 8)
        let cancelW = GotooScaledSheetLayout.buttonWidth(for: cancelBtn, minimum: 76, extraPadding: 8)
        let desiredW = max(
            GotooScaledSheetLayout.textHeight(392),
            max(
                applyW + cancelW + 8 + 32,
                ceil(criterionPopUp.intrinsicContentSize.width) + 56
            )
        )
        let widthBounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: 164),
            minSize: NSSize(width: 392, height: 164),
            for: win
        )
        let innerW = max(180, widthBounded.width - 56)
        let descH = GotooScaledSheetLayout.wrappingTextHeight(
            for: descLabel.stringValue,
            font: descFont,
            width: innerW,
            minimum: GotooScaledSheetLayout.singleLineHeight(for: descFont, minimum: 18)
        )
        let cardH = max(92, cardPad + descH + rowGap + popUpH + cardPad)
        let desiredH = max(164, footerHeight + cardH + topMargin)
        let bounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: desiredH),
            minSize: NSSize(width: 392, height: 164),
            for: win
        )

        GotooScaledSheetLayout.applyContentSize(bounded, to: win)

        let width = content.bounds.width
        let height = content.bounds.height
        let actualCardH = max(popUpH + descH + rowGap + cardPad, height - footerHeight - topMargin)
        formCard.frame = NSRect(x: 16, y: footerHeight, width: width - 32, height: actualCardH)

        let contentW = max(160, width - 56)
        let popY = formCard.frame.minY + cardPad
        criterionPopUp.frame = NSRect(x: 28, y: popY, width: contentW, height: popUpH)
        let descY = criterionPopUp.frame.maxY + rowGap
        descLabel.frame = NSRect(x: 28, y: descY, width: contentW, height: descH)

        applyBtn.frame = NSRect(x: width - applyW - 16, y: footerBottom, width: applyW, height: btnH)
        cancelBtn.frame = NSRect(x: applyBtn.frame.minX - cancelW - 8, y: footerBottom, width: cancelW, height: btnH)

        content.needsLayout = true
        content.needsDisplay = true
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
public final class CompressOptionsWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {
    public var onConfirm: ((_ name: String, _ format: ArchiveFormat, _ excludes: [String], _ password: String?) -> Void)?
    public var onConfirmOptions: ((_ name: String, _ options: ArchiveCreationOptions, _ excludes: [String], _ password: String?) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    public private(set) var lastValidationError: String?

    private enum ValidationErrorField {
        case sevenZZ
        case password
        case customSplit
    }

    internal enum SplitVolumePreset: Equatable, CaseIterable {
        case off
        case mb10
        case mb100
        case mb700
        case mb4096
        case custom

        var megabytes: Int? {
            switch self {
            case .off: return nil
            case .mb10: return 10
            case .mb100: return 100
            case .mb700: return 700
            case .mb4096: return 4096
            case .custom: return nil
            }
        }

        var localizedTitle: String {
            switch self {
            case .off:
                return GotooL10n.text("fileTools.compress.split.off", defaultValue: "Off (Single File)")
            case .mb10:
                return GotooL10n.text("fileTools.compress.split.10mb", defaultValue: "10 MB")
            case .mb100:
                return GotooL10n.text("fileTools.compress.split.100mb", defaultValue: "100 MB")
            case .mb700:
                return GotooL10n.text("fileTools.compress.split.700mb", defaultValue: "700 MB (CD)")
            case .mb4096:
                return GotooL10n.text("fileTools.compress.split.4096mb", defaultValue: "4096 MB (FAT32)")
            case .custom:
                return GotooL10n.text("fileTools.compress.split.custom", defaultValue: "Custom (MB)…")
            }
        }
    }

    private let sevenZZAvailabilityProvider: @Sendable () -> Bool
    private var isSevenZZAvailable: Bool
    private var currentEncryptionChoices: [ArchiveEncryptionMethod] = [.none, .aes256, .zipCrypto]
    private var validationErrorField: ValidationErrorField?

    private let formCard = GotooCardView(frame: .zero)
    private let formScrollView = NSScrollView(frame: .zero)
    private let formDocumentView = FlippedView(frame: .zero)
    private let nameField = GotooCapsuleTextField(frame: .zero)
    internal let formatPopUp = GotooPopUpButton(frame: .zero)
    internal let levelPopUp = GotooPopUpButton(frame: .zero)
    internal let encryptionPopUp = GotooPopUpButton(frame: .zero)
    internal let passwordField = GotooCapsuleTextField(secure: true, frame: .zero)
    internal let encryptFileNamesCheck = GotooCheckBox(
        title: GotooL10n.text("fileTools.compress.encryptFileNames", defaultValue: "Encrypt file names (7Z header encryption)"),
        isChecked: false
    )
    internal let splitPopUp = GotooPopUpButton(frame: .zero)
    internal let customSplitField = GotooCapsuleTextField(frame: .zero)
    private let customSplitUnitLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.compress.splitUnitMB", defaultValue: "MB"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .left
    )
    internal let ignoreMetaCheck = GotooCheckBox(
        title: GotooL10n.text("fileTools.compress.ignoreMeta", defaultValue: "Ignore .DS_Store / __MACOSX / .git"),
        isChecked: true
    )
    internal let sevenZZHintLabel = NSTextField(
        wrappingLabelWithString: GotooL10n.text(
            "fileTools.compress.sevenZZMissingHint",
            defaultValue: "7Z and AES-256 require 7zz. Install via Homebrew: brew install sevenzip"
        )
    )
    internal let recheckSevenZZBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.compress.recheckSevenZZ", defaultValue: "Re-check"),
        style: .neutral
    )
    internal let validationErrorLabel = NSTextField(wrappingLabelWithString: "")
    private let cancelBtn = GotooPillButton(
        title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        style: .neutral
    )
    internal let okBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.compress.apply", defaultValue: "Compress"),
        style: .accent
    )

    internal var visibleScreenFrameOverrideForTesting: NSRect?
    internal var formScrollViewForTesting: NSScrollView { formScrollView }
    internal var formDocumentViewForTesting: NSView { formDocumentView }
    internal var formCardForTesting: GotooCardView { formCard }
    internal var customSplitUnitLabelForTesting: NSTextField { customSplitUnitLabel }
    internal var cancelBtnForTesting: GotooPillButton { cancelBtn }
    internal var splitLabelForTesting: NSTextField { splitLabel }

    private let nameLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.compress.label.name", defaultValue: "Archive Name"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let formatLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.compress.label.format", defaultValue: "Format"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let levelLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.compress.label.level", defaultValue: "Compression"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let encryptionLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.compress.label.encryption", defaultValue: "Encryption"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let passwordLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.compress.label.password", defaultValue: "Password"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let splitLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.compress.label.split", defaultValue: "Split Volume"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private var formLabels: [NSTextField] {
        [nameLabel, formatLabel, levelLabel, encryptionLabel, passwordLabel, splitLabel]
    }

    public init(
        defaultName: String,
        sevenZZAvailabilityProvider: (@Sendable () -> Bool)? = nil
    ) {
        let provider = sevenZZAvailabilityProvider ?? { ArchiveBrowseService.availableSevenZZTool() != nil }
        self.sevenZZAvailabilityProvider = provider
        self.isSevenZZAvailable = provider()

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 472, height: 356),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("fileTools.compress.title", defaultValue: "Archive Options")
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        guard let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        formCard.showsShadow = false
        content.addSubview(formCard)

        formScrollView.drawsBackground = false
        formScrollView.borderType = .noBorder
        formScrollView.hasVerticalScroller = true
        formScrollView.hasHorizontalScroller = false
        formScrollView.autohidesScrollers = true
        formScrollView.documentView = formDocumentView
        content.addSubview(formScrollView)

        for label in formLabels {
            label.textColor = theme.inkSecondary
            formDocumentView.addSubview(label)
        }

        nameField.stringValue = defaultName
        formatPopUp.setCases(ArchiveFormat.allCases, selected: .zip, title: \.rawValue)
        formatPopUp.onSelect = { [weak self] _, _ in
            self?.handleFormatChanged()
        }

        levelPopUp.setCases(ArchiveCompressionLevel.allCases, selected: .normal, title: \.localizedTitle)

        currentEncryptionChoices = ArchiveFormat.zip.supportedEncryptionMethods
        encryptionPopUp.setCases(currentEncryptionChoices, selected: .none, title: \.localizedTitle)
        encryptionPopUp.onSelect = { [weak self] _, _ in
            self?.updateDynamicControls()
        }

        passwordField.placeholderString = GotooL10n.text(
            "fileTools.compress.passwordPlaceholder",
            defaultValue: "Optional password (ZIP only)"
        )
        passwordField.onTextChanged = { [weak self] _ in
            self?.updateConfirmButtonState()
        }
        passwordField.onSubmit = { [weak self] _ in self?.confirm() }

        encryptFileNamesCheck.isHidden = true
        encryptFileNamesCheck.toolTip = GotooL10n.text(
            "fileTools.compress.encryptFileNamesTooltip",
            defaultValue: "Hide file names inside encrypted 7Z archives (-mhe=on)"
        )

        splitPopUp.setCases(SplitVolumePreset.allCases, selected: .off, title: \.localizedTitle)
        splitPopUp.onSelect = { [weak self] _, _ in
            self?.updateDynamicControls()
        }

        customSplitField.placeholderString = "100"
        customSplitField.isHidden = true
        customSplitField.onTextChanged = { [weak self] _ in
            self?.updateConfirmButtonState()
        }
        customSplitField.onSubmit = { [weak self] _ in self?.confirm() }
        customSplitUnitLabel.textColor = theme.inkSecondary
        customSplitUnitLabel.isHidden = true

        sevenZZHintLabel.font = DesignTokens.fontSmall(11)
        sevenZZHintLabel.textColor = theme.warning
        sevenZZHintLabel.alignment = .left
        sevenZZHintLabel.isHidden = true

        validationErrorLabel.font = DesignTokens.fontSmall(11)
        validationErrorLabel.textColor = theme.danger
        validationErrorLabel.alignment = .left
        validationErrorLabel.isHidden = true

        recheckSevenZZBtn.target = self
        recheckSevenZZBtn.action = #selector(recheckSevenZZ)
        recheckSevenZZBtn.toolTip = GotooL10n.text(
            "fileTools.compress.recheckSevenZZTooltip",
            defaultValue: "Re-check whether 7zz is installed on this Mac"
        )

        GotooAccessibilityHelpers.associateLabel(nameLabel, with: nameField)
        GotooAccessibilityHelpers.associateLabel(formatLabel, with: formatPopUp)
        GotooAccessibilityHelpers.associateLabel(levelLabel, with: levelPopUp)
        GotooAccessibilityHelpers.associateLabel(encryptionLabel, with: encryptionPopUp)
        GotooAccessibilityHelpers.associateLabel(passwordLabel, with: passwordField)
        GotooAccessibilityHelpers.associateLabel(splitLabel, with: splitPopUp)

        let customSplitAccessibilityLabel = GotooL10n.text(
            "fileTools.compress.splitCustomAccessibility",
            defaultValue: "Custom Split Volume Size (MB)"
        )
        let customSplitAccessibilityHelp = GotooL10n.text(
            "fileTools.compress.splitCustomHelp",
            defaultValue: "Enter an integer between 1 and 1,048,576 MB"
        )
        customSplitField.setAccessibilityTitleUIElement(nil)
        customSplitField.setAccessibilityLabel(customSplitAccessibilityLabel)
        customSplitField.setAccessibilityHelp(customSplitAccessibilityHelp)
        customSplitField.textField.setAccessibilityTitleUIElement(nil)
        customSplitField.textField.setAccessibilityLabel(customSplitAccessibilityLabel)
        customSplitField.textField.setAccessibilityHelp(customSplitAccessibilityHelp)

        for v: NSView in [
            nameField,
            formatPopUp,
            levelPopUp,
            encryptionPopUp,
            passwordField,
            encryptFileNamesCheck,
            splitPopUp,
            customSplitField,
            customSplitUnitLabel,
            ignoreMetaCheck,
            sevenZZHintLabel,
            validationErrorLabel,
        ] {
            formDocumentView.addSubview(v)
        }

        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        okBtn.target = self
        okBtn.action = #selector(confirm)
        okBtn.keyEquivalent = "\r"
        content.addSubview(cancelBtn)
        content.addSubview(okBtn)

        registerForThemeUpdates()
        updateDynamicControls(rebuildLoop: false, announceSevenZZ: false)
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func preferredInitialFirstResponder() -> NSView? {
        nameField.textField
    }

    internal var selectedFormat: ArchiveFormat {
        formatPopUp.selectedCase(from: ArchiveFormat.allCases) ?? .zip
    }

    internal var selectedCompressionLevel: ArchiveCompressionLevel {
        levelPopUp.selectedCase(from: ArchiveCompressionLevel.allCases) ?? .normal
    }

    internal var selectedEncryptionMethod: ArchiveEncryptionMethod {
        encryptionPopUp.selectedCase(from: currentEncryptionChoices) ?? .none
    }

    internal var selectedSplitPreset: SplitVolumePreset {
        splitPopUp.selectedCase(from: SplitVolumePreset.allCases) ?? .off
    }

    internal var resolvedSplitVolumeSizeMB: Int? {
        guard selectedFormat.supportsSplitVolumes else { return nil }
        switch selectedSplitPreset {
        case .off:
            return nil
        case .mb10, .mb100, .mb700, .mb4096:
            return selectedSplitPreset.megabytes
        case .custom:
            let trimmed = customSplitField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = Int(trimmed), parsed >= 1, parsed <= 1_048_576 else {
                return nil
            }
            return parsed
        }
    }

    internal var currentOptions: ArchiveCreationOptions {
        let format = selectedFormat
        let encryption = format.supportsEncryption ? selectedEncryptionMethod : .none
        let encryptNames = format == .sevenZ && encryption == .aes256 && encryptFileNamesCheck.isChecked
        return ArchiveCreationOptions(
            format: format,
            compressionLevel: selectedCompressionLevel,
            encryptionMethod: encryption,
            encryptFileNames: encryptNames,
            splitVolumeSizeMB: resolvedSplitVolumeSizeMB
        )
    }

    internal var needsSevenZZNotice: Bool {
        let options = currentOptions
        return options.requiresSevenZZ && !isSevenZZAvailable
    }

    internal func selectFormatForTesting(_ format: ArchiveFormat) {
        formatPopUp.selectCase(format, in: ArchiveFormat.allCases)
        handleFormatChanged()
    }

    internal func selectEncryptionForTesting(_ method: ArchiveEncryptionMethod) {
        encryptionPopUp.selectCase(method, in: currentEncryptionChoices)
        updateDynamicControls()
    }

    internal func selectCompressionLevelForTesting(_ level: ArchiveCompressionLevel) {
        levelPopUp.selectCase(level, in: ArchiveCompressionLevel.allCases)
    }

    internal func selectSplitPresetForTesting(_ preset: SplitVolumePreset) {
        splitPopUp.selectCase(preset, in: SplitVolumePreset.allCases)
        updateDynamicControls()
    }

    internal func triggerRecheckSevenZZForTesting() {
        recheckSevenZZ()
    }

    internal func triggerConfirmForTesting() {
        confirm()
    }

    private func handleFormatChanged() {
        let format = selectedFormat
        let previousMethod = selectedEncryptionMethod
        currentEncryptionChoices = format.supportedEncryptionMethods
        let nextMethod: ArchiveEncryptionMethod
        if currentEncryptionChoices.contains(previousMethod) {
            nextMethod = previousMethod
        } else {
            nextMethod = .none
        }
        encryptionPopUp.setCases(currentEncryptionChoices, selected: nextMethod, title: \.localizedTitle)
        updateDynamicControls()
    }

    private func updateDynamicControls(rebuildLoop: Bool = true, announceSevenZZ: Bool = true) {
        let previousResponder = window?.firstResponder
        let format = selectedFormat
        let encryption = selectedEncryptionMethod
        let supportsEncryption = format.supportsEncryption
        let encryptionActive = supportsEncryption && encryption != .none

        encryptionPopUp.isEnabled = supportsEncryption
        passwordField.isEnabled = encryptionActive
        if !supportsEncryption {
            passwordField.placeholderString = GotooL10n.text(
                "fileTools.compress.passwordUnsupported",
                defaultValue: "Not supported by TAR formats"
            )
        } else if encryptionActive {
            passwordField.placeholderString = GotooL10n.text(
                "fileTools.compress.passwordRequiredPlaceholder",
                defaultValue: "Enter archive password"
            )
        } else {
            passwordField.placeholderString = GotooL10n.text(
                "fileTools.compress.passwordDisabledPlaceholder",
                defaultValue: "Select an encryption method to set a password"
            )
        }

        let showEncryptFileNames = format == .sevenZ && encryption == .aes256
        encryptFileNamesCheck.isHidden = !showEncryptFileNames
        encryptFileNamesCheck.isEnabled = showEncryptFileNames
        if !showEncryptFileNames {
            encryptFileNamesCheck.isChecked = false
        }

        let supportsSplit = format.supportsSplitVolumes
        splitPopUp.isEnabled = supportsSplit
        if !supportsSplit && selectedSplitPreset != .off {
            splitPopUp.selectCase(.off, in: SplitVolumePreset.allCases)
        }
        let showCustomSplit = supportsSplit && selectedSplitPreset == .custom
        customSplitField.isHidden = !showCustomSplit
        customSplitField.isEnabled = showCustomSplit
        customSplitUnitLabel.isHidden = !showCustomSplit

        let wasSevenZZHintHidden = sevenZZHintLabel.isHidden
        let showSevenZZHint = needsSevenZZNotice
        sevenZZHintLabel.isHidden = !showSevenZZHint
        if showSevenZZHint {
            if wasSevenZZHintHidden {
                let missingHint = GotooL10n.text(
                    "fileTools.compress.sevenZZMissingHint",
                    defaultValue: "7Z and AES-256 require 7zz. Install via Homebrew: brew install sevenzip"
                )
                sevenZZHintLabel.setAccessibleStatus(
                    missingHint,
                    priority: .high,
                    channel: .fileTools,
                    service: announcementService,
                    element: window,
                    announce: announceSevenZZ
                )
            }
            if recheckSevenZZBtn.superview !== formDocumentView {
                recheckSevenZZBtn.removeFromSuperview()
                formDocumentView.addSubview(recheckSevenZZBtn)
            }
            recheckSevenZZBtn.isHidden = false
        } else {
            recheckSevenZZBtn.isHidden = true
            if recheckSevenZZBtn.superview != nil {
                recheckSevenZZBtn.removeFromSuperview()
            }
        }

        updateConfirmButtonState(relayoutOnClear: false)
        applyTextScale()
        if rebuildLoop {
            let fallbackResponder: NSView = (!ignoreMetaCheck.isHidden && ignoreMetaCheck.isEnabled) ? ignoreMetaCheck : okBtn
            rebuildKeyViewLoopPreservingFirstResponder(
                fallbackFirstResponder: fallbackResponder,
                previousFirstResponder: previousResponder
            )
        }
    }

    private func updateConfirmButtonState(relayoutOnClear: Bool = true) {
        let format = selectedFormat
        let encryption = selectedEncryptionMethod
        let missingSevenZZ = needsSevenZZNotice
        let missingPassword = format.supportsEncryption && encryption != .none && passwordField.stringValue.isEmpty
        let invalidCustomSplit = format.supportsSplitVolumes && selectedSplitPreset == .custom && resolvedSplitVolumeSizeMB == nil
        okBtn.isEnabled = !missingSevenZZ && !missingPassword && !invalidCustomSplit

        if !missingPassword && passwordField.showsValidationError {
            passwordField.showsValidationError = false
        }
        if !invalidCustomSplit && customSplitField.showsValidationError {
            customSplitField.showsValidationError = false
        }

        let shouldClearValidationError: Bool = {
            guard let field = validationErrorField else { return false }
            switch field {
            case .sevenZZ:
                return !missingSevenZZ
            case .password:
                return !missingPassword
            case .customSplit:
                return !invalidCustomSplit
            }
        }()
        if shouldClearValidationError {
            clearValidationError()
            if relayoutOnClear {
                applyTextScale()
            }
        }
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        for label in formLabels {
            label.textColor = theme.inkSecondary
        }
        customSplitUnitLabel.textColor = theme.inkSecondary
        sevenZZHintLabel.textColor = theme.warning
        validationErrorLabel.textColor = theme.danger
        nameField.applyTheme()
        passwordField.applyTheme()
        customSplitField.applyTheme()
        formCard.needsDisplay = true
        formatPopUp.needsDisplay = true
        levelPopUp.needsDisplay = true
        encryptionPopUp.needsDisplay = true
        splitPopUp.needsDisplay = true
        encryptFileNamesCheck.needsDisplay = true
        ignoreMetaCheck.needsDisplay = true
        recheckSevenZZBtn.needsDisplay = true
        applyTextScale()
        formDocumentView.subviews.forEach { $0.needsDisplay = true }
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    public func applyTextScale() {
        guard let win = window, let content = win.contentView else { return }

        let labelFont = DesignTokens.fontSmall(11.5)
        let hintFont = DesignTokens.fontSmall(11)
        let buttonFont = DesignTokens.fontMedium(11)
        for label in formLabels {
            label.font = labelFont
        }
        customSplitUnitLabel.font = labelFont
        sevenZZHintLabel.font = hintFont
        validationErrorLabel.font = hintFont
        nameField.applyTextScale()
        passwordField.applyTextScale()
        customSplitField.applyTextScale()
        formatPopUp.applyTextScale()
        levelPopUp.applyTextScale()
        encryptionPopUp.applyTextScale()
        splitPopUp.applyTextScale()
        encryptFileNamesCheck.applyTextScale()
        ignoreMetaCheck.applyTextScale()
        recheckSevenZZBtn.font = buttonFont
        cancelBtn.font = buttonFont
        okBtn.font = buttonFont

        let fieldH = GotooScaledSheetLayout.controlHeight(26)
        let checkH = max(
            GotooScaledSheetLayout.controlHeight(DesignTokens.minPointerTargetSize),
            max(
                ceil(ignoreMetaCheck.intrinsicContentSize.height),
                ceil(encryptFileNamesCheck.intrinsicContentSize.height)
            )
        )
        let btnH = GotooScaledSheetLayout.controlHeight(28)
        let inlineBtnH = GotooScaledSheetLayout.controlHeight(DesignTokens.minPointerTargetSize)
        let rowGap = GotooScaledSheetLayout.rowSpacing(10)
        let docPadV = GotooScaledSheetLayout.rowSpacing(14)
        let docPadL: CGFloat = 12
        let docPadR: CGFloat = 14
        let labelGap: CGFloat = 10
        let footerBottom = GotooScaledSheetLayout.rowSpacing(14)
        let footerGap = GotooScaledSheetLayout.rowSpacing(12)
        let footerHeight = footerBottom + btnH + footerGap
        let topMargin = GotooScaledSheetLayout.rowSpacing(18)

        let labelW = GotooScaledSheetLayout.labelWidth(for: formLabels, minimum: 86, padding: 6)
        let fieldX = docPadL + labelW + labelGap
        let checkW =
            max(
                ceil(ignoreMetaCheck.intrinsicContentSize.width),
                ceil(encryptFileNamesCheck.intrinsicContentSize.width)
            ) + 8
        let okW = GotooScaledSheetLayout.buttonWidth(for: okBtn, minimum: 84, extraPadding: 8)
        let cancelW = GotooScaledSheetLayout.buttonWidth(for: cancelBtn, minimum: 76, extraPadding: 8)
        let recheckW = GotooScaledSheetLayout.buttonWidth(for: recheckSevenZZBtn, minimum: 78, extraPadding: 8)

        let showEncryptFileNames = !encryptFileNamesCheck.isHidden
        let showCustomSplit = !customSplitField.isHidden
        let showSevenZZHint = !sevenZZHintLabel.isHidden
        let showValidationError = !validationErrorLabel.isHidden && !validationErrorLabel.stringValue.isEmpty

        let maxPopUpIntrinsicW = max(
            max(ceil(formatPopUp.intrinsicContentSize.width), ceil(levelPopUp.intrinsicContentSize.width)),
            max(ceil(encryptionPopUp.intrinsicContentSize.width), ceil(splitPopUp.intrinsicContentSize.width))
        )
        let unitW = max(26, ceil(customSplitUnitLabel.intrinsicContentSize.width) + 4)
        let customW = GotooScaledSheetLayout.textHeight(76)
        let splitPopMinW = max(GotooScaledSheetLayout.textHeight(120), ceil(splitPopUp.intrinsicContentSize.width) + 8)
        let customSplitRowW = splitPopMinW + 8 + customW + 6 + unitW

        let minFieldW = max(
            max(GotooScaledSheetLayout.textHeight(210), maxPopUpIntrinsicW + 8),
            max(checkW, showCustomSplit ? customSplitRowW : 0)
        )
        let formRequiredW = 34 + fieldX + minFieldW + docPadR + 14
        let desiredW = max(
            GotooScaledSheetLayout.textHeight(472),
            max(formRequiredW, okW + cancelW + 8 + 32)
        )
        let visibleFrame = visibleScreenFrameOverrideForTesting ?? win.screen?.visibleFrame
        let widthPreview = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: 356),
            minSize: NSSize(width: 472, height: 356),
            screenVisibleFrame: visibleFrame
        ).width
        let previewDocW = max(240, widthPreview - 34)
        let previewFieldW = max(160, previewDocW - fieldX - docPadR)

        func computeDocumentMetrics(forFieldWidth targetFieldW: CGFloat) -> (docH: CGFloat, hintRowH: CGFloat, errorRowH: CGFloat) {
            var totalH = docPadV
            // 6 base rows: Name, Format, Level, Encryption, Password, Split Volume
            totalH += fieldH * 6 + rowGap * 5
            if showEncryptFileNames {
                totalH += rowGap + checkH
            }
            // Ignore metadata checkbox
            totalH += rowGap + checkH

            var hintRowH: CGFloat = 0
            if showSevenZZHint {
                let hintTextW = max(120, targetFieldW - recheckW - 10)
                let hintTextH = GotooScaledSheetLayout.wrappingTextHeight(
                    for: sevenZZHintLabel.stringValue,
                    font: hintFont,
                    width: hintTextW,
                    minimum: GotooScaledSheetLayout.singleLineHeight(for: hintFont, minimum: 18)
                )
                hintRowH = max(inlineBtnH, hintTextH)
                totalH += rowGap + hintRowH
            }

            var errorRowH: CGFloat = 0
            if showValidationError {
                errorRowH = GotooScaledSheetLayout.wrappingTextHeight(
                    for: validationErrorLabel.stringValue,
                    font: hintFont,
                    width: max(120, targetFieldW),
                    minimum: GotooScaledSheetLayout.singleLineHeight(for: hintFont, minimum: 18)
                )
                totalH += rowGap + errorRowH
            }

            totalH += docPadV
            return (totalH, hintRowH, errorRowH)
        }

        let previewMetrics = computeDocumentMetrics(forFieldWidth: previewFieldW)
        let desiredH = max(356, footerHeight + previewMetrics.docH + 2 + topMargin)
        let bounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: desiredH),
            minSize: NSSize(width: 472, height: 356),
            screenVisibleFrame: visibleFrame
        )

        GotooScaledSheetLayout.applyContentSize(bounded, to: win)

        let width = content.bounds.width
        let height = content.bounds.height
        let cardH = max(120, height - footerHeight - topMargin)
        formCard.frame = NSRect(x: 16, y: footerHeight, width: width - 32, height: cardH)
        formScrollView.frame = formCard.frame.insetBy(dx: 1, dy: 1)

        let docW = max(240, formScrollView.contentSize.width)
        let fieldW = max(160, docW - fieldX - docPadR)
        let actualMetrics = computeDocumentMetrics(forFieldWidth: fieldW)
        let finalDocH = max(actualMetrics.docH, formScrollView.contentSize.height)
        formDocumentView.frame = NSRect(x: 0, y: 0, width: docW, height: finalDocH)

        let popUpW = min(max(GotooScaledSheetLayout.textHeight(220), maxPopUpIntrinsicW + 8), fieldW)
        var y = docPadV

        nameLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        nameField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
        y += fieldH + rowGap

        formatLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        formatPopUp.frame = NSRect(x: fieldX, y: y, width: popUpW, height: fieldH)
        y += fieldH + rowGap

        levelLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        levelPopUp.frame = NSRect(x: fieldX, y: y, width: popUpW, height: fieldH)
        y += fieldH + rowGap

        encryptionLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        encryptionPopUp.frame = NSRect(x: fieldX, y: y, width: popUpW, height: fieldH)
        y += fieldH + rowGap

        passwordLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        passwordField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
        y += fieldH + rowGap

        if showEncryptFileNames {
            encryptFileNamesCheck.frame = NSRect(x: fieldX, y: y, width: fieldW, height: checkH)
            y += checkH + rowGap
        } else {
            encryptFileNamesCheck.frame = NSRect(x: fieldX, y: y, width: fieldW, height: checkH)
        }

        splitLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        if showCustomSplit {
            let effectiveCustomW = min(customW, max(48, fieldW - unitW - 14 - 80))
            let splitPopW = max(60, fieldW - effectiveCustomW - unitW - 14)
            splitPopUp.frame = NSRect(x: fieldX, y: y, width: splitPopW, height: fieldH)
            customSplitField.frame = NSRect(x: splitPopUp.frame.maxX + 8, y: y, width: effectiveCustomW, height: fieldH)
            customSplitUnitLabel.frame = NSRect(x: customSplitField.frame.maxX + 6, y: y, width: unitW, height: fieldH)
        } else {
            splitPopUp.frame = NSRect(x: fieldX, y: y, width: popUpW, height: fieldH)
            customSplitField.frame = NSRect(x: fieldX, y: y, width: 76, height: fieldH)
            customSplitUnitLabel.frame = NSRect(x: fieldX + 82, y: y, width: 26, height: fieldH)
        }
        y += fieldH + rowGap

        ignoreMetaCheck.frame = NSRect(x: fieldX, y: y, width: fieldW, height: checkH)
        y += checkH

        if showSevenZZHint {
            y += rowGap
            let hintW = max(120, fieldW - recheckW - 10)
            sevenZZHintLabel.frame = NSRect(x: fieldX, y: y, width: hintW, height: actualMetrics.hintRowH)
            recheckSevenZZBtn.frame = NSRect(
                x: fieldX + fieldW - recheckW,
                y: y + floor((actualMetrics.hintRowH - inlineBtnH) / 2),
                width: recheckW,
                height: inlineBtnH
            )
            y += actualMetrics.hintRowH
        } else {
            sevenZZHintLabel.frame = NSRect(x: fieldX, y: y, width: fieldW, height: inlineBtnH)
        }

        if showValidationError {
            y += rowGap
            validationErrorLabel.frame = NSRect(x: fieldX, y: y, width: fieldW, height: actualMetrics.errorRowH)
        } else {
            validationErrorLabel.frame = NSRect(x: fieldX, y: y, width: fieldW, height: inlineBtnH)
        }

        okBtn.frame = NSRect(x: width - okW - 16, y: footerBottom, width: okW, height: btnH)
        cancelBtn.frame = NSRect(x: okBtn.frame.minX - cancelW - 8, y: footerBottom, width: cancelW, height: btnH)

        content.needsLayout = true
        content.needsDisplay = true
    }

    public func windowWillClose(_ notification: Notification) {
        announcementService.cancelPending(for: .fileTools)
    }

    @objc private func recheckSevenZZ() {
        ArchiveBrowseService.resetSevenZZToolCache()
        isSevenZZAvailable = sevenZZAvailabilityProvider()
        if isSevenZZAvailable {
            let availableMessage = GotooL10n.text(
                "fileTools.compress.sevenZZAvailableStatus",
                defaultValue: "7zz is now available."
            )
            sevenZZHintLabel.setAccessibleStatus(
                availableMessage,
                priority: .medium,
                channel: .fileTools,
                service: announcementService,
                element: window
            )
            updateDynamicControls(rebuildLoop: true, announceSevenZZ: false)
        } else {
            if needsSevenZZNotice {
                let stillMissingMessage = GotooL10n.text(
                    "fileTools.compress.sevenZZStillMissingStatus",
                    defaultValue: "7zz was not found. Install via Homebrew: brew install sevenzip"
                )
                sevenZZHintLabel.setAccessibleStatus(
                    stillMissingMessage,
                    priority: .high,
                    channel: .fileTools,
                    service: announcementService,
                    element: window
                )
            }
            updateDynamicControls(rebuildLoop: true, announceSevenZZ: false)
        }
    }

    private func showValidationError(
        _ message: String,
        field: ValidationErrorField,
        focusTarget: NSView,
        scrollTarget: NSView
    ) {
        validationErrorField = field
        lastValidationError = message
        passwordField.showsValidationError = (field == .password)
        customSplitField.showsValidationError = (field == .customSplit)
        validationErrorLabel.textColor = AppState.shared.resolvedTheme.danger
        validationErrorLabel.isHidden = false
        validationErrorLabel.toolTip = message
        validationErrorLabel.setAccessibleStatus(
            message,
            priority: .high,
            channel: .fileTools,
            service: announcementService,
            element: window
        )
        applyTextScale()
        formDocumentView.scrollToVisible(validationErrorLabel.frame.insetBy(dx: 0, dy: -6))
        formDocumentView.scrollToVisible(scrollTarget.frame.insetBy(dx: 0, dy: -8))
        if !focusTarget.isHiddenOrHasHiddenAncestor {
            window?.makeFirstResponder(focusTarget)
        }
    }

    private func clearValidationError() {
        validationErrorField = nil
        lastValidationError = nil
        passwordField.showsValidationError = false
        customSplitField.showsValidationError = false
        validationErrorLabel.stringValue = ""
        validationErrorLabel.toolTip = nil
        validationErrorLabel.isHidden = true
    }

    public override func cancelOperation(_ sender: Any?) {
        announcementService.cancelPending(for: .fileTools)
        window?.close()
    }

    @objc private func cancel() {
        announcementService.cancelPending(for: .fileTools)
        window?.close()
    }

    @objc private func confirm() {
        let format = selectedFormat
        let encryption = selectedEncryptionMethod
        let missingSevenZZ = needsSevenZZNotice
        let missingPassword = format.supportsEncryption && encryption != .none && passwordField.stringValue.isEmpty
        let invalidCustomSplit = format.supportsSplitVolumes && selectedSplitPreset == .custom && resolvedSplitVolumeSizeMB == nil

        if missingSevenZZ {
            let message = GotooL10n.text(
                "fileTools.compress.sevenZZMissingHint",
                defaultValue: "7Z and AES-256 require 7zz. Install via Homebrew: brew install sevenzip"
            )
            showValidationError(message, field: .sevenZZ, focusTarget: recheckSevenZZBtn, scrollTarget: recheckSevenZZBtn)
            return
        }
        if missingPassword {
            let message = GotooL10n.text(
                "fileTools.compress.error.passwordRequired",
                defaultValue: "Enter a password for encrypted archives."
            )
            showValidationError(message, field: .password, focusTarget: passwordField.textField, scrollTarget: passwordField)
            return
        }
        if invalidCustomSplit {
            let message = GotooL10n.text(
                "fileTools.compress.error.invalidCustomSplit",
                defaultValue: "Enter a custom split volume size between 1 and 1,048,576 MB."
            )
            showValidationError(message, field: .customSplit, focusTarget: customSplitField.textField, scrollTarget: customSplitField)
            return
        }

        clearValidationError()
        announcementService.cancelPending(for: .fileTools)
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = name.isEmpty ? "GotooArchive" : name
        let options = currentOptions
        let excludes = ignoreMetaCheck.isChecked ? [".DS_Store", "__MACOSX", "*/.DS_Store", ".git", "*/.git/*"] : []
        let pwd = options.isEncrypted && !passwordField.stringValue.isEmpty ? passwordField.stringValue : nil
        onConfirmOptions?(resolvedName, options, excludes, pwd)
        onConfirm?(resolvedName, options.format, excludes, pwd)
        window?.close()
    }
}

// MARK: - 5. 连接远程服务器窗口 (⇧⌘K)

@MainActor
public final class ConnectServerWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public var onConnect: ((ServerConnectionConfig, String?) -> Void)?
    public var onConnectWithSessionToken: ((ServerConnectionConfig, String?, String?) -> Void)?
    public var onExportDroplet: ((ServerConnectionConfig) -> Void)?
    public var onOpenTailscaleSettings: (() -> Void)?
    public var onUserDidMove: (() -> Void)?

    private let formCard = GotooCardView(frame: .zero)
    private let formScrollView = NSScrollView(frame: .zero)
    private let formDocumentView = FlippedView(frame: .zero)
    private let savedPopUp = GotooPopUpButton(frame: .zero)
    private let deleteServerBtn = GotooPillButton(title: GotooL10n.text("common.delete", defaultValue: "Delete"), style: .neutral)
    private let tailscalePopUp = GotooPopUpButton(frame: .zero)
    private let tailscaleSettingsBtn = GotooPillButton(
        title: GotooL10n.text("connectServer.tailscaleSettings", defaultValue: "Tailscale Settings"),
        style: .neutral,
        tooltip: GotooL10n.text("connectServer.tailscaleSettingsTooltip", defaultValue: "Open Tailscale and remote settings")
    )
    private let nameField = GotooCapsuleTextField(frame: .zero)
    private let groupField = GotooCapsuleTextField(frame: .zero)
    private let kindPopUp = GotooPopUpButton(frame: .zero)
    private let hostField = GotooCapsuleTextField(frame: .zero)
    private let portField = GotooCapsuleTextField(frame: .zero)
    private let userField = GotooCapsuleTextField(frame: .zero)
    private let passField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let pathField = GotooCapsuleTextField(frame: .zero)
    private let webURLField = GotooCapsuleTextField(frame: .zero)
    private let webRootPathField = GotooCapsuleTextField(frame: .zero)
    private let proxyJumpLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.proxyJumpLabel", defaultValue: "Jump Host"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let proxyJumpField = GotooCapsuleTextField(frame: .zero)
    private let s3PresetLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.s3PresetLabel", defaultValue: "S3 Provider"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let s3PresetPopUp = GotooPopUpButton(frame: .zero)
    private let s3RegionLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.s3RegionLabel", defaultValue: "Region"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let s3RegionField = GotooCapsuleTextField(frame: .zero)
    private let s3BucketLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.s3BucketLabel", defaultValue: "Bucket"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let s3BucketField = GotooCapsuleTextField(frame: .zero)
    private let s3SessionTokenLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.s3SessionTokenLabel", defaultValue: "Session Token"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let s3SessionTokenField = GotooCapsuleTextField(secure: true, frame: .zero)
    private let s3PathStyleCheck = GotooCheckBox(
        title: GotooL10n.text("connectServer.s3PathStyleCheck", defaultValue: "Use Path-Style Addressing"),
        isChecked: false
    )
    private let ftpTLSModeLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.ftpTLSModeLabel", defaultValue: "Encryption"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let ftpTLSModePopUp = GotooPopUpButton(frame: .zero)
    private let ftpDataModeLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.ftpDataModeLabel", defaultValue: "Data Mode"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let ftpDataModePopUp = GotooPopUpButton(frame: .zero)
    private let ftpTransferTypeLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.ftpTransferTypeLabel", defaultValue: "Transfer Type"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let ftpTransferTypePopUp = GotooPopUpButton(frame: .zero)
    private let ftpASCIIExtensionsLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.ftpASCIIExtensionsLabel", defaultValue: "ASCII Extensions"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let ftpASCIIExtensionsField = GotooCapsuleTextField(frame: .zero)
    private let ftpCharsetLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.ftpCharsetLabel", defaultValue: "Charset"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let ftpCharsetPopUp = GotooPopUpButton(frame: .zero)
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
    private let conflictPolicyLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.conflictPolicyLabel", defaultValue: "Conflict Policy"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let conflictPolicyPopUp = GotooPopUpButton(frame: .zero)
    private let metadataOverrideModeLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.metadataPolicyLabel", defaultValue: "Metadata Policy"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let metadataOverrideModePopUp = GotooPopUpButton(frame: .zero)
    private let preserveTimestampsLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.preserveTimestampsLabel", defaultValue: "Timestamps"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let preserveTimestampsSwitch = GotooToggleSwitch(isOn: true)
    private let preservePermissionsLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.preservePermissionsLabel", defaultValue: "Permissions"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let preservePermissionsSwitch = GotooToggleSwitch(isOn: true)
    private let uploadFileModeLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.uploadFileModeLabel", defaultValue: "Upload File Mode"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let uploadFileModeField = GotooCapsuleTextField(frame: .zero)
    private let uploadFolderModeLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.uploadFolderModeLabel", defaultValue: "Upload Folder Mode"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let uploadFolderModeField = GotooCapsuleTextField(frame: .zero)
    internal let advancedToggleBtn = GotooPillButton(
        title: GotooL10n.text("connectServer.advancedSectionTitle", defaultValue: "Advanced Connection"),
        symbol: "chevron.right",
        style: .ghost,
        tooltip: GotooL10n.text(
            "connectServer.advancedSectionTooltip",
            defaultValue: "Configure per-server connection limits, timeouts, keep-alive, and custom proxy"
        )
    )
    private let maxConcurrentLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.maxConcurrentLabel", defaultValue: "Max Connections"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let maxConcurrentField = GotooCapsuleTextField(frame: .zero)
    private let connectTimeoutLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.connectTimeoutLabel", defaultValue: "Connect Timeout"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let connectTimeoutField = GotooCapsuleTextField(frame: .zero)
    private let keepAliveLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.keepAliveLabel", defaultValue: "Keep-Alive"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let keepAliveField = GotooCapsuleTextField(frame: .zero)
    private let controlPersistLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.controlPersistLabel", defaultValue: "ControlPersist"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let controlPersistField = GotooCapsuleTextField(frame: .zero)
    private let proxyModeLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.proxyModeLabel", defaultValue: "Proxy"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let proxyModePopUp = GotooPopUpButton(frame: .zero)
    private let proxyHostLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.proxyHostLabel", defaultValue: "Proxy Host"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let proxyHostField = GotooCapsuleTextField(frame: .zero)
    private let proxyPortLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.proxyPortLabel", defaultValue: "Port"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let proxyPortField = GotooCapsuleTextField(frame: .zero)
    private let proxyUserLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.proxyUserLabel", defaultValue: "Proxy User"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let proxyUserField = GotooCapsuleTextField(frame: .zero)
    private let proxyPassLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.proxyPassLabel", defaultValue: "Proxy Password"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let proxyPassField = GotooCapsuleTextField(secure: true, frame: .zero)
    private var isAdvancedSectionExpanded = false
    internal let tlsCheck = GotooCheckBox(
        title: GotooL10n.text("connectServer.useTLS", defaultValue: "Use TLS / HTTPS"),
        isChecked: true
    )
    let allowInsecureTLSCheck = GotooCheckBox(
        title: GotooL10n.text("connectServer.allowInsecureTLS", defaultValue: "Allow Self-Signed Certificates"),
        isChecked: false
    )
    internal let tsSSHCheck = GotooCheckBox(
        title: GotooL10n.text("connectServer.useTailscaleSSH", defaultValue: "Use Tailscale SSH"),
        isChecked: false
    )
    internal let saveServerCheck = GotooCheckBox(
        title: GotooL10n.text("connectServer.saveToSavedServers", defaultValue: "Save to Saved Servers"),
        isChecked: true
    )

    private let sshKeyLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("connectServer.sshKeyLabel", defaultValue: "SSH Key"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let sshKeyPopUp = GotooPopUpButton(frame: .zero)
    private let sshPermLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(10.5), alignment: .left)
    internal let sshFixPermBtn = GotooPillButton(
        title: GotooL10n.text("connectServer.fixPermissions", defaultValue: "Fix Permissions"),
        style: .accent
    )
    let statusLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), alignment: .left)
    let testConnectionBtn = GotooPillButton(
        title: GotooL10n.text("connectServer.testConnection", defaultValue: "Test Connection"),
        style: .neutral,
        tooltip: GotooL10n.text("connectServer.testConnectionTooltip", defaultValue: "Probe server reachability and authentication")
    )
    let importBookmarksBtn = GotooPillButton(
        title: GotooL10n.text("connectServer.importBookmarksBtn", defaultValue: "Import Bookmarks…"),
        symbol: "square.and.arrow.down",
        style: .neutral,
        tooltip: GotooL10n.text(
            "connectServer.importBookmarksTip",
            defaultValue: "Import bookmarks from FileZilla, Cyberduck, Transmit, ForkLift, or ~/.ssh/config"
        )
    )
    internal let saveDropletBtn = GotooPillButton(
        title: GotooL10n.text("connectServer.saveAsDropletBtn", defaultValue: "Save as Droplet…"),
        symbol: "arrow.up.doc",
        style: .neutral,
        tooltip: GotooL10n.text(
            "connectServer.saveAsDropletTip",
            defaultValue: "Export a standalone macOS upload droplet app for Desktop or Dock"
        )
    )
    private let cancelBtn = GotooPillButton(title: GotooL10n.text("common.cancel", defaultValue: "Cancel"), style: .neutral)
    internal let saveServerBtn = GotooPillButton(
        title: GotooL10n.text("common.save", defaultValue: "Save"),
        style: .neutral
    )
    internal let connectBtn = GotooPillButton(title: GotooL10n.text("connectServer.connect", defaultValue: "Connect"), style: .accent)
    public var announcementService: AccessibilityAnnouncementService = .shared
    public private(set) var lastValidationError: String?

    public typealias ConnectionTestHandler =
        @Sendable (
            ServerConnectionConfig,
            String?,
            TailscaleDialRoute?,
            LocalMachineIdentitySnapshot?
        ) async -> Result<String, FileOpError>

    public typealias ConnectionTestWithSessionTokenHandler =
        @Sendable (
            ServerConnectionConfig,
            String?,
            String?,
            TailscaleDialRoute?,
            LocalMachineIdentitySnapshot?
        ) async -> Result<String, FileOpError>

    internal var connectionTesterForTesting: ConnectionTestHandler?
    internal var connectionTesterWithSessionTokenForTesting: ConnectionTestWithSessionTokenHandler?
    internal var hostKeyRecoveryRunnerForTesting: (@MainActor (SSHHostKeyMismatchInfo, NSWindow?, (() -> Void)?) async -> SSHHostKeyRecoveryOutcome)?

    private var savedServers: [ServerConnectionConfig] = []
    private var savedPopUpEntries: [ServerConnectionConfig?] = [nil]
    private var bookmarkImportController: BookmarkImportWindowController?
    private var tailscaleNodes: [TailscaleNode] = []
    private var editingServerID: UUID?
    private var editingDisabledSkipPresetKeys: [String] = []
    private var editingCustomSkipRules: [TransferSkipRule] = []
    private var sshCandidates: [NetworkService.SSHIdentityCandidate] = []
    private var selectedSSHKeyPath: String?
    private var activeTestTask: Task<Void, Never>?
    private var testGeneration: UInt64 = 0
    private var isTestingConnection = false
    private var isApplyingParsedURI = false
    private var headerTitleLabel: NSTextField?
    private var headerSubLabel: NSTextField?
    private var primaryRowLabels: [NSTextField] = []
    private var userRowLabel: NSTextField?
    private var passRowLabel: NSTextField?
    private var pathRowLabel: NSTextField?
    private var portLabel: NSTextField?
    private var formLabels: [NSTextField] = []
    private let savedDivider = HairlineView(frame: .zero)
    private let footerDivider = HairlineView(frame: .zero)
    internal var visibleScreenFrameOverrideForTesting: NSRect?
    internal var formScrollViewForTesting: NSScrollView { formScrollView }
    internal var hostTextFieldForTesting: NSTextField { hostField.textField }
    internal var savedPopUpForTesting: GotooPopUpButton { savedPopUp }
    internal var deleteServerBtnForTesting: GotooPillButton { deleteServerBtn }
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
        win.title = GotooL10n.text("connectServer.windowTitle", defaultValue: "Connect to Server")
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

    public override func preferredInitialFirstResponder() -> NSView? {
        hostField.textField
    }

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
        s3PresetLabel.textColor = theme.inkSecondary
        s3RegionLabel.textColor = theme.inkSecondary
        s3BucketLabel.textColor = theme.inkSecondary
        s3SessionTokenLabel.textColor = theme.inkSecondary
        ftpTLSModeLabel.textColor = theme.inkSecondary
        ftpDataModeLabel.textColor = theme.inkSecondary
        ftpTransferTypeLabel.textColor = theme.inkSecondary
        ftpASCIIExtensionsLabel.textColor = theme.inkSecondary
        ftpCharsetLabel.textColor = theme.inkSecondary
        skipModeLabel.textColor = theme.inkSecondary
        skipCustomLabel.textColor = theme.inkSecondary
        conflictPolicyLabel.textColor = theme.inkSecondary
        metadataOverrideModeLabel.textColor = theme.inkSecondary
        preserveTimestampsLabel.textColor = theme.inkSecondary
        preservePermissionsLabel.textColor = theme.inkSecondary
        uploadFileModeLabel.textColor = theme.inkSecondary
        uploadFolderModeLabel.textColor = theme.inkSecondary
        for label in [
            maxConcurrentLabel, connectTimeoutLabel, keepAliveLabel, controlPersistLabel,
            proxyModeLabel, proxyHostLabel, proxyPortLabel, proxyUserLabel, proxyPassLabel,
        ] {
            label.textColor = theme.inkSecondary
        }
        let dividerColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        savedDivider.lineColor = dividerColor
        footerDivider.lineColor = dividerColor
        for field in [
            nameField, groupField, hostField, portField, userField, passField, pathField, webURLField, webRootPathField, proxyJumpField,
            s3RegionField, s3BucketField, s3SessionTokenField, ftpASCIIExtensionsField, skipCustomField,
            uploadFileModeField, uploadFolderModeField,
            maxConcurrentField, connectTimeoutField, keepAliveField, controlPersistField,
            proxyHostField, proxyPortField, proxyUserField, proxyPassField,
        ] {
            field.applyTheme()
        }
        preserveTimestampsSwitch.applyTheme()
        preservePermissionsSwitch.applyTheme()
        formCard.needsDisplay = true
        updateSSHPermissionBadge(announce: false)
        if lastValidationError != nil {
            statusLabel.textColor = theme.danger
        } else {
            refreshLocalityStatusHint(announce: false)
        }
        applyTextScale()
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    public func applyTextScale() {
        guard let win = window, let content = win.contentView else { return }

        let titleFont = DesignTokens.fontTitle(15)
        let subFont = DesignTokens.fontSmall(11)
        let labelFont = DesignTokens.fontSmall(11.5)
        let permFont = DesignTokens.fontSmall(10.5)
        let statusFont = DesignTokens.fontSmall(11)
        let smallBtnFont = DesignTokens.fontSmall(11.5)
        let miniBtnFont = DesignTokens.fontMicro(10)
        let footerBtnFont = DesignTokens.fontMedium(11)

        headerTitleLabel?.font = titleFont
        headerSubLabel?.font = subFont
        for label in formLabels {
            label.font = labelFont
        }
        sshKeyLabel.font = labelFont
        proxyJumpLabel.font = labelFont
        s3PresetLabel.font = labelFont
        s3RegionLabel.font = labelFont
        s3BucketLabel.font = labelFont
        s3SessionTokenLabel.font = labelFont
        ftpTLSModeLabel.font = labelFont
        ftpDataModeLabel.font = labelFont
        ftpTransferTypeLabel.font = labelFont
        ftpASCIIExtensionsLabel.font = labelFont
        ftpCharsetLabel.font = labelFont
        skipModeLabel.font = labelFont
        skipCustomLabel.font = labelFont
        conflictPolicyLabel.font = labelFont
        metadataOverrideModeLabel.font = labelFont
        preserveTimestampsLabel.font = labelFont
        preservePermissionsLabel.font = labelFont
        uploadFileModeLabel.font = labelFont
        uploadFolderModeLabel.font = labelFont
        for label in [
            maxConcurrentLabel, connectTimeoutLabel, keepAliveLabel, controlPersistLabel,
            proxyModeLabel, proxyHostLabel, proxyPortLabel, proxyUserLabel, proxyPassLabel,
        ] {
            label.font = labelFont
        }
        sshPermLabel.font = permFont
        statusLabel.font = statusFont

        deleteServerBtn.font = smallBtnFont
        tailscaleSettingsBtn.font = smallBtnFont
        advancedToggleBtn.font = smallBtnFont
        sshFixPermBtn.font = miniBtnFont
        viewTranscriptBtn.font = footerBtnFont
        testConnectionBtn.font = footerBtnFont
        importBookmarksBtn.font = footerBtnFont
        saveDropletBtn.font = footerBtnFont
        cancelBtn.font = footerBtnFont
        saveServerBtn.font = footerBtnFont
        connectBtn.font = footerBtnFont

        for field in [
            nameField, groupField, hostField, portField, userField, passField, pathField, webURLField, webRootPathField, proxyJumpField,
            s3RegionField, s3BucketField, s3SessionTokenField, ftpASCIIExtensionsField, skipCustomField,
            uploadFileModeField, uploadFolderModeField,
            maxConcurrentField, connectTimeoutField, keepAliveField, controlPersistField,
            proxyHostField, proxyPortField, proxyUserField, proxyPassField,
        ] {
            field.applyTextScale()
        }
        uploadFileModeField.font = DesignTokens.fontMonoDigits(11.5)
        uploadFolderModeField.font = DesignTokens.fontMonoDigits(11.5)
        for popUp in [
            savedPopUp, tailscalePopUp, kindPopUp, sshKeyPopUp, s3PresetPopUp,
            ftpTLSModePopUp, ftpDataModePopUp, ftpTransferTypePopUp, ftpCharsetPopUp,
            skipModePopUp, conflictPolicyPopUp, metadataOverrideModePopUp, proxyModePopUp,
        ] {
            popUp.applyTextScale()
        }
        for check in [tlsCheck, allowInsecureTLSCheck, tsSSHCheck, s3PathStyleCheck, saveServerCheck] {
            check.applyTextScale()
        }

        let fieldH = GotooScaledSheetLayout.controlHeight(26)
        let checkH = max(
            GotooScaledSheetLayout.controlHeight(DesignTokens.minPointerTargetSize),
            max(
                ceil(tlsCheck.intrinsicContentSize.height),
                max(
                    ceil(tsSSHCheck.intrinsicContentSize.height),
                    max(
                        ceil(allowInsecureTLSCheck.intrinsicContentSize.height),
                        ceil(saveServerCheck.intrinsicContentSize.height)
                    )
                )
            )
        )
        let inlineBtnH = max(
            GotooScaledSheetLayout.controlHeight(DesignTokens.minPointerTargetSize),
            max(
                ceil(sshFixPermBtn.intrinsicContentSize.height),
                ceil(viewTranscriptBtn.intrinsicContentSize.height)
            )
        )
        let permLabelH = GotooScaledSheetLayout.singleLineHeight(for: permFont, minimum: GotooScaledSheetLayout.textHeight(18))
        let statusLabelH = GotooScaledSheetLayout.singleLineHeight(for: statusFont, minimum: GotooScaledSheetLayout.textHeight(18))
        let permRowH = max(inlineBtnH, permLabelH)
        let statusRowH = max(inlineBtnH, statusLabelH)
        let kindRowH = max(fieldH, checkH)
        let sshRowH = max(fieldH, checkH)
        let btnH = GotooScaledSheetLayout.controlHeight(28)

        let rowGap = GotooScaledSheetLayout.rowSpacing(10)
        let smallGap = GotooScaledSheetLayout.rowSpacing(6)
        let dividerGap = GotooScaledSheetLayout.rowSpacing(10)
        let docPadV = GotooScaledSheetLayout.rowSpacing(12)
        let footerBottom = GotooScaledSheetLayout.rowSpacing(11)
        let footerTop = GotooScaledSheetLayout.rowSpacing(11)

        let leftLabels =
            primaryRowLabels
            + [
                sshKeyLabel, proxyJumpLabel, s3PresetLabel, s3RegionLabel, s3BucketLabel, s3SessionTokenLabel,
                ftpTLSModeLabel, ftpDataModeLabel, ftpTransferTypeLabel, ftpASCIIExtensionsLabel, ftpCharsetLabel,
                skipModeLabel, skipCustomLabel, conflictPolicyLabel, metadataOverrideModeLabel,
                preserveTimestampsLabel, preservePermissionsLabel, uploadFileModeLabel, uploadFolderModeLabel,
                maxConcurrentLabel, connectTimeoutLabel, keepAliveLabel, controlPersistLabel,
                proxyModeLabel, proxyHostLabel, proxyUserLabel, proxyPassLabel,
            ]
        let labelW = GotooScaledSheetLayout.labelWidth(for: leftLabels, minimum: 76, padding: 6)
        let docPadL: CGFloat = 12
        let docPadR: CGFloat = 14
        let labelGap: CGFloat = 8
        let fieldX = docPadL + labelW + labelGap

        let sideActionW = max(
            GotooScaledSheetLayout.buttonWidth(for: deleteServerBtn, minimum: 88, extraPadding: 8),
            GotooScaledSheetLayout.buttonWidth(for: tailscaleSettingsBtn, minimum: 88, extraPadding: 8)
        )
        let fixBtnW = GotooScaledSheetLayout.buttonWidth(for: sshFixPermBtn, minimum: 88, extraPadding: 8)
        let transcriptBtnW = GotooScaledSheetLayout.buttonWidth(for: viewTranscriptBtn, minimum: 120, extraPadding: 8)
        let testW = GotooScaledSheetLayout.buttonWidth(for: testConnectionBtn, minimum: 92, extraPadding: 10)
        let importW = GotooScaledSheetLayout.buttonWidth(for: importBookmarksBtn, minimum: 136, extraPadding: 10)
        let dropletW = GotooScaledSheetLayout.buttonWidth(for: saveDropletBtn, minimum: 136, extraPadding: 10)
        let cancelW = GotooScaledSheetLayout.buttonWidth(for: cancelBtn, minimum: 82, extraPadding: 10)
        let saveW = GotooScaledSheetLayout.buttonWidth(for: saveServerBtn, minimum: 76, extraPadding: 10)
        let connectW = GotooScaledSheetLayout.buttonWidth(for: connectBtn, minimum: 84, extraPadding: 10)
        let footerRequiredW = 16 + testW + 8 + importW + 8 + dropletW + 16 + cancelW + 8 + saveW + 8 + connectW + 16

        let tlsW = max(ceil(tlsCheck.intrinsicContentSize.width), ceil(tsSSHCheck.intrinsicContentSize.width)) + 6
        let allowInsecureW = ceil(allowInsecureTLSCheck.intrinsicContentSize.width) + 6
        let saveServerW = ceil(saveServerCheck.intrinsicContentSize.width) + 6
        let portLblW = portLabel.map { ceil($0.intrinsicContentSize.width) + 4 } ?? GotooScaledSheetLayout.textHeight(32)
        let portFieldW = GotooScaledSheetLayout.textHeight(64)

        let kindMinW = GotooScaledSheetLayout.textHeight(180) + 10 + tlsW
        let hostMinW = GotooScaledSheetLayout.textHeight(180) + 8 + portLblW + 6 + portFieldW
        let savedMinW = GotooScaledSheetLayout.textHeight(200) + 10 + sideActionW
        let minFieldW = max(max(allowInsecureW, saveServerW), max(kindMinW, max(hostMinW, savedMinW)))
        let formRequiredW = 32 + fieldX + minFieldW + docPadR + 14
        let desiredW = max(GotooScaledSheetLayout.textHeight(516), max(footerRequiredW, formRequiredW))

        let visibleFrame = visibleScreenFrameOverrideForTesting ?? win.screen?.visibleFrame
        let widthBounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: 654),
            minSize: NSSize(width: 516, height: 420),
            screenVisibleFrame: visibleFrame
        )
        let useTwoRowFooter = widthBounded.width < footerRequiredW
        let footerHeight =
            useTwoRowFooter
            ? (footerBottom + btnH + smallGap + btnH + footerTop)
            : (footerBottom + btnH + footerTop)
        let headerInnerW = max(180, widthBounded.width - 40)
        let headerTitleH = GotooScaledSheetLayout.singleLineHeight(for: titleFont, minimum: GotooScaledSheetLayout.textHeight(20))
        let headerSubH = GotooScaledSheetLayout.wrappingTextHeight(
            for: headerSubLabel?.stringValue ?? "",
            font: subFont,
            width: headerInnerW,
            minimum: GotooScaledSheetLayout.singleLineHeight(for: subFont, minimum: 15)
        )
        let headerTopPad: CGFloat = 10
        let headerGap: CGFloat = 2
        let headerBottomPad: CGFloat = 10
        let headerAreaH = headerTopPad + headerTitleH + headerGap + headerSubH + headerBottomPad

        let selectedKind = kindPopUp.selectedCase(from: ServerProtocolKind.allCases) ?? .webdav
        let isS3Selected = (selectedKind == .s3)
        let isFTPSelected = (selectedKind == .ftp)
        let showFTPASCIIExtensions = isFTPSelected && (selectedFTPTransferType == .auto)
        let s3ExtraH: CGFloat = isS3Selected ? ((fieldH + rowGap) * 4 + checkH + smallGap) : 0
        let ftpExtraH: CGFloat = isFTPSelected ? ((fieldH + rowGap) * (showFTPASCIIExtensions ? 5 : 4)) : 0
        let isCustomMetadataSelected =
            (metadataOverrideModePopUp.selectedCase(from: ServerTransferMetadataOverrideMode.allCases) == .custom)
        let toggleRowH = max(fieldH, GotooScaledSheetLayout.controlHeight(DesignTokens.minPointerTargetSize))
        let metadataExtraH: CGFloat = isCustomMetadataSelected ? ((toggleRowH + smallGap) * 2 + (fieldH + rowGap) * 2) : 0
        let supportsKeepAlive = (selectedKind == .sftp || selectedKind == .ssh || selectedKind == .ftp)
        let supportsControlPersist = (selectedKind == .sftp || selectedKind == .ssh)
        let supportsCustomProxy = (selectedKind != .smb)
        let selectedProxyMode = proxyModePopUp.selectedCase(from: ServerProxyMode.allCases) ?? .none
        let showsProxyFields = supportsCustomProxy && selectedProxyMode != .none
        var advancedExtraH: CGFloat = inlineBtnH + smallGap
        if isAdvancedSectionExpanded {
            advancedExtraH += (fieldH + rowGap) * 2  // maxConcurrent + connectTimeout
            if supportsKeepAlive {
                advancedExtraH += fieldH + rowGap
            }
            if supportsControlPersist {
                advancedExtraH += fieldH + rowGap
            }
            if supportsCustomProxy {
                advancedExtraH += fieldH + rowGap  // proxyMode
                if showsProxyFields {
                    advancedExtraH += (fieldH + rowGap) * 3  // proxyHost+port, proxyUser, proxyPass
                }
            }
        }
        let docH =
            docPadV
            + fieldH + rowGap  // saved
            + fieldH + dividerGap + 1 + dividerGap  // tailscale + divider
            + fieldH + rowGap  // name
            + fieldH + rowGap  // group
            + kindRowH + rowGap  // protocol + tls / tsSSH
            + fieldH + rowGap  // host + port
            + fieldH + rowGap  // user
            + fieldH + rowGap  // pass
            + fieldH + rowGap  // path
            + fieldH + rowGap  // webURL
            + fieldH + rowGap  // webRootPath
            + s3ExtraH
            + ftpExtraH
            + sshRowH + smallGap  // sshKey / allowInsecureTLS
            + permRowH + rowGap  // sshPerm + fixBtn
            + fieldH + rowGap  // proxyJump
            + fieldH + rowGap  // skipMode
            + fieldH + rowGap  // skipCustom
            + fieldH + rowGap  // conflictPolicy
            + fieldH + smallGap  // metadataOverrideMode
            + metadataExtraH
            + advancedExtraH
            + checkH + smallGap  // saveServer
            + statusRowH  // status + transcriptBtn
            + docPadV

        let desiredH = max(654, headerAreaH + docH + 10 + footerHeight)
        let bounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: desiredH),
            minSize: NSSize(width: 516, height: 420),
            screenVisibleFrame: visibleFrame
        )

        GotooScaledSheetLayout.applyContentSize(bounded, to: win)

        let width = content.bounds.width
        let height = content.bounds.height

        let titleY = height - headerTopPad - headerTitleH
        headerTitleLabel?.frame = NSRect(x: 20, y: titleY, width: width - 40, height: headerTitleH)
        let subY = titleY - headerGap - headerSubH
        headerSubLabel?.frame = NSRect(x: 20, y: subY, width: width - 40, height: headerSubH)

        footerDivider.frame = NSRect(x: 0, y: footerHeight, width: width, height: DesignTokens.strokeHairline)
        let footerPadX: CGFloat = 16
        let footerBtnGap: CGFloat = 8
        if useTwoRowFooter {
            func fittedRowWidths(_ rawWidths: [CGFloat], availableWidth: CGFloat, spacing: CGFloat) -> [CGFloat] {
                guard !rawWidths.isEmpty else { return [] }
                let totalSpacing = spacing * CGFloat(max(0, rawWidths.count - 1))
                let maxContentWidth = max(
                    DesignTokens.minPointerTargetSize * CGFloat(rawWidths.count),
                    availableWidth - totalSpacing
                )
                let rawSum = rawWidths.reduce(0, +)
                guard rawSum > maxContentWidth, rawSum > 0 else { return rawWidths }
                let scale = maxContentWidth / rawSum
                var fitted = rawWidths.map { max(DesignTokens.minPointerTargetSize, floor($0 * scale)) }
                var overflow = fitted.reduce(0, +) - maxContentWidth
                if overflow > 0 {
                    for idx in fitted.indices.reversed() where overflow > 0 {
                        let reducible = max(0, fitted[idx] - DesignTokens.minPointerTargetSize)
                        let delta = min(reducible, overflow)
                        fitted[idx] -= delta
                        overflow -= delta
                    }
                }
                return fitted
            }

            let availableFooterRowW = max(
                DesignTokens.minPointerTargetSize * 3 + footerBtnGap * 2,
                width - footerPadX * 2
            )
            let upperFooterY = footerBottom + btnH + smallGap
            let upperWidths = fittedRowWidths(
                [testW, importW, dropletW],
                availableWidth: availableFooterRowW,
                spacing: footerBtnGap
            )
            testConnectionBtn.frame = NSRect(x: footerPadX, y: upperFooterY, width: upperWidths[0], height: btnH)
            importBookmarksBtn.frame = NSRect(
                x: testConnectionBtn.frame.maxX + footerBtnGap,
                y: upperFooterY,
                width: upperWidths[1],
                height: btnH
            )
            saveDropletBtn.frame = NSRect(
                x: importBookmarksBtn.frame.maxX + footerBtnGap,
                y: upperFooterY,
                width: upperWidths[2],
                height: btnH
            )

            let lowerWidths = fittedRowWidths(
                [cancelW, saveW, connectW],
                availableWidth: availableFooterRowW,
                spacing: footerBtnGap
            )
            connectBtn.frame = NSRect(
                x: width - footerPadX - lowerWidths[2],
                y: footerBottom,
                width: lowerWidths[2],
                height: btnH
            )
            saveServerBtn.frame = NSRect(
                x: connectBtn.frame.minX - footerBtnGap - lowerWidths[1],
                y: footerBottom,
                width: lowerWidths[1],
                height: btnH
            )
            cancelBtn.frame = NSRect(
                x: saveServerBtn.frame.minX - footerBtnGap - lowerWidths[0],
                y: footerBottom,
                width: lowerWidths[0],
                height: btnH
            )
        } else {
            testConnectionBtn.frame = NSRect(x: footerPadX, y: footerBottom, width: testW, height: btnH)
            importBookmarksBtn.frame = NSRect(
                x: testConnectionBtn.frame.maxX + footerBtnGap,
                y: footerBottom,
                width: importW,
                height: btnH
            )
            saveDropletBtn.frame = NSRect(
                x: importBookmarksBtn.frame.maxX + footerBtnGap,
                y: footerBottom,
                width: dropletW,
                height: btnH
            )
            connectBtn.frame = NSRect(x: width - footerPadX - connectW, y: footerBottom, width: connectW, height: btnH)
            saveServerBtn.frame = NSRect(
                x: connectBtn.frame.minX - footerBtnGap - saveW,
                y: footerBottom,
                width: saveW,
                height: btnH
            )
            cancelBtn.frame = NSRect(
                x: saveServerBtn.frame.minX - footerBtnGap - cancelW,
                y: footerBottom,
                width: cancelW,
                height: btnH
            )
        }

        let cardBottomY = footerHeight + 8
        let cardTopY = subY - headerBottomPad
        let cardH = max(120, cardTopY - cardBottomY)
        formCard.frame = NSRect(x: 16, y: cardBottomY, width: width - 32, height: cardH)
        formScrollView.frame = formCard.frame.insetBy(dx: 1, dy: 1)

        let docW = max(240, formScrollView.contentSize.width)
        let finalDocH = max(docH, formScrollView.contentSize.height)
        formDocumentView.frame = NSRect(x: 0, y: 0, width: docW, height: finalDocH)

        let fieldW = max(160, docW - fieldX - docPadR)
        var y = docPadV

        func placePrimaryRow(index: Int, control: NSView, controlWidth: CGFloat, rowHeight: CGFloat = fieldH) {
            let controlY = y + floor((rowHeight - fieldH) / 2)
            if let lbl = primaryRowLabels[safe: index] {
                lbl.frame = NSRect(x: docPadL, y: controlY, width: labelW, height: fieldH)
            }
            control.frame = NSRect(x: fieldX, y: controlY, width: controlWidth, height: fieldH)
        }

        // 0. Saved config + delete
        let savedPopW = max(120, fieldW - sideActionW - 10)
        placePrimaryRow(index: 0, control: savedPopUp, controlWidth: savedPopW)
        deleteServerBtn.frame = NSRect(x: fieldX + fieldW - sideActionW, y: y, width: sideActionW, height: fieldH)
        y += fieldH + rowGap

        // 1. Tailscale + settings
        placePrimaryRow(index: 1, control: tailscalePopUp, controlWidth: savedPopW)
        tailscaleSettingsBtn.frame = NSRect(x: fieldX + fieldW - sideActionW, y: y, width: sideActionW, height: fieldH)
        y += fieldH + dividerGap

        savedDivider.frame = NSRect(x: docPadL, y: y, width: max(40, docW - docPadL - docPadR), height: DesignTokens.strokeHairline)
        y += 1 + dividerGap

        // 2. Name
        placePrimaryRow(index: 2, control: nameField, controlWidth: fieldW)
        y += fieldH + rowGap

        // 3. Group
        placePrimaryRow(index: 3, control: groupField, controlWidth: fieldW)
        y += fieldH + rowGap

        // 4. Protocol + TLS / Tailscale SSH checkboxes
        let effectiveTlsW = min(tlsW, max(110, fieldW - 120))
        let kindPopW = max(110, fieldW - effectiveTlsW - 10)
        placePrimaryRow(index: 4, control: kindPopUp, controlWidth: kindPopW, rowHeight: kindRowH)
        let checkY = y + floor((kindRowH - checkH) / 2)
        let checkX = fieldX + kindPopW + 10
        tlsCheck.frame = NSRect(x: checkX, y: checkY, width: effectiveTlsW, height: checkH)
        tsSSHCheck.frame = NSRect(x: checkX, y: checkY, width: effectiveTlsW, height: checkH)
        y += kindRowH + rowGap

        // 5. Host + Port
        let hostW = max(110, fieldW - portLblW - portFieldW - 14)
        placePrimaryRow(index: 5, control: hostField, controlWidth: hostW)
        let portLblX = fieldX + hostW + 8
        portLabel?.frame = NSRect(x: portLblX, y: y, width: portLblW, height: fieldH)
        portField.frame = NSRect(x: portLblX + portLblW + 6, y: y, width: portFieldW, height: fieldH)
        y += fieldH + rowGap

        // 6. Username
        placePrimaryRow(index: 6, control: userField, controlWidth: fieldW)
        y += fieldH + rowGap

        // 7. Password
        placePrimaryRow(index: 7, control: passField, controlWidth: fieldW)
        y += fieldH + rowGap

        // 8. Base path
        placePrimaryRow(index: 8, control: pathField, controlWidth: fieldW)
        y += fieldH + rowGap

        // 9. Web URL
        placePrimaryRow(index: 9, control: webURLField, controlWidth: fieldW)
        y += fieldH + rowGap

        // 10. Web Root Path
        placePrimaryRow(index: 10, control: webRootPathField, controlWidth: fieldW)
        y += fieldH + rowGap

        if isS3Selected {
            s3PresetLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
            s3PresetPopUp.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
            y += fieldH + rowGap

            s3RegionLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
            s3RegionField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
            y += fieldH + rowGap

            s3BucketLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
            s3BucketField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
            y += fieldH + rowGap

            s3SessionTokenLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
            s3SessionTokenField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
            y += fieldH + rowGap

            let pathStyleW = ceil(s3PathStyleCheck.intrinsicContentSize.width) + 6
            s3PathStyleCheck.frame = NSRect(x: fieldX, y: y, width: min(fieldW, max(pathStyleW, 200)), height: checkH)
            y += checkH + smallGap
        }

        if isFTPSelected {
            ftpTLSModeLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
            ftpTLSModePopUp.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
            y += fieldH + rowGap

            ftpDataModeLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
            ftpDataModePopUp.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
            y += fieldH + rowGap

            ftpTransferTypeLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
            ftpTransferTypePopUp.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
            y += fieldH + rowGap

            if showFTPASCIIExtensions {
                ftpASCIIExtensionsLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
                ftpASCIIExtensionsField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
                y += fieldH + rowGap
            }

            ftpCharsetLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
            ftpCharsetPopUp.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
            y += fieldH + rowGap
        }

        // 11. SSH key / Allow insecure TLS
        let sshControlY = y + floor((sshRowH - fieldH) / 2)
        sshKeyLabel.frame = NSRect(x: docPadL, y: sshControlY, width: labelW, height: fieldH)
        sshKeyPopUp.frame = NSRect(x: fieldX, y: sshControlY, width: fieldW, height: fieldH)
        let allowY = y + floor((sshRowH - checkH) / 2)
        allowInsecureTLSCheck.frame = NSRect(x: fieldX, y: allowY, width: min(fieldW, max(allowInsecureW, 180)), height: checkH)
        y += sshRowH + smallGap

        // 10. SSH permissions status + fix button
        let permLabelW = max(100, fieldW - fixBtnW - 10)
        sshPermLabel.frame = NSRect(x: fieldX, y: y + floor((permRowH - permLabelH) / 2), width: permLabelW, height: permLabelH)
        sshFixPermBtn.frame = NSRect(x: fieldX + fieldW - fixBtnW, y: y + floor((permRowH - inlineBtnH) / 2), width: fixBtnW, height: inlineBtnH)
        y += permRowH + rowGap

        // 11. ProxyJump
        proxyJumpLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        proxyJumpField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
        y += fieldH + rowGap

        // 12. Skip mode
        skipModeLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        skipModePopUp.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
        y += fieldH + rowGap

        // 13. Extra skip
        skipCustomLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        skipCustomField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
        y += fieldH + rowGap

        // 14. Conflict policy override
        conflictPolicyLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        conflictPolicyPopUp.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
        y += fieldH + rowGap

        // 15. Transfer metadata policy override
        metadataOverrideModeLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        metadataOverrideModePopUp.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
        y += fieldH + smallGap

        if isCustomMetadataSelected {
            let switchSize = preserveTimestampsSwitch.intrinsicContentSize
            let switchOffsetY = floor((toggleRowH - switchSize.height) / 2)
            preserveTimestampsLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: toggleRowH)
            preserveTimestampsSwitch.frame = NSRect(x: fieldX, y: y + switchOffsetY, width: switchSize.width, height: switchSize.height)
            y += toggleRowH + smallGap

            preservePermissionsLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: toggleRowH)
            preservePermissionsSwitch.frame = NSRect(x: fieldX, y: y + switchOffsetY, width: switchSize.width, height: switchSize.height)
            y += toggleRowH + smallGap

            uploadFileModeLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
            uploadFileModeField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
            y += fieldH + rowGap

            uploadFolderModeLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
            uploadFolderModeField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
            y += fieldH + rowGap
        }

        // 16. Collapsible Advanced Connection section
        let advBtnW = min(fieldW, max(160, GotooScaledSheetLayout.buttonWidth(for: advancedToggleBtn, minimum: 160, extraPadding: 12)))
        advancedToggleBtn.frame = NSRect(x: fieldX, y: y, width: advBtnW, height: inlineBtnH)
        y += inlineBtnH + smallGap
        if isAdvancedSectionExpanded {
            maxConcurrentLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
            maxConcurrentField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
            y += fieldH + rowGap

            connectTimeoutLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
            connectTimeoutField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
            y += fieldH + rowGap

            if supportsKeepAlive {
                keepAliveLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
                keepAliveField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
                y += fieldH + rowGap
            }
            if supportsControlPersist {
                controlPersistLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
                controlPersistField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
                y += fieldH + rowGap
            }
            if supportsCustomProxy {
                proxyModeLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
                proxyModePopUp.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
                y += fieldH + rowGap

                if showsProxyFields {
                    let proxyPortLblW = ceil(proxyPortLabel.intrinsicContentSize.width) + 4
                    let proxyHostW = max(110, fieldW - proxyPortLblW - portFieldW - 14)
                    proxyHostLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
                    proxyHostField.frame = NSRect(x: fieldX, y: y, width: proxyHostW, height: fieldH)
                    let proxyPortLblX = fieldX + proxyHostW + 8
                    proxyPortLabel.frame = NSRect(x: proxyPortLblX, y: y, width: proxyPortLblW, height: fieldH)
                    proxyPortField.frame = NSRect(x: proxyPortLblX + proxyPortLblW + 6, y: y, width: portFieldW, height: fieldH)
                    y += fieldH + rowGap

                    proxyUserLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
                    proxyUserField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
                    y += fieldH + rowGap

                    proxyPassLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
                    proxyPassField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
                    y += fieldH + rowGap
                }
            }
        }

        // 17. Save to Saved Servers
        saveServerCheck.frame = NSRect(x: fieldX, y: y, width: min(fieldW, max(saveServerW, 180)), height: checkH)
        y += checkH + smallGap

        // 15. Status + View Transcript button
        let statusLabelW = max(100, fieldW - transcriptBtnW - 10)
        statusLabel.frame = NSRect(x: fieldX, y: y + floor((statusRowH - statusLabelH) / 2), width: statusLabelW, height: statusLabelH)
        viewTranscriptBtn.frame = NSRect(
            x: fieldX + fieldW - transcriptBtnW,
            y: y + floor((statusRowH - inlineBtnH) / 2),
            width: transcriptBtnW,
            height: inlineBtnH
        )

        content.needsLayout = true
        content.needsDisplay = true
    }

    public func windowDidMove(_ notification: Notification) {
        onUserDidMove?()
    }

    public func windowWillClose(_ notification: Notification) {
        cancelActiveTestTask()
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

        let headerTitle = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("connectServer.headerTitle", defaultValue: "Connect to Remote Server"),
            font: DesignTokens.fontTitle(15),
            alignment: .left
        )
        headerTitle.textColor = theme.inkPrimary
        headerTitleLabel = headerTitle
        content.addSubview(headerTitle)

        let headerSub = NSTextField(
            wrappingLabelWithString: GotooL10n.text(
                "connectServer.headerSubtitle",
                defaultValue: "Supports WebDAV, SFTP, SSH, SMB, FTP, and Tailscale nodes. Credentials are stored securely."
            )
        )
        headerSub.font = DesignTokens.fontSmall(11)
        headerSub.textColor = theme.inkTertiary
        headerSub.alignment = .left
        headerSubLabel = headerSub
        content.addSubview(headerSub)

        formCard.showsShadow = false
        content.addSubview(formCard)

        formScrollView.drawsBackground = false
        formScrollView.borderType = .noBorder
        formScrollView.hasVerticalScroller = true
        formScrollView.hasHorizontalScroller = false
        formScrollView.autohidesScrollers = true
        formScrollView.documentView = formDocumentView
        content.addSubview(formScrollView)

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

        nameField.placeholderString = GotooL10n.text("connectServer.namePlaceholder", defaultValue: "e.g. Production Server")
        groupField.placeholderString = GotooL10n.text("connectServer.groupPlaceholder", defaultValue: "Optional, e.g. Production / EU")
        hostField.placeholderString = GotooL10n.text(
            "connectServer.hostPlaceholder",
            defaultValue: "files.example.com or sftp://user@host/path"
        )
        portField.stringValue = "443"
        userField.placeholderString = GotooL10n.text(
            "connectServer.usernamePlaceholder",
            defaultValue: "e.g. root or ubuntu"
        )
        passField.placeholderString = GotooL10n.text(
            "connectServer.passwordPlaceholder",
            defaultValue: "Optional (leave empty when using SSH key)"
        )
        pathField.stringValue = "/"
        pathField.placeholderString = GotooL10n.text(
            "connectServer.basePathPlaceholder",
            defaultValue: "e.g. / or /srv/data"
        )
        webURLField.placeholderString = GotooL10n.text(
            "connectServer.webURLPlaceholder",
            defaultValue: "Optional, e.g. https://cdn.example.com"
        )
        webRootPathField.placeholderString = GotooL10n.text(
            "connectServer.webRootPathPlaceholder",
            defaultValue: "Optional, defaults to Base Path (e.g. /var/www)"
        )
        proxyJumpField.placeholderString = GotooL10n.text(
            "connectServer.proxyJumpPlaceholder",
            defaultValue: "Optional, e.g. bastion or user@jump:22"
        )
        s3PresetPopUp.setCases(S3ProviderPreset.allCases, selected: .custom, title: \.localizedTitle)
        s3PresetPopUp.onSelect = { [weak self] _, _ in self?.s3PresetChanged() }
        s3RegionField.placeholderString = GotooL10n.text("connectServer.s3RegionPlaceholder", defaultValue: "e.g. us-east-1 or auto")
        s3RegionField.stringValue = "us-east-1"
        s3BucketField.placeholderString = GotooL10n.text(
            "connectServer.s3BucketPlaceholder",
            defaultValue: "Optional (leave empty to list buckets)"
        )
        s3SessionTokenField.placeholderString = GotooL10n.text(
            "connectServer.s3SessionTokenPlaceholder",
            defaultValue: "Optional STS temporary session token"
        )
        ftpTLSModePopUp.setCases(FTPTLSMode.allCases, selected: .plain, title: \.localizedTitle)
        ftpTLSModePopUp.toolTip = GotooL10n.text(
            "connectServer.ftpTLSModeTip",
            defaultValue: "Choose Plain FTP, Explicit FTPS (AUTH TLS), or Implicit FTPS independently of the port number"
        )
        ftpTLSModePopUp.onSelect = { [weak self] _, _ in self?.updateProtocolControls() }
        ftpDataModePopUp.setCases(FTPDataMode.allCases, selected: .passive, title: \.localizedTitle)
        ftpDataModePopUp.toolTip = GotooL10n.text(
            "connectServer.ftpDataModeTip",
            defaultValue: "Choose Passive (EPSV/PASV), IPv4 PASV fallback (--disable-epsv), or Active (PORT) mode"
        )
        ftpTransferTypePopUp.setCases(FTPTransferType.allCases, selected: .binary, title: \.localizedTitle)
        ftpTransferTypePopUp.toolTip = GotooL10n.text(
            "connectServer.ftpTransferTypeTip",
            defaultValue: "Choose Binary, ASCII text conversion, or Auto by file extension"
        )
        ftpTransferTypePopUp.onSelect = { [weak self] _, _ in self?.updateProtocolControls() }
        ftpASCIIExtensionsField.stringValue = ServerConnectionConfig.defaultFTPASCIIExtensions.joined(separator: ", ")
        ftpASCIIExtensionsField.placeholderString = GotooL10n.text(
            "connectServer.ftpASCIIExtensionsPlaceholder",
            defaultValue: "e.g. txt, csv, html, sh, py"
        )
        ftpASCIIExtensionsField.toolTip = GotooL10n.text(
            "connectServer.ftpASCIIExtensionsTip",
            defaultValue: "Comma-separated file extensions transferred in ASCII mode when Transfer Type is Auto"
        )
        ftpCharsetPopUp.setCases(FTPCharacterEncoding.allCases, selected: .utf8, title: \.localizedTitle)
        ftpCharsetPopUp.toolTip = GotooL10n.text(
            "connectServer.ftpCharsetTip",
            defaultValue: "Character encoding used by the FTP server for filenames and path commands"
        )
        skipModePopUp.setCases(ServerSkipRuleOverrideMode.allCases, selected: .inherit, title: \.localizedTitle)
        skipModePopUp.onSelect = { [weak self] _, _ in self?.updateSkipOverrideControls() }
        skipCustomField.placeholderString = GotooL10n.text(
            "connectServer.customSkipPlaceholder",
            defaultValue: "Optional server glob patterns, e.g. *.log, .env"
        )
        let conflictTitles =
            [GotooL10n.text("connectServer.conflictPolicy.useGlobalDefault", defaultValue: "Use Global Default")]
            + ConflictPolicyOption.allCases.map(\.localizedTitle)
        conflictPolicyPopUp.setItems(conflictTitles, selectedIndex: 0)
        metadataOverrideModePopUp.setCases(ServerTransferMetadataOverrideMode.allCases, selected: .inherit, title: \.localizedTitle)
        metadataOverrideModePopUp.onSelect = { [weak self] _, _ in self?.updateMetadataOverrideControls() }
        uploadFileModeField.font = DesignTokens.fontMonoDigits(11.5)
        uploadFileModeField.placeholderString = GotooL10n.text(
            "connectServer.uploadFileModePlaceholder",
            defaultValue: "Optional octal mode, e.g. 0644"
        )
        uploadFolderModeField.font = DesignTokens.fontMonoDigits(11.5)
        uploadFolderModeField.placeholderString = GotooL10n.text(
            "connectServer.uploadFolderModePlaceholder",
            defaultValue: "Optional octal mode, e.g. 0755"
        )

        advancedToggleBtn.target = self
        advancedToggleBtn.action = #selector(toggleAdvancedSectionClicked)
        maxConcurrentField.placeholderString = GotooL10n.text(
            "connectServer.maxConcurrentPlaceholder",
            defaultValue: "Default (1–16)"
        )
        connectTimeoutField.placeholderString = GotooL10n.text(
            "connectServer.connectTimeoutPlaceholder",
            defaultValue: "Default (seconds, 1–300)"
        )
        keepAliveField.placeholderString = GotooL10n.text(
            "connectServer.keepAlivePlaceholder",
            defaultValue: "Default (seconds, 0 = off)"
        )
        controlPersistField.placeholderString = GotooL10n.text(
            "connectServer.controlPersistPlaceholder",
            defaultValue: "Default (300s, 10–3600)"
        )
        proxyModePopUp.setCases(ServerProxyMode.allCases, selected: .none, title: \.localizedTitle)
        proxyModePopUp.onSelect = { [weak self] _, _ in self?.proxyModeChanged() }
        proxyHostField.placeholderString = GotooL10n.text(
            "connectServer.proxyHostPlaceholder",
            defaultValue: "e.g. proxy.corp.internal"
        )
        proxyPortField.placeholderString = "8080"
        proxyUserField.placeholderString = GotooL10n.text(
            "connectServer.proxyUserPlaceholder",
            defaultValue: "Optional proxy username"
        )
        proxyPassField.placeholderString = GotooL10n.text(
            "connectServer.proxyPassPlaceholder",
            defaultValue: "Optional (stored in Keychain)"
        )

        hostField.onTextChanged = { [weak self] text in
            guard let self else { return }
            if !self.isApplyingParsedURI, self.applyRemoteURI(text) {
                return
            }
            self.refreshLocalityStatusHint()
        }
        portField.onTextChanged = { [weak self] _ in self?.refreshLocalityStatusHint() }
        proxyJumpField.onTextChanged = { [weak self] _ in self?.refreshLocalityStatusHint() }

        savedDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        formDocumentView.addSubview(savedDivider)

        let rows: [(String, NSView)] = [
            (GotooL10n.text("connectServer.savedConfigLabel", defaultValue: "Saved"), savedPopUp),
            ("Tailscale", tailscalePopUp),
            (GotooL10n.text("connectServer.nameLabel", defaultValue: "Name"), nameField),
            (GotooL10n.text("connectServer.groupLabel", defaultValue: "Group"), groupField),
            (GotooL10n.text("connectServer.protocolLabel", defaultValue: "Protocol"), kindPopUp),
            (GotooL10n.text("connectServer.hostLabel", defaultValue: "Host"), hostField),
            (GotooL10n.text("connectServer.usernameLabel", defaultValue: "Username"), userField),
            (GotooL10n.text("connectServer.passwordLabel", defaultValue: "Password"), passField),
            (GotooL10n.text("connectServer.basePathLabel", defaultValue: "Base Path"), pathField),
            (GotooL10n.text("connectServer.webURLLabel", defaultValue: "Web URL"), webURLField),
            (GotooL10n.text("connectServer.webRootPathLabel", defaultValue: "Web Root Path"), webRootPathField),
        ]
        primaryRowLabels.removeAll()
        for (title, control) in rows {
            let l = NSTextField.gotooOpticallyCenteredLabel(title, font: DesignTokens.fontSmall(11.5), alignment: .right)
            l.textColor = theme.inkSecondary
            primaryRowLabels.append(l)
            formLabels.append(l)
            formDocumentView.addSubview(l)

            if control === userField {
                userRowLabel = l
            } else if control === passField {
                passRowLabel = l
            } else if control === pathField {
                pathRowLabel = l
            }

            GotooAccessibilityHelpers.associateLabel(l, with: control, fallbackLabel: title)
            formDocumentView.addSubview(control)
        }

        let portLbl = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("connectServer.portLabel", defaultValue: "Port"),
            font: DesignTokens.fontSmall(11.5),
            alignment: .right
        )
        portLbl.textColor = theme.inkSecondary
        portLabel = portLbl
        formLabels.append(portLbl)
        formDocumentView.addSubview(portLbl)

        GotooAccessibilityHelpers.associateLabel(portLbl, with: portField)
        formDocumentView.addSubview(portField)

        formDocumentView.addSubview(deleteServerBtn)
        formDocumentView.addSubview(tailscaleSettingsBtn)

        formDocumentView.addSubview(tlsCheck)

        tsSSHCheck.isHidden = true
        formDocumentView.addSubview(tsSSHCheck)

        sshKeyLabel.textColor = theme.inkSecondary
        formDocumentView.addSubview(sshKeyLabel)
        GotooAccessibilityHelpers.associateLabel(sshKeyLabel, with: sshKeyPopUp)
        formDocumentView.addSubview(sshKeyPopUp)

        allowInsecureTLSCheck.isHidden = true
        formDocumentView.addSubview(allowInsecureTLSCheck)

        formDocumentView.addSubview(sshPermLabel)
        formDocumentView.addSubview(sshFixPermBtn)

        proxyJumpLabel.textColor = theme.inkSecondary
        formDocumentView.addSubview(proxyJumpLabel)
        GotooAccessibilityHelpers.associateLabel(proxyJumpLabel, with: proxyJumpField)
        formDocumentView.addSubview(proxyJumpField)

        for (lbl, ctrl) in [
            (s3PresetLabel, s3PresetPopUp as NSView),
            (s3RegionLabel, s3RegionField as NSView),
            (s3BucketLabel, s3BucketField as NSView),
            (s3SessionTokenLabel, s3SessionTokenField as NSView),
        ] {
            lbl.textColor = theme.inkSecondary
            lbl.isHidden = true
            ctrl.isHidden = true
            formDocumentView.addSubview(lbl)
            GotooAccessibilityHelpers.associateLabel(lbl, with: ctrl)
            formDocumentView.addSubview(ctrl)
        }
        s3PathStyleCheck.isHidden = true
        formDocumentView.addSubview(s3PathStyleCheck)

        for (lbl, ctrl) in [
            (ftpTLSModeLabel, ftpTLSModePopUp as NSView),
            (ftpDataModeLabel, ftpDataModePopUp as NSView),
            (ftpTransferTypeLabel, ftpTransferTypePopUp as NSView),
            (ftpASCIIExtensionsLabel, ftpASCIIExtensionsField as NSView),
            (ftpCharsetLabel, ftpCharsetPopUp as NSView),
        ] {
            lbl.textColor = theme.inkSecondary
            lbl.isHidden = true
            ctrl.isHidden = true
            formDocumentView.addSubview(lbl)
            GotooAccessibilityHelpers.associateLabel(lbl, with: ctrl)
            formDocumentView.addSubview(ctrl)
        }

        skipModeLabel.textColor = theme.inkSecondary
        formDocumentView.addSubview(skipModeLabel)
        GotooAccessibilityHelpers.associateLabel(skipModeLabel, with: skipModePopUp)
        formDocumentView.addSubview(skipModePopUp)

        skipCustomLabel.textColor = theme.inkSecondary
        formDocumentView.addSubview(skipCustomLabel)
        GotooAccessibilityHelpers.associateLabel(skipCustomLabel, with: skipCustomField)
        formDocumentView.addSubview(skipCustomField)

        conflictPolicyLabel.textColor = theme.inkSecondary
        formDocumentView.addSubview(conflictPolicyLabel)
        GotooAccessibilityHelpers.associateLabel(conflictPolicyLabel, with: conflictPolicyPopUp)
        formDocumentView.addSubview(conflictPolicyPopUp)

        metadataOverrideModeLabel.textColor = theme.inkSecondary
        formDocumentView.addSubview(metadataOverrideModeLabel)
        GotooAccessibilityHelpers.associateLabel(metadataOverrideModeLabel, with: metadataOverrideModePopUp)
        formDocumentView.addSubview(metadataOverrideModePopUp)

        for (lbl, ctrl) in [
            (preserveTimestampsLabel, preserveTimestampsSwitch as NSView),
            (preservePermissionsLabel, preservePermissionsSwitch as NSView),
            (uploadFileModeLabel, uploadFileModeField as NSView),
            (uploadFolderModeLabel, uploadFolderModeField as NSView),
        ] {
            lbl.textColor = theme.inkSecondary
            lbl.isHidden = true
            ctrl.isHidden = true
            formDocumentView.addSubview(lbl)
            GotooAccessibilityHelpers.associateLabel(lbl, with: ctrl)
            formDocumentView.addSubview(ctrl)
        }

        formDocumentView.addSubview(advancedToggleBtn)
        for (lbl, ctrl) in [
            (maxConcurrentLabel, maxConcurrentField as NSView),
            (connectTimeoutLabel, connectTimeoutField as NSView),
            (keepAliveLabel, keepAliveField as NSView),
            (controlPersistLabel, controlPersistField as NSView),
            (proxyModeLabel, proxyModePopUp as NSView),
            (proxyHostLabel, proxyHostField as NSView),
            (proxyPortLabel, proxyPortField as NSView),
            (proxyUserLabel, proxyUserField as NSView),
            (proxyPassLabel, proxyPassField as NSView),
        ] {
            lbl.textColor = theme.inkSecondary
            lbl.isHidden = true
            ctrl.isHidden = true
            formDocumentView.addSubview(lbl)
            GotooAccessibilityHelpers.associateLabel(lbl, with: ctrl)
            formDocumentView.addSubview(ctrl)
        }

        formDocumentView.addSubview(saveServerCheck)

        statusLabel.textColor = theme.inkSecondary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.isHidden = true
        formDocumentView.addSubview(statusLabel)

        viewTranscriptBtn.target = self
        viewTranscriptBtn.action = #selector(viewTranscriptClicked)
        viewTranscriptBtn.isHidden = true
        formDocumentView.addSubview(viewTranscriptBtn)

        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        content.addSubview(footerDivider)

        testConnectionBtn.target = self
        testConnectionBtn.action = #selector(testConnectionClicked)

        importBookmarksBtn.target = self
        importBookmarksBtn.action = #selector(openImportBookmarksClicked)

        saveDropletBtn.target = self
        saveDropletBtn.action = #selector(saveAsDropletClicked)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        saveServerBtn.target = self
        saveServerBtn.action = #selector(saveServerClicked)
        connectBtn.target = self
        connectBtn.action = #selector(connect)
        connectBtn.keyEquivalent = "\r"
        content.addSubview(testConnectionBtn)
        content.addSubview(importBookmarksBtn)
        content.addSubview(saveDropletBtn)
        content.addSubview(cancelBtn)
        content.addSubview(saveServerBtn)
        content.addSubview(connectBtn)
    }

    internal func setSSHKeyPathForTesting(_ path: String?) {
        selectedSSHKeyPath = path
        updateSSHPermissionBadge(announce: false)
    }

    internal func showStatusForTesting(_ message: String, isError: Bool) {
        let theme = AppState.shared.resolvedTheme
        showStatus(message, color: isError ? theme.danger : theme.inkSecondary, isError: isError)
    }

    public func selectProtocol(_ kind: ServerProtocolKind) {
        kindPopUp.selectCase(kind, in: ServerProtocolKind.allCases)
        kindChanged()
    }

    @discardableResult
    public func applyRemoteURI(_ rawInput: String) -> Bool {
        guard let result = RemoteURIParser.parseIfRemoteURI(rawInput),
            case .success(let parsed) = result
        else {
            return false
        }
        applyParsedRemoteURI(parsed)
        return true
    }

    public func prefill(
        from parsed: ParsedRemoteURI,
        saveToSavedServers: Bool = false,
        statusMessage: String? = nil
    ) {
        cancelActiveTestTask()
        applyParsedRemoteURI(parsed)
        saveServerCheck.isChecked = saveToSavedServers
        if let statusMessage, !statusMessage.isEmpty {
            showStatus(
                statusMessage,
                color: AppState.shared.resolvedTheme.inkSecondary,
                isError: false,
                priority: .medium
            )
        }
    }

    private func applyParsedRemoteURI(_ parsed: ParsedRemoteURI) {
        isApplyingParsedURI = true
        defer { isApplyingParsedURI = false }

        editingServerID = nil
        savedPopUp.selectItem(at: 0)
        deleteServerBtn.isEnabled = false
        kindPopUp.selectCase(parsed.kind, in: ServerProtocolKind.allCases)
        tlsCheck.isChecked = parsed.useTLS
        let parsedFTPTLSMode =
            parsed.kind == .ftp
            ? ServerConnectionConfig.legacyFTPTLSMode(useTLS: parsed.useTLS, port: parsed.port)
            : .plain
        ftpTLSModePopUp.selectCase(parsedFTPTLSMode, in: FTPTLSMode.allCases)
        ftpDataModePopUp.selectCase(.passive, in: FTPDataMode.allCases)
        ftpTransferTypePopUp.selectCase(.binary, in: FTPTransferType.allCases)
        ftpASCIIExtensionsField.stringValue = ServerConnectionConfig.defaultFTPASCIIExtensions.joined(separator: ", ")
        ftpCharsetPopUp.selectCase(.utf8, in: FTPCharacterEncoding.allCases)
        hostField.stringValue = parsed.host
        portField.stringValue = "\(parsed.port)"
        userField.stringValue = parsed.username ?? ""
        passField.stringValue = parsed.password ?? ""
        pathField.stringValue = parsed.remotePath
        webURLField.stringValue = ""
        webRootPathField.stringValue = ""
        selectConflictPolicyOverride(nil)
        resetAdvancedFields()
        updateProtocolControls(announce: false)
        refreshLocalityStatusHint(announce: false)
    }

    public func setHostInputForTesting(_ host: String) {
        if applyRemoteURI(host) {
            return
        }
        hostField.stringValue = host
        refreshLocalityStatusHint()
    }

    public func setPortInputForTesting(_ port: String) {
        portField.stringValue = port
        refreshLocalityStatusHint()
    }

    public func setSaveToSavedServersForTesting(_ save: Bool) {
        saveServerCheck.isChecked = save
    }

    public var currentProtocolForTesting: ServerProtocolKind { kindPopUp.selectedCase(from: ServerProtocolKind.allCases) ?? .webdav }
    public var currentHostInputForTesting: String { hostField.stringValue }
    public var currentPortInputForTesting: String { portField.stringValue }
    public var currentUsernameInputForTesting: String { userField.stringValue }
    public var currentPasswordInputForTesting: String { passField.stringValue }
    public var currentPathInputForTesting: String { pathField.stringValue }

    public var savedPopUpItemsForTesting: [String] { savedPopUp.items }
    public var savedPopUpDisabledIndicesForTesting: Set<Int> { savedPopUp.disabledIndices }
    internal var selectedSavedIndexForTesting: Int { savedPopUp.indexOfSelectedItem }
    internal var isDeleteServerEnabledForTesting: Bool { deleteServerBtn.isEnabled }
    internal var isTestingConnectionForTesting: Bool { isTestingConnection }
    internal var hasActiveTestTaskForTesting: Bool { activeTestTask != nil }
    internal var currentNameInputForTesting: String { nameField.stringValue }
    internal var currentGroupInputForTesting: String { groupField.stringValue }
    internal var currentWebURLInputForTesting: String { webURLField.stringValue }
    internal var currentWebRootPathInputForTesting: String { webRootPathField.stringValue }
    internal var currentProxyJumpInputForTesting: String { proxyJumpField.stringValue }
    internal var currentSSHKeyPathForTesting: String? { selectedSSHKeyPath }
    internal var currentSSHKeySelectedIndexForTesting: Int { sshKeyPopUp.indexOfSelectedItem }
    internal var currentSkipModeForTesting: ServerSkipRuleOverrideMode {
        skipModePopUp.selectedCase(from: ServerSkipRuleOverrideMode.allCases) ?? .inherit
    }
    internal var currentSkipCustomInputForTesting: String { skipCustomField.stringValue }
    internal var statusTextForTesting: String { statusLabel.stringValue }
    internal var isStatusHiddenForTesting: Bool { statusLabel.isHidden }
    internal var isFTPTLSModeVisibleForTesting: Bool { !ftpTLSModePopUp.isHidden && !ftpTLSModeLabel.isHidden }
    internal var isFTPDataModeVisibleForTesting: Bool { !ftpDataModePopUp.isHidden && !ftpDataModeLabel.isHidden }
    internal var isFTPTransferTypeVisibleForTesting: Bool { !ftpTransferTypePopUp.isHidden && !ftpTransferTypeLabel.isHidden }
    internal var isFTPASCIIExtensionsVisibleForTesting: Bool { !ftpASCIIExtensionsField.isHidden && !ftpASCIIExtensionsLabel.isHidden }
    internal var isFTPCharsetVisibleForTesting: Bool { !ftpCharsetPopUp.isHidden && !ftpCharsetLabel.isHidden }
    internal var currentFTPTLSModeForTesting: FTPTLSMode { selectedFTPTLSMode }
    internal var currentFTPDataModeForTesting: FTPDataMode { selectedFTPDataMode }
    internal var currentFTPTransferTypeForTesting: FTPTransferType { selectedFTPTransferType }
    internal var currentFTPASCIIExtensionsInputForTesting: String { ftpASCIIExtensionsField.stringValue }
    internal var currentFTPCharacterEncodingForTesting: FTPCharacterEncoding { selectedFTPCharacterEncoding }

    private var selectedFTPTLSMode: FTPTLSMode {
        ftpTLSModePopUp.selectedCase(from: FTPTLSMode.allCases) ?? .plain
    }

    private var selectedFTPDataMode: FTPDataMode {
        ftpDataModePopUp.selectedCase(from: FTPDataMode.allCases) ?? .passive
    }

    private var selectedFTPTransferType: FTPTransferType {
        ftpTransferTypePopUp.selectedCase(from: FTPTransferType.allCases) ?? .binary
    }

    private var selectedFTPCharacterEncoding: FTPCharacterEncoding {
        ftpCharsetPopUp.selectedCase(from: FTPCharacterEncoding.allCases) ?? .utf8
    }

    internal func setFTPTLSModeForTesting(_ mode: FTPTLSMode) {
        ftpTLSModePopUp.selectCase(mode, in: FTPTLSMode.allCases)
        updateProtocolControls(announce: false)
    }

    internal func setFTPDataModeForTesting(_ mode: FTPDataMode) {
        ftpDataModePopUp.selectCase(mode, in: FTPDataMode.allCases)
    }

    internal func setFTPTransferTypeForTesting(_ type: FTPTransferType) {
        ftpTransferTypePopUp.selectCase(type, in: FTPTransferType.allCases)
        updateProtocolControls(announce: false)
    }

    internal func setFTPASCIIExtensionsInputForTesting(_ extensions: String) {
        ftpASCIIExtensionsField.stringValue = extensions
    }

    internal func setFTPCharacterEncodingForTesting(_ encoding: FTPCharacterEncoding) {
        ftpCharsetPopUp.selectCase(encoding, in: FTPCharacterEncoding.allCases)
    }

    internal func setNameInputForTesting(_ name: String) {
        nameField.stringValue = name
    }

    internal func setUsernameInputForTesting(_ username: String) {
        userField.stringValue = username
    }

    internal func setPasswordInputForTesting(_ password: String) {
        passField.stringValue = password
    }

    internal func setPathInputForTesting(_ path: String) {
        pathField.stringValue = path
    }

    internal func setWebURLInputForTesting(_ value: String) {
        webURLField.stringValue = value
    }

    internal func setWebRootPathInputForTesting(_ value: String) {
        webRootPathField.stringValue = value
    }

    internal func setSkipRulesForTesting(mode: ServerSkipRuleOverrideMode, custom: String) {
        skipModePopUp.selectCase(mode, in: ServerSkipRuleOverrideMode.allCases)
        skipCustomField.stringValue = custom
        updateSkipOverrideControls()
    }

    internal func setTransferMetadataOverrideForTesting(
        mode: ServerTransferMetadataOverrideMode,
        preserveTimestamps: Bool = true,
        preservePermissions: Bool = true,
        uploadFileMode: String = "",
        uploadFolderMode: String = ""
    ) {
        metadataOverrideModePopUp.selectCase(mode, in: ServerTransferMetadataOverrideMode.allCases)
        preserveTimestampsSwitch.isOn = preserveTimestamps
        preservePermissionsSwitch.isOn = preservePermissions
        uploadFileModeField.stringValue = uploadFileMode
        uploadFolderModeField.stringValue = uploadFolderMode
        updateMetadataOverrideControls()
    }

    internal var isAdvancedSectionExpandedForTesting: Bool { isAdvancedSectionExpanded }
    internal var isKeepAliveControlVisibleForTesting: Bool { !keepAliveField.isHidden }
    internal var isControlPersistControlVisibleForTesting: Bool { !controlPersistField.isHidden }
    internal var isProxyModeControlVisibleForTesting: Bool { !proxyModePopUp.isHidden }
    internal var isProxyHostControlVisibleForTesting: Bool { !proxyHostField.isHidden }
    internal var currentMaxConcurrentInputForTesting: String { maxConcurrentField.stringValue }
    internal var currentConnectTimeoutInputForTesting: String { connectTimeoutField.stringValue }
    internal var currentKeepAliveInputForTesting: String { keepAliveField.stringValue }
    internal var currentControlPersistInputForTesting: String { controlPersistField.stringValue }
    internal var currentProxyModeForTesting: ServerProxyMode {
        proxyModePopUp.selectedCase(from: ServerProxyMode.allCases) ?? .none
    }
    internal var currentProxyHostInputForTesting: String { proxyHostField.stringValue }
    internal var currentProxyPortInputForTesting: String { proxyPortField.stringValue }
    internal var currentProxyUserInputForTesting: String { proxyUserField.stringValue }
    internal var currentProxyPassInputForTesting: String { proxyPassField.stringValue }

    internal func setProtocolForTesting(_ kind: ServerProtocolKind) {
        kindPopUp.selectCase(kind, in: ServerProtocolKind.allCases)
        kindChanged()
    }

    internal func setAdvancedSectionExpandedForTesting(_ expanded: Bool) {
        guard isAdvancedSectionExpanded != expanded else { return }
        toggleAdvancedSectionClicked()
    }

    internal func setMaxConcurrentInputForTesting(_ value: String) {
        maxConcurrentField.stringValue = value
    }

    internal func setConnectTimeoutInputForTesting(_ value: String) {
        connectTimeoutField.stringValue = value
    }

    internal func setKeepAliveInputForTesting(_ value: String) {
        keepAliveField.stringValue = value
    }

    internal func setControlPersistInputForTesting(_ value: String) {
        controlPersistField.stringValue = value
    }

    internal func setProxyModeForTesting(_ mode: ServerProxyMode) {
        proxyModePopUp.selectCase(mode, in: ServerProxyMode.allCases)
        proxyModeChanged()
    }

    internal func setProxyHostInputForTesting(_ value: String) {
        proxyHostField.stringValue = value
    }

    internal func setProxyPortInputForTesting(_ value: String) {
        proxyPortField.stringValue = value
    }

    internal func setProxyUserInputForTesting(_ value: String) {
        proxyUserField.stringValue = value
    }

    internal func setProxyPassInputForTesting(_ value: String) {
        proxyPassField.stringValue = value
    }

    internal func buildValidatedConfigForTesting() -> Result<(ServerConnectionConfig, String?), FileOpError> {
        buildValidatedConfig()
    }

    private var selectedConflictPolicyOverride: ConflictPolicyOption? {
        let idx = conflictPolicyPopUp.indexOfSelectedItem
        guard idx > 0 else { return nil }
        return ConflictPolicyOption.allCases[safe: idx - 1]
    }

    private func selectConflictPolicyOverride(_ override: ConflictPolicyOption?) {
        if let override, let idx = ConflictPolicyOption.allCases.firstIndex(of: override) {
            conflictPolicyPopUp.selectItem(at: idx + 1)
        } else {
            conflictPolicyPopUp.selectItem(at: 0)
        }
    }

    internal func selectSavedIndexForTesting(_ index: Int) {
        savedPopUp.selectItem(at: index)
        pickSaved()
    }

    internal func triggerTestConnectionForTesting() {
        testConnectionClicked()
    }

    internal func triggerSaveServerForTesting() {
        saveServerClicked()
    }

    internal func triggerDeleteSavedForTesting() async {
        guard let id = editingServerID else { return }
        cancelActiveTestTask()
        let generation = testGeneration
        await confirmAndDeleteServer(id: id, generation: generation)
    }

    internal func waitForActiveTestTaskForTesting() async {
        await activeTestTask?.value
    }

    internal func setS3PresetForTesting(_ preset: S3ProviderPreset) {
        s3PresetPopUp.selectCase(preset, in: S3ProviderPreset.allCases)
        s3PresetChanged()
    }

    internal var currentS3PresetForTesting: S3ProviderPreset {
        s3PresetPopUp.selectedCase(from: S3ProviderPreset.allCases) ?? .custom
    }

    internal func setS3SessionTokenInputForTesting(_ token: String) {
        s3SessionTokenField.stringValue = token
    }

    internal var currentS3SessionTokenInputForTesting: String {
        s3SessionTokenField.stringValue
    }

    internal var hostPlaceholderForTesting: String? {
        hostField.placeholderString
    }

    internal var userLabelTextForTesting: String? {
        userRowLabel?.stringValue
    }

    internal var passLabelTextForTesting: String? {
        passRowLabel?.stringValue
    }

    internal var pathLabelTextForTesting: String? {
        pathRowLabel?.stringValue
    }

    internal var userPlaceholderForTesting: String? {
        userField.placeholderString
    }

    internal var passPlaceholderForTesting: String? {
        passField.placeholderString
    }

    internal var pathPlaceholderForTesting: String? {
        pathField.placeholderString
    }

    internal var userFieldForTesting: GotooCapsuleTextField { userField }
    internal var passFieldForTesting: GotooCapsuleTextField { passField }
    internal var pathFieldForTesting: GotooCapsuleTextField { pathField }

    public func triggerConnectForTesting() {
        if connectionTesterForTesting != nil || connectionTesterWithSessionTokenForTesting != nil {
            connect()
            return
        }
        let theme = AppState.shared.resolvedTheme
        switch buildValidatedConfig() {
        case .failure(let err):
            showStatus(err.message, color: theme.danger, isError: true)
        case .success(let (cfg, pwd)):
            let s3SessionToken: String? =
                cfg.kind == .s3
                ? s3SessionTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                : nil
            completeConnect(config: cfg, password: pwd, sessionToken: s3SessionToken)
        }
    }

    public func prefill(from tailscaleNode: TailscaleNode) {
        cancelActiveTestTask()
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
        webURLField.stringValue = ""
        webRootPathField.stringValue = ""
        selectConflictPolicyOverride(nil)
        metadataOverrideModePopUp.selectCase(.inherit, in: ServerTransferMetadataOverrideMode.allCases)
        preserveTimestampsSwitch.isOn = AppState.shared.settings.preserveTransferTimestamps
        preservePermissionsSwitch.isOn = AppState.shared.settings.preserveTransferPermissions
        uploadFileModeField.stringValue = ""
        uploadFolderModeField.stringValue = ""
        updateMetadataOverrideControls(relayout: false)
        resetAdvancedFields()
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
        var titles = [GotooL10n.text("connectServer.tailscale.quickFill", defaultValue: "Quick fill from Tailscale node…")]
        if tailscaleNodes.isEmpty {
            switch tsStatus.state {
            case .notInstalled:
                titles[0] = GotooL10n.text(
                    "connectServer.tailscale.notInstalled",
                    defaultValue: "Tailscale disabled (click Settings on right to enable)"
                )
            case .needsLogin:
                titles[0] = GotooL10n.text(
                    "connectServer.tailscale.needsLogin",
                    defaultValue: "Tailscale awaiting login (click Settings on right)"
                )
            default:
                titles[0] = GotooL10n.text("connectServer.tailscale.noNodes", defaultValue: "No remote Tailscale nodes available")
            }
            tailscalePopUp.setItems(titles, selectedIndex: 0)
            return
        }
        for node in tailscaleNodes {
            let status =
                node.isOnline
                ? (node.ipv4 ?? GotooL10n.text("connectServer.tailscale.online", defaultValue: "Online"))
                : GotooL10n.text("connectServer.tailscale.offline", defaultValue: "Offline")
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
        reloadSaved(selectingServerID: nil)
    }

    private func reloadSaved(selectingServerID: UUID?) {
        savedServers = AppState.shared.settings.savedServers
        var titles: [String] = [GotooL10n.text("connectServer.newServerConfig", defaultValue: "New Server Configuration")]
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
        let selectedIndex: Int
        if let selectingServerID,
            let matchedIndex = entries.firstIndex(where: { $0?.id == selectingServerID })
        {
            selectedIndex = matchedIndex
        } else {
            selectedIndex = 0
        }
        savedPopUp.setItems(titles, selectedIndex: selectedIndex, disabledIndices: disabledIndices)
        deleteServerBtn.isEnabled = (selectedIndex > 0)
    }

    @objc private func openImportBookmarksClicked() {
        let controller = BookmarkImportWindowController()
        controller.onImportCompleted = { [weak self] plan in
            self?.handleBookmarkImportCompleted(plan)
        }
        bookmarkImportController = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    internal func handleBookmarkImportCompleted(_ plan: BookmarkImportPlanResult) {
        reloadSaved()
        let theme = AppState.shared.resolvedTheme
        let summary = BookmarkImportOutcomeFormatter.summary(for: plan)
        let color = BookmarkImportOutcomeFormatter.hasChanges(in: plan) ? theme.success : theme.inkSecondary
        showStatus(summary, color: color, isError: false, priority: .medium)
    }

    private func reloadSSHKeys(selecting path: String?, announce: Bool = true) {
        sshCandidates = NetworkService.discoverSSHIdentityFiles()
        selectedSSHKeyPath = path
        var titles = [GotooL10n.text("connectServer.sshKey.none", defaultValue: "No private key (use password or ssh-agent)")]
        for cand in sshCandidates {
            let badge =
                cand.isPermissionsSecure
                ? GotooL10n.text("connectServer.sshKey.permSecure", defaultValue: "Secure")
                : GotooL10n.text("connectServer.sshKey.permTooOpen", defaultValue: "Too Open")
            titles.append("~/.ssh/\(cand.name)  [\(badge)]")
        }
        if let path, !path.isEmpty, !sshCandidates.contains(where: { $0.path == path }) {
            let name = URL(fileURLWithPath: path).lastPathComponent
            titles.append(
                GotooL10n.format("connectServer.sshKey.customFormat", defaultValue: "Custom: %@ (%@)", name, path)
            )
            sshCandidates.append(
                NetworkService.SSHIdentityCandidate(
                    path: path,
                    name: name,
                    posixPermissions: FileService.readPOSIXPermissions(for: URL(fileURLWithPath: path)),
                    isPermissionsSecure: ((FileService.readPOSIXPermissions(for: URL(fileURLWithPath: path)) ?? 0o644) & 0o077) == 0
                ))
        }
        titles.append(GotooL10n.text("connectServer.sshKey.browseOther", defaultValue: "Browse Other Private Key…"))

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
        let wasHidden = sshFixPermBtn.isHidden
        defer {
            if sshFixPermBtn.isHidden != wasHidden {
                rebuildKeyViewLoopPreservingFirstResponder()
            }
        }
        let kind = kindPopUp.selectedCase(from: ServerProtocolKind.allCases) ?? .webdav
        let usesSSH = (kind == .sftp || kind == .ssh)
        guard usesSSH else {
            sshFixPermBtn.isHidden = true
            return
        }
        guard let keyPath = selectedSSHKeyPath, !keyPath.isEmpty else {
            sshPermLabel.stringValue = GotooL10n.text(
                "connectServer.sshKey.hint",
                defaultValue: "Optionally select id_ed25519 / id_rsa from ~/.ssh/"
            )
            sshPermLabel.textColor = theme.inkTertiary
            sshFixPermBtn.isHidden = true
            return
        }
        let perm = FileService.readPOSIXPermissions(for: URL(fileURLWithPath: keyPath))
        let secure = perm.map { ($0 & 0o077) == 0 } ?? false
        if secure {
            sshPermLabel.setAccessibleStatus(
                GotooL10n.text("connectServer.sshKey.permSecureDetail", defaultValue: "✓ Private key permissions are secure (readable only by you)"),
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
                GotooL10n.text("connectServer.sshKey.permTooOpenDetail", defaultValue: "⚠ Private key permissions are too open; remote server will reject it"),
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
        let isS3 = (k == .s3)
        let isFTP = (k == .ftp)
        let supportsSimpleTLS = (k == .webdav || isS3)
        tlsCheck.isHidden = !supportsSimpleTLS
        allowInsecureTLSCheck.isHidden = !(((k == .webdav || isS3) && tlsCheck.isChecked) || (isFTP && selectedFTPTLSMode.usesTLS))
        tsSSHCheck.isHidden = (k != .ssh)
        let usesSSH = (k == .sftp || k == .ssh)
        sshKeyLabel.isHidden = !usesSSH
        sshKeyPopUp.isHidden = !usesSSH
        proxyJumpLabel.isHidden = !usesSSH
        proxyJumpField.isHidden = !usesSSH
        sshPermLabel.isHidden = !usesSSH
        sshFixPermBtn.isHidden =
            !usesSSH || (selectedSSHKeyPath == nil) || (sshCandidates.first(where: { $0.path == selectedSSHKeyPath })?.isPermissionsSecure ?? true)
        s3PresetLabel.isHidden = !isS3
        s3PresetPopUp.isHidden = !isS3
        s3RegionLabel.isHidden = !isS3
        s3RegionField.isHidden = !isS3
        s3BucketLabel.isHidden = !isS3
        s3BucketField.isHidden = !isS3
        s3SessionTokenLabel.isHidden = !isS3
        s3SessionTokenField.isHidden = !isS3
        s3PathStyleCheck.isHidden = !isS3
        let showFTPASCIIExtensions = isFTP && (selectedFTPTransferType == .auto)
        ftpTLSModeLabel.isHidden = !isFTP
        ftpTLSModePopUp.isHidden = !isFTP
        ftpDataModeLabel.isHidden = !isFTP
        ftpDataModePopUp.isHidden = !isFTP
        ftpTransferTypeLabel.isHidden = !isFTP
        ftpTransferTypePopUp.isHidden = !isFTP
        ftpASCIIExtensionsLabel.isHidden = !showFTPASCIIExtensions
        ftpASCIIExtensionsField.isHidden = !showFTPASCIIExtensions
        ftpCharsetLabel.isHidden = !isFTP
        ftpCharsetPopUp.isHidden = !isFTP
        let userTitle: String
        let passTitle: String
        let pathTitle: String
        if isS3 {
            userTitle = GotooL10n.text("connectServer.s3AccessKeyLabel", defaultValue: "Access Key ID")
            passTitle = GotooL10n.text("connectServer.s3SecretKeyLabel", defaultValue: "Secret Access Key")
            pathTitle = GotooL10n.text("connectServer.s3PrefixLabel", defaultValue: "Key Prefix")
            userField.placeholderString = GotooL10n.text("connectServer.s3AccessKeyPlaceholder", defaultValue: "Access Key ID")
            passField.placeholderString = GotooL10n.text("connectServer.s3SecretKeyPlaceholder", defaultValue: "Secret Access Key")
            pathField.placeholderString = GotooL10n.text("connectServer.s3PrefixPlaceholder", defaultValue: "Optional prefix, e.g. / or /backups")
            if let preset = s3PresetPopUp.selectedCase(from: S3ProviderPreset.allCases), preset.isTemplateHost {
                hostField.placeholderString = preset.defaultHost
            } else {
                hostField.placeholderString = GotooL10n.text(
                    "connectServer.hostPlaceholder",
                    defaultValue: "files.example.com or sftp://user@host/path"
                )
            }
        } else {
            userTitle = GotooL10n.text("connectServer.usernameLabel", defaultValue: "Username")
            passTitle = GotooL10n.text("connectServer.passwordLabel", defaultValue: "Password")
            pathTitle = GotooL10n.text("connectServer.basePathLabel", defaultValue: "Base Path")
            userField.placeholderString = GotooL10n.text(
                "connectServer.usernamePlaceholder",
                defaultValue: "e.g. root or ubuntu"
            )
            passField.placeholderString = GotooL10n.text(
                "connectServer.passwordPlaceholder",
                defaultValue: "Optional (leave empty when using SSH key)"
            )
            pathField.placeholderString =
                (k == .ssh)
                ? GotooL10n.text(
                    "connectServer.sshPathPlaceholder",
                    defaultValue: "Optional working directory (e.g. ~/projects)"
                )
                : GotooL10n.text(
                    "connectServer.basePathPlaceholder",
                    defaultValue: "e.g. / or /srv/data"
                )
            hostField.placeholderString = GotooL10n.text(
                "connectServer.hostPlaceholder",
                defaultValue: "files.example.com or sftp://user@host/path"
            )
        }
        if let userRowLabel {
            userRowLabel.stringValue = userTitle
            GotooAccessibilityHelpers.associateLabel(userRowLabel, with: userField, fallbackLabel: userTitle)
        }
        if let passRowLabel {
            passRowLabel.stringValue = passTitle
            GotooAccessibilityHelpers.associateLabel(passRowLabel, with: passField, fallbackLabel: passTitle)
        }
        if let pathRowLabel {
            pathRowLabel.stringValue = pathTitle
            GotooAccessibilityHelpers.associateLabel(pathRowLabel, with: pathField, fallbackLabel: pathTitle)
        }
        updateAdvancedControlsVisibility()
        applyTextScale()
        if usesSSH {
            updateSSHPermissionBadge(announce: announce)
        }
        let dropletSupported = DropletExportService.isSupportedProtocol(k)
        saveDropletBtn.isEnabled = dropletSupported
        saveDropletBtn.toolTip =
            dropletSupported
            ? GotooL10n.text(
                "connectServer.saveAsDropletTip",
                defaultValue: "Export a standalone macOS upload droplet app for Desktop or Dock"
            )
            : DropletExportService.unsupportedReason(for: k)
        refreshLocalityStatusHint(announce: announce)
        rebuildKeyViewLoopPreservingFirstResponder()
    }

    @objc private func toggleAdvancedSectionClicked() {
        isAdvancedSectionExpanded.toggle()
        updateAdvancedControlsVisibility()
        applyTextScale()
        rebuildKeyViewLoopPreservingFirstResponder()
    }

    private func proxyModeChanged() {
        let mode = proxyModePopUp.selectedCase(from: ServerProxyMode.allCases) ?? .none
        proxyPortField.placeholderString = "\(mode.defaultPort > 0 ? mode.defaultPort : 8080)"
        updateAdvancedControlsVisibility()
        applyTextScale()
        rebuildKeyViewLoopPreservingFirstResponder()
    }

    private func updateAdvancedControlsVisibility() {
        let kind = kindPopUp.selectedCase(from: ServerProtocolKind.allCases) ?? .webdav
        let usesSSH = (kind == .sftp || kind == .ssh)
        let supportsKeepAlive = (kind != .smb)
        let supportsProxy = (kind != .smb)
        let proxyMode = proxyModePopUp.selectedCase(from: ServerProxyMode.allCases) ?? .none
        let showProxyDetails = isAdvancedSectionExpanded && supportsProxy && proxyMode != .none

        advancedToggleBtn.symbolName = isAdvancedSectionExpanded ? "chevron.down" : "chevron.right"
        maxConcurrentLabel.isHidden = !isAdvancedSectionExpanded
        maxConcurrentField.isHidden = !isAdvancedSectionExpanded
        connectTimeoutLabel.isHidden = !isAdvancedSectionExpanded
        connectTimeoutField.isHidden = !isAdvancedSectionExpanded
        keepAliveLabel.isHidden = !(isAdvancedSectionExpanded && supportsKeepAlive)
        keepAliveField.isHidden = !(isAdvancedSectionExpanded && supportsKeepAlive)
        controlPersistLabel.isHidden = !(isAdvancedSectionExpanded && usesSSH)
        controlPersistField.isHidden = !(isAdvancedSectionExpanded && usesSSH)
        proxyModeLabel.isHidden = !(isAdvancedSectionExpanded && supportsProxy)
        proxyModePopUp.isHidden = !(isAdvancedSectionExpanded && supportsProxy)
        proxyHostLabel.isHidden = !showProxyDetails
        proxyHostField.isHidden = !showProxyDetails
        proxyPortLabel.isHidden = !showProxyDetails
        proxyPortField.isHidden = !showProxyDetails
        proxyUserLabel.isHidden = !showProxyDetails
        proxyUserField.isHidden = !showProxyDetails
        proxyPassLabel.isHidden = !showProxyDetails
        proxyPassField.isHidden = !showProxyDetails
    }

    private func resetAdvancedFields() {
        isAdvancedSectionExpanded = false
        maxConcurrentField.stringValue = ""
        connectTimeoutField.stringValue = ""
        keepAliveField.stringValue = ""
        controlPersistField.stringValue = ""
        proxyModePopUp.selectCase(.none, in: ServerProxyMode.allCases)
        proxyHostField.stringValue = ""
        proxyPortField.stringValue = ""
        proxyPortField.placeholderString = "8080"
        proxyUserField.stringValue = ""
        proxyPassField.stringValue = ""
    }

    private func persistCustomProxyPasswordIfNeeded(for config: ServerConnectionConfig) {
        if config.activeCustomProxy != nil {
            let proxyPassword = proxyPassField.stringValue
            if proxyPassword.isEmpty {
                KeychainHelper.deleteProxyPassword(for: config.id)
            } else {
                KeychainHelper.saveProxyPassword(proxyPassword, for: config.id)
            }
        } else {
            KeychainHelper.deleteProxyPassword(for: config.id)
        }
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
                GotooL10n.format(
                    "connectServer.localAddressDetectedFormat",
                    defaultValue: "Local address detected (%@) · Will open local folder/terminal directly",
                    reason.displayDescription
                ),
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
        let wasHidden = viewTranscriptBtn.isHidden
        viewTranscriptBtn.isHidden = !isError
        if viewTranscriptBtn.isHidden != wasHidden {
            rebuildKeyViewLoopPreservingFirstResponder()
        }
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
        case .s3: userInfo["protocol"] = ProtocolTranscriptProtocol.s3.rawValue
        case .smb: break
        }
        NotificationCenter.default.post(name: .gotooOpenProtocolTranscript, object: nil, userInfo: userInfo)
    }

    private func buildValidatedConfig() -> Result<(ServerConnectionConfig, String?), FileOpError> {
        var host = hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let remoteResult = RemoteURIParser.parseIfRemoteURI(host) {
            switch remoteResult {
            case .failure(let err):
                return .failure(FileOpError(message: err.localizedMessage))
            case .success(let parsed):
                applyParsedRemoteURI(parsed)
                host = hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard !host.isEmpty else {
            return .failure(
                FileOpError(message: GotooL10n.text("connectServer.error.emptyHost", defaultValue: "Please enter a host address or domain"))
            )
        }
        guard !host.contains("<") && !host.contains(">") else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "connectServer.error.placeholderHost",
                        defaultValue: "Replace the placeholder in Host with your actual endpoint hostname."
                    )
                )
            )
        }
        let kind = kindPopUp.selectedCase(from: ServerProtocolKind.allCases) ?? .webdav
        if kind == .s3 {
            let accessKey = userField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !accessKey.isEmpty else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "connectServer.error.s3MissingAccessKey",
                            defaultValue: "Please enter an S3 Access Key ID."
                        )
                    )
                )
            }
            let secretKey = passField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !secretKey.isEmpty else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "connectServer.error.s3MissingSecretKey",
                            defaultValue: "Please enter an S3 Secret Access Key."
                        )
                    )
                )
            }
        }
        let trimmedPort = portField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let port: Int
        if trimmedPort.isEmpty {
            port = kind.defaultPort
        } else if let parsed = Int(trimmedPort), (1...65535).contains(parsed) {
            port = parsed
        } else {
            return .failure(
                FileOpError(message: GotooL10n.text("connectServer.error.invalidPort", defaultValue: "Invalid port. Enter a number between 1 and 65535."))
            )
        }

        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let usesSSH = (kind == .sftp || kind == .ssh)
        let cleanJump = proxyJumpField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPath = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let basePath = rawPath.isEmpty ? (kind == .ssh ? "" : "/") : rawPath
        let rawWebURL = webURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let validatedWebURL: String?
        if rawWebURL.isEmpty {
            validatedWebURL = nil
        } else if let normalized = ServerConnectionConfig.normalizedWebURL(rawWebURL) {
            validatedWebURL = normalized
        } else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "connectServer.error.invalidWebURL",
                        defaultValue: "Invalid Web URL. Enter an http:// or https:// URL with a valid host."
                    )
                )
            )
        }
        let rawWebRootPath = webRootPathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedWebRootPath = ServerConnectionConfig.normalizedWebRootPath(rawWebRootPath)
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
        let serverID = editingServerID ?? UUID()
        let rawS3Region = s3RegionField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawS3Bucket = s3BucketField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawS3Token = s3SessionTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let ftpTLSMode = selectedFTPTLSMode
        let effectiveUseTLS = (kind == .ftp) ? ftpTLSMode.usesTLS : tlsCheck.isChecked
        let effectiveAllowInsecureTLS =
            (((kind == .webdav || kind == .s3) && tlsCheck.isChecked) || (kind == .ftp && ftpTLSMode.usesTLS))
            && allowInsecureTLSCheck.isChecked
        let metadataMode =
            metadataOverrideModePopUp.selectedCase(from: ServerTransferMetadataOverrideMode.allCases) ?? .inherit
        let resolvedPreserveTimestampsOverride: Bool?
        let resolvedPreservePermissionsOverride: Bool?
        let resolvedUploadFileModeOverride: String?
        let resolvedUploadFolderModeOverride: String?
        if metadataMode == .custom {
            let rawFileMode = uploadFileModeField.stringValue
            let rawFolderMode = uploadFolderModeField.stringValue
            guard TransferMetadataPolicy.isValidOptionalOctalInput(rawFileMode),
                TransferMetadataPolicy.isValidOptionalOctalInput(rawFolderMode)
            else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "connectServer.error.invalidOctalMode",
                            defaultValue: "Upload permission mode must be a valid 3- or 4-digit octal number (0000–07777), e.g. 0644 or 0755."
                        )
                    )
                )
            }
            resolvedPreserveTimestampsOverride = preserveTimestampsSwitch.isOn
            resolvedPreservePermissionsOverride = preservePermissionsSwitch.isOn
            resolvedUploadFileModeOverride = TransferMetadataPolicy.normalizeOctalMode(rawFileMode)
            resolvedUploadFolderModeOverride = TransferMetadataPolicy.normalizeOctalMode(rawFolderMode)
        } else {
            resolvedPreserveTimestampsOverride = nil
            resolvedPreservePermissionsOverride = nil
            resolvedUploadFileModeOverride = nil
            resolvedUploadFolderModeOverride = nil
        }

        let rawMaxConcurrent = maxConcurrentField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxConcurrentTransfers: Int?
        if rawMaxConcurrent.isEmpty {
            maxConcurrentTransfers = nil
        } else if let parsed = Int(rawMaxConcurrent), (1...16).contains(parsed) {
            maxConcurrentTransfers = parsed
        } else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "connectServer.error.invalidMaxConcurrent",
                        defaultValue: "Max connections must be a whole number between 1 and 16."
                    )
                )
            )
        }

        let rawConnectTimeout = connectTimeoutField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let connectTimeoutSeconds: Int?
        if rawConnectTimeout.isEmpty {
            connectTimeoutSeconds = nil
        } else if let parsed = Int(rawConnectTimeout), (1...300).contains(parsed) {
            connectTimeoutSeconds = parsed
        } else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "connectServer.error.invalidConnectTimeout",
                        defaultValue: "Connect timeout must be a whole number between 1 and 300 seconds."
                    )
                )
            )
        }

        let keepAliveIntervalSeconds: Int?
        if kind == .smb {
            keepAliveIntervalSeconds = nil
        } else {
            let rawKeepAlive = keepAliveField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if rawKeepAlive.isEmpty {
                keepAliveIntervalSeconds = nil
            } else if let parsed = Int(rawKeepAlive), (0...600).contains(parsed) {
                keepAliveIntervalSeconds = parsed
            } else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "connectServer.error.invalidKeepAlive",
                            defaultValue: "Keep-alive interval must be a whole number between 0 and 600 seconds."
                        )
                    )
                )
            }
        }

        let controlPersistSeconds: Int?
        if usesSSH {
            let rawControlPersist = controlPersistField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if rawControlPersist.isEmpty {
                controlPersistSeconds = nil
            } else if let parsed = Int(rawControlPersist), (10...3600).contains(parsed) {
                controlPersistSeconds = parsed
            } else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "connectServer.error.invalidControlPersist",
                            defaultValue: "ControlPersist must be a whole number between 10 and 3600 seconds."
                        )
                    )
                )
            }
        } else {
            controlPersistSeconds = nil
        }

        let validatedProxy: ServerProxyConfig?
        if kind == .smb {
            validatedProxy = nil
        } else {
            let selectedProxyMode = proxyModePopUp.selectedCase(from: ServerProxyMode.allCases) ?? .none
            if selectedProxyMode == .none {
                validatedProxy = nil
            } else {
                let rawProxyHost = proxyHostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawProxyPort = proxyPortField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let proxyPort: Int
                if rawProxyPort.isEmpty {
                    proxyPort = selectedProxyMode.defaultPort > 0 ? selectedProxyMode.defaultPort : 8080
                } else if let parsed = Int(rawProxyPort) {
                    proxyPort = parsed
                } else {
                    return .failure(
                        FileOpError(
                            message: GotooL10n.text(
                                "connectServer.error.invalidProxyPort",
                                defaultValue: "Proxy port must be a number between 1 and 65535."
                            )
                        )
                    )
                }
                let rawProxyUser = proxyUserField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let candidate = ServerProxyConfig(
                    mode: selectedProxyMode,
                    host: rawProxyHost,
                    port: proxyPort,
                    username: rawProxyUser.isEmpty ? nil : rawProxyUser
                )
                switch candidate.validated() {
                case .success(let cleanProxy):
                    validatedProxy = cleanProxy
                case .failure(let err):
                    return .failure(err)
                }
            }
        }
        let cfg = ServerConnectionConfig(
            id: serverID,
            name: name.isEmpty ? host : name,
            kind: kind,
            host: host,
            port: port,
            username: userField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            basePath: basePath,
            useTLS: effectiveUseTLS,
            allowInsecureTLS: effectiveAllowInsecureTLS,
            sshIdentityFile: usesSSH ? selectedSSHKeyPath : nil,
            proxyJump: (usesSSH && !cleanJump.isEmpty) ? cleanJump : nil,
            useTailscaleSSH: (kind == .ssh) && tsSSHCheck.isChecked,
            groupPath: ServerConnectionConfig.parseGroupPath(groupField.stringValue),
            skipRuleOverrideMode: skipMode,
            disabledSkipPresetKeys: editingDisabledSkipPresetKeys,
            customSkipRules: resolvedCustomRules,
            webURL: validatedWebURL,
            webRootPath: normalizedWebRootPath,
            conflictPolicyOverride: selectedConflictPolicyOverride,
            transferMetadataOverrideMode: metadataMode,
            preserveTimestampsOverride: resolvedPreserveTimestampsOverride,
            preservePermissionsOverride: resolvedPreservePermissionsOverride,
            uploadFileModeOverride: resolvedUploadFileModeOverride,
            uploadFolderModeOverride: resolvedUploadFolderModeOverride,
            s3Region: kind == .s3 ? (rawS3Region.isEmpty ? "us-east-1" : rawS3Region) : nil,
            s3Bucket: kind == .s3 && !rawS3Bucket.isEmpty ? rawS3Bucket : nil,
            s3UsePathStyle: kind == .s3 && s3PathStyleCheck.isChecked,
            s3SessionTokenKeychainKey: (kind == .s3 && !rawS3Token.isEmpty) ? "\(serverID.uuidString).s3-session-token" : nil,
            ftpTLSMode: kind == .ftp ? ftpTLSMode : nil,
            ftpDataMode: kind == .ftp ? selectedFTPDataMode : .passive,
            ftpTransferType: kind == .ftp ? selectedFTPTransferType : .binary,
            ftpASCIIExtensions: kind == .ftp
                ? ServerConnectionConfig.parseFTPASCIIExtensions(ftpASCIIExtensionsField.stringValue)
                : ServerConnectionConfig.defaultFTPASCIIExtensions,
            ftpCharacterEncoding: kind == .ftp ? selectedFTPCharacterEncoding : .utf8,
            maxConcurrentTransfers: maxConcurrentTransfers,
            connectTimeoutSeconds: connectTimeoutSeconds,
            keepAliveIntervalSeconds: keepAliveIntervalSeconds,
            controlPersistSeconds: controlPersistSeconds,
            customProxy: validatedProxy
        )
        let pwd = passField.stringValue.isEmpty ? nil : passField.stringValue
        return .success((cfg, pwd))
    }

    @objc private func openTailscaleSettingsClicked() {
        onOpenTailscaleSettings?()
    }

    private func cancelActiveTestTask() {
        testGeneration &+= 1
        activeTestTask?.cancel()
        activeTestTask = nil
        isTestingConnection = false
        testConnectionBtn.isEnabled = true
        connectBtn.isEnabled = true
    }

    internal func resetFormFields() {
        editingServerID = nil
        editingDisabledSkipPresetKeys = []
        editingCustomSkipRules = []
        deleteServerBtn.isEnabled = false
        nameField.stringValue = ""
        groupField.stringValue = ""
        kindPopUp.selectCase(.webdav, in: ServerProtocolKind.allCases)
        hostField.stringValue = ""
        portField.stringValue = "\(ServerProtocolKind.webdav.defaultPort)"
        userField.stringValue = ""
        passField.stringValue = ""
        pathField.stringValue = "/"
        webURLField.stringValue = ""
        webRootPathField.stringValue = ""
        proxyJumpField.stringValue = ""
        s3PresetPopUp.selectCase(.custom, in: S3ProviderPreset.allCases)
        s3RegionField.stringValue = "us-east-1"
        s3BucketField.stringValue = ""
        s3SessionTokenField.stringValue = ""
        s3PathStyleCheck.isChecked = false
        ftpTLSModePopUp.selectCase(.plain, in: FTPTLSMode.allCases)
        ftpDataModePopUp.selectCase(.passive, in: FTPDataMode.allCases)
        ftpTransferTypePopUp.selectCase(.binary, in: FTPTransferType.allCases)
        ftpASCIIExtensionsField.stringValue = ServerConnectionConfig.defaultFTPASCIIExtensions.joined(separator: ", ")
        ftpCharsetPopUp.selectCase(.utf8, in: FTPCharacterEncoding.allCases)
        selectedSSHKeyPath = nil
        reloadSSHKeys(selecting: nil, announce: false)
        tlsCheck.isChecked = true
        allowInsecureTLSCheck.isChecked = false
        tsSSHCheck.isChecked = false
        saveServerCheck.isChecked = true
        skipModePopUp.selectCase(.inherit, in: ServerSkipRuleOverrideMode.allCases)
        skipCustomField.stringValue = ""
        updateSkipOverrideControls()
        selectConflictPolicyOverride(nil)
        metadataOverrideModePopUp.selectCase(.inherit, in: ServerTransferMetadataOverrideMode.allCases)
        preserveTimestampsSwitch.isOn = AppState.shared.settings.preserveTransferTimestamps
        preservePermissionsSwitch.isOn = AppState.shared.settings.preserveTransferPermissions
        uploadFileModeField.stringValue = ""
        uploadFolderModeField.stringValue = ""
        updateMetadataOverrideControls(relayout: false)
        resetAdvancedFields()
        lastValidationError = nil
        statusLabel.stringValue = ""
        statusLabel.toolTip = nil
        statusLabel.isHidden = true
        viewTranscriptBtn.isHidden = true
        updateProtocolControls(announce: false)
    }

    private func runHostKeyRecovery(
        mismatch: SSHHostKeyMismatchInfo
    ) async -> SSHHostKeyRecoveryOutcome {
        let onViewTranscript: () -> Void = { [weak self] in
            MainActor.assumeIsolated {
                self?.viewTranscriptClicked()
            }
        }
        if let runner = hostKeyRecoveryRunnerForTesting {
            return await runner(mismatch, window, onViewTranscript)
        }
        return await SSHHostKeyRecoveryCoordinator.run(
            info: mismatch,
            in: window,
            onViewTranscript: onViewTranscript
        )
    }

    @objc private func testConnectionClicked() {
        let theme = AppState.shared.resolvedTheme
        switch buildValidatedConfig() {
        case .failure(let err):
            showStatus(err.message, color: theme.danger, isError: true)
            return
        case .success(let (cfg, pwd)):
            cancelActiveTestTask()
            let generation = testGeneration
            isTestingConnection = true
            testConnectionBtn.isEnabled = false
            connectBtn.isEnabled = false
            showStatus(
                GotooL10n.format("connectServer.testingConnectionFormat", defaultValue: "Testing %@ connection…", cfg.kind.rawValue),
                color: theme.inkSecondary,
                priority: .low
            )
            let tsStatus = AppState.shared.tailscaleStatus
            let route = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: tsStatus)
            let localIdentity = LocalHostIdentity.current(tailscale: tsStatus)
            let s3SessionToken: String? =
                cfg.kind == .s3
                ? s3SessionTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                : nil
            let testerWithToken = connectionTesterWithSessionTokenForTesting
            let tester = connectionTesterForTesting
            activeTestTask = Task { @MainActor [weak self] in
                let res: Result<String, FileOpError>
                if let testerWithToken {
                    res = await testerWithToken(cfg, pwd, s3SessionToken, route, localIdentity)
                } else if let tester {
                    res = await tester(cfg, pwd, route, localIdentity)
                } else {
                    res = await NetworkService.testConnection(
                        config: cfg,
                        password: pwd,
                        s3SessionToken: s3SessionToken,
                        tailscaleRoute: route,
                        localIdentity: localIdentity
                    )
                }
                guard let self, !Task.isCancelled, self.testGeneration == generation else { return }
                self.activeTestTask = nil
                self.isTestingConnection = false
                self.testConnectionBtn.isEnabled = true
                self.connectBtn.isEnabled = true
                let t = AppState.shared.resolvedTheme
                switch res {
                case .success(let summary):
                    self.showStatus("✓ \(summary)", color: t.success, priority: .medium)
                case .failure(let err):
                    self.showStatus("✗ \(err.message)", color: t.danger, isError: true)
                    if let mismatch = err.sshHostKeyMismatch {
                        let outcome = await self.runHostKeyRecovery(mismatch: mismatch)
                        guard !Task.isCancelled, self.testGeneration == generation else { return }
                        switch outcome {
                        case .cancelled:
                            break
                        case .succeeded:
                            self.testConnectionClicked()
                        case .failed(let recoveryErr):
                            self.showStatus("✗ \(recoveryErr.message)", color: AppState.shared.resolvedTheme.danger, isError: true)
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

    private func updateMetadataOverrideControls(relayout: Bool = true) {
        let isCustom =
            (metadataOverrideModePopUp.selectedCase(from: ServerTransferMetadataOverrideMode.allCases) == .custom)
        let metadataViews: [NSView] = [
            preserveTimestampsLabel, preserveTimestampsSwitch,
            preservePermissionsLabel, preservePermissionsSwitch,
            uploadFileModeLabel, uploadFileModeField,
            uploadFolderModeLabel, uploadFolderModeField,
        ]
        for view in metadataViews {
            view.isHidden = !isCustom
        }
        if relayout {
            applyTextScale()
        }
    }

    @objc private func pickSaved() {
        cancelActiveTestTask()
        let idx = savedPopUp.indexOfSelectedItem
        guard idx >= 0, let entry = savedPopUpEntries[safe: idx], let cfg = entry else {
            resetFormFields()
            return
        }
        editingServerID = cfg.id
        editingDisabledSkipPresetKeys = cfg.disabledSkipPresetKeys
        editingCustomSkipRules = cfg.customSkipRules
        deleteServerBtn.isEnabled = true
        saveServerCheck.isChecked = true
        nameField.stringValue = cfg.name
        groupField.stringValue = cfg.groupPathDisplayString
        kindPopUp.selectCase(cfg.kind, in: ServerProtocolKind.allCases)
        hostField.stringValue = cfg.host
        portField.stringValue = "\(cfg.port)"
        userField.stringValue = cfg.username
        pathField.stringValue = cfg.basePath
        webURLField.stringValue = cfg.webURL ?? ""
        webRootPathField.stringValue = cfg.webRootPath ?? ""
        proxyJumpField.stringValue = cfg.proxyJump ?? ""
        let inferredS3Preset: S3ProviderPreset =
            cfg.kind == .s3 ? S3ProviderPreset.infer(from: cfg.host, port: cfg.port) : .custom
        s3PresetPopUp.selectCase(inferredS3Preset, in: S3ProviderPreset.allCases)
        s3RegionField.stringValue = cfg.s3Region ?? "us-east-1"
        s3BucketField.stringValue = cfg.s3Bucket ?? ""
        s3SessionTokenField.stringValue = (cfg.kind == .s3 ? S3Client.loadSessionToken(for: cfg) : nil) ?? ""
        s3PathStyleCheck.isChecked = cfg.s3UsePathStyle
        ftpTLSModePopUp.selectCase(cfg.ftpTLSMode, in: FTPTLSMode.allCases)
        ftpDataModePopUp.selectCase(cfg.ftpDataMode, in: FTPDataMode.allCases)
        ftpTransferTypePopUp.selectCase(cfg.ftpTransferType, in: FTPTransferType.allCases)
        ftpASCIIExtensionsField.stringValue = cfg.ftpASCIIExtensionsDisplayString
        ftpCharsetPopUp.selectCase(cfg.ftpCharacterEncoding, in: FTPCharacterEncoding.allCases)
        skipModePopUp.selectCase(cfg.skipRuleOverrideMode, in: ServerSkipRuleOverrideMode.allCases)
        skipCustomField.stringValue = cfg.customSkipRules.flatMap(\.patterns).joined(separator: ", ")
        updateSkipOverrideControls()
        selectConflictPolicyOverride(cfg.conflictPolicyOverride)
        metadataOverrideModePopUp.selectCase(cfg.transferMetadataOverrideMode, in: ServerTransferMetadataOverrideMode.allCases)
        preserveTimestampsSwitch.isOn = cfg.preserveTimestampsOverride ?? AppState.shared.settings.preserveTransferTimestamps
        preservePermissionsSwitch.isOn = cfg.preservePermissionsOverride ?? AppState.shared.settings.preserveTransferPermissions
        uploadFileModeField.stringValue = cfg.uploadFileModeOverride ?? ""
        uploadFolderModeField.stringValue = cfg.uploadFolderModeOverride ?? ""
        updateMetadataOverrideControls(relayout: false)
        tlsCheck.isChecked = cfg.useTLS
        allowInsecureTLSCheck.isChecked = cfg.allowInsecureTLS
        tsSSHCheck.isChecked = cfg.useTailscaleSSH
        passField.stringValue = KeychainHelper.loadPassword(account: cfg.id.uuidString) ?? ""
        maxConcurrentField.stringValue = cfg.maxConcurrentTransfers.map(String.init) ?? ""
        connectTimeoutField.stringValue = cfg.connectTimeoutSeconds.map(String.init) ?? ""
        keepAliveField.stringValue = cfg.keepAliveIntervalSeconds.map(String.init) ?? ""
        controlPersistField.stringValue = cfg.controlPersistSeconds.map(String.init) ?? ""
        if let proxy = cfg.customProxy, proxy.mode != .none {
            proxyModePopUp.selectCase(proxy.mode, in: ServerProxyMode.allCases)
            proxyHostField.stringValue = proxy.host
            proxyPortField.stringValue = "\(proxy.port)"
            proxyPortField.placeholderString = "\(proxy.mode.defaultPort > 0 ? proxy.mode.defaultPort : 8080)"
            proxyUserField.stringValue = proxy.username ?? ""
            proxyPassField.stringValue = KeychainHelper.loadProxyPassword(for: cfg.id) ?? ""
        } else {
            proxyModePopUp.selectCase(.none, in: ServerProxyMode.allCases)
            proxyHostField.stringValue = ""
            proxyPortField.stringValue = ""
            proxyPortField.placeholderString = "8080"
            proxyUserField.stringValue = ""
            proxyPassField.stringValue = ""
        }
        reloadSSHKeys(selecting: cfg.sshIdentityFile)
        updateProtocolControls()
    }

    @objc private func deleteSaved() {
        guard let id = editingServerID else { return }
        cancelActiveTestTask()
        let generation = testGeneration
        Task { @MainActor [weak self] in
            await self?.confirmAndDeleteServer(id: id, generation: generation)
        }
    }

    private func confirmAndDeleteServer(id: UUID, generation: UInt64) async {
        let rawName =
            savedServers.first(where: { $0.id == id })?.name
            ?? {
                let trimmedName = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmedName.isEmpty ? hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) : trimmedName
            }()
        let displayName = rawName.isEmpty ? "this server" : rawName
        let confirmMessage =
            "Deleting \"\(displayName)\" will remove this saved bookmark and permanently erase its stored Keychain password. This action cannot be undone."
        let confirmed = await WindowSheetCoordinator.confirm(
            in: window,
            title: "Delete Saved Server \"\(displayName)\"?",
            message: confirmMessage,
            confirmTitle: "Delete",
            cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .warning,
            isDestructive: true
        )
        guard confirmed, editingServerID == id, testGeneration == generation else { return }
        let previousFirstResponder = window?.firstResponder
        AppState.shared.deleteServer(id: id)
        KeychainHelper.deletePassword(account: "\(id.uuidString).s3-session-token")
        reloadSaved()
        resetFormFields()
        let theme = AppState.shared.resolvedTheme
        showStatus("✓ Deleted \"\(displayName)\"", color: theme.success, isError: false, priority: .medium)
        let collected = rebuildKeyViewLoopPreservingFirstResponder(
            fallbackFirstResponder: savedPopUp,
            previousFirstResponder: previousFirstResponder
        )
        if let win = window,
            !savedPopUp.isHiddenOrHasHiddenAncestor,
            collected.contains(where: { $0 === savedPopUp })
        {
            let currentResponder = win.firstResponder
            if currentResponder == nil
                || currentResponder === win
                || currentResponder === win.contentView
                || currentResponder === deleteServerBtn
            {
                win.makeFirstResponder(savedPopUp)
            }
        }
    }

    @objc private func s3PresetChanged() {
        guard let preset = s3PresetPopUp.selectedCase(from: S3ProviderPreset.allCases) else {
            return
        }
        guard preset != .custom else {
            hostField.placeholderString = GotooL10n.text(
                "connectServer.hostPlaceholder",
                defaultValue: "files.example.com or sftp://user@host/path"
            )
            return
        }
        if preset.isTemplateHost {
            hostField.stringValue = ""
            hostField.placeholderString = preset.defaultHost
        } else if !preset.defaultHost.isEmpty {
            hostField.stringValue = preset.defaultHost
            hostField.placeholderString = GotooL10n.text(
                "connectServer.hostPlaceholder",
                defaultValue: "files.example.com or sftp://user@host/path"
            )
        }
        portField.stringValue = "\(preset.defaultPort)"
        s3RegionField.stringValue = preset.defaultRegion
        tlsCheck.isChecked = preset.defaultUseTLS
        s3PathStyleCheck.isChecked = preset.defaultUsePathStyle
        updateProtocolControls(announce: false)
    }

    @objc private func kindChanged() {
        let k = kindPopUp.selectedCase(from: ServerProtocolKind.allCases) ?? .webdav
        portField.stringValue = "\(k.defaultPort)"
        if k == .webdav || k == .s3 {
            tlsCheck.isChecked = true
        } else if k == .ftp {
            tlsCheck.isChecked = false
            ftpTLSModePopUp.selectCase(.plain, in: FTPTLSMode.allCases)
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
        cancelActiveTestTask()
        announcementService.cancelPending(for: .fileTools)
        window?.close()
    }

    @objc private func cancel() {
        cancelActiveTestTask()
        announcementService.cancelPending(for: .fileTools)
        window?.close()
    }

    @objc private func saveServerClicked() {
        let theme = AppState.shared.resolvedTheme
        switch buildValidatedConfig() {
        case .failure(let err):
            showStatus(err.message, color: theme.danger, isError: true)
            return
        case .success(let (cfg, pwd)):
            AppState.shared.saveServer(cfg, password: pwd)
            persistCustomProxyPasswordIfNeeded(for: cfg)
            if cfg.kind == .s3 {
                let token = s3SessionTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                S3Client.saveSessionToken(token.isEmpty ? nil : token, for: cfg)
            }
            editingServerID = cfg.id
            editingDisabledSkipPresetKeys = cfg.disabledSkipPresetKeys
            editingCustomSkipRules = cfg.customSkipRules
            reloadSaved(selectingServerID: cfg.id)
            showStatus("✓ Saved \"\(cfg.name)\"", color: theme.success, isError: false, priority: .medium)
        }
    }

    private func completeConnect(config: ServerConnectionConfig, password: String?, sessionToken: String? = nil) {
        lastValidationError = nil
        let trimmedToken = config.kind == .s3 ? sessionToken?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let effectiveSessionToken = (trimmedToken?.isEmpty == false) ? trimmedToken : nil
        if saveServerCheck.isChecked {
            AppState.shared.saveServer(config, password: password)
            persistCustomProxyPasswordIfNeeded(for: config)
            if config.kind == .s3 {
                S3Client.saveSessionToken(effectiveSessionToken, for: config)
            }
        }
        onConnectWithSessionToken?(config, password, effectiveSessionToken)
        onConnect?(config, password)
        window?.close()
    }

    @objc private func saveAsDropletClicked() {
        let theme = AppState.shared.resolvedTheme
        switch buildValidatedConfig() {
        case .failure(let err):
            showStatus(err.message, color: theme.danger, isError: true)
            return
        case .success(let (cfg, pwd)):
            guard DropletExportService.isSupportedProtocol(cfg.kind) else {
                let reason =
                    DropletExportService.unsupportedReason(for: cfg.kind)
                    ?? GotooL10n.text(
                        "droplet.error.unsupportedProtocolGeneric",
                        defaultValue: "Upload droplets are only supported for SFTP, WebDAV, and FTP servers."
                    )
                showStatus(reason, color: theme.danger, isError: true)
                return
            }
            lastValidationError = nil
            AppState.shared.saveServer(cfg, password: pwd)
            persistCustomProxyPasswordIfNeeded(for: cfg)
            editingServerID = cfg.id
            editingDisabledSkipPresetKeys = cfg.disabledSkipPresetKeys
            editingCustomSkipRules = cfg.customSkipRules
            reloadSaved(selectingServerID: cfg.id)
            onExportDroplet?(cfg)
        }
    }
    @objc private func connect() {
        let theme = AppState.shared.resolvedTheme
        switch buildValidatedConfig() {
        case .failure(let err):
            showStatus(err.message, color: theme.danger, isError: true)
            return
        case .success(let (cfg, pwd)):
            cancelActiveTestTask()
            let generation = testGeneration
            isTestingConnection = true
            testConnectionBtn.isEnabled = false
            connectBtn.isEnabled = false
            showStatus("Verifying \(cfg.kind.rawValue) connection…", color: theme.inkSecondary, priority: .low)
            let tsStatus = AppState.shared.tailscaleStatus
            let route = TailscaleService.resolveDialRoute(forHost: cfg.host, snapshot: tsStatus)
            let localIdentity = LocalHostIdentity.current(tailscale: tsStatus)
            let s3SessionToken: String? =
                cfg.kind == .s3
                ? s3SessionTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                : nil
            let testerWithToken = connectionTesterWithSessionTokenForTesting
            let tester = connectionTesterForTesting
            activeTestTask = Task { @MainActor [weak self] in
                let res: Result<String, FileOpError>
                if let testerWithToken {
                    res = await testerWithToken(cfg, pwd, s3SessionToken, route, localIdentity)
                } else if let tester {
                    res = await tester(cfg, pwd, route, localIdentity)
                } else {
                    res = await NetworkService.testConnection(
                        config: cfg,
                        password: pwd,
                        s3SessionToken: s3SessionToken,
                        tailscaleRoute: route,
                        localIdentity: localIdentity
                    )
                }
                guard let self, !Task.isCancelled, self.testGeneration == generation else { return }
                self.activeTestTask = nil
                self.isTestingConnection = false
                self.testConnectionBtn.isEnabled = true
                self.connectBtn.isEnabled = true
                switch res {
                case .success:
                    self.completeConnect(config: cfg, password: pwd, sessionToken: s3SessionToken)
                case .failure(let err):
                    self.showStatus("✗ \(err.message)", color: AppState.shared.resolvedTheme.danger, isError: true)
                    if let mismatch = err.sshHostKeyMismatch {
                        let outcome = await self.runHostKeyRecovery(mismatch: mismatch)
                        guard !Task.isCancelled, self.testGeneration == generation else { return }
                        switch outcome {
                        case .cancelled:
                            break
                        case .succeeded:
                            self.connect()
                        case .failed(let recoveryErr):
                            self.showStatus("✗ \(recoveryErr.message)", color: AppState.shared.resolvedTheme.danger, isError: true)
                        }
                    }
                }
            }
        }
    }
}

/// Accessory view embedded in the droplet export `NSSavePanel` for configuring optional remote path override and conflict policy.
@MainActor
public final class DropletSaveAccessoryView: NSView, TextScaleResponsive {
    internal let formView: GotooAccessoryFormView
    private let remotePathField = GotooCapsuleTextField(frame: .zero)
    private let conflictPopUp = GotooPopUpButton(frame: .zero)

    public var remotePathOverride: String? {
        let trimmed = remotePathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public var selectedConflictPolicy: ConflictPolicyOption {
        conflictPopUp.selectedCase(from: ConflictPolicyOption.allCases) ?? .ask
    }

    public init(
        defaultRemotePath: String,
        defaultConflictPolicy: ConflictPolicyOption
    ) {
        let theme = AppState.shared.resolvedTheme
        formView = GotooAccessoryFormView(
            baseWidth: 420,
            maxWidth: 540,
            baseLabelWidth: 112,
            baseControlHeight: 26,
            baseRowSpacing: 8,
            baseHorizontalPadding: 14,
            baseVerticalPadding: 12,
            baseFontSize: 11.5,
            labelAlignment: .right,
            labelTextColor: theme.inkSecondary
        )
        super.init(frame: NSRect(x: 0, y: 0, width: 420, height: 84))

        conflictPopUp.setCases(ConflictPolicyOption.allCases, selected: defaultConflictPolicy, title: \.localizedTitle)
        formView.addLabeledCapsuleTextField(
            labelText: GotooL10n.text("droplet.savePanel.remotePathLabel", defaultValue: "Remote Path"),
            field: remotePathField,
            placeholder: defaultRemotePath.isEmpty ? "/" : defaultRemotePath
        )
        formView.addLabeledGotooPopUp(
            labelText: GotooL10n.text("droplet.savePanel.conflictPolicyLabel", defaultValue: "Conflict Policy"),
            popUp: conflictPopUp
        )

        addSubview(formView)
        applyTextScale()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var intrinsicContentSize: NSSize { formView.intrinsicContentSize }

    public override func layout() {
        super.layout()
        formView.frame = bounds
        formView.layoutSubtreeIfNeeded()
    }

    public func applyTextScale() {
        formView.labelTextColor = AppState.shared.resolvedTheme.inkSecondary
        formView.applyTextScale()
        let desired = formView.preferredFormSize
        let targetWidth = superview != nil ? max(bounds.width, desired.width) : desired.width
        let targetSize = NSSize(width: targetWidth, height: desired.height)
        if abs(frame.size.width - targetSize.width) > 0.5 || abs(frame.size.height - targetSize.height) > 0.5 {
            frame.size = targetSize
        }
        formView.frame = bounds
        formView.layoutSubtreeIfNeeded()
        invalidateIntrinsicContentSize()
        needsLayout = true
    }
}

// MARK: - SSH 快速连接弹窗（支持 user@host[:port]、Tailscale 节点与 ~/.ssh/config）

@MainActor
public final class SSHQuickConnectWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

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
    let tsSSHCheck = GotooCheckBox(
        title: GotooL10n.text("sshQuickConnect.preferTailscaleSSH", defaultValue: "Prefer Tailscale SSH"),
        isChecked: false
    )
    let errorLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), alignment: .left)
    let cancelBtn = GotooPillButton(
        title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        style: .neutral,
        tooltip: GotooL10n.text("sshQuickConnect.cancelTooltip", defaultValue: "Cancel (Esc)")
    )
    let extBtn = GotooPillButton(
        title: GotooL10n.text("sshQuickConnect.externalTerminal", defaultValue: "External Terminal"),
        style: .neutral,
        tooltip: GotooL10n.text("sshQuickConnect.externalTerminalTooltip", defaultValue: "Open SSH in external terminal")
    )
    let embBtn = GotooPillButton(
        title: GotooL10n.text("sshQuickConnect.embeddedTerminal", defaultValue: "Connect in Terminal"),
        style: .accent,
        tooltip: GotooL10n.text("sshQuickConnect.embeddedTerminalTooltip", defaultValue: "Connect in embedded terminal (↵)")
    )
    public private(set) var formRowViews: [(label: NSTextField, control: NSView)] = []
    public private(set) var lastValidationError: String?

    private var presetTargets: [(label: String, target: SSHLaunchTarget)] = []
    private var sshKeys: [NetworkService.SSHIdentityCandidate] = []
    private var selectedPresetTarget: SSHLaunchTarget?
    private var selectedPresetDefaultKeyPath: String?
    private var headerTitleLabel: NSTextField?
    private var headerSubLabel: NSTextField?
    private var portLabel: NSTextField?

    public init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 472, height: 344),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("sshQuickConnect.windowTitle", defaultValue: "SSH Quick Connect")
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
        applyTextScale()
    }

    public func applyTextScale() {
        guard let win = window, let content = win.contentView else { return }

        let titleFont = DesignTokens.fontTitle(15)
        let subFont = DesignTokens.fontSmall(11)
        let labelFont = DesignTokens.fontSmall(11.5)
        let errorFont = DesignTokens.fontSmall(11)
        let buttonFont = DesignTokens.fontMedium(11)

        headerTitleLabel?.font = titleFont
        headerSubLabel?.font = subFont
        for row in formRowViews {
            row.label.font = labelFont
        }
        errorLabel.font = errorFont
        for field in [targetField, portField, jumpField, remotePathField] {
            field.applyTextScale()
        }
        presetPopUp.applyTextScale()
        keyPopUp.applyTextScale()
        tsSSHCheck.applyTextScale()
        cancelBtn.font = buttonFont
        extBtn.font = buttonFont
        embBtn.font = buttonFont

        let fieldH = GotooScaledSheetLayout.controlHeight(26)
        let checkH = max(
            GotooScaledSheetLayout.controlHeight(DesignTokens.minPointerTargetSize),
            ceil(tsSSHCheck.intrinsicContentSize.height)
        )
        let btnH = GotooScaledSheetLayout.controlHeight(28)
        let errorH = max(btnH, GotooScaledSheetLayout.singleLineHeight(for: errorFont, minimum: 20))
        let rowGap = GotooScaledSheetLayout.rowSpacing(10)
        let cardPadV = GotooScaledSheetLayout.rowSpacing(12)
        let footerBottom = GotooScaledSheetLayout.rowSpacing(14)
        let footerGap = GotooScaledSheetLayout.rowSpacing(10)
        let footerHeight = footerBottom + max(btnH, errorH) + footerGap

        let leftRowLabels = Array(formRowViews.prefix(5).map(\.label))
        let labelW = GotooScaledSheetLayout.labelWidth(for: leftRowLabels, minimum: 76, padding: 6)
        let fieldX = 24 + labelW + 8
        let portLblW = portLabel.map { ceil($0.intrinsicContentSize.width) + 4 } ?? GotooScaledSheetLayout.textHeight(32)
        let portFieldW = GotooScaledSheetLayout.textHeight(64)
        let checkW = ceil(tsSSHCheck.intrinsicContentSize.width) + 8

        let cancelW = GotooScaledSheetLayout.buttonWidth(for: cancelBtn, minimum: 74, extraPadding: 8)
        let extW = GotooScaledSheetLayout.buttonWidth(for: extBtn, minimum: 92, extraPadding: 8)
        let embW = GotooScaledSheetLayout.buttonWidth(for: embBtn, minimum: 102, extraPadding: 8)
        let buttonsTotalW = cancelW + 8 + extW + 8 + embW
        let minErrorW = GotooScaledSheetLayout.textHeight(100)
        let footerRequiredW = 16 + minErrorW + 12 + buttonsTotalW + 16

        let targetRowMinW = GotooScaledSheetLayout.textHeight(160) + 8 + portLblW + 6 + portFieldW
        let formRequiredW = fieldX + max(checkW, targetRowMinW) + 28
        let desiredW = max(GotooScaledSheetLayout.textHeight(472), max(footerRequiredW, formRequiredW))

        let widthBounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: 344),
            minSize: NSSize(width: 472, height: 344),
            for: win
        )
        let headerInnerW = max(180, widthBounded.width - 40)
        let titleH = GotooScaledSheetLayout.singleLineHeight(for: titleFont, minimum: GotooScaledSheetLayout.textHeight(20))
        let subH = GotooScaledSheetLayout.wrappingTextHeight(
            for: headerSubLabel?.stringValue ?? "",
            font: subFont,
            width: headerInnerW,
            minimum: GotooScaledSheetLayout.singleLineHeight(for: subFont, minimum: 16)
        )
        let headerTopPad: CGFloat = 10
        let headerGap: CGFloat = 2
        let headerBottomPad: CGFloat = 10
        let headerAreaH = headerTopPad + titleH + headerGap + subH + headerBottomPad

        let cardContentH = cardPadV + 5 * fieldH + 4 * rowGap + rowGap + checkH + cardPadV
        let desiredH = max(344, headerAreaH + cardContentH + footerHeight)
        let bounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: desiredH),
            minSize: NSSize(width: 472, height: 344),
            for: win
        )

        GotooScaledSheetLayout.applyContentSize(bounded, to: win)

        let width = content.bounds.width
        let height = content.bounds.height

        let titleY = height - headerTopPad - titleH
        headerTitleLabel?.frame = NSRect(x: 20, y: titleY, width: width - 40, height: titleH)
        let subY = titleY - headerGap - subH
        headerSubLabel?.frame = NSRect(x: 20, y: subY, width: width - 40, height: subH)

        let cardBottomY = footerHeight
        let cardTopY = subY - headerBottomPad
        let actualCardH = max(cardContentH, cardTopY - cardBottomY)
        card.frame = NSRect(x: 16, y: cardBottomY, width: width - 32, height: actualCardH)

        let fieldW = max(160, width - fieldX - 28)
        let targetW = max(100, fieldW - portLblW - portFieldW - 14)

        var y = card.frame.maxY - cardPadV - fieldH
        let primaryRows: [(Int, CGFloat)] = [
            (0, fieldW),
            (1, targetW),
            (2, fieldW),
            (3, fieldW),
            (4, fieldW),
        ]
        for (idx, rowW) in primaryRows {
            if let pair = formRowViews[safe: idx] {
                pair.label.frame = NSRect(x: 24, y: y, width: labelW, height: fieldH)
                pair.control.frame = NSRect(x: fieldX, y: y, width: rowW, height: fieldH)
            }
            if idx == 1 {
                let portLblX = fieldX + targetW + 8
                portLabel?.frame = NSRect(x: portLblX, y: y, width: portLblW, height: fieldH)
                portField.frame = NSRect(x: portLblX + portLblW + 6, y: y, width: portFieldW, height: fieldH)
            }
            if idx < 4 {
                y -= (rowGap + fieldH)
            }
        }

        let checkY = y - rowGap - checkH
        tsSSHCheck.frame = NSRect(x: fieldX, y: checkY, width: min(fieldW, max(checkW, 220)), height: checkH)

        embBtn.frame = NSRect(x: width - 16 - embW, y: footerBottom, width: embW, height: btnH)
        extBtn.frame = NSRect(x: embBtn.frame.minX - 8 - extW, y: footerBottom, width: extW, height: btnH)
        cancelBtn.frame = NSRect(x: extBtn.frame.minX - 8 - cancelW, y: footerBottom, width: cancelW, height: btnH)
        let errW = max(60, cancelBtn.frame.minX - 12 - 16)
        errorLabel.frame = NSRect(x: 16, y: footerBottom + floor((btnH - errorH) / 2), width: errW, height: errorH)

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

        let title = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("sshQuickConnect.windowTitle", defaultValue: "SSH Quick Connect"),
            font: DesignTokens.fontTitle(15),
            alignment: .left
        )
        title.textColor = theme.inkPrimary
        headerTitleLabel = title
        content.addSubview(title)

        let sub = NSTextField(
            wrappingLabelWithString: GotooL10n.text(
                "sshQuickConnect.subtitle",
                defaultValue: "Enter user@host[:port], or choose a Tailscale or ~/.ssh/config host"
            )
        )
        sub.font = DesignTokens.fontSmall(11)
        sub.textColor = theme.inkTertiary
        sub.alignment = .left
        headerSubLabel = sub
        content.addSubview(sub)

        content.addSubview(card)

        presetPopUp.onSelect = { [weak self] _, _ in self?.presetPicked() }
        targetField.placeholderString = GotooL10n.text("sshQuickConnect.targetPlaceholder", defaultValue: "e.g. ubuntu@prod-server or 100.64.0.10")
        portField.stringValue = "22"
        jumpField.placeholderString = GotooL10n.text("sshQuickConnect.jumpPlaceholder", defaultValue: "Optional ProxyJump, e.g. bastion")
        remotePathField.placeholderString = GotooL10n.text(
            "sshQuickConnect.remotePathPlaceholder",
            defaultValue: "Optional initial remote folder, e.g. ~/workspace"
        )

        formRowViews.removeAll()
        let rows: [(String, NSView)] = [
            (GotooL10n.text("sshQuickConnect.quickSelectLabel", defaultValue: "Quick Select"), presetPopUp),
            (GotooL10n.text("sshQuickConnect.targetLabel", defaultValue: "Target"), targetField),
            (GotooL10n.text("connectServer.sshKeyLabel", defaultValue: "SSH Key"), keyPopUp),
            (GotooL10n.text("connectServer.proxyJumpLabel", defaultValue: "Jump Host"), jumpField),
            (GotooL10n.text("sshQuickConnect.initialPathLabel", defaultValue: "Initial Path"), remotePathField),
        ]
        for (labelText, control) in rows {
            let l = NSTextField.gotooOpticallyCenteredLabel(
                labelText,
                font: DesignTokens.fontSmall(11.5),
                alignment: .right
            )
            l.textColor = theme.inkSecondary
            content.addSubview(l)

            GotooAccessibilityHelpers.associateLabel(l, with: control, fallbackLabel: labelText)
            content.addSubview(control)
            formRowViews.append((label: l, control: control))
        }

        let portLbl = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("connectServer.portLabel", defaultValue: "Port"),
            font: DesignTokens.fontSmall(11.5),
            alignment: .right
        )
        portLbl.textColor = theme.inkSecondary
        portLabel = portLbl
        content.addSubview(portLbl)

        GotooAccessibilityHelpers.associateLabel(portLbl, with: portField)
        content.addSubview(portField)
        formRowViews.append((label: portLbl, control: portField))

        content.addSubview(tsSSHCheck)

        errorLabel.textColor = theme.danger
        errorLabel.isHidden = true
        content.addSubview(errorLabel)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        cancelBtn.toolTip = GotooL10n.text("sshQuickConnect.cancelTooltip", defaultValue: "Cancel (Esc)")

        extBtn.target = self
        extBtn.action = #selector(connectExternal)
        extBtn.toolTip = GotooL10n.text("sshQuickConnect.externalTerminalTooltip", defaultValue: "Open SSH in external terminal")

        embBtn.target = self
        embBtn.action = #selector(connectEmbedded)
        embBtn.keyEquivalent = "\r"
        embBtn.toolTip = GotooL10n.text("sshQuickConnect.embeddedTerminalTooltip", defaultValue: "Connect in embedded terminal (↵)")

        content.addSubview(cancelBtn)
        content.addSubview(extBtn)
        content.addSubview(embBtn)
    }

    private func reloadPresetsAndKeys() {
        presetTargets.removeAll()
        var titles = [GotooL10n.text("sshQuickConnect.manualEntry", defaultValue: "Enter connection details manually")]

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
            let suffix =
                localIdentity.classify(serverConfig: srv).isLocal
                ? GotooL10n.format("sshQuickConnect.localHostFormat", defaultValue: "Local · %@", srv.host)
                : srv.host
            presetTargets.append((srv.name, target))
            titles.append(GotooL10n.format("sshQuickConnect.savedPresetFormat", defaultValue: "Saved · %@ (%@)", srv.name, suffix))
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
        var keyTitles = [GotooL10n.text("sshQuickConnect.keyAuto", defaultValue: "Auto / ssh-agent")]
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
            showValidationError(GotooL10n.text("sshQuickConnect.error.invalidTargetOrPort", defaultValue: "Please enter a valid target and port"))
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
            showValidationError(GotooL10n.text("sshQuickConnect.error.invalidTargetOrPort", defaultValue: "Please enter a valid target and port"))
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
public final class ArchivePasswordPromptSheetController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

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

        formCard.showsShadow = false
        content.addSubview(formCard)

        content.addSubview(titleLabel)

        subtitleLabel.font = DesignTokens.fontSmall(11.5)
        content.addSubview(subtitleLabel)

        content.addSubview(passwordLabel)

        passwordField.placeholderString = GotooL10n.text(
            "archive.password.placeholder",
            defaultValue: "Enter archive password"
        )
        passwordField.onTextChanged = { [weak self] _ in
            self?.clearError()
        }
        passwordField.onSubmit = { [weak self] _ in
            self?.confirmClicked()
        }
        GotooAccessibilityHelpers.associateLabel(passwordLabel, with: passwordField)
        content.addSubview(passwordField)

        errorLabel.isHidden = true
        content.addSubview(errorLabel)

        content.addSubview(footerDivider)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancelClicked)
        confirmBtn.target = self
        confirmBtn.action = #selector(confirmClicked)
        confirmBtn.keyEquivalent = "\r"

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
        applyTextScale()
    }

    public func applyTextScale() {
        guard let win = window, let content = win.contentView else { return }

        let titleFont = DesignTokens.fontSection(13)
        let subtitleFont = DesignTokens.fontSmall(11.5)
        let labelFont = DesignTokens.fontSmall(11.5)
        let errorFont = DesignTokens.fontSmall(11)
        let buttonFont = DesignTokens.fontMedium(11)

        titleLabel.font = titleFont
        subtitleLabel.font = subtitleFont
        passwordLabel.font = labelFont
        passwordField.applyTextScale()
        errorLabel.font = errorFont
        cancelBtn.font = buttonFont
        confirmBtn.font = buttonFont

        let titleH = GotooScaledSheetLayout.singleLineHeight(for: titleFont, minimum: GotooScaledSheetLayout.textHeight(18))
        let fieldH = GotooScaledSheetLayout.controlHeight(26)
        let errorH = GotooScaledSheetLayout.singleLineHeight(for: errorFont, minimum: GotooScaledSheetLayout.textHeight(18))
        let btnH = GotooScaledSheetLayout.controlHeight(28)

        let footerBottom = GotooScaledSheetLayout.rowSpacing(10)
        let footerTop = GotooScaledSheetLayout.rowSpacing(8)
        let footerHeight = footerBottom + btnH + footerTop
        let cardGapBottom = GotooScaledSheetLayout.rowSpacing(8)
        let cardTopMargin = GotooScaledSheetLayout.rowSpacing(16)
        let cardPadTop = GotooScaledSheetLayout.rowSpacing(12)
        let cardPadBottom = GotooScaledSheetLayout.rowSpacing(8)
        let titleSubGap = GotooScaledSheetLayout.rowSpacing(4)
        let subFieldGap = GotooScaledSheetLayout.rowSpacing(10)
        let fieldErrorGap = GotooScaledSheetLayout.rowSpacing(6)

        let labelW = GotooScaledSheetLayout.labelWidth(for: [passwordLabel], minimum: 64, padding: 6)
        let fieldX = 28 + labelW + 10
        let okW = GotooScaledSheetLayout.buttonWidth(for: confirmBtn, minimum: 84, extraPadding: 10)
        let cancelW = GotooScaledSheetLayout.buttonWidth(for: cancelBtn, minimum: 76, extraPadding: 10)

        let desiredW = max(
            GotooScaledSheetLayout.textHeight(420),
            max(fieldX + GotooScaledSheetLayout.textHeight(180) + 28, okW + cancelW + 8 + 32)
        )
        let widthBounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: 204),
            minSize: NSSize(width: 420, height: 204),
            for: win
        )
        let innerW = max(180, widthBounded.width - 56)
        let subtitleH = GotooScaledSheetLayout.wrappingTextHeight(
            for: subtitleLabel.stringValue,
            font: subtitleFont,
            width: innerW,
            minimum: GotooScaledSheetLayout.textHeight(34)
        )
        let cardH = cardPadTop + titleH + titleSubGap + subtitleH + subFieldGap + fieldH + fieldErrorGap + errorH + cardPadBottom
        let desiredH = max(204, footerHeight + cardGapBottom + cardH + cardTopMargin)
        let bounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: desiredH),
            minSize: NSSize(width: 420, height: 204),
            for: win
        )

        GotooScaledSheetLayout.applyContentSize(bounded, to: win)

        let width = content.bounds.width
        let height = content.bounds.height

        footerDivider.frame = NSRect(x: 0, y: footerHeight, width: width, height: DesignTokens.strokeHairline)
        confirmBtn.frame = NSRect(x: width - okW - 16, y: footerBottom, width: okW, height: btnH)
        cancelBtn.frame = NSRect(x: confirmBtn.frame.minX - cancelW - 8, y: footerBottom, width: cancelW, height: btnH)

        let cardBottomY = footerHeight + cardGapBottom
        let actualCardH = max(cardH, height - cardBottomY - cardTopMargin)
        formCard.frame = NSRect(x: 16, y: cardBottomY, width: width - 32, height: actualCardH)

        let contentW = max(160, width - 56)
        let fieldW = max(140, width - fieldX - 28)

        let titleY = formCard.frame.maxY - cardPadTop - titleH
        titleLabel.frame = NSRect(x: 28, y: titleY, width: contentW, height: titleH)

        let subtitleY = titleY - titleSubGap - subtitleH
        subtitleLabel.frame = NSRect(x: 28, y: subtitleY, width: contentW, height: subtitleH)

        let fieldY = subtitleY - subFieldGap - fieldH
        passwordLabel.frame = NSRect(x: 28, y: fieldY, width: labelW, height: fieldH)
        passwordField.frame = NSRect(x: fieldX, y: fieldY, width: fieldW, height: fieldH)

        let errorY = fieldY - fieldErrorGap - errorH
        errorLabel.frame = NSRect(x: fieldX, y: errorY, width: fieldW, height: errorH)

        content.needsLayout = true
        content.needsDisplay = true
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

// MARK: - Split File Sheet

@MainActor
public final class SplitFileWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public enum SizingModeOption: CaseIterable, Equatable, Sendable {
        case preset
        case customSize
        case partCount

        public var localizedTitle: String {
            switch self {
            case .preset:
                return GotooL10n.text("fileTools.split.mode.preset", defaultValue: "Size Preset")
            case .customSize:
                return GotooL10n.text("fileTools.split.mode.customSize", defaultValue: "Custom Size")
            case .partCount:
                return GotooL10n.text("fileTools.split.mode.partCount", defaultValue: "Number of Parts")
            }
        }
    }

    public var onConfirm: ((FileSplitCombineService.SplitOptions) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    public private(set) var lastValidationError: String?

    public let sourceURL: URL
    public let sourceSize: Int64
    public private(set) var destinationDirectory: URL

    private let formCard = GotooCardView(frame: .zero)
    private let formScrollView = NSScrollView(frame: .zero)
    private let formDocumentView = FlippedView(frame: .zero)

    private let sourceLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.split.label.source", defaultValue: "Source File"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let sourceValueLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(12),
        alignment: .left
    )
    private let modeLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.split.label.mode", defaultValue: "Split By"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    internal let modePopUp = GotooPopUpButton(frame: .zero)
    private let sizeLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.split.label.size", defaultValue: "Part Size"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    internal let presetPopUp = GotooPopUpButton(frame: .zero)
    internal let customSizeField = GotooCapsuleTextField(frame: .zero)
    internal let unitPopUp = GotooPopUpButton(frame: .zero)
    internal let partCountField = GotooCapsuleTextField(frame: .zero)

    private let destinationLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.split.label.destination", defaultValue: "Destination"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    internal let destinationField = GotooCapsuleTextField(frame: .zero)
    private let browseBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.splitCombine.browse", defaultValue: "Browse…"),
        style: .neutral
    )

    internal let generateCRCCheck = GotooCheckBox(
        title: GotooL10n.text("fileTools.split.generateCRC", defaultValue: "Generate .crc checksum file (CRC32)"),
        isChecked: true
    )
    internal let overwriteCheck = GotooCheckBox(
        title: GotooL10n.text("fileTools.splitCombine.allowOverwrite", defaultValue: "Overwrite existing files in destination"),
        isChecked: false
    )

    internal let summaryLabel = NSTextField(wrappingLabelWithString: "")
    internal let validationErrorLabel = NSTextField(wrappingLabelWithString: "")

    private let cancelBtn = GotooPillButton(
        title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        style: .neutral
    )
    internal let okBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.split.apply", defaultValue: "Split"),
        style: .accent
    )

    internal var visibleScreenFrameOverrideForTesting: NSRect?
    internal var formCardForTesting: GotooCardView { formCard }
    internal var formScrollViewForTesting: NSScrollView { formScrollView }
    internal var formDocumentViewForTesting: NSView { formDocumentView }
    internal var sourceLabelForTesting: NSTextField { sourceLabel }
    internal var sourceValueLabelForTesting: NSTextField { sourceValueLabel }
    internal var cancelBtnForTesting: GotooPillButton { cancelBtn }

    private var formLabels: [NSTextField] {
        [sourceLabel, modeLabel, sizeLabel, destinationLabel]
    }

    public init(sourceURL: URL, sourceSize: Int64, defaultDestination: URL) {
        self.sourceURL = sourceURL
        self.sourceSize = max(0, sourceSize)
        self.destinationDirectory = defaultDestination

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 492, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("fileTools.split.title", defaultValue: "Split File")
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self

        guard let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        formCard.showsShadow = false
        content.addSubview(formCard)

        formScrollView.drawsBackground = false
        formScrollView.borderType = .noBorder
        formScrollView.hasVerticalScroller = true
        formScrollView.hasHorizontalScroller = false
        formScrollView.autohidesScrollers = true
        formScrollView.documentView = formDocumentView
        content.addSubview(formScrollView)

        for label in formLabels {
            label.textColor = theme.inkSecondary
            formDocumentView.addSubview(label)
        }

        sourceValueLabel.stringValue = "\(sourceURL.lastPathComponent) (\(FileSizeFormatter.formatCompact(self.sourceSize)))"
        sourceValueLabel.lineBreakMode = .byTruncatingMiddle
        sourceValueLabel.toolTip = sourceURL.path
        sourceValueLabel.textColor = theme.inkPrimary

        modePopUp.setCases(SizingModeOption.allCases, selected: .preset, title: \.localizedTitle)
        modePopUp.onSelect = { [weak self] _, _ in
            self?.updateDynamicControls()
        }

        presetPopUp.setCases(FileSplitCombineService.SplitSizePreset.allCases, selected: .mb100, title: \.localizedTitle)
        presetPopUp.onSelect = { [weak self] _, _ in
            self?.refreshPlanSummary()
        }

        customSizeField.stringValue = "100"
        customSizeField.placeholderString = "100"
        customSizeField.onTextChanged = { [weak self] _ in
            self?.refreshPlanSummary()
        }
        customSizeField.onSubmit = { [weak self] _ in self?.confirm() }

        unitPopUp.setCases(FileSplitCombineService.SplitSizeUnit.allCases, selected: .mb, title: \.localizedTitle)
        unitPopUp.onSelect = { [weak self] _, _ in
            self?.refreshPlanSummary()
        }

        partCountField.stringValue = "4"
        partCountField.placeholderString = "4"
        partCountField.onTextChanged = { [weak self] _ in
            self?.refreshPlanSummary()
        }
        partCountField.onSubmit = { [weak self] _ in self?.confirm() }

        destinationField.stringValue = defaultDestination.path
        destinationField.placeholderString = GotooL10n.text(
            "fileTools.splitCombine.destinationPlaceholder",
            defaultValue: "Destination folder path"
        )
        destinationField.onTextChanged = { [weak self] newText in
            let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                self?.destinationDirectory = URL(fileURLWithPath: trimmed)
            }
            self?.refreshPlanSummary()
        }
        destinationField.onSubmit = { [weak self] _ in self?.confirm() }

        browseBtn.target = self
        browseBtn.action = #selector(browseDestination)

        generateCRCCheck.onToggle = { [weak self] _ in
            self?.refreshPlanSummary()
        }
        overwriteCheck.onToggle = { [weak self] _ in
            self?.refreshPlanSummary()
        }

        summaryLabel.font = DesignTokens.fontSmall(11)
        summaryLabel.textColor = theme.inkSecondary
        summaryLabel.alignment = .left

        validationErrorLabel.font = DesignTokens.fontSmall(11)
        validationErrorLabel.textColor = theme.danger
        validationErrorLabel.alignment = .left
        validationErrorLabel.isHidden = true

        GotooAccessibilityHelpers.associateLabel(sourceLabel, with: sourceValueLabel)
        GotooAccessibilityHelpers.associateLabel(modeLabel, with: modePopUp)
        GotooAccessibilityHelpers.associateLabel(sizeLabel, with: presetPopUp)
        GotooAccessibilityHelpers.associateLabel(
            sizeLabel,
            with: unitPopUp,
            fallbackLabel: GotooL10n.text("fileTools.split.unitA11yLabel", defaultValue: "Part Size Unit")
        )
        GotooAccessibilityHelpers.associateLabel(destinationLabel, with: destinationField)

        for v: NSView in [
            sourceValueLabel,
            modePopUp,
            presetPopUp,
            customSizeField,
            unitPopUp,
            partCountField,
            destinationField,
            browseBtn,
            generateCRCCheck,
            overwriteCheck,
            summaryLabel,
            validationErrorLabel,
        ] {
            formDocumentView.addSubview(v)
        }

        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        okBtn.target = self
        okBtn.action = #selector(confirm)
        okBtn.keyEquivalent = "\r"
        content.addSubview(cancelBtn)
        content.addSubview(okBtn)

        registerForThemeUpdates()
        updateDynamicControls(rebuildLoop: false)
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func preferredInitialFirstResponder() -> NSView? {
        switch selectedMode {
        case .preset: return presetPopUp
        case .customSize: return customSizeField.textField
        case .partCount: return partCountField.textField
        }
    }

    public var selectedMode: SizingModeOption {
        modePopUp.selectedCase(from: SizingModeOption.allCases) ?? .preset
    }

    public var selectedPreset: FileSplitCombineService.SplitSizePreset {
        presetPopUp.selectedCase(from: FileSplitCombineService.SplitSizePreset.allCases) ?? .mb100
    }

    public var selectedUnit: FileSplitCombineService.SplitSizeUnit {
        unitPopUp.selectedCase(from: FileSplitCombineService.SplitSizeUnit.allCases) ?? .mb
    }

    public func currentSplitOptions() -> FileSplitCombineService.SplitOptions? {
        let destPath = destinationField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !destPath.isEmpty else { return nil }
        let destURL = URL(fileURLWithPath: destPath)

        let sizingMode: FileSplitCombineService.SplitSizingMode
        switch selectedMode {
        case .preset:
            sizingMode = .preset(selectedPreset)
        case .customSize:
            let trimmed = customSizeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let value = Int64(trimmed), value > 0 else { return nil }
            sizingMode = .custom(value: value, unit: selectedUnit)
        case .partCount:
            let trimmed = partCountField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let count = Int(trimmed), count >= 1 else { return nil }
            sizingMode = .partCount(count)
        }

        return FileSplitCombineService.SplitOptions(
            sourceURL: sourceURL,
            destinationDirectory: destURL,
            sizingMode: sizingMode,
            generateCRCFile: generateCRCCheck.isChecked,
            allowOverwrite: overwriteCheck.isChecked
        )
    }

    internal func selectModeForTesting(_ mode: SizingModeOption) {
        modePopUp.selectCase(mode, in: SizingModeOption.allCases)
        updateDynamicControls()
    }

    internal func selectPresetForTesting(_ preset: FileSplitCombineService.SplitSizePreset) {
        presetPopUp.selectCase(preset, in: FileSplitCombineService.SplitSizePreset.allCases)
        refreshPlanSummary()
    }

    internal func triggerConfirmForTesting() {
        confirm()
    }

    private func updateDynamicControls(rebuildLoop: Bool = true) {
        let mode = selectedMode
        let activeControl: NSView
        switch mode {
        case .preset:
            activeControl = presetPopUp
        case .customSize:
            activeControl = customSizeField.textField
        case .partCount:
            activeControl = partCountField.textField
        }

        let applyModeMutation = {
            self.presetPopUp.isHidden = mode != .preset
            self.customSizeField.isHidden = mode != .customSize
            self.unitPopUp.isHidden = mode != .customSize
            self.partCountField.isHidden = mode != .partCount

            switch mode {
            case .preset:
                self.sizeLabel.stringValue = GotooL10n.text("fileTools.split.label.preset", defaultValue: "Preset")
                GotooAccessibilityHelpers.associateLabel(self.sizeLabel, with: self.presetPopUp)
            case .customSize:
                self.sizeLabel.stringValue = GotooL10n.text("fileTools.split.label.customSize", defaultValue: "Part Size")
                GotooAccessibilityHelpers.associateLabel(self.sizeLabel, with: self.customSizeField)
                GotooAccessibilityHelpers.associateLabel(
                    self.sizeLabel,
                    with: self.unitPopUp,
                    fallbackLabel: GotooL10n.text("fileTools.split.unitA11yLabel", defaultValue: "Part Size Unit")
                )
            case .partCount:
                self.sizeLabel.stringValue = GotooL10n.text("fileTools.split.label.partCount", defaultValue: "Parts")
                GotooAccessibilityHelpers.associateLabel(self.sizeLabel, with: self.partCountField)
            }

            self.refreshPlanSummary()
            self.applyTextScale()
        }

        if rebuildLoop {
            performFocusPreservingMutation(
                fallbackFirstResponders: [activeControl, modePopUp],
                applyModeMutation
            )
        } else {
            applyModeMutation()
        }
    }

    private func refreshPlanSummary() {
        defer {
            applyTextScale()
            if !validationErrorLabel.isHidden && !validationErrorLabel.stringValue.isEmpty {
                formDocumentView.scrollToVisible(validationErrorLabel.frame.insetBy(dx: 0, dy: -6))
            }
        }

        let destPath = destinationField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if destPath.isEmpty {
            summaryLabel.stringValue = ""
            showValidationError(
                GotooL10n.text(
                    "fileTools.splitCombine.error.emptyDestination",
                    defaultValue: "Choose a destination folder."
                ),
                announce: false
            )
            okBtn.isEnabled = false
            return
        }

        guard let options = currentSplitOptions() else {
            summaryLabel.stringValue = ""
            showValidationError(
                GotooL10n.text("fileTools.split.error.invalidParameters", defaultValue: "Enter a valid positive size or part count."),
                announce: false
            )
            okBtn.isEnabled = false
            return
        }

        switch FileSplitCombineService.planSplit(options: options) {
        case .success(let plan):
            var partsText = String(
                format: GotooL10n.text(
                    "fileTools.split.summaryFormat",
                    defaultValue: "%lld parts · up to %@ each"
                ),
                Int64(plan.partCount),
                FileSizeFormatter.formatCompact(plan.partSize)
            )
            if let free = plan.availableDestinationBytes {
                let freeText = String(
                    format: GotooL10n.text("fileTools.splitCombine.freeSpaceFormat", defaultValue: "%@ free"),
                    FileSizeFormatter.formatCompact(free)
                )
                partsText += " · \(freeText)"
            }
            summaryLabel.stringValue = partsText

            if !options.allowOverwrite && !plan.conflictingURLs.isEmpty {
                let names = plan.conflictingURLs.prefix(2).map(\.lastPathComponent).joined(separator: ", ")
                showValidationError(
                    String(
                        format: GotooL10n.text(
                            "fileTools.splitCombine.error.destinationExistsFormat",
                            defaultValue: "Destination already contains existing file(s): %@"
                        ),
                        names
                    ),
                    announce: false
                )
                okBtn.isEnabled = false
            } else {
                clearValidationError()
                okBtn.isEnabled = true
            }
        case .failure(let err):
            summaryLabel.stringValue = ""
            showValidationError(err.message, announce: false)
            okBtn.isEnabled = false
        }
    }

    private func showValidationError(_ message: String, announce: Bool) {
        lastValidationError = message
        validationErrorLabel.isHidden = false
        validationErrorLabel.toolTip = message
        validationErrorLabel.setAccessibleStatus(
            message,
            priority: .high,
            channel: .fileTools,
            service: announcementService,
            element: window,
            announce: announce
        )
    }

    private func clearValidationError() {
        lastValidationError = nil
        validationErrorLabel.stringValue = ""
        validationErrorLabel.toolTip = nil
        validationErrorLabel.isHidden = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        for label in formLabels {
            label.textColor = theme.inkSecondary
        }
        sourceValueLabel.textColor = theme.inkPrimary
        summaryLabel.textColor = theme.inkSecondary
        validationErrorLabel.textColor = theme.danger
        customSizeField.applyTheme()
        partCountField.applyTheme()
        destinationField.applyTheme()
        formCard.needsDisplay = true
        modePopUp.needsDisplay = true
        presetPopUp.needsDisplay = true
        unitPopUp.needsDisplay = true
        browseBtn.needsDisplay = true
        generateCRCCheck.needsDisplay = true
        overwriteCheck.needsDisplay = true
        cancelBtn.needsDisplay = true
        okBtn.needsDisplay = true
        applyTextScale()
    }

    public func applyTextScale() {
        guard let win = window, let content = win.contentView else { return }

        let labelFont = DesignTokens.fontSmall(11.5)
        let valueFont = DesignTokens.fontSmall(12)
        let hintFont = DesignTokens.fontSmall(11)
        let buttonFont = DesignTokens.fontMedium(11)

        for label in formLabels {
            label.font = labelFont
        }
        sourceValueLabel.font = valueFont
        summaryLabel.font = hintFont
        validationErrorLabel.font = hintFont
        modePopUp.applyTextScale()
        presetPopUp.applyTextScale()
        unitPopUp.applyTextScale()
        customSizeField.applyTextScale()
        partCountField.applyTextScale()
        destinationField.applyTextScale()
        generateCRCCheck.applyTextScale()
        overwriteCheck.applyTextScale()
        browseBtn.font = buttonFont
        cancelBtn.font = buttonFont
        okBtn.font = buttonFont

        let fieldH = GotooScaledSheetLayout.controlHeight(26)
        let checkH = max(
            GotooScaledSheetLayout.controlHeight(DesignTokens.minPointerTargetSize),
            max(ceil(generateCRCCheck.intrinsicContentSize.height), ceil(overwriteCheck.intrinsicContentSize.height))
        )
        let btnH = GotooScaledSheetLayout.controlHeight(28)
        let rowGap = GotooScaledSheetLayout.rowSpacing(10)
        let docPadV = GotooScaledSheetLayout.rowSpacing(14)
        let docPadL: CGFloat = 12
        let docPadR: CGFloat = 14
        let labelGap: CGFloat = 10
        let footerBottom = GotooScaledSheetLayout.rowSpacing(14)
        let footerGap = GotooScaledSheetLayout.rowSpacing(12)
        let footerHeight = footerBottom + btnH + footerGap
        let topMargin = GotooScaledSheetLayout.rowSpacing(18)

        let labelW = GotooScaledSheetLayout.labelWidth(for: formLabels, minimum: 86, padding: 6)
        let fieldX = docPadL + labelW + labelGap
        let browseW = GotooScaledSheetLayout.buttonWidth(for: browseBtn, minimum: 74, extraPadding: 8)
        let okW = GotooScaledSheetLayout.buttonWidth(for: okBtn, minimum: 84, extraPadding: 8)
        let cancelW = GotooScaledSheetLayout.buttonWidth(for: cancelBtn, minimum: 76, extraPadding: 8)

        let showSummary = !summaryLabel.stringValue.isEmpty
        let showError = !validationErrorLabel.isHidden && !validationErrorLabel.stringValue.isEmpty

        let desiredModePopW = GotooScaledSheetLayout.popUpWidth(for: modePopUp, minimum: 220)
        let desiredPresetPopW = GotooScaledSheetLayout.popUpWidth(for: presetPopUp, minimum: 220)
        let desiredUnitPopW = GotooScaledSheetLayout.popUpWidth(for: unitPopUp, minimum: 78)
        let desiredCustomRowW =
            GotooScaledSheetLayout.numericFieldWidth(
                base: 140,
                sampleText: customSizeField.stringValue.isEmpty ? "10000" : customSizeField.stringValue
            ) + 8 + desiredUnitPopW
        let desiredPartCountW = GotooScaledSheetLayout.numericFieldWidth(
            base: 120,
            sampleText: partCountField.stringValue.isEmpty ? "1000" : partCountField.stringValue
        )
        let minFieldRowW = max(260, max(desiredModePopW, max(desiredPresetPopW, max(desiredCustomRowW, desiredPartCountW))))
        let desiredW = max(
            GotooScaledSheetLayout.textHeight(492),
            max(fieldX + minFieldRowW + docPadR + 36, 32 + cancelW + 8 + okW)
        )
        let visibleFrame = visibleScreenFrameOverrideForTesting ?? win.screen?.visibleFrame

        let previewFieldW = max(180, desiredW - 34 - fieldX - docPadR)
        let summaryH =
            showSummary
            ? GotooScaledSheetLayout.wrappingTextHeight(
                for: summaryLabel.stringValue,
                font: hintFont,
                width: previewFieldW,
                minimum: GotooScaledSheetLayout.singleLineHeight(for: hintFont, minimum: 16)
            ) : 0
        let errorH =
            showError
            ? GotooScaledSheetLayout.wrappingTextHeight(
                for: validationErrorLabel.stringValue,
                font: hintFont,
                width: previewFieldW,
                minimum: GotooScaledSheetLayout.singleLineHeight(for: hintFont, minimum: 16)
            ) : 0

        var docH = docPadV + fieldH * 4 + rowGap * 3 + rowGap + checkH + rowGap + checkH + docPadV
        if showSummary { docH += rowGap + summaryH }
        if showError { docH += rowGap + errorH }

        let desiredH = max(310, footerHeight + docH + 2 + topMargin)
        let bounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: desiredH),
            minSize: NSSize(width: 472, height: 310),
            screenVisibleFrame: visibleFrame
        )
        GotooScaledSheetLayout.applyContentSize(bounded, to: win)

        let width = content.bounds.width
        let height = content.bounds.height
        let cardH = max(120, height - footerHeight - topMargin)
        formCard.frame = NSRect(x: 16, y: footerHeight, width: width - 32, height: cardH)
        formScrollView.frame = formCard.frame.insetBy(dx: 1, dy: 1)

        let docW = max(240, formScrollView.contentSize.width)
        let fieldW = max(160, docW - fieldX - docPadR)
        formDocumentView.frame = NSRect(x: 0, y: 0, width: docW, height: max(docH, formScrollView.contentSize.height))

        var y = docPadV
        sourceLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        sourceValueLabel.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
        y += fieldH + rowGap

        modeLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        let modePopW = GotooScaledSheetLayout.popUpWidth(for: modePopUp, minimum: 220, availableWidth: fieldW)
        modePopUp.frame = NSRect(x: fieldX, y: y, width: modePopW, height: fieldH)
        y += fieldH + rowGap

        sizeLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        let presetPopW = GotooScaledSheetLayout.popUpWidth(for: presetPopUp, minimum: 220, availableWidth: fieldW)
        presetPopUp.frame = NSRect(x: fieldX, y: y, width: presetPopW, height: fieldH)
        let minCustomFieldW = GotooScaledSheetLayout.numericFieldWidth(base: 90, availableWidth: max(DesignTokens.minPointerTargetSize, fieldW * 0.5))
        let unitW = GotooScaledSheetLayout.popUpWidth(
            for: unitPopUp,
            minimum: 78,
            availableWidth: max(DesignTokens.minPointerTargetSize, fieldW - minCustomFieldW - 8)
        )
        let customW = GotooScaledSheetLayout.numericFieldWidth(
            base: 140,
            availableWidth: max(DesignTokens.minPointerTargetSize, fieldW - unitW - 8),
            sampleText: customSizeField.stringValue.isEmpty ? "10000" : customSizeField.stringValue
        )
        customSizeField.frame = NSRect(x: fieldX, y: y, width: customW, height: fieldH)
        unitPopUp.frame = NSRect(x: customSizeField.frame.maxX + 8, y: y, width: unitW, height: fieldH)
        let partCountW = GotooScaledSheetLayout.numericFieldWidth(
            base: 120,
            availableWidth: fieldW,
            sampleText: partCountField.stringValue.isEmpty ? "1000" : partCountField.stringValue
        )
        partCountField.frame = NSRect(x: fieldX, y: y, width: partCountW, height: fieldH)
        y += fieldH + rowGap

        destinationLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        let destFieldW = max(100, fieldW - browseW - 8)
        destinationField.frame = NSRect(x: fieldX, y: y, width: destFieldW, height: fieldH)
        browseBtn.frame = NSRect(x: destinationField.frame.maxX + 8, y: y, width: browseW, height: fieldH)
        y += fieldH + rowGap

        generateCRCCheck.frame = NSRect(x: fieldX, y: y, width: fieldW, height: checkH)
        y += checkH + rowGap

        overwriteCheck.frame = NSRect(x: fieldX, y: y, width: fieldW, height: checkH)
        y += checkH

        if showSummary {
            y += rowGap
            summaryLabel.frame = NSRect(x: fieldX, y: y, width: fieldW, height: summaryH)
            y += summaryH
        } else {
            summaryLabel.frame = .zero
        }

        if showError {
            y += rowGap
            validationErrorLabel.frame = NSRect(x: fieldX, y: y, width: fieldW, height: errorH)
        } else {
            validationErrorLabel.frame = .zero
        }

        okBtn.frame = NSRect(x: width - 16 - okW, y: footerBottom, width: okW, height: btnH)
        cancelBtn.frame = NSRect(x: okBtn.frame.minX - 8 - cancelW, y: footerBottom, width: cancelW, height: btnH)
    }

    @objc private func browseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = destinationDirectory
        panel.title = GotooL10n.text("fileTools.splitCombine.chooseDestinationTitle", defaultValue: "Choose Destination Folder")
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let url = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            self.destinationDirectory = url
            self.destinationField.stringValue = url.path
            self.refreshPlanSummary()
            self.applyTextScale()
        }
    }

    @objc private func cancel() {
        window?.close()
    }

    @objc private func confirm() {
        refreshPlanSummary()
        guard okBtn.isEnabled, let options = currentSplitOptions() else {
            if let err = lastValidationError {
                showValidationError(err, announce: true)
            }
            applyTextScale()
            if !validationErrorLabel.isHidden && !validationErrorLabel.stringValue.isEmpty {
                formDocumentView.scrollToVisible(validationErrorLabel.frame.insetBy(dx: 0, dy: -6))
            }
            return
        }
        onConfirm?(options)
        window?.close()
    }

    public func windowWillClose(_ notification: Notification) {
        announcementService.cancelPending(for: .fileTools)
    }
}

// MARK: - Combine Files Sheet

@MainActor
public final class CombineFilesWindowController:
    GotooAccessibleWindowController,
    NSWindowDelegate,
    GotooThemeable,
    TextScaleResponsive,
    NSTableViewDataSource,
    NSTableViewDelegate
{
    private enum ColumnID {
        static let index = NSUserInterfaceItemIdentifier("combine.index")
        static let name = NSUserInterfaceItemIdentifier("combine.name")
        static let size = NSUserInterfaceItemIdentifier("combine.size")
    }

    public var onConfirm: ((FileSplitCombineService.CombineOptions) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    public private(set) var lastValidationError: String?

    public private(set) var partURLs: [URL]
    public private(set) var crcFileURL: URL?
    public private(set) var crcManifest: FileSplitCombineService.CRCFileManifest?
    public private(set) var destinationDirectory: URL

    private let listCard = GotooCardView(frame: .zero)
    private let tableScrollView = NSScrollView(frame: .zero)
    internal let tableView = GotooAccessibleTableView(frame: .zero)

    private let moveUpBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.combine.moveUp", defaultValue: "Move Up"),
        style: .neutral
    )
    private let moveDownBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.combine.moveDown", defaultValue: "Move Down"),
        style: .neutral
    )
    private let addPartsBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.combine.addParts", defaultValue: "Add…"),
        style: .neutral
    )
    private let removePartBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.combine.removePart", defaultValue: "Remove"),
        style: .neutral
    )

    private let formCard = GotooCardView(frame: .zero)
    private let formScrollView = NSScrollView(frame: .zero)
    private let formDocumentView = FlippedView(frame: .zero)
    private let outputNameLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.combine.label.outputName", defaultValue: "Output Name"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    internal let outputNameField = GotooCapsuleTextField(frame: .zero)
    private let destinationLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.combine.label.destination", defaultValue: "Destination"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    internal let destinationField = GotooCapsuleTextField(frame: .zero)
    private let browseBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.splitCombine.browse", defaultValue: "Browse…"),
        style: .neutral
    )
    private let crcLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("fileTools.combine.label.crc", defaultValue: "Checksum"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let crcStatusLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(11.5),
        alignment: .left
    )
    private let chooseCRCBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.combine.chooseCRC", defaultValue: "Choose .crc…"),
        style: .neutral
    )
    internal let verifyCRCCheck = GotooCheckBox(
        title: GotooL10n.text("fileTools.combine.verifyCRC", defaultValue: "Verify size and CRC32 checksum"),
        isChecked: true
    )
    internal let overwriteCheck = GotooCheckBox(
        title: GotooL10n.text("fileTools.splitCombine.allowOverwrite", defaultValue: "Overwrite existing files in destination"),
        isChecked: false
    )

    internal let summaryLabel = NSTextField(wrappingLabelWithString: "")
    internal let validationErrorLabel = NSTextField(wrappingLabelWithString: "")

    private let cancelBtn = GotooPillButton(
        title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
        style: .neutral
    )
    internal let okBtn = GotooPillButton(
        title: GotooL10n.text("fileTools.combine.apply", defaultValue: "Combine"),
        style: .accent
    )

    internal var visibleScreenFrameOverrideForTesting: NSRect?
    internal var formCardForTesting: GotooCardView { formCard }
    internal var formScrollViewForTesting: NSScrollView { formScrollView }
    internal var formDocumentViewForTesting: NSView { formDocumentView }
    internal var crcLabelForTesting: NSTextField { crcLabel }
    internal var crcStatusLabelForTesting: NSTextField { crcStatusLabel }
    internal var moveUpBtnForTesting: GotooPillButton { moveUpBtn }
    internal var moveDownBtnForTesting: GotooPillButton { moveDownBtn }
    internal var addPartsBtnForTesting: GotooPillButton { addPartsBtn }
    internal var removePartBtnForTesting: GotooPillButton { removePartBtn }
    internal var cancelBtnForTesting: GotooPillButton { cancelBtn }

    private var formLabels: [NSTextField] {
        [outputNameLabel, destinationLabel, crcLabel]
    }

    public init(discovery: FileSplitCombineService.CombineDiscoveryResult, defaultDestination: URL) {
        self.partURLs = discovery.partURLs
        self.crcFileURL = discovery.crcFileURL
        self.crcManifest = discovery.crcManifest
        self.destinationDirectory = defaultDestination

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 470),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("fileTools.combine.title", defaultValue: "Combine Files")
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self

        guard let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.titlebarAppearsTransparent = true
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        listCard.showsShadow = false
        content.addSubview(listCard)

        let idxCol = NSTableColumn(identifier: ColumnID.index)
        idxCol.title = "#"
        idxCol.width = 36
        idxCol.minWidth = 30
        idxCol.maxWidth = 48

        let nameCol = NSTableColumn(identifier: ColumnID.name)
        nameCol.title = GotooL10n.text("fileTools.combine.column.part", defaultValue: "Part File")
        nameCol.width = 320
        nameCol.minWidth = 140

        let sizeCol = NSTableColumn(identifier: ColumnID.size)
        sizeCol.title = GotooL10n.text("fileTools.combine.column.size", defaultValue: "Size")
        sizeCol.width = 96
        sizeCol.minWidth = 72

        tableView.addTableColumn(idxCol)
        tableView.addTableColumn(nameCol)
        tableView.addTableColumn(sizeCol)
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.rowHeight = 24
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        GotooAccessibilityHelpers.labelTable(
            tableView,
            label: GotooL10n.text("fileTools.combine.tableA11yLabel", defaultValue: "Part Files"),
            help: GotooL10n.text("fileTools.combine.tableA11yHelp", defaultValue: "Ordered list of part files to combine")
        )

        tableScrollView.drawsBackground = false
        tableScrollView.borderType = .noBorder
        tableScrollView.hasVerticalScroller = true
        tableScrollView.autohidesScrollers = true
        tableScrollView.documentView = tableView
        content.addSubview(tableScrollView)

        moveUpBtn.target = self
        moveUpBtn.action = #selector(movePartUp)
        moveDownBtn.target = self
        moveDownBtn.action = #selector(movePartDown)
        addPartsBtn.target = self
        addPartsBtn.action = #selector(addParts)
        removePartBtn.target = self
        removePartBtn.action = #selector(removeSelectedPart)
        for btn in [moveUpBtn, moveDownBtn, addPartsBtn, removePartBtn] {
            content.addSubview(btn)
        }

        formCard.showsShadow = false
        content.addSubview(formCard)

        formScrollView.drawsBackground = false
        formScrollView.borderType = .noBorder
        formScrollView.hasVerticalScroller = true
        formScrollView.hasHorizontalScroller = false
        formScrollView.autohidesScrollers = true
        formScrollView.documentView = formDocumentView
        content.addSubview(formScrollView)

        for label in formLabels {
            label.textColor = theme.inkSecondary
            formDocumentView.addSubview(label)
        }

        outputNameField.stringValue = discovery.suggestedOutputName
        outputNameField.onTextChanged = { [weak self] _ in
            self?.refreshState()
        }
        outputNameField.onSubmit = { [weak self] _ in self?.confirm() }

        destinationField.stringValue = defaultDestination.path
        destinationField.onTextChanged = { [weak self] newText in
            let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                self?.destinationDirectory = URL(fileURLWithPath: trimmed)
            }
            self?.refreshState()
        }
        destinationField.onSubmit = { [weak self] _ in self?.confirm() }

        browseBtn.target = self
        browseBtn.action = #selector(browseDestination)

        chooseCRCBtn.target = self
        chooseCRCBtn.action = #selector(chooseCRCFile)

        crcStatusLabel.lineBreakMode = .byTruncatingMiddle
        verifyCRCCheck.isChecked = discovery.crcFileURL != nil
        verifyCRCCheck.isEnabled = discovery.crcFileURL != nil
        overwriteCheck.onToggle = { [weak self] _ in
            self?.refreshState()
        }

        summaryLabel.font = DesignTokens.fontSmall(11)
        summaryLabel.textColor = theme.inkSecondary
        validationErrorLabel.font = DesignTokens.fontSmall(11)
        validationErrorLabel.textColor = theme.danger
        validationErrorLabel.isHidden = true

        GotooAccessibilityHelpers.associateLabel(outputNameLabel, with: outputNameField)
        GotooAccessibilityHelpers.associateLabel(destinationLabel, with: destinationField)
        GotooAccessibilityHelpers.associateLabel(crcLabel, with: crcStatusLabel)

        for v: NSView in [
            outputNameField,
            destinationField,
            browseBtn,
            crcStatusLabel,
            chooseCRCBtn,
            verifyCRCCheck,
            overwriteCheck,
            summaryLabel,
            validationErrorLabel,
        ] {
            formDocumentView.addSubview(v)
        }

        cancelBtn.target = self
        cancelBtn.action = #selector(cancel)
        okBtn.target = self
        okBtn.action = #selector(confirm)
        okBtn.keyEquivalent = "\r"
        content.addSubview(cancelBtn)
        content.addSubview(okBtn)

        registerForThemeUpdates()
        tableView.reloadData()
        refreshState()
        applyTheme()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func preferredInitialFirstResponder() -> NSView? {
        outputNameField.textField
    }

    public func currentCombineOptions() -> FileSplitCombineService.CombineOptions? {
        let trimmedName = outputNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let destPath = destinationField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !partURLs.isEmpty, FileSplitCombineService.isValidSinglePathComponent(trimmedName), !destPath.isEmpty else { return nil }
        return FileSplitCombineService.CombineOptions(
            partURLs: partURLs,
            destinationDirectory: URL(fileURLWithPath: destPath),
            outputFileName: trimmedName,
            crcFileURL: crcFileURL,
            verifyCRC: verifyCRCCheck.isChecked && crcFileURL != nil,
            allowOverwrite: overwriteCheck.isChecked
        )
    }

    internal func movePartUpForTesting(at index: Int) {
        guard index > 0, index < partURLs.count else { return }
        let fileName = partURLs[index].lastPathComponent
        let total = partURLs.count
        let announcement = String(
            format: GotooL10n.text(
                "fileTools.combine.a11y.movedPartFormat",
                defaultValue: "Moved %@ to position %lld of %lld"
            ),
            fileName,
            Int64(index),
            Int64(total)
        )
        performFocusPreservingMutation(
            fallbackFirstResponders: [tableView, addPartsBtn],
            announcement: announcement,
            announcementPriority: .medium,
            announcementChannel: .fileTools,
            announcementService: announcementService,
            announcementDebounceInterval: 0
        ) {
            partURLs.swapAt(index, index - 1)
            tableView.reloadData()
            tableView.selectRowIndexes(IndexSet(integer: index - 1), byExtendingSelection: false)
            refreshState()
        }
    }

    internal func movePartDownForTesting(at index: Int) {
        guard index >= 0, index + 1 < partURLs.count else { return }
        let fileName = partURLs[index].lastPathComponent
        let total = partURLs.count
        let announcement = String(
            format: GotooL10n.text(
                "fileTools.combine.a11y.movedPartFormat",
                defaultValue: "Moved %@ to position %lld of %lld"
            ),
            fileName,
            Int64(index + 2),
            Int64(total)
        )
        performFocusPreservingMutation(
            fallbackFirstResponders: [tableView, addPartsBtn],
            announcement: announcement,
            announcementPriority: .medium,
            announcementChannel: .fileTools,
            announcementService: announcementService,
            announcementDebounceInterval: 0
        ) {
            partURLs.swapAt(index, index + 1)
            tableView.reloadData()
            tableView.selectRowIndexes(IndexSet(integer: index + 1), byExtendingSelection: false)
            refreshState()
        }
    }

    internal func removePartForTesting(at index: Int) {
        guard partURLs.indices.contains(index) else { return }
        let fileName = partURLs[index].lastPathComponent
        let remaining = partURLs.count - 1
        let announcement = String(
            format: GotooL10n.text(
                "fileTools.combine.a11y.removedPartFormat",
                defaultValue: "Removed %@. %lld parts remaining"
            ),
            fileName,
            Int64(remaining)
        )
        let fallbacks: [NSView] = remaining == 0 ? [addPartsBtn, tableView] : [tableView, addPartsBtn]
        performFocusPreservingMutation(
            fallbackFirstResponders: fallbacks,
            announcement: announcement,
            announcementPriority: .medium,
            announcementChannel: .fileTools,
            announcementService: announcementService,
            announcementDebounceInterval: 0
        ) {
            partURLs.remove(at: index)
            tableView.reloadData()
            refreshState()
        }
    }

    internal func triggerConfirmForTesting() {
        confirm()
    }

    // MARK: - NSTableViewDataSource / Delegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        partURLs.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = Reuse.row(tableView, GotooAccessibleTableRowView.self)
        rowView.drawsSelectionBackground = true
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard partURLs.indices.contains(row), let colID = tableColumn?.identifier else { return nil }
        let theme = AppState.shared.resolvedTheme
        let url = partURLs[row]
        let text: String
        let alignment: NSTextAlignment
        let font: NSFont

        switch colID {
        case ColumnID.index:
            text = "\(row + 1)"
            alignment = .right
            font = DesignTokens.fontMonoDigits(11)
        case ColumnID.name:
            text = url.lastPathComponent
            alignment = .left
            font = DesignTokens.fontSmall(11.5)
        case ColumnID.size:
            let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            text = FileSizeFormatter.formatCompact(bytes)
            alignment = .right
            font = DesignTokens.fontMonoDigits(11)
        default:
            text = ""
            alignment = .left
            font = DesignTokens.fontSmall(11.5)
        }

        let label = NSTextField.gotooOpticallyCenteredLabel(text, font: font, alignment: alignment)
        label.lineBreakMode = .byTruncatingMiddle
        label.textColor = colID == ColumnID.name ? theme.inkPrimary : theme.inkSecondary
        return label
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        updatePartButtons()
        rebuildKeyViewLoopPreservingFirstResponder(fallbackFirstResponders: [tableView, addPartsBtn])
    }

    private func updatePartButtons() {
        let row = tableView.selectedRow
        let valid = row >= 0 && row < partURLs.count
        moveUpBtn.isEnabled = valid && row > 0
        moveDownBtn.isEnabled = valid && row + 1 < partURLs.count
        removePartBtn.isEnabled = valid
    }

    private func refreshState() {
        defer {
            applyTextScale()
            if !validationErrorLabel.isHidden && !validationErrorLabel.stringValue.isEmpty {
                formDocumentView.scrollToVisible(validationErrorLabel.frame.insetBy(dx: 0, dy: -6))
            }
        }

        updatePartButtons()

        if let crcFileURL {
            if let manifest = crcManifest {
                crcStatusLabel.stringValue = "\(crcFileURL.lastPathComponent) (CRC32: \(manifest.crc32Hex))"
            } else {
                crcStatusLabel.stringValue = crcFileURL.lastPathComponent
            }
            verifyCRCCheck.isEnabled = true
        } else {
            crcStatusLabel.stringValue = GotooL10n.text("fileTools.combine.noCRCFound", defaultValue: "No .crc file selected")
            verifyCRCCheck.isChecked = false
            verifyCRCCheck.isEnabled = false
        }

        let totalBytes: Int64 = partURLs.reduce(Int64(0)) { acc, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            return acc + max(0, size)
        }
        var summary = String(
            format: GotooL10n.text("fileTools.combine.summaryFormat", defaultValue: "%lld parts · %@ total"),
            Int64(partURLs.count),
            FileSizeFormatter.formatCompact(totalBytes)
        )
        let destPath = destinationField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeDestination = destPath.isEmpty ? nil : URL(fileURLWithPath: destPath)
        if let activeDestination, let free = FileSplitCombineService.availableDiskSpace(at: activeDestination) {
            let freeText = String(
                format: GotooL10n.text("fileTools.splitCombine.freeSpaceFormat", defaultValue: "%@ free"),
                FileSizeFormatter.formatCompact(free)
            )
            summary += " · \(freeText)"
        }
        summaryLabel.stringValue = summary

        let trimmedName = outputNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if partURLs.isEmpty {
            showValidationError(
                GotooL10n.text("fileTools.combine.error.noPartsSelected", defaultValue: "Select at least one part file to combine."),
                announce: false
            )
            okBtn.isEnabled = false
            return
        }
        if !FileSplitCombineService.isValidSinglePathComponent(trimmedName) {
            showValidationError(
                GotooL10n.text("fileTools.combine.error.invalidOutputName", defaultValue: "Output file name is invalid."),
                announce: false
            )
            okBtn.isEnabled = false
            return
        }
        guard let activeDestination else {
            showValidationError(
                GotooL10n.text(
                    "fileTools.splitCombine.error.emptyDestination",
                    defaultValue: "Choose a destination folder."
                ),
                announce: false
            )
            okBtn.isEnabled = false
            return
        }
        let targetURL = activeDestination.appendingPathComponent(trimmedName)
        if !overwriteCheck.isChecked && FileManager.default.fileExists(atPath: targetURL.path) {
            showValidationError(
                String(
                    format: GotooL10n.text(
                        "fileTools.splitCombine.error.destinationExistsFormat",
                        defaultValue: "Destination already contains existing file(s): %@"
                    ),
                    trimmedName
                ),
                announce: false
            )
            okBtn.isEnabled = false
            return
        }
        if let free = FileSplitCombineService.availableDiskSpace(at: activeDestination), free < totalBytes {
            showValidationError(
                String(
                    format: GotooL10n.text(
                        "fileTools.splitCombine.error.insufficientDiskSpaceFormat",
                        defaultValue: "Not enough free disk space in destination (need %@, available %@)."
                    ),
                    FileSizeFormatter.formatCompact(totalBytes),
                    FileSizeFormatter.formatCompact(free)
                ),
                announce: false
            )
            okBtn.isEnabled = false
            return
        }

        clearValidationError()
        okBtn.isEnabled = true
    }

    private func showValidationError(_ message: String, announce: Bool) {
        lastValidationError = message
        validationErrorLabel.isHidden = false
        validationErrorLabel.toolTip = message
        validationErrorLabel.setAccessibleStatus(
            message,
            priority: .high,
            channel: .fileTools,
            service: announcementService,
            element: window,
            announce: announce
        )
    }

    private func clearValidationError() {
        lastValidationError = nil
        validationErrorLabel.stringValue = ""
        validationErrorLabel.toolTip = nil
        validationErrorLabel.isHidden = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        for label in formLabels {
            label.textColor = theme.inkSecondary
        }
        crcStatusLabel.textColor = theme.inkPrimary
        summaryLabel.textColor = theme.inkSecondary
        validationErrorLabel.textColor = theme.danger
        outputNameField.applyTheme()
        destinationField.applyTheme()
        listCard.needsDisplay = true
        formCard.needsDisplay = true
        tableView.reloadData()
        for btn in [moveUpBtn, moveDownBtn, addPartsBtn, removePartBtn, browseBtn, chooseCRCBtn, cancelBtn, okBtn] {
            btn.needsDisplay = true
        }
        verifyCRCCheck.needsDisplay = true
        overwriteCheck.needsDisplay = true
        applyTextScale()
    }

    public func applyTextScale() {
        guard let win = window, let content = win.contentView else { return }

        let labelFont = DesignTokens.fontSmall(11.5)
        let hintFont = DesignTokens.fontSmall(11)
        let buttonFont = DesignTokens.fontMedium(11)

        for label in formLabels {
            label.font = labelFont
        }
        crcStatusLabel.font = labelFont
        summaryLabel.font = hintFont
        validationErrorLabel.font = hintFont
        outputNameField.applyTextScale()
        destinationField.applyTextScale()
        verifyCRCCheck.applyTextScale()
        overwriteCheck.applyTextScale()
        for btn in [moveUpBtn, moveDownBtn, addPartsBtn, removePartBtn, browseBtn, chooseCRCBtn, cancelBtn, okBtn] {
            btn.font = buttonFont
        }

        let fieldH = GotooScaledSheetLayout.controlHeight(26)
        let checkH = max(
            GotooScaledSheetLayout.controlHeight(DesignTokens.minPointerTargetSize),
            max(ceil(verifyCRCCheck.intrinsicContentSize.height), ceil(overwriteCheck.intrinsicContentSize.height))
        )
        let btnH = GotooScaledSheetLayout.controlHeight(28)
        let listBtnH = GotooScaledSheetLayout.controlHeight(24)
        let rowH = GotooScaledSheetLayout.tableRowHeight(base: 24, font: labelFont)
        if abs(tableView.rowHeight - rowH) > 0.5 {
            let selectedRows = tableView.selectedRowIndexes
            tableView.rowHeight = rowH
            tableView.reloadData()
            if !selectedRows.isEmpty {
                tableView.selectRowIndexes(selectedRows, byExtendingSelection: false)
            }
        }
        let rowGap = GotooScaledSheetLayout.rowSpacing(8)
        let docPadV = GotooScaledSheetLayout.rowSpacing(12)
        let docPadL: CGFloat = 12
        let docPadR: CGFloat = 14
        let labelGap: CGFloat = 10
        let footerBottom = GotooScaledSheetLayout.rowSpacing(14)
        let footerGap = GotooScaledSheetLayout.rowSpacing(10)
        let footerHeight = footerBottom + btnH + footerGap
        let topMargin = GotooScaledSheetLayout.rowSpacing(16)
        let listHeight = max(148, min(220, rowH * 4 + 28))

        let labelW = GotooScaledSheetLayout.labelWidth(for: formLabels, minimum: 88, padding: 6)
        let fieldX = docPadL + labelW + labelGap
        let browseW = GotooScaledSheetLayout.buttonWidth(for: browseBtn, minimum: 74, extraPadding: 8)
        let crcBtnW = GotooScaledSheetLayout.buttonWidth(for: chooseCRCBtn, minimum: 96, extraPadding: 8)
        let upW = GotooScaledSheetLayout.buttonWidth(for: moveUpBtn, minimum: 76, extraPadding: 6)
        let downW = GotooScaledSheetLayout.buttonWidth(for: moveDownBtn, minimum: 86, extraPadding: 6)
        let addW = GotooScaledSheetLayout.buttonWidth(for: addPartsBtn, minimum: 66, extraPadding: 6)
        let remW = GotooScaledSheetLayout.buttonWidth(for: removePartBtn, minimum: 72, extraPadding: 6)
        let okW = GotooScaledSheetLayout.buttonWidth(for: okBtn, minimum: 86, extraPadding: 8)
        let cancelW = GotooScaledSheetLayout.buttonWidth(for: cancelBtn, minimum: 76, extraPadding: 8)

        let showSummary = !summaryLabel.stringValue.isEmpty
        let showError = !validationErrorLabel.isHidden && !validationErrorLabel.stringValue.isEmpty
        let minLineH = GotooScaledSheetLayout.singleLineHeight(for: hintFont, minimum: 16)

        let listButtonsW = 16 + upW + 6 + downW + 12 + addW + 6 + remW + 16
        let footerButtonsW = 16 + cancelW + 8 + okW + 16
        let minFormW = fieldX + max(260, max(browseW + 140, crcBtnW + 120)) + docPadR + 34
        let desiredW = max(
            GotooScaledSheetLayout.textHeight(540),
            max(minFormW, max(listButtonsW, footerButtonsW))
        )
        let visibleFrame = visibleScreenFrameOverrideForTesting ?? win.screen?.visibleFrame
        let widthBounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: 470),
            minSize: NSSize(width: 500, height: 450),
            screenVisibleFrame: visibleFrame
        )
        let previewFieldW = max(160, widthBounded.width - 34 - fieldX - docPadR)
        let previewSummaryH =
            showSummary
            ? GotooScaledSheetLayout.wrappingTextHeight(
                for: summaryLabel.stringValue,
                font: hintFont,
                width: previewFieldW,
                minimum: minLineH
            ) : 0
        let previewErrorH =
            showError
            ? GotooScaledSheetLayout.wrappingTextHeight(
                for: validationErrorLabel.stringValue,
                font: hintFont,
                width: previewFieldW,
                minimum: minLineH
            ) : 0

        var previewDocH = docPadV + fieldH * 3 + rowGap * 3 + checkH * 2 + 4 + docPadV
        if showSummary { previewDocH += 6 + previewSummaryH }
        if showError { previewDocH += 6 + previewErrorH }

        let desiredH = max(470, footerHeight + previewDocH + 2 + rowGap * 2 + listBtnH + listHeight + topMargin)
        let bounded = GotooScaledSheetLayout.boundedSheetSize(
            desired: NSSize(width: desiredW, height: desiredH),
            minSize: NSSize(width: 500, height: 450),
            screenVisibleFrame: visibleFrame
        )
        GotooScaledSheetLayout.applyContentSize(bounded, to: win)

        let width = content.bounds.width
        let height = content.bounds.height

        let listTop = height - topMargin
        listCard.frame = NSRect(x: 16, y: listTop - listHeight, width: width - 32, height: listHeight)
        tableScrollView.frame = listCard.frame.insetBy(dx: 1, dy: 1)

        let listBtnY = listCard.frame.minY - rowGap - listBtnH
        moveUpBtn.frame = NSRect(x: 16, y: listBtnY, width: upW, height: listBtnH)
        moveDownBtn.frame = NSRect(x: moveUpBtn.frame.maxX + 6, y: listBtnY, width: downW, height: listBtnH)
        removePartBtn.frame = NSRect(x: width - 16 - remW, y: listBtnY, width: remW, height: listBtnH)
        addPartsBtn.frame = NSRect(x: removePartBtn.frame.minX - 6 - addW, y: listBtnY, width: addW, height: listBtnH)

        let formCardTop = listBtnY - rowGap
        let formCardH = max(120, formCardTop - footerHeight)
        formCard.frame = NSRect(x: 16, y: footerHeight, width: width - 32, height: formCardH)
        formScrollView.frame = formCard.frame.insetBy(dx: 1, dy: 1)

        let docW = max(240, formScrollView.contentSize.width)
        let fieldW = max(160, docW - fieldX - docPadR)

        let summaryH =
            showSummary
            ? GotooScaledSheetLayout.wrappingTextHeight(
                for: summaryLabel.stringValue,
                font: hintFont,
                width: fieldW,
                minimum: minLineH
            ) : 0
        let errorH =
            showError
            ? GotooScaledSheetLayout.wrappingTextHeight(
                for: validationErrorLabel.stringValue,
                font: hintFont,
                width: fieldW,
                minimum: minLineH
            ) : 0

        var docH = docPadV + fieldH * 3 + rowGap * 3 + checkH * 2 + 4 + docPadV
        if showSummary { docH += 6 + summaryH }
        if showError { docH += 6 + errorH }
        formDocumentView.frame = NSRect(x: 0, y: 0, width: docW, height: max(docH, formScrollView.contentSize.height))

        var y = docPadV
        outputNameLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        outputNameField.frame = NSRect(x: fieldX, y: y, width: fieldW, height: fieldH)
        y += fieldH + rowGap

        destinationLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        let destW = max(100, fieldW - browseW - 8)
        destinationField.frame = NSRect(x: fieldX, y: y, width: destW, height: fieldH)
        browseBtn.frame = NSRect(x: destinationField.frame.maxX + 8, y: y, width: browseW, height: fieldH)
        y += fieldH + rowGap

        crcLabel.frame = NSRect(x: docPadL, y: y, width: labelW, height: fieldH)
        let crcTextW = max(80, fieldW - crcBtnW - 8)
        crcStatusLabel.frame = NSRect(x: fieldX, y: y, width: crcTextW, height: fieldH)
        chooseCRCBtn.frame = NSRect(x: crcStatusLabel.frame.maxX + 8, y: y, width: crcBtnW, height: fieldH)
        y += fieldH + rowGap

        verifyCRCCheck.frame = NSRect(x: fieldX, y: y, width: fieldW, height: checkH)
        y += checkH + 4

        overwriteCheck.frame = NSRect(x: fieldX, y: y, width: fieldW, height: checkH)
        y += checkH

        if showSummary {
            y += 6
            summaryLabel.frame = NSRect(x: fieldX, y: y, width: fieldW, height: summaryH)
            y += summaryH
        } else {
            summaryLabel.frame = .zero
        }

        if showError {
            y += 6
            validationErrorLabel.frame = NSRect(x: fieldX, y: y, width: fieldW, height: errorH)
        } else {
            validationErrorLabel.frame = .zero
        }

        okBtn.frame = NSRect(x: width - 16 - okW, y: footerBottom, width: okW, height: btnH)
        cancelBtn.frame = NSRect(x: okBtn.frame.minX - 8 - cancelW, y: footerBottom, width: cancelW, height: btnH)
    }

    @objc private func movePartUp() {
        movePartUpForTesting(at: tableView.selectedRow)
    }

    @objc private func movePartDown() {
        movePartDownForTesting(at: tableView.selectedRow)
    }

    @objc private func removeSelectedPart() {
        removePartForTesting(at: tableView.selectedRow)
    }

    @objc private func addParts() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = partURLs.first?.deletingLastPathComponent() ?? destinationDirectory
        panel.title = GotooL10n.text("fileTools.combine.addPartsTitle", defaultValue: "Add Part Files")
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let urls = await WindowSheetCoordinator.presentOpenPanel(panel, in: hostWindow), !urls.isEmpty else { return }
            guard let self else { return }
            let existing = Set(self.partURLs.map { $0.standardizedFileURL.path })
            let added = urls.filter { FileSplitCombineService.isLocalRegularFile($0) && !existing.contains($0.standardizedFileURL.path) }
            if !added.isEmpty {
                let total = self.partURLs.count + added.count
                let announcement = String(
                    format: GotooL10n.text(
                        "fileTools.combine.a11y.addedPartsFormat",
                        defaultValue: "Added %lld parts. %lld parts total"
                    ),
                    Int64(added.count),
                    Int64(total)
                )
                self.performFocusPreservingMutation(
                    fallbackFirstResponders: [self.tableView, self.addPartsBtn],
                    announcement: announcement,
                    announcementPriority: .medium,
                    announcementChannel: .fileTools,
                    announcementService: self.announcementService,
                    announcementDebounceInterval: 0
                ) {
                    self.partURLs.append(contentsOf: added)
                    self.tableView.reloadData()
                    self.refreshState()
                }
            }
        }
    }

    @objc private func browseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = destinationDirectory
        panel.title = GotooL10n.text("fileTools.splitCombine.chooseDestinationTitle", defaultValue: "Choose Destination Folder")
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let url = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            self.destinationDirectory = url
            self.destinationField.stringValue = url.path
            self.refreshState()
            self.applyTextScale()
        }
    }

    @objc private func chooseCRCFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = crcFileURL?.deletingLastPathComponent() ?? partURLs.first?.deletingLastPathComponent()
        panel.title = GotooL10n.text("fileTools.combine.chooseCRCTitle", defaultValue: "Choose .crc Checksum File")
        let hostWindow = window
        Task { @MainActor [weak self] in
            guard let url = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow) else { return }
            guard let self else { return }
            switch FileSplitCombineService.CRCFileManifest.parse(from: url) {
            case .success(let manifest):
                self.crcFileURL = url
                self.crcManifest = manifest
                self.verifyCRCCheck.isChecked = true
                if self.outputNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.outputNameField.stringValue = manifest.filename
                }
                self.refreshState()
                self.applyTextScale()
            case .failure(let err):
                self.showValidationError(err.message, announce: true)
                self.applyTextScale()
            }
        }
    }

    @objc private func cancel() {
        window?.close()
    }

    @objc private func confirm() {
        refreshState()
        guard okBtn.isEnabled, let options = currentCombineOptions() else {
            if let err = lastValidationError {
                showValidationError(err, announce: true)
            }
            applyTextScale()
            if !validationErrorLabel.isHidden && !validationErrorLabel.stringValue.isEmpty {
                formDocumentView.scrollToVisible(validationErrorLabel.frame.insetBy(dx: 0, dy: -6))
            }
            return
        }
        onConfirm?(options)
        window?.close()
    }

    public func windowWillClose(_ notification: Notification) {
        announcementService.cancelPending(for: .fileTools)
    }
}
