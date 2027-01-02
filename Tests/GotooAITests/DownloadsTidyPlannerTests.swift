import Foundation
import Testing
import UniformTypeIdentifiers
@testable import GotooAI

@Suite("DownloadsTidyPlanner Tests")
struct DownloadsTidyPlannerTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-downloads-tidy-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private func writeFile(
        named name: String,
        in dir: URL,
        contents: String = "sample",
        modifiedAt: Date? = nil
    ) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        if let modifiedAt {
            try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: url.path)
        }
        return url
    }

    @Test("DownloadsTidyCategory classifies all 8 kind buckets deterministically via UTType")
    func deterministicUTTypeClassification() {
        let cases: [(String, DownloadsTidyCategory)] = [
            ("photo.png", .images),
            ("vacation.heic", .images),
            ("report.pdf", .documents),
            ("notes.txt", .documents),
            ("readme.md", .documents),
            ("bundle.zip", .archives),
            ("backup.tar.gz", .archives),
            ("podcast.mp3", .audio),
            ("song.wav", .audio),
            ("clip.mp4", .video),
            ("movie.mov", .video),
            ("Gotoo.dmg", .installers),
            ("Installer.pkg", .installers),
            ("main.swift", .code),
            ("config.json", .code),
            ("mystery.unknownext999", .other),
        ]

        for (fileName, expected) in cases {
            let url = URL(fileURLWithPath: "/tmp/\(fileName)")
            #expect(
                DownloadsTidyCategory.classify(url: url) == expected,
                "Expected \(fileName) to classify as \(expected.rawValue)"
            )
        }
    }

    @Test("120-second recency guard protects files with recent modification or added dates")
    func recencyGuardChecksAddedAndModificationDates() throws {
        let now = Date()
        let oldDate = now.addingTimeInterval(-300)
        let recentDate = now.addingTimeInterval(-30)

        #expect(DownloadsTidyPlanner.isWithinRecencyGuard(addedDate: recentDate, modificationDate: oldDate, now: now))
        #expect(DownloadsTidyPlanner.isWithinRecencyGuard(addedDate: oldDate, modificationDate: recentDate, now: now))
        #expect(!DownloadsTidyPlanner.isWithinRecencyGuard(addedDate: oldDate, modificationDate: oldDate, now: now))

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let oldFile = try writeFile(named: "old.pdf", in: dir, modifiedAt: oldDate)
        let recentFile = try writeFile(named: "recent.pdf", in: dir, modifiedAt: recentDate)

        // Pass a future `now` so `oldFile` is older than 120s relative to `addedToDirectoryDateKey` as well,
        // while `recentFile` has a modificationDate within 120s of `futureNow`.
        let futureNow = now.addingTimeInterval(240)
        try FileManager.default.setAttributes(
            [.modificationDate: futureNow.addingTimeInterval(-45)],
            ofItemAtPath: recentFile.path
        )

        let result = DownloadsTidyPlanner.buildPlan(in: dir, now: futureNow)
        let movedSources = Set(
            result.plan.operations
                .filter { $0.kind == .move }
                .compactMap { $0.sourceURL?.lastPathComponent }
        )
        #expect(movedSources == [oldFile.lastPathComponent])
        #expect(result.summary.looseFileCount == 1)
        #expect(result.summary.skippedRecentCount == 1)
        #expect(result.summary.totalSkippedProtectedCount == 1)
    }

    @Test("Excludes transient browser downloads, hidden files, bundles, subfolders, and sensitive files")
    func excludesTransientHiddenBundlesSubfoldersAndSensitiveFiles() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let futureNow = Date().addingTimeInterval(300)
        let oldDate = Date().addingTimeInterval(-300)

        // Eligible loose files
        _ = try writeFile(named: "diagram.png", in: dir, modifiedAt: oldDate)
        _ = try writeFile(named: "archive.zip", in: dir, modifiedAt: oldDate)

        // Transient downloads (all 5 extensions from AutoInboxEngine)
        for ext in AutoInboxEngine.transientDownloadExtensions {
            _ = try writeFile(named: "inflight.\(ext)", in: dir, modifiedAt: oldDate)
        }

        // Hidden file
        _ = try writeFile(named: ".hidden.txt", in: dir, modifiedAt: oldDate)

        // Sensitive files blocked by PrivacyGuard
        _ = try writeFile(named: "server.pem", in: dir, modifiedAt: oldDate)

        // Existing subfolder (must remain untouched)
        let existingSubfolder = dir.appendingPathComponent("Projects", isDirectory: true)
        try FileManager.default.createDirectory(at: existingSubfolder, withIntermediateDirectories: true)
        _ = try writeFile(named: "nested.png", in: existingSubfolder, modifiedAt: oldDate)

        // Bundle package (.app)
        let appBundle = dir.appendingPathComponent("Sample.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appBundle, withIntermediateDirectories: true)

        let result = DownloadsTidyPlanner.buildPlan(in: dir, now: futureNow)
        let movedNames = Set(
            result.plan.operations
                .filter { $0.kind == .move }
                .compactMap { $0.sourceURL?.lastPathComponent }
        )

        #expect(movedNames == ["diagram.png", "archive.zip"])
        #expect(result.summary.looseFileCount == 2)
        #expect(result.summary.skippedActiveDownloadCount == AutoInboxEngine.transientDownloadExtensions.count)
        #expect(result.summary.skippedSensitiveCount >= 1)
        #expect(result.summary.skippedDirectoryCount >= 1)
        #expect(result.plan.privacySkippedCount >= 1)
        #expect(!result.plan.isCloudSuggestion)
    }

    @Test("Resolves filename collisions deterministically against existing files in destination folder")
    func deterministicCollisionResolution() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let futureNow = Date().addingTimeInterval(300)
        let oldDate = Date().addingTimeInterval(-300)

        let docsFolderName = DownloadsTidyCategory.documents.localizedFolderName
        let docsFolder = dir.appendingPathComponent(docsFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: docsFolder, withIntermediateDirectories: true)

        // Pre-populate collision targets in destination folder
        _ = try writeFile(named: "invoice.pdf", in: docsFolder, contents: "existing-1", modifiedAt: oldDate)
        _ = try writeFile(named: "invoice 2.pdf", in: docsFolder, contents: "existing-2", modifiedAt: oldDate)

        // Top-level loose file with same name
        _ = try writeFile(named: "invoice.pdf", in: dir, contents: "incoming", modifiedAt: oldDate)

        let result = DownloadsTidyPlanner.buildPlan(in: dir, now: futureNow)
        let createOps = result.plan.operations.filter { $0.kind == .createDirectory }
        let moveOps = result.plan.operations.filter { $0.kind == .move }

        // Destination folder already exists, so no createDirectory op should be emitted
        #expect(createOps.isEmpty)
        #expect(moveOps.count == 1)
        #expect(moveOps.first?.destinationURL?.lastPathComponent == "invoice 3.pdf")
        #expect(moveOps.first?.hasConflict == false)
    }

    @Test("Emits createDirectory before moves so TransactionJournal rollback restores files and deletes empty folders")
    func createDirectoryOrderingSupportsCleanRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let futureNow = Date().addingTimeInterval(300)
        let oldDate = Date().addingTimeInterval(-300)
        _ = try writeFile(named: "photo.png", in: dir, modifiedAt: oldDate)

        let result = DownloadsTidyPlanner.buildPlan(in: dir, now: futureNow)
        #expect(result.plan.operations.count == 2)
        #expect(result.plan.operations[0].kind == .createDirectory)
        #expect(result.plan.operations[1].kind == .move)
        #expect(result.plan.operations[0].destinationURL?.lastPathComponent == DownloadsTidyCategory.images.localizedFolderName)
    }

    @Test("InstalledInstallerMatcher normalizes version and architecture suffixes and matches installed apps")
    func installedInstallerMatcherNormalizationAndMatching() {
        let apps = [
            InstalledAppDescriptor(normalized: InstalledInstallerMatcher.normalizeAppIdentifier("Firefox"), displayName: "Firefox"),
            InstalledAppDescriptor(
                normalized: InstalledInstallerMatcher.normalizeAppIdentifier("Visual Studio Code"),
                displayName: "Visual Studio Code"
            ),
        ]

        #expect(InstalledInstallerMatcher.normalizeAppIdentifier("Firefox-128.0.1-arm64") == "firefox")
        #expect(
            InstalledInstallerMatcher.matchInstalledAppName(forInstallerStem: "Firefox-128.0.1-arm64", installedApps: apps)
                == "Firefox"
        )
        #expect(
            InstalledInstallerMatcher.matchInstalledAppName(forInstallerStem: "Firefox128esr", installedApps: apps)
                == "Firefox"
        )
        #expect(
            InstalledInstallerMatcher.matchInstalledAppName(forInstallerStem: "UninstalledApp-1.0", installedApps: apps)
                == nil
        )
    }

    @Test("Opt-in screenshot routing and installed-installer Trash emit move and moveToTrash while protecting recent/active files")
    func screenshotRoutingAndInstalledInstallerTrash() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let workDir = root.appendingPathComponent("DesktopSample", isDirectory: true)
        let screenshotsDir = root.appendingPathComponent("Pictures/Screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let now = Date()
        let futureNow = now.addingTimeInterval(300)
        let oldDate = now.addingTimeInterval(-300)

        let screenshotFile = try writeFile(named: "Screenshot 2026-01-01 at 10.00.00.png", in: workDir, modifiedAt: oldDate)
        let regularImage = try writeFile(named: "portrait.png", in: workDir, modifiedAt: oldDate)
        let installedDmg = try writeFile(named: "Firefox-128.0-arm64.dmg", in: workDir, modifiedAt: oldDate)
        let uninstalledDmg = try writeFile(named: "NewTool-1.0.dmg", in: workDir, modifiedAt: oldDate)
        let recentScreenshot = try writeFile(
            named: "Screenshot 2026-01-01 at 10.05.00.png",
            in: workDir,
            modifiedAt: futureNow.addingTimeInterval(-30)
        )
        _ = try writeFile(named: "Firefox-129.0.dmg.crdownload", in: workDir, modifiedAt: oldDate)

        let options = DownloadsTidyOptions(
            routeScreenshotsToPictures: true,
            moveInstalledInstallersToTrash: true,
            screenshotsDestinationDirectory: screenshotsDir,
            installedAppsOverride: [InstalledAppDescriptor(normalized: "firefox", displayName: "Firefox")]
        )

        let result = DownloadsTidyPlanner.buildPlan(in: workDir, now: futureNow, options: options)

        let trashOps = result.plan.operations.filter { $0.kind == .moveToTrash }
        let trashedNames = Set(trashOps.compactMap { $0.sourceURL?.lastPathComponent })
        #expect(trashedNames == [installedDmg.lastPathComponent])
        #expect(result.summary.trashedInstalledInstallerCount == 1)

        let moveOps = result.plan.operations.filter { $0.kind == .move }
        let screenshotMove = moveOps.first { $0.sourceURL?.lastPathComponent == screenshotFile.lastPathComponent }
        #expect(screenshotMove?.destinationURL?.deletingLastPathComponent().standardizedFileURL == screenshotsDir.standardizedFileURL)
        #expect(result.summary.routedScreenshotCount == 1)

        let regularImageMove = moveOps.first { $0.sourceURL?.lastPathComponent == regularImage.lastPathComponent }
        #expect(regularImageMove?.destinationURL?.deletingLastPathComponent().lastPathComponent == DownloadsTidyCategory.images.localizedFolderName)

        let uninstalledDmgMove = moveOps.first { $0.sourceURL?.lastPathComponent == uninstalledDmg.lastPathComponent }
        #expect(uninstalledDmgMove?.destinationURL?.deletingLastPathComponent().lastPathComponent == DownloadsTidyCategory.installers.localizedFolderName)

        // Recent screenshot and active browser download must stay protected
        let allSources = Set(result.plan.operations.compactMap { $0.sourceURL?.lastPathComponent })
        #expect(!allSources.contains(recentScreenshot.lastPathComponent))
        #expect(!allSources.contains("Firefox-129.0.dmg.crdownload"))
        #expect(result.summary.skippedRecentCount == 1)
        #expect(result.summary.skippedActiveDownloadCount == 1)

        // Folder-aware plan title for non-Downloads directory
        #expect(result.plan.title.contains("DesktopSample"))
    }
}
