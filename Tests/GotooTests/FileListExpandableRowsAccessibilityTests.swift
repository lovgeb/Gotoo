import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("File List Expandable Rows Accessibility Tests", .serialized)
@MainActor
struct FileListExpandableRowsAccessibilityTests {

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

    private final class VirtualClock {
        var now: Date

        init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.now = start
        }
    }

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

        var pendingCount: Int {
            entries.filter { !$0.isCancelled }.count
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

    private func makeAnnouncementHarness() -> (
        service: AccessibilityAnnouncementService,
        poster: MockAnnouncementPoster,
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
        return (service, poster, scheduler)
    }

    private func makeTempDir(prefix: String = "gotoo-a11y-list") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. FileListRowView Opt-In Outline Row Semantics

    @Test("FileListRowView retains default NSTableRowView semantics when tree metadata is unset and resets on prepareForReuse")
    func rowViewTreeMetadataIsOptInAndResetsOnReuse() {
        _ = NSApplication.shared
        let baseline = NSTableRowView(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
        let rowView = FileListRowView(frame: NSRect(x: 0, y: 0, width: 300, height: 28))

        #expect(rowView.accessibilitySubrole() == baseline.accessibilitySubrole())
        #expect(rowView.accessibilityDisclosureLevel() == baseline.accessibilityDisclosureLevel())
        #expect(rowView.isAccessibilityExpanded() == baseline.isAccessibilityExpanded())
        #expect(rowView.accessibilityDisclosedByRow() == nil)

        let childRow = FileListRowView(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
        let parentRow = FileListRowView(frame: NSRect(x: 0, y: 0, width: 300, height: 28))
        rowView.configureTreeAccessibility(
            depth: 2,
            isExpanded: true,
            disclosedRowsProvider: { [childRow] },
            disclosedByRowProvider: { parentRow }
        )

        #expect(rowView.accessibilitySubrole() == .outlineRow)
        #expect(rowView.accessibilityDisclosureLevel() == 2)
        #expect(rowView.isAccessibilityExpanded() == true)
        let disclosed = rowView.accessibilityDisclosedRows() as? [NSTableRowView]
        #expect(disclosed?.count == 1)
        #expect(disclosed?.first === childRow)
        #expect((rowView.accessibilityDisclosedByRow() as? NSTableRowView) === parentRow)

        rowView.prepareForReuse()

        #expect(rowView.accessibilityTreeDepth == nil)
        #expect(rowView.accessibilityTreeExpanded == nil)
        #expect(rowView.accessibilitySubrole() == baseline.accessibilitySubrole())
        #expect(rowView.accessibilityDisclosureLevel() == baseline.accessibilityDisclosureLevel())
        #expect(rowView.isAccessibilityExpanded() == baseline.isAccessibilityExpanded())
        #expect(rowView.accessibilityDisclosedByRow() == nil)
    }

    @Test("FileListView populates outline row depth, expanded state, parent-child links, and posts row notifications")
    func fileListExposesOutlineSemanticsAndPostsRowNotifications() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-a11y-tree")
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("Projects", isDirectory: true)
        let childFile = folder.appendingPathComponent("spec.md")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("# Spec".utf8).write(to: childFile)

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        let harness = makeAnnouncementHarness()
        listView.announcementService = harness.service
        listView.currentDirectory = root
        let entries = FileService.loadEntries(at: root, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()

        let collapsedRow = try #require(listView.rowViewForTesting(at: 0))
        #expect(collapsedRow.accessibilitySubrole() == .outlineRow)
        #expect(collapsedRow.accessibilityDisclosureLevel() == 0)
        #expect(collapsedRow.isAccessibilityExpanded() == false)
        let collapsedChildren = try #require(collapsedRow.accessibilityDisclosedRows() as? [NSTableRowView])
        #expect(collapsedChildren.isEmpty)
        #expect(collapsedRow.accessibilityDisclosedByRow() == nil)

        listView.clearPostedRowAccessibilityNotificationsForTesting()
        listView.toggleFolderExpansionForTesting(at: 0, recursive: false)
        await listView.waitForPendingExpansionsForTesting()
        listView.layoutSubtreeIfNeeded()

        #expect(listView.postedRowAccessibilityNotificationsForTesting.contains(.rowExpanded))

        let expandedParentRow = try #require(listView.rowViewForTesting(at: 0))
        let childRow = try #require(listView.rowViewForTesting(at: 1))
        #expect(expandedParentRow.accessibilitySubrole() == .outlineRow)
        #expect(expandedParentRow.accessibilityDisclosureLevel() == 0)
        #expect(expandedParentRow.isAccessibilityExpanded() == true)
        let disclosedRows = try #require(expandedParentRow.accessibilityDisclosedRows() as? [NSTableRowView])
        #expect(disclosedRows.count == 1)
        #expect(disclosedRows.first === childRow)

        #expect(childRow.accessibilitySubrole() == .outlineRow)
        #expect(childRow.accessibilityDisclosureLevel() == 1)
        #expect(childRow.isAccessibilityExpanded() == false)
        let disclosedBy = childRow.accessibilityDisclosedByRow() as? NSTableRowView
        #expect(disclosedBy === expandedParentRow)

        listView.clearPostedRowAccessibilityNotificationsForTesting()
        listView.toggleFolderExpansionForTesting(at: 0, recursive: false)
        listView.layoutSubtreeIfNeeded()

        #expect(listView.postedRowAccessibilityNotificationsForTesting.contains(.rowCollapsed))
        let recollapsedRow = try #require(listView.rowViewForTesting(at: 0))
        #expect(recollapsedRow.isAccessibilityExpanded() == false)
        let recollapsedChildren = try #require(recollapsedRow.accessibilityDisclosedRows() as? [NSTableRowView])
        #expect(recollapsedChildren.isEmpty)
    }

    // MARK: - 2. Disclosure Triangle Role, Value, Label, 24pt Target, Non-Overlap & Spinners

    @Test("FileNameCellView configures disclosureTriangle role, boolean value, folder-scoped label, >=24pt target, and non-overlap")
    func disclosureButtonAccessibilityAndTargetGeometry() throws {
        _ = NSApplication.shared
        let folderEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/Reports", isDirectory: true),
            name: "Reports",
            isDirectory: true
        )
        let cell = FileNameCellView(frame: NSRect(x: 0, y: 0, width: 320, height: 28))
        cell.configure(
            entry: folderEntry,
            selected: false,
            showExtension: true,
            depth: 0,
            canExpand: true,
            isExpanded: false,
            isLoading: false
        )
        cell.layoutSubtreeIfNeeded()

        let disclosure = cell.disclosureButtonForTesting
        #expect(disclosure.isBordered == false)
        #expect(disclosure.accessibilityRole() == .disclosureTriangle)
        #expect((disclosure.accessibilityValue() as? Bool) == false)

        let expectedExpandLabel = String(
            format: GotooL10n.text("list.disclosure.expandFolder", defaultValue: "Expand folder %@"),
            "Reports"
        )
        #expect(disclosure.accessibilityLabel() == expectedExpandLabel)

        let disclosureFrame = cell.disclosureButtonFrameForTesting
        let iconFrame = cell.iconViewFrameForTesting
        #expect(disclosureFrame.width >= DesignTokens.minPointerTarget)
        #expect(disclosureFrame.height >= DesignTokens.minPointerTarget)
        #expect(!disclosureFrame.intersects(iconFrame))
        #expect(disclosureFrame.maxX <= iconFrame.minX)

        let disclosureCenter = NSPoint(x: disclosureFrame.midX, y: disclosureFrame.midY)
        #expect(cell.isPointInBlankArea(disclosureCenter) == false)

        cell.configure(
            entry: folderEntry,
            selected: true,
            showExtension: true,
            depth: 1,
            canExpand: true,
            isExpanded: true,
            isLoading: false
        )
        cell.layoutSubtreeIfNeeded()

        #expect((disclosure.accessibilityValue() as? Bool) == true)
        let expectedCollapseLabel = String(
            format: GotooL10n.text("list.disclosure.collapseFolder", defaultValue: "Collapse folder %@"),
            "Reports"
        )
        #expect(disclosure.accessibilityLabel() == expectedCollapseLabel)
        #expect(!cell.disclosureButtonFrameForTesting.intersects(cell.iconViewFrameForTesting))
    }

    @Test("FileNameCellView sets localized accessibility labels on expansionSpinner and transferSpinner")
    func spinnerAccessibilityLabels() {
        _ = NSApplication.shared
        let loadingFolder = FileEntry(
            url: URL(fileURLWithPath: "/tmp/Archive", isDirectory: true),
            name: "Archive",
            isDirectory: true
        )
        let cell = FileNameCellView(frame: NSRect(x: 0, y: 0, width: 320, height: 28))
        cell.configure(
            entry: loadingFolder,
            selected: false,
            showExtension: true,
            depth: 0,
            canExpand: true,
            isExpanded: true,
            isLoading: true
        )
        cell.layoutSubtreeIfNeeded()

        let expectedLoadingLabel = String(
            format: GotooL10n.text("list.expansion.loadingFolder", defaultValue: "Loading folder %@"),
            "Archive"
        )
        #expect(cell.expansionSpinnerForTesting.isHidden == false)
        #expect(cell.expansionSpinnerForTesting.accessibilityLabel() == expectedLoadingLabel)

        let downloadingFile = FileEntry(
            url: URL(fileURLWithPath: "/tmp/Deck.pdf"),
            name: "Deck.pdf",
            isDirectory: false,
            cloudSyncState: .downloading(progress: nil)
        )
        cell.configure(
            entry: downloadingFile,
            selected: false,
            showExtension: true,
            depth: 0,
            canExpand: false,
            isExpanded: false,
            isLoading: false
        )
        let expectedDownloadingLabel = String(
            format: GotooL10n.text("list.transfer.downloadingFile", defaultValue: "Downloading %@"),
            "Deck.pdf"
        )
        #expect(cell.transferSpinnerForTesting.isHidden == false)
        #expect(cell.transferSpinnerForTesting.accessibilityLabel() == expectedDownloadingLabel)

        let uploadingFile = FileEntry(
            url: URL(fileURLWithPath: "/tmp/Notes.txt"),
            name: "Notes.txt",
            isDirectory: false,
            cloudSyncState: .uploading(progress: nil)
        )
        cell.configure(
            entry: uploadingFile,
            selected: false,
            showExtension: true,
            depth: 0,
            canExpand: false,
            isExpanded: false,
            isLoading: false
        )
        let expectedUploadingLabel = String(
            format: GotooL10n.text("list.transfer.uploadingFile", defaultValue: "Uploading %@"),
            "Notes.txt"
        )
        #expect(cell.transferSpinnerForTesting.isHidden == false)
        #expect(cell.transferSpinnerForTesting.accessibilityLabel() == expectedUploadingLabel)
    }

    // MARK: - 3. Debounced .fileList Announcements, Cancellation, Recursive Summary & Caps

    @Test("AccessibilityAnnouncementChannel.fileList uses 0.15s debounce and FileListView announces expand, empty, and collapse")
    func fileListAnnouncementsForExpandEmptyAndCollapse() async throws {
        _ = NSApplication.shared
        #expect(AccessibilityAnnouncementChannel.fileList.defaultDebounceInterval == 0.15)

        let root = try makeTempDir(prefix: "gotoo-a11y-announce")
        defer { try? FileManager.default.removeItem(at: root) }

        let populated = root.appendingPathComponent("Alpha", isDirectory: true)
        let empty = root.appendingPathComponent("EmptyDir", isDirectory: true)
        try FileManager.default.createDirectory(at: populated, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: populated.appendingPathComponent("one.txt"))
        try Data("b".utf8).write(to: populated.appendingPathComponent("two.txt"))

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        let harness = makeAnnouncementHarness()
        listView.announcementService = harness.service
        listView.currentDirectory = root
        let entries = FileService.loadEntries(at: root, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()

        // Expand populated folder
        listView.toggleFolderExpansionForTesting(at: 0, recursive: false)
        await listView.waitForPendingExpansionsForTesting()
        #expect(harness.poster.posted.isEmpty)

        harness.scheduler.advance(by: 0.2)
        #expect(harness.poster.posted.count == 1)
        let expectedPopulated = String(
            format: GotooL10n.text("list.announcement.expandedCount", defaultValue: "Expanded %@, %d items"),
            "Alpha",
            2
        )
        #expect(harness.poster.posted.last?.message == expectedPopulated)
        #expect(harness.poster.posted.last?.priority == .medium)

        // Collapse populated folder
        listView.toggleFolderExpansionForTesting(at: 0, recursive: false)
        harness.scheduler.advance(by: 0.2)
        let expectedCollapsed = String(
            format: GotooL10n.text("list.announcement.collapsedFolder", defaultValue: "Collapsed %@"),
            "Alpha"
        )
        #expect(harness.poster.posted.last?.message == expectedCollapsed)
        #expect(harness.poster.posted.last?.priority == .medium)

        // Expand empty folder
        listView.toggleFolderExpansionForTesting(at: 1, recursive: false)
        await listView.waitForPendingExpansionsForTesting()
        harness.scheduler.advance(by: 0.2)
        let expectedEmpty = String(
            format: GotooL10n.text("list.announcement.expandedEmpty", defaultValue: "Expanded %@, empty folder"),
            "EmptyDir"
        )
        #expect(harness.poster.posted.last?.message == expectedEmpty)
        #expect(harness.poster.posted.last?.priority == .medium)
    }

    @Test("Pending loading announcement is cancelled when switching currentDirectory")
    func pendingLoadingAnnouncementCancelledOnDirectoryChange() throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-a11y-cancel-root")
        let other = try makeTempDir(prefix: "gotoo-a11y-cancel-other")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: other)
        }

        let folder = root.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("doc".utf8).write(to: folder.appendingPathComponent("readme.md"))

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        let harness = makeAnnouncementHarness()
        listView.announcementService = harness.service
        listView.currentDirectory = root
        let entries = FileService.loadEntries(at: root, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()

        listView.toggleFolderExpansionForTesting(at: 0, recursive: false)
        #expect(harness.scheduler.pendingCount == 1)

        // Switch directory before debounce fires -> cancels pending loading announcement
        listView.currentDirectory = other
        #expect(harness.scheduler.pendingCount == 0)

        harness.scheduler.advance(by: 0.5)
        #expect(harness.poster.posted.isEmpty)
    }

    @Test("Option-Right recursive expansion emits a single summary and respects depth and row caps")
    func recursiveExpansionSummaryAndCapAnnouncements() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-a11y-caps")
        defer { try? FileManager.default.removeItem(at: root) }

        let level0 = root.appendingPathComponent("Level0", isDirectory: true)
        let level1 = level0.appendingPathComponent("Level1", isDirectory: true)
        let level2 = level1.appendingPathComponent("Level2", isDirectory: true)
        try FileManager.default.createDirectory(at: level2, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: level0.appendingPathComponent("a.txt"))
        try Data("y".utf8).write(to: level1.appendingPathComponent("b.txt"))

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        let harness = makeAnnouncementHarness()
        listView.announcementService = harness.service
        listView.maxExpansionDepthForTesting = 2
        listView.currentDirectory = root
        let entries = FileService.loadEntries(at: root, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()

        listView.toggleFolderExpansionForTesting(at: 0, recursive: true)
        await listView.waitForPendingExpansionsForTesting()
        harness.scheduler.advance(by: 0.2)

        #expect(harness.poster.posted.count == 1)
        let expectedRecursiveDepth = String(
            format: GotooL10n.text(
                "list.announcement.expandedRecursiveDepthCap",
                defaultValue: "Expanded %@ and subfolders, %d items (maximum nesting depth of %d reached)"
            ),
            "Level0",
            4,
            2
        )
        #expect(harness.poster.posted.last?.message == expectedRecursiveDepth)
        #expect(harness.poster.posted.last?.priority == .medium)

        // Attempting to expand Level2 at depth == maxExpansionDepthForTesting announces depth cap
        var level2Row: Int?
        for row in 0..<listView.displayRowCountForTesting {
            if listView.displayRowMetadataForTesting(at: row)?.entry.name == "Level2" {
                level2Row = row
                break
            }
        }
        let targetDepthRow = try #require(level2Row)
        listView.toggleFolderExpansionForTesting(at: targetDepthRow, recursive: false)
        harness.scheduler.advance(by: 0.2)
        let expectedMaxDepth = String(
            format: GotooL10n.text(
                "list.announcement.maxDepthReached",
                defaultValue: "Cannot expand %@: maximum nesting depth of %d reached"
            ),
            "Level2",
            2
        )
        #expect(harness.poster.posted.last?.message == expectedMaxDepth)

        // Test maxExpandedRows cap announcement
        let rowCapRoot = try makeTempDir(prefix: "gotoo-a11y-rowcap")
        defer { try? FileManager.default.removeItem(at: rowCapRoot) }
        let firstFolder = rowCapRoot.appendingPathComponent("First", isDirectory: true)
        let secondFolder = rowCapRoot.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: firstFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondFolder, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: firstFolder.appendingPathComponent("f1.txt"))
        try Data("2".utf8).write(to: firstFolder.appendingPathComponent("f2.txt"))
        try Data("3".utf8).write(to: secondFolder.appendingPathComponent("s1.txt"))

        let rowCapList = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        let rowCapHarness = makeAnnouncementHarness()
        rowCapList.announcementService = rowCapHarness.service
        rowCapList.maxExpandedRowsForTesting = 2
        rowCapList.currentDirectory = rowCapRoot
        let rowCapEntries = FileService.loadEntries(at: rowCapRoot, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        rowCapList.setEntries(rowCapEntries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        rowCapList.layoutSubtreeIfNeeded()

        rowCapList.toggleFolderExpansionForTesting(at: 0, recursive: false)
        await rowCapList.waitForPendingExpansionsForTesting()
        rowCapHarness.scheduler.advance(by: 0.2)

        // Row 3 is "Second" now that "First" expanded 2 children (hitting the cap of 2)
        rowCapList.toggleFolderExpansionForTesting(at: 3, recursive: false)
        rowCapHarness.scheduler.advance(by: 0.2)
        let expectedMaxRows = String(
            format: GotooL10n.text(
                "list.announcement.maxRowsReached",
                defaultValue: "Cannot expand %@: maximum of %d expanded rows reached"
            ),
            "Second",
            2
        )
        #expect(rowCapHarness.poster.posted.last?.message == expectedMaxRows)
        #expect(rowCapHarness.poster.posted.last?.priority == .medium)
    }

    // MARK: - 4. Inline GotooStatusBadge Tag Scaling (100% / 150% / 200%)

    @Test("Inline GotooStatusBadge tags scale cleanly at 100%, 150%, and 200% text scale without clipping")
    func inlineTagBadgesScaleWithoutClipping() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let taggedEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/Roadmap.md"),
            name: "Roadmap.md",
            isDirectory: false,
            tagNames: ["Urgent"],
            tagColorIndices: ["Urgent": 6]
        )

        var measuredHeights: [CGFloat] = []
        for scale: CGFloat in [1.0, 1.5, 2.0] {
            DesignTokens.configureTextScale(scale)
            let rowHeight = AppState.shared.settings.density.scaledListRowHeight(for: scale, tier: .standard)
            let cell = FileNameCellView(frame: NSRect(x: 0, y: 0, width: 360, height: rowHeight))
            cell.configure(
                entry: taggedEntry,
                selected: false,
                showExtension: true,
                depth: 0,
                canExpand: false,
                isExpanded: false,
                isLoading: false
            )
            cell.layoutSubtreeIfNeeded()

            let badge = try #require(cell.tagBadgesForTesting.first)
            let font = DesignTokens.fontMicro(10)
            let lineHeight = ceil(font.ascender - font.descender)
            let tagStackFrame = cell.tagStackFrameForTesting

            #expect(tagStackFrame.height >= lineHeight)
            #expect(tagStackFrame.height <= rowHeight)
            #expect(badge.frame.height >= lineHeight)
            #expect(badge.frame.height <= rowHeight)
            measuredHeights.append(badge.frame.height)
        }

        #expect(measuredHeights.count == 3)
        #expect(measuredHeights[1] > measuredHeights[0])
        #expect(measuredHeights[2] > measuredHeights[1])
    }
}
