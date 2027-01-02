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
        let recommendedBadge = GotooL10n.text("dedupeStudio.badge.recommendedKeep", defaultValue: "Recommended")
        let trashBadge98 = GotooL10n.format("dedupeStudio.badge.moveToTrashSimilarityFormat", defaultValue: "Trash · %lld%%", Int64(98))
        let trashBadge100 = GotooL10n.format("dedupeStudio.badge.moveToTrashSimilarityFormat", defaultValue: "Trash · %lld%%", Int64(100))
        #expect(row1Check.isChecked == false)
        #expect(row1Check.isEnabled == false)
        #expect(row1Badge.text == recommendedBadge)

        let row2Cell = try #require(cellView(for: controller, row: 2))
        let row2Check = try #require(findFirst(ofType: GotooCheckBox.self, in: row2Cell))
        let row2Badge = try #require(findFirst(ofType: GotooStatusBadge.self, in: row2Cell))
        #expect(row2Check.isChecked == true)
        #expect(row2Check.isEnabled == true)
        #expect(row2Badge.text == trashBadge98)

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
        #expect(row1TrashedBadge.text == trashBadge100)
        #expect(row1TrashedBadge.text != recommendedBadge)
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
        let cleanEmptyTitle = GotooL10n.text("dedupeStudio.empty.title", defaultValue: "No Duplicate Files Found")
        #expect(controller.emptyStateBoxForTesting.isHidden == false)
        #expect(controller.emptyStateBoxForTesting.currentSymbolNameForTesting == "exclamationmark.triangle")
        #expect(controller.emptyStateBoxForTesting.titleLabelForTesting.stringValue != cleanEmptyTitle)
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
        #expect(controller.emptyStateBoxForTesting.titleLabelForTesting.stringValue != cleanEmptyTitle)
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
        #expect(controller.emptyStateBoxForTesting.titleLabelForTesting.stringValue == cleanEmptyTitle)
    }

    @MainActor
    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            ))
    }

    @MainActor
    @Test("DedupeStudio supports Return/Enter reveal, Space Trash toggle with sole-keeper guard, and skips header rows")
    func keyboardRevealAndSpaceToggle() throws {
        let dir = FileManager.default.temporaryDirectory
        let keeperURL = dir.appendingPathComponent("keeper-kb.png")
        let copyURL = dir.appendingPathComponent("copy-kb.png")
        let group = DuplicateGroup(
            kind: .exactByte,
            title: "keeper-kb.png (2)",
            items: [
                DuplicateGroup.Item(
                    url: keeperURL,
                    sizeBytes: 4096,
                    similarity: 1.0,
                    isRecommendedKeeper: true,
                    selectedForTrash: false
                ),
                DuplicateGroup.Item(
                    url: copyURL,
                    sizeBytes: 4096,
                    similarity: 0.99,
                    isRecommendedKeeper: false,
                    selectedForTrash: true
                ),
            ]
        )

        let h = makeAnnouncementHarness()
        let controller = DedupeStudioWindowController(directory: dir, precomputedGroups: [group], embedded: true)
        controller.announcementService = h.service
        let table = try #require(controller.tableViewForTesting as? GotooAccessibleTableView)

        // Header row 0 is not selectable; item rows 1 and 2 are selectable
        #expect(controller.tableView(table, shouldSelectRow: 0) == false)
        #expect(controller.tableView(table, shouldSelectRow: 1) == true)
        #expect(controller.tableView(table, shouldSelectRow: 2) == true)
        #expect(controller.tableView(table, rowViewForRow: 1) is GotooAccessibleTableRowView)

        var revealedURLs: [URL] = []
        controller.onRevealURL = { revealedURLs.append($0) }

        // Pressing Return or Space on a header row must safely no-op
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        table.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(revealedURLs.isEmpty)
        #expect(controller.groupsForTesting[0].items[0].selectedForTrash == false)
        #expect(controller.groupsForTesting[0].items[1].selectedForTrash == true)

        // Plain Return reveals the selected item row
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(revealedURLs == [keeperURL])

        // Modified Return (Cmd+Return) does not trigger reveal
        table.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r", modifiers: .command))
        #expect(revealedURLs == [keeperURL])

        // Numpad Enter (keyCode 76 with .numericPad) reveals the selected item row
        table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 76, characters: "\u{03}", modifiers: .numericPad))
        #expect(revealedURLs == [keeperURL, copyURL])

        // Space on sole remaining keeper (row 1) is blocked by sole-keeper guard and announces status
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        h.scheduler.advance(by: 0.25)
        #expect(controller.groupsForTesting[0].items[0].selectedForTrash == false)
        #expect(h.poster.posted.contains { $0.priority == .medium && !$0.message.isEmpty })

        // Space on copy row (row 2) unchecks it for Trash, then allows row 1 to be toggled to Trash
        table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(controller.groupsForTesting[0].items[1].selectedForTrash == false)

        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(controller.groupsForTesting[0].items[0].selectedForTrash == true)
    }

    @MainActor
    @Test("DedupeStudio associates thresholdLabel with thresholdSlider and updates on value change")
    func thresholdSliderAccessibleLabel() {
        let dir = FileManager.default.temporaryDirectory
        let controller = DedupeStudioWindowController(directory: dir, precomputedGroups: [], embedded: true)
        let label = controller.thresholdLabelForTesting
        let slider = controller.thresholdSliderForTesting

        let threshold86 = GotooL10n.format("dedupeStudio.threshold.labelFormat", defaultValue: "Similarity %lld%%", Int64(86))
        let threshold92 = GotooL10n.format("dedupeStudio.threshold.labelFormat", defaultValue: "Similarity %lld%%", Int64(92))
        #expect((slider.accessibilityTitleUIElement() as? NSObject) === label)
        #expect(slider.accessibilityLabel() == label.stringValue)
        #expect(slider.accessibilityLabel() == threshold86)
        #expect(!(slider.toolTip ?? "").isEmpty)

        slider.doubleValue = 92
        slider.sendAction(slider.action, to: slider.target)
        #expect(label.stringValue == threshold92)
        #expect((slider.accessibilityTitleUIElement() as? NSObject) === label)
        #expect(slider.accessibilityLabel() == threshold92)
    }

    @MainActor
    @Test("DedupeStudio enforces 24pt pointer targets and scales accessoryBar and reused cell fonts to 200%")
    func pointerTargetsAndTextScaling() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let dir = FileManager.default.temporaryDirectory
        let group = DuplicateGroup(
            kind: .exactByte,
            title: "scale.png (2)",
            items: [
                DuplicateGroup.Item(
                    url: dir.appendingPathComponent("scale1.png"),
                    sizeBytes: 1024,
                    similarity: 1.0,
                    isRecommendedKeeper: true,
                    selectedForTrash: false
                ),
                DuplicateGroup.Item(
                    url: dir.appendingPathComponent("scale2.png"),
                    sizeBytes: 1024,
                    similarity: 0.96,
                    isRecommendedKeeper: false,
                    selectedForTrash: true
                ),
            ]
        )

        let controller = DedupeStudioWindowController(directory: dir, precomputedGroups: [group], embedded: true)
        let accessory = controller.embeddedHeaderAccessoryView
        accessory.frame = NSRect(x: 0, y: 0, width: 620, height: 34)
        accessory.layoutSubtreeIfNeeded()

        // 24pt minimum pointer targets on all toolbar buttons
        let minTarget = DesignTokens.minPointerTarget
        #expect(controller.dirPillButtonForTesting.frame.height >= minTarget)
        #expect(controller.recursiveToggleButtonForTesting.frame.width >= minTarget)
        #expect(controller.recursiveToggleButtonForTesting.frame.height >= minTarget)
        #expect(controller.rescanIconButtonForTesting.frame.width >= minTarget)
        #expect(controller.rescanIconButtonForTesting.frame.height >= minTarget)
        #expect(controller.sendToDiffButtonForTesting.frame.height >= minTarget)

        // Capture 100% baseline fonts in accessoryBar and cells
        let baseThresholdFont = try #require(controller.thresholdLabelForTesting.font).pointSize
        let baseStatusFont = try #require(controller.statusLabelForTesting.font).pointSize
        let baseDirFont = try #require(controller.dirPillButtonForTesting.font).pointSize
        let baseSendFont = try #require(controller.sendToDiffButtonForTesting.font).pointSize

        let headerCell100 = try #require(cellView(for: controller, row: 0))
        let headerLabel100 = try #require(findFirst(ofType: NSTextField.self, in: headerCell100))
        let baseHeaderFont = try #require(headerLabel100.font).pointSize

        let itemCell100 = try #require(cellView(for: controller, row: 1))
        let itemFields100 = findAll(ofType: NSTextField.self, in: itemCell100)
        let metaField100 = try #require(itemFields100.first { $0.stringValue.contains("/") })
        let baseMetaFont = try #require(metaField100.font).pointSize

        // Scale to 200% and apply
        DesignTokens.configureTextScale(2.0)
        controller.applyTextScale()
        accessory.frame = NSRect(x: 0, y: 0, width: 760, height: 64)
        accessory.layoutSubtreeIfNeeded()

        #expect((controller.thresholdLabelForTesting.font?.pointSize ?? 0) > baseThresholdFont * 1.5)
        #expect((controller.statusLabelForTesting.font?.pointSize ?? 0) > baseStatusFont * 1.5)
        #expect((controller.dirPillButtonForTesting.font?.pointSize ?? 0) > baseDirFont * 1.5)
        #expect((controller.sendToDiffButtonForTesting.font?.pointSize ?? 0) > baseSendFont * 1.5)

        let headerCell200 = try #require(cellView(for: controller, row: 0))
        let headerLabel200 = try #require(findFirst(ofType: NSTextField.self, in: headerCell200))
        #expect((headerLabel200.font?.pointSize ?? 0) > baseHeaderFont * 1.5)

        let itemCell200 = try #require(cellView(for: controller, row: 1))
        let itemFields200 = findAll(ofType: NSTextField.self, in: itemCell200)
        let metaField200 = try #require(itemFields200.first { $0.stringValue.contains("/") })
        #expect((metaField200.font?.pointSize ?? 0) > baseMetaFont * 1.5)

        let table = controller.tableViewForTesting
        #expect(controller.tableView(table, heightOfRow: 0) == DesignTokens.scaledRowHeight(24))
        #expect(controller.tableView(table, heightOfRow: 1) == DesignTokens.scaledRowHeight(44))

        // Restore to 100%
        DesignTokens.configureTextScale(1.0)
        controller.applyTextScale()
        #expect(controller.thresholdLabelForTesting.font?.pointSize == baseThresholdFont)
        #expect(controller.statusLabelForTesting.font?.pointSize == baseStatusFont)
    }
}
