import AppKit
import Foundation
import Testing
@testable import GotooCore
@testable import GotooAI

@MainActor
private final class KeyableTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

@Suite("Keyboard Focus & Key-View Loop Tests", .serialized)
struct KeyboardFocusAndKeyViewLoopTests {

    @MainActor
    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            ))
    }

    @MainActor
    private func makeTestWindow(contentView: NSView? = nil) -> NSWindow {
        let win = KeyableTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        if let contentView {
            contentView.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
            win.contentView = contentView
        }
        return win
    }

    @MainActor
    private func walkKeyViewLoop(in window: NSWindow, limit: Int = 512) -> (visited: [NSView], closed: Bool) {
        guard let start = window.initialFirstResponder else {
            return ([], false)
        }
        var visited: [NSView] = [start]
        var cursor: NSView? = start.nextKeyView
        var steps = 0
        while let current = cursor, steps < limit {
            if current === start {
                return (visited, true)
            }
            if visited.contains(where: { $0 === current }) {
                return (visited, false)
            }
            visited.append(current)
            cursor = current.nextKeyView
            steps += 1
        }
        return (visited, false)
    }

    // MARK: - 1. Base Class & Existing Controls Full Keyboard Access

    @MainActor
    @Test("GotooFocusableView manages focus ring, Full Keyboard Access, and key activation")
    func focusableBaseBehavior() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let btn = IconToolButton(symbol: "sidebar.left", tooltip: "侧栏")
        btn.frame = NSRect(x: 10, y: 10, width: 28, height: 28)
        root.addSubview(btn)
        let win = makeTestWindow(contentView: root)

        #expect(btn.acceptsFirstResponder)
        #expect(btn.canBecomeKeyView)

        #expect(win.makeFirstResponder(btn))
        #expect(btn.showsKeyboardFocusRing)
        #expect(btn.isKeyboardFocused)

        var clicks = 0
        btn.onClick = { clicks += 1 }
        btn.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(clicks == 1)
        btn.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(clicks == 2)
        #expect(btn.accessibilityPerformPress())
        #expect(clicks == 3)

        // Mouse down clears keyboard focus ring without preventing mouse interaction
        btn.clearKeyboardFocusRing()
        #expect(!btn.showsKeyboardFocusRing)

        // Full Keyboard Access disabled excludes non-text controls from key-view loop
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = false
        #expect(!btn.canBecomeKeyView)
        #expect(btn.acceptsFirstResponder)

        // Disabled button cannot become first responder or key view
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        btn.isEnabled = false
        #expect(!btn.acceptsFirstResponder)
        #expect(!btn.canBecomeKeyView)
    }

    @MainActor
    @Test("Existing GotooSegmentedPill, GotooPopUpButton, GotooFontPickerButton honor canBecomeKeyView")
    func existingControlsCanBecomeKeyView() {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 120))
        let seg = GotooSegmentedPill(titles: ["一", "二"])
        let pop = GotooPopUpButton(frame: NSRect(x: 0, y: 30, width: 120, height: 24))
        pop.setItems(["A", "B"], selectedIndex: 0)
        let fontBtn = GotooFontPickerButton(mode: .ui, frame: NSRect(x: 0, y: 60, width: 140, height: 24))

        root.addSubview(seg)
        root.addSubview(pop)
        root.addSubview(fontBtn)
        _ = makeTestWindow(contentView: root)

        #expect(seg.canBecomeKeyView)
        #expect(pop.canBecomeKeyView)
        #expect(fontBtn.canBecomeKeyView)

        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = false
        #expect(!seg.canBecomeKeyView)
        #expect(!pop.canBecomeKeyView)
        #expect(!fontBtn.canBecomeKeyView)

        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        pop.isEnabled = false
        fontBtn.isEnabled = false
        #expect(!pop.canBecomeKeyView)
        #expect(!fontBtn.canBecomeKeyView)
    }

    // MARK: - 2. Button-like Controls

    @MainActor
    @Test("Button-like custom views support keyboard focus and Space/Return activation")
    func buttonLikeControlsKeyboardActivation() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        let iconBtn = IconToolButton(symbol: "arrow.up.arrow.down", tooltip: "排序")
        var iconMenuOpened = false
        iconBtn.onKeyboardOpenMenu = { iconMenuOpened = true }

        let switcher = WorkspaceSwitcherButton(frame: NSRect(x: 0, y: 30, width: 120, height: 26))
        var switcherClicks = 0
        switcher.onClick = { switcherClicks += 1 }

        var swatchSelected = false
        let swatch = ThemeSwatchButton(preset: .classic, appearanceMode: .light, isSelected: false) { _ in
            swatchSelected = true
        }

        let statusCard = PrefsServiceStatusCard(frame: NSRect(x: 0, y: 120, width: 200, height: 50))
        var statusCardClicks = 0
        statusCard.onClick = { statusCardClicks += 1 }

        let clearBtn = SidebarSearchClearButton(tooltip: "清除")
        var clearClicks = 0
        clearBtn.onClick = { clearClicks += 1 }

        for v: NSView in [iconBtn, switcher, swatch, statusCard, clearBtn] {
            root.addSubview(v)
        }
        let win = makeTestWindow(contentView: root)

        #expect(win.makeFirstResponder(iconBtn))
        iconBtn.keyDown(with: try makeKeyEvent(keyCode: 125))  // Down arrow opens menu
        #expect(iconMenuOpened)

        #expect(win.makeFirstResponder(switcher))
        switcher.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        switcher.keyDown(with: try makeKeyEvent(keyCode: 125))
        #expect(switcherClicks == 2)

        #expect(win.makeFirstResponder(swatch))
        swatch.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(swatchSelected)

        #expect(win.makeFirstResponder(statusCard))
        statusCard.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(statusCardClicks == 1)

        #expect(win.makeFirstResponder(clearBtn))
        clearBtn.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(clearClicks == 1)
    }

    // MARK: - 3. Composite Navigation Controls

    @MainActor
    @Test("TabBarView supports roving Left/Right, Space/Return select and new-tab, Delete close")
    func tabBarViewKeyboardNavigation() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let tab1 = WindowTab(customTitle: "Alpha", panes: [PaneState(currentURL: URL(fileURLWithPath: "/tmp"))])
        let tab2 = WindowTab(customTitle: "Beta", panes: [PaneState(currentURL: URL(fileURLWithPath: "/tmp"))])

        let tabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: 420, height: 30))
        tabBar.setTabs([tab1, tab2], activeID: tab1.id)
        let win = makeTestWindow(contentView: tabBar)

        var selectedID: UUID?
        var closedID: UUID?
        var newTabCount = 0
        tabBar.onSelectTab = { selectedID = $0 }
        tabBar.onCloseTab = { closedID = $0 }
        tabBar.onNewTab = { newTabCount += 1 }

        #expect(tabBar.canBecomeKeyView)
        #expect(win.makeFirstResponder(tabBar))

        // Move right from tab 0 -> tab 1 and activate
        tabBar.keyDown(with: try makeKeyEvent(keyCode: 124))
        tabBar.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(selectedID == tab2.id)

        // Delete closes focused tab 1
        tabBar.keyDown(with: try makeKeyEvent(keyCode: 51))
        #expect(closedID == tab2.id)

        // Move right to '+' slot (index 2) and press Space
        tabBar.keyDown(with: try makeKeyEvent(keyCode: 124))
        tabBar.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(newTabCount == 1)
    }

    @MainActor
    @Test("TerminalSessionTabBarView and TerminalTabChipView support keyboard selection, close, and key-view chaining")
    func terminalTabChipKeyboardNavigation() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let id1 = UUID()
        let id2 = UUID()
        let items = [
            TerminalSessionTabItem(id: id1, title: "zsh 1", symbolName: "terminal", isRunning: true, isRemote: false, tooltipDetail: nil),
            TerminalSessionTabItem(id: id2, title: "zsh 2", symbolName: "terminal", isRunning: false, isRemote: false, tooltipDetail: nil),
        ]

        let bar = TerminalSessionTabBarView(frame: NSRect(x: 0, y: 0, width: 360, height: 28))
        var selected: UUID?
        var closed: UUID?
        bar.onSelectSession = { selected = $0 }
        bar.onCloseSession = { closed = $0 }
        bar.updateSessions(items, activeID: id1)
        let win = makeTestWindow(contentView: bar)

        let chips = bar.tabChipsForTesting
        #expect(chips.count == 2)
        #expect(chips[0].canBecomeKeyView)
        #expect(chips[0].nextKeyView === chips[1])
        #expect(chips[1].nextKeyView === bar.addButtonForTesting)

        #expect(win.makeFirstResponder(chips[1]))
        chips[1].keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(selected == id2)

        chips[1].keyDown(with: try makeKeyEvent(keyCode: 51))
        #expect(closed == id2)
    }

    @MainActor
    @Test("SearchFilterBarView filter chips support keyboard focus, removal keys, VoiceOver press, focus handoff, and visual key-view loop order")
    func searchFilterChipKeyboardNavigationAndKeyViewLoop() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let bar = SearchFilterBarView(frame: NSRect(x: 0, y: 0, width: 720, height: SearchFilterBarView.barHeight))
        var emittedQueries: [String] = []
        var emittedMatchContent: [Bool] = []
        bar.onQueryChanged = { emittedQueries.append($0) }
        bar.onMatchContentChanged = { emittedMatchContent.append($0) }
        bar.update(
            queryText: "ext:pdf modified:7d size:>1MB",
            scope: .currentFolder,
            matchContent: true,
            isRemotePane: false,
            isReadOnlySmartFolder: false
        )
        bar.layoutSubtreeIfNeeded()
        let win = makeTestWindow(contentView: bar)
        bar.layoutSubtreeIfNeeded()

        let initialChips = bar.chipButtonsForTesting
        #expect(initialChips.count == 4)
        #expect(initialChips[0].acceptsFirstResponder)
        #expect(initialChips[0].canBecomeKeyView)
        #expect(initialChips[0].focusRingCornerRadius == initialChips[0].bounds.height / 2)

        // Verify GotooKeyViewLoop includes chips in left-to-right order before addChipButton and saveButton
        let rebuilt = GotooKeyViewLoop.rebuild(in: win, orderedRoots: [bar])
        let loop = walkKeyViewLoop(in: win)
        #expect(loop.closed)
        let chipIndices = try initialChips.map { chip in
            try #require(rebuilt.firstIndex(where: { $0 === chip }))
        }
        let addIdx = try #require(rebuilt.firstIndex(where: { $0 === bar.addChipButtonForTesting }))
        let saveIdx = try #require(rebuilt.firstIndex(where: { $0 === bar.saveButtonForTesting }))
        #expect(chipIndices == chipIndices.sorted())
        #expect((chipIndices.last ?? -1) < addIdx)
        #expect(addIdx < saveIdx)

        // Space removes focused first chip and hands focus to the next remaining chip
        #expect(win.makeFirstResponder(initialChips[0]))
        #expect(initialChips[0].showsKeyboardFocusRing)
        #expect(initialChips[0].isKeyboardFocused)
        initialChips[0].keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(bar.chipButtonsForTesting.count == 3)
        #expect(emittedQueries.count == 1)
        #expect(win.firstResponder === bar.chipButtonsForTesting[0])
        #expect(bar.chipButtonsForTesting[0].isKeyboardFocused)
        #expect(bar.chipButtonsForTesting[0].nextKeyView === bar.chipButtonsForTesting[1])
        #expect(bar.chipButtonsForTesting[2].nextKeyView === bar.addChipButtonForTesting)
        #expect(bar.addChipButtonForTesting.nextKeyView === bar.saveButtonForTesting)

        // Return removes focused last chip ("名称与内容") and hands focus to the previous chip
        let lastChip = bar.chipButtonsForTesting[2]
        #expect(win.makeFirstResponder(lastChip))
        lastChip.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(emittedMatchContent == [false])
        #expect(bar.chipButtonsForTesting.count == 2)
        #expect(win.firstResponder === bar.chipButtonsForTesting[1])
        #expect(bar.chipButtonsForTesting[1].isKeyboardFocused)

        // Delete removes focused chip and hands focus to the remaining chip
        bar.chipButtonsForTesting[1].keyDown(with: try makeKeyEvent(keyCode: 51))
        #expect(bar.chipButtonsForTesting.count == 1)
        #expect(win.firstResponder === bar.chipButtonsForTesting[0])
        #expect(bar.chipButtonsForTesting[0].isKeyboardFocused)

        // Forward Delete removes the final chip and hands focus to addChipButton
        bar.chipButtonsForTesting[0].keyDown(with: try makeKeyEvent(keyCode: 117))
        #expect(bar.chipButtonsForTesting.isEmpty)
        #expect(win.firstResponder === bar.addChipButtonForTesting)

        // Full Keyboard Access off skips chips in Tab navigation, while VoiceOver accessibilityPerformPress still removes them
        bar.update(
            queryText: "ext:pdf",
            scope: .currentFolder,
            matchContent: false,
            isRemotePane: false,
            isReadOnlySmartFolder: false
        )
        bar.layoutSubtreeIfNeeded()
        #expect(bar.chipButtonsForTesting.count == 1)
        let voChip = bar.chipButtonsForTesting[0]
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = false
        #expect(!voChip.canBecomeKeyView)
        #expect(voChip.accessibilityPerformPress())
        #expect(bar.chipButtonsForTesting.isEmpty)
    }

    @MainActor
    @Test("PathBarView and BreadcrumbSegmentView support keyboard navigation and editing")
    func pathBarAndSegmentKeyboardNavigation() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 420, height: 26))
        pathBar.setURL(URL(fileURLWithPath: "/usr/local/bin"))
        pathBar.layoutSubtreeIfNeeded()
        let win = makeTestWindow(contentView: pathBar)
        pathBar.layoutSubtreeIfNeeded()

        var navigatedURL: URL?
        pathBar.onNavigate = { navigatedURL = $0 }

        #expect(pathBar.canBecomeKeyView)
        #expect(win.makeFirstResponder(pathBar))

        // Space/Return on PathBarView enters inline path editing
        pathBar.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(pathBar.isEditingForTesting)
        pathBar.endEditing()
        #expect(!pathBar.isEditingForTesting)

        let segments = pathBar.visibleSegmentButtonsForTesting
        #expect(!segments.isEmpty)
        let firstSeg = segments[0]
        #expect(firstSeg.canBecomeKeyView)
        #expect(win.makeFirstResponder(firstSeg))
        firstSeg.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(navigatedURL == firstSeg.url)
    }

    // MARK: - 4. Pane, PaneHeaderBar, and BottomPanelResizeBar

    @MainActor
    @Test("PaneView, PaneHeaderBar, and BottomPanelResizeBar support keyboard focus and operation")
    func paneAndSplitterKeyboardSupport() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let paneID = UUID()
        let pane = PaneView(paneID: paneID)
        pane.frame = NSRect(x: 0, y: 0, width: 320, height: 240)
        pane.configure(
            pane: PaneState(id: paneID, currentURL: URL(fileURLWithPath: "/tmp")),
            isActive: false,
            showHeader: true,
            isMultiPane: true,
            isMaximized: false,
            syncOn: false
        )
        var activatedPane: UUID?
        pane.onActivated = { activatedPane = $0 }

        let bottomPanel = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 480, height: 200))
        var proposedHeights: [CGFloat] = []
        var resetCount = 0
        bottomPanel.onHeightChanged = { h, _ in proposedHeights.append(h) }
        bottomPanel.onResetHeightRequested = { resetCount += 1 }

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        container.addSubview(pane)
        container.addSubview(bottomPanel)
        let win = makeTestWindow(contentView: container)

        // PaneView focus activates pane
        #expect(pane.canBecomeKeyView)
        #expect(win.makeFirstResponder(pane))
        #expect(activatedPane == paneID)

        // PaneHeaderBar focus activates pane
        activatedPane = nil
        #expect(pane.header.canBecomeKeyView)
        #expect(win.makeFirstResponder(pane.header))
        #expect(activatedPane == paneID)

        // StatusBarPathView supports keyboard focus and enters path editing on primary action
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 640, height: DesignTokens.statusBarHeight + 2))
        statusBar.update(pane: PaneState(id: paneID, currentURL: URL(fileURLWithPath: "/tmp")), statusText: "", activeTasks: 0, totalTasks: 0)
        statusBar.layoutSubtreeIfNeeded()
        container.addSubview(statusBar)
        let statusPath = statusBar.pathBarViewForTesting
        #expect(statusPath.canBecomeKeyView)
        #expect(win.makeFirstResponder(statusPath))
        #expect(statusPath.handleKeyboardPrimaryAction() == true)
        #expect(statusPath.isEditingPath == true)

        // BottomPanelResizeBar Up/Down/Shift-Up/Return
        let resizeBar = bottomPanel.resizeBarForTesting
        #expect(resizeBar.canBecomeKeyView)
        #expect(win.makeFirstResponder(resizeBar))
        resizeBar.keyDown(with: try makeKeyEvent(keyCode: 126))  // Up -> +16
        resizeBar.keyDown(with: try makeKeyEvent(keyCode: 125, modifiers: [.shift]))  // Shift-Down -> -48
        resizeBar.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))  // Return -> reset
        #expect(proposedHeights == [216, 152])
        #expect(resetCount == 1)
    }

    // MARK: - 5. Stash, HoverMenu, and Terminal Completion Controls

    @MainActor
    @Test("StashStackSummaryView and StashHoverFileRowView support keyboard focus and activation")
    func stashControlsKeyboardSupport() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let entry = FileEntry(url: URL(fileURLWithPath: "/tmp/demo.txt"), isDirectory: false, fileSize: 42)
        let item = StashItem(entry: entry)

        let shelf = StashShelfView(frame: NSRect(x: 0, y: 0, width: 480, height: 42))
        let summary = shelf.stackSummaryViewForTesting
        #expect(!summary.isKeyboardFocusable)  // empty stash is not focusable

        shelf.setItems([item])
        #expect(summary.isKeyboardFocusable)

        let win = makeTestWindow(contentView: shelf)
        var openedStack = false
        shelf.onOpenStackPopover = { _ in openedStack = true }
        #expect(win.makeFirstResponder(summary))
        summary.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(openedStack)

        var revealed: FileEntry?
        var removedID: String?
        let popVC = StashItemsPopoverController(
            items: [item],
            expireMinutes: 30,
            onRemoveItem: { removedID = $0 },
            onRevealItem: { revealed = $0 },
            onClearAll: {},
            onClose: {}
        )
        _ = popVC.view
        let popWin = makeTestWindow(contentView: popVC.view)
        let rows = popVC.rowViewsForTesting
        #expect(rows.count == 1)
        #expect(rows[0].canBecomeKeyView)
        #expect(popWin.makeFirstResponder(rows[0]))
        rows[0].keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(revealed?.url == entry.url)
        rows[0].keyDown(with: try makeKeyEvent(keyCode: 51))
        #expect(removedID == item.id)
    }

    @MainActor
    @Test("HoverActionRowView, HoverMenuCoordinator, and StashSmartClassifyPopoverController preserve Tab navigation")
    func hoverMenuAndMonitorKeyboardSupport() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        var triggeredID: String?
        let enabledItem = HoverMenuActionItem(id: "open", title: "打开", symbol: "folder") {
            triggeredID = "open"
        }
        let disabledItem = HoverMenuActionItem(id: "disabled", title: "禁用", symbol: "nosign", isEnabled: false) {}

        let menuVC = HoverActionMenuController(sections: [
            HoverMenuActionSection(title: nil, items: [enabledItem, disabledItem])
        ])
        _ = menuVC.view
        let win = makeTestWindow(contentView: menuVC.view)

        let rows = menuVC.rowViewsForTesting
        #expect(rows.count == 2)
        #expect(rows[0].canBecomeKeyView)
        #expect(!rows[1].canBecomeKeyView)

        #expect(win.makeFirstResponder(rows[0]))
        rows[0].keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(triggeredID == "open")

        // Verify HoverMenuCoordinator never swallows Tab (keyCode 48)
        let coordinator = HoverMenuCoordinator<String>()
        let anchor = NSView(frame: NSRect(x: 20, y: 20, width: 40, height: 24))
        let hostWin = makeTestWindow(contentView: anchor)
        _ = hostWin
        coordinator.presentPinned(menuVC, for: "test", anchor: anchor)
        let tabEvent = try makeKeyEvent(keyCode: 48, characters: "\t")
        let returnedTab = coordinator.handleLocalMonitorEvent(tabEvent)
        #expect(returnedTab != nil)
        coordinator.dismiss()

        // Verify StashSmartClassifyPopoverController never swallows Tab (keyCode 48)
        let classifyVC = StashSmartClassifyPopoverController(
            suggestions: [],
            onConfirm: { _ in },
            onOpenGhostDiff: { _ in },
            onCancel: {}
        )
        _ = classifyVC.view
        _ = makeTestWindow(contentView: classifyVC.view)
        let returnedClassifyTab = classifyVC.handleKeyMonitorEvent(tabEvent)
        #expect(returnedClassifyTab != nil)
    }

    @MainActor
    @Test("CompletionSuggestionListView supports Up/Down, Return select, and Delete in historySearch mode")
    func completionSuggestionListKeyboardSupport() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let suggestions = [
            TerminalCommandSuggestion(
                command: "git status",
                ghostSuffix: "",
                score: 10,
                count: 3,
                lastUsedAt: Date(),
                scopeMatched: true,
                source: .gotoo,
                matchedRanges: []
            ),
            TerminalCommandSuggestion(
                command: "swift test",
                ghostSuffix: "",
                score: 8,
                count: 2,
                lastUsedAt: Date(),
                scopeMatched: false,
                source: .gotoo,
                matchedRanges: []
            ),
        ]

        let popup = TerminalCompletionPopupView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        popup.configure(mode: .historySearch, suggestions: suggestions, selectedIndex: 0)
        let win = makeTestWindow(contentView: popup)

        var selectedCommand: String?
        var deletedCommand: String?
        popup.onSelectSuggestion = { item, _ in selectedCommand = item.command }
        popup.onDeleteSuggestion = { item in deletedCommand = item.command }

        let listView = popup.suggestionListViewForTesting
        #expect(listView.canBecomeKeyView)
        #expect(win.makeFirstResponder(listView))

        listView.keyDown(with: try makeKeyEvent(keyCode: 125))  // Down -> index 1
        #expect(popup.selectedIndex == 1)

        listView.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(selectedCommand == "swift test")

        listView.keyDown(with: try makeKeyEvent(keyCode: 51))
        #expect(deletedCommand == "swift test")
    }

    // MARK: - 6. Deterministic Window Key-View Loops

    @MainActor
    @Test("MainWindowController maintains a closed deterministic key-view loop across toggles")
    func mainWindowKeyViewLoop() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        let origSettings = AppState.shared.settings
        defer {
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
            AppState.shared.updateSettings { $0 = origSettings }
        }

        let controller = MainWindowController()
        let win = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            win.orderOut(nil)
        }

        let initial = walkKeyViewLoop(in: win)
        #expect(initial.closed)
        #expect(initial.visited.count >= 5)
        if !controller.sidebarView.isHidden {
            #expect(win.initialFirstResponder !== controller.sidebarZoomButton)
        }
        #expect(!controller.sidebarZoomButton.showsKeyboardFocusRing)
        #expect(initial.visited.contains(where: { $0 === controller.sidebarZoomButton }))
        #expect(initial.visited.contains(where: { $0 === controller.workspaceSwitcher }))

        controller.toggleSidebar()
        let afterSidebar = walkKeyViewLoop(in: win)
        #expect(afterSidebar.closed)

        controller.togglePreview()
        let afterPreview = walkKeyViewLoop(in: win)
        #expect(afterPreview.closed)

        controller.toggleStashShelf()
        let afterStash = walkKeyViewLoop(in: win)
        #expect(afterStash.closed)
    }

    @MainActor
    @Test("PreferencesWindowController maintains a closed key-view loop across page switches")
    func preferencesWindowKeyViewLoop() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let prefs = PreferencesWindowController()
        let win = try #require(prefs.window)

        let initial = walkKeyViewLoop(in: win)
        #expect(initial.closed)
        #expect(win.initialFirstResponder === prefs.sidebarTableForTesting)
        #expect(initial.visited.contains(where: { $0 === prefs.settingsSearchFieldForTesting.textField }))
        #expect(initial.visited.contains(where: { $0 === prefs.serviceStatusCardForTesting }))
        #expect(initial.visited.contains(where: { $0 === prefs.sidebarTableForTesting }))

        prefs.showPage(.themes)
        let themesLoop = walkKeyViewLoop(in: win)
        #expect(themesLoop.closed)

        prefs.showPage(.shortcuts)
        let shortcutsLoop = walkKeyViewLoop(in: win)
        #expect(shortcutsLoop.closed)
    }

    @MainActor
    @Test("Secondary standalone windows build closed deterministic key-view loops")
    func secondaryWindowsKeyViewLoops() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-kvl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("test.sqlite"))

        let panel = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 720, height: BottomAIPanelView.defaultHeight))
        let hostWin = makeTestWindow(contentView: panel)

        let inboxWin = AutoInboxRulesWindowController(engine: AutoInboxEngine(database: db), embedded: true)
        panel.setMode(.inbox)
        panel.mountContentView(inboxWin.rootView, for: .inbox)
        panel.mountHeaderAccessory(inboxWin.embeddedHeaderAccessoryView, for: .inbox)
        panel.layoutSubtreeIfNeeded()
        GotooKeyViewLoop.rebuild(in: hostWin, orderedRoots: [panel])
        let inboxLoop = walkKeyViewLoop(in: hostWin)
        #expect(inboxLoop.closed)
        #expect(!inboxLoop.visited.isEmpty)

        inboxWin.switchTab(1)
        panel.layoutSubtreeIfNeeded()
        GotooKeyViewLoop.rebuild(in: hostWin, orderedRoots: [panel])
        let inboxTab1Loop = walkKeyViewLoop(in: hostWin)
        #expect(inboxTab1Loop.closed)

        let dedupeWin = DedupeStudioWindowController(directory: dir, precomputedGroups: [], embedded: true)
        panel.setMode(.dedupe)
        panel.mountContentView(dedupeWin.rootView, for: .dedupe)
        panel.mountHeaderAccessory(dedupeWin.embeddedHeaderAccessoryView, for: .dedupe)
        panel.layoutSubtreeIfNeeded()
        GotooKeyViewLoop.rebuild(in: hostWin, orderedRoots: [panel])
        let dedupeLoop = walkKeyViewLoop(in: hostWin)
        #expect(dedupeLoop.closed)
        #expect(!dedupeLoop.visited.isEmpty)

        let timelineWin = TransactionTimelineWindowController(journal: TransactionJournal(database: db), embedded: true)
        panel.setMode(.timeline)
        panel.mountContentView(timelineWin.rootView, for: .timeline)
        panel.mountHeaderAccessory(timelineWin.embeddedHeaderAccessoryView, for: .timeline)
        panel.layoutSubtreeIfNeeded()
        GotooKeyViewLoop.rebuild(in: hostWin, orderedRoots: [panel])
        let timelineLoop = walkKeyViewLoop(in: hostWin)
        #expect(timelineLoop.closed)
        #expect(!timelineLoop.visited.isEmpty)
    }

    @MainActor
    @Test("DirectoryErrorOverlayView chains buttons linearly without self-loops and coalesces rebuild notifications")
    func directoryErrorOverlayLinearChainingAndCoalescing() {
        let overlay = DirectoryErrorOverlayView(frame: NSRect(x: 0, y: 0, width: 220, height: 200), compact: true)
        overlay.isHidden = true
        var rebuildCount = 0
        overlay.onKeyViewLoopNeedsRebuild = { rebuildCount += 1 }

        // Multi-button permission error: linear chain, last button has nextKeyView == nil
        let permError = DirectoryLoadError.permissionDenied(path: "/tmp/locked")
        overlay.configure(error: permError)
        #expect(!overlay.isHidden)
        #expect(overlay.visibleActionButtons.count == 2)
        #expect(overlay.openSettingsButton.nextKeyView === overlay.retryButton)
        #expect(overlay.retryButton.nextKeyView == nil)
        #expect(rebuildCount == 1)

        // Identical reconfiguration coalesces without firing another rebuild
        overlay.configure(error: permError)
        #expect(rebuildCount == 1)

        // Single-button non-permission error: no self-loop, hidden button cleared
        overlay.configure(error: .notFound(path: "/"))
        #expect(overlay.visibleActionButtons.count == 1)
        #expect(overlay.visibleActionButtons[0] === overlay.retryButton)
        #expect(overlay.openSettingsButton.nextKeyView == nil)
        #expect(overlay.retryButton.nextKeyView == nil)
        #expect(overlay.retryButton.nextKeyView !== overlay.retryButton)
        #expect(rebuildCount == 2)

        // Clearing error hides overlay, clears links, and fires once
        overlay.configure(error: nil)
        #expect(overlay.isHidden)
        #expect(overlay.openSettingsButton.nextKeyView == nil)
        #expect(overlay.retryButton.nextKeyView == nil)
        #expect(rebuildCount == 3)

        // Repeated nil reconfiguration coalesces
        overlay.configure(error: nil)
        #expect(rebuildCount == 3)
    }

    @MainActor
    @Test("MainWindowController integrates PaneLoadStateOverlayView into key-view loop for Tab and Shift-Tab exit")
    func mainWindowKeyViewLoopIntegratesStandardDirectoryErrorOverlay() async throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        await controller.waitForPendingDirectoryLoads()

        let win = try #require(controller.window)
        let paneID = try #require(state.activePane?.id)
        let paneView = try #require(controller.workspaceGrid.paneView(for: paneID))
        let browser = paneView.browserView
        let overlay = browser.loadStateOverlay

        // Multi-button permission error overlay
        let lockedURL = URL(fileURLWithPath: "/tmp/gotoo-kvl-locked")
        let permPane = PaneState(id: paneID, currentURL: lockedURL, viewMode: .list, localLoadError: .permissionDenied(path: lockedURL.path))
        browser.update(pane: permPane)

        let openSettingsBtn = try #require(overlay.actionButton(for: .openSystemSettings))
        let retryBtn = try #require(overlay.actionButton(for: .retry))
        let goUpBtn = try #require(overlay.actionButton(for: .goUp))

        let permLoop = walkKeyViewLoop(in: win)
        #expect(permLoop.closed)
        #expect(win.initialFirstResponder === openSettingsBtn)
        #expect(permLoop.visited.contains(where: { $0 === openSettingsBtn }))
        #expect(permLoop.visited.contains(where: { $0 === retryBtn }))
        #expect(permLoop.visited.contains(where: { $0 === goUpBtn }))

        // Tab from last overlay button exits the overlay; Shift-Tab from first button exits the overlay
        let nextAfterOverlay = try #require(goUpBtn.nextKeyView)
        #expect(!nextAfterOverlay.isDescendant(of: overlay))
        let firstIdx = try #require(permLoop.visited.firstIndex(where: { $0 === openSettingsBtn }))
        let prevBeforeOverlay = permLoop.visited[(firstIdx - 1 + permLoop.visited.count) % permLoop.visited.count]
        #expect(!prevBeforeOverlay.isDescendant(of: overlay))

        // Single-button standard overlay (root path cannot go up, non-permission error)
        let rootURL = URL(fileURLWithPath: "/")
        let singleBtnPane = PaneState(id: paneID, currentURL: rootURL, viewMode: .list, localLoadError: .notFound(path: rootURL.path))
        browser.update(pane: singleBtnPane)

        let singleRetryBtn = try #require(overlay.actionButton(for: .retry))
        let singleLoop = walkKeyViewLoop(in: win)
        #expect(singleLoop.closed)
        #expect(overlay.visibleActionButtons.count == 1)
        #expect(singleRetryBtn.nextKeyView !== singleRetryBtn)
        let nextAfterSingle = try #require(singleRetryBtn.nextKeyView)
        #expect(!nextAfterSingle.isDescendant(of: overlay))
        let retryIdx = try #require(singleLoop.visited.firstIndex(where: { $0 === singleRetryBtn }))
        let prevBeforeSingle = singleLoop.visited[(retryIdx - 1 + singleLoop.visited.count) % singleLoop.visited.count]
        #expect(!prevBeforeSingle.isDescendant(of: overlay))

        // Focus restoration on recovery when primary button holds focus
        overlay.focusPrimaryAction()
        #expect(win.firstResponder === singleRetryBtn)

        let recoveredPane = PaneState(id: paneID, currentURL: URL(fileURLWithPath: "/tmp"), viewMode: .list, localLoadError: nil)
        browser.update(pane: recoveredPane)

        #expect(overlay.isHidden)
        let recoveredLoop = walkKeyViewLoop(in: win)
        #expect(recoveredLoop.closed)
        #expect(!recoveredLoop.visited.contains(where: { $0 === singleRetryBtn }))
        if let responderView = win.firstResponder as? NSView {
            #expect(!responderView.isDescendant(of: overlay))
        }
    }

    @MainActor
    @Test("Miller column compact single-button DirectoryErrorOverlayView exits window key-view loop and restores focus on recovery")
    func millerColumnsCompactSingleButtonOverlayExitsWindowKeyViewLoop() async throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-kvl-columns-\(UUID().uuidString)", isDirectory: true)
        let vanishingDir = rootDir.appendingPathComponent("VanishingSubfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: vanishingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        await controller.waitForPendingDirectoryLoads()

        let win = try #require(controller.window)
        let paneID = try #require(state.activePane?.id)
        controller.setViewMode(.columns, paneID: paneID)
        controller.navigatePane(paneID, to: rootDir)
        await controller.waitForPendingDirectoryLoads()

        let paneView = try #require(controller.workspaceGrid.paneView(for: paneID))
        let columnsView = paneView.browserView.columnsView
        let entryURL = try #require(state.activePane?.entries.first?.url)

        // Remove subfolder after root listing so selecting it produces a non-permission (.notFound) single-button compact overlay
        try FileManager.default.removeItem(at: vanishingDir)
        columnsView.selectURLsForTesting([entryURL], inColumn: 0)
        await columnsView.waitForPendingColumnLoads()

        let compactOverlay = try #require(columnsView.columnErrorOverlayForTesting(at: 1))
        #expect(!compactOverlay.isHidden)
        #expect(compactOverlay.visibleActionButtons.count == 1)
        #expect(compactOverlay.visibleActionButtons[0] === compactOverlay.retryButton)

        let loop = walkKeyViewLoop(in: win)
        #expect(loop.closed)
        #expect(loop.visited.contains(where: { $0 === compactOverlay.retryButton }))
        #expect(compactOverlay.retryButton.nextKeyView !== compactOverlay.retryButton)

        let nextView = try #require(compactOverlay.retryButton.nextKeyView)
        #expect(!nextView.isDescendant(of: compactOverlay))
        let retryIdx = try #require(loop.visited.firstIndex(where: { $0 === compactOverlay.retryButton }))
        let prevView = loop.visited[(retryIdx - 1 + loop.visited.count) % loop.visited.count]
        #expect(!prevView.isDescendant(of: compactOverlay))

        // Focus compact overlay retryButton, restore folder, retry, and verify focus restores to column table
        compactOverlay.focusPrimaryAction()
        #expect(win.firstResponder === compactOverlay.retryButton)

        try FileManager.default.createDirectory(at: vanishingDir, withIntermediateDirectories: true)
        columnsView.triggerColumnRetryForTesting(at: 1)
        await columnsView.waitForPendingColumnLoads()

        #expect(compactOverlay.isHidden)
        let recoveredTable = try #require(columnsView.columnTableForTesting(at: 1))
        #expect(win.firstResponder === recoveredTable)

        let recoveredLoop = walkKeyViewLoop(in: win)
        #expect(recoveredLoop.closed)
        #expect(!recoveredLoop.visited.contains(where: { $0 === compactOverlay.retryButton }))
        #expect(recoveredLoop.visited.contains(where: { $0 === recoveredTable }))
    }

    // MARK: - 7. Focus-Aware Text Fields, Mouse-Click Guard & Pill Button

    @MainActor
    private func makeOtherEvent(type: NSEvent.EventType) throws -> NSEvent {
        try #require(
            NSEvent.otherEvent(
                with: type,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 0,
                data1: 0,
                data2: 0
            ))
    }

    @MainActor
    private func makeMouseEvent(type: NSEvent.EventType) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1.0
            ))
    }

    @MainActor
    @Test("All five borderless search and filter text fields activate focus border immediately on first responder")
    func borderlessTextFieldsImmediateFocusBorder() {
        let theme = AppState.shared.resolvedTheme
        let expectedAccentBorder = theme.accent.withAlphaComponent(0.85)
        let expectedHairlineWidth: CGFloat = theme.isIncreasedContrast ? 1.0 : DesignTokens.strokeHairline
        let expectedToolbarUnfocusedWidth: CGFloat = theme.isIncreasedContrast ? 1.0 : 0.5
        let expectedQuickFilterAccentBorder = theme.accent.withAlphaComponent(0.75)

        // 1. GotooCapsuleSearchField
        let capsule = GotooCapsuleSearchField(frame: NSRect(x: 0, y: 0, width: 240, height: 26))
        let capsuleWin = makeTestWindow(contentView: capsule)
        #expect(capsuleWin.makeFirstResponder(capsule.textField))
        #expect(capsule.bgView.borderWidth == 1.5)
        #expect(capsule.bgView.borderColor == expectedAccentBorder)
        #expect(capsuleWin.makeFirstResponder(nil))
        #expect(capsule.bgView.borderWidth == expectedHairlineWidth)

        // 2. SidebarView.searchField
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 224, height: 380))
        let sidebarWin = makeTestWindow(contentView: sidebar)
        var sidebarFocusStates: [Bool] = []
        sidebar.onSearchFocusChanged = { sidebarFocusStates.append($0) }
        sidebar.openSearchFromTriggerForTesting()
        #expect(sidebar.isSearchFocusedForTesting)
        #expect(sidebar.searchContainerForTesting.borderWidth == 1.5)
        #expect(sidebar.searchContainerForTesting.borderColor == expectedAccentBorder)
        #expect(sidebarFocusStates == [true])
        #expect(sidebarWin.makeFirstResponder(nil))
        #expect(sidebar.searchContainerForTesting.borderWidth == expectedToolbarUnfocusedWidth)
        #expect(sidebarFocusStates == [true, false])

        // 3. CommandPaletteView.searchField
        let palette = CommandPaletteView()
        #expect(palette.makeFirstResponder(palette.searchField))
        #expect(palette.searchContainer.borderWidth == 1.5)
        #expect(palette.searchContainer.borderColor == expectedAccentBorder)
        #expect(palette.makeFirstResponder(nil))
        #expect(palette.searchContainer.borderWidth == expectedToolbarUnfocusedWidth)

        // 4. WorkspacePopoverController.searchField and nameField
        let popover = WorkspacePopoverController()
        _ = popover.view
        let popoverWin = makeTestWindow(contentView: popover.view)
        #expect(popoverWin.makeFirstResponder(popover.searchField))
        #expect(popover.searchContainer.borderWidth == 1.5)
        #expect(popover.searchContainer.borderColor == expectedAccentBorder)
        #expect(popoverWin.makeFirstResponder(popover.nameField))
        #expect(popover.searchContainer.borderWidth == expectedHairlineWidth)
        #expect(popover.nameFieldBg.borderWidth == 1.5)
        #expect(popover.nameFieldBg.borderColor == expectedAccentBorder)
        #expect(popoverWin.makeFirstResponder(nil))
        #expect(popover.nameFieldBg.borderWidth == expectedHairlineWidth)

        // 5. FileBrowserView.quickFilterField
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
        let browserWin = makeTestWindow(contentView: browser)
        browser.openQuickFilter()
        #expect(browserWin.firstResponder === browser.quickFilterFieldForTesting.currentEditor())
        #expect(browser.quickFilterBarForTesting.borderWidth == 1.0)
        #expect(browser.quickFilterBarForTesting.borderColor == expectedQuickFilterAccentBorder)
        #expect(browserWin.makeFirstResponder(nil))
        #expect(browser.quickFilterBarForTesting.borderWidth == DesignTokens.strokeHairline)

        // Placeholder updates during active editing must not spuriously clear focus state
        var focusEvents: [Bool] = []
        let standalone = GotooFocusAwareTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        standalone.onFocusChanged = { focusEvents.append($0) }
        let standaloneWin = makeTestWindow(contentView: standalone)
        #expect(standaloneWin.makeFirstResponder(standalone))
        standalone.placeholderAttributedString = NSAttributedString(string: "Updated")
        #expect(focusEvents == [true])
        #expect(standaloneWin.makeFirstResponder(nil))
        #expect(focusEvents == [true, false])
    }

    @MainActor
    @Test("isCurrentEventMouseClick allows non-mouse system events and suppresses mouse click focus rings")
    func mouseClickGuardEventTypes() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer {
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
            GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        }

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 100))
        let btn = IconToolButton(symbol: "sidebar.left", tooltip: "侧栏")
        btn.frame = NSRect(x: 10, y: 10, width: 28, height: 28)
        let pill = GotooPillButton(title: "确定", style: .neutral)
        pill.frame = NSRect(x: 50, y: 10, width: 72, height: 26)
        root.addSubview(btn)
        root.addSubview(pill)
        let win = makeTestWindow(contentView: root)

        let nonMouseTypes: [NSEvent.EventType] = [
            .appKitDefined,
            .systemDefined,
            .applicationDefined,
        ]
        for eventType in nonMouseTypes {
            GotooKeyboardNavigation.currentEventOverrideForTesting = try makeOtherEvent(type: eventType)
            #expect(!isCurrentEventMouseClick())
            #expect(btn.acceptsFirstResponder)
            #expect(win.makeFirstResponder(btn))
            #expect(btn.showsKeyboardFocusRing)
            #expect(win.makeFirstResponder(nil))
        }

        let mouseTypes: [NSEvent.EventType] = [
            .leftMouseDown,
            .rightMouseDown,
            .otherMouseDown,
            .leftMouseUp,
            .rightMouseUp,
            .otherMouseUp,
        ]
        for eventType in mouseTypes {
            GotooKeyboardNavigation.currentEventOverrideForTesting = try makeMouseEvent(type: eventType)
            #expect(isCurrentEventMouseClick())
            #expect(!btn.acceptsFirstResponder)
            #expect(win.makeFirstResponder(pill))
            #expect(!pill.showsKeyboardFocusRing)
            #expect(win.makeFirstResponder(nil))
        }
    }

    @MainActor
    @Test("GotooPillButton reads GotooKeyboardNavigation.isFullKeyboardAccessEnabled on focus")
    func pillButtonUsesSharedFullKeyboardAccessFlag() {
        defer {
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
            GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        }

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
        let pill = GotooPillButton(title: "保存", style: .accent)
        pill.frame = NSRect(x: 16, y: 16, width: 80, height: 26)
        root.addSubview(pill)
        let win = makeTestWindow(contentView: root)

        GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        #expect(win.makeFirstResponder(pill))
        #expect(pill.showsKeyboardFocusRing)

        #expect(win.makeFirstResponder(nil))
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = false
        #expect(win.makeFirstResponder(pill))
        #expect(!pill.showsKeyboardFocusRing)
    }

    // MARK: - 8. Accessible Window Controllers & Dynamic Loop Rebuilding

    @MainActor
    @Test("All 18 migrated auxiliary windows and sheets inherit GotooAccessibleWindowController with closed key-view loops")
    func allMigratedAccessibleWindowControllers() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-acc-wc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("sample.txt")
        let fileB = dir.appendingPathComponent("other.txt")
        let imgFile = dir.appendingPathComponent("photo.png")
        let archiveFile = dir.appendingPathComponent("bundle.zip")
        try Data("hello".utf8).write(to: fileA)
        try Data("world".utf8).write(to: fileB)
        try Data().write(to: imgFile)
        try Data().write(to: archiveFile)

        let entryA = FileEntry(url: fileA, isDirectory: false, fileSize: 5)
        let entryB = FileEntry(url: fileB, isDirectory: false, fileSize: 5)
        let imgEntry = FileEntry(url: imgFile, isDirectory: false, fileSize: 0)

        let op = AIFileOperation(
            kind: .move,
            sourceURL: fileA,
            destinationURL: dir.appendingPathComponent("Moved/sample.txt"),
            rationale: "整理文件",
            confidence: 0.95
        )
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理计划",
            summary: "移动 1 个文件",
            providerName: "Test",
            operations: [op]
        )
        let report = AIPlanExecutor.ExecutionReport(
            transactionID: nil,
            succeededCount: 0,
            skippedCount: 0,
            errors: ["Permission denied"],
            failedOperations: [
                AIPlanExecutor.FailedOperation(operation: op, fileName: "sample.txt", reason: "Permission denied")
            ]
        )

        let controllers: [(name: String, controller: GotooAccessibleWindowController)] = [
            ("TextPromptSheetController", TextPromptSheetController(title: "重命名", message: "输入名称", initialValue: "demo")),
            ("AIExecutionErrorSheetController", AIExecutionErrorSheetController(report: report, originalPlan: plan)),
            ("FileHashWindowController", FileHashWindowController(url: fileA)),
            ("MatchSelectWindowController", MatchSelectWindowController()),
            ("SyncSelectWindowController", SyncSelectWindowController()),
            ("CompressOptionsWindowController", CompressOptionsWindowController(defaultName: "Archive")),
            ("ConnectServerWindowController", ConnectServerWindowController()),
            ("SSHQuickConnectWindowController", SSHQuickConnectWindowController()),
            ("FileInfoWindowController", FileInfoWindowController(entries: [entryA])),
            ("FileInfoWindowController(multi)", FileInfoWindowController(entries: [entryA, entryB])),
            ("ConflictResolutionWindowController", ConflictResolutionWindowController(source: fileA, existing: fileB, remainingCount: 2)),
            ("ConvertImageWindowController", ConvertImageWindowController(entries: [imgEntry])),
            ("TaskListWindowController", TaskListWindowController()),
            ("ArchiveInspectorWindowController", ArchiveInspectorWindowController(archiveURL: archiveFile)),
            ("BatchRenameWindowController", BatchRenameWindowController(entries: [entryA])),
            ("CloudDriveWindowController", CloudDriveWindowController()),
            ("FolderSyncWindowController", FolderSyncWindowController(leftURL: dir, rightURL: dir)),
            ("GhostDiffWindowController", GhostDiffWindowController(plan: plan)),
        ]

        for item in controllers {
            let win = try #require(item.controller.window, "\(item.name) should have a window")
            defer {
                item.controller.close()
                win.orderOut(nil)
            }

            // 1. Valid closed key-view loop immediately after initialization
            #expect(win.autorecalculatesKeyViewLoop == false, "\(item.name) must disable autorecalculatesKeyViewLoop")
            let initLoop = walkKeyViewLoop(in: win)
            #expect(initLoop.closed, "\(item.name) key-view loop must be closed after init")
            #expect(!initLoop.visited.isEmpty, "\(item.name) key-view loop must contain focusable controls")
            #expect(
                initLoop.visited.allSatisfy { !$0.isHiddenOrHasHiddenAncestor },
                "\(item.name) key-view loop must not include hidden views"
            )

            // 2. Rebuilt deterministically on showWindow(_:)
            item.controller.showWindow(nil)
            #expect(win.autorecalculatesKeyViewLoop == false, "\(item.name) must keep autorecalculatesKeyViewLoop disabled on showWindow")
            let shownLoop = walkKeyViewLoop(in: win)
            #expect(shownLoop.closed, "\(item.name) key-view loop must be closed after showWindow")
            #expect(!shownLoop.visited.isEmpty, "\(item.name) key-view loop must remain populated after showWindow")
        }
    }

    @MainActor
    @Test("Dynamic mode, protocol, and provider switches rebuild key-view loop excluding hidden controls")
    func dynamicModeSwitchesRebuildKeyViewLoop() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-dyn-kvl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("sample.txt")
        try Data("hello".utf8).write(to: fileA)
        let entryA = FileEntry(url: fileA, isDirectory: false, fileSize: 5)

        // 1. ConnectServerWindowController protocol switch (WebDAV -> SSH)
        let serverWC = ConnectServerWindowController()
        let serverWin = try #require(serverWC.window)
        defer { serverWC.close() }
        let webdavLoop = walkKeyViewLoop(in: serverWin)
        #expect(webdavLoop.closed)
        #expect(webdavLoop.visited.allSatisfy { !$0.isHiddenOrHasHiddenAncestor })

        serverWC.selectProtocol(.ssh)
        let sshLoop = walkKeyViewLoop(in: serverWin)
        #expect(sshLoop.closed)
        #expect(sshLoop.visited.allSatisfy { !$0.isHiddenOrHasHiddenAncestor })
        let webdavIDs = Set(webdavLoop.visited.map(ObjectIdentifier.init))
        let sshIDs = Set(sshLoop.visited.map(ObjectIdentifier.init))
        #expect(webdavIDs != sshIDs)

        // 2. BatchRenameWindowController mode switch (.addReplace -> .sequence -> .caseChange)
        let renameWC = BatchRenameWindowController(entries: [entryA])
        let renameWin = try #require(renameWC.window)
        defer { renameWC.close() }
        let addLoop = walkKeyViewLoop(in: renameWin)
        #expect(addLoop.closed)
        #expect(addLoop.visited.allSatisfy { !$0.isHiddenOrHasHiddenAncestor })

        renameWC.selectModeForTesting(.sequence)
        let seqLoop = walkKeyViewLoop(in: renameWin)
        #expect(seqLoop.closed)
        #expect(seqLoop.visited.allSatisfy { !$0.isHiddenOrHasHiddenAncestor })
        #expect(Set(addLoop.visited.map(ObjectIdentifier.init)) != Set(seqLoop.visited.map(ObjectIdentifier.init)))

        renameWC.selectModeForTesting(.caseChange)
        let caseLoop = walkKeyViewLoop(in: renameWin)
        #expect(caseLoop.closed)
        #expect(caseLoop.visited.allSatisfy { !$0.isHiddenOrHasHiddenAncestor })

        // 3. CloudDriveWindowController provider switch (.googleDrive -> .cloud123)
        let cloudWC = CloudDriveWindowController()
        let cloudWin = try #require(cloudWC.window)
        defer { cloudWC.close() }
        let googleLoop = walkKeyViewLoop(in: cloudWin)
        #expect(googleLoop.closed)
        #expect(googleLoop.visited.allSatisfy { !$0.isHiddenOrHasHiddenAncestor })

        cloudWC.selectProviderForTesting(.cloud123)
        let panLoop = walkKeyViewLoop(in: cloudWin)
        #expect(panLoop.closed)
        #expect(panLoop.visited.allSatisfy { !$0.isHiddenOrHasHiddenAncestor })
        #expect(Set(googleLoop.visited.map(ObjectIdentifier.init)) != Set(panLoop.visited.map(ObjectIdentifier.init)))
    }

    @MainActor
    @Test("Sidebar inline search stitches into active SearchFilterBarView as a composite focus group")
    func sidebarSearchAndFilterBarCompositeFocusGroupLoop() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-search-focus-group-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: dir.appendingPathComponent("report.pdf"))
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarCompactRail = false
            $0.sidebarWidth = Double(DesignTokens.sidebarDefaultWidth)
        }

        let controller = MainWindowController()
        controller.screenVisibleWidthOverrideForTesting = 1728
        controller.previewPanel.disableLiveQuickLookView = true
        let win = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            win.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        controller.bootstrap()
        let tab = state.addTab(url: dir, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)
        controller.navigatePane(paneID, to: dir, recordHistory: false)
        win.contentView?.layoutSubtreeIfNeeded()

        let paneView = try #require(controller.workspaceGrid.paneView(for: paneID))
        let filterBar = paneView.browserView.searchFilterBar
        let searchField = controller.sidebarView.searchFieldForTesting
        let clearBtn = controller.sidebarView.searchClearButtonForTesting

        // 1. Opening inline search in expanded sidebar mode stitches searchField -> searchClearBtn -> filterBar -> toolbarView
        controller.focusSearchField()
        win.contentView?.layoutSubtreeIfNeeded()

        #expect(!controller.sidebarView.searchContainerForTesting.isHidden)
        #expect(!filterBar.isHidden)
        #expect(state.activePane?.isSearchFilterBarVisible == true)

        let stitchedLoop = walkKeyViewLoop(in: win)
        #expect(stitchedLoop.closed)
        let uniqueIDs = Set(stitchedLoop.visited.map(ObjectIdentifier.init))
        #expect(uniqueIDs.count == stitchedLoop.visited.count)

        let scopeButtons = filterBar.scopeButtonsForTesting
        let firstScope = try #require(scopeButtons.first)
        let addBtn = filterBar.addChipButtonForTesting
        let saveBtn = filterBar.saveButtonForTesting

        #expect(searchField.nextKeyView === clearBtn)
        #expect(clearBtn.nextKeyView === firstScope)
        #expect(firstScope.previousKeyView === clearBtn)
        #expect(clearBtn.previousKeyView === searchField)

        let toolbarFirst = try #require(saveBtn.nextKeyView)
        #expect(toolbarFirst === controller.toolbarView || toolbarFirst.isDescendant(of: controller.toolbarView))
        #expect(toolbarFirst.previousKeyView === saveBtn)

        // 2. Tabbing across empty searchField -> searchClearBtn -> scopeButtons -> addChipButton -> saveButton keeps both bars open
        let compositeControls: [NSView] = [clearBtn] + scopeButtons + [addBtn, saveBtn]
        for control in compositeControls {
            #expect(win.makeFirstResponder(control))
            win.contentView?.layoutSubtreeIfNeeded()
            #expect(!controller.sidebarView.searchContainerForTesting.isHidden)
            #expect(!filterBar.isHidden)
            #expect(state.activePane?.isSearchFilterBarVisible == true)
        }

        // 3. Shift-Tab order from first scope button returns to searchClearBtn and then searchField
        #expect(win.makeFirstResponder(firstScope))
        #expect(firstScope.previousKeyView === clearBtn)
        #expect(win.makeFirstResponder(clearBtn))
        #expect(clearBtn.previousKeyView === searchField)
        #expect(win.makeFirstResponder(searchField))
        #expect(!controller.sidebarView.searchContainerForTesting.isHidden)
        #expect(!filterBar.isHidden)

        // 4. Activating addChipButton via Space preserves the search session on cancel and rebuilds key-view loop on chip add
        #expect(win.makeFirstResponder(addBtn))
        var sawOpenMenuDuringCancel = false
        filterBar.presentAddFilterMenuOverrideForTesting = { _ in
            sawOpenMenuDuringCancel = filterBar.isAddFilterMenuOpen
            controller.evaluateCompositeSearchFocusRegion()
        }
        addBtn.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(sawOpenMenuDuringCancel)
        #expect(!filterBar.isAddFilterMenuOpen)
        #expect(!controller.sidebarView.searchContainerForTesting.isHidden)
        #expect(!filterBar.isHidden)

        filterBar.presentAddFilterMenuOverrideForTesting = { menu in
            if let contentItem = menu.items.last, let action = contentItem.action {
                _ = contentItem.target?.perform(action, with: contentItem)
            }
        }
        addBtn.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        filterBar.presentAddFilterMenuOverrideForTesting = nil
        win.contentView?.layoutSubtreeIfNeeded()

        let addedChip = try #require(filterBar.chipButtonsForTesting.first)
        #expect(scopeButtons.last?.nextKeyView === addedChip)
        #expect(addedChip.nextKeyView === addBtn)
        #expect(addBtn.previousKeyView === addedChip)

        // Remove chip so search is empty again while focus stays inside SearchFilterBarView
        #expect(win.makeFirstResponder(addedChip))
        addedChip.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(filterBar.chipButtonsForTesting.isEmpty)
        #expect(!filterBar.isHidden)

        // 5. Switching search backend rebuilds scope buttons and updates the stitched loop
        filterBar.update(queryText: "", scope: .remote, matchContent: false, searchBackend: .remote)
        let remoteScopeBtn = try #require(filterBar.scopeButtonsForTesting.first)
        #expect(clearBtn.nextKeyView === remoteScopeBtn)
        filterBar.update(queryText: "", scope: .currentFolder, matchContent: false, searchBackend: .local)
        let restoredFirstScope = try #require(filterBar.scopeButtonsForTesting.first)
        #expect(clearBtn.nextKeyView === restoredFirstScope)

        // 6. Tabbing past saveButton into toolbarView with empty query & no filters collapses both bars and rebuilds loop
        #expect(win.makeFirstResponder(saveBtn))
        let nextToolbarView = try #require(saveBtn.nextKeyView)
        #expect(win.makeFirstResponder(nextToolbarView))
        win.contentView?.layoutSubtreeIfNeeded()

        #expect(controller.sidebarView.searchContainerForTesting.isHidden)
        #expect(filterBar.isHidden)
        #expect(state.activePane?.isSearchFilterBarVisible == false)
        let collapsedLoop = walkKeyViewLoop(in: win)
        #expect(collapsedLoop.closed)
        #expect(!collapsedLoop.visited.contains(where: { $0 === searchField || $0 === clearBtn || $0 === saveBtn }))
    }

    @MainActor
    @Test("Escape and clear button exit composite search and compact or hidden sidebar popovers remain intact")
    func sidebarSearchCompositeFocusEscapeClearAndCompactPopovers() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-search-escape-compact-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarCompactRail = false
            $0.sidebarWidth = Double(DesignTokens.sidebarDefaultWidth)
        }

        let controller = MainWindowController()
        controller.screenVisibleWidthOverrideForTesting = 1728
        controller.previewPanel.disableLiveQuickLookView = true
        let win = try #require(controller.window)
        defer {
            controller.terminalPanel.terminateSession()
            win.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        controller.bootstrap()
        let tab = state.addTab(url: dir, layout: .single, activate: true)
        let paneID = try #require(tab.panes.first?.id)
        controller.navigatePane(paneID, to: dir, recordHistory: false)
        win.contentView?.layoutSubtreeIfNeeded()

        let paneView = try #require(controller.workspaceGrid.paneView(for: paneID))
        let filterBar = paneView.browserView.searchFilterBar
        let clearBtn = controller.sidebarView.searchClearButtonForTesting

        // 1. Activating searchClearBtn via Space closes both bars and restores focus to a valid control
        controller.focusSearchField()
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(win.makeFirstResponder(clearBtn))
        clearBtn.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(controller.sidebarView.searchContainerForTesting.isHidden)
        #expect(filterBar.isHidden)
        #expect(win.firstResponder !== clearBtn)
        #expect((win.firstResponder as? NSView)?.isHiddenOrHasHiddenAncestor != true)

        // 2. Pressing Escape from searchClearBtn closes both bars
        controller.focusSearchField()
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(win.makeFirstResponder(clearBtn))
        clearBtn.keyDown(with: try makeKeyEvent(keyCode: 53))
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(controller.sidebarView.searchContainerForTesting.isHidden)
        #expect(filterBar.isHidden)

        // 3. Pressing Escape from a control inside SearchFilterBarView closes both bars and restores focus
        controller.focusSearchField()
        win.contentView?.layoutSubtreeIfNeeded()
        let firstScope = try #require(filterBar.scopeButtonsForTesting.first)
        #expect(win.makeFirstResponder(firstScope))
        let escEvent = try makeKeyEvent(keyCode: 53)
        #expect(controller.handleWindowKeyDownIntercept(escEvent))
        win.contentView?.layoutSubtreeIfNeeded()
        #expect(controller.sidebarView.searchContainerForTesting.isHidden)
        #expect(filterBar.isHidden)
        #expect(win.firstResponder !== firstScope)
        #expect((win.firstResponder as? NSView)?.isHiddenOrHasHiddenAncestor != true)

        // 4. Compact sidebar mode opens CompactSearchPopoverController without regression
        controller.sidebarView.setCompactRail(true)
        win.contentView?.layoutSubtreeIfNeeded()
        controller.focusSearchField()
        #expect(controller.sidebarView.isCompactSearchPopoverShownForTesting)
        controller.sidebarView.dismissCompactSearchPopoverIfNeeded()
        controller.sidebarView.setCompactRail(false)

        // 5. Hidden sidebar mode opens StatusBarView CompactSearchPopoverController without regression
        controller.toggleSidebar()
        win.contentView?.layoutSubtreeIfNeeded()
        controller.focusSearchField()
        #expect(controller.statusBar.isCompactSearchPopoverShownForTesting)
        controller.statusBar.resignSearchFocusIfNeeded()
    }

    @MainActor
    @Test("GhostDiffTableView and GhostDiffRowView show keyboard focus ring only when first responder in a key window")
    func ghostDiffTableKeyboardFocusRingState() throws {
        _ = NSApplication.shared
        defer { GotooKeyboardNavigation.currentEventOverrideForTesting = nil }

        let op = AIFileOperation(
            kind: .move,
            sourceURL: URL(fileURLWithPath: "/tmp/focus-item.txt"),
            destinationURL: URL(fileURLWithPath: "/tmp/Archive/focus-item.txt"),
            rationale: "归档文件",
            hasConflict: false,
            isApproved: true
        )
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "焦点测试计划",
            summary: "移动 1 个文件",
            providerName: "Test",
            operations: [op]
        )
        let diffWC = GhostDiffWindowController(plan: plan)
        defer { diffWC.close() }

        let contentView = try #require(diffWC.window?.contentView)
        let keyWin = makeTestWindow(contentView: contentView)
        defer { keyWin.orderOut(nil) }
        contentView.layoutSubtreeIfNeeded()

        func findGhostDiffTable(in root: NSView) -> GhostDiffTableView? {
            if let table = root as? GhostDiffTableView { return table }
            for sub in root.subviews {
                if let found = findGhostDiffTable(in: sub) { return found }
            }
            return nil
        }

        let table = try #require(findGhostDiffTable(in: contentView))
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let rowView = try #require(table.rowView(atRow: 0, makeIfNecessary: true) as? GhostDiffRowView)

        // Initially not first responder -> no keyboard focus ring
        #expect(!table.showsKeyboardFocusRing)
        #expect(!table.isKeyboardFocused)
        #expect(!rowView.shouldDrawKeyboardFocusRing)

        // Becoming first responder via keyboard enables focus ring on the selected row
        GotooKeyboardNavigation.currentEventOverrideForTesting = try makeKeyEvent(keyCode: 48, characters: "\t")
        #expect(keyWin.makeFirstResponder(table))
        #expect(table.showsKeyboardFocusRing)
        #expect(table.isKeyboardFocused)
        #expect(rowView.shouldDrawKeyboardFocusRing)

        // Clicking with mouse clears keyboard focus ring so mouse clicks do not leave stray accent borders
        let mouseEvent = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 10, y: 10),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: keyWin.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1.0
            ))
        GotooKeyboardNavigation.currentEventOverrideForTesting = mouseEvent
        #expect(keyWin.makeFirstResponder(nil))
        #expect(keyWin.makeFirstResponder(table))
        #expect(!table.showsKeyboardFocusRing)
        #expect(!table.isKeyboardFocused)
        #expect(!rowView.shouldDrawKeyboardFocusRing)

        // Keyboard interaction while first responder restores focus ring
        GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        table.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(table.showsKeyboardFocusRing)
        #expect(table.isKeyboardFocused)
        #expect(rowView.shouldDrawKeyboardFocusRing)

        // Resigning first responder clears focus ring
        #expect(keyWin.makeFirstResponder(nil))
        #expect(!table.showsKeyboardFocusRing)
        #expect(!table.isKeyboardFocused)
        #expect(!rowView.shouldDrawKeyboardFocusRing)
    }

    @MainActor
    @Test("GhostDiffTableView auto-selects row 0 on Tab focus when unselected and Space immediately toggles approval")
    func ghostDiffTableAutoSelectsRowZeroOnTabAndTogglesWithSpace() throws {
        _ = NSApplication.shared
        defer { GotooKeyboardNavigation.currentEventOverrideForTesting = nil }

        let op0 = AIFileOperation(
            kind: .move,
            sourceURL: URL(fileURLWithPath: "/tmp/alpha.pdf"),
            destinationURL: URL(fileURLWithPath: "/tmp/Archive/alpha.pdf"),
            rationale: "归档文档",
            confidence: 0.92,
            hasConflict: false,
            isApproved: true
        )
        let op1 = AIFileOperation(
            kind: .rename,
            sourceURL: URL(fileURLWithPath: "/tmp/beta.txt"),
            destinationURL: URL(fileURLWithPath: "/tmp/beta-clean.txt"),
            rationale: "规范命名",
            confidence: 0.85,
            hasConflict: false,
            isApproved: true
        )
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "键盘操作测试",
            summary: "2 项变更",
            providerName: "Test",
            operations: [op0, op1]
        )
        let diffWC = GhostDiffWindowController(plan: plan)
        defer { diffWC.close() }

        let contentView = try #require(diffWC.window?.contentView)
        let keyWin = makeTestWindow(contentView: contentView)
        defer { keyWin.orderOut(nil) }
        contentView.layoutSubtreeIfNeeded()

        let table = diffWC.tableForTesting
        #expect(table.selectedRow == -1)

        // Tabbing into an unselected table auto-selects row 0 and shows the 1.5pt focus ring
        GotooKeyboardNavigation.currentEventOverrideForTesting = try makeKeyEvent(keyCode: 48, characters: "\t")
        #expect(keyWin.makeFirstResponder(table))
        #expect(table.selectedRow == 0)
        #expect(table.showsKeyboardFocusRing)
        #expect(table.isKeyboardFocused)
        let rowView = try #require(table.rowView(atRow: 0, makeIfNecessary: true) as? GhostDiffRowView)
        #expect(rowView.shouldDrawKeyboardFocusRing)

        // Pressing Space immediately toggles row 0 approval without requiring Down Arrow first
        let statsBefore = diffWC.statsLabelForTesting.stringValue
        GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        table.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        let statsAfterFirstSpace = diffWC.statsLabelForTesting.stringValue
        #expect(statsAfterFirstSpace != statsBefore)
        #expect(statsAfterFirstSpace.contains("1 / 2"))

        table.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(diffWC.statsLabelForTesting.stringValue == statsBefore)
    }

    @MainActor
    @Test("PaneTopDragHandleView joins PaneView key-view loop, reveals pill on focus, and opens layout menu via keyboard and VoiceOver")
    func paneTopDragHandleKeyboardFocusAndMenuActivation() throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer {
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil
            GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        }

        let pane = PaneState(currentURL: URL(fileURLWithPath: "/tmp"))
        let paneView = PaneView(paneID: pane.id)
        let win = makeTestWindow(contentView: paneView)

        var rebuildCount = 0
        paneView.onKeyViewLoopNeedsRebuild = {
            rebuildCount += 1
        }

        // Single-pane mode keeps topDragHandle disabled and excluded from key-view loop
        paneView.configure(
            pane: pane,
            isActive: true,
            showHeader: true,
            isMultiPane: false,
            isMaximized: false,
            syncOn: false
        )
        paneView.layoutSubtreeIfNeeded()

        let handle = paneView.topDragHandle
        #expect((handle as NSView) is GotooFocusableView)
        #expect(!handle.isKeyboardFocusable)
        #expect(!handle.acceptsFirstResponder)
        #expect(!handle.canBecomeKeyView)
        let singlePaneLoop = GotooKeyViewLoop.focusableViews(in: paneView)
        let inSinglePaneLoop = singlePaneLoop.contains(where: { $0 === handle })
        #expect(!inSinglePaneLoop)

        // Multi-pane non-maximized mode enables handle, requests key-view loop rebuild, and includes handle in loop
        paneView.configure(
            pane: pane,
            isActive: true,
            showHeader: true,
            isMultiPane: true,
            isMaximized: false,
            syncOn: false
        )
        paneView.layoutSubtreeIfNeeded()

        #expect(rebuildCount == 1)
        #expect(handle.isKeyboardFocusable)
        #expect(handle.acceptsFirstResponder)
        #expect(handle.canBecomeKeyView)
        #expect(!handle.isPillVisibleForTesting)

        let multiPaneLoop = GotooKeyViewLoop.rebuild(in: win, orderedRoots: [paneView])
        let inMultiPaneLoop = multiPaneLoop.contains(where: { $0 === handle })
        #expect(inMultiPaneLoop)

        // Focusing handle via keyboard reveals expanded pill and enables focus ring
        GotooKeyboardNavigation.currentEventOverrideForTesting = try makeKeyEvent(keyCode: 48, characters: "\t")
        #expect(win.makeFirstResponder(handle))
        #expect(handle.showsKeyboardFocusRing)
        #expect(handle.isKeyboardFocused)
        #expect(handle.isPillVisibleForTesting)
        #expect(handle.isPillExpandedForTesting)
        #expect(!handle.focusRingRect.isEmpty)
        handle.displayIfNeeded()

        // Space, Return, Down Arrow, Shift+F10, accessibilityPerformPress, and accessibilityPerformShowMenu activate pane and open menu
        var activateCount = 0
        var openMenuCount = 0
        handle.onActivatePane = { activateCount += 1 }
        handle.onOpenLayoutMenu = { openMenuCount += 1 }

        GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        handle.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(activateCount == 1)
        #expect(openMenuCount == 1)

        handle.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(activateCount == 2)
        #expect(openMenuCount == 2)

        handle.keyDown(with: try makeKeyEvent(keyCode: 125))
        #expect(activateCount == 3)
        #expect(openMenuCount == 3)

        handle.keyDown(with: try makeKeyEvent(keyCode: 109, modifiers: [.shift]))
        #expect(activateCount == 4)
        #expect(openMenuCount == 4)

        #expect(handle.accessibilityPerformPress())
        #expect(activateCount == 5)
        #expect(openMenuCount == 5)

        #expect(handle.accessibilityPerformShowMenu())
        #expect(activateCount == 6)
        #expect(openMenuCount == 6)

        // Resigning first responder clears focus ring and hides pill when not hovered
        #expect(win.makeFirstResponder(nil))
        #expect(!handle.showsKeyboardFocusRing)
        #expect(!handle.isKeyboardFocused)
        #expect(!handle.isPillVisibleForTesting)

        // Maximizing pane removes handle from key-view loop again
        paneView.configure(
            pane: pane,
            isActive: true,
            showHeader: true,
            isMultiPane: true,
            isMaximized: true,
            syncOn: false
        )
        paneView.layoutSubtreeIfNeeded()
        #expect(rebuildCount == 2)
        #expect(!handle.isKeyboardFocusable)
        let maximizedLoop = GotooKeyViewLoop.focusableViews(in: paneView)
        let inMaximizedLoop = maximizedLoop.contains(where: { $0 === handle })
        #expect(!inMaximizedLoop)
    }

    @MainActor
    @Test("Embedded AutoInbox rebuilds key-view loop on tab/data changes, focuses promptField on edit, and restores focus after mutations")
    func embeddedAutoInboxControllerDrivenLoopAndFocusRestoration() async throws {
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-kvl-inbox-focus-\(UUID().uuidString)", isDirectory: true)
        let watchDir = dir.appendingPathComponent("Watch", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("a".utf8).write(to: watchDir.appendingPathComponent("invoice-a.pdf"))
        try Data("b".utf8).write(to: watchDir.appendingPathComponent("invoice-b.pdf"))

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("focus.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let rule1 = WatchRuleCompiler.compile(
            prompt: "Archive PDF invoices in \(watchDir.path) by year to \(dir.path)/Finance/{YYYY}",
            executionMode: .reviewFirst
        )
        let rule2 = WatchRuleCompiler.compile(
            prompt: "Move dmg installers in \(watchDir.path) older than 30 days to Trash",
            executionMode: .reviewFirst
        )
        try engine.saveRule(rule1)
        try engine.saveRule(rule2)
        _ = await engine.evaluateRule(rule1)

        let panel = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 760, height: BottomAIPanelView.defaultHeight))
        let hostWin = makeTestWindow(contentView: panel)

        let inboxWin = AutoInboxRulesWindowController(engine: engine, embedded: true)
        inboxWin.confirmAutoExecution = { _ in true }
        panel.setMode(.inbox)
        panel.mountContentView(inboxWin.rootView, for: .inbox)
        panel.mountHeaderAccessory(inboxWin.embeddedHeaderAccessoryView, for: .inbox)
        panel.layoutSubtreeIfNeeded()

        // 1. Controller-driven key-view-loop rebuild in embedded mode (no manual GotooKeyViewLoop.rebuild)
        inboxWin.reloadData()
        let pendingLoop = walkKeyViewLoop(in: hostWin)
        #expect(pendingLoop.closed)
        #expect(!pendingLoop.visited.isEmpty)

        // Focus skip button on pending row 0, skip it, verify focus restores to remaining row 0
        #expect(inboxWin.pendingTableForTesting.numberOfRows == 2)
        let pendingCell0 = try #require(inboxWin.pendingTableForTesting.view(atColumn: 0, row: 0, makeIfNecessary: true))
        pendingCell0.layoutSubtreeIfNeeded()
        let pendingControls0 = GotooKeyViewLoop.focusableViews(in: pendingCell0)
        let skipBtn0 = try #require(pendingControls0.first)
        #expect(hostWin.makeFirstResponder(skipBtn0))
        inboxWin.skipPendingRowForTesting(0)
        #expect((hostWin.firstResponder as? NSView)?.isDescendant(of: inboxWin.pendingTableForTesting) == true)

        // Clear all remaining pending items: focus falls back cleanly to header/table control
        inboxWin.clearAllPendingForTesting()
        #expect(hostWin.firstResponder is NSView)

        // 2. Switch to Rules tab: controller-driven rebuild updates loop automatically
        inboxWin.switchTab(1)
        panel.layoutSubtreeIfNeeded()
        let rulesLoop = walkKeyViewLoop(in: hostWin)
        #expect(rulesLoop.closed)
        #expect(rulesLoop.visited.contains(where: { $0 === inboxWin.promptFieldForTesting.textField }))

        // 3. beginEditingRule focuses promptField.textField even in embedded mode
        inboxWin.editRuleRowForTesting(0)
        let responderAfterEdit = hostWin.firstResponder
        let focusedPrompt =
            (responderAfterEdit === inboxWin.promptFieldForTesting.textField)
            || ((responderAfterEdit as? NSTextView)?.delegate as? NSTextField === inboxWin.promptFieldForTesting.textField)
        #expect(focusedPrompt)

        // 4. Focus toggle on rule row 0, toggle & switch mode, verify focus stays on rule row 0
        let ruleCell0 = try #require(inboxWin.rulesTableForTesting.view(atColumn: 0, row: 0, makeIfNecessary: true))
        ruleCell0.layoutSubtreeIfNeeded()
        let ruleToggle0 = try #require(GotooKeyViewLoop.focusableViews(in: ruleCell0).first(where: { $0 is GotooToggleSwitch }))
        #expect(hostWin.makeFirstResponder(ruleToggle0))

        inboxWin.toggleRuleRowForTesting(0, enabled: false)
        #expect(hostWin.firstResponder is GotooToggleSwitch)

        inboxWin.switchRuleModeRowForTesting(0)
        #expect(hostWin.firstResponder is GotooToggleSwitch)

        // 5. Delete rule row 0: focus restores to adjacent remaining row
        inboxWin.deleteRuleRowForTesting(0)
        #expect((hostWin.firstResponder as? NSView)?.isDescendant(of: inboxWin.rulesTableForTesting) == true)

        // 6. Delete last rule with Full Keyboard Access disabled: falls back gracefully to promptField or table
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = false
        inboxWin.deleteRuleRowForTesting(0)
        let fallbackResponder = hostWin.firstResponder
        let isGracefulFallback =
            (fallbackResponder === inboxWin.promptFieldForTesting.textField)
            || ((fallbackResponder as? NSTextView)?.delegate as? NSTextField === inboxWin.promptFieldForTesting.textField)
            || (fallbackResponder === inboxWin.rulesTableForTesting)
        #expect(isGracefulFallback)

        // 7. Sibling dual-host controllers rebuild embedded/standalone loops without regressions
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        let dedupeWin = DedupeStudioWindowController(directory: dir, precomputedGroups: [], embedded: true)
        panel.setMode(.dedupe)
        panel.mountContentView(dedupeWin.rootView, for: .dedupe)
        panel.mountHeaderAccessory(dedupeWin.embeddedHeaderAccessoryView, for: .dedupe)
        panel.layoutSubtreeIfNeeded()
        dedupeWin.rebuildKeyViewLoop()
        #expect(walkKeyViewLoop(in: hostWin).closed)

        let timelineWin = TransactionTimelineWindowController(journal: TransactionJournal(database: db), embedded: true)
        panel.setMode(.timeline)
        panel.mountContentView(timelineWin.rootView, for: .timeline)
        panel.mountHeaderAccessory(timelineWin.embeddedHeaderAccessoryView, for: .timeline)
        panel.layoutSubtreeIfNeeded()
        timelineWin.rebuildKeyViewLoop()
        #expect(walkKeyViewLoop(in: hostWin).closed)

        let smartCleanWin = SmartCleanWindowController(undoService: UndoService(), autoScan: false)
        defer { smartCleanWin.close() }
        if let scWindow = smartCleanWin.window {
            #expect(walkKeyViewLoop(in: scWindow).closed)
        }
    }

    @MainActor
    @Test("Migrated secondary tool-window tables use GotooAccessibleTableView and transition keyboard focus rings")
    func migratedSecondaryTablesFocusRingTransitions() throws {
        _ = NSApplication.shared
        defer { GotooKeyboardNavigation.currentEventOverrideForTesting = nil }

        // 1. BatchRenameWindowController: Tab auto-selects row 0, draws selection background + focus ring, mouse clears ring without clearing selection
        let entryA = FileEntry(url: URL(fileURLWithPath: "/tmp/rename-a.txt"), isDirectory: false, fileSize: 12)
        let entryB = FileEntry(url: URL(fileURLWithPath: "/tmp/rename-b.txt"), isDirectory: false, fileSize: 24)
        let renameWC = BatchRenameWindowController(entries: [entryA, entryB])
        defer { renameWC.close() }

        let renameContent = try #require(renameWC.window?.contentView)
        let renameKeyWin = makeTestWindow(contentView: renameContent)
        defer { renameKeyWin.orderOut(nil) }
        renameContent.layoutSubtreeIfNeeded()

        let renameTable = try #require(renameWC.previewTableForTesting as? GotooAccessibleTableView)
        #expect(renameTable.numberOfRows == 2)
        renameTable.deselectAll(nil)
        #expect(renameTable.selectedRow == -1)

        GotooKeyboardNavigation.currentEventOverrideForTesting = try makeKeyEvent(keyCode: 48, characters: "\t")
        #expect(renameKeyWin.makeFirstResponder(renameTable))
        #expect(renameTable.selectedRow == 0)
        #expect(renameTable.showsKeyboardFocusRing)
        #expect(renameTable.isKeyboardFocused)

        let renameRow = try #require(renameTable.rowView(atRow: 0, makeIfNecessary: true) as? GotooAccessibleTableRowView)
        #expect(renameRow.drawsSelectionBackground)
        #expect(renameRow.shouldDrawKeyboardFocusRing)

        let mouseEvent = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 10, y: 10),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: renameKeyWin.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1.0
            )
        )
        GotooKeyboardNavigation.currentEventOverrideForTesting = mouseEvent
        #expect(renameKeyWin.makeFirstResponder(nil))
        #expect(renameKeyWin.makeFirstResponder(renameTable))
        #expect(!renameTable.showsKeyboardFocusRing)
        #expect(!renameTable.isKeyboardFocused)
        #expect(!renameRow.shouldDrawKeyboardFocusRing)
        #expect(renameTable.selectedRow == 0)

        GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        renameTable.keyDown(with: try makeKeyEvent(keyCode: 125))
        #expect(renameTable.showsKeyboardFocusRing)
        #expect(renameTable.isKeyboardFocused)

        #expect(renameKeyWin.makeFirstResponder(nil))
        #expect(!renameTable.showsKeyboardFocusRing)
        #expect(!renameTable.isKeyboardFocused)
        #expect(!renameRow.shouldDrawKeyboardFocusRing)

        // 2. PreferencesWindowController: sidebarTable uses PrefsSidebarRowView (GotooAccessibleTableRowView subclass)
        let prefsWC = PreferencesWindowController(restoreLastCategory: false)
        defer { prefsWC.close() }
        let prefsContent = try #require(prefsWC.window?.contentView)
        let prefsKeyWin = makeTestWindow(contentView: prefsContent)
        defer { prefsKeyWin.orderOut(nil) }
        prefsContent.layoutSubtreeIfNeeded()

        let sidebarTable = try #require(prefsWC.sidebarTableForTesting as? GotooAccessibleTableView)
        sidebarTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let sidebarRow = try #require(sidebarTable.rowView(atRow: 0, makeIfNecessary: true) as? GotooAccessibleTableRowView)
        #expect(!sidebarRow.shouldDrawKeyboardFocusRing)

        GotooKeyboardNavigation.currentEventOverrideForTesting = try makeKeyEvent(keyCode: 48, characters: "\t")
        #expect(prefsKeyWin.makeFirstResponder(sidebarTable))
        #expect(sidebarTable.isKeyboardFocused)
        #expect(sidebarRow.shouldDrawKeyboardFocusRing)

        // 3. FontPickerPopoverController: uses GotooAccessibleTableView and defers pill fill to FontOptionRowCell
        let fontPicker = FontPickerPopoverController(mode: .ui)
        _ = fontPicker.view
        let fontTable = try #require(fontPicker.tableViewForTesting as? GotooAccessibleTableView)
        let fontRow = try #require(fontPicker.tableView(fontTable, rowViewForRow: 0) as? GotooAccessibleTableRowView)
        #expect(!fontRow.drawsSelectionBackground)
        #expect(fontRow.focusRingInset == NSSize(width: 4, height: 2))

        // 4. BookmarkImportWindowController: uses GotooAccessibleTableView with selection background enabled
        let bookmarkSheet = BookmarkImportWindowController()
        defer { bookmarkSheet.close() }
        let bookmarkTable = try #require(bookmarkSheet.tableViewForTesting as? GotooAccessibleTableView)
        let bookmarkRow = try #require(bookmarkSheet.tableView(bookmarkTable, rowViewForRow: 0) as? GotooAccessibleTableRowView)
        #expect(bookmarkRow.drawsSelectionBackground)
    }

    @MainActor
    @Test("FileInfoWindowController xattrTableView uses GotooAccessibleTableView and sets a localized accessibility label")
    func fileInfoXattrTableAccessibilityAndRowView() throws {
        _ = NSApplication.shared
        let entry = FileEntry(url: URL(fileURLWithPath: "/tmp/xattr-a11y.txt"), isDirectory: false, fileSize: 16)
        let infoWC = FileInfoWindowController(entry: entry)
        defer { infoWC.close() }

        let xattrTable = infoWC.xattrTableViewForTesting
        let label = try #require(xattrTable.accessibilityLabel())
        #expect(!label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        let rowView = try #require(xattrTable.delegate?.tableView?(xattrTable, rowViewForRow: 0) as? GotooAccessibleTableRowView)
        #expect(rowView.drawsSelectionBackground)
    }
}
