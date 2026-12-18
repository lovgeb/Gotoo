import Foundation
import Darwin

/// 隐私、路径边界与 Reach Test 硬护栏：
/// 1. 永远屏蔽系统关键凭证目录（.ssh、.gnupg、钥匙串、.env*、*.pem 等）与 .gotooignore；
/// 2. 确保任何 AI / MCP 建议不会触碰敏感文件，也不会越权生成冲突未标明的破坏性路径。
public enum PrivacyGuard {

    public static let builtinExcludedDirectories: Set<String> = [
        ".git", ".svn", ".hg", "node_modules", ".build", "deriveddata",
        ".trash", "caches", "__pycache__", ".venv", "venv", ".next", "dist",
    ]

    public static let sensitiveDirectoryNames: Set<String> = [
        ".ssh", ".gnupg", ".aws", ".kube", ".docker", "keychains",
        "launchagents", "launchdaemons", "startupitems", "application scripts",
    ]

    public static let sensitiveExtensions: Set<String> = [
        "pem", "p12", "pfx", "key", "kdbx", "mobileprovision", "keystore", "jks",
    ]

    public static let sensitiveFileNames: Set<String> = [
        ".env", ".env.local", ".env.production", ".env.development",
        ".netrc", ".npmrc", ".pypirc", "id_rsa", "id_ed25519", "id_ecdsa",
        "credentials.json", "secrets.json", "secrets.yml", "secrets.yaml",
        ".zshrc", ".zshenv", ".zprofile", ".zlogin",
        ".bashrc", ".bash_profile", ".bash_login", ".profile", ".gitconfig",
    ]

    /// 规范化文件路径：沿父目录向上寻找最深的已存在文件系统节点（`lstat`），
    /// 对该祖先节点执行 `realpath` 解析所有符号链接，再按顺序重新拼接尚未创建的尾部组件。
    /// 若遇到断裂符号链接、符号链接循环或无法解析的祖先节点，返回 `nil`（fail-closed）。
    public static func canonicalFileURL(_ url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        var currentPath = url.absoluteURL.path

        for pass in 0..<2 {
            let components =
                currentPath
                .split(separator: "/")
                .map(String.init)
                .filter { !$0.isEmpty && $0 != "." }

            var matchedPath: String?
            var hadDotDot = false

            for existingCount in stride(from: components.count, through: 0, by: -1) {
                let prefixPath =
                    existingCount == 0
                    ? "/"
                    : "/" + components[0..<existingCount].joined(separator: "/")

                var st = stat()
                if lstat(prefixPath, &st) == 0 {
                    guard let resolvedAncestor = resolveRealpath(prefixPath) else {
                        // 已存在节点无法被 realpath 解析（断裂符号链接、循环链接或权限受限）-> fail-closed
                        return nil
                    }
                    var resolvedParts =
                        resolvedAncestor
                        .split(separator: "/")
                        .map(String.init)
                        .filter { !$0.isEmpty }

                    if existingCount < components.count {
                        for component in components[existingCount...] {
                            if component == ".." {
                                hadDotDot = true
                                if !resolvedParts.isEmpty {
                                    resolvedParts.removeLast()
                                }
                            } else {
                                resolvedParts.append(component)
                            }
                        }
                    }

                    matchedPath = "/" + resolvedParts.joined(separator: "/")
                    break
                }

                let err = errno
                if err == ENOENT || err == ENOTDIR {
                    continue
                }
                // ELOOP、EACCES、ENAMETOOLONG 等均按不可解析处理 -> fail-closed
                return nil
            }

            guard let finalPath = matchedPath else { return nil }
            if !hadDotDot || pass == 1 {
                return URL(fileURLWithPath: finalPath)
            }
            currentPath = finalPath
        }

        return nil
    }

    /// 在真正落盘（`createDirectory` / `moveItem`）前对单个路径进行即刻二次规范化与安全校验，
    /// 缩小 TOCTOU 窗口。校验通过返回规范化 URL，不通过返回 `nil`。
    public static func validatedCanonicalURL(
        _ url: URL,
        settings: AISettings = AISettings(),
        allowedRoot: URL? = nil,
        allowedRoots: [URL]? = nil
    ) -> URL? {
        guard url.isFileURL else { return nil }
        guard let canonical = canonicalFileURL(url) else { return nil }
        let ignore = loadGotooIgnorePatterns(for: url, canonicalURL: canonical)
        if isSensitive(url: url, customPatterns: settings.customIgnorePatterns, ignorePatterns: ignore) {
            return nil
        }
        let effectiveRoots = allowedRoots ?? allowedRoot.map { [$0] }
        if let effectiveRoots, !isWithinAllowedRoots(url, allowedRoots: effectiveRoots) {
            return nil
        }
        return canonical
    }

    private static func resolveRealpath(_ path: String) -> String? {
        guard let resolvedCString = path.withCString({ realpath($0, nil) }) else {
            return nil
        }
        defer { free(resolvedCString) }
        return FileManager.default.string(
            withFileSystemRepresentation: resolvedCString,
            length: strlen(resolvedCString)
        )
    }

    private static func isPath(_ pathLower: String, withinNormalizedRoot rootLower: String) -> Bool {
        let normalizedRoot: String
        if rootLower.count > 1 && rootLower.hasSuffix("/") {
            normalizedRoot = String(rootLower.dropLast())
        } else {
            normalizedRoot = rootLower
        }
        let prefix = normalizedRoot.hasSuffix("/") ? normalizedRoot : normalizedRoot + "/"
        return pathLower == normalizedRoot || pathLower.hasPrefix(prefix)
    }

    private static func loadGotooIgnorePatterns(for url: URL, canonicalURL: URL) -> [String] {
        let lexicalDir = url.standardizedFileURL.deletingLastPathComponent()
        let canonicalDir = canonicalURL.deletingLastPathComponent().standardizedFileURL
        var patterns = loadGotooIgnore(around: lexicalDir)
        if canonicalDir.path != lexicalDir.path {
            patterns.append(contentsOf: loadGotooIgnore(around: canonicalDir))
        }
        return patterns
    }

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

    private static func isProtectedSupportPath(_ url: URL) -> Bool {
        let candidateLower = url.path.lowercased()
        for dir in protectedSupportDirectoryURLs {
            let stdDir = dir.standardizedFileURL.path.lowercased()
            let resDir = (canonicalFileURL(dir) ?? dir.resolvingSymlinksInPath()).path.lowercased()
            if isPath(candidateLower, withinNormalizedRoot: stdDir) || isPath(candidateLower, withinNormalizedRoot: resDir) {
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
            guard root.isFileURL, let canonicalRoot = canonicalFileURL(root) else { return nil }
            let std = root.standardizedFileURL.path.lowercased()
            let res = canonicalRoot.path.lowercased()
            guard !std.isEmpty, !res.isEmpty else { return nil }
            return (std: std, res: res)
        }
        guard !normalizedRoots.isEmpty else { return false }
        guard let canonicalURL = canonicalFileURL(url) else { return false }

        let stdPath = url.standardizedFileURL.path.lowercased()
        let resPath = canonicalURL.path.lowercased()

        let stdAllowed = normalizedRoots.contains { root in
            isPath(stdPath, withinNormalizedRoot: root.std) || isPath(stdPath, withinNormalizedRoot: root.res)
        }
        let resAllowed = normalizedRoots.contains { root in
            isPath(resPath, withinNormalizedRoot: root.res)
        }
        return stdAllowed && resAllowed
    }

    public static func hasSameParentDirectory(_ sourceURL: URL, _ destinationURL: URL) -> Bool {
        let stdSrcParent = sourceURL.standardizedFileURL.deletingLastPathComponent()
        let stdDstParent = destinationURL.standardizedFileURL.deletingLastPathComponent()
        let stdSame = stdSrcParent.path.lowercased() == stdDstParent.path.lowercased()
        guard let canSrc = canonicalFileURL(sourceURL), let canDst = canonicalFileURL(destinationURL) else {
            return false
        }
        let resSame =
            canSrc.deletingLastPathComponent().path.lowercased()
            == canDst.deletingLastPathComponent().path.lowercased()
        return stdSame && resSame
    }

    public static func isSensitive(url: URL, customPatterns: [String] = [], ignorePatterns: [String] = []) -> Bool {
        guard url.isFileURL else { return false }
        let std = url.standardizedFileURL
        guard let resolved = canonicalFileURL(url) else {
            return true
        }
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

    public static let defaultGotooIgnoreTemplate = """
        # Gotoo AI & MCP ignore rules (one pattern per line)
        # Lines starting with # are comments. Matching files and folders are excluded from indexing and MCP file plans.
        # Examples:
        # build/
        # dist/
        # *.tmp
        # private-drafts/
        """

    @discardableResult
    public static func ensureGotooIgnoreFile(in directory: URL) throws -> URL {
        let dirURL = directory.standardizedFileURL
        let ignoreURL = dirURL.appendingPathComponent(".gotooignore")
        if !FileManager.default.fileExists(atPath: ignoreURL.path) {
            try (defaultGotooIgnoreTemplate + "\n").write(to: ignoreURL, atomically: true, encoding: .utf8)
        }
        return ignoreURL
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
        guard let resolved = canonicalFileURL(url) else {
            return true
        }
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
        guard let resolved = canonicalFileURL(url) else { return false }
        if shouldSkipDirectory(url) { return false }
        let ignore = loadGotooIgnorePatterns(for: url, canonicalURL: resolved)
        if isSensitive(url: url, customPatterns: settings.customIgnorePatterns, ignorePatterns: ignore) {
            return false
        }
        guard !settings.indexedRoots.isEmpty else { return true }
        let canonicalRoots = settings.indexedRoots.compactMap {
            canonicalFileURL(URL(fileURLWithPath: $0))?.path.lowercased()
        }
        let lexicalRoots = settings.indexedRoots.map {
            URL(fileURLWithPath: $0).standardizedFileURL.path.lowercased()
        }
        guard !canonicalRoots.isEmpty else { return false }
        let resolvedLower = resolved.path.lowercased()
        let stdLower = std.path.lowercased()
        let resolvedInRoot = canonicalRoots.contains { isPath(resolvedLower, withinNormalizedRoot: $0) }
        let lexicalInRoot =
            lexicalRoots.contains { isPath(stdLower, withinNormalizedRoot: $0) }
            || canonicalRoots.contains { isPath(stdLower, withinNormalizedRoot: $0) }
        return resolvedInRoot && lexicalInRoot
    }

    public static func isLoopbackEndpoint(_ urlString: String) -> Bool {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let components = URLComponents(string: trimmed),
            let scheme = components.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            var host = components.host,
            !host.isEmpty
        else {
            return false
        }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        let normalized = host.lowercased()
        return normalized == "localhost" || normalized == "127.0.0.1" || normalized == "::1"
    }

    public struct AIPathPermissionResolution: Sendable, Equatable {
        public let permission: AIPathPermission
        public let matchedRulePath: String?
        public let isFromPathRule: Bool

        public init(permission: AIPathPermission, matchedRulePath: String?, isFromPathRule: Bool) {
            self.permission = permission
            self.matchedRulePath = matchedRulePath
            self.isFromPathRule = isFromPathRule
        }
    }

    public enum CloudAccessEvaluation: Sendable, Equatable {
        case allowed
        case blockedBySensitiveFile(count: Int)
        case blockedByPathRule(matchedRulePath: String)
        case blockedByGlobalLocalOnly
    }

    public static func effectivePathPermissionDetail(for url: URL, settings: AISettings) -> AIPathPermissionResolution {
        let globalDefault: AIPathPermission = (settings.privacyMode == .hybridOptIn) ? .allowCloud : .localOnly
        guard url.isFileURL else {
            return AIPathPermissionResolution(permission: globalDefault, matchedRulePath: nil, isFromPathRule: false)
        }
        guard let canonical = canonicalFileURL(url) else {
            return AIPathPermissionResolution(permission: .localOnly, matchedRulePath: nil, isFromPathRule: false)
        }

        let normalizedRules: [(rule: AIPathPermissionRule, stdLower: String, canLower: String?)] = settings.pathPermissionRules.compactMap { rule in
            let normalized = AISettings.normalizedPermissionPath(rule.path)
            guard !normalized.isEmpty else { return nil }
            let ruleURL = URL(fileURLWithPath: normalized, isDirectory: true)
            let stdLower = ruleURL.standardizedFileURL.path.lowercased()
            let canLower = canonicalFileURL(ruleURL)?.path.lowercased()
            return (rule: rule, stdLower: stdLower, canLower: canLower)
        }

        func bestRule(for candidateLower: String, useCanonical: Bool) -> AIPathPermissionRule? {
            var best: AIPathPermissionRule?
            var bestLen = -1
            for item in normalizedRules {
                let targetPrefix = useCanonical ? (item.canLower ?? item.stdLower) : item.stdLower
                guard isPath(candidateLower, withinNormalizedRoot: targetPrefix) else { continue }
                let len = targetPrefix.count
                if len > bestLen {
                    bestLen = len
                    best = item.rule
                } else if len == bestLen, item.rule.permission == .localOnly {
                    best = item.rule
                }
            }
            return best
        }

        let stdPath = url.standardizedFileURL.path.lowercased()
        let resPath = canonical.path.lowercased()
        let lexicalRule = bestRule(for: stdPath, useCanonical: false)
        let canonicalRule = bestRule(for: resPath, useCanonical: true)

        let lexicalPerm = lexicalRule?.permission ?? globalDefault
        let canonicalPerm = canonicalRule?.permission ?? globalDefault

        // Fail-closed: if either the lexical path or realpath target resolves to .localOnly, deny cloud.
        if lexicalPerm == .localOnly || canonicalPerm == .localOnly {
            if let canRule = canonicalRule, canRule.permission == .localOnly {
                return AIPathPermissionResolution(permission: .localOnly, matchedRulePath: canRule.path, isFromPathRule: true)
            }
            if let lexRule = lexicalRule, lexRule.permission == .localOnly {
                return AIPathPermissionResolution(permission: .localOnly, matchedRulePath: lexRule.path, isFromPathRule: true)
            }
            return AIPathPermissionResolution(permission: .localOnly, matchedRulePath: nil, isFromPathRule: false)
        }

        let matchedAllowPath = canonicalRule?.path ?? lexicalRule?.path
        return AIPathPermissionResolution(
            permission: .allowCloud,
            matchedRulePath: matchedAllowPath,
            isFromPathRule: matchedAllowPath != nil
        )
    }

    public static func effectivePathPermission(for url: URL, settings: AISettings) -> AIPathPermission {
        effectivePathPermissionDetail(for: url, settings: settings).permission
    }

    internal struct BatchEvaluationContext: Sendable {
        internal struct Metrics: Sendable, Equatable {
            var ruleCanonicalizations: Int = 0
            var protectedSupportCanonicalizations: Int = 0
            var fileCanonicalizations: Int = 0
            var gotooIgnoreDirectoryReads: Int = 0
            var hasAllowCloudPathRuleEvaluations: Int = 0
            var cloudAccessEvaluations: Int = 0
        }

        private struct NormalizedPathRule: Sendable {
            let rule: AIPathPermissionRule
            let stdLower: String
            let canLower: String?
        }

        private struct NormalizedSupportDirectory: Sendable {
            let stdLower: String
            let resLower: String
        }

        private enum CachedCanonicalURL: Sendable {
            case resolved(URL)
            case unresolvable
        }

        let settings: AISettings
        private let normalizedPathRules: [NormalizedPathRule]
        private let protectedSupportDirectories: [NormalizedSupportDirectory]
        private let trimmedCustomIgnorePatterns: [String]
        private var canonicalURLCache: [String: CachedCanonicalURL] = [:]
        private var directoryIgnoreLinesCache: [String: [String]] = [:]
        private var aggregatedIgnoreCache: [String: [String]] = [:]
        internal private(set) var metrics = Metrics()

        init(settings: AISettings) {
            self.settings = settings

            var ruleCanonicalizationCount = 0
            self.normalizedPathRules = settings.pathPermissionRules.compactMap { rule in
                let normalized = AISettings.normalizedPermissionPath(rule.path)
                guard !normalized.isEmpty else { return nil }
                let ruleURL = URL(fileURLWithPath: normalized, isDirectory: true)
                let stdLower = ruleURL.standardizedFileURL.path.lowercased()
                ruleCanonicalizationCount += 1
                let canLower = PrivacyGuard.canonicalFileURL(ruleURL)?.path.lowercased()
                return NormalizedPathRule(rule: rule, stdLower: stdLower, canLower: canLower)
            }

            var supportCanonicalizationCount = 0
            self.protectedSupportDirectories = PrivacyGuard.protectedSupportDirectoryURLs.map { dir in
                let stdLower = dir.standardizedFileURL.path.lowercased()
                supportCanonicalizationCount += 1
                let resLower = (PrivacyGuard.canonicalFileURL(dir) ?? dir.resolvingSymlinksInPath()).path.lowercased()
                return NormalizedSupportDirectory(stdLower: stdLower, resLower: resLower)
            }

            self.trimmedCustomIgnorePatterns = settings.customIgnorePatterns
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }

            self.metrics.ruleCanonicalizations = ruleCanonicalizationCount
            self.metrics.protectedSupportCanonicalizations = supportCanonicalizationCount
        }

        mutating func canonicalFileURL(_ url: URL) -> URL? {
            guard url.isFileURL else { return nil }
            let key = url.absoluteURL.path
            if let cached = canonicalURLCache[key] {
                switch cached {
                case .resolved(let resolved):
                    return resolved
                case .unresolvable:
                    return nil
                }
            }
            metrics.fileCanonicalizations += 1
            if let resolved = PrivacyGuard.canonicalFileURL(url) {
                canonicalURLCache[key] = .resolved(resolved)
                return resolved
            }
            canonicalURLCache[key] = .unresolvable
            return nil
        }

        private mutating func ignoreLines(in directory: URL) -> [String] {
            let key = directory.path
            if let cached = directoryIgnoreLinesCache[key] {
                return cached
            }
            metrics.gotooIgnoreDirectoryReads += 1
            let ignoreFile = directory.appendingPathComponent(".gotooignore")
            let lines: [String]
            if let content = try? String(contentsOf: ignoreFile, encoding: .utf8) {
                lines = content.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            } else {
                lines = []
            }
            directoryIgnoreLinesCache[key] = lines
            return lines
        }

        mutating func loadGotooIgnore(around directory: URL) -> [String] {
            let startDir = directory.standardizedFileURL
            if let cached = aggregatedIgnoreCache[startDir.path] {
                return cached
            }
            var patterns: [String] = []
            var cursor = startDir
            for _ in 0..<32 {
                let lines = ignoreLines(in: cursor)
                if !lines.isEmpty {
                    patterns.append(contentsOf: lines)
                }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path { break }
                cursor = parent
            }
            aggregatedIgnoreCache[startDir.path] = patterns
            return patterns
        }

        mutating func loadGotooIgnorePatterns(for url: URL, canonicalURL: URL) -> [String] {
            let lexicalDir = url.standardizedFileURL.deletingLastPathComponent()
            let canonicalDir = canonicalURL.deletingLastPathComponent().standardizedFileURL
            var patterns = loadGotooIgnore(around: lexicalDir)
            if canonicalDir.path != lexicalDir.path {
                let canonicalPatterns = loadGotooIgnore(around: canonicalDir)
                if !canonicalPatterns.isEmpty {
                    patterns.append(contentsOf: canonicalPatterns)
                }
            }
            return patterns
        }

        func isProtectedSupportPath(_ url: URL) -> Bool {
            let candidateLower = url.path.lowercased()
            for dir in protectedSupportDirectories {
                if PrivacyGuard.isPath(candidateLower, withinNormalizedRoot: dir.stdLower)
                    || PrivacyGuard.isPath(candidateLower, withinNormalizedRoot: dir.resLower)
                {
                    return true
                }
            }
            return false
        }

        mutating func isSensitive(url: URL) -> Bool {
            guard url.isFileURL else { return false }
            let std = url.standardizedFileURL
            guard let resolved = canonicalFileURL(url) else {
                return true
            }
            let ignorePatterns = loadGotooIgnorePatterns(for: url, canonicalURL: resolved)
            let urlsToCheck = (std.path == resolved.path) ? [std] : [std, resolved]

            for candidate in urlsToCheck {
                if isProtectedSupportPath(candidate) { return true }
                let components = candidate.pathComponents
                for comp in components {
                    let compLower = comp.lowercased()
                    if PrivacyGuard.sensitiveDirectoryNames.contains(compLower) { return true }
                    if compLower.hasPrefix(".env") { return true }
                }

                let name = candidate.lastPathComponent
                let lower = name.lowercased()
                let ext = candidate.pathExtension.lowercased()

                if PrivacyGuard.sensitiveFileNames.contains(lower) { return true }
                if PrivacyGuard.sensitiveExtensions.contains(ext) { return true }
                if lower.contains("secret") || lower.contains("private_key") || lower.contains("api_key") {
                    return true
                }

                if !trimmedCustomIgnorePatterns.isEmpty || !ignorePatterns.isEmpty {
                    let compLowers = components.map { $0.lowercased() }
                    for pattern in trimmedCustomIgnorePatterns {
                        if PrivacyGuard.matchesPattern(candidate, name: name, pathComponents: compLowers, pattern: pattern) {
                            return true
                        }
                    }
                    for pattern in ignorePatterns {
                        if PrivacyGuard.matchesPattern(candidate, name: name, pathComponents: compLowers, pattern: pattern) {
                            return true
                        }
                    }
                }
            }
            return false
        }

        mutating func effectivePathPermissionDetail(for url: URL) -> AIPathPermissionResolution {
            let globalDefault: AIPathPermission = (settings.privacyMode == .hybridOptIn) ? .allowCloud : .localOnly
            guard url.isFileURL else {
                return AIPathPermissionResolution(permission: globalDefault, matchedRulePath: nil, isFromPathRule: false)
            }
            guard let canonical = canonicalFileURL(url) else {
                return AIPathPermissionResolution(permission: .localOnly, matchedRulePath: nil, isFromPathRule: false)
            }

            func bestRule(for candidateLower: String, useCanonical: Bool) -> AIPathPermissionRule? {
                var best: AIPathPermissionRule?
                var bestLen = -1
                for item in normalizedPathRules {
                    let targetPrefix = useCanonical ? (item.canLower ?? item.stdLower) : item.stdLower
                    guard PrivacyGuard.isPath(candidateLower, withinNormalizedRoot: targetPrefix) else { continue }
                    let len = targetPrefix.count
                    if len > bestLen {
                        bestLen = len
                        best = item.rule
                    } else if len == bestLen, item.rule.permission == .localOnly {
                        best = item.rule
                    }
                }
                return best
            }

            let stdPath = url.standardizedFileURL.path.lowercased()
            let resPath = canonical.path.lowercased()
            let lexicalRule = bestRule(for: stdPath, useCanonical: false)
            let canonicalRule = bestRule(for: resPath, useCanonical: true)

            let lexicalPerm = lexicalRule?.permission ?? globalDefault
            let canonicalPerm = canonicalRule?.permission ?? globalDefault

            // Fail-closed: if either the lexical path or realpath target resolves to .localOnly, deny cloud.
            if lexicalPerm == .localOnly || canonicalPerm == .localOnly {
                if let canRule = canonicalRule, canRule.permission == .localOnly {
                    return AIPathPermissionResolution(permission: .localOnly, matchedRulePath: canRule.path, isFromPathRule: true)
                }
                if let lexRule = lexicalRule, lexRule.permission == .localOnly {
                    return AIPathPermissionResolution(permission: .localOnly, matchedRulePath: lexRule.path, isFromPathRule: true)
                }
                return AIPathPermissionResolution(permission: .localOnly, matchedRulePath: nil, isFromPathRule: false)
            }

            let matchedAllowPath = canonicalRule?.path ?? lexicalRule?.path
            return AIPathPermissionResolution(
                permission: .allowCloud,
                matchedRulePath: matchedAllowPath,
                isFromPathRule: matchedAllowPath != nil
            )
        }

        mutating func hasAllowCloudPathRule(matching urls: [URL]) -> Bool {
            metrics.hasAllowCloudPathRuleEvaluations += 1
            let fileURLs = urls.filter(\.isFileURL)
            guard !fileURLs.isEmpty else { return false }
            var matchedExplicitAllow = false
            for u in fileURLs {
                let detail = effectivePathPermissionDetail(for: u)
                if detail.permission != .allowCloud {
                    return false
                }
                if detail.isFromPathRule {
                    matchedExplicitAllow = true
                }
            }
            return matchedExplicitAllow
        }

        mutating func cloudAccessEvaluation(for urls: [URL]) -> CloudAccessEvaluation {
            metrics.cloudAccessEvaluations += 1
            var sensitiveCount = 0
            let fileURLs = urls.filter(\.isFileURL)
            for u in fileURLs {
                if isSensitive(url: u) {
                    sensitiveCount += 1
                }
            }
            if sensitiveCount > 0 {
                return .blockedBySensitiveFile(count: sensitiveCount)
            }

            if fileURLs.isEmpty {
                return settings.privacyMode == .hybridOptIn ? .allowed : .blockedByGlobalLocalOnly
            }

            var blockedByGlobal = false
            for u in fileURLs {
                let detail = effectivePathPermissionDetail(for: u)
                if detail.permission == .localOnly {
                    if detail.isFromPathRule, let rulePath = detail.matchedRulePath {
                        return .blockedByPathRule(matchedRulePath: rulePath)
                    }
                    blockedByGlobal = true
                }
            }
            return blockedByGlobal ? .blockedByGlobalLocalOnly : .allowed
        }
    }

    public static func hasAllowCloudPathRule(matching urls: [URL], settings: AISettings) -> Bool {
        var context = BatchEvaluationContext(settings: settings)
        return context.hasAllowCloudPathRule(matching: urls)
    }

    public static func cloudAccessEvaluation(for urls: [URL], settings: AISettings) -> CloudAccessEvaluation {
        var context = BatchEvaluationContext(settings: settings)
        return context.cloudAccessEvaluation(for: urls)
    }

    public static func canSendToCloud(urls: [URL], settings: AISettings) -> Bool {
        cloudAccessEvaluation(for: urls, settings: settings) == .allowed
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
        allowedRoots: [URL]?,
        requireExistingSource: Bool = true
    ) -> AIActionPlan {
        let fm = FileManager.default
        var validated = plan
        var reservedDestinations = Set<String>()
        var plannedCreatedDirs = Set<String>()
        var cleanOps: [AIFileOperation] = []
        var skippedForPrivacy = 0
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

            var canonicalSrcURL: URL?
            if op.kind == .rename, let src = op.sourceURL, let dst = op.destinationURL {
                guard hasSameParentDirectory(src, dst) else { continue }
            }
            if let src = op.sourceURL {
                guard src.isFileURL else { continue }
                guard let resSrc = canonicalFileURL(src) else { continue }
                let stdSrc = src.standardizedFileURL
                let ignore = loadGotooIgnorePatterns(for: src, canonicalURL: resSrc)
                if isSensitive(url: src, customPatterns: settings.customIgnorePatterns, ignorePatterns: ignore) {
                    skippedForPrivacy += 1
                    continue
                }
                if !isWithinAllowedRoot(src) {
                    continue
                }
                let resSrcLower = resSrc.path.lowercased()
                let stdSrcLower = stdSrc.path.lowercased()
                let isPlannedNewDir =
                    (op.kind == .updateFinderTags || op.kind == .updateFinderComment)
                    && (plannedCreatedDirs.contains(resSrcLower) || plannedCreatedDirs.contains(stdSrcLower))
                if requireExistingSource && op.kind != .createDirectory && !isPlannedNewDir && !fm.fileExists(atPath: resSrc.path) {
                    continue
                }
                canonicalSrcURL = resSrc
            }
            if let dst = op.destinationURL {
                guard dst.isFileURL else { continue }
                guard let resDstURL = canonicalFileURL(dst) else { continue }
                let ignore = loadGotooIgnorePatterns(for: dst, canonicalURL: resDstURL)
                if isSensitive(url: dst, customPatterns: settings.customIgnorePatterns, ignorePatterns: ignore) {
                    skippedForPrivacy += 1
                    continue
                }
                if !isWithinAllowedRoot(dst) {
                    continue
                }
                let resDstPath = resDstURL.path
                let resDstLower = resDstPath.lowercased()
                let srcLower = canonicalSrcURL?.path.lowercased()
                let alreadyOnDisk = (op.kind != .createDirectory) && fm.fileExists(atPath: resDstPath) && (srcLower != resDstLower)
                let duplicateInPlan = !reservedDestinations.insert(resDstLower).inserted && (op.kind == .move || op.kind == .rename)
                if alreadyOnDisk || duplicateInPlan {
                    op.hasConflict = true
                    op.isApproved = false
                }
            }
            if op.kind == .createDirectory, let dst = op.destinationURL {
                plannedCreatedDirs.insert(dst.standardizedFileURL.path.lowercased())
                if let resDst = canonicalFileURL(dst) {
                    plannedCreatedDirs.insert(resDst.path.lowercased())
                }
            }
            cleanOps.append(op)
        }

        validated.operations = cleanOps
        validated.privacySkippedCount += skippedForPrivacy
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
                    let bytes = asciiLowerBytesIfASCII(String(mid))
                {
                    return .contains(bytes)
                }
            }
            if pattern.hasPrefix("*") && pattern.count >= 2 {
                let suffix = pattern.dropFirst()
                if !suffix.contains("*") && !suffix.contains("?"),
                    let bytes = asciiLowerBytesIfASCII(String(suffix))
                {
                    return .suffix(bytes)
                }
            }
            if pattern.hasSuffix("*") && pattern.count >= 2 {
                let prefix = pattern.dropLast()
                if !prefix.contains("*") && !prefix.contains("?"),
                    let bytes = asciiLowerBytesIfASCII(String(prefix))
                {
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
