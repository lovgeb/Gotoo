import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Drag and Drop Tests")
@MainActor
struct DragAndDropTests {

    private final class MockDraggingInfo: NSObject, NSDraggingInfo {
        private let ownedPasteboard: NSPasteboard
        private let operationMask: NSDragOperation
        private let location: NSPoint

        init(urls: [URL], mask: NSDragOperation = [.copy, .move, .link], location: NSPoint = .zero) {
            let pb = NSPasteboard.withUniqueName()
            pb.writeObjects(urls as [NSURL])
            self.ownedPasteboard = pb
            self.operationMask = mask
            self.location = location
            super.init()
        }

        deinit {
            ownedPasteboard.releaseGlobally()
        }

        var draggingPasteboard: NSPasteboard { ownedPasteboard }
        var draggingSourceOperationMask: NSDragOperation { operationMask }
        var draggingLocation: NSPoint { location }

        var draggingDestinationWindow: NSWindow? { nil }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 0 }
        var draggingFormation: NSDraggingFormation {
            get { .default }
            set {}
        }
        var animatesToDestination: Bool {
            get { false }
            set {}
        }
        var numberOfValidItemsForDrop: Int {
            get { 1 }
            set {}
        }
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
        func enumerateDraggingItems(
            options enumOpts: NSDraggingItemEnumerationOptions,
            for view: NSView?,
            classes classArray: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
        func resetSpringLoading() {}
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-dnd-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func waitForTaskCompletion(_ item: TaskQueue.TaskItem) async throws {
        for _ in 0..<200 {
            if !item.state.isActive { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        Issue.record("Timed out waiting for TaskQueue task completion")
    }

    @Test("FileDragDrop policy resolves move, Option-copy, same-folder copy, and self/descendant guards")
    func dragDropPolicyResolution() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("Source", isDirectory: true)
        let dstDir = root.appendingPathComponent("Dest", isDirectory: true)
        let folder = srcDir.appendingPathComponent("Folder", isDirectory: true)
        let nestedDir = folder.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let file = srcDir.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: file)

        // Same-volume normal drag -> .move
        #expect(FileDragDrop.resolveDropOperation(urls: [file, folder], destination: dstDir, forceCopy: false, sameVolumeMove: true) == .move)

        // Option-drag -> .copy
        #expect(FileDragDrop.resolveDropOperation(urls: [file, folder], destination: dstDir, forceCopy: true, sameVolumeMove: true) == .copy)

        // Same-volume setting disabled -> .copy
        #expect(FileDragDrop.resolveDropOperation(urls: [file], destination: dstDir, forceCopy: false, sameVolumeMove: false) == .copy)

        // Same-folder move is a no-op -> []
        #expect(FileDragDrop.resolveDropOperation(urls: [file, folder], destination: srcDir, forceCopy: false, sameVolumeMove: true) == [])

        // Same-folder Option-copy is allowed -> .copy
        #expect(FileDragDrop.resolveDropOperation(urls: [file, folder], destination: srcDir, forceCopy: true, sameVolumeMove: true) == .copy)

        // Dragging folder onto itself or descendant is blocked -> []
        #expect(FileDragDrop.resolveDropOperation(urls: [folder], destination: folder, forceCopy: false, sameVolumeMove: true) == [])
        #expect(FileDragDrop.resolveDropOperation(urls: [folder], destination: nestedDir, forceCopy: true, sameVolumeMove: true) == [])

        // isCopyForced detects Option flag or copy-only draggingSourceOperationMask
        let copyOnlyInfo = MockDraggingInfo(urls: [file], mask: .copy)
        #expect(FileDragDrop.isCopyForced(info: copyOnlyInfo, modifierFlags: []) == true)

        let normalInfo = MockDraggingInfo(urls: [file], mask: [.copy, .move])
        #expect(FileDragDrop.isCopyForced(info: normalInfo, modifierFlags: []) == false)
        #expect(FileDragDrop.isCopyForced(info: normalInfo, modifierFlags: [.option]) == true)
    }

    @Test("EmptyFolderView passes hit-testing through for drops into empty folders")
    func emptyFolderViewHitTestIsTransparent() {
        let empty = EmptyFolderView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        #expect(empty.hitTest(NSPoint(x: 160, y: 120)) == nil)
    }

    @Test("List, Icons, Columns, and Gallery views support file/folder drag sources and Option-copy drops")
    func browserViewsDragAndDrop() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("DirA", isDirectory: true)
        let dirB = root.appendingPathComponent("DirB", isDirectory: true)
        let subFolder = dirA.appendingPathComponent("SubFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: subFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let fileInA = dirA.appendingPathComponent("doc.txt")
        let fileInB = dirB.appendingPathComponent("moved.txt")
        try Data("a".utf8).write(to: fileInA)
        try Data("b".utf8).write(to: fileInB)

        let entriesA = FileService.loadEntries(at: dirA, showHidden: false)
        let copyInfo = MockDraggingInfo(urls: [fileInB], mask: .copy)
        let moveInfo = MockDraggingInfo(urls: [fileInB], mask: [.copy, .move])

        // 1. FileListView
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        listView.currentDirectory = dirA
        listView.setEntries(entriesA, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()
        var listDrop: ([URL], URL, Bool)?
        listView.onDropURLs = { urls, dest, isCopy in listDrop = (urls, dest, isCopy) }

        guard let listTable = listView.subviews.compactMap({ $0 as? NSScrollView }).first?.documentView as? NSTableView else {
            Issue.record("Expected NSTableView inside FileListView")
            return
        }
        #expect(listView.tableView(listTable, pasteboardWriterForRow: 0) != nil)
        #expect(listView.tableView(listTable, pasteboardWriterForRow: 1) != nil)

        // SubFolder is row 0 (folderPlacement == .top)
        #expect(listView.tableView(listTable, validateDrop: moveInfo, proposedRow: 0, proposedDropOperation: .on) == .move)
        #expect(listView.tableView(listTable, validateDrop: copyInfo, proposedRow: 0, proposedDropOperation: .on) == .copy)
        #expect(listView.tableView(listTable, acceptDrop: copyInfo, row: 0, dropOperation: .on) == true)
        #expect(listDrop?.1.standardizedFileURL.path == subFolder.standardizedFileURL.path)
        #expect(listDrop?.2 == true)

        // 2. FileIconsView
        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        iconsView.currentDirectory = dirA
        iconsView.setEntries(entriesA, sortKey: .name, ascending: true, folderPlacement: .top)
        iconsView.layoutSubtreeIfNeeded()
        var iconsDrop: ([URL], URL, Bool)?
        iconsView.onDropURLs = { urls, dest, isCopy in iconsDrop = (urls, dest, isCopy) }

        guard let iconsCollection = iconsView.subviews.compactMap({ $0 as? NSScrollView }).first?.documentView as? NSCollectionView else {
            Issue.record("Expected NSCollectionView inside FileIconsView")
            return
        }
        let ip0 = IndexPath(item: 0, section: 0)
        #expect(iconsView.collectionView(iconsCollection, canDragItemsAt: [ip0], with: NSEvent()) == true)
        #expect(iconsView.collectionView(iconsCollection, pasteboardWriterForItemAt: ip0) != nil)
        var dropOp = NSCollectionView.DropOperation.on
        var ptrTarget = NSIndexPath(forItem: 0, inSection: 0)
        do {
            let resOp = withUnsafeMutablePointer(to: &ptrTarget) { ipPtr in
                iconsView.collectionView(
                    iconsCollection,
                    validateDrop: copyInfo,
                    proposedIndexPath: AutoreleasingUnsafeMutablePointer(ipPtr),
                    dropOperation: &dropOp
                )
            }
            #expect(resOp == .copy)
        }
        #expect(iconsView.collectionView(iconsCollection, acceptDrop: copyInfo, indexPath: ip0, dropOperation: .on) == true)
        #expect(iconsDrop?.1.standardizedFileURL.path == subFolder.standardizedFileURL.path)
        #expect(iconsDrop?.2 == true)

        // 3. FileColumnsView (including depth > 0 sub-column drop & folder drag)
        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 700, height: 320))
        colView.currentDirectory = dirA
        colView.setEntries(entriesA, sortKey: .name, ascending: true)
        colView.layoutSubtreeIfNeeded()
        var colDrop: ([URL], URL, Bool)?
        colView.onDropURLs = { urls, dest, isCopy in colDrop = (urls, dest, isCopy) }

        colView.selectURLs([subFolder])
        await colView.waitForPendingColumnLoads()
        colView.layoutSubtreeIfNeeded()
        #expect(colView.columnWidths.count == 2)
        #expect(colView.performDragOperation(copyInfo) == true)
        #expect(colDrop?.1.standardizedFileURL.path == dirA.standardizedFileURL.path)
        #expect(colDrop?.2 == true)

        // 4. FileGalleryView
        let galleryView = FileGalleryView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        galleryView.currentDirectory = dirA
        galleryView.setEntries(entriesA)
        galleryView.layoutSubtreeIfNeeded()
        var galleryDrop: ([URL], URL, Bool)?
        galleryView.onDropURLs = { urls, dest, isCopy in galleryDrop = (urls, dest, isCopy) }
        #expect(galleryView.draggingEntered(moveInfo) == .move)
        #expect(galleryView.draggingEntered(copyInfo) == .copy)
        #expect(galleryView.performDragOperation(copyInfo) == true)
        #expect(galleryDrop?.1.standardizedFileURL.path == dirA.standardizedFileURL.path)
        #expect(galleryDrop?.2 == true)

        // 5. Drag exit / cancel / conclude lifecycle on inner tables, collection views, and outer containers must never crash
        func collectDescendants<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
            var found: [T] = []
            if let match = root as? T { found.append(match) }
            for sub in root.subviews { found.append(contentsOf: collectDescendants(of: type, in: sub)) }
            return found
        }

        let innerTables =
            collectDescendants(of: NSTableView.self, in: listView)
            + collectDescendants(of: NSTableView.self, in: colView)
        #expect(innerTables.count >= 2)
        for tbl in innerTables {
            tbl.draggingExited(moveInfo)
            tbl.draggingEnded(moveInfo)
            tbl.concludeDragOperation(moveInfo)
        }

        let innerCollections =
            collectDescendants(of: NSCollectionView.self, in: iconsView)
            + collectDescendants(of: NSCollectionView.self, in: galleryView)
        #expect(innerCollections.count >= 2)
        for cv in innerCollections {
            cv.draggingExited(moveInfo)
            cv.draggingEnded(moveInfo)
            cv.concludeDragOperation(moveInfo)
        }

        for outer: NSView in [colView, galleryView] {
            outer.draggingExited(moveInfo)
            outer.draggingEnded(moveInfo)
            outer.concludeDragOperation(moveInfo)
        }
    }

    @Test("TaskQueue moves and copies files and folders, including same-folder Option-copy duplicates")
    func taskQueueMoveCopyAndSameFolderOptionCopy() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("Src", isDirectory: true)
        let dstDir = root.appendingPathComponent("Dst", isDirectory: true)
        let folder = srcDir.appendingPathComponent("BundleFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstDir, withIntermediateDirectories: true)

        let innerFile = folder.appendingPathComponent("inside.txt")
        let looseFile = srcDir.appendingPathComponent("loose.txt")
        try Data("inside".utf8).write(to: innerFile)
        try Data("loose".utf8).write(to: looseFile)

        let queue = TaskQueue()
        var updatedURLs: [URL] = []
        var completedEvents: [(TaskQueue.Kind, [(from: URL, to: URL)])] = []
        queue.onDestinationUpdated = { updatedURLs.append($0) }
        queue.onTransferCompleted = { kind, pairs in completedEvents.append((kind, pairs)) }

        // 1. Same-folder Option-copy (even with .overwrite policy) creates "副本" for both file & folder
        let copyTask = queue.enqueue(
            [FileService.makeEntry(for: looseFile), FileService.makeEntry(for: folder)],
            kind: .copy,
            destination: srcDir,
            conflictPolicy: .overwrite
        )
        try await waitForTaskCompletion(copyTask)
        if case .finished = copyTask.state {} else { Issue.record("Expected copyTask finished, got \(copyTask.stateText)") }

        let copySuffix = GotooL10n.text("fileService.copySuffix", defaultValue: "copy")
        let fileCopy = srcDir.appendingPathComponent("loose \(copySuffix).txt")
        let folderCopy = srcDir.appendingPathComponent("BundleFolder \(copySuffix)", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: looseFile.path))
        #expect(FileManager.default.fileExists(atPath: fileCopy.path))
        #expect(FileManager.default.fileExists(atPath: folderCopy.appendingPathComponent("inside.txt").path))
        #expect(completedEvents.last?.0 == .copy)
        #expect(completedEvents.last?.1.count == 2)

        // 2. Move copy items to dstDir removes sources and notifies both srcDir and dstDir
        updatedURLs.removeAll()
        let moveTask = queue.enqueue(
            [FileService.makeEntry(for: fileCopy), FileService.makeEntry(for: folderCopy)],
            kind: .move,
            destination: dstDir,
            conflictPolicy: .keepBoth
        )
        try await waitForTaskCompletion(moveTask)
        if case .finished = moveTask.state {} else { Issue.record("Expected moveTask finished, got \(moveTask.stateText)") }

        #expect(!FileManager.default.fileExists(atPath: fileCopy.path))
        #expect(!FileManager.default.fileExists(atPath: folderCopy.path))
        #expect(FileManager.default.fileExists(atPath: dstDir.appendingPathComponent("loose \(copySuffix).txt").path))
        #expect(FileManager.default.fileExists(atPath: dstDir.appendingPathComponent("BundleFolder \(copySuffix)/inside.txt").path))
        #expect(updatedURLs.contains { $0.standardizedFileURL.path == dstDir.standardizedFileURL.path })
        #expect(updatedURLs.contains { $0.standardizedFileURL.path == srcDir.standardizedFileURL.path })
        #expect(completedEvents.last?.0 == .move)
        #expect(completedEvents.last?.1.count == 2)
    }
}
