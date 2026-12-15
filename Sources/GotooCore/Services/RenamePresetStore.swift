import Foundation
import GotooAI

/// 批量重命名规则（添加/替换/正则/移除/范围截取/模板 $n/序号/大小写/日期）。
public struct BatchRenameRule: Codable, Sendable, Equatable {

    public enum Mode: String, CaseIterable, LegacyRawValueDecodable {
        case addReplace
        case remove
        case range
        case sequence
        case template
        case caseChange
        case date
        case aiSemantic

        public static let legacyRawValues: [String: Self] = [
            "添加/替换": .addReplace,
            "移除文本": .remove,
            "范围截取": .range,
            "序号": .sequence,
            "模板 ($n)": .template,
            "大小写": .caseChange,
            "日期": .date,
            "AI 语义提取": .aiSemantic,
        ]

        public var localizedTitle: String {
            switch self {
            case .addReplace: return GotooL10n.text("enum.batchRename.mode.addReplace", defaultValue: "Add / Replace")
            case .remove: return GotooL10n.text("enum.batchRename.mode.remove", defaultValue: "Remove Text")
            case .range: return GotooL10n.text("enum.batchRename.mode.range", defaultValue: "Range")
            case .sequence: return GotooL10n.text("enum.batchRename.mode.sequence", defaultValue: "Sequence")
            case .template: return GotooL10n.text("enum.batchRename.mode.template", defaultValue: "Template ($n)")
            case .caseChange: return GotooL10n.text("enum.batchRename.mode.caseChange", defaultValue: "Case")
            case .date: return GotooL10n.text("enum.batchRename.mode.date", defaultValue: "Date")
            case .aiSemantic: return GotooL10n.text("enum.batchRename.mode.aiSemantic", defaultValue: "AI Semantic")
            }
        }
    }

    public enum RangeAction: String, CaseIterable, LegacyRawValueDecodable {
        case remove
        case keep

        public static let legacyRawValues: [String: Self] = [
            "移除区间": .remove,
            "仅保留区间": .keep,
        ]

        public var localizedTitle: String {
            switch self {
            case .remove: return GotooL10n.text("enum.batchRename.rangeAction.remove", defaultValue: "Remove Range")
            case .keep: return GotooL10n.text("enum.batchRename.rangeAction.keep", defaultValue: "Keep Range Only")
            }
        }
    }

    public enum AddPosition: String, CaseIterable, LegacyRawValueDecodable {
        case prefix
        case suffix

        public static let legacyRawValues: [String: Self] = [
            "前缀": .prefix,
            "后缀": .suffix,
        ]

        public var localizedTitle: String {
            switch self {
            case .prefix: return GotooL10n.text("enum.batchRename.addPosition.prefix", defaultValue: "Prefix")
            case .suffix: return GotooL10n.text("enum.batchRename.addPosition.suffix", defaultValue: "Suffix")
            }
        }
    }

    public enum CaseStyle: String, CaseIterable, LegacyRawValueDecodable {
        case lower
        case upper
        case capitalized

        public static let legacyRawValues: [String: Self] = [
            "全小写": .lower,
            "全大写": .upper,
            "首字母大写": .capitalized,
        ]

        public var localizedTitle: String {
            switch self {
            case .lower: return GotooL10n.text("enum.batchRename.caseStyle.lower", defaultValue: "lowercase")
            case .upper: return GotooL10n.text("enum.batchRename.caseStyle.upper", defaultValue: "UPPERCASE")
            case .capitalized: return GotooL10n.text("enum.batchRename.caseStyle.capitalized", defaultValue: "Title Case")
            }
        }
    }

    public enum DateSource: String, CaseIterable, LegacyRawValueDecodable {
        case current
        case modified
        case created

        public static let legacyRawValues: [String: Self] = [
            "当前时间": .current,
            "修改日期": .modified,
            "创建日期": .created,
        ]

        public var localizedTitle: String {
            switch self {
            case .current: return GotooL10n.text("enum.batchRename.dateSource.current", defaultValue: "Current Date")
            case .modified: return GotooL10n.text("enum.batchRename.dateSource.modified", defaultValue: "Date Modified")
            case .created: return GotooL10n.text("enum.batchRename.dateSource.created", defaultValue: "Date Created")
            }
        }
    }

    public var mode: Mode = .addReplace
    public var applyToExtension: Bool = false

    // 添加/替换（支持正则）
    public var findText: String = ""
    public var replaceText: String = ""
    public var useRegex: Bool = false
    public var addPosition: AddPosition = .prefix
    public var addText: String = ""

    // 范围截取
    public var rangeStart: Int = 0
    public var rangeLength: Int = 3
    public var rangeFromEnd: Bool = false
    public var rangeAction: RangeAction = .remove

    // 序号 / 模板
    public var sequenceStart: Int = 1
    public var sequenceStep: Int = 1
    public var sequenceDigits: Int = 2
    public var templateText: String = "$name_$nnn"

    // 大小写
    public var caseStyle: CaseStyle = .lower

    // 日期
    public var dateFormat: String = "yyyy-MM-dd"
    public var dateSource: DateSource = .current

    // AI 语义模板
    public var aiPattern: String = "{date}_{kind}_{topic}"

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? .addReplace
        applyToExtension = try c.decodeIfPresent(Bool.self, forKey: .applyToExtension) ?? false
        findText = try c.decodeIfPresent(String.self, forKey: .findText) ?? ""
        replaceText = try c.decodeIfPresent(String.self, forKey: .replaceText) ?? ""
        useRegex = try c.decodeIfPresent(Bool.self, forKey: .useRegex) ?? false
        addPosition = try c.decodeIfPresent(AddPosition.self, forKey: .addPosition) ?? .prefix
        addText = try c.decodeIfPresent(String.self, forKey: .addText) ?? ""
        rangeStart = try c.decodeIfPresent(Int.self, forKey: .rangeStart) ?? 0
        rangeLength = try c.decodeIfPresent(Int.self, forKey: .rangeLength) ?? 3
        rangeFromEnd = try c.decodeIfPresent(Bool.self, forKey: .rangeFromEnd) ?? false
        rangeAction = try c.decodeIfPresent(RangeAction.self, forKey: .rangeAction) ?? .remove
        sequenceStart = try c.decodeIfPresent(Int.self, forKey: .sequenceStart) ?? 1
        sequenceStep = try c.decodeIfPresent(Int.self, forKey: .sequenceStep) ?? 1
        sequenceDigits = try c.decodeIfPresent(Int.self, forKey: .sequenceDigits) ?? 2
        templateText = try c.decodeIfPresent(String.self, forKey: .templateText) ?? "$name_$nnn"
        caseStyle = try c.decodeIfPresent(CaseStyle.self, forKey: .caseStyle) ?? .lower
        dateFormat = try c.decodeIfPresent(String.self, forKey: .dateFormat) ?? "yyyy-MM-dd"
        dateSource = try c.decodeIfPresent(DateSource.self, forKey: .dateSource) ?? .current
        aiPattern = try c.decodeIfPresent(String.self, forKey: .aiPattern) ?? "{date}_{kind}_{topic}"
    }

    public func apply(to entry: FileEntry, index: Int) -> String {
        let refDate: Date
        switch dateSource {
        case .current: refDate = Date()
        case .modified: refDate = entry.modificationDate ?? Date()
        case .created: refDate = entry.creationDate ?? Date()
        }
        return apply(to: entry.name, index: index, referenceDate: refDate)
    }

    /// 对单个文件名应用规则。
    public func apply(to name: String, index: Int, referenceDate: Date = Date()) -> String {
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        var target = applyToExtension ? name : stem
        let suffix = (applyToExtension || ext.isEmpty) ? "" : ".\(ext)"

        switch mode {
        case .addReplace:
            if findText.isEmpty {
                if !addText.isEmpty {
                    target = add(addText, to: target)
                }
            } else if useRegex {
                if let re = RenamePresetStore.cachedRegex(pattern: findText) {
                    let range = NSRange(target.startIndex..<target.endIndex, in: target)
                    target = re.stringByReplacingMatches(in: target, range: range, withTemplate: replaceText)
                }
            } else {
                target = target.replacingOccurrences(of: findText, with: replaceText)
            }

        case .remove:
            if !findText.isEmpty {
                if useRegex {
                    if let re = RenamePresetStore.cachedRegex(pattern: findText) {
                        let range = NSRange(target.startIndex..<target.endIndex, in: target)
                        target = re.stringByReplacingMatches(in: target, range: range, withTemplate: "")
                    }
                } else {
                    target = target.replacingOccurrences(of: findText, with: "")
                }
            }

        case .range:
            let chars = Array(target)
            let total = chars.count
            let clampedStart = max(0, min(total, rangeStart))
            let clampedLen = max(0, rangeLength)
            if total > 0 && clampedLen > 0 {
                let lower: Int
                let upper: Int
                if rangeFromEnd {
                    upper = max(0, total - clampedStart)
                    lower = max(0, upper - clampedLen)
                } else {
                    lower = clampedStart
                    upper = min(total, clampedStart + clampedLen)
                }
                if lower < upper {
                    switch rangeAction {
                    case .remove:
                        var copy = chars
                        copy.removeSubrange(lower..<upper)
                        target = String(copy)
                    case .keep:
                        target = String(chars[lower..<upper])
                    }
                } else if rangeAction == .keep {
                    target = ""
                }
            } else if rangeAction == .keep && clampedLen == 0 {
                target = ""
            }

        case .sequence:
            let value = sequenceStart + index * sequenceStep
            let number = String(format: "%0\(max(1, sequenceDigits))d", value)
            target = add(number, to: target)

        case .template:
            let value = sequenceStart + index * sequenceStep
            let fmtStr = dateFormat.isEmpty ? "yyyy-MM-dd" : dateFormat
            let formattedDate = RenamePresetStore.formatDate(referenceDate, format: fmtStr)
            var out = templateText
            out = out.replacingOccurrences(of: "$name", with: stem)
            out = out.replacingOccurrences(of: "$ext", with: ext)
            out = out.replacingOccurrences(of: "$date", with: formattedDate)
            // 替换连续的 $n... （如 $nnn -> 001）
            if let re = RenamePresetStore.templateSeqRegex {
                let matches = re.matches(in: out, range: NSRange(out.startIndex..<out.endIndex, in: out)).reversed()
                for m in matches {
                    if let r = Range(m.range, in: out), let nr = Range(m.range(at: 1), in: out) {
                        let width = out[nr].count
                        let formatted = String(format: "%0\(width)d", value)
                        out.replaceSubrange(r, with: formatted)
                    }
                }
            }
            return applyToExtension ? out : (out + suffix)

        case .caseChange:
            switch caseStyle {
            case .lower: target = target.lowercased()
            case .upper: target = target.uppercased()
            case .capitalized: target = target.capitalized
            }

        case .date:
            let fmtStr = dateFormat.isEmpty ? "yyyy-MM-dd" : dateFormat
            target = add(RenamePresetStore.formatDate(referenceDate, format: fmtStr), to: target)

        case .aiSemantic:
            let dStr = RenamePresetStore.formatDate(referenceDate, format: "yyyy-MM-dd")
            let cleaned =
                stem
                .replacingOccurrences(of: "IMG_", with: "")
                .replacingOccurrences(of: "Screenshot ", with: "")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            let topic = cleaned.isEmpty ? "item" : String(cleaned.prefix(24))
            let lower = name.lowercased()
            let kindLabel =
                lower.contains("invoice") || lower.contains("发票")
                ? "发票"
                : (lower.contains("screenshot") || lower.contains("截图")
                    ? "截图"
                    : (ext.lowercased() == "pdf" ? "文档" : "文件"))
            let pat = aiPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{date}_{kind}_{topic}" : aiPattern
            let rendered =
                pat
                .replacingOccurrences(of: "{date}", with: dStr)
                .replacingOccurrences(of: "{YYYY}", with: String(dStr.prefix(4)))
                .replacingOccurrences(of: "{kind}", with: kindLabel)
                .replacingOccurrences(of: "{topic}", with: topic)
                .replacingOccurrences(of: "{vendor}", with: "General")
                .replacingOccurrences(of: "{index}", with: String(format: "%02d", index + 1))
            return applyToExtension ? rendered : (rendered + suffix)
        }

        return target + suffix
    }

    private func add(_ token: String, to base: String) -> String {
        switch addPosition {
        case .prefix: return token + base
        case .suffix: return base + token
        }
    }
}

/// 批量重命名预置与重命名日志存储（写入 ~/Library/Application Support/Gotoo/）。
public enum RenamePresetStore {

    public struct Preset: Codable, Identifiable, Sendable {
        public var id: UUID = UUID()
        public var name: String
        public var rule: BatchRenameRule
        public var createdAt: Date = Date()

        public init(id: UUID = UUID(), name: String, rule: BatchRenameRule, createdAt: Date = Date()) {
            self.id = id
            self.name = name
            self.rule = rule
            self.createdAt = createdAt
        }

        private enum CodingKeys: String, CodingKey {
            case id
            case name
            case rule
            case createdAt
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            name = try c.decode(String.self, forKey: .name)
            rule = try c.decode(BatchRenameRule.self, forKey: .rule)
            createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        }
    }

    public static var defaultFileURL: URL {
        SettingsStore.defaultDirectory.appendingPathComponent("rename-presets.json")
    }

    public static var logsDirectory: URL {
        SettingsStore.defaultDirectory.appendingPathComponent("rename-logs", isDirectory: true)
    }

    public static func loadAll(from url: URL = defaultFileURL) -> [Preset] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Preset].self, from: data)) ?? []
    }

    @discardableResult
    public static func save(name: String, rule: BatchRenameRule, to url: URL = defaultFileURL) -> Bool {
        var all = loadAll(from: url)
        if let idx = all.firstIndex(where: { $0.name == name }) {
            all[idx].rule = rule
            all[idx].createdAt = Date()
        } else {
            all.append(Preset(name: name, rule: rule))
        }
        return write(all, to: url)
    }

    public static func delete(id: UUID, from url: URL = defaultFileURL) {
        var all = loadAll(from: url)
        all.removeAll { $0.id == id }
        _ = write(all, to: url)
    }

    @discardableResult
    public static func writeLog(lines: [String], directory: URL = logsDirectory) -> URL? {
        guard !lines.isEmpty else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("rename-\(formatDate(Date(), format: "yyyyMMdd-HHmmss")).log")
        let header = "Gotoo 批量重命名日志\n时间：\(Date())\n变更数：\(lines.count)\n\n"
        do {
            try (header + lines.joined(separator: "\n")).write(to: file, atomically: true, encoding: .utf8)
            return file
        } catch {
            return nil
        }
    }

    static let templateSeqRegex = try? NSRegularExpression(pattern: #"\$(n+)"#)
    private static let regexLock = NSLock()
    nonisolated(unsafe) private static var regexCache: [String: NSRegularExpression?] = [:]
    private static let dateFormatterLock = NSLock()
    nonisolated(unsafe) private static var dateFormatterCache: [String: DateFormatter] = [:]

    static func cachedRegex(pattern: String) -> NSRegularExpression? {
        regexLock.withLock {
            if let cached = regexCache[pattern] {
                return cached
            }
            let compiled = try? NSRegularExpression(pattern: pattern)
            if regexCache.count >= 32 {
                regexCache.removeAll()
            }
            regexCache.updateValue(compiled, forKey: pattern)
            return compiled
        }
    }

    static func formatDate(_ date: Date, format: String) -> String {
        dateFormatterLock.withLock {
            let fmt: DateFormatter
            if let cached = dateFormatterCache[format] {
                fmt = cached
            } else {
                let created = DateFormatter()
                created.dateFormat = format
                if dateFormatterCache.count >= 32 {
                    dateFormatterCache.removeAll()
                }
                dateFormatterCache[format] = created
                fmt = created
            }
            return fmt.string(from: date)
        }
    }

    private static func write(_ presets: [Preset], to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(presets)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
