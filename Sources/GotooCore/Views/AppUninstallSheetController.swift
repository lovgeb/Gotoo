import AppKit

/// User decision returned from `AppUninstallSheetController`.
public enum AppUninstallSheetDecision: Equatable, Sendable {
    case cancel
    case appOnly(accompanyingNonAppURLs: [URL])
    case appAndTraces([URL], accompanyingNonAppURLs: [URL])
}

/// Interactive confirmation sheet shown when deleting or uninstalling `.app` bundles.
/// Lists scanned user and system `Library` traces alongside any co-selected non-app files
/// with clear sizes, safety badges, and per-item selection while defaulting all removals
/// to recoverable Trash when applicable.
@MainActor
public final class AppUninstallSheetController: GotooAccessibleWindowController, GotooThemeable {

    /// Testing hook bypassing real window presentation when non-nil.
    public static var presentationHandlerForTesting:
        ((_ plans: [AppUninstallPlan], _ accompanyingNonAppEntries: [FileEntry], _ mode: AppUninstallMode) -> AppUninstallSheetDecision)?

    /// Convenience async presenter serialized through `WindowSheetCoordinator`.
    public static func present(
        plans: [AppUninstallPlan],
        accompanyingNonAppEntries: [FileEntry] = [],
        mode: AppUninstallMode,
        in window: NSWindow?
    ) async -> AppUninstallSheetDecision {
        if let hook = presentationHandlerForTesting {
            return hook(plans, accompanyingNonAppEntries, mode)
        }
        let controller = AppUninstallSheetController(
            plans: plans,
            accompanyingNonAppEntries: accompanyingNonAppEntries,
            mode: mode
        )
        guard let sheetWindow = controller.window else { return .cancel }
        _ = await WindowSheetCoordinator.presentCustomSheet(sheetWindow, in: window)
        return controller.decision
    }

    private struct TraceEntryRowModel {
        let trace: AppTraceItem
        let appDisplayName: String
    }

    private struct NonAppEntryRowModel {
        let id: String
        let entry: FileEntry
        let sizeBytes: Int64
    }

    public let plans: [AppUninstallPlan]
    public let accompanyingNonAppEntries: [FileEntry]
    public let mode: AppUninstallMode
    public private(set) var decision: AppUninstallSheetDecision = .cancel

    private let traceRows: [TraceEntryRowModel]
    private var selectedTraceIDs: Set<String>
    private let nonAppRows: [NonAppEntryRowModel]
    private var selectedNonAppIDs: Set<String>
    private var didFinish = false

    internal let traceRowHeight: CGFloat
    internal let nonAppRowHeight: CGFloat

    private let appIconView = NSImageView(frame: .zero)
    internal let titleLabel = NSTextField.gotooOpticallyCenteredLabel()
    internal let subtitleLabel = NSTextField.gotooOpticallyCenteredLabel()

    private let noticeContainer = NSView(frame: .zero)
    private let noticeSymbolView = GotooCenteredSymbolView(symbol: "info.circle", pointSize: 13, weight: .medium)
    private let noticeLabel = NSTextField(wrappingLabelWithString: "")
    private let fdaSettingsButton: GotooPillButton

    internal let nonAppSummaryLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let nonAppListContainer = NSView(frame: .zero)
    private let nonAppScrollView = NSScrollView(frame: .zero)
    private let nonAppDocumentView = FlippedDocumentView(frame: .zero)
    private var nonAppRowViews: [NonAppRowView] = []

    internal let summaryLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let selectUserButton: GotooPillButton
    private let deselectAllButton: GotooPillButton

    private let listContainer = NSView(frame: .zero)
    private let scrollView = NSScrollView(frame: .zero)
    private let documentView = FlippedDocumentView(frame: .zero)
    private let emptyStateLabel = NSTextField.gotooOpticallyCenteredLabel(alignment: .center)
    private var rowViews: [TraceRowView] = []

    internal let cancelButton: GotooPillButton
    internal let appOnlyButton: GotooPillButton
    internal let confirmCleanButton: GotooPillButton

    private var hasRunningApp: Bool { plans.contains { $0.app.isRunning } }
    private var needsFullDiskAccessHint: Bool { plans.contains { !$0.hasFullDiskAccess } }

    public var selectedTraceURLs: [URL] {
        traceRows.filter { selectedTraceIDs.contains($0.trace.id) }.map(\.trace.url)
    }

    public var selectedTraceByteCount: Int64 {
        traceRows.reduce(0) { partial, row in
            selectedTraceIDs.contains(row.trace.id) ? partial + row.trace.sizeBytes : partial
        }
    }

    public var selectedAccompanyingNonAppURLs: [URL] {
        nonAppRows.filter { selectedNonAppIDs.contains($0.id) }.map(\.entry.url)
    }

    public var selectedAccompanyingNonAppByteCount: Int64 {
        nonAppRows.reduce(0) { partial, row in
            selectedNonAppIDs.contains(row.id) ? partial + row.sizeBytes : partial
        }
    }

    internal var traceRowMetricsForTesting: (rowHeight: CGFloat, titleFrame: NSRect, pathFrame: NSRect)? {
        guard let first = rowViews.first else { return nil }
        return (first.frame.height, first.titleFrameForTesting, first.pathFrameForTesting)
    }

    internal var nonAppRowMetricsForTesting: (rowHeight: CGFloat, titleFrame: NSRect, pathFrame: NSRect)? {
        guard let first = nonAppRowViews.first else { return nil }
        return (first.frame.height, first.titleFrameForTesting, first.pathFrameForTesting)
    }

    public init(
        plans: [AppUninstallPlan],
        accompanyingNonAppEntries: [FileEntry] = [],
        mode: AppUninstallMode
    ) {
        self.plans = plans
        self.accompanyingNonAppEntries = accompanyingNonAppEntries
        self.mode = mode
        let scaledRowHeight = DesignTokens.scaledDimension(48)
        self.traceRowHeight = scaledRowHeight
        self.nonAppRowHeight = scaledRowHeight

        var rows: [TraceEntryRowModel] = []
        var initialSelection: Set<String> = []
        var seenIDs: Set<String> = []
        for plan in plans {
            for trace in plan.traces where seenIDs.insert(trace.id).inserted {
                rows.append(TraceEntryRowModel(trace: trace, appDisplayName: plan.app.displayName))
                if trace.isSelectedByDefault {
                    initialSelection.insert(trace.id)
                }
            }
        }
        self.traceRows = rows
        self.selectedTraceIDs = initialSelection

        var builtNonAppRows: [NonAppEntryRowModel] = []
        var initialNonAppSelection: Set<String> = []
        var seenNonAppIDs: Set<String> = []
        for entry in accompanyingNonAppEntries {
            let key = AppUninstallService.normalizedPathKey(for: entry.url)
            guard seenNonAppIDs.insert(key).inserted else { continue }
            let size = max(0, entry.fileSize ?? entry.sizeOnDisk ?? 0)
            builtNonAppRows.append(NonAppEntryRowModel(id: key, entry: entry, sizeBytes: size))
            initialNonAppSelection.insert(key)
        }
        self.nonAppRows = builtNonAppRows
        self.selectedNonAppIDs = initialNonAppSelection

        self.fdaSettingsButton = GotooPillButton(
            title: GotooL10n.text("appUninstall.sheet.openSettings", defaultValue: "Open Settings"),
            symbol: "gearshape",
            style: .neutral,
            tooltip: GotooL10n.text(
                "appUninstall.sheet.openSettingsTooltip",
                defaultValue: "Open System Settings > Privacy & Security > Full Disk Access"
            )
        )
        self.selectUserButton = GotooPillButton(
            title: GotooL10n.text("appUninstall.sheet.selectUserTraces", defaultValue: "Select User Traces"),
            style: .ghost,
            tooltip: GotooL10n.text(
                "appUninstall.sheet.selectUserTracesTooltip",
                defaultValue: "Select non-shared user Library items only"
            )
        )
        self.deselectAllButton = GotooPillButton(
            title: GotooL10n.text("appUninstall.sheet.deselectAll", defaultValue: "Deselect All"),
            style: .ghost,
            tooltip: GotooL10n.text(
                "appUninstall.sheet.deselectAllTooltip",
                defaultValue: "Clear all selected trace items"
            )
        )
        self.cancelButton = GotooPillButton(
            title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .neutral,
            tooltip: GotooL10n.text("appUninstall.sheet.cancelTooltip", defaultValue: "Cancel (Esc)")
        )
        let appOnlyTitle =
            mode == .moveToTrash
            ? GotooL10n.text("appUninstall.sheet.moveAppOnly", defaultValue: "Move App Only")
            : GotooL10n.text("appUninstall.sheet.deleteAppOnly", defaultValue: "Delete App Only")
        self.appOnlyButton = GotooPillButton(
            title: appOnlyTitle,
            style: .neutral,
            tooltip: appOnlyTitle
        )
        let initialCleanTitle =
            mode == .moveToTrash
            ? GotooL10n.text("appUninstall.sheet.moveToTrash", defaultValue: "Move to Trash")
            : GotooL10n.text("appUninstall.sheet.deleteImmediately", defaultValue: "Delete Immediately")
        self.confirmCleanButton = GotooPillButton(
            title: initialCleanTitle,
            style: .destructivePrimary,
            tooltip: mode == .moveToTrash ? String(format: "%@ ↵", initialCleanTitle) : initialCleanTitle
        )

        let sheetWidth: CGFloat = 560
        let hasNotice = plans.contains { $0.app.isRunning || !$0.hasFullDiskAccess }
        let hasBothNotices = plans.contains { $0.app.isRunning } && plans.contains { !$0.hasFullDiskAccess }
        let iconHeight = DesignTokens.scaledDimension(44)
        let noticeTotalHeight: CGFloat =
            hasNotice
            ? (hasBothNotices ? DesignTokens.scaledDimension(48) : DesignTokens.scaledDimension(38)) + 12
            : 0
        let summaryHeight = DesignTokens.scaledDimension(26)
        let btnHeight = DesignTokens.scaledDimension(28)
        let nonAppSectionHeight: CGFloat
        if builtNonAppRows.isEmpty {
            nonAppSectionHeight = 0
        } else {
            let visibleNonAppRows = min(CGFloat(builtNonAppRows.count), 3)
            nonAppSectionHeight = summaryHeight + 8 + visibleNonAppRows * scaledRowHeight + 12
        }
        let traceSectionHeight: CGFloat
        if rows.isEmpty {
            traceSectionHeight = summaryHeight + 12
        } else {
            let preferredTraceListHeight = max(DesignTokens.scaledDimension(140), min(CGFloat(rows.count), 4) * scaledRowHeight)
            traceSectionHeight = summaryHeight + 8 + preferredTraceListHeight
        }
        let computedHeight = 20 + iconHeight + 14 + noticeTotalHeight + nonAppSectionHeight + traceSectionHeight + 14 + btnHeight + 18
        let sheetHeight: CGFloat = min(680, max(204, computedHeight))

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: sheetWidth, height: sheetHeight),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.title =
            mode == .moveToTrash
            ? GotooL10n.text("appUninstall.sheet.windowTitleTrash", defaultValue: "Uninstall Application")
            : GotooL10n.text("appUninstall.sheet.windowTitleDelete", defaultValue: "Delete Application Immediately")
        win.isReleasedWhenClosed = false
        super.init(window: win)

        buildUI()
        applyTheme()
        updateSummaryAndButtons()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Selection Controls

    public func toggleTrace(id: String) {
        if selectedTraceIDs.contains(id) {
            selectedTraceIDs.remove(id)
        } else if traceRows.contains(where: { $0.trace.id == id }) {
            selectedTraceIDs.insert(id)
        }
        syncRowCheckStates()
        updateSummaryAndButtons()
    }

    public func toggleAccompanyingNonApp(id: String) {
        if selectedNonAppIDs.contains(id) {
            selectedNonAppIDs.remove(id)
        } else if nonAppRows.contains(where: { $0.id == id }) {
            selectedNonAppIDs.insert(id)
        }
        syncNonAppRowCheckStates()
        updateSummaryAndButtons()
    }

    @objc public func selectUserTraces() {
        selectedTraceIDs = Set(traceRows.filter { $0.trace.isSelectedByDefault }.map(\.trace.id))
        syncRowCheckStates()
        updateSummaryAndButtons()
    }

    @objc public func deselectAllTraces() {
        selectedTraceIDs.removeAll()
        syncRowCheckStates()
        updateSummaryAndButtons()
    }

    @objc public func confirmAppOnlyAction() {
        guard !didFinish else { return }
        didFinish = true
        decision = .appOnly(accompanyingNonAppURLs: selectedAccompanyingNonAppURLs)
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
    }

    @objc public func confirmAppAndTracesAction() {
        guard !didFinish else { return }
        if traceRows.isEmpty {
            confirmAppOnlyAction()
            return
        }
        let urls = selectedTraceURLs
        guard !urls.isEmpty else { return }
        didFinish = true
        decision = .appAndTraces(urls, accompanyingNonAppURLs: selectedAccompanyingNonAppURLs)
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
    }

    @objc public func cancelAction() {
        guard !didFinish else { return }
        didFinish = true
        decision = .cancel
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .cancel)
        }
    }

    @objc private func openFullDiskAccessAction() {
        FileService.openFullDiskAccessSettings()
    }

    public override func cancelOperation(_ sender: Any?) {
        cancelAction()
    }

    // MARK: - Layout & Build

    private func buildUI() {
        guard let win = window, let content = win.contentView else { return }
        win.titlebarAppearsTransparent = true

        let pad: CGFloat = 20
        let width = content.bounds.width
        let height = content.bounds.height
        let contentWidth = width - pad * 2

        // Header
        let headerTop = height - 20
        let iconSize = DesignTokens.scaledDimension(44)
        appIconView.frame = NSRect(x: pad, y: headerTop - iconSize, width: iconSize, height: iconSize)
        appIconView.imageScaling = .scaleProportionallyUpOrDown
        if let firstApp = plans.first?.app.appURL {
            appIconView.image = NSWorkspace.shared.icon(forFile: firstApp.path)
        }
        content.addSubview(appIconView)

        let textX = pad + iconSize + 12
        let textW = contentWidth - iconSize - 12
        let titleH = DesignTokens.scaledDimension(22)
        let subtitleH = DesignTokens.scaledDimension(18)
        titleLabel.stringValue = headerTitleText()
        titleLabel.font = DesignTokens.fontTitle(14.5)
        titleLabel.frame = NSRect(x: textX, y: headerTop - titleH, width: textW, height: titleH)
        content.addSubview(titleLabel)

        subtitleLabel.stringValue = headerSubtitleText()
        subtitleLabel.font = DesignTokens.fontSmall(11.5)
        subtitleLabel.frame = NSRect(x: textX, y: headerTop - titleH - 2 - subtitleH, width: textW, height: subtitleH)
        content.addSubview(subtitleLabel)

        var cursorY = headerTop - iconSize - 14

        // Notice Strip (Running app / Full Disk Access)
        let noticeLines = buildNoticeMessages()
        if !noticeLines.isEmpty {
            let noticeHeight =
                needsFullDiskAccessHint && hasRunningApp
                ? DesignTokens.scaledDimension(48)
                : DesignTokens.scaledDimension(38)
            noticeContainer.wantsLayer = true
            noticeContainer.layer?.cornerRadius = DesignTokens.radiusControl
            noticeContainer.frame = NSRect(x: pad, y: cursorY - noticeHeight, width: contentWidth, height: noticeHeight)
            content.addSubview(noticeContainer)

            noticeSymbolView.frame = NSRect(x: 10, y: 0, width: 18, height: noticeHeight)
            noticeSymbolView.symbolName = hasRunningApp ? "exclamationmark.triangle.fill" : "info.circle"
            noticeContainer.addSubview(noticeSymbolView)

            var labelRight = contentWidth - 12
            if needsFullDiskAccessHint {
                let fdaBtnH = DesignTokens.scaledDimension(24)
                fdaSettingsButton.font = DesignTokens.fontSmall(11)
                fdaSettingsButton.horizontalPadding = 10
                fdaSettingsButton.verticalPadding = 3
                fdaSettingsButton.target = self
                fdaSettingsButton.action = #selector(openFullDiskAccessAction)
                let btnW = max(96, ceil(fdaSettingsButton.intrinsicContentSize.width) + 8)
                fdaSettingsButton.frame = NSRect(
                    x: contentWidth - 10 - btnW,
                    y: round((noticeHeight - fdaBtnH) / 2),
                    width: btnW,
                    height: fdaBtnH
                )
                noticeContainer.addSubview(fdaSettingsButton)
                labelRight = fdaSettingsButton.frame.minX - 10
            }

            noticeLabel.stringValue = noticeLines.joined(separator: "\n")
            noticeLabel.font = DesignTokens.fontSmall(11.5)
            noticeLabel.maximumNumberOfLines = 2
            noticeLabel.lineBreakMode = .byTruncatingTail
            let labelHeight = noticeLines.count > 1 ? DesignTokens.scaledDimension(32) : DesignTokens.scaledDimension(18)
            noticeLabel.frame = NSRect(
                x: 34,
                y: round((noticeHeight - labelHeight) / 2),
                width: max(80, labelRight - 34),
                height: labelHeight
            )
            noticeContainer.addSubview(noticeLabel)

            cursorY -= noticeHeight + 12
        }

        // Footer buttons
        let footerY: CGFloat = 18
        let btnHeight = DesignTokens.scaledDimension(28)

        cancelButton.target = self
        cancelButton.action = #selector(cancelAction)
        cancelButton.keyEquivalent = "\u{1b}"
        let cancelW = max(76, ceil(cancelButton.intrinsicContentSize.width) + 14)
        cancelButton.frame = NSRect(x: pad, y: footerY, width: cancelW, height: btnHeight)
        content.addSubview(cancelButton)

        confirmCleanButton.target = self
        confirmCleanButton.action = #selector(confirmAppAndTracesAction)
        confirmCleanButton.keyEquivalent = mode == .moveToTrash ? "\r" : ""
        confirmCleanButton.frame = NSRect(x: width - pad - 150, y: footerY, width: 150, height: btnHeight)
        content.addSubview(confirmCleanButton)

        appOnlyButton.target = self
        appOnlyButton.action = #selector(confirmAppOnlyAction)
        appOnlyButton.isHidden = traceRows.isEmpty
        if !traceRows.isEmpty {
            let appOnlyW = max(108, ceil(appOnlyButton.intrinsicContentSize.width) + 14)
            appOnlyButton.frame = NSRect(x: confirmCleanButton.frame.minX - 10 - appOnlyW, y: footerY, width: appOnlyW, height: btnHeight)
            content.addSubview(appOnlyButton)
        }

        let summaryHeight = DesignTokens.scaledDimension(26)
        let smallBtnHeight = DesignTokens.scaledDimension(24)
        let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path

        // Co-selected non-app items section
        if !nonAppRows.isEmpty {
            nonAppSummaryLabel.font = DesignTokens.fontSmall(12)
            nonAppSummaryLabel.frame = NSRect(x: pad, y: cursorY - summaryHeight, width: contentWidth, height: summaryHeight)
            content.addSubview(nonAppSummaryLabel)

            let visibleNonAppCount = min(CGFloat(nonAppRows.count), 3)
            let nonAppListHeight = visibleNonAppCount * nonAppRowHeight
            let nonAppListTopY = cursorY - summaryHeight - 8
            let nonAppListBottomY = nonAppListTopY - nonAppListHeight

            nonAppListContainer.wantsLayer = true
            nonAppListContainer.layer?.cornerRadius = DesignTokens.radiusControl
            nonAppListContainer.layer?.masksToBounds = true
            nonAppListContainer.frame = NSRect(x: pad, y: nonAppListBottomY, width: contentWidth, height: nonAppListHeight)
            content.addSubview(nonAppListContainer)

            nonAppScrollView.frame = nonAppListContainer.bounds
            nonAppScrollView.autoresizingMask = [.width, .height]
            nonAppScrollView.hasVerticalScroller = true
            nonAppScrollView.hasHorizontalScroller = false
            nonAppScrollView.autohidesScrollers = true
            nonAppScrollView.drawsBackground = false
            nonAppScrollView.borderType = .noBorder
            nonAppListContainer.addSubview(nonAppScrollView)

            let nonAppDocHeight = max(nonAppListHeight, CGFloat(nonAppRows.count) * nonAppRowHeight)
            nonAppDocumentView.frame = NSRect(x: 0, y: 0, width: contentWidth, height: nonAppDocHeight)
            nonAppScrollView.documentView = nonAppDocumentView

            var builtNonAppViews: [NonAppRowView] = []
            for (idx, model) in nonAppRows.enumerated() {
                let row = NonAppRowView(
                    frame: NSRect(x: 0, y: CGFloat(idx) * nonAppRowHeight, width: contentWidth, height: nonAppRowHeight),
                    id: model.id,
                    entry: model.entry,
                    sizeBytes: model.sizeBytes,
                    abbreviatedPath: abbreviateHomePath(model.entry.url.path, homePath: homePath),
                    isChecked: selectedNonAppIDs.contains(model.id),
                    showsDivider: idx < nonAppRows.count - 1
                )
                row.onToggle = { [weak self] itemID, checked in
                    guard let self else { return }
                    if checked {
                        self.selectedNonAppIDs.insert(itemID)
                    } else {
                        self.selectedNonAppIDs.remove(itemID)
                    }
                    self.updateSummaryAndButtons()
                }
                nonAppDocumentView.addSubview(row)
                builtNonAppViews.append(row)
            }
            nonAppRowViews = builtNonAppViews
            cursorY = nonAppListBottomY - 12
        } else {
            nonAppSummaryLabel.isHidden = true
            nonAppListContainer.isHidden = true
        }

        let summaryTopY = cursorY

        if traceRows.isEmpty {
            summaryLabel.stringValue = GotooL10n.text(
                "appUninstall.sheet.noTracesSummary",
                defaultValue: "No associated Library traces were found for this app."
            )
            summaryLabel.font = DesignTokens.fontSmall(12)
            summaryLabel.frame = NSRect(x: pad, y: summaryTopY - summaryHeight, width: contentWidth, height: summaryHeight)
            content.addSubview(summaryLabel)
            emptyStateLabel.isHidden = true
            listContainer.isHidden = true
            return
        }

        // Traces Header Bar
        deselectAllButton.font = DesignTokens.fontSmall(11)
        deselectAllButton.horizontalPadding = 8
        deselectAllButton.verticalPadding = 2
        deselectAllButton.target = self
        deselectAllButton.action = #selector(deselectAllTraces)
        let deselectW = max(68, ceil(deselectAllButton.intrinsicContentSize.width) + 6)
        deselectAllButton.frame = NSRect(
            x: width - pad - deselectW,
            y: summaryTopY - summaryHeight + round((summaryHeight - smallBtnHeight) / 2),
            width: deselectW,
            height: smallBtnHeight
        )
        content.addSubview(deselectAllButton)

        selectUserButton.font = DesignTokens.fontSmall(11)
        selectUserButton.horizontalPadding = 8
        selectUserButton.verticalPadding = 2
        selectUserButton.target = self
        selectUserButton.action = #selector(selectUserTraces)
        let selectUserW = max(84, ceil(selectUserButton.intrinsicContentSize.width) + 6)
        selectUserButton.frame = NSRect(
            x: deselectAllButton.frame.minX - 6 - selectUserW,
            y: summaryTopY - summaryHeight + round((summaryHeight - smallBtnHeight) / 2),
            width: selectUserW,
            height: smallBtnHeight
        )
        content.addSubview(selectUserButton)

        summaryLabel.font = DesignTokens.fontSmall(12)
        summaryLabel.frame = NSRect(
            x: pad,
            y: summaryTopY - summaryHeight,
            width: max(120, selectUserButton.frame.minX - pad - 8),
            height: summaryHeight
        )
        content.addSubview(summaryLabel)

        // Scrollable Trace List
        let listBottomY = footerY + btnHeight + 14
        let listTopY = summaryTopY - summaryHeight - 8
        let listHeight = max(DesignTokens.scaledDimension(120), listTopY - listBottomY)
        listContainer.wantsLayer = true
        listContainer.layer?.cornerRadius = DesignTokens.radiusControl
        listContainer.layer?.masksToBounds = true
        listContainer.frame = NSRect(x: pad, y: listBottomY, width: contentWidth, height: listHeight)
        content.addSubview(listContainer)

        scrollView.frame = listContainer.bounds
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        listContainer.addSubview(scrollView)

        let rowHeight = traceRowHeight
        let docHeight = max(listHeight, CGFloat(traceRows.count) * rowHeight)
        documentView.frame = NSRect(x: 0, y: 0, width: contentWidth, height: docHeight)
        scrollView.documentView = documentView

        let showAppPrefix = plans.count > 1

        var builtRows: [TraceRowView] = []
        for (idx, model) in traceRows.enumerated() {
            let row = TraceRowView(
                frame: NSRect(x: 0, y: CGFloat(idx) * rowHeight, width: contentWidth, height: rowHeight),
                trace: model.trace,
                appNamePrefix: showAppPrefix ? model.appDisplayName : nil,
                abbreviatedPath: abbreviateHomePath(model.trace.url.path, homePath: homePath),
                isChecked: selectedTraceIDs.contains(model.trace.id),
                showsDivider: idx < traceRows.count - 1
            )
            row.onToggle = { [weak self] traceID, checked in
                guard let self else { return }
                if checked {
                    self.selectedTraceIDs.insert(traceID)
                } else {
                    self.selectedTraceIDs.remove(traceID)
                }
                self.updateSummaryAndButtons()
            }
            documentView.addSubview(row)
            builtRows.append(row)
        }
        rowViews = builtRows
    }

    public func applyTheme() {
        guard let win = window, let content = win.contentView else { return }
        let theme = AppState.shared.resolvedTheme
        win.appearance = theme.appearance
        win.backgroundColor = theme.windowBackground
        content.wantsLayer = true
        content.layer?.backgroundColor = theme.windowBackground.cgColor

        titleLabel.textColor = theme.inkPrimary
        subtitleLabel.textColor = theme.inkSecondary
        nonAppSummaryLabel.textColor = theme.inkPrimary
        summaryLabel.textColor = theme.inkPrimary
        emptyStateLabel.textColor = theme.inkSecondary

        let containerBorderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let containerBorderColor =
            theme.isIncreasedContrast
            ? theme.strokeStrong.cgColor
            : theme.hairline.cgColor

        if !noticeContainer.isHidden {
            noticeContainer.layer?.backgroundColor =
                hasRunningApp
                ? theme.warning.withAlphaComponent(theme.isDark ? 0.16 : 0.12).cgColor
                : theme.surfaceRaised.cgColor
            noticeContainer.layer?.borderWidth = containerBorderWidth
            noticeContainer.layer?.borderColor = containerBorderColor
            noticeSymbolView.tintColor = hasRunningApp ? theme.warning : theme.inkSecondary
            noticeLabel.textColor = theme.inkPrimary
        }

        if !nonAppListContainer.isHidden {
            nonAppListContainer.layer?.backgroundColor = theme.surfaceRaised.cgColor
            nonAppListContainer.layer?.borderWidth = containerBorderWidth
            nonAppListContainer.layer?.borderColor = containerBorderColor
            for row in nonAppRowViews {
                row.applyTheme(theme)
            }
        }

        listContainer.layer?.backgroundColor = theme.surfaceRaised.cgColor
        listContainer.layer?.borderWidth = containerBorderWidth
        listContainer.layer?.borderColor = containerBorderColor

        for row in rowViews {
            row.applyTheme(theme)
        }

        fdaSettingsButton.applyTheme()
        selectUserButton.applyTheme()
        deselectAllButton.applyTheme()
        cancelButton.applyTheme()
        appOnlyButton.applyTheme()
        confirmCleanButton.applyTheme()
    }

    private func syncRowCheckStates() {
        for row in rowViews {
            row.isChecked = selectedTraceIDs.contains(row.trace.id)
        }
    }

    private func syncNonAppRowCheckStates() {
        for row in nonAppRowViews {
            row.isChecked = selectedNonAppIDs.contains(row.itemID)
        }
    }

    private func confirmButtonTooltip(for label: String) -> String {
        mode == .moveToTrash ? String(format: "%@ ↵", label) : label
    }

    private func updateSummaryAndButtons() {
        guard let content = window?.contentView else { return }
        let pad: CGFloat = 20
        let width = content.bounds.width
        let btnHeight = DesignTokens.scaledDimension(28)

        let selectedNonAppCount = selectedNonAppIDs.count
        if !nonAppRows.isEmpty {
            let formattedNonAppSize = formatBytes(selectedAccompanyingNonAppByteCount)
            nonAppSummaryLabel.stringValue = String(
                format: GotooL10n.text(
                    "appUninstall.sheet.nonAppSummaryFormat",
                    defaultValue: "%lld co-selected item(s) · %lld selected (%@)"
                ),
                Int64(nonAppRows.count),
                Int64(selectedNonAppCount),
                formattedNonAppSize
            )
        }
        titleLabel.stringValue = headerTitleText()
        subtitleLabel.stringValue = headerSubtitleText()

        if traceRows.isEmpty {
            confirmCleanButton.isEnabled = true
            let label: String
            if selectedNonAppCount > 0 {
                let totalItems = plans.count + selectedNonAppCount
                label =
                    mode == .moveToTrash
                    ? String(
                        format: GotooL10n.text(
                            "appUninstall.sheet.moveItemsToTrashFormat",
                            defaultValue: "Move %lld Item(s) to Trash"
                        ),
                        Int64(totalItems)
                    )
                    : String(
                        format: GotooL10n.text(
                            "appUninstall.sheet.deleteItemsImmediatelyFormat",
                            defaultValue: "Delete %lld Item(s) Immediately"
                        ),
                        Int64(totalItems)
                    )
            } else {
                label =
                    mode == .moveToTrash
                    ? GotooL10n.text("appUninstall.sheet.moveToTrash", defaultValue: "Move to Trash")
                    : GotooL10n.text("appUninstall.sheet.deleteImmediately", defaultValue: "Delete Immediately")
            }
            confirmCleanButton.title = label
            confirmCleanButton.toolTip = confirmButtonTooltip(for: label)
            let confirmW = max(124, ceil(confirmCleanButton.intrinsicContentSize.width) + 16)
            confirmCleanButton.frame = NSRect(x: width - pad - confirmW, y: 18, width: confirmW, height: btnHeight)
            return
        }

        let selectedCount = selectedTraceIDs.count
        let formattedSize = formatBytes(selectedTraceByteCount)
        summaryLabel.stringValue = String(
            format: GotooL10n.text(
                "appUninstall.sheet.tracesSummaryFormat",
                defaultValue: "%lld associated traces found · %lld selected (%@)"
            ),
            Int64(traceRows.count),
            Int64(selectedCount),
            formattedSize
        )

        let appOnlyTitle: String
        if selectedNonAppCount > 0 {
            appOnlyTitle =
                mode == .moveToTrash
                ? String(
                    format: GotooL10n.text(
                        "appUninstall.sheet.moveAppAndFilesFormat",
                        defaultValue: "Move App & %lld File(s)"
                    ),
                    Int64(selectedNonAppCount)
                )
                : String(
                    format: GotooL10n.text(
                        "appUninstall.sheet.deleteAppAndFilesFormat",
                        defaultValue: "Delete App & %lld File(s)"
                    ),
                    Int64(selectedNonAppCount)
                )
        } else {
            appOnlyTitle =
                mode == .moveToTrash
                ? GotooL10n.text("appUninstall.sheet.moveAppOnly", defaultValue: "Move App Only")
                : GotooL10n.text("appUninstall.sheet.deleteAppOnly", defaultValue: "Delete App Only")
        }
        appOnlyButton.title = appOnlyTitle
        appOnlyButton.toolTip = appOnlyTitle

        let totalExtraCount = selectedCount + selectedNonAppCount
        let cleanTitle: String
        if mode == .moveToTrash {
            cleanTitle = String(
                format: GotooL10n.text(
                    "appUninstall.sheet.uninstallAndCleanFormat",
                    defaultValue: "Uninstall & Clean (%lld)"
                ),
                Int64(totalExtraCount)
            )
        } else {
            cleanTitle = String(
                format: GotooL10n.text(
                    "appUninstall.sheet.deleteAndCleanFormat",
                    defaultValue: "Delete & Clean (%lld)"
                ),
                Int64(totalExtraCount)
            )
        }
        confirmCleanButton.title = cleanTitle
        confirmCleanButton.toolTip = confirmButtonTooltip(for: cleanTitle)
        confirmCleanButton.isEnabled = selectedCount > 0

        let confirmW = max(148, ceil(confirmCleanButton.intrinsicContentSize.width) + 18)
        confirmCleanButton.frame = NSRect(x: width - pad - confirmW, y: 18, width: confirmW, height: btnHeight)
        let appOnlyW = max(108, ceil(appOnlyButton.intrinsicContentSize.width) + 16)
        appOnlyButton.frame = NSRect(x: confirmCleanButton.frame.minX - 10 - appOnlyW, y: 18, width: appOnlyW, height: btnHeight)

        deselectAllButton.isEnabled = selectedCount > 0
        rebuildKeyViewLoop()
    }

    private func headerTitleText() -> String {
        let nonAppCount = selectedNonAppIDs.count
        if plans.count == 1, let app = plans.first?.app {
            if nonAppCount > 0 {
                if mode == .moveToTrash {
                    return String(
                        format: GotooL10n.text(
                            "appUninstall.sheet.titleTrashSingleWithItems",
                            defaultValue: "Move \"%@\" and %lld Other Item(s) to Trash?"
                        ),
                        app.displayName,
                        Int64(nonAppCount)
                    )
                }
                return String(
                    format: GotooL10n.text(
                        "appUninstall.sheet.titleDeleteSingleWithItems",
                        defaultValue: "Delete \"%@\" and %lld Other Item(s) Immediately?"
                    ),
                    app.displayName,
                    Int64(nonAppCount)
                )
            }
            if mode == .moveToTrash {
                return String(
                    format: GotooL10n.text("appUninstall.sheet.titleTrashSingle", defaultValue: "Move \"%@\" to Trash?"),
                    app.displayName
                )
            }
            return String(
                format: GotooL10n.text("appUninstall.sheet.titleDeleteSingle", defaultValue: "Delete \"%@\" Immediately?"),
                app.displayName
            )
        }
        if nonAppCount > 0 {
            if mode == .moveToTrash {
                return String(
                    format: GotooL10n.text(
                        "appUninstall.sheet.titleTrashMultipleWithItems",
                        defaultValue: "Move %lld Apps and %lld Other Item(s) to Trash?"
                    ),
                    Int64(plans.count),
                    Int64(nonAppCount)
                )
            }
            return String(
                format: GotooL10n.text(
                    "appUninstall.sheet.titleDeleteMultipleWithItems",
                    defaultValue: "Delete %lld Apps and %lld Other Item(s) Immediately?"
                ),
                Int64(plans.count),
                Int64(nonAppCount)
            )
        }
        if mode == .moveToTrash {
            return String(
                format: GotooL10n.text("appUninstall.sheet.titleTrashMultiple", defaultValue: "Move %lld Apps to Trash?"),
                Int64(plans.count)
            )
        }
        return String(
            format: GotooL10n.text("appUninstall.sheet.titleDeleteMultiple", defaultValue: "Delete %lld Apps Immediately?"),
            Int64(plans.count)
        )
    }

    private func headerSubtitleText() -> String {
        let baseSubtitle: String
        if plans.count == 1, let app = plans.first?.app {
            var parts: [String] = []
            if let bid = app.bundleIdentifier, !bid.isEmpty {
                parts.append(bid)
            }
            if let ver = app.version, !ver.isEmpty {
                parts.append("v\(ver)")
            }
            parts.append(formatBytes(app.appSizeBytes))
            if app.likelyRequiresPrivilegedRemoval {
                parts.append(GotooL10n.text("appUninstall.sheet.mayRequestAuth", defaultValue: "Admin auth may be requested"))
            }
            baseSubtitle = parts.joined(separator: " · ")
        } else {
            let totalSize = plans.reduce(Int64(0)) { $0 + $1.app.appSizeBytes }
            let names = plans.prefix(3).map(\.app.displayName).joined(separator: ", ")
            baseSubtitle = String(
                format: GotooL10n.text("appUninstall.sheet.subtitleMultiple", defaultValue: "%@ · Total app size %@"),
                names,
                formatBytes(totalSize)
            )
        }
        let nonAppCount = selectedNonAppIDs.count
        guard nonAppCount > 0 else { return baseSubtitle }
        let suffix = String(
            format: GotooL10n.text(
                "appUninstall.sheet.subtitleNonAppSuffix",
                defaultValue: "%lld co-selected item(s) (%@)"
            ),
            Int64(nonAppCount),
            formatBytes(selectedAccompanyingNonAppByteCount)
        )
        return "\(baseSubtitle) · \(suffix)"
    }

    private func buildNoticeMessages() -> [String] {
        var lines: [String] = []
        if hasRunningApp {
            lines.append(
                GotooL10n.text(
                    "appUninstall.sheet.runningAppNotice",
                    defaultValue: "This app is currently running and will be asked to quit before removal."
                )
            )
        }
        if needsFullDiskAccessHint {
            lines.append(
                GotooL10n.text(
                    "appUninstall.sheet.fdaHint",
                    defaultValue: "Grant Full Disk Access to scan more protected sandbox leftovers."
                )
            )
        }
        return lines
    }

    private func abbreviateHomePath(_ path: String, homePath: String) -> String {
        let prefix = homePath.hasSuffix("/") ? homePath : homePath + "/"
        if path.hasPrefix(prefix) {
            return "~/" + path.dropFirst(prefix.count)
        }
        return path
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    // MARK: - Subviews

    private final class FlippedDocumentView: NSView {
        override var isFlipped: Bool { true }
    }

    private final class TraceRowView: NSView {
        let trace: AppTraceItem
        var onToggle: ((String, Bool) -> Void)?

        var isChecked: Bool {
            get { checkbox.isChecked }
            set { checkbox.isChecked = newValue }
        }

        var titleFrameForTesting: NSRect { titleLabel.frame }
        var pathFrameForTesting: NSRect { pathLabel.frame }

        private let checkbox: GotooCheckBox
        private let titleLabel = NSTextField.gotooOpticallyCenteredLabel()
        private let pathLabel = NSTextField.gotooOpticallyCenteredLabel()
        private let sizeLabel = NSTextField.gotooOpticallyCenteredLabel(alignment: .right)
        private let badgeLabel = NSTextField.gotooOpticallyCenteredLabel(alignment: .center)
        private let badgeContainer = NSView(frame: .zero)
        private let dividerView = NSView(frame: .zero)

        init(
            frame: NSRect,
            trace: AppTraceItem,
            appNamePrefix: String?,
            abbreviatedPath: String,
            isChecked: Bool,
            showsDivider: Bool
        ) {
            self.trace = trace
            self.checkbox = GotooCheckBox(title: "", isChecked: isChecked)
            super.init(frame: frame)
            wantsLayer = true
            toolTip = trace.url.path

            checkbox.onToggle = { [weak self] checked in
                guard let self else { return }
                self.onToggle?(self.trace.id, checked)
            }
            checkbox.frame = NSRect(
                x: 8, y: round((frame.height - DesignTokens.minPointerTarget) / 2), width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget)
            checkbox.setAccessibilityLabel("\(trace.category.localizedTitle) \(trace.url.lastPathComponent)")
            addSubview(checkbox)

            let sizeW = DesignTokens.scaledDimension(74)
            sizeLabel.stringValue = ByteCountFormatter.string(fromByteCount: trace.sizeBytes, countStyle: .file)
            sizeLabel.font = DesignTokens.fontSmall(11.5)
            sizeLabel.frame = NSRect(x: frame.width - 12 - sizeW, y: 0, width: sizeW, height: frame.height)
            addSubview(sizeLabel)

            let textX = checkbox.frame.maxX + 4
            let maxTextW = max(120, sizeLabel.frame.minX - 8 - textX)
            let topInset = DesignTokens.scaledDimension(7)
            let titleH = DesignTokens.scaledDimension(18)
            let pathH = DesignTokens.scaledDimension(16)
            let badgeH = DesignTokens.scaledDimension(16)

            let baseTitle = appNamePrefix.map { "\($0) · \(trace.category.localizedTitle)" } ?? trace.category.localizedTitle
            titleLabel.stringValue = baseTitle
            titleLabel.font = DesignTokens.fontBody(12)
            let titleWidth = min(maxTextW, ceil(titleLabel.intrinsicContentSize.width) + 2)
            titleLabel.frame = NSRect(x: textX, y: topInset, width: titleWidth, height: titleH)
            addSubview(titleLabel)

            let badgeText: String?
            if trace.isSharedWithOtherApps {
                badgeText = GotooL10n.text("appUninstall.sheet.badgeShared", defaultValue: "Shared")
                if !trace.sharedAppNames.isEmpty {
                    let sharedList = trace.sharedAppNames.joined(separator: ", ")
                    badgeContainer.toolTip = String(
                        format: GotooL10n.text("appUninstall.sheet.badgeSharedTooltip", defaultValue: "Also used by: %@"),
                        sharedList
                    )
                }
            } else if trace.scope == .system {
                badgeText = GotooL10n.text("appUninstall.sheet.badgeSystemAdmin", defaultValue: "System · Admin")
            } else {
                badgeText = nil
            }

            if let badgeText {
                badgeContainer.wantsLayer = true
                badgeContainer.layer?.cornerRadius = 5
                badgeLabel.stringValue = badgeText
                badgeLabel.font = DesignTokens.fontSmall(9.5)
                let badgeW = min(max(44, ceil(badgeLabel.intrinsicContentSize.width) + 12), max(44, maxTextW - titleWidth - 8))
                let badgeY = topInset + round((titleH - badgeH) / 2)
                badgeContainer.frame = NSRect(x: titleLabel.frame.maxX + 6, y: badgeY, width: badgeW, height: badgeH)
                badgeLabel.frame = badgeContainer.bounds
                badgeContainer.addSubview(badgeLabel)
                addSubview(badgeContainer)
            } else {
                badgeContainer.isHidden = true
            }

            pathLabel.stringValue = abbreviatedPath
            pathLabel.font = DesignTokens.fontSmall(11)
            pathLabel.lineBreakMode = .byTruncatingMiddle
            pathLabel.frame = NSRect(x: textX, y: topInset + titleH, width: maxTextW, height: pathH)
            pathLabel.toolTip = trace.url.path
            addSubview(pathLabel)

            if showsDivider {
                dividerView.wantsLayer = true
                dividerView.frame = NSRect(
                    x: textX,
                    y: frame.height - DesignTokens.strokeHairline,
                    width: frame.width - textX - 10,
                    height: DesignTokens.strokeHairline
                )
                addSubview(dividerView)
            } else {
                dividerView.isHidden = true
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isFlipped: Bool { true }

        override func mouseUp(with event: NSEvent) {
            let local = convert(event.locationInWindow, from: nil)
            if bounds.contains(local), !checkbox.frame.contains(local) {
                let next = !checkbox.isChecked
                checkbox.isChecked = next
                onToggle?(trace.id, next)
                return
            }
            super.mouseUp(with: event)
        }

        func applyTheme(_ theme: ResolvedTheme) {
            titleLabel.textColor = theme.inkPrimary
            pathLabel.textColor = theme.inkSecondary
            sizeLabel.textColor = theme.inkSecondary
            let dividerHeight = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            dividerView.frame.size.height = dividerHeight
            dividerView.frame.origin.y = bounds.height - dividerHeight
            dividerView.layer?.backgroundColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).cgColor
            if !badgeContainer.isHidden {
                let tone = trace.isSharedWithOtherApps ? theme.warning : theme.accent
                badgeContainer.layer?.backgroundColor = tone.withAlphaComponent(theme.isDark ? 0.22 : 0.14).cgColor
                badgeLabel.textColor = tone
            }
            checkbox.needsDisplay = true
        }
    }

    private final class NonAppRowView: NSView {
        let itemID: String
        var onToggle: ((String, Bool) -> Void)?

        var isChecked: Bool {
            get { checkbox.isChecked }
            set { checkbox.isChecked = newValue }
        }

        var titleFrameForTesting: NSRect { titleLabel.frame }
        var pathFrameForTesting: NSRect { pathLabel.frame }

        private let checkbox: GotooCheckBox
        private let titleLabel = NSTextField.gotooOpticallyCenteredLabel()
        private let pathLabel = NSTextField.gotooOpticallyCenteredLabel()
        private let sizeLabel = NSTextField.gotooOpticallyCenteredLabel(alignment: .right)
        private let badgeLabel = NSTextField.gotooOpticallyCenteredLabel(alignment: .center)
        private let badgeContainer = NSView(frame: .zero)
        private let dividerView = NSView(frame: .zero)

        init(
            frame: NSRect,
            id: String,
            entry: FileEntry,
            sizeBytes: Int64,
            abbreviatedPath: String,
            isChecked: Bool,
            showsDivider: Bool
        ) {
            self.itemID = id
            self.checkbox = GotooCheckBox(title: "", isChecked: isChecked)
            super.init(frame: frame)
            wantsLayer = true
            toolTip = entry.url.path

            checkbox.onToggle = { [weak self] checked in
                guard let self else { return }
                self.onToggle?(self.itemID, checked)
            }
            checkbox.frame = NSRect(
                x: 8, y: round((frame.height - DesignTokens.minPointerTarget) / 2), width: DesignTokens.minPointerTarget, height: DesignTokens.minPointerTarget)
            checkbox.setAccessibilityLabel(entry.name)
            addSubview(checkbox)

            let sizeW = DesignTokens.scaledDimension(74)
            let hasKnownSize = entry.fileSize != nil || entry.sizeOnDisk != nil
            sizeLabel.stringValue = hasKnownSize ? ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file) : "—"
            sizeLabel.font = DesignTokens.fontSmall(11.5)
            sizeLabel.frame = NSRect(x: frame.width - 12 - sizeW, y: 0, width: sizeW, height: frame.height)
            addSubview(sizeLabel)

            let textX = checkbox.frame.maxX + 4
            let maxTextW = max(120, sizeLabel.frame.minX - 8 - textX)
            let topInset = DesignTokens.scaledDimension(7)
            let titleH = DesignTokens.scaledDimension(18)
            let pathH = DesignTokens.scaledDimension(16)
            let badgeH = DesignTokens.scaledDimension(16)

            titleLabel.stringValue = entry.name
            titleLabel.font = DesignTokens.fontBody(12)
            let titleWidth = min(maxTextW, ceil(titleLabel.intrinsicContentSize.width) + 2)
            titleLabel.frame = NSRect(x: textX, y: topInset, width: titleWidth, height: titleH)
            addSubview(titleLabel)

            let badgeText =
                entry.isDirectory
                ? GotooL10n.text("appUninstall.sheet.badgeFolder", defaultValue: "Folder")
                : GotooL10n.text("appUninstall.sheet.badgeFile", defaultValue: "File")
            badgeContainer.wantsLayer = true
            badgeContainer.layer?.cornerRadius = 5
            badgeLabel.stringValue = badgeText
            badgeLabel.font = DesignTokens.fontSmall(9.5)
            let badgeW = min(max(36, ceil(badgeLabel.intrinsicContentSize.width) + 12), max(36, maxTextW - titleWidth - 8))
            let badgeY = topInset + round((titleH - badgeH) / 2)
            badgeContainer.frame = NSRect(x: titleLabel.frame.maxX + 6, y: badgeY, width: badgeW, height: badgeH)
            badgeLabel.frame = badgeContainer.bounds
            badgeContainer.addSubview(badgeLabel)
            addSubview(badgeContainer)

            pathLabel.stringValue = abbreviatedPath
            pathLabel.font = DesignTokens.fontSmall(11)
            pathLabel.lineBreakMode = .byTruncatingMiddle
            pathLabel.frame = NSRect(x: textX, y: topInset + titleH, width: maxTextW, height: pathH)
            pathLabel.toolTip = entry.url.path
            addSubview(pathLabel)

            if showsDivider {
                dividerView.wantsLayer = true
                dividerView.frame = NSRect(
                    x: textX,
                    y: frame.height - DesignTokens.strokeHairline,
                    width: frame.width - textX - 10,
                    height: DesignTokens.strokeHairline
                )
                addSubview(dividerView)
            } else {
                dividerView.isHidden = true
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isFlipped: Bool { true }

        override func mouseUp(with event: NSEvent) {
            let local = convert(event.locationInWindow, from: nil)
            if bounds.contains(local), !checkbox.frame.contains(local) {
                let next = !checkbox.isChecked
                checkbox.isChecked = next
                onToggle?(itemID, next)
                return
            }
            super.mouseUp(with: event)
        }

        func applyTheme(_ theme: ResolvedTheme) {
            titleLabel.textColor = theme.inkPrimary
            pathLabel.textColor = theme.inkSecondary
            sizeLabel.textColor = theme.inkSecondary
            let dividerHeight = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            dividerView.frame.size.height = dividerHeight
            dividerView.frame.origin.y = bounds.height - dividerHeight
            dividerView.layer?.backgroundColor = (theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline).cgColor
            badgeContainer.layer?.backgroundColor = theme.inkSecondary.withAlphaComponent(theme.isDark ? 0.20 : 0.12).cgColor
            badgeLabel.textColor = theme.inkSecondary
            checkbox.needsDisplay = true
        }
    }
}
