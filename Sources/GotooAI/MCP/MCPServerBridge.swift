import Darwin
import Foundation

/// 纯 Swift 零依赖 Model Context Protocol (MCP) 服务端：
/// 支持 `--mcp-stdio` JSON-RPC 2.0，让外部 AI Agent 安全查询 Gotoo 本地多模态索引、
/// 读取活动工作区与暂存架上下文，并将变更方案以 Ghost-Diff 待审计划投递给 Gotoo 窗口。
public final class MCPServerBridge: @unchecked Sendable {

    public struct WorkspaceContextSnapshot: Codable, Sendable {
        public var updatedAt: Date
        public var activeDirectory: String
        public var selectedPaths: [String]
        public var stashPaths: [String]
        public var openDirectories: [String]

        public init(
            updatedAt: Date = Date(),
            activeDirectory: String = "",
            selectedPaths: [String] = [],
            stashPaths: [String] = [],
            openDirectories: [String] = []
        ) {
            self.updatedAt = updatedAt
            self.activeDirectory = activeDirectory
            self.selectedPaths = selectedPaths
            self.stashPaths = stashPaths
            self.openDirectories = openDirectories
        }
    }

    public static var defaultSupportDirectory: URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Gotoo", isDirectory: true)
    }

    public static var defaultContextURL: URL {
        defaultSupportDirectory.appendingPathComponent("workspace-context.json")
    }

    public static var defaultPendingPlansDirectory: URL {
        defaultSupportDirectory.appendingPathComponent("PendingPlans", isDirectory: true)
    }

    public static var defaultSettingsURL: URL {
        defaultSupportDirectory.appendingPathComponent("settings.json")
    }

    private struct SettingsFileStamp: Equatable {
        let modDate: Date?
        let fileSize: UInt64?
        let fileNumber: UInt64?
    }

    private let indexStore: SemanticIndexStore
    private let contextURL: URL
    private let pendingPlansDir: URL
    private let settingsURL: URL?
    private let settingsLock = NSLock()
    private var cachedSettings: AISettings
    private var lastSettingsStamp: SettingsFileStamp?

    public init(
        indexStore: SemanticIndexStore,
        contextURL: URL = MCPServerBridge.defaultContextURL,
        pendingPlansDir: URL = MCPServerBridge.defaultPendingPlansDirectory,
        settings: AISettings = AISettings(),
        settingsURL: URL? = nil
    ) {
        self.indexStore = indexStore
        self.contextURL = contextURL
        self.pendingPlansDir = pendingPlansDir
        self.settingsURL = settingsURL
        if let settingsURL, let loaded = Self.loadPersistedAISettingsIfPresent(from: settingsURL) {
            self.cachedSettings = loaded
            self.lastSettingsStamp = Self.readSettingsStamp(at: settingsURL)
        } else {
            self.cachedSettings = settings
            self.lastSettingsStamp = settingsURL.flatMap { Self.readSettingsStamp(at: $0) }
        }
    }

    public static func runDefaultStdio() async {
        guard let db = try? SQLiteDatabase(url: SQLiteDatabase.defaultDatabaseURL) else {
            return
        }
        let store = SemanticIndexStore(database: db)
        let settingsURL = defaultSettingsURL
        let loadedSettings = loadPersistedAISettings(from: settingsURL)
        let bridge = MCPServerBridge(indexStore: store, settings: loadedSettings, settingsURL: settingsURL)
        await bridge.runStdioLoop()
    }

    private static func readSettingsStamp(at url: URL) -> SettingsFileStamp? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        let modDate = attrs[.modificationDate] as? Date
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value
        let fileNumber = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
        return SettingsFileStamp(modDate: modDate, fileSize: fileSize, fileNumber: fileNumber)
    }

    private static func loadPersistedAISettingsIfPresent(from settingsURL: URL) -> AISettings? {
        guard let data = try? Data(contentsOf: settingsURL),
            let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let aiDict = raw["ai"],
            let aiData = try? JSONSerialization.data(withJSONObject: aiDict),
            let ai = try? JSONDecoder().decode(AISettings.self, from: aiData)
        else {
            return nil
        }
        return ai
    }

    private static func loadPersistedAISettings(from settingsURL: URL = defaultSettingsURL) -> AISettings {
        loadPersistedAISettingsIfPresent(from: settingsURL) ?? AISettings()
    }

    private func currentSettings() -> AISettings {
        settingsLock.lock()
        defer { settingsLock.unlock() }
        guard let settingsURL else {
            return cachedSettings
        }
        let stamp = Self.readSettingsStamp(at: settingsURL)
        if stamp != lastSettingsStamp {
            lastSettingsStamp = stamp
            if let reloaded = Self.loadPersistedAISettingsIfPresent(from: settingsURL) {
                cachedSettings = reloaded
            }
        }
        return cachedSettings
    }

    public func runStdioLoop() async {
        let stdinFD = STDIN_FILENO
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)

        while true {
            let n = Darwin.read(stdinFD, &chunk, chunk.count)
            if n > 0 {
                buffer.append(chunk, count: n)
                while let msg = Self.extractNextMessage(from: &buffer) {
                    let trimmed = msg.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty { continue }
                    if let response = await handleJSONLine(trimmed.framingPayload),
                        let outData = response.data(using: .utf8)
                    {
                        do {
                            if msg.usesContentLength {
                                let header = "Content-Length: \(outData.count)\r\n\r\n"
                                try FileHandle.standardOutput.write(contentsOf: Data(header.utf8))
                                try FileHandle.standardOutput.write(contentsOf: outData)
                            } else {
                                try FileHandle.standardOutput.write(contentsOf: outData)
                                try FileHandle.standardOutput.write(contentsOf: Data("\n".utf8))
                            }
                            fflush(stdout)
                        } catch {
                            return
                        }
                    }
                }
            } else if n == 0 {
                let remaining = String(data: buffer, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !remaining.isEmpty,
                    let response = await handleJSONLine(remaining),
                    let outData = response.data(using: .utf8)
                {
                    try? FileHandle.standardOutput.write(contentsOf: outData)
                    try? FileHandle.standardOutput.write(contentsOf: Data("\n".utf8))
                    fflush(stdout)
                }
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
    }

    struct FramedMessage: Sendable, Equatable {
        let framingPayload: String
        let usesContentLength: Bool

        func trimmingCharacters(in set: CharacterSet) -> FramedMessage {
            FramedMessage(framingPayload: framingPayload.trimmingCharacters(in: set), usesContentLength: usesContentLength)
        }

        var isEmpty: Bool { framingPayload.isEmpty }
    }

    static func extractNextMessage(from buffer: inout Data) -> FramedMessage? {
        while let first = buffer.first, first == UInt8(ascii: "\r") || first == UInt8(ascii: "\n") || first == UInt8(ascii: " ") || first == UInt8(ascii: "\t")
        {
            buffer.removeFirst()
        }
        guard !buffer.isEmpty else { return nil }

        let prefixBytes = Array(buffer.prefix(16))
        if let prefixStr = String(bytes: prefixBytes, encoding: .ascii),
            prefixStr.lowercased().hasPrefix("content-length:")
        {
            let crlfSep = Data("\r\n\r\n".utf8)
            let lfSep = Data("\n\n".utf8)
            let headerRange = buffer.range(of: crlfSep) ?? buffer.range(of: lfSep)
            guard let headerRange else { return nil }
            let headerStr = String(data: buffer[buffer.startIndex..<headerRange.lowerBound], encoding: .utf8) ?? ""
            var contentLength: Int?
            for line in headerStr.components(separatedBy: .newlines) {
                let parts = line.split(separator: ":", maxSplits: 1)
                if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                    contentLength = Int(parts[1].trimmingCharacters(in: .whitespaces))
                }
            }
            guard let length = contentLength, length >= 0 else {
                buffer.removeSubrange(buffer.startIndex..<headerRange.upperBound)
                return nil
            }
            let bodyStart = headerRange.upperBound
            guard buffer.count - (bodyStart - buffer.startIndex) >= length else {
                return nil
            }
            let bodyEnd = bodyStart + length
            let payload = String(data: buffer[bodyStart..<bodyEnd], encoding: .utf8) ?? ""
            buffer.removeSubrange(buffer.startIndex..<bodyEnd)
            return FramedMessage(framingPayload: payload, usesContentLength: true)
        }

        guard let nlIndex = buffer.firstIndex(of: UInt8(ascii: "\n")) else {
            return nil
        }
        let lineData = buffer[buffer.startIndex..<nlIndex]
        let payload = String(data: lineData, encoding: .utf8) ?? ""
        buffer.removeSubrange(buffer.startIndex...nlIndex)
        return FramedMessage(framingPayload: payload, usesContentLength: false)
    }

    public func handleJSONLine(_ line: String) async -> String? {
        guard let data = line.data(using: .utf8),
            let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return encodeError(id: nil, code: -32700, message: "Parse error: Invalid JSON")
        }

        let id = req["id"]
        guard let method = req["method"] as? String else {
            // 客户端发回给服务端的 Response（含 result 或 error）直接忽略
            if req["result"] != nil || req["error"] != nil {
                return nil
            }
            return encodeError(id: id, code: -32600, message: "Invalid Request: missing method")
        }

        // JSON-RPC 2.0 通知（无 id）禁止返回任何响应
        let isNotification = (id == nil || id is NSNull)
        let params = (req["params"] as? [String: Any]) ?? [:]

        switch method {
        case "notifications/initialized", "notifications/cancelled":
            return nil

        case "ping":
            return isNotification ? nil : encodeResult(id: id, result: [:])

        case "initialize":
            if isNotification { return nil }
            let clientVersion = (params["protocolVersion"] as? String) ?? "2024-11-05"
            let negotiatedVersion = (clientVersion == "2024-11-05" || clientVersion == "2025-03-26") ? clientVersion : "2024-11-05"
            let result: [String: Any] = [
                "protocolVersion": negotiatedVersion,
                "capabilities": [
                    "tools": ["listChanged": false],
                    "resources": ["subscribe": false, "listChanged": false],
                ],
                "serverInfo": [
                    "name": "gotoo-mcp",
                    "version": "1.1.0",
                ],
            ]
            return encodeResult(id: id, result: result)

        case "tools/list":
            return isNotification ? nil : encodeResult(id: id, result: ["tools": Self.toolDefinitions])

        case "tools/call":
            let name = (params["name"] as? String) ?? ""
            let args = (params["arguments"] as? [String: Any]) ?? [:]
            let resp = await handleToolCall(id: id, name: name, args: args)
            return isNotification ? nil : resp

        case "resources/list":
            if isNotification { return nil }
            let resources: [[String: Any]] = [
                [
                    "uri": "gotoo://workspace/active",
                    "name": "Active Workspace Context",
                    "description": "Gotoo 当前活动目录、选中文件与打开标签列表",
                    "mimeType": "application/json",
                ],
                [
                    "uri": "gotoo://workspace/stash",
                    "name": "Stash Shelf",
                    "description": "用户在 Gotoo 暂存架中手工框选的文件列表",
                    "mimeType": "application/json",
                ],
            ]
            return encodeResult(id: id, result: ["resources": resources])

        case "resources/read":
            if isNotification { return nil }
            let uri = (params["uri"] as? String) ?? ""
            return handleResourceRead(id: id, uri: uri)

        default:
            if isNotification { return nil }
            return encodeError(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private static let emptyIndexedRootsPolicyError = "安全策略拒绝：未配置任何允许的索引根目录（indexedRoots 为空）"
    private static var outOfScopeDirectoryPolicyError: String {
        GotooAIL10n.text(
            "mcp.policy.outOfScopeDirectory",
            defaultValue: "Policy rejected: directory is outside allowed indexedRoots or matches privacy ignore rules"
        )
    }
    private static let maxSemanticSearchLimit = 200

    internal static func isProtectedByPrivacyOrIgnore(_ url: URL, settings: AISettings, isDirectory: Bool = false) -> Bool {
        let std = url.standardizedFileURL
        let res = url.resolvingSymlinksInPath().standardizedFileURL
        let stdDir = isDirectory ? std : std.deletingLastPathComponent()
        let resDir = isDirectory ? res : res.deletingLastPathComponent()
        var ignore = PrivacyGuard.loadGotooIgnore(around: stdDir)
        if resDir.path != stdDir.path {
            ignore.append(contentsOf: PrivacyGuard.loadGotooIgnore(around: resDir))
        }
        return PrivacyGuard.isSensitive(url: url, customPatterns: settings.customIgnorePatterns, ignorePatterns: ignore)
    }

    private func handleToolCall(id: Any?, name: String, args: [String: Any]) async -> String? {
        switch name {
        case "gotoo_search_semantic":
            return await handleSemanticSearchWithMetrics(id: id, args: args).response

        case "gotoo_get_workspace_context":
            let snap = loadWorkspaceSnapshot()
            let txt = stringifyCodable(snap) ?? "{}"
            return encodeToolText(id: id, text: txt, isError: false)

        case "gotoo_propose_file_plan":
            return handleProposeFilePlanWithMetrics(id: id, args: args).response

        default:
            return encodeError(id: id, code: -32602, message: "Unknown tool: \(name)")
        }
    }

    internal func handleSemanticSearchWithMetrics(
        id: Any?,
        args: [String: Any]
    ) async -> (response: String?, metrics: PrivacyGuard.BatchEvaluationContext.Metrics) {
        let activeSettings = currentSettings()
        let query = ((args["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return (
                encodeError(id: id, code: -32602, message: "Missing required parameter: query"),
                PrivacyGuard.BatchEvaluationContext.Metrics()
            )
        }
        let allowedRootURLs = PrivacyGuard.allowedRootURLs(from: activeSettings)
        guard !allowedRootURLs.isEmpty else {
            return (
                encodeToolText(
                    id: id,
                    text: Self.emptyIndexedRootsPolicyError,
                    isError: true
                ),
                PrivacyGuard.BatchEvaluationContext.Metrics()
            )
        }
        let dirStr = (args["directory"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawLimit = (args["limit"] as? Int) ?? 20
        let limit = max(1, min(Self.maxSemanticSearchLimit, rawLimit))
        let scopeURL = dirStr.flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        }
        var privacyContext = PrivacyGuard.BatchEvaluationContext(
            settings: activeSettings,
            allowedRoots: allowedRootURLs
        )
        if let scopeURL {
            guard privacyContext.isWithinAllowedRoots(scopeURL),
                !privacyContext.isSensitive(url: scopeURL, isDirectory: true)
            else {
                return (
                    encodeToolText(
                        id: id,
                        text: Self.outOfScopeDirectoryPolicyError,
                        isError: true
                    ),
                    privacyContext.metrics
                )
            }
        }
        let rawHits = await indexStore.search(
            query: query,
            scopeDirectory: scopeURL,
            limit: Self.maxSemanticSearchLimit
        )
        var hits: [SemanticIndexStore.SearchHit] = []
        hits.reserveCapacity(min(limit, rawHits.count))
        for hit in rawHits {
            if privacyContext.isWithinAllowedRoots(hit.url),
                !privacyContext.isSensitive(url: hit.url)
            {
                hits.append(hit)
                if hits.count == limit {
                    break
                }
            }
        }
        let payload: [[String: Any]] = hits.map {
            [
                "path": $0.url.path,
                "name": $0.fileName,
                "kind": $0.kind,
                "reason": $0.matchReason,
                "snippet": $0.snippet,
            ]
        }
        let txt = stringifyJSON(["query": query, "count": payload.count, "hits": payload])
        return (encodeToolText(id: id, text: txt, isError: false), privacyContext.metrics)
    }

    internal func handleProposeFilePlanWithMetrics(
        id: Any?,
        args: [String: Any]
    ) -> (response: String?, metrics: PrivacyGuard.BatchEvaluationContext.Metrics) {
        let activeSettings = currentSettings()
        let title = (args["title"] as? String) ?? "外部 Agent 文件建议"
        let summary = (args["summary"] as? String) ?? "由外部 MCP Agent 提交，待人类 Ghost-Diff 审批"
        let clientName = (args["client_name"] as? String) ?? "MCP Agent"
        guard let rawOps = args["operations"] as? [[String: Any]], !rawOps.isEmpty else {
            return (
                encodeToolText(id: id, text: "operations 不能为空", isError: true),
                PrivacyGuard.BatchEvaluationContext.Metrics()
            )
        }

        let allowedRootURLs = PrivacyGuard.allowedRootURLs(from: activeSettings)
        guard !allowedRootURLs.isEmpty else {
            return (
                encodeToolText(
                    id: id,
                    text: Self.emptyIndexedRootsPolicyError,
                    isError: true
                ),
                PrivacyGuard.BatchEvaluationContext.Metrics()
            )
        }

        var privacyContext = PrivacyGuard.BatchEvaluationContext(
            settings: activeSettings,
            allowedRoots: allowedRootURLs
        )
        var ops: [AIFileOperation] = []
        var rejectedSensitive = 0
        var rejectedOutOfScope = 0

        for item in rawOps {
            let kindStr = (item["kind"] as? String) ?? ""
            guard let kind = AIFileOperationKind(rawValue: kindStr) else {
                return (
                    encodeToolText(
                        id: id,
                        text: "安全策略拒绝未知或高危操作类型：\(kindStr)（仅允许 createDirectory/move/rename/moveToTrash/updateFinderTags/updateFinderComment）",
                        isError: true
                    ),
                    privacyContext.metrics
                )
            }
            let src = (item["source_path"] as? String).flatMap {
                $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
            }
            let dst = (item["destination_path"] as? String).flatMap {
                $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath)
            }

            if let src, privacyContext.isSensitive(url: src) {
                rejectedSensitive += 1
                continue
            }
            if let dst, privacyContext.isSensitive(url: dst) {
                rejectedSensitive += 1
                continue
            }
            if let src, !privacyContext.isWithinAllowedRoots(src) {
                rejectedOutOfScope += 1
                continue
            }
            if let dst, !privacyContext.isWithinAllowedRoots(dst) {
                rejectedOutOfScope += 1
                continue
            }

            let tags = (item["tags"] as? [String]) ?? []
            let comment = item["comment"] as? String
            let payloadList: [String] = (kind == .updateFinderComment && comment != nil) ? [comment ?? ""] : tags
            let rationale = (item["rationale"] as? String) ?? "MCP Agent 提议"
            ops.append(
                AIFileOperation(
                    kind: kind,
                    sourceURL: src,
                    destinationURL: dst,
                    commentOrTags: payloadList,
                    rationale: rationale,
                    confidence: 0.9,
                    isApproved: true
                ))
        }

        let plan = PrivacyGuard.validatePlan(
            AIActionPlan(
                origin: .mcpAgent(clientName: clientName),
                title: title,
                summary: summary,
                providerName: clientName,
                isCloudSuggestion: false,
                operations: ops
            ),
            context: &privacyContext
        )

        guard !plan.operations.isEmpty else {
            return (
                encodeToolText(
                    id: id,
                    text: "计划未生成任何可执行项（被隐私护栏过滤 \(rejectedSensitive) 项，越出工作区过滤 \(rejectedOutOfScope) 项，或源文件不存在）",
                    isError: true
                ),
                privacyContext.metrics
            )
        }

        do {
            try FileManager.default.createDirectory(at: pendingPlansDir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            encoder.dateEncodingStrategy = .iso8601
            let outURL = pendingPlansDir.appendingPathComponent("\(plan.id.uuidString).json")
            try encoder.encode(plan).write(to: outURL, options: .atomic)
            let resp = stringifyJSON([
                "status": "pending_human_approval",
                "plan_id": plan.id.uuidString,
                "accepted_operations": plan.operations.count,
                "rejected_sensitive": rejectedSensitive,
                "rejected_out_of_scope": rejectedOutOfScope,
                "staged_file": outURL.path,
            ])
            return (encodeToolText(id: id, text: resp, isError: false), privacyContext.metrics)
        } catch {
            let mapped = UserFacingErrorCore.map(
                error,
                action: GotooAIL10n.text("mcp.action.writePendingQueue", defaultValue: "Write pending approval queue")
            )
            return (encodeToolText(id: id, text: mapped.message, isError: true), privacyContext.metrics)
        }
    }

    private func handleResourceRead(id: Any?, uri: String) -> String? {
        let snap = loadWorkspaceSnapshot()
        let body: String
        switch uri {
        case "gotoo://workspace/active":
            body = stringifyCodable(snap) ?? "{}"
        case "gotoo://workspace/stash":
            body = stringifyJSON(["stash_paths": snap.stashPaths])
        default:
            return encodeError(id: id, code: -32002, message: "Resource not found: \(uri)")
        }
        return encodeResult(
            id: id,
            result: [
                "contents": [
                    ["uri": uri, "mimeType": "application/json", "text": body]
                ]
            ])
    }

    private func loadWorkspaceSnapshot() -> WorkspaceContextSnapshot {
        guard let data = try? Data(contentsOf: contextURL) else {
            return WorkspaceContextSnapshot()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(WorkspaceContextSnapshot.self, from: data)) ?? WorkspaceContextSnapshot()
    }

    private func encodeToolText(id: Any?, text: String, isError: Bool) -> String? {
        encodeResult(
            id: id,
            result: [
                "content": [["type": "text", "text": text]],
                "isError": isError,
            ])
    }

    private func encodeResult(id: Any?, result: Any) -> String? {
        var obj: [String: Any] = ["jsonrpc": "2.0", "result": result]
        if let id { obj["id"] = id }
        return serializeJSON(obj)
    }

    private func encodeError(id: Any?, code: Int, message: String) -> String? {
        var obj: [String: Any] = [
            "jsonrpc": "2.0",
            "error": ["code": code, "message": message],
        ]
        obj["id"] = id ?? NSNull()
        return serializeJSON(obj)
    }

    private func stringifyJSON(_ dict: [String: Any]) -> String {
        serializeJSON(dict) ?? "{}"
    }

    private func stringifyCodable<T: Encodable>(_ val: T) -> String? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        enc.dateEncodingStrategy = .iso8601
        guard let d = try? enc.encode(val) else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private func serializeJSON(_ obj: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static var toolDefinitions: [[String: Any]] {
        [
            [
                "name": "gotoo_search_semantic",
                "description": "Search Gotoo's local multimodal semantic index (OCR text, filenames, PDF contents, visual embeddings).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Natural language or keyword query"],
                        "directory": ["type": "string", "description": "Optional directory scope path"],
                        "limit": ["type": "integer", "description": "Maximum results (default 20)"],
                    ],
                    "required": ["query"],
                ],
            ],
            [
                "name": "gotoo_get_workspace_context",
                "description": "Read the user's current active directory, selected entries, open tabs, and Stash Shelf items in Gotoo.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:],
                ],
            ],
            [
                "name": "gotoo_propose_file_plan",
                "description":
                    "Submit a structured file organization/rename plan to Gotoo's human-in-the-loop Ghost-Diff Staging Canvas for approval. Never mutates disk without user confirmation.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "title": ["type": "string"],
                        "summary": ["type": "string"],
                        "client_name": ["type": "string"],
                        "operations": [
                            "type": "array",
                            "items": [
                                "type": "object",
                                "properties": [
                                    "kind": [
                                        "type": "string",
                                        "enum": ["createDirectory", "move", "rename", "moveToTrash", "updateFinderTags", "updateFinderComment"],
                                    ],
                                    "source_path": ["type": "string"],
                                    "destination_path": ["type": "string"],
                                    "tags": ["type": "array", "items": ["type": "string"]],
                                    "comment": ["type": "string"],
                                    "rationale": ["type": "string"],
                                ],
                                "required": ["kind", "rationale"],
                            ],
                        ],
                    ],
                    "required": ["title", "operations"],
                ],
            ],
        ]
    }
}
