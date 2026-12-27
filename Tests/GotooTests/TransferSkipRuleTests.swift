import Foundation
import Testing
import os
@testable import GotooCore

@Suite(.serialized)
struct TransferSkipRuleTests {
    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-skip-tests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func globAndRelativePathMatching() {
        let nameRule = TransferSkipRule(
            name: "Temp",
            target: .filesOnly,
            matchField: .name,
            matchMode: .glob,
            patterns: ["*.tmp", ".DS_Store"]
        )
        let pathRule = TransferSkipRule(
            name: "Nested Build",
            target: .foldersOnly,
            matchField: .relativePath,
            matchMode: .glob,
            patterns: ["packages/*/dist"]
        )

        #expect(TransferSkipRuleEngine.shouldSkip(TransferSkipCandidate(name: "cache.TMP", isDirectory: false), rules: [nameRule]))
        #expect(TransferSkipRuleEngine.shouldSkip(TransferSkipCandidate(name: ".DS_Store", isDirectory: false), rules: [nameRule]))
        #expect(!TransferSkipRuleEngine.shouldSkip(TransferSkipCandidate(name: "cache.tmp", isDirectory: true), rules: [nameRule]))
        #expect(!TransferSkipRuleEngine.shouldSkip(TransferSkipCandidate(name: "readme.md", isDirectory: false), rules: [nameRule]))

        #expect(
            TransferSkipRuleEngine.shouldSkip(
                TransferSkipCandidate(name: "dist", relativePath: "packages/web/dist", isDirectory: true),
                rules: [pathRule]
            )
        )
        #expect(
            !TransferSkipRuleEngine.shouldSkip(
                TransferSkipCandidate(name: "dist", relativePath: "packages/web/dist", isDirectory: false),
                rules: [pathRule]
            )
        )
        #expect(
            !TransferSkipRuleEngine.shouldSkip(
                TransferSkipCandidate(name: "src", relativePath: "packages/web/src", isDirectory: true),
                rules: [pathRule]
            )
        )
    }

    @Test func regexMatchingAndInvalidRegexSafety() {
        let validRule = TransferSkipRule(
            name: "Logs",
            target: .filesOnly,
            matchField: .relativePath,
            matchMode: .regex,
            patterns: [#"^logs/.*\.(log|gz)$"#]
        )
        let invalidRule = TransferSkipRule(
            name: "Broken Regex",
            target: .any,
            matchField: .name,
            matchMode: .regex,
            patterns: ["[unclosed("]
        )

        #expect(TransferSkipRuleEngine.isValidRegex(#"^logs/.*\.log$"#))
        #expect(!TransferSkipRuleEngine.isValidRegex("[unclosed("))

        #expect(
            TransferSkipRuleEngine.shouldSkip(
                TransferSkipCandidate(name: "app.log", relativePath: "logs/2026/app.log", isDirectory: false),
                rules: [validRule]
            )
        )
        #expect(
            !TransferSkipRuleEngine.shouldSkip(
                TransferSkipCandidate(name: "app.txt", relativePath: "logs/2026/app.txt", isDirectory: false),
                rules: [validRule]
            )
        )
        #expect(
            !TransferSkipRuleEngine.shouldSkip(
                TransferSkipCandidate(name: "anything.txt", isDirectory: false),
                rules: [invalidRule]
            )
        )
    }

    @Test func sizeAndModificationDateThresholds() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let largeFileRule = TransferSkipRule(
            name: "Large Files",
            target: .filesOnly,
            minSizeBytes: 10 * 1024 * 1024
        )
        let oldFileRule = TransferSkipRule(
            name: "Old Files",
            target: .filesOnly,
            minModifiedAgeHours: 24
        )
        let recentFileRule = TransferSkipRule(
            name: "Recent Files",
            target: .filesOnly,
            maxModifiedAgeHours: 2
        )

        let big = TransferSkipCandidate(name: "video.mov", isDirectory: false, fileSize: 20 * 1024 * 1024, modificationDate: now)
        let small = TransferSkipCandidate(name: "note.txt", isDirectory: false, fileSize: 1024, modificationDate: now)
        let folder = TransferSkipCandidate(name: "dir", isDirectory: true, fileSize: nil, modificationDate: now)

        #expect(TransferSkipRuleEngine.shouldSkip(big, rules: [largeFileRule], now: now))
        #expect(!TransferSkipRuleEngine.shouldSkip(small, rules: [largeFileRule], now: now))
        #expect(!TransferSkipRuleEngine.shouldSkip(folder, rules: [largeFileRule], now: now))

        let oldDate = now.addingTimeInterval(-48 * 3600)
        let freshDate = now.addingTimeInterval(-30 * 60)
        #expect(
            TransferSkipRuleEngine.shouldSkip(
                TransferSkipCandidate(name: "archive.tar", isDirectory: false, fileSize: 100, modificationDate: oldDate),
                rules: [oldFileRule],
                now: now
            )
        )
        #expect(
            !TransferSkipRuleEngine.shouldSkip(
                TransferSkipCandidate(name: "fresh.txt", isDirectory: false, fileSize: 100, modificationDate: freshDate),
                rules: [oldFileRule],
                now: now
            )
        )
        #expect(
            TransferSkipRuleEngine.shouldSkip(
                TransferSkipCandidate(name: "fresh.txt", isDirectory: false, fileSize: 100, modificationDate: freshDate),
                rules: [recentFileRule],
                now: now
            )
        )
        #expect(
            !TransferSkipRuleEngine.shouldSkip(
                TransferSkipCandidate(name: "old.txt", isDirectory: false, fileSize: 100, modificationDate: oldDate),
                rules: [recentFileRule],
                now: now
            )
        )
    }

    @Test func perServerOverrideResolution() {
        let globalRules = TransferSkipRuleEngine.defaultPresetRules
        let serverRule = TransferSkipRule(name: "Env Files", patterns: [".env", "*.secret"])

        let inheritServer = ServerConnectionConfig(
            name: "Prod",
            kind: .sftp,
            host: "prod.example.com",
            disabledSkipPresetKeys: ["git-metadata"],
            customSkipRules: [serverRule]
        )
        let resolvedInherit = TransferSkipRuleEngine.resolveRules(
            globalEnabled: true,
            globalRules: globalRules,
            server: inheritServer
        )
        let hasGitPreset = resolvedInherit.contains { $0.presetKey == "git-metadata" }
        let hasMacOSPreset = resolvedInherit.contains { $0.presetKey == "macos-metadata" }
        let hasServerRule = resolvedInherit.contains { $0.name == "Env Files" }
        #expect(!hasGitPreset)
        #expect(hasMacOSPreset)
        #expect(hasServerRule)

        let disableAllServer = ServerConnectionConfig(
            name: "Backup",
            kind: .sftp,
            host: "backup.example.com",
            skipRuleOverrideMode: .disableAll,
            customSkipRules: [serverRule]
        )
        let resolvedDisabled = TransferSkipRuleEngine.resolveRules(
            globalEnabled: true,
            globalRules: globalRules,
            server: disableAllServer
        )
        #expect(resolvedDisabled.isEmpty)

        let customOnlyServer = ServerConnectionConfig(
            name: "Custom",
            kind: .webdav,
            host: "dav.example.com",
            skipRuleOverrideMode: .customOnly,
            customSkipRules: [serverRule]
        )
        let resolvedCustomOnly = TransferSkipRuleEngine.resolveRules(
            globalEnabled: true,
            globalRules: globalRules,
            server: customOnlyServer
        )
        #expect(resolvedCustomOnly.count == 1)
        #expect(resolvedCustomOnly.first?.name == "Env Files")
    }

    @Test func backwardCompatibleDecoding() throws {
        let legacySettingsJSON = Data(#"{"showHiddenFiles": true}"#.utf8)
        let decodedSettings = try JSONDecoder().decode(UserSettings.self, from: legacySettingsJSON)
        #expect(decodedSettings.showHiddenFiles)
        #expect(decodedSettings.transferSkipRulesEnabled)
        #expect(decodedSettings.transferSkipRules.count == TransferSkipRuleEngine.defaultPresetRules.count)

        let legacyServerJSON = Data(
            #"{"id":"00000000-0000-0000-0000-000000000001","name":"NAS","kind":"SFTP","host":"10.0.0.2","port":22,"username":"root","basePath":"/","useTLS":false}"#
                .utf8
        )
        let decodedServer = try JSONDecoder().decode(ServerConnectionConfig.self, from: legacyServerJSON)
        #expect(decodedServer.skipRuleOverrideMode == .inherit)
        #expect(decodedServer.disabledSkipPresetKeys.isEmpty)
        #expect(decodedServer.customSkipRules.isEmpty)

        let legacyPresetJSON = Data(
            #"{"id":"00000000-0000-0000-0000-000000000002","name":"Sync","leftEndpoint":{"local":{"path":"/tmp/a"}},"rightEndpoint":{"local":{"path":"/tmp/b"}},"mode":"updateRight","includeHidden":false,"deleteExtraneous":false,"excludePatterns":[".DS_Store"]}"#
                .utf8
        )
        let decodedPreset = try JSONDecoder().decode(SyncPreset.self, from: legacyPresetJSON)
        #expect(decodedPreset.useGlobalSkipRules)
    }

    @Test func archiveExcludePatternsOnlyIncludesGlobRules() {
        let rules = [
            TransferSkipRule(name: "Glob", isEnabled: true, matchMode: .glob, patterns: [".DS_Store", "*.tmp"]),
            TransferSkipRule(name: "Regex", isEnabled: true, matchMode: .regex, patterns: [#".*\.bak$"#]),
            TransferSkipRule(name: "Disabled", isEnabled: false, matchMode: .glob, patterns: ["*.disabled"]),
        ]
        let patterns = TransferSkipRuleEngine.activeArchiveExcludePatterns(rules: rules)
        #expect(patterns.contains(".DS_Store"))
        #expect(patterns.contains("*/.DS_Store"))
        #expect(patterns.contains("*.tmp"))
        #expect(!patterns.contains(#".*\.bak$"#))
        #expect(!patterns.contains("*.disabled"))
    }

    @Test func localCopyAndMergePruneSkippedDirectories() throws {
        let root = try makeTempDir("copy-prune")
        defer { try? FileManager.default.removeItem(at: root) }

        let src = root.appendingPathComponent("project", isDirectory: true)
        let dst = root.appendingPathComponent("dest/project", isDirectory: true)
        let nodeModules = src.appendingPathComponent("node_modules/pkg", isDirectory: true)
        let srcCode = src.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: nodeModules, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: srcCode, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)

        try Data("keep".utf8).write(to: srcCode.appendingPathComponent("app.swift"))
        try Data("skip".utf8).write(to: srcCode.appendingPathComponent("scratch.tmp"))
        try Data("dep".utf8).write(to: nodeModules.appendingPathComponent("index.js"))

        let rules = [
            TransferSkipRule(name: "Node", target: .foldersOnly, patterns: ["node_modules"]),
            TransferSkipRule(name: "Temp", target: .filesOnly, patterns: ["*.tmp"]),
        ]
        let skipped = OSAllocatedUnfairLock(initialState: 0)
        let copyResult = FileService.copyItemWithProgress(
            from: src,
            to: dst,
            isCancelled: { false },
            skipRules: rules,
            onItemSkipped: { skipped.withLock { $0 += 1 } },
            onBytesCopied: { _ in }
        )
        #expect((try? copyResult.get()) != nil)
        #expect(skipped.withLock { $0 } == 2)
        #expect(FileManager.default.fileExists(atPath: dst.appendingPathComponent("src/app.swift").path))
        #expect(!FileManager.default.fileExists(atPath: dst.appendingPathComponent("src/scratch.tmp").path))
        #expect(!FileManager.default.fileExists(atPath: dst.appendingPathComponent("node_modules").path))
    }

    @Test func moveSafetyPreservesSkippedSourceItems() throws {
        let root = try makeTempDir("move-safety")
        defer { try? FileManager.default.removeItem(at: root) }

        let srcFolder = root.appendingPathComponent("srcFolder", isDirectory: true)
        let dstParent = root.appendingPathComponent("dstParent", isDirectory: true)
        try FileManager.default.createDirectory(at: srcFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dstParent, withIntermediateDirectories: true)

        let keepFile = srcFolder.appendingPathComponent("keep.txt")
        let skipFile = srcFolder.appendingPathComponent("ignored.tmp")
        try Data("hello".utf8).write(to: keepFile)
        try Data("do-not-delete".utf8).write(to: skipFile)

        let rules = [
            TransferSkipRule(name: "Temp", target: .filesOnly, patterns: ["*.tmp"])
        ]
        let taskItem = TaskQueue.TaskItem(kind: .move, title: "Move Test", destination: dstParent)
        let result = TaskQueue.runPerItemTransfer(
            urls: [srcFolder],
            destination: dstParent,
            isMove: true,
            conflictPolicy: .overwrite,
            task: taskItem,
            skipRules: rules
        )
        #expect((try? result.get()) != nil)
        #expect(taskItem.skippedItemCount == 1)

        let movedKeep = dstParent.appendingPathComponent("srcFolder/keep.txt")
        let movedSkip = dstParent.appendingPathComponent("srcFolder/ignored.tmp")
        #expect(FileManager.default.fileExists(atPath: movedKeep.path))
        #expect(!FileManager.default.fileExists(atPath: movedSkip.path))
        // Non-skipped source file was moved out, while skipped source file remains untouched in place.
        #expect(!FileManager.default.fileExists(atPath: keepFile.path))
        #expect(FileManager.default.fileExists(atPath: skipFile.path))
    }

    @Test func sftpDirectoryPlannerPrunesSkippedEntries() throws {
        let root = try makeTempDir("sftp-plan")
        defer { try? FileManager.default.removeItem(at: root) }

        let project = root.appendingPathComponent("site", isDirectory: true)
        let gitDir = project.appendingPathComponent(".git/objects", isDirectory: true)
        let assetsDir = project.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)

        try Data("html".utf8).write(to: project.appendingPathComponent("index.html"))
        try Data("obj".utf8).write(to: gitDir.appendingPathComponent("abc"))
        try Data("css".utf8).write(to: assetsDir.appendingPathComponent("style.css"))
        try Data("tmp".utf8).write(to: assetsDir.appendingPathComponent("draft.tmp"))

        let rules = [
            TransferSkipRule(name: "Git", target: .foldersOnly, patterns: [".git"]),
            TransferSkipRule(name: "Temp", target: .filesOnly, patterns: ["*.tmp"]),
        ]
        let plan = try LocalDirectoryUploadPlanner.plan(localURL: project, remoteRootPath: "/var/www", skipRules: rules).get()
        #expect(plan.skippedCount == 2)
        let remoteFiles = Set(plan.files.map(\.remotePath))
        #expect(remoteFiles.contains("/var/www/index.html"))
        #expect(remoteFiles.contains("/var/www/assets/style.css"))
        #expect(!remoteFiles.contains("/var/www/assets/draft.tmp"))
        let hasGitDir = plan.directories.contains { $0.contains(".git") }
        #expect(!hasGitDir)
    }

    @Test func folderSyncCombinesGlobalSkipRulesAndReportsSkippedCount() async throws {
        let root = try makeTempDir("sync-skip")
        defer { try? FileManager.default.removeItem(at: root) }

        let left = root.appendingPathComponent("left", isDirectory: true)
        let right = root.appendingPathComponent("right", isDirectory: true)
        try FileManager.default.createDirectory(at: left.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)

        try Data("keep".utf8).write(to: left.appendingPathComponent("main.swift"))
        try Data("dep".utf8).write(to: left.appendingPathComponent("node_modules/pkg.js"))
        try Data("temp".utf8).write(to: left.appendingPathComponent("work.tmp"))

        let skipRules = [
            TransferSkipRule(name: "Node", target: .foldersOnly, patterns: ["node_modules"])
        ]
        let options = FolderSyncOptions(
            mode: .updateRight,
            includeHidden: false,
            deleteExtraneous: false,
            excludePatterns: ["*.tmp"],
            compareContentByHash: false,
            useGlobalSkipRules: true,
            skipRules: skipRules
        )

        let plan = try await FolderSyncService.scanPlan(
            left: LocalSyncEndpoint(rootURL: left),
            right: LocalSyncEndpoint(rootURL: right),
            options: options
        )
        #expect(plan.items.map(\.relativePath) == ["main.swift"])
        #expect(plan.skippedCount == 2)
    }
}
