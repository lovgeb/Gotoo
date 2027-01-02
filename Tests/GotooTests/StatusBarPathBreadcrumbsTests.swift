import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Status Bar Path Breadcrumbs Tests")
@MainActor
struct StatusBarPathBreadcrumbsTests {

    private final class MockDraggingInfo: NSObject, NSDraggingInfo {
        private let ownedPasteboard: NSPasteboard
        private let operationMask: NSDragOperation
        private let location: NSPoint

        convenience init(urls: [URL], mask: NSDragOperation = [.copy, .move, .link], location: NSPoint = .zero) {
            self.init(objects: urls as [NSURL], mask: mask, location: location)
        }

        init(objects: [any NSPasteboardWriting], mask: NSDragOperation = [.copy, .move, .link], location: NSPoint = .zero) {
            let pb = NSPasteboard.withUniqueName()
            if !objects.isEmpty {
                pb.writeObjects(objects)
            }
            self.ownedPasteboard = pb
            self.operationMask = mask
            self.location = location
            super.init()
        }

        deinit {
            ownedPasteboard.releaseGlobally()
        }

        var draggingPasteboard: NSPasteboard { ownedPasteboard }
        var draggingSourceOperationMask: NSDragOperation { operationMask }
        var draggingLocation: NSPoint { location }

        var draggingDestinationWindow: NSWindow? { nil }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 0 }
        var draggingFormation: NSDraggingFormation {
            get { .default }
            set {}
        }
        var animatesToDestination: Bool {
            get { false }
            set {}
        }
        var numberOfValidItemsForDrop: Int {
            get { 1 }
            set {}
        }
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
        func enumerateDraggingItems(
            options enumOpts: NSDraggingItemEnumerationOptions,
            for view: NSView?,
            classes classArray: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
        func resetSpringLoading() {}
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-statusbar-breadcrumbs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeHostedPathBar(width: CGFloat = 520, height: CGFloat = 22) -> (NSWindow, StatusBarPathView) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: max(width, 600), height: 120),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let pathBar = StatusBarPathView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        window.contentView?.addSubview(pathBar)
        pathBar.layoutSubtreeIfNeeded()
        return (window, pathBar)
    }

    // MARK: - Pure Helper Tests

    @Test("PathBarBreadcrumbHelper splits deep local chains beyond maxVisibleSegments into truncated ancestors")
    func helperSplitsDeepLocalChain() {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let deep = URL(fileURLWithPath: "/Users/tester/a/b/c/d/e/f", isDirectory: true)
        let chain = PathBarBreadcrumbHelper.resolveLocalChain(
            for: deep,
            homeDirectory: home,
            homeTitle: "Home",
            maxVisible: 5
        )
        #expect(chain.visibleSegments.count == 5)
        #expect(chain.truncatedAncestors.count == 2)
        #expect(chain.truncatedAncestors.map(\.title) == ["Home", "a"])
        #expect(chain.visibleSegments.map(\.title) == ["b", "c", "d", "e", "f"])
        let allHaveSibling = chain.visibleSegments.allSatisfy(\.hasSiblingMenu)
        #expect(allHaveSibling)
    }

    @Test("PathBarBreadcrumbHelper computes shared row optical reference text across visible segments")
    func helperComputesSharedRowOpticalReferenceText() {
        let tmpRef = PathBarBreadcrumbHelper.opticalReferenceText(for: ["Macintosh HD", "tmp"])
        #expect(tmpRef == "MacintoshHDmp")

        let reportsRef = PathBarBreadcrumbHelper.opticalReferenceText(for: ["Macintosh HD", "Users", "tester", "Documents", "Reports"])
        #expect(reportsRef != nil)
        if let reportsRef {
            #expect(reportsRef.count <= 32)
            #expect(reportsRef.contains("M"))
            #expect(reportsRef.contains("R"))
            #expect(reportsRef.contains("p"))
        }

        #expect(PathBarBreadcrumbHelper.opticalReferenceText(for: ["Home", "文档工作区"]) == nil)
        #expect(PathBarBreadcrumbHelper.opticalReferenceText(for: []) == nil)
    }

    @Test("PathBarBreadcrumbHelper resolves cloud, remote, and archive chains accurately")
    func helperResolvesCloudRemoteAndArchiveChains() {
        let accountID = UUID()
        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "folder-2")
        let cloudCrumbs = [
            CloudBreadcrumb(id: "root", name: "Drive"),
            CloudBreadcrumb(id: "folder-1", name: "Projects"),
            CloudBreadcrumb(id: "folder-2", name: "Specs"),
        ]
        let cloudChain = PathBarBreadcrumbHelper.resolveCloudChain(
            url: cloudURL,
            accountID: accountID,
            provider: .googleDrive,
            breadcrumbs: cloudCrumbs,
            fallbackTitle: "Cloud",
            maxVisible: 5
        )
        #expect(cloudChain.visibleSegments.map(\.title) == ["Drive", "Projects", "Specs"])
        #expect(cloudChain.visibleSegments.first?.cloudAccountID == accountID)
        #expect(cloudChain.visibleSegments.first?.cloudFolderID == "root")

        let serverID = UUID()
        let remoteChain = PathBarBreadcrumbHelper.resolveRemoteChain(
            serverID: serverID,
            serverTitle: "dev.example.com",
            remotePath: "/srv/app/releases",
            maxVisible: 5
        )
        #expect(remoteChain.visibleSegments.map(\.title) == ["dev.example.com", "srv", "app", "releases"])

        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let archiveChain = PathBarBreadcrumbHelper.resolveArchiveChain(
            archiveURL: URL(fileURLWithPath: "/tmp/bundle.zip"),
            internalPath: "docs/api/v2",
            homeDirectory: home,
            homeTitle: "Home"
        )
        #expect(archiveChain.visibleSegments.map(\.title) == ["Macintosh HD", "tmp", "bundle.zip", "docs", "api", "v2"])
        let hasArchiveRoot = archiveChain.visibleSegments.contains { $0.isArchiveRoot && $0.title == "bundle.zip" }
        #expect(hasArchiveRoot)
    }

    // MARK: - Local, Cloud, Remote & Archive Breadcrumb Clicks

    @Test("StatusBarPathView renders clickable local breadcrumb segments and navigates on ancestor click")
    func localBreadcrumbsClickNavigatesToAncestor() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let child = root.appendingPathComponent("Workspace", isDirectory: true)
        let leaf = child.appendingPathComponent("Modules", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)

        let (_, pathBar) = makeHostedPathBar(width: 640)
        var navigatedURLs: [URL] = []
        pathBar.onNavigate = { navigatedURLs.append($0) }

        let info = PanePathDisplayInfo(
            url: leaf,
            displayPath: leaf.path,
            editablePath: leaf.path,
            locationSymbol: "folder.fill"
        )
        pathBar.configure(with: info)
        pathBar.layoutSubtreeIfNeeded()

        let segments = pathBar.visibleSegmentButtonsForTesting
        #expect(segments.count >= 2)
        #expect(segments.last?.segmentTitle == "Modules")
        #expect(pathBar.currentDisplayPath == leaf.path)

        guard let workspaceSegment = segments.first(where: { $0.segmentTitle == "Workspace" }) else {
            Issue.record("Expected Workspace ancestor segment to be visible")
            return
        }
        _ = workspaceSegment.handleKeyboardPrimaryAction()
        #expect(navigatedURLs.count == 1)
        #expect(navigatedURLs.first?.standardizedFileURL == child.standardizedFileURL)
    }

    @Test("StatusBarPathView routes cloud ancestor clicks through onSelectCloudFolder with fallback")
    func cloudBreadcrumbsRouteThroughCloudCallback() {
        let (_, pathBar) = makeHostedPathBar(width: 640)
        let accountID = UUID()
        let rootCrumb = CloudBreadcrumb(id: "root-id", name: "Work Drive")
        let subCrumb = CloudBreadcrumb(id: "sub-id", name: "Design")
        let leafCrumb = CloudBreadcrumb(id: "leaf-id", name: "Exports")
        let leafURL = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: leafCrumb.id)

        var selectedCloudFolders: [(UUID, String)] = []
        pathBar.onSelectCloudFolder = { accID, folderID in
            selectedCloudFolders.append((accID, folderID))
        }

        let info = PanePathDisplayInfo(
            url: leafURL,
            displayPath: "Work Drive / Design / Exports",
            editablePath: leafURL.absoluteString,
            locationSymbol: "icloud.fill",
            isExternalOrRemote: true,
            cloudAccountID: accountID,
            cloudProvider: .googleDrive,
            cloudBreadcrumbs: [rootCrumb, subCrumb, leafCrumb]
        )
        pathBar.configure(with: info)
        pathBar.layoutSubtreeIfNeeded()

        #expect(pathBar.visibleSegmentTitles == ["Work Drive", "Design", "Exports"])
        guard let designSegment = pathBar.visibleSegmentButtonsForTesting.first(where: { $0.segmentTitle == "Design" }) else {
            Issue.record("Expected Design cloud segment")
            return
        }
        _ = designSegment.handleKeyboardPrimaryAction()
        #expect(selectedCloudFolders.count == 1)
        #expect(selectedCloudFolders.first?.0 == accountID)
        #expect(selectedCloudFolders.first?.1 == "sub-id")
    }

    @Test("StatusBarPathView renders remote and archive breadcrumb chains and navigates on ancestor click")
    func remoteAndArchiveBreadcrumbsNavigate() {
        let (_, pathBar) = makeHostedPathBar(width: 640)
        var navigated: [URL] = []
        pathBar.onNavigate = { navigated.append($0) }

        let serverID = UUID()
        let remoteURL = RemoteLocationURL.make(serverID: serverID, remotePath: "/var/logs/app")
        pathBar.configure(
            with: PanePathDisplayInfo(
                url: remoteURL,
                displayPath: "/var/logs/app",
                editablePath: "/var/logs/app",
                locationSymbol: "server.rack",
                isExternalOrRemote: true,
                activeServerID: serverID
            )
        )
        pathBar.layoutSubtreeIfNeeded()
        #expect(pathBar.visibleSegmentTitles.suffix(3) == ["var", "logs", "app"])
        if let varSeg = pathBar.visibleSegmentButtonsForTesting.first(where: { $0.segmentTitle == "var" }) {
            _ = varSeg.handleKeyboardPrimaryAction()
        }
        let parsedRemote = navigated.last.flatMap { RemoteLocationURL.parse($0) }
        #expect(parsedRemote?.remotePath == "/var")

        let archiveURL = ArchiveLocationURL.make(
            archiveURL: URL(fileURLWithPath: "/tmp/release.zip"),
            internalPath: "assets/icons"
        )
        pathBar.configure(
            with: PanePathDisplayInfo(
                url: archiveURL,
                displayPath: "release.zip / assets / icons",
                editablePath: archiveURL.absoluteString,
                locationSymbol: "doc.zipper",
                isReadOnlyArchive: true
            )
        )
        pathBar.layoutSubtreeIfNeeded()
        #expect(pathBar.visibleSegmentTitles.suffix(3) == ["release.zip", "assets", "icons"])
        if let assetsSeg = pathBar.visibleSegmentButtonsForTesting.first(where: { $0.segmentTitle == "assets" }) {
            _ = assetsSeg.handleKeyboardPrimaryAction()
        }
        let parsedArchive = navigated.last.flatMap { ArchiveLocationURL.parse($0) }
        #expect(parsedArchive?.internalPath == "assets")
    }

    // MARK: - Sibling Menu & Overflow Ellipsis

    @Test("Local ancestor segment chevron loads sibling folder menu and navigates on pick")
    func siblingFolderMenuLoadsAndNavigates() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let alpha = root.appendingPathComponent("Alpha", isDirectory: true)
        let beta = root.appendingPathComponent("Beta", isDirectory: true)
        let nested = alpha.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: beta, withIntermediateDirectories: true)

        let (window, pathBar) = makeHostedPathBar(width: 640)
        defer { _ = window }
        var presentedMenu: NSMenu?
        var navigated: [URL] = []
        pathBar.onPresentSiblingMenuForTesting = { menu, _ in
            presentedMenu = menu
        }
        pathBar.onNavigate = { navigated.append($0) }

        pathBar.configure(
            with: PanePathDisplayInfo(
                url: nested,
                displayPath: nested.path,
                editablePath: nested.path,
                locationSymbol: "folder.fill"
            )
        )
        pathBar.layoutSubtreeIfNeeded()

        guard let alphaSegment = pathBar.visibleSegmentButtonsForTesting.first(where: { $0.segmentTitle == "Alpha" }) else {
            Issue.record("Expected Alpha segment")
            return
        }
        #expect(alphaSegment.hasSiblingMenu)
        pathBar.triggerSiblingMenuForTesting(for: alpha, anchor: alphaSegment)
        await pathBar.waitForPendingSiblingMenuLoad()

        guard let menu = presentedMenu else {
            Issue.record("Expected sibling menu to be presented")
            return
        }
        let titles = menu.items.map(\.title)
        #expect(titles.contains("Alpha"))
        #expect(titles.contains("Beta"))

        if let betaItem = menu.items.first(where: { $0.title == "Beta" }), let action = betaItem.action {
            NSApp.sendAction(action, to: betaItem.target, from: betaItem)
        }
        #expect(navigated.last?.standardizedFileURL == beta.standardizedFileURL)
    }

    @Test("Deep and narrow paths expose overflow ellipsis button for ancestor navigation and drop targeting")
    func deepAndNarrowPathsShowOverflowEllipsis() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        var current = root
        for name in ["Level1", "Level2", "Level3", "Level4", "Level5", "Level6"] {
            current = current.appendingPathComponent(name, isDirectory: true)
        }
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        let sourceFile = current.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: sourceFile)

        let (_, pathBar) = makeHostedPathBar(width: 240)
        var ancestorMenu: NSMenu?
        var navigated: [URL] = []
        var dropped: [([URL], URL, Bool)] = []
        pathBar.onPresentAncestorMenuForTesting = { menu, _ in ancestorMenu = menu }
        pathBar.onNavigate = { navigated.append($0) }
        pathBar.onDropURLsToDirectory = { urls, dest, isCopy in
            dropped.append((urls, dest, isCopy))
        }

        pathBar.configure(
            with: PanePathDisplayInfo(
                url: current,
                displayPath: current.path,
                editablePath: current.path,
                locationSymbol: "folder.fill"
            )
        )
        pathBar.layoutSubtreeIfNeeded()

        #expect(pathBar.ellipsisButtonForTesting != nil)
        #expect(!pathBar.hiddenAncestors.isEmpty)

        pathBar.triggerEllipsisMenuForTesting()
        guard let navMenu = ancestorMenu, let firstNavItem = navMenu.items.first, let navAction = firstNavItem.action else {
            Issue.record("Expected ancestor navigation menu items")
            return
        }
        NSApp.sendAction(navAction, to: firstNavItem.target, from: firstNavItem)
        #expect(navigated.count == 1)

        ancestorMenu = nil
        pathBar.triggerEllipsisDragHoverForTesting(urls: [sourceFile], isCopy: true)
        guard let dropMenu = ancestorMenu, let firstDropItem = dropMenu.items.first, let dropAction = firstDropItem.action else {
            Issue.record("Expected ancestor drop menu items")
            return
        }
        NSApp.sendAction(dropAction, to: firstDropItem.target, from: firstDropItem)
        #expect(dropped.count == 1)
        #expect(dropped.first?.0 == [sourceFile])
        #expect(dropped.first?.2 == true)
    }

    // MARK: - Per-Segment & Trailing-Area Drag-and-Drop

    @Test("Ancestor segment accepts single and multi-item file URL drops, honors Option copy, and rejects invalid self/same-parent moves")
    func segmentDragAndDropSemantics() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("Parent", isDirectory: true)
        let leaf = parent.appendingPathComponent("Leaf", isDirectory: true)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)

        let fileA = leaf.appendingPathComponent("a.txt")
        let fileB = leaf.appendingPathComponent("b.txt")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)

        let (_, pathBar) = makeHostedPathBar(width: 640)
        var drops: [([URL], URL, Bool)] = []
        pathBar.onDropURLsToDirectory = { urls, dest, isCopy in
            drops.append((urls, dest, isCopy))
        }

        pathBar.configure(
            with: PanePathDisplayInfo(
                url: leaf,
                displayPath: leaf.path,
                editablePath: leaf.path,
                locationSymbol: "folder.fill"
            )
        )
        pathBar.layoutSubtreeIfNeeded()

        guard
            let parentSeg = pathBar.visibleSegmentButtonsForTesting.first(where: { $0.segmentTitle == "Parent" }),
            let leafSeg = pathBar.visibleSegmentButtonsForTesting.first(where: { $0.segmentTitle == "Leaf" })
        else {
            Issue.record("Expected Parent and Leaf segments")
            return
        }

        // Multi-item move onto ancestor Parent succeeds and highlights only that segment.
        let moveDrag = MockDraggingInfo(urls: [fileA, fileB], mask: [.move])
        let moveOp = parentSeg.draggingEntered(moveDrag)
        #expect(moveOp == .move)
        #expect(parentSeg.isDropHighlighted)
        #expect(!leafSeg.isDropHighlighted)
        #expect(parentSeg.performDragOperation(moveDrag))
        #expect(!parentSeg.isDropHighlighted)
        #expect(drops.count == 1)
        #expect(drops[0].0.count == 2)
        #expect(drops[0].1.standardizedFileURL == parent.standardizedFileURL)
        #expect(drops[0].2 == false)

        // Copy-only mask (Option-copy semantics) forces copy.
        let copyDrag = MockDraggingInfo(urls: [fileA], mask: [.copy])
        let copyOp = parentSeg.draggingEntered(copyDrag)
        #expect(copyOp == .copy)
        #expect(parentSeg.performDragOperation(copyDrag))
        #expect(drops.count == 2)
        #expect(drops[1].2 == true)

        // Dropping a file onto its own current parent without copy is rejected.
        let sameParentMove = MockDraggingInfo(urls: [fileA], mask: [.move])
        #expect(leafSeg.draggingEntered(sameParentMove).isEmpty)
        #expect(!leafSeg.isDropHighlighted)

        // Dropping Parent onto itself or its descendant Leaf is rejected.
        let selfDrop = MockDraggingInfo(urls: [parent], mask: [.move])
        #expect(parentSeg.draggingEntered(selfDrop).isEmpty)
        #expect(leafSeg.draggingEntered(selfDrop).isEmpty)
    }

    @Test("Trailing empty area of StatusBarPathView preserves single-folder drop-to-navigate and rejects regular files")
    func trailingAreaPreservesFolderDropToNavigate() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let targetFolder = root.appendingPathComponent("TargetFolder", isDirectory: true)
        let regularFile = root.appendingPathComponent("readme.txt")
        try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: regularFile)

        let (_, pathBar) = makeHostedPathBar(width: 640)
        var navigated: [URL] = []
        pathBar.onNavigate = { navigated.append($0) }

        pathBar.configure(
            with: PanePathDisplayInfo(
                url: root,
                displayPath: root.path,
                editablePath: root.path,
                locationSymbol: "folder.fill"
            )
        )
        pathBar.layoutSubtreeIfNeeded()

        let folderDrag = MockDraggingInfo(urls: [targetFolder], mask: [.copy, .move])
        #expect(pathBar.draggingEntered(folderDrag) == .link)
        #expect(pathBar.performDragOperation(folderDrag))
        #expect(navigated == [targetFolder])

        let fileDrag = MockDraggingInfo(urls: [regularFile], mask: [.copy, .move])
        #expect(pathBar.draggingEntered(fileDrag).isEmpty)
        #expect(!pathBar.performDragOperation(fileDrag))
    }

    // MARK: - Edit Mode, Tab Completion, Ideal Width, Guardrails & Accessibility

    @Test("Trailing-area click and Cmd+L beginPathEditing preserve raw path editor and Escape exit")
    func editModeAndTrailingAreaPreserved() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (_, pathBar) = makeHostedPathBar(width: 560)
        pathBar.configure(
            with: PanePathDisplayInfo(
                url: root,
                displayPath: root.path,
                editablePath: root.path,
                locationSymbol: "folder.fill"
            )
        )
        pathBar.layoutSubtreeIfNeeded()

        #expect(pathBar.trailingEditRectForTesting.width >= 20)
        pathBar.beginPathEditing()
        #expect(pathBar.isEditingPath)
        #expect(pathBar.pathEditorText == root.path)

        pathBar.endPathEditing(restoreBrowserFocus: false)
        #expect(!pathBar.isEditingPath)
    }

    @Test("idealDisplayWidth accounts for breadcrumbs and trailing edit zone without exceeding maxWidth")
    func idealDisplayWidthRespectsMaxWidthAndTrailingZone() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("Projects/Gotoo", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        let (_, pathBar) = makeHostedPathBar(width: 520)
        pathBar.configure(
            with: PanePathDisplayInfo(
                url: nested,
                displayPath: nested.path,
                editablePath: nested.path,
                locationSymbol: "folder.fill"
            )
        )
        pathBar.layoutSubtreeIfNeeded()

        let wideIdeal = pathBar.idealDisplayWidth(maxWidth: 600)
        let narrowIdeal = pathBar.idealDisplayWidth(maxWidth: 140)
        #expect(wideIdeal > 40)
        #expect(wideIdeal <= 600)
        #expect(narrowIdeal <= 140)
        #expect(narrowIdeal >= 40)
    }

    @Test("Guardrail 2: bottom-left search trigger never overlaps status bar breadcrumbs when sidebar is hidden")
    func guardrail2SearchTriggerDoesNotOverlapBreadcrumbs() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let deep = root.appendingPathComponent("Alpha/Beta/Gamma", isDirectory: true)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 120),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 1040, height: 28))
        window.contentView?.addSubview(statusBar)
        statusBar.setSidebarVisible(false)

        let pane = PaneState(currentURL: deep)
        statusBar.update(pane: pane, statusText: "", activeTasks: 0, totalTasks: 0)

        for width in [CGFloat(580), CGFloat(756), CGFloat(1040)] {
            statusBar.frame = NSRect(x: 0, y: 0, width: width, height: 28)
            statusBar.layoutSubtreeIfNeeded()

            let searchBtn = statusBar.searchTriggerButtonForTesting
            let pathBar = statusBar.pathBarViewForTesting
            #expect(!searchBtn.isHidden)
            #expect(!pathBar.isHidden)
            #expect(searchBtn.frame.maxX <= pathBar.frame.minX)
            #expect(!searchBtn.frame.intersects(pathBar.frame))
        }
    }

    @Test("Guardrail 5: default contrast breadcrumbs have zero unfocused border width and increased contrast applies strokeRegular")
    func guardrail5ContrastBorderDiscipline() {
        let defaultTheme = ResolvedTheme.resolve(preset: .classic, isDark: false, increasedContrast: false)
        let highContrastTheme = ResolvedTheme.resolve(preset: .classic, isDark: false, increasedContrast: true)

        let seg = BreadcrumbSegmentView(
            title: "Projects",
            url: URL(fileURLWithPath: "/tmp/Projects", isDirectory: true),
            isLast: false,
            hasSiblingMenu: true,
            style: .statusBar
        )
        let ellipsis = BreadcrumbEllipsisButton(frame: .zero, style: .statusBar)
        let pathBarSeg = BreadcrumbSegmentView(
            title: "Projects",
            url: URL(fileURLWithPath: "/tmp/Projects", isDirectory: true),
            isLast: false,
            hasSiblingMenu: true,
            style: .pathBar
        )
        let pathBarEllipsis = BreadcrumbEllipsisButton(frame: .zero, style: .pathBar)

        #expect(seg.resolvedBorderWidth(for: defaultTheme, isFocused: false) == 0)
        #expect(ellipsis.resolvedBorderWidth(for: defaultTheme, isFocused: false) == 0)
        #expect(seg.resolvedBorderWidth(for: highContrastTheme, isFocused: false) == DesignTokens.strokeRegular)
        #expect(ellipsis.resolvedBorderWidth(for: highContrastTheme, isFocused: false) == DesignTokens.strokeRegular)
        #expect(seg.resolvedBorderWidth(for: defaultTheme, isFocused: true) > 0)

        #expect(pathBarSeg.resolvedBorderWidth(for: defaultTheme, isFocused: false) == 0)
        #expect(pathBarEllipsis.resolvedBorderWidth(for: defaultTheme, isFocused: false) == 0)
        #expect(pathBarSeg.resolvedBorderWidth(for: highContrastTheme, isFocused: false) == DesignTokens.strokeRegular)
        #expect(pathBarEllipsis.resolvedBorderWidth(for: highContrastTheme, isFocused: false) == DesignTokens.strokeRegular)
        #expect(pathBarSeg.resolvedBorderWidth(for: defaultTheme, isFocused: true) > 0)
        #expect(pathBarSeg.focusRingCornerRadius == DesignTokens.radiusMicro)
        #expect(pathBarEllipsis.focusRingCornerRadius == DesignTokens.radiusMicro)

        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: UUID(), remoteID: "folder-1")
        let pathBarCloudSeg = BreadcrumbSegmentView(title: "Drive", url: cloudURL, isLast: false, style: .pathBar)
        #expect(pathBarCloudSeg.canAcceptFileDrops)
    }

    @Test("VoiceOver accessibilityChildren exposes ellipsis, visible segments, and edit trigger")
    func accessibilityChildrenExposeBreadcrumbsAndEditTrigger() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        var deep = root
        for part in ["One", "Two", "Three", "Four", "Five", "Six"] {
            deep = deep.appendingPathComponent(part, isDirectory: true)
        }
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)

        let (_, pathBar) = makeHostedPathBar(width: 360)
        pathBar.configure(
            with: PanePathDisplayInfo(
                url: deep,
                displayPath: deep.path,
                editablePath: deep.path,
                locationSymbol: "folder.fill"
            )
        )
        pathBar.layoutSubtreeIfNeeded()

        let children = pathBar.accessibilityChildren() ?? []
        let hasEllipsis = children.contains { ($0 as? BreadcrumbEllipsisButton) != nil }
        let segmentCount = children.compactMap { $0 as? BreadcrumbSegmentView }.count
        let hasEditTrigger = children.contains { element in
            guard let acc = element as? NSAccessibilityElement else { return false }
            return acc.accessibilityRole() == .button
        }

        #expect(hasEllipsis)
        #expect(segmentCount >= 1)
        #expect(hasEditTrigger)
    }
}
