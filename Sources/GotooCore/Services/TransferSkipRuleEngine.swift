import Foundation
import os

/// Target item kind for a transfer skip rule.
public enum TransferSkipRuleTarget: String, CaseIterable, Codable, Hashable, Sendable {
    case any
    case filesOnly
    case foldersOnly

    public var localizedTitle: String {
        switch self {
        case .any:
            return GotooL10n.text("enum.skipRuleTarget.any", defaultValue: "Files & Folders")
        case .filesOnly:
            return GotooL10n.text("enum.skipRuleTarget.filesOnly", defaultValue: "Files Only")
        case .foldersOnly:
            return GotooL10n.text("enum.skipRuleTarget.foldersOnly", defaultValue: "Folders Only")
        }
    }
}

/// Which string property of an item a transfer skip rule evaluates against.
public enum TransferSkipMatchField: String, CaseIterable, Codable, Hashable, Sendable {
    case name
    case relativePath

    public var localizedTitle: String {
        switch self {
        case .name:
            return GotooL10n.text("enum.skipMatchField.name", defaultValue: "Item Name")
        case .relativePath:
            return GotooL10n.text("enum.skipMatchField.relativePath", defaultValue: "Relative Path")
        }
    }
}

/// Pattern matching engine used by a transfer skip rule.
public enum TransferSkipMatchMode: String, CaseIterable, Codable, Hashable, Sendable {
    case glob
    case regex

    public var localizedTitle: String {
        switch self {
        case .glob:
            return GotooL10n.text("enum.skipMatchMode.glob", defaultValue: "Glob")
        case .regex:
            return GotooL10n.text("enum.skipMatchMode.regex", defaultValue: "Regex")
        }
    }
}

/// How a saved server connection overrides global transfer skip rules.
public enum ServerSkipRuleOverrideMode: String, CaseIterable, Codable, Hashable, Sendable {
    case inherit
    case disableAll
    case customOnly

    public var localizedTitle: String {
        switch self {
        case .inherit:
            return GotooL10n.text("enum.serverSkipMode.inherit", defaultValue: "Inherit Global Rules")
        case .disableAll:
            return GotooL10n.text("enum.serverSkipMode.disableAll", defaultValue: "Disable All Skip Rules")
        case .customOnly:
            return GotooL10n.text("enum.serverSkipMode.customOnly", defaultValue: "Use Server Rules Only")
        }
    }
}

/// A single toggleable transfer skip rule supporting glob/regex patterns, target type, size, and modification-date thresholds.
public struct TransferSkipRule: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var presetKey: String?
    public var name: String
    public var isEnabled: Bool
    public var target: TransferSkipRuleTarget
    public var matchField: TransferSkipMatchField
    public var matchMode: TransferSkipMatchMode
    public var patterns: [String]
    public var minSizeBytes: Int64?
    public var maxSizeBytes: Int64?
    public var minModifiedAgeHours: Double?
    public var maxModifiedAgeHours: Double?

    public init(
        id: UUID = UUID(),
        presetKey: String? = nil,
        name: String,
        isEnabled: Bool = true,
        target: TransferSkipRuleTarget = .any,
        matchField: TransferSkipMatchField = .name,
        matchMode: TransferSkipMatchMode = .glob,
        patterns: [String] = [],
        minSizeBytes: Int64? = nil,
        maxSizeBytes: Int64? = nil,
        minModifiedAgeHours: Double? = nil,
        maxModifiedAgeHours: Double? = nil
    ) {
        self.id = id
        self.presetKey = presetKey
        self.name = name
        self.isEnabled = isEnabled
        self.target = target
        self.matchField = matchField
        self.matchMode = matchMode
        self.patterns = patterns
        self.minSizeBytes = minSizeBytes
        self.maxSizeBytes = maxSizeBytes
        self.minModifiedAgeHours = minModifiedAgeHours
        self.maxModifiedAgeHours = maxModifiedAgeHours
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case presetKey
        case name
        case isEnabled
        case target
        case matchField
        case matchMode
        case patterns
        case minSizeBytes
        case maxSizeBytes
        case minModifiedAgeHours
        case maxModifiedAgeHours
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        presetKey = try c.decodeIfPresent(String.self, forKey: .presetKey)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        target = try c.decodeIfPresent(TransferSkipRuleTarget.self, forKey: .target) ?? .any
        matchField = try c.decodeIfPresent(TransferSkipMatchField.self, forKey: .matchField) ?? .name
        matchMode = try c.decodeIfPresent(TransferSkipMatchMode.self, forKey: .matchMode) ?? .glob
        patterns = try c.decodeIfPresent([String].self, forKey: .patterns) ?? []
        minSizeBytes = try c.decodeIfPresent(Int64.self, forKey: .minSizeBytes)
        maxSizeBytes = try c.decodeIfPresent(Int64.self, forKey: .maxSizeBytes)
        minModifiedAgeHours = try c.decodeIfPresent(Double.self, forKey: .minModifiedAgeHours)
        maxModifiedAgeHours = try c.decodeIfPresent(Double.self, forKey: .maxModifiedAgeHours)
    }
}

/// Lightweight value describing a local or remote item evaluated against transfer skip rules.
public struct TransferSkipCandidate: Sendable, Hashable {
    public let name: String
    public let relativePath: String
    public let isDirectory: Bool
    public let fileSize: Int64?
    public let modificationDate: Date?

    public init(
        name: String,
        relativePath: String? = nil,
        isDirectory: Bool,
        fileSize: Int64? = nil,
        modificationDate: Date? = nil
    ) {
        self.name = name
        self.relativePath = Self.normalizeRelativePath(relativePath ?? name)
        self.isDirectory = isDirectory
        self.fileSize = fileSize
        self.modificationDate = modificationDate
    }

    public init(entry: FileEntry, relativePath: String? = nil) {
        self.init(
            name: entry.name,
            relativePath: relativePath ?? entry.name,
            isDirectory: entry.isDirectory,
            fileSize: entry.fileSize,
            modificationDate: entry.modificationDate
        )
    }

    public init(localURL: URL, relativePath: String? = nil, isDirectory knownIsDirectory: Bool? = nil) {
        let rv = try? localURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        let isDir = knownIsDirectory ?? (rv?.isDirectory == true)
        let size: Int64? = isDir ? nil : rv?.fileSize.map { Int64(max(0, $0)) }
        self.init(
            name: localURL.lastPathComponent,
            relativePath: relativePath ?? localURL.lastPathComponent,
            isDirectory: isDir,
            fileSize: size,
            modificationDate: rv?.contentModificationDate
        )
    }

    private static func normalizeRelativePath(_ raw: String) -> String {
        var normalized = raw.replacingOccurrences(of: "\\", with: "/")
        while normalized.hasPrefix("/") {
            normalized.removeFirst()
        }
        while normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }
}

/// Unified transfer skip rule evaluator modeled on `FileColoringService`, backed by a thread-safe compiled pattern cache.
public enum TransferSkipRuleEngine {

    public enum BuiltInPresetKey {
        public static let macOSMetadata = "macos-metadata"
        public static let gitMetadata = "git-metadata"
        public static let nodeBuildArtifacts = "node-build-artifacts"
        public static let tempFiles = "temp-files"
    }

    private static let ruleCache = CompiledSkipRuleCache()
    private static let globalState = LockedGlobalSkipConfig()

    /// Sensible built-in developer skip presets.
    public static var defaultPresetRules: [TransferSkipRule] {
        [
            TransferSkipRule(
                presetKey: BuiltInPresetKey.macOSMetadata,
                name: GotooL10n.text("skipRules.preset.macOSMetadata", defaultValue: "macOS Metadata (.DS_Store, __MACOSX)"),
                isEnabled: true,
                target: .any,
                matchField: .name,
                matchMode: .glob,
                patterns: [".DS_Store", "._*", "__MACOSX", ".Spotlight-V100", ".Trashes"]
            ),
            TransferSkipRule(
                presetKey: BuiltInPresetKey.gitMetadata,
                name: GotooL10n.text("skipRules.preset.gitMetadata", defaultValue: "Git Metadata (.git)"),
                isEnabled: true,
                target: .foldersOnly,
                matchField: .name,
                matchMode: .glob,
                patterns: [".git"]
            ),
            TransferSkipRule(
                presetKey: BuiltInPresetKey.nodeBuildArtifacts,
                name: GotooL10n.text("skipRules.preset.nodeBuild", defaultValue: "Node & Build Artifacts (node_modules, .next)"),
                isEnabled: true,
                target: .foldersOnly,
                matchField: .name,
                matchMode: .glob,
                patterns: ["node_modules", ".next", ".nuxt", ".turbo", ".parcel-cache", "__pycache__"]
            ),
            TransferSkipRule(
                presetKey: BuiltInPresetKey.tempFiles,
                name: GotooL10n.text("skipRules.preset.tempFiles", defaultValue: "Temporary & Swap Files (*.tmp, *.swp)"),
                isEnabled: true,
                target: .filesOnly,
                matchField: .name,
                matchMode: .glob,
                patterns: ["*.tmp", "*.temp", "*.swp", "*.swo", "*~", "Thumbs.db", "desktop.ini"]
            ),
        ]
    }

    /// Updates the thread-safe in-memory mirror of global skip rule settings so Preferences changes apply immediately.
    public static func configureGlobal(enabled: Bool, rules: [TransferSkipRule]) {
        globalState.update(enabled: enabled, rules: rules)
    }

    /// Resolves effective enabled rules combining global settings and an optional per-server override.
    public static func resolveRules(
        globalEnabled: Bool,
        globalRules: [TransferSkipRule],
        server: ServerConnectionConfig? = nil
    ) -> [TransferSkipRule] {
        guard let server else {
            return globalEnabled ? globalRules.filter(\.isEnabled) : []
        }

        switch server.skipRuleOverrideMode {
        case .disableAll:
            return []
        case .customOnly:
            return server.customSkipRules.filter(\.isEnabled)
        case .inherit:
            let disabledTokens = Set(
                server.disabledSkipPresetKeys
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }
            )
            var resolved: [TransferSkipRule] = []
            if globalEnabled {
                for rule in globalRules where rule.isEnabled {
                    if isRuleDisabled(rule, disabledTokens: disabledTokens) {
                        continue
                    }
                    resolved.append(rule)
                }
            }
            resolved.append(contentsOf: server.customSkipRules.filter(\.isEnabled))
            return resolved
        }
    }

    /// Resolves currently active skip rules from the live global store plus an optional server profile.
    public static func resolveActiveRules(for server: ServerConnectionConfig? = nil) -> [TransferSkipRule] {
        let current = globalState.snapshot()
        return resolveRules(globalEnabled: current.enabled, globalRules: current.rules, server: server)
    }

    /// Returns `true` if the candidate matches any enabled rule in `rules`.
    public static func shouldSkip(
        _ candidate: TransferSkipCandidate,
        rules: [TransferSkipRule],
        now: Date = Date()
    ) -> Bool {
        matchingRule(for: candidate, rules: rules, now: now) != nil
    }

    /// Returns the first enabled rule matching `candidate`, or `nil`.
    public static func matchingRule(
        for candidate: TransferSkipCandidate,
        rules: [TransferSkipRule],
        now: Date = Date()
    ) -> TransferSkipRule? {
        guard !rules.isEmpty else { return nil }
        for rule in rules where rule.isEnabled {
            let compiled = ruleCache.compiled(for: rule)
            if matches(candidate: candidate, rule: rule, compiled: compiled, now: now) {
                return rule
            }
        }
        return nil
    }

    /// Returns `true` if a single rule matches `candidate`.
    public static func matches(
        candidate: TransferSkipCandidate,
        rule: TransferSkipRule,
        now: Date = Date()
    ) -> Bool {
        guard rule.isEnabled else { return false }
        let compiled = ruleCache.compiled(for: rule)
        return matches(candidate: candidate, rule: rule, compiled: compiled, now: now)
    }

    /// Extracts safe glob exclusion patterns from active glob-based skip rules for archive compression (`zip`/`tar`).
    public static func activeArchiveExcludePatterns(rules: [TransferSkipRule]? = nil) -> [String] {
        let effectiveRules = rules ?? resolveActiveRules()
        guard !effectiveRules.isEmpty else { return [] }
        var seen: Set<String> = []
        var result: [String] = []
        for rule in effectiveRules where rule.isEnabled && rule.matchMode == .glob {
            // Rules with size or modification-date thresholds cannot be represented as static archive globs.
            if rule.minSizeBytes != nil || rule.maxSizeBytes != nil || rule.minModifiedAgeHours != nil || rule.maxModifiedAgeHours != nil {
                continue
            }
            for rawPattern in rule.patterns {
                let pat = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
                guard isSafeArchivePattern(pat) else { continue }
                if seen.insert(pat).inserted {
                    result.append(pat)
                }
                if !pat.contains("/") {
                    let nested = "*/\(pat)"
                    if seen.insert(nested).inserted {
                        result.append(nested)
                    }
                    if rule.target != .filesOnly {
                        let dirContents = "*/\(pat)/*"
                        if seen.insert(dirContents).inserted {
                            result.append(dirContents)
                        }
                        let rootDirContents = "\(pat)/*"
                        if seen.insert(rootDirContents).inserted {
                            result.append(rootDirContents)
                        }
                    }
                }
            }
        }
        return result
    }

    internal struct DirectoryMoveInspection: Sendable, Equatable {
        let containsSkippedItem: Bool
        let nonSkippedBytes: Int64
    }

    internal static func rulesRequireFileSize(_ rules: [TransferSkipRule]) -> Bool {
        rules.contains { rule in
            rule.isEnabled && ((rule.minSizeBytes ?? 0) > 0 || (rule.maxSizeBytes ?? -1) >= 0)
        }
    }

    internal static func rulesRequireModificationDate(_ rules: [TransferSkipRule]) -> Bool {
        rules.contains { rule in
            rule.isEnabled && ((rule.minModifiedAgeHours ?? 0) > 0 || (rule.maxModifiedAgeHours ?? 0) > 0)
        }
    }

    /// Fast pre-check used by local same-volume `.move` to determine whether a directory contains any skipped descendant.
    public static func directoryContainsSkippedItem(
        at directoryURL: URL,
        rules: [TransferSkipRule],
        now: Date = Date()
    ) -> Bool {
        let enabledRules = rules.filter(\.isEnabled)
        guard !enabledRules.isEmpty else { return false }
        let fm = FileManager.default
        let resolvedRoot = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        let basePath = resolvedRoot.path
        let basePrefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        let needsFileSize = rulesRequireFileSize(enabledRules)
        let needsModificationDate = rulesRequireModificationDate(enabledRules)
        var resourceKeys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        if needsFileSize {
            resourceKeys.append(.fileSizeKey)
        }
        if needsModificationDate {
            resourceKeys.append(.contentModificationDateKey)
        }
        let resourceKeySet = Set(resourceKeys)
        guard
            let enumerator = fm.enumerator(
                at: resolvedRoot,
                includingPropertiesForKeys: resourceKeys,
                options: []
            )
        else {
            return false
        }
        let slashSet = CharacterSet(charactersIn: "/")
        while let item = enumerator.nextObject() as? URL {
            let rv = try? item.resourceValues(forKeys: resourceKeySet)
            if rv?.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            let itemPath = item.standardizedFileURL.path
            guard itemPath.hasPrefix(basePrefix) else { continue }
            let rel = String(itemPath.dropFirst(basePrefix.count)).trimmingCharacters(in: slashSet)
            guard !rel.isEmpty else { continue }
            let isDir = rv?.isDirectory == true
            let candidate = TransferSkipCandidate(
                name: item.lastPathComponent,
                relativePath: rel,
                isDirectory: isDir,
                fileSize: (isDir || !needsFileSize) ? nil : rv?.fileSize.map { Int64(max(0, $0)) },
                modificationDate: needsModificationDate ? rv?.contentModificationDate : nil
            )
            if shouldSkip(candidate, rules: enabledRules, now: now) {
                return true
            }
        }
        return false
    }

    /// Single-pass inspection for same-volume local directory moves: detects skipped descendants while tallying
    /// non-skipped file bytes so fallback copies do not need a second `FileService.totalByteSize` traversal.
    internal static func inspectDirectoryForMove(
        at directoryURL: URL,
        rules: [TransferSkipRule],
        now: Date = Date()
    ) -> DirectoryMoveInspection {
        let enabledRules = rules.filter(\.isEnabled)
        guard !enabledRules.isEmpty else {
            return DirectoryMoveInspection(containsSkippedItem: false, nonSkippedBytes: 0)
        }
        let fm = FileManager.default
        let resolvedRoot = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        let basePath = resolvedRoot.path
        let basePrefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        let needsModificationDate = rulesRequireModificationDate(enabledRules)
        var resourceKeys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        if needsModificationDate {
            resourceKeys.append(.contentModificationDateKey)
        }
        let resourceKeySet = Set(resourceKeys)
        guard
            let enumerator = fm.enumerator(
                at: resolvedRoot,
                includingPropertiesForKeys: resourceKeys,
                options: []
            )
        else {
            return DirectoryMoveInspection(containsSkippedItem: false, nonSkippedBytes: 0)
        }
        let slashSet = CharacterSet(charactersIn: "/")
        var containsSkipped = false
        var nonSkippedBytes: Int64 = 0
        while let item = enumerator.nextObject() as? URL {
            let rv = try? item.resourceValues(forKeys: resourceKeySet)
            if rv?.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            let itemPath = item.standardizedFileURL.path
            guard itemPath.hasPrefix(basePrefix) else { continue }
            let rel = String(itemPath.dropFirst(basePrefix.count)).trimmingCharacters(in: slashSet)
            guard !rel.isEmpty else { continue }
            let isDir = rv?.isDirectory == true
            let fileSize: Int64? = isDir ? nil : rv?.fileSize.map { Int64(max(0, $0)) }
            let candidate = TransferSkipCandidate(
                name: item.lastPathComponent,
                relativePath: rel,
                isDirectory: isDir,
                fileSize: fileSize,
                modificationDate: needsModificationDate ? rv?.contentModificationDate : nil
            )
            if shouldSkip(candidate, rules: enabledRules, now: now) {
                containsSkipped = true
                if isDir {
                    enumerator.skipDescendants()
                }
                continue
            }
            if !isDir, let size = fileSize {
                nonSkippedBytes += size
            }
        }
        return DirectoryMoveInspection(
            containsSkippedItem: containsSkipped,
            nonSkippedBytes: containsSkipped ? nonSkippedBytes : 0
        )
    }

    /// Validates whether a user-supplied regex pattern compiles cleanly.
    public static func isValidRegex(_ pattern: String) -> Bool {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return (try? NSRegularExpression(pattern: trimmed, options: [.caseInsensitive])) != nil
    }

    // MARK: - Private matching logic

    private static func isRuleDisabled(_ rule: TransferSkipRule, disabledTokens: Set<String>) -> Bool {
        guard !disabledTokens.isEmpty else { return false }
        if let key = rule.presetKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            !key.isEmpty,
            disabledTokens.contains(key)
        {
            return true
        }
        if disabledTokens.contains(rule.id.uuidString.lowercased()) {
            return true
        }
        let lowerName = rule.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !lowerName.isEmpty, disabledTokens.contains(lowerName) {
            return true
        }
        return false
    }

    private static func isSafeArchivePattern(_ pattern: String) -> Bool {
        !pattern.isEmpty
            && !pattern.contains("\0")
            && !pattern.hasPrefix("-")
            && !pattern.hasPrefix("@")
    }

    private static func matches(
        candidate: TransferSkipCandidate,
        rule: TransferSkipRule,
        compiled: CompiledSkipRule,
        now: Date
    ) -> Bool {
        switch rule.target {
        case .any:
            break
        case .filesOnly:
            if candidate.isDirectory { return false }
        case .foldersOnly:
            if !candidate.isDirectory { return false }
        }

        let hasPatternCondition = !compiled.cleanedPatterns.isEmpty
        let hasSizeCondition = (rule.minSizeBytes ?? 0) > 0 || (rule.maxSizeBytes ?? -1) >= 0
        let hasDateCondition = (rule.minModifiedAgeHours ?? 0) > 0 || (rule.maxModifiedAgeHours ?? 0) > 0

        // Guard against vacuous rules matching every item.
        guard hasPatternCondition || hasSizeCondition || hasDateCondition else {
            return false
        }

        if hasPatternCondition {
            let subject: String = (rule.matchField == .relativePath) ? candidate.relativePath : candidate.name
            var patternMatched = false
            switch rule.matchMode {
            case .glob:
                for glob in compiled.compiledGlobs {
                    if glob.matches(subject) {
                        patternMatched = true
                        break
                    }
                }
            case .regex:
                let range = NSRange(subject.startIndex..<subject.endIndex, in: subject)
                for regex in compiled.compiledRegexes {
                    if regex.firstMatch(in: subject, range: range) != nil {
                        patternMatched = true
                        break
                    }
                }
            }
            if !patternMatched {
                return false
            }
        }

        if let minSize = rule.minSizeBytes, minSize > 0 {
            guard !candidate.isDirectory, let size = candidate.fileSize, size >= minSize else {
                return false
            }
        }

        if let maxSize = rule.maxSizeBytes, maxSize >= 0 {
            guard !candidate.isDirectory, let size = candidate.fileSize, size <= maxSize else {
                return false
            }
        }

        if let minAgeHours = rule.minModifiedAgeHours, minAgeHours > 0 {
            guard let mdate = candidate.modificationDate else { return false }
            let age = now.timeIntervalSince(mdate)
            if age < minAgeHours * 3600 {
                return false
            }
        }

        if let maxAgeHours = rule.maxModifiedAgeHours, maxAgeHours > 0 {
            guard let mdate = candidate.modificationDate else { return false }
            let age = now.timeIntervalSince(mdate)
            if age < -60 || age > maxAgeHours * 3600 {
                return false
            }
        }

        return true
    }
}

// MARK: - Thread-safe Global Mirror & Compiled Pattern Cache

private final class LockedGlobalSkipConfig: Sendable {
    private struct State: Sendable {
        var enabled: Bool = true
        var rules: [TransferSkipRule] = TransferSkipRuleEngine.defaultPresetRules
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func update(enabled: Bool, rules: [TransferSkipRule]) {
        state.withLock { state in
            state.enabled = enabled
            state.rules = rules
        }
    }

    func snapshot() -> (enabled: Bool, rules: [TransferSkipRule]) {
        state.withLock { ($0.enabled, $0.rules) }
    }
}

private struct CompiledSkipRuleKey: Hashable, Sendable {
    let matchMode: TransferSkipMatchMode
    let patterns: [String]

    init(rule: TransferSkipRule) {
        self.matchMode = rule.matchMode
        self.patterns = rule.patterns
    }
}

private struct CompiledGlobPattern: @unchecked Sendable {
    let raw: String
    let regex: NSRegularExpression?

    init(pattern: String) {
        self.raw = pattern
        let regexStr = Self.globToRegex(pattern)
        self.regex = try? NSRegularExpression(pattern: regexStr, options: [.caseInsensitive])
    }

    func matches(_ subject: String) -> Bool {
        if Self.isFastASCII(subject), Self.isFastASCII(raw) {
            let hasWildcard = raw.contains("*") || raw.contains("?")
            if !hasWildcard {
                return Self.asciiCaseInsensitiveEquals(subject, raw)
            } else if raw == "*" {
                return true
            } else if raw.first == "*" {
                let suffix = raw.dropFirst()
                if !suffix.contains("*"), !suffix.contains("?") {
                    return Self.asciiCaseInsensitiveHasSuffix(subject, suffix)
                }
            } else if raw.last == "*" {
                let prefix = raw.dropLast()
                if !prefix.contains("*"), !prefix.contains("?") {
                    return Self.asciiCaseInsensitiveHasPrefix(subject, prefix)
                }
            }
        }
        guard let regex else { return false }
        let range = NSRange(subject.startIndex..<subject.endIndex, in: subject)
        return regex.firstMatch(in: subject, range: range) != nil
    }

    private static func globToRegex(_ pattern: String) -> String {
        var out = "^"
        var idx = pattern.startIndex
        while idx < pattern.endIndex {
            let ch = pattern[idx]
            if ch == "*" {
                let next = pattern.index(after: idx)
                if next < pattern.endIndex, pattern[next] == "*" {
                    out += ".*"
                    idx = pattern.index(after: next)
                    continue
                }
                out += ".*"
            } else if ch == "?" {
                out += "."
            } else {
                out += NSRegularExpression.escapedPattern(for: String(ch))
            }
            idx = pattern.index(after: idx)
        }
        out += "$"
        return out
    }

    private static func isFastASCII(_ text: String) -> Bool {
        for byte in text.utf8 {
            if byte >= 0x80 || byte == 0x0A || byte == 0x0D || byte == 0x0B || byte == 0x0C {
                return false
            }
        }
        return true
    }

    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? (byte &+ 0x20) : byte
    }

    private static func asciiCaseInsensitiveEquals(_ lhs: String, _ rhs: String) -> Bool {
        let l = lhs.utf8
        let r = rhs.utf8
        guard l.count == r.count else { return false }
        for (lb, rb) in zip(l, r) where asciiLower(lb) != asciiLower(rb) {
            return false
        }
        return true
    }

    private static func asciiCaseInsensitiveHasPrefix(_ text: String, _ prefix: Substring) -> Bool {
        let t = text.utf8
        let p = prefix.utf8
        guard t.count >= p.count else { return false }
        for (tb, pb) in zip(t, p) where asciiLower(tb) != asciiLower(pb) {
            return false
        }
        return true
    }

    private static func asciiCaseInsensitiveHasSuffix(_ text: String, _ suffix: Substring) -> Bool {
        let t = text.utf8
        let s = suffix.utf8
        guard t.count >= s.count else { return false }
        let start = t.index(t.endIndex, offsetBy: -s.count)
        for (tb, sb) in zip(t[start...], s) where asciiLower(tb) != asciiLower(sb) {
            return false
        }
        return true
    }
}

private struct CompiledSkipRule: @unchecked Sendable {
    let cleanedPatterns: [String]
    let compiledGlobs: [CompiledGlobPattern]
    let compiledRegexes: [NSRegularExpression]

    init(key: CompiledSkipRuleKey) {
        let cleaned = key.patterns
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.cleanedPatterns = cleaned
        switch key.matchMode {
        case .glob:
            self.compiledGlobs = cleaned.map { CompiledGlobPattern(pattern: $0) }
            self.compiledRegexes = []
        case .regex:
            self.compiledGlobs = []
            // Invalid regexes compile to nil and are safely omitted without crashing transfer workers.
            self.compiledRegexes = cleaned.compactMap {
                try? NSRegularExpression(pattern: $0, options: [.caseInsensitive])
            }
        }
    }
}

private final class CompiledSkipRuleCache: Sendable {
    private struct State: Sendable {
        var entries: [CompiledSkipRuleKey: CompiledSkipRule] = [:]
        var order: [CompiledSkipRuleKey] = []
    }

    private let maxEntries = 256
    private let state = OSAllocatedUnfairLock(initialState: State())

    func compiled(for rule: TransferSkipRule) -> CompiledSkipRule {
        let key = CompiledSkipRuleKey(rule: rule)
        if let cached = state.withLock({ $0.entries[key] }) {
            return cached
        }
        let built = CompiledSkipRule(key: key)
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
