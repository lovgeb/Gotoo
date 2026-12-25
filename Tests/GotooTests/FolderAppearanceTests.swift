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
}
