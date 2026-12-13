import Foundation

/// 隐私、路径边界与 Reach Test 硬护栏：
/// 1. 永远屏蔽系统关键凭证目录（.ssh、.gnupg、钥匙串、.env*、*.pem 等）与 .gotooignore；
/// 2. 确保任何 AI / MCP 建议不会触碰敏感文件，也不会越权生成冲突未标明的破坏性路径。
public enum PrivacyGuard {

    public static let builtinExcludedDirectories: Set<String> = [
        ".git", ".svn", ".hg", "node_modules", ".build", "deriveddata",
        ".trash", "caches", "__pycache__", ".venv", "venv", ".next", "dist"
    ]

    public static let sensitiveDirectoryNames: Set<String> = [
        ".ssh", ".gnupg", ".aws", ".kube", ".docker", "keychains",
        "launchagents", "launchdaemons", "startupitems", "application scripts"
    ]

    public static let sensitiveExtensions: Set<String> = [
        "pem", "p12", "pfx", "key", "kdbx", "mobileprovision", "keystore", "jks"
    ]

    public static let sensitiveFileNames: Set<String> = [
        ".env", ".env.local", ".env.production", ".env.development",
        ".netrc", ".npmrc", ".pypirc", "id_rsa", "id_ed25519", "id_ecdsa",
        "credentials.json", "secrets.json", "secrets.yml", "secrets.yaml",
        ".zshrc", ".zshenv", ".zprofile", ".zlogin",
        ".bashrc", ".bash_profile", ".bash_login", ".profile", ".gitconfig"
    ]

    public static var protectedSupportDirectoryURLs: [URL] {
        var urls: [URL] = []
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            urls.append(appSupport.appendingPathComponent("Gotoo", isDirectory: true))
        }
        urls.append(
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Gotoo", isDirectory: true)
        )
        return urls
    }

    private static func isPath(_ candidateLower: String, withinDirectory rootLower: String) -> Bool {
        let prefix = rootLower.hasSuffix("/") ? rootLower : rootLower + "/"
        return candidateLower == rootLower || candidateLower.hasPrefix(prefix)
    }

    private static func isProtectedSupportPath(_ url: URL) -> Bool {
        let candidateLower = url.path.lowercased()
        for dir in protectedSupportDirectoryURLs {
            let stdDir = dir.standardizedFileURL.path.lowercased()
            let resDir = dir.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
            if isPath(candidateLower, withinDirectory: stdDir) || isPath(candidateLower, withinDirectory: resDir) {
                return true
            }
        }
        return false
    }

    public static func allowedRootURLs(from settings: AISettings) -> [URL] {
        settings.indexedRoots
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
    }

    public static func enforcedAllowedRoots(for plan: AIActionPlan, settings: AISettings) -> [URL]? {
        if case .mcpAgent = plan.origin {
            return allowedRootURLs(from: settings)
        }
        return nil
    }

    public static func isWithinAllowedRoots(_ url: URL, allowedRoots: [URL]) -> Bool {
        guard url.isFileURL else { return false }
        let normalizedRoots: [(std: String, res: String)] = allowedRoots.compactMap { root in
            guard root.isFileURL else { return nil }
            let std = root.standardizedFileURL.path.lowercased()
            let res = root.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
            guard !std.isEmpty, !res.isEmpty else { return nil }
            return (std: std, res: res)
        }
        guard !normalizedRoots.isEmpty else { return false }

        let stdPath = url.standardizedFileURL.path.lowercased()
        let resPath = url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()

        let stdAllowed = normalizedRoots.contains { root in
            isPath(stdPath, withinDirectory: root.std) || isPath(stdPath, withinDirectory: root.res)
        }
        let resAllowed = normalizedRoots.contains { root in
            isPath(resPath, withinDirectory: root.res)
        }
        return stdAllowed && resAllowed
    }

    public static func hasSameParentDirectory(_ sourceURL: URL, _ destinationURL: URL) -> Bool {
        let stdSrcParent = sourceURL.standardizedFileURL.deletingLastPathComponent()
        let stdDstParent = destinationURL.standardizedFileURL.deletingLastPathComponent()
        let stdSame = stdSrcParent.path.lowercased() == stdDstParent.path.lowercased()
        let resSame = stdSrcParent.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
            == stdDstParent.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        return stdSame && resSame
    }

    public static func isSensitive(url: URL, customPatterns: [String] = [], ignorePatterns: [String] = []) -> Bool {
        guard url.isFileURL else { return false }
        let std = url.standardizedFileURL
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        let urlsToCheck = (std.path == resolved.path) ? [std] : [std, resolved]
        let allPatterns = (customPatterns + ignorePatterns)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }

        for candidate in urlsToCheck {
            if isProtectedSupportPath(candidate) { return true }
            let components = candidate.pathComponents
            for comp in components {
                let compLower = comp.lowercased()
                if sensitiveDirectoryNames.contains(compLower) { return true }
                if compLower.hasPrefix(".env") { return true }
            }

            let name = candidate.lastPathComponent
            let lower = name.lowercased()
            let ext = candidate.pathExtension.lowercased()

            if sensitiveFileNames.contains(lower) { return true }
            if sensitiveExtensions.contains(ext) { return true }
            if lower.contains("secret") || lower.contains("private_key") || lower.contains("api_key") {
                return true
            }

            let compLowers = components.map { $0.lowercased() }
            for pattern in allPatterns {
                if matchesPattern(candidate, name: name, pathComponents: compLowers, pattern: pattern) {
                    return true
                }
            }
        }
        return false
    }

    public static func loadGotooIgnore(around directory: URL) -> [String] {
        var patterns: [String] = []
        var cursor = directory.standardizedFileURL
        for _ in 0..<32 {
            let ignoreFile = cursor.appendingPathComponent(".gotooignore")
            if let content = try? String(contentsOf: ignoreFile, encoding: .utf8) {
                let lines = content.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && !$0.hasPrefix("#") }
                patterns.append(contentsOf: lines)
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        return patterns
    }

    public static func shouldSkipDirectory(_ url: URL) -> Bool {
        guard url.isFileURL else { return true }
        let std = url.standardizedFileURL
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        for candidate in (std.path == resolved.path ? [std] : [std, resolved]) {
            if isProtectedSupportPath(candidate) { return true }
            let lower = candidate.lastPathComponent.lowercased()
            if builtinExcludedDirectories.contains(lower) || sensitiveDirectoryNames.contains(lower) {
                return true
            }
            if lower.hasSuffix(".app") || lower.hasSuffix(".framework") || lower.hasSuffix(".bundle") {
                return true
            }
        }
        return false
    }

    public static func shouldIndex(url: URL, settings: AISettings) -> Bool {
        guard url.isFileURL else { return false }
        let std = url.standardizedFileURL
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        if shouldSkipDirectory(std) { return false }
        let ignore = loadGotooIgnore(around: std.deletingLastPathComponent())
            + (resolved.path != std.path ? loadGotooIgnore(around: resolved.deletingLastPathComponent()) : [])
        if isSensitive(url: std, customPatterns: settings.customIgnorePatterns, ignorePatterns: ignore) {
            return false
        }
        let roots = settings.indexedRoots.map {
            URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        }
        guard !roots.isEmpty else { return true }
        let resolvedLower = resolved.path.lowercased()
        let stdLower = std.path.lowercased()
        let matchesRoot: (String) -> Bool = { pathLower in
            roots.contains { root in
                pathLower == root || pathLower.hasPrefix(root.hasSuffix("/") ? root : root + "/")
            }
        }
        return matchesRoot(resolvedLower) && matchesRoot(stdLower)
    }

    public static func canSendToCloud(urls: [URL], settings: AISettings) -> Bool {
        guard settings.privacyMode == .hybridOptIn else { return false }
        for u in urls {
            guard u.isFileURL else { continue }
            let std = u.standardizedFileURL
            let resolved = u.resolvingSymlinksInPath().standardizedFileURL
            let ignore = loadGotooIgnore(around: std.deletingLastPathComponent())
                + (resolved.path != std.path ? loadGotooIgnore(around: resolved.deletingLastPathComponent()) : [])
            if isSensitive(url: std, customPatterns: settings.customIgnorePatterns, ignorePatterns: ignore) {
                return false
            }
        }
        return true
    }

    /// 校验与净化外部/LLM 产出的计划：
    /// - 剔除涉及敏感凭证路径的任何操作
    /// - 强制校验允许的根目录边界与同目录重命名约束
    /// - 标记目标路径已存在的冲突项并默认取消自动勾选冲突项
    public static func validatePlan(
        _ plan: AIActionPlan,
        settings: AISettings = AISettings(),
        allowedRoot: URL? = nil
    ) -> AIActionPlan {
        validatePlan(
            plan,
            settings: settings,
            allowedRoots: allowedRoot.map { [$0] }
        )
    }

    public static func validatePlan(
        _ plan: AIActionPlan,
        settings: AISettings = AISettings(),
        allowedRoots: [URL]?
    ) -> AIActionPlan {
        let fm = FileManager.default
        var validated = plan
        var reservedDestinations = Set<String>()
        var plannedCreatedDirs = Set<String>()
        var cleanOps: [AIFileOperation] = []

        func isWithinAllowedRoot(_ url: URL) -> Bool {
            guard let roots = allowedRoots else { return true }
            return isWithinAllowedRoots(url, allowedRoots: roots)
        }

        for var op in plan.operations {
            // 校验必需路径字段
            switch op.kind {
            case .createDirectory:
                guard op.destinationURL != nil else { continue }
            case .move, .rename:
                guard op.sourceURL != nil, op.destinationURL != nil else { continue }
            case .moveToTrash, .updateFinderTags, .updateFinderComment:
                guard op.sourceURL != nil else { continue }
            }

            if op.kind == .rename, let src = op.sourceURL, let dst = op.destinationURL {
                guard hasSameParentDirectory(src, dst) else { continue }
            }

            if let src = op.sourceURL {
                guard src.isFileURL else { continue }
                let stdSrc = src.standardizedFileURL
                let resSrc = src.resolvingSymlinksInPath().standardizedFileURL
                let ignore = loadGotooIgnore(around: stdSrc.deletingLastPathComponent())
                    + (resSrc.path != stdSrc.path ? loadGotooIgnore(around: resSrc.deletingLastPathComponent()) : [])
                if isSensitive(url: src, customPatterns: settings.customIgnorePatterns, ignorePatterns: ignore) {
                    continue
                }
                if !isWithinAllowedRoot(src) {
                    continue
                }
                let srcLower = stdSrc.path.lowercased()
                let isPlannedNewDir = (op.kind == .updateFinderTags || op.kind == .updateFinderComment) && plannedCreatedDirs.contains(srcLower)
                if op.kind != .createDirectory && !isPlannedNewDir && !fm.fileExists(atPath: src.path) {
                    continue
                }
            }
            if let dst = op.destinationURL {
                guard dst.isFileURL else { continue }
                let stdDstURL = dst.standardizedFileURL
                let resDstURL = dst.resolvingSymlinksInPath().standardizedFileURL
                let ignore = loadGotooIgnore(around: stdDstURL.deletingLastPathComponent())
                    + (resDstURL.path != stdDstURL.path ? loadGotooIgnore(around: resDstURL.deletingLastPathComponent()) : [])
                if isSensitive(url: dst, customPatterns: settings.customIgnorePatterns, ignorePatterns: ignore) {
                    continue
                }
                if !isWithinAllowedRoot(dst) {
                    continue
                }
                let stdDst = stdDstURL.path
                let stdDstLower = stdDst.lowercased()
                let srcLower = op.sourceURL?.standardizedFileURL.path.lowercased()
                let alreadyOnDisk = (op.kind != .createDirectory) && fm.fileExists(atPath: stdDst) && (srcLower != stdDstLower)
                let duplicateInPlan = !reservedDestinations.insert(stdDstLower).inserted && (op.kind == .move || op.kind == .rename)
                if alreadyOnDisk || duplicateInPlan {
                    op.hasConflict = true
                    op.isApproved = false
                }
            }
            if op.kind == .createDirectory, let dst = op.destinationURL {
                plannedCreatedDirs.insert(dst.standardizedFileURL.path.lowercased())
            }
            cleanOps.append(op)
        }

        validated.operations = cleanOps
        return validated
    }

    private static func matchesPattern(_ url: URL, name: String, pathComponents: [String], pattern: String) -> Bool {
        let isDirPattern = pattern.hasSuffix("/")
        let cleanPattern = isDirPattern ? String(pattern.dropLast()) : pattern
        guard !cleanPattern.isEmpty else { return false }

        if isDirPattern || !cleanPattern.contains("/") {
            if !isDirPattern && matchesGlob(name, pattern: cleanPattern) {
                return true
            }
            // 目录名/组件匹配（跳过最后一个文件名组件如果带尾随 /）
            let dirComps = isDirPattern ? Array(pathComponents.dropLast()) : Array(pathComponents.dropLast())
            if dirComps.contains(where: { matchesGlob($0, pattern: cleanPattern) }) {
                return true
            }
            if isDirPattern && matchesGlob(name, pattern: cleanPattern) {
                return true
            }
        }

        if cleanPattern.contains("/") {
            let trimmedRel = cleanPattern.hasPrefix("/") ? cleanPattern : "*/" + cleanPattern
            if matchesGlob(url.path, pattern: trimmedRel) || matchesGlob(url.path, pattern: cleanPattern) {
                return true
            }
        }
        return false
    }

    private enum GlobFastPath: Sendable {
        case wildcardAll
        case exact([UInt8])
        case prefix([UInt8])
        case suffix([UInt8])
        case contains([UInt8])
        case general
    }

    private final class GlobBox: @unchecked Sendable {
        let fastPath: GlobFastPath
        private let lock = NSLock()
        private var compiledRegex: NSRegularExpression?
        private var didAttemptCompile = false
        private let pattern: String

        init(pattern: String, fastPath: GlobFastPath) {
            self.pattern = pattern
            self.fastPath = fastPath
            if case .general = fastPath {
                self.compiledRegex = Self.compileRegex(pattern: pattern)
                self.didAttemptCompile = true
            }
        }

        func regex() -> NSRegularExpression? {
            lock.lock()
            defer { lock.unlock() }
            if !didAttemptCompile {
                compiledRegex = Self.compileRegex(pattern: pattern)
                didAttemptCompile = true
            }
            return compiledRegex
        }

        private static func compileRegex(pattern: String) -> NSRegularExpression? {
            var regex = "^"
            regex.reserveCapacity(pattern.count * 2 + 2)
            for ch in pattern {
                switch ch {
                case "*": regex += ".*"
                case "?": regex += "."
                default: regex += NSRegularExpression.escapedPattern(for: String(ch))
                }
            }
            regex += "$"
            return try? NSRegularExpression(pattern: regex, options: [.caseInsensitive])
        }
    }

    private final class GlobCache: @unchecked Sendable {
        static let shared = GlobCache()
        private let lock = NSLock()
        private let maxEntries = 512
        private var entries: [String: GlobBox] = [:]
        private var order: [String] = []

        func entry(for pattern: String) -> GlobBox {
            lock.lock()
            if let existing = entries[pattern] {
                lock.unlock()
                return existing
            }
            lock.unlock()

            let created = GlobBox(pattern: pattern, fastPath: Self.classify(pattern))

            lock.lock()
            if let existing = entries[pattern] {
                lock.unlock()
                return existing
            }
            if entries.count >= maxEntries {
                let evictCount = min(order.count, max(1, maxEntries / 4))
                for i in 0..<evictCount {
                    entries.removeValue(forKey: order[i])
                }
                order.removeFirst(evictCount)
            }
            entries[pattern] = created
            order.append(pattern)
            lock.unlock()
            return created
        }

        private static func asciiLowerBytesIfASCII(_ s: String) -> [UInt8]? {
            var out: [UInt8] = []
            out.reserveCapacity(s.utf8.count)
            for b in s.utf8 {
                if b >= 0x80 { return nil }
                out.append((b >= 65 && b <= 90) ? (b &+ 32) : b)
            }
            return out
        }

        private static func classify(_ pattern: String) -> GlobFastPath {
            if pattern == "*" {
                return .wildcardAll
            }
            if !pattern.contains("*") && !pattern.contains("?") {
                if let bytes = asciiLowerBytesIfASCII(pattern) {
                    return .exact(bytes)
                }
                return .general
            }
            if pattern.hasPrefix("*") && pattern.hasSuffix("*") && pattern.count >= 3 {
                let mid = pattern.dropFirst().dropLast()
                if !mid.contains("*") && !mid.contains("?"),
                   let bytes = asciiLowerBytesIfASCII(String(mid)) {
                    return .contains(bytes)
                }
            }
            if pattern.hasPrefix("*") && pattern.count >= 2 {
                let suffix = pattern.dropFirst()
                if !suffix.contains("*") && !suffix.contains("?"),
                   let bytes = asciiLowerBytesIfASCII(String(suffix)) {
                    return .suffix(bytes)
                }
            }
            if pattern.hasSuffix("*") && pattern.count >= 2 {
                let prefix = pattern.dropLast()
                if !prefix.contains("*") && !prefix.contains("?"),
                   let bytes = asciiLowerBytesIfASCII(String(prefix)) {
                    return .prefix(bytes)
                }
            }
            return .general
        }
    }

    @inline(__always)
    private static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 65 && b <= 90) ? (b &+ 32) : b
    }

    @inline(__always)
    private static func asciiNoLineSepCheck(_ s: String) -> Bool {
        for b in s.utf8 {
            if b >= 0x80 || b == 0x0A || b == 0x0D || b == 0x0B || b == 0x0C {
                return false
            }
        }
        return true
    }

    public static func matchesGlob(_ name: String, pattern: String) -> Bool {
        guard !pattern.isEmpty else { return false }
        let entry = GlobCache.shared.entry(for: pattern)

        switch entry.fastPath {
        case .wildcardAll:
            if asciiNoLineSepCheck(name) {
                return true
            }
        case .exact(let target):
            if asciiNoLineSepCheck(name) {
                let nameUTF8 = name.utf8
                if nameUTF8.count != target.count { return false }
                var idx = 0
                for b in nameUTF8 {
                    if asciiLower(b) != target[idx] { return false }
                    idx += 1
                }
                return true
            }
        case .prefix(let prefix):
            if asciiNoLineSepCheck(name) {
                let nameUTF8 = name.utf8
                if nameUTF8.count < prefix.count { return false }
                var idx = 0
                for b in nameUTF8 {
                    if idx >= prefix.count { return true }
                    if asciiLower(b) != prefix[idx] { return false }
                    idx += 1
                }
                return idx == prefix.count
            }
        case .suffix(let suffix):
            if asciiNoLineSepCheck(name) {
                let nameUTF8 = name.utf8
                let count = nameUTF8.count
                if count < suffix.count { return false }
                let skip = count - suffix.count
                var pos = 0
                var sIdx = 0
                for b in nameUTF8 {
                    if pos >= skip {
                        if asciiLower(b) != suffix[sIdx] { return false }
                        sIdx += 1
                    }
                    pos += 1
                }
                return true
            }
        case .contains(let needle):
            if asciiNoLineSepCheck(name) {
                let nameBytes = Array(name.utf8)
                let nCount = nameBytes.count
                let mCount = needle.count
                if nCount < mCount { return false }
                let limit = nCount - mCount
                for start in 0...limit {
                    var matched = true
                    for j in 0..<mCount {
                        if asciiLower(nameBytes[start + j]) != needle[j] {
                            matched = false
                            break
                        }
                    }
                    if matched { return true }
                }
                return false
            }
        case .general:
            break
        }

        guard let re = entry.regex() else {
            return false
        }
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        return re.firstMatch(in: name, range: range) != nil
    }
}
