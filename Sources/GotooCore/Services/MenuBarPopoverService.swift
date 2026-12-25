import Foundation

/// A completed file item displayed in the menu bar popover's Latest Downloads section.
public struct MenuBarDownloadItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let url: URL
    public let name: String
    public let date: Date
    public let fileSize: Int64?

    public init(url: URL, name: String? = nil, date: Date, fileSize: Int64? = nil) {
        let standardized = url.standardizedFileURL
        self.id = standardized.path
        self.url = standardized
        self.name = name ?? standardized.lastPathComponent
        self.date = date
        self.fileSize = fileSize
    }
}

/// A folder shortcut displayed in the menu bar popover's Quick Access section.
public struct MenuBarFolderItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let url: URL
    public let name: String
    public let abbreviatedPath: String
    public let isPinned: Bool

    public init(url: URL, isPinned: Bool) {
        let standardized = url.standardizedFileURL
        self.id = standardized.path
        self.url = standardized
        self.name = standardized.lastPathComponent.isEmpty ? standardized.path : standardized.lastPathComponent
        self.abbreviatedPath = (standardized.path as NSString).abbreviatingWithTildeInPath
        self.isPinned = isPinned
    }
}

/// Snapshot of Quick Access entries shown in the menu bar popover.
public struct MenuBarQuickAccessSnapshot: Equatable, Sendable {
    public let pinnedFolders: [MenuBarFolderItem]
    public let recentFolders: [MenuBarFolderItem]
    public let workspaces: [SavedWorkspace]

    public var isEmpty: Bool {
        pinnedFolders.isEmpty && recentFolders.isEmpty && workspaces.isEmpty
    }

    public init(
        pinnedFolders: [MenuBarFolderItem],
        recentFolders: [MenuBarFolderItem],
        workspaces: [SavedWorkspace]
    ) {
        self.pinnedFolders = pinnedFolders
        self.recentFolders = recentFolders
        self.workspaces = workspaces
    }
}

/// Confirmation state for a batch of files dropped onto the menu bar status item.
public struct MenuBarStashDropBanner: Equatable, Sendable {
    public let addedEntryIDs: [String]
    public let stagedCount: Int
    public let skippedIncompleteCount: Int

    public init(addedEntryIDs: [String], stagedCount: Int, skippedIncompleteCount: Int) {
        self.addedEntryIDs = addedEntryIDs
        self.stagedCount = stagedCount
        self.skippedIncompleteCount = skippedIncompleteCount
    }
}

/// Pure, testable logic backing the opt-in menu bar popover and status item drop staging.
public enum MenuBarPopoverService {

    public nonisolated static let maxRecentDownloads: Int = 5

    /// Scans `directory` (default `~/Downloads`) and returns up to `limit` newest completed,
    /// non-hidden, non-directory files while skipping transient download extensions and companion temp files.
    public nonisolated static func recentDownloads(
        in directory: URL = AutoStashService.defaultWatchDirectory,
        limit: Int = maxRecentDownloads,
        fileManager: FileManager = .default
    ) -> [MenuBarDownloadItem] {
        guard limit > 0 else { return [] }
        let keys: [URLResourceKey] = [
            .isHiddenKey,
            .isDirectoryKey,
            .addedToDirectoryDateKey,
            .contentModificationDateKey,
            .creationDateKey,
            .fileSizeKey,
            .totalFileSizeKey,
        ]
        guard
            let urls = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }

        let presentNames = Set(urls.map(\.lastPathComponent))
        let keySet = Set(keys)
        var candidates: [MenuBarDownloadItem] = []

        for rawURL in urls {
            let standardized = rawURL.standardizedFileURL
            let name = standardized.lastPathComponent
            if AutoStashService.shouldIgnoreByName(name: name, pathExtension: standardized.pathExtension) {
                continue
            }
            if hasActiveCompanionTempFile(fileName: name, in: presentNames) {
                continue
            }

            let values = try? standardized.resourceValues(forKeys: keySet)
            if values?.isHidden == true {
                continue
            }
            if values?.isDirectory == true {
                continue
            }

            let timestamp =
                values?.contentModificationDate
                ?? values?.addedToDirectoryDate
                ?? values?.creationDate
                ?? .distantPast

            let rawSize = values?.fileSize ?? values?.totalFileSize
            candidates.append(
                MenuBarDownloadItem(
                    url: standardized,
                    name: name,
                    date: timestamp,
                    fileSize: rawSize.map { Int64($0) }
                )
            )
        }

        candidates.sort { lhs, rhs in
            if lhs.date != rhs.date {
                return lhs.date > rhs.date
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        return Array(candidates.prefix(limit))
    }

    /// Builds Quick Access items honoring caps: up to 6 pinned folders, up to 2 deduplicated recent folders,
    /// and up to 4 toggled `SavedWorkspace` entries.
    public nonisolated static func quickAccessSnapshot(from settings: UserSettings) -> MenuBarQuickAccessSnapshot {
        let normalizedPinned = UserSettings.normalizeMenuBarQuickAccessFolders(settings.menuBarQuickAccessFolders)
        let pinnedFolders = normalizedPinned.map { MenuBarFolderItem(url: URL(fileURLWithPath: $0), isPinned: true) }
        var seenFolderPaths = Set(pinnedFolders.map(\.id))

        var recentFolders: [MenuBarFolderItem] = []
        for rawPath in settings.recentLocations {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let url = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).standardizedFileURL
            guard seenFolderPaths.insert(url.path).inserted else { continue }
            recentFolders.append(MenuBarFolderItem(url: url, isPinned: false))
            if recentFolders.count >= UserSettings.maxMenuBarRecentFolders {
                break
            }
        }

        let workspaceByID = Dictionary(uniqueKeysWithValues: settings.workspaces.map { ($0.id, $0) })
        let normalizedWorkspaceIDs = UserSettings.normalizeMenuBarPinnedWorkspaceIDs(settings.menuBarPinnedWorkspaceIDs)
        var workspaces: [SavedWorkspace] = []
        for workspaceID in normalizedWorkspaceIDs {
            if let workspace = workspaceByID[workspaceID] {
                workspaces.append(workspace)
                if workspaces.count >= UserSettings.maxMenuBarPinnedWorkspaces {
                    break
                }
            }
        }

        return MenuBarQuickAccessSnapshot(
            pinnedFolders: pinnedFolders,
            recentFolders: recentFolders,
            workspaces: workspaces
        )
    }

    /// Checks whether a local URL represents an incomplete/transient download.
    public nonisolated static func isIncompleteDownload(_ url: URL, fileManager: FileManager = .default) -> Bool {
        let standardized = url.standardizedFileURL
        let ext = standardized.pathExtension.lowercased()
        if !ext.isEmpty && AutoStashService.transientExtensions.contains(ext) {
            return true
        }
        if AutoStashService.shouldIgnore(standardized) {
            return true
        }
        let path = standardized.path
        return fileManager.fileExists(atPath: path + ".part")
            || fileManager.fileExists(atPath: path + ".aria2")
    }

    /// Filters dropped file URLs, keeping existing non-transient items and counting skipped incomplete downloads.
    public nonisolated static func filterDroppableURLs(
        _ urls: [URL],
        fileManager: FileManager = .default
    ) -> (valid: [URL], skippedIncomplete: Int) {
        var valid: [URL] = []
        var seen = Set<String>()
        var skippedIncomplete = 0

        for rawURL in urls where rawURL.isFileURL {
            let standardized = rawURL.standardizedFileURL
            guard seen.insert(standardized.path).inserted else { continue }
            guard fileManager.fileExists(atPath: standardized.path) else { continue }
            if isIncompleteDownload(standardized, fileManager: fileManager) {
                skippedIncomplete += 1
                continue
            }
            valid.append(standardized)
        }

        return (valid, skippedIncomplete)
    }

    /// Stages dropped file URLs into `appState.stashItems` without moving or modifying files on disk,
    /// returning a banner descriptor whose `addedEntryIDs` can be reverted cleanly via `undoDropBanner(_:in:)`.
    @MainActor
    @discardableResult
    public static func stageDroppedURLs(
        _ urls: [URL],
        into appState: AppState,
        fileManager: FileManager = .default,
        now: Date = Date()
    ) -> MenuBarStashDropBanner? {
        let filtered = filterDroppableURLs(urls, fileManager: fileManager)
        guard !filtered.valid.isEmpty || filtered.skippedIncomplete > 0 else { return nil }

        let existingIDs = Set(appState.stashItems.map(\.id))
        let entries = filtered.valid.map { FileService.makeEntry(for: $0) }
        let newlyAddedIDs = entries.map(\.id).filter { !existingIDs.contains($0) }

        if !entries.isEmpty {
            appState.addToStash(entries, origin: .manual, silent: false, now: now)
        }

        return MenuBarStashDropBanner(
            addedEntryIDs: newlyAddedIDs,
            stagedCount: entries.count,
            skippedIncompleteCount: filtered.skippedIncomplete
        )
    }

    /// Reverts a dropped batch by removing only the entries newly added by that drop.
    @MainActor
    public static func undoDropBanner(_ banner: MenuBarStashDropBanner, in appState: AppState) {
        for entryID in banner.addedEntryIDs {
            appState.removeFromStash(id: entryID)
        }
    }

    /// Formats a concise relative timestamp for a Recent Downloads row.
    public nonisolated static func relativeTimestamp(
        for date: Date,
        relativeTo now: Date = Date(),
        locale: Locale = .autoupdatingCurrent
    ) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
    }

    private nonisolated static func hasActiveCompanionTempFile(fileName: String, in presentNames: Set<String>) -> Bool {
        presentNames.contains(fileName + ".part") || presentNames.contains(fileName + ".aria2")
    }
}
