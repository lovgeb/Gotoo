import AppKit

/// Centered floating Go to Folder panel (`Cmd+Shift+G`) with asynchronous fuzzy directory completion,
/// hidden dotfile support, quick-jump history/bookmarks/volumes/servers, and inline path validation.
@MainActor
public final class GoToFolderPanel: AccessibleFloatingPanel, NSTextFieldDelegate, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    public var onNavigate: ((URL) -> Void)?
    public var onOpenInNewTab: ((URL) -> Void)?
    public var onConnectServer: ((UUID) -> Void)?
    public var onConnectRemoteURI: ((ParsedRemoteURI) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared
    public var completionDebounceInterval: TimeInterval = 0.05
    public var homeDirectoryProvider: () -> URL = { FileManager.default.homeDirectoryForCurrentUser }
    public var volumesProvider: (() async -> [VolumeInfo])?

    public static let announcementDebounce: TimeInterval = 0.20

    private var candidates: [PathCompletionEngine.Candidate] = []
    private var lastDirectoryResult: PathCompletionEngine.DirectoryCompletionResult?
    private var completionTask: Task<Void, Never>?
    private var validationTask: Task<Void, Never>?
    private var createFolderTask: Task<Void, Never>?
    private var volumesRefreshTask: Task<Void, Never>?
    private var completionGeneration: UInt64 = 0
    private var validationGeneration: UInt64 = 0
    private var activeMissingDiagnosis: PathCompletionEngine.MissingSegmentDiagnosis?
    private var activeMissingOpenInNewTab: Bool = false
    private var isEnumerating: Bool = false
    private var isPanelOpen: Bool = false
    private var activeDirectory: URL?
    private var userSelectedCandidate: Bool = false
    private var cachedVolumes: [VolumeInfo] = []

    private let container = FloatingSurfaceView(frame: .zero)
    let pathContainer = BackgroundView(frame: .zero)
    private let pathIcon = GotooCenteredSymbolView(
        symbol: "folder.fill",
        pointSize: 13.5,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("goToFolder.accessibility.panelTitle", defaultValue: "Go to Folder", comment: "Go to Folder accessibility label")
    )
    let pathField = GotooFocusAwareTextField(frame: .zero)
    private let loadingSpinner = NSProgressIndicator(frame: .zero)
    private var isInputFocused = false
    private let divider = HairlineView(frame: .zero)
    private let statusBanner = BackgroundView(frame: .zero)
    private let statusIcon = GotooCenteredSymbolView(
        symbol: "exclamationmark.triangle.fill",
        pointSize: 12,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("goToFolder.accessibility.statusHint", defaultValue: "Path status", comment: "Path status icon accessibility label")
    )
    private let statusLabel = NSTextField.gotooOpticallyCenteredLabel("", font: DesignTokens.fontSmall(11), lineBreakMode: .byTruncatingMiddle)
    private let statusSuggestionButton = GotooPillButton(
        title: "",
        symbol: "arrow.turn.down.right",
        style: .accent
    )
    private let statusCreateButton = GotooPillButton(
        title: GotooL10n.text(
            "pathRecovery.action.createFolder",
            defaultValue: "Create This Folder"
        ),
        symbol: "folder.badge.plus",
        style: .neutral
    )
    private let scrollView = GotooScrollView(frame: .zero)
    private let bottomFade = BottomFadeScrimView(frame: .zero)
    private let table = NSTableView(frame: .zero)
    private let emptyLabel = NSTextField(
        labelWithString: GotooL10n.text("goToFolder.empty.noMatches", defaultValue: "No matching folders", comment: "Empty state in Go to Folder panel")
    )
    private let footerDivider = HairlineView(frame: .zero)
    private let footerHintLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMicro(10.5),
        alignment: .center
    )

    public init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 400),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        setup()
    }

    deinit {
        completionTask?.cancel()
        completionTask = nil
        validationTask?.cancel()
        validationTask = nil
        createFolderTask?.cancel()
        createFolderTask = nil
        volumesRefreshTask?.cancel()
        volumesRefreshTask = nil
        NotificationCenter.default.removeObserver(self)
    }

    private func setup() {
        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = true
        delegate = self
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        setAccessibilityLabel(
            GotooL10n.text("goToFolder.accessibility.panelTitle", defaultValue: "Go to Folder", comment: "Go to Folder panel accessibility title")
        )
        onCancelOperation = { [weak self] in
            self?.dismiss()
        }

        container.cornerRadius = DesignTokens.radiusCard
        container.isInteractiveGlass = true
        container.autoresizingMask = [.width, .height]

        pathField.font = DesignTokens.fontBody(15)
        pathField.placeholderString = GotooL10n.text(
            "goToFolder.input.placeholder",
            defaultValue: "Type a path (~/, /...) or filter recent folders…",
            comment: "Placeholder for Go to Folder text field"
        )
        pathField.setAccessibilityLabel(
            GotooL10n.text("goToFolder.accessibility.pathField", defaultValue: "Folder path", comment: "Accessibility label for Go to Folder input field")
        )
        pathField.delegate = self
        pathField.onFocusChanged = { [weak self] focused in
            guard let self else { return }
            self.isInputFocused = focused
            self.updatePathContainerAppearance()
        }

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("gotoo-folder-candidate"))
        col.width = 540
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.style = .plain
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        DesignTokens.configureScaledRowHeight(36, for: table)
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        GotooAccessibilityHelpers.labelTable(
            table,
            label: GotooL10n.text(
                "goToFolder.accessibility.candidateList",
                defaultValue: "Folder suggestions",
                comment: "Accessibility label for Go to Folder candidate list"
            )
        )

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 12, right: 0)

        bottomFade.isHidden = true
        bottomFade.attach(to: scrollView) { [weak self] in
            guard let self, !self.container.isUsingLiquidGlass, !self.candidates.isEmpty, self.table.numberOfRows > 0 else {
                return nil
            }
            return self.table.rect(ofRow: self.table.numberOfRows - 1).maxY + 12
        }

        emptyLabel.font = DesignTokens.fontBody(13)
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        footerHintLabel.font = DesignTokens.fontMicro(10.5)
        footerHintLabel.alignment = .center
        footerHintLabel.stringValue = GotooL10n.text(
            "goToFolder.footer.hint",
            defaultValue: "↑↓ Select  ·  Tab Complete  ·  ↵ Open  ·  ⌘↵ New Tab  ·  Esc Close",
            comment: "Keyboard shortcuts hint bar in Go to Folder panel"
        )

        pathContainer.cornerRadius = DesignTokens.radiusControl
        loadingSpinner.style = .spinning
        loadingSpinner.controlSize = .small
        loadingSpinner.isDisplayedWhenStopped = false
        loadingSpinner.isHidden = true
        pathContainer.addSubview(pathIcon)
        pathContainer.addSubview(pathField)
        pathContainer.addSubview(loadingSpinner)

        statusBanner.cornerRadius = DesignTokens.radiusControl
        statusBanner.borderWidth = DesignTokens.strokeHairline
        statusBanner.isHidden = true
        statusSuggestionButton.font = DesignTokens.fontSmall(11)
        statusSuggestionButton.horizontalPadding = 8
        statusSuggestionButton.verticalPadding = 2
        statusSuggestionButton.symbolPointSize = 10.5
        statusSuggestionButton.target = self
        statusSuggestionButton.action = #selector(handleStatusSuggestionClicked)
        statusSuggestionButton.isHidden = true
        statusCreateButton.font = DesignTokens.fontSmall(11)
        statusCreateButton.horizontalPadding = 8
        statusCreateButton.verticalPadding = 2
        statusCreateButton.symbolPointSize = 10.5
        statusCreateButton.target = self
        statusCreateButton.action = #selector(handleStatusCreateFolderClicked)
        statusCreateButton.isHidden = true
        statusBanner.addSubview(statusIcon)
        statusBanner.addSubview(statusLabel)
        statusBanner.addSubview(statusSuggestionButton)
        statusBanner.addSubview(statusCreateButton)

        for view: NSView in [pathContainer, divider, statusBanner, scrollView, bottomFade, emptyLabel, footerDivider, footerHintLabel] {
            container.innerContentView.addSubview(view)
        }
        contentView = container
        registerForThemeUpdates()
        layoutSubtree()
        applyTheme()
    }

    private func layoutSubtree() {
        container.frame = contentView?.bounds ?? NSRect(x: 0, y: 0, width: 540, height: 400)
        container.layoutSubtreeIfNeeded()
        let host = container.innerContentView
        let w = host.bounds.width > 0 ? host.bounds.width : 540
        let h = host.bounds.height > 0 ? host.bounds.height : 400
        let fieldH = DesignTokens.scaledDimension(26)
        let containerH = fieldH + 6
        let containerY = h - 10 - containerH
        pathContainer.frame = NSRect(x: 10, y: containerY, width: max(120, w - 20), height: containerH)
        let cw = pathContainer.frame.width
        let spinnerReserved: CGFloat = isEnumerating ? 24 : 0
        pathIcon.frame = NSRect(x: 8, y: 3, width: 16, height: fieldH)
        pathField.frame = NSRect(x: 30, y: 3, width: max(80, cw - 38 - spinnerReserved), height: fieldH)
        loadingSpinner.frame = NSRect(x: cw - 24, y: floor((containerH - 16) / 2), width: 16, height: 16)

        let dividerY = containerY - 8
        divider.frame = NSRect(x: 0, y: dividerY, width: w, height: DesignTokens.strokeHairline)

        let footerH = DesignTokens.scaledDimension(29)
        let footerDividerY = footerH - 1
        let scrollBottom = footerH + 1

        let listTop: CGFloat
        if !statusBanner.isHidden {
            let hasActions = !statusSuggestionButton.isHidden || !statusCreateButton.isHidden
            let bannerH = DesignTokens.scaledDimension(hasActions ? 58 : 28)
            let bannerY = dividerY - 6 - bannerH
            statusBanner.frame = NSRect(x: 10, y: bannerY, width: max(120, w - 20), height: bannerH)
            let bw = statusBanner.bounds.width
            let bh = statusBanner.bounds.height
            if hasActions {
                let topRowH = DesignTokens.scaledDimension(24)
                let topRowY = bh - topRowH - 4
                statusIcon.frame = NSRect(x: 8, y: topRowY, width: 16, height: topRowH)
                statusLabel.frame = NSRect(x: 28, y: topRowY, width: max(40, bw - 36), height: topRowH)

                let btnH = DesignTokens.scaledDimension(24)
                let btnY: CGFloat = 6
                let maxRowW = max(80, bw - 36)
                var nextX: CGFloat = 28
                if !statusSuggestionButton.isHidden {
                    let createReserve: CGFloat =
                        statusCreateButton.isHidden ? 0 : min(160, ceil(statusCreateButton.intrinsicContentSize.width)) + 8
                    let maxSuggestW = max(80, maxRowW - createReserve)
                    let suggestW = min(maxSuggestW, max(96, ceil(statusSuggestionButton.intrinsicContentSize.width)))
                    statusSuggestionButton.frame = NSRect(x: nextX, y: btnY, width: suggestW, height: btnH)
                    nextX += suggestW + 8
                } else {
                    statusSuggestionButton.frame = .zero
                }
                if !statusCreateButton.isHidden {
                    let remainingW = max(80, bw - 8 - nextX)
                    let createW = min(remainingW, max(110, ceil(statusCreateButton.intrinsicContentSize.width)))
                    statusCreateButton.frame = NSRect(x: nextX, y: btnY, width: createW, height: btnH)
                } else {
                    statusCreateButton.frame = .zero
                }
            } else {
                statusIcon.frame = NSRect(x: 8, y: 0, width: 16, height: bh)
                statusLabel.frame = NSRect(x: 28, y: 0, width: max(40, bw - 36), height: bh)
                statusSuggestionButton.frame = .zero
                statusCreateButton.frame = .zero
            }
            listTop = bannerY - 4
        } else {
            statusBanner.frame = .zero
            statusSuggestionButton.frame = .zero
            statusCreateButton.frame = .zero
            listTop = dividerY
        }

        let scrollH = max(40, listTop - scrollBottom)
        scrollView.frame = NSRect(x: 0, y: scrollBottom, width: w, height: scrollH)
        bottomFade.frame = NSRect(x: 1, y: scrollBottom, width: max(0, w - 2), height: 18)
        let contentW = scrollView.contentSize.width > 0 ? scrollView.contentSize.width : w
        table.tableColumns.first?.width = contentW
        table.frame = NSRect(x: 0, y: 0, width: contentW, height: max(table.frame.height, scrollView.contentSize.height))
        let emptyH = DesignTokens.scaledDimension(20)
        emptyLabel.frame = NSRect(x: 20, y: scrollBottom + max(0, scrollH - emptyH) / 2, width: w - 40, height: emptyH)
        footerDivider.frame = NSRect(x: 0, y: footerDividerY, width: w, height: DesignTokens.strokeHairline)
        footerHintLabel.frame = NSRect(x: 14, y: -1, width: max(60, w - 28), height: footerH)
        bottomFade.refreshVisibility()
    }

    private func updatePathContainerAppearance(theme: ResolvedTheme = AppState.shared.resolvedTheme) {
        if isInputFocused {
            pathContainer.backgroundColor = container.isUsingLiquidGlass ? .clear : theme.surfaceRaised
            pathContainer.borderColor = theme.accent.withAlphaComponent(0.85)
            pathContainer.borderWidth = 1.5
        } else {
            pathContainer.backgroundColor = container.isUsingLiquidGlass ? .clear : theme.controlBg
            pathContainer.borderColor = theme.hairline
            pathContainer.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        }
    }

    private func updateStatusBannerAppearance(theme: ResolvedTheme = AppState.shared.resolvedTheme) {
        statusBanner.backgroundColor = theme.warning.withAlphaComponent(theme.isDark ? 0.14 : 0.10)
        statusBanner.borderColor = theme.warning.withAlphaComponent(theme.isDark ? 0.36 : 0.28)
        statusBanner.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        statusIcon.tintColor = theme.warning
        statusLabel.textColor = theme.inkPrimary
        statusBanner.needsDisplay = true
        statusIcon.needsDisplay = true
    }

    public func applyTextScale() {
        pathField.font = DesignTokens.fontBody(15)
        emptyLabel.font = DesignTokens.fontBody(13)
        footerHintLabel.font = DesignTokens.fontMicro(10.5)
        statusLabel.font = DesignTokens.fontSmall(11)
        statusSuggestionButton.font = DesignTokens.fontSmall(11)
        statusCreateButton.font = DesignTokens.fontSmall(11)
        table.rowHeight = DesignTokens.scaledRowHeight(36)
        if table.numberOfRows > 0 {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
        }
        layoutSubtree()
        table.reloadData()
    }

    public func applyTheme() {
        let state = AppState.shared
        let theme = state.resolvedTheme
        appearance = theme.appearance
        container.applyAppearance(theme: theme, useLiquidGlass: state.settings.ai.enableLiquidGlass)
        updatePathContainerAppearance(theme: theme)
        updateStatusBannerAppearance(theme: theme)
        pathIcon.tintColor = theme.inkSecondary
        pathField.textColor = theme.inkPrimary
        divider.lineColor = theme.hairline
        footerDivider.lineColor = theme.hairline
        footerHintLabel.textColor = theme.inkTertiary
        emptyLabel.textColor = theme.inkTertiary
        bottomFade.baseColor = theme.surfaceRaised
        scrollView.applyThemeToScrollers()
        applyTextScale()
        bottomFade.refreshVisibility()
    }

    public func open(
        relativeTo parentWindow: NSWindow?,
        activeDirectory: URL? = nil,
        initialInput: String = ""
    ) {
        captureHostFocus(from: parentWindow)
        self.activeDirectory = activeDirectory
        self.userSelectedCandidate = false
        self.lastDirectoryResult = nil
        self.cachedVolumes = AppState.shared.cachedVolumeInfos
        hideStatusHint()
        applyTheme()
        pathField.stringValue = initialInput
        isPanelOpen = false
        updateCandidates(for: initialInput, immediate: true)
        isPanelOpen = true

        if cachedVolumes.isEmpty {
            refreshVolumesAsync()
        }

        if let parent = parentWindow {
            let pf = parent.frame
            let x = pf.midX - frame.width / 2
            let y = pf.maxY - frame.height - 96
            setFrameOrigin(NSPoint(x: x, y: max(40, y)))
        } else {
            center()
        }
        layoutSubtree()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(pathField)
        if !initialInput.isEmpty, let editor = pathField.currentEditor() {
            editor.selectedRange = NSRange(location: (initialInput as NSString).length, length: 0)
        }
    }

    public func dismiss(restoreFocus: Bool = true) {
        isPanelOpen = false
        completionGeneration &+= 1
        validationGeneration &+= 1
        completionTask?.cancel()
        completionTask = nil
        validationTask?.cancel()
        validationTask = nil
        createFolderTask?.cancel()
        createFolderTask = nil
        volumesRefreshTask?.cancel()
        volumesRefreshTask = nil
        activeMissingDiagnosis = nil
        setEnumerating(false)
        announcementService.cancelPending(for: .goToFolder)
        isInputFocused = false
        updatePathContainerAppearance()
        if restoreFocus {
            dismissRestoringFocus()
        } else {
            clearSavedHostFocus()
            orderOut(nil)
        }
    }

    public func windowDidResignKey(_ notification: Notification) {
        dismiss(restoreFocus: false)
    }

    private func setEnumerating(_ enumerating: Bool) {
        guard isEnumerating != enumerating else { return }
        isEnumerating = enumerating
        loadingSpinner.isHidden = !enumerating
        if enumerating {
            loadingSpinner.startAnimation(nil)
        } else {
            loadingSpinner.stopAnimation(nil)
        }
        layoutSubtree()
    }

    private func showStatusHint(_ message: String, announce: Bool = true) {
        activeMissingDiagnosis = nil
        statusSuggestionButton.isHidden = true
        statusCreateButton.isHidden = true
        statusLabel.stringValue = message
        statusBanner.isHidden = false
        updateStatusBannerAppearance()
        layoutSubtree()
        if announce && (isPanelOpen || isVisible) {
            announcementService.announce(
                message,
                priority: .high,
                channel: .goToFolder,
                debounceInterval: 0,
                element: self
            )
        }
    }

    private func showMissingSegmentRecovery(
        diagnosis: PathCompletionEngine.MissingSegmentDiagnosis,
        displayPath: String,
        openInNewTab: Bool,
        homeDirectory: URL
    ) {
        activeMissingDiagnosis = diagnosis
        activeMissingOpenInNewTab = openInNewTab

        let formattedParent = PathCompletionEngine.formatPath(
            diagnosis.existingParentURL,
            homeDirectory: homeDirectory,
            preferTilde: true,
            appendTrailingSlash: false
        )
        let message = String(
            format: GotooL10n.text(
                "goToFolder.status.missingSegmentInParent",
                defaultValue: "“%@” not found in %@",
                comment: "Inline status banner naming missing path segment and existing parent folder"
            ),
            diagnosis.missingSegment,
            formattedParent
        )
        statusLabel.stringValue = message
        statusLabel.toolTip = displayPath

        if let suggestedURL = diagnosis.suggestedMatchURL,
            let suggestedName = PathRecoveryPopoverController.suggestedDisplayLabel(for: diagnosis)
        {
            let formattedSuggested = PathCompletionEngine.formatPath(
                suggestedURL,
                homeDirectory: homeDirectory,
                preferTilde: true,
                appendTrailingSlash: false
            )
            statusSuggestionButton.title = String(
                format: GotooL10n.text(
                    "pathRecovery.action.didYouMeanFormat",
                    defaultValue: "Did you mean %@?"
                ),
                suggestedName
            )
            statusSuggestionButton.toolTip = String(
                format: GotooL10n.text(
                    "pathRecovery.action.didYouMean.tooltip",
                    defaultValue: "Jump to %@"
                ),
                formattedSuggested
            )
            statusSuggestionButton.isHidden = false
        } else {
            statusSuggestionButton.isHidden = true
        }

        if diagnosis.canCreateFolder {
            let formattedTarget = PathCompletionEngine.formatPath(
                diagnosis.requestedURL,
                homeDirectory: homeDirectory,
                preferTilde: true,
                appendTrailingSlash: false
            )
            statusCreateButton.toolTip = String(
                format: GotooL10n.text(
                    "pathRecovery.action.createFolder.tooltip",
                    defaultValue: "Create and open %@"
                ),
                formattedTarget
            )
            statusCreateButton.isHidden = false
        } else {
            statusCreateButton.isHidden = true
        }

        statusBanner.isHidden = false
        updateStatusBannerAppearance()
        layoutSubtree()

        if isPanelOpen || isVisible {
            announcementService.announce(
                message,
                priority: .high,
                channel: .goToFolder,
                debounceInterval: 0,
                element: self
            )
        }
    }

    private func hideStatusHint() {
        let wasHidden = statusBanner.isHidden
        activeMissingDiagnosis = nil
        statusLabel.stringValue = ""
        statusSuggestionButton.isHidden = true
        statusCreateButton.isHidden = true
        statusBanner.isHidden = true
        if !wasHidden {
            layoutSubtree()
        }
    }

    @objc private func handleStatusSuggestionClicked() {
        applySuggestedMissingMatch()
    }

    @objc private func handleStatusCreateFolderClicked() {
        createMissingFolderFromDiagnosis()
    }

    private func applySuggestedMissingMatch() {
        guard let diagnosis = activeMissingDiagnosis, let suggestedURL = diagnosis.suggestedMatchURL else {
            return
        }
        let openInNewTab = activeMissingOpenInNewTab
        let homeDir = homeDirectoryProvider()
        let hadTilde = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("~")
        let formatted = PathCompletionEngine.formatPath(
            suggestedURL,
            homeDirectory: homeDir,
            preferTilde: hadTilde,
            appendTrailingSlash: false
        )
        pathField.stringValue = formatted
        validateAndOpenLocalPath(suggestedURL.path, openInNewTab: openInNewTab)
    }

    private func createMissingFolderFromDiagnosis() {
        guard let diagnosis = activeMissingDiagnosis, diagnosis.canCreateFolder else {
            return
        }
        let targetURL = diagnosis.requestedURL
        let openInNewTab = activeMissingOpenInNewTab
        createFolderTask?.cancel()
        validationGeneration &+= 1
        let generation = validationGeneration

        createFolderTask = Task { @MainActor [weak self] in
            do {
                let createdURL = try await PathCompletionEngine.createMissingDirectory(at: targetURL)
                guard !Task.isCancelled, let self, self.validationGeneration == generation else { return }
                self.executeAndDismiss {
                    if openInNewTab {
                        self.onOpenInNewTab?(createdURL)
                    } else {
                        self.onNavigate?(createdURL)
                    }
                }
            } catch {
                guard !Task.isCancelled, let self, self.validationGeneration == generation else { return }
                let msg = String(
                    format: GotooL10n.text(
                        "pathRecovery.error.createFailedFormat",
                        defaultValue: "Could not create folder: %@"
                    ),
                    error.localizedDescription
                )
                self.showStatusHint(msg, announce: true)
            }
        }
    }

    private func refreshVolumesAsync() {
        volumesRefreshTask?.cancel()
        let provider = volumesProvider
        volumesRefreshTask = Task { @MainActor [weak self] in
            let loaded: [VolumeInfo]
            if let provider {
                loaded = await provider()
            } else {
                loaded = await BlockingIOExecutor.run(qos: .userInitiated) {
                    FileService.mountedVolumeInfos()
                }
            }
            guard !Task.isCancelled, let self, self.isPanelOpen else { return }
            self.cachedVolumes = loaded
            let currentInput = self.pathField.stringValue
            if !PathCompletionEngine.isPathInput(currentInput) {
                self.updateCandidates(for: currentInput, immediate: true)
            }
        }
    }

    public func updateCandidates(for rawInput: String? = nil, immediate: Bool = false) {
        let input = rawInput ?? pathField.stringValue
        completionTask?.cancel()
        completionTask = nil
        validationTask?.cancel()
        validationTask = nil
        createFolderTask?.cancel()
        createFolderTask = nil
        completionGeneration &+= 1
        let generation = completionGeneration
        userSelectedCandidate = false
        hideStatusHint()

        if let remoteResult = RemoteURIParser.parseIfRemoteURI(input) {
            setEnumerating(false)
            lastDirectoryResult = nil
            switch remoteResult {
            case .success(let parsed):
                let candidate = PathCompletionEngine.remoteURICandidate(for: parsed)
                applyCandidateList([candidate], autoSelectFirst: true)
                announceCandidateCount()
            case .failure(let err):
                applyCandidateList([], autoSelectFirst: false)
                showStatusHint(err.localizedMessage, announce: false)
            }
            return
        }

        if !PathCompletionEngine.isPathInput(input) {
            setEnumerating(false)
            lastDirectoryResult = nil
            let state = AppState.shared
            let volumes = cachedVolumes.isEmpty ? state.cachedVolumeInfos : cachedVolumes
            let quickCandidates = PathCompletionEngine.quickJumpCandidates(
                query: input,
                recentPaths: state.settings.recentLocations,
                bookmarks: state.settings.bookmarks,
                volumes: volumes,
                servers: state.settings.savedServers,
                homeDirectory: homeDirectoryProvider()
            )
            applyCandidateList(quickCandidates, autoSelectFirst: !quickCandidates.isEmpty)
            announceCandidateCount()
            return
        }

        let baseDir = activeDirectory
        let showHidden = AppState.shared.settings.showHiddenFiles
        let homeDir = homeDirectoryProvider()
        let debounce = immediate ? 0 : max(0, completionDebounceInterval)
        setEnumerating(true)

        completionTask = Task { @MainActor [weak self] in
            if debounce > 0 {
                try? await Task.sleep(for: .seconds(debounce))
            }
            guard !Task.isCancelled else { return }
            let result = await PathCompletionEngine.completeDirectories(
                input: input,
                baseDirectory: baseDir,
                showHiddenFiles: showHidden,
                homeDirectory: homeDir
            )
            guard !Task.isCancelled, let self, self.completionGeneration == generation else { return }
            self.setEnumerating(false)
            self.lastDirectoryResult = result
            let shouldAutoSelect = !result.candidates.isEmpty && !result.parsed.querySegment.isEmpty
            self.applyCandidateList(result.candidates, autoSelectFirst: shouldAutoSelect)
            if !result.parentDirectoryExists {
                let displayDir = PathCompletionEngine.formatPath(
                    result.parsed.searchDirectory,
                    homeDirectory: homeDir,
                    preferTilde: result.parsed.hadTilde,
                    appendTrailingSlash: false
                )
                let msg = String(
                    format: GotooL10n.text(
                        "goToFolder.status.folderNotFound",
                        defaultValue: "Folder not found: %@",
                        comment: "Inline hint when typed directory does not exist"
                    ),
                    displayDir
                )
                self.showStatusHint(msg, announce: false)
            }
            self.announceCandidateCount()
        }
    }

    private func applyCandidateList(_ list: [PathCompletionEngine.Candidate], autoSelectFirst: Bool) {
        candidates = list
        table.reloadData()
        emptyLabel.isHidden = !candidates.isEmpty
        if autoSelectFirst && !candidates.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            table.scrollRowToVisible(0)
        } else {
            table.deselectAll(nil)
        }
        refreshRowHighlights()
        bottomFade.refreshVisibility()
    }

    private func announceCandidateCount() {
        guard isPanelOpen || isVisible else { return }
        let message: String
        if candidates.isEmpty {
            message = emptyLabel.stringValue
        } else if candidates.count == 1 {
            message = GotooL10n.text(
                "goToFolder.a11y.oneCandidate",
                defaultValue: "1 matching folder",
                comment: "VoiceOver announcement for 1 folder candidate"
            )
        } else {
            message = String(
                format: GotooL10n.text(
                    "goToFolder.a11y.manyCandidates",
                    defaultValue: "%d matching folders",
                    comment: "VoiceOver announcement for multiple folder candidates"
                ),
                candidates.count
            )
        }
        announcementService.announce(
            message,
            priority: .low,
            channel: .goToFolder,
            debounceInterval: Self.announcementDebounce,
            element: self
        )
    }

    private func announceSelectedCandidate(_ candidate: PathCompletionEngine.Candidate) {
        guard isPanelOpen || isVisible else { return }
        let message = "\(candidate.title), \(candidate.badge)"
        announcementService.announce(
            message,
            priority: .low,
            channel: .goToFolder,
            debounceInterval: 0.05,
            element: self
        )
    }

    // MARK: - Keyboard & Actions

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command, (event.keyCode == 36 || event.keyCode == 76) {
            submitSelection(openInNewTab: true)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command, (event.keyCode == 36 || event.keyCode == 76) {
            submitSelection(openInNewTab: true)
            return
        }
        super.keyDown(with: event)
    }

    public func controlTextDidBeginEditing(_ obj: Notification) {
        if obj.object as? NSTextField === pathField {
            isInputFocused = true
            updatePathContainerAppearance()
        }
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        if obj.object as? NSTextField === pathField {
            if pathField.isUpdatingPlaceholder { return }
            isInputFocused = false
            updatePathContainerAppearance()
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        updateCandidates(for: pathField.stringValue)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            moveSelection(delta: 1)
            return true
        }
        if commandSelector == #selector(NSResponder.moveUp(_:)) {
            moveSelection(delta: -1)
            return true
        }
        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            _ = acceptTabCompletion()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:))
            || commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
            || commandSelector == #selector(NSResponder.insertLineBreak(_:))
        {
            let mods = NSApp?.currentEvent?.modifierFlags.intersection([.command, .option, .control, .shift]) ?? []
            submitSelection(openInNewTab: mods.contains(.command))
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            dismiss()
            return true
        }
        return false
    }

    private func moveSelection(delta: Int) {
        guard !candidates.isEmpty else { return }
        let cur = table.selectedRow
        let next: Int
        if cur < 0 {
            next = delta >= 0 ? 0 : candidates.count - 1
        } else {
            next = max(0, min(candidates.count - 1, cur + delta))
        }
        userSelectedCandidate = true
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
        refreshRowHighlights()
        if let candidate = candidates[safe: next] {
            announceSelectedCandidate(candidate)
        }
    }

    @discardableResult
    private func acceptTabCompletion() -> Bool {
        guard !candidates.isEmpty else { return false }
        let targetRow = table.selectedRow >= 0 ? table.selectedRow : 0
        guard let candidate = candidates[safe: targetRow] else { return false }
        guard case .localDirectory = candidate.destination else { return false }
        let completed = candidate.completionPath
        pathField.stringValue = completed
        if let editor = pathField.currentEditor() {
            editor.selectedRange = NSRange(location: (completed as NSString).length, length: 0)
        }
        updateCandidates(for: completed, immediate: true)
        return true
    }

    @objc private func rowClicked() {
        let mods = NSApp?.currentEvent?.modifierFlags.intersection([.command, .option, .control, .shift]) ?? []
        userSelectedCandidate = true
        submitSelection(openInNewTab: mods.contains(.command))
    }

    private func submitSelection(openInNewTab: Bool) {
        let rawInput = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedCandidate: PathCompletionEngine.Candidate? = {
            let row = table.selectedRow
            guard row >= 0 else { return nil }
            return candidates[safe: row]
        }()

        // When typing a path ending in `/` (or bare `~`), Return opens the typed directory directly
        // unless the user explicitly navigated the candidate list with arrow keys or clicked a row.
        let preferTypedPath: Bool = {
            guard PathCompletionEngine.isPathInput(rawInput) else { return false }
            if userSelectedCandidate, selectedCandidate != nil {
                return false
            }
            if let last = lastDirectoryResult, last.parsed.querySegment.isEmpty {
                return true
            }
            if selectedCandidate == nil {
                return true
            }
            return false
        }()

        if !preferTypedPath, let candidate = selectedCandidate {
            switch candidate.destination {
            case .savedServer(let serverID):
                executeAndDismiss {
                    self.onConnectServer?(serverID)
                }
                return
            case .remoteURI(let parsed):
                executeAndDismiss {
                    self.onConnectRemoteURI?(parsed)
                }
                return
            case .localDirectory(let url):
                if candidate.source == .directory {
                    executeAndDismiss {
                        if openInNewTab {
                            self.onOpenInNewTab?(url)
                        } else {
                            self.onNavigate?(url)
                        }
                    }
                    return
                }
                validateAndOpenLocalPath(url.path, openInNewTab: openInNewTab)
                return
            }
        }

        guard !rawInput.isEmpty else { return }
        if let remoteResult = RemoteURIParser.parseIfRemoteURI(rawInput) {
            switch remoteResult {
            case .success(let parsed):
                executeAndDismiss {
                    self.onConnectRemoteURI?(parsed)
                }
            case .failure(let err):
                showStatusHint(err.localizedMessage, announce: true)
            }
            return
        }
        validateAndOpenLocalPath(rawInput, openInNewTab: openInNewTab)
    }

    private func validateAndOpenLocalPath(_ rawPath: String, openInNewTab: Bool) {
        validationTask?.cancel()
        createFolderTask?.cancel()
        createFolderTask = nil
        validationGeneration &+= 1
        let generation = validationGeneration
        let baseDir = activeDirectory
        let homeDir = homeDirectoryProvider()
        let showHidden = AppState.shared.settings.showHiddenFiles

        validationTask = Task { @MainActor [weak self] in
            let result = await PathCompletionEngine.validateLocalDestination(
                for: rawPath,
                baseDirectory: baseDir,
                homeDirectory: homeDir,
                showHiddenFiles: showHidden
            )
            guard !Task.isCancelled, let self, self.validationGeneration == generation else { return }
            switch result {
            case .validDirectory(let url):
                self.executeAndDismiss {
                    if openInNewTab {
                        self.onOpenInNewTab?(url)
                    } else {
                        self.onNavigate?(url)
                    }
                }
            case .notFound(let displayPath, let diagnosis):
                if let diagnosis {
                    self.showMissingSegmentRecovery(
                        diagnosis: diagnosis,
                        displayPath: displayPath,
                        openInNewTab: openInNewTab,
                        homeDirectory: homeDir
                    )
                } else {
                    let msg = String(
                        format: GotooL10n.text(
                            "goToFolder.status.folderNotFound",
                            defaultValue: "Folder not found: %@",
                            comment: "Inline hint when typed directory does not exist"
                        ),
                        displayPath
                    )
                    self.showStatusHint(msg, announce: true)
                }
            case .notADirectory(let url):
                let msg = String(
                    format: GotooL10n.text(
                        "goToFolder.status.notAFolder",
                        defaultValue: "Not a folder: %@",
                        comment: "Inline hint when typed path is a file rather than a folder"
                    ),
                    url.lastPathComponent
                )
                self.showStatusHint(msg, announce: true)
            }
        }
    }

    private func executeAndDismiss(_ action: () -> Void) {
        let focusSnapshot = takeSavedHostFocusSnapshot()
        dismiss(restoreFocus: false)
        action()
        if !didCommandMoveFocus(from: focusSnapshot) {
            restoreHostFocus(from: focusSnapshot)
        }
    }

    private func refreshRowHighlights() {
        for r in 0..<table.numberOfRows {
            table.rowView(atRow: r, makeIfNecessary: false)?.needsDisplay = true
            if let cell = table.view(atColumn: 0, row: r, makeIfNecessary: false) as? GoToFolderCandidateCellView {
                cell.setHighlighted(table.isRowSelected(r))
            }
        }
    }

    // MARK: - Testing Support

    public var candidatesForTesting: [PathCompletionEngine.Candidate] { candidates }
    public var selectedRowForTesting: Int { table.selectedRow }
    public var pathFieldForTesting: NSTextField { pathField }
    public var tableForTesting: NSTableView { table }
    public var statusHintTextForTesting: String { statusLabel.stringValue }
    public var isStatusHintVisibleForTesting: Bool { !statusBanner.isHidden }
    public var activeMissingDiagnosisForTesting: PathCompletionEngine.MissingSegmentDiagnosis? { activeMissingDiagnosis }
    public var isSuggestionActionVisibleForTesting: Bool { !statusSuggestionButton.isHidden }
    public var isCreateFolderActionVisibleForTesting: Bool { !statusCreateButton.isHidden }
    public var suggestionActionTitleForTesting: String { statusSuggestionButton.title }
    public var footerHintTextForTesting: String { footerHintLabel.stringValue }

    public func waitForPendingCompletionForTesting() async {
        await completionTask?.value
        await validationTask?.value
        await createFolderTask?.value
        await volumesRefreshTask?.value
    }

    public func triggerSuggestionActionForTesting() async {
        applySuggestedMissingMatch()
        await validationTask?.value
    }

    public func triggerCreateFolderActionForTesting() async {
        createMissingFolderFromDiagnosis()
        await createFolderTask?.value
    }

    @discardableResult
    public func acceptTabCompletionForTesting() -> Bool {
        acceptTabCompletion()
    }

    public func moveSelectionForTesting(delta: Int) {
        moveSelection(delta: delta)
    }

    public func submitForTesting(openInNewTab: Bool = false) async {
        submitSelection(openInNewTab: openInNewTab)
        await validationTask?.value
    }
}

extension GoToFolderPanel: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int { candidates.count }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        Reuse.row(tableView, FileListRowView.self)
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let candidate = candidates[safe: row] else { return nil }
        let cell = Reuse.cell(tableView, GoToFolderCandidateCellView.self)
        cell.configure(candidate: candidate, isSelected: tableView.isRowSelected(row))
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        refreshRowHighlights()
    }
}

@MainActor
private final class GoToFolderCandidateCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private let badge = ShortcutBadgeView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.font = DesignTokens.fontBody(13)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        subLabel.font = DesignTokens.fontSmall(10.5)
        subLabel.lineBreakMode = .byTruncatingMiddle
        for view: NSView in [iconView, titleLabel, subLabel, badge] {
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = NSRect(x: 16, y: (h - 16) / 2, width: 16, height: 16)
        let badgeSize = badge.intrinsicContentSize
        let badgeW: CGFloat = badge.isHidden ? 0 : badgeSize.width
        let badgeH: CGFloat = badge.isHidden ? 0 : badgeSize.height
        badge.frame = NSRect(x: bounds.width - badgeW - 16, y: (h - badgeH) / 2, width: badgeW, height: badgeH)
        let maxTextW = max(80, bounds.width - 44 - badgeW - 24)
        let titleH = max(16, ceil(titleLabel.intrinsicContentSize.height))
        let subH = max(13, ceil(subLabel.intrinsicContentSize.height))
        if DesignTokens.activeTextScale <= 1.0 {
            let subY: CGFloat = 3
            titleLabel.frame = NSRect(x: 40, y: max(17, subY + subH + 1), width: maxTextW, height: titleH)
            subLabel.frame = NSRect(x: 40, y: subY, width: maxTextW, height: subH)
        } else {
            let gap: CGFloat = 2
            let totalH = titleH + gap + subH
            let subY = max(2, floor((h - totalH) / 2))
            subLabel.frame = NSRect(x: 40, y: subY, width: maxTextW, height: subH)
            titleLabel.frame = NSRect(x: 40, y: subY + subH + gap, width: maxTextW, height: titleH)
        }
    }

    func configure(candidate: PathCompletionEngine.Candidate, isSelected: Bool) {
        let theme = AppState.shared.resolvedTheme
        if let styled = GotooSymbolMetrics.configuredImage(
            candidate.icon,
            pointSize: 13,
            weight: .medium,
            accessibilityDescription: candidate.title
        ) {
            styled.isTemplate = true
            iconView.image = styled
        }
        titleLabel.font = DesignTokens.fontBody(13)
        subLabel.font = DesignTokens.fontSmall(10.5)
        iconView.contentTintColor = isSelected ? theme.accent : theme.inkSecondary
        titleLabel.stringValue = candidate.title
        titleLabel.textColor = theme.inkPrimary
        subLabel.stringValue = candidate.subtitle
        subLabel.textColor = isSelected ? theme.inkSecondary : theme.inkTertiary
        badge.text = candidate.badge
        badge.applyTextScale()
        badge.isHighlighted = isSelected
        needsLayout = true
    }

    func setHighlighted(_ highlighted: Bool) {
        let theme = AppState.shared.resolvedTheme
        iconView.contentTintColor = highlighted ? theme.accent : theme.inkSecondary
        subLabel.textColor = highlighted ? theme.inkSecondary : theme.inkTertiary
        badge.isHighlighted = highlighted
    }
}
