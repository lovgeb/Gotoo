import AppKit
import Foundation

/// Preview and conflict-resolution window for importing remote server bookmarks from
/// FileZilla, Cyberduck, Transmit, ForkLift, and `~/.ssh/config`.
@MainActor
public final class BookmarkImportWindowController: GotooAccessibleWindowController,
    NSWindowDelegate,
    GotooThemeable,
    NSTableViewDataSource,
    NSTableViewDelegate
{
    public var onImportCompleted: ((BookmarkImportPlanResult) -> Void)?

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
    private let tableView = NSTableView(frame: .zero)
    private let selectAllBtn = GotooPillButton(
        title: GotooL10n.text("bookmarkImport.selectAll", defaultValue: "Select All"),
        style: .neutral
    )
    private let selectNoneBtn = GotooPillButton(
        title: GotooL10n.text("bookmarkImport.selectNone", defaultValue: "Deselect All"),
        style: .neutral
    )

    private let skippedLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), alignment: .left)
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

    public private(set) var currentResult: BookmarkImportParseResult?
    public private(set) var selectedCandidateIDs: Set<UUID> = []

    public init() {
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
        registerForThemeUpdates()
        applyTheme()
        refreshImportControls()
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
        targetGroupLabel.textColor = theme.inkSecondary
        duplicateLabel.textColor = theme.inkSecondary
        securityNoteLabel.textColor = theme.inkTertiary
        footerDivider.lineColor = theme.hairline.scalingAlpha(by: theme.isDark ? 1.05 : 0.75)
        targetGroupField.applyTheme()
        duplicatePopUp.applyTheme()
        sourceCard.needsDisplay = true
        tableView.reloadData()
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

        let W = content.bounds.width
        let H = content.bounds.height

        let headerTitle = NSTextField.gotooOpticallyCenteredLabel(
            GotooL10n.text("bookmarkImport.headerTitle", defaultValue: "Import Server Bookmarks"),
            font: DesignTokens.fontTitle(15),
            alignment: .left
        )
        headerTitle.textColor = theme.inkPrimary
        headerTitle.frame = NSRect(x: 20, y: H - 30, width: W - 40, height: 20)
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
        headerSub.frame = NSRect(x: 20, y: H - 48, width: W - 40, height: 15)
        headerSub.autoresizingMask = [.width, .minYMargin]
        headerSubLabel = headerSub
        content.addSubview(headerSub)

        sourceCard.showsShadow = false
        sourceCard.frame = NSRect(x: 16, y: 58, width: W - 32, height: H - 116)
        sourceCard.autoresizingMask = [.width, .height]
        content.addSubview(sourceCard)

        chooseFileBtn.controlSize = .small
        chooseFileBtn.font = DesignTokens.fontSmall(11.5)
        chooseFileBtn.target = self
        chooseFileBtn.action = #selector(chooseFileClicked)
        chooseFileBtn.frame = NSRect(x: 28, y: H - 94, width: 176, height: 26)
        content.addSubview(chooseFileBtn)

        importSSHConfigBtn.controlSize = .small
        importSSHConfigBtn.font = DesignTokens.fontSmall(11.5)
        importSSHConfigBtn.target = self
        importSSHConfigBtn.action = #selector(importSSHConfigClicked)
        importSSHConfigBtn.frame = NSRect(x: 212, y: H - 94, width: 184, height: 26)
        content.addSubview(importSSHConfigBtn)

        selectNoneBtn.controlSize = .mini
        selectNoneBtn.font = DesignTokens.fontMicro(10.5)
        selectNoneBtn.target = self
        selectNoneBtn.action = #selector(selectNoneClicked)
        selectNoneBtn.frame = NSRect(x: W - 110, y: H - 93, width: 82, height: 24)
        content.addSubview(selectNoneBtn)

        selectAllBtn.controlSize = .mini
        selectAllBtn.font = DesignTokens.fontMicro(10.5)
        selectAllBtn.target = self
        selectAllBtn.action = #selector(selectAllClicked)
        selectAllBtn.frame = NSRect(x: W - 196, y: H - 93, width: 80, height: 24)
        content.addSubview(selectAllBtn)

        sourceSummaryLabel.stringValue = GotooL10n.text(
            "bookmarkImport.emptyPrompt",
            defaultValue: "Choose a bookmark file/folder or load hosts from ~/.ssh/config to preview."
        )
        sourceSummaryLabel.lineBreakMode = .byTruncatingTail
        sourceSummaryLabel.frame = NSRect(x: 28, y: H - 118, width: W - 56, height: 18)
        content.addSubview(sourceSummaryLabel)

        setupPreviewTable()
        tableScrollView.documentView = tableView
        tableScrollView.hasVerticalScroller = true
        tableScrollView.drawsBackground = false
        tableScrollView.borderType = .bezelBorder
        tableScrollView.frame = NSRect(x: 28, y: 204, width: W - 56, height: H - 328)
        content.addSubview(tableScrollView)

        skippedLabel.lineBreakMode = .byTruncatingTail
        skippedLabel.frame = NSRect(x: 28, y: 180, width: W - 56, height: 18)
        skippedLabel.isHidden = true
        content.addSubview(skippedLabel)

        targetGroupLabel.frame = NSRect(x: 24, y: 146, width: 86, height: 26)
        content.addSubview(targetGroupLabel)
        targetGroupField.placeholderString = GotooL10n.text(
            "bookmarkImport.targetGroupPlaceholder",
            defaultValue: "Optional, e.g. Imported / Production"
        )
        targetGroupField.frame = NSRect(x: 118, y: 146, width: W - 146, height: 26)
        GotooAccessibilityHelpers.associateLabel(targetGroupLabel, with: targetGroupField)
        content.addSubview(targetGroupField)

        duplicateLabel.frame = NSRect(x: 24, y: 112, width: 86, height: 26)
        content.addSubview(duplicateLabel)
        duplicatePopUp.setCases(BookmarkDuplicatePolicy.allCases, selected: .skip, title: \.localizedTitle)
        duplicatePopUp.frame = NSRect(x: 118, y: 112, width: 204, height: 26)
        GotooAccessibilityHelpers.associateLabel(duplicateLabel, with: duplicatePopUp)
        content.addSubview(duplicatePopUp)

        savePasswordsCheck.frame = NSRect(x: 334, y: 115, width: W - 362, height: 20)
        savePasswordsCheck.isChecked = false
        savePasswordsCheck.isEnabled = false
        content.addSubview(savePasswordsCheck)

        securityNoteLabel.lineBreakMode = .byTruncatingTail
        securityNoteLabel.frame = NSRect(x: 28, y: 84, width: W - 56, height: 16)
        content.addSubview(securityNoteLabel)

        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.frame = NSRect(x: 28, y: 64, width: W - 56, height: 16)
        statusLabel.isHidden = true
        content.addSubview(statusLabel)

        footerDivider.frame = NSRect(x: 0, y: 50, width: W, height: 0.5)
        footerDivider.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(footerDivider)

        cancelBtn.target = self
        cancelBtn.action = #selector(cancelClicked)
        cancelBtn.frame = NSRect(x: W - 196, y: 11, width: 82, height: 28)
        content.addSubview(cancelBtn)

        importBtn.target = self
        importBtn.action = #selector(importClicked)
        importBtn.keyEquivalent = "\r"
        importBtn.frame = NSRect(x: W - 106, y: 11, width: 90, height: 28)
        content.addSubview(importBtn)
    }

    private func setupPreviewTable() {
        tableView.dataSource = self
        tableView.delegate = self
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.rowHeight = 24
        tableView.allowsColumnSelection = false
        tableView.allowsMultipleSelection = false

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
        if targetGroupField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            targetGroupField.stringValue = "SSH Config"
        }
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

    public func loadParseResultForTesting(_ result: BookmarkImportParseResult) {
        applyParseResult(result)
    }

    public func setTargetGroupPrefixForTesting(_ raw: String) {
        targetGroupField.stringValue = raw
    }

    public func setDuplicatePolicyForTesting(_ policy: BookmarkDuplicatePolicy) {
        duplicatePopUp.selectCase(policy, in: BookmarkDuplicatePolicy.allCases)
    }

    public func setSavePasswordsForTesting(_ enabled: Bool) {
        savePasswordsCheck.isChecked = enabled
    }

    @discardableResult
    public func triggerImportForTesting() -> BookmarkImportPlanResult? {
        performImport(closeWindow: false)
    }

    private func applyParseResult(_ result: BookmarkImportParseResult) {
        currentResult = result
        selectedCandidateIDs = Set(result.candidates.map(\.id))
        savePasswordsCheck.isChecked = false
        statusLabel.isHidden = true
        tableView.reloadData()
        refreshImportControls()
    }

    private func refreshImportControls() {
        let candidates = currentResult?.candidates ?? []
        let skipped = currentResult?.skipped ?? []
        let selectedCandidates = candidates.filter { selectedCandidateIDs.contains($0.id) }
        let selectedWithPasswords = selectedCandidates.filter(\.hasPassword).count

        if let result = currentResult {
            sourceSummaryLabel.stringValue = String(
                format: GotooL10n.text(
                    "bookmarkImport.summaryFormat",
                    defaultValue: "%@ · %lld servers found (%lld selected)"
                ),
                result.sourceFormat.localizedTitle,
                Int64(candidates.count),
                Int64(selectedCandidates.count)
            )
        }

        if skipped.isEmpty {
            skippedLabel.isHidden = true
            skippedLabel.toolTip = nil
        } else {
            let previewNames = skipped.prefix(3).map { "\($0.name) (\($0.protocolName))" }.joined(separator: ", ")
            let suffix = skipped.count > 3 ? " …" : ""
            skippedLabel.stringValue = String(
                format: GotooL10n.text(
                    "bookmarkImport.skippedSummary",
                    defaultValue: "Skipped %lld unsupported item(s): %@%@"
                ),
                Int64(skipped.count),
                previewNames,
                suffix
            )
            skippedLabel.toolTip = skipped.map { "\($0.name) [\($0.protocolName)] — \($0.reason)" }.joined(separator: "\n")
            skippedLabel.isHidden = false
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
        statusLabel.stringValue = message
        statusLabel.textColor = isError ? theme.danger : theme.inkSecondary
        statusLabel.isHidden = false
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

    @objc private func cancelClicked() {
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
