import Foundation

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

/// Pure Swift 6 actor that scans mounted local Project Hub folders off the main thread
/// with bounded depth and file limits to populate the on-demand "Changed Lately" feed.
public actor ProjectHubActivityScanner {
    public static let defaultMaxDepth = 4
    public static let defaultMaxFilesPerFolder = 1_500
    public static let defaultMaxResults = 40
    public static let skippedDirectoryNames: Set<String> = [
        ".git",
        "node_modules",
        ".build",
    ]

    public init() {}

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

        let fm = FileManager.default
        let resourceKeys: [URLResourceKey] = [
            .contentModificationDateKey,
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]
        let keySet = Set(resourceKeys)

        var seenFolderPaths = Set<String>()
        var resultsByPath: [String: ProjectHubActivityItem] = [:]

        for rawURL in folderURLs {
            if Task.isCancelled { return [] }
            guard rawURL.isFileURL else { continue }
            let rootURL = rawURL.standardizedFileURL
            let rootPath = rootURL.path
            guard seenFolderPaths.insert(rootPath).inserted else { continue }

            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: rootPath, isDirectory: &isDir), isDir.boolValue else {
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
                continue
            }

            var scannedFiles = 0
            while let entry = enumerator.nextObject() as? URL {
                if Task.isCancelled { return [] }
                let level = enumerator.level
                if level > maxDepth {
                    enumerator.skipDescendants()
                    continue
                }

                let name = entry.lastPathComponent
                let vals = try? entry.resourceValues(forKeys: keySet)
                let entryIsDir = vals?.isDirectory ?? false

                if entryIsDir {
                    if Self.skippedDirectoryNames.contains(name) || level >= maxDepth {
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

                if let existing = resultsByPath[stdPath] {
                    if item.modifiedAt > existing.modifiedAt {
                        resultsByPath[stdPath] = item
                    }
                } else {
                    resultsByPath[stdPath] = item
                }
            }
        }

        if Task.isCancelled { return [] }

        let sorted = resultsByPath.values.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
        }
        return Array(sorted.prefix(maxResults))
    }
}
