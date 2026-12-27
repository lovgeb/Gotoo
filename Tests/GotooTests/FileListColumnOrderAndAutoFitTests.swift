import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("FileListView Column Order & Auto-Fit Tests", .serialized)
struct FileListColumnOrderAndAutoFitTests {

    @Test("UserSettings listColumnOrder and autoFitNameColumnOnOpen decode defaults, normalize, and round-trip")
    func settingsColumnOrderNormalizationAndRoundTrip() throws {
        // Legacy JSON missing new keys decodes cleanly with canonical defaults
        let legacyJSON = """
            {
                "visibleListColumns": ["name", "size", "date"]
            }
            """
        let decodedLegacy = try JSONDecoder().decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.listColumnOrder == UserSettings.defaultListColumnOrder)
        #expect(decodedLegacy.autoFitNameColumnOnOpen == false)

        // Normalization strips unknown IDs, deduplicates repeated IDs, and appends missing canonical IDs
        let dirtyJSON = """
            {
                "listColumnOrder": ["size", "unknownCol", "name", "size", "tags"],
                "autoFitNameColumnOnOpen": true
            }
            """
        let decodedDirty = try JSONDecoder().decode(UserSettings.self, from: Data(dirtyJSON.utf8))
        #expect(decodedDirty.autoFitNameColumnOnOpen == true)
        #expect(decodedDirty.listColumnOrder.prefix(3) == ["size", "name", "tags"])
        #expect(decodedDirty.listColumnOrder.count == UserSettings.defaultListColumnOrder.count)
        #expect(Set(decodedDirty.listColumnOrder) == Set(UserSettings.defaultListColumnOrder))
        #expect(!decodedDirty.listColumnOrder.contains("unknownCol"))

        // Round-trip preserves custom order and opt-in auto-fit flag
        let encoded = try JSONEncoder().encode(decodedDirty)
        let roundTripped = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(roundTripped.listColumnOrder == decodedDirty.listColumnOrder)
        #expect(roundTripped.autoFitNameColumnOnOpen == true)
    }

    @MainActor
    @Test("FileListView initializes persisted column order, enables reordering/resizing, and saves tableViewColumnDidMove")
    func fileListViewPersistsColumnOrderOnMove() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let prevSettings = state.settings
        defer { state.updateSettings { $0 = prevSettings } }

        let customOrder = [
            "size",
            "name",
            "date",
            "kind",
            "location",
            "created",
            "dateAdded",
            "availability",
            "sizeOnDisk",
            "tags",
            "comments",
        ]
        state.updateSettings { s in
            s.visibleListColumns = ["name", "size", "kind", "date"]
            s.listColumnOrder = customOrder
            s.autoCloseListColumns = false
            s.autoFitNameColumnOnOpen = false
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 920, height: 320))
        listView.layoutSubtreeIfNeeded()

        let table = listView.tableViewForTesting
        #expect(table.allowsColumnReordering == true)
        #expect(table.tableColumns.map(\.identifier.rawValue) == customOrder)
        let allAllowUserResize = table.tableColumns.allSatisfy { $0.resizingMask.contains(.userResizingMask) }
        #expect(allAllowUserResize == true)

        // Move "date" (index 2) to index 0 and notify delegate
        table.moveColumn(2, toColumn: 0)
        listView.tableViewColumnDidMove(Notification(name: NSTableView.columnDidMoveNotification, object: table))

        let persisted = state.settings.listColumnOrder
        #expect(persisted.first == "date")
        #expect(persisted.count == UserSettings.defaultListColumnOrder.count)

        // New FileListView instance inherits the persisted order
        let secondListView = FileListView(frame: NSRect(x: 0, y: 0, width: 920, height: 320))
        #expect(secondListView.tableViewForTesting.tableColumns.map(\.identifier.rawValue) == persisted)
    }

    @MainActor
    @Test("Inline rename and blank-row hit-testing work when name column is moved off index 0")
    func inlineRenameAndBlankRowHitTestingWithMovedNameColumn() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let prevSettings = state.settings
        defer { state.updateSettings { $0 = prevSettings } }

        let movedOrder = UserSettings.normalizeListColumnOrder(["size", "name", "kind", "date"])
        state.updateSettings { s in
            s.visibleListColumns = ["name", "size", "kind", "date"]
            s.listColumnOrder = movedOrder
            s.autoCloseListColumns = false
            s.autoFitNameColumnOnOpen = false
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 920, height: 320))
        let entry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/QuarterlyReport.pdf"),
            name: "QuarterlyReport.pdf",
            isDirectory: false
        )
        listView.setEntries([entry], sortKey: .name, ascending: true)
        listView.layoutSubtreeIfNeeded()

        let table = listView.tableViewForTesting
        let nameColIdx = table.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        #expect(nameColIdx == 1)

        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        #expect(listView.startInlineRename() == true)

        let nameCell = try #require(listView.nameCellForTesting(at: 0, makeIfNecessary: true))
        nameCell.layoutSubtreeIfNeeded()

        // Clicking inside column 0 ("size") counts as blank row area
        let sizeCellRect = table.frameOfCell(atColumn: 0, row: 0)
        let pointInSizeCol = NSPoint(x: sizeCellRect.midX, y: sizeCellRect.midY)
        #expect(listView.isBlankRowPointForTesting(row: 0, point: pointInSizeCol) == true)

        // Clicking directly on the icon inside the moved "name" column is NOT blank
        let iconCenterInCell = NSPoint(x: nameCell.iconViewFrameForTesting.midX, y: nameCell.iconViewFrameForTesting.midY)
        let iconCenterInTable = table.convert(iconCenterInCell, from: nameCell)
        #expect(listView.isBlankRowPointForTesting(row: 0, point: iconCenterInTable) == false)
    }

    @MainActor
    @Test("GotooTableHeaderView divider hit-testing and auto-fit clamp and preserve column widths")
    func headerDividerHitTestingAndColumnAutoFit() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let prevSettings = state.settings
        defer { state.updateSettings { $0 = prevSettings } }

        state.updateSettings { s in
            s.visibleListColumns = ["name", "size", "kind", "date"]
            s.listColumnOrder = UserSettings.defaultListColumnOrder
            s.autoCloseListColumns = false
            s.autoFitNameColumnOnOpen = false
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 880, height: 320))
        let entries = [
            FileEntry(url: URL(fileURLWithPath: "/tmp/a.txt"), name: "a.txt", isDirectory: false),
            FileEntry(url: URL(fileURLWithPath: "/tmp/b.txt"), name: "b.txt", isDirectory: false),
        ]
        listView.setEntries(entries, sortKey: .name, ascending: true)
        listView.layoutSubtreeIfNeeded()

        let table = listView.tableViewForTesting
        let headerView = try #require(table.headerView as? GotooTableHeaderView)
        let nameIdx = table.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        let nameRect = headerView.headerRect(ofColumn: nameIdx)

        // Divider hit within 6pt of right edge succeeds; middle of header misses
        #expect(headerView.dividerColumnIndex(at: NSPoint(x: nameRect.maxX - 3, y: nameRect.midY)) == nameIdx)
        #expect(headerView.dividerColumnIndex(at: NSPoint(x: nameRect.midX, y: nameRect.midY)) == nil)

        // Trigger divider double-click callback on "name" with short filenames -> shrinks below initial fill width
        let initialNameWidth = table.tableColumns[nameIdx].width
        headerView.onDividerDoubleClick?(nameIdx)
        let fittedNameWidth = table.tableColumns[nameIdx].width
        #expect(fittedNameWidth < initialNameWidth)
        #expect(fittedNameWidth >= 120)

        // Subsequent layout pass preserves the auto-fitted width and keeps total visible width <= availW
        listView.syncColumnsFromSettings()
        #expect(abs(table.tableColumns[nameIdx].width - fittedNameWidth) < 0.5)
        let totalVisibleWidth = table.tableColumns.filter { !$0.isHidden }.reduce(CGFloat(0)) { $0 + $1.width }
        #expect(totalVisibleWidth <= 880)
    }

    @MainActor
    @Test("Manual column resize is preserved across syncColumnsAndLayout and never exceeds viewport width")
    func manualResizePreservedAcrossLayoutPasses() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let prevSettings = state.settings
        defer { state.updateSettings { $0 = prevSettings } }

        state.updateSettings { s in
            s.visibleListColumns = ["name", "size", "kind", "date"]
            s.listColumnOrder = UserSettings.defaultListColumnOrder
            s.autoCloseListColumns = false
            s.autoFitNameColumnOnOpen = false
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 900, height: 320))
        listView.layoutSubtreeIfNeeded()

        let table = listView.tableViewForTesting
        let sizeIdx = table.column(withIdentifier: NSUserInterfaceItemIdentifier("size"))
        let sizeCol = table.tableColumns[sizeIdx]

        // Simulate user dragging "size" column to 150pt
        sizeCol.width = 150
        listView.tableViewColumnDidResize(
            Notification(
                name: NSTableView.columnDidResizeNotification,
                object: table,
                userInfo: ["NSTableColumn": sizeCol]
            )
        )

        // Trigger additional layout passes -> resized width must stick
        listView.syncColumnsFromSettings()
        listView.layoutSubtreeIfNeeded()

        #expect(abs(sizeCol.width - 150) < 0.5)
        let totalVisibleWidth = table.tableColumns.filter { !$0.isHidden }.reduce(CGFloat(0)) { $0 + $1.width }
        #expect(totalVisibleWidth <= 900)
    }

    @MainActor
    @Test("autoFitNameColumnOnOpen fits name column on folder open without overriding manual width")
    func autoFitNameColumnOnOpenRespectsManualOverride() throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let prevSettings = state.settings
        defer { state.updateSettings { $0 = prevSettings } }

        state.updateSettings { s in
            s.visibleListColumns = ["name", "size", "kind", "date"]
            s.listColumnOrder = UserSettings.defaultListColumnOrder
            s.autoCloseListColumns = false
            s.autoFitNameColumnOnOpen = true
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 960, height: 320))
        listView.layoutSubtreeIfNeeded()

        let table = listView.tableViewForTesting
        let nameIdx = table.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        let nameCol = table.tableColumns[nameIdx]

        let shortEntries = [
            FileEntry(url: URL(fileURLWithPath: "/tmp/a.md"), name: "a.md", isDirectory: false)
        ]
        listView.setEntries(shortEntries, sortKey: .name, ascending: true)
        let shortFitWidth = nameCol.width

        let longEntries = [
            FileEntry(
                url: URL(fileURLWithPath: "/tmp/ThisIsAMuchLongerFilenameForTestingAutoFitBehavior.swift"),
                name: "ThisIsAMuchLongerFilenameForTestingAutoFitBehavior.swift",
                isDirectory: false
            )
        ]
        listView.setEntries(longEntries, sortKey: .name, ascending: true)
        let longFitWidth = nameCol.width
        #expect(longFitWidth > shortFitWidth)

        // Manual resize of "name" must NOT be overwritten on subsequent folder opens
        nameCol.width = 210
        listView.tableViewColumnDidResize(
            Notification(
                name: NSTableView.columnDidResizeNotification,
                object: table,
                userInfo: ["NSTableColumn": nameCol]
            )
        )
        listView.setEntries(shortEntries, sortKey: .name, ascending: true)
        #expect(abs(nameCol.width - 210) < 0.5)

        // Empty directory falls back cleanly without crashing
        listView.setEntries([], sortKey: .name, ascending: true)
        let totalVisibleWidth = table.tableColumns.filter { !$0.isHidden }.reduce(CGFloat(0)) { $0 + $1.width }
        #expect(totalVisibleWidth <= 960)
    }
}
