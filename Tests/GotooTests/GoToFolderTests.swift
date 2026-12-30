import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Go to Folder & Path Completion Tests", .serialized)
struct GoToFolderTests {

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var messages: [(message: String, priority: NSAccessibilityPriorityLevel)] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            messages.append((message, priority))
        }
    }

    @MainActor
    private final class ImmediateScheduler: AccessibilityAnnouncementScheduling {
        private final class Token: AccessibilityScheduledWork {
            func cancel() {}
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            action()
            return Token()
        }
    }

    private func makeTempDirectory(prefix: String = "gotoo-goto-folder") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Fuzzy Ranking

    @Test("PathCompletionEngine ranks exact > case-sensitive prefix > case-insensitive prefix > substring > fuzzy subsequence")
    func fuzzyRankingOrder() throws {
        let exact = try #require(PathCompletionEngine.rankScore(query: "Dev", candidateName: "Dev"))
        let caseInsensitiveExact = try #require(PathCompletionEngine.rankScore(query: "dev", candidateName: "Dev"))
        let exactPrefix = try #require(PathCompletionEngine.rankScore(query: "Dev", candidateName: "Developer"))
        let caseInsensitivePrefix = try #require(PathCompletionEngine.rankScore(query: "dev", candidateName: "Developer"))
        let substring = try #require(PathCompletionEngine.rankScore(query: "dev", candidateName: "my-dev-tools"))
        let fuzzy = try #require(PathCompletionEngine.rankScore(query: "dvt", candidateName: "dev_tools"))
        let noMatch = PathCompletionEngine.rankScore(query: "xyz", candidateName: "Developer")

        #expect(exact > caseInsensitiveExact)
        #expect(caseInsensitiveExact > exactPrefix)
        #expect(exactPrefix > caseInsensitivePrefix)
        #expect(caseInsensitivePrefix > substring)
        #expect(substring > fuzzy)
        #expect(noMatch == nil)
    }

    // MARK: - 2. Tilde Expansion & Relative Path Parsing

    @Test("PathCompletionEngine expands ~, ~/, absolute, and relative paths accurately")
    func tildeAndRelativePathParsing() throws {
        let fakeHome = try makeTempDirectory(prefix: "gotoo-fake-home")
        let workDir = fakeHome.appendingPathComponent("Projects/App", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let tildeOnly = PathCompletionEngine.parsePathInput("~", baseDirectory: workDir, homeDirectory: fakeHome)
        #expect(tildeOnly.searchDirectory.standardizedFileURL == fakeHome.standardizedFileURL)
        #expect(tildeOnly.querySegment.isEmpty)
        #expect(tildeOnly.hadTilde)

        let tildeDot = PathCompletionEngine.parsePathInput("~/.co", baseDirectory: workDir, homeDirectory: fakeHome)
        #expect(tildeDot.searchDirectory.standardizedFileURL == fakeHome.standardizedFileURL)
        #expect(tildeDot.querySegment == ".co")
        #expect(tildeDot.hadTilde)

        let relativeParent = PathCompletionEngine.parsePathInput("../Li", baseDirectory: workDir, homeDirectory: fakeHome)
        #expect(relativeParent.searchDirectory.standardizedFileURL == fakeHome.appendingPathComponent("Projects", isDirectory: true).standardizedFileURL)
        #expect(relativeParent.querySegment == "Li")
        #expect(!relativeParent.hadTilde)

        let formatted = PathCompletionEngine.formatPath(
            fakeHome.appendingPathComponent(".config"),
            homeDirectory: fakeHome,
            preferTilde: true,
            appendTrailingSlash: true
        )
        #expect(formatted == "~/.config/")
    }

    // MARK: - 3. Dotfile Inclusion Rules & Async Enumeration

    @Test("PathCompletionEngine excludes dotfiles by default and includes them on leading dot or showHiddenFiles")
    func dotfileInclusionAndDirectoryFiltering() async throws {
        let fakeHome = try makeTempDirectory(prefix: "gotoo-dotfiles")
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let fm = FileManager.default
        try fm.createDirectory(at: fakeHome.appendingPathComponent(".config"), withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeHome.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeHome.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeHome.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: fakeHome.appendingPathComponent(".hidden-file"))
        try Data("hello".utf8).write(to: fakeHome.appendingPathComponent("readme.txt"))

        // Default: dotfiles excluded, regular files excluded
        let defaultResult = await PathCompletionEngine.completeDirectories(
            input: "~/",
            showHiddenFiles: false,
            homeDirectory: fakeHome
        )
        let defaultNames = defaultResult.candidates.map(\.title)
        #expect(defaultResult.parentDirectoryExists)
        #expect(defaultNames.contains("Documents"))
        #expect(defaultNames.contains("Downloads"))
        #expect(!defaultNames.contains(".config"))
        #expect(!defaultNames.contains(".ssh"))
        #expect(!defaultNames.contains("readme.txt"))

        // Leading dot: dotfiles included (directories only), preserving ~ in completionPath
        let dotResult = await PathCompletionEngine.completeDirectories(
            input: "~/.co",
            showHiddenFiles: false,
            homeDirectory: fakeHome
        )
        #expect(dotResult.candidates.count == 1)
        #expect(dotResult.candidates.first?.title == ".config")
        #expect(dotResult.candidates.first?.completionPath == "~/.config/")

        let allDotsResult = await PathCompletionEngine.completeDirectories(
            input: "~/.",
            showHiddenFiles: false,
            homeDirectory: fakeHome
        )
        let dotNames = allDotsResult.candidates.map(\.title)
        #expect(dotNames.contains(".config"))
        #expect(dotNames.contains(".ssh"))
        #expect(!dotNames.contains(".hidden-file"))

        // showHiddenFiles enabled: dotfiles included even without leading dot
        let showHiddenResult = await PathCompletionEngine.completeDirectories(
            input: "~/",
            showHiddenFiles: true,
            homeDirectory: fakeHome
        )
        let showHiddenNames = showHiddenResult.candidates.map(\.title)
        #expect(showHiddenNames.contains(".config"))
        #expect(showHiddenNames.contains(".ssh"))
        #expect(showHiddenNames.contains("Documents"))
    }

    @Test("PathCompletionEngine validates missing paths and regular files gracefully")
    func destinationValidation() async throws {
        let dir = try makeTempDirectory(prefix: "gotoo-validate")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("plain.txt")
        try Data("data".utf8).write(to: fileURL)

        let valid = await PathCompletionEngine.validateLocalDestination(for: dir.path, homeDirectory: dir)
        if case .validDirectory(let resolved) = valid {
            #expect(resolved.standardizedFileURL == dir.standardizedFileURL)
        } else {
            Issue.record("Expected validDirectory, got \(valid)")
        }

        let notDir = await PathCompletionEngine.validateLocalDestination(for: fileURL.path, homeDirectory: dir)
        if case .notADirectory(let resolved) = notDir {
            #expect(resolved.standardizedFileURL == fileURL.standardizedFileURL)
        } else {
            Issue.record("Expected notADirectory, got \(notDir)")
        }

        let missingPath = dir.appendingPathComponent("does-not-exist").path
        let missing = await PathCompletionEngine.validateLocalDestination(for: missingPath, homeDirectory: dir)
        if case .notFound = missing {
            #expect(true)
        } else {
            Issue.record("Expected notFound, got \(missing)")
        }
    }

    @Test("PathCompletionEngine respects cooperative cancellation")
    func cooperativeCancellation() async throws {
        let dir = try makeTempDirectory(prefix: "gotoo-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let task = Task {
            await PathCompletionEngine.completeDirectories(input: dir.path + "/", homeDirectory: dir)
        }
        task.cancel()
        let result = await task.value
        #expect(result.candidates.isEmpty)
    }

    // MARK: - 4. Quick-Jump Ordering & Deduplication

    @Test("PathCompletionEngine orders Recent -> Bookmarks -> Volumes -> Servers and deduplicates paths")
    func quickJumpOrderingAndFuzzyFilter() throws {
        let fakeHome = try makeTempDirectory(prefix: "gotoo-quickjump")
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let recentDir = fakeHome.appendingPathComponent("Alpha")
        let bookmarkDir = fakeHome.appendingPathComponent("Beta")
        let volumeURL = URL(fileURLWithPath: "/Volumes/ExternalSSD")
        let serverID = UUID()

        let volumes = [
            VolumeInfo(
                id: "vol-1",
                name: "ExternalSSD",
                url: volumeURL,
                volumeUUID: nil,
                isStartupDisk: false,
                isInternal: false,
                isEjectable: true,
                isRemovable: true,
                isReadOnly: false,
                fileSystem: "APFS",
                totalBytes: nil,
                availableBytes: nil
            )
        ]
        let bookmarks = [
            SavedBookmark(title: "Alpha Duplicate", path: recentDir.path),
            SavedBookmark(title: "Beta Bookmark", path: bookmarkDir.path),
        ]
        let servers = [
            ServerConnectionConfig(id: serverID, name: "Prod SFTP", kind: .sftp, host: "prod.example.com", username: "deploy")
        ]

        let emptyQuery = PathCompletionEngine.quickJumpCandidates(
            query: "",
            recentPaths: [recentDir.path],
            bookmarks: bookmarks,
            volumes: volumes,
            servers: servers,
            homeDirectory: fakeHome
        )
        #expect(emptyQuery.map(\.source) == [.recent, .bookmark, .volume, .server])
        #expect(emptyQuery[0].title == "Alpha")
        #expect(emptyQuery[1].title == "Beta Bookmark")
        #expect(emptyQuery[2].title == "ExternalSSD")
        #expect(emptyQuery[3].destination == .savedServer(serverID))

        let filtered = PathCompletionEngine.quickJumpCandidates(
            query: "prod",
            recentPaths: [recentDir.path],
            bookmarks: bookmarks,
            volumes: volumes,
            servers: servers,
            homeDirectory: fakeHome
        )
        #expect(filtered.count == 1)
        #expect(filtered.first?.destination == .savedServer(serverID))
    }

    // MARK: - 5. UserSettings 50-Entry LRU Persistence

    @Test("UserSettings.recordRecent maintains deduplicated 50-entry LRU and survives Codable round-trip")
    func recentLocationsLRUPersistence() throws {
        var settings = UserSettings()
        #expect(UserSettings.maxRecentLocationsCount == 50)

        for idx in 1...60 {
            settings.recordRecent(path: "/tmp/gotoo-lru-folder-\(idx)")
        }
        #expect(settings.recentLocations.count == 50)
        #expect(settings.recentLocations.first == "/tmp/gotoo-lru-folder-60")
        #expect(settings.recentLocations.last == "/tmp/gotoo-lru-folder-11")

        // Re-visiting an existing folder promotes it to index 0 without duplicating
        settings.recordRecent(path: "/tmp/gotoo-lru-folder-25")
        #expect(settings.recentLocations.count == 50)
        #expect(settings.recentLocations.first == "/tmp/gotoo-lru-folder-25")
        #expect(settings.recentLocations.filter { $0 == "/tmp/gotoo-lru-folder-25" }.count == 1)

        // Codable round-trip preserves order and entries
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.recentLocations == settings.recentLocations)
    }

    // MARK: - 6. PathBarView Dotfile Completion

    @MainActor
    @Test("PathBarView.completePathPrefix completes hidden dotfiles when segment starts with dot")
    func pathBarDotfileCompletion() throws {
        let dir = try makeTempDirectory(prefix: "gotoo-pathbar-dot")
        defer { try? FileManager.default.removeItem(at: dir) }

        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".config"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Projects"), withIntermediateDirectories: true)

        let completed = PathBarView.completePathPrefix(dir.appendingPathComponent(".co").path)
        #expect(completed == dir.appendingPathComponent(".config").path + "/")
    }

    @MainActor
    @Test("PathBarView.completePathPrefix respects includeHiddenFiles for hidden directories")
    func pathBarIncludeHiddenFilesCompletion() throws {
        let dir = try makeTempDirectory(prefix: "gotoo-pathbar-hidden")
        defer { try? FileManager.default.removeItem(at: dir) }

        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".secret"), withIntermediateDirectories: true)

        let skipped = PathBarView.completePathPrefix(dir.path + "/", includeHiddenFiles: false)
        #expect(skipped == nil)

        let included = PathBarView.completePathPrefix(dir.path + "/", includeHiddenFiles: true)
        #expect(included == dir.appendingPathComponent(".secret").path + "/")
    }

    @MainActor
    @Test("PathBarView.completePathPrefix preserves tilde re-contraction for home-relative paths")
    func pathBarTildeRecontractionCompletion() throws {
        let uniqueName = "gotoo-tilde-test-\(UUID().uuidString)"
        let homeDir = FileManager.default.homeDirectoryForCurrentUser
        let homeTempDir = homeDir.appendingPathComponent(uniqueName, isDirectory: true)
        try FileManager.default.createDirectory(at: homeTempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: homeTempDir) }

        let partial = String(uniqueName.dropLast(4))
        let completed = PathBarView.completePathPrefix("~/\(partial)")
        #expect(completed == "~/\(uniqueName)/")
    }

    // MARK: - 7. GoToFolderPanel UI, Keyboard Navigation, Validation, & VoiceOver

    @Test("GoToFolderPanel supports dotfile Tab completion, Return navigation, Cmd+Return new tab, invalid path hint, and VoiceOver")
    @MainActor
    func goToFolderPanelInteractions() async throws {
        let fakeHome = try makeTempDirectory(prefix: "gotoo-panel-ui")
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        let configDir = fakeHome.appendingPathComponent(".config")
        let nvimDir = configDir.appendingPathComponent("nvim")
        try FileManager.default.createDirectory(at: nvimDir, withIntermediateDirectories: true)

        let poster = MockAnnouncementPoster()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: ImmediateScheduler(),
            deduplicationWindow: 0,
            isLowPriorityEnabled: { true }
        )

        let panel = GoToFolderPanel()
        panel.completionDebounceInterval = 0
        panel.homeDirectoryProvider = { fakeHome }
        panel.volumesProvider = { [] }
        panel.announcementService = service

        var navigatedURLs: [URL] = []
        var newTabURLs: [URL] = []
        panel.onNavigate = { navigatedURLs.append($0) }
        panel.onOpenInNewTab = { newTabURLs.append($0) }

        panel.open(relativeTo: nil, activeDirectory: fakeHome, initialInput: "~/.co")
        await panel.waitForPendingCompletionForTesting()

        #expect(panel.candidatesForTesting.first?.title == ".config")
        #expect(panel.selectedRowForTesting == 0)

        // Tab completes `~/.co` -> `~/.config/` and loads child `nvim`
        let completed = panel.acceptTabCompletionForTesting()
        #expect(completed)
        #expect(panel.pathFieldForTesting.stringValue == "~/.config/")
        await panel.waitForPendingCompletionForTesting()
        #expect(panel.candidatesForTesting.first?.title == "nvim")

        // Arrow down selects `nvim` and Cmd+Return opens in new tab
        panel.moveSelectionForTesting(delta: 1)
        #expect(panel.selectedRowForTesting == 0)
        await panel.submitForTesting(openInNewTab: true)
        #expect(newTabURLs.map(\.standardizedFileURL) == [nvimDir.standardizedFileURL])

        // Reopen with non-existent path -> inline hint shown, panel stays open, high-priority VoiceOver announced
        panel.open(relativeTo: nil, activeDirectory: fakeHome, initialInput: "~/missing-folder-xyz")
        await panel.waitForPendingCompletionForTesting()
        await panel.submitForTesting(openInNewTab: false)
        #expect(panel.isStatusHintVisibleForTesting)
        #expect(panel.statusHintTextForTesting.contains("missing-folder-xyz"))
        #expect(poster.messages.contains { $0.priority == .high && $0.message.contains("missing-folder-xyz") })

        // Return on valid typed path navigates active pane
        panel.pathFieldForTesting.stringValue = "~/.config/"
        panel.updateCandidates(for: "~/.config/", immediate: true)
        await panel.waitForPendingCompletionForTesting()
        await panel.submitForTesting(openInNewTab: false)
        #expect(navigatedURLs.map(\.standardizedFileURL) == [configDir.standardizedFileURL])

        panel.dismiss(restoreFocus: false)
        #expect(AccessibilityAnnouncementChannel.goToFolder.defaultDebounceInterval == 0.20)
    }

    // MARK: - 8. CommandPaletteView Exposes Persisted Recent Folders

    @Test("CommandPaletteView exposes persisted recentLocations from UserSettings")
    @MainActor
    func commandPaletteIncludesRecentLocations() throws {
        let dir = try makeTempDirectory(prefix: "gotoo-palette-recent")
        defer { try? FileManager.default.removeItem(at: dir) }

        let previousRecents = AppState.shared.settings.recentLocations
        defer {
            AppState.shared.updateSettings { $0.recentLocations = previousRecents }
        }

        AppState.shared.updateSettings { $0.recentLocations = [dir.path] }

        let palette = CommandPaletteView()
        palette.open(relativeTo: nil, activeEntries: [], initialQuery: dir.lastPathComponent, activeDirectory: nil)
        defer { palette.dismiss(restoreFocus: false) }

        let expectedPrefix = GotooL10n.text("commandPalette.recentFolder.titlePrefix", defaultValue: "Recent Folder: ")
        #expect(palette.filteredTitlesForTesting.contains("\(expectedPrefix)\(dir.lastPathComponent)"))
    }
}
