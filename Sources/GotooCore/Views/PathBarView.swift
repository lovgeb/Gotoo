import AppKit

/// 交互式面包屑地址栏与胶囊路径编辑器。
/// - 点击任意路径段直接跳转
/// - 点击路径段右侧小箭头弹出同级目录菜单
/// - 点击空白处或按 ⌘L 切换为可编辑路径输入框（回车确认、Esc 退出）
@MainActor
public final class PathBarView: GotooFocusableView, NSTextFieldDelegate {

    public struct AncestorItem: Equatable, Sendable {
        public let title: String
        public let url: URL
        public let cloudAccountID: UUID?
        public let cloudFolderID: String?

        public init(title: String, url: URL, cloudAccountID: UUID? = nil, cloudFolderID: String? = nil) {
            self.title = title
            self.url = url
            self.cloudAccountID = cloudAccountID
            self.cloudFolderID = cloudFolderID
        }
    }

    public var onNavigate: ((URL) -> Void)?
    public var onCommandRoute: ((PathBarCommandRoute) -> Void)?
    public var onOpenGitTerminal: ((URL) -> Void)?
    public var onCopyGitBranch: ((String) -> Void)?
    public var onSelectGitFile: ((URL) -> Void)?
    public var onSelectCloudFolder: ((UUID, String) -> Void)?
    public var onDropURLsToDirectory: (([URL], URL, Bool) -> Void)?
    public var gitStatusService: GitRepositoryStatusService = .shared {
        didSet {
            lastGitRefreshKey = nil
        }
    }
    public var onOpenFolderNote: ((URL, NSView) -> Void)?

    private var currentURL: URL?
    private var cloudAccountID: UUID?
    private var cloudProvider: CloudProviderKind?
    private var cloudBreadcrumbs: [CloudBreadcrumb] = []
    private var isEditing = false
    private var isStartingEdit = false
    internal var isEditingForTesting: Bool { isEditing }
    private let scrollContainer = NSView()
    private let textField = NSTextField(frame: .zero)
    private let ellipsisButton = EllipsisSegmentButton()
    private let readOnlyArchiveBadge = NSTextField.gotooOpticallyCenteredLabel("只读归档", font: DesignTokens.fontMicro(10), alignment: .center)
    private let writableArchiveBadge = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("archive.badge.writableZip", defaultValue: "Writable ZIP"),
        font: DesignTokens.fontMicro(10),
        alignment: .center
    )
    private let gitStatusChip = GitStatusChipButton(frame: .zero)
    private let gitPopoverPresenter = GitStatusPopoverPresenter()
    private let recoveryPopoverPresenter = PathRecoveryPopoverPresenter()
    private var pathValidationTask: Task<Void, Never>?
    private var pathValidationToken: UInt64 = 0
    private var isPresentingRecoveryPopover = false
    private struct GitRefreshKey: Equatable {
        let url: URL?
        let isEligible: Bool
    }

    private var gitStatusTask: Task<Void, Never>?
    private var gitStatusToken: UInt64 = 0
    private var lastGitRefreshKey: GitRefreshKey?
    public private(set) var gitStatus: GitRepositoryStatus?
    public var isShowingGitStatusChip: Bool { !gitStatusChip.isHidden && gitStatus != nil }
    public var gitPopoverPresenterForTesting: GitStatusPopoverPresenter { gitPopoverPresenter }
    public var recoveryPopoverPresenterForTesting: PathRecoveryPopoverPresenter { recoveryPopoverPresenter }
    public var homeDirectoryProvider: () -> URL = { FileManager.default.homeDirectoryForCurrentUser }
    private let folderNoteChip = FolderNoteChipButton(frame: .zero)
    private var isCurrentLocationLocalNoteEligible = false
    private var segmentViews: [NSView] = []
    private var truncatedAncestors: [AncestorItem] = []
    private var overflowAncestors: [AncestorItem] = []
    public var isShowingReadOnlyArchiveBadge: Bool { !readOnlyArchiveBadge.isHidden }
    public var isShowingWritableArchiveBadge: Bool { !writableArchiveBadge.isHidden }
    public var isShowingFolderNoteChip: Bool { !folderNoteChip.isHidden }
    public var folderNoteChipForTesting: FolderNoteChipButton { folderNoteChip }
    private var siblingMenuToken: UInt64 = 0
    private var siblingMenuTask: Task<Void, Never>?
    public var onPresentSiblingMenuForTesting: ((NSMenu, NSView) -> Void)?
    public var onPresentAncestorMenuForTesting: ((NSMenu, NSView) -> Void)?
    public private(set) var typographyTier: TypographyTier = .standard

    public var hiddenAncestors: [AncestorItem] {
        truncatedAncestors + overflowAncestors
    }

    internal var ellipsisButtonForTesting: NSView? {
        (!ellipsisButton.isHidden && ellipsisButton.superview === scrollContainer) ? ellipsisButton : nil
    }

    public func setTypographyTier(_ tier: TypographyTier) {
        guard typographyTier != tier else { return }
        typographyTier = tier
        textField.font = DesignTokens.typography(for: tier).controlFont
        ellipsisButton.typographyTier = tier
        ellipsisButton.invalidateIntrinsicContentSize()
        ellipsisButton.needsDisplay = true
        readOnlyArchiveBadge.font = DesignTokens.typography(for: tier).microFont
        writableArchiveBadge.font = DesignTokens.typography(for: tier).microFont
        gitStatusChip.typographyTier = tier
        folderNoteChip.setTypographyTier(tier)
        for v in segmentViews {
            if let btn = v as? SegmentButton {
                btn.typographyTier = tier
                btn.invalidateIntrinsicContentSize()
                btn.needsDisplay = true
            }
        }
        layoutSegments()
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var isKeyboardFocusable: Bool { !isEditing }
    public override var focusRingCornerRadius: CGFloat { 7.5 }

    public override func handleKeyboardPrimaryAction() -> Bool {
        guard !isEditing, cloudAccountID == nil, currentURL?.isFileURL != false else { return false }
        beginEditing()
        return true
    }

    public override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if !isEditing && mods.isEmpty && (event.keyCode == 124 || event.keyCode == 125) {  // Right / Down arrow -> first visible segment
            if let first = visibleSegmentButtonsForTesting.first {
                window?.makeFirstResponder(first)
                return
            }
        }
        super.keyDown(with: event)
    }

    internal var visibleSegmentButtonsForTesting: [SegmentButton] {
        segmentViews.compactMap { v -> SegmentButton? in
            guard !v.isHidden, let seg = v as? SegmentButton else { return nil }
            return seg
        }
    }

    private func setup() {
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
        scrollContainer.wantsLayer = true
        scrollContainer.clipsToBounds = true
        addSubview(scrollContainer)

        ellipsisButton.onClick = { [weak self] anchor in
            self?.showAncestorMenu(anchor: anchor)
        }
        ellipsisButton.onValidateDrag = { [weak self] sender in
            self?.validateAncestorDrop(sender) ?? []
        }
        ellipsisButton.onDragHoverTriggered = { [weak self] urls, isCopy, anchor in
            self?.showAncestorDropMenu(urls: urls, isCopy: isCopy, anchor: anchor)
        }
        ellipsisButton.onPerformDrop = { [weak self] urls, isCopy, anchor in
            guard let self else { return false }
            let targets = self.droppableAncestors(for: urls, isCopy: isCopy)
            guard !targets.isEmpty else { return false }
            self.showAncestorDropMenu(urls: urls, isCopy: isCopy, anchor: anchor)
            return true
        }

        textField.cell = VerticallyCenteredTextFieldCell(textCell: "")
        textField.isEditable = true
        textField.isSelectable = true
        textField.font = DesignTokens.fontSmall(12)
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.isHidden = true
        textField.delegate = self
        textField.setAccessibilityLabel("路径输入框")
        toolTip = GotooTooltipController.tooltipText("编辑路径", action: .focusPath)
        addSubview(textField)

        readOnlyArchiveBadge.wantsLayer = true
        readOnlyArchiveBadge.layer?.cornerRadius = 5
        readOnlyArchiveBadge.layer?.borderWidth = DesignTokens.strokeHairline
        readOnlyArchiveBadge.isHidden = true
        readOnlyArchiveBadge.setAccessibilityLabel("只读归档")
        readOnlyArchiveBadge.toolTip = "当前正在只读浏览压缩包内容"
        addSubview(readOnlyArchiveBadge)

        writableArchiveBadge.wantsLayer = true
        writableArchiveBadge.layer?.cornerRadius = 5
        writableArchiveBadge.layer?.borderWidth = DesignTokens.strokeHairline
        writableArchiveBadge.isHidden = true
        writableArchiveBadge.setAccessibilityLabel(
            GotooL10n.text("archive.badge.writableZip", defaultValue: "Writable ZIP")
        )
        writableArchiveBadge.toolTip = GotooL10n.text(
            "archive.badge.writableZip.tooltip",
            defaultValue: "Writable ZIP archive: drop files to add or press ⌘⌫ to delete entries"
        )
        addSubview(writableArchiveBadge)

        gitStatusChip.onClick = { [weak self] anchor in
            self?.toggleGitStatusPopover(anchor: anchor)
        }
        addSubview(gitStatusChip)

        folderNoteChip.isHidden = true
        folderNoteChip.onClick = { [weak self] in
            guard let self, let url = self.currentURL, self.isCurrentLocationLocalNoteEligible else { return }
            self.onOpenFolderNote?(url, self.folderNoteChip)
        }
        addSubview(folderNoteChip)
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            lastGitRefreshKey = nil
            gitStatusTask?.cancel()
            gitStatusTask = nil
            gitPopoverPresenter.close()
            cancelPendingPathValidation()
        }
    }

    public override func layout() {
        super.layout()
        scrollContainer.frame = bounds
        textField.frame = NSRect(x: 10, y: 0, width: max(40, bounds.width - 20), height: bounds.height)
        layoutSegments()
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusPanel, yRadius: DesignTokens.radiusPanel)
        (isEditing ? theme.surfaceRaised : theme.controlBg).setFill()
        path.fill()
        if isEditing {
            theme.accent.setStroke()
            path.lineWidth = 1.2
            path.stroke()
        } else {
            theme.hairline.scalingAlpha(by: 0.55).setStroke()
            path.lineWidth = DesignTokens.strokeHairline
            path.stroke()
        }
        if !isEditing {
            drawKeyboardFocusRingIfNeeded()
        }
        if !readOnlyArchiveBadge.isHidden {
            readOnlyArchiveBadge.textColor = theme.inkSecondary
            readOnlyArchiveBadge.layer?.backgroundColor = theme.warning.withAlphaComponent(theme.isDark ? 0.18 : 0.12).cgColor
            readOnlyArchiveBadge.layer?.borderColor = theme.warning.withAlphaComponent(theme.isDark ? 0.38 : 0.28).cgColor
            readOnlyArchiveBadge.layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        }
        if !writableArchiveBadge.isHidden {
            writableArchiveBadge.textColor = theme.inkSecondary
            writableArchiveBadge.layer?.backgroundColor = theme.accent.withAlphaComponent(theme.isDark ? 0.16 : 0.10).cgColor
            writableArchiveBadge.layer?.borderColor = theme.accent.withAlphaComponent(theme.isDark ? 0.34 : 0.24).cgColor
            writableArchiveBadge.layer?.borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        }
    }

    public var visibleSegmentTitles: [String] {
        segmentViews.compactMap { v -> String? in
            guard !v.isHidden, let seg = v as? SegmentButton else { return nil }
            return seg.segmentTitle
        }
    }

    public func setURL(_ url: URL?) {
        setLocation(url: url, cloudAccountID: nil, cloudProvider: nil, cloudBreadcrumbs: [])
    }

    public func setFolderNote(_ note: FolderNote?) {
        folderNoteChip.configure(note: isCurrentLocationLocalNoteEligible ? note : nil)
        layoutSegments()
        needsDisplay = true
    }

    public func setLocation(
        url: URL?,
        cloudAccountID: UUID? = nil,
        cloudProvider: CloudProviderKind? = nil,
        cloudBreadcrumbs: [CloudBreadcrumb] = []
    ) {
        let urlChanged = currentURL != url
        siblingMenuToken &+= 1
        siblingMenuTask?.cancel()
        siblingMenuTask = nil
        currentURL = url
        self.cloudAccountID = cloudAccountID
        self.cloudProvider = cloudProvider
        self.cloudBreadcrumbs = cloudBreadcrumbs
        if urlChanged {
            gitPopoverPresenter.close()
            cancelPendingPathValidation()
        }
        refreshGitStatus(url: url, cloudAccountID: cloudAccountID)
        let isArchive = url.map(ArchiveLocationURL.isArchiveURL) ?? false
        isCurrentLocationLocalNoteEligible = (cloudAccountID == nil) && (url?.isFileURL == true) && !isArchive
        if isCurrentLocationLocalNoteEligible, let url {
            folderNoteChip.configure(note: FileService.readFolderNote(for: url))
        } else {
            folderNoteChip.configure(note: nil)
        }
        if !isEditing {
            rebuildSegments()
        }
    }

    public func setGitStatus(_ status: GitRepositoryStatus?) {
        let changed = gitStatus != status
        gitStatus = status
        gitStatusChip.configure(with: status)
        if status == nil {
            gitPopoverPresenter.close()
        }
        if changed {
            layoutSegments()
            needsDisplay = true
        }
    }

    private func refreshGitStatus(url: URL?, cloudAccountID: UUID?) {
        let isLocalEligible: Bool
        if let url {
            isLocalEligible =
                cloudAccountID == nil
                && url.isFileURL
                && CloudLocationURL.parse(url) == nil
                && RemoteLocationURL.parse(url) == nil
                && !ArchiveLocationURL.isArchiveURL(url)
        } else {
            isLocalEligible = false
        }

        let refreshKey = GitRefreshKey(url: url, isEligible: isLocalEligible)
        guard lastGitRefreshKey != refreshKey else { return }
        lastGitRefreshKey = refreshKey

        gitStatusToken &+= 1
        gitStatusTask?.cancel()
        gitStatusTask = nil

        guard isLocalEligible, let url else {
            setGitStatus(nil)
            return
        }

        if let activeStatus = gitStatus,
            !GitRepositoryStatusService.isURL(url, insideRepositoryRoot: activeStatus.repositoryRoot)
        {
            setGitStatus(nil)
        }

        let token = gitStatusToken
        let targetURL = url
        let service = gitStatusService
        gitStatusTask = Task { @MainActor [weak self] in
            let resolved = await service.status(for: targetURL)
            guard let self, !Task.isCancelled, self.gitStatusToken == token, self.currentURL == targetURL else {
                return
            }
            self.setGitStatus(resolved)
        }
    }

    internal func waitForPendingGitStatusForTesting() async {
        await gitStatusTask?.value
    }

    public func toggleGitStatusPopover(anchor: NSView? = nil) {
        guard let status = gitStatus else { return }
        let targetAnchor = anchor ?? gitStatusChip
        gitPopoverPresenter.toggle(
            status: status,
            relativeTo: targetAnchor,
            preferredEdge: .minY,
            onOpenInTerminal: { [weak self] repoRoot in
                self?.onOpenGitTerminal?(repoRoot)
            },
            onCopyBranchName: { [weak self] branch in
                self?.onCopyGitBranch?(branch)
            },
            onSelectFile: { [weak self] fileURL in
                self?.onSelectGitFile?(fileURL)
            }
        )
    }

    public func beginEditing() {
        isStartingEdit = true
        defer { isStartingEdit = false }
        gitPopoverPresenter.close()
        cancelPendingPathValidation()
        isEditing = true
        scrollContainer.isHidden = true
        readOnlyArchiveBadge.isHidden = true
        writableArchiveBadge.isHidden = true
        gitStatusChip.isHidden = true
        folderNoteChip.isHidden = true
        folderNoteChip.frame = .zero
        textField.isHidden = false
        if let url = currentURL, !url.isFileURL {
            textField.stringValue = url.absoluteString
        } else {
            textField.stringValue = currentURL?.path ?? FileManager.default.homeDirectoryForCurrentUser.path
        }
        textField.textColor = AppState.shared.resolvedTheme.inkPrimary
        needsDisplay = true
        window?.makeFirstResponder(textField)
        textField.selectText(nil)
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    public func endEditing() {
        cancelPendingPathValidation()
        isEditing = false
        textField.isHidden = true
        scrollContainer.isHidden = false
        needsDisplay = true
        rebuildSegments()
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    private func cancelPendingPathValidation() {
        pathValidationToken &+= 1
        pathValidationTask?.cancel()
        pathValidationTask = nil
        recoveryPopoverPresenter.close()
    }

    // MARK: - NSAccessibility

    public override func isAccessibilityElement() -> Bool { !isEditing }
    public override func accessibilityRole() -> NSAccessibility.Role? { .group }
    public override func accessibilityLabel() -> String? { "路径栏" }
    public override func accessibilityPerformPress() -> Bool {
        guard !isEditing, cloudAccountID == nil, currentURL?.isFileURL != false else { return false }
        beginEditing()
        return true
    }

    public override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        let pt = convert(event.locationInWindow, from: nil)
        if !isEditing {
            // 如果未点到具体路径段按钮、Git 状态芯片或文件夹备注芯片，在本地路径下进入编辑态
            if (!gitStatusChip.isHidden && gitStatusChip.frame.contains(pt))
                || (!folderNoteChip.isHidden && folderNoteChip.frame.contains(pt))
            {
                super.mouseDown(with: event)
                return
            }
            if !ellipsisButton.isHidden && ellipsisButton.superview === scrollContainer && ellipsisButton.frame.contains(pt) {
                super.mouseDown(with: event)
                return
            }
            for sub in segmentViews where sub.frame.contains(pt) {
                super.mouseDown(with: event)
                return
            }
            if cloudAccountID == nil && currentURL?.isFileURL != false {
                beginEditing()
            } else {
                super.mouseDown(with: event)
            }
        } else {
            super.mouseDown(with: event)
        }
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            if let completed = completePathPrefix(textField.stringValue, includeHiddenFiles: AppState.shared.settings.showHiddenFiles) {
                textField.stringValue = completed
                if let editor = window?.fieldEditor(false, for: textField) {
                    editor.selectedRange = NSRange(location: (completed as NSString).length, length: 0)
                }
            }
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let raw = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            submitEditedInput(raw)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endEditing()
            return true
        }
        return false
    }

    public func submitEditedInput(_ rawInput: String) {
        let raw = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        cancelPendingPathValidation()
        guard !raw.isEmpty else {
            endEditing()
            return
        }
        let isLocal =
            cloudAccountID == nil
            && currentURL?.isFileURL == true
            && currentURL.map { CloudLocationURL.parse($0) == nil && RemoteLocationURL.parse($0) == nil && !ArchiveLocationURL.isArchiveURL($0) } == true
        let settings = AppState.shared.settings
        guard
            let route = PathBarCommandRouter.resolve(
                rawInput: raw,
                currentURL: currentURL,
                isLocalLocation: isLocal,
                customEditorPath: settings.customEditorApp,
                quickLaunchItems: settings.quickLaunchItems
            )
        else {
            endEditing()
            return
        }

        if case .navigate(let targetURL) = route, isLocalFileNavigationTarget(targetURL) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir) {
                endEditing()
                dispatchCommandRoute(route)
                return
            }

            pathValidationToken &+= 1
            let token = pathValidationToken
            let baseDir = currentURL
            let homeDir = homeDirectoryProvider()
            let showHidden = settings.showHiddenFiles
            let rawHadTilde = raw == "~" || raw.hasPrefix("~/")

            pathValidationTask = Task { @MainActor [weak self] in
                let validation = await PathCompletionEngine.validateLocalDestination(
                    for: raw,
                    baseDirectory: baseDir,
                    homeDirectory: homeDir,
                    showHiddenFiles: showHidden
                )
                guard !Task.isCancelled, let self, self.pathValidationToken == token else { return }
                switch validation {
                case .validDirectory(let validURL):
                    self.endEditing()
                    self.dispatchCommandRoute(.navigate(validURL))
                case .notADirectory(let fileURL):
                    self.endEditing()
                    self.dispatchCommandRoute(.navigate(fileURL))
                case .notFound(let displayPath, let diagnosis):
                    guard let diagnosis else {
                        self.endEditing()
                        self.dispatchCommandRoute(route)
                        return
                    }
                    self.presentRecoveryPopover(
                        diagnosis: diagnosis,
                        displayPath: displayPath,
                        homeDirectory: homeDir,
                        preferTilde: rawHadTilde
                    )
                }
            }
            return
        }

        endEditing()
        dispatchCommandRoute(route)
    }

    private func isLocalFileNavigationTarget(_ url: URL) -> Bool {
        url.isFileURL
            && CloudLocationURL.parse(url) == nil
            && RemoteLocationURL.parse(url) == nil
            && !ArchiveLocationURL.isArchiveURL(url)
            && HomeLocationURL.parse(url) == nil
            && AboutMacLocationURL.parse(url) == nil
    }

    private func dispatchCommandRoute(_ route: PathBarCommandRoute) {
        if let onCommandRoute {
            onCommandRoute(route)
        } else if case .navigate(let targetURL) = route {
            onNavigate?(targetURL)
        }
    }

    private func presentRecoveryPopover(
        diagnosis: PathCompletionEngine.MissingSegmentDiagnosis,
        displayPath: String,
        homeDirectory: URL,
        preferTilde: Bool
    ) {
        isPresentingRecoveryPopover = true
        defer { isPresentingRecoveryPopover = false }
        recoveryPopoverPresenter.present(
            diagnosis: diagnosis,
            displayPath: displayPath,
            homeDirectory: homeDirectory,
            relativeTo: textField,
            preferredEdge: .minY,
            onSelectSuggestion: { [weak self] suggestedURL in
                guard let self else { return }
                let formatted = PathCompletionEngine.formatPath(
                    suggestedURL,
                    homeDirectory: homeDirectory,
                    preferTilde: preferTilde,
                    appendTrailingSlash: false
                )
                self.textField.stringValue = formatted
                self.submitEditedInput(suggestedURL.path)
            },
            onCreateFolder: { [weak self] targetURL in
                self?.createMissingFolderAndNavigate(to: targetURL)
            }
        )
    }

    private func createMissingFolderAndNavigate(to targetURL: URL) {
        pathValidationToken &+= 1
        let token = pathValidationToken
        pathValidationTask?.cancel()
        pathValidationTask = Task { @MainActor [weak self] in
            do {
                let createdURL = try await PathCompletionEngine.createMissingDirectory(at: targetURL)
                guard !Task.isCancelled, let self, self.pathValidationToken == token else { return }
                self.endEditing()
                self.dispatchCommandRoute(.navigate(createdURL))
            } catch {
                guard !Task.isCancelled, let self, self.pathValidationToken == token else { return }
                let msg = String(
                    format: GotooL10n.text(
                        "pathRecovery.error.createFailedFormat",
                        defaultValue: "Could not create folder: %@"
                    ),
                    error.localizedDescription
                )
                self.dispatchCommandRoute(.error(message: msg))
            }
        }
    }

    public func waitForPendingPathValidationForTesting() async {
        await pathValidationTask?.value
    }

    public func controlTextDidChange(_ obj: Notification) {
        cancelPendingPathValidation()
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        if isEditing && !isStartingEdit && !isPresentingRecoveryPopover && !recoveryPopoverPresenter.isShown {
            endEditing()
        }
    }

    public func completePathPrefix(_ input: String, includeHiddenFiles: Bool = false) -> String? {
        Self.completePathPrefix(
            input,
            baseURL: currentURL,
            quickLaunchItems: AppState.shared.settings.quickLaunchItems,
            includeHiddenFiles: includeHiddenFiles
        )
    }

    public static func completePathPrefix(
        _ input: String,
        baseURL: URL? = nil,
        quickLaunchItems: [QuickLaunchItem] = [],
        includeHiddenFiles: Bool = false
    ) -> String? {
        if let completedCommand = PathBarCommandRouter.completeCommandArgument(
            in: input,
            baseURL: baseURL,
            quickLaunchItems: quickLaunchItems
        ) {
            return completedCommand
        }
        return PathBarCommandRouter.completeAbsoluteOrHomePathPrefix(
            input,
            includeHiddenFiles: includeHiddenFiles,
            allowDotPrefixedHiddenFiles: true
        )
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            urls.count == 1,
            let first = urls.first
        else {
            return []
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }
        return .link
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            urls.count == 1,
            let dir = urls.first
        else {
            return false
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        onNavigate?(dir)
        return true
    }

    private func rebuildSegments() {
        segmentViews.forEach { $0.removeFromSuperview() }
        segmentViews.removeAll()
        truncatedAncestors.removeAll()
        overflowAncestors.removeAll()
        ellipsisButton.cancelPendingDragHover()
        ellipsisButton.removeFromSuperview()
        readOnlyArchiveBadge.isHidden = true
        writableArchiveBadge.isHidden = true

        guard let url = currentURL else { return }

        let parsedCloud = CloudLocationURL.parse(url)
        let activeCloudID = cloudAccountID ?? parsedCloud?.accountID
        if let activeCloudID {
            let provider = cloudProvider ?? parsedCloud?.provider
            let fallbackName = provider?.localizedTitle ?? "云端存储"
            let fallbackID = parsedCloud?.remoteID ?? provider?.rootFolderID ?? "root"
            var crumbs = cloudBreadcrumbs
            if crumbs.isEmpty {
                crumbs = [CloudBreadcrumb(id: fallbackID, name: fallbackName)]
            }
            if crumbs.count > 5 {
                let dropped = crumbs.prefix(crumbs.count - 5)
                truncatedAncestors = dropped.map { crumb in
                    let targetURL =
                        provider.map { CloudLocationURL.make(provider: $0, accountID: activeCloudID, remoteID: crumb.id) }
                        ?? url
                    return AncestorItem(
                        title: crumb.name,
                        url: targetURL,
                        cloudAccountID: activeCloudID,
                        cloudFolderID: crumb.id
                    )
                }
                crumbs = Array(crumbs.suffix(5))
            }

            let iconView = NSImageView(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
            iconView.imageScaling = .scaleProportionallyUpOrDown
            let symbolName = provider?.symbolName ?? "icloud.fill"
            if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: fallbackName) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
                let styled = img.withSymbolConfiguration(cfg) ?? img
                styled.isTemplate = true
                iconView.image = styled
            }
            let locKey = "cloud:\(activeCloudID.uuidString)"
            let locColor = AppState.shared.locationColorHex(forLocationKey: locKey)
                .flatMap { LocationColorPalette.nsColor(fromHex: $0) }
            iconView.contentTintColor = locColor ?? AppState.shared.resolvedTheme.accent
            scrollContainer.addSubview(iconView)
            segmentViews.append(iconView)

            for (i, crumb) in crumbs.enumerated() {
                let isLast = (i == crumbs.count - 1)
                let targetURL: URL
                if let provider {
                    targetURL = CloudLocationURL.make(provider: provider, accountID: activeCloudID, remoteID: crumb.id)
                } else {
                    targetURL = url
                }
                let btn = SegmentButton(
                    title: crumb.name,
                    url: targetURL,
                    isLast: isLast,
                    hasSiblingMenu: false,
                    cloudAccountID: activeCloudID,
                    cloudFolderID: crumb.id
                )
                btn.typographyTier = typographyTier
                let crumbID = crumb.id
                btn.onClick = { [weak self] target in
                    guard let self else { return }
                    if let onSelectCloudFolder = self.onSelectCloudFolder {
                        onSelectCloudFolder(activeCloudID, crumbID)
                    } else {
                        self.onNavigate?(target)
                    }
                }
                scrollContainer.addSubview(btn)
                segmentViews.append(btn)
            }
            layoutSegments()
            return
        }

        if let parsedRemote = RemoteLocationURL.parse(url) {
            let server = AppState.shared.settings.savedServers.first(where: { $0.id == parsedRemote.serverID })
            let serverTitle = server?.name.isEmpty == false ? server!.name : "远程服务器"
            let iconView = NSImageView(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
            iconView.imageScaling = .scaleProportionallyUpOrDown
            if let img = NSImage(systemSymbolName: "server.rack", accessibilityDescription: serverTitle) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
                let styled = img.withSymbolConfiguration(cfg) ?? img
                styled.isTemplate = true
                iconView.image = styled
            }
            iconView.contentTintColor = AppState.shared.resolvedTheme.accent
            scrollContainer.addSubview(iconView)
            segmentViews.append(iconView)

            var chain: [(title: String, url: URL)] = [
                (serverTitle, RemoteLocationURL.make(serverID: parsedRemote.serverID, remotePath: "/"))
            ]
            let cleanPath = parsedRemote.remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !cleanPath.isEmpty {
                var running = ""
                for comp in cleanPath.split(separator: "/") {
                    running += "/\(comp)"
                    chain.append((String(comp), RemoteLocationURL.make(serverID: parsedRemote.serverID, remotePath: running)))
                }
            }
            if chain.count > 5 {
                let dropped = chain.prefix(chain.count - 5)
                truncatedAncestors = dropped.map { AncestorItem(title: $0.title, url: $0.url) }
                chain = Array(chain.suffix(5))
            }
            for (i, item) in chain.enumerated() {
                let isLast = (i == chain.count - 1)
                let btn = SegmentButton(title: item.title, url: item.url, isLast: isLast, hasSiblingMenu: false)
                btn.typographyTier = typographyTier
                btn.onClick = { [weak self] target in self?.onNavigate?(target) }
                scrollContainer.addSubview(btn)
                segmentViews.append(btn)
            }
            layoutSegments()
            return
        }

        if let hubID = ProjectHubLocationURL.parse(url) {
            let hub = AppState.shared.projectHub(id: hubID)
            let title = hub?.name ?? GotooL10n.text("hub.defaultTitle", defaultValue: "Project Hub")
            let btn = SegmentButton(title: title, url: url, isLast: true, hasSiblingMenu: false)
            btn.typographyTier = typographyTier
            btn.onClick = { [weak self] target in self?.onNavigate?(target) }
            scrollContainer.addSubview(btn)
            segmentViews.append(btn)
            layoutSegments()
            return
        }

        if HomeLocationURL.isHomeURL(url) {
            let btn = SegmentButton(
                title: HomeLocationURL.localizedTitle,
                url: HomeLocationURL.startURL,
                isLast: true,
                hasSiblingMenu: false,
                leadingSymbol: "sparkles.rectangle.stack",
                leadingSymbolTint: AppState.shared.resolvedTheme.accent
            )
            btn.typographyTier = typographyTier
            btn.onClick = { [weak self] target in self?.onNavigate?(target) }
            scrollContainer.addSubview(btn)
            segmentViews.append(btn)
            layoutSegments()
            return
        }

        if AboutMacLocationURL.isAboutMacURL(url) {
            let btn = SegmentButton(
                title: AboutMacLocationURL.localizedTitle,
                url: AboutMacLocationURL.overviewURL,
                isLast: true,
                hasSiblingMenu: false,
                leadingSymbol: "desktopcomputer",
                leadingSymbolTint: AppState.shared.resolvedTheme.accent
            )
            btn.typographyTier = typographyTier
            btn.onClick = { [weak self] target in self?.onNavigate?(target) }
            scrollContainer.addSubview(btn)
            segmentViews.append(btn)
            layoutSegments()
            return
        }

        if let target = BookmarksLocationURL.parse(url) {
            let accent = AppState.shared.resolvedTheme.accent
            var crumbs: [(title: String, url: URL, symbol: String?)] = [
                (BookmarksLocationURL.localizedTitle, BookmarksLocationURL.allURL, "bookmark.fill")
            ]
            switch target {
            case .all:
                break
            case .favourites:
                crumbs.append(
                    (
                        BookmarksLocationURL.localizedFavouritesTitle,
                        BookmarksLocationURL.favouritesURL,
                        "star.fill"
                    ))
            case .collection(let colID):
                let name =
                    AppState.shared.bookmarkCollection(id: colID)?.name
                    ?? GotooL10n.text("bookmark.collection.untitled", defaultValue: "Untitled Collection")
                let icon = AppState.shared.bookmarkCollection(id: colID)?.iconName ?? BookmarkCollection.defaultIconName
                crumbs.append((name, BookmarksLocationURL.make(collectionID: colID), icon))
            }
            for (idx, crumb) in crumbs.enumerated() {
                let isLast = (idx == crumbs.count - 1)
                let btn = SegmentButton(
                    title: crumb.title,
                    url: crumb.url,
                    isLast: isLast,
                    hasSiblingMenu: false,
                    leadingSymbol: crumb.symbol,
                    leadingSymbolTint: idx == 0 ? accent : nil
                )
                btn.typographyTier = typographyTier
                btn.onClick = { [weak self] targetURL in self?.onNavigate?(targetURL) }
                scrollContainer.addSubview(btn)
                segmentViews.append(btn)
            }
            layoutSegments()
            return
        }

        if let parsedArchive = ArchiveLocationURL.parse(url) {
            let parentDir = parsedArchive.archiveURL.deletingLastPathComponent().standardizedFileURL
            let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
            var hostChain: [(title: String, url: URL)] = []
            if parentDir.path == home.path || parentDir.path.hasPrefix(home.path + "/") {
                hostChain.append(("主目录", home))
                let rel = String(parentDir.path.dropFirst(home.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !rel.isEmpty {
                    var running = home
                    for comp in rel.split(separator: "/") {
                        running = running.appendingPathComponent(String(comp))
                        hostChain.append((String(comp), running))
                    }
                }
            } else {
                var running = URL(fileURLWithPath: "/")
                for (i, comp) in parentDir.pathComponents.enumerated() {
                    if i == 0 {
                        hostChain.append(("Macintosh HD", running))
                    } else {
                        running = running.appendingPathComponent(comp)
                        hostChain.append((comp, running))
                    }
                }
            }
            if hostChain.count > 2 {
                hostChain = Array(hostChain.suffix(2))
            }

            let internalComps = parsedArchive.internalPath
                .split(separator: "/")
                .map(String.init)
                .filter { !$0.isEmpty }
            var internalChain: [(title: String, url: URL)] = []
            var runningInternal = ""
            for comp in internalComps {
                runningInternal = runningInternal.isEmpty ? comp : "\(runningInternal)/\(comp)"
                internalChain.append((comp, ArchiveLocationURL.make(archiveURL: parsedArchive.archiveURL, internalPath: runningInternal)))
            }
            if internalChain.count > 3 {
                internalChain = Array(internalChain.suffix(3))
            }

            let archiveRootURL = ArchiveLocationURL.make(archiveURL: parsedArchive.archiveURL, internalPath: "")
            let archiveTitle = parsedArchive.archiveURL.lastPathComponent
            let isWritableArchive = ArchiveBrowseService.isWritableArchive(parsedArchive.archiveURL)
            let theme = AppState.shared.resolvedTheme
            let archiveTint = isWritableArchive ? theme.accent : theme.warning

            for item in hostChain {
                let btn = SegmentButton(title: item.title, url: item.url, isLast: false, hasSiblingMenu: false)
                btn.typographyTier = typographyTier
                btn.onClick = { [weak self] target in self?.onNavigate?(target) }
                scrollContainer.addSubview(btn)
                segmentViews.append(btn)
            }

            let archiveBtn = SegmentButton(
                title: archiveTitle,
                url: archiveRootURL,
                isLast: internalChain.isEmpty,
                hasSiblingMenu: false,
                leadingSymbol: "doc.zipper",
                leadingSymbolTint: archiveTint
            )
            archiveBtn.typographyTier = typographyTier
            archiveBtn.onClick = { [weak self] target in self?.onNavigate?(target) }
            scrollContainer.addSubview(archiveBtn)
            segmentViews.append(archiveBtn)

            for (i, item) in internalChain.enumerated() {
                let isLast = (i == internalChain.count - 1)
                let btn = SegmentButton(title: item.title, url: item.url, isLast: isLast, hasSiblingMenu: false)
                btn.typographyTier = typographyTier
                btn.onClick = { [weak self] target in self?.onNavigate?(target) }
                scrollContainer.addSubview(btn)
                segmentViews.append(btn)
            }

            readOnlyArchiveBadge.isHidden = isEditing || isWritableArchive
            writableArchiveBadge.isHidden = isEditing || !isWritableArchive
            layoutSegments()
            needsDisplay = true
            return
        }

        if !url.isFileURL {
            let btn = SegmentButton(title: url.absoluteString, url: url, isLast: true, hasSiblingMenu: false)
            btn.typographyTier = typographyTier
            btn.onClick = { [weak self] target in self?.onNavigate?(target) }
            scrollContainer.addSubview(btn)
            segmentViews.append(btn)
            layoutSegments()
            return
        }

        let std = url.standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        var chain: [(title: String, url: URL)] = []

        if std.path == home.path || std.path.hasPrefix(home.path + "/") {
            chain.append(("主目录", home))
            let rel = String(std.path.dropFirst(home.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !rel.isEmpty {
                var running = home
                for comp in rel.split(separator: "/") {
                    running = running.appendingPathComponent(String(comp))
                    chain.append((String(comp), running))
                }
            }
        } else {
            let comps = std.pathComponents
            var running = URL(fileURLWithPath: "/")
            for (i, comp) in comps.enumerated() {
                if i == 0 {
                    chain.append(("Macintosh HD", running))
                } else {
                    running = running.appendingPathComponent(comp)
                    chain.append((comp, running))
                }
            }
        }

        // 保留末尾最多 5 段显示，超出的祖先路径收纳至省略号菜单
        if chain.count > 5 {
            let dropped = chain.prefix(chain.count - 5)
            truncatedAncestors = dropped.map { AncestorItem(title: $0.title, url: $0.url) }
            chain = Array(chain.suffix(5))
        }

        for (i, item) in chain.enumerated() {
            let isLast = (i == chain.count - 1)
            let btn = SegmentButton(title: item.title, url: item.url, isLast: isLast)
            btn.typographyTier = typographyTier
            btn.onClick = { [weak self] target in self?.onNavigate?(target) }
            btn.onShowSiblings = { [weak self] target, anchor in
                self?.showSiblingMenu(for: target, anchor: anchor)
            }
            btn.onDropFiles = { [weak self] urls, dest, isCopy in
                self?.onDropURLsToDirectory?(urls, dest, isCopy)
            }
            scrollContainer.addSubview(btn)
            segmentViews.append(btn)
        }
        layoutSegments()
    }

    private func layoutSegments() {
        let rightMargin: CGFloat = 8
        var maxX = max(56, bounds.width - rightMargin)
        let activeBadge: NSTextField? =
            !readOnlyArchiveBadge.isHidden
            ? readOnlyArchiveBadge
            : (!writableArchiveBadge.isHidden ? writableArchiveBadge : nil)
        if activeBadge !== readOnlyArchiveBadge {
            readOnlyArchiveBadge.frame = .zero
        }
        if activeBadge !== writableArchiveBadge {
            writableArchiveBadge.frame = .zero
        }
        if let badge = activeBadge {
            gitStatusChip.isHidden = true
            gitStatusChip.frame = .zero
            if bounds.width >= 200 {
                let badgeFont = badge.font ?? DesignTokens.fontMicro(10)
                let textW = ceil((badge.stringValue as NSString).size(withAttributes: [.font: badgeFont]).width)
                let badgeW = max(52, textW + 14)
                let badgeH = min(20, max(16, bounds.height - 6))
                let badgeX = max(56, bounds.width - rightMargin - badgeW)
                badge.frame = NSRect(x: badgeX, y: floor((bounds.height - badgeH) / 2), width: badgeW, height: badgeH)
                maxX = max(56, badgeX - 6)
            } else {
                badge.frame = .zero
            }
        } else {
            if !isEditing, gitStatus != nil, bounds.width >= 200 {
                let maxChipW = min(148, floor((bounds.width - rightMargin) * 0.42))
                let chipW = gitStatusChip.idealWidth(maxWidth: maxChipW)
                if chipW > 0 {
                    let chipH = min(20, max(16, bounds.height - 6))
                    let chipX = max(56, bounds.width - rightMargin - chipW)
                    gitStatusChip.isHidden = false
                    gitStatusChip.frame = NSRect(x: chipX, y: floor((bounds.height - chipH) / 2), width: chipW, height: chipH)
                    maxX = max(56, chipX - 6)
                } else {
                    gitStatusChip.isHidden = true
                    gitStatusChip.frame = .zero
                }
            } else {
                gitStatusChip.isHidden = true
                gitStatusChip.frame = .zero
            }
        }
        if !isEditing, readOnlyArchiveBadge.isHidden, writableArchiveBadge.isHidden, isCurrentLocationLocalNoteEligible,
            folderNoteChip.note?.isEmpty == false, bounds.width >= 220
        {
            let maxChipW = min(180, max(0, bounds.width - 140))
            let chipW = folderNoteChip.idealWidth(maxWidth: maxChipW)
            if chipW >= 54 {
                let preferredChipH = max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(24))
                let chipH: CGFloat
                if bounds.height >= DesignTokens.minPointerTarget {
                    chipH = min(bounds.height, max(DesignTokens.minPointerTarget, min(preferredChipH, bounds.height - 2)))
                } else {
                    chipH = max(16, bounds.height)
                }
                let chipX = max(56, maxX - chipW)
                folderNoteChip.isHidden = false
                folderNoteChip.frame = NSRect(x: chipX, y: floor((bounds.height - chipH) / 2), width: chipW, height: chipH)
                maxX = max(56, chipX - 6)
            } else {
                folderNoteChip.isHidden = true
                folderNoteChip.frame = .zero
            }
        } else {
            folderNoteChip.isHidden = true
            folderNoteChip.frame = .zero
        }
        let leftPad: CGFloat = 4
        overflowAncestors.removeAll()
        guard !segmentViews.isEmpty else {
            ellipsisButton.isHidden = true
            ellipsisButton.frame = .zero
            ellipsisButton.removeFromSuperview()
            return
        }

        struct ItemMetric {
            let view: NSView
            let isIcon: Bool
            let desiredWidth: CGFloat
            let strideWidth: CGFloat
        }

        let metrics: [ItemMetric] = segmentViews.map { v in
            if v is NSImageView {
                return ItemMetric(view: v, isIcon: true, desiredWidth: 15, strideWidth: 20)
            }
            let w = max(24, ceil(v.intrinsicContentSize.width))
            return ItemMetric(view: v, isIcon: false, desiredWidth: w, strideWidth: w + 2)
        }

        let availW = max(24, maxX - leftPad)
        let ellipsisW = max(DesignTokens.minPointerTarget, ceil(ellipsisButton.intrinsicContentSize.width))
        let ellipsisStride = ellipsisW + 2
        var needsEllipsis = !truncatedAncestors.isEmpty
        let totalStride = metrics.dropLast().reduce(CGFloat(0)) { $0 + $1.strideWidth } + (metrics.last?.desiredWidth ?? 0)
        var currentW = totalStride + (needsEllipsis ? ellipsisStride : 0)

        var visibleIndices = Set(metrics.indices)
        if currentW > availW, metrics.count > 1 {
            // 优先保留首段根图标（若存在）与最右侧当前层级，从左向右折叠中间层级并收纳至省略号菜单。
            let firstDrop = metrics.first?.isIcon == true ? 1 : 0
            if metrics.count - 1 > firstDrop {
                for idx in firstDrop..<(metrics.count - 1) {
                    if currentW <= availW { break }
                    if !needsEllipsis {
                        needsEllipsis = true
                        currentW += ellipsisStride
                    }
                    visibleIndices.remove(idx)
                    currentW -= metrics[idx].strideWidth
                }
            }
        }

        var x = leftPad
        let segH = DesignTokens.minPointerTarget
        let segY = floor((bounds.height - segH) / 2)
        let orderedVisible = metrics.indices.filter { visibleIndices.contains($0) }
        var placedEllipsis = false

        func placeEllipsisIfNeeded() {
            guard needsEllipsis && !placedEllipsis else { return }
            let remaining = maxX - x
            guard remaining >= ellipsisW + 2 + DesignTokens.minPointerTarget else {
                ellipsisButton.isHidden = true
                ellipsisButton.frame = .zero
                ellipsisButton.removeFromSuperview()
                placedEllipsis = true
                return
            }
            if ellipsisButton.superview !== scrollContainer {
                scrollContainer.addSubview(ellipsisButton)
            }
            ellipsisButton.isHidden = false
            ellipsisButton.frame = NSRect(x: x, y: segY, width: ellipsisW, height: segH)
            x += ellipsisW + 2
            placedEllipsis = true
        }

        for (pos, idx) in orderedVisible.enumerated() {
            let m = metrics[idx]
            let isLast = (pos == orderedVisible.count - 1)
            if m.isIcon {
                let remaining = maxX - x
                if remaining < 16 {
                    m.view.isHidden = true
                    m.view.frame = .zero
                    visibleIndices.remove(idx)
                    continue
                }
                m.view.isHidden = false
                m.view.frame = NSRect(x: x + 2, y: (bounds.height - 15) / 2, width: 15, height: 15)
                x += 20
                placeEllipsisIfNeeded()
            } else {
                placeEllipsisIfNeeded()
                let remaining = maxX - x
                let minRequiredW = isLast ? DesignTokens.minPointerTarget : (DesignTokens.minPointerTarget * 2)
                if remaining < minRequiredW {
                    m.view.isHidden = true
                    m.view.frame = .zero
                    visibleIndices.remove(idx)
                    continue
                }
                let clampedW = min(m.desiredWidth, remaining)
                m.view.isHidden = false
                m.view.frame = NSRect(x: x, y: segY, width: clampedW, height: segH)
                x += clampedW + 2
            }
        }

        for idx in metrics.indices where !visibleIndices.contains(idx) {
            metrics[idx].view.isHidden = true
            metrics[idx].view.frame = .zero
            if let seg = metrics[idx].view as? SegmentButton {
                overflowAncestors.append(
                    AncestorItem(
                        title: seg.segmentTitle,
                        url: seg.url,
                        cloudAccountID: seg.cloudAccountID,
                        cloudFolderID: seg.cloudFolderID
                    )
                )
            }
        }

        if hiddenAncestors.isEmpty {
            ellipsisButton.isHidden = true
            ellipsisButton.frame = .zero
            ellipsisButton.removeFromSuperview()
        } else if !placedEllipsis {
            needsEllipsis = true
            placeEllipsisIfNeeded()
        }

        let visibleSegments = visibleSegmentButtonsForTesting
        var focusables: [GotooFocusableView] = []
        if !ellipsisButton.isHidden && ellipsisButton.superview === scrollContainer {
            focusables.append(ellipsisButton)
        }
        focusables.append(contentsOf: visibleSegments)
        for (idx, view) in focusables.enumerated() {
            if let seg = view as? SegmentButton {
                seg.onMoveFocus = { [weak self] delta in
                    self?.moveSegmentFocus(from: idx, delta: delta)
                }
            } else if let ellipsis = view as? EllipsisSegmentButton {
                ellipsis.onMoveFocus = { [weak self] delta in
                    self?.moveSegmentFocus(from: idx, delta: delta)
                }
            }
        }
        GotooKeyViewLoop.chain([self] + focusables)
    }

    private func moveSegmentFocus(from index: Int, delta: Int) {
        var focusables: [NSView] = []
        if !ellipsisButton.isHidden && ellipsisButton.superview === scrollContainer {
            focusables.append(ellipsisButton)
        }
        focusables.append(contentsOf: visibleSegmentButtonsForTesting)
        guard !focusables.isEmpty else { return }
        let nextIndex = (index + delta + focusables.count) % focusables.count
        window?.makeFirstResponder(focusables[nextIndex])
    }

    public func triggerEllipsisMenuForTesting() {
        showAncestorMenu(anchor: ellipsisButton)
    }

    public func triggerEllipsisDragHoverForTesting(urls: [URL], isCopy: Bool = false) {
        showAncestorDropMenu(urls: urls, isCopy: isCopy, anchor: ellipsisButton)
    }

    public func triggerSiblingMenuForTesting(for url: URL, anchor: NSView) {
        showSiblingMenu(for: url, anchor: anchor)
    }

    public func waitForPendingSiblingMenuLoad() async {
        while let task = siblingMenuTask {
            await task.value
            if siblingMenuTask == nil {
                break
            }
        }
    }

    internal var visibleSegmentFramesForTesting: [NSRect] {
        segmentViews.compactMap { ($0 as? SegmentButton).flatMap { $0.isHidden ? nil : $0.frame } }
    }

    internal var visibleChevronHitRectsForTesting: [(segmentFrame: NSRect, clickRect: NSRect, chevronRect: NSRect)] {
        segmentViews.compactMap { v in
            guard let seg = v as? SegmentButton, !seg.isHidden, !seg.chevronHitRect.isEmpty else { return nil }
            return (seg.frame, seg.segmentClickRect, seg.chevronHitRect)
        }
    }

    private func showSiblingMenu(for url: URL, anchor: NSView) {
        let parent = url.deletingLastPathComponent()
        let showHidden = AppState.shared.settings.showHiddenFiles
        siblingMenuToken &+= 1
        let token = siblingMenuToken
        siblingMenuTask?.cancel()
        siblingMenuTask = Task { @MainActor [weak self, weak anchor] in
            let result = await FileService.loadSiblingDirectoriesResultAsync(
                in: parent,
                showHidden: showHidden,
                limit: 30
            )
            guard let self else { return }
            defer {
                if self.siblingMenuToken == token {
                    self.siblingMenuTask = nil
                }
            }
            guard !Task.isCancelled,
                self.siblingMenuToken == token,
                let anchor,
                anchor.window != nil
            else {
                return
            }

            let menu = NSMenu()
            switch result {
            case .success(let siblings):
                guard !siblings.isEmpty else { return }
                for entry in siblings {
                    let item = NSMenuItem(title: entry.name, action: #selector(self.siblingPicked(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = entry.url
                    item.image = ThumbnailService.shared.immediateIcon(for: entry, size: 14)
                    if entry.url.standardizedFileURL.path == url.standardizedFileURL.path {
                        item.state = .on
                    }
                    menu.addItem(item)
                }
            case .failure(let readError):
                menu.autoenablesItems = false
                let item = NSMenuItem(
                    title: "无法加载同级目录：\(readError.shortReason)",
                    action: nil,
                    keyEquivalent: ""
                )
                item.isEnabled = false
                if let img = GotooSymbolMetrics.configuredImage(
                    readError.symbolName,
                    pointSize: 12,
                    weight: .medium,
                    accessibilityDescription: readError.title
                ) {
                    img.isTemplate = true
                    item.image = img
                }
                menu.addItem(item)
            }
            if let presenter = self.onPresentSiblingMenuForTesting {
                presenter(menu, anchor)
            } else {
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: anchor)
            }
        }
    }

    @objc private func siblingPicked(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        onNavigate?(url)
    }

    private func showAncestorMenu(anchor: NSView) {
        let ancestors = hiddenAncestors
        guard !ancestors.isEmpty else { return }
        let menu = NSMenu()
        for ancestor in ancestors {
            let item = NSMenuItem(title: ancestor.title, action: #selector(ancestorPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = AncestorMenuPayload(item: ancestor)
            item.image = menuImage(for: ancestor)
            menu.addItem(item)
        }
        if let presenter = onPresentAncestorMenuForTesting {
            presenter(menu, anchor)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: anchor)
        }
    }

    private func droppableAncestors(for urls: [URL], isCopy: Bool) -> [AncestorItem] {
        guard !urls.isEmpty else { return [] }
        return hiddenAncestors.filter { ancestor in
            guard ancestor.url.isFileURL else { return false }
            return !FileDragDrop.resolveDropOperation(urls: urls, destination: ancestor.url, forceCopy: isCopy).isEmpty
        }
    }

    private func validateAncestorDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = FileDragDrop.fileURLs(from: sender)
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        for ancestor in droppableAncestors(for: urls, isCopy: isCopy) {
            let op = FileDragDrop.resolveDropOperation(urls: urls, destination: ancestor.url, forceCopy: isCopy)
            if !op.isEmpty {
                return op
            }
        }
        return []
    }

    private func showAncestorDropMenu(urls: [URL], isCopy: Bool, anchor: NSView) {
        let targets = droppableAncestors(for: urls, isCopy: isCopy)
        guard !targets.isEmpty else { return }
        let menu = NSMenu()
        for ancestor in targets {
            let item = NSMenuItem(title: ancestor.title, action: #selector(ancestorDropPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = AncestorDropPayload(urls: urls, destination: ancestor.url, isCopy: isCopy)
            item.image = menuImage(for: ancestor)
            menu.addItem(item)
        }
        if let presenter = onPresentAncestorMenuForTesting {
            presenter(menu, anchor)
        } else {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: anchor)
        }
    }

    private func menuImage(for ancestor: AncestorItem) -> NSImage? {
        if ancestor.cloudAccountID != nil {
            let img = NSImage(systemSymbolName: "folder", accessibilityDescription: ancestor.title)
            img?.size = NSSize(width: 14, height: 14)
            return img
        }
        if ancestor.url.isFileURL {
            let icon = NSWorkspace.shared.icon(forFile: ancestor.url.path)
            icon.size = NSSize(width: 14, height: 14)
            return icon
        }
        let img = NSImage(systemSymbolName: "folder", accessibilityDescription: ancestor.title)
        img?.size = NSSize(width: 14, height: 14)
        return img
    }

    @objc private func ancestorPicked(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? AncestorMenuPayload else { return }
        let item = payload.item
        if let cloudID = item.cloudAccountID, let folderID = item.cloudFolderID, let onSelectCloudFolder {
            onSelectCloudFolder(cloudID, folderID)
        } else {
            onNavigate?(item.url)
        }
    }

    @objc private func ancestorDropPicked(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? AncestorDropPayload else { return }
        guard !FileDragDrop.resolveDropOperation(urls: payload.urls, destination: payload.destination, forceCopy: payload.isCopy).isEmpty else {
            return
        }
        onDropURLsToDirectory?(payload.urls, payload.destination, payload.isCopy)
    }
}

@MainActor
private final class AncestorMenuPayload: NSObject {
    let item: PathBarView.AncestorItem

    init(item: PathBarView.AncestorItem) {
        self.item = item
    }
}

@MainActor
private final class AncestorDropPayload: NSObject {
    let urls: [URL]
    let destination: URL
    let isCopy: Bool

    init(urls: [URL], destination: URL, isCopy: Bool) {
        self.urls = urls
        self.destination = destination
        self.isCopy = isCopy
    }
}

@MainActor
private final class EllipsisSegmentButton: GotooFocusableView, NSSpringLoadingDestination {
    private var hovered = false
    private var isDropHighlighted = false
    private var springLoadingState = SpringLoadingState<Bool>()

    var onClick: ((NSView) -> Void)?
    var onMoveFocus: ((Int) -> Void)?
    var onValidateDrag: ((NSDraggingInfo) -> NSDragOperation)?
    var onDragHoverTriggered: (([URL], Bool, NSView) -> Void)?
    var onPerformDrop: (([URL], Bool, NSView) -> Bool)?
    var typographyTier: TypographyTier = .standard

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
        toolTip = "查看隐藏的上层路径"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var focusRingCornerRadius: CGFloat { 4 }

    func cancelPendingDragHover() {
        let hadHighlight = springLoadingState.highlight != .none || springLoadingState.target != nil
        springLoadingState.exit()
        if hadHighlight {
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty && event.keyCode == 123 {
            onMoveFocus?(-1)
            return
        }
        if mods.isEmpty && event.keyCode == 124 {
            onMoveFocus?(1)
            return
        }
        super.keyDown(with: event)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onClick?(self)
        return true
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "更多上层路径" }
    override func accessibilityPerformPress() -> Bool {
        onClick?(self)
        return true
    }

    override var intrinsicContentSize: NSSize {
        let scale = DesignTokens.typography(for: typographyTier)
        let w = ("…" as NSString).size(withAttributes: [.font: scale.chromeTabRegularFont]).width
        let minTarget = DesignTokens.minPointerTarget
        let labelW = max(minTarget, ceil(w) + 12)
        return NSSize(width: labelW + 12, height: minTarget)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        onClick?(self)
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        if springLoadingState.highlight == .emphasized {
            theme.accent.withAlphaComponent(0.28).setFill()
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let p = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            p.fill()
            theme.accent.setStroke()
            p.lineWidth = 1.8
            p.stroke()
        } else if isDropHighlighted || springLoadingState.highlight != .none {
            theme.accent.withAlphaComponent(0.18).setFill()
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let p = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
            p.fill()
            theme.accent.setStroke()
            p.lineWidth = 1.2
            p.stroke()
        } else if hovered {
            theme.controlHover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        }

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let typeScale = DesignTokens.typography(for: typographyTier)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: typeScale.chromeTabRegularFont,
            .foregroundColor: theme.inkSecondary,
        ]
        let textW = max(10, bounds.width - 18)
        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            "…",
            attributes: attrs,
            in: NSRect(x: 6, y: 0, width: textW, height: bounds.height),
            isFlipped: false,
            backingScale: scale
        )
        let chevronBox = NSRect(x: bounds.width - 13, y: textMidY - bounds.height / 2, width: 10, height: bounds.height)
        GotooSymbolMetrics.drawCenteredSymbol(
            "chevron.right",
            pointSize: 8.5,
            weight: .semibold,
            tint: theme.inkTertiary,
            in: chevronBox,
            backingScale: scale,
            isFlipped: false
        )
        drawKeyboardFocusRingIfNeeded(
            in: NSRect(x: 1, y: 1, width: max(2, bounds.width - 2), height: max(2, bounds.height - 2)),
            cornerRadius: 4
        )
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = onValidateDrag?(sender) ?? []
        let nextHighlight = !op.isEmpty
        if isDropHighlighted != nextHighlight {
            isDropHighlighted = nextHighlight
            needsDisplay = true
        }
        return op
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = onValidateDrag?(sender) ?? []
        let nextHighlight = !op.isEmpty
        if isDropHighlighted != nextHighlight {
            isDropHighlighted = nextHighlight
            needsDisplay = true
        }
        return op
    }

    func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        let valid = !(onValidateDrag?(draggingInfo) ?? []).isEmpty
        let options = springLoadingState.enter(target: valid ? true : nil)
        needsDisplay = true
        return options
    }

    func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        let valid = !(onValidateDrag?(draggingInfo) ?? []).isEmpty
        let (options, targetChanged) = springLoadingState.update(target: valid ? true : nil)
        if targetChanged {
            draggingInfo.resetSpringLoading()
            needsDisplay = true
        }
        return options
    }

    func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {
        if springLoadingState.updateHighlight(draggingInfo.springLoadingHighlight) {
            needsDisplay = true
        }
    }

    func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) {
        let target = springLoadingState.activate(activated)
        needsDisplay = true
        if target == true {
            let urls = FileDragDrop.fileURLs(from: draggingInfo)
            guard !urls.isEmpty else { return }
            let isCopy = FileDragDrop.isCopyForced(info: draggingInfo)
            onDragHoverTriggered?(urls, isCopy, self)
        }
    }

    func springLoadingExited(_ draggingInfo: any NSDraggingInfo) {
        springLoadingState.exit()
        needsDisplay = true
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        cancelPendingDragHover()
        isDropHighlighted = false
        needsDisplay = true
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        cancelPendingDragHover()
        isDropHighlighted = false
        needsDisplay = true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        cancelPendingDragHover()
        isDropHighlighted = false
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        cancelPendingDragHover()
        isDropHighlighted = false
        needsDisplay = true
        let urls = FileDragDrop.fileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        return onPerformDrop?(urls, isCopy, self) ?? false
    }
}

@MainActor
internal final class SegmentButton: GotooFocusableView, NSSpringLoadingDestination {
    private let title: String
    internal let url: URL
    internal let cloudAccountID: UUID?
    internal let cloudFolderID: String?
    private let isLast: Bool
    private let hasSiblingMenu: Bool
    private let leadingSymbol: String?
    private let leadingSymbolTint: NSColor?
    private var hovered = false
    private var isDropHighlighted = false
    private var springLoadingState = SpringLoadingState<URL>()

    var onClick: ((URL) -> Void)?
    var onShowSiblings: ((URL, NSView) -> Void)?
    var onDropFiles: (([URL], URL, Bool) -> Void)?
    var onMoveFocus: ((Int) -> Void)?
    var segmentTitle: String { title }
    var typographyTier: TypographyTier = .standard

    init(
        title: String,
        url: URL,
        isLast: Bool,
        hasSiblingMenu: Bool = true,
        cloudAccountID: UUID? = nil,
        cloudFolderID: String? = nil,
        leadingSymbol: String? = nil,
        leadingSymbolTint: NSColor? = nil
    ) {
        self.title = title
        self.url = url
        self.cloudAccountID = cloudAccountID
        self.cloudFolderID = cloudFolderID
        self.isLast = isLast
        self.hasSiblingMenu = hasSiblingMenu
        self.leadingSymbol = leadingSymbol
        self.leadingSymbolTint = leadingSymbolTint
        super.init(frame: .zero)
        if url.isFileURL {
            registerForDraggedTypes([.fileURL])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var focusRingCornerRadius: CGFloat { 4 }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods.isEmpty && event.keyCode == 123 {  // Left arrow
            onMoveFocus?(-1)
            return
        }
        if mods.isEmpty && event.keyCode == 124 {  // Right arrow
            onMoveFocus?(1)
            return
        }
        super.keyDown(with: event)
    }

    override func handleKeyboardPrimaryAction() -> Bool {
        onClick?(url)
        return true
    }

    override func handleKeyboardSecondaryAction(event: NSEvent) -> Bool {
        guard !isLast && hasSiblingMenu else { return false }
        onShowSiblings?(url, self)
        return true
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { title }
    override func accessibilityPerformPress() -> Bool {
        onClick?(url)
        return true
    }

    var chevronHitRect: NSRect {
        guard !isLast && hasSiblingMenu else { return .zero }
        let hitW = DesignTokens.minPointerTarget
        return NSRect(x: max(0, bounds.width - hitW), y: 0, width: min(hitW, bounds.width), height: bounds.height)
    }

    var segmentClickRect: NSRect {
        guard !isLast && hasSiblingMenu else { return bounds }
        return NSRect(x: 0, y: 0, width: max(0, bounds.width - chevronHitRect.width), height: bounds.height)
    }

    override var intrinsicContentSize: NSSize {
        let scale = DesignTokens.typography(for: typographyTier)
        let font = isLast ? scale.chromeTabMediumFont : scale.chromeTabRegularFont
        let w = (title as NSString).size(withAttributes: [.font: font]).width
        let minTarget = DesignTokens.minPointerTarget
        let leadingW: CGFloat = leadingSymbol != nil ? 17 : 0
        let labelW = max(minTarget, ceil(w) + 12 + leadingW)
        let trailingW: CGFloat = isLast ? 0 : (hasSiblingMenu ? minTarget : 14)
        return NSSize(width: min(192, labelW + trailingW), height: minTarget)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        let pt = convert(event.locationInWindow, from: nil)
        if !isLast && hasSiblingMenu && chevronHitRect.contains(pt) {
            onShowSiblings?(url, self)
        } else {
            onClick?(url)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let trailingReserve: CGFloat = isLast ? 12 : (hasSiblingMenu ? DesignTokens.minPointerTarget + 6 : 22)
        let textW = max(10, bounds.width - trailingReserve)
        if springLoadingState.highlight == .emphasized {
            theme.accent.withAlphaComponent(0.28).setFill()
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let p = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            p.fill()
            theme.accent.setStroke()
            p.lineWidth = 1.8
            p.stroke()
        } else if isDropHighlighted || springLoadingState.highlight != .none {
            theme.accent.withAlphaComponent(0.18).setFill()
            let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let p = NSBezierPath(roundedRect: rect, xRadius: DesignTokens.radiusMicro, yRadius: DesignTokens.radiusMicro)
            p.fill()
            theme.accent.setStroke()
            p.lineWidth = 1.2
            p.stroke()
        } else if hovered {
            theme.controlHover.setFill()
            let pillRect = (isLast || !hasSiblingMenu) ? bounds : segmentClickRect
            NSBezierPath(
                roundedRect: NSRect(x: pillRect.minX, y: 0, width: max(12, pillRect.width), height: bounds.height),
                xRadius: DesignTokens.radiusMicro,
                yRadius: DesignTokens.radiusMicro
            ).fill()
        }

        let scale = max(1.0, window?.backingScaleFactor ?? 2.0)
        let typeScale = DesignTokens.typography(for: typographyTier)
        let font = isLast ? typeScale.chromeTabMediumFont : typeScale.chromeTabRegularFont
        let color = isLast ? theme.inkPrimary : theme.inkSecondary
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let leadingReserve: CGFloat = leadingSymbol != nil ? 17 : 0
        let textMidY = GotooTextMetrics.drawOpticallyCenteredText(
            title,
            attributes: attrs,
            in: NSRect(x: 6 + leadingReserve, y: 0, width: max(10, textW - leadingReserve), height: bounds.height),
            isFlipped: false,
            backingScale: scale
        )
        if let leadingSymbol {
            let iconBox = NSRect(x: 6, y: textMidY - bounds.height / 2, width: 13, height: bounds.height)
            GotooSymbolMetrics.drawCenteredSymbol(
                leadingSymbol,
                pointSize: 11,
                weight: .medium,
                tint: leadingSymbolTint ?? color,
                in: iconBox,
                backingScale: scale,
                isFlipped: false
            )
        }

        if !isLast {
            let chevronBox =
                hasSiblingMenu
                ? NSRect(x: chevronHitRect.minX, y: textMidY - bounds.height / 2, width: chevronHitRect.width, height: bounds.height)
                : NSRect(x: bounds.width - 13, y: textMidY - bounds.height / 2, width: 10, height: bounds.height)
            GotooSymbolMetrics.drawCenteredSymbol(
                "chevron.right",
                pointSize: 8.5,
                weight: .semibold,
                tint: theme.inkTertiary,
                in: chevronBox,
                backingScale: scale,
                isFlipped: false
            )
        }

        let focusW = (isLast || !hasSiblingMenu) ? bounds.width : max(12, bounds.width - 12)
        drawKeyboardFocusRingIfNeeded(
            in: NSRect(x: 1, y: 1, width: max(2, focusW - 2), height: max(2, bounds.height - 2)),
            cornerRadius: 4
        )
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        validateSegmentDrop(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        validateSegmentDrop(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        springLoadingState.exit()
        isDropHighlighted = false
        needsDisplay = true
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        springLoadingState.exit()
        isDropHighlighted = false
        needsDisplay = true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        springLoadingState.exit()
        isDropHighlighted = false
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        springLoadingState.exit()
        isDropHighlighted = false
        needsDisplay = true
        let urls = FileDragDrop.fileURLs(from: sender)
        guard url.isFileURL, !urls.isEmpty else { return false }
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        guard !FileDragDrop.resolveDropOperation(urls: urls, destination: url, forceCopy: isCopy).isEmpty else {
            return false
        }
        onDropFiles?(urls, url, isCopy)
        return true
    }

    func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        let target = springLoadingTargetURL(for: draggingInfo)
        let options = springLoadingState.enter(target: target)
        needsDisplay = true
        return options
    }

    func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions {
        let target = springLoadingTargetURL(for: draggingInfo)
        let (options, targetChanged) = springLoadingState.update(target: target)
        if targetChanged {
            draggingInfo.resetSpringLoading()
            needsDisplay = true
        }
        return options
    }

    func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {
        if springLoadingState.updateHighlight(draggingInfo.springLoadingHighlight) {
            needsDisplay = true
        }
    }

    func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) {
        let target = springLoadingState.activate(activated)
        needsDisplay = true
        if let target {
            onClick?(target)
        }
    }

    func springLoadingExited(_ draggingInfo: any NSDraggingInfo) {
        springLoadingState.exit()
        needsDisplay = true
    }

    private func springLoadingTargetURL(for sender: NSDraggingInfo) -> URL? {
        guard !isLast, url.isFileURL else { return nil }
        let urls = FileDragDrop.fileURLs(from: sender)
        guard !urls.isEmpty else { return nil }
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        let op = FileDragDrop.resolveDropOperation(urls: urls, destination: url, forceCopy: isCopy)
        return op.isEmpty ? nil : url
    }

    private func validateSegmentDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard url.isFileURL else { return [] }
        let urls = FileDragDrop.fileURLs(from: sender)
        let isCopy = FileDragDrop.isCopyForced(info: sender)
        let op = FileDragDrop.resolveDropOperation(urls: urls, destination: url, forceCopy: isCopy)
        let nextHighlight = !op.isEmpty
        if isDropHighlighted != nextHighlight {
            isDropHighlighted = nextHighlight
            needsDisplay = true
        }
        return op
    }
}
