import AppKit
import CoreServices
import Foundation
import GotooAI

/// Safety tier grouping reclaimable items in Smart Clean.
public enum SmartCleanTier: String, CaseIterable, Sendable {
    case safeToClear
    case yourCall

    public var isSelectedByDefault: Bool {
        switch self {
        case .safeToClear: return true
        case .yourCall: return false
        }
    }

    public var localizedTitle: String {
        switch self {
        case .safeToClear:
            return GotooL10n.text("smartClean.tier.safeToClear", defaultValue: "Safe to clear")
        case .yourCall:
            return GotooL10n.text("smartClean.tier.yourCall", defaultValue: "Your call")
        }
    }

    public var localizedSubtitle: String {
        switch self {
        case .safeToClear:
            return GotooL10n.text(
                "smartClean.tier.safeToClear.subtitle",
                defaultValue: "Rebuildable developer caches — automatically regenerated on demand"
            )
        case .yourCall:
            return GotooL10n.text(
                "smartClean.tier.yourCall.subtitle",
                defaultValue: "Review before cleaning — unchecked by default"
            )
        }
    }
}

/// Reclaimable storage category scanned by Smart Clean.
public enum SmartCleanCategoryKind: String, CaseIterable, Sendable {
    case xcodeDerivedData
    case npmCache
    case homebrewCache
    case developerCaches
    case redundantInstallers
    case duplicateFiles
    case mailAttachments
    case appLeftovers
    case bigStaleFiles
    case unusedApps
    case screenRecordings
    case oldDownloads
    case staleNodeModules

    public var tier: SmartCleanTier {
        switch self {
        case .xcodeDerivedData, .npmCache, .homebrewCache, .developerCaches:
            return .safeToClear
        case .redundantInstallers,
            .duplicateFiles,
            .mailAttachments,
            .appLeftovers,
            .bigStaleFiles,
            .unusedApps,
            .screenRecordings,
            .oldDownloads,
            .staleNodeModules:
            return .yourCall
        }
    }

    public var symbolName: String {
        switch self {
        case .xcodeDerivedData: return "hammer.fill"
        case .npmCache: return "shippingbox.fill"
        case .homebrewCache: return "mug.fill"
        case .developerCaches: return "wrench.and.screwdriver.fill"
        case .redundantInstallers: return "opticaldiscdrive.fill"
        case .duplicateFiles: return "square.on.square.dashed"
        case .mailAttachments: return "paperclip"
        case .appLeftovers: return "folder.badge.questionmark"
        case .bigStaleFiles: return "doc.badge.clock"
        case .unusedApps: return "app.dashed"
        case .screenRecordings: return "record.circle"
        case .oldDownloads: return "arrow.down.circle.fill"
        case .staleNodeModules: return "shippingbox.and.arrow.backward.fill"
        }
    }

    public var localizedTitle: String {
        switch self {
        case .xcodeDerivedData:
            return GotooL10n.text("smartClean.category.xcodeDerivedData", defaultValue: "Xcode DerivedData")
        case .npmCache:
            return GotooL10n.text("smartClean.category.npmCache", defaultValue: "npm Cache")
        case .homebrewCache:
            return GotooL10n.text("smartClean.category.homebrewCache", defaultValue: "Homebrew Cache")
        case .developerCaches:
            return GotooL10n.text("smartClean.category.developerCaches", defaultValue: "Other Developer Caches")
        case .redundantInstallers:
            return GotooL10n.text("smartClean.category.redundantInstallers", defaultValue: "Redundant Installers (.dmg)")
        case .duplicateFiles:
            return GotooL10n.text("smartClean.category.duplicateFiles", defaultValue: "Duplicate Files")
        case .mailAttachments:
            return GotooL10n.text("smartClean.category.mailAttachments", defaultValue: "Mail Attachments")
        case .appLeftovers:
            return GotooL10n.text("smartClean.category.appLeftovers", defaultValue: "App Leftovers")
        case .bigStaleFiles:
            return GotooL10n.text("smartClean.category.bigStaleFiles", defaultValue: "Big Stale Files")
        case .unusedApps:
            return GotooL10n.text("smartClean.category.unusedApps", defaultValue: "Unused Apps")
        case .screenRecordings:
            return GotooL10n.text("smartClean.category.screenRecordings", defaultValue: "Screen Recordings")
        case .oldDownloads:
            return GotooL10n.text("smartClean.category.oldDownloads", defaultValue: "Old Downloads")
        case .staleNodeModules:
            return GotooL10n.text("smartClean.category.staleNodeModules", defaultValue: "Stale node_modules")
        }
    }

    public var localizedDescription: String {
        switch self {
        case .xcodeDerivedData:
            return GotooL10n.text(
                "smartClean.category.xcodeDerivedData.desc",
                defaultValue: "Xcode build products and indexes in ~/Library/Developer/Xcode/DerivedData"
            )
        case .npmCache:
            return GotooL10n.text(
                "smartClean.category.npmCache.desc",
                defaultValue: "Downloaded Node.js package cache in ~/.npm"
            )
        case .homebrewCache:
            return GotooL10n.text(
                "smartClean.category.homebrewCache.desc",
                defaultValue: "Downloaded Homebrew formula bottles in ~/Library/Caches/Homebrew"
            )
        case .developerCaches:
            return GotooL10n.text(
                "smartClean.category.developerCaches.desc",
                defaultValue: "SwiftPM, CocoaPods, Cargo, Gradle, Yarn, pip, and Go build caches"
            )
        case .redundantInstallers:
            return GotooL10n.text(
                "smartClean.category.redundantInstallers.desc",
                defaultValue: "Disk images in Downloads whose apps are already installed"
            )
        case .duplicateFiles:
            return GotooL10n.text(
                "smartClean.category.duplicateFiles.desc",
                defaultValue: "Duplicate files detected by byte hash and visual similarity"
            )
        case .mailAttachments:
            return GotooL10n.text(
                "smartClean.category.mailAttachments.desc",
                defaultValue: "Cached Mail Downloads attachments — edited files are held apart"
            )
        case .appLeftovers:
            return GotooL10n.text(
                "smartClean.category.appLeftovers.desc",
                defaultValue: "Orphaned ~/Library folders untouched for 3+ months with no installed app"
            )
        case .bigStaleFiles:
            return GotooL10n.text(
                "smartClean.category.bigStaleFiles.desc",
                defaultValue: "Files over 500 MB untouched for 6+ months"
            )
        case .unusedApps:
            return GotooL10n.text(
                "smartClean.category.unusedApps.desc",
                defaultValue: "Installed apps unopened for 6+ months"
            )
        case .screenRecordings:
            return GotooL10n.text(
                "smartClean.category.screenRecordings.desc",
                defaultValue: "Screen recordings older than 30 days"
            )
        case .oldDownloads:
            return GotooL10n.text(
                "smartClean.category.oldDownloads.desc",
                defaultValue: "Items in ~/Downloads untouched for 90+ days"
            )
        case .staleNodeModules:
            return GotooL10n.text(
                "smartClean.category.staleNodeModules.desc",
                defaultValue: "Project node_modules directories untouched for 6+ months"
            )
        }
    }
}

/// Single reclaimable file or directory discovered during a Smart Clean scan.
public struct SmartCleanItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let url: URL
    public let displayName: String
    public let detail: String
    public let sizeBytes: Int64
    public let itemCount: Int
    public let isDirectory: Bool
    public let allowPackageRoot: Bool
    public let tier: SmartCleanTier
    public let categoryKind: SmartCleanCategoryKind
    public var isSelected: Bool
    public let matchedInstalledAppName: String?
    public let isHeldApart: Bool
    public let heldApartReason: String?

    public init(
        url: URL,
        displayName: String,
        detail: String,
        sizeBytes: Int64,
        itemCount: Int = 1,
        isDirectory: Bool,
        allowPackageRoot: Bool = false,
        tier: SmartCleanTier,
        categoryKind: SmartCleanCategoryKind,
        isSelected: Bool,
        matchedInstalledAppName: String? = nil,
        isHeldApart: Bool = false,
        heldApartReason: String? = nil
    ) {
        let standardized = url.standardizedFileURL
        self.id = standardized.path
        self.url = standardized
        self.displayName = displayName
        self.detail = detail
        self.sizeBytes = max(0, sizeBytes)
        self.itemCount = max(1, itemCount)
        self.isDirectory = isDirectory
        self.allowPackageRoot = allowPackageRoot
        self.tier = tier
        self.categoryKind = categoryKind
        self.isSelected = isSelected
        self.matchedInstalledAppName = matchedInstalledAppName
        self.isHeldApart = isHeldApart
        self.heldApartReason = heldApartReason
    }
}

/// Categorized group of reclaimable items in Smart Clean.
public struct SmartCleanCategory: Identifiable, Sendable, Equatable {
    public let kind: SmartCleanCategoryKind
    public let tier: SmartCleanTier
    public var items: [SmartCleanItem]
    public var isExpanded: Bool

    public var id: String { kind.rawValue }
    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.sizeBytes } }
    public var selectedBytes: Int64 { items.filter(\.isSelected).reduce(0) { $0 + $1.sizeBytes } }
    public var selectedCount: Int { items.filter(\.isSelected).count }
    public var selectableItems: [SmartCleanItem] { items.filter { !$0.isHeldApart } }
    public var allSelected: Bool {
        let pool = selectableItems
        if !pool.isEmpty {
            return pool.allSatisfy(\.isSelected)
        }
        return !items.isEmpty && items.allSatisfy(\.isSelected)
    }
    public var someSelected: Bool { items.contains(where: \.isSelected) }

    public init(
        kind: SmartCleanCategoryKind,
        items: [SmartCleanItem],
        isExpanded: Bool = false
    ) {
        self.kind = kind
        self.tier = kind.tier
        self.items = items
        self.isExpanded = isExpanded
    }
}

/// Disk volume capacity breakdown for the Smart Clean segmented bar.
public struct SmartCleanVolumeBreakdown: Sendable, Equatable {
    public let volumeURL: URL
    public let totalBytes: Int64
    public let availableBytes: Int64
    public let usedBytes: Int64
    public let safeReclaimableBytes: Int64
    public let yourCallReclaimableBytes: Int64
    public let trashBytes: Int64

    public var systemAndAppsBytes: Int64 {
        max(0, usedBytes - safeReclaimableBytes - yourCallReclaimableBytes - trashBytes)
    }

    public init(
        volumeURL: URL,
        totalBytes: Int64,
        availableBytes: Int64,
        safeReclaimableBytes: Int64,
        yourCallReclaimableBytes: Int64,
        trashBytes: Int64 = 0
    ) {
        self.volumeURL = volumeURL
        let clampedTotal = max(0, totalBytes)
        let clampedAvail = min(clampedTotal, max(0, availableBytes))
        self.totalBytes = clampedTotal
        self.availableBytes = clampedAvail
        self.usedBytes = max(0, clampedTotal - clampedAvail)
        self.safeReclaimableBytes = max(0, safeReclaimableBytes)
        self.yourCallReclaimableBytes = max(0, yourCallReclaimableBytes)
        self.trashBytes = max(0, trashBytes)
    }
}

/// Complete output of a Smart Clean scan.
public struct SmartCleanScanResult: Sendable, Equatable {
    public let volume: SmartCleanVolumeBreakdown
    public let categories: [SmartCleanCategory]
    public let scannedAt: Date
    public let wasCancelled: Bool

    public init(
        volume: SmartCleanVolumeBreakdown,
        categories: [SmartCleanCategory],
        scannedAt: Date = Date(),
        wasCancelled: Bool = false
    ) {
        self.volume = volume
        self.categories = categories
        self.scannedAt = scannedAt
        self.wasCancelled = wasCancelled
    }
}

/// Pair of original path and resulting Trash path recorded during Smart Clean execution.
public struct SmartCleanTrashedPair: Sendable, Equatable {
    public let original: URL
    public let trashed: URL

    public init(original: URL, trashed: URL) {
        self.original = original
        self.trashed = trashed
    }
}

/// Execution summary returned after moving selected Smart Clean items to Trash.
public struct SmartCleanCleanupResult: Sendable, Equatable {
    public let trashedPairs: [SmartCleanTrashedPair]
    public let reclaimedBytes: Int64
    public let skippedPaths: [String]
    public let failures: [FileService.PartialTrashFailure]
    public let errorMessage: String?

    public var didSucceed: Bool { errorMessage == nil && failures.isEmpty }

    public init(
        trashedPairs: [SmartCleanTrashedPair],
        reclaimedBytes: Int64,
        skippedPaths: [String] = [],
        failures: [FileService.PartialTrashFailure] = [],
        errorMessage: String? = nil
    ) {
        self.trashedPairs = trashedPairs
        self.reclaimedBytes = max(0, reclaimedBytes)
        self.skippedPaths = skippedPaths
        self.failures = failures
        if let errorMessage, !errorMessage.isEmpty {
            self.errorMessage = errorMessage
        } else if !failures.isEmpty {
            self.errorMessage = failures.map(\.message).joined(separator: "\n")
        } else {
            self.errorMessage = nil
        }
    }
}

/// Spotlight query category supported by `SmartCleanEnvironment.spotlightQueryProvider`.
public enum SmartCleanSpotlightQueryKind: String, Sendable {
    case bigStaleFiles
    case unusedApps
    case screenRecordings
}

/// Normalized Spotlight metadata item returned by `SmartCleanEnvironment.spotlightQueryProvider`.
public struct SmartCleanSpotlightRecord: Sendable, Equatable {
    public let url: URL
    public let sizeBytes: Int64?
    public let lastUsedDate: Date?
    public let contentModificationDate: Date?
    public let usedDates: [Date]
    public let isScreenCapture: Bool

    public init(
        url: URL,
        sizeBytes: Int64? = nil,
        lastUsedDate: Date? = nil,
        contentModificationDate: Date? = nil,
        usedDates: [Date] = [],
        isScreenCapture: Bool = false
    ) {
        self.url = url.standardizedFileURL
        self.sizeBytes = sizeBytes
        self.lastUsedDate = lastUsedDate
        self.contentModificationDate = contentModificationDate
        self.usedDates = usedDates
        self.isScreenCapture = isScreenCapture
    }
}

/// File timestamps used to evaluate age and edited-after-open status for Mail attachments.
public struct SmartCleanFileDates: Sendable, Equatable {
    public let creationDate: Date?
    public let modificationDate: Date?
    public let firstOpenDate: Date?
    public let lastUsedDate: Date?

    public init(
        creationDate: Date? = nil,
        modificationDate: Date? = nil,
        firstOpenDate: Date? = nil,
        lastUsedDate: Date? = nil
    ) {
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.firstOpenDate = firstOpenDate
        self.lastUsedDate = lastUsedDate
    }
}

/// Injectable filesystem and sizing environment so unit tests never mutate user caches or `/Applications`.
public struct SmartCleanEnvironment: Sendable {
    public typealias VolumeCapacityProvider = @Sendable (URL) -> (available: Int64, total: Int64)?
    public typealias TrashExecutor = @Sendable ([URL]) -> FileService.PartialTrashResult
    public typealias NowProvider = @Sendable () -> Date
    public typealias SpotlightQueryProvider = @Sendable (SmartCleanSpotlightQueryKind, SmartCleanEnvironment) async -> [SmartCleanSpotlightRecord]?
    public typealias FileDatesProvider = @Sendable (URL) -> SmartCleanFileDates
    public typealias IsXcodeRunningProvider = @Sendable () -> Bool
    public typealias TrashSizeProvider = @Sendable () -> Int64

    public let homeDirectory: URL
    public let downloadsDirectory: URL
    public let managedApplicationsDirectories: [URL]
    public let volumeTargetURL: URL
    public let duplicateScanDirectories: [URL]
    public let mailDownloadsDirectories: [URL]
    public let screenRecordingsDirectories: [URL]
    public let projectSearchDirectories: [URL]
    public let selfBundleURL: URL?
    public let selfBundleIdentifier: String?
    public let bigStaleFileMinBytes: Int64
    public let nowProvider: NowProvider
    public let spotlightQueryProvider: SpotlightQueryProvider
    public let fileDatesProvider: FileDatesProvider
    public let volumeCapacityProvider: VolumeCapacityProvider
    public let directorySizeCache: DirectorySizeCache
    public let trashExecutor: TrashExecutor
    public let isXcodeRunningProvider: IsXcodeRunningProvider
    public let trashSizeProvider: TrashSizeProvider

    public static var live: SmartCleanEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let downloads = home.appendingPathComponent("Downloads", isDirectory: true)
        return SmartCleanEnvironment(
            homeDirectory: home,
            downloadsDirectory: downloads,
            managedApplicationsDirectories: [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                home.appendingPathComponent("Applications", isDirectory: true),
                URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            ],
            volumeTargetURL: home,
            duplicateScanDirectories: [downloads],
            mailDownloadsDirectories: [
                home.appendingPathComponent("Library/Containers/com.apple.mail/Data/Library/Mail Downloads", isDirectory: true),
                home.appendingPathComponent("Library/Mail Downloads", isDirectory: true),
            ],
            screenRecordingsDirectories: [
                home.appendingPathComponent("Desktop", isDirectory: true),
                home.appendingPathComponent("Movies", isDirectory: true),
                downloads,
            ],
            projectSearchDirectories: [home],
            selfBundleURL: Bundle.main.bundleURL.standardizedFileURL,
            selfBundleIdentifier: Bundle.main.bundleIdentifier,
            bigStaleFileMinBytes: 500_000_000,
            nowProvider: { Date() },
            spotlightQueryProvider: { kind, env in
                await SmartCleanService.runLiveSpotlightQuery(kind: kind, environment: env)
            },
            fileDatesProvider: { url in SmartCleanService.readLiveFileDates(for: url) },
            volumeCapacityProvider: { url in FileService.volumeCapacityInfo(for: url) },
            directorySizeCache: .shared,
            trashExecutor: { urls in FileService.trashURLsReturningPartialResult(urls) },
            isXcodeRunningProvider: {
                NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dt.Xcode").contains { !$0.isTerminated }
            },
            trashSizeProvider: { SmartCleanService.measureLiveTrashSize() }
        )
    }

    public init(
        homeDirectory: URL,
        downloadsDirectory: URL? = nil,
        managedApplicationsDirectories: [URL]? = nil,
        volumeTargetURL: URL? = nil,
        duplicateScanDirectories: [URL]? = nil,
        mailDownloadsDirectories: [URL]? = nil,
        screenRecordingsDirectories: [URL]? = nil,
        projectSearchDirectories: [URL]? = nil,
        selfBundleURL: URL? = nil,
        selfBundleIdentifier: String? = nil,
        bigStaleFileMinBytes: Int64 = 500_000_000,
        nowProvider: @escaping NowProvider = { Date() },
        spotlightQueryProvider: @escaping SpotlightQueryProvider = { _, _ in nil },
        fileDatesProvider: @escaping FileDatesProvider = { url in SmartCleanService.readLiveFileDates(for: url) },
        volumeCapacityProvider: @escaping VolumeCapacityProvider = { url in FileService.volumeCapacityInfo(for: url) },
        directorySizeCache: DirectorySizeCache = .shared,
        trashExecutor: @escaping TrashExecutor = { urls in FileService.trashURLsReturningPartialResult(urls) },
        isXcodeRunningProvider: @escaping IsXcodeRunningProvider = { false },
        trashSizeProvider: @escaping TrashSizeProvider = { 0 }
    ) {
        let stdHome = homeDirectory.standardizedFileURL
        let stdDownloads = (downloadsDirectory ?? stdHome.appendingPathComponent("Downloads", isDirectory: true)).standardizedFileURL
        self.homeDirectory = stdHome
        self.downloadsDirectory = stdDownloads
        self.managedApplicationsDirectories =
            (managedApplicationsDirectories ?? [
                stdHome.appendingPathComponent("Applications", isDirectory: true)
            ]).map(\.standardizedFileURL)
        self.volumeTargetURL = (volumeTargetURL ?? stdHome).standardizedFileURL
        self.duplicateScanDirectories = (duplicateScanDirectories ?? [stdDownloads]).map(\.standardizedFileURL)
        self.mailDownloadsDirectories =
            (mailDownloadsDirectories ?? [
                stdHome.appendingPathComponent("Library/Containers/com.apple.mail/Data/Library/Mail Downloads", isDirectory: true),
                stdHome.appendingPathComponent("Library/Mail Downloads", isDirectory: true),
            ]).map(\.standardizedFileURL)
        self.screenRecordingsDirectories =
            (screenRecordingsDirectories ?? [
                stdHome.appendingPathComponent("Desktop", isDirectory: true),
                stdHome.appendingPathComponent("Movies", isDirectory: true),
                stdDownloads,
            ]).map(\.standardizedFileURL)
        self.projectSearchDirectories = (projectSearchDirectories ?? [stdHome]).map(\.standardizedFileURL)
        self.selfBundleURL = selfBundleURL?.standardizedFileURL
        self.selfBundleIdentifier = selfBundleIdentifier
        self.bigStaleFileMinBytes = max(1, bigStaleFileMinBytes)
        self.nowProvider = nowProvider
        self.spotlightQueryProvider = spotlightQueryProvider
        self.fileDatesProvider = fileDatesProvider
        self.volumeCapacityProvider = volumeCapacityProvider
        self.directorySizeCache = directorySizeCache
        self.trashExecutor = trashExecutor
        self.isXcodeRunningProvider = isXcodeRunningProvider
        self.trashSizeProvider = trashSizeProvider
    }
}

/// Scans rebuildable developer caches, redundant `.dmg` installers, and duplicate files,
/// and performs Trash-first cleanup with `UndoService` batch recording.
public enum SmartCleanService {

    private struct CacheSpec: Sendable {
        let categoryKind: SmartCleanCategoryKind
        let displayName: String
        let relativePath: String
        let expandDirectChildren: Bool
        let requiresXcodeClosed: Bool
    }

    private static let developerCacheSpecs: [CacheSpec] = [
        CacheSpec(
            categoryKind: .xcodeDerivedData,
            displayName: "Xcode DerivedData",
            relativePath: "Library/Developer/Xcode/DerivedData",
            expandDirectChildren: true,
            requiresXcodeClosed: true
        ),
        CacheSpec(
            categoryKind: .xcodeDerivedData,
            displayName: "iOS DeviceSupport",
            relativePath: "Library/Developer/Xcode/iOS DeviceSupport",
            expandDirectChildren: true,
            requiresXcodeClosed: true
        ),
        CacheSpec(
            categoryKind: .xcodeDerivedData,
            displayName: "CoreSimulator Caches",
            relativePath: "Library/Developer/CoreSimulator/Caches",
            expandDirectChildren: false,
            requiresXcodeClosed: true
        ),
        CacheSpec(
            categoryKind: .npmCache,
            displayName: "npm Cache",
            relativePath: ".npm",
            expandDirectChildren: false,
            requiresXcodeClosed: false
        ),
        CacheSpec(
            categoryKind: .homebrewCache,
            displayName: "Homebrew Cache",
            relativePath: "Library/Caches/Homebrew",
            expandDirectChildren: false,
            requiresXcodeClosed: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "SwiftPM Cache",
            relativePath: "Library/Caches/org.swift.swiftpm",
            expandDirectChildren: false,
            requiresXcodeClosed: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "CocoaPods Cache",
            relativePath: "Library/Caches/CocoaPods",
            expandDirectChildren: false,
            requiresXcodeClosed: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "pip Cache",
            relativePath: "Library/Caches/pip",
            expandDirectChildren: false,
            requiresXcodeClosed: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "Go Build Cache",
            relativePath: "Library/Caches/go-build",
            expandDirectChildren: false,
            requiresXcodeClosed: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "Yarn Cache",
            relativePath: "Library/Caches/Yarn",
            expandDirectChildren: false,
            requiresXcodeClosed: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "Cargo Registry Cache",
            relativePath: ".cargo/registry/cache",
            expandDirectChildren: false,
            requiresXcodeClosed: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "Gradle Caches",
            relativePath: ".gradle/caches",
            expandDirectChildren: false,
            requiresXcodeClosed: false
        ),
    ]

    /// Measures the current user Trash directory size in bytes, returning `0` if empty or unreadable.
    public static func measureLiveTrashSize() -> Int64 {
        let trashURL = FileService.defaultTrashURL()
        guard DirectorySizeCache.isEligibleDirectory(at: trashURL),
            FileService.hasTrashItems(in: trashURL)
        else {
            return 0
        }
        return max(0, FileService.calculateDirectorySize(at: trashURL).bytes)
    }

    /// Returns `true` when `url` is a local regular file safe to inspect and move to Trash
    /// (excludes remote/cloud/archive URLs, symlinks, directories, and cloud-only placeholders).
    public static func isEligibleFile(at url: URL) -> Bool {
        guard url.isFileURL else { return false }
        if ArchiveLocationURL.isArchiveURL(url)
            || RemoteLocationURL.parse(url) != nil
            || CloudLocationURL.parse(url) != nil
        {
            return false
        }
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return false
        }
        guard values.isRegularFile == true,
            values.isDirectory != true,
            values.isSymbolicLink != true
        else {
            return false
        }
        if values.isUbiquitousItem == true,
            values.ubiquitousItemDownloadingStatus == .notDownloaded
        {
            return false
        }
        return true
    }

    internal enum ScanStage: CaseIterable, Sendable {
        case developerCaches
        case redundantInstallers
        case duplicateFiles
        case mailAttachments
        case appLeftovers
        case bigStaleFiles
        case unusedApps
        case screenRecordings
        case oldDownloads
        case staleNodeModules

        var activeProgressMessage: String {
            switch self {
            case .developerCaches:
                return GotooL10n.text("smartClean.progress.caches", defaultValue: "Scanning developer caches…")
            case .redundantInstallers:
                return GotooL10n.text("smartClean.progress.installers", defaultValue: "Checking redundant .dmg installers…")
            case .duplicateFiles:
                return GotooL10n.text("smartClean.progress.duplicates", defaultValue: "Scanning duplicate files…")
            case .mailAttachments:
                return GotooL10n.text("smartClean.progress.mailAttachments", defaultValue: "Scanning Mail attachments…")
            case .appLeftovers:
                return GotooL10n.text("smartClean.progress.appLeftovers", defaultValue: "Checking orphaned app leftovers…")
            case .bigStaleFiles:
                return GotooL10n.text("smartClean.progress.bigStaleFiles", defaultValue: "Scanning large stale files…")
            case .unusedApps:
                return GotooL10n.text("smartClean.progress.unusedApps", defaultValue: "Checking unused applications…")
            case .screenRecordings:
                return GotooL10n.text("smartClean.progress.screenRecordings", defaultValue: "Scanning old screen recordings…")
            case .oldDownloads:
                return GotooL10n.text("smartClean.progress.oldDownloads", defaultValue: "Scanning old downloads…")
            case .staleNodeModules:
                return GotooL10n.text("smartClean.progress.staleNodeModules", defaultValue: "Scanning stale node_modules…")
            }
        }
    }

    private final class ScanProgressAggregator: @unchecked Sendable {
        private let lock = NSLock()
        private let total: Int64
        private let onProgress: (@Sendable (ToolOperationProgress) -> Void)?
        private var completed: Int64 = 0
        private var remainingStages: Set<ScanStage> = Set(ScanStage.allCases)
        private var isFinished = false

        init(total: Int64, onProgress: (@Sendable (ToolOperationProgress) -> Void)?) {
            self.total = max(1, total)
            self.onProgress = onProgress
        }

        func emitInitial(message: String) {
            lock.withLock {
                guard !isFinished else { return }
                onProgress?(.determinate(completed: completed, total: total, message: message))
            }
        }

        func completeVolumeCapacity() {
            lock.withLock {
                guard !isFinished else { return }
                completed = max(completed, min(1, total))
                onProgress?(.determinate(completed: completed, total: total, message: nextStageMessageLocked()))
            }
        }

        func completeStage(_ stage: ScanStage) {
            lock.withLock {
                guard !isFinished else { return }
                guard remainingStages.remove(stage) != nil else { return }
                let maxStageCompleted = max(0, total - 1)
                let nextCompleted = min(completed + 1, maxStageCompleted)
                completed = max(completed, nextCompleted)
                guard !remainingStages.isEmpty else { return }
                onProgress?(.determinate(completed: completed, total: total, message: nextStageMessageLocked()))
            }
        }

        func emitComplete(message: String) {
            lock.withLock {
                guard !isFinished else { return }
                isFinished = true
                completed = total
                onProgress?(.determinate(completed: total, total: total, message: message))
            }
        }

        private func nextStageMessageLocked() -> String {
            for stage in ScanStage.allCases where remainingStages.contains(stage) {
                return stage.activeProgressMessage
            }
            return ScanStage.developerCaches.activeProgressMessage
        }
    }

    private struct CacheSizingTarget: Sendable {
        let url: URL
        let displayName: String
        let categoryKind: SmartCleanCategoryKind
        let allowPackageRoot: Bool
        let requiresXcodeClosed: Bool
    }

    private struct DatedDirectoryCandidate: Sendable {
        let url: URL
        let modDate: Date
    }

    private struct UnusedAppCandidate: Sendable {
        let url: URL
        let lastUsed: Date
        let sizeHint: Int64?
    }

    private struct OldDownloadCandidate: Sendable {
        let url: URL
        let isDir: Bool
        let modDate: Date
        let fileSize: Int64
    }

    private struct ConcurrentStagesOutcome: Sendable {
        let cacheCategories: [SmartCleanCategory]
        let installerItems: [SmartCleanItem]
        let duplicateItems: [SmartCleanItem]
        let mailItems: [SmartCleanItem]
        let appLeftoverItems: [SmartCleanItem]
        let bigStaleItems: [SmartCleanItem]
        let unusedAppItems: [SmartCleanItem]
        let screenRecordingItems: [SmartCleanItem]
        let oldDownloadItems: [SmartCleanItem]
        let staleNodeModulesItems: [SmartCleanItem]
    }

    /// Computes volume capacity and scans all reclaimable Smart Clean categories asynchronously on `BlockingIOExecutor`.
    public static func scan(
        environment: SmartCleanEnvironment = .live,
        cancelToken: ToolOperationCancelToken = ToolOperationCancelToken(),
        onProgress: (@Sendable (ToolOperationProgress) -> Void)? = nil
    ) async -> SmartCleanScanResult {
        await performScan(
            environment: environment,
            cancelToken: cancelToken,
            onProgress: onProgress,
            onStageEvent: nil
        )
    }

    internal static func scanForTesting(
        environment: SmartCleanEnvironment = .live,
        cancelToken: ToolOperationCancelToken = ToolOperationCancelToken(),
        onProgress: (@Sendable (ToolOperationProgress) -> Void)? = nil,
        onStageEvent: @escaping @Sendable (ScanStage, Bool) -> Void
    ) async -> SmartCleanScanResult {
        await performScan(
            environment: environment,
            cancelToken: cancelToken,
            onProgress: onProgress,
            onStageEvent: onStageEvent
        )
    }

    private static func performScan(
        environment: SmartCleanEnvironment,
        cancelToken: ToolOperationCancelToken,
        onProgress: (@Sendable (ToolOperationProgress) -> Void)?,
        onStageEvent: (@Sendable (ScanStage, Bool) -> Void)?
    ) async -> SmartCleanScanResult {
        let totalSteps = Int64(1 + ScanStage.allCases.count)
        let internalCancelToken = ToolOperationCancelToken()
        let isCancelled: @Sendable () -> Bool = {
            cancelToken.isCancelled || internalCancelToken.isCancelled || Task.isCancelled
        }
        let progressAggregator = ScanProgressAggregator(total: totalSteps, onProgress: onProgress)

        progressAggregator.emitInitial(
            message: GotooL10n.text("smartClean.progress.volume", defaultValue: "Reading volume capacity…")
        )

        let cap = await BlockingIOExecutor.run(qos: .userInitiated) {
            environment.volumeCapacityProvider(environment.volumeTargetURL)
        }
        let totalBytes = cap?.total ?? 0
        let availableBytes = cap?.available ?? 0

        if isCancelled() {
            return cancelledResult(
                volumeURL: environment.volumeTargetURL,
                totalBytes: totalBytes,
                availableBytes: availableBytes
            )
        }

        progressAggregator.completeVolumeCapacity()

        async let trashBytesTask: Int64 = BlockingIOExecutor.run(qos: .userInitiated) {
            isCancelled() ? 0 : max(0, environment.trashSizeProvider())
        }

        let stagesTask = Task {
            await runConcurrentStages(
                environment: environment,
                isCancelled: isCancelled,
                progressAggregator: progressAggregator,
                onStageEvent: onStageEvent
            )
        }
        let cancelHandlerID = cancelToken.registerCancelHandler {
            stagesTask.cancel()
        }
        defer {
            cancelToken.unregisterCancelHandler(cancelHandlerID)
        }

        let stagesOutcome = await withTaskCancellationHandler {
            await stagesTask.value
        } onCancel: {
            internalCancelToken.cancel()
            stagesTask.cancel()
        }

        let trashBytes = await trashBytesTask

        if isCancelled() {
            return cancelledResult(
                volumeURL: environment.volumeTargetURL,
                totalBytes: totalBytes,
                availableBytes: availableBytes
            )
        }

        var categories = stagesOutcome.cacheCategories
        if !stagesOutcome.installerItems.isEmpty {
            categories.append(
                SmartCleanCategory(
                    kind: .redundantInstallers,
                    items: stagesOutcome.installerItems,
                    isExpanded: false
                )
            )
        }
        if !stagesOutcome.duplicateItems.isEmpty {
            categories.append(
                SmartCleanCategory(
                    kind: .duplicateFiles,
                    items: stagesOutcome.duplicateItems,
                    isExpanded: false
                )
            )
        }
        let mailItems = stagesOutcome.mailItems
        let appLeftoverItems = stagesOutcome.appLeftoverItems
        let bigStaleItems = stagesOutcome.bigStaleItems
        let unusedAppItems = stagesOutcome.unusedAppItems
        let screenRecordingItems = stagesOutcome.screenRecordingItems
        let oldDownloadItems = stagesOutcome.oldDownloadItems
        let staleNodeModulesItems = stagesOutcome.staleNodeModulesItems
        if !mailItems.isEmpty {
            categories.append(SmartCleanCategory(kind: .mailAttachments, items: mailItems, isExpanded: false))
        }
        if !appLeftoverItems.isEmpty {
            categories.append(SmartCleanCategory(kind: .appLeftovers, items: appLeftoverItems, isExpanded: false))
        }
        if !bigStaleItems.isEmpty {
            categories.append(SmartCleanCategory(kind: .bigStaleFiles, items: bigStaleItems, isExpanded: false))
        }
        if !unusedAppItems.isEmpty {
            categories.append(SmartCleanCategory(kind: .unusedApps, items: unusedAppItems, isExpanded: false))
        }
        if !screenRecordingItems.isEmpty {
            categories.append(SmartCleanCategory(kind: .screenRecordings, items: screenRecordingItems, isExpanded: false))
        }
        if !oldDownloadItems.isEmpty {
            categories.append(SmartCleanCategory(kind: .oldDownloads, items: oldDownloadItems, isExpanded: false))
        }
        if !staleNodeModulesItems.isEmpty {
            categories.append(SmartCleanCategory(kind: .staleNodeModules, items: staleNodeModulesItems, isExpanded: false))
        }

        let safeBytes = categories.filter { $0.tier == .safeToClear }.reduce(Int64(0)) { $0 + $1.totalBytes }
        let yourCallBytes = categories.filter { $0.tier == .yourCall }.reduce(Int64(0)) { $0 + $1.totalBytes }

        progressAggregator.emitComplete(
            message: GotooL10n.text("smartClean.progress.complete", defaultValue: "Scan complete")
        )

        return SmartCleanScanResult(
            volume: SmartCleanVolumeBreakdown(
                volumeURL: environment.volumeTargetURL,
                totalBytes: totalBytes,
                availableBytes: availableBytes,
                safeReclaimableBytes: safeBytes,
                yourCallReclaimableBytes: yourCallBytes,
                trashBytes: trashBytes
            ),
            categories: categories,
            wasCancelled: false
        )
    }

    private static func runConcurrentStages(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        progressAggregator: ScanProgressAggregator,
        onStageEvent: (@Sendable (ScanStage, Bool) -> Void)?
    ) async -> ConcurrentStagesOutcome {
        async let cacheCategories = runDeveloperCachesStage(
            environment: environment,
            isCancelled: isCancelled,
            progressAggregator: progressAggregator,
            onStageEvent: onStageEvent
        )
        async let installersAndOldDownloads = runInstallersAndOldDownloadsStages(
            environment: environment,
            isCancelled: isCancelled,
            progressAggregator: progressAggregator,
            onStageEvent: onStageEvent
        )
        async let duplicateItems = runDuplicateFilesStage(
            environment: environment,
            isCancelled: isCancelled,
            progressAggregator: progressAggregator,
            onStageEvent: onStageEvent
        )
        async let mailItems = runMailAttachmentsStage(
            environment: environment,
            isCancelled: isCancelled,
            progressAggregator: progressAggregator,
            onStageEvent: onStageEvent
        )
        async let appLeftoverItems = runAppLeftoversStage(
            environment: environment,
            isCancelled: isCancelled,
            progressAggregator: progressAggregator,
            onStageEvent: onStageEvent
        )
        async let bigStaleItems = runBigStaleFilesStage(
            environment: environment,
            isCancelled: isCancelled,
            progressAggregator: progressAggregator,
            onStageEvent: onStageEvent
        )
        async let unusedAppItems = runUnusedAppsStage(
            environment: environment,
            isCancelled: isCancelled,
            progressAggregator: progressAggregator,
            onStageEvent: onStageEvent
        )
        async let screenRecordingItems = runScreenRecordingsStage(
            environment: environment,
            isCancelled: isCancelled,
            progressAggregator: progressAggregator,
            onStageEvent: onStageEvent
        )
        async let staleNodeModulesItems = runStaleNodeModulesStage(
            environment: environment,
            isCancelled: isCancelled,
            progressAggregator: progressAggregator,
            onStageEvent: onStageEvent
        )
        let (installerItems, oldDownloadItems) = await installersAndOldDownloads
        return await ConcurrentStagesOutcome(
            cacheCategories: cacheCategories,
            installerItems: installerItems,
            duplicateItems: duplicateItems,
            mailItems: mailItems,
            appLeftoverItems: appLeftoverItems,
            bigStaleItems: bigStaleItems,
            unusedAppItems: unusedAppItems,
            screenRecordingItems: screenRecordingItems,
            oldDownloadItems: oldDownloadItems,
            staleNodeModulesItems: staleNodeModulesItems
        )
    }

    private static func runInstallersAndOldDownloadsStages(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        progressAggregator: ScanProgressAggregator,
        onStageEvent: (@Sendable (ScanStage, Bool) -> Void)?
    ) async -> (installerItems: [SmartCleanItem], oldDownloadItems: [SmartCleanItem]) {
        let installerItems = await runRedundantInstallersStage(
            environment: environment,
            isCancelled: isCancelled,
            progressAggregator: progressAggregator,
            onStageEvent: onStageEvent
        )
        if isCancelled() {
            return (installerItems: installerItems, oldDownloadItems: [])
        }
        let installerPaths = Set(installerItems.map { $0.url.standardizedFileURL.path })
        let oldDownloadItems = await runOldDownloadsStage(
            environment: environment,
            excludedPaths: installerPaths,
            isCancelled: isCancelled,
            progressAggregator: progressAggregator,
            onStageEvent: onStageEvent
        )
        return (installerItems: installerItems, oldDownloadItems: oldDownloadItems)
    }

    private static func runDeveloperCachesStage(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        progressAggregator: ScanProgressAggregator,
        onStageEvent: (@Sendable (ScanStage, Bool) -> Void)?
    ) async -> [SmartCleanCategory] {
        onStageEvent?(.developerCaches, true)
        defer { onStageEvent?(.developerCaches, false) }
        let categories = await scanDeveloperCaches(
            environment: environment,
            isCancelled: isCancelled
        )
        if !isCancelled() {
            progressAggregator.completeStage(.developerCaches)
        }
        return categories
    }

    private static func runRedundantInstallersStage(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        progressAggregator: ScanProgressAggregator,
        onStageEvent: (@Sendable (ScanStage, Bool) -> Void)?
    ) async -> [SmartCleanItem] {
        onStageEvent?(.redundantInstallers, true)
        defer { onStageEvent?(.redundantInstallers, false) }
        let items = await BlockingIOExecutor.run(qos: .userInitiated) {
            scanRedundantInstallers(environment: environment, isCancelled: isCancelled)
        }
        if !isCancelled() {
            progressAggregator.completeStage(.redundantInstallers)
        }
        return items
    }

    private static func runDuplicateFilesStage(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        progressAggregator: ScanProgressAggregator,
        onStageEvent: (@Sendable (ScanStage, Bool) -> Void)?
    ) async -> [SmartCleanItem] {
        onStageEvent?(.duplicateFiles, true)
        defer { onStageEvent?(.duplicateFiles, false) }
        let items = await BlockingIOExecutor.run(qos: .userInitiated) {
            scanDuplicateFiles(environment: environment, isCancelled: isCancelled)
        }
        if !isCancelled() {
            progressAggregator.completeStage(.duplicateFiles)
        }
        return items
    }

    private static func runMailAttachmentsStage(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        progressAggregator: ScanProgressAggregator,
        onStageEvent: (@Sendable (ScanStage, Bool) -> Void)?
    ) async -> [SmartCleanItem] {
        onStageEvent?(.mailAttachments, true)
        defer { onStageEvent?(.mailAttachments, false) }
        let items = await BlockingIOExecutor.run(qos: .userInitiated) {
            scanMailAttachments(environment: environment, isCancelled: isCancelled)
        }
        if !isCancelled() {
            progressAggregator.completeStage(.mailAttachments)
        }
        return items
    }

    private static func runAppLeftoversStage(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        progressAggregator: ScanProgressAggregator,
        onStageEvent: (@Sendable (ScanStage, Bool) -> Void)?
    ) async -> [SmartCleanItem] {
        onStageEvent?(.appLeftovers, true)
        defer { onStageEvent?(.appLeftovers, false) }
        let items = await scanAppLeftovers(environment: environment, isCancelled: isCancelled)
        if !isCancelled() {
            progressAggregator.completeStage(.appLeftovers)
        }
        return items
    }

    private static func runBigStaleFilesStage(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        progressAggregator: ScanProgressAggregator,
        onStageEvent: (@Sendable (ScanStage, Bool) -> Void)?
    ) async -> [SmartCleanItem] {
        onStageEvent?(.bigStaleFiles, true)
        defer { onStageEvent?(.bigStaleFiles, false) }
        let items = await scanBigStaleFiles(environment: environment, isCancelled: isCancelled)
        if !isCancelled() {
            progressAggregator.completeStage(.bigStaleFiles)
        }
        return items
    }

    private static func runUnusedAppsStage(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        progressAggregator: ScanProgressAggregator,
        onStageEvent: (@Sendable (ScanStage, Bool) -> Void)?
    ) async -> [SmartCleanItem] {
        onStageEvent?(.unusedApps, true)
        defer { onStageEvent?(.unusedApps, false) }
        let items = await scanUnusedApps(environment: environment, isCancelled: isCancelled)
        if !isCancelled() {
            progressAggregator.completeStage(.unusedApps)
        }
        return items
    }

    private static func runScreenRecordingsStage(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        progressAggregator: ScanProgressAggregator,
        onStageEvent: (@Sendable (ScanStage, Bool) -> Void)?
    ) async -> [SmartCleanItem] {
        onStageEvent?(.screenRecordings, true)
        defer { onStageEvent?(.screenRecordings, false) }
        let items = await scanScreenRecordings(environment: environment, isCancelled: isCancelled)
        if !isCancelled() {
            progressAggregator.completeStage(.screenRecordings)
        }
        return items
    }

    private static func runOldDownloadsStage(
        environment: SmartCleanEnvironment,
        excludedPaths: Set<String>,
        isCancelled: @escaping @Sendable () -> Bool,
        progressAggregator: ScanProgressAggregator,
        onStageEvent: (@Sendable (ScanStage, Bool) -> Void)?
    ) async -> [SmartCleanItem] {
        onStageEvent?(.oldDownloads, true)
        defer { onStageEvent?(.oldDownloads, false) }
        let items = await scanOldDownloads(
            environment: environment,
            excludedPaths: excludedPaths,
            isCancelled: isCancelled
        )
        if !isCancelled() {
            progressAggregator.completeStage(.oldDownloads)
        }
        return items
    }

    private static func runStaleNodeModulesStage(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        progressAggregator: ScanProgressAggregator,
        onStageEvent: (@Sendable (ScanStage, Bool) -> Void)?
    ) async -> [SmartCleanItem] {
        onStageEvent?(.staleNodeModules, true)
        defer { onStageEvent?(.staleNodeModules, false) }
        let items = await scanStaleNodeModules(environment: environment, isCancelled: isCancelled)
        if !isCancelled() {
            progressAggregator.completeStage(.staleNodeModules)
        }
        return items
    }

    /// Moves all checked items to Trash using `FileService.trashURLsReturningPartialResult` and records
    /// a single `.trashed` batch in `UndoService` whenever at least one item moves to Trash so `⌘Z` restores every removed item.
    public static func clean(
        items: [SmartCleanItem],
        undoService: UndoService?,
        environment: SmartCleanEnvironment = .live
    ) async -> SmartCleanCleanupResult {
        let selected = items.filter(\.isSelected)
        guard !selected.isEmpty else {
            return SmartCleanCleanupResult(trashedPairs: [], reclaimedBytes: 0)
        }

        // Re-verify eligibility before trashing; never follow symlinks, archive URLs, or cloud-only placeholders.
        let validation: (eligible: [SmartCleanItem], skippedPaths: [String]) = await BlockingIOExecutor.run(qos: .userInitiated) {
            let isXcodeRunning = environment.isXcodeRunningProvider()
            var eligibleItems: [SmartCleanItem] = []
            var skipped: [String] = []
            for item in selected {
                if isXcodeRunning
                    && (item.categoryKind == .xcodeDerivedData || isXcodeGuardedURL(item.url, environment: environment))
                {
                    skipped.append(item.url.standardizedFileURL.path)
                    continue
                }
                if isProtectedAppBundle(item.url, environment: environment) {
                    skipped.append(item.url.standardizedFileURL.path)
                    continue
                }
                let isEligible: Bool
                if item.isDirectory {
                    isEligible = DirectorySizeCache.isEligibleDirectory(
                        at: item.url,
                        allowPackageRoot: item.allowPackageRoot
                    )
                } else {
                    isEligible = isEligibleFile(at: item.url)
                }
                if isEligible {
                    eligibleItems.append(item)
                } else {
                    skipped.append(item.url.standardizedFileURL.path)
                }
            }
            return (eligibleItems, skipped)
        }
        let eligible = validation.eligible
        let skippedPaths = validation.skippedPaths
        guard !eligible.isEmpty else {
            return SmartCleanCleanupResult(
                trashedPairs: [],
                reclaimedBytes: 0,
                skippedPaths: skippedPaths
            )
        }

        let urls = eligible.map(\.url)
        let bytesByPath = Dictionary(
            eligible.map { ($0.url.standardizedFileURL.path, $0.sizeBytes) },
            uniquingKeysWith: { first, _ in first }
        )
        let directoryPaths = Set(eligible.filter(\.isDirectory).map { $0.url.standardizedFileURL.path })
        let trashOutcome = await BlockingIOExecutor.run(qos: .userInitiated) {
            environment.trashExecutor(urls)
        }

        let rawPairs = trashOutcome.trashed
        let pairs = rawPairs.map { SmartCleanTrashedPair(original: $0.original, trashed: $0.trashed) }
        let reclaimed = rawPairs.reduce(Int64(0)) { acc, pair in
            acc + (bytesByPath[pair.original.standardizedFileURL.path] ?? 0)
        }

        for pair in rawPairs {
            let standardizedPath = pair.original.standardizedFileURL.path
            if directoryPaths.contains(standardizedPath) {
                await environment.directorySizeCache.invalidate(url: pair.original)
                await environment.directorySizeCache.invalidate(url: pair.original.deletingLastPathComponent())
            }
        }

        if !rawPairs.isEmpty, let undoService {
            let label = String(
                format: GotooL10n.text(
                    "smartClean.undo.batchLabel",
                    defaultValue: "Smart Clean (%d items)"
                ),
                rawPairs.count
            )
            undoService.record(.trashed(rawPairs, label: label))
        }

        return SmartCleanCleanupResult(
            trashedPairs: pairs,
            reclaimedBytes: reclaimed,
            skippedPaths: skippedPaths,
            failures: trashOutcome.failures,
            errorMessage: trashOutcome.errorMessage
        )
    }

    // MARK: - Private Scanners

    private static func cancelledResult(
        volumeURL: URL,
        totalBytes: Int64,
        availableBytes: Int64
    ) -> SmartCleanScanResult {
        SmartCleanScanResult(
            volume: SmartCleanVolumeBreakdown(
                volumeURL: volumeURL,
                totalBytes: totalBytes,
                availableBytes: availableBytes,
                safeReclaimableBytes: 0,
                yourCallReclaimableBytes: 0
            ),
            categories: [],
            wasCancelled: true
        )
    }

    private static func sortItemsDeterministically(_ items: [SmartCleanItem]) -> [SmartCleanItem] {
        items.sorted { lhs, rhs in
            if lhs.sizeBytes != rhs.sizeBytes {
                return lhs.sizeBytes > rhs.sizeBytes
            }
            return lhs.url.path < rhs.url.path
        }
    }

    private static func addDirectorySizingTask<Candidate: Sendable>(
        for candidate: Candidate,
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        urlForCandidate: @escaping @Sendable (Candidate) -> URL,
        allowPackageRoot: @escaping @Sendable (Candidate) -> Bool,
        makeItem: @escaping @Sendable (Candidate, DirectorySizeResult) -> SmartCleanItem?,
        into group: inout TaskGroup<SmartCleanItem?>
    ) {
        group.addTask {
            guard !isCancelled() else { return nil }
            let sized = await environment.directorySizeCache.size(
                for: urlForCandidate(candidate),
                allowPackageRoot: allowPackageRoot(candidate)
            )
            guard let sized, sized.bytes > 0 else { return nil }
            guard !isCancelled() else { return nil }
            return makeItem(candidate, sized)
        }
    }

    private static func sizeDirectoriesInParallel<Candidate: Sendable>(
        candidates: [Candidate],
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        urlForCandidate: @escaping @Sendable (Candidate) -> URL,
        allowPackageRoot: @escaping @Sendable (Candidate) -> Bool = { _ in false },
        makeItem: @escaping @Sendable (Candidate, DirectorySizeResult) -> SmartCleanItem?
    ) async -> [SmartCleanItem] {
        guard !isCancelled(), !candidates.isEmpty else { return [] }

        let maxConcurrency = max(1, environment.directorySizeCache.maxConcurrentScans)
        var items: [SmartCleanItem] = []
        items.reserveCapacity(candidates.count)

        await withTaskGroup(of: SmartCleanItem?.self) { group in
            var nextIndex = 0
            let initialBatch = min(maxConcurrency, candidates.count)
            while nextIndex < initialBatch && !isCancelled() {
                addDirectorySizingTask(
                    for: candidates[nextIndex],
                    environment: environment,
                    isCancelled: isCancelled,
                    urlForCandidate: urlForCandidate,
                    allowPackageRoot: allowPackageRoot,
                    makeItem: makeItem,
                    into: &group
                )
                nextIndex += 1
            }

            if isCancelled() {
                group.cancelAll()
            }

            while let maybeItem = await group.next() {
                if isCancelled() {
                    group.cancelAll()
                    break
                }
                if let item = maybeItem {
                    items.append(item)
                }
                if nextIndex < candidates.count && !isCancelled() {
                    addDirectorySizingTask(
                        for: candidates[nextIndex],
                        environment: environment,
                        isCancelled: isCancelled,
                        urlForCandidate: urlForCandidate,
                        allowPackageRoot: allowPackageRoot,
                        makeItem: makeItem,
                        into: &group
                    )
                    nextIndex += 1
                }
            }
        }

        guard !isCancelled() else { return [] }
        return items
    }

    private static func isXcodeGuardedURL(_ url: URL, environment: SmartCleanEnvironment) -> Bool {
        let itemPath = url.standardizedFileURL.path
        for spec in developerCacheSpecs where spec.requiresXcodeClosed {
            let rootPath = environment.homeDirectory
                .appendingPathComponent(spec.relativePath, isDirectory: true)
                .standardizedFileURL.path
            if itemPath == rootPath || itemPath.hasPrefix(rootPath + "/") {
                return true
            }
        }
        return false
    }

    private static func scanDeveloperCaches(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> [SmartCleanCategory] {
        let discovery: (targets: [CacheSizingTarget], isXcodeRunning: Bool) = await BlockingIOExecutor.run(qos: .userInitiated) {
            let isXcodeRunning = environment.isXcodeRunningProvider()
            let fm = FileManager.default
            var collected: [CacheSizingTarget] = []
            for spec in developerCacheSpecs {
                if isCancelled() { return ([], isXcodeRunning) }
                let rootURL = environment.homeDirectory.appendingPathComponent(spec.relativePath, isDirectory: true)
                let allowPackageRoot = !spec.expandDirectChildren
                guard DirectorySizeCache.isEligibleDirectory(at: rootURL, allowPackageRoot: allowPackageRoot) else {
                    continue
                }
                if spec.expandDirectChildren {
                    let raw =
                        (try? fm.contentsOfDirectory(
                            at: rootURL,
                            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey],
                            options: [.skipsHiddenFiles]
                        )) ?? []
                    for child in raw {
                        if isCancelled() { return ([], isXcodeRunning) }
                        guard DirectorySizeCache.isEligibleDirectory(at: child) else { continue }
                        collected.append(
                            CacheSizingTarget(
                                url: child,
                                displayName: child.lastPathComponent,
                                categoryKind: spec.categoryKind,
                                allowPackageRoot: false,
                                requiresXcodeClosed: spec.requiresXcodeClosed
                            )
                        )
                    }
                } else {
                    collected.append(
                        CacheSizingTarget(
                            url: rootURL,
                            displayName: spec.displayName,
                            categoryKind: spec.categoryKind,
                            allowPackageRoot: true,
                            requiresXcodeClosed: spec.requiresXcodeClosed
                        )
                    )
                }
            }
            return (collected, isXcodeRunning)
        }

        let targets = discovery.targets
        let isXcodeRunning = discovery.isXcodeRunning
        guard !isCancelled(), !targets.isEmpty else { return [] }

        let sizedItems = await sizeDirectoriesInParallel(
            candidates: targets,
            environment: environment,
            isCancelled: isCancelled,
            urlForCandidate: { $0.url },
            allowPackageRoot: { $0.allowPackageRoot },
            makeItem: { target, sized in
                let heldForXcode = isXcodeRunning && target.requiresXcodeClosed
                let heldReason: String? =
                    heldForXcode
                    ? GotooL10n.text(
                        "smartClean.xcode.heldApartReason",
                        defaultValue: "Xcode is running — quit Xcode to clean safely"
                    )
                    : nil
                let detail = heldReason ?? abbreviatedPath(target.url, home: environment.homeDirectory)
                return SmartCleanItem(
                    url: target.url,
                    displayName: target.displayName,
                    detail: detail,
                    sizeBytes: sized.bytes,
                    itemCount: max(1, sized.itemCount),
                    isDirectory: true,
                    allowPackageRoot: target.allowPackageRoot,
                    tier: target.categoryKind.tier,
                    categoryKind: target.categoryKind,
                    isSelected: heldForXcode ? false : target.categoryKind.tier.isSelectedByDefault,
                    isHeldApart: heldForXcode,
                    heldApartReason: heldReason
                )
            }
        )

        guard !isCancelled() else { return [] }

        var itemsByCategory: [SmartCleanCategoryKind: [SmartCleanItem]] = [:]
        for item in sizedItems {
            itemsByCategory[item.categoryKind, default: []].append(item)
        }

        let orderedKinds: [SmartCleanCategoryKind] = [
            .xcodeDerivedData,
            .npmCache,
            .homebrewCache,
            .developerCaches,
        ]
        var categories: [SmartCleanCategory] = []
        for kind in orderedKinds {
            if let items = itemsByCategory[kind], !items.isEmpty {
                let sorted = sortItemsDeterministically(items)
                categories.append(SmartCleanCategory(kind: kind, items: sorted, isExpanded: false))
            }
        }
        return categories
    }

    private static func scanRedundantInstallers(
        environment: SmartCleanEnvironment,
        isCancelled: @Sendable () -> Bool
    ) -> [SmartCleanItem] {
        guard !isCancelled() else { return [] }
        guard DirectorySizeCache.isEligibleDirectory(at: environment.downloadsDirectory) else {
            return []
        }

        let uninstallEnv = AppUninstallEnvironment(
            userHomeDirectory: environment.homeDirectory,
            managedApplicationsDirectories: environment.managedApplicationsDirectories
        )
        let installedApps = discoverInstalledAppNames(environment: uninstallEnv, isCancelled: isCancelled)
        guard !installedApps.isEmpty, !isCancelled() else { return [] }

        let fm = FileManager.default
        let downloadEntries =
            (try? fm.contentsOfDirectory(
                at: environment.downloadsDirectory,
                includingPropertiesForKeys: [
                    .isRegularFileKey,
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                    .fileSizeKey,
                    .isUbiquitousItemKey,
                    .ubiquitousItemDownloadingStatusKey,
                ],
                options: [.skipsHiddenFiles]
            )) ?? []

        var results: [SmartCleanItem] = []
        for fileURL in downloadEntries {
            if isCancelled() { return [] }
            guard fileURL.pathExtension.lowercased() == "dmg" else { continue }
            guard isEligibleFile(at: fileURL) else { continue }

            let stem = fileURL.deletingPathExtension().lastPathComponent
            guard let matchedApp = matchInstalledAppName(forInstallerStem: stem, installedApps: installedApps) else {
                continue
            }

            let size = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            guard size > 0 else { continue }

            let detail = String(
                format: GotooL10n.text(
                    "smartClean.installer.installedMatch",
                    defaultValue: "Already installed as %@"
                ),
                matchedApp
            )
            results.append(
                SmartCleanItem(
                    url: fileURL,
                    displayName: fileURL.lastPathComponent,
                    detail: detail,
                    sizeBytes: size,
                    itemCount: 1,
                    isDirectory: false,
                    tier: .yourCall,
                    categoryKind: .redundantInstallers,
                    isSelected: false,
                    matchedInstalledAppName: matchedApp
                )
            )
        }
        return sortItemsDeterministically(results)
    }

    private static func discoverInstalledAppNames(
        environment: AppUninstallEnvironment,
        isCancelled: @Sendable () -> Bool
    ) -> [(normalized: String, displayName: String)] {
        let fm = FileManager.default
        var seen: Set<String> = []
        var apps: [(normalized: String, displayName: String)] = []

        for dir in environment.managedApplicationsDirectories {
            if isCancelled() { return [] }
            let entries =
                (try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
            for entry in entries {
                if isCancelled() { return [] }
                guard AppUninstallService.isInstalledAppBundle(entry, environment: environment) else {
                    continue
                }
                let displayName = entry.deletingPathExtension().lastPathComponent
                let normalized = normalizeAppIdentifier(displayName)
                guard normalized.count >= 2, seen.insert(normalized).inserted else { continue }
                apps.append((normalized: normalized, displayName: displayName))
            }
        }
        return apps
    }

    internal static func normalizeAppIdentifier(_ raw: String) -> String {
        let lowered = raw.lowercased()
        let suffixPattern =
            #"(?:[-_.\s]+(?:v?\d+(?:\.\d+)*|arm64|x86_64|x64|universal|apple[\s_-]?silicon"#
            + #"|intel|mac(?:os)?|darwin|installer|setup|release|beta|alpha|rc\d*))+$"#
        let strippedVersion = lowered.replacingOccurrences(
            of: suffixPattern,
            with: "",
            options: .regularExpression
        )
        let scalars = strippedVersion.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    internal static func matchInstalledAppName(
        forInstallerStem stem: String,
        installedApps: [(normalized: String, displayName: String)]
    ) -> String? {
        let normalizedStem = normalizeAppIdentifier(stem)
        guard normalizedStem.count >= 2 else { return nil }
        if let exact = installedApps.first(where: { $0.normalized == normalizedStem }) {
            return exact.displayName
        }
        // Fallback: installer stem starts with a known app name of length >= 4 (e.g., "Firefox128esr" -> "Firefox").
        let prefixMatch =
            installedApps
            .filter { $0.normalized.count >= 4 && normalizedStem.hasPrefix($0.normalized) }
            .max(by: { $0.normalized.count < $1.normalized.count })
        return prefixMatch?.displayName
    }

    private static func scanDuplicateFiles(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool
    ) -> [SmartCleanItem] {
        var results: [SmartCleanItem] = []
        var seenPaths: Set<String> = []

        for dir in environment.duplicateScanDirectories {
            if isCancelled() { return [] }
            guard DirectorySizeCache.isEligibleDirectory(at: dir) else { continue }
            let groups = DedupeAnalyzer.analyze(
                directory: dir,
                recursive: false,
                visualSimilarityThreshold: 0.92,
                maxFiles: 300,
                isCancelled: isCancelled
            )
            for group in groups {
                let keeperName = group.items.first(where: \.isRecommendedKeeper)?.url.lastPathComponent ?? ""
                for item in group.items where !item.isRecommendedKeeper {
                    let stdPath = item.url.standardizedFileURL.path
                    guard seenPaths.insert(stdPath).inserted else { continue }
                    guard isEligibleFile(at: item.url) else { continue }
                    let detail: String
                    if keeperName.isEmpty {
                        detail = abbreviatedPath(item.url, home: environment.homeDirectory)
                    } else {
                        detail = String(
                            format: GotooL10n.text(
                                "smartClean.duplicate.ofKeeper",
                                defaultValue: "Duplicate of %@"
                            ),
                            keeperName
                        )
                    }
                    results.append(
                        SmartCleanItem(
                            url: item.url,
                            displayName: item.url.lastPathComponent,
                            detail: detail,
                            sizeBytes: item.sizeBytes,
                            itemCount: 1,
                            isDirectory: false,
                            tier: .yourCall,
                            categoryKind: .duplicateFiles,
                            isSelected: false
                        )
                    )
                }
            }
        }
        return sortItemsDeterministically(results)
    }

    private static func abbreviatedPath(_ url: URL, home: URL) -> String {
        let path = url.standardizedFileURL.path
        let homePath = home.standardizedFileURL.path
        if path == homePath {
            return "~"
        }
        if path.hasPrefix(homePath + "/") {
            return "~" + path.dropFirst(homePath.count)
        }
        return path
    }

    // MARK: - Live Spotlight & File Date Providers

    private static let daySeconds: TimeInterval = 24 * 60 * 60
    private static let thirtyDaysSeconds: TimeInterval = 30 * daySeconds
    private static let ninetyDaysSeconds: TimeInterval = 90 * daySeconds
    private static let sixMonthsSeconds: TimeInterval = 180 * daySeconds

    private static let systemLibraryFolderAllowlist: Set<String> = [
        "apple",
        "addressbook",
        "callhistorydb",
        "callhistorytransactions",
        "clouddocs",
        "crashreporter",
        "dock",
        "fileprovider",
        "gotoo",
        "homekit",
        "icloud",
        "knowledge",
        "mail",
        "messages",
        "metadata",
        "mobilesync",
        "safari",
        "spotlight",
        "syncservices",
    ]

    private static let screenRecordingVideoExtensions: Set<String> = ["mov", "mp4", "m4v"]

    private static let screenRecordingPrefixes: [String] = [
        "screen recording",
        "屏幕录制",  // l10n-ignore: macOS zh-Hans Screen Recording filename prefix
        "螢幕錄影",  // l10n-ignore: macOS zh-Hant Screen Recording filename prefix
        "画面収録",  // l10n-ignore: macOS ja Screen Recording filename prefix
    ]

    /// Reads filesystem timestamps and Spotlight `kMDItemUsedDates` / `kMDItemLastUsedDate` for `url`.
    public static func readLiveFileDates(for url: URL) -> SmartCleanFileDates {
        let rv = try? url.resourceValues(forKeys: [
            .creationDateKey,
            .contentModificationDateKey,
            .contentAccessDateKey,
        ])
        var firstOpenDate: Date?
        var lastUsedDate: Date?

        if let mdItem = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) {
            if let usedDates = MDItemCopyAttribute(mdItem, "kMDItemUsedDates" as CFString) as? [Date], !usedDates.isEmpty {
                firstOpenDate = usedDates.min()
                lastUsedDate = usedDates.max()
            }
            if lastUsedDate == nil,
                let mdLastUsed = MDItemCopyAttribute(mdItem, kMDItemLastUsedDate) as? Date
            {
                lastUsedDate = mdLastUsed
                if firstOpenDate == nil {
                    firstOpenDate = mdLastUsed
                }
            }
        }

        return SmartCleanFileDates(
            creationDate: rv?.creationDate,
            modificationDate: rv?.contentModificationDate,
            firstOpenDate: firstOpenDate,
            lastUsedDate: lastUsedDate
        )
    }

    @MainActor
    private final class SpotlightQuerySession {
        private let query: NSMetadataQuery
        private let resultLimit: Int
        private var continuation: CheckedContinuation<[SmartCleanSpotlightRecord]?, Never>?
        private var observer: NSObjectProtocol?
        private var timeoutTask: Task<Void, Never>?
        private var retainedSelf: SpotlightQuerySession?

        init(query: NSMetadataQuery, resultLimit: Int, continuation: CheckedContinuation<[SmartCleanSpotlightRecord]?, Never>) {
            self.query = query
            self.resultLimit = resultLimit
            self.continuation = continuation
        }

        func start() {
            retainedSelf = self
            observer = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidFinishGathering,
                object: query,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleDidFinishGathering()
                }
            }

            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                self?.finish(with: nil)
            }

            if !query.start() {
                finish(with: nil)
            }
        }

        private func handleDidFinishGathering() {
            query.disableUpdates()
            let count = min(resultLimit, query.resultCount)
            var records: [SmartCleanSpotlightRecord] = []
            records.reserveCapacity(count)
            for idx in 0..<count {
                guard let item = query.result(at: idx) as? NSMetadataItem,
                    let path = item.value(forAttribute: kMDItemPath as String) as? String,
                    !path.isEmpty
                else {
                    continue
                }
                let sizeNum = item.value(forAttribute: kMDItemFSSize as String) as? NSNumber
                let lastUsed = item.value(forAttribute: kMDItemLastUsedDate as String) as? Date
                let modDate = item.value(forAttribute: kMDItemFSContentChangeDate as String) as? Date
                let usedDates = (item.value(forAttribute: "kMDItemUsedDates") as? [Date]) ?? []
                let isScreenCap = (item.value(forAttribute: "kMDItemIsScreenCapture") as? NSNumber)?.boolValue ?? false
                records.append(
                    SmartCleanSpotlightRecord(
                        url: URL(fileURLWithPath: path),
                        sizeBytes: sizeNum?.int64Value,
                        lastUsedDate: lastUsed,
                        contentModificationDate: modDate,
                        usedDates: usedDates,
                        isScreenCapture: isScreenCap
                    )
                )
            }
            finish(with: records)
        }

        private func finish(with records: [SmartCleanSpotlightRecord]?) {
            guard let pending = continuation else { return }
            continuation = nil
            timeoutTask?.cancel()
            timeoutTask = nil
            if let token = observer {
                NotificationCenter.default.removeObserver(token)
                observer = nil
            }
            query.disableUpdates()
            query.stop()
            retainedSelf = nil
            pending.resume(returning: records)
        }
    }

    /// Executes a bounded Spotlight `NSMetadataQuery` on the main actor with a 5-second timeout.
    /// Returns `nil` when Spotlight fails to start or times out so callers fall back to bounded filesystem scans.
    @MainActor
    public static func runLiveSpotlightQuery(
        kind: SmartCleanSpotlightQueryKind,
        environment: SmartCleanEnvironment
    ) async -> [SmartCleanSpotlightRecord]? {
        let now = environment.nowProvider()
        let query = NSMetadataQuery()
        let resultLimit = 400

        switch kind {
        case .bigStaleFiles:
            let cutoff = now.addingTimeInterval(-sixMonthsSeconds) as NSDate
            let predicateFormat =
                "(kMDItemFSSize > %lld) && (kMDItemContentTypeTree != 'public.folder') && "
                + "((kMDItemLastUsedDate <= %@) || (kMDItemFSContentChangeDate <= %@))"
            query.searchScopes = [environment.homeDirectory]
            query.predicate = NSPredicate(
                format: predicateFormat,
                environment.bigStaleFileMinBytes,
                cutoff,
                cutoff
            )
            query.sortDescriptors = [NSSortDescriptor(key: kMDItemFSSize as String, ascending: false)]

        case .unusedApps:
            let cutoff = now.addingTimeInterval(-sixMonthsSeconds) as NSDate
            query.searchScopes = environment.managedApplicationsDirectories
            query.predicate = NSPredicate(
                format: "(kMDItemContentTypeTree == 'com.apple.application-bundle') && (kMDItemLastUsedDate <= %@)",
                cutoff
            )
            query.sortDescriptors = [NSSortDescriptor(key: kMDItemLastUsedDate as String, ascending: true)]

        case .screenRecordings:
            let cutoff = now.addingTimeInterval(-thirtyDaysSeconds) as NSDate
            query.searchScopes = [environment.homeDirectory]
            query.predicate = NSPredicate(
                format: "(kMDItemIsScreenCapture == 1) && (kMDItemContentTypeTree == 'public.movie') && (kMDItemFSContentChangeDate <= %@)",
                cutoff
            )
            query.sortDescriptors = [NSSortDescriptor(key: kMDItemFSSize as String, ascending: false)]
        }

        return await withCheckedContinuation { continuation in
            let session = SpotlightQuerySession(
                query: query,
                resultLimit: resultLimit,
                continuation: continuation
            )
            session.start()
        }
    }

    // MARK: - Your Call Scanners

    private static func isProtectedAppBundle(_ url: URL, environment: SmartCleanEnvironment) -> Bool {
        let standardizedPath = url.standardizedFileURL.path
        if let selfURL = environment.selfBundleURL {
            let selfPath = selfURL.standardizedFileURL.path
            if standardizedPath == selfPath || standardizedPath.hasPrefix(selfPath + "/") {
                return true
            }
        }
        return AppUninstallService.isSystemIntegrityProtected(at: url)
    }

    private static func isSubpath(_ url: URL, of parent: URL) -> Bool {
        let childPath = url.standardizedFileURL.path
        let parentPath = parent.standardizedFileURL.path
        return childPath == parentPath || childPath.hasPrefix(parentPath + "/")
    }

    private static func formatAgeDetail(since date: Date?, now: Date, prefix: String) -> String {
        guard let date else { return prefix }
        let days = max(1, Int(now.timeIntervalSince(date) / daySeconds))
        let ageString: String
        if days >= 365 {
            let years = max(1, days / 365)
            ageString = String(
                format: GotooL10n.text("smartClean.age.years", defaultValue: "%d yr ago"),
                years
            )
        } else if days >= 60 {
            let months = max(1, days / 30)
            ageString = String(
                format: GotooL10n.text("smartClean.age.months", defaultValue: "%d mo ago"),
                months
            )
        } else {
            ageString = String(
                format: GotooL10n.text("smartClean.age.days", defaultValue: "%d days ago"),
                days
            )
        }
        return "\(prefix) · \(ageString)"
    }

    private static func scanMailAttachments(
        environment: SmartCleanEnvironment,
        isCancelled: @Sendable () -> Bool
    ) -> [SmartCleanItem] {
        let fm = FileManager.default
        let now = environment.nowProvider()
        var results: [SmartCleanItem] = []
        var seenPaths: Set<String> = []
        let maxEntries = 10_000
        var visited = 0

        for rootDir in environment.mailDownloadsDirectories {
            if isCancelled() { return [] }
            guard DirectorySizeCache.isEligibleDirectory(at: rootDir) else { continue }
            guard fm.isReadableFile(atPath: rootDir.path) else { continue }

            guard
                let enumerator = fm.enumerator(
                    at: rootDir,
                    includingPropertiesForKeys: [
                        .isRegularFileKey,
                        .isDirectoryKey,
                        .isSymbolicLinkKey,
                        .fileSizeKey,
                        .contentModificationDateKey,
                        .creationDateKey,
                        .isUbiquitousItemKey,
                        .ubiquitousItemDownloadingStatusKey,
                    ],
                    options: [.skipsHiddenFiles]
                )
            else {
                continue
            }

            while let next = enumerator.nextObject() as? URL {
                if isCancelled() { return [] }
                visited += 1
                if visited > maxEntries { break }

                if enumerator.level > 6 {
                    enumerator.skipDescendants()
                    continue
                }

                let rv = try? next.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey])
                if rv?.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                if rv?.isDirectory == true {
                    continue
                }

                guard isEligibleFile(at: next) else { continue }
                let stdPath = next.standardizedFileURL.path
                guard seenPaths.insert(stdPath).inserted else { continue }

                let size = Int64(rv?.fileSize ?? 0)
                guard size > 0 else { continue }

                let dates = environment.fileDatesProvider(next)
                let isEditedAfterOpen: Bool
                if let firstOpen = dates.firstOpenDate, let modDate = dates.modificationDate {
                    isEditedAfterOpen = modDate.timeIntervalSince(firstOpen) > 2
                } else if let created = dates.creationDate, let modDate = dates.modificationDate {
                    isEditedAfterOpen = modDate.timeIntervalSince(created) > 60
                } else {
                    isEditedAfterOpen = false
                }

                let heldReason: String?
                let detail: String
                if isEditedAfterOpen {
                    let reason = GotooL10n.text(
                        "smartClean.mail.heldApartReason",
                        defaultValue: "Edited after opening — held apart from Select All"
                    )
                    heldReason = reason
                    detail = reason
                } else {
                    heldReason = nil
                    detail = formatAgeDetail(
                        since: dates.modificationDate ?? dates.creationDate,
                        now: now,
                        prefix: abbreviatedPath(next, home: environment.homeDirectory)
                    )
                }

                results.append(
                    SmartCleanItem(
                        url: next,
                        displayName: next.lastPathComponent,
                        detail: detail,
                        sizeBytes: size,
                        itemCount: 1,
                        isDirectory: false,
                        tier: .yourCall,
                        categoryKind: .mailAttachments,
                        isSelected: false,
                        isHeldApart: isEditedAfterOpen,
                        heldApartReason: heldReason
                    )
                )
            }
        }
        return results.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    private struct InstalledAppAnchors: Sendable {
        let bundleIDs: Set<String>
        let normalizedNames: Set<String>
    }

    private static func discoverInstalledAppAnchors(
        environment: AppUninstallEnvironment,
        isCancelled: @Sendable () -> Bool
    ) -> InstalledAppAnchors {
        let fm = FileManager.default
        var bundleIDs: Set<String> = []
        var normalizedNames: Set<String> = []

        for dir in environment.managedApplicationsDirectories {
            if isCancelled() { return InstalledAppAnchors(bundleIDs: [], normalizedNames: []) }
            let entries =
                (try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
            for entry in entries {
                if isCancelled() { return InstalledAppAnchors(bundleIDs: [], normalizedNames: []) }
                guard AppUninstallService.isInstalledAppBundle(entry, environment: environment) else {
                    continue
                }
                let fileName = entry.deletingPathExtension().lastPathComponent
                let normFile = normalizeAppIdentifier(fileName)
                if normFile.count >= 2 {
                    normalizedNames.insert(normFile)
                }

                let plistURL = entry.appendingPathComponent("Contents/Info.plist")
                if let data = try? Data(contentsOf: plistURL),
                    let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                {
                    if let bundleID = (plist["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                        !bundleID.isEmpty
                    {
                        bundleIDs.insert(bundleID)
                    }
                    for key in ["CFBundleName", "CFBundleDisplayName"] {
                        if let name = (plist[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                            let norm = normalizeAppIdentifier(name)
                            if norm.count >= 2 {
                                normalizedNames.insert(norm)
                            }
                        }
                    }
                }
            }
        }
        return InstalledAppAnchors(bundleIDs: bundleIDs, normalizedNames: normalizedNames)
    }

    private static func matchesInstalledAppOrSystem(
        folderName: String,
        anchors: InstalledAppAnchors,
        selfBundleIdentifier: String?
    ) -> Bool {
        let trimmed = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        guard !lowered.isEmpty else { return true }

        if lowered.hasPrefix("com.apple.") || lowered.hasPrefix("apple.") || systemLibraryFolderAllowlist.contains(lowered) {
            return true
        }
        if let selfID = selfBundleIdentifier?.lowercased(), !selfID.isEmpty,
            lowered == selfID || lowered.hasPrefix(selfID + ".")
        {
            return true
        }

        let strippedState = lowered.hasSuffix(".savedstate") ? String(lowered.dropLast(".savedstate".count)) : lowered
        if anchors.bundleIDs.contains(lowered) || anchors.bundleIDs.contains(strippedState) {
            return true
        }
        for bundleID in anchors.bundleIDs where strippedState.hasPrefix(bundleID + ".") {
            return true
        }

        let normalized = normalizeAppIdentifier(strippedState)
        if normalized.count >= 2, anchors.normalizedNames.contains(normalized) {
            return true
        }
        // Also check last reverse-DNS component against installed app names (e.g. "com.example.firefox" -> "firefox").
        if let lastSegment = strippedState.split(separator: ".").last {
            let normLast = normalizeAppIdentifier(String(lastSegment))
            if normLast.count >= 3, anchors.normalizedNames.contains(normLast) {
                return true
            }
        }
        return false
    }

    private static func scanAppLeftovers(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> [SmartCleanItem] {
        let now = environment.nowProvider()
        let cutoff = now.addingTimeInterval(-ninetyDaysSeconds)
        let developerCachePaths = Set(
            developerCacheSpecs.map {
                environment.homeDirectory.appendingPathComponent($0.relativePath, isDirectory: true).standardizedFileURL.path
            }
        )

        let candidates: [DatedDirectoryCandidate] = await BlockingIOExecutor.run(qos: .userInitiated) {
            guard !isCancelled() else { return [] }
            let uninstallEnv = AppUninstallEnvironment(
                userHomeDirectory: environment.homeDirectory,
                managedApplicationsDirectories: environment.managedApplicationsDirectories,
                selfBundleURL: environment.selfBundleURL,
                selfBundleIdentifier: environment.selfBundleIdentifier
            )
            let anchors = discoverInstalledAppAnchors(environment: uninstallEnv, isCancelled: isCancelled)
            if isCancelled() { return [] }

            let userLibrary = environment.homeDirectory.appendingPathComponent("Library", isDirectory: true)
            let subpaths = [
                "Application Support",
                "Caches",
                "Containers",
                "Saved Application State",
                "HTTPStorages",
                "WebKit",
                "Logs",
            ]
            let fm = FileManager.default
            var found: [DatedDirectoryCandidate] = []

            for subpath in subpaths {
                if isCancelled() { return [] }
                let containerDir = userLibrary.appendingPathComponent(subpath, isDirectory: true)
                guard DirectorySizeCache.isEligibleDirectory(at: containerDir), fm.isReadableFile(atPath: containerDir.path) else {
                    continue
                }
                let children =
                    (try? fm.contentsOfDirectory(
                        at: containerDir,
                        includingPropertiesForKeys: [
                            .isDirectoryKey,
                            .isSymbolicLinkKey,
                            .isPackageKey,
                            .contentModificationDateKey,
                            .isUbiquitousItemKey,
                            .ubiquitousItemDownloadingStatusKey,
                        ],
                        options: [.skipsHiddenFiles]
                    )) ?? []
                for child in children {
                    if isCancelled() { return [] }
                    let stdPath = child.standardizedFileURL.path
                    if developerCachePaths.contains(stdPath) {
                        continue
                    }
                    guard DirectorySizeCache.isEligibleDirectory(at: child) else { continue }
                    if matchesInstalledAppOrSystem(
                        folderName: child.lastPathComponent,
                        anchors: anchors,
                        selfBundleIdentifier: environment.selfBundleIdentifier
                    ) {
                        continue
                    }
                    guard let modDate = (try? child.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate),
                        modDate <= cutoff
                    else {
                        continue
                    }
                    found.append(DatedDirectoryCandidate(url: child, modDate: modDate))
                }
            }
            return found
        }

        let results = await sizeDirectoriesInParallel(
            candidates: candidates,
            environment: environment,
            isCancelled: isCancelled,
            urlForCandidate: { $0.url },
            makeItem: { candidate, sized in
                let detail = formatAgeDetail(
                    since: candidate.modDate,
                    now: now,
                    prefix: abbreviatedPath(candidate.url, home: environment.homeDirectory)
                )
                return SmartCleanItem(
                    url: candidate.url,
                    displayName: candidate.url.lastPathComponent,
                    detail: detail,
                    sizeBytes: sized.bytes,
                    itemCount: max(1, sized.itemCount),
                    isDirectory: true,
                    tier: .yourCall,
                    categoryKind: .appLeftovers,
                    isSelected: false
                )
            }
        )
        return sortItemsDeterministically(results)
    }

    private static func scanBigStaleFiles(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> [SmartCleanItem] {
        let now = environment.nowProvider()
        let cutoff = now.addingTimeInterval(-sixMonthsSeconds)
        let minBytes = environment.bigStaleFileMinBytes
        let userLibrary = environment.homeDirectory.appendingPathComponent("Library", isDirectory: true)
        let userTrash = environment.homeDirectory.appendingPathComponent(".Trash", isDirectory: true)

        if let spotlightRecords = await environment.spotlightQueryProvider(.bigStaleFiles, environment) {
            return await BlockingIOExecutor.run(qos: .userInitiated) {
                var results: [SmartCleanItem] = []
                var seenPaths: Set<String> = []
                for record in spotlightRecords {
                    if isCancelled() { return [] }
                    let url = record.url.standardizedFileURL
                    guard seenPaths.insert(url.path).inserted else { continue }
                    guard !isSubpath(url, of: userLibrary), !isSubpath(url, of: userTrash) else { continue }
                    guard isEligibleFile(at: url) else { continue }

                    let rv = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                    let size = record.sizeBytes ?? Int64(rv?.fileSize ?? 0)
                    guard size > minBytes else { continue }

                    let effectiveDate = record.lastUsedDate ?? record.contentModificationDate ?? rv?.contentModificationDate
                    guard let effectiveDate, effectiveDate <= cutoff else { continue }

                    let detail = formatAgeDetail(
                        since: effectiveDate,
                        now: now,
                        prefix: abbreviatedPath(url, home: environment.homeDirectory)
                    )
                    results.append(
                        SmartCleanItem(
                            url: url,
                            displayName: url.lastPathComponent,
                            detail: detail,
                            sizeBytes: size,
                            itemCount: 1,
                            isDirectory: false,
                            tier: .yourCall,
                            categoryKind: .bigStaleFiles,
                            isSelected: false
                        )
                    )
                }
                return results.sorted { $0.sizeBytes > $1.sizeBytes }
            }
        }

        // Bounded filesystem fallback when Spotlight is unavailable.
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            guard !isCancelled() else { return [] }
            let fm = FileManager.default
            guard DirectorySizeCache.isEligibleDirectory(at: environment.homeDirectory),
                fm.isReadableFile(atPath: environment.homeDirectory.path)
            else {
                return []
            }
            guard
                let enumerator = fm.enumerator(
                    at: environment.homeDirectory,
                    includingPropertiesForKeys: [
                        .isRegularFileKey,
                        .isDirectoryKey,
                        .isPackageKey,
                        .isSymbolicLinkKey,
                        .fileSizeKey,
                        .contentModificationDateKey,
                    ],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                )
            else {
                return []
            }

            var results: [SmartCleanItem] = []
            let maxEntries = 15_000
            var visited = 0
            let skipTopDirs: Set<String> = ["Library", "Applications", "node_modules", ".git"]

            while let next = enumerator.nextObject() as? URL {
                if isCancelled() { return [] }
                visited += 1
                if visited > maxEntries { break }

                let rv = try? next.resourceValues(forKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                    .isPackageKey,
                    .fileSizeKey,
                    .contentModificationDateKey,
                ])
                if rv?.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                if rv?.isDirectory == true {
                    if enumerator.level >= 6 || rv?.isPackage == true || skipTopDirs.contains(next.lastPathComponent) {
                        enumerator.skipDescendants()
                    }
                    continue
                }

                let size = Int64(rv?.fileSize ?? 0)
                guard size > minBytes else { continue }
                guard let modDate = rv?.contentModificationDate, modDate <= cutoff else { continue }
                guard isEligibleFile(at: next) else { continue }

                let detail = formatAgeDetail(
                    since: modDate,
                    now: now,
                    prefix: abbreviatedPath(next, home: environment.homeDirectory)
                )
                results.append(
                    SmartCleanItem(
                        url: next,
                        displayName: next.lastPathComponent,
                        detail: detail,
                        sizeBytes: size,
                        itemCount: 1,
                        isDirectory: false,
                        tier: .yourCall,
                        categoryKind: .bigStaleFiles,
                        isSelected: false
                    )
                )
            }
            return results.sorted { $0.sizeBytes > $1.sizeBytes }
        }
    }

    private static func scanUnusedApps(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> [SmartCleanItem] {
        let now = environment.nowProvider()
        let cutoff = now.addingTimeInterval(-sixMonthsSeconds)
        let uninstallEnv = AppUninstallEnvironment(
            userHomeDirectory: environment.homeDirectory,
            managedApplicationsDirectories: environment.managedApplicationsDirectories,
            selfBundleURL: environment.selfBundleURL,
            selfBundleIdentifier: environment.selfBundleIdentifier
        )

        let candidates: [UnusedAppCandidate]
        if let spotlightRecords = await environment.spotlightQueryProvider(.unusedApps, environment) {
            candidates = await BlockingIOExecutor.run(qos: .userInitiated) {
                var list: [UnusedAppCandidate] = []
                var seen: Set<String> = []
                for record in spotlightRecords {
                    if isCancelled() { return [] }
                    let url = record.url.standardizedFileURL
                    guard seen.insert(url.path).inserted else { continue }
                    guard AppUninstallService.isInstalledAppBundle(url, environment: uninstallEnv) else { continue }
                    guard !isProtectedAppBundle(url, environment: environment) else { continue }
                    guard DirectorySizeCache.isEligibleDirectory(at: url, allowPackageRoot: true) else { continue }

                    let fallbackMod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                    guard let lastUsed = record.lastUsedDate ?? record.contentModificationDate ?? fallbackMod,
                        lastUsed <= cutoff
                    else {
                        continue
                    }
                    list.append(UnusedAppCandidate(url: url, lastUsed: lastUsed, sizeHint: record.sizeBytes))
                }
                return list
            }
        } else {
            candidates = await BlockingIOExecutor.run(qos: .userInitiated) {
                let fm = FileManager.default
                var list: [UnusedAppCandidate] = []
                var seen: Set<String> = []
                for dir in environment.managedApplicationsDirectories {
                    if isCancelled() { return [] }
                    guard fm.isReadableFile(atPath: dir.path) else { continue }
                    let entries =
                        (try? fm.contentsOfDirectory(
                            at: dir,
                            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey, .contentModificationDateKey],
                            options: [.skipsHiddenFiles]
                        )) ?? []
                    for entry in entries {
                        if isCancelled() { return [] }
                        let url = entry.standardizedFileURL
                        guard seen.insert(url.path).inserted else { continue }
                        guard AppUninstallService.isInstalledAppBundle(url, environment: uninstallEnv) else { continue }
                        guard !isProtectedAppBundle(url, environment: environment) else { continue }
                        guard DirectorySizeCache.isEligibleDirectory(at: url, allowPackageRoot: true) else { continue }

                        let dates = environment.fileDatesProvider(url)
                        guard let lastUsed = dates.lastUsedDate ?? dates.modificationDate, lastUsed <= cutoff else {
                            continue
                        }
                        list.append(UnusedAppCandidate(url: url, lastUsed: lastUsed, sizeHint: nil))
                    }
                }
                return list
            }
        }

        let lastOpenedPrefix = GotooL10n.text("smartClean.unusedApp.lastOpened", defaultValue: "Last opened")
        var results: [SmartCleanItem] = []
        var candidatesToSize: [UnusedAppCandidate] = []
        for candidate in candidates {
            if isCancelled() { return [] }
            if let hint = candidate.sizeHint, hint > 0 {
                let appName = candidate.url.deletingPathExtension().lastPathComponent
                let detail = formatAgeDetail(
                    since: candidate.lastUsed,
                    now: now,
                    prefix: lastOpenedPrefix
                )
                results.append(
                    SmartCleanItem(
                        url: candidate.url,
                        displayName: appName,
                        detail: detail,
                        sizeBytes: hint,
                        itemCount: 1,
                        isDirectory: true,
                        allowPackageRoot: true,
                        tier: .yourCall,
                        categoryKind: .unusedApps,
                        isSelected: false
                    )
                )
            } else {
                candidatesToSize.append(candidate)
            }
        }

        let sizedItems = await sizeDirectoriesInParallel(
            candidates: candidatesToSize,
            environment: environment,
            isCancelled: isCancelled,
            urlForCandidate: { $0.url },
            allowPackageRoot: { _ in true },
            makeItem: { candidate, sized in
                let appName = candidate.url.deletingPathExtension().lastPathComponent
                let detail = formatAgeDetail(
                    since: candidate.lastUsed,
                    now: now,
                    prefix: lastOpenedPrefix
                )
                return SmartCleanItem(
                    url: candidate.url,
                    displayName: appName,
                    detail: detail,
                    sizeBytes: sized.bytes,
                    itemCount: max(1, sized.itemCount),
                    isDirectory: true,
                    allowPackageRoot: true,
                    tier: .yourCall,
                    categoryKind: .unusedApps,
                    isSelected: false
                )
            }
        )
        guard !isCancelled() else { return [] }
        results.append(contentsOf: sizedItems)
        return sortItemsDeterministically(results)
    }

    private static func isScreenRecordingFile(at url: URL, isSpotlightScreenCapture: Bool) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard screenRecordingVideoExtensions.contains(ext) else { return false }
        if isSpotlightScreenCapture {
            return true
        }
        if POSIXExtendedAttributes.size(named: "com.apple.metadata:kMDItemIsScreenCapture", atPath: url.path) >= 0 {
            return true
        }
        let loweredName = url.lastPathComponent.lowercased()
        return screenRecordingPrefixes.contains { loweredName.hasPrefix($0) }
    }

    private static func scanScreenRecordings(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> [SmartCleanItem] {
        let now = environment.nowProvider()
        let cutoff = now.addingTimeInterval(-thirtyDaysSeconds)

        if let spotlightRecords = await environment.spotlightQueryProvider(.screenRecordings, environment) {
            return await BlockingIOExecutor.run(qos: .userInitiated) {
                var results: [SmartCleanItem] = []
                var seenPaths: Set<String> = []
                for record in spotlightRecords {
                    if isCancelled() { return [] }
                    let url = record.url.standardizedFileURL
                    guard seenPaths.insert(url.path).inserted else { continue }
                    guard isEligibleFile(at: url) else { continue }
                    guard isScreenRecordingFile(at: url, isSpotlightScreenCapture: record.isScreenCapture) else { continue }

                    let rv = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                    let size = record.sizeBytes ?? Int64(rv?.fileSize ?? 0)
                    guard size > 0 else { continue }
                    guard let modDate = record.contentModificationDate ?? rv?.contentModificationDate, modDate <= cutoff else {
                        continue
                    }

                    let detail = formatAgeDetail(
                        since: modDate,
                        now: now,
                        prefix: abbreviatedPath(url, home: environment.homeDirectory)
                    )
                    results.append(
                        SmartCleanItem(
                            url: url,
                            displayName: url.lastPathComponent,
                            detail: detail,
                            sizeBytes: size,
                            itemCount: 1,
                            isDirectory: false,
                            tier: .yourCall,
                            categoryKind: .screenRecordings,
                            isSelected: false
                        )
                    )
                }
                return results.sorted { $0.sizeBytes > $1.sizeBytes }
            }
        }

        // Bounded filesystem fallback over Desktop, Movies, and Downloads (depth <= 2).
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            let fm = FileManager.default
            var results: [SmartCleanItem] = []
            var seenPaths: Set<String> = []
            let maxEntries = 5_000
            var visited = 0

            for dir in environment.screenRecordingsDirectories {
                if isCancelled() { return [] }
                guard DirectorySizeCache.isEligibleDirectory(at: dir), fm.isReadableFile(atPath: dir.path) else {
                    continue
                }
                guard
                    let enumerator = fm.enumerator(
                        at: dir,
                        includingPropertiesForKeys: [
                            .isRegularFileKey,
                            .isDirectoryKey,
                            .isSymbolicLinkKey,
                            .fileSizeKey,
                            .contentModificationDateKey,
                        ],
                        options: [.skipsHiddenFiles, .skipsPackageDescendants]
                    )
                else {
                    continue
                }
                while let next = enumerator.nextObject() as? URL {
                    if isCancelled() { return [] }
                    visited += 1
                    if visited > maxEntries { break }

                    let rv = try? next.resourceValues(forKeys: [
                        .isDirectoryKey,
                        .isSymbolicLinkKey,
                        .fileSizeKey,
                        .contentModificationDateKey,
                    ])
                    if rv?.isSymbolicLink == true {
                        enumerator.skipDescendants()
                        continue
                    }
                    if rv?.isDirectory == true {
                        if enumerator.level >= 2 {
                            enumerator.skipDescendants()
                        }
                        continue
                    }
                    let stdPath = next.standardizedFileURL.path
                    guard seenPaths.insert(stdPath).inserted else { continue }
                    guard isScreenRecordingFile(at: next, isSpotlightScreenCapture: false) else { continue }
                    guard isEligibleFile(at: next) else { continue }

                    let size = Int64(rv?.fileSize ?? 0)
                    guard size > 0 else { continue }
                    guard let modDate = rv?.contentModificationDate, modDate <= cutoff else { continue }

                    let detail = formatAgeDetail(
                        since: modDate,
                        now: now,
                        prefix: abbreviatedPath(next, home: environment.homeDirectory)
                    )
                    results.append(
                        SmartCleanItem(
                            url: next,
                            displayName: next.lastPathComponent,
                            detail: detail,
                            sizeBytes: size,
                            itemCount: 1,
                            isDirectory: false,
                            tier: .yourCall,
                            categoryKind: .screenRecordings,
                            isSelected: false
                        )
                    )
                }
            }
            return results.sorted { $0.sizeBytes > $1.sizeBytes }
        }
    }

    private static func scanOldDownloads(
        environment: SmartCleanEnvironment,
        excludedPaths: Set<String>,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> [SmartCleanItem] {
        let now = environment.nowProvider()
        let cutoff = now.addingTimeInterval(-ninetyDaysSeconds)

        let candidates: [OldDownloadCandidate] = await BlockingIOExecutor.run(qos: .userInitiated) {
            guard !isCancelled() else { return [] }
            let fm = FileManager.default
            guard DirectorySizeCache.isEligibleDirectory(at: environment.downloadsDirectory),
                fm.isReadableFile(atPath: environment.downloadsDirectory.path)
            else {
                return []
            }
            let entries =
                (try? fm.contentsOfDirectory(
                    at: environment.downloadsDirectory,
                    includingPropertiesForKeys: [
                        .isRegularFileKey,
                        .isDirectoryKey,
                        .isSymbolicLinkKey,
                        .fileSizeKey,
                        .contentModificationDateKey,
                    ],
                    options: [.skipsHiddenFiles]
                )) ?? []

            var list: [OldDownloadCandidate] = []
            for entry in entries {
                if isCancelled() { return [] }
                let stdPath = entry.standardizedFileURL.path
                if excludedPaths.contains(stdPath) {
                    continue
                }
                let rv = try? entry.resourceValues(forKeys: [
                    .isDirectoryKey,
                    .isSymbolicLinkKey,
                    .fileSizeKey,
                    .contentModificationDateKey,
                ])
                guard rv?.isSymbolicLink != true else { continue }
                guard let modDate = rv?.contentModificationDate, modDate <= cutoff else { continue }

                if rv?.isDirectory == true {
                    guard DirectorySizeCache.isEligibleDirectory(at: entry, allowPackageRoot: true) else { continue }
                    list.append(OldDownloadCandidate(url: entry, isDir: true, modDate: modDate, fileSize: 0))
                } else {
                    guard isEligibleFile(at: entry) else { continue }
                    let size = Int64(rv?.fileSize ?? 0)
                    guard size > 0 else { continue }
                    list.append(OldDownloadCandidate(url: entry, isDir: false, modDate: modDate, fileSize: size))
                }
            }
            return list
        }

        var results: [SmartCleanItem] = []
        var directoryCandidates: [OldDownloadCandidate] = []
        for candidate in candidates {
            if isCancelled() { return [] }
            if candidate.isDir {
                directoryCandidates.append(candidate)
            } else {
                let detail = formatAgeDetail(
                    since: candidate.modDate,
                    now: now,
                    prefix: abbreviatedPath(candidate.url, home: environment.homeDirectory)
                )
                results.append(
                    SmartCleanItem(
                        url: candidate.url,
                        displayName: candidate.url.lastPathComponent,
                        detail: detail,
                        sizeBytes: candidate.fileSize,
                        itemCount: 1,
                        isDirectory: false,
                        allowPackageRoot: false,
                        tier: .yourCall,
                        categoryKind: .oldDownloads,
                        isSelected: false
                    )
                )
            }
        }

        let sizedDirectories = await sizeDirectoriesInParallel(
            candidates: directoryCandidates,
            environment: environment,
            isCancelled: isCancelled,
            urlForCandidate: { $0.url },
            allowPackageRoot: { _ in true },
            makeItem: { candidate, sized in
                let detail = formatAgeDetail(
                    since: candidate.modDate,
                    now: now,
                    prefix: abbreviatedPath(candidate.url, home: environment.homeDirectory)
                )
                return SmartCleanItem(
                    url: candidate.url,
                    displayName: candidate.url.lastPathComponent,
                    detail: detail,
                    sizeBytes: sized.bytes,
                    itemCount: max(1, sized.itemCount),
                    isDirectory: true,
                    allowPackageRoot: true,
                    tier: .yourCall,
                    categoryKind: .oldDownloads,
                    isSelected: false
                )
            }
        )
        guard !isCancelled() else { return [] }
        results.append(contentsOf: sizedDirectories)
        return sortItemsDeterministically(results)
    }

    private static func scanStaleNodeModules(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> [SmartCleanItem] {
        let now = environment.nowProvider()
        let cutoff = now.addingTimeInterval(-sixMonthsSeconds)

        let candidates: [DatedDirectoryCandidate] = await BlockingIOExecutor.run(qos: .userInitiated) {
            let fm = FileManager.default
            var found: [DatedDirectoryCandidate] = []
            var seenPaths: Set<String> = []
            let maxEntries = 20_000
            var visited = 0
            let skipDirs: Set<String> = ["Library", "Applications", "Movies", "Music", "Pictures", ".git", ".Trash"]

            for root in environment.projectSearchDirectories {
                if isCancelled() { return [] }
                guard DirectorySizeCache.isEligibleDirectory(at: root), fm.isReadableFile(atPath: root.path) else {
                    continue
                }
                guard
                    let enumerator = fm.enumerator(
                        at: root,
                        includingPropertiesForKeys: [
                            .isDirectoryKey,
                            .isPackageKey,
                            .isSymbolicLinkKey,
                            .contentModificationDateKey,
                        ],
                        options: [.skipsHiddenFiles, .skipsPackageDescendants]
                    )
                else {
                    continue
                }

                while let next = enumerator.nextObject() as? URL {
                    if isCancelled() { return [] }
                    visited += 1
                    if visited > maxEntries { break }

                    let rv = try? next.resourceValues(forKeys: [
                        .isDirectoryKey,
                        .isSymbolicLinkKey,
                        .isPackageKey,
                        .contentModificationDateKey,
                    ])
                    if rv?.isSymbolicLink == true {
                        enumerator.skipDescendants()
                        continue
                    }
                    guard rv?.isDirectory == true else { continue }

                    let name = next.lastPathComponent
                    if name == "node_modules" {
                        enumerator.skipDescendants()
                        let stdPath = next.standardizedFileURL.path
                        guard seenPaths.insert(stdPath).inserted else { continue }
                        guard DirectorySizeCache.isEligibleDirectory(at: next) else { continue }
                        guard let modDate = rv?.contentModificationDate, modDate <= cutoff else { continue }
                        found.append(DatedDirectoryCandidate(url: next, modDate: modDate))
                        continue
                    }

                    if enumerator.level >= 6 || rv?.isPackage == true || skipDirs.contains(name) {
                        enumerator.skipDescendants()
                    }
                }
            }
            return found
        }

        let results = await sizeDirectoriesInParallel(
            candidates: candidates,
            environment: environment,
            isCancelled: isCancelled,
            urlForCandidate: { $0.url },
            makeItem: { candidate, sized in
                let parentName = candidate.url.deletingLastPathComponent().lastPathComponent
                let displayName = parentName.isEmpty ? "node_modules" : "\(parentName)/node_modules"
                let detail = formatAgeDetail(
                    since: candidate.modDate,
                    now: now,
                    prefix: abbreviatedPath(candidate.url, home: environment.homeDirectory)
                )
                return SmartCleanItem(
                    url: candidate.url,
                    displayName: displayName,
                    detail: detail,
                    sizeBytes: sized.bytes,
                    itemCount: max(1, sized.itemCount),
                    isDirectory: true,
                    tier: .yourCall,
                    categoryKind: .staleNodeModules,
                    isSelected: false
                )
            }
        )
        return sortItemsDeterministically(results)
    }
}
