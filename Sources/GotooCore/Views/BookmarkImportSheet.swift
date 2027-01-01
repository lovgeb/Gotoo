import AppKit
import Foundation

/// Shared plain-language formatter for server bookmark import outcomes.
public enum BookmarkImportOutcomeFormatter {
    public static func hasChanges(in plan: BookmarkImportPlanResult) -> Bool {
        plan.addedCount > 0 || plan.overwrittenCount > 0
    }

    public static func statusSeverity(for plan: BookmarkImportPlanResult) -> StatusSeverity {
        hasChanges(in: plan) ? .success : .info
    }

    public static func summary(for plan: BookmarkImportPlanResult) -> String {
        guard hasChanges(in: plan) else {
            if plan.skippedDuplicateCount > 0 {
                let duplicateWord = plan.skippedDuplicateCount == 1 ? "duplicate" : "duplicates"
                return "No servers added — \(plan.skippedDuplicateCount) \(duplicateWord) skipped"
            }
            return "No servers imported"
        }

        var parts: [String] = []
        if plan.addedCount > 0 {
            parts.append("\(plan.addedCount) added")
        }
        if plan.overwrittenCount > 0 {
            parts.append("\(plan.overwrittenCount) overwritten")
        }
        if plan.skippedDuplicateCount > 0 {
            let duplicateWord = plan.skippedDuplicateCount == 1 ? "duplicate" : "duplicates"
            parts.append("\(plan.skippedDuplicateCount) \(duplicateWord) skipped")
        }
        return "Server bookmarks imported: \(parts.joined(separator: ", "))"
    }
}

/// Preview and conflict-resolution window for importing remote server bookmarks from
/// FileZilla, Cyberduck, Transmit, ForkLift, and `~/.ssh/config`.
@MainActor
public final class BookmarkImportWindowController: GotooAccessibleWindowController,
    NSWindowDelegate,
    GotooThemeable,
    TextScaleResponsive,
    NSTableViewDataSource,
    NSTableViewDelegate
{
    public var onImportCompleted: ((BookmarkImportPlanResult) -> Void)?
    public var announcementService: AccessibilityAnnouncementService

    private let sourceCard = GotooCardView(frame: .zero)
    private let chooseFileBtn = GotooPillButton(
        title: GotooL10n.text("bookmarkImport.chooseFileBtn", defaultValue: "Choose File or Folder…"),
        symbol: "doc.badge.plus",
        style: .neutral
    )
    private let importSSHConfigBtn = GotooPillButton(
        title: GotooL10n.text("bookmarkImport.importSSHConfigBtn", defaultValue: "Import from ~/.ssh/config"),
        symbol: "terminal",
        style: .neutral
    )
    private let sourceSummaryLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11.5), alignment: .left)

    private let tableScrollView = NSScrollView(frame: .zero)
    private let tableView = GotooAccessibleTableView(frame: .zero)
    private let selectAllBtn = GotooPillButton(
        title: GotooL10n.text("bookmarkImport.selectAll", defaultValue: "Select All"),
        style: .neutral
    )
    private let selectNoneBtn = GotooPillButton(
        title: GotooL10n.text("bookmarkImport.selectNone", defaultValue: "Deselect All"),
        style: .neutral
    )

    private let skippedLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), alignment: .left)
    private let warningLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), alignment: .left)
    private let targetGroupLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("bookmarkImport.targetGroupLabel", defaultValue: "Group Prefix"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let targetGroupField = GotooCapsuleTextField(frame: .zero)

    private let duplicateLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("bookmarkImport.duplicateLabel", defaultValue: "Duplicates"),
        font: DesignTokens.fontSmall(11.5),
        alignment: .right
    )
    private let duplicatePopUp = GotooPopUpButton(frame: .zero)
    private let savePasswordsCheck = GotooCheckBox(
        title: GotooL10n.text("bookmarkImport.savePasswordsCheck", defaultValue: "Save imported passwords to macOS Keychain"),
        isChecked: false
    )
    private let securityNoteLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text(
            "bookmarkImport.securityNote",
            defaultValue: "Insecure TLS is always disabled on import. Passwords are stored in Keychain only, never in JSON."
        ),
        font: DesignTokens.fontMicro(10.5),
        alignment: .left
    )
    private let statusLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), alignment: .left)
    private let footerDivider = HairlineView(frame: .zero)
    private let cancelBtn = GotooPillButton(
        title: GotooL10n.text("bookmarkImport.cancelBtn", defaultValue: "Cancel"),
        style: .neutral
    )
    private let importBtn = GotooPillButton(
        title: GotooL10n.text("bookmarkImport.importBtn", defaultValue: "Import"),
        style: .accent
    )

    private var headerTitleLabel: NSTextField?
    private var headerSubLabel: NSTextField?
    private var isTargetGroupAutoFilled = false

    public private(set) var currentResult: BookmarkImportParseResult?
    public private(set) var selectedCandidateIDs: Set<UUID> = []

    internal var tableViewForTesting: NSTableView { tableView }
    internal var statusLabelForTesting: NSTextField { statusLabel }
    internal var skippedLabelForTesting: NSTextField { skippedLabel }
    internal var warningLabelForTesting: NSTextField { warningLabel }
    internal var targetGroupFieldForTesting: GotooCapsuleTextField { targetGroupField }
    internal var chooseFileBtnForTesting: GotooPillButton { chooseFileBtn }
    internal var cancelBtnForTesting: GotooPillButton { cancelBtn }
    internal var importBtnForTesting: GotooPillButton { importBtn }

    public init(announcementService: AccessibilityAnnouncementService = .shared) {
        self.announcementService = announcementService
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 540),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = GotooL10n.text("bookmarkImport.windowTitle", defaultValue: "Import Server Bookmarks")
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI()
        rebuildKeyViewLoop()
        registerForThemeUpdates()
        applyTheme()
        refreshImportControls(announceSummary: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor
        headerTitleLabel?.textColor = theme.inkPrimary
        headerSubLabel?.textColor = theme.inkTertiary
        sourceSummaryLabel.textColor = theme.inkSecondary
        skippedLabel.textColor = theme.warning
        warningLabel.textColor = theme.warning
        targetGroupLabel.textColor = theme.inkSecondary
        duplicateLabel.textColor = theme.inkSecondary
        securityNoteLabel.textColor = theme.inkTertiary
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        targetGroupField.applyTheme()
        duplicatePopUp.applyTheme()
        sourceCard.needsDisplay = true
        applyTextScale()
        window?.contentView?.subviews.forEach { $0.needsDisplay = true }
    }

    public func applyTextScale() {
        headerTitleLabel?.font = DesignTokens.fontTitle(15)
        headerSubLabel?.font = DesignTokens.fontSmall(11)
        chooseFileBtn.font = DesignTokens.fontSmall(11.5)
        importSSHConfigBtn.font = DesignTokens.fontSmall(11.5)
        selectAllBtn.font = DesignTokens.fontMicro(10.5)
        selectNoneBtn.font = DesignTokens.fontMicro(10.5)
        sourceSummaryLabel.font = DesignTokens.fontSmall(11.5)
        skippedLabel.font = DesignTokens.fontSmall(11)
        warningLabel.font = DesignTokens.fontSmall(11)
        targetGroupLabel.font = DesignTokens.fontSmall(11.5)
        duplicateLabel.font = DesignTokens.fontSmall(11.5)
        securityNoteLabel.font = DesignTokens.fontMicro(10.5)
        statusLabel.font = DesignTokens.fontSmall(11)
        targetGroupField.applyTextScale()
        duplicatePopUp.applyTextScale()
        savePasswordsCheck.applyTextScale()
        tableView.rowHeight = DesignTokens.scaledRowHeight(24)
        if tableView.numberOfRows > 0 {
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<tableView.numberOfRows))
        }
        layoutControls()
        tableView.reloadData()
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
            GotooL10n.text("bookmarkImport.headerTitle", defaultValue: "Import Server Bookmarks"),
            font: DesignTokens.fontTitle(15),
            alignment: .left
        )
        headerTitle.textColor = theme.inkPrimary
        headerTitle.autoresizingMask = [.width, .minYMargin]
        headerTitleLabel = headerTitle
        content.addSubview(headerTitle)

        let headerSub = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text(
                "bookmarkImport.headerSubtitle",
                defaultValue: "Supports FileZilla sitemanager.xml, Cyberduck .duck, Transmit, ForkLift exports, and ~/.ssh/config"
            ),
            font: DesignTokens.fontSmall(11),
            alignment: .left
        )
        headerSub.textColor = theme.inkTertiary
        headerSub.autoresizingMask = [.width, .minYMargin]
        headerSubLabel = headerSub
        content.addSubview(headerSub)

        sourceCard.showsShadow = false
        sourceCard.autoresizingMask = [.width, .height]
        content.addSubview(sourceCard)

        chooseFileBtn.controlSize = .small
        chooseFileBtn.font = DesignTokens.fontSmall(11.5)
        chooseFileBtn.target = self
        chooseFileBtn.action = #selector(chooseFileClicked)
        content.addSubview(chooseFileBtn)

        importSSHConfigBtn.controlSize = .small
        importSSHConfigBtn.font = DesignTokens.fontSmall(11.5)
        importSSHConfigBtn.target = self
        importSSHConfigBtn.action = #selector(importSSHConfigClicked)
        content.addSubview(importSSHConfigBtn)

        selectNoneBtn.controlSize = .mini
        selectNoneBtn.font = DesignTokens.fontMicro(10.5)
        selectNoneBtn.target = self
        selectNoneBtn.action = #selector(selectNoneClicked)
        content.addSubview(selectNoneBtn)

        selectAllBtn.controlSize = .mini
        selectAllBtn.font = DesignTokens.fontMicro(10.5)
        selectAllBtn.target = self
        selectAllBtn.action = #selector(selectAllClicked)
        content.addSubview(selectAllBtn)

        sourceSummaryLabel.stringValue = GotooL10n.text(
            "bookmarkImport.emptyPrompt",
            defaultValue: "Choose a bookmark file/folder or load hosts from ~/.ssh/config to preview."
        )
        sourceSummaryLabel.lineBreakMode = .byTruncatingTail
        content.addSubview(sourceSummaryLabel)

        setupPreviewTable()
        tableScrollView.documentView = tableView
        tableScrollView.hasVerticalScroller = true
        tableScrollView.drawsBackground = false
        tableScrollView.borderType = .bezelBorder
        content.addSubview(tableScrollView)

        skippedLabel.lineBreakMode = .byTruncatingTail
        skippedLabel.isHidden = true
        content.addSubview(skippedLabel)

        warningLabel.lineBreakMode = .byTruncatingTail
        warningLabel.isHidden = true
        content.addSubview(warningLabel)

        content.addSubview(targetGroupLabel)
        targetGroupField.placeholderString = GotooL10n.text(
            "bookmarkImport.targetGroupPlaceholder",
            defaultValue: "Optional, e.g. Imported / Production"
        )
        targetGroupField.onTextChanged = { [weak self] _ in
            self?.isTargetGroupAutoFilled = false
        }
        GotooAccessibilityHelpers.associateLabel(targetGroupLabel, with: targetGroupField)
        content.addSubview(targetGroupField)

        content.addSubview(duplicateLabel)
        duplicatePopUp.setCases(BookmarkDuplicatePolicy.allCases, selected: .skip, title: \.localizedTitle)
        GotooAccessibilityHelpers.associateLabel(duplicateLabel, with: duplicatePopUp)
        content.addSubview(duplicatePopUp)

        savePasswordsCheck.isChecked = false
        savePasswordsCheck.isEnabled = false
        content.addSubview(savePasswordsCheck)

        securityNoteLabel.lineBreakMode = .byTruncatingTail
        content.addSubview(securityNoteLabel)

        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.isHidden = true
        content.addSubview(statusLabel)

        footerDivider.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(footerDivider)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancelClicked)
        cancelBtn.keyEquivalent = "\u{1b}"
        content.addSubview(cancelBtn)

        importBtn.target = self
        importBtn.action = #selector(importClicked)
        importBtn.keyEquivalent = "\r"
        content.addSubview(importBtn)

        layoutControls()
    }

    private func layoutControls() {
        guard let win = window, let content = win.contentView else { return }

        let headerTitleH = DesignTokens.scaledDimension(20)
        let headerSubH = DesignTokens.scaledDimension(15)
        let actionBtnH = DesignTokens.scaledDimension(26)
        let miniBtnH = DesignTokens.scaledDimension(24)
        let summaryH = DesignTokens.scaledDimension(18)
        let skippedH = DesignTokens.scaledDimension(18)
        let warningH = DesignTokens.scaledDimension(18)
        let fieldH = DesignTokens.scaledDimension(26)
        let checkH = DesignTokens.scaledDimension(20)
        let noteH = DesignTokens.scaledDimension(16)
        let statusH = DesignTokens.scaledDimension(16)
        let footerBtnH = DesignTokens.scaledDimension(28)
        let footerH = footerBtnH + 22

        let showSkipped = !skippedLabel.isHidden
        let showWarning = !warningLabel.isHidden
        let skippedBlockH: CGFloat = showSkipped ? (skippedH + 6) : 0
        let warningBlockH: CGFloat = showWarning ? (warningH + 6) : 0
        let noticeBlockH = max(skippedH + 6, skippedBlockH + warningBlockH)

        let topChrome = 10 + headerTitleH + 3 + headerSubH + 20 + actionBtnH + 6 + summaryH + 6
        let bottomChrome = footerH + 14 + statusH + 4 + noteH + 12 + fieldH + 8 + fieldH + 8 + noticeBlockH
        let targetH = max(540, topChrome + bottomChrome + 120)
        let width = max(640, content.bounds.width)
        if abs(content.bounds.height - targetH) > 0.5 {
            win.setContentSize(NSSize(width: width, height: targetH))
        }

        let W = content.bounds.width
        let H = content.bounds.height

        let headerTitleY = H - 10 - headerTitleH
        headerTitleLabel?.frame = NSRect(x: 20, y: headerTitleY, width: W - 40, height: headerTitleH)

        let headerSubY = headerTitleY - 3 - headerSubH
        headerSubLabel?.frame = NSRect(x: 20, y: headerSubY, width: W - 40, height: headerSubH)

        let cardBottomY = footerH + 8
        let cardTopY = headerSubY - 10
        sourceCard.frame = NSRect(x: 16, y: cardBottomY, width: W - 32, height: max(160, cardTopY - cardBottomY))

        let actionRowY = cardTopY - 10 - actionBtnH
        chooseFileBtn.frame = NSRect(x: 28, y: actionRowY, width: 176, height: actionBtnH)
        importSSHConfigBtn.frame = NSRect(x: 212, y: actionRowY, width: 184, height: actionBtnH)

        let miniRowY = actionRowY + floor((actionBtnH - miniBtnH) * 0.5)
        selectNoneBtn.frame = NSRect(x: W - 110, y: miniRowY, width: 82, height: miniBtnH)
        selectAllBtn.frame = NSRect(x: W - 196, y: miniRowY, width: 80, height: miniBtnH)

        let summaryY = actionRowY - 6 - summaryH
        sourceSummaryLabel.frame = NSRect(x: 28, y: summaryY, width: W - 56, height: summaryH)

        let footerBtnY = floor((footerH - footerBtnH) * 0.5)
        cancelBtn.frame = NSRect(x: W - 196, y: footerBtnY, width: 82, height: footerBtnH)
        importBtn.frame = NSRect(x: W - 106, y: footerBtnY, width: 90, height: footerBtnH)
        footerDivider.frame = NSRect(x: 0, y: footerH, width: W, height: DesignTokens.strokeHairline)

        let statusY = footerH + 14
        statusLabel.frame = NSRect(x: 28, y: statusY, width: W - 56, height: statusH)

        let noteY = statusY + statusH + 4
        securityNoteLabel.frame = NSRect(x: 28, y: noteY, width: W - 56, height: noteH)

        let dupRowY = noteY + noteH + 12
        duplicateLabel.frame = NSRect(x: 24, y: dupRowY, width: 86, height: fieldH)
        duplicatePopUp.frame = NSRect(x: 118, y: dupRowY, width: 204, height: fieldH)
        let checkY = dupRowY + floor((fieldH - checkH) * 0.5)
        savePasswordsCheck.frame = NSRect(x: 334, y: checkY, width: W - 362, height: checkH)

        let groupRowY = dupRowY + fieldH + 8
        targetGroupLabel.frame = NSRect(x: 24, y: groupRowY, width: 86, height: fieldH)
        targetGroupField.frame = NSRect(x: 118, y: groupRowY, width: W - 146, height: fieldH)

        var noticeY = groupRowY + fieldH + 8
        if showWarning {
            warningLabel.frame = NSRect(x: 28, y: noticeY, width: W - 56, height: warningH)
            noticeY += warningH + 6
        } else {
            warningLabel.frame = NSRect(x: 28, y: noticeY, width: W - 56, height: warningH)
        }

        if showSkipped {
            skippedLabel.frame = NSRect(x: 28, y: noticeY, width: W - 56, height: skippedH)
            noticeY += skippedH + 6
        } else {
            skippedLabel.frame = NSRect(x: 28, y: noticeY, width: W - 56, height: skippedH)
        }

        let tableY = max(groupRowY + fieldH + 8 + skippedH + 6, noticeY)
        let tableH = max(100, summaryY - 6 - tableY)
        tableScrollView.frame = NSRect(x: 28, y: tableY, width: W - 56, height: tableH)
    }

    private func setupPreviewTable() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.rowHeight = DesignTokens.scaledRowHeight(24)
        tableView.allowsColumnSelection = false
        tableView.allowsMultipleSelection = false
        GotooAccessibilityHelpers.labelTable(
            tableView,
            label: GotooL10n.text(
                "bookmarkImport.table.accessibilityLabel",
                defaultValue: "Imported Server Bookmarks"
            ),
            help: GotooL10n.text(
                "bookmarkImport.table.accessibilityHelp",
                defaultValue: "Select the server bookmarks to import"
            )
        )

        let selectColLabel = GotooL10n.text("bookmarkImport.col.select", defaultValue: "Select")
        let columns: [(id: String, title: String, width: CGFloat)] = [
            ("select", "", 28),
            ("name", GotooL10n.text("bookmarkImport.col.name", defaultValue: "Name"), 132),
            ("protocol", GotooL10n.text("bookmarkImport.col.protocol", defaultValue: "Protocol"), 66),
            ("host", GotooL10n.text("bookmarkImport.col.host", defaultValue: "Host"), 166),
            ("group", GotooL10n.text("bookmarkImport.col.group", defaultValue: "Group"), 118),
            ("password", GotooL10n.text("bookmarkImport.col.password", defaultValue: "Auth"), 64),
        ]
        for colSpec in columns {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(colSpec.id))
            col.title = colSpec.title
            if colSpec.id == "select" {
                col.headerCell.setAccessibilityLabel(selectColLabel)
                col.headerToolTip = selectColLabel
            }
            col.width = colSpec.width
            col.minWidth = min(colSpec.width, 28)
            tableView.addTableColumn(col)
        }
    }

    // MARK: - Actions

    @objc private func chooseFileClicked() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = GotooL10n.text(
            "bookmarkImport.openPanelMessage",
            defaultValue: "Select a FileZilla sitemanager.xml, Cyberduck .duck file or folder, Transmit export, or ForkLift export."
        )
        let hostWindow = window
        Task { @MainActor [weak self] in
            let url = await WindowSheetCoordinator.presentSingleOpenPanel(panel, in: hostWindow)
            guard let self, let url else { return }
            self.loadFromURL(url)
        }
    }

    @objc private func importSSHConfigClicked() {
        let parsed = ServerBookmarkImporter.loadUserSSHConfigCandidates()
        applyParseResult(parsed)
        if parsed.candidates.isEmpty {
            showStatus(
                GotooL10n.text("bookmarkImport.sshConfigEmpty", defaultValue: "No host entries found in ~/.ssh/config."),
                isError: false
            )
        }
    }

    public func loadFromURL(_ url: URL) {
        do {
            let parsed = try ServerBookmarkImporter.importFromURL(url)
            applyParseResult(parsed)
        } catch {
            showStatus(error.localizedDescription, isError: true)
        }
    }

    internal func applyParseResultForTesting(_ result: BookmarkImportParseResult) {
        applyParseResult(result)
    }

    internal func simulateTargetGroupUserEditForTesting(_ value: String) {
        targetGroupField.stringValue = value
        targetGroupField.onTextChanged?(value)
    }

    private func applyParseResult(_ result: BookmarkImportParseResult) {
        if result.sourceFormat == .sshConfig {
            if targetGroupField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                targetGroupField.stringValue = "SSH Config"
                isTargetGroupAutoFilled = true
            }
        } else if isTargetGroupAutoFilled {
            targetGroupField.stringValue = ""
            isTargetGroupAutoFilled = false
        }
        currentResult = result
        selectedCandidateIDs = Set(result.candidates.map(\.id))
        savePasswordsCheck.isChecked = false
        statusLabel.isHidden = true
        tableView.reloadData()
        refreshImportControls(announceSummary: true)
    }

    private func refreshImportControls(announceSummary: Bool = false) {
        let candidates = currentResult?.candidates ?? []
        let skipped = currentResult?.skipped ?? []
        let warnings = currentResult?.warnings ?? []
        let selectedCandidates = candidates.filter { selectedCandidateIDs.contains($0.id) }
        let selectedWithPasswords = selectedCandidates.filter(\.hasPassword).count

        let wasSkippedHidden = skippedLabel.isHidden
        let wasWarningHidden = warningLabel.isHidden

        var summaryMessage: String?
        if let result = currentResult {
            let formattedSummary = String(
                format: GotooL10n.text(
                    "bookmarkImport.summaryFormat",
                    defaultValue: "%@ · %lld servers found (%lld selected)"
                ),
                result.sourceFormat.localizedTitle,
                Int64(candidates.count),
                Int64(selectedCandidates.count)
            )
            sourceSummaryLabel.stringValue = formattedSummary
            summaryMessage = formattedSummary
        }

        var skippedMessage: String?
        if skipped.isEmpty {
            skippedLabel.isHidden = true
            skippedLabel.stringValue = ""
            skippedLabel.toolTip = nil
        } else {
            let previewNames = skipped.prefix(3).map { "\($0.name) (\($0.protocolName))" }.joined(separator: ", ")
            let suffix = skipped.count > 3 ? " …" : ""
            let formattedSkipped = String(
                format: GotooL10n.text(
                    "bookmarkImport.skippedSummary",
                    defaultValue: "Skipped %lld unsupported item(s): %@%@"
                ),
                Int64(skipped.count),
                previewNames,
                suffix
            )
            skippedLabel.stringValue = formattedSkipped
            skippedLabel.toolTip = skipped.map { "\($0.name) [\($0.protocolName)] — \($0.reason)" }.joined(separator: "\n")
            skippedLabel.isHidden = false
            skippedMessage = formattedSkipped
        }

        var warningAnnouncement: String?
        if warnings.isEmpty {
            warningLabel.isHidden = true
            warningLabel.stringValue = ""
            warningLabel.toolTip = nil
        } else {
            let formattedWarning: String
            if warnings.count == 1 {
                formattedWarning = "Warning: \(warnings[0])"
                warningAnnouncement = formattedWarning
            } else {
                formattedWarning = "Warnings (\(warnings.count)): \(warnings[0]) (+\(warnings.count - 1) more)"
                warningAnnouncement = "Warnings (\(warnings.count)): \(warnings.joined(separator: "; "))"
            }
            warningLabel.stringValue = formattedWarning
            warningLabel.toolTip = warnings.joined(separator: "\n")
            warningLabel.isHidden = false
        }

        if wasSkippedHidden != skippedLabel.isHidden || wasWarningHidden != warningLabel.isHidden {
            layoutControls()
        }

        if announceSummary, let summaryMessage {
            let combinedAnnouncement = [summaryMessage, skippedMessage, warningAnnouncement]
                .compactMap { $0 }
                .joined(separator: ". ")
            announcementService.announce(
                combinedAnnouncement,
                priority: .medium,
                channel: .bookmarkImport,
                element: window ?? sourceSummaryLabel
            )
        }

        savePasswordsCheck.isEnabled = selectedWithPasswords > 0
        if selectedWithPasswords == 0 {
            savePasswordsCheck.isChecked = false
        }

        selectAllBtn.isEnabled = !candidates.isEmpty && selectedCandidateIDs.count < candidates.count
        selectNoneBtn.isEnabled = !selectedCandidateIDs.isEmpty
        importBtn.isEnabled = !selectedCandidates.isEmpty
        if selectedCandidates.isEmpty {
            importBtn.title = GotooL10n.text("bookmarkImport.importBtn", defaultValue: "Import")
        } else {
            importBtn.title = String(
                format: GotooL10n.text("bookmarkImport.importCountBtn", defaultValue: "Import (%lld)"),
                Int64(selectedCandidates.count)
            )
        }
    }

    private func showStatus(_ message: String, isError: Bool) {
        let theme = AppState.shared.resolvedTheme
        statusLabel.textColor = isError ? theme.danger : theme.inkSecondary
        statusLabel.isHidden = false
        statusLabel.setAccessibleStatus(
            message,
            priority: isError ? .high : .medium,
            channel: .bookmarkImport,
            service: announcementService,
            element: window ?? statusLabel
        )
    }

    @objc private func selectAllClicked() {
        guard let result = currentResult else { return }
        selectedCandidateIDs = Set(result.candidates.map(\.id))
        tableView.reloadData()
        refreshImportControls()
    }

    @objc private func selectNoneClicked() {
        selectedCandidateIDs.removeAll()
        tableView.reloadData()
        refreshImportControls()
    }

    public override func cancelOperation(_ sender: Any?) {
        cancelClicked()
    }

    public func windowWillClose(_ notification: Notification) {
        announcementService.cancelPending(for: .bookmarkImport)
    }

    @objc private func cancelClicked() {
        announcementService.cancelPending(for: .bookmarkImport)
        window?.close()
    }

    @objc private func importClicked() {
        _ = performImport(closeWindow: true)
    }

    @discardableResult
    private func performImport(closeWindow: Bool) -> BookmarkImportPlanResult? {
        guard let result = currentResult else { return nil }
        let selected = result.candidates.filter { selectedCandidateIDs.contains($0.id) }
        guard !selected.isEmpty else { return nil }

        let policy = duplicatePopUp.selectedCase(from: BookmarkDuplicatePolicy.allCases) ?? .skip
        let targetPrefix = ServerConnectionConfig.parseGroupPath(targetGroupField.stringValue)
        let shouldSavePasswords = savePasswordsCheck.isEnabled && savePasswordsCheck.isChecked

        let plan = AppState.shared.importServers(
            selected,
            duplicatePolicy: policy,
            savePasswords: shouldSavePasswords,
            targetGroupPrefix: targetPrefix
        )
        onImportCompleted?(plan)
        if closeWindow {
            window?.close()
        }
        return plan
    }

    @objc private func rowCheckToggled(_ sender: NSButton) {
        let row = sender.tag
        guard let candidate = currentResult?.candidates[safe: row] else { return }
        if sender.state == .on {
            selectedCandidateIDs.insert(candidate.id)
        } else {
            selectedCandidateIDs.remove(candidate.id)
        }
        refreshImportControls()
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        currentResult?.candidates.count ?? 0
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = Reuse.row(tableView, GotooAccessibleTableRowView.self)
        rowView.drawsSelectionBackground = true
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let candidate = currentResult?.candidates[safe: row],
            let colID = tableColumn?.identifier.rawValue
        else {
            return nil
        }

        if colID == "select" {
            let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(rowCheckToggled(_:)))
            check.tag = row
            check.state = selectedCandidateIDs.contains(candidate.id) ? .on : .off
            let portSuffix = candidate.config.port != candidate.config.kind.defaultPort ? ":\(candidate.config.port)" : ""
            let hostDisplay = "\(candidate.config.host)\(portSuffix)"
            let checkLabel = String(
                format: GotooL10n.text(
                    "bookmarkImport.rowCheckbox.accessibilityLabel",
                    defaultValue: "Select %@ (%@)"
                ),
                candidate.config.name,
                hostDisplay
            )
            check.setAccessibilityLabel(checkLabel)
            return check
        }

        let theme = AppState.shared.resolvedTheme
        let text: String
        switch colID {
        case "name":
            text = candidate.config.name
        case "protocol":
            text = candidate.config.kind.rawValue
        case "host":
            let portSuffix = candidate.config.port != candidate.config.kind.defaultPort ? ":\(candidate.config.port)" : ""
            text = "\(candidate.config.host)\(portSuffix)"
        case "group":
            text = candidate.config.groupPathDisplayString.isEmpty ? "—" : candidate.config.groupPathDisplayString
        case "password":
            text =
                candidate.hasPassword
                ? GotooL10n.text("bookmarkImport.auth.password", defaultValue: "Password")
                : (candidate.config.sshIdentityFile != nil
                    ? GotooL10n.text("bookmarkImport.auth.key", defaultValue: "SSH Key")
                    : "—")
        default:
            text = ""
        }

        let label = NSTextField.gotooOpticallyCenteredLabel(text, font: DesignTokens.fontSmall(11.5), alignment: .left)
        label.textColor = (colID == "name") ? theme.inkPrimary : theme.inkSecondary
        label.lineBreakMode = .byTruncatingTail
        return label
    }
}
