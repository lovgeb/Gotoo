import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Recovery Parity: Composite Undo, Finder Put Back & Cut Safety")
struct RecoveryParityTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-recovery-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Trash Context Menu & AppDelegate Put Back Validation

    @MainActor
    @Test("FileContextMenu hides Move to Trash and shows Put Back, Delete Immediately, and Empty Trash in Trash")
    func fileContextMenuTrashSelectionShowsPutBack() {
        let trashDir = FileService.defaultTrashURL()
        let trashedEntry = FileEntry(url: trashDir.appendingPathComponent("sample.txt"), isDirectory: false)

        let menu = FileContextMenu().buildMenu(
            for: [trashedEntry],
            directory: trashDir,
            hasClipboard: false,
            hasOtherPane: false
        )
        let titles = menu.items.map(\.title)
        let putBackTitle = GotooL10n.text("contextMenu.putBack", defaultValue: "Put Back")
        let deleteImmediatelyTitle = GotooL10n.text("contextMenu.deleteImmediately", defaultValue: "Delete Immediately…")
        let emptyTrashTitle = GotooL10n.text("contextMenu.emptyTrash", defaultValue: "Empty Trash…")
        let moveToTrashTitle = GotooL10n.text("contextMenu.moveToTrash", defaultValue: "Move to Trash")
        #expect(titles.contains(putBackTitle))
        #expect(titles.contains(deleteImmediatelyTitle))
        #expect(titles.contains(emptyTrashTitle))
        #expect(!titles.contains(moveToTrashTitle))

        let normalDir = FileManager.default.temporaryDirectory
        let normalEntry = FileEntry(url: normalDir.appendingPathComponent("normal.txt"), isDirectory: false)
        let normalMenu = FileContextMenu().buildMenu(
            for: [normalEntry],
            directory: normalDir,
            hasClipboard: false,
            hasOtherPane: false
        )
        let normalTitles = normalMenu.items.map(\.title)
        #expect(normalTitles.contains(moveToTrashTitle))
        #expect(normalTitles.contains(deleteImmediatelyTitle))
        #expect(!normalTitles.contains(putBackTitle))
    }

    @MainActor
    @Test("AppDelegate validates Put Back menu item only when Trash entries are selected")
    func appDelegateValidatesPutBackOnlyInTrash() {
        _ = NSApplication.shared
        let delegate = AppDelegate()
        let mainMenu = delegate.buildMainMenuForTesting()
        let editMenu = mainMenu.items.compactMap(\.submenu).first {
            $0.title == GotooL10n.text("menu.edit", defaultValue: "Edit")
        }
        let putBackItem = editMenu?.items.first {
            $0.title == GotooL10n.text("menu.edit.putBack", defaultValue: "Put Back")
        }
        #expect(putBackItem != nil)

        let savedTabs = AppState.shared.tabs
        let savedActiveTabID = AppState.shared.activeTabID
        defer {
            while AppState.shared.tabs.count > 1, let last = AppState.shared.tabs.last {
                AppState.shared.closeTab(id: last.id, force: true)
            }
            if let first = savedTabs.first, let active = AppState.shared.activeTab {
                AppState.shared.updatePane(id: active.panes[0].id) {
                    $0.currentURL = first.panes[0].currentURL
                    $0.entries = []
                    $0.selection = []
                }
            }
            if let savedActiveTabID {
                AppState.shared.selectTab(id: savedActiveTabID)
            }
        }

        guard let item = putBackItem else { return }
        let trashDir = FileService.defaultTrashURL()
        let trashEntry = FileEntry(url: trashDir.appendingPathComponent("trashed.txt"), isDirectory: false)
        let normalEntry = FileEntry(url: FileManager.default.temporaryDirectory.appendingPathComponent("regular.txt"), isDirectory: false)

        let tab = AppState.shared.addTab(url: trashDir, layout: .single, activate: true)
        let paneID = tab.activePaneID

        // Empty selection in Trash -> disabled
        AppState.shared.updatePane(id: paneID) {
            $0.entries = [trashEntry]
            $0.selection = []
        }
        #expect(delegate.validateMenuItem(item) == false)

        // Selected entry in Trash -> enabled
        AppState.shared.updatePane(id: paneID) {
            $0.entries = [trashEntry]
            $0.selection = [trashEntry.url]
        }
        #expect(delegate.validateMenuItem(item) == true)

        // Selected entry outside Trash -> disabled
        AppState.shared.updatePane(id: paneID) {
            $0.currentURL = FileManager.default.temporaryDirectory
            $0.entries = [normalEntry]
            $0.selection = [normalEntry.url]
        }
        #expect(delegate.validateMenuItem(item) == false)
    }

    // MARK: - 2. FileService.putBackTrashItems (Journal & Finder Fallback)

    @Test("FileService.putBackTrashItems restores journal items across restarts and invokes Finder fallback for external items")
    func putBackTrashItemsJournalAndFallback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockTrash = dir.appendingPathComponent("MockTrash", isDirectory: true)
        let originalDir = dir.appendingPathComponent("Original", isDirectory: true)
        try FileManager.default.createDirectory(at: mockTrash, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: originalDir, withIntermediateDirectories: true)

        let dbURL = dir.appendingPathComponent("putback.sqlite")
        let db1 = try SQLiteDatabase(url: dbURL)
        let journal1 = TransactionJournal(database: db1)

        let originalFile = originalDir.appendingPathComponent("doc.txt")
        let trashedFile = mockTrash.appendingPathComponent("doc.txt")
        try Data("from-gotoo".utf8).write(to: trashedFile)

        let externalTrashed = mockTrash.appendingPathComponent("from-finder.txt")
        try Data("from-finder".utf8).write(to: externalTrashed)

        _ = try journal1.recordTransaction(
            origin: "manual",
            title: "移到废纸篓 1 项",
            ops: [
                TransactionOpRecord(
                    txID: UUID(),
                    seq: 0,
                    kind: .moveToTrash,
                    srcPath: originalFile.path,
                    dstPath: nil,
                    trashedPath: trashedFile.path
                )
            ]
        )

        // Reopen journal to simulate app restart
        let db2 = try SQLiteDatabase(url: dbURL)
        let journal2 = TransactionJournal(database: db2)

        var fallbackVisited: [URL] = []
        let result = FileService.putBackTrashItems(
            [trashedFile, externalTrashed],
            journal: journal2,
            conflictPolicy: .keepBoth,
            finderFallback: { url in
                fallbackVisited.append(url)
                return .restored
            }
        )

        #expect(result.restoredPairs.count == 1)
        #expect(result.restoredPairs[0].to.standardizedFileURL.path == originalFile.standardizedFileURL.path)
        #expect(FileManager.default.fileExists(atPath: originalFile.path))
        #expect(!FileManager.default.fileExists(atPath: trashedFile.path))
        #expect(try String(contentsOf: originalFile, encoding: .utf8) == "from-gotoo")
        #expect(fallbackVisited == [externalTrashed])
        #expect(result.finderRestoredURLs == [externalTrashed])
        #expect(result.automationDenied == false)
        #expect(result.failures.isEmpty)
    }

    @Test("FileService.putBackTrashItems handles denied Automation permission and conflict policies cleanly")
    func putBackTrashItemsAutomationDeniedAndConflicts() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockTrash = dir.appendingPathComponent("MockTrash", isDirectory: true)
        let originalDir = dir.appendingPathComponent("Original", isDirectory: true)
        try FileManager.default.createDirectory(at: mockTrash, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: originalDir, withIntermediateDirectories: true)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("conflict.sqlite"))
        let journal = TransactionJournal(database: db)

        let existingFile = originalDir.appendingPathComponent("conflict.txt")
        try Data("existing".utf8).write(to: existingFile)

        let trashedConflict = mockTrash.appendingPathComponent("conflict.txt")
        try Data("restored".utf8).write(to: trashedConflict)

        _ = try journal.recordTransaction(
            origin: "manual",
            title: "trash conflict",
            ops: [
                TransactionOpRecord(
                    txID: UUID(),
                    seq: 0,
                    kind: .moveToTrash,
                    srcPath: existingFile.path,
                    dstPath: nil,
                    trashedPath: trashedConflict.path
                )
            ]
        )

        // Skip policy preserves both existing and trashed files
        let skipped = FileService.putBackTrashItems([trashedConflict], journal: journal, conflictPolicy: .skip)
        #expect(skipped.skippedURLs == [trashedConflict])
        #expect(FileManager.default.fileExists(atPath: trashedConflict.path))
        #expect(try String(contentsOf: existingFile, encoding: .utf8) == "existing")

        // KeepBoth restores to unique name
        let keptBoth = FileService.putBackTrashItems([trashedConflict], journal: journal, conflictPolicy: .keepBoth)
        #expect(keptBoth.restoredPairs.count == 1)
        let restoredTarget = keptBoth.restoredPairs[0].to
        #expect(restoredTarget.standardizedFileURL.path != existingFile.standardizedFileURL.path)
        #expect(try String(contentsOf: restoredTarget, encoding: .utf8) == "restored")

        // Automation denied status propagates cleanly
        let external = mockTrash.appendingPathComponent("external.txt")
        try Data("ext".utf8).write(to: external)
        let denied = FileService.putBackTrashItems([external], journal: journal, finderFallback: { _ in .automationDenied })
        #expect(denied.automationDenied == true)
        #expect(denied.totalRestoredCount == 0)
    }

    // MARK: - 3. Composite Undo, Wrapper Folder Guard & Tag Undo

    @Test("UndoService composite undo removes empty or .DS_Store-only wrapper folder, preserves non-empty folder, and supports redo")
    func undoServiceCompositeWrapperFolderBehavior() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("a.txt")
        try Data("A".utf8).write(to: fileA)

        guard
            case .success(let res) = FileService.newFolderWithSelectionMoving(
                [FileService.makeEntry(for: fileA)],
                in: dir,
                folderName: "Wrapper"
            )
        else {
            Issue.record("newFolderWithSelectionMoving failed")
            return
        }
        // Add .DS_Store inside wrapper folder — undo should still remove it
        try Data("ds".utf8).write(to: res.folder.appendingPathComponent(".DS_Store"))

        let undo = UndoService()
        let label = "用所选项目新建文件夹 Wrapper"
        undo.record(
            .composite(
                [
                    .createdCopies([res.folder], label: label),
                    .moves(res.moved, label: label),
                ],
                label: label
            )
        )

        if case .failure(let err) = undo.undo() {
            Issue.record("Composite undo failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: fileA.path))
        #expect(!FileManager.default.fileExists(atPath: res.folder.path))

        if case .failure(let err) = undo.redo() {
            Issue.record("Composite redo failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: res.folder.appendingPathComponent("a.txt").path))
        #expect(!FileManager.default.fileExists(atPath: fileA.path))

        // Add a user file inside wrapper folder; next undo must restore a.txt but preserve Wrapper
        let userAdded = res.folder.appendingPathComponent("extra.txt")
        try Data("keep-me".utf8).write(to: userAdded)
        if case .failure(let err) = undo.undo() {
            Issue.record("Second composite undo failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: fileA.path))
        #expect(FileManager.default.fileExists(atPath: res.folder.path))
        #expect(FileManager.default.fileExists(atPath: userAdded.path))
    }

    @Test("UndoService composite rolls back completed sub-steps atomically on partial failure")
    func undoServiceCompositeAtomicRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("a.txt")
        let movedA = dir.appendingPathComponent("moved-a.txt")
        try Data("A".utf8).write(to: movedA)

        let missingCurrent = dir.appendingPathComponent("does-not-exist.txt")
        let missingOrig = dir.appendingPathComponent("orig-missing.txt")

        let undo = UndoService()
        // Reversed execution order: step 1 (moves movedA -> fileA) succeeds, then step 0 (moves missingCurrent -> missingOrig) fails.
        undo.record(
            .composite(
                [
                    .moves([(from: missingOrig, to: missingCurrent)], label: "missing"),
                    .moves([(from: fileA, to: movedA)], label: "valid"),
                ],
                label: "atomic test"
            )
        )

        let undoResult = undo.undo()
        if case .success = undoResult {
            Issue.record("Expected composite undo to fail when a sub-step fails")
            return
        }
        // Step 1 must have been rolled back so movedA is back at movedA and fileA does not exist
        #expect(FileManager.default.fileExists(atPath: movedA.path))
        #expect(!FileManager.default.fileExists(atPath: fileA.path))
        #expect(undo.canUndo == true)
        #expect(undo.canRedo == false)
    }

    @Test("UndoService tagChanges undoes, redoes, and mirrors updateFinderTags into TransactionJournal")
    func undoServiceTagChangesAndJournalMirror() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("tagged.txt")
        try Data("tag-body".utf8).write(to: file)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("tags.sqlite"))
        let journal = TransactionJournal(database: db)
        let undo = UndoService(journal: journal)

        _ = FileService.setFinderTags(["红色"], for: [file])
        undo.record(.tagChanges([(url: file, previous: [], updated: ["红色"])], label: "添加标签「红色」"))

        let txs = try journal.listTransactions(limit: 5)
        #expect(txs.first?.operations.first?.kind == .updateFinderTags)

        if case .failure(let err) = undo.undo() {
            Issue.record("Tag undo failed: \(err.message)")
            return
        }
        let tagsAfterUndo = (try? file.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
        #expect(tagsAfterUndo.isEmpty)

        if case .failure(let err) = undo.redo() {
            Issue.record("Tag redo failed: \(err.message)")
            return
        }
        let tagsAfterRedo = (try? file.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
        #expect(tagsAfterRedo == ["红色"])
    }

    @Test("UndoService reverses mergeFolders and flattenFolders atomically with redo")
    func undoRedoMergeAndFlattenFolders() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let f1 = dir.appendingPathComponent("F1", isDirectory: true)
        let f2 = dir.appendingPathComponent("F2", isDirectory: true)
        try FileManager.default.createDirectory(at: f1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: f2, withIntermediateDirectories: true)
        let a = f1.appendingPathComponent("a.txt")
        let b = f2.appendingPathComponent("b.txt")
        try Data("A".utf8).write(to: a)
        try Data("B".utf8).write(to: b)

        let undo = UndoService()

        // Merge F2 into F1 (removeSources: true moves F2 to Trash)
        guard case .success(let mergeRes) = FileService.mergeFolders([FileService.makeEntry(for: f2)], into: f1, removeSources: true) else {
            Issue.record("mergeFolders failed")
            return
        }
        #expect(mergeRes.moved.count == 1)
        #expect(mergeRes.trashedFolders.count == 1)
        #expect(!FileManager.default.fileExists(atPath: f2.path))
        #expect(FileManager.default.fileExists(atPath: f1.appendingPathComponent("b.txt").path))

        undo.record(
            .composite(
                [
                    .moves(mergeRes.moved, label: "合并"),
                    .trashed(mergeRes.trashedFolders, label: "合并"),
                ],
                label: "合并"
            )
        )

        if case .failure(let err) = undo.undo() {
            Issue.record("Merge undo failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: f2.path))
        #expect(FileManager.default.fileExists(atPath: b.path))
        #expect(!FileManager.default.fileExists(atPath: f1.appendingPathComponent("b.txt").path))

        if case .failure(let err) = undo.redo() {
            Issue.record("Merge redo failed: \(err.message)")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: f2.path))
        #expect(FileManager.default.fileExists(atPath: f1.appendingPathComponent("b.txt").path))

        // Flatten F1 (with nested subfolder)
        let nestedDir = f1.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let nestedFile = nestedDir.appendingPathComponent("c.txt")
        try Data("C".utf8).write(to: nestedFile)

        guard case .success(let flatRes) = FileService.flattenFolders([FileService.makeEntry(for: f1)]) else {
            Issue.record("flattenFolders failed")
            return
        }
        #expect(flatRes.moved.count == 3)
        #expect(flatRes.trashedFolders.count == 1)
        #expect(!FileManager.default.fileExists(atPath: f1.path))

        undo.record(
            .composite(
                [
                    .moves(flatRes.moved, label: "解散"),
                    .trashed(flatRes.trashedFolders, label: "解散"),
                ],
                label: "解散"
            )
        )

        if case .failure(let err) = undo.undo() {
            Issue.record("Flatten undo failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: f1.path))
        #expect(FileManager.default.fileExists(atPath: nestedFile.path))

        if case .failure(let err) = undo.redo() {
            Issue.record("Flatten redo failed: \(err.message)")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: f1.path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("c.txt").path))
    }

    // MARK: - 4. TaskQueue Compress & Extract Completion Emission

    @MainActor
    @Test("TaskQueue emits onTransferCompleted with output URLs for compress and extract tasks")
    func taskQueueEmitsCompletionForCompressAndExtract() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcFile = dir.appendingPathComponent("note.txt")
        try Data("hello-archive".utf8).write(to: srcFile)

        let queue = TaskQueue()
        var completedEvents: [(TaskQueue.Kind, [(from: URL, to: URL)])] = []
        queue.onTransferCompleted = { kind, pairs in
            completedEvents.append((kind, pairs))
        }

        let compressTask = queue.enqueue([FileService.makeEntry(for: srcFile)], kind: .compress, destination: dir, archiveFormat: .zip, archiveName: "bundle")
        let compressDeadline = Date().addingTimeInterval(5.0)
        while compressTask.state.isActive && Date() < compressDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(completedEvents.count == 1)
        #expect(completedEvents[0].0 == .compress)
        let archiveURL = completedEvents[0].1[0].to
        #expect(FileManager.default.fileExists(atPath: archiveURL.path))

        let extractTask = queue.enqueue([FileService.makeEntry(for: archiveURL)], kind: .extract, destination: dir)
        let extractDeadline = Date().addingTimeInterval(5.0)
        while extractTask.state.isActive && Date() < extractDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(completedEvents.count == 2)
        #expect(completedEvents[1].0 == .extract)
        let extractedDir = completedEvents[1].1[0].to
        #expect(FileManager.default.fileExists(atPath: extractedDir.path))
    }

    // MARK: - 5. Cut State Preservation on Move Failure

    @MainActor
    @Test("ClipboardService preserves cut paths and pasteboard when move task fails during pasteHere")
    func pasteHerePreservesCutOnMoveFailure() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let savedSettings = AppState.shared.settings
        let savedTabs = AppState.shared.tabs
        let savedActiveTabID = AppState.shared.activeTabID
        defer {
            AppState.shared.clipboardService.cancelCut()
            AppState.shared.replaceSettings(savedSettings)
            SettingsStore.save(savedSettings)
            while AppState.shared.tabs.count > 1, let last = AppState.shared.tabs.last {
                AppState.shared.closeTab(id: last.id, force: true)
            }
            if let first = savedTabs.first, let active = AppState.shared.activeTab {
                AppState.shared.updatePane(id: active.panes[0].id) { $0.currentURL = first.panes[0].currentURL }
            }
            if let savedActiveTabID {
                AppState.shared.selectTab(id: savedActiveTabID)
            }
        }

        let parentFolder = dir.appendingPathComponent("ParentFolder", isDirectory: true)
        let childFolder = parentFolder.appendingPathComponent("ChildFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: childFolder, withIntermediateDirectories: true)

        var settings = AppState.shared.settings
        settings.defaultConflictPolicy = .keepBoth
        AppState.shared.replaceSettings(settings)

        let controller = MainWindowController()
        defer { controller.window?.close() }
        _ = AppState.shared.addTab(url: childFolder, layout: .single, activate: true)
        controller.navigate(to: childFolder)
        await controller.waitForPendingDirectoryLoads()

        // Cutting ParentFolder and pasting into its own ChildFolder causes the move task to fail
        AppState.shared.clipboardService.cut([parentFolder])
        let expectedCut = AppState.shared.clipboardService.activeCutPaths
        #expect(expectedCut == [parentFolder.standardizedFileURL.path])

        controller.pasteHere(forceMove: false)

        let deadline = Date().addingTimeInterval(3.0)
        while TaskQueue.shared.activeCount > 0 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }

        // Because the move failed, cut state and pasteboard must remain intact
        #expect(AppState.shared.clipboardService.mode == .cut)
        #expect(AppState.shared.clipboardService.activeCutPaths == expectedCut)
    }

    // MARK: - 6. Finder Put Back AppleScript Injection Hardening

    @Test("buildFinderPutBackAppleScript rejects control characters and escapes quotes and backslashes")
    func finderPutBackAppleScriptSanitization() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(FileService.buildFinderPutBackAppleScript(for: URL(fileURLWithPath: "/tmp/bad\nline.txt")) == nil)
        #expect(FileService.buildFinderPutBackAppleScript(for: URL(fileURLWithPath: "/tmp/bad\rreturn.txt")) == nil)
        #expect(FileService.buildFinderPutBackAppleScript(for: URL(fileURLWithPath: "/tmp/bad\0nul.txt")) == nil)
        #expect(FileService.buildFinderPutBackAppleScript(for: URL(fileURLWithPath: "/tmp/bad\u{007F}del.txt")) == nil)
        #expect(FileService.buildFinderPutBackAppleScript(for: URL(fileURLWithPath: "/tmp/bad\u{2028}sep.txt")) == nil)

        let specialURL = URL(fileURLWithPath: "/tmp/a\"b\\c.txt")
        let script = try #require(FileService.buildFinderPutBackAppleScript(for: specialURL))
        #expect(script.contains("POSIX file \"/tmp/a\\\"b\\\\c.txt\" as alias"))

        let existingEvil = dir.appendingPathComponent("evil\nline.txt")
        try Data("x".utf8).write(to: existingEvil)
        let putBackRes = FileService.putBackTrashItems([existingEvil], journal: nil)
        #expect(putBackRes.failures.count == 1)
        #expect(
            putBackRes.failures[0].contains(
                GotooL10n.text(
                    "fileOp.error.putBackControlChars",
                    defaultValue: "Path contains unsupported control characters and cannot be put back via Finder"
                )
            )
        )
    }

    // MARK: - 7. Next-Item Selection After Local Trash

    @MainActor
    @Test("nextSelectionAfterRemoving picks next item, previous item at end, handles multi-select, and clears empty remainder")
    func nextSelectionAfterTrashCases() {
        let dir = URL(fileURLWithPath: "/tmp/gotoo-next-sel", isDirectory: true)
        let a = FileEntry(url: dir.appendingPathComponent("a.txt"), isDirectory: false)
        let b = FileEntry(url: dir.appendingPathComponent("b.txt"), isDirectory: false)
        let c = FileEntry(url: dir.appendingPathComponent("c.txt"), isDirectory: false)
        let d = FileEntry(url: dir.appendingPathComponent("d.txt"), isDirectory: false)
        let entries = [a, b, c, d]

        // Middle row -> selects immediately following row
        #expect(MainWindowController.nextSelectionAfterRemoving([b.url], from: entries) == c.url)

        // First row -> selects second row
        #expect(MainWindowController.nextSelectionAfterRemoving([a.url], from: entries) == b.url)

        // Last row -> falls back to previous remaining row
        #expect(MainWindowController.nextSelectionAfterRemoving([d.url], from: entries) == c.url)

        // Contiguous multi-select in middle -> selects first remaining after range
        #expect(MainWindowController.nextSelectionAfterRemoving([b.url, c.url], from: entries) == d.url)

        // Non-contiguous multi-select -> selects first remaining at or after first trashed index
        #expect(MainWindowController.nextSelectionAfterRemoving([b.url, d.url], from: entries) == c.url)

        // Multi-select at end -> falls back to nearest preceding remaining item
        #expect(MainWindowController.nextSelectionAfterRemoving([c.url, d.url], from: entries) == b.url)

        // All items removed -> nil (clear selection cleanly)
        #expect(MainWindowController.nextSelectionAfterRemoving([a.url, b.url, c.url, d.url], from: entries) == nil)

        // Empty inputs -> nil
        #expect(MainWindowController.nextSelectionAfterRemoving([], from: entries) == nil)
        #expect(MainWindowController.nextSelectionAfterRemoving([a.url], from: []) == nil)
    }

    // MARK: - 8. Trash Failure Diagnosis, Unlock-and-Retry & Finder Fallback

    @Test("classifyTrashFailure identifies locked items, read-only folders, security blocks, and other errors")
    func classifyTrashFailureReasons() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Locked item -> .locked
        let lockedFile = dir.appendingPathComponent("locked.txt")
        try Data("locked".utf8).write(to: lockedFile)
        _ = FileService.setLocked(true, for: [lockedFile])
        defer { _ = FileService.setLocked(false, for: [lockedFile]) }
        let eperm = NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EPERM.rawValue))
        #expect(FileService.classifyTrashFailure(for: lockedFile, error: eperm) == .locked)

        // 2. Read-only parent folder -> .readOnlyFolder
        let readOnlyDir = dir.appendingPathComponent("ReadOnly", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        let insideReadOnly = readOnlyDir.appendingPathComponent("file.txt")
        try Data("ro".utf8).write(to: insideReadOnly)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path)
        }
        let eacces = NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EACCES.rawValue))
        #expect(FileService.classifyTrashFailure(for: insideReadOnly, error: eacces) == .readOnlyFolder)

        // 3. Unlocked item in writable folder with EPERM / EACCES / fileWriteNoPermission -> .securityBlocked
        let normalFile = dir.appendingPathComponent("blocked.txt")
        try Data("ok".utf8).write(to: normalFile)
        #expect(FileService.classifyTrashFailure(for: normalFile, error: eperm) == .securityBlocked)
        #expect(FileService.classifyTrashFailure(for: normalFile, error: eacces) == .securityBlocked)
        let cocoaNoPerm = NSError(
            domain: NSCocoaErrorDomain,
            code: CocoaError.fileWriteNoPermission.rawValue,
            userInfo: [NSUnderlyingErrorKey: eperm]
        )
        #expect(FileService.classifyTrashFailure(for: normalFile, error: cocoaNoPerm) == .securityBlocked)

        // 4. Read-only volume error -> .readOnlyFolder
        let cocoaReadOnlyVol = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteVolumeReadOnly.rawValue)
        #expect(FileService.classifyTrashFailure(for: normalFile, error: cocoaReadOnlyVol) == .readOnlyFolder)

        // 5. Other error (e.g. ENOENT) -> .other
        let enoent = NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ENOENT.rawValue))
        #expect(FileService.classifyTrashFailure(for: normalFile, error: enoent) == .other)
    }

    @Test("Unlocking a locked file allows Move to Trash retry to succeed cleanly")
    func unlockAndRetryTrashSucceeds() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let lockedFile = dir.appendingPathComponent("unlock-me.txt")
        try Data("hello".utf8).write(to: lockedFile)
        let lockResult = FileService.setLocked(true, for: [lockedFile])
        if case .failure = lockResult {
            Issue.record("Failed to lock temporary test file")
            return
        }
        defer {
            _ = FileService.setLocked(false, for: [lockedFile])
        }

        #expect(FileService.isLocked(at: lockedFile) == true)

        let unlockResult = FileService.setLocked(false, for: [lockedFile])
        if case .failure(let err) = unlockResult {
            Issue.record("Failed to unlock temporary test file: \(err.message)")
            return
        }
        #expect(FileService.isLocked(at: lockedFile) == false)

        let retryResult = FileService.trashURLsReturningPartialResult([lockedFile])
        defer {
            for pair in retryResult.trashed {
                try? FileManager.default.removeItem(at: pair.trashed)
            }
        }
        #expect(retryResult.failures.isEmpty)
        #expect(retryResult.trashed.count == 1)
        #expect(!FileManager.default.fileExists(atPath: lockedFile.path))
    }

    @Test("buildFinderTrashAppleScript rejects control characters, escapes quotes/backslashes, and handles Automation denial")
    func finderTrashAppleScriptAndAutomationDenial() throws {
        #expect(FileService.buildFinderTrashAppleScript(for: []) == nil)
        #expect(FileService.buildFinderTrashAppleScript(for: [URL(fileURLWithPath: "/tmp/bad\nline.txt")]) == nil)
        #expect(FileService.buildFinderTrashAppleScript(for: [URL(fileURLWithPath: "/tmp/bad\rreturn.txt")]) == nil)
        #expect(FileService.buildFinderTrashAppleScript(for: [URL(fileURLWithPath: "/tmp/bad\0nul.txt")]) == nil)
        #expect(FileService.buildFinderTrashAppleScript(for: [URL(fileURLWithPath: "/tmp/bad\u{007F}del.txt")]) == nil)
        #expect(FileService.buildFinderTrashAppleScript(for: [URL(fileURLWithPath: "/tmp/bad\u{2028}sep.txt")]) == nil)
        #expect(FileService.buildFinderTrashAppleScript(for: [URL(fileURLWithPath: "/tmp/bad\u{2029}sep.txt")]) == nil)

        let specialA = URL(fileURLWithPath: "/tmp/a\"b\\c.txt")
        let specialB = URL(fileURLWithPath: "/tmp/plain.txt")
        let script = try #require(FileService.buildFinderTrashAppleScript(for: [specialA, specialB]))
        #expect(script.contains("POSIX file \"/tmp/a\\\"b\\\\c.txt\" as alias"))
        #expect(script.contains("POSIX file \"/tmp/plain.txt\" as alias"))
        #expect(script.contains("delete targetItems"))

        // Automation denial (-1743 and -1744)
        let denied1743 = FileService.trashViaFinderAppleEvent([specialB]) { _ in
            [NSAppleScript.errorNumber: NSNumber(value: -1743)]
        }
        #expect(denied1743 == .automationDenied)

        let denied1744 = FileService.trashViaFinderAppleEvent([specialB]) { _ in
            [NSAppleScript.errorNumber: NSNumber(value: -1744)]
        }
        #expect(denied1744 == .automationDenied)

        // Generic error code
        let failedCode = FileService.trashViaFinderAppleEvent([specialB]) { _ in
            [NSAppleScript.errorNumber: NSNumber(value: -10004)]
        }
        if case .failed(let message) = failedCode {
            #expect(message.contains("-10004"))
        } else {
            Issue.record("Expected .failed for generic AppleScript error")
        }

        // Control character rejection via trashViaFinderAppleEvent
        let rejected = FileService.trashViaFinderAppleEvent([URL(fileURLWithPath: "/tmp/evil\nfile.txt")])
        if case .failed(let message) = rejected {
            #expect(
                message.contains(
                    GotooL10n.text(
                        "fileOp.error.finderTrashControlChars",
                        defaultValue: "Path contains unsupported control characters and cannot be moved to Trash via Finder"
                    )
                )
            )
        } else {
            Issue.record("Expected .failed when path contains control characters")
        }
    }

    @MainActor
    @Test("presentTrashFailureRecovery offers Unlock + Move with Finder for locked failures and handles Finder Automation denial")
    func trashFailureRecoverySheetButtonsAndAutomationDenial() async {
        let savedHandler = WindowSheetCoordinator.alertHandlerForTesting
        defer { WindowSheetCoordinator.alertHandlerForTesting = savedHandler }

        let controller = MainWindowController()
        defer { controller.window?.close() }

        let sampleURL = URL(fileURLWithPath: "/tmp/locked-sample.txt")
        var capturedButtons: [String] = []
        WindowSheetCoordinator.alertHandlerForTesting = { _, _, buttons, _ in
            capturedButtons = buttons
            return .alertThirdButtonReturn
        }

        await controller.presentTrashFailureRecovery(
            failures: [
                FileService.PartialTrashFailure(url: sampleURL, message: "locked-sample.txt：Locked", reason: .locked)
            ],
            targetPaneID: nil,
            paneEntryURLs: [sampleURL]
        )

        #expect(
            capturedButtons == [
                GotooL10n.text("trash.failure.action.unlockAndTrash", defaultValue: "Unlock and Move to Trash"),
                GotooL10n.text("trash.failure.action.moveWithFinder", defaultValue: "Move with Finder"),
                GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            ]
        )

        // Non-locked failure -> offers Move with Finder + Cancel; choosing Finder with Automation denial updates status
        WindowSheetCoordinator.alertHandlerForTesting = { _, _, buttons, _ in
            capturedButtons = buttons
            return .alertFirstButtonReturn
        }

        await controller.presentTrashFailureRecovery(
            failures: [
                FileService.PartialTrashFailure(
                    url: sampleURL,
                    message: "locked-sample.txt：Permission denied",
                    reason: .securityBlocked
                )
            ],
            targetPaneID: nil,
            paneEntryURLs: [sampleURL],
            finderTrashExecutor: { _ in .automationDenied }
        )

        #expect(
            capturedButtons == [
                GotooL10n.text("trash.failure.action.moveWithFinder", defaultValue: "Move with Finder"),
                GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            ]
        )
        #expect(
            AppState.shared.statusMessage
                == GotooL10n.text(
                    "trash.failure.finder.automationDenied",
                    defaultValue: "Allow Gotoo to control Finder in System Settings → Privacy & Security → Automation to move items to Trash with Finder."
                )
        )
    }
}
