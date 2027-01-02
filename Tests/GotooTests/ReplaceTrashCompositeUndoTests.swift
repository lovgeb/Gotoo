import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("Replace Trash and Composite Undo Tests")
struct ReplaceTrashCompositeUndoTests {

    private func makeTempDir(_ prefix: String = "gotoo-replace-trash") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: @MainActor () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            if ContinuousClock.now >= deadline {
                Issue.record("Timed out waiting for async condition")
                return
            }
            try await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }
    }

    // MARK: - 1. Copy-Replace, Move-Replace, Folder-Replace & Symlink-Replace

    @Test("FileService.copyURLsDetailed moves replaced regular file to Trash and Undo/Redo restores symmetrically")
    func copyReplaceRegularFileAndCompositeUndoRedo() throws {
        let fm = FileManager.default
        let dir = try makeTempDir()
        var trashToClean: [URL] = []
        defer {
            for url in trashToClean { try? fm.removeItem(at: url) }
            try? fm.removeItem(at: dir)
        }

        let srcDir = dir.appendingPathComponent("src", isDirectory: true)
        let dstDir = dir.appendingPathComponent("dst", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let srcFile = srcDir.appendingPathComponent("report.txt")
        let dstFile = dstDir.appendingPathComponent("report.txt")
        try Data("new-version".utf8).write(to: srcFile)
        try Data("old-version".utf8).write(to: dstFile)

        let copyRes = FileService.copyURLsDetailed([srcFile], to: dstDir, conflict: .overwrite)
        guard case .success(let details) = copyRes else {
            Issue.record("copyURLsDetailed failed: \(copyRes)")
            return
        }

        #expect(details.pairs.count == 1)
        #expect(details.replacedTrashPairs.count == 1)
        let trashedOriginal = details.replacedTrashPairs[0].trashed
        trashToClean.append(trashedOriginal)

        #expect(try String(contentsOf: dstFile, encoding: .utf8) == "new-version")
        #expect(try String(contentsOf: srcFile, encoding: .utf8) == "new-version")
        #expect(fm.fileExists(atPath: trashedOriginal.path))
        #expect(try String(contentsOf: trashedOriginal, encoding: .utf8) == "old-version")

        let undo = UndoService()
        let action = try #require(
            UndoService.transferAction(
                kind: .copy,
                pairs: details.pairs,
                replacedTrashPairs: details.replacedTrashPairs
            )
        )
        undo.record(action)

        // Undo: removes copied file to Trash and restores original destination file
        let undoRes = undo.undo()
        if case .failure(let err) = undoRes {
            Issue.record("Undo failed: \(err.message)")
            return
        }
        #expect(try String(contentsOf: dstFile, encoding: .utf8) == "old-version")
        #expect(try String(contentsOf: srcFile, encoding: .utf8) == "new-version")
        #expect(!fm.fileExists(atPath: trashedOriginal.path))

        // Redo: reapplies copy replacement and moves original back to Trash
        let redoRes = undo.redo()
        if case .failure(let err) = redoRes {
            Issue.record("Redo failed: \(err.message)")
            return
        }
        #expect(try String(contentsOf: dstFile, encoding: .utf8) == "new-version")

        // Second Undo confirms full symmetry
        let undoAgainRes = undo.undo()
        if case .failure(let err) = undoAgainRes {
            Issue.record("Second Undo failed: \(err.message)")
            return
        }
        #expect(try String(contentsOf: dstFile, encoding: .utf8) == "old-version")
    }

    @Test("FileService.moveURLsDetailed moves replaced file and folder to Trash and Undo/Redo restores symmetrically")
    func moveReplaceFileAndFolderAndCompositeUndoRedo() throws {
        let fm = FileManager.default
        let dir = try makeTempDir()
        var trashToClean: [URL] = []
        defer {
            for url in trashToClean { try? fm.removeItem(at: url) }
            try? fm.removeItem(at: dir)
        }

        let srcDir = dir.appendingPathComponent("src", isDirectory: true)
        let dstDir = dir.appendingPathComponent("dst", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let srcFolder = srcDir.appendingPathComponent("Project", isDirectory: true)
        let dstFolder = dstDir.appendingPathComponent("Project", isDirectory: true)
        try fm.createDirectory(at: srcFolder, withIntermediateDirectories: true)
        try fm.createDirectory(at: dstFolder, withIntermediateDirectories: true)
        try Data("new-folder-file".utf8).write(to: srcFolder.appendingPathComponent("readme.md"))
        try Data("old-folder-file".utf8).write(to: dstFolder.appendingPathComponent("legacy.txt"))

        let moveRes = FileService.moveURLsDetailed([srcFolder], to: dstDir, conflict: .overwrite)
        guard case .success(let details) = moveRes else {
            Issue.record("moveURLsDetailed failed: \(moveRes)")
            return
        }

        #expect(details.pairs.count == 1)
        #expect(details.replacedTrashPairs.count == 1)
        let trashedFolder = details.replacedTrashPairs[0].trashed
        trashToClean.append(trashedFolder)

        #expect(!fm.fileExists(atPath: srcFolder.path))
        #expect(fm.fileExists(atPath: dstFolder.appendingPathComponent("readme.md").path))
        #expect(!fm.fileExists(atPath: dstFolder.appendingPathComponent("legacy.txt").path))
        #expect(fm.fileExists(atPath: trashedFolder.appendingPathComponent("legacy.txt").path))

        let undo = UndoService()
        let action = try #require(
            UndoService.transferAction(
                kind: .move,
                pairs: details.pairs,
                replacedTrashPairs: details.replacedTrashPairs
            )
        )
        undo.record(action)

        // Undo: moves Project back to src and restores old Project from Trash
        if case .failure(let err) = undo.undo() {
            Issue.record("Undo failed: \(err.message)")
            return
        }
        #expect(fm.fileExists(atPath: srcFolder.appendingPathComponent("readme.md").path))
        #expect(fm.fileExists(atPath: dstFolder.appendingPathComponent("legacy.txt").path))
        #expect(!fm.fileExists(atPath: dstFolder.appendingPathComponent("readme.md").path))

        // Redo: moves old Project back to Trash and moves src Project back to dst
        if case .failure(let err) = undo.redo() {
            Issue.record("Redo failed: \(err.message)")
            return
        }
        #expect(!fm.fileExists(atPath: srcFolder.path))
        #expect(fm.fileExists(atPath: dstFolder.appendingPathComponent("readme.md").path))
        #expect(!fm.fileExists(atPath: dstFolder.appendingPathComponent("legacy.txt").path))
    }

    @Test("Overwriting a symlink during copy moves the replaced symlink to Trash without deleting it")
    func symlinkReplaceMovesExistingSymlinkToTrash() throws {
        let fm = FileManager.default
        let dir = try makeTempDir()
        var trashToClean: [URL] = []
        defer {
            for url in trashToClean { try? fm.removeItem(at: url) }
            try? fm.removeItem(at: dir)
        }

        let srcDir = dir.appendingPathComponent("src", isDirectory: true)
        let dstDir = dir.appendingPathComponent("dst", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let targetA = dir.appendingPathComponent("targetA.txt")
        let targetB = dir.appendingPathComponent("targetB.txt")
        try Data("A".utf8).write(to: targetA)
        try Data("B".utf8).write(to: targetB)

        let srcLink = srcDir.appendingPathComponent("alias.link")
        let dstLink = dstDir.appendingPathComponent("alias.link")
        try fm.createSymbolicLink(at: srcLink, withDestinationURL: targetB)
        try fm.createSymbolicLink(at: dstLink, withDestinationURL: targetA)

        let copyRes = FileService.copyURLsDetailed([srcLink], to: dstDir, conflict: .overwrite)
        guard case .success(let details) = copyRes else {
            Issue.record("copyURLsDetailed symlink failed: \(copyRes)")
            return
        }

        #expect(details.replacedTrashPairs.count == 1)
        let trashedLink = details.replacedTrashPairs[0].trashed
        trashToClean.append(trashedLink)

        #expect(try fm.destinationOfSymbolicLink(atPath: dstLink.path) == targetB.path)
        #expect(try fm.destinationOfSymbolicLink(atPath: trashedLink.path) == targetA.path)
    }

    // MARK: - 2. Rollback & Unsupported Trash Volume

    @Test("performTrashBackedOverwrite rolls back staged move and preserves original when volume does not support Trash")
    func trashUnsupportedRollsBackCleanly() throws {
        let fm = FileManager.default
        let dir = try makeTempDir()
        defer { try? fm.removeItem(at: dir) }

        let srcFile = dir.appendingPathComponent("incoming.txt")
        let dstFile = dir.appendingPathComponent("existing.txt")
        try Data("incoming".utf8).write(to: srcFile)
        try Data("existing".utf8).write(to: dstFile)

        var caughtError: FileOpError?
        do {
            _ = try FileService.performTrashBackedOverwrite(
                at: dstFile,
                fm: fm,
                trashHandler: { _ in
                    throw NSError(domain: NSCocoaErrorDomain, code: CocoaError.featureUnsupported.rawValue)
                },
                rollbackStaged: { staged in
                    try? fm.moveItem(at: staged, to: srcFile)
                },
                stageItem: { tempURL in
                    try fm.moveItem(at: srcFile, to: tempURL)
                }
            )
        } catch let opError as FileOpError {
            caughtError = opError
        }

        let err = try #require(caughtError)
        #expect(err.message.contains("existing.txt"))
        #expect(err.recoverySuggestion != nil)
        #expect(try String(contentsOf: srcFile, encoding: .utf8) == "incoming")
        #expect(try String(contentsOf: dstFile, encoding: .utf8) == "existing")
    }

    // MARK: - 3. Missing Trash Item Rollback on Undo

    @Test("UndoService returns localized error and rolls back partial undo when Trash was emptied")
    func undoMissingTrashItemRollsBackCleanly() throws {
        let fm = FileManager.default
        let dir = try makeTempDir()
        defer { try? fm.removeItem(at: dir) }

        let srcDir = dir.appendingPathComponent("src", isDirectory: true)
        let dstDir = dir.appendingPathComponent("dst", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let srcFile = srcDir.appendingPathComponent("notes.txt")
        let dstFile = dstDir.appendingPathComponent("notes.txt")
        try Data("new-notes".utf8).write(to: srcFile)
        try Data("old-notes".utf8).write(to: dstFile)

        let moveRes = FileService.moveURLsDetailed([srcFile], to: dstDir, conflict: .overwrite)
        guard case .success(let details) = moveRes else {
            Issue.record("moveURLsDetailed failed: \(moveRes)")
            return
        }
        #expect(details.replacedTrashPairs.count == 1)
        let trashedURL = details.replacedTrashPairs[0].trashed

        // Simulate user emptying the Trash before pressing Undo
        try fm.removeItem(at: trashedURL)

        let undo = UndoService()
        let action = try #require(
            UndoService.transferAction(
                kind: .move,
                pairs: details.pairs,
                replacedTrashPairs: details.replacedTrashPairs
            )
        )
        undo.record(action)

        let undoRes = undo.undo()
        guard case .failure(let err) = undoRes else {
            Issue.record("Expected Undo to fail when trashed target is missing")
            return
        }

        #expect(err.message.contains("notes.txt"))
        #expect(err.recoverySuggestion != nil)
        // Partial move-back must be rolled back so dstFile still holds new-notes and srcFile does not exist
        #expect(try String(contentsOf: dstFile, encoding: .utf8) == "new-notes")
        #expect(!fm.fileExists(atPath: srcFile.path))
        #expect(undo.canUndo == true)
        #expect(undo.canRedo == false)
    }

    // MARK: - 4. Queued Batch Replace with Partial Failure

    @MainActor
    @Test("TaskQueue batch replace moves succeeded targets to Trash, skips failed items, and supports composite Undo/Redo")
    func queuedBatchReplaceWithPartialFailureAndUndo() async throws {
        let fm = FileManager.default
        let dir = try makeTempDir()
        var trashToClean: [URL] = []
        defer {
            for url in trashToClean { try? fm.removeItem(at: url) }
            try? fm.removeItem(at: dir)
        }

        let srcDir = dir.appendingPathComponent("src", isDirectory: true)
        let dstDir = dir.appendingPathComponent("dst", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let srcGood = srcDir.appendingPathComponent("good.txt")
        let dstGood = dstDir.appendingPathComponent("good.txt")
        let srcMissing = srcDir.appendingPathComponent("missing.txt")
        let dstMissing = dstDir.appendingPathComponent("missing.txt")
        try Data("new-good".utf8).write(to: srcGood)
        try Data("old-good".utf8).write(to: dstGood)
        try Data("keep-untouched".utf8).write(to: dstMissing)

        let queue = TaskQueue()
        let undo = UndoService()
        var emittedReplacedCount = 0
        queue.onTransferCompletedWithReplacements = { kind, pairs, replacedTrash in
            emittedReplacedCount = replacedTrash.count
            trashToClean.append(contentsOf: replacedTrash.map(\.trashed))
            if let action = UndoService.transferAction(
                kind: kind,
                pairs: pairs,
                replacedTrashPairs: replacedTrash
            ) {
                undo.record(action)
            }
        }

        let entries = [
            FileService.makeEntry(for: srcGood),
            FileEntry(url: srcMissing, name: "missing.txt", isDirectory: false),
        ]
        let task = queue.enqueue(entries, kind: .move, destination: dstDir, conflictPolicy: .overwrite)

        try await waitUntil {
            if case .failed = task.state { return true }
            return false
        }

        #expect(emittedReplacedCount == 1)
        #expect(!fm.fileExists(atPath: srcGood.path))
        #expect(try String(contentsOf: dstGood, encoding: .utf8) == "new-good")
        // Failed item's destination must remain untouched
        #expect(try String(contentsOf: dstMissing, encoding: .utf8) == "keep-untouched")

        // Undo reverses the completed replacement and restores old-good from Trash
        if case .failure(let err) = undo.undo() {
            Issue.record("Batch Undo failed: \(err.message)")
            return
        }
        #expect(try String(contentsOf: srcGood, encoding: .utf8) == "new-good")
        #expect(try String(contentsOf: dstGood, encoding: .utf8) == "old-good")
        #expect(try String(contentsOf: dstMissing, encoding: .utf8) == "keep-untouched")

        // Redo reapplies the move-with-replace cleanly
        if case .failure(let err) = undo.redo() {
            Issue.record("Batch Redo failed: \(err.message)")
            return
        }
        #expect(!fm.fileExists(atPath: srcGood.path))
        #expect(try String(contentsOf: dstGood, encoding: .utf8) == "new-good")
    }

    // MARK: - 5. ConflictResolutionWindowController UI & Guardrails

    @MainActor
    @Test("ConflictResolutionWindowController renders localized Trash recovery note, non-destructive local Replace, and scales cleanly")
    func conflictDialogLocalizedTrashHintAndStyling() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let fm = FileManager.default
        let dir = try makeTempDir()
        defer { try? fm.removeItem(at: dir) }

        let src = dir.appendingPathComponent("src.txt")
        let dst = dir.appendingPathComponent("dst.txt")
        try Data("new".utf8).write(to: src)
        try Data("old".utf8).write(to: dst)

        DesignTokens.configureTextScale(1.0)
        let localWC = ConflictResolutionWindowController(
            source: src,
            existing: dst,
            remainingCount: 2,
            allowMerge: false,
            allowResume: false,
            movesReplacedToTrash: true
        )
        defer { localWC.window?.close() }

        let replaceBtn = try #require(localWC.replaceButtonForTesting)
        #expect(replaceBtn.style == .neutral)
        #expect(replaceBtn.title == GotooL10n.text("conflict.action.replace", defaultValue: "Replace"))
        #expect(!localWC.replaceTrashHintLabelForTesting.isHidden)
        #expect(
            localWC.replaceTrashHintLabelForTesting.stringValue
                == GotooL10n.text(
                    "conflict.replace.trashHint",
                    defaultValue: "Replacing moves the existing item to the Trash so Undo can restore it."
                )
        )

        for scale: CGFloat in [1.0, 1.5, 2.0] {
            DesignTokens.configureTextScale(scale)
            localWC.applyTextScale()
            let hintFrame = localWC.replaceTrashHintLabelForTesting.frame
            #expect(!hintFrame.intersects(localWC.applyAllCheckForTesting.frame))
            #expect(!hintFrame.intersects(localWC.conditionalRulePopUpForTesting.frame))
            for button in localWC.actionButtonsForTesting {
                #expect(!hintFrame.intersects(button.frame))
            }
            for card in localWC.conflictCardsForTesting {
                #expect(!hintFrame.intersects(card.frame))
            }
        }

        // Remote conflict keeps destructive Replace styling and hides local Trash hint
        let remoteWC = ConflictResolutionWindowController(
            source: src,
            existing: dst,
            remainingCount: 0,
            allowMerge: false,
            allowResume: true,
            movesReplacedToTrash: false
        )
        defer { remoteWC.window?.close() }

        let remoteReplaceBtn = try #require(remoteWC.replaceButtonForTesting)
        #expect(remoteReplaceBtn.style == .destructive)
        #expect(remoteWC.replaceTrashHintLabelForTesting.isHidden)
    }
}
