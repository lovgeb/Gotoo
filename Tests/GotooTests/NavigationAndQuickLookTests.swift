import AppKit
import Foundation
import Quartz
import Testing
@testable import GotooCore

@MainActor
private final class NavigationTestWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

@Suite("Quick Look, Path Bar, Gallery, and List Navigation Tests", .serialized)
struct NavigationAndQuickLookTests {

    @MainActor
    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        type: NSEvent.EventType = .keyDown
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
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
    private func makeTestWindow(contentView: NSView, width: CGFloat = 640, height: CGFloat = 480) -> NSWindow {
        let win = NavigationTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        contentView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        win.contentView = contentView
        return win
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-nav-ql-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Quick Look empty guard & arrow forwarding

    @MainActor
    @Test("MainWindowController guards Quick Look open on empty selection and forwards arrow keys")
    func quickLookGuardAndArrowForwarding() throws {
        _ = NSApplication.shared
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("alpha.txt")
        let fileB = tempDir.appendingPathComponent("beta.txt")
        try "a".write(to: fileA, atomically: true, encoding: .utf8)
        try "b".write(to: fileB, atomically: true, encoding: .utf8)

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            if QLPreviewPanel.sharedPreviewPanelExists() {
                QLPreviewPanel.shared()?.orderOut(nil)
            }
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        controller.bootstrap()
        let paneID = try #require(state.activePane?.id)
        let entryA = FileEntry(url: fileA, isDirectory: false)
        let entryB = FileEntry(url: fileB, isDirectory: false)

        // 1. Empty selection must not open QLPreviewPanel
        state.updatePane(id: paneID) { pane in
            pane.currentURL = tempDir
            pane.viewMode = .gallery
            pane.entries = [entryA, entryB]
            pane.selection = []
            pane.resolvedSelectedEntries = []
        }
        if QLPreviewPanel.sharedPreviewPanelExists() {
            QLPreviewPanel.shared()?.orderOut(nil)
        }
        controller.toggleQuickLookPanel()
        let openedWhenEmpty = QLPreviewPanel.sharedPreviewPanelExists() && (QLPreviewPanel.shared()?.isVisible == true)
        #expect(openedWhenEmpty == false)

        // 2. Non-arrow key events are not handled by previewPanel(_:handle:)
        let spaceEvent = try makeKeyEvent(keyCode: 49, characters: " ")
        #expect(controller.previewPanel(nil, handle: spaceEvent) == false)

        // 3. Arrow keyDown events (123...126) are forwarded to the active browser view
        let paneView = try #require(controller.workspaceGrid.activePaneView(for: state.activeTab))
        paneView.browserView.showMode(.gallery, pushEntries: false)
        paneView.browserView.galleryView.setEntries([entryA, entryB])
        paneView.browserView.galleryView.selectURLs([fileA])
        #expect(paneView.browserView.galleryView.selectedEntries.map(\.url) == [fileA])

        let rightArrow = try makeKeyEvent(keyCode: 124)
        #expect(controller.previewPanel(nil, handle: rightArrow) == true)
        #expect(paneView.browserView.galleryView.selectedEntries.map(\.url) == [fileB])

        let leftArrow = try makeKeyEvent(keyCode: 123)
        #expect(controller.previewPanel(nil, handle: leftArrow) == true)
        #expect(paneView.browserView.galleryView.selectedEntries.map(\.url) == [fileA])

        // 4. KeyUp arrow events are ignored
        let rightArrowUp = try makeKeyEvent(keyCode: 124, type: .keyUp)
        #expect(controller.previewPanel(nil, handle: rightArrowUp) == false)
    }

    // MARK: - 2. PathBarView hidden ancestors ellipsis menu & drag-drop

    @MainActor
    @Test("PathBarView preserves hidden ancestors for deep local, cloud, remote, and narrow paths with click and drop menus")
    func pathBarHiddenAncestorsAndDropMenu() throws {
        _ = NSApplication.shared
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let deepDir =
            tempRoot
            .appendingPathComponent("L1", isDirectory: true)
            .appendingPathComponent("L2", isDirectory: true)
            .appendingPathComponent("L3", isDirectory: true)
            .appendingPathComponent("L4", isDirectory: true)
            .appendingPathComponent("L5", isDirectory: true)
            .appendingPathComponent("L6", isDirectory: true)
        try FileManager.default.createDirectory(at: deepDir, withIntermediateDirectories: true)

        let draggedFile = deepDir.appendingPathComponent("note.txt")
        try "hello".write(to: draggedFile, atomically: true, encoding: .utf8)

        // 1. Deep local path (> 5 segments)
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 640, height: 28))
        pathBar.setURL(deepDir)
        pathBar.layoutSubtreeIfNeeded()

        #expect(!pathBar.hiddenAncestors.isEmpty)
        #expect(pathBar.ellipsisButtonForTesting != nil)
        #expect(pathBar.visibleSegmentTitles.last == "L6")

        var presentedMenu: NSMenu?
        pathBar.onPresentAncestorMenuForTesting = { menu, _ in
            presentedMenu = menu
        }
        var navigatedURL: URL?
        pathBar.onNavigate = { navigatedURL = $0 }

        pathBar.triggerEllipsisMenuForTesting()
        let navMenu = try #require(presentedMenu)
        #expect(navMenu.items.map(\.title) == pathBar.hiddenAncestors.map(\.title))
        let firstNavItem = try #require(navMenu.items.first)
        if let action = firstNavItem.action {
            _ = firstNavItem.target?.perform(action, with: firstNavItem)
        }
        #expect(navigatedURL == pathBar.hiddenAncestors.first?.url)

        // 2. Drag-hover on ellipsis opens drop menu and forwards via onDropURLsToDirectory
        var droppedPayload: ([URL], URL, Bool)?
        pathBar.onDropURLsToDirectory = { urls, dest, isCopy in
            droppedPayload = (urls, dest, isCopy)
        }
        presentedMenu = nil
        pathBar.triggerEllipsisDragHoverForTesting(urls: [draggedFile], isCopy: true)
        let dropMenu = try #require(presentedMenu)
        #expect(!dropMenu.items.isEmpty)
        let dropItem = try #require(dropMenu.items.last)
        if let action = dropItem.action {
            _ = dropItem.target?.perform(action, with: dropItem)
        }
        #expect(droppedPayload?.0 == [draggedFile])
        #expect(droppedPayload?.2 == true)
        #expect(pathBar.hiddenAncestors.contains(where: { $0.url == droppedPayload?.1 }))

        // 3. Narrow width overflow hides extra segments into hiddenAncestors
        let narrowBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 160, height: 28))
        narrowBar.setURL(tempRoot.appendingPathComponent("L1/L2/L3", isDirectory: true))
        narrowBar.layoutSubtreeIfNeeded()
        #expect(!narrowBar.hiddenAncestors.isEmpty)
        #expect(narrowBar.visibleSegmentTitles.last == "L3")

        // 4. Deep cloud path (> 5 breadcrumbs) preserves hidden ancestors and triggers onSelectCloudFolder
        let accountID = UUID()
        let cloudCrumbs = (0..<7).map { idx in
            CloudBreadcrumb(id: "folder-\(idx)", name: "Cloud\(idx)")
        }
        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "folder-6")
        let cloudBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 640, height: 28))
        var selectedCloud: (UUID, String)?
        cloudBar.onSelectCloudFolder = { selectedCloud = ($0, $1) }
        cloudBar.onPresentAncestorMenuForTesting = { menu, _ in presentedMenu = menu }
        cloudBar.setLocation(url: cloudURL, cloudAccountID: accountID, cloudProvider: .googleDrive, cloudBreadcrumbs: cloudCrumbs)
        cloudBar.layoutSubtreeIfNeeded()

        #expect(cloudBar.hiddenAncestors.map(\.title) == ["Cloud0", "Cloud1"])
        presentedMenu = nil
        cloudBar.triggerEllipsisMenuForTesting()
        let cloudMenu = try #require(presentedMenu)
        #expect(cloudMenu.items.map(\.title) == ["Cloud0", "Cloud1"])
        if let firstCloudItem = cloudMenu.items.first, let action = firstCloudItem.action {
            _ = firstCloudItem.target?.perform(action, with: firstCloudItem)
        }
        #expect(selectedCloud?.0 == accountID)
        #expect(selectedCloud?.1 == "folder-0")

        // 5. Deep remote path (> 5 segments) preserves hidden ancestors in order
        let serverID = UUID()
        let remoteURL = RemoteLocationURL.make(serverID: serverID, remotePath: "/a/b/c/d/e/f")
        let remoteBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 640, height: 28))
        remoteBar.setURL(remoteURL)
        remoteBar.layoutSubtreeIfNeeded()
        #expect(remoteBar.hiddenAncestors.count == 2)
        #expect(remoteBar.hiddenAncestors.last?.title == "a")
    }

    // MARK: - 3. FileGalleryView inline rename & filter empty messages

    @MainActor
    @Test("FileGalleryView supports inline rename for local entries, rejects remote entries, and renders filter empty messages")
    func galleryInlineRenameAndEmptyMessages() throws {
        _ = NSApplication.shared
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let localFile = tempDir.appendingPathComponent("photo.png")
        try Data().write(to: localFile)
        let localEntry = FileEntry(url: localFile, isDirectory: false)
        let remoteEntry = FileEntry(
            url: RemoteLocationURL.make(serverID: UUID(), remotePath: "/photo.png"),
            name: "photo.png",
            isDirectory: false,
            isRemote: true
        )

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let win = makeTestWindow(contentView: browser, width: 640, height: 360)
        defer { win.orderOut(nil) }

        browser.showMode(.gallery, pushEntries: false)

        // 1. Empty message rendering & update when emptyMessage changes
        browser.galleryView.setEntries([], emptyMessage: "没有匹配「foo」的项目")
        #expect(browser.galleryView.heroTitleTextForTesting == "没有匹配「foo」的项目")

        browser.galleryView.setEntries([], emptyMessage: "没有匹配「bar」的项目")
        #expect(browser.galleryView.heroTitleTextForTesting == "没有匹配「bar」的项目")

        browser.galleryView.setEntries([], emptyMessage: nil)
        #expect(
            browser.galleryView.heroTitleTextForTesting
                == GotooL10n.text("emptyState.emptyFolder.title", defaultValue: "This Folder Is Empty")
        )

        // 2. Local entry inline rename via FileBrowserView
        var renamed: (FileEntry, String)?
        browser.onInlineRename = { entry, newName in
            renamed = (entry, newName)
        }
        browser.galleryView.setEntries([localEntry])
        browser.galleryView.selectURLs([localFile])

        #expect(browser.startInlineRename() == true)
        let field = try #require(browser.galleryView.activeRenameFieldForTesting)
        field.stringValue = "renamed.png"
        _ = field.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        #expect(renamed?.0.url == localFile)
        #expect(renamed?.1 == "renamed.png")
        #expect(browser.galleryView.activeRenameFieldForTesting == nil)

        // 3. Remote entry returns false so MainWindowController falls back to renameRemoteEntry()
        browser.galleryView.setEntries([remoteEntry])
        browser.galleryView.selectURLs([remoteEntry.url])
        #expect(browser.startInlineRename() == false)
    }

    // MARK: - 4. FileListView Left-arrow parent navigation

    @MainActor
    @Test("FileListView maps unmodified Left arrow to sidebar when wired and falls back to onGoUp when standalone")
    func fileListLeftArrowGoesUp() throws {
        _ = NSApplication.shared
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        let win = makeTestWindow(contentView: listView, width: 480, height: 320)
        defer { win.orderOut(nil) }

        var goUpCount = 0
        var sidebarCount = 0
        var sidebarAvailable = true
        listView.onGoUp = { goUpCount += 1 }
        listView.onNavigateToSidebar = {
            sidebarCount += 1
            return sidebarAvailable
        }

        let leftArrow = try makeKeyEvent(keyCode: 123)
        listView.forwardKeyDown(leftArrow)
        #expect(sidebarCount == 1)
        #expect(goUpCount == 0)

        // When sidebar is wired but hidden (returns false), preserve current directory without navigating up
        sidebarAvailable = false
        listView.forwardKeyDown(leftArrow)
        #expect(sidebarCount == 2)
        #expect(goUpCount == 0)

        // When standalone (onNavigateToSidebar is nil), Left arrow navigates up
        listView.onNavigateToSidebar = nil
        listView.forwardKeyDown(leftArrow)
        #expect(goUpCount == 1)

        // Safe no-op when onGoUp is nil (e.g. root directory)
        listView.onGoUp = nil
        listView.forwardKeyDown(leftArrow)
        #expect(sidebarCount == 2)
    }
}
