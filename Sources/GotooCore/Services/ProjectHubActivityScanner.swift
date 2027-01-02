import Foundation
import os

/// A recently modified local file discovered inside a Project Hub's pinned folders.
public struct ProjectHubActivityItem: Identifiable, Hashable, Sendable {
    public var id: String { fileURL.standardizedFileURL.path }
    public let fileURL: URL
    public let parentFolderURL: URL
    public let fileName: String
    public let sourceFolderName: String
    public let modifiedAt: Date
    public let isDirectory: Bool

    public init(
        fileURL: URL,
        parentFolderURL: URL,
        fileName: String,
        sourceFolderName: String,
        modifiedAt: Date,
        isDirectory: Bool = false
    ) {
        self.fileURL = fileURL
        self.parentFolderURL = parentFolderURL
        self.fileName = fileName
        self.sourceFolderName = sourceFolderName
        self.modifiedAt = modifiedAt
        self.isDirectory = isDirectory
    }
}

/// Pure Swift 6 actor that scans mounted local Project Hub folders on `BlockingIOExecutor`
/// with bounded depth, file limits, and cooperative cancellation to populate the "Changed Lately" feed.
public actor ProjectHubActivityScanner {
    internal struct FolderScanBatch: Sendable {
        let itemsByFolderPath: [String: [ProjectHubActivityItem]]
        let missingFolderPaths: Set<String>
    }

    public static let defaultMaxDepth = 4
    public static let defaultMaxFilesPerFolder = 1_500
    public static let defaultMaxResults = 40
    public static let skippedDirectoryNames: Set<String> = [
        ".git",
        "node_modules",
        ".build",
    ]

    private let onScanFolderForTesting: (@Sendable (URL) -> Void)?

    public init() {
        self.onScanFolderForTesting = nil
    }

    internal init(onScanFolderForTesting: @escaping @Sendable (URL) -> Void) {
        self.onScanFolderForTesting = onScanFolderForTesting
    }

    /// Enumerates local mounted folders and returns recently modified files sorted newest first.
    /// Non-local URLs (e.g., SFTP, cloud-drive virtual URLs, HTTP) are ignored by design.
    public func scan(
        folderURLs: [URL],
        maxDepth: Int = ProjectHubActivityScanner.defaultMaxDepth,
        maxFilesPerFolder: Int = ProjectHubActivityScanner.defaultMaxFilesPerFolder,
        maxResults: Int = ProjectHubActivityScanner.defaultMaxResults
    ) async -> [ProjectHubActivityItem] {
        guard !folderURLs.isEmpty, maxDepth > 0, maxFilesPerFolder > 0, maxResults > 0 else {
            return []
        }

        let batch = await scanFoldersBatch(
            folderURLs: folderURLs,
            maxDepth: maxDepth,
            maxFilesPerFolder: maxFilesPerFolder
        )
        if Task.isCancelled { return [] }
        return Self.mergeAndSort(batch.itemsByFolderPath, maxResults: maxResults)
    }

    /// Enumerates local mounted folders on `BlockingIOExecutor` and returns discovered items
    /// keyed by standardized folder path so callers can merge incremental folder updates.
    public func scanByFolder(
        folderURLs: [URL],
        maxDepth: Int = ProjectHubActivityScanner.defaultMaxDepth,
        maxFilesPerFolder: Int = ProjectHubActivityScanner.defaultMaxFilesPerFolder
    ) async -> [String: [ProjectHubActivityItem]] {
        guard !folderURLs.isEmpty, maxDepth > 0, maxFilesPerFolder > 0 else {
            return [:]
        }

        let batch = await scanFoldersBatch(
            folderURLs: folderURLs,
            maxDepth: maxDepth,
            maxFilesPerFolder: maxFilesPerFolder
        )
        if Task.isCancelled { return [:] }
        return batch.itemsByFolderPath
    }

    /// Merges per-folder activity snapshots, deduplicates overlapping file paths keeping the newest
    /// modification timestamp, and returns the top `maxResults` items sorted newest first.
    public static func mergeAndSort(
        _ itemsByFolderPath: [String: [ProjectHubActivityItem]],
        maxResults: Int = ProjectHubActivityScanner.defaultMaxResults
    ) -> [ProjectHubActivityItem] {
        guard maxResults > 0 else { return [] }

        var resultsByPath: [String: ProjectHubActivityItem] = [:]
        for items in itemsByFolderPath.values {
            for item in items {
                let stdPath = item.fileURL.standardizedFileURL.path
                if let existing = resultsByPath[stdPath] {
                    if item.modifiedAt > existing.modifiedAt {
                        resultsByPath[stdPath] = item
                    }
                } else {
                    resultsByPath[stdPath] = item
                }
            }
        }

        let sorted = resultsByPath.values.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
        }
        return Array(sorted.prefix(maxResults))
    }

    internal func scanFoldersBatch(
        folderURLs: [URL],
        maxDepth: Int = ProjectHubActivityScanner.defaultMaxDepth,
        maxFilesPerFolder: Int = ProjectHubActivityScanner.defaultMaxFilesPerFolder,
        onFolderScanForTesting: (@Sendable (URL) -> Void)? = nil
    ) async -> FolderScanBatch {
        guard !folderURLs.isEmpty, maxDepth > 0, maxFilesPerFolder > 0, !Task.isCancelled else {
            return FolderScanBatch(itemsByFolderPath: [:], missingFolderPaths: [])
        }

        let cancelledFlag = OSAllocatedUnfairLock(initialState: false)
        let initOnScan = self.onScanFolderForTesting
        let skippedDirectoryNames = Self.skippedDirectoryNames

        return await withTaskCancellationHandler {
            await BlockingIOExecutor.run(qos: .utility) {
                if cancelledFlag.withLock({ $0 }) {
                    return FolderScanBatch(itemsByFolderPath: [:], missingFolderPaths: [])
                }

                let fm = FileManager.default
                let resourceKeys: [URLResourceKey] = [
                    .contentModificationDateKey,
                    .isDirectoryKey,
                    .isRegularFileKey,
                    .isSymbolicLinkKey,
                ]
                let keySet = Set(resourceKeys)

                var seenFolderPaths = Set<String>()
                var itemsByFolderPath: [String: [ProjectHubActivityItem]] = [:]
                var missingFolderPaths = Set<String>()

                for rawURL in folderURLs {
                    if cancelledFlag.withLock({ $0 }) {
                        return FolderScanBatch(itemsByFolderPath: [:], missingFolderPaths: [])
                    }
                    guard rawURL.isFileURL else { continue }
                    let rootURL = rawURL.standardizedFileURL
                    let rootPath = rootURL.path
                    guard seenFolderPaths.insert(rootPath).inserted else { continue }

                    initOnScan?(rootURL)
                    onFolderScanForTesting?(rootURL)

                    var isDir: ObjCBool = false
                    let exists = fm.fileExists(atPath: rootPath, isDirectory: &isDir)
                    guard exists else {
                        missingFolderPaths.insert(rootPath)
                        continue
                    }
                    guard isDir.boolValue else {
                        continue
                    }

                    let sourceFolderName = rootURL.lastPathComponent.isEmpty ? rootPath : rootURL.lastPathComponent
                    guard
                        let enumerator = fm.enumerator(
                            at: rootURL,
                            includingPropertiesForKeys: resourceKeys,
                            options: [.skipsPackageDescendants, .skipsHiddenFiles],
                            errorHandler: { _, _ in true }
                        )
                    else {
                        itemsByFolderPath[rootPath] = []
                        continue
                    }

                    var folderItemsByPath: [String: ProjectHubActivityItem] = [:]
                    var scannedFiles = 0
                    while let entry = enumerator.nextObject() as? URL {
                        if cancelledFlag.withLock({ $0 }) {
                            return FolderScanBatch(itemsByFolderPath: [:], missingFolderPaths: [])
                        }
                        let level = enumerator.level
                        if level > maxDepth {
                            enumerator.skipDescendants()
                            continue
                        }

                        let name = entry.lastPathComponent
                        let vals = try? entry.resourceValues(forKeys: keySet)
                        let entryIsDir = vals?.isDirectory ?? false

                        if entryIsDir {
                            if skippedDirectoryNames.contains(name) || level >= maxDepth {
                                enumerator.skipDescendants()
                            }
                            continue
                        }

                        scannedFiles += 1
                        if scannedFiles > maxFilesPerFolder {
                            break
                        }

                        guard vals?.isRegularFile == true || vals?.isSymbolicLink == true else {
                            continue
                        }
                        guard let modifiedAt = vals?.contentModificationDate else {
                            continue
                        }

                        let stdFile = entry.standardizedFileURL
                        let stdPath = stdFile.path
                        let item = ProjectHubActivityItem(
                            fileURL: stdFile,
                            parentFolderURL: stdFile.deletingLastPathComponent(),
                            fileName: name,
                            sourceFolderName: sourceFolderName,
                            modifiedAt: modifiedAt,
                            isDirectory: false
                        )

                        if let existing = folderItemsByPath[stdPath] {
                            if item.modifiedAt > existing.modifiedAt {
                                folderItemsByPath[stdPath] = item
                            }
                        } else {
                            folderItemsByPath[stdPath] = item
                        }
                    }

                    itemsByFolderPath[rootPath] = Array(folderItemsByPath.values)
                }

                if cancelledFlag.withLock({ $0 }) {
                    return FolderScanBatch(itemsByFolderPath: [:], missingFolderPaths: [])
                }

                return FolderScanBatch(
                    itemsByFolderPath: itemsByFolderPath,
                    missingFolderPaths: missingFolderPaths
                )
            }
        } onCancel: {
            cancelledFlag.withLock { $0 = true }
        }
    }
}
