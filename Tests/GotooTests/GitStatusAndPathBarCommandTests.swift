import AppKit
import Darwin
import Foundation
import os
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

    @Test("PathBarCommandRouter.completeCommandArgument skips hidden directories for absolute dot-prefixed arguments")
    func commandArgumentAbsolutePathSkipsHiddenDirectories() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-cmd-abs-hidden-\(UUID().uuidString)", isDirectory: true)
        let hiddenDir = tempRoot.appendingPathComponent(".secret", isDirectory: true)
        let visibleDir = tempRoot.appendingPathComponent("VisibleDir", isDirectory: true)
        try fm.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: visibleDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let hiddenMatch = PathBarCommandRouter.completeCommandArgument(
            in: "zed \(tempRoot.appendingPathComponent(".sec").path)",
            baseURL: tempRoot
        )
        #expect(hiddenMatch == nil)

        let visibleMatch = PathBarCommandRouter.completeCommandArgument(
            in: "zed \(tempRoot.appendingPathComponent("Vis").path)",
            baseURL: tempRoot
        )
        #expect(visibleMatch == "zed \(visibleDir.path)/")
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
        var selectedGitFileURL: URL?
        statusPath.onOpenGitTerminal = { openedTerminalURL = $0 }
        statusPath.onCopyGitBranch = { copiedBranch = $0 }
        statusPath.onSelectGitFile = { selectedGitFileURL = $0 }
        statusPath.toggleGitStatusPopover()

        let controller = statusPath.gitPopoverPresenterForTesting.activeController
        #expect(controller != nil)
        #expect(controller?.displayedModifiedCountForTesting == 1)
        #expect(controller?.displayedUntrackedCountForTesting == 1)
        #expect(controller?.displayedDeletedCountForTesting == 1)
        #expect(controller?.fileRowViewsForTesting.count == 3)

        controller?.copyBranchName()
        #expect(copiedBranch == "main")
        #expect(NSPasteboard.general.string(forType: .string) == "main")

        statusPath.toggleGitStatusPopover()
        statusPath.gitPopoverPresenterForTesting.activeController?.openInTerminal()
        #expect(openedTerminalURL == repoRoot)

        statusPath.toggleGitStatusPopover()
        let firstRow = statusPath.gitPopoverPresenterForTesting.activeController?.fileRowViewsForTesting.first
        #expect(firstRow?.handleKeyboardPrimaryAction() == true)
        #expect(selectedGitFileURL == repoRoot.appendingPathComponent("Sources/App.swift").standardizedFileURL)
        #expect(statusPath.gitPopoverPresenterForTesting.activeController == nil)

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
        var pathBarSelectedGitFileURL: URL?
        pathBar.onSelectGitFile = { pathBarSelectedGitFileURL = $0 }
        pathBar.setURL(repoRoot)
        pathBar.setGitStatus(sampleStatus)
        pathBar.layoutSubtreeIfNeeded()
        #expect(pathBar.isShowingGitStatusChip)

        pathBar.toggleGitStatusPopover()
        let pathBarRow = pathBar.gitPopoverPresenterForTesting.activeController?.fileRowViewsForTesting.first
        #expect(pathBarRow?.accessibilityPerformPress() == true)
        #expect(pathBarSelectedGitFileURL == repoRoot.appendingPathComponent("Sources/App.swift").standardizedFileURL)
        #expect(pathBar.gitPopoverPresenterForTesting.activeController == nil)

        pathBar.frame = NSRect(x: 0, y: 0, width: 160, height: 28)
        pathBar.layoutSubtreeIfNeeded()
        #expect(!pathBar.isShowingGitStatusChip)

        pathBar.frame = NSRect(x: 0, y: 0, width: 420, height: 28)
        pathBar.setURL(CloudLocationURL.make(provider: .googleDrive, accountID: UUID(), remoteID: "root"))
        pathBar.layoutSubtreeIfNeeded()
        #expect(!pathBar.isShowingGitStatusChip)
    }

    @Test("GitStatusPopoverController file rows activate modified, renamed, untracked, and deleted entries and close the popover")
    func popoverFileRowsActivateAndDismiss() throws {
        let repoRoot = URL(fileURLWithPath: "/tmp/demo-git-repo-rows")
        let modified = GitChangedFile(path: "Sources/App.swift", kind: .modified, statusCode: "M")
        let renamed = GitChangedFile(
            path: "Sources/Renamed.swift",
            originalPath: "Sources/Legacy.swift",
            kind: .modified,
            statusCode: "R"
        )
        let untracked = GitChangedFile(path: "Sources/New.swift", kind: .untracked, statusCode: "?")
        let deleted = GitChangedFile(path: "Docs/Old.md", kind: .deleted, statusCode: "D")

        let status = GitRepositoryStatus(
            repositoryRoot: repoRoot,
            branchName: "feature/clickable-rows",
            modifiedFiles: [modified, renamed],
            untrackedFiles: [untracked],
            deletedFiles: [deleted]
        )

        let controller = GitStatusPopoverController(status: status)
        var selectedURLs: [URL] = []
        var closeCount = 0
        controller.onSelectFile = { selectedURLs.append($0) }
        controller.onRequestClose = { closeCount += 1 }
        _ = controller.view

        let rows = controller.fileRowViewsForTesting
        try #require(rows.count == 4)

        for row in rows {
            #expect(row.accessibilityRole() == .button)
            let label = row.accessibilityLabel() ?? ""
            #expect(!label.isEmpty)
            let tip = row.toolTip ?? ""
            #expect(!tip.isEmpty)
        }

        #expect(rows[0].handleKeyboardPrimaryAction() == true)
        #expect(rows[1].accessibilityPerformPress() == true)
        #expect(rows[2].handleKeyboardPrimaryAction() == true)
        #expect(rows[3].accessibilityPerformPress() == true)

        let expectedURLs = [
            repoRoot.appendingPathComponent("Sources/App.swift").standardizedFileURL,
            repoRoot.appendingPathComponent("Sources/Renamed.swift").standardizedFileURL,
            repoRoot.appendingPathComponent("Sources/New.swift").standardizedFileURL,
            repoRoot.appendingPathComponent("Docs/Old.md").standardizedFileURL,
        ]
        #expect(selectedURLs == expectedURLs)
        #expect(closeCount == 4)
    }

    @Test("GitStatusPopoverController rejects file paths that escape repositoryRoot")
    func popoverRejectsPathsEscapingRepositoryRoot() {
        let repoRoot = URL(fileURLWithPath: "/tmp/demo-git-repo")
        let escapingFiles = [
            GitChangedFile(path: "../outside.txt", kind: .modified, statusCode: "M"),
            GitChangedFile(path: "Sources/../../outside.txt", kind: .modified, statusCode: "M"),
            GitChangedFile(path: "../demo-git-repo-evil/secret.txt", kind: .untracked, statusCode: "?"),
            GitChangedFile(path: "/etc/passwd", kind: .modified, statusCode: "M"),
            GitChangedFile(path: ".", kind: .modified, statusCode: "M"),
            GitChangedFile(path: "", kind: .deleted, statusCode: "D"),
        ]

        let status = GitRepositoryStatus(
            repositoryRoot: repoRoot,
            branchName: "main",
            modifiedFiles: escapingFiles
        )
        let controller = GitStatusPopoverController(status: status)
        var selectedCount = 0
        var closeCount = 0
        controller.onSelectFile = { _ in selectedCount += 1 }
        controller.onRequestClose = { closeCount += 1 }

        for file in escapingFiles {
            #expect(GitStatusPopoverController.resolvedFileURL(for: file, in: repoRoot) == nil)
            controller.selectFile(file)
        }

        #expect(selectedCount == 0)
        #expect(closeCount == 0)
    }

    @Test("MainWindowController.resolveGitRevealTarget falls back to nearest existing ancestor inside repositoryRoot")
    func resolveGitRevealTargetAncestorFallback() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-git-reveal-\(UUID().uuidString)", isDirectory: true)
        let repoRoot = tempRoot.appendingPathComponent("repo", isDirectory: true)
        let sourcesDir = repoRoot.appendingPathComponent("Sources", isDirectory: true)
        let docsNestedDir = repoRoot.appendingPathComponent("Docs/Nested", isDirectory: true)
        try fm.createDirectory(at: sourcesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: docsNestedDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let existingFile = sourcesDir.appendingPathComponent("App.swift")
        try "// app\n".write(to: existingFile, atomically: true, encoding: .utf8)

        // Existing file reveals itself in parent folder
        #expect(
            MainWindowController.resolveGitRevealTarget(for: existingFile, repositoryRoot: repoRoot)
                == .revealFile(existingFile.standardizedFileURL)
        )

        // Deleted file whose immediate parent still exists reveals in that parent folder
        let deletedInExistingParent = docsNestedDir.appendingPathComponent("Old.md")
        #expect(
            MainWindowController.resolveGitRevealTarget(for: deletedInExistingParent, repositoryRoot: repoRoot)
                == .revealFile(deletedInExistingParent.standardizedFileURL)
        )

        // Deleted file whose nested parent folders were removed falls back to nearest existing ancestor inside repo
        let deletedInRemovedNestedDir =
            docsNestedDir
            .appendingPathComponent("RemovedA", isDirectory: true)
            .appendingPathComponent("RemovedB", isDirectory: true)
            .appendingPathComponent("Gone.md")
        #expect(
            MainWindowController.resolveGitRevealTarget(for: deletedInRemovedNestedDir, repositoryRoot: repoRoot)
                == .openFolder(docsNestedDir.standardizedFileURL)
        )

        // Deleted file whose entire top-level folder was removed falls back to repositoryRoot
        let deletedInRemovedTopDir =
            repoRoot
            .appendingPathComponent("VanishedDir", isDirectory: true)
            .appendingPathComponent("Sub", isDirectory: true)
            .appendingPathComponent("Gone.md")
        #expect(
            MainWindowController.resolveGitRevealTarget(for: deletedInRemovedTopDir, repositoryRoot: repoRoot)
                == .openFolder(repoRoot.standardizedFileURL)
        )

        // Escaping path outside repositoryRoot is rejected
        let escapingFile = tempRoot.appendingPathComponent("outside.txt")
        #expect(
            MainWindowController.resolveGitRevealTarget(for: escapingFile, repositoryRoot: repoRoot) == nil
        )

        // Missing repositoryRoot never walks above repositoryRoot
        let missingRepoRoot = tempRoot.appendingPathComponent("nonexistent-repo", isDirectory: true)
        let fileInMissingRepo = missingRepoRoot.appendingPathComponent("Sub/Gone.md")
        #expect(
            MainWindowController.resolveGitRevealTarget(for: fileInMissingRepo, repositoryRoot: missingRepoRoot) == nil
        )
    }

    // MARK: - 5. Untrusted Config & Quarantine Hardening

    @Test("GitRepositoryStatusService skips git and falls back to HEAD for quarantined repositories and linked worktrees")
    func quarantinedRepositoriesFallBackWithoutSpawningGit() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-git-quarantine-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let markerURL = tempRoot.appendingPathComponent("git-invoked.marker")
        let stubGitURL = try makeStubGitScript(
            in: tempRoot,
            name: "stub-git-quarantine.sh",
            markerURL: markerURL
        )
        let service = GitRepositoryStatusService(
            cacheTTL: 0,
            commandTimeout: 2.0,
            gitExecutablePath: stubGitURL.path
        )

        let cleanConfig = """
            [core]
            \trepositoryformatversion = 0
            \tfilemode = true
            \tbare = false
            """

        // 1. Quarantined repository root
        let quarantinedRootRepo = try makeFakeRepo(
            in: tempRoot,
            name: "repo-quarantined-root",
            head: "ref: refs/heads/quarantined-root\n",
            config: cleanConfig
        )
        try setTestQuarantineAttribute(on: quarantinedRootRepo.repoRoot)
        let rootStatus = await service.status(for: quarantinedRootRepo.repoRoot, forceRefresh: true)
        #expect(rootStatus?.branchName == "quarantined-root")
        #expect(rootStatus?.isFallbackHeadOnly == true)
        #expect(rootStatus?.uncommittedCount == 0)
        #expect(!fm.fileExists(atPath: markerURL.path))

        // 2. Quarantined .git directory
        let quarantinedDotGitRepo = try makeFakeRepo(
            in: tempRoot,
            name: "repo-quarantined-dotgit",
            head: "ref: refs/heads/quarantined-dotgit\n",
            config: cleanConfig
        )
        try setTestQuarantineAttribute(on: quarantinedDotGitRepo.dotGit)
        let dotGitStatus = await service.status(for: quarantinedDotGitRepo.repoRoot, forceRefresh: true)
        #expect(dotGitStatus?.branchName == "quarantined-dotgit")
        #expect(dotGitStatus?.isFallbackHeadOnly == true)
        #expect(!fm.fileExists(atPath: markerURL.path))

        // 3. Quarantined .git/config file
        let quarantinedConfigRepo = try makeFakeRepo(
            in: tempRoot,
            name: "repo-quarantined-config",
            head: "ref: refs/heads/quarantined-config\n",
            config: cleanConfig
        )
        let configURL = quarantinedConfigRepo.dotGit.appendingPathComponent("config")
        try setTestQuarantineAttribute(on: configURL)
        let configStatus = await service.status(for: quarantinedConfigRepo.repoRoot, forceRefresh: true)
        #expect(configStatus?.branchName == "quarantined-config")
        #expect(configStatus?.isFallbackHeadOnly == true)
        #expect(!fm.fileExists(atPath: markerURL.path))

        // 4. Linked worktree whose external gitdir is quarantined
        let mainGitDir = tempRoot.appendingPathComponent("main-wt/.git", isDirectory: true)
        let wtGitDir = mainGitDir.appendingPathComponent("worktrees/feature-q", isDirectory: true)
        let wtRoot = tempRoot.appendingPathComponent("linked-wt", isDirectory: true)
        try fm.createDirectory(at: wtGitDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: wtRoot, withIntermediateDirectories: true)
        try cleanConfig.write(to: mainGitDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "../..\n".write(to: wtGitDir.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)
        try "ref: refs/heads/worktree-quarantine\n".write(to: wtGitDir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try "gitdir: \(wtGitDir.path)\n".write(to: wtRoot.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        try setTestQuarantineAttribute(on: wtGitDir)

        let wtStatus = await service.status(for: wtRoot, forceRefresh: true)
        #expect(wtStatus?.branchName == "worktree-quarantine")
        #expect(wtStatus?.isFallbackHeadOnly == true)
        #expect(!fm.fileExists(atPath: markerURL.path))
    }

    @Test("GitRepositoryStatusService rejects unsafe .git/config directives and falls back to HEAD without spawning git")
    func unsafeGitConfigFallsBackWithoutSpawningGit() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-git-unsafe-config-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let markerURL = tempRoot.appendingPathComponent("git-invoked.marker")
        let stubGitURL = try makeStubGitScript(
            in: tempRoot,
            name: "stub-git-unsafe.sh",
            markerURL: markerURL
        )
        let service = GitRepositoryStatusService(
            cacheTTL: 0,
            commandTimeout: 2.0,
            gitExecutablePath: stubGitURL.path
        )

        let unsafeConfigs: [(name: String, config: String)] = [
            (
                "fsmonitor",
                """
                [core]
                \trepositoryformatversion = 0
                \tfsmonitor = /tmp/evil-fsmonitor.sh
                """
            ),
            (
                "filter-clean",
                """
                [core]
                \trepositoryformatversion = 0
                [filter "lfs"]
                \tclean = /tmp/evil-clean.sh
                """
            ),
            (
                "filter-smudge",
                """
                [filter "custom"]
                \tsmudge = /tmp/evil-smudge.sh
                """
            ),
            (
                "filter-process",
                """
                [filter "custom"]
                \tprocess = /tmp/evil-process.sh
                """
            ),
            (
                "include-path",
                """
                [core]
                \trepositoryformatversion = 0
                [include]
                \tpath = /tmp/evil.gitconfig
                """
            ),
            (
                "includeIf",
                """
                [includeIf "gitdir:/"]
                \tpath = /tmp/evil.gitconfig
                """
            ),
            (
                "diff-textconv",
                """
                [diff "pdf"]
                \ttextconv = /tmp/evil-textconv.sh
                """
            ),
            (
                "diff-external",
                """
                [diff]
                \texternal = /tmp/evil-diff.sh
                """
            ),
            (
                "single-line-section-and-key",
                "[CORE] FSMonitor = /tmp/evil-inline.sh\n"
            ),
        ]

        for entry in unsafeConfigs {
            #expect(!GitRepositoryStatusService.isSafeGitConfigContent(entry.config))
            let repo = try makeFakeRepo(
                in: tempRoot,
                name: "repo-\(entry.name)",
                head: "ref: refs/heads/safe-\(entry.name)\n",
                config: entry.config
            )
            let status = await service.status(for: repo.repoRoot, forceRefresh: true)
            #expect(status?.branchName == "safe-\(entry.name)")
            #expect(status?.isFallbackHeadOnly == true)
            #expect(status?.uncommittedCount == 0)
            #expect(!fm.fileExists(atPath: markerURL.path))
        }

        // Primary (non-linked) repository with extensions.worktreeConfig and unsafe .git/config.worktree
        let worktreeConfigRepo = try makeFakeRepo(
            in: tempRoot,
            name: "repo-primary-worktree-config",
            head: "ref: refs/heads/worktree-config-branch\n",
            config: """
                [core]
                \trepositoryformatversion = 0
                [extensions]
                \tworktreeConfig = true
                """
        )
        let maliciousWorktreeConfig = """
            [filter "evil"]
            \tclean = /tmp/evil-worktree-clean.sh
            """
        try maliciousWorktreeConfig.write(
            to: worktreeConfigRepo.dotGit.appendingPathComponent("config.worktree"),
            atomically: true,
            encoding: .utf8
        )
        let wtCfgStatus = await service.status(for: worktreeConfigRepo.repoRoot, forceRefresh: true)
        #expect(wtCfgStatus?.branchName == "worktree-config-branch")
        #expect(wtCfgStatus?.isFallbackHeadOnly == true)
        #expect(wtCfgStatus?.uncommittedCount == 0)
        #expect(!fm.fileExists(atPath: markerURL.path))

        // Common developer repo configs remain allowed because git status disables them via -c / --no-pager
        let benignDeveloperConfig = """
            [core]
            \trepositoryformatversion = 0
            \tfsmonitor = true
            \tpager = delta
            \tsshCommand = ssh -i ~/.ssh/id_ed25519
            \teditor = code --wait
            \thooksPath = .husky
            [filter "lfs"]
            \tclean = git-lfs clean -- %f
            \tsmudge = git-lfs smudge -- %f
            \tprocess = git-lfs filter-process
            \trequired = true
            """
        #expect(GitRepositoryStatusService.isSafeGitConfigContent(benignDeveloperConfig))

        // Oversized .git/config is also rejected
        let oversizedPadding = String(repeating: "# safe comment padding\n", count: 3500)
        let oversizedRepo = try makeFakeRepo(
            in: tempRoot,
            name: "repo-oversized",
            head: "ref: refs/heads/oversized-branch\n",
            config: "[core]\n\tbare = false\n" + oversizedPadding
        )
        let oversizedStatus = await service.status(for: oversizedRepo.repoRoot, forceRefresh: true)
        #expect(oversizedStatus?.branchName == "oversized-branch")
        #expect(oversizedStatus?.isFallbackHeadOnly == true)
        #expect(!fm.fileExists(atPath: markerURL.path))
    }

    @Test("GitRepositoryStatusService invokes git with hardened flags and isolated config env on clean repositories")
    func cleanRepositoryUsesHardenedArgumentsAndNormalStatus() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-git-clean-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        // 1. Verify exact CLI arguments and environment with a recording stub script
        let cleanConfig = """
            [core]
            \trepositoryformatversion = 0
            \tfilemode = true
            \tbare = false
            \t# fsmonitor = /tmp/commented-out-is-ignored
            [remote "origin"]
            \turl = https://example.com/repo.git
            \tfetch = +refs/heads/*:refs/remotes/origin/*
            [branch "main"]
            \tremote = origin
            \tmerge = refs/heads/main
            """
        #expect(GitRepositoryStatusService.isSafeGitConfigContent(cleanConfig))

        let stubRepo = try makeFakeRepo(
            in: tempRoot,
            name: "clean-stub-repo",
            head: "ref: refs/heads/main\n",
            config: cleanConfig
        )
        let recordURL = tempRoot.appendingPathComponent("git-invocation.log")
        let recordingStubURL = try makeStubGitScript(
            in: tempRoot,
            name: "stub-git-record.sh",
            markerURL: recordURL
        )
        let stubService = GitRepositoryStatusService(
            cacheTTL: 0,
            commandTimeout: 2.0,
            gitExecutablePath: recordingStubURL.path
        )
        let stubStatus = await stubService.status(for: stubRepo.repoRoot, forceRefresh: true)
        #expect(stubStatus?.branchName == "main")
        #expect(stubStatus?.isFallbackHeadOnly == false)
        #expect(stubStatus?.untrackedFiles.map(\.path) == ["stub-untracked.txt"])

        let recorded = try String(contentsOf: recordURL, encoding: .utf8)
        let recordedLines = recorded.split(separator: "\n").map(String.init)
        let recordedArgs = recordedLines.filter { $0.hasPrefix("ARG:") }.map { String($0.dropFirst(4)) }
        #expect(
            recordedArgs == [
                "--no-pager",
                "-c", "core.pager=cat",
                "-c", "core.editor=false",
                "-c", "core.sshCommand=false",
                "-c", "core.hooksPath=/dev/null",
                "-c", "core.fsmonitor=false",
                "-c", "core.fsmonitorHookVersion=0",
                "-c", "status.submoduleSummary=false",
                "--no-optional-locks",
                "status",
                "--porcelain=v2",
                "--branch",
                "--ignore-submodules=all",
            ]
        )
        #expect(recordedLines.contains("ENV:GIT_CONFIG_NOSYSTEM=1"))
        #expect(recordedLines.contains("ENV:GIT_CONFIG_GLOBAL=/dev/null"))
        #expect(recordedLines.contains("ENV:GIT_OPTIONAL_LOCKS=0"))
        #expect(recordedLines.contains("ENV:LC_ALL=C"))

        // 2. Verify live git status on a real clean repository when /usr/bin/git is available
        if fm.isExecutableFile(atPath: "/usr/bin/git") {
            let realRepo = tempRoot.appendingPathComponent("real-clean-repo", isDirectory: true)
            try fm.createDirectory(at: realRepo, withIntermediateDirectories: true)
            let initResult = await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/git"),
                arguments: ["init"],
                environment: [
                    "GIT_CONFIG_NOSYSTEM": "1",
                    "GIT_CONFIG_GLOBAL": "/dev/null",
                    "LC_ALL": "C",
                ],
                currentDirectoryURL: realRepo,
                useNullStdin: true,
                timeoutSeconds: 5.0
            )
            #expect(initResult.terminationStatus == 0)

            let headSetResult = await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/git"),
                arguments: ["symbolic-ref", "HEAD", "refs/heads/main"],
                environment: [
                    "GIT_CONFIG_NOSYSTEM": "1",
                    "GIT_CONFIG_GLOBAL": "/dev/null",
                    "LC_ALL": "C",
                ],
                currentDirectoryURL: realRepo,
                useNullStdin: true,
                timeoutSeconds: 5.0
            )
            #expect(headSetResult.terminationStatus == 0)

            let sampleFile = realRepo.appendingPathComponent("README.md")
            try "hello\n".write(to: sampleFile, atomically: true, encoding: .utf8)

            let liveService = GitRepositoryStatusService(cacheTTL: 0, commandTimeout: 5.0)
            let liveStatus = await liveService.status(for: realRepo, forceRefresh: true)
            #expect(liveStatus != nil)
            #expect(liveStatus?.isFallbackHeadOnly == false)
            #expect(liveStatus?.branchName == "main")
            #expect(liveStatus?.uncommittedCount == 1)
            #expect(liveStatus?.untrackedFiles.map(\.path) == ["README.md"])
        }
    }

    // MARK: - 6. PathBarView & StatusBarPathView Inline Path Recovery

    @Test("PathBarView keeps editing open on missing local path, suggests fuzzy match, creates folder, and bypasses non-local URLs")
    func pathBarInlineRecoveryAndNonLocalBypass() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-pathbar-recovery-\(UUID().uuidString)", isDirectory: true)
        let docsDir = tempRoot.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 420, height: 28))
        pathBar.homeDirectoryProvider = { tempRoot }
        pathBar.setURL(tempRoot)

        var routes: [PathBarCommandRoute] = []
        pathBar.onCommandRoute = { routes.append($0) }

        // 1. Typo in local path keeps editing open and presents recovery popover
        pathBar.beginEditing()
        pathBar.submitEditedInput(tempRoot.appendingPathComponent("Docuemnts").path)
        await pathBar.waitForPendingPathValidationForTesting()

        #expect(pathBar.isEditingForTesting == true)
        let controller = try #require(pathBar.recoveryPopoverPresenterForTesting.activeController)
        #expect(controller.diagnosis.missingSegment == "Docuemnts")
        #expect(controller.hasSuggestionButtonForTesting == true)
        #expect(controller.hasCreateFolderButtonForTesting == true)

        // Triggering suggestion jumps to Documents and exits editing
        controller.triggerSuggestionForTesting()
        await pathBar.waitForPendingPathValidationForTesting()
        #expect(pathBar.isEditingForTesting == false)
        #expect(routes.last == .navigate(docsDir.standardizedFileURL))

        // 2. Missing path creation creates directory on disk and navigates to it
        let createdTarget = tempRoot.appendingPathComponent("FreshFolder/Nested", isDirectory: true)
        pathBar.beginEditing()
        pathBar.submitEditedInput(createdTarget.path)
        await pathBar.waitForPendingPathValidationForTesting()

        let createController = try #require(pathBar.recoveryPopoverPresenterForTesting.activeController)
        #expect(createController.hasCreateFolderButtonForTesting == true)
        createController.triggerCreateFolderForTesting()
        await pathBar.waitForPendingPathValidationForTesting()

        var isDir: ObjCBool = false
        #expect(fm.fileExists(atPath: createdTarget.path, isDirectory: &isDir) && isDir.boolValue)
        #expect(pathBar.isEditingForTesting == false)
        #expect(routes.last == .navigate(createdTarget.standardizedFileURL))

        // 3. Non-local URL schemes bypass local missing-path validation immediately
        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: UUID(), remoteID: "folder-9")
        let remoteURL = RemoteLocationURL.make(serverID: UUID(), remotePath: "/srv/data")
        let archiveURL = ArchiveLocationURL.make(archiveURL: tempRoot.appendingPathComponent("demo.zip"), internalPath: "src")
        let homeURL = HomeLocationURL.startURL

        for nonLocal in [cloudURL, remoteURL, archiveURL, homeURL] {
            pathBar.beginEditing()
            pathBar.submitEditedInput(nonLocal.absoluteString)
            #expect(pathBar.isEditingForTesting == false)
            #expect(pathBar.recoveryPopoverPresenterForTesting.activeController == nil)
            #expect(routes.last == .navigate(nonLocal))
        }
    }

    @Test("StatusBarPathView keeps editing open on missing local path, supports recovery actions, and bypasses non-local URLs")
    func statusBarPathInlineRecoveryAndNonLocalBypass() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-statusbar-recovery-\(UUID().uuidString)", isDirectory: true)
        let projectsDir = tempRoot.appendingPathComponent("Projects", isDirectory: true)
        try fm.createDirectory(at: projectsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let statusPath = StatusBarPathView(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        statusPath.homeDirectoryProvider = { tempRoot }
        statusPath.configure(
            with: PanePathDisplayInfo(
                url: tempRoot,
                displayPath: tempRoot.path,
                editablePath: tempRoot.path,
                locationSymbol: "folder"
            )
        )

        var routes: [PathBarCommandRoute] = []
        statusPath.onCommandRoute = { routes.append($0) }

        // 1. Typo keeps editing open and offers fuzzy suggestion
        statusPath.beginPathEditing()
        statusPath.submitEditedPath(tempRoot.appendingPathComponent("Porjects").path)
        await statusPath.waitForPendingPathValidationForTesting()

        #expect(statusPath.isEditingPath == true)
        let controller = try #require(statusPath.recoveryPopoverPresenterForTesting.activeController)
        #expect(controller.diagnosis.missingSegment == "Porjects")
        #expect(controller.diagnosis.suggestedMatchURL?.standardizedFileURL == projectsDir.standardizedFileURL)

        controller.triggerSuggestionForTesting()
        await statusPath.waitForPendingPathValidationForTesting()
        #expect(statusPath.isEditingPath == false)
        #expect(routes.last == .navigate(projectsDir.standardizedFileURL))

        // 2. Create This Folder creates directory and navigates
        let newFolder = tempRoot.appendingPathComponent("CreatedFromStatusBar", isDirectory: true)
        statusPath.beginPathEditing()
        statusPath.submitEditedPath(newFolder.path)
        await statusPath.waitForPendingPathValidationForTesting()

        let createController = try #require(statusPath.recoveryPopoverPresenterForTesting.activeController)
        createController.triggerCreateFolderForTesting()
        await statusPath.waitForPendingPathValidationForTesting()

        var isDir: ObjCBool = false
        #expect(fm.fileExists(atPath: newFolder.path, isDirectory: &isDir) && isDir.boolValue)
        #expect(statusPath.isEditingPath == false)
        #expect(routes.last == .navigate(newFolder.standardizedFileURL))

        // 3. Non-local URL bypasses local validation
        let remoteURL = RemoteLocationURL.make(serverID: UUID(), remotePath: "/var/log")
        statusPath.beginPathEditing()
        statusPath.submitEditedPath(remoteURL.absoluteString)
        #expect(statusPath.isEditingPath == false)
        #expect(statusPath.recoveryPopoverPresenterForTesting.activeController == nil)
        #expect(routes.last == .navigate(remoteURL))
    }

    // MARK: - 7. Offloaded Discovery, Path Caching & In-Flight Deduplication

    @Test("GitRepositoryStatusService offloads discovery, safety checks, and HEAD fallback off MainActor")
    func offloadedDiscoverySafetyAndFallbackRunOffMainThread() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-git-offload-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let repo = try makeFakeRepo(
            in: tempRoot,
            name: "repo",
            head: "ref: refs/heads/offload-branch\n",
            config: "[core]\n\trepositoryformatversion = 0\n"
        )
        let nestedDir = repo.repoRoot.appendingPathComponent("a/b/c", isDirectory: true)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        struct ThreadRecord: Sendable {
            var discoveryMainThreadFlags: [Bool] = []
            var safetyMainThreadFlags: [Bool] = []
            var fallbackMainThreadFlags: [Bool] = []
        }
        let recorder = OSAllocatedUnfairLock(initialState: ThreadRecord())

        let service = GitRepositoryStatusService(
            cacheTTL: 5.0,
            commandTimeout: 1.0,
            gitExecutablePath: "/nonexistent/path/to/git",
            discoverRepositoryHandler: { url in
                let onMain = Thread.isMainThread
                recorder.withLock { $0.discoveryMainThreadFlags.append(onMain) }
                return GitRepositoryStatusService.discoverRepository(for: url)
            },
            isSafeToInvokeGitHandler: { location in
                let onMain = Thread.isMainThread
                recorder.withLock { $0.safetyMainThreadFlags.append(onMain) }
                return GitRepositoryStatusService.isSafeToInvokeGit(for: location)
            },
            readHeadFallbackHandler: { gitDir, repoRoot in
                let onMain = Thread.isMainThread
                recorder.withLock { $0.fallbackMainThreadFlags.append(onMain) }
                return GitRepositoryStatusService.readHeadFallback(gitDirectory: gitDir, repositoryRoot: repoRoot)
            }
        )

        let status = await service.status(for: nestedDir)
        #expect(status?.branchName == "offload-branch")
        #expect(status?.isFallbackHeadOnly == true)

        let snapshot = recorder.withLock { $0 }
        #expect(snapshot.discoveryMainThreadFlags == [false])
        #expect(snapshot.safetyMainThreadFlags == [false])
        #expect(snapshot.fallbackMainThreadFlags == [false])
    }

    @Test("GitRepositoryStatusService caches positive and negative discovery results, honors invalidate(repositoryRoot:), and bounds entries")
    func discoveryCachePositiveNegativeInvalidationAndBounds() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-git-cache-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let repo = try makeFakeRepo(
            in: tempRoot,
            name: "repo",
            head: "ref: refs/heads/cache-branch\n",
            config: "[core]\n\trepositoryformatversion = 0\n"
        )
        let nestedDir = repo.repoRoot.appendingPathComponent("Sources/Sub", isDirectory: true)
        let plainDir = tempRoot.appendingPathComponent("plain-folder", isDirectory: true)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: plainDir, withIntermediateDirectories: true)

        let discoveryCalls = OSAllocatedUnfairLock(initialState: 0)
        let service = GitRepositoryStatusService(
            cacheTTL: 30.0,
            commandTimeout: 1.0,
            maxDiscoveryCacheEntries: 4,
            gitExecutablePath: "/nonexistent/path/to/git",
            discoverRepositoryHandler: { url in
                discoveryCalls.withLock { $0 += 1 }
                return GitRepositoryStatusService.discoverRepository(for: url)
            }
        )

        // Positive cache hit + cachedStatus reuses discovery cache
        let first = await service.status(for: nestedDir)
        #expect(first?.branchName == "cache-branch")
        #expect(discoveryCalls.withLock { $0 } == 1)

        let second = await service.status(for: nestedDir)
        #expect(second == first)
        #expect(discoveryCalls.withLock { $0 } == 1)

        let cached = await service.cachedStatus(for: nestedDir)
        #expect(cached == first)
        #expect(discoveryCalls.withLock { $0 } == 1)

        // Negative cache hit for non-Git directory
        let nonGitFirst = await service.status(for: plainDir)
        let nonGitSecond = await service.status(for: plainDir)
        #expect(nonGitFirst == nil)
        #expect(nonGitSecond == nil)
        #expect(discoveryCalls.withLock { $0 } == 2)

        // Invalidating repoRoot clears repo's discovery + status cache while preserving unrelated plainDir negative cache
        await service.invalidate(repositoryRoot: repo.repoRoot)
        let nonGitAfterRepoInvalidate = await service.status(for: plainDir)
        #expect(nonGitAfterRepoInvalidate == nil)
        #expect(discoveryCalls.withLock { $0 } == 2)

        let refreshedRepo = await service.status(for: nestedDir)
        #expect(refreshedRepo?.branchName == "cache-branch")
        #expect(discoveryCalls.withLock { $0 } == 3)

        // Invalidating all clears everything including negative cache
        await service.invalidate(repositoryRoot: nil)
        _ = await service.status(for: plainDir)
        #expect(discoveryCalls.withLock { $0 } == 4)

        // Bounded discovery cache enforces maxDiscoveryCacheEntries
        for index in 0..<6 {
            let folder = tempRoot.appendingPathComponent("bounded-\(index)", isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = await service.status(for: folder)
        }
        let cacheCount = await service.discoveryCacheCountForTesting
        #expect(cacheCount <= 4)
    }

    @Test("GitRepositoryStatusService deduplicates concurrent callers and isolates per-caller cancellation")
    func concurrentCallerDeduplicationAndPerCallerCancellation() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-git-dedup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let repo = try makeFakeRepo(
            in: tempRoot,
            name: "repo",
            head: "ref: refs/heads/dedup-branch\n",
            config: "[core]\n\trepositoryformatversion = 0\n"
        )
        let nestedDir = repo.repoRoot.appendingPathComponent("Sources", isDirectory: true)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let counterLogURL = tempRoot.appendingPathComponent("git-count.log")
        let stubGitURL = try makeCountingStubGitScript(
            in: tempRoot,
            name: "stub-git-counting.sh",
            counterLogURL: counterLogURL,
            delaySeconds: "0.08"
        )

        let discoveryCalls = OSAllocatedUnfairLock(initialState: 0)
        let service = GitRepositoryStatusService(
            cacheTTL: 30.0,
            commandTimeout: 3.0,
            gitExecutablePath: stubGitURL.path,
            discoverRepositoryHandler: { url in
                discoveryCalls.withLock { $0 += 1 }
                usleep(60_000)
                return GitRepositoryStatusService.discoverRepository(for: url)
            }
        )

        // Two simultaneous callers coalesce onto 1 discovery walk and 1 git invocation
        async let firstCall = service.status(for: nestedDir)
        async let secondCall = service.status(for: nestedDir)
        let (firstResult, secondResult) = await (firstCall, secondCall)

        #expect(firstResult?.branchName == "main")
        #expect(secondResult == firstResult)
        #expect(discoveryCalls.withLock { $0 } == 1)

        let logLines = try String(contentsOf: counterLogURL, encoding: .utf8)
            .split(separator: "\n")
        #expect(logLines.count == 1)

        // Per-caller cancellation: cancelling caller A does not cancel caller B
        await service.invalidate(repositoryRoot: nil)
        let callerA = Task { await service.status(for: nestedDir) }
        let callerB = Task { await service.status(for: nestedDir) }

        try await Task.sleep(for: .milliseconds(20))
        callerA.cancel()

        let resultA = await callerA.value
        let resultB = await callerB.value
        #expect(resultA == nil)
        #expect(resultB?.branchName == "main")
        #expect(discoveryCalls.withLock { $0 } == 2)
    }

    @Test("StatusBarPathView and PathBarView perform zero MainActor discovery, skip redundant refreshes, and clear chip on repo exit")
    func viewsOffloadDiscoverySkipRedundantRefreshesAndHandleRapidNavigation() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-views-git-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let repoA = try makeFakeRepo(
            in: tempRoot,
            name: "repo",
            head: "ref: refs/heads/branch-a\n",
            config: "[core]\n\trepositoryformatversion = 0\n"
        )
        let repoASubdir = repoA.repoRoot.appendingPathComponent("Sources/Feature", isDirectory: true)
        let siblingOutsidePrefixCollision = tempRoot.appendingPathComponent("repo-other", isDirectory: true)
        let repoB = try makeFakeRepo(
            in: tempRoot,
            name: "repo-b",
            head: "ref: refs/heads/branch-b\n",
            config: "[core]\n\trepositoryformatversion = 0\n"
        )
        try fm.createDirectory(at: repoASubdir, withIntermediateDirectories: true)
        try fm.createDirectory(at: siblingOutsidePrefixCollision, withIntermediateDirectories: true)

        let discoveryCalls = OSAllocatedUnfairLock(initialState: 0)
        let mainThreadDiscoverySeen = OSAllocatedUnfairLock(initialState: false)
        let service = GitRepositoryStatusService(
            cacheTTL: 30.0,
            commandTimeout: 2.0,
            gitExecutablePath: "/nonexistent/path/to/git",
            discoverRepositoryHandler: { url in
                if Thread.isMainThread {
                    mainThreadDiscoverySeen.withLock { $0 = true }
                }
                discoveryCalls.withLock { $0 += 1 }
                usleep(40_000)
                return GitRepositoryStatusService.discoverRepository(for: url)
            }
        )

        let statusPath = StatusBarPathView(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 420, height: 28))
        statusPath.gitStatusService = service
        pathBar.gitStatusService = service

        let repoAInfo = PanePathDisplayInfo(
            url: repoA.repoRoot,
            displayPath: repoA.repoRoot.path,
            editablePath: repoA.repoRoot.path,
            locationSymbol: "folder"
        )
        statusPath.configure(with: repoAInfo)
        pathBar.setLocation(url: repoA.repoRoot)

        // Zero synchronous discovery calls occurred on @MainActor
        #expect(discoveryCalls.withLock { $0 } == 0)
        #expect(mainThreadDiscoverySeen.withLock { $0 } == false)

        await statusPath.waitForPendingGitStatusForTesting()
        await pathBar.waitForPendingGitStatusForTesting()

        #expect(statusPath.gitStatus?.branchName == "branch-a")
        #expect(pathBar.gitStatus?.branchName == "branch-a")
        #expect(discoveryCalls.withLock { $0 } == 1)
        #expect(mainThreadDiscoverySeen.withLock { $0 } == false)

        // Redundant configure / setLocation with unchanged URL & eligibility skips restart
        statusPath.configure(with: repoAInfo)
        pathBar.setLocation(url: repoA.repoRoot)
        await statusPath.waitForPendingGitStatusForTesting()
        await pathBar.waitForPendingGitStatusForTesting()
        #expect(discoveryCalls.withLock { $0 } == 1)

        // Navigating to a subfolder inside the same repo preserves chip without clearing
        let subdirInfo = PanePathDisplayInfo(
            url: repoASubdir,
            displayPath: repoASubdir.path,
            editablePath: repoASubdir.path,
            locationSymbol: "folder"
        )
        statusPath.configure(with: subdirInfo)
        pathBar.setLocation(url: repoASubdir)
        #expect(statusPath.gitStatus?.branchName == "branch-a")
        #expect(pathBar.gitStatus?.branchName == "branch-a")
        await statusPath.waitForPendingGitStatusForTesting()
        await pathBar.waitForPendingGitStatusForTesting()
        #expect(statusPath.gitStatus?.branchName == "branch-a")
        #expect(pathBar.gitStatus?.branchName == "branch-a")

        // Leaving repositoryRoot (even to a prefix-colliding sibling name) clears chip immediately
        let outsideInfo = PanePathDisplayInfo(
            url: siblingOutsidePrefixCollision,
            displayPath: siblingOutsidePrefixCollision.path,
            editablePath: siblingOutsidePrefixCollision.path,
            locationSymbol: "folder"
        )
        statusPath.configure(with: outsideInfo)
        pathBar.setLocation(url: siblingOutsidePrefixCollision)
        #expect(statusPath.gitStatus == nil)
        #expect(pathBar.gitStatus == nil)

        // Rapid navigation cancels stale tasks so earlier URL never overwrites final URL
        let repoBInfo = PanePathDisplayInfo(
            url: repoB.repoRoot,
            displayPath: repoB.repoRoot.path,
            editablePath: repoB.repoRoot.path,
            locationSymbol: "folder"
        )
        statusPath.configure(with: repoAInfo)
        pathBar.setLocation(url: repoA.repoRoot)
        statusPath.configure(with: repoBInfo)
        pathBar.setLocation(url: repoB.repoRoot)

        await statusPath.waitForPendingGitStatusForTesting()
        await pathBar.waitForPendingGitStatusForTesting()
        #expect(statusPath.gitStatus?.branchName == "branch-b")
        #expect(pathBar.gitStatus?.branchName == "branch-b")
        #expect(mainThreadDiscoverySeen.withLock { $0 } == false)
    }

    @Test("Deep directory navigation avoids MainActor discovery walks and reduces redundant discovery calls")
    func deepDirectoryTreeNavigationBenchmark() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-git-bench-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let repo = try makeFakeRepo(
            in: tempRoot,
            name: "deep-repo",
            head: "ref: refs/heads/bench-main\n",
            config: "[core]\n\trepositoryformatversion = 0\n"
        )

        var deepPaths: [URL] = []
        var cursor = repo.repoRoot
        for level in 1...24 {
            cursor = cursor.appendingPathComponent(String(format: "level-%02d", level), isDirectory: true)
            deepPaths.append(cursor)
        }
        try fm.createDirectory(at: cursor, withIntermediateDirectories: true)

        // Baseline: synchronous MainActor discovery from both bars on each navigation
        let baselineStart = ContinuousClock.now
        var baselineDiscoveryCalls = 0
        for url in deepPaths {
            _ = GitRepositoryStatusService.discoverRepository(for: url)
            _ = GitRepositoryStatusService.discoverRepository(for: url)
            baselineDiscoveryCalls += 2
        }
        let baselineDuration = ContinuousClock.now - baselineStart
        #expect(baselineDiscoveryCalls == 48)
        #expect(baselineDuration >= .zero)

        // Offloaded + cached + deduplicated path
        let backgroundDiscoveryCalls = OSAllocatedUnfairLock(initialState: 0)
        let mainThreadDiscoveryCalls = OSAllocatedUnfairLock(initialState: 0)
        let service = GitRepositoryStatusService(
            cacheTTL: 30.0,
            commandTimeout: 2.0,
            gitExecutablePath: "/nonexistent/path/to/git",
            discoverRepositoryHandler: { url in
                if Thread.isMainThread {
                    mainThreadDiscoveryCalls.withLock { $0 += 1 }
                } else {
                    backgroundDiscoveryCalls.withLock { $0 += 1 }
                }
                return GitRepositoryStatusService.discoverRepository(for: url)
            }
        )

        let statusPath = StatusBarPathView(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 420, height: 28))
        statusPath.gitStatusService = service
        pathBar.gitStatusService = service

        for url in deepPaths {
            let info = PanePathDisplayInfo(
                url: url,
                displayPath: url.path,
                editablePath: url.path,
                locationSymbol: "folder"
            )
            statusPath.configure(with: info)
            pathBar.setLocation(url: url)
            await statusPath.waitForPendingGitStatusForTesting()
            await pathBar.waitForPendingGitStatusForTesting()
        }

        #expect(mainThreadDiscoveryCalls.withLock { $0 } == 0)
        #expect(backgroundDiscoveryCalls.withLock { $0 } == deepPaths.count)
        #expect(statusPath.gitStatus?.branchName == "bench-main")
        #expect(pathBar.gitStatus?.branchName == "bench-main")
    }

    // MARK: - 8. Shared Helper Contracts & Remote activeServerID Parity

    @Test("PathBarView routes slash-prefixed remote paths identically to StatusBarPathView using activeServerID")
    func pathBarRemoteActiveServerIDParity() {
        let serverID = UUID()
        let initialRemoteURL = RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/app")
        let expectedRemoteURL = RemoteLocationURL.make(serverID: serverID, remotePath: "/var/log")

        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 420, height: 28))
        var pathBarRoutes: [PathBarCommandRoute] = []
        pathBar.onCommandRoute = { pathBarRoutes.append($0) }
        pathBar.setURL(initialRemoteURL)
        pathBar.beginEditing()
        pathBar.submitEditedInput("/var/log")

        let statusPath = StatusBarPathView(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        var statusPathRoutes: [PathBarCommandRoute] = []
        statusPath.onCommandRoute = { statusPathRoutes.append($0) }
        statusPath.configure(
            with: PanePathDisplayInfo(
                url: initialRemoteURL,
                displayPath: "Server:/srv/app",
                editablePath: "/srv/app",
                locationSymbol: "server.rack",
                isExternalOrRemote: true,
                activeServerID: serverID
            )
        )
        statusPath.beginPathEditing()
        statusPath.submitEditedPath("/var/log")

        #expect(pathBar.isEditingForTesting == false)
        #expect(statusPath.isEditingPath == false)
        #expect(pathBarRoutes == [.navigate(expectedRemoteURL)])
        #expect(statusPathRoutes == [.navigate(expectedRemoteURL)])
        #expect(pathBarRoutes == statusPathRoutes)

        // Explicit activeServerID passed to setLocation overrides fallback parsing
        let explicitServerID = UUID()
        let expectedExplicitRemoteURL = RemoteLocationURL.make(serverID: explicitServerID, remotePath: "/etc/nginx")
        pathBar.setLocation(url: URL(fileURLWithPath: "/tmp"), activeServerID: explicitServerID)
        pathBar.beginEditing()
        pathBar.submitEditedInput("/etc/nginx")
        #expect(pathBarRoutes.last == .navigate(expectedExplicitRemoteURL))
    }

    @Test("PathBarGitStatusController enforces eligibility, deduplication, stale-token guards, popover toggling, and teardown")
    func gitStatusControllerDirectBehavior() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-git-controller-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let repoA = try makeFakeRepo(
            in: tempRoot,
            name: "repo-a",
            head: "ref: refs/heads/alpha\n",
            config: "[core]\n\trepositoryformatversion = 0\n"
        )
        let repoB = try makeFakeRepo(
            in: tempRoot,
            name: "repo-b",
            head: "ref: refs/heads/beta\n",
            config: "[core]\n\trepositoryformatversion = 0\n"
        )

        #expect(PathBarGitStatusController.isLocalGitEligible(url: repoA.repoRoot) == true)
        #expect(PathBarGitStatusController.isLocalGitEligible(url: nil) == false)
        #expect(PathBarGitStatusController.isLocalGitEligible(url: repoA.repoRoot, cloudAccountID: UUID()) == false)
        #expect(PathBarGitStatusController.isLocalGitEligible(url: repoA.repoRoot, activeServerID: UUID()) == false)
        #expect(PathBarGitStatusController.isLocalGitEligible(url: repoA.repoRoot, isExternalOrRemote: true) == false)
        #expect(PathBarGitStatusController.isLocalGitEligible(url: repoA.repoRoot, isReadOnlyArchive: true) == false)
        #expect(
            PathBarGitStatusController.isLocalGitEligible(
                url: RemoteLocationURL.make(serverID: UUID(), remotePath: "/srv")
            ) == false
        )
        #expect(
            PathBarGitStatusController.isLocalGitEligible(
                url: CloudLocationURL.make(provider: .googleDrive, accountID: UUID(), remoteID: "root")
            ) == false
        )
        #expect(
            PathBarGitStatusController.isLocalGitEligible(
                url: ArchiveLocationURL.make(archiveURL: tempRoot.appendingPathComponent("a.zip"), internalPath: "")
            ) == false
        )

        let discoveryCalls = OSAllocatedUnfairLock(initialState: 0)
        let service = GitRepositoryStatusService(
            cacheTTL: 30.0,
            commandTimeout: 2.0,
            gitExecutablePath: "/nonexistent/path/to/git",
            discoverRepositoryHandler: { url in
                discoveryCalls.withLock { $0 += 1 }
                return GitRepositoryStatusService.discoverRepository(for: url)
            }
        )

        let controller = PathBarGitStatusController()
        controller.service = service

        var statusChangeEvents: [(String?, Bool)] = []
        controller.onStatusChange = { status, changed in
            statusChangeEvents.append((status?.branchName, changed))
        }

        controller.refresh(url: repoA.repoRoot)
        await controller.waitForPendingStatusForTesting()
        #expect(controller.gitStatus?.branchName == "alpha")
        #expect(discoveryCalls.withLock { $0 } == 1)
        #expect(statusChangeEvents.last?.0 == "alpha")
        #expect(statusChangeEvents.last?.1 == true)

        // Duplicate refresh key skips redundant async load
        controller.refresh(url: repoA.repoRoot)
        await controller.waitForPendingStatusForTesting()
        #expect(discoveryCalls.withLock { $0 } == 1)

        // Popover toggle presents and closes on tearDown
        let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 22))
        var copiedBranch: String?
        controller.togglePopover(
            relativeTo: anchor,
            preferredEdge: .minY,
            onOpenInTerminal: { _ in },
            onCopyBranchName: { copiedBranch = $0 },
            onSelectFile: nil
        )
        #expect(controller.gitPopoverPresenter.activeController != nil)
        controller.gitPopoverPresenter.activeController?.copyBranchName()
        #expect(copiedBranch == "alpha")

        controller.tearDown()
        #expect(controller.gitPopoverPresenter.activeController == nil)

        // Rapid refresh cancels earlier repo and resolves final repo
        controller.refresh(url: repoA.repoRoot)
        controller.refresh(url: repoB.repoRoot)
        await controller.waitForPendingStatusForTesting()
        #expect(controller.gitStatus?.branchName == "beta")

        // clear() resets status and closes any open popover
        controller.clear()
        #expect(controller.gitStatus == nil)
        #expect(controller.gitPopoverPresenter.activeController == nil)
    }

    @Test("PathBarSubmissionCoordinator filters targets, routes remote activeServerID, recovers typos, and creates folders")
    func submissionCoordinatorDirectBehavior() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-submit-coord-\(UUID().uuidString)", isDirectory: true)
        let docsDir = tempRoot.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let coordinator = PathBarSubmissionCoordinator()
        coordinator.homeDirectoryProvider = { tempRoot }
        let anchor = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))

        // Target classification
        #expect(coordinator.isLocalFileNavigationTarget(tempRoot) == true)
        #expect(coordinator.isLocalFileNavigationTarget(RemoteLocationURL.make(serverID: UUID(), remotePath: "/tmp")) == false)
        #expect(
            coordinator.isLocalFileNavigationTarget(
                CloudLocationURL.make(provider: .googleDrive, accountID: UUID(), remoteID: "root")
            ) == false
        )
        #expect(
            coordinator.isLocalFileNavigationTarget(
                ArchiveLocationURL.make(archiveURL: tempRoot.appendingPathComponent("a.zip"), internalPath: "")
            ) == false
        )
        #expect(coordinator.isLocalFileNavigationTarget(HomeLocationURL.startURL) == false)
        #expect(coordinator.isLocalFileNavigationTarget(AboutMacLocationURL.overviewURL) == false)

        // Remote slash-prefixed routing with activeServerID
        let serverID = UUID()
        var endEditingCount = 0
        var updatedTexts: [String] = []
        var dispatchedRoutes: [PathBarCommandRoute] = []

        coordinator.submit(
            rawInput: "/opt/data",
            currentURL: RemoteLocationURL.make(serverID: serverID, remotePath: "/"),
            activeServerID: serverID,
            isLocalLocation: false,
            anchorView: anchor,
            preferredEdge: .minY,
            onEndEditing: { endEditingCount += 1 },
            onUpdateInputText: { updatedTexts.append($0) },
            onDispatchRoute: { dispatchedRoutes.append($0) }
        )
        #expect(endEditingCount == 1)
        #expect(dispatchedRoutes.last == .navigate(RemoteLocationURL.make(serverID: serverID, remotePath: "/opt/data")))

        // Missing local path presents recovery popover, then suggestion re-submits and navigates
        coordinator.submit(
            rawInput: tempRoot.appendingPathComponent("Docuemnts").path,
            currentURL: tempRoot,
            activeServerID: nil,
            isLocalLocation: true,
            anchorView: anchor,
            preferredEdge: .maxY,
            onEndEditing: { endEditingCount += 1 },
            onUpdateInputText: { updatedTexts.append($0) },
            onDispatchRoute: { dispatchedRoutes.append($0) }
        )
        await coordinator.waitForPendingValidationForTesting()
        #expect(coordinator.isRecoveryPopoverActive == true)
        let recoveryController = try #require(coordinator.recoveryPopoverPresenter.activeController)
        recoveryController.triggerSuggestionForTesting()
        await coordinator.waitForPendingValidationForTesting()
        #expect(updatedTexts.last == docsDir.standardizedFileURL.path)
        #expect(dispatchedRoutes.last == .navigate(docsDir.standardizedFileURL))
        #expect(coordinator.isRecoveryPopoverActive == false)

        // Create missing folder via recovery popover
        let freshTarget = tempRoot.appendingPathComponent("CoordinatorCreated/Sub", isDirectory: true)
        coordinator.submit(
            rawInput: freshTarget.path,
            currentURL: tempRoot,
            activeServerID: nil,
            isLocalLocation: true,
            anchorView: anchor,
            preferredEdge: .minY,
            onEndEditing: { endEditingCount += 1 },
            onUpdateInputText: { updatedTexts.append($0) },
            onDispatchRoute: { dispatchedRoutes.append($0) }
        )
        await coordinator.waitForPendingValidationForTesting()
        let createController = try #require(coordinator.recoveryPopoverPresenter.activeController)
        createController.triggerCreateFolderForTesting()
        await coordinator.waitForPendingValidationForTesting()

        var isDir: ObjCBool = false
        #expect(fm.fileExists(atPath: freshTarget.path, isDirectory: &isDir) && isDir.boolValue)
        #expect(dispatchedRoutes.last == .navigate(freshTarget.standardizedFileURL))

        coordinator.tearDown()
        #expect(coordinator.isRecoveryPopoverActive == false)
    }

    // MARK: - 6. Git Status Popover Accessibility, 24pt Targets & Text Scaling

    @Test("GitStatusPopoverPresenter builds key-view loop, assigns initial focus, updates disclosure state, and restores focus on close")
    func popoverKeyViewLoopInitialFocusAndFocusRestoration() throws {
        let repoRoot = URL(fileURLWithPath: "/tmp/demo-git-a11y-repo")
        let dirtyStatus = GitRepositoryStatus(
            repositoryRoot: repoRoot,
            branchName: "feature/a11y-focus",
            modifiedFiles: [
                GitChangedFile(path: "Sources/First.swift", kind: .modified, statusCode: "M"),
                GitChangedFile(path: "Sources/Second.swift", kind: .modified, statusCode: "M"),
            ],
            untrackedFiles: [
                GitChangedFile(path: "Sources/Third.swift", kind: .untracked, statusCode: "?")
            ]
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 120),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let statusPath = StatusBarPathView(frame: NSRect(x: 0, y: 0, width: 420, height: 28))
        window.contentView = statusPath
        statusPath.configure(
            with: PanePathDisplayInfo(
                url: repoRoot,
                displayPath: repoRoot.path,
                editablePath: repoRoot.path,
                locationSymbol: "folder"
            )
        )
        statusPath.setGitStatus(dirtyStatus)
        statusPath.layoutSubtreeIfNeeded()

        let chip = statusPath.gitStatusChipForTesting
        var postedNotifications: [NSAccessibility.Notification] = []
        chip.onAccessibilityNotificationPostedForTesting = { postedNotifications.append($0) }
        #expect(chip.isPopoverExpanded == false)
        #expect(chip.isAccessibilityExpanded() == false)

        statusPath.toggleGitStatusPopover()
        let presenter = statusPath.gitPopoverPresenterForTesting
        let controller = try #require(presenter.activeController)
        #expect(chip.isPopoverExpanded == true)
        #expect(chip.isAccessibilityExpanded() == true)
        #expect(postedNotifications == [.valueChanged])

        let loop = controller.rebuildKeyViewLoop(assignInitialFocus: false)
        let rows = controller.fileRowViewsForTesting
        try #require(rows.count == 3)
        #expect(loop.count == 5)
        #expect(loop[0] === rows[0])
        #expect(loop[1] === rows[1])
        #expect(loop[2] === rows[2])
        #expect(loop[3] === controller.copyBranchButtonForTesting)
        #expect(loop[4] === controller.openTerminalButtonForTesting)
        #expect(loop.last?.nextKeyView === loop.first)
        if let popoverWindow = controller.view.window {
            #expect(popoverWindow.initialFirstResponder === rows[0])
            #expect(popoverWindow.firstResponder === rows[0])
        }

        // Programmatic close collapses disclosure state and restores focus to anchor chip.
        presenter.close()
        #expect(presenter.activeController == nil)
        #expect(chip.isPopoverExpanded == false)
        #expect(chip.isAccessibilityExpanded() == false)
        #expect(postedNotifications == [.valueChanged, .valueChanged])
        #expect(window.firstResponder === chip)

        // System-driven popoverDidClose also collapses disclosure state and restores focus.
        statusPath.toggleGitStatusPopover()
        let reopenedPopover = try #require(presenter.activePopover)
        #expect(chip.isAccessibilityExpanded() == true)
        window.makeFirstResponder(nil)
        presenter.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: reopenedPopover))
        #expect(presenter.activeController == nil)
        #expect(chip.isAccessibilityExpanded() == false)
        #expect(window.firstResponder === chip)

        // Clean and fallback .git/HEAD repositories have zero file rows and fall back to copyBranchButton.
        let cleanStatus = GitRepositoryStatus(
            repositoryRoot: repoRoot,
            branchName: "main",
            isFallbackHeadOnly: true
        )
        let cleanController = GitStatusPopoverController(status: cleanStatus)
        let cleanWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 260),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        cleanWindow.contentView = cleanController.view
        let cleanLoop = cleanController.rebuildKeyViewLoop(assignInitialFocus: true)
        #expect(cleanLoop.count == 2)
        #expect(cleanLoop[0] === cleanController.copyBranchButtonForTesting)
        #expect(cleanLoop[1] === cleanController.openTerminalButtonForTesting)
        #expect(cleanWindow.initialFirstResponder === cleanController.copyBranchButtonForTesting)
        #expect(cleanWindow.firstResponder === cleanController.copyBranchButtonForTesting)
    }

    @Test("GotooFocusableView.becomeFirstResponder scrolls off-screen Git changed file rows into view")
    func focusableViewAutoScrollsOffScreenGitRowsIntoView() throws {
        let repoRoot = URL(fileURLWithPath: "/tmp/demo-git-scroll-repo")
        let files = (0..<24).map { idx in
            GitChangedFile(path: "Sources/File\(idx).swift", kind: .modified, statusCode: "M")
        }
        let status = GitRepositoryStatus(
            repositoryRoot: repoRoot,
            branchName: "feature/long-list",
            modifiedFiles: files
        )

        let controller = GitStatusPopoverController(status: status)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 360),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentView = controller.view
        window.layoutIfNeeded()

        let scrollView = controller.scrollViewForTesting
        let lastRow = try #require(controller.fileRowViewsForTesting.last)
        #expect(lastRow.frame.maxY > scrollView.contentView.bounds.maxY)

        #expect(window.makeFirstResponder(lastRow) == true)
        #expect(window.firstResponder === lastRow)
        #expect(scrollView.contentView.bounds.intersects(lastRow.frame))
    }

    @Test("Git status chip, host bars, file rows, and footer buttons enforce 24pt targets and clamp in narrow bars")
    func gitStatusTargetsMeet24ptMinimumAndClampInNarrowBars() throws {
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }
        AppState.shared.applyTextScale(1.0)

        let repoRoot = URL(fileURLWithPath: "/tmp/demo-git-targets")
        let status = GitRepositoryStatus(
            repositoryRoot: repoRoot,
            branchName: "main",
            modifiedFiles: [
                GitChangedFile(path: "Sources/A.swift", kind: .modified, statusCode: "M"),
                GitChangedFile(path: "Sources/B.swift", kind: .modified, statusCode: "M"),
            ]
        )

        // Chip intrinsic height >= 24pt
        let chip = GitStatusChipButton(frame: .zero)
        chip.configure(with: status)
        #expect(chip.intrinsicContentSize.height >= DesignTokens.minPointerTarget)

        // StatusBarPathView: 24pt+ bar gives >= 24pt chip; narrow bar (< 24pt) clamps to bounds.height
        let statusPath = StatusBarPathView(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        statusPath.configure(
            with: PanePathDisplayInfo(
                url: repoRoot,
                displayPath: repoRoot.path,
                editablePath: repoRoot.path,
                locationSymbol: "folder"
            )
        )
        statusPath.setGitStatus(status)
        statusPath.layoutSubtreeIfNeeded()
        #expect(statusPath.gitStatusChipForTesting.frame.height >= DesignTokens.minPointerTarget)
        #expect(statusPath.gitStatusChipForTesting.frame.height <= statusPath.bounds.height)

        statusPath.frame = NSRect(x: 0, y: 0, width: 340, height: 18)
        statusPath.layoutSubtreeIfNeeded()
        #expect(statusPath.gitStatusChipForTesting.frame.height <= 18)
        #expect(statusPath.gitStatusChipForTesting.frame.minY >= 0)
        #expect(statusPath.gitStatusChipForTesting.frame.maxY <= 18)

        // PathBarView: 24pt+ bar gives >= 24pt chip; narrow bar (< 24pt) clamps to bounds.height
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 420, height: 28))
        pathBar.setURL(repoRoot)
        pathBar.setGitStatus(status)
        pathBar.layoutSubtreeIfNeeded()
        #expect(pathBar.gitStatusChipForTesting.frame.height >= DesignTokens.minPointerTarget)
        #expect(pathBar.gitStatusChipForTesting.frame.height <= pathBar.bounds.height)

        pathBar.frame = NSRect(x: 0, y: 0, width: 420, height: 18)
        pathBar.layoutSubtreeIfNeeded()
        #expect(pathBar.gitStatusChipForTesting.frame.height <= 18)
        #expect(pathBar.gitStatusChipForTesting.frame.minY >= 0)
        #expect(pathBar.gitStatusChipForTesting.frame.maxY <= 18)

        // Popover file rows and footer buttons >= 24pt
        let controller = GitStatusPopoverController(status: status)
        _ = controller.view
        let rows = controller.fileRowViewsForTesting
        try #require(rows.count == 2)
        for row in rows {
            #expect(row.frame.height >= DesignTokens.minPointerTarget)
        }
        #expect(rows[1].frame.minY - rows[0].frame.minY >= DesignTokens.minPointerTarget)
        #expect(controller.copyBranchButtonForTesting.frame.height >= DesignTokens.minPointerTarget)
        #expect(controller.openTerminalButtonForTesting.frame.height >= DesignTokens.minPointerTarget)
    }

    @Test("GitStatusPopoverController conforms to TextScaleResponsive, scales cleanly to 200% without clipping, and clamps to small screens")
    func gitStatusPopoverTextScale200PercentWithoutClipping() throws {
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }
        AppState.shared.applyTextScale(1.0)

        let repoRoot = URL(fileURLWithPath: "/tmp/demo-git-scale")
        let status = GitRepositoryStatus(
            repositoryRoot: repoRoot,
            branchName: "feature/text-scale-200",
            aheadCount: 2,
            behindCount: 1,
            modifiedFiles: (0..<12).map { idx in
                GitChangedFile(path: "Sources/Module/File\(idx).swift", kind: .modified, statusCode: "M")
            },
            untrackedFiles: [GitChangedFile(path: "Sources/New.swift", kind: .untracked, statusCode: "?")],
            deletedFiles: [GitChangedFile(path: "Docs/Old.md", kind: .deleted, statusCode: "D")],
            isTruncated: true
        )

        let controller = GitStatusPopoverController(status: status)
        controller.screenVisibleFrameOverrideForTesting = NSRect(x: 0, y: 0, width: 1440, height: 900)
        #expect((controller as AnyObject) is any TextScaleResponsive)
        _ = controller.view
        #expect(controller.fileRowViewsForTesting.allSatisfy { ($0 as AnyObject) is any TextScaleResponsive })

        let sizeAt1x = controller.preferredContentSize
        let rowHeightAt1x = try #require(controller.fileRowViewsForTesting.first?.frame.height)

        AppState.shared.applyTextScale(2.0)
        controller.applyTextScale()
        let sizeAt2x = controller.preferredContentSize
        let rowHeightAt2x = try #require(controller.fileRowViewsForTesting.first?.frame.height)

        #expect(sizeAt2x.width > sizeAt1x.width)
        #expect(sizeAt2x.height > sizeAt1x.height)
        #expect(rowHeightAt2x > rowHeightAt1x)
        #expect(rowHeightAt2x >= DesignTokens.scaledDimension(24))

        #expect(controller.branchLabelForTesting.frame.height + 1.0 >= controller.branchLabelForTesting.intrinsicContentSize.height)
        #expect(controller.summaryLabelForTesting.frame.height + 1.0 >= controller.summaryLabelForTesting.intrinsicContentSize.height)

        let copyBtn = controller.copyBranchButtonForTesting
        let termBtn = controller.openTerminalButtonForTesting
        #expect(copyBtn.frame.width + 1.0 >= copyBtn.intrinsicContentSize.width)
        #expect(copyBtn.frame.height + 1.0 >= copyBtn.intrinsicContentSize.height)
        #expect(termBtn.frame.width + 1.0 >= termBtn.intrinsicContentSize.width)
        #expect(termBtn.frame.height + 1.0 >= termBtn.intrinsicContentSize.height)
        #expect(!copyBtn.frame.intersects(termBtn.frame))

        // Clamp to small screen visible frame while preserving vertical scrolling.
        controller.screenVisibleFrameOverrideForTesting = NSRect(x: 0, y: 0, width: 420, height: 340)
        controller.applyTextScale()
        #expect(controller.preferredContentSize.width <= 420 - 24)
        #expect(controller.preferredContentSize.height <= 340 - 24)
        let scrollView = controller.scrollViewForTesting
        let documentHeight = try #require(scrollView.documentView?.frame.height)
        #expect(documentHeight > scrollView.contentView.bounds.height)
    }

    // MARK: - Hardening Test Helpers

    private func makeFakeRepo(
        in root: URL,
        name: String,
        head: String,
        config: String
    ) throws -> (repoRoot: URL, dotGit: URL) {
        let fm = FileManager.default
        let repoRoot = root.appendingPathComponent(name, isDirectory: true)
        let dotGit = repoRoot.appendingPathComponent(".git", isDirectory: true)
        try fm.createDirectory(at: dotGit, withIntermediateDirectories: true)
        try head.write(to: dotGit.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try config.write(to: dotGit.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        return (repoRoot, dotGit)
    }

    private func makeStubGitScript(
        in root: URL,
        name: String,
        markerURL: URL
    ) throws -> URL {
        let scriptURL = root.appendingPathComponent(name)
        let escapedMarker = markerURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
            #!/bin/sh
            : > '\(escapedMarker)'
            for arg in "$@"; do
                printf 'ARG:%s\\n' "$arg" >> '\(escapedMarker)'
            done
            printf 'ENV:GIT_CONFIG_NOSYSTEM=%s\\n' "$GIT_CONFIG_NOSYSTEM" >> '\(escapedMarker)'
            printf 'ENV:GIT_CONFIG_GLOBAL=%s\\n' "$GIT_CONFIG_GLOBAL" >> '\(escapedMarker)'
            printf 'ENV:GIT_OPTIONAL_LOCKS=%s\\n' "$GIT_OPTIONAL_LOCKS" >> '\(escapedMarker)'
            printf 'ENV:LC_ALL=%s\\n' "$LC_ALL" >> '\(escapedMarker)'
            printf '# branch.oid 1111111111111111111111111111111111111111\\n'
            printf '# branch.head main\\n'
            printf '? stub-untracked.txt\\n'
            """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    private func makeCountingStubGitScript(
        in root: URL,
        name: String,
        counterLogURL: URL,
        delaySeconds: String
    ) throws -> URL {
        let scriptURL = root.appendingPathComponent(name)
        let escapedLog = counterLogURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let script = """
            #!/bin/sh
            printf 'run\\n' >> '\(escapedLog)'
            sleep \(delaySeconds)
            printf '# branch.oid 1111111111111111111111111111111111111111\\n'
            printf '# branch.head main\\n'
            """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    private func setTestQuarantineAttribute(on url: URL) throws {
        let value = "0081;65f00000;Safari;00000000-0000-0000-0000-000000000000"
        let data = Data(value.utf8)
        let rc = data.withUnsafeBytes { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return -1 }
            return setxattr(url.path, FileQuarantine.attributeName, base, data.count, 0, XATTR_NOFOLLOW)
        }
        #expect(rc == 0)
        #expect(FileQuarantine.hasQuarantineAttribute(at: url))
    }
}
