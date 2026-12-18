import Foundation

public typealias AIRenameRoutingResult = AIRenameResult

/// 分层智能路由器：依据用户隐私等级与偏好，在 Apple 端侧 FoundationModels / 本地 Ollama / 授权 BYOK 云端 / 离线规则引擎之间智能选择并自动回退。
/// 每次返回规划强制经 `PrivacyGuard.validatePlan` 二次净化。
public final class AIProviderRouter: Sendable {

    private let deterministic = DeterministicPlanner()
    private let appleProvider = AppleFoundationProvider()

    public init() {}

    private struct RequestPrivacySession: Sendable {
        var batchContext: PrivacyGuard.BatchEvaluationContext
        private var cachedHasAllowCloudPathRule: Bool?
        private var cachedCloudAccessEvaluation: PrivacyGuard.CloudAccessEvaluation?

        init(settings: AISettings) {
            self.batchContext = PrivacyGuard.BatchEvaluationContext(settings: settings)
        }

        mutating func hasAllowCloudPathRule(matching urls: [URL]) -> Bool {
            if let cached = cachedHasAllowCloudPathRule {
                return cached
            }
            let result = batchContext.hasAllowCloudPathRule(matching: urls)
            cachedHasAllowCloudPathRule = result
            return result
        }

        mutating func cloudAccessEvaluation(for urls: [URL]) -> PrivacyGuard.CloudAccessEvaluation {
            if let cached = cachedCloudAccessEvaluation {
                return cached
            }
            let result = batchContext.cloudAccessEvaluation(for: urls)
            cachedCloudAccessEvaluation = result
            return result
        }

        mutating func isSensitive(url: URL) -> Bool {
            batchContext.isSensitive(url: url)
        }
    }

    public func buildProviders(settings: AISettings, cloudAPIKey: String?, targetURLs: [URL] = []) -> [any AIPlanningProvider] {
        var privacySession = RequestPrivacySession(settings: settings)
        return buildProviders(
            settings: settings,
            cloudAPIKey: cloudAPIKey,
            targetURLs: targetURLs,
            privacySession: &privacySession
        )
    }

    private func buildProviders(
        settings: AISettings,
        cloudAPIKey: String?,
        targetURLs: [URL],
        privacySession: inout RequestPrivacySession
    ) -> [any AIPlanningProvider] {
        let isLocalHost = PrivacyGuard.isLoopbackEndpoint(settings.ollamaBaseURL)
        let cloudPolicyPermitted =
            (settings.privacyMode == .hybridOptIn)
            || (!targetURLs.isEmpty && privacySession.hasAllowCloudPathRule(matching: targetURLs))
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
        } else if cloudPolicyPermitted {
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
            if cloudPolicyPermitted {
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
            if cloudPolicyPermitted, let cloudAPIKey, !cloudAPIKey.isEmpty {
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
        await planOrganizationWithMetrics(
            request: request,
            settings: settings,
            cloudAPIKey: cloudAPIKey
        ).plan
    }

    internal func planOrganizationWithMetrics(
        request: AIPlanningRequest,
        settings: AISettings,
        cloudAPIKey: String? = nil
    ) async -> (plan: AIActionPlan, metrics: PrivacyGuard.BatchEvaluationContext.Metrics) {
        let candidateURLs = request.files.map { URL(fileURLWithPath: $0.path) }
        let policyURLs = candidateURLs.isEmpty ? [request.targetDirectory] : candidateURLs
        var privacySession = RequestPrivacySession(settings: settings)
        let chain = buildProviders(
            settings: settings,
            cloudAPIKey: cloudAPIKey,
            targetURLs: policyURLs,
            privacySession: &privacySession
        )
        return await planOrganization(
            request: request,
            providers: chain,
            settings: settings,
            policyURLs: policyURLs,
            initialAttemptedProviders: [],
            initialFailureReasons: [],
            privacySession: privacySession
        )
    }

    public func planOrganization(
        request: AIPlanningRequest,
        providers chain: [any AIPlanningProvider],
        settings: AISettings,
        initialAttemptedProviders: [String] = [],
        initialFailureReasons: [String] = []
    ) async -> AIActionPlan {
        await planOrganizationWithMetrics(
            request: request,
            providers: chain,
            settings: settings,
            initialAttemptedProviders: initialAttemptedProviders,
            initialFailureReasons: initialFailureReasons
        ).plan
    }

    internal func planOrganizationWithMetrics(
        request: AIPlanningRequest,
        providers chain: [any AIPlanningProvider],
        settings: AISettings,
        initialAttemptedProviders: [String] = [],
        initialFailureReasons: [String] = []
    ) async -> (plan: AIActionPlan, metrics: PrivacyGuard.BatchEvaluationContext.Metrics) {
        let candidateURLs = request.files.map { URL(fileURLWithPath: $0.path) }
        let policyURLs = candidateURLs.isEmpty ? [request.targetDirectory] : candidateURLs
        let privacySession = RequestPrivacySession(settings: settings)
        return await planOrganization(
            request: request,
            providers: chain,
            settings: settings,
            policyURLs: policyURLs,
            initialAttemptedProviders: initialAttemptedProviders,
            initialFailureReasons: initialFailureReasons,
            privacySession: privacySession
        )
    }

    private func planOrganization(
        request: AIPlanningRequest,
        providers chain: [any AIPlanningProvider],
        settings: AISettings,
        policyURLs: [URL],
        initialAttemptedProviders: [String],
        initialFailureReasons: [String],
        privacySession initialPrivacySession: RequestPrivacySession
    ) async -> (plan: AIActionPlan, metrics: PrivacyGuard.BatchEvaluationContext.Metrics) {
        var privacySession = initialPrivacySession
        var attemptedProviders = initialAttemptedProviders
        var failureReasons = initialFailureReasons
        var privacySkippedCount = 0

        if attemptedProviders.isEmpty && failureReasons.isEmpty {
            recordPreChainSkips(
                settings: settings,
                targetURLs: policyURLs,
                attemptedProviders: &attemptedProviders,
                failureReasons: &failureReasons,
                privacySkippedCount: &privacySkippedCount,
                privacySession: &privacySession
            )
        }

        for provider in chain {
            if Task.isCancelled {
                break
            }
            let isDeterministic = provider.providerID == deterministic.providerID
            if provider.isCloud {
                let evaluation = privacySession.cloudAccessEvaluation(for: policyURLs)
                if evaluation != .allowed {
                    if !attemptedProviders.contains(provider.displayName) {
                        attemptedProviders.append(provider.displayName)
                    }
                    if case .blockedBySensitiveFile(let count) = evaluation {
                        privacySkippedCount += count
                    } else {
                        privacySkippedCount += max(1, policyURLs.count)
                    }
                    failureReasons.append(Self.privacyBlockedReason(for: provider, evaluation: evaluation))
                    continue
                }
            }
            let avail = await provider.availability()
            if Task.isCancelled {
                break
            }
            guard avail.isAvailable else {
                if !isDeterministic && !attemptedProviders.contains(provider.displayName) {
                    attemptedProviders.append(provider.displayName)
                }
                if Self.shouldSurfaceUnavailableReason(provider: provider, settings: settings) {
                    failureReasons.append(Self.plainLanguageUnavailableReason(for: provider, availability: avail))
                }
                continue
            }
            if !isDeterministic && !attemptedProviders.contains(provider.displayName) {
                attemptedProviders.append(provider.displayName)
            }
            do {
                let raw = try await provider.proposeOrganizationPlan(request)
                var validated = PrivacyGuard.validatePlan(raw, settings: settings, allowedRoot: request.targetDirectory)
                if !validated.operations.isEmpty || isDeterministic {
                    validated.attemptedProviders = attemptedProviders
                    validated.privacySkippedCount += privacySkippedCount
                    if !failureReasons.isEmpty {
                        validated.fallbackReason = Self.formatFallbackBanner(
                            primaryReason: failureReasons[0],
                            activeProviderName: validated.providerName,
                            isDeterministic: isDeterministic
                        )
                    }
                    return (validated, privacySession.batchContext.metrics)
                }
                failureReasons.append("\(provider.displayName)未生成可执行的安全操作")
            } catch is CancellationError {
                break
            } catch {
                if Task.isCancelled {
                    break
                }
                failureReasons.append(Self.sanitizeProviderError(error, providerName: provider.displayName))
                continue
            }
        }

        if Task.isCancelled {
            let cancelledPlan = AIActionPlan(
                origin: request.origin,
                title: request.intent,
                summary: "规划已取消",
                providerName: deterministic.displayName,
                isCloudSuggestion: false,
                operations: [],
                fallbackReason: nil,
                attemptedProviders: attemptedProviders,
                privacySkippedCount: privacySkippedCount
            )
            return (cancelledPlan, privacySession.batchContext.metrics)
        }

        let fallback =
            (try? await deterministic.proposeOrganizationPlan(request))
            ?? AIActionPlan(
                origin: request.origin,
                title: request.intent,
                summary: "无可规划条目",
                providerName: deterministic.displayName,
                isCloudSuggestion: false,
                operations: []
            )
        var validated = PrivacyGuard.validatePlan(fallback, settings: settings, allowedRoot: request.targetDirectory)
        validated.attemptedProviders = attemptedProviders
        validated.privacySkippedCount += privacySkippedCount
        if !failureReasons.isEmpty {
            validated.fallbackReason = Self.formatFallbackBanner(
                primaryReason: failureReasons[0],
                activeProviderName: validated.providerName,
                isDeterministic: true
            )
        }
        return (validated, privacySession.batchContext.metrics)
    }

    public func suggestRenames(
        files: [FileContextSummary],
        pattern: String,
        settings: AISettings,
        cloudAPIKey: String? = nil
    ) async -> AIRenameResult {
        await suggestRenamesWithMetrics(
            files: files,
            pattern: pattern,
            settings: settings,
            cloudAPIKey: cloudAPIKey
        ).result
    }

    internal func suggestRenamesWithMetrics(
        files: [FileContextSummary],
        pattern: String,
        settings: AISettings,
        cloudAPIKey: String? = nil
    ) async -> (result: AIRenameRoutingResult, metrics: PrivacyGuard.BatchEvaluationContext.Metrics) {
        let candidateURLs = files.map { URL(fileURLWithPath: $0.path) }
        var privacySession = RequestPrivacySession(settings: settings)
        let chain = buildProviders(
            settings: settings,
            cloudAPIKey: cloudAPIKey,
            targetURLs: candidateURLs,
            privacySession: &privacySession
        )
        return await suggestRenamesWithDiagnostics(
            files: files,
            pattern: pattern,
            providers: chain,
            settings: settings,
            candidateURLs: candidateURLs,
            initialAttemptedProviders: [],
            initialFailureReasons: [],
            privacySession: privacySession
        )
    }

    public func suggestRenamesWithDiagnostics(
        files: [FileContextSummary],
        pattern: String,
        settings: AISettings,
        cloudAPIKey: String? = nil
    ) async -> AIRenameRoutingResult {
        await suggestRenames(files: files, pattern: pattern, settings: settings, cloudAPIKey: cloudAPIKey)
    }

    public func suggestRenamesWithDiagnostics(
        files: [FileContextSummary],
        pattern: String,
        providers chain: [any AIPlanningProvider],
        settings: AISettings,
        initialAttemptedProviders: [String] = [],
        initialFailureReasons: [String] = []
    ) async -> AIRenameRoutingResult {
        await suggestRenamesWithMetrics(
            files: files,
            pattern: pattern,
            providers: chain,
            settings: settings,
            initialAttemptedProviders: initialAttemptedProviders,
            initialFailureReasons: initialFailureReasons
        ).result
    }

    internal func suggestRenamesWithMetrics(
        files: [FileContextSummary],
        pattern: String,
        providers chain: [any AIPlanningProvider],
        settings: AISettings,
        initialAttemptedProviders: [String] = [],
        initialFailureReasons: [String] = []
    ) async -> (result: AIRenameRoutingResult, metrics: PrivacyGuard.BatchEvaluationContext.Metrics) {
        let candidateURLs = files.map { URL(fileURLWithPath: $0.path) }
        let privacySession = RequestPrivacySession(settings: settings)
        return await suggestRenamesWithDiagnostics(
            files: files,
            pattern: pattern,
            providers: chain,
            settings: settings,
            candidateURLs: candidateURLs,
            initialAttemptedProviders: initialAttemptedProviders,
            initialFailureReasons: initialFailureReasons,
            privacySession: privacySession
        )
    }

    private func suggestRenamesWithDiagnostics(
        files: [FileContextSummary],
        pattern: String,
        providers chain: [any AIPlanningProvider],
        settings: AISettings,
        candidateURLs: [URL],
        initialAttemptedProviders: [String],
        initialFailureReasons: [String],
        privacySession initialPrivacySession: RequestPrivacySession
    ) async -> (result: AIRenameRoutingResult, metrics: PrivacyGuard.BatchEvaluationContext.Metrics) {
        var privacySession = initialPrivacySession
        var triedDeterministic = false
        var attemptedProviders = initialAttemptedProviders
        var failureReasons = initialFailureReasons
        var privacySkippedCount = 0

        if attemptedProviders.isEmpty && failureReasons.isEmpty {
            recordPreChainSkips(
                settings: settings,
                targetURLs: candidateURLs,
                attemptedProviders: &attemptedProviders,
                failureReasons: &failureReasons,
                privacySkippedCount: &privacySkippedCount,
                privacySession: &privacySession
            )
        }

        for provider in chain {
            if Task.isCancelled {
                break
            }
            let isDeterministic = provider.providerID == deterministic.providerID
            if isDeterministic {
                triedDeterministic = true
            }
            if provider.isCloud {
                let evaluation = privacySession.cloudAccessEvaluation(for: candidateURLs)
                if evaluation != .allowed {
                    if !attemptedProviders.contains(provider.displayName) {
                        attemptedProviders.append(provider.displayName)
                    }
                    if case .blockedBySensitiveFile(let count) = evaluation {
                        privacySkippedCount += count
                    } else {
                        privacySkippedCount += max(1, candidateURLs.count)
                    }
                    failureReasons.append(Self.privacyBlockedReason(for: provider, evaluation: evaluation))
                    continue
                }
            }
            let avail = await provider.availability()
            if Task.isCancelled {
                break
            }
            guard avail.isAvailable else {
                if !isDeterministic && !attemptedProviders.contains(provider.displayName) {
                    attemptedProviders.append(provider.displayName)
                }
                if Self.shouldSurfaceUnavailableReason(provider: provider, settings: settings) {
                    failureReasons.append(Self.plainLanguageUnavailableReason(for: provider, availability: avail))
                }
                continue
            }
            if !isDeterministic && !attemptedProviders.contains(provider.displayName) {
                attemptedProviders.append(provider.displayName)
            }
            do {
                let items = try await provider.suggestSemanticRenames(files: files, pattern: pattern)
                var skippedHere = 0
                let safeItems = items.filter { sug in
                    let sensitive = privacySession.isSensitive(url: sug.sourceURL)
                    if sensitive {
                        skippedHere += 1
                    }
                    return !sensitive
                }
                if !safeItems.isEmpty || isDeterministic {
                    let activeName = Self.resolvedProviderDisplayName(provider: provider)
                    let reason =
                        failureReasons.isEmpty
                        ? nil
                        : Self.formatFallbackBanner(
                            primaryReason: failureReasons[0],
                            activeProviderName: activeName,
                            isDeterministic: isDeterministic
                        )
                    let result = AIRenameResult(
                        suggestions: safeItems,
                        providerName: activeName,
                        isCloudSuggestion: provider.isCloud,
                        fallbackReason: reason,
                        attemptedProviders: attemptedProviders,
                        privacySkippedCount: privacySkippedCount + skippedHere
                    )
                    return (result, privacySession.batchContext.metrics)
                }
                failureReasons.append("\(provider.displayName)未生成可用的重命名建议")
            } catch is CancellationError {
                break
            } catch {
                if Task.isCancelled {
                    break
                }
                failureReasons.append(Self.sanitizeProviderError(error, providerName: provider.displayName))
                continue
            }
        }

        if Task.isCancelled {
            let cancelledResult = AIRenameResult(
                suggestions: [],
                providerName: deterministic.displayName,
                isCloudSuggestion: false,
                fallbackReason: nil,
                attemptedProviders: attemptedProviders,
                privacySkippedCount: privacySkippedCount
            )
            return (cancelledResult, privacySession.batchContext.metrics)
        }

        let fallbackItems: [AIRenameSuggestion]
        if triedDeterministic {
            fallbackItems = []
        } else {
            fallbackItems = (try? await deterministic.suggestSemanticRenames(files: files, pattern: pattern)) ?? []
        }
        let reason =
            failureReasons.isEmpty
            ? nil
            : Self.formatFallbackBanner(
                primaryReason: failureReasons[0],
                activeProviderName: deterministic.displayName,
                isDeterministic: true
            )
        let result = AIRenameResult(
            suggestions: fallbackItems,
            providerName: deterministic.displayName,
            isCloudSuggestion: false,
            fallbackReason: reason,
            attemptedProviders: attemptedProviders,
            privacySkippedCount: privacySkippedCount
        )
        return (result, privacySession.batchContext.metrics)
    }

    // MARK: - 诊断与错误脱敏辅助

    private func recordPreChainSkips(
        settings: AISettings,
        targetURLs: [URL],
        attemptedProviders: inout [String],
        failureReasons: inout [String],
        privacySkippedCount: inout Int,
        privacySession: inout RequestPrivacySession
    ) {
        let cloudPolicyPermitted =
            (settings.privacyMode == .hybridOptIn)
            || (!targetURLs.isEmpty && privacySession.hasAllowCloudPathRule(matching: targetURLs))
        let isLocalHost = PrivacyGuard.isLoopbackEndpoint(settings.ollamaBaseURL)
        if !isLocalHost && !cloudPolicyPermitted
            && (settings.providerPreference == .localOpenAICompatible || settings.providerPreference == .auto)
        {
            attemptedProviders.append("本地模型")
            privacySkippedCount += 1
            failureReasons.append("本地模型端点非本机回环地址，严格隐私模式下已跳过")
        }
        if settings.providerPreference == .cloudBYOK && !cloudPolicyPermitted {
            attemptedProviders.append("云端模型 (BYOK)")
            privacySkippedCount += 1
            let eval = privacySession.cloudAccessEvaluation(for: targetURLs)
            if case .blockedByPathRule(let rulePath) = eval {
                let shortPath = (rulePath as NSString).abbreviatingWithTildeInPath
                failureReasons.append("路径权限规则（\(shortPath) 仅限本地 AI）已阻止发送至云端模型 (BYOK)")
            } else {
                failureReasons.append("当前为仅限本地隐私模式，已跳过云端模型 (BYOK)")
            }
        }
    }

    private static func privacyBlockedReason(
        for provider: any AIPlanningProvider,
        evaluation: PrivacyGuard.CloudAccessEvaluation
    ) -> String {
        switch evaluation {
        case .blockedBySensitiveFile:
            return "检测到受隐私保护文件，隐私护栏已阻止发送至\(provider.displayName)"
        case .blockedByPathRule(let rulePath):
            let shortPath = (rulePath as NSString).abbreviatingWithTildeInPath
            return "路径权限规则（\(shortPath) 仅限本地 AI）已阻止发送至\(provider.displayName)"
        case .blockedByGlobalLocalOnly, .allowed:
            return "当前为仅限本地隐私模式，已跳过\(provider.displayName)"
        }
    }

    private static func shouldSurfaceUnavailableReason(provider: any AIPlanningProvider, settings: AISettings) -> Bool {
        switch settings.providerPreference {
        case .appleOnDevice:
            return provider.providerID == "apple-foundation"
        case .localOpenAICompatible:
            return provider.providerID == "local-openai"
        case .cloudBYOK:
            return provider.providerID == "cloud-byok"
        case .auto:
            return provider.providerID == "local-openai" || provider.providerID == "cloud-byok"
        }
    }

    private static func plainLanguageUnavailableReason(
        for provider: any AIPlanningProvider,
        availability: AIProviderAvailability
    ) -> String {
        if provider.providerID == "local-openai" {
            return "Ollama 本地模型未连接"
        }
        if provider.providerID == "cloud-byok" {
            if availability.reason.contains("HTTPS") {
                return "云端模型接口需使用 HTTPS 加密连接"
            }
            if availability.reason.contains("密钥") || availability.reason.contains("Key") {
                return "云端模型未配置 API 密钥"
            }
            return "云端模型当前不可用"
        }
        if provider.providerID == "apple-foundation" {
            return "Apple 端侧智能当前不可用"
        }
        return "\(provider.displayName)当前不可用"
    }

    private static func resolvedProviderDisplayName(provider: any AIPlanningProvider) -> String {
        if let openAI = provider as? OpenAICompatibleProvider {
            return "\(openAI.displayName) (\(openAI.modelName))"
        }
        return provider.displayName
    }

    private static func formatFallbackBanner(
        primaryReason: String,
        activeProviderName: String,
        isDeterministic: Bool
    ) -> String {
        let target = isDeterministic ? "离线规则引擎" : activeProviderName
        return "\(primaryReason)，已自动切换至\(target)"
    }

    /// 将底层网络/解码/HTTP 异常转为简短可读中文提示，严禁泄露原始 HTTP 响应体、堆栈或 API 密钥。
    public static func sanitizeProviderError(_ error: Error, providerName: String) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return "\(providerName)请求超时"
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
                return "\(providerName)未连接或网络不可用"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
                return "\(providerName)安全连接校验失败"
            default:
                return "\(providerName)网络连接失败"
            }
        }
        let nsError = error as NSError
        if nsError.domain == "GotooAI" {
            switch nsError.code {
            case 401, 403:
                return "\(providerName)鉴权失败，请检查密钥或访问权限"
            case 400:
                return "\(providerName)请求参数或接口地址无效"
            case 429:
                return "\(providerName)请求过于频繁，请稍后重试"
            case 502:
                return "\(providerName)响应内容格式异常"
            case 500...599:
                return "\(providerName)服务暂时不可用 (HTTP \(nsError.code))"
            default:
                return "\(providerName)返回错误 (HTTP \(nsError.code))"
            }
        }
        if error is DecodingError {
            return "\(providerName)返回的数据格式无法解析"
        }
        let rawDesc = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = rawDesc.lowercased()
        if !rawDesc.isEmpty,
            rawDesc.count <= 80,
            !lower.contains("http"),
            !lower.contains("bearer"),
            !lower.contains("sk-"),
            !lower.contains("stack"),
            !lower.contains("api key"),
            !lower.contains("token"),
            !rawDesc.contains("{"),
            !rawDesc.contains("\n")
        {
            return "\(providerName)：\(rawDesc)"
        }
        return "\(providerName)调用失败"
    }
}
