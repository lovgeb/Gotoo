import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("Unified Atomic ZIP & 7z Archive Write Workflows", .serialized)
struct UnifiedArchiveWriteWorkflowsTests {
    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-unified-archive-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func runTool(_ executable: String, args: [String], cwd: URL? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.currentDirectoryURL = cwd
        let errPipe = Pipe()
        process.standardOutput = Pipe()
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errText = String(data: (try? errPipe.fileHandleForReading.readToEnd()) ?? Data(), encoding: .utf8) ?? ""
            throw FileOpError(message: "\(executable) failed (\(process.terminationStatus)): \(errText)")
        }
    }

    private func makeFixtureZip(in dir: URL, name: String = "fixture.zip") throws -> URL {
        let stage = dir.appendingPathComponent("stage-\(UUID().uuidString)", isDirectory: true)
        let docs = stage.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try Data("hello root\n".utf8).write(to: stage.appendingPathComponent("readme.txt"))
        try Data("nested guide\n".utf8).write(to: docs.appendingPathComponent("guide.txt"))
        let zipURL = dir.appendingPathComponent(name)
        try runTool("/usr/bin/zip", args: ["-qr", zipURL.path, "readme.txt", "docs"], cwd: stage)
        try? FileManager.default.removeItem(at: stage)
        return zipURL
    }

    private func makeFixtureTarGz(in dir: URL, name: String = "readonly.tar.gz") throws -> URL {
        let stage = dir.appendingPathComponent("tar-stage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        try Data("readonly content\n".utf8).write(to: stage.appendingPathComponent("readme.txt"))
        let tarURL = dir.appendingPathComponent(name)
        try runTool("/usr/bin/tar", args: ["-czf", tarURL.path, "-C", stage.path, "readme.txt"])
        try? FileManager.default.removeItem(at: stage)
        return tarURL
    }

    // MARK: - 1. Writability Gating & 7zz Command Specs

    @Test("isWritableArchive gates .7z on 7zz availability while keeping .zip writable and .tar/.rar read-only")
    func writabilityGatingWithInjectedSevenZZ() {
        let zipURL = URL(fileURLWithPath: "/tmp/test.zip")
        let sevenZURL = URL(fileURLWithPath: "/tmp/test.7z")
        let tarGzURL = URL(fileURLWithPath: "/tmp/test.tar.gz")
        let rarURL = URL(fileURLWithPath: "/tmp/test.rar")

        #expect(ArchiveBrowseService.isWritableArchive(zipURL, sevenZZPath: nil) == true)
        #expect(ArchiveBrowseService.isWritableArchive(zipURL, sevenZZPath: "/opt/homebrew/bin/7zz") == true)

        #expect(ArchiveBrowseService.isWritableArchive(sevenZURL, sevenZZPath: nil) == false)
        #expect(ArchiveBrowseService.isWritableArchive(sevenZURL, sevenZZPath: "/opt/homebrew/bin/7zz") == true)

        #expect(ArchiveBrowseService.isWritableArchive(tarGzURL, sevenZZPath: "/opt/homebrew/bin/7zz") == false)
        #expect(ArchiveBrowseService.isWritableArchive(rarURL, sevenZZPath: "/opt/homebrew/bin/7zz") == false)
    }

    @Test("7zz add, delete, and rename command specs pass arguments safely and never leak passwords in argv")
    func sevenZZCommandSpecsAreSafe() {
        let archiveURL = URL(fileURLWithPath: "/tmp/work.7z")
        let payloadRoot = URL(fileURLWithPath: "/tmp/payload", isDirectory: true)
        let secret = "S3cr3t!Pass"

        let addSpec = ArchiveBrowseService.buildSevenZZAddEntriesCommandSpec(
            sevenZZPath: "/opt/homebrew/bin/7zz",
            tempArchiveURL: archiveURL,
            payloadRoot: payloadRoot,
            relativeTargets: ["notes.txt", "docs"],
            password: secret
        )
        #expect(addSpec.executableURL.path == "/opt/homebrew/bin/7zz")
        #expect(addSpec.arguments.first == "a")
        #expect(addSpec.arguments.contains("-p"))
        #expect(!addSpec.arguments.contains { $0.contains(secret) })
        #expect(addSpec.ptyPassword != nil)

        let deleteSpec = ArchiveBrowseService.buildSevenZZDeleteEntriesCommandSpec(
            sevenZZPath: "/opt/homebrew/bin/7zz",
            tempArchiveURL: archiveURL,
            memberPaths: ["docs/old.txt"],
            password: secret
        )
        #expect(deleteSpec.arguments.first == "d")
        #expect(!deleteSpec.arguments.contains { $0.contains(secret) })
        #expect(deleteSpec.ptyPassword != nil)

        let renameSpec = ArchiveBrowseService.buildSevenZZRenameCommandSpec(
            sevenZZPath: "/opt/homebrew/bin/7zz",
            tempArchiveURL: archiveURL,
            renamePairs: [(oldPath: "docs/old.txt", newPath: "docs/new.txt")],
            password: secret
        )
        #expect(renameSpec.arguments.first == "rn")
        #expect(renameSpec.arguments.suffix(2) == ["docs/old.txt", "docs/new.txt"])
        #expect(!renameSpec.arguments.contains { $0.contains(secret) })
        #expect(renameSpec.ptyPassword != nil)
    }

    // MARK: - 2. ZIP Create Directory & Rename (Including Fallback Without 7zz)

    @Test("ZIP createDirectory and renameEntry work atomically for files and nested directories")
    func zipCreateDirectoryAndRenameWorkflow() throws {
        let tempDir = try makeTempDir(prefix: "zip-mkdir-rename")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let zipURL = try makeFixtureZip(in: tempDir)

        let mkdirResult = ArchiveBrowseService.createDirectory(
            named: "assets",
            inArchive: zipURL,
            inInternalDirectory: "docs"
        )
        guard case .success(let createdPath) = mkdirResult else {
            Issue.record("Expected createDirectory to succeed: \(mkdirResult)")
            return
        }
        #expect(createdPath == "docs/assets")

        let entriesAfterMkdir = try ArchiveBrowseService.listEntries(in: zipURL).get()
        #expect(entriesAfterMkdir.contains { $0.path == "docs/assets" && $0.isDirectory })

        // Rename a file
        let renameFileResult = ArchiveBrowseService.renameEntry(
            at: "readme.txt",
            to: "README.md",
            inArchive: zipURL
        )
        guard case .success(let renamedFilePath) = renameFileResult else {
            Issue.record("Expected file rename to succeed: \(renameFileResult)")
            return
        }
        #expect(renamedFilePath == "README.md")

        let entriesAfterFileRename = try ArchiveBrowseService.listEntries(in: zipURL).get()
        #expect(!entriesAfterFileRename.contains { $0.path == "readme.txt" })
        #expect(entriesAfterFileRename.contains { $0.path == "README.md" && !$0.isDirectory })

        let previewData = try ArchiveBrowseService.previewDataResult(for: "README.md", in: zipURL).get()
        #expect(String(data: previewData, encoding: .utf8) == "hello root\n")

        // Rename a directory explicitly exercising the ZIP fallback path (sevenZZPathOverride: nil)
        let renameDirResult = ArchiveBrowseService.renameEntryInternal(
            at: "docs",
            to: "manuals",
            inArchive: zipURL,
            password: nil,
            sevenZZPathOverride: nil,
            useDefaultSevenZZLookup: false
        )
        guard case .success(let renamedDirPath) = renameDirResult else {
            Issue.record("Expected ZIP directory rename fallback to succeed: \(renameDirResult)")
            return
        }
        #expect(renamedDirPath == "manuals")

        let entriesAfterDirRename = try ArchiveBrowseService.listEntries(in: zipURL).get()
        #expect(!entriesAfterDirRename.contains { $0.path == "docs" || $0.path.hasPrefix("docs/") })
        #expect(entriesAfterDirRename.contains { $0.path == "manuals/guide.txt" })
        #expect(entriesAfterDirRename.contains { $0.path == "manuals/assets" && $0.isDirectory })

        let movedGuideData = try ArchiveBrowseService.previewDataResult(for: "manuals/guide.txt", in: zipURL).get()
        #expect(String(data: movedGuideData, encoding: .utf8) == "nested guide\n")
    }

    // MARK: - 3. Security & Error Validation

    @Test("Archive write operations reject invalid names, traversal, leading dash, duplicates, and missing 7zz")
    func archiveWriteValidationGuards() throws {
        let tempDir = try makeTempDir(prefix: "validation")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let zipURL = try makeFixtureZip(in: tempDir)
        let tarURL = try makeFixtureTarGz(in: tempDir)
        let fakeSevenZURL = tempDir.appendingPathComponent("sample.7z")
        try Data("7z".utf8).write(to: fakeSevenZURL)

        for badName in ["", "   ", "../escape", "a/b", "a\\b", ".", "..", "-leading-dash"] {
            let mkdirRes = ArchiveBrowseService.createDirectory(named: badName, inArchive: zipURL)
            if case .success = mkdirRes {
                Issue.record("Expected createDirectory to reject '\(badName)'")
            }
            let renameRes = ArchiveBrowseService.renameEntry(at: "readme.txt", to: badName, inArchive: zipURL)
            if case .success = renameRes {
                Issue.record("Expected renameEntry to reject '\(badName)'")
            }
        }

        // Duplicate target name
        let dupRes = ArchiveBrowseService.createDirectory(named: "docs", inArchive: zipURL)
        if case .success = dupRes {
            Issue.record("Expected createDirectory to reject existing 'docs'")
        }

        // Missing source entry
        let missingRes = ArchiveBrowseService.renameEntry(at: "nonexistent.txt", to: "other.txt", inArchive: zipURL)
        if case .success = missingRes {
            Issue.record("Expected renameEntry to reject missing entry")
        }

        // Read-only .tar.gz rejected
        let tarMkdir = ArchiveBrowseService.createDirectory(named: "newdir", inArchive: tarURL)
        if case .success = tarMkdir {
            Issue.record("Expected read-only .tar.gz createDirectory to fail")
        }

        // .7z rejected with actionable message when 7zz is absent
        let sevenZNoTool = ArchiveBrowseService.createDirectoryInternal(
            named: "newdir",
            inArchive: fakeSevenZURL,
            inInternalDirectory: "",
            password: nil,
            sevenZZPathOverride: nil,
            useDefaultSevenZZLookup: false
        )
        if case .failure(let err) = sevenZNoTool {
            #expect(err.message.contains("7zz"))
        } else {
            Issue.record("Expected .7z write without 7zz to fail")
        }
    }

    // MARK: - 4. 7z End-to-End Write Workflow (when 7zz is installed)

    @Test("7z addEntries, createDirectory, renameEntry, and deleteEntries succeed atomically when 7zz is installed")
    func sevenZEndToEndWriteWorkflow() throws {
        guard let sevenZZ = ArchiveBrowseService.availableSevenZZTool() else {
            return
        }
        let tempDir = try makeTempDir(prefix: "7z-e2e")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let seedFile = tempDir.appendingPathComponent("seed.txt")
        try Data("seed body\n".utf8).write(to: seedFile)
        let sevenZURL = tempDir.appendingPathComponent("bundle.7z")
        try runTool(sevenZZ, args: ["a", "-y", sevenZURL.path, "seed.txt"], cwd: tempDir)

        // Add entry
        let extraFile = tempDir.appendingPathComponent("extra.txt")
        try Data("extra body\n".utf8).write(to: extraFile)
        try ArchiveBrowseService.addEntries([extraFile], toArchive: sevenZURL, inInternalDirectory: "sub").get()

        // Create directory
        let created = try ArchiveBrowseService.createDirectory(named: "empty-folder", inArchive: sevenZURL).get()
        #expect(created == "empty-folder")

        // Rename entry
        let renamed = try ArchiveBrowseService.renameEntry(at: "sub/extra.txt", to: "renamed.txt", inArchive: sevenZURL).get()
        #expect(renamed == "sub/renamed.txt")

        let entriesBeforeDelete = try ArchiveBrowseService.listEntries(in: sevenZURL).get()
        #expect(entriesBeforeDelete.contains { $0.path == "sub/renamed.txt" })
        #expect(!entriesBeforeDelete.contains { $0.path == "sub/extra.txt" })
        #expect(entriesBeforeDelete.contains { $0.path == "empty-folder" && $0.isDirectory })

        // Delete entry
        try ArchiveBrowseService.deleteEntries(["seed.txt"], fromArchive: sevenZURL).get()
        let entriesAfterDelete = try ArchiveBrowseService.listEntries(in: sevenZURL).get()
        #expect(!entriesAfterDelete.contains { $0.path == "seed.txt" })
        #expect(entriesAfterDelete.contains { $0.path == "sub/renamed.txt" })
    }

    // MARK: - 5. MainWindowController F5/F6 Transfers & Toolbar State

    @MainActor
    @Test("MainWindowController supports F5 Copy and F6 Move between local panes and writable archives")
    func mainWindowControllerF5F6ArchiveTransfersAndToolbarState() async throws {
        let tempDir = try makeTempDir(prefix: "mwc-transfer")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let localDir = tempDir.appendingPathComponent("local", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        let copySource = localDir.appendingPathComponent("copy-me.txt")
        let moveSource = localDir.appendingPathComponent("move-me.txt")
        try Data("copy payload\n".utf8).write(to: copySource)
        try Data("move payload\n".utf8).write(to: moveSource)

        let zipURL = try makeFixtureZip(in: tempDir)
        let tarURL = try makeFixtureTarGz(in: tempDir)

        var initialSettings = UserSettings()
        initialSettings.openArchivesInline = true
        initialSettings.motionSpeed = .off
        let isolatedState = AppState(
            settingsURL: tempDir.appendingPathComponent("settings.json"),
            initialSettings: initialSettings,
            monitorVolumes: false
        )
        defer { isolatedState.detachFromSharedParent() }

        let ctrl = MainWindowController(state: isolatedState)
        ctrl.previewPanel.disableLiveQuickLookView = true
        let win = try #require(ctrl.window)
        defer {
            ctrl.terminalPanel.terminateSession()
            win.orderOut(nil)
            ctrl.close()
        }

        // Open localDir in pane 0 and writable zip root in pane 1
        let tab = isolatedState.addTab(url: localDir, layout: .vertical, activate: true)
        let pane0ID = try #require(tab.panes[safe: 0]?.id)
        let pane1ID = try #require(tab.panes[safe: 1]?.id)
        ctrl.navigatePane(pane0ID, to: localDir, recordHistory: false)
        ctrl.navigatePane(pane1ID, to: ArchiveLocationURL.make(archiveURL: zipURL, internalPath: ""), recordHistory: false)
        try await Task.sleep(for: .milliseconds(300))

        // Verify toolbar selection state in writable ZIP pane
        isolatedState.setActivePane(id: pane1ID)
        let zipRootEntries = try ArchiveBrowseService.listEntries(in: zipURL).get()
        let firstZipEntry = try #require(zipRootEntries.first { $0.path == "readme.txt" })
        let zipFileEntry = FileEntry.fromArchiveEntry(firstZipEntry, in: zipURL)
        let writableToolbar = ctrl.makeToolbarSelectionState(entries: [zipFileEntry])
        #expect(writableToolbar.canCreateFolder == true)
        #expect(writableToolbar.canRenameSelection == true)
        #expect(writableToolbar.canTrashSelection == true)

        // F5 Copy: local -> writable ZIP
        isolatedState.setActivePane(id: pane0ID)
        let copyFileEntry = FileService.makeEntry(for: copySource)
        ctrl.handleSelectionChangedForTesting(paneID: pane0ID, entries: [copyFileEntry])
        #expect(ctrl.canTransferSelectedToOtherPane(isMove: false) == true)
        #expect(ctrl.canTransferSelectedToOtherPane(isMove: true) == true)
        if let copyTask = ctrl.transferToOtherPane(from: pane0ID, isMove: false) {
            await copyTask.value
        }
        #expect(FileManager.default.fileExists(atPath: copySource.path))
        let entriesAfterCopy = try ArchiveBrowseService.listEntries(in: zipURL).get()
        #expect(entriesAfterCopy.contains { $0.path == "copy-me.txt" })

        // F6 Move: local -> writable ZIP (deletes local source only after write succeeds)
        let moveFileEntry = FileService.makeEntry(for: moveSource)
        ctrl.handleSelectionChangedForTesting(paneID: pane0ID, entries: [moveFileEntry])
        if let moveInTask = ctrl.transferToOtherPane(from: pane0ID, isMove: true) {
            await moveInTask.value
        }
        #expect(!FileManager.default.fileExists(atPath: moveSource.path))
        let entriesAfterMoveIn = try ArchiveBrowseService.listEntries(in: zipURL).get()
        #expect(entriesAfterMoveIn.contains { $0.path == "move-me.txt" })

        // F6 Move: writable ZIP -> local (deletes archive member only after extraction succeeds)
        isolatedState.setActivePane(id: pane1ID)
        let copiedZipMember = FileEntry.fromArchiveEntry(
            ArchiveEntry(path: "copy-me.txt", isDirectory: false, uncompressedSize: 13, modifiedText: ""),
            in: zipURL
        )
        ctrl.handleSelectionChangedForTesting(paneID: pane1ID, entries: [copiedZipMember])
        #expect(ctrl.canTransferSelectedToOtherPane(isMove: true) == true)
        if let moveOutTask = ctrl.transferToOtherPane(from: pane1ID, isMove: true) {
            await moveOutTask.value
        }
        let entriesAfterMoveOut = try ArchiveBrowseService.listEntries(in: zipURL).get()
        #expect(!entriesAfterMoveOut.contains { $0.path == "copy-me.txt" })

        // Read-only .tar.gz blocks F6 Move out & toolbar mutations, while allowing F5 Copy out
        ctrl.navigatePane(pane1ID, to: ArchiveLocationURL.make(archiveURL: tarURL, internalPath: ""), recordHistory: false)
        try await Task.sleep(for: .milliseconds(300))
        isolatedState.setActivePane(id: pane1ID)
        let tarEntry = FileEntry.fromArchiveEntry(
            ArchiveEntry(path: "readme.txt", isDirectory: false, uncompressedSize: 17, modifiedText: ""),
            in: tarURL
        )
        let readOnlyToolbar = ctrl.makeToolbarSelectionState(entries: [tarEntry])
        #expect(readOnlyToolbar.canCreateFolder == false)
        #expect(readOnlyToolbar.canRenameSelection == false)
        #expect(readOnlyToolbar.canTrashSelection == false)
        ctrl.handleSelectionChangedForTesting(paneID: pane1ID, entries: [tarEntry])
        #expect(ctrl.canTransferSelectedToOtherPane(isMove: false) == true)
        #expect(ctrl.canTransferSelectedToOtherPane(isMove: true) == false)
    }

    // MARK: - 6. ArchiveInspectorWindowController Edit Controls & Refresh Callback

    @MainActor
    @Test("ArchiveInspectorWindowController exposes write controls for writable archives and notifies onArchiveModified")
    func archiveInspectorWriteControlsAndCallback() async throws {
        let tempDir = try makeTempDir(prefix: "inspector-edit")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let zipURL = try makeFixtureZip(in: tempDir)
        let tarURL = try makeFixtureTarGz(in: tempDir)
        let localAddFile = tempDir.appendingPathComponent("added.txt")
        try Data("added from inspector\n".utf8).write(to: localAddFile)

        // Read-only archive hides edit buttons and displays status label
        let roInspector = ArchiveInspectorWindowController(archiveURL: tarURL)
        defer { roInspector.close() }
        await roInspector.waitForLoadForTesting()
        #expect(roInspector.isWritableArchiveForTesting == false)
        #expect(roInspector.addFilesButtonForTesting.isHidden == true)
        #expect(roInspector.newFolderButtonForTesting.isHidden == true)
        #expect(roInspector.renameEntryButtonForTesting.isHidden == true)
        #expect(roInspector.deleteEntryButtonForTesting.isHidden == true)
        #expect(roInspector.editModeStatusLabelForTesting.isHidden == false)

        // Writable ZIP shows edit buttons and triggers onArchiveModified on mutations
        let inspector = ArchiveInspectorWindowController(archiveURL: zipURL)
        defer { inspector.close() }
        var modifiedEvents: [(URL, String)] = []
        inspector.onArchiveModified = { url, message in
            modifiedEvents.append((url, message))
        }
        await inspector.waitForLoadForTesting()

        #expect(inspector.isWritableArchiveForTesting == true)
        #expect(inspector.addFilesButtonForTesting.isHidden == false)
        #expect(inspector.newFolderButtonForTesting.isHidden == false)
        #expect(inspector.renameEntryButtonForTesting.isHidden == false)
        #expect(inspector.deleteEntryButtonForTesting.isHidden == false)
        #expect(inspector.editModeStatusLabelForTesting.isHidden == true)

        // Reject self-inclusion without mutating or firing callback
        inspector.performAddFilesForTesting([zipURL])
        await inspector.waitForMutationForTesting()
        #expect(modifiedEvents.isEmpty)

        // Add local file
        inspector.performAddFilesForTesting([localAddFile])
        await inspector.waitForMutationForTesting()
        #expect(modifiedEvents.count == 1)
        #expect(inspector.displayedEntryNamesForTesting.contains("added.txt"))

        // Create folder
        inspector.performCreateFolderForTesting(named: "exports")
        await inspector.waitForMutationForTesting()
        #expect(modifiedEvents.count == 2)
        #expect(inspector.displayedEntryNamesForTesting.contains("exports"))

        // Rename file
        inspector.performRenameEntryForTesting(at: "added.txt", to: "renamed.txt")
        await inspector.waitForMutationForTesting()
        #expect(modifiedEvents.count == 3)
        #expect(inspector.displayedEntryNamesForTesting.contains("renamed.txt"))
        #expect(!inspector.displayedEntryNamesForTesting.contains("added.txt"))

        // Delete file
        inspector.performDeleteEntriesForTesting(["renamed.txt"])
        await inspector.waitForMutationForTesting()
        #expect(modifiedEvents.count == 4)
        #expect(!inspector.displayedEntryNamesForTesting.contains("renamed.txt"))
    }
}
