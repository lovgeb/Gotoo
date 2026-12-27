import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("DedupeStudio Invariant & Diagnostics Tests", .serialized)
struct DedupeStudioInvariantAndDiagnosticsTests {

    @MainActor
    private final class RecordedAnnouncement {
        let message: String
        let priority: NSAccessibilityPriorityLevel

        init(message: String, priority: NSAccessibilityPriorityLevel) {
            self.message = message
            self.priority = priority
        }
    }

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [RecordedAnnouncement] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append(RecordedAnnouncement(message: message, priority: priority))
        }
    }

    @MainActor
    private final class VirtualClock {
        var now = Date(timeIntervalSince1970: 1_700_000_000)

        func advance(by seconds: TimeInterval) {
            now = now.addingTimeInterval(seconds)
        }
    }

    @MainActor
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

    @MainActor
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

    @MainActor
    private func findFirst<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let found = findFirst(ofType: type, in: subview) {
                return found
            }
        }
        return nil
    }

    @MainActor
    private func findAll<T: NSView>(ofType type: T.Type, in root: NSView) -> [T] {
        var matches: [T] = []
        if let match = root as? T {
            matches.append(match)
        }
        for subview in root.subviews {
            matches.append(contentsOf: findAll(ofType: type, in: subview))
        }
        return matches
    }

    @MainActor
    private func cellView(for controller: DedupeStudioWindowController, row: Int) -> NSView? {
        let table = controller.tableViewForTesting
        return controller.tableView(table, viewFor: table.tableColumns.first, row: row)
    }

    @MainActor
    @Test("DedupeStudio disables sole keeper checkbox, rejects 0-keeper toggle, and swaps badges accurately")
    func keeperInvariantAndBadgePrecedence() throws {
        let dir = FileManager.default.temporaryDirectory
        let itemA = DuplicateGroup.Item(
            url: dir.appendingPathComponent("keeper.png"),
            sizeBytes: 2048,
            similarity: 1.0,
            isRecommendedKeeper: true,
            selectedForTrash: false
        )
        let itemB = DuplicateGroup.Item(
            url: dir.appendingPathComponent("copy.png"),
            sizeBytes: 2048,
            similarity: 0.98,
            isRecommendedKeeper: false,
            selectedForTrash: true
        )
        let group = DuplicateGroup(kind: .exactByte, title: "keeper.png (2)", items: [itemA, itemB])

        let h = makeAnnouncementHarness()
        let controller = DedupeStudioWindowController(directory: dir, precomputedGroups: [group], embedded: true)
        controller.announcementService = h.service

        // Row 0 is header; row 1 is itemA (sole remaining keeper); row 2 is itemB (selected for trash)
        let row1Cell = try #require(cellView(for: controller, row: 1))
        let row1Check = try #require(findFirst(ofType: GotooCheckBox.self, in: row1Cell))
        let row1Badge = try #require(findFirst(ofType: GotooStatusBadge.self, in: row1Cell))
        #expect(row1Check.isChecked == false)
        #expect(row1Check.isEnabled == false)
        #expect(row1Badge.text == "建议保留")

        let row2Cell = try #require(cellView(for: controller, row: 2))
        let row2Check = try #require(findFirst(ofType: GotooCheckBox.self, in: row2Cell))
        let row2Badge = try #require(findFirst(ofType: GotooStatusBadge.self, in: row2Cell))
        #expect(row2Check.isChecked == true)
        #expect(row2Check.isEnabled == true)
        #expect(row2Badge.text.contains("移入废纸篓"))

        // Programmatically attempting to check the sole remaining keeper must be rejected and announced
        controller.triggerToggleTrashItemForTesting(rowIndex: 1, isChecked: true)
        h.scheduler.advance(by: 0.25)
        #expect(controller.groupsForTesting[0].items[0].selectedForTrash == false)
        #expect(h.poster.posted.contains { $0.priority == .medium && !$0.message.isEmpty })

        // Uncheck itemB -> now both copies are kept, so itemA's checkbox becomes enabled
        controller.triggerToggleTrashItemForTesting(rowIndex: 2, isChecked: false)
        #expect(controller.groupsForTesting[0].items[1].selectedForTrash == false)

        let row1AfterUncheck = try #require(cellView(for: controller, row: 1))
        let row1CheckEnabled = try #require(findFirst(ofType: GotooCheckBox.self, in: row1AfterUncheck))
        #expect(row1CheckEnabled.isEnabled == true)

        // Now check the recommended keeper (itemA) -> badge must switch to red Trash badge with strikethrough,
        // and itemB becomes the sole remaining keeper with a disabled checkbox and distinct kept badge
        controller.triggerToggleTrashItemForTesting(rowIndex: 1, isChecked: true)
        #expect(controller.groupsForTesting[0].items[0].selectedForTrash == true)
        #expect(controller.groupsForTesting[0].items[1].selectedForTrash == false)

        let row1Trashed = try #require(cellView(for: controller, row: 1))
        let row1TrashedBadge = try #require(findFirst(ofType: GotooStatusBadge.self, in: row1Trashed))
        #expect(row1TrashedBadge.text.contains("移入废纸篓"))
        #expect(row1TrashedBadge.text != "建议保留")
        let row1TextFields = findAll(ofType: NSTextField.self, in: row1Trashed)
        let hasStrikethrough = row1TextFields.contains { field in
            let attr = field.attributedStringValue
            guard attr.length > 0 else { return false }
            let val = attr.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) as? Int
            return val == NSUnderlineStyle.single.rawValue
        }
        #expect(hasStrikethrough)

        let row2SoleKeeper = try #require(cellView(for: controller, row: 2))
        let row2SoleCheck = try #require(findFirst(ofType: GotooCheckBox.self, in: row2SoleKeeper))
        let row2SoleBadge = try #require(findFirst(ofType: GotooStatusBadge.self, in: row2SoleKeeper))
        #expect(row2SoleCheck.isChecked == false)
        #expect(row2SoleCheck.isEnabled == false)
        #expect(
            row2SoleBadge.text
                == GotooL10n.text("dedupeStudio.badge.soleKeeper", defaultValue: "Kept (Last Copy)")
        )
    }

    @MainActor
    @Test("DedupeStudio distinguishes read errors, partial scans, and verified clean scans")
    func scanDiagnosticsPresentation() {
        let dir = FileManager.default.temporaryDirectory
        let h = makeAnnouncementHarness()
        let controller = DedupeStudioWindowController(directory: dir, precomputedGroups: [], embedded: true)
        controller.announcementService = h.service

        // 1. Read error state
        controller.applyScanResultForTesting(
            DedupeScanResult(
                groups: [],
                scannedFileCount: 0,
                skippedUnreadableCount: 0,
                rootReadError: "Operation not permitted",
                fileLimitHit: false,
                imageLimitHit: false,
                maxFiles: 500,
                maxImages: 100
            )
        )
        #expect(controller.emptyStateBoxForTesting.isHidden == false)
        #expect(controller.emptyStateBoxForTesting.currentSymbolNameForTesting == "exclamationmark.triangle")
        #expect(controller.emptyStateBoxForTesting.titleLabelForTesting.stringValue != "未发现重复文件")
        #expect(controller.emptyStateBoxForTesting.subtitleLabelForTesting.stringValue.contains("Operation not permitted"))
        #expect(h.poster.posted.last?.priority == .high)

        // 2. Partial scan with zero matches
        controller.applyScanResultForTesting(
            DedupeScanResult(
                groups: [],
                scannedFileCount: 500,
                skippedUnreadableCount: 0,
                rootReadError: nil,
                fileLimitHit: true,
                imageLimitHit: false,
                maxFiles: 500,
                maxImages: 100
            )
        )
        h.scheduler.advance(by: 0.25)
        #expect(controller.emptyStateBoxForTesting.isHidden == false)
        #expect(controller.emptyStateBoxForTesting.currentSymbolNameForTesting == "exclamationmark.circle")
        #expect(controller.emptyStateBoxForTesting.titleLabelForTesting.stringValue != "未发现重复文件")
        #expect(controller.emptyStateBoxForTesting.subtitleLabelForTesting.stringValue.contains("500"))

        // 3. Partial scan with non-empty groups shows concise cue in statusLabel and detail tooltip
        let group = DuplicateGroup(
            kind: .exactByte,
            title: "dup.txt (2)",
            items: [
                DuplicateGroup.Item(
                    url: dir.appendingPathComponent("dup1.txt"),
                    sizeBytes: 1024,
                    isRecommendedKeeper: true,
                    selectedForTrash: false
                ),
                DuplicateGroup.Item(
                    url: dir.appendingPathComponent("dup2.txt"),
                    sizeBytes: 1024,
                    isRecommendedKeeper: false,
                    selectedForTrash: true
                ),
            ]
        )
        controller.applyScanResultForTesting(
            DedupeScanResult(
                groups: [group],
                scannedFileCount: 150,
                skippedUnreadableCount: 2,
                rootReadError: nil,
                fileLimitHit: false,
                imageLimitHit: true,
                maxFiles: 500,
                maxImages: 100
            )
        )
        #expect(controller.emptyStateBoxForTesting.isHidden == true)
        #expect(controller.statusLabelForTesting.isHidden == false)
        let partialCue = GotooL10n.text("dedupeStudio.status.partialScanCue", defaultValue: "Partial scan")
        #expect(controller.statusLabelForTesting.stringValue.contains(partialCue))
        let tooltip = controller.statusLabelForTesting.toolTip ?? ""
        #expect(tooltip.contains("100"))
        #expect(tooltip.contains("2"))

        // 4. Verified clean scan restores checkmark.seal and "未发现重复文件"
        controller.applyScanResultForTesting(
            DedupeScanResult(
                groups: [],
                scannedFileCount: 12,
                skippedUnreadableCount: 0,
                rootReadError: nil,
                fileLimitHit: false,
                imageLimitHit: false,
                maxFiles: 500,
                maxImages: 100
            )
        )
        h.scheduler.advance(by: 0.25)
        #expect(controller.emptyStateBoxForTesting.currentSymbolNameForTesting == "checkmark.seal")
        #expect(controller.emptyStateBoxForTesting.titleLabelForTesting.stringValue == "未发现重复文件")
    }
}
