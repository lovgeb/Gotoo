import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("FileListView Multiline Inline Rename Tests", .serialized)
struct FileListInlineRenameWrappingTests {

    @MainActor
    private func makeHostedListView(
        width: CGFloat = 360,
        height: CGFloat = 320,
        entries: [FileEntry],
        snippets: [URL: SearchContentSnippet] = [:]
    ) -> (window: NSWindow, listView: FileListView) {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        window.contentView = listView
        listView.setEntries(entries, sortKey: .name, ascending: true, contentSnippets: snippets)
        listView.layoutSubtreeIfNeeded()
        return (window, listView)
    }

    @MainActor
    @Test("OpticallyCenteredTextFieldCell preserves single-line defaults and top-aligns wrapped editors")
    func opticallyCenteredCellPreservesDefaultsAndTopAlignsWrappedEditors() {
        _ = NSApplication.shared
        let cell = OpticallyCenteredTextFieldCell(textCell: "QuarterlyReport.pdf")
        cell.font = DesignTokens.fontBody(13)

        #expect(cell.wraps == false)
        #expect(cell.isScrollable == false)
        #expect(cell.lineBreakMode == .byTruncatingTail)

        let tallRect = NSRect(x: 4, y: 2, width: 180, height: 64)
        let singleLineEditorRect = cell.shiftedRectForTesting(for: tallRect, clampTop: true, forEditor: true)
        #expect(singleLineEditorRect.origin.y > tallRect.origin.y)

        cell.wraps = true
        let wrappedEditorRect = cell.shiftedRectForTesting(for: tallRect, clampTop: true, forEditor: true)
        #expect(wrappedEditorRect == tallRect)
    }

    @MainActor
    @Test("Inline rename wraps long filenames, anchors chrome to top line, shrinks on edit, and clamps max lines")
    func inlineRenameGrowsShrinksClampsAndAnchorsTopLine() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let prevSettings = state.settings
        defer { state.updateSettings { $0 = prevSettings } }

        state.updateSettings { s in
            s.visibleListColumns = ["name", "size"]
            s.listColumnOrder = UserSettings.defaultListColumnOrder
            s.autoCloseListColumns = false
            s.autoFitNameColumnOnOpen = false
        }

        let longName =
            "Quarterly_Financial_Consolidation_Report_2026_Final_Reviewed_Version_With_Detailed_Appendix_Notes.pdf"
        let entry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/\(longName)"),
            name: longName,
            isDirectory: false
        )
        let (window, listView) = makeHostedListView(width: 340, height: 320, entries: [entry])
        _ = window

        let table = listView.tableViewForTesting
        let baseHeight = listView.rowHeightForTesting(at: 0)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

        #expect(listView.startInlineRename() == true)

        let cell = try #require(listView.nameCellForTesting(at: 0, makeIfNecessary: true))
        let theme = state.resolvedTheme
        #expect(cell.nameField.isEditable == true)
        #expect(cell.nameField.maximumNumberOfLines == 0)
        #expect(cell.nameField.lineBreakMode == .byCharWrapping)
        #expect(cell.nameField.cell?.wraps == true)
        #expect(cell.nameField.cell?.isScrollable == false)
        #expect(cell.nameField.layer?.borderWidth == 1.5)
        #expect(cell.nameField.layer?.borderColor == theme.accent.cgColor)

        let expandedHeight = listView.rowHeightForTesting(at: 0)
        #expect(expandedHeight > baseHeight)

        // Verify top-line anchoring in non-flipped coordinates (y = 0 at bottom, y = h at top)
        cell.frame.size.height = expandedHeight
        cell.layoutSubtreeIfNeeded()
        let iconMidY = cell.iconViewFrameForTesting.midY
        #expect(iconMidY > expandedHeight / 2)
        #expect(abs(iconMidY - (expandedHeight - baseHeight / 2)) <= 2.0)

        // Extremely long filename clamps at maxRenameLines and does not grow unboundedly
        let hugeName = String(repeating: "extremely_long_filename_segment_", count: 25) + ".pdf"
        let editor = cell.nameField.currentEditor()
        if let editor {
            editor.string = hugeName
        } else {
            cell.nameField.stringValue = hugeName
        }
        cell.controlTextDidChange(
            Notification(
                name: NSControl.textDidChangeNotification,
                object: cell.nameField,
                userInfo: editor.map { ["NSFieldEditor": $0] }
            )
        )
        let clampedHeight = listView.rowHeightForTesting(at: 0)
        #expect(clampedHeight >= expandedHeight)

        let doubledHugeName = String(repeating: "extremely_long_filename_segment_", count: 60) + ".pdf"
        if let editor {
            editor.string = doubledHugeName
        } else {
            cell.nameField.stringValue = doubledHugeName
        }
        cell.controlTextDidChange(
            Notification(
                name: NSControl.textDidChangeNotification,
                object: cell.nameField,
                userInfo: editor.map { ["NSFieldEditor": $0] }
            )
        )
        #expect(listView.rowHeightForTesting(at: 0) == clampedHeight)

        // Shortening text shrinks the row back to baseHeight
        let shortName = "q1.pdf"
        if let editor {
            editor.string = shortName
        } else {
            cell.nameField.stringValue = shortName
        }
        cell.controlTextDidChange(
            Notification(
                name: NSControl.textDidChangeNotification,
                object: cell.nameField,
                userInfo: editor.map { ["NSFieldEditor": $0] }
            )
        )
        #expect(listView.rowHeightForTesting(at: 0) == baseHeight)
    }

    @MainActor
    @Test("Inline rename recalculates wrapped height when name column resizes")
    func inlineRenameRecalculatesOnColumnResize() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let prevSettings = state.settings
        defer { state.updateSettings { $0 = prevSettings } }

        state.updateSettings { s in
            s.visibleListColumns = ["name", "size"]
            s.listColumnOrder = UserSettings.defaultListColumnOrder
            s.autoCloseListColumns = false
            s.autoFitNameColumnOnOpen = false
        }

        let name = "Quarterly_Financial_Summary_2026_Executive_Briefing.pdf"
        let entry = FileEntry(url: URL(fileURLWithPath: "/tmp/\(name)"), name: name, isDirectory: false)
        let (window, listView) = makeHostedListView(width: 720, height: 320, entries: [entry])
        _ = window

        let table = listView.tableViewForTesting
        let nameCol = try #require(table.tableColumns.first(where: { $0.identifier.rawValue == "name" }))
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

        #expect(listView.startInlineRename() == true)
        let wideHeight = listView.rowHeightForTesting(at: 0)

        // Narrow the name column and trigger column resize notification
        nameCol.width = 160
        listView.tableViewColumnDidResize(
            Notification(
                name: NSTableView.columnDidResizeNotification,
                object: table,
                userInfo: ["NSTableColumn": nameCol]
            )
        )
        let narrowHeight = listView.rowHeightForTesting(at: 0)
        #expect(narrowHeight > wideHeight)

        // Widen the name column back and verify height shrinks
        nameCol.width = 560
        listView.tableViewColumnDidResize(
            Notification(
                name: NSTableView.columnDidResizeNotification,
                object: table,
                userInfo: ["NSTableColumn": nameCol]
            )
        )
        let widenedHeight = listView.rowHeightForTesting(at: 0)
        #expect(widenedHeight < narrowHeight)
    }

    @MainActor
    @Test("Inline rename preserves stem-before-extension selection for files and selects all for folders")
    func inlineRenamePreservesStemSelection() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let prevSettings = state.settings
        defer { state.updateSettings { $0 = prevSettings } }

        state.updateSettings { s in
            s.visibleListColumns = ["name"]
            s.listColumnOrder = UserSettings.defaultListColumnOrder
            s.autoCloseListColumns = false
            s.autoFitNameColumnOnOpen = false
        }

        let fileName = "VeryLongQuarterlyFinancialReport2026_FinalDraft.pdf"
        let folderName = "VeryLongProjectWorkspaceFolder.v2"
        let fileEntry = FileEntry(url: URL(fileURLWithPath: "/tmp/\(fileName)"), name: fileName, isDirectory: false)
        let folderEntry = FileEntry(url: URL(fileURLWithPath: "/tmp/\(folderName)"), name: folderName, isDirectory: true)
        let (window, listView) = makeHostedListView(width: 260, height: 320, entries: [fileEntry, folderEntry])
        _ = window

        let table = listView.tableViewForTesting

        // File: stem selected before .pdf
        let fileRow: Int =
            listView.displayRowMetadataForTesting(at: 0)?.entry.id == fileEntry.id ? 0 : 1
        let folderRow: Int = fileRow == 0 ? 1 : 0

        table.selectRowIndexes(IndexSet(integer: fileRow), byExtendingSelection: false)
        #expect(listView.startInlineRename() == true)
        let fileCell = try #require(listView.nameCellForTesting(at: fileRow, makeIfNecessary: true))
        let fileEditor = try #require(fileCell.nameField.currentEditor())
        let expectedStemLength = (fileName as NSString).deletingPathExtension.utf16.count
        #expect(fileEditor.selectedRange == NSRange(location: 0, length: expectedStemLength))

        // Folder: full name selected (including .v2)
        table.selectRowIndexes(IndexSet(integer: folderRow), byExtendingSelection: false)
        #expect(listView.startInlineRename() == true)
        let folderCell = try #require(listView.nameCellForTesting(at: folderRow, makeIfNecessary: true))
        let folderEditor = try #require(folderCell.nameField.currentEditor())
        #expect(folderEditor.selectedRange == NSRange(location: 0, length: (folderName as NSString).length))
    }

    @MainActor
    @Test("Inline rename resets cleanly on commit, cancel, reload, and cell reuse")
    func inlineRenameResetsOnCommitCancelReloadAndReuse() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let prevSettings = state.settings
        defer { state.updateSettings { $0 = prevSettings } }

        state.updateSettings { s in
            s.visibleListColumns = ["name", "size"]
            s.listColumnOrder = UserSettings.defaultListColumnOrder
            s.autoCloseListColumns = false
            s.autoFitNameColumnOnOpen = false
        }

        let longName =
            "Annual_Architecture_Review_Presentation_2026_Final_Approved_Version_For_Distribution.key"
        let entry = FileEntry(url: URL(fileURLWithPath: "/tmp/\(longName)"), name: longName, isDirectory: false)
        let (window, listView) = makeHostedListView(width: 320, height: 320, entries: [entry])
        _ = window

        var committedNames: [String] = []
        listView.onInlineRename = { _, newName in
            committedNames.append(newName)
        }

        let table = listView.tableViewForTesting
        let baseHeight = listView.rowHeightForTesting(at: 0)
        let dummyTextView = NSTextView()
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)

        // 1. Cancel with Esc restores single-line mode, original name, and baseHeight
        #expect(listView.startInlineRename() == true)
        let cell = try #require(listView.nameCellForTesting(at: 0, makeIfNecessary: true))
        #expect(listView.rowHeightForTesting(at: 0) > baseHeight)

        if let editor = cell.nameField.currentEditor() {
            editor.string = "UnsavedDraft.key"
        } else {
            cell.nameField.stringValue = "UnsavedDraft.key"
        }
        #expect(cell.control(cell.nameField, textView: dummyTextView, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        #expect(committedNames.isEmpty)
        #expect(cell.nameField.stringValue == longName)
        #expect(cell.nameField.isEditable == false)
        #expect(cell.nameField.maximumNumberOfLines == 1)
        #expect(cell.nameField.lineBreakMode == .byTruncatingMiddle)
        #expect(cell.nameField.cell?.wraps == false)
        #expect(cell.nameField.layer?.borderWidth == 0)
        #expect(listView.rowHeightForTesting(at: 0) == baseHeight)

        // 2. Commit with Return invokes callback and restores single-line mode and baseHeight
        #expect(listView.startInlineRename() == true)
        #expect(listView.rowHeightForTesting(at: 0) > baseHeight)
        if let editor = cell.nameField.currentEditor() {
            editor.string = "RenamedPresentation.key"
        } else {
            cell.nameField.stringValue = "RenamedPresentation.key"
        }
        #expect(cell.control(cell.nameField, textView: dummyTextView, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(committedNames == ["RenamedPresentation.key"])
        #expect(cell.nameField.isEditable == false)
        #expect(cell.nameField.maximumNumberOfLines == 1)
        #expect(cell.nameField.lineBreakMode == .byTruncatingMiddle)
        #expect(cell.nameField.cell?.wraps == false)
        #expect(listView.rowHeightForTesting(at: 0) == baseHeight)

        // 3. Reload mid-rename clears active rename height
        #expect(listView.startInlineRename() == true)
        #expect(listView.rowHeightForTesting(at: 0) > baseHeight)
        let refreshedEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/RefreshedFile.txt"),
            name: "RefreshedFile.txt",
            isDirectory: false
        )
        listView.setEntries([refreshedEntry], sortKey: .name, ascending: true)
        #expect(listView.rowHeightForTesting(at: 0) == baseHeight)

        // 4. prepareForReuse mid-rename restores single-line presentation and resets row height
        listView.setEntries([entry], sortKey: .name, ascending: true)
        listView.layoutSubtreeIfNeeded()
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        #expect(listView.startInlineRename() == true)
        let reusedCell = try #require(listView.nameCellForTesting(at: 0, makeIfNecessary: true))
        #expect(listView.rowHeightForTesting(at: 0) > baseHeight)

        reusedCell.prepareForReuse()
        #expect(reusedCell.nameField.isEditable == false)
        #expect(reusedCell.nameField.maximumNumberOfLines == 1)
        #expect(reusedCell.nameField.lineBreakMode == .byTruncatingMiddle)
        #expect(reusedCell.nameField.cell?.wraps == false)
        #expect(listView.rowHeightForTesting(at: 0) == baseHeight)
    }

    @MainActor
    @Test("Inline rename preserves snippet space on search result rows")
    func inlineRenamePreservesSnippetSpace() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let prevSettings = state.settings
        defer { state.updateSettings { $0 = prevSettings } }

        state.updateSettings { s in
            s.visibleListColumns = ["name", "size"]
            s.listColumnOrder = UserSettings.defaultListColumnOrder
            s.autoCloseListColumns = false
            s.autoFitNameColumnOnOpen = false
        }

        let longName =
            "Search_Result_Quarterly_Financial_Consolidation_Report_2026_Final_Appendix_Draft.pdf"
        let url = URL(fileURLWithPath: "/tmp/\(longName)")
        let entry = FileEntry(url: url, name: longName, isDirectory: false)
        let snippet = SearchContentSnippet(
            text: "Matched financial summary in section 4",
            matchRange: NSRange(location: 8, length: 9),
            matchedTerm: "financial"
        )
        let (window, listView) = makeHostedListView(
            width: 320,
            height: 320,
            entries: [entry],
            snippets: [url: snippet]
        )
        _ = window

        let table = listView.tableViewForTesting
        let snippetBaseHeight = listView.rowHeightForTesting(at: 0)
        let nonSnippetBaseHeight = state.settings.density.scaledListRowHeight(for: listView.typographyTier)
        #expect(snippetBaseHeight > nonSnippetBaseHeight)

        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        #expect(listView.startInlineRename() == true)

        let cell = try #require(listView.nameCellForTesting(at: 0, makeIfNecessary: true))
        #expect(cell.isSnippetVisibleForTesting == true)
        let renameHeight = listView.rowHeightForTesting(at: 0)
        #expect(renameHeight > snippetBaseHeight)

        let dummyTextView = NSTextView()
        #expect(cell.control(cell.nameField, textView: dummyTextView, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        #expect(listView.rowHeightForTesting(at: 0) == snippetBaseHeight)
    }
}
