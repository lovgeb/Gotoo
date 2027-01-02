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

    public private(set) var currentURL: URL?
    public private(set) var fileSize: Int64 = 0
    public private(set) var activeBytesPerRow: Int = 16
    public private(set) var selectedByteRange: Range<Int64>?
    public private(set) var highlightedMatchRange: Range<Int64>?
    public private(set) var searchMode: HexInspectionService.SearchMode = .hex
    public private(set) var lastStatusMessage: String = ""

    public var cachedPageCountForTesting: Int { pageCache.cachedPageCount }
    public var cachedByteCountForTesting: Int { pageCache.cachedByteCount }
    public var rowCountForTesting: Int { totalRowCount }
    public var tableViewForTesting: NSTableView { tableView }
    public var toolbarVisibleForTesting: Bool { !toolbarContainer.isHidden }
    public var hasHorizontalScrollerForTesting: Bool { scrollView.hasHorizontalScroller }
    private(set) var metricsRecomputeCountForTesting: Int = 0
    private(set) var visibleRowReloadCountForTesting: Int = 0
    private(set) var inPlaceSelectionUpdateCountForTesting: Int = 0
    private(set) var inPlaceSelectionDisplayCountForTesting: Int = 0
    var cachedRowMetricsForTesting: HexRowMetrics? { cachedRowMetrics }
    var cachedRowStyleGenerationForTesting: Int { styleGeneration }

    func visibleCellForTesting(row: Int) -> HexRowCellView? {
        guard tableView.numberOfColumns > 0, row >= 0, row < tableView.numberOfRows else { return nil }
        return tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? HexRowCellView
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
    private var cachedRowMetrics: HexRowMetrics?
    private var cachedRowStyle: HexRowTextStyle?
    private var styleGeneration: Int = 0
    nonisolated(unsafe) private var searchTask: Task<Void, Never>?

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
        offsetField.onSubmit = { [weak self] _ in
            self?.actJumpToOffset()
        }
        toolbarContainer.addSubview(offsetField)

        configureToolbarButton(jumpBtn, action: #selector(actJumpToOffset))
        toolbarContainer.addSubview(jumpBtn)

        searchField.placeholderString = GotooL10n.text("hex.placeholder.searchHex", defaultValue: "Hex bytes (e.g. 4D 5A)")
        searchField.font = DesignTokens.fontMonospace(11.0)
        searchField.onSubmit = { [weak self] _ in
            self?.actFindNext()
        }
        toolbarContainer.addSubview(searchField)

        configureToolbarButton(searchModeBtn, action: #selector(actToggleSearchMode))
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
        tableView.onNavigationKeyDown = { [weak self] event in
            self?.onNavigationKeyDown?(event) ?? false
        }
        GotooAccessibilityHelpers.labelTable(
            tableView,
            label: GotooL10n.text("hex.a11y.table", defaultValue: "Hexadecimal byte table"),
            help: GotooL10n.text("hex.a11y.tableHelp", defaultValue: "Click or drag bytes to select and copy as hex or ASCII")
        )

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        addSubview(scrollView)

        emptyStateLabel.alignment = .center
        emptyStateLabel.isHidden = true
        addSubview(emptyStateLabel)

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

    /// Loads a local materialized regular file by reading only page 0 (64 KiB) via `POSIXRegularFileIO`.
    @discardableResult
    public func load(url: URL) -> Bool {
        cancelSearch()
        selectedByteRange = nil
        highlightedMatchRange = nil
        selectionAnchorByte = nil
        lastSearchOffset = 0
        setStatusMessage("")

        do {
            let size = try pageCache.open(url: url)
            currentURL = url
            fileSize = size
            offsetHexDigits = HexInspectionService.offsetHexDigits(forFileSize: size)
            updateEffectiveBytesPerRow(forceReload: false)
            _ = ensureCachedRowMetricsAndStyle()
            recomputeRowCount()
            updateEmptyStateVisibility()
            copyHexBtn.isEnabled = false
            copyASCIIBtn.isEnabled = false
            tableView.reloadData()
            if totalRowCount > 0 {
                tableView.scrollRowToVisible(0)
            }
            needsLayout = true
            return true
        } catch {
            clear()
            emptyStateLabel.stringValue = GotooL10n.text(
                "hex.empty.unreadable",
                defaultValue: "Unable to read local regular file"
            )
            emptyStateLabel.isHidden = false
            scrollView.isHidden = true
            headerBar.isHidden = true
            headerDivider.isHidden = true
            return false
        }
    }

    public func clear() {
        cancelSearch()
        pageCache.reset()
        currentURL = nil
        fileSize = 0
        totalRowCount = 0
        selectedByteRange = nil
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

    public func selectByteRange(_ range: Range<Int64>?) {
        let clampedRange: Range<Int64>?
        if let range, fileSize > 0 {
            let lower = max(0, min(fileSize - 1, range.lowerBound))
            let upper = max(lower + 1, min(fileSize, range.upperBound))
            clampedRange = lower..<upper
        } else {
            clampedRange = nil
        }

        let previousRange = selectedByteRange
        guard clampedRange != previousRange else { return }
        selectedByteRange = clampedRange

        let hasSelection = selectedByteRange != nil
        copyHexBtn.isEnabled = hasSelection
        copyASCIIBtn.isEnabled = hasSelection
        updateVisibleCellsInPlace(previousRange: previousRange, newRange: clampedRange)
        onSelectionChanged?(selectedByteRange)
    }

    /// Jumps to a parsed byte offset (`0x...` or decimal), selects that byte, and scrolls its row into view.
    @discardableResult
    public func jumpToOffset(input: String) -> Bool {
        guard currentURL != nil, let offset = HexInspectionService.parseOffset(input, fileSize: fileSize) else {
            setStatusMessage(GotooL10n.text("hex.status.invalidOffset", defaultValue: "Invalid offset"))
            return false
        }
        scrollToByteOffset(offset, highlightLength: 1)
        let format = GotooL10n.text("hex.status.jumpedToOffset", defaultValue: "Offset 0x%llX")
        setStatusMessage(String(format: format, offset))
        return true
    }

    public func scrollToByteOffset(_ offset: Int64, highlightLength: Int = 1) {
        guard fileSize > 0, offset >= 0, offset < fileSize else { return }
        let row = Int(offset / Int64(activeBytesPerRow))
        if row >= 0 && row < totalRowCount {
            tableView.scrollRowToVisible(row)
        }
        let end = min(fileSize, offset + Int64(max(1, highlightLength)))
        selectByteRange(offset..<end)
    }

    public func selectedHexString() -> String? {
        guard let range = selectedByteRange else { return nil }
        let count = Int(min(Int64(1024 * 1024), range.upperBound - range.lowerBound))
        guard count > 0 else { return nil }
        let bytes = pageCache.bytes(at: range.lowerBound, length: count)
        guard !bytes.isEmpty else { return nil }
        return HexInspectionService.formatHexSelection(bytes, uppercase: true)
    }

    public func selectedASCIIString() -> String? {
        guard let range = selectedByteRange else { return nil }
        let count = Int(min(Int64(1024 * 1024), range.upperBound - range.lowerBound))
        guard count > 0 else { return nil }
        let bytes = pageCache.bytes(at: range.lowerBound, length: count)
        guard !bytes.isEmpty else { return nil }
        return HexInspectionService.formatASCIISelection(bytes)
    }

    @discardableResult
    public func copySelectedAsHex() -> Bool {
        guard let text = selectedHexString() else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        setStatusMessage(GotooL10n.text("hex.status.copiedHex", defaultValue: "Copied Hex"))
        return true
    }

    @discardableResult
    public func copySelectedAsASCII() -> Bool {
        guard let text = selectedASCIIString() else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        setStatusMessage(GotooL10n.text("hex.status.copiedASCII", defaultValue: "Copied ASCII"))
        return true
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
        searchModeBtn.invalidateIntrinsicContentSize()
        needsLayout = true
    }

    @objc private func actFindNext() {
        guard let url = currentURL else { return }
        let query = searchField.stringValue
        let mode = searchMode
        guard let pattern = HexInspectionService.targetBytes(for: query, mode: mode) else {
            setStatusMessage(GotooL10n.text("hex.status.invalidPattern", defaultValue: "Invalid pattern"))
            return
        }

        cancelSearch()
        let startAt = lastSearchOffset < fileSize ? lastSearchOffset : 0
        setStatusMessage(GotooL10n.text("hex.status.searching", defaultValue: "Searching…"))

        searchTask = Task { @MainActor [weak self] in
            let detached = Task.detached(priority: .userInitiated) { () -> Result<Int64?, Error> in
                do {
                    let found = try await HexInspectionService.searchBytes(
                        in: url,
                        pattern: pattern,
                        startingAt: startAt
                    )
                    return .success(found)
                } catch {
                    return .failure(error)
                }
            }
            let result = await withTaskCancellationHandler {
                await detached.value
            } onCancel: {
                detached.cancel()
            }
            guard let self, !Task.isCancelled, self.currentURL == url else { return }
            self.searchTask = nil

            switch result {
            case .success(let matchOffset):
                let previousMatch = self.highlightedMatchRange
                if let matchOffset {
                    let newMatch = matchOffset..<min(self.fileSize, matchOffset + Int64(pattern.count))
                    self.highlightedMatchRange = newMatch
                    self.lastSearchOffset = min(self.fileSize, matchOffset + 1)
                    self.scrollToByteOffset(matchOffset, highlightLength: pattern.count)
                    self.updateVisibleCellsInPlace(previousRange: previousMatch, newRange: newMatch)
                    let format = GotooL10n.text("hex.status.foundAtOffset", defaultValue: "Match at 0x%llX")
                    self.setStatusMessage(String(format: format, matchOffset))
                } else {
                    self.highlightedMatchRange = nil
                    self.lastSearchOffset = 0
                    self.updateVisibleCellsInPlace(previousRange: previousMatch, newRange: nil)
                    self.setStatusMessage(GotooL10n.text("hex.status.notFound", defaultValue: "Not found"))
                }
            case .failure:
                self.setStatusMessage(GotooL10n.text("hex.status.searchFailed", defaultValue: "Search failed"))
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

    public override func layout() {
        super.layout()
        updateEffectiveBytesPerRow(forceReload: true)

        let b = bounds
        var topY = b.height

        if showsToolbar {
            let barH = DesignTokens.scaledDimension(34)
            topY = max(0, topY - barH)
            toolbarContainer.frame = NSRect(x: 0, y: topY, width: b.width, height: barH)
            layoutToolbarControls()
            let divH = DesignTokens.strokeHairline
            topY = max(0, topY - divH)
            toolbarDivider.frame = NSRect(x: 0, y: topY, width: b.width, height: divH)
        } else {
            toolbarContainer.frame = .zero
            toolbarDivider.frame = .zero
        }

        let headerH = DesignTokens.scaledDimension(22)
        topY = max(0, topY - headerH)
        headerBar.frame = NSRect(x: 0, y: topY, width: b.width, height: headerH)

        let hDivH = DesignTokens.strokeHairline
        topY = max(0, topY - hDivH)
        headerDivider.frame = NSRect(x: 0, y: topY, width: b.width, height: hDivH)

        let contentRect = NSRect(x: 0, y: 0, width: b.width, height: max(0, topY))
        scrollView.frame = contentRect
        if let col = rowColumn {
            let targetWidth = max(120, scrollView.contentSize.width)
            col.width = targetWidth
        }

        let previousMetrics = cachedRowMetrics
        let (metrics, style) = ensureCachedRowMetricsAndStyle()
        layoutHeaderLabels(using: metrics)
        if previousMetrics != metrics {
            propagateMetricsAndStyleToVisibleCells(metrics: metrics, style: style)
        }

        let labelH = DesignTokens.scaledDimension(22)
        emptyStateLabel.frame = NSRect(
            x: 12,
            y: max(0, contentRect.midY - labelH / 2),
            width: max(0, b.width - 24),
            height: labelH
        )
    }

    private func layoutToolbarControls() {
        let tb = toolbarContainer.bounds
        let padX: CGFloat = 10
        let gap: CGFloat = 6
        let controlH = min(DesignTokens.scaledDimension(24), max(20, tb.height - 8))
        let y = floor((tb.height - controlH) / 2)

        var x = padX
        let offsetW = min(116, max(74, floor(tb.width * 0.16)))
        offsetField.frame = NSRect(x: x, y: y, width: offsetW, height: controlH)
        x += offsetW + gap

        let jumpW = ceil(jumpBtn.intrinsicContentSize.width)
        jumpBtn.frame = NSRect(x: x, y: y, width: jumpW, height: controlH)
        x += jumpW + gap * 1.5

        let copyASCIIW = ceil(copyASCIIBtn.intrinsicContentSize.width)
        let copyHexW = ceil(copyHexBtn.intrinsicContentSize.width)
        let findW = ceil(findNextBtn.intrinsicContentSize.width)
        let modeW = ceil(searchModeBtn.intrinsicContentSize.width)
        let rightClusterW = copyHexW + gap + copyASCIIW
        let availableForSearch = max(80, tb.width - padX - rightClusterW - gap - x - modeW - findW - gap * 3)
        let searchW = min(210, availableForSearch)

        searchField.frame = NSRect(x: x, y: y, width: searchW, height: controlH)
        x += searchW + gap

        searchModeBtn.frame = NSRect(x: x, y: y, width: modeW, height: controlH)
        x += modeW + gap

        findNextBtn.frame = NSRect(x: x, y: y, width: findW, height: controlH)
        x += findW + gap

        let rightStart = max(x, tb.width - padX - rightClusterW)
        copyHexBtn.frame = NSRect(x: rightStart, y: y, width: copyHexW, height: controlH)
        copyASCIIBtn.frame = NSRect(x: rightStart + copyHexW + gap, y: y, width: copyASCIIW, height: controlH)

        let statusW = max(0, rightStart - x - gap)
        if statusW > 36 {
            statusLabel.isHidden = false
            statusLabel.frame = NSRect(x: x, y: y, width: statusW, height: controlH)
        } else {
            statusLabel.isHidden = true
            statusLabel.frame = .zero
        }
    }

    private func layoutHeaderLabels(using cachedMetrics: HexRowMetrics) {
        let hb = headerBar.bounds
        let headerWidth = max(120, hb.width)
        let metrics: HexRowMetrics
        if abs(headerWidth - cachedMetrics.width) <= 0.5,
            cachedMetrics.bytesPerRow == activeBytesPerRow,
            cachedMetrics.offsetHexDigits == effectiveOffsetDigits()
        {
            metrics = cachedMetrics
        } else {
            metrics = HexRowMetrics.compute(
                width: headerWidth,
                bytesPerRow: activeBytesPerRow,
                offsetHexDigits: effectiveOffsetDigits(),
                baseFontSize: baseMonoFontSize
            )
            metricsRecomputeCountForTesting += 1
        }
        offsetHeaderLabel.frame = NSRect(x: metrics.offsetX, y: 0, width: metrics.offsetWidth, height: hb.height)
        hexHeaderLabel.frame = NSRect(x: metrics.hexX, y: 0, width: metrics.hexWidth, height: hb.height)
        asciiHeaderLabel.frame = NSRect(x: metrics.asciiX, y: 0, width: metrics.asciiWidth, height: hb.height)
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
        _ = ensureCachedRowMetricsAndStyle(forceStyle: true)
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
            btn.invalidateIntrinsicContentSize()
        }
        _ = ensureCachedRowMetricsAndStyle(forceMetrics: true, forceStyle: true)
        needsLayout = true
        refreshVisibleRows()
    }

    public override func keyDown(with event: NSEvent) {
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
        let rowBytes = pageCache.bytes(at: rowOffset, length: activeBytesPerRow)
        let formatted = HexInspectionService.formatRow(
            bytes: rowBytes[...],
            baseOffset: rowOffset,
            bytesPerRow: activeBytesPerRow,
            uppercaseHex: true,
            offsetHexDigits: effectiveOffsetDigits(),
            insertEightByteGroupGap: activeBytesPerRow == 16
        )

        let (metrics, style) = ensureCachedRowMetricsAndStyle()
        cell.configure(
            row: formatted,
            offsetHexDigits: effectiveOffsetDigits(),
            baseFontSize: baseMonoFontSize,
            metrics: metrics,
            style: style,
            selectedByteRange: selectedByteRange,
            highlightedMatchRange: highlightedMatchRange
        )
        cell.onBytePointerDown = { [weak self] byteOffset, extend in
            self?.handleBytePointerDown(at: byteOffset, extend: extend)
        }
        cell.onBytePointerDragged = { [weak self] byteOffset in
            self?.handleBytePointerDragged(to: byteOffset)
        }
        return cell
    }

    // MARK: - Internal Helpers

    private func handleBytePointerDown(at byteOffset: Int64, extend: Bool) {
        window?.makeFirstResponder(tableView)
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
        _ = ensureCachedRowMetricsAndStyle()
        recomputeRowCount()
        if forceReload {
            tableView.reloadData()
            needsLayout = true
        }
    }

    private func effectiveRowWidth() -> CGFloat {
        let contentWidth = scrollView.contentSize.width
        if contentWidth > 0 {
            return max(120, contentWidth)
        }
        return max(120, bounds.width)
    }

    @discardableResult
    private func ensureCachedRowMetricsAndStyle(
        forceMetrics: Bool = false,
        forceStyle: Bool = false
    ) -> (HexRowMetrics, HexRowTextStyle) {
        let width = effectiveRowWidth()
        let digits = effectiveOffsetDigits()

        let metrics: HexRowMetrics
        let metricsRecomputed: Bool
        if !forceMetrics,
            let existing = cachedRowMetrics,
            abs(existing.width - width) <= 0.5,
            existing.bytesPerRow == activeBytesPerRow,
            existing.offsetHexDigits == digits,
            existing.baseFontSize == baseMonoFontSize
        {
            metrics = existing
            metricsRecomputed = false
        } else {
            metrics = HexRowMetrics.compute(
                width: width,
                bytesPerRow: activeBytesPerRow,
                offsetHexDigits: digits,
                baseFontSize: baseMonoFontSize
            )
            cachedRowMetrics = metrics
            metricsRecomputeCountForTesting += 1
            metricsRecomputed = true
        }

        let style: HexRowTextStyle
        if !forceStyle, !metricsRecomputed, let existingStyle = cachedRowStyle {
            style = existingStyle
        } else {
            styleGeneration += 1
            style = HexRowTextStyle.make(
                font: metrics.font,
                theme: AppState.shared.resolvedTheme,
                generation: styleGeneration
            )
            cachedRowStyle = style
        }

        return (metrics, style)
    }

    private func propagateMetricsAndStyleToVisibleCells(metrics: HexRowMetrics, style: HexRowTextStyle) {
        guard tableView.numberOfColumns > 0, tableView.numberOfRows > 0 else { return }
        let visibleRange = tableView.rows(in: tableView.visibleRect)
        guard visibleRange.length > 0 else { return }
        let start = visibleRange.location
        let end = min(tableView.numberOfRows, visibleRange.location + visibleRange.length)
        guard start < end else { return }
        for row in start..<end {
            if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? HexRowCellView {
                cell.updateMetricsAndStyle(metrics, style: style)
            }
        }
    }

    private func rowRange(for byteRange: Range<Int64>) -> Range<Int>? {
        guard !byteRange.isEmpty, activeBytesPerRow > 0 else { return nil }
        let width64 = Int64(activeBytesPerRow)
        let firstRow = max(0, Int(byteRange.lowerBound / width64))
        let lastRow = max(firstRow, Int((byteRange.upperBound - 1) / width64))
        return firstRow..<(lastRow + 1)
    }

    private func changedByteRanges(from oldRange: Range<Int64>?, to newRange: Range<Int64>?) -> [Range<Int64>] {
        switch (oldRange, newRange) {
        case (nil, nil):
            return []
        case (let old?, nil):
            return old.isEmpty ? [] : [old]
        case (nil, let new?):
            return new.isEmpty ? [] : [new]
        case (let old?, let new?):
            if old == new {
                return []
            }
            if old.upperBound <= new.lowerBound || new.upperBound <= old.lowerBound {
                var ranges: [Range<Int64>] = []
                if !old.isEmpty {
                    ranges.append(old)
                }
                if !new.isEmpty {
                    ranges.append(new)
                }
                return ranges
            }
            var ranges: [Range<Int64>] = []
            let leftLow = min(old.lowerBound, new.lowerBound)
            let leftHigh = max(old.lowerBound, new.lowerBound)
            if leftLow < leftHigh {
                ranges.append(leftLow..<leftHigh)
            }
            let rightLow = min(old.upperBound, new.upperBound)
            let rightHigh = max(old.upperBound, new.upperBound)
            if rightLow < rightHigh {
                ranges.append(rightLow..<rightHigh)
            }
            return ranges
        }
    }

    private func updateVisibleCellsInPlace(previousRange: Range<Int64>?, newRange: Range<Int64>?) {
        guard tableView.numberOfColumns > 0, tableView.numberOfRows > 0 else { return }
        let visibleRange = tableView.rows(in: tableView.visibleRect)
        guard visibleRange.length > 0 else { return }
        let visibleStart = visibleRange.location
        let visibleEnd = min(tableView.numberOfRows, visibleRange.location + visibleRange.length)
        guard visibleStart < visibleEnd else { return }

        var unionRows = IndexSet()
        if let old = previousRange, let rows = rowRange(for: old) {
            let lower = max(rows.lowerBound, visibleStart)
            let upper = min(rows.upperBound, visibleEnd)
            if lower < upper {
                unionRows.insert(integersIn: lower..<upper)
            }
        }
        if let new = newRange, let rows = rowRange(for: new) {
            let lower = max(rows.lowerBound, visibleStart)
            let upper = min(rows.upperBound, visibleEnd)
            if lower < upper {
                unionRows.insert(integersIn: lower..<upper)
            }
        }
        guard !unionRows.isEmpty else { return }

        var changedRows = IndexSet()
        for byteRange in changedByteRanges(from: previousRange, to: newRange) {
            if let rows = rowRange(for: byteRange) {
                let lower = max(rows.lowerBound, visibleStart)
                let upper = min(rows.upperBound, visibleEnd)
                if lower < upper {
                    changedRows.insert(integersIn: lower..<upper)
                }
            }
        }

        for row in unionRows {
            guard let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? HexRowCellView else {
                continue
            }
            let shouldRedraw = changedRows.contains(row)
            cell.updateSelection(
                selectedByteRange: selectedByteRange,
                highlightedMatchRange: highlightedMatchRange,
                markNeedsDisplay: shouldRedraw
            )
            inPlaceSelectionUpdateCountForTesting += 1
            if shouldRedraw {
                inPlaceSelectionDisplayCountForTesting += 1
            }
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
        visibleRowReloadCountForTesting += 1
        let rowIndexes = IndexSet(integersIn: visibleRange.location..<(visibleRange.location + visibleRange.length))
        tableView.reloadData(forRowIndexes: rowIndexes, columnIndexes: IndexSet(integer: 0))
    }

    private func setStatusMessage(_ message: String) {
        lastStatusMessage = message
        statusLabel.stringValue = message
    }
}

// MARK: - Supporting Table & Cell Views

@MainActor
private final class HexNSTableView: NSTableView {
    var onCopyAction: (() -> Void)?
    var onNavigationKeyDown: ((NSEvent) -> Bool)?

    @objc func copy(_ sender: Any?) {
        onCopyAction?()
    }

    override func keyDown(with event: NSEvent) {
        if onNavigationKeyDown?(event) == true {
            return
        }
        super.keyDown(with: event)
    }
}

struct HexRowMetrics: Equatable {
    let width: CGFloat
    let bytesPerRow: Int
    let offsetHexDigits: Int
    let baseFontSize: CGFloat
    let font: NSFont
    let charAdvance: CGFloat
    let lineHeight: CGFloat
    let offsetX: CGFloat
    let offsetWidth: CGFloat
    let hexX: CGFloat
    let hexWidth: CGFloat
    let asciiX: CGFloat
    let asciiWidth: CGFloat

    @MainActor
    static var computeCountForTesting: Int = 0

    @MainActor
    static func compute(
        width: CGFloat,
        bytesPerRow: Int,
        offsetHexDigits: Int,
        baseFontSize: CGFloat
    ) -> HexRowMetrics {
        computeCountForTesting += 1
        let clampedWidth = max(120, width)
        let padX: CGFloat = bytesPerRow == 8 ? 6 : 10
        let colGap: CGFloat = bytesPerRow == 8 ? 8 : 14
        let hexChars = bytesPerRow == 16 ? (16 * 3) : (8 * 3 - 1)
        let totalChars = CGFloat(offsetHexDigits + hexChars + bytesPerRow)
        let usableWidth = max(100, clampedWidth - padX * 2 - colGap * 2)

        var font = DesignTokens.fontMonospace(baseFontSize)
        var advance = max(4.0, ("0" as NSString).size(withAttributes: [.font: font]).width)
        if totalChars * advance > usableWidth {
            let ratio = usableWidth / max(1, totalChars * advance)
            let fittedSize = max(7.5, floor(font.pointSize * ratio * 2) / 2)
            font = NSFont.monospacedSystemFont(ofSize: fittedSize, weight: .regular)
            advance = max(3.5, ("0" as NSString).size(withAttributes: [.font: font]).width)
        }

        let lineHeight = ceil(font.ascender - font.descender)
        let offsetWidth = ceil(CGFloat(offsetHexDigits) * advance)
        let hexWidth = ceil(CGFloat(hexChars) * advance)
        let asciiWidth = ceil(CGFloat(bytesPerRow) * advance)

        let offsetX = padX
        let hexX = offsetX + offsetWidth + colGap
        let asciiX = hexX + hexWidth + colGap

        return HexRowMetrics(
            width: clampedWidth,
            bytesPerRow: bytesPerRow,
            offsetHexDigits: offsetHexDigits,
            baseFontSize: baseFontSize,
            font: font,
            charAdvance: advance,
            lineHeight: lineHeight,
            offsetX: offsetX,
            offsetWidth: offsetWidth,
            hexX: hexX,
            hexWidth: hexWidth,
            asciiX: asciiX,
            asciiWidth: asciiWidth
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
struct HexRowTextStyle {
    let generation: Int
    let font: NSFont
    let inkPrimary: NSColor
    let inkTertiary: NSColor
    let rowSelected: NSColor
    let searchHit: NSColor
    let offsetAttributes: [NSAttributedString.Key: Any]
    let primaryAttributes: [NSAttributedString.Key: Any]
    let dimAttributes: [NSAttributedString.Key: Any]

    static func make(font: NSFont, theme: ResolvedTheme, generation: Int) -> HexRowTextStyle {
        let offsetAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.inkTertiary,
        ]
        let primaryAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.inkPrimary,
        ]
        let dimAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: theme.inkTertiary,
        ]
        return HexRowTextStyle(
            generation: generation,
            font: font,
            inkPrimary: theme.inkPrimary,
            inkTertiary: theme.inkTertiary,
            rowSelected: theme.rowSelected,
            searchHit: theme.searchHit,
            offsetAttributes: offsetAttrs,
            primaryAttributes: primaryAttrs,
            dimAttributes: dimAttrs
        )
    }
}

@MainActor
final class HexRowCellView: NSTableCellView {

    var onBytePointerDown: ((Int64, Bool) -> Void)?
    var onBytePointerDragged: ((Int64) -> Void)?

    private var rowData: HexInspectionService.FormattedRow?
    private var offsetHexDigits: Int = 8
    private var baseFontSize: CGFloat = 11.5
    private var cachedMetrics: HexRowMetrics?
    private var cachedStyle: HexRowTextStyle?
    private var selectedByteRange: Range<Int64>?
    private var highlightedMatchRange: Range<Int64>?

    private var cachedOffsetAttributedString: NSAttributedString?
    private var cachedHexAttributedString: NSAttributedString?
    private var cachedASCIIAttributedString: NSAttributedString?
    private var cachedStyleGeneration: Int = -1
    private var cachedFont: NSFont?

    private(set) var textDrawCallCountForTesting: Int = 0
    private(set) var highlightLoopExecutionCountForTesting: Int = 0
    private(set) var attributedStringBuildCountForTesting: Int = 0
    var cachedMetricsForTesting: HexRowMetrics? { cachedMetrics }
    var selectedByteRangeForTesting: Range<Int64>? { selectedByteRange }
    var highlightedMatchRangeForTesting: Range<Int64>? { highlightedMatchRange }
    var offsetAttributedStringForTesting: NSAttributedString? { cachedOffsetAttributedString }
    var hexAttributedStringForTesting: NSAttributedString? { cachedHexAttributedString }
    var asciiAttributedStringForTesting: NSAttributedString? { cachedASCIIAttributedString }

    override var isFlipped: Bool { true }

    func configure(
        row: HexInspectionService.FormattedRow,
        offsetHexDigits: Int,
        baseFontSize: CGFloat,
        metrics: HexRowMetrics,
        style: HexRowTextStyle,
        selectedByteRange: Range<Int64>?,
        highlightedMatchRange: Range<Int64>?
    ) {
        let rowChanged = self.rowData != row
        let styleChanged = self.cachedStyleGeneration != style.generation || self.cachedFont != style.font
        self.rowData = row
        self.offsetHexDigits = offsetHexDigits
        self.baseFontSize = baseFontSize
        self.cachedMetrics = metrics
        self.cachedStyle = style
        self.selectedByteRange = selectedByteRange
        self.highlightedMatchRange = highlightedMatchRange
        if rowChanged || styleChanged {
            invalidateAttributedStringCache()
        }
        needsDisplay = true
    }

    func updateMetricsAndStyle(_ metrics: HexRowMetrics, style: HexRowTextStyle) {
        let fontOrStyleChanged = self.cachedStyleGeneration != style.generation || self.cachedFont != style.font
        let metricsChanged = self.cachedMetrics != metrics
        self.cachedMetrics = metrics
        self.cachedStyle = style
        if fontOrStyleChanged {
            invalidateAttributedStringCache()
        }
        if metricsChanged || fontOrStyleChanged {
            needsDisplay = true
        }
    }

    func updateSelection(
        selectedByteRange: Range<Int64>?,
        highlightedMatchRange: Range<Int64>?,
        markNeedsDisplay: Bool
    ) {
        self.selectedByteRange = selectedByteRange
        self.highlightedMatchRange = highlightedMatchRange
        if markNeedsDisplay {
            needsDisplay = true
        }
    }

    private func invalidateAttributedStringCache() {
        cachedOffsetAttributedString = nil
        cachedHexAttributedString = nil
        cachedASCIIAttributedString = nil
        cachedStyleGeneration = -1
        cachedFont = nil
    }

    private func resolvedMetricsAndStyle(
        for rowData: HexInspectionService.FormattedRow
    ) -> (HexRowMetrics, HexRowTextStyle) {
        let targetWidth = max(120, bounds.width)
        if let metrics = cachedMetrics,
            let style = cachedStyle,
            abs(metrics.width - targetWidth) <= 0.5,
            metrics.bytesPerRow == rowData.bytesPerRow,
            metrics.offsetHexDigits == offsetHexDigits
        {
            return (metrics, style)
        }

        let computed = HexRowMetrics.compute(
            width: targetWidth,
            bytesPerRow: rowData.bytesPerRow,
            offsetHexDigits: offsetHexDigits,
            baseFontSize: baseFontSize
        )
        let nextGeneration = (cachedStyle?.generation ?? 0) + 1
        let style = HexRowTextStyle.make(
            font: computed.font,
            theme: AppState.shared.resolvedTheme,
            generation: nextGeneration
        )
        cachedMetrics = computed
        cachedStyle = style
        invalidateAttributedStringCache()
        return (computed, style)
    }

    private func attributedStrings(
        for rowData: HexInspectionService.FormattedRow,
        style: HexRowTextStyle
    ) -> (offset: NSAttributedString, hex: NSAttributedString, ascii: NSAttributedString) {
        if let offset = cachedOffsetAttributedString,
            let hex = cachedHexAttributedString,
            let ascii = cachedASCIIAttributedString,
            cachedStyleGeneration == style.generation,
            cachedFont == style.font
        {
            return (offset, hex, ascii)
        }

        let offsetAttr = NSAttributedString(string: rowData.offsetText, attributes: style.offsetAttributes)

        let hexAttr: NSAttributedString
        if rowData.bytes.contains(0) {
            let hexMutable = NSMutableAttributedString(string: rowData.hexText, attributes: style.primaryAttributes)
            let hexLength = hexMutable.length
            let hasGroupGap = rowData.bytesPerRow == 16
            for idx in 0..<rowData.bytes.count {
                if rowData.bytes[idx] == 0 {
                    let charOffset = idx * 3 + (hasGroupGap && idx >= 8 ? 1 : 0)
                    if charOffset + 2 <= hexLength {
                        hexMutable.addAttribute(
                            .foregroundColor,
                            value: style.inkTertiary,
                            range: NSRange(location: charOffset, length: 2)
                        )
                    }
                }
            }
            hexAttr = hexMutable
        } else {
            hexAttr = NSAttributedString(string: rowData.hexText, attributes: style.primaryAttributes)
        }

        let asciiAttr: NSAttributedString
        let hasNonPrintable = rowData.bytes.contains { $0 < 0x20 || $0 > 0x7E }
        if hasNonPrintable {
            let asciiMutable = NSMutableAttributedString(string: rowData.asciiText, attributes: style.primaryAttributes)
            let asciiLength = asciiMutable.length
            var idx = 0
            while idx < rowData.bytes.count && idx < asciiLength {
                let b = rowData.bytes[idx]
                if b < 0x20 || b > 0x7E {
                    let runStart = idx
                    idx += 1
                    while idx < rowData.bytes.count && idx < asciiLength {
                        let nextByte = rowData.bytes[idx]
                        if nextByte < 0x20 || nextByte > 0x7E {
                            idx += 1
                        } else {
                            break
                        }
                    }
                    asciiMutable.addAttribute(
                        .foregroundColor,
                        value: style.inkTertiary,
                        range: NSRange(location: runStart, length: idx - runStart)
                    )
                } else {
                    idx += 1
                }
            }
            asciiAttr = asciiMutable
        } else {
            asciiAttr = NSAttributedString(string: rowData.asciiText, attributes: style.primaryAttributes)
        }

        cachedOffsetAttributedString = offsetAttr
        cachedHexAttributedString = hexAttr
        cachedASCIIAttributedString = asciiAttr
        cachedStyleGeneration = style.generation
        cachedFont = style.font
        attributedStringBuildCountForTesting += 1
        return (offsetAttr, hexAttr, asciiAttr)
    }

    override func mouseDown(with event: NSEvent) {
        guard let rowData else {
            super.mouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let (metrics, _) = resolvedMetricsAndStyle(for: rowData)
        if let idx = metrics.byteIndex(at: point.x, byteCount: rowData.bytes.count) {
            let extend = event.modifierFlags.contains(.shift)
            onBytePointerDown?(rowData.offset + Int64(idx), extend)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let rowData else {
            super.mouseDragged(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let (metrics, _) = resolvedMetricsAndStyle(for: rowData)
        if let idx = metrics.byteIndex(at: point.x, byteCount: rowData.bytes.count) {
            onBytePointerDragged?(rowData.offset + Int64(idx))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let rowData else { return }

        let (metrics, style) = resolvedMetricsAndStyle(for: rowData)
        let textY = floor((bounds.height - metrics.lineHeight) / 2)

        // Draw synchronized highlights for match range and selection range in both Hex and ASCII columns
        if !rowData.bytes.isEmpty {
            let rowByteRange = rowData.offset..<(rowData.offset + Int64(rowData.bytes.count))
            let hasSelectionOverlap = selectedByteRange?.overlaps(rowByteRange) == true
            let hasMatchOverlap = highlightedMatchRange?.overlaps(rowByteRange) == true
            if hasSelectionOverlap || hasMatchOverlap {
                highlightLoopExecutionCountForTesting += 1
                for idx in 0..<rowData.bytes.count {
                    let byteOffset = rowData.offset + Int64(idx)
                    let isSelected = hasSelectionOverlap && (selectedByteRange?.contains(byteOffset) == true)
                    let isMatch = hasMatchOverlap && (highlightedMatchRange?.contains(byteOffset) == true)
                    guard isSelected || isMatch else { continue }

                    let fillColor = isSelected ? style.rowSelected : style.searchHit
                    fillColor.setFill()
                    let hexRect = metrics.hexByteRect(index: idx, rowHeight: bounds.height)
                    NSBezierPath(roundedRect: hexRect, xRadius: 2.5, yRadius: 2.5).fill()
                    let asciiRect = metrics.asciiCharRect(index: idx, rowHeight: bounds.height)
                    NSBezierPath(roundedRect: asciiRect, xRadius: 2.0, yRadius: 2.0).fill()
                }
            }
        }

        // Batched 3-draw rendering: Offset, Hex, and ASCII
        let strings = attributedStrings(for: rowData, style: style)
        strings.offset.draw(at: NSPoint(x: metrics.offsetX, y: textY))
        strings.hex.draw(at: NSPoint(x: metrics.hexX, y: textY))
        strings.ascii.draw(at: NSPoint(x: metrics.asciiX, y: textY))
        textDrawCallCountForTesting += 3
    }
}
