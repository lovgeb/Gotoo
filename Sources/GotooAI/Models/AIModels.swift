import Foundation

// MARK: - AI 配置与隐私模型

public enum AIPrivacyMode: String, CaseIterable, LegacyRawValueDecodable {
    case strictLocal
    case hybridOptIn

    public static let legacyRawValues: [String: Self] = [
        "仅限本地（严格隐私）": .strictLocal,
        "允许授权云端（BYOK）": .hybridOptIn,
        "允许已授权云端 (BYOK)": .hybridOptIn,
    ]

    public var localizedTitle: String {
        switch self {
        case .strictLocal: return GotooAIL10n.text("enum.aiPrivacyMode.strictLocal", defaultValue: "Local Only (Strict Privacy)")
        case .hybridOptIn: return GotooAIL10n.text("enum.aiPrivacyMode.hybridOptIn", defaultValue: "Allow Authorized Cloud (BYOK)")
        }
    }
}

public enum AIPathPermission: String, CaseIterable, LegacyRawValueDecodable {
    case localOnly
    case allowCloud

    public static let legacyRawValues: [String: Self] = [
        "仅限本地 AI": .localOnly,
        "仅限本地": .localOnly,
        "允许云端 AI": .allowCloud,
        "允许云端": .allowCloud,
    ]

    public var localizedTitle: String {
        switch self {
        case .localOnly: return GotooAIL10n.text("enum.aiPathPermission.localOnly", defaultValue: "Local AI Only")
        case .allowCloud: return GotooAIL10n.text("enum.aiPathPermission.allowCloud", defaultValue: "Allow Cloud AI")
        }
    }
}

public struct AIPathPermissionRule: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var path: String
    public var permission: AIPathPermission

    public init(id: UUID = UUID(), path: String, permission: AIPathPermission) {
        self.id = id
        self.path = AISettings.normalizedPermissionPath(path)
        self.permission = permission
    }
}

public enum AIProviderPreference: String, CaseIterable, LegacyRawValueDecodable {
    case auto
    case appleOnDevice
    case localOpenAICompatible
    case cloudBYOK

    public static let legacyRawValues: [String: Self] = [
        "自动路由（Apple 智能 → 本地模型 → 规则引擎）": .auto,
        "Apple 端侧模型 (macOS 26+)": .appleOnDevice,
        "本地 Ollama / MLX": .localOpenAICompatible,
        "自带密钥云端 (OpenAI 兼容)": .cloudBYOK,
        "云端 BYOK (OpenAI 兼容)": .cloudBYOK,
    ]

    public var localizedTitle: String {
        switch self {
        case .auto: return GotooAIL10n.text("enum.aiProviderPreference.auto", defaultValue: "Auto Routing (Apple Intelligence → Local → Rules)")
        case .appleOnDevice: return GotooAIL10n.text("enum.aiProviderPreference.appleOnDevice", defaultValue: "Apple On-Device Model (macOS 26+)")
        case .localOpenAICompatible: return GotooAIL10n.text("enum.aiProviderPreference.localOpenAICompatible", defaultValue: "Local Ollama / MLX")
        case .cloudBYOK: return GotooAIL10n.text("enum.aiProviderPreference.cloudBYOK", defaultValue: "Cloud BYOK (OpenAI Compatible)")
        }
    }
}

public enum AIProviderPreset: String, CaseIterable, Sendable, Equatable {
    case ollama
    case mlxLMStudio
    case openAI
    case openRouter

    public var baseURL: String {
        switch self {
        case .ollama: return AISettings.defaultOllamaBaseURL
        case .mlxLMStudio: return "http://127.0.0.1:1234/v1"
        case .openAI: return AISettings.defaultCloudBaseURL
        case .openRouter: return "https://openrouter.ai/api/v1"
        }
    }

    public var isCloud: Bool {
        switch self {
        case .ollama, .mlxLMStudio: return false
        case .openAI, .openRouter: return true
        }
    }

    public var displayName: String {
        switch self {
        case .ollama: return "Ollama"
        case .mlxLMStudio: return "MLX / LM Studio"
        case .openAI: return "OpenAI"
        case .openRouter: return "OpenRouter"
        }
    }
}

public struct CustomAICommand: Identifiable, Codable, Sendable, Equatable {
    public static let defaultIconName = "wand.and.stars"

    public let id: UUID
    public var title: String
    public var promptTemplate: String
    public var iconName: String
    public var isEnabled: Bool
    public var preferredProvider: AIProviderPreference?
    public var preferredModel: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        promptTemplate: String,
        iconName: String = CustomAICommand.defaultIconName,
        isEnabled: Bool = true,
        preferredProvider: AIProviderPreference? = nil,
        preferredModel: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.promptTemplate = promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedIcon = iconName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.iconName = trimmedIcon.isEmpty ? Self.defaultIconName : trimmedIcon
        self.isEnabled = isEnabled
        self.preferredProvider = preferredProvider
        let trimmedModel = preferredModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preferredModel = (trimmedModel?.isEmpty == false) ? trimmedModel : nil
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = (try c.decodeIfPresent(String.self, forKey: .title) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        promptTemplate = (try c.decodeIfPresent(String.self, forKey: .promptTemplate) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let decodedIcon = (try c.decodeIfPresent(String.self, forKey: .iconName) ?? Self.defaultIconName).trimmingCharacters(in: .whitespacesAndNewlines)
        iconName = decodedIcon.isEmpty ? Self.defaultIconName : decodedIcon
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        preferredProvider = try c.decodeIfPresent(AIProviderPreference.self, forKey: .preferredProvider)
        let decodedModel = try c.decodeIfPresent(String.self, forKey: .preferredModel)?.trimmingCharacters(in: .whitespacesAndNewlines)
        preferredModel = (decodedModel?.isEmpty == false) ? decodedModel : nil
        let now = Date()
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? now
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    public func duplicated(titleSuffix: String = " Copy", now: Date = Date()) -> CustomAICommand {
        CustomAICommand(
            id: UUID(),
            title: title + titleSuffix,
            promptTemplate: promptTemplate,
            iconName: iconName,
            isEnabled: isEnabled,
            preferredProvider: preferredProvider,
            preferredModel: preferredModel,
            createdAt: now,
            updatedAt: now
        )
    }

    /// Applies optional per-command provider/model overrides while strictly enforcing
    /// `AIPrivacyMode.strictLocal` and `PrivacyGuard` path permissions.
    public func effectiveAISettings(base: AISettings, targetURLs: [URL]) -> AISettings {
        var effective = base
        let cloudAllowed = !targetURLs.isEmpty && PrivacyGuard.canSendToCloud(urls: targetURLs, settings: base)

        if let overrideProvider = preferredProvider {
            if overrideProvider == .cloudBYOK && !cloudAllowed {
                if effective.providerPreference == .cloudBYOK {
                    effective.providerPreference = .auto
                }
            } else {
                effective.providerPreference = overrideProvider
            }
        }

        if let rawModel = preferredModel?.trimmingCharacters(in: .whitespacesAndNewlines), !rawModel.isEmpty {
            switch effective.providerPreference {
            case .cloudBYOK:
                if cloudAllowed {
                    effective.cloudModel = rawModel
                } else {
                    effective.ollamaModel = rawModel
                }
            case .localOpenAICompatible:
                effective.ollamaModel = rawModel
            case .auto:
                if preferredProvider == .cloudBYOK && cloudAllowed {
                    effective.cloudModel = rawModel
                } else {
                    effective.ollamaModel = rawModel
                }
            case .appleOnDevice:
                break
            }
        }

        return effective
    }
}

public struct AIPromptHistoryEntry: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var prompt: String
    public var targetFolderPath: String?
    public var targetFolderName: String?
    public var createdAt: Date
    public var lastUsedAt: Date
    public var useCount: Int
    public var isPinned: Bool

    public init(
        id: UUID = UUID(),
        prompt: String,
        targetFolderPath: String? = nil,
        targetFolderName: String? = nil,
        createdAt: Date = Date(),
        lastUsedAt: Date = Date(),
        useCount: Int = 1,
        isPinned: Bool = false
    ) {
        self.id = id
        self.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetFolderPath = targetFolderPath
        self.targetFolderName = targetFolderName
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.useCount = max(1, useCount)
        self.isPinned = isPinned
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        prompt = (try c.decodeIfPresent(String.self, forKey: .prompt) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        targetFolderPath = try c.decodeIfPresent(String.self, forKey: .targetFolderPath)
        targetFolderName = try c.decodeIfPresent(String.self, forKey: .targetFolderName)
        let now = Date()
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? now
        lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt) ?? createdAt
        useCount = max(1, try c.decodeIfPresent(Int.self, forKey: .useCount) ?? 1)
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    }
}

public struct AISettings: Codable, Sendable, Equatable {
    public static let defaultOllamaBaseURL = "http://127.0.0.1:11434/v1"
    public static let defaultCloudBaseURL = "https://api.openai.com/v1"
    public static let defaultMaxPromptHistoryCount = 50

    public var privacyMode: AIPrivacyMode = .strictLocal
    public var providerPreference: AIProviderPreference = .auto
    public var ollamaBaseURL: String = AISettings.defaultOllamaBaseURL
    public var ollamaModel: String = "qwen2.5:7b"
    public var cloudBaseURL: String = AISettings.defaultCloudBaseURL
    public var cloudModel: String = "gpt-4o-mini"
    public var indexedRoots: [String] = AISettings.defaultIndexedRoots()
    public var showFolderBrief: Bool = true
    public var enableLiquidGlass: Bool = true
    public var backgroundIndexingEnabled: Bool = true
    public var customIgnorePatterns: [String] = []
    public var pathPermissionRules: [AIPathPermissionRule] = []
    public var customAICommands: [CustomAICommand] = []
    public var promptHistory: [AIPromptHistoryEntry] = []

    public init() {}

    public var orderedPromptHistory: [AIPromptHistoryEntry] {
        promptHistory.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned {
                return lhs.isPinned && !rhs.isPinned
            }
            if lhs.lastUsedAt != rhs.lastUsedAt {
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
            return lhs.createdAt > rhs.createdAt
        }
    }

    public mutating func recordPromptHistory(
        _ rawPrompt: String,
        targetFolder: URL? = nil,
        maxCount: Int = AISettings.defaultMaxPromptHistoryCount,
        now: Date = Date()
    ) {
        let trimmed = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let folderPath = targetFolder?.standardizedFileURL.path
        let folderName: String? = {
            guard let targetFolder else { return nil }
            let name = targetFolder.lastPathComponent
            return name.isEmpty ? targetFolder.path : name
        }()

        let normalizedKey = trimmed.lowercased()
        if let existingIdx = promptHistory.firstIndex(where: { $0.prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedKey }) {
            var entry = promptHistory.remove(at: existingIdx)
            entry.prompt = trimmed
            entry.lastUsedAt = now
            entry.useCount += 1
            if let folderPath {
                entry.targetFolderPath = folderPath
                entry.targetFolderName = folderName
            }
            promptHistory.insert(entry, at: 0)
        } else {
            let entry = AIPromptHistoryEntry(
                prompt: trimmed,
                targetFolderPath: folderPath,
                targetFolderName: folderName,
                createdAt: now,
                lastUsedAt: now,
                useCount: 1,
                isPinned: false
            )
            promptHistory.insert(entry, at: 0)
        }

        let bound = max(1, maxCount)
        if promptHistory.count > bound {
            let pinned = promptHistory.filter(\.isPinned).sorted { $0.lastUsedAt > $1.lastUsedAt }
            let unpinned = promptHistory.filter { !$0.isPinned }.sorted { $0.lastUsedAt > $1.lastUsedAt }
            let keptPinned = Array(pinned.prefix(bound))
            let remainingSlots = max(0, bound - keptPinned.count)
            let keptUnpinned = Array(unpinned.prefix(remainingSlots))
            promptHistory = (keptPinned + keptUnpinned).sorted { $0.lastUsedAt > $1.lastUsedAt }
        }
    }

    public mutating func togglePinPromptHistory(id: UUID) {
        guard let idx = promptHistory.firstIndex(where: { $0.id == id }) else { return }
        promptHistory[idx].isPinned.toggle()
    }

    public mutating func removePromptHistory(id: UUID) {
        promptHistory.removeAll { $0.id == id }
    }

    public mutating func upsertCustomAICommand(_ command: CustomAICommand) {
        if let idx = customAICommands.firstIndex(where: { $0.id == command.id }) {
            customAICommands[idx] = command
        } else {
            customAICommands.append(command)
        }
    }

    public mutating func removeCustomAICommand(id: UUID) {
        customAICommands.removeAll { $0.id == id }
    }

    @discardableResult
    public mutating func duplicateCustomAICommand(id: UUID, titleSuffix: String = " Copy", now: Date = Date()) -> CustomAICommand? {
        guard let idx = customAICommands.firstIndex(where: { $0.id == id }) else { return nil }
        let copy = customAICommands[idx].duplicated(titleSuffix: titleSuffix, now: now)
        customAICommands.insert(copy, at: idx + 1)
        return copy
    }

    public var hasAllowCloudPathRules: Bool {
        pathPermissionRules.contains { $0.permission == .allowCloud }
    }

    public static func normalizedPermissionPath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    public func explicitPathPermissionRule(forPath rawPath: String) -> AIPathPermissionRule? {
        let normalized = Self.normalizedPermissionPath(rawPath).lowercased()
        guard !normalized.isEmpty else { return nil }
        return pathPermissionRules.first { Self.normalizedPermissionPath($0.path).lowercased() == normalized }
    }

    public mutating func setPathPermission(_ permission: AIPathPermission, forPath rawPath: String) {
        let normalized = Self.normalizedPermissionPath(rawPath)
        guard !normalized.isEmpty else { return }
        let lower = normalized.lowercased()
        if let idx = pathPermissionRules.firstIndex(where: { Self.normalizedPermissionPath($0.path).lowercased() == lower }) {
            pathPermissionRules[idx].path = normalized
            pathPermissionRules[idx].permission = permission
        } else {
            pathPermissionRules.append(AIPathPermissionRule(path: normalized, permission: permission))
        }
    }

    public mutating func removePathPermission(id: UUID) {
        pathPermissionRules.removeAll { $0.id == id }
    }

    public mutating func removePathPermission(forPath rawPath: String) {
        let normalized = Self.normalizedPermissionPath(rawPath).lowercased()
        guard !normalized.isEmpty else { return }
        pathPermissionRules.removeAll { Self.normalizedPermissionPath($0.path).lowercased() == normalized }
    }

    @discardableResult
    public mutating func addIndexedRoot(_ rawPath: String) -> Bool {
        let normalized = Self.normalizedPermissionPath(rawPath)
        guard !normalized.isEmpty else { return false }
        let lower = normalized.lowercased()
        guard !indexedRoots.contains(where: { Self.normalizedPermissionPath($0).lowercased() == lower }) else {
            return false
        }
        indexedRoots.append(normalized)
        return true
    }

    public mutating func removeIndexedRoot(_ rawPath: String) {
        let lower = Self.normalizedPermissionPath(rawPath).lowercased()
        guard !lower.isEmpty else { return }
        indexedRoots.removeAll { Self.normalizedPermissionPath($0).lowercased() == lower }
    }

    public mutating func resetIndexedRootsToDefaults() {
        indexedRoots = Self.defaultIndexedRoots()
    }

    public static func defaultIndexedRoots() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Desktop", "Documents", "Downloads"].map {
            home.appendingPathComponent($0, isDirectory: true).standardizedFileURL.path
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        privacyMode = try c.decodeIfPresent(AIPrivacyMode.self, forKey: .privacyMode) ?? .strictLocal
        providerPreference = try c.decodeIfPresent(AIProviderPreference.self, forKey: .providerPreference) ?? .auto
        ollamaBaseURL = try c.decodeIfPresent(String.self, forKey: .ollamaBaseURL) ?? AISettings.defaultOllamaBaseURL
        ollamaModel = try c.decodeIfPresent(String.self, forKey: .ollamaModel) ?? "qwen2.5:7b"
        cloudBaseURL = try c.decodeIfPresent(String.self, forKey: .cloudBaseURL) ?? AISettings.defaultCloudBaseURL
        cloudModel = try c.decodeIfPresent(String.self, forKey: .cloudModel) ?? "gpt-4o-mini"
        indexedRoots = try c.decodeIfPresent([String].self, forKey: .indexedRoots) ?? AISettings.defaultIndexedRoots()
        showFolderBrief = try c.decodeIfPresent(Bool.self, forKey: .showFolderBrief) ?? true
        enableLiquidGlass = try c.decodeIfPresent(Bool.self, forKey: .enableLiquidGlass) ?? true
        backgroundIndexingEnabled = try c.decodeIfPresent(Bool.self, forKey: .backgroundIndexingEnabled) ?? true
        customIgnorePatterns = try c.decodeIfPresent([String].self, forKey: .customIgnorePatterns) ?? []
        pathPermissionRules = try c.decodeIfPresent([AIPathPermissionRule].self, forKey: .pathPermissionRules) ?? []
        customAICommands = try c.decodeIfPresent([CustomAICommand].self, forKey: .customAICommands) ?? []
        promptHistory = try c.decodeIfPresent([AIPromptHistoryEntry].self, forKey: .promptHistory) ?? []
    }
}

// MARK: - Ghost-Diff 不可变计划与事务模型

public enum PlanOrigin: Codable, Sendable, Equatable {
    case intentOmnibar
    case autoInbox(ruleName: String)
    case dedupeStudio
    case spatialMaterialize
    case mcpAgent(clientName: String)
    case semanticRename
    case manualBatch

    public var displayTitle: String {
        switch self {
        case .intentOmnibar: return "⌘K 意图规划"
        case .autoInbox(let rule): return "收件箱规则 · \(rule)"
        case .dedupeStudio: return "去重工作室"
        case .spatialMaterialize: return "空间聚类物化"
        case .mcpAgent(let client): return "MCP Agent · \(client)"
        case .semanticRename: return "AI 语义重命名"
        case .manualBatch: return "手动批量操作"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case intentOmnibar
        case autoInbox
        case dedupeStudio
        case spatialMaterialize
        case mcpAgent
        case semanticRename
        case manualBatch
    }

    private enum AutoInboxKeys: String, CodingKey {
        case ruleName
    }

    private enum MCPAgentKeys: String, CodingKey {
        case clientName
    }

    private enum EmptyKeys: CodingKey {}

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let raw = try? single.decode(String.self) {
            switch raw {
            case "intentOmnibar":
                self = .intentOmnibar
                return
            case "dedupeStudio":
                self = .dedupeStudio
                return
            case "spatialMaterialize":
                self = .spatialMaterialize
                return
            case "semanticRename":
                self = .semanticRename
                return
            case "manualBatch":
                self = .manualBatch
                return
            default:
                break
            }
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if c.contains(.intentOmnibar) {
            self = .intentOmnibar
        } else if c.contains(.autoInbox) {
            let nested = try c.nestedContainer(keyedBy: AutoInboxKeys.self, forKey: .autoInbox)
            self = .autoInbox(ruleName: try nested.decode(String.self, forKey: .ruleName))
        } else if c.contains(.dedupeStudio) {
            self = .dedupeStudio
        } else if c.contains(.spatialMaterialize) {
            self = .spatialMaterialize
        } else if c.contains(.mcpAgent) {
            let nested = try c.nestedContainer(keyedBy: MCPAgentKeys.self, forKey: .mcpAgent)
            self = .mcpAgent(clientName: try nested.decode(String.self, forKey: .clientName))
        } else if c.contains(.semanticRename) {
            self = .semanticRename
        } else if c.contains(.manualBatch) {
            self = .manualBatch
        } else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unknown PlanOrigin value")
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .intentOmnibar:
            _ = c.nestedContainer(keyedBy: EmptyKeys.self, forKey: .intentOmnibar)
        case .autoInbox(let ruleName):
            var nested = c.nestedContainer(keyedBy: AutoInboxKeys.self, forKey: .autoInbox)
            try nested.encode(ruleName, forKey: .ruleName)
        case .dedupeStudio:
            _ = c.nestedContainer(keyedBy: EmptyKeys.self, forKey: .dedupeStudio)
        case .spatialMaterialize:
            _ = c.nestedContainer(keyedBy: EmptyKeys.self, forKey: .spatialMaterialize)
        case .mcpAgent(let clientName):
            var nested = c.nestedContainer(keyedBy: MCPAgentKeys.self, forKey: .mcpAgent)
            try nested.encode(clientName, forKey: .clientName)
        case .semanticRename:
            _ = c.nestedContainer(keyedBy: EmptyKeys.self, forKey: .semanticRename)
        case .manualBatch:
            _ = c.nestedContainer(keyedBy: EmptyKeys.self, forKey: .manualBatch)
        }
    }
}

/// 强安全约束：AI 与外部 MCP Agent 仅可提议可逆操作或进废纸篓，永久不包含永久删除操作。
public enum AIFileOperationKind: String, Codable, Sendable, CaseIterable {
    case createDirectory
    case move
    case rename
    case moveToTrash
    case updateFinderComment
    case updateFinderTags

    public var displayName: String {
        switch self {
        case .createDirectory: return "新建目录"
        case .move: return "移动"
        case .rename: return "重命名"
        case .moveToTrash: return "废纸篓"
        case .updateFinderComment: return "写入备注"
        case .updateFinderTags: return "设置标签"
        }
    }
}

public struct AIFileOperation: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let kind: AIFileOperationKind
    public let sourceURL: URL?
    public let destinationURL: URL?
    public let commentOrTags: [String]
    public let rationale: String
    public let confidence: Double
    public var hasConflict: Bool
    public var isApproved: Bool

    public init(
        id: UUID = UUID(),
        kind: AIFileOperationKind,
        sourceURL: URL? = nil,
        destinationURL: URL? = nil,
        commentOrTags: [String] = [],
        rationale: String,
        confidence: Double = 0.9,
        hasConflict: Bool = false,
        isApproved: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.commentOrTags = commentOrTags
        self.rationale = rationale
        self.confidence = max(0, min(1, confidence))
        self.hasConflict = hasConflict
        self.isApproved = isApproved
    }
}

public struct AIActionPlan: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let origin: PlanOrigin
    public let title: String
    public let summary: String
    public let providerName: String
    public let isCloudSuggestion: Bool
    public let createdAt: Date
    public var operations: [AIFileOperation]
    public var fallbackReason: String?
    public var attemptedProviders: [String]
    public var privacySkippedCount: Int

    public init(
        id: UUID = UUID(),
        origin: PlanOrigin,
        title: String,
        summary: String,
        providerName: String = "Gotoo 本地引擎",
        isCloudSuggestion: Bool = false,
        createdAt: Date = Date(),
        operations: [AIFileOperation],
        fallbackReason: String? = nil,
        attemptedProviders: [String] = [],
        privacySkippedCount: Int = 0
    ) {
        self.id = id
        self.origin = origin
        self.title = title
        self.summary = summary
        self.providerName = providerName
        self.isCloudSuggestion = isCloudSuggestion
        self.createdAt = createdAt
        self.operations = operations
        self.fallbackReason = fallbackReason
        self.attemptedProviders = attemptedProviders
        self.privacySkippedCount = privacySkippedCount
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case origin
        case title
        case summary
        case providerName
        case isCloudSuggestion
        case createdAt
        case operations
        case fallbackReason
        case attemptedProviders
        case privacySkippedCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        origin = try c.decode(PlanOrigin.self, forKey: .origin)
        title = try c.decode(String.self, forKey: .title)
        summary = try c.decode(String.self, forKey: .summary)
        providerName = try c.decodeIfPresent(String.self, forKey: .providerName) ?? "Gotoo 本地引擎"
        isCloudSuggestion = try c.decodeIfPresent(Bool.self, forKey: .isCloudSuggestion) ?? false
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        operations = try c.decode([AIFileOperation].self, forKey: .operations)
        fallbackReason = try c.decodeIfPresent(String.self, forKey: .fallbackReason)
        attemptedProviders = try c.decodeIfPresent([String].self, forKey: .attemptedProviders) ?? []
        privacySkippedCount = try c.decodeIfPresent(Int.self, forKey: .privacySkippedCount) ?? 0
    }

    public var approvedCount: Int { operations.filter(\.isApproved).count }
    public var conflictCount: Int { operations.filter(\.hasConflict).count }
}

// MARK: - 持久化事务日志与时间旅行记录

public enum TransactionStatus: String, Codable, Sendable {
    case committed
    case rolledBack
    case partial

    public var displayName: String {
        switch self {
        case .committed: return "已提交"
        case .rolledBack: return "已回滚"
        case .partial: return "部分完成"
        }
    }
}

public struct TransactionOpRecord: Identifiable, Codable, Sendable, Equatable {
    public let id: Int64
    public let txID: UUID
    public let seq: Int
    public let kind: AIFileOperationKind
    public let srcPath: String?
    public let dstPath: String?
    public let trashedPath: String?
    public let prevMetadataJSON: String?
    public var rolledBack: Bool

    public init(
        id: Int64 = 0,
        txID: UUID,
        seq: Int,
        kind: AIFileOperationKind,
        srcPath: String?,
        dstPath: String?,
        trashedPath: String? = nil,
        prevMetadataJSON: String? = nil,
        rolledBack: Bool = false
    ) {
        self.id = id
        self.txID = txID
        self.seq = seq
        self.kind = kind
        self.srcPath = srcPath
        self.dstPath = dstPath
        self.trashedPath = trashedPath
        self.prevMetadataJSON = prevMetadataJSON
        self.rolledBack = rolledBack
    }
}

public struct TransactionRecord: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let origin: String
    public let title: String
    public let createdAt: Date
    public var status: TransactionStatus
    public var operations: [TransactionOpRecord]

    public init(
        id: UUID = UUID(),
        origin: String,
        title: String,
        createdAt: Date = Date(),
        status: TransactionStatus = .committed,
        operations: [TransactionOpRecord] = []
    ) {
        self.id = id
        self.origin = origin
        self.title = title
        self.createdAt = createdAt
        self.status = status
        self.operations = operations
    }
}

// MARK: - 语义索引、搜索命中、空间聚类与自动化模型

public struct SearchHit: Identifiable, Sendable, Equatable {
    public let url: URL
    public let fileName: String
    public let kind: String
    public let score: Double
    public let matchReason: String
    public let snippet: String

    public var id: String { url.path }

    public init(
        url: URL,
        fileName: String,
        kind: String,
        score: Double,
        matchReason: String,
        snippet: String
    ) {
        self.url = url
        self.fileName = fileName
        self.kind = kind
        self.score = score
        self.matchReason = matchReason
        self.snippet = snippet
    }
}

public struct SemanticCluster: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let symbolName: String
    public let suggestedFolderName: String
    public let urls: [URL]
    public let totalBytes: Int64

    /// 为「物化目录」新建文件夹自动生成的超短识别标签（2 字为主，如「软件」「图片」「文档」等）。
    public var suggestedShortTag: String {
        let lowerId = id.lowercased()
        switch lowerId {
        case "archives":
            let installerExts: Set<String> = ["dmg", "pkg", "mpkg", "app", "ipa", "exe", "msi"]
            let installerCount = urls.reduce(0) { count, url in
                installerExts.contains(url.pathExtension.lowercased()) ? count + 1 : count
            }
            if !urls.isEmpty && installerCount * 2 >= urls.count {
                return "软件"
            }
            return "压缩"
        case "design":
            return "图片"
        case "screenshots":
            return "截图"
        case "docs":
            return "文档"
        case "code":
            return "代码"
        case "finance":
            return "票据"
        case "media":
            let audioExts: Set<String> = ["mp3", "m4a", "wav", "flac", "aac", "ogg", "aiff"]
            let videoExts: Set<String> = ["mp4", "mov", "mkv", "avi", "webm", "m4v"]
            let audioCount = urls.filter { audioExts.contains($0.pathExtension.lowercased()) }.count
            let videoCount = urls.filter { videoExts.contains($0.pathExtension.lowercased()) }.count
            if audioCount > 0 && videoCount == 0 { return "音频" }
            if videoCount > 0 && audioCount == 0 { return "视频" }
            return "影音"
        case "folders":
            return "目录"
        case "other":
            return "其他"
        default:
            if title.contains("软件") || title.contains("安装") { return "软件" }
            if title.contains("压缩") { return "压缩" }
            if title.contains("截图") { return "截图" }
            if title.contains("图片") || title.contains("设计") || title.contains("视觉") { return "图片" }
            if title.contains("文档") || title.contains("报告") || title.contains("资料") { return "文档" }
            if title.contains("代码") || title.contains("工程") { return "代码" }
            if title.contains("票据") || title.contains("财务") || title.contains("发票") { return "票据" }
            if title.contains("影音") || title.contains("视频") || title.contains("音频") { return "影音" }
            if title.contains("目录") || title.contains("文件夹") { return "目录" }
            let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.count <= 2 && !clean.isEmpty { return clean }
            return "归档"
        }
    }

    public init(
        id: String,
        title: String,
        subtitle: String,
        symbolName: String,
        suggestedFolderName: String,
        urls: [URL],
        totalBytes: Int64
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.suggestedFolderName = suggestedFolderName
        self.urls = urls
        self.totalBytes = totalBytes
    }
}

public struct RelationEdge: Identifiable, Sendable, Equatable {
    public let targetURL: URL
    public let targetName: String
    public let affinity: Double
    public let relationLabel: String

    public var id: String { targetURL.path }

    public init(targetURL: URL, targetName: String, affinity: Double, relationLabel: String) {
        self.targetURL = targetURL
        self.targetName = targetName
        self.affinity = max(0, min(1, affinity))
        self.relationLabel = relationLabel
    }
}

public struct FolderBrief: Sendable, Equatable {
    public let directoryURL: URL
    public let summaryText: String
    public let totalCount: Int
    public let recentCount: Int
    public let visualDuplicateHintCount: Int
    public let topCategories: [(label: String, count: Int)]

    public static func == (lhs: FolderBrief, rhs: FolderBrief) -> Bool {
        lhs.directoryURL == rhs.directoryURL && lhs.summaryText == rhs.summaryText && lhs.totalCount == rhs.totalCount && lhs.recentCount == rhs.recentCount
            && lhs.visualDuplicateHintCount == rhs.visualDuplicateHintCount && lhs.topCategories.count == rhs.topCategories.count
            && zip(lhs.topCategories, rhs.topCategories).allSatisfy { $0.label == $1.label && $0.count == $1.count }
    }

    public init(
        directoryURL: URL,
        summaryText: String,
        totalCount: Int,
        recentCount: Int,
        visualDuplicateHintCount: Int,
        topCategories: [(label: String, count: Int)]
    ) {
        self.directoryURL = directoryURL
        self.summaryText = summaryText
        self.totalCount = totalCount
        self.recentCount = recentCount
        self.visualDuplicateHintCount = visualDuplicateHintCount
        self.topCategories = topCategories
    }
}

public struct DuplicateGroup: Identifiable, Sendable, Equatable {
    public enum GroupKind: String, Sendable {
        case exactByte
        case visualSimilar

        public var localizedTitle: String {
            switch self {
            case .exactByte: return GotooAIL10n.text("enum.duplicateGroupKind.exactByte", defaultValue: "Exact Byte Match")
            case .visualSimilar: return GotooAIL10n.text("enum.duplicateGroupKind.visualSimilar", defaultValue: "Visually Similar")
            }
        }
    }

    public struct Item: Identifiable, Sendable, Equatable {
        public let url: URL
        public let sizeBytes: Int64
        public let pixelWidth: Int
        public let pixelHeight: Int
        public let createdAt: Date
        public let similarity: Double
        public let isRecommendedKeeper: Bool
        public var selectedForTrash: Bool

        public var id: String { url.path }

        public init(
            url: URL,
            sizeBytes: Int64,
            pixelWidth: Int = 0,
            pixelHeight: Int = 0,
            createdAt: Date = Date(),
            similarity: Double = 1.0,
            isRecommendedKeeper: Bool,
            selectedForTrash: Bool
        ) {
            self.url = url
            self.sizeBytes = sizeBytes
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.createdAt = createdAt
            self.similarity = similarity
            self.isRecommendedKeeper = isRecommendedKeeper
            self.selectedForTrash = selectedForTrash
        }
    }

    public let id: UUID
    public let kind: GroupKind
    public let title: String
    public var items: [Item]

    public init(id: UUID = UUID(), kind: GroupKind, title: String, items: [Item]) {
        self.id = id
        self.kind = kind
        self.title = title
        self.items = items
    }
}

// MARK: - 自然语言智能收件箱规则

public enum WatchActionKind: String, Codable, Sendable {
    case moveToFolder
    case renameAndMove
    case addFinderTag
    case moveToTrash
}

public struct WatchRuleAST: Codable, Sendable, Equatable {
    public var extensions: [String] = []
    public var nameKeywords: [String] = []
    public var contentKeywords: [String] = []
    public var minAgeDays: Int?
    public var minSizeBytes: Int64?
    public var actionKind: WatchActionKind = .moveToFolder
    public var destinationTemplate: String = "~/Documents/Sorted/{YYYY}"
    public var renameTemplate: String?
    public var tagName: String?

    public init(
        extensions: [String] = [],
        nameKeywords: [String] = [],
        contentKeywords: [String] = [],
        minAgeDays: Int? = nil,
        minSizeBytes: Int64? = nil,
        actionKind: WatchActionKind = .moveToFolder,
        destinationTemplate: String = "~/Documents/Sorted/{YYYY}",
        renameTemplate: String? = nil,
        tagName: String? = nil
    ) {
        self.extensions = extensions
        self.nameKeywords = nameKeywords
        self.contentKeywords = contentKeywords
        self.minAgeDays = minAgeDays
        self.minSizeBytes = minSizeBytes
        self.actionKind = actionKind
        self.destinationTemplate = destinationTemplate
        self.renameTemplate = renameTemplate
        self.tagName = tagName
    }
}

public enum RuleExecutionMode: String, CaseIterable, LegacyRawValueDecodable {
    case reviewFirst
    case autoWithJournal

    public static let legacyRawValues: [String: Self] = [
        "进入待审收件箱": .reviewFirst,
        "进入审批收件箱": .reviewFirst,
        "自动执行并记账": .autoWithJournal,
        "自动执行并记录日志": .autoWithJournal,
    ]

    public var localizedTitle: String {
        switch self {
        case .reviewFirst: return GotooAIL10n.text("enum.ruleExecutionMode.reviewFirst", defaultValue: "Send to Review Inbox")
        case .autoWithJournal: return GotooAIL10n.text("enum.ruleExecutionMode.autoWithJournal", defaultValue: "Auto-Execute with Journal")
        }
    }
}

public struct WatchRule: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var name: String
    public var naturalPrompt: String
    public var watchDirectory: String
    public var ast: WatchRuleAST
    public var executionMode: RuleExecutionMode
    public var isEnabled: Bool
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        naturalPrompt: String,
        watchDirectory: String,
        ast: WatchRuleAST,
        executionMode: RuleExecutionMode = .reviewFirst,
        isEnabled: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.naturalPrompt = naturalPrompt
        self.watchDirectory = watchDirectory
        self.ast = ast
        self.executionMode = executionMode
        self.isEnabled = isEnabled
        self.createdAt = createdAt
    }
}

public struct PendingInboxItem: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let ruleID: UUID
    public let ruleName: String
    public let matchedURL: URL
    public let proposedPlan: AIActionPlan
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        ruleID: UUID,
        ruleName: String,
        matchedURL: URL,
        proposedPlan: AIActionPlan,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.matchedURL = matchedURL
        self.proposedPlan = proposedPlan
        self.createdAt = createdAt
    }
}
