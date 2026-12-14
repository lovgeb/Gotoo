import Foundation
import os
import Testing
@testable import GotooCore

@Suite("DiskImageEjectService Tests")
@MainActor
struct DiskImageEjectTests {

    private final class MockDiskImageEjectBackend: DiskImageEjectBackend, Sendable {
        struct State: Sendable {
            var plistResult: Result<Data, Error>
            var appContainingPaths: Set<String>
            var failureReasonByMountPath: [String: String]
            var ejectedImages: [MountedDiskImage] = []
        }

        private let state: OSAllocatedUnfairLock<State>

        init(
            plistData: Data = Data(),
            plistError: Error? = nil,
            appContainingPaths: Set<String> = [],
            failureReasonByMountPath: [String: String] = [:]
        ) {
            let result: Result<Data, Error> =
                if let plistError {
                    .failure(plistError)
                } else {
                    .success(plistData)
                }
            self.state = OSAllocatedUnfairLock(
                initialState: State(
                    plistResult: result,
                    appContainingPaths: appContainingPaths,
                    failureReasonByMountPath: failureReasonByMountPath
                )
            )
        }

        var ejectedImages: [MountedDiskImage] {
            state.withLock { $0.ejectedImages }
        }

        func fetchHdiutilInfoPlist() async throws -> Data {
            try state.withLock { try $0.plistResult.get() }
        }

        func mountPointContainsAppOrInstaller(at mountPoint: URL) -> Bool {
            let path = mountPoint.standardizedFileURL.path
            return state.withLock { $0.appContainingPaths.contains(path) }
        }

        func eject(image: MountedDiskImage) async -> String? {
            state.withLock { s in
                s.ejectedImages.append(image)
                return s.failureReasonByMountPath[image.mountPoint.path]
            }
        }
    }

    private static let realisticMultiImagePlistXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>framework</key>
            <string>710.60.3</string>
            <key>images</key>
            <array>
                <dict>
                    <key>image-path</key>
                    <string>/Users/tester/Downloads/GoogleChrome.dmg</string>
                    <key>image-type</key>
                    <string>read-only disk image</string>
                    <key>system-entities</key>
                    <array>
                        <dict>
                            <key>content-hint</key>
                            <string>GUID_partition_scheme</string>
                            <key>dev-entry</key>
                            <string>/dev/disk6</string>
                        </dict>
                        <dict>
                            <key>content-hint</key>
                            <string>Apple_HFS</string>
                            <key>dev-entry</key>
                            <string>/dev/disk6s1</string>
                            <key>mount-point</key>
                            <string>/Volumes/Chrome</string>
                            <key>volume-kind</key>
                            <string>hfs</string>
                        </dict>
                    </array>
                </dict>
                <dict>
                    <key>image-path</key>
                    <string>/Users/tester/Downloads/Cursor-universal.dmg</string>
                    <key>image-type</key>
                    <string>read-only disk image</string>
                    <key>system-entities</key>
                    <array>
                        <dict>
                            <key>content-hint</key>
                            <string>GUID_partition_scheme</string>
                            <key>dev-entry</key>
                            <string>/dev/disk7</string>
                        </dict>
                        <dict>
                            <key>content-hint</key>
                            <string>7C3457EF-0000-11AA-AA11-00306543ECAC</string>
                            <key>dev-entry</key>
                            <string>/dev/disk7s1</string>
                        </dict>
                        <dict>
                            <key>content-hint</key>
                            <string>EF57347C-0000-11AA-AA11-00306543ECAC</string>
                            <key>dev-entry</key>
                            <string>/dev/disk8</string>
                        </dict>
                        <dict>
                            <key>content-hint</key>
                            <string>41504653-0000-11AA-AA11-00306543ECAC</string>
                            <key>dev-entry</key>
                            <string>/dev/disk8s1</string>
                            <key>mount-point</key>
                            <string>/Volumes/Cursor</string>
                            <key>volume-kind</key>
                            <string>apfs</string>
                        </dict>
                    </array>
                </dict>
                <dict>
                    <key>image-path</key>
                    <string>/System/Library/AssetsV2/com_apple_MobileAsset_watchOSSimulatorRuntime/094-12229.dmg</string>
                    <key>system-entities</key>
                    <array>
                        <dict>
                            <key>content-hint</key>
                            <string>41504653-0000-11AA-AA11-00306543ECAC</string>
                            <key>dev-entry</key>
                            <string>/dev/disk5s1</string>
                            <key>mount-point</key>
                            <string>/Library/Developer/CoreSimulator/Volumes/watchOS_24R5305f</string>
                            <key>volume-kind</key>
                            <string>apfs</string>
                        </dict>
                    </array>
                </dict>
                <dict>
                    <key>image-path</key>
                    <string>/Users/tester/Downloads/SystemImage.dmg</string>
                    <key>system-entities</key>
                    <array>
                        <dict>
                            <key>dev-entry</key>
                            <string>/dev/disk9s1</string>
                            <key>mount-point</key>
                            <string>/System/Volumes/Preboot</string>
                        </dict>
                        <dict>
                            <key>dev-entry</key>
                            <string>/dev/disk9s2</string>
                            <key>mount-point</key>
                            <string>/</string>
                        </dict>
                        <dict>
                            <key>dev-entry</key>
                            <string>/dev/disk9s3</string>
                            <key>mount-point</key>
                            <string>/Volumes/.timemachine/local</string>
                        </dict>
                    </array>
                </dict>
                <dict>
                    <key>image-path</key>
                    <string>/Users/tester/Backups/PhotosBackup.sparsebundle</string>
                    <key>image-type</key>
                    <string>sparse bundle disk image</string>
                    <key>system-entities</key>
                    <array>
                        <dict>
                            <key>content-hint</key>
                            <string>Apple_APFS</string>
                            <key>dev-entry</key>
                            <string>/dev/disk10s1</string>
                            <key>mount-point</key>
                            <string>/Volumes/PhotosBackup</string>
                            <key>volume-kind</key>
                            <string>apfs</string>
                        </dict>
                    </array>
                </dict>
            </array>
        </dict>
        </plist>
        """

    @Test("parseHdiutilInfoPlist parses multi-partition DMGs and skips unsafe system mount points")
    func parseRealisticHdiutilPlist() {
        let data = Data(Self.realisticMultiImagePlistXML.utf8)
        let parsed = DiskImageEjectService.parseHdiutilInfoPlist(data)

        #expect(parsed.count == 3)

        let chrome = parsed[0]
        #expect(chrome.volumeName == "Chrome")
        #expect(chrome.mountPoint.path == "/Volumes/Chrome")
        #expect(chrome.devEntry == "/dev/disk6s1")
        #expect(chrome.imagePath == "/Users/tester/Downloads/GoogleChrome.dmg")
        #expect(chrome.containsAppOrInstaller == true)

        let cursor = parsed[1]
        #expect(cursor.volumeName == "Cursor")
        #expect(cursor.mountPoint.path == "/Volumes/Cursor")
        #expect(cursor.devEntry == "/dev/disk8s1")
        #expect(cursor.imagePath == "/Users/tester/Downloads/Cursor-universal.dmg")
        #expect(cursor.containsAppOrInstaller == true)

        let backup = parsed[2]
        #expect(backup.volumeName == "PhotosBackup")
        #expect(backup.mountPoint.path == "/Volumes/PhotosBackup")
        #expect(backup.devEntry == "/dev/disk10s1")
        #expect(backup.imagePath == "/Users/tester/Backups/PhotosBackup.sparsebundle")
        #expect(backup.containsAppOrInstaller == false)

        // Ensure no startup/system/CoreSimulator/hidden mounts leaked into results.
        let paths = Set(parsed.map(\.mountPoint.path))
        #expect(!paths.contains("/"))
        #expect(!paths.contains("/System/Volumes/Preboot"))
        #expect(!paths.contains("/Library/Developer/CoreSimulator/Volumes/watchOS_24R5305f"))
        #expect(!paths.contains("/Volumes/.timemachine/local"))
    }

    @Test("parseHdiutilInfoPlist handles empty, invalid, and non-mounted image entries cleanly")
    func parseEdgeCases() {
        #expect(DiskImageEjectService.parseHdiutilInfoPlist(Data()).isEmpty)
        #expect(DiskImageEjectService.parseHdiutilInfoPlist(Data("not a plist".utf8)).isEmpty)

        let noMountPlist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0">
            <dict>
                <key>images</key>
                <array>
                    <dict>
                        <key>image-path</key>
                        <string>/Users/tester/Downloads/Unmounted.dmg</string>
                        <key>system-entities</key>
                        <array>
                            <dict>
                                <key>dev-entry</key>
                                <string>/dev/disk12</string>
                                <key>content-hint</key>
                                <string>GUID_partition_scheme</string>
                            </dict>
                        </array>
                    </dict>
                </array>
            </dict>
            </plist>
            """
        #expect(DiskImageEjectService.parseHdiutilInfoPlist(Data(noMountPlist.utf8)).isEmpty)
    }

    @Test("listMountedAppDiskImages excludes non-app sparsebundles by default and includes them when requested or containing an app")
    func listMountedFiltering() async {
        let data = Data(Self.realisticMultiImagePlistXML.utf8)

        let defaultBackend = MockDiskImageEjectBackend(plistData: data)
        let defaultService = DiskImageEjectService(backend: defaultBackend)

        let appImages = await defaultService.listMountedAppDiskImages()
        #expect(appImages.map(\.volumeName) == ["Chrome", "Cursor"])

        let allImages = await defaultService.listMountedAppDiskImages(includeAllDiskImages: true)
        #expect(allImages.map(\.volumeName) == ["Chrome", "Cursor", "PhotosBackup"])

        // When a sparsebundle explicitly contains a .app / .pkg, it IS included by default.
        let appInSparsebundleBackend = MockDiskImageEjectBackend(
            plistData: data,
            appContainingPaths: ["/Volumes/PhotosBackup"]
        )
        let appInSparsebundleService = DiskImageEjectService(backend: appInSparsebundleBackend)
        let detectedWithPayload = await appInSparsebundleService.listMountedAppDiskImages()
        #expect(detectedWithPayload.map(\.volumeName) == ["Chrome", "Cursor", "PhotosBackup"])
    }

    @Test("ejectAllAppDiskImages returns empty report when zero app disk images are mounted")
    func ejectWhenEmpty() async {
        let onlySparsebundlePlist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0">
            <dict>
                <key>images</key>
                <array>
                    <dict>
                        <key>image-path</key>
                        <string>/Users/tester/Backups/Archive.sparsebundle</string>
                        <key>system-entities</key>
                        <array>
                            <dict>
                                <key>dev-entry</key>
                                <string>/dev/disk11s1</string>
                                <key>mount-point</key>
                                <string>/Volumes/Archive</string>
                            </dict>
                        </array>
                    </dict>
                </array>
            </dict>
            </plist>
            """
        let backend = MockDiskImageEjectBackend(plistData: Data(onlySparsebundlePlist.utf8))
        let service = DiskImageEjectService(backend: backend)

        let report = await service.ejectAllAppDiskImages()
        #expect(report.attemptedCount == 0)
        #expect(report.ejected.isEmpty)
        #expect(report.failed.isEmpty)
        #expect(report.succeeded == true)
        #expect(report.summaryMessage == "当前没有已挂载的应用程序临时磁盘")
        #expect(backend.ejectedImages.isEmpty)
    }

    @Test("ejectAllAppDiskImages ejects all matching app disk images and summarizes success")
    func ejectAllSucceed() async {
        let backend = MockDiskImageEjectBackend(plistData: Data(Self.realisticMultiImagePlistXML.utf8))
        let service = DiskImageEjectService(backend: backend)

        let report = await service.ejectAllAppDiskImages()
        #expect(report.attemptedCount == 2)
        #expect(report.ejectedCount == 2)
        #expect(report.failed.isEmpty)
        #expect(report.succeeded == true)
        #expect(report.summaryMessage == "已推出 2 个临时挂载磁盘：Chrome、Cursor")
        #expect(backend.ejectedImages.map(\.volumeName) == ["Chrome", "Cursor"])
    }

    @Test("ejectAllAppDiskImages reports partial failure cleanly without aborting remaining volumes")
    func ejectPartialFailure() async {
        let backend = MockDiskImageEjectBackend(
            plistData: Data(Self.realisticMultiImagePlistXML.utf8),
            failureReasonByMountPath: ["/Volumes/Cursor": "资源正忙"]
        )
        let service = DiskImageEjectService(backend: backend)

        let report = await service.ejectAllAppDiskImages()
        #expect(report.attemptedCount == 2)
        #expect(report.ejected.map(\.volumeName) == ["Chrome"])
        #expect(report.failed.count == 1)
        #expect(report.failed[0].image.volumeName == "Cursor")
        #expect(report.failed[0].reason == "资源正忙")
        #expect(report.succeeded == false)
        #expect(report.summaryMessage == "已推出 1 个临时挂载磁盘，1 个失败：Cursor（资源正忙）")
        #expect(backend.ejectedImages.map(\.volumeName) == ["Chrome", "Cursor"])
    }

    @Test("isAppDiskImagePath recognizes dmg, iso, cdr, and img case-insensitively while excluding sparsebundle")
    func appDiskImageExtensionMatching() {
        #expect(DiskImageEjectService.isAppDiskImagePath("/Users/tester/Downloads/App.dmg"))
        #expect(DiskImageEjectService.isAppDiskImagePath("/Users/tester/Downloads/Installer.DMG"))
        #expect(DiskImageEjectService.isAppDiskImagePath("/Users/tester/Downloads/Tool.iso"))
        #expect(DiskImageEjectService.isAppDiskImagePath("/Users/tester/Downloads/Disc.CDR"))
        #expect(DiskImageEjectService.isAppDiskImagePath("/Users/tester/Downloads/Legacy.img"))
        #expect(!DiskImageEjectService.isAppDiskImagePath("/Users/tester/Backups/Vault.sparsebundle"))
        #expect(!DiskImageEjectService.isAppDiskImagePath("/Users/tester/Backups/Vault.sparseimage"))
        #expect(!DiskImageEjectService.isAppDiskImagePath(""))
    }

    @Test("ejectAllAppDiskImages reports failure when every volume fails to eject")
    func ejectAllFail() async {
        let backend = MockDiskImageEjectBackend(
            plistData: Data(Self.realisticMultiImagePlistXML.utf8),
            failureReasonByMountPath: [
                "/Volumes/Chrome": "资源正忙",
                "/Volumes/Cursor": "权限不足",
            ]
        )
        let service = DiskImageEjectService(backend: backend)

        let report = await service.ejectAllAppDiskImages()
        #expect(report.attemptedCount == 2)
        #expect(report.ejected.isEmpty)
        #expect(report.failedCount == 2)
        #expect(report.succeeded == false)
        #expect(report.summaryMessage == "未能推出 2 个临时挂载磁盘：Chrome、Cursor")
    }

    @Test("ejectAllAppDiskImages reports failure when hdiutil info fails")
    func ejectHandlesPlistFetchError() async {
        let backend = MockDiskImageEjectBackend(
            plistError: DiskImageEjectError.commandFailed("hdiutil 不可用")
        )
        let service = DiskImageEjectService(backend: backend)

        let report = await service.ejectAllAppDiskImages()
        #expect(report.attemptedCount == 0)
        #expect(report.succeeded == false)
        #expect(report.summaryMessage.contains("hdiutil 不可用"))
    }

    @Test("Safety guard rejects root, System, non-Volumes paths, and refuses system backend eject")
    func safetyGuards() async {
        #expect(!DiskImageEjectService.isSafeVolumeMountPoint(URL(fileURLWithPath: "/")))
        #expect(!DiskImageEjectService.isSafeVolumeMountPoint(URL(fileURLWithPath: "/System")))
        #expect(!DiskImageEjectService.isSafeVolumeMountPoint(URL(fileURLWithPath: "/System/Volumes/Data")))
        #expect(!DiskImageEjectService.isSafeVolumeMountPoint(URL(fileURLWithPath: "/Volumes")))
        #expect(!DiskImageEjectService.isSafeVolumeMountPoint(URL(fileURLWithPath: "/Volumes/..")))
        #expect(!DiskImageEjectService.isSafeVolumeMountPoint(URL(fileURLWithPath: "/Volumes/.timemachine/snap")))
        #expect(!DiskImageEjectService.isSafeVolumeMountPoint(URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Volumes/iOS")))
        #expect(DiskImageEjectService.isSafeVolumeMountPoint(URL(fileURLWithPath: "/Volumes/Google Chrome")))

        // Defense-in-depth: even if invoked directly on SystemDiskImageEjectBackend with `/`, it refuses immediately.
        let unsafeImage = MountedDiskImage(
            volumeName: "Root",
            mountPoint: URL(fileURLWithPath: "/"),
            devEntry: "/dev/disk1s1",
            imagePath: "/fake.dmg",
            containsAppOrInstaller: true
        )
        let errorMessage = await SystemDiskImageEjectBackend().eject(image: unsafeImage)
        #expect(errorMessage != nil)
    }

    @Test("SystemDiskImageEjectBackend detects .app, .pkg, and .mpkg while ignoring symlinks and hidden entries")
    func directoryContainsAppOrInstallerDetection() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("gotoo-disk-eject-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // Empty or docs-only directory -> false
        try Data("readme".utf8).write(to: root.appendingPathComponent("README.txt"))
        try fm.createDirectory(at: root.appendingPathComponent(".Hidden.app", isDirectory: true), withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: root.appendingPathComponent("Applications"),
            withDestinationURL: URL(fileURLWithPath: "/Applications")
        )
        #expect(SystemDiskImageEjectBackend.directoryContainsAppOrInstaller(at: root) == false)

        // Adding a .pkg -> true
        let pkgURL = root.appendingPathComponent("Installer.pkg")
        try Data("pkg".utf8).write(to: pkgURL)
        #expect(SystemDiskImageEjectBackend.directoryContainsAppOrInstaller(at: root) == true)
        try fm.removeItem(at: pkgURL)

        // Adding a .app bundle -> true
        let appURL = root.appendingPathComponent("Sample.app", isDirectory: true)
        try fm.createDirectory(at: appURL, withIntermediateDirectories: true)
        #expect(SystemDiskImageEjectBackend.directoryContainsAppOrInstaller(at: root) == true)
    }
}
