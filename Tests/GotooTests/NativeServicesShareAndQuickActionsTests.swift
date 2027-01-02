import AppKit
import Foundation
import PDFKit
import Testing

@testable import GotooCore

@Suite("Native Services, Share, and Unified Quick Actions Tests")
struct NativeServicesShareAndQuickActionsTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-quick-actions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTestPNG(at url: URL, width: Int = 24, height: Int = 16) throws {
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        else {
            Issue.record("Failed to allocate NSBitmapImageRep")
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    @MainActor
    @Test("AppDelegate adds Services submenu to Gotoo app menu and wires NSApplication.shared.servicesMenu")
    func appDelegateWiresServicesMenu() throws {
        let delegate = AppDelegate()
        let mainMenu = delegate.buildMainMenuForTesting()
        let appMenu = try #require(mainMenu.items.first?.submenu)
        let servicesTitle = GotooL10n.text("menu.app.services", defaultValue: "Services")
        let servicesItem = try #require(appMenu.items.first { $0.title == servicesTitle })
        let servicesSubmenu = try #require(servicesItem.submenu)

        #expect(NSApplication.shared.servicesMenu === servicesSubmenu)
    }

    @MainActor
    @Test("MainWindowController implements NSServicesMenuRequestor for local selections and rejects remote/archive/cloudOnly")
    func mainWindowControllerServicesRequestor() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("alpha.txt")
        let fileB = dir.appendingPathComponent("beta.txt")
        try Data("alpha".utf8).write(to: fileA)
        try Data("beta".utf8).write(to: fileB)

        let localEntryA = FileService.makeEntry(for: fileA)
        let localEntryB = FileService.makeEntry(for: fileB)
        let remoteEntry = FileEntry(url: URL(string: "sftp://example.com/tmp/remote.txt")!, name: "remote.txt", isDirectory: false, isRemote: true)
        let cloudOnlyEntry = FileEntry(
            url: fileA,
            name: "cloud.txt",
            isDirectory: false,
            cloudSyncState: .cloudOnly
        )
        let archiveEntry = FileEntry(
            url: ArchiveLocationURL.make(archiveURL: dir.appendingPathComponent("box.zip"), internalPath: "inside.txt"),
            name: "inside.txt",
            isDirectory: false
        )

        let state = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            monitorVolumes: false
        )
        defer { state.detachFromSharedParent() }

        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        let tab = state.addTab(url: dir, layout: .single, activate: true)
        let pane = try #require(tab.panes.first)

        // Empty selection -> nil requestor
        state.updatePane(id: pane.id) {
            $0.entries = []
            $0.selection = []
            $0.resolvedSelectedEntries = []
        }
        #expect(controller.validRequestor(forSendType: .fileURL, returnType: nil) == nil)
        #expect(controller.validRequestor(forSendType: .string, returnType: nil) == nil)

        // Non-local selections -> nil requestor
        for nonLocal in [[remoteEntry], [cloudOnlyEntry], [archiveEntry]] {
            state.updatePane(id: pane.id) {
                $0.entries = nonLocal
                $0.selection = Set(nonLocal.map(\.url))
                $0.resolvedSelectedEntries = []
            }
            #expect(controller.validRequestor(forSendType: .fileURL, returnType: nil) == nil)
            #expect(controller.validRequestor(forSendType: .string, returnType: nil) == nil)
        }

        // Local selection -> returns self for .fileURL / .string with nil returnType
        state.updatePane(id: pane.id) {
            $0.entries = [localEntryA, localEntryB]
            $0.selection = [localEntryA.url, localEntryB.url]
            $0.resolvedSelectedEntries = []
        }
        #expect((controller.validRequestor(forSendType: .fileURL, returnType: nil) as? MainWindowController) === controller)
        #expect((controller.validRequestor(forSendType: .string, returnType: nil) as? MainWindowController) === controller)
        #expect(controller.validRequestor(forSendType: .fileURL, returnType: .string) == nil)

        // Write .fileURL to unique pasteboard
        let filePB = NSPasteboard.withUniqueName()
        defer { filePB.releaseGlobally() }
        #expect(controller.writeSelection(to: filePB, types: [.fileURL]) == true)
        let readURLs = (filePB.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
        #expect(readURLs.map(\.standardizedFileURL) == [fileA.standardizedFileURL, fileB.standardizedFileURL])

        // Write .string to unique pasteboard
        let stringPB = NSPasteboard.withUniqueName()
        defer { stringPB.releaseGlobally() }
        #expect(controller.writeSelection(to: stringPB, types: [.string]) == true)
        let writtenString = stringPB.string(forType: .string) ?? ""
        #expect(writtenString.contains(fileA.path))
        #expect(writtenString.contains(fileB.path))
    }

    @MainActor
    @Test("FileContextMenu promotes Share and exposes top-level Quick Actions for local files only")
    func fileContextMenuShareAndQuickActions() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let imgURL = dir.appendingPathComponent("sample.png")
        try makeTestPNG(at: imgURL)
        let imgEntry = FileService.makeEntry(for: imgURL)

        let remoteEntry = FileEntry(url: URL(string: "sftp://example.com/tmp/a.png")!, name: "a.png", isDirectory: false, isRemote: true)
        let archiveURL = dir.appendingPathComponent("demo.zip")
        let archiveMember = FileEntry(
            url: ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: "a.png"),
            name: "a.png",
            isDirectory: false
        )
        let cloudOnlyEntry = FileEntry(url: imgURL, name: "cloud.png", isDirectory: false, cloudSyncState: .cloudOnly)

        let shareTitle = GotooL10n.text("contextMenu.share", defaultValue: "Share…")
        let quickActionsTitle = GotooL10n.text("contextMenu.quickActions", defaultValue: "Quick Actions")
        let moreActionsTitle = GotooL10n.text("contextMenu.moreActions", defaultValue: "More Actions")

        let customWorkflow = QuickActionDescriptor(
            id: "automator.mock",
            title: "Optimize PNG",
            symbolName: "gearshape.2",
            kind: .automatorWorkflow(dir.appendingPathComponent("Optimize.workflow")),
            category: .automator
        )
        let customShortcut = QuickActionDescriptor(
            id: "shortcut.mock",
            title: "Upload Asset",
            symbolName: "square.2.layers.3d",
            kind: .shortcut("Upload Asset"),
            category: .shortcut
        )

        let menuBuilder = FileContextMenu()
        menuBuilder.quickActionsProvider = { entries in
            QuickActionsService.shared.builtInActions(for: entries) + [customWorkflow, customShortcut]
        }

        // Local image -> top-level Share… and Quick Actions (not in More Actions)
        let localMenu = menuBuilder.buildMenu(for: [imgEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        let topTitles = localMenu.items.map(\.title)
        #expect(topTitles.contains(shareTitle))
        #expect(topTitles.contains(quickActionsTitle))

        let shareItem = try #require(localMenu.items.first { $0.title == shareTitle })
        #expect(shareItem.isEnabled == true)

        let qaSubmenu = try #require(localMenu.items.first { $0.title == quickActionsTitle }?.submenu)
        let qaTitles = qaSubmenu.items.map(\.title)
        #expect(qaTitles.contains(ImageTransform.rotateLeft90.localizedTitle))
        #expect(qaTitles.contains(GotooL10n.text("quickActions.createPDF", defaultValue: "Create PDF")))
        #expect(qaTitles.contains("Optimize PNG"))
        #expect(qaTitles.contains("Upload Asset"))

        if let moreSub = localMenu.items.first(where: { $0.title == moreActionsTitle })?.submenu {
            #expect(!moreSub.items.map(\.title).contains(shareTitle))
        }

        // Remote selection -> omits Share… and Quick Actions
        let remoteMenu = menuBuilder.buildMenu(
            for: [remoteEntry],
            directory: URL(string: "sftp://example.com/tmp")!,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true
        )
        #expect(!remoteMenu.items.map(\.title).contains(shareTitle))
        #expect(!remoteMenu.items.map(\.title).contains(quickActionsTitle))

        // Archive selection -> omits Share… and Quick Actions
        let archiveMenu = menuBuilder.buildMenu(
            for: [archiveMember],
            directory: ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: ""),
            hasClipboard: false,
            hasOtherPane: false,
            isArchiveDirectory: true
        )
        #expect(!archiveMenu.items.map(\.title).contains(shareTitle))
        #expect(!archiveMenu.items.map(\.title).contains(quickActionsTitle))

        // Cloud-only entry -> Share disabled, Quick Actions omitted
        let cloudOnlyMenu = menuBuilder.buildMenu(for: [cloudOnlyEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        let cloudShareItem = try #require(cloudOnlyMenu.items.first { $0.title == shareTitle })
        #expect(cloudShareItem.isEnabled == false)
        #expect(!cloudOnlyMenu.items.map(\.title).contains(quickActionsTitle))
    }

    @MainActor
    @Test("ToolbarView Share button participates in responsive tiers, overflow menu, and selection state")
    func toolbarShareButtonTiersAndOverflow() throws {
        let pane = PaneState(currentURL: FileManager.default.homeDirectoryForCurrentUser, viewMode: .list)
        let tab = WindowTab(layout: .single, panes: [pane])

        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: DesignTokens.titleToolbarHeight))
        toolbar.sync(
            pane: pane,
            tab: tab,
            sidebarVisible: true,
            previewVisible: true,
            stashVisible: false,
            stashCount: 0,
            canShareSelection: false
        )
        toolbar.layoutSubtreeIfNeeded()

        #expect(toolbar.shareButtonForTesting.symbolName == "square.and.arrow.up")
        #expect(toolbar.shareButtonForTesting.isHidden == false)
        #expect(toolbar.shareButtonForTesting.isEnabled == false)

        var invokedAnchor: NSView?
        toolbar.onShare = { anchor in invokedAnchor = anchor }
        toolbar.setCanShareSelection(true)
        #expect(toolbar.shareButtonForTesting.isEnabled == true)
        toolbar.shareButtonForTesting.onClick?()
        #expect(invokedAnchor === toolbar.shareButtonForTesting)

        // Narrow Tier 3 collapses shareBtn into overflow menu
        toolbar.frame = NSRect(x: 0, y: 0, width: 320, height: DesignTokens.titleToolbarHeight)
        toolbar.layoutSubtreeIfNeeded()
        #expect(toolbar.shareButtonForTesting.isHidden == true)
        #expect(toolbar.overflowButtonForTesting.isHidden == false)

        toolbar.clickTriggerForTesting(.overflow)
        let overflowItems = toolbar.hoverMenuItemsForTesting()
        let overflowShare = try #require(overflowItems.first { $0.id == "overflow-share" })
        #expect(overflowShare.isEnabled == true)
        #expect(overflowShare.symbol == "square.and.arrow.up")
        toolbar.dismissHoverMenus()
    }

    @MainActor
    @Test("PreviewPanelView exposes Share and Quick Actions buttons and switches all 4 actionBar buttons to icon-only below 246pt")
    func previewPanelShareQuickActionsAndCompactMode() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: fileURL)
        let localEntry = FileService.makeEntry(for: fileURL)
        let remoteEntry = FileEntry(url: URL(string: "sftp://example.com/tmp/note.txt")!, name: "note.txt", isDirectory: false, isRemote: true)

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 520))
        preview.disableLiveQuickLookView = true
        preview.layoutSubtreeIfNeeded()

        // Wide mode -> not compact
        #expect(preview.isCompactInspectorMode == false)
        #expect(preview.isActionBarCompactIconOnly == false)

        // Empty selection -> disabled
        preview.setEntries([], force: true)
        #expect(preview.shareButtonForTesting.isEnabled == false)
        #expect(preview.quickActionsButtonForTesting.isEnabled == false)

        // Local selection -> enabled
        preview.setEntries([localEntry], force: true)
        #expect(preview.shareButtonForTesting.isEnabled == true)
        #expect(preview.quickActionsButtonForTesting.isEnabled == true)

        // Remote selection -> disabled
        preview.setEntries([remoteEntry], force: true)
        #expect(preview.shareButtonForTesting.isEnabled == false)
        #expect(preview.quickActionsButtonForTesting.isEnabled == false)

        // Narrow below 246pt -> all 4 buttons switch to icon-only with tooltips
        preview.frame = NSRect(x: 0, y: 0, width: 220, height: 520)
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isCompactInspectorMode == true)
        #expect(preview.isActionBarCompactIconOnly == true)
        #expect(preview.shareButtonForTesting.compactIconOnly == true)
        #expect(preview.quickActionsButtonForTesting.compactIconOnly == true)
        #expect(preview.hashButtonForTesting.compactIconOnly == true)
        #expect(preview.similarButtonForTesting.compactIconOnly == true)
        #expect(!(preview.shareButtonForTesting.toolTip ?? "").isEmpty)
        #expect(!(preview.quickActionsButtonForTesting.toolTip ?? "").isEmpty)
    }

    @Test("QuickActionsService discovers Automator workflows, parses Shortcuts, creates local PDFs, and runs commands off-main-actor")
    func quickActionsServiceDiscoveryPDFAndExecution() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let servicesDir = dir.appendingPathComponent("Services", isDirectory: true)
        let workflowDir = servicesDir.appendingPathComponent("Compress Images.workflow", isDirectory: true)
        let contentsDir = workflowDir.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        try Data("<plist/>".utf8).write(to: contentsDir.appendingPathComponent("document.wflow"))

        let imgURL = dir.appendingPathComponent("photo.png")
        try makeTestPNG(at: imgURL, width: 32, height: 20)
        let imgEntry = FileService.makeEntry(for: imgURL)

        let lock = NSLock()
        nonisolated(unsafe) var recordedCalls: [(exec: String, args: [String], stdin: String?)] = []

        let service = QuickActionsService(
            serviceDirectories: [servicesDir],
            automatorPath: "/mock/automator",
            shortcutsPath: "/mock/shortcuts",
            cacheTTL: 60,
            commandRunner: { exec, args, stdin in
                lock.withLock {
                    recordedCalls.append((exec, args, stdin))
                }
                if exec == "/mock/shortcuts", args == ["list"] {
                    return QuickActionProcessOutput(exitCode: 0, stdout: "Resize Photo\nConvert Audio\n")
                }
                if exec == "/mock/automator" {
                    return QuickActionProcessOutput(exitCode: 0)
                }
                if exec == "/mock/shortcuts", args.first == "run", args.contains("Failing Shortcut") {
                    return QuickActionProcessOutput(exitCode: 1, stderr: "Shortcut permission denied")
                }
                return QuickActionProcessOutput(exitCode: 0)
            }
        )

        service.refreshExternalActionsNow(force: true)

        let actions = service.availableActions(for: [imgEntry])
        #expect(actions.contains { $0.kind == .imageTransform(.rotateLeft90) })
        #expect(actions.contains { $0.kind == .createPDF })
        #expect(actions.contains { $0.title == "Compress Images" && $0.category == .automator })
        #expect(actions.contains { $0.title == "Resize Photo" && $0.category == .shortcut })

        // Local PDF creation
        let createPDFAction = try #require(actions.first { $0.kind == .createPDF })
        let pdfResult = await service.execute(createPDFAction, on: [imgURL])
        #expect(pdfResult.succeeded == true)
        let createdPDFURL = try #require(pdfResult.outputURLs.first)
        #expect(FileManager.default.fileExists(atPath: createdPDFURL.path))
        let doc = try #require(PDFDocument(url: createdPDFURL))
        #expect(doc.pageCount == 1)

        // Automator workflow execution
        let workflowAction = try #require(actions.first { $0.category == .automator })
        let wfResult = await service.execute(workflowAction, on: [imgURL])
        #expect(wfResult.succeeded == true)
        #expect(wfResult.affectedDirectories.contains(dir.standardizedFileURL))

        // Failing Shortcut surfaces clear error
        let failingShortcut = QuickActionDescriptor(
            id: "shortcut.fail",
            title: "Failing Shortcut",
            symbolName: "square.2.layers.3d",
            kind: .shortcut("Failing Shortcut"),
            category: .shortcut
        )
        let failResult = await service.execute(failingShortcut, on: [imgURL])
        #expect(failResult.succeeded == false)
        #expect(failResult.message.contains("Shortcut permission denied"))

        let calls = lock.withLock { recordedCalls }
        #expect(
            calls.contains {
                $0.exec == "/mock/automator"
                    && $0.args.count == 3
                    && $0.args[0] == "-i"
                    && $0.args[1] == "-"
                    && URL(fileURLWithPath: $0.args[2]).standardizedFileURL == workflowDir.standardizedFileURL
                    && ($0.stdin?.contains(imgURL.path) == true)
            }
        )
        #expect(calls.contains { $0.exec == "/mock/shortcuts" && $0.args == ["run", "Failing Shortcut", "-i", imgURL.path] })
    }

    @Test("QuickActionsService.airDropEligibleURLs excludes remote, archive, cloudOnly, and downloading entries")
    func airDropEligibilityFiltering() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let localURL = dir.appendingPathComponent("report.pdf")
        try Data("pdf".utf8).write(to: localURL)
        let localEntry = FileService.makeEntry(for: localURL)
        let materializedEntry = FileEntry(
            url: localURL,
            name: "materialized.pdf",
            isDirectory: false,
            cloudSyncState: .materialized
        )
        let downloadingEntry = FileEntry(
            url: localURL,
            name: "downloading.pdf",
            isDirectory: false,
            cloudSyncState: .downloading(0.45)
        )
        let cloudOnlyEntry = FileEntry(
            url: localURL,
            name: "cloud.pdf",
            isDirectory: false,
            cloudSyncState: .cloudOnly
        )
        let remoteEntry = FileEntry(
            url: URL(string: "sftp://example.com/tmp/remote.pdf")!,
            name: "remote.pdf",
            isDirectory: false,
            isRemote: true
        )
        let archiveEntry = FileEntry(
            url: ArchiveLocationURL.make(archiveURL: dir.appendingPathComponent("pack.zip"), internalPath: "inside.pdf"),
            name: "inside.pdf",
            isDirectory: false
        )

        #expect(QuickActionsService.isAirDropEligibleEntry(localEntry) == true)
        #expect(QuickActionsService.isAirDropEligibleEntry(materializedEntry) == true)
        #expect(QuickActionsService.isAirDropEligibleEntry(downloadingEntry) == false)
        #expect(QuickActionsService.isAirDropEligibleEntry(cloudOnlyEntry) == false)
        #expect(QuickActionsService.isAirDropEligibleEntry(remoteEntry) == false)
        #expect(QuickActionsService.isAirDropEligibleEntry(archiveEntry) == false)

        let filtered = QuickActionsService.airDropEligibleURLs(from: [
            localEntry,
            downloadingEntry,
            cloudOnlyEntry,
            remoteEntry,
            archiveEntry,
        ])
        #expect(filtered == [localURL])
        #expect(QuickActionsService.airDropEligibleURLs(from: [downloadingEntry]).isEmpty)
        #expect(QuickActionsService.airDropEligibleURLs(from: [cloudOnlyEntry]).isEmpty)
        #expect(QuickActionsService.airDropEligibleURLs(from: []).isEmpty)
    }

    @MainActor
    @Test("ShortcutRegistry registers .airDrop as Shift-Command-R without conflicts and AppDelegate wires File menu")
    func airDropShortcutAndFileMenuRegistration() throws {
        let descriptor = ShortcutRegistry.descriptor(for: .airDrop)
        let expectedBinding = KeyBinding(key: "r", modifiers: [.command, .shift])

        #expect(ShortcutRegistry.allDescriptors.count == ShortcutActionID.allCases.count)
        #expect(descriptor.defaultBinding == expectedBinding)
        #expect(ShortcutRegistry.findConflict(for: expectedBinding, excluding: .airDrop, preset: .gotooDefault, custom: [:]) == nil)
        #expect(ShortcutRegistry.findConflict(for: expectedBinding, excluding: .airDrop, preset: .finderCompatible, custom: [:]) == nil)

        let delegate = AppDelegate()
        let mainMenu = delegate.buildMainMenuForTesting()
        let fileTitle = GotooL10n.text("menu.file", defaultValue: "File")
        let fileMenu = try #require(mainMenu.items.first { $0.submenu?.title == fileTitle }?.submenu)
        let airDropTitle = GotooL10n.text("menu.file.airDrop", defaultValue: "AirDrop…")
        let airDropItem = try #require(fileMenu.items.first { $0.title == airDropTitle })
        #expect(airDropItem.keyEquivalent == "r")
        #expect(airDropItem.keyEquivalentModifierMask == [.command, .shift])
    }

    @MainActor
    @Test("FileContextMenu exposes AirDrop… beside Share… and disables it for cloudOnly and downloading entries")
    func fileContextMenuAirDropEnablement() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("deck.key")
        try Data("deck".utf8).write(to: fileURL)
        let localEntry = FileService.makeEntry(for: fileURL)
        let downloadingEntry = FileEntry(url: fileURL, name: "deck.key", isDirectory: false, cloudSyncState: .downloading(0.5))
        let cloudOnlyEntry = FileEntry(url: fileURL, name: "deck.key", isDirectory: false, cloudSyncState: .cloudOnly)
        let remoteEntry = FileEntry(url: URL(string: "sftp://example.com/tmp/deck.key")!, name: "deck.key", isDirectory: false, isRemote: true)
        let archiveURL = dir.appendingPathComponent("deck.zip")
        let archiveMember = FileEntry(
            url: ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: "deck.key"),
            name: "deck.key",
            isDirectory: false
        )

        let airDropTitle = GotooL10n.text("contextMenu.airDrop", defaultValue: "AirDrop…")
        let menuBuilder = FileContextMenu()

        let localMenu = menuBuilder.buildMenu(for: [localEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        let localAirDropItem = try #require(localMenu.items.first { $0.title == airDropTitle })
        #expect(localAirDropItem.isEnabled == true)
        #expect(localAirDropItem.keyEquivalent == "r")
        #expect(localAirDropItem.keyEquivalentModifierMask == [.command, .shift])

        let downloadingMenu = menuBuilder.buildMenu(for: [downloadingEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        let downloadingAirDropItem = try #require(downloadingMenu.items.first { $0.title == airDropTitle })
        #expect(downloadingAirDropItem.isEnabled == false)

        let cloudOnlyMenu = menuBuilder.buildMenu(for: [cloudOnlyEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        let cloudOnlyAirDropItem = try #require(cloudOnlyMenu.items.first { $0.title == airDropTitle })
        #expect(cloudOnlyAirDropItem.isEnabled == false)

        let remoteMenu = menuBuilder.buildMenu(
            for: [remoteEntry],
            directory: URL(string: "sftp://example.com/tmp")!,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true
        )
        #expect(!remoteMenu.items.map(\.title).contains(airDropTitle))

        let archiveMenu = menuBuilder.buildMenu(
            for: [archiveMember],
            directory: ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: ""),
            hasClipboard: false,
            hasOtherPane: false,
            isArchiveDirectory: true
        )
        #expect(!archiveMenu.items.map(\.title).contains(airDropTitle))
    }
}
