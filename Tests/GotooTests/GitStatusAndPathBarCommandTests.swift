import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Git Status Chip, Popover & Path-Bar Command Router Tests")
@MainActor
struct GitStatusAndPathBarCommandTests {

    // MARK: - 1. Git Repository Discovery & Worktree Resolution

    @Test("GitRepositoryStatusService discovers standard .git directory from nested subfolders and rejects non-local URLs")
    func discoverStandardGitRepository() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-git-discover-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let repoRoot = tempRoot.appendingPathComponent("repo", isDirectory: true)
        let dotGit = repoRoot.appendingPathComponent(".git", isDirectory: true)
        let nestedDir = repoRoot.appendingPathComponent("Sources/GotooCore", isDirectory: true)
        let nonGitDir = tempRoot.appendingPathComponent("plain-folder", isDirectory: true)
        try fm.createDirectory(at: dotGit, withIntermediateDirectories: true)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: nonGitDir, withIntermediateDirectories: true)

        let discovered = GitRepositoryStatusService.discoverRepository(for: nestedDir)
        #expect(discovered != nil)
        #expect(discovered?.repositoryRoot.standardizedFileURL.path == repoRoot.standardizedFileURL.path)
        #expect(discovered?.gitDirectory.standardizedFileURL.path == dotGit.standardizedFileURL.path)
        #expect(discovered?.isWorktree == false)

        #expect(GitRepositoryStatusService.discoverRepository(for: nonGitDir) == nil)

        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: UUID(), remoteID: "root")
        let remoteURL = RemoteLocationURL.make(serverID: UUID(), remotePath: "/srv/app")
        let archiveURL = ArchiveLocationURL.make(archiveURL: tempRoot.appendingPathComponent("a.zip"), internalPath: "src")
        #expect(GitRepositoryStatusService.discoverRepository(for: cloudURL) == nil)
        #expect(GitRepositoryStatusService.discoverRepository(for: remoteURL) == nil)
        #expect(GitRepositoryStatusService.discoverRepository(for: archiveURL) == nil)
    }

    @Test("GitRepositoryStatusService resolves linked worktree .git files with relative and absolute gitdir pointers")
    func discoverLinkedWorktreeGitDir() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-git-worktree-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let actualGitDir = tempRoot.appendingPathComponent("main-repo/.git/worktrees/feature-a", isDirectory: true)
        try fm.createDirectory(at: actualGitDir, withIntermediateDirectories: true)
        try "ref: refs/heads/feature/worktree-test\n".write(
            to: actualGitDir.appendingPathComponent("HEAD"),
            atomically: true,
            encoding: .utf8
        )

        // Relative gitdir pointer
        let relWorktree = tempRoot.appendingPathComponent("wt-relative", isDirectory: true)
        let relSubdir = relWorktree.appendingPathComponent("Sources", isDirectory: true)
        try fm.createDirectory(at: relSubdir, withIntermediateDirectories: true)
        try "gitdir: ../main-repo/.git/worktrees/feature-a\n".write(
            to: relWorktree.appendingPathComponent(".git"),
            atomically: true,
            encoding: .utf8
        )

        let relLocation = GitRepositoryStatusService.discoverRepository(for: relSubdir)
        #expect(relLocation != nil)
        #expect(relLocation?.isWorktree == true)
        #expect(relLocation?.repositoryRoot.standardizedFileURL.path == relWorktree.standardizedFileURL.path)
        #expect(relLocation?.gitDirectory.standardizedFileURL.path == actualGitDir.standardizedFileURL.path)

        // Absolute gitdir pointer + HEAD fallback
        let absWorktree = tempRoot.appendingPathComponent("wt-absolute", isDirectory: true)
        try fm.createDirectory(at: absWorktree, withIntermediateDirectories: true)
        try "gitdir: \(actualGitDir.path)\n".write(
            to: absWorktree.appendingPathComponent(".git"),
            atomically: true,
            encoding: .utf8
        )

        let absLocation = GitRepositoryStatusService.discoverRepository(for: absWorktree)
        #expect(absLocation != nil)
        #expect(absLocation?.isWorktree == true)

        let fallback = GitRepositoryStatusService.readHeadFallback(
            gitDirectory: actualGitDir,
            repositoryRoot: absWorktree
        )
        #expect(fallback?.branchName == "feature/worktree-test")
        #expect(fallback?.isDetachedHead == false)
        #expect(fallback?.isFallbackHeadOnly == true)
    }

    @Test("GitRepositoryStatusService reads detached SHA from .git/HEAD fallback when git binary is unavailable")
    func detachedHeadFallbackWhenGitMissing() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-git-detached-\(UUID().uuidString)", isDirectory: true)
        let dotGit = tempRoot.appendingPathComponent(".git", isDirectory: true)
        try fm.createDirectory(at: dotGit, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        try "0123456789abcdef0123456789abcdef01234567\n".write(
            to: dotGit.appendingPathComponent("HEAD"),
            atomically: true,
            encoding: .utf8
        )

        let service = GitRepositoryStatusService(
            cacheTTL: 5.0,
            commandTimeout: 1.0,
            gitExecutablePath: "/nonexistent/path/to/git"
        )
        let status = await service.status(for: tempRoot)
        #expect(status != nil)
        #expect(status?.branchName == "0123456")
        #expect(status?.isDetachedHead == true)
        #expect(status?.isFallbackHeadOnly == true)
        #expect(status?.uncommittedCount == 0)

        let cached = await service.cachedStatus(for: tempRoot)
        #expect(cached == status)
    }

    // MARK: - 2. Porcelain v2 Parsing

    @Test("GitRepositoryStatusService.parsePorcelainV2 parses branch, ahead/behind, categorized files, and caps huge output")
    func parsePorcelainV2Output() {
        let repoRoot = URL(fileURLWithPath: "/tmp/sample-repo")
        let sample = """
            # branch.oid 9f8e7d6c5b4a32109876543210fedcba98765432
            # branch.head feature/path-bar
            # branch.upstream origin/feature/path-bar
            # branch.ab +2 -1
            1 .M N... 100644 100644 100644 aaaaaaa bbbbbbb Sources/GotooCore/Views/StatusBarView.swift
            1 M. N... 100644 100644 100644 aaaaaaa bbbbbbb Sources/GotooCore/Views/PathBarView.swift
            1 .D N... 100644 100644 000000 aaaaaaa bbbbbbb Docs/OldGuide.md
            2 R. N... 100644 100644 100644 aaaaaaa bbbbbbb R100 Sources/NewName.swift\tSources/OldName.swift
            ? Sources/GotooCore/Services/GitRepositoryStatusService.swift
            ? "Tests/File With Spaces.swift"
            ! .build/debug/Gotoo
            """

        let parsed = GitRepositoryStatusService.parsePorcelainV2(sample, repositoryRoot: repoRoot, maxFilesPerCategory: 2)
        #expect(parsed.branchName == "feature/path-bar")
        #expect(parsed.isDetachedHead == false)
        #expect(parsed.aheadCount == 2)
        #expect(parsed.behindCount == 1)
        #expect(parsed.totalModifiedCount == 3)
        #expect(parsed.modifiedFiles.count == 2)
        #expect(parsed.totalUntrackedCount == 2)
        #expect(parsed.untrackedFiles.count == 2)
        #expect(parsed.untrackedFiles[1].path == "Tests/File With Spaces.swift")
        #expect(parsed.totalDeletedCount == 1)
        #expect(parsed.deletedFiles.first?.path == "Docs/OldGuide.md")
        #expect(parsed.uncommittedCount == 6)
        #expect(parsed.isDirty == true)
        #expect(parsed.isTruncated == true)
        #expect(parsed.chipTitle == "feature/path-bar · 6")

        let detachedOutput = """
            # branch.oid abcdef1234567890abcdef1234567890abcdef12
            # branch.head (detached)
            """
        let detached = GitRepositoryStatusService.parsePorcelainV2(detachedOutput, repositoryRoot: repoRoot)
        #expect(detached.branchName == "abcdef1")
        #expect(detached.isDetachedHead == true)
        #expect(detached.isDirty == false)
        #expect(detached.chipTitle == "abcdef1")
    }

    // MARK: - 3. PathBarCommandRouter & Tab Completion

    @Test("PathBarCommandRouter routes terminal, built-in editors, QuickLaunchItems, and reports missing editors or non-local locations")
    func commandRouterDispatchAndErrors() {
        let baseDir = URL(fileURLWithPath: "/tmp/workspace")
        let sourcesDir = baseDir.appendingPathComponent("Sources")
        let installed: [(name: String, path: String)] = [
            ("Cursor", "/Applications/Cursor.app"),
            ("Visual Studio Code", "/Applications/Visual Studio Code.app"),
            ("Zed", "/Applications/Zed.app"),
        ]
        let quickItems = [
            QuickLaunchItem(name: "Nova", kind: .application, target: "/Applications/Nova.app", isEnabled: true)
        ]

        let existingDirs: Set<String> = [baseDir.standardizedFileURL.path, sourcesDir.standardizedFileURL.path]
        let probe: (URL) -> (exists: Bool, isDirectory: Bool) = { url in
            let std = url.standardizedFileURL.path
            return (existingDirs.contains(std), existingDirs.contains(std))
        }

        #expect(
            PathBarCommandRouter.resolve(
                rawInput: "terminal",
                currentURL: baseDir,
                isLocalLocation: true,
                installedEditors: installed,
                quickLaunchItems: quickItems,
                itemExists: probe
            ) == .openTerminal(targetDirectory: baseDir.standardizedFileURL)
        )

        #expect(
            PathBarCommandRouter.resolve(
                rawInput: "code .",
                currentURL: baseDir,
                isLocalLocation: true,
                installedEditors: installed,
                quickLaunchItems: quickItems,
                itemExists: probe
            )
                == .openEditor(
                    command: "code",
                    editorName: "Visual Studio Code",
                    appPath: "/Applications/Visual Studio Code.app",
                    targetURL: baseDir.standardizedFileURL
                )
        )

        #expect(
            PathBarCommandRouter.resolve(
                rawInput: "cursor .",
                currentURL: baseDir,
                isLocalLocation: true,
                installedEditors: installed,
                quickLaunchItems: quickItems,
                itemExists: probe
            )
                == .openEditor(
                    command: "cursor",
                    editorName: "Cursor",
                    appPath: "/Applications/Cursor.app",
                    targetURL: baseDir.standardizedFileURL
                )
        )

        #expect(
            PathBarCommandRouter.resolve(
                rawInput: "zed Sources",
                currentURL: baseDir,
                isLocalLocation: true,
                installedEditors: installed,
                quickLaunchItems: quickItems,
                itemExists: probe
            )
                == .openEditor(
                    command: "zed",
                    editorName: "Zed",
                    appPath: "/Applications/Zed.app",
                    targetURL: sourcesDir.standardizedFileURL
                )
        )

        #expect(
            PathBarCommandRouter.resolve(
                rawInput: "nova Sources",
                currentURL: baseDir,
                isLocalLocation: true,
                installedEditors: installed,
                quickLaunchItems: quickItems,
                itemExists: probe
            ) == .launchQuickLaunchItem(item: quickItems[0], targetDirectory: sourcesDir.standardizedFileURL)
        )

        // Editor not installed returns clear error
        let missingEditor = PathBarCommandRouter.resolve(
            rawInput: "subl .",
            currentURL: baseDir,
            isLocalLocation: true,
            installedEditors: installed,
            quickLaunchItems: quickItems,
            itemExists: probe
        )
        if case .error(let message) = missingEditor {
            #expect(message.contains("Sublime Text"))
        } else {
            Issue.record("Expected missing editor error for subl")
        }

        // Non-local location returns clear error
        let remoteURL = RemoteLocationURL.make(serverID: UUID(), remotePath: "/var/www")
        let nonLocalRoute = PathBarCommandRouter.resolve(
            rawInput: "code .",
            currentURL: remoteURL,
            isLocalLocation: false,
            installedEditors: installed,
            quickLaunchItems: quickItems,
            itemExists: probe
        )
        if case .error(let message) = nonLocalRoute {
            #expect(!message.isEmpty)
        } else {
            Issue.record("Expected local-only error for remote URL")
        }
    }

    @Test("PathBarCommandRouter prefers folder navigation when a child directory shares a command name and preserves URL/path navigation")
    func commandRouterFolderCollisionAndFallbackNavigation() {
        let baseDir = URL(fileURLWithPath: "/tmp/workspace")
        let codeChildDir = baseDir.appendingPathComponent("code")
        let installed: [(name: String, path: String)] = [
            ("Visual Studio Code", "/Applications/Visual Studio Code.app")
        ]

        let probeWithCodeDir: (URL) -> (exists: Bool, isDirectory: Bool) = { url in
            let std = url.standardizedFileURL.path
            let isKnown = std == baseDir.standardizedFileURL.path || std == codeChildDir.standardizedFileURL.path
            return (isKnown, isKnown)
        }

        // Bare "code" when child directory "code" exists -> navigate to ./code
        #expect(
            PathBarCommandRouter.resolve(
                rawInput: "code",
                currentURL: baseDir,
                isLocalLocation: true,
                installedEditors: installed,
                itemExists: probeWithCodeDir
            ) == .navigate(codeChildDir.standardizedFileURL)
        )

        // Explicit "code ." still launches Visual Studio Code even if ./code directory exists
        #expect(
            PathBarCommandRouter.resolve(
                rawInput: "code .",
                currentURL: baseDir,
                isLocalLocation: true,
                installedEditors: installed,
                itemExists: probeWithCodeDir
            )
                == .openEditor(
                    command: "code",
                    editorName: "Visual Studio Code",
                    appPath: "/Applications/Visual Studio Code.app",
                    targetURL: baseDir.standardizedFileURL
                )
        )

        // Scheme URLs, absolute paths, and ~ paths continue to navigate
        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: UUID(), remoteID: "folder-1")
        #expect(
            PathBarCommandRouter.resolve(rawInput: cloudURL.absoluteString, currentURL: baseDir, isLocalLocation: true)
                == .navigate(cloudURL)
        )
        #expect(
            PathBarCommandRouter.resolve(rawInput: "/usr/local", currentURL: baseDir, isLocalLocation: true)
                == .navigate(URL(fileURLWithPath: "/usr/local").standardizedFileURL)
        )
        #expect(
            PathBarCommandRouter.resolve(rawInput: "~", currentURL: baseDir, isLocalLocation: true)
                == .navigate(FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL)
        )
    }

    @Test("PathBarView.completePathPrefix completes child directories after a recognized command prefix")
    func commandPrefixTabCompletion() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-tab-cmd-\(UUID().uuidString)", isDirectory: true)
        let sourcesDir = tempRoot.appendingPathComponent("Sources", isDirectory: true)
        let scriptsDir = tempRoot.appendingPathComponent("Scripts", isDirectory: true)
        try fm.createDirectory(at: sourcesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: scriptsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let singleMatch = PathBarView.completePathPrefix("zed Sou", baseURL: tempRoot)
        #expect(singleMatch == "zed Sources/")

        let commonPrefixMatch = PathBarView.completePathPrefix("code S", baseURL: tempRoot)
        #expect(commonPrefixMatch == "code S")
    }

    // MARK: - 4. Chip Visibility & Popover Actions

    @Test("StatusBarPathView and PathBarView show Git chip for local Git status and hide for cloud, remote, archive, non-Git, and narrow widths")
    func chipVisibilityAndPopoverActions() {
        let repoRoot = URL(fileURLWithPath: "/tmp/demo-git-repo")
        let sampleStatus = GitRepositoryStatus(
            repositoryRoot: repoRoot,
            branchName: "main",
            modifiedFiles: [GitChangedFile(path: "Sources/App.swift", kind: .modified, statusCode: "M")],
            untrackedFiles: [GitChangedFile(path: "Sources/New.swift", kind: .untracked, statusCode: "?")],
            deletedFiles: [GitChangedFile(path: "Docs/Old.md", kind: .deleted, statusCode: "D")]
        )

        // StatusBarPathView
        let statusPath = StatusBarPathView(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        statusPath.configure(
            with: PanePathDisplayInfo(
                url: repoRoot,
                displayPath: repoRoot.path,
                editablePath: repoRoot.path,
                locationSymbol: "folder"
            )
        )
        statusPath.setGitStatus(sampleStatus)
        statusPath.layoutSubtreeIfNeeded()
        #expect(statusPath.isShowingGitStatusChip)

        // Narrow width hides chip
        statusPath.frame = NSRect(x: 0, y: 0, width: 140, height: 24)
        statusPath.layoutSubtreeIfNeeded()
        #expect(!statusPath.isShowingGitStatusChip)

        // Restore wide width and verify popover actions
        statusPath.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        statusPath.layoutSubtreeIfNeeded()
        #expect(statusPath.isShowingGitStatusChip)

        var openedTerminalURL: URL?
        var copiedBranch: String?
        statusPath.onOpenGitTerminal = { openedTerminalURL = $0 }
        statusPath.onCopyGitBranch = { copiedBranch = $0 }
        statusPath.toggleGitStatusPopover()

        let controller = statusPath.gitPopoverPresenterForTesting.activeController
        #expect(controller != nil)
        #expect(controller?.displayedModifiedCountForTesting == 1)
        #expect(controller?.displayedUntrackedCountForTesting == 1)
        #expect(controller?.displayedDeletedCountForTesting == 1)

        controller?.copyBranchName()
        #expect(copiedBranch == "main")
        #expect(NSPasteboard.general.string(forType: .string) == "main")

        statusPath.toggleGitStatusPopover()
        statusPath.gitPopoverPresenterForTesting.activeController?.openInTerminal()
        #expect(openedTerminalURL == repoRoot)

        // Switching to archive immediately hides chip
        let archiveURL = ArchiveLocationURL.make(archiveURL: URL(fileURLWithPath: "/tmp/test.zip"), internalPath: "")
        statusPath.configure(
            with: PanePathDisplayInfo(
                url: archiveURL,
                displayPath: "test.zip",
                editablePath: archiveURL.absoluteString,
                locationSymbol: "doc.zipper",
                isReadOnlyArchive: true
            )
        )
        statusPath.layoutSubtreeIfNeeded()
        #expect(!statusPath.isShowingGitStatusChip)

        // PathBarView
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 420, height: 28))
        pathBar.setURL(repoRoot)
        pathBar.setGitStatus(sampleStatus)
        pathBar.layoutSubtreeIfNeeded()
        #expect(pathBar.isShowingGitStatusChip)

        pathBar.frame = NSRect(x: 0, y: 0, width: 160, height: 28)
        pathBar.layoutSubtreeIfNeeded()
        #expect(!pathBar.isShowingGitStatusChip)

        pathBar.frame = NSRect(x: 0, y: 0, width: 420, height: 28)
        pathBar.setURL(CloudLocationURL.make(provider: .googleDrive, accountID: UUID(), remoteID: "root"))
        pathBar.layoutSubtreeIfNeeded()
        #expect(!pathBar.isShowingGitStatusChip)
    }
}
