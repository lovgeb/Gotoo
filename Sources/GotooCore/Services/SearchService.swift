import Foundation

/// 语义与结构化搜索语法解析与匹配器。
/// 支持：空格(AND)、OR / |、-排除、"短语"、/正则/、ext:、kind:、size:>5MB/<10KB、modified:today|7d|30d、tag:名称。
public struct SearchQuery: Sendable {

    public enum Term: Equatable, Hashable, Sendable {
        case text(String, negated: Bool)
        case regex(String, negated: Bool)
        case ext(String, negated: Bool)
        case kind(KindFilter, negated: Bool)
        case size(op: SizeOp, bytes: Int64, negated: Bool)
        case modifiedWithinDays(Int, negated: Bool)
        case tag(String, negated: Bool)
    }

    public enum KindFilter: String, CaseIterable, Equatable, Hashable, Sendable {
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

    public enum SizeOp: Equatable, Hashable, Sendable {
        case greaterThan
        case lessThan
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

    /// 顶层是 OR 组，每组内部是 AND 条件。
    public let orGroups: [[Term]]
    public let rawQuery: String
    /// Minimal `URLResourceKey` set required for directory traversal and matching this query.
    public let requiredResourceKeys: [URLResourceKey]
    private let evaluationGroups: [[Term]]
    private let compiledRegexes: [String: NSRegularExpression]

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
        self.orGroups = parsed
        self.evaluationGroups = parsed.map { group in
            group.sorted { Self.evaluationCost(of: $0) < Self.evaluationCost(of: $1) }
        }
        self.requiredResourceKeys = Self.computeRequiredResourceKeys(for: parsed)
        var regexMap: [String: NSRegularExpression] = [:]
        for group in parsed {
            for term in group {
                if case .regex(let pattern, _) = term, regexMap[pattern] == nil,
                    let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
                {
                    regexMap[pattern] = re
                }
            }
        }
        self.compiledRegexes = regexMap
    }

    private static func evaluationCost(of term: Term) -> Int {
        switch term {
        case .ext, .kind:
            return 0
        case .regex:
            return 1
        case .size, .modifiedWithinDays:
            return 2
        case .text:
            return 3
        case .tag:
            return 4
        }
    }

    private static func computeRequiredResourceKeys(for groups: [[Term]]) -> [URLResourceKey] {
        guard !groups.isEmpty && !groups.allSatisfy(\.isEmpty) else {
            return FileService.standardResourceKeys
        }

        var keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        var needsLocalizedKind = false
        var needsSize = false
        var needsModificationDate = false
        var needsTags = false

        for group in groups {
            for term in group {
                switch term {
                case .text:
                    needsLocalizedKind = true
                case .size:
                    needsSize = true
                case .modifiedWithinDays:
                    needsModificationDate = true
                case .tag:
                    needsTags = true
                case .regex, .ext, .kind:
                    break
                }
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
        if needsTags {
            keys.append(.tagNamesKey)
        }
        return keys
    }

    public var isEmpty: Bool {
        orGroups.isEmpty || orGroups.allSatisfy(\.isEmpty)
    }

    public func matches(_ entry: FileEntry, now: Date = Date()) -> Bool {
        matches(entry, supplementaryText: nil, now: now)
    }

    public func matches(_ entry: FileEntry, supplementaryText: String?, now: Date = Date()) -> Bool {
        guard !isEmpty else { return true }
        return evaluationGroups.contains { andTerms in
            !andTerms.isEmpty && andTerms.allSatisfy { matchesTerm($0, entry: entry, supplementaryText: supplementaryText, now: now) }
        }
    }

    internal func matches(_ candidate: Candidate, supplementaryText: String? = nil, now: Date = Date()) -> Bool {
        guard !isEmpty else { return true }
        return evaluationGroups.contains { andTerms in
            !andTerms.isEmpty && andTerms.allSatisfy { matchesTerm($0, candidate: candidate, supplementaryText: supplementaryText, now: now) }
        }
    }

    private func matchesTerm(_ term: Term, entry: FileEntry, supplementaryText: String?, now: Date) -> Bool {
        switch term {
        case .text(let needle, let neg):
            let hit =
                entry.name.localizedCaseInsensitiveContains(needle)
                || entry.localizedKind.localizedCaseInsensitiveContains(needle)
                || (supplementaryText?.localizedCaseInsensitiveContains(needle) ?? false)
            return neg ? !hit : hit

        case .regex(let pattern, let neg):
            guard let re = compiledRegexes[pattern] else {
                return false
            }
            let range = NSRange(entry.name.startIndex..<entry.name.endIndex, in: entry.name)
            let hit = re.firstMatch(in: entry.name, range: range) != nil
            return neg ? !hit : hit

        case .ext(let ext, let neg):
            let hit = entry.fileExtension == ext
            return neg ? !hit : hit

        case .kind(let kind, let neg):
            let hit = matchesKind(kind, isDirectory: entry.isDirectory, fileExtension: entry.fileExtension, isImage: entry.isImage, isArchive: entry.isArchive)
            return neg ? !hit : hit

        case .size(let op, let threshold, let neg):
            guard let sz = entry.fileSize else { return false }
            let hit: Bool
            switch op {
            case .greaterThan: hit = sz > threshold
            case .lessThan: hit = sz < threshold
            }
            return neg ? !hit : hit

        case .modifiedWithinDays(let days, let neg):
            guard let mod = entry.modificationDate else { return false }
            let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now.addingTimeInterval(-Double(days) * 86400)
            let hit = mod >= cutoff
            return neg ? !hit : hit

        case .tag(let t, let neg):
            let hit = Self.matchesTagQuery(entry.tagNames, needle: t)
            return neg ? !hit : hit
        }
    }

    private func matchesTerm(_ term: Term, candidate: Candidate, supplementaryText: String?, now: Date) -> Bool {
        switch term {
        case .text(let needle, let neg):
            let hit =
                candidate.name.localizedCaseInsensitiveContains(needle)
                || candidate.localizedKind.localizedCaseInsensitiveContains(needle)
                || (supplementaryText?.localizedCaseInsensitiveContains(needle) ?? false)
            return neg ? !hit : hit

        case .regex(let pattern, let neg):
            guard let re = compiledRegexes[pattern] else {
                return false
            }
            let range = NSRange(candidate.name.startIndex..<candidate.name.endIndex, in: candidate.name)
            let hit = re.firstMatch(in: candidate.name, range: range) != nil
            return neg ? !hit : hit

        case .ext(let ext, let neg):
            let hit = candidate.fileExtension == ext
            return neg ? !hit : hit

        case .kind(let kind, let neg):
            let hit = matchesKind(
                kind, isDirectory: candidate.isDirectory, fileExtension: candidate.fileExtension, isImage: candidate.isImage, isArchive: candidate.isArchive)
            return neg ? !hit : hit

        case .size(let op, let threshold, let neg):
            guard let sz = candidate.fileSize else { return false }
            let hit: Bool
            switch op {
            case .greaterThan: hit = sz > threshold
            case .lessThan: hit = sz < threshold
            }
            return neg ? !hit : hit

        case .modifiedWithinDays(let days, let neg):
            guard let mod = candidate.modificationDate else { return false }
            let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now.addingTimeInterval(-Double(days) * 86400)
            let hit = mod >= cutoff
            return neg ? !hit : hit

        case .tag(let t, let neg):
            let hit = Self.matchesTagQuery(candidate.tagNames, needle: t)
            return neg ? !hit : hit
        }
    }

    private static func matchesTagQuery(_ tagNames: [String], needle: String) -> Bool {
        if let aliases = FileService.standardTagAliases(for: needle) {
            return tagNames.contains { tag in
                aliases.contains { tag.caseInsensitiveCompare($0) == .orderedSame }
            }
        }
        return tagNames.contains { $0.localizedCaseInsensitiveContains(needle) }
    }

    private func matchesKind(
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

    private static func tokenize(_ input: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuote = false
        var inRegex = false
        for ch in input {
            if ch == "\"" && !inRegex {
                inQuote.toggle()
                if !inQuote && !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else if ch == "/" && !inQuote && (current.isEmpty || current == "-" || inRegex) {
                if inRegex {
                    current.append(ch)
                    tokens.append(current)
                    current = ""
                    inRegex = false
                } else {
                    inRegex = true
                    current.append(ch)
                }
            } else if ch.isWhitespace && !inQuote && !inRegex {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func parse(_ input: String) -> [[Term]] {
        let tokens = tokenize(input.trimmingCharacters(in: .whitespacesAndNewlines))
        var groups: [[Term]] = [[]]
        for tok in tokens {
            if tok.uppercased() == "AND" { continue }
            if tok.uppercased() == "OR" || tok == "|" {
                if !groups[groups.count - 1].isEmpty {
                    groups.append([])
                }
                continue
            }
            if let term = parseToken(tok) {
                groups[groups.count - 1].append(term)
            }
        }
        return groups.filter { !$0.isEmpty }
    }

    private static func parseToken(_ raw: String) -> Term? {
        var tok = raw
        var negated = false
        if tok.hasPrefix("-") && tok.count > 1 {
            negated = true
            tok.removeFirst()
        }

        if tok.hasPrefix("/") && tok.hasSuffix("/") && tok.count >= 3 {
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
            default:
                break
            }
        }

        return .text(tok, negated: negated)
    }

    private static func parseSizeFilter(_ raw: String) -> (SizeOp, Int64)? {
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
        case .text, .regex:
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
        case .tag(let tag, let negated):
            let prefix = negated ? "排除标签" : "标签"
            return "\(prefix): \(tag)"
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

    public static func serializeTerm(_ term: Term) -> String {
        switch term {
        case .text(let s, let negated):
            let quoted = s.contains(where: \.isWhitespace) ? "\"\(s)\"" : s
            return negated ? "-\(quoted)" : quoted
        case .regex(let pattern, let negated):
            return negated ? "-/\(pattern)/" : "/\(pattern)/"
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
        case .tag(let tag, let negated):
            let escaped = tag.contains(where: \.isWhitespace) ? "\"\(tag)\"" : tag
            return "\(negated ? "-" : "")tag:\(escaped)"
        }
    }

    public func serializedQueryString() -> String {
        let groupStrings = orGroups.compactMap { group -> String? in
            let parts = group.map(Self.serializeTerm)
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
        return groupStrings.joined(separator: " OR ")
    }

    /// Extracts the plain query string to send to cloud drive search APIs (Google Drive / 123Pan).
    /// Prefers positive plain-text terms; falls back to the first positive extension filter (e.g. `.pdf`)
    /// when no positive text terms are present, or returns an empty string if only non-text predicates exist.
    public var cloudSearchQuery: String {
        var positiveTexts: [String] = []
        var positiveExtensions: [String] = []
        for group in orGroups {
            for term in group {
                switch term {
                case .text(let value, negated: false):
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
        var orSubpredicates: [NSPredicate] = []
        for group in orGroups {
            var andSubpredicates: [NSPredicate] = []
            for term in group {
                if let pred = Self.spotlightPredicate(for: term, matchContent: matchContent, now: now) {
                    andSubpredicates.append(pred)
                }
            }
            if andSubpredicates.count == 1 {
                orSubpredicates.append(andSubpredicates[0])
            } else if andSubpredicates.count > 1 {
                orSubpredicates.append(NSCompoundPredicate(andPredicateWithSubpredicates: andSubpredicates))
            }
        }
        if orSubpredicates.isEmpty { return nil }
        if orSubpredicates.count == 1 { return orSubpredicates[0] }
        return NSCompoundPredicate(orPredicateWithSubpredicates: orSubpredicates)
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
            let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now) ?? now.addingTimeInterval(-Double(days) * 86400)
            base = NSPredicate(format: "%K >= %@", kMDItemFSContentChangeDate as String, cutoff as NSDate)

        case .tag(let tag, let neg):
            negated = neg
            base = SpotlightSearchSession.tagSearchPredicate(for: tag)
        }

        return negated ? NSCompoundPredicate(notPredicateWithSubpredicate: base) : base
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

public final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    public func cancel() {
        lock.withLock { cancelled = true }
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
                matched = query.matches(candidate, supplementaryText: entry.path, now: now)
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
        var results: [FileEntry] = []
        let prefetchKeys = query.requiredResourceKeys
        let prefetchKeySet = Set(prefetchKeys)
        let standardKeySet = Set(FileService.standardResourceKeys)
        let isQueryEmpty = query.isEmpty
        let searchNow = Date()
        var visitedItemCount = 0
        var hydratedEntryCount = 0
        var reachedLimit = false
        var reachedDepthLimit = false
        var visitedDirs = Set<DirIdentity>()
        if let rootID = rootDirIdentity(for: root) {
            visitedDirs.insert(rootID)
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
                    results.append(entry)
                    isDirectory = entry.isDirectory
                    isPackage = entry.isPackage
                    isKnownSymlink = entry.isSymlink
                } else {
                    let values = try? item.resourceValues(forKeys: prefetchKeySet)
                    let candidate = SearchQuery.Candidate(url: item, resourceValues: values)
                    if query.matches(candidate, now: searchNow) {
                        results.append(FileService.makeEntry(for: item, keys: standardKeySet))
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

        walk(root, depth: 0)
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

    public static func defaultRemoteDirectoryLister(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String?,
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

    /// Returns protocol-aware bounded worker limits for concurrent remote directory traversal.
    public static func defaultRemoteSearchConcurrency(for kind: ServerProtocolKind) -> Int {
        switch kind {
        case .webdav:
            return 4
        case .sftp:
            return 3
        case .ftp:
            return 2
        case .ssh, .smb:
            return 1
        }
    }

    private struct RemoteListingTaskResult: Sendable {
        let dirPath: String
        let depth: Int
        let listing: Result<[FileEntry], FileOpError>
    }

    /// 可取消的远程 SFTP / WebDAV 递归目录搜索，完整支持 `SearchQuery` 结构化语法。
    public static func searchRemoteDirectory(
        config: ServerConnectionConfig,
        rootPath: String,
        query: SearchQuery,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxDepth: Int = 4,
        limit: Int = 300,
        maxConcurrency: Int? = nil,
        isCancelled: @Sendable @escaping () -> Bool,
        listDirectory: @escaping RemoteDirectoryLister = defaultRemoteDirectoryLister
    ) async -> Result<[FileEntry], FileOpError> {
        let res = await searchRemoteDirectoryPage(
            config: config,
            rootPath: rootPath,
            query: query,
            password: password,
            tailscaleRoute: tailscaleRoute,
            maxDepth: maxDepth,
            limit: limit,
            maxConcurrency: maxConcurrency,
            isCancelled: isCancelled,
            listDirectory: listDirectory
        )
        return res.map(\.entries)
    }

    /// 可取消的远程 SFTP / WebDAV 递归目录搜索，返回包含截断元数据的 `SearchResultPage`。
    public static func searchRemoteDirectoryPage(
        config: ServerConnectionConfig,
        rootPath: String,
        query: SearchQuery,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxDepth: Int = 4,
        limit: Int = 300,
        maxConcurrency: Int? = nil,
        isCancelled: @Sendable @escaping () -> Bool,
        listDirectory: @escaping RemoteDirectoryLister = defaultRemoteDirectoryLister
    ) async -> Result<SearchResultPage, FileOpError> {
        let normalizedRoot = normalizeRemotePath(rootPath)
        let workerLimit = max(1, maxConcurrency ?? defaultRemoteSearchConcurrency(for: config.kind))
        var results: [FileEntry] = []
        var visitedPaths = Set<String>([normalizedRoot])
        var queue: [(path: String, depth: Int)] = []
        var headIndex = 0
        let searchNow = Date()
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
                if query.matches(entry, now: searchNow) {
                    results.append(entry)
                }
                if entry.isDirectory && !entry.isPackage {
                    let childPath = remotePathForEntry(entry, parentPath: dirPath)
                    if depth < maxDepth {
                        if visitedPaths.insert(childPath).inserted {
                            queue.append((childPath, depth + 1))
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
        let rootListing = await listDirectory(config, normalizedRoot, password, tailscaleRoute)
        if !isCancelled() && !Task.isCancelled {
            switch rootListing {
            case .failure(let err):
                return .failure(err)
            case .success(let entries):
                succeededAtLeastOnce = true
                processEntries(entries, dirPath: normalizedRoot, depth: 0)
            }
        }

        if !reachedLimit && headIndex < queue.count && !isCancelled() && !Task.isCancelled {
            if results.count >= limit {
                reachedLimit = true
            } else {
                await withTaskGroup(of: RemoteListingTaskResult.self) { group in
                    var inFlight = 0

                    while true {
                        while inFlight < workerLimit,
                            headIndex < queue.count,
                            !reachedLimit,
                            results.count < limit,
                            !isCancelled(),
                            !Task.isCancelled
                        {
                            let next = queue[headIndex]
                            headIndex += 1
                            if headIndex >= 256 && headIndex * 2 >= queue.count {
                                queue.removeFirst(headIndex)
                                headIndex = 0
                            }
                            inFlight += 1
                            group.addTask {
                                if isCancelled() || Task.isCancelled {
                                    return RemoteListingTaskResult(
                                        dirPath: next.path,
                                        depth: next.depth,
                                        listing: .success([])
                                    )
                                }
                                let listing = await listDirectory(config, next.path, password, tailscaleRoute)
                                return RemoteListingTaskResult(
                                    dirPath: next.path,
                                    depth: next.depth,
                                    listing: listing
                                )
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

                        switch taskResult.listing {
                        case .failure(let err):
                            if firstError == nil {
                                firstError = err
                            }
                        case .success(let entries):
                            succeededAtLeastOnce = true
                            processEntries(entries, dirPath: taskResult.dirPath, depth: taskResult.depth)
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
                            if headIndex < queue.count || inFlight > 0 {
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
            reachedDepthLimit: reachedDepthLimit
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
    private var activeToken = UUID()

    public init() {}

    deinit {
        activeHydrationCancellation?.cancel()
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

    public func stop() {
        activeToken = UUID()
        activeHydrationCancellation?.cancel()
        activeHydrationCancellation = nil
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
                let hydrationCancel = CancellationToken()
                self.activeHydrationCancellation = hydrationCancel
                let capturedPaths = paths
                let snippetTerms: [String] =
                    matchContent
                    ? SearchContentSnippetExtractor.positiveTextTerms(from: searchQuery ?? SearchQuery(rawQuery: queryText))
                    : []
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    if hydrationCancel.isCancelled { return }
                    let keys = Set(FileService.standardResourceKeys)
                    var entries: [FileEntry] = []
                    entries.reserveCapacity(capturedPaths.count)
                    for path in capturedPaths {
                        if hydrationCancel.isCancelled { return }
                        entries.append(FileService.makeEntry(for: URL(fileURLWithPath: path), keys: keys))
                    }
                    let snippets: [URL: SearchContentSnippet]
                    if !snippetTerms.isEmpty && !hydrationCancel.isCancelled {
                        snippets = SearchContentSnippetExtractor.extractSnippets(
                            for: entries,
                            terms: snippetTerms,
                            maxEntries: SearchContentSnippetExtractor.defaultBatchLimit,
                            isCancelled: { hydrationCancel.isCancelled }
                        )
                    } else {
                        snippets = [:]
                    }
                    if hydrationCancel.isCancelled { return }
                    let page = SearchResultPage(
                        entries: entries,
                        isTruncated: reachedLimit,
                        totalAvailableCount: totalCount,
                        reachedLimit: reachedLimit,
                        reachedDepthLimit: false,
                        contentSnippets: snippets
                    )
                    DispatchQueue.main.async {
                        guard !hydrationCancel.isCancelled else { return }
                        onComplete(page)
                        _ = self
                    }
                }
            }
        }

        metadataQuery = mq
        mq.start()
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
