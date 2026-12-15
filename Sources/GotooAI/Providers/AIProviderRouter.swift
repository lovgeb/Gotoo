import Foundation

public struct AIRenameRoutingResult: Sendable, Equatable {
    public let suggestions: [AIRenameSuggestion]
    public let providerName: String
    public let isCloudSuggestion: Bool
    public let fallbackReason: String?
    public let attemptedProviders: [String]

    public init(
        suggestions: [AIRenameSuggestion],
        providerName: String,
        isCloudSuggestion: Bool = false,
        fallbackReason: String? = nil,
        attemptedProviders: [String] = []
    ) {
        self.suggestions = suggestions
        self.providerName = providerName
        self.isCloudSuggestion = isCloudSuggestion
        self.fallbackReason = fallbackReason
        self.attemptedProviders = attemptedProviders
    }
}

/// 分层智能路由器：依据用户隐私等级与偏好，在 Apple 端侧 FoundationModels / 本地 Ollama / 授权 BYOK 云端 / 离线规则引擎之间智能选择并自动回退。
/// 每次返回规划强制经 `PrivacyGuard.validatePlan` 二次净化。
public final class AIProviderRouter: Sendable {

    private let deterministic = DeterministicPlanner()
    private let appleProvider = AppleFoundationProvider()

    public init() {}

    public func buildProviders(settings: AISettings, cloudAPIKey: String?) -> [any AIPlanningProvider] {
        let isLocalHost = PrivacyGuard.isLoopbackEndpoint(settings.ollamaBaseURL)
        let localOpenAI: OpenAICompatibleProvider?
        if isLocalHost {
            localOpenAI = OpenAICompatibleProvider(
                providerID: "local-openai",
                displayName: "本地模型",
                isCloud: false,
                baseURL: settings.ollamaBaseURL,
                modelName: settings.ollamaModel,
                apiKey: nil
            )
        } else if settings.privacyMode == .hybridOptIn {
            localOpenAI = OpenAICompatibleProvider(
                providerID: "local-openai",
                displayName: "本地模型",
                isCloud: true,
                baseURL: settings.ollamaBaseURL,
                modelName: settings.ollamaModel,
                apiKey: nil
            )
        } else {
            localOpenAI = nil
        }

        let cloudOpenAI = OpenAICompatibleProvider(
            providerID: "cloud-byok",
            displayName: "云端模型 (BYOK)",
            isCloud: true,
            baseURL: settings.cloudBaseURL,
            modelName: settings.cloudModel,
            apiKey: cloudAPIKey
        )

        switch settings.providerPreference {
        case .appleOnDevice:
            return [appleProvider, deterministic]
        case .localOpenAICompatible:
            if let localOpenAI {
                return [localOpenAI, deterministic]
            }
            return [deterministic]
        case .cloudBYOK:
            if settings.privacyMode == .hybridOptIn {
                return [cloudOpenAI, appleProvider, deterministic]
            }
            var list: [any AIPlanningProvider] = [appleProvider]
            if let localOpenAI {
                list.append(localOpenAI)
            }
            list.append(deterministic)
            return list
        case .auto:
            var list: [any AIPlanningProvider] = [appleProvider]
            if let localOpenAI {
                list.append(localOpenAI)
            }
            if settings.privacyMode == .hybridOptIn, let cloudAPIKey, !cloudAPIKey.isEmpty {
                list.append(cloudOpenAI)
            }
            list.append(deterministic)
            return list
        }
    }

    private func preChainSkips(for settings: AISettings) -> (attempted: [String], reasons: [String]) {
        var attempted: [String] = []
        var reasons: [String] = []
        let isLocalHost = PrivacyGuard.isLoopbackEndpoint(settings.ollamaBaseURL)
        if settings.providerPreference == .localOpenAICompatible && !isLocalHost && settings.privacyMode == .strictLocal {
            attempted.append("本地模型")
            reasons.append("本地模型：仅限本地模式禁止非回环地址")
        } else if settings.providerPreference == .cloudBYOK && settings.privacyMode != .hybridOptIn {
            attempted.append("云端模型 (BYOK)")
            reasons.append("云端模型 (BYOK)：当前为仅限本地模式，已阻止云端调用")
        }
        return (attempted, reasons)
    }

    public func planOrganization(
        request: AIPlanningRequest,
        settings: AISettings,
        cloudAPIKey: String? = nil
    ) async -> AIActionPlan {
        let chain = buildProviders(settings: settings, cloudAPIKey: cloudAPIKey)
        let pre = preChainSkips(for: settings)
        return await planOrganization(
            request: request,
            providers: chain,
            settings: settings,
            initialAttemptedProviders: pre.attempted,
            initialFailureReasons: pre.reasons
        )
    }

    public func planOrganization(
        request: AIPlanningRequest,
        providers chain: [any AIPlanningProvider],
        settings: AISettings,
        initialAttemptedProviders: [String] = [],
        initialFailureReasons: [String] = []
    ) async -> AIActionPlan {
        let candidateURLs = request.files.map { URL(fileURLWithPath: $0.path) }
        var attemptedProviders = initialAttemptedProviders
        var failureReasons = initialFailureReasons

        for provider in chain {
            let isDeterministic = (provider.providerID == deterministic.providerID)
            if !isDeterministic && !attemptedProviders.contains(provider.displayName) {
                attemptedProviders.append(provider.displayName)
            }
            if provider.isCloud && !PrivacyGuard.canSendToCloud(urls: candidateURLs, settings: settings) {
                let reason = settings.privacyMode != .hybridOptIn ? "仅限本地模式禁止云端调用" : "目录包含敏感文件，已阻止发送至云端"
                failureReasons.append("\(provider.displayName)：\(reason)")
                continue
            }
            let avail = await provider.availability()
            guard avail.isAvailable else {
                if !isDeterministic {
                    failureReasons.append("\(provider.displayName)：\(avail.reason)")
                }
                continue
            }
            do {
                let raw = try await provider.proposeOrganizationPlan(request)
                var validated = PrivacyGuard.validatePlan(raw, settings: settings, allowedRoot: request.targetDirectory)
                if !validated.operations.isEmpty || isDeterministic {
                    validated.attemptedProviders = attemptedProviders
                    if isDeterministic && !failureReasons.isEmpty {
                        validated.fallbackReason = failureReasons.joined(separator: "；")
                    }
                    return validated
                }
                failureReasons.append("\(provider.displayName)：未生成有效可执行操作")
            } catch {
                let desc = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                failureReasons.append("\(provider.displayName)：\(desc.isEmpty ? "调用失败" : desc)")
                continue
            }
        }

        let fallback =
            (try? await deterministic.proposeOrganizationPlan(request))
            ?? AIActionPlan(origin: request.origin, title: request.intent, summary: "无可规划条目", operations: [])
        var validated = PrivacyGuard.validatePlan(fallback, settings: settings, allowedRoot: request.targetDirectory)
        validated.attemptedProviders = attemptedProviders
        if !failureReasons.isEmpty {
            validated.fallbackReason = failureReasons.joined(separator: "；")
        }
        return validated
    }

    public func suggestRenames(
        files: [FileContextSummary],
        pattern: String,
        settings: AISettings,
        cloudAPIKey: String? = nil
    ) async -> [AIRenameSuggestion] {
        let result = await suggestRenamesWithDiagnostics(
            files: files,
            pattern: pattern,
            settings: settings,
            cloudAPIKey: cloudAPIKey
        )
        return result.suggestions
    }

    public func suggestRenamesWithDiagnostics(
        files: [FileContextSummary],
        pattern: String,
        settings: AISettings,
        cloudAPIKey: String? = nil
    ) async -> AIRenameRoutingResult {
        let chain = buildProviders(settings: settings, cloudAPIKey: cloudAPIKey)
        let pre = preChainSkips(for: settings)
        return await suggestRenamesWithDiagnostics(
            files: files,
            pattern: pattern,
            providers: chain,
            settings: settings,
            initialAttemptedProviders: pre.attempted,
            initialFailureReasons: pre.reasons
        )
    }

    public func suggestRenamesWithDiagnostics(
        files: [FileContextSummary],
        pattern: String,
        providers chain: [any AIPlanningProvider],
        settings: AISettings,
        initialAttemptedProviders: [String] = [],
        initialFailureReasons: [String] = []
    ) async -> AIRenameRoutingResult {
        let candidateURLs = files.map { URL(fileURLWithPath: $0.path) }
        var triedDeterministic = false
        var attemptedProviders = initialAttemptedProviders
        var failureReasons = initialFailureReasons

        for provider in chain {
            let isDeterministic = (provider.providerID == deterministic.providerID)
            if isDeterministic {
                triedDeterministic = true
            } else if !attemptedProviders.contains(provider.displayName) {
                attemptedProviders.append(provider.displayName)
            }
            if provider.isCloud && !PrivacyGuard.canSendToCloud(urls: candidateURLs, settings: settings) {
                let reason = settings.privacyMode != .hybridOptIn ? "仅限本地模式禁止云端调用" : "目录包含敏感文件，已阻止发送至云端"
                failureReasons.append("\(provider.displayName)：\(reason)")
                continue
            }
            let avail = await provider.availability()
            guard avail.isAvailable else {
                if !isDeterministic {
                    failureReasons.append("\(provider.displayName)：\(avail.reason)")
                }
                continue
            }
            do {
                let items = try await provider.suggestSemanticRenames(files: files, pattern: pattern)
                let safeItems = items.filter { sug in
                    let ignore = PrivacyGuard.loadGotooIgnore(around: sug.sourceURL.deletingLastPathComponent())
                    return !PrivacyGuard.isSensitive(url: sug.sourceURL, customPatterns: settings.customIgnorePatterns, ignorePatterns: ignore)
                }
                if !safeItems.isEmpty {
                    return AIRenameRoutingResult(
                        suggestions: safeItems,
                        providerName: provider.displayName,
                        isCloudSuggestion: provider.isCloud,
                        fallbackReason: (isDeterministic && !failureReasons.isEmpty) ? failureReasons.joined(separator: "；") : nil,
                        attemptedProviders: attemptedProviders
                    )
                }
                if !isDeterministic {
                    failureReasons.append("\(provider.displayName)：未生成有效重命名建议")
                }
            } catch {
                let desc = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                failureReasons.append("\(provider.displayName)：\(desc.isEmpty ? "调用失败" : desc)")
                continue
            }
        }
        let fallbackSuggestions: [AIRenameSuggestion] =
            triedDeterministic
            ? []
            : ((try? await deterministic.suggestSemanticRenames(files: files, pattern: pattern)) ?? [])
        return AIRenameRoutingResult(
            suggestions: fallbackSuggestions,
            providerName: deterministic.displayName,
            isCloudSuggestion: false,
            fallbackReason: failureReasons.isEmpty ? nil : failureReasons.joined(separator: "；"),
            attemptedProviders: attemptedProviders
        )
    }
}
