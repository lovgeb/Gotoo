import AppIntents
import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Menu Bar Popover & Native AppIntents Tests", .serialized)
struct MenuBarPopoverAndAppIntentsTests {

    private func makeTempDir(_ prefix: String = "gotoo-menubar-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cleanup(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private func writeFile(_ url: URL, contents: String = "hello", modifiedAt date: Date) throws {
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    // MARK: - 1. Latest Downloads Filtering

    @Test("recentDownloads returns up to 5 newest completed files and excludes hidden, directories, and transient downloads")
    func recentDownloadsFilteringAndOrdering() throws {
        let dir = try makeTempDir("gotoo-downloads")
        defer { cleanup(dir) }

        let now = Date()

        // Create 7 completed files with distinct modification timestamps
        for idx in 1...7 {
            let fileURL = dir.appendingPathComponent("report-\(idx).pdf")
            try writeFile(fileURL, modifiedAt: now.addingTimeInterval(TimeInterval(-idx * 60)))
        }

        // Hidden file
        try writeFile(dir.appendingPathComponent(".DS_Store"), modifiedAt: now.addingTimeInterval(10))
        // Subdirectory
        let subDir = dir.appendingPathComponent("ArchiveFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(20)], ofItemAtPath: subDir.path)
        // Transient active downloads
        try writeFile(dir.appendingPathComponent("installer.dmg.download"), modifiedAt: now.addingTimeInterval(30))
        try writeFile(dir.appendingPathComponent("video.mp4.crdownload"), modifiedAt: now.addingTimeInterval(40))
        try writeFile(dir.appendingPathComponent("archive.zip.part"), modifiedAt: now.addingTimeInterval(50))
        // Completed-looking file that has an active .part companion
        try writeFile(dir.appendingPathComponent("ubuntu.iso"), modifiedAt: now.addingTimeInterval(60))
        try writeFile(dir.appendingPathComponent("ubuntu.iso.part"), modifiedAt: now.addingTimeInterval(60))

        let results = MenuBarPopoverService.recentDownloads(in: dir, limit: 5)
        #expect(results.count == 5)
        #expect(results.map(\.name) == ["report-1.pdf", "report-2.pdf", "report-3.pdf", "report-4.pdf", "report-5.pdf"])
        #expect(AutoStashService.transientExtensions.contains("download"))
        #expect(AutoStashService.transientExtensions.contains("crdownload"))
        #expect(AutoStashService.transientExtensions.contains("part"))
    }

    // MARK: - 2. Quick Access Cap & Ordering

    @Test("quickAccessSnapshot enforces 6 pinned folders, 2 deduplicated recent folders, 4 pinned workspaces, and folder reordering")
    func quickAccessCapsAndReordering() {
        var settings = UserSettings()
        let folderPaths = (1...8).map { "/tmp/gotoo-qa-folder-\($0)" }
        settings.addMenuBarQuickAccessFolders(folderPaths)
        #expect(settings.menuBarQuickAccessFolders.count == 6)
        #expect(settings.menuBarQuickAccessFolders.first == "/tmp/gotoo-qa-folder-1")
        #expect(settings.menuBarQuickAccessFolders.last == "/tmp/gotoo-qa-folder-6")

        // Reorder folder 0 -> index 2
        settings.moveMenuBarQuickAccessFolder(from: 0, to: 2)
        #expect(settings.menuBarQuickAccessFolders[0] == "/tmp/gotoo-qa-folder-2")
        #expect(settings.menuBarQuickAccessFolders[2] == "/tmp/gotoo-qa-folder-1")

        // Recent locations include duplicates of pinned folders plus 3 distinct recent folders
        settings.recentLocations = [
            "/tmp/gotoo-qa-folder-2",
            "/tmp/gotoo-recent-a",
            "/tmp/gotoo-qa-folder-3",
            "/tmp/gotoo-recent-b",
            "/tmp/gotoo-recent-c",
        ]

        // Create 5 workspaces and attempt to pin all 5 -> capped at 4
        let workspaces = (1...5).map { idx in
            SavedWorkspace(name: "Workspace \(idx)", tabs: [SavedWorkspaceTab(layout: .single, panePaths: ["/tmp"])])
        }
        settings.workspaces = workspaces
        for ws in workspaces {
            settings.setMenuBarWorkspacePinned(ws.id, pinned: true)
        }
        #expect(settings.menuBarPinnedWorkspaceIDs.count == 4)

        let snapshot = MenuBarPopoverService.quickAccessSnapshot(from: settings)
        #expect(snapshot.pinnedFolders.count == 6)
        #expect(snapshot.pinnedFolders.map(\.name).prefix(3) == ["gotoo-qa-folder-2", "gotoo-qa-folder-3", "gotoo-qa-folder-1"])
        #expect(snapshot.recentFolders.count == 2)
        #expect(snapshot.recentFolders.map(\.name) == ["gotoo-recent-a", "gotoo-recent-b"])
        #expect(snapshot.workspaces.count == 4)
        #expect(snapshot.workspaces.map(\.name) == ["Workspace 1", "Workspace 2", "Workspace 3", "Workspace 4"])

        // Unpin one workspace and pin the 5th
        settings.setMenuBarWorkspacePinned(workspaces[0].id, pinned: false)
        settings.setMenuBarWorkspacePinned(workspaces[4].id, pinned: true)
        let updatedSnapshot = MenuBarPopoverService.quickAccessSnapshot(from: settings)
        #expect(updatedSnapshot.workspaces.map(\.name) == ["Workspace 2", "Workspace 3", "Workspace 4", "Workspace 5"])
    }

    // MARK: - 3. Stash Drop-and-Undo State Transitions

    @MainActor
    @Test("Dropping files onto menu bar stages completed files without moving on disk and Undo removes only the dropped batch")
    func stashDropAndUndoTransitions() throws {
        let dir = try makeTempDir("gotoo-drop-stash")
        defer { cleanup(dir) }

        let now = Date()
        let existingFile = dir.appendingPathComponent("preexisting.txt")
        let droppedA = dir.appendingPathComponent("invoice.pdf")
        let droppedB = dir.appendingPathComponent("diagram.png")
        let incomplete = dir.appendingPathComponent("partial.crdownload")
        try writeFile(existingFile, contents: "keep", modifiedAt: now)
        try writeFile(droppedA, contents: "pdf", modifiedAt: now)
        try writeFile(droppedB, contents: "png", modifiedAt: now)
        try writeFile(incomplete, contents: "tmp", modifiedAt: now)

        let state = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: UserSettings()
        )
        let preEntry = FileService.makeEntry(for: existingFile)
        state.addToStash([preEntry], origin: .manual, silent: true)
        #expect(state.stashItems.count == 1)

        let banner = MenuBarPopoverService.stageDroppedURLs(
            [droppedA, droppedB, incomplete],
            into: state
        )
        let resolvedBanner = try #require(banner)
        #expect(resolvedBanner.stagedCount == 2)
        #expect(resolvedBanner.skippedIncompleteCount == 1)
        #expect(resolvedBanner.addedEntryIDs.count == 2)
        #expect(state.stashItems.count == 3)

        // Files must remain untouched at their original disk locations
        #expect(FileManager.default.fileExists(atPath: droppedA.path))
        #expect(FileManager.default.fileExists(atPath: droppedB.path))
        #expect(FileManager.default.fileExists(atPath: incomplete.path))

        // Undo removes only the newly dropped batch and keeps preexisting stash items intact
        MenuBarPopoverService.undoDropBanner(resolvedBanner, in: state)
        #expect(state.stashItems.count == 1)
        #expect(state.stashItems.first?.id == preEntry.id)
    }

    // MARK: - 4. SettingsStore Round-Trip Persistence

    @Test("SettingsStore persists menuBarEnabled, menuBarQuickAccessFolders, and menuBarPinnedWorkspaceIDs")
    func settingsStoreMenuBarRoundTrip() throws {
        let dir = try makeTempDir("gotoo-settings-menubar")
        defer { cleanup(dir) }
        let settingsURL = dir.appendingPathComponent("settings.json")

        // Legacy empty JSON defaults to opt-in disabled
        let legacy = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        #expect(legacy.menuBarEnabled == false)
        #expect(legacy.menuBarQuickAccessFolders.isEmpty)
        #expect(legacy.menuBarPinnedWorkspaceIDs.isEmpty)

        let wsID1 = UUID()
        let wsID2 = UUID()
        var custom = UserSettings()
        custom.menuBarEnabled = true
        custom.addMenuBarQuickAccessFolders(["/tmp/alpha", "/tmp/beta"])
        custom.setMenuBarWorkspacePinned(wsID1, pinned: true)
        custom.setMenuBarWorkspacePinned(wsID2, pinned: true)

        SettingsStore.save(custom, to: settingsURL)
        let loaded = SettingsStore.load(from: settingsURL)
        #expect(loaded.menuBarEnabled == true)
        #expect(loaded.menuBarQuickAccessFolders == ["/tmp/alpha", "/tmp/beta"])
        #expect(loaded.menuBarPinnedWorkspaceIDs == [wsID1, wsID2])
    }

    // MARK: - 5. MenuBarStatusController Immediate Toggle

    @MainActor
    @Test("MenuBarStatusController attaches and removes NSStatusItem immediately when toggled")
    func statusControllerImmediateToggle() {
        _ = NSApplication.shared
        let controller = MenuBarStatusController(appState: .shared)
        defer { controller.teardown() }

        #expect(controller.isStatusItemAttached == false)
        controller.setEnabled(true)
        #expect(controller.isStatusItemAttached == true)
        controller.setEnabled(false)
        #expect(controller.isStatusItemAttached == false)
    }

    // MARK: - 6. AppIntents Entity Resolution & Non-Destructive Actions

    @Test("WorkspaceAppEntityQuery resolves SavedWorkspace entities by ID, search string, and suggestions")
    func appIntentsWorkspaceEntityQuery() async throws {
        let wsDesign = SavedWorkspace(
            name: "Design Assets",
            tabs: [SavedWorkspaceTab(layout: .single, panePaths: ["/tmp"])],
            iconName: "photo.on.rectangle.angled"
        )
        let wsRelease = SavedWorkspace(
            name: "Release Engineering",
            tabs: [
                SavedWorkspaceTab(layout: .vertical, panePaths: ["/tmp", "/tmp"]),
                SavedWorkspaceTab(layout: .single, panePaths: ["/tmp"]),
            ],
            iconName: "hammer.fill"
        )

        await MainActor.run {
            GotooIntentRouter.shared.workspacesProvider = { [wsDesign, wsRelease] }
        }
        defer {
            Task { @MainActor in
                GotooIntentRouter.shared.resetToDefaults()
            }
        }

        let query = WorkspaceAppEntityQuery()
        let suggested = try await query.suggestedEntities()
        #expect(suggested.count == 2)
        #expect(suggested.map(\.name) == ["Design Assets", "Release Engineering"])
        #expect(suggested[1].tabCount == 2)

        let byID = try await query.entities(for: [wsRelease.id])
        #expect(byID.count == 1)
        #expect(byID.first?.id == wsRelease.id)

        let matched = try await query.entities(matching: "design")
        #expect(matched.count == 1)
        #expect(matched.first?.id == wsDesign.id)
    }

    @Test("All five AppIntents execute non-destructively and GotooAppShortcutsProvider registers all 5 shortcuts")
    func appIntentsNonDestructiveExecution() async throws {
        let dir = try makeTempDir("gotoo-intents")
        defer { cleanup(dir) }

        let fileURL = dir.appendingPathComponent("notes.md")
        try writeFile(fileURL, contents: "# Notes", modifiedAt: Date())

        let targetWS = SavedWorkspace(
            name: "Morning Routine",
            tabs: [SavedWorkspaceTab(layout: .single, panePaths: [dir.path])]
        )
        let isolatedState = await MainActor.run {
            AppState(settingsURL: dir.appendingPathComponent("settings.json"), initialSettings: UserSettings())
        }

        final class CapturedEvents: @unchecked Sendable {
            var openedWorkspaceID: UUID?
            var openedFolderURL: URL?
            var createdWorkspaceName: String?
            var dedupeFolderURL: URL?
        }
        let captured = CapturedEvents()

        await MainActor.run {
            GotooIntentRouter.shared.workspacesProvider = { [targetWS] }
            GotooIntentRouter.shared.openWorkspaceHandler = { id in
                captured.openedWorkspaceID = id
                return id == targetWS.id ? targetWS : nil
            }
            GotooIntentRouter.shared.openFolderHandler = { url in
                captured.openedFolderURL = url
            }
            GotooIntentRouter.shared.newWorkspaceHandler = { name in
                captured.createdWorkspaceName = name
                return SavedWorkspace(name: name, tabs: [])
            }
            GotooIntentRouter.shared.addFilesToStashHandler = { urls in
                MenuBarPopoverService.stageDroppedURLs(urls, into: isolatedState)
            }
            GotooIntentRouter.shared.openDedupeStudioHandler = { url in
                captured.dedupeFolderURL = url
            }
        }
        defer {
            Task { @MainActor in
                GotooIntentRouter.shared.resetToDefaults()
            }
        }

        #expect(GotooAppShortcutsProvider.appShortcuts.count == 5)

        let openWS = OpenWorkspaceIntent(workspace: WorkspaceAppEntity(workspace: targetWS))
        _ = try await openWS.perform()
        #expect(captured.openedWorkspaceID == targetWS.id)

        let openFolder = OpenFolderIntent(folder: IntentFile(fileURL: dir))
        _ = try await openFolder.perform()
        #expect(captured.openedFolderURL == dir.standardizedFileURL)

        let newWS = NewWorkspaceIntent(name: "Sprint Planning")
        _ = try await newWS.perform()
        #expect(captured.createdWorkspaceName == "Sprint Planning")

        let addToStash = AddFilesToStashIntent(files: [IntentFile(fileURL: fileURL)])
        _ = try await addToStash.perform()
        let stashCount = await MainActor.run { isolatedState.stashItems.count }
        #expect(stashCount == 1)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        let openDedupe = OpenDedupeStudioIntent(folder: IntentFile(fileURL: dir))
        _ = try await openDedupe.perform()
        #expect(captured.dedupeFolderURL == dir.standardizedFileURL)

        let openDedupeDefault = OpenDedupeStudioIntent(folder: nil)
        _ = try await openDedupeDefault.perform()
        #expect(captured.dedupeFolderURL == nil)

        // Regular files must be rejected with invalidFolderURL
        await #expect(throws: GotooIntentError.invalidFolderURL) {
            _ = try await OpenFolderIntent(folder: IntentFile(fileURL: fileURL)).perform()
        }
        await #expect(throws: GotooIntentError.invalidFolderURL) {
            _ = try await OpenDedupeStudioIntent(folder: IntentFile(fileURL: fileURL)).perform()
        }
    }

    // MARK: - 7. Menu Bar Status Item & Popover Accessibility

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [(message: String, priority: NSAccessibilityPriorityLevel)] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append((message, priority))
        }
    }

    @MainActor
    private final class ManualAnnouncementScheduler: AccessibilityAnnouncementScheduling {
        private final class Token: AccessibilityScheduledWork {
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(action: @escaping @MainActor @Sendable () -> Void) {
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        private var tokens: [Token] = []

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let token = Token(action: action)
            tokens.append(token)
            return token
        }

        func flushAll() {
            let active = tokens.filter { !$0.isCancelled }
            tokens.removeAll()
            for token in active {
                token.action()
            }
        }
    }

    @MainActor
    private func makeHostWindow(contentView: NSView) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 680, height: 640),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.autorecalculatesKeyViewLoop = false
        window.contentView = contentView
        window.orderFront(nil)
        return window
    }

    @MainActor
    @Test("Status item button wires target, action, and accessibility metadata while drop overlay stays non-accessible")
    func statusItemButtonAccessibilityAndOverlay() throws {
        _ = NSApplication.shared
        let controller = MenuBarStatusController(appState: .shared)
        defer { controller.teardown() }

        controller.setEnabled(true)
        let button = try #require(controller.statusItemButtonForTesting)
        let dropView = try #require(controller.statusDropViewForTesting)

        #expect(button.target === controller)
        #expect(button.action != nil)
        #expect(button.accessibilityLabel() == GotooL10n.text("menubar.statusItem.a11yLabel", defaultValue: "Gotoo Menu Bar"))
        #expect(
            button.accessibilityHelp()
                == GotooL10n.text(
                    "menubar.statusItem.tooltip",
                    defaultValue: "Gotoo Quick Access — Click to open or drop files to stage in Stash Shelf"
                )
        )
        #expect(dropView.isAccessibilityElement() == false)
        #expect(dropView.superview === button)
    }

    @MainActor
    @Test("Popover download and quick access rows expose button role, descriptive labels, help, and accessibilityPerformPress")
    func popoverRowsAccessibilityAndPress() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-menubar-a11y-rows")
        defer { cleanup(dir) }

        let downloadURL = dir.appendingPathComponent("budget-2026.pdf")
        try writeFile(downloadURL, contents: "pdf", modifiedAt: Date().addingTimeInterval(-180))
        let pinnedDir = dir.appendingPathComponent("Projects", isDirectory: true)
        let recentDir = dir.appendingPathComponent("Screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: pinnedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: recentDir, withIntermediateDirectories: true)

        let workspace = SavedWorkspace(
            name: "Design Review",
            tabs: [
                SavedWorkspaceTab(layout: .single, panePaths: [pinnedDir.path]),
                SavedWorkspaceTab(layout: .single, panePaths: [recentDir.path]),
            ]
        )
        var settings = UserSettings()
        settings.addMenuBarQuickAccessFolders([pinnedDir.path])
        settings.recentLocations = [recentDir.path]
        settings.workspaces = [workspace]
        settings.setMenuBarWorkspacePinned(workspace.id, pinned: true)

        let state = AppState(settingsURL: dir.appendingPathComponent("settings.json"), initialSettings: settings)
        let downloadItem = MenuBarDownloadItem(url: downloadURL, date: Date().addingTimeInterval(-180))
        let popoverVC = MenuBarPopoverViewController(appState: state)
        popoverVC.downloadsProvider = { [downloadItem] }

        var openedFile: URL?
        var openedFolder: URL?
        var activatedWorkspaceID: UUID?
        popoverVC.onOpenFile = { openedFile = $0 }
        popoverVC.onOpenFolder = { openedFolder = $0 }
        popoverVC.onActivateWorkspace = { activatedWorkspaceID = $0 }

        _ = popoverVC.view
        popoverVC.reloadContent(dropBanner: nil)

        let focusables = GotooKeyViewLoop.focusableViews(in: popoverVC.view)
        let downloadRow = try #require(
            focusables.first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.download.\(downloadItem.id)") }
        )
        let pinnedRow = try #require(
            focusables.first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.pinned.\(pinnedDir.standardizedFileURL.path)") }
        )
        let recentRow = try #require(
            focusables.first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.recent.\(recentDir.standardizedFileURL.path)") }
        )
        let workspaceRow = try #require(
            focusables.first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.workspace.\(workspace.id.uuidString)") }
        )

        #expect(downloadRow.isAccessibilityElement() == true)
        #expect(downloadRow.accessibilityRole() == .button)
        let downloadLabel = try #require(downloadRow.accessibilityLabel())
        #expect(downloadLabel.contains("budget-2026.pdf"))
        #expect(downloadLabel.contains(", "))
        #expect(downloadRow.accessibilityHelp()?.isEmpty == false)

        #expect(pinnedRow.isAccessibilityElement() == true)
        #expect(pinnedRow.accessibilityRole() == .button)
        let pinnedLabel = try #require(pinnedRow.accessibilityLabel())
        #expect(pinnedLabel.contains("Projects"))
        #expect(pinnedLabel.contains(", "))
        #expect(pinnedRow.accessibilityHelp()?.isEmpty == false)

        #expect(recentRow.isAccessibilityElement() == true)
        #expect(recentRow.accessibilityRole() == .button)
        let recentLabel = try #require(recentRow.accessibilityLabel())
        #expect(recentLabel.contains("Screenshots"))
        #expect(recentLabel.contains(GotooL10n.text("menubar.quickAccess.recentBadge", defaultValue: "Recent")))

        #expect(workspaceRow.isAccessibilityElement() == true)
        #expect(workspaceRow.accessibilityRole() == .button)
        let workspaceLabel = try #require(workspaceRow.accessibilityLabel())
        #expect(workspaceLabel.contains("Design Review"))
        #expect(workspaceRow.accessibilityHelp()?.isEmpty == false)

        #expect(downloadRow.accessibilityPerformPress() == true)
        #expect(openedFile == downloadItem.url)

        #expect(pinnedRow.accessibilityPerformPress() == true)
        #expect(openedFolder == pinnedDir.standardizedFileURL)

        #expect(workspaceRow.accessibilityPerformPress() == true)
        #expect(activatedWorkspaceID == workspace.id)
    }

    @MainActor
    @Test("openStashBtn meets 24pt target height and reloadContent rebuilds key-view loop and restores or falls back focus")
    func popoverTargetSizeKeyViewLoopAndFocusRestoration() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-menubar-a11y-focus")
        defer { cleanup(dir) }

        let fileURL = dir.appendingPathComponent("notes.txt")
        try writeFile(fileURL, contents: "hello", modifiedAt: Date())
        let pinnedDir = dir.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: pinnedDir, withIntermediateDirectories: true)

        var settings = UserSettings()
        settings.addMenuBarQuickAccessFolders([pinnedDir.path])
        let state = AppState(settingsURL: dir.appendingPathComponent("settings.json"), initialSettings: settings)
        let entry = FileService.makeEntry(for: fileURL)
        state.addToStash([entry], origin: .manual, silent: true)

        let banner = MenuBarStashDropBanner(addedEntryIDs: [entry.id], stagedCount: 1, skippedIncompleteCount: 0)
        let popoverVC = MenuBarPopoverViewController(appState: state)
        popoverVC.downloadsProvider = { [] }

        let window = makeHostWindow(contentView: popoverVC.view)
        defer { window.close() }

        popoverVC.reloadContent(dropBanner: banner)

        let focusables = GotooKeyViewLoop.focusableViews(in: popoverVC.view)
        let ids = focusables.compactMap { $0.identifier?.rawValue }
        #expect(
            ids == [
                "menubar.drop.undo",
                "menubar.drop.dismiss",
                "menubar.stash.open",
                "menubar.pinned.\(pinnedDir.standardizedFileURL.path)",
                "menubar.footer.openGotoo",
                "menubar.footer.settings",
            ]
        )

        // Verify closed nextKeyView cycle
        for idx in focusables.indices {
            let expectedNext = focusables[(idx + 1) % focusables.count]
            #expect(focusables[idx].nextKeyView === expectedNext)
        }

        // Verify WCAG 2.5.8 minimum 24pt pointer target height on openStashBtn and footer/banner buttons
        let openStashBtn = try #require(focusables.first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.stash.open") })
        let undoBtn = try #require(focusables.first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.drop.undo") })
        let dismissBtn = try #require(focusables.first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.drop.dismiss") })
        let openGotooBtn = try #require(focusables.first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.footer.openGotoo") })
        let settingsBtn = try #require(focusables.first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.footer.settings") })
        #expect(openStashBtn.frame.height >= DesignTokens.minPointerTarget)
        #expect(undoBtn.frame.height >= DesignTokens.minPointerTarget)
        #expect(dismissBtn.frame.width >= DesignTokens.minPointerTarget)
        #expect(dismissBtn.frame.height >= DesignTokens.minPointerTarget)
        #expect(dismissBtn.accessibilityLabel() == GotooL10n.text("menubar.drop.dismiss", defaultValue: "Dismiss"))
        #expect(dismissBtn.accessibilityHelp() == GotooL10n.text("menubar.drop.dismissTooltip", defaultValue: "Dismiss Stash notification"))
        #expect(openGotooBtn.frame.height >= DesignTokens.minPointerTarget)
        #expect(settingsBtn.frame.height >= DesignTokens.minPointerTarget)

        // Focus persists across reloadContent when control identifier remains present
        _ = window.makeFirstResponder(openStashBtn)
        popoverVC.reloadContent(dropBanner: banner)
        let restoredResponder = window.firstResponder as? NSView
        #expect(restoredResponder?.identifier == NSUserInterfaceItemIdentifier("menubar.stash.open"))

        // Focus falls back to the next valid control when the focused control disappears (e.g. Undo clicked)
        let currentUndo = try #require(
            GotooKeyViewLoop.focusableViews(in: popoverVC.view)
                .first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.drop.undo") }
        )
        _ = window.makeFirstResponder(currentUndo)
        popoverVC.reloadContent(dropBanner: nil)
        let fallbackResponder = window.firstResponder as? NSView
        #expect(fallbackResponder?.identifier == NSUserInterfaceItemIdentifier("menubar.stash.open"))
    }

    @MainActor
    @Test("MenuBarPopoverViewController conforms to TextScaleResponsive, scales at 200%, and clamps to screen width")
    func popoverTextScaleResponsiveAndClamping() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let dir = try makeTempDir("gotoo-menubar-a11y-scale")
        defer { cleanup(dir) }

        let downloadURL = dir.appendingPathComponent("archive.zip")
        try writeFile(downloadURL, contents: "zip", modifiedAt: Date())
        let pinnedDir = dir.appendingPathComponent("Work", isDirectory: true)
        try FileManager.default.createDirectory(at: pinnedDir, withIntermediateDirectories: true)

        var settings = UserSettings()
        settings.addMenuBarQuickAccessFolders([pinnedDir.path])
        let state = AppState(settingsURL: dir.appendingPathComponent("settings.json"), initialSettings: settings)
        let entry = FileService.makeEntry(for: downloadURL)
        state.addToStash([entry], origin: .manual, silent: true)

        let downloadItem = MenuBarDownloadItem(url: downloadURL, date: Date())
        let popoverVC = MenuBarPopoverViewController(appState: state)
        popoverVC.downloadsProvider = { [downloadItem] }
        popoverVC.availableScreenWidthProvider = { 1440 }
        let conformsToResponsive = (popoverVC as Any) is any TextScaleResponsive
        #expect(conformsToResponsive)

        DesignTokens.configureTextScale(1.0)
        _ = popoverVC.view
        popoverVC.reloadContent(dropBanner: nil)
        let size100 = popoverVC.preferredContentSize
        #expect(size100.width == 324)

        DesignTokens.configureTextScale(2.0)
        popoverVC.applyTextScale()
        let size200 = popoverVC.preferredContentSize
        #expect(size200.width == 648)
        #expect(size200.height > size100.height)

        let focusables200 = GotooKeyViewLoop.focusableViews(in: popoverVC.view)
        let downloadRow = try #require(
            focusables200.first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.download.\(downloadItem.id)") }
        )
        let pinnedRow = try #require(
            focusables200.first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.pinned.\(pinnedDir.standardizedFileURL.path)") }
        )
        #expect(downloadRow.frame.height == DesignTokens.scaledRowHeight(30, for: 2.0))
        #expect(pinnedRow.frame.height == DesignTokens.scaledRowHeight(28, for: 2.0))

        // Narrow screen clamps popover width to visibleFrame.width - 32
        popoverVC.availableScreenWidthProvider = { 500 }
        popoverVC.applyTextScale()
        #expect(popoverVC.preferredContentSize.width == 468)
    }

    @MainActor
    @Test("MenuBarStatusController posts medium-priority .stash accessibility announcements on drop and undo")
    func dropAndUndoStashAnnouncements() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-menubar-a11y-announce")
        defer { cleanup(dir) }

        let fileURL = dir.appendingPathComponent("slide-deck.key")
        try writeFile(fileURL, contents: "key", modifiedAt: Date())

        let state = AppState(settingsURL: dir.appendingPathComponent("settings.json"), initialSettings: UserSettings())
        let poster = MockAnnouncementPoster()
        let scheduler = ManualAnnouncementScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            deduplicationWindow: 0,
            isLowPriorityEnabled: { true }
        )

        let controller = MenuBarStatusController(appState: state, announcementService: service)
        defer { controller.teardown() }
        controller.setEnabled(true)

        let banner = try #require(controller.handleDroppedFileURLs([fileURL], openPopoverOnResult: true))
        scheduler.flushAll()
        #expect(poster.posted.count == 1)
        #expect(poster.posted.first?.priority == .medium)
        #expect(poster.posted.first?.message == MenuBarStatusController.dropBannerMessage(for: banner))

        let popoverView = try #require(controller.popoverContentControllerForTesting?.view)
        let undoBtn = try #require(
            GotooKeyViewLoop.focusableViews(in: popoverView)
                .first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.drop.undo") } as? NSButton
        )
        undoBtn.performClick(nil)
        scheduler.flushAll()

        #expect(poster.posted.count == 2)
        #expect(poster.posted.last?.priority == .medium)
        let expectedUndoMessage = String(
            format: GotooL10n.text("menubar.drop.undoAnnouncement", defaultValue: "Removed %lld item(s) from Stash"),
            Int64(banner.addedEntryIDs.count)
        )
        #expect(poster.posted.last?.message == expectedUndoMessage)
    }

    @MainActor
    @Test("MenuBarStatusController.popoverDidClose clears activeDropBanner so reopening does not show stale drop cards")
    func popoverDidCloseClearsActiveDropBanner() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-menubar-close-clear")
        defer { cleanup(dir) }

        let fileURL = dir.appendingPathComponent("report.pdf")
        try writeFile(fileURL, contents: "pdf", modifiedAt: Date())

        let state = AppState(settingsURL: dir.appendingPathComponent("settings.json"), initialSettings: UserSettings())
        let controller = MenuBarStatusController(appState: state)
        defer { controller.teardown() }
        controller.setEnabled(true)

        _ = try #require(controller.handleDroppedFileURLs([fileURL], openPopoverOnResult: true))
        let popoverView = try #require(controller.popoverContentControllerForTesting?.view)
        let initialIDs = GotooKeyViewLoop.focusableViews(in: popoverView).compactMap { $0.identifier?.rawValue }
        #expect(initialIDs.contains("menubar.drop.undo"))
        #expect(initialIDs.contains("menubar.drop.dismiss"))

        controller.popoverDidClose(Notification(name: NSPopover.didCloseNotification))
        controller.openPopover()

        let reopenedIDs = GotooKeyViewLoop.focusableViews(in: popoverView).compactMap { $0.identifier?.rawValue }
        #expect(!reopenedIDs.contains("menubar.drop.undo"))
        #expect(!reopenedIDs.contains("menubar.drop.dismiss"))
        #expect(reopenedIDs.contains("menubar.stash.open"))
    }

    @MainActor
    @Test("Clicking menubar.drop.dismiss removes the drop banner and restores keyboard focus to the next valid control")
    func dismissButtonRemovesBannerAndRestoresFocus() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-menubar-dismiss-focus")
        defer { cleanup(dir) }

        let fileURL = dir.appendingPathComponent("brief.txt")
        try writeFile(fileURL, contents: "brief", modifiedAt: Date())

        let state = AppState(settingsURL: dir.appendingPathComponent("settings.json"), initialSettings: UserSettings())
        let entry = FileService.makeEntry(for: fileURL)
        state.addToStash([entry], origin: .manual, silent: true)

        let banner = MenuBarStashDropBanner(addedEntryIDs: [entry.id], stagedCount: 1, skippedIncompleteCount: 0)
        let popoverVC = MenuBarPopoverViewController(appState: state)
        popoverVC.downloadsProvider = { [] }
        popoverVC.onDismissDropBanner = { [weak popoverVC] in
            popoverVC?.reloadContent(dropBanner: nil)
        }

        let window = makeHostWindow(contentView: popoverVC.view)
        defer { window.close() }

        popoverVC.reloadContent(dropBanner: banner)

        let dismissBtn = try #require(
            GotooKeyViewLoop.focusableViews(in: popoverVC.view)
                .first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.drop.dismiss") } as? NSButton
        )
        _ = window.makeFirstResponder(dismissBtn)
        dismissBtn.performClick(nil)

        let remainingIDs = GotooKeyViewLoop.focusableViews(in: popoverVC.view).compactMap { $0.identifier?.rawValue }
        #expect(!remainingIDs.contains("menubar.drop.undo"))
        #expect(!remainingIDs.contains("menubar.drop.dismiss"))
        #expect(remainingIDs.first == "menubar.stash.open")

        let restoredResponder = window.firstResponder as? NSView
        #expect(restoredResponder?.identifier == NSUserInterfaceItemIdentifier("menubar.stash.open"))
    }

    @MainActor
    @Test("Skipped-only drops omit undoBtn and hide the empty Stash Shelf summary bar while allowing dismiss")
    func skippedOnlyDropOmitsUndoAndEmptySummaryBar() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir("gotoo-menubar-skipped-only")
        defer { cleanup(dir) }

        let state = AppState(settingsURL: dir.appendingPathComponent("settings.json"), initialSettings: UserSettings())
        #expect(state.stashItems.isEmpty)

        let skippedBanner = MenuBarStashDropBanner(addedEntryIDs: [], stagedCount: 0, skippedIncompleteCount: 2)
        let popoverVC = MenuBarPopoverViewController(appState: state)
        popoverVC.downloadsProvider = { [] }
        popoverVC.onDismissDropBanner = { [weak popoverVC] in
            popoverVC?.reloadContent(dropBanner: nil)
        }

        let window = makeHostWindow(contentView: popoverVC.view)
        defer { window.close() }

        popoverVC.reloadContent(dropBanner: skippedBanner)

        let focusables = GotooKeyViewLoop.focusableViews(in: popoverVC.view)
        let ids = focusables.compactMap { $0.identifier?.rawValue }
        #expect(
            ids == [
                "menubar.drop.dismiss",
                "menubar.footer.openGotoo",
                "menubar.footer.settings",
            ]
        )

        let dismissBtn = try #require(focusables.first as? NSButton)
        #expect(dismissBtn.frame.width >= DesignTokens.minPointerTarget)
        #expect(dismissBtn.frame.height >= DesignTokens.minPointerTarget)

        _ = window.makeFirstResponder(dismissBtn)
        dismissBtn.performClick(nil)

        let postDismissIDs = GotooKeyViewLoop.focusableViews(in: popoverVC.view).compactMap { $0.identifier?.rawValue }
        #expect(postDismissIDs == ["menubar.footer.openGotoo", "menubar.footer.settings"])
        let restoredResponder = window.firstResponder as? NSView
        #expect(restoredResponder?.identifier == NSUserInterfaceItemIdentifier("menubar.footer.openGotoo"))
    }

    @MainActor
    @Test("Drop banner message truncates cleanly without overlapping Undo or Dismiss at 200% text scale and narrow width")
    func dropBannerDoesNotOverlapAt200PercentAndNarrowWidth() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let dir = try makeTempDir("gotoo-menubar-narrow-banner")
        defer { cleanup(dir) }

        let fileURL = dir.appendingPathComponent("archive.zip")
        try writeFile(fileURL, contents: "zip", modifiedAt: Date())

        let state = AppState(settingsURL: dir.appendingPathComponent("settings.json"), initialSettings: UserSettings())
        let entry = FileService.makeEntry(for: fileURL)
        state.addToStash([entry], origin: .manual, silent: true)

        let banner = MenuBarStashDropBanner(addedEntryIDs: [entry.id], stagedCount: 12, skippedIncompleteCount: 3)
        let popoverVC = MenuBarPopoverViewController(appState: state)
        popoverVC.downloadsProvider = { [] }
        popoverVC.availableScreenWidthProvider = { 356 }

        DesignTokens.configureTextScale(2.0)
        _ = popoverVC.view
        popoverVC.reloadContent(dropBanner: banner)

        let focusables = GotooKeyViewLoop.focusableViews(in: popoverVC.view)
        let undoBtn = try #require(focusables.first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.drop.undo") })
        let dismissBtn = try #require(focusables.first { $0.identifier == NSUserInterfaceItemIdentifier("menubar.drop.dismiss") })
        let card = try #require(undoBtn.superview)
        let msgLabel = try #require(card.subviews.compactMap { $0 as? NSTextField }.first)

        #expect(msgLabel.lineBreakMode == .byTruncatingTail)
        #expect(msgLabel.frame.maxX <= undoBtn.frame.minX)
        #expect(undoBtn.frame.maxX <= dismissBtn.frame.minX)
        #expect(dismissBtn.frame.maxX <= card.bounds.width)
        #expect(dismissBtn.frame.width >= DesignTokens.minPointerTarget)
        #expect(dismissBtn.frame.height >= DesignTokens.minPointerTarget)
    }
}
