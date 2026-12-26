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
                SavedWorkspaceTab(layout: .dualVertical, panePaths: ["/tmp", "/tmp"]),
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
}
