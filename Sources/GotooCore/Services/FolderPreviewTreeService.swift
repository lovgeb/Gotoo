import Foundation

/// A clickable parent path segment for a folder preview breadcrumb bar.
public struct FolderBreadcrumbSegment: Sendable, Equatable {
    public let title: String
    public let url: URL
    public let isCurrent: Bool

    public init(title: String, url: URL, isCurrent: Bool) {
        self.title = title
        self.url = url
        self.isCurrent = isCurrent
    }
}

/// A subfolder node in the two-level folder preview tree.
public struct FolderTreeNode: Sendable, Equatable {
    public let name: String
    public let url: URL
    public let depth: Int
    public let itemCount: Int
    public let itemCountTruncated: Bool
    public let children: [FolderTreeNode]

    public init(
        name: String,
        url: URL,
        depth: Int,
        itemCount: Int,
        itemCountTruncated: Bool = false,
        children: [FolderTreeNode] = []
    ) {
        self.name = name
        self.url = url
        self.depth = depth
        self.itemCount = itemCount
        self.itemCountTruncated = itemCountTruncated
        self.children = children
    }
}

/// Snapshot produced by `FolderPreviewTreeService` for a local, non-package directory.
public struct FolderPreviewTreeSnapshot: Sendable, Equatable {
    public let rootURL: URL
    public let breadcrumbs: [FolderBreadcrumbSegment]
    public let subfolders: [FolderTreeNode]
    public let looseFileCount: Int
    public let looseFileCountTruncated: Bool
    public let totalSubfolderCount: Int
    public let isTruncated: Bool

    public init(
        rootURL: URL,
        breadcrumbs: [FolderBreadcrumbSegment],
        subfolders: [FolderTreeNode],
        looseFileCount: Int,
        looseFileCountTruncated: Bool = false,
        totalSubfolderCount: Int? = nil,
        isTruncated: Bool = false
    ) {
        self.rootURL = rootURL
        self.breadcrumbs = breadcrumbs
        self.subfolders = subfolders
        self.looseFileCount = looseFileCount
        self.looseFileCountTruncated = looseFileCountTruncated
        self.totalSubfolderCount = totalSubfolderCount ?? subfolders.count
        self.isTruncated = isTruncated
    }
}

private final class FolderTreeCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        let value = cancelled
        lock.unlock()
        return value
    }
}

/// Async service enumerating local, non-package directories up to two levels deep
/// with bounded entry caps, symlink-loop protection, hidden-file awareness, and cooperative cancellation.
public actor FolderPreviewTreeService {
    public static let shared = FolderPreviewTreeService()

    public let maxLevel1Folders: Int
    public let maxLevel2FoldersPerParent: Int
    public let maxScanEntriesPerDirectory: Int

    private static let excludedBundleExtensions: Set<String> = [
        "app",
        "framework",
        "xcodeproj",
        "xcworkspace",
        "bundle",
        "kext",
        "pkg",
        "playground",
        "plugin",
        "xpc",
        "appex",
        "prefpane",
    ]

    public init(
        maxLevel1Folders: Int = 40,
        maxLevel2FoldersPerParent: Int = 20,
        maxScanEntriesPerDirectory: Int = 2000
    ) {
        self.maxLevel1Folders = max(1, maxLevel1Folders)
        self.maxLevel2FoldersPerParent = max(1, maxLevel2FoldersPerParent)
        self.maxScanEntriesPerDirectory = max(1, maxScanEntriesPerDirectory)
    }

    /// Builds clickable breadcrumb segments from the user's home directory (or `/` if outside home) to `url`.
    public static func buildBreadcrumbs(for url: URL, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [FolderBreadcrumbSegment] {
        guard url.isFileURL else { return [] }
        let standardized = url.standardizedFileURL
        let homeStandardized = homeDirectory.standardizedFileURL
        let path = standardized.path
        let homePath = homeStandardized.path

        if path == homePath {
            return [FolderBreadcrumbSegment(title: "~", url: homeStandardized, isCurrent: true)]
        }

        if path.hasPrefix(homePath + "/") {
            let relative = String(path.dropFirst(homePath.count + 1))
            let parts = relative.split(separator: "/").map(String.init)
            var segments: [FolderBreadcrumbSegment] = [
                FolderBreadcrumbSegment(title: "~", url: homeStandardized, isCurrent: parts.isEmpty)
            ]
            var runningURL = homeStandardized
            for (idx, part) in parts.enumerated() {
                runningURL = runningURL.appendingPathComponent(part, isDirectory: true)
                segments.append(
                    FolderBreadcrumbSegment(
                        title: part,
                        url: runningURL,
                        isCurrent: idx == parts.count - 1
                    )
                )
            }
            return segments
        }

        let components = standardized.pathComponents
        guard !components.isEmpty else { return [] }
        var segments: [FolderBreadcrumbSegment] = []
        var runningURL = URL(fileURLWithPath: "/", isDirectory: true)
        for (idx, comp) in components.enumerated() {
            if idx == 0 && comp == "/" {
                segments.append(
                    FolderBreadcrumbSegment(
                        title: "/",
                        url: runningURL,
                        isCurrent: components.count == 1
                    )
                )
            } else if comp != "/" {
                runningURL = runningURL.appendingPathComponent(comp, isDirectory: true)
                segments.append(
                    FolderBreadcrumbSegment(
                        title: comp,
                        url: runningURL,
                        isCurrent: idx == components.count - 1
                    )
                )
            }
        }
        return segments
    }

    /// Returns true if `url` is a local, materialized, non-package, non-symlink directory eligible for tree preview.
    public static func isEligibleFolder(at url: URL) -> Bool {
        guard DirectorySizeCache.isEligibleDirectory(at: url, allowPackageRoot: false) else {
            return false
        }
        return !excludedBundleExtensions.contains(url.pathExtension.lowercased())
    }

    /// Asynchronously enumerates `url` up to two subfolder levels deep.
    public func tree(
        for url: URL,
        showHidden: Bool = false
    ) async -> FolderPreviewTreeSnapshot? {
        guard !Task.isCancelled else { return nil }
        guard Self.isEligibleFolder(at: url) else { return nil }

        let cancelFlag = FolderTreeCancellationFlag()
        let l1Cap = maxLevel1Folders
        let l2Cap = maxLevel2FoldersPerParent
        let scanCap = maxScanEntriesPerDirectory

        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                Self.enumerateTwoLevels(
                    rootURL: url,
                    showHidden: showHidden,
                    maxLevel1Folders: l1Cap,
                    maxLevel2FoldersPerParent: l2Cap,
                    maxScanEntriesPerDirectory: scanCap,
                    isCancelled: { cancelFlag.isCancelled || Task.isCancelled }
                )
            }.value
        } onCancel: {
            cancelFlag.cancel()
        }
    }

    private struct DirectoryListing {
        let subfolders: [URL]
        let looseFileCount: Int
        let totalItemCount: Int
        let truncated: Bool
    }

    private static func enumerateTwoLevels(
        rootURL: URL,
        showHidden: Bool,
        maxLevel1Folders: Int,
        maxLevel2FoldersPerParent: Int,
        maxScanEntriesPerDirectory: Int,
        isCancelled: () -> Bool
    ) -> FolderPreviewTreeSnapshot? {
        guard !isCancelled() else { return nil }
        let standardizedRoot = rootURL.standardizedFileURL
        let canonicalRoot = standardizedRoot.resolvingSymlinksInPath().standardizedFileURL.path
        var visitedPaths: Set<String> = [canonicalRoot]

        guard
            let rootListing = listImmediateEntries(
                in: standardizedRoot,
                showHidden: showHidden,
                maxScanEntries: maxScanEntriesPerDirectory,
                visitedCanonicalPaths: visitedPaths,
                isCancelled: isCancelled
            )
        else {
            return nil
        }

        let sortedL1 = rootListing.subfolders.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        let cappedL1 = Array(sortedL1.prefix(maxLevel1Folders))
        var level1Nodes: [FolderTreeNode] = []
        level1Nodes.reserveCapacity(cappedL1.count)

        for l1URL in cappedL1 {
            if isCancelled() { return nil }
            let l1Canonical = l1URL.resolvingSymlinksInPath().standardizedFileURL.path
            guard !visitedPaths.contains(l1Canonical) else { continue }
            visitedPaths.insert(l1Canonical)

            guard
                let l1Listing = listImmediateEntries(
                    in: l1URL,
                    showHidden: showHidden,
                    maxScanEntries: maxScanEntriesPerDirectory,
                    visitedCanonicalPaths: visitedPaths,
                    isCancelled: isCancelled
                )
            else {
                if isCancelled() { return nil }
                level1Nodes.append(
                    FolderTreeNode(
                        name: l1URL.lastPathComponent,
                        url: l1URL,
                        depth: 0,
                        itemCount: 0,
                        itemCountTruncated: false,
                        children: []
                    )
                )
                continue
            }

            let sortedL2 = l1Listing.subfolders.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            let cappedL2 = Array(sortedL2.prefix(maxLevel2FoldersPerParent))
            var level2Nodes: [FolderTreeNode] = []
            level2Nodes.reserveCapacity(cappedL2.count)

            for l2URL in cappedL2 {
                if isCancelled() { return nil }
                let l2Canonical = l2URL.resolvingSymlinksInPath().standardizedFileURL.path
                guard !visitedPaths.contains(l2Canonical) else { continue }

                let l2Count = countImmediateItems(
                    in: l2URL,
                    showHidden: showHidden,
                    maxScanEntries: maxScanEntriesPerDirectory,
                    isCancelled: isCancelled
                )
                if isCancelled() { return nil }
                level2Nodes.append(
                    FolderTreeNode(
                        name: l2URL.lastPathComponent,
                        url: l2URL,
                        depth: 1,
                        itemCount: l2Count.count,
                        itemCountTruncated: l2Count.truncated,
                        children: []
                    )
                )
            }

            level1Nodes.append(
                FolderTreeNode(
                    name: l1URL.lastPathComponent,
                    url: l1URL,
                    depth: 0,
                    itemCount: l1Listing.totalItemCount,
                    itemCountTruncated: l1Listing.truncated,
                    children: level2Nodes
                )
            )
        }

        if isCancelled() { return nil }
        let isTruncated = rootListing.truncated || sortedL1.count > maxLevel1Folders
        return FolderPreviewTreeSnapshot(
            rootURL: standardizedRoot,
            breadcrumbs: buildBreadcrumbs(for: standardizedRoot),
            subfolders: level1Nodes,
            looseFileCount: rootListing.looseFileCount,
            looseFileCountTruncated: rootListing.truncated,
            totalSubfolderCount: sortedL1.count,
            isTruncated: isTruncated
        )
    }

    private static func listImmediateEntries(
        in directoryURL: URL,
        showHidden: Bool,
        maxScanEntries: Int,
        visitedCanonicalPaths: Set<String>,
        isCancelled: () -> Bool
    ) -> DirectoryListing? {
        guard !isCancelled() else { return nil }
        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isPackageKey,
            .isSymbolicLinkKey,
            .isHiddenKey,
        ]
        var options: FileManager.DirectoryEnumerationOptions = []
        if !showHidden {
            options.insert(.skipsHiddenFiles)
        }
        guard
            let urls = try? FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: keys,
                options: options
            )
        else {
            return nil
        }

        var subfolders: [URL] = []
        var looseFiles = 0
        var totalCount = 0
        var truncated = false

        for itemURL in urls {
            if isCancelled() { return nil }
            if totalCount >= maxScanEntries {
                truncated = true
                break
            }

            let values = try? itemURL.resourceValues(forKeys: Set(keys))
            if !showHidden {
                if values?.isHidden == true || itemURL.lastPathComponent.hasPrefix(".") {
                    continue
                }
            }

            totalCount += 1
            let isDir = values?.isDirectory == true
            let isSymlink = values?.isSymbolicLink == true
            let isPackage =
                values?.isPackage == true
                || excludedBundleExtensions.contains(itemURL.pathExtension.lowercased())

            if isDir && !isSymlink && !isPackage {
                let canonical = itemURL.resolvingSymlinksInPath().standardizedFileURL.path
                if !visitedCanonicalPaths.contains(canonical) {
                    subfolders.append(itemURL)
                }
            } else {
                looseFiles += 1
            }
        }

        return DirectoryListing(
            subfolders: subfolders,
            looseFileCount: looseFiles,
            totalItemCount: totalCount,
            truncated: truncated
        )
    }

    private static func countImmediateItems(
        in directoryURL: URL,
        showHidden: Bool,
        maxScanEntries: Int,
        isCancelled: () -> Bool
    ) -> (count: Int, truncated: Bool) {
        guard !isCancelled() else { return (0, false) }
        var options: FileManager.DirectoryEnumerationOptions = []
        if !showHidden {
            options.insert(.skipsHiddenFiles)
        }
        guard
            let urls = try? FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.isHiddenKey],
                options: options
            )
        else {
            return (0, false)
        }

        var count = 0
        var truncated = false
        for itemURL in urls {
            if isCancelled() { return (count, truncated) }
            if count >= maxScanEntries {
                truncated = true
                break
            }
            if !showHidden {
                let isHidden = (try? itemURL.resourceValues(forKeys: [.isHiddenKey]).isHidden) == true
                if isHidden || itemURL.lastPathComponent.hasPrefix(".") {
                    continue
                }
            }
            count += 1
        }
        return (count, truncated)
    }
}
