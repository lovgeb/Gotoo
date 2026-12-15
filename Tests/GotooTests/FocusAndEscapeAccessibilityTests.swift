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
}
