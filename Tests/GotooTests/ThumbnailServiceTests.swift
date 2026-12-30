import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import GotooCore

@Suite("ThumbnailService Per-File Icon Cache")
@MainActor
struct ThumbnailServiceTests {

    private func makeStubImage(label: String, size: CGFloat = 32) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size))
        image.accessibilityDescription = label
        return image
    }

    private func makePackageEntry(
        name: String,
        directory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        modificationDate: Date? = Date(timeIntervalSince1970: 1_700_000_000),
        fileSize: Int64? = 4096
    ) -> FileEntry {
        FileEntry(
            url: directory.appendingPathComponent(name, isDirectory: true),
            isDirectory: true,
            isPackage: true,
            fileSize: fileSize,
            modificationDate: modificationDate
        )
    }

    private func makeExtensionlessEntry(
        name: String,
        directory: URL = URL(fileURLWithPath: "/usr/bin", isDirectory: true),
        modificationDate: Date? = Date(timeIntervalSince1970: 1_700_000_000),
        fileSize: Int64? = 16_384
    ) -> FileEntry {
        FileEntry(
            url: directory.appendingPathComponent(name, isDirectory: false),
            isDirectory: false,
            isPackage: false,
            fileSize: fileSize,
            modificationDate: modificationDate
        )
    }

    @Test("Repeated immediateIcon calls hit fileIconCache for unchanged packages and extensionless files")
    func repeatedCallsHitFileIconCache() {
        var fileLookups: [String] = []
        let service = ThumbnailService(
            fileIconProvider: { path in
                fileLookups.append(path)
                return self.makeStubImage(label: "icon:\(path)#\(fileLookups.count)")
            },
            typeIconProvider: { ut in
                self.makeStubImage(label: "type:\(ut.identifier)")
            }
        )

        let appEntry = makePackageEntry(name: "Safari.app")
        let binEntry = makeExtensionlessEntry(name: "git")

        let firstApp = service.immediateIcon(for: appEntry, size: 24)
        let secondApp = service.immediateIcon(for: appEntry, size: 24)
        #expect(firstApp === secondApp)
        #expect(firstApp.size == NSSize(width: 24, height: 24))
        #expect(fileLookups.count == 1)

        let firstBin = service.immediateIcon(for: binEntry, size: 16)
        let secondBin = service.immediateIcon(for: binEntry, size: 16)
        #expect(firstBin === secondBin)
        #expect(firstBin.size == NSSize(width: 16, height: 16))
        #expect(fileLookups.count == 2)

        // Different size uses a separate cache entry.
        let largeApp = service.immediateIcon(for: appEntry, size: 48)
        #expect(largeApp !== firstApp)
        #expect(largeApp.size == NSSize(width: 48, height: 48))
        #expect(fileLookups.count == 3)
    }

    @Test("Two different app bundles in the same directory get distinct cache keys and never share icons")
    func distinctPackagesNeverShareIcons() {
        var lookupCount = 0
        let service = ThumbnailService(
            fileIconProvider: { path in
                lookupCount += 1
                return self.makeStubImage(label: "pkg:\(URL(fileURLWithPath: path).lastPathComponent)")
            },
            typeIconProvider: { _ in self.makeStubImage(label: "type") }
        )

        let appA = makePackageEntry(name: "Alpha.app")
        let appB = makePackageEntry(name: "Beta.app")

        let keyA = ThumbnailService.fileIconCacheKey(for: appA, size: 32)
        let keyB = ThumbnailService.fileIconCacheKey(for: appB, size: 32)
        #expect(keyA != keyB)

        let iconA = service.immediateIcon(for: appA, size: 32)
        let iconB = service.immediateIcon(for: appB, size: 32)

        #expect(lookupCount == 2)
        #expect(iconA !== iconB)
        #expect(iconA.accessibilityDescription == "pkg:Alpha.app")
        #expect(iconB.accessibilityDescription == "pkg:Beta.app")

        // Subsequent lookups still return each bundle's own cached icon with zero new lookups.
        #expect(service.immediateIcon(for: appA, size: 32) === iconA)
        #expect(service.immediateIcon(for: appB, size: 32) === iconB)
        #expect(lookupCount == 2)
    }

    @Test("Updated modificationDate or fileSize misses stale cache entry and fetches updated icon")
    func metadataChangeInvalidatesCacheEntry() {
        var generation = 0
        let service = ThumbnailService(
            fileIconProvider: { _ in
                generation += 1
                return self.makeStubImage(label: "gen-\(generation)")
            },
            typeIconProvider: { _ in self.makeStubImage(label: "type") }
        )

        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let v1 = makePackageEntry(name: "Xcode.app", modificationDate: baseDate, fileSize: 1000)
        let v2Mtime = makePackageEntry(name: "Xcode.app", modificationDate: baseDate.addingTimeInterval(5), fileSize: 1000)
        let v3Size = makePackageEntry(name: "Xcode.app", modificationDate: baseDate.addingTimeInterval(5), fileSize: 2000)

        let iconV1 = service.immediateIcon(for: v1, size: 32)
        #expect(iconV1.accessibilityDescription == "gen-1")
        #expect(service.immediateIcon(for: v1, size: 32) === iconV1)
        #expect(generation == 1)

        let iconV2 = service.immediateIcon(for: v2Mtime, size: 32)
        #expect(iconV2 !== iconV1)
        #expect(iconV2.accessibilityDescription == "gen-2")
        #expect(generation == 2)

        let iconV3 = service.immediateIcon(for: v3Size, size: 32)
        #expect(iconV3 !== iconV2)
        #expect(iconV3.accessibilityDescription == "gen-3")
        #expect(generation == 3)

        // Same behavior for extensionless files.
        let binV1 = makeExtensionlessEntry(name: "curl", modificationDate: baseDate, fileSize: 500)
        let binV2 = makeExtensionlessEntry(name: "curl", modificationDate: baseDate.addingTimeInterval(1), fileSize: 500)
        let binIcon1 = service.immediateIcon(for: binV1, size: 16)
        let binIcon2 = service.immediateIcon(for: binV2, size: 16)
        #expect(binIcon1 !== binIcon2)
        #expect(generation == 5)
    }

    @Test("Populating fileIconCache with more than 512 extensionless files does not evict shared iconCache entries")
    func fileIconCacheIsIsolatedFromSharedIconCache() {
        var fileLookupCount = 0
        var typeLookupCount = 0
        let service = ThumbnailService(
            fileIconProvider: { path in
                fileLookupCount += 1
                return self.makeStubImage(label: "file:\(path)")
            },
            typeIconProvider: { ut in
                typeLookupCount += 1
                return self.makeStubImage(label: "type:\(ut.identifier)")
            }
        )

        #expect(service.fileIconCountLimit == ThumbnailService.defaultFileIconCountLimit)
        #expect(service.fileIconTotalCostLimit == ThumbnailService.defaultFileIconTotalCostLimit)

        let txtEntry = FileEntry(url: URL(fileURLWithPath: "/tmp/notes.txt"), isDirectory: false)
        let folderEntry = FileEntry(url: URL(fileURLWithPath: "/tmp/PlainDir", isDirectory: true), isDirectory: true)

        let cachedTxt = service.immediateIcon(for: txtEntry, size: 16)
        let cachedFolder = service.immediateIcon(for: folderEntry, size: 16)
        #expect(typeLookupCount == 2)

        // Populate fileIconCache with 600 distinct extensionless files (> iconCache.countLimit of 512).
        for idx in 0..<600 {
            let entry = makeExtensionlessEntry(name: "tool-\(idx)")
            _ = service.immediateIcon(for: entry, size: 16)
        }
        #expect(fileLookupCount == 600)

        // Shared extension and folder icons must still be cached in iconCache with zero new type lookups.
        let txtAfter = service.immediateIcon(for: txtEntry, size: 16)
        let folderAfter = service.immediateIcon(for: folderEntry, size: 16)
        #expect(txtAfter === cachedTxt)
        #expect(folderAfter === cachedFolder)
        #expect(typeLookupCount == 2)
    }

    @Test("clearFolderAppearanceCache, invalidateFolderAppearance, and invalidateFileIcons clear expected entries")
    func invalidationMethodsClearCachedEntries() {
        var lookupCount = 0
        let service = ThumbnailService(
            fileIconProvider: { path in
                lookupCount += 1
                return self.makeStubImage(label: "file:\(path)#\(lookupCount)")
            },
            typeIconProvider: { _ in self.makeStubImage(label: "type") }
        )

        let appA = makePackageEntry(name: "AppA.app")
        let appB = makePackageEntry(name: "AppB.app")

        let firstA = service.immediateIcon(for: appA, size: 24)
        let firstB = service.immediateIcon(for: appB, size: 24)
        #expect(lookupCount == 2)

        // Targeted invalidation clears only appA and preserves appB.
        service.invalidateFileIcons(for: [appA.url])
        let refreshedA = service.immediateIcon(for: appA, size: 24)
        let stillCachedB = service.immediateIcon(for: appB, size: 24)
        #expect(refreshedA !== firstA)
        #expect(stillCachedB === firstB)
        #expect(lookupCount == 3)

        // invalidateFolderAppearance clears fileIconCache.
        service.invalidateFolderAppearance(for: [appA.url])
        let afterFolderInvA = service.immediateIcon(for: appA, size: 24)
        let afterFolderInvB = service.immediateIcon(for: appB, size: 24)
        #expect(afterFolderInvA !== refreshedA)
        #expect(afterFolderInvB !== firstB)
        #expect(lookupCount == 5)

        // clearFolderAppearanceCache clears fileIconCache.
        service.clearFolderAppearanceCache()
        let afterClearA = service.immediateIcon(for: appA, size: 24)
        #expect(afterClearA !== afterFolderInvA)
        #expect(lookupCount == 6)
    }

    @Test("Remote entries preserve existing non-file behavior")
    func remoteEntriesPreserveExistingBehavior() {
        var fileLookupCount = 0
        var typeLookupCount = 0
        let service = ThumbnailService(
            fileIconProvider: { _ in
                fileLookupCount += 1
                return self.makeStubImage(label: "file")
            },
            typeIconProvider: { ut in
                typeLookupCount += 1
                return self.makeStubImage(label: "type:\(ut.identifier)")
            }
        )

        let remoteExt = FileEntry(
            url: URL(string: "sftp://example.com/archive/readme.md")!,
            isDirectory: false,
            isRemote: true
        )
        let remoteBin = FileEntry(
            url: URL(string: "sftp://example.com/usr/bin/tool")!,
            isDirectory: false,
            isRemote: true
        )

        let firstRemoteExt = service.immediateIcon(for: remoteExt, size: 16)
        let secondRemoteExt = service.immediateIcon(for: remoteExt, size: 16)
        #expect(firstRemoteExt === secondRemoteExt)
        #expect(typeLookupCount == 1)
        #expect(fileLookupCount == 0)

        let remoteBinIcon = service.immediateIcon(for: remoteBin, size: 16)
        #expect(remoteBinIcon.size == NSSize(width: 16, height: 16))
        #expect(fileLookupCount == 0)
    }

    @Test("Benchmark: repeated lookups across 500 packages and extensionless files avoid repeated workspace icon calls")
    func benchmarkRepeatedPerFileIconLookups() {
        var workspaceLookupCount = 0
        let service = ThumbnailService(
            fileIconProvider: { path in
                workspaceLookupCount += 1
                return NSWorkspace.shared.icon(forFile: path)
            }
        )

        let entries: [FileEntry] = (0..<500).map { idx in
            if idx.isMultiple(of: 2) {
                return makePackageEntry(name: "App\(idx).app")
            } else {
                return makeExtensionlessEntry(name: "bin_\(idx)")
            }
        }

        let clock = ContinuousClock()
        let uncachedDuration = clock.measure {
            for entry in entries {
                _ = service.immediateIcon(for: entry, size: 24)
            }
        }
        #expect(workspaceLookupCount == 500)

        let cachedDuration = clock.measure {
            for entry in entries {
                _ = service.immediateIcon(for: entry, size: 24)
            }
        }
        #expect(workspaceLookupCount == 500)
        #expect(cachedDuration < uncachedDuration)
    }
}
