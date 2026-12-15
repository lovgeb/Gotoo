import Foundation

public struct FileContextSummary: Codable, Sendable, Equatable {
    public let path: String
    public let name: String
    public let isDirectory: Bool
    public let kind: String
    public let sizeBytes: Int64
    public let modifiedAt: Date
    public let ocrSnippet: String?
    public let tags: [String]

    public init(
        path: String,
        name: String,
        isDirectory: Bool,
        kind: String,
        sizeBytes: Int64,
        modifiedAt: Date,
        ocrSnippet: String? = nil,
        tags: [String] = []
    ) {
        self.path = path
        self.name = name
        self.isDirectory = isDirectory
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
        self.ocrSnippet = ocrSnippet
        self.tags = tags
    }
}

public struct AIPlanningRequest: Sendable {
    public let intent: String
    public let targetDirectory: URL
    public let files: [FileContextSummary]
    public let origin: PlanOrigin

    public init(
        intent: String,
        targetDirectory: URL,
        files: [FileContextSummary],
        origin: PlanOrigin = .intentOmnibar
    ) {
        self.intent = intent
        self.targetDirectory = targetDirectory
        self.files = files
        self.origin = origin
    }
}

public struct AIRenameSuggestion: Codable, Sendable, Equatable {
    public let sourceURL: URL
    public let suggestedName: String
    public let rationale: String
    public let confidence: Double

    public init(sourceURL: URL, suggestedName: String, rationale: String, confidence: Double = 0.88) {
        self.sourceURL = sourceURL
        self.suggestedName = suggestedName
        self.rationale = rationale
        self.confidence = confidence
    }
}

public struct AIRenameResult: Codable, Sendable, Equatable {
    public let suggestions: [AIRenameSuggestion]
    public let providerName: String
    public let isCloudSuggestion: Bool
    public let fallbackReason: String?
    public let attemptedProviders: [String]
    public let privacySkippedCount: Int

    public init(
        suggestions: [AIRenameSuggestion],
        providerName: String = "Gotoo 本地规则语义引擎",
        isCloudSuggestion: Bool = false,
        fallbackReason: String? = nil,
        attemptedProviders: [String] = [],
        privacySkippedCount: Int = 0
    ) {
        self.suggestions = suggestions
        self.providerName = providerName
        self.isCloudSuggestion = isCloudSuggestion
        self.fallbackReason = fallbackReason
        self.attemptedProviders = attemptedProviders
        self.privacySkippedCount = privacySkippedCount
    }
}

public struct AIProviderAvailability: Sendable, Equatable {
    public let isAvailable: Bool
    public let displayName: String
    public let reason: String

    public init(isAvailable: Bool, displayName: String, reason: String) {
        self.isAvailable = isAvailable
        self.displayName = displayName
        self.reason = reason
    }
}

public protocol AIPlanningProvider: Sendable {
    var providerID: String { get }
    var displayName: String { get }
    var isCloud: Bool { get }
    func availability() async -> AIProviderAvailability
    func proposeOrganizationPlan(_ request: AIPlanningRequest) async throws -> AIActionPlan
    func suggestSemanticRenames(files: [FileContextSummary], pattern: String) async throws -> [AIRenameSuggestion]
}
