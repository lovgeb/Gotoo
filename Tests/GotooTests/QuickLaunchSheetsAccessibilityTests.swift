import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("Quick Launch Sheets VoiceOver, Focus, and Scaling", .serialized)
struct QuickLaunchSheetsAccessibilityTests {

    @MainActor
    private final class RecordedAnnouncement {
        let message: String
        let priority: NSAccessibilityPriorityLevel
        let element: Any?

        init(message: String, priority: NSAccessibilityPriorityLevel, element: Any?) {
            self.message = message
            self.priority = priority
            self.element = element
        }
    }

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [RecordedAnnouncement] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append(RecordedAnnouncement(message: message, priority: priority, element: element))
        }
    }

    @MainActor
    private final class VirtualClock {
        var now: Date

        init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.now = start
        }
    }

    @MainActor
    private final class ManualTestScheduler: AccessibilityAnnouncementScheduling {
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

        private let clock: VirtualClock
        private var entries: [Entry] = []

        init(clock: VirtualClock) {
            self.clock = clock
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let entry = Entry(fireAt: clock.now.addingTimeInterval(max(0, delay)), action: action)
            entries.append(entry)
            return entry
        }

        func advance(by seconds: TimeInterval) {
            let target = clock.now.addingTimeInterval(max(0, seconds))
            while true {
                let due =
                    entries
                    .filter { !$0.isCancelled && $0.fireAt <= target }
                    .sorted { $0.fireAt < $1.fireAt }
                guard let next = due.first else { break }
                entries.removeAll { $0.id == next.id }
                clock.now = next.fireAt
                next.action()
            }
            clock.now = target
            entries.removeAll { $0.isCancelled }
        }
    }

    @MainActor
    private func makeAnnouncementHarness() -> (
        service: AccessibilityAnnouncementService,
        poster: MockAnnouncementPoster,
        scheduler: ManualTestScheduler
    ) {
        let poster = MockAnnouncementPoster()
        let clock = VirtualClock()
        let scheduler = ManualTestScheduler(clock: clock)
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { clock.now },
            isLowPriorityEnabled: { true }
        )
        return (service, poster, scheduler)
    }

    @MainActor
    private func allDescendants(of root: NSView) -> [NSView] {
        var result: [NSView] = [root]
        for subview in root.subviews {
            result.append(contentsOf: allDescendants(of: subview))
        }
        return result
    }

    @MainActor
    private func walkKeyViewLoop(in window: NSWindow, limit: Int = 256) -> (visited: [NSView], closed: Bool) {
        guard let start = window.initialFirstResponder as? NSView else {
            return ([], false)
        }
        var visited: [NSView] = []
        var seen: Set<ObjectIdentifier> = []
        var current: NSView? = start
        var steps = 0
        while let view = current, steps < limit {
            let id = ObjectIdentifier(view)
            if seen.contains(id) {
                return (visited, id == ObjectIdentifier(start))
            }
            seen.insert(id)
            visited.append(view)
            current = view.nextKeyView
            steps += 1
        }
        return (visited, false)
    }

    @MainActor
    private func assertVisibleLabelsDoNotClipVertically(in root: NSView, context: String) {
        let fields = allDescendants(of: root).compactMap { $0 as? NSTextField }
        for field in fields {
            guard !field.isHiddenOrHasHiddenAncestor else { continue }
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, let font = field.font else { continue }
            let minSingleLineHeight = ceil(font.ascender - font.descender)
            #expect(
                field.frame.height + 0.5 >= minSingleLineHeight,
                "\(context): label '\(text)' height \(field.frame.height) < font line height \(minSingleLineHeight)"
            )
        }
    }

    private func makeSampleItem(
        id: UUID = UUID(),
        name: String = "Git Status",
        kind: QuickLaunchKind = .shellCommand,
        shortcut: KeyBinding? = nil
    ) -> QuickLaunchItem {
        QuickLaunchItem(
            id: id,
            name: name,
            kind: kind,
            target: "git status -sb",
            arguments: "",
            symbolName: "terminal.fill",
            isEnabled: true,
            executionMode: .captureOutput,
            shortcut: shortcut,
            refreshPanesOnExit: true
        )
    }

    // MARK: - 1. VoiceOver Labels & Values (WCAG 2.2 SC 4.1.2)

    @MainActor
    @Test("QuickLaunchEditorSheetController exposes shortcutButton state-aware labels and links shortcutLabel")
    func editorShortcutButtonAccessibilityStates() throws {
        _ = NSApplication.shared
        let emptyItem = makeSampleItem(shortcut: nil)
        let wc = QuickLaunchEditorSheetController(existing: emptyItem, allQuickLaunchItems: [emptyItem])
        defer { wc.close() }

        let baseLabel = wc.shortcutLabelForTesting.stringValue
        #expect(!baseLabel.isEmpty)
        #expect((wc.shortcutButton.accessibilityTitleUIElement() as? NSView) === wc.shortcutLabelForTesting)

        // Empty state: keeps visible base label prefix and exposes empty state suffix
        let emptyA11y = try #require(wc.shortcutButton.accessibilityLabel())
        #expect(emptyA11y.hasPrefix(baseLabel))
        #expect(emptyA11y != baseLabel)

        // Recording state: exposes recording prompt while preserving prefix
        wc.shortcutButton.performClick(nil)
        let recordingA11y = try #require(wc.shortcutButton.accessibilityLabel())
        #expect(recordingA11y.hasPrefix(baseLabel))
        #expect(recordingA11y.contains(wc.shortcutButton.title))

        // Cancel recording back to empty
        wc.cancelOperation(nil)

        // Assigned state: exposes recorded shortcut displayString while preserving prefix
        let binding = KeyBinding(key: "j", modifiers: [.command, .option, .control])
        wc.applyRecordedBindingForTesting(binding)
        let assignedA11y = try #require(wc.shortcutButton.accessibilityLabel())
        #expect(assignedA11y.hasPrefix(baseLabel))
        #expect(assignedA11y.contains(binding.displayString))
        #expect(wc.shortcutButton.title == binding.displayString)
    }

    @MainActor
    @Test("QuickLaunchOutputSheetController sets localized accessibility labels on outputTextView and statusLabel")
    func outputSheetAccessibilityLabels() throws {
        _ = NSApplication.shared

        let okResult = QuickLaunchShellResult(command: "echo ok", exitCode: 0, stdout: "ok\n", stderr: "")
        let okWC = QuickLaunchOutputSheetController(itemName: "Echo", result: okResult)
        defer { okWC.close() }
        let outputLabel = try #require(okWC.outputTextView.accessibilityLabel())
        #expect(!outputLabel.isEmpty)
        let okStatusA11y = try #require(okWC.statusLabel.accessibilityLabel())
        #expect(!okStatusA11y.isEmpty)
        #expect(okStatusA11y != okWC.statusLabel.stringValue)
        #expect(okStatusA11y.contains("0"))

        let failResult = QuickLaunchShellResult(command: "exit 42", exitCode: 42, stdout: "", stderr: "boom")
        let failWC = QuickLaunchOutputSheetController(itemName: "Fail", result: failResult)
        defer { failWC.close() }
        let failStatusA11y = try #require(failWC.statusLabel.accessibilityLabel())
        #expect(failStatusA11y != failWC.statusLabel.stringValue)
        #expect(failStatusA11y.contains("42"))

        let timeoutResult = QuickLaunchShellResult(command: "sleep 99", exitCode: -1, stdout: "", stderr: "", timedOut: true)
        let timeoutWC = QuickLaunchOutputSheetController(itemName: "Slow", result: timeoutResult)
        defer { timeoutWC.close() }
        let timeoutStatusA11y = try #require(timeoutWC.statusLabel.accessibilityLabel())
        #expect(timeoutStatusA11y != timeoutWC.statusLabel.stringValue)

        let launchErrResult = QuickLaunchShellResult(
            command: "missing",
            exitCode: -1,
            stdout: "",
            stderr: "",
            launchErrorMessage: "Not found"
        )
        let launchErrWC = QuickLaunchOutputSheetController(itemName: "Missing", result: launchErrResult)
        defer { launchErrWC.close() }
        let launchErrStatusA11y = try #require(launchErrWC.statusLabel.accessibilityLabel())
        #expect(launchErrStatusA11y != launchErrWC.statusLabel.stringValue)

        let cancelledResult = QuickLaunchShellResult(
            command: "sleep 30",
            exitCode: -1,
            stdout: "",
            stderr: "",
            cancelled: true
        )
        let cancelledWC = QuickLaunchOutputSheetController(itemName: "Cancelled", result: cancelledResult)
        defer { cancelledWC.close() }
        let cancelledStatusA11y = try #require(cancelledWC.statusLabel.accessibilityLabel())
        #expect(cancelledStatusA11y != cancelledWC.statusLabel.stringValue)
    }

    @MainActor
    @Test("QuickLaunchEditorSheetController supports create mode, Application mode prompt/button, and Choose App panel auto-fill")
    func editorCreateModeAndChooseAppFlow() async throws {
        _ = NSApplication.shared
        let wc = QuickLaunchEditorSheetController(existing: nil, allQuickLaunchItems: [])
        defer { wc.close() }

        // Create mode starts with empty fields, disabled Save, and hidden Choose App button in shell mode
        #expect(wc.nameField.stringValue.isEmpty)
        #expect(wc.targetField.stringValue.isEmpty)
        #expect(!wc.saveButton.isEnabled)
        #expect(wc.chooseAppButton.isHidden)
        let shellTargetLabel = wc.targetLabelForTesting.stringValue
        let shellPlaceholder = wc.targetField.placeholderString ?? ""

        // Switching to Application mode updates target label & placeholder and reveals Choose App button
        wc.selectKindForTesting(.application)
        #expect(!wc.chooseAppButton.isHidden)
        #expect(wc.chooseAppButton.isEnabled)
        #expect(wc.targetLabelForTesting.stringValue != shellTargetLabel)
        let appPlaceholder = wc.targetField.placeholderString ?? ""
        #expect(appPlaceholder != shellPlaceholder)
        #expect(appPlaceholder.contains(".app"))
        #expect(!wc.targetField.frame.intersects(wc.chooseAppButton.frame))

        // Choose App button uses NSOpenPanel with .applicationBundle starting in /Applications and auto-fills empty Name
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fakeAppURL = tempDir.appendingPathComponent("Fork.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeAppURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var capturedDirectoryPath: String?
        var capturedAllowsPackagesAsDirs: Bool?
        var capturedAllowedTypesCount = 0
        WindowSheetCoordinator.openPanelHandlerForTesting = { panel, _ in
            capturedDirectoryPath = panel.directoryURL?.path
            capturedAllowsPackagesAsDirs = panel.treatsFilePackagesAsDirectories
            capturedAllowedTypesCount = panel.allowedContentTypes.count
            return [fakeAppURL]
        }
        defer { WindowSheetCoordinator.openPanelHandlerForTesting = nil }

        wc.chooseAppButton.performClick(nil)
        try await Task.sleep(for: .milliseconds(50))
        await Task.yield()

        #expect(capturedDirectoryPath == "/Applications")
        #expect(capturedAllowsPackagesAsDirs == false)
        #expect(capturedAllowedTypesCount >= 1)
        #expect(wc.targetField.stringValue == fakeAppURL.path)
        #expect(wc.nameField.stringValue == "Fork")
        #expect(wc.saveButton.isEnabled)

        // Saving in create mode produces a new Application QuickLaunchItem
        wc.argumentsField.stringValue = "--open $file"
        wc.saveAction()
        let saved = try #require(wc.resultItem)
        #expect(saved.name == "Fork")
        #expect(saved.kind == .application)
        #expect(saved.target == fakeAppURL.path)
        #expect(saved.arguments == "--open $file")
        #expect(saved.symbolName == "app.badge")
        #expect(saved.isEnabled)
    }

    // MARK: - 2. Status Announcements (WCAG 2.2 SC 4.1.3)

    @MainActor
    @Test("AccessibilityAnnouncementChannel.quickLaunch uses 0.15s debounce and sheets announce recording, conflicts, assignment, clear, and copy")
    func quickLaunchAnnouncements() throws {
        _ = NSApplication.shared
        #expect(AccessibilityAnnouncementChannel.quickLaunch.defaultDebounceInterval == 0.15)

        let conflictBinding = KeyBinding(key: "k", modifiers: [.command, .option, .control])
        let freeBinding = KeyBinding(key: "y", modifiers: [.command, .option, .control])

        let otherItem = makeSampleItem(name: "Other Tool", shortcut: conflictBinding)
        let editedItem = makeSampleItem(name: "My Tool", shortcut: nil)

        let editorHarness = makeAnnouncementHarness()
        let editorWC = QuickLaunchEditorSheetController(
            existing: editedItem,
            allQuickLaunchItems: [editedItem, otherItem]
        )
        defer { editorWC.close() }
        editorWC.announcementService = editorHarness.service

        // 1. Recording start (.medium, debounced 0.15s)
        editorWC.shortcutButton.performClick(nil)
        #expect(editorHarness.poster.posted.isEmpty)
        editorHarness.scheduler.advance(by: 0.15)
        #expect(editorHarness.poster.posted.count == 1)
        #expect(editorHarness.poster.posted.last?.priority == .medium)

        // 2. Recording cancel (.low, debounced 0.15s)
        editorWC.cancelOperation(nil)
        editorHarness.scheduler.advance(by: 0.15)
        #expect(editorHarness.poster.posted.count == 2)
        #expect(editorHarness.poster.posted.last?.priority == .low)

        // 3. Invalid shortcut (.high, immediate bypass of debounce)
        editorWC.handleInvalidShortcutForTesting()
        #expect(editorHarness.poster.posted.count == 3)
        #expect(editorHarness.poster.posted.last?.priority == .high)

        // 4. Shortcut conflict (.high, immediate bypass of debounce)
        editorWC.applyRecordedBindingForTesting(conflictBinding)
        #expect(editorHarness.poster.posted.count == 4)
        #expect(editorHarness.poster.posted.last?.priority == .high)
        #expect(editorHarness.poster.posted.last?.message.contains("Other Tool") == true)
        #expect(!editorWC.conflictLabel.isHidden)

        // 5. Assigned shortcut (.medium)
        editorWC.applyRecordedBindingForTesting(freeBinding)
        editorHarness.scheduler.advance(by: 0.15)
        #expect(editorHarness.poster.posted.count == 5)
        #expect(editorHarness.poster.posted.last?.priority == .medium)
        #expect(editorHarness.poster.posted.last?.message.contains(freeBinding.displayString) == true)

        // 6. Cleared shortcut (.medium)
        editorWC.clearShortcutButton.performClick(nil)
        editorHarness.scheduler.advance(by: 0.15)
        #expect(editorHarness.poster.posted.count == 6)
        #expect(editorHarness.poster.posted.last?.priority == .medium)

        // 7. Output sheet copyAction announces (.medium)
        let outputHarness = makeAnnouncementHarness()
        let result = QuickLaunchShellResult(command: "echo hi", exitCode: 0, stdout: "hi", stderr: "")
        let outputWC = QuickLaunchOutputSheetController(itemName: "Echo", result: result)
        defer { outputWC.close() }
        outputWC.announcementService = outputHarness.service

        outputWC.copyAction()
        #expect(outputHarness.poster.posted.isEmpty)
        outputHarness.scheduler.advance(by: 0.15)
        #expect(outputHarness.poster.posted.count == 1)
        #expect(outputHarness.poster.posted.last?.priority == .medium)
    }

    // MARK: - 3. Key-View Loop Synchronization (WCAG 2.2 SC 2.4.3)

    @MainActor
    @Test("GotooKeyViewLoop excludes disabled executionModePopUp, refreshToggle, and clearShortcutButton and preserves valid focus")
    func keyViewLoopExcludesDisabledControlsAndPreservesFocus() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let initialBinding = KeyBinding(key: "m", modifiers: [.command, .option, .control])
        let item = makeSampleItem(kind: .shellCommand, shortcut: initialBinding)
        let wc = QuickLaunchEditorSheetController(existing: item, allQuickLaunchItems: [item])
        defer { wc.close() }
        let win = try #require(wc.window)

        // Initially shellCommand with shortcut: all three controls are enabled and in key-view loop
        let initialLoop = walkKeyViewLoop(in: win)
        #expect(initialLoop.closed)
        #expect(initialLoop.visited.contains(where: { $0 === wc.executionModePopUp }))
        #expect(initialLoop.visited.contains(where: { $0 === wc.refreshToggle }))
        #expect(initialLoop.visited.contains(where: { $0 === wc.clearShortcutButton }))

        // Focus executionModePopUp, then switch kind to .application -> disabled controls drop out and focus moves to a valid control
        win.makeFirstResponder(wc.executionModePopUp)
        wc.selectKindForTesting(.application)

        let appLoop = walkKeyViewLoop(in: win)
        #expect(appLoop.closed)
        #expect(appLoop.visited.contains(where: { $0 === wc.chooseAppButton }))
        #expect(!appLoop.visited.contains(where: { $0 === wc.executionModePopUp }))
        #expect(!appLoop.visited.contains(where: { $0 === wc.refreshToggle }))
        #expect(win.firstResponder !== wc.executionModePopUp)
        #expect(appLoop.visited.contains(where: { $0 === (win.firstResponder as? NSView) }))

        // Focus clearShortcutButton, then clear shortcut -> clearShortcutButton drops out and focus moves to shortcutButton
        win.makeFirstResponder(wc.clearShortcutButton)
        wc.clearShortcutButton.performClick(nil)

        let clearedLoop = walkKeyViewLoop(in: win)
        #expect(clearedLoop.closed)
        #expect(!clearedLoop.visited.contains(where: { $0 === wc.clearShortcutButton }))
        #expect(win.firstResponder === wc.shortcutButton)
    }

    // MARK: - 4. Text Scaling & Theme Conformance (WCAG 2.2 SC 1.4.4)

    @MainActor
    @Test("Quick Launch sheets conform to GotooThemeable and TextScaleResponsive and scale cleanly across 100%, 150%, and 200%")
    func quickLaunchSheetsScaleAcross100To200Percent() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        AppState.shared.applyTextScale(1.0)

        let item = makeSampleItem(shortcut: KeyBinding(key: "u", modifiers: [.command, .option]))
        let editorWC = QuickLaunchEditorSheetController(existing: item, allQuickLaunchItems: [item])
        let outputResult = QuickLaunchShellResult(
            command: "git status --short --branch",
            exitCode: 0,
            stdout: "## main\n M Sources/GotooCore/Views/QuickLaunchEditorSheet.swift\n",
            stderr: ""
        )
        let outputWC = QuickLaunchOutputSheetController(itemName: "Git Status", result: outputResult)
        defer {
            editorWC.close()
            outputWC.close()
        }

        // Protocol conformances
        #expect((editorWC as AnyObject) is any GotooThemeable)
        #expect((editorWC as AnyObject) is any TextScaleResponsive)
        #expect((outputWC as AnyObject) is any GotooThemeable)
        #expect((outputWC as AnyObject) is any TextScaleResponsive)

        // Editor window must be resizable
        let editorWin = try #require(editorWC.window)
        let outputWin = try #require(outputWC.window)
        #expect(editorWin.styleMask.contains(.resizable))

        let editorContent = try #require(editorWin.contentView)
        let outputContent = try #require(outputWin.contentView)

        // Large screen override so we can verify natural growth at 100% -> 150% -> 200%
        let largeScreen = NSRect(x: 0, y: 0, width: 2560, height: 1440)
        editorWC.visibleScreenFrameOverrideForTesting = largeScreen
        outputWC.visibleScreenFrameOverrideForTesting = largeScreen

        var editorHeights: [CGFloat: CGFloat] = [:]
        var outputHeights: [CGFloat: CGFloat] = [:]

        for scale: CGFloat in [1.0, 1.5, 2.0] {
            AppState.shared.applyTextScale(scale)
            editorWC.applyTextScale()
            outputWC.applyTextScale()
            editorContent.layoutSubtreeIfNeeded()
            outputContent.layoutSubtreeIfNeeded()

            editorHeights[scale] = editorContent.bounds.height
            outputHeights[scale] = outputContent.bounds.height

            assertVisibleLabelsDoNotClipVertically(in: editorContent, context: "QuickLaunchEditor @\(Int(scale * 100))%")
            assertVisibleLabelsDoNotClipVertically(in: outputContent, context: "QuickLaunchOutput @\(Int(scale * 100))%")

            // refreshToggle meets 24pt minimum pointer target and does not overlap refreshLabel
            #expect(editorWC.refreshToggle.frame.height >= DesignTokens.minPointerTarget)
            #expect(!editorWC.refreshToggle.frame.intersects(editorWC.refreshLabelForTesting.frame))

            // Editor horizontal & footer controls do not overlap
            #expect(!editorWC.nameField.frame.intersects(editorWC.kindSegment.frame))
            #expect(!editorWC.shortcutButton.frame.intersects(editorWC.clearShortcutButton.frame))
            #expect(!editorWC.cancelButton.frame.intersects(editorWC.saveButton.frame))
            #expect(editorWC.saveButton.frame.maxY <= editorWC.formScrollViewForTesting.frame.minY + 0.5)

            // Output footer buttons do not overlap each other
            #expect(!outputWC.copyButton.frame.intersects(outputWC.closeButton.frame))
        }

        #expect(try #require(editorHeights[1.5]) > (try #require(editorHeights[1.0])))
        #expect(try #require(editorHeights[2.0]) >= (try #require(editorHeights[1.5])))
        #expect(try #require(outputHeights[1.5]) > (try #require(outputHeights[1.0])))
        #expect(try #require(outputHeights[2.0]) >= (try #require(outputHeights[1.5])))

        // Compact screen clamping at 200%: window stays within visible bounds and footer remains visible above bottom edge
        let compactScreen = NSRect(x: 0, y: 0, width: 1280, height: 768)
        editorWC.visibleScreenFrameOverrideForTesting = compactScreen
        AppState.shared.applyTextScale(2.0)
        editorWC.applyTextScale()
        editorContent.layoutSubtreeIfNeeded()

        #expect(editorContent.bounds.height <= compactScreen.height - 48 + 0.5)
        #expect(editorContent.bounds.width <= compactScreen.width - 48 + 0.5)
        #expect(editorWC.saveButton.frame.minY >= 0)
        #expect(editorWC.cancelButton.frame.minY >= 0)
        #expect(editorWC.saveButton.frame.maxY <= editorWC.formScrollViewForTesting.frame.minY + 0.5)
    }
}
