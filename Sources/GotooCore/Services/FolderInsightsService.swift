import Foundation
import GotooAI

/// Context describing the active pane's current folder when inspector selection is empty.
public struct FolderInsightsContext: Sendable, Equatable {
    public let folderURL: URL
    public let displayName: String
    public let isLocalFolder: Bool
    public let isArchive: Bool
    public let isRemote: Bool
    public let entries: [FileEntry]

    public init(
        folderURL: URL,
        displayName: String,
        isLocalFolder: Bool,
        isArchive: Bool = false,
        isRemote: Bool = false,
        entries: [FileEntry]
    ) {
        self.folderURL = folderURL
        self.displayName = displayName
        self.isLocalFolder = isLocalFolder
        self.isArchive = isArchive
        self.isRemote = isRemote
        self.entries = entries
    }

    public static func == (lhs: FolderInsightsContext, rhs: FolderInsightsContext) -> Bool {
        lhs.folderURL == rhs.folderURL
            && lhs.displayName == rhs.displayName
            && lhs.isLocalFolder == rhs.isLocalFolder
            && lhs.isArchive == rhs.isArchive
            && lhs.isRemote == rhs.isRemote
            && FileEntry.listContentEquals(lhs.entries, rhs.entries)
    }
}

/// One clickable space-breakdown row grouped by file kind or top subfolder.
public struct FolderSpaceBreakdownItem: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case fileCategory(DownloadsTidyCategory)
        case subfolder(url: URL, name: String)
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let symbolName: String
    public let bytes: Int64
    public let itemCount: Int
    public let matchingURLs: Set<URL>
    public let shareFraction: Double

    public init(
        id: String,
        kind: Kind,
        title: String,
        symbolName: String,
        bytes: Int64,
        itemCount: Int,
        matchingURLs: Set<URL>,
        shareFraction: Double
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.symbolName = symbolName
        self.bytes = bytes
        self.itemCount = itemCount
        self.matchingURLs = matchingURLs
        self.shareFraction = shareFraction
    }
}

/// Contextual cleanup suggestion surfaced in the zero-selection folder inspector.
public struct FolderCleanupSuggestion: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case looseFiles(count: Int)
        case largeFiles(count: Int, totalBytes: Int64)
        case installedInstallers(count: Int, totalBytes: Int64, matchedAppNames: [String])
        case screenshots(count: Int)
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let detail: String
    public let symbolName: String
    public let matchingURLs: Set<URL>

    public init(
        id: String,
        kind: Kind,
        title: String,
        detail: String,
        symbolName: String,
        matchingURLs: Set<URL>
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.symbolName = symbolName
        self.matchingURLs = matchingURLs
    }
}

/// Immutable snapshot rendered by `FolderInsightsView`.
public struct FolderInsightsSnapshot: Sendable, Equatable {
    public let folderURL: URL
    public let displayName: String
    public let isLocalFolder: Bool
    public let isArchive: Bool
    public let isRemote: Bool
    public let totalItemCount: Int
    public let folderCount: Int
    public let fileCount: Int
    public let immediateKnownBytes: Int64
    public let recursiveTotalBytes: Int64?
    public let isCalculatingSize: Bool
    public let breakdown: [FolderSpaceBreakdownItem]
    public let suggestions: [FolderCleanupSuggestion]
    public let hasLooseFiles: Bool
    public let hasScreenshots: Bool
    public let hasInstalledInstallers: Bool

    public var effectiveTotalBytes: Int64 {
        recursiveTotalBytes ?? immediateKnownBytes
    }

    public init(
        folderURL: URL,
        displayName: String,
        isLocalFolder: Bool,
        isArchive: Bool,
        isRemote: Bool,
        totalItemCount: Int,
        folderCount: Int,
        fileCount: Int,
        immediateKnownBytes: Int64,
        recursiveTotalBytes: Int64?,
        isCalculatingSize: Bool,
        breakdown: [FolderSpaceBreakdownItem],
        suggestions: [FolderCleanupSuggestion],
        hasLooseFiles: Bool,
        hasScreenshots: Bool,
        hasInstalledInstallers: Bool
    ) {
        self.folderURL = folderURL
        self.displayName = displayName
        self.isLocalFolder = isLocalFolder
        self.isArchive = isArchive
        self.isRemote = isRemote
        self.totalItemCount = totalItemCount
        self.folderCount = folderCount
        self.fileCount = fileCount
        self.immediateKnownBytes = immediateKnownBytes
        self.recursiveTotalBytes = recursiveTotalBytes
        self.isCalculatingSize = isCalculatingSize
        self.breakdown = breakdown
        self.suggestions = suggestions
        self.hasLooseFiles = hasLooseFiles
        self.hasScreenshots = hasScreenshots
        self.hasInstalledInstallers = hasInstalledInstallers
    }
}

/// Computes immediate and asynchronously enriched zero-selection folder insights.
public enum FolderInsightsService: Sendable {

    public static let largeFileThresholdBytes: Int64 = 50 * 1_000_000
    public static let maxBreakdownRows: Int = 6
    public static let maxScannedSubfolders: Int = 6

    /// Synchronously builds an initial insights snapshot from visible pane entries without disk I/O.
    public static func buildImmediateSnapshot(for context: FolderInsightsContext) -> FolderInsightsSnapshot {
        let stats = analyzeImmediateEntries(context.entries)
        let breakdown = buildBreakdown(
            categoryBuckets: stats.categoryBuckets,
            subfolderItems: [],
            denominatorBytes: max(stats.immediateKnownBytes, 1)
        )
        let suggestions = buildSuggestions(
            isLocalFolder: context.isLocalFolder,
            looseFileURLs: stats.looseFileURLs,
            largeFileURLs: stats.largeFileURLs,
            largeFileBytes: stats.largeFileBytes,
            screenshotURLs: stats.screenshotURLs,
            installedInstallerURLs: [],
            installedInstallerBytes: 0,
            matchedAppNames: []
        )
        return FolderInsightsSnapshot(
            folderURL: context.folderURL,
            displayName: context.displayName,
            isLocalFolder: context.isLocalFolder,
            isArchive: context.isArchive,
            isRemote: context.isRemote,
            totalItemCount: context.entries.count,
            folderCount: stats.folderCount,
            fileCount: stats.fileCount,
            immediateKnownBytes: stats.immediateKnownBytes,
            recursiveTotalBytes: nil,
            isCalculatingSize: context.isLocalFolder,
            breakdown: breakdown,
            suggestions: suggestions,
            hasLooseFiles: !stats.looseFileURLs.isEmpty,
            hasScreenshots: !stats.screenshotURLs.isEmpty,
            hasInstalledInstallers: false
        )
    }

    /// Asynchronously enriches local folder insights using `DirectorySizeCache` and installed-app matching,
    /// cooperatively cancelling whenever the calling task is cancelled.
    public static func computeEnrichedSnapshot(
        for context: FolderInsightsContext,
        sizeCache: DirectorySizeCache = .shared,
        installedAppsOverride: [InstalledAppDescriptor]? = nil
    ) async -> FolderInsightsSnapshot? {
        guard !Task.isCancelled else { return nil }
        guard context.isLocalFolder else {
            return buildImmediateSnapshot(for: context)
        }

        let stats = analyzeImmediateEntries(context.entries)
        let totalResult = await sizeCache.size(for: context.folderURL)
        guard !Task.isCancelled else { return nil }

        let eligibleSubfolders = context.entries.filter { DirectorySizeCache.isEligibleInMemory(entry: $0) }
        var subfolderBreakdown: [(url: URL, name: String, bytes: Int64, itemCount: Int)] = []
        subfolderBreakdown.reserveCapacity(min(eligibleSubfolders.count, maxScannedSubfolders))
        for subfolder in eligibleSubfolders.prefix(maxScannedSubfolders) {
            guard !Task.isCancelled else { return nil }
            if let subResult = await sizeCache.size(for: subfolder.url), subResult.bytes > 0 {
                subfolderBreakdown.append(
                    (url: subfolder.url, name: subfolder.name, bytes: subResult.bytes, itemCount: subResult.itemCount)
                )
            }
        }
        guard !Task.isCancelled else { return nil }

        let dmgEntries = context.entries.filter {
            !$0.isDirectory && !$0.isPackage && !$0.isHidden && $0.fileExtension == "dmg"
        }
        var installedInstallerURLs: Set<URL> = []
        var installedInstallerBytes: Int64 = 0
        var matchedAppNames: [String] = []

        if !dmgEntries.isEmpty {
            let installedApps: [InstalledAppDescriptor]
            if let installedAppsOverride {
                installedApps = installedAppsOverride
            } else {
                installedApps = await BlockingIOExecutor.run(qos: .utility) {
                    InstalledInstallerMatcher.discoverInstalledAppNames()
                }
            }
            guard !Task.isCancelled else { return nil }

            var seenApps: Set<String> = []
            for dmg in dmgEntries {
                let stem = dmg.url.deletingPathExtension().lastPathComponent
                if let matched = InstalledInstallerMatcher.matchInstalledAppName(
                    forInstallerStem: stem,
                    installedApps: installedApps
                ) {
                    installedInstallerURLs.insert(dmg.url)
                    installedInstallerBytes += max(0, dmg.fileSize ?? 0)
                    if seenApps.insert(matched).inserted {
                        matchedAppNames.append(matched)
                    }
                }
            }
        }
        guard !Task.isCancelled else { return nil }

        let recursiveTotal = totalResult?.bytes ?? stats.immediateKnownBytes
        let subfolderSum = subfolderBreakdown.reduce(Int64(0)) { $0 + $1.bytes }
        let denominator = max(recursiveTotal, stats.immediateKnownBytes + subfolderSum, 1)

        let breakdown = buildBreakdown(
            categoryBuckets: stats.categoryBuckets,
            subfolderItems: subfolderBreakdown,
            denominatorBytes: denominator
        )
        let suggestions = buildSuggestions(
            isLocalFolder: true,
            looseFileURLs: stats.looseFileURLs,
            largeFileURLs: stats.largeFileURLs,
            largeFileBytes: stats.largeFileBytes,
            screenshotURLs: stats.screenshotURLs,
            installedInstallerURLs: installedInstallerURLs,
            installedInstallerBytes: installedInstallerBytes,
            matchedAppNames: matchedAppNames
        )

        return FolderInsightsSnapshot(
            folderURL: context.folderURL,
            displayName: context.displayName,
            isLocalFolder: true,
            isArchive: context.isArchive,
            isRemote: context.isRemote,
            totalItemCount: context.entries.count,
            folderCount: stats.folderCount,
            fileCount: stats.fileCount,
            immediateKnownBytes: stats.immediateKnownBytes,
            recursiveTotalBytes: recursiveTotal,
            isCalculatingSize: false,
            breakdown: breakdown,
            suggestions: suggestions,
            hasLooseFiles: !stats.looseFileURLs.isEmpty,
            hasScreenshots: !stats.screenshotURLs.isEmpty,
            hasInstalledInstallers: !installedInstallerURLs.isEmpty
        )
    }

    // MARK: - Helpers

    private struct CategoryBucket {
        var bytes: Int64 = 0
        var urls: Set<URL> = []
    }

    private struct ImmediateStats {
        let folderCount: Int
        let fileCount: Int
        let immediateKnownBytes: Int64
        let categoryBuckets: [DownloadsTidyCategory: CategoryBucket]
        let looseFileURLs: Set<URL>
        let largeFileURLs: Set<URL>
        let largeFileBytes: Int64
        let screenshotURLs: Set<URL>
    }

    private static func analyzeImmediateEntries(_ entries: [FileEntry]) -> ImmediateStats {
        var folderCount = 0
        var fileCount = 0
        var immediateKnownBytes: Int64 = 0
        var categoryBuckets: [DownloadsTidyCategory: CategoryBucket] = [:]
        var looseFileURLs: Set<URL> = []
        var largeFileURLs: Set<URL> = []
        var largeFileBytes: Int64 = 0
        var screenshotURLs: Set<URL> = []

        for entry in entries {
            if entry.isDirectory && !entry.isPackage {
                folderCount += 1
                continue
            }
            fileCount += 1
            let size = max(0, entry.fileSize ?? 0)
            immediateKnownBytes += size

            let category = DownloadsTidyCategory.classify(url: entry.url)
            var bucket = categoryBuckets[category] ?? CategoryBucket()
            bucket.bytes += size
            bucket.urls.insert(entry.url)
            categoryBuckets[category] = bucket

            if !entry.isPackage && !entry.isHidden && !DownloadsTidyPlanner.isTransientDownload(url: entry.url) {
                looseFileURLs.insert(entry.url)
                if category == .images && DownloadsTidyPlanner.isScreenshot(url: entry.url) {
                    screenshotURLs.insert(entry.url)
                }
            }

            if size >= largeFileThresholdBytes {
                largeFileURLs.insert(entry.url)
                largeFileBytes += size
            }
        }

        return ImmediateStats(
            folderCount: folderCount,
            fileCount: fileCount,
            immediateKnownBytes: immediateKnownBytes,
            categoryBuckets: categoryBuckets,
            looseFileURLs: looseFileURLs,
            largeFileURLs: largeFileURLs,
            largeFileBytes: largeFileBytes,
            screenshotURLs: screenshotURLs
        )
    }

    private static func buildBreakdown(
        categoryBuckets: [DownloadsTidyCategory: CategoryBucket],
        subfolderItems: [(url: URL, name: String, bytes: Int64, itemCount: Int)],
        denominatorBytes: Int64
    ) -> [FolderSpaceBreakdownItem] {
        var rawItems: [FolderSpaceBreakdownItem] = []
        rawItems.reserveCapacity(categoryBuckets.count + subfolderItems.count)

        let denom = Double(max(denominatorBytes, 1))

        for (category, bucket) in categoryBuckets where !bucket.urls.isEmpty {
            let fraction = min(1.0, max(0.0, Double(bucket.bytes) / denom))
            rawItems.append(
                FolderSpaceBreakdownItem(
                    id: "category:\(category.rawValue)",
                    kind: .fileCategory(category),
                    title: category.localizedFolderName,
                    symbolName: symbolName(for: category),
                    bytes: bucket.bytes,
                    itemCount: bucket.urls.count,
                    matchingURLs: bucket.urls,
                    shareFraction: fraction
                )
            )
        }

        for sub in subfolderItems {
            let fraction = min(1.0, max(0.0, Double(sub.bytes) / denom))
            rawItems.append(
                FolderSpaceBreakdownItem(
                    id: "subfolder:\(sub.url.standardizedFileURL.path)",
                    kind: .subfolder(url: sub.url, name: sub.name),
                    title: sub.name,
                    symbolName: "folder.fill",
                    bytes: sub.bytes,
                    itemCount: sub.itemCount,
                    matchingURLs: [sub.url],
                    shareFraction: fraction
                )
            )
        }

        rawItems.sort { lhs, rhs in
            if lhs.bytes != rhs.bytes {
                return lhs.bytes > rhs.bytes
            }
            if lhs.itemCount != rhs.itemCount {
                return lhs.itemCount > rhs.itemCount
            }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }

        return Array(rawItems.prefix(maxBreakdownRows))
    }

    private static func buildSuggestions(
        isLocalFolder: Bool,
        looseFileURLs: Set<URL>,
        largeFileURLs: Set<URL>,
        largeFileBytes: Int64,
        screenshotURLs: Set<URL>,
        installedInstallerURLs: Set<URL>,
        installedInstallerBytes: Int64,
        matchedAppNames: [String]
    ) -> [FolderCleanupSuggestion] {
        guard isLocalFolder else { return [] }
        var suggestions: [FolderCleanupSuggestion] = []

        if !installedInstallerURLs.isEmpty {
            let title = String(
                format: GotooL10n.text(
                    "folderInsights.suggestion.installedInstallers.title",
                    defaultValue: "%lld installed installers (.dmg)"
                ),
                Int64(installedInstallerURLs.count)
            )
            let sizeText = FileSizeFormatter.formatSystem(installedInstallerBytes)
            let detail = String(
                format: GotooL10n.text(
                    "folderInsights.suggestion.installedInstallers.detail",
                    defaultValue: "%@ reclaimable · Move to Trash"
                ),
                sizeText
            )
            suggestions.append(
                FolderCleanupSuggestion(
                    id: "installed-installers",
                    kind: .installedInstallers(
                        count: installedInstallerURLs.count,
                        totalBytes: installedInstallerBytes,
                        matchedAppNames: matchedAppNames
                    ),
                    title: title,
                    detail: detail,
                    symbolName: "trash",
                    matchingURLs: installedInstallerURLs
                )
            )
        }

        if looseFileURLs.count >= 3 {
            let title = String(
                format: GotooL10n.text(
                    "folderInsights.suggestion.looseFiles.title",
                    defaultValue: "%lld loose files"
                ),
                Int64(looseFileURLs.count)
            )
            let detail = GotooL10n.text(
                "folderInsights.suggestion.looseFiles.detail",
                defaultValue: "Ready to organize into kind folders"
            )
            suggestions.append(
                FolderCleanupSuggestion(
                    id: "loose-files",
                    kind: .looseFiles(count: looseFileURLs.count),
                    title: title,
                    detail: detail,
                    symbolName: "sparkles",
                    matchingURLs: looseFileURLs
                )
            )
        }

        if !largeFileURLs.isEmpty {
            let title = String(
                format: GotooL10n.text(
                    "folderInsights.suggestion.largeFiles.title",
                    defaultValue: "%lld large files (≥ 50 MB)"
                ),
                Int64(largeFileURLs.count)
            )
            let detail = FileSizeFormatter.formatSystem(largeFileBytes)
            suggestions.append(
                FolderCleanupSuggestion(
                    id: "large-files",
                    kind: .largeFiles(count: largeFileURLs.count, totalBytes: largeFileBytes),
                    title: title,
                    detail: detail,
                    symbolName: "internaldrive",
                    matchingURLs: largeFileURLs
                )
            )
        }

        if !screenshotURLs.isEmpty {
            let title = String(
                format: GotooL10n.text(
                    "folderInsights.suggestion.screenshots.title",
                    defaultValue: "%lld screenshots"
                ),
                Int64(screenshotURLs.count)
            )
            let detail = GotooL10n.text(
                "folderInsights.suggestion.screenshots.detail",
                defaultValue: "Can route to Pictures/Screenshots"
            )
            suggestions.append(
                FolderCleanupSuggestion(
                    id: "screenshots",
                    kind: .screenshots(count: screenshotURLs.count),
                    title: title,
                    detail: detail,
                    symbolName: "camera.viewfinder",
                    matchingURLs: screenshotURLs
                )
            )
        }

        return suggestions
    }

    public static func symbolName(for category: DownloadsTidyCategory) -> String {
        switch category {
        case .images: return "photo"
        case .documents: return "doc.text"
        case .archives: return "doc.zipper"
        case .audio: return "music.note"
        case .video: return "film"
        case .installers: return "shippingbox"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .other: return "doc"
        }
    }
}
