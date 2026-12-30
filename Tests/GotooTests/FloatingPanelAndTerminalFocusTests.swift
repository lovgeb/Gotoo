import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("FloatingPanelAndTerminalFocusTests")
struct FloatingPanelAndTerminalFocusTests {

    @MainActor
    private func makeHostWindow(width: CGFloat = 960, height: CGFloat = 640) -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: width, height: height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.contentView = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        win.orderFront(nil)
        return win
    }

    @MainActor
    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String,
        modifiers: NSEvent.ModifierFlags = [],
        isARepeat: Bool = false
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: isARepeat,
                keyCode: keyCode
            ))
    }

    // MARK: - 1. AccessibleFloatingPanel focus capture, restoration, fallback, and non-activating resignKey

    @MainActor
    @Test("AccessibleFloatingPanel captures and restores prior firstResponder, falls back when hidden, and handles cancelOperation")
    func accessibleFloatingPanelFocusLifecycle() {
        let hostWindow = makeHostWindow()
        defer { hostWindow.orderOut(nil) }

        let priorField = NSTextField(frame: NSRect(x: 20, y: 20, width: 200, height: 24))
        let otherField = NSTextField(frame: NSRect(x: 20, y: 60, width: 200, height: 24))
        hostWindow.contentView?.addSubview(priorField)
        hostWindow.contentView?.addSubview(otherField)
        hostWindow.makeFirstResponder(priorField)

        let panel = AccessibleFloatingPanel(
            contentRect: NSRect(x: 200, y: 200, width: 320, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        defer { panel.orderOut(nil) }

        // 1. Capture host focus and move host firstResponder elsewhere to verify restore
        panel.captureHostFocus(from: hostWindow)
        #expect(panel.savedHostWindowForTesting === hostWindow)
        #expect(panel.savedFirstResponderForTesting === priorField)

        hostWindow.makeFirstResponder(otherField)
        panel.orderFront(nil)
        panel.cancelOperation(nil)
        #expect(panel.isVisible == false)
        let restoredIsPrior =
            (hostWindow.firstResponder === priorField)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === priorField)
        #expect(restoredIsPrior == true)

        // 2. Fallback invoked when prior responder is hidden
        hostWindow.makeFirstResponder(priorField)
        panel.captureHostFocus(from: hostWindow)
        priorField.isHidden = true
        var fallbackCalled = false
        panel.onFallbackFocusRestore = { win in
            fallbackCalled = true
            return win.makeFirstResponder(otherField)
        }
        panel.orderFront(nil)
        panel.dismissRestoringFocus()
        #expect(fallbackCalled == true)
        let restoredIsOther =
            (hostWindow.firstResponder === otherField)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === otherField)
        #expect(restoredIsOther == true)
    }

    // MARK: - 2. WorkspacePopoverController form focus, 3-stage Escape, arrow keys, and resignKey

    @MainActor
    @Test("WorkspacePopoverController restores searchField focus after closeForm/submitForm and handles 3-stage Escape and panel-level arrows")
    func workspacePopoverFocusAndEscapeFlow() throws {
        let hostWindow = makeHostWindow()
        defer { hostWindow.orderOut(nil) }

        let priorControl = NSTextField(frame: NSRect(x: 20, y: 580, width: 180, height: 24))
        let anchorBtn = WorkspaceSwitcherButton(frame: NSRect(x: 220, y: 580, width: 120, height: 26))
        hostWindow.contentView?.addSubview(priorControl)
        hostWindow.contentView?.addSubview(anchorBtn)
        hostWindow.makeFirstResponder(priorControl)

        let popover = WorkspacePopoverController()
        popover.bypassAppActiveCheckForTesting = true
        defer { popover.closePopover(restoreFocus: false) }

        popover.present(from: anchorBtn, stealFocus: true)
        #expect(popover.isShown == true)
        let panel = try #require(popover.panelForTesting as? AccessibleFloatingPanel)

        // Open form -> closeForm restores focus to searchField
        popover.openCreateFormForTesting()
        #expect(popover.isFormVisibleForTesting == true)
        panel.cancelOperation(nil)  // Stage 1: Escape closes open form first
        #expect(popover.isFormVisibleForTesting == false)
        #expect(popover.isShown == true)
        let focusedSearchAfterClose =
            (panel.firstResponder === popover.searchFieldForTesting)
            || ((panel.firstResponder as? NSTextView)?.delegate as? NSView === popover.searchFieldForTesting)
        #expect(focusedSearchAfterClose == true)

        // Open form -> submitForm restores focus to searchField
        var savedName: String?
        popover.onSaveNewWorkspace = { name, _ in savedName = name }
        popover.openCreateFormForTesting()
        popover.nameFieldForTesting.stringValue = "FocusTestWS"
        popover.submitFormForTesting()
        #expect(savedName == "FocusTestWS")
        #expect(popover.isFormVisibleForTesting == false)
        let focusedSearchAfterSubmit =
            (panel.firstResponder === popover.searchFieldForTesting)
            || ((panel.firstResponder as? NSTextView)?.delegate as? NSView === popover.searchFieldForTesting)
        #expect(focusedSearchAfterSubmit == true)

        // Stage 2: Escape clears non-empty search text second
        popover.searchFieldForTesting.stringValue = "abc"
        popover.applySearchQuery("abc")
        panel.makeFirstResponder(panel.contentView)  // Move focus off searchField to verify panel-level Escape
        panel.cancelOperation(nil)
        #expect(popover.isShown == true)
        #expect(popover.searchFieldForTesting.stringValue.isEmpty)

        // Stage 3: Escape closes popover third and restores host focus
        panel.cancelOperation(nil)
        #expect(popover.isShown == false)
        let hostRestored =
            (hostWindow.firstResponder === priorControl)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === priorControl)
        #expect(hostRestored == true)

        // Dismissing via windowDidResignKey does not restore focus or reactivate host window
        let secondaryControl = NSTextField(frame: NSRect(x: 20, y: 520, width: 180, height: 24))
        hostWindow.contentView?.addSubview(secondaryControl)
        hostWindow.makeFirstResponder(priorControl)
        popover.present(from: anchorBtn, stealFocus: true)
        hostWindow.makeFirstResponder(secondaryControl)
        popover.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        #expect(popover.isShown == false)
        #expect(panel.savedHostWindowForTesting == nil)
        let keptSecondary =
            (hostWindow.firstResponder === secondaryControl)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === secondaryControl)
        #expect(keptSecondary == true)
    }

    // MARK: - 3. CommandPaletteView Escape from table, focus restoration, and skip when command moves focus

    @MainActor
    @Test("CommandPaletteView dismisses on cancelOperation from table, restores prior focus, and skips restore when command moves focus")
    func commandPaletteFocusAndEscape() {
        let hostWindow = makeHostWindow()
        defer { hostWindow.orderOut(nil) }

        let priorControl = NSTextField(frame: NSRect(x: 20, y: 20, width: 200, height: 24))
        let newTargetControl = NSTextField(frame: NSRect(x: 20, y: 60, width: 200, height: 24))
        hostWindow.contentView?.addSubview(priorControl)
        hostWindow.contentView?.addSubview(newTargetControl)
        hostWindow.makeFirstResponder(priorControl)

        let palette = CommandPaletteView()
        defer { palette.dismiss(restoreFocus: false) }

        // 1. Escape while table has focus closes palette and restores prior host control
        palette.open(relativeTo: hostWindow, activeEntries: [])
        #expect(palette.isVisible == true)
        palette.makeFirstResponder(palette.tableForTesting)
        palette.cancelOperation(nil)
        #expect(palette.isVisible == false)
        let restoredPrior =
            (hostWindow.firstResponder === priorControl)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === priorControl)
        #expect(restoredPrior == true)

        // 2. Executing a command that moves focus skips restoring the old responder
        palette.open(relativeTo: hostWindow, activeEntries: [])
        palette.onCommand = { _ in
            hostWindow.makeFirstResponder(newTargetControl)
        }
        palette.executeSelectedForTesting()
        #expect(palette.isVisible == false)
        let keptNewTarget =
            (hostWindow.firstResponder === newTargetControl)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === newTargetControl)
        #expect(keptNewTarget == true)

        // 3. windowDidResignKey dismisses without touching host focus
        hostWindow.makeFirstResponder(priorControl)
        palette.open(relativeTo: hostWindow, activeEntries: [])
        hostWindow.makeFirstResponder(newTargetControl)
        palette.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: palette))
        #expect(palette.isVisible == false)
        #expect(palette.savedHostWindowForTesting == nil)
        let keptAfterResign =
            (hostWindow.firstResponder === newTargetControl)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === newTargetControl)
        #expect(keptAfterResign == true)
    }

    // MARK: - 4. Terminal cyclePane focus exit & dynamic hint / accessibilityHelp

    @MainActor
    @Test("MainWindowController intercepts effective cyclePane inside TerminalCanvasView without hiding terminal and preserves PTY keys")
    func terminalCyclePaneFocusExitAndHint() throws {
        let originalBinding = AppState.shared.settings.customShortcuts[ShortcutActionID.cyclePane.rawValue]
        defer {
            AppState.shared.setShortcut(originalBinding, for: .cyclePane)
        }
        AppState.shared.setShortcut(nil, for: .cyclePane)

        let controller = MainWindowController()
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        // Open right terminal and focus TerminalCanvasView
        controller.toggleRightTerminal()
        if !controller.isRightTerminalVisibleForTesting {
            controller.toggleRightTerminal()
        }
        #expect(controller.isRightTerminalVisibleForTesting == true)
        controller.terminalPanel.focusTerminal()
        #expect(controller.window?.firstResponder === controller.terminalPanel.canvasView)

        // Default accessibilityHelp reflects Ctrl+Tab (⌃⇥)
        controller.terminalPanel.refreshShortcutTooltips()
        #expect((controller.terminalPanel.canvasView.accessibilityHelp() ?? "").contains("⌃⇥"))

        // Unmodified Tab, Shift+Tab, Escape, Arrow, Ctrl+C are NOT intercepted by cyclePane
        let plainTab = try makeKeyEvent(keyCode: 48, characters: "\t", modifiers: [])
        let shiftTab = try makeKeyEvent(keyCode: 48, characters: "\t", modifiers: [.shift])
        let escapeKey = try makeKeyEvent(keyCode: 53, characters: "\u{1b}", modifiers: [])
        let upArrow = try makeKeyEvent(keyCode: 126, characters: "\u{F700}", modifiers: [])
        let ctrlC = try makeKeyEvent(keyCode: 8, characters: "c", modifiers: [.control])
        #expect(controller.handleWindowKeyDownIntercept(plainTab) == false)
        #expect(controller.handleWindowKeyDownIntercept(shiftTab) == false)
        #expect(controller.handleWindowKeyDownIntercept(escapeKey) == false)
        #expect(controller.handleWindowKeyDownIntercept(upArrow) == false)
        #expect(controller.handleWindowKeyDownIntercept(ctrlC) == false)

        // Default cyclePane (Ctrl+Tab) exits terminal focus to active file pane while keeping terminal open
        let ctrlTab = try makeKeyEvent(keyCode: 48, characters: "\t", modifiers: [.control])
        #expect(controller.handleWindowKeyDownIntercept(ctrlTab) == true)
        #expect(controller.isRightTerminalVisibleForTesting == true)
        #expect(controller.window?.firstResponder !== controller.terminalPanel.canvasView)

        // Customizing cyclePane updates VoiceOver accessibilityHelp and intercepts new binding
        let customBinding = KeyBinding(key: "j", modifiers: [.command, .option])
        AppState.shared.setShortcut(customBinding, for: .cyclePane)
        #expect((controller.terminalPanel.canvasView.accessibilityHelp() ?? "").contains(customBinding.displayString))

        controller.terminalPanel.focusTerminal()
        #expect(controller.window?.firstResponder === controller.terminalPanel.canvasView)
        let customEvent = try makeKeyEvent(keyCode: 38, characters: "j", modifiers: [.command, .option])
        #expect(controller.handleWindowKeyDownIntercept(customEvent) == true)
        #expect(controller.isRightTerminalVisibleForTesting == true)
        #expect(controller.window?.firstResponder !== controller.terminalPanel.canvasView)
    }

    // MARK: - 5. FontPickerPopoverController & CompactSearchPopoverController focus capture and restoration

    @MainActor
    @Test("FontPickerPopoverController captures host focus, restores on Escape/cancel/Return/Cmd-Delete, and clears on resignKey")
    func fontPickerPopoverFocusLifecycle() throws {
        let hostWindow = makeHostWindow()
        defer { hostWindow.orderOut(nil) }

        let priorControl = NSTextField(frame: NSRect(x: 20, y: 560, width: 180, height: 24))
        let secondaryControl = NSTextField(frame: NSRect(x: 20, y: 520, width: 180, height: 24))
        let anchorBtn = GotooFontPickerButton(mode: .ui, frame: NSRect(x: 220, y: 560, width: 180, height: 26))
        hostWindow.contentView?.addSubview(priorControl)
        hostWindow.contentView?.addSubview(secondaryControl)
        hostWindow.contentView?.addSubview(anchorBtn)

        let popover = FontPickerPopoverController(mode: .ui, selectedFamily: "")
        defer { popover.closePopover() }

        // 1. Escape / cancelOperation restores prior host responder
        hostWindow.makeFirstResponder(priorControl)
        popover.present(from: anchorBtn)
        #expect(popover.isShown == true)
        let panel = try #require(popover.panelForTesting as? AccessibleFloatingPanel)
        #expect(panel.savedHostWindowForTesting === hostWindow)
        #expect(panel.savedFirstResponderForTesting === priorControl)

        hostWindow.makeFirstResponder(secondaryControl)
        panel.cancelOperation(nil)
        #expect(popover.isShown == false)
        let restoredAfterCancel =
            (hostWindow.firstResponder === priorControl)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === priorControl)
        #expect(restoredAfterCancel == true)

        // 2. Return (confirming selection) restores prior host responder
        hostWindow.makeFirstResponder(priorControl)
        popover.present(from: anchorBtn)
        hostWindow.makeFirstResponder(secondaryControl)
        let returnEvent = try makeKeyEvent(keyCode: 36, characters: "\r")
        panel.sendEvent(returnEvent)
        #expect(popover.isShown == false)
        let restoredAfterReturn =
            (hostWindow.firstResponder === priorControl)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === priorControl)
        #expect(restoredAfterReturn == true)

        // 3. Command-Delete (reset to system default) restores prior host responder
        hostWindow.makeFirstResponder(priorControl)
        popover.present(from: anchorBtn)
        hostWindow.makeFirstResponder(secondaryControl)
        let cmdDeleteEvent = try makeKeyEvent(keyCode: 51, characters: "\u{7f}", modifiers: [.command])
        panel.sendEvent(cmdDeleteEvent)
        #expect(popover.isShown == false)
        let restoredAfterCmdDelete =
            (hostWindow.firstResponder === priorControl)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === priorControl)
        #expect(restoredAfterCmdDelete == true)

        // 4. Escape keyDown restores prior host responder
        hostWindow.makeFirstResponder(priorControl)
        popover.present(from: anchorBtn)
        hostWindow.makeFirstResponder(secondaryControl)
        let escEvent = try makeKeyEvent(keyCode: 53, characters: "\u{1b}")
        panel.sendEvent(escEvent)
        #expect(popover.isShown == false)
        let restoredAfterEsc =
            (hostWindow.firstResponder === priorControl)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === priorControl)
        #expect(restoredAfterEsc == true)

        // 5. Passive dismissal via windowDidResignKey clears saved host focus without restoring prior responder
        hostWindow.makeFirstResponder(priorControl)
        popover.present(from: anchorBtn)
        hostWindow.makeFirstResponder(secondaryControl)
        popover.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        #expect(popover.isShown == false)
        #expect(panel.savedHostWindowForTesting == nil)
        let keptSecondary =
            (hostWindow.firstResponder === secondaryControl)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === secondaryControl)
        #expect(keptSecondary == true)
    }

    @MainActor
    @Test("CompactSearchPopoverController captures host focus, restores on cancelOperation, and clears on resignKey")
    func compactSearchPopoverFocusLifecycle() throws {
        let hostWindow = makeHostWindow()
        defer { hostWindow.orderOut(nil) }

        let priorControl = NSTextField(frame: NSRect(x: 20, y: 560, width: 180, height: 24))
        let secondaryControl = NSTextField(frame: NSRect(x: 20, y: 520, width: 180, height: 24))
        let anchorView = NSView(frame: NSRect(x: 16, y: 590, width: 160, height: 26))
        hostWindow.contentView?.addSubview(priorControl)
        hostWindow.contentView?.addSubview(secondaryControl)
        hostWindow.contentView?.addSubview(anchorView)

        let popover = CompactSearchPopoverController()
        defer { popover.closePopover(reason: .hostWindowEvent) }

        // 1. Interactive cancelOperation restores prior host responder
        hostWindow.makeFirstResponder(priorControl)
        popover.present(
            from: anchorView,
            placement: .beside(sidebarFrameInWindow: NSRect(x: 0, y: 0, width: 220, height: 640)),
            query: "",
            scope: .currentFolder,
            matchContent: false,
            isRemotePane: false
        )
        #expect(popover.isShown == true)
        let panel = try #require(popover.panelForTesting as? AccessibleFloatingPanel)
        #expect(panel.savedHostWindowForTesting === hostWindow)
        #expect(panel.savedFirstResponderForTesting === priorControl)

        hostWindow.makeFirstResponder(secondaryControl)
        panel.cancelOperation(nil)
        #expect(popover.isShown == false)
        let restoredAfterCancel =
            (hostWindow.firstResponder === priorControl)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === priorControl)
        #expect(restoredAfterCancel == true)

        // 2. Passive windowDidResignKey clears saved host focus without stealing activation
        hostWindow.makeFirstResponder(priorControl)
        popover.present(
            from: anchorView,
            placement: .beside(sidebarFrameInWindow: NSRect(x: 0, y: 0, width: 220, height: 640)),
            query: "",
            scope: .currentFolder,
            matchContent: false,
            isRemotePane: false
        )
        hostWindow.makeFirstResponder(secondaryControl)
        popover.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: panel))
        #expect(popover.isShown == false)
        #expect(panel.savedHostWindowForTesting == nil)
        let keptSecondary =
            (hostWindow.firstResponder === secondaryControl)
            || ((hostWindow.firstResponder as? NSTextView)?.delegate as? NSView === secondaryControl)
        #expect(keptSecondary == true)
    }

    @MainActor
    @Test("CompactSearchPopoverController wires deterministic key-view loop across local and remote modes")
    func compactSearchPopoverKeyViewLoopTraversal() throws {
        let hostWindow = makeHostWindow()
        defer { hostWindow.orderOut(nil) }

        let anchorView = NSView(frame: NSRect(x: 16, y: 20, width: 44, height: 26))
        hostWindow.contentView?.addSubview(anchorView)

        let popover = CompactSearchPopoverController()
        defer { popover.closePopover(reason: .hostWindowEvent) }

        popover.present(
            from: anchorView,
            placement: .beside(sidebarFrameInWindow: NSRect(x: 0, y: 0, width: 62, height: 640)),
            query: "",
            scope: .currentFolder,
            matchContent: false,
            searchBackend: .local
        )

        let panel = try #require(popover.panelForTesting)
        #expect(panel.autorecalculatesKeyViewLoop == false)
        #expect(panel.initialFirstResponder === popover.searchFieldForTesting)
        #expect(panel.contentViewController === popover)

        func traverseKeyViewLoop(startingAt start: NSView, count: Int) -> [NSView] {
            var visited: [NSView] = [start]
            var current: NSView? = start
            for _ in 0..<(count - 1) {
                guard let next = current?.nextKeyView else { break }
                visited.append(next)
                current = next
            }
            return visited
        }

        // Local mode: searchField -> clearBtn -> folderScopeBtn -> spotlightScopeBtn -> contentToggleBtn -> quickChipButtons
        var expectedLocal: [NSView] = [
            popover.searchFieldForTesting,
            popover.clearButtonForTesting,
            popover.folderScopeButtonForTesting,
            popover.spotlightScopeButtonForTesting,
            popover.contentToggleButtonForTesting,
        ]
        expectedLocal.append(contentsOf: popover.quickChipButtonsForTesting)
        let actualLocal = traverseKeyViewLoop(startingAt: popover.searchFieldForTesting, count: expectedLocal.count)
        #expect(actualLocal.count == expectedLocal.count)
        for (actual, expected) in zip(actualLocal, expectedLocal) {
            #expect(actual === expected)
        }
        #expect(actualLocal.last?.nextKeyView === popover.searchFieldForTesting)

        // Remote mode: disabled remoteScopeBtn and hidden local scope buttons are skipped, while enabled contentToggleBtn stays in the loop
        popover.updateState(query: "", scope: .remote, matchContent: false, searchBackend: .remote)
        #expect(popover.remoteScopeButtonForTesting.isHidden == false)
        #expect(popover.remoteScopeButtonForTesting.isEnabled == false)
        #expect(popover.folderScopeButtonForTesting.isHidden == true)
        #expect(popover.spotlightScopeButtonForTesting.isHidden == true)
        #expect(popover.contentToggleButtonForTesting.isHidden == false)

        var expectedRemote: [NSView] = [
            popover.searchFieldForTesting,
            popover.clearButtonForTesting,
            popover.contentToggleButtonForTesting,
        ]
        expectedRemote.append(contentsOf: popover.quickChipButtonsForTesting)
        let actualRemote = traverseKeyViewLoop(startingAt: popover.searchFieldForTesting, count: expectedRemote.count)
        #expect(actualRemote.count == expectedRemote.count)
        for (actual, expected) in zip(actualRemote, expectedRemote) {
            #expect(actual === expected)
        }
        #expect(popover.clearButtonForTesting.nextKeyView === popover.contentToggleButtonForTesting)
        #expect(popover.contentToggleButtonForTesting.nextKeyView === popover.quickChipButtonsForTesting.first)
        #expect(actualRemote.last?.nextKeyView === popover.searchFieldForTesting)

        // Cloud mode: disabled remoteScopeBtn and hidden contentToggleBtn are skipped, linking clearBtn directly to quickChipButtons
        popover.updateState(query: "", scope: .remote, matchContent: false, searchBackend: .cloud)
        #expect(popover.remoteScopeButtonForTesting.isHidden == false)
        #expect(popover.remoteScopeButtonForTesting.isEnabled == false)
        #expect(popover.contentToggleButtonForTesting.isHidden == true)

        var expectedCloud: [NSView] = [
            popover.searchFieldForTesting,
            popover.clearButtonForTesting,
        ]
        expectedCloud.append(contentsOf: popover.quickChipButtonsForTesting)
        let actualCloud = traverseKeyViewLoop(startingAt: popover.searchFieldForTesting, count: expectedCloud.count)
        #expect(actualCloud.count == expectedCloud.count)
        for (actual, expected) in zip(actualCloud, expectedCloud) {
            #expect(actual === expected)
        }
        #expect(popover.clearButtonForTesting.nextKeyView === popover.quickChipButtonsForTesting.first)
        #expect(actualCloud.last?.nextKeyView === popover.searchFieldForTesting)

        // Switching back to local mode restores all scope buttons in the loop
        popover.updateState(query: "", scope: .currentFolder, matchContent: false, searchBackend: .local)
        let restoredLocal = traverseKeyViewLoop(startingAt: popover.searchFieldForTesting, count: expectedLocal.count)
        #expect(restoredLocal.count == expectedLocal.count)
        for (actual, expected) in zip(restoredLocal, expectedLocal) {
            #expect(actual === expected)
        }
    }

    @MainActor
    @Test("CompactSearchPopoverController preserves 1.0x baseline and scales without clipping at 200% text scale")
    func compactSearchPopoverTextScaleAndWrappingLayout() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let hostWindow = makeHostWindow()
        defer { hostWindow.orderOut(nil) }

        let anchorView = NSView(frame: NSRect(x: 16, y: 20, width: 44, height: 26))
        hostWindow.contentView?.addSubview(anchorView)

        DesignTokens.configureTextScale(1.0)
        let popover = CompactSearchPopoverController()
        defer { popover.closePopover(reason: .hostWindowEvent) }

        popover.present(
            from: anchorView,
            placement: .beside(sidebarFrameInWindow: NSRect(x: 0, y: 0, width: 62, height: 640)),
            query: "",
            scope: .currentFolder,
            matchContent: false,
            searchBackend: .local
        )
        let panel = try #require(popover.panelForTesting)
        #expect((panel.contentViewController as? any TextScaleResponsive) != nil)

        // 1. Exact 1.0x baseline sizes
        #expect(popover.panelFrame.width == 288)
        #expect(popover.panelFrame.height == 127)
        #expect(popover.searchInputContainerForTesting.frame.height == 26)
        #expect(popover.folderScopeButtonForTesting.frame.height == 24)
        #expect(popover.spotlightScopeButtonForTesting.frame.height == 24)
        #expect(popover.contentToggleButtonForTesting.frame.height == 24)
        for chip in popover.quickChipButtonsForTesting {
            #expect(chip.frame.height == 22)
        }
        #expect(Set(popover.quickChipButtonsForTesting.map { round($0.frame.minY) }).count == 1)

        // 2. Live 200% text scale resize via TextScaleResponsive.applyTextScale()
        DesignTokens.configureTextScale(2.0)
        popover.applyTextScale()

        let boundsAt200 = popover.view.bounds
        #expect(popover.panelFrame.width > 288)
        #expect(popover.panelFrame.height > 127)
        #expect(popover.searchInputContainerForTesting.frame.height >= 52)
        #expect(popover.searchInputContainerForTesting.frame.height >= ceil(popover.searchFieldForTesting.intrinsicContentSize.height))
        #expect(popover.hintLabelForTesting.frame.height >= ceil(popover.hintLabelForTesting.intrinsicContentSize.height))

        let visibleScopeButtons = [
            popover.folderScopeButtonForTesting,
            popover.spotlightScopeButtonForTesting,
            popover.contentToggleButtonForTesting,
        ]
        for btn in visibleScopeButtons {
            #expect(btn.frame.height >= 48)
            #expect(btn.frame.height >= ceil(btn.intrinsicContentSize.height))
            #expect(btn.frame.width >= ceil(btn.intrinsicContentSize.width))
            #expect(boundsAt200.contains(btn.frame))
        }
        for i in 0..<visibleScopeButtons.count {
            for j in (i + 1)..<visibleScopeButtons.count {
                #expect(!visibleScopeButtons[i].frame.intersects(visibleScopeButtons[j].frame))
            }
        }

        for chip in popover.quickChipButtonsForTesting {
            #expect(chip.frame.height >= 44)
            #expect(chip.frame.height >= ceil(chip.intrinsicContentSize.height))
            #expect(chip.frame.width >= ceil(chip.intrinsicContentSize.width))
            #expect(boundsAt200.contains(chip.frame))
        }
        for i in 0..<popover.quickChipButtonsForTesting.count {
            for j in (i + 1)..<popover.quickChipButtonsForTesting.count {
                #expect(!popover.quickChipButtonsForTesting[i].frame.intersects(popover.quickChipButtonsForTesting[j].frame))
            }
        }
        #expect(boundsAt200.contains(popover.searchInputContainerForTesting.frame))
        #expect(boundsAt200.contains(popover.hintLabelForTesting.frame))

        // 3. Narrow screen width clamping wraps quickChipButtons onto multiple rows without overflow
        popover.maxPanelWidthOverrideForTesting = 300
        popover.applyTextScale()

        let narrowBounds = popover.view.bounds
        #expect(popover.panelFrame.width <= 300)
        #expect(Set(popover.quickChipButtonsForTesting.map { round($0.frame.minY) }).count >= 2)
        for chip in popover.quickChipButtonsForTesting {
            #expect(narrowBounds.contains(chip.frame))
        }
        for i in 0..<popover.quickChipButtonsForTesting.count {
            for j in (i + 1)..<popover.quickChipButtonsForTesting.count {
                #expect(!popover.quickChipButtonsForTesting[i].frame.intersects(popover.quickChipButtonsForTesting[j].frame))
            }
        }

        // 4. Restoring 1.0x restores exact baseline geometry
        popover.maxPanelWidthOverrideForTesting = nil
        DesignTokens.configureTextScale(1.0)
        popover.applyTextScale()
        #expect(popover.panelFrame.width == 288)
        #expect(popover.panelFrame.height == 127)
        #expect(popover.searchInputContainerForTesting.frame.height == 26)
        #expect(popover.folderScopeButtonForTesting.frame.height == 24)
        for chip in popover.quickChipButtonsForTesting {
            #expect(chip.frame.height == 22)
        }
    }

    // MARK: - 7. FloatingSurfaceView & CommandPaletteView Liquid Glass re-attachment

    @MainActor
    @Test("FloatingSurfaceView keeps innerContentView attached across repeated glass and fallback transitions")
    func floatingSurfaceViewRetainsContentAcrossTransitions() {
        let initialFrame = NSRect(x: 0, y: 0, width: 520, height: 434)
        let surface = FloatingSurfaceView(frame: initialFrame)
        let child = NSView(frame: NSRect(x: 16, y: 16, width: 200, height: 32))
        surface.innerContentView.addSubview(child)

        let window = NSWindow(
            contentRect: initialFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }
        window.contentView = surface
        surface.frame = initialFrame

        let theme = AppState.shared.resolvedTheme
        let glassExpected: Bool = {
            guard #available(macOS 26.0, *) else { return false }
            return !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                && !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                && !theme.isIncreasedContrast
                && ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] == nil
        }()

        // Repeated glass applications (simulating init + reopen / theme refresh)
        surface.applyAppearance(theme: theme, useLiquidGlass: true)
        #expect(surface.isUsingLiquidGlass == glassExpected)
        #expect(surface.innerContentView.isDescendant(of: surface))
        #expect(child.window === window)
        #expect(surface.innerContentView.bounds.size == initialFrame.size)

        surface.applyAppearance(theme: theme, useLiquidGlass: true)
        #expect(surface.isUsingLiquidGlass == glassExpected)
        #expect(surface.innerContentView.isDescendant(of: surface))
        #expect(child.window === window)
        #expect(surface.innerContentView.bounds.size == initialFrame.size)

        // Transition to fallback surface and verify autoresizing after resize
        surface.applyAppearance(theme: theme, useLiquidGlass: false)
        #expect(surface.isUsingLiquidGlass == false)
        #expect(surface.innerContentView.isDescendant(of: surface))
        #expect(child.window === window)
        #expect(surface.innerContentView.translatesAutoresizingMaskIntoConstraints == true)

        let resizedSize = NSSize(width: 600, height: 500)
        surface.frame = NSRect(origin: .zero, size: resizedSize)
        surface.layoutSubtreeIfNeeded()
        #expect(surface.innerContentView.bounds.size == resizedSize)

        // Transition back to glass surface
        surface.applyAppearance(theme: theme, useLiquidGlass: true)
        #expect(surface.isUsingLiquidGlass == glassExpected)
        #expect(surface.innerContentView.isDescendant(of: surface))
        #expect(child.window === window)
        #expect(surface.innerContentView.bounds.size == resizedSize)
    }

    @MainActor
    @Test("CommandPaletteView keeps AI organize controls mounted and focusable across repeated open calls")
    func commandPaletteAIOrganizeStaysMountedAcrossReopens() {
        let originalGlass = AppState.shared.settings.ai.enableLiquidGlass
        defer {
            AppState.shared.updateSettings { $0.ai.enableLiquidGlass = originalGlass }
        }
        AppState.shared.updateSettings { $0.ai.enableLiquidGlass = true }

        let hostWindow = makeHostWindow()
        defer { hostWindow.orderOut(nil) }

        let palette = CommandPaletteView()
        defer { palette.dismiss(restoreFocus: false) }

        for _ in 0..<2 {
            palette.open(
                relativeTo: hostWindow,
                activeEntries: [],
                initialQuery: "> ",
                activeDirectory: FileManager.default.temporaryDirectory
            )
            #expect(palette.isVisible == true)
            #expect(palette.isAIStatusBannerVisibleForTesting == true)
            #expect(palette.searchFieldForTesting.window === palette)
            #expect(palette.tableForTesting.window === palette)
            #expect(palette.aiStatusConfigureButtonForTesting.window === palette)
            if let root = palette.contentView {
                #expect(palette.searchFieldForTesting.isDescendant(of: root))
                #expect(palette.tableForTesting.isDescendant(of: root))
            } else {
                Issue.record("Expected CommandPaletteView.contentView to be non-nil")
            }
            #expect(palette.makeFirstResponder(palette.searchFieldForTesting) == true)
            palette.dismiss(restoreFocus: false)
        }
    }
}
