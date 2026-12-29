import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("In-Window Peek Overlay & Cmd+Y System Quick Look", .serialized)
@MainActor
struct InWindowPeekOverlayTests {

    // MARK: - 1. Shortcut Routing (Space vs Cmd+Y)

    @Test("ShortcutRegistry binds Space to Peek and Cmd+Y to System Quick Look")
    func shortcutBindingsSpaceAndCmdY() {
        #expect(ShortcutRegistry.allDescriptors.count == ShortcutActionID.allCases.count)

        let peekBinding = ShortcutRegistry.defaultBinding(for: .quickLook)
        #expect(peekBinding.keyEquivalent == " ")
        #expect(peekBinding.modifierFlags.isEmpty)

        let systemQLBinding = ShortcutRegistry.defaultBinding(for: .systemQuickLook)
        #expect(systemQLBinding.keyEquivalent == "y")
        #expect(systemQLBinding.modifierFlags == [.command])
    }

    @Test("Space opens in-window Peek overlay and Cmd+Y routes to native QLPreviewPanel")
    func spaceOpensPeekAndCmdYRoutesToSystemQuickLook() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-routing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let txtURL = dir.appendingPathComponent("notes.txt")
        try "Hello in-window Peek".write(to: txtURL, atomically: true, encoding: .utf8)

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.onQuickLookPanelEventForTesting = nil
            controller.inWindowPeekOverlayControllerForTesting.dismiss()
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        controller.bootstrap()
        let paneID = try #require(state.activePane?.id)
        let entry = FileEntry(url: txtURL, isDirectory: false, fileSize: 20)
        state.updatePane(id: paneID) { pane in
            pane.currentURL = dir
            pane.entries = [entry]
            pane.selection = [entry.url]
            pane.resolvedSelectedEntries = [entry]
        }

        var systemQLEvents: [MainWindowController.QuickLookPanelActionForTesting] = []
        controller.onQuickLookPanelEventForTesting = { systemQLEvents.append($0) }

        // Space -> opens in-window Peek overlay, does NOT fire QLPreviewPanel
        controller.toggleQuickLookPanel()
        #expect(controller.isInWindowPeekVisible == true)
        #expect(systemQLEvents.isEmpty)
        let overlay = try #require(controller.inWindowPeekOverlayViewForTesting)
        #expect(overlay.inlineQuickLookSurfaceForTesting.hasInstantiatedQuickLookViewForTesting == false)

        // Cmd+Y -> dismisses Peek overlay and opens native QLPreviewPanel
        controller.toggleSystemQuickLookPanel()
        #expect(controller.isInWindowPeekVisible == false)
        #expect(systemQLEvents == [.open(itemCount: 1)])
    }

    // MARK: - 2. N of M Stepping & Browser Selection Sync

    @Test("Stepping navigates across active folder for single selection and across multi-selection")
    func steppingAndCounterSync() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-step-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let urls = try (1...3).map { idx -> URL in
            let u = dir.appendingPathComponent("item-\(idx).txt")
            try "content \(idx)".write(to: u, atomically: true, encoding: .utf8)
            return u
        }
        let entries = urls.map { FileEntry(url: $0, isDirectory: false, fileSize: 10) }

        // Policy check: single selection steps across folder
        let singlePlan = InWindowPeekPolicy.steppingList(selection: [entries[1]], folderEntries: entries)
        #expect(singlePlan.entries.count == 3)
        #expect(singlePlan.initialIndex == 1)

        // Policy check: multi-selection steps across selection only
        let multiPlan = InWindowPeekPolicy.steppingList(selection: [entries[0], entries[2]], folderEntries: entries)
        #expect(multiPlan.entries.count == 2)
        #expect(multiPlan.initialIndex == 0)

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.inWindowPeekOverlayControllerForTesting.dismiss()
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        controller.bootstrap()
        let paneID = try #require(state.activePane?.id)
        state.updatePane(id: paneID) { pane in
            pane.currentURL = dir
            pane.entries = entries
            pane.selection = [entries[0].url]
            pane.resolvedSelectedEntries = [entries[0]]
        }

        controller.toggleQuickLookPanel()
        let peekCtrl = controller.inWindowPeekOverlayControllerForTesting
        let overlay = try #require(controller.inWindowPeekOverlayViewForTesting)
        #expect(overlay.counterTextForTesting == InWindowPeekPolicy.formatCounter(index: 0, total: 3))
        #expect(peekCtrl.stepPrevious() == false)

        #expect(peekCtrl.stepNext() == true)
        #expect(overlay.currentIndex == 1)
        #expect(overlay.counterTextForTesting == InWindowPeekPolicy.formatCounter(index: 1, total: 3))
        #expect(state.activePane?.selection == [entries[1].url])

        #expect(peekCtrl.stepNext() == true)
        #expect(overlay.currentIndex == 2)
        #expect(state.activePane?.selection == [entries[2].url])
        #expect(peekCtrl.stepNext() == false)

        #expect(peekCtrl.stepPrevious() == true)
        #expect(overlay.currentIndex == 1)
        #expect(state.activePane?.selection == [entries[1].url])
    }

    // MARK: - 3. Non-Downloading Placeholders

    @Test("Active downloads, cloud-only, remote, and archive items show non-downloading placeholders")
    func nonDownloadingPlaceholderDetection() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-placeholder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        for ext in ["crdownload", "download", "part"] {
            let url = dir.appendingPathComponent("file.\(ext)")
            try "partial".write(to: url, atomically: true, encoding: .utf8)
            let entry = FileEntry(url: url, isDirectory: false, fileSize: 7)
            let kind = InWindowPeekPolicy.resolveContentKind(for: entry, ubiquitousStateProvider: { _ in nil })
            #expect(kind == .activeDownload)
        }

        let icloudDownloadingURL = dir.appendingPathComponent("movie.mov")
        let icloudDownloading = FileEntry(url: icloudDownloadingURL, isDirectory: false, cloudSyncState: .downloading(0.4))
        #expect(InWindowPeekPolicy.resolveContentKind(for: icloudDownloading, ubiquitousStateProvider: { _ in nil }) == .activeDownload)

        let icloudStubURL = dir.appendingPathComponent("deck.key")
        let icloudStub = FileEntry(url: icloudStubURL, isDirectory: false, cloudSyncState: .cloudOnly)
        #expect(InWindowPeekPolicy.resolveContentKind(for: icloudStub, ubiquitousStateProvider: { _ in nil }) == .cloudOnly)

        // Probed via ubiquitousStateProvider even when entry.cloudSyncState is nil
        let probedStub = FileEntry(url: icloudStubURL, isDirectory: false, cloudSyncState: nil)
        #expect(InWindowPeekPolicy.resolveContentKind(for: probedStub, ubiquitousStateProvider: { _ in .cloudOnly }) == .cloudOnly)
        #expect(InWindowPeekPolicy.resolveContentKind(for: probedStub, ubiquitousStateProvider: { _ in .downloading(nil) }) == .activeDownload)

        // Unmaterialized remote item
        let remoteURL = try #require(URL(string: "sftp://example.com/data/report.pdf"))
        let remoteEntry = FileEntry(url: remoteURL, name: "report.pdf", isDirectory: false, fileSize: 2048, isRemote: true)
        #expect(InWindowPeekPolicy.resolveContentKind(for: remoteEntry, ubiquitousStateProvider: { _ in nil }) == .unmaterializedRemote)

        // Unmaterialized archive entry
        let archiveURL = dir.appendingPathComponent("bundle.zip")
        let memberURL = ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: "docs/readme.txt")
        let archiveEntry = FileEntry(url: memberURL, name: "readme.txt", isDirectory: false, fileSize: 128)
        #expect(InWindowPeekPolicy.resolveContentKind(for: archiveEntry, ubiquitousStateProvider: { _ in nil }) == .unmaterializedArchive)

        // Verify overlay renders non-downloading placeholders and never instantiates live Quick Look
        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 900, height: 620))
        overlay.disableLiveQuickLookView = true
        overlay.ubiquitousStateProviderForTesting = { _ in nil }

        overlay.display(entry: icloudDownloading, index: 0, total: 2)
        #expect(overlay.currentContentKind == .activeDownload)
        #expect(overlay.placeholderTitleForTesting == GotooL10n.text("peek.placeholder.downloading.title", defaultValue: "Still downloading"))
        #expect(overlay.inlineQuickLookSurfaceForTesting.hasInstantiatedQuickLookViewForTesting == false)

        overlay.display(entry: icloudStub, index: 1, total: 2)
        #expect(overlay.currentContentKind == .cloudOnly)
        #expect(
            overlay.placeholderTitleForTesting
                == GotooL10n.text("peek.placeholder.cloudOnly.title", defaultValue: "In iCloud only. Open it to download it.")
        )
        #expect(overlay.inlineQuickLookSurfaceForTesting.hasInstantiatedQuickLookViewForTesting == false)
    }

    // MARK: - 4. Narrow Icon-Only Collapse, Tooltips, Info Drawer, Folder Summary

    @Test("Top action bar collapses to icon-only on narrow windows while preserving shortcut tooltips")
    func narrowCollapseAndInfoDrawer() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-layout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("sample.txt")
        try "hello".write(to: fileURL, atomically: true, encoding: .utf8)
        let entry = FileEntry(
            url: fileURL,
            isDirectory: false,
            fileSize: 5,
            modificationDate: Date(),
            creationDate: Date(),
            tagNames: ["Work"],
            posixPermissions: 0o644
        )

        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 1080, height: 700))
        overlay.disableLiveQuickLookView = true
        overlay.display(entry: entry, index: 0, total: 1)
        overlay.layoutSubtreeIfNeeded()

        #expect(overlay.isActionBarCompactIconOnly == false)
        for btn in overlay.topBarActionButtonsForTesting {
            #expect(btn.compactIconOnly == false)
            #expect((btn.toolTip ?? "").isEmpty == false)
        }

        // Verify shortcut-aware tooltips on Open and Info buttons
        let openShortcut = AppState.shared.binding(for: .openSelected).displayString
        let infoShortcut = AppState.shared.binding(for: .showInfo).displayString
        let openTip = overlay.topBarActionButtonsForTesting[0].toolTip ?? ""
        let infoTip = overlay.topBarActionButtonsForTesting[5].toolTip ?? ""
        if !openShortcut.isEmpty {
            #expect(openTip.contains(openShortcut))
        }
        if !infoShortcut.isEmpty {
            #expect(infoTip.contains(infoShortcut))
        }

        // Narrow window triggers icon-only collapse while retaining tooltips
        overlay.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.isActionBarCompactIconOnly == true)
        for btn in overlay.topBarActionButtonsForTesting {
            #expect(btn.compactIconOnly == true)
            #expect((btn.toolTip ?? "").isEmpty == false)
        }

        // Toggle Info drawer and verify metadata values
        #expect(overlay.isInfoDrawerVisible == false)
        overlay.toggleInfoDrawer()
        #expect(overlay.isInfoDrawerVisible == true)
        let info = overlay.infoValuesForTesting
        #expect(info["tags"] == "Work")
        #expect(info["permissions"] == "rw-r--r-- (644)")
        #expect(info["availability"] == GotooL10n.text("peek.availability.local", defaultValue: "On this Mac"))
    }

    @Test("Folder summary card displays folder metadata and asynchronous item count")
    func folderSummaryCardAsyncCount() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-folder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try "a".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "b".write(to: dir.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)

        let folderEntry = FileEntry(url: dir, isDirectory: true)
        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 960, height: 640))
        overlay.disableLiveQuickLookView = true
        overlay.display(entry: folderEntry, index: 0, total: 1)
        overlay.layoutSubtreeIfNeeded()

        #expect(overlay.currentContentKind == .folder)
        let expected = String(
            format: GotooL10n.text("peek.folder.itemCount.plural", defaultValue: "%lld items"),
            Int64(2)
        )
        for _ in 0..<40 where overlay.folderItemCountTextForTesting != expected {
            try await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }
        #expect(overlay.folderItemCountTextForTesting == expected)
    }

    // MARK: - 5. Retina @2x Optical Centering Regression

    @Test("InWindowPeekOverlayView action buttons maintain Retina 2x icon-text optical alignment within 0.5px")
    func retina2xOpticalCentering() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-2x-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("doc.txt")
        try "align".write(to: fileURL, atomically: true, encoding: .utf8)
        let entry = FileEntry(url: fileURL, isDirectory: false, fileSize: 5)

        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 1120, height: 700))
        overlay.disableLiveQuickLookView = true
        overlay.display(entry: entry, index: 0, total: 3)
        overlay.layoutSubtreeIfNeeded()

        for btn in overlay.topBarActionButtonsForTesting {
            let w = Int(ceil(btn.bounds.width))
            let h = Int(ceil(btn.bounds.height))
            guard w > 4, h > 4 else { continue }
            let pw = w * 2
            let ph = h * 2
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
            rep.size = NSSize(width: w, height: h)
            NSGraphicsContext.saveGraphicsState()
            let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
            NSGraphicsContext.current = ctx
            btn.displayIgnoringOpacity(btn.bounds, in: ctx)
            NSGraphicsContext.restoreGraphicsState()

            guard let bg = rep.colorAt(x: 2, y: 2)?.usingColorSpace(.deviceRGB) else { continue }
            var colYs: [[Int]] = Array(repeating: [], count: pw)
            for x in 0..<pw {
                for y in 0..<ph {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    let diff = abs(c.redComponent - bg.redComponent) + abs(c.greenComponent - bg.greenComponent) + abs(c.blueComponent - bg.blueComponent)
                    if diff > 0.12 {
                        colYs[x].append(y)
                    }
                }
            }

            var clusters: [(minX: Int, maxX: Int, minY: Int, maxY: Int)] = []
            var inCluster = false
            var startIdx = 0
            var gap = 0
            for idx in 0..<pw {
                if !colYs[idx].isEmpty {
                    if !inCluster {
                        inCluster = true
                        startIdx = idx
                    }
                    gap = 0
                } else if inCluster {
                    gap += 1
                    if gap >= 4 {
                        let endIdx = idx - gap
                        let allY = colYs[startIdx...endIdx].flatMap { $0 }
                        if let loY = allY.min(), let hiY = allY.max() {
                            clusters.append((startIdx, endIdx, loY, hiY))
                        }
                        inCluster = false
                    }
                }
            }
            if inCluster {
                let allY = colYs[startIdx..<(pw)].flatMap { $0 }
                if let loY = allY.min(), let hiY = allY.max() {
                    clusters.append((startIdx, pw - 1, loY, hiY))
                }
            }

            if clusters.count >= 2, let icon = clusters.first {
                let textCluster = clusters.dropFirst().reduce(clusters[1]) { acc, cur in
                    (min(acc.minX, cur.minX), max(acc.maxX, cur.maxX), min(acc.minY, cur.minY), max(acc.maxY, cur.maxY))
                }
                let iconMidY = Double(icon.minY + icon.maxY) / 2.0
                let textMidY = Double(textCluster.minY + textCluster.maxY) / 2.0
                #expect(abs(iconMidY - textMidY) <= 0.5)
            }
        }
    }

    @Test("Space in-window Peek displays 25MB limit message for oversized remote SFTP files and caches downloaded previews")
    func spacePeekRemoteSFTPOversizedAndDownloadParity() async throws {
        _ = NSApplication.shared
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let serverID = UUID()
        let serverCfg = ServerConnectionConfig(
            id: serverID,
            name: "Peek SFTP Test",
            kind: .sftp,
            host: "127.0.0.1",
            port: 22,
            username: "tester",
            basePath: "/files"
        )
        let oversizedURL = try #require(URL(string: "sftp://127.0.0.1/files/huge.iso"))
        let oversizedEntry = FileEntry(
            url: oversizedURL,
            name: "huge.iso",
            isDirectory: false,
            fileSize: RemotePreviewCache.defaultMaxAutoDownloadBytes + 1,
            isRemote: true
        )
        let smallURL = try #require(URL(string: "sftp://127.0.0.1/files/readme.txt"))
        let smallEntry = FileEntry(
            url: smallURL,
            name: "readme.txt",
            isDirectory: false,
            fileSize: 12,
            isRemote: true
        )

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        controller.registerTransientServerForTesting(serverCfg)
        controller.remoteQuickLookServerTransferOverrideForTesting = { _, _, _, destURL, _ in
            do {
                try FileManager.default.createDirectory(
                    at: destURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try "hello remote".write(to: destURL, atomically: true, encoding: .utf8)
                return .success(())
            } catch {
                return .failure(FileOpError(message: error.localizedDescription))
            }
        }
        defer {
            controller.remoteQuickLookServerTransferOverrideForTesting = nil
            controller.inWindowPeekOverlayControllerForTesting.dismiss()
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        controller.bootstrap()
        let paneID = try #require(state.activePane?.id)
        defer { RemotePreviewCache.shared.evictSession(paneID) }
        state.updatePane(id: paneID) { pane in
            pane.activeServerID = serverID
            pane.remotePath = "/files"
            pane.entries = [oversizedEntry, smallEntry]
            pane.selection = [oversizedEntry.url]
            pane.resolvedSelectedEntries = [oversizedEntry]
        }

        // 1. Oversized (> 25 MB) shows 25 MB limit message inside Peek & status bar without starting download
        controller.toggleQuickLookPanel()
        let overlay = try #require(controller.inWindowPeekOverlayViewForTesting)
        #expect(overlay.placeholderTitleForTesting.contains("25"))
        #expect(state.statusMessage.contains("25"))
        #expect(controller.remoteQuickLookTaskForTesting == nil)

        // 2. Stepping to small SFTP file initiates download and refreshes overlay into live preview state
        controller.inWindowPeekOverlayControllerForTesting.stepNext()
        if let task = controller.remoteQuickLookTaskForTesting {
            await task.value
        }
        try await Task.sleep(for: .milliseconds(50))
        let key = MainWindowController.makeRemotePreviewCacheKey(for: smallEntry, serverID: serverID)
        let cachedURL = try #require(RemotePreviewCache.shared.cachedFileURL(key: key))
        #expect(overlay.currentContentKind == .quickLook(cachedURL))
    }

    // MARK: - 6. Offloaded Probes & Markdown Rendering Regressions

    private final class LockedProbeCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = 0

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }

        func increment() {
            lock.lock()
            storage += 1
            lock.unlock()
        }
    }

    @Test("Hidden Info drawer skips POSIX permission probes until opened")
    func hiddenInfoDrawerSkipsPOSIXProbesUntilOpened() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-posix-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("script.sh")
        try "#!/bin/sh\necho ok\n".write(to: fileURL, atomically: true, encoding: .utf8)
        let entry = FileEntry(url: fileURL, isDirectory: false, fileSize: 18, posixPermissions: nil)

        let posixCounter = LockedProbeCounter()
        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 960, height: 640))
        overlay.disableLiveQuickLookView = true
        overlay.ubiquitousStateProviderForTesting = { _ in nil }
        overlay.posixPermissionsProviderForTesting = { _ in
            posixCounter.increment()
            return 0o755
        }

        #expect(overlay.isInfoDrawerVisible == false)
        overlay.display(entry: entry, index: 0, total: 1)
        try await Task.sleep(for: .milliseconds(50))
        #expect(posixCounter.count == 0)
        #expect(overlay.infoValuesForTesting["permissions"] == "—")

        overlay.setInfoDrawerVisible(true)
        let expected = "rwxr-xr-x (755)"
        for _ in 0..<40 where overlay.infoValuesForTesting["permissions"] != expected {
            try await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }
        #expect(posixCounter.count == 1)
        #expect(overlay.infoValuesForTesting["permissions"] == expected)
    }

    @Test("Rapid stepping cancels stale Markdown loads and honors mid-load source toggles")
    func rapidSteppingCancelsStaleMarkdownLoadsAndHonorsSourceToggleMidLoad() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-md-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let firstURL = dir.appendingPathComponent("first.md")
        let secondURL = dir.appendingPathComponent("second.md")
        try "# First Stale Title".write(to: firstURL, atomically: true, encoding: .utf8)
        try "# Second Final Title\n\n**Bold body**".write(to: secondURL, atomically: true, encoding: .utf8)

        let firstEntry = FileEntry(url: firstURL, isDirectory: false, fileSize: 19)
        let secondEntry = FileEntry(url: secondURL, isDirectory: false, fileSize: 36)

        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 960, height: 640))
        overlay.disableLiveQuickLookView = true
        overlay.ubiquitousStateProviderForTesting = { _ in nil }
        overlay.markdownDocumentLoaderForTesting = { url in
            if url == firstURL {
                Thread.sleep(forTimeInterval: 0.12)
                return MarkdownLoadedDocument(
                    url: url,
                    text: "# First Stale Title",
                    fileSizeBytes: 19,
                    modificationDate: nil,
                    isTruncatedLargeFile: false,
                    isReadOnly: false,
                    lineCount: 1
                )
            }
            Thread.sleep(forTimeInterval: 0.04)
            return MarkdownLoadedDocument(
                url: url,
                text: "# Second Final Title\n\n**Bold body**",
                fileSizeBytes: 36,
                modificationDate: nil,
                isTruncatedLargeFile: false,
                isReadOnly: false,
                lineCount: 3
            )
        }

        overlay.display(entry: firstEntry, index: 0, total: 2)
        overlay.display(entry: secondEntry, index: 1, total: 2)

        for _ in 0..<40 where !overlay.markdownDisplayedStringForTesting.contains("Second Final Title") {
            try await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(overlay.markdownDisplayedStringForTesting.contains("Second Final Title"))
        #expect(!overlay.markdownDisplayedStringForTesting.contains("First Stale Title"))

        // Toggle source mode and re-apply theme while load is still in flight
        overlay.display(entry: secondEntry, index: 1, total: 2)
        overlay.setShowingMarkdownSource(true)
        overlay.applyTheme()

        for _ in 0..<40 where !overlay.markdownDisplayedStringForTesting.contains("**Bold body**") {
            try await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }
        #expect(overlay.markdownDisplayedStringForTesting.contains("**Bold body**"))
    }

    @Test("Background cloud probes transition to placeholders and defer cloud-managed paths")
    func backgroundCloudProbeTransitionsAndDefersCloudManagedPaths() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-cloud-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("remote-stub.pdf")
        let fileB = dir.appendingPathComponent("local-doc.txt")
        try "stub".write(to: fileA, atomically: true, encoding: .utf8)
        try "local".write(to: fileB, atomically: true, encoding: .utf8)

        let entryA = FileEntry(url: fileA, isDirectory: false, fileSize: 4, cloudSyncState: nil)
        let entryB = FileEntry(url: fileB, isDirectory: false, fileSize: 5, cloudSyncState: nil)

        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 960, height: 640))
        overlay.disableLiveQuickLookView = true
        overlay.ubiquitousStateProviderForTesting = { url in
            if url == fileA {
                Thread.sleep(forTimeInterval: 0.03)
                return .cloudOnly
            }
            return nil
        }

        // 1. Async cloud probe transitions local entry to .cloudOnly placeholder
        overlay.display(entry: entryA, index: 0, total: 2)
        #expect(overlay.currentContentKind == .quickLook(fileA))
        for _ in 0..<40 where overlay.currentContentKind != .cloudOnly {
            try await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }
        #expect(overlay.currentContentKind == .cloudOnly)
        #expect(
            overlay.placeholderTitleForTesting
                == GotooL10n.text("peek.placeholder.cloudOnly.title", defaultValue: "In iCloud only. Open it to download it.")
        )

        // 2. Rapid step away from A to B drops stale cloud probe result for A
        overlay.ubiquitousStateProviderForTesting = { url in
            if url == fileA {
                Thread.sleep(forTimeInterval: 0.10)
                return .cloudOnly
            }
            return nil
        }
        overlay.display(entry: entryA, index: 0, total: 2)
        overlay.display(entry: entryB, index: 1, total: 2)
        try await Task.sleep(for: .milliseconds(150))
        #expect(overlay.currentContentKind == .quickLook(fileB))

        // 3. Cloud-managed path with cloudSyncState == nil defers Markdown disk load until probe resolves
        let cloudSubdir = dir.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        try FileManager.default.createDirectory(at: cloudSubdir, withIntermediateDirectories: true)
        let cloudMD = cloudSubdir.appendingPathComponent("notes.md")
        try "# Cloud Notes".write(to: cloudMD, atomically: true, encoding: .utf8)
        #expect(InWindowPeekPolicy.isCloudManagedPath(cloudMD) == true)

        let cloudEntry = FileEntry(url: cloudMD, isDirectory: false, fileSize: 13, cloudSyncState: nil)
        let mdLoadCounter = LockedProbeCounter()
        overlay.markdownDocumentLoaderForTesting = { url in
            mdLoadCounter.increment()
            return try MarkdownDocumentService.loadDocument(from: url)
        }
        overlay.ubiquitousStateProviderForTesting = { _ in
            Thread.sleep(forTimeInterval: 0.03)
            return .cloudOnly
        }

        overlay.display(entry: cloudEntry, index: 0, total: 1)
        for _ in 0..<40 where overlay.currentContentKind != .cloudOnly {
            try await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }
        #expect(overlay.currentContentKind == .cloudOnly)
        #expect(mdLoadCounter.count == 0)
    }

    @Test("MainActor display remains non-blocking for multi-megabyte Markdown and slow probes")
    func mainActorDisplayDurationNonBlockingForLargeMarkdownAndSlowProbes() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-perf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let largeMD = dir.appendingPathComponent("large.md")
        let section = "## Section Heading\n\n- Item with **bold** and `inline code` and [link](https://example.com)\n\n"
        let repeated = String(repeating: section, count: 24_000)
        try repeated.write(to: largeMD, atomically: true, encoding: .utf8)
        let attrs = try FileManager.default.attributesOfItem(atPath: largeMD.path)
        let byteSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        #expect(byteSize > 2_000_000)

        let entry = FileEntry(url: largeMD, isDirectory: false, fileSize: byteSize, posixPermissions: nil)
        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 960, height: 640))
        overlay.disableLiveQuickLookView = true
        overlay.setInfoDrawerVisible(true)
        overlay.ubiquitousStateProviderForTesting = { _ in
            Thread.sleep(forTimeInterval: 0.15)
            return nil
        }
        overlay.posixPermissionsProviderForTesting = { _ in
            Thread.sleep(forTimeInterval: 0.15)
            return 0o644
        }

        let clock = ContinuousClock()
        let displayDuration = clock.measure {
            overlay.display(entry: entry, index: 0, total: 1)
        }

        // Synchronous probes alone would add >= 300ms plus multi-MB Markdown read/render on @MainActor.
        #expect(displayDuration < .milliseconds(100))

        // Verify background POSIX permissions and Markdown rendering still complete cleanly.
        for _ in 0..<80 where overlay.infoValuesForTesting["permissions"] != "rw-r--r-- (644)" || overlay.markdownDisplayedStringForTesting.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            await Task.yield()
        }
        #expect(overlay.infoValuesForTesting["permissions"] == "rw-r--r-- (644)")
        #expect(overlay.markdownDisplayedStringForTesting.contains("Section Heading"))
        overlay.cancelAllBackgroundTasks()
    }
}
