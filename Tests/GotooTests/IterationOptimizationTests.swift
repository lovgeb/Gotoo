import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

private final class AtomicIntBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int = 0

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }

    func get() -> Int {
        lock.withLock { value }
    }

    func reset() {
        lock.withLock { value = 0 }
    }
}

@Suite("Iteration Optimization Tests")
struct IterationOptimizationTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-iter-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private func runTool(
        _ executable: String,
        args: [String],
        environment: [String: String]? = nil
    ) throws -> (status: Int32, stdout: Data, stderr: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        if let environment {
            var env = ProcessInfo.processInfo.environment
            for (k, v) in environment {
                env[k] = v
            }
            process.environment = env
        }
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let outData = try out.fileHandleForReading.readToEnd() ?? Data()
        let errData = try err.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        return (process.terminationStatus, outData, errData)
    }

    // MARK: - Milestone 2.1: FolderSyncService Overwrite Safety, Rollback & Prefix Boundary

    @Test("FolderSyncService preserves existing target on failed source copy and rolls back successful overwrite via TransactionJournal")
    func folderSyncOverwriteSafetyAndRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let left = dir.appendingPathComponent("Left", isDirectory: true)
        let right = dir.appendingPathComponent("Right", isDirectory: true)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)

        // 1. Failed-source overwrite safety: source disappears after scan before execute
        let failingSrc = left.appendingPathComponent("important.txt")
        let protectedDst = right.appendingPathComponent("important.txt")
        try Data("new-left-payload".utf8).write(to: failingSrc)
        try Data("existing-right-payload".utf8).write(to: protectedDst)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3600)],
            ofItemAtPath: protectedDst.path
        )

        let scannedFail = FolderSyncService.scan(
            leftRoot: left,
            rightRoot: right,
            options: FolderSyncOptions(mode: .updateRight)
        )
        #expect(scannedFail.count == 1)
        #expect(scannedFail[0].action == .copyToRight)

        // Remove source before execute to simulate read failure
        try FileManager.default.removeItem(at: failingSrc)
        let failResult = FolderSyncService.execute(items: scannedFail, leftRoot: left, rightRoot: right)
        #expect(failResult.succeeded == 0)
        #expect(failResult.failed == 1)
        #expect(!failResult.errors.isEmpty)
        #expect(FileManager.default.fileExists(atPath: protectedDst.path))
        #expect(try String(contentsOf: protectedDst, encoding: .utf8) == "existing-right-payload")

        // 2. Successful overwrite sync + TransactionJournal full rollback restores original destination
        let leftReport = left.appendingPathComponent("report.txt")
        let rightReport = right.appendingPathComponent("report.txt")
        try Data("v2-from-left".utf8).write(to: leftReport)
        try Data("v1-original-right".utf8).write(to: rightReport)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3600)],
            ofItemAtPath: rightReport.path
        )

        let scannedOK = FolderSyncService.scan(
            leftRoot: left,
            rightRoot: right,
            options: FolderSyncOptions(mode: .updateRight)
        ).filter { $0.relativePath == "report.txt" }
        #expect(scannedOK.count == 1)
        #expect(scannedOK[0].action == .copyToRight)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("sync_rollback.sqlite"))
        let journal = TransactionJournal(database: db)
        let okResult = FolderSyncService.execute(items: scannedOK, leftRoot: left, rightRoot: right, journal: journal)
        #expect(okResult.succeeded == 1)
        #expect(okResult.failed == 0)
        let txID = try #require(okResult.transactionID)
        #expect(try String(contentsOf: rightReport, encoding: .utf8) == "v2-from-left")

        switch journal.rollback(transactionID: txID) {
        case .success:
            break
        case .failure(let err):
            Issue.record("FolderSync rollback failed: \(err.message)")
        }
        #expect(try String(contentsOf: rightReport, encoding: .utf8) == "v1-original-right")
        #expect(try String(contentsOf: leftReport, encoding: .utf8) == "v2-from-left")
    }

    @Test("FolderSyncService respects trailing-slash basePath boundary for sibling directories sharing a string prefix")
    func folderSyncPrefixBoundaryForSiblings() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let rootA = dir.appendingPathComponent("Project", isDirectory: true)
        let rootB = dir.appendingPathComponent("ProjectBackup", isDirectory: true)
        try FileManager.default.createDirectory(at: rootA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rootB, withIntermediateDirectories: true)

        try Data("a".utf8).write(to: rootA.appendingPathComponent("alpha.txt"))
        try Data("b".utf8).write(to: rootB.appendingPathComponent("beta.txt"))

        let items = FolderSyncService.scan(
            leftRoot: rootA,
            rightRoot: rootB,
            options: FolderSyncOptions(mode: .twoWay)
        )
        #expect(items.count == 2)
        #expect(items.contains(where: { $0.relativePath == "alpha.txt" && $0.action == .copyToRight }))
        #expect(items.contains(where: { $0.relativePath == "beta.txt" && $0.action == .copyToLeft }))
    }

    @Test("FolderSyncService rejects symlinked directories, target file symlinks, trash-through-symlink, and traversal relativePaths")
    func folderSyncRejectsSymlinksAndTraversalPaths() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let left = dir.appendingPathComponent("Left", isDirectory: true)
        let right = dir.appendingPathComponent("Right", isDirectory: true)
        let outside = dir.appendingPathComponent("Outside", isDirectory: true)
        try fm.createDirectory(at: left, withIntermediateDirectories: true)
        try fm.createDirectory(at: right, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)

        let outsideSecret = outside.appendingPathComponent("secret.txt")
        let outsideCreated = outside.appendingPathComponent("injected.txt")
        try Data("outside-original".utf8).write(to: outsideSecret)

        // 1. Destination symlinked directory: Left has sub/secret.txt and sub/injected.txt, Right/sub -> Outside
        let leftSub = left.appendingPathComponent("sub", isDirectory: true)
        try fm.createDirectory(at: leftSub, withIntermediateDirectories: true)
        try Data("attacker-overwrite".utf8).write(to: leftSub.appendingPathComponent("secret.txt"))
        try Data("attacker-create".utf8).write(to: leftSub.appendingPathComponent("injected.txt"))
        try fm.createSymbolicLink(at: right.appendingPathComponent("sub"), withDestinationURL: outside)

        let scannedDirEscape = FolderSyncService.scan(
            leftRoot: left,
            rightRoot: right,
            options: FolderSyncOptions(mode: .updateRight)
        )
        #expect(scannedDirEscape.count == 2)
        let dirEscapeResult = FolderSyncService.execute(items: scannedDirEscape, leftRoot: left, rightRoot: right)
        #expect(dirEscapeResult.succeeded == 0)
        #expect(dirEscapeResult.failed == 2)
        #expect(dirEscapeResult.errors.count == 2)
        #expect(try String(contentsOf: outsideSecret, encoding: .utf8) == "outside-original")
        #expect(!fm.fileExists(atPath: outsideCreated.path))

        // 2. Target file symlink: Left has direct.txt, Right/direct.txt -> Outside/secret.txt
        try Data("overwrite-via-file-link".utf8).write(to: left.appendingPathComponent("direct.txt"))
        try fm.createSymbolicLink(at: right.appendingPathComponent("direct.txt"), withDestinationURL: outsideSecret)

        let fileLinkItem = FolderSyncItem(
            id: "direct.txt",
            relativePath: "direct.txt",
            status: .onlyLeft,
            action: .copyToRight,
            isIncluded: true,
            leftSize: 23,
            rightSize: nil,
            leftModified: Date(),
            rightModified: nil
        )
        let fileLinkResult = FolderSyncService.execute(items: [fileLinkItem], leftRoot: left, rightRoot: right)
        #expect(fileLinkResult.succeeded == 0)
        #expect(fileLinkResult.failed == 1)
        #expect(fileLinkResult.errors.count == 1)
        #expect(try String(contentsOf: outsideSecret, encoding: .utf8) == "outside-original")

        // 3. .trashRight and .trashLeft through symlinked directories must fail without trashing outside files
        try fm.createSymbolicLink(at: left.appendingPathComponent("linkOut"), withDestinationURL: outside)
        let trashRightItem = FolderSyncItem(
            id: "sub/secret.txt",
            relativePath: "sub/secret.txt",
            status: .onlyRight,
            action: .trashRight,
            isIncluded: true,
            leftSize: nil,
            rightSize: 16,
            leftModified: nil,
            rightModified: Date()
        )
        let trashLeftItem = FolderSyncItem(
            id: "linkOut/secret.txt",
            relativePath: "linkOut/secret.txt",
            status: .onlyLeft,
            action: .trashLeft,
            isIncluded: true,
            leftSize: 16,
            rightSize: nil,
            leftModified: Date(),
            rightModified: nil
        )
        let trashResult = FolderSyncService.execute(
            items: [trashRightItem, trashLeftItem],
            leftRoot: left,
            rightRoot: right
        )
        #expect(trashResult.succeeded == 0)
        #expect(trashResult.failed == 2)
        #expect(trashResult.errors.count == 2)
        #expect(fm.fileExists(atPath: outsideSecret.path))
        #expect(try String(contentsOf: outsideSecret, encoding: .utf8) == "outside-original")

        // 4. Invalid relativePath values ("..", ".", leading "/", empty, null byte) must be rejected
        let badPaths: [(String, FolderSyncAction)] = [
            ("../Outside/secret.txt", .copyToRight),
            ("../Outside/secret.txt", .trashRight),
            ("../Outside/secret.txt", .trashLeft),
            ("sub/../secret.txt", .copyToRight),
            ("./secret.txt", .copyToRight),
            ("/etc/passwd", .copyToRight),
            ("", .copyToRight),
            ("bad\0name.txt", .copyToRight),
        ]
        let badItems = badPaths.enumerated().map { idx, pair in
            FolderSyncItem(
                id: "bad-\(idx)",
                relativePath: pair.0,
                status: .onlyLeft,
                action: pair.1,
                isIncluded: true,
                leftSize: 10,
                rightSize: nil,
                leftModified: Date(),
                rightModified: nil
            )
        }
        let badPathResult = FolderSyncService.execute(items: badItems, leftRoot: left, rightRoot: right)
        #expect(badPathResult.succeeded == 0)
        #expect(badPathResult.failed == badItems.count)
        #expect(badPathResult.errors.count == badItems.count)
        #expect(try String(contentsOf: outsideSecret, encoding: .utf8) == "outside-original")

        // 5. Sync roots themselves accessed via symlinks (like /var -> /private/var) still sync regular files
        let leftAlias = dir.appendingPathComponent("LeftAlias")
        let rightAlias = dir.appendingPathComponent("RightAlias")
        try fm.createSymbolicLink(at: leftAlias, withDestinationURL: left)
        try fm.createSymbolicLink(at: rightAlias, withDestinationURL: right)
        let normalFile = left.appendingPathComponent("safe/hello.txt")
        try fm.createDirectory(at: normalFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("hello-safe".utf8).write(to: normalFile)

        let safeItem = FolderSyncItem(
            id: "safe/hello.txt",
            relativePath: "safe/hello.txt",
            status: .onlyLeft,
            action: .copyToRight,
            isIncluded: true,
            leftSize: 10,
            rightSize: nil,
            leftModified: Date(),
            rightModified: nil
        )
        let safeResult = FolderSyncService.execute(items: [safeItem], leftRoot: leftAlias, rightRoot: rightAlias)
        #expect(safeResult.succeeded == 1)
        #expect(safeResult.failed == 0)
        #expect(try String(contentsOf: right.appendingPathComponent("safe/hello.txt"), encoding: .utf8) == "hello-safe")
    }

    // MARK: - Milestone 2.2: ArchiveBrowseService Pipe Safety, Nil Preview, Dash Paths & Hardlinks

    @Test("ArchiveBrowseService returns nil on missing/corrupt preview, guards leading-dash paths, and parses hardlinks and >120 tar entries without deadlock")
    func archiveBrowseServiceRobustness() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Valid ZIP & TAR.GZ: missing member previewData returns nil (not empty Data())
        let src = dir.appendingPathComponent("Src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        let goodFile = src.appendingPathComponent("good.txt")
        try Data("hello-archive".utf8).write(to: goodFile)

        let zipURL = dir.appendingPathComponent("valid.zip")
        let tgzURL = dir.appendingPathComponent("valid.tar.gz")
        let entry = FileService.makeEntry(for: goodFile)
        #expect((try? FileService.compress([entry], to: zipURL, format: .zip).get()) != nil)
        #expect((try? FileService.compress([entry], to: tgzURL, format: .tarGz).get()) != nil)

        for archive in [zipURL, tgzURL] {
            let validPreview = ArchiveBrowseService.previewData(for: "good.txt", in: archive)
            #expect(validPreview == Data("hello-archive".utf8))
            #expect(ArchiveBrowseService.previewData(for: "missing_member.txt", in: archive) == nil)
        }

        // Corrupt archives must also return nil from previewData
        let corruptZip = dir.appendingPathComponent("corrupt.zip")
        let corruptTgz = dir.appendingPathComponent("corrupt.tar.gz")
        try Data("not-a-zip".utf8).write(to: corruptZip)
        try Data("not-a-tar-gz".utf8).write(to: corruptTgz)
        #expect(ArchiveBrowseService.previewData(for: "good.txt", in: corruptZip) == nil)
        #expect(ArchiveBrowseService.previewData(for: "good.txt", in: corruptTgz) == nil)

        // 2. Leading-dash paths: rejected for unzip, supported via -- for tar
        let extractZipDest = dir.appendingPathComponent("ExtractZipDash", isDirectory: true)
        if case .success = ArchiveBrowseService.extractSelected(["-dangerous.txt"], from: zipURL, to: extractZipDest) {
            Issue.record("Expected unzip extractSelected to reject leading '-' member path")
        }
        #expect(ArchiveBrowseService.previewData(for: "-dangerous.txt", in: zipURL) == nil)

        let dashSrc = dir.appendingPathComponent("DashSrc", isDirectory: true)
        try FileManager.default.createDirectory(at: dashSrc, withIntermediateDirectories: true)
        try Data("dash-payload".utf8).write(to: dashSrc.appendingPathComponent("-dashfile.txt"))
        let dashTar = dir.appendingPathComponent("dash.tar.gz")
        let dashRes = try runTool("/usr/bin/tar", args: ["-czf", dashTar.path, "-C", dashSrc.path, "--", "-dashfile.txt"])
        #expect(dashRes.status == 0)

        let dashEntries = try ArchiveBrowseService.listEntries(in: dashTar).get()
        #expect(dashEntries.contains(where: { $0.path == "-dashfile.txt" }))
        let dashPreview = ArchiveBrowseService.previewData(for: "-dashfile.txt", in: dashTar)
        #expect(dashPreview == Data("dash-payload".utf8))

        let dashOut = dir.appendingPathComponent("ExtractTarDash", isDirectory: true)
        let dashCount = try ArchiveBrowseService.extractSelected(["-dashfile.txt"], from: dashTar, to: dashOut).get()
        #expect(dashCount == 1)
        #expect(try String(contentsOf: dashOut.appendingPathComponent("-dashfile.txt"), encoding: .utf8) == "dash-payload")

        // 3. Hardlink (" link to ") parsing + >120 entries (no stdout/stderr pipe deadlock)
        let bulkSrc = dir.appendingPathComponent("BulkSrc", isDirectory: true)
        let bulkNested = bulkSrc.appendingPathComponent("bulk", isDirectory: true)
        try FileManager.default.createDirectory(at: bulkNested, withIntermediateDirectories: true)

        let targetFile = bulkSrc.appendingPathComponent("original_target.txt")
        let hardlinkFile = bulkSrc.appendingPathComponent("alias_hardlink.txt")
        try Data("hardlink-content".utf8).write(to: targetFile)
        try FileManager.default.linkItem(at: targetFile, to: hardlinkFile)

        for i in 0..<130 {
            let f = bulkNested.appendingPathComponent(String(format: "entry_%03d_with_longer_archive_member_name.txt", i))
            try Data("item-\(i)".utf8).write(to: f)
        }

        let bulkTar = dir.appendingPathComponent("bulk_hardlink.tar.gz")
        let bulkRes = try runTool("/usr/bin/tar", args: ["-czf", bulkTar.path, "-C", bulkSrc.path, "original_target.txt", "alias_hardlink.txt", "bulk"])
        #expect(bulkRes.status == 0)

        let listed = try ArchiveBrowseService.listEntries(in: bulkTar).get()
        #expect(listed.contains(where: { $0.path == "original_target.txt" }))
        #expect(listed.contains(where: { $0.path == "alias_hardlink.txt" }))
        #expect(!listed.contains(where: { $0.path.contains("link to") }))
        #expect(listed.filter { $0.parentPath == "bulk" }.count == 130)
    }

    @Test("ArchiveBrowseService rejects leading-hyphen RAR member paths before invoking external tools")
    func archiveBrowseServiceRejectsLeadingHyphenRarMemberPaths() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let rarURL = dir.appendingPathComponent("untrusted.rar")
        let upperRarURL = dir.appendingPathComponent("UNTRUSTED.RAR")
        let dest = dir.appendingPathComponent("ExtractRarDash", isDirectory: true)

        let cases: [(URL, [String])] = [
            (rarURL, ["-output-directory=."]),
            (rarURL, ["./-output-directory=."]),
            (upperRarURL, ["normal.txt", "-f"]),
        ]

        for (archiveURL, paths) in cases {
            let result = ArchiveBrowseService.extractSelected(paths, from: archiveURL, to: dest)
            switch result {
            case .success:
                Issue.record("Expected RAR extractSelected to reject leading '-' member paths: \(paths)")
            case .failure(let error):
                #expect(error.message == "不支持以 '-' 开头的 RAR 条目路径")
            }
            #expect(!FileManager.default.fileExists(atPath: dest.path))
        }
    }

    @Test("ArchiveBrowseService preserves non-ASCII UTF-8, glob-metacharacter, space, and 0-byte member paths in ZIP and TAR.GZ")
    func archiveBrowseServiceUTF8AndMetacharacterPaths() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("UTF8Src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)

        let zeroURL = src.appendingPathComponent("zero.txt")
        let spaceURL = src.appendingPathComponent("hello world.txt")
        let utf8URL = src.appendingPathComponent("报告 2026 🚀.txt")
        let bracketURL = src.appendingPathComponent("file[1].txt")
        try Data().write(to: zeroURL)
        try Data("space-content".utf8).write(to: spaceURL)
        try Data("中文表情内容 🚀".utf8).write(to: utf8URL)
        try Data("bracket-content".utf8).write(to: bracketURL)

        let entries = [zeroURL, spaceURL, utf8URL, bracketURL].map { FileService.makeEntry(for: $0) }
        let zipURL = dir.appendingPathComponent("utf8_meta.zip")
        let tgzURL = dir.appendingPathComponent("utf8_meta.tar.gz")
        #expect((try? FileService.compress(entries, to: zipURL, format: .zip).get()) != nil)
        #expect((try? FileService.compress(entries, to: tgzURL, format: .tarGz).get()) != nil)

        for archive in [zipURL, tgzURL] {
            let listed = try ArchiveBrowseService.listEntries(in: archive).get()
            let paths = Set(listed.map(\.path))
            #expect(paths == ["zero.txt", "hello world.txt", "报告 2026 🚀.txt", "file[1].txt"])

            #expect(ArchiveBrowseService.previewData(for: "zero.txt", in: archive) == Data())
            #expect(ArchiveBrowseService.previewData(for: "hello world.txt", in: archive) == Data("space-content".utf8))
            #expect(ArchiveBrowseService.previewData(for: "报告 2026 🚀.txt", in: archive) == Data("中文表情内容 🚀".utf8))
            #expect(ArchiveBrowseService.previewData(for: "file[1].txt", in: archive) == Data("bracket-content".utf8))

            let outDir = dir.appendingPathComponent("Out-\(archive.lastPathComponent)", isDirectory: true)
            let count = try ArchiveBrowseService.extractSelected(["报告 2026 🚀.txt", "file[1].txt"], from: archive, to: outDir).get()
            #expect(count == 2)
            #expect(try String(contentsOf: outDir.appendingPathComponent("报告 2026 🚀.txt"), encoding: .utf8) == "中文表情内容 🚀")
            #expect(try String(contentsOf: outDir.appendingPathComponent("file[1].txt"), encoding: .utf8) == "bracket-content")
        }
    }

    @Test("FileService.matchesGlob matches NSRegularExpression semantics on trailing CR/LF and embedded newlines")
    func fileServiceMatchesGlobNewlineParity() throws {
        func referenceGlob(_ name: String, pattern: String) -> Bool {
            let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            var regex = "^"
            for ch in trimmed {
                switch ch {
                case "*": regex += ".*"
                case "?": regex += "."
                default: regex += NSRegularExpression.escapedPattern(for: String(ch))
                }
            }
            regex += "$"
            guard let re = try? NSRegularExpression(pattern: regex, options: [.caseInsensitive]) else { return false }
            let range = NSRange(name.startIndex..<name.endIndex, in: name)
            return re.firstMatch(in: name, range: range) != nil
        }

        let cases: [(String, String, Bool)] = [
            ("foo\n", "*", true),
            ("foo\r", "*", true),
            ("foo\n", "foo", true),
            ("foo\r", "foo", true),
            ("foo\n", "foo*", true),
            ("foo\n", "*foo", true),
            ("line1\nline2", "*", false),
            ("line1\rline2", "line*", false),
        ]
        for (name, pattern, expected) in cases {
            let ref = referenceGlob(name, pattern: pattern)
            let actual = FileService.matchesGlob(name, pattern: pattern)
            #expect(ref == expected, "Reference mismatch for \(name.debugDescription) vs \(pattern.debugDescription)")
            #expect(actual == ref, "FileService.matchesGlob mismatch for \(name.debugDescription) vs \(pattern.debugDescription)")
        }
    }

    // MARK: - Milestone 2.3: FileService, FileColoringService & DirectoryWatcher

    @Test("FileService validates item names on rename and newFolderWithSelectionMoving, supports cancellable directory sizing and isLikelyTextPreview")
    func fileServiceValidationCancellableSizeAndTextPreview() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. rename(url:to:) rejects ".", "..", "a/b", "foo\0bar", empty/whitespace
        let sample = dir.appendingPathComponent("sample.txt")
        try Data("content".utf8).write(to: sample)
        for badName in [".", "..", "a/b", "foo\0bar", "", "   "] {
            if case .success = FileService.rename(url: sample, to: badName) {
                Issue.record("Expected rename to reject invalid name: \(badName.debugDescription)")
            }
        }
        #expect(FileManager.default.fileExists(atPath: sample.path))

        // 2. newFolderWithSelectionMoving validates name and returns exact moved (from, to) pairs
        let f1 = dir.appendingPathComponent("one.txt")
        let f2 = dir.appendingPathComponent("two.txt")
        try Data("111".utf8).write(to: f1)
        try Data("222".utf8).write(to: f2)
        let entries = [FileService.makeEntry(for: f1), FileService.makeEntry(for: f2)]

        for badFolder in [".", "..", "sub/dir", "bad\0dir", "  "] {
            if case .success = FileService.newFolderWithSelectionMoving(entries, in: dir, folderName: badFolder) {
                Issue.record("Expected newFolderWithSelectionMoving to reject invalid name: \(badFolder.debugDescription)")
            }
        }
        #expect(FileManager.default.fileExists(atPath: f1.path))

        guard case .success(let moveRes) = FileService.newFolderWithSelectionMoving(entries, in: dir, folderName: "Grouped") else {
            Issue.record("newFolderWithSelectionMoving failed for valid name")
            return
        }
        #expect(moveRes.folder.lastPathComponent == "Grouped")
        #expect(moveRes.moved.count == 2)
        #expect(!FileManager.default.fileExists(atPath: f1.path))
        #expect(!FileManager.default.fileExists(atPath: f2.path))
        #expect(try String(contentsOf: moveRes.moved[0].to, encoding: .utf8) == "111")
        #expect(try String(contentsOf: moveRes.moved[1].to, encoding: .utf8) == "222")

        // 3. calculateDirectorySize(at:isCancelled:) stops early on cancellation
        let sizeDir = dir.appendingPathComponent("SizeTree", isDirectory: true)
        try FileManager.default.createDirectory(at: sizeDir, withIntermediateDirectories: true)
        for i in 0..<25 {
            try Data(repeating: 0x41, count: 1024).write(to: sizeDir.appendingPathComponent("f_\(i).bin"))
        }

        let fullSize = FileService.calculateDirectorySize(at: sizeDir)
        #expect(fullSize.itemCount == 25)
        #expect(fullSize.bytes == 25 * 1024)

        let immediateCancelled = FileService.calculateDirectorySize(at: sizeDir, isCancelled: { true })
        #expect(immediateCancelled.itemCount == 0)
        #expect(immediateCancelled.bytes == 0)

        let seenCount = AtomicIntBox()
        let partialCancelled = FileService.calculateDirectorySize(
            at: sizeDir,
            isCancelled: {
                seenCount.increment() > 5
            })
        #expect(partialCancelled.itemCount < 25)
        #expect(partialCancelled.bytes < 25 * 1024)

        // 4. isLikelyTextPreview(for:)
        let swiftFile = dir.appendingPathComponent("Model.swift")
        let readmeFile = dir.appendingPathComponent("README")
        let extlessText = dir.appendingPathComponent("notes_without_ext")
        let emptyExtless = dir.appendingPathComponent("empty_no_ext")
        let pngFile = dir.appendingPathComponent("image.png")
        let binFile = dir.appendingPathComponent("archive.zip")
        try Data("struct A {}".utf8).write(to: swiftFile)
        try Data("# Readme".utf8).write(to: readmeFile)
        try Data("hello plain text".utf8).write(to: extlessText)
        try Data().write(to: emptyExtless)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: pngFile)
        try Data([0x50, 0x4B, 0x03, 0x04]).write(to: binFile)

        #expect(FileService.isLikelyTextPreview(for: swiftFile))
        #expect(FileService.isLikelyTextPreview(for: readmeFile))
        #expect(FileService.isLikelyTextPreview(for: extlessText))
        #expect(!FileService.isLikelyTextPreview(for: emptyExtless))
        #expect(!FileService.isLikelyTextPreview(for: pngFile))
        #expect(!FileService.isLikelyTextPreview(for: binFile))
        #expect(!FileService.isLikelyTextPreview(for: sizeDir))
    }

    @Test("FileColoringService rule cache preserves exact regex/extension/hex colors and evaluates 2,000 rows within budget")
    func fileColoringCacheEquivalenceAndBenchmark() {
        let now = Date()
        let rules: [FileColorRule] = [
            FileColorRule(
                name: "Disabled Rule",
                isEnabled: false,
                target: .any,
                extensions: ["swift"],
                textColorHex: "#FF0000",
                backgroundColorHex: nil
            ),
            FileColorRule(
                name: "Invalid Regex",
                isEnabled: true,
                target: .filesOnly,
                namePattern: "[unclosed",
                nameMatchMode: .regex,
                textColorHex: "#111111"
            ),
            FileColorRule(
                name: "Invoice Regex",
                isEnabled: true,
                target: .filesOnly,
                extensions: [".PDF", "pdf"],
                namePattern: #"^invoice_\d{4}"#,
                nameMatchMode: .regex,
                textColorHex: "#D97706",
                backgroundColorHex: "#FEF3C7"
            ),
            FileColorRule(
                name: "Source Code",
                isEnabled: true,
                target: .filesOnly,
                extensions: [".Swift", "TS"],
                namePattern: "View",
                nameMatchMode: .suffix,
                textColorHex: "#2563EB",
                backgroundColorHex: nil
            ),
            FileColorRule(
                name: "Folder Prefix",
                isEnabled: true,
                target: .foldersOnly,
                namePattern: "arch",
                nameMatchMode: .prefix,
                textColorHex: "#059669",
                backgroundColorHex: "#D1FAE5"
            ),
        ]

        let pdfEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/Invoice_2026.pdf"),
            isDirectory: false,
            fileSize: 1024,
            modificationDate: now
        )
        let swiftNonMatch = FileEntry(
            url: URL(fileURLWithPath: "/tmp/AppState.swift"),
            isDirectory: false,
            fileSize: 2048,
            modificationDate: now
        )
        let swiftView = FileEntry(
            url: URL(fileURLWithPath: "/tmp/SidebarView.swift"),
            name: "SidebarView.swift",
            isDirectory: false,
            fileSize: 2048,
            modificationDate: now
        )
        let archiveFolder = FileEntry(
            url: URL(fileURLWithPath: "/tmp/Archive2026"),
            isDirectory: true,
            modificationDate: now
        )
        let plainEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/notes.txt"),
            isDirectory: false,
            fileSize: 128,
            modificationDate: now
        )

        // Note: suffix match in FileColoringService checks entry.name.lowercased().hasSuffix(...)
        let viewNoExt = FileEntry(
            url: URL(fileURLWithPath: "/tmp/MainView.ts"),
            name: "MainView",
            isDirectory: false,
            fileSize: 512,
            modificationDate: now
        )

        let disabledColors = FileColoringService.resolveColors(for: pdfEntry, rules: rules, enabled: false, now: now)
        #expect(disabledColors.textColor == nil && disabledColors.backgroundColor == nil)

        let pdfColors = FileColoringService.resolveColors(for: pdfEntry, rules: rules, enabled: true, now: now)
        #expect(pdfColors.textColor == LocationColorPalette.nsColor(fromHex: "#D97706"))
        #expect(pdfColors.backgroundColor == LocationColorPalette.nsColor(fromHex: "#FEF3C7"))

        let viewColors = FileColoringService.resolveColors(for: viewNoExt, rules: rules, enabled: true, now: now)
        #expect(viewColors.textColor == LocationColorPalette.nsColor(fromHex: "#2563EB"))
        #expect(viewColors.backgroundColor == nil)

        let folderColors = FileColoringService.resolveColors(for: archiveFolder, rules: rules, enabled: true, now: now)
        #expect(folderColors.textColor == LocationColorPalette.nsColor(fromHex: "#059669"))

        let swiftNonMatchColors = FileColoringService.resolveColors(for: swiftNonMatch, rules: rules, enabled: true, now: now)
        #expect(swiftNonMatchColors.textColor == nil && swiftNonMatchColors.backgroundColor == nil)
        let swiftViewColors = FileColoringService.resolveColors(for: swiftView, rules: rules, enabled: true, now: now)
        #expect(swiftViewColors.textColor == nil && swiftViewColors.backgroundColor == nil)
        let plainColors = FileColoringService.resolveColors(for: plainEntry, rules: rules, enabled: true, now: now)
        #expect(plainColors.textColor == nil && plainColors.backgroundColor == nil)

        // Benchmark 2,000 row evaluations
        let sampleEntries = [pdfEntry, swiftNonMatch, viewNoExt, archiveFolder, plainEntry]
        var coloredCount = 0
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for i in 0..<2_000 {
                let res = FileColoringService.resolveColors(
                    for: sampleEntries[i % sampleEntries.count],
                    rules: rules,
                    enabled: true,
                    now: now
                )
                if res.textColor != nil {
                    coloredCount += 1
                }
            }
        }
        #expect(coloredCount == 1200)
        #expect(elapsed < .seconds(0.25), "2,000 FileColoringService evaluations took \(elapsed)")
    }

    @MainActor
    @Test("DirectoryWatcher rapid watch/stop lifecycle cancels pending work and fires no callbacks after stop")
    func directoryWatcherRapidWatchStopHygiene() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dirA = dir.appendingPathComponent("DirA", isDirectory: true)
        let dirB = dir.appendingPathComponent("DirB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let callbackCount = AtomicIntBox()
        do {
            let watcher = DirectoryWatcher()
            watcher.onChange = {
                callbackCount.increment()
            }

            watcher.watch(url: dirA)
            try Data("a1".utf8).write(to: dirA.appendingPathComponent("1.txt"))
            watcher.watch(url: dirB)
            try Data("b1".utf8).write(to: dirB.appendingPathComponent("2.txt"))
            watcher.watch(url: dirA)
            watcher.stop()

            // Mutate watched dirs after stop() and pump past debounce (0.18s) + rearm (0.25s)
            try Data("a2".utf8).write(to: dirA.appendingPathComponent("3.txt"))
            try Data("b2".utf8).write(to: dirB.appendingPathComponent("4.txt"))
            try await Task.sleep(for: .milliseconds(400))
            #expect(callbackCount.get() == 0)

            // Also ensure deinit while armed/mutating does not crash or fire stale callbacks
            watcher.watch(url: dirA)
            try Data("a3".utf8).write(to: dirA.appendingPathComponent("5.txt"))
        }

        try await Task.sleep(for: .milliseconds(400))
        #expect(callbackCount.get() == 0)
    }

    // MARK: - Milestone 3: AppState Multi-Pane Reset, Cloud Workspace Restore, Ghost-Diff Queue & Selection Undo

    @MainActor
    @Test("AppState.closeTab resets all panes when closing the last multi-pane tab")
    func appStateCloseTabLastTabResetsAllPanes() throws {
        let dir1 = try makeTempDir()
        let dir2 = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
        }

        let state = AppState(
            settingsURL: dir1.appendingPathComponent("settings.json"),
            initialSettings: UserSettings(),
            secretStore: InMemoryCloudSecretStore(),
            monitorVolumes: false
        )

        let tab = state.addTab(url: dir1, layout: .quartered, activate: true)
        #expect(state.tabs.count == 1)
        #expect(tab.panes.count == 4)

        let cloudAccountID = UUID()
        let serverID = UUID()
        for idx in 0..<tab.panes.count {
            let paneID = tab.panes[idx].id
            state.updatePane(id: paneID) { p in
                p.currentURL = idx == 0 ? dir1 : dir2
                p.backStack = [dir1]
                p.forwardStack = [dir2]
                p.isSearching = true
                p.searchQuery = "query-\(idx)"
                p.entries = [FileEntry(url: dir1, isDirectory: true)]
                p.selection = [dir1]
                p.activeServerID = serverID
                p.remotePath = "/srv/\(idx)"
                p.activeCloudAccountID = cloudAccountID
                p.cloudFolderID = "folder-\(idx)"
                p.cloudBreadcrumbs = [CloudBreadcrumb(id: "root", name: "Drive")]
                p.loadState = .failed(
                    source: .cloudDirectory(accountID: cloudAccountID, folderID: "folder-\(idx)"),
                    title: "读取云端目录失败",
                    message: "stale-error-\(idx)",
                    actions: [.retry]
                )
            }
        }

        state.closeTab(id: tab.id, force: true)
        #expect(state.tabs.count == 1)

        let resetTab = try #require(state.activeTab)
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(resetTab.customTitle == nil)
        #expect(!resetTab.isPinned)
        #expect(resetTab.panes.count == 4)
        for pane in resetTab.panes {
            #expect(pane.currentURL == home)
            #expect(pane.backStack.isEmpty)
            #expect(pane.forwardStack.isEmpty)
            #expect(!pane.isSearching)
            #expect(pane.searchQuery.isEmpty)
            #expect(pane.entries.isEmpty)
            #expect(pane.selection.isEmpty)
            #expect(pane.activeServerID == nil)
            #expect(pane.remotePath == nil)
            #expect(pane.activeCloudAccountID == nil)
            #expect(pane.cloudFolderID == nil)
            #expect(pane.cloudBreadcrumbs.isEmpty)
            #expect(pane.loadState == .idle)
        }
    }

    @MainActor
    @Test("AppState saves and restores cloud workspace and tab group URLs with missing-account fallback and legacy POSIX JSON support")
    func appStateCloudWorkspaceSaveAndRestore() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let localDir = dir.appendingPathComponent("LocalFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)

        let state = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: UserSettings(),
            secretStore: InMemoryCloudSecretStore(),
            monitorVolumes: false
        )

        let account = CloudDriveAccount(
            provider: .googleDrive,
            displayName: "Work GDrive",
            accountIdentifier: "work@example.com"
        )
        state.saveCloudAccount(account)

        let cloudURL = CloudLocationURL.make(provider: .googleDrive, accountID: account.id, remoteID: "folder-xyz")
        let tab = state.addTab(url: cloudURL, layout: .vertical, activate: true)
        #expect(tab.panes.count == 2)
        state.updatePane(id: tab.panes[0].id) { p in
            p.activeCloudAccountID = account.id
            p.cloudFolderID = "folder-xyz"
            p.cloudBreadcrumbs = [
                CloudBreadcrumb(id: account.rootFolderID, name: account.displayName),
                CloudBreadcrumb(id: "folder-xyz", name: "folder-xyz"),
            ]
        }
        state.updatePane(id: tab.panes[1].id) { p in
            p.currentURL = localDir
        }

        state.saveCurrentWorkspace(name: "CloudWS")
        state.saveTabGroup(name: "CloudTG")
        let ws = try #require(state.settings.workspaces.first(where: { $0.name == "CloudWS" }))
        let tg = try #require(state.settings.tabGroups.first(where: { $0.name == "CloudTG" }))
        #expect(ws.tabs.first?.panePaths.first == cloudURL.absoluteString)

        // Reset tabs and restore workspace with active account
        state.closeTab(id: tab.id, force: true)
        #expect(state.activeTab?.panes.first?.activeCloudAccountID == nil)

        state.activateWorkspace(id: ws.id)
        let restored = try #require(state.activeTab)
        #expect(restored.layout == .vertical)
        #expect(restored.panes.count == 2)
        #expect(restored.panes[0].currentURL == cloudURL)
        #expect(restored.panes[0].activeCloudAccountID == account.id)
        #expect(restored.panes[0].cloudFolderID == "folder-xyz")
        #expect(
            restored.panes[0].cloudBreadcrumbs == [
                CloudBreadcrumb(id: account.rootFolderID, name: "Work GDrive"),
                CloudBreadcrumb(id: "folder-xyz", name: "folder-xyz"),
            ])
        #expect(restored.panes[1].currentURL.standardizedFileURL == localDir.standardizedFileURL)
        #expect(restored.panes[1].activeCloudAccountID == nil)

        // Missing-account fallback when restoring saved tab group
        state.deleteCloudAccount(id: account.id)
        if let activeID = state.activeTabID {
            state.closeTab(id: activeID, force: true)
        }
        state.restoreTabGroup(id: tg.id)
        let fallbackTab = try #require(state.activeTab)
        #expect(fallbackTab.panes[0].currentURL == cloudURL)
        #expect(fallbackTab.panes[0].activeCloudAccountID == account.id)
        #expect(fallbackTab.panes[0].cloudFolderID == "folder-xyz")
        #expect(
            fallbackTab.panes[0].cloudBreadcrumbs == [
                CloudBreadcrumb(id: "folder-xyz", name: "folder-xyz")
            ])

        // Legacy POSIX-only SavedWorkspace JSON still decodes and activates cleanly
        let legacyJSON = """
            {"id":"11111111-1111-1111-1111-111111111111","name":"LegacyPOSIX","tabs":[{"layout":"单窗格","panePaths":["\(localDir.path)"],"viewModes":["列表"]}],"updatedAt":"2026-01-01T00:00:00Z"}
            """
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let legacyWS = try dec.decode(SavedWorkspace.self, from: Data(legacyJSON.utf8))
        state.updateSettings { $0.workspaces.append(legacyWS) }
        state.activateWorkspace(id: legacyWS.id)
        #expect(state.activeTab?.panes.first?.currentURL.standardizedFileURL == localDir.standardizedFileURL)
    }

    @MainActor
    @Test("MainWindowController queues concurrent Ghost-Diff plans, pops next synchronously on close, and skips stale queued plans")
    func mainWindowGhostDiffQueueAndStaleRevalidation() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let savedSettings = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(savedSettings)
            SettingsStore.save(savedSettings)
        }
        AppState.shared.updateSettings { settings in
            settings.ai.indexedRoots.append(dir.path)
        }

        let f1 = dir.appendingPathComponent("first.txt")
        let f2 = dir.appendingPathComponent("second.txt")
        let f3 = dir.appendingPathComponent("third.txt")
        let archive = dir.appendingPathComponent("Archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: f1)
        try Data("2".utf8).write(to: f2)
        try Data("3".utf8).write(to: f3)

        let plan1 = AIActionPlan(
            origin: .intentOmnibar,
            title: "Plan 1",
            summary: "First",
            operations: [AIFileOperation(kind: .move, sourceURL: f1, destinationURL: archive.appendingPathComponent("first.txt"), rationale: "p1")]
        )
        let plan2 = AIActionPlan(
            origin: .mcpAgent(clientName: "AgentTwo"),
            title: "Plan 2",
            summary: "Second",
            operations: [AIFileOperation(kind: .move, sourceURL: f2, destinationURL: archive.appendingPathComponent("second.txt"), rationale: "p2")]
        )
        let plan3 = AIActionPlan(
            origin: .autoInbox(ruleName: "StaleThree"),
            title: "Plan 3",
            summary: "Third stale",
            operations: [AIFileOperation(kind: .move, sourceURL: f3, destinationURL: archive.appendingPathComponent("third.txt"), rationale: "p3")]
        )

        let controller = MainWindowController()
        defer {
            while let openWin = controller.currentGhostDiffWindow?.window {
                openWin.close()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            controller.window?.close()
        }

        controller.presentGhostDiff(for: plan1)
        let win1 = try #require(controller.currentGhostDiffWindow?.window)
        #expect(win1.title.contains(PlanOrigin.intentOmnibar.displayTitle))

        // Queue plan2 and plan3 while win1 is open — win1 must remain active
        controller.presentGhostDiff(for: plan2)
        controller.presentGhostDiff(for: plan3)
        #expect(controller.currentGhostDiffWindow?.window === win1)

        // Delete f3 before dequeue so plan3 becomes stale and must be skipped upon re-validation
        try FileManager.default.removeItem(at: f3)

        win1.close()
        if controller.currentGhostDiffWindow?.window === win1 || controller.currentGhostDiffWindow == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let win2 = try #require(controller.currentGhostDiffWindow?.window)
        #expect(win2 !== win1)
        #expect(win2.title.contains("AgentTwo"))

        // Closing win2 skips stale plan3 and leaves no active Ghost-Diff window
        win2.close()
        if controller.currentGhostDiffWindow != nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        #expect(controller.currentGhostDiffWindow == nil)
    }

    @MainActor
    @Test("MainWindowController.newFolderWithSelection(named:) moves selected items and records undoable moves in UndoService")
    func mainWindowNewFolderWithSelectionUndo() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let savedSettings = AppState.shared.settings
        let savedTabs = AppState.shared.tabs
        let savedActiveTabID = AppState.shared.activeTabID
        defer {
            AppState.shared.replaceSettings(savedSettings)
            SettingsStore.save(savedSettings)
            while AppState.shared.tabs.count > 1, let last = AppState.shared.tabs.last {
                AppState.shared.closeTab(id: last.id, force: true)
            }
            if let first = savedTabs.first, let active = AppState.shared.activeTab {
                AppState.shared.updatePane(id: active.panes[0].id) { $0.currentURL = first.panes[0].currentURL }
            }
            if let savedActiveTabID {
                AppState.shared.selectTab(id: savedActiveTabID)
            }
        }

        let fileA = dir.appendingPathComponent("alpha.txt")
        let fileB = dir.appendingPathComponent("beta.txt")
        try Data("A-body".utf8).write(to: fileA)
        try Data("B-body".utf8).write(to: fileB)

        let controller = MainWindowController()
        defer { controller.window?.close() }

        let tab = AppState.shared.addTab(url: dir, layout: .single, activate: true)
        let paneID = tab.activePaneID
        controller.navigate(to: dir)
        await controller.waitForPendingDirectoryLoads()

        let entries = AppState.shared.activePane?.entries ?? []
        let selectedURLs = Set(entries.filter { $0.name == "alpha.txt" || $0.name == "beta.txt" }.map(\.url))
        #expect(selectedURLs.count == 2)
        AppState.shared.updatePane(id: paneID) { $0.selection = selectedURLs }

        // Invalid folder name must not move files
        controller.newFolderWithSelection(named: "bad/folder")
        #expect(FileManager.default.fileExists(atPath: fileA.path))
        #expect(FileManager.default.fileExists(atPath: fileB.path))

        // Valid folder name moves both items and pushes undo record
        controller.newFolderWithSelection(named: "GroupedSelection")
        let groupedDir = dir.appendingPathComponent("GroupedSelection", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: groupedDir.appendingPathComponent("alpha.txt").path))
        #expect(FileManager.default.fileExists(atPath: groupedDir.appendingPathComponent("beta.txt").path))
        #expect(!FileManager.default.fileExists(atPath: fileA.path))
        #expect(!FileManager.default.fileExists(atPath: fileB.path))
        #expect(AppState.shared.undoService.canUndo)

        if case .failure(let err) = AppState.shared.undoService.undo() {
            Issue.record("Undo failed: \(err.message)")
        }
        #expect(FileManager.default.fileExists(atPath: fileA.path))
        #expect(FileManager.default.fileExists(atPath: fileB.path))
        #expect(try String(contentsOf: fileA, encoding: .utf8) == "A-body")
        #expect(try String(contentsOf: fileB, encoding: .utf8) == "B-body")
    }

    // MARK: - Milestone 4: FolderSync Cancellation, SplitView Narrow Clamping & TabBar Hit Target

    @Test("FolderSyncService.scan and execute abort cleanly when cancelled")
    func folderSyncCancellationAbortsCleanly() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let left = dir.appendingPathComponent("Left", isDirectory: true)
        let right = dir.appendingPathComponent("Right", isDirectory: true)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: left.appendingPathComponent("a.txt"))

        let cancelledScan = FolderSyncService.scan(leftRoot: left, rightRoot: right, options: FolderSyncOptions(), isCancelled: { true })
        #expect(cancelledScan.isEmpty)

        let items = FolderSyncService.scan(leftRoot: left, rightRoot: right, options: FolderSyncOptions())
        #expect(items.count == 1)
        let res = FolderSyncService.execute(items: items, leftRoot: left, rightRoot: right, isCancelled: { true })
        #expect(res.cancelled == true)
        #expect(res.succeeded == 0)
        #expect(!FileManager.default.fileExists(atPath: right.appendingPathComponent("a.txt").path))
    }

    @MainActor
    @Test("WorkspaceGridView splitView min/max coordinates never invert on narrow bounds")
    func workspaceGridNarrowSplitClamping() {
        let grid = WorkspaceGridView(frame: NSRect(x: 0, y: 0, width: 240, height: 240))
        let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 240, height: 240))
        split.isVertical = true
        let minPos = grid.splitView(split, constrainMinCoordinate: 0, ofSubviewAt: 0)
        let maxPos = grid.splitView(split, constrainMaxCoordinate: 240, ofSubviewAt: 0)
        #expect(minPos <= maxPos)
    }

    // MARK: - Milestone 5: Async Archive Subprocesses & Non-Blocking Inspector

    @Test("ArchiveBrowseService async APIs match synchronous listing, preview, and selective extraction on ZIP and TAR.GZ")
    func archiveBrowseServiceAsyncParityAndCancellation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("AsyncSrc", isDirectory: true)
        let nested = src.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        let readmeURL = src.appendingPathComponent("README.md")
        let nestedURL = nested.appendingPathComponent("data.txt")
        let utf8URL = src.appendingPathComponent("报告 2026 🚀.txt")
        let bracketURL = src.appendingPathComponent("file[1].txt")
        try Data("# Async Archive Parity\n".utf8).write(to: readmeURL)
        try Data("nested-payload".utf8).write(to: nestedURL)
        try Data("中文异步校验 🚀".utf8).write(to: utf8URL)
        try Data("bracket-async".utf8).write(to: bracketURL)

        let entries = [readmeURL, nested, utf8URL, bracketURL].map { FileService.makeEntry(for: $0) }
        let zipURL = dir.appendingPathComponent("async_parity.zip")
        let tgzURL = dir.appendingPathComponent("async_parity.tar.gz")
        #expect((try? FileService.compress(entries, to: zipURL, format: .zip).get()) != nil)
        #expect((try? FileService.compress(entries, to: tgzURL, format: .tarGz).get()) != nil)

        for archive in [zipURL, tgzURL] {
            let syncEntries = try ArchiveBrowseService.listEntries(in: archive).get()
            let asyncEntries = try await ArchiveBrowseService.listEntriesAsync(in: archive).get()
            #expect(Set(asyncEntries) == Set(syncEntries))

            for member in ["README.md", "nested/data.txt", "报告 2026 🚀.txt", "file[1].txt", "missing.txt"] {
                let syncPreview = ArchiveBrowseService.previewData(for: member, in: archive)
                let asyncPreview = try? await ArchiveBrowseService.previewDataResultAsync(for: member, in: archive).get()
                #expect(asyncPreview == syncPreview)
            }

            let syncOut = dir.appendingPathComponent("SyncOut-\(archive.lastPathComponent)", isDirectory: true)
            let asyncOut = dir.appendingPathComponent("AsyncOut-\(archive.lastPathComponent)", isDirectory: true)
            let targets = ["nested/data.txt", "报告 2026 🚀.txt"]
            let syncCount = try ArchiveBrowseService.extractSelected(targets, from: archive, to: syncOut).get()
            let asyncCount = try await ArchiveBrowseService.extractSelectedAsync(targets, from: archive, to: asyncOut).get()
            #expect(asyncCount == syncCount)

            for rel in targets {
                let syncData = try Data(contentsOf: syncOut.appendingPathComponent(rel))
                let asyncData = try Data(contentsOf: asyncOut.appendingPathComponent(rel))
                #expect(asyncData == syncData)
            }
        }

        // Pre-cancelled tasks return immediately without running subprocess work
        let cancelledListTask = Task { () -> Result<[ArchiveEntry], FileOpError> in
            withUnsafeCurrentTask { $0?.cancel() }
            return await ArchiveBrowseService.listEntriesAsync(in: tgzURL)
        }
        if case .success = await cancelledListTask.value {
            Issue.record("Expected pre-cancelled listEntriesAsync to fail")
        }

        let cancelledPreviewTask = Task { () -> Result<Data, FileOpError> in
            withUnsafeCurrentTask { $0?.cancel() }
            return await ArchiveBrowseService.previewDataResultAsync(for: "README.md", in: tgzURL)
        }
        if case .success = await cancelledPreviewTask.value {
            Issue.record("Expected pre-cancelled previewDataResultAsync to fail")
        }

        let cancelledExtractDest = dir.appendingPathComponent("CancelledOut", isDirectory: true)
        let cancelledExtractTask = Task { () -> Result<Int, FileOpError> in
            withUnsafeCurrentTask { $0?.cancel() }
            return await ArchiveBrowseService.extractSelectedAsync(["README.md"], from: tgzURL, to: cancelledExtractDest)
        }
        if case .success = await cancelledExtractTask.value {
            Issue.record("Expected pre-cancelled extractSelectedAsync to fail")
        }
    }

    @MainActor
    @Test("ArchiveInspectorWindowController loads, previews, and extracts asynchronously with stale cancellation, pending selection, and error display")
    func archiveInspectorAsyncLifecycleAndCancellation() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("InspectorSrc", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        let readmeURL = src.appendingPathComponent("README.md")
        let alphaURL = src.appendingPathComponent("alpha.txt")
        let betaURL = src.appendingPathComponent("beta.txt")
        try Data("readme-body".utf8).write(to: readmeURL)
        try Data("alpha-body".utf8).write(to: alphaURL)
        try Data("beta-body".utf8).write(to: betaURL)

        let zipURL = dir.appendingPathComponent("inspector.zip")
        let entries = [readmeURL, alphaURL, betaURL].map { FileService.makeEntry(for: $0) }
        #expect((try? FileService.compress(entries, to: zipURL, format: .zip).get()) != nil)

        // 1. Non-blocking startup + pendingSelectEntryName (DebugCapture pattern)
        let ctrl = ArchiveInspectorWindowController(archiveURL: zipURL)
        #expect(ctrl.isLoadingForTesting == true)
        let expectedLoading = GotooL10n.text("archiveInspector.status.loadingEntries", defaultValue: "Reading archive contents…")
        #expect(ctrl.statsTextForTesting == expectedLoading)
        #expect(ctrl.selectEntry(named: "README.md") == false)

        await ctrl.waitForLoadForTesting()
        await ctrl.waitForPreviewForTesting()
        #expect(ctrl.isLoadingForTesting == false)
        #expect(ctrl.displayedEntryNamesForTesting.contains("README.md"))
        #expect(ctrl.previewTextForTesting == "readme-body")

        // 2. Rapid selection switches cancel older preview tasks and settle on the latest selection
        #expect(ctrl.selectEntry(named: "alpha.txt") == true)
        #expect(ctrl.selectEntry(named: "beta.txt") == true)
        #expect(ctrl.selectEntry(named: "README.md") == true)
        #expect(ctrl.selectEntry(named: "beta.txt") == true)
        await ctrl.waitForPreviewForTesting()
        #expect(ctrl.previewTextForTesting == "beta-body")

        // 3. Selective extraction disables buttons while running and finishes even if window closes
        #expect(ctrl.selectEntry(named: "alpha.txt") == true)
        var extractedMsg: String?
        ctrl.onExtracted = { extractedMsg = $0 }
        let extractDest = dir.appendingPathComponent("SelectiveOut", isDirectory: true)
        ctrl.performSelectiveExtractForTesting(to: extractDest)
        #expect(ctrl.isExtractingForTesting == true)
        #expect(ctrl.isExtractPrimaryEnabledForTesting == false)
        #expect(ctrl.isExtractToEnabledForTesting == false)

        ctrl.close()
        await ctrl.waitForExtractForTesting()
        #expect(ctrl.isExtractingForTesting == false)
        #expect(ctrl.isExtractPrimaryEnabledForTesting == true)
        #expect(ctrl.isExtractToEnabledForTesting == true)
        let expectedExtracted = GotooL10n.format(
            "archiveInspector.status.extractedToFormat",
            defaultValue: "Extracted %lld item(s) to %@",
            Int64(1),
            extractDest.lastPathComponent
        )
        #expect(extractedMsg == expectedExtracted)
        #expect(try String(contentsOf: extractDest.appendingPathComponent("alpha.txt"), encoding: .utf8) == "alpha-body")

        // 4. Error display in statsLabel for missing archive
        let missingURL = dir.appendingPathComponent("missing-archive.tar.gz")
        let errCtrl = ArchiveInspectorWindowController(archiveURL: missingURL)
        defer { errCtrl.close() }
        await errCtrl.waitForLoadForTesting()
        #expect(errCtrl.isLoadingForTesting == false)
        #expect(errCtrl.statsTextForTesting.contains("找不到归档文件"))
        #expect(errCtrl.previewTextForTesting.contains("找不到归档文件"))
    }

    @MainActor
    @Test("ArchiveInspectorWindowController keeps @MainActor dispatch under 5 ms on a 50 MB compressed TAR.GZ with 2,000 entries and a 2 MB trailing file")
    func archiveInspectorMainActorDispatchBenchmark() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Build a ~50 MB compressed TAR.GZ with 2,000 entries and a 2 MB trailing file
        let srcDir = dir.appendingPathComponent("BenchSrc", isDirectory: true)
        let entriesDir = srcDir.appendingPathComponent("entries", isDirectory: true)
        try FileManager.default.createDirectory(at: entriesDir, withIntermediateDirectories: true)

        var randomData = Data(count: 50 * 1024 * 1024)
        randomData.withUnsafeMutableBytes { rawBuf in
            let u64Buf = rawBuf.bindMemory(to: UInt64.self)
            var state: UInt64 = 0x9E37_79B9_7F4A_7C15
            for i in 0..<u64Buf.count {
                state ^= state >> 12
                state ^= state << 25
                state ^= state >> 27
                u64Buf[i] = state &* 2_685_821_657_736_338_717
            }
        }
        try randomData.write(to: srcDir.appendingPathComponent("payload_50mb.bin"))

        let smallPayload = Data("entry-payload\n".utf8)
        for i in 0..<1_998 {
            let fileURL = entriesDir.appendingPathComponent(String(format: "item_%04d.txt", i))
            try smallPayload.write(to: fileURL)
        }

        let line = "trailing-preview-line-0123456789abcdef\n"
        let repeatCount = (2 * 1024 * 1024) / line.utf8.count + 1
        let trailingText = String(repeating: line, count: repeatCount)
        let trailingData = Data(trailingText.utf8.prefix(2 * 1024 * 1024))
        try trailingData.write(to: srcDir.appendingPathComponent("z_trailing_2mb.txt"))

        let largeTar = dir.appendingPathComponent("bench_50mb.tar.gz")
        let tarRes = try runTool(
            "/usr/bin/tar",
            args: ["-czf", largeTar.path, "-C", srcDir.path, "payload_50mb.bin", "entries", "z_trailing_2mb.txt"],
            environment: ["GZIP": "-1"]
        )
        #expect(tarRes.status == 0)

        let attrs = try FileManager.default.attributesOfItem(atPath: largeTar.path)
        let archiveSize = (attrs[.size] as? Int64) ?? 0
        #expect(archiveSize >= 48 * 1024 * 1024)

        // Warm up AppKit window creation once so cold framework initialization does not skew dispatch timing
        let warmupFile = dir.appendingPathComponent("warmup.txt")
        try Data("warmup".utf8).write(to: warmupFile)
        let warmupTar = dir.appendingPathComponent("warmup.tar.gz")
        let warmupRes = try runTool("/usr/bin/tar", args: ["-czf", warmupTar.path, "-C", dir.path, "warmup.txt"])
        #expect(warmupRes.status == 0)
        let warmupCtrl = ArchiveInspectorWindowController(archiveURL: warmupTar)
        await warmupCtrl.waitForLoadForTesting()
        warmupCtrl.close()

        let clock = ContinuousClock()

        // Baseline synchronous blocking durations
        var syncListedCount = 0
        let baselineListDuration = try clock.measure {
            syncListedCount = try ArchiveBrowseService.listEntries(in: largeTar).get().count
        }
        var syncPreviewBytes = 0
        let baselinePreviewDuration = clock.measure {
            syncPreviewBytes = ArchiveBrowseService.previewData(for: "z_trailing_2mb.txt", in: largeTar, maxBytes: 512 * 1024)?.count ?? 0
        }
        let syncExtractDir = dir.appendingPathComponent("SyncBenchOut", isDirectory: true)
        let baselineExtractDuration = try clock.measure {
            _ = try ArchiveBrowseService.extractSelected(["z_trailing_2mb.txt"], from: largeTar, to: syncExtractDir).get()
        }
        #expect(syncListedCount >= 2_000)
        #expect(syncPreviewBytes == 512 * 1024)

        // Post-fix @MainActor dispatch durations
        var createdCtrl: ArchiveInspectorWindowController?
        let initDispatchDuration = clock.measure {
            createdCtrl = ArchiveInspectorWindowController(archiveURL: largeTar)
        }
        let inspector = try #require(createdCtrl)
        defer { inspector.close() }
        #expect(
            initDispatchDuration < .milliseconds(25),
            "Expected sub-25 ms non-blocking window init dispatch, got \(initDispatchDuration) vs baseline \(baselineListDuration)"
        )
        #expect(initDispatchDuration < baselineListDuration)

        await inspector.waitForLoadForTesting()

        var selectedOK = false
        let previewDispatchDuration = clock.measure {
            selectedOK = inspector.selectEntry(named: "z_trailing_2mb.txt")
        }
        #expect(selectedOK)
        #expect(
            previewDispatchDuration < .milliseconds(5),
            "Expected sub-5 ms preview dispatch, got \(previewDispatchDuration) vs baseline \(baselinePreviewDuration)"
        )
        #expect(previewDispatchDuration < baselinePreviewDuration)
        await inspector.waitForPreviewForTesting()
        #expect(
            inspector.previewTextForTesting.contains(
                GotooL10n.text("archiveInspector.preview.truncatedNotice", defaultValue: "\n\n…(Showing first 512 KB only)")
            )
        )

        let asyncExtractDir = dir.appendingPathComponent("AsyncBenchOut", isDirectory: true)
        let extractDispatchDuration = clock.measure {
            inspector.performSelectiveExtractForTesting(to: asyncExtractDir)
        }
        #expect(
            extractDispatchDuration < .milliseconds(5),
            "Expected sub-5 ms selective extraction dispatch, got \(extractDispatchDuration) vs baseline \(baselineExtractDuration)"
        )
        #expect(extractDispatchDuration < baselineExtractDuration)
        await inspector.waitForExtractForTesting()
        #expect(FileManager.default.fileExists(atPath: asyncExtractDir.appendingPathComponent("z_trailing_2mb.txt").path))
    }
}
