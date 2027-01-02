import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("Link Creation, Batch Operations & Broken Symlink Repair")
struct LinkCreationAndRepairTests {

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "gotoo-link-tests-\(label)-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func findMenuItem(in menu: NSMenu, title: String) -> NSMenuItem? {
        for item in menu.items {
            if item.title == title {
                return item
            }
            if let sub = item.submenu, let found = findMenuItem(in: sub, title: title) {
                return found
            }
        }
        return nil
    }

    @Test("Relative symlink path computation handles same, child, sibling, and nested directories")
    func relativeSymlinkDestinationComputation() throws {
        let root = try makeTempDir("relative")
        defer { try? FileManager.default.removeItem(at: root) }

        let leftDir = root.appendingPathComponent("left", isDirectory: true)
        let rightDir = root.appendingPathComponent("right", isDirectory: true)
        let nestedDir = leftDir.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let fileA = leftDir.appendingPathComponent("alpha.txt")
        let nestedFile = nestedDir.appendingPathComponent("beta.txt")
        try Data("alpha".utf8).write(to: fileA)
        try Data("beta".utf8).write(to: nestedFile)

        // Same directory
        #expect(FileService.relativeSymlinkDestination(from: leftDir, to: fileA) == "alpha.txt")

        // Child directory
        #expect(FileService.relativeSymlinkDestination(from: leftDir, to: nestedFile) == "nested/beta.txt")

        // Sibling directory (opposite pane)
        #expect(FileService.relativeSymlinkDestination(from: rightDir, to: fileA) == "../left/alpha.txt")

        // Nested to sibling
        #expect(FileService.relativeSymlinkDestination(from: rightDir, to: nestedFile) == "../left/nested/beta.txt")
        #expect(FileService.relativeSymlinkDestination(from: nestedDir, to: fileA) == "../alpha.txt")
    }

    @Test("Batch symbolic links support opposite-pane destination, relative/absolute paths, custom single name, and single undo record")
    func batchSymbolicLinkCreationAndUndo() throws {
        let root = try makeTempDir("batch-symlink")
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("source", isDirectory: true)
        let dstDir = root.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let file1 = srcDir.appendingPathComponent("one.txt")
        let file2 = srcDir.appendingPathComponent("two.txt")
        try Data("1".utf8).write(to: file1)
        try Data("2".utf8).write(to: file2)

        let entry1 = FileService.makeEntry(for: file1)
        let entry2 = FileService.makeEntry(for: file2)

        let batchResult = FileService.makeSymbolicLinks(
            [entry1, entry2],
            in: dstDir,
            useRelativePath: true
        )
        #expect(batchResult.isCompleteSuccess)
        #expect(batchResult.created.count == 2)
        #expect(batchResult.failures.isEmpty)

        let link1 = dstDir.appendingPathComponent("one.txt")
        let link2 = dstDir.appendingPathComponent("two.txt")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link1.path) == "../source/one.txt")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link2.path) == "../source/two.txt")

        // Single custom name with absolute target
        let customResult = FileService.makeSymbolicLinks(
            [entry1],
            in: dstDir,
            customSingleName: "custom-link.txt",
            useRelativePath: false
        )
        #expect(customResult.isCompleteSuccess)
        #expect(customResult.created.count == 1)
        let customURL = try #require(customResult.created.first)
        #expect(customURL.lastPathComponent == "custom-link.txt")
        let absTarget = try FileManager.default.destinationOfSymbolicLink(atPath: customURL.path)
        #expect(absTarget.hasPrefix("/"))
        #expect(absTarget.hasSuffix("/source/one.txt"))

        // Single UndoService record removes all created batch symlinks
        let undo = UndoService()
        undo.record(.createdCopies(batchResult.created, label: "Make 2 Symlinks"))
        let undoRes = undo.undo()
        if case .failure(let err) = undoRes {
            Issue.record("Undo failed: \(err.message)")
        }
        #expect(!FileService.itemExistsAtPath(link1.path))
        #expect(!FileService.itemExistsAtPath(link2.path))
    }

    @Test("Batch hard links create links for regular files and cleanly skip directories with per-item errors")
    func batchHardLinkCreationSkipsDirectories() throws {
        let root = try makeTempDir("batch-hardlink")
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("source", isDirectory: true)
        let dstDir = root.appendingPathComponent("dest", isDirectory: true)
        let subFolder = srcDir.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subFolder, withIntermediateDirectories: true)

        let fileA = srcDir.appendingPathComponent("a.txt")
        let fileB = srcDir.appendingPathComponent("b.txt")
        try Data("payload-a".utf8).write(to: fileA)
        try Data("payload-b".utf8).write(to: fileB)

        let entries = [
            FileService.makeEntry(for: fileA),
            FileService.makeEntry(for: subFolder),
            FileService.makeEntry(for: fileB),
        ]

        let result = FileService.makeHardLinks(entries, in: dstDir)
        #expect(result.created.count == 2)
        #expect(result.failures.count == 1)
        #expect(result.failures.first?.entryName == "folder")

        let hardA = dstDir.appendingPathComponent("a.txt")
        let hardB = dstDir.appendingPathComponent("b.txt")
        #expect(FileManager.default.fileExists(atPath: hardA.path))
        #expect(FileManager.default.fileExists(atPath: hardB.path))

        // Verify shared inode via stat
        var srcStat = stat()
        var dstStat = stat()
        #expect(stat(fileA.path, &srcStat) == 0)
        #expect(stat(hardA.path, &dstStat) == 0)
        #expect(srcStat.st_ino == dstStat.st_ino)
        #expect(srcStat.st_nlink >= 2)
    }

    @Test("Atomic symlink retarget updates target, supports undo/redo, and preserves original on invalid input")
    func atomicSymlinkRetargetAndUndoRedo() throws {
        let root = try makeTempDir("retarget")
        defer { try? FileManager.default.removeItem(at: root) }

        let target1 = root.appendingPathComponent("target1.txt")
        let target2 = root.appendingPathComponent("target2.txt")
        try Data("v1".utf8).write(to: target1)
        try Data("v2".utf8).write(to: target2)

        let linkURL = root.appendingPathComponent("my-link")
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: "target1.txt")

        // Reject empty target without deleting original link
        let emptyRes = FileService.retargetSymbolicLink(at: linkURL, to: "")
        if case .success = emptyRes {
            Issue.record("Expected empty retarget to fail")
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path) == "target1.txt")

        // Reject non-symlink without modifying file
        let regularRes = FileService.retargetSymbolicLink(at: target1, to: "target2.txt")
        if case .success = regularRes {
            Issue.record("Expected regular file retarget to fail")
        }
        #expect(try String(contentsOf: target1, encoding: .utf8) == "v1")

        // Atomic retarget succeeds and leaves no temp files behind
        let retargetRes = FileService.retargetSymbolicLink(at: linkURL, to: "target2.txt")
        guard case .success(let record) = retargetRes else {
            Issue.record("Expected retargetSymbolicLink to succeed")
            return
        }
        #expect(record.previousTarget == "target1.txt")
        #expect(record.updatedTarget == "target2.txt")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path) == "target2.txt")

        let dirItems = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let hasTempFile = dirItems.contains { $0.hasPrefix(".gotoo-retarget-") }
        #expect(!hasTempFile)

        // Undo restores target1.txt, Redo reapplies target2.txt
        let undo = UndoService()
        undo.record(.symlinkRetargets([record], label: "Update Symlink Target (my-link)"))
        let undoRes = undo.undo()
        if case .failure(let err) = undoRes {
            Issue.record("Undo retarget failed: \(err.message)")
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path) == "target1.txt")

        let redoRes = undo.redo()
        if case .failure(let err) = redoRes {
            Issue.record("Redo retarget failed: \(err.message)")
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path) == "target2.txt")
    }

    @Test("FileService.makeEntry detects valid, broken, and repaired symlinks")
    func brokenSymlinkDetectionAndRepairLifecycle() throws {
        let root = try makeTempDir("broken-detect")
        defer { try? FileManager.default.removeItem(at: root) }

        let target = root.appendingPathComponent("real.txt")
        let movedTarget = root.appendingPathComponent("moved.txt")
        try Data("hello".utf8).write(to: target)

        let linkURL = root.appendingPathComponent("doc.link")
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: "real.txt")

        let validEntry = FileService.makeEntry(for: linkURL)
        #expect(validEntry.isSymlink)
        #expect(!validEntry.isBrokenSymlink)
        #expect(validEntry.symlinkTarget == "real.txt")

        // Move target away -> symlink becomes broken
        try FileManager.default.moveItem(at: target, to: movedTarget)
        let brokenEntry = FileService.makeEntry(for: linkURL)
        #expect(brokenEntry.isSymlink)
        #expect(brokenEntry.isBrokenSymlink)
        #expect(brokenEntry.symlinkTarget == "real.txt")

        // Repair symlink -> becomes valid again
        let repairRes = FileService.retargetSymbolicLink(at: linkURL, to: "moved.txt")
        if case .failure(let err) = repairRes {
            Issue.record("Repair failed: \(err.message)")
        }
        let repairedEntry = FileService.makeEntry(for: linkURL)
        #expect(repairedEntry.isSymlink)
        #expect(!repairedEntry.isBrokenSymlink)
        #expect(repairedEntry.symlinkTarget == "moved.txt")
    }

    @MainActor
    @Test("FileContextMenu enables batch links, disables hardlink for directories-only, and shows Edit/Repair Symlink Target")
    func contextMenuLinkActionsAndRepairItem() throws {
        let root = try makeTempDir("context-menu")
        defer { try? FileManager.default.removeItem(at: root) }

        let file1 = root.appendingPathComponent("a.txt")
        let file2 = root.appendingPathComponent("b.txt")
        let dir1 = root.appendingPathComponent("dir1", isDirectory: true)
        let dir2 = root.appendingPathComponent("dir2", isDirectory: true)
        try Data("a".utf8).write(to: file1)
        try Data("b".utf8).write(to: file2)
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)

        let f1Entry = FileService.makeEntry(for: file1)
        let f2Entry = FileService.makeEntry(for: file2)
        let d1Entry = FileService.makeEntry(for: dir1)
        let d2Entry = FileService.makeEntry(for: dir2)

        // Multi-selection of files enables Alias, Symlink, Hardlink
        let multiFileMenu = FileContextMenu().buildMenu(for: [f1Entry, f2Entry], directory: root, hasClipboard: false, hasOtherPane: true)
        let aliasItem = try #require(findMenuItem(in: multiFileMenu, title: "Make Alias"))
        let symItem = try #require(findMenuItem(in: multiFileMenu, title: "Make Symlink…"))
        let hardItem = try #require(findMenuItem(in: multiFileMenu, title: "Make Hardlink…"))
        #expect(aliasItem.isEnabled)
        #expect(symItem.isEnabled)
        #expect(hardItem.isEnabled)

        // Multi-selection of directories only disables Hardlink while keeping Alias & Symlink enabled
        let multiDirMenu = FileContextMenu().buildMenu(for: [d1Entry, d2Entry], directory: root, hasClipboard: false, hasOtherPane: true)
        let dirSymItem = try #require(findMenuItem(in: multiDirMenu, title: "Make Symlink…"))
        let dirHardItem = try #require(findMenuItem(in: multiDirMenu, title: "Make Hardlink…"))
        #expect(dirSymItem.isEnabled)
        #expect(!dirHardItem.isEnabled)

        // Single valid symlink shows Edit Symlink Target…
        let validSymURL = root.appendingPathComponent("valid-link")
        try FileManager.default.createSymbolicLink(atPath: validSymURL.path, withDestinationPath: "a.txt")
        let validSymEntry = FileService.makeEntry(for: validSymURL)
        let validSymMenu = FileContextMenu().buildMenu(for: [validSymEntry], directory: root, hasClipboard: false, hasOtherPane: false)
        let editItem = findMenuItem(in: validSymMenu, title: "Edit Symlink Target…")
        #expect(editItem != nil)
        #expect(editItem?.isEnabled == true)

        // Single broken symlink shows Repair Broken Symlink…
        let brokenSymURL = root.appendingPathComponent("broken-link")
        try FileManager.default.createSymbolicLink(atPath: brokenSymURL.path, withDestinationPath: "missing.txt")
        let brokenSymEntry = FileService.makeEntry(for: brokenSymURL)
        let brokenSymMenu = FileContextMenu().buildMenu(for: [brokenSymEntry], directory: root, hasClipboard: false, hasOtherPane: false)
        let repairItem = findMenuItem(in: brokenSymMenu, title: "Repair Broken Symlink…")
        #expect(repairItem != nil)
        #expect(repairItem?.isEnabled == true)
    }

    @MainActor
    @Test("LinkCreationWindowController pre-fills opposite pane destination and supports create and retarget submissions")
    func linkCreationWindowControllerModes() throws {
        let root = try makeTempDir("sheet")
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("left", isDirectory: true)
        let dstDir = root.appendingPathComponent("right", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let fileA = srcDir.appendingPathComponent("report.md")
        try Data("# Report".utf8).write(to: fileA)
        let entryA = FileService.makeEntry(for: fileA)

        // Create mode (symlink, opposite pane default)
        let createCtrl = LinkCreationWindowController(
            mode: .create(
                kind: .symlink,
                sources: [entryA],
                defaultDestination: dstDir,
                isOppositePaneDefault: true
            )
        )
        #expect(createCtrl.primaryPathFieldForTesting.stringValue == dstDir.path)
        #expect(createCtrl.linkNameFieldForTesting.stringValue == "report.md")
        #expect(!createCtrl.relativePathCheckForTesting.isHidden)
        createCtrl.relativePathCheckForTesting.isChecked = true
        let createSub = createCtrl.submitForTesting()
        #expect(
            createSub
                == .create(
                    kind: .symlink,
                    destinationDirectory: dstDir,
                    customSingleName: "report.md",
                    useRelativePath: true
                )
        )

        // Retarget mode (broken symlink)
        let brokenLink = srcDir.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(atPath: brokenLink.path, withDestinationPath: "../old/missing.md")
        let brokenEntry = FileService.makeEntry(for: brokenLink)
        let retargetCtrl = LinkCreationWindowController(
            mode: .retarget(entry: brokenEntry, currentTarget: "../old/missing.md")
        )
        #expect(retargetCtrl.primaryPathFieldForTesting.stringValue == "../old/missing.md")
        #expect(retargetCtrl.relativePathCheckForTesting.isChecked)
        retargetCtrl.primaryPathFieldForTesting.stringValue = fileA.path
        let retargetSub = retargetCtrl.submitForTesting()
        #expect(retargetSub == .retarget(newTargetPath: fileA.path, useRelativePath: true))
    }

    @MainActor
    @Test("FileNameCellView displays distinct broken symlink badge and tooltip and resets after repair")
    func fileListCellBrokenSymlinkBadgeAndTooltip() throws {
        let root = try makeTempDir("cell-badge")
        defer { try? FileManager.default.removeItem(at: root) }

        let target = root.appendingPathComponent("notes.txt")
        try Data("ok".utf8).write(to: target)

        let linkURL = root.appendingPathComponent("notes-link")
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: "missing-notes.txt")

        let cell = FileNameCellView(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        let brokenEntry = FileService.makeEntry(for: linkURL)
        cell.configure(entry: brokenEntry, selected: false, showExtension: true)
        #expect(cell.isShowingSymlinkBadgeForTesting)
        #expect(cell.isShowingBrokenSymlinkBadgeForTesting)
        #expect(cell.symlinkBadgeTooltipForTesting?.contains("missing-notes.txt") == true)

        // Repair link and reconfigure cell
        _ = FileService.retargetSymbolicLink(at: linkURL, to: "notes.txt")
        let repairedEntry = FileService.makeEntry(for: linkURL)
        cell.configure(entry: repairedEntry, selected: false, showExtension: true)
        #expect(cell.isShowingSymlinkBadgeForTesting)
        #expect(!cell.isShowingBrokenSymlinkBadgeForTesting)
        #expect(cell.symlinkBadgeTooltipForTesting?.contains("notes.txt") == true)
    }

    @Test("ShortcutRegistry includes new link actions with zero conflicts")
    func shortcutRegistryLinkActionsAreConflictFree() {
        let newActions: [ShortcutActionID] = [.makeSymlink, .makeHardlink, .editSymlinkTarget]
        #expect(ShortcutRegistry.allDescriptors.count == ShortcutActionID.allCases.count)
        for preset in ShortcutPreset.allCases {
            for action in newActions {
                let binding = ShortcutRegistry.defaultBinding(for: action, preset: preset)
                #expect(!binding.keyEquivalent.isEmpty)
                let conflict = ShortcutRegistry.findConflict(for: binding, excluding: action, preset: preset, custom: [:])
                #expect(conflict == nil)
            }
        }
    }
}
