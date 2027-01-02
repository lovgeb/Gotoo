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

    @MainActor
    @Test("MarkdownEditorWindowController outline supports keyboard focus ring, Space/Return jump, H1-H6 semantics, and announcements")
    func markdownEditorOutlineFocusSemanticsAndAnnouncements() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mdURL = dir.appendingPathComponent("outline-a11y.md")
        let markdown = """
            # Overview

            Intro paragraph.

            ## Architecture

            Details paragraph.

            ### Rendering

            More details.

            #### Accessibility

            WCAG details.

            ##### Contrast

            Light theme details.

            ###### Notes

            Footer notes.
            """
        try markdown.write(to: mdURL, atomically: true, encoding: .utf8)

        let harness = makeAnnouncementHarness()
        let editor = MarkdownEditorWindowController(
            fileURL: mdURL,
            initialMode: .split,
            announcementService: harness.service
        )
        let window = try #require(editor.window)
        defer { editor.close() }

        // Initial setup must not emit mode or heading announcements.
        harness.scheduler.advance(by: 0.30)
        #expect(harness.poster.posted.isEmpty)

        // Outline table uses GotooAccessibleTableView and GotooAccessibleTableRowView.
        let outlineTable = try #require(editor.outlineTableViewForTesting as? GotooAccessibleTableView)
        #expect(editor.headings.count == 6)

        let rowView = try #require(editor.tableView(outlineTable, rowViewForRow: 0) as? GotooAccessibleTableRowView)
        #expect(rowView.drawsSelectionBackground == true)

        // Every outline row cell exposes a non-empty accessibilityLabel with heading level (1-6) and title.
        let expectedTitles = ["Overview", "Architecture", "Rendering", "Accessibility", "Contrast", "Notes"]
        for row in 0..<6 {
            let cell = try #require(editor.tableView(outlineTable, viewFor: nil, row: row))
            let a11yLabel = try #require(cell.accessibilityLabel())
            #expect(!a11yLabel.isEmpty)
            #expect(a11yLabel.contains("\(row + 1)"))
            #expect(a11yLabel.contains(expectedTitles[row]))
            #expect(cell.toolTip == expectedTitles[row])
        }

        // Keyboard focus into outline activates focus ring and auto-selects row 0.
        outlineTable.deselectAll(nil)
        #expect(outlineTable.selectedRow == -1)
        let focused = window.makeFirstResponder(outlineTable)
        #expect(focused == true)
        #expect(outlineTable.showsKeyboardFocusRing == true)
        #expect(outlineTable.selectedRow == 0)
        harness.scheduler.advance(by: 0.20)
        harness.poster.posted.removeAll()

        // Space and Return trigger jumpToHeading without moving first responder away from outline.
        outlineTable.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        harness.scheduler.advance(by: 0.20)
        harness.poster.posted.removeAll()
        harness.clock.advance(by: 3.0)

        let spaceEvent = try makeKeyEvent(keyCode: 49, characters: " ")
        outlineTable.keyDown(with: spaceEvent)
        harness.scheduler.advance(by: 0.20)
        #expect(window.firstResponder === outlineTable)
        #expect(editor.editorTextViewForTesting.selectedRange() == editor.headings[2].sourceRange)
        #expect(harness.poster.posted.count == 1)
        let spaceMessage = try #require(harness.poster.posted.last?.message)
        #expect(spaceMessage.contains("3"))
        #expect(spaceMessage.contains("Rendering"))

        harness.clock.advance(by: 3.0)
        let returnEvent = try makeKeyEvent(keyCode: 36, characters: "\r")
        outlineTable.keyDown(with: returnEvent)
        harness.scheduler.advance(by: 0.20)
        #expect(window.firstResponder === outlineTable)
        #expect(harness.poster.posted.count == 2)

        // Rapid arrow-key heading jumps coalesce through AccessibilityAnnouncementService debounce.
        harness.poster.posted.removeAll()
        harness.clock.advance(by: 3.0)
        editor.jumpToHeading(at: 0)
        editor.jumpToHeading(at: 1)
        editor.jumpToHeading(at: 4)
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.count == 1)
        let coalescedMessage = try #require(harness.poster.posted.last?.message)
        #expect(coalescedMessage.contains("5"))
        #expect(coalescedMessage.contains("Contrast"))

        // setViewMode announces only when mode actually changes.
        harness.poster.posted.removeAll()
        harness.clock.advance(by: 3.0)
        editor.setViewMode(.split)
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.isEmpty)

        editor.setViewMode(.preview)
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.count == 1)
        let previewAnnouncement = try #require(harness.poster.posted.last?.message)
        #expect(previewAnnouncement.contains(GotooL10n.text("markdown.mode.preview", defaultValue: "Preview")))

        editor.setViewMode(.edit)
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.count == 2)
        let editAnnouncement = try #require(harness.poster.posted.last?.message)
        #expect(editAnnouncement.contains(GotooL10n.text("markdown.mode.edit", defaultValue: "Edit")))
    }

    @MainActor
    @Test("MarkdownDocumentService large-file notice meets 4.5:1 standard and 7.0:1 increased contrast across all five light themes")
    func markdownLargeFileNoticeContrastAcrossLightThemes() throws {
        _ = NSApplication.shared
        let notice = MarkdownDocumentService.largeFileNotice(fileSizeBytes: 6 * 1024 * 1024)

        for preset in ThemePreset.allCases {
            let standardTheme = ResolvedTheme.resolve(
                preset: preset,
                isDark: false,
                increasedContrast: false
            )
            let standardRendered = MarkdownDocumentService.render(
                "# Large Document\n",
                theme: standardTheme,
                baseFontSize: 13.0,
                largeFileNotice: notice
            )
            let standardAttrs = standardRendered.attributedString.attributes(at: 0, effectiveRange: nil)
            let standardFG = try #require(standardAttrs[.foregroundColor] as? NSColor)
            let standardBG = try #require(standardAttrs[.backgroundColor] as? NSColor)
            let standardEffectiveBG = standardBG.composited(over: standardTheme.surfaceBackground)
            #expect(standardFG.wcagContrastRatio(over: standardEffectiveBG) >= 4.5)

            let increasedTheme = ResolvedTheme.resolve(
                preset: preset,
                isDark: false,
                increasedContrast: true
            )
            let increasedRendered = MarkdownDocumentService.render(
                "# Large Document\n",
                theme: increasedTheme,
                baseFontSize: 13.0,
                largeFileNotice: notice
            )
            let increasedAttrs = increasedRendered.attributedString.attributes(at: 0, effectiveRange: nil)
            let increasedFG = try #require(increasedAttrs[.foregroundColor] as? NSColor)
            let increasedBG = try #require(increasedAttrs[.backgroundColor] as? NSColor)
            let increasedEffectiveBG = increasedBG.composited(over: increasedTheme.surfaceBackground)
            #expect(increasedFG.wcagContrastRatio(over: increasedEffectiveBG) >= 7.0)
        }
    }

    @MainActor
    @Test("MarkdownEditorWindowController wraps headerBar without overlap and scrolls loadErrorCard at 200% text scale and 680x460")
    func markdownEditorResponsiveHeaderAndScrollableLoadErrorAt200Scale() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mdURL = dir.appendingPathComponent("very-long-architecture-specification-document.md")
        try "# Heading\n\nBody.\n".write(to: mdURL, atomically: true, encoding: .utf8)

        let editor = MarkdownEditorWindowController(fileURL: mdURL, initialMode: .split)
        let window = try #require(editor.window)
        defer { editor.close() }

        window.contentView?.layoutSubtreeIfNeeded()
        #expect(editor.isHeaderWrappedForTesting == false)

        // Make statusLabel visible ("Unsaved changes") and test 200% text scale at 680x460 min size.
        editor.setEditorTextForTesting("# Heading\n\nEdited body.\n")
        DesignTokens.configureTextScale(2.0)
        window.setContentSize(NSSize(width: 680, height: 460))
        editor.applyTextScale()
        window.contentView?.layoutSubtreeIfNeeded()

        #expect(editor.isHeaderWrappedForTesting == true)

        let headerBar = editor.headerBarForTesting
        let titleRect = editor.titleLabelForTesting.convert(editor.titleLabelForTesting.bounds, to: headerBar)
        let statusRect = editor.statusLabelForTesting.convert(editor.statusLabelForTesting.bounds, to: headerBar)
        let modeRect = editor.modeSegmentedForTesting.convert(editor.modeSegmentedForTesting.bounds, to: headerBar)
        let saveRect = editor.saveBtnForTesting.convert(editor.saveBtnForTesting.bounds, to: headerBar)

        let headerControls = [titleRect, statusRect, modeRect, saveRect]
        for rect in headerControls {
            #expect(rect.width > 0)
            #expect(rect.height > 0)
            #expect(rect.minX >= -1)
            #expect(rect.maxX <= headerBar.bounds.width + 1)
            #expect(rect.minY >= -1)
            #expect(rect.maxY <= headerBar.bounds.height + 1)
        }
        for firstIdx in 0..<headerControls.count {
            for secondIdx in (firstIdx + 1)..<headerControls.count {
                #expect(!headerControls[firstIdx].intersects(headerControls[secondIdx]))
            }
        }

        // Load error card scrolls inside GotooScrollView without clipping at 200% text scale and 680x460.
        let missingURL = dir.appendingPathComponent("missing-at-200-percent-scale.md")
        let errorEditor = MarkdownEditorWindowController(fileURL: missingURL, initialMode: .split)
        let errorWindow = try #require(errorEditor.window)
        defer { errorEditor.close() }

        errorWindow.setContentSize(NSSize(width: 680, height: 460))
        errorEditor.setOutlineVisible(false)
        errorEditor.applyTextScale()
        errorWindow.contentView?.layoutSubtreeIfNeeded()
        errorEditor.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: errorWindow))

        #expect(errorEditor.isLoadErrorViewVisible == true)
        let scrollView = errorEditor.loadErrorScrollViewForTesting
        let documentView = try #require(scrollView.documentView)
        let card = errorEditor.loadErrorCardForTesting
        #expect(card.superview === documentView)
        #expect(card.frame.width > 420)
        #expect(documentView.frame.height >= card.frame.height)

        let errTitle = errorEditor.loadErrorTitleLabelForTesting.frame
        let errDetail = errorEditor.loadErrorDetailLabelForTesting.frame
        let errRetry = errorEditor.loadErrorRetryBtnForTesting.frame
        for subRect in [errTitle, errDetail, errRetry] {
            #expect(subRect.width > 0)
            #expect(subRect.height > 0)
            #expect(card.bounds.contains(subRect))
        }
        #expect(!errTitle.intersects(errDetail))
        #expect(!errDetail.intersects(errRetry))
        #expect(!errTitle.intersects(errRetry))
    }

    // MARK: - 4. ArchiveInspectorWindowController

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

        // Entering a directory and navigating back up each post a VoiceOver status announcement
        // with the updated folder path and item count (without announcing during initial load).
        let table = controller.tableViewForTesting
        let docsRow = try #require(controller.displayedEntryNamesForTesting.firstIndex(of: "docs"))
        table.selectRowIndexes(IndexSet(integer: docsRow), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        harness.scheduler.advance(by: 0.30)
        #expect(harness.poster.posted.count == countAfterLoad + 1)
        let enterDirAnnouncement = try #require(harness.poster.posted.last)
        #expect(enterDirAnnouncement.priority == .medium)
        #expect(enterDirAnnouncement.message.contains("docs"))
        #expect(enterDirAnnouncement.message.contains("1"))
        #expect((enterDirAnnouncement.element as AnyObject?) === controller.window)

        table.keyDown(with: try makeKeyEvent(keyCode: 51))
        harness.scheduler.advance(by: 0.30)
        #expect(harness.poster.posted.count == countAfterLoad + 2)
        let goUpAnnouncement = try #require(harness.poster.posted.last)
        #expect(goUpAnnouncement.priority == .medium)
        #expect(goUpAnnouncement.message.contains("fixture.zip"))
        #expect(goUpAnnouncement.message.contains("4"))
        #expect((goUpAnnouncement.element as AnyObject?) === controller.window)

        let countAfterNav = harness.poster.posted.count

        // Search filter announces debounced match count on .fileTools with element == window.
        controller.setSearchQueryForTesting("readme")
        harness.scheduler.advance(by: 0.10)
        #expect(harness.poster.posted.count == countAfterNav)
        harness.scheduler.advance(by: 0.20)
        #expect(harness.poster.posted.count == countAfterNav + 1)
        let filterAnnouncement = try #require(harness.poster.posted.last)
        #expect(filterAnnouncement.priority == .medium)
        let expectedFilterMessage = GotooL10n.format(
            "archiveInspector.stats.matchCountFormat",
            defaultValue: "%lld matches",
            Int64(1)
        )
        #expect(filterAnnouncement.message == expectedFilterMessage)
        #expect((filterAnnouncement.element as AnyObject?) === controller.window)

        // Clearing search back to non-search view does not emit an extra filter announcement.
        controller.setSearchQueryForTesting("")
        harness.scheduler.advance(by: 0.30)
        #expect(harness.poster.posted.count == countAfterNav + 1)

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
        let expectedExtractQueued = GotooL10n.text(
            "archiveInspector.status.queuedExtractAll",
            defaultValue: "Queued full archive extraction"
        )
        #expect(extractAnnouncement.message == expectedExtractQueued)
        #expect((extractAnnouncement.element as AnyObject?) === controller.window)
    }

    @MainActor
    @Test("ArchiveInspectorWindowController table uses GotooAccessibleTableView and auto-selects row 0 with keyboard focus ring")
    func archiveInspectorTableFocusRingAndAutoSelection() async throws {
        _ = NSApplication.shared
        let prevEvent = GotooKeyboardNavigation.currentEventOverrideForTesting
        defer { GotooKeyboardNavigation.currentEventOverrideForTesting = prevEvent }

        let dir = try makeTempDir(prefix: "gotoo-a11y-archive-focus")
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = try makeArchiveFixture(in: dir)
        let controller = ArchiveInspectorWindowController(archiveURL: zipURL)
        defer { controller.close() }
        await controller.waitForLoadForTesting()

        let table = try #require(controller.tableViewForTesting as? GotooAccessibleTableView)
        let rowView = try #require(controller.tableView(table, rowViewForRow: 0) as? GotooAccessibleTableRowView)
        #expect(rowView.drawsSelectionBackground == true)

        let window = try #require(controller.window)
        table.deselectAll(nil)
        #expect(table.selectedRow == -1)

        // Keyboard focus activates focus ring and auto-selects row 0.
        GotooKeyboardNavigation.currentEventOverrideForTesting = try makeKeyEvent(keyCode: 48, characters: "\t")
        #expect(window.makeFirstResponder(table) == true)
        #expect(table.showsKeyboardFocusRing == true)
        #expect(table.selectedRow == 0)

        // Mouse click suppresses keyboard focus ring.
        let mouseEvent = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 12, y: 12),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1.0
            )
        )
        GotooKeyboardNavigation.currentEventOverrideForTesting = mouseEvent
        #expect(window.makeFirstResponder(nil) == true)
        #expect(window.makeFirstResponder(table) == true)
        #expect(table.showsKeyboardFocusRing == false)
    }

    @MainActor
    @Test("ArchiveInspectorWindowController includes GotooFocusableScrollContainer in key-view loop and scrolls via keyboard")
    func archiveInspectorFocusablePreviewScrollContainer() async throws {
        _ = NSApplication.shared
        let prevEvent = GotooKeyboardNavigation.currentEventOverrideForTesting
        defer { GotooKeyboardNavigation.currentEventOverrideForTesting = prevEvent }

        let dir = try makeTempDir(prefix: "gotoo-a11y-archive-preview-scroll")
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = try makeArchiveFixture(in: dir)
        let controller = ArchiveInspectorWindowController(archiveURL: zipURL)
        defer { controller.close() }
        await controller.waitForLoadForTesting()

        let window = try #require(controller.window)
        let contentView = try #require(window.contentView)
        let previewContainer = controller.previewTextContainerForTesting
        let previewScroll = controller.previewTextScrollForTesting

        // Preview scroll container must be part of the window's key-view loop.
        let focusables = GotooKeyViewLoop.focusableViews(in: contentView)
        #expect(focusables.contains(where: { $0 === previewContainer }))

        // Keyboard focus shows focus ring on preview container.
        GotooKeyboardNavigation.currentEventOverrideForTesting = try makeKeyEvent(keyCode: 48, characters: "\t")
        #expect(window.makeFirstResponder(previewContainer) == true)
        #expect(previewContainer.showsKeyboardFocusRing == true)

        // Populate tall preview text and verify Arrow, Page Up/Down, Home, and End scrolling.
        let longText = (1...120).map { "Line \($0): Archive preview scrollable content" }.joined(separator: "\n")
        controller.previewTextLabelForTesting.stringValue = longText
        contentView.layoutSubtreeIfNeeded()
        previewScroll.layoutSubtreeIfNeeded()
        if let docView = previewScroll.documentView, docView.bounds.height <= previewScroll.contentView.bounds.height {
            docView.setFrameSize(NSSize(width: previewScroll.contentView.bounds.width, height: 1200))
        }

        let clipView = previewScroll.contentView
        previewContainer.scrollToTop()
        #expect(clipView.bounds.origin.y == 0)

        previewContainer.keyDown(with: try makeKeyEvent(keyCode: 125))
        let afterDown = clipView.bounds.origin.y
        #expect(afterDown > 0)

        previewContainer.keyDown(with: try makeKeyEvent(keyCode: 121))
        let afterPageDown = clipView.bounds.origin.y
        #expect(afterPageDown > afterDown)

        previewContainer.keyDown(with: try makeKeyEvent(keyCode: 116))
        let afterPageUp = clipView.bounds.origin.y
        #expect(afterPageUp < afterPageDown)

        previewContainer.keyDown(with: try makeKeyEvent(keyCode: 126))
        let afterUp = clipView.bounds.origin.y
        #expect(afterUp <= afterPageUp)

        previewContainer.keyDown(with: try makeKeyEvent(keyCode: 119))
        let atBottom = clipView.bounds.origin.y
        #expect(atBottom > afterDown)

        previewContainer.keyDown(with: try makeKeyEvent(keyCode: 115))
        #expect(clipView.bounds.origin.y == 0)
    }

    @MainActor
    @Test("ArchiveInspectorWindowController Escape clears search query first and closes window when empty or elsewhere")
    func archiveInspectorEscapeClearsSearchThenClosesWindow() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-a11y-archive-esc")
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = try makeArchiveFixture(in: dir)
        let controller = ArchiveInspectorWindowController(archiveURL: zipURL)
        defer { controller.close() }
        await controller.waitForLoadForTesting()

        let window = try #require(controller.window)
        controller.showWindow(nil)
        #expect(window.isVisible == true)

        // First Escape while searchField has non-empty text clears the query without closing.
        let searchField = controller.searchFieldForTesting
        controller.setSearchQueryForTesting("readme")
        #expect(controller.displayedEntryNamesForTesting == ["readme.txt"])
        let dummyEditor = NSTextView(frame: .zero)
        let handledFirst = searchField.control(
            searchField.textField,
            textView: dummyEditor,
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        )
        #expect(handledFirst == true)
        #expect(searchField.stringValue.isEmpty)
        #expect(controller.displayedEntryNamesForTesting.count == 4)
        #expect(window.isVisible == true)

        // Second Escape while searchField is empty closes the window.
        let handledSecond = searchField.control(
            searchField.textField,
            textView: dummyEditor,
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        )
        #expect(handledSecond == true)
        #expect(window.isVisible == false)

        // Direct cancelOperation(_:) when focus is elsewhere closes the window.
        let secondController = ArchiveInspectorWindowController(archiveURL: zipURL)
        defer { secondController.close() }
        let secondWindow = try #require(secondController.window)
        secondController.showWindow(nil)
        #expect(secondWindow.isVisible == true)
        secondController.cancelOperation(nil)
        #expect(secondWindow.isVisible == false)
    }

    @MainActor
    @Test("GotooCapsuleSearchField forwards accessibilityLabel to inner textField with localized fallback")
    func capsuleSearchFieldAccessibilityLabelForwarding() async throws {
        _ = NSApplication.shared
        let field = GotooCapsuleSearchField(frame: NSRect(x: 0, y: 0, width: 220, height: 26))
        let defaultFallback = GotooL10n.text("commandPalette.search.iconA11y", defaultValue: "Search")

        #expect(field.isAccessibilityElement() == false)
        #expect(field.accessibilityLabel() == defaultFallback)
        #expect(field.textField.accessibilityLabel() == defaultFallback)

        // Placeholder provides a fallback when no explicit label is set.
        field.placeholderString = "Filter items…"
        #expect(field.accessibilityLabel() == "Filter items…")
        #expect(field.textField.accessibilityLabel() == "Filter items…")
        field.stringValue = "query"
        #expect(field.textField.accessibilityLabel() == "Filter items…")

        // Explicit label takes precedence over placeholder and persists with typed text.
        field.setAccessibilityLabel("Archive Filter")
        #expect(field.accessibilityLabel() == "Archive Filter")
        #expect(field.textField.accessibilityLabel() == "Archive Filter")
        field.placeholderString = "Changed placeholder"
        #expect(field.textField.accessibilityLabel() == "Archive Filter")

        // Clearing explicit label falls back cleanly.
        field.setAccessibilityLabel(nil)
        #expect(field.textField.accessibilityLabel() == "Changed placeholder")

        // ArchiveInspectorWindowController assigns an explicit localized label to searchField.
        let dir = try makeTempDir(prefix: "gotoo-a11y-archive-search-label")
        defer { try? FileManager.default.removeItem(at: dir) }
        let zipURL = try makeArchiveFixture(in: dir)
        let controller = ArchiveInspectorWindowController(archiveURL: zipURL)
        defer { controller.close() }
        let expectedSearchLabel = GotooL10n.text("sidebar.search.accessibilityLabel", defaultValue: "Search Files")
        #expect(controller.searchFieldForTesting.accessibilityLabel() == expectedSearchLabel)
        #expect(controller.searchFieldForTesting.textField.accessibilityLabel() == expectedSearchLabel)
        controller.setSearchQueryForTesting("readme")
        #expect(controller.searchFieldForTesting.textField.accessibilityLabel() == expectedSearchLabel)
    }

    @MainActor
    @Test("ArchiveInspectorWindowController adapts header, split, footer, and narrow cells cleanly at 200% scale and 700x440")
    func archiveInspectorAdaptiveLayoutAt200PercentMinSize() async throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(2.0)

        let dir = try makeTempDir(prefix: "gotoo-a11y-archive-200-min")
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipURL = try makeArchiveFixture(in: dir)
        let controller = ArchiveInspectorWindowController(archiveURL: zipURL)
        defer { controller.close() }
        await controller.waitForLoadForTesting()

        let window = try #require(controller.window)
        window.setContentSize(NSSize(width: 700, height: 440))
        controller.applyTextScale()
        let contentView = try #require(window.contentView)
        contentView.layoutSubtreeIfNeeded()

        let rootBounds = contentView.bounds
        let upFrame = controller.upButtonForTesting.frame
        let statsFrame = controller.statsLabelForTesting.frame
        let searchFrame = controller.searchFieldForTesting.frame
        let mainCardFrame = controller.mainCardForTesting.frame
        let summaryFrame = controller.selectionSummaryLabelForTesting.frame
        let extractToFrame = controller.extractToButtonForTesting.frame
        let extractPrimaryFrame = controller.extractPrimaryButtonForTesting.frame
        let previewContainerFrame = controller.previewTextContainerForTesting.frame

        // Header wraps searchField to a full-width second row without clipping or overlap.
        #expect(searchFrame.width >= 600)
        #expect(searchFrame.maxY <= statsFrame.minY)
        #expect(searchFrame.maxY <= upFrame.minY)
        #expect(mainCardFrame.maxY <= searchFrame.minY)

        // Footer wraps action buttons below selectionSummaryLabel inside the 700x440 bounds.
        #expect(extractPrimaryFrame.maxY <= summaryFrame.minY)
        #expect(extractToFrame.maxX <= extractPrimaryFrame.minX)
        #expect(extractToFrame.minX >= rootBounds.minX)
        #expect(extractPrimaryFrame.maxX <= rootBounds.maxX)
        #expect(extractPrimaryFrame.minY >= rootBounds.minY)

        // Preview pane keeps readable width and height inside mainCard.
        #expect(previewContainerFrame.width >= 240)
        #expect(previewContainerFrame.height > 40)

        // Narrow ArchiveRowCell stacks name above metadata cleanly without horizontal crowding.
        let table = controller.tableViewForTesting
        let col = try #require(table.tableColumns.first)
        let fileRow = try #require(controller.displayedEntryNamesForTesting.firstIndex(of: "readme.txt"))
        let narrowCell = try #require(controller.tableView(table, viewFor: col, row: fileRow))
        narrowCell.frame = NSRect(x: 0, y: 0, width: 340, height: table.rowHeight)
        narrowCell.layoutSubtreeIfNeeded()
        let labels = narrowCell.subviews.compactMap { $0 as? NSTextField }.sorted { $0.frame.minY < $1.frame.minY }
        #expect(labels.count == 2)
        let metaFrame = labels[0].frame
        let nameFrame = labels[1].frame
        #expect(metaFrame.maxY <= nameFrame.minY)
        #expect(nameFrame.width >= 250)
        #expect(metaFrame.width >= 250)
    }
}
