import Foundation

/// 声明式自动收件箱守护引擎：
/// - 确定性 AST 预过滤（99% 不匹配文件零 AI 开销）；
/// - 死循环保护（永不触发已在目标目录树内的文件）；
/// - 将匹配动作封装为可审阅的 `PendingInboxItem` + `AIActionPlan`，或按配置自动记入事务日志执行。
public final class AutoInboxEngine: Sendable {

    public static let transientDownloadExtensions: Set<String> = [
        "crdownload", "download", "part", "partial", "tmp",
    ]
    private static let sqlVariableChunkSize = 500

    private let db: SQLiteDatabase
    private let contentExtractor: @Sendable (URL) async -> ExtractedContent

    private struct NonMatchCacheEntry: Sendable {
        let fileSize: Int64
        let modifiedAt: Double
        let keywordsSignature: String
    }

    private enum MetadataMatchDecision {
        case rejected
        case matched
        case needsContentCheck
    }

    private struct CandidateFile: Sendable {
        let index: Int
        let stdURL: URL
        let resolvedURL: URL
        let modDate: Date
        let fileSize: Int64?
        let modifiedAt: Double?
        let hadCacheEntry: Bool
    }

    private struct ContentCheckResult: Sendable {
        let candidate: CandidateFile
        let matched: Bool
        let wasCancelled: Bool
    }

    public init(database: SQLiteDatabase) {
        self.db = database
        self.contentExtractor = { url in
            await ContentExtractor.extractAsync(url: url, includeVision: true)
        }
    }

    internal init(
        database: SQLiteDatabase,
        contentExtractor: @escaping @Sendable (URL) async -> ExtractedContent
    ) {
        self.db = database
        self.contentExtractor = contentExtractor
    }

    private func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }

    private func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    // MARK: - 规则 CRUD

    public func saveRule(_ rule: WatchRule) throws {
        let astJSON = String(data: try makeEncoder().encode(rule.ast), encoding: .utf8) ?? "{}"
        let keywordsSignature = Self.contentKeywordsSignature(rule.ast.contentKeywords)
        try db.inTransaction {
            try db.execute(
                """
                INSERT OR REPLACE INTO watch_rules
                (rule_id, name, natural_prompt, watch_dir, compiled_ast, execution_mode, enabled, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(rule.id.uuidString),
                    .text(rule.name),
                    .text(rule.naturalPrompt),
                    .text(rule.watchDirectory),
                    .text(astJSON),
                    .text(rule.executionMode.rawValue),
                    .int(rule.isEnabled ? 1 : 0),
                    .double(rule.createdAt.timeIntervalSince1970),
                ]
            )
            if rule.ast.contentKeywords.isEmpty {
                try db.execute(
                    "DELETE FROM auto_inbox_non_match_cache WHERE rule_id = ?;",
                    bindings: [.text(rule.id.uuidString)]
                )
            } else {
                try db.execute(
                    "DELETE FROM auto_inbox_non_match_cache WHERE rule_id = ? AND keywords_signature != ?;",
                    bindings: [.text(rule.id.uuidString), .text(keywordsSignature)]
                )
            }
        }
    }

    public func listRules() throws -> [WatchRule] {
        let dec = makeDecoder()
        return try db.query(
            """
            SELECT rule_id, name, natural_prompt, watch_dir, compiled_ast, execution_mode, enabled, created_at
            FROM watch_rules
            ORDER BY created_at DESC;
            """
        ) { row in
            let id = UUID(uuidString: row.text(0) ?? "") ?? UUID()
            let astText = row.text(4) ?? "{}"
            let ast = (try? dec.decode(WatchRuleAST.self, from: Data(astText.utf8))) ?? WatchRuleAST()
            let mode = RuleExecutionMode(persistedValue: row.text(5) ?? "") ?? .reviewFirst
            return WatchRule(
                id: id,
                name: row.text(1) ?? "规则",
                naturalPrompt: row.text(2) ?? "",
                watchDirectory: row.text(3) ?? "",
                ast: ast,
                executionMode: mode,
                isEnabled: row.int(6) != 0,
                createdAt: Date(timeIntervalSince1970: row.double(7))
            )
        }
    }

    public func deleteRule(id: UUID) throws {
        try db.inTransaction {
            try db.execute("DELETE FROM watch_rules WHERE rule_id = ?;", bindings: [.text(id.uuidString)])
            try db.execute("DELETE FROM pending_inbox_items WHERE rule_id = ?;", bindings: [.text(id.uuidString)])
            try db.execute("DELETE FROM auto_inbox_non_match_cache WHERE rule_id = ?;", bindings: [.text(id.uuidString)])
        }
    }

    public func toggleRule(id: UUID, enabled: Bool) throws {
        try db.execute(
            "UPDATE watch_rules SET enabled = ? WHERE rule_id = ?;",
            bindings: [.int(enabled ? 1 : 0), .text(id.uuidString)]
        )
    }

    // MARK: - 待审收件箱 CRUD

    public func listPendingItems() throws -> [PendingInboxItem] {
        let dec = makeDecoder()
        var staleIDs: [String] = []
        let items = try db.query(
            """
            SELECT item_id, rule_id, rule_name, matched_path, plan_json, created_at
            FROM pending_inbox_items
            ORDER BY created_at DESC;
            """
        ) { row -> PendingInboxItem? in
            let rawID = row.text(0) ?? UUID().uuidString
            let id = UUID(uuidString: rawID) ?? UUID()
            let ruleID = UUID(uuidString: row.text(1) ?? "") ?? UUID()
            let ruleName = row.text(2) ?? ""
            let path = row.text(3) ?? ""
            guard FileManager.default.fileExists(atPath: path) else {
                staleIDs.append(rawID)
                return nil
            }
            guard let planText = row.text(4),
                let plan = try? dec.decode(AIActionPlan.self, from: Data(planText.utf8))
            else {
                return nil
            }
            return PendingInboxItem(
                id: id,
                ruleID: ruleID,
                ruleName: ruleName,
                matchedURL: URL(fileURLWithPath: path),
                proposedPlan: plan,
                createdAt: Date(timeIntervalSince1970: row.double(5))
            )
        }
        if !staleIDs.isEmpty {
            prunePendingItems(ids: staleIDs)
        }
        return items.compactMap { $0 }
    }

    public func pendingCount() -> Int {
        var staleIDs: [String] = []
        let rows: [(id: String, path: String)]
        do {
            rows = try db.query(
                "SELECT item_id, matched_path FROM pending_inbox_items;"
            ) { row in
                (id: row.text(0) ?? "", path: row.text(1) ?? "")
            }
        } catch {
            return 0
        }

        let fm = FileManager.default
        var liveCount = 0
        for row in rows {
            if fm.fileExists(atPath: row.path) {
                liveCount += 1
            } else if !row.id.isEmpty {
                staleIDs.append(row.id)
            }
        }
        if !staleIDs.isEmpty {
            prunePendingItems(ids: staleIDs)
        }
        return liveCount
    }

    private func prunePendingItems(ids: [String]) {
        guard !ids.isEmpty else { return }
        _ = try? db.inTransaction {
            var startIndex = 0
            while startIndex < ids.count {
                let endIndex = min(startIndex + Self.sqlVariableChunkSize, ids.count)
                let slice = ids[startIndex..<endIndex]
                let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ", ")
                let bindings = slice.map { SQLiteDatabase.BindValue.text($0) }
                try db.execute(
                    "DELETE FROM pending_inbox_items WHERE item_id IN (\(placeholders));",
                    bindings: bindings
                )
                startIndex = endIndex
            }
        }
    }

    public func dismissPendingItem(id: UUID) throws {
        try db.execute("DELETE FROM pending_inbox_items WHERE item_id = ?;", bindings: [.text(id.uuidString)])
    }

    @discardableResult
    public func dismissSucceededPendingItems(
        itemOperationIDs: [UUID: [UUID]],
        succeededOperationIDs: Set<UUID>
    ) throws -> [UUID] {
        var dismissed: [UUID] = []
        for (itemID, opIDs) in itemOperationIDs {
            guard !opIDs.isEmpty, opIDs.allSatisfy({ succeededOperationIDs.contains($0) }) else {
                continue
            }
            try dismissPendingItem(id: itemID)
            dismissed.append(itemID)
        }
        return dismissed
    }

    public func dismissAllPending() throws {
        try db.execute("DELETE FROM pending_inbox_items;")
    }

    // MARK: - 确定性匹配与方案构建

    public func evaluateRule(_ rule: WatchRule, settings: AISettings = AISettings()) async -> (queued: [PendingInboxItem], autoPlans: [AIActionPlan]) {
        guard rule.isEnabled else { return ([], []) }
        let fm = FileManager.default
        let watchURL = URL(fileURLWithPath: rule.watchDirectory).resolvingSymlinksInPath().standardizedFileURL
        guard
            let children = try? fm.contentsOfDirectory(
                at: watchURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return ([], [])
        }

        let ignorePatterns = PrivacyGuard.loadGotooIgnore(around: watchURL)
        let needsDestinationLoopGuard = (rule.ast.actionKind == .moveToFolder || rule.ast.actionKind == .renameAndMove)
        let destRoot = needsDestinationLoopGuard ? expandDestinationPrefix(rule.ast.destinationTemplate) : ""
        let watchLower = watchURL.path.lowercased()
        let destRootLower = destRoot.lowercased()
        let destRootPrefixLower = destRootLower.hasSuffix("/") ? destRootLower : destRootLower + "/"
        let enc = makeEncoder()
        var queued: [PendingInboxItem] = []
        var autoPlans: [AIActionPlan] = []
        var existingPaths: Set<String> = []
        var pendingInserts: [(item: PendingInboxItem, matchedPath: String, planJSON: String)] = []
        if rule.executionMode != .autoWithJournal {
            let paths = (try? db.query("SELECT matched_path FROM pending_inbox_items;") { $0.text(0) ?? "" }) ?? []
            existingPaths = Set(paths)
        }

        let needsContentCache = !rule.ast.contentKeywords.isEmpty
        let keywordsSignature = needsContentCache ? Self.contentKeywordsSignature(rule.ast.contentKeywords) : ""
        let nonMatchCache: [String: NonMatchCacheEntry] = needsContentCache ? loadNonMatchCache(for: rule.id) : [:]
        var liveResolvedPaths: Set<String> = []
        var matchedCandidates: [CandidateFile] = []
        var contentCheckCandidates: [CandidateFile] = []
        var scannedAllChildren = true

        for (index, fileURL) in children.enumerated() {
            if Task.isCancelled {
                scannedAllChildren = false
                break
            }
            let std = fileURL.standardizedFileURL
            if rule.executionMode != .autoWithJournal && existingPaths.contains(std.path) {
                continue
            }
            let resolved = fileURL.resolvingSymlinksInPath().standardizedFileURL
            if Self.transientDownloadExtensions.contains(std.pathExtension.lowercased())
                || Self.transientDownloadExtensions.contains(resolved.pathExtension.lowercased())
            {
                continue
            }
            let vals = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey])
            let isDir = vals?.isDirectory ?? false
            guard !isDir else { continue }
            if needsContentCache {
                liveResolvedPaths.insert(resolved.path)
            }

            var effectiveIgnore = ignorePatterns
            if resolved.deletingLastPathComponent().path != watchURL.path {
                effectiveIgnore.append(contentsOf: PrivacyGuard.loadGotooIgnore(around: resolved.deletingLastPathComponent()))
            }
            guard !PrivacyGuard.isSensitive(url: std, customPatterns: settings.customIgnorePatterns, ignorePatterns: effectiveIgnore),
                !PrivacyGuard.isSensitive(url: resolved, customPatterns: settings.customIgnorePatterns, ignorePatterns: effectiveIgnore)
            else {
                continue
            }

            // 死循环保护：解析符号链接后，若文件本身或目标位于规则目标目录树内（且与监听目录不同），跳过
            if needsDestinationLoopGuard && destRootLower != watchLower {
                let stdLower = std.path.lowercased()
                let resLower = resolved.path.lowercased()
                if stdLower == destRootLower || stdLower.hasPrefix(destRootPrefixLower) || resLower == destRootLower || resLower.hasPrefix(destRootPrefixLower)
                {
                    continue
                }
            }

            let fileSize = vals?.fileSize.map(Int64.init)
            let modifiedAt = vals?.contentModificationDate?.timeIntervalSince1970
            let candidate = CandidateFile(
                index: index,
                stdURL: std,
                resolvedURL: resolved,
                modDate: vals?.contentModificationDate ?? Date(),
                fileSize: fileSize,
                modifiedAt: modifiedAt,
                hadCacheEntry: nonMatchCache[resolved.path] != nil
            )

            switch evaluateMetadataPredicates(resolved, values: vals, ast: rule.ast) {
            case .rejected:
                continue
            case .matched:
                matchedCandidates.append(candidate)
            case .needsContentCheck:
                if let fileSize,
                    let modifiedAt,
                    let cached = nonMatchCache[resolved.path],
                    cached.fileSize == fileSize,
                    cached.modifiedAt == modifiedAt,
                    cached.keywordsSignature == keywordsSignature
                {
                    continue
                }
                contentCheckCandidates.append(candidate)
            }
        }

        var nonMatchUpserts: [(filePath: String, fileSize: Int64, modifiedAt: Double)] = []
        var cachePathsToDelete: [String] = []

        if !contentCheckCandidates.isEmpty && !Task.isCancelled {
            let maxConcurrency = max(1, ContentExtractor.maxConcurrentExtractions)
            let keywords = rule.ast.contentKeywords
            let contentResults = await withTaskGroup(of: ContentCheckResult.self, returning: [ContentCheckResult].self) { group in
                var results: [ContentCheckResult] = []
                results.reserveCapacity(contentCheckCandidates.count)
                var nextIndex = 0
                let initialCount = min(maxConcurrency, contentCheckCandidates.count)
                while nextIndex < initialCount {
                    let candidate = contentCheckCandidates[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        if Task.isCancelled {
                            return ContentCheckResult(candidate: candidate, matched: false, wasCancelled: true)
                        }
                        let matched = await self.matchesContentKeywords(candidate.resolvedURL, keywords: keywords)
                        return ContentCheckResult(candidate: candidate, matched: matched, wasCancelled: Task.isCancelled)
                    }
                }

                while let result = await group.next() {
                    results.append(result)
                    if !Task.isCancelled, nextIndex < contentCheckCandidates.count {
                        let candidate = contentCheckCandidates[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            if Task.isCancelled {
                                return ContentCheckResult(candidate: candidate, matched: false, wasCancelled: true)
                            }
                            let matched = await self.matchesContentKeywords(candidate.resolvedURL, keywords: keywords)
                            return ContentCheckResult(candidate: candidate, matched: matched, wasCancelled: Task.isCancelled)
                        }
                    }
                }
                return results
            }

            for result in contentResults {
                guard !result.wasCancelled else { continue }
                if result.matched {
                    matchedCandidates.append(result.candidate)
                    if result.candidate.hadCacheEntry {
                        cachePathsToDelete.append(result.candidate.resolvedURL.path)
                    }
                } else if let fileSize = result.candidate.fileSize, let modifiedAt = result.candidate.modifiedAt {
                    nonMatchUpserts.append(
                        (
                            filePath: result.candidate.resolvedURL.path,
                            fileSize: fileSize,
                            modifiedAt: modifiedAt,
                        ))
                }
            }
        }

        if scannedAllChildren && needsContentCache && !Task.isCancelled && !nonMatchCache.isEmpty {
            for cachedPath in nonMatchCache.keys where !liveResolvedPaths.contains(cachedPath) {
                cachePathsToDelete.append(cachedPath)
            }
        }

        if needsContentCache && (!nonMatchUpserts.isEmpty || !cachePathsToDelete.isEmpty) {
            persistNonMatchCacheUpdates(
                ruleID: rule.id,
                keywordsSignature: keywordsSignature,
                upserts: nonMatchUpserts,
                deletePaths: cachePathsToDelete
            )
        }

        if matchedCandidates.count > 1 {
            matchedCandidates.sort { $0.index < $1.index }
        }

        for candidate in matchedCandidates {
            if Task.isCancelled { break }
            let plan = await buildPlan(for: candidate.stdURL, rule: rule, modDate: candidate.modDate, settings: settings)
            if Task.isCancelled { break }
            guard !plan.operations.isEmpty else { continue }

            if rule.executionMode == .autoWithJournal {
                autoPlans.append(plan)
            } else {
                let item = PendingInboxItem(
                    ruleID: rule.id,
                    ruleName: rule.name,
                    matchedURL: candidate.stdURL,
                    proposedPlan: plan
                )
                if let planData = try? enc.encode(plan),
                    let planStr = String(data: planData, encoding: .utf8)
                {
                    existingPaths.insert(candidate.stdURL.path)
                    pendingInserts.append((item: item, matchedPath: candidate.stdURL.path, planJSON: planStr))
                    queued.append(item)
                }
            }
        }

        if !pendingInserts.isEmpty {
            _ = try? db.inTransaction {
                for entry in pendingInserts {
                    try db.execute(
                        """
                        INSERT OR IGNORE INTO pending_inbox_items
                        (item_id, rule_id, rule_name, matched_path, plan_json, created_at)
                        VALUES (?, ?, ?, ?, ?, ?);
                        """,
                        bindings: [
                            .text(entry.item.id.uuidString),
                            .text(entry.item.ruleID.uuidString),
                            .text(entry.item.ruleName),
                            .text(entry.matchedPath),
                            .text(entry.planJSON),
                            .double(entry.item.createdAt.timeIntervalSince1970),
                        ]
                    )
                }
            }
        }
        return (queued, autoPlans)
    }

    public func matchesFile(_ url: URL, values: URLResourceValues? = nil, ast: WatchRuleAST) async -> Bool {
        switch evaluateMetadataPredicates(url, values: values, ast: ast) {
        case .rejected:
            return false
        case .matched:
            return true
        case .needsContentCheck:
            return await matchesContentKeywords(url, keywords: ast.contentKeywords)
        }
    }

    private func evaluateMetadataPredicates(_ url: URL, values: URLResourceValues?, ast: WatchRuleAST) -> MetadataMatchDecision {
        // 拒绝没有任何过滤条件的空 AST 误匹配目录中的全部文件
        if ast.extensions.isEmpty && ast.nameKeywords.isEmpty && ast.contentKeywords.isEmpty && ast.minAgeDays == nil && ast.minSizeBytes == nil {
            return .rejected
        }

        let ext = url.pathExtension.lowercased()
        if !ast.extensions.isEmpty && !ast.extensions.contains(ext) {
            return .rejected
        }
        let resVals = values ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]))
        if let minDays = ast.minAgeDays {
            let mod = resVals?.contentModificationDate ?? Date()
            let cutoff = Date().addingTimeInterval(-Double(minDays) * 86400)
            if mod > cutoff { return .rejected }
        }
        if let minBytes = ast.minSizeBytes {
            let sz = Int64(resVals?.fileSize ?? 0)
            if sz < minBytes { return .rejected }
        }

        let nameLower = url.lastPathComponent.lowercased()
        let nameHit = !ast.nameKeywords.isEmpty && ast.nameKeywords.contains(where: { nameLower.contains($0.lowercased()) })
        if !ast.nameKeywords.isEmpty && !nameHit && ast.contentKeywords.isEmpty {
            return .rejected
        }

        // 惰性内容检查：仅当配置了 contentKeywords 且文件名尚未命中时才触发内容/OCR 抽取
        if !ast.contentKeywords.isEmpty && !nameHit {
            return .needsContentCheck
        }
        return .matched
    }

    private func matchesContentKeywords(_ url: URL, keywords: [String]) async -> Bool {
        if Task.isCancelled { return false }
        let extracted = await contentExtractor(url)
        if Task.isCancelled { return false }
        let hay = (extracted.text + " " + (extracted.ocrText ?? "")).lowercased()
        return keywords.contains(where: { hay.contains($0.lowercased()) })
    }

    internal static func contentKeywordsSignature(_ keywords: [String]) -> String {
        let normalized = Array(Set(keywords.map { $0.lowercased() })).sorted()
        guard let data = try? JSONEncoder().encode(normalized),
            let json = String(data: data, encoding: .utf8)
        else {
            return normalized.joined(separator: "\u{1F}")
        }
        return json
    }

    private func loadNonMatchCache(for ruleID: UUID) -> [String: NonMatchCacheEntry] {
        let rows: [(path: String, entry: NonMatchCacheEntry)] =
            (try? db.query(
                """
                SELECT file_path, file_size, modified_at, keywords_signature
                FROM auto_inbox_non_match_cache
                WHERE rule_id = ?;
                """,
                bindings: [.text(ruleID.uuidString)]
            ) { row in
                (
                    path: row.text(0) ?? "",
                    entry: NonMatchCacheEntry(
                        fileSize: row.int(1),
                        modifiedAt: row.double(2),
                        keywordsSignature: row.text(3) ?? ""
                    ),
                )
            }) ?? []
        var cache: [String: NonMatchCacheEntry] = [:]
        cache.reserveCapacity(rows.count)
        for row in rows where !row.path.isEmpty {
            cache[row.path] = row.entry
        }
        return cache
    }

    private func persistNonMatchCacheUpdates(
        ruleID: UUID,
        keywordsSignature: String,
        upserts: [(filePath: String, fileSize: Int64, modifiedAt: Double)],
        deletePaths: [String]
    ) {
        let ruleIDText = ruleID.uuidString
        let now = Date().timeIntervalSince1970
        let uniqueDeletePaths = Array(Set(deletePaths))
        _ = try? db.inTransaction {
            if !uniqueDeletePaths.isEmpty {
                var startIndex = 0
                while startIndex < uniqueDeletePaths.count {
                    let endIndex = min(startIndex + Self.sqlVariableChunkSize - 1, uniqueDeletePaths.count)
                    let slice = uniqueDeletePaths[startIndex..<endIndex]
                    let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ", ")
                    var bindings: [SQLiteDatabase.BindValue] = [.text(ruleIDText)]
                    bindings.append(contentsOf: slice.map { SQLiteDatabase.BindValue.text($0) })
                    try db.execute(
                        "DELETE FROM auto_inbox_non_match_cache WHERE rule_id = ? AND file_path IN (\(placeholders));",
                        bindings: bindings
                    )
                    startIndex = endIndex
                }
            }
            for entry in upserts {
                try db.execute(
                    """
                    INSERT OR REPLACE INTO auto_inbox_non_match_cache
                    (rule_id, file_path, file_size, modified_at, keywords_signature, evaluated_at)
                    VALUES (?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(ruleIDText),
                        .text(entry.filePath),
                        .int(entry.fileSize),
                        .double(entry.modifiedAt),
                        .text(keywordsSignature),
                        .double(now),
                    ]
                )
            }
        }
    }

    private func buildPlan(for fileURL: URL, rule: WatchRule, modDate: Date, settings: AISettings) async -> AIActionPlan {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = .current
        let dateComps = gregorian.dateComponents([.year, .month], from: modDate)
        let year = String(format: "%04d", dateComps.year ?? 1970)
        let month = String(format: "%02d", dateComps.month ?? 1)
        if rule.ast.actionKind == .moveToTrash {
            return PrivacyGuard.validatePlan(
                AIActionPlan(
                    origin: .autoInbox(ruleName: rule.name),
                    title: "收件箱清理：\(fileURL.lastPathComponent)",
                    summary: "命中规则「\(rule.name)」，移入废纸篓",
                    providerName: "AutoInbox AST 规则",
                    operations: [
                        AIFileOperation(
                            kind: .moveToTrash,
                            sourceURL: fileURL,
                            rationale: "命中规则「\(rule.name)」",
                            confidence: 0.94
                        )
                    ]
                ), settings: settings)
        }

        if rule.ast.actionKind == .addFinderTag {
            let tag = rule.ast.tagName ?? "蓝色"
            let existingTags = (try? fileURL.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
            if existingTags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                return AIActionPlan(
                    origin: .autoInbox(ruleName: rule.name),
                    title: "收件箱打标：\(fileURL.lastPathComponent)",
                    summary: "已含标签「\(tag)」",
                    providerName: "AutoInbox AST 规则",
                    operations: []
                )
            }
            return PrivacyGuard.validatePlan(
                AIActionPlan(
                    origin: .autoInbox(ruleName: rule.name),
                    title: "收件箱打标：\(fileURL.lastPathComponent)",
                    summary: "命中规则「\(rule.name)」，添加标签「\(tag)」",
                    providerName: "AutoInbox AST 规则",
                    operations: [
                        AIFileOperation(
                            kind: .updateFinderTags,
                            sourceURL: fileURL,
                            commentOrTags: [tag],
                            rationale: "匹配监控规则「\(rule.name)」",
                            confidence: 0.94
                        )
                    ]
                ), settings: settings)
        }

        let resolvedDirPath = rule.ast.destinationTemplate
            .replacingOccurrences(of: "{YYYY}", with: year)
            .replacingOccurrences(of: "{MM}", with: month)
        let destDir = URL(fileURLWithPath: (resolvedDirPath as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL

        var targetName = fileURL.lastPathComponent
        if rule.ast.actionKind == .renameAndMove, let pat = rule.ast.renameTemplate {
            let planner = DeterministicPlanner()
            let summary = FileContextSummary(
                path: fileURL.path,
                name: fileURL.lastPathComponent,
                isDirectory: false,
                kind: ContentExtractor.classifyKind(for: fileURL),
                sizeBytes: 0,
                modifiedAt: modDate
            )
            if let sug = try? await planner.suggestSemanticRenames(files: [summary], pattern: pat).first {
                targetName = sug.suggestedName
            }
        }

        let targetFileURL = destDir.appendingPathComponent(targetName).standardizedFileURL
        if targetFileURL.path.lowercased() == fileURL.standardizedFileURL.path.lowercased() {
            return AIActionPlan(
                origin: .autoInbox(ruleName: rule.name),
                title: "收件箱归档：\(fileURL.lastPathComponent)",
                summary: "已在目标位置",
                providerName: "AutoInbox AST 规则",
                operations: []
            )
        }

        var ops: [AIFileOperation] = []
        if !FileManager.default.fileExists(atPath: destDir.path) {
            ops.append(
                AIFileOperation(
                    kind: .createDirectory,
                    destinationURL: destDir,
                    rationale: "收件箱规则自动建档目录",
                    confidence: 0.95
                ))
        }
        ops.append(
            AIFileOperation(
                kind: .move,
                sourceURL: fileURL,
                destinationURL: targetFileURL,
                rationale: "命中规则「\(rule.name)」",
                confidence: 0.92
            ))

        return PrivacyGuard.validatePlan(
            AIActionPlan(
                origin: .autoInbox(ruleName: rule.name),
                title: "收件箱归档：\(fileURL.lastPathComponent)",
                summary: "规则「\(rule.name)」建议移至 \(destDir.lastPathComponent)",
                providerName: "AutoInbox AST 规则",
                operations: ops
            ), settings: settings)
    }

    private func expandDestinationPrefix(_ template: String) -> String {
        if let braceIdx = template.firstIndex(of: "{") {
            let prefix = String(template[..<braceIdx])
            let url = URL(fileURLWithPath: (prefix as NSString).expandingTildeInPath)
            let dirURL = prefix.hasSuffix("/") ? url : url.deletingLastPathComponent()
            return dirURL.resolvingSymlinksInPath().standardizedFileURL.path
        }
        return URL(fileURLWithPath: (template as NSString).expandingTildeInPath).resolvingSymlinksInPath().standardizedFileURL.path
    }
}
