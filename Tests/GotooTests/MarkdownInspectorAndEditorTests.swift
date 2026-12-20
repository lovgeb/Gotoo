import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Markdown Inspector, Split Editor, and Peek Tests", .serialized)
struct MarkdownInspectorAndEditorTests {

    private func makeTempDir(prefix: String = "gotoo-md-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. File Extension Recognition & .calc.md Exclusion

    @Test("Recognizes .md, .markdown, .mdown, .mkd and excludes .calc.md for calculator plugin")
    func extensionRecognitionAndCalcExclusion() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        for name in ["README.md", "notes.markdown", "draft.mdown", "guide.mkd", "UPPER.MD", "Mixed.MarkDown"] {
            let fileURL = dir.appendingPathComponent(name)
            try "# Title\n".write(to: fileURL, atomically: true, encoding: .utf8)
            #expect(MarkdownDocumentService.isMarkdownFile(for: fileURL) == true)
        }

        for excluded in ["budget.calc.md", "Q4.CALC.MD", "plain.txt", "main.swift"] {
            let fileURL = dir.appendingPathComponent(excluded)
            try "1 + 2\n".write(to: fileURL, atomically: true, encoding: .utf8)
            #expect(MarkdownDocumentService.isMarkdownFile(for: fileURL) == false)
        }

        let subdir = dir.appendingPathComponent("folder.md", isDirectory: true)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
        #expect(MarkdownDocumentService.isMarkdownFile(for: subdir) == false)
    }

    // MARK: - 2. Parsing, Outline Extraction & Themed Rendering

    @MainActor
    @Test("Parses headings, emphasis, lists, tasks, quotes, fenced code, tables, and heading outline")
    func parsesMarkdownElementsAndExtractsOutline() throws {
        _ = NSApplication.shared
        let sample = """
            # Project Guide

            Intro with **bold**, *italic*, `inlineCode`, ~~old~~, and [Gotoo](https://example.com).

            ## Tasks & Lists

            - Bullet item
            1. Ordered item
            - [ ] Unchecked task
            - [x] Completed task

            > A quoted note

            ```swift
            # Not a heading inside code fence
            let value = 42
            ```

            ### Comparison Table ###

            | Feature | Status |
            | --- | ---: |
            | Inspector | Done |
            | Split Editor | Done |
            """

        let extracted = MarkdownDocumentService.extractHeadings(from: sample)
        #expect(extracted.count == 3)
        #expect(extracted.map(\.level) == [1, 2, 3])
        #expect(extracted.map(\.title) == ["Project Guide", "Tasks & Lists", "Comparison Table"])

        let theme = AppState.shared.resolvedTheme
        let rendered = MarkdownDocumentService.render(sample, theme: theme, baseFontSize: 12.5)
        #expect(rendered.headings.count == 3)
        for heading in rendered.headings {
            #expect(heading.renderedRange.length > 0)
            #expect(heading.sourceRange.length > 0)
        }

        let plain = rendered.attributedString.string
        #expect(plain.contains("Project Guide"))
        #expect(plain.contains("☐ Unchecked task"))
        #expect(plain.contains("☑ Completed task"))
        #expect(plain.contains("▎ A quoted note"))
        #expect(plain.contains("let value = 42"))
        #expect(plain.contains("Inspector"))
        #expect(plain.contains("Split Editor"))

        // Verify link attribute is attached
        var foundLinkURL: URL?
        rendered.attributedString.enumerateAttribute(
            .link,
            in: NSRange(location: 0, length: rendered.attributedString.length)
        ) { value, _, stop in
            if let url = value as? URL {
                foundLinkURL = url
                stop.pointee = true
            }
        }
        #expect(foundLinkURL == URL(string: "https://example.com"))

        // Verify NSTextTableBlock is used for Markdown tables
        var foundTableBlock = false
        rendered.attributedString.enumerateAttribute(
            .paragraphStyle,
            in: NSRange(location: 0, length: rendered.attributedString.length)
        ) { value, _, stop in
            if let style = value as? NSParagraphStyle,
                style.textBlocks.contains(where: { $0 is NSTextTableBlock })
            {
                foundTableBlock = true
                stop.pointee = true
            }
        }
        #expect(foundTableBlock == true)
    }

    // MARK: - 3. 5 MB Limit Enforcement & Large File Read-Only Fallback

    @Test("Loads documents beyond 16 KB / 80 lines in full up to 5 MB and truncates > 5 MB as read-only")
    func enforcesFiveMegabyteLimit() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Medium file (> 16 KB and > 80 lines, well under 5 MB)
        let mediumURL = dir.appendingPathComponent("medium.md")
        let mediumLines = (1...250).map { "## Section \($0)\nParagraph line with enough characters to exceed 16 KB total payload." }
        let mediumContent = mediumLines.joined(separator: "\n")
        try mediumContent.write(to: mediumURL, atomically: true, encoding: .utf8)

        let loadedMedium = try MarkdownDocumentService.loadDocument(from: mediumURL)
        #expect(loadedMedium.fileSizeBytes > 16 * 1024)
        #expect(loadedMedium.lineCount > 80)
        #expect(loadedMedium.isTruncatedLargeFile == false)
        #expect(loadedMedium.isReadOnly == false)
        #expect(loadedMedium.text == mediumContent)

        // Oversized file (> 5 MB)
        let largeURL = dir.appendingPathComponent("oversized.md")
        let chunk = String(repeating: "a", count: 1024) + "\n"
        let oversizedPayload = String(repeating: chunk, count: 5 * 1024 + 8)
        try oversizedPayload.write(to: largeURL, atomically: true, encoding: .utf8)

        let loadedLarge = try MarkdownDocumentService.loadDocument(from: largeURL)
        #expect(loadedLarge.fileSizeBytes > Int64(MarkdownDocumentService.maxRenderableBytes))
        #expect(loadedLarge.isTruncatedLargeFile == true)
        #expect(loadedLarge.isReadOnly == true)
        #expect(loadedLarge.text.utf8.count <= MarkdownDocumentService.largeFileFallbackBytes)
    }

    // MARK: - 4. Atomic Save & External Modification Conflict Detection

    @Test("Detects external disk modification before overwriting and supports force overwrite")
    func atomicSaveAndExternalConflictDetection() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("notes.md")
        try "# Initial\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let initialDoc = try MarkdownDocumentService.loadDocument(from: fileURL)
        let originalModDate = try #require(initialDoc.modificationDate)

        // Simulate external modification by advancing mtime by 10 seconds
        try "# External Edit\n".write(to: fileURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: originalModDate.addingTimeInterval(10)],
            ofItemAtPath: fileURL.path
        )

        var caughtConflict = false
        do {
            try MarkdownDocumentService.saveDocument(
                "# Local Edit\n",
                to: fileURL,
                expectedModificationDate: originalModDate,
                forceOverwrite: false
            )
        } catch MarkdownDocumentError.externalModificationDetected {
            caughtConflict = true
        }
        #expect(caughtConflict == true)
        #expect((try String(contentsOf: fileURL, encoding: .utf8)) == "# External Edit\n")

        // Force overwrite succeeds
        _ = try MarkdownDocumentService.saveDocument(
            "# Forced Save\n",
            to: fileURL,
            expectedModificationDate: originalModDate,
            forceOverwrite: true
        )
        #expect((try String(contentsOf: fileURL, encoding: .utf8)) == "# Forced Save\n")
    }

    // MARK: - 5. Inspector Rendering & < 246pt Compact Icon-Only Layout

    @MainActor
    @Test("PreviewPanelView renders Markdown, toggles Source, and switches controls to icon-only below 246pt")
    func inspectorMarkdownAndCompactLayout() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mdURL = dir.appendingPathComponent("README.md")
        let content = "# Heading One\n\nBody text.\n\n## Heading Two\n\n- [x] Done\n"
        try content.write(to: mdURL, atomically: true, encoding: .utf8)

        let panel = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 300, height: 560))
        panel.disableLiveQuickLookView = true
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 560),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = panel
        defer { window.orderOut(nil) }

        let entry = FileEntry(url: mdURL, isDirectory: false)
        panel.setEntries([entry], force: true)

        // Wait briefly for detached load task to populate Markdown preview
        let deadline = Date().addingTimeInterval(2.0)
        while !panel.isMarkdownPreviewActiveForTesting && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }

        #expect(panel.isMarkdownPreviewActiveForTesting == true)
        #expect(panel.markdownHeadingCountForTesting == 2)
        #expect(panel.isMarkdownSourceModeForTesting == false)
        #expect(panel.markdownDisplayedStringForTesting.contains("☑ Done"))

        // Toggle Source mode
        panel.toggleMarkdownSourceForTesting()
        #expect(panel.isMarkdownSourceModeForTesting == true)
        #expect(panel.markdownDisplayedStringForTesting.contains("# Heading One"))

        // Toggle back to rendered preview and jump to second heading
        panel.toggleMarkdownSourceForTesting()
        #expect(panel.isMarkdownSourceModeForTesting == false)
        panel.jumpToMarkdownHeadingForTesting(at: 1)

        // Standard width (>= 246pt): controls show labels
        panel.frame = NSRect(x: 0, y: 0, width: 300, height: 560)
        panel.layoutSubtreeIfNeeded()
        #expect(panel.isMarkdownControlsCompactIconOnlyForTesting == false)

        // Narrow compact width (< 246pt): controls switch to icon-only with zero horizontal clipping
        for narrowWidth in [CGFloat(220), CGFloat(208)] {
            panel.frame = NSRect(x: 0, y: 0, width: narrowWidth, height: 560)
            panel.layoutSubtreeIfNeeded()
            #expect(panel.isCompactInspectorMode == true)
            #expect(panel.isMarkdownControlsCompactIconOnlyForTesting == true)
            for frame in panel.markdownControlFramesInCardForTesting {
                #expect(frame.minX >= 0)
                #expect(frame.maxX <= narrowWidth)
            }
        }
    }

    // MARK: - 6. MarkdownEditorWindowController Modes, Live Split, Cmd+S & Unsaved Close Guards

    @MainActor
    @Test("MarkdownEditorWindowController supports Preview/Edit/Split, live sync, saving, and unsaved-edit close guards")
    func editorWindowModesLiveSyncAndUnsavedGuards() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mdURL = dir.appendingPathComponent("spec.md")
        try "# Intro\n\nOriginal paragraph.\n".write(to: mdURL, atomically: true, encoding: .utf8)

        let editor = MarkdownEditorWindowController(fileURL: mdURL, initialMode: .split)
        let window = try #require(editor.window)
        defer { editor.close() }

        // Mode transitions
        #expect(editor.viewMode == .split)
        #expect(editor.isEditorPaneVisible == true)
        #expect(editor.isPreviewPaneVisible == true)

        editor.setViewMode(.preview)
        #expect(editor.isEditorPaneVisible == false)
        #expect(editor.isPreviewPaneVisible == true)

        editor.setViewMode(.edit)
        #expect(editor.isEditorPaneVisible == true)
        #expect(editor.isPreviewPaneVisible == false)

        editor.setViewMode(.split)
        #expect(editor.isEditorPaneVisible == true)
        #expect(editor.isPreviewPaneVisible == true)

        // Outline sidebar toggle
        #expect(editor.isOutlineSidebarVisible == true)
        editor.toggleOutlineSidebar()
        #expect(editor.isOutlineSidebarVisible == false)
        editor.toggleOutlineSidebar()
        #expect(editor.isOutlineSidebarVisible == true)

        // Live editing updates dirty flag, preview, and outline
        editor.setEditorTextForTesting("# Intro\n\nUpdated text.\n\n## Details\n\n- [ ] Ship feature\n")
        #expect(editor.isDirty == true)
        #expect(editor.headings.count == 2)
        #expect(editor.currentPreviewAttributedString.string.contains("☐ Ship feature"))
        editor.jumpToHeading(at: 1)

        // Close guard: Cancel keeps window open & dirty
        editor.unsavedChangesDecisionForTesting = { .cancel }
        #expect(editor.windowShouldClose(window) == false)
        #expect(editor.isDirty == true)

        // Close guard: Save writes to disk and allows close
        editor.unsavedChangesDecisionForTesting = { .save }
        #expect(editor.windowShouldClose(window) == true)
        #expect(editor.isDirty == false)
        let savedOnDisk = try String(contentsOf: mdURL, encoding: .utf8)
        #expect(savedOnDisk.contains("## Details"))

        // Close guard: Discard allows close without writing new edits
        editor.setEditorTextForTesting("# Discarded Edit\n")
        #expect(editor.isDirty == true)
        editor.unsavedChangesDecisionForTesting = { .discard }
        #expect(editor.windowShouldClose(window) == true)
        #expect(editor.isDirty == false)
        let stillSaved = try String(contentsOf: mdURL, encoding: .utf8)
        #expect(stillSaved.contains("## Details"))
        #expect(!stillSaved.contains("Discarded Edit"))
    }

    // MARK: - 7. Spacebar Peek for Single Local Markdown File

    @MainActor
    @Test("Spacebar Peek opens formatted Markdown preview with </> source toggle and skips .calc.md")
    func spacebarPeekOpensFormattedMarkdownWithSourceToggle() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mdURL = dir.appendingPathComponent("guide.md")
        try "# Quick Peek\n\n- [x] Formatted item\n".write(to: mdURL, atomically: true, encoding: .utf8)
        let calcURL = dir.appendingPathComponent("sheet.calc.md")
        try "10 + 20\n".write(to: calcURL, atomically: true, encoding: .utf8)

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.onQuickLookPanelEventForTesting = nil
            controller.currentMarkdownPeekPanel?.close()
            controller.currentMarkdownEditorWindow?.close()
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        controller.bootstrap()
        let paneID = try #require(state.activePane?.id)
        let mdEntry = FileEntry(url: mdURL, isDirectory: false)
        let calcEntry = FileEntry(url: calcURL, isDirectory: false)

        state.updatePane(id: paneID) { pane in
            pane.currentURL = dir
            pane.entries = [mdEntry, calcEntry]
            pane.selection = [mdEntry.url]
            pane.resolvedSelectedEntries = [mdEntry]
        }

        controller.toggleQuickLookPanel()
        let peek = try #require(controller.currentMarkdownPeekPanel)
        #expect(peek.fileURL == mdURL.standardizedFileURL)
        #expect(peek.isShowingSource == false)
        #expect(peek.displayedStringForTesting.contains("☑ Formatted item"))

        peek.toggleSourceMode()
        #expect(peek.isShowingSource == true)
        #expect(peek.displayedStringForTesting.contains("# Quick Peek"))

        // Pressing Spacebar again closes the Markdown Peek panel
        controller.toggleQuickLookPanel()
        #expect(controller.currentMarkdownPeekPanel == nil)

        // Selecting .calc.md must not open MarkdownPeekPanelController; it falls through to standard Quick Look.
        var quickLookEvents: [MainWindowController.QuickLookPanelActionForTesting] = []
        controller.onQuickLookPanelEventForTesting = { quickLookEvents.append($0) }
        state.updatePane(id: paneID) { pane in
            pane.selection = [calcEntry.url]
            pane.resolvedSelectedEntries = [calcEntry]
        }
        controller.toggleQuickLookPanel()
        #expect(controller.currentMarkdownPeekPanel == nil)
        #expect(quickLookEvents == [.open(itemCount: 1)])
    }
}
