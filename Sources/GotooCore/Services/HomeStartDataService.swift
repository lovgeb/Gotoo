import Foundation

/// Resolution state of the user-selected Pinned Folder widget in Home.
public enum HomePinnedFolderStatus: Equatable, Sendable {
    case unconfigured
    case ready
    case missing
    case unreadable
}

/// Snapshot of asynchronous Home start view data (recent folders, recent files, Downloads triage, mounted volumes, and pinned folder).
public struct HomeStartSnapshot: Sendable {
    public var recentFolders: [URL]
    public var recentFiles: [FileEntry]
    public var downloadsItems: [FileEntry]
    public var volumes: [VolumeInfo]
    public var pinnedFolderURL: URL?
    public var pinnedFolderItems: [FileEntry]
    public var pinnedFolderStatus: HomePinnedFolderStatus

    public init(
        recentFolders: [URL] = [],
        recentFiles: [FileEntry] = [],
        downloadsItems: [FileEntry] = [],
        volumes: [VolumeInfo] = [],
        pinnedFolderURL: URL? = nil,
        pinnedFolderItems: [FileEntry] = [],
        pinnedFolderStatus: HomePinnedFolderStatus = .unconfigured
    ) {
        self.recentFolders = recentFolders
        self.recentFiles = recentFiles
        self.downloadsItems = downloadsItems
        self.volumes = volumes
        self.pinnedFolderURL = pinnedFolderURL
        self.pinnedFolderItems = pinnedFolderItems
        self.pinnedFolderStatus = pinnedFolderStatus
    }
}

/// Loads Home start view modules asynchronously off the main thread without blocking UI interactions.
@MainActor
public final class HomeStartDataService {

    nonisolated(unsafe) private var metadataQuery: NSMetadataQuery?
    nonisolated(unsafe) private var observer: (any NSObjectProtocol)?
    private var activeToken = UUID()

    public init() {}

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let mq = metadataQuery {
            if Thread.isMainThread {
                mq.stop()
            } else {
                DispatchQueue.main.async { mq.stop() }
            }
        }
    }

    public func stopRecentFilesQuery() {
        activeToken = UUID()
        detachActiveMetadataQuery()
    }

    private func detachActiveMetadataQuery() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        metadataQuery?.stop()
        metadataQuery = nil
    }

    /// Loads recent folders, settled Downloads Inbox items, mounted volumes, and optional Pinned Folder items asynchronously off the main thread.
    public static func loadLocalModules(
        recentLocationPaths: [String],
        downloadsDirectory: URL = AutoStashService.defaultWatchDirectory,
        pinnedFolderPath: String? = nil,
        maxRecentFolders: Int = 8,
        maxDownloads: Int = 8,
        maxPinnedItems: Int = 8
    ) async -> HomeStartSnapshot {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let recentFolders = Self.resolveRecentFolders(
                    from: recentLocationPaths,
                    limit: maxRecentFolders
                )
                let downloadsItems = Self.scanSettledDownloads(
                    in: downloadsDirectory,
                    limit: maxDownloads
                )
                let volumes = FileService.mountedVolumeInfos()
                let pinned = Self.scanPinnedFolder(
                    path: pinnedFolderPath ?? "",
                    limit: maxPinnedItems
                )
                let snapshot = HomeStartSnapshot(
                    recentFolders: recentFolders,
                    recentFiles: [],
                    downloadsItems: downloadsItems,
                    volumes: volumes,
                    pinnedFolderURL: pinned.url,
                    pinnedFolderItems: pinned.items,
                    pinnedFolderStatus: pinned.status
                )
                continuation.resume(returning: snapshot)
            }
        }
    }

    /// Loads Pinned Folder entries asynchronously off the main thread without reloading other Home modules.
    public static func loadPinnedFolder(
        path: String,
        limit: Int = 8
    ) async -> (url: URL?, items: [FileEntry], status: HomePinnedFolderStatus) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.scanPinnedFolder(path: path, limit: limit))
            }
        }
    }

    /// Runs an asynchronous Spotlight `NSMetadataQuery` for recently used files and delivers results on the main actor.
    public func startRecentFilesQuery(
        limit: Int = 8,
        scopeURL: URL? = nil,
        onComplete: @escaping @MainActor ([FileEntry]) -> Void
    ) {
        stopRecentFilesQuery()
        let token = UUID()
        activeToken = token

        let mq = NSMetadataQuery()
        if let scopeURL {
            mq.searchScopes = [scopeURL]
        } else {
            mq.searchScopes = [FileManager.default.homeDirectoryForCurrentUser]
        }
        let cutoffDate = Date().addingTimeInterval(-14 * 24 * 60 * 60)
        mq.predicate = NSPredicate(
            format: "(kMDItemLastUsedDate >= %@) && (kMDItemContentTypeTree != 'public.folder')",
            cutoffDate as NSDate
        )
        mq.sortDescriptors = [
            NSSortDescriptor(key: kMDItemLastUsedDate as String, ascending: false)
        ]

        observer = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: mq,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeToken == token, let active = self.metadataQuery else { return }
                active.disableUpdates()
                let totalCount = active.resultCount
                let scanLimit = min(max(limit * 4, 24), totalCount)
                var paths: [String] = []
                paths.reserveCapacity(min(limit, scanLimit))
                for idx in 0..<scanLimit {
                    if let item = active.result(at: idx) as? NSMetadataItem,
                        let path = item.value(forAttribute: kMDItemPath as String) as? String,
                        !path.isEmpty
                    {
                        paths.append(path)
                    }
                }
                self.detachActiveMetadataQuery()
                let capturedPaths = paths
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let keys = Set(FileService.standardResourceKeys)
                    var entries: [FileEntry] = []
                    entries.reserveCapacity(limit)
                    let fm = FileManager.default
                    for path in capturedPaths {
                        guard entries.count < limit else { break }
                        let url = URL(fileURLWithPath: path)
                        if AutoStashService.shouldIgnoreByName(
                            name: url.lastPathComponent,
                            pathExtension: url.pathExtension
                        ) {
                            continue
                        }
                        var isDir: ObjCBool = false
                        guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
                            continue
                        }
                        entries.append(FileService.makeEntry(for: url, keys: keys))
                    }
                    let resultEntries = entries
                    Task { @MainActor [weak self] in
                        guard let self, self.activeToken == token else { return }
                        onComplete(resultEntries)
                    }
                }
            }
        }

        metadataQuery = mq
        mq.start()
    }

    public nonisolated static func resolveRecentFolders(from paths: [String], limit: Int = 8) -> [URL] {
        guard limit > 0 else { return [] }
        let fm = FileManager.default
        var result: [URL] = []
        var seen = Set<String>()
        for rawPath in paths {
            guard result.count < limit else { break }
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                !trimmed.hasPrefix("\(HomeLocationURL.scheme)://"),
                !trimmed.hasPrefix("\(AboutMacLocationURL.scheme)://"),
                !trimmed.hasPrefix("\(BookmarksLocationURL.scheme)://")
            else { continue }
            let url = URL(fileURLWithPath: trimmed).standardizedFileURL
            guard seen.insert(url.path).inserted else { continue }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                result.append(url)
            }
        }
        return result
    }

    public nonisolated static func scanSettledDownloads(in directory: URL, limit: Int = 8) -> [FileEntry] {
        guard limit > 0 else { return [] }
        let fm = FileManager.default
        let resourceKeys: [URLResourceKey] = Array(
            Set(FileService.standardResourceKeys).union([.addedToDirectoryDateKey, .contentModificationDateKey])
        )
        guard
            let urls = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: resourceKeys,
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }

        let keySet = Set(resourceKeys)
        var candidates: [(entry: FileEntry, sortDate: Date)] = []
        candidates.reserveCapacity(urls.count)
        for url in urls {
            if AutoStashService.shouldIgnoreByName(
                name: url.lastPathComponent,
                pathExtension: url.pathExtension
            ) {
                continue
            }
            let values = try? url.resourceValues(forKeys: keySet)
            let sortDate = values?.addedToDirectoryDate ?? values?.contentModificationDate ?? .distantPast
            let entry = FileService.makeEntry(for: url, keys: keySet)
            candidates.append((entry: entry, sortDate: sortDate))
        }
        candidates.sort { lhs, rhs in
            if lhs.sortDate != rhs.sortDate {
                return lhs.sortDate > rhs.sortDate
            }
            return lhs.entry.name.localizedStandardCompare(rhs.entry.name) == .orderedAscending
        }
        return candidates.prefix(limit).map(\.entry)
    }

    /// Scans a user-pinned local directory and returns its top entries along with a clear availability status.
    public nonisolated static func scanPinnedFolder(
        path: String,
        limit: Int = 8
    ) -> (url: URL?, items: [FileEntry], status: HomePinnedFolderStatus) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("\(HomeLocationURL.scheme)://") else {
            return (nil, [], .unconfigured)
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let directoryURL = URL(fileURLWithPath: expanded).standardizedFileURL
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directoryURL.path, isDirectory: &isDir), isDir.boolValue else {
            return (directoryURL, [], .missing)
        }
        guard limit > 0 else {
            return (directoryURL, [], .ready)
        }
        let resourceKeys: [URLResourceKey] = Array(
            Set(FileService.standardResourceKeys).union([.contentModificationDateKey, .isDirectoryKey])
        )
        let urls: [URL]
        do {
            urls = try fm.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: resourceKeys,
                options: [.skipsHiddenFiles]
            )
        } catch {
            return (directoryURL, [], .unreadable)
        }

        let keySet = Set(resourceKeys)
        var candidates: [(entry: FileEntry, sortDate: Date)] = []
        candidates.reserveCapacity(urls.count)
        for url in urls {
            if AutoStashService.shouldIgnoreByName(
                name: url.lastPathComponent,
                pathExtension: url.pathExtension
            ) {
                continue
            }
            let values = try? url.resourceValues(forKeys: keySet)
            let sortDate = values?.contentModificationDate ?? .distantPast
            let entry = FileService.makeEntry(for: url, keys: keySet)
            candidates.append((entry: entry, sortDate: sortDate))
        }
        candidates.sort { lhs, rhs in
            if lhs.entry.isDirectory != rhs.entry.isDirectory {
                return lhs.entry.isDirectory && !rhs.entry.isDirectory
            }
            if lhs.sortDate != rhs.sortDate {
                return lhs.sortDate > rhs.sortDate
            }
            return lhs.entry.name.localizedStandardCompare(rhs.entry.name) == .orderedAscending
        }
        return (directoryURL, candidates.prefix(limit).map(\.entry), .ready)
    }
}
