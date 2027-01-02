import Foundation
import os

/// Logical combinator for a compound search rule group (matching macOS Finder All / Any / None groups).
public enum SearchCompoundOperator: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case all
    case any
    case none

    public var localizedTitle: String {
        switch self {
        case .all:
            return GotooL10n.text("smartFolder.operator.all", defaultValue: "All")
        case .any:
            return GotooL10n.text("smartFolder.operator.any", defaultValue: "Any")
        case .none:
            return GotooL10n.text("smartFolder.operator.none", defaultValue: "None")
        }
    }
}

/// A single node in a structured search rule tree: either a leaf `SearchQuery.Term` or a nested `SearchRuleGroup`.
public indirect enum SearchRuleNode: Codable, Equatable, Hashable, Sendable {
    case term(SearchQuery.Term)
    case group(SearchRuleGroup)

    public var isEmpty: Bool {
        switch self {
        case .term:
            return false
        case .group(let group):
            return group.isEmpty
        }
    }

    public var leafTermCount: Int {
        switch self {
        case .term:
            return 1
        case .group(let group):
            return group.leafTermCount
        }
    }
}

/// A structured compound search rule group supporting nested `All`, `Any`, and `None` predicates.
public struct SearchRuleGroup: Codable, Equatable, Hashable, Sendable {
    public var match: SearchCompoundOperator
    public var nodes: [SearchRuleNode]

    public init(match: SearchCompoundOperator = .all, nodes: [SearchRuleNode] = []) {
        self.match = match
        self.nodes = nodes
    }

    public var isEmpty: Bool {
        nodes.allSatisfy(\.isEmpty)
    }

    public var leafTermCount: Int {
        nodes.reduce(0) { $0 + $1.leafTermCount }
    }

    public var hasCompoundSemantics: Bool {
        if match != .all {
            return true
        }
        return nodes.contains { node in
            if case .group = node { return true }
            return false
        }
    }

    public func allTerms() -> [SearchQuery.Term] {
        var result: [SearchQuery.Term] = []
        for node in nodes {
            switch node {
            case .term(let term):
                result.append(term)
            case .group(let sub):
                result.append(contentsOf: sub.allTerms())
            }
        }
        return result
    }
}

/// 语义与结构化搜索语法解析与匹配器。
/// 支持：空格(AND)、OR / |、-排除、"短语"、/正则/、ext:、kind:、name:、size:>5MB/<10KB、modified:、created:、tag:名称，以及嵌套 All/Any/None 规则组。
public struct SearchQuery: Sendable {

    public enum NameMatchOp: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
        case contains
        case beginsWith
        case endsWith
        case exact
    }

    public enum DateComparison: Codable, Equatable, Hashable, Sendable {
        case withinDays(Int)
        case before(Date)
        case after(Date)
        case between(start: Date, end: Date)
    }

    public enum Term: Codable, Equatable, Hashable, Sendable {
        case text(String, negated: Bool)
        case regex(String, negated: Bool)
        case glob(String, negated: Bool)
        case ext(String, negated: Bool)
        case kind(KindFilter, negated: Bool)
        case size(op: SizeOp, bytes: Int64, negated: Bool)
        case modifiedWithinDays(Int, negated: Bool)
        case tag(String, negated: Bool)
        case name(op: NameMatchOp, value: String, negated: Bool)
        case modifiedDate(DateComparison, negated: Bool)
        case createdDate(DateComparison, negated: Bool)
    }

    public enum KindFilter: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
        case folder
        case image
        case video
        case audio
        case document
        case code
        case archive

        public var displayName: String {
            switch self {
            case .folder: return "文件夹"
            case .image: return "图片"
            case .video: return "视频"
            case .audio: return "音频"
            case .document: return "文档"
            case .code: return "代码"
            case .archive: return "压缩包"
            }
        }

        public static func parse(_ raw: String) -> KindFilter? {
            switch raw.lowercased() {
            case "folder", "dir", "文件夹": return .folder
            case "image", "img", "photo", "图片": return .image
            case "video", "movie", "视频": return .video
            case "audio", "music", "音频": return .audio
            case "doc", "document", "文档", "文稿": return .document
            case "code", "source", "代码": return .code
            case "archive", "zip", "压缩包": return .archive
            default: return nil
            }
        }
    }

    public enum SizeOp: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
        case greaterThan
        case lessThan
    }

    public struct RegexError: Equatable, Hashable, Sendable {
        public let pattern: String
        public let reason: String

        public init(pattern: String, reason: String) {
            self.pattern = pattern
            self.reason = reason
        }
    }

    public struct FilterChip: Identifiable, Equatable, Hashable, Sendable {
        public let id: String
        public let groupIndex: Int
        public let termIndex: Int
        public let term: Term
        public let label: String

        public init(groupIndex: Int, termIndex: Int, term: Term, label: String) {
            self.id = "\(groupIndex)-\(termIndex)-\(label)"
            self.groupIndex = groupIndex
            self.termIndex = termIndex
            self.term = term
            self.label = label
        }
    }

    /// Structured compound rule tree backing both flat text queries and nested Smart Folder criteria.
    public let rootGroup: SearchRuleGroup
    /// 顶层是 OR 组，每组内部是 AND 条件。
    public let orGroups: [[Term]]
    public let rawQuery: String
    /// Minimal `URLResourceKey` set required for directory traversal and matching this query.
    public let requiredResourceKeys: [URLResourceKey]
    /// Compilation diagnostics for any invalid `/regex/` terms in this query, in declaration order.
    public let regexErrors: [RegexError]
    private let evaluationRootGroup: SearchRuleGroup
    private let compiledRegexes: [String: NSRegularExpression]
    private let resolvedTagAliases: [String: [String]]

    /// Returns `true` when at least one `/regex/` term failed to compile.
    public var hasRegexErrors: Bool { !regexErrors.isEmpty }

    /// Unique regular expression patterns in this query that failed `NSRegularExpression` compilation.
    public var invalidRegexPatterns: [String] { regexErrors.map(\.pattern) }

    internal var evaluationRootGroupForTesting: SearchRuleGroup {
        evaluationRootGroup
    }

    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "tiff", "tif", "heic", "heif", "bmp", "svg", "icns",
    ]
    private static let archiveExtensions: Set<String> = [
        "zip", "gz", "tgz", "bz2", "xz", "7z", "rar", "tar",
    ]
    private static let videoExtensions: Set<String> = [
        "mov", "mp4", "m4v", "avi", "mkv", "webm",
    ]
    private static let audioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "flac", "ogg", "aiff",
    ]
    private static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "rtf", "txt", "md", "csv",
    ]
    private static let codeExtensions: Set<String> = [
        "swift", "py", "js", "ts", "tsx", "jsx", "json", "yaml", "yml", "xml", "html", "css", "c", "cpp", "h", "hpp", "rs", "go", "java", "kt", "sh", "zsh",
    ]

    /// Lightweight candidate built from either a URL + minimal `URLResourceValues` or an `ArchiveEntry`.
    /// Mirrors `FileService.makeEntry` / `FileEntry.fromArchiveEntry` derivation rules without hydrating full entries.
    internal struct Candidate {
        private enum Source {
            case fileSystem(URLResourceValues?)
            case archive(ArchiveEntry)
        }

        let name: String
        let fileExtension: String
        let isDirectory: Bool
        let isPackage: Bool
        private let source: Source

        init(url: URL, resourceValues: URLResourceValues?) {
            let resolvedName = url.lastPathComponent
            let resolvedExt =
                url.pathExtension.isEmpty
                ? (resolvedName as NSString).pathExtension.lowercased()
                : url.pathExtension.lowercased()
            self.name = resolvedName
            self.fileExtension = resolvedExt
            self.isDirectory = resourceValues?.isDirectory ?? false
            self.isPackage = resourceValues?.isPackage ?? false
            self.source = .fileSystem(resourceValues)
        }

        init(archiveEntry: ArchiveEntry) {
            let resolvedExt = (archiveEntry.name as NSString).pathExtension.lowercased()
            self.name = archiveEntry.name
            self.fileExtension = resolvedExt
            self.isDirectory = archiveEntry.isDirectory
            self.isPackage = false
            self.source = .archive(archiveEntry)
        }

        var isImage: Bool {
            SearchQuery.imageExtensions.contains(fileExtension)
        }

        var isArchive: Bool {
            SearchQuery.archiveExtensions.contains(fileExtension)
        }

        var fileSize: Int64? {
            switch source {
            case .fileSystem(let resourceValues):
                if isDirectory && !isPackage { return nil }
                let rawSize = resourceValues?.fileSize ?? resourceValues?.totalFileSize
                return rawSize.map { Int64($0) }
            case .archive(let entry):
                return entry.isDirectory ? nil : entry.uncompressedSize
            }
        }

        var modificationDate: Date? {
            switch source {
            case .fileSystem(let resourceValues):
                return resourceValues?.contentModificationDate
            case .archive(let entry):
                return ArchiveBrowseService.parseModifiedDate(entry.modifiedText)
            }
        }

        var creationDate: Date? {
            switch source {
            case .fileSystem(let resourceValues):
                return resourceValues?.creationDate
            case .archive:
                return nil
            }
        }

        var localizedKind: String {
            switch source {
            case .fileSystem(let resourceValues):
                return resourceValues?.localizedTypeDescription
                    ?? (isDirectory ? "文件夹" : (fileExtension.isEmpty ? "文稿" : "\(fileExtension.uppercased()) 文件"))
            case .archive(let entry):
                return FileEntry.archiveLocalizedKind(for: entry, fileExtension: fileExtension)
            }
        }

        var tagNames: [String] {
            switch source {
            case .fileSystem(let resourceValues):
                return resourceValues?.tagNames ?? []
            case .archive:
                return []
            }
        }
    }

    public init(rawQuery: String) {
        self.rawQuery = rawQuery
        let parsed = Self.parse(rawQuery)
        let builtRoot = Self.ruleGroup(fromOrGroups: parsed)
        let evaluationRoot = Self.sortedForEvaluation(builtRoot)
        self.orGroups = parsed
        self.rootGroup = builtRoot
        self.evaluationRootGroup = evaluationRoot
        self.requiredResourceKeys = Self.computeRequiredResourceKeys(for: builtRoot)
        let regexCompilation = Self.compileRegexes(in: builtRoot)
        self.compiledRegexes = regexCompilation.compiled
        self.regexErrors = regexCompilation.errors
        self.resolvedTagAliases = Self.resolveTagAliases(in: evaluationRoot)
    }

    public init(ruleGroup: SearchRuleGroup, rawQuery: String? = nil) {
        let evaluationRoot = Self.sortedForEvaluation(ruleGroup)
        self.rootGroup = ruleGroup
        self.rawQuery = rawQuery ?? Self.serializeGroup(ruleGroup)
        self.orGroups = Self.extractOrGroups(from: ruleGroup)
        self.evaluationRootGroup = evaluationRoot
        self.requiredResourceKeys = Self.computeRequiredResourceKeys(for: ruleGroup)
        let regexCompilation = Self.compileRegexes(in: ruleGroup)
        self.compiledRegexes = regexCompilation.compiled
        self.regexErrors = regexCompilation.errors
        self.resolvedTagAliases = Self.resolveTagAliases(in: evaluationRoot)
    }

    private static func ruleGroup(fromOrGroups groups: [[Term]]) -> SearchRuleGroup {
        let nonEmpty = groups.filter { !$0.isEmpty }
        if nonEmpty.isEmpty {
            return SearchRuleGroup(match: .all, nodes: [])
        }
        if nonEmpty.count == 1 {
            return SearchRuleGroup(match: .all, nodes: nonEmpty[0].map { .term($0) })
        }
        let children: [SearchRuleNode] = nonEmpty.map { andGroup in
            if andGroup.count == 1 {
                return .term(andGroup[0])
            }
            return .group(SearchRuleGroup(match: .all, nodes: andGroup.map { .term($0) }))
        }
        return SearchRuleGroup(match: .any, nodes: children)
    }

    private static func extractOrGroups(from group: SearchRuleGroup) -> [[Term]] {
        guard !group.isEmpty else { return [] }
        switch group.match {
        case .all:
            let flatTerms = group.nodes.compactMap { node -> Term? in
                if case .term(let term) = node { return term }
                return nil
            }
            if flatTerms.count == group.nodes.count {
                return flatTerms.isEmpty ? [] : [flatTerms]
            }
            let all = group.allTerms()
            return all.isEmpty ? [] : [all]
        case .any:
            var groups: [[Term]] = []
            for node in group.nodes {
                switch node {
                case .term(let term):
                    groups.append([term])
                case .group(let sub):
                    let terms = sub.allTerms()
                    if !terms.isEmpty {
                        groups.append(terms)
                    }
                }
            }
            return groups
        case .none:
            let all = group.allTerms()
            return all.isEmpty ? [] : [all]
        }
    }

    private static func sortedForEvaluation(_ group: SearchRuleGroup) -> SearchRuleGroup {
        let sortedNodes = group.nodes.compactMap { node -> SearchRuleNode? in
            switch node {
            case .term:
                return node.isEmpty ? nil : node
            case .group(let sub):
                let prunedSub = sortedForEvaluation(sub)
                guard !prunedSub.nodes.isEmpty else { return nil }
                return .group(prunedSub)
            }
        }.sorted { evaluationCost(of: $0) < evaluationCost(of: $1) }
        return SearchRuleGroup(match: group.match, nodes: sortedNodes)
    }

    private static func evaluationCost(of node: SearchRuleNode) -> Int {
        switch node {
        case .term(let term):
            return evaluationCost(of: term)
        case .group(let sub):
            return 5 + sub.leafTermCount
        }
    }

    /// Validates whether a regular expression pattern compiles with the same options used during search evaluation.
    public static func validateRegexPattern(_ pattern: String) -> Bool {
        do {
            _ = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            return true
        } catch {
            return false
        }
    }

    private static func compileRegexes(
        in group: SearchRuleGroup
    ) -> (compiled: [String: NSRegularExpression], errors: [RegexError]) {
        var regexMap: [String: NSRegularExpression] = [:]
        var errors: [RegexError] = []
        var seenPatterns: Set<String> = []
        for term in group.allTerms() {
            if case .regex(let pattern, _) = term, seenPatterns.insert(pattern).inserted {
                do {
                    regexMap[pattern] = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
                } catch {
                    errors.append(RegexError(pattern: pattern, reason: error.localizedDescription))
                }
            }
        }
        return (regexMap, errors)
    }

    private static func resolveTagAliases(in group: SearchRuleGroup) -> [String: [String]] {
        var aliasMap: [String: [String]] = [:]
        for term in group.allTerms() {
            if case .tag(let needle, _) = term, aliasMap[needle] == nil,
                let aliases = FileService.standardTagAliases(for: needle)
            {
                aliasMap[needle] = aliases
            }
        }
        return aliasMap
    }

    private static func evaluationCost(of term: Term) -> Int {
        switch term {
        case .ext, .kind:
            return 0
        case .name, .regex, .glob:
            return 1
        case .size, .modifiedWithinDays, .modifiedDate, .createdDate:
            return 2
        case .text:
            return 3
        case .tag:
            return 4
        }
    }

    private static func computeRequiredResourceKeys(for group: SearchRuleGroup) -> [URLResourceKey] {
        let terms = group.allTerms()
        guard !terms.isEmpty else {
            return FileService.standardResourceKeys
        }

        var keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        var needsLocalizedKind = false
        var needsSize = false
        var needsModificationDate = false
        var needsCreationDate = false
        var needsTags = false

        for term in terms {
            switch term {
            case .text:
                needsLocalizedKind = true
            case .size:
                needsSize = true
            case .modifiedWithinDays, .modifiedDate:
                needsModificationDate = true
            case .createdDate:
                needsCreationDate = true
            case .tag:
                needsTags = true
            case .regex, .glob, .ext, .kind, .name:
                break
            }
        }

        if needsLocalizedKind {
            keys.append(.localizedTypeDescriptionKey)
        }
        if needsSize {
            keys.append(.fileSizeKey)
            keys.append(.totalFileSizeKey)
        }
        if needsModificationDate {
            keys.append(.contentModificationDateKey)
        }
        if needsCreationDate {
            keys.append(.creationDateKey)
        }
        if needsTags {
            keys.append(.tagNamesKey)
        }
        return keys
    }

    public var isEmpty: Bool {
        rootGroup.isEmpty
    }

    public var hasCompoundGroups: Bool {
        rootGroup.hasCompoundSemantics
    }

    /// Concise summary label for `SearchFilterBarView` when the query uses `Any`, `None`, or nested compound groups.
    public var compoundSummaryLabel: String? {
        guard hasCompoundGroups, !isEmpty else { return nil }
        let count = rootGroup.leafTermCount
        switch rootGroup.match {
        case .any:
            return String(
                format: GotooL10n.text("search.compoundSummary.anyFormat", defaultValue: "Any (%lld rules)"),
                Int64(count)
            )
        case .none:
            return String(
                format: GotooL10n.text("search.compoundSummary.noneFormat", defaultValue: "None (%lld rules)"),
                Int64(count)
            )
        case .all:
            return String(
                format: GotooL10n.text("search.compoundSummary.compoundFormat", defaultValue: "Compound (%lld rules)"),
                Int64(count)
            )
        }
    }

    /// Pre-compiled, immutable, `Sendable` evaluator for matching many candidates against a `SearchQuery`
    /// using a single reference timestamp and calendar without per-candidate allocations or lookups.
    public struct PreparedEvaluator: Sendable {
        private enum CompiledDateComparison: Sendable {
            case onOrAfter(Date)
            case before(Date)
            case after(Date)
            case between(low: Date, high: Date)

            init(_ comparison: DateComparison, now: Date, calendar: Calendar) {
                switch comparison {
                case .withinDays(let days):
                    let clamped = max(1, days)
                    let cutoff = calendar.date(byAdding: .day, value: -clamped, to: now) ?? now.addingTimeInterval(-Double(clamped) * 86400)
                    self = .onOrAfter(cutoff)
                case .before(let bound):
                    self = .before(bound)
                case .after(let bound):
                    self = .after(bound)
                case .between(let start, let end):
                    self = .between(low: min(start, end), high: max(start, end))
                }
            }

            func matches(_ date: Date) -> Bool {
                switch self {
                case .onOrAfter(let cutoff):
                    return date >= cutoff
                case .before(let bound):
                    return date < bound
                case .after(let bound):
                    return date > bound
                case .between(let low, let high):
                    return date >= low && date <= high
                }
            }
        }

        private enum CompiledTerm: Sendable {
            case text(String, negated: Bool)
            case regex(NSRegularExpression?, negated: Bool)
            case glob(String, negated: Bool)
            case ext(String, negated: Bool)
            case kind(KindFilter, negated: Bool)
            case size(op: SizeOp, bytes: Int64, negated: Bool)
            case modifiedDate(CompiledDateComparison, negated: Bool)
            case createdDate(CompiledDateComparison, negated: Bool)
            case name(op: NameMatchOp, value: String, negated: Bool)
            case tag(needle: String, aliases: [String]?, negated: Bool)
        }

        private struct CompiledGroup: Sendable {
            let match: SearchCompoundOperator
            let nodes: [CompiledNode]
        }

        private enum CompiledNode: Sendable {
            case term(CompiledTerm)
            case group(CompiledGroup)
        }

        public let isEmpty: Bool
        private let rootGroup: CompiledGroup

        public init(query: SearchQuery, now: Date = Date(), calendar: Calendar = .current) {
            let compiled = Self.compileGroup(
                query.evaluationRootGroup,
                compiledRegexes: query.compiledRegexes,
                resolvedTagAliases: query.resolvedTagAliases,
                now: now,
                calendar: calendar
            )
            self.rootGroup = compiled
            self.isEmpty = compiled.nodes.isEmpty
        }

        public func matches(_ entry: FileEntry) -> Bool {
            matches(entry, supplementaryText: nil)
        }

        public func matches(_ entry: FileEntry, supplementaryText: String?) -> Bool {
            guard !isEmpty else { return true }
            return Self.matchesGroup(rootGroup, entry: entry, supplementaryText: supplementaryText)
        }

        internal func matches(_ candidate: Candidate, supplementaryText: String? = nil) -> Bool {
            guard !isEmpty else { return true }
            return Self.matchesGroup(rootGroup, candidate: candidate, supplementaryText: supplementaryText)
        }

        private static func compileGroup(
            _ group: SearchRuleGroup,
            compiledRegexes: [String: NSRegularExpression],
            resolvedTagAliases: [String: [String]],
            now: Date,
            calendar: Calendar
        ) -> CompiledGroup {
            var compiledNodes: [CompiledNode] = []
            compiledNodes.reserveCapacity(group.nodes.count)
            for node in group.nodes {
                switch node {
                case .term(let term):
                    compiledNodes.append(
                        .term(
                            compileTerm(
                                term,
                                compiledRegexes: compiledRegexes,
                                resolvedTagAliases: resolvedTagAliases,
                                now: now,
                                calendar: calendar
                            )
                        )
                    )
                case .group(let sub):
                    let compiledSub = compileGroup(
                        sub,
                        compiledRegexes: compiledRegexes,
                        resolvedTagAliases: resolvedTagAliases,
                        now: now,
                        calendar: calendar
                    )
                    if !compiledSub.nodes.isEmpty {
                        compiledNodes.append(.group(compiledSub))
                    }
                }
            }
            return CompiledGroup(match: group.match, nodes: compiledNodes)
        }

        private static func compileTerm(
            _ term: Term,
            compiledRegexes: [String: NSRegularExpression],
            resolvedTagAliases: [String: [String]],
            now: Date,
            calendar: Calendar
        ) -> CompiledTerm {
            switch term {
            case .text(let needle, let neg):
                return .text(needle, negated: neg)
            case .regex(let pattern, let neg):
                return .regex(compiledRegexes[pattern], negated: neg)
            case .glob(let pattern, let neg):
                return .glob(pattern, negated: neg)
            case .ext(let ext, let neg):
                return .ext(ext, negated: neg)
            case .kind(let kind, let neg):
                return .kind(kind, negated: neg)
            case .size(let op, let bytes, let neg):
                return .size(op: op, bytes: bytes, negated: neg)
            case .modifiedWithinDays(let days, let neg):
                return .modifiedDate(
                    CompiledDateComparison(.withinDays(days), now: now, calendar: calendar),
                    negated: neg
                )
            case .modifiedDate(let comparison, let neg):
                return .modifiedDate(
                    CompiledDateComparison(comparison, now: now, calendar: calendar),
                    negated: neg
                )
            case .createdDate(let comparison, let neg):
                return .createdDate(
                    CompiledDateComparison(comparison, now: now, calendar: calendar),
                    negated: neg
                )
            case .name(let op, let value, let neg):
                return .name(op: op, value: value, negated: neg)
            case .tag(let needle, let neg):
                return .tag(needle: needle, aliases: resolvedTagAliases[needle], negated: neg)
            }
        }

        private static func matchesGroup(_ group: CompiledGroup, entry: FileEntry, supplementaryText: String?) -> Bool {
            guard !group.nodes.isEmpty else { return true }
            switch group.match {
            case .all:
                return group.nodes.allSatisfy { matchesNode($0, entry: entry, supplementaryText: supplementaryText) }
            case .any:
                return group.nodes.contains { matchesNode($0, entry: entry, supplementaryText: supplementaryText) }
            case .none:
                return !group.nodes.contains { matchesNode($0, entry: entry, supplementaryText: supplementaryText) }
            }
        }

        private static func matchesNode(_ node: CompiledNode, entry: FileEntry, supplementaryText: String?) -> Bool {
            switch node {
            case .term(let term):
                return matchesTerm(term, entry: entry, supplementaryText: supplementaryText)
            case .group(let sub):
                return matchesGroup(sub, entry: entry, supplementaryText: supplementaryText)
            }
        }

        private static func matchesGroup(_ group: CompiledGroup, candidate: Candidate, supplementaryText: String?) -> Bool {
            guard !group.nodes.isEmpty else { return true }
            switch group.match {
            case .all:
                return group.nodes.allSatisfy { matchesNode($0, candidate: candidate, supplementaryText: supplementaryText) }
            case .any:
                return group.nodes.contains { matchesNode($0, candidate: candidate, supplementaryText: supplementaryText) }
            case .none:
                return !group.nodes.contains { matchesNode($0, candidate: candidate, supplementaryText: supplementaryText) }
            }
        }

        private static func matchesNode(_ node: CompiledNode, candidate: Candidate, supplementaryText: String?) -> Bool {
            switch node {
            case .term(let term):
                return matchesTerm(term, candidate: candidate, supplementaryText: supplementaryText)
            case .group(let sub):
                return matchesGroup(sub, candidate: candidate, supplementaryText: supplementaryText)
            }
        }

        private static func matchesTerm(_ term: CompiledTerm, entry: FileEntry, supplementaryText: String?) -> Bool {
            switch term {
            case .text(let needle, let neg):
                let hit =
                    entry.name.localizedCaseInsensitiveContains(needle)
                    || entry.localizedKind.localizedCaseInsensitiveContains(needle)
                    || (supplementaryText?.localizedCaseInsensitiveContains(needle) ?? false)
                return neg ? !hit : hit

            case .regex(let re, let neg):
                guard let re else {
                    return false
                }
                let range = NSRange(entry.name.startIndex..<entry.name.endIndex, in: entry.name)
                let hit = re.firstMatch(in: entry.name, range: range) != nil
                return neg ? !hit : hit

            case .glob(let pattern, let neg):
                let hit = FileService.matchesGlob(entry.name, pattern: pattern)
                return neg ? !hit : hit

            case .ext(let ext, let neg):
                let hit = entry.fileExtension == ext
                return neg ? !hit : hit

            case .kind(let kind, let neg):
                let hit = SearchQuery.matchesKind(
                    kind,
                    isDirectory: entry.isDirectory,
                    fileExtension: entry.fileExtension,
                    isImage: entry.isImage,
                    isArchive: entry.isArchive
                )
                return neg ? !hit : hit

            case .size(let op, let threshold, let neg):
                guard let sz = entry.fileSize else { return false }
                let hit: Bool
                switch op {
                case .greaterThan: hit = sz > threshold
                case .lessThan: hit = sz < threshold
                }
                return neg ? !hit : hit

            case .modifiedDate(let comparison, let neg):
                guard let mod = entry.modificationDate else { return false }
                let hit = comparison.matches(mod)
                return neg ? !hit : hit

            case .createdDate(let comparison, let neg):
                guard let created = entry.creationDate else { return false }
                let hit = comparison.matches(created)
                return neg ? !hit : hit

            case .name(let op, let value, let neg):
                let hit = SearchQuery.matchesName(entry.name, op: op, value: value)
                return neg ? !hit : hit

            case .tag(let needle, let aliases, let neg):
                let hit = matchesTag(entry.tagNames, needle: needle, aliases: aliases)
                return neg ? !hit : hit
            }
        }

        private static func matchesTerm(_ term: CompiledTerm, candidate: Candidate, supplementaryText: String?) -> Bool {
            switch term {
            case .text(let needle, let neg):
                let hit =
                    candidate.name.localizedCaseInsensitiveContains(needle)
                    || candidate.localizedKind.localizedCaseInsensitiveContains(needle)
                    || (supplementaryText?.localizedCaseInsensitiveContains(needle) ?? false)
                return neg ? !hit : hit

            case .regex(let re, let neg):
                guard let re else {
                    return false
                }
                let range = NSRange(candidate.name.startIndex..<candidate.name.endIndex, in: candidate.name)
                let hit = re.firstMatch(in: candidate.name, range: range) != nil
                return neg ? !hit : hit

            case .glob(let pattern, let neg):
                let hit = FileService.matchesGlob(candidate.name, pattern: pattern)
                return neg ? !hit : hit

            case .ext(let ext, let neg):
                let hit = candidate.fileExtension == ext
                return neg ? !hit : hit

            case .kind(let kind, let neg):
                let hit = SearchQuery.matchesKind(
                    kind,
                    isDirectory: candidate.isDirectory,
                    fileExtension: candidate.fileExtension,
                    isImage: candidate.isImage,
                    isArchive: candidate.isArchive
                )
                return neg ? !hit : hit

            case .size(let op, let threshold, let neg):
                guard let sz = candidate.fileSize else { return false }
                let hit: Bool
                switch op {
                case .greaterThan: hit = sz > threshold
                case .lessThan: hit = sz < threshold
                }
                return neg ? !hit : hit

            case .modifiedDate(let comparison, let neg):
                guard let mod = candidate.modificationDate else { return false }
                let hit = comparison.matches(mod)
                return neg ? !hit : hit

            case .createdDate(let comparison, let neg):
                guard let created = candidate.creationDate else { return false }
                let hit = comparison.matches(created)
                return neg ? !hit : hit

            case .name(let op, let value, let neg):
                let hit = SearchQuery.matchesName(candidate.name, op: op, value: value)
                return neg ? !hit : hit

            case .tag(let needle, let aliases, let neg):
                let hit = matchesTag(candidate.tagNames, needle: needle, aliases: aliases)
                return neg ? !hit : hit
            }
        }

        private static func matchesTag(_ tagNames: [String], needle: String, aliases: [String]?) -> Bool {
            if let aliases {
                return tagNames.contains { tag in
                    aliases.contains { tag.caseInsensitiveCompare($0) == .orderedSame }
                }
            }
            return tagNames.contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }

    public func prepared(now: Date = Date(), calendar: Calendar = .current) -> PreparedEvaluator {
        PreparedEvaluator(query: self, now: now, calendar: calendar)
    }

    public func matches(_ entry: FileEntry, now: Date = Date()) -> Bool {
        matches(entry, supplementaryText: nil, now: now)
    }

    public func matches(_ entry: FileEntry, supplementaryText: String?, now: Date = Date()) -> Bool {
        guard !isEmpty else { return true }
        return prepared(now: now).matches(entry, supplementaryText: supplementaryText)
    }

    internal func matches(_ candidate: Candidate, supplementaryText: String? = nil, now: Date = Date()) -> Bool {
        guard !isEmpty else { return true }
        return prepared(now: now).matches(candidate, supplementaryText: supplementaryText)
    }

    private static func matchesName(_ name: String, op: NameMatchOp, value: String) -> Bool {
        guard !value.isEmpty else { return false }
        switch op {
        case .contains:
            return name.localizedCaseInsensitiveContains(value)
        case .beginsWith:
            return name.range(of: value, options: [.caseInsensitive, .anchored]) != nil
        case .endsWith:
            return name.range(of: value, options: [.caseInsensitive, .anchored, .backwards]) != nil
        case .exact:
            return name.caseInsensitiveCompare(value) == .orderedSame
        }
    }

    private static func matchesKind(
        _ kind: KindFilter,
        isDirectory: Bool,
        fileExtension ext: String,
        isImage: Bool,
        isArchive: Bool
    ) -> Bool {
        switch kind {
        case .folder: return isDirectory
        case .image: return isImage
        case .video: return Self.videoExtensions.contains(ext)
        case .audio: return Self.audioExtensions.contains(ext)
        case .document: return Self.documentExtensions.contains(ext)
        case .code: return Self.codeExtensions.contains(ext)
        case .archive: return isArchive
        }
    }

    // MARK: - 词法与语法解析

    private struct RawToken {
        let text: String
        let wasQuoted: Bool
    }

    private static func tokenize(_ input: String) -> [RawToken] {
        var tokens: [RawToken] = []
        var current = ""
        var inQuote = false
        var tokenHadQuote = false
        var inRegex = false
        var groupingParenDepth = 0
        var tokenParenDepth = 0
        for ch in input {
            if ch == "\"" && !inRegex {
                inQuote.toggle()
                if inQuote {
                    tokenHadQuote = true
                } else if !current.isEmpty {
                    tokens.append(RawToken(text: current, wasQuoted: tokenHadQuote))
                    current = ""
                    tokenHadQuote = false
                    tokenParenDepth = 0
                }
            } else if ch == "/" && !inQuote && (current.isEmpty || current == "-" || inRegex) {
                if inRegex {
                    current.append(ch)
                    tokens.append(RawToken(text: current, wasQuoted: tokenHadQuote))
                    current = ""
                    tokenHadQuote = false
                    tokenParenDepth = 0
                    inRegex = false
                } else {
                    inRegex = true
                    current.append(ch)
                }
            } else if ch == "(" && !inQuote && !inRegex {
                if current.isEmpty {
                    groupingParenDepth += 1
                } else {
                    tokenParenDepth += 1
                    current.append(ch)
                }
            } else if ch == ")" && !inQuote && !inRegex {
                if tokenParenDepth > 0 {
                    tokenParenDepth -= 1
                    current.append(ch)
                } else if groupingParenDepth > 0 {
                    if !current.isEmpty {
                        tokens.append(RawToken(text: current, wasQuoted: tokenHadQuote))
                        current = ""
                        tokenHadQuote = false
                    }
                    groupingParenDepth -= 1
                } else {
                    current.append(ch)
                }
            } else if ch.isWhitespace && !inQuote && !inRegex {
                if !current.isEmpty {
                    tokens.append(RawToken(text: current, wasQuoted: tokenHadQuote))
                    current = ""
                    tokenHadQuote = false
                    tokenParenDepth = 0
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(RawToken(text: current, wasQuoted: tokenHadQuote))
        }
        return tokens
    }

    private static func parse(_ input: String) -> [[Term]] {
        let tokens = tokenize(input.trimmingCharacters(in: .whitespacesAndNewlines))
        var groups: [[Term]] = [[]]
        for tok in tokens {
            if !tok.wasQuoted && tok.text.uppercased() == "AND" { continue }
            if !tok.wasQuoted && (tok.text.uppercased() == "OR" || tok.text == "|") {
                if !groups[groups.count - 1].isEmpty {
                    groups.append([])
                }
                continue
            }
            if let term = parseToken(tok.text, wasQuoted: tok.wasQuoted) {
                groups[groups.count - 1].append(term)
            }
        }
        return groups.filter { !$0.isEmpty }
    }

    private static func parseToken(_ raw: String, wasQuoted: Bool = false) -> Term? {
        var tok = raw
        var negated = false
        if tok.hasPrefix("-") && tok.count > 1 {
            negated = true
            tok.removeFirst()
        }

        if !wasQuoted && tok.hasPrefix("/") && tok.hasSuffix("/") && tok.count >= 3 {
            let pat = String(tok.dropFirst().dropLast())
            return .regex(pat, negated: negated)
        }

        if let colonIdx = tok.firstIndex(of: ":") {
            let key = tok[..<colonIdx].lowercased()
            let val = String(tok[tok.index(after: colonIdx)...])
            guard !val.isEmpty else { return nil }
            switch key {
            case "ext":
                return .ext(val.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased(), negated: negated)
            case "kind", "type":
                if let kf = KindFilter.parse(val) {
                    return .kind(kf, negated: negated)
                }
            case "tag":
                return .tag(val, negated: negated)
            case "name":
                if let parsedName = parseNameFilter(val) {
                    return .name(op: parsedName.0, value: parsedName.1, negated: negated)
                }
            case "size":
                if let parsed = parseSizeFilter(val) {
                    return .size(op: parsed.0, bytes: parsed.1, negated: negated)
                }
            case "modified", "date":
                if val.lowercased() == "today" || val == "1d" {
                    return .modifiedWithinDays(1, negated: negated)
                }
                if val.lowercased().hasSuffix("d"), let days = Int(val.dropLast()) {
                    return .modifiedWithinDays(max(1, days), negated: negated)
                }
                if let comparison = parseDateComparison(val) {
                    return .modifiedDate(comparison, negated: negated)
                }
            case "created":
                if let comparison = parseDateComparison(val) {
                    return .createdDate(comparison, negated: negated)
                }
            default:
                break
            }
        }

        if !wasQuoted && (tok.contains("*") || tok.contains("?")) {
            return .glob(tok, negated: negated)
        }

        return .text(tok, negated: negated)
    }

    private static func parseNameFilter(_ raw: String) -> (NameMatchOp, String)? {
        if raw.hasPrefix("^"), raw.count > 1 {
            return (.beginsWith, String(raw.dropFirst()))
        }
        if raw.hasPrefix("$"), raw.count > 1 {
            return (.endsWith, String(raw.dropFirst()))
        }
        if raw.hasPrefix("="), raw.count > 1 {
            return (.exact, String(raw.dropFirst()))
        }
        guard !raw.isEmpty else { return nil }
        return (.contains, raw)
    }

    public static func parseISODate(_ raw: String, endOfDay: Bool = false) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-")
        guard parts.count == 3,
            parts[0].count == 4,
            let year = Int(parts[0]),
            let month = Int(parts[1]),
            let day = Int(parts[2]),
            (1...12).contains(month),
            (1...31).contains(day)
        else {
            return nil
        }
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = Calendar.current.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = endOfDay ? 23 : 0
        comps.minute = endOfDay ? 59 : 0
        comps.second = endOfDay ? 59 : 0
        guard let date = comps.date else { return nil }
        let check = Calendar(identifier: .gregorian).dateComponents(in: Calendar.current.timeZone, from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return date
    }

    public static func formatISODate(_ date: Date) -> String {
        let comps = Calendar(identifier: .gregorian).dateComponents(in: Calendar.current.timeZone, from: date)
        let year = comps.year ?? 1970
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static func parseDateComparison(_ raw: String) -> DateComparison? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower == "today" || lower == "1d" || lower == "<=1d" {
            return .withinDays(1)
        }
        let relativeDays = lower.hasPrefix("<=") ? String(lower.dropFirst(2)) : lower
        if relativeDays.hasSuffix("d"), let days = Int(relativeDays.dropLast()) {
            return .withinDays(max(1, days))
        }
        if let range = trimmed.range(of: "..") {
            let lhs = String(trimmed[..<range.lowerBound])
            let rhs = String(trimmed[range.upperBound...])
            if let start = parseISODate(lhs, endOfDay: false),
                let end = parseISODate(rhs, endOfDay: true)
            {
                return start <= end ? .between(start: start, end: end) : .between(start: end, end: start)
            }
            return nil
        }
        if trimmed.hasPrefix(">") {
            let datePart = String(trimmed.dropFirst())
            if let date = parseISODate(datePart, endOfDay: false) {
                return .after(date)
            }
            return nil
        }
        if trimmed.hasPrefix("<") {
            let datePart = String(trimmed.dropFirst())
            if let date = parseISODate(datePart, endOfDay: false) {
                return .before(date)
            }
            return nil
        }
        return nil
    }

    public static func parseSizeFilter(_ raw: String) -> (SizeOp, Int64)? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let op: SizeOp
        if s.hasPrefix(">") {
            op = .greaterThan
            s.removeFirst()
        } else if s.hasPrefix("<") {
            op = .lessThan
            s.removeFirst()
        } else {
            op = .greaterThan
        }

        let multipliers: [(String, Int64)] = [
            ("TB", 1024 * 1024 * 1024 * 1024),
            ("GB", 1024 * 1024 * 1024),
            ("MB", 1024 * 1024),
            ("KB", 1024),
            ("T", 1024 * 1024 * 1024 * 1024),
            ("G", 1024 * 1024 * 1024),
            ("M", 1024 * 1024),
            ("K", 1024),
            ("B", 1),
        ]
        var mult: Int64 = 1
        for (suffix, factor) in multipliers {
            if s.hasSuffix(suffix) {
                mult = factor
                s = String(s.dropLast(suffix.count))
                break
            }
        }
        guard let num = Double(s), num.isFinite, num >= 0 else { return nil }
        let product = num * Double(mult)
        guard product.isFinite, product <= Double(Int64.max / 2) else { return nil }
        return (op, Int64(product))
    }

    // MARK: - 双向芯片同步 & 文本序列化

    /// 提取结构化条件芯片（用于 `SearchFilterBarView` 与搜索框双向同步）。
    public var filterChips: [FilterChip] {
        var chips: [FilterChip] = []
        for (gIdx, group) in orGroups.enumerated() {
            for (tIdx, term) in group.enumerated() {
                if let label = Self.chipLabel(for: term) {
                    chips.append(FilterChip(groupIndex: gIdx, termIndex: tIdx, term: term, label: label))
                }
            }
        }
        return chips
    }

    public static func chipLabel(for term: Term) -> String? {
        switch term {
        case .text, .regex, .glob:
            return nil
        case .ext(let ext, let negated):
            let prefix = negated ? "排除类型" : "类型"
            return "\(prefix): \(ext.uppercased())"
        case .kind(let kind, let negated):
            let prefix = negated ? "排除类型" : "类型"
            return "\(prefix): \(kind.displayName)"
        case .size(let op, let bytes, let negated):
            let opStr = op == .greaterThan ? ">" : "<"
            let sizeStr = formatCompactSize(bytes)
            let prefix = negated ? "排除大小" : "大小"
            return "\(prefix): \(opStr) \(sizeStr)"
        case .modifiedWithinDays(let days, let negated):
            let val = days == 1 ? "今天" : "\(days)天内"
            let prefix = negated ? "排除修改" : "修改"
            return "\(prefix): \(val)"
        case .modifiedDate(let comparison, let negated):
            let prefix =
                negated
                ? GotooL10n.text("search.chip.excludeModified", defaultValue: "Not Modified")
                : GotooL10n.text("search.chip.modified", defaultValue: "Modified")
            return "\(prefix): \(formatDateComparisonLabel(comparison))"
        case .createdDate(let comparison, let negated):
            let prefix =
                negated
                ? GotooL10n.text("search.chip.excludeCreated", defaultValue: "Not Created")
                : GotooL10n.text("search.chip.created", defaultValue: "Created")
            return "\(prefix): \(formatDateComparisonLabel(comparison))"
        case .name(let op, let value, let negated):
            let prefix =
                negated
                ? GotooL10n.text("search.chip.excludeName", defaultValue: "Not Name")
                : GotooL10n.text("search.chip.name", defaultValue: "Name")
            let opSymbol: String
            switch op {
            case .contains: opSymbol = ""
            case .beginsWith: opSymbol = "^"
            case .endsWith: opSymbol = "$"
            case .exact: opSymbol = "="
            }
            return "\(prefix): \(opSymbol)\(value)"
        case .tag(let tag, let negated):
            let prefix = negated ? "排除标签" : "标签"
            return "\(prefix): \(tag)"
        }
    }

    private static func formatDateComparisonLabel(_ comparison: DateComparison) -> String {
        switch comparison {
        case .withinDays(let days):
            if days == 1 {
                return GotooL10n.text("search.date.today", defaultValue: "Today")
            }
            return String(
                format: GotooL10n.text("search.date.withinDaysFormat", defaultValue: "Last %lldd"),
                Int64(days)
            )
        case .before(let date):
            return "< \(formatISODate(date))"
        case .after(let date):
            return "> \(formatISODate(date))"
        case .between(let start, let end):
            return "\(formatISODate(start))..\(formatISODate(end))"
        }
    }

    public static func formatCompactSize(_ bytes: Int64) -> String {
        let tb: Int64 = 1024 * 1024 * 1024 * 1024
        let gb: Int64 = 1024 * 1024 * 1024
        let mb: Int64 = 1024 * 1024
        let kb: Int64 = 1024
        if bytes >= tb && bytes % tb == 0 { return "\(bytes / tb)TB" }
        if bytes >= gb && bytes % gb == 0 { return "\(bytes / gb)GB" }
        if bytes >= mb && bytes % mb == 0 { return "\(bytes / mb)MB" }
        if bytes >= kb && bytes % kb == 0 { return "\(bytes / kb)KB" }
        if bytes >= gb { return String(format: "%.1fGB", Double(bytes) / Double(gb)) }
        if bytes >= mb { return String(format: "%.1fMB", Double(bytes) / Double(mb)) }
        if bytes >= kb { return String(format: "%.1fKB", Double(bytes) / Double(kb)) }
        return "\(bytes)B"
    }

    public static func serializeDateComparison(_ comparison: DateComparison) -> String {
        switch comparison {
        case .withinDays(let days):
            return days == 1 ? "today" : "\(max(1, days))d"
        case .before(let date):
            return "<\(formatISODate(date))"
        case .after(let date):
            return ">\(formatISODate(date))"
        case .between(let start, let end):
            return "\(formatISODate(start))..\(formatISODate(end))"
        }
    }

    public static func serializeTerm(_ term: Term) -> String {
        switch term {
        case .text(let s, let negated):
            let needsQuotes = s.contains(where: { $0.isWhitespace || $0 == "*" || $0 == "?" }) || s.hasPrefix("(") || s.hasSuffix(")")
            let quoted = needsQuotes ? "\"\(s)\"" : s
            return negated ? "-\(quoted)" : quoted
        case .regex(let pattern, let negated):
            return negated ? "-/\(pattern)/" : "/\(pattern)/"
        case .glob(let pattern, let negated):
            return negated ? "-\(pattern)" : pattern
        case .ext(let ext, let negated):
            return "\(negated ? "-" : "")ext:\(ext)"
        case .kind(let kind, let negated):
            return "\(negated ? "-" : "")kind:\(kind.rawValue)"
        case .size(let op, let bytes, let negated):
            let opStr = op == .greaterThan ? ">" : "<"
            return "\(negated ? "-" : "")size:\(opStr)\(formatCompactSize(bytes))"
        case .modifiedWithinDays(let days, let negated):
            let val = days == 1 ? "today" : "\(days)d"
            return "\(negated ? "-" : "")modified:\(val)"
        case .modifiedDate(let comparison, let negated):
            return "\(negated ? "-" : "")modified:\(serializeDateComparison(comparison))"
        case .createdDate(let comparison, let negated):
            return "\(negated ? "-" : "")created:\(serializeDateComparison(comparison))"
        case .name(let op, let value, let negated):
            let opPrefix: String
            switch op {
            case .contains: opPrefix = ""
            case .beginsWith: opPrefix = "^"
            case .endsWith: opPrefix = "$"
            case .exact: opPrefix = "="
            }
            let escaped = value.contains(where: \.isWhitespace) ? "\"\(value)\"" : value
            return "\(negated ? "-" : "")name:\(opPrefix)\(escaped)"
        case .tag(let tag, let negated):
            let escaped = tag.contains(where: \.isWhitespace) ? "\"\(tag)\"" : tag
            return "\(negated ? "-" : "")tag:\(escaped)"
        }
    }

    public static func serializeGroup(_ group: SearchRuleGroup, isRoot: Bool = true) -> String {
        let parts = group.nodes.compactMap { node -> String? in
            switch node {
            case .term(let term):
                return serializeTerm(term)
            case .group(let sub):
                let inner = serializeGroup(sub, isRoot: false)
                return inner.isEmpty ? nil : inner
            }
        }
        guard !parts.isEmpty else { return "" }
        switch group.match {
        case .all:
            let joined = parts.joined(separator: " ")
            return isRoot || parts.count == 1 ? joined : "(\(joined))"
        case .any:
            let joined = parts.joined(separator: " OR ")
            return isRoot || parts.count == 1 ? joined : "(\(joined))"
        case .none:
            let joined = parts.joined(separator: " OR ")
            return "NONE(\(joined))"
        }
    }

    public func serializedQueryString() -> String {
        Self.serializeGroup(rootGroup, isRoot: true)
    }

    /// Extracts the plain query string to send to cloud drive search APIs (Google Drive / 123Pan).
    /// Prefers positive plain-text terms; falls back to the first positive extension filter (e.g. `.pdf`)
    /// when no positive text terms are present, or returns an empty string if only non-text predicates exist.
    public var cloudSearchQuery: String {
        var positiveTexts: [String] = []
        var positiveExtensions: [String] = []
        for term in rootGroup.allTerms() {
            switch term {
            case .text(let value, negated: false), .name(_, let value, negated: false):
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty && !positiveTexts.contains(trimmed) {
                    positiveTexts.append(trimmed)
                }
            case .ext(let ext, negated: false):
                let normalized = ext.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !normalized.isEmpty && !positiveExtensions.contains(normalized) {
                    positiveExtensions.append(normalized)
                }
            default:
                break
            }
        }
        if !positiveTexts.isEmpty {
            return positiveTexts.joined(separator: " ")
        }
        if let firstExt = positiveExtensions.first {
            return ".\(firstExt)"
        }
        return ""
    }

    public func addingTerm(_ term: Term) -> SearchQuery {
        if hasCompoundGroups {
            var updatedRoot = rootGroup
            if updatedRoot.match == .all {
                if !updatedRoot.nodes.contains(.term(term)) {
                    updatedRoot.nodes.append(.term(term))
                }
                return SearchQuery(ruleGroup: updatedRoot)
            }
            let wrapped = SearchRuleGroup(match: .all, nodes: [.group(updatedRoot), .term(term)])
            return SearchQuery(ruleGroup: wrapped)
        }
        var groups = orGroups
        if groups.isEmpty {
            groups = [[term]]
        } else {
            if !groups[0].contains(term) {
                groups[0].append(term)
            }
        }
        let serialized = groups.map { $0.map(Self.serializeTerm).joined(separator: " ") }.joined(separator: " OR ")
        return SearchQuery(rawQuery: serialized)
    }

    public func removingTerm(groupIndex: Int, termIndex: Int) -> SearchQuery {
        var groups = orGroups
        guard groups.indices.contains(groupIndex), groups[groupIndex].indices.contains(termIndex) else {
            return self
        }
        groups[groupIndex].remove(at: termIndex)
        let nonEmpty = groups.filter { !$0.isEmpty }
        let serialized = nonEmpty.map { $0.map(Self.serializeTerm).joined(separator: " ") }.joined(separator: " OR ")
        return SearchQuery(rawQuery: serialized)
    }

    // MARK: - Spotlight NSPredicate 编译

    /// 将解析后的 `SearchQuery` 编译为 Spotlight (`NSMetadataQuery`) 可执行的复合 `NSPredicate`。
    public func spotlightPredicate(matchContent: Bool = false, now: Date = Date()) -> NSPredicate? {
        guard !isEmpty else { return nil }
        return Self.spotlightPredicate(for: rootGroup, matchContent: matchContent, now: now)
    }

    private static func spotlightPredicate(for group: SearchRuleGroup, matchContent: Bool, now: Date) -> NSPredicate? {
        var subpredicates: [NSPredicate] = []
        for node in group.nodes {
            switch node {
            case .term(let term):
                if let pred = spotlightPredicate(for: term, matchContent: matchContent, now: now) {
                    subpredicates.append(pred)
                }
            case .group(let sub):
                if let pred = spotlightPredicate(for: sub, matchContent: matchContent, now: now) {
                    subpredicates.append(pred)
                }
            }
        }
        guard !subpredicates.isEmpty else { return nil }
        switch group.match {
        case .all:
            return subpredicates.count == 1
                ? subpredicates[0]
                : NSCompoundPredicate(andPredicateWithSubpredicates: subpredicates)
        case .any:
            return subpredicates.count == 1
                ? subpredicates[0]
                : NSCompoundPredicate(orPredicateWithSubpredicates: subpredicates)
        case .none:
            let combined =
                subpredicates.count == 1
                ? subpredicates[0]
                : NSCompoundPredicate(orPredicateWithSubpredicates: subpredicates)
            return NSCompoundPredicate(notPredicateWithSubpredicate: combined)
        }
    }

    private static func spotlightPredicate(for term: Term, matchContent: Bool, now: Date) -> NSPredicate? {
        let base: NSPredicate
        let negated: Bool

        switch term {
        case .text(let needle, let neg):
            negated = neg
            let namePred = NSPredicate(format: "%K CONTAINS[cd] %@", kMDItemFSName as String, needle)
            if matchContent {
                let contentPred = NSPredicate(format: "%K CONTAINS[cd] %@", kMDItemTextContent as String, needle)
                base = NSCompoundPredicate(orPredicateWithSubpredicates: [namePred, contentPred])
            } else {
                base = namePred
            }

        case .regex(let pattern, let neg):
            negated = neg
            base = NSPredicate(format: "%K MATCHES[cd] %@", kMDItemFSName as String, ".*\(pattern).*")

        case .glob(let pattern, let neg):
            negated = neg
            let escaped = Self.escapeSpotlightLikePattern(pattern)
            base = NSPredicate(format: "%K LIKE[cd] %@", kMDItemFSName as String, escaped)

        case .ext(let ext, let neg):
            negated = neg
            base = NSPredicate(format: "%K ENDSWITH[cd] %@", kMDItemFSName as String, ".\(ext)")

        case .kind(let kind, let neg):
            negated = neg
            base = spotlightKindPredicate(for: kind)

        case .size(let op, let bytes, let neg):
            negated = neg
            switch op {
            case .greaterThan:
                base = NSPredicate(format: "%K > %lld", kMDItemFSSize as String, bytes)
            case .lessThan:
                base = NSPredicate(format: "%K < %lld", kMDItemFSSize as String, bytes)
            }

        case .modifiedWithinDays(let days, let neg):
            negated = neg
            base = spotlightDatePredicate(key: kMDItemFSContentChangeDate as String, comparison: .withinDays(days), now: now)

        case .modifiedDate(let comparison, let neg):
            negated = neg
            base = spotlightDatePredicate(key: kMDItemFSContentChangeDate as String, comparison: comparison, now: now)

        case .createdDate(let comparison, let neg):
            negated = neg
            base = spotlightDatePredicate(key: kMDItemFSCreationDate as String, comparison: comparison, now: now)

        case .name(let op, let value, let neg):
            negated = neg
            switch op {
            case .contains:
                base = NSPredicate(format: "%K CONTAINS[cd] %@", kMDItemFSName as String, value)
            case .beginsWith:
                base = NSPredicate(format: "%K BEGINSWITH[cd] %@", kMDItemFSName as String, value)
            case .endsWith:
                base = NSPredicate(format: "%K ENDSWITH[cd] %@", kMDItemFSName as String, value)
            case .exact:
                base = NSPredicate(format: "%K ==[cd] %@", kMDItemFSName as String, value)
            }

        case .tag(let tag, let neg):
            negated = neg
            base = SpotlightSearchSession.tagSearchPredicate(for: tag)
        }

        return negated ? NSCompoundPredicate(notPredicateWithSubpredicate: base) : base
    }

    private static func escapeSpotlightLikePattern(_ pattern: String) -> String {
        pattern.replacingOccurrences(of: "\\", with: "\\\\")
    }

    private static func spotlightDatePredicate(key: String, comparison: DateComparison, now: Date) -> NSPredicate {
        switch comparison {
        case .withinDays(let days):
            let clamped = max(1, days)
            let cutoff = Calendar.current.date(byAdding: .day, value: -clamped, to: now) ?? now.addingTimeInterval(-Double(clamped) * 86400)
            return NSPredicate(format: "%K >= %@", key, cutoff as NSDate)
        case .before(let bound):
            return NSPredicate(format: "%K < %@", key, bound as NSDate)
        case .after(let bound):
            return NSPredicate(format: "%K > %@", key, bound as NSDate)
        case .between(let start, let end):
            let lo = min(start, end)
            let hi = max(start, end)
            let lowerPred = NSPredicate(format: "%K >= %@", key, lo as NSDate)
            let upperPred = NSPredicate(format: "%K <= %@", key, hi as NSDate)
            return NSCompoundPredicate(andPredicateWithSubpredicates: [lowerPred, upperPred])
        }
    }

    private static func spotlightKindPredicate(for kind: KindFilter) -> NSPredicate {
        let utis: [String]
        switch kind {
        case .folder:
            utis = ["public.folder"]
        case .image:
            utis = ["public.image"]
        case .video:
            utis = ["public.movie"]
        case .audio:
            utis = ["public.audio"]
        case .document:
            utis = ["com.adobe.pdf", "public.composite-content", "public.plain-text"]
        case .code:
            utis = ["public.source-code"]
        case .archive:
            utis = ["public.archive"]
        }
        let preds = utis.map { NSPredicate(format: "%K == %@", kMDItemContentTypeTree as String, $0) }
        return preds.count == 1 ? preds[0] : NSCompoundPredicate(orPredicateWithSubpredicates: preds)
    }

    /// 将 Finder `.cannedsearch` / `.savedSearch` 中的 `RawQuery` 字符串转换为 `NSPredicate`。
    public static func spotlightPredicate(fromRawQuery rawQuery: String) -> NSPredicate? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return NSPredicate(fromMetadataQueryString: trimmed)
    }
}

public final class CancellationToken: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    public init() {}

    public var isCancelled: Bool {
        cancelled.withLock { $0 }
    }

    public func cancel() {
        cancelled.withLock { $0 = true }
    }
}

public struct SearchResultPage: Sendable {
    public let entries: [FileEntry]
    public let isTruncated: Bool
    public let totalAvailableCount: Int?
    public let reachedLimit: Bool
    public let reachedDepthLimit: Bool
    public let contentSnippets: [URL: SearchContentSnippet]

    public init(
        entries: [FileEntry],
        isTruncated: Bool = false,
        totalAvailableCount: Int? = nil,
        reachedLimit: Bool = false,
        reachedDepthLimit: Bool = false,
        contentSnippets: [URL: SearchContentSnippet] = [:]
    ) {
        self.entries = entries
        self.isTruncated = isTruncated || reachedLimit || reachedDepthLimit
        self.totalAvailableCount = totalAvailableCount
        self.reachedLimit = reachedLimit
        self.reachedDepthLimit = reachedDepthLimit
        self.contentSnippets = contentSnippets
    }
}

// MARK: - 异步目录搜索 & Spotlight (NSMetadataQuery)

public enum SearchService {

    internal struct SearchDiagnostics: Sendable {
        let prefetchedKeys: [URLResourceKey]
        let visitedItemCount: Int
        let hydratedEntryCount: Int

        var totalPrefetchKeyRequests: Int {
            visitedItemCount * prefetchedKeys.count
        }
    }

    /// Pure, read-only in-memory search over archive entries supporting full SearchQuery syntax and path matching.
    public static func searchArchiveEntries(
        _ entries: [ArchiveEntry],
        in archiveURL: URL,
        internalPath: String = "",
        query: SearchQuery,
        showHidden: Bool,
        limit: Int = 400,
        now: Date = Date(),
        isCancelled: @Sendable () -> Bool = { false }
    ) -> [FileEntry] {
        searchArchiveEntriesInternal(
            entries,
            in: archiveURL,
            internalPath: internalPath,
            query: query,
            showHidden: showHidden,
            limit: limit,
            now: now,
            isCancelled: isCancelled
        ).entries
    }

    internal static func searchArchiveEntriesInternal(
        _ entries: [ArchiveEntry],
        in archiveURL: URL,
        internalPath: String = "",
        query: SearchQuery,
        showHidden: Bool,
        limit: Int = 400,
        now: Date = Date(),
        isCancelled: @Sendable () -> Bool = { false }
    ) -> (entries: [FileEntry], diagnostics: SearchDiagnostics) {
        let emptyDiagnostics = SearchDiagnostics(prefetchedKeys: [], visitedItemCount: 0, hydratedEntryCount: 0)
        guard !entries.isEmpty, limit > 0, !isCancelled() else { return ([], emptyDiagnostics) }
        let trimmedPrefix = internalPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let normalizedPrefix: String
        if trimmedPrefix.isEmpty {
            normalizedPrefix = ""
        } else if let sanitized = ArchiveBrowseService.sanitizeRelativePath(trimmedPrefix) {
            normalizedPrefix = sanitized
        } else {
            return ([], emptyDiagnostics)
        }
        let subdirPrefix = normalizedPrefix.isEmpty ? "" : "\(normalizedPrefix)/"
        let stdArchive = archiveURL.standardizedFileURL
        let isQueryEmpty = query.isEmpty
        let evaluator = query.prepared(now: now)
        var visitedItemCount = 0
        var hydratedEntryCount = 0
        var results: [FileEntry] = []
        results.reserveCapacity(min(entries.count, limit))

        for entry in entries {
            if isCancelled() {
                return ([], SearchDiagnostics(prefetchedKeys: [], visitedItemCount: visitedItemCount, hydratedEntryCount: hydratedEntryCount))
            }
            guard !entry.path.isEmpty else { continue }

            let relativePath: String
            if subdirPrefix.isEmpty {
                relativePath = entry.path
            } else {
                guard entry.path.hasPrefix(subdirPrefix) else { continue }
                relativePath = String(entry.path.dropFirst(subdirPrefix.count))
                guard !relativePath.isEmpty else { continue }
            }

            if !showHidden {
                let isHiddenInSubtree = relativePath.split(separator: "/").contains { $0.hasPrefix(".") }
                if isHiddenInSubtree { continue }
            }

            visitedItemCount += 1

            let matched: Bool
            if isQueryEmpty {
                matched = true
            } else {
                let candidate = SearchQuery.Candidate(archiveEntry: entry)
                matched = evaluator.matches(candidate, supplementaryText: entry.path)
            }

            if matched {
                results.append(FileEntry.fromArchiveEntry(entry, in: stdArchive))
                hydratedEntryCount += 1
                if results.count >= limit {
                    break
                }
            }
        }
        let diagnostics = SearchDiagnostics(
            prefetchedKeys: [],
            visitedItemCount: visitedItemCount,
            hydratedEntryCount: hydratedEntryCount
        )
        return (results, diagnostics)
    }

    /// Cancellable recursive folder search supporting full SearchQuery syntax.
    public static func searchDirectory(
        at root: URL,
        query: SearchQuery,
        showHidden: Bool,
        maxDepth: Int = 5,
        limit: Int = 400,
        isCancelled: @Sendable @escaping () -> Bool
    ) -> [FileEntry] {
        searchDirectoryPage(
            at: root,
            query: query,
            showHidden: showHidden,
            maxDepth: maxDepth,
            limit: limit,
            isCancelled: isCancelled
        ).entries
    }

    /// Canonicalizes local directory URLs and drops duplicates or subdirectories already covered by an ancestor root.
    public static func deduplicatedLocalRoots(_ urls: [URL]) -> [URL] {
        struct NormalizedRoot {
            let url: URL
            let canonicalPath: String
            let componentCount: Int
            let originalIndex: Int
        }

        let normalized: [NormalizedRoot] = urls.enumerated().compactMap { idx, url in
            guard url.isFileURL else { return nil }
            let standardized = url.standardizedFileURL
            var canonical = standardized.resolvingSymlinksInPath().path
            while canonical.count > 1 && canonical.hasSuffix("/") {
                canonical.removeLast()
            }
            let components = canonical == "/" ? 0 : canonical.split(separator: "/").count
            return NormalizedRoot(
                url: standardized,
                canonicalPath: canonical,
                componentCount: components,
                originalIndex: idx
            )
        }

        let sorted = normalized.sorted { lhs, rhs in
            if lhs.componentCount != rhs.componentCount {
                return lhs.componentCount < rhs.componentCount
            }
            return lhs.originalIndex < rhs.originalIndex
        }

        var accepted: [NormalizedRoot] = []
        for candidate in sorted {
            let isCovered = accepted.contains { ancestor in
                if candidate.canonicalPath == ancestor.canonicalPath {
                    return true
                }
                if ancestor.canonicalPath == "/" {
                    return true
                }
                return candidate.canonicalPath.hasPrefix(ancestor.canonicalPath + "/")
            }
            if !isCovered {
                accepted.append(candidate)
            }
        }

        return accepted.sorted { $0.originalIndex < $1.originalIndex }.map(\.url)
    }

    /// Cancellable recursive multi-root folder search supporting full SearchQuery syntax and optional direct file targets.
    public static func searchDirectoriesPage(
        at roots: [URL],
        directFiles: [URL] = [],
        query: SearchQuery,
        showHidden: Bool,
        maxDepth: Int = 5,
        limit: Int = 400,
        isCancelled: @Sendable @escaping () -> Bool
    ) -> SearchResultPage {
        searchDirectoriesInternalWithPage(
            at: roots,
            directFiles: directFiles,
            query: query,
            showHidden: showHidden,
            maxDepth: maxDepth,
            limit: limit,
            isCancelled: isCancelled
        ).page
    }

    /// Cancellable recursive folder search returning a `SearchResultPage` with truncation metadata.
    public static func searchDirectoryPage(
        at root: URL,
        query: SearchQuery,
        showHidden: Bool,
        maxDepth: Int = 5,
        limit: Int = 400,
        isCancelled: @Sendable @escaping () -> Bool
    ) -> SearchResultPage {
        searchDirectoryInternalWithPage(
            at: root,
            query: query,
            showHidden: showHidden,
            maxDepth: maxDepth,
            limit: limit,
            isCancelled: isCancelled
        ).page
    }

    internal static func searchDirectoryInternal(
        at root: URL,
        query: SearchQuery,
        showHidden: Bool,
        maxDepth: Int = 5,
        limit: Int = 400,
        isCancelled: @Sendable @escaping () -> Bool
    ) -> (entries: [FileEntry], diagnostics: SearchDiagnostics) {
        let res = searchDirectoryInternalWithPage(
            at: root,
            query: query,
            showHidden: showHidden,
            maxDepth: maxDepth,
            limit: limit,
            isCancelled: isCancelled
        )
        return (res.page.entries, res.diagnostics)
    }

    private static func searchDirectoryInternalWithPage(
        at root: URL,
        query: SearchQuery,
        showHidden: Bool,
        maxDepth: Int = 5,
        limit: Int = 400,
        isCancelled: @Sendable @escaping () -> Bool
    ) -> (page: SearchResultPage, diagnostics: SearchDiagnostics) {
        searchDirectoriesInternalWithPage(
            at: [root],
            directFiles: [],
            query: query,
            showHidden: showHidden,
            maxDepth: maxDepth,
            limit: limit,
            isCancelled: isCancelled
        )
    }

    private static func searchDirectoriesInternalWithPage(
        at roots: [URL],
        directFiles: [URL],
        query: SearchQuery,
        showHidden: Bool,
        maxDepth: Int = 5,
        limit: Int = 400,
        isCancelled: @Sendable @escaping () -> Bool
    ) -> (page: SearchResultPage, diagnostics: SearchDiagnostics) {
        struct DirIdentity: Hashable {
            let dev: dev_t
            let ino: ino_t
        }

        func rootDirIdentity(for url: URL) -> DirIdentity? {
            var st = stat()
            guard stat(url.path, &st) == 0 else { return nil }
            return DirIdentity(dev: st.st_dev, ino: st.st_ino)
        }

        func childDirInfo(for url: URL) -> (isSymlink: Bool, identity: DirIdentity)? {
            var st = stat()
            guard lstat(url.path, &st) == 0 else { return nil }
            let isSymlink = (st.st_mode & S_IFMT) == S_IFLNK
            return (isSymlink, DirIdentity(dev: st.st_dev, ino: st.st_ino))
        }

        let fm = FileManager.default
        let dedupedRoots = deduplicatedLocalRoots(roots)
        var results: [FileEntry] = []
        var seenResultPaths = Set<String>()
        let prefetchKeys = query.requiredResourceKeys
        let prefetchKeySet = Set(prefetchKeys)
        let standardKeySet = Set(FileService.standardResourceKeys)
        let isQueryEmpty = query.isEmpty
        let searchNow = Date()
        let evaluator = query.prepared(now: searchNow)
        var visitedItemCount = 0
        var hydratedEntryCount = 0
        var reachedLimit = false
        var reachedDepthLimit = false
        var visitedDirs = Set<DirIdentity>()

        func appendIfNew(_ entry: FileEntry) {
            let key = entry.url.standardizedFileURL.path
            guard seenResultPaths.insert(key).inserted else { return }
            results.append(entry)
        }

        for fileURL in directFiles {
            if isCancelled() { break }
            if results.count >= limit {
                reachedLimit = true
                break
            }
            guard fileURL.isFileURL else { continue }
            let standardized = fileURL.standardizedFileURL
            if !showHidden && standardized.lastPathComponent.hasPrefix(".") {
                continue
            }
            guard fm.fileExists(atPath: standardized.path) else { continue }
            visitedItemCount += 1
            if isQueryEmpty {
                let entry = FileService.makeEntry(for: standardized, keys: standardKeySet)
                hydratedEntryCount += 1
                appendIfNew(entry)
            } else {
                let values = try? standardized.resourceValues(forKeys: prefetchKeySet)
                let candidate = SearchQuery.Candidate(url: standardized, resourceValues: values)
                if evaluator.matches(candidate) {
                    let entry = FileService.makeEntry(for: standardized, keys: standardKeySet)
                    hydratedEntryCount += 1
                    appendIfNew(entry)
                }
            }
        }

        func walk(_ dir: URL, depth: Int) {
            if isCancelled() { return }
            let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
            guard
                let children = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: prefetchKeys,
                    options: options
                )
            else { return }

            var subdirs: [URL] = []
            for item in children {
                if isCancelled() { return }
                if results.count >= limit {
                    reachedLimit = true
                    return
                }
                visitedItemCount += 1

                let isDirectory: Bool
                let isPackage: Bool
                let isKnownSymlink: Bool

                if isQueryEmpty {
                    let entry = FileService.makeEntry(for: item, keys: standardKeySet)
                    hydratedEntryCount += 1
                    appendIfNew(entry)
                    isDirectory = entry.isDirectory
                    isPackage = entry.isPackage
                    isKnownSymlink = entry.isSymlink
                } else {
                    let values = try? item.resourceValues(forKeys: prefetchKeySet)
                    let candidate = SearchQuery.Candidate(url: item, resourceValues: values)
                    if evaluator.matches(candidate) {
                        appendIfNew(FileService.makeEntry(for: item, keys: standardKeySet))
                        hydratedEntryCount += 1
                    }
                    isDirectory = candidate.isDirectory
                    isPackage = candidate.isPackage
                    isKnownSymlink = false
                }

                if isDirectory && !isPackage && !isKnownSymlink {
                    if depth < maxDepth {
                        if let info = childDirInfo(for: item) {
                            if !info.isSymlink && visitedDirs.insert(info.identity).inserted {
                                subdirs.append(item)
                            }
                        } else {
                            subdirs.append(item)
                        }
                    } else {
                        if let info = childDirInfo(for: item) {
                            if !info.isSymlink && !visitedDirs.contains(info.identity) {
                                reachedDepthLimit = true
                            }
                        } else {
                            reachedDepthLimit = true
                        }
                    }
                }
            }
            for sub in subdirs {
                if isCancelled() { return }
                if results.count >= limit {
                    reachedLimit = true
                    return
                }
                walk(sub, depth: depth + 1)
            }
        }

        for root in dedupedRoots {
            if isCancelled() { break }
            if results.count >= limit {
                reachedLimit = true
                break
            }
            if let rootID = rootDirIdentity(for: root) {
                guard visitedDirs.insert(rootID).inserted else { continue }
            }
            walk(root, depth: 0)
        }
        let page = SearchResultPage(
            entries: results,
            isTruncated: reachedLimit || reachedDepthLimit,
            totalAvailableCount: nil,
            reachedLimit: reachedLimit,
            reachedDepthLimit: reachedDepthLimit
        )
        let diagnostics = SearchDiagnostics(
            prefetchedKeys: prefetchKeys,
            visitedItemCount: visitedItemCount,
            hydratedEntryCount: hydratedEntryCount
        )
        return (page, diagnostics)
    }

    public typealias RemoteDirectoryLister =
        @Sendable (
            ServerConnectionConfig, String, String?, TailscaleDialRoute?
        ) async -> Result<[FileEntry], FileOpError>

    public typealias RemoteFileContentReader =
        @Sendable (
            ServerConnectionConfig,
            String,
            String?,
            TailscaleDialRoute?,
            Int,
            @escaping @Sendable () -> Bool
        ) async -> Data?

    public static let remoteContentSearchMaxBytes: Int = SearchContentSnippetExtractor.maxTextBytes
    public static let remoteContentSearchMaxFileSizeBytes: Int64 = 2 * 1024 * 1024

    public static func defaultRemoteDirectoryLister(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?
    ) async -> Result<[FileEntry], FileOpError> {
        await defaultRemoteDirectoryLister(
            config: config,
            remotePath: remotePath,
            password: password,
            s3SessionToken: nil,
            tailscaleRoute: tailscaleRoute
        )
    }

    internal static func defaultRemoteDirectoryLister(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        s3SessionToken: String?,
        tailscaleRoute: TailscaleDialRoute?
    ) async -> Result<[FileEntry], FileOpError> {
        switch config.kind {
        case .webdav:
            return await NetworkService.listWebDAV(
                config: config,
                remotePath: remotePath,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
        case .s3:
            return await NetworkService.listS3(
                config: config,
                remotePath: remotePath,
                password: password,
                sessionToken: s3SessionToken,
                tailscaleRoute: tailscaleRoute
            )
        case .sftp:
            return await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let res = NetworkService.listSFTP(
                        config: config,
                        remotePath: remotePath,
                        password: password,
                        tailscaleRoute: tailscaleRoute
                    )
                    continuation.resume(returning: res)
                }
            }
        case .ftp:
            return await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let res = NetworkService.listFTP(
                        config: config,
                        remotePath: remotePath,
                        password: password,
                        tailscaleRoute: tailscaleRoute
                    )
                    continuation.resume(returning: res)
                }
            }
        case .ssh, .smb:
            return .failure(FileOpError(message: "当前远程协议 (\(config.kind.rawValue)) 暂不支持目录搜索"))
        }
    }

    internal final class SFTPPrefixSearchSessionState: Sendable {
        private struct State: Sendable {
            var sftpOnlyHosts: Set<String> = []
            var sshSearchUnavailableHosts: Set<String> = []
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func isSFTPOnlyHost(_ key: String) -> Bool {
            state.withLock { $0.sftpOnlyHosts.contains(key) }
        }

        func markSFTPOnlyHost(_ key: String) {
            state.withLock {
                _ = $0.sftpOnlyHosts.insert(key)
                _ = $0.sshSearchUnavailableHosts.insert(key)
            }
        }

        func isSSHSearchUnavailableHost(_ key: String) -> Bool {
            state.withLock {
                $0.sshSearchUnavailableHosts.contains(key) || $0.sftpOnlyHosts.contains(key)
            }
        }

        func markSSHSearchUnavailableHost(_ key: String) {
            state.withLock {
                _ = $0.sshSearchUnavailableHosts.insert(key)
            }
        }
    }

    @TaskLocal
    internal static var activeRemoteContentSearchSession: SFTPPrefixSearchSessionState?

    internal static func sftpHostSessionKey(for config: ServerConnectionConfig) -> String {
        "\(config.id.uuidString)|\(config.host.lowercased()):\(config.port)|\(config.username)"
    }

    internal typealias SFTPPrefixReader =
        @Sendable (
            ServerConnectionConfig,
            String,
            Int,
            String?,
            TailscaleDialRoute?,
            @escaping @Sendable () -> Bool
        ) async -> Result<Data, NetworkService.SFTPPrefixReadError>

    internal typealias SFTPDownloadPrefixFallback =
        @Sendable (
            ServerConnectionConfig,
            String,
            String?,
            TailscaleDialRoute?,
            Int,
            @escaping @Sendable () -> Bool
        ) async -> Data?

    internal static func downloadSFTPPrefixFallback(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        maxBytes: Int,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> Data? {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-remote-search-\(UUID().uuidString)", isDirectory: true)
        let tempFile = tempDir.appendingPathComponent("payload.bin", isDirectory: false)
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                defer { try? FileManager.default.removeItem(at: tempDir) }
                guard !isCancelled() else {
                    continuation.resume(returning: nil)
                    return
                }
                do {
                    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let downloadResult = NetworkService.downloadSFTP(
                    config: config,
                    remotePath: remotePath,
                    to: tempFile,
                    isDirectory: false,
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    inactivityTimeout: 15,
                    isCancelled: isCancelled
                )
                guard case .success = downloadResult, !isCancelled() else {
                    continuation.resume(returning: nil)
                    return
                }
                guard let handle = try? FileHandle(forReadingFrom: tempFile) else {
                    continuation.resume(returning: nil)
                    return
                }
                defer { try? handle.close() }
                let data = try? handle.read(upToCount: maxBytes)
                continuation.resume(returning: data)
            }
        }
    }

    internal static func readSFTPPrefixWithSessionFallback(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        maxBytes: Int,
        isCancelled: @escaping @Sendable () -> Bool,
        sessionState: SFTPPrefixSearchSessionState? = nil,
        readPrefix: SFTPPrefixReader = { cfg, path, limit, pwd, route, cancel in
            await NetworkService.readSFTPPrefix(
                config: cfg,
                remotePath: path,
                maxBytes: limit,
                password: pwd,
                tailscaleRoute: route,
                timeoutSeconds: 15,
                isCancelled: cancel
            )
        },
        downloadFallback: SFTPDownloadPrefixFallback = downloadSFTPPrefixFallback
    ) async -> Data? {
        guard maxBytes > 0, !isCancelled(), !Task.isCancelled else { return nil }
        let effectiveSession = sessionState ?? activeRemoteContentSearchSession
        let hostKey = sftpHostSessionKey(for: config)

        if effectiveSession?.isSFTPOnlyHost(hostKey) == true {
            return await downloadFallback(config, remotePath, password, tailscaleRoute, maxBytes, isCancelled)
        }

        switch await readPrefix(config, remotePath, maxBytes, password, tailscaleRoute, isCancelled) {
        case .success(let data):
            guard !isCancelled(), !Task.isCancelled, !data.isEmpty else { return nil }
            return data.count > maxBytes ? Data(data.prefix(maxBytes)) : data
        case .failure(.shellUnavailable):
            effectiveSession?.markSFTPOnlyHost(hostKey)
            guard !isCancelled(), !Task.isCancelled else { return nil }
            return await downloadFallback(config, remotePath, password, tailscaleRoute, maxBytes, isCancelled)
        case .failure(.cancelled), .failure(.failed):
            return nil
        }
    }

    /// Reads up to `maxBytes` of a remote file for bounded content search, streaming directly into memory
    /// via HTTP Range headers for WebDAV, `curl --range` for FTP/FTPS, and SSH `head -c` (with session-cached
    /// SFTP-only fallback to `NetworkService.downloadSFTP`) for SFTP.
    public static func defaultRemoteFileContentReader(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        maxBytes: Int,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> Data? {
        await defaultRemoteFileContentReader(
            config: config,
            remotePath: remotePath,
            password: password,
            s3SessionToken: nil,
            tailscaleRoute: tailscaleRoute,
            maxBytes: maxBytes,
            isCancelled: isCancelled
        )
    }

    internal static func defaultRemoteFileContentReader(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
        s3SessionToken: String?,
        tailscaleRoute: TailscaleDialRoute?,
        maxBytes: Int,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> Data? {
        guard maxBytes > 0, !isCancelled(), !Task.isCancelled else { return nil }

        switch config.kind {
        case .webdav:
            guard
                let request = NetworkService.makeWebDAVRequest(
                    method: "GET",
                    config: config,
                    remotePath: remotePath,
                    password: password,
                    headers: ["Range": "bytes=0-\(maxBytes - 1)"],
                    timeoutInterval: 15
                )
            else {
                return nil
            }
            do {
                let (data, response) = try await NetworkService.performWebDAVDataRequest(
                    request,
                    config: config,
                    tailscaleRoute: tailscaleRoute
                )
                guard !isCancelled(), !Task.isCancelled else { return nil }
                if let http = response as? HTTPURLResponse,
                    http.statusCode != 200 && http.statusCode != 206
                {
                    return nil
                }
                guard !data.isEmpty else { return nil }
                return data.count > maxBytes ? Data(data.prefix(maxBytes)) : data
            } catch {
                return nil
            }

        case .sftp:
            return await readSFTPPrefixWithSessionFallback(
                config: config,
                remotePath: remotePath,
                password: password,
                tailscaleRoute: tailscaleRoute,
                maxBytes: maxBytes,
                isCancelled: isCancelled
            )

        case .ftp:
            let result = await NetworkService.readFTPPrefix(
                config: config,
                remotePath: remotePath,
                maxBytes: maxBytes,
                password: password,
                tailscaleRoute: tailscaleRoute,
                timeoutSeconds: 15,
                isCancelled: isCancelled
            )
            guard !isCancelled(), !Task.isCancelled else { return nil }
            guard case .success(let data) = result, !data.isEmpty else { return nil }
            return data.count > maxBytes ? Data(data.prefix(maxBytes)) : data

        case .s3:
            let credentials = S3Client.loadCredentials(
                for: config,
                passwordOverride: password,
                sessionTokenOverride: s3SessionToken
            )
            let (bucketOpt, key) = S3Client.splitBucketAndKey(config: config, remotePath: remotePath)
            guard let bucket = bucketOpt, !bucket.isEmpty, !key.isEmpty else { return nil }
            do {
                let data = try await NetworkService.s3Client.getObjectData(
                    config: config,
                    bucket: bucket,
                    key: key,
                    credentials: credentials,
                    tailscaleRoute: tailscaleRoute
                )
                guard !isCancelled(), !Task.isCancelled, !data.isEmpty else { return nil }
                return data.count > maxBytes ? Data(data.prefix(maxBytes)) : data
            } catch {
                return nil
            }

        case .ssh, .smb:
            return nil
        }
    }

    /// Returns protocol-aware bounded worker limits for concurrent remote directory traversal.
    public static func defaultRemoteSearchConcurrency(for kind: ServerProtocolKind) -> Int {
        switch kind {
        case .webdav, .s3:
            return 4
        case .sftp:
            return 3
        case .ftp:
            return 2
        case .ssh, .smb:
            return 1
        }
    }

    private enum RemoteSearchTaskResult: Sendable {
        case listing(dirPath: String, depth: Int, result: Result<[FileEntry], FileOpError>)
        case content(entry: FileEntry, matched: Bool, snippet: SearchContentSnippet?)
    }

    private static func isRemoteContentCandidate(_ entry: FileEntry) -> Bool {
        guard SearchContentSnippetExtractor.isReadableRemoteTextEntry(entry) else { return false }
        if let size = entry.fileSize {
            return size > 0 && size <= remoteContentSearchMaxFileSizeBytes
        }
        return true
    }

    internal typealias RemoteSSHSearcher =
        @Sendable (
            ServerConnectionConfig,
            String,
            SearchQuery,
            String?,
            TailscaleDialRoute?,
            Int,
            Int,
            Bool,
            @escaping @Sendable () -> Bool
        ) async -> Result<SearchResultPage, NetworkService.RemoteSSHSearchError>

    internal typealias RemoteSSHCommandExecutor =
        @Sendable (
            ServerConnectionConfig,
            String,
            String?,
            TailscaleDialRoute?,
            Int,
            TimeInterval,
            Bool,
            @escaping @Sendable () -> Bool
        ) async -> Result<NetworkService.RemoteSSHSearchCommandOutput, NetworkService.RemoteSSHSearchError>

    private struct RemoteFindPushdownPlan {
        let namePatterns: [String]
        let directoriesOnly: Bool
        let hasUnpushedFilters: Bool
    }

    private static func escapeFindGlobLiteral(_ raw: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(raw.count)
        for ch in raw {
            switch ch {
            case "\\", "*", "?", "[", "]":
                escaped.append("\\")
                escaped.append(ch)
            default:
                escaped.append(ch)
            }
        }
        return escaped
    }

    private static func isPureASCII(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy(\.isASCII)
    }

    private static func extractFindPushdownPlan(
        for query: SearchQuery,
        matchContent: Bool
    ) -> RemoteFindPushdownPlan {
        if query.isEmpty {
            return RemoteFindPushdownPlan(namePatterns: [], directoriesOnly: false, hasUnpushedFilters: false)
        }
        if query.rootGroup.hasCompoundSemantics || query.orGroups.isEmpty {
            return RemoteFindPushdownPlan(namePatterns: [], directoriesOnly: false, hasUnpushedFilters: true)
        }

        var patterns: [String] = []
        var seenPatterns = Set<String>()
        var allGroupsHavePattern = true
        var allGroupsDirectoriesOnly = true
        var hasUnpushedFilters = false

        for group in query.orGroups {
            var groupPattern: String?
            var groupIsDirectoriesOnly = false
            var groupPushedTermCount = 0

            for term in group {
                switch term {
                case .kind(.folder, let negated) where !negated:
                    groupIsDirectoriesOnly = true
                    groupPushedTermCount += 1
                case .ext(let ext, let negated) where !negated && !ext.isEmpty && isPureASCII(ext):
                    if groupPattern == nil {
                        groupPattern = "*.\(escapeFindGlobLiteral(ext))"
                        groupPushedTermCount += 1
                    } else {
                        hasUnpushedFilters = true
                    }
                case .glob(let glob, let negated) where !negated && !glob.isEmpty && isPureASCII(glob):
                    if groupPattern == nil {
                        groupPattern = glob
                        groupPushedTermCount += 1
                    } else {
                        hasUnpushedFilters = true
                    }
                case .name(let op, let value, let negated) where !negated && !value.isEmpty && isPureASCII(value):
                    if groupPattern == nil {
                        let escaped = escapeFindGlobLiteral(value)
                        switch op {
                        case .contains: groupPattern = "*\(escaped)*"
                        case .beginsWith: groupPattern = "\(escaped)*"
                        case .endsWith: groupPattern = "*\(escaped)"
                        case .exact: groupPattern = escaped
                        }
                        groupPushedTermCount += 1
                    } else {
                        hasUnpushedFilters = true
                    }
                case .text(let value, let negated) where !matchContent && !negated && !value.isEmpty && isPureASCII(value):
                    if groupPattern == nil {
                        groupPattern = "*\(escapeFindGlobLiteral(value))*"
                        groupPushedTermCount += 1
                    } else {
                        hasUnpushedFilters = true
                    }
                default:
                    hasUnpushedFilters = true
                }
            }

            if !groupIsDirectoriesOnly {
                allGroupsDirectoriesOnly = false
            }
            if let pattern = groupPattern {
                let key = pattern.lowercased()
                if seenPatterns.insert(key).inserted {
                    patterns.append(pattern)
                }
            } else {
                allGroupsHavePattern = false
            }
            if groupPushedTermCount < group.count {
                hasUnpushedFilters = true
            }
        }

        return RemoteFindPushdownPlan(
            namePatterns: allGroupsHavePattern ? patterns : [],
            directoriesOnly: allGroupsDirectoriesOnly,
            hasUnpushedFilters: hasUnpushedFilters || !allGroupsHavePattern
        )
    }

    private static func queryRequiresRemoteMetadata(_ query: SearchQuery) -> Bool {
        for term in query.rootGroup.allTerms() {
            switch term {
            case .size, .modifiedWithinDays, .modifiedDate, .createdDate:
                return true
            default:
                continue
            }
        }
        return false
    }

    private static func remoteRelativeDepth(of path: String, under normalizedRoot: String) -> Int {
        let cleanPath = normalizeRemotePath(path)
        let prefix = normalizedRoot == "/" ? "/" : normalizedRoot + "/"
        guard cleanPath.hasPrefix(prefix) else { return 0 }
        let relative = cleanPath.dropFirst(prefix.count)
        let components = relative.split(separator: "/")
        return max(0, components.count - 1)
    }

    internal static func executeRemoteSSHSearch(
        config: ServerConnectionConfig,
        rootPath: String,
        query: SearchQuery,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        maxDepth: Int,
        limit: Int,
        matchContent: Bool,
        isCancelled: @escaping @Sendable () -> Bool,
        runCommand: RemoteSSHCommandExecutor = { cfg, cmd, pwd, route, maxBytes, timeout, allowNoMatch, cancel in
            await NetworkService.runSSHRemoteSearch(
                config: cfg,
                remoteCommand: cmd,
                password: pwd,
                tailscaleRoute: route,
                maxStdoutBytes: maxBytes,
                timeoutSeconds: timeout,
                allowGrepNoMatchExitCode: allowNoMatch,
                isCancelled: cancel
            )
        }
    ) async -> Result<SearchResultPage, NetworkService.RemoteSSHSearchError> {
        guard !isCancelled(), !Task.isCancelled else {
            return .failure(.cancelled)
        }
        guard limit > 0 else {
            return .success(
                SearchResultPage(
                    entries: [],
                    isTruncated: true,
                    totalAvailableCount: nil,
                    reachedLimit: true,
                    reachedDepthLimit: false
                )
            )
        }

        let normalizedRoot = normalizeRemotePath(rootPath)
        let positiveTextTerms = matchContent ? SearchContentSnippetExtractor.positiveTextTerms(from: query) : []
        let shouldGrepContent = matchContent && !positiveTextTerms.isEmpty
        let needsMetadataForGrep = shouldGrepContent && queryRequiresRemoteMetadata(query)
        let searchNow = Date()
        let evaluator = query.prepared(now: searchNow)

        let plan =
            needsMetadataForGrep
            ? RemoteFindPushdownPlan(namePatterns: [], directoriesOnly: false, hasUnpushedFilters: true)
            : extractFindPushdownPlan(for: query, matchContent: matchContent)
        let findLimit = plan.hasUnpushedFilters ? max(limit + 1, min(limit * 8, 5000)) : limit

        let findCommand: String
        switch NetworkService.buildRemoteFindSearchCommand(
            rootPath: normalizedRoot,
            maxDepth: maxDepth,
            limit: findLimit,
            namePatterns: plan.namePatterns,
            directoriesOnly: plan.directoriesOnly
        ) {
        case .success(let cmd):
            findCommand = cmd
        case .failure(let err):
            return .failure(.failed(err.message))
        }

        let findOutput: NetworkService.RemoteSSHSearchCommandOutput
        switch await runCommand(
            config,
            findCommand,
            password,
            tailscaleRoute,
            NetworkService.remoteSearchMaxStdoutBytes,
            30,
            false,
            isCancelled
        ) {
        case .success(let output):
            findOutput = output
        case .failure(let err):
            return .failure(err)
        }

        if isCancelled() || Task.isCancelled {
            return .failure(.cancelled)
        }

        let findText = String(data: findOutput.stdout, encoding: .utf8) ?? ""
        let parsedFindEntries = NetworkService.parseRemoteFindSearchOutput(
            findText,
            config: config,
            rootPath: normalizedRoot
        )
        let findHitCap = findOutput.truncatedStdout || parsedFindEntries.count > findLimit

        var results: [FileEntry] = []
        var contentSnippets: [URL: SearchContentSnippet] = [:]
        var matchedPaths = Set<String>()
        var metadataByPath: [String: FileEntry] = [:]
        var reachedLimit = false
        var reachedDepthLimit = false

        for entry in parsedFindEntries {
            if isCancelled() || Task.isCancelled {
                return .failure(.cancelled)
            }
            let entryPath = remotePathForEntry(entry, parentPath: normalizedRoot)
            if shouldGrepContent {
                metadataByPath[entryPath] = entry
            }
            if entry.isDirectory && !entry.isPackage {
                if remoteRelativeDepth(of: entryPath, under: normalizedRoot) >= maxDepth {
                    reachedDepthLimit = true
                }
            }
            if evaluator.matches(entry) {
                if results.count < limit {
                    if matchedPaths.insert(entryPath).inserted {
                        results.append(entry)
                    }
                } else {
                    reachedLimit = true
                }
            }
        }

        if findHitCap && (results.count >= limit || findOutput.truncatedStdout || plan.hasUnpushedFilters) {
            reachedLimit = true
        }

        if shouldGrepContent && !reachedLimit && !isCancelled() && !Task.isCancelled {
            let grepCommand: String
            switch NetworkService.buildRemoteGrepSearchCommand(
                rootPath: normalizedRoot,
                terms: positiveTextTerms,
                maxDepth: maxDepth,
                maxFileSizeBytes: remoteContentSearchMaxFileSizeBytes,
                limit: limit
            ) {
            case .success(let cmd):
                grepCommand = cmd
            case .failure(let err):
                return .failure(.failed(err.message))
            }

            let grepOutput: NetworkService.RemoteSSHSearchCommandOutput
            switch await runCommand(
                config,
                grepCommand,
                password,
                tailscaleRoute,
                NetworkService.remoteSearchMaxStdoutBytes,
                30,
                true,
                isCancelled
            ) {
            case .success(let output):
                grepOutput = output
            case .failure(let err):
                return .failure(err)
            }

            if isCancelled() || Task.isCancelled {
                return .failure(.cancelled)
            }

            let grepText = String(data: grepOutput.stdout, encoding: .utf8) ?? ""
            let grepMatches = NetworkService.parseRemoteGrepSearchOutput(grepText, rootPath: normalizedRoot)

            var orderedPaths: [String] = []
            var linesByPath: [String: [String]] = [:]
            for match in grepMatches {
                if linesByPath[match.remotePath] == nil {
                    if orderedPaths.count >= limit + 1 {
                        break
                    }
                    orderedPaths.append(match.remotePath)
                    linesByPath[match.remotePath] = [match.lineText]
                } else if (linesByPath[match.remotePath]?.count ?? 0) < 8 {
                    linesByPath[match.remotePath]?.append(match.lineText)
                }
            }

            let grepHitCap = grepOutput.truncatedStdout || orderedPaths.count > limit

            for path in orderedPaths {
                if isCancelled() || Task.isCancelled {
                    return .failure(.cancelled)
                }
                if matchedPaths.contains(path) {
                    continue
                }
                let lines = linesByPath[path] ?? []
                let combinedText = lines.joined(separator: "\n")
                let name = (path as NSString).lastPathComponent
                let entry =
                    metadataByPath[path]
                    ?? FileEntry(
                        url: RemoteLocationURL.make(serverID: config.id, remotePath: path),
                        name: name,
                        isDirectory: false,
                        isHidden: name.hasPrefix("."),
                        isRemote: true
                    )
                guard evaluator.matches(entry, supplementaryText: combinedText) else {
                    continue
                }
                if results.count < limit {
                    if matchedPaths.insert(path).inserted {
                        results.append(entry)
                        let snippet =
                            lines.first.flatMap { SearchContentSnippetExtractor.makeSnippet(from: $0, terms: positiveTextTerms) }
                            ?? SearchContentSnippetExtractor.makeSnippet(from: combinedText, terms: positiveTextTerms)
                        if let snippet {
                            contentSnippets[entry.url] = snippet
                        }
                    }
                } else {
                    reachedLimit = true
                    break
                }
            }

            if grepHitCap && (results.count >= limit || grepOutput.truncatedStdout) {
                reachedLimit = true
            }
        }

        return .success(
            SearchResultPage(
                entries: results,
                isTruncated: reachedLimit || reachedDepthLimit,
                totalAvailableCount: nil,
                reachedLimit: reachedLimit,
                reachedDepthLimit: reachedDepthLimit,
                contentSnippets: contentSnippets
            )
        )
    }

    /// 可取消的远程 SFTP / WebDAV / FTP 递归目录搜索，支持有界文件内容匹配并返回包含截断元数据与片段预览的 `SearchResultPage`。
    public static func searchRemoteDirectoryPage(
        config: ServerConnectionConfig,
        rootPath: String,
        query: SearchQuery,
        password: String?,
        s3SessionToken: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxDepth: Int = 4,
        limit: Int = 300,
        maxConcurrency: Int? = nil,
        matchContent: Bool = false,
        isCancelled: @Sendable @escaping () -> Bool,
        listDirectory: RemoteDirectoryLister? = nil,
        readRemoteFilePrefix: RemoteFileContentReader? = nil
    ) async -> Result<SearchResultPage, FileOpError> {
        await searchRemoteDirectoryPageWithSSHOverride(
            config: config,
            rootPath: rootPath,
            query: query,
            password: password,
            s3SessionToken: s3SessionToken,
            tailscaleRoute: tailscaleRoute,
            maxDepth: maxDepth,
            limit: limit,
            maxConcurrency: maxConcurrency,
            matchContent: matchContent,
            isCancelled: isCancelled,
            listDirectory: listDirectory,
            readRemoteFilePrefix: readRemoteFilePrefix,
            sshSearch: nil
        )
    }

    internal static func searchRemoteDirectoryPageWithSSHOverride(
        config: ServerConnectionConfig,
        rootPath: String,
        query: SearchQuery,
        password: String?,
        s3SessionToken: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxDepth: Int = 4,
        limit: Int = 300,
        maxConcurrency: Int? = nil,
        matchContent: Bool = false,
        isCancelled: @Sendable @escaping () -> Bool,
        listDirectory: RemoteDirectoryLister? = nil,
        readRemoteFilePrefix: RemoteFileContentReader? = nil,
        sshSearch: RemoteSSHSearcher? = nil
    ) async -> Result<SearchResultPage, FileOpError> {
        let sessionState = activeRemoteContentSearchSession ?? SFTPPrefixSearchSessionState()
        return await $activeRemoteContentSearchSession.withValue(sessionState) {
            await searchRemoteDirectoryPageWithSession(
                config: config,
                rootPath: rootPath,
                query: query,
                password: password,
                s3SessionToken: s3SessionToken,
                tailscaleRoute: tailscaleRoute,
                maxDepth: maxDepth,
                limit: limit,
                maxConcurrency: maxConcurrency,
                matchContent: matchContent,
                isCancelled: isCancelled,
                listDirectory: listDirectory,
                readRemoteFilePrefix: readRemoteFilePrefix,
                sshSearch: sshSearch,
                sessionState: sessionState
            )
        }
    }

    private static func searchRemoteDirectoryPageWithSession(
        config: ServerConnectionConfig,
        rootPath: String,
        query: SearchQuery,
        password: String?,
        s3SessionToken: String?,
        tailscaleRoute: TailscaleDialRoute?,
        maxDepth: Int,
        limit: Int,
        maxConcurrency: Int?,
        matchContent: Bool,
        isCancelled: @Sendable @escaping () -> Bool,
        listDirectory: RemoteDirectoryLister?,
        readRemoteFilePrefix: RemoteFileContentReader?,
        sshSearch: RemoteSSHSearcher?,
        sessionState: SFTPPrefixSearchSessionState
    ) async -> Result<SearchResultPage, FileOpError> {
        let normalizedRoot = normalizeRemotePath(rootPath)
        let effectiveListDirectory: RemoteDirectoryLister =
            listDirectory
            ?? { cfg, path, pwd, route in
                await defaultRemoteDirectoryLister(
                    config: cfg,
                    remotePath: path,
                    password: pwd,
                    s3SessionToken: s3SessionToken,
                    tailscaleRoute: route
                )
            }
        let effectiveReadRemoteFilePrefix: RemoteFileContentReader =
            readRemoteFilePrefix
            ?? { cfg, path, pwd, route, maxBytes, cancel in
                await defaultRemoteFileContentReader(
                    config: cfg,
                    remotePath: path,
                    password: pwd,
                    s3SessionToken: s3SessionToken,
                    tailscaleRoute: route,
                    maxBytes: maxBytes,
                    isCancelled: cancel
                )
            }

        if isCancelled() || Task.isCancelled {
            return .success(
                SearchResultPage(
                    entries: [],
                    isTruncated: false,
                    totalAvailableCount: nil,
                    reachedLimit: false,
                    reachedDepthLimit: false
                )
            )
        }

        if config.kind == .sftp && !normalizedRoot.hasPrefix("~") {
            let effectiveSSHSearch: RemoteSSHSearcher?
            if let sshSearch {
                effectiveSSHSearch = sshSearch
            } else if listDirectory == nil && readRemoteFilePrefix == nil {
                effectiveSSHSearch = { cfg, root, q, pwd, route, depth, lim, content, cancel in
                    await executeRemoteSSHSearch(
                        config: cfg,
                        rootPath: root,
                        query: q,
                        password: pwd,
                        tailscaleRoute: route,
                        maxDepth: depth,
                        limit: lim,
                        matchContent: content,
                        isCancelled: cancel
                    )
                }
            } else {
                effectiveSSHSearch = nil
            }

            let hostKey = sftpHostSessionKey(for: config)
            if let effectiveSSHSearch, !sessionState.isSSHSearchUnavailableHost(hostKey) {
                switch await effectiveSSHSearch(
                    config,
                    normalizedRoot,
                    query,
                    password,
                    tailscaleRoute,
                    maxDepth,
                    limit,
                    matchContent,
                    isCancelled
                ) {
                case .success(let page):
                    return .success(page)
                case .failure(.cancelled):
                    return .success(
                        SearchResultPage(
                            entries: [],
                            isTruncated: false,
                            totalAvailableCount: nil,
                            reachedLimit: false,
                            reachedDepthLimit: false
                        )
                    )
                case .failure(.shellUnavailable(let reason)):
                    sessionState.markSSHSearchUnavailableHost(hostKey)
                    if NetworkService.isSSHShellUnavailableError(stderr: reason) {
                        sessionState.markSFTPOnlyHost(hostKey)
                    }
                case .failure(.failed(let message)):
                    return .failure(FileOpError(message: message))
                }
            }
        }

        let workerLimit = max(1, maxConcurrency ?? defaultRemoteSearchConcurrency(for: config.kind))
        let positiveTextTerms = matchContent ? SearchContentSnippetExtractor.positiveTextTerms(from: query) : []
        let shouldInspectContent = matchContent && !positiveTextTerms.isEmpty
        var results: [FileEntry] = []
        var contentSnippets: [URL: SearchContentSnippet] = [:]
        var visitedPaths = Set<String>([normalizedRoot])
        var dirQueue: [(path: String, depth: Int)] = []
        var dirHeadIndex = 0
        var contentQueue: [(entry: FileEntry, remotePath: String)] = []
        var contentHeadIndex = 0
        let searchNow = Date()
        let evaluator = query.prepared(now: searchNow)
        var firstError: FileOpError?
        var succeededAtLeastOnce = false
        var reachedLimit = false
        var reachedDepthLimit = false

        func processEntries(_ entries: [FileEntry], dirPath: String, depth: Int) {
            for entry in entries {
                if isCancelled() || Task.isCancelled {
                    break
                }
                if results.count >= limit {
                    reachedLimit = true
                    break
                }
                if evaluator.matches(entry) {
                    results.append(entry)
                } else if shouldInspectContent && isRemoteContentCandidate(entry) {
                    let entryPath = remotePathForEntry(entry, parentPath: dirPath)
                    contentQueue.append((entry, entryPath))
                }
                if entry.isDirectory && !entry.isPackage {
                    let childPath = remotePathForEntry(entry, parentPath: dirPath)
                    if depth < maxDepth {
                        if visitedPaths.insert(childPath).inserted {
                            dirQueue.append((childPath, depth + 1))
                        }
                    } else if !visitedPaths.contains(childPath) {
                        reachedDepthLimit = true
                    }
                }
            }
        }

        if isCancelled() || Task.isCancelled {
            return .success(
                SearchResultPage(
                    entries: results,
                    isTruncated: false,
                    totalAvailableCount: nil,
                    reachedLimit: false,
                    reachedDepthLimit: false
                )
            )
        }
        if results.count >= limit {
            return .success(
                SearchResultPage(
                    entries: results,
                    isTruncated: true,
                    totalAvailableCount: nil,
                    reachedLimit: true,
                    reachedDepthLimit: false
                )
            )
        }

        // List depth 0 first so root errors fail immediately and SFTP ControlMaster warms up before fan-out.
        let rootListing = await effectiveListDirectory(config, normalizedRoot, password, tailscaleRoute)
        if !isCancelled() && !Task.isCancelled {
            switch rootListing {
            case .failure(let err):
                return .failure(err)
            case .success(let entries):
                succeededAtLeastOnce = true
                processEntries(entries, dirPath: normalizedRoot, depth: 0)
            }
        }

        if !reachedLimit
            && (dirHeadIndex < dirQueue.count || contentHeadIndex < contentQueue.count)
            && !isCancelled()
            && !Task.isCancelled
        {
            if results.count >= limit {
                reachedLimit = true
            } else {
                await withTaskGroup(of: RemoteSearchTaskResult.self) { group in
                    var inFlight = 0

                    while true {
                        while inFlight < workerLimit,
                            !reachedLimit,
                            results.count < limit,
                            !isCancelled(),
                            !Task.isCancelled
                        {
                            if contentHeadIndex < contentQueue.count {
                                let nextFile = contentQueue[contentHeadIndex]
                                contentHeadIndex += 1
                                if contentHeadIndex >= 256 && contentHeadIndex * 2 >= contentQueue.count {
                                    contentQueue.removeFirst(contentHeadIndex)
                                    contentHeadIndex = 0
                                }
                                inFlight += 1
                                group.addTask {
                                    if isCancelled() || Task.isCancelled {
                                        return .content(entry: nextFile.entry, matched: false, snippet: nil)
                                    }
                                    let data = await effectiveReadRemoteFilePrefix(
                                        config,
                                        nextFile.remotePath,
                                        password,
                                        tailscaleRoute,
                                        remoteContentSearchMaxBytes,
                                        { isCancelled() || Task.isCancelled }
                                    )
                                    if isCancelled() || Task.isCancelled {
                                        return .content(entry: nextFile.entry, matched: false, snippet: nil)
                                    }
                                    guard let data,
                                        let decoded = SearchContentSnippetExtractor.decodeTextData(data),
                                        evaluator.matches(nextFile.entry, supplementaryText: decoded)
                                    else {
                                        return .content(entry: nextFile.entry, matched: false, snippet: nil)
                                    }
                                    let snippet = SearchContentSnippetExtractor.makeSnippet(
                                        from: decoded,
                                        terms: positiveTextTerms
                                    )
                                    return .content(entry: nextFile.entry, matched: true, snippet: snippet)
                                }
                            } else if dirHeadIndex < dirQueue.count {
                                let nextDir = dirQueue[dirHeadIndex]
                                dirHeadIndex += 1
                                if dirHeadIndex >= 256 && dirHeadIndex * 2 >= dirQueue.count {
                                    dirQueue.removeFirst(dirHeadIndex)
                                    dirHeadIndex = 0
                                }
                                inFlight += 1
                                group.addTask {
                                    if isCancelled() || Task.isCancelled {
                                        return .listing(dirPath: nextDir.path, depth: nextDir.depth, result: .success([]))
                                    }
                                    let listing = await effectiveListDirectory(config, nextDir.path, password, tailscaleRoute)
                                    return .listing(dirPath: nextDir.path, depth: nextDir.depth, result: listing)
                                }
                            } else {
                                break
                            }
                        }

                        guard let taskResult = await group.next() else {
                            break
                        }
                        inFlight -= 1

                        if isCancelled() || Task.isCancelled {
                            group.cancelAll()
                            break
                        }

                        if results.count >= limit {
                            reachedLimit = true
                            group.cancelAll()
                            break
                        }

                        switch taskResult {
                        case .listing(let dirPath, let depth, let listing):
                            switch listing {
                            case .failure(let err):
                                if firstError == nil {
                                    firstError = err
                                }
                            case .success(let entries):
                                succeededAtLeastOnce = true
                                processEntries(entries, dirPath: dirPath, depth: depth)
                            }
                        case .content(let entry, let matched, let snippet):
                            if matched {
                                if results.count < limit {
                                    results.append(entry)
                                    if let snippet {
                                        contentSnippets[entry.url] = snippet
                                    }
                                } else {
                                    reachedLimit = true
                                }
                            }
                        }

                        if isCancelled() || Task.isCancelled {
                            group.cancelAll()
                            break
                        }

                        if reachedLimit {
                            group.cancelAll()
                            break
                        }

                        if results.count >= limit {
                            if dirHeadIndex < dirQueue.count || contentHeadIndex < contentQueue.count || inFlight > 0 {
                                reachedLimit = true
                            }
                            group.cancelAll()
                            break
                        }
                    }
                }
            }
        }

        if !succeededAtLeastOnce, let firstError {
            return .failure(firstError)
        }
        let page = SearchResultPage(
            entries: results,
            isTruncated: reachedLimit || reachedDepthLimit,
            totalAvailableCount: nil,
            reachedLimit: reachedLimit,
            reachedDepthLimit: reachedDepthLimit,
            contentSnippets: contentSnippets
        )
        return .success(page)
    }

    private static func normalizeRemotePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "/" }
        if trimmed == "/" { return "/" }
        var normalized = trimmed
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    private static func remotePathForEntry(_ entry: FileEntry, parentPath: String) -> String {
        if let parsed = RemoteLocationURL.parse(entry.url) {
            return normalizeRemotePath(parsed.remotePath)
        }
        let base = parentPath == "/" ? "" : parentPath
        return normalizeRemotePath("\(base)/\(entry.name)")
    }
}

/// Spotlight (NSMetadataQuery) 搜索会话，支持全盘 / 当前目录 / Finder 标签检索。
@MainActor
public final class SpotlightSearchSession {

    nonisolated(unsafe) private var metadataQuery: NSMetadataQuery?
    nonisolated(unsafe) private var observer: (any NSObjectProtocol)?
    nonisolated(unsafe) private var activeHydrationCancellation: CancellationToken?
    nonisolated(unsafe) private var activeSnippetCancellation: CancellationToken?
    nonisolated(unsafe) private var activeSnippetTask: Task<Void, Never>?
    private var activeToken = UUID()
    internal var snippetExtractorForTesting: (@Sendable (FileEntry, [String], (@Sendable () -> Bool)?) -> SearchContentSnippet?)?

    public init() {}

    deinit {
        activeHydrationCancellation?.cancel()
        activeSnippetCancellation?.cancel()
        activeSnippetTask?.cancel()
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let mq = metadataQuery {
            if Thread.isMainThread {
                mq.stop()
            } else {
                DispatchQueue.main.async { mq.stop() }
            }
        }
    }

    public func cancelSnippetExtraction() {
        activeSnippetCancellation?.cancel()
        activeSnippetCancellation = nil
        activeSnippetTask?.cancel()
        activeSnippetTask = nil
    }

    public func stop() {
        activeToken = UUID()
        activeHydrationCancellation?.cancel()
        activeHydrationCancellation = nil
        cancelSnippetExtraction()
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        metadataQuery?.stop()
        metadataQuery = nil
    }

    public nonisolated static func tagSearchPredicate(for tagFilter: String) -> NSPredicate {
        let trimmed = tagFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        if let aliases = FileService.standardTagAliases(for: trimmed), aliases.count > 1 {
            let subpredicates = aliases.map { NSPredicate(format: "kMDItemUserTags ==[cd] %@", $0) }
            return NSCompoundPredicate(orPredicateWithSubpredicates: subpredicates)
        }
        return NSPredicate(format: "kMDItemUserTags ==[cd] %@", trimmed)
    }

    public nonisolated static func composePredicate(
        rawPredicate: NSPredicate?,
        tagFilter: String?,
        queryText: String,
        searchQuery: SearchQuery?,
        matchContent: Bool,
        now: Date = Date()
    ) -> NSPredicate? {
        if let rawPredicate {
            let effectiveQuery = searchQuery ?? SearchQuery(rawQuery: queryText)
            if !effectiveQuery.isEmpty,
                let refinementPredicate = effectiveQuery.spotlightPredicate(matchContent: matchContent, now: now)
            {
                return NSCompoundPredicate(andPredicateWithSubpredicates: [rawPredicate, refinementPredicate])
            }
            return rawPredicate
        }
        if let tagFilter, !tagFilter.isEmpty {
            return Self.tagSearchPredicate(for: tagFilter)
        }
        let effectiveQuery = searchQuery ?? SearchQuery(rawQuery: queryText)
        return effectiveQuery.spotlightPredicate(matchContent: matchContent, now: now)
    }

    public func search(
        queryText: String,
        scopeURL: URL?,
        tagFilter: String? = nil,
        searchQuery: SearchQuery? = nil,
        matchContent: Bool = false,
        rawPredicate: NSPredicate? = nil,
        scopeURLs: [URL]? = nil,
        limit: Int = 300,
        onComplete: @escaping @MainActor ([FileEntry]) -> Void
    ) {
        searchPage(
            queryText: queryText,
            scopeURL: scopeURL,
            tagFilter: tagFilter,
            searchQuery: searchQuery,
            matchContent: matchContent,
            rawPredicate: rawPredicate,
            scopeURLs: scopeURLs,
            limit: limit
        ) { page in
            onComplete(page.entries)
        }
    }

    public func searchPage(
        queryText: String,
        scopeURL: URL?,
        tagFilter: String? = nil,
        searchQuery: SearchQuery? = nil,
        matchContent: Bool = false,
        rawPredicate: NSPredicate? = nil,
        scopeURLs: [URL]? = nil,
        limit: Int = 300,
        onComplete: @escaping @MainActor (SearchResultPage) -> Void
    ) {
        stop()
        let token = UUID()
        activeToken = token

        guard
            let resolvedPredicate = Self.composePredicate(
                rawPredicate: rawPredicate,
                tagFilter: tagFilter,
                queryText: queryText,
                searchQuery: searchQuery,
                matchContent: matchContent
            )
        else {
            onComplete(SearchResultPage(entries: []))
            return
        }

        let mq = NSMetadataQuery()
        if let scopeURLs, !scopeURLs.isEmpty {
            mq.searchScopes = scopeURLs
        } else if let scopeURL {
            mq.searchScopes = [scopeURL]
        } else {
            mq.searchScopes = [NSMetadataQueryLocalComputerScope]
        }

        mq.predicate = resolvedPredicate
        mq.sortDescriptors = [NSSortDescriptor(key: kMDItemFSContentChangeDate as String, ascending: false)]

        observer = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: mq,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeToken == token, let active = self.metadataQuery else { return }
                active.disableUpdates()
                let totalCount = active.resultCount
                let count = min(limit, totalCount)
                let reachedLimit = totalCount > limit
                var paths: [String] = []
                paths.reserveCapacity(count)
                for idx in 0..<count {
                    if let item = active.result(at: idx) as? NSMetadataItem,
                        let path = item.value(forAttribute: kMDItemPath as String) as? String
                    {
                        paths.append(path)
                    }
                }
                self.stop()
                self.deliverHydratedPaths(
                    paths,
                    totalCount: totalCount,
                    reachedLimit: reachedLimit,
                    onComplete: onComplete
                )
            }
        }

        metadataQuery = mq
        mq.start()
    }

    internal func deliverHydratedPaths(
        _ paths: [String],
        totalCount: Int,
        reachedLimit: Bool,
        onComplete: @escaping @MainActor (SearchResultPage) -> Void
    ) {
        let hydrationCancel = CancellationToken()
        activeHydrationCancellation = hydrationCancel
        let capturedPaths = paths
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if hydrationCancel.isCancelled { return }
            let keys = Set(FileService.standardResourceKeys)
            var entries: [FileEntry] = []
            entries.reserveCapacity(capturedPaths.count)
            for path in capturedPaths {
                if hydrationCancel.isCancelled { return }
                entries.append(FileService.makeEntry(for: URL(fileURLWithPath: path), keys: keys))
            }
            if hydrationCancel.isCancelled { return }
            let page = SearchResultPage(
                entries: entries,
                isTruncated: reachedLimit,
                totalAvailableCount: totalCount,
                reachedLimit: reachedLimit,
                reachedDepthLimit: false,
                contentSnippets: [:]
            )
            DispatchQueue.main.async {
                guard !hydrationCancel.isCancelled else { return }
                onComplete(page)
                _ = self
            }
        }
    }

    public func extractSnippetsInBackground(
        for entries: [FileEntry],
        terms: [String],
        excluding existingURLs: Set<URL> = [],
        maxEntries: Int = SearchContentSnippetExtractor.defaultBatchLimit,
        initialBatchSize: Int = SearchContentSnippetExtractor.initialProgressiveBatchSize,
        batchSize: Int = SearchContentSnippetExtractor.defaultProgressiveBatchSize,
        maxConcurrency: Int = SearchContentSnippetExtractor.defaultMaxConcurrentExtractions,
        onBatch: @escaping @MainActor ([URL: SearchContentSnippet]) -> Void,
        onComplete: (@MainActor () -> Void)? = nil
    ) {
        cancelSnippetExtraction()
        guard !entries.isEmpty, !terms.isEmpty, maxEntries > 0 else {
            onComplete?()
            return
        }

        let snippetCancel = CancellationToken()
        activeSnippetCancellation = snippetCancel
        let customExtractor = snippetExtractorForTesting

        activeSnippetTask = Task(priority: .utility) { [weak self] in
            await SearchContentSnippetExtractor.runProgressiveSnippetExtraction(
                for: entries,
                terms: terms,
                excluding: existingURLs,
                maxEntries: maxEntries,
                initialBatchSize: initialBatchSize,
                batchSize: batchSize,
                maxConcurrency: maxConcurrency,
                isCancelled: { snippetCancel.isCancelled || Task.isCancelled },
                extractor: customExtractor
            ) { batch in
                guard !snippetCancel.isCancelled, !Task.isCancelled else { return }
                onBatch(batch)
            }
            guard !snippetCancel.isCancelled, !Task.isCancelled else { return }
            if let self, self.activeSnippetCancellation === snippetCancel {
                self.activeSnippetCancellation = nil
                self.activeSnippetTask = nil
            }
            onComplete?()
        }
    }
}

/// 异步离主线程通过 Spotlight (`kMDItemUserTags`) 发现本机自定义 Finder 标签，并做去抖合并。
@MainActor
public final class FinderTagCatalogDiscovery {
    private let discoveryQueue: OperationQueue
    nonisolated(unsafe) private var activeQuery: NSMetadataQuery?
    nonisolated(unsafe) private var activeObserver: (any NSObjectProtocol)?
    nonisolated(unsafe) private var debounceWork: DispatchWorkItem?
    private var activeToken = UUID()

    public init() {
        let queue = OperationQueue()
        queue.name = "com.gotoo.tag-catalog-discovery"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 1
        self.discoveryQueue = queue
    }

    deinit {
        debounceWork?.cancel()
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
        if let activeQuery {
            nonisolated(unsafe) let queryToStop = activeQuery
            let queue = discoveryQueue
            queue.addOperation {
                queryToStop.stop()
            }
        }
    }

    public func stop() {
        debounceWork?.cancel()
        debounceWork = nil
        activeToken = UUID()
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
            self.activeObserver = nil
        }
        if let activeQuery {
            self.activeQuery = nil
            nonisolated(unsafe) let queryToStop = activeQuery
            discoveryQueue.addOperation {
                queryToStop.stop()
            }
        }
    }

    public func scheduleDiscovery(
        debounceInterval: TimeInterval = 1.0,
        onComplete: @escaping @MainActor ([String]) -> Void
    ) {
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.startDiscovery(onComplete: onComplete)
            }
        }
        debounceWork = work
        if debounceInterval <= 0 {
            startDiscovery(onComplete: onComplete)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + debounceInterval, execute: work)
        }
    }

    private func startDiscovery(onComplete: @escaping @MainActor ([String]) -> Void) {
        stop()
        let token = UUID()
        activeToken = token

        let mq = NSMetadataQuery()
        mq.operationQueue = discoveryQueue
        mq.searchScopes = [NSMetadataQueryLocalComputerScope]
        mq.predicate = NSPredicate(format: "kMDItemUserTags LIKE '*'")
        mq.valueListAttributes = ["kMDItemUserTags"]

        activeQuery = mq
        activeObserver = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: mq,
            queue: discoveryQueue
        ) { [weak self] notification in
            guard let query = notification.object as? NSMetadataQuery else { return }
            query.disableUpdates()
            let discovered = Self.extractTagNames(from: query)
            query.stop()
            Task { @MainActor [weak self] in
                guard let self, self.activeToken == token else { return }
                self.stop()
                onComplete(discovered)
            }
        }
        nonisolated(unsafe) let queryToStart = mq
        discoveryQueue.addOperation {
            queryToStart.start()
        }
    }

    nonisolated private static func extractTagNames(from query: NSMetadataQuery, maxFallbackItems: Int = 2000) -> [String] {
        var found: [String] = []
        var seen: Set<String> = []

        if let tuples = query.valueLists["kMDItemUserTags"] {
            for tuple in tuples {
                if let raw = tuple.value as? String, let normalized = FileService.normalizedTagName(raw) {
                    let key = normalized.lowercased()
                    if seen.insert(key).inserted {
                        found.append(normalized)
                    }
                }
            }
        }

        if found.isEmpty {
            let count = min(query.resultCount, maxFallbackItems)
            for idx in 0..<count {
                guard let item = query.result(at: idx) as? NSMetadataItem else { continue }
                if let tags = item.value(forAttribute: "kMDItemUserTags") as? [String] {
                    for raw in tags {
                        guard let normalized = FileService.normalizedTagName(raw) else { continue }
                        let key = normalized.lowercased()
                        if seen.insert(key).inserted {
                            found.append(normalized)
                        }
                    }
                }
            }
        }

        return found
    }
}
