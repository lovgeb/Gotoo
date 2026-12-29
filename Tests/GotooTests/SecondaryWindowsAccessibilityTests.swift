import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Secondary Windows Accessibility Helpers Tests", .serialized)
struct SecondaryWindowsAccessibilityTests {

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

        func advance(by seconds: TimeInterval) {
            now = now.addingTimeInterval(seconds)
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
        clock: VirtualClock,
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
        return (service, poster, clock, scheduler)
    }

    private func makeTempDir(prefix: String = "gotoo-a11y-secondary") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func collectKeyViewLoop(from start: NSView?) -> [NSView] {
        guard let start else { return [] }
        var visited: [NSView] = []
        var seen: Set<ObjectIdentifier> = []
        var current: NSView? = start
        while let view = current, !seen.contains(ObjectIdentifier(view)) {
            visited.append(view)
            seen.insert(ObjectIdentifier(view))
            current = view.nextKeyView
        }
        return visited
    }

    // MARK: - 1. Dedicated Announcement Channels

    @Test("Dedicated secondary-window channels define deterministic 0.15s debounce intervals")
    func secondaryWindowChannelDebounceIntervals() {
        #expect(AccessibilityAnnouncementChannel.bookmarkImport.defaultDebounceInterval == 0.15)
        #expect(AccessibilityAnnouncementChannel.markdownEditor.defaultDebounceInterval == 0.15)
        #expect(AccessibilityAnnouncementChannel.markdownPeek.defaultDebounceInterval == 0.15)
    }

    // MARK: - 2. BookmarkImportWindowController

    @MainActor
    @Test("BookmarkImportWindowController sets table/column/checkbox labels, announces loads and errors, and scales layout")
    func bookmarkImportAccessibilityAndTextScale() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let harness = makeAnnouncementHarness()
        let controller = BookmarkImportWindowController(announcementService: harness.service)
        defer { controller.close() }

        // Empty init must not announce anything.
        harness.scheduler.advance(by: 0.5)
        #expect(harness.poster.posted.isEmpty)

        // Verify table label and select column header accessibility label.
        let table = controller.tableViewForTesting
        #expect(
            table.accessibilityLabel()
                == GotooL10n.text("bookmarkImport.table.accessibilityLabel", defaultValue: "Imported Server Bookmarks")
        )
        let selectCol = try #require(table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("select")))
        #expect(
            selectCol.headerCell.accessibilityLabel()
                == GotooL10n.text("bookmarkImport.col.select", defaultValue: "Select")
        )

        // Load valid FileZilla XML containing one valid server and one skipped S3 item.
        let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <FileZilla3 version="3.66.5">
              <Servers>
                <Server>
                  <Host>eu1.example.com</Host>
                  <Port>2222</Port>
                  <Protocol>1</Protocol>
                  <User>deploy</User>
                  <Name>EU App 01</Name>
                </Server>
                <Server>
                  <Host>s3.amazonaws.com</Host>
                  <Port>443</Port>
                  <Protocol>8</Protocol>
                  <User>AKIAEXAMPLE</User>
                  <Name>Prod Buckets</Name>
                </Server>
              </Servers>
            </FileZilla3>
            """
        let xmlURL = dir.appendingPathComponent("sitemanager.xml")
        try xml.write(to: xmlURL, atomically: true, encoding: .utf8)

        controller.loadFromURL(xmlURL)
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.count == 1)
        let loadAnnouncement = try #require(harness.poster.posted.last)
        #expect(loadAnnouncement.priority == .medium)
        #expect(loadAnnouncement.message.contains("FileZilla"))
        #expect(loadAnnouncement.message.contains("Prod Buckets"))

        // Verify row checkbox has localized accessibility label including server name and host.
        let checkView = try #require(controller.tableView(table, viewFor: selectCol, row: 0) as? NSButton)
        let checkLabel = try #require(checkView.accessibilityLabel())
        #expect(checkLabel.contains("EU App 01"))
        #expect(checkLabel.contains("eu1.example.com:2222"))

        // Load missing file -> immediate high-priority error announcement.
        let missingURL = dir.appendingPathComponent("missing.xml")
        controller.loadFromURL(missingURL)
        #expect(harness.poster.posted.count == 2)
        let errorAnnouncement = try #require(harness.poster.posted.last)
        #expect(errorAnnouncement.priority == .high)
        #expect(!errorAnnouncement.message.isEmpty)

        // Verify TextScaleResponsive conformance and row/control scaling at 200%.
        let responsive: any TextScaleResponsive = controller
        #expect(table.rowHeight == 24)
        let baseChooseBtnHeight = controller.chooseFileBtnForTesting.frame.height
        #expect(baseChooseBtnHeight == 26)

        DesignTokens.configureTextScale(2.0)
        responsive.applyTextScale()
        #expect(table.rowHeight == DesignTokens.scaledRowHeight(24))
        #expect(table.rowHeight == 48)
        #expect(controller.chooseFileBtnForTesting.frame.height == DesignTokens.scaledDimension(26))
        #expect(controller.cancelBtnForTesting.frame.height == DesignTokens.scaledDimension(28))
        #expect(controller.importBtnForTesting.frame.maxY < controller.statusLabelForTesting.frame.minY)
    }

    // MARK: - 3. MarkdownEditorWindowController

    @MainActor
    @Test("MarkdownEditorWindowController sets pane labels, rebuilds key loop on outline toggle, announces outcomes, and scales")
    func markdownEditorAccessibilityAndTextScale() async throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mdURL = dir.appendingPathComponent("guide.md")
        try "# Heading One\n\nInitial body.\n".write(to: mdURL, atomically: true, encoding: .utf8)

        let harness = makeAnnouncementHarness()
        let editor = MarkdownEditorWindowController(
            fileURL: mdURL,
            initialMode: .split,
            announcementService: harness.service
        )
        defer { editor.close() }

        // Verify accessible labels on segmented control, outline table, editor, and preview.
        #expect(
            editor.modeSegmentedForTesting.accessibilityLabel()
                == GotooL10n.text("markdown.editor.a11y.viewMode", defaultValue: "View Mode")
        )
        #expect(
            editor.outlineTableViewForTesting.accessibilityLabel()
                == GotooL10n.text("markdown.editor.a11y.outline", defaultValue: "Document Outline")
        )
        #expect(
            editor.editorTextViewForTesting.accessibilityLabel()
                == GotooL10n.text("markdown.editor.a11y.editor", defaultValue: "Markdown Source Editor")
        )
        #expect(
            editor.previewTextViewForTesting.accessibilityLabel()
                == GotooL10n.text("markdown.editor.a11y.preview", defaultValue: "Markdown Preview")
        )

        // Normal writable load does not spam announcements.
        harness.scheduler.advance(by: 0.30)
        #expect(harness.poster.posted.isEmpty)

        // Routine typing / dirty flip must NOT announce.
        editor.setEditorTextForTesting("# Heading One\n\nUpdated text.\n")
        harness.scheduler.advance(by: 0.30)
        #expect(editor.isDirty == true)
        #expect(harness.poster.posted.isEmpty)

        // Explicit save announces "Saved" at .medium priority.
        let saved = await editor.saveChanges()
        #expect(saved == true)
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.count == 1)
        #expect(harness.poster.posted.last?.priority == .medium)
        #expect(
            harness.poster.posted.last?.message
                == GotooL10n.text("markdown.editor.status.saved", defaultValue: "Saved")
        )

        // Toggling outline rebuilds key view loop and announces visibility.
        let loopWithOutline = collectKeyViewLoop(from: editor.window?.initialFirstResponder as? NSView)
        let hadOutlineBefore = loopWithOutline.contains(where: { $0 === editor.outlineTableViewForTesting })
        #expect(hadOutlineBefore == true)

        editor.setOutlineVisible(false)
        harness.scheduler.advance(by: 0.20)
        let loopWithoutOutline = collectKeyViewLoop(from: editor.window?.initialFirstResponder as? NSView)
        let hasOutlineAfterHide = loopWithoutOutline.contains(where: { $0 === editor.outlineTableViewForTesting })
        #expect(hasOutlineAfterHide == false)
        #expect(
            harness.poster.posted.last?.message
                == GotooL10n.text("markdown.editor.a11y.outlineHidden", defaultValue: "Outline hidden")
        )

        editor.setOutlineVisible(true)
        harness.scheduler.advance(by: 0.20)
        let loopRestored = collectKeyViewLoop(from: editor.window?.initialFirstResponder as? NSView)
        let hasOutlineAfterShow = loopRestored.contains(where: { $0 === editor.outlineTableViewForTesting })
        #expect(hasOutlineAfterShow == true)
        #expect(
            harness.poster.posted.last?.message
                == GotooL10n.text("markdown.editor.a11y.outlineShown", defaultValue: "Outline shown")
        )

        // Text scaling updates outline rowHeight and outlineHeaderLabel height constraint.
        #expect(editor.outlineTableViewForTesting.rowHeight == 26)
        #expect(editor.outlineHeaderHeightConstraintForTesting?.constant == 18)

        DesignTokens.configureTextScale(2.0)
        editor.applyTheme()
        #expect(editor.outlineTableViewForTesting.rowHeight == DesignTokens.scaledRowHeight(26))
        #expect(editor.outlineTableViewForTesting.rowHeight == 52)
        #expect(editor.outlineHeaderHeightConstraintForTesting?.constant == DesignTokens.scaledDimension(18))
        #expect(editor.outlineHeaderHeightConstraintForTesting?.constant == 36)

        // Load error announces immediately at .high priority.
        let missingHarness = makeAnnouncementHarness()
        let missingURL = dir.appendingPathComponent("missing.md")
        let missingEditor = MarkdownEditorWindowController(
            fileURL: missingURL,
            initialMode: .split,
            announcementService: missingHarness.service
        )
        defer { missingEditor.close() }
        #expect(missingHarness.poster.posted.count == 1)
        #expect(missingHarness.poster.posted.first?.priority == .high)

        // Read-only file announces read-only state on load (.medium) and read-only save failure (.high).
        let roURL = dir.appendingPathComponent("readonly.md")
        try "# Read Only\n".write(to: roURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: roURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: roURL.path) }

        let roHarness = makeAnnouncementHarness()
        let roEditor = MarkdownEditorWindowController(
            fileURL: roURL,
            initialMode: .split,
            announcementService: roHarness.service
        )
        defer { roEditor.close() }
        roHarness.scheduler.advance(by: 0.20)
        #expect(roEditor.isReadOnly == true)
        #expect(roHarness.poster.posted.count == 1)
        #expect(roHarness.poster.posted.last?.priority == .medium)
        #expect(
            roHarness.poster.posted.last?.message
                == GotooL10n.text("markdown.editor.badge.readOnly", defaultValue: "Read-only")
        )

        let roSaved = await roEditor.saveChanges()
        #expect(roSaved == false)
        #expect(roHarness.poster.posted.count == 2)
        #expect(roHarness.poster.posted.last?.priority == .high)
        #expect(roHarness.poster.posted.last?.message == MarkdownDocumentError.readOnlyDocument.localizedDescription)
    }

    // MARK: - 4. MarkdownPeekPanelController

    @MainActor
    @Test("MarkdownPeekPanelController sets toggle and textView labels, announces source switches and load errors, and scales")
    func markdownPeekAccessibilityAndTextScale() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mdURL = dir.appendingPathComponent("peek.md")
        try "# Peek Title\n\nBody text.\n".write(to: mdURL, atomically: true, encoding: .utf8)

        let harness = makeAnnouncementHarness()
        let peek = MarkdownPeekPanelController(fileURL: mdURL, announcementService: harness.service)
        defer { peek.close() }

        // Source toggle keeps visual "</>" while exposing localized "Toggle Markdown Source".
        #expect(peek.sourceToggleBtnForTesting.title == "</>")
        #expect(
            peek.sourceToggleBtnForTesting.accessibilityLabel()
                == GotooL10n.text("markdown.peek.tooltip.toggleSource", defaultValue: "Toggle Markdown Source")
        )

        // TextView label reflects preview mode initially.
        #expect(
            peek.textViewForTesting.accessibilityLabel()
                == GotooL10n.text("markdown.peek.a11y.previewView", defaultValue: "Markdown Preview")
        )

        // Switching to source mode updates textView label and announces mode switch.
        peek.setShowingSource(true)
        harness.scheduler.advance(by: 0.20)
        #expect(
            peek.textViewForTesting.accessibilityLabel()
                == GotooL10n.text("markdown.peek.a11y.sourceView", defaultValue: "Markdown Source")
        )
        #expect(harness.poster.posted.count == 1)
        #expect(harness.poster.posted.last?.priority == .medium)
        #expect(
            harness.poster.posted.last?.message
                == GotooL10n.text("markdown.peek.a11y.showingSource", defaultValue: "Showing Markdown source")
        )

        // Switching back to preview mode updates textView label and announces mode switch.
        peek.setShowingSource(false)
        harness.scheduler.advance(by: 0.20)
        #expect(
            peek.textViewForTesting.accessibilityLabel()
                == GotooL10n.text("markdown.peek.a11y.previewView", defaultValue: "Markdown Preview")
        )
        #expect(harness.poster.posted.count == 2)
        #expect(
            harness.poster.posted.last?.message
                == GotooL10n.text("markdown.peek.a11y.showingPreview", defaultValue: "Showing Markdown preview")
        )

        // Verify TextScaleResponsive conformance and constraint/font scaling via applyTheme().
        let responsive: any TextScaleResponsive = peek
        #expect(peek.headerBarHeightConstraintForTesting?.constant == 40)
        #expect(peek.sourceToggleBtnHeightConstraintForTesting?.constant == 24)
        let baseTitleSize = peek.titleLabelForTesting.font?.pointSize ?? 0

        DesignTokens.configureTextScale(2.0)
        responsive.applyTextScale()
        #expect(peek.headerBarHeightConstraintForTesting?.constant == DesignTokens.scaledDimension(40))
        #expect(peek.headerBarHeightConstraintForTesting?.constant == 80)
        #expect(peek.sourceToggleBtnHeightConstraintForTesting?.constant == DesignTokens.scaledDimension(24))
        #expect(peek.sourceToggleBtnHeightConstraintForTesting?.constant == 48)
        #expect((peek.titleLabelForTesting.font?.pointSize ?? 0) > baseTitleSize)

        // Missing file load announces immediately at .high priority.
        let missingHarness = makeAnnouncementHarness()
        let missingURL = dir.appendingPathComponent("missing-peek.md")
        let missingPeek = MarkdownPeekPanelController(fileURL: missingURL, announcementService: missingHarness.service)
        defer { missingPeek.close() }
        #expect(missingHarness.poster.posted.count == 1)
        #expect(missingHarness.poster.posted.first?.priority == .high)
    }

    // MARK: - 5. ArchiveInspectorWindowController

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
            )
        )
    }

    private func makeArchiveFixture(in dir: URL) throws -> URL {
        let src = dir.appendingPathComponent("ArchiveFixtureSrc", isDirectory: true)
        let docsDir = src.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let nestedURL = docsDir.appendingPathComponent("nested.txt")
        let readmeURL = src.appendingPathComponent("readme.txt")
        let notesURL = src.appendingPathComponent("notes.txt")
        let pixelURL = src.appendingPathComponent("pixel.png")

        try Data("nested-body".utf8).write(to: nestedURL)
        try Data("readme-body".utf8).write(to: readmeURL)
        try Data("notes-body".utf8).write(to: notesURL)
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let pngData = try #require(Data(base64Encoded: pngBase64))
        try pngData.write(to: pixelURL)

        let zipURL = dir.appendingPathComponent("fixture.zip")
        let entries = [docsDir, readmeURL, notesURL, pixelURL].map { FileService.makeEntry(for: $0) }
        _ = try FileService.compress(entries, to: zipURL, format: .zip).get()
        return zipURL
    }

    @MainActor
    @Test("ArchiveInspectorWindowController supports keyboard directory navigation and guards edge cases")
    func archiveInspectorKeyboardNavigationAndEdgeCases() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-a11y-archive-kb")
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = try makeArchiveFixture(in: dir)
        let harness = makeAnnouncementHarness()
        let controller = ArchiveInspectorWindowController(archiveURL: zipURL, announcementService: harness.service)
        defer { controller.close() }
        await controller.waitForLoadForTesting()

        let table = controller.tableViewForTesting
        let names = controller.displayedEntryNamesForTesting
        let docsRow = try #require(names.firstIndex(of: "docs"))
        let readmeRow = try #require(names.firstIndex(of: "readme.txt"))

        // Backspace and Cmd-Up at archive root are safe no-ops.
        #expect(controller.currentDirPathForTesting.isEmpty)
        table.keyDown(with: try makeKeyEvent(keyCode: 51))
        table.keyDown(with: try makeKeyEvent(keyCode: 126, modifiers: [.command, .numericPad, .function]))
        #expect(controller.currentDirPathForTesting.isEmpty)

        // Return, Enter, and Cmd-Down on a file row do not navigate.
        table.selectRowIndexes(IndexSet(integer: readmeRow), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        table.keyDown(with: try makeKeyEvent(keyCode: 76, characters: "\u{3}", modifiers: [.numericPad]))
        table.keyDown(with: try makeKeyEvent(keyCode: 125, modifiers: [.command, .numericPad, .function]))
        #expect(controller.currentDirPathForTesting.isEmpty)

        // Multi-select (including a folder) does not navigate.
        table.selectRowIndexes(IndexSet([docsRow, readmeRow]), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        table.keyDown(with: try makeKeyEvent(keyCode: 76, characters: "\u{3}", modifiers: [.numericPad]))
        table.keyDown(with: try makeKeyEvent(keyCode: 125, modifiers: [.command, .numericPad, .function]))
        #expect(controller.currentDirPathForTesting.isEmpty)

        // Return enters the selected directory.
        table.selectRowIndexes(IndexSet(integer: docsRow), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(controller.currentDirPathForTesting == "docs")
        #expect(controller.displayedEntryNamesForTesting == ["nested.txt"])

        // Backspace and Cmd-Up are safe no-ops while a search filter is active.
        controller.setSearchQueryForTesting("nested")
        table.keyDown(with: try makeKeyEvent(keyCode: 51))
        table.keyDown(with: try makeKeyEvent(keyCode: 126, modifiers: [.command, .numericPad, .function]))
        #expect(controller.currentDirPathForTesting == "docs")

        // Clearing search allows Backspace to return to root.
        controller.setSearchQueryForTesting("")
        table.keyDown(with: try makeKeyEvent(keyCode: 51))
        #expect(controller.currentDirPathForTesting.isEmpty)

        // Enter (numpad) enters directory, and Cmd-Up returns to root.
        let docsRowAfterBack = try #require(controller.displayedEntryNamesForTesting.firstIndex(of: "docs"))
        table.selectRowIndexes(IndexSet(integer: docsRowAfterBack), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 76, characters: "\u{3}", modifiers: [.numericPad]))
        #expect(controller.currentDirPathForTesting == "docs")

        table.keyDown(with: try makeKeyEvent(keyCode: 126, modifiers: [.command, .numericPad, .function]))
        #expect(controller.currentDirPathForTesting.isEmpty)

        // Cmd-Down enters directory.
        let docsRowForCmdDown = try #require(controller.displayedEntryNamesForTesting.firstIndex(of: "docs"))
        table.selectRowIndexes(IndexSet(integer: docsRowForCmdDown), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 125, modifiers: [.command, .numericPad, .function]))
        #expect(controller.currentDirPathForTesting == "docs")
    }

    @MainActor
    @Test("ArchiveInspectorWindowController scales labels, buttons, searchField, header layout, and row cells at 200%")
    func archiveInspectorTextScalingAt200Percent() async throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let dir = try makeTempDir(prefix: "gotoo-a11y-archive-scale")
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = try makeArchiveFixture(in: dir)
        let harness = makeAnnouncementHarness()
        let controller = ArchiveInspectorWindowController(archiveURL: zipURL, announcementService: harness.service)
        defer { controller.close() }
        await controller.waitForLoadForTesting()

        let responsive: any TextScaleResponsive = controller
        let table = controller.tableViewForTesting
        let col = try #require(table.tableColumns.first)
        let fileRow = try #require(controller.displayedEntryNamesForTesting.firstIndex(of: "readme.txt"))

        let basePathSize = controller.pathLabelForTesting.font?.pointSize ?? 0
        let baseStatsSize = controller.statsLabelForTesting.font?.pointSize ?? 0
        let basePreviewTitleSize = controller.previewTitleLabelForTesting.font?.pointSize ?? 0
        let basePreviewTextSize = controller.previewTextLabelForTesting.font?.pointSize ?? 0
        let baseSelectionSummarySize = controller.selectionSummaryLabelForTesting.font?.pointSize ?? 0
        let baseUpBtnSize = controller.upButtonForTesting.font?.pointSize ?? 0
        let baseExtractPrimarySize = controller.extractPrimaryButtonForTesting.font?.pointSize ?? 0
        let baseExtractToSize = controller.extractToButtonForTesting.font?.pointSize ?? 0
        let baseSearchFontSize = controller.searchFieldForTesting.textFieldForTesting.font?.pointSize ?? 0

        #expect(controller.searchFieldHeightConstraintForTesting?.constant == 26)
        #expect(table.rowHeight == 36)

        let baseCell = try #require(controller.tableView(table, viewFor: col, row: fileRow))
        baseCell.frame = NSRect(x: 0, y: 0, width: 520, height: table.rowHeight)
        baseCell.layoutSubtreeIfNeeded()
        let baseCellLabels = baseCell.subviews.compactMap { $0 as? NSTextField }.sorted { $0.frame.minX < $1.frame.minX }
        #expect(baseCellLabels.count == 2)
        let baseCellNameSize = baseCellLabels[0].font?.pointSize ?? 0
        let baseCellMetaSize = baseCellLabels[1].font?.pointSize ?? 0
        let baseCellMetaWidth = baseCellLabels[1].frame.width

        // Switch to 200% text scale.
        DesignTokens.configureTextScale(2.0)
        responsive.applyTextScale()
        controller.window?.contentView?.layoutSubtreeIfNeeded()

        #expect((controller.pathLabelForTesting.font?.pointSize ?? 0) > basePathSize)
        #expect((controller.statsLabelForTesting.font?.pointSize ?? 0) > baseStatsSize)
        #expect((controller.previewTitleLabelForTesting.font?.pointSize ?? 0) > basePreviewTitleSize)
        #expect((controller.previewTextLabelForTesting.font?.pointSize ?? 0) > basePreviewTextSize)
        #expect((controller.selectionSummaryLabelForTesting.font?.pointSize ?? 0) > baseSelectionSummarySize)
        #expect((controller.upButtonForTesting.font?.pointSize ?? 0) > baseUpBtnSize)
        #expect((controller.extractPrimaryButtonForTesting.font?.pointSize ?? 0) > baseExtractPrimarySize)
        #expect((controller.extractToButtonForTesting.font?.pointSize ?? 0) > baseExtractToSize)
        #expect((controller.searchFieldForTesting.textFieldForTesting.font?.pointSize ?? 0) > baseSearchFontSize)
        #expect(
            controller.searchFieldHeightConstraintForTesting?.constant
                == controller.searchFieldForTesting.intrinsicContentSize.height
        )
        #expect((controller.searchFieldHeightConstraintForTesting?.constant ?? 0) >= 52)
        #expect(table.rowHeight == DesignTokens.scaledRowHeight(36))
        #expect(table.rowHeight == 72)

        // Header controls and mainCard must remain non-overlapping at 200% scale.
        let mainCardFrame = controller.mainCardForTesting.frame
        let pathFrame = controller.pathLabelForTesting.frame
        let statsFrame = controller.statsLabelForTesting.frame
        let searchFrame = controller.searchFieldForTesting.frame
        let upFrame = controller.upButtonForTesting.frame
        #expect(mainCardFrame.maxY < statsFrame.minY)
        #expect(mainCardFrame.maxY < searchFrame.minY)
        #expect(mainCardFrame.maxY < upFrame.minY)
        #expect(statsFrame.maxY <= pathFrame.minY)

        // ArchiveRowCell scales fonts, iconView size, and metaLabel width without overlap.
        let scaledCell = try #require(controller.tableView(table, viewFor: col, row: fileRow))
        scaledCell.frame = NSRect(x: 0, y: 0, width: 520, height: table.rowHeight)
        scaledCell.layoutSubtreeIfNeeded()
        let scaledIcon = try #require(scaledCell.subviews.compactMap { $0 as? NSImageView }.first)
        let scaledCellLabels = scaledCell.subviews.compactMap { $0 as? NSTextField }.sorted { $0.frame.minX < $1.frame.minX }
        #expect(scaledCellLabels.count == 2)
        #expect((scaledCellLabels[0].font?.pointSize ?? 0) > baseCellNameSize)
        #expect((scaledCellLabels[1].font?.pointSize ?? 0) > baseCellMetaSize)
        #expect(scaledIcon.frame.width == DesignTokens.scaledDimension(18))
        #expect(scaledIcon.frame.height == DesignTokens.scaledDimension(18))
        #expect(scaledCellLabels[1].frame.width > baseCellMetaWidth)
        #expect(scaledCellLabels[0].frame.maxX <= scaledCellLabels[1].frame.minX)
    }

    @MainActor
    @Test("ArchiveInspectorWindowController announces filter counts, queued extraction, preview errors, and sets accessible names")
    func archiveInspectorAnnouncementsAndAccessibleNames() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-a11y-archive-announce")
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = try makeArchiveFixture(in: dir)
        let harness = makeAnnouncementHarness()
        let controller = ArchiveInspectorWindowController(archiveURL: zipURL, announcementService: harness.service)
        defer { controller.close() }
        await controller.waitForLoadForTesting()

        // Non-search load emits only operationBar.stop(...) completion (no duplicate filter announcement).
        harness.scheduler.advance(by: 0.30)
        let countAfterLoad = harness.poster.posted.count
        #expect(countAfterLoad == 1)

        // Non-search navigation reloads must not emit filter announcements.
        let table = controller.tableViewForTesting
        let docsRow = try #require(controller.displayedEntryNamesForTesting.firstIndex(of: "docs"))
        table.selectRowIndexes(IndexSet(integer: docsRow), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        table.keyDown(with: try makeKeyEvent(keyCode: 51))
        harness.scheduler.advance(by: 0.30)
        #expect(harness.poster.posted.count == countAfterLoad)

        // Search filter announces debounced match count on .fileTools with element == window.
        controller.setSearchQueryForTesting("readme")
        harness.scheduler.advance(by: 0.10)
        #expect(harness.poster.posted.count == countAfterLoad)
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.count == countAfterLoad + 1)
        let filterAnnouncement = try #require(harness.poster.posted.last)
        #expect(filterAnnouncement.priority == .medium)
        #expect(filterAnnouncement.message == "匹配 1 项")
        #expect((filterAnnouncement.element as AnyObject?) === controller.window)

        // Clearing search back to non-search view does not emit an extra filter announcement.
        controller.setSearchQueryForTesting("")
        harness.scheduler.advance(by: 0.30)
        #expect(harness.poster.posted.count == countAfterLoad + 1)

        // ArchiveRowCell marks iconView ignored and exposes item type, display name, size, and date.
        let col = try #require(table.tableColumns.first)
        let folderRowIdx = try #require(controller.displayedEntryNamesForTesting.firstIndex(of: "docs"))
        let fileRowIdx = try #require(controller.displayedEntryNamesForTesting.firstIndex(of: "readme.txt"))

        let expectedFolderKind = GotooL10n.text("appUninstall.sheet.badgeFolder", defaultValue: "Folder")
        let expectedFileKind = GotooL10n.text("appUninstall.sheet.badgeFile", defaultValue: "File")

        let folderCell = try #require(controller.tableView(table, viewFor: col, row: folderRowIdx))
        let folderIcon = try #require(folderCell.subviews.compactMap { $0 as? NSImageView }.first)
        #expect(folderIcon.isAccessibilityElement() == false)
        let folderLabel = try #require(folderCell.accessibilityLabel())
        #expect(folderLabel.contains(expectedFolderKind))
        #expect(folderLabel.contains("docs"))

        let fileCell = try #require(controller.tableView(table, viewFor: col, row: fileRowIdx))
        let fileIcon = try #require(fileCell.subviews.compactMap { $0 as? NSImageView }.first)
        #expect(fileIcon.isAccessibilityElement() == false)
        let fileLabel = try #require(fileCell.accessibilityLabel())
        #expect(fileLabel.contains(expectedFileKind))
        #expect(fileLabel.contains("readme.txt"))
        #expect(fileLabel.contains(FileSizeFormatter.formatCompact(Int64("readme-body".utf8.count))))

        // Image preview sets previewImageView accessibilityLabel with filename and clears it when hidden.
        #expect(controller.selectEntry(named: "pixel.png") == true)
        await controller.waitForPreviewForTesting()
        #expect(controller.previewImageViewForTesting.isHidden == false)
        #expect(controller.previewImageViewForTesting.accessibilityLabel()?.contains("pixel.png") == true)

        #expect(controller.selectEntry(named: "readme.txt") == true)
        await controller.waitForPreviewForTesting()
        #expect(controller.previewImageViewForTesting.isHidden == true)
        #expect(controller.previewImageViewForTesting.accessibilityLabel() == nil)

        // Preview load failure announces immediately at .high priority.
        try FileManager.default.removeItem(at: zipURL)
        let countBeforePreviewError = harness.poster.posted.count
        #expect(controller.selectEntry(named: "notes.txt") == true)
        await controller.waitForPreviewForTesting()
        #expect(harness.poster.posted.count == countBeforePreviewError + 1)
        let previewErrorAnnouncement = try #require(harness.poster.posted.last)
        #expect(previewErrorAnnouncement.priority == .high)
        #expect(!previewErrorAnnouncement.message.isEmpty)
        #expect(previewErrorAnnouncement.message == controller.previewTextForTesting)
        #expect((previewErrorAnnouncement.element as AnyObject?) === controller.window)

        // Queued full-archive extraction announces at .medium priority.
        let countBeforeExtract = harness.poster.posted.count
        controller.triggerExtractAllHereForTesting()
        harness.scheduler.advance(by: 0.30)
        #expect(harness.poster.posted.count == countBeforeExtract + 1)
        let extractAnnouncement = try #require(harness.poster.posted.last)
        #expect(extractAnnouncement.priority == .medium)
        #expect(extractAnnouncement.message == "已将全量解压加入任务队列")
        #expect((extractAnnouncement.element as AnyObject?) === controller.window)
    }
}
