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

    public var tier: SmartCleanTier {
        switch self {
        case .xcodeDerivedData, .npmCache, .homebrewCache, .developerCaches:
            return .safeToClear
        case .redundantInstallers, .duplicateFiles:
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
        matchedInstalledAppName: String? = nil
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
    public var allSelected: Bool { !items.isEmpty && items.allSatisfy(\.isSelected) }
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

    public var systemAndAppsBytes: Int64 {
        max(0, usedBytes - safeReclaimableBytes - yourCallReclaimableBytes)
    }

    public init(
        volumeURL: URL,
        totalBytes: Int64,
        availableBytes: Int64,
        safeReclaimableBytes: Int64,
        yourCallReclaimableBytes: Int64
    ) {
        self.volumeURL = volumeURL
        let clampedTotal = max(0, totalBytes)
        let clampedAvail = min(clampedTotal, max(0, availableBytes))
        self.totalBytes = clampedTotal
        self.availableBytes = clampedAvail
        self.usedBytes = max(0, clampedTotal - clampedAvail)
        self.safeReclaimableBytes = max(0, safeReclaimableBytes)
        self.yourCallReclaimableBytes = max(0, yourCallReclaimableBytes)
    }
}

/// Complete output of a Smart Clean scan.
public struct SmartCleanScanResult: Sendable, Equatable {
    public let volume: SmartCleanVolumeBreakdown
    public let categories: [SmartCleanCategory]
    public let scannedAt: Date
    public let wasCancelled: Bool

    public var totalReclaimableBytes: Int64 {
        categories.reduce(0) { $0 + $1.totalBytes }
    }

    public var totalSelectedBytes: Int64 {
        categories.reduce(0) { $0 + $1.selectedBytes }
    }

    public var totalSelectedCount: Int {
        categories.reduce(0) { $0 + $1.selectedCount }
    }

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

/// Injectable filesystem and sizing environment so unit tests never mutate user caches or `/Applications`.
public struct SmartCleanEnvironment: Sendable {
    public typealias VolumeCapacityProvider = @Sendable (URL) -> (available: Int64, total: Int64)?
    public typealias TrashExecutor = @Sendable ([URL]) -> FileService.PartialTrashResult

    public let homeDirectory: URL
    public let downloadsDirectory: URL
    public let managedApplicationsDirectories: [URL]
    public let volumeTargetURL: URL
    public let duplicateScanDirectories: [URL]
    public let volumeCapacityProvider: VolumeCapacityProvider
    public let directorySizeCache: DirectorySizeCache
    public let trashExecutor: TrashExecutor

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
            volumeCapacityProvider: { url in FileService.volumeCapacityInfo(for: url) },
            directorySizeCache: .shared,
            trashExecutor: { urls in FileService.trashURLsReturningPartialResult(urls) }
        )
    }

    public init(
        homeDirectory: URL,
        downloadsDirectory: URL? = nil,
        managedApplicationsDirectories: [URL]? = nil,
        volumeTargetURL: URL? = nil,
        duplicateScanDirectories: [URL]? = nil,
        volumeCapacityProvider: @escaping VolumeCapacityProvider = { url in FileService.volumeCapacityInfo(for: url) },
        directorySizeCache: DirectorySizeCache = .shared,
        trashExecutor: @escaping TrashExecutor = { urls in FileService.trashURLsReturningPartialResult(urls) }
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
        self.volumeCapacityProvider = volumeCapacityProvider
        self.directorySizeCache = directorySizeCache
        self.trashExecutor = trashExecutor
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
    }

    private static let developerCacheSpecs: [CacheSpec] = [
        CacheSpec(
            categoryKind: .xcodeDerivedData,
            displayName: "Xcode DerivedData",
            relativePath: "Library/Developer/Xcode/DerivedData",
            expandDirectChildren: true
        ),
        CacheSpec(
            categoryKind: .npmCache,
            displayName: "npm Cache",
            relativePath: ".npm",
            expandDirectChildren: false
        ),
        CacheSpec(
            categoryKind: .homebrewCache,
            displayName: "Homebrew Cache",
            relativePath: "Library/Caches/Homebrew",
            expandDirectChildren: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "SwiftPM Cache",
            relativePath: "Library/Caches/org.swift.swiftpm",
            expandDirectChildren: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "CocoaPods Cache",
            relativePath: "Library/Caches/CocoaPods",
            expandDirectChildren: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "pip Cache",
            relativePath: "Library/Caches/pip",
            expandDirectChildren: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "Go Build Cache",
            relativePath: "Library/Caches/go-build",
            expandDirectChildren: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "Yarn Cache",
            relativePath: "Library/Caches/Yarn",
            expandDirectChildren: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "Cargo Registry Cache",
            relativePath: ".cargo/registry/cache",
            expandDirectChildren: false
        ),
        CacheSpec(
            categoryKind: .developerCaches,
            displayName: "Gradle Caches",
            relativePath: ".gradle/caches",
            expandDirectChildren: false
        ),
    ]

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

        var activeProgressMessage: String {
            switch self {
            case .developerCaches:
                return GotooL10n.text("smartClean.progress.caches", defaultValue: "Scanning developer caches…")
            case .redundantInstallers:
                return GotooL10n.text("smartClean.progress.installers", defaultValue: "Checking redundant .dmg installers…")
            case .duplicateFiles:
                return GotooL10n.text("smartClean.progress.duplicates", defaultValue: "Scanning duplicate files…")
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
    }

    private struct ConcurrentStagesOutcome: Sendable {
        let cacheCategories: [SmartCleanCategory]
        let installerItems: [SmartCleanItem]
        let duplicateItems: [SmartCleanItem]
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
        let totalSteps: Int64 = 4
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
                yourCallReclaimableBytes: yourCallBytes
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
        async let installerItems = runRedundantInstallersStage(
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
        return await ConcurrentStagesOutcome(
            cacheCategories: cacheCategories,
            installerItems: installerItems,
            duplicateItems: duplicateItems
        )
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
            var eligibleItems: [SmartCleanItem] = []
            var skipped: [String] = []
            for item in selected {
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

    private static func addSizingTask(
        for target: CacheSizingTarget,
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool,
        into group: inout TaskGroup<SmartCleanItem?>
    ) {
        group.addTask {
            guard !isCancelled() else { return nil }
            guard
                let sized = await environment.directorySizeCache.size(
                    for: target.url,
                    allowPackageRoot: target.allowPackageRoot
                ),
                sized.bytes > 0
            else {
                return nil
            }
            guard !isCancelled() else { return nil }
            return SmartCleanItem(
                url: target.url,
                displayName: target.displayName,
                detail: abbreviatedPath(target.url, home: environment.homeDirectory),
                sizeBytes: sized.bytes,
                itemCount: max(1, sized.itemCount),
                isDirectory: true,
                allowPackageRoot: target.allowPackageRoot,
                tier: target.categoryKind.tier,
                categoryKind: target.categoryKind,
                isSelected: target.categoryKind.tier.isSelectedByDefault
            )
        }
    }

    private static func scanDeveloperCaches(
        environment: SmartCleanEnvironment,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> [SmartCleanCategory] {
        let targets: [CacheSizingTarget] = await BlockingIOExecutor.run(qos: .userInitiated) {
            let fm = FileManager.default
            var collected: [CacheSizingTarget] = []
            for spec in developerCacheSpecs {
                if isCancelled() { return [] }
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
                        if isCancelled() { return [] }
                        guard DirectorySizeCache.isEligibleDirectory(at: child) else { continue }
                        collected.append(
                            CacheSizingTarget(
                                url: child,
                                displayName: child.lastPathComponent,
                                categoryKind: spec.categoryKind,
                                allowPackageRoot: false
                            )
                        )
                    }
                } else {
                    collected.append(
                        CacheSizingTarget(
                            url: rootURL,
                            displayName: spec.displayName,
                            categoryKind: spec.categoryKind,
                            allowPackageRoot: true
                        )
                    )
                }
            }
            return collected
        }

        guard !isCancelled(), !targets.isEmpty else { return [] }

        let maxConcurrency = max(1, environment.directorySizeCache.maxConcurrentScans)
        var itemsByCategory: [SmartCleanCategoryKind: [SmartCleanItem]] = [:]

        await withTaskGroup(of: SmartCleanItem?.self) { group in
            var nextIndex = 0
            let initialBatch = min(maxConcurrency, targets.count)
            while nextIndex < initialBatch && !isCancelled() {
                addSizingTask(
                    for: targets[nextIndex],
                    environment: environment,
                    isCancelled: isCancelled,
                    into: &group
                )
                nextIndex += 1
            }

            while let maybeItem = await group.next() {
                if isCancelled() {
                    group.cancelAll()
                    break
                }
                if let item = maybeItem {
                    itemsByCategory[item.categoryKind, default: []].append(item)
                }
                if nextIndex < targets.count && !isCancelled() {
                    addSizingTask(
                        for: targets[nextIndex],
                        environment: environment,
                        isCancelled: isCancelled,
                        into: &group
                    )
                    nextIndex += 1
                }
            }
        }

        guard !isCancelled() else { return [] }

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
}
