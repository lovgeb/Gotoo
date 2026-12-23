import AppKit
import Foundation
import GotooAI
import Testing

@testable import GotooCore

@Suite("SmartCleanService & SmartCleanWindowController")
struct SmartCleanTests {

    private func makeTempDir(prefix: String = "gotoo-smartclean") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeBytes(_ count: Int, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(repeating: 0x5A, count: count)
        try data.write(to: url)
    }

    private func makeFakeAppBundle(named name: String, in appsDir: URL) throws -> URL {
        let appURL = appsDir.appendingPathComponent("\(name).app", isDirectory: true)
        let contentsDir = appURL.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
            <key>CFBundleName</key><string>\(name)</string>
            <key>CFBundleIdentifier</key><string>com.example.\(name.lowercased())</string>
            </dict></plist>
            """
        try Data(plist.utf8).write(to: contentsDir.appendingPathComponent("Info.plist"))
        return appURL
    }

    @Test("Detects Xcode DerivedData, npm, Homebrew caches under Safe to clear and skips symlinks")
    func detectsDeveloperCachesAndSkipsSymlinks() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let derivedProject = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/MyApp-abc", isDirectory: true)
        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)
        let brewCache = home.appendingPathComponent("Library/Caches/Homebrew", isDirectory: true)
        let swiftPMCache = home.appendingPathComponent("Library/Caches/org.swift.swiftpm", isDirectory: true)

        try writeBytes(4096, to: derivedProject.appendingPathComponent("Build.o"))
        try writeBytes(2048, to: npmCache.appendingPathComponent("pkg.tgz"))
        try writeBytes(3072, to: brewCache.appendingPathComponent("bottle.tar.gz"))
        try writeBytes(1024, to: swiftPMCache.appendingPathComponent("cache.bin"))

        // Create a symlinked directory inside DerivedData that MUST be skipped.
        let externalTarget = root.appendingPathComponent("ExternalTarget", isDirectory: true)
        try writeBytes(8192, to: externalTarget.appendingPathComponent("secret.dat"))
        let symlinkInDerived = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/LinkedProject")
        try FileManager.default.createSymbolicLink(at: symlinkInDerived, withDestinationURL: externalTarget)

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [root.appendingPathComponent("Applications", isDirectory: true)],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2)
        )

        let result = await SmartCleanService.scan(environment: env)
        #expect(!result.wasCancelled)
        #expect(result.volume.totalBytes == 500_000_000)
        #expect(result.volume.availableBytes == 100_000_000)

        let kinds = Set(result.categories.map(\.kind))
        #expect(kinds.contains(.xcodeDerivedData))
        #expect(kinds.contains(.npmCache))
        #expect(kinds.contains(.homebrewCache))
        #expect(kinds.contains(.developerCaches))

        let safeCategories = result.categories.filter { $0.tier == .safeToClear }
        #expect(safeCategories.count == 4)
        for cat in safeCategories {
            #expect(cat.allSelected, "Safe to clear category \(cat.kind.rawValue) should be checked by default")
        }

        // Verify symlinked directory was excluded.
        let derivedItems = result.categories.first(where: { $0.kind == .xcodeDerivedData })?.items ?? []
        #expect(derivedItems.contains(where: { $0.displayName == "MyApp-abc" }))
        #expect(!derivedItems.contains(where: { $0.displayName == "LinkedProject" }))
    }

    @Test("Detects redundant .dmg installers matching installed apps and duplicates under Your call unchecked by default")
    func detectsRedundantInstallersAndDuplicatesUnchecked() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)

        // Installed app: Firefox.app
        _ = try makeFakeAppBundle(named: "Firefox", in: appsDir)

        // Matching .dmg (should be flagged as redundant)
        let matchingDmg = downloads.appendingPathComponent("Firefox-128.0-arm64.dmg")
        try writeBytes(5000, to: matchingDmg)

        // Uninstalled app .dmg (must NOT be flagged)
        let uninstalledDmg = downloads.appendingPathComponent("UninstalledTool-2.0.dmg")
        try writeBytes(6000, to: uninstalledDmg)

        // Symlinked .dmg (must NOT be flagged)
        let realDmg = root.appendingPathComponent("RealFirefox.dmg")
        try writeBytes(4000, to: realDmg)
        let symlinkDmg = downloads.appendingPathComponent("Firefox-symlink.dmg")
        try FileManager.default.createSymbolicLink(at: symlinkDmg, withDestinationURL: realDmg)

        // Exact byte duplicate pair in Downloads
        let payload = Data(repeating: 0xAB, count: 4096)
        let dupA = downloads.appendingPathComponent("report-original.txt")
        let dupB = downloads.appendingPathComponent("report-copy.txt")
        try payload.write(to: dupA)
        try payload.write(to: dupB)

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: downloads,
            managedApplicationsDirectories: [appsDir],
            volumeTargetURL: root,
            duplicateScanDirectories: [downloads],
            volumeCapacityProvider: { _ in (available: 50_000_000, total: 200_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2)
        )

        let result = await SmartCleanService.scan(environment: env)
        #expect(!result.wasCancelled)

        let installerCat = try #require(result.categories.first(where: { $0.kind == .redundantInstallers }))
        #expect(installerCat.tier == .yourCall)
        #expect(installerCat.items.count == 1)
        #expect(installerCat.items[0].url.lastPathComponent == "Firefox-128.0-arm64.dmg")
        #expect(installerCat.items[0].matchedInstalledAppName == "Firefox")
        #expect(installerCat.items[0].isSelected == false)

        let dupCat = try #require(result.categories.first(where: { $0.kind == .duplicateFiles }))
        #expect(dupCat.tier == .yourCall)
        #expect(!dupCat.items.isEmpty)
        #expect(dupCat.items.allSatisfy { $0.isSelected == false })
    }

    @Test("Clean moves only checked items to Trash, records single UndoService batch, and Undo restores all items")
    func cleanMovesToTrashAndUndoRestores() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let fakeTrash = root.appendingPathComponent("SimulatedTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)

        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)
        let npmFile = npmCache.appendingPathComponent("pkg.tgz")
        let uncheckedDmg = home.appendingPathComponent("Downloads/KeepMe.dmg")
        try writeBytes(2048, to: npmFile)
        try writeBytes(4096, to: uncheckedDmg)

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2),
            trashExecutor: { urls in
                let fm = FileManager.default
                var pairs: [(original: URL, trashed: URL)] = []
                for url in urls {
                    let dst = fakeTrash.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
                    do {
                        try fm.moveItem(at: url, to: dst)
                        pairs.append((original: url, trashed: dst))
                    } catch {
                        return .failure(FileOpError(message: error.localizedDescription))
                    }
                }
                return .success(pairs)
            }
        )

        let checkedItem = SmartCleanItem(
            url: npmCache,
            displayName: "npm Cache",
            detail: "~/.npm",
            sizeBytes: 2048,
            isDirectory: true,
            tier: .safeToClear,
            categoryKind: .npmCache,
            isSelected: true
        )
        let uncheckedItem = SmartCleanItem(
            url: uncheckedDmg,
            displayName: "KeepMe.dmg",
            detail: "Already installed",
            sizeBytes: 4096,
            isDirectory: false,
            tier: .yourCall,
            categoryKind: .redundantInstallers,
            isSelected: false
        )

        let undoService = UndoService()
        let cleanup = await SmartCleanService.clean(
            items: [checkedItem, uncheckedItem],
            undoService: undoService,
            environment: env
        )

        #expect(cleanup.didSucceed)
        #expect(cleanup.trashedPairs.count == 1)
        #expect(cleanup.reclaimedBytes == 2048)
        #expect(!FileManager.default.fileExists(atPath: npmCache.path))
        #expect(FileManager.default.fileExists(atPath: uncheckedDmg.path))
        #expect(undoService.canUndo)

        // Undo (⌘Z) must restore the trashed cache directory back to its original path.
        let undoResult = undoService.undo()
        if case .failure(let err) = undoResult {
            Issue.record("Expected Undo to restore Smart Clean batch, got error: \(err.message)")
        }
        #expect(FileManager.default.fileExists(atPath: npmCache.path))
        #expect(FileManager.default.fileExists(atPath: npmFile.path))
    }

    @Test("Scan respects ToolOperationCancelToken cancellation")
    func scanRespectsCancellation() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let token = ToolOperationCancelToken()
        token.cancel()

        let env = SmartCleanEnvironment(
            homeDirectory: root,
            downloadsDirectory: root,
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: []
        )
        let result = await SmartCleanService.scan(environment: env, cancelToken: token)
        #expect(result.wasCancelled)
        #expect(result.categories.isEmpty)
    }

    @MainActor
    @Test("ShortcutRegistry binds Option+Command+K to smartClean with zero conflicts")
    func shortcutRegistryBindsOptionCommandK() {
        let binding = ShortcutRegistry.defaultBinding(for: .smartClean)
        #expect(binding == KeyBinding(key: "k", modifiers: [.command, .option]))
        for preset in ShortcutPreset.allCases {
            let conflict = ShortcutRegistry.findConflict(for: binding, excluding: .smartClean, preset: preset, custom: [:])
            #expect(conflict == nil)
        }
    }

    @MainActor
    @Test("SmartCleanWindowController uses 0.5pt hairline borders in default contrast mode and wires Empty Trash and StatusBarView trigger")
    func windowControllerBordersAndTriggers() {
        let controller = SmartCleanWindowController(undoService: UndoService(), autoScan: false)
        controller.window?.layoutIfNeeded()

        if !AppState.shared.resolvedTheme.isIncreasedContrast {
            #expect(controller.storageCardBorderWidthForTesting == DesignTokens.strokeHairline)
            #expect(controller.listCardBorderWidthForTesting == DesignTokens.strokeHairline)
            #expect(controller.storageBarForTesting.trackBorderWidthForTesting == DesignTokens.strokeHairline)
        }

        var emptyTrashTriggered = false
        controller.onEmptyTrash = { emptyTrashTriggered = true }
        controller.emptyTrashButtonForTesting.performClick(nil)
        #expect(emptyTrashTriggered)

        let bar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 960, height: 26))
        bar.setFreeSpaceTextForTesting("120 GB")
        bar.layoutSubtreeIfNeeded()
        var smartCleanOpened = false
        bar.onOpenSmartClean = { smartCleanOpened = true }
        bar.freeSpaceButtonForTesting.performClick(nil)
        #expect(smartCleanOpened)
    }
}
