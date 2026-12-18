import AppKit
import Foundation
import Testing
@testable import GotooCore

private final class InMemoryDiffSyncEndpoint: SyncEndpoint, @unchecked Sendable {
    private let lock = NSLock()
    let displayName: String
    let displayPath: String
    var localRootURL: URL? { nil }
    private var files: [String: (data: Data, modified: Date)]

    init(name: String, path: String, files: [String: (Data, Date)]) {
        self.displayName = name
        self.displayPath = path
        self.files = files
    }

    func listSnapshots(
        options: FolderSyncOptions,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> [String: SyncFileSnapshot] {
        _ = options
        if isCancelled() || Task.isCancelled {
            throw CancellationError()
        }
        return lock.withLock {
            files.mapValues { SyncFileSnapshot(size: Int64($0.data.count), modified: $0.modified) }
        }
    }

    func readToLocalTempFile(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> URL {
        _ = snapshot
        if isCancelled() || Task.isCancelled {
            throw CancellationError()
        }
        guard let entry = lock.withLock({ files[relativePath] }) else {
            throw FileOpError(message: "Missing file: \(relativePath)")
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-test-diff-read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let fileURL = tempDir.appendingPathComponent(URL(fileURLWithPath: relativePath).lastPathComponent)
        try entry.data.write(to: fileURL)
        return fileURL
    }

    func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        _ = localURL
        _ = relativePath
        _ = snapshot
        _ = isCancelled
    }

    func deleteFile(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        _ = relativePath
        _ = snapshot
        _ = isCancelled
    }
}

@Suite("External Diff Tool & SHA-256 Content Comparison")
struct ExternalDiffAndContentCompareTests {

    @Test("DiffToolService detects all supported macOS diff tools and preserves fixed flags")
    func detectInstalledDiffTools() {
        let installed: Set<String> = [
            "/opt/homebrew/bin/ksdiff",
            "/usr/local/bin/bcomp",
            "/usr/bin/opendiff",
            "/Applications/Araxis Merge.app/Contents/Utilities/compare",
            "/usr/local/bin/code",
            "/usr/local/bin/cursor",
        ]

        let detected = DiffToolService.detectInstalledTools(isExecutable: { installed.contains($0) })
        #expect(detected.map(\.preset) == [.kaleidoscope, .beyondCompare, .fileMerge, .araxisMerge, .vsCode, .cursor])

        let vsCode = detected.first { $0.preset == .vsCode }
        #expect(vsCode?.fixedArguments == ["--diff"])

        let cursor = detected.first { $0.preset == .cursor }
        #expect(cursor?.fixedArguments == ["--diff"])
    }

    @Test("DiffToolService resolves custom CLI template safely with spaces, quotes, and metacharacters")
    func customTemplateArgumentConstruction() throws {
        let left = URL(fileURLWithPath: "/tmp/my dir/it's \"left\"; $(rm -rf /).txt")
        let right = URL(fileURLWithPath: "/tmp/other dir/right `id`.txt")
        let template = "\"/Applications/My Diff Tool.app/Contents/MacOS/diff-cli\" --wait --left=$left --right $right"

        let result = DiffToolService.resolveInvocation(
            left: left,
            right: right,
            configuredTool: DiffToolPreset.custom.rawValue,
            customCommand: template,
            isExecutable: { $0 == "/Applications/My Diff Tool.app/Contents/MacOS/diff-cli" }
        )

        let invocation = try result.get()
        #expect(invocation.executableURL.path == "/Applications/My Diff Tool.app/Contents/MacOS/diff-cli")
        #expect(
            invocation.arguments == [
                "--wait",
                "--left=\(left.path)",
                "--right",
                right.path,
            ]
        )
    }

    @Test("DiffToolService appends left and right paths when custom command omits placeholders")
    func customTemplateWithoutPlaceholders() throws {
        let left = URL(fileURLWithPath: "/tmp/a.txt")
        let right = URL(fileURLWithPath: "/tmp/b.txt")

        let result = DiffToolService.resolveInvocation(
            left: left,
            right: right,
            configuredTool: DiffToolPreset.custom.rawValue,
            customCommand: "/usr/local/bin/custom-diff --unified",
            isExecutable: { $0 == "/usr/local/bin/custom-diff" }
        )

        let invocation = try result.get()
        #expect(invocation.executableURL.path == "/usr/local/bin/custom-diff")
        #expect(invocation.arguments == ["--unified", left.path, right.path])
    }

    @Test("DiffToolService returns structured errors for missing tools, invalid templates, and non-local URLs")
    func missingToolAndErrorHandling() {
        let left = URL(fileURLWithPath: "/tmp/a.txt")
        let right = URL(fileURLWithPath: "/tmp/b.txt")

        let noneInstalled = DiffToolService.resolveInvocation(
            left: left,
            right: right,
            configuredTool: "",
            customCommand: "",
            isExecutable: { _ in false }
        )
        #expect(noneInstalled == .failure(.notConfiguredOrInstalled))

        let missingExecutable = DiffToolService.resolveInvocation(
            left: left,
            right: right,
            configuredTool: DiffToolPreset.custom.rawValue,
            customCommand: "/nonexistent/diff-bin $left $right",
            isExecutable: { _ in false }
        )
        #expect(missingExecutable == .failure(.executableNotFound("/nonexistent/diff-bin")))

        let onlyOnePlaceholder = DiffToolService.resolveInvocation(
            left: left,
            right: right,
            configuredTool: DiffToolPreset.custom.rawValue,
            customCommand: "/usr/local/bin/custom-diff $left",
            isExecutable: { $0 == "/usr/local/bin/custom-diff" }
        )
        if case .failure(.invalidCustomCommand) = onlyOnePlaceholder {
            // expected
        } else {
            Issue.record("Expected invalidCustomCommand when only $left placeholder is provided")
        }

        let unterminatedQuote = DiffToolService.tokenizeCommandTemplate("/usr/local/bin/diff \"unterminated")
        if case .failure(.invalidCustomCommand) = unterminatedQuote {
            // expected
        } else {
            Issue.record("Expected invalidCustomCommand for unterminated quote")
        }

        let remoteURL = URL(string: "sftp://example.com/file.txt")!
        let nonLocal = DiffToolService.resolveInvocation(
            left: remoteURL,
            right: right,
            configuredTool: "",
            customCommand: "",
            isExecutable: { _ in true }
        )
        #expect(nonLocal == .failure(.unsupportedNonLocalFile("file.txt")))
    }

    @Test("UserSettings persists diffToolPreset and customDiffToolCommand and decodes legacy JSON cleanly")
    func settingsPersistenceRoundTrip() throws {
        var settings = UserSettings()
        settings.diffToolPreset = DiffToolPreset.vsCode.rawValue
        settings.customDiffToolCommand = "/usr/local/bin/ksdiff $left $right"

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.diffToolPreset == DiffToolPreset.vsCode.rawValue)
        #expect(decoded.customDiffToolCommand == "/usr/local/bin/ksdiff $left $right")

        let legacyData = Data("{}".utf8)
        let legacyDecoded = try JSONDecoder().decode(UserSettings.self, from: legacyData)
        #expect(legacyDecoded.diffToolPreset.isEmpty)
        #expect(legacyDecoded.customDiffToolCommand.isEmpty)
    }

    @Test("SyncCompareService SHA-256 content comparison detects same-size, same-mtime edits")
    func syncCompareServiceSHA256Detection() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-sync-compare-sha256-\(UUID().uuidString)", isDirectory: true)
        let leftDir = tempRoot.appendingPathComponent("left", isDirectory: true)
        let rightDir = tempRoot.appendingPathComponent("right", isDirectory: true)
        try fm.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: rightDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let sharedDate = Date(timeIntervalSince1970: 1_700_000_000)

        let leftChanged = leftDir.appendingPathComponent("config.json")
        let rightChanged = rightDir.appendingPathComponent("config.json")
        try Data("{\"v\":1}".utf8).write(to: leftChanged)
        try Data("{\"v\":2}".utf8).write(to: rightChanged)

        let leftSame = leftDir.appendingPathComponent("same.txt")
        let rightSame = rightDir.appendingPathComponent("same.txt")
        try Data("identical".utf8).write(to: leftSame)
        try Data("identical".utf8).write(to: rightSame)

        for file in [leftChanged, rightChanged, leftSame, rightSame] {
            try fm.setAttributes([.modificationDate: sharedDate], ofItemAtPath: file.path)
        }

        let leftEntries = [
            FileEntry(url: leftChanged, isDirectory: false, fileSize: 7, modificationDate: sharedDate),
            FileEntry(url: leftSame, isDirectory: false, fileSize: 9, modificationDate: sharedDate),
        ]
        let rightEntries = [
            FileEntry(url: rightChanged, isDirectory: false, fileSize: 7, modificationDate: sharedDate),
            FileEntry(url: rightSame, isDirectory: false, fileSize: 9, modificationDate: sharedDate),
        ]

        let metaOnly = SyncCompareService.compare(left: leftEntries, right: rightEntries, criterion: .different)
        #expect(metaOnly.leftSelection.isEmpty)
        #expect(metaOnly.rightSelection.isEmpty)

        let byHash = await SyncCompareService.compareAsync(left: leftEntries, right: rightEntries, criterion: .differentContent)
        #expect(byHash.leftSelection == [leftChanged])
        #expect(byHash.rightSelection == [rightChanged])
    }

    @Test("FolderSyncService flags same-size, same-mtime edits as contentDiff when compareContentByHash is enabled")
    func folderSyncContentComparisonLocalAndRemote() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-folder-sync-hash-\(UUID().uuidString)", isDirectory: true)
        let leftDir = tempRoot.appendingPathComponent("left", isDirectory: true)
        let rightDir = tempRoot.appendingPathComponent("right", isDirectory: true)
        try fm.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: rightDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let sharedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let leftFile = leftDir.appendingPathComponent("settings.toml")
        let rightFile = rightDir.appendingPathComponent("settings.toml")
        try Data("mode = 'A'".utf8).write(to: leftFile)
        try Data("mode = 'B'".utf8).write(to: rightFile)
        try fm.setAttributes([.modificationDate: sharedDate], ofItemAtPath: leftFile.path)
        try fm.setAttributes([.modificationDate: sharedDate], ofItemAtPath: rightFile.path)

        let metaItems = FolderSyncService.scan(
            leftRoot: leftDir,
            rightRoot: rightDir,
            options: FolderSyncOptions(mode: .updateRight, compareContentByHash: false)
        )
        #expect(metaItems.isEmpty)

        let hashItems = FolderSyncService.scan(
            leftRoot: leftDir,
            rightRoot: rightDir,
            options: FolderSyncOptions(mode: .updateRight, compareContentByHash: true)
        )
        #expect(hashItems.count == 1)
        #expect(hashItems.first?.relativePath == "settings.toml")
        #expect(hashItems.first?.status == .contentDiff)
        #expect(hashItems.first?.action == .copyToRight)

        let remoteLeft = InMemoryDiffSyncEndpoint(
            name: "LeftRemote",
            path: "/left",
            files: ["app.cfg": (Data("1234".utf8), sharedDate)]
        )
        let remoteRight = InMemoryDiffSyncEndpoint(
            name: "RightRemote",
            path: "/right",
            files: ["app.cfg": (Data("5678".utf8), sharedDate)]
        )
        let remotePlan = try await FolderSyncService.scanPlan(
            left: remoteLeft,
            right: remoteRight,
            options: FolderSyncOptions(mode: .twoWay, compareContentByHash: true)
        )
        #expect(remotePlan.items.count == 1)
        #expect(remotePlan.items.first?.status == .contentDiff)
        #expect(remotePlan.items.first?.action == .skip)
    }

    @Test("FileContextMenu exposes Compare for two local files and Compare with Other Pane for one paired file")
    @MainActor
    func contextMenuCompareItems() {
        let helper = FileContextMenu()
        let dir = URL(fileURLWithPath: "/tmp")
        let fileA = FileEntry(url: URL(fileURLWithPath: "/tmp/a.txt"), isDirectory: false, fileSize: 10)
        let fileB = FileEntry(url: URL(fileURLWithPath: "/tmp/b.txt"), isDirectory: false, fileSize: 12)

        let twoFileMenu = helper.buildMenu(
            for: [fileA, fileB],
            directory: dir,
            hasClipboard: false,
            hasOtherPane: false
        )
        let compareTitle = GotooL10n.text("contextMenu.compare", defaultValue: "Compare")
        let compareOtherTitle = GotooL10n.text("contextMenu.compareWithOtherPane", defaultValue: "Compare with Other Pane")
        #expect(twoFileMenu.items.contains(where: { $0.title == compareTitle }))
        #expect(!twoFileMenu.items.contains(where: { $0.title == compareOtherTitle }))

        let pairedMenu = helper.buildMenu(
            for: [fileA],
            directory: dir,
            hasClipboard: false,
            hasOtherPane: true,
            canCompareWithOtherPane: true
        )
        #expect(!pairedMenu.items.contains(where: { $0.title == compareTitle }))
        #expect(pairedMenu.items.contains(where: { $0.title == compareOtherTitle }))
    }
}
