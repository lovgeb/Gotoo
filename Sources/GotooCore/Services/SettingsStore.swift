import Foundation
import GotooAI

public enum ConflictPolicyOption: String, CaseIterable, Codable, Sendable {
    case ask = "每次询问"
    case keepBoth = "保留两者"
    case overwrite = "覆盖已有"
    case skip = "跳过冲突"

    public var directPolicy: ConflictPolicy? {
        switch self {
        case .ask: return nil
        case .keepBoth: return .keepBoth
        case .overwrite: return .overwrite
        case .skip: return .skip
        }
    }
}

public enum StashClassifyScope: String, CaseIterable, Codable, Sendable {
    case systemFolders = "系统常用目录"
    case activeFolder = "当前目录子文件夹"
}

/// 用户配置持久化（JSON 原子写入 ~/Library/Application Support/Gotoo/settings.json）。
/// 远程服务器密码仅存系统 Keychain，不写入本文件。
public struct UserSettings: Codable, Sendable {
    public var themePreset: ThemePreset = .nordic
    public var appearanceMode: AppearanceMode = .system
    public var density: DensityMode = .comfortable
    public var motionSpeed: MotionSpeed = .snappy
    public var uiFontFamily: String = ""
    public var terminalFontFamily: String = ""

    public var showHiddenFiles: Bool = false
    public var defaultSortKey: SortKey = .name
    public var defaultSortAscending: Bool = true
    public var defaultGroupBy: GroupByKey = .none
    public var folderPlacement: FolderPlacement = .top
    public var rememberFolderSort: Bool = true
    public var folderSortPreferences: [String: FolderSortPreference] = [:]
    public var showFileExtensions: Bool = true

    /// 向后兼容计算属性：置顶返回 `true`，其余状态返回 `false`；写入时映射到 `.top` / `.mixed`。
    public var foldersOnTop: Bool {
        get { folderPlacement == .top }
        set { folderPlacement = newValue ? .top : .mixed }
    }
    public var confirmDelete: Bool = true
    public var sameVolumeMove: Bool = true

    public var defaultConflictPolicy: ConflictPolicyOption = .ask
    public var maxConcurrentTasks: Int = 2
    public var customHiddenPatterns: [String] = []
    public var customTerminalApp: String = "/System/Applications/Utilities/Terminal.app"
    public var terminalLaunchMode: TerminalLaunchMode = .embedded
    public var customTerminalCommand: String = ""
    public var embeddedTerminalShell: String = ""
    public var embeddedTerminalFollowFolder: Bool = true
    public var embeddedTerminalFontSize: Double = 12.0

    public var defaultViewMode: ViewMode = .list
    public var sidebarWidth: Double = Double(DesignTokens.sidebarDefaultWidth)
    public var sidebarCompactRail: Bool = false
    public var previewWidth: Double = Double(DesignTokens.previewDefaultWidth)
    public var showSidebar: Bool = true
    public var showPreview: Bool = true
    public var alwaysShowPaneHeaders: Bool = false
    public var bottomAIPanelHeight: Double = 236
    public var bottomAIPanelMode: BottomAIPanelMode = .inbox

    public var bookmarks: [SavedBookmark] = []
    public var workspaces: [SavedWorkspace] = []
    public var activeWorkspaceID: UUID? = nil
    public var tabGroups: [SavedTabGroup] = []
    public var recentLocations: [String] = []
    public var lastPanePaths: [String] = []
    public var savedServers: [ServerConnectionConfig] = []
    public var customShortcuts: [String: KeyBinding] = [:]
    public var ai: AISettings = AISettings()

    public var cloudAccounts: [CloudDriveAccount] = []
    public var locationColors: [String: String] = [:]
    public var volumeSpaceDisplay: VolumeSpaceDisplayMode = .usageBar
    public var locationIndicationMode: LocationIndicationMode = .outline
    public var showCloudLocations: Bool = true
    public var showVolumesSection: Bool = true
    public var showRemoteLocations: Bool = true
    public var visibleListColumns: [String] = ["name", "size", "kind", "date"]
    public var autoCloseListColumns: Bool = true

    public var newFileTemplates: [NewFileTemplate] = NewFileTemplate.builtInDefaults
    public var customEditorApp: String = ""
    public var quickLaunchItems: [QuickLaunchItem] = []
    public var fileColoringEnabled: Bool = false
    public var fileColoringIgnoreSelected: Bool = true
    public var fileColorRules: [FileColorRule] = FileColoringService.defaultPresetRules

    public var autoInstallAppPackages: Bool = false
    public var autoEjectAfterAppInstall: Bool = true
    public var autoStashNewItems: Bool = true
    public var autoStashDirectories: [String] = []
    public var stashAutoHideSeconds: Int = 5
    public var stashAutoExpireMinutes: Int = 30
    public var stashSmartClassifyScope: StashClassifyScope = .systemFolders

    private enum CodingKeys: String, CodingKey {
        case themePreset, appearanceMode, density, motionSpeed, uiFontFamily, terminalFontFamily
        case showHiddenFiles
        case defaultSortKey, defaultSortAscending, defaultGroupBy, folderPlacement, rememberFolderSort, folderSortPreferences
        case showFileExtensions, confirmDelete, sameVolumeMove
        case defaultConflictPolicy, maxConcurrentTasks, customHiddenPatterns, customTerminalApp
        case terminalLaunchMode, customTerminalCommand, embeddedTerminalShell, embeddedTerminalFollowFolder, embeddedTerminalFontSize
        case defaultViewMode, sidebarWidth, sidebarCompactRail, previewWidth, showSidebar, showPreview, alwaysShowPaneHeaders, bottomAIPanelHeight, bottomAIPanelMode
        case bookmarks, workspaces, activeWorkspaceID, tabGroups, recentLocations, lastPanePaths, savedServers, customShortcuts, ai
        case cloudAccounts, locationColors, volumeSpaceDisplay, locationIndicationMode
        case showCloudLocations, showVolumesSection, showRemoteLocations
        case visibleListColumns, autoCloseListColumns
        case newFileTemplates, customEditorApp, quickLaunchItems
        case fileColoringEnabled, fileColoringIgnoreSelected, fileColorRules
        case autoInstallAppPackages, autoEjectAfterAppInstall
        case autoStashNewItems, autoStashDirectories
        case stashAutoHideSeconds, stashAutoExpireMinutes, stashSmartClassifyScope
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case foldersOnTop
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacyC = try decoder.container(keyedBy: LegacyCodingKeys.self)
        themePreset = (try? c.decodeIfPresent(ThemePreset.self, forKey: .themePreset)) ?? .nordic
        appearanceMode = try c.decodeIfPresent(AppearanceMode.self, forKey: .appearanceMode) ?? .system
        density = try c.decodeIfPresent(DensityMode.self, forKey: .density) ?? .comfortable
        motionSpeed = try c.decodeIfPresent(MotionSpeed.self, forKey: .motionSpeed) ?? .snappy
        uiFontFamily = (try c.decodeIfPresent(String.self, forKey: .uiFontFamily) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        terminalFontFamily = (try c.decodeIfPresent(String.self, forKey: .terminalFontFamily) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        showHiddenFiles = try c.decodeIfPresent(Bool.self, forKey: .showHiddenFiles) ?? false
        let decodedSortKey = try c.decodeIfPresent(SortKey.self, forKey: .defaultSortKey) ?? .name
        defaultSortKey = decodedSortKey
        defaultSortAscending = try c.decodeIfPresent(Bool.self, forKey: .defaultSortAscending) ?? decodedSortKey.defaultAscending
        defaultGroupBy = try c.decodeIfPresent(GroupByKey.self, forKey: .defaultGroupBy) ?? .none
        if let fp = try c.decodeIfPresent(FolderPlacement.self, forKey: .folderPlacement) {
            folderPlacement = fp
        } else if let legacy = try legacyC.decodeIfPresent(Bool.self, forKey: .foldersOnTop) {
            folderPlacement = legacy ? .top : .mixed
        } else {
            folderPlacement = .top
        }
        rememberFolderSort = try c.decodeIfPresent(Bool.self, forKey: .rememberFolderSort) ?? true
        folderSortPreferences = try c.decodeIfPresent([String: FolderSortPreference].self, forKey: .folderSortPreferences) ?? [:]
        showFileExtensions = try c.decodeIfPresent(Bool.self, forKey: .showFileExtensions) ?? true
        confirmDelete = try c.decodeIfPresent(Bool.self, forKey: .confirmDelete) ?? true
        sameVolumeMove = try c.decodeIfPresent(Bool.self, forKey: .sameVolumeMove) ?? true

        defaultConflictPolicy = try c.decodeIfPresent(ConflictPolicyOption.self, forKey: .defaultConflictPolicy) ?? .ask
        maxConcurrentTasks = max(1, min(6, try c.decodeIfPresent(Int.self, forKey: .maxConcurrentTasks) ?? 2))
        customHiddenPatterns = try c.decodeIfPresent([String].self, forKey: .customHiddenPatterns) ?? []
        customTerminalApp = try c.decodeIfPresent(String.self, forKey: .customTerminalApp) ?? "/System/Applications/Utilities/Terminal.app"
        terminalLaunchMode = try c.decodeIfPresent(TerminalLaunchMode.self, forKey: .terminalLaunchMode) ?? .embedded
        customTerminalCommand = try c.decodeIfPresent(String.self, forKey: .customTerminalCommand) ?? ""
        embeddedTerminalShell = try c.decodeIfPresent(String.self, forKey: .embeddedTerminalShell) ?? ""
        embeddedTerminalFollowFolder = try c.decodeIfPresent(Bool.self, forKey: .embeddedTerminalFollowFolder) ?? true
        let decodedTermFont = try c.decodeIfPresent(Double.self, forKey: .embeddedTerminalFontSize) ?? 12.0
        embeddedTerminalFontSize = min(20, max(10, decodedTermFont))

        defaultViewMode = try c.decodeIfPresent(ViewMode.self, forKey: .defaultViewMode) ?? .list
        sidebarWidth = try c.decodeIfPresent(Double.self, forKey: .sidebarWidth) ?? Double(DesignTokens.sidebarDefaultWidth)
        sidebarCompactRail = try c.decodeIfPresent(Bool.self, forKey: .sidebarCompactRail) ?? false
        previewWidth = try c.decodeIfPresent(Double.self, forKey: .previewWidth) ?? Double(DesignTokens.previewDefaultWidth)
        showSidebar = try c.decodeIfPresent(Bool.self, forKey: .showSidebar) ?? true
        showPreview = try c.decodeIfPresent(Bool.self, forKey: .showPreview) ?? true
        alwaysShowPaneHeaders = try c.decodeIfPresent(Bool.self, forKey: .alwaysShowPaneHeaders) ?? false
        let decodedBottomH = try c.decodeIfPresent(Double.self, forKey: .bottomAIPanelHeight) ?? 236
        bottomAIPanelHeight = min(540, max(172, decodedBottomH))
        bottomAIPanelMode = try c.decodeIfPresent(BottomAIPanelMode.self, forKey: .bottomAIPanelMode) ?? .inbox

        bookmarks = try c.decodeIfPresent([SavedBookmark].self, forKey: .bookmarks) ?? []
        workspaces = try c.decodeIfPresent([SavedWorkspace].self, forKey: .workspaces) ?? []
        activeWorkspaceID = try c.decodeIfPresent(UUID.self, forKey: .activeWorkspaceID)
        tabGroups = try c.decodeIfPresent([SavedTabGroup].self, forKey: .tabGroups) ?? []
        recentLocations = try c.decodeIfPresent([String].self, forKey: .recentLocations) ?? []
        lastPanePaths = try c.decodeIfPresent([String].self, forKey: .lastPanePaths) ?? []
        savedServers = try c.decodeIfPresent([ServerConnectionConfig].self, forKey: .savedServers) ?? []
        customShortcuts = try c.decodeIfPresent([String: KeyBinding].self, forKey: .customShortcuts) ?? [:]
        ai = try c.decodeIfPresent(AISettings.self, forKey: .ai) ?? AISettings()

        cloudAccounts = try c.decodeIfPresent([CloudDriveAccount].self, forKey: .cloudAccounts) ?? []
        locationColors = try c.decodeIfPresent([String: String].self, forKey: .locationColors) ?? [:]
        volumeSpaceDisplay = try c.decodeIfPresent(VolumeSpaceDisplayMode.self, forKey: .volumeSpaceDisplay) ?? .usageBar
        locationIndicationMode = try c.decodeIfPresent(LocationIndicationMode.self, forKey: .locationIndicationMode) ?? .outline
        showCloudLocations = try c.decodeIfPresent(Bool.self, forKey: .showCloudLocations) ?? true
        showVolumesSection = try c.decodeIfPresent(Bool.self, forKey: .showVolumesSection) ?? true
        showRemoteLocations = try c.decodeIfPresent(Bool.self, forKey: .showRemoteLocations) ?? true
        let decodedColumns = try c.decodeIfPresent([String].self, forKey: .visibleListColumns) ?? ["name", "size", "kind", "date"]
        visibleListColumns = decodedColumns.isEmpty ? ["name", "size", "kind", "date"] : decodedColumns
        autoCloseListColumns = try c.decodeIfPresent(Bool.self, forKey: .autoCloseListColumns) ?? true

        newFileTemplates = try c.decodeIfPresent([NewFileTemplate].self, forKey: .newFileTemplates) ?? NewFileTemplate.builtInDefaults
        customEditorApp = try c.decodeIfPresent(String.self, forKey: .customEditorApp) ?? ""
        quickLaunchItems = try c.decodeIfPresent([QuickLaunchItem].self, forKey: .quickLaunchItems) ?? []
        fileColoringEnabled = try c.decodeIfPresent(Bool.self, forKey: .fileColoringEnabled) ?? false
        fileColoringIgnoreSelected = try c.decodeIfPresent(Bool.self, forKey: .fileColoringIgnoreSelected) ?? true
        fileColorRules = try c.decodeIfPresent([FileColorRule].self, forKey: .fileColorRules) ?? FileColoringService.defaultPresetRules
        autoInstallAppPackages = try c.decodeIfPresent(Bool.self, forKey: .autoInstallAppPackages) ?? false
        autoEjectAfterAppInstall = try c.decodeIfPresent(Bool.self, forKey: .autoEjectAfterAppInstall) ?? true
        autoStashNewItems = try c.decodeIfPresent(Bool.self, forKey: .autoStashNewItems) ?? true
        autoStashDirectories = try c.decodeIfPresent([String].self, forKey: .autoStashDirectories) ?? []
        let decodedHideSec = try c.decodeIfPresent(Int.self, forKey: .stashAutoHideSeconds) ?? 5
        stashAutoHideSeconds = max(0, min(60, decodedHideSec))
        let decodedExpireMin = try c.decodeIfPresent(Int.self, forKey: .stashAutoExpireMinutes) ?? 30
        stashAutoExpireMinutes = max(0, min(1440, decodedExpireMin))
        stashSmartClassifyScope = try c.decodeIfPresent(StashClassifyScope.self, forKey: .stashSmartClassifyScope) ?? .systemFolders
    }

    public mutating func recordRecent(path: String, maxCount: Int = 12) {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        recentLocations.removeAll { $0 == standardized }
        recentLocations.insert(standardized, at: 0)
        if recentLocations.count > maxCount {
            recentLocations = Array(recentLocations.prefix(maxCount))
        }
    }

    public mutating func addAutoStashDirectories(
        _ newPaths: [String],
        defaultDownloadsPath: String = AutoStashService.defaultWatchDirectory.standardizedFileURL.path
    ) {
        let stdDefault = URL(fileURLWithPath: (defaultDownloadsPath as NSString).expandingTildeInPath).standardizedFileURL.path
        var normalized: [String] = []
        var seen = Set<String>()

        let initial = autoStashDirectories.isEmpty ? [stdDefault] : autoStashDirectories
        for raw in initial {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let std = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).standardizedFileURL.path
            if seen.insert(std).inserted {
                normalized.append(std)
            }
        }
        for raw in newPaths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let std = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).standardizedFileURL.path
            if seen.insert(std).inserted {
                normalized.append(std)
            }
        }
        if normalized == [stdDefault] {
            autoStashDirectories = []
        } else {
            autoStashDirectories = normalized
        }
    }

    public mutating func removeAutoStashDirectory(
        _ path: String,
        defaultDownloadsPath: String = AutoStashService.defaultWatchDirectory.standardizedFileURL.path
    ) {
        let stdTarget = URL(fileURLWithPath: (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath).standardizedFileURL.path
        let stdDefault = URL(fileURLWithPath: (defaultDownloadsPath as NSString).expandingTildeInPath).standardizedFileURL.path
        autoStashDirectories.removeAll { raw in
            URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path == stdTarget
        }
        if autoStashDirectories.isEmpty || autoStashDirectories.map({
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path
        }) == [stdDefault] {
            autoStashDirectories = []
        }
    }

    public static func sortLocationKey(for url: URL) -> String {
        url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
    }

    public var defaultSortPreference: FolderSortPreference {
        FolderSortPreference(
            sortKey: defaultSortKey,
            sortAscending: defaultSortAscending,
            groupBy: defaultGroupBy
        )
    }

    public func resolvedSortPreference(for url: URL) -> FolderSortPreference {
        if rememberFolderSort {
            let key = Self.sortLocationKey(for: url)
            if let saved = folderSortPreferences[key] {
                return saved
            }
        }
        return defaultSortPreference
    }

    public func hasCustomSortPreference(for url: URL) -> Bool {
        folderSortPreferences[Self.sortLocationKey(for: url)] != nil
    }

    public mutating func setFolderSortPreference(_ pref: FolderSortPreference, for url: URL, maxCount: Int = 200) {
        let key = Self.sortLocationKey(for: url)
        folderSortPreferences[key] = pref
        if folderSortPreferences.count > maxCount {
            let overflow = folderSortPreferences.count - maxCount
            for staleKey in folderSortPreferences.keys.sorted().prefix(overflow) where staleKey != key {
                folderSortPreferences.removeValue(forKey: staleKey)
            }
        }
    }

    public mutating func clearFolderSortPreference(for url: URL) {
        folderSortPreferences.removeValue(forKey: Self.sortLocationKey(for: url))
    }

    public mutating func setPanePath(_ path: String, at index: Int) {
        guard index >= 0 && index < 4 else { return }
        while lastPanePaths.count <= index {
            lastPanePaths.append(FileManager.default.homeDirectoryForCurrentUser.path)
        }
        lastPanePaths[index] = path
    }

    public func panePath(at index: Int, fallback: URL) -> URL {
        if index >= 0, index < lastPanePaths.count {
            let p = lastPanePaths[index]
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: p)
            }
        }
        return fallback
    }
}

public enum SettingsStore {
    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Gotoo", isDirectory: true)
    }

    public static var defaultFileURL: URL {
        defaultDirectory.appendingPathComponent("settings.json")
    }

    public static func load(from url: URL = defaultFileURL) -> UserSettings {
        guard let data = try? Data(contentsOf: url) else {
            return UserSettings()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(UserSettings.self, from: data)
        } catch {
            // 备份损坏的配置文件以免下次保存直接覆盖丢失用户数据
            let backupURL = url.deletingLastPathComponent().appendingPathComponent("settings.json.bak")
            if !FileManager.default.fileExists(atPath: backupURL.path) {
                try? data.write(to: backupURL, options: .atomic)
            }
            return UserSettings()
        }
    }

    @discardableResult
    public static func save(_ settings: UserSettings, to url: URL = defaultFileURL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(settings)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    public static func exportJSON(_ settings: UserSettings, to url: URL) -> OpResult {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(settings)
            try data.write(to: url, options: .atomic)
            return .success(())
        } catch {
            return .failure(FileOpError(message: "导出配置失败：\(error.localizedDescription)"))
        }
    }

    public static func importJSON(from url: URL) -> Result<UserSettings, FileOpError> {
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(UserSettings.self, from: data)
            return .success(decoded)
        } catch {
            return .failure(FileOpError(message: "导入配置失败：\(error.localizedDescription)"))
        }
    }
}
