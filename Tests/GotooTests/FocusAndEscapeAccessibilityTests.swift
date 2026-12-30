import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Focus and Escape Accessibility Fixes", .serialized)
struct FocusAndEscapeAccessibilityTests {

    @MainActor
    private func makeHostWindow(width: CGFloat = 1120, height: CGFloat = 720) -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: width, height: height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.contentView = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        win.orderFront(nil)
        return win
    }

    private func makeKeyEvent(
        characters: String,
        charactersIgnoringModifiers: String? = nil,
        modifiers: NSEvent.ModifierFlags = [],
        keyCode: UInt16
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
                charactersIgnoringModifiers: charactersIgnoringModifiers ?? characters,
                isARepeat: false,
                keyCode: keyCode
            ))
    }

    @MainActor
    @Test("EmbeddedTerminalPanelView syncs focus-exit hint and TerminalCanvasView.accessibilityHelp with cyclePane shortcut")
    func terminalFocusExitHintAndAccessibilityHelpSync() {
        let state = AppState.shared
        let origShortcuts = state.settings.customShortcuts
        defer {
            state.updateSettings { $0.customShortcuts = origShortcuts }
        }

        state.updateSettings { $0.customShortcuts = [:] }
        let panel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
        defer { panel.terminateSession() }
        panel.layoutSubtreeIfNeeded()

        let defaultDisplay = state.binding(for: .cyclePane).displayString
        #expect(defaultDisplay == "⌃⇥")
        #expect(panel.focusExitHintText.contains(defaultDisplay))
        #expect((panel.canvasView.accessibilityHelp() ?? "").contains(defaultDisplay))
        let expectedTermRim = panel.cardContainerBounds.insetBy(dx: 0.75, dy: 0.75)
        #expect(abs(panel.innerRimFrame.minX - expectedTermRim.minX) <= 0.5)
        #expect(abs(panel.innerRimFrame.minY - expectedTermRim.minY) <= 0.5)
        #expect(abs(panel.innerRimFrame.width - expectedTermRim.width) <= 0.5)
        #expect(abs(panel.innerRimFrame.height - expectedTermRim.height) <= 0.5)

        let customBinding = KeyBinding(key: "j", modifiers: [.control, .option])
        state.setShortcut(customBinding, for: .cyclePane)
        panel.refreshShortcutTooltips()

        let customDisplay = state.binding(for: .cyclePane).displayString
        #expect(customDisplay == "⌃⌥J")
        #expect(panel.focusExitHintText.contains(customDisplay))
        #expect((panel.canvasView.accessibilityHelp() ?? "").contains(customDisplay))
    }

    @MainActor
    @Test("TerminalCanvasView keeps sending unmodified Tab, Shift+Tab, Escape, and arrows to PTY")
    func terminalCanvasPreservesPTYSpecialKeys() throws {
        let canvas = TerminalCanvasView(frame: NSRect(x: 0, y: 0, width: 420, height: 240))
        var sent: [String] = []
        canvas.onSendBytes = { sent.append($0) }

        canvas.keyDown(with: try makeKeyEvent(characters: "\t", modifiers: [], keyCode: 48))
        canvas.keyDown(with: try makeKeyEvent(characters: "\t", modifiers: [.shift], keyCode: 48))
        canvas.keyDown(with: try makeKeyEvent(characters: "\u{1b}", modifiers: [], keyCode: 53))
        canvas.keyDown(with: try makeKeyEvent(characters: "\u{F700}", modifiers: [], keyCode: 126))
        canvas.keyDown(with: try makeKeyEvent(characters: "\u{F701}", modifiers: [], keyCode: 125))

        #expect(sent == ["\t", "\u{1b}[Z", "\u{1b}", "\u{1b}[A", "\u{1b}[B"])
    }

    @MainActor
    @Test("MainWindowController intercepts cyclePane in TerminalCanvasView without hiding terminal panel")
    func mainWindowInterceptsCyclePaneFromTerminal() throws {
        let state = AppState.shared
        let origShortcuts = state.settings.customShortcuts
        defer {
            state.updateSettings { $0.customShortcuts = origShortcuts }
        }
        state.updateSettings { $0.customShortcuts = [:] }

        let wc = MainWindowController()
        defer {
            wc.terminalPanel.terminateSession()
            wc.close()
        }

        wc.toggleRightTerminal()
        #expect(wc.window?.firstResponder === wc.terminalPanel.canvasView)
        #expect(wc.rightPanelContainer.isHidden == false)
        #expect(wc.terminalPanel.isHidden == false)

        let ctrlTab = try makeKeyEvent(characters: "\t", modifiers: [.control], keyCode: 48)
        let handled = wc.handleWindowKeyDownIntercept(ctrlTab)
        #expect(handled == true)
        #expect(wc.window?.firstResponder !== wc.terminalPanel.canvasView)
        #expect(wc.rightPanelContainer.isHidden == false)
        #expect(wc.terminalPanel.isHidden == false)
    }

    @MainActor
    @Test("WorkspacePopoverController restores prior firstResponder, returns focus to searchField after form close/submit, and handles panel cancel/arrows")
    func workspacePopoverFocusAndEscapeBehavior() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        let ws1 = SavedWorkspace(name: "Alpha", tabs: [], iconName: "folder.fill")
        let ws2 = SavedWorkspace(name: "Beta", tabs: [], iconName: "folder.fill")
        state.updateSettings {
            $0.workspaces = [ws1, ws2]
            $0.activeWorkspaceID = ws1.id
        }

        let win = makeHostWindow()
        defer { win.orderOut(nil) }
        let anchor = WorkspaceSwitcherButton(frame: NSRect(x: 90, y: 660, width: 120, height: 26))
        let priorField = NSTextField(frame: NSRect(x: 20, y: 20, width: 200, height: 24))
        win.contentView?.addSubview(anchor)
        win.contentView?.addSubview(priorField)
        win.makeFirstResponder(priorField)

        let popover = WorkspacePopoverController()
        popover.bypassAppActiveCheckForTesting = true
        defer { popover.closePopover(restoreFocus: false) }

        popover.present(from: anchor, stealFocus: true)
        #expect(popover.isShown == true)
        let panel = try #require(popover.panelForTesting)

        // Move focus away from searchField onto the panel itself and verify arrow keys still move selection
        #expect(popover.highlightedIndexForTesting == nil)
        panel.makeFirstResponder(panel)
        let downEvent = try makeKeyEvent(characters: "\u{F701}", modifiers: [], keyCode: 125)
        panel.keyDown(with: downEvent)
        #expect(popover.highlightedIndexForTesting == 0)
        panel.keyDown(with: downEvent)
        #expect(popover.highlightedIndexForTesting == 1)

        let upEvent = try makeKeyEvent(characters: "\u{F700}", modifiers: [], keyCode: 126)
        panel.keyDown(with: upEvent)
        #expect(popover.highlightedIndexForTesting == 0)

        // Opening inline form focuses nameField; canceling via panel.cancelOperation closes form and returns focus to searchField
        popover.openCreateFormForTesting()
        #expect(popover.isFormVisibleForTesting == true)
        panel.makeFirstResponder(panel)
        panel.cancelOperation(nil)
        #expect(popover.isFormVisibleForTesting == false)
        #expect(popover.isShown == true)
        let afterCancelResponder = panel.firstResponder
        let cancelFocusedSearch =
            (afterCancelResponder === popover.searchFieldForTesting)
            || ((afterCancelResponder as? NSTextView)?.delegate as? NSTextField === popover.searchFieldForTesting)
        #expect(cancelFocusedSearch == true)

        // Submitting inline form also returns focus to searchField
        var savedName: String?
        popover.onSaveNewWorkspace = { name, _ in savedName = name }
        popover.openCreateFormForTesting()
        popover.nameFieldForTesting.stringValue = "Gamma"
        popover.submitFormForTesting()
        #expect(savedName == "Gamma")
        #expect(popover.isFormVisibleForTesting == false)
        let afterSubmitResponder = panel.firstResponder
        let submitFocusedSearch =
            (afterSubmitResponder === popover.searchFieldForTesting)
            || ((afterSubmitResponder as? NSTextView)?.delegate as? NSTextField === popover.searchFieldForTesting)
        #expect(submitFocusedSearch == true)

        // Pressing Escape (cancelOperation) on panel outside searchField dismisses panel and restores prior host firstResponder
        panel.makeFirstResponder(panel)
        panel.cancelOperation(nil)
        #expect(popover.isShown == false)
        let restored = win.firstResponder
        let restoredPriorField =
            (restored === priorField)
            || ((restored as? NSTextView)?.delegate as? NSTextField === priorField)
        #expect(restoredPriorField == true)
    }

    @MainActor
    @Test("CommandPaletteView cancels via cancelOperation from result table and restores prior host firstResponder")
    func commandPaletteCancelFromTableRestoresFocus() {
        let win = makeHostWindow()
        defer { win.orderOut(nil) }
        let priorField = NSTextField(frame: NSRect(x: 20, y: 20, width: 200, height: 24))
        win.contentView?.addSubview(priorField)
        win.makeFirstResponder(priorField)

        let palette = CommandPaletteView()
        defer { palette.dismiss(restoreFocus: false) }

        palette.open(relativeTo: win, activeEntries: [])
        #expect(palette.isVisible == true)

        // Move focus to the result table, then cancel via Escape / cancelOperation(_:)
        palette.makeFirstResponder(palette.tableForTesting)
        palette.cancelOperation(nil)
        #expect(palette.isVisible == false)

        let restored = win.firstResponder
        let restoredPriorField =
            (restored === priorField)
            || ((restored as? NSTextView)?.delegate as? NSTextField === priorField)
        #expect(restoredPriorField == true)
    }

    @MainActor
    private final class RecordedWorkspaceAnnouncement {
        let message: String
        let priority: NSAccessibilityPriorityLevel

        init(message: String, priority: NSAccessibilityPriorityLevel) {
            self.message = message
            self.priority = priority
        }
    }

    @MainActor
    private final class MockWorkspacePoster: AccessibilityAnnouncementPosting {
        var posted: [RecordedWorkspaceAnnouncement] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append(RecordedWorkspaceAnnouncement(message: message, priority: priority))
        }
    }

    @MainActor
    private final class ManualWorkspaceScheduler: AccessibilityAnnouncementScheduling {
        private final class Entry: AccessibilityScheduledWork {
            let id = UUID()
            let fireAt: Date
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(fireAt: Date, action: @escaping @MainActor @Sendable () -> Void) {
                self.fireAt = fireAt
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        var now: Date = Date(timeIntervalSince1970: 1_700_000_000)
        private var entries: [Entry] = []

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let entry = Entry(fireAt: now.addingTimeInterval(max(0, delay)), action: action)
            entries.append(entry)
            return entry
        }

        func advance(by seconds: TimeInterval) {
            let target = now.addingTimeInterval(max(0, seconds))
            while true {
                let due =
                    entries
                    .filter { !$0.isCancelled && $0.fireAt <= target }
                    .sorted { $0.fireAt < $1.fireAt }
                guard let next = due.first else { break }
                entries.removeAll { $0.id == next.id }
                now = next.fireAt
                next.action()
            }
            now = target
            entries.removeAll { $0.isCancelled }
        }
    }

    @MainActor
    @Test("WorkspaceIconChoiceButton supports keyboard Space/Return selection and radioButton accessibility metadata")
    func workspaceIconChoiceKeyboardAndAccessibility() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        let win = makeHostWindow()
        defer { win.orderOut(nil) }
        let anchor = WorkspaceSwitcherButton(frame: NSRect(x: 90, y: 660, width: 120, height: 26))
        win.contentView?.addSubview(anchor)

        let popover = WorkspacePopoverController()
        popover.bypassAppActiveCheckForTesting = true
        defer { popover.closePopover(restoreFocus: false) }

        popover.present(from: anchor, stealFocus: true)
        popover.openCreateFormForTesting()
        popover.view.layoutSubtreeIfNeeded()

        let buttons = popover.iconChoiceButtonsForTesting
        #expect(buttons.count == SavedWorkspace.iconChoices.count)
        let second = try #require(buttons[safe: 1])
        let third = try #require(buttons[safe: 2])

        #expect(second.isAccessibilityElement() == true)
        #expect(second.accessibilityRole() == .radioButton)
        let secondLabel = try #require(second.accessibilityLabel())
        #expect(!secondLabel.isEmpty)
        #expect(secondLabel != second.symbolName)

        // Space selects the second icon button
        let spaceEvent = try makeKeyEvent(characters: " ", modifiers: [], keyCode: 49)
        second.keyDown(with: spaceEvent)
        #expect(second.isSelected == true)
        #expect(second.isAccessibilitySelected() == true)
        #expect((second.accessibilityValue() as? Int) == 1)
        #expect(third.isSelected == false)
        #expect((third.accessibilityValue() as? Int) == 0)

        // Return selects the third icon button
        let returnEvent = try makeKeyEvent(characters: "\r", modifiers: [], keyCode: 36)
        third.keyDown(with: returnEvent)
        #expect(third.isSelected == true)
        #expect(second.isSelected == false)
        #expect((third.accessibilityValue() as? Int) == 1)

        // VoiceOver press selects the second icon button again
        #expect(second.accessibilityPerformPress() == true)
        #expect(second.isSelected == true)
        #expect(third.isSelected == false)
    }

    @MainActor
    @Test("WorkspaceRowView exposes keyboard highlight actions, Cmd+E/Cmd+Delete shortcuts, custom actions, and KeyViewLoop")
    func workspaceRowKeyboardActionsShortcutsAndKeyViewLoop() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        let ws1 = SavedWorkspace(name: "Alpha", tabs: [], iconName: "folder.fill")
        let ws2 = SavedWorkspace(name: "Beta", tabs: [], iconName: "terminal.fill")
        state.updateSettings {
            $0.workspaces = [ws1, ws2]
            $0.activeWorkspaceID = ws1.id
        }

        let win = makeHostWindow()
        defer { win.orderOut(nil) }
        let anchor = WorkspaceSwitcherButton(frame: NSRect(x: 90, y: 660, width: 120, height: 26))
        win.contentView?.addSubview(anchor)

        let popover = WorkspacePopoverController()
        popover.bypassAppActiveCheckForTesting = true
        defer { popover.closePopover(restoreFocus: false) }

        var deletedIDs: [UUID] = []
        popover.onDeleteWorkspace = { id in
            deletedIDs.append(id)
            state.updateSettings { $0.workspaces.removeAll { $0.id == id } }
        }

        popover.present(from: anchor, stealFocus: true)
        let panel = try #require(popover.panelForTesting)
        popover.view.layoutSubtreeIfNeeded()

        let initialRows = popover.rowViewsForTesting
        #expect(initialRows.count == 2)
        let firstRow = try #require(initialRows.first)

        // Before keyboard highlight or hover, edit/delete buttons are hidden
        #expect(firstRow.editButtonForTesting.isHidden == true)
        #expect(firstRow.deleteButtonForTesting.isHidden == true)
        #expect(firstRow.isAccessibilityElement() == true)
        let firstRowLabel = try #require(firstRow.accessibilityLabel())
        #expect(firstRowLabel.contains("Alpha"))
        #expect(firstRow.accessibilityValue() != nil)
        let customActions = try #require(firstRow.accessibilityCustomActions())
        #expect(customActions.count >= 4)

        // Highlight first row via Down Arrow -> edit and delete buttons unhide and enter accessibilityChildren
        panel.makeFirstResponder(panel)
        let downEvent = try makeKeyEvent(characters: "\u{F701}", modifiers: [], keyCode: 125)
        panel.keyDown(with: downEvent)
        popover.view.layoutSubtreeIfNeeded()

        #expect(popover.highlightedIndexForTesting == 0)
        #expect(firstRow.editButtonForTesting.isHidden == false)
        #expect(firstRow.deleteButtonForTesting.isHidden == false)

        let visibleChildren = (firstRow.accessibilityChildren() as? [NSView]) ?? []
        let containsEditChild = visibleChildren.contains { $0 === firstRow.editButtonForTesting }
        let containsDeleteChild = visibleChildren.contains { $0 === firstRow.deleteButtonForTesting }
        #expect(containsEditChild == true)
        #expect(containsDeleteChild == true)

        // Key-view loop includes searchField, row, and visible row action buttons
        let loop = popover.rebuildKeyViewLoopForTesting()
        let loopHasSearch = loop.contains { $0 === popover.searchFieldForTesting }
        let loopHasRow = loop.contains { $0 === firstRow }
        let loopHasEdit = loop.contains { $0 === firstRow.editButtonForTesting }
        let loopHasDelete = loop.contains { $0 === firstRow.deleteButtonForTesting }
        #expect(loopHasSearch == true)
        #expect(loopHasRow == true)
        #expect(loopHasEdit == true)
        #expect(loopHasDelete == true)

        // Cmd+E opens edit form for highlighted workspace
        let cmdE = try makeKeyEvent(characters: "e", modifiers: [.command], keyCode: 14)
        #expect(panel.performKeyEquivalent(with: cmdE) == true)
        #expect(popover.isFormVisibleForTesting == true)
        #expect(popover.nameFieldForTesting.stringValue == "Alpha")

        // While form is visible, Cmd+Delete does not delete the highlighted workspace
        let cmdDelete = try makeKeyEvent(characters: "\u{7f}", modifiers: [.command], keyCode: 51)
        #expect(panel.performKeyEquivalent(with: cmdDelete) == false)
        #expect(deletedIDs.isEmpty == true)

        // Close form, then Cmd+Delete deletes highlighted workspace
        panel.cancelOperation(nil)
        #expect(popover.isFormVisibleForTesting == false)
        #expect(panel.performKeyEquivalent(with: cmdDelete) == true)
        #expect(deletedIDs == [ws1.id])
    }

    @MainActor
    @Test("WorkspacePopoverController posts VoiceOver announcements via AccessibilityAnnouncementService and suppresses silent/hover reloads")
    func workspacePopoverVoiceOverAnnouncements() throws {
        #expect(AccessibilityAnnouncementChannel.workspaceSwitcher.defaultDebounceInterval == 0.20)

        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        let ws1 = SavedWorkspace(name: "Alpha", tabs: [], iconName: "folder.fill")
        let ws2 = SavedWorkspace(name: "Beta", tabs: [], iconName: "terminal.fill")
        state.updateSettings {
            $0.workspaces = [ws1, ws2]
            $0.activeWorkspaceID = ws1.id
        }

        let poster = MockWorkspacePoster()
        let scheduler = ManualWorkspaceScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { scheduler.now },
            deduplicationWindow: 0,
            isLowPriorityEnabled: { true }
        )

        let win = makeHostWindow()
        defer { win.orderOut(nil) }
        let anchor = WorkspaceSwitcherButton(frame: NSRect(x: 90, y: 660, width: 120, height: 26))
        win.contentView?.addSubview(anchor)

        let popover = WorkspacePopoverController()
        popover.bypassAppActiveCheckForTesting = true
        popover.announcementService = service
        defer { popover.closePopover(restoreFocus: false) }

        // Hover preview and initial reloadData must remain silent
        popover.handleAnchorHoverChanged(isHovered: true, from: anchor, immediateForTesting: true)
        popover.applySearchQuery("Alpha")
        scheduler.advance(by: 0.5)
        #expect(poster.posted.isEmpty == true)

        // Pin the popover, then search announces match count and empty match after 0.20s debounce
        popover.pinAndFocusIfNeeded()
        popover.applySearchQuery("Alpha")
        scheduler.advance(by: 0.19)
        #expect(poster.posted.isEmpty == true)
        scheduler.advance(by: 0.02)
        #expect(poster.posted.count == 1)
        #expect(poster.posted.last?.priority == .medium)

        popover.applySearchQuery("NoSuchWorkspace")
        scheduler.advance(by: 0.25)
        #expect(poster.posted.count == 2)
        #expect(poster.posted.last?.message.contains("NoSuchWorkspace") == true)

        // Empty-name form submit announces immediately at .high priority
        popover.openCreateFormForTesting()
        popover.nameFieldForTesting.stringValue = "   "
        popover.submitFormForTesting()
        #expect(poster.posted.count == 3)
        #expect(poster.posted.last?.priority == .high)

        // Valid save announces confirmation
        popover.nameFieldForTesting.stringValue = "Gamma"
        popover.submitFormForTesting()
        scheduler.advance(by: 0.25)
        #expect(poster.posted.count == 4)
        #expect(poster.posted.last?.message.contains("Gamma") == true)

        // Restore announces completion
        popover.triggerRestoreForTesting()
        scheduler.advance(by: 0.25)
        #expect(poster.posted.count == 5)
        #expect(poster.posted.last?.message.contains("Alpha") == true)

        // Delete announces workspace deletion
        popover.onDeleteWorkspace = { id in
            state.updateSettings { $0.workspaces.removeAll { $0.id == id } }
        }
        popover.applySearchQuery("")
        scheduler.advance(by: 0.25)
        let countBeforeDelete = poster.posted.count
        let panel = try #require(popover.panelForTesting)
        panel.makeFirstResponder(panel)
        panel.keyDown(with: try makeKeyEvent(characters: "\u{F701}", modifiers: [], keyCode: 125))
        let cmdDelete = try makeKeyEvent(characters: "\u{7f}", modifiers: [.command], keyCode: 51)
        #expect(panel.performKeyEquivalent(with: cmdDelete) == true)
        scheduler.advance(by: 0.25)
        #expect(poster.posted.count == countBeforeDelete + 1)
        #expect(poster.posted.last?.message.contains("Alpha") == true)
    }
}
