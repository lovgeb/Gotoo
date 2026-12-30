import AppKit
import Foundation
import os

/// 「按规则为文件与文件夹着色」求值引擎（纯内存匹配，列表滚动零磁盘 I/O）。
public enum FileColoringService {

    private static let ruleCache = CompiledRuleCache()

    public static var defaultPresetRules: [FileColorRule] {
        [
            FileColorRule(
                name: "大文件 (>100 MB)",
                isEnabled: true,
                target: .filesOnly,
                minSizeBytes: 100 * 1024 * 1024,
                textColorHex: "#D97706",
                backgroundColorHex: "#F59E0B"
            ),
            FileColorRule(
                name: "24 小时内修改",
                isEnabled: true,
                target: .any,
                maxModifiedAgeHours: 24,
                textColorHex: "#059669",
                backgroundColorHex: "#10B981"
            ),
            FileColorRule(
                name: "归档压缩包",
                isEnabled: true,
                target: .filesOnly,
                extensions: ["zip", "tar", "gz", "tgz", "7z", "rar", "bz2", "xz"],
                textColorHex: "#7C3AED",
                backgroundColorHex: "#8B5CF6"
            ),
            FileColorRule(
                name: "源代码文件",
                isEnabled: true,
                target: .filesOnly,
                extensions: ["swift", "ts", "tsx", "js", "py", "rs", "go", "c", "cpp", "h"],
                textColorHex: "#2563EB",
                backgroundColorHex: nil
            ),
        ]
    }

    public static func matches(entry: FileEntry, rule: FileColorRule, now: Date = Date()) -> Bool {
        guard rule.isEnabled else { return false }
        let compiled = ruleCache.compiled(for: rule)
        return matches(entry: entry, rule: rule, compiled: compiled, now: now)
    }

    public static func resolveColors(
        for entry: FileEntry,
        rules: [FileColorRule],
        enabled: Bool,
        now: Date = Date()
    ) -> (textColor: NSColor?, backgroundColor: NSColor?) {
        guard enabled else { return (nil, nil) }
        for rule in rules where rule.isEnabled {
            let compiled = ruleCache.compiled(for: rule)
            guard compiled.textColor != nil || compiled.backgroundColor != nil else { continue }
            if matches(entry: entry, rule: rule, compiled: compiled, now: now) {
                return (compiled.textColor, compiled.backgroundColor)
            }
        }
        return (nil, nil)
    }

    private static func matches(
        entry: FileEntry,
        rule: FileColorRule,
        compiled: CompiledRule,
        now: Date
    ) -> Bool {
        switch rule.target {
        case .any:
            break
        case .filesOnly:
            if entry.isDirectory { return false }
        case .foldersOnly:
            if !entry.isDirectory { return false }
        }

        if !compiled.cleanedExtensions.isEmpty {
            if entry.isDirectory || !compiled.cleanedExtensions.contains(entry.fileExtension.lowercased()) {
                return false
            }
        }

        if !compiled.trimmedPattern.isEmpty {
            switch rule.nameMatchMode {
            case .contains:
                if !entry.name.localizedCaseInsensitiveContains(compiled.trimmedPattern) { return false }
            case .prefix:
                if !entry.name.lowercased().hasPrefix(compiled.lowercasedPattern) { return false }
            case .suffix:
                if !entry.name.lowercased().hasSuffix(compiled.lowercasedPattern) { return false }
            case .regex:
                guard let re = compiled.compiledRegex else {
                    return false
                }
                let range = NSRange(entry.name.startIndex..<entry.name.endIndex, in: entry.name)
                if re.firstMatch(in: entry.name, range: range) == nil { return false }
            }
        }

        if let minSize = rule.minSizeBytes, minSize > 0 {
            guard !entry.isDirectory, let size = entry.fileSize, size >= minSize else {
                return false
            }
        }

        if let maxHours = rule.maxModifiedAgeHours, maxHours > 0 {
            guard let mdate = entry.modificationDate else { return false }
            let age = now.timeIntervalSince(mdate)
            if age < -60 || age > maxHours * 3600 {
                return false
            }
        }

        return true
    }
}

private struct CompiledRuleKey: Hashable, Sendable {
    let extensions: [String]
    let namePattern: String
    let nameMatchMode: FileNameMatchMode
    let textColorHex: String?
    let backgroundColorHex: String?

    init(rule: FileColorRule) {
        self.extensions = rule.extensions
        self.namePattern = rule.namePattern
        self.nameMatchMode = rule.nameMatchMode
        self.textColorHex = rule.textColorHex
        self.backgroundColorHex = rule.backgroundColorHex
    }
}

private struct CompiledRule: @unchecked Sendable {
    let cleanedExtensions: Set<String>
    let trimmedPattern: String
    let lowercasedPattern: String
    let compiledRegex: NSRegularExpression?
    let textColor: NSColor?
    let backgroundColor: NSColor?

    init(key: CompiledRuleKey) {
        let exts = key.extensions
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            .filter { !$0.isEmpty }
        self.cleanedExtensions = Set(exts)

        let trimmedPat = key.namePattern.trimmingCharacters(in: .whitespacesAndNewlines)
        self.trimmedPattern = trimmedPat
        self.lowercasedPattern = trimmedPat.lowercased()
        if !trimmedPat.isEmpty, key.nameMatchMode == .regex {
            self.compiledRegex = try? NSRegularExpression(pattern: trimmedPat, options: [.caseInsensitive])
        } else {
            self.compiledRegex = nil
        }

        self.textColor = key.textColorHex.flatMap { LocationColorPalette.nsColor(fromHex: $0) }
        self.backgroundColor = key.backgroundColorHex.flatMap { LocationColorPalette.nsColor(fromHex: $0) }
    }
}

private final class CompiledRuleCache: Sendable {
    private struct State: Sendable {
        var entries: [CompiledRuleKey: CompiledRule] = [:]
        var order: [CompiledRuleKey] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let maxEntries = 256

    func compiled(for rule: FileColorRule) -> CompiledRule {
        let key = CompiledRuleKey(rule: rule)
        if let cached = state.withLock({ $0.entries[key] }) {
            return cached
        }
        let built = CompiledRule(key: key)
        state.withLock { state in
            if state.entries[key] == nil {
                if state.order.count >= maxEntries, let oldest = state.order.first {
                    state.order.removeFirst()
                    state.entries.removeValue(forKey: oldest)
                }
                state.entries[key] = built
                state.order.append(key)
            }
        }
        return built
    }
}
