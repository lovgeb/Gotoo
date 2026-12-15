import Foundation
#if canImport(FoundationModels)
    import FoundationModels
#endif

/// Apple 原生端侧 FoundationModels 适配器（`#available(macOS 26.0, *)`）。
/// 采用运行时 `DynamicGenerationSchema` + `GenerationSchema` 约束结构化输出，
/// 避免依赖无完整 Xcode 环境（纯 Command Line Tools）可能缺失的宏插件。
public struct AppleFoundationProvider: AIPlanningProvider {

    public let providerID = "apple-foundation"
    public let displayName = "Apple 端侧智能 (FoundationModels)"
    public let isCloud = false

    public init() {}

    public func availability() async -> AIProviderAvailability {
        #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                let model = SystemLanguageModel.default
                if model.isAvailable {
                    return AIProviderAvailability(isAvailable: true, displayName: displayName, reason: "Apple 端侧语言模型已就绪")
                }
                return AIProviderAvailability(isAvailable: false, displayName: displayName, reason: "系统端侧模型当前未激活或正在下载")
            }
        #endif
        return AIProviderAvailability(isAvailable: false, displayName: displayName, reason: "需要 macOS 26.0+ 及启用 Apple Intelligence")
    }

    public func proposeOrganizationPlan(_ request: AIPlanningRequest) async throws -> AIActionPlan {
        #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                let model = SystemLanguageModel.default
                guard model.isAvailable else {
                    throw NSError(domain: "GotooAI", code: 2601, userInfo: [NSLocalizedDescriptionKey: "Apple 端侧模型不可用"])
                }

                let opSchema = DynamicGenerationSchema(
                    name: "FileOperation",
                    description: "单个安全文件变更步骤",
                    properties: [
                        .init(name: "op_kind", schema: DynamicGenerationSchema(name: "OpKind", anyOf: ["createDirectory", "move", "rename", "moveToTrash"])),
                        .init(name: "source_path", schema: DynamicGenerationSchema(type: String.self)),
                        .init(name: "destination_path", schema: DynamicGenerationSchema(type: String.self)),
                        .init(name: "rationale", schema: DynamicGenerationSchema(type: String.self)),
                        .init(name: "confidence", schema: DynamicGenerationSchema(type: Double.self)),
                    ]
                )

                let rootSchema = DynamicGenerationSchema(
                    name: "OrganizationPlan",
                    description: "结构化文件整理建议",
                    properties: [
                        .init(name: "summary", schema: DynamicGenerationSchema(type: String.self)),
                        .init(name: "operations", schema: DynamicGenerationSchema(arrayOf: opSchema, minimumElements: 0, maximumElements: 60)),
                    ]
                )

                let schema = try GenerationSchema(root: rootSchema, dependencies: [opSchema])
                let session = LanguageModelSession(
                    model: model,
                    instructions: "你是谨慎、精确的 macOS 文件整理规划器。严格只在目标目录内部规划文件夹与文件路径，只使用提供的真实 source_path。"
                )

                let compactFiles = request.files.prefix(40).map { f in
                    let ocr = f.ocrSnippet.map { String($0.prefix(80)).replacingOccurrences(of: "\n", with: " ") } ?? ""
                    return "- path: \(f.path) | kind: \(f.kind) | ocr: \(ocr)"
                }.joined(separator: "\n")

                let prompt = """
                    目标目录: \(request.targetDirectory.path)
                    用户意图: \(request.intent)
                    候选文件列表:
                    \(compactFiles)
                    """

                let response = try await session.respond(to: prompt, schema: schema)
                let jsonText = response.content.jsonString
                guard let data = jsonText.data(using: .utf8) else {
                    throw NSError(domain: "GotooAI", code: 2602, userInfo: [NSLocalizedDescriptionKey: "无法读取模型 JSON 输出"])
                }
                return try OpenAICompatibleProvider.decodePlanJSON(
                    data,
                    origin: request.origin,
                    title: request.intent,
                    providerName: displayName,
                    isCloud: false
                )
            }
        #endif
        throw NSError(domain: "GotooAI", code: 2600, userInfo: [NSLocalizedDescriptionKey: "系统不支持 FoundationModels"])
    }

    public func suggestSemanticRenames(files: [FileContextSummary], pattern: String) async throws -> [AIRenameSuggestion] {
        #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                let model = SystemLanguageModel.default
                guard model.isAvailable else {
                    throw NSError(domain: "GotooAI", code: 2601, userInfo: [NSLocalizedDescriptionKey: "Apple 端侧模型不可用"])
                }

                let itemSchema = DynamicGenerationSchema(
                    name: "RenameItem",
                    properties: [
                        .init(name: "source_path", schema: DynamicGenerationSchema(type: String.self)),
                        .init(name: "new_name", schema: DynamicGenerationSchema(type: String.self)),
                        .init(name: "rationale", schema: DynamicGenerationSchema(type: String.self)),
                    ]
                )
                let rootSchema = DynamicGenerationSchema(
                    name: "RenameList",
                    properties: [
                        .init(name: "suggestions", schema: DynamicGenerationSchema(arrayOf: itemSchema, minimumElements: 0, maximumElements: 50))
                    ]
                )
                let schema = try GenerationSchema(root: rootSchema, dependencies: [itemSchema])
                let session = LanguageModelSession(
                    model: model,
                    instructions: "根据文件名和 OCR 文本提取日期、主题或商户生成规范文件名，必须保留原有扩展名。"
                )

                let compact = files.prefix(30).map { "- \($0.path) (ocr: \($0.ocrSnippet?.prefix(80) ?? ""))" }.joined(separator: "\n")
                let prompt = "命名模板: \(pattern)\n文件列表:\n\(compact)"
                let response = try await session.respond(to: prompt, schema: schema)
                guard let data = response.content.jsonString.data(using: .utf8) else {
                    throw NSError(domain: "GotooAI", code: 2602, userInfo: [NSLocalizedDescriptionKey: "重命名输出解析失败"])
                }
                return try OpenAICompatibleProvider.decodeRenameJSON(data)
            }
        #endif
        throw NSError(domain: "GotooAI", code: 2600, userInfo: [NSLocalizedDescriptionKey: "系统不支持 FoundationModels"])
    }
}
