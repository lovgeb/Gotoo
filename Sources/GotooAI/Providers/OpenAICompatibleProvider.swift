import Foundation

/// 零第三方依赖 URLSession OpenAI 兼容客户端（支持本机 Ollama / MLX / LM Studio 与可选 BYOK 云端）。
public struct OpenAICompatibleProvider: AIPlanningProvider {

    public let providerID: String
    public let displayName: String
    public let isCloud: Bool
    public let baseURL: String
    public let modelName: String
    public let apiKey: String?

    public init(
        providerID: String,
        displayName: String,
        isCloud: Bool,
        baseURL: String,
        modelName: String,
        apiKey: String?
    ) {
        self.providerID = providerID
        self.displayName = displayName
        self.isCloud = isCloud
        self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.modelName = modelName
        self.apiKey = apiKey
    }

    private static let localSession = URLSession(
        configuration: .ephemeral,
        delegate: LoopbackSafeRedirectDelegate(isCloud: false),
        delegateQueue: nil
    )

    private static let cloudSession = URLSession(
        configuration: .ephemeral,
        delegate: LoopbackSafeRedirectDelegate(isCloud: true),
        delegateQueue: nil
    )

    private var urlSession: URLSession {
        isCloud ? Self.cloudSession : Self.localSession
    }

    public static func isAllowedRedirect(from originalURL: URL?, to targetURL: URL?, isCloud: Bool) -> Bool {
        guard let targetURL else { return false }
        if isCloud {
            guard targetURL.scheme?.lowercased() == "https",
                  let host = targetURL.host,
                  !host.isEmpty else {
                return false
            }
            return true
        }
        guard PrivacyGuard.isLoopbackEndpoint(targetURL.absoluteString),
              let origHost = normalizedHost(of: originalURL),
              let nextHost = normalizedHost(of: targetURL),
              origHost == nextHost else {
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
              !host.isEmpty else {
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

        for probeURL in probeCandidates {
            var req = URLRequest(url: probeURL)
            req.timeoutInterval = 0.8
            do {
                let (_, resp) = try await urlSession.data(for: req)
                if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    return AIProviderAvailability(isAvailable: true, displayName: displayName, reason: "本地模型服务在线 (\(modelName))")
                }
            } catch {
                continue
            }
        }
        return AIProviderAvailability(isAvailable: false, displayName: displayName, reason: "未检测到运行中的本地模型服务")
    }

    public func proposeOrganizationPlan(_ request: AIPlanningRequest) async throws -> AIActionPlan {
        let compactArray: [[String: String]] = request.files.prefix(45).map { f in
            let ocr = f.ocrSnippet.map { String($0.prefix(90)).replacingOccurrences(of: "\n", with: " ") } ?? ""
            return [
                "path": f.path,
                "kind": f.kind,
                "ocr": ocr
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
                "ocr": String((f.ocrSnippet ?? "").prefix(80))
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
              !host.isEmpty else {
            throw NSError(domain: "GotooAI", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的 Chat Completions URL"])
        }
        if isCloud {
            guard url.scheme?.lowercased() == "https" else {
                throw NSError(domain: "GotooAI", code: 400, userInfo: [NSLocalizedDescriptionKey: "云端模型接口仅允许通过 HTTPS 加密传输"])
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
                    ["role": "user", "content": user]
                ]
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
              let jsonData = Self.extractJSONObjectData(from: content) else {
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
           let innerRange = Range(match.range(at: 1), in: cleaned) {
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
                  rawName != ".." else {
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

private final class LoopbackSafeRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let isCloud: Bool

    init(isCloud: Bool) {
        self.isCloud = isCloud
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if OpenAICompatibleProvider.isAllowedRedirect(
            from: task.originalRequest?.url,
            to: request.url,
            isCloud: isCloud
        ) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}
