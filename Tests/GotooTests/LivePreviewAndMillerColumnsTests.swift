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
        try await Task.sleep(nanoseconds: 120_000_000)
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
}
