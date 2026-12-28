import AppKit
import GotooAI
@preconcurrency import Quartz

/// Segmented horizontal disk usage bar displaying System & Apps, Safe to clear, Your call, and Available space.
@MainActor
public final class SmartCleanStorageBarView: NSView, GotooThemeable, TextScaleResponsive {

    public private(set) var breakdown = SmartCleanVolumeBreakdown(
        volumeURL: FileManager.default.homeDirectoryForCurrentUser,
        totalBytes: 0,
        availableBytes: 0,
        safeReclaimableBytes: 0,
        yourCallReclaimableBytes: 0
    )

    private let trackView = NSView(frame: .zero)
    private let systemBar = NSView(frame: .zero)
    private let safeBar = NSView(frame: .zero)
    private let yourCallBar = NSView(frame: .zero)
    private let legendStack = NSStackView(frame: .zero)

    private let systemLegendLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(10.5))
    private let safeLegendLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(10.5))
    private let yourCallLegendLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(10.5))
    private let freeLegendLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(10.5))

    private let systemDot = NSView(frame: .zero)
    private let safeDot = NSView(frame: .zero)
    private let yourCallDot = NSView(frame: .zero)
    private let freeDot = NSView(frame: .zero)

    public var trackBorderWidthForTesting: CGFloat { trackView.layer?.borderWidth ?? 0 }
    internal var legendLabelsForTesting: [NSTextField] {
        [systemLegendLabel, safeLegendLabel, yourCallLegendLabel, freeLegendLabel]
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        trackView.wantsLayer = true
        trackView.layer?.cornerRadius = 6
        trackView.layer?.masksToBounds = true
        addSubview(trackView)

        for bar in [systemBar, safeBar, yourCallBar] {
            bar.wantsLayer = true
            trackView.addSubview(bar)
        }

        legendStack.orientation = .horizontal
        legendStack.alignment = .centerY
        legendStack.spacing = 14
        legendStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(legendStack)

        for (dot, label) in [
            (systemDot, systemLegendLabel),
            (safeDot, safeLegendLabel),
            (yourCallDot, yourCallLegendLabel),
            (freeDot, freeLegendLabel),
        ] {
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            dot.translatesAutoresizingMaskIntoConstraints = false
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let itemStack = NSStackView(views: [dot, label])
            itemStack.orientation = .horizontal
            itemStack.alignment = .centerY
            itemStack.spacing = 5
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8),
                dot.heightAnchor.constraint(equalToConstant: 8),
                label.heightAnchor.constraint(greaterThanOrEqualToConstant: 18),
            ])
            legendStack.addArrangedSubview(itemStack)
        }

        trackView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            trackView.topAnchor.constraint(equalTo: topAnchor),
            trackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            trackView.trailingAnchor.constraint(equalTo: trailingAnchor),
            trackView.heightAnchor.constraint(equalToConstant: 14),

            legendStack.topAnchor.constraint(equalTo: trackView.bottomAnchor, constant: 6),
            legendStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            legendStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            legendStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        update(breakdown: breakdown)
    }

    public func update(breakdown: SmartCleanVolumeBreakdown) {
        self.breakdown = breakdown
        systemLegendLabel.stringValue = String(
            format: GotooL10n.text("smartClean.legend.used", defaultValue: "Used %@"),
            FileSizeFormatter.formatSystem(breakdown.systemAndAppsBytes)
        )
        safeLegendLabel.stringValue = String(
            format: GotooL10n.text("smartClean.legend.safe", defaultValue: "Safe to clear %@"),
            FileSizeFormatter.formatSystem(breakdown.safeReclaimableBytes)
        )
        yourCallLegendLabel.stringValue = String(
            format: GotooL10n.text("smartClean.legend.yourCall", defaultValue: "Your call %@"),
            FileSizeFormatter.formatSystem(breakdown.yourCallReclaimableBytes)
        )
        freeLegendLabel.stringValue = String(
            format: GotooL10n.text("smartClean.legend.free", defaultValue: "Free %@"),
            FileSizeFormatter.formatSystem(breakdown.availableBytes)
        )
        needsLayout = true
    }

    public override func layout() {
        super.layout()
        let total = Double(max(1, breakdown.totalBytes))
        let w = trackView.bounds.width
        let h = trackView.bounds.height
        guard w > 0, h > 0 else { return }

        let sysW = breakdown.totalBytes > 0 ? CGFloat(Double(breakdown.systemAndAppsBytes) / total) * w : 0
        let safeRawW = breakdown.totalBytes > 0 ? CGFloat(Double(breakdown.safeReclaimableBytes) / total) * w : 0
        let yourCallRawW = breakdown.totalBytes > 0 ? CGFloat(Double(breakdown.yourCallReclaimableBytes) / total) * w : 0

        let safeW: CGFloat = breakdown.safeReclaimableBytes > 0 ? max(4, safeRawW) : 0
        let yourCallW: CGFloat = breakdown.yourCallReclaimableBytes > 0 ? max(4, yourCallRawW) : 0

        let clampedSysW = max(0, min(w - safeW - yourCallW, sysW))
        let clampedSafeW = max(0, min(w - clampedSysW, safeW))
        let clampedYourCallW = max(0, min(w - clampedSysW - clampedSafeW, yourCallW))

        systemBar.frame = NSRect(x: 0, y: 0, width: clampedSysW, height: h)
        safeBar.frame = NSRect(x: clampedSysW, y: 0, width: clampedSafeW, height: h)
        yourCallBar.frame = NSRect(x: clampedSysW + clampedSafeW, y: 0, width: clampedYourCallW, height: h)
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        let borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorder

        trackView.layer?.backgroundColor = theme.controlBg.cgColor
        trackView.layer?.borderWidth = borderWidth
        trackView.layer?.borderColor = borderColor.cgColor

        let usedColor = theme.inkTertiary.withAlphaComponent(theme.isDark ? 0.45 : 0.35)
        systemBar.layer?.backgroundColor = usedColor.cgColor
        safeBar.layer?.backgroundColor = theme.success.cgColor
        yourCallBar.layer?.backgroundColor = theme.warning.cgColor

        systemDot.layer?.backgroundColor = usedColor.cgColor
        safeDot.layer?.backgroundColor = theme.success.cgColor
        yourCallDot.layer?.backgroundColor = theme.warning.cgColor
        freeDot.layer?.backgroundColor = theme.controlBg.cgColor
        freeDot.layer?.borderWidth = borderWidth
        freeDot.layer?.borderColor = borderColor.cgColor

        for label in [systemLegendLabel, safeLegendLabel, yourCallLegendLabel, freeLegendLabel] {
            label.textColor = theme.inkSecondary
        }
    }

    public func applyTextScale() {
        let font = DesignTokens.fontMonoDigits(10.5)
        for label in [systemLegendLabel, safeLegendLabel, yourCallLegendLabel, freeLegendLabel] {
            label.font = font
            label.invalidateIntrinsicContentSize()
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }
}

/// Dedicated Smart Clean studio window displaying categorized disk breakdown,
/// Safe to clear vs. Your call tiers, expandable item previews, Trash-first Undo cleanup,
/// and explicit confirmed Empty Trash action.
@MainActor
public final class SmartCleanWindowController: NSWindowController, GotooThemeable, TextScaleResponsive, NSWindowDelegate {

    public var onRevealURL: ((URL) -> Void)?
    public var onQuickLookURL: ((URL) -> Void)?
    public var onUninstallApp: ((URL) -> Void)?
    public var onEmptyTrash: (() -> Void)?
    public var onCleanCompleted: ((SmartCleanCleanupResult) -> Void)?
    public var onRequestClose: (() -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared {
        didSet {
            operationBar.announcementService = announcementService
        }
    }

    public let rootView = NSView(frame: .zero)
    private let undoService: UndoService?
    private let environment: SmartCleanEnvironment
    private let autoScanOnInit: Bool
    private var quickLookPreviewURL: URL?

    private var breakdown = SmartCleanVolumeBreakdown(
        volumeURL: FileManager.default.homeDirectoryForCurrentUser,
        totalBytes: 0,
        availableBytes: 0,
        safeReclaimableBytes: 0,
        yourCallReclaimableBytes: 0
    )
    private var categories: [SmartCleanCategory] = []
    private var rows: [DisplayRow] = []
    private var isScanning = false
    private var isCleaning = false
    private var scanTask: Task<Void, Never>?
    private var scanCancelToken: ToolOperationCancelToken?
    private var scanGeneration: UInt64 = 0

    private enum DisplayRow {
        case tierHeader(SmartCleanTier, totalBytes: Int64)
        case category(index: Int, SmartCleanCategory)
        case item(categoryIndex: Int, itemIndex: Int, SmartCleanItem)
    }

    private enum SelectedRowKey: Equatable {
        case category(SmartCleanCategoryKind)
        case item(categoryKind: SmartCleanCategoryKind, url: URL)
    }

    private let headerIcon = GotooCenteredSymbolView(symbol: "sparkles.rectangle.stack", pointSize: 16, weight: .semibold)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontTitle(14))
    private let volumeSummaryLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11))
    private let rescanButton = GotooPillButton(
        title: GotooL10n.text("smartClean.action.rescan", defaultValue: "Rescan"),
        symbol: "arrow.clockwise",
        style: .neutral
    )
    private let storageCard = NSView(frame: .zero)
    private let storageBar = SmartCleanStorageBarView(frame: .zero)
    private let operationBar = ToolOperationBar(frame: .zero, compact: false)
    private var operationBarMinHeightConstraint: NSLayoutConstraint?

    private let table = SmartCleanTableView(frame: .zero)
    private lazy var scrollView = DualHostWindowChrome.makeBorderlessScrollView(documentView: table)
    private let listCard = NSView(frame: .zero)
    private let emptyStateBox: PanelEmptyOverlayView

    private let footerDivider = HairlineView(frame: .zero)
    private let statusLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11))
    private let emptyTrashButton = GotooPillButton(
        title: GotooL10n.text("smartClean.action.emptyTrash", defaultValue: "Empty Trash…"),
        symbol: "trash.slash",
        style: .neutral
    )
    private let cleanButton = GotooPillButton(
        title: GotooL10n.text("smartClean.action.clean", defaultValue: "Clean"),
        symbol: "trash",
        style: .destructivePrimary
    )

    // MARK: - Testing Hooks

    public var categoriesForTesting: [SmartCleanCategory] { categories }
    public var storageBarForTesting: SmartCleanStorageBarView { storageBar }
    public var cleanButtonForTesting: GotooPillButton { cleanButton }
    public var emptyTrashButtonForTesting: GotooPillButton { emptyTrashButton }
    public var rescanButtonForTesting: GotooPillButton { rescanButton }
    public var operationBarForTesting: ToolOperationBar { operationBar }
    public var storageCardBorderWidthForTesting: CGFloat { storageCard.layer?.borderWidth ?? 0 }
    public var listCardBorderWidthForTesting: CGFloat { listCard.layer?.borderWidth ?? 0 }
    public var statusTextForTesting: String { statusLabel.stringValue }
    public var volumeSummaryTextForTesting: String { volumeSummaryLabel.stringValue }
    public var quickLookPreviewURLForTesting: URL? { quickLookPreviewURL }
    public var tableForTesting: NSTableView { table }
    internal var smartCleanTableForTesting: SmartCleanTableView { table }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var volumeSummaryLabelForTesting: NSTextField { volumeSummaryLabel }
    internal var statusLabelForTesting: NSTextField { statusLabel }
    internal var emptyStateBoxForTesting: PanelEmptyOverlayView { emptyStateBox }

    private var announcementElement: Any { window ?? rootView }

    public init(
        undoService: UndoService?,
        environment: SmartCleanEnvironment = .live,
        autoScan: Bool = true
    ) {
        self.undoService = undoService
        self.environment = environment
        self.autoScanOnInit = autoScan
        self.emptyStateBox = PanelEmptyOverlayView(
            symbolName: "checkmark.seal",
            title: GotooL10n.text("smartClean.empty.title", defaultValue: "Storage looks clean"),
            subtitle: GotooL10n.text(
                "smartClean.empty.subtitle",
                defaultValue: "No reclaimable developer caches, redundant installers, or duplicates were found."
            ),
            symbolPointSize: 22,
            iconBoxSize: 28,
            titleFontSize: 12.5
        )
        let title = GotooL10n.text("smartClean.window.title", defaultValue: "Smart Clean")
        let win = DualHostWindowChrome.makeStandaloneWindow(
            title: title,
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            minSize: NSSize(width: 600, height: 440),
            contentView: rootView
        )
        super.init(window: win)
        win.delegate = self
        buildUI()
        registerForThemeUpdates()
        applyTheme()
        if autoScanOnInit {
            runScan()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI() {
        let theme = AppState.shared.resolvedTheme
        DualHostWindowChrome.configureInitialChrome(
            window: window,
            rootView: rootView,
            isEmbedded: false,
            theme: theme
        )

        titleLabel.stringValue = GotooL10n.text("smartClean.window.title", defaultValue: "Smart Clean")
        volumeSummaryLabel.stringValue = ""
        volumeSummaryLabel.lineBreakMode = .byTruncatingTail

        rescanButton.cornerRadius = DesignTokens.radiusControl
        rescanButton.horizontalPadding = 10
        rescanButton.verticalPadding = 3
        rescanButton.symbolPointSize = 11
        rescanButton.target = self
        rescanButton.action = #selector(rescanClicked)
        rescanButton.toolTip = GotooL10n.text("smartClean.action.rescan.tooltip", defaultValue: "Rescan caches, installers, and duplicates")

        storageCard.wantsLayer = true
        storageCard.layer?.cornerRadius = DesignTokens.radiusCard
        storageCard.translatesAutoresizingMaskIntoConstraints = false
        storageBar.translatesAutoresizingMaskIntoConstraints = false
        storageCard.addSubview(storageBar)

        operationBar.translatesAutoresizingMaskIntoConstraints = false
        operationBar.announcementService = announcementService
        operationBar.announcementChannel = .smartClean
        operationBar.announcementElementProvider = { [weak self] in self?.announcementElement }
        operationBar.onCancel = { [weak self] in
            self?.cancelActiveScan()
        }

        listCard.wantsLayer = true
        listCard.layer?.cornerRadius = DesignTokens.radiusCard
        listCard.layer?.masksToBounds = true
        listCard.translatesAutoresizingMaskIntoConstraints = false

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("smartCleanMain"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(tableClicked)
        table.onSpacePressed = { [weak self] row in
            self?.handleTableSpace(at: row)
        }
        table.onReturnPressed = { [weak self] row in
            self?.handleTableReturn(at: row)
        }
        table.onLeftArrowPressed = { [weak self] row in
            self?.handleTableLeftArrow(at: row)
        }
        table.onRightArrowPressed = { [weak self] row in
            self?.handleTableRightArrow(at: row)
        }
        GotooAccessibilityHelpers.labelTable(
            table,
            label: GotooL10n.text("smartClean.window.title", defaultValue: "Smart Clean")
        )

        listCard.addSubview(scrollView)
        listCard.addSubview(emptyStateBox)
        emptyStateBox.isHidden = true

        emptyTrashButton.cornerRadius = DesignTokens.radiusControl
        emptyTrashButton.horizontalPadding = 10
        emptyTrashButton.verticalPadding = 4
        emptyTrashButton.symbolPointSize = 11
        emptyTrashButton.target = self
        emptyTrashButton.action = #selector(emptyTrashClicked)
        emptyTrashButton.toolTip = GotooTooltipController.tooltipText(
            GotooL10n.text("smartClean.action.emptyTrash.tooltip", defaultValue: "Permanently empty Trash after confirmation"),
            action: .emptyTrash
        )

        cleanButton.cornerRadius = DesignTokens.radiusControl
        cleanButton.horizontalPadding = 12
        cleanButton.verticalPadding = 4
        cleanButton.font = DesignTokens.fontMedium(11.5)
        cleanButton.symbolPointSize = 11
        cleanButton.isEnabled = false
        cleanButton.target = self
        cleanButton.action = #selector(cleanClicked)
        cleanButton.toolTip = GotooL10n.text(
            "smartClean.action.clean.tooltip",
            defaultValue: "Move selected items to Trash (reversible with ⌘Z)"
        )

        statusLabel.lineBreakMode = .byTruncatingTail

        for view: NSView in [
            headerIcon,
            titleLabel,
            volumeSummaryLabel,
            rescanButton,
            storageCard,
            operationBar,
            listCard,
            footerDivider,
            statusLabel,
            emptyTrashButton,
            cleanButton,
        ] {
            view.translatesAutoresizingMaskIntoConstraints = false
            rootView.addSubview(view)
        }

        let buttonH = max(DesignTokens.minPointerTarget, 28)
        let operationBarMinH = operationBar.heightAnchor.constraint(greaterThanOrEqualToConstant: operationBar.preferredHeight())
        operationBarMinHeightConstraint = operationBarMinH
        let storageCardPreferredTop = storageCard.topAnchor.constraint(equalTo: headerIcon.bottomAnchor, constant: 12)
        storageCardPreferredTop.priority = .defaultLow
        let footerDividerPreferredBottom = footerDivider.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -52)
        footerDividerPreferredBottom.priority = .defaultLow
        NSLayoutConstraint.activate([
            headerIcon.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 14),
            headerIcon.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 18),
            headerIcon.widthAnchor.constraint(equalToConstant: 22),
            headerIcon.heightAnchor.constraint(equalToConstant: 24),

            titleLabel.centerYAnchor.constraint(equalTo: headerIcon.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: headerIcon.trailingAnchor, constant: 8),
            titleLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),

            volumeSummaryLabel.centerYAnchor.constraint(equalTo: headerIcon.centerYAnchor),
            volumeSummaryLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 10),
            volumeSummaryLabel.trailingAnchor.constraint(lessThanOrEqualTo: rescanButton.leadingAnchor, constant: -10),
            volumeSummaryLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),

            rescanButton.centerYAnchor.constraint(equalTo: headerIcon.centerYAnchor),
            rescanButton.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -18),
            rescanButton.heightAnchor.constraint(greaterThanOrEqualToConstant: buttonH),

            storageCard.topAnchor.constraint(greaterThanOrEqualTo: headerIcon.bottomAnchor, constant: 12),
            storageCard.topAnchor.constraint(greaterThanOrEqualTo: titleLabel.bottomAnchor, constant: 10),
            storageCard.topAnchor.constraint(greaterThanOrEqualTo: rescanButton.bottomAnchor, constant: 10),
            storageCardPreferredTop,
            storageCard.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 18),
            storageCard.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -18),

            storageBar.topAnchor.constraint(equalTo: storageCard.topAnchor, constant: 12),
            storageBar.leadingAnchor.constraint(equalTo: storageCard.leadingAnchor, constant: 14),
            storageBar.trailingAnchor.constraint(equalTo: storageCard.trailingAnchor, constant: -14),
            storageBar.bottomAnchor.constraint(equalTo: storageCard.bottomAnchor, constant: -10),

            operationBar.topAnchor.constraint(equalTo: storageCard.bottomAnchor, constant: 8),
            operationBar.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 18),
            operationBar.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -18),
            operationBarMinH,

            listCard.topAnchor.constraint(equalTo: operationBar.bottomAnchor, constant: 8),
            listCard.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 18),
            listCard.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -18),
            listCard.bottomAnchor.constraint(equalTo: footerDivider.topAnchor, constant: -12),

            scrollView.topAnchor.constraint(equalTo: listCard.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: listCard.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: listCard.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: listCard.bottomAnchor),

            emptyStateBox.centerXAnchor.constraint(equalTo: listCard.centerXAnchor),
            emptyStateBox.centerYAnchor.constraint(equalTo: listCard.centerYAnchor),
            emptyStateBox.leadingAnchor.constraint(greaterThanOrEqualTo: listCard.leadingAnchor, constant: 24),
            emptyStateBox.trailingAnchor.constraint(lessThanOrEqualTo: listCard.trailingAnchor, constant: -24),

            footerDivider.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            footerDivider.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),
            footerDivider.bottomAnchor.constraint(lessThanOrEqualTo: cleanButton.topAnchor, constant: -12),
            footerDivider.bottomAnchor.constraint(lessThanOrEqualTo: statusLabel.topAnchor, constant: -10),
            footerDividerPreferredBottom,

            statusLabel.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 18),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: emptyTrashButton.leadingAnchor, constant: -12),
            statusLabel.centerYAnchor.constraint(equalTo: cleanButton.centerYAnchor),
            statusLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),

            emptyTrashButton.trailingAnchor.constraint(equalTo: cleanButton.leadingAnchor, constant: -8),
            emptyTrashButton.centerYAnchor.constraint(equalTo: cleanButton.centerYAnchor),
            emptyTrashButton.heightAnchor.constraint(greaterThanOrEqualToConstant: buttonH),

            cleanButton.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -18),
            cleanButton.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -12),
            cleanButton.heightAnchor.constraint(greaterThanOrEqualToConstant: buttonH),
        ])

        DualHostWindowChrome.rebuildKeyViewLoop(window: window, rootView: rootView, isEmbedded: false)
    }

    // MARK: - Theme & Text Scale

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        DualHostWindowChrome.applyTheme(
            window: window,
            rootView: rootView,
            footerDivider: footerDivider,
            isEmbedded: false,
            theme: theme
        )
        let cardBorderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let cardBorderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.controlBorder

        headerIcon.tintColor = theme.accent
        titleLabel.textColor = theme.inkPrimary
        volumeSummaryLabel.textColor = theme.inkSecondary
        statusLabel.textColor = theme.inkSecondary

        storageCard.layer?.backgroundColor = theme.surfaceBackground.cgColor
        storageCard.layer?.borderWidth = cardBorderWidth
        storageCard.layer?.borderColor = cardBorderColor.cgColor

        listCard.layer?.backgroundColor = theme.surfaceBackground.cgColor
        listCard.layer?.borderWidth = cardBorderWidth
        listCard.layer?.borderColor = cardBorderColor.cgColor

        storageBar.applyTheme()
        operationBar.applyTheme()
        emptyStateBox.applyTheme(theme)
        rescanButton.applyTheme()
        emptyTrashButton.applyTheme()
        cleanButton.applyTheme()
        table.reloadData()
    }

    public func applyTextScale() {
        titleLabel.font = DesignTokens.fontTitle(14)
        volumeSummaryLabel.font = DesignTokens.fontMonoDigits(11)
        statusLabel.font = DesignTokens.fontMonoDigits(11)
        rescanButton.font = DesignTokens.fontSmall(11)
        emptyTrashButton.font = DesignTokens.fontSmall(11)
        cleanButton.font = DesignTokens.fontMedium(11.5)
        rescanButton.invalidateIntrinsicContentSize()
        emptyTrashButton.invalidateIntrinsicContentSize()
        cleanButton.invalidateIntrinsicContentSize()
        storageBar.applyTextScale()
        operationBar.applyTextScale()
        operationBarMinHeightConstraint?.constant = operationBar.preferredHeight()
        if table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }
        rootView.needsLayout = true
        table.reloadData()
    }

    // MARK: - Scanning

    private func stopActiveScanTask() {
        scanCancelToken?.cancel()
        scanCancelToken = nil
        scanTask?.cancel()
        scanTask = nil
        scanGeneration &+= 1
        operationBar.stop(hide: true)
    }

    public func cancelActiveScan() {
        let wasScanning = isScanning || scanTask != nil
        stopActiveScanTask()
        guard wasScanning else { return }
        isScanning = false
        rescanButton.isEnabled = true
        rebuildRows(announce: false)
        let msg = GotooL10n.text("smartClean.status.cancelled", defaultValue: "Scan cancelled")
        statusLabel.setAccessibleStatus(
            msg,
            priority: .medium,
            channel: .smartClean,
            service: announcementService,
            element: announcementElement
        )
    }

    public func runScan() {
        stopActiveScanTask()
        let generation = scanGeneration
        let token = ToolOperationCancelToken()
        let throttler = ToolOperationProgressThrottler(minInterval: 0.05)
        let env = environment
        scanCancelToken = token

        isScanning = true
        rescanButton.isEnabled = false
        cleanButton.isEnabled = false
        emptyStateBox.isHidden = true
        let scanningMsg = GotooL10n.text("smartClean.status.scanning", defaultValue: "Scanning storage…")
        operationBar.startIndeterminate(status: scanningMsg)

        scanTask = Task { @MainActor [weak self] in
            let result = await SmartCleanService.scan(
                environment: env,
                cancelToken: token,
                onProgress: { progress in
                    throttler.emit(progress) { snapshot in
                        guard let self, !token.isCancelled, self.scanGeneration == generation else { return }
                        self.operationBar.update(progress: snapshot)
                    }
                }
            )
            guard let self, !token.isCancelled, !Task.isCancelled, self.scanGeneration == generation else { return }
            self.scanTask = nil
            self.scanCancelToken = nil
            self.applyScanResult(result)
        }
    }

    public func loadScanResultForTesting(_ result: SmartCleanScanResult) {
        stopActiveScanTask()
        applyScanResult(result)
    }

    private func applyScanResult(_ result: SmartCleanScanResult) {
        isScanning = false
        operationBar.stop(hide: true)
        rescanButton.isEnabled = true
        breakdown = result.volume
        categories = result.categories
        refreshVolumeSummary()
        rebuildRows(announce: true)
    }

    /// Re-queries live volume capacity from `environment.volumeCapacityProvider` and updates
    /// the storage bar and volume summary without running a full scan.
    public func refreshVolumeCapacity() {
        let env = environment
        Task { @MainActor [weak self] in
            await self?.refreshVolumeCapacityNow(using: env)
        }
    }

    /// Async variant of `refreshVolumeCapacity()` that awaits the live volume capacity query
    /// and updates the storage bar and summary label.
    public func refreshVolumeCapacityNow() async {
        await refreshVolumeCapacityNow(using: environment)
    }

    private func refreshVolumeCapacityNow(using env: SmartCleanEnvironment) async {
        let cap = await BlockingIOExecutor.run(qos: .userInitiated) {
            env.volumeCapacityProvider(env.volumeTargetURL)
        }
        if let cap {
            breakdown = SmartCleanVolumeBreakdown(
                volumeURL: breakdown.volumeURL,
                totalBytes: cap.total,
                availableBytes: cap.available,
                safeReclaimableBytes: breakdown.safeReclaimableBytes,
                yourCallReclaimableBytes: breakdown.yourCallReclaimableBytes
            )
        }
        refreshVolumeSummary()
    }

    private func refreshVolumeSummary() {
        let safeBytes = categories.filter { $0.tier == .safeToClear }.reduce(Int64(0)) { $0 + $1.totalBytes }
        let yourCallBytes = categories.filter { $0.tier == .yourCall }.reduce(Int64(0)) { $0 + $1.totalBytes }
        breakdown = SmartCleanVolumeBreakdown(
            volumeURL: breakdown.volumeURL,
            totalBytes: breakdown.totalBytes,
            availableBytes: breakdown.availableBytes,
            safeReclaimableBytes: safeBytes,
            yourCallReclaimableBytes: yourCallBytes
        )
        storageBar.update(breakdown: breakdown)
        if breakdown.totalBytes > 0 {
            volumeSummaryLabel.stringValue = String(
                format: GotooL10n.text("smartClean.volume.summary", defaultValue: "%@ available of %@"),
                FileSizeFormatter.formatSystem(breakdown.availableBytes),
                FileSizeFormatter.formatSystem(breakdown.totalBytes)
            )
        } else {
            volumeSummaryLabel.stringValue = ""
        }
    }

    private func selectedRowKey(for row: Int) -> SelectedRowKey? {
        switch rows[safe: row] {
        case .category(_, let cat):
            return .category(cat.kind)
        case .item(_, _, let item):
            return .item(categoryKind: item.categoryKind, url: item.url.standardizedFileURL)
        case .tierHeader, .none:
            return nil
        }
    }

    private func rowIndex(matching key: SelectedRowKey) -> Int? {
        switch key {
        case .category(let kind):
            return rows.firstIndex {
                if case .category(_, let cat) = $0 { return cat.kind == kind }
                return false
            }
        case .item(let kind, let url):
            if let exact = rows.firstIndex(where: {
                if case .item(_, _, let item) = $0 {
                    return item.categoryKind == kind && item.url.standardizedFileURL == url
                }
                return false
            }) {
                return exact
            }
            return rows.firstIndex {
                if case .category(_, let cat) = $0 { return cat.kind == kind }
                return false
            }
        }
    }

    private func rebuildRows(reloadTable: Bool = true, announce: Bool = false) {
        let activeWindow = rootView.window ?? window
        let previousFirstResponder = activeWindow?.firstResponder
        let wasTableFocused = previousFirstResponder === table
        let wasTableChildFocused: Bool = {
            guard let responderView = previousFirstResponder as? NSView else { return false }
            return responderView !== table && responderView.isDescendant(of: table)
        }()
        let hadKeyboardFocusRing = table.showsKeyboardFocusRing
        let savedSelectionKey = selectedRowKey(for: table.selectedRow)

        if reloadTable {
            rows.removeAll()
            for tier in SmartCleanTier.allCases {
                let tierIndices = categories.indices.filter { categories[$0].tier == tier }
                guard !tierIndices.isEmpty else { continue }
                let tierBytes = tierIndices.reduce(Int64(0)) { $0 + categories[$1].totalBytes }
                rows.append(.tierHeader(tier, totalBytes: tierBytes))
                for catIndex in tierIndices {
                    let cat = categories[catIndex]
                    rows.append(.category(index: catIndex, cat))
                    if cat.isExpanded {
                        for (itemIndex, item) in cat.items.enumerated() {
                            rows.append(.item(categoryIndex: catIndex, itemIndex: itemIndex, item))
                        }
                    }
                }
            }
            table.reloadData()
            if let savedSelectionKey, let restoredRow = rowIndex(matching: savedSelectionKey) {
                table.selectRowIndexes(IndexSet(integer: restoredRow), byExtendingSelection: false)
            }
        }

        emptyStateBox.isHidden = isScanning || !categories.isEmpty
        let selectedItems = categories.flatMap(\.items).filter(\.isSelected)
        let selectedBytes = selectedItems.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let selectedSizeText = FileSizeFormatter.formatSystem(selectedBytes)

        cleanButton.isEnabled = !isScanning && !isCleaning && !selectedItems.isEmpty
        if selectedItems.isEmpty {
            cleanButton.title = GotooL10n.text("smartClean.action.clean", defaultValue: "Clean")
        } else {
            cleanButton.title = String(
                format: GotooL10n.text("smartClean.action.cleanWithSize", defaultValue: "Clean (%@)"),
                selectedSizeText
            )
        }

        DualHostWindowChrome.rebuildKeyViewLoop(window: activeWindow, rootView: rootView, isEmbedded: false)

        if let win = activeWindow {
            let currentResponder = win.firstResponder
            if wasTableFocused || wasTableChildFocused {
                let responderDetached = (currentResponder as? NSView)?.window !== win
                if currentResponder !== table && (wasTableFocused || responderDetached || currentResponder === win) {
                    if win.makeFirstResponder(table) {
                        table.setKeyboardFocusRingForRestoration(hadKeyboardFocusRing || wasTableChildFocused)
                    }
                }
            } else if let prevView = previousFirstResponder as? NSView,
                prevView.window === win,
                !prevView.isHiddenOrHasHiddenAncestor,
                currentResponder !== prevView
            {
                _ = win.makeFirstResponder(prevView)
            }
        }

        let summaryText: String
        if categories.isEmpty {
            summaryText = GotooL10n.text("smartClean.status.nothingToClean", defaultValue: "Nothing to clean")
        } else if selectedItems.isEmpty {
            summaryText = GotooL10n.text("smartClean.status.noneSelected", defaultValue: "Select items to move to Trash")
        } else {
            summaryText = String(
                format: GotooL10n.text(
                    "smartClean.status.selectedSummary",
                    defaultValue: "%d items selected (%@) · Moves to Trash (⌘Z to Undo)"
                ),
                selectedItems.count,
                selectedSizeText
            )
        }
        statusLabel.setAccessibleStatus(
            summaryText,
            priority: .medium,
            channel: .smartClean,
            service: announcementService,
            element: announcementElement,
            announce: announce
        )
    }

    // MARK: - Actions

    @objc private func rescanClicked() {
        runScan()
    }

    @objc private func emptyTrashClicked() {
        onEmptyTrash?()
    }

    @objc private func cleanClicked() {
        Task { @MainActor [weak self] in
            _ = await self?.performClean()
        }
    }

    @discardableResult
    public func performCleanForTesting() async -> SmartCleanCleanupResult {
        await performClean()
    }

    @discardableResult
    private func performClean() async -> SmartCleanCleanupResult {
        let allItems = categories.flatMap(\.items)
        let selected = allItems.filter(\.isSelected)
        guard !selected.isEmpty, !isCleaning else {
            return SmartCleanCleanupResult(trashedPairs: [], reclaimedBytes: 0)
        }

        isCleaning = true
        cleanButton.isEnabled = false
        rescanButton.isEnabled = false
        let cleaningMsg = GotooL10n.text("smartClean.status.cleaning", defaultValue: "Moving selected items to Trash…")
        operationBar.startIndeterminate(status: cleaningMsg, announce: false)
        announcementService.announce(
            cleaningMsg,
            priority: .medium,
            channel: .smartClean,
            element: announcementElement
        )

        let result = await SmartCleanService.clean(
            items: selected,
            undoService: undoService,
            environment: environment
        )

        isCleaning = false
        operationBar.stop(hide: true)
        rescanButton.isEnabled = true

        let removedPaths = Set(
            result.trashedPairs.map { $0.original.standardizedFileURL.path } + result.skippedPaths
        )
        if !removedPaths.isEmpty {
            for idx in categories.indices {
                categories[idx].items.removeAll { removedPaths.contains($0.url.standardizedFileURL.path) }
            }
            categories.removeAll { $0.items.isEmpty }
        }
        await refreshVolumeCapacityNow(using: environment)
        rebuildRows(reloadTable: true, announce: false)

        let trashedCount = result.trashedPairs.count
        let skippedCount = result.skippedPaths.count
        let formattedSize = FileSizeFormatter.formatSystem(result.reclaimedBytes)

        let statusText: String
        let statusPriority: NSAccessibilityPriorityLevel
        if let error = result.errorMessage {
            let inlineError = error.replacingOccurrences(of: "\n", with: "; ")
            statusPriority = .high
            if trashedCount > 0 {
                statusText = String(
                    format: GotooL10n.text(
                        "smartClean.status.partialCleanSummary",
                        defaultValue: "Moved %d items (%@) to Trash (⌘Z to Undo; Empty Trash to free space) · Failed: %@"
                    ),
                    trashedCount,
                    formattedSize,
                    inlineError
                )
            } else {
                statusText = inlineError
            }
        } else if trashedCount > 0 {
            statusPriority = .medium
            if skippedCount > 0 {
                statusText = String(
                    format: GotooL10n.text(
                        "smartClean.status.cleanedWithSkippedSummary",
                        defaultValue: "Moved %d items (%@) to Trash · %d already removed · Empty Trash to free space (⌘Z to Undo)"
                    ),
                    trashedCount,
                    formattedSize,
                    skippedCount
                )
            } else {
                statusText = String(
                    format: GotooL10n.text(
                        "smartClean.status.cleanedSummary",
                        defaultValue: "Moved %d items (%@) to Trash · Empty Trash to free space (⌘Z to Undo)"
                    ),
                    trashedCount,
                    formattedSize
                )
            }
        } else if skippedCount > 0 {
            statusPriority = .medium
            statusText = String(
                format: GotooL10n.text(
                    "smartClean.status.skippedOnlySummary",
                    defaultValue: "%d selected items were already removed or unavailable — nothing moved to Trash"
                ),
                skippedCount
            )
        } else {
            statusPriority = .medium
            statusText = GotooL10n.text(
                "smartClean.status.nothingMoved",
                defaultValue: "No items were moved to Trash"
            )
        }

        statusLabel.setAccessibleStatus(
            statusText,
            priority: statusPriority,
            channel: .smartClean,
            service: announcementService,
            element: announcementElement
        )

        onCleanCompleted?(result)
        return result
    }

    public func toggleCategorySelectionForTesting(at categoryIndex: Int, selected: Bool) {
        setCategorySelected(selected, at: categoryIndex)
    }

    public func setItemSelectedForTesting(_ selected: Bool, categoryIndex: Int, itemIndex: Int) {
        setItemSelected(selected, categoryIndex: categoryIndex, itemIndex: itemIndex)
    }

    public func previewItemWithQuickLook(_ url: URL) {
        let standardized = url.standardizedFileURL
        quickLookPreviewURL = standardized
        onQuickLookURL?(standardized)
        if let panel = QLPreviewPanel.shared() {
            window?.makeKeyAndOrderFront(nil)
            if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
                panel.reloadData()
                panel.orderFront(nil)
            } else {
                panel.makeKeyAndOrderFront(nil)
                panel.reloadData()
            }
        }
    }
    @objc private func tableClicked() {
        let clickedRow = table.clickedRow
        guard case .category(let catIdx, _)? = rows[safe: clickedRow], categories.indices.contains(catIdx) else {
            return
        }
        categories[catIdx].isExpanded.toggle()
        rebuildRows(reloadTable: true, announce: false)
    }

    private func handleTableSpace(at row: Int) {
        switch rows[safe: row] {
        case .category(let catIdx, let category):
            setCategorySelected(!category.someSelected, at: catIdx)
        case .item(let catIdx, let itemIdx, let item):
            setItemSelected(!item.isSelected, categoryIndex: catIdx, itemIndex: itemIdx)
        case .tierHeader, .none:
            break
        }
    }

    private func handleTableReturn(at row: Int) {
        switch rows[safe: row] {
        case .category(let catIdx, _):
            toggleCategoryExpansion(at: catIdx)
        case .item(_, _, let item):
            onRevealURL?(item.url)
        case .tierHeader, .none:
            break
        }
    }

    private func handleTableLeftArrow(at row: Int) {
        switch rows[safe: row] {
        case .category(let catIdx, let category):
            guard categories.indices.contains(catIdx), category.isExpanded else { return }
            categories[catIdx].isExpanded = false
            rebuildRows(reloadTable: true, announce: false)
        case .item(let catIdx, _, _):
            if let parentRow = rows.firstIndex(where: {
                if case .category(let idx, _) = $0 { return idx == catIdx }
                return false
            }) {
                table.selectRowIndexes(IndexSet(integer: parentRow), byExtendingSelection: false)
                table.scrollRowToVisible(parentRow)
            }
        case .tierHeader, .none:
            break
        }
    }

    private func handleTableRightArrow(at row: Int) {
        guard case .category(let catIdx, let category)? = rows[safe: row],
            categories.indices.contains(catIdx),
            !category.isExpanded
        else { return }
        categories[catIdx].isExpanded = true
        rebuildRows(reloadTable: true, announce: false)
    }

    private func toggleCategoryExpansion(at catIdx: Int) {
        guard categories.indices.contains(catIdx) else { return }
        categories[catIdx].isExpanded.toggle()
        rebuildRows(reloadTable: true, announce: false)
    }

    private func setCategorySelected(_ selected: Bool, at catIdx: Int) {
        guard categories.indices.contains(catIdx) else { return }
        for itemIdx in categories[catIdx].items.indices {
            if selected, categories[catIdx].items[itemIdx].isHeldApart {
                continue
            }
            categories[catIdx].items[itemIdx].isSelected = selected
        }
        rebuildRows(reloadTable: true, announce: false)
    }

    private func setItemSelected(_ selected: Bool, categoryIndex: Int, itemIndex: Int) {
        guard categories.indices.contains(categoryIndex),
            categories[categoryIndex].items.indices.contains(itemIndex)
        else { return }
        categories[categoryIndex].items[itemIndex].isSelected = selected
        rebuildRows(reloadTable: true, announce: false)
    }

    // MARK: - NSWindowDelegate

    public func windowWillClose(_ notification: Notification) {
        cancelActiveScan()
        announcementService.cancelPending(for: .smartClean)
        if QLPreviewPanel.sharedPreviewPanelExists(),
            let panel = QLPreviewPanel.shared(),
            panel.dataSource === self
        {
            panel.orderOut(nil)
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        cancelActiveScan()
        announcementService.cancelPending(for: .smartClean)
        DualHostWindowChrome.performClose(for: self, isEmbedded: false, onRequestClose: onRequestClose)
    }
}

// MARK: - NSTableViewDataSource & NSTableViewDelegate

extension SmartCleanWindowController: NSTableViewDataSource, NSTableViewDelegate {

    public func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    public func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        switch rows[safe: row] {
        case .category, .item: return true
        case .tierHeader, .none: return false
        }
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        Reuse.row(tableView, SmartCleanRowView.self)
    }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[safe: row] {
        case .tierHeader:
            return DesignTokens.scaledRowHeight(32)
        case .category:
            return DesignTokens.scaledRowHeight(40)
        case .item, .none:
            let nameFont = DesignTokens.fontSmall(11.5)
            let detailFont = DesignTokens.fontMicro(10)
            let twoLineHeight =
                ceil(nameFont.ascender - nameFont.descender + nameFont.leading)
                + ceil(detailFont.ascender - detailFont.descender + detailFont.leading)
                + 14
            return max(DesignTokens.scaledRowHeight(38), twoLineHeight)
        }
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let theme = AppState.shared.resolvedTheme
        switch rows[safe: row] {
        case .tierHeader(let tier, let totalBytes):
            let cell = Reuse.cell(tableView, SmartCleanTierHeaderCell.self)
            cell.configure(tier: tier, totalBytes: totalBytes, theme: theme)
            return cell

        case .category(let catIdx, let category):
            let cell = Reuse.cell(tableView, SmartCleanCategoryCell.self)
            cell.configure(
                category: category,
                theme: theme,
                onToggleExpand: { [weak self] in
                    self?.toggleCategoryExpansion(at: catIdx)
                },
                onToggleSelection: { [weak self] checked in
                    self?.setCategorySelected(checked, at: catIdx)
                }
            )
            return cell

        case .item(let catIdx, let itemIdx, let item):
            let cell = Reuse.cell(tableView, SmartCleanItemCell.self)
            let uninstallHandler: (() -> Void)? =
                (item.categoryKind == .unusedApps && onUninstallApp != nil)
                ? { [weak self] in
                    self?.onUninstallApp?(item.url)
                }
                : nil
            cell.configure(
                item: item,
                theme: theme,
                onToggleSelection: { [weak self] checked in
                    self?.setItemSelected(checked, categoryIndex: catIdx, itemIndex: itemIdx)
                },
                onQuickLook: { [weak self] in
                    self?.previewItemWithQuickLook(item.url)
                },
                onReveal: { [weak self] in
                    self?.onRevealURL?(item.url)
                },
                onUninstall: uninstallHandler
            )
            return cell

        case .none:
            return nil
        }
    }
}

// MARK: - Quick Look Preview Panel

extension SmartCleanWindowController: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {

    public override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        quickLookPreviewURL != nil
    }

    public override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
        }
    }

    public override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
        }
    }

    public func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        quickLookPreviewURL == nil ? 0 : 1
    }

    public func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard index == 0, let url = quickLookPreviewURL else { return nil }
        return url as NSURL
    }
}

// MARK: - Keyboard-Accessible Table & Row Views

@MainActor
internal final class SmartCleanTableView: NSTableView {
    var onSpacePressed: ((Int) -> Void)?
    var onReturnPressed: ((Int) -> Void)?
    var onLeftArrowPressed: ((Int) -> Void)?
    var onRightArrowPressed: ((Int) -> Void)?
    private(set) var showsKeyboardFocusRing: Bool = false

    var isKeyboardFocused: Bool {
        showsKeyboardFocusRing && window?.isKeyWindow == true && window?.firstResponder === self
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let win = window {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleWindowKeyStateChanged),
                name: NSWindow.didBecomeKeyNotification,
                object: win
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleWindowKeyStateChanged),
                name: NSWindow.didResignKeyNotification,
                object: win
            )
        } else {
            showsKeyboardFocusRing = false
        }
        invalidateVisibleRowFocusRings()
    }

    @objc private func handleWindowKeyStateChanged() {
        invalidateVisibleRowFocusRings()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            showsKeyboardFocusRing = !isCurrentEventMouseClick()
            invalidateVisibleRowFocusRings()
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            showsKeyboardFocusRing = false
            invalidateVisibleRowFocusRings()
        }
        return resigned
    }

    override func mouseDown(with event: NSEvent) {
        if showsKeyboardFocusRing {
            showsKeyboardFocusRing = false
            invalidateVisibleRowFocusRings()
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !showsKeyboardFocusRing && window?.firstResponder === self {
            showsKeyboardFocusRing = true
            invalidateVisibleRowFocusRings()
        }
        if selectedRow >= 0 {
            switch event.keyCode {
            case 49:
                onSpacePressed?(selectedRow)
                return
            case 36, 76:
                onReturnPressed?(selectedRow)
                return
            case 123:
                onLeftArrowPressed?(selectedRow)
                return
            case 124:
                onRightArrowPressed?(selectedRow)
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }

    func setKeyboardFocusRingForRestoration(_ show: Bool) {
        showsKeyboardFocusRing = show
        invalidateVisibleRowFocusRings()
    }

    func invalidateVisibleRowFocusRings() {
        enumerateAvailableRowViews { rowView, _ in
            rowView.needsDisplay = true
        }
    }
}

@MainActor
internal final class SmartCleanRowView: NSTableRowView {
    override var isSelected: Bool { didSet { needsDisplay = true } }

    var shouldDrawKeyboardFocusRing: Bool {
        guard isSelected, let tableView = superview as? SmartCleanTableView else { return false }
        return tableView.isKeyboardFocused
    }

    override func draw(_ dirtyRect: NSRect) {
        guard shouldDrawKeyboardFocusRing else { return }
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 4, dy: 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusRow, yRadius: DesignTokens.radiusRow)
        theme.rowSelected.setFill()
        path.fill()
        GotooFocusableView.drawFocusRing(in: rect, cornerRadius: DesignTokens.radiusRow, lineWidth: 1.5)
    }

    override func drawSelection(in dirtyRect: NSRect) {}
}

// MARK: - Table Cells

@MainActor
internal final class SmartCleanTierHeaderCell: NSTableCellView {
    private let badgeDot = NSView(frame: .zero)
    private let warningIcon = GotooCenteredSymbolView(symbol: "exclamationmark.triangle.fill", pointSize: 12, weight: .semibold)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMedium(11.5))
    private let subtitleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(10.5))
    private let sizeLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11), alignment: .right)
    private let bottomHairline = HairlineView(frame: .zero)

    internal var isShowingWarningTriangleForTesting: Bool { !warningIcon.isHidden }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var subtitleLabelForTesting: NSTextField { subtitleLabel }
    internal var sizeLabelForTesting: NSTextField { sizeLabel }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        badgeDot.wantsLayer = true
        badgeDot.layer?.cornerRadius = 4
        warningIcon.isHidden = true
        subtitleLabel.lineBreakMode = .byTruncatingTail

        for view: NSView in [badgeDot, warningIcon, titleLabel, subtitleLabel, sizeLabel, bottomHairline] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        NSLayoutConstraint.activate([
            badgeDot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            badgeDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeDot.widthAnchor.constraint(equalToConstant: 8),
            badgeDot.heightAnchor.constraint(equalToConstant: 8),

            warningIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            warningIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            warningIcon.widthAnchor.constraint(equalToConstant: 14),
            warningIcon.heightAnchor.constraint(equalToConstant: 16),

            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),

            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -10),
            subtitleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            subtitleLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 18),

            sizeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            sizeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            sizeLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),

            bottomHairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomHairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomHairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomHairline.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(tier: SmartCleanTier, totalBytes: Int64, theme: ResolvedTheme) {
        layer?.backgroundColor = theme.controlBg.withAlphaComponent(theme.isDark ? 0.45 : 0.65).cgColor
        let isYourCall = tier == .yourCall
        badgeDot.isHidden = isYourCall
        warningIcon.isHidden = !isYourCall
        badgeDot.layer?.backgroundColor = theme.success.cgColor
        warningIcon.tintColor = theme.warning
        titleLabel.font = DesignTokens.fontMedium(11.5)
        titleLabel.stringValue = tier.localizedTitle
        titleLabel.textColor = theme.inkPrimary
        subtitleLabel.font = DesignTokens.fontSmall(10.5)
        subtitleLabel.stringValue = tier.localizedSubtitle
        subtitleLabel.textColor = theme.inkTertiary
        sizeLabel.font = DesignTokens.fontMonoDigits(11)
        sizeLabel.stringValue = FileSizeFormatter.formatSystem(totalBytes)
        sizeLabel.textColor = theme.inkSecondary
        bottomHairline.lineColor = theme.hairline
    }
}

@MainActor
internal final class SmartCleanCategoryCell: NSTableCellView {
    private let expandBtn = GotooPillButton(title: "", symbol: "chevron.right", style: .ghost, compactIconOnly: true)
    private let checkBox = GotooCheckBox(title: "", isChecked: false)
    private let iconView = GotooCenteredSymbolView(symbol: "folder", pointSize: 13, weight: .medium)
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMedium(12))
    private let countLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(10.5))
    private let sizeLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11.5, weight: .medium), alignment: .right)
    private let bottomHairline = HairlineView(frame: .zero)

    private var onToggleExpand: (() -> Void)?

    internal var expandButtonForTesting: GotooPillButton { expandBtn }
    internal var checkBoxForTesting: GotooCheckBox { checkBox }
    internal var titleLabelForTesting: NSTextField { titleLabel }
    internal var countLabelForTesting: NSTextField { countLabel }
    internal var sizeLabelForTesting: NSTextField { sizeLabel }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        expandBtn.cornerRadius = DesignTokens.radiusControl
        expandBtn.horizontalPadding = 3
        expandBtn.verticalPadding = 2
        expandBtn.symbolPointSize = 10
        expandBtn.target = self
        expandBtn.action = #selector(expandClicked)

        titleLabel.lineBreakMode = .byTruncatingTail
        countLabel.lineBreakMode = .byTruncatingTail

        for view: NSView in [expandBtn, checkBox, iconView, titleLabel, countLabel, sizeLabel, bottomHairline] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        let minTarget = DesignTokens.minPointerTarget
        NSLayoutConstraint.activate([
            expandBtn.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            expandBtn.centerYAnchor.constraint(equalTo: centerYAnchor),
            expandBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: minTarget),
            expandBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: minTarget),

            checkBox.leadingAnchor.constraint(equalTo: expandBtn.trailingAnchor, constant: 2),
            checkBox.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkBox.widthAnchor.constraint(greaterThanOrEqualToConstant: minTarget),
            checkBox.heightAnchor.constraint(greaterThanOrEqualToConstant: minTarget),

            iconView.leadingAnchor.constraint(equalTo: checkBox.trailingAnchor, constant: 4),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),

            countLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -10),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            countLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 18),

            sizeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            sizeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            sizeLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),

            bottomHairline.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            bottomHairline.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            bottomHairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomHairline.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        category: SmartCleanCategory,
        theme: ResolvedTheme,
        onToggleExpand: @escaping () -> Void,
        onToggleSelection: @escaping (Bool) -> Void
    ) {
        self.onToggleExpand = onToggleExpand
        let titleText = category.kind.localizedTitle
        let countText = String(
            format: GotooL10n.text("smartClean.category.itemCount", defaultValue: "%d items"),
            category.items.count
        )
        let sizeText = FileSizeFormatter.formatSystem(category.totalBytes)

        expandBtn.symbolName = category.isExpanded ? "chevron.down" : "chevron.right"
        let expandActionText =
            category.isExpanded
            ? GotooL10n.text("smartClean.category.collapse", defaultValue: "Collapse items")
            : GotooL10n.text("smartClean.category.expand", defaultValue: "Expand items")
        expandBtn.toolTip = expandActionText
        expandBtn.setAccessibilityLabel("\(expandActionText): \(titleText)")
        expandBtn.setAccessibilityExpanded(category.isExpanded)

        checkBox.onToggle = nil
        checkBox.isChecked = category.someSelected
        checkBox.onToggle = onToggleSelection

        iconView.symbolName = category.kind.symbolName
        iconView.tintColor = category.tier == .safeToClear ? theme.success : theme.warning

        titleLabel.font = DesignTokens.fontMedium(12)
        titleLabel.stringValue = titleText
        titleLabel.textColor = theme.inkPrimary

        countLabel.font = DesignTokens.fontSmall(10.5)
        countLabel.stringValue = countText
        countLabel.textColor = theme.inkTertiary

        sizeLabel.font = DesignTokens.fontMonoDigits(11.5, weight: .medium)
        sizeLabel.stringValue = sizeText
        sizeLabel.textColor = theme.inkPrimary

        let checkBoxLabel = "\(titleText), \(countText), \(sizeText)"
        GotooAccessibilityHelpers.associateLabel(titleLabel, with: checkBox, fallbackLabel: checkBoxLabel)

        bottomHairline.lineColor = theme.hairline.scalingAlpha(by: 0.7)
    }

    @objc private func expandClicked() {
        onToggleExpand?()
    }
}

@MainActor
internal final class SmartCleanItemCell: NSTableCellView {
    private let checkBox = GotooCheckBox(title: "", isChecked: false)
    private let heldApartIcon = GotooCenteredSymbolView(symbol: "exclamationmark.triangle.fill", pointSize: 11, weight: .semibold)
    private let nameLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5))
    private let nameStack = NSStackView(frame: .zero)
    private let detailLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMicro(10))
    private let sizeLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontMonoDigits(11), alignment: .right)
    private let uninstallButton = GotooPillButton(
        title: GotooL10n.text("smartClean.action.uninstallApp", defaultValue: "Uninstall…"),
        symbol: "trash.circle",
        style: .ghost
    )
    private let quickLookButton = GotooPillButton(
        title: "",
        symbol: "eye",
        style: .ghost,
        compactIconOnly: true
    )
    private let revealButton = GotooPillButton(
        title: GotooL10n.text("smartClean.action.revealInPane", defaultValue: "Reveal"),
        symbol: "arrow.up.right.square",
        style: .ghost
    )
    private let actionStack = NSStackView(frame: .zero)
    private let bottomHairline = HairlineView(frame: .zero)

    private var onQuickLook: (() -> Void)?
    private var onReveal: (() -> Void)?
    private var onUninstall: (() -> Void)?

    internal var checkBoxForTesting: GotooCheckBox { checkBox }
    internal var nameLabelForTesting: NSTextField { nameLabel }
    internal var detailLabelForTesting: NSTextField { detailLabel }
    internal var sizeLabelForTesting: NSTextField { sizeLabel }
    internal var quickLookButtonForTesting: GotooPillButton { quickLookButton }
    internal var revealButtonForTesting: GotooPillButton { revealButton }
    internal var uninstallButtonForTesting: GotooPillButton { uninstallButton }
    internal var isShowingHeldApartWarningForTesting: Bool { !heldApartIcon.isHidden }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        nameLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.lineBreakMode = .byTruncatingMiddle
        heldApartIcon.isHidden = true

        nameStack.orientation = .horizontal
        nameStack.alignment = .centerY
        nameStack.spacing = 4
        nameStack.addArrangedSubview(heldApartIcon)
        nameStack.addArrangedSubview(nameLabel)

        uninstallButton.font = DesignTokens.fontMicro(10.5)
        uninstallButton.cornerRadius = DesignTokens.radiusControl
        uninstallButton.horizontalPadding = 7
        uninstallButton.verticalPadding = 2
        uninstallButton.symbolPointSize = 10
        uninstallButton.target = self
        uninstallButton.action = #selector(uninstallClicked)
        uninstallButton.toolTip = GotooL10n.text(
            "smartClean.action.uninstallApp.tooltip",
            defaultValue: "Open App Uninstaller to remove app and its leftover traces"
        )
        uninstallButton.isHidden = true

        quickLookButton.cornerRadius = DesignTokens.radiusControl
        quickLookButton.horizontalPadding = 5
        quickLookButton.verticalPadding = 2
        quickLookButton.symbolPointSize = 11
        quickLookButton.target = self
        quickLookButton.action = #selector(quickLookClicked)
        quickLookButton.toolTip = GotooL10n.text(
            "smartClean.action.quickLook.tooltip",
            defaultValue: "Preview with Quick Look"
        )

        revealButton.font = DesignTokens.fontMicro(10.5)
        revealButton.cornerRadius = DesignTokens.radiusControl
        revealButton.horizontalPadding = 7
        revealButton.verticalPadding = 2
        revealButton.symbolPointSize = 10
        revealButton.target = self
        revealButton.action = #selector(revealClicked)
        revealButton.toolTip = GotooL10n.text(
            "smartClean.action.revealInPane.tooltip",
            defaultValue: "Reveal this item in the active file pane"
        )

        actionStack.orientation = .horizontal
        actionStack.alignment = .centerY
        actionStack.spacing = 4
        actionStack.addArrangedSubview(uninstallButton)
        actionStack.addArrangedSubview(quickLookButton)
        actionStack.addArrangedSubview(revealButton)

        for view: NSView in [checkBox, nameStack, detailLabel, sizeLabel, actionStack, bottomHairline] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        let minTarget = DesignTokens.minPointerTarget
        NSLayoutConstraint.activate([
            checkBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 38),
            checkBox.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkBox.widthAnchor.constraint(greaterThanOrEqualToConstant: minTarget),
            checkBox.heightAnchor.constraint(greaterThanOrEqualToConstant: minTarget),

            heldApartIcon.widthAnchor.constraint(equalToConstant: 13),
            heldApartIcon.heightAnchor.constraint(equalToConstant: 16),
            nameLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 16),

            nameStack.leadingAnchor.constraint(equalTo: checkBox.trailingAnchor, constant: 6),
            nameStack.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            nameStack.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -10),
            nameStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 16),

            detailLabel.leadingAnchor.constraint(equalTo: nameStack.leadingAnchor),
            detailLabel.topAnchor.constraint(equalTo: nameStack.bottomAnchor, constant: 1),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: sizeLabel.leadingAnchor, constant: -10),
            detailLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 14),
            detailLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomHairline.topAnchor, constant: -3),

            sizeLabel.trailingAnchor.constraint(equalTo: actionStack.leadingAnchor, constant: -8),
            sizeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            sizeLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),

            uninstallButton.heightAnchor.constraint(greaterThanOrEqualToConstant: minTarget),
            quickLookButton.widthAnchor.constraint(greaterThanOrEqualToConstant: max(minTarget, 26)),
            quickLookButton.heightAnchor.constraint(greaterThanOrEqualToConstant: minTarget),
            revealButton.heightAnchor.constraint(greaterThanOrEqualToConstant: minTarget),

            actionStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            actionStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            actionStack.heightAnchor.constraint(greaterThanOrEqualToConstant: minTarget),

            bottomHairline.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 38),
            bottomHairline.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            bottomHairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomHairline.heightAnchor.constraint(equalToConstant: DesignTokens.strokeHairline),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        item: SmartCleanItem,
        theme: ResolvedTheme,
        onToggleSelection: @escaping (Bool) -> Void,
        onQuickLook: @escaping () -> Void,
        onReveal: @escaping () -> Void,
        onUninstall: (() -> Void)? = nil
    ) {
        self.onQuickLook = onQuickLook
        self.onReveal = onReveal
        self.onUninstall = onUninstall
        checkBox.onToggle = nil
        checkBox.isChecked = item.isSelected
        checkBox.onToggle = onToggleSelection

        heldApartIcon.isHidden = !item.isHeldApart
        heldApartIcon.tintColor = theme.warning
        heldApartIcon.toolTip = item.heldApartReason

        let sizeText = FileSizeFormatter.formatSystem(item.sizeBytes)
        nameLabel.font = DesignTokens.fontSmall(11.5)
        nameLabel.stringValue = item.displayName
        nameLabel.textColor = theme.inkPrimary
        detailLabel.font = DesignTokens.fontMicro(10)
        detailLabel.stringValue = item.detail
        detailLabel.textColor = item.isHeldApart ? theme.warning : theme.inkTertiary
        sizeLabel.font = DesignTokens.fontMonoDigits(11)
        sizeLabel.stringValue = sizeText
        sizeLabel.textColor = theme.inkSecondary

        let checkBoxLabel =
            item.detail.isEmpty
            ? "\(item.displayName), \(sizeText)"
            : "\(item.displayName), \(sizeText), \(item.detail)"
        GotooAccessibilityHelpers.associateLabel(nameLabel, with: checkBox, fallbackLabel: checkBoxLabel)

        let revealTitle = GotooL10n.text("smartClean.action.revealInPane", defaultValue: "Reveal")
        revealButton.setAccessibilityLabel("\(revealTitle): \(item.displayName)")
        let quickLookTitle = GotooL10n.text("smartClean.action.quickLook.tooltip", defaultValue: "Preview with Quick Look")
        quickLookButton.setAccessibilityLabel("\(quickLookTitle): \(item.displayName)")
        let uninstallTitle = GotooL10n.text("smartClean.action.uninstallApp", defaultValue: "Uninstall…")
        uninstallButton.setAccessibilityLabel("\(uninstallTitle): \(item.displayName)")

        uninstallButton.font = DesignTokens.fontMicro(10.5)
        revealButton.font = DesignTokens.fontMicro(10.5)
        uninstallButton.invalidateIntrinsicContentSize()
        revealButton.invalidateIntrinsicContentSize()
        uninstallButton.isHidden = (onUninstall == nil)
        uninstallButton.applyTheme()
        quickLookButton.applyTheme()
        revealButton.applyTheme()
        bottomHairline.lineColor = theme.hairline.scalingAlpha(by: 0.45)
    }

    @objc private func quickLookClicked() {
        onQuickLook?()
    }

    @objc private func revealClicked() {
        onReveal?()
    }

    @objc private func uninstallClicked() {
        onUninstall?()
    }
}
