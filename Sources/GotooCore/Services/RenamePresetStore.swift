import Foundation
import GotooAI
import os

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
        case exifCapture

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
            case .exifCapture: return GotooL10n.text("enum.batchRename.dateSource.exifCapture", defaultValue: "EXIF Capture Date")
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

    public var usesExifMetadata: Bool {
        if mode == .date && dateSource == .exifCapture {
            return true
        }
        if mode == .template {
            if dateSource == .exifCapture {
                return true
            }
            return templateText.contains("$exifDate")
                || templateText.contains("$camera")
                || templateText.contains("$width")
                || templateText.contains("$height")
        }
        return false
    }

    public func resolvedReferenceDate(for entry: FileEntry, metadata: BatchRenameFileMetadata? = nil) -> Date {
        switch dateSource {
        case .current: return Date()
        case .modified: return entry.modificationDate ?? Date()
        case .created: return entry.creationDate ?? Date()
        case .exifCapture: return metadata?.exifCaptureDate ?? entry.modificationDate ?? Date()
        }
    }

    public func apply(to entry: FileEntry, index: Int, metadata: BatchRenameFileMetadata? = nil) -> String {
        let refDate = resolvedReferenceDate(for: entry, metadata: metadata)
        return apply(
            to: entry.name,
            index: index,
            referenceDate: refDate,
            metadata: metadata,
            exifFallbackDate: entry.modificationDate
        )
    }

    /// 对单个文件名应用规则。
    public func apply(
        to name: String,
        index: Int,
        referenceDate: Date = Date(),
        metadata: BatchRenameFileMetadata? = nil,
        exifFallbackDate: Date? = nil
    ) -> String {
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
            let formattedExifDate: String
            if let exifDate = metadata?.exifCaptureDate {
                formattedExifDate = RenamePresetStore.formatDate(exifDate, format: fmtStr)
            } else if let fallbackDate = exifFallbackDate {
                formattedExifDate = RenamePresetStore.formatDate(fallbackDate, format: fmtStr)
            } else {
                formattedExifDate = ""
            }
            let cameraToken = metadata?.sanitizedCameraModel ?? ""
            let widthToken = metadata?.pixelWidth.map(String.init) ?? ""
            let heightToken = metadata?.pixelHeight.map(String.init) ?? ""
            var out = templateText
            out = out.replacingOccurrences(of: "$name", with: stem)
            out = out.replacingOccurrences(of: "$ext", with: ext)
            out = out.replacingOccurrences(of: "$exifDate", with: formattedExifDate)
            out = out.replacingOccurrences(of: "$date", with: formattedDate)
            out = out.replacingOccurrences(of: "$camera", with: cameraToken)
            out = out.replacingOccurrences(of: "$width", with: widthToken)
            out = out.replacingOccurrences(of: "$height", with: heightToken)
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

/// 单文件 EXIF / 图像元数据（供批量重命名规则离线求值）。
public struct BatchRenameFileMetadata: Sendable, Equatable {
    public var exifCaptureDate: Date?
    public var cameraModel: String?
    public var pixelWidth: Int?
    public var pixelHeight: Int?

    public init(
        exifCaptureDate: Date? = nil,
        cameraModel: String? = nil,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil
    ) {
        self.exifCaptureDate = exifCaptureDate
        self.cameraModel = cameraModel
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    public static func from(_ imageMetadata: ImageMetadata) -> BatchRenameFileMetadata {
        BatchRenameFileMetadata(
            exifCaptureDate: imageMetadata.captureDate,
            cameraModel: imageMetadata.cameraModel,
            pixelWidth: imageMetadata.width,
            pixelHeight: imageMetadata.height
        )
    }

    /// 去除不适合作为文件名的路径分隔符与控制字符。
    public var sanitizedCameraModel: String {
        guard let cameraModel else { return "" }
        let cleaned =
            cameraModel
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned
    }
}

/// 批量重命名管线中的单个可开关步骤。
public struct BatchRenameStep: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID = UUID()
    public var isEnabled: Bool = true
    public var rule: BatchRenameRule = BatchRenameRule()

    public init(id: UUID = UUID(), isEnabled: Bool = true, rule: BatchRenameRule = BatchRenameRule()) {
        self.id = id
        self.isEnabled = isEnabled
        self.rule = rule
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case isEnabled
        case rule
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        rule = try c.decodeIfPresent(BatchRenameRule.self, forKey: .rule) ?? BatchRenameRule()
    }
}

/// 多步骤批量重命名管线求值器。
public enum BatchRenamePipeline {
    public static func anyStepUsesExif(_ steps: [BatchRenameStep]) -> Bool {
        steps.contains { $0.isEnabled && $0.rule.usesExifMetadata }
    }

    public static func apply(
        steps: [BatchRenameStep],
        to entry: FileEntry,
        index: Int,
        metadata: BatchRenameFileMetadata? = nil,
        aiOverrideName: String? = nil
    ) -> String {
        var currentName = entry.name
        for step in steps where step.isEnabled {
            if step.rule.mode == .aiSemantic, let aiOverrideName, !aiOverrideName.isEmpty {
                currentName = aiOverrideName
                continue
            }
            let refDate = step.rule.resolvedReferenceDate(for: entry, metadata: metadata)
            currentName = step.rule.apply(
                to: currentName,
                index: index,
                referenceDate: refDate,
                metadata: metadata,
                exifFallbackDate: entry.modificationDate
            )
        }
        return currentName
    }

    public static func apply(
        rules: [BatchRenameRule],
        to name: String,
        index: Int,
        referenceDate: Date = Date(),
        metadata: BatchRenameFileMetadata? = nil,
        exifFallbackDate: Date? = nil
    ) -> String {
        var currentName = name
        for rule in rules {
            let refDate = (rule.dateSource == .exifCapture) ? (metadata?.exifCaptureDate ?? exifFallbackDate ?? referenceDate) : referenceDate
            currentName = rule.apply(
                to: currentName,
                index: index,
                referenceDate: refDate,
                metadata: metadata,
                exifFallbackDate: exifFallbackDate
            )
        }
        return currentName
    }
}

/// 批量重命名预置与重命名日志存储（写入 ~/Library/Application Support/Gotoo/）。
public enum RenamePresetStore {

    public struct Preset: Codable, Identifiable, Sendable, Equatable {
        public var id: UUID = UUID()
        public var name: String
        public var rules: [BatchRenameRule]
        public var steps: [BatchRenameStep]?
        public var createdAt: Date = Date()

        /// 向后兼容单规则读取与写入（映射到 `rules` 首项）。
        public var rule: BatchRenameRule {
            get { rules.first ?? BatchRenameRule() }
            set {
                if rules.isEmpty {
                    rules = [newValue]
                } else {
                    rules[0] = newValue
                }
            }
        }

        /// Returns persisted steps (preserving each step's `isEnabled` flag) or synthesizes enabled steps from legacy `rules`.
        public var resolvedSteps: [BatchRenameStep] {
            if let steps, !steps.isEmpty {
                return steps
            }
            let sourceRules = rules.isEmpty ? [BatchRenameRule()] : rules
            return sourceRules.map { BatchRenameStep(isEnabled: true, rule: $0) }
        }

        public init(id: UUID = UUID(), name: String, rule: BatchRenameRule, createdAt: Date = Date()) {
            self.id = id
            self.name = name
            self.rules = [rule]
            self.steps = nil
            self.createdAt = createdAt
        }

        public init(id: UUID = UUID(), name: String, rules: [BatchRenameRule], createdAt: Date = Date()) {
            self.id = id
            self.name = name
            self.rules = rules.isEmpty ? [BatchRenameRule()] : rules
            self.steps = nil
            self.createdAt = createdAt
        }

        public init(id: UUID = UUID(), name: String, steps: [BatchRenameStep], createdAt: Date = Date()) {
            let normalizedSteps = steps.isEmpty ? [BatchRenameStep()] : steps
            self.id = id
            self.name = name
            self.steps = normalizedSteps
            self.rules = normalizedSteps.map(\.rule)
            self.createdAt = createdAt
        }

        private enum CodingKeys: String, CodingKey {
            case id
            case name
            case rule
            case rules
            case steps
            case createdAt
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            name = try c.decode(String.self, forKey: .name)
            let decodedSteps = try c.decodeIfPresent([BatchRenameStep].self, forKey: .steps)
            if let decodedSteps, !decodedSteps.isEmpty {
                steps = decodedSteps
                if let decodedRules = try c.decodeIfPresent([BatchRenameRule].self, forKey: .rules), !decodedRules.isEmpty {
                    rules = decodedRules
                } else {
                    rules = decodedSteps.map(\.rule)
                }
            } else {
                steps = nil
                if let decodedRules = try c.decodeIfPresent([BatchRenameRule].self, forKey: .rules), !decodedRules.isEmpty {
                    rules = decodedRules
                } else {
                    let single = try c.decode(BatchRenameRule.self, forKey: .rule)
                    rules = [single]
                }
            }
            createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            let normalizedRules = rules.isEmpty ? [BatchRenameRule()] : rules
            try c.encode(normalizedRules, forKey: .rules)
            try c.encode(normalizedRules[0], forKey: .rule)
            if let steps, !steps.isEmpty {
                try c.encode(steps, forKey: .steps)
            }
            try c.encode(createdAt, forKey: .createdAt)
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
        save(name: name, rules: [rule], to: url)
    }

    @discardableResult
    public static func save(name: String, rules: [BatchRenameRule], to url: URL = defaultFileURL) -> Bool {
        let normalized = rules.isEmpty ? [BatchRenameRule()] : rules
        var all = loadAll(from: url)
        if let idx = all.firstIndex(where: { $0.name == name }) {
            all[idx].rules = normalized
            all[idx].steps = nil
            all[idx].createdAt = Date()
        } else {
            all.append(Preset(name: name, rules: normalized))
        }
        return write(all, to: url)
    }

    @discardableResult
    public static func save(name: String, steps: [BatchRenameStep], to url: URL = defaultFileURL) -> Bool {
        let normalizedSteps = steps.isEmpty ? [BatchRenameStep()] : steps
        let normalizedRules = normalizedSteps.map(\.rule)
        var all = loadAll(from: url)
        if let idx = all.firstIndex(where: { $0.name == name }) {
            all[idx].rules = normalizedRules
            all[idx].steps = normalizedSteps
            all[idx].createdAt = Date()
        } else {
            all.append(Preset(name: name, steps: normalizedSteps))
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

    private enum RegexCacheEntry {
        case valid(NSRegularExpression)
        case invalid(String)
    }

    static let templateSeqRegex = try? NSRegularExpression(pattern: #"\$(n+)"#)
    private static let regexCache = OSAllocatedUnfairLock(uncheckedState: [String: RegexCacheEntry]())
    private static let dateFormatterCache = OSAllocatedUnfairLock(uncheckedState: [String: DateFormatter]())

    private static func compileOrFetchRegex(pattern: String) -> RegexCacheEntry {
        regexCache.withLockUnchecked { cache in
            if let cached = cache[pattern] {
                return cached
            }
            let entry: RegexCacheEntry
            do {
                entry = .valid(try NSRegularExpression(pattern: pattern))
            } catch {
                let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                entry = .invalid(message.isEmpty ? "Invalid regular expression" : message)
            }
            if cache.count >= 32 {
                cache.removeAll()
            }
            cache[pattern] = entry
            return entry
        }
    }

    /// Validates a regular expression pattern and returns its compilation error message, or `nil` if valid.
    public static func validateRegex(pattern: String) -> String? {
        guard !pattern.isEmpty else { return nil }
        switch compileOrFetchRegex(pattern: pattern) {
        case .valid:
            return nil
        case .invalid(let message):
            return message
        }
    }

    static func cachedRegex(pattern: String) -> NSRegularExpression? {
        switch compileOrFetchRegex(pattern: pattern) {
        case .valid(let regex):
            return regex
        case .invalid:
            return nil
        }
    }

    static func formatDate(_ date: Date, format: String) -> String {
        dateFormatterCache.withLockUnchecked { cache in
            let fmt: DateFormatter
            if let cached = cache[format] {
                fmt = cached
            } else {
                let created = DateFormatter()
                created.dateFormat = format
                if cache.count >= 32 {
                    cache.removeAll()
                }
                cache[format] = created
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
