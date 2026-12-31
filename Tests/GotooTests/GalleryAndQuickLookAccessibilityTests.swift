import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Gallery & InlineQuickLook VoiceOver and Text Scaling Tests", .serialized)
struct GalleryAndQuickLookAccessibilityTests {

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

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeKeyEvent(keyCode: UInt16, characters: String = "") -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )
    }

    // MARK: - 1. VoiceOver Semantics in FileGalleryView & GalleryStripItem

    @MainActor
    @Test("FileGalleryView and GalleryStripItem expose VoiceOver roles, labels, selection, cut/hidden state, and hide decorative views")
    func galleryVoiceOverSemanticsAndDecorativeExclusion() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-gallery-a11y")
        defer { try? FileManager.default.removeItem(at: dir) }

        let visibleURL = dir.appendingPathComponent("alpha.pdf")
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: visibleURL)
        let hiddenURL = dir.appendingPathComponent(".secret.txt")
        try Data("secret".utf8).write(to: hiddenURL)

        let visibleEntry = FileEntry(
            url: visibleURL,
            name: "alpha.pdf",
            isDirectory: false,
            fileSize: 128,
            modificationDate: Date(),
            creationDate: Date(),
            localizedKind: "PDF Document"
        )
        let hiddenEntry = FileEntry(
            url: hiddenURL,
            name: ".secret.txt",
            isDirectory: false,
            isHidden: true,
            fileSize: 64,
            modificationDate: Date(),
            creationDate: Date(),
            localizedKind: "Plain Text"
        )

        let gallery = FileGalleryView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        gallery.disableLiveQuickLookView = true
        gallery.currentDirectory = dir
        gallery.setEntries([visibleEntry, hiddenEntry])
        gallery.layoutSubtreeIfNeeded()

        // Container roles & labels
        #expect(gallery.isAccessibilityElement() == false)
        #expect(gallery.accessibilityRole() == .group)
        #expect(gallery.accessibilityLabel() == GotooL10n.text("gallery.a11y.container", defaultValue: "Gallery View"))

        #expect(gallery.heroContainerForTesting.isAccessibilityElement() == false)
        #expect(gallery.heroContainerForTesting.accessibilityRole() == .group)
        #expect(gallery.heroContainerForTesting.accessibilityLabel() == GotooL10n.text("gallery.a11y.heroPreview", defaultValue: "Gallery Preview"))

        #expect(gallery.stripCollectionForTesting.accessibilityRole() == .list)
        #expect(gallery.stripCollectionForTesting.accessibilityLabel() == GotooL10n.text("gallery.a11y.filmstrip", defaultValue: "Gallery Filmstrip"))

        // Decorative views hidden from assistive technology
        #expect(gallery.stripTopHairlineForTesting.isAccessibilityElement() == false)
        #expect(gallery.stripTrailingFadeForTesting.isAccessibilityElement() == false)

        // GalleryStripItem single accessible cell semantics
        let item = GalleryStripItem()
        _ = item.view
        item.configure(entry: visibleEntry, selected: true, isCut: false, typographyTier: .standard)

        #expect(item.view.isAccessibilityElement() == true)
        #expect(item.view.accessibilityRole() == .cell)
        #expect(item.view.isAccessibilitySelected() == true)
        #expect(item.view.accessibilityLabel()?.contains("alpha.pdf") == true)
        #expect(item.view.accessibilityLabel()?.contains("PDF Document") == true)
        #expect(item.view.accessibilityHelp()?.isEmpty == false)
        #expect(item.thumbViewForTesting.isAccessibilityElement() == false)
        #expect(item.nameLabelForTesting.isAccessibilityElement() == false)

        // Cut and hidden state updates
        item.configure(entry: hiddenEntry, selected: false, isCut: true, typographyTier: .standard)
        #expect(item.view.isAccessibilitySelected() == false)
        let cutHiddenLabel = item.view.accessibilityLabel() ?? ""
        #expect(cutHiddenLabel.contains(".secret.txt"))
        #expect(cutHiddenLabel.contains("Plain Text"))
        #expect(cutHiddenLabel.contains(GotooL10n.text("gallery.a11y.status.cut", defaultValue: "Cut")))
        #expect(cutHiddenLabel.contains(GotooL10n.text("gallery.a11y.status.hidden", defaultValue: "Hidden")))
    }

    // MARK: - 2. VoiceOver Semantics in InlineQuickLookSurface

    @MainActor
    @Test("InlineQuickLookSurface updates VoiceOver roles and labels across thumbnail, textSnippet, placeholder, and clear modes")
    func inlineQuickLookSurfaceVoiceOverSemantics() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-quicklook-a11y")
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("design.pdf")
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: pdfURL)
        let pdfEntry = FileEntry(
            url: pdfURL,
            name: "design.pdf",
            isDirectory: false,
            fileSize: 256,
            modificationDate: Date(),
            creationDate: Date(),
            localizedKind: "PDF Document"
        )

        let surface = InlineQuickLookSurface(frame: NSRect(x: 0, y: 0, width: 420, height: 280))
        surface.disableLiveQuickLookView = true
        surface.showsCodeHeader = true

        #expect(surface.acceptsFirstResponder == false)
        #expect(surface.accessibilityRole() == .group)
        #expect(surface.codeBottomFadeForTesting.isAccessibilityElement() == false)

        // Thumbnail mode
        surface.display(entry: pdfEntry)
        #expect(surface.displayMode == .thumbnail)
        #expect(surface.hasInstantiatedQuickLookViewForTesting == false)
        #expect(surface.fallbackImageViewForTesting.isAccessibilityElement() == true)
        #expect(surface.fallbackImageViewForTesting.accessibilityRole() == .image)
        let thumbLabel = surface.fallbackImageViewForTesting.accessibilityLabel() ?? ""
        #expect(thumbLabel.contains("design.pdf"))
        #expect(thumbLabel.contains("PDF Document"))
        #expect(surface.quickLookAccessibilityLabelForTesting?.contains("design.pdf") == true)

        // Text snippet mode
        surface.applyTextSnippet((text: "let x = 42\nprint(x)", lineCount: 2, truncated: false), fallbackURL: pdfURL, likelyText: true)
        #expect(surface.displayMode == .textSnippet)
        #expect(surface.codeCardForTesting.accessibilityRole() == .group)
        #expect(surface.codeCardForTesting.accessibilityLabel()?.contains("design.pdf") == true)
        #expect(surface.codeHeaderLabelForTesting.isAccessibilityElement() == true)
        #expect(surface.codeHeaderLabelForTesting.accessibilityRole() == .staticText)
        #expect(surface.codeLabelForTesting.isAccessibilityElement() == true)
        #expect(surface.codeLabelForTesting.accessibilityRole() == .staticText)

        // Placeholder symbol mode
        surface.showPlaceholderSymbol("photo.on.rectangle.angled", accessibilityDescription: "Empty gallery")
        #expect(surface.displayMode == .empty)
        #expect(surface.fallbackImageViewForTesting.accessibilityLabel() == "Empty gallery")

        // Clear mode
        surface.clear()
        #expect(surface.displayMode == .empty)
        #expect(surface.fallbackImageViewForTesting.accessibilityLabel() == nil)
    }

    // MARK: - 3. Debounced .fileGallery Announcements & FileBrowserView Propagation

    @MainActor
    @Test("AccessibilityAnnouncementChannel.fileGallery debounces rapid navigation, announces async updates, and forwards from FileBrowserView")
    func fileGalleryDebouncedAnnouncementsAndForwarding() async throws {
        _ = NSApplication.shared
        #expect(AccessibilityAnnouncementChannel.fileGallery.defaultDebounceInterval == 0.15)

        let dir = try makeTempDir(prefix: "gotoo-gallery-announce")
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("a-first.pdf")
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: pdfURL)
        let txtURL = dir.appendingPathComponent("b-notes.txt")
        try Data("Hello gallery accessibility".utf8).write(to: txtURL)
        let folderURL = dir.appendingPathComponent("c-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: folderURL.appendingPathComponent("one.txt"))
        try Data("2".utf8).write(to: folderURL.appendingPathComponent("two.txt"))

        let harness = makeAnnouncementHarness()
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        browser.disableLiveQuickLookView = true
        browser.announcementService = harness.service
        #expect(browser.galleryView.announcementService === harness.service)

        let gallery = browser.galleryView
        gallery.frame = NSRect(x: 0, y: 0, width: 720, height: 420)
        gallery.currentDirectory = dir

        let entries = FileService.loadEntries(at: dir, folderPlacement: .mixed)
        #expect(entries.count == 3)
        gallery.setEntries(entries)
        gallery.layoutSubtreeIfNeeded()

        // Rapid arrow-key stepping coalesces into a single debounced announcement
        let rightArrow = try #require(makeKeyEvent(keyCode: 124))
        gallery.forwardKeyDown(rightArrow)
        #expect(harness.poster.posted.isEmpty)

        harness.scheduler.advance(by: 0.16)
        #expect(harness.poster.posted.count == 1)
        #expect(harness.poster.posted.last?.message.contains("b-notes.txt") == true)
        #expect(harness.poster.posted.last?.priority == .medium)

        // Wait for async text snippet load -> posts preview mode update announcement
        try await Task.sleep(for: .milliseconds(120))
        harness.scheduler.advance(by: 0.2)
        #expect(gallery.heroDisplayModeForTesting == .textSnippet)
        #expect(harness.poster.posted.last?.message.contains("b-notes.txt") == true)

        // Step to folder -> async folder count announces item count
        gallery.forwardKeyDown(rightArrow)
        await gallery.waitForPendingFolderCountForTesting()
        harness.scheduler.advance(by: 0.2)
        let folderAnnouncement = harness.poster.posted.last?.message ?? ""
        #expect(folderAnnouncement.contains("c-folder"))
        #expect(folderAnnouncement.contains("2"))

        // Empty entries cancel pending announcements
        let countBeforeEmpty = harness.poster.posted.count
        gallery.setEntries([])
        harness.scheduler.advance(by: 0.5)
        #expect(harness.poster.posted.count == countBeforeEmpty)
    }

    // MARK: - 4. TextScaleResponsive Layout at 100%, 150%, and 200%

    @MainActor
    @Test("FileGalleryView and InlineQuickLookSurface scale fonts and layout cleanly through 200% without clipping or overlap")
    func galleryAndQuickLookTextScalingThrough200Percent() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let dir = try makeTempDir(prefix: "gotoo-gallery-scale")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sampleURL = dir.appendingPathComponent("report.swift")
        try Data("struct Report {\n    let count = 10\n}\n".utf8).write(to: sampleURL)
        let entry = FileEntry(
            url: sampleURL,
            name: "report.swift",
            isDirectory: false,
            fileSize: 64,
            modificationDate: Date(),
            creationDate: Date(),
            localizedKind: "Swift Source"
        )

        DesignTokens.configureTextScale(1.0)
        let gallery = FileGalleryView(frame: NSRect(x: 0, y: 0, width: 720, height: 460))
        gallery.disableLiveQuickLookView = true
        gallery.currentDirectory = dir
        gallery.setEntries([entry])
        gallery.layoutSubtreeIfNeeded()

        let baseTitleH = gallery.heroTitleLabelForTesting.frame.height
        let baseMetaH = gallery.heroMetaLabelForTesting.frame.height
        let baseStripH = gallery.stripScrollForTesting.frame.height
        let baseItemSize = try #require(gallery.stripFlowLayoutForTesting?.itemSize)
        #expect(baseTitleH == 20)
        #expect(baseMetaH == 16)
        #expect(baseStripH == 104)
        #expect(baseItemSize == NSSize(width: 82, height: 86))

        // Standalone InlineQuickLookSurface with code header enabled (e.g. PreviewPanelView)
        let surface = InlineQuickLookSurface(frame: NSRect(x: 0, y: 0, width: 320, height: 220))
        surface.disableLiveQuickLookView = true
        surface.showsCodeHeader = true
        surface.display(entry: entry)
        surface.applyTextSnippet((text: "let value = 1", lineCount: 1, truncated: false), fallbackURL: sampleURL, likelyText: true)
        surface.layoutSubtreeIfNeeded()
        let baseHeaderH = surface.codeHeaderLabelForTesting.frame.height
        let baseCodeFontSize = surface.codeFontSize
        #expect(baseHeaderH == 15)

        // Scale to 150%
        DesignTokens.configureTextScale(1.5)
        DesignTokens.refreshFonts(in: gallery)
        DesignTokens.refreshFonts(in: surface)
        gallery.layoutSubtreeIfNeeded()
        surface.layoutSubtreeIfNeeded()

        #expect(gallery.heroTitleLabelForTesting.frame.height > baseTitleH)
        #expect(gallery.heroMetaLabelForTesting.frame.height > baseMetaH)
        #expect(surface.codeFontSize > baseCodeFontSize)
        #expect(surface.codeHeaderLabelForTesting.frame.height > baseHeaderH)

        // Scale to 200%
        DesignTokens.configureTextScale(2.0)
        DesignTokens.refreshFonts(in: gallery)
        DesignTokens.refreshFonts(in: surface)
        gallery.layoutSubtreeIfNeeded()
        surface.layoutSubtreeIfNeeded()

        let titleFrame200 = gallery.heroTitleLabelForTesting.frame
        let metaFrame200 = gallery.heroMetaLabelForTesting.frame
        let heroSurfaceFrame200 = gallery.heroSurfaceForTesting.frame
        let itemSize200 = try #require(gallery.stripFlowLayoutForTesting?.itemSize)

        // Zero vertical clipping or overlap in FileGalleryView hero area
        #expect(titleFrame200.height >= ceil(gallery.heroTitleLabelForTesting.fittingSize.height))
        #expect(metaFrame200.height >= ceil(gallery.heroMetaLabelForTesting.fittingSize.height))
        #expect(titleFrame200.minY >= metaFrame200.maxY)
        #expect(heroSurfaceFrame200.minY >= titleFrame200.maxY)
        #expect(itemSize200.width > baseItemSize.width)
        #expect(itemSize200.height > baseItemSize.height)

        // Zero vertical clipping in GalleryStripItem at 200%
        let stripItem = GalleryStripItem()
        _ = stripItem.view
        stripItem.view.frame = NSRect(origin: .zero, size: itemSize200)
        stripItem.configure(entry: entry, selected: true, isCut: false, typographyTier: .standard)
        stripItem.view.layoutSubtreeIfNeeded()
        #expect(stripItem.nameLabelForTesting.frame.height >= ceil(stripItem.nameLabelForTesting.fittingSize.height))
        #expect(stripItem.nameLabelForTesting.frame.minY >= 0)

        // InlineRenameOverlayField scales at 200%
        #expect(gallery.startInlineRename() == true)
        let renameField = try #require(gallery.activeRenameFieldForTesting)
        #expect(renameField.frame.height >= DesignTokens.scaledDimension(26))

        // Zero vertical clipping in InlineQuickLookSurface code header at 200%
        let headerFrame200 = surface.codeHeaderLabelForTesting.frame
        #expect(headerFrame200.height >= ceil(surface.codeHeaderLabelForTesting.fittingSize.height))
        #expect(surface.codeFontSize >= baseCodeFontSize * 1.9)

        // Short pane clamps stripH while preserving heroContainer height >= 120
        gallery.frame = NSRect(x: 0, y: 0, width: 720, height: 240)
        gallery.layoutSubtreeIfNeeded()
        #expect(gallery.heroContainerForTesting.frame.height >= 120)

        // Restoring to 100% restores baselines
        DesignTokens.configureTextScale(1.0)
        DesignTokens.refreshFonts(in: gallery)
        DesignTokens.refreshFonts(in: surface)
        gallery.frame = NSRect(x: 0, y: 0, width: 720, height: 460)
        gallery.layoutSubtreeIfNeeded()
        surface.layoutSubtreeIfNeeded()

        #expect(gallery.heroTitleLabelForTesting.frame.height == 20)
        #expect(gallery.heroMetaLabelForTesting.frame.height == 16)
        #expect(gallery.stripScrollForTesting.frame.height == 104)
        #expect(surface.codeHeaderLabelForTesting.frame.height == 15)
    }
}
