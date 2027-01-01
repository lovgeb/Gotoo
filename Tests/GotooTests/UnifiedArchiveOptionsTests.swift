import AppKit
import Foundation
import GotooAI
import Testing
@testable import GotooCore

@Suite("Unified Archive Options Tests", .serialized)
struct UnifiedArchiveOptionsTests {

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Models & Backward-Compatible TransferJournal Decoding

    @Test("ArchiveFormat.sevenZ and PersistedArchiveFormat.sevenZ round-trip cleanly")
    func archiveFormatSevenZRoundTrip() throws {
        #expect(ArchiveFormat.allCases.contains(.sevenZ))
        #expect(ArchiveFormat.sevenZ.rawValue == "7Z (.7z)")
        #expect(ArchiveFormat.sevenZ.fileExtension == "7z")
        #expect(ArchiveFormat.sevenZ.supportsEncryption)
        #expect(ArchiveFormat.sevenZ.supportsSplitVolumes)
        #expect(ArchiveFormat.sevenZ.supportedEncryptionMethods == [.none, .aes256])
        #expect(ArchiveFormat.zip.supportedEncryptionMethods == [.none, .aes256, .zipCrypto])
        #expect(ArchiveFormat.tarGz.supportedEncryptionMethods == [.none])

        let persisted = PersistedArchiveFormat(format: .sevenZ)
        #expect(persisted == .sevenZ)
        #expect(persisted.archiveFormat == .sevenZ)

        let options = ArchiveCreationOptions(
            format: .sevenZ,
            compressionLevel: .maximum,
            encryptionMethod: .aes256,
            encryptFileNames: true,
            splitVolumeSizeMB: 100
        )
        let data = try JSONEncoder().encode(options)
        let decoded = try JSONDecoder().decode(ArchiveCreationOptions.self, from: data)
        #expect(decoded == options)
    }

    @Test("Legacy PersistedTransferSpec JSON without new archive option fields decodes with safe defaults")
    func legacyPersistedTransferSpecBackwardCompatibility() throws {
        let legacyJSON = """
            {
                "id": "11111111-2222-3333-4444-555555555555",
                "kind": "compress",
                "title": "压缩 1 项 → Out",
                "sourcePaths": ["/tmp/a.txt"],
                "destinationPath": "/tmp/Out",
                "conflictPolicy": "keepBoth",
                "archiveFormat": "zip",
                "archiveName": "legacy",
                "excludePatterns": [".DS_Store"],
                "state": "paused"
            }
            """
        let decoded = try JSONDecoder().decode(PersistedTransferSpec.self, from: Data(legacyJSON.utf8))
        #expect(decoded.archiveFormat == .zip)
        #expect(decoded.archiveCompressionLevel == nil)
        #expect(decoded.archiveEncryptionMethod == nil)
        #expect(decoded.archiveEncryptFileNames == nil)
        #expect(decoded.archiveSplitVolumeSizeMB == nil)

        let resolved = decoded.resolvedArchiveCreationOptions
        #expect(resolved.format == .zip)
        #expect(resolved.compressionLevel == .normal)
        #expect(resolved.encryptionMethod == .none)
        #expect(resolved.encryptFileNames == false)
        #expect(resolved.splitVolumeSizeMB == nil)
    }

    // MARK: - 2. Dedicated 7zz Discovery Independent of unar

    @Test("availableSevenZZTool finds 7zz directly even when lsar and unar are present in the same directory")
    func availableSevenZZToolIndependentOfUnar() throws {
        let binDir = try makeTempDir(prefix: "sevenzz-discovery")
        defer { try? FileManager.default.removeItem(at: binDir) }

        for name in ["lsar", "unar", "7zz"] {
            let toolURL = binDir.appendingPathComponent(name)
            try "#!/bin/sh\nexit 0\n".write(to: toolURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: toolURL.path)
        }

        let rarTool = ArchiveBrowseService.availableRarTool(searchPaths: [binDir.path])
        let sevenZZ = ArchiveBrowseService.availableSevenZZTool(searchPaths: [binDir.path])

        if case .unar = rarTool {
            // Expected: availableRarTool prefers lsar + unar
        } else {
            Issue.record("Expected availableRarTool to prefer unar when both unar and 7zz exist")
        }
        #expect(sevenZZ == binDir.appendingPathComponent("7zz").path)

        let emptyDir = try makeTempDir(prefix: "sevenzz-empty")
        defer { try? FileManager.default.removeItem(at: emptyDir) }
        #expect(ArchiveBrowseService.availableSevenZZTool(searchPaths: [emptyDir.path]) == nil)
    }

    // MARK: - 3. PTY Confirm Prompt Tracking for 7zz and zip

    @Test("PTYPasswordPromptTracker handles both zip -e and 7zz a -p confirm prompts")
    func ptyConfirmPromptTrackerSupportsSevenZZAndZip() {
        var zipTracker = SubprocessRunner.PTYPasswordPromptTracker(mode: .confirmPrompt)
        #expect(zipTracker.nextAction(for: Data("Enter password:".utf8)) == .sendPassword)
        #expect(zipTracker.nextAction(for: Data("Enter password:\nVerify password:".utf8)) == .sendPassword)
        #expect(zipTracker.isConfirmCompleted)

        var sevenZZTracker = SubprocessRunner.PTYPasswordPromptTracker(mode: .confirmPrompt)
        let firstPrompt = Data("Enter password (will not be echoed):".utf8)
        #expect(sevenZZTracker.nextAction(for: firstPrompt) == .sendPassword)
        let secondPrompt = Data("Enter password (will not be echoed):\r\nVerify password (will not be echoed):".utf8)
        #expect(sevenZZTracker.nextAction(for: secondPrompt) == .sendPassword)
        #expect(sevenZZTracker.isConfirmCompleted)

        var reenterTracker = SubprocessRunner.PTYPasswordPromptTracker(mode: .confirmPrompt)
        #expect(reenterTracker.nextAction(for: Data("Enter password (will not be echoed):".utf8)) == .sendPassword)
        #expect(
            reenterTracker.nextAction(for: Data("Enter password (will not be echoed):\nReenter password (will not be echoed):".utf8)) == .sendPassword
        )
        #expect(reenterTracker.isConfirmCompleted)

        let sanitized = SubprocessRunner.sanitizePTYErrorOutput(
            "Enter password (will not be echoed):\nVerify password (will not be echoed):\nSystem ERROR:\nDisk full"
        )
        #expect(sanitized == "System ERROR:\nDisk full")
    }

    // MARK: - 4. Three-Path CLI Command Routing & Password Safety

    @Test("buildCompressCommand routes 7z, AES-256 zip, ZipCrypto/plain zip, and tar formats accurately without exposing passwords")
    func buildCompressCommandRoutingAndPasswordSafety() throws {
        let secret = "S3cr3t!Pass#2026"
        let fake7zz = "/opt/homebrew/bin/7zz"

        // 1. 7Z with Maximum, AES-256, header encryption, split 100 MB
        let sevenZOpts = ArchiveCreationOptions(
            format: .sevenZ,
            compressionLevel: .maximum,
            encryptionMethod: .aes256,
            encryptFileNames: true,
            splitVolumeSizeMB: 100
        )
        let sevenZSpec = try FileService.buildCompressCommand(
            archivePath: "/tmp/out.7z",
            relativeNames: ["docs", "notes.txt"],
            options: sevenZOpts,
            excludePatterns: [".DS_Store"],
            password: secret,
            sevenZZPath: fake7zz
        ).get()
        #expect(sevenZSpec.executablePath == fake7zz)
        #expect(sevenZSpec.usesPTYPassword)
        #expect(sevenZSpec.arguments.contains("a"))
        #expect(sevenZSpec.arguments.contains("-t7z"))
        #expect(sevenZSpec.arguments.contains("-mx=9"))
        #expect(sevenZSpec.arguments.contains("-p"))
        #expect(sevenZSpec.arguments.contains("-mhe=on"))
        #expect(sevenZSpec.arguments.contains("-v100m"))
        #expect(sevenZSpec.arguments.contains("-xr!.DS_Store"))
        #expect(!sevenZSpec.arguments.contains(where: { $0.contains(secret) }))

        // 2. ZIP with AES-256 routes to 7zz with -mem=AES256
        let aesZipOpts = ArchiveCreationOptions(
            format: .zip,
            compressionLevel: .normal,
            encryptionMethod: .aes256,
            encryptFileNames: false,
            splitVolumeSizeMB: nil
        )
        let aesZipSpec = try FileService.buildCompressCommand(
            archivePath: "/tmp/secure.zip",
            relativeNames: ["secret.txt"],
            options: aesZipOpts,
            excludePatterns: [],
            password: secret,
            sevenZZPath: fake7zz
        ).get()
        #expect(aesZipSpec.executablePath == fake7zz)
        #expect(aesZipSpec.usesPTYPassword)
        #expect(aesZipSpec.arguments.contains("-tzip"))
        #expect(aesZipSpec.arguments.contains("-mx=5"))
        #expect(aesZipSpec.arguments.contains("-mem=AES256"))
        #expect(aesZipSpec.arguments.contains("-p"))
        #expect(!aesZipSpec.arguments.contains("-mhe=on"))
        #expect(!aesZipSpec.arguments.contains(where: { $0.contains(secret) }))

        // 3. Missing 7zz returns failure for .7z and AES-256 .zip
        let missingSevenZ = FileService.buildCompressCommand(
            archivePath: "/tmp/out.7z",
            relativeNames: ["a.txt"],
            options: ArchiveCreationOptions(format: .sevenZ),
            excludePatterns: [],
            password: nil,
            sevenZZPath: nil
        )
        if case .success = missingSevenZ {
            Issue.record("Expected failure when 7zz is missing for .7z format")
        }

        // 4. Plain ZIP with Fast compression and 100 MB split routes to /usr/bin/zip even without 7zz
        let splitZipOpts = ArchiveCreationOptions(
            format: .zip,
            compressionLevel: .fast,
            encryptionMethod: .none,
            encryptFileNames: false,
            splitVolumeSizeMB: 100
        )
        let splitZipSpec = try FileService.buildCompressCommand(
            archivePath: "/tmp/split.zip",
            relativeNames: ["big.bin"],
            options: splitZipOpts,
            excludePatterns: [],
            password: nil,
            sevenZZPath: nil
        ).get()
        #expect(splitZipSpec.executablePath == "/usr/bin/zip")
        #expect(!splitZipSpec.usesPTYPassword)
        #expect(splitZipSpec.arguments.contains("-1"))
        #expect(splitZipSpec.arguments.contains("-s"))
        #expect(splitZipSpec.arguments.contains("100m"))

        // 5. ZipCrypto ZIP routes to /usr/bin/zip with -e and PTY password
        let zipCryptoOpts = ArchiveCreationOptions(
            format: .zip,
            compressionLevel: .store,
            encryptionMethod: .zipCrypto
        )
        let zipCryptoSpec = try FileService.buildCompressCommand(
            archivePath: "/tmp/legacy.zip",
            relativeNames: ["a.txt"],
            options: zipCryptoOpts,
            excludePatterns: [],
            password: secret,
            sevenZZPath: nil
        ).get()
        #expect(zipCryptoSpec.executablePath == "/usr/bin/zip")
        #expect(zipCryptoSpec.usesPTYPassword)
        #expect(zipCryptoSpec.arguments.contains("-0"))
        #expect(zipCryptoSpec.arguments.contains("-e"))
        #expect(!zipCryptoSpec.arguments.contains(where: { $0.contains(secret) }))

        // 6. TAR formats map compression levels to GZIP / BZIP2 / XZ_OPT env vars
        let tarGzSpec = try FileService.buildCompressCommand(
            archivePath: "/tmp/a.tar.gz",
            relativeNames: ["a.txt"],
            options: ArchiveCreationOptions(format: .tarGz, compressionLevel: .maximum),
            excludePatterns: [],
            password: nil,
            sevenZZPath: nil
        ).get()
        #expect(tarGzSpec.executablePath == "/usr/bin/tar")
        #expect(tarGzSpec.environmentOverrides["GZIP"] == "-9")

        let tarBz2Spec = try FileService.buildCompressCommand(
            archivePath: "/tmp/a.tar.bz2",
            relativeNames: ["a.txt"],
            options: ArchiveCreationOptions(format: .tarBz2, compressionLevel: .fast),
            excludePatterns: [],
            password: nil,
            sevenZZPath: nil
        ).get()
        #expect(tarBz2Spec.environmentOverrides["BZIP2"] == "-1")

        let tarXzSpec = try FileService.buildCompressCommand(
            archivePath: "/tmp/a.tar.xz",
            relativeNames: ["a.txt"],
            options: ArchiveCreationOptions(format: .tarXz, compressionLevel: .store),
            excludePatterns: [],
            password: nil,
            sevenZZPath: nil
        ).get()
        #expect(tarXzSpec.environmentOverrides["XZ_OPT"] == "-0")
    }

    // MARK: - 5. Multi-Volume Discovery & Partial Output Cleanup

    @Test("generatedArchiveOutputURLs and cleanupPartialArchiveOutputs handle split volumes and preserve pre-existing files")
    func multiVolumeDiscoveryAndPartialCleanup() throws {
        let dir = try makeTempDir(prefix: "split-cleanup")
        defer { try? FileManager.default.removeItem(at: dir) }

        let unrelated = dir.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: unrelated)
        let preExisting = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])

        // Simulate 7z split outputs
        let sevenZTarget = dir.appendingPathComponent("backup.7z")
        for name in ["backup.7z.001", "backup.7z.002", "backup.7z.003"] {
            try Data("part".utf8).write(to: dir.appendingPathComponent(name))
        }
        let sevenZOpts = ArchiveCreationOptions(format: .sevenZ, splitVolumeSizeMB: 10)
        let found7z = FileService.generatedArchiveOutputURLs(for: sevenZTarget, options: sevenZOpts)
        #expect(found7z.map(\.lastPathComponent) == ["backup.7z.001", "backup.7z.002", "backup.7z.003"])

        FileService.cleanupPartialArchiveOutputs(for: sevenZTarget, options: sevenZOpts, preExistingFileNames: preExisting)
        for name in ["backup.7z.001", "backup.7z.002", "backup.7z.003"] {
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path))
        }
        #expect(FileManager.default.fileExists(atPath: unrelated.path))

        // Simulate /usr/bin/zip split outputs
        let zipTarget = dir.appendingPathComponent("bundle.zip")
        for name in ["bundle.z01", "bundle.z02", "bundle.zip"] {
            try Data("part".utf8).write(to: dir.appendingPathComponent(name))
        }
        let zipOpts = ArchiveCreationOptions(format: .zip, splitVolumeSizeMB: 10)
        let foundZip = FileService.generatedArchiveOutputURLs(for: zipTarget, options: zipOpts)
        #expect(Set(foundZip.map(\.lastPathComponent)) == Set(["bundle.z01", "bundle.z02", "bundle.zip"]))

        FileService.cleanupPartialArchiveOutputs(for: zipTarget, options: zipOpts, preExistingFileNames: preExisting)
        for name in ["bundle.z01", "bundle.z02", "bundle.zip"] {
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path))
        }
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }

    // MARK: - 6. Real Compression Integration Tests

    @Test("Split ZIP with Fast compression succeeds via /usr/bin/zip without 7zz")
    func splitZipCompressionViaSystemZip() throws {
        let dir = try makeTempDir(prefix: "split-zip-int")
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcFile = dir.appendingPathComponent("payload.bin")
        // Write ~1.5 MB of pseudo-random incompressible data so 1 MB split creates .z01 + .zip
        var bytes = [UInt8](repeating: 0, count: 1_500_000)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for idx in bytes.indices {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            bytes[idx] = UInt8(truncatingIfNeeded: state >> 56)
        }
        try Data(bytes).write(to: srcFile)

        let entry = FileService.makeEntry(for: srcFile)
        let outZip = dir.appendingPathComponent("split-test.zip")
        let opts = ArchiveCreationOptions(
            format: .zip,
            compressionLevel: .fast,
            encryptionMethod: .none,
            encryptFileNames: false,
            splitVolumeSizeMB: 1
        )

        let res = FileService.compress(
            [entry],
            to: outZip,
            options: opts,
            excludePatterns: [],
            password: nil,
            sevenZZPathOverride: nil
        )
        guard case .success = res else {
            Issue.record("Split ZIP creation failed: \(res)")
            return
        }

        let outputs = FileService.generatedArchiveOutputURLs(for: outZip, options: opts)
        let names = Set(outputs.map(\.lastPathComponent))
        #expect(names.contains("split-test.zip"))
        #expect(names.contains("split-test.z01"))
    }

    @Test("AES-256 ZIP and encrypted 7Z round-trip through 7zz and ArchiveBrowseService when 7zz is installed")
    func sevenZZEncryptedZipAndSevenZRoundTrip() throws {
        guard let sevenZZPath = ArchiveBrowseService.availableSevenZZTool() else {
            return
        }
        let dir = try makeTempDir(prefix: "sevenzz-roundtrip")
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcFile = dir.appendingPathComponent("confidential.txt")
        let payload = "top-secret-aes256-payload"
        try payload.write(to: srcFile, atomically: true, encoding: .utf8)
        let entry = FileService.makeEntry(for: srcFile)
        let password = "Strong!Password#2026"

        // 1. AES-256 ZIP
        let aesZipURL = dir.appendingPathComponent("vault.zip")
        let aesZipOpts = ArchiveCreationOptions(
            format: .zip,
            compressionLevel: .normal,
            encryptionMethod: .aes256
        )
        let zipRes = FileService.compress(
            [entry],
            to: aesZipURL,
            options: aesZipOpts,
            excludePatterns: [],
            password: password,
            sevenZZPathOverride: sevenZZPath
        )
        guard case .success = zipRes else {
            Issue.record("AES-256 ZIP creation failed: \(zipRes)")
            return
        }
        let zipExtractDir = dir.appendingPathComponent("zip-out", isDirectory: true)
        let zipExtractRes = ArchiveBrowseService.extractAll(from: aesZipURL, to: zipExtractDir, password: password)
        guard case .success = zipExtractRes else {
            Issue.record("AES-256 ZIP extraction failed: \(zipExtractRes)")
            return
        }
        let extractedZipText = try String(contentsOf: zipExtractDir.appendingPathComponent("confidential.txt"), encoding: .utf8)
        #expect(extractedZipText == payload)

        // 2. AES-256 7Z with Maximum compression and header encryption
        let sevenZURL = dir.appendingPathComponent("vault.7z")
        let sevenZOpts = ArchiveCreationOptions(
            format: .sevenZ,
            compressionLevel: .maximum,
            encryptionMethod: .aes256,
            encryptFileNames: true
        )
        let sevenZRes = FileService.compress(
            [entry],
            to: sevenZURL,
            options: sevenZOpts,
            excludePatterns: [],
            password: password,
            sevenZZPathOverride: sevenZZPath
        )
        guard case .success = sevenZRes else {
            Issue.record("Encrypted 7Z creation failed: \(sevenZRes)")
            return
        }
        let sevenZExtractDir = dir.appendingPathComponent("7z-out", isDirectory: true)
        let sevenZExtractRes = ArchiveBrowseService.extractAll(from: sevenZURL, to: sevenZExtractDir, password: password)
        guard case .success = sevenZExtractRes else {
            Issue.record("Encrypted 7Z extraction failed: \(sevenZExtractRes)")
            return
        }
        let extracted7zText = try String(contentsOf: sevenZExtractDir.appendingPathComponent("confidential.txt"), encoding: .utf8)
        #expect(extracted7zText == payload)
    }

    // MARK: - 7. TaskQueue Session-Only & Journal Persistence

    @MainActor
    @Test("TaskQueue keeps encrypted compress tasks session-only and persists unencrypted archive options")
    func taskQueueArchiveOptionsPersistenceAndSessionOnly() throws {
        let dir = try makeTempDir(prefix: "taskqueue-archive-opts")
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcFile = dir.appendingPathComponent("doc.txt")
        try "hello".write(to: srcFile, atomically: true, encoding: .utf8)
        let entry = FileService.makeEntry(for: srcFile)

        let queue = TaskQueue(journalURL: dir.appendingPathComponent("journal.json"))
        queue.maxConcurrent = 0

        let encryptedOpts = ArchiveCreationOptions(
            format: .zip,
            compressionLevel: .maximum,
            encryptionMethod: .aes256
        )
        let encryptedTask = queue.enqueue(
            [entry],
            kind: .compress,
            destination: dir,
            archiveOptions: encryptedOpts,
            archiveName: "secret",
            password: "pw"
        )
        #expect(encryptedTask.isSessionOnly)
        #expect(encryptedTask.persistedSpec == nil)

        let plainOpts = ArchiveCreationOptions(
            format: .sevenZ,
            compressionLevel: .fast,
            encryptionMethod: .none,
            encryptFileNames: false,
            splitVolumeSizeMB: 100
        )
        let plainTask = queue.enqueue(
            [entry],
            kind: .compress,
            destination: dir,
            archiveOptions: plainOpts,
            archiveName: "public"
        )
        #expect(!plainTask.isSessionOnly)
        let spec = try #require(plainTask.persistedSpec)
        #expect(spec.archiveFormat == .sevenZ)
        #expect(spec.archiveCompressionLevel == .fast)
        #expect(spec.archiveEncryptionMethod == ArchiveEncryptionMethod.none)
        #expect(spec.archiveSplitVolumeSizeMB == 100)
        #expect(spec.resolvedArchiveCreationOptions == plainOpts)
    }

    // MARK: - 8. CompressOptionsWindowController Dynamic UI, 7zz Hint, & Re-check

    @MainActor
    @Test("CompressOptionsWindowController adapts controls to format, 7zz availability, re-check, and confirms ArchiveCreationOptions")
    func compressOptionsWindowControllerDynamicBehavior() throws {
        _ = NSApplication.shared

        final class AvailabilityBox: @unchecked Sendable {
            var available = false
        }
        let availability = AvailabilityBox()

        let wc = CompressOptionsWindowController(
            defaultName: "Project",
            sevenZZAvailabilityProvider: { availability.available }
        )
        defer {
            wc.close()
            wc.window?.orderOut(nil)
        }

        // Default: ZIP, Normal, None, Split Off -> okBtn enabled, no 7zz hint
        #expect(wc.selectedFormat == .zip)
        #expect(wc.selectedCompressionLevel == .normal)
        #expect(wc.selectedEncryptionMethod == .none)
        #expect(wc.encryptFileNamesCheck.isHidden)
        #expect(wc.sevenZZHintLabel.isHidden)
        #expect(wc.recheckSevenZZBtn.superview == nil)
        #expect(wc.okBtn.isEnabled)

        // Selecting AES-256 on ZIP when 7zz is absent shows hint and disables Compress
        wc.selectEncryptionForTesting(.aes256)
        #expect(!wc.sevenZZHintLabel.isHidden)
        #expect(wc.sevenZZHintLabel.stringValue.contains("brew install sevenzip"))
        #expect(wc.recheckSevenZZBtn.superview != nil)
        #expect(!wc.okBtn.isEnabled)

        // Selecting 7Z when 7zz is absent shows encryptFileNamesCheck (since AES-256) and keeps Compress disabled
        wc.selectFormatForTesting(.sevenZ)
        #expect(!wc.encryptFileNamesCheck.isHidden)
        #expect(!wc.sevenZZHintLabel.isHidden)
        #expect(!wc.okBtn.isEnabled)

        // Simulate installing 7zz and clicking Re-check
        availability.available = true
        wc.triggerRecheckSevenZZForTesting()
        #expect(wc.sevenZZHintLabel.isHidden)
        #expect(wc.recheckSevenZZBtn.superview == nil)
        // Still disabled until password is entered for AES-256
        #expect(!wc.okBtn.isEnabled)

        wc.passwordField.stringValue = "my-secret"
        wc.passwordField.onTextChanged?("my-secret")
        #expect(wc.okBtn.isEnabled)

        // Enable filename encryption, Maximum compression, and Custom 250 MB split
        wc.selectCompressionLevelForTesting(.maximum)
        wc.encryptFileNamesCheck.isChecked = true
        wc.selectSplitPresetForTesting(.custom)
        #expect(!wc.customSplitField.isHidden)
        // Empty custom split disables Compress
        #expect(!wc.okBtn.isEnabled)
        wc.customSplitField.stringValue = "250"
        wc.customSplitField.onTextChanged?("250")
        #expect(wc.okBtn.isEnabled)

        var confirmedName: String?
        var confirmedOptions: ArchiveCreationOptions?
        var confirmedPassword: String?
        wc.onConfirmOptions = { name, options, _, pwd in
            confirmedName = name
            confirmedOptions = options
            confirmedPassword = pwd
        }
        wc.triggerConfirmForTesting()

        #expect(confirmedName == "Project")
        #expect(
            confirmedOptions
                == ArchiveCreationOptions(
                    format: .sevenZ,
                    compressionLevel: .maximum,
                    encryptionMethod: .aes256,
                    encryptFileNames: true,
                    splitVolumeSizeMB: 250
                )
        )
        #expect(confirmedPassword == "my-secret")
    }

    // MARK: - 9. Batch Archive Extraction & Multi-Archive Context Menu

    @MainActor
    private func waitForTaskCompletion(_ task: TaskQueue.TaskItem, timeoutSeconds: Double = 10.0) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            switch task.state {
            case .finished, .failed, .cancelled:
                return true
            case .waiting, .running, .paused:
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
        return false
    }

    @MainActor
    @Test("TaskQueue batch .extract unpacks multiple archives in both separate-subfolder and direct modes")
    func taskQueueBatchExtractBothSubfolderModes() async throws {
        let root = try makeTempDir(prefix: "batch-extract-modes")
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = root.appendingPathComponent("alpha.txt")
        let fileB = root.appendingPathComponent("beta.txt")
        try "alpha-payload".write(to: fileA, atomically: true, encoding: .utf8)
        try "beta-payload".write(to: fileB, atomically: true, encoding: .utf8)

        let zipA = root.appendingPathComponent("first.zip")
        let zipB = root.appendingPathComponent("second.tar.gz")
        guard case .success = FileService.compress([FileService.makeEntry(for: fileA)], to: zipA, format: .zip),
            case .success = FileService.compress([FileService.makeEntry(for: fileB)], to: zipB, format: .tarGz)
        else {
            Issue.record("Failed to create test archives for batch extraction")
            return
        }

        let entryA = FileService.makeEntry(for: zipA)
        let entryB = FileService.makeEntry(for: zipB)

        let queue = TaskQueue(journalURL: root.appendingPathComponent("journal.json"))
        var completedEvents: [(TaskQueue.Kind, [(from: URL, to: URL)])] = []
        queue.onTransferCompleted = { kind, pairs in
            completedEvents.append((kind, pairs))
        }

        // 1. Separate subfolders enabled (default)
        let separateDest = root.appendingPathComponent("separate-out", isDirectory: true)
        try FileManager.default.createDirectory(at: separateDest, withIntermediateDirectories: true)
        let separateTask = queue.enqueue(
            [entryA, entryB],
            kind: .extract,
            destination: separateDest,
            extractToSeparateSubfolders: true
        )
        #expect(separateTask.persistedSpec?.extractToSeparateSubfolders == true)
        let separateFinished = await waitForTaskCompletion(separateTask)
        #expect(separateFinished)
        if case .finished = separateTask.state {
            // Expected
        } else {
            Issue.record("Expected separate-subfolder batch extract to succeed, got \(separateTask.state)")
        }
        #expect(completedEvents.count == 1)
        #expect(completedEvents.first?.0 == .extract)
        #expect(completedEvents.first?.1.count == 2)
        #expect(try String(contentsOf: separateDest.appendingPathComponent("first/alpha.txt"), encoding: .utf8) == "alpha-payload")
        #expect(try String(contentsOf: separateDest.appendingPathComponent("second/beta.txt"), encoding: .utf8) == "beta-payload")

        // 2. Direct extraction into destination (separate subfolders disabled)
        let directDest = root.appendingPathComponent("direct-out", isDirectory: true)
        try FileManager.default.createDirectory(at: directDest, withIntermediateDirectories: true)
        let directTask = queue.enqueue(
            [entryA, entryB],
            kind: .extract,
            destination: directDest,
            extractToSeparateSubfolders: false
        )
        #expect(directTask.persistedSpec?.extractToSeparateSubfolders == false)
        let directFinished = await waitForTaskCompletion(directTask)
        #expect(directFinished)
        if case .finished = directTask.state {
            // Expected
        } else {
            Issue.record("Expected direct batch extract to succeed, got \(directTask.state)")
        }
        #expect(completedEvents.count == 2)
        #expect(completedEvents.last?.0 == .extract)
        #expect(completedEvents.last?.1.count == 2)
        #expect(try String(contentsOf: directDest.appendingPathComponent("alpha.txt"), encoding: .utf8) == "alpha-payload")
        #expect(try String(contentsOf: directDest.appendingPathComponent("beta.txt"), encoding: .utf8) == "beta-payload")
    }

    @MainActor
    @Test("TaskQueue batch .extract filters mixed selections to local archives and continues past corrupt archives")
    func taskQueueBatchExtractMixedSelectionAndPartialFailure() async throws {
        let root = try makeTempDir(prefix: "batch-extract-mixed")
        defer { try? FileManager.default.removeItem(at: root) }

        let plainFile = root.appendingPathComponent("notes.txt")
        try "plain-note".write(to: plainFile, atomically: true, encoding: .utf8)
        let validZip = root.appendingPathComponent("good.zip")
        guard case .success = FileService.compress([FileService.makeEntry(for: plainFile)], to: validZip, format: .zip) else {
            Issue.record("Failed to create valid ZIP")
            return
        }

        let remoteArchive = FileEntry(
            url: URL(string: "sftp://example.com/remote.zip")!,
            name: "remote.zip",
            isDirectory: false,
            isRemote: true
        )

        let queue = TaskQueue(journalURL: root.appendingPathComponent("journal.json"))
        var completedEvents: [(TaskQueue.Kind, [(from: URL, to: URL)])] = []
        queue.onTransferCompleted = { kind, pairs in
            completedEvents.append((kind, pairs))
        }

        // 1. Mixed selection (plain file + remote archive + valid local archive) extracts valid archive cleanly
        let mixedDest = root.appendingPathComponent("mixed-out", isDirectory: true)
        try FileManager.default.createDirectory(at: mixedDest, withIntermediateDirectories: true)
        let mixedTask = queue.enqueue(
            [FileService.makeEntry(for: plainFile), remoteArchive, FileService.makeEntry(for: validZip)],
            kind: .extract,
            destination: mixedDest,
            extractToSeparateSubfolders: true
        )
        let mixedFinished = await waitForTaskCompletion(mixedTask)
        #expect(mixedFinished)
        if case .finished = mixedTask.state {
            // Expected
        } else {
            Issue.record("Expected mixed-selection batch extract to succeed, got \(mixedTask.state)")
        }
        #expect(completedEvents.count == 1)
        #expect(completedEvents.first?.0 == .extract)
        #expect(completedEvents.first?.1.count == 1)
        #expect(try String(contentsOf: mixedDest.appendingPathComponent("good/notes.txt"), encoding: .utf8) == "plain-note")

        // 2. Corrupt archive + valid archive: valid archive still extracts while failure is recorded for corrupt archive
        let corruptZip = root.appendingPathComponent("broken.zip")
        try Data("corrupt-data".utf8).write(to: corruptZip)
        let partialDest = root.appendingPathComponent("partial-out", isDirectory: true)
        try FileManager.default.createDirectory(at: partialDest, withIntermediateDirectories: true)
        let partialTask = queue.enqueue(
            [FileService.makeEntry(for: corruptZip), FileService.makeEntry(for: validZip)],
            kind: .extract,
            destination: partialDest,
            extractToSeparateSubfolders: true
        )
        let partialFinished = await waitForTaskCompletion(partialTask)
        #expect(partialFinished)
        if case .failed = partialTask.state {
            // Expected partial failure
        } else {
            Issue.record("Expected batch with corrupt archive to end in .failed, got \(partialTask.state)")
        }
        #expect(completedEvents.count == 2)
        #expect(completedEvents.last?.0 == .extract)
        #expect(completedEvents.last?.1.count == 1)
        #expect(partialTask.errorEntries.count == 1)
        #expect(partialTask.errorEntries.first?.itemName == "broken.zip")
        #expect(try String(contentsOf: partialDest.appendingPathComponent("good/notes.txt"), encoding: .utf8) == "plain-note")
    }

    @MainActor
    @Test("FileContextMenu exposes Extract Here, Extract to Folder, and Test Archive Integrity for multi-archive and mixed selections")
    func fileContextMenuMultiArchiveAndMixedSelections() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir(prefix: "menu-multi-archive")
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipA = dir.appendingPathComponent("a.zip")
        let zipB = dir.appendingPathComponent("b.tar.gz")
        let note = dir.appendingPathComponent("note.txt")
        try Data().write(to: zipA)
        try Data().write(to: zipB)
        try Data().write(to: note)

        let entryA = FileService.makeEntry(for: zipA)
        let entryB = FileService.makeEntry(for: zipB)
        let entryNote = FileService.makeEntry(for: note)

        let builder = FileContextMenu()
        let archiveTitle = GotooL10n.text("contextMenu.archive", defaultValue: "Archive & Compress")
        let browseTitle = GotooL10n.text("contextMenu.browseArchive", defaultValue: "Browse Archive Contents…")
        let systemTitle = GotooL10n.text("contextMenu.openArchiveWithSystem", defaultValue: "Open with System Archive Utility")
        let extractHereTitle = GotooL10n.text("contextMenu.extractHere", defaultValue: "Extract Here")
        let extractToFolderTitle = GotooL10n.text("contextMenu.archiveExtractToFolder", defaultValue: "Extract to Folder…")
        let testTitle = GotooL10n.text("contextMenu.testArchiveIntegrity", defaultValue: "Test Archive Integrity")

        // Multi-archive selection shows batch extract & test, hides single-only actions
        let multiMenu = builder.buildMenu(for: [entryA, entryB], directory: dir, hasClipboard: false, hasOtherPane: false)
        let multiSub = try #require(multiMenu.items.first { $0.title == archiveTitle }?.submenu)
        let multiTitles = multiSub.items.map(\.title)
        #expect(multiTitles.contains(extractHereTitle))
        #expect(multiTitles.contains(extractToFolderTitle))
        #expect(multiTitles.contains(testTitle))
        #expect(!multiTitles.contains(browseTitle))
        #expect(!multiTitles.contains(systemTitle))

        // Mixed selection (archive + regular file) also shows batch extract & test
        let mixedMenu = builder.buildMenu(for: [entryNote, entryA], directory: dir, hasClipboard: false, hasOtherPane: false)
        let mixedSub = try #require(mixedMenu.items.first { $0.title == archiveTitle }?.submenu)
        let mixedTitles = mixedSub.items.map(\.title)
        #expect(mixedTitles.contains(extractHereTitle))
        #expect(mixedTitles.contains(extractToFolderTitle))
        #expect(mixedTitles.contains(testTitle))
        #expect(!mixedTitles.contains(browseTitle))
        #expect(!mixedTitles.contains(systemTitle))
    }
}
