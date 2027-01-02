import AppKit
import Foundation

/// Reusable pure-AppKit paged hex viewer backed by a virtualized `NSTableView` and bounded 64 KiB page cache.
/// Supports 16-byte and 8-byte row layouts, synchronized hex/ASCII selection, copy as hex or ASCII,
/// and an optional scoped Jump-to-Offset / Byte Search toolbar for Peek.
@MainActor
public final class HexViewerView: NSView, GotooThemeable, TextScaleResponsive, NSTableViewDataSource, NSTableViewDelegate {

    public enum LayoutMode: Equatable, Sendable {
        case standard16
        case compact8
        case adaptive
    }

    public var showsToolbar: Bool = false {
        didSet {
            guard showsToolbar != oldValue else { return }
            toolbarContainer.isHidden = !showsToolbar
            toolbarDivider.isHidden = !showsToolbar
            needsLayout = true
        }
    }

    public var layoutMode: LayoutMode = .standard16 {
        didSet {
            guard layoutMode != oldValue else { return }
            updateEffectiveBytesPerRow(forceReload: true)
        }
    }

    public var compactRowsOverride: Bool = false {
        didSet {
            guard compactRowsOverride != oldValue else { return }
            updateEffectiveBytesPerRow(forceReload: true)
        }
    }

    public var onNavigationKeyDown: ((NSEvent) -> Bool)?
    public var onSelectionChanged: ((Range<Int64>?) -> Void)?
    public var announcementService: AccessibilityAnnouncementService = .shared

    public private(set) var currentURL: URL?
    public private(set) var fileSize: Int64 = 0
    public private(set) var activeBytesPerRow: Int = 16
    public private(set) var selectedByteRange: Range<Int64>?
    public private(set) var focusedByteOffset: Int64?
    public private(set) var highlightedMatchRange: Range<Int64>?
    public private(set) var searchMode: HexInspectionService.SearchMode = .hex
    public private(set) var lastStatusMessage: String = ""

    public var cachedPageCountForTesting: Int { pageCache.cachedPageCount }
    public var cachedByteCountForTesting: Int { pageCache.cachedByteCount }
    public var rowCountForTesting: Int { totalRowCount }
    public var tableViewForTesting: NSTableView { tableView }
    public var toolbarVisibleForTesting: Bool { !toolbarContainer.isHidden }
    public var hasHorizontalScrollerForTesting: Bool { scrollView.hasHorizontalScroller }
    internal var pageCacheForTesting: HexPageCache { pageCache }
    internal var pasteboardWriterForTesting: ((String) -> Void)?
    internal var accessibleTableViewForTesting: GotooAccessibleTableView { tableView }
    internal var offsetFieldForTesting: GotooCapsuleTextField { offsetField }
    internal var searchFieldForTesting: GotooCapsuleTextField { searchField }
    internal var searchModeButtonForTesting: GotooPillButton { searchModeBtn }
    internal var copyHexButtonForTesting: GotooPillButton { copyHexBtn }
    internal var copyASCIIButtonForTesting: GotooPillButton { copyASCIIBtn }
    internal var statusLabelForTesting: NSTextField { statusLabel }
    internal var toolbarContainerForTesting: NSView { toolbarContainer }
    internal var effectiveMonoFontSizeForTesting: CGFloat {
        currentRowMetrics(forWidth: max(120, scrollView.contentSize.width)).font.pointSize
    }

    public var isByteTableFirstResponder: Bool {
        window?.firstResponder === tableView
    }

    public var isEditingTextInput: Bool {
        guard let responder = window?.firstResponder else { return false }
        if responder === offsetField.textField || responder === offsetField.textField.currentEditor() {
            return true
        }
        if responder === searchField.textField || responder === searchField.textField.currentEditor() {
            return true
        }
        return false
    }

    private let pageCache = HexPageCache()
    private var selectionAnchorByte: Int64?
    private var lastSearchOffset: Int64 = 0
    private var baseRowHeight: CGFloat = 20
    private var baseMonoFontSize: CGFloat = 11.5
    private var offsetHexDigits: Int = 8
    private var totalRowCount: Int = 0
    private var loadGeneration: UInt64 = 0
    nonisolated(unsafe) private var searchTask: Task<Void, Never>?
    nonisolated(unsafe) private var loadTask: Task<Void, Never>?
    nonisolated(unsafe) private var copyTask: Task<Void, Never>?

    // MARK: - Subviews

    private let toolbarContainer = BackgroundView(frame: .zero)
    private let offsetField = GotooCapsuleTextField(frame: .zero)
    private let jumpBtn = GotooPillButton(
        title: GotooL10n.text("hex.action.go", defaultValue: "Go"),
        symbol: "arrow.right.to.line",
        style: .neutral,
        tooltip: GotooL10n.text("hex.tooltip.jumpOffset", defaultValue: "Jump to byte offset (0x... or decimal)")
    )
    private let searchField = GotooCapsuleTextField(frame: .zero)
    private let searchModeBtn = GotooPillButton(
        title: GotooL10n.text("hex.searchMode.hex", defaultValue: "Hex"),
        symbol: nil,
        style: .neutral,
        tooltip: GotooL10n.text("hex.tooltip.searchMode", defaultValue: "Toggle Hex / UTF-8 search mode")
    )
    private let findNextBtn = GotooPillButton(
        title: GotooL10n.text("hex.action.findNext", defaultValue: "Find"),
        symbol: "magnifyingglass",
        style: .neutral,
        tooltip: GotooL10n.text("hex.tooltip.findNext", defaultValue: "Find next matching byte sequence")
    )
    private let copyHexBtn = GotooPillButton(
        title: GotooL10n.text("hex.action.copyHex", defaultValue: "Copy Hex"),
        symbol: "doc.on.doc",
        style: .neutral,
        tooltip: GotooL10n.text("hex.tooltip.copyHex", defaultValue: "Copy selected bytes as hexadecimal (⌘C)")
    )
    private let copyASCIIBtn = GotooPillButton(
        title: GotooL10n.text("hex.action.copyASCII", defaultValue: "ASCII"),
        symbol: "textformat",
        style: .neutral,
        tooltip: GotooL10n.text("hex.tooltip.copyASCII", defaultValue: "Copy selected bytes as ASCII text")
    )
    private let statusLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontMicro(10.5),
        lineBreakMode: .byTruncatingTail
    )
    private let toolbarDivider = HairlineView(frame: .zero)

    private let headerBar = BackgroundView(frame: .zero)
    private let offsetHeaderLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hex.column.offset", defaultValue: "Offset"),
        font: DesignTokens.fontMicro(10.0),
        lineBreakMode: .byClipping
    )
    private let hexHeaderLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hex.column.hex", defaultValue: "Hex"),
        font: DesignTokens.fontMicro(10.0),
        lineBreakMode: .byClipping
    )
    private let asciiHeaderLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("hex.column.ascii", defaultValue: "ASCII"),
        font: DesignTokens.fontMicro(10.0),
        lineBreakMode: .byClipping
    )
    private let headerDivider = HairlineView(frame: .zero)

    private let scrollView = GotooScrollView(frame: .zero)
    private let tableView = HexNSTableView(frame: .zero)
    private var rowColumn: NSTableColumn?

    private let emptyStateLabel = NSTextField.gotooOpticallyCenteredLabel(
        "",
        font: DesignTokens.fontSmall(12.0),
        lineBreakMode: .byTruncatingTail
    )

    public override var acceptsFirstResponder: Bool { true }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        searchTask?.cancel()
        loadTask?.cancel()
        copyTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Setup

    private func setup() {
        wantsLayer = true
        clipsToBounds = true
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
        setAccessibilityLabel(GotooL10n.text("hex.a11y.viewer", defaultValue: "Hex Viewer"))

        // Scoped toolbar (visible in Peek, hidden in Inspector)
        toolbarContainer.cornerRadius = 0
        toolbarContainer.borderWidth = 0
        toolbarContainer.isHidden = !showsToolbar
        addSubview(toolbarContainer)

        offsetField.placeholderString = GotooL10n.text("hex.placeholder.offset", defaultValue: "Offset (0x0)")
        offsetField.font = DesignTokens.fontMonospace(11.0)
        offsetField.setAccessibilityLabel(
            GotooL10n.text("hex.a11y.offsetField", defaultValue: "Byte offset")
        )
        offsetField.setAccessibilityHelp(
            GotooL10n.text("hex.tooltip.jumpOffset", defaultValue: "Jump to byte offset (0x... or decimal)")
        )
        offsetField.onSubmit = { [weak self] _ in
            self?.actJumpToOffset()
        }
        toolbarContainer.addSubview(offsetField)

        configureToolbarButton(jumpBtn, action: #selector(actJumpToOffset))
        toolbarContainer.addSubview(jumpBtn)

        searchField.placeholderString = GotooL10n.text("hex.placeholder.searchHex", defaultValue: "Hex bytes (e.g. 4D 5A)")
        searchField.font = DesignTokens.fontMonospace(11.0)
        searchField.setAccessibilityLabel(
            GotooL10n.text("hex.a11y.searchField", defaultValue: "Search bytes")
        )
        searchField.onSubmit = { [weak self] _ in
            self?.actFindNext()
        }
        toolbarContainer.addSubview(searchField)

        configureToolbarButton(searchModeBtn, action: #selector(actToggleSearchMode))
        searchModeBtn.isToggleable = true
        searchModeBtn.isToggledOn = (searchMode == .utf8)
        updateSearchModeAccessibility()
        toolbarContainer.addSubview(searchModeBtn)

        configureToolbarButton(findNextBtn, action: #selector(actFindNext))
        toolbarContainer.addSubview(findNextBtn)

        configureToolbarButton(copyHexBtn, action: #selector(actCopyHex))
        copyHexBtn.isEnabled = false
        toolbarContainer.addSubview(copyHexBtn)

        configureToolbarButton(copyASCIIBtn, action: #selector(actCopyASCII))
        copyASCIIBtn.isEnabled = false
        toolbarContainer.addSubview(copyASCIIBtn)

        statusLabel.alignment = .right
        toolbarContainer.addSubview(statusLabel)

        toolbarDivider.isHidden = !showsToolbar
        addSubview(toolbarDivider)

        // Column header bar
        headerBar.cornerRadius = 0
        headerBar.borderWidth = 0
        headerBar.clipsToBounds = true
        headerBar.addSubview(offsetHeaderLabel)
        headerBar.addSubview(hexHeaderLabel)
        headerBar.addSubview(asciiHeaderLabel)
        addSubview(headerBar)
        addSubview(headerDivider)

        // Virtualized table view
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("hexRow"))
        column.resizingMask = .autoresizingMask
        rowColumn = column
        tableView.addTableColumn(column)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.headerView = nil
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.rowHeight = DesignTokens.scaledRowHeight(baseRowHeight)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.onCopyAction = { [weak self] in
            self?.copySelectedAsHex()
        }
        tableView.onByteKeyboardKeyDown = { [weak self] event in
            self?.handleKeyboardKeyDown(event) ?? false
        }
        tableView.onKeyboardFocusAcquired = { [weak self] in
            self?.handleTableKeyboardFocusAcquired()
        }
        tableView.onNavigationKeyDown = { [weak self] event in
            self?.onNavigationKeyDown?(event) ?? false
        }
        GotooAccessibilityHelpers.labelTable(
            tableView,
            label: GotooL10n.text("hex.a11y.table", defaultValue: "Hexadecimal byte table"),
            help: GotooL10n.text(
                "hex.a11y.tableHelp",
                defaultValue: "Use arrow keys to move across bytes, Shift with arrow keys to select a range, or click and drag bytes to copy as hex or ASCII"
            )
        )

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollViewBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        addSubview(scrollView)

        emptyStateLabel.alignment = .center
        emptyStateLabel.isHidden = true
        addSubview(emptyStateLabel)

        pageCache.onPageLoaded = { [weak self] pageIndex, updatedSize in
            self?.handlePageLoaded(pageIndex: pageIndex, updatedFileSize: updatedSize)
        }
        pageCache.onPageLoadFailed = { [weak self] _, _ in
            self?.showUnreadableState()
        }

        applyTheme()
        applyTextScale()
    }

    private func configureToolbarButton(_ btn: GotooPillButton, action: Selector) {
        btn.font = DesignTokens.fontSmall(11.0)
        btn.cornerRadius = DesignTokens.radiusControl
        btn.horizontalPadding = 7
        btn.verticalPadding = 3
        btn.symbolPointSize = 11.0
        btn.target = self
        btn.action = action
    }

    // MARK: - Public API

    /// Asynchronously loads a local materialized regular file by reading only page 0 (64 KiB)
    /// on `BlockingIOExecutor` without blocking `@MainActor`.
    @discardableResult
    public func load(url: URL, onFailure: (@MainActor () -> Void)? = nil) -> Bool {
        cancelPendingIO()
        loadGeneration &+= 1
        let expectedGeneration = loadGeneration

        currentURL = url
        fileSize = 0
        totalRowCount = 0
        selectedByteRange = nil
        focusedByteOffset = nil
        highlightedMatchRange = nil
        selectionAnchorByte = nil
        lastSearchOffset = 0
        copyHexBtn.isEnabled = false
        copyASCIIBtn.isEnabled = false
        setStatusMessage("")
        emptyStateLabel.stringValue = ""
        emptyStateLabel.isHidden = true
        scrollView.isHidden = false
        headerBar.isHidden = false
        headerDivider.isHidden = false
        tableView.reloadData()

        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let size = try await self.pageCache.openAsync(url: url)
                guard !Task.isCancelled, self.loadGeneration == expectedGeneration, self.currentURL == url else {
                    return
                }
                self.loadTask = nil
                self.fileSize = size
                self.offsetHexDigits = HexInspectionService.offsetHexDigits(forFileSize: size)
                self.updateEffectiveBytesPerRow(forceReload: false)
                self.recomputeRowCount()
                self.updateEmptyStateVisibility()
                self.copyHexBtn.isEnabled = false
                self.copyASCIIBtn.isEnabled = false
                self.tableView.reloadData()
                if self.totalRowCount > 0 {
                    self.tableView.scrollRowToVisible(0)
                }
                self.needsLayout = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.loadGeneration == expectedGeneration, self.currentURL == url else {
                    return
                }
                self.loadTask = nil
                self.showUnreadableState()
                onFailure?()
            }
        }
        return true
    }

    public func clear() {
        loadGeneration &+= 1
        cancelPendingIO()
        currentURL = nil
        fileSize = 0
        totalRowCount = 0
        selectedByteRange = nil
        focusedByteOffset = nil
        highlightedMatchRange = nil
        selectionAnchorByte = nil
        lastSearchOffset = 0
        copyHexBtn.isEnabled = false
        copyASCIIBtn.isEnabled = false
        setStatusMessage("")
        tableView.reloadData()
        emptyStateLabel.stringValue = ""
        emptyStateLabel.isHidden = true
        scrollView.isHidden = false
        headerBar.isHidden = false
        headerDivider.isHidden = false
    }

    public func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
    }

    internal func waitForPendingLoadForTesting() async {
        await loadTask?.value
    }

    internal func waitForPendingCopyForTesting() async {
        await copyTask?.value
    }

    internal func waitForPendingPrefetchesForTesting() async {
        await pageCache.waitForInFlightPrefetchesForTesting()
    }

    internal func isRowPlaceholderForTesting(_ row: Int) -> Bool {
        guard let cell = tableView(tableView, viewFor: rowColumn, row: row) as? HexRowCellView else {
            return false
        }
        return cell.isPlaceholder
    }

    public func selectByteRange(_ range: Range<Int64>?) {
        if let range, fileSize > 0 {
            let lower = max(0, min(fileSize - 1, range.lowerBound))
            let upper = max(lower + 1, min(fileSize, range.upperBound))
            selectedByteRange = lower..<upper
            if let focused = focusedByteOffset {
                if focused < lower || focused >= upper {
                    focusedByteOffset = lower
                }
            } else {
                focusedByteOffset = lower
            }
        } else {
            selectedByteRange = nil
            focusedByteOffset = nil
        }
        let hasSelection = selectedByteRange != nil
        copyHexBtn.isEnabled = hasSelection
        copyASCIIBtn.isEnabled = hasSelection
        syncTableSelectionWithFocusedByte()
        refreshVisibleRows()
        postSelectionAccessibilityNotifications()
        onSelectionChanged?(selectedByteRange)
    }

    /// Jumps to a parsed byte offset (`0x...` or decimal), selects that byte, and scrolls its row into view.
    @discardableResult
    public func jumpToOffset(input: String) -> Bool {
        guard currentURL != nil, let offset = HexInspectionService.parseOffset(input, fileSize: fileSize) else {
            setStatusMessage(
                GotooL10n.text("hex.status.invalidOffset", defaultValue: "Invalid offset"),
                severity: .error
            )
            return false
        }
        scrollToByteOffset(offset, highlightLength: 1)
        let format = GotooL10n.text("hex.status.jumpedToOffset", defaultValue: "Offset 0x%llX")
        setStatusMessage(String(format: format, offset), severity: .success)
        return true
    }

    public func scrollToByteOffset(_ offset: Int64, highlightLength: Int = 1) {
        guard fileSize > 0, offset >= 0, offset < fileSize else { return }
        let row = Int(offset / Int64(activeBytesPerRow))
        if row >= 0 && row < totalRowCount {
            tableView.scrollRowToVisible(row)
        }
        selectionAnchorByte = offset
        focusedByteOffset = offset
        let end = min(fileSize, offset + Int64(max(1, highlightLength)))
        selectByteRange(offset..<end)
    }

    public func selectedHexString() -> String? {
        guard let range = selectedByteRange else { return nil }
        let count = Int(min(Int64(1024 * 1024), range.upperBound - range.lowerBound))
        guard count > 0 else { return nil }
        guard let bytes = pageCache.cachedBytes(at: range.lowerBound, length: count), !bytes.isEmpty else {
            return nil
        }
        return HexInspectionService.formatHexSelection(bytes, uppercase: true)
    }

    public func selectedASCIIString() -> String? {
        guard let range = selectedByteRange else { return nil }
        let count = Int(min(Int64(1024 * 1024), range.upperBound - range.lowerBound))
        guard count > 0 else { return nil }
        guard let bytes = pageCache.cachedBytes(at: range.lowerBound, length: count), !bytes.isEmpty else {
            return nil
        }
        return HexInspectionService.formatASCIISelection(bytes)
    }

    public func selectedHexStringAsync() async throws -> String? {
        guard let range = selectedByteRange else { return nil }
        let count = Int(min(Int64(1024 * 1024), range.upperBound - range.lowerBound))
        guard count > 0 else { return nil }
        let bytes = try await pageCache.bytesAsync(at: range.lowerBound, length: count)
        guard !bytes.isEmpty else { return nil }
        return HexInspectionService.formatHexSelection(bytes, uppercase: true)
    }

    public func selectedASCIIStringAsync() async throws -> String? {
        guard let range = selectedByteRange else { return nil }
        let count = Int(min(Int64(1024 * 1024), range.upperBound - range.lowerBound))
        guard count > 0 else { return nil }
        let bytes = try await pageCache.bytesAsync(at: range.lowerBound, length: count)
        guard !bytes.isEmpty else { return nil }
        return HexInspectionService.formatASCIISelection(bytes)
    }

    @discardableResult
    public func copySelectedAsHex() -> Bool {
        copySelected(asASCII: false)
    }

    @discardableResult
    public func copySelectedAsASCII() -> Bool {
        copySelected(asASCII: true)
    }

    private func copySelected(asASCII: Bool) -> Bool {
        guard let range = selectedByteRange, let targetURL = currentURL else { return false }
        let count = Int(min(Int64(1024 * 1024), range.upperBound - range.lowerBound))
        guard count > 0 else { return false }

        copyTask?.cancel()
        copyTask = nil

        if let cached = pageCache.cachedBytes(at: range.lowerBound, length: count) {
            guard !cached.isEmpty else { return false }
            let text =
                asASCII
                ? HexInspectionService.formatASCIISelection(cached)
                : HexInspectionService.formatHexSelection(cached, uppercase: true)
            writeToPasteboard(text)
            setStatusMessage(
                asASCII
                    ? GotooL10n.text("hex.status.copiedASCII", defaultValue: "Copied ASCII")
                    : GotooL10n.text("hex.status.copiedHex", defaultValue: "Copied Hex"),
                severity: .success
            )
            return true
        }

        let expectedGeneration = loadGeneration
        let startOffset = range.lowerBound
        copyTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let bytes = try await self.pageCache.bytesAsync(at: startOffset, length: count)
                guard !Task.isCancelled, self.loadGeneration == expectedGeneration, self.currentURL == targetURL else {
                    return
                }
                self.copyTask = nil
                guard !bytes.isEmpty else { return }
                let text =
                    asASCII
                    ? HexInspectionService.formatASCIISelection(bytes)
                    : HexInspectionService.formatHexSelection(bytes, uppercase: true)
                self.writeToPasteboard(text)
                self.setStatusMessage(
                    asASCII
                        ? GotooL10n.text("hex.status.copiedASCII", defaultValue: "Copied ASCII")
                        : GotooL10n.text("hex.status.copiedHex", defaultValue: "Copied Hex"),
                    severity: .success
                )
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.loadGeneration == expectedGeneration, self.currentURL == targetURL else {
                    return
                }
                self.copyTask = nil
                self.showUnreadableState()
            }
        }
        return true
    }

    private func writeToPasteboard(_ text: String) {
        if let writer = pasteboardWriterForTesting {
            writer(text)
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    @objc public func copy(_ sender: Any?) {
        _ = copySelectedAsHex()
    }

    // MARK: - Actions

    @objc private func actJumpToOffset() {
        _ = jumpToOffset(input: offsetField.stringValue)
    }

    @objc private func actToggleSearchMode() {
        searchMode = (searchMode == .hex) ? .utf8 : .hex
        if searchMode == .hex {
            searchModeBtn.title = GotooL10n.text("hex.searchMode.hex", defaultValue: "Hex")
            searchField.placeholderString = GotooL10n.text("hex.placeholder.searchHex", defaultValue: "Hex bytes (e.g. 4D 5A)")
        } else {
            searchModeBtn.title = GotooL10n.text("hex.searchMode.utf8", defaultValue: "UTF-8")
            searchField.placeholderString = GotooL10n.text("hex.placeholder.searchUTF8", defaultValue: "UTF-8 text")
        }
        searchModeBtn.isToggledOn = (searchMode == .utf8)
        updateSearchModeAccessibility()
        searchModeBtn.invalidateIntrinsicContentSize()
        needsLayout = true
    }

    internal func toggleSearchModeForTesting() {
        actToggleSearchMode()
    }

    internal func findNextForTesting() {
        actFindNext()
    }

    private func updateSearchModeAccessibility() {
        if searchMode == .hex {
            searchModeBtn.setAccessibilityLabel(
                GotooL10n.text("hex.a11y.searchModeHex", defaultValue: "Search mode: Hex")
            )
            searchField.setAccessibilityHelp(
                GotooL10n.text(
                    "hex.a11y.searchFieldHelpHex",
                    defaultValue: "Enter hexadecimal byte pairs to search, such as 4D 5A"
                )
            )
        } else {
            searchModeBtn.setAccessibilityLabel(
                GotooL10n.text("hex.a11y.searchModeUTF8", defaultValue: "Search mode: UTF-8")
            )
            searchField.setAccessibilityHelp(
                GotooL10n.text(
                    "hex.a11y.searchFieldHelpUTF8",
                    defaultValue: "Enter UTF-8 text to search"
                )
            )
        }
    }

    @objc private func actFindNext() {
        guard let url = currentURL else { return }
        let query = searchField.stringValue
        let mode = searchMode
        guard let pattern = HexInspectionService.targetBytes(for: query, mode: mode) else {
            setStatusMessage(
                GotooL10n.text("hex.status.invalidPattern", defaultValue: "Invalid pattern"),
                severity: .error
            )
            return
        }

        cancelSearch()
        let startAt = lastSearchOffset < fileSize ? lastSearchOffset : 0
        setStatusMessage(
            GotooL10n.text("hex.status.searching", defaultValue: "Searching…"),
            severity: .info
        )

        searchTask = Task { @MainActor [weak self] in
            let result: Result<Int64?, Error>
            do {
                let found = try await HexInspectionService.searchBytes(
                    in: url,
                    pattern: pattern,
                    startingAt: startAt
                )
                result = .success(found)
            } catch is CancellationError {
                return
            } catch {
                result = .failure(error)
            }
            guard let self, !Task.isCancelled, self.currentURL == url else { return }
            self.searchTask = nil

            switch result {
            case .success(let matchOffset):
                if let matchOffset {
                    self.highlightedMatchRange = matchOffset..<min(self.fileSize, matchOffset + Int64(pattern.count))
                    self.lastSearchOffset = min(self.fileSize, matchOffset + 1)
                    self.scrollToByteOffset(matchOffset, highlightLength: pattern.count)
                    let format = GotooL10n.text("hex.status.foundAtOffset", defaultValue: "Match at 0x%llX")
                    self.setStatusMessage(String(format: format, matchOffset), severity: .success)
                } else {
                    self.highlightedMatchRange = nil
                    self.lastSearchOffset = 0
                    self.refreshVisibleRows()
                    self.setStatusMessage(
                        GotooL10n.text("hex.status.notFound", defaultValue: "Not found"),
                        severity: .success
                    )
                }
            case .failure:
                self.setStatusMessage(
                    GotooL10n.text("hex.status.searchFailed", defaultValue: "Search failed"),
                    severity: .error
                )
            }
        }
    }

    @objc private func actCopyHex() {
        _ = copySelectedAsHex()
    }

    @objc private func actCopyASCII() {
        _ = copySelectedAsASCII()
    }

    // MARK: - Layout, Theme & Text Scale

    private struct ToolbarLayout {
        let isWrapped: Bool
        let totalHeight: CGFloat
        let offsetFrame: NSRect
        let jumpFrame: NSRect
        let searchFrame: NSRect
        let modeFrame: NSRect
        let findFrame: NSRect
        let copyHexFrame: NSRect
        let copyASCIIFrame: NSRect
        let statusFrame: NSRect
        let statusAlignment: NSTextAlignment
        let statusHidden: Bool
    }

    public override func layout() {
        super.layout()
        updateEffectiveBytesPerRow(forceReload: true)

        let b = bounds
        var topY = b.height

        if showsToolbar {
            let tbLayout = computeToolbarLayout(width: b.width)
            let barH = tbLayout.totalHeight
            topY = max(0, topY - barH)
            toolbarContainer.frame = NSRect(x: 0, y: topY, width: b.width, height: barH)
            layoutToolbarControls(using: tbLayout)
            let divH = DesignTokens.strokeHairline
            topY = max(0, topY - divH)
            toolbarDivider.frame = NSRect(x: 0, y: topY, width: b.width, height: divH)
        } else {
            toolbarContainer.frame = .zero
            toolbarDivider.frame = .zero
        }

        let headerH = max(
            DesignTokens.scaledDimension(22),
            GotooScaledSheetLayout.singleLineHeight(
                for: offsetHeaderLabel.font ?? DesignTokens.fontMicro(10.0),
                minimum: 22
            )
        )
        topY = max(0, topY - headerH)
        headerBar.frame = NSRect(x: 0, y: topY, width: b.width, height: headerH)

        let hDivH = DesignTokens.strokeHairline
        topY = max(0, topY - hDivH)
        headerDivider.frame = NSRect(x: 0, y: topY, width: b.width, height: hDivH)

        let contentRect = NSRect(x: 0, y: 0, width: b.width, height: max(0, topY))
        scrollView.frame = contentRect

        let availableWidth = max(120, scrollView.contentSize.width)
        let metrics = currentRowMetrics(forWidth: availableWidth)
        let needsHorizontalScroll = !allowsCompactFontShrink && metrics.requiredWidth > availableWidth + 1
        if scrollView.hasHorizontalScroller != needsHorizontalScroll {
            scrollView.hasHorizontalScroller = needsHorizontalScroll
        }
        if let col = rowColumn {
            let targetWidth =
                needsHorizontalScroll
                ? max(availableWidth, metrics.requiredWidth)
                : max(120, scrollView.contentSize.width)
            if abs(col.width - targetWidth) > 0.5 {
                col.width = targetWidth
            }
        }
        layoutHeaderLabels(metrics: metrics)

        let labelH = DesignTokens.scaledDimension(22)
        emptyStateLabel.frame = NSRect(
            x: 12,
            y: max(0, contentRect.midY - labelH / 2),
            width: max(0, b.width - 24),
            height: labelH
        )
    }

    private func computeToolbarLayout(width: CGFloat) -> ToolbarLayout {
        let padX: CGFloat = 10
        let padY: CGFloat = 5
        let gap: CGFloat = 6
        let rowGap: CGFloat = 6
        let controlH = GotooScaledSheetLayout.controlHeight(24)

        let jumpW = ceil(jumpBtn.intrinsicContentSize.width)
        let modeW = ceil(searchModeBtn.intrinsicContentSize.width)
        let findW = ceil(findNextBtn.intrinsicContentSize.width)
        let copyHexW = ceil(copyHexBtn.intrinsicContentSize.width)
        let copyASCIIW = ceil(copyASCIIBtn.intrinsicContentSize.width)
        let rightClusterW = copyHexW + gap + copyASCIIW

        let desiredOffsetW = min(
            DesignTokens.scaledDimension(116),
            max(DesignTokens.scaledDimension(74), floor(width * 0.16))
        )
        let minSearchW = DesignTokens.scaledDimension(80)
        let hasStatus = !statusLabel.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let minStatusW: CGFloat = hasStatus ? max(48, ceil(statusLabel.fittingSize.width)) : 0

        let singleRowMinWidth =
            padX * 2
            + desiredOffsetW + gap
            + jumpW + gap * 1.5
            + minSearchW + gap
            + modeW + gap
            + findW + gap
            + (hasStatus ? (minStatusW + gap) : 0)
            + rightClusterW

        let needsWrap = width < singleRowMinWidth

        if !needsWrap {
            let totalH = controlH + padY * 2
            let y = floor((totalH - controlH) / 2)
            var x = padX

            let offsetFrame = NSRect(x: x, y: y, width: desiredOffsetW, height: controlH)
            x += desiredOffsetW + gap

            let jumpFrame = NSRect(x: x, y: y, width: jumpW, height: controlH)
            x += jumpW + gap * 1.5

            let availableForSearch = max(
                minSearchW,
                width - padX - rightClusterW - gap - x - modeW - findW - gap * 3 - (hasStatus ? (minStatusW + gap) : 0)
            )
            let searchW = min(DesignTokens.scaledDimension(210), availableForSearch)
            let searchFrame = NSRect(x: x, y: y, width: searchW, height: controlH)
            x += searchW + gap

            let modeFrame = NSRect(x: x, y: y, width: modeW, height: controlH)
            x += modeW + gap

            let findFrame = NSRect(x: x, y: y, width: findW, height: controlH)
            x += findW + gap

            let rightStart = max(x, width - padX - rightClusterW)
            let copyHexFrame = NSRect(x: rightStart, y: y, width: copyHexW, height: controlH)
            let copyASCIIFrame = NSRect(x: rightStart + copyHexW + gap, y: y, width: copyASCIIW, height: controlH)

            let statusW = max(0, rightStart - x - gap)
            let statusHidden = statusW <= 36
            let statusFrame = statusHidden ? .zero : NSRect(x: x, y: y, width: statusW, height: controlH)

            return ToolbarLayout(
                isWrapped: false,
                totalHeight: totalH,
                offsetFrame: offsetFrame,
                jumpFrame: jumpFrame,
                searchFrame: searchFrame,
                modeFrame: modeFrame,
                findFrame: findFrame,
                copyHexFrame: copyHexFrame,
                copyASCIIFrame: copyASCIIFrame,
                statusFrame: statusFrame,
                statusAlignment: .right,
                statusHidden: statusHidden
            )
        }

        // Two-row wrapped layout so scaled controls never clip copy buttons or hide status text
        let totalH = padY * 2 + controlH * 2 + rowGap
        let topRowY = padY + controlH + rowGap
        let bottomRowY = padY

        let fixedRow1W = jumpW + modeW + findW + gap * 4.5 + padX * 2
        let flexRow1 = max(96, width - fixedRow1W)
        let offsetW: CGFloat
        let searchW: CGFloat
        if desiredOffsetW + minSearchW <= flexRow1 {
            offsetW = desiredOffsetW
            searchW = min(DesignTokens.scaledDimension(260), flexRow1 - offsetW)
        } else {
            offsetW = max(48, floor(flexRow1 * 0.42))
            searchW = max(48, flexRow1 - offsetW)
        }

        var x = padX
        let offsetFrame = NSRect(x: x, y: topRowY, width: offsetW, height: controlH)
        x += offsetW + gap

        let jumpFrame = NSRect(x: x, y: topRowY, width: jumpW, height: controlH)
        x += jumpW + gap * 1.5

        let searchFrame = NSRect(x: x, y: topRowY, width: searchW, height: controlH)
        x += searchW + gap

        let modeFrame = NSRect(x: x, y: topRowY, width: modeW, height: controlH)
        x += modeW + gap

        let findFrame = NSRect(x: x, y: topRowY, width: findW, height: controlH)

        let rightStart = max(padX, width - padX - rightClusterW)
        let copyHexFrame = NSRect(x: rightStart, y: bottomRowY, width: copyHexW, height: controlH)
        let copyASCIIFrame = NSRect(x: rightStart + copyHexW + gap, y: bottomRowY, width: copyASCIIW, height: controlH)

        let statusW = max(0, rightStart - padX - gap)
        let statusFrame = NSRect(x: padX, y: bottomRowY, width: statusW, height: controlH)

        return ToolbarLayout(
            isWrapped: true,
            totalHeight: totalH,
            offsetFrame: offsetFrame,
            jumpFrame: jumpFrame,
            searchFrame: searchFrame,
            modeFrame: modeFrame,
            findFrame: findFrame,
            copyHexFrame: copyHexFrame,
            copyASCIIFrame: copyASCIIFrame,
            statusFrame: statusFrame,
            statusAlignment: .left,
            statusHidden: false
        )
    }

    private func layoutToolbarControls(using layout: ToolbarLayout) {
        offsetField.frame = layout.offsetFrame
        jumpBtn.frame = layout.jumpFrame
        searchField.frame = layout.searchFrame
        searchModeBtn.frame = layout.modeFrame
        findNextBtn.frame = layout.findFrame
        copyHexBtn.frame = layout.copyHexFrame
        copyASCIIBtn.frame = layout.copyASCIIFrame
        statusLabel.alignment = layout.statusAlignment
        statusLabel.isHidden = layout.statusHidden
        statusLabel.frame = layout.statusFrame
    }

    private func layoutHeaderLabels(metrics: HexRowMetrics? = nil) {
        let hb = headerBar.bounds
        let resolvedMetrics = metrics ?? currentRowMetrics(forWidth: max(120, scrollView.contentSize.width))
        let scrollOriginX = scrollView.contentView.bounds.origin.x
        offsetHeaderLabel.frame = NSRect(
            x: resolvedMetrics.offsetX - scrollOriginX,
            y: 0,
            width: resolvedMetrics.offsetWidth,
            height: hb.height
        )
        hexHeaderLabel.frame = NSRect(
            x: resolvedMetrics.hexX - scrollOriginX,
            y: 0,
            width: resolvedMetrics.hexWidth,
            height: hb.height
        )
        asciiHeaderLabel.frame = NSRect(
            x: resolvedMetrics.asciiX - scrollOriginX,
            y: 0,
            width: resolvedMetrics.asciiWidth,
            height: hb.height
        )
    }

    @objc private func handleScrollViewBoundsDidChange(_ notification: Notification) {
        layoutHeaderLabels()
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.surfaceBackground.cgColor
        toolbarContainer.backgroundColor = theme.surfaceRaised
        toolbarDivider.lineColor = theme.hairline
        headerBar.backgroundColor = theme.surfaceRaised
        headerDivider.lineColor = theme.hairline

        offsetHeaderLabel.textColor = theme.inkTertiary
        hexHeaderLabel.textColor = theme.inkTertiary
        asciiHeaderLabel.textColor = theme.inkTertiary
        statusLabel.textColor = theme.inkSecondary
        emptyStateLabel.textColor = theme.inkSecondary

        offsetField.applyTheme()
        searchField.applyTheme()
        jumpBtn.applyTheme()
        searchModeBtn.applyTheme()
        findNextBtn.applyTheme()
        copyHexBtn.applyTheme()
        copyASCIIBtn.applyTheme()
        scrollView.applyThemeToScrollers()
        refreshVisibleRows()
    }

    public func applyTextScale() {
        tableView.rowHeight = DesignTokens.scaledRowHeight(baseRowHeight)
        offsetHeaderLabel.font = DesignTokens.fontMicro(10.0)
        hexHeaderLabel.font = DesignTokens.fontMicro(10.0)
        asciiHeaderLabel.font = DesignTokens.fontMicro(10.0)
        statusLabel.font = DesignTokens.fontMicro(10.5)
        emptyStateLabel.font = DesignTokens.fontSmall(12.0)
        offsetField.font = DesignTokens.fontMonospace(11.0)
        searchField.font = DesignTokens.fontMonospace(11.0)
        offsetField.applyTextScale()
        searchField.applyTextScale()
        for btn in [jumpBtn, searchModeBtn, findNextBtn, copyHexBtn, copyASCIIBtn] {
            btn.font = DesignTokens.fontSmall(11.0)
            btn.symbolPointSize = DesignTokens.scaledDimension(11.0)
            btn.invalidateIntrinsicContentSize()
        }
        needsLayout = true
        refreshVisibleRows()
    }

    public override func keyDown(with event: NSEvent) {
        if handleKeyboardKeyDown(event) {
            return
        }
        if !isEditingTextInput, onNavigationKeyDown?(event) == true {
            return
        }
        super.keyDown(with: event)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "c", !isEditingTextInput {
            if copySelectedAsHex() {
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        totalRowCount
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = GotooAccessibleTableRowView(frame: .zero)
        rowView.drawsSelectionBackground = false
        return rowView
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("HexRowCellView")
        let cell: HexRowCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? HexRowCellView {
            cell = reused
        } else {
            cell = HexRowCellView(frame: .zero)
            cell.identifier = identifier
        }

        let rowOffset = Int64(row) * Int64(activeBytesPerRow)
        let digits = effectiveOffsetDigits()
        if let rowBytes = pageCache.cachedBytes(at: rowOffset, length: activeBytesPerRow) {
            let formatted = HexInspectionService.formatRow(
                bytes: rowBytes[...],
                baseOffset: rowOffset,
                bytesPerRow: activeBytesPerRow,
                uppercaseHex: true,
                offsetHexDigits: digits,
                insertEightByteGroupGap: activeBytesPerRow == 16
            )
            cell.configure(
                row: formatted,
                offsetHexDigits: digits,
                baseFontSize: baseMonoFontSize,
                allowCompactFit: allowsCompactFontShrink,
                selectedByteRange: selectedByteRange,
                focusedByteOffset: focusedByteOffset,
                highlightedMatchRange: highlightedMatchRange,
                isPlaceholder: false,
                placeholderByteCount: 0
            )
        } else {
            let remaining = max(0, fileSize - rowOffset)
            let expectedBytes = Int(min(Int64(activeBytesPerRow), remaining))
            let placeholder = HexInspectionService.formatRow(
                bytes: ArraySlice<UInt8>(),
                baseOffset: rowOffset,
                bytesPerRow: activeBytesPerRow,
                uppercaseHex: true,
                offsetHexDigits: digits,
                insertEightByteGroupGap: activeBytesPerRow == 16
            )
            cell.configure(
                row: placeholder,
                offsetHexDigits: digits,
                baseFontSize: baseMonoFontSize,
                allowCompactFit: allowsCompactFontShrink,
                selectedByteRange: selectedByteRange,
                focusedByteOffset: focusedByteOffset,
                highlightedMatchRange: highlightedMatchRange,
                isPlaceholder: true,
                placeholderByteCount: expectedBytes
            )
            for pageIndex in pageCache.missingPageIndices(for: rowOffset, length: activeBytesPerRow) {
                pageCache.prefetchPage(pageIndex: pageIndex)
            }
        }
        cell.onBytePointerDown = { [weak self] byteOffset, extend in
            self?.handleBytePointerDown(at: byteOffset, extend: extend)
        }
        cell.onBytePointerDragged = { [weak self] byteOffset in
            self?.handleBytePointerDragged(to: byteOffset)
        }
        return cell
    }

    // MARK: - Internal Helpers

    private func cancelPendingIO() {
        loadTask?.cancel()
        loadTask = nil
        copyTask?.cancel()
        copyTask = nil
        cancelSearch()
        pageCache.reset()
    }

    private func showUnreadableState() {
        loadGeneration &+= 1
        cancelPendingIO()
        currentURL = nil
        fileSize = 0
        totalRowCount = 0
        selectedByteRange = nil
        focusedByteOffset = nil
        highlightedMatchRange = nil
        selectionAnchorByte = nil
        lastSearchOffset = 0
        copyHexBtn.isEnabled = false
        copyASCIIBtn.isEnabled = false
        setStatusMessage("")
        tableView.reloadData()
        emptyStateLabel.stringValue = GotooL10n.text(
            "hex.empty.unreadable",
            defaultValue: "Unable to read local regular file"
        )
        emptyStateLabel.isHidden = false
        scrollView.isHidden = true
        headerBar.isHidden = true
        headerDivider.isHidden = true
    }

    private func handlePageLoaded(pageIndex: Int64, updatedFileSize: Int64) {
        guard currentURL != nil else { return }
        if updatedFileSize != fileSize {
            fileSize = updatedFileSize
            offsetHexDigits = HexInspectionService.offsetHexDigits(forFileSize: updatedFileSize)
            recomputeRowCount()
            updateEmptyStateVisibility()
            if let sel = selectedByteRange {
                if sel.lowerBound >= updatedFileSize {
                    selectByteRange(nil)
                } else if sel.upperBound > updatedFileSize {
                    selectByteRange(sel.lowerBound..<updatedFileSize)
                }
            }
            tableView.reloadData()
            needsLayout = true
            return
        }

        let visibleRange = tableView.rows(in: tableView.visibleRect)
        guard visibleRange.length > 0, activeBytesPerRow > 0, totalRowCount > 0 else { return }

        let pageStartByte = pageIndex * Int64(pageCache.pageSize)
        let pageEndByte = pageStartByte + Int64(pageCache.pageSize)
        let width64 = Int64(activeBytesPerRow)
        let pageFirstRow = Int(pageStartByte / width64)
        let pageLastRow = Int((pageEndByte - 1) / width64)

        let visStart = visibleRange.location
        let visEnd = visibleRange.location + visibleRange.length - 1
        let overlapStart = max(visStart, pageFirstRow)
        let overlapEnd = min(visEnd, min(pageLastRow, totalRowCount - 1))
        guard overlapStart <= overlapEnd else { return }

        let affectedRows = IndexSet(integersIn: overlapStart...overlapEnd)
        tableView.reloadData(forRowIndexes: affectedRows, columnIndexes: IndexSet(integer: 0))
    }

    private var allowsCompactFontShrink: Bool {
        DesignTokens.activeTextScale <= 1.0 && !showsToolbar && activeBytesPerRow == 8
    }

    private func currentRowMetrics(forWidth width: CGFloat) -> HexRowMetrics {
        HexRowMetrics.compute(
            width: width,
            bytesPerRow: activeBytesPerRow,
            offsetHexDigits: effectiveOffsetDigits(),
            baseFontSize: baseMonoFontSize,
            allowCompactFit: allowsCompactFontShrink
        )
    }

    private func handleTableKeyboardFocusAcquired() {
        guard fileSize > 0 else { return }
        if focusedByteOffset == nil {
            let selectedRow = max(0, tableView.selectedRow)
            let initialByte = min(fileSize - 1, Int64(selectedRow) * Int64(activeBytesPerRow))
            focusedByteOffset = initialByte
            selectionAnchorByte = initialByte
            refreshVisibleRows()
        }
        tableView.invalidateVisibleRowFocusRings()
    }

    @discardableResult
    internal func handleKeyboardKeyDown(_ event: NSEvent) -> Bool {
        guard fileSize > 0, !isEditingTextInput else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard mods.isEmpty || mods == .shift else { return false }

        let extendSelection = mods.contains(.shift)
        let current = focusedByteOffset ?? selectedByteRange?.lowerBound ?? 0
        let stride = Int64(max(1, activeBytesPerRow))
        let rowH = max(1, tableView.rowHeight)
        let pageRows = max(1, Int(floor(scrollView.contentView.bounds.height / rowH)))
        let pageStride = Int64(pageRows) * stride

        let target: Int64
        switch event.keyCode {
        case 123:  // Left arrow
            target = max(0, current - 1)
        case 124:  // Right arrow
            target = min(fileSize - 1, current + 1)
        case 126:  // Up arrow
            target = max(0, current - stride)
        case 125:  // Down arrow
            target = min(fileSize - 1, current + stride)
        case 115:  // Home
            target = 0
        case 119:  // End
            target = fileSize - 1
        case 116:  // Page Up
            target = max(0, current - pageStride)
        case 121:  // Page Down
            target = min(fileSize - 1, current + pageStride)
        default:
            return false
        }

        if totalRowCount > 0 {
            let targetRow = max(0, min(totalRowCount - 1, Int(target / stride)))
            tableView.scrollRowToVisible(targetRow)
        }

        if extendSelection {
            let anchor = selectionAnchorByte ?? current
            selectionAnchorByte = anchor
            focusedByteOffset = target
            let low = min(anchor, target)
            let high = max(anchor, target) + 1
            selectByteRange(low..<high)
        } else {
            selectionAnchorByte = target
            focusedByteOffset = target
            selectByteRange(target..<(target + 1))
        }
        return true
    }

    private func syncTableSelectionWithFocusedByte() {
        guard totalRowCount > 0, activeBytesPerRow > 0 else { return }
        if let targetByte = focusedByteOffset ?? selectedByteRange?.lowerBound {
            let targetRow = max(0, min(totalRowCount - 1, Int(targetByte / Int64(activeBytesPerRow))))
            if tableView.selectedRow != targetRow {
                tableView.selectRowIndexes(IndexSet(integer: targetRow), byExtendingSelection: false)
            }
        } else if tableView.selectedRow >= 0 {
            tableView.deselectAll(nil)
        }
    }

    private func postSelectionAccessibilityNotifications() {
        NSAccessibility.post(element: tableView, notification: .selectedRowsChanged)
        guard totalRowCount > 0, activeBytesPerRow > 0,
            let targetByte = focusedByteOffset ?? selectedByteRange?.lowerBound
        else { return }
        let targetRow = max(0, min(totalRowCount - 1, Int(targetByte / Int64(activeBytesPerRow))))
        if let cell = tableView.view(atColumn: 0, row: targetRow, makeIfNecessary: false) {
            NSAccessibility.post(element: cell, notification: .valueChanged)
        }
    }

    private func handleBytePointerDown(at byteOffset: Int64, extend: Bool) {
        window?.makeFirstResponder(tableView)
        focusedByteOffset = byteOffset
        if extend, let anchor = selectionAnchorByte {
            let low = min(anchor, byteOffset)
            let high = max(anchor, byteOffset) + 1
            selectByteRange(low..<high)
        } else {
            selectionAnchorByte = byteOffset
            selectByteRange(byteOffset..<(byteOffset + 1))
        }
    }

    private func handleBytePointerDragged(to byteOffset: Int64) {
        let anchor = selectionAnchorByte ?? byteOffset
        focusedByteOffset = byteOffset
        let low = min(anchor, byteOffset)
        let high = max(anchor, byteOffset) + 1
        selectByteRange(low..<high)
    }

    private func updateEffectiveBytesPerRow(forceReload: Bool) {
        let resolved: Int
        switch layoutMode {
        case .standard16:
            resolved = 16
        case .compact8:
            resolved = 8
        case .adaptive:
            if compactRowsOverride || (bounds.width > 20 && bounds.width < DesignTokens.previewCompactIconOnlyThreshold) {
                resolved = 8
            } else if bounds.width > 20 && bounds.width < 430 {
                resolved = 8
            } else {
                resolved = 16
            }
        }

        guard resolved != activeBytesPerRow else { return }
        activeBytesPerRow = resolved
        recomputeRowCount()
        if forceReload {
            tableView.reloadData()
            needsLayout = true
        }
    }

    private func effectiveOffsetDigits() -> Int {
        if activeBytesPerRow == 8 && fileSize <= 0xFF_FFFF {
            return 6
        }
        return offsetHexDigits
    }

    private func recomputeRowCount() {
        guard fileSize > 0 else {
            totalRowCount = 0
            return
        }
        let width64 = Int64(activeBytesPerRow)
        let rows64 = (fileSize + width64 - 1) / width64
        totalRowCount = Int(min(rows64, Int64(Int.max)))
    }

    private func updateEmptyStateVisibility() {
        if currentURL != nil && fileSize == 0 {
            emptyStateLabel.stringValue = GotooL10n.text("hex.empty.zeroBytes", defaultValue: "Empty file (0 bytes)")
            emptyStateLabel.isHidden = false
            scrollView.isHidden = true
            headerBar.isHidden = true
            headerDivider.isHidden = true
        } else {
            emptyStateLabel.isHidden = true
            scrollView.isHidden = false
            headerBar.isHidden = false
            headerDivider.isHidden = false
        }
    }

    private func refreshVisibleRows() {
        let visibleRange = tableView.rows(in: tableView.visibleRect)
        guard visibleRange.length > 0 else { return }
        let rowIndexes = IndexSet(integersIn: visibleRange.location..<(visibleRange.location + visibleRange.length))
        tableView.reloadData(forRowIndexes: rowIndexes, columnIndexes: IndexSet(integer: 0))
    }

    private func setStatusMessage(_ message: String, severity: StatusSeverity = .info) {
        lastStatusMessage = message
        statusLabel.stringValue = message
        if showsToolbar {
            needsLayout = true
        }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            announcementService.cancelPending(for: .hexViewer)
            return
        }
        announcementService.announce(
            trimmed,
            priority: AccessibilityAnnouncementService.priority(for: severity),
            channel: .hexViewer,
            element: window ?? self
        )
    }
}

// MARK: - Supporting Table & Cell Views

@MainActor
private final class HexNSTableView: GotooAccessibleTableView {
    var onCopyAction: (() -> Void)?
    var onByteKeyboardKeyDown: ((NSEvent) -> Bool)?
    var onNavigationKeyDown: ((NSEvent) -> Bool)?
    var onKeyboardFocusAcquired: (() -> Void)?

    @objc func copy(_ sender: Any?) {
        onCopyAction?()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted && showsKeyboardFocusRing {
            onKeyboardFocusAcquired?()
        }
        return accepted
    }

    override func handleKeyboardKeyDown(_ event: NSEvent) -> Bool {
        if onByteKeyboardKeyDown?(event) == true {
            return true
        }
        if onNavigationKeyDown?(event) == true {
            return true
        }
        return false
    }

    override func invalidateVisibleRowFocusRings() {
        super.invalidateVisibleRowFocusRings()
        enumerateAvailableRowViews { rowView, _ in
            if let cellView = rowView.view(atColumn: 0) as? NSView {
                cellView.needsDisplay = true
            }
        }
    }
}

private struct HexRowMetrics {
    let font: NSFont
    let charAdvance: CGFloat
    let offsetX: CGFloat
    let offsetWidth: CGFloat
    let hexX: CGFloat
    let hexWidth: CGFloat
    let asciiX: CGFloat
    let asciiWidth: CGFloat
    let requiredWidth: CGFloat
    let bytesPerRow: Int

    @MainActor
    static func compute(
        width: CGFloat,
        bytesPerRow: Int,
        offsetHexDigits: Int,
        baseFontSize: CGFloat,
        allowCompactFit: Bool = false
    ) -> HexRowMetrics {
        let padX: CGFloat = bytesPerRow == 8 ? 6 : 10
        let colGap: CGFloat = bytesPerRow == 8 ? 8 : 14
        let hexChars = bytesPerRow == 16 ? (16 * 3) : (8 * 3 - 1)
        let totalChars = CGFloat(offsetHexDigits + hexChars + bytesPerRow)
        let usableWidth = max(100, width - padX * 2 - colGap * 2)

        var font = DesignTokens.fontMonospace(baseFontSize)
        var advance = max(4.0, ("0" as NSString).size(withAttributes: [.font: font]).width)
        if allowCompactFit && totalChars * advance > usableWidth {
            let ratio = usableWidth / max(1, totalChars * advance)
            let fittedSize = max(7.5, floor(font.pointSize * ratio * 2) / 2)
            font = NSFont.monospacedSystemFont(ofSize: fittedSize, weight: .regular)
            advance = max(3.5, ("0" as NSString).size(withAttributes: [.font: font]).width)
        }

        let offsetWidth = ceil(CGFloat(offsetHexDigits) * advance)
        let hexWidth = ceil(CGFloat(hexChars) * advance)
        let asciiWidth = ceil(CGFloat(bytesPerRow) * advance)

        let offsetX = padX
        let hexX = offsetX + offsetWidth + colGap
        let asciiX = hexX + hexWidth + colGap
        let requiredWidth = ceil(asciiX + asciiWidth + padX)

        return HexRowMetrics(
            font: font,
            charAdvance: advance,
            offsetX: offsetX,
            offsetWidth: offsetWidth,
            hexX: hexX,
            hexWidth: hexWidth,
            asciiX: asciiX,
            asciiWidth: asciiWidth,
            requiredWidth: requiredWidth,
            bytesPerRow: bytesPerRow
        )
    }

    func hexByteRect(index: Int, rowHeight: CGFloat) -> NSRect {
        let groupExtra: CGFloat = (bytesPerRow == 16 && index >= 8) ? charAdvance : 0
        let x = hexX + CGFloat(index * 3) * charAdvance + groupExtra
        return NSRect(x: x, y: 1, width: charAdvance * 2.15, height: max(1, rowHeight - 2))
    }

    func asciiCharRect(index: Int, rowHeight: CGFloat) -> NSRect {
        let x = asciiX + CGFloat(index) * charAdvance
        return NSRect(x: x, y: 1, width: charAdvance, height: max(1, rowHeight - 2))
    }

    func byteIndex(at localX: CGFloat, byteCount: Int) -> Int? {
        guard byteCount > 0 else { return nil }
        if localX >= hexX && localX <= hexX + hexWidth {
            for i in 0..<byteCount {
                let r = hexByteRect(index: i, rowHeight: 16)
                if localX >= r.minX - charAdvance * 0.45 && localX <= r.maxX + charAdvance * 0.55 {
                    return i
                }
            }
            return min(byteCount - 1, max(0, Int((localX - hexX) / max(1, charAdvance * 3))))
        }
        if localX >= asciiX && localX <= asciiX + asciiWidth {
            let idx = Int((localX - asciiX) / max(1, charAdvance))
            if idx >= 0 && idx < byteCount {
                return idx
            }
        }
        return nil
    }
}

@MainActor
private final class HexRowCellView: NSTableCellView {

    var onBytePointerDown: ((Int64, Bool) -> Void)?
    var onBytePointerDragged: ((Int64) -> Void)?

    private var rowData: HexInspectionService.FormattedRow?
    private var offsetHexDigits: Int = 8
    private var baseFontSize: CGFloat = 11.5
    private var allowCompactFit: Bool = false
    private var selectedByteRange: Range<Int64>?
    private var focusedByteOffset: Int64?
    private var highlightedMatchRange: Range<Int64>?
    private(set) var isPlaceholder: Bool = false
    private var placeholderByteCount: Int = 0

    override var isFlipped: Bool { true }

    func configure(
        row: HexInspectionService.FormattedRow,
        offsetHexDigits: Int,
        baseFontSize: CGFloat,
        allowCompactFit: Bool,
        selectedByteRange: Range<Int64>?,
        focusedByteOffset: Int64?,
        highlightedMatchRange: Range<Int64>?,
        isPlaceholder: Bool = false,
        placeholderByteCount: Int = 0
    ) {
        self.rowData = row
        self.offsetHexDigits = offsetHexDigits
        self.baseFontSize = baseFontSize
        self.allowCompactFit = allowCompactFit
        self.selectedByteRange = selectedByteRange
        self.focusedByteOffset = focusedByteOffset
        self.highlightedMatchRange = highlightedMatchRange
        self.isPlaceholder = isPlaceholder
        self.placeholderByteCount = placeholderByteCount
        updateAccessibilityMetadata(row: row, selectedByteRange: selectedByteRange)
        needsDisplay = true
    }

    private func updateAccessibilityMetadata(
        row: HexInspectionService.FormattedRow,
        selectedByteRange: Range<Int64>?
    ) {
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        let labelFormat = GotooL10n.text(
            "hex.a11y.rowLabel",
            defaultValue: "Offset 0x%@, Hex %@, ASCII %@"
        )
        setAccessibilityLabel(String(format: labelFormat, row.offsetText, row.hexText, row.asciiText))

        let rowStart = row.offset
        let rowEnd = row.offset + Int64(row.bytes.count)
        if let sel = selectedByteRange, !row.bytes.isEmpty {
            let selLow = max(rowStart, sel.lowerBound)
            let selHigh = min(rowEnd, sel.upperBound)
            if selLow < selHigh {
                if selHigh - selLow == 1 {
                    let singleFmt = GotooL10n.text(
                        "hex.a11y.rowSelectionSingle",
                        defaultValue: "Selected byte 0x%llX"
                    )
                    setAccessibilityValue(String(format: singleFmt, selLow))
                } else {
                    let rangeFmt = GotooL10n.text(
                        "hex.a11y.rowSelectionRange",
                        defaultValue: "Selected bytes 0x%llX to 0x%llX"
                    )
                    setAccessibilityValue(String(format: rangeFmt, selLow, selHigh - 1))
                }
            } else {
                setAccessibilityValue(nil)
            }
        } else {
            setAccessibilityValue(nil)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard !isPlaceholder, let rowData else {
            super.mouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let metrics = HexRowMetrics.compute(
            width: bounds.width,
            bytesPerRow: rowData.bytesPerRow,
            offsetHexDigits: offsetHexDigits,
            baseFontSize: baseFontSize,
            allowCompactFit: allowCompactFit
        )
        if let idx = metrics.byteIndex(at: point.x, byteCount: rowData.bytes.count) {
            let extend = event.modifierFlags.contains(.shift)
            onBytePointerDown?(rowData.offset + Int64(idx), extend)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isPlaceholder, let rowData else {
            super.mouseDragged(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let metrics = HexRowMetrics.compute(
            width: bounds.width,
            bytesPerRow: rowData.bytesPerRow,
            offsetHexDigits: offsetHexDigits,
            baseFontSize: baseFontSize,
            allowCompactFit: allowCompactFit
        )
        if let idx = metrics.byteIndex(at: point.x, byteCount: rowData.bytes.count) {
            onBytePointerDragged?(rowData.offset + Int64(idx))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let rowData else { return }

        let theme = AppState.shared.resolvedTheme
        let metrics = HexRowMetrics.compute(
            width: bounds.width,
            bytesPerRow: rowData.bytesPerRow,
            offsetHexDigits: offsetHexDigits,
            baseFontSize: baseFontSize,
            allowCompactFit: allowCompactFit
        )

        let lineHeight = ceil(metrics.font.ascender - metrics.font.descender)
        let textY = floor((bounds.height - lineHeight) / 2)

        // Draw synchronized highlights for match range and selection range in both Hex and ASCII columns
        for idx in 0..<rowData.bytes.count {
            let byteOffset = rowData.offset + Int64(idx)
            let isSelected = selectedByteRange?.contains(byteOffset) == true
            let isMatch = highlightedMatchRange?.contains(byteOffset) == true
            guard isSelected || isMatch else { continue }

            let fillColor = isSelected ? theme.rowSelected : theme.searchHit
            fillColor.setFill()
            let hexRect = metrics.hexByteRect(index: idx, rowHeight: bounds.height)
            NSBezierPath(roundedRect: hexRect, xRadius: 2.5, yRadius: 2.5).fill()
            let asciiRect = metrics.asciiCharRect(index: idx, rowHeight: bounds.height)
            NSBezierPath(roundedRect: asciiRect, xRadius: 2.0, yRadius: 2.0).fill()
        }

        // Draw visible focus border around the active byte in both Hex and ASCII columns during keyboard focus
        if let tableView = superview?.superview as? GotooAccessibleTableView,
            tableView.isKeyboardFocused,
            let focusedByteOffset,
            focusedByteOffset >= rowData.offset
        {
            let focusIdx = Int(focusedByteOffset - rowData.offset)
            if focusIdx >= 0 && focusIdx < rowData.bytes.count {
                let hexRect = metrics.hexByteRect(index: focusIdx, rowHeight: bounds.height)
                GotooFocusableView.drawFocusRing(in: hexRect, cornerRadius: 2.5, lineWidth: 1.5)
                let asciiRect = metrics.asciiCharRect(index: focusIdx, rowHeight: bounds.height)
                GotooFocusableView.drawFocusRing(in: asciiRect, cornerRadius: 2.0, lineWidth: 1.5)
            }
        }

        // Offset column
        let offsetAttrs: [NSAttributedString.Key: Any] = [
            .font: metrics.font,
            .foregroundColor: theme.inkTertiary,
        ]
        (rowData.offsetText as NSString).draw(
            at: NSPoint(x: metrics.offsetX, y: textY),
            withAttributes: offsetAttrs
        )

        // Hex bytes & ASCII columns
        let primaryAttrs: [NSAttributedString.Key: Any] = [
            .font: metrics.font,
            .foregroundColor: theme.inkPrimary,
        ]
        let dimAttrs: [NSAttributedString.Key: Any] = [
            .font: metrics.font,
            .foregroundColor: theme.inkTertiary,
        ]
        if isPlaceholder {
            for idx in 0..<placeholderByteCount {
                let hexRect = metrics.hexByteRect(index: idx, rowHeight: bounds.height)
                ("··" as NSString).draw(
                    at: NSPoint(x: hexRect.minX, y: textY),
                    withAttributes: dimAttrs
                )
                let asciiRect = metrics.asciiCharRect(index: idx, rowHeight: bounds.height)
                ("·" as NSString).draw(
                    at: NSPoint(x: asciiRect.minX, y: textY),
                    withAttributes: dimAttrs
                )
            }
            return
        }
        let asciiChars = Array(rowData.asciiText)
        for idx in 0..<rowData.bytes.count {
            let b = rowData.bytes[idx]
            let hexPair = String(format: "%02X", b)
            let hexRect = metrics.hexByteRect(index: idx, rowHeight: bounds.height)
            (hexPair as NSString).draw(
                at: NSPoint(x: hexRect.minX, y: textY),
                withAttributes: b == 0 ? dimAttrs : primaryAttrs
            )

            if idx < asciiChars.count {
                let ch = String(asciiChars[idx])
                let isPrintable = (b >= 0x20 && b <= 0x7E)
                let asciiRect = metrics.asciiCharRect(index: idx, rowHeight: bounds.height)
                (ch as NSString).draw(
                    at: NSPoint(x: asciiRect.minX, y: textY),
                    withAttributes: isPrintable ? primaryAttrs : dimAttrs
                )
            }
        }
    }
}
