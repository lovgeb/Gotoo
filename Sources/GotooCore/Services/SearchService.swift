import Foundation

/// 语义与结构化搜索语法解析与匹配器。
/// 支持：空格(AND)、OR / |、-排除、"短语"、/正则/、ext:、kind:、size:>5MB/<10KB、modified:today|7d|30d、tag:名称。
public struct SearchQuery: Sendable {

    public enum Term: Sendable {
        case text(String, negated: Bool)
        case regex(String, negated: Bool)
        case ext(String, negated: Bool)
        case kind(KindFilter, negated: Bool)
        case size(op: SizeOp, bytes: Int64, negated: Bool)
        case modifiedWithinDays(Int, negated: Bool)
        case tag(String, negated: Bool)
    }

    public enum KindFilter: String, Sendable {
        case folder, image, video, audio, document, code, archive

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

    public enum SizeOp: Sendable {
        case greaterThan
        case lessThan
    }

    /// 顶层是 OR 组，每组内部是 AND 条件。
    public let orGroups: [[Term]]
    public let rawQuery: String
    private let compiledRegexes: [String: NSRegularExpression]

    public init(rawQuery: String) {
        self.rawQuery = rawQuery
        let parsed = Self.parse(rawQuery)
        self.orGroups = parsed
        var regexMap: [String: NSRegularExpression] = [:]
        for group in parsed {
            for term in group {
                if case .regex(let pattern, _) = term, regexMap[pattern] == nil,
                   let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                    regexMap[pattern] = re
                }
            }
        }
        self.compiledRegexes = regexMap
    }

    public var isEmpty: Bool {
        orGroups.isEmpty || orGroups.allSatisfy(\.isEmpty)
    }

    public func matches(_ entry: FileEntry, now: Date = Date()) -> Bool {
        guard !isEmpty else { return true }
        return orGroups.contains { andTerms in
            !andTerms.isEmpty && andTerms.allSatisfy { matchesTerm($0, entry: entry, now: now) }
        }
    }

    private func matchesTerm(_ term: Term, entry: FileEntry, now: Date) -> Bool {
        switch term {
        case .text(let needle, let neg):
            let hit = entry.name.localizedCaseInsensitiveContains(needle)
                || entry.localizedKind.localizedCaseInsensitiveContains(needle)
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
            let hit = matchesKind(kind, entry: entry)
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
            let hit = entry.tagNames.contains { $0.localizedCaseInsensitiveContains(t) }
            return neg ? !hit : hit
        }
    }

    private func matchesKind(_ kind: KindFilter, entry: FileEntry) -> Bool {
        let ext = entry.fileExtension
        switch kind {
        case .folder: return entry.isDirectory
        case .image: return entry.isImage
        case .video: return ["mov", "mp4", "m4v", "avi", "mkv", "webm"].contains(ext)
        case .audio: return ["mp3", "m4a", "aac", "wav", "flac", "ogg", "aiff"].contains(ext)
        case .document: return ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "rtf", "txt", "md", "csv"].contains(ext)
        case .code: return ["swift", "py", "js", "ts", "tsx", "jsx", "json", "yaml", "yml", "xml", "html", "css", "c", "cpp", "h", "hpp", "rs", "go", "java", "kt", "sh", "zsh"].contains(ext)
        case .archive: return entry.isArchive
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

// MARK: - 异步目录搜索 & Spotlight (NSMetadataQuery)

public enum SearchService {

    /// Cancellable recursive folder search supporting full SearchQuery syntax.
    public static func searchDirectory(
        at root: URL,
        query: SearchQuery,
        showHidden: Bool,
        maxDepth: Int = 5,
        limit: Int = 400,
        isCancelled: @Sendable @escaping () -> Bool
    ) -> [FileEntry] {
        struct DirIdentity: Hashable {
            let dev: dev_t
            let ino: ino_t
        }

        func dirIdentity(for url: URL) -> DirIdentity? {
            var st = stat()
            guard stat(url.path, &st) == 0 else { return nil }
            return DirIdentity(dev: st.st_dev, ino: st.st_ino)
        }

        let fm = FileManager.default
        var results: [FileEntry] = []
        let keys = Set(FileService.standardResourceKeys)
        let searchNow = Date()
        var visitedDirs = Set<DirIdentity>()
        if let rootID = dirIdentity(for: root) {
            visitedDirs.insert(rootID)
        }

        func walk(_ dir: URL, depth: Int) {
            if isCancelled() || results.count >= limit { return }
            let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
            guard let children = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: FileService.standardResourceKeys,
                options: options
            ) else { return }

            var subdirs: [URL] = []
            for item in children {
                if isCancelled() || results.count >= limit { return }
                let entry = FileService.makeEntry(for: item, keys: keys)
                if query.matches(entry, now: searchNow) {
                    results.append(entry)
                }
                if entry.isDirectory && !entry.isPackage && !entry.isSymlink && depth < maxDepth {
                    if let id = dirIdentity(for: item) {
                        if visitedDirs.insert(id).inserted {
                            subdirs.append(item)
                        }
                    } else {
                        subdirs.append(item)
                    }
                }
            }
            for sub in subdirs {
                if isCancelled() || results.count >= limit { return }
                walk(sub, depth: depth + 1)
            }
        }

        walk(root, depth: 0)
        return results
    }
}

/// Spotlight (NSMetadataQuery) 搜索会话，支持全盘 / 当前目录 / Finder 标签检索。
@MainActor
public final class SpotlightSearchSession {

    nonisolated(unsafe) private var metadataQuery: NSMetadataQuery?
    nonisolated(unsafe) private var observer: (any NSObjectProtocol)?
    private var activeToken = UUID()

    public init() {}

    deinit {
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
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        metadataQuery?.stop()
        metadataQuery = nil
    }

    public func search(
        queryText: String,
        scopeURL: URL?,
        tagFilter: String? = nil,
        limit: Int = 300,
        onComplete: @escaping @MainActor ([FileEntry]) -> Void
    ) {
        stop()
        let token = UUID()
        activeToken = token

        let mq = NSMetadataQuery()
        if let scopeURL {
            mq.searchScopes = [scopeURL]
        } else {
            mq.searchScopes = [NSMetadataQueryLocalComputerScope]
        }

        if let tagFilter, !tagFilter.isEmpty {
            mq.predicate = NSPredicate(format: "kMDItemUserTags ==[cd] %@", tagFilter)
        } else {
            let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
            mq.predicate = NSPredicate(format: "kMDItemFSName CONTAINS[cd] %@", trimmed)
        }
        mq.sortDescriptors = [NSSortDescriptor(key: kMDItemFSContentChangeDate as String, ascending: false)]

        observer = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: mq,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeToken == token, let active = self.metadataQuery else { return }
                active.disableUpdates()
                let count = min(limit, active.resultCount)
                var paths: [String] = []
                paths.reserveCapacity(count)
                for idx in 0..<count {
                    if let item = active.result(at: idx) as? NSMetadataItem,
                       let path = item.value(forAttribute: kMDItemPath as String) as? String {
                        paths.append(path)
                    }
                }
                self.stop()
                let capturedPaths = paths
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let keys = Set(FileService.standardResourceKeys)
                    let entries = capturedPaths.map { FileService.makeEntry(for: URL(fileURLWithPath: $0), keys: keys) }
                    DispatchQueue.main.async {
                        onComplete(entries)
                        _ = self
                    }
                }
            }
        }

        metadataQuery = mq
        mq.start()
    }
}
