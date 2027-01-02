import AppKit
import Foundation
import GotooAI
@preconcurrency import Quartz
import Testing

@testable import GotooCore

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        self.storage = value
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func set(_ newValue: Value) {
        lock.lock()
        storage = newValue
        lock.unlock()
    }

    @discardableResult
    func modify<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}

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
                var failures: [FileService.PartialTrashFailure] = []
                for url in urls {
                    let dst = fakeTrash.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
                    do {
                        try fm.moveItem(at: url, to: dst)
                        pairs.append((original: url, trashed: dst))
                    } catch {
                        failures.append(FileService.PartialTrashFailure(url: url, message: error.localizedDescription))
                    }
                }
                return FileService.PartialTrashResult(trashed: pairs, failures: failures)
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

    @MainActor
    @Test("Partial failure records Undo batch for succeeded items, invalidates trashed directory cache, removes trashed rows, and keeps failed row")
    func partialFailureRecordsUndoAndUpdatesUI() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let fakeTrash = root.appendingPathComponent("SimulatedTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)

        let dirA = home.appendingPathComponent("Library/Caches/Homebrew", isDirectory: true)
        let dirB = home.appendingPathComponent("Library/Caches/pip", isDirectory: true)
        let lockedDir = home.appendingPathComponent("Library/Caches/LockedCache", isDirectory: true)
        try writeBytes(1024, to: dirA.appendingPathComponent("a.bin"))
        try writeBytes(2048, to: dirB.appendingPathComponent("b.bin"))
        try writeBytes(4096, to: lockedDir.appendingPathComponent("c.bin"))

        let calcCounts = LockedBox<[String: Int]>([:])
        let sizeCache = DirectorySizeCache(maxConcurrentScans: 2) { url, _ in
            let path = url.standardizedFileURL.path
            calcCounts.modify { $0[path, default: 0] += 1 }
            return (bytes: 1024, itemCount: 1)
        }
        _ = await sizeCache.size(for: dirA, allowPackageRoot: true)
        _ = await sizeCache.size(for: dirB, allowPackageRoot: true)
        _ = await sizeCache.size(for: lockedDir, allowPackageRoot: true)
        #expect(calcCounts.get()[dirA.standardizedFileURL.path] == 1)
        #expect(calcCounts.get()[dirB.standardizedFileURL.path] == 1)
        #expect(calcCounts.get()[lockedDir.standardizedFileURL.path] == 1)

        let lockedPath = lockedDir.standardizedFileURL.path
        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: sizeCache,
            trashExecutor: { urls in
                let fm = FileManager.default
                var pairs: [(original: URL, trashed: URL)] = []
                var failures: [FileService.PartialTrashFailure] = []
                for url in urls {
                    if url.standardizedFileURL.path == lockedPath {
                        failures.append(
                            FileService.PartialTrashFailure(
                                url: url,
                                message: "\(url.lastPathComponent)：Operation not permitted"
                            )
                        )
                        continue
                    }
                    let dst = fakeTrash.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
                    do {
                        try fm.moveItem(at: url, to: dst)
                        pairs.append((original: url, trashed: dst))
                    } catch {
                        failures.append(FileService.PartialTrashFailure(url: url, message: error.localizedDescription))
                    }
                }
                return FileService.PartialTrashResult(trashed: pairs, failures: failures)
            }
        )

        let items = [
            SmartCleanItem(
                url: dirA,
                displayName: "Homebrew Cache",
                detail: "~/Library/Caches/Homebrew",
                sizeBytes: 1024,
                isDirectory: true,
                allowPackageRoot: true,
                tier: .safeToClear,
                categoryKind: .developerCaches,
                isSelected: true
            ),
            SmartCleanItem(
                url: dirB,
                displayName: "pip Cache",
                detail: "~/Library/Caches/pip",
                sizeBytes: 2048,
                isDirectory: true,
                allowPackageRoot: true,
                tier: .safeToClear,
                categoryKind: .developerCaches,
                isSelected: true
            ),
            SmartCleanItem(
                url: lockedDir,
                displayName: "LockedCache",
                detail: "~/Library/Caches/LockedCache",
                sizeBytes: 4096,
                isDirectory: true,
                allowPackageRoot: true,
                tier: .safeToClear,
                categoryKind: .developerCaches,
                isSelected: true
            ),
        ]

        let scan = SmartCleanScanResult(
            volume: SmartCleanVolumeBreakdown(
                volumeURL: root,
                totalBytes: 500_000_000,
                availableBytes: 100_000_000,
                safeReclaimableBytes: 7168,
                yourCallReclaimableBytes: 0
            ),
            categories: [SmartCleanCategory(kind: .developerCaches, items: items, isExpanded: true)]
        )

        let undoService = UndoService()
        let controller = SmartCleanWindowController(undoService: undoService, environment: env, autoScan: false)
        controller.loadScanResultForTesting(scan)

        let cleanup = await controller.performCleanForTesting()
        #expect(!cleanup.didSucceed)
        #expect(cleanup.trashedPairs.count == 2)
        #expect(cleanup.failures.count == 1)
        #expect(cleanup.reclaimedBytes == 3072)
        #expect(undoService.canUndo)

        // Only the 1 failed row remains in the UI table; the 2 trashed rows disappeared.
        let remainingItems = controller.categoriesForTesting.flatMap(\.items)
        #expect(remainingItems.count == 1)
        #expect(remainingItems[0].url == lockedDir.standardizedFileURL)

        // Status label reports both moved count and the failed item error.
        let status = controller.statusTextForTesting
        #expect(status.contains("2"))
        #expect(status.contains("LockedCache"))
        #expect(status.contains("Operation not permitted"))

        // Undo restores both succeeded items back to their original paths.
        let undoResult = undoService.undo()
        if case .failure(let err) = undoResult {
            Issue.record("Expected Undo to restore 2 trashed items from partial failure batch, got error: \(err.message)")
        }
        #expect(FileManager.default.fileExists(atPath: dirA.path))
        #expect(FileManager.default.fileExists(atPath: dirB.path))

        // DirectorySizeCache was invalidated for dirA and dirB (re-computed on next query),
        // while lockedDir remained cached.
        _ = await sizeCache.size(for: dirA, allowPackageRoot: true)
        _ = await sizeCache.size(for: dirB, allowPackageRoot: true)
        _ = await sizeCache.size(for: lockedDir, allowPackageRoot: true)
        #expect(calcCounts.get()[dirA.standardizedFileURL.path] == 2)
        #expect(calcCounts.get()[dirB.standardizedFileURL.path] == 2)
        #expect(calcCounts.get()[lockedDir.standardizedFileURL.path] == 1)
    }

    @MainActor
    @Test("Moving items to Trash keeps truthful volume capacity and Empty Trash refresh updates storageBar and volumeSummaryLabel")
    func truthfulVolumeCapacityAndEmptyTrashRefresh() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let fakeTrash = root.appendingPathComponent("SimulatedTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)

        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)
        try writeBytes(4096, to: npmCache.appendingPathComponent("pkg.tgz"))

        let capacityBox = LockedBox<(available: Int64, total: Int64)>((available: 100_000_000, total: 500_000_000))
        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            volumeCapacityProvider: { _ in capacityBox.get() },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2),
            trashExecutor: { urls in
                let fm = FileManager.default
                var pairs: [(original: URL, trashed: URL)] = []
                for url in urls {
                    let dst = fakeTrash.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
                    if (try? fm.moveItem(at: url, to: dst)) != nil {
                        pairs.append((original: url, trashed: dst))
                    }
                }
                return FileService.PartialTrashResult(trashed: pairs)
            }
        )

        let declaredBytes: Int64 = 20_000_000
        let item = SmartCleanItem(
            url: npmCache,
            displayName: "npm Cache",
            detail: "~/.npm",
            sizeBytes: declaredBytes,
            isDirectory: true,
            allowPackageRoot: true,
            tier: .safeToClear,
            categoryKind: .npmCache,
            isSelected: true
        )
        let scan = SmartCleanScanResult(
            volume: SmartCleanVolumeBreakdown(
                volumeURL: root,
                totalBytes: 500_000_000,
                availableBytes: 100_000_000,
                safeReclaimableBytes: declaredBytes,
                yourCallReclaimableBytes: 0
            ),
            categories: [SmartCleanCategory(kind: .npmCache, items: [item], isExpanded: false)]
        )

        let controller = SmartCleanWindowController(undoService: UndoService(), environment: env, autoScan: false)
        controller.loadScanResultForTesting(scan)

        let cleanup = await controller.performCleanForTesting()
        #expect(cleanup.didSucceed)
        #expect(cleanup.trashedPairs.count == 1)
        #expect(cleanup.reclaimedBytes == declaredBytes)

        // Available bytes must remain at the live OS value (100 MB), NOT synthetically inflated to 120 MB.
        #expect(controller.storageBarForTesting.breakdown.availableBytes == 100_000_000)
        let expectedInitialSummary = String(
            format: GotooL10n.text("smartClean.volume.summary", defaultValue: "%@ available of %@"),
            FileSizeFormatter.formatSystem(100_000_000),
            FileSizeFormatter.formatSystem(500_000_000)
        )
        #expect(controller.volumeSummaryTextForTesting == expectedInitialSummary)

        let expectedCleanStatus = String(
            format: GotooL10n.text(
                "smartClean.status.cleanedSummary",
                defaultValue: "Moved %d items (%@) to Trash · Empty Trash to free space (⌘Z to Undo)"
            ),
            1,
            FileSizeFormatter.formatSystem(declaredBytes)
        )
        #expect(controller.statusTextForTesting == expectedCleanStatus)

        // Simulating Empty Trash completion updates live volume capacity and refreshes storageBar + volumeSummaryLabel.
        capacityBox.set((available: 120_000_000, total: 500_000_000))
        await controller.refreshVolumeCapacityNow()
        #expect(controller.storageBarForTesting.breakdown.availableBytes == 120_000_000)
        let expectedRefreshedSummary = String(
            format: GotooL10n.text("smartClean.volume.summary", defaultValue: "%@ available of %@"),
            FileSizeFormatter.formatSystem(120_000_000),
            FileSizeFormatter.formatSystem(500_000_000)
        )
        #expect(controller.volumeSummaryTextForTesting == expectedRefreshedSummary)
    }

    @Test("Package-flagged cache roots pass clean re-validation with allowPackageRoot while symlinks remain rejected")
    func packageFlaggedCacheRootPassesCleanAndSymlinkRejected() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let fakeTrash = root.appendingPathComponent("SimulatedTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)

        // Verify scanDeveloperCaches marks non-expanded cache roots with allowPackageRoot = true
        // and expanded DerivedData children with allowPackageRoot = false.
        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)
        let derivedChild = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/SampleApp-xyz", isDirectory: true)
        try writeBytes(1024, to: npmCache.appendingPathComponent("cache.tgz"))
        try writeBytes(2048, to: derivedChild.appendingPathComponent("Build.o"))

        // Create a package-flagged directory (.bundle) and a symlinked directory.
        let packageCacheRoot = home.appendingPathComponent("Library/Caches/PackageCache.bundle", isDirectory: true)
        try writeBytes(3072, to: packageCacheRoot.appendingPathComponent("payload.bin"))

        let externalTarget = root.appendingPathComponent("ExternalTarget", isDirectory: true)
        try writeBytes(4096, to: externalTarget.appendingPathComponent("secret.bin"))
        let symlinkCache = home.appendingPathComponent("Library/Caches/LinkedCache")
        try FileManager.default.createSymbolicLink(at: symlinkCache, withDestinationURL: externalTarget)

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2),
            trashExecutor: { urls in
                let fm = FileManager.default
                var pairs: [(original: URL, trashed: URL)] = []
                for url in urls {
                    let dst = fakeTrash.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
                    if (try? fm.moveItem(at: url, to: dst)) != nil {
                        pairs.append((original: url, trashed: dst))
                    }
                }
                return FileService.PartialTrashResult(trashed: pairs)
            }
        )

        let scanResult = await SmartCleanService.scan(environment: env)
        let npmItem = try #require(scanResult.categories.first(where: { $0.kind == .npmCache })?.items.first)
        #expect(npmItem.allowPackageRoot == true)
        let derivedItem = try #require(scanResult.categories.first(where: { $0.kind == .xcodeDerivedData })?.items.first)
        #expect(derivedItem.allowPackageRoot == false)

        // Package-flagged cache root with allowPackageRoot: true moves to Trash normally,
        // while a symlink even with allowPackageRoot: true is rejected and reported in skippedPaths.
        let packageItem = SmartCleanItem(
            url: packageCacheRoot,
            displayName: "PackageCache.bundle",
            detail: "~/Library/Caches/PackageCache.bundle",
            sizeBytes: 3072,
            isDirectory: true,
            allowPackageRoot: true,
            tier: .safeToClear,
            categoryKind: .developerCaches,
            isSelected: true
        )
        let symlinkItem = SmartCleanItem(
            url: symlinkCache,
            displayName: "LinkedCache",
            detail: "~/Library/Caches/LinkedCache",
            sizeBytes: 4096,
            isDirectory: true,
            allowPackageRoot: true,
            tier: .safeToClear,
            categoryKind: .developerCaches,
            isSelected: true
        )

        let cleanup = await SmartCleanService.clean(
            items: [packageItem, symlinkItem],
            undoService: UndoService(),
            environment: env
        )
        #expect(cleanup.didSucceed)
        #expect(cleanup.trashedPairs.count == 1)
        #expect(cleanup.trashedPairs[0].original == packageCacheRoot.standardizedFileURL)
        #expect(cleanup.skippedPaths == [symlinkCache.standardizedFileURL.path])
        #expect(!FileManager.default.fileExists(atPath: packageCacheRoot.path))
        #expect(FileManager.default.fileExists(atPath: externalTarget.path))
    }

    @MainActor
    @Test("Vanished selected items are removed from SmartCleanWindowController and announce localized status")
    func vanishedSelectedItemsRemoveRowsAndShowStatus() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let vanishedDmg = home.appendingPathComponent("Downloads/OldApp.dmg")
        try writeBytes(4096, to: vanishedDmg)

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2)
        )

        let item = SmartCleanItem(
            url: vanishedDmg,
            displayName: "OldApp.dmg",
            detail: "Already installed",
            sizeBytes: 4096,
            isDirectory: false,
            tier: .yourCall,
            categoryKind: .redundantInstallers,
            isSelected: true
        )
        let scan = SmartCleanScanResult(
            volume: SmartCleanVolumeBreakdown(
                volumeURL: root,
                totalBytes: 500_000_000,
                availableBytes: 100_000_000,
                safeReclaimableBytes: 0,
                yourCallReclaimableBytes: 4096
            ),
            categories: [SmartCleanCategory(kind: .redundantInstallers, items: [item], isExpanded: true)]
        )

        let controller = SmartCleanWindowController(undoService: UndoService(), environment: env, autoScan: false)
        controller.loadScanResultForTesting(scan)

        // Delete the file externally before the user clicks Clean.
        try FileManager.default.removeItem(at: vanishedDmg)

        let cleanup = await controller.performCleanForTesting()
        #expect(cleanup.didSucceed)
        #expect(cleanup.trashedPairs.isEmpty)
        #expect(cleanup.skippedPaths == [vanishedDmg.standardizedFileURL.path])
        #expect(controller.categoriesForTesting.isEmpty)

        let expectedStatus = String(
            format: GotooL10n.text(
                "smartClean.status.skippedOnlySummary",
                defaultValue: "%d selected items were already removed or unavailable — nothing moved to Trash"
            ),
            1
        )
        #expect(controller.statusTextForTesting == expectedStatus)
    }

    @Test("scanDeveloperCaches uses multiple concurrent DirectorySizeCache slots up to maxConcurrentScans")
    func concurrentDirectorySizeCacheSlotUsage() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let derivedA = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/AppA", isDirectory: true)
        let derivedB = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/AppB", isDirectory: true)
        let derivedC = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/AppC", isDirectory: true)
        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)
        let brewCache = home.appendingPathComponent("Library/Caches/Homebrew", isDirectory: true)
        let swiftPMCache = home.appendingPathComponent("Library/Caches/org.swift.swiftpm", isDirectory: true)

        for dir in [derivedA, derivedB, derivedC, npmCache, brewCache, swiftPMCache] {
            try writeBytes(2048, to: dir.appendingPathComponent("payload.bin"))
        }

        let concurrencyStats = LockedBox<(active: Int, maxActive: Int)>((0, 0))
        let sizeCache = DirectorySizeCache(maxConcurrentScans: 3) { _, _ in
            concurrencyStats.modify { stats in
                stats.active += 1
                if stats.active > stats.maxActive {
                    stats.maxActive = stats.active
                }
            }
            defer {
                concurrencyStats.modify { stats in
                    stats.active -= 1
                }
            }
            Thread.sleep(forTimeInterval: 0.06)
            return (bytes: 2048, itemCount: 1)
        }

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: sizeCache
        )

        let result = await SmartCleanService.scan(environment: env)
        #expect(!result.wasCancelled)

        let observed = concurrencyStats.get()
        #expect(observed.maxActive >= 2)
        #expect(observed.maxActive <= 3)

        let totalItems = result.categories.flatMap(\.items)
        #expect(totalItems.count == 6)
    }

    @Test("SmartCleanService.scan overlaps developer caches, redundant installers, and duplicate file stages")
    func scanStagesOverlapInExecutionTime() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        try writeBytes(4096, to: npmCache.appendingPathComponent("pkg.tgz"))

        _ = try makeFakeAppBundle(named: "Firefox", in: appsDir)
        try writeBytes(5000, to: downloads.appendingPathComponent("Firefox-128.0.dmg"))

        let dupPayload = Data(repeating: 0xCD, count: 4096)
        try dupPayload.write(to: downloads.appendingPathComponent("dup-one.txt"))
        try dupPayload.write(to: downloads.appendingPathComponent("dup-two.txt"))

        struct StageOverlapState: Sendable {
            var active: Set<SmartCleanService.ScanStage> = []
            var started: Set<SmartCleanService.ScanStage> = []
            var signaled = false
            var maxConcurrentStages = 0
        }

        let bothOtherStagesStarted = DispatchSemaphore(value: 0)
        let state = LockedBox(StageOverlapState())
        let waitSucceeded = LockedBox<Bool>(false)

        let sizeCache = DirectorySizeCache(maxConcurrentScans: 2) { _, _ in
            let outcome = bothOtherStagesStarted.wait(timeout: .now() + 5.0)
            waitSucceeded.set(outcome == .success)
            return (bytes: 4096, itemCount: 1)
        }

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: downloads,
            managedApplicationsDirectories: [appsDir],
            volumeTargetURL: root,
            duplicateScanDirectories: [downloads],
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: sizeCache
        )

        let result = await SmartCleanService.scanForTesting(
            environment: env,
            onStageEvent: { stage, isStarting in
                let shouldSignal = state.modify { current -> Bool in
                    if isStarting {
                        current.active.insert(stage)
                        current.started.insert(stage)
                        if current.active.count > current.maxConcurrentStages {
                            current.maxConcurrentStages = current.active.count
                        }
                        let otherStagesStarted = current.started.contains(.redundantInstallers) && current.started.contains(.duplicateFiles)
                        if !current.signaled && otherStagesStarted {
                            current.signaled = true
                            return true
                        }
                    } else {
                        current.active.remove(stage)
                    }
                    return false
                }
                if shouldSignal {
                    bothOtherStagesStarted.signal()
                }
            }
        )

        #expect(!result.wasCancelled)
        #expect(waitSucceeded.get(), "Installer and duplicate stages should start while developer caches scan is in flight")
        #expect(state.get().maxConcurrentStages >= 2)

        let kinds = Set(result.categories.map(\.kind))
        #expect(kinds.contains(.npmCache))
        #expect(kinds.contains(.redundantInstallers))
        #expect(kinds.contains(.duplicateFiles))
    }

    @Test("SmartCleanService.scan emits monotonic progress from 0 to total and ends with Scan complete")
    func monotonicProgressUnderOutOfOrderStageCompletion() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        try writeBytes(2048, to: npmCache.appendingPathComponent("pkg.tgz"))
        _ = try makeFakeAppBundle(named: "Firefox", in: appsDir)
        try writeBytes(4096, to: downloads.appendingPathComponent("Firefox-128.0.dmg"))

        let dupPayload = Data(repeating: 0xEF, count: 2048)
        try dupPayload.write(to: downloads.appendingPathComponent("copy-a.txt"))
        try dupPayload.write(to: downloads.appendingPathComponent("copy-b.txt"))

        let sizeCache = DirectorySizeCache(maxConcurrentScans: 2) { _, _ in
            Thread.sleep(forTimeInterval: 0.08)
            return (bytes: 2048, itemCount: 1)
        }

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: downloads,
            managedApplicationsDirectories: [appsDir],
            volumeTargetURL: root,
            duplicateScanDirectories: [downloads],
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: sizeCache
        )

        let eventsBox = LockedBox<[ToolOperationProgress]>([])
        let result = await SmartCleanService.scan(
            environment: env,
            onProgress: { progress in
                eventsBox.modify { $0.append(progress) }
            }
        )

        #expect(!result.wasCancelled)
        let events = eventsBox.get()
        #expect(events.count >= 4)
        #expect(events.first?.completed == 0)

        for idx in 1..<events.count {
            #expect(events[idx].completed >= events[idx - 1].completed)
            #expect(events[idx].total == events[idx - 1].total)
        }

        let last = try #require(events.last)
        #expect(last.total > 0)
        #expect(last.completed == last.total)
        #expect(last.message == GotooL10n.text("smartClean.progress.complete", defaultValue: "Scan complete"))
    }

    @Test("Concurrent scan assembles categories in canonical order and tie-breaks equal item sizes by path")
    func deterministicCategoryAndItemOrdering() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)

        let derivedAlpha = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/AlphaApp", isDirectory: true)
        let derivedMid = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/MidApp", isDirectory: true)
        let derivedZeta = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/ZetaApp", isDirectory: true)
        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)
        let brewCache = home.appendingPathComponent("Library/Caches/Homebrew", isDirectory: true)
        let swiftPMCache = home.appendingPathComponent("Library/Caches/org.swift.swiftpm", isDirectory: true)
        let cocoapodsCache = home.appendingPathComponent("Library/Caches/CocoaPods", isDirectory: true)
        let pipCache = home.appendingPathComponent("Library/Caches/pip", isDirectory: true)

        for dir in [derivedAlpha, derivedMid, derivedZeta, npmCache, brewCache, swiftPMCache, cocoapodsCache, pipCache] {
            try writeBytes(1024, to: dir.appendingPathComponent("data.bin"))
        }

        _ = try makeFakeAppBundle(named: "Firefox", in: appsDir)
        _ = try makeFakeAppBundle(named: "Slack", in: appsDir)
        try writeBytes(5000, to: downloads.appendingPathComponent("Slack-4.0.dmg"))
        try writeBytes(5000, to: downloads.appendingPathComponent("Firefox-128.0.dmg"))

        let dupPayload = Data(repeating: 0x33, count: 4096)
        try dupPayload.write(to: downloads.appendingPathComponent("notes-1.txt"))
        try dupPayload.write(to: downloads.appendingPathComponent("notes-2.txt"))

        let sizeCache = DirectorySizeCache(maxConcurrentScans: 4) { url, _ in
            let name = url.lastPathComponent
            if name == "AlphaApp" || name == "CocoaPods" {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if name == "MidApp" {
                return (bytes: 4096, itemCount: 2)
            }
            return (bytes: 2048, itemCount: 1)
        }

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: downloads,
            managedApplicationsDirectories: [appsDir],
            volumeTargetURL: root,
            duplicateScanDirectories: [downloads],
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: sizeCache
        )

        let result = await SmartCleanService.scan(environment: env)
        #expect(!result.wasCancelled)

        let expectedKinds: [SmartCleanCategoryKind] = [
            .xcodeDerivedData,
            .npmCache,
            .homebrewCache,
            .developerCaches,
            .redundantInstallers,
            .duplicateFiles,
        ]
        #expect(result.categories.map(\.kind) == expectedKinds)

        let derivedNames = result.categories.first(where: { $0.kind == .xcodeDerivedData })?.items.map(\.displayName)
        #expect(derivedNames == ["MidApp", "AlphaApp", "ZetaApp"])

        let devPaths = result.categories.first(where: { $0.kind == .developerCaches })?.items.map(\.url.path) ?? []
        #expect(devPaths == devPaths.sorted())

        let installerNames = result.categories.first(where: { $0.kind == .redundantInstallers })?.items.map(\.displayName)
        #expect(installerNames == ["Firefox-128.0.dmg", "Slack-4.0.dmg"])
    }

    @Test("Mid-flight cancellation via ToolOperationCancelToken or parent Task aborts DirectorySizeCache work")
    func midFlightCancellationPropagatesToDirectorySizeCache() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)
        let brewCache = home.appendingPathComponent("Library/Caches/Homebrew", isDirectory: true)
        try writeBytes(2048, to: npmCache.appendingPathComponent("pkg.tgz"))
        try writeBytes(2048, to: brewCache.appendingPathComponent("bottle.tar.gz"))

        // Case 1: Cancel via ToolOperationCancelToken mid-flight.
        let tokenStarted = LockedBox<Bool>(false)
        let tokenCalculatorCancelled = LockedBox<Bool>(false)
        let tokenCache = DirectorySizeCache(maxConcurrentScans: 2) { _, isCancelled in
            tokenStarted.set(true)
            for _ in 0..<500 {
                if isCancelled() {
                    tokenCalculatorCancelled.set(true)
                    return (bytes: 0, itemCount: 0)
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
            return (bytes: 2048, itemCount: 1)
        }
        let tokenEnv = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: tokenCache
        )
        let cancelToken = ToolOperationCancelToken()
        let tokenScanTask = Task {
            await SmartCleanService.scan(environment: tokenEnv, cancelToken: cancelToken)
        }
        for _ in 0..<200 {
            if tokenStarted.get() { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(tokenStarted.get())
        cancelToken.cancel()
        let tokenResult = await tokenScanTask.value
        #expect(tokenResult.wasCancelled)
        #expect(tokenResult.categories.isEmpty)
        #expect(tokenCalculatorCancelled.get())

        // Case 2: Cancel via parent Swift Task mid-flight.
        let taskStarted = LockedBox<Bool>(false)
        let taskCalculatorCancelled = LockedBox<Bool>(false)
        let taskCache = DirectorySizeCache(maxConcurrentScans: 2) { _, isCancelled in
            taskStarted.set(true)
            for _ in 0..<500 {
                if isCancelled() {
                    taskCalculatorCancelled.set(true)
                    return (bytes: 0, itemCount: 0)
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
            return (bytes: 2048, itemCount: 1)
        }
        let taskEnv = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: taskCache
        )
        let parentTask = Task {
            await SmartCleanService.scan(environment: taskEnv)
        }
        for _ in 0..<200 {
            if taskStarted.get() { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(taskStarted.get())
        parentTask.cancel()
        let taskResult = await parentTask.value
        #expect(taskResult.wasCancelled)
        #expect(taskResult.categories.isEmpty)
        #expect(taskCalculatorCancelled.get())
    }

    @Test("Multi-folder scan benchmark measures lower wall-clock latency concurrently than sequential baseline")
    func multiFolderScanConcurrentSpeedupOverSequentialBaseline() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let folders = [
            home.appendingPathComponent("Library/Developer/Xcode/DerivedData/ProjectA", isDirectory: true),
            home.appendingPathComponent("Library/Developer/Xcode/DerivedData/ProjectB", isDirectory: true),
            home.appendingPathComponent("Library/Developer/Xcode/DerivedData/ProjectC", isDirectory: true),
            home.appendingPathComponent("Library/Developer/Xcode/DerivedData/ProjectD", isDirectory: true),
            home.appendingPathComponent(".npm", isDirectory: true),
            home.appendingPathComponent("Library/Caches/Homebrew", isDirectory: true),
        ]
        for dir in folders {
            try writeBytes(4096, to: dir.appendingPathComponent("artifact.bin"))
        }

        let makeEnv: (Int) -> SmartCleanEnvironment = { maxConcurrentScans in
            let cache = DirectorySizeCache(maxConcurrentScans: maxConcurrentScans) { _, _ in
                Thread.sleep(forTimeInterval: 0.08)
                return (bytes: 4096, itemCount: 1)
            }
            return SmartCleanEnvironment(
                homeDirectory: home,
                downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
                managedApplicationsDirectories: [],
                volumeTargetURL: root,
                duplicateScanDirectories: [],
                volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
                directorySizeCache: cache
            )
        }

        let clock = ContinuousClock()
        var sequentialResult: SmartCleanScanResult?
        let sequentialDuration = await clock.measure {
            sequentialResult = await SmartCleanService.scan(environment: makeEnv(1))
        }
        var concurrentResult: SmartCleanScanResult?
        let concurrentDuration = await clock.measure {
            concurrentResult = await SmartCleanService.scan(environment: makeEnv(4))
        }

        let seq = try #require(sequentialResult)
        let conc = try #require(concurrentResult)
        #expect(!seq.wasCancelled)
        #expect(!conc.wasCancelled)
        #expect(conc.categories == seq.categories)
        #expect(conc.categories.reduce(0) { $0 + $1.totalBytes } == seq.categories.reduce(0) { $0 + $1.totalBytes })
        #expect(conc.categories.reduce(0) { $0 + $1.selectedBytes } == seq.categories.reduce(0) { $0 + $1.selectedBytes })

        let sequentialSeconds = Double(sequentialDuration.components.seconds) + Double(sequentialDuration.components.attoseconds) / 1e18
        let concurrentSeconds = Double(concurrentDuration.components.seconds) + Double(concurrentDuration.components.attoseconds) / 1e18
        #expect(
            concurrentSeconds < sequentialSeconds * 0.75,
            "Expected concurrent scan (\(concurrentSeconds)s) to be significantly faster than sequential baseline (\(sequentialSeconds)s)"
        )
    }

    @MainActor
    @Test("SmartCleanWindowController wires operationBar to .smartClean, announces cleaning start, and scales at 200% text scale")
    func smartCleanOperationBarAnnouncementsAndScaling() async throws {
        let cleaningAnnounced = DispatchSemaphore(value: 0)
        let expectedCleaningMsg = GotooL10n.text("smartClean.status.cleaning", defaultValue: "Moving selected items to Trash…")

        final class MockPoster: AccessibilityAnnouncementPosting {
            var posted: [(message: String, priority: NSAccessibilityPriorityLevel)] = []
            var onPost: ((String) -> Void)?
            func postAnnouncement(_ message: String, priority: NSAccessibilityPriorityLevel, element: Any?) {
                posted.append((message, priority))
                onPost?(message)
            }
        }
        final class NextTurnScheduler: AccessibilityAnnouncementScheduling {
            @MainActor
            final class Token: AccessibilityScheduledWork {
                var isCancelled = false
                func cancel() { isCancelled = true }
            }
            func schedule(after delay: TimeInterval, action: @escaping @MainActor @Sendable () -> Void) -> AccessibilityScheduledWork {
                let token = Token()
                Task { @MainActor in
                    guard !token.isCancelled else { return }
                    action()
                }
                return token
            }
        }

        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("Home", isDirectory: true)
        let fakeTrash = root.appendingPathComponent("SimulatedTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)

        let cacheFile = home.appendingPathComponent("Library/Caches/TestCache/item.bin")
        try writeBytes(2048, to: cacheFile)

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2),
            trashExecutor: { urls in
                _ = cleaningAnnounced.wait(timeout: .now() + 1.0)
                let fm = FileManager.default
                var pairs: [(original: URL, trashed: URL)] = []
                for url in urls {
                    let dst = fakeTrash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
                    if (try? fm.moveItem(at: url, to: dst)) != nil {
                        pairs.append((original: url, trashed: dst))
                    }
                }
                return FileService.PartialTrashResult(trashed: pairs)
            }
        )

        let poster = MockPoster()
        poster.onPost = { message in
            if message == expectedCleaningMsg {
                cleaningAnnounced.signal()
            }
        }
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: NextTurnScheduler(),
            isLowPriorityEnabled: { true }
        )

        DesignTokens.configureTextScale(1.0)
        let controller = SmartCleanWindowController(undoService: UndoService(), environment: env, autoScan: false)
        controller.announcementService = service
        defer { controller.window?.close() }

        #expect(controller.operationBarForTesting.announcementChannel == .smartClean)
        #expect(controller.operationBarForTesting.announcementService === service)

        let item = SmartCleanItem(
            url: cacheFile,
            displayName: "item.bin",
            detail: "Cache file",
            sizeBytes: 2048,
            isDirectory: false,
            tier: .safeToClear,
            categoryKind: .developerCaches,
            isSelected: true
        )
        let scan = SmartCleanScanResult(
            volume: SmartCleanVolumeBreakdown(
                volumeURL: root,
                totalBytes: 500_000_000,
                availableBytes: 100_000_000,
                safeReclaimableBytes: 2048,
                yourCallReclaimableBytes: 0
            ),
            categories: [SmartCleanCategory(kind: .developerCaches, items: [item], isExpanded: true)]
        )
        controller.loadScanResultForTesting(scan)
        poster.posted.removeAll()

        let cleanup = await controller.performCleanForTesting()
        #expect(cleanup.didSucceed)
        await Task.yield()
        let cleaningStartCount = poster.posted.filter { $0.message == expectedCleaningMsg }.count
        #expect(cleaningStartCount == 1)
        #expect(poster.posted.count >= 2)

        // Verify 150% and 200% text scaling without clipping and preserving 0.5pt hairline borders
        DesignTokens.configureTextScale(1.5)
        controller.applyTextScale()
        controller.window?.layoutIfNeeded()
        #expect(controller.operationBarForTesting.preferredHeight() == 42)
        #expect(controller.operationBarForTesting.frame.height >= 42)

        DesignTokens.configureTextScale(2.0)
        controller.applyTextScale()
        controller.window?.layoutIfNeeded()
        #expect(controller.operationBarForTesting.preferredHeight() == 56)
        #expect(controller.operationBarForTesting.frame.height >= 56)

        if !AppState.shared.resolvedTheme.isIncreasedContrast {
            #expect(controller.storageCardBorderWidthForTesting == DesignTokens.strokeHairline)
            #expect(controller.listCardBorderWidthForTesting == DesignTokens.strokeHairline)
        }
    }

    private func setModificationDate(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    @Test("Mail attachments flag edited files as held apart and category select-all skips held-apart items")
    @MainActor
    func mailAttachmentsHeldApartAndCategorySelectAll() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let home = root.appendingPathComponent("Home", isDirectory: true)
        let mailDir = home.appendingPathComponent("Library/Containers/com.apple.mail/Data/Library/Mail Downloads/msg-1", isDirectory: true)
        let untouchedFile = mailDir.appendingPathComponent("invoice.pdf")
        let editedFile = mailDir.appendingPathComponent("contract-edited.docx")
        try writeBytes(4096, to: untouchedFile)
        try writeBytes(8192, to: editedFile)

        let untouchedPath = untouchedFile.standardizedFileURL.path
        let editedPath = editedFile.standardizedFileURL.path
        let openedDate = now.addingTimeInterval(-10 * 24 * 60 * 60)

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            mailDownloadsDirectories: [home.appendingPathComponent("Library/Containers/com.apple.mail/Data/Library/Mail Downloads", isDirectory: true)],
            screenRecordingsDirectories: [],
            projectSearchDirectories: [],
            nowProvider: { now },
            fileDatesProvider: { url in
                let path = url.standardizedFileURL.path
                if path == editedPath {
                    return SmartCleanFileDates(
                        creationDate: openedDate.addingTimeInterval(-3600),
                        modificationDate: openedDate.addingTimeInterval(3600),
                        firstOpenDate: openedDate,
                        lastUsedDate: openedDate.addingTimeInterval(3600)
                    )
                }
                if path == untouchedPath {
                    return SmartCleanFileDates(
                        creationDate: openedDate.addingTimeInterval(-3600),
                        modificationDate: openedDate.addingTimeInterval(-3600),
                        firstOpenDate: openedDate,
                        lastUsedDate: openedDate
                    )
                }
                return SmartCleanFileDates()
            },
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2)
        )

        let result = await SmartCleanService.scan(environment: env)
        let mailCat = try #require(result.categories.first(where: { $0.kind == .mailAttachments }))
        #expect(mailCat.tier == .yourCall)
        #expect(mailCat.items.count == 2)
        #expect(mailCat.items.allSatisfy { $0.isSelected == false })

        let editedItem = try #require(mailCat.items.first(where: { $0.url == editedFile.standardizedFileURL }))
        let untouchedItem = try #require(mailCat.items.first(where: { $0.url == untouchedFile.standardizedFileURL }))
        #expect(editedItem.isHeldApart == true)
        #expect(editedItem.heldApartReason != nil)
        #expect(untouchedItem.isHeldApart == false)

        // Category select-all checks only non-held-apart items; held-apart edited attachment remains unchecked.
        let controller = SmartCleanWindowController(undoService: UndoService(), environment: env, autoScan: false)
        controller.loadScanResultForTesting(result)
        let catIndex = try #require(controller.categoriesForTesting.firstIndex(where: { $0.kind == .mailAttachments }))
        controller.toggleCategorySelectionForTesting(at: catIndex, selected: true)

        let afterSelectAll = controller.categoriesForTesting[catIndex].items
        let editedAfter = try #require(afterSelectAll.first(where: { $0.url == editedFile.standardizedFileURL }))
        let untouchedAfter = try #require(afterSelectAll.first(where: { $0.url == untouchedFile.standardizedFileURL }))
        #expect(untouchedAfter.isSelected == true)
        #expect(editedAfter.isSelected == false)

        // Explicit per-item click still allows checking the held-apart attachment.
        let editedIndex = try #require(afterSelectAll.firstIndex(where: { $0.url == editedFile.standardizedFileURL }))
        controller.setItemSelectedForTesting(true, categoryIndex: catIndex, itemIndex: editedIndex)
        #expect(controller.categoriesForTesting[catIndex].items[editedIndex].isSelected == true)
    }

    @Test("Orphaned App leftovers exclude installed apps, Apple folders, and recently touched folders")
    func orphanedAppLeftoversFiltering() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let oldDate = now.addingTimeInterval(-120 * 24 * 60 * 60)
        let recentDate = now.addingTimeInterval(-20 * 24 * 60 * 60)

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let appSupport = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)

        // Installed app: ActiveTool.app (com.example.activetool)
        _ = try makeFakeAppBundle(named: "ActiveTool", in: appsDir)

        let orphanOld = appSupport.appendingPathComponent("com.example.removedapp", isDirectory: true)
        let orphanRecent = appSupport.appendingPathComponent("com.example.recentremoved", isDirectory: true)
        let installedMatch = appSupport.appendingPathComponent("com.example.activetool", isDirectory: true)
        let appleSystem = appSupport.appendingPathComponent("com.apple.systemdata", isDirectory: true)

        try writeBytes(4096, to: orphanOld.appendingPathComponent("state.db"))
        try writeBytes(4096, to: orphanRecent.appendingPathComponent("state.db"))
        try writeBytes(4096, to: installedMatch.appendingPathComponent("state.db"))
        try writeBytes(4096, to: appleSystem.appendingPathComponent("state.db"))

        try setModificationDate(oldDate, for: orphanOld)
        try setModificationDate(recentDate, for: orphanRecent)
        try setModificationDate(oldDate, for: installedMatch)
        try setModificationDate(oldDate, for: appleSystem)

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [appsDir],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            mailDownloadsDirectories: [],
            screenRecordingsDirectories: [],
            projectSearchDirectories: [],
            nowProvider: { now },
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2)
        )

        let result = await SmartCleanService.scan(environment: env)
        let leftoverCat = try #require(result.categories.first(where: { $0.kind == .appLeftovers }))
        #expect(leftoverCat.tier == .yourCall)
        #expect(leftoverCat.items.count == 1)
        #expect(leftoverCat.items[0].url == orphanOld.standardizedFileURL)
        #expect(leftoverCat.items[0].isSelected == false)
    }

    @Test("Spotlight providers detect Big stale files, Unused apps, and Screen recordings with safety exclusions")
    func spotlightProvidersDetectBigStaleUnusedAppsAndScreenRecordings() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let sevenMonthsAgo = now.addingTimeInterval(-210 * 24 * 60 * 60)
        let twoMonthsAgo = now.addingTimeInterval(-60 * 24 * 60 * 60)
        let tenDaysAgo = now.addingTimeInterval(-10 * 24 * 60 * 60)

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)

        // Big stale file fixture (>500 MB via Spotlight sizeBytes) + too-small file
        let bigFile = home.appendingPathComponent("Documents/archive-2024.iso")
        let smallFile = home.appendingPathComponent("Documents/notes.txt")
        try writeBytes(1024, to: bigFile)
        try writeBytes(1024, to: smallFile)

        // Unused app, recently used app, and running self bundle
        let unusedApp = try makeFakeAppBundle(named: "LegacyStudio", in: appsDir)
        let recentApp = try makeFakeAppBundle(named: "DailyEditor", in: appsDir)
        let selfApp = try makeFakeAppBundle(named: "Gotoo", in: appsDir)

        // Old screen recording (>30 days) and recent screen recording (<30 days)
        let oldRecording = home.appendingPathComponent("Desktop/Screen Recording 2025-01-01.mov")
        let recentRecording = home.appendingPathComponent("Desktop/Screen Recording 2026-12-20.mov")
        try writeBytes(4096, to: oldRecording)
        try writeBytes(4096, to: recentRecording)

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [appsDir],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            mailDownloadsDirectories: [],
            screenRecordingsDirectories: [],
            projectSearchDirectories: [],
            selfBundleURL: selfApp,
            selfBundleIdentifier: "com.example.gotoo",
            nowProvider: { now },
            spotlightQueryProvider: { kind, _ in
                switch kind {
                case .bigStaleFiles:
                    return [
                        SmartCleanSpotlightRecord(
                            url: bigFile,
                            sizeBytes: 650_000_000,
                            lastUsedDate: sevenMonthsAgo,
                            contentModificationDate: sevenMonthsAgo
                        ),
                        SmartCleanSpotlightRecord(
                            url: smallFile,
                            sizeBytes: 100_000,
                            lastUsedDate: sevenMonthsAgo,
                            contentModificationDate: sevenMonthsAgo
                        ),
                    ]
                case .unusedApps:
                    return [
                        SmartCleanSpotlightRecord(
                            url: unusedApp,
                            sizeBytes: 120_000_000,
                            lastUsedDate: sevenMonthsAgo,
                            contentModificationDate: sevenMonthsAgo
                        ),
                        SmartCleanSpotlightRecord(
                            url: recentApp,
                            sizeBytes: 80_000_000,
                            lastUsedDate: tenDaysAgo,
                            contentModificationDate: tenDaysAgo
                        ),
                        SmartCleanSpotlightRecord(
                            url: selfApp,
                            sizeBytes: 50_000_000,
                            lastUsedDate: sevenMonthsAgo,
                            contentModificationDate: sevenMonthsAgo
                        ),
                    ]
                case .screenRecordings:
                    return [
                        SmartCleanSpotlightRecord(
                            url: oldRecording,
                            sizeBytes: 25_000_000,
                            contentModificationDate: twoMonthsAgo,
                            isScreenCapture: true
                        ),
                        SmartCleanSpotlightRecord(
                            url: recentRecording,
                            sizeBytes: 12_000_000,
                            contentModificationDate: tenDaysAgo,
                            isScreenCapture: true
                        ),
                    ]
                }
            },
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2)
        )

        let result = await SmartCleanService.scan(environment: env)
        let bigCat = try #require(result.categories.first(where: { $0.kind == .bigStaleFiles }))
        #expect(bigCat.items.count == 1)
        #expect(bigCat.items[0].url == bigFile.standardizedFileURL)
        #expect(bigCat.items[0].isSelected == false)

        let unusedCat = try #require(result.categories.first(where: { $0.kind == .unusedApps }))
        #expect(unusedCat.items.count == 1)
        #expect(unusedCat.items[0].url == unusedApp.standardizedFileURL)
        #expect(unusedCat.items[0].allowPackageRoot == true)
        #expect(unusedCat.items[0].isSelected == false)

        let recCat = try #require(result.categories.first(where: { $0.kind == .screenRecordings }))
        #expect(recCat.items.count == 1)
        #expect(recCat.items[0].url == oldRecording.standardizedFileURL)
        #expect(recCat.items[0].isSelected == false)
    }

    @Test("Unified scan detects all 7 new Your call categories via filesystem fallback with all items unchecked and Trash/Undo support")
    func unifiedScanAllSevenYourCallCategoriesAndUndo() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let sevenMonthsAgo = now.addingTimeInterval(-210 * 24 * 60 * 60)
        let fourMonthsAgo = now.addingTimeInterval(-120 * 24 * 60 * 60)
        let twoMonthsAgo = now.addingTimeInterval(-60 * 24 * 60 * 60)
        let fiveDaysAgo = now.addingTimeInterval(-5 * 24 * 60 * 60)

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let fakeTrash = root.appendingPathComponent("SimulatedTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)

        // 1. Mail attachment
        let mailFile = home.appendingPathComponent("Library/Mail Downloads/brochure.pdf")
        try writeBytes(2048, to: mailFile)

        // 2. Orphaned App leftover (>3 months)
        let orphanDir = home.appendingPathComponent("Library/Application Support/com.example.oldapp", isDirectory: true)
        try writeBytes(3072, to: orphanDir.appendingPathComponent("cache.dat"))
        try setModificationDate(fourMonthsAgo, for: orphanDir)

        // 3. Big stale file (>bigStaleFileMinBytes and >6 months) via filesystem fallback
        let bigStale = home.appendingPathComponent("Documents/video-export.bin")
        try writeBytes(16_384, to: bigStale)
        try setModificationDate(sevenMonthsAgo, for: bigStale)

        // 4. Unused app (>6 months) via filesystem fallback
        let unusedApp = try makeFakeAppBundle(named: "OldUtility", in: appsDir)
        try setModificationDate(sevenMonthsAgo, for: unusedApp)

        // 5. Screen recording (>30 days) via filesystem fallback
        let oldRecording = home.appendingPathComponent("Desktop/Screen Recording 2025-10-01.mov")
        try writeBytes(4096, to: oldRecording)
        try setModificationDate(twoMonthsAgo, for: oldRecording)

        // 6. Old download (>90 days) + recent download (excluded)
        let oldDownload = downloads.appendingPathComponent("old-report.zip")
        let recentDownload = downloads.appendingPathComponent("fresh-notes.pdf")
        try writeBytes(5120, to: oldDownload)
        try writeBytes(5120, to: recentDownload)
        try setModificationDate(fourMonthsAgo, for: oldDownload)
        try setModificationDate(fiveDaysAgo, for: recentDownload)

        // 7. Stale project node_modules (>6 months) + recent node_modules (excluded)
        let staleNM = home.appendingPathComponent("Projects/LegacyWeb/node_modules", isDirectory: true)
        let recentNM = home.appendingPathComponent("Projects/ActiveWeb/node_modules", isDirectory: true)
        try writeBytes(6144, to: staleNM.appendingPathComponent("pkg/index.js"))
        try writeBytes(6144, to: recentNM.appendingPathComponent("pkg/index.js"))
        try setModificationDate(sevenMonthsAgo, for: staleNM)
        try setModificationDate(fiveDaysAgo, for: recentNM)

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: downloads,
            managedApplicationsDirectories: [appsDir],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            bigStaleFileMinBytes: 10_000,
            nowProvider: { now },
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2),
            trashExecutor: { urls in
                let fm = FileManager.default
                var pairs: [(original: URL, trashed: URL)] = []
                for url in urls {
                    let dst = fakeTrash.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
                    if (try? fm.moveItem(at: url, to: dst)) != nil {
                        pairs.append((original: url, trashed: dst))
                    }
                }
                return FileService.PartialTrashResult(trashed: pairs)
            }
        )

        let result = await SmartCleanService.scan(environment: env)
        #expect(!result.wasCancelled)

        let expectedKinds: Set<SmartCleanCategoryKind> = [
            .mailAttachments,
            .appLeftovers,
            .bigStaleFiles,
            .unusedApps,
            .screenRecordings,
            .oldDownloads,
            .staleNodeModules,
        ]
        let foundKinds = Set(result.categories.map(\.kind))
        for kind in expectedKinds {
            #expect(foundKinds.contains(kind), "Expected category \(kind.rawValue) to be discovered")
            let cat = try #require(result.categories.first(where: { $0.kind == kind }))
            #expect(cat.tier == .yourCall)
            #expect(cat.items.allSatisfy { $0.isSelected == false })
        }

        // Verify recent download and recent node_modules were excluded.
        let oldDownloadItems = result.categories.first(where: { $0.kind == .oldDownloads })?.items ?? []
        #expect(oldDownloadItems.map(\.url) == [oldDownload.standardizedFileURL])

        let nodeModulesItems = result.categories.first(where: { $0.kind == .staleNodeModules })?.items ?? []
        #expect(nodeModulesItems.map(\.url) == [staleNM.standardizedFileURL])

        // Select one item from Old Downloads and one Unused App, clean them in a single UndoService batch, and Undo.
        var toClean: [SmartCleanItem] = []
        if var dlItem = oldDownloadItems.first {
            dlItem.isSelected = true
            toClean.append(dlItem)
        }
        if var appItem = result.categories.first(where: { $0.kind == .unusedApps })?.items.first {
            appItem.isSelected = true
            toClean.append(appItem)
        }
        let undoService = UndoService()
        let cleanup = await SmartCleanService.clean(items: toClean, undoService: undoService, environment: env)
        #expect(cleanup.didSucceed)
        #expect(cleanup.trashedPairs.count == 2)
        #expect(undoService.canUndo)
        #expect(!FileManager.default.fileExists(atPath: oldDownload.path))
        #expect(!FileManager.default.fileExists(atPath: unusedApp.path))

        let undoResult = undoService.undo()
        if case .failure(let err) = undoResult {
            Issue.record("Expected Undo to restore both items, got error: \(err.message)")
        }
        #expect(FileManager.default.fileExists(atPath: oldDownload.path))
        #expect(FileManager.default.fileExists(atPath: unusedApp.path))
    }

    @MainActor
    @Test("SmartCleanWindowController displays warning triangle for Your call tier and wires Quick Look, Reveal, and Uninstall buttons")
    func windowControllerWarningTriangleQuickLookAndReveal() throws {
        let root = try makeTempDir()
        defer {
            if QLPreviewPanel.sharedPreviewPanelExists() {
                QLPreviewPanel.shared()?.orderOut(nil)
            }
            try? FileManager.default.removeItem(at: root)
        }

        let oldDownload = root.appendingPathComponent("old-archive.zip")
        try writeBytes(2048, to: oldDownload)

        let item = SmartCleanItem(
            url: oldDownload,
            displayName: "old-archive.zip",
            detail: "~/Downloads/old-archive.zip · 4 mo ago",
            sizeBytes: 2048,
            isDirectory: false,
            tier: .yourCall,
            categoryKind: .oldDownloads,
            isSelected: false
        )
        let scan = SmartCleanScanResult(
            volume: SmartCleanVolumeBreakdown(
                volumeURL: root,
                totalBytes: 500_000_000,
                availableBytes: 100_000_000,
                safeReclaimableBytes: 0,
                yourCallReclaimableBytes: 2048
            ),
            categories: [SmartCleanCategory(kind: .oldDownloads, items: [item], isExpanded: true)]
        )

        let controller = SmartCleanWindowController(undoService: UndoService(), autoScan: false)
        var revealedURL: URL?
        var quickLookedURL: URL?
        controller.onRevealURL = { revealedURL = $0 }
        controller.onQuickLookURL = { quickLookedURL = $0 }
        controller.loadScanResultForTesting(scan)

        let table = controller.tableForTesting
        let col = table.tableColumns.first

        // Row 0: Your call tier header -> shows warning triangle.
        let tierCell = try #require(controller.tableView(table, viewFor: col, row: 0) as? SmartCleanTierHeaderCell)
        #expect(tierCell.isShowingWarningTriangleForTesting == true)

        // Row 2: Item row -> Quick Look button populates QLPreviewPanel data source, Reveal still triggers onRevealURL.
        let itemCell = try #require(controller.tableView(table, viewFor: col, row: 2) as? SmartCleanItemCell)
        itemCell.quickLookButtonForTesting.performClick(nil)
        #expect(quickLookedURL == oldDownload.standardizedFileURL)
        #expect(controller.quickLookPreviewURLForTesting == oldDownload.standardizedFileURL)
        #expect(controller.numberOfPreviewItems(in: nil) == 1)
        let previewItem = controller.previewPanel(nil, previewItemAt: 0)
        #expect(previewItem?.previewItemURL == oldDownload.standardizedFileURL)

        itemCell.revealButtonForTesting.performClick(nil)
        #expect(revealedURL == oldDownload.standardizedFileURL)
    }

    @MainActor
    private func makeKeyEvent(
        keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = []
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

    @MainActor
    private func walkKeyViewLoop(in window: NSWindow, limit: Int = 128) -> (visited: [NSView], closed: Bool) {
        guard let start = window.initialFirstResponder else {
            return ([], false)
        }
        var visited: [NSView] = [start]
        var current = start.nextKeyView
        var steps = 0
        while let next = current, steps < limit {
            if next === start {
                return (visited, true)
            }
            if visited.contains(where: { $0 === next }) {
                return (visited, false)
            }
            visited.append(next)
            current = next.nextKeyView
            steps += 1
        }
        return (visited, false)
    }

    @MainActor
    @Test("SmartClean exposes accessible labels for table, checkboxes, expand disclosure state, and reveal buttons")
    func smartCleanAccessibleLabelsAndDisclosureState() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheFile = root.appendingPathComponent("pkg.tgz")
        try writeBytes(4096, to: cacheFile)

        let item = SmartCleanItem(
            url: cacheFile,
            displayName: "pkg.tgz",
            detail: "~/.npm/pkg.tgz",
            sizeBytes: 4096,
            isDirectory: false,
            tier: .safeToClear,
            categoryKind: .npmCache,
            isSelected: true
        )
        let scan = SmartCleanScanResult(
            volume: SmartCleanVolumeBreakdown(
                volumeURL: root,
                totalBytes: 500_000_000,
                availableBytes: 100_000_000,
                safeReclaimableBytes: 4096,
                yourCallReclaimableBytes: 0
            ),
            categories: [SmartCleanCategory(kind: .npmCache, items: [item], isExpanded: false)]
        )

        let controller = SmartCleanWindowController(undoService: UndoService(), autoScan: false)
        defer { controller.window?.close() }
        controller.loadScanResultForTesting(scan)

        let table = controller.tableForTesting
        let col = table.tableColumns.first
        let expectedTableLabel = GotooL10n.text("smartClean.window.title", defaultValue: "Smart Clean")
        #expect(table.accessibilityLabel() == expectedTableLabel)

        // Row 1: collapsed category row
        let collapsedCategoryCell = try #require(controller.tableView(table, viewFor: col, row: 1) as? SmartCleanCategoryCell)
        let categoryTitle = SmartCleanCategoryKind.npmCache.localizedTitle
        let categoryCheckLabel = try #require(collapsedCategoryCell.checkBoxForTesting.accessibilityLabel())
        #expect(categoryCheckLabel.contains(categoryTitle))
        #expect((collapsedCategoryCell.checkBoxForTesting.accessibilityTitleUIElement() as AnyObject?) === collapsedCategoryCell.titleLabelForTesting)

        let collapsedExpandLabel = try #require(collapsedCategoryCell.expandButtonForTesting.accessibilityLabel())
        #expect(collapsedExpandLabel.contains(categoryTitle))
        #expect(collapsedCategoryCell.expandButtonForTesting.isAccessibilityExpanded() == false)

        // Expand category via expand button
        collapsedCategoryCell.expandButtonForTesting.performClick(nil)

        let expandedCategoryCell = try #require(controller.tableView(table, viewFor: col, row: 1) as? SmartCleanCategoryCell)
        let expandedExpandLabel = try #require(expandedCategoryCell.expandButtonForTesting.accessibilityLabel())
        #expect(expandedExpandLabel.contains(categoryTitle))
        #expect(expandedCategoryCell.expandButtonForTesting.isAccessibilityExpanded() == true)

        // Row 2: expanded item row
        let itemCell = try #require(controller.tableView(table, viewFor: col, row: 2) as? SmartCleanItemCell)
        let itemCheckLabel = try #require(itemCell.checkBoxForTesting.accessibilityLabel())
        #expect(itemCheckLabel.contains("pkg.tgz"))
        #expect(itemCheckLabel.contains("~/.npm/pkg.tgz"))
        #expect((itemCell.checkBoxForTesting.accessibilityTitleUIElement() as AnyObject?) === itemCell.nameLabelForTesting)

        let revealLabel = try #require(itemCell.revealButtonForTesting.accessibilityLabel())
        #expect(revealLabel.contains("pkg.tgz"))
        let quickLookLabel = try #require(itemCell.quickLookButtonForTesting.accessibilityLabel())
        #expect(quickLookLabel.contains("pkg.tgz"))
    }

    @MainActor
    @Test("SmartCleanTableView handles Space, Return, Left/Right arrows, skips tier headers, and shows keyboard-only focus ring")
    func smartCleanKeyboardRowControlsAndFocusRing() throws {
        @MainActor
        final class SmartCleanKeyableWindow: NSWindow {
            override var canBecomeKey: Bool { true }
            override var isKeyWindow: Bool { true }
        }

        _ = NSApplication.shared
        defer { GotooKeyboardNavigation.currentEventOverrideForTesting = nil }

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let itemURL = root.appendingPathComponent("cache.bin")
        try writeBytes(2048, to: itemURL)

        let item = SmartCleanItem(
            url: itemURL,
            displayName: "cache.bin",
            detail: "~/Library/Caches/cache.bin",
            sizeBytes: 2048,
            isDirectory: false,
            tier: .safeToClear,
            categoryKind: .developerCaches,
            isSelected: true
        )
        let scan = SmartCleanScanResult(
            volume: SmartCleanVolumeBreakdown(
                volumeURL: root,
                totalBytes: 500_000_000,
                availableBytes: 100_000_000,
                safeReclaimableBytes: 2048,
                yourCallReclaimableBytes: 0
            ),
            categories: [SmartCleanCategory(kind: .developerCaches, items: [item], isExpanded: false)]
        )

        let controller = SmartCleanWindowController(undoService: UndoService(), autoScan: false)
        defer { controller.window?.close() }
        var revealedURL: URL?
        controller.onRevealURL = { revealedURL = $0 }
        controller.loadScanResultForTesting(scan)

        let keyWin = SmartCleanKeyableWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        keyWin.isReleasedWhenClosed = false
        keyWin.contentView = controller.rootView
        defer { keyWin.orderOut(nil) }
        controller.rootView.layoutSubtreeIfNeeded()

        let table = controller.smartCleanTableForTesting

        // Tier header row 0 is non-selectable; category row 1 is selectable.
        #expect(controller.tableView(table, shouldSelectRow: 0) == false)
        #expect(controller.tableView(table, shouldSelectRow: 1) == true)

        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let rowView = try #require(table.rowView(atRow: 1, makeIfNecessary: true) as? SmartCleanRowView)

        // Focus ring is off before focus, on for keyboard focus, and off for mouse clicks.
        #expect(!table.showsKeyboardFocusRing)
        #expect(!rowView.shouldDrawKeyboardFocusRing)

        GotooKeyboardNavigation.currentEventOverrideForTesting = try makeKeyEvent(keyCode: 48, characters: "\t")
        #expect(keyWin.makeFirstResponder(table))
        #expect(table.showsKeyboardFocusRing)
        #expect(table.isKeyboardFocused)
        #expect(rowView.shouldDrawKeyboardFocusRing)

        let mouseEvent = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 10, y: 10),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: keyWin.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1.0
            )
        )
        GotooKeyboardNavigation.currentEventOverrideForTesting = mouseEvent
        #expect(keyWin.makeFirstResponder(nil))
        #expect(keyWin.makeFirstResponder(table))
        #expect(!table.showsKeyboardFocusRing)
        #expect(!rowView.shouldDrawKeyboardFocusRing)

        // Keyboard interaction restores keyboard focus ring and operates row actions.
        GotooKeyboardNavigation.currentEventOverrideForTesting = nil
        table.keyDown(with: try makeKeyEvent(keyCode: 124))  // Right arrow expands category
        #expect(table.showsKeyboardFocusRing)
        #expect(controller.categoriesForTesting[0].isExpanded == true)
        #expect(controller.tableView(table, shouldSelectRow: 2) == true)
        #expect(table.selectedRow == 1)
        #expect(keyWin.firstResponder === table)

        table.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))  // Space toggles category checkbox off
        #expect(controller.categoriesForTesting[0].someSelected == false)

        table.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))  // Space toggles category checkbox back on
        #expect(controller.categoriesForTesting[0].someSelected == true)

        // Select item row 2: Space toggles item checkbox, Return triggers Reveal.
        table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        table.keyDown(with: try makeKeyEvent(keyCode: 49, characters: " "))
        #expect(controller.categoriesForTesting[0].items[0].isSelected == false)

        table.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(revealedURL == itemURL.standardizedFileURL)

        // Left arrow on item jumps to parent category; Left arrow on expanded category collapses it.
        table.keyDown(with: try makeKeyEvent(keyCode: 123))
        #expect(table.selectedRow == 1)
        table.keyDown(with: try makeKeyEvent(keyCode: 123))
        #expect(controller.categoriesForTesting[0].isExpanded == false)

        // Return on category toggles expansion back on.
        table.keyDown(with: try makeKeyEvent(keyCode: 36, characters: "\r"))
        #expect(controller.categoriesForTesting[0].isExpanded == true)
    }

    @MainActor
    @Test("SmartClean rebuilds key-view loop after scan load and keeps cleanButton disabled on empty results")
    func smartCleanKeyViewLoopRebuildAfterScanLoad() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheFile = root.appendingPathComponent("build.o")
        try writeBytes(1024, to: cacheFile)

        let controller = SmartCleanWindowController(undoService: UndoService(), autoScan: false)
        defer { controller.window?.close() }
        let window = try #require(controller.window)

        // Before scan load: cleanButton is disabled and excluded from key-view loop.
        let initialLoop = walkKeyViewLoop(in: window)
        #expect(initialLoop.closed)
        let initialHasTable = initialLoop.visited.contains { $0 === controller.tableForTesting }
        let initialHasClean = initialLoop.visited.contains { $0 === controller.cleanButtonForTesting }
        #expect(initialHasTable)
        #expect(!initialHasClean)

        // After loading scan with selected item: cleanButton becomes enabled and enters the rebuilt loop.
        let item = SmartCleanItem(
            url: cacheFile,
            displayName: "build.o",
            detail: "~/Library/Developer/Xcode/DerivedData/build.o",
            sizeBytes: 1024,
            isDirectory: false,
            tier: .safeToClear,
            categoryKind: .xcodeDerivedData,
            isSelected: true
        )
        let populatedScan = SmartCleanScanResult(
            volume: SmartCleanVolumeBreakdown(
                volumeURL: root,
                totalBytes: 500_000_000,
                availableBytes: 100_000_000,
                safeReclaimableBytes: 1024,
                yourCallReclaimableBytes: 0
            ),
            categories: [SmartCleanCategory(kind: .xcodeDerivedData, items: [item], isExpanded: false)]
        )
        controller.loadScanResultForTesting(populatedScan)

        let loadedLoop = walkKeyViewLoop(in: window)
        #expect(loadedLoop.closed)
        let loadedHasRescan = loadedLoop.visited.contains { $0 === controller.rescanButtonForTesting }
        let loadedHasTable = loadedLoop.visited.contains { $0 === controller.tableForTesting }
        let loadedHasEmptyTrash = loadedLoop.visited.contains { $0 === controller.emptyTrashButtonForTesting }
        let loadedHasClean = loadedLoop.visited.contains { $0 === controller.cleanButtonForTesting }
        #expect(loadedHasRescan)
        #expect(loadedHasTable)
        #expect(loadedHasEmptyTrash)
        #expect(loadedHasClean)

        // After loading empty scan: emptyStateBox is visible, cleanButton disabled and removed from loop.
        let emptyScan = SmartCleanScanResult(
            volume: SmartCleanVolumeBreakdown(
                volumeURL: root,
                totalBytes: 500_000_000,
                availableBytes: 100_000_000,
                safeReclaimableBytes: 0,
                yourCallReclaimableBytes: 0
            ),
            categories: []
        )
        controller.loadScanResultForTesting(emptyScan)
        #expect(controller.emptyStateBoxForTesting.isHidden == false)
        #expect(controller.cleanButtonForTesting.isEnabled == false)
        let emptyLoop = walkKeyViewLoop(in: window)
        #expect(emptyLoop.closed)
        let emptyHasClean = emptyLoop.visited.contains { $0 === controller.cleanButtonForTesting }
        #expect(!emptyHasClean)
    }

    @MainActor
    @Test("SmartClean scales storage bar, chrome, cells, and row heights at 200% text scale while keeping >= 24pt targets")
    func smartClean200PercentTextScaleUpdatesLayoutAndFonts() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheFile = root.appendingPathComponent("artifact.bin")
        try writeBytes(8192, to: cacheFile)

        let item = SmartCleanItem(
            url: cacheFile,
            displayName: "artifact.bin",
            detail: "~/Library/Caches/artifact.bin",
            sizeBytes: 8192,
            isDirectory: false,
            tier: .safeToClear,
            categoryKind: .developerCaches,
            isSelected: true
        )
        let scan = SmartCleanScanResult(
            volume: SmartCleanVolumeBreakdown(
                volumeURL: root,
                totalBytes: 500_000_000,
                availableBytes: 100_000_000,
                safeReclaimableBytes: 8192,
                yourCallReclaimableBytes: 0
            ),
            categories: [SmartCleanCategory(kind: .developerCaches, items: [item], isExpanded: true)]
        )

        DesignTokens.configureTextScale(1.0)
        let controller = SmartCleanWindowController(undoService: UndoService(), autoScan: false)
        defer { controller.window?.close() }
        controller.loadScanResultForTesting(scan)
        controller.window?.layoutIfNeeded()

        // Confirm SmartCleanStorageBarView conforms to TextScaleResponsive.
        let responsiveBar: any TextScaleResponsive = controller.storageBarForTesting
        _ = responsiveBar

        let table = controller.tableForTesting
        let col = table.tableColumns.first
        let baseLegendPointSize = controller.storageBarForTesting.legendLabelsForTesting.first?.font?.pointSize ?? 0
        let baseTitlePointSize = controller.titleLabelForTesting.font?.pointSize ?? 0
        let baseItemRowHeight = controller.tableView(table, heightOfRow: 2)

        DesignTokens.configureTextScale(2.0)
        controller.applyTextScale()
        controller.window?.layoutIfNeeded()

        let scaledLegendPointSize = controller.storageBarForTesting.legendLabelsForTesting.first?.font?.pointSize ?? 0
        let scaledTitlePointSize = controller.titleLabelForTesting.font?.pointSize ?? 0
        let scaledStatusPointSize = controller.statusLabelForTesting.font?.pointSize ?? 0
        #expect(scaledLegendPointSize > baseLegendPointSize * 1.5)
        #expect(scaledTitlePointSize > baseTitlePointSize * 1.5)
        #expect(scaledStatusPointSize >= 20)

        let scaledTierHeight = controller.tableView(table, heightOfRow: 0)
        let scaledCategoryHeight = controller.tableView(table, heightOfRow: 1)
        let scaledItemHeight = controller.tableView(table, heightOfRow: 2)
        #expect(scaledTierHeight >= 64)
        #expect(scaledCategoryHeight >= 80)
        #expect(scaledItemHeight >= 76)
        #expect(scaledItemHeight > baseItemRowHeight * 1.5)

        let tierCell = try #require(controller.tableView(table, viewFor: col, row: 0) as? SmartCleanTierHeaderCell)
        let catCell = try #require(controller.tableView(table, viewFor: col, row: 1) as? SmartCleanCategoryCell)
        let itemCell = try #require(controller.tableView(table, viewFor: col, row: 2) as? SmartCleanItemCell)

        #expect((tierCell.titleLabelForTesting.font?.pointSize ?? 0) >= 22)
        #expect((catCell.titleLabelForTesting.font?.pointSize ?? 0) >= 23)
        #expect((itemCell.nameLabelForTesting.font?.pointSize ?? 0) >= 22)
        #expect((itemCell.detailLabelForTesting.font?.pointSize ?? 0) >= 19)

        // Interactive targets stay >= DesignTokens.minPointerTarget (24pt).
        #expect(catCell.expandButtonForTesting.fittingSize.height >= DesignTokens.minPointerTarget)
        #expect(catCell.checkBoxForTesting.fittingSize.height >= DesignTokens.minPointerTarget)
        #expect(itemCell.checkBoxForTesting.fittingSize.height >= DesignTokens.minPointerTarget)
        #expect(itemCell.revealButtonForTesting.fittingSize.height >= DesignTokens.minPointerTarget)
        #expect(itemCell.quickLookButtonForTesting.fittingSize.height >= DesignTokens.minPointerTarget)
        #expect(controller.cleanButtonForTesting.frame.height >= DesignTokens.minPointerTarget)
        #expect(controller.rescanButtonForTesting.frame.height >= DesignTokens.minPointerTarget)
    }

    @MainActor
    @Test("SmartClean performClean announces cleanup start at medium priority even when low-priority announcements are disabled")
    func smartCleanCleanupStartAnnouncementMediumPriority() async throws {
        let cleaningAnnounced = DispatchSemaphore(value: 0)
        let expectedCleaningMsg = GotooL10n.text("smartClean.status.cleaning", defaultValue: "Moving selected items to Trash…")

        final class MockPoster: AccessibilityAnnouncementPosting {
            var posted: [(message: String, priority: NSAccessibilityPriorityLevel)] = []
            var onPost: ((String) -> Void)?
            func postAnnouncement(_ message: String, priority: NSAccessibilityPriorityLevel, element: Any?) {
                posted.append((message, priority))
                onPost?(message)
            }
        }
        final class NextTurnScheduler: AccessibilityAnnouncementScheduling {
            @MainActor
            final class Token: AccessibilityScheduledWork {
                var isCancelled = false
                func cancel() { isCancelled = true }
            }
            func schedule(after delay: TimeInterval, action: @escaping @MainActor @Sendable () -> Void) -> AccessibilityScheduledWork {
                let token = Token()
                Task { @MainActor in
                    guard !token.isCancelled else { return }
                    action()
                }
                return token
            }
        }

        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("Home", isDirectory: true)
        let fakeTrash = root.appendingPathComponent("SimulatedTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)

        let cacheFile = home.appendingPathComponent("Library/Caches/TestCache/cleanup.bin")
        try writeBytes(1024, to: cacheFile)

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2),
            trashExecutor: { urls in
                _ = cleaningAnnounced.wait(timeout: .now() + 1.0)
                let fm = FileManager.default
                var pairs: [(original: URL, trashed: URL)] = []
                for url in urls {
                    let dst = fakeTrash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
                    if (try? fm.moveItem(at: url, to: dst)) != nil {
                        pairs.append((original: url, trashed: dst))
                    }
                }
                return FileService.PartialTrashResult(trashed: pairs)
            }
        )

        let poster = MockPoster()
        poster.onPost = { message in
            if message == expectedCleaningMsg {
                cleaningAnnounced.signal()
            }
        }
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: NextTurnScheduler(),
            deduplicationWindow: 0,
            isLowPriorityEnabled: { false }
        )

        let controller = SmartCleanWindowController(undoService: UndoService(), environment: env, autoScan: false)
        controller.announcementService = service
        defer { controller.window?.close() }

        let item = SmartCleanItem(
            url: cacheFile,
            displayName: "cleanup.bin",
            detail: "Cache file",
            sizeBytes: 1024,
            isDirectory: false,
            tier: .safeToClear,
            categoryKind: .developerCaches,
            isSelected: true
        )
        let scan = SmartCleanScanResult(
            volume: SmartCleanVolumeBreakdown(
                volumeURL: root,
                totalBytes: 500_000_000,
                availableBytes: 100_000_000,
                safeReclaimableBytes: 1024,
                yourCallReclaimableBytes: 0
            ),
            categories: [SmartCleanCategory(kind: .developerCaches, items: [item], isExpanded: true)]
        )
        controller.loadScanResultForTesting(scan)
        poster.posted.removeAll()

        let cleanup = await controller.performCleanForTesting()
        #expect(cleanup.didSucceed)
        await Task.yield()

        let cleaningAnnouncements = poster.posted.filter { $0.message == expectedCleaningMsg }
        #expect(cleaningAnnouncements.count == 1)
        #expect(cleaningAnnouncements.first?.priority == .medium)
    }

    private func makeTrackingSizeCache(
        maxConcurrentScans: Int,
        delaySeconds: TimeInterval = 0.06,
        bytes: Int64 = 2048
    ) -> (cache: DirectorySizeCache, stats: LockedBox<(active: Int, maxActive: Int, sizedPaths: [String])>) {
        let stats = LockedBox<(active: Int, maxActive: Int, sizedPaths: [String])>((0, 0, []))
        let cache = DirectorySizeCache(maxConcurrentScans: maxConcurrentScans) { url, isCancelled in
            guard !isCancelled() else { return (bytes: 0, itemCount: 0) }
            stats.modify { state in
                state.active += 1
                if state.active > state.maxActive {
                    state.maxActive = state.active
                }
                state.sizedPaths.append(url.standardizedFileURL.path)
            }
            defer {
                stats.modify { state in
                    state.active -= 1
                }
            }
            Thread.sleep(forTimeInterval: delaySeconds)
            guard !isCancelled() else { return (bytes: 0, itemCount: 0) }
            return (bytes: bytes, itemCount: 1)
        }
        return (cache, stats)
    }

    private func durationSeconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1_000_000_000_000_000_000.0
    }

    @Test("scanAppLeftovers, scanUnusedApps, scanOldDownloads, and scanStaleNodeModules use concurrent DirectorySizeCache slots")
    func yourCallDirectoryScannersUseConcurrentDirectorySizeCacheSlots() async throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let oldDate = now.addingTimeInterval(-210 * 24 * 60 * 60)

        // 1. scanAppLeftovers
        do {
            let root = try makeTempDir(prefix: "gotoo-par-leftovers")
            defer { try? FileManager.default.removeItem(at: root) }

            let home = root.appendingPathComponent("Home", isDirectory: true)
            let appSupport = home.appendingPathComponent("Library/Application Support", isDirectory: true)
            let names = ["com.example.zeta", "com.example.alpha", "com.example.mid", "com.example.beta", "com.example.gamma"]
            var expectedPaths: [String] = []
            for name in names {
                let dir = appSupport.appendingPathComponent(name, isDirectory: true)
                try writeBytes(2048, to: dir.appendingPathComponent("state.db"))
                try setModificationDate(oldDate, for: dir)
                expectedPaths.append(dir.standardizedFileURL.path)
            }

            let (sizeCache, stats) = makeTrackingSizeCache(maxConcurrentScans: 3)
            let env = SmartCleanEnvironment(
                homeDirectory: home,
                downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
                managedApplicationsDirectories: [],
                volumeTargetURL: root,
                duplicateScanDirectories: [],
                mailDownloadsDirectories: [],
                screenRecordingsDirectories: [],
                projectSearchDirectories: [],
                nowProvider: { now },
                spotlightQueryProvider: { _, _ in [] },
                volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
                directorySizeCache: sizeCache
            )

            let result = await SmartCleanService.scan(environment: env)
            #expect(!result.wasCancelled)
            let observed = stats.get()
            #expect(observed.maxActive >= 2)
            #expect(observed.maxActive <= 3)

            let category = try #require(result.categories.first(where: { $0.kind == .appLeftovers }))
            #expect(category.tier == .yourCall)
            #expect(category.items.allSatisfy { !$0.isSelected })
            #expect(category.items.map(\.url.path) == expectedPaths.sorted())
        }

        // 2. scanUnusedApps (parallel sizing + Spotlight sizeHint fast path)
        do {
            let root = try makeTempDir(prefix: "gotoo-par-unused-apps")
            defer { try? FileManager.default.removeItem(at: root) }

            let home = root.appendingPathComponent("Home", isDirectory: true)
            let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
            try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)

            let hintedApp = try makeFakeAppBundle(named: "HintedApp", in: appsDir)
            var unsizedApps: [URL] = []
            for name in ["ZetaApp", "AlphaApp", "MidApp", "BetaApp", "GammaApp"] {
                unsizedApps.append(try makeFakeAppBundle(named: name, in: appsDir))
            }

            let records: [SmartCleanSpotlightRecord] =
                [SmartCleanSpotlightRecord(url: hintedApp, sizeBytes: 4096, lastUsedDate: oldDate)]
                + unsizedApps.map { SmartCleanSpotlightRecord(url: $0, sizeBytes: nil, lastUsedDate: oldDate) }

            let (sizeCache, stats) = makeTrackingSizeCache(maxConcurrentScans: 3, bytes: 2048)
            let env = SmartCleanEnvironment(
                homeDirectory: home,
                downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
                managedApplicationsDirectories: [appsDir],
                volumeTargetURL: root,
                duplicateScanDirectories: [],
                mailDownloadsDirectories: [],
                screenRecordingsDirectories: [],
                projectSearchDirectories: [],
                nowProvider: { now },
                spotlightQueryProvider: { kind, _ in
                    kind == .unusedApps ? records : []
                },
                volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
                directorySizeCache: sizeCache
            )

            let result = await SmartCleanService.scan(environment: env)
            #expect(!result.wasCancelled)
            let observed = stats.get()
            #expect(observed.maxActive >= 2)
            #expect(observed.maxActive <= 3)
            #expect(!observed.sizedPaths.contains(hintedApp.standardizedFileURL.path))

            let category = try #require(result.categories.first(where: { $0.kind == .unusedApps }))
            #expect(category.items.count == 6)
            #expect(category.items.first?.url == hintedApp.standardizedFileURL)
            #expect(category.items.first?.sizeBytes == 4096)
            let expectedUnsizedPaths = unsizedApps.map { $0.standardizedFileURL.path }.sorted()
            #expect(category.items.dropFirst().map(\.url.path) == expectedUnsizedPaths)
        }

        // 3. scanOldDownloads (parallel directory sizing + regular-file fast path)
        do {
            let root = try makeTempDir(prefix: "gotoo-par-old-downloads")
            defer { try? FileManager.default.removeItem(at: root) }

            let home = root.appendingPathComponent("Home", isDirectory: true)
            let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
            try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)

            let regularFile = downloads.appendingPathComponent("archive.zip")
            try writeBytes(4096, to: regularFile)
            try setModificationDate(oldDate, for: regularFile)

            var dirURLs: [URL] = []
            for name in ["FolderZ", "FolderA", "FolderM", "FolderB", "FolderG"] {
                let dir = downloads.appendingPathComponent(name, isDirectory: true)
                try writeBytes(2048, to: dir.appendingPathComponent("item.bin"))
                try setModificationDate(oldDate, for: dir)
                dirURLs.append(dir)
            }

            let (sizeCache, stats) = makeTrackingSizeCache(maxConcurrentScans: 3, bytes: 2048)
            let env = SmartCleanEnvironment(
                homeDirectory: home,
                downloadsDirectory: downloads,
                managedApplicationsDirectories: [],
                volumeTargetURL: root,
                duplicateScanDirectories: [],
                mailDownloadsDirectories: [],
                screenRecordingsDirectories: [],
                projectSearchDirectories: [],
                nowProvider: { now },
                spotlightQueryProvider: { _, _ in [] },
                volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
                directorySizeCache: sizeCache
            )

            let result = await SmartCleanService.scan(environment: env)
            #expect(!result.wasCancelled)
            let observed = stats.get()
            #expect(observed.maxActive >= 2)
            #expect(observed.maxActive <= 3)
            #expect(!observed.sizedPaths.contains(regularFile.standardizedFileURL.path))

            let category = try #require(result.categories.first(where: { $0.kind == .oldDownloads }))
            #expect(category.items.count == 6)
            #expect(category.items.first?.url == regularFile.standardizedFileURL)
            #expect(category.items.first?.isDirectory == false)
            let expectedDirPaths = dirURLs.map { $0.standardizedFileURL.path }.sorted()
            #expect(category.items.dropFirst().map(\.url.path) == expectedDirPaths)
        }

        // 4. scanStaleNodeModules
        do {
            let root = try makeTempDir(prefix: "gotoo-par-node-modules")
            defer { try? FileManager.default.removeItem(at: root) }

            let home = root.appendingPathComponent("Home", isDirectory: true)
            let projects = home.appendingPathComponent("Projects", isDirectory: true)
            var nodeModulePaths: [String] = []
            for name in ["proj-z", "proj-a", "proj-m", "proj-b", "proj-g"] {
                let nmDir = projects.appendingPathComponent("\(name)/node_modules", isDirectory: true)
                try writeBytes(2048, to: nmDir.appendingPathComponent("pkg/index.js"))
                try setModificationDate(oldDate, for: nmDir)
                nodeModulePaths.append(nmDir.standardizedFileURL.path)
            }

            let (sizeCache, stats) = makeTrackingSizeCache(maxConcurrentScans: 3, bytes: 2048)
            let env = SmartCleanEnvironment(
                homeDirectory: home,
                downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
                managedApplicationsDirectories: [],
                volumeTargetURL: root,
                duplicateScanDirectories: [],
                mailDownloadsDirectories: [],
                screenRecordingsDirectories: [],
                projectSearchDirectories: [projects],
                nowProvider: { now },
                spotlightQueryProvider: { _, _ in [] },
                volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
                directorySizeCache: sizeCache
            )

            let result = await SmartCleanService.scan(environment: env)
            #expect(!result.wasCancelled)
            let observed = stats.get()
            #expect(observed.maxActive >= 2)
            #expect(observed.maxActive <= 3)

            let category = try #require(result.categories.first(where: { $0.kind == .staleNodeModules }))
            #expect(category.tier == .yourCall)
            #expect(category.items.allSatisfy { !$0.isSelected })
            #expect(category.items.map(\.url.path) == nodeModulePaths.sorted())
        }
    }

    @Test("oldDownloads stage starts after redundantInstallers finishes and overlaps with slower in-flight stages")
    func oldDownloadsChainsAfterInstallersAndOverlapsWithInFlightStages() async throws {
        let root = try makeTempDir(prefix: "gotoo-old-downloads-overlap")
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let oldDate = now.addingTimeInterval(-120 * 24 * 60 * 60)

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appsDir, withIntermediateDirectories: true)

        _ = try makeFakeAppBundle(named: "Firefox", in: appsDir)
        let installerDmg = downloads.appendingPathComponent("Firefox-128.0.dmg")
        try writeBytes(5000, to: installerDmg)
        try setModificationDate(oldDate, for: installerDmg)

        let oldFolder = downloads.appendingPathComponent("OldArchive", isDirectory: true)
        try writeBytes(4096, to: oldFolder.appendingPathComponent("payload.bin"))
        try setModificationDate(oldDate, for: oldFolder)

        struct OverlapTracking: Sendable {
            var active: Set<SmartCleanService.ScanStage> = []
            var installersFinished = false
            var oldDownloadsStartedAfterInstallers = false
            var oldDownloadsOverlappedWithBigStale = false
            var signaled = false
        }

        let bigStaleStarted = DispatchSemaphore(value: 0)
        let oldDownloadsStarted = DispatchSemaphore(value: 0)
        let tracking = LockedBox(OverlapTracking())
        let bigStaleSawOldDownloads = LockedBox<Bool>(false)
        let oldDownloadsSawBigStale = LockedBox<Bool>(false)
        let progressEvents = LockedBox<[ToolOperationProgress]>([])

        let sizeCache = DirectorySizeCache(maxConcurrentScans: 2) { _, _ in
            let outcome = bigStaleStarted.wait(timeout: .now() + 5.0)
            oldDownloadsSawBigStale.set(outcome == .success)
            return (bytes: 4096, itemCount: 1)
        }

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: downloads,
            managedApplicationsDirectories: [appsDir],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            mailDownloadsDirectories: [],
            screenRecordingsDirectories: [],
            projectSearchDirectories: [],
            nowProvider: { now },
            spotlightQueryProvider: { kind, _ in
                if kind == .bigStaleFiles {
                    let outcome = await BlockingIOExecutor.run(qos: .userInitiated) {
                        oldDownloadsStarted.wait(timeout: .now() + 5.0)
                    }
                    bigStaleSawOldDownloads.set(outcome == .success)
                }
                return []
            },
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: sizeCache
        )

        let result = await SmartCleanService.scanForTesting(
            environment: env,
            onProgress: { progress in
                progressEvents.modify { $0.append(progress) }
            },
            onStageEvent: { stage, isStarting in
                let signalFlags = tracking.modify { state -> (signalBigStale: Bool, signalOldDownloads: Bool) in
                    if isStarting {
                        state.active.insert(stage)
                        if stage == .bigStaleFiles {
                            if state.active.contains(.oldDownloads) {
                                state.oldDownloadsOverlappedWithBigStale = true
                            }
                            return (true, false)
                        }
                        if stage == .oldDownloads {
                            state.oldDownloadsStartedAfterInstallers = state.installersFinished
                            if state.active.contains(.bigStaleFiles) {
                                state.oldDownloadsOverlappedWithBigStale = true
                            }
                            if !state.signaled {
                                state.signaled = true
                                return (false, true)
                            }
                        }
                    } else {
                        state.active.remove(stage)
                        if stage == .redundantInstallers {
                            state.installersFinished = true
                        }
                    }
                    return (false, false)
                }
                if signalFlags.signalBigStale {
                    bigStaleStarted.signal()
                }
                if signalFlags.signalOldDownloads {
                    oldDownloadsStarted.signal()
                }
            }
        )

        #expect(!result.wasCancelled)
        #expect(bigStaleSawOldDownloads.get(), ".oldDownloads should start while .bigStaleFiles is still in flight")
        #expect(oldDownloadsSawBigStale.get(), ".bigStaleFiles should be in flight while .oldDownloads is sizing directories")
        let observed = tracking.get()
        #expect(observed.oldDownloadsStartedAfterInstallers)
        #expect(observed.oldDownloadsOverlappedWithBigStale)

        let installerCat = try #require(result.categories.first(where: { $0.kind == .redundantInstallers }))
        let oldDownloadsCat = try #require(result.categories.first(where: { $0.kind == .oldDownloads }))
        #expect(installerCat.items.contains(where: { $0.url == installerDmg.standardizedFileURL }))
        #expect(!oldDownloadsCat.items.contains(where: { $0.url == installerDmg.standardizedFileURL }))
        #expect(oldDownloadsCat.items.contains(where: { $0.url == oldFolder.standardizedFileURL }))

        let events = progressEvents.get()
        #expect(events.first?.completed == 0)
        for idx in 1..<events.count {
            #expect(events[idx].completed >= events[idx - 1].completed)
            #expect(events[idx].total == events[idx - 1].total)
        }
        let last = try #require(events.last)
        #expect(last.completed == last.total)
        #expect(last.message == GotooL10n.text("smartClean.progress.complete", defaultValue: "Scan complete"))
    }

    @Test("Cancelling scan during redundantInstallers skips oldDownloads stage")
    func cancellingDuringInstallersSkipsOldDownloadsStage() async throws {
        let root = try makeTempDir(prefix: "gotoo-cancel-old-downloads")
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let oldDate = now.addingTimeInterval(-120 * 24 * 60 * 60)

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)

        let oldFolder = downloads.appendingPathComponent("OldArchive", isDirectory: true)
        try writeBytes(4096, to: oldFolder.appendingPathComponent("payload.bin"))
        try setModificationDate(oldDate, for: oldFolder)

        let cancelToken = ToolOperationCancelToken()
        let oldDownloadsStarted = LockedBox<Bool>(false)

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: downloads,
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            mailDownloadsDirectories: [],
            screenRecordingsDirectories: [],
            projectSearchDirectories: [],
            nowProvider: { now },
            spotlightQueryProvider: { _, _ in [] },
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2)
        )

        let result = await SmartCleanService.scanForTesting(
            environment: env,
            cancelToken: cancelToken,
            onStageEvent: { stage, isStarting in
                if stage == .redundantInstallers && isStarting {
                    cancelToken.cancel()
                }
                if stage == .oldDownloads && isStarting {
                    oldDownloadsStarted.set(true)
                }
            }
        )

        #expect(result.wasCancelled)
        #expect(!oldDownloadsStarted.get())
    }

    @Test("Parallel directory sizing achieves measurable wall-clock speedup over sequential sizing")
    func parallelDirectorySizingBeatsSequentialBaseline() async throws {
        let root = try makeTempDir(prefix: "gotoo-sizing-benchmark")
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let oldDate = now.addingTimeInterval(-210 * 24 * 60 * 60)

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let projects = home.appendingPathComponent("Projects", isDirectory: true)
        for index in 0..<6 {
            let nmDir = projects.appendingPathComponent("project-\(index)/node_modules", isDirectory: true)
            try writeBytes(2048, to: nmDir.appendingPathComponent("pkg/index.js"))
            try setModificationDate(oldDate, for: nmDir)
        }

        func makeEnvironment(maxConcurrentScans: Int) -> SmartCleanEnvironment {
            let (sizeCache, _) = makeTrackingSizeCache(
                maxConcurrentScans: maxConcurrentScans,
                delaySeconds: 0.05,
                bytes: 2048
            )
            return SmartCleanEnvironment(
                homeDirectory: home,
                downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
                managedApplicationsDirectories: [],
                volumeTargetURL: root,
                duplicateScanDirectories: [],
                mailDownloadsDirectories: [],
                screenRecordingsDirectories: [],
                projectSearchDirectories: [projects],
                nowProvider: { now },
                spotlightQueryProvider: { _, _ in [] },
                volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
                directorySizeCache: sizeCache
            )
        }

        let clock = ContinuousClock()
        var sequentialResult: SmartCleanScanResult?
        let sequentialDuration = await clock.measure {
            sequentialResult = await SmartCleanService.scan(environment: makeEnvironment(maxConcurrentScans: 1))
        }

        var parallelResult: SmartCleanScanResult?
        let parallelDuration = await clock.measure {
            parallelResult = await SmartCleanService.scan(environment: makeEnvironment(maxConcurrentScans: 3))
        }

        let seq = try #require(sequentialResult)
        let par = try #require(parallelResult)
        #expect(!seq.wasCancelled)
        #expect(!par.wasCancelled)

        let seqPaths = seq.categories.first(where: { $0.kind == .staleNodeModules })?.items.map(\.url.path) ?? []
        let parPaths = par.categories.first(where: { $0.kind == .staleNodeModules })?.items.map(\.url.path) ?? []
        #expect(seqPaths.count == 6)
        #expect(parPaths == seqPaths)

        let seqSec = durationSeconds(sequentialDuration)
        let parSec = durationSeconds(parallelDuration)
        #expect(parSec < seqSec * 0.8, "Expected parallel sizing (\(parSec)s) to be meaningfully faster than sequential (\(seqSec)s)")
    }

    @Test("Running Xcode marks DerivedData, iOS DeviceSupport, and CoreSimulator caches as held apart and unchecked")
    func runningXcodeHoldsXcodeCachesApartAndUnchecked() async throws {
        let root = try makeTempDir(prefix: "gotoo-xcode-guard")
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let derivedProject = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/MyApp-abc", isDirectory: true)
        let deviceSupport = home.appendingPathComponent("Library/Developer/Xcode/iOS DeviceSupport/18.0 (22A3354)", isDirectory: true)
        let coreSimCaches = home.appendingPathComponent("Library/Developer/CoreSimulator/Caches", isDirectory: true)
        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)

        try writeBytes(4096, to: derivedProject.appendingPathComponent("Build.o"))
        try writeBytes(3072, to: deviceSupport.appendingPathComponent("Symbols.bin"))
        try writeBytes(2048, to: coreSimCaches.appendingPathComponent("dyld/cache.dat"))
        try writeBytes(1024, to: npmCache.appendingPathComponent("pkg.tgz"))

        let runningEnv = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            mailDownloadsDirectories: [],
            screenRecordingsDirectories: [],
            projectSearchDirectories: [],
            spotlightQueryProvider: { _, _ in [] },
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2),
            isXcodeRunningProvider: { true }
        )

        let runningResult = await SmartCleanService.scan(environment: runningEnv)
        #expect(!runningResult.wasCancelled)

        let xcodeCategory = try #require(runningResult.categories.first(where: { $0.kind == .xcodeDerivedData }))
        let xcodeNames = Set(xcodeCategory.items.map(\.displayName))
        #expect(xcodeNames.contains("MyApp-abc"))
        #expect(xcodeNames.contains("18.0 (22A3354)"))
        #expect(xcodeNames.contains("CoreSimulator Caches"))
        #expect(xcodeCategory.items.count == 3)
        for item in xcodeCategory.items {
            #expect(item.isHeldApart, "Expected \(item.displayName) to be held apart while Xcode is running")
            #expect(!item.isSelected, "Expected \(item.displayName) to be unchecked while Xcode is running")
            #expect(item.heldApartReason != nil)
            #expect(!(item.heldApartReason ?? "").isEmpty)
        }

        let npmCategory = try #require(runningResult.categories.first(where: { $0.kind == .npmCache }))
        #expect(npmCategory.items.count == 1)
        #expect(npmCategory.items[0].isSelected)
        #expect(!npmCategory.items[0].isHeldApart)

        // When Xcode is not running, all three Xcode cache items are checked by default and not held apart.
        let closedEnv = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            mailDownloadsDirectories: [],
            screenRecordingsDirectories: [],
            projectSearchDirectories: [],
            spotlightQueryProvider: { _, _ in [] },
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2),
            isXcodeRunningProvider: { false }
        )

        let closedResult = await SmartCleanService.scan(environment: closedEnv)
        let closedXcodeCategory = try #require(closedResult.categories.first(where: { $0.kind == .xcodeDerivedData }))
        #expect(closedXcodeCategory.items.count == 3)
        for item in closedXcodeCategory.items {
            #expect(!item.isHeldApart)
            #expect(item.isSelected)
            #expect(item.heldApartReason == nil)
        }
    }

    @Test("Clean skips Xcode caches into skippedPaths when Xcode launches after scanning")
    func cleanSkipsXcodeCachesWhenXcodeStartsAfterScan() async throws {
        let root = try makeTempDir(prefix: "gotoo-xcode-postscan")
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let fakeTrash = root.appendingPathComponent("SimulatedTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)

        let derivedProject = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/App-123", isDirectory: true)
        let deviceSupport = home.appendingPathComponent("Library/Developer/Xcode/iOS DeviceSupport/18.1", isDirectory: true)
        let coreSimCaches = home.appendingPathComponent("Library/Developer/CoreSimulator/Caches", isDirectory: true)
        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)

        try writeBytes(4096, to: derivedProject.appendingPathComponent("Build.o"))
        try writeBytes(3072, to: deviceSupport.appendingPathComponent("Symbols.bin"))
        try writeBytes(2048, to: coreSimCaches.appendingPathComponent("dyld/cache.dat"))
        try writeBytes(1024, to: npmCache.appendingPathComponent("pkg.tgz"))

        let xcodeRunningBox = LockedBox(false)
        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            mailDownloadsDirectories: [],
            screenRecordingsDirectories: [],
            projectSearchDirectories: [],
            spotlightQueryProvider: { _, _ in [] },
            volumeCapacityProvider: { _ in (available: 100_000_000, total: 500_000_000) },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2),
            trashExecutor: { urls in
                let fm = FileManager.default
                var pairs: [(original: URL, trashed: URL)] = []
                for url in urls {
                    let dst = fakeTrash.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
                    if (try? fm.moveItem(at: url, to: dst)) != nil {
                        pairs.append((original: url, trashed: dst))
                    }
                }
                return FileService.PartialTrashResult(trashed: pairs)
            },
            isXcodeRunningProvider: { xcodeRunningBox.get() }
        )

        let scanResult = await SmartCleanService.scan(environment: env)
        let allItems = scanResult.categories.flatMap(\.items)
        #expect(allItems.count == 4)
        #expect(allItems.allSatisfy { $0.isSelected })

        // Xcode launches after scan completes, before clean runs.
        xcodeRunningBox.set(true)

        let cleanup = await SmartCleanService.clean(items: allItems, undoService: UndoService(), environment: env)
        #expect(cleanup.didSucceed)
        #expect(cleanup.trashedPairs.count == 1)
        #expect(cleanup.trashedPairs[0].original.standardizedFileURL == npmCache.standardizedFileURL)

        let skippedSet = Set(cleanup.skippedPaths)
        #expect(skippedSet.contains(derivedProject.standardizedFileURL.path))
        #expect(skippedSet.contains(deviceSupport.standardizedFileURL.path))
        #expect(skippedSet.contains(coreSimCaches.standardizedFileURL.path))
        #expect(FileManager.default.fileExists(atPath: derivedProject.path))
        #expect(FileManager.default.fileExists(atPath: deviceSupport.path))
        #expect(FileManager.default.fileExists(atPath: coreSimCaches.path))
        #expect(!FileManager.default.fileExists(atPath: npmCache.path))
    }

    @MainActor
    @Test("SmartCleanStorageBarView and emptyTrashButton update Trash size on scan, cleanup, and capacity refresh")
    func trashSizeUpdatesStorageBarAndEmptyTrashButtonAcrossScanCleanAndRefresh() async throws {
        let root = try makeTempDir(prefix: "gotoo-trash-size")
        defer { try? FileManager.default.removeItem(at: root) }

        let home = root.appendingPathComponent("Home", isDirectory: true)
        let fakeTrash = root.appendingPathComponent("SimulatedTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)

        let npmCache = home.appendingPathComponent(".npm", isDirectory: true)
        try writeBytes(4096, to: npmCache.appendingPathComponent("pkg.tgz"))

        let capacityBox = LockedBox<(available: Int64, total: Int64)>((available: 100_000_000, total: 500_000_000))
        let trashSizeBox = LockedBox<Int64>(15_000_000)

        let env = SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: home.appendingPathComponent("Downloads", isDirectory: true),
            managedApplicationsDirectories: [],
            volumeTargetURL: root,
            duplicateScanDirectories: [],
            mailDownloadsDirectories: [],
            screenRecordingsDirectories: [],
            projectSearchDirectories: [],
            spotlightQueryProvider: { _, _ in [] },
            volumeCapacityProvider: { _ in capacityBox.get() },
            directorySizeCache: DirectorySizeCache(maxConcurrentScans: 2),
            trashExecutor: { urls in
                let fm = FileManager.default
                var pairs: [(original: URL, trashed: URL)] = []
                for url in urls {
                    let dst = fakeTrash.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
                    if (try? fm.moveItem(at: url, to: dst)) != nil {
                        pairs.append((original: url, trashed: dst))
                    }
                }
                trashSizeBox.set(35_000_000)
                return FileService.PartialTrashResult(trashed: pairs)
            },
            trashSizeProvider: { trashSizeBox.get() }
        )

        let scanResult = await SmartCleanService.scan(environment: env)
        #expect(scanResult.volume.trashBytes == 15_000_000)
        #expect(
            scanResult.volume.systemAndAppsBytes
                == max(
                    0,
                    scanResult.volume.usedBytes
                        - scanResult.volume.safeReclaimableBytes
                        - scanResult.volume.yourCallReclaimableBytes
                        - 15_000_000
                )
        )

        let controller = SmartCleanWindowController(undoService: UndoService(), environment: env, autoScan: false)
        controller.loadScanResultForTesting(scanResult)

        let bar = controller.storageBarForTesting
        controller.rootView.layoutSubtreeIfNeeded()

        let expectedInitialTrashText = FileSizeFormatter.formatSystem(15_000_000)
        #expect(bar.breakdown.trashBytes == 15_000_000)
        #expect(bar.trashLegendTextForTesting.contains(expectedInitialTrashText))
        #expect(bar.trashBarFrameForTesting.width > 0)
        #expect(!bar.isTrashBarHiddenForTesting)
        #expect(controller.emptyTrashButtonForTesting.title.contains(expectedInitialTrashText))
        let expectedEmptyTrashTooltip = GotooTooltipController.tooltipText(
            GotooL10n.text("smartClean.action.emptyTrash.tooltip", defaultValue: "Permanently empty Trash after confirmation"),
            action: .emptyTrash
        )
        #expect(controller.emptyTrashButtonForTesting.toolTip == expectedEmptyTrashTooltip)

        // Cleanup moves npm cache to Trash and refreshes Trash size to 35 MB.
        let cleanup = await controller.performCleanForTesting()
        #expect(cleanup.didSucceed)
        let expectedPostCleanTrashText = FileSizeFormatter.formatSystem(35_000_000)
        #expect(bar.breakdown.trashBytes == 35_000_000)
        #expect(bar.trashLegendTextForTesting.contains(expectedPostCleanTrashText))
        #expect(controller.emptyTrashButtonForTesting.title.contains(expectedPostCleanTrashText))

        // Emptying Trash updates capacity and Trash size back to 0, restoring the static Empty Trash label and hiding the bar segment.
        trashSizeBox.set(0)
        capacityBox.set((available: 135_000_000, total: 500_000_000))
        await controller.refreshVolumeCapacityNow()
        controller.rootView.layoutSubtreeIfNeeded()

        #expect(bar.breakdown.trashBytes == 0)
        #expect(bar.trashBarFrameForTesting.width == 0)
        #expect(bar.isTrashBarHiddenForTesting)
        #expect(
            controller.emptyTrashButtonForTesting.title
                == GotooL10n.text("smartClean.action.emptyTrash", defaultValue: "Empty Trash…")
        )
    }

    @MainActor
    @Test("SmartCleanStorageBarView clamps systemAndAppsBytes and bar segments when trashBytes exceeds usedBytes")
    func storageBarClampsSegmentsWhenTrashExceedsUsedBytes() {
        let breakdown = SmartCleanVolumeBreakdown(
            volumeURL: FileManager.default.homeDirectoryForCurrentUser,
            totalBytes: 100_000_000,
            availableBytes: 80_000_000,
            safeReclaimableBytes: 15_000_000,
            yourCallReclaimableBytes: 10_000_000,
            trashBytes: 90_000_000
        )
        #expect(breakdown.usedBytes == 20_000_000)
        #expect(breakdown.systemAndAppsBytes == 0)

        let bar = SmartCleanStorageBarView(frame: NSRect(x: 0, y: 0, width: 320, height: 42))
        bar.update(breakdown: breakdown)
        bar.layoutSubtreeIfNeeded()

        let frames = bar.segmentFramesForTesting
        let totalSegmentWidth = frames.system.width + frames.safe.width + frames.yourCall.width + frames.trash.width
        #expect(frames.trackWidth > 0)
        #expect(totalSegmentWidth <= frames.trackWidth + 0.01)
        #expect(frames.trash.maxX <= frames.trackWidth + 0.01)
    }
}
