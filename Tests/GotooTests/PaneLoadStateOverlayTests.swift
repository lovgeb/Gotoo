import AppKit
import Foundation
import Testing
@testable import GotooCore

@MainActor
private final class OverlayKeyableTestWindow: NSWindow {
    var simulatedIsKeyWindow: Bool = true
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { simulatedIsKeyWindow }
}

@Suite("PaneLoadState & Overlay")
struct PaneLoadStateOverlayTests {

    @MainActor
    private func makeTestWindow(contentView: NSView) -> OverlayKeyableTestWindow {
        let win = OverlayKeyableTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        contentView.frame = NSRect(x: 0, y: 0, width: 640, height: 420)
        win.contentView = contentView
        return win
    }

    @MainActor
    private func allFileViews(in browser: FileBrowserView) -> [NSView] {
        [browser.listView, browser.iconsView, browser.galleryView, browser.columnsView, browser.spatialView]
    }

    @MainActor
    private func activeFileView(for mode: ViewMode, in browser: FileBrowserView) -> NSView {
        switch mode {
        case .list: return browser.listView
        case .icons: return browser.iconsView
        case .gallery: return browser.galleryView
        case .columns: return browser.columnsView
        case .spatial: return browser.spatialView
        }
    }

    @MainActor
    private func isInsideAnyFileView(_ responder: NSResponder?, in browser: FileBrowserView) -> Bool {
        guard let view = responder as? NSView else { return false }
        return allFileViews(in: browser).contains { fileView in
            view === fileView || view.isDescendant(of: fileView)
        }
    }

    @MainActor
    private func areAllFileViewsHidden(in browser: FileBrowserView) -> Bool {
        allFileViews(in: browser).allSatisfy(\.isHidden)
    }

    @MainActor
    private func areInactiveFileViewsHidden(except activeView: NSView, in browser: FileBrowserView) -> Bool {
        allFileViews(in: browser).filter { $0 !== activeView }.allSatisfy(\.isHidden)
    }

    @Test("PaneLoadState helpers and sanitizedForCopy semantics")
    func paneLoadStateHelpers() {
        let accountID = UUID()
        let serverID = UUID()

        let idle = PaneLoadState.idle
        #expect(!idle.isLoading)
        #expect(!idle.isFailed)
        #expect(idle.errorMessage == nil)
        #expect(idle.sanitizedForCopy == .idle)

        let loading = PaneLoadState.loading(
            source: .cloudDirectory(accountID: accountID, folderID: "root"),
            message: "正在读取云端目录…"
        )
        #expect(loading.isLoading)
        #expect(!loading.isFailed)
        #expect(loading.errorMessage == nil)
        #expect(loading.sanitizedForCopy == .idle)

        let failed = PaneLoadState.failed(
            source: .webdav(serverID: serverID, path: "/docs"),
            title: "WebDAV 连接失败",
            message: "无法连接到服务器",
            actions: [.retry, .editServer(serverID: serverID), .goBack]
        )
        #expect(!failed.isLoading)
        #expect(failed.isFailed)
        #expect(failed.errorMessage == "无法连接到服务器")
        #expect(failed.sanitizedForCopy == failed)

        let archiveURL = URL(fileURLWithPath: "/tmp/sample.zip")
        let archiveFailed = PaneLoadState.failed(
            source: .archiveDirectory(archiveURL: archiveURL, internalPath: "docs"),
            title: "打开压缩包失败",
            message: "压缩包已损坏",
            actions: [.retry, .goUp]
        )
        #expect(archiveFailed.isFailed)
        #expect(archiveFailed.errorMessage == "压缩包已损坏")
        #expect(archiveFailed.sanitizedForCopy == archiveFailed)

        let archiveSearchLoading = PaneLoadState.loading(
            source: .archiveSearch(archiveURL: archiveURL, internalPath: "", query: "pdf"),
            message: "正在读取并搜索压缩包…"
        )
        #expect(archiveSearchLoading.isLoading)
        #expect(archiveSearchLoading.sanitizedForCopy == .idle)

        #expect(!PaneLoadAction.retry.defaultTitle.isEmpty)
        #expect(!PaneLoadAction.clearSearch.defaultTitle.isEmpty)
        #expect(!PaneLoadAction.reconnectCloud(accountID: accountID).defaultTitle.isEmpty)
        #expect(!PaneLoadAction.editServer(serverID: serverID).defaultTitle.isEmpty)
        #expect(!PaneLoadAction.goBack.defaultTitle.isEmpty)
        #expect(PaneLoadAction.openSystemSettings.defaultTitle == "打开系统设置")
        #expect(PaneLoadAction.openSystemSettings.symbolName == "gearshape.fill")
        #expect(PaneLoadAction.openSystemSettings.accessibilityLabel == "打开系统设置中的隐私与安全性")
        #expect(PaneLoadAction.retry.accessibilityLabel == "重试读取此文件夹")
        #expect(PaneLoadAction.goUp.defaultTitle == "返回上一级")
        #expect(PaneLoadAction.goUp.symbolName == "arrow.up")
        #expect(PaneLoadAction.goUp.accessibilityLabel == "返回上一级文件夹")
    }

    @MainActor
    @Test("FileBrowserView renders identical loading and error overlays across all five view modes")
    func overlayAcrossAllFiveViewModes() {
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        let accountID = UUID()
        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "folder-1")
        let sampleEntry = FileEntry(url: URL(fileURLWithPath: "/tmp/sample.txt"), isDirectory: false)

        let loadingState = PaneLoadState.loading(
            source: .cloudDirectory(accountID: accountID, folderID: "folder-1"),
            message: "正在读取 Design…"
        )
        let failedState = PaneLoadState.failed(
            source: .cloudSearch(accountID: accountID, query: "invoice"),
            title: "云端搜索失败",
            message: "网络超时",
            actions: [.retry, .clearSearch]
        )

        let modes: [ViewMode] = [.list, .icons, .gallery, .columns, .spatial]
        for mode in modes {
            let activeView = activeFileView(for: mode, in: browser)

            // 1. Empty + loading -> full-pane loading overlay hides all five file views
            var pane = PaneState(currentURL: cloudURL, viewMode: mode, activeCloudAccountID: accountID, cloudFolderID: "folder-1")
            pane.loadState = loadingState
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()
            #expect(browser.loadStateOverlay.presentationStyle == .fullPaneLoading)
            #expect(browser.loadStateOverlay.isFullPaneOverlay)
            #expect(!browser.loadStateOverlay.isHidden)
            #expect(browser.loadStateOverlay.displayedMessage == "正在读取 Design…")
            #expect(areAllFileViewsHidden(in: browser))

            // 2. Non-empty + loading -> non-destructive top loading banner keeps active view visible
            pane.entries = [sampleEntry]
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()
            #expect(browser.loadStateOverlay.presentationStyle == .topLoadingBanner)
            #expect(!browser.loadStateOverlay.isFullPaneOverlay)
            #expect(!browser.loadStateOverlay.isHidden)
            #expect(!activeView.isHidden)
            #expect(areInactiveFileViewsHidden(except: activeView, in: browser))

            // 3. Empty + failed -> full-pane error overlay with actions hides all five file views
            pane.entries = []
            pane.loadState = failedState
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()
            #expect(browser.loadStateOverlay.presentationStyle == .fullPaneError)
            #expect(browser.loadStateOverlay.isFullPaneOverlay)
            #expect(!browser.loadStateOverlay.isHidden)
            #expect(browser.loadStateOverlay.displayedTitle == "云端搜索失败")
            #expect(browser.loadStateOverlay.displayedMessage == "网络超时")
            #expect(browser.loadStateOverlay.displayedActions == [.retry, .clearSearch])
            #expect(areAllFileViewsHidden(in: browser))

            // 4. Non-empty + failed -> non-destructive top error banner keeps active view visible
            pane.entries = [sampleEntry]
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()
            #expect(browser.loadStateOverlay.presentationStyle == .topErrorBanner)
            #expect(!browser.loadStateOverlay.isFullPaneOverlay)
            #expect(!browser.loadStateOverlay.isHidden)
            #expect(!activeView.isHidden)
            #expect(areInactiveFileViewsHidden(except: activeView, in: browser))

            // 5. Idle -> hidden and active view remains visible
            pane.loadState = .idle
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()
            #expect(browser.loadStateOverlay.presentationStyle == .hidden)
            #expect(!browser.loadStateOverlay.isFullPaneOverlay)
            #expect(browser.loadStateOverlay.isHidden)
            #expect(!activeView.isHidden)
            #expect(areInactiveFileViewsHidden(except: activeView, in: browser))
        }
    }

    @MainActor
    @Test("Full-pane overlays route focus and exclude covered file views from key-view loop across all modes")
    func fullPaneOverlayFocusAndKeyViewLoopExclusion() {
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        let window = makeTestWindow(contentView: browser)
        let accountID = UUID()
        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "folder-1")
        let sampleEntry = FileEntry(url: URL(fileURLWithPath: "/tmp/sample.txt"), isDirectory: false)

        let loadingState = PaneLoadState.loading(
            source: .cloudDirectory(accountID: accountID, folderID: "folder-1"),
            message: "正在读取云端目录…"
        )
        let failedState = PaneLoadState.failed(
            source: .cloudSearch(accountID: accountID, query: "invoice"),
            title: "云端搜索失败",
            message: "网络超时",
            actions: [.retry, .clearSearch]
        )

        let modes: [ViewMode] = [.list, .icons, .gallery, .columns, .spatial]
        for mode in modes {
            // Start idle with entries and focus the active file view
            var pane = PaneState(currentURL: cloudURL, viewMode: mode, activeCloudAccountID: accountID, cloudFolderID: "folder-1")
            pane.entries = [sampleEntry]
            pane.loadState = .idle
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()
            browser.focusContentView(selectFirstIfEmpty: true)
            #expect(isInsideAnyFileView(window.firstResponder, in: browser))

            // Enter full-pane loading (no action buttons): hides file views and moves focus to overlay
            pane.entries = []
            pane.loadState = loadingState
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()
            #expect(areAllFileViewsHidden(in: browser))
            #expect(window.firstResponder === browser.loadStateOverlay)
            #expect(!isInsideAnyFileView(window.firstResponder, in: browser))

            browser.focusContentView()
            #expect(window.firstResponder === browser.loadStateOverlay)

            let loadingLoop = GotooKeyViewLoop.rebuild(in: window, orderedRoots: [browser])
            #expect(loadingLoop.contains(where: { $0 === browser.loadStateOverlay }))
            #expect(!loadingLoop.contains(where: { isInsideAnyFileView($0, in: browser) }))

            // Enter full-pane error with actions: chains buttons and focuses primary button
            pane.loadState = failedState
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()
            #expect(areAllFileViewsHidden(in: browser))
            let buttons = browser.loadStateOverlay.visibleActionButtons
            #expect(buttons.count == 2)
            #expect(buttons[0].nextKeyView === buttons[1])
            #expect(buttons[1].nextKeyView === buttons[0])
            #expect(window.firstResponder === buttons[0])

            browser.focusContentView()
            #expect(window.firstResponder === buttons[0])
            #expect(!isInsideAnyFileView(window.firstResponder, in: browser))

            let errorLoop = GotooKeyViewLoop.rebuild(in: window, orderedRoots: [browser])
            #expect(errorLoop.contains(where: { $0 === buttons[0] }))
            #expect(errorLoop.contains(where: { $0 === buttons[1] }))
            #expect(!errorLoop.contains(where: { isInsideAnyFileView($0, in: browser) }))

            // Non-destructive top error banner restores active view focusability and keeps banner actions in loop
            pane.entries = [sampleEntry]
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()
            #expect(!activeFileView(for: mode, in: browser).isHidden)
            browser.focusContentView()
            #expect(isInsideAnyFileView(window.firstResponder, in: browser))

            let bannerLoop = GotooKeyViewLoop.rebuild(in: window, orderedRoots: [browser])
            #expect(bannerLoop.contains(where: { isInsideAnyFileView($0, in: browser) }))
            #expect(bannerLoop.contains(where: { $0 === buttons[0] }))

            // Recover to idle: active view remains visible and focusable
            pane.loadState = .idle
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()
            #expect(!activeFileView(for: mode, in: browser).isHidden)
            browser.focusContentView()
            #expect(isInsideAnyFileView(window.firstResponder, in: browser))

            let idleLoop = GotooKeyViewLoop.rebuild(in: window, orderedRoots: [browser])
            #expect(idleLoop.contains(where: { isInsideAnyFileView($0, in: browser) }))
        }
    }

    @MainActor
    @Test("Key-view loop rebuild callback fires only on overlay focus state changes and preserves local error precedence")
    func keyViewLoopRebuildCallbackAndLocalErrorPrecedence() {
        let paneID = UUID()
        let paneView = PaneView(paneID: paneID)
        let window = makeTestWindow(contentView: paneView)

        var rebuildCount = 0
        paneView.onKeyViewLoopNeedsRebuild = {
            rebuildCount += 1
        }

        let accountID = UUID()
        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "folder-1")
        let sampleEntry = FileEntry(url: URL(fileURLWithPath: "/tmp/sample.txt"), isDirectory: false)

        // Idle -> idle: no rebuild
        var pane = PaneState(currentURL: cloudURL, viewMode: .list, activeCloudAccountID: accountID, cloudFolderID: "folder-1")
        pane.entries = [sampleEntry]
        paneView.browserView.update(pane: pane)
        #expect(rebuildCount == 0)

        // Idle -> topLoadingBanner (no actions, not full-pane): no rebuild
        pane.loadState = .loading(
            source: .cloudDirectory(accountID: accountID, folderID: "folder-1"),
            message: "正在刷新…"
        )
        paneView.browserView.update(pane: pane)
        #expect(rebuildCount == 0)

        // topLoadingBanner -> fullPaneLoading: isFullPaneOverlay changed -> rebuild
        pane.entries = []
        paneView.browserView.update(pane: pane)
        #expect(rebuildCount == 1)

        // fullPaneLoading -> fullPaneError with actions: displayedActions changed -> rebuild
        pane.loadState = .failed(
            source: .cloudDirectory(accountID: accountID, folderID: "folder-1"),
            title: "加载失败",
            message: "网络异常",
            actions: [.retry]
        )
        paneView.browserView.update(pane: pane)
        #expect(rebuildCount == 2)

        // Same fullPaneError state again: no rebuild
        paneView.browserView.update(pane: pane)
        #expect(rebuildCount == 2)

        // Recover to idle: isFullPaneOverlay and displayedActions changed -> rebuild
        pane.entries = [sampleEntry]
        pane.loadState = .idle
        paneView.browserView.update(pane: pane)
        #expect(rebuildCount == 3)

        // Local error overlay integrates into loadStateOverlay and focuses primary action
        pane.entries = []
        pane.localLoadError = .permissionDenied(path: "/tmp/protected")
        paneView.browserView.update(pane: pane)
        paneView.layoutSubtreeIfNeeded()
        #expect(rebuildCount == 4)
        #expect(!paneView.browserView.loadStateOverlay.isHidden)
        #expect(paneView.browserView.loadStateOverlay.presentationStyle == .fullPaneError)
        paneView.browserView.focusContentView()
        #expect(window.firstResponder === paneView.browserView.loadStateOverlay.actionButton(for: .openSystemSettings))
    }

    @MainActor
    @Test("FileBrowserView propagates theme, typography tier, and action callbacks to PaneView")
    func overlayThemeTypographyAndCallbackWiring() {
        let paneID = UUID()
        let paneView = PaneView(paneID: paneID)
        paneView.frame = NSRect(x: 0, y: 0, width: 520, height: 360)

        var receivedPaneID: UUID?
        var receivedAction: PaneLoadAction?
        paneView.onLoadStateAction = { pid, action in
            receivedPaneID = pid
            receivedAction = action
        }

        let serverID = UUID()
        var pane = PaneState(
            currentURL: RemoteLocationURL.make(serverID: serverID, remotePath: "/data"),
            viewMode: .list,
            activeServerID: serverID,
            remotePath: "/data"
        )
        pane.loadState = .failed(
            source: .sftp(serverID: serverID, path: "/data"),
            title: "SFTP 读取失败",
            message: "认证失败",
            actions: [.retry, .editServer(serverID: serverID), .goBack]
        )

        paneView.browserView.update(pane: pane)
        paneView.browserView.setTypographyTier(.compact)
        paneView.browserView.applyTheme()
        paneView.layoutSubtreeIfNeeded()

        #expect(paneView.browserView.loadStateOverlay.typographyTier == .compact)
        #expect(paneView.browserView.loadStateOverlay.presentationStyle == .fullPaneError)

        paneView.browserView.loadStateOverlay.triggerActionForTesting(.editServer(serverID: serverID))
        #expect(receivedPaneID == paneID)
        #expect(receivedAction == .editServer(serverID: serverID))
    }

    @MainActor
    @Test("AppState sanitizes in-flight loading state on duplicateTab and syncActiveFolderToOtherPane")
    func appStateSanitizesLoadingOnCopy() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-loadstate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(
            settingsURL: tempDir.appendingPathComponent("settings.json"),
            initialSettings: UserSettings(),
            monitorVolumes: false
        )
        let tab = state.addTab(url: tempDir, layout: .vertical)
        let pane0ID = tab.panes[0].id
        let accountID = UUID()

        state.updatePane(id: pane0ID) { p in
            p.activeCloudAccountID = accountID
            p.cloudFolderID = "root"
            p.loadState = .loading(
                source: .cloudDirectory(accountID: accountID, folderID: "root"),
                message: "正在读取…"
            )
        }

        state.setActivePane(id: pane0ID)
        state.syncActiveFolderToOtherPane()
        #expect(state.activeTab?.panes[safe: 1]?.loadState == .idle)

        state.duplicateTab(id: tab.id)
        #expect(state.activeTab?.panes[safe: 0]?.loadState == .idle)
    }

    @MainActor
    @Test("FileBrowserView.focusContentView focuses primary action button on local and remote full-pane errors and maintains key-view loop")
    func focusContentViewMovesToPrimaryOverlayAction() {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        window.contentView = browser

        // Local permission error -> primary action is openSystemSettings, key-view loop cycles across all 3 buttons
        let lockedURL = URL(fileURLWithPath: "/tmp/locked-focus-dir")
        let localErr = DirectoryLoadError.permissionDenied(path: lockedURL.path)
        let localPane = PaneState(currentURL: lockedURL, viewMode: .list, localLoadError: localErr)
        browser.update(pane: localPane)
        browser.layoutSubtreeIfNeeded()

        #expect(browser.loadStateOverlay.presentationStyle == .fullPaneError)
        #expect(browser.loadStateOverlay.displayedActions == [.openSystemSettings, .retry, .goUp])
        let localButtons = browser.loadStateOverlay.visibleActionButtons
        #expect(localButtons.count == 3)
        #expect(localButtons[0].nextKeyView === localButtons[1])
        #expect(localButtons[1].nextKeyView === localButtons[2])
        #expect(localButtons[2].nextKeyView === localButtons[0])

        browser.focusContentView()
        #expect(window.firstResponder === localButtons[0])

        // Remote full-pane error -> primary action is retry
        let serverID = UUID()
        var remotePane = PaneState(
            currentURL: RemoteLocationURL.make(serverID: serverID, remotePath: "/data"),
            viewMode: .icons,
            activeServerID: serverID,
            remotePath: "/data"
        )
        remotePane.loadState = .failed(
            source: .sftp(serverID: serverID, path: "/data"),
            title: "SFTP 读取失败",
            message: "认证失败",
            actions: [.retry, .editServer(serverID: serverID)]
        )
        browser.update(pane: remotePane)
        browser.layoutSubtreeIfNeeded()

        let remoteButtons = browser.loadStateOverlay.visibleActionButtons
        #expect(remoteButtons.count == 2)
        #expect(remoteButtons[0].nextKeyView === remoteButtons[1])
        #expect(remoteButtons[1].nextKeyView === remoteButtons[0])

        browser.focusContentView()
        #expect(window.firstResponder === remoteButtons[0])
    }

    @MainActor
    @Test("Top loading and error banners dock above file views without overlap across all five view modes")
    func topBannersDockAboveFileViewsWithoutOverlap() {
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        let accountID = UUID()
        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "folder-1")
        let sampleEntry = FileEntry(url: URL(fileURLWithPath: "/tmp/sample.txt"), isDirectory: false)

        let loadingState = PaneLoadState.loading(
            source: .cloudDirectory(accountID: accountID, folderID: "folder-1"),
            message: "正在刷新云端目录…"
        )
        let failedState = PaneLoadState.failed(
            source: .cloudSearch(accountID: accountID, query: "invoice"),
            title: "云端搜索失败",
            message: "网络超时",
            actions: [.retry, .clearSearch]
        )

        let modes: [ViewMode] = [.list, .icons, .gallery, .columns, .spatial]
        for mode in modes {
            let activeView = activeFileView(for: mode, in: browser)

            // 1. Top loading banner docks at top of content frame
            browser.frame = NSRect(x: 0, y: 0, width: 640, height: 420)
            var pane = PaneState(currentURL: cloudURL, viewMode: mode, activeCloudAccountID: accountID, cloudFolderID: "folder-1")
            pane.entries = [sampleEntry]
            pane.loadState = loadingState
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()

            let expectedLoadingH = browser.loadStateOverlay.preferredTopBannerHeight(forWidth: 640)
            #expect(expectedLoadingH == 50)
            #expect(browser.loadStateOverlay.frame.height == expectedLoadingH)
            #expect(browser.loadStateOverlay.frame.maxY == browser.bounds.height)
            #expect(activeView.frame.maxY == browser.loadStateOverlay.frame.minY)
            #expect(activeView.frame.height == browser.bounds.height - expectedLoadingH)
            #expect(!browser.loadStateOverlay.frame.intersects(activeView.frame))

            // 2. Single-line top error banner in wide pane
            pane.loadState = failedState
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()

            let wideErrorH = browser.loadStateOverlay.preferredTopBannerHeight(forWidth: 640)
            #expect(wideErrorH == 54)
            #expect(browser.loadStateOverlay.frame.height == wideErrorH)
            #expect(browser.loadStateOverlay.frame.maxY == browser.bounds.height)
            #expect(activeView.frame.maxY == browser.loadStateOverlay.frame.minY)
            #expect(!browser.loadStateOverlay.frame.intersects(activeView.frame))

            // 3. Narrow pane wraps error banner to two rows and shrinks active view accordingly
            browser.frame = NSRect(x: 0, y: 0, width: 280, height: 420)
            browser.needsLayout = true
            browser.layoutSubtreeIfNeeded()

            let narrowErrorH = browser.loadStateOverlay.preferredTopBannerHeight(forWidth: 280)
            #expect(narrowErrorH == 82)
            #expect(narrowErrorH > wideErrorH)
            #expect(browser.loadStateOverlay.frame.height == narrowErrorH)
            #expect(browser.loadStateOverlay.frame.maxY == browser.bounds.height)
            #expect(activeView.frame.maxY == browser.loadStateOverlay.frame.minY)
            #expect(activeView.frame.height == browser.bounds.height - narrowErrorH)
            #expect(!browser.loadStateOverlay.frame.intersects(activeView.frame))

            // 4. Very short pane clamps banner height so file view height is never negative
            browser.frame = NSRect(x: 0, y: 0, width: 280, height: 30)
            browser.needsLayout = true
            browser.layoutSubtreeIfNeeded()

            #expect(browser.loadStateOverlay.frame.height == 30)
            #expect(activeView.frame.height == 0)
            let overlap = browser.loadStateOverlay.frame.intersection(activeView.frame)
            #expect(overlap.isEmpty)

            // 5. Idle restores full content frame for both overlay and active view
            browser.frame = NSRect(x: 0, y: 0, width: 640, height: 420)
            pane.loadState = .idle
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()

            #expect(browser.loadStateOverlay.preferredTopBannerHeight(forWidth: 640) == 0)
            #expect(browser.loadStateOverlay.frame == browser.bounds)
            #expect(activeView.frame == browser.bounds)
        }
    }

    @MainActor
    @Test("Full-pane overlay tracks keyboard focus, exposes focus ring mask, and clears on resign or state change")
    func fullPaneOverlayKeyboardFocusAndRingMask() {
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        let window = makeTestWindow(contentView: browser)
        let accountID = UUID()
        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "folder-1")
        let sampleEntry = FileEntry(url: URL(fileURLWithPath: "/tmp/sample.txt"), isDirectory: false)

        var focusedCallbackCount = 0
        browser.onFocused = {
            focusedCallbackCount += 1
        }

        // 1. Full-pane loading state accepts first responder and draws keyboard focus ring
        var pane = PaneState(currentURL: cloudURL, viewMode: .list, activeCloudAccountID: accountID, cloudFolderID: "folder-1")
        pane.loadState = .loading(
            source: .cloudDirectory(accountID: accountID, folderID: "folder-1"),
            message: "正在读取云端目录…"
        )
        browser.update(pane: pane)
        browser.layoutSubtreeIfNeeded()

        let overlay = browser.loadStateOverlay
        #expect(overlay.presentationStyle == .fullPaneLoading)
        #expect(overlay.preferredTopBannerHeight(forWidth: 640) == 0)
        #expect(!overlay.isKeyboardFocused)
        #expect(overlay.focusRingMaskBounds == .zero)
        #expect(overlay.cardViewForTesting.borderWidth == DesignTokens.strokeHairline)

        #expect(window.makeFirstResponder(overlay))
        #expect(focusedCallbackCount == 1)
        #expect(overlay.showsKeyboardFocusRing)
        #expect(overlay.isKeyboardFocused)
        #expect(!overlay.focusRingMaskBounds.isEmpty)
        #expect(overlay.focusRingMaskBounds == overlay.cardViewForTesting.frame)
        #expect(overlay.cardViewForTesting.borderWidth == 1.5)

        // Window losing key state hides focus indicator until key state returns
        window.simulatedIsKeyWindow = false
        browser.refreshWindowFocusState()
        #expect(!overlay.isKeyboardFocused)
        #expect(overlay.focusRingMaskBounds == .zero)
        #expect(overlay.cardViewForTesting.borderWidth == DesignTokens.strokeHairline)

        window.simulatedIsKeyWindow = true
        browser.refreshWindowFocusState()
        #expect(overlay.isKeyboardFocused)
        #expect(overlay.focusRingMaskBounds == overlay.cardViewForTesting.frame)
        #expect(overlay.cardViewForTesting.borderWidth == 1.5)

        // Resigning first responder clears keyboard focus ring
        #expect(window.makeFirstResponder(nil))
        #expect(!overlay.showsKeyboardFocusRing)
        #expect(!overlay.isKeyboardFocused)
        #expect(overlay.focusRingMaskBounds == .zero)
        #expect(overlay.cardViewForTesting.borderWidth == DesignTokens.strokeHairline)

        // 2. Actionless full-pane error state also shows keyboard focus ring and clears on state change
        pane.loadState = .failed(
            source: .cloudDirectory(accountID: accountID, folderID: "folder-1"),
            title: "无法访问目录",
            message: "请稍后重试",
            actions: []
        )
        browser.update(pane: pane)
        browser.layoutSubtreeIfNeeded()

        #expect(overlay.presentationStyle == .fullPaneError)
        #expect(overlay.visibleActionButtons.isEmpty)
        #expect(window.makeFirstResponder(overlay))
        #expect(focusedCallbackCount == 2)
        #expect(overlay.showsKeyboardFocusRing)
        #expect(overlay.isKeyboardFocused)
        #expect(!overlay.focusRingMaskBounds.isEmpty)
        #expect(overlay.focusRingMaskBounds == overlay.cardViewForTesting.frame)
        #expect(overlay.cardViewForTesting.borderWidth == 1.5)

        // Leaving a focusable full-pane state clears showsKeyboardFocusRing and mask
        pane.entries = [sampleEntry]
        browser.update(pane: pane)
        browser.layoutSubtreeIfNeeded()

        #expect(overlay.presentationStyle == .topErrorBanner)
        #expect(!overlay.showsKeyboardFocusRing)
        #expect(!overlay.isKeyboardFocused)
        #expect(overlay.focusRingMaskBounds == .zero)
    }
}
