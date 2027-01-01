import AppKit
import os
import UniformTypeIdentifiers

/// Live streaming remote protocol transcript window (Window > Protocol Transcript),
/// supporting protocol and host filters, live text search, Pause/Resume, Clear, Copy, and Export.
@MainActor
public final class ProtocolTranscriptWindowController: GotooAccessibleWindowController, NSWindowDelegate, GotooThemeable, TextScaleResponsive {

    private let store: ProtocolTranscriptStore
    private let coalescingInterval: Duration
    private let announcementService: AccessibilityAnnouncementService
    private var observerToken: UUID?
    private let refreshPendingLock = OSAllocatedUnfairLock(initialState: false)
    private var pendingRefreshTask: Task<Void, Never>?

    private let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    internal private(set) var refreshCountForTesting: Int = 0
    internal var isSubscribedToStoreForTesting: Bool { observerToken != nil }
    internal var transcriptStringForTesting: String { transcriptTextView.string }
    internal var toolbarViewForTesting: NSView { toolbarView }
    internal var statusBarViewForTesting: NSView { statusBarView }
    internal var statusLabelForTesting: NSTextField { statusLabel }
    internal var transcriptScrollViewForTesting: NSScrollView { transcriptScrollView }
    internal var transcriptTextViewForTesting: NSTextView { transcriptTextView }

    public private(set) var selectedProtocol: ProtocolTranscriptProtocol?
    public private(set) var selectedHost: String?
    public private(set) var searchQuery: String = ""
    public private(set) var isPaused: Bool = false
    private var frozenEntries: [ProtocolTranscriptEntry] = []
    private var hostOptions: [String] = []

    private let toolbarView = NSView(frame: .zero)
    private let toolbarDivider = NSBox(frame: .zero)
    public let protocolPopUp = GotooPopUpButton(frame: .zero)
    public let hostPopUp = GotooPopUpButton(frame: .zero)
    public let searchField = GotooCapsuleSearchField(frame: .zero)
    public let pauseButton: GotooPillButton
    public let clearButton: GotooPillButton
    public let copyButton: GotooPillButton
    public let exportButton: GotooPillButton

    private let transcriptScrollView = NSScrollView(frame: .zero)
    private let transcriptTextView = NSTextView(frame: .zero)
    private let statusBarView = NSView(frame: .zero)
    private let statusDivider = NSBox(frame: .zero)
    private let statusLabel = NSTextField.gotooOpticallyCenteredLabel("", alignment: .left)

    public init(
        store: ProtocolTranscriptStore = .shared,
        coalescingInterval: Duration = .milliseconds(100),
        announcementService: AccessibilityAnnouncementService = .shared
    ) {
        self.store = store
        self.coalescingInterval = coalescingInterval
        self.announcementService = announcementService
        self.pauseButton = GotooPillButton(
            title: GotooL10n.text("transcript.button.pause", defaultValue: "Pause"),
            symbol: "pause.fill",
            style: .neutral,
            tooltip: GotooL10n.text("transcript.button.pauseTooltip", defaultValue: "Pause live streaming")
        )
        self.clearButton = GotooPillButton(
            title: GotooL10n.text("transcript.button.clear", defaultValue: "Clear"),
            symbol: "trash",
            style: .neutral,
            tooltip: GotooL10n.text("transcript.button.clearTooltip", defaultValue: "Clear transcript buffer")
        )
        self.copyButton = GotooPillButton(
            title: GotooL10n.text("transcript.button.copy", defaultValue: "Copy"),
            symbol: "doc.on.doc",
            style: .neutral,
            tooltip: GotooL10n.text("transcript.button.copyTooltip", defaultValue: "Copy filtered transcript to clipboard")
        )
        self.exportButton = GotooPillButton(
            title: GotooL10n.text("transcript.button.export", defaultValue: "Export…"),
            symbol: "square.and.arrow.up",
            style: .accent,
            tooltip: GotooL10n.text("transcript.button.exportTooltip", defaultValue: "Export redacted transcript to a text file")
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 500),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = GotooL10n.text("transcript.window.title", defaultValue: "Protocol Transcript")
        window.minSize = NSSize(width: 640, height: 340)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        buildUI()
        applyTextScale()
        applyTheme()
        registerForThemeUpdates()
        refreshLiveTranscript(scrollToBottom: true)
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        pendingRefreshTask?.cancel()
        if let token = observerToken {
            store.removeObserver(token)
        }
    }

    public override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        subscribeToStore()
        if !isPaused {
            refreshLiveTranscript(scrollToBottom: true)
        }
    }

    public override func keyViewLoopRoots() -> [NSView] {
        [protocolPopUp, hostPopUp, searchField, pauseButton, clearButton, copyButton, exportButton, transcriptTextView]
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        searchField.textField
    }

    public func applyInitialFilter(protocolKind: ProtocolTranscriptProtocol? = nil, host: String? = nil) {
        selectedProtocol = protocolKind
        selectedHost = (host?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? host : nil
        let snapshot = isPaused ? frozenEntries : store.allEntries()
        syncFilterPopUps(from: snapshot)
        reloadTranscript(scrollToBottom: true, snapshot: snapshot)
    }

    public func togglePause() {
        isPaused.toggle()
        pauseButton.isToggledOn = isPaused
        if isPaused {
            frozenEntries = store.allEntries()
            pauseButton.toolTip = GotooL10n.text("transcript.button.resumeTooltip", defaultValue: "Resume live streaming")
            reloadTranscript(scrollToBottom: false, snapshot: frozenEntries)
            announcementService.announce(
                GotooL10n.text("transcript.a11y.announcePaused", defaultValue: "Protocol transcript paused."),
                priority: .medium,
                channel: .protocolTranscript,
                element: window
            )
        } else {
            frozenEntries = []
            pauseButton.toolTip = GotooL10n.text("transcript.button.pauseTooltip", defaultValue: "Pause live streaming")
            refreshLiveTranscript(scrollToBottom: true)
            announcementService.announce(
                GotooL10n.text("transcript.a11y.announceResumed", defaultValue: "Protocol transcript resumed."),
                priority: .medium,
                channel: .protocolTranscript,
                element: window
            )
        }
    }

    public func filteredEntries() -> [ProtocolTranscriptEntry] {
        let source = isPaused ? frozenEntries : store.allEntries()
        return filterEntries(source)
    }

    private func filterEntries(_ source: [ProtocolTranscriptEntry]) -> [ProtocolTranscriptEntry] {
        let normalizedHost = selectedHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let normalizedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return source.filter { entry in
            if let selectedProtocol, entry.protocolKind != selectedProtocol {
                return false
            }
            if !normalizedHost.isEmpty, entry.host.lowercased() != normalizedHost {
                return false
            }
            if !normalizedQuery.isEmpty {
                let matchesMessage = entry.message.lowercased().contains(normalizedQuery)
                let matchesHost = entry.host.lowercased().contains(normalizedQuery)
                let matchesProto = entry.protocolKind.displayName.lowercased().contains(normalizedQuery)
                if !matchesMessage && !matchesHost && !matchesProto {
                    return false
                }
            }
            return true
        }
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        toolbarView.autoresizingMask = [.width, .minYMargin]
        content.addSubview(toolbarView)

        toolbarDivider.boxType = .separator
        toolbarDivider.autoresizingMask = [.width, .minYMargin]
        content.addSubview(toolbarDivider)

        protocolPopUp.setAccessibilityLabel(
            GotooL10n.text("transcript.a11y.protocolFilter", defaultValue: "Filter by protocol")
        )
        protocolPopUp.onSelect = { [weak self] idx, _ in
            guard let self else { return }
            if idx <= 0 {
                self.selectedProtocol = nil
            } else {
                let cases = ProtocolTranscriptProtocol.allCases
                self.selectedProtocol = cases[safe: idx - 1]
            }
            self.reloadTranscript(scrollToBottom: !self.isPaused)
        }
        toolbarView.addSubview(protocolPopUp)

        hostPopUp.setAccessibilityLabel(
            GotooL10n.text("transcript.a11y.hostFilter", defaultValue: "Filter by host")
        )
        hostPopUp.onSelect = { [weak self] idx, _ in
            guard let self else { return }
            if idx <= 0 {
                self.selectedHost = nil
            } else {
                self.selectedHost = self.hostOptions[safe: idx - 1]
            }
            self.reloadTranscript(scrollToBottom: !self.isPaused)
        }
        toolbarView.addSubview(hostPopUp)

        searchField.textField.setAccessibilityLabel(
            GotooL10n.text("transcript.a11y.searchField", defaultValue: "Filter protocol transcript")
        )
        searchField.placeholderString = GotooL10n.text("transcript.search.placeholder", defaultValue: "Filter commands, responses, or hosts…")
        searchField.onTextChanged = { [weak self] text in
            guard let self else { return }
            let wasEmpty = self.searchQuery.isEmpty
            self.searchQuery = text
            if wasEmpty != text.isEmpty {
                self.rebuildKeyViewLoop()
            }
            self.reloadTranscript(scrollToBottom: false)
        }
        toolbarView.addSubview(searchField)

        pauseButton.isToggleable = true
        pauseButton.target = self
        pauseButton.action = #selector(pauseClicked)
        toolbarView.addSubview(pauseButton)

        clearButton.target = self
        clearButton.action = #selector(clearClicked)
        toolbarView.addSubview(clearButton)

        copyButton.target = self
        copyButton.action = #selector(copyClicked)
        toolbarView.addSubview(copyButton)

        exportButton.target = self
        exportButton.action = #selector(exportClicked)
        toolbarView.addSubview(exportButton)

        transcriptTextView.isEditable = false
        transcriptTextView.isSelectable = true
        transcriptTextView.isRichText = true
        transcriptTextView.drawsBackground = false
        transcriptTextView.textContainerInset = NSSize(width: 12, height: 10)
        transcriptTextView.isHorizontallyResizable = false
        transcriptTextView.isVerticallyResizable = true
        transcriptTextView.autoresizingMask = [.width]
        transcriptTextView.textContainer?.widthTracksTextView = true
        transcriptTextView.setAccessibilityLabel(
            GotooL10n.text("transcript.a11y.transcriptLog", defaultValue: "Protocol transcript log")
        )

        transcriptScrollView.drawsBackground = false
        transcriptScrollView.hasVerticalScroller = true
        transcriptScrollView.autohidesScrollers = true
        transcriptScrollView.documentView = transcriptTextView
        transcriptScrollView.autoresizingMask = [.width, .height]
        content.addSubview(transcriptScrollView)

        statusDivider.boxType = .separator
        statusDivider.autoresizingMask = [.width, .maxYMargin]
        content.addSubview(statusDivider)

        statusBarView.autoresizingMask = [.width, .maxYMargin]
        statusBarView.addSubview(statusLabel)
        content.addSubview(statusBarView)

        syncFilterPopUps(from: [])
        layoutSubviews()
    }

    private func layoutSubviews() {
        guard let content = window?.contentView else { return }
        let width = content.bounds.width
        let height = content.bounds.height
        let padX: CGFloat = 12
        let padY: CGFloat = 8
        let gap: CGFloat = 8
        let rowGap: CGFloat = 8
        let availW = max(0, width - padX * 2)

        let desiredProtoW = DesignTokens.scaledDimension(108)
        let desiredHostW = DesignTokens.scaledDimension(148)
        let minSingleRowSearchW = DesignTokens.scaledDimension(120)

        let pauseSize = pauseButton.intrinsicContentSize
        let clearSize = clearButton.intrinsicContentSize
        let copySize = copyButton.intrinsicContentSize
        let exportSize = exportButton.intrinsicContentSize

        let buttons: [(GotooPillButton, CGFloat)] = [
            (pauseButton, pauseSize.width),
            (clearButton, clearSize.width),
            (copyButton, copySize.width),
            (exportButton, exportSize.width),
        ]
        let buttonsNaturalW = buttons.reduce(CGFloat(0)) { $0 + $1.1 } + gap * CGFloat(buttons.count - 1)
        let singleRowMinW = desiredProtoW + gap + desiredHostW + gap + minSingleRowSearchW + gap + buttonsNaturalW

        let row1H = max(
            protocolPopUp.intrinsicContentSize.height,
            hostPopUp.intrinsicContentSize.height,
            searchField.intrinsicContentSize.height
        )
        let row2H = max(
            pauseSize.height,
            clearSize.height,
            copySize.height,
            exportSize.height
        )

        let toolbarHeight: CGFloat
        if singleRowMinW <= availW {
            let controlH = max(row1H, row2H)
            toolbarHeight = padY * 2 + controlH
            let controlY = padY

            protocolPopUp.frame = NSRect(x: padX, y: controlY, width: desiredProtoW, height: controlH)
            hostPopUp.frame = NSRect(x: protocolPopUp.frame.maxX + gap, y: controlY, width: desiredHostW, height: controlH)

            let searchX = hostPopUp.frame.maxX + gap
            let searchW = max(minSingleRowSearchW, width - padX - buttonsNaturalW - gap - searchX)
            searchField.frame = NSRect(x: searchX, y: controlY, width: searchW, height: controlH)

            var rx = width - padX
            for (button, btnW) in buttons.reversed() {
                rx -= btnW
                button.frame = NSRect(x: rx, y: controlY, width: btnW, height: controlH)
                rx -= gap
            }
        } else {
            toolbarHeight = padY * 2 + row1H + rowGap + row2H
            let row2Y = padY
            let row1Y = padY + row2H + rowGap

            let minWrappedSearchW = min(DesignTokens.scaledDimension(120), max(80, floor(availW * 0.25)))
            let maxPopUpsW = max(0, availW - gap * 2 - minWrappedSearchW)
            let desiredPopUpsW = desiredProtoW + desiredHostW
            let protoW: CGFloat
            let hostW: CGFloat
            if desiredPopUpsW > maxPopUpsW, desiredPopUpsW > 0 {
                let scale = maxPopUpsW / desiredPopUpsW
                protoW = floor(desiredProtoW * scale)
                hostW = floor(desiredHostW * scale)
            } else {
                protoW = desiredProtoW
                hostW = desiredHostW
            }

            protocolPopUp.frame = NSRect(x: padX, y: row1Y, width: protoW, height: row1H)
            hostPopUp.frame = NSRect(x: protocolPopUp.frame.maxX + gap, y: row1Y, width: hostW, height: row1H)
            let searchX = hostPopUp.frame.maxX + gap
            let searchW = max(0, width - padX - searchX)
            searchField.frame = NSRect(x: searchX, y: row1Y, width: searchW, height: row1H)

            let buttonGapsW = gap * CGFloat(buttons.count - 1)
            let buttonsNaturalSum = buttons.reduce(CGFloat(0)) { $0 + $1.1 }
            let buttonScale: CGFloat
            if buttonsNaturalSum + buttonGapsW > availW, buttonsNaturalSum > 0 {
                buttonScale = max(0, (availW - buttonGapsW) / buttonsNaturalSum)
            } else {
                buttonScale = 1.0
            }

            var rx = width - padX
            for (button, naturalW) in buttons.reversed() {
                let btnW = buttonScale < 1.0 ? floor(naturalW * buttonScale) : naturalW
                rx -= btnW
                button.frame = NSRect(x: rx, y: row2Y, width: btnW, height: row2H)
                rx -= gap
            }
        }

        toolbarView.frame = NSRect(x: 0, y: height - toolbarHeight, width: width, height: toolbarHeight)
        toolbarDivider.frame = NSRect(x: 0, y: height - toolbarHeight - 1, width: width, height: 1)

        let statusFont = statusLabel.font ?? DesignTokens.fontSmall(11)
        let statusLineH = max(
            ceil(statusLabel.intrinsicContentSize.height),
            ceil(statusFont.ascender - statusFont.descender)
        )
        let statusHeight = max(28, statusLineH + 12)

        statusBarView.frame = NSRect(x: 0, y: 0, width: width, height: statusHeight)
        statusDivider.frame = NSRect(x: 0, y: statusHeight, width: width, height: 1)
        statusLabel.frame = NSRect(x: padX, y: 0, width: max(120, width - padX * 2), height: statusHeight)

        let scrollY = statusHeight + 1
        let scrollH = max(0, height - toolbarHeight - 1 - scrollY)
        transcriptScrollView.frame = NSRect(x: 0, y: scrollY, width: width, height: scrollH)
    }

    public func windowDidResize(_ notification: Notification) {
        layoutSubviews()
    }

    public func windowWillClose(_ notification: Notification) {
        unsubscribeFromStore()
    }

    private func subscribeToStore() {
        guard observerToken == nil else { return }
        let pendingLock = refreshPendingLock
        observerToken = store.addObserver { [weak self] _ in
            let shouldSchedule = pendingLock.withLock { isPending -> Bool in
                if isPending { return false }
                isPending = true
                return true
            }
            guard shouldSchedule else { return }
            Task { @MainActor [weak self] in
                guard let self else {
                    pendingLock.withLock { $0 = false }
                    return
                }
                self.beginCoalescedRefreshIfNeeded()
            }
        }
    }

    private func unsubscribeFromStore() {
        if let token = observerToken {
            store.removeObserver(token)
            observerToken = nil
        }
        pendingRefreshTask?.cancel()
        pendingRefreshTask = nil
        refreshPendingLock.withLock { $0 = false }
    }

    private func beginCoalescedRefreshIfNeeded() {
        guard observerToken != nil, !isPaused, window?.isVisible == true else {
            refreshPendingLock.withLock { $0 = false }
            return
        }
        pendingRefreshTask?.cancel()
        let interval = coalescingInterval
        pendingRefreshTask = Task { @MainActor [weak self] in
            if interval > .zero {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
            }
            guard let self else { return }
            self.pendingRefreshTask = nil
            self.refreshPendingLock.withLock { $0 = false }
            guard !Task.isCancelled,
                self.observerToken != nil,
                !self.isPaused,
                self.window?.isVisible == true
            else {
                return
            }
            self.refreshLiveTranscript(scrollToBottom: true)
        }
    }

    private func refreshLiveTranscript(scrollToBottom: Bool) {
        let snapshot = store.allEntries()
        syncFilterPopUps(from: snapshot)
        reloadTranscript(scrollToBottom: scrollToBottom, snapshot: snapshot)
    }

    private static func distinctHosts(from entries: [ProtocolTranscriptEntry]) -> [String] {
        var seen: Set<String> = []
        var hosts: [String] = []
        for entry in entries {
            guard !entry.host.isEmpty else { continue }
            let key = entry.host.lowercased()
            if seen.insert(key).inserted {
                hosts.append(entry.host)
            }
        }
        return hosts.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func syncFilterPopUps(from entries: [ProtocolTranscriptEntry]) {
        var protoTitles = [GotooL10n.text("transcript.filter.allProtocols", defaultValue: "All Protocols")]
        protoTitles.append(contentsOf: ProtocolTranscriptProtocol.allCases.map(\.displayName))
        let protoIndex: Int
        if let selectedProtocol, let idx = ProtocolTranscriptProtocol.allCases.firstIndex(of: selectedProtocol) {
            protoIndex = idx + 1
        } else {
            protoIndex = 0
        }
        if protocolPopUp.items != protoTitles || protocolPopUp.selectedIndex != protoIndex {
            protocolPopUp.setItems(protoTitles, selectedIndex: protoIndex)
        }

        var hosts = Self.distinctHosts(from: entries)
        if let selectedHost, !selectedHost.isEmpty, !hosts.contains(where: { $0.caseInsensitiveCompare(selectedHost) == .orderedSame }) {
            hosts.append(selectedHost)
            hosts.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        hostOptions = hosts
        var hostTitles = [GotooL10n.text("transcript.filter.allHosts", defaultValue: "All Hosts")]
        hostTitles.append(contentsOf: hosts)
        let hostIndex: Int
        if let selectedHost, let idx = hosts.firstIndex(where: { $0.caseInsensitiveCompare(selectedHost) == .orderedSame }) {
            hostIndex = idx + 1
        } else {
            hostIndex = 0
        }
        if hostPopUp.items != hostTitles || hostPopUp.selectedIndex != hostIndex {
            hostPopUp.setItems(hostTitles, selectedIndex: hostIndex)
        }
    }

    public func reloadTranscript(scrollToBottom: Bool) {
        reloadTranscript(scrollToBottom: scrollToBottom, snapshot: nil)
    }

    private func reloadTranscript(scrollToBottom: Bool, snapshot: [ProtocolTranscriptEntry]?) {
        let theme = AppState.shared.resolvedTheme
        let sourceEntries = isPaused ? frozenEntries : (snapshot ?? store.allEntries())
        let entries = filterEntries(sourceEntries)
        let attributed = buildAttributedTranscript(entries: entries, theme: theme)
        transcriptTextView.textStorage?.setAttributedString(attributed)
        refreshCountForTesting += 1
        if scrollToBottom, !entries.isEmpty {
            transcriptTextView.scrollToEndOfDocument(nil)
        }

        let total = sourceEntries.count
        if isPaused {
            statusLabel.stringValue = String(
                format: GotooL10n.text(
                    "transcript.status.pausedFormat",
                    defaultValue: "Paused · Showing %lld of %lld redacted entries (buffer cap %lld)"
                ),
                Int64(entries.count),
                Int64(total),
                Int64(store.capacity)
            )
        } else {
            statusLabel.stringValue = String(
                format: GotooL10n.text(
                    "transcript.status.liveFormat",
                    defaultValue: "Live · Showing %lld of %lld redacted entries (buffer cap %lld)"
                ),
                Int64(entries.count),
                Int64(total),
                Int64(store.capacity)
            )
        }
    }

    private func buildAttributedTranscript(entries: [ProtocolTranscriptEntry], theme: ResolvedTheme) -> NSAttributedString {
        let monoFont = DesignTokens.fontMonospace(11.5)
        let boldMonoFont = DesignTokens.fontMonospace(11.5, weight: .semibold)
        if entries.isEmpty {
            let emptyText = GotooL10n.text(
                "transcript.emptyState",
                defaultValue: "No protocol activity recorded yet. Connect or browse via SFTP, SSH, FTP, WebDAV, or Cloud to see live sanitized entries."
            )
            return NSAttributedString(
                string: emptyText,
                attributes: [
                    .font: DesignTokens.fontBody(12),
                    .foregroundColor: theme.inkTertiary,
                ]
            )
        }

        let newline = NSAttributedString(string: "\n")
        let timestampAttrs: [NSAttributedString.Key: Any] = [
            .font: monoFont,
            .foregroundColor: theme.inkTertiary,
        ]
        let hostAttrs: [NSAttributedString.Key: Any] = [
            .font: monoFont,
            .foregroundColor: theme.inkSecondary,
        ]
        let sftpSSHBadgeAttrs: [NSAttributedString.Key: Any] = [
            .font: boldMonoFont,
            .foregroundColor: theme.accent,
        ]
        let ftpBadgeAttrs: [NSAttributedString.Key: Any] = [
            .font: boldMonoFont,
            .foregroundColor: theme.warning,
        ]
        let webdavBadgeAttrs: [NSAttributedString.Key: Any] = [
            .font: boldMonoFont,
            .foregroundColor: theme.success,
        ]
        let cloudBadgeAttrs: [NSAttributedString.Key: Any] = [
            .font: boldMonoFont,
            .foregroundColor: theme.inkPrimary,
        ]
        let commandDirAttrs: [NSAttributedString.Key: Any] = [
            .font: boldMonoFont,
            .foregroundColor: theme.accent,
        ]
        let responseDirAttrs: [NSAttributedString.Key: Any] = [
            .font: boldMonoFont,
            .foregroundColor: theme.success,
        ]
        let statusDirAttrs: [NSAttributedString.Key: Any] = [
            .font: boldMonoFont,
            .foregroundColor: theme.inkSecondary,
        ]
        let errorDirAttrs: [NSAttributedString.Key: Any] = [
            .font: boldMonoFont,
            .foregroundColor: theme.danger,
        ]
        let normalMessageAttrs: [NSAttributedString.Key: Any] = [
            .font: monoFont,
            .foregroundColor: theme.inkPrimary,
        ]
        let errorMessageAttrs: [NSAttributedString.Key: Any] = [
            .font: monoFont,
            .foregroundColor: theme.danger,
        ]

        let result = NSMutableAttributedString()
        result.beginEditing()
        for (index, entry) in entries.enumerated() {
            if index > 0 {
                result.append(newline)
            }
            let ts = timestampFormatter.string(from: entry.timestamp)
            result.append(NSAttributedString(string: "[\(ts)] ", attributes: timestampAttrs))

            let protoAttrs: [NSAttributedString.Key: Any]
            switch entry.protocolKind {
            case .sftp, .ssh:
                protoAttrs = sftpSSHBadgeAttrs
            case .ftp:
                protoAttrs = ftpBadgeAttrs
            case .webdav:
                protoAttrs = webdavBadgeAttrs
            case .s3:
                protoAttrs = ftpBadgeAttrs
            case .cloud:
                protoAttrs = cloudBadgeAttrs
            }
            result.append(NSAttributedString(string: "[\(entry.protocolKind.displayName)] ", attributes: protoAttrs))

            if !entry.host.isEmpty {
                result.append(NSAttributedString(string: "[\(entry.host)] ", attributes: hostAttrs))
            }

            let dirAttrs: [NSAttributedString.Key: Any]
            switch entry.direction {
            case .command:
                dirAttrs = commandDirAttrs
            case .response:
                dirAttrs = responseDirAttrs
            case .status:
                dirAttrs = statusDirAttrs
            case .error:
                dirAttrs = errorDirAttrs
            }
            result.append(NSAttributedString(string: "\(entry.direction.badgePrefix) ", attributes: dirAttrs))
            result.append(
                NSAttributedString(
                    string: entry.message,
                    attributes: entry.direction == .error ? errorMessageAttrs : normalMessageAttrs
                )
            )
        }
        result.endEditing()
        return result
    }

    @objc private func pauseClicked() {
        togglePause()
    }

    @objc private func clearClicked() {
        store.clear()
        if isPaused {
            frozenEntries = []
        }
        syncFilterPopUps(from: [])
        reloadTranscript(scrollToBottom: false, snapshot: [])
        announcementService.announce(
            GotooL10n.text("transcript.a11y.announceCleared", defaultValue: "Protocol transcript cleared."),
            priority: .medium,
            channel: .protocolTranscript,
            element: window
        )
    }

    @objc private func copyClicked() {
        let text = store.formattedTranscriptText(entries: filteredEntries())
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let message = GotooL10n.text(
            "transcript.status.copied",
            defaultValue: "Copied redacted transcript to clipboard."
        )
        statusLabel.stringValue = message
        announcementService.announce(
            message,
            priority: .medium,
            channel: .protocolTranscript,
            element: window
        )
    }

    @objc private func exportClicked() {
        let panel = NSSavePanel()
        panel.title = GotooL10n.text("transcript.exportPanel.title", defaultValue: "Export Protocol Transcript")
        panel.nameFieldStringValue = "gotoo-protocol-transcript.log"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        let contentToExport = store.formattedTranscriptText(entries: filteredEntries())
        Task { @MainActor [weak self] in
            guard let self, let destinationURL = await WindowSheetCoordinator.presentSavePanel(panel, in: self.window) else { return }
            self.exportTranscriptContent(contentToExport, to: destinationURL)
        }
    }

    internal func triggerClearForTesting() {
        clearClicked()
    }

    internal func triggerCopyForTesting() {
        copyClicked()
    }

    internal func exportTranscriptForTesting(to destinationURL: URL) {
        let contentToExport = store.formattedTranscriptText(entries: filteredEntries())
        exportTranscriptContent(contentToExport, to: destinationURL)
    }

    private func exportTranscriptContent(_ contentToExport: String, to destinationURL: URL) {
        do {
            try contentToExport.write(to: destinationURL, atomically: true, encoding: .utf8)
            let message = String(
                format: GotooL10n.text("transcript.status.exportedFormat", defaultValue: "Exported transcript to %@"),
                destinationURL.lastPathComponent
            )
            statusLabel.stringValue = message
            announcementService.announce(
                message,
                priority: .medium,
                channel: .protocolTranscript,
                element: window
            )
        } catch {
            let message = error.localizedDescription
            statusLabel.stringValue = message
            announcementService.announce(
                message,
                priority: .high,
                channel: .protocolTranscript,
                element: window
            )
        }
    }

    public func applyTextScale() {
        protocolPopUp.applyTextScale()
        hostPopUp.applyTextScale()
        searchField.applyTextScale()
        pauseButton.font = DesignTokens.fontSmall(12)
        clearButton.font = DesignTokens.fontSmall(12)
        copyButton.font = DesignTokens.fontSmall(12)
        exportButton.font = DesignTokens.fontSmall(12)
        statusLabel.font = DesignTokens.fontSmall(11)
        reloadTranscript(scrollToBottom: false)
        layoutSubviews()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        window?.appearance = theme.appearance
        window?.backgroundColor = theme.windowBackground
        toolbarView.wantsLayer = true
        toolbarView.layer?.backgroundColor = theme.toolbarBackground.cgColor
        statusBarView.wantsLayer = true
        statusBarView.layer?.backgroundColor = theme.statusBarBackground.cgColor
        statusLabel.textColor = theme.inkSecondary
        transcriptScrollView.wantsLayer = true
        transcriptScrollView.layer?.backgroundColor = theme.canvasBackground.cgColor

        protocolPopUp.applyTheme()
        hostPopUp.applyTheme()
        searchField.applyTheme()
        pauseButton.applyTheme()
        clearButton.applyTheme()
        copyButton.applyTheme()
        exportButton.applyTheme()
        reloadTranscript(scrollToBottom: false)
    }
}
