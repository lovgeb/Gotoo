import Foundation
import Testing
@testable import GotooCore

@Suite("AppInstallerService Tests")
@MainActor
struct AppInstallerTests {

    private final class MockAppInstallerBackend: AppInstallerBackend, @unchecked Sendable {
        private let lock = NSLock()

        var attachHandler: ((URL) throws -> [URL])?
        var detachHandler: ((URL) throws -> Void)?
        var extractZipHandler: ((URL, URL) throws -> Void)?
        var copyAppHandler: ((URL, URL) throws -> Void)?
        var trashHandler: ((URL) throws -> Void)?

        private(set) var attachedDMGs: [URL] = []
        private(set) var detachedMountPoints: [URL] = []
        private(set) var extractedZips: [(zip: URL, tempDir: URL)] = []
        private(set) var copiedApps: [(source: URL, destination: URL)] = []
        private(set) var trashedURLs: [URL] = []

        func attachDiskImage(at dmgURL: URL) async throws -> [URL] {
            let handler: ((URL) throws -> [URL])? = lock.withLock {
                attachedDMGs.append(dmgURL)
                return attachHandler
            }
            if let handler {
                return try handler(dmgURL)
            }
            return []
        }

        func detachDiskImage(at mountPoint: URL) async throws {
            let handler: ((URL) throws -> Void)? = lock.withLock {
                detachedMountPoints.append(mountPoint)
                return detachHandler
            }
            if let handler {
                try handler(mountPoint)
            }
        }

        func extractZipArchive(at zipURL: URL, to destinationDirectory: URL) async throws {
            let handler: ((URL, URL) throws -> Void)? = lock.withLock {
                extractedZips.append((zipURL, destinationDirectory))
                return extractZipHandler
            }
            if let handler {
                try handler(zipURL, destinationDirectory)
            }
        }

        func copyAppBundle(from sourceAppURL: URL, to destinationAppURL: URL) async throws {
            let handler: ((URL, URL) throws -> Void)? = lock.withLock {
                copiedApps.append((sourceAppURL, destinationAppURL))
                return copyAppHandler
            }
            if let handler {
                try handler(sourceAppURL, destinationAppURL)
                return
            }
            try FileManager.default.copyItem(at: sourceAppURL, to: destinationAppURL)
        }

        func moveItemToTrash(at url: URL) throws {
            let handler: ((URL) throws -> Void)? = lock.withLock {
                trashedURLs.append(url)
                return trashHandler
            }
            if let handler {
                try handler(url)
                return
            }
            try FileManager.default.removeItem(at: url)
        }
    }

    private func makeTempRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-app-installer-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    private func createSampleApp(
        named fileName: String,
        in directory: URL,
        displayName: String? = nil,
        markerText: String = "v1"
    ) throws -> URL {
        let appURL = directory.appendingPathComponent(fileName, isDirectory: true)
        let contentsDir = appURL.appendingPathComponent("Contents", isDirectory: true)
        let resourcesDir = contentsDir.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
        try Data(markerText.utf8).write(to: resourcesDir.appendingPathComponent("version.txt"))

        if let displayName {
            let plist: [String: Any] = [
                "CFBundleDisplayName": displayName,
                "CFBundleName": displayName,
                "CFBundleIdentifier": "com.example.\(displayName.lowercased())",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contentsDir.appendingPathComponent("Info.plist"))
        }
        return appURL
    }

    @Test("isInstallablePackage recognizes .dmg, .app, and .zip local file URLs")
    func installablePackageDetection() {
        let service = AppInstallerService(backend: MockAppInstallerBackend())

        #expect(AppInstallerService.isInstallablePackage(URL(fileURLWithPath: "/tmp/Gotoo.dmg")))
        #expect(AppInstallerService.isInstallablePackage(URL(fileURLWithPath: "/tmp/Gotoo.DMG")))
        #expect(AppInstallerService.isInstallablePackage(URL(fileURLWithPath: "/tmp/Gotoo.app")))
        #expect(AppInstallerService.isInstallablePackage(URL(fileURLWithPath: "/tmp/Gotoo.zip")))
        #expect(service.isInstallablePackage(URL(fileURLWithPath: "/tmp/Demo.dmg")))

        #expect(!AppInstallerService.isInstallablePackage(URL(fileURLWithPath: "/tmp/readme.txt")))
        #expect(!AppInstallerService.isInstallablePackage(URL(fileURLWithPath: "/tmp/installer.pkg")))
        #expect(!AppInstallerService.isInstallablePackage(URL(string: "https://example.com/app.dmg")!))
    }

    @Test("parseAttachMountPoints parses hdiutil attach plist with EULA preamble and deduplicates mount points")
    func parseAttachMountPointsFromPlist() {
        let rawOutput = """
            SOFTWARE LICENSE AGREEMENT
            By opening this image you agree to the terms.
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>system-entities</key>
                <array>
                    <dict>
                        <key>content-hint</key>
                        <string>GUID_partition_scheme</string>
                        <key>dev-entry</key>
                        <string>/dev/disk7</string>
                        <key>potentially-mountable</key>
                        <false/>
                    </dict>
                    <dict>
                        <key>content-hint</key>
                        <string>Apple_APFS</string>
                        <key>dev-entry</key>
                        <string>/dev/disk7s1</string>
                        <key>mount-point</key>
                        <string>/Volumes/Example Installer</string>
                        <key>potentially-mountable</key>
                        <true/>
                    </dict>
                    <dict>
                        <key>content-hint</key>
                        <string>Apple_HFS</string>
                        <key>dev-entry</key>
                        <string>/dev/disk7s2</string>
                        <key>mount-point</key>
                        <string>/Volumes/Example Installer</string>
                        <key>potentially-mountable</key>
                        <true/>
                    </dict>
                    <dict>
                        <key>content-hint</key>
                        <string>Apple_HFS</string>
                        <key>dev-entry</key>
                        <string>/dev/disk7s3</string>
                        <key>mount-point</key>
                        <string>/</string>
                    </dict>
                    <dict>
                        <key>content-hint</key>
                        <string>Apple_HFS</string>
                        <key>dev-entry</key>
                        <string>/dev/disk7s4</string>
                        <key>mount-point</key>
                        <string>/Volumes/Example Extras</string>
                    </dict>
                </array>
            </dict>
            </plist>
            """

        let mountPoints = AppInstallerService.parseAttachMountPoints(from: Data(rawOutput.utf8))
        #expect(mountPoints.map(\.path) == ["/Volumes/Example Installer", "/Volumes/Example Extras"])
        #expect(AppInstallerService.parseAttachMountPoints(from: Data("not a plist".utf8)).isEmpty)
        #expect(AppInstallerService.parseAttachMountPoints(from: Data()).isEmpty)
    }

    @Test("discoverAppBundles skips symlinks, hidden bundles, __MACOSX, and nested helper apps")
    func discoverAppBundlesFiltering() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let mountDir = root.appendingPathComponent("MountedDMG", isDirectory: true)
        let externalDir = root.appendingPathComponent("External", isDirectory: true)
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)

        let mainApp = try createSampleApp(named: "Spark.app", in: mountDir, displayName: "Spark")
        // 内嵌 Helper.app 不应被当作顶层应用发现
        let helperDir = mainApp.appendingPathComponent("Contents/Library/LoginItems", isDirectory: true)
        try FileManager.default.createDirectory(at: helperDir, withIntermediateDirectories: true)
        try createSampleApp(named: "SparkHelper.app", in: helperDir)

        // 隐藏 .app 应被跳过
        try createSampleApp(named: ".HiddenApp.app", in: mountDir)

        // 符号链接 Applications 和 符号链接 .app 应被跳过
        try FileManager.default.createSymbolicLink(
            at: mountDir.appendingPathComponent("Applications"),
            withDestinationURL: URL(fileURLWithPath: "/Applications")
        )
        let linkedTarget = try createSampleApp(named: "LinkedReal.app", in: externalDir)
        try FileManager.default.createSymbolicLink(
            at: mountDir.appendingPathComponent("Shortcut.app"),
            withDestinationURL: linkedTarget
        )

        // 存在顶层 .app 时，不应顺手抓取 Extras 子目录里的其他 .app
        let extrasDir = mountDir.appendingPathComponent("Extras", isDirectory: true)
        try FileManager.default.createDirectory(at: extrasDir, withIntermediateDirectories: true)
        try createSampleApp(named: "Uninstall.app", in: extrasDir)

        let discovered = AppInstallerService.discoverAppBundles(in: mountDir)
        #expect(discovered.map(\.lastPathComponent) == ["Spark.app"])

        // 若顶层无 .app，则允许回退搜索嵌套目录并跳过 __MACOSX
        let nestedRoot = root.appendingPathComponent("NestedZip", isDirectory: true)
        let macosxDir = nestedRoot.appendingPathComponent("__MACOSX/Release", isDirectory: true)
        let releaseDir = nestedRoot.appendingPathComponent("Release-1.0", isDirectory: true)
        try FileManager.default.createDirectory(at: macosxDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: releaseDir, withIntermediateDirectories: true)
        try createSampleApp(named: "Fake.app", in: macosxDir)
        try createSampleApp(named: "RealTool.app", in: releaseDir)

        let nestedDiscovered = AppInstallerService.discoverAppBundles(in: nestedRoot)
        #expect(nestedDiscovered.map(\.lastPathComponent) == ["RealTool.app"])
    }

    @Test("DMG install mounts, copies top-level .app, skips symlinks, and auto-ejects when enabled")
    func installFromDMGWithAutoEject() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let dmgURL = root.appendingPathComponent("NovaInstaller.dmg")
        try Data("fake-dmg".utf8).write(to: dmgURL)

        let fakeMount = root.appendingPathComponent("FakeVolume", isDirectory: true)
        let fakeAppsDest = root.appendingPathComponent("FakeApplications", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeMount, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeAppsDest, withIntermediateDirectories: true)

        try createSampleApp(named: "Nova.app", in: fakeMount, displayName: "Nova", markerText: "nova-2.0")
        try FileManager.default.createSymbolicLink(
            at: fakeMount.appendingPathComponent("Applications"),
            withDestinationURL: fakeAppsDest
        )

        let backend = MockAppInstallerBackend()
        backend.attachHandler = { _ in [fakeMount] }
        let service = AppInstallerService(backend: backend)

        let result = await service.installPackage(
            at: dmgURL,
            destinationDirectory: fakeAppsDest,
            autoEjectDiskImage: true
        )

        #expect(result.succeeded)
        #expect(result.errorMessage == nil)
        #expect(result.installedAppNames == ["Nova"])
        #expect(result.installedAppURLs.map(\.lastPathComponent) == ["Nova.app"])
        #expect(result.ejectedMountPoints == [fakeMount])
        #expect(result.summaryMessage.contains("已安装「Nova」"))
        #expect(result.summaryMessage.contains("已推出磁盘镜像"))
        #expect(backend.attachedDMGs == [dmgURL.standardizedFileURL])
        #expect(backend.detachedMountPoints == [fakeMount])

        let installedMarker =
            fakeAppsDest
            .appendingPathComponent("Nova.app/Contents/Resources/version.txt")
        let markerContent = try String(contentsOf: installedMarker, encoding: .utf8)
        #expect(markerContent == "nova-2.0")
    }

    @Test("DMG install respects autoEjectDiskImage = false and reports detach failures gracefully")
    func installFromDMGEjectOptions() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let dmgURL = root.appendingPathComponent("KeepMounted.dmg")
        try Data("fake-dmg".utf8).write(to: dmgURL)
        let fakeMount = root.appendingPathComponent("MountedVol", isDirectory: true)
        let fakeAppsDest = root.appendingPathComponent("AppsDest", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeMount, withIntermediateDirectories: true)
        try createSampleApp(named: "Orbit.app", in: fakeMount)

        let backend = MockAppInstallerBackend()
        backend.attachHandler = { _ in [fakeMount] }
        let service = AppInstallerService(backend: backend)

        let keepResult = await service.installPackage(
            at: dmgURL,
            destinationDirectory: fakeAppsDest,
            autoEjectDiskImage: false
        )
        #expect(keepResult.succeeded)
        #expect(keepResult.ejectedMountPoints.isEmpty)
        #expect(backend.detachedMountPoints.isEmpty)

        // 若推出失败，安装仍应标记为成功并在摘要中提示推出失败
        backend.detachHandler = { _ in
            throw AppInstallerError.commandFailed(command: "hdiutil detach", status: 16, detail: "Resource busy")
        }
        let detachFailResult = await service.installPackage(
            at: dmgURL,
            destinationDirectory: fakeAppsDest,
            autoEjectDiskImage: true
        )
        #expect(detachFailResult.succeeded)
        #expect(detachFailResult.installedAppNames == ["Orbit"])
        #expect(detachFailResult.ejectedMountPoints.isEmpty)
        #expect(detachFailResult.summaryMessage.contains("自动推出磁盘镜像失败"))
    }

    @Test("DMG without any .app returns failure and cleans up mount point when autoEject is true")
    func installFromEmptyDMG() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let dmgURL = root.appendingPathComponent("DocsOnly.dmg")
        try Data("fake-dmg".utf8).write(to: dmgURL)
        let fakeMount = root.appendingPathComponent("EmptyVol", isDirectory: true)
        let fakeAppsDest = root.appendingPathComponent("AppsDest", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeMount, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: fakeMount.appendingPathComponent("ReadMe.txt"))

        let backend = MockAppInstallerBackend()
        backend.attachHandler = { _ in [fakeMount] }
        let service = AppInstallerService(backend: backend)

        let result = await service.installPackage(
            at: dmgURL,
            destinationDirectory: fakeAppsDest,
            autoEjectDiskImage: true
        )

        #expect(!result.succeeded)
        #expect(result.installedAppURLs.isEmpty)
        #expect(result.ejectedMountPoints == [fakeMount])
        #expect(result.errorMessage?.contains("未找到可安装的应用程序") == true)
    }

    @Test("ZIP archive extracts to temp directory, installs nested .app, and cleans up temp directory")
    func installFromZipArchiveAndCleanup() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let zipURL = root.appendingPathComponent("Tool-1.2.zip")
        try Data("fake-zip".utf8).write(to: zipURL)
        let fakeAppsDest = root.appendingPathComponent("AppsDest", isDirectory: true)

        let backend = MockAppInstallerBackend()
        backend.extractZipHandler = { _, tempDir in
            let subDir = tempDir.appendingPathComponent("Tool-1.2", isDirectory: true)
            try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
            let appURL = subDir.appendingPathComponent("ClipTool.app", isDirectory: true)
            let resDir = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
            try FileManager.default.createDirectory(at: resDir, withIntermediateDirectories: true)
            try Data("zip-v1.2".utf8).write(to: resDir.appendingPathComponent("version.txt"))
        }

        let service = AppInstallerService(backend: backend)
        let result = await service.installPackage(at: zipURL, destinationDirectory: fakeAppsDest)

        #expect(result.succeeded)
        #expect(result.installedAppNames == ["ClipTool"])
        #expect(result.installedAppURLs.map(\.lastPathComponent) == ["ClipTool.app"])
        #expect(backend.extractedZips.count == 1)

        // 验证临时解压目录已自动清理
        let extractedTempDir = try #require(backend.extractedZips.first?.tempDir)
        #expect(!FileManager.default.fileExists(atPath: extractedTempDir.path))

        let installedMarker = fakeAppsDest.appendingPathComponent("ClipTool.app/Contents/Resources/version.txt")
        #expect(try String(contentsOf: installedMarker, encoding: .utf8) == "zip-v1.2")
    }

    @Test("Direct .app and installer folder install cleanly and skip sources already inside destination")
    func installDirectAppAndInstallerFolder() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let downloadsDir = root.appendingPathComponent("Downloads", isDirectory: true)
        let fakeAppsDest = root.appendingPathComponent("FakeApplications", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeAppsDest, withIntermediateDirectories: true)

        let directApp = try createSampleApp(named: "QuickNote.app", in: downloadsDir, displayName: "QuickNote")

        let backend = MockAppInstallerBackend()
        let service = AppInstallerService(backend: backend)

        // 直接安装外部 .app
        let directResult = await service.installPackage(at: directApp, destinationDirectory: fakeAppsDest)
        #expect(directResult.succeeded)
        #expect(directResult.installedAppNames == ["QuickNote"])
        #expect(backend.copiedApps.count == 1)

        // 已位于目标目录的 .app 应跳过复制
        let alreadyInstalledApp = fakeAppsDest.appendingPathComponent("QuickNote.app", isDirectory: true)
        let skipResult = await service.installPackage(at: alreadyInstalledApp, destinationDirectory: fakeAppsDest)
        #expect(skipResult.succeeded)
        #expect(skipResult.installedAppURLs.isEmpty)
        #expect(skipResult.summaryMessage.contains("无需重复安装"))
        #expect(backend.copiedApps.count == 1)

        // 已挂载/本地安装包文件夹包含多个 .app
        let folderBundle = root.appendingPathComponent("MountedSuite", isDirectory: true)
        try FileManager.default.createDirectory(at: folderBundle, withIntermediateDirectories: true)
        try createSampleApp(named: "Alpha.app", in: folderBundle)
        try createSampleApp(named: "Beta.app", in: folderBundle)

        let folderResult = await service.installPackage(at: folderBundle, destinationDirectory: fakeAppsDest)
        #expect(folderResult.succeeded)
        #expect(folderResult.installedAppNames == ["Alpha", "Beta"])
        #expect(folderResult.summaryMessage.contains("已安装 2 个应用"))
    }

    @Test("Overwriting an existing .app trashes old version cleanly on success and rolls back atomically on failure")
    func atomicBackupSwapAndRollback() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceV2Dir = root.appendingPathComponent("SourceV2", isDirectory: true)
        let sourceV3Dir = root.appendingPathComponent("SourceV3", isDirectory: true)
        let fakeAppsDest = root.appendingPathComponent("FakeApplications", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceV2Dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceV3Dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeAppsDest, withIntermediateDirectories: true)

        // 先放一个旧版 Demo.app (v1)
        let existingApp = try createSampleApp(named: "Demo.app", in: fakeAppsDest, markerText: "v1-original")
        let newAppV2 = try createSampleApp(named: "Demo.app", in: sourceV2Dir, markerText: "v2-updated")
        let brokenAppV3 = try createSampleApp(named: "Demo.app", in: sourceV3Dir, markerText: "v3-broken")

        let backend = MockAppInstallerBackend()
        let service = AppInstallerService(backend: backend)

        // 1) 成功覆盖升级：v2 生效，旧版 v1 以干净名称 Demo.app 移入废纸篓，不残留隐藏备份目录
        let upgradeResult = await service.installPackage(at: newAppV2, destinationDirectory: fakeAppsDest)
        #expect(upgradeResult.succeeded)
        #expect(upgradeResult.installedAppNames == ["Demo"])
        #expect(backend.trashedURLs.count == 1)
        #expect(backend.trashedURLs.first?.lastPathComponent == "Demo.app")

        let versionFile = existingApp.appendingPathComponent("Contents/Resources/version.txt")
        #expect(try String(contentsOf: versionFile, encoding: .utf8) == "v2-updated")

        let leftoversAfterSuccess = try FileManager.default.contentsOfDirectory(atPath: fakeAppsDest.path)
        #expect(leftoversAfterSuccess == ["Demo.app"])

        // 2) 复制中途失败并留下半成品：应自动清理半成品并回滚恢复 v2，不触发废纸篓，也不残留隐藏目录
        backend.copyAppHandler = { _, destApp in
            try FileManager.default.createDirectory(at: destApp, withIntermediateDirectories: true)
            try Data("corrupted-partial".utf8).write(to: destApp.appendingPathComponent("partial.tmp"))
            throw AppInstallerError.commandFailed(command: "ditto", status: 1, detail: "No space left on device")
        }

        let failedResult = await service.installPackage(at: brokenAppV3, destinationDirectory: fakeAppsDest)
        #expect(!failedResult.succeeded)
        #expect(failedResult.errorMessage?.contains("No space left on device") == true)
        #expect(backend.trashedURLs.count == 1)  // 失败时不得将旧版移入废纸篓

        // 验证 v2 完好恢复，半成品已清除
        #expect(try String(contentsOf: versionFile, encoding: .utf8) == "v2-updated")
        #expect(!FileManager.default.fileExists(atPath: existingApp.appendingPathComponent("partial.tmp").path))
        let leftoversAfterFailure = try FileManager.default.contentsOfDirectory(atPath: fakeAppsDest.path)
        #expect(leftoversAfterFailure == ["Demo.app"])
    }
}
