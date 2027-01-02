import Foundation
import GotooAI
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
            let errText = String(data: (try? errPipe.fileHandleForReading.readToEnd()) ?? Data(), encoding: .utf8) ?? ""
            throw FileOpError(message: "\(executable) failed (\(process.terminationStatus)): \(errText)")
        }
    }

    @Test("ArchiveKind classifies all supported archive formats and gates writability by format and 7zz availability")
    func archiveKindClassification() {
        let sevenZAvailable = ArchiveBrowseService.availableSevenZZTool() != nil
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
            ("bundle.7z", .sevenZ, sevenZAvailable),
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
            if format == .sevenZ && ArchiveBrowseService.availableSevenZZTool() == nil {
                continue
            }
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

    @Test("Archive command builders never place plaintext passwords in Process.arguments")
    func commandBuildersNeverExposePasswordsInArguments() throws {
        let root = try makeTempDir(prefix: "cmd-spec-pty")
        defer { try? FileManager.default.removeItem(at: root) }

        let srcFile = root.appendingPathComponent("hello.txt")
        try "hello".write(to: srcFile, atomically: true, encoding: .utf8)
        let realZipURL = root.appendingPathComponent("real.zip")
        try runTool("/usr/bin/zip", args: ["-q", realZipURL.path, "hello.txt"], currentDirectory: root)

        let rarURL = root.appendingPathComponent("sample.rar")
        let sevenZURL = root.appendingPathComponent("sample.7z")
        let stagingDir = root.appendingPathComponent("staging", isDirectory: true)
        let secret = #"s3cr3t!$'&|()#*?[]\~"#
        let sevenZZTool = ArchiveRarTool.sevenZZ(path: "/opt/homebrew/bin/7zz")
        let unarTool = ArchiveRarTool.unar(lsarPath: "/opt/homebrew/bin/lsar", unarPath: "/opt/homebrew/bin/unar")

        func assertNoPasswordInArguments(_ spec: ArchiveBrowseService.ArchiveCommandSpec) {
            #expect(!spec.arguments.contains("-P"))
            #expect(!spec.arguments.contains(secret))
            #expect(!spec.arguments.contains(where: { $0.contains(secret) }))
            #expect(!spec.arguments.contains(where: { $0.hasPrefix("-p") && $0 != "-p" && $0 != "-p-" }))
        }

        // 1. Full extract commands with password
        let zipFull = try ArchiveBrowseService.buildFullExtractCommand(archiveURL: realZipURL, stagingDir: stagingDir, password: secret).get()
        assertNoPasswordInArguments(zipFull)
        #expect(zipFull.executableURL.path == "/usr/bin/unzip")
        #expect(zipFull.ptyPassword == .singlePrompt(secret))

        for archiveURL in [rarURL, sevenZURL] {
            let sevenFull = try ArchiveBrowseService.buildFullExtractCommand(
                archiveURL: archiveURL,
                stagingDir: stagingDir,
                password: secret,
                rarToolOverride: sevenZZTool
            ).get()
            assertNoPasswordInArguments(sevenFull)
            #expect(!sevenFull.arguments.contains("-p-"))
            #expect(sevenFull.ptyPassword == .singlePrompt(secret))

            let unarFull = try ArchiveBrowseService.buildFullExtractCommand(
                archiveURL: archiveURL,
                stagingDir: stagingDir,
                password: secret,
                rarToolOverride: unarTool
            ).get()
            assertNoPasswordInArguments(unarFull)
            #expect(!unarFull.arguments.contains("-p"))
            #expect(unarFull.ptyPassword == .singlePrompt(secret))
        }

        // Unencrypted RAR full extract keeps fail-fast flags
        let rarNoPwdSeven = try ArchiveBrowseService.buildFullExtractCommand(
            archiveURL: rarURL,
            stagingDir: stagingDir,
            password: nil,
            rarToolOverride: sevenZZTool
        ).get()
        #expect(rarNoPwdSeven.arguments.contains("-p-"))
        #expect(rarNoPwdSeven.ptyPassword == nil)

        let rarNoPwdUnar = try ArchiveBrowseService.buildFullExtractCommand(
            archiveURL: rarURL,
            stagingDir: stagingDir,
            password: nil,
            rarToolOverride: unarTool
        ).get()
        #expect(rarNoPwdUnar.arguments.contains("-p"))
        #expect(rarNoPwdUnar.ptyPassword == nil)

        // 2. Selective extract commands with password
        let zipSel = try ArchiveBrowseService.buildExtractCommand(
            safePaths: ["hello.txt"],
            archiveURL: realZipURL,
            stagingDir: stagingDir,
            password: secret
        ).get()
        assertNoPasswordInArguments(zipSel)
        #expect(zipSel.ptyPassword == .singlePrompt(secret))

        for archiveURL in [rarURL, sevenZURL] {
            let sevenSel = try ArchiveBrowseService.buildExtractCommand(
                safePaths: ["hello.txt"],
                archiveURL: archiveURL,
                stagingDir: stagingDir,
                password: secret,
                rarToolOverride: sevenZZTool
            ).get()
            assertNoPasswordInArguments(sevenSel)
            #expect(sevenSel.ptyPassword == .singlePrompt(secret))

            let unarSel = try ArchiveBrowseService.buildExtractCommand(
                safePaths: ["hello.txt"],
                archiveURL: archiveURL,
                stagingDir: stagingDir,
                password: secret,
                rarToolOverride: unarTool
            ).get()
            assertNoPasswordInArguments(unarSel)
            #expect(unarSel.ptyPassword == .singlePrompt(secret))
        }

        // 3. Preview commands with password (stdout piped separately)
        let zipPreviewPlan = try ArchiveBrowseService.preparePreviewPlan(
            for: "hello.txt",
            in: realZipURL,
            maxBytes: 4096,
            password: secret
        ).get()
        if case .stream(let spec, _, _) = zipPreviewPlan {
            assertNoPasswordInArguments(spec)
            #expect(spec.arguments.first == "-p")
            #expect(spec.captureStdout)
            #expect(spec.ptyPassword == .singlePrompt(secret))
        } else {
            Issue.record("Expected stream preview plan for ZIP")
        }

        for archiveURL in [rarURL, sevenZURL] {
            let sevenPreviewPlan = try ArchiveBrowseService.preparePreviewPlan(
                for: "hello.txt",
                in: archiveURL,
                maxBytes: 4096,
                password: secret,
                rarToolOverride: sevenZZTool
            ).get()
            if case .stream(let spec, _, _) = sevenPreviewPlan {
                assertNoPasswordInArguments(spec)
                #expect(spec.captureStdout)
                #expect(spec.ptyPassword == .singlePrompt(secret))
            } else {
                Issue.record("Expected stream preview plan for 7zz")
            }
        }

        let unarPreviewSpec = ArchiveBrowseService.buildUnarPreviewStagingCommand(
            unarPath: "/opt/homebrew/bin/unar",
            safePath: "hello.txt",
            archiveURL: rarURL,
            stagingDir: stagingDir,
            password: secret
        )
        assertNoPasswordInArguments(unarPreviewSpec)
        #expect(!unarPreviewSpec.arguments.contains("-p"))
        #expect(unarPreviewSpec.ptyPassword == .singlePrompt(secret))

        // 4. Writable ZIP addEntries uses -e over PTY confirmPrompt
        let addSpec = ArchiveBrowseService.buildAddEntriesCommandSpec(
            tempZipURL: realZipURL,
            payloadRoot: root,
            relativeTargets: ["hello.txt"],
            password: secret
        )
        assertNoPasswordInArguments(addSpec)
        #expect(addSpec.arguments.contains("-e"))
        #expect(!addSpec.captureStdout)
        #expect(addSpec.ptyPassword == .confirmPrompt(secret))

        let addUnencryptedSpec = ArchiveBrowseService.buildAddEntriesCommandSpec(
            tempZipURL: realZipURL,
            payloadRoot: root,
            relativeTargets: ["hello.txt"],
            password: nil
        )
        #expect(!addUnencryptedSpec.arguments.contains("-e"))
        #expect(addUnencryptedSpec.ptyPassword == nil)

        // 5. ZIP password verification uses PTY singlePrompt
        let verifySpec = ArchiveBrowseService.verifyZipPasswordCommandSpec(secret, for: realZipURL, sampleMember: "hello.txt")
        assertNoPasswordInArguments(verifySpec)
        #expect(verifySpec.ptyPassword == .singlePrompt(secret))

        // 6. RAR listing (lsar & 7zz) keeps stdout piped and delivers password via PTY
        let lsarList = try ArchiveBrowseService.buildRarListCommand(
            for: rarURL,
            password: secret,
            rarToolOverride: unarTool
        ).get()
        assertNoPasswordInArguments(lsarList.spec)
        #expect(lsarList.backend == .lsar)
        #expect(!lsarList.spec.arguments.contains("-p"))
        #expect(lsarList.spec.captureStdout)
        #expect(lsarList.spec.ptyPassword == .singlePrompt(secret))

        let sevenList = try ArchiveBrowseService.buildRarListCommand(
            for: rarURL,
            password: secret,
            rarToolOverride: sevenZZTool
        ).get()
        assertNoPasswordInArguments(sevenList.spec)
        #expect(sevenList.backend == .sevenZZ)
        #expect(sevenList.spec.captureStdout)
        #expect(sevenList.spec.ptyPassword == .singlePrompt(secret))

        let sevenListNoPwd = try ArchiveBrowseService.buildRarListCommand(
            for: rarURL,
            password: nil,
            rarToolOverride: sevenZZTool
        ).get()
        #expect(sevenListNoPwd.spec.arguments.contains("-p-"))
        #expect(sevenListNoPwd.spec.ptyPassword == nil)
    }

    @Test("PTYPasswordPromptTracker handles confirm prompts, single prompts, and wrong-password EOF")
    func ptyPasswordPromptTrackerStateMachine() {
        var zipTracker = SubprocessRunner.PTYPasswordPromptTracker(mode: .confirmPrompt)
        var zipBuf = Data("Enter password: ".utf8)
        #expect(zipTracker.nextAction(for: zipBuf) == .sendPassword)
        #expect(zipTracker.nextAction(for: zipBuf) == .none)
        #expect(!zipTracker.isConfirmCompleted)
        zipBuf.append(Data("\r\nVerify password: ".utf8))
        #expect(zipTracker.nextAction(for: zipBuf) == .sendPassword)
        #expect(zipTracker.isConfirmCompleted)
        #expect(zipTracker.sentPasswordCount == 2)
        zipBuf.append(Data("\r\n".utf8))
        #expect(zipTracker.nextAction(for: zipBuf) == .none)

        var unzipTracker = SubprocessRunner.PTYPasswordPromptTracker(mode: .singlePrompt)
        var unzipBuf = Data("[locked.zip] secret.txt password: ".utf8)
        #expect(unzipTracker.nextAction(for: unzipBuf) == .sendPassword)
        #expect(unzipTracker.nextAction(for: unzipBuf) == .none)
        unzipBuf.append(Data("\r\npassword incorrect--reenter: ".utf8))
        #expect(unzipTracker.nextAction(for: unzipBuf) == .sendEOF)
        unzipBuf.append(Data("\r\nskipping: secret.txt  incorrect password\r\n".utf8))
        #expect(unzipTracker.nextAction(for: unzipBuf) == .none)
        #expect(unzipTracker.sentPasswordCount == 1)
        #expect(unzipTracker.sentEOFCount == 1)

        var sevenTracker = SubprocessRunner.PTYPasswordPromptTracker(mode: .singlePrompt)
        var sevenBuf = Data("Enter password (will not be echoed):".utf8)
        #expect(sevenTracker.nextAction(for: sevenBuf) == .sendPassword)
        sevenBuf.append(Data("\nERROR: Wrong password : secret.txt\n".utf8))
        #expect(sevenTracker.nextAction(for: sevenBuf) == .none)

        var unarTracker = SubprocessRunner.PTYPasswordPromptTracker(mode: .singlePrompt)
        var unarBuf = Data("This archive requires a password to unpack.\n".utf8)
        #expect(unarTracker.nextAction(for: unarBuf) == .none)
        unarBuf.append(Data("Password (will not be shown): ".utf8))
        #expect(unarTracker.nextAction(for: unarBuf) == .sendPassword)
        unarBuf.append(Data("\nPassword (will not be shown): ".utf8))
        #expect(unarTracker.nextAction(for: unarBuf) == .sendEOF)
    }

    @Test("Encrypted ZIP add, verify, binary preview, and extract succeed over PTY with shell metacharacter passwords")
    func encryptedZipWithMetacharacterPasswordRoundTrip() async throws {
        let root = try makeTempDir(prefix: "encrypted-zip-pty-meta")
        defer { try? FileManager.default.removeItem(at: root) }

        let secret = #"P@ss!$'&|()#?*[]\~"#
        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)

        let binaryPayload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x0A, 0xFF, 0x42])
        let initialFile = srcDir.appendingPathComponent("blob.bin")
        try binaryPayload.write(to: initialFile)

        let zipURL = root.appendingPathComponent("meta-locked.zip")
        let compressRes = FileService.compress(
            [FileEntry(url: initialFile, name: "blob.bin", isDirectory: false, fileSize: Int64(binaryPayload.count))],
            to: zipURL,
            format: .zip,
            password: secret
        )
        guard case .success = compressRes else {
            Issue.record("Failed to create encrypted ZIP with metacharacter password: \(compressRes)")
            return
        }

        let extraDir = root.appendingPathComponent("extra", isDirectory: true)
        try FileManager.default.createDirectory(at: extraDir, withIntermediateDirectories: true)
        let extraFile = extraDir.appendingPathComponent("added.txt")
        try "added-over-pty".write(to: extraFile, atomically: true, encoding: .utf8)

        let addRes = ArchiveBrowseService.addEntries([extraFile], toZipArchive: zipURL, inInternalDirectory: "docs", password: secret)
        guard case .success = addRes else {
            Issue.record("addEntries failed on encrypted ZIP: \(addRes)")
            return
        }

        // Verify password (sync & async)
        let syncList = ArchiveBrowseService.listEntries(in: zipURL, password: secret)
        guard case .success(let entries) = syncList else {
            Issue.record("listEntries failed with valid password: \(syncList)")
            return
        }
        let paths = Set(entries.filter { !$0.isDirectory }.map(\.path))
        #expect(paths.contains("blob.bin"))
        #expect(paths.contains("docs/added.txt"))

        let asyncList = await ArchiveBrowseService.listEntriesAsync(in: zipURL, password: secret)
        guard case .success = asyncList else {
            Issue.record("listEntriesAsync failed with valid password: \(asyncList)")
            return
        }

        let wrongList = ArchiveBrowseService.listEntries(in: zipURL, password: "wrong-password")
        guard case .failure(let wrongListErr) = wrongList else {
            Issue.record("Expected wrong password error for listEntries")
            return
        }
        #expect(wrongListErr.isArchiveWrongPassword)

        let wrongListAsync = await ArchiveBrowseService.listEntriesAsync(in: zipURL, password: "wrong-password")
        guard case .failure(let wrongListAsyncErr) = wrongListAsync else {
            Issue.record("Expected wrong password error for listEntriesAsync")
            return
        }
        #expect(wrongListAsyncErr.isArchiveWrongPassword)

        // Binary preview (sync & async) must preserve exact raw bytes without PTY CRLF corruption
        let syncPreview = ArchiveBrowseService.previewDataResult(for: "blob.bin", in: zipURL, password: secret)
        guard case .success(let syncBytes) = syncPreview else {
            Issue.record("previewDataResult failed: \(syncPreview)")
            return
        }
        #expect(syncBytes == binaryPayload)

        let asyncPreview = await ArchiveBrowseService.previewDataResultAsync(for: "docs/added.txt", in: zipURL, password: secret)
        guard case .success(let asyncBytes) = asyncPreview else {
            Issue.record("previewDataResultAsync failed: \(asyncPreview)")
            return
        }
        #expect(String(data: asyncBytes, encoding: .utf8) == "added-over-pty")

        let wrongPreviewAsync = await ArchiveBrowseService.previewDataResultAsync(for: "blob.bin", in: zipURL, password: "wrong-password")
        guard case .failure(let wrongPreviewErr) = wrongPreviewAsync else {
            Issue.record("Expected wrong password error for previewDataResultAsync")
            return
        }
        #expect(wrongPreviewErr.isArchivePasswordError)

        // Selective & full extract (sync & async)
        let selOutSync = root.appendingPathComponent("sel-sync", isDirectory: true)
        let selSyncRes = ArchiveBrowseService.extractSelected(["docs/added.txt"], from: zipURL, to: selOutSync, password: secret)
        guard case .success = selSyncRes else {
            Issue.record("extractSelected failed: \(selSyncRes)")
            return
        }
        #expect(try String(contentsOf: selOutSync.appendingPathComponent("docs/added.txt"), encoding: .utf8) == "added-over-pty")

        let selOutAsync = root.appendingPathComponent("sel-async", isDirectory: true)
        let selAsyncRes = await ArchiveBrowseService.extractSelectedAsync(["blob.bin"], from: zipURL, to: selOutAsync, password: secret)
        guard case .success = selAsyncRes else {
            Issue.record("extractSelectedAsync failed: \(selAsyncRes)")
            return
        }
        #expect(try Data(contentsOf: selOutAsync.appendingPathComponent("blob.bin")) == binaryPayload)

        let fullOut = root.appendingPathComponent("full-sync", isDirectory: true)
        let fullRes = ArchiveBrowseService.extractAll(from: zipURL, to: fullOut, password: secret)
        guard case .success = fullRes else {
            Issue.record("extractAll failed: \(fullRes)")
            return
        }
        #expect(try Data(contentsOf: fullOut.appendingPathComponent("blob.bin")) == binaryPayload)
        #expect(try String(contentsOf: fullOut.appendingPathComponent("docs/added.txt"), encoding: .utf8) == "added-over-pty")
    }

    @Test("buildTestArchiveCommand routes ZIP, TAR variants, 7Z, and RAR with password and missing-tool checks")
    func buildTestArchiveCommandRouting() throws {
        let fake7zz = "/opt/homebrew/bin/7zz"

        let zipSpec = try ArchiveBrowseService.buildTestArchiveCommand(
            archiveURL: URL(fileURLWithPath: "/tmp/sample.zip"),
            password: nil,
            sevenZZPathOverride: fake7zz
        ).get()
        #expect(zipSpec.executableURL.path == "/usr/bin/unzip")
        #expect(zipSpec.arguments == ["-t", "-q", "/tmp/sample.zip"])
        #expect(zipSpec.ptyPassword == nil)

        let encryptedZipSpec = try ArchiveBrowseService.buildTestArchiveCommand(
            archiveURL: URL(fileURLWithPath: "/tmp/locked.zip"),
            password: "secret",
            sevenZZPathOverride: fake7zz
        ).get()
        #expect(encryptedZipSpec.executableURL.path == "/usr/bin/unzip")
        #expect(encryptedZipSpec.arguments == ["-t", "-q", "/tmp/locked.zip"])
        #expect(encryptedZipSpec.ptyPassword != nil)

        let tarSpec = try ArchiveBrowseService.buildTestArchiveCommand(
            archiveURL: URL(fileURLWithPath: "/tmp/bundle.tar.gz"),
            password: nil,
            sevenZZPathOverride: fake7zz
        ).get()
        #expect(tarSpec.executableURL.path == "/usr/bin/tar")
        #expect(tarSpec.arguments == ["-tf", "/tmp/bundle.tar.gz"])

        let rarSpec = try ArchiveBrowseService.buildTestArchiveCommand(
            archiveURL: URL(fileURLWithPath: "/tmp/data.rar"),
            password: nil,
            sevenZZPathOverride: fake7zz
        ).get()
        #expect(rarSpec.executableURL.path == fake7zz)
        #expect(rarSpec.arguments == ["t", "-p-", "/tmp/data.rar"])

        let sevenZSpec = try ArchiveBrowseService.buildTestArchiveCommand(
            archiveURL: URL(fileURLWithPath: "/tmp/data.7z"),
            password: "secret",
            sevenZZPathOverride: fake7zz
        ).get()
        #expect(sevenZSpec.executableURL.path == fake7zz)
        #expect(sevenZSpec.arguments == ["t", "/tmp/data.7z"])
        #expect(sevenZSpec.ptyPassword != nil)

        let unsupportedRes = ArchiveBrowseService.buildTestArchiveCommand(
            archiveURL: URL(fileURLWithPath: "/tmp/notes.txt"),
            password: nil,
            sevenZZPathOverride: fake7zz
        )
        if case .failure = unsupportedRes {
            // Expected failure for non-archive file
        } else {
            Issue.record("Expected unsupported format failure for notes.txt")
        }
    }

    @Test("testArchive and FileService.testArchive pass on valid archives, fail on corrupted archives, and enforce encrypted ZIP passwords")
    func testArchiveValidCorruptedAndEncrypted() async throws {
        let root = try makeTempDir(prefix: "test-archive-integrity")
        defer { try? FileManager.default.removeItem(at: root) }

        let srcFile = root.appendingPathComponent("hello.txt")
        try "integrity-check-payload".write(to: srcFile, atomically: true, encoding: .utf8)
        let srcEntry = FileService.makeEntry(for: srcFile)

        // 1. Valid ZIP & TAR.GZ pass sync, async, and FileService.testArchive
        let validZip = root.appendingPathComponent("valid.zip")
        let zipCompressRes = FileService.compress([srcEntry], to: validZip, format: .zip)
        guard case .success = zipCompressRes else {
            Issue.record("Failed to create valid ZIP: \(zipCompressRes)")
            return
        }
        let validTarGz = root.appendingPathComponent("valid.tar.gz")
        let tarCompressRes = FileService.compress([srcEntry], to: validTarGz, format: .tarGz)
        guard case .success = tarCompressRes else {
            Issue.record("Failed to create valid TAR.GZ: \(tarCompressRes)")
            return
        }

        let zipEntry = FileService.makeEntry(for: validZip)
        let tarEntry = FileService.makeEntry(for: validTarGz)
        if case .failure(let err) = FileService.testArchive(zipEntry) {
            Issue.record("Expected valid ZIP to pass integrity test: \(err.message)")
        }
        if case .failure(let err) = await ArchiveBrowseService.testArchiveAsync(at: validZip) {
            Issue.record("Expected valid ZIP async test to pass: \(err.message)")
        }
        if case .failure(let err) = FileService.testArchive(tarEntry) {
            Issue.record("Expected valid TAR.GZ to pass integrity test: \(err.message)")
        }

        // 2. Corrupted ZIP & TAR.GZ fail integrity test
        let corruptZip = root.appendingPathComponent("corrupt.zip")
        try Data("not-a-valid-zip-stream".utf8).write(to: corruptZip)
        let corruptZipRes = FileService.testArchive(FileService.makeEntry(for: corruptZip))
        if case .success = corruptZipRes {
            Issue.record("Expected corrupted ZIP to fail integrity test")
        }

        let corruptTarGz = root.appendingPathComponent("corrupt.tar.gz")
        try Data("not-a-valid-gzip-stream".utf8).write(to: corruptTarGz)
        let corruptTarRes = await ArchiveBrowseService.testArchiveAsync(at: corruptTarGz)
        if case .success = corruptTarRes {
            Issue.record("Expected corrupted TAR.GZ to fail integrity test")
        }

        // 3. Encrypted ZIP requires password, rejects wrong password, and passes with correct password
        let lockedZip = root.appendingPathComponent("locked-test.zip")
        let secret = "VerifyPass!2027"
        let lockedRes = FileService.compress([srcEntry], to: lockedZip, format: .zip, password: secret)
        guard case .success = lockedRes else {
            Issue.record("Failed to create encrypted ZIP: \(lockedRes)")
            return
        }

        let noPwdRes = ArchiveBrowseService.testArchive(at: lockedZip, password: nil)
        guard case .failure(let noPwdErr) = noPwdRes else {
            Issue.record("Expected passwordRequired error for encrypted ZIP without password")
            return
        }
        #expect(noPwdErr.isArchivePasswordRequired)

        let wrongPwdRes = ArchiveBrowseService.testArchive(at: lockedZip, password: "wrong")
        guard case .failure(let wrongPwdErr) = wrongPwdRes else {
            Issue.record("Expected wrongPassword error for encrypted ZIP with wrong password")
            return
        }
        #expect(wrongPwdErr.isArchiveWrongPassword)

        let okPwdRes = await ArchiveBrowseService.testArchiveAsync(at: lockedZip, password: secret)
        if case .failure(let err) = okPwdRes {
            Issue.record("Expected encrypted ZIP test to pass with correct password: \(err.message)")
        }
    }
}
