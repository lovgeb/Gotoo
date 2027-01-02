import AppKit
import Foundation
import Testing
import os

@testable import GotooCore

@Suite("FileIconsView Tile Metrics & Hover Actions", .serialized)
struct FileIconsTileMetricsAndHoverActionsTests {
    private final class AtomicCounter: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (active: 0, peak: 0, calls: 0))

        func enter() {
            state.withLock {
                $0.active += 1
                $0.calls += 1
                if $0.active > $0.peak {
                    $0.peak = $0.active
                }
            }
        }

        func exit() {
            state.withLock {
                $0.active = max(0, $0.active - 1)
            }
        }

        var peak: Int { state.withLock { $0.peak } }
        var calls: Int { state.withLock { $0.calls } }
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. FolderDirectCountCache

    @Test("FolderDirectCountCache caches counts, isolates hidden toggle, invalidates on mtime change, and evicts LRU")
    func directCountCacheHitInvalidationAndLRU() async throws {
        let root = try makeTempDir(prefix: "gotoo-direct-count")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("A", isDirectory: true)
        let dirB = root.appendingPathComponent("B", isDirectory: true)
        let dirC = root.appendingPathComponent("C", isDirectory: true)
        for dir in [dirA, dirB, dirC] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("a1".utf8).write(to: dirA.appendingPathComponent("visible.txt"))
        try Data("a2".utf8).write(to: dirA.appendingPathComponent(".hidden"))
        try Data("b1".utf8).write(to: dirB.appendingPathComponent("b.txt"))

        let tracker = AtomicCounter()
        let cache = FolderDirectCountCache(maxConcurrentScans: 2, maxCachedEntries: 2) { url, includeHidden, isCancelled in
            tracker.enter()
            defer { tracker.exit() }
            guard !isCancelled() else { return nil }
            let options: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
            return (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: options))?.count
        }

        let visibleA = try #require(await cache.directCount(for: dirA, includeHidden: false))
        #expect(visibleA.directItemCount == 1)
        #expect(tracker.calls == 1)

        // Warm hit does not re-scan
        let warmA = try #require(await cache.directCount(for: dirA, includeHidden: false))
        #expect(warmA.directItemCount == 1)
        #expect(tracker.calls == 1)

        // includeHidden: true uses a distinct key and sees the dotfile too
        let allA = try #require(await cache.directCount(for: dirA, includeHidden: true))
        #expect(allA.directItemCount == 2)
        #expect(tracker.calls == 2)

        // Evicts oldest entry when exceeding maxCachedEntries == 2
        _ = await cache.directCount(for: dirB, includeHidden: false)
        #expect(await cache.cachedEntryCount == 2)
        #expect(await cache.cachedCount(for: dirA, includeHidden: false) == nil)

        // Modification date change invalidates cached entry
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(60)],
            ofItemAtPath: dirB.path
        )
        #expect(await cache.cachedCount(for: dirB, includeHidden: false) == nil)

        // Batch cachedCounts returns warm hits and skips misses
        _ = await cache.directCount(for: dirC, includeHidden: false)
        let batch = await cache.cachedCounts(for: [dirB, dirC], includeHidden: false)
        #expect(batch[dirB.standardizedFileURL.path] == nil)
        #expect(batch[dirC.standardizedFileURL.path]?.directItemCount == 0)
    }

    @Test("FolderDirectCountCache bounds concurrency and skips ineligible folders")
    func directCountCacheConcurrencyAndIneligible() async throws {
        let root = try makeTempDir(prefix: "gotoo-direct-conc")
        defer { try? FileManager.default.removeItem(at: root) }

        var dirs: [URL] = []
        for idx in 0..<6 {
            let dir = root.appendingPathComponent("Dir\(idx)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            dirs.append(dir)
        }
        let symlink = root.appendingPathComponent("SymDir")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: dirs[0])

        let tracker = AtomicCounter()
        let cache = FolderDirectCountCache(maxConcurrentScans: 2, maxCachedEntries: 32) { _, _, isCancelled in
            tracker.enter()
            defer { tracker.exit() }
            Thread.sleep(forTimeInterval: 0.03)
            return isCancelled() ? nil : 3
        }

        await withTaskGroup(of: Void.self) { group in
            for dir in dirs {
                group.addTask {
                    _ = await cache.directCount(for: dir, includeHidden: false)
                }
            }
        }
        #expect(tracker.peak <= 2)
        #expect(tracker.calls == dirs.count)

        let callsBeforeIneligible = tracker.calls
        let symlinkResult = await cache.directCount(for: symlink, includeHidden: false)
        let remoteURL = try #require(URL(string: "sftp://example.invalid/work"))
        let remoteResult = await cache.directCount(for: remoteURL, includeHidden: false)
        #expect(symlinkResult == nil)
        #expect(remoteResult == nil)
        #expect(tracker.calls == callsBeforeIneligible)
    }

    // MARK: - 2. Subtitle Formatting Across Zoom Tiers

    @Test("FileIconTileSubtitleFormatter formats folders and files by zoom tier and skips ineligible folders")
    func subtitleFormattingByZoomTier() throws {
        let localFolder = FileEntry(url: URL(fileURLWithPath: "/tmp/Projects", isDirectory: true), isDirectory: true)
        let remoteFolder = FileEntry(
            url: try #require(URL(string: "sftp://host.invalid/projects")),
            isDirectory: true,
            isRemote: true
        )
        let cloudOnlyFolder = FileEntry(
            url: URL(fileURLWithPath: "/tmp/CloudDir", isDirectory: true),
            isDirectory: true,
            cloudSyncState: .cloudOnly
        )
        let packageFolder = FileEntry(
            url: URL(fileURLWithPath: "/tmp/Sample.app", isDirectory: true),
            isDirectory: true,
            isPackage: true
        )
        let pdfFile = FileEntry(
            url: URL(fileURLWithPath: "/tmp/Report.pdf"),
            isDirectory: false,
            fileSize: 2_048,
            localizedKind: "PDF Document"
        )

        // Compact scales (iconScaleLevel <= -1) show concise counts or fallback
        #expect(
            FileIconTileSubtitleFormatter.folderSubtitle(
                entry: localFolder,
                directItemCount: 0,
                byteSize: 4096,
                iconScaleLevel: -1
            ) == "Empty"
        )
        #expect(
            FileIconTileSubtitleFormatter.folderSubtitle(
                entry: localFolder,
                directItemCount: 1,
                byteSize: 4096,
                iconScaleLevel: -2
            ) == "1 item"
        )
        #expect(
            FileIconTileSubtitleFormatter.folderSubtitle(
                entry: localFolder,
                directItemCount: 5,
                byteSize: 4096,
                iconScaleLevel: -1
            ) == "5 items"
        )
        #expect(
            FileIconTileSubtitleFormatter.folderSubtitle(
                entry: localFolder,
                directItemCount: nil,
                byteSize: nil,
                iconScaleLevel: -1
            ) == "Folder"
        )

        // Medium/Large scales (iconScaleLevel >= 0) show count and size when available
        let mediumWithSize = FileIconTileSubtitleFormatter.folderSubtitle(
            entry: localFolder,
            directItemCount: 3,
            byteSize: 2_048,
            iconScaleLevel: 0
        )
        #expect(mediumWithSize.contains("3 items"))
        #expect(mediumWithSize.contains("·"))

        // Ineligible folders always return localized fallback without metrics
        for ineligible in [remoteFolder, cloudOnlyFolder, packageFolder] {
            let text = FileIconTileSubtitleFormatter.folderSubtitle(
                entry: ineligible,
                directItemCount: 99,
                byteSize: 999_999,
                iconScaleLevel: 1
            )
            #expect(text == "Folder")
        }

        // File subtitles: compact shows size only, medium/large shows kind · size
        #expect(FileIconTileSubtitleFormatter.fileSubtitle(entry: pdfFile, iconScaleLevel: -1) == pdfFile.formattedSize)
        let mediumFileSub = FileIconTileSubtitleFormatter.fileSubtitle(entry: pdfFile, iconScaleLevel: 0)
        #expect(mediumFileSub == "PDF Document · \(pdfFile.formattedSize)")
    }

    // MARK: - 3. Hover Actions, Styling, Reuse Cancellation, and Wiring

    @MainActor
    @Test("FileIconGridItem hover buttons obey scale tier, border contrast rules, tooltips, and badge non-overlap")
    func hoverButtonsVisibilityStylingAndLayout() throws {
        let folderEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/HoverFolder", isDirectory: true),
            isDirectory: true,
            cloudSyncState: .cloudOnly
        )
        let fileEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/HoverDoc.txt"),
            isDirectory: false,
            fileSize: 512,
            localizedKind: "Plain Text"
        )

        let item = FileIconGridItem()
        item.loadView()
        item.view.frame = NSRect(x: 0, y: 0, width: 102, height: 108)

        // Medium scale folder: hover reveals both info and ellipsis buttons
        item.configure(
            entry: folderEntry,
            selected: false,
            showExtension: true,
            iconExtent: 52,
            iconScaleLevel: 0,
            shouldFetchMetricsDirectly: false
        )
        item.view.layoutSubtreeIfNeeded()
        #expect(item.infoButtonForTesting.isHidden == true)
        #expect(item.moreButtonForTesting.isHidden == true)

        item.setHoveredForTesting(true)
        #expect(item.infoButtonForTesting.isHidden == false)
        #expect(item.moreButtonForTesting.isHidden == false)

        // Hit targets are 24x24pt and avoid overlapping cloudBadgeBg
        #expect(item.infoButtonForTesting.frame.width == DesignTokens.minPointerTarget)
        #expect(item.infoButtonForTesting.frame.height == DesignTokens.minPointerTarget)
        #expect(item.moreButtonForTesting.frame.width == DesignTokens.minPointerTarget)
        #expect(item.moreButtonForTesting.frame.height == DesignTokens.minPointerTarget)
        #expect(!item.infoButtonForTesting.frame.intersects(item.cloudBadgeFrameForTesting))
        #expect(!item.moreButtonForTesting.frame.intersects(item.cloudBadgeFrameForTesting))

        // Tooltips include ShortcutRegistry hint for togglePreview and VoiceOver labels
        let previewShortcut = AppState.shared.binding(for: .togglePreview).displayString
        let infoTip = item.infoButtonForTesting.toolTip ?? ""
        #expect(infoTip.contains(previewShortcut))
        #expect(!(item.moreButtonForTesting.toolTip ?? "").isEmpty)
        #expect(!(item.infoButtonForTesting.accessibilityLabel() ?? "").isEmpty)
        #expect(!(item.moreButtonForTesting.accessibilityLabel() ?? "").isEmpty)

        // Default contrast uses 0.5pt hairline border
        let expectedStroke = AppState.shared.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        #expect(item.infoButtonForTesting.currentStrokeWidthForTesting == expectedStroke)
        #expect(item.moreButtonForTesting.currentStrokeWidthForTesting == expectedStroke)

        // Compact scale hides ellipsis button while keeping folder info button available on hover
        item.configure(
            entry: folderEntry,
            selected: false,
            showExtension: true,
            iconExtent: 46,
            iconScaleLevel: -1,
            shouldFetchMetricsDirectly: false
        )
        item.setHoveredForTesting(true)
        #expect(item.infoButtonForTesting.isHidden == false)
        #expect(item.moreButtonForTesting.isHidden == true)

        // File tile hides folder info button and shows ellipsis at scale >= 0
        item.configure(
            entry: fileEntry,
            selected: false,
            showExtension: true,
            iconExtent: 52,
            iconScaleLevel: 0,
            shouldFetchMetricsDirectly: false
        )
        item.setHoveredForTesting(true)
        #expect(item.infoButtonForTesting.isHidden == true)
        #expect(item.moreButtonForTesting.isHidden == false)

        // prepareForReuse resets hover visibility
        item.prepareForReuse()
        #expect(item.infoButtonForTesting.isHidden == true)
        #expect(item.moreButtonForTesting.isHidden == true)
    }

    @MainActor
    @Test("FileIconGridItem.prepareForReuse cancels stale async metric updates with currentEntryID guard")
    func prepareForReuseCancelsStaleMetricTask() async throws {
        let root = try makeTempDir(prefix: "gotoo-reuse-guard")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("Alpha", isDirectory: true)
        let dirB = root.appendingPathComponent("Beta", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let slowCountCache = FolderDirectCountCache(maxConcurrentScans: 2, maxCachedEntries: 16) { url, _, isCancelled in
            if url.lastPathComponent == "Alpha" {
                Thread.sleep(forTimeInterval: 0.08)
                return isCancelled() ? nil : 42
            }
            return 2
        }

        let item = FileIconGridItem()
        item.loadView()
        item.folderDirectCountCacheForTesting = slowCountCache

        let entryA = FileEntry(url: dirA, isDirectory: true)
        let entryB = FileEntry(url: dirB, isDirectory: true)

        item.configure(entry: entryA, selected: false, showExtension: true, iconScaleLevel: 0, shouldFetchMetricsDirectly: true)
        item.prepareForReuse()
        item.configure(entry: entryB, selected: false, showExtension: true, iconScaleLevel: 0, shouldFetchMetricsDirectly: true)
        await item.waitForFolderMetricsTaskForTesting()
        try await Task.sleep(for: .milliseconds(100))

        #expect(item.subtitleTextForTesting == "2 items")
    }

    @MainActor
    @Test("FileIconsView loads warm DirectorySizeCache hits, computes counts, and wires info & ellipsis buttons")
    func fileIconsViewWarmHitsAndHoverCallbacks() async throws {
        let root = try makeTempDir(prefix: "gotoo-icons-metrics")
        defer { try? FileManager.default.removeItem(at: root) }

        let folderURL = root.appendingPathComponent("Work", isDirectory: true)
        let fileURL = root.appendingPathComponent("Notes.md")
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: folderURL.appendingPathComponent("one.txt"))
        try Data("world".utf8).write(to: folderURL.appendingPathComponent("two.txt"))
        try Data("readme".utf8).write(to: fileURL)

        let countCache = FolderDirectCountCache(maxConcurrentScans: 2, maxCachedEntries: 16)
        let sizeCache = DirectorySizeCache(maxConcurrentScans: 2, maxCachedEntries: 16) { _, _ in
            (bytes: 4_096, itemCount: 2)
        }
        // Pre-warm DirectorySizeCache so FileIconsView reads warm hit even without scanning
        _ = await sizeCache.size(for: folderURL)

        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        iconsView.folderDirectCountCacheForTesting = countCache
        iconsView.folderSizeCacheForTesting = sizeCache
        iconsView.currentDirectory = root

        var inspectedEntry: FileEntry?
        iconsView.onInspectEntry = { entry in
            inspectedEntry = entry
        }

        var contextMenuTargets: [FileEntry] = []
        var presentedAnchor: NSView?
        var presentedMenuItemCount = 0
        iconsView.onContextMenuRequested = { entries in
            contextMenuTargets = entries
            let menu = NSMenu()
            menu.addItem(NSMenuItem(title: "Open", action: nil, keyEquivalent: ""))
            return menu
        }
        iconsView.onContextMenuPresentedForTesting = { menu, anchor in
            presentedAnchor = anchor
            presentedMenuItemCount = menu.items.count
        }

        let folderEntry = FileEntry(url: folderURL, isDirectory: true)
        let fileEntry = FileEntry(url: fileURL, isDirectory: false, fileSize: 1_024, localizedKind: "Markdown Document")
        iconsView.setEntries([folderEntry, fileEntry])
        iconsView.layoutSubtreeIfNeeded()
        await iconsView.waitForVisibleFolderMetricsForTesting()

        let folderIP = IndexPath(item: 0, section: 0)
        let fileIP = IndexPath(item: 1, section: 0)
        if let folderItem = iconsView.collectionViewForTesting.item(at: folderIP) as? FileIconGridItem {
            #expect(folderItem.subtitleTextForTesting.contains("2 items"))
            #expect(folderItem.subtitleTextForTesting.contains("4.1 KB") || folderItem.subtitleTextForTesting.contains("4 KB"))

            // Clicking folder info button selects folder and invokes onInspectEntry
            folderItem.triggerInfoButtonForTesting()
            #expect(inspectedEntry?.id == folderEntry.id)
            #expect(iconsView.selectedEntries.map(\.id) == [folderEntry.id])
        }

        if let fileItem = iconsView.collectionViewForTesting.item(at: fileIP) as? FileIconGridItem {
            #expect(fileItem.subtitleTextForTesting == "Markdown Document · \(fileEntry.formattedSize)")

            // Clicking ellipsis on unselected file selects it and presents context menu anchored to button
            fileItem.triggerMoreButtonForTesting()
            #expect(iconsView.selectedEntries.map(\.id) == [fileEntry.id])
            #expect(contextMenuTargets.map(\.id) == [fileEntry.id])
            #expect(presentedAnchor === fileItem.moreButtonForTesting)
            #expect(presentedMenuItemCount == 1)
        }
    }
}
