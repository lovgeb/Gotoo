import Foundation

/// 零成本、100% 离线确定性 + Tier0 语义规划器（支持中英意图梳理、发票/日期/OCR 语义抽取与智能目录归类）。
public struct DeterministicPlanner: AIPlanningProvider {

    public let providerID = "deterministic"
    public let displayName = "Gotoo 本地规则语义引擎"
    public let isCloud = false

    public init() {}

    public func availability() async -> AIProviderAvailability {
        AIProviderAvailability(isAvailable: true, displayName: displayName, reason: "始终可用（零网络零依赖）")
    }

    public func proposeOrganizationPlan(_ request: AIPlanningRequest) async throws -> AIActionPlan {
        let lower = request.intent.lowercased()
        let baseDir = request.targetDirectory.standardizedFileURL
        let candidates = request.files.filter { !$0.isDirectory }

        var ops: [AIFileOperation] = []
        var createdDirs = Set<String>()

        func ensureDir(_ dirURL: URL, rationale: String) {
            let path = dirURL.standardizedFileURL.path
            guard !createdDirs.contains(path), !FileManager.default.fileExists(atPath: path) else { return }
            createdDirs.insert(path)
            ops.append(
                AIFileOperation(
                    kind: .createDirectory,
                    destinationURL: dirURL,
                    rationale: rationale,
                    confidence: 0.96
                ))
        }

        let isArchiveOldIntent = containsAny(lower, ["旧", "长期未用", "未修改", "草稿", "old", "archive", "stale", "过期"])
        let isFinanceIntent = containsAny(lower, ["发票", "收据", "报销", "账单", "财务", "合同", "invoice", "receipt", "billing", "finance"])
        let isDateIntent = containsAny(lower, ["按年", "按月", "年份", "日期", "时间", "year", "month", "date"])
        let isRenameIntent = containsAny(lower, ["重命名", "改名", "命名", "rename"])

        if isArchiveOldIntent {
            let days = extractDayThreshold(from: lower) ?? 30
            let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
            let archiveDir = baseDir.appendingPathComponent("_Archive", isDirectory: true)
            for f in candidates where f.modifiedAt < cutoff {
                ensureDir(archiveDir, rationale: "新建长期文件归档目录")
                let src = URL(fileURLWithPath: f.path)
                ops.append(
                    AIFileOperation(
                        kind: .move,
                        sourceURL: src,
                        destinationURL: archiveDir.appendingPathComponent(f.name),
                        rationale: "超过 \(days) 天未修改，移入 _Archive",
                        confidence: 0.89
                    ))
            }
        } else if isFinanceIntent {
            let financeKeys = ["invoice", "receipt", "bill", "tax", "quote", "contract", "发票", "收据", "账单", "报销", "合同", "报价"]
            let matching = candidates.filter { f in
                let hay = (f.name + " " + (f.ocrSnippet ?? "")).lowercased()
                return financeKeys.contains(where: { hay.contains($0) })
            }
            var usedNamesPerDir: [String: Set<String>] = [:]
            for f in matching {
                let meta = extractSemanticTokens(file: f)
                let targetDir =
                    baseDir
                    .appendingPathComponent("Finance", isDirectory: true)
                    .appendingPathComponent(meta.year, isDirectory: true)
                ensureDir(targetDir, rationale: "按财务年份创建目录 \(meta.year)")

                let src = URL(fileURLWithPath: f.path)
                var finalName: String
                if isRenameIntent {
                    let ext = src.pathExtension
                    let stem = sanitizeFilenameStem("\(meta.date)_\(meta.vendor)_\(meta.topic)")
                    finalName = ext.isEmpty ? stem : "\(stem).\(ext)"
                } else {
                    finalName = f.name
                }
                let dirKey = targetDir.standardizedFileURL.path.lowercased()
                var used = usedNamesPerDir[dirKey] ?? []
                if !used.insert(finalName.lowercased()).inserted {
                    let ext = (finalName as NSString).pathExtension
                    let stem = ext.isEmpty ? finalName : (finalName as NSString).deletingPathExtension
                    var suffix = 2
                    while true {
                        let cand = ext.isEmpty ? "\(stem)_\(suffix)" : "\(stem)_\(suffix).\(ext)"
                        if used.insert(cand.lowercased()).inserted {
                            finalName = cand
                            break
                        }
                        suffix += 1
                    }
                }
                usedNamesPerDir[dirKey] = used
                ops.append(
                    AIFileOperation(
                        kind: .move,
                        sourceURL: src,
                        destinationURL: targetDir.appendingPathComponent(finalName),
                        rationale: "识别到 \(meta.year) 财务/发票特征（\(meta.vendor)）",
                        confidence: 0.91
                    ))
            }
        } else if isDateIntent {
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = .current
            for f in candidates {
                let comps = gregorian.dateComponents([.year, .month], from: f.modifiedAt)
                let y = comps.year ?? 1970
                let m = comps.month ?? 1
                let rel = String(format: "%04d/%04d-%02d", y, y, m)
                let subDir = rel.split(separator: "/").reduce(baseDir) { $0.appendingPathComponent(String($1), isDirectory: true) }
                ensureDir(subDir, rationale: "按年月目录分组 \(rel)")
                let src = URL(fileURLWithPath: f.path)
                ops.append(
                    AIFileOperation(
                        kind: .move,
                        sourceURL: src,
                        destinationURL: subDir.appendingPathComponent(f.name),
                        rationale: "按修改日期归入 \(rel)",
                        confidence: 0.93
                    ))
            }
        } else if isRenameIntent {
            let suggestions = try await suggestSemanticRenames(files: candidates, pattern: "{date}_{kind}_{topic}")
            for s in suggestions where s.sourceURL.lastPathComponent != s.suggestedName {
                let dst = s.sourceURL.deletingLastPathComponent().appendingPathComponent(s.suggestedName)
                ops.append(
                    AIFileOperation(
                        kind: .rename,
                        sourceURL: s.sourceURL,
                        destinationURL: dst,
                        rationale: s.rationale,
                        confidence: s.confidence
                    ))
            }
        } else {
            // 默认多模态语义分类整理
            for f in candidates {
                let folder = semanticFolderName(for: f)
                let targetDir = baseDir.appendingPathComponent(folder, isDirectory: true)
                ensureDir(targetDir, rationale: "创建语义分类目录 \(folder)")
                let src = URL(fileURLWithPath: f.path)
                ops.append(
                    AIFileOperation(
                        kind: .move,
                        sourceURL: src,
                        destinationURL: targetDir.appendingPathComponent(f.name),
                        rationale: "归类至「\(folder)」",
                        confidence: 0.87
                    ))
            }
        }

        let title =
            request.intent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "智能目录整理"
            : String(request.intent.prefix(40))

        return AIActionPlan(
            origin: request.origin,
            title: title,
            summary: ops.isEmpty ? "当前目录已较规整，未生成额外移动建议" : "基于本地 OCR、文件语义与时间特征生成 \(ops.count) 项变更",
            providerName: displayName,
            isCloudSuggestion: false,
            operations: ops
        )
    }

    public func suggestSemanticRenames(files: [FileContextSummary], pattern: String) async throws -> [AIRenameSuggestion] {
        let effectivePattern =
            pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "{date}_{kind}_{topic}"
            : pattern

        return files.enumerated().map { idx, f in
            let url = URL(fileURLWithPath: f.path)
            let ext = url.pathExtension
            let meta = extractSemanticTokens(file: f)

            var out =
                effectivePattern
                .replacingOccurrences(of: "{date}", with: meta.date)
                .replacingOccurrences(of: "{YYYY}", with: meta.year)
                .replacingOccurrences(of: "{MM}", with: meta.month)
                .replacingOccurrences(of: "{vendor}", with: meta.vendor)
                .replacingOccurrences(of: "{kind}", with: meta.kindLabel)
                .replacingOccurrences(of: "{topic}", with: meta.topic)
                .replacingOccurrences(of: "{index}", with: String(format: "%02d", idx + 1))

            out = sanitizeFilenameStem(out)
            let finalName = ext.isEmpty ? out : "\(out).\(ext)"
            return AIRenameSuggestion(
                sourceURL: url,
                suggestedName: finalName,
                rationale: "提取自\(f.ocrSnippet?.isEmpty == false ? "OCR与" : "")文件特征：\(meta.date) · \(meta.kindLabel)",
                confidence: (f.ocrSnippet?.isEmpty == false) ? 0.90 : 0.82
            )
        }
    }

    // MARK: - 本地语义特征抽取辅助

    private struct SemanticMeta {
        let date: String
        let year: String
        let month: String
        let vendor: String
        let kindLabel: String
        let topic: String
    }

    private func extractSemanticTokens(file f: FileContextSummary) -> SemanticMeta {
        let corpus = (f.ocrSnippet ?? "") + " " + f.name
        let dateStr = extractDateString(from: corpus) ?? formatDate(f.modifiedAt)
        let parts = dateStr.split(separator: "-")
        let fallbackYear = String(Calendar(identifier: .gregorian).component(.year, from: Date()))
        let year = parts.first.map(String.init) ?? fallbackYear
        let month = parts.dropFirst().first.map(String.init) ?? "01"

        let knownVendors = ["Acme", "Apple", "Stripe", "Figma", "AWS", "Google", "Aliyun", "Tencent", "京东", "阿里云", "腾讯云"]
        let vendor = knownVendors.first(where: { corpus.localizedCaseInsensitiveContains($0) }) ?? "General"

        let hay = corpus.lowercased()
        let kindLabel: String
        if hay.contains("invoice") || hay.contains("发票") {
            kindLabel = "发票"
        } else if hay.contains("receipt") || hay.contains("收据") {
            kindLabel = "收据"
        } else if hay.contains("contract") || hay.contains("合同") {
            kindLabel = "合同"
        } else if hay.contains("screenshot") || hay.contains("截屏") || hay.contains("截图") {
            kindLabel = "截图"
        } else if f.kind == "image" {
            kindLabel = "图像"
        } else if f.kind == "pdf" {
            kindLabel = "文档"
        } else if f.kind == "code" {
            kindLabel = "代码"
        } else {
            kindLabel = "文件"
        }

        let rawStem = (f.name as NSString).deletingPathExtension
        let cleanedTopic =
            rawStem
            .replacingOccurrences(of: "IMG_", with: "")
            .replacingOccurrences(of: "Screenshot ", with: "")
            .replacingOccurrences(of: "截屏", with: "")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        let topic = cleanedTopic.isEmpty ? "item" : String(cleanedTopic.prefix(24))

        return SemanticMeta(date: dateStr, year: year, month: month, vendor: vendor, kindLabel: kindLabel, topic: topic)
    }

    private func semanticFolderName(for f: FileContextSummary) -> String {
        let hay = (f.name + " " + (f.ocrSnippet ?? "")).lowercased()
        if containsAny(hay, ["invoice", "receipt", "bill", "contract", "quote", "发票", "收据", "合同", "报价"]) {
            return "Finance & Contracts"
        }
        if f.kind == "image" && containsAny(hay, ["screenshot", "screen shot", "截图", "截屏"]) {
            return "Screenshots"
        }
        switch f.kind {
        case "image": return "Design & Images"
        case "pdf", "doc": return "Documents"
        case "code": return "Source & Configs"
        case "archive": return "Archives"
        case "audio", "video": return "Media"
        default: return "Misc"
        }
    }

    private static let dateRegex = try? NSRegularExpression(pattern: #"(20[12][0-9])[-/.年](\d{1,2})[-/.月](\d{1,2})"#)
    private static let dayThresholdRegex = try? NSRegularExpression(pattern: #"(\d+)\s*(天|日|days?)"#)

    private func extractDateString(from text: String) -> String? {
        if let re = Self.dateRegex,
            let match = re.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
            let rY = Range(match.range(at: 1), in: text),
            let rM = Range(match.range(at: 2), in: text),
            let rD = Range(match.range(at: 3), in: text),
            let mInt = Int(text[rM]), let dInt = Int(text[rD]),
            (1...12).contains(mInt), (1...31).contains(dInt)
        {
            return String(format: "%@-%02d-%02d", String(text[rY]), mInt, dInt)
        }
        return nil
    }

    private func formatDate(_ date: Date) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = .current
        let comps = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    private func extractDayThreshold(from text: String) -> Int? {
        if let re = Self.dayThresholdRegex,
            let m = re.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
            let r = Range(m.range(at: 1), in: text)
        {
            return Int(text[r])
        }
        if text.contains("三个月") || text.contains("3个月") { return 90 }
        if text.contains("一个月") || text.contains("1个月") { return 30 }
        if text.contains("半年") { return 180 }
        return nil
    }

    private func containsAny(_ hay: String, _ needles: [String]) -> Bool {
        needles.contains { hay.contains($0) }
    }

    private func sanitizeFilenameStem(_ raw: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\*?\"<>|")
        let parts = raw.components(separatedBy: bad).filter { !$0.isEmpty }
        let joined = parts.joined(separator: "_")
            .replacingOccurrences(of: "__", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "._ "))
        return joined.isEmpty ? "renamed_item" : joined
    }
}
