import AppKit
import Foundation
import Testing
import os
@testable import GotooCore

@Suite("Utility Windows Accessibility & Scaling Tests", .serialized)
struct UtilityWindowsAccessibilityTests {

    @MainActor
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

    @MainActor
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

    @MainActor
    private final class VirtualClock {
        var now: Date

        init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.now = start
        }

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
        clock: VirtualClock,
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
        return (service, poster, clock, scheduler)
    }

    private func makeTempDir(prefix: String = "gotoo-utility-a11y") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSampleFile(in dir: URL, name: String, contents: String = "sample") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    // MARK: - 1. Shared UtilityWindowScaledLayout Helper

    @MainActor
    @Test("UtilityWindowScaledLayout scales dimensions, enforces minPointerTarget, and clamps to visible screen")
    func utilityWindowScaledLayoutMetricsAndClamping() {
        let layout100 = UtilityWindowScaledLayout(textScale: 1.0)
        #expect(layout100.dimension(20) == 20)
        #expect(layout100.targetHeight(16) == DesignTokens.minPointerTarget)
        #expect(layout100.targetWidth(16) == DesignTokens.minPointerTarget)
        #expect(layout100.targetHeight(28) == 28)

        let layout200 = UtilityWindowScaledLayout(textScale: 2.0)
        #expect(layout200.dimension(20) == 40)
        #expect(layout200.targetHeight(24) == 48)
        #expect(layout200.cardHeight(headerHeight: 32, rows: [48, 48], rowGap: 16, topPadding: 20, bottomPadding: 20) == 196)

        let smallScreen = NSRect(x: 0, y: 0, width: 800, height: 600)
        let clamped = layout200.clampedWindowContentSize(
            desired: NSSize(width: 960, height: 1100),
            visibleFrame: smallScreen
        )
        #expect(clamped.contentSize.width <= smallScreen.width)
        #expect(clamped.contentSize.height <= smallScreen.height)
        #expect(clamped.requiresVerticalScroll)
    }

    // MARK: - 2. FileInfoWindowController

    @MainActor
    @Test("FileInfoWindowController conforms to TextScaleResponsive and scales single, multi, and empty modes up to 200% without overlap")
    func fileInfoScalesAcrossModesWithoutOverlap() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = try makeSampleFile(in: dir, name: "alpha.txt")
        let fileB = try makeSampleFile(in: dir, name: "beta.txt")
        let entryA = FileService.makeEntry(for: fileA)
        let entryB = FileService.makeEntry(for: fileB)

        DesignTokens.configureTextScale(1.0)
        let singleWC = FileInfoWindowController(entry: entryA)
        let multiWC = FileInfoWindowController(entries: [entryA, entryB])
        let emptyWC = FileInfoWindowController(entries: [], isInspectorMode: true)
        defer {
            singleWC.window?.close()
            multiWC.window?.close()
            emptyWC.window?.close()
        }

        #expect((singleWC as Any) is TextScaleResponsive)

        for scale: CGFloat in [1.0, 1.5, 2.0] {
            DesignTokens.configureTextScale(scale)
            singleWC.applyTextScale()
            multiWC.applyTextScale()
            emptyWC.applyTextScale()

            #expect(!singleWC.infoCardForTesting.frame.intersects(singleWC.metaCardForTesting.frame))
            #expect(!multiWC.multiInfoCardForTesting.frame.intersects(multiWC.metaCardForTesting.frame))
            #expect((emptyWC.window?.contentView?.bounds.height ?? 0) > 0)
        }
    }

    @MainActor
    @Test("FileInfoWindowController enforces >=24pt pointer targets, principal-qualified permission labels, and tag field label association")
    func fileInfoPointerTargetsAndAccessibleLabels() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = try makeSampleFile(in: dir, name: "doc.txt")
        let fileB = try makeSampleFile(in: dir, name: "doc2.txt")
        let entryA = FileService.makeEntry(for: fileA)
        let entryB = FileService.makeEntry(for: fileB)

        let singleWC = FileInfoWindowController(entry: entryA)
        let multiWC = FileInfoWindowController(entries: [entryA, entryB])
        defer {
            singleWC.window?.close()
            multiWC.window?.close()
        }

        let minTarget = DesignTokens.minPointerTarget
        #expect(singleWC.copyPathButtonForTesting.frame.height >= minTarget)
        #expect(multiWC.copyAllButtonForTesting.frame.height >= minTarget)
        #expect(singleWC.lockedCheckForTesting.frame.height >= minTarget)
        #expect(singleWC.hideExtensionCheckForTesting.frame.height >= minTarget)

        #expect(!singleWC.tagDotButtonsForTesting.isEmpty)
        for dotButton in singleWC.tagDotButtonsForTesting {
            #expect(dotButton.frame.width >= minTarget)
            #expect(dotButton.frame.height >= minTarget)
        }

        let chips = singleWC.permissionChipsForTesting
        #expect(chips.count == 3)
        var seenLabels = Set<String>()
        for roleRow in chips {
            #expect(roleRow.count == 3)
            for chip in roleRow {
                #expect(chip.frame.width >= minTarget)
                #expect(chip.frame.height >= minTarget)
                let label = try #require(chip.accessibilityLabel())
                #expect(!label.isEmpty)
                #expect(label.contains(" "))
                seenLabels.insert(label)
            }
        }
        // All 9 permission chips must carry distinct principal-qualified labels (e.g., "Owner Read" .. "Everyone Execute").
        #expect(seenLabels.count == 9)

        let titleElement = singleWC.tagTokenFieldForTesting.accessibilityTitleUIElement() as? NSObject
        #expect(titleElement === singleWC.tagTitleLabelForTesting)
        #expect(singleWC.tagTokenFieldForTesting.accessibilityLabel() == singleWC.tagTitleLabelForTesting.stringValue)
    }

    @MainActor
    @Test("FileInfoWindowController exposes mixed timestamp accessibility state, clears on edits/resets, and wraps hint row at 200% text scale")
    func fileInfoMixedTimestampAccessibilityAndWrappedHintLayout() async throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let fm = FileManager.default
        let dir = try makeTempDir()
        defer { try? fm.removeItem(at: dir) }

        let fileA = try makeSampleFile(in: dir, name: "ts-a.txt")
        let fileB = try makeSampleFile(in: dir, name: "ts-b.txt")
        let createdA = Date(timeIntervalSince1970: 1_700_000_000)
        let createdB = Date(timeIntervalSince1970: 1_705_000_000)
        let modifiedA = Date(timeIntervalSince1970: 1_702_000_000)
        let modifiedB = Date(timeIntervalSince1970: 1_708_000_000)
        try fm.setAttributes([.creationDate: createdA, .modificationDate: modifiedA], ofItemAtPath: fileA.path)
        try fm.setAttributes([.creationDate: createdB, .modificationDate: modifiedB], ofItemAtPath: fileB.path)

        let entryA = FileService.makeEntry(for: fileA)
        let entryB = FileService.makeEntry(for: fileB)

        // 1. Both Created and Modified mixed
        let wc = FileInfoWindowController(entries: [entryA, entryB], isInspectorMode: true)
        defer { wc.window?.close() }
        await wc.waitForPendingOperationsForTesting()

        let createdBase = wc.createdDateLabelForTesting.stringValue
        let modifiedBase = wc.modifiedDateLabelForTesting.stringValue
        let mixedSuffix = GotooL10n.text("fileInfo.timestamps.mixedBoth", defaultValue: "Multiple Values")

        let createdMixedLabel = try #require(wc.createdDatePickerForTesting.accessibilityLabel())
        let modifiedMixedLabel = try #require(wc.modifiedDatePickerForTesting.accessibilityLabel())
        #expect(createdMixedLabel.hasPrefix(createdBase))
        #expect(createdMixedLabel.contains(mixedSuffix))
        #expect(modifiedMixedLabel.hasPrefix(modifiedBase))
        #expect(modifiedMixedLabel.contains(mixedSuffix))

        let createdMixedHelp = try #require(wc.createdDatePickerForTesting.accessibilityHelp())
        let modifiedMixedHelp = try #require(wc.modifiedDatePickerForTesting.accessibilityHelp())
        #expect(!createdMixedHelp.isEmpty)
        #expect(!modifiedMixedHelp.isEmpty)
        #expect(!wc.timestampsHintLabelForTesting.isHidden)
        #expect(wc.timestampsHintLabelForTesting.lineBreakMode == .byWordWrapping)
        #expect(wc.timestampsHintLabelForTesting.maximumNumberOfLines == 0)
        #expect(!wc.timestampsHintLabelForTesting.usesSingleLineMode)

        // 2. 200% text scale: hint row wraps on its own row with non-zero size and zero overlap
        DesignTokens.configureTextScale(2.0)
        wc.applyTextScale()
        let hintFrame = wc.timestampsHintLabelForTesting.frame
        let titleFrame = wc.timestampsTitleLabelForTesting.frame
        let applyFrame = wc.applyTimestampsButtonForTesting.frame
        let createdPickerFrame = wc.createdDatePickerForTesting.frame
        let createdLabelFrame = wc.createdDateLabelForTesting.frame

        #expect(!wc.timestampsHintLabelForTesting.isHidden)
        #expect(hintFrame.width > 0)
        #expect(hintFrame.height >= UtilityWindowScaledLayout(textScale: 2.0).labelHeight(16))
        #expect(!titleFrame.intersects(applyFrame))
        #expect(!hintFrame.intersects(titleFrame))
        #expect(!hintFrame.intersects(applyFrame))
        #expect(!hintFrame.intersects(createdPickerFrame))
        #expect(!hintFrame.intersects(createdLabelFrame))
        #expect(hintFrame.maxY <= titleFrame.minY)
        #expect(hintFrame.minY >= createdPickerFrame.maxY)

        // 3. Editing Created clears mixed state only on Created picker; Modified retains mixed state
        wc.setCreatedDateForTesting(Date(timeIntervalSince1970: 1_715_000_000))
        #expect(wc.createdDatePickerForTesting.accessibilityLabel() == createdBase)
        #expect(wc.createdDatePickerForTesting.accessibilityHelp() == nil)
        let modifiedStillMixed = try #require(wc.modifiedDatePickerForTesting.accessibilityLabel())
        #expect(modifiedStillMixed.hasPrefix(modifiedBase))
        #expect(modifiedStillMixed.contains(mixedSuffix))
        #expect(wc.modifiedDatePickerForTesting.accessibilityHelp() != nil)
        #expect(!wc.timestampsHintLabelForTesting.isHidden)

        // 4. Editing Modified clears both pickers and hides hint row
        wc.setModifiedDateForTesting(Date(timeIntervalSince1970: 1_716_000_000))
        #expect(wc.createdDatePickerForTesting.accessibilityLabel() == createdBase)
        #expect(wc.createdDatePickerForTesting.accessibilityHelp() == nil)
        #expect(wc.modifiedDatePickerForTesting.accessibilityLabel() == modifiedBase)
        #expect(wc.modifiedDatePickerForTesting.accessibilityHelp() == nil)
        #expect(wc.timestampsHintLabelForTesting.isHidden)
        #expect(wc.timestampsHintLabelForTesting.stringValue.isEmpty)

        // 5. Mixed creation with uniform modification exposes mixed state only on Created picker
        try fm.setAttributes([.creationDate: createdA, .modificationDate: modifiedA], ofItemAtPath: fileA.path)
        try fm.setAttributes([.creationDate: createdB, .modificationDate: modifiedA], ofItemAtPath: fileB.path)
        wc.updateSelection(entries: [FileService.makeEntry(for: fileA), FileService.makeEntry(for: fileB)])
        await wc.waitForPendingOperationsForTesting()

        let createdOnlyMixed = try #require(wc.createdDatePickerForTesting.accessibilityLabel())
        #expect(createdOnlyMixed.hasPrefix(createdBase))
        #expect(createdOnlyMixed.contains(mixedSuffix))
        #expect(wc.createdDatePickerForTesting.accessibilityHelp() != nil)
        #expect(wc.modifiedDatePickerForTesting.accessibilityLabel() == modifiedBase)
        #expect(wc.modifiedDatePickerForTesting.accessibilityHelp() == nil)
        #expect(!wc.timestampsHintLabelForTesting.isHidden)

        // 6. Uniform creation with mixed modification exposes mixed state only on Modified picker
        try fm.setAttributes([.creationDate: createdA, .modificationDate: modifiedA], ofItemAtPath: fileA.path)
        try fm.setAttributes([.creationDate: createdA, .modificationDate: modifiedB], ofItemAtPath: fileB.path)
        wc.updateSelection(entries: [FileService.makeEntry(for: fileA), FileService.makeEntry(for: fileB)])
        await wc.waitForPendingOperationsForTesting()

        let modifiedOnlyMixed = try #require(wc.modifiedDatePickerForTesting.accessibilityLabel())
        #expect(wc.createdDatePickerForTesting.accessibilityLabel() == createdBase)
        #expect(wc.createdDatePickerForTesting.accessibilityHelp() == nil)
        #expect(modifiedOnlyMixed.hasPrefix(modifiedBase))
        #expect(modifiedOnlyMixed.contains(mixedSuffix))
        #expect(wc.modifiedDatePickerForTesting.accessibilityHelp() != nil)
        #expect(!wc.timestampsHintLabelForTesting.isHidden)

        // 7. Empty selection resets picker labels/help and hides hint label
        wc.updateSelection(entries: [])
        #expect(wc.createdDatePickerForTesting.accessibilityLabel() == createdBase)
        #expect(wc.createdDatePickerForTesting.accessibilityHelp() == nil)
        #expect(wc.modifiedDatePickerForTesting.accessibilityLabel() == modifiedBase)
        #expect(wc.modifiedDatePickerForTesting.accessibilityHelp() == nil)
        #expect(wc.timestampsHintLabelForTesting.isHidden)
        #expect(wc.timestampsHintLabelForTesting.stringValue.isEmpty)

        // 8. Verify GotooAccessibilityHelpers.stateAwareLabel and associateStatefulLabel directly
        let helperLabel = NSTextField(labelWithString: "Created")
        let helperControl = NSDatePicker(frame: .zero)
        GotooAccessibilityHelpers.associateStatefulLabel(
            helperLabel,
            with: helperControl,
            stateSuffix: mixedSuffix,
            help: "Keep unchanged to preserve existing dates."
        )
        #expect((helperControl.accessibilityTitleUIElement() as? NSObject) === helperLabel)
        let helperCombined = try #require(helperControl.accessibilityLabel())
        #expect(helperCombined.hasPrefix("Created"))
        #expect(helperCombined.contains(mixedSuffix))
        #expect(helperControl.accessibilityHelp() == "Keep unchanged to preserve existing dates.")

        GotooAccessibilityHelpers.associateStatefulLabel(helperLabel, with: helperControl)
        #expect(helperControl.accessibilityLabel() == "Created")
        #expect(helperControl.accessibilityHelp() == nil)
        #expect(GotooAccessibilityHelpers.stateAwareLabel(baseLabel: "Created", stateSuffix: nil) == "Created")
        #expect(GotooAccessibilityHelpers.stateAwareLabel(baseLabel: "Created", stateSuffix: "   ") == "Created")
    }

    @MainActor
    @Test("FileInfoWindowController routes statusHintLabel updates through injected AccessibilityAnnouncementService with mapped priorities")
    func fileInfoStatusHintsAnnounceThroughService() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try makeSampleFile(in: dir, name: "perm.txt")
        let entry = FileService.makeEntry(for: file)

        let harness = makeAnnouncementHarness()
        let wc = FileInfoWindowController(entry: entry, announcementService: harness.service)
        defer { wc.window?.close() }

        // 1. Copy path -> .success -> .medium priority
        wc.triggerCopyPathForTesting()
        let copyAnnouncement = try #require(harness.poster.posted.last)
        #expect(copyAnnouncement.priority == .medium)
        #expect(!wc.statusHintTextForTesting.isEmpty)

        // 2. Invalid octal permission -> .error -> .high priority
        harness.clock.advance(by: 5)
        wc.setOctalPermissionsForTesting("999")
        wc.triggerApplyPermissionsForTesting()
        let errorAnnouncement = try #require(harness.poster.posted.last)
        #expect(errorAnnouncement.priority == .high)
        #expect(errorAnnouncement.message == wc.statusHintTextForTesting)

        // 3. Valid octal permission -> .success -> .medium priority
        harness.clock.advance(by: 5)
        wc.setOctalPermissionsForTesting("644")
        wc.triggerApplyPermissionsForTesting()
        let successAnnouncement = try #require(harness.poster.posted.last)
        #expect(successAnnouncement.priority == .medium)
        #expect(successAnnouncement.message == wc.statusHintTextForTesting)
    }

    // MARK: - 3. ConflictResolutionWindowController

    @MainActor
    @Test("ConflictResolutionWindowController conforms to TextScaleResponsive, raises applyAllCheck to >=24pt, and scales cards up to 200% without overlap")
    func conflictResolutionScalesWithoutOverlap() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = try makeSampleFile(in: dir, name: "source-file.txt", contents: "new content")
        let dst = try makeSampleFile(in: dir, name: "existing-file.txt", contents: "old content")

        DesignTokens.configureTextScale(1.0)
        let wc = ConflictResolutionWindowController(
            source: src,
            existing: dst,
            remainingCount: 3,
            allowMerge: false,
            allowResume: true
        )
        defer { wc.window?.close() }

        #expect((wc as Any) is TextScaleResponsive)

        for scale: CGFloat in [1.0, 1.5, 2.0] {
            DesignTokens.configureTextScale(scale)
            wc.applyTextScale()

            let minTarget = DesignTokens.minPointerTarget
            #expect(wc.applyAllCheckForTesting.frame.height >= minTarget)

            let cards = wc.conflictCardsForTesting
            #expect(cards.count == 2)
            #expect(!cards[0].frame.intersects(cards[1].frame))

            if let header = wc.headerLabelForTesting {
                #expect(!header.frame.intersects(cards[0].frame))
                #expect(!header.frame.intersects(cards[1].frame))
            }

            let buttons = wc.actionButtonsForTesting
            #expect(!buttons.isEmpty)
            for (index, button) in buttons.enumerated() {
                #expect(button.frame.height >= minTarget)
                #expect(!button.frame.intersects(cards[0].frame))
                #expect(!button.frame.intersects(cards[1].frame))
                for other in buttons.dropFirst(index + 1) {
                    #expect(!button.frame.intersects(other.frame))
                }
            }
        }
    }

    // MARK: - 4. ConvertAndShrinkWindowController

    @MainActor
    @Test("ConvertAndShrinkWindowController scales all settings cards up to 200% without overlap, enforces >=24pt targets, and labels switches descriptively")
    func convertAndShrinkScalingTargetsAndSwitchLabels() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let img = try makeSampleFile(in: dir, name: "photo.png")
        let pdf = try makeSampleFile(in: dir, name: "doc.pdf")
        let vid = try makeSampleFile(in: dir, name: "clip.mp4")

        DesignTokens.configureTextScale(1.0)
        let wc = ConvertAndShrinkWindowController(
            entries: [
                FileEntry(url: img, isDirectory: false),
                FileEntry(url: pdf, isDirectory: false),
                FileEntry(url: vid, isDirectory: false),
            ]
        )
        defer { wc.window?.close() }

        #expect((wc as Any) is TextScaleResponsive)

        // Descriptive accessible label associations on strip metadata and include images in PDF switches.
        let stripTitle = wc.stripMetadataSwitchForTesting.accessibilityTitleUIElement() as? NSObject
        #expect(stripTitle === wc.stripMetadataDescLabelForTesting)
        #expect(wc.stripMetadataSwitchForTesting.accessibilityLabel() == wc.stripMetadataDescLabelForTesting.stringValue)

        let includeImagesTitle = wc.includeImagesInPDFSwitchForTesting.accessibilityTitleUIElement() as? NSObject
        #expect(includeImagesTitle === wc.includeImagesInPDFLabelForTesting)
        #expect(wc.includeImagesInPDFSwitchForTesting.accessibilityLabel() == wc.includeImagesInPDFLabelForTesting.stringValue)

        for scale: CGFloat in [1.0, 1.5, 2.0] {
            DesignTokens.configureTextScale(scale)
            wc.applyTextScale()

            let minTarget = DesignTokens.minPointerTarget
            #expect(wc.qualitySliderForTesting.frame.height >= minTarget)
            #expect(wc.resizeSwitchForTesting.frame.height >= minTarget)
            #expect(wc.resizeSwitchForTesting.frame.width >= 36)
            #expect(wc.stripMetadataSwitchForTesting.frame.height >= minTarget)
            #expect(wc.stripMetadataSwitchForTesting.frame.width >= 36)
            #expect(wc.includeImagesInPDFSwitchForTesting.frame.height >= minTarget)
            #expect(wc.includeImagesInPDFSwitchForTesting.frame.width >= 36)

            let visibleCards = wc.visibleCardsForTesting.filter { !$0.isHidden }
            #expect(visibleCards.count == 4)
            for (index, card) in visibleCards.enumerated() {
                #expect(card.frame.height > 0)
                for other in visibleCards.dropFirst(index + 1) {
                    #expect(!card.frame.intersects(other.frame))
                }
            }
        }
    }

    @MainActor
    @Test("ConvertAndShrinkWindowController validates maxDimField before conversion, preserves text, marks error visually, and announces at high priority")
    func convertAndShrinkMaxDimValidation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let img = try makeSampleFile(in: dir, name: "photo.png")

        let harness = makeAnnouncementHarness()
        let wc = ConvertAndShrinkWindowController(entries: [FileEntry(url: img, isDirectory: false)])
        wc.announcementService = harness.service
        defer { wc.window?.close() }

        let runnerInvocations = OSAllocatedUnfairLock(initialState: 0)
        wc.batchRunnerForTesting = { _, _, _, _ in
            runnerInvocations.withLock { $0 += 1 }
            return MediaConversionBatchResult(
                createdURLs: [img],
                trashedOriginals: [],
                processedCount: 1,
                failures: [],
                failureDetails: [],
                wasCancelled: false
            )
        }

        wc.setResizeEnabledForTesting(true)

        // 1. Non-numeric input rejected
        wc.setMaxDimensionTextForTesting("abc")
        wc.startConvertForTesting()
        #expect(runnerInvocations.withLock { $0 } == 0)
        #expect(wc.maxDimFieldForTesting.stringValue == "abc")
        #expect(wc.isMaxDimValidationErrorForTesting)
        #expect(!wc.progressTextForTesting.isEmpty)
        let firstAlert = try #require(harness.poster.posted.last)
        #expect(firstAlert.priority == .high)

        // 2. Below minimum (< 16) rejected
        harness.clock.advance(by: 5)
        wc.setMaxDimensionTextForTesting("8")
        wc.startConvertForTesting()
        #expect(runnerInvocations.withLock { $0 } == 0)
        #expect(wc.maxDimFieldForTesting.stringValue == "8")
        #expect(wc.isMaxDimValidationErrorForTesting)
        let secondAlert = try #require(harness.poster.posted.last)
        #expect(secondAlert.priority == .high)

        // 3. Valid integer >= 16 clears error and starts conversion
        harness.clock.advance(by: 5)
        wc.setMaxDimensionTextForTesting("1024")
        #expect(!wc.isMaxDimValidationErrorForTesting)
        wc.startConvertForTesting()
        for _ in 0..<200 where runnerInvocations.withLock({ $0 }) == 0 || wc.isConvertingForTesting {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(runnerInvocations.withLock { $0 } == 1)
        #expect(!wc.isMaxDimValidationErrorForTesting)
    }

    @MainActor
    @Test("ConvertAndShrinkWindowController formats media-aware completion and failure strings for images, PDFs, videos, and mixed batches")
    func convertAndShrinkMediaAwareCompletionMessages() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let img = FileEntry(url: try makeSampleFile(in: dir, name: "a.png"), isDirectory: false)
        let pdf = FileEntry(url: try makeSampleFile(in: dir, name: "b.pdf"), isDirectory: false)
        let vid = FileEntry(url: try makeSampleFile(in: dir, name: "c.mp4"), isDirectory: false)

        let imageWC = ConvertAndShrinkWindowController(entries: [img])
        let pdfWC = ConvertAndShrinkWindowController(entries: [pdf])
        let videoWC = ConvertAndShrinkWindowController(entries: [vid])
        let mixedWC = ConvertAndShrinkWindowController(entries: [img, pdf, vid])
        defer {
            imageWC.window?.close()
            pdfWC.window?.close()
            videoWC.window?.close()
            mixedWC.window?.close()
        }

        let imgSuccess = imageWC.completionMessageForTesting(processedCount: 2, total: 2, failureCount: 0)
        let imgFail = imageWC.completionMessageForTesting(processedCount: 1, total: 2, failureCount: 1)
        #expect(imgSuccess.localizedCaseInsensitiveContains("image"))
        #expect(imgFail.localizedCaseInsensitiveContains("image"))

        let pdfSuccess = pdfWC.completionMessageForTesting(processedCount: 2, total: 2, failureCount: 0)
        let pdfFail = pdfWC.completionMessageForTesting(processedCount: 1, total: 2, failureCount: 1)
        #expect(pdfSuccess.contains("PDF"))
        #expect(pdfFail.contains("PDF"))
        #expect(!pdfFail.localizedCaseInsensitiveContains("image"))

        let vidSuccess = videoWC.completionMessageForTesting(processedCount: 2, total: 2, failureCount: 0)
        let vidFail = videoWC.completionMessageForTesting(processedCount: 1, total: 2, failureCount: 1)
        #expect(vidSuccess.localizedCaseInsensitiveContains("video"))
        #expect(vidFail.localizedCaseInsensitiveContains("video"))

        let mixedSuccess = mixedWC.completionMessageForTesting(processedCount: 3, total: 3, failureCount: 0)
        let mixedFail = mixedWC.completionMessageForTesting(processedCount: 2, total: 3, failureCount: 1)
        #expect(mixedSuccess.localizedCaseInsensitiveContains("media"))
        #expect(mixedFail.localizedCaseInsensitiveContains("media"))
        #expect(!mixedFail.localizedCaseInsensitiveContains("image"))
    }
}
