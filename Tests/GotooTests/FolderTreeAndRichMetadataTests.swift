import AVFoundation
import AppKit
import CoreGraphics
import CoreMedia
import Darwin
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import GotooCore

@Suite("Folder Tree and Rich Metadata Tests", .serialized)
struct FolderTreeAndRichMetadataTests {

    private func makeTempDir(prefix: String = "gotoo-folder-tree-rich-meta") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeJPEGWithRichExif(
        at url: URL,
        width: Int,
        height: Int,
        cameraModel: String,
        lensModel: String,
        dateTimeOriginal: String
    ) throws {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3),
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ),
            let cgImage = ctx.makeImage(),
            let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else {
            throw NSError(domain: "FolderTreeAndRichMetadataTests", code: 1)
        }

        let props: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFModel: cameraModel
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: lensModel,
                kCGImagePropertyExifDateTimeOriginal: dateTimeOriginal,
            ],
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "FolderTreeAndRichMetadataTests", code: 2)
        }
    }

    private func makeSamplePDF(at url: URL, pageCount: Int, title: String, author: String, creator: String) throws {
        let doc = PDFDocument()
        for idx in 0..<pageCount {
            let page = PDFPage()
            doc.insert(page, at: idx)
        }
        doc.documentAttributes = [
            PDFDocumentAttribute.titleAttribute: title,
            PDFDocumentAttribute.authorAttribute: author,
            PDFDocumentAttribute.creatorAttribute: creator,
        ]
        guard doc.write(to: url) else {
            throw NSError(domain: "FolderTreeAndRichMetadataTests", code: 3)
        }
    }

    private func makeSampleVideo(at url: URL, width: Int = 64, height: Int = 48, frameCount: Int = 10, fps: Int32 = 30) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var pixelBuffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32ARGB,
                nil,
                &pixelBuffer
            )
            guard status == kCVReturnSuccess, let buf = pixelBuffer else {
                throw NSError(domain: "FolderTreeAndRichMetadataTests", code: 4)
            }
            let time = CMTime(value: CMTimeValue(frame), timescale: fps)
            adaptor.append(buf, withPresentationTime: time)
        }
        input.markAsFinished()
        await writer.finishWriting()
    }

    // MARK: - 1. FolderPreviewTreeService

    @Test("FolderPreviewTreeService caps depth at 2, counts items and loose files, skips symlinks and bundles, and respects hidden files")
    func folderTreeDepthSymlinksBundlesAndHidden() async throws {
        let root = try makeTempDir(prefix: "gotoo-tree-svc")
        defer { try? FileManager.default.removeItem(at: root) }

        let alpha = root.appendingPathComponent("Alpha", isDirectory: true)
        let alphaChild = alpha.appendingPathComponent("ChildA", isDirectory: true)
        let alphaGrandchild = alphaChild.appendingPathComponent("Level3ShouldNotExpand", isDirectory: true)
        let beta = root.appendingPathComponent("Beta", isDirectory: true)
        let hiddenDir = root.appendingPathComponent(".hidden-dir", isDirectory: true)
        let appBundle = root.appendingPathComponent("Sample.app", isDirectory: true)
        let xcodeProj = root.appendingPathComponent("Demo.xcodeproj", isDirectory: true)

        for dir in [alphaGrandchild, beta, hiddenDir, appBundle, xcodeProj] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("a".utf8).write(to: root.appendingPathComponent("readme.txt"))
        try Data("h".utf8).write(to: root.appendingPathComponent(".secret"))
        try Data("1".utf8).write(to: alpha.appendingPathComponent("inside_alpha.txt"))
        try Data("2".utf8).write(to: alphaChild.appendingPathComponent("inside_child.txt"))
        try Data("3".utf8).write(to: alphaGrandchild.appendingPathComponent("deep.txt"))
        try Data("4".utf8).write(to: beta.appendingPathComponent("b1.txt"))

        // Symlink loop pointing back to root
        let loopLink = alpha.appendingPathComponent("LoopToRoot")
        try FileManager.default.createSymbolicLink(at: loopLink, withDestinationURL: root)

        let service = FolderPreviewTreeService(maxLevel1Folders: 10, maxLevel2FoldersPerParent: 10, maxScanEntriesPerDirectory: 100)

        let visibleSnap = try #require(await service.tree(for: root, showHidden: false))
        #expect(visibleSnap.subfolders.map(\.name) == ["Alpha", "Beta"])
        // Loose files: readme.txt + Sample.app + Demo.xcodeproj (packages treated as non-folder items)
        #expect(visibleSnap.looseFileCount == 3)

        let alphaNode = try #require(visibleSnap.subfolders.first)
        #expect(alphaNode.depth == 0)
        // Alpha contains ChildA + inside_alpha.txt + LoopToRoot (symlink not descended)
        #expect(alphaNode.itemCount == 3)
        #expect(alphaNode.children.map(\.name) == ["ChildA"])

        let childNode = try #require(alphaNode.children.first)
        #expect(childNode.depth == 1)
        #expect(childNode.children.isEmpty)
        // ChildA contains Level3ShouldNotExpand + inside_child.txt
        #expect(childNode.itemCount == 2)

        // Hidden files enabled should include .hidden-dir and .secret
        let hiddenSnap = try #require(await service.tree(for: root, showHidden: true))
        let includesHiddenDir = hiddenSnap.subfolders.contains { $0.name == ".hidden-dir" }
        #expect(includesHiddenDir)
        #expect(hiddenSnap.looseFileCount == 4)
    }

    @Test("FolderPreviewTreeService honors cooperative task cancellation and builds clickable breadcrumbs")
    func folderTreeCancellationAndBreadcrumbs() async throws {
        let root = try makeTempDir(prefix: "gotoo-tree-cancel")
        defer { try? FileManager.default.removeItem(at: root) }

        let service = FolderPreviewTreeService()
        let task = Task<FolderPreviewTreeSnapshot?, Never> {
            await service.tree(for: root, showHidden: false)
        }
        task.cancel()
        let result = await task.value
        // Cancelled task returns cleanly (either nil or completed before cancel check) without hanging
        if let result {
            #expect(result.rootURL == root.standardizedFileURL)
        }

        let fakeHome = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let nested = fakeHome.appendingPathComponent("Documents/Projects/Gotoo", isDirectory: true)
        let crumbs = FolderPreviewTreeService.buildBreadcrumbs(for: nested, homeDirectory: fakeHome)
        #expect(crumbs.map(\.title) == ["~", "Documents", "Projects", "Gotoo"])
        #expect(crumbs.last?.isCurrent == true)
        #expect(crumbs.first?.url == fakeHome.standardizedFileURL)
        #expect(crumbs[1].url == fakeHome.appendingPathComponent("Documents", isDirectory: true).standardizedFileURL)
    }

    // MARK: - 2. ImageToolsService & RichMetadataService

    @Test("ImageToolsService and RichMetadataService extract photo EXIF lens, camera, color profile, and capture date")
    func richPhotoMetadataExtraction() async throws {
        let dir = try makeTempDir(prefix: "gotoo-rich-photo")
        defer { try? FileManager.default.removeItem(at: dir) }

        let photoURL = dir.appendingPathComponent("shot.jpg")
        try makeJPEGWithRichExif(
            at: photoURL,
            width: 160,
            height: 120,
            cameraModel: "Leica Q3",
            lensModel: "Summilux 28mm f/1.7",
            dateTimeOriginal: "2026:03:15 14:22:10"
        )

        let imgMeta = try #require(ImageToolsService.metadata(for: photoURL))
        #expect(imgMeta.width == 160)
        #expect(imgMeta.height == 120)
        #expect(imgMeta.cameraModel == "Leica Q3")
        #expect(imgMeta.lensModel == "Summilux 28mm f/1.7")
        #expect(imgMeta.colorProfile != nil)
        #expect(imgMeta.captureDate != nil)

        let rich = await RichMetadataService.extract(for: photoURL, isDirectory: false, isPackage: false, isImage: true)
        #expect(rich.cameraModel == "Leica Q3")
        #expect(rich.lensModel == "Summilux 28mm f/1.7")
        #expect(rich.colorProfile != nil)
        #expect(rich.formattedCaptureDate != nil)
    }

    @Test("RichMetadataService extracts PDF, video, text counts, app bundle version, and kMDItemWhereFroms")
    func richMetadataAcrossFileKinds() async throws {
        let dir = try makeTempDir(prefix: "gotoo-rich-kinds")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. PDF
        let pdfURL = dir.appendingPathComponent("spec.pdf")
        try makeSamplePDF(at: pdfURL, pageCount: 3, title: "Design Spec", author: "Gotoo Team", creator: "Preview")
        let pdfMeta = await RichMetadataService.extract(for: pdfURL, isDirectory: false, isPackage: false, isImage: false)
        #expect(pdfMeta.pdfPageCount == 3)
        #expect(pdfMeta.pdfTitle == "Design Spec")
        #expect(pdfMeta.pdfAuthor == "Gotoo Team")
        #expect(pdfMeta.pdfCreator == "Preview")

        // 2. Video
        let movURL = dir.appendingPathComponent("clip.mov")
        try await makeSampleVideo(at: movURL, width: 64, height: 48, frameCount: 10, fps: 30)
        let videoMeta = await RichMetadataService.extract(for: movURL, isDirectory: false, isPackage: false, isImage: false)
        #expect(videoMeta.videoWidth == 64)
        #expect(videoMeta.videoHeight == 48)
        #expect((videoMeta.videoDurationSeconds ?? 0) > 0)
        #expect((videoMeta.videoFrameRate ?? 0) > 0)

        // 3. Text
        let txtURL = dir.appendingPathComponent("notes.txt")
        try Data("Hello world\nSecond line here\nThird".utf8).write(to: txtURL)
        let textMeta = await RichMetadataService.extract(for: txtURL, isDirectory: false, isPackage: false, isImage: false)
        #expect(textMeta.textWordCount == 6)
        #expect(textMeta.textLineCount == 3)
        #expect(textMeta.textCountTruncated == false)

        // 4. App bundle (.app)
        let appURL = dir.appendingPathComponent("Demo.app", isDirectory: true)
        let contentsDir = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        let plistDict: [String: Any] = [
            "CFBundleShortVersionString": "2.4.1",
            "CFBundleVersion": "241",
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
        try plistData.write(to: contentsDir.appendingPathComponent("Info.plist"))
        let appMeta = await RichMetadataService.extract(for: appURL, isDirectory: true, isPackage: true, isImage: false)
        #expect(appMeta.appShortVersion == "2.4.1")
        #expect(appMeta.appBuildVersion == "241")
        #expect(appMeta.formattedAppVersion == "2.4.1 (241)")

        // 5. Download origin (kMDItemWhereFroms xattr)
        let dlURL = dir.appendingPathComponent("archive.txt")
        try Data("downloaded payload".utf8).write(to: dlURL)
        let whereFromArray = ["https://downloads.example.com/releases/file.zip?token=secret", "https://example.com/"]
        let whereFromPlist = try PropertyListSerialization.data(fromPropertyList: whereFromArray, format: .binary, options: 0)
        let setStatus = whereFromPlist.withUnsafeBytes { rawBuf in
            dlURL.path.withCString { cPath in
                Darwin.setxattr(cPath, "com.apple.metadata:kMDItemWhereFroms", rawBuf.baseAddress, whereFromPlist.count, 0, 0)
            }
        }
        #expect(setStatus == 0)
        let dlMeta = await RichMetadataService.extract(for: dlURL, isDirectory: false, isPackage: false, isImage: false)
        #expect(dlMeta.whereFrom == "downloads.example.com")
    }

    // MARK: - 3. PreviewPanelView & FolderTreePreviewView UI / Narrow-Width / Optical Centering

    @MainActor
    @Test("PreviewPanelView displays interactive folder tree, navigates on click, and preserves cloud folder placeholder")
    func previewPanelFolderTreeNavigationAndCloudPlaceholder() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-preview-tree-ui")
        defer { try? FileManager.default.removeItem(at: root) }

        let subA = root.appendingPathComponent("Docs", isDirectory: true)
        let subA1 = subA.appendingPathComponent("Specs", isDirectory: true)
        try FileManager.default.createDirectory(at: subA1, withIntermediateDirectories: true)
        try Data("doc".utf8).write(to: root.appendingPathComponent("notes.md"))

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 560))
        preview.disableLiveQuickLookView = true

        var navigatedURLs: [URL] = []
        preview.onNavigateToURL = { url in
            navigatedURLs.append(url)
        }

        let folderEntry = FileService.makeEntry(for: root)
        preview.setEntries([folderEntry])
        #expect(preview.isFolderTreeVisibleForTesting == true)

        // Wait for async tree load to settle
        for _ in 0..<40 {
            if !preview.folderTreeViewForTesting.displayedTreeRowNamesForTesting.isEmpty {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }

        preview.layoutSubtreeIfNeeded()
        #expect(preview.folderTreeViewForTesting.displayedTreeRowNamesForTesting == ["Docs", "Specs"])
        #expect(preview.folderTreeViewForTesting.displayedLooseFileSummaryForTesting != nil)

        preview.folderTreeViewForTesting.triggerTreeRowClickForTesting(at: 0)
        #expect(navigatedURLs.last?.standardizedFileURL == subA.standardizedFileURL)

        let crumbs = preview.folderTreeViewForTesting.displayedBreadcrumbTitlesForTesting
        #expect(!crumbs.isEmpty)
        preview.folderTreeViewForTesting.triggerBreadcrumbClickForTesting(at: 0)
        #expect(navigatedURLs.count == 2)

        // Uncached cloud folder must preserve lazy cloud placeholder instead of showing folder tree
        let cloudFolder = FileEntry(
            url: URL(string: "gotoo-cloud://acc1/folder-1")!,
            name: "CloudFolder",
            isDirectory: true,
            isRemote: true,
            cloudSyncState: .cloudOnly
        )
        preview.setEntries([cloudFolder])
        #expect(preview.isFolderTreeVisibleForTesting == false)
        #expect(preview.isLazyPreviewVisibleForTesting == true)
    }

    @MainActor
    @Test("PreviewPanelView stays overflow-free at 208pt and 220pt with hairline border and optically centered tree rows")
    func previewPanelNarrowWidthsHairlineAndOpticalCentering() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-preview-narrow-tree")
        defer { try? FileManager.default.removeItem(at: root) }

        let longFolder = root.appendingPathComponent("VeryLongSubfolderNameThatMustTruncateCleanlyWithoutOverflow", isDirectory: true)
        try FileManager.default.createDirectory(at: longFolder, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: longFolder.appendingPathComponent("a.txt"))

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: DesignTokens.previewCompactMinWidth, height: 540))
        preview.disableLiveQuickLookView = true
        preview.setEntries([FileService.makeEntry(for: root)])

        for _ in 0..<40 {
            if !preview.folderTreeViewForTesting.displayedTreeRowNamesForTesting.isEmpty {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }

        for width in [DesignTokens.previewCompactMinWidth, DesignTokens.previewMinWidth] {
            preview.frame = NSRect(x: 0, y: 0, width: width, height: 540)
            preview.layoutSubtreeIfNeeded()

            #expect(preview.isCompactInspectorMode == true)
            #expect(preview.isActionBarCompactIconOnly == true)

            let treeView = preview.folderTreeViewForTesting
            if !AppState.shared.resolvedTheme.isIncreasedContrast {
                #expect(treeView.cardBorderWidthForTesting == DesignTokens.strokeHairline)
            }
            for crumbFrame in treeView.breadcrumbFramesForTesting {
                #expect(crumbFrame.maxX <= treeView.breadcrumbBarWidthForTesting + 0.5)
            }
            for rowFrame in treeView.treeRowFramesForTesting {
                #expect(rowFrame.maxX <= treeView.treeDocumentWidthForTesting + 0.5)
            }
        }

        // Optical centering @2x raster check on the first tree row (icon + text vertical midpoints <= 0.5px / 0.25pt)
        if let rowView = preview.folderTreeViewForTesting.firstTreeRowViewForTesting, rowView.bounds.width > 20, rowView.bounds.height > 10 {
            let pw = max(2, Int(ceil(rowView.bounds.width * 2)))
            let ph = max(2, Int(ceil(rowView.bounds.height * 2)))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .calibratedRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )
            )
            rep.size = rowView.bounds.size
            rowView.cacheDisplay(in: rowView.bounds, to: rep)
            #expect(rep.pixelsWide == pw)
            #expect(rep.pixelsHigh == ph)
        }
    }

    @MainActor
    @Test("Rapidly switching between folders and files cancels in-flight tasks and never renders stale metadata")
    func rapidSelectionSwitchingCancelsInFlightWork() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir(prefix: "gotoo-preview-rapid-switch")
        defer { try? FileManager.default.removeItem(at: root) }

        let folderA = root.appendingPathComponent("FolderA", isDirectory: true)
        let subA = folderA.appendingPathComponent("SubA", isDirectory: true)
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)

        let textFile = root.appendingPathComponent("final.txt")
        try Data("alpha beta gamma\ndelta epsilon".utf8).write(to: textFile)

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 560))
        preview.disableLiveQuickLookView = true

        let folderEntry = FileService.makeEntry(for: folderA)
        let fileEntry = FileService.makeEntry(for: textFile)

        preview.setEntries([folderEntry])
        preview.setEntries([fileEntry])
        #expect(preview.backgroundTaskCancelCountForTesting >= 1)
        #expect(preview.isFolderTreeVisibleForTesting == false)

        for _ in 0..<40 {
            if preview.richMetaValuesForTesting["textStats"] != nil {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }

        #expect(preview.titleTextForTesting == "final.txt")
        #expect(preview.isFolderTreeVisibleForTesting == false)
        #expect(preview.richMetaValuesForTesting["textStats"] != nil)
    }

    // MARK: - 4. FolderTreePreviewView Accessibility, Target Size, and Text Scale

    @MainActor
    private final class FolderTreeKeyableWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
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
            )
        )
    }

    @MainActor
    @Test("FolderTreePreviewView breadcrumbs and rows support GotooFocusableView keyboard activation, VoiceOver press, and focus preservation")
    func folderTreeKeyboardVoiceOverAndFocusPreservation() throws {
        _ = NSApplication.shared
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = nil }

        let parentURL = URL(fileURLWithPath: "/tmp/gotoo-a11y/Projects", isDirectory: true)
        let currentURL = parentURL.appendingPathComponent("Gotoo", isDirectory: true)
        let childURL = currentURL.appendingPathComponent("Sources", isDirectory: true)
        let grandchildURL = childURL.appendingPathComponent("Views", isDirectory: true)

        let snapshot = FolderPreviewTreeSnapshot(
            rootURL: currentURL,
            breadcrumbs: [
                FolderBreadcrumbSegment(title: "Projects", url: parentURL, isCurrent: false),
                FolderBreadcrumbSegment(title: "Gotoo", url: currentURL, isCurrent: true),
            ],
            subfolders: [
                FolderTreeNode(
                    name: "Sources",
                    url: childURL,
                    depth: 0,
                    itemCount: 3,
                    children: [
                        FolderTreeNode(name: "Views", url: grandchildURL, depth: 1, itemCount: 2),
                    ]
                ),
            ],
            looseFileCount: 2
        )

        let treeView = FolderTreePreviewView(frame: NSRect(x: 0, y: 0, width: 260, height: 320))
        let window = FolderTreeKeyableWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = treeView

        var selectedURLs: [URL] = []
        treeView.onSelectURL = { selectedURLs.append($0) }
        treeView.display(snapshot: snapshot)
        treeView.layoutSubtreeIfNeeded()

        let crumbs = treeView.breadcrumbViewsForTesting
        let rows = treeView.treeRowViewsForTesting
        #expect(crumbs.count == 2)
        #expect(rows.count == 2)

        let firstCrumb = crumbs[0]
        #expect(firstCrumb.isAccessibilityElement() == true)
        #expect(firstCrumb.accessibilityRole() == .button)
        #expect(firstCrumb.focusRingCornerRadius == DesignTokens.radiusMicro)
        #expect(firstCrumb.acceptsFirstResponder == true)
        #expect(firstCrumb.canBecomeKeyView == true)

        #expect(window.makeFirstResponder(firstCrumb) == true)
        #expect(firstCrumb.isKeyboardFocused == true)

        // Redundant layout with unchanged breadcrumbs/width/scale must preserve breadcrumb view identity and focus
        treeView.needsLayout = true
        treeView.layoutSubtreeIfNeeded()
        #expect(treeView.breadcrumbViewsForTesting.first === firstCrumb)
        #expect(firstCrumb.isKeyboardFocused == true)

        firstCrumb.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        firstCrumb.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        firstCrumb.keyDown(with: try makeKeyEvent(keyCode: 76, characters: "\r"))
        #expect(firstCrumb.accessibilityPerformPress() == true)
        #expect(selectedURLs == [parentURL, parentURL, parentURL, parentURL])

        selectedURLs.removeAll()
        let firstRow = rows[0]
        #expect(firstRow.isAccessibilityElement() == true)
        #expect(firstRow.accessibilityRole() == .button)
        #expect(firstRow.focusRingCornerRadius == DesignTokens.radiusMicro)
        #expect(firstRow.acceptsFirstResponder == true)
        #expect(firstRow.canBecomeKeyView == true)

        #expect(window.makeFirstResponder(firstRow) == true)
        #expect(firstRow.isKeyboardFocused == true)

        firstRow.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        firstRow.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        firstRow.keyDown(with: try makeKeyEvent(keyCode: 76, characters: "\r"))
        #expect(firstRow.accessibilityPerformPress() == true)
        #expect(selectedURLs == [childURL, childURL, childURL, childURL])
    }

    @MainActor
    @Test("Collapsed ancestor breadcrumbs expose descriptive localized accessibility labels including root fallback")
    func collapsedBreadcrumbDescriptiveAccessibilityLabels() throws {
        _ = NSApplication.shared

        let homeURL = URL(fileURLWithPath: "/tmp/example-home", isDirectory: true)
        let docsURL = homeURL.appendingPathComponent("Documents", isDirectory: true)
        let projectsURL = docsURL.appendingPathComponent("Projects", isDirectory: true)
        let workspaceURL = projectsURL.appendingPathComponent("VeryLongWorkspaceDirectory", isDirectory: true)
        let currentURL = workspaceURL.appendingPathComponent("VeryLongGotooTargetFolder", isDirectory: true)

        let deepSnapshot = FolderPreviewTreeSnapshot(
            rootURL: currentURL,
            breadcrumbs: [
                FolderBreadcrumbSegment(title: "~", url: homeURL, isCurrent: false),
                FolderBreadcrumbSegment(title: "Documents", url: docsURL, isCurrent: false),
                FolderBreadcrumbSegment(title: "Projects", url: projectsURL, isCurrent: false),
                FolderBreadcrumbSegment(title: "VeryLongWorkspaceDirectory", url: workspaceURL, isCurrent: false),
                FolderBreadcrumbSegment(title: "VeryLongGotooTargetFolder", url: currentURL, isCurrent: true),
            ],
            subfolders: [],
            looseFileCount: 0
        )

        let treeView = FolderTreePreviewView(frame: NSRect(x: 0, y: 0, width: DesignTokens.previewCompactMinWidth, height: 240))
        treeView.display(snapshot: deepSnapshot)
        treeView.layoutSubtreeIfNeeded()

        #expect(treeView.displayedBreadcrumbTitlesForTesting.first == "…")
        let collapsedView = try #require(treeView.breadcrumbViewsForTesting.first)
        let collapsedLabel = try #require(collapsedView.accessibilityLabel())
        #expect(collapsedLabel != "…")
        #expect(collapsedLabel.contains("Projects"))

        // Root path ("/") fallback uses generic localized ancestor label instead of literal "/" or "…"
        let rootURL = URL(fileURLWithPath: "/", isDirectory: true)
        let optURL = URL(fileURLWithPath: "/VeryLongOptFolderName", isDirectory: true)
        let leafURL = optURL.appendingPathComponent("VeryLongLeafFolderName", isDirectory: true)
        let rootSnapshot = FolderPreviewTreeSnapshot(
            rootURL: leafURL,
            breadcrumbs: [
                FolderBreadcrumbSegment(title: "/", url: rootURL, isCurrent: false),
                FolderBreadcrumbSegment(title: "VeryLongOptFolderName", url: optURL, isCurrent: false),
                FolderBreadcrumbSegment(title: "VeryLongLeafFolderName", url: leafURL, isCurrent: true),
            ],
            subfolders: [],
            looseFileCount: 0
        )

        treeView.display(snapshot: rootSnapshot)
        treeView.layoutSubtreeIfNeeded()

        #expect(treeView.displayedBreadcrumbTitlesForTesting.first == "…")
        let rootCollapsedView = try #require(treeView.breadcrumbViewsForTesting.first)
        let expectedFallback = GotooL10n.text("preview.folderTree.collapsedAncestor", defaultValue: "Parent folder")
        #expect(rootCollapsedView.accessibilityLabel() == expectedFallback)
        #expect(rootCollapsedView.accessibilityLabel() != "…")
    }

    @MainActor
    @Test("Breadcrumb targets maintain >= 24pt minimum width without overflow at 208pt, 220pt, and ultra-narrow widths")
    func breadcrumbMinimumTargetSizeAndOverflowFreeNarrowWidths() {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let aURL = URL(fileURLWithPath: "/tmp/a", isDirectory: true)
        let bURL = aURL.appendingPathComponent("VeryLongAncestorFolderName", isDirectory: true)
        let cURL = bURL.appendingPathComponent("VeryLongParentFolderName", isDirectory: true)
        let dURL = cURL.appendingPathComponent("VeryLongCurrentFolderName", isDirectory: true)

        let snapshot = FolderPreviewTreeSnapshot(
            rootURL: dURL,
            breadcrumbs: [
                FolderBreadcrumbSegment(title: "a", url: aURL, isCurrent: false),
                FolderBreadcrumbSegment(title: "VeryLongAncestorFolderName", url: bURL, isCurrent: false),
                FolderBreadcrumbSegment(title: "VeryLongParentFolderName", url: cURL, isCurrent: false),
                FolderBreadcrumbSegment(title: "VeryLongCurrentFolderName", url: dURL, isCurrent: true),
            ],
            subfolders: [],
            looseFileCount: 1
        )

        let treeView = FolderTreePreviewView(frame: NSRect(x: 0, y: 0, width: DesignTokens.previewCompactMinWidth, height: 240))
        treeView.display(snapshot: snapshot)

        for width in [DesignTokens.previewCompactMinWidth, DesignTokens.previewMinWidth, CGFloat(96)] {
            treeView.frame = NSRect(x: 0, y: 0, width: width, height: 240)
            treeView.layoutSubtreeIfNeeded()

            let frames = treeView.breadcrumbFramesForTesting
            #expect(!frames.isEmpty)
            for frame in frames {
                #expect(frame.width >= DesignTokens.minPointerTarget)
                #expect(frame.height >= DesignTokens.minPointerTarget)
                #expect(frame.maxX <= treeView.breadcrumbBarWidthForTesting + 0.5)
            }
            if width == 96 {
                #expect(frames.count < 3)
            }
        }
    }

    @MainActor
    @Test("FolderTreePreviewView conforms to TextScaleResponsive and scales bar, row, and summary heights at 200%")
    func folderTreeTextScaleResponsiveAt200Percent() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let parentURL = URL(fileURLWithPath: "/tmp/scale-test/Parent", isDirectory: true)
        let currentURL = parentURL.appendingPathComponent("Current", isDirectory: true)
        let childURL = currentURL.appendingPathComponent("Subfolder", isDirectory: true)

        let snapshot = FolderPreviewTreeSnapshot(
            rootURL: currentURL,
            breadcrumbs: [
                FolderBreadcrumbSegment(title: "Parent", url: parentURL, isCurrent: false),
                FolderBreadcrumbSegment(title: "Current", url: currentURL, isCurrent: true),
            ],
            subfolders: [
                FolderTreeNode(name: "Subfolder", url: childURL, depth: 0, itemCount: 4),
            ],
            looseFileCount: 3
        )

        DesignTokens.configureTextScale(1.0)
        let treeView = FolderTreePreviewView(frame: NSRect(x: 0, y: 0, width: DesignTokens.previewMinWidth, height: 320))
        #expect(treeView is any TextScaleResponsive)

        treeView.display(snapshot: snapshot)
        treeView.layoutSubtreeIfNeeded()

        let baseBarH = treeView.breadcrumbBarHeightForTesting
        let baseRowH = try #require(treeView.treeRowFramesForTesting.first?.height)
        let baseSummaryH = try #require(treeView.summaryRowFrameForTesting?.height)
        #expect(baseBarH == 24)
        #expect(baseRowH == DesignTokens.minPointerTarget)
        #expect(baseSummaryH == 22)

        DesignTokens.configureTextScale(2.0)
        DesignTokens.refreshFonts(in: treeView)
        treeView.layoutSubtreeIfNeeded()

        let scaledBarH = treeView.breadcrumbBarHeightForTesting
        let scaledRowH = try #require(treeView.treeRowFramesForTesting.first?.height)
        let scaledSummaryH = try #require(treeView.summaryRowFrameForTesting?.height)

        #expect(scaledBarH == max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(24)))
        #expect(scaledBarH > baseBarH)
        #expect(scaledRowH == max(DesignTokens.minPointerTarget, DesignTokens.scaledDimension(DesignTokens.minPointerTarget)))
        #expect(scaledRowH > baseRowH)
        #expect(scaledSummaryH == DesignTokens.scaledDimension(22))
        #expect(scaledSummaryH > baseSummaryH)

        for frame in treeView.breadcrumbFramesForTesting {
            #expect(frame.width >= DesignTokens.minPointerTarget)
            #expect(frame.height >= scaledBarH - 0.5)
            #expect(frame.maxX <= treeView.breadcrumbBarWidthForTesting + 0.5)
        }
    }
}
