import AppKit

/// 左侧边栏（全高 SourceList 分组导航、过滤与拖拽支持）。
@MainActor
public final class SidebarView: NSView, NSTextFieldDelegate {

    public var onSelectNode: ((SidebarNode) -> Void)?
    public var onSaveWorkspace: (() -> Void)?
    public var onDeleteWorkspace: ((UUID) -> Void)?
    public var onRemoveBookmark: ((UUID) -> Void)?
    public var onAddBookmarkPath: ((URL) -> Void)?
    public var onConnectServer: ((UUID) -> Void)?
    public var onAddServer: (() -> Void)?
    public var onDeleteServer: ((UUID) -> Void)?
    public var onDropFiles: (([URL], SidebarNode, Bool) -> Void)?

    public var onAddCloudDrive: (() -> Void)?
    public var onSelectCloudAccount: ((UUID) -> Void)?
    public var onRefreshCloudQuota: ((UUID) -> Void)?
    public var onReconnectCloudAccount: ((UUID) -> Void)?
    public var onSignOutCloudAccount: ((UUID) -> Void)?
    public var onEjectVolume: ((URL) -> Void)?
    public var onSetLocationColor: ((String, String?) -> Void)?
    public var onDropToCloudAccount: ((UUID, [URL]) -> Void)?
    public var onOpenInNewTab: ((SidebarNode) -> Void)?
    public var onShowVolumeInfo: ((URL) -> Void)?

    private let filterTriggerBtn = GotooPillButton(
        title: "筛选侧栏",
        symbol: "line.3.horizontal.decrease",
        style: .ghost,
        tooltip: "筛选位置、工作区、标签"
    )
    private let filterContainer = BackgroundView(frame: .zero)
    private let filterIcon = GotooCenteredSymbolView(symbol: "line.3.horizontal.decrease", pointSize: 10.5, weight: .medium)
    private let filterField = NSTextField(frame: .zero)
    private let filterClearBtn = IconToolButton(symbol: "xmark.circle.fill", tooltip: "清除并收起筛选")
    private let scrollView = NSScrollView(frame: .zero)
    private let outline = SidebarOutlineView(frame: .zero)

    private var nodes: [SidebarNode] = []
    private var selectedPath: String?
    private var isSuppressingSelectionCallback = false
    private var isApplyingExpandState = false
    private var isFilterVisible = false
    private var collapsedSectionIDs: Set<String> = ["sec-tag"]
    public var headerHeight: CGFloat = DesignTokens.titleToolbarHeight {
        didSet {
            if oldValue != headerHeight {
                needsLayout = true
            }
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        wantsLayer = true
        clipsToBounds = true

        filterTriggerBtn.font = DesignTokens.fontMicro(10.5)
        filterTriggerBtn.symbolPointSize = 10
        filterTriggerBtn.cornerRadius = 5
        filterTriggerBtn.horizontalPadding = 7
        filterTriggerBtn.verticalPadding = 2
        filterTriggerBtn.target = self
        filterTriggerBtn.action = #selector(filterTriggerClicked)

        filterContainer.cornerRadius = 6
        filterContainer.borderWidth = DesignTokens.strokeHairline
        filterContainer.isHidden = true

        filterField.cell = VerticallyCenteredTextFieldCell(textCell: "")
        filterField.isEditable = true
        filterField.isSelectable = true
        filterField.isBordered = false
        filterField.drawsBackground = false
        filterField.focusRingType = .none
        filterField.cell?.usesSingleLineMode = true
        filterField.cell?.lineBreakMode = .byTruncatingTail
        filterField.font = DesignTokens.fontSmall(11.5)
        filterField.placeholderString = "筛选位置、工作区、标签…"
        filterField.delegate = self

        filterClearBtn.onClick = { [weak self] in
            self?.clearAndCollapseFilter()
        }
        for v: NSView in [filterIcon, filterField, filterClearBtn] {
            filterContainer.addSubview(v)
        }

        outline.style = .plain
        outline.backgroundColor = .clear
        outline.headerView = nil
        outline.selectionHighlightStyle = .none
        outline.allowsEmptySelection = true
        outline.allowsMultipleSelection = false
        outline.indentationPerLevel = 0
        outline.intercellSpacing = NSSize(width: 0, height: 1)
        outline.floatsGroupRows = false
        outline.dataSource = self
        outline.delegate = self
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        outline.onToggleSection = { [weak self] node in
            self?.toggleSectionExpansion(node)
        }
        outline.registerForDraggedTypes([.fileURL])
        outline.menu = NSMenu()
        outline.menu?.delegate = self

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sidebar"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 40
        column.maxWidth = 10_000
        column.width = DesignTokens.sidebarDefaultWidth
        outline.addTableColumn(column)
        outline.outlineTableColumn = column

        let clipView = VerticalOnlyClipView()
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        scrollView.documentView = outline
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        for v: NSView in [scrollView, filterTriggerBtn, filterContainer] {
            addSubview(v)
        }
        applyTheme()
    }

    @objc private func filterTriggerClicked() {
        openFilterBar()
    }

    private func openFilterBar() {
        isFilterVisible = true
        filterTriggerBtn.isHidden = true
        filterContainer.isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(filterField)
        filterField.selectText(nil)
    }

    private func clearAndCollapseFilter() {
        if !filterField.stringValue.isEmpty {
            filterField.stringValue = ""
            AppState.shared.sidebarFilter = ""
        }
        isFilterVisible = false
        filterContainer.isHidden = true
        filterTriggerBtn.isHidden = false
        window?.makeFirstResponder(outline)
        needsLayout = true
    }

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        layer?.backgroundColor = theme.sidebarBackground.cgColor
        filterContainer.backgroundColor = theme.controlBg
        filterContainer.borderColor = theme.hairline
        filterIcon.tintColor = theme.inkTertiary
        filterField.textColor = theme.inkPrimary
        filterField.placeholderAttributedString = NSAttributedString(
            string: "筛选位置、工作区、标签…",
            attributes: [
                .font: DesignTokens.fontSmall(11.5),
                .foregroundColor: theme.inkTertiary,
            ]
        )
        filterTriggerBtn.applyTheme()
        filterClearBtn.needsDisplay = true
        outline.rowHeight = AppState.shared.settings.density.sidebarRowHeight
        outline.reloadData()
        expandAllSections()
        needsDisplay = true
    }

    public override func rightMouseDown(with event: NSEvent) {
        if convert(event.locationInWindow, from: nil).y >= bounds.height - headerHeight {
            return
        }
        super.rightMouseDown(with: event)
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        let headerH = headerHeight
        let footerH = DesignTokens.statusBarHeight

        let showFilter = isFilterVisible || !filterField.stringValue.isEmpty
        filterTriggerBtn.isHidden = showFilter
        filterContainer.isHidden = !showFilter

        if showFilter {
            let pad = DesignTokens.sidebarPillInset
            let filterH: CGFloat = 22
            let fy: CGFloat = 2
            let fw = max(60, w - pad * 2)
            filterContainer.frame = NSRect(x: pad, y: fy, width: fw, height: filterH)
            filterIcon.frame = NSRect(x: 7, y: 0, width: 13, height: filterH)
            filterClearBtn.frame = NSRect(x: fw - 21, y: (filterH - 20) / 2, width: 20, height: 20)
            filterField.frame = NSRect(x: 24, y: 0, width: max(30, fw - 46), height: filterH)
        } else {
            let trigW = max(84, filterTriggerBtn.intrinsicContentSize.width)
            filterTriggerBtn.frame = NSRect(x: 12, y: (footerH - 20) / 2, width: min(trigW, max(60, w - 24)), height: 20)
        }

        let scrollBottom = footerH + 4
        scrollView.frame = NSRect(x: 0, y: scrollBottom, width: w, height: max(40, h - headerH - scrollBottom))
        scrollView.layoutSubtreeIfNeeded()
        let contentW = max(80, floor(scrollView.contentSize.width))
        if let col = outline.tableColumns.first {
            col.minWidth = 40
            col.maxWidth = 10_000
            col.width = contentW
        }
        outline.setFrameSize(NSSize(width: contentW, height: max(outline.frame.height, scrollView.contentSize.height)))
    }

    public func toggleSectionExpansion(_ node: SidebarNode) {
        guard node.kind == .section else { return }
        if outline.isItemExpanded(node) {
            outline.collapseItem(node)
        } else {
            outline.expandItem(node)
        }
    }

    public func setNodes(_ newNodes: [SidebarNode]) {
        isSuppressingSelectionCallback = true
        defer { isSuppressingSelectionCallback = false }
        nodes = newNodes
        outline.reloadData()
        expandAllSections()
        if let selectedPath {
            highlightMatching(path: selectedPath)
        }
    }

    public func highlightMatching(path: String) {
        selectedPath = path
        let isVirtual = path.hasPrefix("\(CloudLocationURL.scheme)://")
        let normalizedTarget = isVirtual ? path : URL(fileURLWithPath: path).standardizedFileURL.path
        isSuppressingSelectionCallback = true
        defer { isSuppressingSelectionCallback = false }
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? SidebarNode,
               node.kind != .section,
               let p = node.path {
                let candidate = p.hasPrefix("\(CloudLocationURL.scheme)://")
                    ? p
                    : URL(fileURLWithPath: p).standardizedFileURL.path
                if candidate == normalizedTarget {
                    if outline.selectedRow != row {
                        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    }
                    refreshRowSelectionAppearance()
                    return
                }
            }
        }
        if outline.selectedRow >= 0 {
            outline.deselectAll(nil)
        }
        refreshRowSelectionAppearance()
    }

    private func expandAllSections() {
        isApplyingExpandState = true
        defer { isApplyingExpandState = false }
        let hasFilter = !AppState.shared.sidebarFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        for node in nodes {
            if hasFilter || !collapsedSectionIDs.contains(node.id) {
                outline.expandItem(node)
            } else {
                outline.collapseItem(node)
            }
        }
        for row in 0..<outline.numberOfRows {
            if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView,
               let node = outline.item(atRow: row) as? SidebarNode,
               node.kind == .section {
                cell.setExpanded(outline.isItemExpanded(node))
            }
        }
    }

    private func refreshRowSelectionAppearance() {
        for row in 0..<outline.numberOfRows {
            if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView,
               let node = outline.item(atRow: row) as? SidebarNode {
                cell.updateSelected(outline.isRowSelected(row), node: node)
            }
            if let rv = outline.rowView(atRow: row, makeIfNecessary: false) {
                rv.needsDisplay = true
            }
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        let q = filterField.stringValue
        AppState.shared.sidebarFilter = q
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            clearAndCollapseFilter()
            return true
        }
        return false
    }
}

extension SidebarView: NSOutlineViewDataSource, NSOutlineViewDelegate {

    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? SidebarNode else { return nodes.count }
        return node.children.count
    }

    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? SidebarNode else {
            return nodes[safe: index] ?? SidebarNode(id: "empty", kind: .section, title: "")
        }
        return node.children[safe: index] ?? SidebarNode(id: "empty", kind: .section, title: "")
    }

    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? SidebarNode else { return false }
        return node.kind == .section
    }

    public func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        false
    }

    public func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let node = item as? SidebarNode else { return false }
        return node.isSelectable
    }

    public func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        if let node = item as? SidebarNode {
            if node.kind == .section {
                return (nodes.first?.id == node.id) ? 24 : 34
            }
            if (node.kind == .volume || node.kind == .cloudAccount),
               AppState.shared.settings.volumeSpaceDisplay == .usageBar,
               node.usageFraction != nil {
                return max(38, AppState.shared.settings.density.sidebarRowHeight + 10)
            }
        }
        return AppState.shared.settings.density.sidebarRowHeight
    }

    public func outlineViewItemDidExpand(_ notification: Notification) {
        if let node = notification.userInfo?["NSObject"] as? SidebarNode {
            let row = outline.row(forItem: node)
            if row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView {
                cell.setExpanded(true)
            }
            if !isApplyingExpandState && AppState.shared.sidebarFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                collapsedSectionIDs.remove(node.id)
            }
        }
    }

    public func outlineViewItemDidCollapse(_ notification: Notification) {
        if let node = notification.userInfo?["NSObject"] as? SidebarNode {
            let row = outline.row(forItem: node)
            if row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView {
                cell.setExpanded(false)
            }
            if !isApplyingExpandState && AppState.shared.sidebarFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                collapsedSectionIDs.insert(node.id)
            }
        }
    }

    public func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rv = Reuse.row(outlineView, SidebarRowView.self)
        if let node = item as? SidebarNode {
            rv.isSectionRow = (node.kind == .section)
            rv.isFirstSectionRow = (nodes.first?.id == node.id)
        } else {
            rv.isSectionRow = false
            rv.isFirstSectionRow = false
        }
        return rv
    }

    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        let cell = Reuse.cell(outlineView, SidebarCellView.self)
        let row = outlineView.row(forItem: node)
        cell.configure(
            node: node,
            selected: row >= 0 && outlineView.isRowSelected(row),
            isFirstSection: nodes.first?.id == node.id,
            isExpanded: node.kind == .section ? outlineView.isItemExpanded(node) : true
        )
        cell.onSectionAction = { [weak self] sectionNode in
            switch sectionNode.id {
            case "sec-ws":
                self?.onSaveWorkspace?()
            case "sec-cloud":
                self?.onAddCloudDrive?()
            case "sec-srv", "sec-loc":
                self?.onAddServer?()
            default:
                break
            }
        }
        cell.onEjectVolume = { [weak self] url in
            self?.onEjectVolume?(url)
        }
        return cell
    }

    public func outlineViewSelectionDidChange(_ notification: Notification) {
        refreshRowSelectionAppearance()
        guard !isSuppressingSelectionCallback else { return }
        let row = outline.selectedRow
        guard row >= 0, let node = outline.item(atRow: row) as? SidebarNode, node.isSelectable else { return }
        selectedPath = node.path
        if let onSelectNode {
            onSelectNode(node)
        } else if node.kind == .cloudAccount, let accID = node.cloudAccountID {
            onSelectCloudAccount?(accID)
        }
    }

    // MARK: - 拖放接收（拖拽文件到目录/废纸篓/云端账号，或拖拽文件夹添加到个人收藏）

    public func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        let urls = FileDragDrop.fileURLs(from: info)
        guard !urls.isEmpty, let node = item as? SidebarNode else {
            return []
        }
        if node.kind == .cloudAccount {
            guard !node.isUnavailable, urls.contains(where: \.isFileURL) else { return [] }
            if index != NSOutlineViewDropOnItemIndex {
                outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            }
            return .copy
        }
        if node.kind == .trash {
            guard urls.contains(where: \.isFileURL) else { return [] }
            if index != NSOutlineViewDropOnItemIndex {
                outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            }
            return .move
        }
        if node.id == "sec-fav" {
            let hasDir = urls.contains { url in
                var isDir: ObjCBool = false
                return url.isFileURL && FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            }
            guard hasDir else { return [] }
            if index != NSOutlineViewDropOnItemIndex {
                outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            }
            return .link
        }
        if node.kind == .location || node.kind == .bookmark || node.kind == .volume || node.kind == .cloud {
            guard let path = node.path else { return [] }
            let dest = URL(fileURLWithPath: path)
            let isCopy = FileDragDrop.isCopyForced(info: info)
            let op = FileDragDrop.resolveDropOperation(urls: urls, destination: dest, forceCopy: isCopy)
            if !op.isEmpty && index != NSOutlineViewDropOnItemIndex {
                outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
            }
            return op
        }
        return []
    }

    public func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let urls = FileDragDrop.fileURLs(from: info)
        guard !urls.isEmpty, let node = item as? SidebarNode else {
            return false
        }
        if node.id == "sec-fav" {
            for u in urls {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                    onAddBookmarkPath?(u)
                }
            }
            return true
        }
        if node.kind == .cloudAccount, let accountID = node.cloudAccountID {
            onDropToCloudAccount?(accountID, urls)
            return true
        }
        let isCopy = FileDragDrop.isCopyForced(info: info)
        onDropFiles?(urls, node, isCopy)
        return true
    }
}

extension SidebarView: NSMenuDelegate {
    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outline.clickedRow
        guard row >= 0, let node = outline.item(atRow: row) as? SidebarNode else {
            let addCloud = NSMenuItem(title: "连接云盘…", action: #selector(ctxAddCloudDrive), keyEquivalent: "")
            addCloud.target = self
            menu.addItem(addCloud)
            let addSrv = NSMenuItem(title: "连接服务器…", action: #selector(ctxAddServer), keyEquivalent: "")
            addSrv.target = self
            menu.addItem(addSrv)
            let saveWs = NSMenuItem(title: "保存当前工作区…", action: #selector(ctxSaveWorkspace), keyEquivalent: "")
            saveWs.target = self
            menu.addItem(saveWs)
            return
        }

        switch node.kind {
        case .bookmark:
            if let bid = node.bookmarkID {
                let rm = NSMenuItem(title: "移除书签", action: #selector(ctxRemoveBookmark(_:)), keyEquivalent: "")
                rm.target = self
                rm.representedObject = bid
                menu.addItem(rm)
            }
            if let path = node.path {
                let reveal = NSMenuItem(title: "在访达中显示", action: #selector(ctxRevealPath(_:)), keyEquivalent: "")
                reveal.target = self
                reveal.representedObject = path
                menu.addItem(reveal)
            }
        case .workspace:
            if let wid = node.workspaceID {
                let del = NSMenuItem(title: "删除工作区", action: #selector(ctxDeleteWorkspace(_:)), keyEquivalent: "")
                del.target = self
                del.representedObject = wid
                menu.addItem(del)
            }
        case .volume:
            let openItem = NSMenuItem(title: "打开", action: #selector(ctxOpenNode(_:)), keyEquivalent: "")
            openItem.target = self
            openItem.representedObject = node
            menu.addItem(openItem)

            let openTabItem = NSMenuItem(title: "在新标签页中打开", action: #selector(ctxOpenInNewTab(_:)), keyEquivalent: "")
            openTabItem.target = self
            openTabItem.representedObject = node
            menu.addItem(openTabItem)

            if node.isEjectable, let volURL = node.volumeInfo?.url ?? node.path.map({ URL(fileURLWithPath: $0) }) {
                let ejectItem = NSMenuItem(title: "推出", action: #selector(ctxEjectVolume(_:)), keyEquivalent: "")
                ejectItem.target = self
                ejectItem.representedObject = volURL
                menu.addItem(ejectItem)
            }

            if let locKey = node.locationKey {
                menu.addItem(.separator())
                menu.addItem(makeLocationColorMenuItem(locationKey: locKey, currentHex: node.locationColorHex))
            }

            if let volURL = node.volumeInfo?.url ?? node.path.map({ URL(fileURLWithPath: $0) }) {
                menu.addItem(.separator())
                let infoItem = NSMenuItem(title: "显示简介", action: #selector(ctxShowVolumeInfo(_:)), keyEquivalent: "")
                infoItem.target = self
                infoItem.representedObject = volURL
                menu.addItem(infoItem)
            }

        case .cloudAccount:
            guard let accID = node.cloudAccountID else { break }
            let openItem = NSMenuItem(title: "打开", action: #selector(ctxOpenCloudAccount(_:)), keyEquivalent: "")
            openItem.target = self
            openItem.representedObject = node
            menu.addItem(openItem)

            let openTabItem = NSMenuItem(title: "在新标签页中打开", action: #selector(ctxOpenInNewTab(_:)), keyEquivalent: "")
            openTabItem.target = self
            openTabItem.representedObject = node
            menu.addItem(openTabItem)

            menu.addItem(.separator())

            let quotaItem = NSMenuItem(title: "刷新配额", action: #selector(ctxRefreshCloudQuota(_:)), keyEquivalent: "")
            quotaItem.target = self
            quotaItem.representedObject = accID
            menu.addItem(quotaItem)

            let reconnectItem = NSMenuItem(title: "重新连接…", action: #selector(ctxReconnectCloudAccount(_:)), keyEquivalent: "")
            reconnectItem.target = self
            reconnectItem.representedObject = accID
            menu.addItem(reconnectItem)

            let locKey = node.locationKey ?? "cloud:\(accID.uuidString)"
            menu.addItem(.separator())
            menu.addItem(makeLocationColorMenuItem(locationKey: locKey, currentHex: node.locationColorHex))

            menu.addItem(.separator())
            let signOutItem = NSMenuItem(title: "退出并移除", action: #selector(ctxSignOutCloudAccount(_:)), keyEquivalent: "")
            signOutItem.target = self
            signOutItem.representedObject = accID
            menu.addItem(signOutItem)

        case .server:
            if let sid = node.serverID {
                let conn = NSMenuItem(title: "连接服务器", action: #selector(ctxConnectServer(_:)), keyEquivalent: "")
                conn.target = self
                conn.representedObject = sid
                menu.addItem(conn)

                let locKey = node.locationKey ?? "server:\(sid.uuidString)"
                menu.addItem(makeLocationColorMenuItem(locationKey: locKey, currentHex: node.locationColorHex))

                menu.addItem(.separator())
                let del = NSMenuItem(title: "删除服务器配置", action: #selector(ctxDeleteServer(_:)), keyEquivalent: "")
                del.target = self
                del.representedObject = sid
                menu.addItem(del)
            }
        case .location, .cloud, .recent:
            if let path = node.path {
                let reveal = NSMenuItem(title: "在访达中显示", action: #selector(ctxRevealPath(_:)), keyEquivalent: "")
                reveal.target = self
                reveal.representedObject = path
                menu.addItem(reveal)
            }
        default:
            break
        }
    }

    private func makeLocationColorMenuItem(locationKey: String, currentHex: String?) -> NSMenuItem {
        let root = NSMenuItem(title: "位置颜色", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: "位置颜色")
        for opt in LocationColorPalette.options {
            let item = NSMenuItem(title: opt.name, action: #selector(ctxPickLocationColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = LocationColorPayload(locationKey: locationKey, hex: opt.hex)
            if let color = LocationColorPalette.nsColor(fromHex: opt.hex) {
                item.image = makeColorSwatchImage(color: color)
            }
            if currentHex?.caseInsensitiveCompare(opt.hex) == .orderedSame {
                item.state = .on
            }
            sub.addItem(item)
        }
        sub.addItem(.separator())
        let clearItem = NSMenuItem(title: "默认/清除", action: #selector(ctxPickLocationColor(_:)), keyEquivalent: "")
        clearItem.target = self
        clearItem.representedObject = LocationColorPayload(locationKey: locationKey, hex: nil)
        if currentHex == nil {
            clearItem.state = .on
        }
        sub.addItem(clearItem)
        root.submenu = sub
        return root
    }

    private func makeColorSwatchImage(color: NSColor) -> NSImage {
        let size = NSSize(width: 12, height: 12)
        let img = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }

    @objc private func ctxAddCloudDrive() { onAddCloudDrive?() }
    @objc private func ctxAddServer() { onAddServer?() }
    @objc private func ctxSaveWorkspace() { onSaveWorkspace?() }
    @objc private func ctxRemoveBookmark(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onRemoveBookmark?(id) } }
    @objc private func ctxDeleteWorkspace(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onDeleteWorkspace?(id) } }
    @objc private func ctxConnectServer(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onConnectServer?(id) } }
    @objc private func ctxDeleteServer(_ s: NSMenuItem) { if let id = s.representedObject as? UUID { onDeleteServer?(id) } }

    @objc private func ctxOpenNode(_ s: NSMenuItem) {
        if let node = s.representedObject as? SidebarNode {
            onSelectNode?(node)
        }
    }

    @objc private func ctxOpenCloudAccount(_ s: NSMenuItem) {
        guard let node = s.representedObject as? SidebarNode else { return }
        if let accID = node.cloudAccountID, let onSelectCloudAccount {
            onSelectCloudAccount(accID)
        } else {
            onSelectNode?(node)
        }
    }

    @objc private func ctxOpenInNewTab(_ s: NSMenuItem) {
        guard let node = s.representedObject as? SidebarNode else { return }
        if let onOpenInNewTab {
            onOpenInNewTab(node)
        } else if node.kind == .volume, let path = node.path {
            AppState.shared.addTab(url: URL(fileURLWithPath: path))
        } else if node.kind == .cloudAccount, let accID = node.cloudAccountID {
            onSelectCloudAccount?(accID)
        }
    }

    @objc private func ctxEjectVolume(_ s: NSMenuItem) {
        if let url = s.representedObject as? URL {
            onEjectVolume?(url)
        }
    }

    @objc private func ctxShowVolumeInfo(_ s: NSMenuItem) {
        guard let url = s.representedObject as? URL else { return }
        if let onShowVolumeInfo {
            onShowVolumeInfo(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    @objc private func ctxRefreshCloudQuota(_ s: NSMenuItem) {
        guard let id = s.representedObject as? UUID else { return }
        if let onRefreshCloudQuota {
            onRefreshCloudQuota(id)
        } else {
            AppState.shared.refreshCloudQuota(for: id)
        }
    }

    @objc private func ctxReconnectCloudAccount(_ s: NSMenuItem) {
        if let id = s.representedObject as? UUID {
            onReconnectCloudAccount?(id)
        }
    }

    @objc private func ctxSignOutCloudAccount(_ s: NSMenuItem) {
        guard let id = s.representedObject as? UUID else { return }
        if let onSignOutCloudAccount {
            onSignOutCloudAccount(id)
        } else {
            AppState.shared.deleteCloudAccount(id: id)
        }
    }

    @objc private func ctxPickLocationColor(_ s: NSMenuItem) {
        guard let payload = s.representedObject as? LocationColorPayload else { return }
        if let onSetLocationColor {
            onSetLocationColor(payload.locationKey, payload.hex)
        } else {
            AppState.shared.setLocationColor(payload.hex, forLocationKey: payload.locationKey)
        }
    }

    @objc private func ctxRevealPath(_ s: NSMenuItem) {
        if let p = s.representedObject as? String {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
        }
    }
}

private final class LocationColorPayload: NSObject {
    let locationKey: String
    let hex: String?
    init(locationKey: String, hex: String?) {
        self.locationKey = locationKey
        self.hex = hex
    }
}

// MARK: - 行与单元格

public final class SidebarRowView: NSTableRowView {
    public var isSectionRow: Bool = false { didSet { if isSectionRow != oldValue { needsDisplay = true } } }
    public var isFirstSectionRow: Bool = false { didSet { if isFirstSectionRow != oldValue { needsDisplay = true } } }
    private var hovered = false

    public override var isSelected: Bool { didSet { needsDisplay = true } }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    public override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    public override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        if isSectionRow {
            guard hovered else { return }
            let pill = isFirstSectionRow
                ? bounds.insetBy(dx: DesignTokens.sidebarPillInset, dy: 1)
                : NSRect(
                    x: DesignTokens.sidebarPillInset,
                    y: max(0, bounds.height - 23),
                    width: max(20, bounds.width - DesignTokens.sidebarPillInset * 2),
                    height: min(22, bounds.height)
                )
            theme.rowHover.scalingAlpha(by: 0.65).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).fill()
            return
        }

        let pill = bounds.insetBy(dx: DesignTokens.sidebarPillInset, dy: 1.5)
        let path = NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7)
        if isSelected {
            theme.sidebarSelected.setFill()
            path.fill()
            theme.tabActiveBorder.scalingAlpha(by: 0.7).setStroke()
            path.lineWidth = DesignTokens.strokeHairline
            path.stroke()
        } else if hovered {
            theme.rowHover.setFill()
            path.fill()
        }
    }
}

@MainActor
public final class SidebarCellView: NSTableCellView {

    public var onSectionAction: ((SidebarNode) -> Void)?
    public var onEjectVolume: ((URL) -> Void)?
    private var currentNode: SidebarNode?
    private var usesUsageBarLayout = false
    private var isFirstSection = false
    private var isSectionExpanded = true

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private let actionBtn = GotooHoverButton(title: "", target: nil, action: nil)
    private let disclosureView = NSImageView()
    private let ejectBtn = GotooHoverButton(frame: .zero)
    private let usageTrackView = NSView(frame: .zero)
    private let usageFillView = NSView(frame: .zero)

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        iconView.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.lineBreakMode = .byTruncatingTail
        subLabel.font = DesignTokens.fontMonoDigits(9.5)
        subLabel.alignment = .right
        subLabel.lineBreakMode = .byTruncatingTail

        actionBtn.isBordered = false
        actionBtn.title = ""
        if let plusImg = NSImage(systemSymbolName: "plus", accessibilityDescription: "添加") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
            let styled = plusImg.withSymbolConfiguration(cfg) ?? plusImg
            styled.isTemplate = true
            actionBtn.image = styled
        }
        actionBtn.target = self
        actionBtn.action = #selector(sectionAddTapped)
        actionBtn.isHidden = true

        disclosureView.imageScaling = .scaleProportionallyUpOrDown
        disclosureView.isHidden = true

        ejectBtn.isBordered = false
        ejectBtn.target = self
        ejectBtn.action = #selector(ejectTapped)
        ejectBtn.toolTip = "推出磁盘"
        ejectBtn.isHidden = true
        if let img = NSImage(systemSymbolName: "eject.fill", accessibilityDescription: "推出") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            ejectBtn.image = styled
        }

        usageTrackView.wantsLayer = true
        usageTrackView.layer?.cornerRadius = 1.5
        usageTrackView.isHidden = true

        usageFillView.wantsLayer = true
        usageFillView.layer?.cornerRadius = 1.5
        usageTrackView.addSubview(usageFillView)

        for v: NSView in [iconView, titleLabel, subLabel, actionBtn, disclosureView, ejectBtn, usageTrackView] {
            addSubview(v)
        }
    }

    public func setExpanded(_ expanded: Bool) {
        isSectionExpanded = expanded
        let symbol = expanded ? "chevron.down" : "chevron.right"
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: expanded ? "收起分组" : "展开分组") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
            let styled = img.withSymbolConfiguration(cfg) ?? img
            styled.isTemplate = true
            disclosureView.image = styled
        }
        disclosureView.contentTintColor = AppState.shared.resolvedTheme.inkTertiary
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        let w = bounds.width
        let rail = DesignTokens.sidebarPillInset + DesignTokens.sidebarInnerPadding
        let isSec = (currentNode?.kind == .section)
        if isSec {
            let labelY: CGFloat = isFirstSection ? 4 : 5
            let hasDisclosure = !disclosureView.isHidden
            let hasAction = !actionBtn.isHidden
            if hasDisclosure {
                disclosureView.frame = NSRect(x: w - rail - 11, y: labelY + 1.5, width: 11, height: 11)
            }
            if hasAction {
                let ax = hasDisclosure ? (disclosureView.frame.minX - 6 - 18) : (w - rail - 15)
                actionBtn.frame = NSRect(x: ax, y: labelY - 2, width: 18, height: 18)
            }
            let trailingLimit: CGFloat
            if hasAction {
                trailingLimit = actionBtn.frame.minX - 6
            } else if hasDisclosure {
                trailingLimit = disclosureView.frame.minX - 6
            } else {
                trailingLimit = w - rail
            }
            titleLabel.frame = NSRect(x: rail, y: labelY, width: max(40, trailingLimit - rail), height: 14)
            return
        }

        let iconSz: CGFloat = currentNode?.kind == .tag ? 10 : 15
        iconView.frame = NSRect(x: rail + (15 - iconSz) / 2, y: (h - iconSz) / 2, width: iconSz, height: iconSz)
        let textX: CGFloat = rail + 15 + 8

        let ejectW: CGFloat = ejectBtn.isHidden ? 0 : 18
        let rightEdge = w - rail
        let ejectX = rightEdge - ejectW
        if !ejectBtn.isHidden {
            let ejectY = usesUsageBarLayout ? (h - 19) : (h - 16) / 2
            ejectBtn.frame = NSRect(x: ejectX, y: ejectY, width: 16, height: 16)
        }

        let subAvailableRight = ejectBtn.isHidden ? rightEdge : (ejectX - 4)
        let maxSubForTitle = max(0, subAvailableRight - textX - 72 - 4)
        let rawSubW = ceil(subLabel.intrinsicContentSize.width) + 6
        let subW: CGFloat = subLabel.isHidden ? 0 : min(min(110, max(40, rawSubW)), maxSubForTitle)

        if usesUsageBarLayout {
            let topY = max(14, h - 19)
            let titleW = max(36, subAvailableRight - textX - (subW > 0 ? subW + 6 : 0))
            titleLabel.frame = NSRect(x: textX, y: topY, width: titleW, height: 15)
            if !subLabel.isHidden {
                subLabel.frame = subW > 0
                    ? NSRect(x: subAvailableRight - subW, y: topY + 1, width: subW, height: 13)
                    : .zero
            }
            let trackW = max(24, rightEdge - textX)
            usageTrackView.frame = NSRect(x: textX, y: 8, width: trackW, height: 3)
            let frac = min(1.0, max(0.04, currentNode?.usageFraction ?? 0))
            usageFillView.frame = NSRect(x: 0, y: 0, width: max(3, trackW * CGFloat(frac)), height: 3)
        } else {
            let titleW: CGFloat = max(36, subAvailableRight - textX - (subW > 0 ? subW + 6 : 0))
            titleLabel.frame = NSRect(x: textX, y: (h - 16) / 2, width: titleW, height: 16)
            if !subLabel.isHidden {
                subLabel.frame = subW > 0
                    ? NSRect(x: subAvailableRight - subW, y: (h - 13) / 2, width: subW, height: 13)
                    : .zero
            }
        }
    }

    public func configure(node: SidebarNode, selected: Bool, isFirstSection: Bool = false, isExpanded: Bool = true) {
        currentNode = node
        self.isFirstSection = isFirstSection
        let state = AppState.shared
        let theme = state.resolvedTheme
        alphaValue = node.isUnavailable ? 0.45 : 1.0

        if node.kind == .section {
            usesUsageBarLayout = false
            iconView.isHidden = true
            subLabel.isHidden = true
            ejectBtn.isHidden = true
            usageTrackView.isHidden = true
            titleLabel.stringValue = node.title
            titleLabel.font = DesignTokens.fontSection()
            titleLabel.textColor = theme.sidebarSectionTitle
            let showAdd = (node.id == "sec-ws" || node.id == "sec-cloud" || node.id == "sec-srv" || node.id == "sec-loc")
            actionBtn.isHidden = !showAdd
            actionBtn.contentTintColor = theme.inkTertiary
            switch node.id {
            case "sec-ws":
                actionBtn.toolTip = "保存当前为工作区"
            case "sec-cloud":
                actionBtn.toolTip = "添加云端存储"
            default:
                actionBtn.toolTip = "连接远程服务器"
            }
            let showDisclosure = !node.children.isEmpty
            disclosureView.isHidden = !showDisclosure
            if showDisclosure {
                setExpanded(isExpanded)
            }
        } else {
            iconView.isHidden = false
            actionBtn.isHidden = true
            disclosureView.isHidden = true
            if let img = NSImage(systemSymbolName: node.iconName, accessibilityDescription: node.title) {
                let cfg = NSImage.SymbolConfiguration(pointSize: node.kind == .tag ? 9 : 13, weight: .medium)
                let configured = img.withSymbolConfiguration(cfg) ?? img
                configured.isTemplate = true
                iconView.image = configured
            }

            let locationColor = node.locationColorHex.flatMap { LocationColorPalette.nsColor(fromHex: $0) }
            if let locationColor {
                iconView.contentTintColor = locationColor
            } else if let tagCol = node.tagColor {
                iconView.contentTintColor = tagCol
            } else if selected {
                iconView.contentTintColor = theme.accent
            } else {
                iconView.contentTintColor = theme.inkSecondary
            }

            titleLabel.stringValue = node.title
            titleLabel.font = DesignTokens.fontBody(12.5)
            titleLabel.textColor = theme.inkPrimary

            let isEject = (node.kind == .volume && node.isEjectable)
            ejectBtn.isHidden = !isEject
            ejectBtn.contentTintColor = theme.inkSecondary

            let isCapacityNode = (node.kind == .volume || node.kind == .cloudAccount)
            let spaceMode = state.settings.volumeSpaceDisplay
            if isCapacityNode {
                switch spaceMode {
                case .off:
                    usesUsageBarLayout = false
                    subLabel.isHidden = true
                    usageTrackView.isHidden = true
                case .inline:
                    usesUsageBarLayout = false
                    usageTrackView.isHidden = true
                    if let sub = node.subtitle, !sub.isEmpty {
                        subLabel.isHidden = false
                        subLabel.stringValue = sub
                        subLabel.textColor = theme.inkTertiary
                    } else {
                        subLabel.isHidden = true
                    }
                case .usageBar:
                    if let frac = node.usageFraction {
                        usesUsageBarLayout = true
                        usageTrackView.isHidden = false
                        usageTrackView.layer?.backgroundColor = theme.inkPrimary.withAlphaComponent(0.08).cgColor
                        let fillColor: NSColor
                        if let locationColor {
                            fillColor = locationColor.withAlphaComponent(0.88)
                        } else if frac > 0.90 {
                            fillColor = theme.warning
                        } else {
                            fillColor = theme.accent
                        }
                        usageFillView.layer?.backgroundColor = fillColor.cgColor
                    } else {
                        usesUsageBarLayout = false
                        usageTrackView.isHidden = true
                    }
                    if let sub = node.subtitle, !sub.isEmpty {
                        subLabel.isHidden = false
                        subLabel.stringValue = sub
                        subLabel.textColor = theme.inkTertiary
                    } else {
                        subLabel.isHidden = true
                    }
                }
            } else {
                usesUsageBarLayout = false
                usageTrackView.isHidden = true
                if let sub = node.subtitle, !sub.isEmpty {
                    subLabel.isHidden = false
                    subLabel.stringValue = sub
                    subLabel.textColor = theme.inkTertiary
                } else {
                    subLabel.isHidden = true
                }
            }
        }
        needsLayout = true
    }

    public func updateSelected(_ selected: Bool, node: SidebarNode) {
        configure(node: node, selected: selected, isFirstSection: isFirstSection, isExpanded: isSectionExpanded)
    }

    @objc private func sectionAddTapped() {
        guard let currentNode else { return }
        onSectionAction?(currentNode)
    }

    @objc private func ejectTapped() {
        guard let currentNode else { return }
        if let url = currentNode.volumeInfo?.url ?? currentNode.path.map({ URL(fileURLWithPath: $0) }) {
            onEjectVolume?(url)
        }
    }
}

@MainActor
private final class SidebarOutlineView: NSOutlineView {
    var onToggleSection: ((SidebarNode) -> Void)?

    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        .zero
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        let r = super.frameOfCell(atColumn: column, row: row)
        return NSRect(x: 0, y: r.origin.y, width: bounds.width, height: r.size.height)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: pt)
        if clickedRow >= 0,
           let node = item(atRow: clickedRow) as? SidebarNode,
           node.kind == .section {
            if let hitPt = superview?.convert(event.locationInWindow, from: nil) {
                var v = hitTest(hitPt)
                while let cur = v, cur !== self {
                    if cur is NSButton || cur is IconToolButton {
                        super.mouseDown(with: event)
                        return
                    }
                    v = cur.superview
                }
            }
            if !node.children.isEmpty {
                onToggleSection?(node)
            }
            return
        }
        super.mouseDown(with: event)
    }
}
