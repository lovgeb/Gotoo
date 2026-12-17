import Foundation
import Testing

@testable import GotooCore

@Suite("Archive Dispatcher, Passwords, Compression & Writable ZIP Tests")
struct ArchiveDispatcherAndWritableZipTests {

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func runTool(_ executable: String, args: [String], currentDirectory: URL? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.currentDirectoryURL = currentDirectory
        let errPipe = Pipe()
        process.standardError = errPipe
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw FileOpError(message: "\(executable) failed (\(process.terminationStatus)): \(errText)")
        }
    }

    @Test("ArchiveKind classifies all supported archive formats and marks only ZIP writable")
    func archiveKindClassification() {
        let cases: [(String, ArchiveKind, Bool)] = [
            ("bundle.zip", .zip, true),
            ("bundle.ZIP", .zip, true),
            ("bundle.tar", .tar, false),
            ("bundle.tgz", .tgz, false),
            ("bundle.tar.gz", .tarGz, false),
            ("bundle.tbz2", .tbz2, false),
            ("bundle.tar.bz2", .tarBz2, false),
            ("bundle.txz", .txz, false),
            ("bundle.tar.xz", .tarXz, false),
            ("bundle.7z", .sevenZip, false),
            ("bundle.rar", .rar, false),
        ]

        for (fileName, expectedKind, expectedWritable) in cases {
            let url = URL(fileURLWithPath: "/tmp/\(fileName)")
            #expect(ArchiveBrowseService.archiveKind(for: url) == expectedKind)
            #expect(ArchiveBrowseService.isSupportedArchive(url))
            #expect(ArchiveBrowseService.isWritableArchive(url) == expectedWritable)
        }

        let plain = URL(fileURLWithPath: "/tmp/notes.txt")
        #expect(ArchiveBrowseService.archiveKind(for: plain) == nil)
        #expect(!ArchiveBrowseService.isSupportedArchive(plain))
        #expect(!ArchiveBrowseService.isWritableArchive(plain))
    }

    @Test("Multi-parent compression with duplicate filenames succeeds across ZIP, TAR.GZ, TAR.BZ2, TAR.XZ and extracts cleanly")
    func multiParentCompressionAndExtractionAcrossFormats() throws {
        let root = try makeTempDir(prefix: "multi-parent-archive")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("alpha", isDirectory: true)
        let dirB = root.appendingPathComponent("beta", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let fileA = dirA.appendingPathComponent("report.txt")
        let fileB = dirB.appendingPathComponent("report.txt")
        try "content-from-alpha".write(to: fileA, atomically: true, encoding: .utf8)
        try "content-from-beta".write(to: fileB, atomically: true, encoding: .utf8)

        let entries = [
            FileEntry(url: fileA, name: "report.txt", isDirectory: false, fileSize: 18),
            FileEntry(url: fileB, name: "report.txt", isDirectory: false, fileSize: 17),
        ]

        for format in ArchiveFormat.allCases {
            let archiveURL = root.appendingPathComponent("multi.\(format.fileExtension)")
            let compressRes = FileService.compress(entries, to: archiveURL, format: format)
            guard case .success = compressRes else {
                Issue.record("Compression failed for \(format.rawValue): \(compressRes)")
                continue
            }
            #expect(FileManager.default.fileExists(atPath: archiveURL.path))

            let listed = ArchiveBrowseService.listEntries(in: archiveURL)
            guard case .success(let archiveEntries) = listed else {
                Issue.record("Listing failed for \(format.rawValue): \(listed)")
                continue
            }
            let fileNames = Set(archiveEntries.filter { !$0.isDirectory }.map(\.name))
            #expect(fileNames.contains("report.txt"))
            #expect(fileNames.contains("report (2).txt"))

            let extractDir = root.appendingPathComponent("out-\(format.fileExtension)", isDirectory: true)
            let archiveEntry = FileService.makeEntry(for: archiveURL)
            let extractRes = FileService.extract(archiveEntry, to: extractDir)
            guard case .success = extractRes else {
                Issue.record("Extraction failed for \(format.rawValue): \(extractRes)")
                continue
            }

            let extractedA = try String(contentsOf: extractDir.appendingPathComponent("report.txt"), encoding: .utf8)
            let extractedB = try String(contentsOf: extractDir.appendingPathComponent("report (2).txt"), encoding: .utf8)
            #expect(Set([extractedA, extractedB]) == Set(["content-from-alpha", "content-from-beta"]))
        }
    }

    @Test("Password-protected ZIP returns typed password errors, succeeds with correct password, and clears session password")
    func encryptedZipPasswordLifecycle() throws {
        let root = try makeTempDir(prefix: "encrypted-zip")
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let secretFile = srcDir.appendingPathComponent("secret.txt")
        try "top-secret-payload".write(to: secretFile, atomically: true, encoding: .utf8)

        let zipURL = root.appendingPathComponent("locked.zip")
        let compressRes = FileService.compress(
            [FileEntry(url: secretFile, name: "secret.txt", isDirectory: false, fileSize: 18)],
            to: zipURL,
            format: .zip,
            password: "correct-horse-password"
        )
        guard case .success = compressRes else {
            Issue.record("Failed to create encrypted ZIP: \(compressRes)")
            return
        }

        #expect(ArchiveBrowseService.zipContainsEncryptedEntries(at: zipURL))

        let extractNoPwdDir = root.appendingPathComponent("extract-no-pwd", isDirectory: true)
        let noPwdResult = ArchiveBrowseService.extractAll(from: zipURL, to: extractNoPwdDir, password: nil)
        guard case .failure(let missingErr) = noPwdResult else {
            Issue.record("Expected passwordRequired error when extracting without password")
            return
        }
        #expect(missingErr.isArchivePasswordRequired)

        let extractWrongPwdDir = root.appendingPathComponent("extract-wrong-pwd", isDirectory: true)
        let wrongPwdResult = ArchiveBrowseService.extractAll(from: zipURL, to: extractWrongPwdDir, password: "wrong-password")
        guard case .failure(let wrongErr) = wrongPwdResult else {
            Issue.record("Expected wrongPassword error when extracting with wrong password")
            return
        }
        #expect(wrongErr.isArchiveWrongPassword)

        let previewWrong = ArchiveBrowseService.previewDataResult(for: "secret.txt", in: zipURL, password: "wrong-password")
        guard case .failure(let previewWrongErr) = previewWrong else {
            Issue.record("Expected wrongPassword error when previewing with wrong password")
            return
        }
        #expect(previewWrongErr.isArchivePasswordError)

        let previewCorrect = ArchiveBrowseService.previewDataResult(for: "secret.txt", in: zipURL, password: "correct-horse-password")
        guard case .success(let previewBytes) = previewCorrect else {
            Issue.record("Expected preview to succeed with correct password: \(previewCorrect)")
            return
        }
        #expect(String(data: previewBytes, encoding: .utf8) == "top-secret-payload")

        let extractCorrectDir = root.appendingPathComponent("extract-correct-pwd", isDirectory: true)
        let correctResult = ArchiveBrowseService.extractAll(from: zipURL, to: extractCorrectDir, password: "correct-horse-password")
        guard case .success = correctResult else {
            Issue.record("Expected extraction to succeed with correct password: \(correctResult)")
            return
        }
        let extractedText = try String(contentsOf: extractCorrectDir.appendingPathComponent("secret.txt"), encoding: .utf8)
        #expect(extractedText == "top-secret-payload")

        let store = ArchiveSessionPasswordStore()
        let sessionID = UUID()
        store.setPassword("correct-horse-password", for: zipURL, sessionID: sessionID)
        #expect(store.password(for: zipURL, sessionID: sessionID) == "correct-horse-password")
        store.clearSession(sessionID)
        #expect(store.password(for: zipURL, sessionID: sessionID) == nil)
    }

    @Test("Writable ZIP addEntries and deleteEntries mutate atomically while non-ZIP formats remain read-only")
    func writableZipAddAndDeleteEntries() throws {
        let root = try makeTempDir(prefix: "writable-zip")
        defer { try? FileManager.default.removeItem(at: root) }

        let initialDir = root.appendingPathComponent("initial", isDirectory: true)
        try FileManager.default.createDirectory(at: initialDir, withIntermediateDirectories: true)
        let firstFile = initialDir.appendingPathComponent("one.txt")
        try "first".write(to: firstFile, atomically: true, encoding: .utf8)

        let zipURL = root.appendingPathComponent("editable.zip")
        try runTool("/usr/bin/zip", args: ["-q", "-r", zipURL.path, "one.txt"], currentDirectory: initialDir)

        let addDir = root.appendingPathComponent("to-add", isDirectory: true)
        try FileManager.default.createDirectory(at: addDir, withIntermediateDirectories: true)
        let addedFile = addDir.appendingPathComponent("two.txt")
        try "second-file".write(to: addedFile, atomically: true, encoding: .utf8)

        let addRes = ArchiveBrowseService.addEntries([addedFile], toZipArchive: zipURL, inInternalDirectory: "nested/docs")
        guard case .success = addRes else {
            Issue.record("addEntries failed: \(addRes)")
            return
        }

        let afterAdd = ArchiveBrowseService.listEntries(in: zipURL)
        guard case .success(let entriesAfterAdd) = afterAdd else {
            Issue.record("listEntries after add failed: \(afterAdd)")
            return
        }
        let pathsAfterAdd = Set(entriesAfterAdd.filter { !$0.isDirectory }.map(\.path))
        #expect(pathsAfterAdd.contains("one.txt"))
        #expect(pathsAfterAdd.contains("nested/docs/two.txt"))

        let delRes = ArchiveBrowseService.deleteEntries(["nested/docs/two.txt"], fromZipArchive: zipURL)
        guard case .success = delRes else {
            Issue.record("deleteEntries failed: \(delRes)")
            return
        }

        let afterDel = ArchiveBrowseService.listEntries(in: zipURL)
        guard case .success(let entriesAfterDel) = afterDel else {
            Issue.record("listEntries after delete failed: \(afterDel)")
            return
        }
        let pathsAfterDel = Set(entriesAfterDel.filter { !$0.isDirectory }.map(\.path))
        #expect(pathsAfterDel.contains("one.txt"))
        #expect(!pathsAfterDel.contains("nested/docs/two.txt"))

        let tarURL = root.appendingPathComponent("readonly.tar.gz")
        let tarAddRes = ArchiveBrowseService.addEntries([addedFile], toZipArchive: tarURL)
        guard case .failure = tarAddRes else {
            Issue.record("Expected addEntries to fail for .tar.gz")
            return
        }
        let tarDelRes = ArchiveBrowseService.deleteEntries(["one.txt"], fromZipArchive: tarURL)
        guard case .failure = tarDelRes else {
            Issue.record("Expected deleteEntries to fail for .tar.gz")
            return
        }
    }

    @Test("Zip-Slip traversal paths are rejected fail-closed in addEntries and deleteEntries")
    func zipSlipRejectedInWritableZipMutations() throws {
        let root = try makeTempDir(prefix: "zip-slip-guard")
        defer { try? FileManager.default.removeItem(at: root) }

        let initialDir = root.appendingPathComponent("initial", isDirectory: true)
        try FileManager.default.createDirectory(at: initialDir, withIntermediateDirectories: true)
        let firstFile = initialDir.appendingPathComponent("safe.txt")
        try "safe".write(to: firstFile, atomically: true, encoding: .utf8)

        let zipURL = root.appendingPathComponent("guarded.zip")
        try runTool("/usr/bin/zip", args: ["-q", "-r", zipURL.path, "safe.txt"], currentDirectory: initialDir)

        let badAdd = ArchiveBrowseService.addEntries([firstFile], toZipArchive: zipURL, inInternalDirectory: "../escape")
        guard case .failure = badAdd else {
            Issue.record("Expected addEntries to reject traversal internalDirectory")
            return
        }

        let badDel = ArchiveBrowseService.deleteEntries(["../escape.txt"], fromZipArchive: zipURL)
        guard case .failure = badDel else {
            Issue.record("Expected deleteEntries to reject traversal internal path")
            return
        }
    }

    @Test("RAR preview gracefully reports unavailability when no RAR CLI tool is installed")
    func rarPreviewHandlesMissingOrPresentToolGracefully() throws {
        let root = try makeTempDir(prefix: "rar-preview")
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeRar = root.appendingPathComponent("sample.rar")
        try Data("not-a-valid-rar".utf8).write(to: fakeRar)

        let result = ArchiveBrowseService.previewDataResult(for: "readme.txt", in: fakeRar, maxBytes: 1024)
        if case .success = result {
            Issue.record("Corrupt RAR file should never succeed preview")
        }
    }

    @Test("ArchiveInspectorWindowController prompts for password via sheet provider and clears password on close")
    @MainActor
    func archiveInspectorPasswordPromptAndCleanup() async throws {
        let root = try makeTempDir(prefix: "inspector-pwd")
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let noteFile = srcDir.appendingPathComponent("note.txt")
        try "hello-encrypted-inspector".write(to: noteFile, atomically: true, encoding: .utf8)

        let zipURL = root.appendingPathComponent("inspector-locked.zip")
        let compressRes = FileService.compress(
            [FileEntry(url: noteFile, name: "note.txt", isDirectory: false, fileSize: 25)],
            to: zipURL,
            format: .zip,
            password: "inspector-pass"
        )
        guard case .success = compressRes else {
            Issue.record("Failed to create encrypted ZIP for inspector test: \(compressRes)")
            return
        }

        var promptCount = 0
        ArchivePasswordPromptSheetController.testPasswordProvider = { _, _ in
            promptCount += 1
            return "inspector-pass"
        }
        defer {
            ArchivePasswordPromptSheetController.testPasswordProvider = nil
        }

        let store = ArchiveSessionPasswordStore()
        let controller = ArchiveInspectorWindowController(archiveURL: zipURL, passwordStore: store)
        await controller.waitForLoadForTesting()
        #expect(controller.selectEntry(named: "note.txt"))
        await controller.waitForPreviewForTesting()

        #expect(promptCount == 1)
        #expect(controller.hasStoredPasswordForTesting)
        #expect(controller.previewTextForTesting.contains("hello-encrypted-inspector"))

        controller.close()
        #expect(!controller.hasStoredPasswordForTesting)
    }
}
