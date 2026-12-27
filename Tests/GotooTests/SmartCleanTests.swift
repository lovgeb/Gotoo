import AppKit
import Foundation
import GotooAI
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
}
