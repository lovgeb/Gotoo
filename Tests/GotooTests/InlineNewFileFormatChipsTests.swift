import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("Inline New File Format Chips")
struct InlineNewFileFormatChipsTests {

    private func makeTempDir(_ prefix: String = "gotoo-inline-format-chips") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func makeTestWindow(contentView: NSView, width: CGFloat = 680, height: CGFloat = 420) -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.contentView = contentView
        contentView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        contentView.layoutSubtreeIfNeeded()
        win.makeKeyAndOrderFront(nil)
        return win
    }

    // MARK: - 1. NewFileFormatPreset pure helpers & UTF-16 stem ranges

    @Test("NewFileFormatPreset swaps trailing extensions, preserves stems, and matches custom extensions")
    func presetExtensionSwappingAndMatching() {
        #expect(NewFileFormatPreset.allCases == [.txt, .md, .rtf, .html, .json, .csv])
        #expect(NewFileFormatPreset.replacingExtension(in: "untitled.txt", with: .md) == "untitled.md")
        #expect(NewFileFormatPreset.replacingExtension(in: "release.v2.txt", with: .json) == "release.v2.json")
        #expect(NewFileFormatPreset.replacingExtension(in: "README", with: .md) == "README.md")
        #expect(NewFileFormatPreset.replacingExtension(in: "notes.", with: .csv) == "notes.csv")
        #expect(NewFileFormatPreset.replacingExtension(in: "   ", with: .html) == "untitled.html")
        #expect(NewFileFormatPreset.replacingExtension(in: "script.py", with: .txt) == "script.txt")

        #expect(NewFileFormatPreset.matching(fileName: "untitled.txt") == .txt)
        #expect(NewFileFormatPreset.matching(fileName: "DOC.MD") == .md)
        #expect(NewFileFormatPreset.matching(fileName: "notes.rtf") == .rtf)
        #expect(NewFileFormatPreset.matching(fileName: "index.html") == .html)
        #expect(NewFileFormatPreset.matching(fileName: "config.json") == .json)
        #expect(NewFileFormatPreset.matching(fileName: "table.csv") == .csv)
        #expect(NewFileFormatPreset.matching(fileName: "script.py") == nil)
        #expect(NewFileFormatPreset.matching(fileName: "Makefile") == nil)

        for preset in NewFileFormatPreset.allCases {
            #expect(preset.toolTip.contains(".\(preset.fileExtension)"))
            if preset == .rtf {
                let data = preset.emptyFileStarterData
                #expect(data != nil)
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                #expect(text.hasPrefix("{\\rtf1"))
            } else {
                #expect(preset.emptyFileStarterData == nil)
            }
        }
    }

    @Test("NewFileFormatPreset computes UTF-16 stem ranges accurately for emoji and CJK filenames")
    func utf16EmojiAndCJKStemSelectionRanges() {
        let emojiCJK = NewFileFormatPreset.applying(.md, to: "🚀项目笔记.txt")
        #expect(emojiCJK.fileName == "🚀项目笔记.md")
        // 🚀 is 2 UTF-16 code units + 4 CJK BMP code units = 6 UTF-16 code units.
        #expect(emojiCJK.stemRange == NSRange(location: 0, length: 6))

        let familyEmoji = NewFileFormatPreset.applying(.rtf, to: "👨‍👩‍👧‍👦日记.txt")
        #expect(familyEmoji.fileName == "👨‍👩‍👧‍👦日记.rtf")
        let expectedUTF16Len = ("👨‍👩‍👧‍👦日记" as NSString).length
        #expect(familyEmoji.stemRange == NSRange(location: 0, length: expectedUTF16Len))
        #expect(InlineRenameOverlayField.stemSelectionRange(for: familyEmoji.fileName, isDirectory: false) == familyEmoji.stemRange)
    }

    // MARK: - 2. Positioning & bottom-edge flip

    @MainActor
    @Test("InlineNewFileFormatBar places below anchor by default and flips above near bottom edge")
    func formatBarPlacementAndBottomFlip() {
        let container = NSRect(x: 0, y: 0, width: 640, height: 360)
        let barSize = NSSize(width: 320, height: InlineNewFileFormatBar.barHeight)

        let upperAnchor = NSRect(x: 48, y: 260, width: 180, height: 22)
        let belowFrame = InlineNewFileFormatBar.resolvedFrame(
            anchorRect: upperAnchor,
            containerBounds: container,
            barSize: barSize
        )
        #expect(belowFrame.maxY < upperAnchor.minY)
        #expect(belowFrame.minY >= container.minY + 6)
        #expect(belowFrame.minX == 48)

        let bottomAnchor = NSRect(x: 48, y: 12, width: 180, height: 22)
        let flippedFrame = InlineNewFileFormatBar.resolvedFrame(
            anchorRect: bottomAnchor,
            containerBounds: container,
            barSize: barSize
        )
        #expect(flippedFrame.minY > bottomAnchor.maxY)
        #expect(flippedFrame.maxY <= container.maxY - 6)

        let rightEdgeAnchor = NSRect(x: 520, y: 200, width: 110, height: 22)
        let clampedFrame = InlineNewFileFormatBar.resolvedFrame(
            anchorRect: rightEdgeAnchor,
            containerBounds: container,
            barSize: barSize
        )
        #expect(clampedFrame.maxX <= container.maxX - 6)
    }

    // MARK: - 3. Non-blurring chip clicks, custom extension typing, and Esc dismissal

    @MainActor
    @Test("Clicking format chips in FileBrowserView updates extension without firing controlTextDidEndEditing")
    func chipClickDoesNotBlurOrPrematurelyCommit() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-chip-click")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("untitled.txt")
        try Data().write(to: fileURL)
        let entry = FileService.makeEntry(for: fileURL)

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 680, height: 420))
        let win = makeTestWindow(contentView: browser)
        defer { win.orderOut(nil) }

        var committedRenames: [(FileEntry, String)] = []
        browser.onInlineRename = { renamedEntry, newName in
            committedRenames.append((renamedEntry, newName))
        }

        // Test in Icons view (uses InlineRenameOverlayField).
        browser.showMode(.icons, pushEntries: false)
        browser.iconsView.setEntries([entry])
        browser.iconsView.selectURLs([fileURL])
        browser.layoutSubtreeIfNeeded()

        // Regular rename keeps format bar hidden.
        #expect(browser.startInlineRename() == true)
        #expect(browser.inlineFormatBarForTesting.isHidden == true)
        if let regularField = browser.iconsView.activeRenameFieldForTesting {
            _ = regularField.control(regularField, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        }

        // New-file rename with format picker enabled shows the bar with .txt selected.
        #expect(browser.startInlineRename(showFormatPicker: true) == true)
        let bar = browser.inlineFormatBarForTesting
        #expect(bar.isHidden == false)
        #expect(bar.selectedPreset == .txt)

        let field = try #require(browser.iconsView.activeRenameFieldForTesting)
        #expect(field.isEditable == true)

        // Click Markdown chip: no premature commit, text swaps to .md, stem remains selected.
        bar.clickChipForTesting(.md)
        #expect(committedRenames.isEmpty)
        #expect(field.isEditable == true)
        #expect(field.stringValue == "untitled.md")
        #expect(bar.selectedPreset == .md)
        if let editor = field.currentEditor() {
            #expect(editor.selectedRange == NSRange(location: 0, length: "untitled".utf16.count))
        }

        // Typing a custom extension (.py) clears chip highlight without overriding user text.
        field.stringValue = "helper.py"
        field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        #expect(bar.selectedPreset == nil)
        #expect(field.stringValue == "helper.py")

        // Pressing Esc dismisses the bar without committing.
        _ = field.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        #expect(bar.isHidden == true)
        #expect(committedRenames.isEmpty)
    }

    @MainActor
    @Test("List view inline rename with format picker updates FileNameCellView without ending edit")
    func listViewFormatPickerUpdatesCellInPlace() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-list-chip-click")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("untitled.txt")
        try Data().write(to: fileURL)
        let entry = FileService.makeEntry(for: fileURL)

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 680, height: 420))
        let win = makeTestWindow(contentView: browser)
        defer { win.orderOut(nil) }

        var committed: [(FileEntry, String)] = []
        browser.onInlineRename = { e, name in
            committed.append((e, name))
        }

        browser.showMode(.list, pushEntries: false)
        browser.listView.setEntries([entry], sortKey: .name, ascending: true)
        browser.listView.selectURLs([fileURL])
        browser.layoutSubtreeIfNeeded()

        #expect(browser.startInlineRename(showFormatPicker: true) == true)
        let bar = browser.inlineFormatBarForTesting
        #expect(bar.isHidden == false)
        #expect(bar.selectedPreset == .txt)

        let cell = try #require(browser.listView.nameCellViewForTesting(at: 0))
        #expect(cell.nameField.isEditable == true)

        bar.clickChipForTesting(.json)
        #expect(committed.isEmpty)
        #expect(cell.nameField.isEditable == true)
        #expect(cell.nameField.stringValue == "untitled.json")
        #expect(bar.selectedPreset == .json)

        _ = cell.control(cell.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(bar.isHidden == true)
        #expect(committed.count == 1)
        #expect(committed.first?.1 == "untitled.json")
    }

    // MARK: - 4. MainWindowController newFile() RTF seeding & newFileFromTemplate() inline rename

    @MainActor
    @Test("MainWindowController.newFile() shows format chips, seeds empty RTF on commit, and keeps Esc undoable")
    func mainWindowControllerNewFileFormatPickerAndRTFSeeding() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-mwc-newfile")
        defer { try? FileManager.default.removeItem(at: dir) }

        let settingsURL = dir.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        let paneID = try #require(state.activePane?.id)
        controller.navigatePane(paneID, to: dir)
        try await Task.sleep(for: .milliseconds(80))

        controller.newFile()
        try await Task.sleep(for: .milliseconds(120))

        let browser = try #require(controller.workspaceGrid.paneView(for: paneID)?.browserView)
        let bar = browser.inlineFormatBarForTesting
        #expect(bar.isHidden == false)
        #expect(bar.selectedPreset == .txt)
        #expect(state.undoService.canUndo == true)

        // Switch to Rich Text (.rtf) and commit via Return.
        bar.clickChipForTesting(.rtf)
        let cell = try #require(browser.listView.nameCellViewForTesting(at: 0))
        #expect(cell.nameField.stringValue == "untitled.rtf")
        _ = cell.control(cell.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(bar.isHidden == true)

        let rtfURL = dir.appendingPathComponent("untitled.rtf")
        #expect(FileManager.default.fileExists(atPath: rtfURL.path))
        let rtfData = try Data(contentsOf: rtfURL)
        #expect(rtfData == NewFileFormatPreset.rtf.emptyFileStarterData)
    }

    @MainActor
    @Test("MainWindowController.newFileFromTemplate(id:) enters inline rename immediately without format chips")
    func newFileFromTemplateActivatesInlineRenameWithoutFormatBar() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-mwc-template")
        defer { try? FileManager.default.removeItem(at: dir) }

        let settingsURL = dir.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        let template = NewFileTemplate(
            name: "Swift Snippet",
            fileNamePattern: "Snippet.swift",
            defaultContent: "import Foundation\n"
        )
        state.updateSettings { settings in
            settings.newFileTemplates = [template]
        }

        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        let paneID = try #require(state.activePane?.id)
        controller.navigatePane(paneID, to: dir)
        try await Task.sleep(for: .milliseconds(80))

        controller.newFileFromTemplate(id: template.id)
        try await Task.sleep(for: .milliseconds(120))

        let browser = try #require(controller.workspaceGrid.paneView(for: paneID)?.browserView)
        #expect(browser.inlineFormatBarForTesting.isHidden == true)
        let cell = try #require(browser.listView.nameCellViewForTesting(at: 0))
        #expect(cell.nameField.isEditable == true)
        #expect(cell.nameField.stringValue == "Snippet.swift")
    }

    // MARK: - 5. Keyboard preset cycling, VoiceOver semantics, and TextScaleResponsive

    @MainActor
    @Test("Tab and Shift+Tab cycle format presets across List, Icons, and Columns views without ending edit")
    func keyboardPresetCyclingAcrossListIconsAndColumnsViews() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-format-bar-keyboard")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("untitled.txt")
        try Data().write(to: fileURL)
        let entry = FileService.makeEntry(for: fileURL)

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 680, height: 420))
        let win = makeTestWindow(contentView: browser)
        defer { win.orderOut(nil) }

        var committed: [(FileEntry, String)] = []
        browser.onInlineRename = { e, name in
            committed.append((e, name))
        }

        let bar = browser.inlineFormatBarForTesting

        // 1. List view
        browser.showMode(.list, pushEntries: false)
        browser.listView.setEntries([entry], sortKey: .name, ascending: true)
        browser.listView.selectURLs([fileURL])
        browser.layoutSubtreeIfNeeded()

        // Regular rename does not intercept Tab/Backtab.
        #expect(browser.startInlineRename() == true)
        #expect(bar.isHidden == true)
        let regularListCell = try #require(browser.listView.nameCellViewForTesting(at: 0))
        #expect(regularListCell.control(regularListCell.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertTab(_:))) == false)
        #expect(regularListCell.control(regularListCell.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertBacktab(_:))) == false)
        _ = regularListCell.control(regularListCell.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))

        // New-file rename cycles presets with wrap-around and handles custom extensions.
        #expect(browser.startInlineRename(showFormatPicker: true) == true)
        #expect(bar.isHidden == false)
        #expect(bar.selectedPreset == .txt)
        let listCell = try #require(browser.listView.nameCellViewForTesting(at: 0))

        #expect(listCell.control(listCell.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertTab(_:))) == true)
        #expect(listCell.nameField.isEditable == true)
        #expect(listCell.nameField.stringValue == "untitled.md")
        #expect(bar.selectedPreset == .md)

        #expect(listCell.control(listCell.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertBacktab(_:))) == true)
        #expect(listCell.nameField.stringValue == "untitled.txt")
        #expect(bar.selectedPreset == .txt)

        // Wrap backward from .txt to .csv, then forward from .csv to .txt.
        #expect(listCell.control(listCell.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertBacktab(_:))) == true)
        #expect(listCell.nameField.stringValue == "untitled.csv")
        #expect(bar.selectedPreset == .csv)

        #expect(listCell.control(listCell.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertTab(_:))) == true)
        #expect(listCell.nameField.stringValue == "untitled.txt")
        #expect(bar.selectedPreset == .txt)

        // Custom extension clears selectedPreset; Tab picks .txt, Shift+Tab picks .csv.
        listCell.nameField.stringValue = "script.py"
        listCell.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: listCell.nameField))
        #expect(bar.selectedPreset == nil)
        #expect(listCell.control(listCell.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertTab(_:))) == true)
        #expect(listCell.nameField.stringValue == "script.txt")
        #expect(bar.selectedPreset == .txt)

        listCell.nameField.stringValue = "script.py"
        listCell.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: listCell.nameField))
        #expect(bar.selectedPreset == nil)
        #expect(listCell.control(listCell.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertBacktab(_:))) == true)
        #expect(listCell.nameField.stringValue == "script.csv")
        #expect(bar.selectedPreset == .csv)
        #expect(committed.isEmpty)

        _ = listCell.control(listCell.nameField, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        #expect(bar.isHidden == true)

        // 2. Icons view
        browser.showMode(.icons, pushEntries: false)
        browser.iconsView.setEntries([entry])
        browser.iconsView.selectURLs([fileURL])
        browser.layoutSubtreeIfNeeded()

        #expect(browser.startInlineRename() == true)
        let regularIconsField = try #require(browser.iconsView.activeRenameFieldForTesting)
        #expect(regularIconsField.control(regularIconsField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertTab(_:))) == false)
        _ = regularIconsField.control(regularIconsField, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))

        #expect(browser.startInlineRename(showFormatPicker: true) == true)
        let iconsField = try #require(browser.iconsView.activeRenameFieldForTesting)
        #expect(iconsField.control(iconsField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertTab(_:))) == true)
        #expect(iconsField.isEditable == true)
        #expect(iconsField.stringValue == "untitled.md")
        #expect(bar.selectedPreset == .md)

        #expect(iconsField.control(iconsField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertBacktab(_:))) == true)
        #expect(iconsField.control(iconsField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertBacktab(_:))) == true)
        #expect(iconsField.stringValue == "untitled.csv")
        #expect(bar.selectedPreset == .csv)
        #expect(committed.isEmpty)

        _ = iconsField.control(iconsField, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        #expect(bar.isHidden == true)

        // 3. Columns view
        var columnsPane = PaneState(currentURL: dir, viewMode: .columns)
        columnsPane.entries = [entry]
        browser.update(pane: columnsPane)
        browser.selectURLs([fileURL])
        browser.layoutSubtreeIfNeeded()

        #expect(browser.startInlineRename(showFormatPicker: true) == true)
        let columnsField = try #require(browser.columnsView.activeRenameFieldForTesting)
        #expect(columnsField.control(columnsField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertTab(_:))) == true)
        #expect(columnsField.isEditable == true)
        #expect(columnsField.stringValue == "untitled.md")
        #expect(bar.selectedPreset == .md)

        #expect(columnsField.control(columnsField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertBacktab(_:))) == true)
        #expect(columnsField.stringValue == "untitled.txt")
        #expect(bar.selectedPreset == .txt)
        #expect(committed.isEmpty)

        _ = columnsField.control(columnsField, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        #expect(bar.isHidden == true)
    }

    @MainActor
    @Test("InlineNewFileFormatBar exposes radioGroup semantics and chip accessibilityPerformPress updates extension without committing")
    func voiceOverRadioGroupSemanticsAndChipAccessibilityPerformPress() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-format-bar-voiceover")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("untitled.txt")
        try Data().write(to: fileURL)
        let entry = FileService.makeEntry(for: fileURL)

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 680, height: 420))
        let win = makeTestWindow(contentView: browser)
        defer { win.orderOut(nil) }

        var committed: [(FileEntry, String)] = []
        browser.onInlineRename = { e, name in
            committed.append((e, name))
        }

        browser.showMode(.icons, pushEntries: false)
        browser.iconsView.setEntries([entry])
        browser.iconsView.selectURLs([fileURL])
        browser.layoutSubtreeIfNeeded()

        #expect(browser.startInlineRename(showFormatPicker: true) == true)
        let bar = browser.inlineFormatBarForTesting
        let field = try #require(browser.iconsView.activeRenameFieldForTesting)

        #expect(bar.isAccessibilityElement() == true)
        #expect(bar.accessibilityRole() == .radioGroup)
        let barLabel = try #require(bar.accessibilityLabel())
        #expect(!barLabel.isEmpty)
        #expect((bar.accessibilityValue() as? String) == NewFileFormatPreset.txt.localizedTitle)

        let children = try #require(bar.accessibilityChildren())
        #expect(children.count == NewFileFormatPreset.allCases.count)

        let htmlChip = try #require(bar.chipViewForTesting(.html))
        #expect(htmlChip.accessibilityRole() == .radioButton)
        #expect(htmlChip.acceptsFirstResponder == false)
        #expect(htmlChip.refusesFirstResponder == true)

        #expect(htmlChip.accessibilityPerformPress() == true)
        #expect(committed.isEmpty)
        #expect(field.isEditable == true)
        #expect(field.stringValue == "untitled.html")
        #expect(bar.selectedPreset == .html)
        #expect((bar.accessibilityValue() as? String) == NewFileFormatPreset.html.localizedTitle)
        #expect((htmlChip.accessibilityValue() as? Int) == 1)
    }

    @MainActor
    @Test("InlineNewFileFormatBar conforms to TextScaleResponsive and scales bar and chip heights cleanly at 150% and 200%")
    func textScaleResponsiveScalesBarAndChipsWithoutVerticalClipping() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }

        let dir = try makeTempDir("gotoo-format-bar-scale")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("untitled.txt")
        try Data().write(to: fileURL)
        let entry = FileService.makeEntry(for: fileURL)

        AppState.shared.applyTextScale(1.0)
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 680, height: 420))
        let win = makeTestWindow(contentView: browser)
        defer { win.orderOut(nil) }

        browser.showMode(.list, pushEntries: false)
        browser.listView.setEntries([entry], sortKey: .name, ascending: true)
        browser.listView.selectURLs([fileURL])
        browser.layoutSubtreeIfNeeded()

        #expect(browser.startInlineRename(showFormatPicker: true) == true)
        let bar = browser.inlineFormatBarForTesting
        let isResponsive = (bar as AnyObject) is any TextScaleResponsive
        #expect(isResponsive)

        let size100 = bar.preferredSize
        let chipHeight100 = try #require(bar.chipFramesForTesting.first?.height)
        #expect(size100.height == InlineNewFileFormatBar.barHeight)
        #expect(chipHeight100 == InlineNewFileFormatBar.chipHeight)

        // Scale to 150%
        AppState.shared.applyTextScale(1.5)
        DesignTokens.refreshFonts(in: browser)
        browser.layoutSubtreeIfNeeded()

        let size150 = bar.preferredSize
        let chipHeight150 = try #require(bar.chipFramesForTesting.first?.height)
        let font150 = DesignTokens.fontMedium(DesignTokens.typography(for: .standard).listMetaSize)
        let lineHeight150 = ceil(font150.ascender - font150.descender)
        #expect(size150.height > size100.height)
        #expect(bar.frame.height == size150.height)
        #expect(chipHeight150 > chipHeight100)
        #expect(chipHeight150 >= lineHeight150 + 8)
        #expect(chipHeight150 <= bar.bounds.height)

        // Scale to 200%
        AppState.shared.applyTextScale(2.0)
        DesignTokens.refreshFonts(in: browser)
        browser.layoutSubtreeIfNeeded()

        let size200 = bar.preferredSize
        let chipHeight200 = try #require(bar.chipFramesForTesting.first?.height)
        let font200 = DesignTokens.fontMedium(DesignTokens.typography(for: .standard).listMetaSize)
        let lineHeight200 = ceil(font200.ascender - font200.descender)
        #expect(size200.height > size150.height)
        #expect(bar.frame.height == size200.height)
        #expect(chipHeight200 > chipHeight150)
        #expect(chipHeight200 >= lineHeight200 + 8)
        #expect(chipHeight200 <= bar.bounds.height)

        // Narrow pane clamping preserves vertical chip height without collapsing text.
        let narrowFrame = InlineNewFileFormatBar.resolvedFrame(
            anchorRect: NSRect(x: 20, y: 200, width: 160, height: 24),
            containerBounds: NSRect(x: 0, y: 0, width: 240, height: 320),
            barSize: size200
        )
        bar.frame = narrowFrame
        bar.layoutSubtreeIfNeeded()
        #expect(bar.frame.width <= 240)
        for chipFrame in bar.chipFramesForTesting {
            #expect(chipFrame.height == chipHeight200)
            #expect(chipFrame.minY >= 0)
            #expect(chipFrame.maxY <= bar.bounds.height)
        }
    }
}
