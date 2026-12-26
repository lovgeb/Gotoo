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
public final class AppUninstallSheetController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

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
    public var announcementService: AccessibilityAnnouncementService = .shared

    private let traceRows: [TraceEntryRowModel]
    private var selectedTraceIDs: Set<String>
    private let nonAppRows: [NonAppEntryRowModel]
    private var selectedNonAppIDs: Set<String>
    private var didFinish = false
    private var isProgrammaticResize = false

    internal var traceRowHeight: CGFloat { DesignTokens.scaledRowHeight(48) }
    internal var nonAppRowHeight: CGFloat { DesignTokens.scaledRowHeight(48) }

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

        var rows: [TraceEntryRowModel] = []
        var initialSelection: Set<String> = []
        var seenTraceIDs: Set<String> = []
        for plan in plans {
            for trace in plan.traces where seenTraceIDs.insert(trace.id).inserted {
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
        let sheetHeight: CGFloat = rows.isEmpty ? (hasNotice ? 248 : 204) : (hasNotice ? 476 : 430)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: sheetWidth, height: sheetHeight),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title =
            mode == .moveToTrash
            ? GotooL10n.text("appUninstall.sheet.windowTitleTrash", defaultValue: "Uninstall Application")
            : GotooL10n.text("appUninstall.sheet.windowTitleDelete", defaultValue: "Delete Application Immediately")
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self

        buildUI()
        registerForThemeUpdates()
        applyTheme()
        updateSummaryAndButtons(announce: false)
        relayout()
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Accessibility Focus Order

    public override func keyViewLoopRoots() -> [NSView] {
        var roots: [NSView] = []
        if !noticeContainer.isHidden, noticeContainer.superview != nil {
            roots.append(noticeContainer)
        }
        if !nonAppRows.isEmpty, !nonAppListContainer.isHidden, nonAppListContainer.superview != nil {
            roots.append(nonAppListContainer)
        }
        if !traceRows.isEmpty {
            if !selectUserButton.isHidden, selectUserButton.superview != nil {
                roots.append(selectUserButton)
            }
            if !deselectAllButton.isHidden, deselectAllButton.superview != nil {
                roots.append(deselectAllButton)
            }
            if !listContainer.isHidden, listContainer.superview != nil {
                roots.append(listContainer)
            }
        }
        if !cancelButton.isHidden, cancelButton.superview != nil {
            roots.append(cancelButton)
        }
        if !appOnlyButton.isHidden, appOnlyButton.superview != nil {
            roots.append(appOnlyButton)
        }
        if !confirmCleanButton.isHidden, confirmCleanButton.superview != nil {
            roots.append(confirmCleanButton)
        }
        return roots
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        if !nonAppRows.isEmpty,
            let firstNonAppCheckbox = nonAppRowViews.first?.focusableCheckbox,
            !firstNonAppCheckbox.isHidden,
            firstNonAppCheckbox.isEnabled
        {
            return firstNonAppCheckbox
        }
        if !traceRows.isEmpty {
            if !selectUserButton.isHidden, selectUserButton.isEnabled, selectUserButton.superview != nil {
                return selectUserButton
            }
            if let firstCheckbox = rowViews.first?.focusableCheckbox, !firstCheckbox.isHidden, firstCheckbox.isEnabled {
                return firstCheckbox
            }
        }
        return cancelButton
    }

    public func windowDidResize(_ notification: Notification) {
        guard !isProgrammaticResize else { return }
        relayout(resizeWindow: false)
    }

    // MARK: - Selection Controls

    public func toggleTrace(id: String) {
        if selectedTraceIDs.contains(id) {
            selectedTraceIDs.remove(id)
        } else if traceRows.contains(where: { $0.trace.id == id }) {
            selectedTraceIDs.insert(id)
        }
        syncRowCheckStates()
        updateSummaryAndButtons(announce: true)
    }

    public func toggleAccompanyingNonApp(id: String) {
        if selectedNonAppIDs.contains(id) {
            selectedNonAppIDs.remove(id)
        } else if nonAppRows.contains(where: { $0.id == id }) {
            selectedNonAppIDs.insert(id)
        }
        syncNonAppRowCheckStates()
        updateSummaryAndButtons(announce: true)
    }

    @objc public func selectUserTraces() {
        selectedTraceIDs = Set(traceRows.filter { $0.trace.isSelectedByDefault }.map(\.trace.id))
        syncRowCheckStates()
        updateSummaryAndButtons(announce: true)
    }

    @objc public func deselectAllTraces() {
        selectedTraceIDs.removeAll()
        syncRowCheckStates()
        updateSummaryAndButtons(announce: true)
    }

    @objc public func confirmAppOnlyAction() {
        guard !didFinish else { return }
        didFinish = true
        announcementService.cancelPending(for: .fileTools)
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
        announcementService.cancelPending(for: .fileTools)
        decision = .appAndTraces(urls, accompanyingNonAppURLs: selectedAccompanyingNonAppURLs)
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
    }

    @objc public func cancelAction() {
        guard !didFinish else { return }
        didFinish = true
        announcementService.cancelPending(for: .fileTools)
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

        // Header
        appIconView.imageScaling = .scaleProportionallyUpOrDown
        appIconView.setAccessibilityElement(false)
        if let firstApp = plans.first?.app.appURL {
            appIconView.image = NSWorkspace.shared.icon(forFile: firstApp.path)
        }
        content.addSubview(appIconView)

        titleLabel.stringValue = headerTitleText()
        titleLabel.font = DesignTokens.fontTitle(14.5)
        content.addSubview(titleLabel)

        subtitleLabel.stringValue = headerSubtitleText()
        subtitleLabel.font = DesignTokens.fontSmall(11.5)
        content.addSubview(subtitleLabel)

        // Notice Strip (Running app / Full Disk Access)
        let noticeLines = buildNoticeMessages()
        noticeContainer.isHidden = noticeLines.isEmpty
        fdaSettingsButton.isHidden = !needsFullDiskAccessHint
        noticeSymbolView.setAccessibilityElement(false)
        if !noticeLines.isEmpty {
            noticeContainer.wantsLayer = true
            noticeContainer.layer?.cornerRadius = DesignTokens.radiusControl
            content.addSubview(noticeContainer)

            noticeSymbolView.symbolName = hasRunningApp ? "exclamationmark.triangle.fill" : "info.circle"
            noticeContainer.addSubview(noticeSymbolView)

            if needsFullDiskAccessHint {
                fdaSettingsButton.font = DesignTokens.fontSmall(11)
                fdaSettingsButton.horizontalPadding = 10
                fdaSettingsButton.verticalPadding = 3
                fdaSettingsButton.target = self
                fdaSettingsButton.action = #selector(openFullDiskAccessAction)
                noticeContainer.addSubview(fdaSettingsButton)
            }

            noticeLabel.stringValue = noticeLines.joined(separator: "\n")
            noticeLabel.font = DesignTokens.fontSmall(11.5)
            noticeLabel.maximumNumberOfLines = 0
            noticeLabel.lineBreakMode = .byWordWrapping
            noticeContainer.addSubview(noticeLabel)
        }

        // Footer buttons
        cancelButton.target = self
        cancelButton.action = #selector(cancelAction)
        cancelButton.keyEquivalent = "\u{1b}"
        content.addSubview(cancelButton)

        confirmCleanButton.target = self
        confirmCleanButton.action = #selector(confirmAppAndTracesAction)
        confirmCleanButton.keyEquivalent = mode == .moveToTrash ? "\r" : ""
        content.addSubview(confirmCleanButton)

        appOnlyButton.target = self
        appOnlyButton.action = #selector(confirmAppOnlyAction)
        appOnlyButton.isHidden = traceRows.isEmpty
        if !traceRows.isEmpty {
            content.addSubview(appOnlyButton)
        }

        let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let rowHeight = DesignTokens.scaledRowHeight(48)
        let initialWidth = max(520, content.bounds.width - 40)

        // Co-selected non-app items section
        if !nonAppRows.isEmpty {
            nonAppSummaryLabel.isHidden = false
            nonAppSummaryLabel.font = DesignTokens.fontSmall(12)
            content.addSubview(nonAppSummaryLabel)

            nonAppListContainer.isHidden = false
            nonAppListContainer.wantsLayer = true
            nonAppListContainer.layer?.cornerRadius = DesignTokens.radiusControl
            nonAppListContainer.layer?.masksToBounds = true
            content.addSubview(nonAppListContainer)

            nonAppScrollView.autoresizingMask = [.width, .height]
            nonAppScrollView.hasVerticalScroller = true
            nonAppScrollView.hasHorizontalScroller = false
            nonAppScrollView.autohidesScrollers = true
            nonAppScrollView.drawsBackground = false
            nonAppScrollView.borderType = .noBorder
            nonAppListContainer.addSubview(nonAppScrollView)
            nonAppScrollView.documentView = nonAppDocumentView

            var builtNonAppViews: [NonAppRowView] = []
            for (idx, model) in nonAppRows.enumerated() {
                let row = NonAppRowView(
                    frame: NSRect(x: 0, y: CGFloat(idx) * rowHeight, width: initialWidth, height: rowHeight),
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
                    self.updateSummaryAndButtons(announce: true)
                }
                nonAppDocumentView.addSubview(row)
                builtNonAppViews.append(row)
            }
            nonAppRowViews = builtNonAppViews
        } else {
            nonAppSummaryLabel.isHidden = true
            nonAppListContainer.isHidden = true
        }

        if traceRows.isEmpty {
            summaryLabel.stringValue = GotooL10n.text(
                "appUninstall.sheet.noTracesSummary",
                defaultValue: "No associated Library traces were found for this app."
            )
            summaryLabel.font = DesignTokens.fontSmall(12)
            summaryLabel.maximumNumberOfLines = 0
            summaryLabel.lineBreakMode = .byWordWrapping
            summaryLabel.usesSingleLineMode = false
            content.addSubview(summaryLabel)
            selectUserButton.isHidden = true
            deselectAllButton.isHidden = true
            emptyStateLabel.isHidden = true
            listContainer.isHidden = true
            return
        }

        // Traces Header Bar
        selectUserButton.isHidden = false
        deselectAllButton.isHidden = false

        deselectAllButton.font = DesignTokens.fontSmall(11)
        deselectAllButton.horizontalPadding = 8
        deselectAllButton.verticalPadding = 2
        deselectAllButton.target = self
        deselectAllButton.action = #selector(deselectAllTraces)
        content.addSubview(deselectAllButton)

        selectUserButton.font = DesignTokens.fontSmall(11)
        selectUserButton.horizontalPadding = 8
        selectUserButton.verticalPadding = 2
        selectUserButton.target = self
        selectUserButton.action = #selector(selectUserTraces)
        content.addSubview(selectUserButton)

        summaryLabel.font = DesignTokens.fontSmall(12)
        content.addSubview(summaryLabel)

        // Scrollable Trace List
        listContainer.isHidden = false
        listContainer.wantsLayer = true
        listContainer.layer?.cornerRadius = DesignTokens.radiusControl
        listContainer.layer?.masksToBounds = true
        content.addSubview(listContainer)

        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        listContainer.addSubview(scrollView)
        scrollView.documentView = documentView

        let showAppPrefix = plans.count > 1

        var builtRows: [TraceRowView] = []
        for (idx, model) in traceRows.enumerated() {
            let row = TraceRowView(
                frame: NSRect(x: 0, y: CGFloat(idx) * rowHeight, width: initialWidth, height: rowHeight),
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
                self.updateSummaryAndButtons(announce: true)
            }
            documentView.addSubview(row)
            builtRows.append(row)
        }
        rowViews = builtRows
    }

    public func applyTextScale() {
        titleLabel.font = DesignTokens.fontTitle(14.5)
        subtitleLabel.font = DesignTokens.fontSmall(11.5)
        noticeLabel.font = DesignTokens.fontSmall(11.5)
        fdaSettingsButton.font = DesignTokens.fontSmall(11)
        nonAppSummaryLabel.font = DesignTokens.fontSmall(12)
        summaryLabel.font = DesignTokens.fontSmall(12)
        selectUserButton.font = DesignTokens.fontSmall(11)
        deselectAllButton.font = DesignTokens.fontSmall(11)
        cancelButton.font = DesignTokens.fontBody(12)
        appOnlyButton.font = DesignTokens.fontBody(12)
        confirmCleanButton.font = DesignTokens.fontBody(12)

        for row in nonAppRowViews {
            row.applyTextScale()
        }
        for row in rowViews {
            row.applyTextScale()
        }

        relayout()
    }

    private func measuredWrappedHeight(for label: NSTextField, width: CGFloat, minimumHeight: CGFloat) -> CGFloat {
        let text = label.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, width > 1 else { return minimumHeight }
        let font = label.font ?? DesignTokens.fontSmall(11.5)
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let lineH = ceil(font.ascender - font.descender + font.leading)
        return max(minimumHeight, max(ceil(rect.height), lineH) + 4)
    }

    private func fontLineHeight(_ font: NSFont?) -> CGFloat {
        let resolved = font ?? DesignTokens.fontSmall(12)
        return ceil(resolved.ascender - resolved.descender + resolved.leading)
    }

    private func relayout(resizeWindow: Bool = true) {
        guard let win = window, let content = win.contentView else { return }
        let scale = DesignTokens.activeTextScale
        let pad: CGFloat = 20
        let footerY: CGFloat = 18

        // Measure footer buttons
        let btnHeight = max(
            DesignTokens.scaledDimension(28),
            max(
                ceil(cancelButton.intrinsicContentSize.height),
                max(
                    ceil(appOnlyButton.intrinsicContentSize.height),
                    ceil(confirmCleanButton.intrinsicContentSize.height)
                )
            )
        )
        let cancelW = max(DesignTokens.scaledDimension(76), ceil(cancelButton.intrinsicContentSize.width) + 14)
        let confirmMinW: CGFloat = traceRows.isEmpty ? 124 : 148
        let confirmPadW: CGFloat = traceRows.isEmpty ? 16 : 18
        let confirmW = max(DesignTokens.scaledDimension(confirmMinW), ceil(confirmCleanButton.intrinsicContentSize.width) + confirmPadW)
        let appOnlyW = traceRows.isEmpty ? 0 : max(DesignTokens.scaledDimension(108), ceil(appOnlyButton.intrinsicContentSize.width) + 16)
        let footerButtonsWidth = cancelW + 16 + (traceRows.isEmpty ? 0 : appOnlyW + 10) + confirmW

        let baseWidth: CGFloat = scale <= 1.0 ? 560 : max(560, DesignTokens.scaledDimension(560))
        var targetWidth = max(baseWidth, footerButtonsWidth + pad * 2)
        let visibleFrame = (win.screen ?? NSScreen.main)?.visibleFrame
        if let visibleFrame {
            let maxAllowedWidth = max(560, visibleFrame.width - 40)
            targetWidth = min(targetWidth, maxAllowedWidth)
        }
        let width: CGFloat = resizeWindow ? targetWidth : max(content.bounds.width, 400)
        let contentWidth = max(320, width - pad * 2)

        // Header geometry
        let iconSize = min(64, DesignTokens.scaledDimension(44))
        let titleH = max(DesignTokens.scaledDimension(22), fontLineHeight(titleLabel.font) + 4)
        let subtitleH = max(DesignTokens.scaledDimension(18), fontLineHeight(subtitleLabel.font) + 4)
        let headerGap: CGFloat = 2
        let headerHeight = max(iconSize, titleH + headerGap + subtitleH)

        // Notice geometry
        let hasNotice = !noticeContainer.isHidden && noticeContainer.superview != nil
        var noticeHeight: CGFloat = 0
        var fdaBtnW: CGFloat = 0
        var fdaBtnH: CGFloat = 0
        var noticeLabelH: CGFloat = 0
        var noticeLabelW: CGFloat = 0
        let symbolColW = max(18, DesignTokens.scaledDimension(18))
        let noticeTextX: CGFloat = 10 + symbolColW + 6
        if hasNotice {
            var labelRight = contentWidth - 12
            if needsFullDiskAccessHint {
                fdaBtnW = max(DesignTokens.scaledDimension(96), ceil(fdaSettingsButton.intrinsicContentSize.width) + 8)
                fdaBtnH = max(DesignTokens.scaledDimension(24), ceil(fdaSettingsButton.intrinsicContentSize.height))
                labelRight = contentWidth - 10 - fdaBtnW - 10
            }
            noticeLabelW = max(80, labelRight - noticeTextX)
            let minNoticeTextH = DesignTokens.scaledDimension(18)
            noticeLabelH = measuredWrappedHeight(for: noticeLabel, width: noticeLabelW, minimumHeight: minNoticeTextH)
            let baseMinNoticeH: CGFloat =
                (needsFullDiskAccessHint && hasRunningApp)
                ? DesignTokens.scaledDimension(48)
                : DesignTokens.scaledDimension(38)
            noticeHeight = max(baseMinNoticeH, max(noticeLabelH, fdaBtnH) + 14)
        }

        // Row height
        let rowHeight = DesignTokens.scaledRowHeight(48)

        // Co-selected non-app items geometry
        let hasNonApps = !nonAppRows.isEmpty && !nonAppListContainer.isHidden && nonAppListContainer.superview != nil
        let nonAppSummaryH = hasNonApps ? max(DesignTokens.scaledDimension(26), fontLineHeight(nonAppSummaryLabel.font) + 4) : 0
        let nonAppListHeight: CGFloat = hasNonApps ? min(CGFloat(nonAppRows.count), 3) * rowHeight : 0
        let nonAppSectionHeight: CGFloat = hasNonApps ? nonAppSummaryH + 8 + nonAppListHeight + 12 : 0

        // Summary / trace action bar geometry
        let deselectW = traceRows.isEmpty ? 0 : max(DesignTokens.scaledDimension(68), ceil(deselectAllButton.intrinsicContentSize.width) + 6)
        let selectUserW = traceRows.isEmpty ? 0 : max(DesignTokens.scaledDimension(84), ceil(selectUserButton.intrinsicContentSize.width) + 6)
        let actionBtnH =
            traceRows.isEmpty
            ? 0
            : max(
                DesignTokens.scaledDimension(24),
                max(
                    ceil(selectUserButton.intrinsicContentSize.height),
                    ceil(deselectAllButton.intrinsicContentSize.height)
                )
            )
        let summarySingleLineH = max(DesignTokens.scaledDimension(26), fontLineHeight(summaryLabel.font) + 4)
        let summaryTextNeededW = ceil(summaryLabel.intrinsicContentSize.width) + 4
        let actionClusterW = selectUserW + 6 + deselectW
        let stackSummaryActions = !traceRows.isEmpty && (summaryTextNeededW + actionClusterW + 12 > contentWidth)
        let summaryAreaHeight: CGFloat
        if traceRows.isEmpty {
            summaryAreaHeight = max(summarySingleLineH, measuredWrappedHeight(for: summaryLabel, width: contentWidth, minimumHeight: summarySingleLineH))
        } else if stackSummaryActions {
            summaryAreaHeight = summarySingleLineH + 6 + actionBtnH
        } else {
            summaryAreaHeight = max(summarySingleLineH, actionBtnH)
        }

        // Total content height
        let topPad: CGFloat = 20
        let headerBottomGap: CGFloat = 14
        let noticeBottomGap: CGFloat = hasNotice ? 12 : 0
        let listTopGap: CGFloat = traceRows.isEmpty ? 0 : 8
        let listBottomGap: CGFloat = traceRows.isEmpty ? 16 : 14
        let fixedChromeHeight =
            topPad + headerHeight + headerBottomGap + noticeHeight + noticeBottomGap
            + nonAppSectionHeight
            + summaryAreaHeight + listTopGap + listBottomGap + btnHeight + footerY

        let desiredListHeight: CGFloat =
            traceRows.isEmpty ? 0 : max(DesignTokens.scaledDimension(210), min(CGFloat(traceRows.count) * rowHeight, DesignTokens.scaledDimension(260)))
        let baseMinSheetH: CGFloat =
            traceRows.isEmpty
            ? DesignTokens.scaledDimension(hasNotice ? 248 : 204)
            : DesignTokens.scaledDimension(hasNotice ? 476 : 430)
        var targetHeight = max(baseMinSheetH, fixedChromeHeight + desiredListHeight)

        if let visibleFrame {
            let maxFrameHeight = max(240, visibleFrame.height - 40)
            let maxContentHeight = win.contentRect(forFrameRect: NSRect(x: 0, y: 0, width: width, height: maxFrameHeight)).height
            targetHeight = min(targetHeight, maxContentHeight)
        }

        let minListHeight: CGFloat = traceRows.isEmpty ? 0 : max(rowHeight, DesignTokens.scaledDimension(120))
        let minContentHeight = min(targetHeight, fixedChromeHeight + minListHeight)
        let minContentWidth = min(targetWidth, max(480, footerButtonsWidth + pad * 2))
        win.minSize = win.frameRect(forContentRect: NSRect(x: 0, y: 0, width: minContentWidth, height: minContentHeight)).size

        if resizeWindow {
            let currentSize = content.bounds.size
            if abs(currentSize.width - width) > 0.5 || abs(currentSize.height - targetHeight) > 0.5 {
                isProgrammaticResize = true
                win.setContentSize(NSSize(width: width, height: targetHeight))
                isProgrammaticResize = false
            }
        }

        let finalWidth = content.bounds.width
        let finalHeight = content.bounds.height
        let finalContentWidth = max(320, finalWidth - pad * 2)

        // Position Header
        let headerTop = finalHeight - topPad
        appIconView.frame = NSRect(
            x: pad,
            y: headerTop - iconSize - max(0, floor((headerHeight - iconSize) / 2)),
            width: iconSize,
            height: iconSize
        )
        let textX = pad + iconSize + 12
        let textW = max(120, finalContentWidth - iconSize - 12)
        titleLabel.frame = NSRect(x: textX, y: headerTop - titleH, width: textW, height: titleH)
        subtitleLabel.frame = NSRect(x: textX, y: titleLabel.frame.minY - headerGap - subtitleH, width: textW, height: subtitleH)

        var cursorY = headerTop - headerHeight - headerBottomGap

        // Position Notice Strip
        if hasNotice {
            noticeContainer.frame = NSRect(x: pad, y: cursorY - noticeHeight, width: finalContentWidth, height: noticeHeight)
            noticeSymbolView.frame = NSRect(x: 10, y: 0, width: symbolColW, height: noticeHeight)
            var labelRight = finalContentWidth - 12
            if needsFullDiskAccessHint {
                fdaSettingsButton.frame = NSRect(
                    x: finalContentWidth - 10 - fdaBtnW,
                    y: round((noticeHeight - fdaBtnH) / 2),
                    width: fdaBtnW,
                    height: fdaBtnH
                )
                labelRight = fdaSettingsButton.frame.minX - 10
            }
            let effectiveNoticeW = max(80, labelRight - noticeTextX)
            let effectiveNoticeH = measuredWrappedHeight(for: noticeLabel, width: effectiveNoticeW, minimumHeight: DesignTokens.scaledDimension(18))
            noticeLabel.frame = NSRect(
                x: noticeTextX,
                y: round((noticeHeight - effectiveNoticeH) / 2),
                width: effectiveNoticeW,
                height: effectiveNoticeH
            )
            cursorY -= noticeHeight + noticeBottomGap
        }

        // Position Co-Selected Non-App Items Section
        if hasNonApps {
            nonAppSummaryLabel.frame = NSRect(x: pad, y: cursorY - nonAppSummaryH, width: finalContentWidth, height: nonAppSummaryH)
            let nonAppListTopY = cursorY - nonAppSummaryH - 8
            let nonAppListBottomY = nonAppListTopY - nonAppListHeight
            nonAppListContainer.frame = NSRect(x: pad, y: nonAppListBottomY, width: finalContentWidth, height: nonAppListHeight)
            nonAppScrollView.frame = nonAppListContainer.bounds

            let nonAppDocHeight = max(nonAppListHeight, CGFloat(nonAppRows.count) * rowHeight)
            nonAppDocumentView.frame = NSRect(x: 0, y: 0, width: finalContentWidth, height: nonAppDocHeight)
            for (idx, row) in nonAppRowViews.enumerated() {
                row.frame = NSRect(x: 0, y: CGFloat(idx) * rowHeight, width: finalContentWidth, height: rowHeight)
                row.layoutRow()
            }
            cursorY = nonAppListBottomY - 12
        }

        // Position Footer Buttons
        cancelButton.frame = NSRect(x: pad, y: footerY, width: cancelW, height: btnHeight)
        confirmCleanButton.frame = NSRect(x: finalWidth - pad - confirmW, y: footerY, width: confirmW, height: btnHeight)
        if !traceRows.isEmpty {
            appOnlyButton.frame = NSRect(x: confirmCleanButton.frame.minX - 10 - appOnlyW, y: footerY, width: appOnlyW, height: btnHeight)
        }

        // Position Summary & Trace Actions
        let summaryTopY = cursorY
        if traceRows.isEmpty {
            summaryLabel.frame = NSRect(x: pad, y: summaryTopY - summaryAreaHeight, width: finalContentWidth, height: summaryAreaHeight)
            return
        }

        if stackSummaryActions {
            summaryLabel.frame = NSRect(x: pad, y: summaryTopY - summarySingleLineH, width: finalContentWidth, height: summarySingleLineH)
            let actionsY = summaryLabel.frame.minY - 6 - actionBtnH
            deselectAllButton.frame = NSRect(x: finalWidth - pad - deselectW, y: actionsY, width: deselectW, height: actionBtnH)
            selectUserButton.frame = NSRect(x: deselectAllButton.frame.minX - 6 - selectUserW, y: actionsY, width: selectUserW, height: actionBtnH)
        } else {
            let actionY = summaryTopY - summaryAreaHeight + round((summaryAreaHeight - actionBtnH) / 2)
            deselectAllButton.frame = NSRect(x: finalWidth - pad - deselectW, y: actionY, width: deselectW, height: actionBtnH)
            selectUserButton.frame = NSRect(x: deselectAllButton.frame.minX - 6 - selectUserW, y: actionY, width: selectUserW, height: actionBtnH)
            summaryLabel.frame = NSRect(
                x: pad,
                y: summaryTopY - summaryAreaHeight,
                width: max(120, selectUserButton.frame.minX - pad - 8),
                height: summaryAreaHeight
            )
        }

        // Position Scrollable Trace List
        let listBottomY = footerY + btnHeight + listBottomGap
        let listTopY = summaryTopY - summaryAreaHeight - listTopGap
        let listHeight = max(rowHeight, listTopY - listBottomY)
        listContainer.frame = NSRect(x: pad, y: listBottomY, width: finalContentWidth, height: listHeight)
        scrollView.frame = listContainer.bounds

        let docHeight = max(listHeight, CGFloat(traceRows.count) * rowHeight)
        documentView.frame = NSRect(x: 0, y: 0, width: finalContentWidth, height: docHeight)

        for (idx, row) in rowViews.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(idx) * rowHeight, width: finalContentWidth, height: rowHeight)
            row.layoutRow()
        }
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
        applyTextScale()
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

    private func updateSummaryAndButtons(announce: Bool = false) {
        guard window?.contentView != nil else { return }

        let selectedNonAppCount = selectedNonAppIDs.count
        var nonAppSummaryText: String?
        if !nonAppRows.isEmpty {
            let formattedNonAppSize = formatBytes(selectedAccompanyingNonAppByteCount)
            let text = String(
                format: GotooL10n.text(
                    "appUninstall.sheet.nonAppSummaryFormat",
                    defaultValue: "%lld co-selected item(s) · %lld selected (%@)"
                ),
                Int64(nonAppRows.count),
                Int64(selectedNonAppCount),
                formattedNonAppSize
            )
            nonAppSummaryLabel.stringValue = text
            nonAppSummaryText = text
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
            relayout(resizeWindow: false)
            rebuildKeyViewLoop()
            if announce, let nonAppSummaryText {
                announcementService.announce(
                    nonAppSummaryText,
                    priority: .medium,
                    channel: .fileTools,
                    element: window
                )
            }
            return
        }

        let selectedCount = selectedTraceIDs.count
        let formattedSize = formatBytes(selectedTraceByteCount)
        let summaryText = String(
            format: GotooL10n.text(
                "appUninstall.sheet.tracesSummaryFormat",
                defaultValue: "%lld associated traces found · %lld selected (%@)"
            ),
            Int64(traceRows.count),
            Int64(selectedCount),
            formattedSize
        )
        summaryLabel.stringValue = summaryText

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

        deselectAllButton.isEnabled = selectedCount > 0
        relayout(resizeWindow: false)
        rebuildKeyViewLoop()

        if announce {
            let announcement =
                if let nonAppSummaryText {
                    "\(nonAppSummaryText). \(summaryText)"
                } else {
                    summaryText
                }
            announcementService.announce(
                announcement,
                priority: .medium,
                channel: .fileTools,
                element: window
            )
        }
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

    private final class TraceRowView: NSView, TextScaleResponsive {
        let trace: AppTraceItem
        var onToggle: ((String, Bool) -> Void)?

        var isChecked: Bool {
            get { checkbox.isChecked }
            set { checkbox.isChecked = newValue }
        }

        var focusableCheckbox: GotooCheckBox { checkbox }
        var titleFrameForTesting: NSRect { titleLabel.frame }
        var pathFrameForTesting: NSRect { pathLabel.frame }

        private let badgeText: String?
        private let showsDivider: Bool

        private let checkbox: GotooCheckBox
        private let titleLabel = NSTextField.gotooOpticallyCenteredLabel()
        private let pathLabel = NSTextField.gotooOpticallyCenteredLabel()
        private let sizeLabel = NSTextField.gotooOpticallyCenteredLabel(alignment: .right)
        private let badgeView = GotooStatusBadge(frame: .zero)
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
            self.showsDivider = showsDivider
            self.checkbox = GotooCheckBox(title: "", isChecked: isChecked)

            let resolvedBadgeText: String?
            if trace.isSharedWithOtherApps {
                resolvedBadgeText = GotooL10n.text("appUninstall.sheet.badgeShared", defaultValue: "Shared")
            } else if trace.scope == .system {
                resolvedBadgeText = GotooL10n.text("appUninstall.sheet.badgeSystemAdmin", defaultValue: "System · Admin")
            } else {
                resolvedBadgeText = nil
            }
            self.badgeText = resolvedBadgeText

            super.init(frame: frame)
            wantsLayer = true
            toolTip = trace.url.path

            let formattedSize = ByteCountFormatter.string(fromByteCount: max(0, trace.sizeBytes), countStyle: .file)

            checkbox.onToggle = { [weak self] checked in
                guard let self else { return }
                self.onToggle?(self.trace.id, checked)
            }
            var labelParts: [String] = []
            if let resolvedBadgeText {
                labelParts.append(resolvedBadgeText)
            }
            labelParts.append(formattedSize)
            if let appNamePrefix, !appNamePrefix.isEmpty {
                labelParts.append(appNamePrefix)
            }
            labelParts.append(trace.category.localizedTitle)
            labelParts.append(trace.url.lastPathComponent)
            labelParts.append(abbreviatedPath)
            checkbox.setAccessibilityLabel(labelParts.joined(separator: ", "))

            var helpParts: [String] = []
            if trace.isSharedWithOtherApps, !trace.sharedAppNames.isEmpty {
                let sharedList = trace.sharedAppNames.joined(separator: ", ")
                let sharedTooltip = String(
                    format: GotooL10n.text("appUninstall.sheet.badgeSharedTooltip", defaultValue: "Also used by: %@"),
                    sharedList
                )
                badgeView.toolTip = sharedTooltip
                helpParts.append(sharedTooltip)
            } else if trace.scope == .system {
                helpParts.append(
                    GotooL10n.text("appUninstall.sheet.mayRequestAuth", defaultValue: "Admin auth may be requested")
                )
            }
            helpParts.append(abbreviatedPath)
            checkbox.setAccessibilityHelp(helpParts.joined(separator: " · "))
            addSubview(checkbox)

            sizeLabel.stringValue = formattedSize
            sizeLabel.font = DesignTokens.fontSmall(11.5)
            addSubview(sizeLabel)

            let baseTitle = appNamePrefix.map { "\($0) · \(trace.category.localizedTitle)" } ?? trace.category.localizedTitle
            titleLabel.stringValue = baseTitle
            titleLabel.font = DesignTokens.fontBody(12)
            addSubview(titleLabel)

            let theme = AppState.shared.resolvedTheme
            if let resolvedBadgeText {
                let tone = trace.isSharedWithOtherApps ? theme.warning : theme.accent
                badgeView.configure(text: resolvedBadgeText, tint: tone, opaqueSurface: true)
            } else {
                badgeView.configure(text: "", tint: theme.accent, opaqueSurface: true)
            }
            addSubview(badgeView)

            pathLabel.stringValue = abbreviatedPath
            pathLabel.font = DesignTokens.fontSmall(11)
            pathLabel.lineBreakMode = .byTruncatingMiddle
            pathLabel.toolTip = trace.url.path
            addSubview(pathLabel)

            if showsDivider {
                dividerView.wantsLayer = true
                addSubview(dividerView)
            } else {
                dividerView.isHidden = true
            }

            layoutRow()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            layoutRow()
        }

        func layoutRow() {
            let minTarget = DesignTokens.minPointerTarget
            checkbox.frame = NSRect(
                x: 8,
                y: round((bounds.height - minTarget) / 2),
                width: minTarget,
                height: minTarget
            )

            let sizeW = max(DesignTokens.scaledDimension(74), ceil(sizeLabel.intrinsicContentSize.width) + 6)
            sizeLabel.frame = NSRect(x: bounds.width - 12 - sizeW, y: 0, width: sizeW, height: bounds.height)

            let textX = checkbox.frame.maxX + 4
            let maxTextW = max(120, sizeLabel.frame.minX - 8 - textX)

            let titleLineH = max(DesignTokens.scaledDimension(18), ceil(titleLabel.intrinsicContentSize.height))
            let pathLineH = max(DesignTokens.scaledDimension(16), ceil(pathLabel.intrinsicContentSize.height))
            let verticalGap: CGFloat = DesignTokens.activeTextScale <= 1.0 ? 0 : 2
            let totalTextH = titleLineH + verticalGap + pathLineH
            let topY = max(4, floor((bounds.height - totalTextH) / 2))

            if !badgeView.isHidden {
                let badgeSize = badgeView.intrinsicContentSize
                let badgeW = min(max(44, ceil(badgeSize.width)), max(44, floor(maxTextW * 0.45)))
                let badgeH = ceil(badgeSize.height)
                let titleW = min(max(60, maxTextW - badgeW - 6), ceil(titleLabel.intrinsicContentSize.width) + 2)
                titleLabel.frame = NSRect(x: textX, y: topY, width: titleW, height: titleLineH)
                badgeView.frame = NSRect(
                    x: titleLabel.frame.maxX + 6,
                    y: round(topY + (titleLineH - badgeH) / 2),
                    width: badgeW,
                    height: badgeH
                )
            } else {
                let titleW = min(maxTextW, ceil(titleLabel.intrinsicContentSize.width) + 2)
                titleLabel.frame = NSRect(x: textX, y: topY, width: titleW, height: titleLineH)
            }

            pathLabel.frame = NSRect(x: textX, y: titleLabel.frame.maxY + verticalGap, width: maxTextW, height: pathLineH)

            if showsDivider {
                let dividerHeight =
                    AppState.shared.resolvedTheme.isIncreasedContrast
                    ? DesignTokens.strokeRegular
                    : DesignTokens.strokeHairline
                dividerView.frame = NSRect(
                    x: textX,
                    y: bounds.height - dividerHeight,
                    width: max(0, bounds.width - textX - 10),
                    height: dividerHeight
                )
            }
        }

        func applyTextScale() {
            sizeLabel.font = DesignTokens.fontSmall(11.5)
            titleLabel.font = DesignTokens.fontBody(12)
            pathLabel.font = DesignTokens.fontSmall(11)
            badgeView.applyTextScale()
            checkbox.applyTextScale()
            layoutRow()
        }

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
            if let badgeText {
                let tone = trace.isSharedWithOtherApps ? theme.warning : theme.accent
                badgeView.configure(text: badgeText, tint: tone, opaqueSurface: true)
            }
            badgeView.applyTheme()
            checkbox.needsDisplay = true
        }
    }

    private final class NonAppRowView: NSView, TextScaleResponsive {
        let itemID: String
        var onToggle: ((String, Bool) -> Void)?

        var isChecked: Bool {
            get { checkbox.isChecked }
            set { checkbox.isChecked = newValue }
        }

        var focusableCheckbox: GotooCheckBox { checkbox }
        var titleFrameForTesting: NSRect { titleLabel.frame }
        var pathFrameForTesting: NSRect { pathLabel.frame }

        private let badgeText: String
        private let showsDivider: Bool

        private let checkbox: GotooCheckBox
        private let titleLabel = NSTextField.gotooOpticallyCenteredLabel()
        private let pathLabel = NSTextField.gotooOpticallyCenteredLabel()
        private let sizeLabel = NSTextField.gotooOpticallyCenteredLabel(alignment: .right)
        private let badgeView = GotooStatusBadge(frame: .zero)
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
            self.showsDivider = showsDivider
            self.checkbox = GotooCheckBox(title: "", isChecked: isChecked)
            self.badgeText =
                entry.isDirectory
                ? GotooL10n.text("appUninstall.sheet.badgeFolder", defaultValue: "Folder")
                : GotooL10n.text("appUninstall.sheet.badgeFile", defaultValue: "File")

            super.init(frame: frame)
            wantsLayer = true
            toolTip = entry.url.path

            let hasKnownSize = entry.fileSize != nil || entry.sizeOnDisk != nil
            let formattedSize = hasKnownSize ? ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file) : "—"

            checkbox.onToggle = { [weak self] checked in
                guard let self else { return }
                self.onToggle?(self.itemID, checked)
            }
            var labelParts: [String] = [badgeText]
            if hasKnownSize {
                labelParts.append(formattedSize)
            }
            labelParts.append(entry.name)
            labelParts.append(abbreviatedPath)
            checkbox.setAccessibilityLabel(labelParts.joined(separator: ", "))
            checkbox.setAccessibilityHelp(abbreviatedPath)
            addSubview(checkbox)

            sizeLabel.stringValue = formattedSize
            sizeLabel.font = DesignTokens.fontSmall(11.5)
            addSubview(sizeLabel)

            titleLabel.stringValue = entry.name
            titleLabel.font = DesignTokens.fontBody(12)
            addSubview(titleLabel)

            let theme = AppState.shared.resolvedTheme
            badgeView.configure(text: badgeText, tint: theme.inkSecondary, opaqueSurface: true)
            addSubview(badgeView)

            pathLabel.stringValue = abbreviatedPath
            pathLabel.font = DesignTokens.fontSmall(11)
            pathLabel.lineBreakMode = .byTruncatingMiddle
            pathLabel.toolTip = entry.url.path
            addSubview(pathLabel)

            if showsDivider {
                dividerView.wantsLayer = true
                addSubview(dividerView)
            } else {
                dividerView.isHidden = true
            }

            layoutRow()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            layoutRow()
        }

        func layoutRow() {
            let minTarget = DesignTokens.minPointerTarget
            checkbox.frame = NSRect(
                x: 8,
                y: round((bounds.height - minTarget) / 2),
                width: minTarget,
                height: minTarget
            )

            let sizeW = max(DesignTokens.scaledDimension(74), ceil(sizeLabel.intrinsicContentSize.width) + 6)
            sizeLabel.frame = NSRect(x: bounds.width - 12 - sizeW, y: 0, width: sizeW, height: bounds.height)

            let textX = checkbox.frame.maxX + 4
            let maxTextW = max(120, sizeLabel.frame.minX - 8 - textX)

            let titleLineH = max(DesignTokens.scaledDimension(18), ceil(titleLabel.intrinsicContentSize.height))
            let pathLineH = max(DesignTokens.scaledDimension(16), ceil(pathLabel.intrinsicContentSize.height))
            let verticalGap: CGFloat = DesignTokens.activeTextScale <= 1.0 ? 0 : 2
            let totalTextH = titleLineH + verticalGap + pathLineH
            let topY = max(4, floor((bounds.height - totalTextH) / 2))

            let badgeSize = badgeView.intrinsicContentSize
            let badgeW = min(max(36, ceil(badgeSize.width)), max(36, floor(maxTextW * 0.45)))
            let badgeH = ceil(badgeSize.height)
            let titleW = min(max(60, maxTextW - badgeW - 6), ceil(titleLabel.intrinsicContentSize.width) + 2)
            titleLabel.frame = NSRect(x: textX, y: topY, width: titleW, height: titleLineH)
            badgeView.frame = NSRect(
                x: titleLabel.frame.maxX + 6,
                y: round(topY + (titleLineH - badgeH) / 2),
                width: badgeW,
                height: badgeH
            )

            pathLabel.frame = NSRect(x: textX, y: titleLabel.frame.maxY + verticalGap, width: maxTextW, height: pathLineH)

            if showsDivider {
                let dividerHeight =
                    AppState.shared.resolvedTheme.isIncreasedContrast
                    ? DesignTokens.strokeRegular
                    : DesignTokens.strokeHairline
                dividerView.frame = NSRect(
                    x: textX,
                    y: bounds.height - dividerHeight,
                    width: max(0, bounds.width - textX - 10),
                    height: dividerHeight
                )
            }
        }

        func applyTextScale() {
            sizeLabel.font = DesignTokens.fontSmall(11.5)
            titleLabel.font = DesignTokens.fontBody(12)
            pathLabel.font = DesignTokens.fontSmall(11)
            badgeView.applyTextScale()
            checkbox.applyTextScale()
            layoutRow()
        }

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
            badgeView.configure(text: badgeText, tint: theme.inkSecondary, opaqueSurface: true)
            badgeView.applyTheme()
            checkbox.needsDisplay = true
        }
    }
}
