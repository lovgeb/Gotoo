import Foundation
import GotooAI
import os

public enum ConflictPolicyOption: String, CaseIterable, LegacyRawValueDecodable {
    case ask
    case keepBoth
    case overwrite
    case resume
    case skip
    case merge
    case overwriteIfNewer
    case overwriteIfDifferentSize
    case overwriteIfLarger

    public static let legacyRawValues: [String: Self] = [
        "每次询问": .ask,
        "保留两者": .keepBoth,
        "覆盖已有": .overwrite,
        "跳过冲突": .skip,
        "合并文件夹": .merge,
    ]

    public var localizedTitle: String {
        switch self {
        case .ask: return GotooL10n.text("enum.conflictPolicy.ask", defaultValue: "Ask Every Time")
        case .keepBoth: return GotooL10n.text("enum.conflictPolicy.keepBoth", defaultValue: "Keep Both")
        case .overwrite: return GotooL10n.text("enum.conflictPolicy.overwrite", defaultValue: "Overwrite Existing")
        case .resume: return GotooL10n.text("enum.conflictPolicy.resume", defaultValue: "Resume")
        case .skip: return GotooL10n.text("enum.conflictPolicy.skip", defaultValue: "Skip Conflicts")
        case .merge: return GotooL10n.text("enum.conflictPolicy.merge", defaultValue: "Merge Folders")
        case .overwriteIfNewer: return GotooL10n.text("enum.conflictPolicy.overwriteIfNewer", defaultValue: "Overwrite if Newer")
        case .overwriteIfDifferentSize:
            return GotooL10n.text("enum.conflictPolicy.overwriteIfDifferentSize", defaultValue: "Overwrite if Different Size")
        case .overwriteIfLarger: return GotooL10n.text("enum.conflictPolicy.overwriteIfLarger", defaultValue: "Overwrite if Larger")
        }
    }

    public var directPolicy: ConflictPolicy? {
        switch self {
        case .ask: return nil
        case .keepBoth: return .keepBoth
        case .overwrite: return .overwrite
        case .resume: return .resume
        case .skip: return .skip
        case .merge: return .merge
        case .overwriteIfNewer: return .overwriteIfNewer
        case .overwriteIfDifferentSize: return .overwriteIfDifferentSize
        case .overwriteIfLarger: return .overwriteIfLarger
        }
    }
}

public enum StashClassifyScope: String, CaseIterable, LegacyRawValueDecodable {
    case systemFolders
    case activeFolder

    public static let legacyRawValues: [String: Self] = [
        "系统常用目录": .systemFolders,
        "当前目录子文件夹": .activeFolder,
    ]

    public var localizedTitle: String {
        switch self {
        case .systemFolders: return GotooL10n.text("enum.stashClassifyScope.systemFolders", defaultValue: "System Folders")
        case .activeFolder: return GotooL10n.text("enum.stashClassifyScope.activeFolder", defaultValue: "Current Folder Subfolders")
        }
    }
}

public enum TailscaleConnectionMode: String, CaseIterable, LegacyRawValueDecodable {
    case auto
    case embedded
    case systemApp

    public static let legacyRawValues: [String: Self] = [
        "自动（优先内置，回退系统）": .auto,
        "内置 Tailscale 服务": .embedded,
        "系统 Tailscale 客户端": .systemApp,
    ]

    public var localizedTitle: String {
        switch self {
        case .auto: return GotooL10n.text("enum.tailscaleMode.auto", defaultValue: "Auto (Embedded First, System Fallback)")
        case .embedded: return GotooL10n.text("enum.tailscaleMode.embedded", defaultValue: "Embedded Tailscale Service")
        case .systemApp: return GotooL10n.text("enum.tailscaleMode.systemApp", defaultValue: "System Tailscale App")
        }
    }
}

public enum ReminderDeliveryStyle: String, CaseIterable, LegacyRawValueDecodable {
    case bubbleAndSystem
    case bubbleOnly
    case systemOnly
    case badgeOnly

    public static let legacyRawValues: [String: Self] = [
        "角色气泡 + 系统通知": .bubbleAndSystem,
        "仅角色气泡": .bubbleOnly,
        "仅系统通知": .systemOnly,
        "静默仅角标": .badgeOnly,
    ]

    public var localizedTitle: String {
        switch self {
        case .bubbleAndSystem: return GotooL10n.text("enum.reminderDelivery.bubbleAndSystem", defaultValue: "Companion Bubble + System Notification")
        case .bubbleOnly: return GotooL10n.text("enum.reminderDelivery.bubbleOnly", defaultValue: "Companion Bubble Only")
        case .systemOnly: return GotooL10n.text("enum.reminderDelivery.systemOnly", defaultValue: "System Notification Only")
        case .badgeOnly: return GotooL10n.text("enum.reminderDelivery.badgeOnly", defaultValue: "Silent Badge Only")
        }
    }
}

public struct NotificationSettings: Codable, Sendable, Equatable {
    public var notifyOnTaskCompletion: Bool = true
    public var notifyOnAutoInstall: Bool = true
    public var notifyOnRemoteEvents: Bool = true
    public var notifyOnAIAutomation: Bool = true
    public var suppressSystemNotificationsWhenActive: Bool = true
    public var allowPluginReminders: Bool = true
    public var reminderDeliveryStyle: ReminderDeliveryStyle = .bubbleAndSystem
    public var quietHoursEnabled: Bool = false
    public var quietHoursStartHour: Int = 22
    public var quietHoursEndHour: Int = 8

    public init(
        notifyOnTaskCompletion: Bool = true,
        notifyOnAutoInstall: Bool = true,
        notifyOnRemoteEvents: Bool = true,
        notifyOnAIAutomation: Bool = true,
        suppressSystemNotificationsWhenActive: Bool = true,
        allowPluginReminders: Bool = true,
        reminderDeliveryStyle: ReminderDeliveryStyle = .bubbleAndSystem,
        quietHoursEnabled: Bool = false,
        quietHoursStartHour: Int = 22,
        quietHoursEndHour: Int = 8
    ) {
        self.notifyOnTaskCompletion = notifyOnTaskCompletion
        self.notifyOnAutoInstall = notifyOnAutoInstall
        self.notifyOnRemoteEvents = notifyOnRemoteEvents
        self.notifyOnAIAutomation = notifyOnAIAutomation
        self.suppressSystemNotificationsWhenActive = suppressSystemNotificationsWhenActive
        self.allowPluginReminders = allowPluginReminders
        self.reminderDeliveryStyle = reminderDeliveryStyle
        self.quietHoursEnabled = quietHoursEnabled
        self.quietHoursStartHour = min(23, max(0, quietHoursStartHour))
        self.quietHoursEndHour = min(23, max(0, quietHoursEndHour))
    }

    private enum CodingKeys: String, CodingKey {
        case notifyOnTaskCompletion
        case notifyOnAutoInstall
        case notifyOnRemoteEvents
        case notifyOnAIAutomation
        case suppressSystemNotificationsWhenActive
        case allowPluginReminders
        case reminderDeliveryStyle
        case quietHoursEnabled
        case quietHoursStartHour
        case quietHoursEndHour
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notifyOnTaskCompletion = try c.decodeIfPresent(Bool.self, forKey: .notifyOnTaskCompletion) ?? true
        notifyOnAutoInstall = try c.decodeIfPresent(Bool.self, forKey: .notifyOnAutoInstall) ?? true
        notifyOnRemoteEvents = try c.decodeIfPresent(Bool.self, forKey: .notifyOnRemoteEvents) ?? true
        notifyOnAIAutomation = try c.decodeIfPresent(Bool.self, forKey: .notifyOnAIAutomation) ?? true
        suppressSystemNotificationsWhenActive = try c.decodeIfPresent(Bool.self, forKey: .suppressSystemNotificationsWhenActive) ?? true
        allowPluginReminders = try c.decodeIfPresent(Bool.self, forKey: .allowPluginReminders) ?? true
        reminderDeliveryStyle = (try? c.decodeIfPresent(ReminderDeliveryStyle.self, forKey: .reminderDeliveryStyle)) ?? .bubbleAndSystem
        quietHoursEnabled = try c.decodeIfPresent(Bool.self, forKey: .quietHoursEnabled) ?? false
        let rawStart = try c.decodeIfPresent(Int.self, forKey: .quietHoursStartHour) ?? 22
        let rawEnd = try c.decodeIfPresent(Int.self, forKey: .quietHoursEndHour) ?? 8
        quietHoursStartHour = min(23, max(0, rawStart))
        quietHoursEndHour = min(23, max(0, rawEnd))
    }
}

public struct PluginSystemSettings: Codable, Sendable, Equatable {
    public static let defaultRegistryURL = "https://raw.githubusercontent.com/gotoo-app/gotoo-plugins/main/registry.json"

    public var enabled: Bool = true
    public var allowCommunityPlugins: Bool = true
    public var registryURL: String = PluginSystemSettings.defaultRegistryURL
    public var developerModeEnabled: Bool = false
    public var enableWebViewInspector: Bool = false
    public var verbosePluginLogging: Bool = false
    public var localDevPluginPaths: [String] = []
    public var disabledPluginIDs: [String] = []
    public var activeRightPanelPluginID: String? = nil
    public var approvedPermissionsByPluginID: [String: [String]] = [:]

    public init(
        enabled: Bool = true,
        allowCommunityPlugins: Bool = true,
        registryURL: String = PluginSystemSettings.defaultRegistryURL,
        developerModeEnabled: Bool = false,
        enableWebViewInspector: Bool = false,
        verbosePluginLogging: Bool = false,
        localDevPluginPaths: [String] = [],
        disabledPluginIDs: [String] = [],
        activeRightPanelPluginID: String? = nil,
        approvedPermissionsByPluginID: [String: [String]] = [:]
    ) {
        self.enabled = enabled
        self.allowCommunityPlugins = allowCommunityPlugins
        let cleanURL = registryURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.registryURL = cleanURL.isEmpty ? Self.defaultRegistryURL : cleanURL
        self.developerModeEnabled = developerModeEnabled
        self.enableWebViewInspector = enableWebViewInspector
        self.verbosePluginLogging = verbosePluginLogging
        self.localDevPluginPaths = Self.normalizedPaths(localDevPluginPaths)
        self.disabledPluginIDs = Self.normalizedPluginIDs(disabledPluginIDs)
        let cleanActive = activeRightPanelPluginID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.activeRightPanelPluginID = (cleanActive?.isEmpty == false) ? cleanActive : nil
        self.approvedPermissionsByPluginID = Self.normalizedApprovedPermissionsMap(approvedPermissionsByPluginID)
    }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case allowCommunityPlugins
        case registryURL
        case developerModeEnabled
        case enableWebViewInspector
        case verbosePluginLogging
        case localDevPluginPaths
        case disabledPluginIDs
        case activeRightPanelPluginID
        case approvedPermissionsByPluginID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        allowCommunityPlugins = try c.decodeIfPresent(Bool.self, forKey: .allowCommunityPlugins) ?? true
        let rawURL = (try c.decodeIfPresent(String.self, forKey: .registryURL) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        registryURL = rawURL.isEmpty ? Self.defaultRegistryURL : rawURL
        developerModeEnabled = try c.decodeIfPresent(Bool.self, forKey: .developerModeEnabled) ?? false
        enableWebViewInspector = try c.decodeIfPresent(Bool.self, forKey: .enableWebViewInspector) ?? false
        verbosePluginLogging = try c.decodeIfPresent(Bool.self, forKey: .verbosePluginLogging) ?? false
        let rawPaths = try c.decodeIfPresent([String].self, forKey: .localDevPluginPaths) ?? []
        localDevPluginPaths = Self.normalizedPaths(rawPaths)
        let rawDisabled = try c.decodeIfPresent([String].self, forKey: .disabledPluginIDs) ?? []
        disabledPluginIDs = Self.normalizedPluginIDs(rawDisabled)
        let rawActive = (try c.decodeIfPresent(String.self, forKey: .activeRightPanelPluginID))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        activeRightPanelPluginID = (rawActive?.isEmpty == false) ? rawActive : nil
        let rawApproved = try c.decodeIfPresent([String: [String]].self, forKey: .approvedPermissionsByPluginID) ?? [:]
        approvedPermissionsByPluginID = Self.normalizedApprovedPermissionsMap(rawApproved)
    }

    public func isPluginEnabled(_ pluginID: String) -> Bool {
        let clean = pluginID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled, !clean.isEmpty else { return false }
        return !disabledPluginIDs.contains(clean)
    }

    public mutating func setPluginEnabled(_ pluginID: String, isEnabled: Bool) {
        let clean = pluginID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if isEnabled {
            disabledPluginIDs.removeAll { $0 == clean }
        } else if !disabledPluginIDs.contains(clean) {
            disabledPluginIDs.append(clean)
        }
    }

    public func approvedPermissions(for pluginID: String) -> Set<PluginPermission> {
        let clean = pluginID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let rawList = approvedPermissionsByPluginID[clean] else { return [] }
        return Set(rawList.compactMap(PluginPermission.init(rawValue:)))
    }

    public func isPermissionEffective(_ permission: PluginPermission, for plugin: LoadedPlugin) -> Bool {
        guard plugin.manifest.hasPermission(permission) else { return false }
        switch plugin.source {
        case .builtIn, .localDev:
            return true
        case .installed:
            return approvedPermissions(for: plugin.id).contains(permission)
        }
    }

    public func unapprovedPermissions(for plugin: LoadedPlugin) -> [PluginPermission] {
        guard plugin.source == .installed else { return [] }
        let approved = approvedPermissions(for: plugin.id)
        return plugin.manifest.permissions.filter { !approved.contains($0) }
    }

    public mutating func setApprovedPermissions(_ permissions: [PluginPermission], for pluginID: String) {
        let clean = pluginID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        approvedPermissionsByPluginID[clean] = Self.normalizedPermissionRawValues(permissions.map(\.rawValue))
    }

    public mutating func revokeApprovedPermissions(for pluginID: String) {
        let clean = pluginID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        approvedPermissionsByPluginID.removeValue(forKey: clean)
    }

    public mutating func addLocalDevPluginPaths(_ newPaths: [String]) {
        localDevPluginPaths = Self.normalizedPaths(localDevPluginPaths + newPaths)
    }

    public mutating func removeLocalDevPluginPath(_ path: String) {
        let target = Self.normalizePath(path)
        localDevPluginPaths.removeAll { Self.normalizePath($0) == target }
    }

    private static func normalizePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    private static func normalizedPaths(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in paths {
            let std = normalizePath(raw)
            if !std.isEmpty, seen.insert(std).inserted {
                result.append(std)
            }
        }
        return result
    }

    private static func normalizedPluginIDs(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in ids {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty, seen.insert(clean).inserted {
                result.append(clean)
            }
        }
        return result
    }

    private static func normalizedPermissionRawValues(_ rawValues: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in rawValues {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty, seen.insert(clean).inserted {
                result.append(clean)
            }
        }
        return result
    }

    private static func normalizedApprovedPermissionsMap(_ rawMap: [String: [String]]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for (rawKey, rawPermissions) in rawMap {
            let cleanKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanKey.isEmpty else { continue }
            result[cleanKey] = normalizedPermissionRawValues(rawPermissions)
        }
        return result
    }
}

/// Persisted layout mode for About This Mac (`Mac Pass` overview + Checkup vs seven-card `Classic` grid).
public enum AboutMacLayoutMode: String, Codable, CaseIterable, Equatable, Sendable {
    case macPass
    case classic

    public var localizedTitle: String {
        switch self {
        case .macPass:
            return GotooL10n.text("aboutMac.layout.macPass", defaultValue: "Mac Pass")
        case .classic:
            return GotooL10n.text("aboutMac.layout.classic", defaultValue: "Classic")
        }
    }

    public var symbolName: String {
        switch self {
        case .macPass:
            return "person.text.rectangle"
        case .classic:
            return "square.grid.2x2"
        }
    }

    public var tooltip: String {
        switch self {
        case .macPass:
            return GotooL10n.text(
                "aboutMac.layout.macPass.tooltip",
                defaultValue: "Show the shareable Mac Pass card and prioritized health checkup"
            )
        case .classic:
            return GotooL10n.text(
                "aboutMac.layout.classic.tooltip",
                defaultValue: "Show all seven diagnostic detail cards"
            )
        }
    }
}

/// Background rendering mode for the opt-in Home start surface.
public enum HomeBackgroundMode: String, Codable, CaseIterable, Equatable, Sendable {
    case none
    case gradient
    case customImage
}

/// Built-in procedural CoreGraphics gradient presets for the Home start surface.
public enum HomeBackgroundPreset: String, Codable, CaseIterable, Equatable, Sendable {
    case aurora
    case nordicMist
    case duskHorizon
    case coastalPine
    case warmSand
    case midnightIndigo

    public var localizedTitle: String {
        switch self {
        case .aurora:
            return GotooL10n.text("home.background.preset.aurora", defaultValue: "Aurora")
        case .nordicMist:
            return GotooL10n.text("home.background.preset.nordicMist", defaultValue: "Nordic Mist")
        case .duskHorizon:
            return GotooL10n.text("home.background.preset.duskHorizon", defaultValue: "Dusk Horizon")
        case .coastalPine:
            return GotooL10n.text("home.background.preset.coastalPine", defaultValue: "Coastal Pine")
        case .warmSand:
            return GotooL10n.text("home.background.preset.warmSand", defaultValue: "Warm Sand")
        case .midnightIndigo:
            return GotooL10n.text("home.background.preset.midnightIndigo", defaultValue: "Midnight Indigo")
        }
    }
}

/// Rendering style for a custom Home wallpaper image.
public enum HomeBackgroundImageStyle: String, Codable, CaseIterable, Equatable, Sendable {
    case photo
    case mosaic
}

/// Persisted background configuration for the Home start surface.
public struct HomeBackgroundConfig: Codable, Equatable, Sendable {
    public var mode: HomeBackgroundMode = .none
    public var preset: HomeBackgroundPreset = .aurora
    public var customImagePath: String = ""
    public var blurRadius: Double = 0
    public var tintOpacity: Double = 0.18
    public var imageStyle: HomeBackgroundImageStyle = .photo
    public var matchSidebar: Bool = false

    public static func clampBlurRadius(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(24, max(0, value))
    }

    public static func clampTintOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return 0.18 }
        return min(0.65, max(0, value))
    }

    public init(
        mode: HomeBackgroundMode = .none,
        preset: HomeBackgroundPreset = .aurora,
        customImagePath: String = "",
        blurRadius: Double = 0,
        tintOpacity: Double = 0.18,
        imageStyle: HomeBackgroundImageStyle = .photo,
        matchSidebar: Bool = false
    ) {
        self.mode = mode
        self.preset = preset
        self.customImagePath = customImagePath.trimmingCharacters(in: .whitespacesAndNewlines)
        self.blurRadius = Self.clampBlurRadius(blurRadius)
        self.tintOpacity = Self.clampTintOpacity(tintOpacity)
        self.imageStyle = imageStyle
        self.matchSidebar = matchSidebar
    }

    private enum CodingKeys: String, CodingKey {
        case mode, preset, customImagePath, blurRadius, tintOpacity, imageStyle, matchSidebar
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? c.decodeIfPresent(HomeBackgroundMode.self, forKey: .mode)) ?? .none
        preset = (try? c.decodeIfPresent(HomeBackgroundPreset.self, forKey: .preset)) ?? .aurora
        customImagePath = (try c.decodeIfPresent(String.self, forKey: .customImagePath) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        blurRadius = Self.clampBlurRadius(try c.decodeIfPresent(Double.self, forKey: .blurRadius) ?? 0)
        tintOpacity = Self.clampTintOpacity(try c.decodeIfPresent(Double.self, forKey: .tintOpacity) ?? 0.18)
        imageStyle = (try? c.decodeIfPresent(HomeBackgroundImageStyle.self, forKey: .imageStyle)) ?? .photo
        matchSidebar = (try? c.decodeIfPresent(Bool.self, forKey: .matchSidebar)) ?? false
    }
}

/// Grouped Home customization model passed between UserSettings, HomeStartView, and HomeCustomizePopoverController.
public struct HomeCustomizationSettings: Codable, Equatable, Sendable {
    public var showSmartRecents: Bool = true
    public var showDownloadsInbox: Bool = true
    public var showDiskSpace: Bool = true
    public var showPinnedFolder: Bool = true
    public var pinnedFolderPath: String = ""
    public var background: HomeBackgroundConfig = HomeBackgroundConfig()
    public var colorfulSidebarIcons: Bool = false

    public init(
        showSmartRecents: Bool = true,
        showDownloadsInbox: Bool = true,
        showDiskSpace: Bool = true,
        showPinnedFolder: Bool = true,
        pinnedFolderPath: String = "",
        background: HomeBackgroundConfig = HomeBackgroundConfig(),
        colorfulSidebarIcons: Bool = false
    ) {
        self.showSmartRecents = showSmartRecents
        self.showDownloadsInbox = showDownloadsInbox
        self.showDiskSpace = showDiskSpace
        self.showPinnedFolder = showPinnedFolder
        self.pinnedFolderPath = pinnedFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        self.background = background
        self.colorfulSidebarIcons = colorfulSidebarIcons
    }

    private enum CodingKeys: String, CodingKey {
        case showSmartRecents, showDownloadsInbox, showDiskSpace, showPinnedFolder, pinnedFolderPath, background, colorfulSidebarIcons
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        showSmartRecents = try c.decodeIfPresent(Bool.self, forKey: .showSmartRecents) ?? true
        showDownloadsInbox = try c.decodeIfPresent(Bool.self, forKey: .showDownloadsInbox) ?? true
        showDiskSpace = try c.decodeIfPresent(Bool.self, forKey: .showDiskSpace) ?? true
        showPinnedFolder = try c.decodeIfPresent(Bool.self, forKey: .showPinnedFolder) ?? true
        pinnedFolderPath = (try c.decodeIfPresent(String.self, forKey: .pinnedFolderPath) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        background = (try? c.decodeIfPresent(HomeBackgroundConfig.self, forKey: .background)) ?? HomeBackgroundConfig()
        colorfulSidebarIcons = try c.decodeIfPresent(Bool.self, forKey: .colorfulSidebarIcons) ?? false
    }

    public static let defaults = HomeCustomizationSettings()
}

/// Per-extension external editor mapping rule.
public struct FileTypeEditorRule: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var extensions: [String]
    public var applicationPath: String
    public var isEnabled: Bool

    public static func normalizeExtension(_ raw: String) -> String {
        var token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while token.hasPrefix(".") {
            token.removeFirst()
            token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return token.lowercased()
    }

    public static func normalizeExtensions(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        var normalized: [String] = []
        normalized.reserveCapacity(raw.count)
        for token in raw {
            let clean = normalizeExtension(token)
            if !clean.isEmpty, seen.insert(clean).inserted {
                normalized.append(clean)
            }
        }
        return normalized
    }

    public static func parseExtensions(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",; \t\n\r")
        let tokens = raw.components(separatedBy: separators)
        return normalizeExtensions(tokens)
    }

    public init(
        id: UUID = UUID(),
        extensions: [String],
        applicationPath: String,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.extensions = Self.normalizeExtensions(extensions)
        self.applicationPath = applicationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        self.isEnabled = isEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case extensions
        case applicationPath
        case isEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let rawExtensions = try c.decodeIfPresent([String].self, forKey: .extensions) ?? []
        extensions = Self.normalizeExtensions(rawExtensions)
        applicationPath = (try c.decodeIfPresent(String.self, forKey: .applicationPath) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }

    public func matches(fileExtension: String) -> Bool {
        guard isEnabled else { return false }
        let normalized = Self.normalizeExtension(fileExtension)
        guard !normalized.isEmpty else { return false }
        return Self.normalizeExtensions(extensions).contains(normalized)
    }

    public var displayExtensions: String {
        Self.normalizeExtensions(extensions).map { ".\($0)" }.joined(separator: ", ")
    }
}

/// 用户配置持久化（JSON 原子写入 ~/Library/Application Support/Gotoo/settings.json）。
/// 远程服务器密码仅存系统 Keychain，不写入本文件。
public struct UserSettings: Codable, Sendable {
    public var themePreset: ThemePreset = .nordic
    public var appearanceMode: AppearanceMode = .system
    public var density: DensityMode = .comfortable
    public var textScale: Double = 1.0
    public var motionSpeed: MotionSpeed = .snappy
    public var uiFontFamily: String = ""
    public var terminalFontFamily: String = ""

    public static let currentSortDefaultsVersion: Int = 3

    public var showHiddenFiles: Bool = false
    public var defaultSortKey: SortKey = .dateAdded
    public var defaultSortAscending: Bool = false
    public var defaultGroupBy: GroupByKey = .dateAdded
    public var folderPlacement: FolderPlacement = .mixed
    public var sortDefaultsVersion: Int = UserSettings.currentSortDefaultsVersion
    public var rememberFolderSort: Bool = true
    public var folderSortPreferences: [String: FolderSortPreference] = [:]
    public var folderPreferenceLRUOrder: [String] = []
    public var showFileExtensions: Bool = true

    /// 向后兼容计算属性：置顶返回 `true`，其余状态返回 `false`；写入时映射到 `.top` / `.mixed`。
    public var foldersOnTop: Bool {
        get { folderPlacement == .top }
        set { folderPlacement = newValue ? .top : .mixed }
    }
    public var confirmDelete: Bool = false
    public var promptAppUninstallCleanup: Bool = true
    public var sameVolumeMove: Bool = true
    public var openArchivesInline: Bool = true

    public var defaultConflictPolicy: ConflictPolicyOption = .ask
    public var maxConcurrentTasks: Int = 2
    public var uploadBandwidthLimitKBps: Int = 0
    public var downloadBandwidthLimitKBps: Int = 0
    public var autoRetryMaxAttempts: Int = 3
    public var autoRetryBaseDelaySeconds: Double = 2.0
    public var verifyTransferChecksums: Bool = false
    public var customHiddenPatterns: [String] = []
    public static let defaultCustomTerminalApp = "/System/Applications/Utilities/Terminal.app"
    public var customTerminalApp: String = UserSettings.defaultCustomTerminalApp
    public var terminalLaunchMode: TerminalLaunchMode = .embedded
    public var customTerminalCommand: String = ""
    public var embeddedTerminalShell: String = ""
    public var embeddedTerminalFollowFolder: Bool = true
    public var embeddedTerminalFontSize: Double = 12.0
    public var embeddedTerminalAutocompleteEnabled: Bool = true
    public var embeddedTerminalShowSuggestionPopup: Bool = true
    public var embeddedTerminalImportShellHistory: Bool = true
    public var embeddedTerminalCursorBlink: Bool = true
    public var showTailscaleInSidebar: Bool = false
    public var showSSHConfigHosts: Bool = false
    public var sshPromptOnUnknownHostKey: Bool = false
    public var sshDefaultUsername: String = ""
    public var sshPreferredUsernames: [String: String] = [:]
    public var customTailscaleCLIPath: String = ""
    public var tailscaleConnectionMode: TailscaleConnectionMode = .auto
    public var tailscaleEmbeddedEnabled: Bool = false
    public var tailscaleEmbeddedHostname: String = ""
    public var tailscaleEmbeddedControlURL: String = ""
    public var tailscaleEmbeddedTags: String = ""
    public var tailscaleEmbeddedOutbound: Bool = true

    public var defaultViewMode: ViewMode = .list
    public var aboutMacLayoutMode: AboutMacLayoutMode = .macPass
    public var defaultIconScaleLevel: Int = 0
    public var openHomeOnNewWindow: Bool = false
    public var openHomeOnNewTab: Bool = false
    public var homeShowSmartRecents: Bool = true
    public var homeShowDownloadsInbox: Bool = true
    public var homeShowDiskSpace: Bool = true
    public var homeShowPinnedFolder: Bool = true
    public var homePinnedFolderPath: String = ""
    public var homeBackground: HomeBackgroundConfig = HomeBackgroundConfig()
    public var colorfulSidebarIcons: Bool = false

    public var homeCustomization: HomeCustomizationSettings {
        get {
            HomeCustomizationSettings(
                showSmartRecents: homeShowSmartRecents,
                showDownloadsInbox: homeShowDownloadsInbox,
                showDiskSpace: homeShowDiskSpace,
                showPinnedFolder: homeShowPinnedFolder,
                pinnedFolderPath: homePinnedFolderPath,
                background: homeBackground,
                colorfulSidebarIcons: colorfulSidebarIcons
            )
        }
        set {
            homeShowSmartRecents = newValue.showSmartRecents
            homeShowDownloadsInbox = newValue.showDownloadsInbox
            homeShowDiskSpace = newValue.showDiskSpace
            homeShowPinnedFolder = newValue.showPinnedFolder
            homePinnedFolderPath = newValue.pinnedFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
            homeBackground = newValue.background
            colorfulSidebarIcons = newValue.colorfulSidebarIcons
        }
    }
    public var sidebarWidth: Double = Double(DesignTokens.sidebarDefaultWidth)
    public var sidebarCompactRail: Bool = false
    public var previewWidth: Double = Double(DesignTokens.previewDefaultWidth)
    public var previewCompactWidth: Bool = false
    public var showSidebar: Bool = true
    public var showPreview: Bool = true
    public var alwaysShowPaneHeaders: Bool = false
    public var bottomAIPanelHeight: Double = 236
    public var bottomAIPanelMode: BottomAIPanelMode = .inbox

    public var bookmarks: [SavedBookmark] = []
    public var bookmarkCollections: [BookmarkCollection] = []
    public var directoryHotlist: [DirectoryHotlistEntry] = []
    public var bookmarksLayoutMode: BookmarkLayoutMode = .grid
    public var bookmarksSortOrder: BookmarkSortOrder = .dateAdded
    public var enableGlobalBookmarkCapture: Bool = false
    public var projectHubs: [ProjectHub] = []
    public var smartFolders: [SmartFolder] = []
    public var workspaces: [SavedWorkspace] = []
    public var activeWorkspaceID: UUID? = nil
    public var tabGroups: [SavedTabGroup] = []
    public var recentLocations: [String] = []
    public var lastPanePaths: [String] = []
    public var savedServers: [ServerConnectionConfig] = []
    public var shortcutPreset: ShortcutPreset = .gotooDefault
    public var customShortcuts: [String: KeyBinding] = [:]
    public var ai: AISettings = AISettings()

    public var cloudAccounts: [CloudDriveAccount] = []
    public var locationColors: [String: String] = [:]
    public var volumeSpaceDisplay: VolumeSpaceDisplayMode = .usageBar
    public var locationIndicationMode: LocationIndicationMode = .outline
    public var showCloudLocations: Bool = true
    public var showVolumesSection: Bool = true
    public var showRemoteLocations: Bool = true
    public var hiddenSidebarItemIDs: [String] = []
    public var showHiddenSidebarItems: Bool = false
    public static let defaultCollapsedSidebarSectionIDs: [String] = [
        "sec-tag",
        "sec-hub-archived",
    ]
    public var collapsedSidebarSectionIDs: [String] = UserSettings.defaultCollapsedSidebarSectionIDs
    public var sidebarFavoriteOrder: [String] = []
    public static let defaultListColumnOrder: [String] = [
        "name",
        "location",
        "size",
        "kind",
        "date",
        "created",
        "dateAdded",
        "availability",
        "sizeOnDisk",
        "tags",
        "comments",
    ]

    public var visibleListColumns: [String] = ["name", "size", "kind", "date"]
    public var listColumnOrder: [String] = UserSettings.defaultListColumnOrder
    public var autoCloseListColumns: Bool = true
    public var autoFitNameColumnOnOpen: Bool = false
    public var calculateAllFolderSizes: Bool = false
    public var automaticFolderSymbolsEnabled: Bool = true

    public var newFileTemplates: [NewFileTemplate] = NewFileTemplate.builtInDefaults
    public var customEditorApp: String = ""
    public var fileTypeEditorRules: [FileTypeEditorRule] = []
    public var diffToolPreset: String = ""
    public var customDiffToolCommand: String = ""
    public var quickLaunchItems: [QuickLaunchItem] = []
    public var fileColoringEnabled: Bool = false
    public var fileColoringIgnoreSelected: Bool = true
    public var fileColorRules: [FileColorRule] = FileColoringService.defaultPresetRules
    public var transferSkipRulesEnabled: Bool = true
    public var transferSkipRules: [TransferSkipRule] = TransferSkipRuleEngine.defaultPresetRules
    public var preserveTransferTimestamps: Bool = true
    public var preserveTransferPermissions: Bool = true
    public var defaultUploadFileMode: String? = nil
    public var defaultUploadFolderMode: String? = nil

    public var transferMetadataPolicy: TransferMetadataPolicy {
        get {
            TransferMetadataPolicy(
                preserveTimestamps: preserveTransferTimestamps,
                preservePermissions: preserveTransferPermissions,
                defaultUploadFileMode: defaultUploadFileMode,
                defaultUploadFolderMode: defaultUploadFolderMode
            )
        }
        set {
            preserveTransferTimestamps = newValue.preserveTimestamps
            preserveTransferPermissions = newValue.preservePermissions
            defaultUploadFileMode = TransferMetadataPolicy.normalizeOctalMode(newValue.defaultUploadFileMode)
            defaultUploadFolderMode = TransferMetadataPolicy.normalizeOctalMode(newValue.defaultUploadFolderMode)
        }
    }

    public var autoInstallAppPackages: Bool = false
    public var autoEjectAfterAppInstall: Bool = true
    public var autoStashNewItems: Bool = false
    public var autoStashDirectories: [String] = []
    public var stashAutoHideSeconds: Int = 5
    public var stashAutoExpireMinutes: Int = 30
    public var stashSmartClassifyScope: StashClassifyScope = .systemFolders
    public var hoverBarMenusEnabled: Bool = false
    public var toolbarActionIDs: [ToolbarActionID] = ToolbarActionID.defaultOrder
    public var enableBackgroundAccessibilityAnnouncements: Bool = true
    public var pluginSystem: PluginSystemSettings = PluginSystemSettings()
    public var notifications: NotificationSettings = NotificationSettings()
    public var hasCompletedPermissionOnboarding: Bool = false
    public var menuBarEnabled: Bool = false
    public var menuBarQuickAccessFolders: [String] = []
    public var menuBarPinnedWorkspaceIDs: [UUID] = []
    public var pinnedQuickActionIDs: [String] = UserSettings.defaultPinnedQuickActionIDs
    public var hiddenContextMenuItemIDs: [String] = []
    public var contextMenuItemOrder: [String] = []
    public var profileSyncEnabled: Bool = false
    public var profileSyncFolderPath: String = ""
    public var flatViewMaxDepth: Int = FlatViewOptions.defaultMaxDepth
    public var flatViewMaxItemCount: Int = FlatViewOptions.defaultMaxItemCount
    public var peekSizingMode: PeekSizingMode = .fixed
    public var peekWindowFrame: SavedWindowFrame? = nil
    public var spotlightIndexWorkspaces: Bool = true
    public var spotlightIndexProjectHubs: Bool = true
    public var spotlightIndexBookmarkCollections: Bool = true
    public var spotlightIndexSavedLinks: Bool = true

    public static let maxMenuBarQuickAccessFolders: Int = 6
    public static let maxMenuBarRecentFolders: Int = 2
    public static let maxMenuBarPinnedWorkspaces: Int = 4
    public static let maxPinnedQuickActions: Int = 6
    public static let defaultPinnedQuickActionIDs: [String] = [
        CoreQuickActionID.copy.rawValue,
        CoreQuickActionID.rename.rawValue,
        CoreQuickActionID.duplicate.rawValue,
        CoreQuickActionID.quickLook.rawValue,
        CoreQuickActionID.share.rawValue,
        CoreQuickActionID.moveToTrash.rawValue,
    ]

    private enum CodingKeys: String, CodingKey {
        case themePreset, appearanceMode, density, textScale, motionSpeed, uiFontFamily, terminalFontFamily
        case showHiddenFiles
        case defaultSortKey, defaultSortAscending, defaultGroupBy, folderPlacement, sortDefaultsVersion, rememberFolderSort, folderSortPreferences
        case folderPreferenceLRUOrder
        case defaultIconScaleLevel
        case showFileExtensions, confirmDelete, promptAppUninstallCleanup, sameVolumeMove, openArchivesInline
        case defaultConflictPolicy, maxConcurrentTasks, customHiddenPatterns, customTerminalApp
        case uploadBandwidthLimitKBps
        case downloadBandwidthLimitKBps
        case autoRetryMaxAttempts
        case autoRetryBaseDelaySeconds
        case verifyTransferChecksums
        case terminalLaunchMode, customTerminalCommand, embeddedTerminalShell, embeddedTerminalFollowFolder, embeddedTerminalFontSize
        case embeddedTerminalAutocompleteEnabled, embeddedTerminalShowSuggestionPopup, embeddedTerminalImportShellHistory, embeddedTerminalCursorBlink
        case showTailscaleInSidebar, showSSHConfigHosts, sshPromptOnUnknownHostKey, sshDefaultUsername, sshPreferredUsernames, customTailscaleCLIPath
        case tailscaleConnectionMode, tailscaleEmbeddedEnabled, tailscaleEmbeddedHostname, tailscaleEmbeddedControlURL, tailscaleEmbeddedTags,
            tailscaleEmbeddedOutbound
        case defaultViewMode, aboutMacLayoutMode, sidebarWidth, sidebarCompactRail, previewWidth, previewCompactWidth, showSidebar, showPreview,
            alwaysShowPaneHeaders,
            bottomAIPanelHeight,
            bottomAIPanelMode
        case openHomeOnNewWindow, openHomeOnNewTab
        case homeShowSmartRecents, homeShowDownloadsInbox, homeShowDiskSpace, homeShowPinnedFolder, homePinnedFolderPath, homeBackground, colorfulSidebarIcons
        case bookmarks, bookmarkCollections, directoryHotlist, bookmarksLayoutMode, bookmarksSortOrder, enableGlobalBookmarkCapture, projectHubs, smartFolders,
            workspaces,
            activeWorkspaceID, tabGroups, recentLocations, lastPanePaths,
            savedServers, shortcutPreset,
            customShortcuts, ai
        case cloudAccounts, locationColors, volumeSpaceDisplay, locationIndicationMode
        case showCloudLocations, showVolumesSection, showRemoteLocations
        case hiddenSidebarItemIDs, showHiddenSidebarItems, collapsedSidebarSectionIDs, sidebarFavoriteOrder
        case visibleListColumns, listColumnOrder, autoCloseListColumns, autoFitNameColumnOnOpen, calculateAllFolderSizes, automaticFolderSymbolsEnabled
        case newFileTemplates, customEditorApp, fileTypeEditorRules, diffToolPreset, customDiffToolCommand, quickLaunchItems
        case fileColoringEnabled, fileColoringIgnoreSelected, fileColorRules
        case transferSkipRulesEnabled, transferSkipRules
        case preserveTransferTimestamps, preserveTransferPermissions, defaultUploadFileMode, defaultUploadFolderMode
        case autoInstallAppPackages, autoEjectAfterAppInstall
        case autoStashNewItems, autoStashDirectories
        case stashAutoHideSeconds, stashAutoExpireMinutes, stashSmartClassifyScope
        case hoverBarMenusEnabled, toolbarActionIDs, enableBackgroundAccessibilityAnnouncements
        case pluginSystem, notifications
        case hasCompletedPermissionOnboarding
        case menuBarEnabled, menuBarQuickAccessFolders, menuBarPinnedWorkspaceIDs
        case pinnedQuickActionIDs, hiddenContextMenuItemIDs, contextMenuItemOrder
        case profileSyncEnabled, profileSyncFolderPath
        case flatViewMaxDepth, flatViewMaxItemCount
        case peekSizingMode, peekWindowFrame
        case spotlightIndexWorkspaces, spotlightIndexProjectHubs, spotlightIndexBookmarkCollections, spotlightIndexSavedLinks
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case foldersOnTop
    }

    public static func clampTextScale(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(2.0, max(1.0, value))
    }

    public static func normalizeListColumnOrder(_ raw: [String]) -> [String] {
        let validSet = Set(defaultListColumnOrder)
        var seen: Set<String> = []
        var normalized: [String] = []
        normalized.reserveCapacity(defaultListColumnOrder.count)
        for id in raw where validSet.contains(id) && seen.insert(id).inserted {
            normalized.append(id)
        }
        for id in defaultListColumnOrder where seen.insert(id).inserted {
            normalized.append(id)
        }
        return normalized
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacyC = try decoder.container(keyedBy: LegacyCodingKeys.self)
        themePreset = (try? c.decodeIfPresent(ThemePreset.self, forKey: .themePreset)) ?? .nordic
        appearanceMode = try c.decodeIfPresent(AppearanceMode.self, forKey: .appearanceMode) ?? .system
        density = try c.decodeIfPresent(DensityMode.self, forKey: .density) ?? .comfortable
        let decodedTextScale = try c.decodeIfPresent(Double.self, forKey: .textScale) ?? 1.0
        textScale = Self.clampTextScale(decodedTextScale)
        motionSpeed = try c.decodeIfPresent(MotionSpeed.self, forKey: .motionSpeed) ?? .snappy
        uiFontFamily = (try c.decodeIfPresent(String.self, forKey: .uiFontFamily) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        terminalFontFamily = (try c.decodeIfPresent(String.self, forKey: .terminalFontFamily) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        showHiddenFiles = try c.decodeIfPresent(Bool.self, forKey: .showHiddenFiles) ?? false
        let decodedSortDefaultsVersion = try c.decodeIfPresent(Int.self, forKey: .sortDefaultsVersion) ?? 1
        let decodedSortKey = try c.decodeIfPresent(SortKey.self, forKey: .defaultSortKey) ?? .dateAdded
        let decodedSortAscending = try c.decodeIfPresent(Bool.self, forKey: .defaultSortAscending) ?? decodedSortKey.defaultAscending
        let decodedGroupBy = try c.decodeIfPresent(GroupByKey.self, forKey: .defaultGroupBy) ?? .dateAdded
        let explicitFolderPlacement = try c.decodeIfPresent(FolderPlacement.self, forKey: .folderPlacement)
        let legacyFoldersOnTop = try legacyC.decodeIfPresent(Bool.self, forKey: .foldersOnTop)
        let decodedFolderPlacement: FolderPlacement =
            explicitFolderPlacement
            ?? (legacyFoldersOnTop.map { $0 ? .top : .mixed } ?? .mixed)

        if decodedSortDefaultsVersion < 2
            && decodedSortKey == .name
            && decodedSortAscending == true
            && decodedGroupBy == .none
        {
            defaultSortKey = .dateAdded
            defaultSortAscending = false
            defaultGroupBy = .dateAdded
            folderPlacement = (legacyFoldersOnTop == nil && decodedFolderPlacement == .top) ? .mixed : decodedFolderPlacement
        } else if decodedSortDefaultsVersion < Self.currentSortDefaultsVersion
            && decodedSortKey == .dateAdded
            && decodedSortAscending == false
            && decodedGroupBy == .date
        {
            defaultSortKey = decodedSortKey
            defaultSortAscending = decodedSortAscending
            defaultGroupBy = .dateAdded
            folderPlacement = decodedFolderPlacement
        } else {
            defaultSortKey = decodedSortKey
            defaultSortAscending = decodedSortAscending
            defaultGroupBy = decodedGroupBy
            folderPlacement = decodedFolderPlacement
        }
        sortDefaultsVersion = Self.currentSortDefaultsVersion
        rememberFolderSort = try c.decodeIfPresent(Bool.self, forKey: .rememberFolderSort) ?? true
        folderSortPreferences = try c.decodeIfPresent([String: FolderSortPreference].self, forKey: .folderSortPreferences) ?? [:]
        folderPreferenceLRUOrder = try c.decodeIfPresent([String].self, forKey: .folderPreferenceLRUOrder) ?? []
        showFileExtensions = try c.decodeIfPresent(Bool.self, forKey: .showFileExtensions) ?? true
        confirmDelete = try c.decodeIfPresent(Bool.self, forKey: .confirmDelete) ?? false
        promptAppUninstallCleanup = try c.decodeIfPresent(Bool.self, forKey: .promptAppUninstallCleanup) ?? true
        sameVolumeMove = try c.decodeIfPresent(Bool.self, forKey: .sameVolumeMove) ?? true
        openArchivesInline = try c.decodeIfPresent(Bool.self, forKey: .openArchivesInline) ?? true

        defaultConflictPolicy = try c.decodeIfPresent(ConflictPolicyOption.self, forKey: .defaultConflictPolicy) ?? .ask
        maxConcurrentTasks = max(1, min(6, try c.decodeIfPresent(Int.self, forKey: .maxConcurrentTasks) ?? 2))
        uploadBandwidthLimitKBps = max(0, try c.decodeIfPresent(Int.self, forKey: .uploadBandwidthLimitKBps) ?? 0)
        downloadBandwidthLimitKBps = max(0, try c.decodeIfPresent(Int.self, forKey: .downloadBandwidthLimitKBps) ?? 0)
        autoRetryMaxAttempts = max(0, min(10, try c.decodeIfPresent(Int.self, forKey: .autoRetryMaxAttempts) ?? 3))
        let decodedRetryBaseDelay = try c.decodeIfPresent(Double.self, forKey: .autoRetryBaseDelaySeconds) ?? 2.0
        autoRetryBaseDelaySeconds = min(60.0, max(0.5, decodedRetryBaseDelay.isFinite ? decodedRetryBaseDelay : 2.0))
        verifyTransferChecksums = try c.decodeIfPresent(Bool.self, forKey: .verifyTransferChecksums) ?? false
        customHiddenPatterns = try c.decodeIfPresent([String].self, forKey: .customHiddenPatterns) ?? []
        customTerminalApp = try c.decodeIfPresent(String.self, forKey: .customTerminalApp) ?? Self.defaultCustomTerminalApp
        terminalLaunchMode = try c.decodeIfPresent(TerminalLaunchMode.self, forKey: .terminalLaunchMode) ?? .embedded
        customTerminalCommand = try c.decodeIfPresent(String.self, forKey: .customTerminalCommand) ?? ""
        embeddedTerminalShell = try c.decodeIfPresent(String.self, forKey: .embeddedTerminalShell) ?? ""
        embeddedTerminalFollowFolder = try c.decodeIfPresent(Bool.self, forKey: .embeddedTerminalFollowFolder) ?? true
        let decodedTermFont = try c.decodeIfPresent(Double.self, forKey: .embeddedTerminalFontSize) ?? 12.0
        embeddedTerminalFontSize = min(20, max(10, decodedTermFont))
        embeddedTerminalAutocompleteEnabled = try c.decodeIfPresent(Bool.self, forKey: .embeddedTerminalAutocompleteEnabled) ?? true
        embeddedTerminalShowSuggestionPopup = try c.decodeIfPresent(Bool.self, forKey: .embeddedTerminalShowSuggestionPopup) ?? true
        embeddedTerminalImportShellHistory = try c.decodeIfPresent(Bool.self, forKey: .embeddedTerminalImportShellHistory) ?? true
        embeddedTerminalCursorBlink = try c.decodeIfPresent(Bool.self, forKey: .embeddedTerminalCursorBlink) ?? true
        showTailscaleInSidebar = try c.decodeIfPresent(Bool.self, forKey: .showTailscaleInSidebar) ?? true
        showSSHConfigHosts = try c.decodeIfPresent(Bool.self, forKey: .showSSHConfigHosts) ?? true
        sshPromptOnUnknownHostKey = try c.decodeIfPresent(Bool.self, forKey: .sshPromptOnUnknownHostKey) ?? false
        sshDefaultUsername = (try c.decodeIfPresent(String.self, forKey: .sshDefaultUsername) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        sshPreferredUsernames = try c.decodeIfPresent([String: String].self, forKey: .sshPreferredUsernames) ?? [:]
        customTailscaleCLIPath = (try c.decodeIfPresent(String.self, forKey: .customTailscaleCLIPath) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        tailscaleConnectionMode = try c.decodeIfPresent(TailscaleConnectionMode.self, forKey: .tailscaleConnectionMode) ?? .auto
        tailscaleEmbeddedEnabled = try c.decodeIfPresent(Bool.self, forKey: .tailscaleEmbeddedEnabled) ?? false
        tailscaleEmbeddedHostname = (try c.decodeIfPresent(String.self, forKey: .tailscaleEmbeddedHostname) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        tailscaleEmbeddedControlURL = (try c.decodeIfPresent(String.self, forKey: .tailscaleEmbeddedControlURL) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        tailscaleEmbeddedTags = (try c.decodeIfPresent(String.self, forKey: .tailscaleEmbeddedTags) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        tailscaleEmbeddedOutbound = try c.decodeIfPresent(Bool.self, forKey: .tailscaleEmbeddedOutbound) ?? true

        defaultViewMode = try c.decodeIfPresent(ViewMode.self, forKey: .defaultViewMode) ?? .list
        aboutMacLayoutMode = (try? c.decodeIfPresent(AboutMacLayoutMode.self, forKey: .aboutMacLayoutMode)) ?? .macPass
        let decodedIconScale = try c.decodeIfPresent(Int.self, forKey: .defaultIconScaleLevel) ?? 0
        defaultIconScaleLevel = max(-2, min(4, decodedIconScale))
        openHomeOnNewWindow = try c.decodeIfPresent(Bool.self, forKey: .openHomeOnNewWindow) ?? false
        openHomeOnNewTab = try c.decodeIfPresent(Bool.self, forKey: .openHomeOnNewTab) ?? false
        homeShowSmartRecents = try c.decodeIfPresent(Bool.self, forKey: .homeShowSmartRecents) ?? true
        homeShowDownloadsInbox = try c.decodeIfPresent(Bool.self, forKey: .homeShowDownloadsInbox) ?? true
        homeShowDiskSpace = try c.decodeIfPresent(Bool.self, forKey: .homeShowDiskSpace) ?? true
        homeShowPinnedFolder = try c.decodeIfPresent(Bool.self, forKey: .homeShowPinnedFolder) ?? true
        homePinnedFolderPath = (try c.decodeIfPresent(String.self, forKey: .homePinnedFolderPath) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        homeBackground = (try? c.decodeIfPresent(HomeBackgroundConfig.self, forKey: .homeBackground)) ?? HomeBackgroundConfig()
        colorfulSidebarIcons = try c.decodeIfPresent(Bool.self, forKey: .colorfulSidebarIcons) ?? false
        sidebarWidth = try c.decodeIfPresent(Double.self, forKey: .sidebarWidth) ?? Double(DesignTokens.sidebarDefaultWidth)
        sidebarCompactRail = try c.decodeIfPresent(Bool.self, forKey: .sidebarCompactRail) ?? false
        previewWidth = try c.decodeIfPresent(Double.self, forKey: .previewWidth) ?? Double(DesignTokens.previewDefaultWidth)
        previewCompactWidth = try c.decodeIfPresent(Bool.self, forKey: .previewCompactWidth) ?? false
        showSidebar = try c.decodeIfPresent(Bool.self, forKey: .showSidebar) ?? true
        showPreview = try c.decodeIfPresent(Bool.self, forKey: .showPreview) ?? true
        alwaysShowPaneHeaders = try c.decodeIfPresent(Bool.self, forKey: .alwaysShowPaneHeaders) ?? false
        let decodedBottomH = try c.decodeIfPresent(Double.self, forKey: .bottomAIPanelHeight) ?? 236
        bottomAIPanelHeight = min(540, max(172, decodedBottomH))
        bottomAIPanelMode = try c.decodeIfPresent(BottomAIPanelMode.self, forKey: .bottomAIPanelMode) ?? .inbox

        bookmarks = try c.decodeIfPresent([SavedBookmark].self, forKey: .bookmarks) ?? []
        bookmarkCollections = try c.decodeIfPresent([BookmarkCollection].self, forKey: .bookmarkCollections) ?? []
        directoryHotlist = try c.decodeIfPresent([DirectoryHotlistEntry].self, forKey: .directoryHotlist) ?? []
        bookmarksLayoutMode = (try? c.decodeIfPresent(BookmarkLayoutMode.self, forKey: .bookmarksLayoutMode)) ?? .grid
        bookmarksSortOrder = (try? c.decodeIfPresent(BookmarkSortOrder.self, forKey: .bookmarksSortOrder)) ?? .dateAdded
        enableGlobalBookmarkCapture = try c.decodeIfPresent(Bool.self, forKey: .enableGlobalBookmarkCapture) ?? false
        projectHubs = try c.decodeIfPresent([ProjectHub].self, forKey: .projectHubs) ?? []
        smartFolders = try c.decodeIfPresent([SmartFolder].self, forKey: .smartFolders) ?? []
        workspaces = try c.decodeIfPresent([SavedWorkspace].self, forKey: .workspaces) ?? []
        activeWorkspaceID = try c.decodeIfPresent(UUID.self, forKey: .activeWorkspaceID)
        tabGroups = try c.decodeIfPresent([SavedTabGroup].self, forKey: .tabGroups) ?? []
        recentLocations = try c.decodeIfPresent([String].self, forKey: .recentLocations) ?? []
        lastPanePaths = try c.decodeIfPresent([String].self, forKey: .lastPanePaths) ?? []
        savedServers = try c.decodeIfPresent([ServerConnectionConfig].self, forKey: .savedServers) ?? []
        shortcutPreset = (try? c.decodeIfPresent(ShortcutPreset.self, forKey: .shortcutPreset)) ?? .gotooDefault
        customShortcuts = try c.decodeIfPresent([String: KeyBinding].self, forKey: .customShortcuts) ?? [:]
        ai = try c.decodeIfPresent(AISettings.self, forKey: .ai) ?? AISettings()

        cloudAccounts = try c.decodeIfPresent([CloudDriveAccount].self, forKey: .cloudAccounts) ?? []
        locationColors = try c.decodeIfPresent([String: String].self, forKey: .locationColors) ?? [:]
        volumeSpaceDisplay = try c.decodeIfPresent(VolumeSpaceDisplayMode.self, forKey: .volumeSpaceDisplay) ?? .usageBar
        locationIndicationMode = try c.decodeIfPresent(LocationIndicationMode.self, forKey: .locationIndicationMode) ?? .outline
        showCloudLocations = try c.decodeIfPresent(Bool.self, forKey: .showCloudLocations) ?? true
        showVolumesSection = try c.decodeIfPresent(Bool.self, forKey: .showVolumesSection) ?? true
        showRemoteLocations = try c.decodeIfPresent(Bool.self, forKey: .showRemoteLocations) ?? true
        hiddenSidebarItemIDs = try c.decodeIfPresent([String].self, forKey: .hiddenSidebarItemIDs) ?? []
        showHiddenSidebarItems = try c.decodeIfPresent(Bool.self, forKey: .showHiddenSidebarItems) ?? false
        collapsedSidebarSectionIDs =
            try c.decodeIfPresent([String].self, forKey: .collapsedSidebarSectionIDs)
            ?? Self.defaultCollapsedSidebarSectionIDs
        sidebarFavoriteOrder = try c.decodeIfPresent([String].self, forKey: .sidebarFavoriteOrder) ?? []
        let decodedColumns = try c.decodeIfPresent([String].self, forKey: .visibleListColumns) ?? ["name", "size", "kind", "date"]
        visibleListColumns = decodedColumns.isEmpty ? ["name", "size", "kind", "date"] : decodedColumns
        let decodedColumnOrder = try c.decodeIfPresent([String].self, forKey: .listColumnOrder) ?? Self.defaultListColumnOrder
        listColumnOrder = Self.normalizeListColumnOrder(decodedColumnOrder)
        autoCloseListColumns = try c.decodeIfPresent(Bool.self, forKey: .autoCloseListColumns) ?? true
        autoFitNameColumnOnOpen = try c.decodeIfPresent(Bool.self, forKey: .autoFitNameColumnOnOpen) ?? false
        calculateAllFolderSizes = try c.decodeIfPresent(Bool.self, forKey: .calculateAllFolderSizes) ?? false
        automaticFolderSymbolsEnabled = try c.decodeIfPresent(Bool.self, forKey: .automaticFolderSymbolsEnabled) ?? true

        newFileTemplates = try c.decodeIfPresent([NewFileTemplate].self, forKey: .newFileTemplates) ?? NewFileTemplate.builtInDefaults
        customEditorApp = try c.decodeIfPresent(String.self, forKey: .customEditorApp) ?? ""
        fileTypeEditorRules = try c.decodeIfPresent([FileTypeEditorRule].self, forKey: .fileTypeEditorRules) ?? []
        diffToolPreset = (try c.decodeIfPresent(String.self, forKey: .diffToolPreset) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        customDiffToolCommand = (try c.decodeIfPresent(String.self, forKey: .customDiffToolCommand) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        quickLaunchItems = try c.decodeIfPresent([QuickLaunchItem].self, forKey: .quickLaunchItems) ?? []
        fileColoringEnabled = try c.decodeIfPresent(Bool.self, forKey: .fileColoringEnabled) ?? false
        fileColoringIgnoreSelected = try c.decodeIfPresent(Bool.self, forKey: .fileColoringIgnoreSelected) ?? true
        fileColorRules = try c.decodeIfPresent([FileColorRule].self, forKey: .fileColorRules) ?? FileColoringService.defaultPresetRules
        transferSkipRulesEnabled = try c.decodeIfPresent(Bool.self, forKey: .transferSkipRulesEnabled) ?? true
        transferSkipRules = try c.decodeIfPresent([TransferSkipRule].self, forKey: .transferSkipRules) ?? TransferSkipRuleEngine.defaultPresetRules
        preserveTransferTimestamps = try c.decodeIfPresent(Bool.self, forKey: .preserveTransferTimestamps) ?? true
        preserveTransferPermissions = try c.decodeIfPresent(Bool.self, forKey: .preserveTransferPermissions) ?? true
        defaultUploadFileMode = TransferMetadataPolicy.normalizeOctalMode(
            try c.decodeIfPresent(String.self, forKey: .defaultUploadFileMode)
        )
        defaultUploadFolderMode = TransferMetadataPolicy.normalizeOctalMode(
            try c.decodeIfPresent(String.self, forKey: .defaultUploadFolderMode)
        )
        autoInstallAppPackages = try c.decodeIfPresent(Bool.self, forKey: .autoInstallAppPackages) ?? false
        autoEjectAfterAppInstall = try c.decodeIfPresent(Bool.self, forKey: .autoEjectAfterAppInstall) ?? true
        autoStashNewItems = try c.decodeIfPresent(Bool.self, forKey: .autoStashNewItems) ?? true
        autoStashDirectories = try c.decodeIfPresent([String].self, forKey: .autoStashDirectories) ?? []
        let decodedHideSec = try c.decodeIfPresent(Int.self, forKey: .stashAutoHideSeconds) ?? 5
        stashAutoHideSeconds = max(0, min(60, decodedHideSec))
        let decodedExpireMin = try c.decodeIfPresent(Int.self, forKey: .stashAutoExpireMinutes) ?? 30
        stashAutoExpireMinutes = max(0, min(1440, decodedExpireMin))
        stashSmartClassifyScope = try c.decodeIfPresent(StashClassifyScope.self, forKey: .stashSmartClassifyScope) ?? .systemFolders
        hoverBarMenusEnabled = try c.decodeIfPresent(Bool.self, forKey: .hoverBarMenusEnabled) ?? true
        if let rawToolbarActionIDs = try c.decodeIfPresent([String].self, forKey: .toolbarActionIDs) {
            toolbarActionIDs = ToolbarActionID.normalize(rawIDs: rawToolbarActionIDs)
        } else {
            toolbarActionIDs = ToolbarActionID.defaultOrder
        }
        enableBackgroundAccessibilityAnnouncements = try c.decodeIfPresent(Bool.self, forKey: .enableBackgroundAccessibilityAnnouncements) ?? true
        pluginSystem = try c.decodeIfPresent(PluginSystemSettings.self, forKey: .pluginSystem) ?? PluginSystemSettings()
        notifications = try c.decodeIfPresent(NotificationSettings.self, forKey: .notifications) ?? NotificationSettings()
        hasCompletedPermissionOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedPermissionOnboarding) ?? false
        menuBarEnabled = try c.decodeIfPresent(Bool.self, forKey: .menuBarEnabled) ?? false
        let decodedMenuBarFolders = try c.decodeIfPresent([String].self, forKey: .menuBarQuickAccessFolders) ?? []
        menuBarQuickAccessFolders = Self.normalizeMenuBarQuickAccessFolders(decodedMenuBarFolders)
        let decodedMenuBarWorkspaces = try c.decodeIfPresent([UUID].self, forKey: .menuBarPinnedWorkspaceIDs) ?? []
        menuBarPinnedWorkspaceIDs = Self.normalizeMenuBarPinnedWorkspaceIDs(decodedMenuBarWorkspaces)
        if let decodedPinnedQuickActions = try c.decodeIfPresent([String].self, forKey: .pinnedQuickActionIDs) {
            pinnedQuickActionIDs = Self.normalizePinnedQuickActionIDs(decodedPinnedQuickActions)
        } else {
            pinnedQuickActionIDs = Self.defaultPinnedQuickActionIDs
        }
        let decodedHiddenContextMenuItems = try c.decodeIfPresent([String].self, forKey: .hiddenContextMenuItemIDs) ?? []
        hiddenContextMenuItemIDs = Self.normalizeHiddenContextMenuItemIDs(decodedHiddenContextMenuItems)
        let decodedContextMenuOrder = try c.decodeIfPresent([String].self, forKey: .contextMenuItemOrder) ?? []
        contextMenuItemOrder = Self.normalizeContextMenuItemOrder(decodedContextMenuOrder)
        profileSyncEnabled = try c.decodeIfPresent(Bool.self, forKey: .profileSyncEnabled) ?? false
        profileSyncFolderPath = (try c.decodeIfPresent(String.self, forKey: .profileSyncFolderPath) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let decodedFlatDepth = try c.decodeIfPresent(Int.self, forKey: .flatViewMaxDepth) ?? FlatViewOptions.defaultMaxDepth
        let decodedFlatItems = try c.decodeIfPresent(Int.self, forKey: .flatViewMaxItemCount) ?? FlatViewOptions.defaultMaxItemCount
        let clampedFlat = FlatViewOptions.clamped(maxDepth: decodedFlatDepth, maxItemCount: decodedFlatItems)
        flatViewMaxDepth = clampedFlat.maxDepth
        flatViewMaxItemCount = clampedFlat.maxItemCount
        peekSizingMode = try c.decodeIfPresent(PeekSizingMode.self, forKey: .peekSizingMode) ?? .fixed
        peekWindowFrame = try c.decodeIfPresent(SavedWindowFrame.self, forKey: .peekWindowFrame)
        spotlightIndexWorkspaces = try c.decodeIfPresent(Bool.self, forKey: .spotlightIndexWorkspaces) ?? true
        spotlightIndexProjectHubs = try c.decodeIfPresent(Bool.self, forKey: .spotlightIndexProjectHubs) ?? true
        spotlightIndexBookmarkCollections = try c.decodeIfPresent(Bool.self, forKey: .spotlightIndexBookmarkCollections) ?? true
        spotlightIndexSavedLinks = try c.decodeIfPresent(Bool.self, forKey: .spotlightIndexSavedLinks) ?? true
    }

    public static let maxRecentLocationsCount: Int = 50

    /// Creates or updates a per-extension editor rule for a single normalized extension.
    /// Removes the extension from any other rules so the newly pinned app takes precedence cleanly.
    @discardableResult
    public mutating func upsertFileTypeEditorRule(
        forExtension rawExtension: String,
        applicationPath rawPath: String
    ) -> FileTypeEditorRule? {
        let normalizedExt = FileTypeEditorRule.normalizeExtension(rawExtension)
        let trimmedPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedExt.isEmpty, !trimmedPath.isEmpty else { return nil }

        var updatedRuleID: UUID?
        var rebuilt: [FileTypeEditorRule] = []
        rebuilt.reserveCapacity(fileTypeEditorRules.count + 1)

        for var rule in fileTypeEditorRules {
            let normalizedList = FileTypeEditorRule.normalizeExtensions(rule.extensions)
            if normalizedList == [normalizedExt] {
                if updatedRuleID == nil {
                    rule.extensions = [normalizedExt]
                    rule.applicationPath = trimmedPath
                    rule.isEnabled = true
                    updatedRuleID = rule.id
                    rebuilt.append(rule)
                }
                continue
            }
            let remaining = normalizedList.filter { $0 != normalizedExt }
            if !remaining.isEmpty {
                rule.extensions = remaining
                rebuilt.append(rule)
            }
        }

        if let updatedRuleID, let matched = rebuilt.first(where: { $0.id == updatedRuleID }) {
            fileTypeEditorRules = rebuilt
            return matched
        }

        let created = FileTypeEditorRule(
            extensions: [normalizedExt],
            applicationPath: trimmedPath,
            isEnabled: true
        )
        rebuilt.append(created)
        fileTypeEditorRules = rebuilt
        return created
    }

    public mutating func recordRecent(path: String, maxCount: Int = UserSettings.maxRecentLocationsCount) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
        recentLocations.removeAll { $0 == standardized }
        recentLocations.insert(standardized, at: 0)
        let effectiveMax = max(1, maxCount)
        if recentLocations.count > effectiveMax {
            recentLocations = Array(recentLocations.prefix(effectiveMax))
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
        if autoStashDirectories.isEmpty
            || autoStashDirectories.map({
                URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path
            }) == [stdDefault]
        {
            autoStashDirectories = []
        }
    }

    public static func normalizeMenuBarQuickAccessFolders(_ rawPaths: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in rawPaths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let std = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath).standardizedFileURL.path
            if seen.insert(std).inserted {
                result.append(std)
                if result.count >= maxMenuBarQuickAccessFolders {
                    break
                }
            }
        }
        return result
    }

    public static func normalizeMenuBarPinnedWorkspaceIDs(_ rawIDs: [UUID]) -> [UUID] {
        var result: [UUID] = []
        var seen = Set<UUID>()
        for id in rawIDs {
            if seen.insert(id).inserted {
                result.append(id)
                if result.count >= maxMenuBarPinnedWorkspaces {
                    break
                }
            }
        }
        return result
    }

    public mutating func addMenuBarQuickAccessFolders(_ newPaths: [String]) {
        menuBarQuickAccessFolders = Self.normalizeMenuBarQuickAccessFolders(menuBarQuickAccessFolders + newPaths)
    }

    public mutating func removeMenuBarQuickAccessFolder(_ path: String) {
        let stdTarget = URL(fileURLWithPath: (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath)
            .standardizedFileURL.path
        menuBarQuickAccessFolders.removeAll { raw in
            URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path == stdTarget
        }
    }

    public mutating func moveMenuBarQuickAccessFolder(from sourceIndex: Int, to destinationIndex: Int) {
        guard menuBarQuickAccessFolders.indices.contains(sourceIndex),
            menuBarQuickAccessFolders.indices.contains(destinationIndex),
            sourceIndex != destinationIndex
        else { return }
        let moved = menuBarQuickAccessFolders.remove(at: sourceIndex)
        menuBarQuickAccessFolders.insert(moved, at: destinationIndex)
    }

    public mutating func setMenuBarWorkspacePinned(_ id: UUID, pinned: Bool) {
        if pinned {
            guard !menuBarPinnedWorkspaceIDs.contains(id) else { return }
            guard menuBarPinnedWorkspaceIDs.count < Self.maxMenuBarPinnedWorkspaces else { return }
            menuBarPinnedWorkspaceIDs.append(id)
        } else {
            menuBarPinnedWorkspaceIDs.removeAll { $0 == id }
        }
    }

    public mutating func addToolbarAction(_ action: ToolbarActionID, at index: Int? = nil) {
        toolbarActionIDs = ToolbarActionID.deduplicated(toolbarActionIDs)
        guard !toolbarActionIDs.contains(action) else { return }
        if let index, index >= 0, index <= toolbarActionIDs.count {
            toolbarActionIDs.insert(action, at: index)
        } else {
            toolbarActionIDs.append(action)
        }
    }

    public mutating func removeToolbarAction(_ action: ToolbarActionID) {
        toolbarActionIDs.removeAll { $0 == action }
    }

    public mutating func moveToolbarAction(from sourceIndex: Int, to destinationIndex: Int) {
        guard toolbarActionIDs.indices.contains(sourceIndex),
            toolbarActionIDs.indices.contains(destinationIndex),
            sourceIndex != destinationIndex
        else { return }
        let moved = toolbarActionIDs.remove(at: sourceIndex)
        toolbarActionIDs.insert(moved, at: destinationIndex)
    }

    public mutating func resetToolbarActionsToDefault() {
        toolbarActionIDs = ToolbarActionID.defaultOrder
    }

    public static func normalizePinnedQuickActionIDs(_ rawIDs: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in rawIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
                if result.count >= maxPinnedQuickActions {
                    break
                }
            }
        }
        return result
    }

    public static func normalizeHiddenContextMenuItemIDs(_ rawIDs: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in rawIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let item = ContextMenuItemID(rawValue: trimmed), item.isHideable else { continue }
            if seen.insert(item.rawValue).inserted {
                result.append(item.rawValue)
            }
        }
        return result
    }

    public static func normalizeContextMenuItemOrder(_ rawIDs: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in rawIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let item = ContextMenuItemID(rawValue: trimmed) else { continue }
            if seen.insert(item.rawValue).inserted {
                result.append(item.rawValue)
            }
        }
        return result
    }

    public mutating func pinQuickAction(_ id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !pinnedQuickActionIDs.contains(trimmed) else { return }
        guard pinnedQuickActionIDs.count < Self.maxPinnedQuickActions else { return }
        pinnedQuickActionIDs.append(trimmed)
    }

    public mutating func unpinQuickAction(_ id: String) {
        pinnedQuickActionIDs.removeAll { $0 == id }
    }

    public mutating func movePinnedQuickAction(from sourceIndex: Int, to destinationIndex: Int) {
        guard pinnedQuickActionIDs.indices.contains(sourceIndex),
            pinnedQuickActionIDs.indices.contains(destinationIndex),
            sourceIndex != destinationIndex
        else { return }
        let moved = pinnedQuickActionIDs.remove(at: sourceIndex)
        pinnedQuickActionIDs.insert(moved, at: destinationIndex)
    }

    public mutating func setContextMenuItem(_ id: ContextMenuItemID, hidden: Bool) {
        guard id.isHideable else {
            hiddenContextMenuItemIDs.removeAll { $0 == id.rawValue }
            return
        }
        if hidden {
            if !hiddenContextMenuItemIDs.contains(id.rawValue) {
                hiddenContextMenuItemIDs.append(id.rawValue)
            }
        } else {
            hiddenContextMenuItemIDs.removeAll { $0 == id.rawValue }
        }
    }

    public mutating func moveContextMenuItem(from sourceIndex: Int, to destinationIndex: Int) {
        var effective = QuickActionsCatalog.resolvedContextMenuOrder(savedOrder: contextMenuItemOrder)
        guard effective.indices.contains(sourceIndex),
            effective.indices.contains(destinationIndex),
            sourceIndex != destinationIndex
        else { return }
        let moved = effective.remove(at: sourceIndex)
        effective.insert(moved, at: destinationIndex)
        contextMenuItemOrder = effective.map(\.rawValue)
    }

    public mutating func resetQuickActionsAndContextMenuToDefaults() {
        pinnedQuickActionIDs = Self.defaultPinnedQuickActionIDs
        hiddenContextMenuItemIDs = []
        contextMenuItemOrder = []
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

    public func resolvedViewMode(for url: URL, fallback: ViewMode? = nil) -> ViewMode {
        if rememberFolderSort {
            let key = Self.sortLocationKey(for: url)
            if let saved = folderSortPreferences[key],
                let savedMode = saved.viewMode,
                saved.alwaysOpenInViewMode != false
            {
                return savedMode
            }
        }
        return fallback ?? defaultViewMode
    }

    public func resolvedIconScaleLevel(for url: URL) -> Int {
        if rememberFolderSort {
            let key = Self.sortLocationKey(for: url)
            if let level = folderSortPreferences[key]?.iconScaleLevel {
                return max(-2, min(4, level))
            }
        }
        return max(-2, min(4, defaultIconScaleLevel))
    }

    public func resolvedVisibleListColumns(for url: URL?) -> [String] {
        let base: [String]
        if rememberFolderSort,
            let url,
            let cols = folderSortPreferences[Self.sortLocationKey(for: url)]?.visibleListColumns,
            !cols.isEmpty
        {
            base = cols
        } else {
            base = visibleListColumns
        }
        if base.contains("name") {
            return base
        }
        return ["name"] + base
    }

    public func resolvedCalculateAllFolderSizes(for url: URL?) -> Bool {
        if rememberFolderSort,
            let url,
            let flag = folderSortPreferences[Self.sortLocationKey(for: url)]?.calculateAllFolderSizes
        {
            return flag
        }
        return calculateAllFolderSizes
    }

    public func hasCustomSortPreference(for url: URL) -> Bool {
        folderSortPreferences[Self.sortLocationKey(for: url)] != nil
    }

    public mutating func touchFolderPreferenceAccess(for url: URL) {
        let key = Self.sortLocationKey(for: url)
        guard folderSortPreferences[key] != nil else { return }
        folderPreferenceLRUOrder.removeAll { $0 == key }
        folderPreferenceLRUOrder.append(key)
    }

    public mutating func updateFolderPreference(for url: URL, maxCount: Int = 200, _ mutate: (inout FolderSortPreference) -> Void) {
        let key = Self.sortLocationKey(for: url)
        var pref = folderSortPreferences[key] ?? defaultSortPreference
        mutate(&pref)
        setFolderSortPreference(pref, for: url, maxCount: maxCount)
    }

    public mutating func setFolderSortPreference(_ pref: FolderSortPreference, for url: URL, maxCount: Int = 200) {
        guard maxCount > 0 else {
            folderSortPreferences.removeAll()
            folderPreferenceLRUOrder.removeAll()
            return
        }
        let key = Self.sortLocationKey(for: url)
        folderSortPreferences[key] = pref
        folderPreferenceLRUOrder.removeAll { $0 == key || folderSortPreferences[$0] == nil }
        folderPreferenceLRUOrder.append(key)

        if folderSortPreferences.count > maxCount {
            let overflow = folderSortPreferences.count - maxCount
            let tracked = Set(folderPreferenceLRUOrder)
            let untracked = folderSortPreferences.keys.filter { !tracked.contains($0) && $0 != key }.sorted()
            let orderedCandidates = untracked + folderPreferenceLRUOrder.filter { $0 != key }
            for staleKey in orderedCandidates.prefix(overflow) {
                folderSortPreferences.removeValue(forKey: staleKey)
            }
            folderPreferenceLRUOrder.removeAll { folderSortPreferences[$0] == nil }
        }
    }

    public mutating func clearFolderSortPreference(for url: URL) {
        let key = Self.sortLocationKey(for: url)
        folderSortPreferences.removeValue(forKey: key)
        folderPreferenceLRUOrder.removeAll { $0 == key }
    }

    public mutating func clearAllFolderPreferences() {
        folderSortPreferences.removeAll()
        folderPreferenceLRUOrder.removeAll()
    }

    public mutating func rememberSSHUsername(_ username: String, forHostKey key: String, maxCount: Int = 128) {
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty, !cleanKey.isEmpty else { return }
        sshPreferredUsernames[cleanKey] = cleanUser
        if sshPreferredUsernames.count > maxCount {
            let overflow = sshPreferredUsernames.count - maxCount
            for stale in sshPreferredUsernames.keys.sorted().prefix(overflow) where stale != cleanKey {
                sshPreferredUsernames.removeValue(forKey: stale)
            }
        }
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

public struct SettingsLoadResult: Sendable {
    public let settings: UserSettings
    public let didFailDecode: Bool
    public let backupURL: URL?
    public let errorDescription: String?

    public init(
        settings: UserSettings,
        didFailDecode: Bool = false,
        backupURL: URL? = nil,
        errorDescription: String? = nil
    ) {
        self.settings = settings
        self.didFailDecode = didFailDecode
        self.backupURL = backupURL
        self.errorDescription = errorDescription
    }
}

public struct SettingsImportReport: Sendable {
    public let settings: UserSettings
    public let strippedFields: [String]

    public init(settings: UserSettings, strippedFields: [String]) {
        self.settings = settings
        self.strippedFields = strippedFields
    }
}

public enum SettingsStore {
    internal static let isRunningUnitTests: Bool = {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil
            || env["XCTestBundlePath"] != nil
            || env["XCTestSessionIdentifier"] != nil
            || env["SWIFT_TESTING_ENABLED"] != nil
        {
            return true
        }
        let procName = ProcessInfo.processInfo.processName.lowercased()
        if procName == "xctest"
            || procName.contains("testing-helper")
            || procName.contains("swift-testing")
            || procName.hasSuffix("packagetests")
        {
            return true
        }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--testing-library")
            || args.contains(where: { $0.hasSuffix(".xctest") || $0.contains("swiftpm-testing-helper") })
        {
            return true
        }
        return NSClassFromString("XCTestCase") != nil
    }()

    public static var defaultDirectory: URL {
        if isRunningUnitTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("gotoo-xctest-support-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Gotoo", isDirectory: true)
    }

    public static var defaultFileURL: URL {
        defaultDirectory.appendingPathComponent("settings.json")
    }

    public static var defaultPluginsDirectory: URL {
        defaultDirectory.appendingPathComponent("Plugins", isDirectory: true)
    }

    public static var defaultPluginDataDirectory: URL {
        defaultDirectory.appendingPathComponent("PluginData", isDirectory: true)
    }

    public static func loadWithStatus(from url: URL = defaultFileURL, now: Date = Date()) -> SettingsLoadResult {
        guard let data = try? Data(contentsOf: url) else {
            return SettingsLoadResult(settings: UserSettings())
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let decoded = try decoder.decode(UserSettings.self, from: data)
            return SettingsLoadResult(settings: decoded)
        } catch {
            // 写入带时间戳的损坏配置备份，避免覆盖历史备份或丢失用户数据
            let backupURL = makeTimestampedBackupURL(for: url, now: now)
            var writtenBackupURL: URL?
            do {
                try data.write(to: backupURL, options: .atomic)
                writtenBackupURL = backupURL
            } catch {
                writtenBackupURL = nil
            }
            DiagnosticsService.logSettingsRecovery(
                errorDescription: error.localizedDescription,
                backupFileName: writtenBackupURL?.lastPathComponent
            )
            return SettingsLoadResult(
                settings: UserSettings(),
                didFailDecode: true,
                backupURL: writtenBackupURL,
                errorDescription: error.localizedDescription
            )
        }
    }

    public static func load(from url: URL = defaultFileURL) -> UserSettings {
        loadWithStatus(from: url).settings
    }

    private static func makeTimestampedBackupURL(for url: URL, now: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: now)
        let dir = url.deletingLastPathComponent()
        let baseName = url.lastPathComponent
        let primary = dir.appendingPathComponent("\(baseName).\(timestamp).bak")
        if !FileManager.default.fileExists(atPath: primary.path) {
            return primary
        }
        let suffix = String(UUID().uuidString.prefix(6)).lowercased()
        return dir.appendingPathComponent("\(baseName).\(timestamp)-\(suffix).bak")
    }

    private final class PendingAsyncWriteCoordinator: Sendable {
        private struct PendingWrite: Sendable {
            var url: URL
            var settings: UserSettings
        }

        private struct State: Sendable {
            var pendingByURL: [URL: PendingWrite] = [:]
            var scheduledKeys: Set<URL> = []
            var writeObserver: (@Sendable (URL) -> Void)?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func enqueue(_ settings: UserSettings, to url: URL) -> Bool {
            let key = url.standardizedFileURL
            return state.withLock { state in
                state.pendingByURL[key] = PendingWrite(url: url, settings: settings)
                return state.scheduledKeys.insert(key).inserted
            }
        }

        func takePending(forKey key: URL) -> (url: URL, settings: UserSettings)? {
            state.withLock { state in
                guard let pending = state.pendingByURL.removeValue(forKey: key) else {
                    state.scheduledKeys.remove(key)
                    return nil
                }
                return (pending.url, pending.settings)
            }
        }

        func discardPending(forKey key: URL) {
            state.withLock { state in
                state.pendingByURL.removeValue(forKey: key)
            }
        }

        func setWriteObserver(_ observer: (@Sendable (URL) -> Void)?) {
            state.withLock { state in
                state.writeObserver = observer
            }
        }

        func notifyWrite(url: URL) {
            let observer = state.withLock { $0.writeObserver }
            observer?(url)
        }
    }

    private static let ioQueue = DispatchQueue(label: "com.gotoo.settings.io", qos: .utility)
    private static let pendingAsyncWrites = PendingAsyncWriteCoordinator()

    @discardableResult
    public static func save(_ settings: UserSettings, to url: URL = defaultFileURL) -> Bool {
        let key = url.standardizedFileURL
        pendingAsyncWrites.discardPending(forKey: key)
        return ioQueue.sync {
            saveLocked(settings, to: url)
        }
    }

    public static func saveAsync(_ settings: UserSettings, to url: URL = defaultFileURL) {
        let key = url.standardizedFileURL
        if pendingAsyncWrites.enqueue(settings, to: url) {
            ioQueue.async {
                drainPendingAsyncWrite(forKey: key)
            }
        }
    }

    /// Waits for any previously enqueued async writes on the settings serial queue to finish.
    public static func flushPendingWrites() {
        ioQueue.sync {}
    }

    internal static func enqueueOnIOQueueForTesting(_ work: @escaping @Sendable () -> Void) {
        ioQueue.async(execute: work)
    }

    internal static func setWriteObserverForTesting(_ observer: (@Sendable (URL) -> Void)?) {
        pendingAsyncWrites.setWriteObserver(observer)
    }

    private static func drainPendingAsyncWrite(forKey key: URL) {
        while let pending = pendingAsyncWrites.takePending(forKey: key) {
            _ = saveLocked(pending.settings, to: pending.url)
        }
    }

    private static func saveLocked(_ settings: UserSettings, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(settings)
            try data.write(to: url, options: .atomic)
            pendingAsyncWrites.notifyWrite(url: url)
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
            return .failure(FileOpError.from(error, action: "导出配置"))
        }
    }

    private static func isBuiltInSafeDiffToolPreset(_ rawValue: String) -> Bool {
        guard let preset = DiffToolPreset(rawValue: rawValue) else { return false }
        return preset != .custom
    }

    public static func sanitizeImportedSettings(_ settings: UserSettings) -> UserSettings {
        var sanitized = settings
        sanitized.maxConcurrentTasks = max(1, min(6, sanitized.maxConcurrentTasks))
        sanitized.uploadBandwidthLimitKBps = max(0, sanitized.uploadBandwidthLimitKBps)
        sanitized.downloadBandwidthLimitKBps = max(0, sanitized.downloadBandwidthLimitKBps)
        sanitized.defaultUploadFileMode = TransferMetadataPolicy.normalizeOctalMode(sanitized.defaultUploadFileMode)
        sanitized.defaultUploadFolderMode = TransferMetadataPolicy.normalizeOctalMode(sanitized.defaultUploadFolderMode)
        sanitized.savedServers = sanitized.savedServers.map { server in
            var copy = server
            copy.uploadFileModeOverride = TransferMetadataPolicy.normalizeOctalMode(copy.uploadFileModeOverride)
            copy.uploadFolderModeOverride = TransferMetadataPolicy.normalizeOctalMode(copy.uploadFolderModeOverride)
            return copy
        }
        sanitized.autoRetryMaxAttempts = max(0, min(10, sanitized.autoRetryMaxAttempts))
        sanitized.autoRetryBaseDelaySeconds = min(
            60.0,
            max(0.5, sanitized.autoRetryBaseDelaySeconds.isFinite ? sanitized.autoRetryBaseDelaySeconds : 2.0)
        )
        sanitized.textScale = UserSettings.clampTextScale(sanitized.textScale)
        sanitized.uiFontFamily = sanitized.uiFontFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized.terminalFontFamily = sanitized.terminalFontFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized.tailscaleEmbeddedControlURL = sanitized.tailscaleEmbeddedControlURL.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized.ai.ollamaBaseURL = sanitized.ai.ollamaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized.ai.cloudBaseURL = sanitized.ai.cloudBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if sanitized.ai.privacyMode == .strictLocal && !PrivacyGuard.isLoopbackEndpoint(sanitized.ai.ollamaBaseURL) {
            sanitized.ai.ollamaBaseURL = AISettings.defaultOllamaBaseURL
        }
        sanitized.customTailscaleCLIPath = ""
        sanitized.customTerminalApp = UserSettings.defaultCustomTerminalApp
        if sanitized.terminalLaunchMode == .customCommand {
            sanitized.terminalLaunchMode = .embedded
        }
        sanitized.customTerminalCommand = ""
        let trimmedShell = sanitized.embeddedTerminalShell.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedShell.isEmpty {
            sanitized.embeddedTerminalShell = ""
        } else if TerminalService.isAllowlistedShellPath(trimmedShell) {
            sanitized.embeddedTerminalShell = URL(fileURLWithPath: trimmedShell).standardizedFileURL.path
        } else {
            sanitized.embeddedTerminalShell = ""
        }
        sanitized.quickLaunchItems = []
        sanitized.customEditorApp = ""
        sanitized.fileTypeEditorRules = []
        let trimmedDiffPreset = sanitized.diffToolPreset.trimmingCharacters(in: .whitespacesAndNewlines)
        sanitized.diffToolPreset = Self.isBuiltInSafeDiffToolPreset(trimmedDiffPreset) ? trimmedDiffPreset : ""
        sanitized.customDiffToolCommand = ""
        sanitized.pluginSystem.localDevPluginPaths = []
        sanitized.pluginSystem.approvedPermissionsByPluginID = [:]
        sanitized.pluginSystem.developerModeEnabled = false
        sanitized.pluginSystem.enableWebViewInspector = false
        sanitized.profileSyncEnabled = false
        sanitized.profileSyncFolderPath = ""
        for idx in sanitized.savedServers.indices {
            sanitized.savedServers[idx].allowInsecureTLS = false
        }
        return sanitized
    }

    public static func strippedImportDescriptions(for settings: UserSettings) -> [String] {
        var stripped: [String] = []
        if !settings.customTailscaleCLIPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            stripped.append("自定义 Tailscale CLI 路径")
        }
        let termApp = settings.customTerminalApp.trimmingCharacters(in: .whitespacesAndNewlines)
        if !termApp.isEmpty && termApp != UserSettings.defaultCustomTerminalApp {
            stripped.append("自定义外部终端应用")
        }
        if settings.terminalLaunchMode == .customCommand {
            stripped.append(
                GotooL10n.text(
                    "settings.import.stripped.terminalLaunchMode",
                    defaultValue: "Custom terminal launch mode"
                )
            )
        }
        if !settings.customTerminalCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            stripped.append(
                GotooL10n.text(
                    "settings.import.stripped.customTerminalCommand",
                    defaultValue: "Custom terminal command"
                )
            )
        }
        let embeddedShell = settings.embeddedTerminalShell.trimmingCharacters(in: .whitespacesAndNewlines)
        if !embeddedShell.isEmpty && !TerminalService.isAllowlistedShellPath(embeddedShell) {
            stripped.append(
                GotooL10n.text(
                    "settings.import.stripped.embeddedTerminalShell",
                    defaultValue: "Custom embedded terminal shell"
                )
            )
        }
        if !settings.quickLaunchItems.isEmpty {
            stripped.append(
                String(
                    format: GotooL10n.text(
                        "settings.import.stripped.quickLaunchItems",
                        defaultValue: "Quick Launch items (%d)"
                    ),
                    settings.quickLaunchItems.count
                )
            )
        }
        if !settings.customEditorApp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            stripped.append("自定义外部编辑器")
        }
        if !settings.fileTypeEditorRules.isEmpty {
            stripped.append(
                String(
                    format: GotooL10n.text(
                        "settings.import.stripped.fileTypeEditorRules",
                        defaultValue: "Per-extension editor rules (%d)"
                    ),
                    settings.fileTypeEditorRules.count
                )
            )
        }
        let diffPreset = settings.diffToolPreset.trimmingCharacters(in: .whitespacesAndNewlines)
        if !diffPreset.isEmpty && !Self.isBuiltInSafeDiffToolPreset(diffPreset) {
            stripped.append(
                GotooL10n.text(
                    "settings.import.stripped.diffToolPreset",
                    defaultValue: "Custom or unrecognized diff tool preset"
                )
            )
        }
        if !settings.customDiffToolCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            stripped.append(
                GotooL10n.text(
                    "settings.import.stripped.customDiffToolCommand",
                    defaultValue: "Custom diff tool command"
                )
            )
        }
        if !settings.pluginSystem.localDevPluginPaths.isEmpty {
            stripped.append("本地开发插件路径（\(settings.pluginSystem.localDevPluginPaths.count) 项）")
        }
        if !settings.pluginSystem.approvedPermissionsByPluginID.isEmpty {
            stripped.append(
                String(
                    format: GotooL10n.text(
                        "settings.import.stripped.pluginApprovedPermissions",
                        defaultValue: "Pre-approved plugin permissions (%d)"
                    ),
                    settings.pluginSystem.approvedPermissionsByPluginID.count
                )
            )
        }
        if settings.pluginSystem.developerModeEnabled {
            stripped.append(
                GotooL10n.text(
                    "settings.import.stripped.pluginDeveloperMode",
                    defaultValue: "Plugin developer mode"
                )
            )
        }
        if settings.pluginSystem.enableWebViewInspector {
            stripped.append(
                GotooL10n.text(
                    "settings.import.stripped.pluginWebViewInspector",
                    defaultValue: "Plugin WebView inspector"
                )
            )
        }
        let insecureTLSCount = settings.savedServers.filter(\.allowInsecureTLS).count
        if insecureTLSCount > 0 {
            stripped.append("远程服务器不安全 TLS 选项（\(insecureTLSCount) 项已关闭）")
        }
        let ollama = settings.ai.ollamaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if settings.ai.privacyMode == .strictLocal && !PrivacyGuard.isLoopbackEndpoint(ollama) {
            stripped.append("严格本地模式下的非回环 AI 端点")
        }
        return stripped
    }

    public static func sensitiveImportDescriptions(for settings: UserSettings) -> [String] {
        var warnings: [String] = []
        let ollama = settings.ai.ollamaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ollama.isEmpty && ollama != AISettings.defaultOllamaBaseURL {
            warnings.append("AI 本地/兼容端点：\(ollama)")
        }
        let cloud = settings.ai.cloudBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cloud.isEmpty && cloud != AISettings.defaultCloudBaseURL {
            warnings.append("AI 云端端点：\(cloud)")
        }
        let termCmd = settings.customTerminalCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if !termCmd.isEmpty {
            warnings.append("自定义终端命令：\(termCmd)")
        }
        let diffPreset = settings.diffToolPreset.trimmingCharacters(in: .whitespacesAndNewlines)
        if !diffPreset.isEmpty && !Self.isBuiltInSafeDiffToolPreset(diffPreset) {
            warnings.append(
                String(
                    format: GotooL10n.text(
                        "settings.import.sensitive.diffToolPreset",
                        defaultValue: "Custom or unrecognized diff tool preset: %@"
                    ),
                    diffPreset
                )
            )
        }
        let diffCmd = settings.customDiffToolCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if !diffCmd.isEmpty {
            warnings.append(
                String(
                    format: GotooL10n.text(
                        "settings.import.sensitive.customDiffToolCommand",
                        defaultValue: "Custom diff tool command: %@"
                    ),
                    diffCmd
                )
            )
        }
        let shell = settings.embeddedTerminalShell.trimmingCharacters(in: .whitespacesAndNewlines)
        if !shell.isEmpty {
            warnings.append("内置终端 Shell：\(shell)")
        }
        if !settings.quickLaunchItems.isEmpty {
            let itemSummaries = settings.quickLaunchItems.map { item -> String in
                let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = name.isEmpty ? item.kind.rawValue : name
                let target = item.target.trimmingCharacters(in: .whitespacesAndNewlines)
                let args = item.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = args.isEmpty ? target : "\(target) \(args)"
                return "\(title) [\(item.kind.rawValue): \(detail)]"
            }.joined(separator: "; ")
            warnings.append(
                String(
                    format: GotooL10n.text(
                        "settings.import.sensitive.quickLaunchItems",
                        defaultValue: "Quick Launch items (%d): %@"
                    ),
                    settings.quickLaunchItems.count,
                    itemSummaries
                )
            )
        }
        let tsControlURL = settings.tailscaleEmbeddedControlURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tsControlURL.isEmpty {
            warnings.append("Tailscale 自定义控制服务器：\(tsControlURL)")
        }
        if settings.tailscaleEmbeddedEnabled {
            warnings.append("启用内置 Tailscale 服务")
        }
        let customCloudURLs = settings.cloudAccounts.compactMap { account -> String? in
            let url = (account.customBaseURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else { return nil }
            let label = account.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            return label.isEmpty ? url : "\(label)（\(url)）"
        }
        if !customCloudURLs.isEmpty {
            let preview = customCloudURLs.prefix(3).joined(separator: "、")
            let suffix = customCloudURLs.count > 3 ? " 等 \(customCloudURLs.count) 项" : ""
            warnings.append("云盘自定义端点（\(customCloudURLs.count) 项）：\(preview)\(suffix)")
        }
        if !settings.savedServers.isEmpty {
            let prioritizedServers = settings.savedServers.sorted { lhs, rhs in
                let lhsSensitive =
                    !(lhs.proxyJump ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !(lhs.sshIdentityFile ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let rhsSensitive =
                    !(rhs.proxyJump ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !(rhs.sshIdentityFile ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                return lhsSensitive && !rhsSensitive
            }
            let serverDescriptions = prioritizedServers.prefix(3).map { server -> String in
                let trimmedName = server.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = trimmedName.isEmpty ? server.displayURL : trimmedName
                var details: [String] = []
                let jump = (server.proxyJump ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !jump.isEmpty {
                    details.append("proxyJump: \(jump)")
                }
                let identity = (server.sshIdentityFile ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !identity.isEmpty {
                    details.append("sshIdentityFile: \(identity)")
                }
                if details.isEmpty {
                    return "\(title)（\(server.host)）"
                }
                return "\(title)（\(server.host)，\(details.joined(separator: "，"))）"
            }
            let suffix = settings.savedServers.count > 3 ? " 等 \(settings.savedServers.count) 项" : ""
            warnings.append("远程服务器配置（\(settings.savedServers.count) 项）：\(serverDescriptions.joined(separator: "、"))\(suffix)")
        }
        let pluginRegistry = settings.pluginSystem.registryURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pluginRegistry.isEmpty && pluginRegistry != PluginSystemSettings.defaultRegistryURL {
            warnings.append("自定义插件仓库地址：\(pluginRegistry)")
        }
        if !settings.pluginSystem.approvedPermissionsByPluginID.isEmpty {
            let pluginIDs = settings.pluginSystem.approvedPermissionsByPluginID.keys.sorted()
            let preview = pluginIDs.prefix(3).joined(separator: ", ")
            let suffix =
                pluginIDs.count > 3
                ? String(
                    format: GotooL10n.text(
                        "settings.import.sensitive.moreCountSuffix",
                        defaultValue: " (+%d more)"
                    ),
                    pluginIDs.count - 3
                )
                : ""
            warnings.append(
                String(
                    format: GotooL10n.text(
                        "settings.import.sensitive.pluginApprovedPermissions",
                        defaultValue: "Pre-approved plugin permissions (%d): %@%@"
                    ),
                    pluginIDs.count,
                    preview,
                    suffix
                )
            )
        }
        if settings.pluginSystem.developerModeEnabled {
            warnings.append(
                GotooL10n.text(
                    "settings.import.sensitive.pluginDeveloperMode",
                    defaultValue: "Plugin developer mode enabled"
                )
            )
        }
        if settings.pluginSystem.enableWebViewInspector {
            warnings.append(
                GotooL10n.text(
                    "settings.import.sensitive.pluginWebViewInspector",
                    defaultValue: "Plugin WebView inspector enabled"
                )
            )
        }
        if !settings.ai.customAICommands.isEmpty {
            warnings.append(contentsOf: sensitiveImportDescriptions(for: settings.ai.customAICommands))
        }
        return warnings
    }

    public static func sensitiveImportDescriptions(for customAICommands: [CustomAICommand]) -> [String] {
        guard !customAICommands.isEmpty else { return [] }
        let summaries = customAICommands.map { command -> String in
            let title = command.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = title.isEmpty ? "Untitled" : title
            let prompt = command.promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            var overrides: [String] = []
            if let provider = command.preferredProvider {
                overrides.append(provider.rawValue)
            }
            if let model = command.preferredModel?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
                overrides.append(model)
            }
            let overrideSuffix = overrides.isEmpty ? "" : " [\(overrides.joined(separator: "/"))]"
            return "\(displayTitle)\(overrideSuffix): \(prompt)"
        }.joined(separator: "; ")
        return [
            String(
                format: GotooL10n.text(
                    "settings.import.sensitive.customAICommands",
                    defaultValue: "Custom AI Commands (%d): %@"
                ),
                customAICommands.count,
                summaries
            )
        ]
    }

    public static func exportCustomAICommandsJSON(_ commands: [CustomAICommand], to url: URL) -> Result<Void, FileOpError> {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(commands)
            try data.write(to: url, options: .atomic)
            return .success(())
        } catch {
            return .failure(
                FileOpError.from(
                    error,
                    action: GotooL10n.text("settings.customAICommands.exportAction", defaultValue: "Export Custom AI Commands")
                )
            )
        }
    }

    public static func importCustomAICommandsJSON(from url: URL) -> Result<[CustomAICommand], FileOpError> {
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode([CustomAICommand].self, from: data)
            let valid = decoded.filter { !$0.title.isEmpty && !$0.promptTemplate.isEmpty }
            return .success(valid)
        } catch {
            return .failure(
                FileOpError.from(
                    error,
                    action: GotooL10n.text("settings.customAICommands.importAction", defaultValue: "Import Custom AI Commands")
                )
            )
        }
    }

    public static func importJSONWithReport(from url: URL) -> Result<SettingsImportReport, FileOpError> {
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(UserSettings.self, from: data)
            let stripped = strippedImportDescriptions(for: decoded)
            return .success(SettingsImportReport(settings: sanitizeImportedSettings(decoded), strippedFields: stripped))
        } catch {
            return .failure(FileOpError.from(error, action: "导入配置"))
        }
    }

    public static func importJSON(from url: URL) -> Result<UserSettings, FileOpError> {
        importJSONWithReport(from: url).map(\.settings)
    }
}
