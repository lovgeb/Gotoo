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

    // MARK: - 7. Accessibility, Focus Containment, Announcements & 200% Text Scaling

    @MainActor
    private final class MockPeekAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [(message: String, priority: NSAccessibilityPriorityLevel)] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append((message: message, priority: priority))
        }
    }

    @MainActor
    private final class PeekVirtualClock {
        var now = Date(timeIntervalSince1970: 1_700_000_000)
    }

    @MainActor
    private final class PeekManualScheduler: AccessibilityAnnouncementScheduling {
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

        private let clock: PeekVirtualClock
        private var entries: [Entry] = []

        init(clock: PeekVirtualClock) {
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

    @Test("Overlay exposes modal semantics, traps key-view loop focus, and restores window loop on dismiss")
    func overlayModalSemanticsFocusContainmentAndWindowLoopRestore() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-focus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let txtURL = dir.appendingPathComponent("note.txt")
        let mdURL = dir.appendingPathComponent("readme.md")
        try "hello".write(to: txtURL, atomically: true, encoding: .utf8)
        try "# Heading".write(to: mdURL, atomically: true, encoding: .utf8)
        let txtEntry = FileEntry(url: txtURL, isDirectory: false, fileSize: 5)
        let mdEntry = FileEntry(url: mdURL, isDirectory: false, fileSize: 9)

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
            pane.entries = [txtEntry, mdEntry]
            pane.selection = [txtEntry.url]
            pane.resolvedSelectedEntries = [txtEntry]
        }

        controller.toggleQuickLookPanel()
        let peekCtrl = controller.inWindowPeekOverlayControllerForTesting
        let overlay = try #require(controller.inWindowPeekOverlayViewForTesting)
        let mainWindow = try #require(controller.window)
        let peekWindow = try #require(peekCtrl.window)
        #expect(peekWindow !== mainWindow)

        // Modal accessibility semantics (WCAG 2.2 SC 4.1.2)
        #expect(overlay.isAccessibilityElement() == true)
        #expect(overlay.accessibilityRole() == .sheet)
        #expect(overlay.accessibilitySubrole() == .dialog)
        #expect(overlay.isAccessibilityModal() == true)
        #expect((overlay.accessibilityTitleUIElement() as? NSView) === overlay.titleLabelForTesting)
        #expect((overlay.accessibilityLabel() ?? "").isEmpty == false)

        // Key-view loop stays strictly contained inside the standalone Peek window (WCAG 2.2 SC 2.1.1 / SC 2.4.3)
        func assertLoopContained(in root: NSView, start: NSView) {
            var visited: [NSView] = []
            var seen = Set<ObjectIdentifier>()
            var current: NSView? = start
            while let view = current, !seen.contains(ObjectIdentifier(view)) {
                #expect(view.isDescendant(of: root) == true)
                seen.insert(ObjectIdentifier(view))
                visited.append(view)
                current = view.nextKeyView
            }
            #expect(visited.count >= 2)
            #expect(current != nil)
            if let closedTo = current {
                #expect(closedTo.isDescendant(of: root) == true)
            }
        }

        let initialNext = try #require(overlay.nextKeyView)
        assertLoopContained(in: overlay, start: initialNext)

        // MainWindowController.rebuildKeyViewLoop() must not disturb the standalone Peek window's key-view loop
        controller.rebuildKeyViewLoop()
        let guardedNext = try #require(overlay.nextKeyView)
        assertLoopContained(in: overlay, start: guardedNext)

        // Stepping to Markdown and toggling Info drawer rebuilds loop without dropping first responder
        peekWindow.makeFirstResponder(overlay)
        #expect(peekCtrl.stepNext() == true)
        #expect(overlay.markdownSourceButtonForTesting.isHidden == false)
        #expect(peekWindow.firstResponder === overlay)
        let mdLoop = overlay.rebuildKeyViewLoop()
        #expect(mdLoop.contains(where: { $0 === overlay.markdownSourceButtonForTesting }))
        assertLoopContained(in: overlay, start: overlay.markdownSourceButtonForTesting)

        overlay.toggleInfoDrawer()
        #expect(overlay.isInfoDrawerVisible == true)
        #expect(peekWindow.firstResponder === overlay)
        assertLoopContained(in: overlay, start: try #require(overlay.nextKeyView))

        // Dismiss closes standalone Peek window and restores the main window's key-view loop
        peekCtrl.dismiss()
        #expect(controller.isInWindowPeekVisible == false)
        if let restoredInitial = mainWindow.initialFirstResponder as? NSView {
            #expect(restoredInitial.isDescendant(of: overlay) == false)
        }
    }

    @Test("markdownSourceBtn exposes localized accessibility label and PeekInfoRowView associates key and value labels")
    func markdownSourceAccessibleLabelAndInfoRowAssociations() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-a11y-names-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mdURL = dir.appendingPathComponent("guide.md")
        try "# Guide\n\nBody".write(to: mdURL, atomically: true, encoding: .utf8)
        let entry = FileEntry(url: mdURL, isDirectory: false, fileSize: 13)

        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 1080, height: 680))
        overlay.disableLiveQuickLookView = true
        overlay.ubiquitousStateProviderForTesting = { _ in nil }
        overlay.display(entry: entry, index: 0, total: 1)
        overlay.layoutSubtreeIfNeeded()

        let expectedSourceLabel = GotooL10n.text("markdown.peek.tooltip.toggleSource", defaultValue: "Toggle Markdown Source")
        #expect(overlay.markdownSourceButtonForTesting.accessibilityLabel() == expectedSourceLabel)
        #expect(overlay.markdownSourceButtonForTesting.accessibilityLabel() != "</>")

        // Narrow card collapses top bar to icon-only while preserving accessible names and tooltips
        overlay.frame = NSRect(x: 0, y: 0, width: 600, height: 480)
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.isActionBarCompactIconOnly == true)
        #expect(overlay.markdownSourceButtonForTesting.compactIconOnly == true)
        #expect(overlay.markdownSourceButtonForTesting.accessibilityLabel() == expectedSourceLabel)
        for btn in overlay.topBarActionButtonsForTesting {
            #expect((btn.toolTip ?? "").isEmpty == false)
            #expect((btn.accessibilityLabel() ?? "").isEmpty == false)
        }

        // PeekInfoRowView associates keyLabel with valueLabel (WCAG 2.2 SC 1.3.1)
        let rows = overlay.infoRowLabelsForTesting
        #expect(rows.count == 8)
        for (keyLabel, valueLabel) in rows {
            #expect((valueLabel.accessibilityTitleUIElement() as? NSView) === keyLabel)
            #expect(valueLabel.accessibilityLabel() == keyLabel.stringValue)
        }
        overlay.cancelAllBackgroundTasks()
    }

    @Test("AccessibilityAnnouncementChannel.inWindowPeek announces display, toggles, remote states, and folder counts")
    func accessibilityAnnouncementsAcrossStateTransitions() async throws {
        _ = NSApplication.shared
        #expect(AccessibilityAnnouncementChannel.inWindowPeek.defaultDebounceInterval == 0.15)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-announce-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mdURL = dir.appendingPathComponent("notes.md")
        try "# Notes".write(to: mdURL, atomically: true, encoding: .utf8)
        let mdEntry = FileEntry(url: mdURL, isDirectory: false, fileSize: 7)

        let folderURL = dir.appendingPathComponent("Subfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        try "1".write(to: folderURL.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "2".write(to: folderURL.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        let folderEntry = FileEntry(url: folderURL, isDirectory: true)

        let poster = MockPeekAnnouncementPoster()
        let clock = PeekVirtualClock()
        let scheduler = PeekManualScheduler(clock: clock)
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { clock.now },
            isLowPriorityEnabled: { true }
        )

        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 960, height: 640))
        overlay.announcementService = service
        overlay.disableLiveQuickLookView = true
        overlay.ubiquitousStateProviderForTesting = { _ in nil }

        // 1. display(...) announces entry name and counter after 0.15s debounce
        overlay.display(entry: mdEntry, index: 0, total: 2)
        #expect(poster.posted.isEmpty)
        scheduler.advance(by: 0.2)
        #expect(poster.posted.count == 1)
        #expect(poster.posted.last?.message.contains("notes.md") == true)
        #expect(poster.posted.last?.priority == .medium)

        // 2. setInfoDrawerVisible announces shown/hidden
        overlay.setInfoDrawerVisible(true)
        scheduler.advance(by: 0.2)
        #expect(poster.posted.last?.message == GotooL10n.text("peek.a11y.infoDrawerShown", defaultValue: "Information drawer shown"))
        overlay.setInfoDrawerVisible(false)
        scheduler.advance(by: 0.2)
        #expect(poster.posted.last?.message == GotooL10n.text("peek.a11y.infoDrawerHidden", defaultValue: "Information drawer hidden"))

        // 3. setShowingMarkdownSource announces source/preview transitions
        overlay.setShowingMarkdownSource(true)
        scheduler.advance(by: 0.2)
        #expect(poster.posted.last?.message == GotooL10n.text("markdown.peek.a11y.showingSource", defaultValue: "Showing Markdown source"))
        overlay.setShowingMarkdownSource(false)
        scheduler.advance(by: 0.2)
        #expect(poster.posted.last?.message == GotooL10n.text("markdown.peek.a11y.showingPreview", defaultValue: "Showing Markdown preview"))

        // 4. showRemoteDownloadState announces downloading, oversized, and immediate .high priority on failure
        overlay.showRemoteDownloadState(for: mdEntry, state: .downloading)
        scheduler.advance(by: 0.2)
        #expect(poster.posted.last?.priority == .medium)
        #expect(poster.posted.last?.message.contains("notes.md") == true)

        overlay.showRemoteDownloadState(for: mdEntry, state: .oversized(limitMB: 25))
        scheduler.advance(by: 0.2)
        #expect(poster.posted.last?.priority == .medium)
        #expect(poster.posted.last?.message.contains("25") == true)

        let countBeforeFailure = poster.posted.count
        overlay.showRemoteDownloadState(for: mdEntry, state: .failed(message: "Connection reset"))
        // .high priority bypasses debounce immediately
        #expect(poster.posted.count == countBeforeFailure + 1)
        #expect(poster.posted.last?.priority == .high)
        #expect(poster.posted.last?.message.contains("Connection reset") == true)

        // 5. showFolderSummary announces async item count
        overlay.display(entry: folderEntry, index: 1, total: 2)
        let expectedCount = String(
            format: GotooL10n.text("peek.folder.itemCount.plural", defaultValue: "%lld items"),
            Int64(2)
        )
        for _ in 0..<40 where overlay.folderItemCountTextForTesting != expectedCount {
            try await Task.sleep(for: .milliseconds(25))
            await Task.yield()
        }
        scheduler.advance(by: 0.2)
        #expect(poster.posted.last?.message.contains("Subfolder") == true)
        #expect(poster.posted.last?.message.contains(expectedCount) == true)
        overlay.cancelAllBackgroundTasks()
    }

    @Test("InWindowPeekOverlayView and PeekInfoRowView conform to TextScaleResponsive and scale to 200% without clipping")
    func textScaleResponsiveLayoutAndHairlineGuardrails() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-scale-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let folderEntry = FileEntry(url: dir, isDirectory: true)
        let cloudStub = FileEntry(
            url: dir.appendingPathComponent("deck.key"),
            isDirectory: false,
            cloudSyncState: .cloudOnly
        )

        DesignTokens.configureTextScale(1.0)
        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 1080, height: 760))
        overlay.disableLiveQuickLookView = true
        overlay.ubiquitousStateProviderForTesting = { _ in nil }
        #expect(overlay is any TextScaleResponsive)
        for row in overlay.infoRowsForTesting {
            #expect(row is any TextScaleResponsive)
        }

        overlay.display(entry: folderEntry, index: 99, total: 100)
        overlay.setInfoDrawerVisible(true)
        overlay.layoutSubtreeIfNeeded()

        // 100% baseline heights and 0.5pt hairline dividers
        #expect(overlay.topBarViewForTesting.frame.height == 40)
        #expect(overlay.bottomBarViewForTesting.frame.height == 36)
        #expect(overlay.topDividerViewForTesting.frame.height == DesignTokens.strokeHairline)
        #expect(overlay.bottomDividerViewForTesting.frame.height == DesignTokens.strokeHairline)
        #expect(overlay.infoDividerViewForTesting.frame.width == DesignTokens.strokeHairline)

        // Scale up to 200%
        DesignTokens.configureTextScale(2.0)
        DesignTokens.refreshFonts(in: overlay)
        overlay.layoutSubtreeIfNeeded()

        func lineHeight(of label: NSTextField) -> CGFloat {
            let font = label.font ?? DesignTokens.fontBody(13)
            return ceil(font.ascender - font.descender)
        }

        #expect(overlay.topBarViewForTesting.frame.height >= DesignTokens.scaledDimension(40))
        #expect(overlay.bottomBarViewForTesting.frame.height >= DesignTokens.scaledDimension(36))
        #expect(overlay.titleLabelForTesting.frame.height >= lineHeight(of: overlay.titleLabelForTesting))
        #expect(overlay.counterLabelForTesting.frame.height >= lineHeight(of: overlay.counterLabelForTesting))
        #expect(overlay.folderNameLabelForTesting.frame.height >= lineHeight(of: overlay.folderNameLabelForTesting))
        #expect(overlay.folderCountLabelForTesting.frame.height >= lineHeight(of: overlay.folderCountLabelForTesting))
        #expect(overlay.folderPathLabelForTesting.frame.height >= lineHeight(of: overlay.folderPathLabelForTesting))
        #expect(overlay.infoHeaderLabelForTesting.frame.height >= lineHeight(of: overlay.infoHeaderLabelForTesting))

        // Info drawer rows scale without clipping or overlap
        for (keyLabel, valueLabel) in overlay.infoRowLabelsForTesting {
            #expect(keyLabel.frame.height >= lineHeight(of: keyLabel))
            #expect(valueLabel.frame.height >= lineHeight(of: valueLabel))
            #expect(keyLabel.frame.minY >= valueLabel.frame.maxY)
        }

        // Hairlines stay 0.5pt in default contrast mode
        #expect(overlay.topDividerViewForTesting.frame.height == DesignTokens.strokeHairline)
        #expect(overlay.bottomDividerViewForTesting.frame.height == DesignTokens.strokeHairline)
        #expect(overlay.infoDividerViewForTesting.frame.width == DesignTokens.strokeHairline)

        // Placeholder labels and action button scale without clipping
        overlay.display(entry: cloudStub, index: 99, total: 100)
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.placeholderTitleLabelForTesting.frame.height >= lineHeight(of: overlay.placeholderTitleLabelForTesting))
        #expect(overlay.placeholderSubtitleLabelForTesting.frame.height >= lineHeight(of: overlay.placeholderSubtitleLabelForTesting))
        #expect(overlay.placeholderActionButtonForTesting.frame.height >= DesignTokens.scaledDimension(28))

        // Narrow card at 200% collapses top-bar buttons and keeps bottom counter unclipped and non-overlapping
        overlay.frame = NSRect(x: 0, y: 0, width: 480, height: 560)
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.isActionBarCompactIconOnly == true)
        #expect(overlay.stepPreviousButtonForTesting.frame.minX >= 0)
        #expect(overlay.stepNextButtonForTesting.frame.maxX <= overlay.bottomBarViewForTesting.bounds.width)
        #expect(overlay.counterLabelForTesting.frame.intersects(overlay.stepPreviousButtonForTesting.frame) == false)
        #expect(overlay.counterLabelForTesting.frame.intersects(overlay.stepNextButtonForTesting.frame) == false)
        overlay.cancelAllBackgroundTasks()
    }

    // MARK: - 8. Standalone Peek Window, Sizing Modes & Sibling Filmstrip

    @Test("PeekWindowController presents a movable, resizable standalone NSPanel independent of main window bounds")
    func standalonePeekWindowLifecycleAndIndependence() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-window-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("standalone.txt")
        try "Standalone Peek".write(to: fileURL, atomically: true, encoding: .utf8)
        let entry = FileEntry(url: fileURL, isDirectory: false, fileSize: 15)

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.peekWindowControllerForTesting.dismiss()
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
            pane.entries = [entry]
            pane.selection = [entry.url]
            pane.resolvedSelectedEntries = [entry]
        }

        controller.peekWindowControllerForTesting.screenVisibleFrameProviderForTesting = {
            NSRect(x: 0, y: 0, width: 1440, height: 900)
        }
        controller.toggleQuickLookPanel()
        let peekCtrl = controller.peekWindowControllerForTesting
        let peekWindow = try #require(peekCtrl.window as? NSPanel)
        let mainWindow = try #require(controller.window)

        #expect(controller.isInWindowPeekVisible == true)
        #expect(controller.isPeekWindow(peekWindow) == true)
        #expect(peekWindow !== mainWindow)
        #expect(peekWindow.styleMask.contains(.resizable) == true)
        #expect(peekWindow.isMovableByWindowBackground == true)
        #expect(controller.inWindowPeekOverlayViewForTesting?.superview !== mainWindow.contentView)

        // Resizing the main window must not overwrite the standalone Peek window frame
        let customPeekFrame = NSRect(x: 240, y: 180, width: 720, height: 540)
        peekWindow.setFrame(customPeekFrame, display: false)
        controller.layoutWindowSubtree()
        #expect(peekWindow.frame.size == customPeekFrame.size)

        // Dismiss closes the standalone panel
        peekCtrl.dismiss()
        #expect(controller.isInWindowPeekVisible == false)
        #expect(peekWindow.isVisible == false)
    }

    @Test("Peek sizing modes clamp frames to screen bounds, persist SavedWindowFrame, and adapt per file")
    func sizingModesPersistenceClampingAndPerFileAdaptation() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-sizing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let wideURL = dir.appendingPathComponent("wide.png")
        let mdURL = dir.appendingPathComponent("doc.md")
        try "# Document".write(to: mdURL, atomically: true, encoding: .utf8)
        try Data().write(to: wideURL)

        let wideEntry = FileEntry(url: wideURL, isDirectory: false, fileSize: 100)
        let mdEntry = FileEntry(url: mdURL, isDirectory: false, fileSize: 10)
        let visibleFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)

        // Screen bounds clamping enforces minSize and keeps frame within visible screen
        let offscreen = NSRect(x: 2000, y: -300, width: 200, height: 180)
        let clamped = InWindowPeekPolicy.clampWindowFrame(offscreen, to: visibleFrame)
        #expect(clamped.width == InWindowPeekPolicy.minWindowSize.width)
        #expect(clamped.height == InWindowPeekPolicy.minWindowSize.height)
        #expect(clamped.maxX <= visibleFrame.maxX)
        #expect(clamped.minY >= visibleFrame.minY)

        // Fixed mode restores SavedWindowFrame
        let saved = SavedWindowFrame(x: 160, y: 120, width: 820, height: 590)
        let restoredFrame = InWindowPeekPolicy.preferredWindowFrame(
            for: mdEntry,
            contentKind: .markdown(mdURL),
            sizingMode: .fixed,
            savedFrame: saved,
            currentFrame: nil,
            anchorFrame: visibleFrame,
            visibleFrame: visibleFrame,
            chromeHeight: 36
        )
        #expect(restoredFrame == saved.nsRect)

        // Per-file mode adapts to natural aspect ratio within screen bounds
        let wideFrame = InWindowPeekPolicy.preferredWindowFrame(
            for: wideEntry,
            contentKind: .quickLook(wideURL),
            sizingMode: .perFile,
            savedFrame: saved,
            currentFrame: nil,
            anchorFrame: visibleFrame,
            visibleFrame: visibleFrame,
            chromeHeight: 96,
            naturalContentSize: NSSize(width: 2400, height: 1200)
        )
        #expect(wideFrame.width > wideFrame.height)
        #expect(wideFrame.width <= visibleFrame.width)
        #expect(wideFrame.height <= visibleFrame.height)

        // UserSettings Codable round-trip preserves peekSizingMode and peekWindowFrame
        var settings = UserSettings()
        settings.peekSizingMode = .perFile
        settings.peekWindowFrame = saved
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.peekSizingMode == .perFile)
        #expect(decoded.peekWindowFrame == saved)
    }

    @Test("Bottom sibling filmstrip jumps to clicked item, syncs selection, and never downloads cloud/remote/archive items")
    func filmstripJumpNavigationAndNonDownloadingSafety() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-filmstrip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let urls = try (1...4).map { idx -> URL in
            let url = dir.appendingPathComponent("shot-\(idx).txt")
            try "Shot \(idx)".write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        let entries = urls.map { FileEntry(url: $0, isDirectory: false, fileSize: 6) }

        // Non-downloading thumbnail eligibility checks
        let cloudStub = FileEntry(url: dir.appendingPathComponent("stub.png"), isDirectory: false, cloudSyncState: .cloudOnly)
        let remoteFile = FileEntry(
            url: try #require(URL(string: "sftp://example.com/photo.png")),
            name: "photo.png",
            isDirectory: false,
            isRemote: true
        )
        let archiveMember = FileEntry(
            url: ArchiveLocationURL.make(archiveURL: dir.appendingPathComponent("a.zip"), internalPath: "img.png"),
            name: "img.png",
            isDirectory: false
        )
        #expect(InWindowPeekPolicy.isEligibleForFilmstripThumbnail(cloudStub) == false)
        #expect(InWindowPeekPolicy.isEligibleForFilmstripThumbnail(remoteFile) == false)
        #expect(InWindowPeekPolicy.isEligibleForFilmstripThumbnail(archiveMember) == false)
        #expect(InWindowPeekPolicy.isEligibleForFilmstripThumbnail(entries[0]) == true)

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.peekWindowControllerForTesting.dismiss()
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
        let overlay = try #require(controller.inWindowPeekOverlayViewForTesting)
        #expect(overlay.filmstripContainerForTesting.isHidden == false)
        #expect(overlay.filmstripEntriesForTesting.count == 4)
        #expect(overlay.filmstripCollectionViewForTesting.numberOfItems(inSection: 0) == 4)

        // Clicking tile index 3 jumps directly and syncs the main browser selection
        overlay.simulateFilmstripClickForTesting(index: 3)
        #expect(overlay.currentIndex == 3)
        #expect(overlay.currentEntry?.url == entries[3].url)
        #expect(state.activePane?.selection == [entries[3].url])
        #expect(overlay.counterTextForTesting == InWindowPeekPolicy.formatCounter(index: 3, total: 4))
    }

    @Test("Standalone top bar fades on idle, reveals on demand, and sizingModeBtn maintains Retina 2x optical alignment")
    func topBarFadeRevealAndSizingButtonOpticalAlignment() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-topbar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("preview.txt")
        try "hello".write(to: fileURL, atomically: true, encoding: .utf8)
        let entry = FileEntry(url: fileURL, isDirectory: false, fileSize: 5)

        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 1120, height: 700))
        overlay.isStandaloneWindowMode = true
        overlay.disableLiveQuickLookView = true
        overlay.display(entry: entry, index: 0, total: 1)
        overlay.layoutSubtreeIfNeeded()

        // Fade and reveal top bar
        #expect(overlay.isTopBarFaded == false)
        overlay.fadeTopBarForIdle(animated: false)
        #expect(overlay.isTopBarFaded == true)
        #expect(overlay.topBarViewForTesting.alphaValue == 0.0)
        overlay.revealTopBar(animated: false)
        #expect(overlay.isTopBarFaded == false)
        #expect(overlay.topBarViewForTesting.alphaValue == 1.0)

        // Retina 2x optical centering check on sizingModeBtn
        let btn = overlay.sizingModeButtonForTesting
        #expect(btn.compactIconOnly == false)
        let w = Int(ceil(btn.bounds.width))
        let h = Int(ceil(btn.bounds.height))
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

        if let bg = rep.colorAt(x: 2, y: 2)?.usingColorSpace(.deviceRGB) {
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
                let allY = colYs[startIdx..<pw].flatMap { $0 }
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

        // Narrow width collapses sizingModeBtn to icon-only while preserving tooltip
        overlay.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.isActionBarCompactIconOnly == true)
        #expect(btn.compactIconOnly == true)
        #expect((btn.toolTip ?? "").isEmpty == false)
        overlay.cancelAllBackgroundTasks()
    }

    @Test("Standalone top bar reveals on keyboard focus, schedules fade on focus exit, and detaches observer")
    func standaloneTopBarFocusRevealAndExitFadeScheduling() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-focus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("focus.txt")
        try "focus test".write(to: fileURL, atomically: true, encoding: .utf8)
        let entry = FileEntry(url: fileURL, isDirectory: false, fileSize: 10)

        let window = PeekKeyableTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 700),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 1120, height: 700))
        overlay.isStandaloneWindowMode = true
        overlay.disableLiveQuickLookView = true
        overlay.topBarIdleFadeDelay = .milliseconds(40)
        window.contentView = overlay
        defer {
            overlay.cancelAllBackgroundTasks()
            window.contentView = nil
            window.orderOut(nil)
        }

        overlay.display(entry: entry, index: 0, total: 1)
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.hasFirstResponderObservationForTesting == true)

        // Start with focus outside topBar and fade the top bar
        #expect(window.makeFirstResponder(overlay) == true)
        overlay.fadeTopBarForIdle(animated: false)
        #expect(overlay.isTopBarFaded == true)

        // Moving keyboard focus into a topBar descendant reveals topBar and cancels/blocks idle fade
        let topBarButton = overlay.sizingModeButtonForTesting
        #expect(window.makeFirstResponder(topBarButton) == true)
        #expect(overlay.isTopBarFaded == false)
        #expect(overlay.hasPendingTopBarFadeTaskForTesting == false)
        overlay.fadeTopBarForIdle(animated: false)
        #expect(overlay.isTopBarFaded == false)

        // Moving focus out of topBar schedules idle fade and fades after topBarIdleFadeDelay
        #expect(window.makeFirstResponder(overlay) == true)
        #expect(overlay.hasPendingTopBarFadeTaskForTesting == true)
        for _ in 0..<50 where !overlay.isTopBarFaded {
            try await Task.sleep(for: .milliseconds(20))
            await Task.yield()
        }
        #expect(overlay.isTopBarFaded == true)

        // Detaching from window invalidates KVO observation
        window.contentView = nil
        #expect(overlay.hasFirstResponderObservationForTesting == false)
    }

    @Test("Cmd+I reveals faded standalone top bar and popup menus guard against idle fade")
    func standaloneTopBarCmdIRevealAndPopupMenuFadeGuards() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-menus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("sample.txt")
        try "sample".write(to: fileURL, atomically: true, encoding: .utf8)
        let entry = FileEntry(url: fileURL, isDirectory: false, fileSize: 6)

        let window = PeekKeyableTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 700),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 1120, height: 700))
        overlay.isStandaloneWindowMode = true
        overlay.disableLiveQuickLookView = true
        window.contentView = overlay
        defer {
            overlay.menuPresenterForTesting = nil
            overlay.cancelAllBackgroundTasks()
            window.contentView = nil
            window.orderOut(nil)
        }

        overlay.display(entry: entry, index: 0, total: 1)
        overlay.layoutSubtreeIfNeeded()
        #expect(window.makeFirstResponder(overlay) == true)

        // Cmd+I while topBar is faded reveals topBar so the updated Info toggle state is visible
        overlay.fadeTopBarForIdle(animated: false)
        #expect(overlay.isTopBarFaded == true)
        let cmdIEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "i",
                charactersIgnoringModifiers: "i",
                isARepeat: false,
                keyCode: 34
            )
        )
        #expect(overlay.handleKeyEvent(cmdIEvent) == true)
        #expect(overlay.isInfoDrawerVisible == true)
        #expect(overlay.isTopBarFaded == false)
        #expect(overlay.hasPendingTopBarFadeTaskForTesting == true)

        // All three top-bar popup menus synchronously reveal a faded topBar, block fade while open, and reschedule on close
        let menuButtons: [GotooPillButton] = [
            overlay.sizingModeButtonForTesting,
            overlay.topBarActionButtonsForTesting[1],  // openWithBtn
            overlay.topBarActionButtonsForTesting[3],  // addToHubBtn
        ]
        var presentedAnchors: [NSView] = []
        overlay.menuPresenterForTesting = { menu, anchor in
            presentedAnchors.append(anchor)
            #expect(menu.items.isEmpty == false)
            #expect(overlay.isMenuOpenForTesting == true)
            #expect(overlay.isTopBarFaded == false)
            #expect(overlay.topBarViewForTesting.alphaValue == 1.0)
            #expect(overlay.hasPendingTopBarFadeTaskForTesting == false)
            overlay.fadeTopBarForIdle(animated: false)
            #expect(overlay.isTopBarFaded == false)
        }

        for button in menuButtons {
            overlay.fadeTopBarForIdle(animated: false)
            #expect(overlay.isTopBarFaded == true)
            button.performClick(nil)
            #expect(overlay.isMenuOpenForTesting == false)
            #expect(overlay.isTopBarFaded == false)
            #expect(overlay.hasPendingTopBarFadeTaskForTesting == true)
        }
        #expect(presentedAnchors.count == 3)
        #expect(presentedAnchors[0] === menuButtons[0])
        #expect(presentedAnchors[1] === menuButtons[1])
        #expect(presentedAnchors[2] === menuButtons[2])
    }

    @Test("Space activates focused Peek buttons while preserving Space-to-dismiss on overlay and filmstrip")
    func spaceActivatesFocusedButtonWithoutDismissingAndDismissesOnOverlayOrFilmstrip() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-space-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("alpha.txt")
        let fileB = dir.appendingPathComponent("beta.txt")
        try "alpha".write(to: fileA, atomically: true, encoding: .utf8)
        try "beta".write(to: fileB, atomically: true, encoding: .utf8)
        let entries = [
            FileEntry(url: fileA, isDirectory: false, fileSize: 5),
            FileEntry(url: fileB, isDirectory: false, fileSize: 4),
        ]

        let window = PeekKeyableTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 620),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 840, height: 620))
        overlay.isStandaloneWindowMode = true
        overlay.disableLiveQuickLookView = true
        window.contentView = overlay
        defer {
            overlay.cancelAllBackgroundTasks()
            window.contentView = nil
            window.orderOut(nil)
        }

        var dismissCount = 0
        overlay.onDismiss = { dismissCount += 1 }
        overlay.setFilmstripEntries(entries, activeIndex: 0)
        overlay.display(entry: entries[0], index: 0, total: entries.count)
        overlay.layoutSubtreeIfNeeded()

        let spaceEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: " ",
                charactersIgnoringModifiers: " ",
                isARepeat: false,
                keyCode: 49
            )
        )

        // Focused GotooPillButton: handleKeyEvent returns false so Space activates the button instead of dismissing
        let infoBtn = overlay.topBarActionButtonsForTesting[5]
        #expect(window.makeFirstResponder(infoBtn) == true)
        #expect(overlay.handleKeyEvent(spaceEvent) == false)
        #expect(dismissCount == 0)
        infoBtn.keyDown(with: spaceEvent)
        #expect(overlay.isInfoDrawerVisible == true)
        #expect(dismissCount == 0)

        // Focused overlay container: Space dismisses Peek
        #expect(window.makeFirstResponder(overlay) == true)
        #expect(overlay.handleKeyEvent(spaceEvent) == true)
        #expect(dismissCount == 1)

        // Focused sibling filmstrip: Space still dismisses Peek
        let filmstrip = overlay.filmstripCollectionViewForTesting
        #expect(window.makeFirstResponder(filmstrip) == true)
        #expect(overlay.handleKeyEvent(spaceEvent) == true)
        #expect(dismissCount == 2)
    }

    @Test("Faded top bar preserves Tab stops in visual order and excludes hidden contextual buttons")
    func fadedTopBarPreservesTabStopsAndVisualOrder() throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-tab-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("one.txt")
        let fileB = dir.appendingPathComponent("two.txt")
        try "one".write(to: fileA, atomically: true, encoding: .utf8)
        try "two".write(to: fileB, atomically: true, encoding: .utf8)
        let entries = [
            FileEntry(url: fileA, isDirectory: false, fileSize: 3),
            FileEntry(url: fileB, isDirectory: false, fileSize: 3),
        ]

        let peekCtrl = PeekWindowController()
        peekCtrl.disableLiveQuickLookView = true
        peekCtrl.present(relativeTo: nil, selection: [entries[0]], folderEntries: entries)
        defer { peekCtrl.dismiss() }

        let overlay = try #require(peekCtrl.overlayView)
        #expect(peekCtrl.keyViewLoopRoots().count == overlay.keyViewLoopRootsForContainer.count)
        for (ctrlRoot, overlayRoot) in zip(peekCtrl.keyViewLoopRoots(), overlay.keyViewLoopRootsForContainer) {
            #expect(ctrlRoot === overlayRoot)
        }

        // Fade topBar to alpha 0 and rebuild the key-view loop
        overlay.fadeTopBarForIdle(animated: false)
        #expect(overlay.isTopBarFaded == true)
        #expect(overlay.topBarViewForTesting.alphaValue == 0.0)

        let loop = overlay.rebuildKeyViewLoop()
        let visibleTopBarButtons = overlay.visibleTopBarButtonsInVisualOrderForTesting
        #expect(visibleTopBarButtons.count >= 8)

        // All visible top-bar buttons remain in the loop in exact left-to-right visual order
        var topBarIndices: [Int] = []
        for btn in visibleTopBarButtons {
            let idx = try #require(loop.firstIndex(where: { $0 === btn }))
            topBarIndices.append(idx)
        }
        #expect(topBarIndices == topBarIndices.sorted())

        // sizingModeBtn sits between revealBtn and infoBtn in visual and Tab order
        let revealIdx = try #require(loop.firstIndex(where: { $0 === overlay.topBarActionButtonsForTesting[4] }))
        let sizingIdx = try #require(loop.firstIndex(where: { $0 === overlay.sizingModeButtonForTesting }))
        let infoIdx = try #require(loop.firstIndex(where: { $0 === overlay.topBarActionButtonsForTesting[5] }))
        let closeIdx = try #require(loop.firstIndex(where: { $0 === overlay.closeButtonForTesting }))
        #expect(revealIdx < sizingIdx)
        #expect(sizingIdx < infoIdx)
        #expect(infoIdx < closeIdx)

        // Hidden contextual buttons stay excluded even though topBar allows zero alpha
        #expect(overlay.markdownSourceButtonForTesting.isHidden == true)
        let containsHiddenMarkdown = loop.contains(where: { $0 === overlay.markdownSourceButtonForTesting })
        #expect(containsHiddenMarkdown == false)

        // Top bar precedes filmstrip and bottom bar in Tab order
        let filmstripIdx = try #require(loop.firstIndex(where: { $0 === overlay.filmstripCollectionViewForTesting }))
        let prevBtnIdx = try #require(loop.firstIndex(where: { $0 === overlay.stepPreviousButtonForTesting }))
        #expect(closeIdx < filmstripIdx)
        #expect(filmstripIdx < prevBtnIdx)
    }

    @Test("Sibling filmstrip tracks keyboard focus ring state distinctly from mouse clicks and resign")
    func filmstripKeyboardFocusRingTracksKeyboardVsMouseAndResign() throws {
        _ = NSApplication.shared
        let prevEventOverride = GotooKeyboardNavigation.currentEventOverrideForTesting
        defer { GotooKeyboardNavigation.currentEventOverrideForTesting = prevEventOverride }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-ring-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("first.txt")
        let fileB = dir.appendingPathComponent("second.txt")
        try "first".write(to: fileA, atomically: true, encoding: .utf8)
        try "second".write(to: fileB, atomically: true, encoding: .utf8)
        let entries = [
            FileEntry(url: fileA, isDirectory: false, fileSize: 5),
            FileEntry(url: fileB, isDirectory: false, fileSize: 6),
        ]

        let window = PeekKeyableTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 620),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 840, height: 620))
        overlay.isStandaloneWindowMode = true
        overlay.disableLiveQuickLookView = true
        window.contentView = overlay
        defer {
            overlay.cancelAllBackgroundTasks()
            window.contentView = nil
            window.orderOut(nil)
        }

        overlay.setFilmstripEntries(entries, activeIndex: 0)
        overlay.display(entry: entries[0], index: 0, total: entries.count)
        overlay.layoutSubtreeIfNeeded()

        let filmstrip = overlay.filmstripCollectionViewForTesting
        GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        #expect(window.makeFirstResponder(filmstrip) == true)
        #expect(overlay.filmstripShowsKeyboardFocusRingForTesting == true)
        #expect(overlay.isFilmstripKeyboardFocusedForTesting == true)
        if let activeItem = filmstrip.item(at: IndexPath(item: 0, section: 0)) as? PeekFilmstripItem {
            #expect(activeItem.showsKeyboardFocusRingForTesting == true)
        }

        // Mouse click clears keyboard focus ring
        let clickEvent = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 20, y: 20),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1.0
            )
        )
        GotooKeyboardNavigation.currentEventOverrideForTesting = clickEvent
        filmstrip.mouseDown(with: clickEvent)
        #expect(overlay.filmstripShowsKeyboardFocusRingForTesting == false)
        if let activeItem = filmstrip.item(at: IndexPath(item: 0, section: 0)) as? PeekFilmstripItem {
            #expect(activeItem.showsKeyboardFocusRingForTesting == false)
        }

        // Re-focusing via keyboard restores ring; resigning clears it
        GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        #expect(window.makeFirstResponder(overlay) == true)
        #expect(window.makeFirstResponder(filmstrip) == true)
        #expect(overlay.filmstripShowsKeyboardFocusRingForTesting == true)
        #expect(window.makeFirstResponder(overlay) == true)
        #expect(overlay.filmstripShowsKeyboardFocusRingForTesting == false)
        #expect(overlay.isFilmstripKeyboardFocusedForTesting == false)
    }

    @Test("Selecting a new Peek sizing mode announces the localized mode title once")
    func sizingModeSelectionPostsAnnouncementOnlyWhenChanged() throws {
        _ = NSApplication.shared
        let poster = MockPeekAnnouncementPoster()
        let clock = PeekVirtualClock()
        let scheduler = PeekManualScheduler(clock: clock)
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { clock.now },
            isLowPriorityEnabled: { true }
        )

        let overlay = InWindowPeekOverlayView(frame: NSRect(x: 0, y: 0, width: 840, height: 620))
        overlay.announcementService = service
        overlay.disableLiveQuickLookView = true
        overlay.setSizingMode(.fixed)

        var capturedMenu: NSMenu?
        overlay.menuPresenterForTesting = { menu, _ in
            capturedMenu = menu
        }
        defer { overlay.menuPresenterForTesting = nil }

        overlay.sizingModeButtonForTesting.performClick(nil)
        let menu = try #require(capturedMenu)
        let perFileIndex = try #require(
            menu.items.firstIndex(where: { ($0.representedObject as? String) == PeekSizingMode.perFile.rawValue })
        )

        // Changing from .fixed -> .perFile posts localized announcement
        menu.performActionForItem(at: perFileIndex)
        scheduler.advance(by: 0.2)
        let expectedTitle = InWindowPeekPolicy.sizingModeTitle(for: .perFile)
        #expect(poster.posted.count == 1)
        #expect(poster.posted.last?.message.contains(expectedTitle) == true)

        // Selecting .perFile again does not emit a duplicate announcement
        menu.performActionForItem(at: perFileIndex)
        scheduler.advance(by: 0.2)
        #expect(poster.posted.count == 1)
        overlay.cancelAllBackgroundTasks()
    }

    @Test("Top bar collapses and wraps without overlapping titleLabel at 200% text scale")
    func topBarReflowsWithoutOverlapAt200PercentScaleAcrossDefaultAndMinimumWidths() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-peek-reflow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mdURL = dir.appendingPathComponent("architecture-overview.md")
        try "# Overview\n\nDetails".write(to: mdURL, atomically: true, encoding: .utf8)
        let entry = FileEntry(url: mdURL, isDirectory: false, fileSize: 20)

        DesignTokens.configureTextScale(2.0)
        let overlay = InWindowPeekOverlayView(frame: NSRect(origin: .zero, size: InWindowPeekPolicy.defaultWindowSize))
        overlay.isStandaloneWindowMode = false
        overlay.disableLiveQuickLookView = true
        overlay.ubiquitousStateProviderForTesting = { _ in nil }
        overlay.display(entry: entry, index: 0, total: 1)
        DesignTokens.refreshFonts(in: overlay)
        overlay.layoutSubtreeIfNeeded()
        defer { overlay.cancelAllBackgroundTasks() }

        func assertNonOverlappingTopBar(label: String) {
            let topBounds = overlay.topBarViewForTesting.bounds
            let titleFrame = overlay.titleLabelForTesting.frame
            let buttons = overlay.visibleTopBarButtonsInVisualOrderForTesting
            #expect(buttons.isEmpty == false)
            #expect(topBounds.contains(titleFrame) == true)
            for idx in buttons.indices {
                let frame = buttons[idx].frame
                #expect(topBounds.contains(frame) == true)
                #expect(frame.intersects(titleFrame) == false)
                for otherIdx in (idx + 1)..<buttons.count {
                    #expect(frame.intersects(buttons[otherIdx].frame) == false)
                }
            }
            _ = label
        }

        // Default width (840pt) at 200% scale: icon-only collapse prevents overlap
        #expect(overlay.isActionBarCompactIconOnly == true)
        assertNonOverlappingTopBar(label: "default-840")
        let defaultChromeHeight = overlay.currentChromeHeight

        // Minimum width (480pt) at 200% scale: buttons wrap cleanly below titleLabel and update chrome height
        overlay.frame = NSRect(origin: .zero, size: InWindowPeekPolicy.minWindowSize)
        overlay.layoutSubtreeIfNeeded()
        #expect(overlay.isActionBarCompactIconOnly == true)
        assertNonOverlappingTopBar(label: "min-480")
        let wrappedTitleMinY = overlay.titleLabelForTesting.frame.minY
        for btn in overlay.visibleTopBarButtonsInVisualOrderForTesting {
            #expect(wrappedTitleMinY >= btn.frame.maxY)
        }
        #expect(overlay.currentChromeHeight > defaultChromeHeight)
    }
}

@MainActor
private final class PeekKeyableTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}
