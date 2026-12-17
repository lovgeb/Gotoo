import Foundation

/// 零第三方依赖 URLSession OpenAI 兼容客户端（支持本机 Ollama / MLX / LM Studio 与可选 BYOK 云端）。
public struct OpenAICompatibleProvider: AIPlanningProvider {

    public let providerID: String
    public let displayName: String
    public let isCloud: Bool
    public let baseURL: String
    public let modelName: String
    public let apiKey: String?
    internal let sessionOverride: URLSession?

    internal static var httpSession: URLSession { cloudSession }

    public init(
        providerID: String,
        displayName: String,
        isCloud: Bool,
        baseURL: String,
        modelName: String,
        apiKey: String?
    ) {
        self.init(
            providerID: providerID,
            displayName: displayName,
            isCloud: isCloud,
            baseURL: baseURL,
            modelName: modelName,
            apiKey: apiKey,
            sessionOverride: nil
        )
    }

    internal init(
        providerID: String,
        displayName: String,
        isCloud: Bool,
        baseURL: String,
        modelName: String,
        apiKey: String?,
        sessionOverride: URLSession?
    ) {
        self.providerID = providerID
        self.displayName = displayName
        self.isCloud = isCloud
        self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.modelName = modelName
        self.apiKey = apiKey
        self.sessionOverride = sessionOverride
    }

    private static let localSession = URLSession(
        configuration: .ephemeral,
        delegate: HTTPRedirectPolicyDelegate { sourceURL, _, request in
            isAllowedRedirect(from: sourceURL, to: request.url, isCloud: false) ? request : nil
        },
        delegateQueue: nil
    )

    private static let cloudSession = URLSession(
        configuration: .ephemeral,
        delegate: HTTPRedirectPolicyDelegate { sourceURL, responseURL, request in
            validatedCloudRedirectRequest(sourceURL: sourceURL, responseURL: responseURL, request: request)
        },
        delegateQueue: nil
    )

    private var urlSession: URLSession {
        if let sessionOverride { return sessionOverride }
        return isCloud ? Self.cloudSession : Self.localSession
    }

    internal static func validatedCloudRedirectRequest(
        sourceURL: URL?,
        responseURL: URL?,
        request: URLRequest
    ) -> URLRequest? {
        guard isAllowedRedirect(from: sourceURL, to: request.url, isCloud: true) else {
            return nil
        }
        let isSameOriginAsSource = HTTPRedirectPolicy.isSameOrigin(sourceURL, request.url)
        let isSameOriginAsResponse = responseURL.map { HTTPRedirectPolicy.isSameOrigin($0, request.url) } ?? true
        if !(isSameOriginAsSource && isSameOriginAsResponse),
            request.httpMethod?.uppercased() == "POST"
        {
            return nil
        }
        return request
    }

    public static func isAllowedRedirect(from originalURL: URL?, to targetURL: URL?, isCloud: Bool) -> Bool {
        guard let targetURL else { return false }
        if isCloud {
            guard targetURL.scheme?.lowercased() == "https",
                let host = targetURL.host,
                !host.isEmpty,
                !OutboundHostPolicy.isForbiddenHost(host),
                !OutboundHostPolicy.resolvesToForbiddenIP(host)
            else {
                return false
            }
            return true
        }
        guard PrivacyGuard.isLoopbackEndpoint(targetURL.absoluteString),
            let origHost = normalizedHost(of: originalURL),
            let nextHost = normalizedHost(of: targetURL),
            origHost == nextHost
        else {
            return false
        }
        return true
    }

    private static func normalizedHost(of url: URL?) -> String? {
        guard var host = url?.host, !host.isEmpty else { return nil }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        return host.lowercased()
    }

    public func availability() async -> AIProviderAvailability {
        guard let url = URL(string: baseURL),
            let host = url.host,
            !host.isEmpty
        else {
            return AIProviderAvailability(isAvailable: false, displayName: displayName, reason: "接口地址无效")
        }
        if isCloud {
            guard url.scheme?.lowercased() == "https" else {
                return AIProviderAvailability(
                    isAvailable: false,
                    displayName: displayName,
                    reason: "云端模型接口仅允许使用 HTTPS 加密连接"
                )
            }
            guard !OutboundHostPolicy.isForbiddenHost(host) else {
                return AIProviderAvailability(
                    isAvailable: false,
                    displayName: displayName,
                    reason: "云端模型接口禁止访问本机回环、内网或保留地址"
                )
            }
            if providerID == "cloud-byok" {
                let hasKey = !(apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                return AIProviderAvailability(
                    isAvailable: hasKey,
                    displayName: displayName,
                    reason: hasKey ? "已配置 BYOK API 密钥" : "未在偏好设置配置云端 API Key"
                )
            }
            return AIProviderAvailability(
                isAvailable: true,
                displayName: displayName,
                reason: "已配置 HTTPS 远程模型接口"
            )
        }

        guard PrivacyGuard.isLoopbackEndpoint(baseURL) else {
            return AIProviderAvailability(
                isAvailable: false,
                displayName: displayName,
                reason: "本地模型端点仅允许回环地址 (localhost / 127.0.0.1 / ::1)"
            )
        }

        // 本机 OpenAI 兼容服务端轻量探测（优先 /models 支持 Ollama / LM Studio / MLX / vLLM，失败再回退 Ollama /api/tags）
        var probeCandidates: [URL] = [url.appendingPathComponent("models")]
        if baseURL.hasSuffix("/v1"), let ollamaTags = URL(string: String(baseURL.dropLast(3)) + "/api/tags") {
            probeCandidates.append(ollamaTags)
        }

        let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        var serverResponded = false
        var sawParsedModelList = false

        for probeURL in probeCandidates {
            var req = URLRequest(url: probeURL)
            req.timeoutInterval = 0.8
            do {
                let (data, resp) = try await urlSession.data(for: req)
                if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    serverResponded = true
                    if let installedModels = Self.parseModelIDs(from: data) {
                        sawParsedModelList = true
                        if Self.isModelInstalled(trimmedModel, in: installedModels) {
                            return AIProviderAvailability(
                                isAvailable: true,
                                displayName: displayName,
                                reason: "本地模型服务在线 (\(trimmedModel))"
                            )
                        }
                    }
                }
            } catch {
                continue
            }
        }

        if serverResponded {
            if sawParsedModelList {
                return AIProviderAvailability(
                    isAvailable: false,
                    displayName: displayName,
                    reason: "本地模型服务在线，但未安装模型「\(trimmedModel)」"
                )
            }
            return AIProviderAvailability(
                isAvailable: true,
                displayName: displayName,
                reason: "本地模型服务在线 (\(trimmedModel))"
            )
        }
        return AIProviderAvailability(isAvailable: false, displayName: displayName, reason: "未检测到运行中的本地模型服务")
    }

    /// 仅在用户主动点击偏好设置中的「检测引擎」按钮时触发的远程 BYOK / HTTPS 接口按需连通性探测。
    /// 仅发送 `GET /models` 与 Bearer Token，严禁携带任何文件内容、文件名或 OCR 文本。
    public func probeRemoteAvailability() async -> AIProviderAvailability {
        guard let url = URL(string: baseURL),
            let host = url.host,
            !host.isEmpty
        else {
            return AIProviderAvailability(isAvailable: false, displayName: displayName, reason: "接口地址无效")
        }
        guard url.scheme?.lowercased() == "https" else {
            return AIProviderAvailability(
                isAvailable: false,
                displayName: displayName,
                reason: "云端模型接口仅允许使用 HTTPS 加密连接"
            )
        }
        guard !OutboundHostPolicy.isForbiddenHost(host),
            !OutboundHostPolicy.resolvesToForbiddenIP(host)
        else {
            return AIProviderAvailability(
                isAvailable: false,
                displayName: displayName,
                reason: "云端模型接口禁止访问本机回环、内网或保留地址"
            )
        }
        let trimmedKey = (apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if providerID == "cloud-byok" && trimmedKey.isEmpty {
            return AIProviderAvailability(
                isAvailable: false,
                displayName: displayName,
                reason: "未在偏好设置配置云端 API Key"
            )
        }

        let modelsURL = url.appendingPathComponent("models")
        var req = URLRequest(url: modelsURL)
        req.httpMethod = "GET"
        req.timeoutInterval = 5.0
        if !trimmedKey.isEmpty {
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }

        let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let (data, resp) = try await urlSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                return AIProviderAvailability(isAvailable: false, displayName: displayName, reason: "云端端点响应异常")
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return AIProviderAvailability(
                    isAvailable: false,
                    displayName: displayName,
                    reason: "鉴权失败 (HTTP \(http.statusCode))，请检查 API Key"
                )
            }
            guard (200..<300).contains(http.statusCode) else {
                return AIProviderAvailability(
                    isAvailable: false,
                    displayName: displayName,
                    reason: "云端端点返回 HTTP \(http.statusCode)"
                )
            }
            if let availableModels = Self.parseModelIDs(from: data), !availableModels.isEmpty {
                if Self.isModelInstalled(trimmedModel, in: availableModels) {
                    return AIProviderAvailability(
                        isAvailable: true,
                        displayName: displayName,
                        reason: "BYOK 云端已连接 (\(trimmedModel))"
                    )
                }
                return AIProviderAvailability(
                    isAvailable: false,
                    displayName: displayName,
                    reason: "云端接口在线，但未找到模型「\(trimmedModel)」"
                )
            }
            return AIProviderAvailability(
                isAvailable: true,
                displayName: displayName,
                reason: "BYOK 云端已连接 (\(trimmedModel))"
            )
        } catch {
            return AIProviderAvailability(
                isAvailable: false,
                displayName: displayName,
                reason: "云端端点不可达（\(error.localizedDescription)）"
            )
        }
    }

    public struct ModelDiscoveryResult: Sendable, Equatable {
        public let models: [String]
        public let errorMessage: String?

        public var isSuccess: Bool { errorMessage == nil }

        public init(models: [String], errorMessage: String? = nil) {
            self.models = models
            self.errorMessage = errorMessage
        }
    }

    /// 主动发现服务端可用模型列表：优先查询 `/models`，本地端点失败或为空时回退 Ollama `/api/tags`。
    /// 严格遵守现有回环地址、HTTPS 与外联宿主拦截规则。
    public func discoverModels() async -> ModelDiscoveryResult {
        guard let url = URL(string: baseURL),
            let host = url.host,
            !host.isEmpty
        else {
            return ModelDiscoveryResult(models: [], errorMessage: "接口地址无效")
        }

        let trimmedKey = (apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if isCloud {
            guard url.scheme?.lowercased() == "https" else {
                return ModelDiscoveryResult(models: [], errorMessage: "云端模型接口仅允许使用 HTTPS 加密连接")
            }
            guard !OutboundHostPolicy.isForbiddenHost(host),
                !OutboundHostPolicy.resolvesToForbiddenIP(host)
            else {
                return ModelDiscoveryResult(models: [], errorMessage: "云端模型接口禁止访问本机回环、内网或保留地址")
            }
            if providerID == "cloud-byok" && trimmedKey.isEmpty {
                return ModelDiscoveryResult(models: [], errorMessage: "未在偏好设置配置云端 API Key")
            }

            let modelsURL = url.appendingPathComponent("models")
            var req = URLRequest(url: modelsURL)
            req.httpMethod = "GET"
            req.timeoutInterval = 5.0
            if !trimmedKey.isEmpty {
                req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
            }

            do {
                let (data, resp) = try await urlSession.data(for: req)
                guard let http = resp as? HTTPURLResponse else {
                    return ModelDiscoveryResult(models: [], errorMessage: "云端端点响应异常")
                }
                if http.statusCode == 401 || http.statusCode == 403 {
                    return ModelDiscoveryResult(models: [], errorMessage: "鉴权失败 (HTTP \(http.statusCode))，请检查 API Key")
                }
                guard (200..<300).contains(http.statusCode) else {
                    return ModelDiscoveryResult(models: [], errorMessage: "云端端点返回 HTTP \(http.statusCode)")
                }
                guard let parsed = Self.parseModelIDs(from: data) else {
                    return ModelDiscoveryResult(models: [], errorMessage: "云端接口返回了无法解析的模型列表")
                }
                return ModelDiscoveryResult(models: Self.deduplicatedModels(parsed))
            } catch {
                return ModelDiscoveryResult(models: [], errorMessage: "云端端点不可达（\(error.localizedDescription)）")
            }
        }

        guard PrivacyGuard.isLoopbackEndpoint(baseURL) else {
            return ModelDiscoveryResult(models: [], errorMessage: "本地模型端点仅允许回环地址 (localhost / 127.0.0.1 / ::1)")
        }

        var probeCandidates: [URL] = [url.appendingPathComponent("models")]
        if baseURL.hasSuffix("/v1"), let ollamaTags = URL(string: String(baseURL.dropLast(3)) + "/api/tags") {
            probeCandidates.append(ollamaTags)
        } else if !baseURL.hasSuffix("/api/tags") {
            probeCandidates.append(url.appendingPathComponent("api/tags"))
        }

        var sawEmptyValidList = false
        var lastHTTPStatus: Int?
        var lastErrorDescription: String?

        for probeURL in probeCandidates {
            var req = URLRequest(url: probeURL)
            req.httpMethod = "GET"
            req.timeoutInterval = 3.0
            if !trimmedKey.isEmpty {
                req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
            }
            do {
                let (data, resp) = try await urlSession.data(for: req)
                guard let http = resp as? HTTPURLResponse else { continue }
                if (200..<300).contains(http.statusCode) {
                    if let parsed = Self.parseModelIDs(from: data) {
                        let cleaned = Self.deduplicatedModels(parsed)
                        if !cleaned.isEmpty {
                            return ModelDiscoveryResult(models: cleaned)
                        }
                        sawEmptyValidList = true
                    }
                } else {
                    lastHTTPStatus = http.statusCode
                }
            } catch {
                lastErrorDescription = error.localizedDescription
            }
        }

        if sawEmptyValidList {
            return ModelDiscoveryResult(models: [])
        }
        if let status = lastHTTPStatus {
            return ModelDiscoveryResult(models: [], errorMessage: "本地模型服务返回 HTTP \(status)")
        }
        if let desc = lastErrorDescription, !desc.isEmpty {
            return ModelDiscoveryResult(models: [], errorMessage: "未检测到运行中的本地模型服务（\(desc)）")
        }
        return ModelDiscoveryResult(models: [], errorMessage: "未检测到运行中的本地模型服务")
    }

    private static func deduplicatedModels(_ rawModels: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in rawModels {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    /// 解析 OpenAI `/models`（`data[].id`）与 Ollama `/api/tags`（`models[].name`）响应中的模型名称列表。
    public static func parseModelIDs(from data: Data) -> [String]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let dataArray = obj["data"] as? [[String: Any]] {
            return dataArray.compactMap { $0["id"] as? String }
        }
        if let modelsArray = obj["models"] as? [[String: Any]] {
            return modelsArray.compactMap { ($0["name"] as? String) ?? ($0["model"] as? String) }
        }
        return nil
    }

    /// 判断目标模型是否已存在于服务端返回的模型列表中（兼容 Ollama `:latest` 默认标签）。
    public static func isModelInstalled(_ targetModel: String, in installedModels: [String]) -> Bool {
        let target = targetModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty else { return false }
        let targetWithoutLatest = target.hasSuffix(":latest") ? String(target.dropLast(":latest".count)) : target
        let targetHasExplicitTag = target.contains(":") && !target.hasSuffix(":latest")

        for raw in installedModels {
            let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if candidate == target {
                return true
            }
            if !targetHasExplicitTag {
                if candidate == "\(targetWithoutLatest):latest" || candidate == targetWithoutLatest {
                    return true
                }
            }
        }
        return false
    }

    public func proposeOrganizationPlan(_ request: AIPlanningRequest) async throws -> AIActionPlan {
        let compactArray: [[String: String]] = request.files.prefix(45).map { f in
            let ocr = f.ocrSnippet.map { String($0.prefix(90)).replacingOccurrences(of: "\n", with: " ") } ?? ""
            return [
                "path": f.path,
                "kind": f.kind,
                "ocr": ocr,
            ]
        }
        let filesJSONData = (try? JSONSerialization.data(withJSONObject: compactArray, options: [.sortedKeys])) ?? Data("[]".utf8)
        let compactFiles = String(data: filesJSONData, encoding: .utf8) ?? "[]"

        let system = """
            You are Gotoo's macOS filesystem planner. Output ONLY strict JSON matching:
            {"summary":"string","operations":[{"op_kind":"createDirectory|move|rename|moveToTrash","source_path":"string","destination_path":"string","rationale":"short Chinese explanation","confidence":0.9}]}
            Never emit permanent delete or touch paths outside the target directory.
            """
        let user = """
            Target Directory: \(request.targetDirectory.path)
            Intent: \(request.intent)
            Files (JSON):
            \(compactFiles)
            """

        let contentData = try await sendChatCompletion(system: system, user: user)
        return try Self.decodePlanJSON(
            contentData,
            origin: request.origin,
            title: request.intent,
            providerName: "\(displayName) (\(modelName))",
            isCloud: isCloud
        )
    }

    public func suggestSemanticRenames(files: [FileContextSummary], pattern: String) async throws -> [AIRenameSuggestion] {
        let compactArray: [[String: String]] = files.prefix(35).map { f in
            [
                "source_path": f.path,
                "name": f.name,
                "ocr": String((f.ocrSnippet ?? "").prefix(80)),
            ]
        }
        let filesData = (try? JSONSerialization.data(withJSONObject: compactArray, options: [.sortedKeys])) ?? Data("[]".utf8)
        let compact = String(data: filesData, encoding: .utf8) ?? "[]"
        let system = """
            Output ONLY strict JSON:
            {"suggestions":[{"source_path":"...","new_name":"...","rationale":"..."}]}
            Preserve file extensions.
            """
        let user = "Pattern: \(pattern)\nFiles (JSON):\n\(compact)"
        let data = try await sendChatCompletion(system: system, user: user)
        let allowedPaths = Set(files.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        return try Self.decodeRenameJSON(data, allowedSourcePaths: allowedPaths)
    }

    private func sendChatCompletion(system: String, user: String) async throws -> Data {
        guard let url = URL(string: "\(baseURL)/chat/completions"),
            let host = url.host,
            !host.isEmpty
        else {
            throw NSError(domain: "GotooAI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Chat Completions URL"])
        }
        if isCloud {
            guard url.scheme?.lowercased() == "https" else {
                throw NSError(domain: "GotooAI", code: 400, userInfo: [NSLocalizedDescriptionKey: "云端模型接口仅允许通过 HTTPS 加密传输"])
            }
            guard !OutboundHostPolicy.isForbiddenHost(host),
                !OutboundHostPolicy.resolvesToForbiddenIP(host)
            else {
                throw NSError(domain: "GotooAI", code: 403, userInfo: [NSLocalizedDescriptionKey: "云端模型接口禁止访问本机回环、内网或保留地址"])
            }
        } else {
            guard PrivacyGuard.isLoopbackEndpoint(baseURL) else {
                throw NSError(domain: "GotooAI", code: 403, userInfo: [NSLocalizedDescriptionKey: "本地模型端点仅允许回环地址 (localhost / 127.0.0.1 / ::1)"])
            }
        }

        func performRequest(includeResponseFormat: Bool) async throws -> (Data, HTTPURLResponse?) {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = isCloud ? 45 : 60
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let apiKey, !apiKey.isEmpty {
                req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }

            var payload: [String: Any] = [
                "model": modelName,
                "temperature": 0.1,
                "messages": [
                    ["role": "system", "content": system],
                    ["role": "user", "content": user],
                ],
            ]
            if includeResponseFormat {
                payload["response_format"] = ["type": "json_object"]
            }
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, resp) = try await urlSession.data(for: req)
            return (data, resp as? HTTPURLResponse)
        }

        var (data, httpResp) = try await performRequest(includeResponseFormat: true)
        if let http = httpResp, http.statusCode == 400 {
            (data, httpResp) = try await performRequest(includeResponseFormat: false)
        }

        if let http = httpResp, !(200..<300).contains(http.statusCode) {
            let errBody = (String(data: data, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let snippet = errBody.isEmpty ? "" : "：\(String(errBody.prefix(160)))"
            throw NSError(domain: "GotooAI", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "模型服务返回 HTTP \(http.statusCode)\(snippet)"])
        }

        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = obj["choices"] as? [[String: Any]],
            let message = choices.first?["message"] as? [String: Any],
            let content = message["content"] as? String,
            let jsonData = Self.extractJSONObjectData(from: content)
        else {
            throw NSError(domain: "GotooAI", code: 502, userInfo: [NSLocalizedDescriptionKey: "模型响应缺少合法 JSON 内容"])
        }
        return jsonData
    }
    private static let thinkTagRegex = try? NSRegularExpression(pattern: #"<think>[\s\S]*?</think>"#, options: [.caseInsensitive])
    private static let codeFenceRegex = try? NSRegularExpression(pattern: #"```(?:json)?\s*([\s\S]*?)```"#, options: [.caseInsensitive])

    public static func extractJSONObjectData(from text: String) -> Data? {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 1. 剥离推理模型 <think>...</think> 思考段
        if let thinkRE = thinkTagRegex {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = thinkRE.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 2. 提取 Markdown 代码块（兼容单行 ```json {...}``` 与多行块）
        if let fenceRE = codeFenceRegex,
            let match = fenceRE.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)),
            let innerRange = Range(match.range(at: 1), in: cleaned)
        {
            cleaned = String(cleaned[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 3. 按 JSON 字符串语法配对花括号提取首个完整 JSON 对象
        if let balanced = extractFirstBalancedJSONObject(in: cleaned) {
            return balanced.data(using: .utf8)
        }
        return cleaned.data(using: .utf8)
    }

    private static func extractFirstBalancedJSONObject(in text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var idx = start
        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(text[start...idx])
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    // MARK: - 共享结构化输出解码器（AppleFoundationProvider 与 OpenAICompatibleProvider 共用）

    public static func decodePlanJSON(
        _ data: Data,
        origin: PlanOrigin,
        title: String,
        providerName: String,
        isCloud: Bool
    ) throws -> AIActionPlan {
        struct RawOp: Decodable {
            let op_kind: String
            let source_path: String?
            let destination_path: String?
            let rationale: String?
            let confidence: Double?
        }
        struct RawPlan: Decodable {
            let summary: String?
            let operations: [RawOp]
        }

        let raw = try JSONDecoder().decode(RawPlan.self, from: data)
        let ops: [AIFileOperation] = raw.operations.compactMap { item in
            guard let kind = AIFileOperationKind(rawValue: item.op_kind) else { return nil }
            let src = item.source_path.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            let dst = item.destination_path.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            return AIFileOperation(
                kind: kind,
                sourceURL: src,
                destinationURL: dst,
                rationale: item.rationale ?? "AI 推荐调整",
                confidence: item.confidence ?? 0.85
            )
        }
        return AIActionPlan(
            origin: origin,
            title: title,
            summary: raw.summary ?? "AI 结构化建议（共 \(ops.count) 项）",
            providerName: providerName,
            isCloudSuggestion: isCloud,
            operations: ops
        )
    }

    public static func decodeRenameJSON(_ data: Data, allowedSourcePaths: Set<String>? = nil) throws -> [AIRenameSuggestion] {
        struct RawItem: Decodable {
            let source_path: String
            let new_name: String
            let rationale: String?
        }
        struct RawList: Decodable {
            let suggestions: [RawItem]
        }
        let decoded = try JSONDecoder().decode(RawList.self, from: data)
        return decoded.suggestions.compactMap { item in
            let srcURL = URL(fileURLWithPath: item.source_path).standardizedFileURL
            if let allowedSourcePaths, !allowedSourcePaths.contains(srcURL.path) {
                return nil
            }
            let rawName = item.new_name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawName.isEmpty,
                !rawName.contains("/"),
                !rawName.contains("\0"),
                rawName != ".",
                rawName != ".."
            else {
                return nil
            }
            let origExt = srcURL.pathExtension
            var finalName = URL(fileURLWithPath: rawName).lastPathComponent
            if !origExt.isEmpty && (finalName as NSString).pathExtension.lowercased() != origExt.lowercased() {
                finalName += ".\(origExt)"
            }
            guard !finalName.isEmpty, finalName != ".", finalName != ".." else { return nil }
            return AIRenameSuggestion(
                sourceURL: srcURL,
                suggestedName: finalName,
                rationale: item.rationale ?? "AI 语义重命名",
                confidence: 0.88
            )
        }
    }
}
