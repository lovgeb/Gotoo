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

        let clearBtn = SidebarFilterClearButton(tooltip: "清除")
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
    @Test("PathBarView and SegmentButton support keyboard navigation and editing")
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
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let controller = MainWindowController()
        let win = try #require(controller.window)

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
            ("PermissionOnboardingSheetController", PermissionOnboardingSheetController()),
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
}
