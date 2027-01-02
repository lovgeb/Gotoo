import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Quick Launch Macros, Execution Modes, and Hotkeys")
struct QuickLaunchTests {

    @Test("QuickLaunchItem decodes legacy JSON with backward-compatible defaults and round-trips new fields")
    func quickLaunchItemBackwardCompatibleDecoding() throws {
        let legacyJSON = """
            {
              "id": "11111111-2222-3333-4444-555555555555",
              "name": "Git Status",
              "kind": "shellCommand",
              "target": "git status -sb",
              "arguments": "",
              "symbolName": "terminal.fill",
              "isEnabled": true
            }
            """
        let decoded = try JSONDecoder().decode(QuickLaunchItem.self, from: Data(legacyJSON.utf8))
        #expect(decoded.id == UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
        #expect(decoded.name == "Git Status")
        #expect(decoded.kind == .shellCommand)
        #expect(decoded.target == "git status -sb")
        #expect(decoded.executionMode == .background)
        #expect(decoded.shortcut == nil)
        #expect(decoded.refreshPanesOnExit == true)

        let shortcut = KeyBinding(key: "r", modifiers: [.command, .option])
        let fullItem = QuickLaunchItem(
            id: decoded.id,
            name: "Rsync to Target",
            kind: .shellCommand,
            target: "rsync",
            arguments: "-av $files $target_folder",
            symbolName: "bolt.fill",
            isEnabled: true,
            executionMode: .embeddedTerminal,
            shortcut: shortcut,
            refreshPanesOnExit: false
        )
        let encoded = try JSONEncoder().encode(fullItem)
        let roundTripped = try JSONDecoder().decode(QuickLaunchItem.self, from: encoded)
        #expect(roundTripped == fullItem)
        #expect(roundTripped.executionMode == .embeddedTerminal)
        #expect(roundTripped.shortcut == shortcut)
        #expect(roundTripped.refreshPanesOnExit == false)
    }

    @Test("QuickLaunchService.expandVariables performs single-pass expansion and POSIX shell quoting for all opposite-pane and stem/ext macros")
    func expandVariablesOppositePaneAndStemExtMacros() {
        let activeDir = URL(fileURLWithPath: "/tmp/src folder/o'reilly", isDirectory: true)
        let activeFile = FileEntry(
            url: activeDir.appendingPathComponent("my \"report\" 'v1'.tar.gz"),
            name: "my \"report\" 'v1'.tar.gz",
            isDirectory: false
        )
        let activeFile2 = FileEntry(
            url: activeDir.appendingPathComponent("second $target_folder.txt"),
            name: "second $target_folder.txt",
            isDirectory: false
        )

        let targetDir = URL(fileURLWithPath: "/tmp/dst $file/it's here", isDirectory: true)
        let targetFile1 = FileEntry(
            url: targetDir.appendingPathComponent("dest 'alpha' $stem.md"),
            name: "dest 'alpha' $stem.md",
            isDirectory: false
        )
        let targetFile2 = FileEntry(
            url: targetDir.appendingPathComponent("dest \"beta\".md"),
            name: "dest \"beta\".md",
            isDirectory: false
        )

        let context = QuickLaunchContext(
            activeFolder: activeDir,
            activeSelection: [activeFile, activeFile2],
            targetFolder: targetDir,
            targetSelection: [targetFile1, targetFile2],
            stash: []
        )

        let expanded = QuickLaunchService.expandVariables(
            "cmd $target_folder $target_file $target_files $target_name $stem $ext",
            context: context,
            shellEscape: true
        )
        let expectedParts = [
            "cmd",
            "'/tmp/dst $file/it'\\''s here'",
            "'/tmp/dst $file/it'\\''s here/dest '\\''alpha'\\'' $stem.md'",
            "'/tmp/dst $file/it'\\''s here/dest '\\''alpha'\\'' $stem.md' '/tmp/dst $file/it'\\''s here/dest \"beta\".md'",
            "'dest '\\''alpha'\\'' $stem.md'",
            "'my \"report\" '\\''v1'\\''.tar'",
            "'gz'",
        ]
        let expected = expectedParts.joined(separator: " ")
        #expect(expanded == expected)

        // File without extension expands $stem to full filename and $ext to empty string
        let noExtFile = FileEntry(
            url: activeDir.appendingPathComponent("Makefile"),
            name: "Makefile",
            isDirectory: false
        )
        let noExtContext = QuickLaunchContext(
            activeFolder: activeDir,
            activeSelection: [noExtFile]
        )
        let noExtExpanded = QuickLaunchService.expandVariables("echo $stem [$ext]", context: noExtContext, shellEscape: true)
        #expect(noExtExpanded == "echo 'Makefile' []")
    }

    @Test("Opposite-pane macros expand to empty strings when opposite pane is absent or remote and buildShellCommand reports a clear error")
    func oppositePaneAbsentAndRemoteHandling() {
        let activeDir = URL(fileURLWithPath: "/tmp/local-src", isDirectory: true)
        let absentContext = QuickLaunchContext(
            activeFolder: activeDir,
            activeSelection: [],
            targetFolder: nil,
            targetSelection: [],
            stash: [],
            oppositePaneUnavailableIsRemote: false
        )
        let expandedAbsent = QuickLaunchService.expandVariables(
            "diff [$target_folder][$target_file][$target_files][$target_name]",
            context: absentContext,
            shellEscape: true
        )
        #expect(expandedAbsent == "diff [][][][]")

        let crossPaneItem = QuickLaunchItem(
            name: "Sync to Target",
            kind: .shellCommand,
            target: "rsync",
            arguments: "-av $files $target_folder"
        )
        #expect(QuickLaunchService.requiresOppositePane(crossPaneItem))

        if case .failure(let err) = QuickLaunchService.buildShellCommand(for: crossPaneItem, context: absentContext) {
            #expect(!err.message.isEmpty)
        } else {
            Issue.record("Expected buildShellCommand to fail when opposite pane is absent")
        }

        let remoteContext = QuickLaunchContext(
            activeFolder: activeDir,
            activeSelection: [],
            targetFolder: nil,
            targetSelection: [],
            stash: [],
            oppositePaneUnavailableIsRemote: true
        )
        if case .failure(let err) = QuickLaunchService.buildShellCommand(for: crossPaneItem, context: remoteContext) {
            #expect(!err.message.isEmpty)
        } else {
            Issue.record("Expected buildShellCommand to fail when opposite pane is remote")
        }
    }

    @Test("QuickLaunchService.runShellCommand captures stdout/stderr, reports non-zero exit codes, and enforces timeout")
    func runShellCommandModesAndErrors() async {
        let tempDir = FileManager.default.temporaryDirectory
        let context = QuickLaunchContext(activeFolder: tempDir)

        // 1. Successful command captures stdout and stderr
        let okItem = QuickLaunchItem(
            name: "Echo Output",
            kind: .shellCommand,
            target: "echo hello-stdout && echo hello-stderr >&2",
            executionMode: .captureOutput
        )
        let okResult = await QuickLaunchService.runShellCommand(okItem, context: context, timeoutSeconds: 10)
        #expect(okResult.isSuccess)
        #expect(okResult.exitCode == 0)
        #expect(okResult.stdout.contains("hello-stdout"))
        #expect(okResult.stderr.contains("hello-stderr"))
        #expect(!okResult.timedOut)

        // 2. Failing command reports non-zero exit code and stderr output
        let failItem = QuickLaunchItem(
            name: "Failing Command",
            kind: .shellCommand,
            target: "echo 'fatal: bad revision' >&2; exit 42",
            executionMode: .background
        )
        let failResult = await QuickLaunchService.runShellCommand(failItem, context: context, timeoutSeconds: 10)
        #expect(!failResult.isSuccess)
        #expect(failResult.exitCode == 42)
        #expect(failResult.stderr.contains("fatal: bad revision"))
        #expect(!failResult.stderrExcerpt.isEmpty)

        // 3. stderrExcerpt prefers first non-empty stderr line, falls back to stdout, and truncates long lines
        let multiLineResult = QuickLaunchShellResult(
            command: "git status",
            exitCode: 1,
            stdout: "ignored stdout",
            stderr: "\n  fatal: bad revision  \nsecond line\n"
        )
        #expect(multiLineResult.stderrExcerpt == "fatal: bad revision")
        let stdoutFallbackResult = QuickLaunchShellResult(
            command: "echo fallback",
            exitCode: 1,
            stdout: "\nfallback line\n",
            stderr: "   "
        )
        #expect(stdoutFallbackResult.stderrExcerpt == "fallback line")
        let longLine = String(repeating: "x", count: 200)
        let truncatedResult = QuickLaunchShellResult(
            command: "long",
            exitCode: 1,
            stdout: "",
            stderr: longLine
        )
        #expect(truncatedResult.stderrExcerpt.count == 161)
        #expect(truncatedResult.stderrExcerpt.hasSuffix("…"))

        // 4. Timeout terminates long-running command cleanly
        let slowItem = QuickLaunchItem(
            name: "Slow Command",
            kind: .shellCommand,
            target: "exec /bin/sleep 10",
            executionMode: .background
        )
        let timeoutResult = await QuickLaunchService.runShellCommand(slowItem, context: context, timeoutSeconds: 0.3)
        #expect(!timeoutResult.isSuccess)
        #expect(timeoutResult.timedOut)
    }

    @Test("QuickLaunchService.findShortcutConflict detects conflicts against ShortcutRegistry and other QuickLaunchItems")
    func shortcutConflictDetection() {
        let existingBinding = KeyBinding(key: "9", modifiers: [.control, .option, .shift])
        let itemA = QuickLaunchItem(
            name: "Tool A",
            kind: .shellCommand,
            target: "echo a",
            shortcut: existingBinding
        )
        let itemB = QuickLaunchItem(
            name: "Tool B",
            kind: .shellCommand,
            target: "echo b",
            shortcut: nil
        )

        // Conflict against built-in ShortcutRegistry actions (e.g., commandPalette and batchRename defaults)
        let paletteBinding = ShortcutRegistry.defaultBinding(for: .commandPalette)
        let builtinConflict = QuickLaunchService.findShortcutConflict(
            for: paletteBinding,
            excludingItemID: itemB.id,
            quickLaunchItems: [itemA, itemB]
        )
        #expect(builtinConflict == .shortcutAction(.commandPalette))

        let batchRenameBinding = KeyBinding(key: "r", modifiers: [.command, .option])
        let batchRenameConflict = QuickLaunchService.findShortcutConflict(
            for: batchRenameBinding,
            excludingItemID: itemB.id,
            quickLaunchItems: [itemA, itemB]
        )
        #expect(batchRenameConflict == .shortcutAction(.batchRename))

        // Conflict against another QuickLaunchItem
        let qlConflict = QuickLaunchService.findShortcutConflict(
            for: existingBinding,
            excludingItemID: itemB.id,
            quickLaunchItems: [itemA, itemB]
        )
        #expect(qlConflict == .quickLaunchItem(id: itemA.id, name: "Tool A"))

        // No self-conflict when editing itemA with its own current binding
        let selfCheck = QuickLaunchService.findShortcutConflict(
            for: existingBinding,
            excludingItemID: itemA.id,
            quickLaunchItems: [itemA, itemB]
        )
        #expect(selfCheck == nil)

        // Unbound shortcut has no conflict
        let uniqueBinding = KeyBinding(key: "8", modifiers: [.control, .option, .shift])
        let uniqueCheck = QuickLaunchService.findShortcutConflict(
            for: uniqueBinding,
            excludingItemID: itemB.id,
            quickLaunchItems: [itemA, itemB]
        )
        #expect(uniqueCheck == nil)
    }

    @Test("QuickLaunchService.expandApplicationArguments preserves spaces in expanded paths and splits quoted/unquoted tokens")
    func expandApplicationArgumentsTokenizationAndPathsWithSpaces() {
        let activeDir = URL(fileURLWithPath: "/Users/demo/My Projects/App Space", isDirectory: true)
        let fileA = FileEntry(
            url: activeDir.appendingPathComponent("Final Report 2027.pdf"),
            name: "Final Report 2027.pdf",
            isDirectory: false
        )
        let fileB = FileEntry(
            url: activeDir.appendingPathComponent("Second $folder File.txt"),
            name: "Second $folder File.txt",
            isDirectory: false
        )
        let targetDir = URL(fileURLWithPath: "/Users/demo/Target Folder With Spaces", isDirectory: true)
        let targetFileA = FileEntry(
            url: targetDir.appendingPathComponent("Dest One.md"),
            name: "Dest One.md",
            isDirectory: false
        )
        let targetFileB = FileEntry(
            url: targetDir.appendingPathComponent("Dest Two.md"),
            name: "Dest Two.md",
            isDirectory: false
        )
        let stashFile1 = FileEntry(
            url: URL(fileURLWithPath: "/Users/demo/Stash Box/Clip 1.png"),
            name: "Clip 1.png",
            isDirectory: false
        )
        let stashFile2 = FileEntry(
            url: URL(fileURLWithPath: "/Users/demo/Stash Box/Clip 2.png"),
            name: "Clip 2.png",
            isDirectory: false
        )

        let context = QuickLaunchContext(
            activeFolder: activeDir,
            activeSelection: [fileA, fileB],
            targetFolder: targetDir,
            targetSelection: [targetFileA, targetFileB],
            stash: [stashFile1, stashFile2]
        )

        // Single-path macros preserve spaces without splitting
        let singleArgs = QuickLaunchService.expandApplicationArguments(
            "--open $file --dir=$folder --dest $target_folder",
            context: context
        )
        #expect(
            singleArgs == [
                "--open",
                "/Users/demo/My Projects/App Space/Final Report 2027.pdf",
                "--dir=/Users/demo/My Projects/App Space",
                "--dest",
                "/Users/demo/Target Folder With Spaces",
            ]
        )

        // Multi-path macros expand into separate array elements preserving spaces in each path
        let multiArgs = QuickLaunchService.expandApplicationArguments(
            "--compare $files --with $target_files --stash $stash_items",
            context: context
        )
        #expect(
            multiArgs == [
                "--compare",
                "/Users/demo/My Projects/App Space/Final Report 2027.pdf",
                "/Users/demo/My Projects/App Space/Second $folder File.txt",
                "--with",
                "/Users/demo/Target Folder With Spaces/Dest One.md",
                "/Users/demo/Target Folder With Spaces/Dest Two.md",
                "--stash",
                "/Users/demo/Stash Box/Clip 1.png",
                "/Users/demo/Stash Box/Clip 2.png",
            ]
        )

        // Quotes and backslash escapes work accurately
        let quotedArgs = QuickLaunchService.expandApplicationArguments(
            "--title \"Open $name\" --raw 'literal $file' escaped\\ space \\$file \"\"",
            context: context
        )
        #expect(
            quotedArgs == [
                "--title",
                "Open Final Report 2027.pdf",
                "--raw",
                "literal $file",
                "escaped space",
                "$file",
                "",
            ]
        )

        // Empty stash and absent target_files omit elements rather than injecting empty strings
        let emptyContext = QuickLaunchContext(activeFolder: activeDir)
        let emptyMultiArgs = QuickLaunchService.expandApplicationArguments(
            "--files $files --target $target_files --stash $stash_items",
            context: emptyContext
        )
        #expect(
            emptyMultiArgs == [
                "--files",
                "/Users/demo/My Projects/App Space",
                "--target",
                "--stash",
            ]
        )

        // Whitespace-only template produces empty array
        #expect(QuickLaunchService.expandApplicationArguments("   \t\n  ", context: context).isEmpty)
    }

    @Test("QuickLaunchService.runShellCommand propagates Task cancellation via QuickLaunchShellResult.cancelled")
    func runShellCommandCancellationPropagation() async {
        let tempDir = FileManager.default.temporaryDirectory
        let context = QuickLaunchContext(activeFolder: tempDir)
        let slowItem = QuickLaunchItem(
            name: "Cancelable Sleep",
            kind: .shellCommand,
            target: "exec /bin/sleep 10",
            executionMode: .background
        )

        let task = Task {
            await QuickLaunchService.runShellCommand(slowItem, context: context, timeoutSeconds: 10)
        }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let result = await task.value

        #expect(result.cancelled)
        #expect(!result.isSuccess)
        #expect(!result.timedOut)
    }
}
