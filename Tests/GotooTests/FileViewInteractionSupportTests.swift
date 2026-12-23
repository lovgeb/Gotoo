import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("File View Interaction Support Tests", .serialized)
struct FileViewInteractionSupportTests {

    private final class MockDraggingInfo: NSObject, NSDraggingInfo {
        private let ownedPasteboard: NSPasteboard
        var location: NSPoint
        var mockHighlight: NSSpringLoadingHighlight = .none
        var resetSpringLoadingCount: Int = 0

        init(location: NSPoint = .zero) {
            self.ownedPasteboard = NSPasteboard.withUniqueName()
            self.location = location
            super.init()
        }

        deinit {
            ownedPasteboard.releaseGlobally()
        }

        var draggingPasteboard: NSPasteboard { ownedPasteboard }
        var draggingSourceOperationMask: NSDragOperation { [.copy, .move] }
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
        var springLoadingHighlight: NSSpringLoadingHighlight { mockHighlight }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
        func enumerateDraggingItems(
            options enumOpts: NSDraggingItemEnumerationOptions,
            for view: NSView?,
            classes classArray: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
        func resetSpringLoading() {
            resetSpringLoadingCount += 1
        }
    }

    @MainActor
    private final class SimpleTableDataSourceDelegate: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let rowCount: Int

        init(rowCount: Int) {
            self.rowCount = rowCount
            super.init()
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            rowCount
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            FileListRowView()
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        }
    }

    @MainActor
    private final class RecordingCollectionDelegate: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        let itemCount: Int
        var deselectedBatches: [Set<IndexPath>] = []
        var selectedBatches: [Set<IndexPath>] = []

        init(itemCount: Int) {
            self.itemCount = itemCount
            super.init()
        }

        func numberOfSections(in collectionView: NSCollectionView) -> Int {
            itemCount > 0 ? 1 : 0
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            itemCount
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            itemForRepresentedObjectAt indexPath: IndexPath
        ) -> NSCollectionViewItem {
            let item = NSCollectionViewItem()
            item.view = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
            return item
        }

        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
            deselectedBatches.append(indexPaths)
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            selectedBatches.append(indexPaths)
        }
    }

    // MARK: - SpringLoadingBridge

    @MainActor
    @Test("SpringLoadingBridge forwards enter, update, highlight, activate, and exit with default semantics")
    func springLoadingBridgeDefaultLifecycle() {
        var resolvedTarget: String? = "folder-a"
        var refreshCount = 0
        var activatedTargets: [String] = []

        let bridge = SpringLoadingBridge<String>(
            resolveTarget: { _ in resolvedTarget },
            onRefresh: { refreshCount += 1 },
            onActivate: { activatedTargets.append($0) }
        )
        let info = MockDraggingInfo()

        #expect(bridge.springLoadingEntered(info) == [.enabled])
        #expect(bridge.target == "folder-a")
        #expect(refreshCount == 1)

        // Updating with the same target does not reset spring-loading or trigger a redundant refresh.
        #expect(bridge.springLoadingUpdated(info) == [.enabled])
        #expect(info.resetSpringLoadingCount == 0)
        #expect(refreshCount == 1)

        // Updating to a new target resets spring-loading and refreshes.
        resolvedTarget = "folder-b"
        #expect(bridge.springLoadingUpdated(info) == [.enabled])
        #expect(bridge.target == "folder-b")
        #expect(info.resetSpringLoadingCount == 1)
        #expect(refreshCount == 2)

        // Highlight changes refresh only when the value actually changes.
        info.mockHighlight = .emphasized
        bridge.springLoadingHighlightChanged(info)
        #expect(bridge.highlight == .emphasized)
        #expect(refreshCount == 3)
        bridge.springLoadingHighlightChanged(info)
        #expect(refreshCount == 3)

        // Deactivation refreshes without firing onActivate; activation fires onActivate.
        bridge.springLoadingActivated(false, draggingInfo: info)
        #expect(activatedTargets.isEmpty)
        #expect(refreshCount == 4)

        bridge.springLoadingActivated(true, draggingInfo: info)
        #expect(activatedTargets == ["folder-b"])
        #expect(refreshCount == 5)

        // Exit clears state and refreshes; repeated empty exit still refreshes under default semantics.
        bridge.springLoadingExited(info)
        #expect(bridge.target == nil)
        #expect(bridge.highlight == .none)
        #expect(refreshCount == 6)

        bridge.springLoadingExited(info)
        #expect(refreshCount == 7)
    }

    @MainActor
    @Test("SpringLoadingBridge preserves FileListView exit-before-activate and no-op empty exit semantics")
    func springLoadingBridgeFileListSemantics() {
        var resolvedTarget: Int? = 2
        var events: [String] = []
        var bridgeRef: SpringLoadingBridge<Int>?

        let bridge = SpringLoadingBridge<Int>(
            refreshOnEnter: false,
            refreshOnEmptyExit: false,
            exitBeforeActivate: true,
            resolveTarget: { _ in resolvedTarget },
            onRefresh: { events.append("refresh") },
            onActivate: { row in
                let clearedBeforeActivate = (bridgeRef?.target == nil && bridgeRef?.highlight == NSSpringLoadingHighlight.none)
                events.append("activate:\(row):cleared=\(clearedBeforeActivate)")
            }
        )
        bridgeRef = bridge
        let info = MockDraggingInfo()

        // Enter does not refresh when refreshOnEnter is false.
        #expect(bridge.springLoadingEntered(info) == [.enabled])
        #expect(events.isEmpty)

        info.mockHighlight = .standard
        bridge.springLoadingHighlightChanged(info)
        #expect(events == ["refresh"])

        // Activate(false) does not exit or refresh.
        bridge.springLoadingActivated(false, draggingInfo: info)
        #expect(events == ["refresh"])
        #expect(bridge.target == 2)

        // Activate(true) exits and refreshes before invoking onActivate.
        bridge.springLoadingActivated(true, draggingInfo: info)
        #expect(events == ["refresh", "refresh", "activate:2:cleared=true"])
        #expect(bridge.target == nil)

        // Exiting when already cleared does not trigger an extra refresh.
        bridge.springLoadingExited(info)
        #expect(events.count == 3)

        // Exiting when active does trigger a refresh.
        resolvedTarget = 4
        #expect(bridge.springLoadingEntered(info) == [.enabled])
        bridge.springLoadingExited(info)
        #expect(events.count == 4)
        #expect(events.last == "refresh")
    }

    // MARK: - TableRowHoverController

    @MainActor
    @Test("TableRowHoverController tracks hover state, custom resolution, scroll, and window resignation")
    func tableRowHoverControllerLifecycle() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 120),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        let table = NSTableView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("col"))
        column.width = 240
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 24
        table.intercellSpacing = .zero

        let ds = SimpleTableDataSourceDelegate(rowCount: 3)
        table.dataSource = ds
        table.delegate = ds
        scrollView.documentView = table
        window.contentView = scrollView
        table.reloadData()
        window.layoutIfNeeded()
        let row0 = try #require(table.rowView(atRow: 0, makeIfNecessary: true) as? FileListRowView)
        let row1 = try #require(table.rowView(atRow: 1, makeIfNecessary: true) as? FileListRowView)
        let row2 = try #require(table.rowView(atRow: 2, makeIfNecessary: true) as? FileListRowView)

        let controller = TableRowHoverController(tableView: table)
        controller.handleSuperviewChanged()
        controller.handleWindowWillChange(to: window)

        var notifiedRows: [Int] = []
        var exitCount = 0
        controller.onHoverRowChanged = { notifiedRows.append($0) }
        controller.onHoverExited = { exitCount += 1 }

        // Hover over row 0 updates row 0's HoverableRowView.
        let row0Mid = NSPoint(x: 20, y: table.rect(ofRow: 0).midY)
        controller.updateHover(at: row0Mid)
        #expect(controller.hoveredRow == 0)
        #expect(row0.isHovered == true)
        #expect(notifiedRows == [0])

        // Moving to row 1 clears row 0 and hovers row 1.
        let row1Mid = NSPoint(x: 20, y: table.rect(ofRow: 1).midY)
        controller.updateHover(at: row1Mid)
        #expect(controller.hoveredRow == 1)
        #expect(row0.isHovered == false)
        #expect(row1.isHovered == true)
        #expect(notifiedRows == [0, 1])

        // Scroll invalidation clears hover without calling onHoverExited.
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        #expect(controller.hoveredRow == -1)
        #expect(row1.isHovered == false)
        #expect(exitCount == 0)

        // Custom resolver can decouple visual hover (-1) from notified row (2).
        controller.resolveHover = { _, candidate, _ in
            candidate == 2 ? TableRowHoverResolution(hoveredRow: -1, notifiedRow: 2) : .none
        }
        let row2Mid = NSPoint(x: 20, y: table.rect(ofRow: 2).midY)
        controller.updateHover(at: row2Mid)
        #expect(controller.hoveredRow == -1)
        #expect(row2.isHovered == false)
        #expect(notifiedRows == [0, 1, 2])

        // Window resign-key clears hover and fires onHoverExited.
        controller.resolveHover = nil
        controller.updateHover(at: row0Mid)
        #expect(controller.hoveredRow == 0)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(controller.hoveredRow == -1)
        #expect(exitCount == 1)

        // Explicit mouse exit clears hover and fires onHoverExited.
        controller.updateHover(at: row1Mid)
        #expect(controller.hoveredRow == 1)
        controller.handleMouseExited()
        #expect(controller.hoveredRow == -1)
        #expect(exitCount == 2)
    }

    // MARK: - FileBrowserCollectionView

    @MainActor
    @Test("FileBrowserCollectionView menu(for:) notifies delegate with previously selected index paths before deselecting")
    func fileBrowserCollectionViewMenuDeselection() throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 320),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        let collectionView = FileBrowserCollectionView(frame: NSRect(x: 0, y: 0, width: 320, height: 320))
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 40, height: 40)
        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = true

        let delegate = RecordingCollectionDelegate(itemCount: 2)
        collectionView.dataSource = delegate
        collectionView.delegate = delegate
        window.contentView = collectionView
        collectionView.reloadData()
        window.layoutIfNeeded()

        var focusCount = 0
        collectionView.onFocused = { focusCount += 1 }

        let initialSelection: Set<IndexPath> = [IndexPath(item: 0, section: 0)]
        collectionView.selectionIndexPaths = initialSelection
        #expect(collectionView.selectionIndexPaths == initialSelection)

        let emptySpaceEvent = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: NSPoint(x: 280, y: 20),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )

        _ = collectionView.menu(for: emptySpaceEvent)
        #expect(focusCount == 1)
        #expect(collectionView.selectionIndexPaths.isEmpty)
        #expect(delegate.deselectedBatches == [initialSelection])

        // Right-clicking empty space again when nothing is selected should not emit an empty deselection batch.
        _ = collectionView.menu(for: emptySpaceEvent)
        #expect(focusCount == 2)
        #expect(delegate.deselectedBatches == [initialSelection])
    }

    @MainActor
    @Test("FileBrowserCollectionView invokes onDropEnded on drag exit, end, and conclude")
    func fileBrowserCollectionViewDragEndCallbacks() {
        _ = NSApplication.shared
        let collectionView = FileBrowserCollectionView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        var dropEndedCount = 0
        collectionView.onDropEnded = { dropEndedCount += 1 }

        let info = MockDraggingInfo()
        collectionView.draggingExited(info)
        collectionView.draggingEnded(info)
        collectionView.concludeDragOperation(info)
        #expect(dropEndedCount == 3)
    }

    // MARK: - FileBrowserTableView

    @MainActor
    @Test("FileBrowserTableView notifies onDropEnded, resets marquee anchor on empty reload, and forwards spring-loading")
    func fileBrowserTableViewDragMarqueeAndSpringLoading() {
        _ = NSApplication.shared
        let table = FileBrowserTableView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("col"))
        column.width = 240
        table.addTableColumn(column)
        let ds = SimpleTableDataSourceDelegate(rowCount: 3)
        table.dataSource = ds
        table.delegate = ds
        table.reloadData()

        // Drag-end callbacks fire onDropEnded.
        var dropEndedCount = 0
        table.onDropEnded = { dropEndedCount += 1 }
        let info = MockDraggingInfo()
        table.draggingExited(info)
        table.draggingEnded(info)
        table.concludeDragOperation(info)
        #expect(dropEndedCount == 3)

        // reloadData preserves anchor when selection is non-empty, and resets when selection is empty.
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        table.marqueeController.noteSingleRowSelection(1)
        table.reloadData()
        #expect(table.marqueeController.selectionAnchorRow == 1)

        table.deselectAll(nil)
        table.reloadData()
        #expect(table.marqueeController.selectionAnchorRow == nil)

        // Spring-loading destination forwarding delegates to SpringLoadingBridge.
        var activatedRow: Int?
        let bridge = SpringLoadingBridge<Int>(
            resolveTarget: { _ in 1 },
            onRefresh: {},
            onActivate: { activatedRow = $0 }
        )
        table.springLoadingDestination = bridge

        #expect(table.springLoadingEntered(info) == [.enabled])
        info.mockHighlight = .emphasized
        table.springLoadingHighlightChanged(info)
        #expect(bridge.highlight == .emphasized)
        table.springLoadingActivated(true, draggingInfo: info)
        #expect(activatedRow == 1)
        table.springLoadingExited(info)
        #expect(bridge.target == nil)
    }
}
