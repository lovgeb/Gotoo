import Darwin
import Foundation
import GotooAI

/// 插件可挂载的宿主界面与能力槽位。
public enum PluginSlot: String, CaseIterable, Codable, Hashable, Sendable {
    case rightPanelTab = "slot.rightPanel.tab"
    case previewBackground = "slot.preview.background"
    case companionAdaptive = "slot.companion.adaptive"
    case sidebarFooter = "slot.sidebar.footer"
    case commandPaletteActions = "slot.commandPalette.actions"
    case mcpTools = "slot.mcp.tools"
}

/// 插件形态分类。
public enum PluginKind: String, CaseIterable, Codable, Hashable, Sendable {
    case visualPack = "visual-pack"
    case widget = "widget"
    case mcp = "mcp"
}

/// 插件声明式权限标识。
public enum PluginPermission: String, CaseIterable, Codable, Hashable, Sendable {
    case themeRead = "theme.read"
    case workspaceReadMetadata = "workspace.read.metadata"
    case workspaceChooseFolder = "workspace.chooseFolder"
    case workspaceSaveFile = "workspace.saveFile"
    case storageLocal = "storage.local"
    case clipboardWrite = "clipboard.write"
    case uiStatus = "ui.status"
    case remindersSchedule = "reminders.schedule"
    case aiChat = "ai.chat"
    case mcpInvoke = "mcp.invoke"
    case networkOutbound = "network.outbound"
    case systemPackagesRead = "system.packages.read"
    case systemLocalhostRead = "system.localhost.read"
    case systemLocalhostStop = "system.localhost.stop"
    case agentsConfigRead = "agents.config.read"
    case agentsConfigWrite = "agents.config.write"
    case agentsLaunch = "agents.launch"

    public var displayTitle: String {
        switch self {
        case .themeRead:
            return GotooL10n.text("plugin.permission.themeRead", defaultValue: "Read theme appearance")
        case .workspaceReadMetadata:
            return GotooL10n.text("plugin.permission.workspaceReadMetadata", defaultValue: "Read active directory and selection metadata")
        case .workspaceChooseFolder:
            return GotooL10n.text("plugin.permission.workspaceChooseFolder", defaultValue: "Choose save folder")
        case .workspaceSaveFile:
            return GotooL10n.text("plugin.permission.workspaceSaveFile", defaultValue: "Save documents to selected folder")
        case .storageLocal:
            return GotooL10n.text("plugin.permission.storageLocal", defaultValue: "Local persistent storage")
        case .clipboardWrite:
            return GotooL10n.text("plugin.permission.clipboardWrite", defaultValue: "Write to clipboard")
        case .uiStatus:
            return GotooL10n.text("plugin.permission.uiStatus", defaultValue: "Show status bar messages")
        case .remindersSchedule:
            return GotooL10n.text("plugin.permission.remindersSchedule", defaultValue: "Send reminder notifications")
        case .aiChat:
            return GotooL10n.text("plugin.permission.aiChat", defaultValue: "Invoke local AI chat")
        case .mcpInvoke:
            return GotooL10n.text("plugin.permission.mcpInvoke", defaultValue: "Invoke MCP tools")
        case .networkOutbound:
            return GotooL10n.text("plugin.permission.networkOutbound", defaultValue: "Access external network")
        case .systemPackagesRead:
            return GotooL10n.text("plugin.permission.systemPackagesRead", defaultValue: "Inspect installed CLI packages and caches")
        case .systemLocalhostRead:
            return GotooL10n.text("plugin.permission.systemLocalhostRead", defaultValue: "Inspect active localhost servers")
        case .systemLocalhostStop:
            return GotooL10n.text("plugin.permission.systemLocalhostStop", defaultValue: "Stop user-owned localhost dev servers")
        case .agentsConfigRead:
            return GotooL10n.text("plugin.permission.agentsConfigRead", defaultValue: "Inspect AI agent and MCP configurations")
        case .agentsConfigWrite:
            return GotooL10n.text("plugin.permission.agentsConfigWrite", defaultValue: "Modify AI agent and MCP configurations")
        case .agentsLaunch:
            return GotooL10n.text("plugin.permission.agentsLaunch", defaultValue: "Launch AI coding agents in terminal")
        }
    }

    public var isSensitive: Bool {
        switch self {
        case .networkOutbound,
            .workspaceSaveFile,
            .workspaceReadMetadata,
            .systemPackagesRead,
            .systemLocalhostRead,
            .systemLocalhostStop,
            .agentsConfigRead,
            .agentsConfigWrite,
            .agentsLaunch:
            return true
        case .themeRead, .workspaceChooseFolder, .storageLocal, .clipboardWrite, .uiStatus, .remindersSchedule, .aiChat, .mcpInvoke:
            return false
        }
    }
}

/// 插件设置项默认值的轻量 JSON 值封装。
public enum PluginJSONValue: Codable, Hashable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let numVal = try? container.decode(Double.self) {
            self = .number(numVal)
        } else if let strVal = try? container.decode(String.self) {
            self = .string(strVal)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value in plugin setting default.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let val):
            try container.encode(val)
        case .number(let val):
            try container.encode(val)
        case .bool(let val):
            try container.encode(val)
        case .null:
            try container.encodeNil()
        }
    }
}

/// 插件作者信息。
public struct PluginAuthor: Codable, Hashable, Sendable {
    public let name: String
    public let url: String?

    public init(name: String, url: String? = nil) {
        self.name = name
        self.url = url
    }
}

/// WKWebView 沙盒微件入口配置。
public struct PluginWidgetConfig: Codable, Hashable, Sendable {
    public let entry: String
    public let tabTitle: String?
    public let symbolName: String?
    public let preferredMinWidth: Double?

    public init(
        entry: String,
        tabTitle: String? = nil,
        symbolName: String? = nil,
        preferredMinWidth: Double? = nil
    ) {
        self.entry = entry
        self.tabTitle = tabTitle
        self.symbolName = symbolName
        self.preferredMinWidth = preferredMinWidth
    }
}

/// 插件声明的文件后缀关联配置（如 `.calc.md` 点选自动在右栏插件打开）。
public struct PluginFileAssociation: Codable, Hashable, Sendable {
    public let suffixes: [String]
    public let autoOpenOnSelect: Bool
    public let displayName: String?

    public init(
        suffixes: [String],
        autoOpenOnSelect: Bool = true,
        displayName: String? = nil
    ) {
        self.suffixes = Self.normalizeSuffixes(suffixes)
        self.autoOpenOnSelect = autoOpenOnSelect
        self.displayName = displayName
    }

    private enum CodingKeys: String, CodingKey {
        case suffixes
        case autoOpenOnSelect
        case displayName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawSuffixes = try container.decode([String].self, forKey: .suffixes)
        suffixes = Self.normalizeSuffixes(rawSuffixes)
        autoOpenOnSelect = try container.decodeIfPresent(Bool.self, forKey: .autoOpenOnSelect) ?? true
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
    }

    private static func normalizeSuffixes(_ rawSuffixes: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(rawSuffixes.count)
        for raw in rawSuffixes {
            let lowered = raw.lowercased()
            if seen.insert(lowered).inserted {
                result.append(lowered)
            }
        }
        return result
    }

    public static func isValidSuffix(_ suffix: String) -> Bool {
        guard suffix.hasPrefix("."), suffix.count >= 2 else { return false }
        if suffix.hasSuffix(".")
            || suffix.contains("/")
            || suffix.contains("\\")
            || suffix.contains("..")
            || suffix.contains("\0")
            || suffix.rangeOfCharacter(from: .whitespacesAndNewlines) != nil
        {
            return false
        }
        for scalar in suffix.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7F {
            return false
        }
        return true
    }

    public func matchedSuffix(forFileName fileName: String) -> String? {
        let lowerName = fileName.lowercased()
        guard !lowerName.isEmpty else { return nil }
        var bestMatch: String?
        for rawSuffix in suffixes {
            let suffix = rawSuffix.lowercased()
            guard Self.isValidSuffix(suffix) else { continue }
            if lowerName.hasSuffix(suffix) {
                if let current = bestMatch {
                    if suffix.count > current.count {
                        bestMatch = suffix
                    }
                } else {
                    bestMatch = suffix
                }
            }
        }
        return bestMatch
    }
}

/// 插件可配置项声明。
public struct PluginSettingDefinition: Codable, Hashable, Sendable {
    public let key: String
    public let type: String
    public let title: String
    public let description: String?
    public let defaultValue: PluginJSONValue?
    public let options: [String]?
    public let min: Double?
    public let max: Double?

    public init(
        key: String,
        type: String,
        title: String,
        description: String? = nil,
        defaultValue: PluginJSONValue? = nil,
        options: [String]? = nil,
        min: Double? = nil,
        max: Double? = nil
    ) {
        self.key = key
        self.type = type
        self.title = title
        self.description = description
        self.defaultValue = defaultValue
        self.options = options
        self.min = min
        self.max = max
    }

    private enum CodingKeys: String, CodingKey {
        case key
        case type
        case title
        case description
        case defaultValue = "default"
        case options
        case min
        case max
    }
}

/// 插件微件单语言本地化覆盖。
public struct PluginWidgetLocalization: Codable, Hashable, Sendable {
    public let tabTitle: String?

    public init(tabTitle: String? = nil) {
        self.tabTitle = tabTitle
    }
}

/// 插件设置项单语言本地化覆盖。
public struct PluginSettingLocalization: Codable, Hashable, Sendable {
    public let title: String?
    public let description: String?

    public init(title: String? = nil, description: String? = nil) {
        self.title = title
        self.description = description
    }
}

/// 插件清单单语言本地化映射（可选，向后兼容 `schemaVersion: 1`）。
public struct PluginManifestLocalization: Codable, Hashable, Sendable {
    public let name: String?
    public let description: String?
    public let tabTitle: String?
    public let widget: PluginWidgetLocalization?
    public let fileAssociations: [String: String]?
    public let settingsSchema: [String: PluginSettingLocalization]?

    public init(
        name: String? = nil,
        description: String? = nil,
        tabTitle: String? = nil,
        widget: PluginWidgetLocalization? = nil,
        fileAssociations: [String: String]? = nil,
        settingsSchema: [String: PluginSettingLocalization]? = nil
    ) {
        self.name = name
        self.description = description
        self.tabTitle = tabTitle
        self.widget = widget
        self.fileAssociations = fileAssociations
        self.settingsSchema = settingsSchema
    }

    public var resolvedTabTitle: String? {
        if let widgetTitle = widget?.tabTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !widgetTitle.isEmpty {
            return widgetTitle
        }
        if let flatTitle = tabTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !flatTitle.isEmpty {
            return flatTitle
        }
        return nil
    }
}

/// 插件清单校验与安装/卸载错误。
public enum PluginValidationError: Error, LocalizedError, Equatable, Sendable {
    case manifestNotFound(String)
    case manifestDecodeFailed(String)
    case unsupportedSchemaVersion(Int)
    case invalidPluginID(String)
    case reservedPluginID(String)
    case pluginAlreadyInstalled(String)
    case missingRequiredField(String)
    case invalidSlotConfiguration(String)
    case unsafeRelativePath(String)
    case missingReferencedFile(String)
    case checksumMismatch(expected: String, actual: String)
    case unsafeArchive(String)
    case symlinkEscape(String)
    case unsupportedPackageFormat(String)
    case installFailed(String)
    case uninstallNotAllowed(String)
    case pluginNotFound(String)
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .manifestNotFound(let detail):
            return String(
                format: GotooL10n.text("plugin.validation.manifestNotFound", defaultValue: "Plugin manifest.json not found: %@"),
                detail
            )
        case .manifestDecodeFailed(let detail):
            return String(
                format: GotooL10n.text("plugin.validation.manifestDecodeFailed", defaultValue: "Failed to parse plugin manifest JSON: %@"),
                detail
            )
        case .unsupportedSchemaVersion(let version):
            return String(
                format: GotooL10n.text(
                    "plugin.validation.unsupportedSchemaVersion",
                    defaultValue: "Unsupported plugin schemaVersion: %lld (only 1 is supported)"
                ),
                Int64(version)
            )
        case .invalidPluginID(let id):
            return String(
                format: GotooL10n.text(
                    "plugin.validation.invalidPluginID",
                    defaultValue: "Invalid plugin ID \"%@\" (must use reverse-DNS format such as com.example.plugin)"
                ),
                id
            )
        case .reservedPluginID(let id):
            return String(
                format: GotooL10n.text(
                    "plugin.validation.reservedPluginID",
                    defaultValue: "Plugin ID \"%@\" is reserved for built-in or official Gotoo plugins"
                ),
                id
            )
        case .pluginAlreadyInstalled(let id):
            return String(
                format: GotooL10n.text(
                    "plugin.validation.pluginAlreadyInstalled",
                    defaultValue: "Plugin \"%@\" is already installed; explicit confirmation is required to replace it"
                ),
                id
            )
        case .missingRequiredField(let field):
            return String(
                format: GotooL10n.text("plugin.validation.missingRequiredField", defaultValue: "Plugin manifest is missing required field: %@"),
                field
            )
        case .invalidSlotConfiguration(let detail):
            return String(
                format: GotooL10n.text("plugin.validation.invalidSlotConfiguration", defaultValue: "Invalid plugin slot configuration: %@"),
                detail
            )
        case .unsafeRelativePath(let path):
            return String(
                format: GotooL10n.text("plugin.validation.unsafeRelativePath", defaultValue: "Rejected unsafe plugin relative path: %@"),
                path
            )
        case .missingReferencedFile(let path):
            return String(
                format: GotooL10n.text("plugin.validation.missingReferencedFile", defaultValue: "File referenced by plugin manifest does not exist: %@"),
                path
            )
        case .checksumMismatch(let expected, let actual):
            return String(
                format: GotooL10n.text(
                    "plugin.validation.checksumMismatch",
                    defaultValue: "Plugin package SHA-256 verification failed (expected %@, got %@)"
                ),
                expected,
                actual
            )
        case .unsafeArchive(let detail):
            return String(
                format: GotooL10n.text("plugin.validation.unsafeArchive", defaultValue: "Rejected unsafe plugin archive: %@"),
                detail
            )
        case .symlinkEscape(let detail):
            return String(
                format: GotooL10n.text("plugin.validation.symlinkEscape", defaultValue: "Detected out-of-bounds or broken symlink: %@"),
                detail
            )
        case .unsupportedPackageFormat(let detail):
            return String(
                format: GotooL10n.text("plugin.validation.unsupportedPackageFormat", defaultValue: "Unsupported plugin package format: %@"),
                detail
            )
        case .installFailed(let detail):
            return String(
                format: GotooL10n.text("plugin.validation.installFailed", defaultValue: "Plugin installation failed: %@"),
                detail
            )
        case .uninstallNotAllowed(let detail):
            return String(
                format: GotooL10n.text("plugin.validation.uninstallNotAllowed", defaultValue: "Cannot uninstall plugin: %@"),
                detail
            )
        case .pluginNotFound(let id):
            return String(
                format: GotooL10n.text("plugin.validation.pluginNotFound", defaultValue: "Plugin not found: %@"),
                id
            )
        case .ioError(let detail):
            return String(
                format: GotooL10n.text("plugin.validation.ioError", defaultValue: "Plugin I/O error: %@"),
                detail
            )
        }
    }
}

/// 插件 `manifest.json` 强类型模型与安全校验器。
public struct PluginManifest: Codable, Hashable, Sendable {
    public static let supportedSchemaVersion = 1
    public static let maxManifestByteSize = 1_048_576
    public static let defaultSymbolName = "puzzlepiece.extension"
    public static let reservedNamespacePrefix = "com.gotoo."

    public let schemaVersion: Int
    public let id: String
    public let name: String
    public let version: String
    public let minGotooVersion: String?
    public let author: PluginAuthor?
    public let description: String?
    public let icon: String?
    public let symbolName: String?
    public let kind: [PluginKind]
    public let slots: [PluginSlot]
    public let widget: PluginWidgetConfig?
    public let permissions: [PluginPermission]
    public let settingsSchema: [PluginSettingDefinition]
    public let fileAssociations: [PluginFileAssociation]
    public let localizations: [String: PluginManifestLocalization]

    public init(
        schemaVersion: Int = PluginManifest.supportedSchemaVersion,
        id: String,
        name: String,
        version: String,
        minGotooVersion: String? = nil,
        author: PluginAuthor? = nil,
        description: String? = nil,
        icon: String? = nil,
        symbolName: String? = nil,
        kind: [PluginKind],
        slots: [PluginSlot],
        widget: PluginWidgetConfig? = nil,
        permissions: [PluginPermission] = [],
        settingsSchema: [PluginSettingDefinition] = [],
        fileAssociations: [PluginFileAssociation] = [],
        localizations: [String: PluginManifestLocalization] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.version = version
        self.minGotooVersion = minGotooVersion
        self.author = author
        self.description = description
        self.icon = icon
        self.symbolName = symbolName
        self.kind = kind
        self.slots = slots
        self.widget = widget
        self.permissions = permissions
        self.settingsSchema = settingsSchema
        self.fileAssociations = fileAssociations
        self.localizations = localizations
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case name
        case version
        case minGotooVersion
        case author
        case description
        case icon
        case symbolName
        case kind
        case slots
        case widget
        case permissions
        case settingsSchema
        case fileAssociations
        case localizations
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decode(String.self, forKey: .version)
        minGotooVersion = try c.decodeIfPresent(String.self, forKey: .minGotooVersion)
        author = try c.decodeIfPresent(PluginAuthor.self, forKey: .author)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        symbolName = try c.decodeIfPresent(String.self, forKey: .symbolName)
        kind = try c.decode([PluginKind].self, forKey: .kind)
        slots = try c.decode([PluginSlot].self, forKey: .slots)
        widget = try c.decodeIfPresent(PluginWidgetConfig.self, forKey: .widget)
        permissions = try c.decodeIfPresent([PluginPermission].self, forKey: .permissions) ?? []
        settingsSchema = try c.decodeIfPresent([PluginSettingDefinition].self, forKey: .settingsSchema) ?? []
        fileAssociations = try c.decodeIfPresent([PluginFileAssociation].self, forKey: .fileAssociations) ?? []
        localizations = try c.decodeIfPresent([String: PluginManifestLocalization].self, forKey: .localizations) ?? [:]
    }

    public func hasPermission(_ permission: PluginPermission) -> Bool {
        permissions.contains(permission)
    }

    public var hasRightPanelTab: Bool {
        slots.contains(.rightPanelTab)
    }

    public func localization(for localeIdentifier: String = GotooL10n.currentLocaleIdentifier) -> PluginManifestLocalization? {
        guard !localizations.isEmpty else { return nil }
        if let exact = localizations[localeIdentifier] {
            return exact
        }
        let normalized = GotooL10n.normalizeLocaleIdentifier(localeIdentifier)
        if let matched = localizations[normalized] {
            return matched
        }
        let loweredTarget = normalized.lowercased()
        if let caseInsensitive = localizations.first(where: { $0.key.lowercased() == loweredTarget })?.value {
            return caseInsensitive
        }
        if let baseLang = loweredTarget.split(separator: "-").first {
            let prefix = String(baseLang)
            if let prefixMatch = localizations.first(where: {
                let lowered = $0.key.lowercased()
                return lowered == prefix || lowered.hasPrefix(prefix + "-")
            })?.value {
                return prefixMatch
            }
        }
        return nil
    }

    public func localizedName(for localeIdentifier: String = GotooL10n.currentLocaleIdentifier) -> String {
        if let localized = localization(for: localeIdentifier)?.name?.trimmingCharacters(in: .whitespacesAndNewlines),
            !localized.isEmpty
        {
            return localized
        }
        return name
    }

    public func localizedDescription(for localeIdentifier: String = GotooL10n.currentLocaleIdentifier) -> String? {
        if let localized = localization(for: localeIdentifier)?.description?.trimmingCharacters(in: .whitespacesAndNewlines),
            !localized.isEmpty
        {
            return localized
        }
        return description
    }

    public func resolvedTabTitle(for localeIdentifier: String) -> String {
        if let localizedTitle = localization(for: localeIdentifier)?.resolvedTabTitle {
            return localizedTitle
        }
        if let tabTitle = widget?.tabTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !tabTitle.isEmpty {
            return tabTitle
        }
        return localizedName(for: localeIdentifier)
    }

    public var resolvedTabTitle: String {
        resolvedTabTitle(for: GotooL10n.currentLocaleIdentifier)
    }

    public func localizedDisplayName(
        for association: PluginFileAssociation,
        localeIdentifier: String = GotooL10n.currentLocaleIdentifier
    ) -> String? {
        if let localizedMap = localization(for: localeIdentifier)?.fileAssociations, !localizedMap.isEmpty {
            for suffix in association.suffixes {
                if let direct = localizedMap[suffix]?.trimmingCharacters(in: .whitespacesAndNewlines), !direct.isEmpty {
                    return direct
                }
                if let matched = localizedMap.first(where: { $0.key.lowercased() == suffix })?.value
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                    !matched.isEmpty
                {
                    return matched
                }
            }
        }
        return association.displayName
    }

    public func localizedSettingTitle(
        for setting: PluginSettingDefinition,
        localeIdentifier: String = GotooL10n.currentLocaleIdentifier
    ) -> String {
        if let localized = localization(for: localeIdentifier)?.settingsSchema?[setting.key]?.title?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !localized.isEmpty
        {
            return localized
        }
        return setting.title
    }

    public func localizedSettingDescription(
        for setting: PluginSettingDefinition,
        localeIdentifier: String = GotooL10n.currentLocaleIdentifier
    ) -> String? {
        if let localized = localization(for: localeIdentifier)?.settingsSchema?[setting.key]?.description?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !localized.isEmpty
        {
            return localized
        }
        return setting.description
    }

    public var resolvedSymbolName: String {
        if let widgetSymbol = widget?.symbolName?.trimmingCharacters(in: .whitespacesAndNewlines), !widgetSymbol.isEmpty {
            return widgetSymbol
        }
        if let topSymbol = symbolName?.trimmingCharacters(in: .whitespacesAndNewlines), !topSymbol.isEmpty {
            return topSymbol
        }
        return Self.defaultSymbolName
    }

    /// 校验插件 ID 是否符合反向域名格式 `^[a-z0-9]+(\.[a-z0-9-]+)+$`。
    public static func isValidPluginID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128 else { return false }
        let pattern = #"^[a-z0-9]+(\.[a-z0-9-]+)+$"#
        return id.range(of: pattern, options: .regularExpression) != nil
    }

    /// 检查插件 ID 是否属于官方保留的 `com.gotoo.*` 命名空间。
    public static func isReservedNamespacePluginID(_ id: String) -> Bool {
        let lowered = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowered == "com.gotoo" || lowered.hasPrefix(reservedNamespacePrefix)
    }

    /// 检查 `candidate` 的规范化路径是否严格位于 `root` 之内（防止前缀碰撞如 `/a/b2` 命中 `/a/b`）。
    /// 注意：不应对 `PrivacyGuard.canonicalFileURL` 的结果再调用 `standardizedFileURL`，
    /// 否则 macOS 会将已存在的 `/private/tmp/...` 改写为 `/tmp/...` 而保留未创建子路径的 `/private/tmp/...`。
    public static func isPath(_ candidate: URL, containedWithin root: URL) -> Bool {
        guard candidate.isFileURL, root.isFileURL else { return false }
        guard let canonicalRoot = PrivacyGuard.canonicalFileURL(root),
            let canonicalCandidate = PrivacyGuard.canonicalFileURL(candidate)
        else {
            return false
        }
        return isCanonicalPath(canonicalCandidate, containedWithinCanonicalRoot: canonicalRoot)
    }

    /// 对已通过 `PrivacyGuard.canonicalFileURL` 规范化的路径直接执行词法前缀边界比较，避免重复 `lstat`/`realpath`。
    public static func isCanonicalPath(_ canonicalCandidate: URL, containedWithinCanonicalRoot canonicalRoot: URL) -> Bool {
        guard canonicalCandidate.isFileURL, canonicalRoot.isFileURL else { return false }
        let rootPath = canonicalRoot.path
        let candidatePath = canonicalCandidate.path
        if rootPath == "/" {
            return candidatePath.hasPrefix("/")
        }
        let normalizedRoot = rootPath.hasSuffix("/") ? String(rootPath.dropLast()) : rootPath
        return candidatePath == normalizedRoot || candidatePath.hasPrefix(normalizedRoot + "/")
    }

    /// 校验插件内部相对路径：拒绝越界、绝对路径、反斜杠、NUL 与符号链接逃逸，并验证目标常规文件存在。
    public static func resolveContainedFileURL(
        relativePath: String,
        in pluginRootURL: URL,
        fileManager: FileManager = .default
    ) -> Result<URL, PluginValidationError> {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == relativePath else {
            return .failure(.unsafeRelativePath(relativePath))
        }
        if trimmed.hasPrefix("/")
            || trimmed.hasPrefix("~")
            || trimmed.contains("\\")
            || trimmed.contains("\0")
            || trimmed.contains("://")
        {
            return .failure(.unsafeRelativePath(relativePath))
        }

        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !segments.isEmpty else {
            return .failure(.unsafeRelativePath(relativePath))
        }
        for segment in segments {
            if segment.isEmpty || segment == "." || segment == ".." {
                return .failure(.unsafeRelativePath(relativePath))
            }
        }

        guard let canonicalRoot = PrivacyGuard.canonicalFileURL(pluginRootURL) else {
            return .failure(.symlinkEscape(pluginRootURL.path))
        }

        var candidate = canonicalRoot
        for segment in segments {
            candidate.appendPathComponent(segment, isDirectory: false)
        }

        var st = stat()
        let existsAsNode = lstat(candidate.path, &st) == 0

        guard let canonicalCandidate = PrivacyGuard.canonicalFileURL(candidate) else {
            if existsAsNode {
                return .failure(.symlinkEscape(relativePath))
            }
            return .failure(.missingReferencedFile(relativePath))
        }

        guard isCanonicalPath(canonicalCandidate, containedWithinCanonicalRoot: canonicalRoot) else {
            return .failure(.symlinkEscape(relativePath))
        }

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: canonicalCandidate.path, isDirectory: &isDir) else {
            return .failure(.missingReferencedFile(relativePath))
        }
        guard !isDir.boolValue else {
            return .failure(.missingReferencedFile(relativePath))
        }
        return .success(canonicalCandidate)
    }

    /// 从插件根目录加载并执行完整安全与结构校验。
    public static func loadAndValidate(
        from pluginRootURL: URL,
        fileManager: FileManager = .default
    ) -> Result<PluginManifest, PluginValidationError> {
        guard pluginRootURL.isFileURL else {
            return .failure(.manifestNotFound(pluginRootURL.absoluteString))
        }
        var rootIsDir: ObjCBool = false
        guard fileManager.fileExists(atPath: pluginRootURL.path, isDirectory: &rootIsDir), rootIsDir.boolValue else {
            return .failure(.manifestNotFound(pluginRootURL.path))
        }
        guard let canonicalRoot = PrivacyGuard.canonicalFileURL(pluginRootURL) else {
            return .failure(.symlinkEscape(pluginRootURL.path))
        }

        let manifestURL: URL
        switch resolveContainedFileURL(relativePath: "manifest.json", in: canonicalRoot, fileManager: fileManager) {
        case .success(let resolved):
            manifestURL = resolved
        case .failure(.missingReferencedFile):
            return .failure(.manifestNotFound(canonicalRoot.appendingPathComponent("manifest.json").path))
        case .failure(let err):
            return .failure(err)
        }

        let data: Data
        do {
            let attrs = try fileManager.attributesOfItem(atPath: manifestURL.path)
            if let fileSize = attrs[.size] as? NSNumber, fileSize.intValue > maxManifestByteSize {
                return .failure(
                    .manifestDecodeFailed(
                        GotooL10n.text("plugin.validation.manifestTooLarge", defaultValue: "manifest.json exceeds the 1 MB size limit")
                    )
                )
            }
            data = try Data(contentsOf: manifestURL)
            if data.count > maxManifestByteSize {
                return .failure(
                    .manifestDecodeFailed(
                        GotooL10n.text("plugin.validation.manifestTooLarge", defaultValue: "manifest.json exceeds the 1 MB size limit")
                    )
                )
            }
        } catch {
            DiagnosticsService.pluginLogger.error(
                "Failed to read plugin manifest at \(manifestURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return .failure(
                .ioError(
                    UserFacingErrorMapper.map(
                        error,
                        action: GotooL10n.text("plugin.manifest.action.readManifest", defaultValue: "Read plugin manifest")
                    ).inlineSummary
                )
            )
        }

        let manifest: PluginManifest
        do {
            manifest = try JSONDecoder().decode(PluginManifest.self, from: data)
        } catch {
            DiagnosticsService.pluginLogger.error(
                "Failed to decode plugin manifest at \(manifestURL.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return .failure(
                .manifestDecodeFailed(
                    UserFacingErrorMapper.map(
                        error,
                        action: GotooL10n.text("plugin.manifest.action.parseManifest", defaultValue: "Parse plugin manifest")
                    ).inlineSummary
                )
            )
        }

        guard manifest.schemaVersion == supportedSchemaVersion else {
            return .failure(.unsupportedSchemaVersion(manifest.schemaVersion))
        }
        guard isValidPluginID(manifest.id) else {
            return .failure(.invalidPluginID(manifest.id))
        }
        if manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .failure(.missingRequiredField("name"))
        }
        if manifest.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .failure(.missingRequiredField("version"))
        }
        if manifest.kind.isEmpty {
            return .failure(.missingRequiredField("kind"))
        }
        if manifest.slots.isEmpty {
            return .failure(.missingRequiredField("slots"))
        }

        if manifest.slots.contains(.rightPanelTab) {
            guard let widget = manifest.widget, !widget.entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure(
                    .invalidSlotConfiguration(
                        GotooL10n.text(
                            "plugin.validation.missingWidgetEntry",
                            defaultValue: "Plugins declaring slot.rightPanel.tab must provide widget.entry"
                        )
                    )
                )
            }
        }

        if !manifest.fileAssociations.isEmpty {
            guard manifest.slots.contains(.rightPanelTab) else {
                return .failure(
                    .invalidSlotConfiguration(
                        GotooL10n.text(
                            "plugin.validation.fileAssociationsRequireRightPanel",
                            defaultValue: "Plugins declaring fileAssociations must include slot.rightPanel.tab"
                        )
                    )
                )
            }
            guard manifest.hasPermission(.workspaceReadMetadata) else {
                return .failure(
                    .invalidSlotConfiguration(
                        GotooL10n.text(
                            "plugin.validation.fileAssociationsRequireWorkspacePermission",
                            defaultValue: "Plugins declaring fileAssociations must include workspace.read.metadata permission"
                        )
                    )
                )
            }
            for association in manifest.fileAssociations {
                guard !association.suffixes.isEmpty else {
                    return .failure(
                        .invalidSlotConfiguration(
                            GotooL10n.text(
                                "plugin.validation.emptyFileAssociationSuffixes",
                                defaultValue: "fileAssociations.suffixes cannot be empty"
                            )
                        )
                    )
                }
                for suffix in association.suffixes {
                    guard PluginFileAssociation.isValidSuffix(suffix) else {
                        return .failure(
                            .invalidSlotConfiguration(
                                String(
                                    format: GotooL10n.text(
                                        "plugin.validation.invalidFileAssociationSuffix",
                                        defaultValue: "Invalid file association suffix: %@"
                                    ),
                                    suffix
                                )
                            )
                        )
                    }
                }
            }
        }

        if let widget = manifest.widget {
            if case .failure(let err) = resolveContainedFileURL(relativePath: widget.entry, in: canonicalRoot, fileManager: fileManager) {
                return .failure(err)
            }
        }

        if let icon = manifest.icon, !icon.isEmpty {
            if case .failure(let err) = resolveContainedFileURL(relativePath: icon, in: canonicalRoot, fileManager: fileManager) {
                return .failure(err)
            }
        }

        return .success(manifest)
    }
}
