import Foundation

public struct FinderFavoriteEntry: Equatable, Hashable, Sendable {
    public let title: String
    public let path: String
    public let iconName: String

    public init(title: String, path: String, iconName: String) {
        self.title = title
        self.path = path
        self.iconName = iconName
    }
}

public struct FinderSmartFolderEntry: Equatable, Hashable, Sendable {
    public let title: String
    public let path: String
    public let rawQuery: String
    public let scopePaths: [String]

    public init(title: String, path: String, rawQuery: String, scopePaths: [String] = []) {
        self.title = title
        self.path = path
        self.rawQuery = rawQuery
        self.scopePaths = scopePaths
    }
}

/// 读取 macOS Finder 侧边栏「个人收藏」(`com.apple.LSSharedFileList.FavoriteItems.sfl*`)，
/// 为左栏个人收藏提供与系统一致的常用位置与自定义收藏目录同步。
public enum FinderFavoritesService {

    public static var defaultSharedFileListDirectory: URL {
        let appSupport =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("com.apple.sharedfilelist", isDirectory: true)
    }

    private static let candidateFileNames = [
        "com.apple.LSSharedFileList.FavoriteItems.sfl4",
        "com.apple.LSSharedFileList.FavoriteItems.sfl3",
        "com.apple.LSSharedFileList.FavoriteItems.sfl2",
    ]

    public static func latestFavoritesFileURL(in directory: URL = defaultSharedFileListDirectory) -> URL? {
        let fm = FileManager.default
        var best: (url: URL, modDate: Date, versionRank: Int)?

        for (index, name) in candidateFileNames.enumerated() {
            let url = directory.appendingPathComponent(name, isDirectory: false)
            guard fm.fileExists(atPath: url.path) else { continue }
            let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            let modDate = attrs?.contentModificationDate ?? .distantPast
            let versionRank = candidateFileNames.count - index
            if let current = best {
                if modDate > current.modDate || (modDate == current.modDate && versionRank > current.versionRank) {
                    best = (url, modDate, versionRank)
                }
            } else {
                best = (url, modDate, versionRank)
            }
        }
        return best?.url
    }

    public static func fileModificationDate(in directory: URL = defaultSharedFileListDirectory) -> Date? {
        guard let url = latestFavoritesFileURL(in: directory) else { return nil }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    public static func loadFinderFavorites(in directory: URL = defaultSharedFileListDirectory) -> [FinderFavoriteEntry] {
        loadFinderSidebarItems(in: directory).favorites
    }

    public static func loadFinderSmartFolders(in directory: URL = defaultSharedFileListDirectory) -> [FinderSmartFolderEntry] {
        loadFinderSidebarItems(in: directory).smartFolders
    }

    public static func loadFinderSidebarItems(
        in directory: URL = defaultSharedFileListDirectory
    ) -> (favorites: [FinderFavoriteEntry], smartFolders: [FinderSmartFolderEntry]) {
        guard let url = latestFavoritesFileURL(in: directory),
            let data = try? Data(contentsOf: url)
        else {
            return ([], [])
        }
        return parseSFLItems(data)
    }

    public static func parseSFLData(_ data: Data) -> [FinderFavoriteEntry] {
        parseSFLItems(data).favorites
    }

    public static func parseSFLSmartFolders(_ data: Data) -> [FinderSmartFolderEntry] {
        parseSFLItems(data).smartFolders
    }

    public static func parseSFLItems(_ data: Data) -> (favorites: [FinderFavoriteEntry], smartFolders: [FinderSmartFolderEntry]) {
        guard
            let root = try? NSKeyedUnarchiver.unarchivedObject(
                ofClasses: [
                    NSDictionary.self,
                    NSArray.self,
                    NSString.self,
                    NSData.self,
                    NSNumber.self,
                    NSUUID.self,
                    NSURL.self,
                ],
                from: data
            ) as? [String: Any],
            let items = root["items"] as? [[String: Any]]
        else {
            return ([], [])
        }

        let fm = FileManager.default
        var seenPaths = Set<String>()
        var seenSmartPaths = Set<String>()
        var result: [FinderFavoriteEntry] = []
        var smartFolders: [FinderSmartFolderEntry] = []

        for item in items {
            // macOS LSSharedFileList 中 visibility == 0 表示可见，非 0 表示隐藏/系统占位
            let visibility = (item["visibility"] as? NSNumber)?.intValue ?? 0
            guard visibility == 0 else { continue }
            guard let bookmark = item["Bookmark"] as? Data else { continue }

            var isStale = false
            guard
                let resolvedURL = try? URL(
                    resolvingBookmarkData: bookmark,
                    options: [.withoutUI, .withoutMounting],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                ), resolvedURL.isFileURL
            else {
                continue
            }

            let ext = resolvedURL.pathExtension.lowercased()
            let stdPath = resolvedURL.standardizedFileURL.path
            let rawName = (item["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if ext == "cannedsearch" || ext == "savedsearch" {
                guard seenSmartPaths.insert(stdPath).inserted else { continue }
                if let parsed = parseSavedSearchPlist(at: resolvedURL, preferredTitle: rawName) {
                    smartFolders.append(parsed)
                }
                continue
            }

            if ext == "app" {
                continue
            }

            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: stdPath, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            guard seenPaths.insert(stdPath).inserted else { continue }

            let displayName = fm.displayName(atPath: stdPath).trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackName = resolvedURL.lastPathComponent
            let title = !rawName.isEmpty ? rawName : (!displayName.isEmpty ? displayName : fallbackName)

            result.append(
                FinderFavoriteEntry(
                    title: title,
                    path: stdPath,
                    iconName: symbolName(forPath: stdPath)
                ))
        }

        return (result, smartFolders)
    }

    /// 解析 Finder `.cannedsearch` 包（内部的 `Resources/search.savedSearch`）或独立 `.savedSearch` XML/二进制 plist。
    public static func parseSavedSearchPlist(at url: URL, preferredTitle: String = "") -> FinderSmartFolderEntry? {
        let fm = FileManager.default
        let stdURL = url.standardizedFileURL
        let stdPath = stdURL.path
        let ext = stdURL.pathExtension.lowercased()
        let plistURL: URL
        if ext == "cannedsearch" {
            let candidate = stdURL.appendingPathComponent("Resources/search.savedSearch", isDirectory: false)
            if fm.fileExists(atPath: candidate.path) {
                plistURL = candidate
            } else {
                plistURL = stdURL
            }
        } else {
            plistURL = stdURL
        }
        guard let data = try? Data(contentsOf: plistURL) else { return nil }
        let fallbackName: String
        if !preferredTitle.isEmpty {
            fallbackName = preferredTitle
        } else {
            let display = fm.displayName(atPath: stdPath).trimmingCharacters(in: .whitespacesAndNewlines)
            let stem = stdURL.deletingPathExtension().lastPathComponent
            fallbackName = !display.isEmpty ? display : stem
        }
        return parseSavedSearchPlistData(data, fallbackTitle: fallbackName, path: stdPath)
    }

    public static func parseSavedSearchPlistData(
        _ data: Data,
        fallbackTitle: String,
        path: String
    ) -> FinderSmartFolderEntry? {
        guard
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else {
            return nil
        }

        let rawQuery = (plist["RawQuery"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawQuery.isEmpty else { return nil }

        var rawScopes: [String] = []
        if let criteria = plist["SearchCriteria"] as? [String: Any],
            let scopes = criteria["FXScopeArrayOfPaths"] as? [String]
        {
            rawScopes = scopes
        } else if let scopes = plist["FXScopeArrayOfPaths"] as? [String] {
            rawScopes = scopes
        }

        let normalizedScopes: [String] = rawScopes.compactMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if trimmed == "kMDQueryScopeComputer" || trimmed == "kMDQueryScopeComputerIndexed" || trimmed == "kMDQueryScopeHome" {
                return trimmed
            }
            return (trimmed as NSString).expandingTildeInPath
        }

        let cleanTitle = fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = cleanTitle.isEmpty ? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent : cleanTitle
        return FinderSmartFolderEntry(
            title: title,
            path: path,
            rawQuery: rawQuery,
            scopePaths: normalizedScopes
        )
    }

    public static func symbolName(forPath path: String) -> String {
        let stdPath = URL(fileURLWithPath: path).standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path

        if stdPath == home { return "house.fill" }
        if stdPath == "\(home)/Desktop" { return "menubar.dock.rectangle" }
        if stdPath == "\(home)/Documents" { return "doc.fill" }
        if stdPath == "\(home)/Downloads" { return "arrow.down.circle.fill" }
        if stdPath == "/Applications" { return "square.grid.2x2.fill" }
        if stdPath == "\(home)/Pictures" { return "photo.fill" }
        if stdPath == "\(home)/Movies" { return "film.fill" }
        if stdPath == "\(home)/Music" { return "music.note" }
        if stdPath.contains("Mobile Documents/com~apple~CloudDocs") || stdPath.contains("iCloud") {
            return "icloud.fill"
        }
        return "folder.fill"
    }
}
