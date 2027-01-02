import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GotooCore

@Suite("Live Preview Surface & Resizable Miller Columns Tests", .serialized)
struct LivePreviewAndMillerColumnsTests {

    private func makeTempDir(prefix: String = "gotoo-live-preview-miller") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSamplePNG(to url: URL, width: Int = 160, height: Int = 90) throws {
        guard
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            throw NSError(domain: "LivePreviewAndMillerColumnsTests", code: 1)
        }
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage(),
            let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            throw NSError(domain: "LivePreviewAndMillerColumnsTests", code: 2)
        }
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest) == true)
    }

    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSEvent? {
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
        )
    }

    @MainActor
    @Test("FileColumnsView divider drag clamps within min/max bounds, double-click auto-fits to idealWidth, and preserves 0.5pt hairline")
    func millerColumnResizeClampingAndDoubleClickAutoFit() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-miller-resize")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("alpha.txt")
        let fileB = dir.appendingPathComponent("very-long-document-name-for-ideal-width-check.txt")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 720, height: 340))
        colView.disableLiveQuickLookView = true
        colView.setEntries(FileService.loadEntries(at: dir), sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        colView.layoutSubtreeIfNeeded()

        let initialWidth = try #require(colView.columnWidths.first)
        #expect(initialWidth >= 230)

        // Hairline stays 0.5pt visually while resize handle exposes a wider invisible hit-test target
        let hairlineFrame = try #require(colView.columnRightHairlineFrameForTesting(at: 0))
        let handleFrame = try #require(colView.columnResizeHandleFrameForTesting(at: 0))
        #expect(abs(hairlineFrame.width - 0.5) <= 0.01)
        #expect(handleFrame.width >= 6.0)

        // Drag narrower below minimum -> clamps to minColumnWidth
        colView.simulateColumnDividerDragForTesting(at: 0, deltaX: -5000)
        #expect(colView.columnWidths.first == FileColumnsView.minColumnWidth)

        // Drag wider above maximum -> clamps to maxColumnWidth
        colView.simulateColumnDividerDragForTesting(at: 0, deltaX: 9000)
        #expect(colView.columnWidths.first == FileColumnsView.maxColumnWidth)

        // Drag to a custom mid-range width
        colView.simulateColumnDividerDoubleClickForTesting(at: 0)
        #expect(abs((colView.columnWidths.first ?? 0) - initialWidth) <= 1.0)

        colView.simulateColumnDividerDragForTesting(at: 0, deltaX: 48)
        #expect(abs((colView.columnWidths.first ?? 0) - round(initialWidth + 48)) <= 1.0)

        // Double-click snaps back to idealWidth
        colView.simulateColumnDividerDoubleClickForTesting(at: 0)
        #expect(abs((colView.columnWidths.first ?? 0) - initialWidth) <= 1.0)
    }

    @MainActor
    @Test("FileColumnsView Option-drag resizes all columns uniformly")
    func millerColumnOptionDragUniformResize() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-miller-option-resize")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sub = dir.appendingPathComponent("Subfolder", isDirectory: true)
        let nested = sub.appendingPathComponent("NestedFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: nested.appendingPathComponent("leaf.txt"))

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 800, height: 340))
        colView.disableLiveQuickLookView = true
        colView.currentDirectory = dir
        colView.setEntries(FileService.loadEntries(at: dir), sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        colView.layoutSubtreeIfNeeded()

        colView.selectURLs([sub])
        await colView.waitForPendingColumnLoads()
        colView.layoutSubtreeIfNeeded()
        #expect(colView.columnWidths.count == 2)

        // Option-drag column 0 by +70pt -> both columns adopt the same width
        let start0 = try #require(colView.columnWidths.first)
        let expectedUniform = round(start0 + 70)
        colView.simulateColumnDividerDragForTesting(at: 0, deltaX: 70, optionPressed: true)
        #expect(colView.columnWidths.count == 2)
        #expect(abs(colView.columnWidths[0] - expectedUniform) <= 1.0)
        #expect(abs(colView.columnWidths[1] - expectedUniform) <= 1.0)

        // Newly opened child column inherits the uniform width until reset
        colView.selectURLsForTesting([nested], inColumn: 1)
        await colView.waitForPendingColumnLoads()
        colView.layoutSubtreeIfNeeded()
        #expect(colView.columnWidths.count == 3)
        #expect(abs(colView.columnWidths[2] - expectedUniform) <= 1.0)
    }

    @MainActor
    @Test("FileColumnsView shows MillerPreviewColumnView for single file with metadata and removes it on folder or empty selection")
    func millerPreviewColumnLifecycleAndMetadata() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-miller-preview-col")
        defer { try? FileManager.default.removeItem(at: dir) }

        let folder = dir.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pngURL = dir.appendingPathComponent("hero.png")
        try writeSamplePNG(to: pngURL, width: 160, height: 90)
        let txtURL = dir.appendingPathComponent("notes.txt")
        try Data("Hello Miller Preview".utf8).write(to: txtURL)

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 760, height: 380))
        colView.disableLiveQuickLookView = true
        colView.currentDirectory = dir
        colView.setEntries(FileService.loadEntries(at: dir), sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        colView.layoutSubtreeIfNeeded()

        #expect(colView.isPreviewColumnVisible == false)
        #expect(colView.displayedColumnContainerSubviewCount == 1)

        // Select single PNG file -> inline preview column appears with dimensions
        colView.selectURLs([pngURL])
        colView.layoutSubtreeIfNeeded()
        #expect(colView.isPreviewColumnVisible == true)
        #expect(colView.displayedColumnContainerSubviewCount == 2)
        let previewCol = try #require(colView.previewColumnForTesting)
        #expect(previewCol.displayedFilenameForTesting == "hero.png")
        #expect(!previewCol.displayedKindForTesting.isEmpty)
        #expect(!previewCol.displayedSizeForTesting.isEmpty)
        #expect(!previewCol.displayedModifiedForTesting.isEmpty)
        #expect(previewCol.previewSurfaceForTesting.hasInstantiatedQuickLookViewForTesting == false)
        await previewCol.waitForPendingMetadataForTesting()
        #expect(previewCol.displayedDimensionsForTesting?.contains("160") == true)
        #expect(previewCol.displayedDimensionsForTesting?.contains("90") == true)

        // Multi-select removes inline preview column cleanly
        colView.selectURLs([pngURL, txtURL])
        colView.layoutSubtreeIfNeeded()
        #expect(colView.isPreviewColumnVisible == false)
        #expect(colView.displayedColumnContainerSubviewCount == 1)

        // Selecting a directory removes preview column and appends child directory column
        colView.selectURLs([txtURL])
        colView.layoutSubtreeIfNeeded()
        #expect(colView.isPreviewColumnVisible == true)

        colView.selectURLs([folder])
        await colView.waitForPendingColumnLoads()
        colView.layoutSubtreeIfNeeded()
        #expect(colView.isPreviewColumnVisible == false)
        #expect(colView.columnWidths.count == 2)

        // Clearing selection keeps preview column removed
        colView.selectURLs([txtURL])
        colView.layoutSubtreeIfNeeded()
        #expect(colView.isPreviewColumnVisible == true)
        colView.deselectAllEntries()
        colView.layoutSubtreeIfNeeded()
        #expect(colView.isPreviewColumnVisible == false)
    }

    @MainActor
    @Test("FileGalleryView respects disableLiveQuickLookView gate, switches hero previews, and preserves keyboard navigation")
    func galleryLivePreviewSwitchingAndKeyboardNavigation() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-gallery-live-preview")
        defer { try? FileManager.default.removeItem(at: dir) }

        let pdfURL = dir.appendingPathComponent("a-guide.pdf")
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: pdfURL)
        let txtURL = dir.appendingPathComponent("b-readme.txt")
        try Data("Gallery snippet line 1\nLine 2".utf8).write(to: txtURL)

        let cloudEntry = FileEntry(
            url: URL(string: "gotoo-cloud://googleDrive/\(UUID().uuidString)/file/remote.pdf")!,
            name: "c-cloud.pdf",
            isDirectory: false,
            fileSize: 2048,
            modificationDate: Date(),
            creationDate: Date(),
            localizedKind: "PDF Document",
            isRemote: true,
            cloudSyncState: .cloudOnly
        )

        let gallery = FileGalleryView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        gallery.disableLiveQuickLookView = true
        gallery.currentDirectory = dir

        let localEntries = FileService.loadEntries(at: dir)
        let allEntries = localEntries + [cloudEntry]
        gallery.setEntries(allEntries)
        gallery.layoutSubtreeIfNeeded()

        // Headless gate prevents QLPreviewView instantiation for local PDF
        #expect(gallery.heroTitleTextForTesting == "a-guide.pdf")
        #expect(gallery.heroDisplayModeForTesting == .thumbnail)
        #expect(gallery.heroSurfaceForTesting.hasInstantiatedQuickLookViewForTesting == false)
        #expect(gallery.heroSurfaceForTesting.acceptsFirstResponder == false)

        // Arrow-right switches to text file and loads snippet
        let rightArrow = try #require(makeKeyEvent(keyCode: 124))
        gallery.forwardKeyDown(rightArrow)
        #expect(gallery.heroTitleTextForTesting == "b-readme.txt")
        try await Task.sleep(for: .milliseconds(120))
        #expect(gallery.heroDisplayModeForTesting == .textSnippet)
        #expect(gallery.heroSurfaceForTesting.displayedTextSnippetForTesting?.contains("Gallery snippet line 1") == true)

        // Arrow-right switches to cloud-only entry -> stays thumbnail fallback without QLPreviewView
        gallery.forwardKeyDown(rightArrow)
        #expect(gallery.heroTitleTextForTesting == "c-cloud.pdf")
        #expect(gallery.heroDisplayModeForTesting == .thumbnail)
        #expect(gallery.heroSurfaceForTesting.hasInstantiatedQuickLookViewForTesting == false)

        // Space triggers onQuickLook, Escape clears selection, Return triggers onRenameRequested
        var quickLookCount = 0
        var renameCount = 0
        var cancelCount = 0
        gallery.onQuickLook = { quickLookCount += 1 }
        gallery.onRenameRequested = { renameCount += 1 }
        gallery.onCancelOrClearSelection = { cancelCount += 1 }

        let spaceEv = try #require(makeKeyEvent(keyCode: 49, characters: " "))
        #expect(InlineQuickLookSurface.shouldForwardNavigationKey(spaceEv) == true)
        gallery.heroSurfaceForTesting.keyDown(with: spaceEv)
        #expect(quickLookCount == 1)

        let returnEv = try #require(makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(InlineQuickLookSurface.shouldForwardNavigationKey(returnEv) == true)
        gallery.heroSurfaceForTesting.keyDown(with: returnEv)
        #expect(renameCount == 1)

        let escEv = try #require(makeKeyEvent(keyCode: 53, characters: "\u{1B}"))
        #expect(InlineQuickLookSurface.shouldForwardNavigationKey(escEv) == true)
        gallery.heroSurfaceForTesting.keyDown(with: escEv)
        #expect(cancelCount == 1)
        #expect(gallery.selectedEntries.isEmpty)
    }

    @MainActor
    @Test("disableLiveQuickLookView propagates from FileBrowserView and MainWindowController to gallery, columns, and preview panel")
    func disableLiveQuickLookViewPropagation() {
        _ = NSApplication.shared

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        #expect(browser.galleryView.disableLiveQuickLookView == false)
        #expect(browser.columnsView.disableLiveQuickLookView == false)

        browser.disableLiveQuickLookView = true
        #expect(browser.galleryView.disableLiveQuickLookView == true)
        #expect(browser.columnsView.disableLiveQuickLookView == true)

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            state.applyTheme(preset: origSettings.themePreset, appearance: origSettings.appearanceMode)
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.disableLiveQuickLookView = true
        controller.bootstrap()

        #expect(controller.previewPanel.disableLiveQuickLookView == true)
        #expect(controller.workspaceGrid.disableLiveQuickLookView == true)
        if let activeBrowser = controller.workspaceGrid.activePaneView(for: state.activeTab)?.browserView {
            #expect(activeBrowser.disableLiveQuickLookView == true)
            #expect(activeBrowser.galleryView.disableLiveQuickLookView == true)
            #expect(activeBrowser.columnsView.disableLiveQuickLookView == true)
        }
    }

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var messages: [String] = []
        var priorities: [NSAccessibilityPriorityLevel] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            messages.append(message)
            priorities.append(priority)
        }
    }

    @MainActor
    private final class VirtualClock {
        var now: Date = Date(timeIntervalSince1970: 1_700_000_000)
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
    private func makeMouseEvent(
        type: NSEvent.EventType,
        locationInWindow: NSPoint,
        clickCount: Int = 1,
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type,
            location: locationInWindow,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: clickCount,
            pressure: type == .leftMouseUp ? 0 : 1
        )
    }

    @MainActor
    @Test("MillerColumnResizeHandleView supports keyboard arrows, Shift/Option steps, Return/Space auto-fit, and key-view loop rebuilds")
    func millerColumnResizeHandleKeyboardAndKeyViewLoop() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-miller-a11y-kbd")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sub = dir.appendingPathComponent("Subfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: sub.appendingPathComponent("item.txt"))

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 800, height: 360))
        colView.disableLiveQuickLookView = true
        colView.currentDirectory = dir
        let harness = makeAnnouncementHarness()
        colView.announcementService = harness.service

        var keyViewLoopRebuildCount = 0
        colView.onKeyViewLoopNeedsRebuild = {
            keyViewLoopRebuildCount += 1
        }

        colView.setEntries(FileService.loadEntries(at: dir), sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        colView.layoutSubtreeIfNeeded()
        #expect(keyViewLoopRebuildCount >= 1)

        let handle0 = try #require(colView.columnResizeHandleForTesting(at: 0))
        #expect(handle0.acceptsFirstResponder == true)
        let focusables0 = GotooKeyViewLoop.focusableViews(in: colView)
        let hasHandle0 = focusables0.contains(where: { $0 === handle0 })
        #expect(hasHandle0 == true)

        let initialWidth = try #require(colView.columnWidths.first)

        // Right arrow (+24pt)
        let rightArrow = try #require(makeKeyEvent(keyCode: 124))
        handle0.keyDown(with: rightArrow)
        colView.layoutSubtreeIfNeeded()
        #expect(abs((colView.columnWidths.first ?? 0) - round(initialWidth + 24)) <= 1.0)

        // Shift+Right arrow (+48pt)
        let shiftRight = try #require(makeKeyEvent(keyCode: 124, modifiers: [.shift]))
        handle0.keyDown(with: shiftRight)
        colView.layoutSubtreeIfNeeded()
        #expect(abs((colView.columnWidths.first ?? 0) - round(initialWidth + 72)) <= 1.0)

        // Left arrow (-24pt)
        let leftArrow = try #require(makeKeyEvent(keyCode: 123))
        handle0.keyDown(with: leftArrow)
        colView.layoutSubtreeIfNeeded()
        #expect(abs((colView.columnWidths.first ?? 0) - round(initialWidth + 48)) <= 1.0)

        // Return resets to auto-fit idealWidth
        let returnKey = try #require(makeKeyEvent(keyCode: 36, characters: "\r"))
        handle0.keyDown(with: returnKey)
        colView.layoutSubtreeIfNeeded()
        #expect(abs((colView.columnWidths.first ?? 0) - initialWidth) <= 1.0)

        // Open child column -> key-view loop rebuild fires and both handles are focusable
        let rebuildsBeforeSub = keyViewLoopRebuildCount
        colView.selectURLs([sub])
        await colView.waitForPendingColumnLoads()
        colView.layoutSubtreeIfNeeded()
        #expect(colView.columnWidths.count == 2)
        #expect(keyViewLoopRebuildCount > rebuildsBeforeSub)

        let handle1 = try #require(colView.columnResizeHandleForTesting(at: 1))
        let focusables1 = GotooKeyViewLoop.focusableViews(in: colView)
        let hasHandle1 = focusables1.contains(where: { $0 === handle1 })
        #expect(hasHandle1 == true)

        // Option+Right resizes all columns uniformly
        let optionRight = try #require(makeKeyEvent(keyCode: 124, modifiers: [.option]))
        let baseWidth = colView.columnWidths[0]
        handle0.keyDown(with: optionRight)
        colView.layoutSubtreeIfNeeded()
        #expect(abs(colView.columnWidths[0] - round(baseWidth + 24)) <= 1.0)
        #expect(abs(colView.columnWidths[1] - round(baseWidth + 24)) <= 1.0)

        // Clearing columns triggers key-view loop rebuild
        let rebuildsBeforeClear = keyViewLoopRebuildCount
        colView.deselectAllEntries()
        colView.layoutSubtreeIfNeeded()
        #expect(colView.columnWidths.count == 1)
        #expect(keyViewLoopRebuildCount > rebuildsBeforeClear)
    }

    @MainActor
    @Test("MillerColumnResizeHandleView exposes single-pointer resize menu, respects drag threshold, and avoids menu on drag")
    func millerColumnResizeHandleSinglePointerMenuAndDragGuard() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-miller-a11y-menu")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sub = dir.appendingPathComponent("Child", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: sub.appendingPathComponent("leaf.txt"))

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 800, height: 360))
        colView.disableLiveQuickLookView = true
        colView.currentDirectory = dir
        colView.setEntries(FileService.loadEntries(at: dir), sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        colView.layoutSubtreeIfNeeded()
        colView.selectURLs([sub])
        await colView.waitForPendingColumnLoads()
        colView.layoutSubtreeIfNeeded()

        let handle0 = try #require(colView.columnResizeHandleForTesting(at: 0))
        handle0.singleClickMenuDelay = 0
        var presentedMenus: [NSMenu] = []
        handle0.onMenuPresentationRequested = { menu, _ in
            presentedMenus.append(menu)
        }

        // Down arrow opens resize menu via handleKeyboardSecondaryAction
        let downArrow = try #require(makeKeyEvent(keyCode: 125))
        handle0.keyDown(with: downArrow)
        #expect(presentedMenus.count == 1)

        // Menu has Widen, Narrow, separator, Auto-fit column, Auto-fit all columns
        let menu = try #require(presentedMenus.first)
        let actionItems = menu.items.filter { !$0.isSeparatorItem }
        #expect(actionItems.count == 4)

        let initialWidth0 = colView.columnWidths[0]
        let initialWidth1 = colView.columnWidths[1]

        // Trigger Widen (+24pt)
        let widenItem = actionItems[0]
        _ = widenItem.target?.perform(widenItem.action, with: widenItem)
        colView.layoutSubtreeIfNeeded()
        #expect(abs(colView.columnWidths[0] - round(initialWidth0 + 24)) <= 1.0)

        // Trigger Narrow (-24pt)
        let narrowItem = actionItems[1]
        _ = narrowItem.target?.perform(narrowItem.action, with: narrowItem)
        colView.layoutSubtreeIfNeeded()
        #expect(abs(colView.columnWidths[0] - initialWidth0) <= 1.0)

        // Resize both columns then trigger Auto-fit column vs Auto-fit all columns
        colView.simulateColumnDividerDragForTesting(at: 0, deltaX: 60, optionPressed: true)
        #expect(abs(colView.columnWidths[0] - round(initialWidth0 + 60)) <= 1.0)
        #expect(abs(colView.columnWidths[1] - round(initialWidth0 + 60)) <= 1.0)

        let autoFitColItem = actionItems[2]
        _ = autoFitColItem.target?.perform(autoFitColItem.action, with: autoFitColItem)
        colView.layoutSubtreeIfNeeded()
        #expect(abs(colView.columnWidths[0] - initialWidth0) <= 1.0)
        #expect(abs(colView.columnWidths[1] - round(initialWidth0 + 60)) <= 1.0)

        let autoFitAllItem = actionItems[3]
        _ = autoFitAllItem.target?.perform(autoFitAllItem.action, with: autoFitAllItem)
        colView.layoutSubtreeIfNeeded()
        #expect(abs(colView.columnWidths[1] - initialWidth1) <= 1.0)

        // Single click with < 3pt movement opens menu; drag >= 3pt does not open menu
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 360),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = colView
        colView.layoutSubtreeIfNeeded()

        let centerInWindow = handle0.convert(NSPoint(x: handle0.bounds.midX, y: handle0.bounds.midY), to: nil)
        let menusBeforeClick = presentedMenus.count
        let down1 = try #require(makeMouseEvent(type: .leftMouseDown, locationInWindow: centerInWindow, clickCount: 1))
        let up1 = try #require(makeMouseEvent(type: .leftMouseUp, locationInWindow: NSPoint(x: centerInWindow.x + 1, y: centerInWindow.y), clickCount: 1))
        handle0.mouseDown(with: down1)
        handle0.mouseUp(with: up1)
        #expect(presentedMenus.count == menusBeforeClick + 1)

        // Dragging >= 3pt suppresses single-click menu
        let menusBeforeDrag = presentedMenus.count
        let dragDown = try #require(makeMouseEvent(type: .leftMouseDown, locationInWindow: centerInWindow, clickCount: 1))
        let dragMove = try #require(
            makeMouseEvent(type: .leftMouseDragged, locationInWindow: NSPoint(x: centerInWindow.x + 12, y: centerInWindow.y), clickCount: 1)
        )
        let dragUp = try #require(makeMouseEvent(type: .leftMouseUp, locationInWindow: NSPoint(x: centerInWindow.x + 12, y: centerInWindow.y), clickCount: 1))
        handle0.mouseDown(with: dragDown)
        handle0.mouseDragged(with: dragMove)
        handle0.mouseUp(with: dragUp)
        #expect(presentedMenus.count == menusBeforeDrag)
    }

    @MainActor
    @Test("MillerColumnResizeHandleView fulfills VoiceOver splitter contract, announces changes, and skips duplicate announcements at bounds")
    func millerColumnResizeHandleVoiceOverContractAndAnnouncements() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-miller-a11y-vo")
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("a".utf8).write(to: dir.appendingPathComponent("notes.txt"))

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 720, height: 340))
        colView.disableLiveQuickLookView = true
        let harness = makeAnnouncementHarness()
        colView.announcementService = harness.service
        colView.setEntries(FileService.loadEntries(at: dir), sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        colView.layoutSubtreeIfNeeded()

        let handle = try #require(colView.columnResizeHandleForTesting(at: 0))
        let initialWidth = try #require(colView.columnWidths.first)

        #expect(handle.isAccessibilityElement() == true)
        #expect(handle.accessibilityRole() == .splitter)
        #expect((handle.accessibilityLabel() ?? "").isEmpty == false)
        #expect((handle.accessibilityHelp() ?? "").isEmpty == false)
        #expect(handle.accessibilityMinValue() as? Int == Int(FileColumnsView.minColumnWidth))
        #expect(handle.accessibilityMaxValue() as? Int == Int(FileColumnsView.maxColumnWidth))
        #expect(handle.accessibilityValue() as? Int == Int(initialWidth.rounded()))

        // VoiceOver increment (+24pt) updates value and announces on .fileList channel
        #expect(handle.accessibilityPerformIncrement() == true)
        colView.layoutSubtreeIfNeeded()
        #expect(handle.accessibilityValue() as? Int == Int(round(initialWidth + 24)))
        harness.scheduler.advance(by: 0.25)
        #expect(harness.poster.messages.count == 1)

        // VoiceOver decrement (-24pt)
        #expect(handle.accessibilityPerformDecrement() == true)
        colView.layoutSubtreeIfNeeded()
        #expect(handle.accessibilityValue() as? Int == Int(initialWidth.rounded()))
        harness.scheduler.advance(by: 0.25)
        #expect(harness.poster.messages.count == 2)

        // Clamp at minimum bound -> extra decrement does not emit duplicate announcement
        colView.simulateColumnDividerDragForTesting(at: 0, deltaX: -5000)
        #expect(handle.accessibilityValue() as? Int == Int(FileColumnsView.minColumnWidth))
        let countAtMin = harness.poster.messages.count
        #expect(handle.accessibilityPerformDecrement() == true)
        harness.scheduler.advance(by: 0.25)
        #expect(harness.poster.messages.count == countAtMin)

        // VoiceOver press resets to idealWidth and announces
        #expect(handle.accessibilityPerformPress() == true)
        colView.layoutSubtreeIfNeeded()
        #expect(handle.accessibilityValue() as? Int == Int(initialWidth.rounded()))
        harness.scheduler.advance(by: 0.25)
        #expect(harness.poster.messages.count == countAtMin + 1)
    }

    @MainActor
    @Test("MillerColumnView preserves legacy vertical scroller hit-test priority when handle is 24pt wide")
    func millerColumnLegacyVerticalScrollerHitTestPriority() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-miller-legacy-scroller")
        defer { try? FileManager.default.removeItem(at: dir) }

        for idx in 0..<40 {
            try Data("x".utf8).write(to: dir.appendingPathComponent(String(format: "file-%02d.txt", idx)))
        }

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 640, height: 180))
        colView.disableLiveQuickLookView = true
        colView.setEntries(FileService.loadEntries(at: dir), sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        colView.layoutSubtreeIfNeeded()

        let scrollView = try #require(colView.columnScrollViewForTesting(at: 0))
        let handle = try #require(colView.columnResizeHandleForTesting(at: 0))
        colView.setColumnPreferredScrollerStyleProviderForTesting(at: 0) { .legacy }
        colView.layoutSubtreeIfNeeded()

        if let scroller = scrollView.verticalScroller, !scroller.isHidden {
            let columnView = try #require(handle.superview)
            let scrollerMidInColumn = columnView.convert(NSPoint(x: scroller.bounds.midX, y: scroller.bounds.midY), from: scroller)
            let scrollerPointInParent = columnView.convert(scrollerMidInColumn, to: columnView.superview)
            let legacyHit = columnView.hitTest(scrollerPointInParent)
            #expect(legacyHit === scroller)

            colView.setColumnPreferredScrollerStyleProviderForTesting(at: 0) { .overlay }
            let overlayHit = columnView.hitTest(scrollerPointInParent)
            #expect(overlayHit === handle)
        }
    }

    @MainActor
    @Test("FileGalleryView populates local folder counts asynchronously, respects hidden-file setting, and caches per directory")
    func galleryHeroAsyncFolderCountAndCache() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let origShowHidden = state.settings.showHiddenFiles
        defer {
            state.updateSettings { $0.showHiddenFiles = origShowHidden }
        }
        state.updateSettings { $0.showHiddenFiles = false }

        let dirA = try makeTempDir(prefix: "gotoo-gallery-count-a")
        let dirB = try makeTempDir(prefix: "gotoo-gallery-count-b")
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }

        let folderA = dirA.appendingPathComponent("a-docs", isDirectory: true)
        let folderB = dirA.appendingPathComponent("b-empty", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: folderA.appendingPathComponent("one.txt"))
        try Data("2".utf8).write(to: folderA.appendingPathComponent("two.txt"))
        try Data("hidden".utf8).write(to: folderA.appendingPathComponent(".secret"))

        let folderInDirB = dirB.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: folderInDirB, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folderInDirB.appendingPathComponent("x.txt"))

        let gallery = FileGalleryView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        gallery.disableLiveQuickLookView = true
        gallery.currentDirectory = dirA

        let entriesA = FileService.loadEntries(at: dirA).sorted { $0.name < $1.name }
        gallery.setEntries(entriesA)
        gallery.layoutSubtreeIfNeeded()

        let firstEntry = try #require(entriesA.first)
        #expect(gallery.heroTitleTextForTesting == "a-docs")
        // Initial meta uses entry.formattedSize synchronously before async count finishes.
        #expect(gallery.heroMetaTextForTesting == "\(firstEntry.localizedKind) · \(firstEntry.formattedSize) · \(firstEntry.formattedDate)")

        let fmt = GotooL10n.text("gallery.folderItemCountFormat", defaultValue: "%lld items")
        await gallery.waitForPendingFolderCountForTesting()
        #expect(gallery.heroMetaTextForTesting == "\(firstEntry.localizedKind) · \(String(format: fmt, 2)) · \(firstEntry.formattedDate)")
        #expect(gallery.folderCountCacheSizeForTesting == 1)

        // Step to second folder and wait for its count (0 items).
        let rightArrow = try #require(makeKeyEvent(keyCode: 124))
        let leftArrow = try #require(makeKeyEvent(keyCode: 123))
        gallery.forwardKeyDown(rightArrow)
        #expect(gallery.heroTitleTextForTesting == "b-empty")
        await gallery.waitForPendingFolderCountForTesting()
        let secondEntry = entriesA[1]
        #expect(gallery.heroMetaTextForTesting == "\(secondEntry.localizedKind) · \(String(format: fmt, 0)) · \(secondEntry.formattedDate)")
        #expect(gallery.folderCountCacheSizeForTesting == 2)

        // Stepping back to a-docs hits the cache synchronously without awaiting a background scan.
        gallery.forwardKeyDown(leftArrow)
        #expect(gallery.heroTitleTextForTesting == "a-docs")
        #expect(gallery.heroMetaTextForTesting == "\(firstEntry.localizedKind) · \(String(format: fmt, 2)) · \(firstEntry.formattedDate)")

        // Changing showHiddenFiles misses the previous cache key and includes hidden files (3 items).
        state.updateSettings { $0.showHiddenFiles = true }
        gallery.forwardKeyDown(rightArrow)
        gallery.forwardKeyDown(leftArrow)
        await gallery.waitForPendingFolderCountForTesting()
        #expect(gallery.heroMetaTextForTesting == "\(firstEntry.localizedKind) · \(String(format: fmt, 3)) · \(firstEntry.formattedDate)")

        // Switching currentDirectory clears the folder count cache.
        gallery.currentDirectory = dirB
        #expect(gallery.folderCountCacheSizeForTesting == 0)
        gallery.setEntries(FileService.loadEntries(at: dirB))
        await gallery.waitForPendingFolderCountForTesting()
        #expect(gallery.heroMetaTextForTesting.contains(String(format: fmt, 1)))
    }

    @MainActor
    @Test("FileGalleryView rapid arrow stepping cancels stale folder counts and empty setEntries cancels pending work")
    func galleryHeroRapidArrowSteppingCancelsStaleCounts() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-gallery-rapid-step")
        defer { try? FileManager.default.removeItem(at: dir) }

        let largeDir = dir.appendingPathComponent("a-large", isDirectory: true)
        let smallDir = dir.appendingPathComponent("b-small", isDirectory: true)
        let leafFile = dir.appendingPathComponent("c-note.txt")
        try FileManager.default.createDirectory(at: largeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: smallDir, withIntermediateDirectories: true)
        for idx in 0..<400 {
            try Data().write(to: largeDir.appendingPathComponent("item-\(idx).txt"))
        }
        try Data("hi".utf8).write(to: smallDir.appendingPathComponent("only.txt"))
        try Data("leaf".utf8).write(to: leafFile)

        let gallery = FileGalleryView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        gallery.disableLiveQuickLookView = true
        gallery.currentDirectory = dir

        let entries = FileService.loadEntries(at: dir).sorted { $0.name < $1.name }
        let rightArrow = try #require(makeKeyEvent(keyCode: 124))
        let leftArrow = try #require(makeKeyEvent(keyCode: 123))

        gallery.setEntries(entries)
        // Step immediately past a-large -> b-small -> c-note.txt before a-large completes.
        gallery.forwardKeyDown(rightArrow)
        gallery.forwardKeyDown(rightArrow)
        #expect(gallery.heroTitleTextForTesting == "c-note.txt")

        let fileEntry = entries[2]
        await gallery.waitForPendingFolderCountForTesting()
        try await Task.sleep(for: .milliseconds(60))
        #expect(gallery.heroTitleTextForTesting == "c-note.txt")
        #expect(gallery.heroMetaTextForTesting == "\(fileEntry.localizedKind) · \(fileEntry.formattedSize) · \(fileEntry.formattedDate)")

        // Step back to b-small and confirm its count populates without stale a-large overwrite.
        gallery.forwardKeyDown(leftArrow)
        await gallery.waitForPendingFolderCountForTesting()
        let smallEntry = entries[1]
        let fmt = GotooL10n.text("gallery.folderItemCountFormat", defaultValue: "%lld items")
        #expect(gallery.heroTitleTextForTesting == "b-small")
        #expect(gallery.heroMetaTextForTesting == "\(smallEntry.localizedKind) · \(String(format: fmt, 1)) · \(smallEntry.formattedDate)")

        // Step to a-large and immediately clear entries -> empty state must stay blank and not be overwritten.
        gallery.forwardKeyDown(leftArrow)
        gallery.setEntries([])
        await gallery.waitForPendingFolderCountForTesting()
        try await Task.sleep(for: .milliseconds(60))
        #expect(gallery.heroMetaTextForTesting.isEmpty)
    }

    @MainActor
    @Test("FileGalleryView skips enumeration for remote, archive, cloud-only, and unreadable folders")
    func galleryHeroSkipsNonLocalAndUnreadableFolders() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-gallery-nonlocal")
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date()
        let remoteFolder = FileEntry(
            url: URL(string: "gotoo-cloud://googleDrive/\(UUID().uuidString)/folder/remote")!,
            name: "1-remote-folder",
            isDirectory: true,
            modificationDate: now,
            localizedKind: "Folder",
            isRemote: true
        )
        let cloudOnlyFolder = FileEntry(
            url: dir.appendingPathComponent("2-cloud-only-folder", isDirectory: true),
            name: "2-cloud-only-folder",
            isDirectory: true,
            modificationDate: now,
            localizedKind: "Folder",
            cloudSyncState: .cloudOnly
        )
        // Create files inside 2-cloud-only-folder to prove cloud-only folders are never enumerated.
        try FileManager.default.createDirectory(at: cloudOnlyFolder.url, withIntermediateDirectories: true)
        try Data("should-not-count".utf8).write(to: cloudOnlyFolder.url.appendingPathComponent("child.txt"))

        let archiveFolder = FileEntry(
            url: ArchiveLocationURL.make(archiveURL: dir.appendingPathComponent("bundle.zip"), internalPath: "nested"),
            name: "3-archive-folder",
            isDirectory: true,
            modificationDate: now,
            localizedKind: "Folder"
        )
        let missingLocalFolder = FileEntry(
            url: dir.appendingPathComponent("4-deleted-folder", isDirectory: true),
            name: "4-deleted-folder",
            isDirectory: true,
            modificationDate: now,
            localizedKind: "Folder"
        )

        let gallery = FileGalleryView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        gallery.disableLiveQuickLookView = true
        gallery.currentDirectory = dir
        let entries = [remoteFolder, cloudOnlyFolder, archiveFolder, missingLocalFolder]
        gallery.setEntries(entries)

        let rightArrow = try #require(makeKeyEvent(keyCode: 124))
        for (idx, entry) in entries.enumerated() {
            if idx > 0 {
                gallery.forwardKeyDown(rightArrow)
            }
            await gallery.waitForPendingFolderCountForTesting()
            try await Task.sleep(for: .milliseconds(30))
            let expected = "\(entry.localizedKind) · \(entry.formattedSize) · \(entry.formattedDate)"
            #expect(gallery.heroMetaTextForTesting == expected)
        }
        #expect(gallery.folderCountCacheSizeForTesting == 0)
    }

    @MainActor
    @Test("FileGalleryView updateHero returns in O(1) main-actor time on a directory with thousands of files")
    func galleryHeroReturnsQuicklyOnLargeDirectory() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "gotoo-gallery-large-dir")
        defer { try? FileManager.default.removeItem(at: dir) }

        let hugeFolder = dir.appendingPathComponent("huge-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: hugeFolder, withIntermediateDirectories: true)
        let fileCount = 2_500
        for idx in 0..<fileCount {
            try Data().write(to: hugeFolder.appendingPathComponent("f-\(idx).txt"))
        }

        let gallery = FileGalleryView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        gallery.disableLiveQuickLookView = true
        gallery.currentDirectory = dir
        let entries = FileService.loadEntries(at: dir)
        let folderEntry = try #require(entries.first)

        let start = ContinuousClock.now
        gallery.setEntries(entries)
        let elapsed = start.duration(to: .now)

        // Synchronous updateHero path must not block the main actor enumerating 2,500 files.
        #expect(elapsed < .milliseconds(250))
        #expect(gallery.heroMetaTextForTesting == "\(folderEntry.localizedKind) · \(folderEntry.formattedSize) · \(folderEntry.formattedDate)")

        await gallery.waitForPendingFolderCountForTesting()
        let expectedCount = String(format: GotooL10n.text("gallery.folderItemCountFormat", defaultValue: "%lld items"), fileCount)
        #expect(gallery.heroMetaTextForTesting == "\(folderEntry.localizedKind) · \(expectedCount) · \(folderEntry.formattedDate)")
    }
}
