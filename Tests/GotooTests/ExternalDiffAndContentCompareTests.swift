import AppKit
import Foundation
import os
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

private final class InstrumentedDiffSyncEndpoint: SyncEndpoint, @unchecked Sendable {
    struct Metrics: Sendable {
        var activeReads: Int = 0
        var maxObservedConcurrency: Int = 0
        var totalReads: Int = 0
        var createdTempDirs: [URL] = []
    }

    let displayName: String
    let displayPath: String
    let maxConcurrentOperations: Int
    var localRootURL: URL? { nil }

    private let readDelay: Duration
    private let files: [String: (data: Data, modified: Date)]
    private let onReadStart: (@Sendable (Int) -> Void)?
    private let metrics = OSAllocatedUnfairLock(initialState: Metrics())

    init(
        name: String,
        path: String,
        maxConcurrentOperations: Int,
        readDelay: Duration = .zero,
        files: [String: (Data, Date)],
        onReadStart: (@Sendable (Int) -> Void)? = nil
    ) {
        self.displayName = name
        self.displayPath = path
        self.maxConcurrentOperations = maxConcurrentOperations
        self.readDelay = readDelay
        self.files = files
        self.onReadStart = onReadStart
    }

    var snapshotMetrics: Metrics {
        metrics.withLock { $0 }
    }

    func listSnapshots(
        options: FolderSyncOptions,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> [String: SyncFileSnapshot] {
        _ = options
        if isCancelled() || Task.isCancelled {
            throw CancellationError()
        }
        return files.mapValues { SyncFileSnapshot(size: Int64($0.data.count), modified: $0.modified) }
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
        let readNumber = metrics.withLock { state -> Int in
            state.activeReads += 1
            state.totalReads += 1
            if state.activeReads > state.maxObservedConcurrency {
                state.maxObservedConcurrency = state.activeReads
            }
            return state.totalReads
        }
        defer {
            metrics.withLock { state in
                state.activeReads -= 1
            }
        }
        onReadStart?(readNumber)

        if readDelay > .zero {
            try await Task.sleep(for: readDelay)
        }
        if isCancelled() || Task.isCancelled {
            throw CancellationError()
        }
        guard let entry = files[relativePath] else {
            throw FileOpError(message: "Missing file: \(relativePath)")
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-test-instrumented-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let fileURL = tempDir.appendingPathComponent(URL(fileURLWithPath: relativePath).lastPathComponent)
        try entry.data.write(to: fileURL)
        metrics.withLock { state in
            state.createdTempDirs.append(tempDir)
        }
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

    @Test("SyncCompareService.filesHaveDifferentContent exits early on first differing chunk and matches SHA-256 parity")
    func earlyExitLocalByteComparisonAndEdgeCases() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-early-exit-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let chunkSize = 256 * 1024
        let fileSize = 8 * chunkSize

        let baseData = Data(repeating: 0x5A, count: fileSize)
        var diffChunk1 = baseData
        diffChunk1[0] = 0xA5

        var diffChunk3 = baseData
        diffChunk3[2 * chunkSize + 42] = 0x33

        let identicalLeft = tempRoot.appendingPathComponent("identical-left.bin")
        let identicalRight = tempRoot.appendingPathComponent("identical-right.bin")
        let diff1Right = tempRoot.appendingPathComponent("diff1-right.bin")
        let diff3Right = tempRoot.appendingPathComponent("diff3-right.bin")
        try baseData.write(to: identicalLeft)
        try baseData.write(to: identicalRight)
        try diffChunk1.write(to: diff1Right)
        try diffChunk3.write(to: diff3Right)

        var bytesReadDiff1 = 0
        let diff1Result = SyncCompareService.compareLocalFiles(
            leftURL: identicalLeft,
            rightURL: diff1Right,
            chunkSize: chunkSize,
            onChunkRead: { bytesReadDiff1 += $0 }
        )
        #expect(diff1Result == true)
        #expect(bytesReadDiff1 == 2 * chunkSize)

        var bytesReadDiff3 = 0
        let diff3Result = SyncCompareService.compareLocalFiles(
            leftURL: identicalLeft,
            rightURL: diff3Right,
            chunkSize: chunkSize,
            onChunkRead: { bytesReadDiff3 += $0 }
        )
        #expect(diff3Result == true)
        #expect(bytesReadDiff3 == 3 * 2 * chunkSize)

        var bytesReadIdentical = 0
        let identicalResult = SyncCompareService.compareLocalFiles(
            leftURL: identicalLeft,
            rightURL: identicalRight,
            chunkSize: chunkSize,
            onChunkRead: { bytesReadIdentical += $0 }
        )
        #expect(identicalResult == false)
        #expect(bytesReadIdentical == 2 * fileSize)

        let emptyLeft = tempRoot.appendingPathComponent("empty-left.bin")
        let emptyRight = tempRoot.appendingPathComponent("empty-right.bin")
        try Data().write(to: emptyLeft)
        try Data().write(to: emptyRight)
        #expect(SyncCompareService.filesHaveDifferentContent(leftURL: emptyLeft, rightURL: emptyRight) == false)

        let shortFile = tempRoot.appendingPathComponent("short.bin")
        let longFile = tempRoot.appendingPathComponent("long.bin")
        try Data("abc".utf8).write(to: shortFile)
        try Data("abcdef".utf8).write(to: longFile)
        #expect(SyncCompareService.filesHaveDifferentContent(leftURL: shortFile, rightURL: longFile) == true)

        let symlinkSame = tempRoot.appendingPathComponent("symlink-same.bin")
        let symlinkDiff = tempRoot.appendingPathComponent("symlink-diff.bin")
        let brokenSymlink = tempRoot.appendingPathComponent("symlink-broken.bin")
        try fm.createSymbolicLink(at: symlinkSame, withDestinationURL: identicalRight)
        try fm.createSymbolicLink(at: symlinkDiff, withDestinationURL: diff1Right)
        try fm.createSymbolicLink(at: brokenSymlink, withDestinationURL: tempRoot.appendingPathComponent("missing-target.bin"))
        #expect(SyncCompareService.filesHaveDifferentContent(leftURL: identicalLeft, rightURL: symlinkSame) == false)
        #expect(SyncCompareService.filesHaveDifferentContent(leftURL: identicalLeft, rightURL: symlinkDiff) == true)
        #expect(SyncCompareService.filesHaveDifferentContent(leftURL: identicalLeft, rightURL: brokenSymlink) == nil)
        #expect(SyncCompareService.filesHaveDifferentContent(leftURL: identicalLeft, rightURL: tempRoot.appendingPathComponent("does-not-exist.bin")) == nil)

        var bytesReadCancelled = 0
        let cancelledResult = SyncCompareService.compareLocalFiles(
            leftURL: identicalLeft,
            rightURL: diff1Right,
            chunkSize: chunkSize,
            isCancelled: { true },
            onChunkRead: { bytesReadCancelled += $0 }
        )
        #expect(cancelledResult == nil)
        #expect(bytesReadCancelled == 0)
    }

    @Test("FolderSyncService.scanPlan enforces bounded concurrency min(left, right) and matches serial diff parity")
    func folderSyncScanPlanBoundedConcurrencyAndParity() async throws {
        let sharedDate = Date(timeIntervalSince1970: 1_700_000_000)
        var leftFiles: [String: (Data, Date)] = [:]
        var rightFiles: [String: (Data, Date)] = [:]

        for index in 1...12 {
            let name = "file_\(index).dat"
            let leftData = Data(repeating: UInt8(index), count: 1024)
            let rightData = (index % 3 == 0) ? Data(repeating: UInt8(index ^ 0xFF), count: 1024) : leftData
            leftFiles[name] = (leftData, sharedDate)
            rightFiles[name] = (rightData, sharedDate)
        }
        leftFiles["only_left.txt"] = (Data("left".utf8), sharedDate)
        rightFiles["only_right.txt"] = (Data("right".utf8), sharedDate)

        let options = FolderSyncOptions(mode: .twoWay, compareContentByHash: true)

        let serialLeft = InstrumentedDiffSyncEndpoint(
            name: "SerialLeft",
            path: "/left",
            maxConcurrentOperations: 1,
            files: leftFiles
        )
        let serialRight = InstrumentedDiffSyncEndpoint(
            name: "SerialRight",
            path: "/right",
            maxConcurrentOperations: 1,
            files: rightFiles
        )
        let serialPlan = try await FolderSyncService.scanPlan(left: serialLeft, right: serialRight, options: options)

        let boundedLeft = InstrumentedDiffSyncEndpoint(
            name: "BoundedLeft",
            path: "/left",
            maxConcurrentOperations: 3,
            readDelay: .milliseconds(25),
            files: leftFiles
        )
        let boundedRight = InstrumentedDiffSyncEndpoint(
            name: "BoundedRight",
            path: "/right",
            maxConcurrentOperations: 2,
            readDelay: .milliseconds(25),
            files: rightFiles
        )
        let progressEvents = OSAllocatedUnfairLock(initialState: [(Int, Int)]())
        let boundedPlan = try await FolderSyncService.scanPlan(
            left: boundedLeft,
            right: boundedRight,
            options: options,
            onProgress: { completed, total in
                progressEvents.withLock { $0.append((completed, total)) }
            }
        )

        #expect(boundedPlan.items.map(\.relativePath) == serialPlan.items.map(\.relativePath))
        #expect(boundedPlan.items.map(\.status) == serialPlan.items.map(\.status))
        #expect(boundedPlan.items.map(\.action) == serialPlan.items.map(\.action))

        let leftMetrics = boundedLeft.snapshotMetrics
        let rightMetrics = boundedRight.snapshotMetrics
        #expect(leftMetrics.maxObservedConcurrency <= 2)
        #expect(rightMetrics.maxObservedConcurrency <= 2)
        #expect(max(leftMetrics.maxObservedConcurrency, rightMetrics.maxObservedConcurrency) == 2)

        let events = progressEvents.withLock { $0 }
        #expect(events.first?.0 == 0)
        #expect(events.first?.1 == 12)
        #expect(events.last?.0 == 12)
        #expect(events.last?.1 == 12)
    }

    @Test("FolderSyncService.scanPlan local-to-local content comparison matches local scan parity")
    func folderSyncLocalEndpointsParity() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-local-scan-parity-\(UUID().uuidString)", isDirectory: true)
        let leftDir = tempRoot.appendingPathComponent("left", isDirectory: true)
        let rightDir = tempRoot.appendingPathComponent("right", isDirectory: true)
        try fm.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: rightDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let sharedDate = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 1...10 {
            let name = "item_\(index).bin"
            let leftURL = leftDir.appendingPathComponent(name)
            let rightURL = rightDir.appendingPathComponent(name)
            let leftData = Data(repeating: UInt8(index), count: 512 * 1024)
            var rightData = leftData
            if index % 2 == 0 {
                rightData[0] = 0xEE
            }
            try leftData.write(to: leftURL)
            try rightData.write(to: rightURL)
            try fm.setAttributes([.modificationDate: sharedDate], ofItemAtPath: leftURL.path)
            try fm.setAttributes([.modificationDate: sharedDate], ofItemAtPath: rightURL.path)
        }

        let options = FolderSyncOptions(mode: .updateRight, compareContentByHash: true)
        let syncItems = FolderSyncService.scan(leftRoot: leftDir, rightRoot: rightDir, options: options)
        let asyncPlan = try await FolderSyncService.scanPlan(
            left: LocalSyncEndpoint(rootURL: leftDir),
            right: LocalSyncEndpoint(rootURL: rightDir),
            options: options
        )

        #expect(asyncPlan.items.map(\.relativePath) == syncItems.map(\.relativePath))
        #expect(asyncPlan.items.map(\.status) == syncItems.map(\.status))
        #expect(asyncPlan.items.map(\.action) == syncItems.map(\.action))
        #expect(asyncPlan.items.count == 5)
    }

    @Test("FolderSyncService.scanPlan cleans up every downloaded temp file on mid-flight cancellation")
    func folderSyncCancellationCleansUpTempFiles() async throws {
        let sharedDate = Date(timeIntervalSince1970: 1_700_000_000)
        var leftFiles: [String: (Data, Date)] = [:]
        var rightFiles: [String: (Data, Date)] = [:]
        for index in 1...12 {
            let name = "cancel_\(index).bin"
            leftFiles[name] = (Data(repeating: UInt8(index), count: 2048), sharedDate)
            rightFiles[name] = (Data(repeating: UInt8(index ^ 0x55), count: 2048), sharedDate)
        }

        let cancelledFlag = OSAllocatedUnfairLock(initialState: false)
        let leftEndpoint = InstrumentedDiffSyncEndpoint(
            name: "CancelLeft",
            path: "/left",
            maxConcurrentOperations: 3,
            readDelay: .milliseconds(25),
            files: leftFiles,
            onReadStart: { readCount in
                if readCount >= 2 {
                    cancelledFlag.withLock { $0 = true }
                }
            }
        )
        let rightEndpoint = InstrumentedDiffSyncEndpoint(
            name: "CancelRight",
            path: "/right",
            maxConcurrentOperations: 3,
            readDelay: .milliseconds(25),
            files: rightFiles
        )

        let plan = try await FolderSyncService.scanPlan(
            left: leftEndpoint,
            right: rightEndpoint,
            options: FolderSyncOptions(mode: .twoWay, compareContentByHash: true),
            isCancelled: { cancelledFlag.withLock { $0 } }
        )

        #expect(plan.items.isEmpty)
        let allTempDirs = leftEndpoint.snapshotMetrics.createdTempDirs + rightEndpoint.snapshotMetrics.createdTempDirs
        for dir in allTempDirs {
            #expect(!FileManager.default.fileExists(atPath: dir.path))
        }

        let taskLeft = InstrumentedDiffSyncEndpoint(
            name: "TaskCancelLeft",
            path: "/left",
            maxConcurrentOperations: 3,
            readDelay: .milliseconds(40),
            files: leftFiles
        )
        let taskRight = InstrumentedDiffSyncEndpoint(
            name: "TaskCancelRight",
            path: "/right",
            maxConcurrentOperations: 3,
            readDelay: .milliseconds(40),
            files: rightFiles
        )
        let scanTask = Task {
            try await FolderSyncService.scanPlan(
                left: taskLeft,
                right: taskRight,
                options: FolderSyncOptions(mode: .twoWay, compareContentByHash: true)
            )
        }
        try await Task.sleep(for: .milliseconds(30))
        scanTask.cancel()
        let cancelledPlan = try? await scanTask.value
        #expect(cancelledPlan == nil || cancelledPlan?.items.isEmpty == true)
        for dir in taskLeft.snapshotMetrics.createdTempDirs + taskRight.snapshotMetrics.createdTempDirs {
            #expect(!FileManager.default.fileExists(atPath: dir.path))
        }
    }

    @Test("SyncCompareService.compareAsync matches SyncCompareService.compare parity for .differentContent")
    func syncCompareAsyncMatchesSyncParity() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-compare-async-parity-\(UUID().uuidString)", isDirectory: true)
        let leftDir = tempRoot.appendingPathComponent("left", isDirectory: true)
        let rightDir = tempRoot.appendingPathComponent("right", isDirectory: true)
        try fm.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: rightDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let sharedDate = Date(timeIntervalSince1970: 1_700_000_000)
        var leftEntries: [FileEntry] = []
        var rightEntries: [FileEntry] = []

        for index in 1...16 {
            let name = "pair_\(index).dat"
            let leftURL = leftDir.appendingPathComponent(name)
            let rightURL = rightDir.appendingPathComponent(name)
            let leftData = Data(repeating: UInt8(index), count: 300 * 1024)
            var rightData = leftData
            if index % 3 == 0 {
                rightData[0] = 0xFE
            }
            try leftData.write(to: leftURL)
            try rightData.write(to: rightURL)
            try fm.setAttributes([.modificationDate: sharedDate], ofItemAtPath: leftURL.path)
            try fm.setAttributes([.modificationDate: sharedDate], ofItemAtPath: rightURL.path)

            leftEntries.append(FileEntry(url: leftURL, isDirectory: false, fileSize: Int64(leftData.count), modificationDate: sharedDate))
            rightEntries.append(FileEntry(url: rightURL, isDirectory: false, fileSize: Int64(rightData.count), modificationDate: sharedDate))
        }

        let syncResult = SyncCompareService.compare(left: leftEntries, right: rightEntries, criterion: .differentContent)
        let asyncResult = await SyncCompareService.compareAsync(left: leftEntries, right: rightEntries, criterion: .differentContent)

        #expect(asyncResult == syncResult)
        #expect(asyncResult.leftSelection.count == 5)
    }

    @Test("Benchmark: early-exit local byte comparison and bounded concurrent remote scan reduce latency")
    func contentComparisonLatencyBenchmarks() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-compare-bench-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let largeSize = 16 * 1024 * 1024
        let leftData = Data(repeating: 0x41, count: largeSize)
        var rightData = leftData
        rightData[1024] = 0x42
        let leftURL = tempRoot.appendingPathComponent("large-left.bin")
        let rightURL = tempRoot.appendingPathComponent("large-right.bin")
        try leftData.write(to: leftURL)
        try rightData.write(to: rightURL)

        let clock = ContinuousClock()
        let baselineLocalDuration = try clock.measure {
            let leftHash = try SyncCompareService.computeSHA256(for: leftURL)
            let rightHash = try SyncCompareService.computeSHA256(for: rightURL)
            #expect(leftHash != rightHash)
        }
        let earlyExitDuration = clock.measure {
            let differs = SyncCompareService.filesHaveDifferentContent(leftURL: leftURL, rightURL: rightURL)
            #expect(differs == true)
        }
        #expect(earlyExitDuration < baselineLocalDuration)

        let sharedDate = Date(timeIntervalSince1970: 1_700_000_000)
        var remoteLeftFiles: [String: (Data, Date)] = [:]
        var remoteRightFiles: [String: (Data, Date)] = [:]
        for index in 1...8 {
            let name = "remote_\(index).dat"
            remoteLeftFiles[name] = (Data(repeating: UInt8(index), count: 1024), sharedDate)
            remoteRightFiles[name] = (Data(repeating: UInt8(index ^ 0x0F), count: 1024), sharedDate)
        }
        let options = FolderSyncOptions(mode: .twoWay, compareContentByHash: true)

        let serialLeft = InstrumentedDiffSyncEndpoint(
            name: "BenchSerialLeft",
            path: "/left",
            maxConcurrentOperations: 1,
            readDelay: .milliseconds(30),
            files: remoteLeftFiles
        )
        let serialRight = InstrumentedDiffSyncEndpoint(
            name: "BenchSerialRight",
            path: "/right",
            maxConcurrentOperations: 1,
            readDelay: .milliseconds(30),
            files: remoteRightFiles
        )
        let serialDuration = try await clock.measure {
            let plan = try await FolderSyncService.scanPlan(left: serialLeft, right: serialRight, options: options)
            #expect(plan.items.count == 8)
        }

        let concurrentLeft = InstrumentedDiffSyncEndpoint(
            name: "BenchConcurrentLeft",
            path: "/left",
            maxConcurrentOperations: 4,
            readDelay: .milliseconds(30),
            files: remoteLeftFiles
        )
        let concurrentRight = InstrumentedDiffSyncEndpoint(
            name: "BenchConcurrentRight",
            path: "/right",
            maxConcurrentOperations: 4,
            readDelay: .milliseconds(30),
            files: remoteRightFiles
        )
        let concurrentDuration = try await clock.measure {
            let plan = try await FolderSyncService.scanPlan(left: concurrentLeft, right: concurrentRight, options: options)
            #expect(plan.items.count == 8)
        }

        #expect(concurrentDuration < serialDuration)
    }
}
