import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Comprehensive Optimization Regressions", .serialized)
struct ComprehensiveOptimizationTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-opt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("ArchiveBrowseService.validateSafeExtraction rejects Zip-Slip traversal and escaping symlinks")
    func archiveExtractionRejectsTraversalAndEscapingSymlinks() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dest = dir.appendingPathComponent("extract-dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        // Create a tar archive containing a symlink pointing outside destination
        let stage = dir.appendingPathComponent("stage", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        let escapeLink = stage.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(atPath: escapeLink.path, withDestinationPath: "../../etc/passwd")

        let evilTar = dir.appendingPathComponent("evil.tar")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        proc.currentDirectoryURL = stage
        proc.arguments = ["-cf", evilTar.path, "escape"]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let validation = ArchiveBrowseService.validateSafeExtraction(of: evilTar, to: dest)
        if case .success = validation {
            Issue.record("Expected validateSafeExtraction to reject escaping symlink")
        }

        let entry = FileService.makeEntry(for: evilTar)
        let extractRes = FileService.extract(entry, to: dest)
        if case .success = extractRes {
            Issue.record("Expected FileService.extract to reject escaping symlink archive")
        }
    }

    private func runArchiveTool(_ executable: String, args: [String], cwd: URL) throws -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.currentDirectoryURL = cwd
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus
    }

    @Test("Archive extraction fails closed when tar -tvf cannot parse a malformed ZIP archive")
    func archiveExtractionFailsClosedOnMalformedZip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let malformedZip = dir.appendingPathComponent("malformed.zip")
        try Data("not-a-valid-zip-archive".utf8).write(to: malformedZip)

        let dest = dir.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        if case .success = ArchiveBrowseService.validateSafeExtraction(of: malformedZip, to: dest) {
            Issue.record("Expected validateSafeExtraction to fail closed on malformed ZIP")
        }

        let entry = FileService.makeEntry(for: malformedZip)
        if case .success = FileService.extract(entry, to: dest) {
            Issue.record("Expected FileService.extract to fail closed on malformed ZIP")
        }

        if case .success = ArchiveBrowseService.extractSelected(["anything.txt"], from: malformedZip, to: dest) {
            Issue.record("Expected ArchiveBrowseService.extractSelected to fail closed on malformed ZIP")
        }
    }

    @Test("All extraction paths reject escaping symlinks in ZIP/TAR and hardlinks in TAR")
    func archiveExtractionRejectsEscapingSymlinksAndHardlinks() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let symlinkStage = dir.appendingPathComponent("symlink-stage", isDirectory: true)
        try fm.createDirectory(at: symlinkStage, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            atPath: symlinkStage.appendingPathComponent("escape").path,
            withDestinationPath: "../../etc/passwd"
        )

        let escapeZip = dir.appendingPathComponent("escape.zip")
        #expect(try runArchiveTool("/usr/bin/zip", args: ["-y", "-q", escapeZip.path, "escape"], cwd: symlinkStage) == 0)

        let escapeTar = dir.appendingPathComponent("escape.tar")
        #expect(try runArchiveTool("/usr/bin/tar", args: ["-cf", escapeTar.path, "escape"], cwd: symlinkStage) == 0)

        let hardlinkStage = dir.appendingPathComponent("hardlink-stage", isDirectory: true)
        try fm.createDirectory(at: hardlinkStage, withIntermediateDirectories: true)
        let targetFile = hardlinkStage.appendingPathComponent("target.txt")
        let hardlinkFile = hardlinkStage.appendingPathComponent("alias.txt")
        try Data("payload".utf8).write(to: targetFile)
        try fm.linkItem(at: targetFile, to: hardlinkFile)

        let hardlinkTar = dir.appendingPathComponent("hardlink.tar")
        #expect(try runArchiveTool("/usr/bin/tar", args: ["-cf", hardlinkTar.path, "target.txt", "alias.txt"], cwd: hardlinkStage) == 0)

        let backend = SystemAppInstallerBackend()

        for (label, archiveURL, selectedPaths, isZip) in [
            ("escape.zip", escapeZip, ["escape"], true),
            ("escape.tar", escapeTar, ["escape"], false),
            ("hardlink.tar", hardlinkTar, ["target.txt", "alias.txt"], false),
        ] {
            let dest = dir.appendingPathComponent("dest-\(label)", isDirectory: true)
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)

            if case .success = ArchiveBrowseService.validateSafeExtraction(of: archiveURL, to: dest) {
                Issue.record("Expected validateSafeExtraction to reject \(label)")
            }

            if case .success = FileService.extract(FileService.makeEntry(for: archiveURL), to: dest) {
                Issue.record("Expected FileService.extract to reject \(label)")
            }

            if case .success = ArchiveBrowseService.extractSelected(selectedPaths, from: archiveURL, to: dest) {
                Issue.record("Expected extractSelected to reject \(label)")
            }

            if isZip {
                do {
                    try await backend.extractZipArchive(at: archiveURL, to: dest)
                    Issue.record("Expected SystemAppInstallerBackend.extractZipArchive to reject \(label)")
                } catch is AppInstallerError {
                    // Expected
                }
            }

            let remaining = try fm.contentsOfDirectory(atPath: dest.path)
            #expect(remaining.isEmpty, "Expected no files written to destination for \(label)")
        }
    }

    @Test("All extraction paths reject chained symlinks without writing canary outside destination")
    func archiveExtractionRejectsChainedSymlinks() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let linksStage = dir.appendingPathComponent("links-stage", isDirectory: true)
        try fm.createDirectory(at: linksStage, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: linksStage.appendingPathComponent("a").path, withDestinationPath: "sub")
        try fm.createSymbolicLink(atPath: linksStage.appendingPathComponent("sub").path, withDestinationPath: "../..")

        let chainedZip = dir.appendingPathComponent("chained.zip")
        #expect(try runArchiveTool("/usr/bin/zip", args: ["-y", "-q", chainedZip.path, "a", "sub"], cwd: linksStage) == 0)

        let payloadStage = dir.appendingPathComponent("payload-stage", isDirectory: true)
        let payloadSub = payloadStage.appendingPathComponent("a", isDirectory: true)
        try fm.createDirectory(at: payloadSub, withIntermediateDirectories: true)
        try Data("canary".utf8).write(to: payloadSub.appendingPathComponent("canary.txt"))
        #expect(try runArchiveTool("/usr/bin/zip", args: ["-q", chainedZip.path, "a/canary.txt"], cwd: payloadStage) == 0)

        let nestedParent = dir.appendingPathComponent("nested", isDirectory: true)
        let dest = nestedParent.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)

        let outerCanary1 = nestedParent.appendingPathComponent("canary.txt")
        let outerCanary2 = dir.appendingPathComponent("canary.txt")

        if case .success = FileService.extract(FileService.makeEntry(for: chainedZip), to: dest) {
            Issue.record("Expected FileService.extract to reject chained symlink ZIP")
        }
        #expect(!fm.fileExists(atPath: outerCanary1.path))
        #expect(!fm.fileExists(atPath: outerCanary2.path))

        if case .success = ArchiveBrowseService.extractSelected(["a", "sub", "a/canary.txt"], from: chainedZip, to: dest) {
            Issue.record("Expected extractSelected to reject chained symlink ZIP")
        }
        #expect(!fm.fileExists(atPath: outerCanary1.path))
        #expect(!fm.fileExists(atPath: outerCanary2.path))

        let backend = SystemAppInstallerBackend()
        do {
            try await backend.extractZipArchive(at: chainedZip, to: dest)
            Issue.record("Expected SystemAppInstallerBackend.extractZipArchive to reject chained symlink ZIP")
        } catch is AppInstallerError {
            // Expected
        }
        #expect(!fm.fileExists(atPath: outerCanary1.path))
        #expect(!fm.fileExists(atPath: outerCanary2.path))
    }

    @Test("ArchiveBrowseService.extractSelected rejects symlink-based selective extraction without touching target path")
    func archiveBrowseServiceSelectiveExtractionRejectsSymlinkTraversal() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let linkStage = dir.appendingPathComponent("sel-link", isDirectory: true)
        try fm.createDirectory(at: linkStage, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: linkStage.appendingPathComponent("out").path, withDestinationPath: "..")

        let selectiveZip = dir.appendingPathComponent("selective.zip")
        #expect(try runArchiveTool("/usr/bin/zip", args: ["-y", "-q", selectiveZip.path, "out"], cwd: linkStage) == 0)

        let fileStage = dir.appendingPathComponent("sel-file", isDirectory: true)
        let outDir = fileStage.appendingPathComponent("out", isDirectory: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        try Data("escaped".utf8).write(to: outDir.appendingPathComponent("pwned.txt"))
        #expect(try runArchiveTool("/usr/bin/zip", args: ["-q", selectiveZip.path, "out/pwned.txt"], cwd: fileStage) == 0)

        let dest = dir.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        let escapedTarget = dir.appendingPathComponent("pwned.txt")

        if case .success = ArchiveBrowseService.extractSelected(["out", "out/pwned.txt"], from: selectiveZip, to: dest) {
            Issue.record("Expected extractSelected to reject symlink traversal in ZIP")
        }
        #expect(!fm.fileExists(atPath: escapedTarget.path))
    }

    @Test("SystemAppInstallerBackend.extractZipArchive allows benign internal .framework symlinks inside .app bundles")
    func appInstallerAllowsBenignInternalFrameworkSymlinks() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let stage = dir.appendingPathComponent("app-stage", isDirectory: true)
        let versionsA = stage.appendingPathComponent("Demo.app/Contents/Frameworks/Foo.framework/Versions/A", isDirectory: true)
        try fm.createDirectory(at: versionsA, withIntermediateDirectories: true)
        try Data("framework-binary".utf8).write(to: versionsA.appendingPathComponent("Foo"))

        let versionsDir = versionsA.deletingLastPathComponent()
        try fm.createSymbolicLink(atPath: versionsDir.appendingPathComponent("Current").path, withDestinationPath: "A")
        let frameworkDir = versionsDir.deletingLastPathComponent()
        try fm.createSymbolicLink(atPath: frameworkDir.appendingPathComponent("Foo").path, withDestinationPath: "Versions/Current/Foo")

        let appZip = dir.appendingPathComponent("DemoApp.zip")
        #expect(try runArchiveTool("/usr/bin/zip", args: ["-y", "-r", "-q", appZip.path, "Demo.app"], cwd: stage) == 0)

        let dest = dir.appendingPathComponent("install-dest", isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)

        let backend = SystemAppInstallerBackend()
        try await backend.extractZipArchive(at: appZip, to: dest)

        let extractedBinary = dest.appendingPathComponent("Demo.app/Contents/Frameworks/Foo.framework/Foo")
        #expect(try String(contentsOf: extractedBinary, encoding: .utf8) == "framework-binary")
    }

    private func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ 0xEDB8_8320
                } else {
                    crc >>= 1
                }
            }
        }
        return ~crc
    }

    private func appendLE16(_ value: UInt16, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendLE32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func makeMinimalZipData(
        entries: [(name: String, payload: Data, isSymlink: Bool)],
        baseOffset: UInt32 = 0
    ) -> Data {
        var localParts = Data()
        var centralParts = Data()
        let utf8Flag: UInt16 = 0x0800
        let dosDate2024Jan1: UInt16 = 0x5821

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let offset = baseOffset + UInt32(localParts.count)
            let checksum = crc32(entry.payload)
            let size = UInt32(entry.payload.count)

            appendLE32(0x0403_4B50, to: &localParts)
            appendLE16(20, to: &localParts)
            appendLE16(utf8Flag, to: &localParts)
            appendLE16(0, to: &localParts)
            appendLE16(0, to: &localParts)
            appendLE16(dosDate2024Jan1, to: &localParts)
            appendLE32(checksum, to: &localParts)
            appendLE32(size, to: &localParts)
            appendLE32(size, to: &localParts)
            appendLE16(UInt16(nameData.count), to: &localParts)
            appendLE16(0, to: &localParts)
            localParts.append(nameData)
            localParts.append(entry.payload)

            let unixMode: UInt32 = entry.isSymlink ? 0o120777 : 0o100644
            let externalAttrs: UInt32 = unixMode << 16

            appendLE32(0x0201_4B50, to: &centralParts)
            appendLE16((3 << 8) | 20, to: &centralParts)
            appendLE16(20, to: &centralParts)
            appendLE16(utf8Flag, to: &centralParts)
            appendLE16(0, to: &centralParts)
            appendLE16(0, to: &centralParts)
            appendLE16(dosDate2024Jan1, to: &centralParts)
            appendLE32(checksum, to: &centralParts)
            appendLE32(size, to: &centralParts)
            appendLE32(size, to: &centralParts)
            appendLE16(UInt16(nameData.count), to: &centralParts)
            appendLE16(0, to: &centralParts)
            appendLE16(0, to: &centralParts)
            appendLE16(0, to: &centralParts)
            appendLE16(0, to: &centralParts)
            appendLE32(externalAttrs, to: &centralParts)
            appendLE32(offset, to: &centralParts)
            centralParts.append(nameData)
        }

        let cdOffset = baseOffset + UInt32(localParts.count)
        let cdSize = UInt32(centralParts.count)
        var archive = localParts
        archive.append(centralParts)
        appendLE32(0x0605_4B50, to: &archive)
        appendLE16(0, to: &archive)
        appendLE16(0, to: &archive)
        appendLE16(UInt16(entries.count), to: &archive)
        appendLE16(UInt16(entries.count), to: &archive)
        appendLE32(cdSize, to: &archive)
        appendLE32(cdOffset, to: &archive)
        appendLE16(0, to: &archive)

        return archive
    }

    private func writeMinimalZip(
        entries: [(name: String, payload: Data, isSymlink: Bool)],
        to url: URL
    ) throws {
        let archive = makeMinimalZipData(entries: entries)
        try archive.write(to: url)
    }

    @Test("All extraction paths reject mixed-case symlink chains without writing canary outside destination")
    func archiveExtractionRejectsMixedCaseSymlinkChains() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let mixedCaseZip = dir.appendingPathComponent("mixed-case.zip")
        try writeMinimalZip(
            entries: [
                (name: "d/l1", payload: Data("..".utf8), isSymlink: true),
                (name: "D/L1/l2", payload: Data("..".utf8), isSymlink: true),
                (name: "d/l1/l2/canary.txt", payload: Data("canary".utf8), isSymlink: false),
            ],
            to: mixedCaseZip
        )

        let nestedParent = dir.appendingPathComponent("nested", isDirectory: true)
        let dest = nestedParent.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)

        let outerCanary1 = nestedParent.appendingPathComponent("canary.txt")
        let outerCanary2 = dir.appendingPathComponent("canary.txt")

        if case .success = ArchiveBrowseService.validateSafeExtraction(of: mixedCaseZip, to: dest) {
            Issue.record("Expected validateSafeExtraction to reject mixed-case symlink chain")
        }

        if case .success = FileService.extract(FileService.makeEntry(for: mixedCaseZip), to: dest) {
            Issue.record("Expected FileService.extract to reject mixed-case symlink chain")
        }
        #expect(!fm.fileExists(atPath: outerCanary1.path))
        #expect(!fm.fileExists(atPath: outerCanary2.path))

        if case .success = ArchiveBrowseService.extractSelected(
            ["d/l1", "D/L1/l2", "d/l1/l2/canary.txt"],
            from: mixedCaseZip,
            to: dest
        ) {
            Issue.record("Expected extractSelected to reject mixed-case symlink chain")
        }
        #expect(!fm.fileExists(atPath: outerCanary1.path))
        #expect(!fm.fileExists(atPath: outerCanary2.path))

        let backend = SystemAppInstallerBackend()
        do {
            try await backend.extractZipArchive(at: mixedCaseZip, to: dest)
            Issue.record("Expected SystemAppInstallerBackend.extractZipArchive to reject mixed-case symlink chain")
        } catch is AppInstallerError {
            // Expected
        }
        #expect(!fm.fileExists(atPath: outerCanary1.path))
        #expect(!fm.fileExists(atPath: outerCanary2.path))
        #expect(try fm.contentsOfDirectory(atPath: dest.path).isEmpty)
    }

    @Test("All extraction paths reject Unicode NFC/NFD-colliding symlink chains and symlink collisions")
    func archiveExtractionRejectsUnicodeCollidingSymlinkChains() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let nfcCafe = "caf\u{00E9}"
        let nfdCafe = "cafe\u{0301}"

        let unicodeChainZip = dir.appendingPathComponent("unicode-chain.zip")
        try writeMinimalZip(
            entries: [
                (name: "d/\(nfcCafe)", payload: Data("..".utf8), isSymlink: true),
                (name: "d/\(nfdCafe)/l2", payload: Data("..".utf8), isSymlink: true),
                (name: "d/\(nfcCafe)/l2/canary.txt", payload: Data("canary".utf8), isSymlink: false),
            ],
            to: unicodeChainZip
        )

        let nestedParent = dir.appendingPathComponent("nested-unicode", isDirectory: true)
        let dest = nestedParent.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)

        let outerCanary1 = nestedParent.appendingPathComponent("canary.txt")
        let outerCanary2 = dir.appendingPathComponent("canary.txt")

        if case .success = ArchiveBrowseService.validateSafeExtraction(of: unicodeChainZip, to: dest) {
            Issue.record("Expected validateSafeExtraction to reject NFC/NFD symlink chain")
        }

        if case .success = FileService.extract(FileService.makeEntry(for: unicodeChainZip), to: dest) {
            Issue.record("Expected FileService.extract to reject NFC/NFD symlink chain")
        }
        #expect(!fm.fileExists(atPath: outerCanary1.path))
        #expect(!fm.fileExists(atPath: outerCanary2.path))

        if case .success = ArchiveBrowseService.extractSelected(
            ["d/\(nfcCafe)", "d/\(nfdCafe)/l2", "d/\(nfcCafe)/l2/canary.txt"],
            from: unicodeChainZip,
            to: dest
        ) {
            Issue.record("Expected extractSelected to reject NFC/NFD symlink chain")
        }
        #expect(!fm.fileExists(atPath: outerCanary1.path))
        #expect(!fm.fileExists(atPath: outerCanary2.path))

        let backend = SystemAppInstallerBackend()
        do {
            try await backend.extractZipArchive(at: unicodeChainZip, to: dest)
            Issue.record("Expected SystemAppInstallerBackend.extractZipArchive to reject NFC/NFD symlink chain")
        } catch is AppInstallerError {
            // Expected
        }
        #expect(!fm.fileExists(atPath: outerCanary1.path))
        #expect(!fm.fileExists(atPath: outerCanary2.path))
        #expect(try fm.contentsOfDirectory(atPath: dest.path).isEmpty)

        // Also reject NFC/NFD collision where one entry is a symlink and another is a regular file
        let collisionZip = dir.appendingPathComponent("unicode-collision.zip")
        try writeMinimalZip(
            entries: [
                (name: nfcCafe, payload: Data("safe.txt".utf8), isSymlink: true),
                (name: nfdCafe, payload: Data("overwrite".utf8), isSymlink: false),
                (name: "safe.txt", payload: Data("ok".utf8), isSymlink: false),
            ],
            to: collisionZip
        )
        if case .success = ArchiveBrowseService.validateSafeExtraction(of: collisionZip, to: dest) {
            Issue.record("Expected validateSafeExtraction to reject NFC/NFD symlink-file collision")
        }
    }

    private final class PluginSettingsBox: @unchecked Sendable {
        var value: PluginSystemSettings
        init(_ value: PluginSystemSettings) {
            self.value = value
        }
    }

    @MainActor
    @Test("All ZIP extraction paths reject TAR+ZIP polyglot archives without writing files outside staging")
    func archiveExtractionRejectsTarZipPolyglot() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let tarStage = dir.appendingPathComponent("tar-stage", isDirectory: true)
        try fm.createDirectory(at: tarStage, withIntermediateDirectories: true)
        try Data("benign".utf8).write(to: tarStage.appendingPathComponent("benign.txt"))

        let benignTar = dir.appendingPathComponent("benign.tar")
        #expect(try runArchiveTool("/usr/bin/tar", args: ["--format", "ustar", "-cf", benignTar.path, "benign.txt"], cwd: tarStage) == 0)

        let tarData = try Data(contentsOf: benignTar)
        let evilZipData = makeMinimalZipData(
            entries: [
                (name: "out", payload: Data("..".utf8), isSymlink: true),
                (name: "out/pwned.txt", payload: Data("pwned".utf8), isSymlink: false),
            ],
            baseOffset: UInt32(tarData.count)
        )

        var polyglotData = tarData
        polyglotData.append(evilZipData)
        let polyglotZip = dir.appendingPathComponent("polyglot.zip")
        try polyglotData.write(to: polyglotZip)

        let nestedParent = dir.appendingPathComponent("nested-polyglot", isDirectory: true)
        let dest = nestedParent.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        let outerCanary = nestedParent.appendingPathComponent("pwned.txt")

        if case .success = ArchiveBrowseService.validateSafeExtraction(of: polyglotZip, to: dest) {
            Issue.record("Expected validateSafeExtraction to reject TAR+ZIP polyglot")
        }

        if case .success = ArchiveBrowseService.listEntries(in: polyglotZip) {
            Issue.record("Expected listEntries to fail closed on TAR+ZIP polyglot")
        }

        if case .success = FileService.extract(FileService.makeEntry(for: polyglotZip), to: dest) {
            Issue.record("Expected FileService.extract to reject TAR+ZIP polyglot")
        }
        #expect(!fm.fileExists(atPath: outerCanary.path))

        if case .success = ArchiveBrowseService.extractSelected(["out", "out/pwned.txt"], from: polyglotZip, to: dest) {
            Issue.record("Expected extractSelected to reject TAR+ZIP polyglot")
        }
        #expect(!fm.fileExists(atPath: outerCanary.path))

        let backend = SystemAppInstallerBackend()
        do {
            try await backend.extractZipArchive(at: polyglotZip, to: dest)
            Issue.record("Expected SystemAppInstallerBackend.extractZipArchive to reject TAR+ZIP polyglot")
        } catch is AppInstallerError {
            // Expected
        }
        #expect(!fm.fileExists(atPath: outerCanary.path))
        #expect(try fm.contentsOfDirectory(atPath: dest.path).isEmpty)

        let settingsBox = PluginSettingsBox(PluginSystemSettings(enabled: true))
        let pluginWorkspace = dir.appendingPathComponent("plugin-polyglot", isDirectory: true)
        let manager = PluginManager(
            builtInDirectory: pluginWorkspace.appendingPathComponent("BuiltIn", isDirectory: true),
            installedDirectory: pluginWorkspace.appendingPathComponent("Installed", isDirectory: true),
            pluginDataDirectory: pluginWorkspace.appendingPathComponent("PluginData", isDirectory: true),
            settingsProvider: { settingsBox.value },
            settingsUpdater: { mutate in mutate(&settingsBox.value) }
        )

        let pluginInstallResult = await manager.installPluginAsync(from: polyglotZip)
        if case .failure(.unsafeArchive) = pluginInstallResult {
            // Expected
        } else {
            Issue.record("Expected PluginManager.installPluginAsync to reject TAR+ZIP polyglot with unsafeArchive, got \(pluginInstallResult)")
        }
        #expect(!fm.fileExists(atPath: outerCanary.path))
    }

    @MainActor
    @Test("PluginManager.installPluginAsync rejects ZIP archives containing any symlink entry")
    func pluginManagerRejectsZipWithAnySymlink() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let manifestJSON = """
            {
              "schemaVersion": 1,
              "id": "com.gotoo.symlinkplugin",
              "name": "Symlink Plugin",
              "version": "1.0.0",
              "kind": ["widget"],
              "slots": ["slot.rightPanel.tab"],
              "widget": {
                "entry": "ui/index.html",
                "tabTitle": "Symlink",
                "symbolName": "link",
                "preferredMinWidth": 220
              },
              "permissions": ["theme.read"]
            }
            """
        let symlinkPluginZip = dir.appendingPathComponent("symlink-plugin.zip")
        try writeMinimalZip(
            entries: [
                (name: "manifest.json", payload: Data(manifestJSON.utf8), isSymlink: false),
                (name: "ui/index.html", payload: Data("<!doctype html><html><body>ok</body></html>".utf8), isSymlink: false),
                (name: "link.txt", payload: Data("manifest.json".utf8), isSymlink: true),
            ],
            to: symlinkPluginZip
        )

        let settingsBox = PluginSettingsBox(PluginSystemSettings(enabled: true))
        let installedDir = dir.appendingPathComponent("Installed", isDirectory: true)
        let manager = PluginManager(
            builtInDirectory: dir.appendingPathComponent("BuiltIn", isDirectory: true),
            installedDirectory: installedDir,
            pluginDataDirectory: dir.appendingPathComponent("PluginData", isDirectory: true),
            settingsProvider: { settingsBox.value },
            settingsUpdater: { mutate in mutate(&settingsBox.value) }
        )

        let installResult = await manager.installPluginAsync(from: symlinkPluginZip)
        if case .failure(.unsafeArchive) = installResult {
            // Expected
        } else {
            Issue.record("Expected PluginManager.installPluginAsync to reject ZIP containing symlink entry, got \(installResult)")
        }
        #expect(manager.plugin(id: "com.gotoo.symlinkplugin") == nil)
        #expect(!FileManager.default.fileExists(atPath: installedDir.appendingPathComponent("com.gotoo.symlinkplugin").path))
    }

    @Test("SearchService.searchDirectory prevents symlink loops and matches ext filters")
    func searchDirectorySymlinkLoopAndExtFilter() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sub = dir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let file = sub.appendingPathComponent("report.SWIFT")
        try Data("struct A {}".utf8).write(to: file)

        // Create symlink loop: sub/loop -> dir
        let loopLink = sub.appendingPathComponent("loop")
        try FileManager.default.createSymbolicLink(at: loopLink, withDestinationURL: dir)

        let query = SearchQuery(rawQuery: "ext:swift")
        let hits = SearchService.searchDirectory(
            at: dir, query: query, showHidden: false, maxDepth: 8, limit: 100
        ) { false }
        #expect(hits.count == 1)
        #expect(hits.first?.name == "report.SWIFT")
    }

    @Test("FileService.hasTrashItems detects non-empty trash in O(1) while ignoring .DS_Store")
    func hasTrashItemsIgnoresDSStore() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(FileService.hasTrashItems(in: dir) == false)
        try Data([0x00]).write(to: dir.appendingPathComponent(".DS_Store"))
        #expect(FileService.hasTrashItems(in: dir) == false)

        try Data("trash".utf8).write(to: dir.appendingPathComponent("item.txt"))
        #expect(FileService.hasTrashItems(in: dir) == true)
    }

    @MainActor
    @Test("TerminalScreenBuffer ring-buffer scrollback evicts oldest lines while preserving latest")
    func terminalScreenBufferRingBufferScrollback() {
        let buf = TerminalScreenBuffer(cols: 20, rows: 4)
        for lineIdx in 0..<2500 {
            buf.feed("line-\(lineIdx)\r\n")
        }
        #expect(buf.scrollback.count == 2000)
        let oldest = String(buf.rowCells(atCombinedIndex: 0).map(\.character))
            .trimmingCharacters(in: .whitespaces)
        #expect(oldest.hasPrefix("line-"))
        #expect(oldest != "line-0")
    }
    @Test("VectorMath.l2Normalize and decodeFloat32 preserve accuracy with uninitialized buffers")
    func vectorMathAccuracyAndEdgeCases() {
        let raw: [Float] = [3.0, 4.0, 0.0]
        let norm = VectorMath.l2Normalize(raw)
        #expect(abs(norm[0] - 0.6) < 1e-5)
        #expect(abs(norm[1] - 0.8) < 1e-5)
        #expect(abs(norm[2] - 0.0) < 1e-5)

        let encoded = VectorMath.encodeFloat32(norm)
        let decoded = VectorMath.decodeFloat32(encoded)
        #expect(decoded.count == 3)
        #expect(abs(decoded[0] - 0.6) < 1e-5)
        #expect(VectorMath.dotProductNormalized(norm, decoded) > 0.9999)
    }

    @Test("DedupeAnalyzer partial-hash pre-filter separates different-content same-size large files")
    func dedupeAnalyzerPartialHashSeparatesLargeFiles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let size = 32 * 1024
        let dataA = Data(repeating: 0x41, count: size)
        var dataB = Data(repeating: 0x41, count: size)
        dataB[size - 1] = 0x42

        let fileA = dir.appendingPathComponent("a.bin")
        let fileB = dir.appendingPathComponent("b.bin")
        let fileCopy = dir.appendingPathComponent("a-copy.bin")
        try dataA.write(to: fileA)
        try dataB.write(to: fileB)
        try dataA.write(to: fileCopy)
        let groups = DedupeAnalyzer.analyze(directory: dir, recursive: false)
        #expect(groups.count == 1)
        #expect(groups.first?.items.count == 2)
    }

    @MainActor
    @Test("Dynamic ShortcutRegistry bindings propagate to PreviewPanelView, StashShelfView, and BottomAIPanelView")
    func dynamicShortcutTooltipsPropagateToPanels() {
        let state = AppState.shared
        let orig = state.settings.customShortcuts
        defer {
            state.updateSettings { $0.customShortcuts = orig }
        }

        state.setShortcut(KeyBinding(key: "y", modifiers: [.command, .shift]), for: .calcHash)

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 280, height: 500))
        preview.refreshShortcutTooltips()
        func allPillButtons(in root: NSView) -> [GotooPillButton] {
            var out: [GotooPillButton] = []
            if let btn = root as? GotooPillButton { out.append(btn) }
            for sub in root.subviews { out.append(contentsOf: allPillButtons(in: sub)) }
            return out
        }

        let previewBtns = allPillButtons(in: preview)
        #expect(previewBtns.contains { ($0.toolTip ?? "").contains("⇧⌘Y") })
        #expect(!previewBtns.contains { $0.title == "打开" || $0.title == "预览" })
        #expect(!previewBtns.contains { ["arrow.up.forward.square", "eye", "info.circle"].contains($0.symbolName ?? "") })
        #expect(previewBtns.contains { $0.title == GotooL10n.text("inspector.action.hash", defaultValue: "Hash") && $0.symbolName == "number" })
        #expect(
            previewBtns.contains { $0.title == GotooL10n.text("inspector.action.findSimilar", defaultValue: "Find Similar") && $0.symbolName == "sparkles" })

        let bottomAI = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 720, height: BottomAIPanelView.defaultHeight))
        bottomAI.refreshShortcutTooltips()
        #expect(bottomAI.modeSwitcherForTesting.segmentCount == 3)
    }
    @MainActor
    @Test("PaneState.selectedEntries resolves Miller Columns depth > 0 selection and moveToTrash(entries:) deletes target")
    func millerColumnsSelectionAndMoveToTrash() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sub = dir.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let deepFile = sub.appendingPathComponent("deep.txt")
        try Data("deep".utf8).write(to: deepFile)

        let rootEntry = FileService.makeEntry(for: sub)
        let deepEntry = FileService.makeEntry(for: deepFile)

        var pane = PaneState(currentURL: dir, viewMode: .columns)
        pane.entries = [rootEntry]
        pane.selection = [deepFile]
        pane.resolvedSelectedEntries = [deepEntry]
        #expect(pane.selectedEntries.map(\.url) == [deepFile])

        let state = AppState.shared
        let origConfirm = state.settings.confirmDelete
        state.updateSettings { $0.confirmDelete = false }
        defer { state.updateSettings { $0.confirmDelete = origConfirm } }

        let wc = MainWindowController()
        wc.previewPanel.disableLiveQuickLookView = true
        defer {
            wc.terminalPanel.terminateSession()
            wc.window?.orderOut(nil)
        }
        let trashTask = wc.moveToTrash(entries: [deepEntry])
        await trashTask?.value
        #expect(!FileManager.default.fileExists(atPath: deepFile.path))
    }

    @MainActor
    @Test("StatusBarView adapts AI cluster across 580pt/800pt/1000pt and MainWindowController embeds BottomAIPanelView without extra windows")
    func statusBarBreakpointsAndEmbeddedBottomAIPanel() throws {
        let state = AppState.shared
        let origSettings = state.settings
        let origPending = state.cachedPendingInboxCount
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.cachedPendingInboxCount = origPending
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        // 1. StatusBarView keeps 4 core buttons icon-only across 580pt/800pt/1000pt without hidden-files button, places path bar left-aligned, and AI 3 icons right-aligned
        state.setShortcut(KeyBinding(key: "j", modifiers: [.command, .option]), for: .aiAutoInbox)
        state.cachedPendingInboxCount = 3

        let navPane = PaneState(currentURL: URL(fileURLWithPath: "/tmp"), viewMode: .list)
        let bar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 580, height: 26))
        bar.update(pane: navPane, statusText: "", activeTasks: 0, totalTasks: 0, showHidden: false)
        bar.layoutSubtreeIfNeeded()
        let pillBtns = bar.subviews.compactMap { $0 as? GotooPillButton }.filter {
            $0 !== bar.statusActionButtonForTesting && $0 !== bar.searchTriggerButtonForTesting
                && $0 !== bar.freeSpaceButtonForTesting
        }
        #expect(pillBtns.count == 4)
        #expect(bar.searchTriggerButtonForTesting.compactIconOnly == true)
        #expect(bar.searchTriggerButtonForTesting.title.isEmpty)
        #expect(bar.searchTriggerButtonForTesting.isHidden == true)
        #expect(!pillBtns.contains { ($0.toolTip ?? "").contains("隐藏文件") })
        let iconOnlyBtns = pillBtns
        let expectedInboxPending = String(
            format: GotooL10n.text("statusBar.aiInbox.pendingTooltip", defaultValue: "AI Smart Inbox (%d pending)"),
            3
        )
        let inboxBtn = try #require(iconOnlyBtns.first { ($0.toolTip ?? "").contains(expectedInboxPending) })
        #expect((inboxBtn.toolTip ?? "").contains("⌥⌘J"))
        #expect(iconOnlyBtns.allSatisfy { $0.compactIconOnly == true && $0.title.isEmpty })
        #expect(bar.visiblePathBarFrame.width > 0)
        #expect(bar.visiblePathBarFrame.maxX < bar.visibleAIInboxButtonFrame.minX)
        #expect(bar.visibleAITimelineButtonFrame.maxX < bar.visibleTaskButtonFrame.minX)

        for width: CGFloat in [800, 1000, 780] {
            bar.frame = NSRect(x: 0, y: 0, width: width, height: 26)
            bar.layoutSubtreeIfNeeded()
            #expect(iconOnlyBtns.allSatisfy { $0.compactIconOnly == true && $0.title.isEmpty })
            #expect(bar.visiblePathBarFrame.maxX < bar.visibleAIInboxButtonFrame.minX)
            #expect(bar.visibleAITimelineButtonFrame.maxX < bar.visibleTaskButtonFrame.minX)
        }

        let sampleBrief = FolderBrief(
            directoryURL: URL(fileURLWithPath: "/tmp"),
            summaryText: "含 12 个文档 · 近 7 天更新 4 项",
            totalCount: 12,
            recentCount: 4,
            visualDuplicateHintCount: 0,
            topCategories: [("文档", 12)]
        )
        let paneHeader = PaneHeaderBar(frame: NSRect(x: 0, y: 0, width: 580, height: DesignTokens.paneHeaderHeight))
        paneHeader.configure(
            url: URL(fileURLWithPath: "/tmp"),
            canBack: false,
            canForward: false,
            isActive: true,
            isMultiPane: false,
            isMaximized: false,
            syncOn: false,
            hasSelection: false,
            itemSummary: "12 项",
            canShowAIOrganize: true
        )
        paneHeader.updateFolderBrief(sampleBrief)
        paneHeader.layoutSubtreeIfNeeded()
        #expect(
            paneHeader.visibleStatsTextForTesting
                == String(
                    format: GotooL10n.text("statusBar.brief.recent7Days", defaultValue: "%d items · %d in last 7 days"),
                    12,
                    4
                )
        )
        #expect(paneHeader.visibleAIOrganizeButtonFrame.width >= 60)
        #expect(paneHeader.visibleStatsLabelFrame.maxX < paneHeader.visibleAIOrganizeButtonFrame.minX)

        // 2. MainWindowController embeds all 3 AI tools in bottomAIPanel without spawning extra windows
        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        #expect(controller.bottomAIPanelVisible == false)
        #expect(controller.bottomAIPanel.isHidden == true)
        let baseBodyH = controller.contentSplitView.frame.height

        controller.toggleBottomAIPanel(.inbox)
        #expect(controller.bottomAIPanelVisible == true)
        #expect(controller.bottomAIPanel.isHidden == false)
        #expect(controller.bottomAIPanel.mode == .inbox)
        #expect(controller.currentAutoInboxWindow?.window == nil)
        #expect(controller.contentSplitView.frame.height < baseBodyH)

        controller.toggleBottomAIPanel(.timeline)
        #expect(controller.bottomAIPanelVisible == true)
        #expect(controller.bottomAIPanel.mode == .timeline)
        #expect(controller.currentTimelineWindow?.window == nil)

        // Toggling the already-active mode collapses the bottom drawer cleanly
        controller.toggleBottomAIPanel(.timeline)
        #expect(controller.bottomAIPanelVisible == false)
        #expect(controller.bottomAIPanel.isHidden == true)
        #expect(abs(controller.contentSplitView.frame.height - baseBodyH) < 0.5)
    }

    @MainActor
    @Test("BottomAIPanelView uses slim 236pt default, separates resizeBar/headerBar, adapts to narrow widths, and defers persistence until drag end")
    func bottomAIPanelGeometryDragAndResponsiveLayout() throws {
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        // 1. Slim 236pt default height, invisible macOS resize strip without grabber pill, compact header mode switcher + context + badge
        #expect(BottomAIPanelView.defaultHeight == 236)
        #expect(BottomAIPanelView.minHeight == 172)

        let panel = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 720, height: BottomAIPanelView.defaultHeight))
        panel.layoutSubtreeIfNeeded()
        #expect(panel.hasVisibleResizeGrabber == false)
        #expect(panel.hasModeSwitcherInHeader == true)
        #expect(panel.resizeBarFrame.height <= 4)
        #expect(panel.headerBarFrame.height == 34)
        #expect(panel.bodyContainerFrame.height >= 200)
        #expect(panel.isCompactHeaderMode == false)
        #expect(panel.headerBarViewForTesting.subviews.contains(where: { $0 is GotooSegmentedPill }) == true)
        #expect(panel.modeSwitcherForTesting.segmentCount == 3)

        let heightBtn = panel.heightMenuButtonForTesting
        let expandBtn = panel.expandToggleButtonForTesting
        let collapseBtn = panel.collapseButtonForTesting
        for btn in [heightBtn, expandBtn, collapseBtn] {
            #expect(btn.acceptsKeyboardFocus == true)
            #expect(btn.frame.width >= DesignTokens.minPointerTargetSize)
            #expect(btn.frame.height >= DesignTokens.minPointerTargetSize)
        }
        #expect(expandBtn.frame.minX - heightBtn.frame.maxX >= DesignTokens.compactControlGap)
        #expect(collapseBtn.frame.minX - expandBtn.frame.maxX >= DesignTokens.compactControlGap)

        let resizeRectInPanel = panel.resizeBarForTesting.convert(panel.resizeBarForTesting.bounds, to: panel)
        for btn in [heightBtn, expandBtn, collapseBtn] {
            let btnRectInPanel = btn.convert(btn.bounds, to: panel)
            #expect(resizeRectInPanel.intersects(btnRectInPanel) == false)
        }

        var menuHeights: [(CGFloat, Bool)] = []
        var menuResetCount = 0
        panel.onHeightChanged = { h, ended in menuHeights.append((h, ended)) }
        panel.onResetHeightRequested = { menuResetCount += 1 }
        let heightMenu = panel.heightActionMenu()
        #expect(heightMenu.autoenablesItems == false)
        let actionItems = heightMenu.items.filter { !$0.isSeparatorItem }
        #expect(actionItems.count == 5)
        for item in actionItems {
            if let action = item.action, let target = item.target as? NSObject {
                _ = target.perform(action, with: item)
            }
        }
        #expect(menuHeights.count == 4)
        #expect(menuHeights[0].0 == BottomAIPanelView.defaultHeight + 24 && menuHeights[0].1 == true)
        #expect(menuHeights[1].0 == BottomAIPanelView.defaultHeight - 24 && menuHeights[1].1 == true)
        #expect(menuHeights[2].0 == BottomAIPanelView.minHeight && menuHeights[2].1 == true)
        #expect(menuHeights[3].0 == 360 && menuHeights[3].1 == true)
        #expect(menuResetCount == 1)

        panel.setContextText("Downloads")
        panel.updatePendingInboxCount(3)
        panel.layoutSubtreeIfNeeded()
        #expect(panel.contextTextForTesting == "Downloads")
        #expect(panel.isContextTextVisibleForTesting == true)
        #expect(panel.pendingInboxCountForTesting == 3)
        #expect(panel.pendingBadgeTextForTesting == "3")
        #expect(panel.isPendingBadgeVisibleForTesting == true)

        panel.frame = NSRect(x: 0, y: 0, width: 480, height: BottomAIPanelView.defaultHeight)
        panel.layoutSubtreeIfNeeded()
        #expect(panel.isCompactHeaderMode == true)
        #expect(panel.headerBarFrame.height == 34)
        #expect(panel.isContextTextVisibleForTesting == false)
        #expect(panel.isPendingBadgeVisibleForTesting == true)

        panel.updatePendingInboxCount(0)
        panel.layoutSubtreeIfNeeded()
        #expect(panel.isPendingBadgeVisibleForTesting == false)

        panel.setCollapsePreviewActive(true)
        #expect(panel.isCollapsePreviewVisible == true)
        panel.setCollapsePreviewActive(false)
        #expect(panel.isCollapsePreviewVisible == false)

        // 2. MainWindowController: mid-drag does not write settings; collapse preview & expand/restore & mode persistence
        state.updateSettings {
            $0.bottomAIPanelHeight = Double(BottomAIPanelView.defaultHeight)
            $0.bottomAIPanelMode = .inbox
        }
        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        controller.window?.setContentSize(DesignTokens.defaultWindowSize)
        controller.window?.contentView?.layoutSubtreeIfNeeded()

        let initialSettingH = state.settings.bottomAIPanelHeight

        // When AI bottom panel is collapsed, StatusBarView controls are centered between window bottom (0) and PaneView card bottom, and share midY with SidebarView footer
        if let activePV = controller.workspaceGrid.activePaneView(for: state.activeTab) {
            let paneCardInWin = activePV.convert(activePV.bounds, to: nil)
            let sidebarTrig = controller.sidebarView.subviews.compactMap { $0 as? GotooPillButton }.first
            let sidebarTrigInWin = sidebarTrig.map { controller.sidebarView.convert($0.frame, to: nil) }
            for btnFrame in [
                controller.statusBar.visiblePathBarFrame,
                controller.statusBar.visibleAIInboxButtonFrame,
                controller.statusBar.visibleTaskButtonFrame,
            ] {
                let btnInWin = controller.statusBar.convert(btnFrame, to: nil)
                let gapBelow = btnInWin.minY
                let gapAbove = paneCardInWin.minY - btnInWin.maxY
                #expect(abs(gapBelow - gapAbove) <= 1.0)
                if let sidebarTrigInWin {
                    #expect(abs(btnInWin.midY - sidebarTrigInWin.midY) <= 0.5)
                }
            }
        }

        controller.toggleBottomAIPanel(.timeline)
        #expect(controller.bottomAIPanelVisible == true)
        #expect(state.settings.bottomAIPanelMode == .timeline)

        // When AI bottom panel is expanded, StatusBarView remains centered beneath BottomAIPanelView card and paneGutter separates pane card from AI card
        let aiCardInWin = controller.bottomAIPanel.convert(controller.bottomAIPanel.cardContainerFrameInPanel, to: nil)
        for btnFrame in [
            controller.statusBar.visiblePathBarFrame,
            controller.statusBar.visibleAIInboxButtonFrame,
            controller.statusBar.visibleTaskButtonFrame,
        ] {
            let btnInWin = controller.statusBar.convert(btnFrame, to: nil)
            let gapBelow = btnInWin.minY
            let gapAbove = aiCardInWin.minY - btnInWin.maxY
            #expect(abs(gapBelow - gapAbove) <= 1.0)
        }
        if let activePV = controller.workspaceGrid.activePaneView(for: state.activeTab) {
            let paneCardInWin = activePV.convert(activePV.bounds, to: nil)
            #expect(abs((paneCardInWin.minY - aiCardInWin.maxY) - DesignTokens.paneGutter) <= 1.0)
        }

        // Mid-drag height change updates live height without mutating UserSettings
        controller.simulateBottomAIPanelResizeForTesting(proposedHeight: 340, ended: false)
        #expect(abs(controller.bottomAIPanel.frame.height - 340) < 1.0)
        #expect(abs(state.settings.bottomAIPanelHeight - initialSettingH) < 0.5)

        // Dragging below threshold shows collapse preview without hiding yet
        controller.simulateBottomAIPanelResizeForTesting(proposedHeight: 90, ended: false)
        #expect(controller.bottomAIPanelVisible == true)
        #expect(controller.bottomAIPanel.isCollapsePreviewVisible == true)

        // Dragging back above threshold and releasing commits a single settings write
        controller.simulateBottomAIPanelResizeForTesting(proposedHeight: 332, ended: false)
        #expect(controller.bottomAIPanel.isCollapsePreviewVisible == false)
        controller.simulateBottomAIPanelResizeForTesting(proposedHeight: 332, ended: true)
        #expect(abs(state.settings.bottomAIPanelHeight - 332) < 1.0)

        // Expand / restore height toggle
        controller.toggleBottomAIPanelExpanded()
        let expandedH = controller.bottomAIPanel.frame.height
        #expect(expandedH > 332)
        controller.toggleBottomAIPanelExpanded()
        #expect(abs(controller.bottomAIPanel.frame.height - 332) < 1.5)

        // Releasing below threshold hides the drawer cleanly
        controller.simulateBottomAIPanelResizeForTesting(proposedHeight: 80, ended: true)
        #expect(controller.bottomAIPanelVisible == false)

        // 3. Navigating to a new directory while Dedupe is open updates directory pill hint
        let dirA = try makeTempDir()
        let dirB = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }
        controller.navigate(to: dirA)
        controller.showDedupeStudio(directory: dirA, precomputedGroups: [])
        #expect(controller.currentDedupeWindow?.hasPendingDirectoryHint == false)
        controller.navigate(to: dirB)
        #expect(controller.currentDedupeWindow?.hasPendingDirectoryHint == true)
    }

    @MainActor
    @Test("Embedded AI subpanels mount unified header accessories and run edge-to-edge on narrow bounds")
    func embeddedAISubpanelsConsolidatedEdgeToEdgeAndNarrowLayout() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("test.sqlite")
        let db = try SQLiteDatabase(url: dbURL)
        let engine = AutoInboxEngine(database: db)
        let journal = TransactionJournal(database: db)

        let panel = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 520, height: BottomAIPanelView.defaultHeight))

        let inboxCtrl = AutoInboxRulesWindowController(engine: engine, embedded: true)
        panel.mountContentView(inboxCtrl.rootView, for: .inbox)
        panel.mountHeaderAccessory(inboxCtrl.embeddedHeaderAccessoryView, for: .inbox)
        inboxCtrl.rootView.frame = NSRect(x: 0, y: 0, width: 440, height: 198)
        inboxCtrl.embeddedHeaderAccessoryView.frame = NSRect(x: 0, y: 0, width: 360, height: 26)
        inboxCtrl.rootView.layoutSubtreeIfNeeded()
        inboxCtrl.embeddedHeaderAccessoryView.layoutSubtreeIfNeeded()
        #expect(inboxCtrl.isEdgeToEdgeEmbedded == true)
        #expect(inboxCtrl.embeddedHeaderAccessoryView.subviews.allSatisfy { $0.frame.width >= 0 && $0.frame.height >= 0 })

        let dedupeCtrl = DedupeStudioWindowController(directory: dir, precomputedGroups: [], embedded: true)
        panel.mountContentView(dedupeCtrl.rootView, for: .dedupe)
        panel.mountHeaderAccessory(dedupeCtrl.embeddedHeaderAccessoryView, for: .dedupe)
        dedupeCtrl.rootView.frame = NSRect(x: 0, y: 0, width: 440, height: 198)
        dedupeCtrl.embeddedHeaderAccessoryView.frame = NSRect(x: 0, y: 0, width: 360, height: 26)
        dedupeCtrl.rootView.layoutSubtreeIfNeeded()
        dedupeCtrl.embeddedHeaderAccessoryView.layoutSubtreeIfNeeded()
        #expect(dedupeCtrl.isEdgeToEdgeEmbedded == true)
        #expect(dedupeCtrl.embeddedHeaderAccessoryView.subviews.allSatisfy { $0.frame.width >= 0 && $0.frame.height >= 0 })

        let timelineCtrl = TransactionTimelineWindowController(journal: journal, embedded: true)
        panel.mountContentView(timelineCtrl.rootView, for: .timeline)
        panel.mountHeaderAccessory(timelineCtrl.embeddedHeaderAccessoryView, for: .timeline)
        timelineCtrl.rootView.frame = NSRect(x: 0, y: 0, width: 440, height: 198)
        timelineCtrl.embeddedHeaderAccessoryView.frame = NSRect(x: 0, y: 0, width: 360, height: 26)
        timelineCtrl.rootView.layoutSubtreeIfNeeded()
        timelineCtrl.embeddedHeaderAccessoryView.layoutSubtreeIfNeeded()
        #expect(timelineCtrl.isEdgeToEdgeEmbedded == true)
        #expect(timelineCtrl.embeddedHeaderAccessoryView.subviews.allSatisfy { $0.frame.width >= 0 && $0.frame.height >= 0 })
    }

    @MainActor
    @Test("FileEntry.listContentEquals detects metadata updates and FileColumnsView auto-watches & reloads subcolumns")
    func metadataDiffRefreshAndMillerSubcolumnWatcher() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)

        let doc = downloads.appendingPathComponent("report.bin")
        try Data(repeating: 0x11, count: 4).write(to: doc)

        // 1. Same path (id) with updated fileSize must NOT be skipped by FileListView
        let initialList = FileService.loadEntries(at: downloads)
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 520, height: 240))
        listView.setEntries(initialList, sortKey: .name, ascending: true)
        listView.selectURLs([doc])
        #expect(listView.selectedEntries.first?.fileSize == 4)

        try Data(repeating: 0x22, count: 2048).write(to: doc)
        let updatedList = FileService.loadEntries(at: downloads)
        #expect(FileEntry.listContentEquals(initialList, updatedList) == false)
        listView.setEntries(updatedList, sortKey: .name, ascending: true)
        #expect(listView.selectedEntries.first?.fileSize == 2048)

        // 2. FileColumnsView auto-watches sub-columns (depth >= 1) and reloadSubcolumns() preserves depth 0 selection
        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 680, height: 320))
        colView.currentDirectory = root
        let rootEntries = FileService.loadEntries(at: root)
        colView.setEntries(rootEntries, sortKey: .name, ascending: true)
        colView.selectURLs([downloads])
        await colView.waitForPendingColumnLoads()
        #expect(colView.columnEntryNames.count == 2)
        #expect(colView.columnEntryNames[1] == ["report.bin"])

        let externalDownload = downloads.appendingPathComponent("new_download.pdf")
        try Data("pdf".utf8).write(to: externalDownload)

        var sawExternalAuto = false
        for _ in 0..<40 {
            if colView.columnEntryNames[safe: 1]?.contains("new_download.pdf") == true {
                sawExternalAuto = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(sawExternalAuto == true)
        #expect(colView.columnSelectionCounts.first == 1)

        // 3. Explicit reloadSubcolumns() immediately picks up another file without collapsing sub-columns
        let secondDownload = downloads.appendingPathComponent("second_download.zip")
        try Data("zip".utf8).write(to: secondDownload)
        colView.reloadSubcolumns()
        await colView.waitForPendingColumnLoads()
        #expect(colView.columnEntryNames[safe: 1]?.contains("second_download.zip") == true)
        #expect(colView.columnSelectionCounts.first == 1)

        // 4. Updating root column (depth 0) preserves expanded sub-columns for same root directory
        let siblingFolder = root.appendingPathComponent("Desktop", isDirectory: true)
        try FileManager.default.createDirectory(at: siblingFolder, withIntermediateDirectories: true)
        let updatedRootEntries = FileService.loadEntries(at: root)
        colView.setEntries(updatedRootEntries, sortKey: .name, ascending: true)
        #expect(colView.columnEntryNames[0].contains("Desktop"))
        #expect(colView.columnEntryNames.count == 2)
        #expect(colView.columnSelectionCounts.first == 1)
    }

    @MainActor
    @Test("AI bottom bar segmented pills, status bar composite row, and legacy controls align icon+text optically")
    func aiBottomBarIconTextOpticalAlignment() throws {
        func renderComposite2x(_ root: NSView) throws -> NSBitmapImageRep {
            let size = root.bounds.size
            let pw = max(2, Int(ceil(size.width * 2)))
            let ph = max(2, Int(ceil(size.height * 2)))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = size

            func drawNode(_ view: NSView, in cg: CGContext, parentFlipped: Bool, parentH: CGFloat) {
                guard !view.isHidden, view.bounds.width > 0, view.bounds.height > 0 else { return }
                cg.saveGState()
                let f = view.frame
                let topY = parentFlipped ? f.origin.y : (parentH - f.maxY)
                cg.translateBy(x: f.origin.x, y: topY)

                cg.saveGState()
                if !view.isFlipped {
                    cg.translateBy(x: 0, y: f.height)
                    cg.scaleBy(x: 1, y: -1)
                }
                let prevCtx = NSGraphicsContext.current
                NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: view.isFlipped)
                view.draw(view.bounds)
                NSGraphicsContext.current = prevCtx
                cg.restoreGState()

                for sub in view.subviews {
                    drawNode(sub, in: cg, parentFlipped: view.isFlipped, parentH: view.bounds.height)
                }
                cg.restoreGState()
            }

            NSGraphicsContext.saveGraphicsState()
            let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
            let cg = ctx.cgContext
            // Start in top-down (flipped) root canvas space matching bitmap row 0 = top
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            AppState.shared.resolvedTheme.canvasBackground.setFill()
            root.bounds.fill()

            cg.saveGState()
            if !root.isFlipped {
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: 1, y: -1)
            }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: root.isFlipped)
            root.draw(root.bounds)
            cg.restoreGState()

            for sub in root.subviews {
                drawNode(sub, in: cg, parentFlipped: root.isFlipped, parentH: root.bounds.height)
            }
            NSGraphicsContext.restoreGraphicsState()
            return rep
        }

        func analyzeRegion(
            in rep: NSBitmapImageRep,
            minX: Int,
            maxX: Int,
            xInset: Int = 10,
            yPad: Int? = nil,
            bgSamplePoint: (Int, Int)? = nil
        ) throws -> (clusters: [(minX: Int, maxX: Int, minY: Int, maxY: Int)], midTargetY: Double) {
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let ph = rep.pixelsHigh
            let bgX = bgSamplePoint?.0 ?? min(rep.pixelsWide - 1, minX + xInset)
            let bgY = bgSamplePoint?.1 ?? (ph / 2)
            let bgOff = bgY * bpr + bgX * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xStart = max(0, minX + xInset)
            let xEnd = min(rep.pixelsWide - 1, maxX - xInset)
            let resolvedYPad = yPad ?? (ph >= 44 ? 10 : 8)
            let yStart = resolvedYPad
            let yEnd = max(yStart, ph - 1 - resolvedYPad)

            var colYs: [[Int]] = Array(repeating: [], count: max(0, xEnd - xStart + 1))
            for x in xStart...xEnd {
                var ys: [Int] = []
                for y in yStart...yEnd {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 90 && data[off + 3] > 60 {
                        ys.append(y)
                    }
                }
                colYs[x - xStart] = ys
            }

            var clusters: [(minX: Int, maxX: Int, minY: Int, maxY: Int)] = []
            var inCluster = false
            var startIdx = 0
            var gap = 0
            for (idx, ys) in colYs.enumerated() {
                if !ys.isEmpty {
                    if !inCluster {
                        startIdx = idx
                        inCluster = true
                    }
                    gap = 0
                } else if inCluster {
                    gap += 1
                    if gap >= 4 {
                        let endIdx = idx - gap
                        let allY = colYs[startIdx...endIdx].flatMap { $0 }
                        if let loY = allY.min(), let hiY = allY.max() {
                            clusters.append((xStart + startIdx, xStart + endIdx, loY, hiY))
                        }
                        inCluster = false
                    }
                }
            }
            if inCluster {
                let endIdx = colYs.count - 1
                let allY = colYs[startIdx...endIdx].flatMap { $0 }
                if let loY = allY.min(), let hiY = allY.max() {
                    clusters.append((xStart + startIdx, xStart + endIdx, loY, hiY))
                }
            }
            return (clusters, Double(ph - 1) / 2.0)
        }

        func mergeTextClusters(_ clusters: [(minX: Int, maxX: Int, minY: Int, maxY: Int)]) -> (minX: Int, maxX: Int, minY: Int, maxY: Int)? {
            guard let first = clusters.first else { return nil }
            return clusters.dropFirst().reduce(first) { acc, cur in
                (min(acc.minX, cur.minX), max(acc.maxX, cur.maxX), min(acc.minY, cur.minY), max(acc.maxY, cur.maxY))
            }
        }

        func assertPillButtonAligned(_ btn: GotooPillButton) throws {
            let rep = try renderComposite2x(btn)
            let analysis = try analyzeRegion(in: rep, minX: 0, maxX: rep.pixelsWide - 1)
            #expect(analysis.clusters.count >= 2)
            if let icon = analysis.clusters.first,
                let text = mergeTextClusters(Array(analysis.clusters.dropFirst()))
            {
                let leftMargin = icon.minX
                let rightMargin = (rep.pixelsWide - 1) - text.maxX
                #expect(abs(leftMargin - rightMargin) <= 2)
                let iconMidY = Double(icon.minY + icon.maxY) / 2.0
                let textMidY = Double(text.minY + text.maxY) / 2.0
                #expect(abs(iconMidY - textMidY) <= 0.5)
                #expect(abs(textMidY - analysis.midTargetY) <= 1.0)
            }
        }

        // 1. BottomAIPanelView modeSegmented (22pt tall, icon + title)
        let modeSeg = GotooSegmentedPill(frame: .zero)
        modeSeg.configure(
            items: BottomAIPanelMode.allCases.map {
                GotooSegmentedPill.Item(title: $0.shortTitle, symbol: $0.symbolName, tooltip: $0.title)
            })
        let segSize = modeSeg.intrinsicContentSize
        modeSeg.frame = NSRect(x: 0, y: 0, width: segSize.width, height: 22)
        modeSeg.layoutSubtreeIfNeeded()

        for selected in 0..<BottomAIPanelMode.allCases.count {
            modeSeg.selectedIndex = selected
            let rep = try renderComposite2x(modeSeg)
            let segW = (modeSeg.bounds.width - 4) / CGFloat(BottomAIPanelMode.allCases.count)
            for idx in 0..<BottomAIPanelMode.allCases.count {
                let sMinX = Int(round((2 + CGFloat(idx) * segW) * 2))
                let sMaxX = Int(round((2 + CGFloat(idx + 1) * segW) * 2)) - 1
                let analysis = try analyzeRegion(in: rep, minX: sMinX, maxX: sMaxX)
                #expect(analysis.clusters.count == 2)
                if let icon = analysis.clusters.first, let text = analysis.clusters.last {
                    let leftMargin = icon.minX - sMinX
                    let rightMargin = sMaxX - text.maxX
                    #expect(abs(leftMargin - rightMargin) <= 2)
                    let iconMidY = Double(icon.minY + icon.maxY) / 2.0
                    let textMidY = Double(text.minY + text.maxY) / 2.0
                    #expect(abs(iconMidY - textMidY) <= 0.5)
                    #expect(abs(textMidY - analysis.midTargetY) <= 1.0)
                }
            }
        }

        // 2. AutoInboxRulesWindow tabSeg (22pt tall, text-only segments)
        let tabSeg = GotooSegmentedPill(titles: ["待审", "规则"])
        tabSeg.frame = NSRect(x: 0, y: 0, width: tabSeg.intrinsicContentSize.width, height: 22)
        tabSeg.layoutSubtreeIfNeeded()
        let tabRep = try renderComposite2x(tabSeg)
        let tabSegW = (tabSeg.bounds.width - 4) / 2
        for idx in 0..<2 {
            let sMinX = Int(round((2 + CGFloat(idx) * tabSegW) * 2))
            let sMaxX = Int(round((2 + CGFloat(idx + 1) * tabSegW) * 2)) - 1
            let analysis = try analyzeRegion(in: tabRep, minX: sMinX, maxX: sMaxX)
            #expect(analysis.clusters.count == 1)
            if let text = analysis.clusters.first {
                let leftMargin = text.minX - sMinX
                let rightMargin = sMaxX - text.maxX
                #expect(abs(leftMargin - rightMargin) <= 2)
                let textMidY = Double(text.minY + text.maxY) / 2.0
                #expect(abs(textMidY - analysis.midTargetY) <= 1.0)
            }
        }

        // 3. Standalone StatusBarView & SidebarView pill buttons (20pt tall, icon + title, <= 0.5px tolerance)
        for (title, sym) in [
            ("收件箱", "tray.2.fill"),
            ("去重", "square.on.square.dashed"),
            ("时间轴", "clock.arrow.2.circlepath"),
            ("隐藏: 关", "eye.slash"),
            ("任务: 0", "checklist"),
            ("筛选侧栏", "line.3.horizontal.decrease"),
        ] {
            let btn = GotooPillButton(title: title, symbol: sym, style: .neutral)
            btn.font = DesignTokens.fontMicro(10.5)
            btn.cornerRadius = 5
            btn.horizontalPadding = 6
            btn.verticalPadding = 2
            btn.symbolPointSize = 10
            btn.isToggledOn = true
            let w = max(64, ceil(btn.intrinsicContentSize.width))
            btn.frame = NSRect(x: 0, y: 0, width: w, height: 20)
            btn.layoutSubtreeIfNeeded()
            try assertPillButtonAligned(btn)
        }

        // 4. Composite StatusBarView full-row alignment (1040×26, 2-col & 3-col): pathBarView + messageLabel + 4 icon buttons + freeSpaceLabel share optical midline <= 1.0px
        let bar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 1040, height: 26))
        let statusPane = PaneState(currentURL: URL(fileURLWithPath: "/tmp"), viewMode: .list)
        bar.setFreeSpaceTextForTesting("可用 245.6 GB")
        bar.update(pane: statusPane, statusText: "已切换到工作区「1/4」", activeTasks: 0, totalTasks: 0, showHidden: false)
        bar.layoutSubtreeIfNeeded()
        let barButtons = bar.subviews.compactMap { $0 as? GotooPillButton }.filter {
            $0 !== bar.statusActionButtonForTesting && $0 !== bar.searchTriggerButtonForTesting
                && $0 !== bar.freeSpaceButtonForTesting
        }
        #expect(barButtons.count == 4)
        #expect(bar.searchTriggerButtonForTesting.isHidden == true)
        #expect(bar.searchTriggerButtonForTesting.compactIconOnly == true)
        #expect(barButtons.allSatisfy { $0.compactIconOnly == true && $0.title.isEmpty })
        #expect(bar.freeSpaceButtonForTesting.isHidden == false)
        try assertPillButtonAligned(bar.freeSpaceButtonForTesting)

        let smartCleanCtrl = SmartCleanWindowController(undoService: nil, autoScan: false)
        smartCleanCtrl.window?.layoutIfNeeded()
        for btn in [
            smartCleanCtrl.rescanButtonForTesting,
            smartCleanCtrl.emptyTrashButtonForTesting,
            smartCleanCtrl.cleanButtonForTesting,
        ] {
            let w = max(72, ceil(btn.intrinsicContentSize.width))
            btn.frame = NSRect(x: 0, y: 0, width: w, height: 28)
            btn.layoutSubtreeIfNeeded()
            try assertPillButtonAligned(btn)
        }

        func assertStatusBarRowAligned(_ statusBar: StatusBarView, label: String) throws {
            let rep = try renderComposite2x(statusBar)
            var rowCenterYs: [Double] = []
            for frame in [
                statusBar.visibleAIInboxButtonFrame,
                statusBar.visibleAIDedupeButtonFrame,
                statusBar.visibleAITimelineButtonFrame,
                statusBar.visibleTaskButtonFrame,
            ] {
                let minX = Int(round(frame.minX * 2))
                let maxX = Int(round(frame.maxX * 2)) - 1
                let analysis = try analyzeRegion(
                    in: rep,
                    minX: minX,
                    maxX: maxX,
                    xInset: 6,
                    yPad: 10,
                    bgSamplePoint: (minX + 4, rep.pixelsHigh / 2)
                )
                #expect(analysis.clusters.count == 1)
                if let icon = analysis.clusters.first {
                    let leftMargin = icon.minX - minX
                    let rightMargin = maxX - icon.maxX
                    #expect(abs(leftMargin - rightMargin) <= 2)
                    rowCenterYs.append(Double(icon.minY + icon.maxY) / 2.0)
                }
            }
            for textFrame in [
                statusBar.visiblePathBarFrame,
                statusBar.visibleMessageFrame,
                statusBar.visibleFreeSpaceFrame,
            ] {
                #expect(textFrame.width > 0)
                let minX = Int(round(textFrame.minX * 2))
                let maxX = Int(round(textFrame.maxX * 2)) - 1
                let tAnalysis = try analyzeRegion(
                    in: rep,
                    minX: minX,
                    maxX: maxX,
                    xInset: 4,
                    yPad: 10,
                    bgSamplePoint: (minX + 2, rep.pixelsHigh / 2)
                )
                if let box = mergeTextClusters(tAnalysis.clusters) {
                    rowCenterYs.append(Double(box.minY + box.maxY) / 2.0)
                } else {
                    Issue.record("Expected ink clusters in StatusBarView element (\(label))")
                }
            }
            if let loMid = rowCenterYs.min(), let hiMid = rowCenterYs.max() {
                #expect((hiMid - loMid) <= 1.0)
            }
        }

        try assertStatusBarRowAligned(bar, label: "2-col")

        // 4b. Composite StatusBarView 3-column split & live 28pt bottom-strip alignment
        bar.setColumnSplitMetrics(ColumnBarSplitMetrics(centerMinX: 4, centerMaxX: 720, rightMinX: 724, rightMaxX: 1030))
        bar.layoutSubtreeIfNeeded()
        try assertStatusBarRowAligned(bar, label: "3-col")

        bar.frame = NSRect(x: 0, y: 0, width: 1040, height: DesignTokens.statusBarHeight + 2)
        bar.layoutSubtreeIfNeeded()
        try assertStatusBarRowAligned(bar, label: "28pt-live")

        // 4c. SidebarView footer searchTriggerBtn shares 28pt optical midline with StatusBarView
        let sidebarForFooter = SidebarView(frame: NSRect(x: 0, y: 0, width: 224, height: 260))
        sidebarForFooter.layoutSubtreeIfNeeded()
        if let footerTrigger = sidebarForFooter.subviews.compactMap({ $0 as? GotooPillButton }).first {
            let trigFrame = footerTrigger.frame
            let trigOriginInRep = NSRect(x: 0, y: 0, width: sidebarForFooter.bounds.width, height: DesignTokens.statusBarHeight + 2)
            let footerContainer = NSView(frame: trigOriginInRep)
            let trigCopy = GotooPillButton(
                title: "",
                symbol: footerTrigger.symbolName,
                style: .ghost,
                compactIconOnly: true
            )
            trigCopy.font = footerTrigger.font
            trigCopy.cornerRadius = footerTrigger.cornerRadius
            trigCopy.horizontalPadding = footerTrigger.horizontalPadding
            trigCopy.verticalPadding = footerTrigger.verticalPadding
            trigCopy.symbolPointSize = footerTrigger.symbolPointSize
            trigCopy.frame = trigFrame
            footerContainer.addSubview(trigCopy)
            let sbRep = try renderComposite2x(footerContainer)
            let sMinX = Int(round(trigFrame.minX * 2))
            let sMaxX = Int(round(trigFrame.maxX * 2)) - 1
            let sbAnalysis = try analyzeRegion(
                in: sbRep,
                minX: sMinX,
                maxX: sMaxX,
                xInset: 6,
                yPad: 10,
                bgSamplePoint: (sMinX + 4, sbRep.pixelsHigh / 2)
            )
            #expect(sbAnalysis.clusters.count == 1)
            if let icon = sbAnalysis.clusters.first {
                let leftMargin = icon.minX - sMinX
                let rightMargin = sMaxX - icon.maxX
                #expect(abs(leftMargin - rightMargin) <= 2)
                let iconMidY = Double(icon.minY + icon.maxY) / 2.0
                #expect(abs(iconMidY - sbAnalysis.midTargetY) <= 1.0)
            }
        } else {
            Issue.record("Expected searchTriggerBtn in SidebarView")
        }

        // 4d. BottomAIPanelView composite header bar alignment across .inbox / .dedupe / .timeline & collapse preview
        let aiDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: aiDir) }
        let aiDB = try SQLiteDatabase(url: aiDir.appendingPathComponent("ai_align.sqlite"))
        let aiEngine = AutoInboxEngine(database: aiDB)
        let aiJournal = TransactionJournal(database: aiDB)

        let aiPanel = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 920, height: BottomAIPanelView.defaultHeight))
        let inboxCtrl = AutoInboxRulesWindowController(engine: aiEngine, embedded: true)
        let dedupeCtrl = DedupeStudioWindowController(directory: aiDir, precomputedGroups: [], embedded: true)
        let timelineCtrl = TransactionTimelineWindowController(journal: aiJournal, embedded: true)

        aiPanel.mountContentView(inboxCtrl.rootView, for: .inbox)
        aiPanel.mountHeaderAccessory(inboxCtrl.embeddedHeaderAccessoryView, for: .inbox)
        aiPanel.mountContentView(dedupeCtrl.rootView, for: .dedupe)
        aiPanel.mountHeaderAccessory(dedupeCtrl.embeddedHeaderAccessoryView, for: .dedupe)
        aiPanel.mountContentView(timelineCtrl.rootView, for: .timeline)
        aiPanel.mountHeaderAccessory(timelineCtrl.embeddedHeaderAccessoryView, for: .timeline)

        func collectOpticalMidY(in headerView: NSView, targetViews: [NSView]) throws -> [Double] {
            let rep = try renderComposite2x(headerView)
            var mids: [Double] = []
            for v in targetViews where !v.isHidden && v.bounds.width > 0 && v.bounds.height > 0 {
                let frameInHeader = headerView.convert(v.bounds, from: v)
                let minX = Int(round(frameInHeader.minX * 2))
                let maxX = Int(round(frameInHeader.maxX * 2)) - 1
                guard maxX - minX > 8 else { continue }
                if let seg = v as? GotooSegmentedPill, seg.segmentCount > 0 {
                    let count = seg.segmentCount
                    let segW = (frameInHeader.width - 4) / CGFloat(count)
                    for idx in 0..<count {
                        let sMinX = Int(round((frameInHeader.minX + 2 + CGFloat(idx) * segW) * 2))
                        let sMaxX = Int(round((frameInHeader.minX + 2 + CGFloat(idx + 1) * segW) * 2)) - 1
                        let analysis = try analyzeRegion(
                            in: rep,
                            minX: sMinX,
                            maxX: sMaxX,
                            xInset: 4,
                            yPad: 14,
                            bgSamplePoint: (sMinX + 4, rep.pixelsHigh / 2)
                        )
                        if let merged = mergeTextClusters(analysis.clusters) {
                            mids.append(Double(merged.minY + merged.maxY) / 2.0)
                        }
                    }
                    continue
                }
                let bgSample: (Int, Int)
                if let pill = v as? GotooPillButton, pill.style != .ghost {
                    bgSample = (minX + 6, 14)
                } else {
                    bgSample = (4, 6)
                }
                let analysis = try analyzeRegion(
                    in: rep,
                    minX: minX,
                    maxX: maxX,
                    xInset: 2,
                    yPad: 12,
                    bgSamplePoint: bgSample
                )
                if let merged = mergeTextClusters(analysis.clusters) {
                    mids.append(Double(merged.minY + merged.maxY) / 2.0)
                }
            }
            return mids
        }

        let headerView = aiPanel.headerBarViewForTesting
        for mode in BottomAIPanelMode.allCases {
            aiPanel.setMode(mode, notify: false)
            aiPanel.layoutSubtreeIfNeeded()

            var controls: [NSView] = []
            controls.append(
                contentsOf: headerView.subviews.filter {
                    $0 is GotooCenteredSymbolView || $0 is GotooSegmentedPill || $0 is IconToolButton
                })
            if let acc =
                (mode == .inbox
                ? inboxCtrl.embeddedHeaderAccessoryView : (mode == .dedupe ? dedupeCtrl.embeddedHeaderAccessoryView : timelineCtrl.embeddedHeaderAccessoryView))
                as NSView?
            {
                func gatherLeafControls(_ root: NSView) {
                    for sub in root.subviews where !sub.isHidden {
                        if sub is GotooSegmentedPill || sub is GotooPillButton || sub is IconToolButton
                            || sub is GotooCenteredLabel || (sub as? NSTextField)?.cell is OpticallyCenteredTextFieldCell
                        {
                            controls.append(sub)
                        } else {
                            gatherLeafControls(sub)
                        }
                    }
                }
                gatherLeafControls(acc)
            }
            let mids = try collectOpticalMidY(in: headerView, targetViews: controls)
            #expect(mids.count >= 3)
            if let lo = mids.min(), let hi = mids.max() {
                #expect((hi - lo) <= 1.0)
            }
        }

        aiPanel.setCollapsePreviewActive(true)
        aiPanel.layoutSubtreeIfNeeded()
        let collapseControls = headerView.subviews.filter {
            !$0.isHidden
                && ($0 is GotooCenteredSymbolView || $0 is GotooSegmentedPill || $0 is GotooCenteredLabel
                    || ($0 as? NSTextField)?.cell is OpticallyCenteredTextFieldCell || $0 is IconToolButton)
        }
        let collapseMids = try collectOpticalMidY(in: headerView, targetViews: collapseControls)
        #expect(collapseMids.count >= 3)
        if let lo = collapseMids.min(), let hi = collapseMids.max() {
            #expect((hi - lo) <= 1.0)
        }
        aiPanel.setCollapsePreviewActive(false)

        // 5. Audited legacy controls: GotooPopUpButton & GotooCheckBox
        let popUp = GotooPopUpButton(frame: NSRect(x: 0, y: 0, width: 140, height: 26))
        popUp.setItems(["按名称排序", "按修改时间"], selectedIndex: 0)
        popUp.layoutSubtreeIfNeeded()
        let popRep = try renderComposite2x(popUp)
        let popText = try analyzeRegion(in: popRep, minX: 14, maxX: 210, xInset: 2, yPad: 10, bgSamplePoint: (12, popRep.pixelsHigh / 2))
        let popIcon = try analyzeRegion(in: popRep, minX: 224, maxX: 270, xInset: 2, yPad: 10, bgSamplePoint: (224, popRep.pixelsHigh / 2))
        if let tBox = mergeTextClusters(popText.clusters), let iBox = popIcon.clusters.first {
            let tMid = Double(tBox.minY + tBox.maxY) / 2.0
            let iMid = Double(iBox.minY + iBox.maxY) / 2.0
            #expect(abs(iMid - tMid) <= 0.5)
        } else {
            Issue.record("Expected text and chevron ink clusters in GotooPopUpButton")
        }

        let checkBox = GotooCheckBox(title: "包含子目录")
        checkBox.isChecked = true
        checkBox.frame = NSRect(x: 0, y: 0, width: 140, height: 20)
        checkBox.layoutSubtreeIfNeeded()
        let chkRep = try renderComposite2x(checkBox)
        let chkMark = try analyzeRegion(in: chkRep, minX: 6, maxX: 26, xInset: 0, yPad: 8, bgSamplePoint: (8, 8))
        let chkText = try analyzeRegion(in: chkRep, minX: 40, maxX: 270, xInset: 2, yPad: 6, bgSamplePoint: (40, chkRep.pixelsHigh / 2))
        if let mBox = chkMark.clusters.first, let tBox = mergeTextClusters(chkText.clusters) {
            let mMid = Double(mBox.minY + mBox.maxY) / 2.0
            let tMid = Double(tBox.minY + tBox.maxY) / 2.0
            #expect(abs(mMid - tMid) <= 0.5)
        } else {
            Issue.record("Expected checkmark and text ink clusters in GotooCheckBox")
        }

        // 6. StashShelfView consolidated action buttons, countdown badge, hover menu rows, and composite full-row @2x optical centering
        for (title, sym, style, pad, w) in [
            ("智能归类", "wand.and.stars", GotooPillButton.Style.accent, CGFloat(7), CGFloat(78)),
            ("放入此处", "tray.and.arrow.up", GotooPillButton.Style.neutral, CGFloat(7), CGFloat(78)),
            ("更多", "ellipsis.circle", GotooPillButton.Style.neutral, CGFloat(7), CGFloat(56)),
        ] {
            let stashBtn = GotooPillButton(title: title, symbol: sym, style: style)
            stashBtn.font = DesignTokens.fontMedium(11)
            stashBtn.cornerRadius = 6
            stashBtn.horizontalPadding = pad
            stashBtn.verticalPadding = 3
            stashBtn.symbolPointSize = 10.5
            stashBtn.frame = NSRect(x: 0, y: 0, width: w, height: 24)
            stashBtn.layoutSubtreeIfNeeded()
            try assertPillButtonAligned(stashBtn)
        }

        // StashHoverActionRowView @2x icon-text & shortcut optical centering <= 0.5px
        for rowItem in [
            StashMenuActionItem(id: "t1", title: "移动到此处", symbol: "arrow.right.doc.on.clipboard", shortcut: "⌥⌘V", action: {}),
            StashMenuActionItem(id: "t2", title: "自动收入新文件", symbol: "tray.and.arrow.down", badgeText: "已开启", isToggledOn: true, action: {}),
            StashMenuActionItem(id: "t3", title: "清空暂存架", symbol: "trash", isDestructive: true, action: {}),
        ] {
            let row = StashHoverActionRowView(item: rowItem)
            row.frame = NSRect(x: 0, y: 0, width: 268, height: StashHoverActionRowView.rowHeight)
            row.layoutSubtreeIfNeeded()
            let rowRep = try renderComposite2x(row)
            let bgPt = (10, rowRep.pixelsHigh / 2)
            let iconReg = try analyzeRegion(in: rowRep, minX: 20, maxX: 64, xInset: 0, yPad: 10, bgSamplePoint: bgPt)
            let titleReg = try analyzeRegion(in: rowRep, minX: 66, maxX: 340, xInset: 0, yPad: 10, bgSamplePoint: bgPt)
            if let iconBox = iconReg.clusters.first, let titleBox = mergeTextClusters(titleReg.clusters) {
                let iconMidY = Double(iconBox.minY + iconBox.maxY) / 2.0
                let titleMidY = Double(titleBox.minY + titleBox.maxY) / 2.0
                #expect(abs(iconMidY - titleMidY) <= 0.5)
                if rowItem.shortcut != nil {
                    let scReg = try analyzeRegion(in: rowRep, minX: 380, maxX: 520, xInset: 0, yPad: 10, bgSamplePoint: bgPt)
                    if let scBox = mergeTextClusters(scReg.clusters) {
                        let scMidY = Double(scBox.minY + scBox.maxY) / 2.0
                        #expect(abs(scMidY - titleMidY) <= 0.5)
                    } else {
                        Issue.record("Expected shortcut ink clusters in StashHoverActionRowView")
                    }
                }
            } else {
                Issue.record("Expected icon and title ink clusters in StashHoverActionRowView for \(rowItem.id)")
            }
        }

        // HoverActionRowView @2x trailing checkmark & subtitle optical centering <= 0.5px
        for item in [
            HoverMenuActionItem(id: "chk-icon", title: "双栏布局", symbol: "rectangle.split.2x1", isToggledOn: true, showsCheckmark: true, action: {}),
            HoverMenuActionItem(id: "chk-only", title: "外观：跟随系统", symbol: "", isToggledOn: true, showsCheckmark: true, action: {}),
            HoverMenuActionItem(
                id: "sub-task", title: "复制 3 项 → 桌面", symbol: "doc.on.doc", badgeText: "45%", isToggledOn: true, subtitle: "12.4 MB / 27.5 MB · 点击取消任务",
                action: {}),
        ] {
            let row = HoverActionRowView(item: item)
            let rowH = HoverActionRowView.preferredHeight(for: item)
            row.frame = NSRect(x: 0, y: 0, width: 274, height: rowH)
            row.layoutSubtreeIfNeeded()
            let rowRep = try renderComposite2x(row)
            let bgPt = (10, rowRep.pixelsHigh / 2)
            if item.subtitle != nil {
                let data = try #require(rowRep.bitmapData)
                let bpr = rowRep.bytesPerRow
                let spp = rowRep.samplesPerPixel
                let bgOff = bgPt.1 * bpr + bgPt.0 * spp
                let bgR = Int(data[bgOff]), bgG = Int(data[bgOff + 1]), bgB = Int(data[bgOff + 2])
                func topBandMidY(xRange: ClosedRange<Int>, yRange: ClosedRange<Int>) -> Double? {
                    var ys: [Int] = []
                    for x in xRange {
                        for y in yRange {
                            let off = y * bpr + x * spp
                            let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                            if diff > 90 && data[off + 3] > 60 {
                                ys.append(y)
                            }
                        }
                    }
                    guard let lo = ys.min(), let hi = ys.max() else { return nil }
                    return Double(lo + hi) / 2.0
                }
                if let iconMidY = topBandMidY(xRange: 20...64, yRange: 6...45),
                    let titleMidY = topBandMidY(xRange: 66...360, yRange: 6...45)
                {
                    #expect(abs(iconMidY - titleMidY) <= 0.5)
                } else {
                    Issue.record("Expected top-band icon and title ink in HoverActionRowView for \(item.id)")
                }
                continue
            }

            let iconReg = try analyzeRegion(in: rowRep, minX: 20, maxX: 64, xInset: 0, yPad: 10, bgSamplePoint: bgPt)
            let titleReg = try analyzeRegion(in: rowRep, minX: 66, maxX: 360, xInset: 0, yPad: 10, bgSamplePoint: bgPt)
            if let iconBox = iconReg.clusters.first, let titleBox = mergeTextClusters(titleReg.clusters) {
                let iconMidY = Double(iconBox.minY + iconBox.maxY) / 2.0
                let titleMidY = Double(titleBox.minY + titleBox.maxY) / 2.0
                #expect(abs(iconMidY - titleMidY) <= 0.5)
                if item.showsCheckmark && !item.symbol.isEmpty {
                    let chkReg = try analyzeRegion(in: rowRep, minX: 480, maxX: 536, xInset: 0, yPad: 10, bgSamplePoint: bgPt)
                    if let chkBox = chkReg.clusters.first {
                        let chkMidY = Double(chkBox.minY + chkBox.maxY) / 2.0
                        #expect(abs(chkMidY - titleMidY) <= 0.5)
                    } else {
                        Issue.record("Expected trailing checkmark ink cluster in HoverActionRowView for \(item.id)")
                    }
                }
            } else {
                Issue.record("Expected icon and title ink clusters in HoverActionRowView for \(item.id)")
            }
        }

        // StashStackSummaryView @2x title + trailing chevron optical centering <= 0.5px
        let summaryDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-summary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: summaryDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: summaryDir) }
        let sf1 = summaryDir.appendingPathComponent("first.txt")
        let sf2 = summaryDir.appendingPathComponent("second.pdf")
        try Data("1".utf8).write(to: sf1)
        try Data("2".utf8).write(to: sf2)
        let summaryShelf = StashShelfView(frame: NSRect(x: 0, y: 0, width: 920, height: 56))
        summaryShelf.setEntries([FileService.makeEntry(for: sf1), FileService.makeEntry(for: sf2)])
        summaryShelf.layoutSubtreeIfNeeded()
        let summaryView = summaryShelf.stackSummaryViewForTesting
        summaryView.layoutSubtreeIfNeeded()
        let summaryRep = try renderComposite2x(summaryView)
        let sBgPt = (Int(summaryView.bounds.width), summaryRep.pixelsHigh / 2)
        let chevMinX = Int(round((summaryView.bounds.width - 22) * 2))
        let chevMaxX = Int(round((summaryView.bounds.width - 6) * 2))
        let sumTitleReg = try analyzeRegion(in: summaryRep, minX: 80, maxX: 520, xInset: 0, yPad: 12, bgSamplePoint: sBgPt)
        let sumChevReg = try analyzeRegion(in: summaryRep, minX: chevMinX, maxX: chevMaxX, xInset: 0, yPad: 12, bgSamplePoint: sBgPt)
        if let stBox = mergeTextClusters(sumTitleReg.clusters), let scvBox = sumChevReg.clusters.first {
            let stMidY = Double(stBox.minY + stBox.maxY) / 2.0
            let scvMidY = Double(scvBox.minY + scvBox.maxY) / 2.0
            #expect(abs(scvMidY - stMidY) <= 0.5)
        } else {
            Issue.record("Expected title and chevron ink clusters in StashStackSummaryView")
        }

        let shelfForCountdown = StashShelfView(frame: NSRect(x: 0, y: 0, width: 920, height: 56))
        shelfForCountdown.startAutoHideCountdown(seconds: 5.0)
        shelfForCountdown.layoutSubtreeIfNeeded()
        let badgeView = shelfForCountdown.countdownBadgeViewForTesting
        badgeView.layoutSubtreeIfNeeded()
        let badgeRep = try renderComposite2x(badgeView)
        let badgeFull = try analyzeRegion(in: badgeRep, minX: 6, maxX: badgeRep.pixelsWide - 7, xInset: 2, yPad: 6, bgSamplePoint: (badgeRep.pixelsWide / 2, 8))
        if let ringBox = badgeFull.clusters.first,
            let secBox = mergeTextClusters(Array(badgeFull.clusters.dropFirst()))
        {
            let leftMargin = ringBox.minX
            let rightMargin = (badgeRep.pixelsWide - 1) - secBox.maxX
            #expect(abs(leftMargin - rightMargin) <= 2)
            let ringMidY = Double(ringBox.minY + ringBox.maxY) / 2.0
            let secMidY = Double(secBox.minY + secBox.maxY) / 2.0
            #expect(abs(ringMidY - secMidY) <= 0.5)
        } else {
            Issue.record("Expected countdown ring and seconds text ink clusters in StashCountdownBadgeView")
        }

        // Composite StashShelfView full-row alignment (920×56, empty state): labels & buttons share midline <= 1.0px
        let shelfComposite = StashShelfView(frame: NSRect(x: 0, y: 0, width: 920, height: 56))
        shelfComposite.layoutSubtreeIfNeeded()
        let shelfRep = try renderComposite2x(shelfComposite)
        if let card = shelfComposite.subviews.first {
            let rowTargets = card.subviews.filter {
                !$0.isHidden
                    && ($0 is GotooCenteredLabel || ($0 as? NSTextField)?.cell is OpticallyCenteredTextFieldCell || $0 is GotooPillButton)
            }
            var shelfMids: [Double] = []
            for v in rowTargets {
                let f = shelfComposite.convert(v.bounds, from: v)
                let minX = Int(round(f.minX * 2))
                let maxX = Int(round(f.maxX * 2)) - 1
                let analysis = try analyzeRegion(
                    in: shelfRep,
                    minX: minX,
                    maxX: maxX,
                    xInset: 6,
                    yPad: 36,
                    bgSamplePoint: (minX + 6, shelfRep.pixelsHigh / 2)
                )
                if let merged = mergeTextClusters(analysis.clusters) {
                    shelfMids.append(Double(merged.minY + merged.maxY) / 2.0)
                }
            }
            #expect(shelfMids.count >= 5)
            if let lo = shelfMids.min(), let hi = shelfMids.max() {
                #expect((hi - lo) <= 1.0)
            }
        }
    }

    @MainActor
    @Test("PreviewPanelView progressively discloses key metadata without overlap as bottom AI panel rises")
    func previewPanelVerticalAdaptiveDisclosureWithoutOverlap() throws {
        func assertNoOverlap(_ preview: PreviewPanelView) {
            let cardBounds = preview.cardContainerBounds
            let containerLimit = cardBounds.insetBy(dx: -0.5, dy: -0.5)

            let sections = preview.visibleSectionFramesInCard
            for i in 0..<sections.count {
                #expect(containerLimit.contains(sections[i]))
                for j in (i + 1)..<sections.count {
                    #expect(sections[i].intersects(sections[j]) == false)
                }
            }

            let rows = preview.visibleMetaRowFramesInCard
            for i in 0..<rows.count {
                #expect(rows[i].height >= 13.5)
                for j in (i + 1)..<rows.count {
                    #expect(rows[i].intersects(rows[j]) == false)
                }
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sampleURL = dir.appendingPathComponent("report.pdf")
        try Data("pdf".utf8).write(to: sampleURL)

        let cloudTaggedEntry = FileEntry(
            url: sampleURL,
            name: "report.pdf",
            isDirectory: false,
            fileSize: 2048,
            modificationDate: Date(),
            creationDate: Date(),
            localizedKind: "PDF 文档",
            tagNames: ["重要"],
            cloudSyncState: .materialized,
            sizeOnDisk: 4096
        )

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 260, height: 560))
        preview.disableLiveQuickLookView = true

        let heights: [CGFloat] = [560, 420, 320, 260, 220, 180, 150]

        // Empty state sweep across widths (standard + compact)
        preview.setEntries([])
        for width: CGFloat in [260, 200] {
            for h in heights {
                preview.frame = NSRect(x: 0, y: 0, width: width, height: h)
                preview.layoutSubtreeIfNeeded()
                assertNoOverlap(preview)
            }
        }

        // Selected tagged cloud file sweep
        preview.setEntries([cloudTaggedEntry])
        preview.frame = NSRect(x: 0, y: 0, width: 260, height: 560)
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isHeaderVisible == true)
        #expect(preview.isPreviewSectionVisible == true)
        #expect(preview.isMetaCardVisible == true)
        #expect(preview.isTagBarVisible == true)
        #expect(preview.isActionBarVisible == true)
        let tallMetaCount = preview.visibleMetaRowCount
        #expect(tallMetaCount >= 8)
        assertNoOverlap(preview)

        for width: CGFloat in [260, 200] {
            for h in heights {
                preview.frame = NSRect(x: 0, y: 0, width: width, height: h)
                preview.layoutSubtreeIfNeeded()
                assertNoOverlap(preview)
            }
        }

        // Tight height (180pt, simulating raised AI bottom bar): hides preview & tagBar, keeps header + key meta + actionBar
        preview.frame = NSRect(x: 0, y: 0, width: 260, height: 180)
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isHeaderVisible == true)
        #expect(preview.isActionBarVisible == true)
        #expect(preview.isPreviewSectionVisible == false)
        #expect(preview.isTagBarVisible == false)
        #expect(preview.visibleMetaRowCount >= 2)
        assertNoOverlap(preview)

        // Restoring tall height recovers full sections and data-visible rows
        preview.frame = NSRect(x: 0, y: 0, width: 260, height: 560)
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isPreviewSectionVisible == true)
        #expect(preview.isTagBarVisible == true)
        #expect(preview.visibleMetaRowCount == tallMetaCount)
        assertNoOverlap(preview)

        // Live integration with MainWindowController + rising BottomAIPanelView
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        controller.window?.setContentSize(NSSize(width: 1120, height: 680))
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        controller.previewPanel.setEntries([cloudTaggedEntry])
        controller.previewPanel.layoutSubtreeIfNeeded()

        controller.toggleBottomAIPanel(.inbox)
        controller.simulateBottomAIPanelResizeForTesting(proposedHeight: 420, ended: false)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        assertNoOverlap(controller.previewPanel)
    }

    @MainActor
    @Test("FileBrowserView and FileColumnsView clear stale subcolumns on folder switch, tag search, mode toggle, filter, and re-navigation")
    func columnsViewClearsStaleSubcolumnsAcrossNavigation() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let folderA = root.appendingPathComponent("FolderA", isDirectory: true)
        let subA = folderA.appendingPathComponent("SubA", isDirectory: true)
        let childA = subA.appendingPathComponent("a_child.txt")
        let folderB = root.appendingPathComponent("FolderB", isDirectory: true)
        let subB = folderB.appendingPathComponent("SubB", isDirectory: true)
        let fileB = folderB.appendingPathComponent("b_file.txt")
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: childA)
        try Data("b".utf8).write(to: fileB)

        let entriesA = FileService.loadEntries(at: folderA)
        let entriesB = FileService.loadEntries(at: folderB)

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 760, height: 360))
        var paneA = PaneState(currentURL: folderA, viewMode: .columns)
        paneA.entries = entriesA
        browser.update(pane: paneA)
        browser.selectURLs([subA])
        await browser.columnsView.waitForPendingColumnLoads()

        #expect(browser.columnsView.columnEntryNames.count == 2)
        #expect(browser.columnsView.columnEntryNames[1] == ["a_child.txt"])

        // 1. Switching from FolderA (with SubA expanded) to FolderB via FileBrowserView.update(pane:)
        var paneB = PaneState(currentURL: folderB, viewMode: .columns)
        paneB.entries = entriesB
        browser.update(pane: paneB)

        #expect(browser.columnsView.columnEntryNames.count == 1)
        #expect(Set(browser.columnsView.columnEntryNames[0]) == Set(["SubB", "b_file.txt"]))
        #expect(!browser.columnsView.columnEntryNames.joined().contains("a_child.txt"))
        #expect(browser.columnsView.selectedEntries.isEmpty)
        #expect(browser.columnsView.activeColumnDepth == 0)

        // 2. Switching from FolderA (with SubA expanded) to Tag search (same currentURL, isSearching == true)
        browser.update(pane: paneA)
        browser.selectURLs([subA])
        await browser.columnsView.waitForPendingColumnLoads()
        #expect(browser.columnsView.columnEntryNames.count == 2)

        var tagPane = paneA
        tagPane.isSearching = true
        tagPane.searchQuery = "tag:Red"
        tagPane.entries = [FileService.makeEntry(for: fileB)]
        browser.update(pane: tagPane)

        #expect(browser.columnsView.columnEntryNames.count == 1)
        #expect(browser.columnsView.columnEntryNames[0] == ["b_file.txt"])

        // 3. Switching folders while in .list view, then returning to .columns
        browser.update(pane: paneA)
        browser.selectURLs([subA])
        await browser.columnsView.waitForPendingColumnLoads()
        #expect(browser.columnsView.columnEntryNames.count == 2)

        var paneAList = paneA
        paneAList.viewMode = .list
        browser.update(pane: paneAList)

        var paneBList = paneB
        paneBList.viewMode = .list
        browser.update(pane: paneBList)

        var paneBColumns = paneB
        paneBColumns.viewMode = .columns
        browser.update(pane: paneBColumns)
        #expect(browser.columnsView.columnEntryNames.count == 1)
        #expect(Set(browser.columnsView.columnEntryNames[0]) == Set(["SubB", "b_file.txt"]))

        // 4. Re-navigating to the same folder resets expanded subcolumns
        browser.update(pane: paneA)
        browser.selectURLs([subA])
        await browser.columnsView.waitForPendingColumnLoads()
        #expect(browser.columnsView.columnEntryNames.count == 2)
        browser.columnsView.resetNavigationState()
        browser.update(pane: paneA)
        #expect(browser.columnsView.columnEntryNames.count == 1)
        #expect(browser.columnsView.selectedEntries.isEmpty)

        // 5. Filtering out the expanded subfolder prunes the orphaned subcolumn
        let siblingA = folderA.appendingPathComponent("alpha.txt")
        try Data("alpha".utf8).write(to: siblingA)
        let refreshedEntriesA = FileService.loadEntries(at: folderA)
        paneA.entries = refreshedEntriesA
        browser.update(pane: paneA)
        browser.selectURLs([subA])
        await browser.columnsView.waitForPendingColumnLoads()
        #expect(browser.columnsView.columnEntryNames.count == 2)

        // 6. Same-root refresh preserving SubA when a sibling is added
        let siblingA2 = folderA.appendingPathComponent("beta.txt")
        try Data("beta".utf8).write(to: siblingA2)
        paneA.entries = FileService.loadEntries(at: folderA)
        browser.update(pane: paneA)
        #expect(browser.columnsView.columnEntryNames.count == 2)
        #expect(browser.columnsView.columnEntryNames[0].contains("beta.txt"))

        // Now filter column 0 entries to exclude SubA (same root key) -> orphaned SubA column must be pruned
        browser.columnsView.setEntries(
            paneA.entries.filter { $0.name != "SubA" },
            sortKey: .name,
            ascending: true,
            groupBy: .none,
            folderPlacement: AppState.shared.settings.folderPlacement,
            contextKey: folderA.standardizedFileURL.path
        )
        #expect(browser.columnsView.columnEntryNames.count == 1)
        #expect(!browser.columnsView.columnEntryNames[0].contains("SubA"))

        // 7. Integration with MainWindowController.navigate(to:) in column view
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        controller.setViewMode(.columns)
        controller.navigate(to: folderA)
        await controller.waitForPendingDirectoryLoads()

        let activePaneID = try #require(state.activePane?.id)
        let paneView = try #require(controller.workspaceGrid.paneView(for: activePaneID))
        paneView.browserView.selectURLs([subA])
        await paneView.browserView.columnsView.waitForPendingColumnLoads()
        #expect(paneView.browserView.columnsView.columnEntryNames.count == 2)

        controller.navigate(to: folderB)
        await controller.waitForPendingDirectoryLoads()
        #expect(paneView.browserView.columnsView.columnEntryNames.count == 1)
        #expect(Set(paneView.browserView.columnsView.columnEntryNames[0]) == Set(["SubB", "b_file.txt"]))

        // Re-navigating to folderB after expanding SubB collapses back to 1 column
        paneView.browserView.selectURLs([subB])
        await paneView.browserView.columnsView.waitForPendingColumnLoads()
        #expect(paneView.browserView.columnsView.columnEntryNames.count == 2)
        controller.navigate(to: folderB)
        await controller.waitForPendingDirectoryLoads()
        #expect(paneView.browserView.columnsView.columnEntryNames.count == 1)
        #expect(paneView.browserView.columnsView.selectedEntries.isEmpty)
    }

    @MainActor
    @Test("TypographyScale defines monotonic 14/16-inch quarter-screen readability floors and DensityMode helpers")
    func typographyScaleMonotonicFloorsAndDensityHelpers() {
        let std = DesignTokens.typography(for: .standard)
        let cmp = DesignTokens.typography(for: .compact)
        let tgt = DesignTokens.typography(for: .tight)

        #expect(DesignTokens.compactWindowWidthThreshold == 960)
        #expect(DesignTokens.compactWindowHeightThreshold == 580)

        #expect(std.heroTitleSize >= cmp.heroTitleSize && cmp.heroTitleSize >= tgt.heroTitleSize)
        #expect(std.panelTitleSize > cmp.panelTitleSize && cmp.panelTitleSize > tgt.panelTitleSize)
        #expect(std.bodySize > cmp.bodySize && cmp.bodySize > tgt.bodySize)
        #expect(std.sidebarItemSize >= cmp.sidebarItemSize && cmp.sidebarItemSize >= tgt.sidebarItemSize)
        #expect(std.controlSize >= cmp.controlSize && cmp.controlSize >= tgt.controlSize)
        #expect(std.chromeTabSize >= cmp.chromeTabSize && cmp.chromeTabSize >= tgt.chromeTabSize)
        #expect(std.listMetaSize >= cmp.listMetaSize && cmp.listMetaSize >= tgt.listMetaSize)
        #expect(std.metaSize > cmp.metaSize && cmp.metaSize > tgt.metaSize)
        #expect(std.sectionSize >= cmp.sectionSize && cmp.sectionSize >= tgt.sectionSize)
        #expect(std.groupHeaderSize >= cmp.groupHeaderSize && cmp.groupHeaderSize >= tgt.groupHeaderSize)
        #expect(std.codeSize > cmp.codeSize && cmp.codeSize > tgt.codeSize)
        #expect(std.microSize >= cmp.microSize && cmp.microSize >= tgt.microSize)

        #expect(std.inspectorHeaderIconSize > cmp.inspectorHeaderIconSize && cmp.inspectorHeaderIconSize > tgt.inspectorHeaderIconSize)
        #expect(std.inspectorMetaKeyWidth > cmp.inspectorMetaKeyWidth && cmp.inspectorMetaKeyWidth > tgt.inspectorMetaKeyWidth)
        #expect(std.inspectorActionBarHeight >= cmp.inspectorActionBarHeight && cmp.inspectorActionBarHeight >= tgt.inspectorActionBarHeight)

        // Retina 254 PPI readability floors for CJK + Latin
        for scale in [std, cmp, tgt] {
            #expect(scale.panelTitleSize >= 12.0)
            #expect(scale.bodySize >= 11.5)
            #expect(scale.metaSize >= 10.0)
            #expect(scale.codeSize >= 9.5)
            #expect(scale.microSize >= 9.5)
        }

        // DensityMode adaptive helpers preserve ordering and readability floor
        #expect(DensityMode.compact.effectiveListFontSize(for: .compact) >= 11.5)
        #expect(DensityMode.compact.effectiveListFontSize(for: .compact) < DensityMode.comfortable.effectiveListFontSize(for: .compact))
        #expect(DensityMode.comfortable.effectiveListFontSize(for: .compact) < DensityMode.spacious.effectiveListFontSize(for: .compact))
        #expect(DensityMode.comfortable.effectiveListRowHeight(for: .compact) < DensityMode.comfortable.listRowHeight)
        #expect(DensityMode.comfortable.effectiveSidebarRowHeight(for: .compact) < DensityMode.comfortable.sidebarRowHeight)
        #expect(DensityMode.comfortable.effectiveIconSize(for: .compact) < DensityMode.comfortable.iconSize)
    }

    @MainActor
    @Test("PreviewPanelView and MainWindowController adapt title and typography on bottom AI popup and 14/16-inch quarter screens")
    func previewPanelAndQuarterScreenAdaptiveTypography() throws {
        func assertNoOverlap(_ preview: PreviewPanelView) {
            let cardBounds = preview.cardContainerBounds
            let containerLimit = cardBounds.insetBy(dx: -0.5, dy: -0.5)
            let sections = preview.visibleSectionFramesInCard
            for i in 0..<sections.count {
                #expect(containerLimit.contains(sections[i]))
                for j in (i + 1)..<sections.count {
                    #expect(sections[i].intersects(sections[j]) == false)
                }
            }
            let rows = preview.visibleMetaRowFramesInCard
            for i in 0..<rows.count {
                #expect(rows[i].height >= 13.5)
                for j in (i + 1)..<rows.count {
                    #expect(rows[i].intersects(rows[j]) == false)
                }
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sampleURL = dir.appendingPathComponent("武汉市第一季度前瞻报告.html")
        try Data("<!DOCTYPE html><html><body>preview</body></html>".utf8).write(to: sampleURL)

        let entry = FileEntry(
            url: sampleURL,
            name: "武汉市第一季度前瞻报告.html",
            isDirectory: false,
            fileSize: 53 * 1024,
            modificationDate: Date(),
            creationDate: Date(),
            localizedKind: "HTML text"
        )

        // 1. Standalone PreviewPanelView sweeps (.standard -> .compact -> .tight)
        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 260, height: 560))
        preview.disableLiveQuickLookView = true
        preview.setEntries([entry])
        preview.layoutSubtreeIfNeeded()
        #expect(preview.activeTypographyTier == .standard)
        #expect(preview.titleFontSize == 14.0)
        #expect(preview.subtitleFontSize == 11.0)
        #expect(preview.codeFontSize == 10.5)
        #expect(preview.metaFontSize == 11.0)
        #expect(preview.headerIconDimension == 28)
        assertNoOverlap(preview)

        preview.frame = NSRect(x: 0, y: 0, width: 210, height: 440)
        preview.layoutSubtreeIfNeeded()
        #expect(preview.activeTypographyTier == .compact)
        #expect(preview.titleFontSize == 12.5)
        #expect(preview.subtitleFontSize == 10.5)
        #expect(preview.codeFontSize == 10.0)
        #expect(preview.metaFontSize == 10.5)
        #expect(preview.headerIconDimension == 24)
        assertNoOverlap(preview)

        for size in [NSSize(width: 210, height: 260), NSSize(width: 260, height: 240)] {
            preview.frame = NSRect(origin: .zero, size: size)
            preview.layoutSubtreeIfNeeded()
            #expect(preview.activeTypographyTier == .tight)
            #expect(preview.titleFontSize == 12.0)
            #expect(preview.subtitleFontSize == 10.0)
            #expect(preview.codeFontSize == 9.5)
            #expect(preview.metaFontSize == 10.0)
            #expect(preview.headerIconDimension == 22)
            assertNoOverlap(preview)
        }

        // 2. Live MainWindowController integration
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        state.updateSettings { $0.showPreview = true }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        controller.window?.setContentSize(NSSize(width: 1240, height: 780))
        controller.window?.layoutIfNeeded()
        controller.layoutWindowSubtree()
        controller.previewPanel.setEntries([entry])
        controller.previewPanel.layoutSubtreeIfNeeded()

        #expect(controller.currentTypographyTier == .standard)
        #expect(controller.previewPanel.activeTypographyTier == .standard)
        #expect(controller.previewPanel.titleFontSize == 14.0)

        // Bottom AI panel pops up -> inspector adapts immediately without waiting for extreme squeeze
        controller.toggleBottomAIPanel(.inbox)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        #expect(controller.bottomAIPanelVisible == true)
        #expect(controller.previewPanel.activeTypographyTier == .compact)
        #expect(controller.previewPanel.titleFontSize == 12.5)
        assertNoOverlap(controller.previewPanel)

        // Raising bottom AI panel high -> inspector adapts further to .tight
        controller.simulateBottomAIPanelResizeForTesting(proposedHeight: 420, ended: false)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        #expect(controller.previewPanel.activeTypographyTier == .tight)
        #expect(controller.previewPanel.titleFontSize == 12.0)
        assertNoOverlap(controller.previewPanel)

        // Collapsing bottom AI panel -> restores .standard
        controller.toggleBottomAIPanel(.inbox)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        #expect(controller.bottomAIPanelVisible == false)
        #expect(controller.previewPanel.activeTypographyTier == .standard)
        #expect(controller.previewPanel.titleFontSize == 14.0)

        // 3. MBP 14" 1/4 (756x472) & MBP 16" 1/4 (864x540)
        for quarterSize in [NSSize(width: 756, height: 472), NSSize(width: 864, height: 540)] {
            controller.window?.setContentSize(quarterSize)
            controller.window?.layoutIfNeeded()
            controller.layoutWindowSubtree()
            controller.window?.contentView?.layoutSubtreeIfNeeded()

            #expect(controller.currentTypographyTier == .compact)
            #expect(controller.sidebarView.typographyTier == .compact)
            #expect(controller.tabBarView.typographyTier == .compact)
            #expect(controller.statusBar.typographyTier == .compact)
            #expect(controller.toolbarView.typographyTier == .compact)
            #expect(controller.workspaceSwitcher.typographyTier == .compact)
            #expect(controller.workspaceGrid.typographyTier == .compact)
            #expect(controller.previewPanel.activeTypographyTier == .compact)
            #expect(controller.previewPanel.titleFontSize == 12.5)

            // Popping up bottom AI panel in 1/4 screen drops inspector to .tight with zero overlap
            controller.toggleBottomAIPanel(.inbox)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            #expect(controller.previewPanel.activeTypographyTier == .tight)
            #expect(controller.previewPanel.titleFontSize == 12.0)
            assertNoOverlap(controller.previewPanel)

            controller.toggleBottomAIPanel(.inbox)
            controller.window?.contentView?.layoutSubtreeIfNeeded()
        }

        // Restoring desktop size returns to .standard
        controller.window?.setContentSize(NSSize(width: 1240, height: 780))
        controller.window?.layoutIfNeeded()
        controller.layoutWindowSubtree()
        #expect(controller.currentTypographyTier == .standard)
        #expect(controller.sidebarView.typographyTier == .standard)
        #expect(controller.previewPanel.activeTypographyTier == .standard)
        #expect(controller.previewPanel.titleFontSize == 14.0)
    }

    @MainActor
    @Test("Compact and tight typography tiers preserve Retina 2x optical alignment across PillButton, TabBar, PathBar, and StatusBar")
    func compactAndTightTypographyRetina2xOpticalAlignment() throws {
        func renderComposite2x(_ root: NSView) throws -> NSBitmapImageRep {
            let size = root.bounds.size
            let pw = max(2, Int(ceil(size.width * 2)))
            let ph = max(2, Int(ceil(size.height * 2)))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = size

            func drawNode(_ view: NSView, in cg: CGContext, parentFlipped: Bool, parentH: CGFloat) {
                guard !view.isHidden, view.bounds.width > 0, view.bounds.height > 0 else { return }
                cg.saveGState()
                let f = view.frame
                let topY = parentFlipped ? f.origin.y : (parentH - f.maxY)
                cg.translateBy(x: f.origin.x, y: topY)

                cg.saveGState()
                if !view.isFlipped {
                    cg.translateBy(x: 0, y: f.height)
                    cg.scaleBy(x: 1, y: -1)
                }
                let prevCtx = NSGraphicsContext.current
                NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: view.isFlipped)
                view.draw(view.bounds)
                NSGraphicsContext.current = prevCtx
                cg.restoreGState()

                for sub in view.subviews {
                    drawNode(sub, in: cg, parentFlipped: view.isFlipped, parentH: view.bounds.height)
                }
                cg.restoreGState()
            }

            NSGraphicsContext.saveGraphicsState()
            let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
            let cg = ctx.cgContext
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            AppState.shared.resolvedTheme.canvasBackground.setFill()
            root.bounds.fill()

            cg.saveGState()
            if !root.isFlipped {
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: 1, y: -1)
            }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: root.isFlipped)
            root.draw(root.bounds)
            cg.restoreGState()

            for sub in root.subviews {
                drawNode(sub, in: cg, parentFlipped: root.isFlipped, parentH: root.bounds.height)
            }
            NSGraphicsContext.restoreGraphicsState()
            return rep
        }

        func analyzeRegion(
            in rep: NSBitmapImageRep,
            minX: Int,
            maxX: Int,
            xInset: Int = 10,
            yPad: Int? = nil,
            bgSamplePoint: (Int, Int)? = nil
        ) throws -> [(minX: Int, maxX: Int, minY: Int, maxY: Int)] {
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let ph = rep.pixelsHigh
            let bgX = bgSamplePoint?.0 ?? min(rep.pixelsWide - 1, minX + xInset)
            let bgY = bgSamplePoint?.1 ?? (ph / 2)
            let bgOff = bgY * bpr + bgX * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xStart = max(0, minX + xInset)
            let xEnd = min(rep.pixelsWide - 1, maxX - xInset)
            let resolvedYPad = yPad ?? (ph >= 44 ? 10 : 8)
            let yStart = resolvedYPad
            let yEnd = max(yStart, ph - 1 - resolvedYPad)

            var colYs: [[Int]] = Array(repeating: [], count: max(0, xEnd - xStart + 1))
            for x in xStart...xEnd {
                var ys: [Int] = []
                for y in yStart...yEnd {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 90 && data[off + 3] > 60 {
                        ys.append(y)
                    }
                }
                colYs[x - xStart] = ys
            }

            var clusters: [(minX: Int, maxX: Int, minY: Int, maxY: Int)] = []
            var inCluster = false
            var startIdx = 0
            var gap = 0
            for (idx, ys) in colYs.enumerated() {
                if !ys.isEmpty {
                    if !inCluster {
                        startIdx = idx
                        inCluster = true
                    }
                    gap = 0
                } else if inCluster {
                    gap += 1
                    if gap >= 4 {
                        let endIdx = idx - gap
                        let allY = colYs[startIdx...endIdx].flatMap { $0 }
                        if let loY = allY.min(), let hiY = allY.max() {
                            clusters.append((xStart + startIdx, xStart + endIdx, loY, hiY))
                        }
                        inCluster = false
                    }
                }
            }
            if inCluster {
                let endIdx = colYs.count - 1
                let allY = colYs[startIdx...endIdx].flatMap { $0 }
                if let loY = allY.min(), let hiY = allY.max() {
                    clusters.append((xStart + startIdx, xStart + endIdx, loY, hiY))
                }
            }
            return clusters
        }

        func mergeClusters(_ clusters: [(minX: Int, maxX: Int, minY: Int, maxY: Int)]) -> (minX: Int, maxX: Int, minY: Int, maxY: Int)? {
            guard let first = clusters.first else { return nil }
            return clusters.dropFirst().reduce(first) { acc, cur in
                (min(acc.minX, cur.minX), max(acc.maxX, cur.maxX), min(acc.minY, cur.minY), max(acc.maxY, cur.maxY))
            }
        }

        // 1. PreviewPanelView action buttons under .standard, .compact and .tight
        for tier in [TypographyTier.standard, TypographyTier.compact, TypographyTier.tight] {
            let scale = DesignTokens.typography(for: tier)
            let btnFontSize: CGFloat = (tier == .standard) ? 11.0 : 10.5
            let symPt: CGFloat = (tier == .standard) ? 11.5 : 11.0
            for (title, sym, w) in [
                ("哈希", "number", CGFloat(96)),
                ("查找相似", "sparkles", CGFloat(96)),
                ("下载并预览", "icloud.and.arrow.down", CGFloat(104)),
            ] {
                let btn = GotooPillButton(title: title, symbol: sym, style: .neutral)
                btn.font = DesignTokens.fontMedium(btnFontSize)
                btn.cornerRadius = 7
                btn.horizontalPadding = 8
                btn.verticalPadding = 4
                btn.symbolPointSize = symPt
                btn.frame = NSRect(x: 0, y: 0, width: w, height: scale.inspectorActionBarHeight)
                btn.layoutSubtreeIfNeeded()
                let rep = try renderComposite2x(btn)
                let clusters = try analyzeRegion(in: rep, minX: 0, maxX: rep.pixelsWide - 1)
                #expect(clusters.count >= 2)
                if let icon = clusters.first, let text = mergeClusters(Array(clusters.dropFirst())) {
                    let leftMargin = icon.minX
                    let rightMargin = (rep.pixelsWide - 1) - text.maxX
                    #expect(abs(leftMargin - rightMargin) <= 2)
                    let iconMidY = Double(icon.minY + icon.maxY) / 2.0
                    let textMidY = Double(text.minY + text.maxY) / 2.0
                    #expect(abs(iconMidY - textMidY) <= 0.5)
                }
            }
        }

        // 2. TabBarView in .compact (11.0pt): pinned tab + multi-pane layout icon tab
        let home = FileManager.default.homeDirectoryForCurrentUser
        let tab1 = WindowTab(customTitle: "报告文档", isPinned: true, layout: .single, panes: [PaneState(currentURL: home)])
        let tab2 = WindowTab(customTitle: "工作区", isPinned: false, layout: .vertical, panes: [PaneState(currentURL: home), PaneState(currentURL: home)])
        let tabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: 420, height: DesignTokens.tabBarHeight))
        tabBar.setTypographyTier(.compact)
        tabBar.setTabs([tab1, tab2], activeID: tab2.id)
        tabBar.layoutSubtreeIfNeeded()
        let tabRep = try renderComposite2x(tabBar)
        // Inspect the second tab (x: 135..317pt -> 270..634px; interior before close button) for layout icon + title alignment
        let tab2Clusters = try analyzeRegion(in: tabRep, minX: 282, maxX: 540, xInset: 2, yPad: 14, bgSamplePoint: (284, 24))
        #expect(tab2Clusters.count >= 2)
        if let layoutIcon = tab2Clusters.first, let titleBox = mergeClusters(Array(tab2Clusters.dropFirst())) {
            let iconMidY = Double(layoutIcon.minY + layoutIcon.maxY) / 2.0
            let titleMidY = Double(titleBox.minY + titleBox.maxY) / 2.0
            #expect(abs(iconMidY - titleMidY) <= 0.5)
        }

        // 3. PathBarView in .compact (11.0pt): breadcrumb segment text + chevron.right
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        pathBar.setTypographyTier(.compact)
        pathBar.setURL(home.appendingPathComponent("Documents"))
        pathBar.layoutSubtreeIfNeeded()
        let pathRep = try renderComposite2x(pathBar)
        if let scroll = pathBar.subviews.first {
            let segs = scroll.subviews.filter { !$0.isHidden && $0.frame.width > 20 }
            #expect(segs.count >= 2)
            var segMidYs: [Double] = []
            for seg in segs {
                let f = pathBar.convert(seg.bounds, from: seg)
                let minX = Int(round(f.minX * 2))
                let maxX = Int(round(f.maxX * 2)) - 1
                let clusters = try analyzeRegion(in: pathRep, minX: minX, maxX: maxX, xInset: 4, yPad: 8, bgSamplePoint: (minX + 3, pathRep.pixelsHigh / 2))
                if let merged = mergeClusters(clusters) {
                    segMidYs.append(Double(merged.minY + merged.maxY) / 2.0)
                }
            }
            if let lo = segMidYs.min(), let hi = segMidYs.max() {
                #expect((hi - lo) <= 1.0)
            }
        }

        // 4. StatusBarView in .compact (10.0pt mono digits + 9.5pt micro): composite row <= 1.0px
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 756, height: DesignTokens.statusBarHeight + 2))
        statusBar.setTypographyTier(.compact)
        statusBar.setFreeSpaceTextForTesting("可用 245.6 GB")
        statusBar.update(
            pane: PaneState(currentURL: URL(fileURLWithPath: "/tmp"), viewMode: .list),
            statusText: "1/4 屏紧凑字体",
            activeTasks: 0,
            totalTasks: 0,
            showHidden: false
        )
        statusBar.layoutSubtreeIfNeeded()
        let sbRep = try renderComposite2x(statusBar)
        var sbMids: [Double] = []
        for frame in [
            statusBar.visiblePathBarFrame,
            statusBar.visibleAIInboxButtonFrame,
            statusBar.visibleAIDedupeButtonFrame,
            statusBar.visibleAITimelineButtonFrame,
            statusBar.visibleTaskButtonFrame,
            statusBar.visibleMessageFrame,
            statusBar.visibleFreeSpaceFrame,
        ] where frame.width > 0 {
            let minX = Int(round(frame.minX * 2))
            let maxX = Int(round(frame.maxX * 2)) - 1
            let clusters = try analyzeRegion(in: sbRep, minX: minX, maxX: maxX, xInset: 4, yPad: 10, bgSamplePoint: (minX + 2, sbRep.pixelsHigh / 2))
            if let merged = mergeClusters(clusters) {
                sbMids.append(Double(merged.minY + merged.maxY) / 2.0)
            }
        }
        #expect(sbMids.count >= 6)
        if let lo = sbMids.min(), let hi = sbMids.max() {
            #expect((hi - lo) <= 1.0)
        }
    }

    @MainActor
    @Test("GotooFontPickerButton maintains Retina 2x optical centering across system and custom fonts")
    func fontPickerButtonRetina2xOpticalAlignment() throws {
        let candidates: [(FontPickerMode, String)] = [
            (.ui, ""),
            (.ui, SystemFontCatalog.isFamilyInstalled("PingFang SC") ? "PingFang SC" : "Helvetica Neue"),
            (.terminal, ""),
            (.terminal, "Menlo"),
        ]

        for (mode, family) in candidates {
            let btn = GotooFontPickerButton(
                mode: mode,
                selectedFamily: family,
                frame: NSRect(x: 0, y: 0, width: 204, height: 26)
            )
            btn.layoutSubtreeIfNeeded()

            let pw = 408
            let ph = 52
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = btn.bounds.size

            NSGraphicsContext.saveGraphicsState()
            let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
            NSGraphicsContext.current = ctx
            AppState.shared.resolvedTheme.surfaceRaised.setFill()
            btn.bounds.fill()
            btn.draw(btn.bounds)
            NSGraphicsContext.restoreGraphicsState()

            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bgOff = (ph / 2) * bpr + 8 * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            func verticalInkSpan(xStart: Int, xEnd: Int) -> (minY: Int, maxY: Int)? {
                var lo = Int.max
                var hi = Int.min
                for x in xStart...xEnd {
                    for y in 6...(ph - 7) {
                        let off = y * bpr + x * spp
                        let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                        if diff > 90 && data[off + 3] > 60 {
                            lo = min(lo, y)
                            hi = max(hi, y)
                        }
                    }
                }
                return lo <= hi ? (lo, hi) : nil
            }

            let textSpan = try #require(verticalInkSpan(xStart: 16, xEnd: 340))
            let iconSpan = try #require(verticalInkSpan(xStart: 360, xEnd: 396))
            let textMidY = Double(textSpan.minY + textSpan.maxY) / 2.0
            let iconMidY = Double(iconSpan.minY + iconSpan.maxY) / 2.0
            #expect(abs(textMidY - iconMidY) <= 0.5)
        }
    }

    @MainActor
    @Test("Font preview strips, OpticallyCenteredTextFieldCell, and FileListView rows maintain Retina 2x optical centering across custom fonts")
    func fontPreviewStripAndListCellsRetina2xOpticalAlignment() throws {
        func make2xRep(size: NSSize) throws -> NSBitmapImageRep {
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: max(2, Int(ceil(size.width * 2))),
                    pixelsHigh: max(2, Int(ceil(size.height * 2))),
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = size
            return rep
        }

        func verticalInkSpan(in rep: NSBitmapImageRep, xStart: Int, xEnd: Int, yPad: Int = 6, bgPoint: (Int, Int)) throws -> (minY: Int, maxY: Int) {
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let ph = rep.pixelsHigh
            let bgOff = bgPoint.1 * bpr + bgPoint.0 * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])
            var lo = Int.max
            var hi = Int.min
            let xLo = max(0, xStart)
            let xHi = min(rep.pixelsWide - 1, xEnd)
            for x in xLo...xHi {
                for y in yPad...(ph - 1 - yPad) {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 90 && data[off + 3] > 60 {
                        lo = min(lo, y)
                        hi = max(hi, y)
                    }
                }
            }
            #expect(lo <= hi)
            return (lo, hi)
        }

        // 1. GotooFontPreviewStripView: badge & sample share identical optical midline across built-in and installed custom fonts
        var previewCases: [(FontPickerMode, String)] = [
            (.ui, ""),
            (.ui, SystemFontCatalog.isFamilyInstalled("PingFang SC") ? "PingFang SC" : "Helvetica Neue"),
            (.terminal, ""),
            (.terminal, "Menlo"),
        ]
        if SystemFontCatalog.isFamilyInstalled("FZKeBenFangSongS-R-GB") {
            previewCases.append((.ui, "FZKeBenFangSongS-R-GB"))
        }
        if SystemFontCatalog.isFamilyInstalled("LXGW Bright Code TC") {
            previewCases.append((.terminal, "LXGW Bright Code TC"))
        }

        for (mode, fam) in previewCases {
            let strip = GotooFontPreviewStripView(
                mode: mode,
                familyName: fam,
                fontSize: 12.5,
                frame: NSRect(x: 0, y: 0, width: 420, height: 32)
            )
            let rep = try make2xRep(size: strip.bounds.size)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            AppState.shared.resolvedTheme.surfaceRaised.setFill()
            strip.bounds.fill()
            strip.draw(strip.bounds)
            NSGraphicsContext.restoreGraphicsState()

            let badgeSpan = try verticalInkSpan(in: rep, xStart: 20, xEnd: 120, yPad: 6, bgPoint: (10, 32))
            let sampleSpan = try verticalInkSpan(in: rep, xStart: 130, xEnd: 600, yPad: 6, bgPoint: (10, 32))
            let badgeMidY = Double(badgeSpan.minY + badgeSpan.maxY) / 2.0
            let sampleMidY = Double(sampleSpan.minY + sampleSpan.maxY) / 2.0
            #expect(abs(badgeMidY - sampleMidY) <= 1.0)
            #expect(abs(sampleMidY - 31.5) <= 1.0)
        }

        // 2. OpticallyCenteredTextFieldCell in 26pt host aligns mixed & Latin text to row midline <= 0.5px
        var cellFonts: [String] = ["", "PingFang SC", "Menlo"]
        if SystemFontCatalog.isFamilyInstalled("FZKeBenFangSongS-R-GB") {
            cellFonts.append("FZKeBenFangSongS-R-GB")
        }
        for fam in cellFonts {
            let font = SystemFontCatalog.resolveFont(familyName: fam, size: 13, weight: .regular)
            for sample in ["Pictures", "下载文档H0"] {
                let host = BackgroundView(frame: NSRect(x: 0, y: 0, width: 200, height: 26))
                host.backgroundColor = .white
                let tf = NSTextField(frame: NSRect(x: 0, y: 2, width: 200, height: 22))
                let cell = OpticallyCenteredTextFieldCell(textCell: "")
                tf.cell = cell
                tf.font = font
                tf.textColor = .black
                tf.stringValue = sample
                host.addSubview(tf)

                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let span = try verticalInkSpan(in: rep, xStart: 2, xEnd: 380, yPad: 2, bgPoint: (390, 26))
                let midY = Double(span.minY + span.maxY) / 2.0
                let targetMidY = Double(rep.pixelsHigh - 1) / 2.0
                #expect(abs(midY - targetMidY) <= 1.0)
            }
        }

        // 3. DesignTokens, AppState, and TerminalCanvasView sync custom UI & terminal fonts while preserving opted-out views
        let state = AppState.shared
        let orig = state.settings
        defer { state.replaceSettings(orig) }

        let targetUI =
            SystemFontCatalog.isFamilyInstalled("FZKeBenFangSongS-R-GB")
            ? "FZKeBenFangSongS-R-GB"
            : (SystemFontCatalog.isFamilyInstalled("PingFang SC") ? "PingFang SC" : "Helvetica Neue")
        let normalLabel = NSTextField(labelWithString: "常规标签")
        normalLabel.font = DesignTokens.fontBody(13)

        let preservedLabel = NSTextField(labelWithString: "保留字体预览")
        preservedLabel.identifier = DesignTokens.preserveOwnFontIdentifier
        let preservedOriginalFont = NSFont(name: "Georgia", size: 13) ?? NSFont.systemFont(ofSize: 13)
        preservedLabel.font = preservedOriginalFont

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 80))
        container.addSubview(normalLabel)
        container.addSubview(preservedLabel)

        state.applyUIFontFamily(targetUI)
        #expect(DesignTokens.activeUIFontFamily == targetUI)
        #expect(DesignTokens.fontBody(13).familyName == targetUI)

        DesignTokens.refreshFonts(in: container)
        #expect(normalLabel.font?.familyName == targetUI)
        #expect(preservedLabel.font == preservedOriginalFont)

        state.applyTerminalFontFamily("Menlo")
        #expect(DesignTokens.activeTerminalFontFamily == "Menlo")
        #expect(DesignTokens.fontMonospace(11.5).familyName == "Menlo")

        let canvas = TerminalCanvasView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        canvas.fontFamilyName = "Menlo"
        canvas.fontSize = 13
        #expect(canvas.currentRegularFont.familyName == "Menlo")
        #expect(canvas.currentRegularFont.pointSize == 13)

        // 4. Real FileListView row renders icon and filename text optically aligned under custom UI font
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-font-align-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sub = dir.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 460, height: 120))
        listView.setEntries([FileService.makeEntry(for: sub)], sortKey: .name, ascending: true)
        listView.layoutSubtreeIfNeeded()

        func findTable(in v: NSView) -> NSTableView? {
            if let tv = v as? NSTableView { return tv }
            for s in v.subviews {
                if let hit = findTable(in: s) { return hit }
            }
            return nil
        }
        let table = try #require(findTable(in: listView))
        let nameCellView = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        nameCellView.layoutSubtreeIfNeeded()
        let cellHost = BackgroundView(frame: NSRect(origin: .zero, size: nameCellView.bounds.size))
        cellHost.backgroundColor = AppState.shared.resolvedTheme.canvasBackground
        nameCellView.frame = cellHost.bounds
        cellHost.addSubview(nameCellView)
        cellHost.layoutSubtreeIfNeeded()
        let cellRep = try #require(cellHost.bitmapImageRepForCachingDisplay(in: cellHost.bounds))
        cellHost.cacheDisplay(in: cellHost.bounds, to: cellRep)
        let scaleFactor = Double(cellRep.pixelsHigh) / Double(cellHost.bounds.height)
        let sx1 = Int(round(14 * scaleFactor))
        let sx2 = Int(round(34 * scaleFactor))
        let tx1 = Int(round(38 * scaleFactor))
        let tx2 = Int(round(140 * scaleFactor))
        let bgY = Int(round(12 * scaleFactor))
        let iconSpan = try verticalInkSpan(in: cellRep, xStart: sx1, xEnd: sx2, yPad: 2, bgPoint: (4, bgY))
        let nameSpan = try verticalInkSpan(in: cellRep, xStart: tx1, xEnd: tx2, yPad: 2, bgPoint: (4, bgY))
        let iconMidY = Double(iconSpan.minY + iconSpan.maxY) / 2.0
        let nameMidY = Double(nameSpan.minY + nameSpan.maxY) / 2.0
        #expect(abs(iconMidY - nameMidY) <= 1.0 * (scaleFactor / 2.0))
    }

    @MainActor
    @Test("WorkspaceSwitcherButton and ToolbarView search field stay optically centered under custom fonts")
    func customFontTopChromeAndInputsRetina2xOpticalAlignment() throws {
        let state = AppState.shared
        let orig = state.settings
        defer { state.replaceSettings(orig) }

        let customUI =
            SystemFontCatalog.isFamilyInstalled("FZKeBenFangSongS-R-GB")
            ? "FZKeBenFangSongS-R-GB"
            : (SystemFontCatalog.isFamilyInstalled("PingFang SC") ? "PingFang SC" : "Helvetica Neue")
        state.applyUIFontFamily(customUI)

        func verticalSpan2x(
            in rep: NSBitmapImageRep,
            xMinPt: CGFloat,
            xMaxPt: CGFloat,
            yPadPt: CGFloat = 3,
            bgPt: NSPoint,
            threshold: Int = 90
        ) throws -> (
            minY: Double, maxY: Double, midY: Double
        ) {
            let scale = Double(rep.pixelsHigh) / Double(rep.size.height)
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bx = min(rep.pixelsWide - 1, max(0, Int(round(bgPt.x * scale))))
            let by = min(rep.pixelsHigh - 1, max(0, Int(round(bgPt.y * scale))))
            let bgOff = by * bpr + bx * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xLo = max(0, Int(floor(xMinPt * scale)))
            let xHi = min(rep.pixelsWide - 1, Int(ceil(xMaxPt * scale)))
            let yLo = max(0, Int(floor(yPadPt * scale)))
            let yHi = min(rep.pixelsHigh - 1, rep.pixelsHigh - 1 - Int(floor(yPadPt * scale)))
            var lo = Int.max
            var hi = Int.min
            for x in xLo...xHi {
                for y in yLo...yHi {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > threshold && data[off + 3] > 60 {
                        lo = min(lo, y)
                        hi = max(hi, y)
                    }
                }
            }
            #expect(lo <= hi)
            let normLo = Double(lo) / (scale / 2.0)
            let normHi = Double(hi) / (scale / 2.0)
            return (normLo, normHi, (normLo + normHi) / 2.0)
        }

        // 1. WorkspaceSwitcherButton (红框 1): icon + "工作区" + chevron
        let wsBtn = WorkspaceSwitcherButton(frame: NSRect(x: 0, y: 0, width: 110, height: 26))
        wsBtn.configure(title: "工作区", iconName: SavedWorkspace.defaultIconName, isNamedWorkspace: false, isModified: false, changeHint: nil)
        let wsHost = BackgroundView(frame: NSRect(x: 0, y: 0, width: 110, height: 26))
        wsHost.backgroundColor = AppState.shared.resolvedTheme.toolbarBackground
        wsHost.addSubview(wsBtn)
        wsHost.layoutSubtreeIfNeeded()
        let wsRep = try #require(wsHost.bitmapImageRepForCachingDisplay(in: wsHost.bounds))
        wsHost.cacheDisplay(in: wsHost.bounds, to: wsRep)
        let wsIcon = try verticalSpan2x(in: wsRep, xMinPt: 4, xMaxPt: 21, bgPt: NSPoint(x: 2, y: 13))
        let wsText = try verticalSpan2x(in: wsRep, xMinPt: 24, xMaxPt: 88, bgPt: NSPoint(x: 2, y: 13))
        let wsChev = try verticalSpan2x(in: wsRep, xMinPt: 94, xMaxPt: 106, bgPt: NSPoint(x: 2, y: 13))
        #expect(abs(wsIcon.midY - wsText.midY) <= 1.0)
        #expect(abs(wsChev.midY - wsText.midY) <= 1.0)

        // 2. SidebarView expanded search container: magnifier icon vs focused placeholder, focused live text, and unfocused live text
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 224, height: 320), styleMask: [.borderless], backing: .buffered, defer: false)
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 224, height: 320))
        sidebar.applyTheme()
        win.contentView = sidebar
        sidebar.openSearchFromTriggerForTesting()
        sidebar.layoutSubtreeIfNeeded()
        let searchContainer = sidebar.searchContainerForTesting
        let searchField = sidebar.searchFieldForTesting
        #expect(searchContainer.isHidden == false)
        #expect(sidebar.isSearchFocusedForTesting == true)

        let iconXEnd: CGFloat = sidebar.searchIconForTesting.frame.maxX + 1
        let fieldXStart: CGFloat = searchField.frame.minX
        let fieldXEnd = max(fieldXStart + 30, searchField.frame.maxX - 2)
        let sampleMidY = searchContainer.bounds.midY
        let gutterBgPt = NSPoint(x: sidebar.searchIconForTesting.frame.maxX + 2, y: sampleMidY)

        let repFocusedPh = try #require(searchContainer.bitmapImageRepForCachingDisplay(in: searchContainer.bounds))
        searchContainer.cacheDisplay(in: searchContainer.bounds, to: repFocusedPh)
        let scIcon = try verticalSpan2x(in: repFocusedPh, xMinPt: 4, xMaxPt: iconXEnd, yPadPt: 3, bgPt: gutterBgPt, threshold: 18)
        let scFocusedPh = try verticalSpan2x(
            in: repFocusedPh, xMinPt: fieldXStart, xMaxPt: fieldXEnd, yPadPt: 3, bgPt: gutterBgPt, threshold: 18)
        #expect(abs(scIcon.midY - scFocusedPh.midY) <= 1.5)

        sidebar.setSearchQueryText("搜索Abc")
        win.makeFirstResponder(searchField)
        sidebar.layoutSubtreeIfNeeded()
        let repFocusedTxt = try #require(searchContainer.bitmapImageRepForCachingDisplay(in: searchContainer.bounds))
        searchContainer.cacheDisplay(in: searchContainer.bounds, to: repFocusedTxt)
        let scFocusedTxt = try verticalSpan2x(
            in: repFocusedTxt, xMinPt: fieldXStart, xMaxPt: fieldXEnd, yPadPt: 3, bgPt: gutterBgPt, threshold: 35)
        #expect(abs(scIcon.midY - scFocusedTxt.midY) <= 2.0)

        win.makeFirstResponder(nil)
        sidebar.layoutSubtreeIfNeeded()
        #expect(searchContainer.isHidden == false)
        let repLiveTxt = try #require(searchContainer.bitmapImageRepForCachingDisplay(in: searchContainer.bounds))
        searchContainer.cacheDisplay(in: searchContainer.bounds, to: repLiveTxt)
        let scLiveTxt = try verticalSpan2x(
            in: repLiveTxt, xMinPt: fieldXStart, xMaxPt: fieldXEnd, yPadPt: 3, bgPt: gutterBgPt, threshold: 35)
        #expect(abs(scIcon.midY - scLiveTxt.midY) <= 1.5)
    }

    @MainActor
    @Test("TerminalSessionTabBarView and TerminalCompletionPopupView preserve Retina 2x optical alignment")
    func terminalTabBarAndCompletionPopupOpticalAlignment2x() throws {
        func renderComposite2x(_ root: NSView, bgColor: NSColor) throws -> NSBitmapImageRep {
            let size = root.bounds.size
            let pw = max(2, Int(ceil(size.width * 2)))
            let ph = max(2, Int(ceil(size.height * 2)))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = size

            func drawNode(_ view: NSView, in cg: CGContext, parentFlipped: Bool, parentH: CGFloat) {
                guard !view.isHidden, view.bounds.width > 0, view.bounds.height > 0 else { return }
                cg.saveGState()
                let f = view.frame
                let topY = parentFlipped ? f.origin.y : (parentH - f.maxY)
                cg.translateBy(x: f.origin.x, y: topY)

                cg.saveGState()
                if !view.isFlipped {
                    cg.translateBy(x: 0, y: f.height)
                    cg.scaleBy(x: 1, y: -1)
                }
                let prevCtx = NSGraphicsContext.current
                NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: view.isFlipped)
                view.draw(view.bounds)
                NSGraphicsContext.current = prevCtx
                cg.restoreGState()

                for sub in view.subviews {
                    drawNode(sub, in: cg, parentFlipped: view.isFlipped, parentH: view.bounds.height)
                }
                cg.restoreGState()
            }

            NSGraphicsContext.saveGraphicsState()
            let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
            let cg = ctx.cgContext
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            bgColor.setFill()
            root.bounds.fill()
            for sub in root.subviews {
                drawNode(sub, in: cg, parentFlipped: root.isFlipped, parentH: root.bounds.height)
            }
            NSGraphicsContext.restoreGraphicsState()
            return rep
        }

        func span2x(in rep: NSBitmapImageRep, xMinPt: CGFloat, xMaxPt: CGFloat, yMinPt: CGFloat, yMaxPt: CGFloat, bgPt: NSPoint) throws -> (
            minY: Double, maxY: Double, midY: Double
        ) {
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bx = min(rep.pixelsWide - 1, max(0, Int(round(bgPt.x * 2))))
            let by = min(rep.pixelsHigh - 1, max(0, Int(round(bgPt.y * 2))))
            let bgOff = by * bpr + bx * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xLo = max(0, Int(floor(xMinPt * 2)))
            let xHi = min(rep.pixelsWide - 1, Int(ceil(xMaxPt * 2)))
            let yLo = max(0, Int(floor(yMinPt * 2)))
            let yHi = min(rep.pixelsHigh - 1, Int(ceil(yMaxPt * 2)))
            var lo = Int.max
            var hi = Int.min
            for x in xLo...xHi {
                for y in yLo...yHi {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 90 && data[off + 3] > 60 {
                        lo = min(lo, y)
                        hi = max(hi, y)
                    }
                }
            }
            #expect(lo <= hi)
            return (Double(lo), Double(hi), Double(lo + hi) / 2.0)
        }

        // 1. TerminalSessionTabBarView @2x (340pt 窄宽度：本地标签 + SSH 标签 + 新增按钮)
        let tabBar = TerminalSessionTabBarView(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        let id1 = UUID()
        let id2 = UUID()
        tabBar.updateSessions(
            [
                TerminalSessionTabItem(id: id1, title: "Gotoo", symbolName: "terminal", isRunning: true, isRemote: false),
                TerminalSessionTabItem(id: id2, title: "prod-gpu", symbolName: "bolt.horizontal.circle", isRunning: true, isRemote: true),
            ], activeID: id1)
        tabBar.layoutSubtreeIfNeeded()
        #expect(tabBar.subviews.allSatisfy { $0.frame.maxX <= 340.5 })

        let theme = AppState.shared.resolvedTheme
        let tabRep = try renderComposite2x(tabBar, bgColor: theme.surfaceBackground)
        // 验证 "+" 按钮图标与第一枚标签处于同一水平光学中线 (<= 1.5px)
        let firstChip = try #require(tabBar.subviews.first { $0.frame.width > 40 && $0.frame.height >= 18 })
        let addBtn = try #require(tabBar.subviews.compactMap { $0 as? IconToolButton }.first)
        let chipContent = try span2x(
            in: tabRep,
            xMinPt: firstChip.frame.minX + 10,
            xMaxPt: firstChip.frame.maxX - 20,
            yMinPt: 6,
            yMaxPt: 20,
            bgPt: NSPoint(x: firstChip.frame.minX + 4, y: 13)
        )
        let addIcon = try span2x(
            in: tabRep,
            xMinPt: addBtn.frame.minX + 2,
            xMaxPt: addBtn.frame.maxX - 2,
            yMinPt: 5,
            yMaxPt: 21,
            bgPt: NSPoint(x: addBtn.frame.minX - 2, y: 13)
        )
        #expect(abs(chipContent.midY - addIcon.midY) <= 1.5)

        // 2. TerminalCompletionPopupView (.inlineSuggestions) @2x 光学居中与底栏提示文本渲染
        let popup = TerminalCompletionPopupView(frame: NSRect(x: 0, y: 0, width: 340, height: 120))
        let suggestion = TerminalCommandSuggestion(
            command: "swift test --filter TerminalEnhancedTests",
            ghostSuffix: "test --filter TerminalEnhancedTests",
            score: 120,
            count: 8,
            lastUsedAt: Date(),
            scopeMatched: true,
            source: .gotoo,
            matchedRanges: []
        )
        popup.configure(mode: .inlineSuggestions, suggestions: [suggestion], selectedIndex: 0)
        popup.frame = NSRect(x: 0, y: 0, width: 340, height: popup.preferredHeight())
        popup.layoutSubtreeIfNeeded()
        let popRep = try renderComposite2x(popup, bgColor: theme.surfaceRaised)
        // 首行（y 3..27）左侧图标与命令文字的垂直光学中线对齐 <= 1.0px
        let rowIcon = try span2x(in: popRep, xMinPt: 8, xMaxPt: 24, yMinPt: 5, yMaxPt: 25, bgPt: NSPoint(x: 2, y: 2))
        let rowText = try span2x(in: popRep, xMinPt: 26, xMaxPt: 260, yMinPt: 5, yMaxPt: 25, bgPt: NSPoint(x: 2, y: 2))
        #expect(abs(rowIcon.midY - rowText.midY) <= 1.0)
    }

    @MainActor
    @Test("TerminalCompletionPopupView historySearch, SSHQuickConnectWindowController form rows, and terminal dynamic tooltips preserve Retina 2x alignment")
    func terminalHistorySearchQuickConnectAndTooltipsRetina2x() throws {
        func makeExact2xRep(for view: NSView) throws -> NSBitmapImageRep {
            let size = view.bounds.size
            let pw = max(2, Int(ceil(size.width * 2)))
            let ph = max(2, Int(ceil(size.height * 2)))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = size
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }

        func span2x(in rep: NSBitmapImageRep, xMinPt: CGFloat, xMaxPt: CGFloat, yMinPt: CGFloat, yMaxPt: CGFloat, bgPt: NSPoint) throws -> (
            minX: Double, maxX: Double, minY: Double, maxY: Double, midY: Double
        ) {
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bx = min(rep.pixelsWide - 1, max(0, Int(round(bgPt.x * 2))))
            let by = min(rep.pixelsHigh - 1, max(0, Int(round(bgPt.y * 2))))
            let bgOff = by * bpr + bx * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xLo = max(0, Int(floor(xMinPt * 2)))
            let xHi = min(rep.pixelsWide - 1, Int(ceil(xMaxPt * 2)))
            let yLo = max(0, Int(floor(yMinPt * 2)))
            let yHi = min(rep.pixelsHigh - 1, Int(ceil(yMaxPt * 2)))
            var loX = Int.max
            var hiX = Int.min
            var loY = Int.max
            var hiY = Int.min
            for x in xLo...xHi {
                for y in yLo...yHi {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 80 && data[off + 3] > 60 {
                        loX = min(loX, x)
                        hiX = max(hiX, x)
                        loY = min(loY, y)
                        hiY = max(hiY, y)
                    }
                }
            }
            #expect(loY <= hiY)
            return (Double(loX), Double(hiX), Double(loY), Double(hiY), Double(loY + hiY) / 2.0)
        }

        // 1. TerminalCompletionPopupView (.historySearch) @2x: searchField + scopeButton row alignment & result row icon/text alignment
        let popup = TerminalCompletionPopupView(frame: NSRect(x: 0, y: 0, width: 340, height: 140))
        let historySuggestion = TerminalCommandSuggestion(
            command: "swift test --filter TerminalEnhancedTests",
            ghostSuffix: "",
            score: 140,
            count: 8,
            lastUsedAt: Date(),
            scopeMatched: true,
            source: .gotoo,
            matchedRanges: []
        )
        popup.configure(
            mode: .historySearch,
            suggestions: [historySuggestion],
            selectedIndex: 0,
            limitToCurrentScope: true,
            scopeLabel: "Gotoo"
        )
        popup.searchField.stringValue = "swift"
        popup.frame = NSRect(x: 0, y: 0, width: 340, height: popup.preferredHeight())

        let popHost = BackgroundView(frame: popup.bounds)
        popHost.backgroundColor = AppState.shared.resolvedTheme.surfaceRaised
        popHost.addSubview(popup)
        let popWin = NSWindow(contentRect: popHost.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        popWin.contentView = popHost
        popHost.layoutSubtreeIfNeeded()
        popup.layoutSubtreeIfNeeded()

        let popRep = try makeExact2xRep(for: popHost)
        let sfFrame = popup.convert(popup.searchField.bounds, from: popup.searchField)
        let sbFrame = popup.convert(popup.scopeButton.bounds, from: popup.scopeButton)

        // Header row must sit at the top of popup (y < 38pt) and search icon / text / scope button share horizontal optical midline <= 1.0px (0.5pt)
        #expect(sfFrame.minY < 20)
        #expect(sbFrame.minY < 20)
        let sfIcon = try span2x(
            in: popRep,
            xMinPt: sfFrame.minX + 7,
            xMaxPt: sfFrame.minX + 24,
            yMinPt: sfFrame.minY + 4,
            yMaxPt: sfFrame.maxY - 4,
            bgPt: NSPoint(x: sfFrame.minX + 4, y: sfFrame.midY)
        )
        let sfText = try span2x(
            in: popRep,
            xMinPt: sfFrame.minX + 27,
            xMaxPt: sfFrame.maxX - 28,
            yMinPt: sfFrame.minY + 4,
            yMaxPt: sfFrame.maxY - 4,
            bgPt: NSPoint(x: sfFrame.minX + 26, y: sfFrame.midY)
        )
        let sbText = try span2x(
            in: popRep,
            xMinPt: sbFrame.minX + 4,
            xMaxPt: sbFrame.maxX - 4,
            yMinPt: sbFrame.minY + 4,
            yMaxPt: sbFrame.maxY - 4,
            bgPt: NSPoint(x: sbFrame.minX + 3, y: sbFrame.midY)
        )
        #expect(abs(sfIcon.midY - sfText.midY) <= 1.0)
        #expect(abs(sfText.midY - sbText.midY) <= 1.0)

        // Scope button horizontal symmetry <= 2px
        let sbLeftMargin = sbText.minX - Double(sbFrame.minX * 2)
        let sbRightMargin = Double(sbFrame.maxX * 2 - 1) - sbText.maxX
        #expect(abs(sbLeftMargin - sbRightMargin) <= 2.0)

        // History result row (header 38pt + 3pt top pad .. +24pt): icon vs command text <= 0.5px
        let rowIcon = try span2x(
            in: popRep,
            xMinPt: 8,
            xMaxPt: 25,
            yMinPt: 43,
            yMaxPt: 63,
            bgPt: NSPoint(x: 6, y: 53)
        )
        let rowText = try span2x(
            in: popRep,
            xMinPt: 27,
            xMaxPt: 250,
            yMinPt: 43,
            yMaxPt: 63,
            bgPt: NSPoint(x: 6, y: 53)
        )
        #expect(abs(rowIcon.midY - rowText.midY) <= 0.5)

        // 2. SSHQuickConnectWindowController @2x: form row labels vs GotooCapsuleTextField text <= 1.0px & button shortcut tooltips
        let wc = SSHQuickConnectWindowController()
        defer { wc.window?.orderOut(nil) }
        wc.targetField.stringValue = "ProdH0"
        wc.portField.stringValue = "2222"
        wc.jumpField.stringValue = "GateH0"
        wc.remotePathField.stringValue = "PathH0"

        let qcContent = try #require(wc.window?.contentView)
        qcContent.layoutSubtreeIfNeeded()
        let qcRep = try makeExact2xRep(for: qcContent)
        let qcH = qcContent.bounds.height

        for (label, control) in wc.formRowViews where control is GotooCapsuleTextField {
            let lblTop = qcH - label.frame.maxY
            let lblBot = qcH - label.frame.minY
            let ctlTop = qcH - control.frame.maxY
            let ctlBot = qcH - control.frame.minY

            let lblSpan = try span2x(
                in: qcRep,
                xMinPt: label.frame.minX + 2,
                xMaxPt: label.frame.maxX - 2,
                yMinPt: lblTop + 4,
                yMaxPt: lblBot - 4,
                bgPt: NSPoint(x: label.frame.minX + 1, y: (lblTop + lblBot) / 2)
            )
            let ctlSpan = try span2x(
                in: qcRep,
                xMinPt: control.frame.minX + 8,
                xMaxPt: control.frame.maxX - 8,
                yMinPt: ctlTop + 4,
                yMaxPt: ctlBot - 4,
                bgPt: NSPoint(x: control.frame.maxX - 5, y: (ctlTop + ctlBot) / 2)
            )
            #expect(abs(lblSpan.midY - ctlSpan.midY) <= 1.0)
        }

        #expect((wc.cancelBtn.toolTip ?? "").contains("Esc"))
        #expect((wc.extBtn.toolTip ?? "").isEmpty == false)
        #expect((wc.embBtn.toolTip ?? "").contains("↵"))

        // 3. Dynamic ShortcutRegistry bindings propagate to TerminalSessionTabBarView & EmbeddedTerminalPanelView tooltips and menus
        let state = AppState.shared
        let origShortcuts = state.settings.customShortcuts
        defer {
            state.updateSettings { $0.customShortcuts = origShortcuts }
        }
        state.setShortcut(KeyBinding(key: "n", modifiers: [.control, .option]), for: .newTerminalSession)
        state.setShortcut(KeyBinding(key: "w", modifiers: [.control, .option]), for: .closeTerminalSession)
        state.setShortcut(KeyBinding(key: "s", modifiers: [.control, .option]), for: .sshQuickConnect)

        let tabBar = TerminalSessionTabBarView(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        let id1 = UUID()
        let id2 = UUID()
        tabBar.updateSessions(
            [
                TerminalSessionTabItem(id: id1, title: "Gotoo", symbolName: "terminal", isRunning: true, isRemote: false, tooltipDetail: "/tmp/Gotoo"),
                TerminalSessionTabItem(
                    id: id2, title: "prod-gpu", symbolName: "network", isRunning: true, isRemote: true, tooltipDetail: "prod-gpu · /srv/app"),
            ], activeID: id1)
        tabBar.refreshShortcutTooltips()
        tabBar.layoutSubtreeIfNeeded()

        let addBtn = try #require(tabBar.subviews.compactMap { $0 as? IconToolButton }.first)
        #expect((addBtn.toolTip ?? "").contains("⌃⌥N"))

        let chipViews = tabBar.subviews.filter { !($0 is IconToolButton) && !($0 is HairlineView) && $0.frame.width > 30 }
        #expect(chipViews.count == 2)
        #expect(chipViews.allSatisfy { ($0.toolTip ?? "").contains("⌃⌥W") })
        #expect((chipViews[0].toolTip ?? "").contains("/tmp/Gotoo"))
        #expect((chipViews[1].toolTip ?? "").contains("/srv/app"))

        let dummyEvent = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            ))
        let chipMenu = try #require(chipViews[0].menu(for: dummyEvent))
        let newTabTitle = GotooL10n.text("terminal.tabBar.newTab", defaultValue: "New Terminal Tab")
        let newTabMenuItem = try #require(chipMenu.items.first { $0.title == newTabTitle })
        #expect(newTabMenuItem.keyEquivalent == "n")
        #expect(newTabMenuItem.keyEquivalentModifierMask == [.control, .option])
        let closeTabTitle = GotooL10n.text("terminal.tabBar.closeTab", defaultValue: "Close Tab")
        let closeTabMenuItem = try #require(chipMenu.items.first { $0.title == closeTabTitle })
        #expect(closeTabMenuItem.keyEquivalent == "w")
        #expect(closeTabMenuItem.keyEquivalentModifierMask == [.control, .option])

        let panel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 380, height: 520))
        defer { panel.terminateSession() }
        panel.refreshShortcutTooltips()

        func allPillButtons(in root: NSView) -> [GotooPillButton] {
            var out: [GotooPillButton] = []
            if let btn = root as? GotooPillButton { out.append(btn) }
            for sub in root.subviews { out.append(contentsOf: allPillButtons(in: sub)) }
            return out
        }
        let expectedNewHint = GotooL10n.format("terminal.connector.hintNew", defaultValue: "New %@", "⌃⌥N")
        let shellBadge = try #require(allPillButtons(in: panel).first { ($0.toolTip ?? "").contains(expectedNewHint) })
        #expect((shellBadge.toolTip ?? "").contains("⌃⌥N"))
        #expect((shellBadge.toolTip ?? "").contains("⌃⌥S"))

        let canvasMenu = try #require(panel.canvasView.menu(for: dummyEvent))
        let canvasCloseItem = try #require(
            canvasMenu.items.first { $0.title == GotooL10n.text("terminal.menu.closeTab", defaultValue: "Close Terminal Tab") }
        )
        #expect(canvasCloseItem.keyEquivalent == "w")
        #expect(canvasCloseItem.keyEquivalentModifierMask == [.control, .option])
    }

    @MainActor
    @Test("Rex-style Preferences SF Symbol sidebar cells, search field, and service hub card preserve Retina 2x optical centering")
    func preferencesRexSidebarRetina2xOpticalAlignment() throws {
        func makeExact2xRep(for view: NSView) throws -> NSBitmapImageRep {
            let size = view.bounds.size
            let pw = max(2, Int(ceil(size.width * 2)))
            let ph = max(2, Int(ceil(size.height * 2)))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = size
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }

        func span2x(
            in rep: NSBitmapImageRep,
            xMinPt: CGFloat,
            xMaxPt: CGFloat,
            yMinPt: CGFloat,
            yMaxPt: CGFloat,
            bgPt: NSPoint,
            threshold: Int = 60
        ) throws -> (minX: Double, maxX: Double, minY: Double, maxY: Double, midY: Double) {
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bx = min(rep.pixelsWide - 1, max(0, Int(round(bgPt.x * 2))))
            let by = min(rep.pixelsHigh - 1, max(0, Int(round(bgPt.y * 2))))
            let bgOff = by * bpr + bx * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xLo = max(0, Int(floor(xMinPt * 2)))
            let xHi = min(rep.pixelsWide - 1, Int(ceil(xMaxPt * 2)))
            let yLo = max(0, Int(floor(yMinPt * 2)))
            let yHi = min(rep.pixelsHigh - 1, Int(ceil(yMaxPt * 2)))
            var loX = Int.max
            var hiX = Int.min
            var loY = Int.max
            var hiY = Int.min
            for x in xLo...xHi {
                for y in yLo...yHi {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > threshold && data[off + 3] > 60 {
                        loX = min(loX, x)
                        hiX = max(hiX, x)
                        loY = min(loY, y)
                        hiY = max(hiY, y)
                    }
                }
            }
            #expect(loY <= hiY)
            return (Double(loX), Double(hiX), Double(loY), Double(hiY), Double(loY + hiY) / 2.0)
        }

        func findViews<T: NSView>(in root: NSView, as type: T.Type = T.self) -> [T] {
            var out: [T] = []
            if let m = root as? T { out.append(m) }
            for sub in root.subviews { out.append(contentsOf: findViews(in: sub, as: type)) }
            return out
        }

        // Verify all 9 Settings page descriptors resolve valid SF Symbols
        for page in PreferencesPageID.allCases {
            #expect(
                NSImage(systemSymbolName: page.symbolName, accessibilityDescription: nil) != nil,
                "Invalid SF Symbol '\(page.symbolName)' for PreferencesPageID.\(page.rawValue)"
            )
        }

        let state = AppState.shared
        let origPreset = state.settings.themePreset
        let origAppearance = state.settings.appearanceMode
        defer {
            state.applyTheme(preset: origPreset, appearance: origAppearance)
        }

        for mode: AppearanceMode in [.light, .dark] {
            state.applyTheme(preset: .nordic, appearance: mode)
            let prefs = PreferencesWindowController(restoreLastCategory: false)
            defer { prefs.close() }
            prefs.showPage(.general)
            prefs.settingsSearchFieldForTesting.stringValue = GotooL10n.text("prefs.page.terminal.title", defaultValue: "Terminal")

            let content = try #require(prefs.window?.contentView)
            content.layoutSubtreeIfNeeded()
            let contentH = content.bounds.height
            let rep = try makeExact2xRep(for: content)

            // 1. Top search field: magnifier icon vs text ink midline <= 1.0px (0.5pt)
            let sf = prefs.settingsSearchFieldForTesting
            let sfRect = sf.convert(sf.bounds, to: content)
            let sfTop = contentH - sfRect.maxY
            let sfBot = contentH - sfRect.minY
            let sfIcon = try span2x(
                in: rep,
                xMinPt: sfRect.minX + 7,
                xMaxPt: sfRect.minX + 24,
                yMinPt: sfTop + 4,
                yMaxPt: sfBot - 4,
                bgPt: NSPoint(x: sfRect.minX + 4, y: (sfTop + sfBot) / 2),
                threshold: 45
            )
            let sfText = try span2x(
                in: rep,
                xMinPt: sfRect.minX + 26,
                xMaxPt: sfRect.maxX - 26,
                yMinPt: sfTop + 4,
                yMaxPt: sfBot - 4,
                bgPt: NSPoint(x: sfRect.minX + 25, y: (sfTop + sfBot) / 2),
                threshold: 45
            )
            let sfDelta = abs(sfIcon.midY - sfText.midY)
            #expect(sfDelta <= 1.0)

            // 2. Service status card: SF Symbol icon + status indicator + title/status text render cleanly inside bounds
            let card = prefs.serviceStatusCardForTesting
            let cardRect = card.convert(card.bounds, to: content)
            #expect(cardRect.minX >= 0 && cardRect.maxY <= contentH)
            let cardTop = contentH - cardRect.maxY
            let cardBot = contentH - cardRect.minY

            let cardIcon = card.iconView
            let cardIconRect = cardIcon.convert(cardIcon.bounds, to: content)
            let cardIconTop = contentH - cardIconRect.maxY
            let cardIconBot = contentH - cardIconRect.minY
            #expect(cardIconRect.minX >= cardRect.minX && cardIconRect.maxX <= cardRect.maxX)
            #expect(cardIconRect.minY >= cardRect.minY && cardIconRect.maxY <= cardRect.maxY)
            let cardIconSpan = try span2x(
                in: rep,
                xMinPt: cardIconRect.minX,
                xMaxPt: cardIconRect.maxX,
                yMinPt: cardIconTop + 4,
                yMaxPt: cardIconBot - 4,
                bgPt: NSPoint(x: cardRect.minX + 2, y: cardTop + 4),
                threshold: 30
            )
            #expect(cardIconSpan.maxX > cardIconSpan.minX)
            #expect(cardIconSpan.maxY > cardIconSpan.minY)
            #expect(cardIconSpan.minX >= Double(cardIconRect.minX * 2) && cardIconSpan.maxX <= Double(cardIconRect.maxX * 2))
            #expect(cardIconSpan.minY >= Double(cardTop * 2) && cardIconSpan.maxY <= Double(cardBot * 2))

            let statusDot = card.statusIndicatorView
            let statusDotRect = statusDot.convert(statusDot.bounds, to: content)
            let statusDotTop = contentH - statusDotRect.maxY
            let statusDotBot = contentH - statusDotRect.minY
            let statusDotSpan = try span2x(
                in: rep,
                xMinPt: statusDotRect.minX,
                xMaxPt: statusDotRect.maxX,
                yMinPt: statusDotTop + 1,
                yMaxPt: statusDotBot - 1,
                bgPt: NSPoint(x: cardRect.minX + 2, y: cardTop + 4),
                threshold: 30
            )
            #expect(statusDotSpan.maxX > statusDotSpan.minX)
            #expect(statusDotSpan.maxY > statusDotSpan.minY)

            let cardLabels: [NSTextField] = findViews(in: card)
            #expect(cardLabels.count == 2)
            var statusLblMidY: Double?
            for lbl in cardLabels {
                let lblRect = lbl.convert(lbl.bounds, to: content)
                let lblTop = contentH - lblRect.maxY
                let lblBot = contentH - lblRect.minY
                #expect(lblRect.minX >= cardRect.minX && lblRect.maxX <= cardRect.maxX)
                #expect(lblRect.minY >= cardRect.minY && lblRect.maxY <= cardRect.maxY)
                let lblSpan = try span2x(
                    in: rep,
                    xMinPt: lblRect.minX,
                    xMaxPt: lblRect.maxX - 2,
                    yMinPt: lblTop + 1,
                    yMaxPt: lblBot - 1,
                    bgPt: NSPoint(x: cardRect.minX + 2, y: cardTop + 4),
                    threshold: 30
                )
                #expect(lblSpan.maxX > lblSpan.minX)
                #expect(lblSpan.maxY > lblSpan.minY)
                #expect(lblSpan.minY >= Double(cardTop * 2) && lblSpan.maxY <= Double(cardBot * 2))
                if lbl.stringValue == card.statusSummaryText {
                    statusLblMidY = lblSpan.midY
                }
            }
            let statusMidY = try #require(statusLblMidY)
            #expect(abs(statusDotSpan.midY - statusMidY) <= 1.0)

            // 3. Sidebar SF Symbol cells: GotooCenteredSymbolView ink center vs title text ink center <= 0.5px (0.25pt)
            let sidebarTable = prefs.sidebarTableForTesting
            let sidebarSymbols: [GotooCenteredSymbolView] = findViews(in: sidebarTable)
            #expect(sidebarSymbols.count >= 8)
            var checkedCells = 0
            for sym in sidebarSymbols {
                guard let cell = sym.superview else { continue }
                guard let titleLbl = cell.subviews.compactMap({ $0 as? NSTextField }).first else { continue }
                let symRect = sym.convert(sym.bounds, to: content)
                let lblRect = titleLbl.convert(titleLbl.bounds, to: content)
                guard symRect.minY >= 0 && symRect.maxY <= contentH else { continue }
                let symTop = contentH - symRect.maxY
                let symBot = contentH - symRect.minY
                let lblTop = contentH - lblRect.maxY
                let lblBot = contentH - lblRect.minY

                let symInkSpan = try span2x(
                    in: rep,
                    xMinPt: symRect.minX,
                    xMaxPt: symRect.maxX,
                    yMinPt: symTop + 4,
                    yMaxPt: symBot - 4,
                    bgPt: NSPoint(x: max(1, symRect.minX - 3), y: (symTop + symBot) / 2),
                    threshold: 30
                )
                let lblInkSpan = try span2x(
                    in: rep,
                    xMinPt: lblRect.minX + 1,
                    xMaxPt: lblRect.maxX - 4,
                    yMinPt: lblTop + 4,
                    yMaxPt: lblBot - 4,
                    bgPt: NSPoint(x: max(1, lblRect.minX - 2), y: (lblTop + lblBot) / 2),
                    threshold: 35
                )
                let delta = abs(symInkSpan.midY - lblInkSpan.midY)
                #expect(
                    delta <= 0.5,
                    "Sidebar SF Symbol '\(sym.symbolName)' (\(mode)) midY=\(symInkSpan.midY) vs title '\(titleLbl.stringValue)' midY=\(lblInkSpan.midY), delta=\(delta)px"
                )
                checkedCells += 1
            }
            #expect(checkedCells >= 8)

            // 4. Verify search hit cells render crisp SF Symbols inside bounds
            prefs.applySettingsSearchForTesting(GotooL10n.text("prefs.page.terminal.title", defaultValue: "Terminal"))
            content.layoutSubtreeIfNeeded()
            let searchRep = try makeExact2xRep(for: content)
            let searchSymbols: [GotooCenteredSymbolView] = findViews(in: sidebarTable)
            #expect(!searchSymbols.isEmpty)
            for sym in searchSymbols.prefix(4) {
                let symRect = sym.convert(sym.bounds, to: content)
                guard symRect.minY >= 0 && symRect.maxY <= contentH else { continue }
                let symTop = contentH - symRect.maxY
                let symBot = contentH - symRect.minY
                let symSpan = try span2x(
                    in: searchRep,
                    xMinPt: symRect.minX,
                    xMaxPt: symRect.maxX,
                    yMinPt: symTop + 4,
                    yMaxPt: symBot - 4,
                    bgPt: NSPoint(x: max(1, symRect.minX - 3), y: (symTop + symBot) / 2),
                    threshold: 30
                )
                #expect(symSpan.maxX > symSpan.minX && symSpan.maxY > symSpan.minY)
            }
            prefs.applySettingsSearchForTesting("")

            // 5. Verify PrefsServiceStatusCard selected & unhealthy state symbols
            prefs.showPage(.serviceHub)
            #expect(card.isSelected == true)
            card.isServiceHealthy = false
            #expect(card.statusIndicatorView.symbolName == "exclamationmark.circle.fill")
            content.layoutSubtreeIfNeeded()
            let unhealthyRep = try makeExact2xRep(for: content)
            let unhealthySpan = try span2x(
                in: unhealthyRep,
                xMinPt: cardIconRect.minX,
                xMaxPt: cardIconRect.maxX,
                yMinPt: cardIconTop + 4,
                yMaxPt: cardIconBot - 4,
                bgPt: NSPoint(x: cardRect.minX + 2, y: cardTop + 4),
                threshold: 30
            )
            #expect(unhealthySpan.maxX > unhealthySpan.minX && unhealthySpan.maxY > unhealthySpan.minY)
        }
    }

    @MainActor
    @Test("GotooCapsuleTextField focused before layout stays optically centered at Retina 2x")
    func focusedCapsuleTextFieldBeforeLayoutRetina2xOpticalCentering() throws {
        let state = AppState.shared
        let orig = state.settings
        defer { state.replaceSettings(orig) }
        state.applyTheme(preset: .classic, appearance: .light)
        let customUI = SystemFontCatalog.isFamilyInstalled("PingFang SC") ? "PingFang SC" : "Helvetica Neue"
        state.applyUIFontFamily(customUI)

        func makeExact2xRep(for view: NSView) throws -> NSBitmapImageRep {
            let size = view.bounds.size
            let pw = max(2, Int(ceil(size.width * 2)))
            let ph = max(2, Int(ceil(size.height * 2)))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = size
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }

        func span2x(in rep: NSBitmapImageRep, xMinPt: CGFloat, xMaxPt: CGFloat, yMinPt: CGFloat, yMaxPt: CGFloat, bgPt: NSPoint, threshold: Int = 24) throws
            -> (minY: Double, maxY: Double, midY: Double)
        {
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bx = min(rep.pixelsWide - 1, max(0, Int(round(bgPt.x * 2))))
            let by = min(rep.pixelsHigh - 1, max(0, Int(round(bgPt.y * 2))))
            let bgOff = by * bpr + bx * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xLo = max(0, Int(floor(xMinPt * 2)))
            let xHi = min(rep.pixelsWide - 1, Int(ceil(xMaxPt * 2)))
            let yLo = max(0, Int(floor(yMinPt * 2)))
            let yHi = min(rep.pixelsHigh - 1, Int(ceil(yMaxPt * 2)))
            var loY = Int.max
            var hiY = Int.min
            for x in xLo...xHi {
                for y in yLo...yHi {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > threshold && data[off + 3] > 50 {
                        loY = min(loY, y)
                        hiY = max(hiY, y)
                    }
                }
            }
            #expect(loY <= hiY)
            return (Double(loY), Double(hiY), Double(loY + hiY) / 2.0)
        }

        // Baseline unfocused placeholder & text
        let baseHost = BackgroundView(frame: NSRect(x: 0, y: 0, width: 320, height: 60))
        baseHost.backgroundColor = .white
        let baseField = GotooCapsuleTextField(frame: NSRect(x: 16, y: 16, width: 288, height: 28))
        baseField.font = DesignTokens.fontSmall(12)
        baseField.placeholderString = "Hg测试输入"
        baseHost.addSubview(baseField)
        let baseWin = NSWindow(contentRect: baseHost.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        baseWin.appearance = AppState.shared.resolvedTheme.appearance
        baseWin.contentView = baseHost
        baseHost.layoutSubtreeIfNeeded()

        let basePhRep = try makeExact2xRep(for: baseField)
        let basePhSpan = try span2x(in: basePhRep, xMinPt: 11, xMaxPt: 180, yMinPt: 4, yMaxPt: 24, bgPt: NSPoint(x: 240, y: 14), threshold: 18)

        baseField.stringValue = "Hg测试输入"
        baseHost.layoutSubtreeIfNeeded()
        let baseTxtRep = try makeExact2xRep(for: baseField)
        let baseTxtSpan = try span2x(in: baseTxtRep, xMinPt: 11, xMaxPt: 180, yMinPt: 4, yMaxPt: 24, bgPt: NSPoint(x: 240, y: 14), threshold: 40)

        // Focus AFTER frame sizing & layout (normal interaction baseline)
        let afterHost = BackgroundView(frame: NSRect(x: 0, y: 0, width: 320, height: 60))
        afterHost.backgroundColor = .white
        let afterField = GotooCapsuleTextField(frame: NSRect(x: 16, y: 16, width: 288, height: 28))
        afterField.font = DesignTokens.fontSmall(12)
        afterField.stringValue = "Hg测试输入"
        afterHost.addSubview(afterField)
        let afterWin = NSWindow(contentRect: afterHost.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        afterWin.appearance = AppState.shared.resolvedTheme.appearance
        afterWin.contentView = afterHost
        afterHost.layoutSubtreeIfNeeded()
        afterWin.makeFirstResponder(afterField.textField)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        if let ed = afterField.textField.currentEditor() as? NSTextView {
            ed.selectedRange = NSRange(location: ed.string.count, length: 0)
        }
        afterHost.layoutSubtreeIfNeeded()
        let afterRep = try makeExact2xRep(for: afterField)
        let afterSpan = try span2x(in: afterRep, xMinPt: 11, xMaxPt: 180, yMinPt: 4, yMaxPt: 24, bgPt: NSPoint(x: 240, y: 14), threshold: 40)

        // Focus BEFORE frame sizing & layout (reproduces auto-focus P0 top-hug regression)
        let phHost = BackgroundView(frame: NSRect(x: 0, y: 0, width: 320, height: 60))
        phHost.backgroundColor = .white
        let phField = GotooCapsuleTextField(frame: .zero)
        phField.font = DesignTokens.fontSmall(12)
        phField.placeholderString = "Hg测试输入"
        phHost.addSubview(phField)
        let phWin = NSWindow(contentRect: phHost.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        phWin.appearance = AppState.shared.resolvedTheme.appearance
        phWin.contentView = phHost
        phWin.makeFirstResponder(phField.textField)
        phField.frame = NSRect(x: 16, y: 16, width: 288, height: 28)
        phHost.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        phHost.layoutSubtreeIfNeeded()
        let focusedPhRep = try makeExact2xRep(for: phField)
        let focusedPhSpan = try span2x(in: focusedPhRep, xMinPt: 11, xMaxPt: 180, yMinPt: 4, yMaxPt: 24, bgPt: NSPoint(x: 240, y: 14), threshold: 18)
        #expect(
            abs(focusedPhSpan.midY - basePhSpan.midY) <= 1.0,
            "Focused empty placeholder midY=\(focusedPhSpan.midY) vs baseline=\(basePhSpan.midY) | afterSpan=\(afterSpan.midY)")

        // Prepopulated text focused/selected BEFORE layout
        let txtHost = BackgroundView(frame: NSRect(x: 0, y: 0, width: 320, height: 60))
        txtHost.backgroundColor = .white
        let txtField = GotooCapsuleTextField(frame: .zero)
        txtField.font = DesignTokens.fontSmall(12)
        txtField.stringValue = "Hg测试输入"
        txtHost.addSubview(txtField)
        let txtWin = NSWindow(contentRect: txtHost.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        txtWin.appearance = AppState.shared.resolvedTheme.appearance
        txtWin.contentView = txtHost
        txtWin.makeFirstResponder(txtField.textField)
        txtField.frame = NSRect(x: 16, y: 16, width: 288, height: 28)
        txtHost.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        txtHost.layoutSubtreeIfNeeded()
        if let editor = txtField.textField.currentEditor() as? NSTextView,
            let clip = editor.superview as? NSClipView
        {
            #expect(clip.frame.origin.y > 0.5, "Field editor clipView hugged top edge: y=\(clip.frame.origin.y)")
        }
        let focusedSelRep = try makeExact2xRep(for: txtField)
        let focusedSelSpan = try span2x(in: focusedSelRep, xMinPt: 11, xMaxPt: 180, yMinPt: 4, yMaxPt: 24, bgPt: NSPoint(x: 240, y: 14), threshold: 35)
        #expect(
            abs(focusedSelSpan.midY - baseTxtSpan.midY) <= 2.0, "Focused selected text midY=\(focusedSelSpan.midY) drifted from baseline=\(baseTxtSpan.midY)")

        if let editor = txtField.textField.currentEditor() as? NSTextView {
            editor.selectedRange = NSRange(location: editor.string.count, length: 0)
            txtHost.layoutSubtreeIfNeeded()
            let focusedGlyphRep = try makeExact2xRep(for: txtField)
            let focusedGlyphSpan = try span2x(in: focusedGlyphRep, xMinPt: 11, xMaxPt: 180, yMinPt: 4, yMaxPt: 24, bgPt: NSPoint(x: 240, y: 14), threshold: 40)
            #expect(
                abs(focusedGlyphSpan.midY - baseTxtSpan.midY) <= 1.0,
                "Focused live glyph midY=\(focusedGlyphSpan.midY) vs baseline=\(baseTxtSpan.midY) | afterSpan=\(afterSpan.midY)")
        }
    }

    @MainActor
    @Test("SidebarView expanded search maintains @2x optical centering across focus, typing, resize, and serif CJK fonts")
    func sidebarExpandedSearchRetina2xOpticalCentering() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer {
            state.replaceSettings(origSettings)
        }

        func makeExact2xRep(for view: NSView) throws -> NSBitmapImageRep {
            let size = view.bounds.size
            let pw = max(2, Int(ceil(size.width * 2)))
            let ph = max(2, Int(ceil(size.height * 2)))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = size
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }

        func inkSpan2x(
            in rep: NSBitmapImageRep,
            xMinPt: CGFloat,
            xMaxPt: CGFloat,
            yMinPt: CGFloat,
            yMaxPt: CGFloat,
            bgPt: NSPoint,
            threshold: Int = 20
        ) throws -> (minY: Double, maxY: Double, midY: Double) {
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bx = min(rep.pixelsWide - 1, max(0, Int(round(bgPt.x * 2))))
            let by = min(rep.pixelsHigh - 1, max(0, Int(round(bgPt.y * 2))))
            let bgOff = by * bpr + bx * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xLo = max(0, Int(floor(xMinPt * 2)))
            let xHi = min(rep.pixelsWide - 1, Int(ceil(xMaxPt * 2)))
            let yLo = max(0, Int(floor(yMinPt * 2)))
            let yHi = min(rep.pixelsHigh - 1, Int(ceil(yMaxPt * 2)))
            var loY = Int.max
            var hiY = Int.min
            for x in xLo...xHi {
                for y in yLo...yHi {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > threshold && data[off + 3] > 50 {
                        loY = min(loY, y)
                        hiY = max(hiY, y)
                    }
                }
            }
            #expect(loY <= hiY, "Expected visible ink in range x=[\(xMinPt),\(xMaxPt)] y=[\(yMinPt),\(yMaxPt)]")
            return (Double(loY), Double(hiY), Double(loY + hiY) / 2.0)
        }

        var fontFamilies = [""]
        for candidate in ["PingFang SC", "Songti SC"] where SystemFontCatalog.isFamilyInstalled(candidate) {
            fontFamilies.append(candidate)
        }

        let sampleNodes = [
            SidebarNode(
                id: "sec-fav",
                kind: .section,
                title: "个人收藏",
                children: [
                    SidebarNode(id: "loc-desktop", kind: .location, title: "桌面", iconName: "menubar.dock.rectangle", path: "/Users/test/Desktop"),
                    SidebarNode(id: "loc-docs", kind: .location, title: "文稿", iconName: "doc.fill", path: "/Users/test/Documents"),
                ]
            )
        ]

        for family in fontFamilies {
            state.sidebarFilter = ""
            state.applyTheme(preset: .classic, appearance: .light)
            state.applyUIFontFamily(family)

            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 360),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.appearance = state.resolvedTheme.appearance
            let host = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 360))
            win.contentView = host
            let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 224, height: 360))
            sidebar.setNodes(sampleNodes)
            host.addSubview(sidebar)
            sidebar.layoutSubtreeIfNeeded()

            sidebar.openSearchFromTriggerForTesting()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
            sidebar.layoutSubtreeIfNeeded()

            #expect(sidebar.isSearchExpandedForTesting == true)
            #expect(sidebar.isSearchFocusedForTesting == true)

            let container = sidebar.searchContainerForTesting
            let field = sidebar.searchFieldForTesting
            #expect(container.bounds.height == 24)
            #expect(field.cell?.isScrollable == true)
            #expect(field.cell?.wraps == false)
            if let editor = field.currentEditor() as? NSTextView,
                let clip = editor.superview as? NSClipView
            {
                #expect(clip.frame.origin.y > 0.5, "Field editor clipView hugged top edge (font=\(family)): y=\(clip.frame.origin.y)")
            }

            func verifyAlignment(label: String, thresholdText: Int) throws {
                #expect(container.isHidden == false, "[\(family) \(label)] searchContainer hidden unexpectedly")
                let rep = try makeExact2xRep(for: container)
                let iconFrame = sidebar.searchIconForTesting.frame
                let clearFrame = sidebar.searchClearButtonForTesting.frame
                let fieldFrame = field.frame
                let bgSample = NSPoint(x: iconFrame.maxX + 2, y: container.bounds.midY)

                let iconSpan = try inkSpan2x(
                    in: rep,
                    xMinPt: iconFrame.minX + 1,
                    xMaxPt: iconFrame.maxX - 1,
                    yMinPt: 2,
                    yMaxPt: container.bounds.height - 2,
                    bgPt: bgSample,
                    threshold: 18
                )
                let clearSpan = try inkSpan2x(
                    in: rep,
                    xMinPt: clearFrame.minX + 1,
                    xMaxPt: clearFrame.maxX - 1,
                    yMinPt: 2,
                    yMaxPt: container.bounds.height - 2,
                    bgPt: bgSample,
                    threshold: 18
                )
                let textSpan = try inkSpan2x(
                    in: rep,
                    xMinPt: fieldFrame.minX + 1,
                    xMaxPt: fieldFrame.minX + min(90, fieldFrame.width - 8),
                    yMinPt: 2,
                    yMaxPt: container.bounds.height - 2,
                    bgPt: bgSample,
                    threshold: thresholdText
                )
                let heightPx = textSpan.maxY - textSpan.minY
                #expect(heightPx <= 30.0, "[\(family) \(label)] unexpected multi-line heightPx=\(heightPx)")
                #expect(abs(textSpan.midY - iconSpan.midY) <= 1.5, "[\(family) \(label)] text midY=\(textSpan.midY) vs icon midY=\(iconSpan.midY)")
                #expect(abs(textSpan.midY - clearSpan.midY) <= 1.5, "[\(family) \(label)] text midY=\(textSpan.midY) vs clear midY=\(clearSpan.midY)")
            }

            try verifyAlignment(label: "focused-empty-224", thresholdText: 18)

            // Resize while focused (224 -> 184 -> 264) and verify no collapse or top-hug drift
            for width in [CGFloat(184), CGFloat(264)] {
                sidebar.frame = NSRect(x: 0, y: 0, width: width, height: 360)
                sidebar.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
                sidebar.layoutSubtreeIfNeeded()
                #expect(sidebar.isSearchExpandedForTesting == true)
                #expect(sidebar.isSearchFocusedForTesting == true)
                if let editor = field.currentEditor() as? NSTextView,
                    let clip = editor.superview as? NSClipView
                {
                    #expect(clip.frame.origin.y > 0.5, "[\(family) w=\(width)] clipView drifted: y=\(clip.frame.origin.y)")
                }
                try verifyAlignment(label: "resized-\(Int(width))", thresholdText: 18)
            }

            // Type query and check live typed glyph optical alignment
            if let editor = field.currentEditor() as? NSTextView {
                editor.insertText("文档Hg", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
                sidebar.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
                try verifyAlignment(label: "typed-focused", thresholdText: 35)
            }

            win.makeFirstResponder(nil)
            sidebar.layoutSubtreeIfNeeded()
            try verifyAlignment(label: "typed-unfocused", thresholdText: 35)
        }
    }

    @MainActor
    @Test("SidebarView expanded search UX handles focus ring, clear vs collapse, blur auto-collapse, Esc exit, and Return submit")
    func sidebarExpandedFilterUXWorkflow() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer {
            state.replaceSettings(origSettings)
        }

        state.applyTheme(preset: .classic, appearance: .light)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 380),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 224, height: 380))
        sidebar.setNodes(state.sidebarNodes)

        var searchEvents: [(String, SearchScope)] = []
        var exitCount = 0
        sidebar.onSearch = { q, scope in
            searchEvents.append((q, scope))
        }
        sidebar.onExitSearch = {
            exitCount += 1
        }

        win.contentView = sidebar
        sidebar.layoutSubtreeIfNeeded()

        // 1. Open bar -> focused immediately even while empty
        sidebar.openSearchFromTriggerForTesting()
        sidebar.layoutSubtreeIfNeeded()
        #expect(sidebar.isSearchExpandedForTesting == true)
        #expect(sidebar.isSearchFocusedForTesting == true)
        #expect(sidebar.searchContainerForTesting.isHidden == false)
        #expect(sidebar.searchTriggerButtonForTesting.isHidden == true)

        // 2. Blurring an empty bar collapses back to trigger icon
        win.makeFirstResponder(nil)
        sidebar.layoutSubtreeIfNeeded()
        #expect(sidebar.isSearchExpandedForTesting == false)
        #expect(sidebar.searchContainerForTesting.isHidden == true)
        #expect(sidebar.searchTriggerButtonForTesting.isHidden == false)

        // 3. Typing updates search callback and keeps bar visible on blur
        sidebar.openSearchFromTriggerForTesting()
        let field = sidebar.searchFieldForTesting
        if let editor = field.currentEditor() as? NSTextView {
            editor.insertText("文稿", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }
        sidebar.layoutSubtreeIfNeeded()
        #expect(searchEvents.last?.0 == "文稿")

        win.makeFirstResponder(nil)
        sidebar.layoutSubtreeIfNeeded()
        #expect(sidebar.isSearchFocusedForTesting == false)
        #expect(sidebar.searchContainerForTesting.isHidden == false)

        // 4. Re-focusing and clicking clear button clears query, exits search, and collapses
        win.makeFirstResponder(field)
        sidebar.layoutSubtreeIfNeeded()
        #expect(sidebar.isSearchFocusedForTesting == true)
        let clearBtn = sidebar.searchClearButtonForTesting
        _ = clearBtn.accessibilityPerformPress()
        sidebar.layoutSubtreeIfNeeded()
        #expect(exitCount == 1)
        #expect(field.stringValue.isEmpty)
        #expect(sidebar.isSearchExpandedForTesting == false)
        #expect(sidebar.searchContainerForTesting.isHidden == true)

        // 5. Typing and pressing Esc clears & collapses
        sidebar.openSearchFromTriggerForTesting()
        if let editor = field.currentEditor() as? NSTextView {
            editor.insertText("zzzz_no_match", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }
        sidebar.layoutSubtreeIfNeeded()
        #expect(searchEvents.last?.0 == "zzzz_no_match")

        if let editor = field.currentEditor() as? NSTextView {
            let handled = sidebar.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
            #expect(handled == true)
        }
        sidebar.layoutSubtreeIfNeeded()
        #expect(exitCount == 2)
        #expect(field.stringValue.isEmpty)
        #expect(sidebar.searchContainerForTesting.isHidden == true)

        // 6. Return submits current query immediately
        sidebar.openSearchFromTriggerForTesting()
        if let editor = field.currentEditor() as? NSTextView {
            editor.insertText("桌面", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            sidebar.layoutSubtreeIfNeeded()
            let enterHandled = sidebar.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
            #expect(enterHandled == true)
        }
        #expect(searchEvents.last?.0 == "桌面")
    }

    @MainActor
    @Test("SidebarView compact rail search uses floating popover with @2x centered input, Return submit, clear pair, and mode transitions")
    func sidebarCompactRailFilterPopoverAndTransitions() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer {
            state.replaceSettings(origSettings)
        }

        state.applyTheme(preset: .classic, appearance: .light)

        let win = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 320, height: 380),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.appearance = state.resolvedTheme.appearance
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 380))
        win.contentView = host
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: DesignTokens.sidebarCompactRailWidth, height: 380))
        sidebar.setCompactRail(true)
        sidebar.setNodes(state.sidebarNodes)

        var searchQueries: [String] = []
        var exitCount = 0
        sidebar.onSearch = { query, _ in
            searchQueries.append(query)
        }
        sidebar.onExitSearch = {
            exitCount += 1
        }

        host.addSubview(sidebar)
        sidebar.layoutSubtreeIfNeeded()

        #expect(sidebar.searchContainerForTesting.isHidden == true)
        #expect(sidebar.compactSearchClearButtonForTesting.isHidden == true)
        let triggerBtn = sidebar.searchTriggerButtonForTesting
        #expect(triggerBtn.isHidden == false)

        // 1. Triggering search in 62pt compact rail opens floating popover instead of squeezing input
        sidebar.openSearchFromTriggerForTesting()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
        #expect(sidebar.searchContainerForTesting.isHidden == true)
        #expect(sidebar.isCompactSearchPopoverShownForTesting == true)

        let popover = try #require(sidebar.compactSearchPopoverForTesting)
        defer { popover.closePopover() }
        #expect(popover.panelFrame.width >= 240)
        let popField = popover.searchFieldForTesting
        #expect(popField.cell?.isScrollable == true)
        #expect(popField.cell?.wraps == false)
        if let editor = popField.currentEditor() as? NSTextView,
            let clip = editor.superview as? NSClipView
        {
            #expect(clip.frame.origin.y > 0.5, "Popover field editor hugged top edge: y=\(clip.frame.origin.y)")
        }

        // Verify @2x optical centering inside compact popover search container
        let popSearchBox = popover.searchInputContainerForTesting
        let popRep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: max(2, Int(ceil(popSearchBox.bounds.width * 2))),
                pixelsHigh: max(2, Int(ceil(popSearchBox.bounds.height * 2))),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
        popRep.size = popSearchBox.bounds.size
        popSearchBox.cacheDisplay(in: popSearchBox.bounds, to: popRep)
        if let data = popRep.bitmapData {
            let bpr = popRep.bytesPerRow
            let spp = popRep.samplesPerPixel
            let bgOff = Int(popSearchBox.bounds.midY * 2) * bpr + Int((popField.frame.maxX - 4) * 2) * spp
            let bgR = Int(data[bgOff]), bgG = Int(data[bgOff + 1]), bgB = Int(data[bgOff + 2])
            var loY = Int.max, hiY = Int.min
            for x in Int(popField.frame.minX * 2)...Int(min(popField.frame.maxX - 6, popField.frame.minX + 90) * 2) {
                for y in 4..<(popRep.pixelsHigh - 4) {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 18 && data[off + 3] > 50 {
                        loY = min(loY, y); hiY = max(hiY, y)
                    }
                }
            }
            #expect(loY <= hiY)
            let midY = Double(loY + hiY) / 2.0
            let boxCenterPx = Double(popSearchBox.bounds.height)
            #expect(abs(midY - boxCenterPx) <= 2.5, "Popover placeholder midY=\(midY) vs boxCenter=\(boxCenterPx)")
            #expect((hiY - loY) <= 30, "Popover placeholder wrapped unexpectedly: heightPx=\(hiY - loY)")
        }

        // 2. Typing in popover updates query, compact footer pair, and Return submits & closes
        if let editor = popField.currentEditor() as? NSTextView {
            editor.insertText("文稿", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }
        sidebar.layoutSubtreeIfNeeded()
        #expect(searchQueries.last == "文稿")
        #expect(triggerBtn.isToggledOn == true)
        #expect(sidebar.compactSearchClearButtonForTesting.isHidden == false)
        #expect(sidebar.compactSearchClearButtonForTesting.frame.maxX <= DesignTokens.sidebarCompactRailWidth)
        #expect(!triggerBtn.frame.intersects(sidebar.compactSearchClearButtonForTesting.frame))

        if let editor = popField.currentEditor() as? NSTextView {
            _ = popover.control(popField, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        }
        #expect(searchQueries.last == "文稿")
        #expect(sidebar.isCompactSearchPopoverShownForTesting == false)
        #expect(sidebar.compactSearchClearButtonForTesting.isHidden == false)

        // 3. Compact clear button exits search in one click
        let compactClear = sidebar.compactSearchClearButtonForTesting
        _ = compactClear.accessibilityPerformPress()
        sidebar.layoutSubtreeIfNeeded()
        #expect(exitCount == 1)
        #expect(sidebar.compactSearchClearButtonForTesting.isHidden == true)

        // 4. Compact popover Esc clears & closes
        sidebar.openSearchFromTriggerForTesting()
        if let editor = popField.currentEditor() as? NSTextView {
            editor.insertText("下载", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            #expect(searchQueries.last == "下载")
            _ = popover.control(popField, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        }
        sidebar.layoutSubtreeIfNeeded()
        #expect(exitCount == 2)
        #expect(sidebar.isCompactSearchPopoverShownForTesting == false)

        // 5. Mode transitions:
        // Compact (popover open with query) -> Expanded transfers query & focus to inline bar
        sidebar.openSearchFromTriggerForTesting()
        if let editor = popField.currentEditor() as? NSTextView {
            editor.insertText("桌面", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }
        #expect(sidebar.isCompactSearchPopoverShownForTesting == true)
        sidebar.frame = NSRect(x: 0, y: 0, width: 224, height: 380)
        sidebar.setCompactRail(false)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        sidebar.layoutSubtreeIfNeeded()
        #expect(sidebar.isCompactSearchPopoverShownForTesting == false)
        #expect(sidebar.searchContainerForTesting.isHidden == false)
        #expect(sidebar.searchFieldForTesting.stringValue == "桌面")
        #expect(sidebar.isSearchFocusedForTesting == true)

        // Expanded (active query) -> Compact preserves query and shows compact active pair
        sidebar.frame = NSRect(x: 0, y: 0, width: DesignTokens.sidebarCompactRailWidth, height: 380)
        sidebar.setCompactRail(true)
        sidebar.layoutSubtreeIfNeeded()
        #expect(sidebar.searchContainerForTesting.isHidden == true)
        #expect(sidebar.compactSearchClearButtonForTesting.isHidden == false)

        // Expanded (empty open) -> Compact collapses cleanly
        _ = compactClear.accessibilityPerformPress()
        sidebar.frame = NSRect(x: 0, y: 0, width: 224, height: 380)
        sidebar.setCompactRail(false)
        sidebar.openSearchFromTriggerForTesting()
        #expect(sidebar.isSearchExpandedForTesting == true)
        sidebar.frame = NSRect(x: 0, y: 0, width: DesignTokens.sidebarCompactRailWidth, height: 380)
        sidebar.setCompactRail(true)
        sidebar.layoutSubtreeIfNeeded()
        #expect(sidebar.isSearchExpandedForTesting == false)
        #expect(sidebar.searchContainerForTesting.isHidden == true)
        #expect(sidebar.compactSearchClearButtonForTesting.isHidden == true)
    }

    @MainActor
    @Test("Center pane top path bar, bottom AI brief bar, Cmd+L shortcut, and click-to-edit flow")
    func centerPathStatusBarBottomBriefBarAndCmdLEditing() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let subA = dir.appendingPathComponent("AlphaDir", isDirectory: true)
        let subB = dir.appendingPathComponent("BetaDir", isDirectory: true)
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)

        // 1. ToolbarView removes PathBarView
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: DesignTokens.titleToolbarHeight))
        toolbar.layoutSubtreeIfNeeded()
        #expect(!toolbar.subviews.contains(where: { $0 is PathBarView }))

        // 2. ShortcutRegistry binds .focusPath to ⌘L with zero default conflicts
        let focusBinding = ShortcutRegistry.defaultBinding(for: .focusPath)
        #expect(focusBinding == KeyBinding(key: "l", modifiers: [.command]))
        #expect(focusBinding.displayString == "⌘L")
        #expect(ShortcutRegistry.findConflict(for: focusBinding, excluding: .focusPath, custom: [:]) == nil)

        // 3. FileBrowserView anchors quickFilterBar at bottom (y = 0) with full height for listView
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 700, height: 420))
        let brief = FolderBrief(
            directoryURL: dir,
            summaryText: "含 2 个文件夹 · 近 7 天更新 2 项",
            totalCount: 2,
            recentCount: 2,
            visualDuplicateHintCount: 0,
            topCategories: [("文件夹", 2)]
        )
        let pane = PaneState(currentURL: dir, viewMode: .list)
        browser.update(pane: pane)
        browser.layoutSubtreeIfNeeded()
        #expect(browser.listView.frame.minY == 0)

        browser.openQuickFilter()
        browser.layoutSubtreeIfNeeded()
        #expect(browser.listView.frame.minY == 30)

        // 3b. PaneHeaderBar places left-aligned folder stats/brief and right-aligned "AI 整理", and fires onOrganizeFolder
        let pv = PaneView(paneID: pane.id)
        pv.frame = NSRect(x: 0, y: 0, width: 680, height: 400)
        var loadedPane = PaneState(
            id: pane.id,
            currentURL: dir,
            viewMode: .list
        )
        loadedPane.entries = FileService.loadEntries(at: dir)
        pv.configure(pane: loadedPane, isActive: true, showHeader: false, isMultiPane: false, isMaximized: false, syncOn: false)
        pv.updateFolderBrief(brief)
        pv.layoutSubtreeIfNeeded()
        #expect(pv.header.isHidden == false)
        #expect(pv.header.frame.minY == 0)
        #expect(pv.browserView.frame.minY == pv.header.frame.maxY)
        #expect(pv.browserView.frame.maxY == pv.bounds.height)
        #expect(
            pv.header.visibleStatsTextForTesting
                == String(
                    format: GotooL10n.text("statusBar.brief.recent7Days", defaultValue: "%d items · %d in last 7 days"),
                    2,
                    2
                )
        )
        #expect(abs(pv.header.visibleStatsLabelFrame.minX - (DesignTokens.listPillInset + DesignTokens.listInnerPadding)) <= 1.0)
        #expect(abs(pv.header.visibleAIOrganizeButtonFrame.maxX - (pv.header.bounds.width - 10)) <= 1.0)
        #expect(pv.header.visibleStatsLabelFrame.maxX < pv.header.visibleAIOrganizeButtonFrame.minX)

        var organizeCalled = false
        pv.onOrganizeFolder = { _ in organizeCalled = true }
        _ = pv.header.aiOrganizeButtonForTesting.accessibilityPerformPress()
        #expect(organizeCalled == true)

        // 3c. When showFolderBrief is off (brief == nil), PaneHeaderBar falls back to basic item count while keeping "AI 整理" visible, and updates on selection
        pv.updateFolderBrief(nil)
        pv.layoutSubtreeIfNeeded()
        #expect(pv.header.visibleStatsTextForTesting == "2 项")
        #expect(pv.header.visibleAIOrganizeButtonFrame.width > 0)
        #expect(abs(pv.header.visibleAIOrganizeButtonFrame.maxX - (pv.header.bounds.width - 10)) <= 1.0)

        let selSummary = PaneItemCountFormatter.format(totalCount: loadedPane.entries.count, selectedEntries: Array(loadedPane.entries.prefix(1)))
        pv.header.updateSelectionSummary(selSummary, hasSelection: true)
        pv.layoutSubtreeIfNeeded()
        #expect(pv.header.visibleStatsTextForTesting.contains("已选 1 项"))

        // 4. StatusBarView displays active pane path left-aligned with ⌘L hint and updates on navigation, while AI 3 icons align right
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 1000, height: DesignTokens.statusBarHeight + 2))
        statusBar.setColumnSplitMetrics(ColumnBarSplitMetrics(centerMinX: 4, centerMaxX: 680, rightMinX: 688, rightMaxX: 990))
        statusBar.update(pane: pane, statusText: "", activeTasks: 0, totalTasks: 0)
        statusBar.layoutSubtreeIfNeeded()
        #expect(statusBar.currentDisplayPath == dir.standardizedFileURL.path)
        #expect(statusBar.pathTooltipTextForTesting.contains("⌘L"))
        #expect(abs(statusBar.visiblePathBarFrame.minX - 4) <= 1.0)
        #expect(statusBar.visiblePathBarFrame.maxX < statusBar.visibleAIInboxButtonFrame.minX)
        #expect(abs(statusBar.visibleAITimelineButtonFrame.maxX - 680) <= 1.0)

        let paneB = PaneState(id: pane.id, currentURL: subB, viewMode: .list)
        statusBar.update(pane: paneB, statusText: "", activeTasks: 0, totalTasks: 0)
        statusBar.layoutSubtreeIfNeeded()
        #expect(statusBar.currentDisplayPath == subB.standardizedFileURL.path)

        // 5. Clicking trailing empty area of StatusBarPathView enters edit mode, Tab completes, Enter navigates, Esc cancels
        let hostWin = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 120),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let rootContent = try #require(hostWin.contentView)
        rootContent.addSubview(statusBar)
        statusBar.frame = NSRect(x: 0, y: 0, width: 1000, height: DesignTokens.statusBarHeight + 2)
        statusBar.layoutSubtreeIfNeeded()

        var navigatedURL: URL?
        statusBar.onNavigate = { url in
            navigatedURL = url
        }

        let pathBar = statusBar.pathBarViewForTesting
        let editRect = pathBar.trailingEditRectForTesting
        let editLocalPt = NSPoint(x: editRect.width > 0 ? editRect.midX : 10, y: pathBar.bounds.midY)
        let editSuperPt = statusBar.convert(editLocalPt, from: pathBar)
        #expect(pathBar.hitTest(editSuperPt) === pathBar)

        let clickEvt = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: pathBar.convert(editLocalPt, to: nil),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: hostWin.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            ))
        pathBar.mouseDown(with: clickEvt)
        #expect(statusBar.isEditingPath == true)
        #expect(pathBar.pathEditorText == subB.standardizedFileURL.path)

        // Esc cancels
        _ = pathBar.control(
            pathBar.pathTextFieldForTesting,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        )
        #expect(statusBar.isEditingPath == false)

        // beginPathEditing + Tab completion + Enter navigation
        statusBar.beginPathEditing()
        #expect(statusBar.isEditingPath == true)
        pathBar.pathTextFieldForTesting.stringValue = dir.appendingPathComponent("Alp").path
        _ = pathBar.control(
            pathBar.pathTextFieldForTesting,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.insertTab(_:))
        )
        #expect(pathBar.pathEditorText == subA.path + "/")

        _ = pathBar.control(
            pathBar.pathTextFieldForTesting,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.insertNewline(_:))
        )
        #expect(statusBar.isEditingPath == false)
        #expect(navigatedURL?.standardizedFileURL.path == subA.standardizedFileURL.path)

        // ~ expansion on Enter
        statusBar.beginPathEditing()
        pathBar.submitEditedPath("~")
        #expect(navigatedURL?.standardizedFileURL.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path)

        // 6. MainWindowController.focusPathEditor activates inline path editing on StatusBarView, and custom shortcut updates hint
        let origShortcuts = AppState.shared.settings.customShortcuts
        let origTabs = AppState.shared.currentWorkspaceTabsSnapshot()
        let origActiveIdx = AppState.shared.activeTabIndex ?? 0
        defer {
            AppState.shared.updateSettings { $0.customShortcuts = origShortcuts }
            if !origTabs.isEmpty {
                AppState.shared.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        controller.window?.layoutIfNeeded()
        controller.layoutWindowSubtree()
        controller.focusPathEditor()
        #expect(controller.statusBar.isEditingPath == true)

        AppState.shared.setShortcut(KeyBinding(key: "p", modifiers: [.command, .option]), for: .focusPath)
        #expect(controller.statusBar.pathTooltipTextForTesting.contains("⌥⌘P"))
    }

    @MainActor
    @Test("PaneHeaderBar and StatusBarPathView preserve Retina 2x optical alignment in standard, compact, and edit modes")
    func paneHeaderBarRetina2xOpticalAlignment() throws {
        let state = AppState.shared
        let orig = state.settings
        defer { state.replaceSettings(orig) }

        let customUI =
            SystemFontCatalog.isFamilyInstalled("FZKeBenFangSongS-R-GB")
            ? "FZKeBenFangSongS-R-GB"
            : (SystemFontCatalog.isFamilyInstalled("PingFang SC") ? "PingFang SC" : "Helvetica Neue")
        state.applyUIFontFamily(customUI)

        func verticalSpan2x(in rep: NSBitmapImageRep, xMinPt: CGFloat, xMaxPt: CGFloat, yPadPt: CGFloat = 4, bgPt: NSPoint) throws -> (
            minY: Double, maxY: Double, midY: Double
        ) {
            let scale = Double(rep.pixelsHigh) / Double(rep.size.height)
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bx = min(rep.pixelsWide - 1, max(0, Int(round(bgPt.x * scale))))
            let by = min(rep.pixelsHigh - 1, max(0, Int(round(bgPt.y * scale))))
            let bgOff = by * bpr + bx * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xLo = max(0, Int(floor(xMinPt * scale)))
            let xHi = min(rep.pixelsWide - 1, Int(ceil(xMaxPt * scale)))
            let yLo = max(0, Int(floor(yPadPt * scale)))
            let yHi = min(rep.pixelsHigh - 1, rep.pixelsHigh - 1 - Int(floor(yPadPt * scale)))
            var lo = Int.max
            var hi = Int.min
            for x in xLo...xHi {
                for y in yLo...yHi {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 90 && data[off + 3] > 60 {
                        lo = min(lo, y)
                        hi = max(hi, y)
                    }
                }
            }
            #expect(lo <= hi)
            let normLo = Double(lo) / (scale / 2.0)
            let normHi = Double(hi) / (scale / 2.0)
            return (normLo, normHi, (normLo + normHi) / 2.0)
        }

        // 1. PaneHeaderBar (left stats + right "AI 整理") optical alignment
        let headerBar = PaneHeaderBar(frame: NSRect(x: 0, y: 0, width: 520, height: DesignTokens.paneHeaderHeight))
        let testURL = URL(fileURLWithPath: "/Users/tester/Documents/Reports")

        for tier in [TypographyTier.standard, TypographyTier.compact] {
            headerBar.setTypographyTier(tier)
            headerBar.configure(
                url: testURL,
                canBack: false,
                canForward: false,
                isActive: true,
                isMultiPane: false,
                isMaximized: false,
                syncOn: false,
                hasSelection: false,
                itemSummary: "18 项",
                canShowAIOrganize: true
            )
            headerBar.updateFolderBrief(
                FolderBrief(
                    directoryURL: testURL,
                    summaryText: "含 18 个文档 · 近 7 天更新 5 项",
                    totalCount: 18,
                    recentCount: 5,
                    visualDuplicateHintCount: 0,
                    topCategories: [("文档", 18)]
                ))
            headerBar.layoutSubtreeIfNeeded()

            let win = NSWindow(contentRect: headerBar.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            win.contentView = headerBar
            headerBar.layoutSubtreeIfNeeded()

            let rep = try #require(headerBar.bitmapImageRepForCachingDisplay(in: headerBar.bounds))
            headerBar.cacheDisplay(in: headerBar.bounds, to: rep)

            let statsF = headerBar.visibleStatsLabelFrame
            let orgF = headerBar.visibleAIOrganizeButtonFrame
            let statsSpan = try verticalSpan2x(in: rep, xMinPt: statsF.minX, xMaxPt: statsF.maxX, yPadPt: 5, bgPt: NSPoint(x: 4, y: 15))
            let orgSpan = try verticalSpan2x(in: rep, xMinPt: orgF.minX + 3, xMaxPt: orgF.maxX - 3, yPadPt: 5, bgPt: NSPoint(x: 4, y: 15))
            #expect(abs(statsSpan.midY - orgSpan.midY) <= 1.0)
        }

        // 2. StatusBarPathView display & edit modes alignment
        let pathBar = StatusBarPathView(frame: NSRect(x: 0, y: 0, width: 420, height: 22))
        let pathInfo = PanePathDisplayInfo(
            url: testURL,
            displayPath: "文档工作区 2026",
            editablePath: testURL.path,
            locationSymbol: "folder"
        )

        for tier in [TypographyTier.standard, TypographyTier.compact] {
            pathBar.setTypographyTier(tier)
            pathBar.configure(with: pathInfo)
            pathBar.frame = NSRect(x: 0, y: 0, width: 420, height: 22)

            let host = BackgroundView(frame: pathBar.bounds)
            host.backgroundColor = state.resolvedTheme.windowBackground
            host.addSubview(pathBar)
            let win = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            win.contentView = host
            host.layoutSubtreeIfNeeded()

            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)

            let iconLeft: CGFloat = 6
            let textX = iconLeft + 14 + 5
            let iconSpan = try verticalSpan2x(in: rep, xMinPt: iconLeft - 1, xMaxPt: iconLeft + 15, yPadPt: 3, bgPt: NSPoint(x: 2, y: 11))
            let pathSpan = try verticalSpan2x(in: rep, xMinPt: textX, xMaxPt: 350, yPadPt: 3, bgPt: NSPoint(x: 2, y: 11))
            #expect(abs(iconSpan.midY - pathSpan.midY) <= 1.0)
        }

        // Unfocused & focused inline edit mode alignment
        pathBar.setTypographyTier(.standard)
        pathBar.frame = NSRect(x: 0, y: 0, width: 420, height: 22)
        pathBar.beginPathEditing()
        pathBar.pathTextFieldForTesting.stringValue = "测试路径Abc"
        let editHost = BackgroundView(frame: pathBar.bounds)
        editHost.backgroundColor = state.resolvedTheme.windowBackground
        editHost.addSubview(pathBar)
        let editWin = NSWindow(contentRect: editHost.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        editWin.contentView = editHost
        editWin.makeFirstResponder(nil)
        editHost.layoutSubtreeIfNeeded()

        let iconLeft: CGFloat = 6
        let textX = iconLeft + 14 + 5

        let repUnfocusedEdit = try #require(editHost.bitmapImageRepForCachingDisplay(in: editHost.bounds))
        editHost.cacheDisplay(in: editHost.bounds, to: repUnfocusedEdit)
        let unfocusedIconSpan = try verticalSpan2x(
            in: repUnfocusedEdit, xMinPt: iconLeft - 1, xMaxPt: iconLeft + 15, yPadPt: 3, bgPt: NSPoint(x: 2, y: 11))
        let unfocusedTextSpan = try verticalSpan2x(
            in: repUnfocusedEdit, xMinPt: textX + 2, xMaxPt: 390, yPadPt: 3, bgPt: NSPoint(x: 340, y: 11))
        #expect(abs(unfocusedIconSpan.midY - unfocusedTextSpan.midY) <= 1.0)

        editWin.makeFirstResponder(pathBar.pathTextFieldForTesting)
        editHost.layoutSubtreeIfNeeded()
        let editRep = try #require(editHost.bitmapImageRepForCachingDisplay(in: editHost.bounds))
        editHost.cacheDisplay(in: editHost.bounds, to: editRep)
        let editIconSpan = try verticalSpan2x(in: editRep, xMinPt: iconLeft - 1, xMaxPt: iconLeft + 15, yPadPt: 3, bgPt: NSPoint(x: 2, y: 11))
        let editTextSpan = try verticalSpan2x(in: editRep, xMinPt: textX + 2, xMaxPt: 390, yPadPt: 3, bgPt: NSPoint(x: 340, y: 11))
        #expect(abs(editIconSpan.midY - editTextSpan.midY) <= 2.0)
    }

    @MainActor
    @Test("Unified bottom AI workspace: header mode switcher sync, AI organize prefill, and non-image findSimilar relationMap")
    func unifiedBottomAIWorkspaceAndEntryFlows() async throws {
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let docA = dir.appendingPathComponent("quarterly-report.md")
        let docB = dir.appendingPathComponent("quarterly-notes.md")
        try Data("# Q1 Report\n".utf8).write(to: docA)
        try Data("# Q1 Notes\n".utf8).write(to: docB)

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.paletteForTesting.dismiss(restoreFocus: false)
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        controller.window?.setContentSize(DesignTokens.defaultWindowSize)
        controller.window?.contentView?.layoutSubtreeIfNeeded()

        controller.setViewMode(.list)
        controller.navigate(to: dir)
        await controller.waitForPendingDirectoryLoads()

        // 1. BottomAIPanelView header mode switcher synchronizes with MainWindowController & StatusBarView
        controller.toggleBottomAIPanel(.inbox)
        #expect(controller.bottomAIPanelVisible == true)
        #expect(controller.bottomAIPanel.currentMode == .inbox)
        #expect(controller.bottomAIPanel.modeSwitcherForTesting.selectedIndex == 0)
        #expect(controller.bottomAIPanel.contextTextForTesting == dir.lastPathComponent)

        controller.bottomAIPanel.modeSwitcherForTesting.onSelect?(1)
        #expect(controller.bottomAIPanel.currentMode == .dedupe)
        #expect(controller.bottomAIPanel.modeSwitcherForTesting.selectedIndex == 1)
        #expect(state.settings.bottomAIPanelMode == .dedupe)

        controller.bottomAIPanel.modeSwitcherForTesting.onSelect?(2)
        #expect(controller.bottomAIPanel.currentMode == .timeline)
        #expect(controller.bottomAIPanel.modeSwitcherForTesting.selectedIndex == 2)
        #expect(state.settings.bottomAIPanelMode == .timeline)
        controller.hideBottomAIPanel()

        // 2. promptAIOrganizeActiveFolder opens CommandPaletteView prefilled with "> ", status banner, and starter presets (never blank)
        state.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.pathPermissionRules = []
            s.ai.ollamaBaseURL = ""
        }
        controller.promptAIOrganizeActiveFolder()
        let palette = controller.paletteForTesting
        #expect(palette.searchFieldForTesting.stringValue == "> ")
        #expect(palette.isAIStatusBannerVisibleForTesting == true)
        #expect(!palette.aiStatusBannerTextForTesting.isEmpty)
        #expect(palette.filteredCount > 0)
        #expect(
            palette.filteredTitlesForTesting.contains(
                GotooL10n.text("commandPalette.aiStarter.configure.title", defaultValue: "Configure Local / Cloud Models & Path AI Permissions…")
            )
        )
        #expect(
            palette.aiStatusConfigureButtonForTesting.title
                == GotooL10n.text("commandPalette.aiStatus.configureButton", defaultValue: "Configure Model…")
        )

        let localReadiness = AIWorkspaceCoordinator.quickOrganizeReadiness(for: dir, settings: state.settings.ai, cloudAPIKey: nil)
        #expect(localReadiness.effectivePermission == .localOnly)
        #expect(localReadiness.bannerMessage.contains(AIPathPermissionFormatter.policyTitle(for: .localOnly)))

        var cloudPathSettings = state.settings.ai
        cloudPathSettings.setPathPermission(.allowCloud, forPath: dir.path)
        let cloudReadiness = AIWorkspaceCoordinator.quickOrganizeReadiness(for: dir, settings: cloudPathSettings, cloudAPIKey: nil)
        #expect(cloudReadiness.effectivePermission == .allowCloud)
        #expect(cloudReadiness.bannerMessage.contains(AIPathPermissionFormatter.policyTitle(for: .allowCloud)))
        palette.dismiss(restoreFocus: false)

        // 3. findSimilarForSelection routes local non-image files into SpatialCanvasView .relationMap without overwriting search state
        let activePaneID = try #require(state.activePane?.id)
        let entriesBefore = try #require(state.activePane?.entries)
        let targetEntry = try #require(entriesBefore.first { $0.url.standardizedFileURL == docA.standardizedFileURL })
        state.updatePane(id: activePaneID) { pane in
            pane.selection = [targetEntry.url]
            pane.viewMode = .list
            pane.isSearching = false
            pane.searchQuery = ""
        }

        controller.findSimilarForSelection()

        let paneAfter = try #require(state.activePane)
        #expect(paneAfter.viewMode == .spatial)
        #expect(paneAfter.isSearching == false)
        #expect(paneAfter.searchQuery.isEmpty)
        #expect(paneAfter.entries.map(\.url) == entriesBefore.map(\.url))
        let activePV = try #require(controller.workspaceGrid.paneView(for: activePaneID))
        #expect(activePV.browserView.spatialView.submode == .relationMap)
        #expect(activePV.browserView.spatialView.focusEntryForTesting?.url.standardizedFileURL == targetEntry.url.standardizedFileURL)
    }

    @MainActor
    @Test("StatusBarView bottom-left search trigger and CompactSearchPopoverController pills preserve Retina 2x optical alignment")
    func compactSearchTriggerAndPopoverPillsRetina2xOpticalCentering() throws {
        let state = AppState.shared
        let origPreset = state.settings.themePreset
        let origAppearance = state.settings.appearanceMode
        defer {
            state.applyTheme(preset: origPreset, appearance: origAppearance)
        }

        func rasterize2x(_ view: NSView) throws -> NSBitmapImageRep {
            let size = view.bounds.size
            let pw = max(2, Int(ceil(size.width * 2)))
            let ph = max(2, Int(ceil(size.height * 2)))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )
            )
            rep.size = size
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }

        func measureControlInk2x(
            in rep: NSBitmapImageRep,
            rect: NSRect,
            viewHeight: CGFloat,
            bgPt: NSPoint,
            threshold: Int = 55
        ) throws -> (midY: Double, leftMarginPx: Double, rightMarginPx: Double) {
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bx = min(rep.pixelsWide - 1, max(0, Int(round(bgPt.x * 2))))
            let by = min(rep.pixelsHigh - 1, max(0, Int(round(bgPt.y * 2))))
            let bgOff = by * bpr + bx * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xStart = max(0, Int(ceil((rect.minX + 2) * 2)))
            let xEnd = min(rep.pixelsWide - 1, Int(floor((rect.maxX - 2) * 2)))
            let topPt = viewHeight - rect.maxY
            let botPt = viewHeight - rect.minY
            let yStart = max(0, Int(ceil((topPt + 2) * 2)))
            let yEnd = min(rep.pixelsHigh - 1, Int(floor((botPt - 2) * 2)))

            var firstX = Int.max
            var lastX = Int.min
            var loY = Int.max
            var hiY = Int.min
            for x in xStart...xEnd {
                for y in yStart...yEnd {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > threshold && data[off + 3] > 60 {
                        firstX = min(firstX, x)
                        lastX = max(lastX, x)
                        loY = min(loY, y)
                        hiY = max(hiY, y)
                    }
                }
            }
            #expect(firstX <= lastX && loY <= hiY)
            return (
                midY: Double(loY + hiY) / 2.0,
                leftMarginPx: Double(firstX) - Double(rect.minX * 2),
                rightMarginPx: Double(rect.maxX * 2) - Double(lastX)
            )
        }

        for appearance: AppearanceMode in [.light, .dark] {
            state.applyTheme(preset: .classic, appearance: appearance)

            // 1. Hidden-sidebar StatusBarView search trigger aligns optically with adjacent bottom-bar button
            let bar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 640, height: DesignTokens.statusBarHeight + 2))
            bar.setSidebarVisible(false)
            bar.update(pane: nil, statusText: "", activeTasks: 1, totalTasks: 1, showHidden: false)
            bar.applyTheme()
            let barWin = NSWindow(contentRect: bar.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            barWin.appearance = state.resolvedTheme.appearance
            barWin.contentView = bar
            bar.layoutSubtreeIfNeeded()

            let searchTrigger = bar.searchTriggerButtonForTesting
            #expect(!searchTrigger.isHidden)
            let barRep = try rasterize2x(bar)
            let trigMetrics = try measureControlInk2x(
                in: barRep,
                rect: searchTrigger.frame,
                viewHeight: bar.bounds.height,
                bgPt: NSPoint(x: searchTrigger.frame.minX + 3, y: bar.bounds.midY)
            )
            let taskMetrics = try measureControlInk2x(
                in: barRep,
                rect: bar.visibleTaskButtonFrame,
                viewHeight: bar.bounds.height,
                bgPt: NSPoint(x: bar.visibleTaskButtonFrame.minX + 3, y: bar.bounds.midY)
            )
            #expect(abs(trigMetrics.leftMarginPx - trigMetrics.rightMarginPx) <= 2.0)
            #expect(abs(trigMetrics.midY - taskMetrics.midY) <= 1.0)

            // 2. CompactSearchPopoverController scope pills maintain horizontal symmetry and row midline
            let popover = CompactSearchPopoverController()
            _ = popover.view
            popover.updateState(query: "", scope: .currentFolder, matchContent: false, isRemotePane: false)
            popover.applyTheme()
            let popWin = NSWindow(contentRect: popover.view.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            popWin.appearance = state.resolvedTheme.appearance
            popWin.contentView = popover.view
            popover.view.layoutSubtreeIfNeeded()

            let pills = popover.view.subviews.compactMap { $0 as? GotooPillButton }.filter { !$0.isHidden }
            let scopePills = pills.filter { abs($0.frame.height - 24) < 0.5 }
            #expect(scopePills.count >= 3)
            let popRep = try rasterize2x(popover.view)
            var scopeMidYs: [Double] = []
            for pill in scopePills {
                let m = try measureControlInk2x(
                    in: popRep,
                    rect: pill.frame,
                    viewHeight: popover.view.bounds.height,
                    bgPt: NSPoint(x: pill.frame.minX + 3, y: pill.frame.midY)
                )
                #expect(abs(m.leftMarginPx - m.rightMarginPx) <= 2.0)
                scopeMidYs.append(m.midY)
            }
            if let baseMidY = scopeMidYs.first {
                for y in scopeMidYs {
                    #expect(abs(y - baseMidY) <= 1.0)
                }
            }
        }
    }

    @MainActor
    @Test("2x pixel verification: GotooPillButton, IconToolButton, and SidebarCellView status indicator badges align cleanly")
    func notificationIndicatorBadges2xPixelAlignment() throws {
        let state = AppState.shared
        let origPreset = state.settings.themePreset
        let origAppearance = state.settings.appearanceMode
        defer { state.applyTheme(preset: origPreset, appearance: origAppearance) }

        func rasterize2x(_ view: NSView) throws -> NSBitmapImageRep {
            let size = view.bounds.size
            let pw = Int(ceil(size.width * 2))
            let ph = Int(ceil(size.height * 2))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )
            )
            rep.size = size
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }

        func countInkPixels(
            in rep: NSBitmapImageRep,
            xRange: ClosedRange<Int>,
            yRange: ClosedRange<Int>,
            bgPt: (Int, Int),
            threshold: Int = 45
        ) throws -> (count: Int, minX: Int, maxX: Int, minY: Int, maxY: Int) {
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bgOff = bgPt.1 * bpr + bgPt.0 * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])
            var count = 0
            var loX = Int.max
            var hiX = Int.min
            var loY = Int.max
            var hiY = Int.min
            for x in max(0, xRange.lowerBound)...min(rep.pixelsWide - 1, xRange.upperBound) {
                for y in max(0, yRange.lowerBound)...min(rep.pixelsHigh - 1, yRange.upperBound) {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > threshold && data[off + 3] > 60 {
                        count += 1
                        loX = min(loX, x)
                        hiX = max(hiX, x)
                        loY = min(loY, y)
                        hiY = max(hiY, y)
                    }
                }
            }
            return (count, loX, hiX, loY, hiY)
        }

        for appearance: AppearanceMode in [.light, .dark] {
            state.applyTheme(preset: .classic, appearance: appearance)

            // 1. GotooPillButton (isFlipped == true): corner numeric badge at top-right (small y in rep)
            let pillBtn = GotooPillButton(title: "", symbol: "tray.2.fill", style: .ghost, compactIconOnly: true)
            pillBtn.frame = NSRect(x: 0, y: 0, width: 24, height: 20)
            pillBtn.badgeCount = 3
            pillBtn.badgeTone = .accent
            let pillWin = NSWindow(contentRect: pillBtn.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            pillWin.appearance = state.resolvedTheme.appearance
            pillWin.contentView = pillBtn
            let pillRep = try rasterize2x(pillBtn)
            let pillBadgeInk = try countInkPixels(in: pillRep, xRange: 24...47, yRange: 0...22, bgPt: (2, 2))
            #expect(pillBadgeInk.count >= 40)

            // 2. IconToolButton (isFlipped == false): top-right badge renders in upper-right quadrant (small y in rep)
            let toolBtn = IconToolButton(symbol: "terminal", tooltip: "Terminal")
            toolBtn.frame = NSRect(x: 0, y: 0, width: 26, height: 26)
            toolBtn.badgeCount = 2
            toolBtn.badgeTone = .success
            let toolWin = NSWindow(contentRect: toolBtn.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            toolWin.appearance = state.resolvedTheme.appearance
            toolWin.contentView = toolBtn
            let toolRep = try rasterize2x(toolBtn)
            let toolBadgeInk = try countInkPixels(in: toolRep, xRange: 22...51, yRange: 0...28, bgPt: (2, 48))
            #expect(toolBadgeInk.count >= 40)

            // 3. SidebarCellView section badge ("3", .success) aligns horizontally & optically with section header
            let tsSec = SidebarNode(
                id: "sec-tailscale",
                kind: .section,
                title: "Tailscale",
                children: [SidebarNode(id: "ts-1", kind: .tailscaleNode, title: "studio")],
                statusBadgeText: "3",
                statusIndicatorTone: .success,
                statusSymbolName: "circle.fill",
                statusTooltip: "3 台设备在线"
            )
            let cell = SidebarCellView(frame: NSRect(x: 0, y: 0, width: 224, height: 24))
            cell.configure(node: tsSec, selected: false, isFirstSection: false, isExpanded: true)
            cell.layoutSubtreeIfNeeded()
            let cellWin = NSWindow(contentRect: cell.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            cellWin.appearance = state.resolvedTheme.appearance
            cellWin.contentView = cell
            cell.layoutSubtreeIfNeeded()
            let cellRep = try rasterize2x(cell)
            let rightInk = try countInkPixels(in: cellRep, xRange: 280...440, yRange: 2...46, bgPt: (260, 24), threshold: 25)
            #expect(rightInk.count >= 30)
            #expect(cell.statusIndicatorHiddenForTesting == false)
        }
    }

    @MainActor
    @Test("DualPaneHintFooterView preserves Retina 2x optical centering, narrow middle-truncation, and archive/selection gating")
    func dualPaneHintFooterRetina2xOpticalAlignment() throws {
        let state = AppState.shared
        let orig = state.settings
        defer { state.replaceSettings(orig) }

        let customUI =
            SystemFontCatalog.isFamilyInstalled("PingFang SC") ? "PingFang SC" : "Helvetica Neue"
        state.applyUIFontFamily(customUI)
        state.applyTheme(preset: .classic, appearance: .light)

        func verticalSpan2x(in rep: NSBitmapImageRep, xMinPt: CGFloat, xMaxPt: CGFloat, yPadPt: CGFloat = 3, bgPt: NSPoint) throws -> (
            minY: Double, maxY: Double, midY: Double
        ) {
            let scale = Double(rep.pixelsHigh) / Double(rep.size.height)
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bx = min(rep.pixelsWide - 1, max(0, Int(round(bgPt.x * scale))))
            let by = min(rep.pixelsHigh - 1, max(0, Int(round(bgPt.y * scale))))
            let bgOff = by * bpr + bx * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xLo = max(0, Int(floor(xMinPt * scale)))
            let xHi = min(rep.pixelsWide - 1, Int(ceil(xMaxPt * scale)))
            let yLo = max(0, Int(floor(yPadPt * scale)))
            let yHi = min(rep.pixelsHigh - 1, rep.pixelsHigh - 1 - Int(floor(yPadPt * scale)))
            var lo = Int.max
            var hi = Int.min
            for x in xLo...xHi {
                for y in yLo...yHi {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 55 && data[off + 3] > 60 {
                        lo = min(lo, y)
                        hi = max(hi, y)
                    }
                }
            }
            #expect(lo <= hi)
            let normLo = Double(lo) / (scale / 2.0)
            let normHi = Double(hi) / (scale / 2.0)
            return (normLo, normHi, (normLo + normHi) / 2.0)
        }

        let footer = DualPaneHintFooterView(frame: NSRect(x: 0, y: 0, width: 520, height: DualPaneHintFooterView.barHeight))
        var copyClicks = 0
        var moveClicks = 0
        footer.onCopyToOtherPane = { copyClicks += 1 }
        footer.onMoveToOtherPane = { moveClicks += 1 }

        // 1. Optical midline alignment across Copy, Move, Switch, arrow, and target folder label in standard & compact tiers
        for tier in [TypographyTier.standard, TypographyTier.compact] {
            footer.setTypographyTier(tier)
            footer.configure(
                targetFolderName: "QuarterlyReports",
                hasSelection: true,
                sourceIsReadOnlyArchive: false,
                targetIsReadOnlyArchive: false,
                targetIsLocal: true
            )
            footer.frame = NSRect(x: 0, y: 0, width: 520, height: DualPaneHintFooterView.barHeight)
            let win = NSWindow(contentRect: footer.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            win.appearance = state.resolvedTheme.appearance
            win.contentView = footer
            footer.layoutSubtreeIfNeeded()

            let rep = try #require(footer.bitmapImageRepForCachingDisplay(in: footer.bounds))
            footer.cacheDisplay(in: footer.bounds, to: rep)

            let copyF = footer.copyButtonFrameForTesting
            let moveF = footer.moveButtonFrameForTesting
            let targetF = footer.targetLabelFrameForTesting
            #expect(copyF.width > 20 && moveF.width > 20 && targetF.width > 20)
            #expect(footer.copyButtonTitleForTesting.contains("F5"))
            #expect(footer.moveButtonTitleForTesting.contains("F6"))

            let bgPt = NSPoint(x: moveF.maxX + 4, y: 12)
            let copySpan = try verticalSpan2x(in: rep, xMinPt: copyF.minX + 2, xMaxPt: copyF.maxX - 2, bgPt: bgPt)
            let moveSpan = try verticalSpan2x(in: rep, xMinPt: moveF.minX + 2, xMaxPt: moveF.maxX - 2, bgPt: bgPt)
            let targetSpan = try verticalSpan2x(in: rep, xMinPt: targetF.minX + 1, xMaxPt: targetF.maxX - 1, bgPt: bgPt)
            #expect(abs(copySpan.midY - moveSpan.midY) <= 1.0)
            #expect(abs(copySpan.midY - targetSpan.midY) <= 1.0)
        }

        // 2. Narrow split width middle-truncates long target folder name without overlapping buttons
        footer.configure(
            targetFolderName: "VeryLongDestinationFolderNameForSplitWidthVerification2026",
            hasSelection: true,
            sourceIsReadOnlyArchive: false,
            targetIsReadOnlyArchive: false,
            targetIsLocal: true
        )
        footer.frame = NSRect(x: 0, y: 0, width: 260, height: DualPaneHintFooterView.barHeight)
        footer.layoutSubtreeIfNeeded()
        #expect(footer.targetLabelLineBreakModeForTesting == .byTruncatingMiddle)
        #expect(footer.switchButtonFrameForTesting == .zero)
        #expect(footer.targetArrowFrameForTesting.minX >= footer.moveButtonFrameForTesting.maxX)

        // 3. Click callbacks and read-only archive / empty selection gating
        footer.simulateCopyClickForTesting()
        footer.simulateMoveClickForTesting()
        #expect(copyClicks == 1 && moveClicks == 1)

        footer.configure(
            targetFolderName: "Dest",
            hasSelection: false,
            sourceIsReadOnlyArchive: false,
            targetIsReadOnlyArchive: false,
            targetIsLocal: true
        )
        #expect(footer.isCopyEnabledForTesting == false && footer.isMoveEnabledForTesting == false)
        footer.simulateCopyClickForTesting()
        footer.simulateMoveClickForTesting()
        #expect(copyClicks == 1 && moveClicks == 1)

        footer.configure(
            targetFolderName: "Dest",
            hasSelection: true,
            sourceIsReadOnlyArchive: true,
            targetIsReadOnlyArchive: false,
            targetIsLocal: true
        )
        #expect(footer.isCopyEnabledForTesting == true && footer.isMoveEnabledForTesting == false)

        footer.configure(
            targetFolderName: "Archive.zip",
            hasSelection: true,
            sourceIsReadOnlyArchive: false,
            targetIsReadOnlyArchive: true,
            targetIsLocal: true
        )
        #expect(footer.isCopyEnabledForTesting == false && footer.isMoveEnabledForTesting == false)
    }

    @MainActor
    @Test("ProjectHubView pinned chips and Changed Lately rows preserve Retina 2x optical centering")
    func projectHubPinnedChipAndActivityRowRetina2xOpticalAlignment() throws {
        let state = AppState.shared
        let orig = state.settings
        defer { state.replaceSettings(orig) }

        let customUI =
            SystemFontCatalog.isFamilyInstalled("PingFang SC") ? "PingFang SC" : "Helvetica Neue"
        state.applyUIFontFamily(customUI)
        state.applyTheme(preset: .classic, appearance: .light)

        func verticalInkMidY2x(in rep: NSBitmapImageRep, frame: NSRect) throws -> Double {
            let scale = Double(rep.pixelsHigh) / Double(rep.size.height)
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel

            let bgX = min(rep.pixelsWide - 1, max(0, Int(round(2.0 * scale))))
            let bgY = min(rep.pixelsHigh - 1, max(0, Int(round(2.0 * scale))))
            let bgOff = bgY * bpr + bgX * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])
            let xLo = max(0, Int(floor(frame.minX * scale)))
            let xHi = min(rep.pixelsWide - 1, Int(ceil(frame.maxX * scale)))
            let yLo = max(0, Int(floor(frame.minY * scale)))
            let yHi = min(rep.pixelsHigh - 1, Int(ceil(frame.maxY * scale)))
            var lo = Int.max
            var hi = Int.min
            for x in xLo...xHi {
                for y in yLo...yHi {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 45 && data[off + 3] > 60 {
                        lo = min(lo, y)
                        hi = max(hi, y)
                    }
                }
            }
            #expect(lo <= hi)
            let normLo = Double(lo) / (scale / 2.0)
            let normHi = Double(hi) / (scale / 2.0)
            return (normLo + normHi) / 2.0
        }

        // 1. Pinned chip: symbol, title, and shortcut badge share optical midline
        let pinnedItem = ProjectHubItem(
            kind: .document,
            title: "Roadmap.md",
            target: "/tmp/Roadmap.md",
            isDirectory: false,
            pinnedSlot: 1
        )
        let chip = ProjectHubPinnedChipView(item: pinnedItem, slot: 1)
        chip.frame = NSRect(x: 0, y: 0, width: 170, height: 26)
        let chipWin = NSWindow(contentRect: chip.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        chipWin.appearance = state.resolvedTheme.appearance
        chipWin.contentView = chip
        chip.layoutSubtreeIfNeeded()

        let chipRep = try #require(chip.bitmapImageRepForCachingDisplay(in: chip.bounds))
        chipRep.size = chip.bounds.size
        chip.cacheDisplay(in: chip.bounds, to: chipRep)

        let chipIconMidY = try verticalInkMidY2x(in: chipRep, frame: chip.symbolViewForTesting.frame)
        let chipTitleMidY = try verticalInkMidY2x(in: chipRep, frame: chip.titleLabelForTesting.frame)
        let chipDelta = abs(chipIconMidY - chipTitleMidY)
        #expect(chipDelta <= 1.0)

        // 2. Changed Lately row: symbol and text stay within bounds with 0.5pt hairline border
        let activityItem = ProjectHubActivityItem(
            fileURL: URL(fileURLWithPath: "/tmp/Spec.md"),
            parentFolderURL: URL(fileURLWithPath: "/tmp"),
            fileName: "Spec.md",
            sourceFolderName: "Docs",
            modifiedAt: Date()
        )
        let row = ProjectHubActivityRowView(item: activityItem, relativeTimeText: "2m ago")
        row.frame = NSRect(x: 0, y: 0, width: 220, height: 44)
        let rowWin = NSWindow(contentRect: row.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        rowWin.appearance = state.resolvedTheme.appearance
        rowWin.contentView = row
        row.layoutSubtreeIfNeeded()

        let expectedBorder = state.resolvedTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        #expect(chip.layer?.borderWidth == expectedBorder)
        #expect(row.layer?.borderWidth == expectedBorder)
        #expect(row.nameLabelForTesting.frame.maxY <= row.metaLabelForTesting.frame.minY + 0.5)
        #expect(row.metaLabelForTesting.frame.maxY <= row.bounds.height + 0.5)
    }

    @MainActor
    @Test("FolderNoteChipButton with checklist progress pill maintains 2x Retina optical midline alignment")
    func folderNoteChipProgressPillRetina2xAlignment() throws {
        func verticalInkSpan2x(
            in rep: NSBitmapImageRep,
            xMinPt: CGFloat,
            xMaxPt: CGFloat,
            bgPt: NSPoint
        ) throws -> (minY: Int, maxY: Int, midY: Double) {
            let data = try #require(rep.bitmapData)
            let pw = rep.pixelsWide
            let ph = rep.pixelsHigh
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bgX = max(0, min(pw - 1, Int(round(bgPt.x * 2.0))))
            let bgY = max(0, min(ph - 1, Int(round(bgPt.y * 2.0))))
            let bgOff = bgY * bpr + bgX * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])
            let xStart = max(0, min(pw - 1, Int(floor(xMinPt * 2.0))))
            let xEnd = max(xStart, min(pw - 1, Int(ceil(xMaxPt * 2.0))))
            var lo = Int.max
            var hi = Int.min
            for x in xStart...xEnd {
                for y in 4...(ph - 5) {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 45 && data[off + 3] > 60 {
                        lo = min(lo, y)
                        hi = max(hi, y)
                    }
                }
            }
            #expect(lo <= hi)
            return (lo, hi, Double(lo + hi) / 2.0)
        }

        let cases: [FolderNote] = [
            FolderNote(
                text: "Release Checklist",
                color: nil,
                checklist: [
                    FolderNoteChecklistItem(text: "Build", isDone: true),
                    FolderNoteChecklistItem(text: "Sign", isDone: false),
                    FolderNoteChecklistItem(text: "Ship", isDone: false),
                ]
            ),
            FolderNote(
                text: "Sprint QA",
                color: .blue,
                checklist: [
                    FolderNoteChecklistItem(text: "Smoke", isDone: true),
                    FolderNoteChecklistItem(text: "Verify", isDone: true),
                ]
            ),
        ]

        for note in cases {
            let chip = FolderNoteChipButton(frame: NSRect(x: 0, y: 0, width: 176, height: 22))
            chip.configure(note: note)

            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: Int(chip.bounds.width * 2),
                    pixelsHigh: Int(chip.bounds.height * 2),
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )
            )
            rep.size = chip.bounds.size

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            AppState.shared.resolvedTheme.surfaceRaised.setFill()
            chip.bounds.fill()
            chip.draw(chip.bounds)
            NSGraphicsContext.restoreGraphicsState()

            let pillFrame = chip.lastProgressPillFrameForTesting
            #expect(pillFrame.width > 16)
            #expect(pillFrame.maxX <= chip.bounds.maxX)

            let bgPt = NSPoint(x: max(20, pillFrame.minX - 2.5), y: chip.bounds.midY)
            let leadingSpan = try verticalInkSpan2x(in: rep, xMinPt: 6, xMaxPt: 18, bgPt: bgPt)
            let titleSpan = try verticalInkSpan2x(in: rep, xMinPt: 22, xMaxPt: pillFrame.minX - 4, bgPt: bgPt)
            let pillSpan = try verticalInkSpan2x(in: rep, xMinPt: pillFrame.minX + 1, xMaxPt: pillFrame.maxX - 1, bgPt: bgPt)

            #expect(abs(leadingSpan.midY - titleSpan.midY) <= 1.0)
            #expect(abs(titleSpan.midY - pillSpan.midY) <= 1.0)
        }
    }

    @MainActor
    @Test("InlineNewFileFormatBar custom-drawn chips maintain @2x optical centering and row baseline alignment")
    func inlineNewFileFormatBarChipsOpticalAlignment2x() throws {
        _ = NSApplication.shared

        let bar = InlineNewFileFormatBar(frame: .zero)
        bar.selectedPreset = .md
        let pref = bar.preferredSize
        bar.frame = NSRect(origin: .zero, size: pref)
        bar.layoutSubtreeIfNeeded()

        #expect(bar.chipCountForTesting == NewFileFormatPreset.allCases.count)
        #expect(bar.acceptsFirstResponder == false)

        var chipMidYs: [Double] = []
        for preset in NewFileFormatPreset.allCases {
            let chip = try #require(bar.chipViewForTesting(preset))
            #expect(chip.refusesFirstResponder == true)
            #expect(chip.acceptsFirstResponder == false)
            #expect(chip.toolTip?.contains(".\(preset.fileExtension)") == true)

            let pw = Int(chip.bounds.width * 2)
            let ph = Int(chip.bounds.height * 2)
            #expect(pw > 20)
            #expect(ph > 20)

            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )
            )
            rep.size = chip.bounds.size

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            AppState.shared.resolvedTheme.surfaceRaised.setFill()
            chip.bounds.fill()
            chip.draw(chip.bounds)
            NSGraphicsContext.restoreGraphicsState()

            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            // Sample interior fill background inside the rounded chip border.
            let bgOff = 4 * bpr + 4 * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            var minX = Int.max
            var maxX = Int.min
            var minY = Int.max
            var maxY = Int.min
            for x in 4..<(pw - 4) {
                for y in 4..<(ph - 4) {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 45 && data[off + 3] > 60 {
                        minX = min(minX, x)
                        maxX = max(maxX, x)
                        minY = min(minY, y)
                        maxY = max(maxY, y)
                    }
                }
            }
            #expect(minX <= maxX)
            #expect(minY <= maxY)

            let leftMargin = minX
            let rightMargin = (pw - 1) - maxX
            #expect(abs(leftMargin - rightMargin) <= 2)

            let textMidY = Double(minY + maxY) / 2.0
            let chipMidY = Double(ph - 1) / 2.0
            #expect(abs(textMidY - chipMidY) <= 1.0)
            chipMidYs.append(textMidY)
        }

        if let lo = chipMidYs.min(), let hi = chipMidYs.max() {
            #expect((hi - lo) <= 1.0)
        }
    }

    @MainActor
    @Test("AboutThisMacView Mac Pass switcher, export pills, and Checkup badge maintain Retina 2x optical centering")
    func aboutThisMacPassControlsRetina2xOpticalAlignment() throws {
        _ = NSApplication.shared

        func render2x(_ view: NSView) throws -> NSBitmapImageRep {
            let size = view.bounds.size
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: max(2, Int(ceil(size.width * 2))),
                    pixelsHigh: max(2, Int(ceil(size.height * 2))),
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = size

            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
            let cg = ctx.cgContext
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            AppState.shared.resolvedTheme.surfaceBackground.setFill()
            view.bounds.fill()

            cg.saveGState()
            if !view.isFlipped {
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: 1, y: -1)
            }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: view.isFlipped)
            view.draw(view.bounds)
            cg.restoreGState()
            return rep
        }

        func analyzeClusters(
            in rep: NSBitmapImageRep,
            minX: Int,
            maxX: Int,
            xInset: Int = 8,
            yPad: Int = 6
        ) throws -> (clusters: [(minX: Int, maxX: Int, minY: Int, maxY: Int)], midTargetY: Double) {
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let ph = rep.pixelsHigh
            let bgX = min(rep.pixelsWide - 1, max(0, minX + xInset))
            let bgY = ph / 2
            let bgOff = bgY * bpr + bgX * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xStart = max(0, minX + xInset)
            let xEnd = min(rep.pixelsWide - 1, maxX - xInset)
            let yStart = min(ph - 1, max(0, yPad))
            let yEnd = max(yStart, ph - 1 - yPad)

            var colYs: [[Int]] = Array(repeating: [], count: max(0, xEnd - xStart + 1))
            for x in xStart...xEnd {
                var ys: [Int] = []
                for y in yStart...yEnd {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 90 && data[off + 3] > 60 {
                        ys.append(y)
                    }
                }
                colYs[x - xStart] = ys
            }

            var clusters: [(minX: Int, maxX: Int, minY: Int, maxY: Int)] = []
            var inCluster = false
            var startIdx = 0
            var gap = 0
            for (idx, ys) in colYs.enumerated() {
                if !ys.isEmpty {
                    if !inCluster {
                        startIdx = idx
                        inCluster = true
                    }
                    gap = 0
                } else if inCluster {
                    gap += 1
                    if gap >= 4 {
                        let endIdx = idx - gap
                        let allY = colYs[startIdx...endIdx].flatMap { $0 }
                        if let loY = allY.min(), let hiY = allY.max() {
                            clusters.append((xStart + startIdx, xStart + endIdx, loY, hiY))
                        }
                        inCluster = false
                    }
                }
            }
            if inCluster {
                let endIdx = colYs.count - 1
                let allY = colYs[startIdx...endIdx].flatMap { $0 }
                if let loY = allY.min(), let hiY = allY.max() {
                    clusters.append((xStart + startIdx, xStart + endIdx, loY, hiY))
                }
            }
            return (clusters, Double(ph - 1) / 2.0)
        }

        func mergeClusters(_ clusters: [(minX: Int, maxX: Int, minY: Int, maxY: Int)]) -> (minX: Int, maxX: Int, minY: Int, maxY: Int)? {
            guard let first = clusters.first else { return nil }
            return clusters.dropFirst().reduce(first) { acc, cur in
                (min(acc.minX, cur.minX), max(acc.maxX, cur.maxX), min(acc.minY, cur.minY), max(acc.maxY, cur.maxY))
            }
        }

        let aboutView = AboutThisMacView(frame: NSRect(x: 0, y: 0, width: 960, height: 680))
        let snapshot = SystemDiagnosticsSnapshot(
            hostName: "Test-Mac",
            userName: "alice",
            disk: DiskUsageSnapshot(volumeName: "Macintosh HD", totalBytes: 1_000_000_000_000, availableBytes: 50_000_000_000),
            battery: BatterySnapshot(hasBattery: true, chargePercent: 80, isCharging: false, isPluggedIn: true, conditionDescription: "Good"),
            memory: MemorySnapshot(
                physicalBytes: 32 * 1024 * 1024 * 1024,
                usedBytes: 16 * 1024 * 1024 * 1024,
                activeBytes: 8 * 1024 * 1024 * 1024,
                wiredBytes: 4 * 1024 * 1024 * 1024,
                compressedBytes: 4 * 1024 * 1024 * 1024,
                freeBytes: 16 * 1024 * 1024 * 1024,
                swapUsedBytes: 0,
                swapTotalBytes: 2 * 1024 * 1024 * 1024,
                pressureLevel: .normal
            ),
            chipThermal: ChipThermalSnapshot(
                chipName: "Apple M3 Max",
                modelIdentifier: "Mac15,9",
                totalCores: 14,
                performanceCores: 10,
                efficiencyCores: 4,
                thermalState: .nominal
            ),
            displays: [],
            security: SecuritySnapshot(fileVault: .enabled, firewall: .enabled, sip: .enabled, gatekeeper: .enabled),
            software: SoftwareSnapshot(osVersionString: "Version 15.3", kernelVersion: "24.3.0")
        )
        aboutView.setLayoutMode(.macPass)
        aboutView.applySnapshot(snapshot)
        aboutView.layoutSubtreeIfNeeded()

        // 1. Header layoutModePill (Mac Pass / Classic) @2x optical centering
        let pill = aboutView.layoutModePillForTesting
        for selected in 0..<AboutMacLayoutMode.allCases.count {
            pill.selectedIndex = selected
            let rep = try render2x(pill)
            let segW = (pill.bounds.width - 4) / CGFloat(AboutMacLayoutMode.allCases.count)
            for idx in 0..<AboutMacLayoutMode.allCases.count {
                let sMinX = Int(round((2 + CGFloat(idx) * segW) * 2))
                let sMaxX = Int(round((2 + CGFloat(idx + 1) * segW) * 2)) - 1
                let analysis = try analyzeClusters(in: rep, minX: sMinX, maxX: sMaxX)
                #expect(analysis.clusters.count >= 2)
                if let icon = analysis.clusters.first,
                    let text = mergeClusters(Array(analysis.clusters.dropFirst()))
                {
                    let leftMargin = icon.minX - sMinX
                    let rightMargin = sMaxX - text.maxX
                    #expect(abs(leftMargin - rightMargin) <= 2)
                    let iconMidY = Double(icon.minY + icon.maxY) / 2.0
                    let textMidY = Double(text.minY + text.maxY) / 2.0
                    #expect(abs(iconMidY - textMidY) <= 0.5)
                    #expect(abs(textMidY - analysis.midTargetY) <= 1.0)
                }
            }
        }

        // 2. Mac Pass export pill buttons (Copy Picture, Save as PNG, Share) @2x optical centering
        for btn in [aboutView.copyPictureButtonForTesting, aboutView.savePNGButtonForTesting, aboutView.shareButtonForTesting] {
            let rep = try render2x(btn)
            let analysis = try analyzeClusters(in: rep, minX: 0, maxX: rep.pixelsWide - 1)
            #expect(analysis.clusters.count >= 2)
            if let icon = analysis.clusters.first,
                let text = mergeClusters(Array(analysis.clusters.dropFirst()))
            {
                let leftMargin = icon.minX
                let rightMargin = (rep.pixelsWide - 1) - text.maxX
                #expect(abs(leftMargin - rightMargin) <= 2)
                let iconMidY = Double(icon.minY + icon.maxY) / 2.0
                let textMidY = Double(text.minY + text.maxY) / 2.0
                #expect(abs(iconMidY - textMidY) <= 0.5)
                #expect(abs(textMidY - analysis.midTargetY) <= 1.0)
            }
        }

        // 3. Custom-drawn Checkup summary badge @2x optical centering
        let badge = aboutView.checkupBadgeViewForTesting
        let badgeRep = try render2x(badge)
        let badgeAnalysis = try analyzeClusters(in: badgeRep, minX: 0, maxX: badgeRep.pixelsWide - 1)
        #expect(badgeAnalysis.clusters.count >= 2)
        if let icon = badgeAnalysis.clusters.first,
            let text = mergeClusters(Array(badgeAnalysis.clusters.dropFirst()))
        {
            let leftMargin = icon.minX
            let rightMargin = (badgeRep.pixelsWide - 1) - text.maxX
            #expect(abs(leftMargin - rightMargin) <= 2)
            let iconMidY = Double(icon.minY + icon.maxY) / 2.0
            let textMidY = Double(text.minY + text.maxY) / 2.0
            #expect(abs(iconMidY - textMidY) <= 0.5)
            #expect(abs(textMidY - badgeAnalysis.midTargetY) <= 1.0)
        }
    }

    @MainActor
    @Test("FileIconTileActionButton info.circle and ellipsis hover pills stay optically centered at Retina 2x")
    func fileIconTileActionButtonRetina2xOpticalCentering() throws {
        func renderButton2x(_ button: FileIconTileActionButton) throws -> NSBitmapImageRep {
            let size = button.bounds.size
            let pw = max(2, Int(ceil(size.width * 2)))
            let ph = max(2, Int(ceil(size.height * 2)))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
            NSGraphicsContext.current = ctx
            button.draw(button.bounds)
            NSGraphicsContext.restoreGraphicsState()
            return rep
        }

        func symbolInkCenter2x(in rep: NSBitmapImageRep) throws -> (midX: Double, midY: Double) {
            let w = rep.pixelsWide
            let h = rep.pixelsHigh
            // Sample pill interior (excluding outer 4px circular border ring)
            let centerBg = try #require(rep.colorAt(x: w / 2, y: 6)?.usingColorSpace(.deviceRGB))
            var minX = w
            var maxX = -1
            var minY = h
            var maxY = -1
            for y in 6..<(h - 6) {
                for x in 6..<(w - 6) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    let delta =
                        abs(c.redComponent - centerBg.redComponent)
                        + abs(c.greenComponent - centerBg.greenComponent)
                        + abs(c.blueComponent - centerBg.blueComponent)
                    if delta > 0.08 {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }
            #expect(maxX >= minX && maxY >= minY)
            return (Double(minX + maxX) / 2.0, Double(minY + maxY) / 2.0)
        }

        let infoBtn = FileIconTileActionButton(
            symbolName: "info.circle",
            pointSize: 12,
            weight: .medium,
            accessibilityLabel: "Preview folder in Inspector"
        )
        let moreBtn = FileIconTileActionButton(
            symbolName: "ellipsis",
            pointSize: 11.5,
            weight: .semibold,
            accessibilityLabel: "Show actions menu"
        )

        for btn in [infoBtn, moreBtn] {
            let rep = try renderButton2x(btn)
            let center = try symbolInkCenter2x(in: rep)
            let targetMidX = Double(rep.pixelsWide - 1) / 2.0
            let targetMidY = Double(rep.pixelsHigh - 1) / 2.0
            #expect(abs(center.midY - targetMidY) <= 0.5)
            #expect(abs(center.midX - targetMidX) <= 1.0)
        }
    }

    @MainActor
    @Test("PathBarSuggestionPopoverController rows preserve Retina 2x optical centering across icons, labels, and badges")
    func pathBarSuggestionPopoverOpticalAlignment2x() throws {
        func renderComposite2x(_ root: NSView, bgColor: NSColor) throws -> NSBitmapImageRep {
            let size = root.bounds.size
            let pw = max(2, Int(ceil(size.width * 2)))
            let ph = max(2, Int(ceil(size.height * 2)))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = size

            func drawNode(_ view: NSView, in cg: CGContext, parentFlipped: Bool, parentH: CGFloat) {
                guard !view.isHidden, view.bounds.width > 0, view.bounds.height > 0 else { return }
                cg.saveGState()
                let f = view.frame
                let topY = parentFlipped ? f.origin.y : (parentH - f.maxY)
                cg.translateBy(x: f.origin.x, y: topY)

                cg.saveGState()
                if !view.isFlipped {
                    cg.translateBy(x: 0, y: f.height)
                    cg.scaleBy(x: 1, y: -1)
                }
                let prevCtx = NSGraphicsContext.current
                NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: view.isFlipped)
                view.draw(view.bounds)
                NSGraphicsContext.current = prevCtx
                cg.restoreGState()

                for sub in view.subviews {
                    drawNode(sub, in: cg, parentFlipped: view.isFlipped, parentH: view.bounds.height)
                }
                cg.restoreGState()
            }

            NSGraphicsContext.saveGraphicsState()
            let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
            let cg = ctx.cgContext
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            bgColor.setFill()
            root.bounds.fill()
            for sub in root.subviews {
                drawNode(sub, in: cg, parentFlipped: root.isFlipped, parentH: root.bounds.height)
            }
            NSGraphicsContext.restoreGraphicsState()
            return rep
        }

        func span2x(in rep: NSBitmapImageRep, xMinPt: CGFloat, xMaxPt: CGFloat, yMinPt: CGFloat, yMaxPt: CGFloat, bgPt: NSPoint) throws -> (
            minY: Double, maxY: Double, midY: Double
        ) {
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bx = min(rep.pixelsWide - 1, max(0, Int(round(bgPt.x * 2))))
            let by = min(rep.pixelsHigh - 1, max(0, Int(round(bgPt.y * 2))))
            let bgOff = by * bpr + bx * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xLo = max(0, Int(floor(xMinPt * 2)))
            let xHi = min(rep.pixelsWide - 1, Int(ceil(xMaxPt * 2)))
            let yLo = max(0, Int(floor(yMinPt * 2)))
            let yHi = min(rep.pixelsHigh - 1, Int(ceil(yMaxPt * 2)))
            var lo = Int.max
            var hi = Int.min
            for x in xLo...xHi {
                for y in yLo...yHi {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 80 && data[off + 3] > 60 {
                        lo = min(lo, y)
                        hi = max(hi, y)
                    }
                }
            }
            #expect(lo <= hi)
            return (Double(lo), Double(hi), Double(lo + hi) / 2.0)
        }

        let sampleItems = [
            PathBarSuggestionItem(
                id: "dir:docs",
                title: "Documents",
                subtitle: "~/Documents",
                completionText: "~/Documents/",
                symbolName: "folder.fill",
                badge: "Folder",
                score: 900,
                kind: .directory(URL(fileURLWithPath: "/tmp/Documents", isDirectory: true))
            ),
            PathBarSuggestionItem(
                id: "cmd:terminal",
                title: "terminal",
                subtitle: "Open terminal in current folder",
                completionText: "terminal",
                symbolName: "terminal",
                badge: "Command",
                score: 850,
                kind: .command(
                    PathBarCommandSuggestion(
                        id: "cmd:terminal",
                        command: "terminal",
                        displayName: "Terminal",
                        subtitle: "Open terminal in current folder",
                        symbolName: "terminal",
                        badge: "Command",
                        score: 850,
                        kind: .terminal
                    )
                )
            ),
        ]

        let controller = PathBarSuggestionPopoverController(items: sampleItems, selectedIndex: 0, width: 380)
        _ = controller.view
        controller.view.layoutSubtreeIfNeeded()

        let rows = controller.rowViewsForTesting
        #expect(rows.count == 2)
        let theme = AppState.shared.resolvedTheme

        for row in rows {
            let rep = try renderComposite2x(row, bgColor: theme.surfaceRaised)
            let iconSpan = try span2x(
                in: rep,
                xMinPt: 8,
                xMaxPt: 24,
                yMinPt: 2,
                yMaxPt: row.bounds.height - 2,
                bgPt: NSPoint(x: 2, y: 2)
            )
            let titleSpan = try span2x(
                in: rep,
                xMinPt: 30,
                xMaxPt: 110,
                yMinPt: 2,
                yMaxPt: row.bounds.height - 2,
                bgPt: NSPoint(x: 2, y: 2)
            )
            #expect(abs(iconSpan.midY - titleSpan.midY) <= 1.0)
        }
    }

    @MainActor
    @Test("DirectoryHotlistPopover preserves Retina 2x optical centering across filter bar, group headers, paired rows, and footer pills")
    func directoryHotlistPopoverRetina2xOpticalAlignment() throws {
        func renderComposite2x(_ root: NSView, bgColor: NSColor) throws -> NSBitmapImageRep {
            let size = root.bounds.size
            let pw = max(2, Int(ceil(size.width * 2)))
            let ph = max(2, Int(ceil(size.height * 2)))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pw,
                    pixelsHigh: ph,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = size

            func drawNode(_ view: NSView, in cg: CGContext, parentFlipped: Bool, parentH: CGFloat) {
                guard !view.isHidden, view.bounds.width > 0, view.bounds.height > 0 else { return }
                cg.saveGState()
                let f = view.frame
                let topY = parentFlipped ? f.origin.y : (parentH - f.maxY)
                cg.translateBy(x: f.origin.x, y: topY)

                cg.saveGState()
                if !view.isFlipped {
                    cg.translateBy(x: 0, y: f.height)
                    cg.scaleBy(x: 1, y: -1)
                }
                let prevCtx = NSGraphicsContext.current
                NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: view.isFlipped)
                view.draw(view.bounds)
                NSGraphicsContext.current = prevCtx
                cg.restoreGState()

                for sub in view.subviews {
                    drawNode(sub, in: cg, parentFlipped: view.isFlipped, parentH: view.bounds.height)
                }
                cg.restoreGState()
            }

            NSGraphicsContext.saveGraphicsState()
            let ctx = try #require(NSGraphicsContext(bitmapImageRep: rep))
            let cg = ctx.cgContext
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            bgColor.setFill()
            root.bounds.fill()

            cg.saveGState()
            if !root.isFlipped {
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: 1, y: -1)
            }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: root.isFlipped)
            root.draw(root.bounds)
            cg.restoreGState()

            for sub in root.subviews {
                drawNode(sub, in: cg, parentFlipped: root.isFlipped, parentH: root.bounds.height)
            }
            NSGraphicsContext.restoreGraphicsState()
            return rep
        }

        func span2x(
            in rep: NSBitmapImageRep,
            xMinPt: CGFloat,
            xMaxPt: CGFloat,
            yMinPt: CGFloat,
            yMaxPt: CGFloat,
            bgPt: NSPoint
        ) throws -> (minY: Double, maxY: Double, midY: Double) {
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bx = min(rep.pixelsWide - 1, max(0, Int(round(bgPt.x * 2))))
            let by = min(rep.pixelsHigh - 1, max(0, Int(round(bgPt.y * 2))))
            let bgOff = by * bpr + bx * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xLo = max(0, Int(floor(xMinPt * 2)))
            let xHi = min(rep.pixelsWide - 1, Int(ceil(xMaxPt * 2)))
            let yLo = max(0, Int(floor(yMinPt * 2)))
            let yHi = min(rep.pixelsHigh - 1, Int(ceil(yMaxPt * 2)))
            var lo = Int.max
            var hi = Int.min
            for x in xLo...xHi {
                for y in yLo...yHi {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 60 && data[off + 3] > 60 {
                        lo = min(lo, y)
                        hi = max(hi, y)
                    }
                }
            }
            #expect(lo <= hi)
            return (Double(lo), Double(hi), Double(lo + hi) / 2.0)
        }

        func assertPillButtonAligned2x(_ btn: GotooPillButton, bgColor: NSColor) throws {
            let rep = try renderComposite2x(btn, bgColor: bgColor)
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let ph = rep.pixelsHigh
            let xInset = 10
            let yPad = ph >= 44 ? 10 : 8
            let bgX = min(rep.pixelsWide - 1, xInset)
            let bgY = ph / 2
            let bgOff = bgY * bpr + bgX * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xStart = xInset
            let xEnd = max(xStart, rep.pixelsWide - 1 - xInset)
            let yStart = yPad
            let yEnd = max(yStart, ph - 1 - yPad)

            var colYs: [[Int]] = Array(repeating: [], count: max(0, xEnd - xStart + 1))
            for x in xStart...xEnd {
                var ys: [Int] = []
                for y in yStart...yEnd {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 90 && data[off + 3] > 60 {
                        ys.append(y)
                    }
                }
                colYs[x - xStart] = ys
            }

            var clusters: [(minX: Int, maxX: Int, minY: Int, maxY: Int)] = []
            var inCluster = false
            var startIdx = 0
            var gap = 0
            for (idx, ys) in colYs.enumerated() {
                if !ys.isEmpty {
                    if !inCluster {
                        startIdx = idx
                        inCluster = true
                    }
                    gap = 0
                } else if inCluster {
                    gap += 1
                    if gap >= 4 {
                        let endIdx = idx - gap
                        let allY = colYs[startIdx...endIdx].flatMap { $0 }
                        if let loY = allY.min(), let hiY = allY.max() {
                            clusters.append((xStart + startIdx, xStart + endIdx, loY, hiY))
                        }
                        inCluster = false
                    }
                }
            }
            if inCluster {
                let endIdx = colYs.count - 1
                let allY = colYs[startIdx...endIdx].flatMap { $0 }
                if let loY = allY.min(), let hiY = allY.max() {
                    clusters.append((xStart + startIdx, xStart + endIdx, loY, hiY))
                }
            }

            let btnLabel = "\(btn.title) (\(btn.symbolName ?? "none"))"
            #expect(clusters.count >= 2, "Expected icon and text clusters for \(btnLabel)")
            let midTargetY = Double(ph - 1) / 2.0
            if let icon = clusters.first,
                let firstText = clusters.dropFirst().first
            {
                let text = clusters.dropFirst().dropFirst().reduce(firstText) { acc, cur in
                    (min(acc.minX, cur.minX), max(acc.maxX, cur.maxX), min(acc.minY, cur.minY), max(acc.maxY, cur.maxY))
                }
                let leftMargin = icon.minX
                let rightMargin = (rep.pixelsWide - 1) - text.maxX
                let iconMidY = Double(icon.minY + icon.maxY) / 2.0
                let textMidY = Double(text.minY + text.maxY) / 2.0
                let metrics =
                    "icon=(\(icon.minY)...\(icon.maxY), mid=\(iconMidY)), "
                    + "text=(\(text.minY)...\(text.maxY), mid=\(textMidY)), "
                    + "pixelsHigh=\(ph), midTargetY=\(midTargetY)"
                #expect(
                    abs(leftMargin - rightMargin) <= 2,
                    "Horizontal centering mismatch for \(btnLabel): left=\(leftMargin), right=\(rightMargin), \(metrics)"
                )
                #expect(abs(iconMidY - textMidY) <= 0.5, "Icon/text optical midline mismatch for \(btnLabel): \(metrics)")
                #expect(abs(textMidY - midTargetY) <= 1.0, "Vertical centering mismatch for \(btnLabel): \(metrics)")
            }
        }

        let groupID = UUID()
        let popover = DirectoryHotlistPopover()
        popover.entriesProvider = {
            [
                .group(id: groupID, title: "Deploy"),
                .item(title: "Build Pair", primaryPath: "/tmp/src", targetPath: "/tmp/dst", groupID: groupID),
                .separator(),
                .item(title: "Notes", primaryPath: "/tmp/notes"),
            ]
        }
        popover.serversProvider = { [] }
        popover.reloadEntries()
        popover.setFilterQueryForTesting("")
        popover.filterFieldForTesting.stringValue = "搜索Abc"
        popover.contentView?.layoutSubtreeIfNeeded()

        let theme = AppState.shared.resolvedTheme

        // 1. Filter container: icon + text field optical alignment @2x (<= 1.0px)
        let filterBox = popover.filterContainerForTesting
        filterBox.layoutSubtreeIfNeeded()
        let filterRep = try renderComposite2x(filterBox, bgColor: theme.controlBg)
        let filterIconSpan = try span2x(
            in: filterRep,
            xMinPt: 8,
            xMaxPt: 30,
            yMinPt: 2,
            yMaxPt: filterBox.bounds.height - 2,
            bgPt: NSPoint(x: 3, y: 3)
        )
        let filterTextSpan = try span2x(
            in: filterRep,
            xMinPt: 34,
            xMaxPt: 180,
            yMinPt: 2,
            yMaxPt: filterBox.bounds.height - 2,
            bgPt: NSPoint(x: 3, y: 3)
        )
        #expect(abs(filterIconSpan.midY - filterTextSpan.midY) <= 1.0)

        // 2. Group header cell (row 0): icon + title optical alignment @2x (<= 1.0px, even with descenders)
        let table = popover.tableForTesting
        table.layoutSubtreeIfNeeded()
        let groupCell = try #require(popover.tableView(table, viewFor: table.tableColumns.first, row: 0))
        groupCell.frame = NSRect(x: 0, y: 0, width: 520, height: 24)
        groupCell.layoutSubtreeIfNeeded()
        let groupRep = try renderComposite2x(groupCell, bgColor: theme.surfaceRaised)
        let groupIcon = try span2x(in: groupRep, xMinPt: 12, xMaxPt: 30, yMinPt: 2, yMaxPt: 22, bgPt: NSPoint(x: 2, y: 2))
        let groupTitle = try span2x(in: groupRep, xMinPt: 33, xMaxPt: 180, yMinPt: 2, yMaxPt: 22, bgPt: NSPoint(x: 2, y: 2))
        #expect(abs(groupIcon.midY - groupTitle.midY) <= 1.0)

        // 3. Paired item cell (row 1): icon + title optical alignment @2x (<= 1.0px)
        let itemCell = try #require(popover.tableView(table, viewFor: table.tableColumns.first, row: 1))
        itemCell.frame = NSRect(x: 0, y: 0, width: 520, height: 40)
        itemCell.layoutSubtreeIfNeeded()
        let itemRep = try renderComposite2x(itemCell, bgColor: theme.surfaceRaised)
        let itemIcon = try span2x(in: itemRep, xMinPt: 12, xMaxPt: 34, yMinPt: 2, yMaxPt: 22, bgPt: NSPoint(x: 2, y: 2))
        let itemTitle = try span2x(in: itemRep, xMinPt: 37, xMaxPt: 180, yMinPt: 2, yMaxPt: 22, bgPt: NSPoint(x: 2, y: 2))
        #expect(abs(itemIcon.midY - itemTitle.midY) <= 1.0)

        // 4. Footer pill buttons: icon + label optical alignment @2x (<= 0.5px)
        for btn in [popover.addFolderButtonForTesting, popover.addPairButtonForTesting, popover.configureButtonForTesting] {
            btn.layoutSubtreeIfNeeded()
            try assertPillButtonAligned2x(btn, bgColor: theme.surfaceRaised)
        }
    }
}
