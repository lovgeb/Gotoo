import AppKit
import Darwin
import Foundation
import Testing
@testable import GotooCore

@Suite("Smart Folder Symbols & xattr Colors", .serialized)
struct FolderAppearanceTests {

    private func makeTempDir(name: String? = nil) throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-folder-appearance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        if let name {
            let child = base.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            return child
        }
        return base
    }

    private func touch(_ name: String, in dir: URL) throws {
        let url = dir.appendingPathComponent(name)
        try Data("sample".utf8).write(to: url)
    }

    // MARK: - Classification Priority

    @Test("Classification enforces strict priority order across all tiers")
    func classificationPriorityOrder() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Empty folder
        let emptyDir = root.appendingPathComponent("PlainFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        let emptyRes = FolderAppearanceService.classifyDirectory(at: emptyDir)
        #expect(emptyRes.source == .empty)
        #expect(emptyRes.symbolName == "tray")

        // 2. Folders-only beats empty
        let subDir = emptyDir.appendingPathComponent("ChildDir", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let foldersOnlyRes = FolderAppearanceService.classifyDirectory(at: emptyDir)
        #expect(foldersOnlyRes.source == .foldersOnly)
        #expect(foldersOnlyRes.symbolName == "rectangle.stack.fill")

        // 3. Leading file kind (< 3 files) beats folders-only
        try touch("a.pdf", in: emptyDir)
        try touch("b.txt", in: emptyDir)
        let leadingRes = FolderAppearanceService.classifyDirectory(at: emptyDir)
        #expect(leadingRes.source == .leadingFileKind)
        #expect(leadingRes.symbolName == "doc.richtext.fill")

        // 4. Majority file kind (>= 3 files and >= 60% of one kind) beats leading
        let mediaDir = root.appendingPathComponent("MediaBox", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        try touch("1.png", in: mediaDir)
        try touch("2.jpg", in: mediaDir)
        try touch("3.heic", in: mediaDir)
        try touch("4.txt", in: mediaDir)
        try touch("5.pdf", in: mediaDir)
        let majorityRes = FolderAppearanceService.classifyDirectory(at: mediaDir)
        #expect(majorityRes.source == .majorityFileKind)
        #expect(majorityRes.symbolName == "photo.fill")

        // 5. Code project markers beat majority file kind
        for (markerName, expectedSymbol) in [
            ("Package.swift", "swift"),
            ("package.json", "chevron.left.forwardslash.chevron.right"),
            ("Cargo.toml", "chevron.left.forwardslash.chevron.right"),
            ("go.mod", "chevron.left.forwardslash.chevron.right"),
            (".git", "chevron.left.forwardslash.chevron.right"),
        ] {
            let repoDir = root.appendingPathComponent("Repo-\(markerName.replacingOccurrences(of: ".", with: "_"))", isDirectory: true)
            try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
            try touch("1.png", in: repoDir)
            try touch("2.png", in: repoDir)
            try touch("3.png", in: repoDir)
            if markerName == ".git" {
                try FileManager.default.createDirectory(at: repoDir.appendingPathComponent(".git"), withIntermediateDirectories: true)
            } else {
                try touch(markerName, in: repoDir)
            }
            let repoRes = FolderAppearanceService.classifyDirectory(at: repoDir)
            #expect(repoRes.source == .codeProject)
            #expect(repoRes.symbolName == expectedSymbol)
        }

        let xcodeDir = root.appendingPathComponent("AppProject", isDirectory: true)
        try FileManager.default.createDirectory(at: xcodeDir.appendingPathComponent("Demo.xcodeproj"), withIntermediateDirectories: true)
        let xcodeRes = FolderAppearanceService.classifyDirectory(at: xcodeDir)
        #expect(xcodeRes.source == .codeProject)
        #expect(xcodeRes.symbolName == "hammer.fill")

        // 6. Localized & English name keywords beat code project markers
        let invoicesDir = root.appendingPathComponent("Invoices", isDirectory: true)
        try FileManager.default.createDirectory(at: invoicesDir, withIntermediateDirectories: true)
        try touch("package.json", in: invoicesDir)
        let invoicesRes = FolderAppearanceService.classifyDirectory(at: invoicesDir)
        #expect(invoicesRes.source == .nameKeyword)
        #expect(invoicesRes.symbolName == "doc.text.fill")

        let zhClientsDir = root.appendingPathComponent("重要客户资料", isDirectory: true)
        try FileManager.default.createDirectory(at: zhClientsDir, withIntermediateDirectories: true)
        let zhClientsRes = FolderAppearanceService.classifyDirectory(at: zhClientsDir)
        #expect(zhClientsRes.source == .nameKeyword)
        #expect(zhClientsRes.symbolName == "person.2.fill")

        // 7. Finder special folder detection
        let docsURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
        #expect(FolderAppearanceService.isFinderSpecialFolder(docsURL))

        // 8. User xattr override beats everything (including name keywords & code markers)
        try FolderAppearanceService.writeOverride(
            FolderAppearanceOverride(symbolName: "camera.fill", colorHex: "#FFB224"),
            for: invoicesDir
        )
        let overrideRes = FolderAppearanceService.classifyDirectory(at: invoicesDir)
        #expect(overrideRes.source == .userOverride)
        #expect(overrideRes.symbolName == "camera.fill")
        #expect(overrideRes.colorHex == "#FFB224")
        #expect(overrideRes.hasUserOverride)
        #expect(overrideRes.automaticSource == .nameKeyword)
        #expect(overrideRes.automaticSymbolName == "doc.text.fill")

        // 9. Locked fallback for unreadable directory (only when running as non-root)
        if geteuid() != 0 {
            let lockedDir = root.appendingPathComponent("SecretBox", isDirectory: true)
            try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedDir.path)
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)
            }
            let lockedRes = FolderAppearanceService.classifyDirectory(at: lockedDir)
            #expect(lockedRes.source == .locked)
            #expect(lockedRes.symbolName == "lock.fill")
        }
    }

    // MARK: - Automatic Symbols Toggle

    @Test("Disabling automatic folder symbols hides automatic badges while preserving user xattr overrides")
    func automaticTogglePreservesUserOverrides() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let autoFolder = root.appendingPathComponent("Invoices", isDirectory: true)
        let customFolder = root.appendingPathComponent("Scans", isDirectory: true)
        try FileManager.default.createDirectory(at: autoFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: customFolder, withIntermediateDirectories: true)

        try FolderAppearanceService.writeOverride(
            FolderAppearanceOverride(symbolName: "camera.fill", colorHex: "#FFB224"),
            for: customFolder
        )

        let autoDisabled = FolderAppearanceService.classifyDirectory(at: autoFolder, automaticEnabled: false)
        #expect(autoDisabled.symbolName == nil)
        #expect(autoDisabled.colorHex == nil)
        #expect(autoDisabled.source == .generic)

        let customStillShown = FolderAppearanceService.classifyDirectory(at: customFolder, automaticEnabled: false)
        #expect(customStillShown.symbolName == "camera.fill")
        #expect(customStillShown.colorHex == "#FFB224")
        #expect(customStillShown.source == .userOverride)
    }

    // MARK: - Xattr Persistence, Rename/Move Survival, and Clear

    @Test("Xattr override persists across rename and move operations and clears cleanly")
    func xattrReadWriteMoveAndClear() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let original = root.appendingPathComponent("Scans", isDirectory: true)
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)

        #expect(FolderAppearanceService.readOverride(for: original) == nil)

        let expected = FolderAppearanceOverride(symbolName: "camera.fill", colorHex: "#FFB224")
        try FolderAppearanceService.writeOverride(expected, for: original)
        #expect(FolderAppearanceService.readOverride(for: original) == expected)

        // Rename & move into subdirectory
        let destinationParent = root.appendingPathComponent("MovedParent", isDirectory: true)
        try FileManager.default.createDirectory(at: destinationParent, withIntermediateDirectories: true)
        let moved = destinationParent.appendingPathComponent("ArchivedScans", isDirectory: true)
        try FileManager.default.moveItem(at: original, to: moved)

        #expect(FolderAppearanceService.readOverride(for: moved) == expected)

        // Clear xattr
        try FolderAppearanceService.writeOverride(nil, for: moved)
        #expect(FolderAppearanceService.readOverride(for: moved) == nil)

        // Clearing again when already absent succeeds without error
        try FolderAppearanceService.writeOverride(nil, for: moved)

        // Non-local URL throws FileOpError
        let remoteURL = URL(string: "sftp://example.com/folder")!
        #expect(throws: FileOpError.self) {
            try FolderAppearanceService.writeOverride(expected, for: remoteURL)
        }
    }

    // MARK: - Actor Caching & Eligibility

    @Test("FolderAppearanceService actor caches, respects LRU limit, and invalidates on updates")
    func actorCachingAndInvalidation() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let service = FolderAppearanceService(maxConcurrentScans: 2, maxCachedEntries: 2)
        let dirA = root.appendingPathComponent("Alpha", isDirectory: true)
        let dirB = root.appendingPathComponent("Beta", isDirectory: true)
        let dirC = root.appendingPathComponent("Gamma", isDirectory: true)
        for dir in [dirA, dirB, dirC] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let resA = await service.appearance(for: dirA)
        #expect(resA?.source == .empty)
        #expect(await service.cachedCount == 1)

        _ = await service.appearance(for: dirB)
        _ = await service.appearance(for: dirC)
        #expect(await service.cachedCount == 2)

        try FolderAppearanceService.writeOverride(FolderAppearanceOverride(symbolName: "star.fill", colorHex: "#3B82F6"), for: dirC)
        await service.invalidate(url: dirC)
        let refreshedC = await service.appearance(for: dirC)
        #expect(refreshedC?.source == .userOverride)
        #expect(refreshedC?.symbolName == "star.fill")
        #expect(refreshedC?.colorHex == "#3B82F6")

        // Symlink is ineligible
        let link = root.appendingPathComponent("LinkToA")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dirA)
        #expect(!FolderAppearanceService.isEligibleDirectory(at: link))
        #expect(await service.appearance(for: link) == nil)
    }

    // MARK: - UndoService Round-Trips

    @Test("UndoService supports single and batch folderAppearanceChanges Undo and Redo round-trips")
    func undoServiceFolderAppearanceRoundTrip() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        var folders: [URL] = []
        for idx in 1...5 {
            let dir = root.appendingPathComponent("Project-\(idx)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            folders.append(dir)
        }

        let initialExisting = FolderAppearanceOverride(symbolName: "briefcase.fill", colorHex: "#30A46C")
        try FolderAppearanceService.writeOverride(initialExisting, for: folders[0])

        let updated = FolderAppearanceOverride(symbolName: "camera.fill", colorHex: "#FFB224")
        var changes: [(url: URL, previous: FolderAppearanceOverride?, updated: FolderAppearanceOverride?)] = []
        for dir in folders {
            let prev = FolderAppearanceService.readOverride(for: dir)
            try FolderAppearanceService.writeOverride(updated, for: dir)
            changes.append((url: dir, previous: prev, updated: updated))
        }

        let undoService = UndoService()
        undoService.record(.folderAppearanceChanges(changes, label: "Change Folder Symbol"))
        #expect(undoService.canUndo)

        // Undo restores all 5 folders (folder 0 -> initialExisting, folders 1..4 -> nil)
        let undoResult = undoService.undo()
        if case .failure(let err) = undoResult {
            Issue.record("Undo failed: \(err.message)")
        }
        #expect(FolderAppearanceService.readOverride(for: folders[0]) == initialExisting)
        for dir in folders.dropFirst() {
            #expect(FolderAppearanceService.readOverride(for: dir) == nil)
        }
        #expect(undoService.canRedo)

        // Redo reapplies updated override to all 5 folders
        let redoResult = undoService.redo()
        if case .failure(let err) = redoResult {
            Issue.record("Redo failed: \(err.message)")
        }
        for dir in folders {
            #expect(FolderAppearanceService.readOverride(for: dir) == updated)
        }
    }

    // MARK: - Context Menu & Symbol Picker Sheet

    @Test("FileContextMenu exposes Choose Symbol, Folder Color dots, and Back to Automatic Symbol for local folders")
    @MainActor
    func contextMenuExposesFolderAppearanceItems() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("Clients", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let entry = FileService.makeEntry(for: folder)

        let ctx = FileContextMenu()
        let uncustomizedMenu = ctx.buildMenu(for: [entry], directory: root, hasClipboard: false, hasOtherPane: false)
        let chooseTitle = GotooL10n.text("contextMenu.chooseFolderSymbol", defaultValue: "Choose Symbol…")
        let resetTitle = GotooL10n.text("contextMenu.resetFolderAppearance", defaultValue: "Back to Automatic Symbol")

        #expect(uncustomizedMenu.items.contains { $0.title == chooseTitle })
        #expect(uncustomizedMenu.items.contains { $0.view is FolderColorMenuRowView })
        #expect(!uncustomizedMenu.items.contains { $0.title == resetTitle })

        try FolderAppearanceService.writeOverride(FolderAppearanceOverride(symbolName: "star.fill", colorHex: "#3B82F6"), for: folder)
        let customizedMenu = ctx.buildMenu(for: [entry], directory: root, hasClipboard: false, hasOtherPane: false)
        #expect(customizedMenu.items.contains { $0.title == resetTitle })

        // Regular file does NOT expose folder appearance controls
        let fileURL = root.appendingPathComponent("readme.txt")
        try Data("hi".utf8).write(to: fileURL)
        let fileEntry = FileService.makeEntry(for: fileURL)
        let fileMenu = ctx.buildMenu(for: [fileEntry], directory: root, hasClipboard: false, hasOtherPane: false)
        #expect(!fileMenu.items.contains { $0.title == chooseTitle })
        #expect(!fileMenu.items.contains { $0.view is FolderColorMenuRowView })
    }

    @Test("FolderSymbolPickerSheetController updates live hover preview and filters symbols")
    @MainActor
    func symbolPickerLiveHoverPreviewAndFilters() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("Scans", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let entry = FileService.makeEntry(for: folder)
        let appearance = FolderAppearanceService.classifyDirectory(at: folder)

        let controller = FolderSymbolPickerSheetController(
            entries: [entry],
            primaryAppearance: appearance,
            initialOverride: nil
        )
        #expect(controller.reasonTextForTesting == appearance.automaticReasonDescription)
        #expect(controller.previewImageForTesting != nil)

        controller.setHoveredSymbol("star.fill")
        #expect(controller.livePreviewAppearance.symbolName == "star.fill")
        controller.setHoveredSymbol(nil)
        #expect(controller.livePreviewAppearance.symbolName == appearance.automaticSymbolName)

        controller.selectSymbol("camera.fill")
        controller.selectColorHex("#FFB224")
        #expect(controller.livePreviewAppearance.symbolName == "camera.fill")
        #expect(controller.livePreviewAppearance.colorHex == "#FFB224")

        controller.applyAction()
        #expect(controller.decision == .apply(symbolName: "camera.fill", colorHex: "#FFB224"))

        let filtered = FolderSymbolCatalog.filtered(category: .media, query: "camera")
        #expect(filtered.contains { $0.symbolName == "camera.fill" })
    }

    // MARK: - Retina 2x Optical Centering Regression

    @Test("Retina 2x folder symbol compositing and picker sheet controls maintain optical centering")
    @MainActor
    func retina2xFolderSymbolOpticalCentering() throws {
        let canvasSize = NSSize(width: 64, height: 64)
        let emptyBase = NSImage(size: canvasSize, flipped: false) { _ in true }
        let appearance = FolderResolvedAppearance(
            symbolName: "camera.fill",
            colorHex: nil,
            source: .userOverride,
            hasUserOverride: true
        )
        let composited = ThumbnailService.renderFolderIcon(
            size: 64,
            baseFolderImage: emptyBase,
            appearance: appearance,
            isDark: false
        )

        let scale = 2
        let pw = Int(canvasSize.width) * scale
        let ph = Int(canvasSize.height) * scale
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pw,
                pixelsHigh: ph,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        rep.size = canvasSize
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        composited.draw(in: NSRect(origin: .zero, size: canvasSize), from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        var minX = pw
        var maxX = -1
        var minY = ph
        var maxY = -1
        let data = try #require(rep.bitmapData)
        let bpr = rep.bytesPerRow
        let spp = rep.samplesPerPixel
        for y in 0..<ph {
            let row = data.advanced(by: y * bpr)
            for x in 0..<pw where row[x * spp + (spp - 1)] > 16 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }

        #expect(maxX > minX)
        #expect(maxY > minY)

        let inkMidXPt = (CGFloat(minX) + CGFloat(maxX + 1)) / (2.0 * CGFloat(scale))
        let inkMidYPt = canvasSize.height - (CGFloat(minY) + CGFloat(maxY + 1)) / (2.0 * CGFloat(scale))
        let targetRect = ThumbnailService.folderSymbolTargetRect(for: NSRect(origin: .zero, size: canvasSize))

        // Within 1.0px (0.5pt) of the target folder body optical center at @2x
        #expect(abs(inkMidXPt - targetRect.midX) <= 0.5)
        #expect(abs(inkMidYPt - targetRect.midY) <= 0.5)
    }

    // MARK: - Accessibility & Keyboard Navigation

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
            )
        )
    }

    @Test("FolderSymbolTileView supports keyboard grid navigation, focus rings, target size, and VoiceOver semantics")
    @MainActor
    func symbolTileKeyboardNavigationAndAccessibility() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("Projects", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let entry = FileService.makeEntry(for: folder)
        let appearance = FolderAppearanceService.classifyDirectory(at: folder)

        // All catalog options expose non-empty localized display names rather than raw SF Symbol identifiers
        for option in FolderSymbolCatalog.options {
            #expect(!option.localizedDisplayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        let codeOption = try #require(
            FolderSymbolCatalog.options.first { $0.symbolName == "chevron.left.forwardslash.chevron.right" }
        )
        #expect(codeOption.localizedDisplayName != codeOption.symbolName)

        let controller = FolderSymbolPickerSheetController(
            entries: [entry],
            primaryAppearance: appearance,
            initialOverride: nil
        )
        let window = try #require(controller.window)
        let tiles = controller.tileViewsForTesting
        #expect(tiles.count == FolderSymbolCatalog.options.count)
        #expect(tiles.count >= 10)

        let firstTile = tiles[0]
        #expect((firstTile as NSView) is GotooFocusableView)
        #expect(firstTile.isAccessibilityElement())
        #expect(firstTile.accessibilityRole() == .radioButton)
        #expect(firstTile.accessibilityLabel() == firstTile.option.localizedDisplayName)
        #expect(firstTile.isAccessibilitySelected() == false)
        #expect((firstTile.accessibilityValue() as? Int) == 0)

        for tile in tiles {
            #expect(tile.frame.width >= DesignTokens.minPointerTarget)
            #expect(tile.frame.height >= DesignTokens.minPointerTarget)
        }

        // Focus first tile and verify keyboard focus ring state and arrow-key grid navigation
        #expect(window.makeFirstResponder(firstTile))
        #expect(firstTile.showsKeyboardFocusRing)

        firstTile.keyDown(with: try makeKeyEvent(keyCode: 124))  // Right -> index 1
        #expect(window.firstResponder === tiles[1])

        tiles[1].keyDown(with: try makeKeyEvent(keyCode: 125))  // Down -> next row
        #expect(window.firstResponder !== tiles[1])
        let downTile = try #require(window.firstResponder as? FolderSymbolTileView)

        downTile.keyDown(with: try makeKeyEvent(keyCode: 126))  // Up -> back to index 1
        #expect(window.firstResponder === tiles[1])

        tiles[1].keyDown(with: try makeKeyEvent(keyCode: 123))  // Left -> index 0
        #expect(window.firstResponder === tiles[0])

        tiles[0].keyDown(with: try makeKeyEvent(keyCode: 119))  // End -> last tile
        #expect(window.firstResponder === tiles[tiles.count - 1])

        tiles[tiles.count - 1].keyDown(with: try makeKeyEvent(keyCode: 115))  // Home -> first tile
        #expect(window.firstResponder === tiles[0])

        // Space activates selection and updates VoiceOver state
        tiles[0].keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(controller.selectedSymbolName == tiles[0].symbolName)
        #expect(tiles[0].isAccessibilitySelected())
        #expect((tiles[0].accessibilityValue() as? Int) == 1)

        // VoiceOver press selects another tile
        #expect(tiles[2].accessibilityPerformPress())
        #expect(controller.selectedSymbolName == tiles[2].symbolName)
        #expect(tiles[2].isAccessibilitySelected())
        #expect(!tiles[0].isAccessibilitySelected())
    }

    @Test("FolderColorDotStripView supports keyboard selection, radioGroup proxy children, 24pt targets, and label association")
    @MainActor
    func colorDotStripKeyboardAndAccessibility() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("Design", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let entry = FileService.makeEntry(for: folder)
        let appearance = FolderAppearanceService.classifyDirectory(at: folder)

        let controller = FolderSymbolPickerSheetController(
            entries: [entry],
            primaryAppearance: appearance,
            initialOverride: nil
        )
        let window = try #require(controller.window)
        let strip = controller.colorRowViewForTesting

        #expect((strip as NSView) is GotooFocusableView)
        #expect(strip.isAccessibilityElement())
        #expect(strip.accessibilityRole() == .radioGroup)
        #expect((strip.accessibilityTitleUIElement() as? NSTextField) === controller.colorRowLabelForTesting)

        let children = try #require(strip.accessibilityChildren() as? [GotooAccessibilityProxyElement])
        #expect(children.count == 1 + LocationColorPalette.options.count)
        let expectedDefaultName = GotooL10n.text("folderPicker.color.default", defaultValue: "Default")
        #expect(children[0].accessibilityLabel() == expectedDefaultName)
        #expect(children[0].accessibilityRole() == .radioButton)
        #expect(children[0].isAccessibilitySelected())

        for (offset, opt) in LocationColorPalette.options.enumerated() {
            let child = children[offset + 1]
            #expect(child.accessibilityRole() == .radioButton)
            #expect(child.accessibilityLabel() == opt.name)
        }
        for idx in 0..<strip.colorOptions.count {
            let hitRect = strip.hitRect(at: idx)
            #expect(hitRect.width >= DesignTokens.minPointerTarget)
            #expect(hitRect.height >= DesignTokens.minPointerTarget)
        }

        // VoiceOver press on a color proxy selects that color
        #expect(children[1].accessibilityPerformPress())
        #expect(controller.selectedColorHex == LocationColorPalette.options[0].hex)
        #expect((strip.accessibilityValue() as? String) == LocationColorPalette.options[0].name)

        // Keyboard Left/Right/Home/End/Space/Return navigation
        #expect(window.makeFirstResponder(strip))
        #expect(strip.showsKeyboardFocusRing)

        strip.keyDown(with: try makeKeyEvent(keyCode: 124))  // Right -> index 2
        #expect(controller.selectedColorHex == LocationColorPalette.options[1].hex)

        strip.keyDown(with: try makeKeyEvent(keyCode: 123))  // Left -> index 1
        #expect(controller.selectedColorHex == LocationColorPalette.options[0].hex)

        strip.keyDown(with: try makeKeyEvent(keyCode: 119))  // End -> last color
        #expect(controller.selectedColorHex == LocationColorPalette.options.last?.hex)

        strip.keyDown(with: try makeKeyEvent(keyCode: 115))  // Home -> Default (nil)
        #expect(controller.selectedColorHex == nil)

        strip.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(controller.selectedColorHex == nil)

        // Menu row also associates its visible label with its color dot strip
        let menuRow = FolderColorMenuRowView(frame: NSRect(x: 0, y: 0, width: 268, height: 48), selectedHex: nil)
        #expect((menuRow.dotStripForTesting.accessibilityTitleUIElement() as? NSTextField) === menuRow.titleLabelForTesting)
    }

    @Test("FolderSymbolPickerSheetController preserves visual key-view loop order and recovers focus after filtering")
    @MainActor
    func pickerKeyViewLoopAndFocusRecovery() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let entry = FileService.makeEntry(for: folder)
        let appearance = FolderAppearanceService.classifyDirectory(at: folder)

        let controller = FolderSymbolPickerSheetController(
            entries: [entry],
            primaryAppearance: appearance,
            initialOverride: nil
        )
        let window = try #require(controller.window)

        #expect(controller.preferredInitialFirstResponder() === controller.searchFieldForTesting.textField)
        let roots = controller.keyViewLoopRoots()
        #expect(roots.count == 7)
        #expect(roots[0] === controller.colorRowViewForTesting)
        #expect(roots[1] === controller.searchFieldForTesting)
        #expect(roots[2] === controller.categoryPillForTesting)
        #expect(roots[3] === controller.gridContainerForTesting)
        #expect(roots[4] === controller.automaticButtonForTesting)
        #expect(roots[5] === controller.cancelButtonForTesting)
        #expect(roots[6] === controller.applyButtonForTesting)

        // Focus a tile, then filter to zero results: gridContainer is skipped and focus recovers to searchField
        let firstTile = try #require(controller.tileViewsForTesting.first)
        #expect(window.makeFirstResponder(firstTile))

        controller.setSearchQueryForTesting("zzzz-no-such-symbol-999")
        #expect(controller.tileViewsForTesting.isEmpty)
        #expect(!controller.emptyLabelForTesting.isHidden)
        #expect(!controller.keyViewLoopRoots().contains { $0 === controller.gridContainerForTesting })
        let recoveredToSearch =
            window.firstResponder === controller.searchFieldForTesting.textField
            || ((window.firstResponder as? NSTextView)?.delegate as? NSTextField) === controller.searchFieldForTesting.textField
        #expect(recoveredToSearch)
    }

    @Test("FolderSymbolPickerSheetController scales cleanly to 200% text size without overlap or clipping")
    @MainActor
    func pickerTextScalingTo200Percent() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let entry = FileService.makeEntry(for: folder)
        let appearance = FolderAppearanceService.classifyDirectory(at: folder)

        let controller = FolderSymbolPickerSheetController(
            entries: [entry],
            primaryAppearance: appearance,
            initialOverride: nil
        )
        #expect((controller as AnyObject) is any TextScaleResponsive)

        let basePreviewH = controller.previewCardForTesting.frame.height
        let baseSearchH = controller.searchFieldForTesting.frame.height
        let baseCategoryH = controller.categoryPillForTesting.frame.height
        let baseFooterH = controller.applyButtonForTesting.frame.height

        DesignTokens.configureTextScale(2.0)
        controller.applyTextScale()

        #expect(controller.previewCardForTesting.frame.height > basePreviewH)
        #expect(controller.searchFieldForTesting.frame.height > baseSearchH)
        #expect(controller.categoryPillForTesting.frame.height > baseCategoryH)
        #expect(controller.applyButtonForTesting.frame.height > baseFooterH)

        // No vertical overlaps between stacked sections
        #expect(controller.previewCardForTesting.frame.minY >= controller.colorRowViewForTesting.frame.maxY)
        #expect(controller.colorRowViewForTesting.frame.minY >= controller.searchFieldForTesting.frame.maxY)
        #expect(controller.searchFieldForTesting.frame.minY >= controller.categoryPillForTesting.frame.maxY)
        #expect(controller.categoryPillForTesting.frame.minY >= controller.gridContainerForTesting.frame.maxY)
        #expect(controller.gridContainerForTesting.frame.minY >= controller.applyButtonForTesting.frame.maxY)

        // No horizontal overlaps on color row and footer buttons
        #expect(controller.colorRowViewForTesting.frame.minX >= controller.colorRowLabelForTesting.frame.maxX)
        #expect(controller.cancelButtonForTesting.frame.minX >= controller.automaticButtonForTesting.frame.maxX)
        #expect(controller.applyButtonForTesting.frame.minX >= controller.cancelButtonForTesting.frame.maxX)

        for tile in controller.tileViewsForTesting {
            #expect(tile.frame.width >= DesignTokens.minPointerTarget)
            #expect(tile.frame.height >= DesignTokens.minPointerTarget)
        }
    }

    @Test("FolderSymbolPickerSheetController announces debounced filter counts without initial noise or stealing focus")
    @MainActor
    func pickerFilterStatusAnnouncements() throws {
        final class MockPoster: AccessibilityAnnouncementPosting {
            var posted: [(message: String, priority: NSAccessibilityPriorityLevel, element: Any?)] = []

            func postAnnouncement(
                _ message: String,
                priority: NSAccessibilityPriorityLevel,
                element: Any?
            ) {
                posted.append((message, priority, element))
            }
        }

        final class ManualScheduler: AccessibilityAnnouncementScheduling {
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

            var now = Date(timeIntervalSince1970: 1_700_000_000)
            private var entries: [Entry] = []

            func schedule(
                after delay: TimeInterval,
                action: @escaping @MainActor @Sendable () -> Void
            ) -> AccessibilityScheduledWork {
                let entry = Entry(fireAt: now.addingTimeInterval(max(0, delay)), action: action)
                entries.append(entry)
                return entry
            }

            func advance(by seconds: TimeInterval) {
                let target = now.addingTimeInterval(max(0, seconds))
                while true {
                    let due =
                        entries
                        .filter { !$0.isCancelled && $0.fireAt <= target }
                        .sorted { $0.fireAt < $1.fireAt }
                    guard let next = due.first else { break }
                    entries.removeAll { $0.id == next.id }
                    now = next.fireAt
                    next.action()
                }
                now = target
                entries.removeAll { $0.isCancelled }
            }
        }

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let entry = FileService.makeEntry(for: folder)
        let appearance = FolderAppearanceService.classifyDirectory(at: folder)

        let poster = MockPoster()
        let scheduler = ManualScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { scheduler.now },
            isLowPriorityEnabled: { true }
        )

        let controller = FolderSymbolPickerSheetController(
            entries: [entry],
            primaryAppearance: appearance,
            initialOverride: nil
        )
        controller.announcementService = service
        let window = try #require(controller.window)
        #expect(window.makeFirstResponder(controller.searchFieldForTesting.textField))

        // Initial load does not emit a spurious status announcement
        scheduler.advance(by: 0.5)
        #expect(poster.posted.isEmpty)

        // Filtering announces debounced match count without moving focus
        controller.setSearchQueryForTesting("camera")
        #expect(poster.posted.isEmpty)
        scheduler.advance(by: 0.3)
        #expect(poster.posted.count == 1)
        let expectedCountMessage = String(
            format: GotooL10n.text("folderPicker.matchingSymbolsCount", defaultValue: "%lld matching symbols"),
            Int64(controller.tileViewsForTesting.count)
        )
        #expect(poster.posted[0].message == expectedCountMessage)
        #expect(poster.posted[0].priority == .medium)
        #expect((poster.posted[0].element as? NSWindow) === window)
        let stillFocusedOnSearch =
            window.firstResponder === controller.searchFieldForTesting.textField
            || ((window.firstResponder as? NSTextView)?.delegate as? NSTextField) === controller.searchFieldForTesting.textField
        #expect(stillFocusedOnSearch)

        // Empty result announces localized empty state
        controller.setSearchQueryForTesting("zzzz-no-such-symbol-999")
        scheduler.advance(by: 0.3)
        #expect(poster.posted.count == 2)
        let expectedEmpty = GotooL10n.text("folderPicker.noMatchingSymbols", defaultValue: "No matching symbols")
        #expect(poster.posted[1].message == expectedEmpty)
    }

    @Test("FileContextMenu exposes native keyboard-accessible Folder Color submenu alongside FolderColorMenuRowView")
    @MainActor
    func contextMenuExposesAccessibleFolderColorSubmenu() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("Clients", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let entry = FileService.makeEntry(for: folder)

        let ctx = FileContextMenu()
        var receivedHexes: [String?] = []
        ctx.onAction = { action in
            if case .setFolderColor(let hex) = action {
                receivedHexes.append(hex)
            }
        }

        let menu = ctx.buildMenu(for: [entry], directory: root, hasClipboard: false, hasOtherPane: false)
        let colorTitle = GotooL10n.text("contextMenu.folderColor", defaultValue: "Folder Color")
        let defaultTitle = GotooL10n.text("folderPicker.color.default", defaultValue: "Default")

        #expect(menu.items.contains { $0.view is FolderColorMenuRowView })
        let colorSubmenuItem = try #require(menu.items.first { $0.title == colorTitle && $0.submenu != nil })
        let submenu = try #require(colorSubmenuItem.submenu)

        for opt in LocationColorPalette.options {
            #expect(submenu.items.contains { $0.title == opt.name })
        }
        let defaultItem = try #require(submenu.items.first { $0.title == defaultTitle })
        #expect(defaultItem.state == .on)

        let firstColor = LocationColorPalette.options[0]
        let firstColorItem = try #require(submenu.items.first { $0.title == firstColor.name })
        #expect(firstColorItem.state == .off)
        if let action = firstColorItem.action {
            _ = (firstColorItem.target as? NSObject)?.perform(action, with: firstColorItem)
        }
        if let action = defaultItem.action {
            _ = (defaultItem.target as? NSObject)?.perform(action, with: defaultItem)
        }
        #expect(receivedHexes == [firstColor.hex, nil])

        // Customized folder checks the active color in the submenu
        try FolderAppearanceService.writeOverride(FolderAppearanceOverride(symbolName: nil, colorHex: firstColor.hex), for: folder)
        let customizedMenu = ctx.buildMenu(for: [entry], directory: root, hasClipboard: false, hasOtherPane: false)
        let customizedSub = try #require(customizedMenu.items.first { $0.title == colorTitle }?.submenu)
        #expect(customizedSub.items.first { $0.title == firstColor.name }?.state == .on)
        #expect(customizedSub.items.first { $0.title == defaultTitle }?.state == .off)

        // Regular file omits the Folder Color submenu
        let fileURL = root.appendingPathComponent("note.txt")
        try Data("hi".utf8).write(to: fileURL)
        let fileEntry = FileService.makeEntry(for: fileURL)
        let fileMenu = ctx.buildMenu(for: [fileEntry], directory: root, hasClipboard: false, hasOtherPane: false)
        #expect(!fileMenu.items.contains { $0.title == colorTitle && $0.submenu != nil })
    }
}
