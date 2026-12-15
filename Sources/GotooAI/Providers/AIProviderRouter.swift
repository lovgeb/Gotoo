import Foundation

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

    public func planOrganization(
        request: AIPlanningRequest,
        settings: AISettings,
        cloudAPIKey: String? = nil
    ) async -> AIActionPlan {
        let chain = buildProviders(settings: settings, cloudAPIKey: cloudAPIKey)
        let candidateURLs = request.files.map { URL(fileURLWithPath: $0.path) }

        for provider in chain {
            if provider.isCloud && !PrivacyGuard.canSendToCloud(urls: candidateURLs, settings: settings) {
                continue
            }
            let avail = await provider.availability()
            guard avail.isAvailable else { continue }
            do {
                let raw = try await provider.proposeOrganizationPlan(request)
                let validated = PrivacyGuard.validatePlan(raw, settings: settings, allowedRoot: request.targetDirectory)
                if !validated.operations.isEmpty || provider.providerID == deterministic.providerID {
                    return validated
                }
            } catch {
                continue
            }
        }

        let fallback =
            (try? await deterministic.proposeOrganizationPlan(request))
            ?? AIActionPlan(origin: request.origin, title: request.intent, summary: "无可规划条目", operations: [])
        return PrivacyGuard.validatePlan(fallback, settings: settings, allowedRoot: request.targetDirectory)
    }

    public func suggestRenames(
        files: [FileContextSummary],
        pattern: String,
        settings: AISettings,
        cloudAPIKey: String? = nil
    ) async -> [AIRenameSuggestion] {
        let chain = buildProviders(settings: settings, cloudAPIKey: cloudAPIKey)
        let candidateURLs = files.map { URL(fileURLWithPath: $0.path) }
        var triedDeterministic = false

        for provider in chain {
            if provider.providerID == deterministic.providerID {
                triedDeterministic = true
            }
            if provider.isCloud && !PrivacyGuard.canSendToCloud(urls: candidateURLs, settings: settings) {
                continue
            }
            let avail = await provider.availability()
            guard avail.isAvailable else { continue }
            do {
                let items = try await provider.suggestSemanticRenames(files: files, pattern: pattern)
                let safeItems = items.filter { sug in
                    let ignore = PrivacyGuard.loadGotooIgnore(around: sug.sourceURL.deletingLastPathComponent())
                    return !PrivacyGuard.isSensitive(url: sug.sourceURL, customPatterns: settings.customIgnorePatterns, ignorePatterns: ignore)
                }
                if !safeItems.isEmpty { return safeItems }
            } catch {
                continue
            }
        }
        if triedDeterministic { return [] }
        return (try? await deterministic.suggestSemanticRenames(files: files, pattern: pattern)) ?? []
    }
}
