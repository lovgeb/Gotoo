import Foundation
import os

/// Asynchronous path completion, fuzzy ranking, quick-jump aggregation, and destination validation
/// for the floating Go to Folder panel.
///
/// All filesystem enumeration and existence checks execute off `@MainActor` via `BlockingIOExecutor`
/// and cooperatively stop on task cancellation.
public enum PathCompletionEngine: Sendable {

    public enum Source: String, Sendable, Equatable, Hashable {
        case directory
        case recent
        case bookmark
        case volume
        case server
    }

    public enum Destination: Sendable, Equatable, Hashable {
        case localDirectory(URL)
        case savedServer(UUID)
        case remoteURI(ParsedRemoteURI)
    }

    public static func remoteURICandidate(for parsed: ParsedRemoteURI) -> Candidate {
        let subtitle = String(
            format: GotooL10n.text(
                "goToFolder.remoteURI.connectSubtitle",
                defaultValue: "Connect via %@"
            ),
            parsed.kind.rawValue
        )
        return Candidate(
            id: "remote-uri:\(parsed.redactedDisplayURI)",
            title: parsed.redactedDisplayURI,
            subtitle: subtitle,
            completionPath: parsed.redactedDisplayURI,
            icon: "server.rack",
            badge: parsed.kind.rawValue,
            score: 2_000,
            destination: .remoteURI(parsed),
            source: .server
        )
    }

    public struct Candidate: Identifiable, Sendable, Equatable, Hashable {
        public let id: String
        public let title: String
        public let subtitle: String
        public let completionPath: String
        public let icon: String
        public let badge: String
        public let score: Int
        public let destination: Destination
        public let source: Source

        public init(
            id: String,
            title: String,
            subtitle: String,
            completionPath: String,
            icon: String,
            badge: String,
            score: Int,
            destination: Destination,
            source: Source
        ) {
            self.id = id
            self.title = title
            self.subtitle = subtitle
            self.completionPath = completionPath
            self.icon = icon
            self.badge = badge
            self.score = score
            self.destination = destination
            self.source = source
        }
    }

    public struct ParsedPath: Sendable, Equatable {
        public let rawInput: String
        public let searchDirectory: URL
        public let querySegment: String
        public let hadTilde: Bool
        public let hasTrailingSlash: Bool
        public let resolvedTargetURL: URL

        public init(
            rawInput: String,
            searchDirectory: URL,
            querySegment: String,
            hadTilde: Bool,
            hasTrailingSlash: Bool,
            resolvedTargetURL: URL
        ) {
            self.rawInput = rawInput
            self.searchDirectory = searchDirectory
            self.querySegment = querySegment
            self.hadTilde = hadTilde
            self.hasTrailingSlash = hasTrailingSlash
            self.resolvedTargetURL = resolvedTargetURL
        }
    }

    public struct DirectoryCompletionResult: Sendable, Equatable {
        public let parsed: ParsedPath
        public let candidates: [Candidate]
        public let parentDirectoryExists: Bool
        public let exactTargetIsDirectory: Bool

        public init(
            parsed: ParsedPath,
            candidates: [Candidate],
            parentDirectoryExists: Bool,
            exactTargetIsDirectory: Bool
        ) {
            self.parsed = parsed
            self.candidates = candidates
            self.parentDirectoryExists = parentDirectoryExists
            self.exactTargetIsDirectory = exactTargetIsDirectory
        }
    }

    public enum DestinationValidation: Sendable, Equatable {
        case validDirectory(URL)
        case notFound(String)
        case notADirectory(URL)
    }

    /// Returns `true` when the trimmed input should be treated as a filesystem path expression
    /// rather than a quick-jump filter query.
    public static func isPathInput(_ rawInput: String) -> Bool {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.hasPrefix("/")
            || trimmed == "~"
            || trimmed.hasPrefix("~/")
            || trimmed == "."
            || trimmed == ".."
            || trimmed.hasPrefix("./")
            || trimmed.hasPrefix("../")
            || trimmed.contains("/")
    }

    /// Determines whether hidden dot-prefixed entries should be included in completion results.
    public static func shouldIncludeHiddenEntries(querySegment: String, showHiddenFiles: Bool) -> Bool {
        showHiddenFiles || querySegment.hasPrefix(".")
    }

    /// Expands `~` / `~/...` against an explicit `homeDirectory` (deterministic in tests).
    public static func expandTilde(_ rawPath: String, homeDirectory: URL) -> String {
        let homePath = homeDirectory.standardizedFileURL.path
        if rawPath == "~" {
            return homePath
        }
        if rawPath.hasPrefix("~/") {
            let suffix = String(rawPath.dropFirst(2))
            if homePath == "/" {
                return "/" + suffix
            }
            return homePath + "/" + suffix
        }
        return rawPath
    }

    /// Formats an absolute local path for display or completion, substituting `~` when inside `homeDirectory`.
    public static func formatPath(
        _ url: URL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        preferTilde: Bool = true,
        appendTrailingSlash: Bool = false
    ) -> String {
        let stdPath = url.standardizedFileURL.path
        var formatted = stdPath
        if preferTilde {
            let homePath = homeDirectory.standardizedFileURL.path
            if stdPath == homePath {
                formatted = "~"
            } else if homePath != "/", stdPath.hasPrefix(homePath + "/") {
                formatted = "~" + String(stdPath.dropFirst(homePath.count))
            }
        }
        if appendTrailingSlash && !formatted.hasSuffix("/") {
            formatted += "/"
        }
        return formatted
    }

    /// Parses an absolute, tilde, or relative path input into its target parent directory and filter segment.
    public static func parsePathInput(
        _ rawInput: String,
        baseDirectory: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ParsedPath {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let hadTilde = trimmed == "~" || trimmed.hasPrefix("~/")
        let effectiveBase = (baseDirectory?.isFileURL == true ? baseDirectory! : homeDirectory).standardizedFileURL

        if trimmed.isEmpty {
            return ParsedPath(
                rawInput: trimmed,
                searchDirectory: effectiveBase,
                querySegment: "",
                hadTilde: false,
                hasTrailingSlash: true,
                resolvedTargetURL: effectiveBase
            )
        }

        if trimmed == "~" {
            let stdHome = homeDirectory.standardizedFileURL
            return ParsedPath(
                rawInput: trimmed,
                searchDirectory: stdHome,
                querySegment: "",
                hadTilde: true,
                hasTrailingSlash: false,
                resolvedTargetURL: stdHome
            )
        }

        if trimmed == "." || trimmed == ".." {
            let target = effectiveBase.appendingPathComponent(trimmed).standardizedFileURL
            return ParsedPath(
                rawInput: trimmed,
                searchDirectory: target,
                querySegment: "",
                hadTilde: false,
                hasTrailingSlash: false,
                resolvedTargetURL: target
            )
        }

        let expanded: String
        if hadTilde {
            expanded = expandTilde(trimmed, homeDirectory: homeDirectory)
        } else if trimmed.hasPrefix("/") {
            expanded = trimmed
        } else {
            let basePath = effectiveBase.path
            expanded = basePath == "/" ? "/" + trimmed : basePath + "/" + trimmed
        }

        let hasTrailingSlash = trimmed.hasSuffix("/")
        let resolvedTarget = URL(fileURLWithPath: expanded).standardizedFileURL

        if hasTrailingSlash || expanded == "/" {
            return ParsedPath(
                rawInput: trimmed,
                searchDirectory: resolvedTarget,
                querySegment: "",
                hadTilde: hadTilde,
                hasTrailingSlash: true,
                resolvedTargetURL: resolvedTarget
            )
        }

        if let lastSlash = expanded.lastIndex(of: "/") {
            let dirPart = String(expanded[..<lastSlash])
            let segment = String(expanded[expanded.index(after: lastSlash)...])
            let dirPath = dirPart.isEmpty ? "/" : dirPart
            let searchDir = URL(fileURLWithPath: dirPath, isDirectory: true).standardizedFileURL
            return ParsedPath(
                rawInput: trimmed,
                searchDirectory: searchDir,
                querySegment: segment,
                hadTilde: hadTilde,
                hasTrailingSlash: false,
                resolvedTargetURL: resolvedTarget
            )
        }

        return ParsedPath(
            rawInput: trimmed,
            searchDirectory: effectiveBase,
            querySegment: trimmed,
            hadTilde: hadTilde,
            hasTrailingSlash: false,
            resolvedTargetURL: resolvedTarget
        )
    }

    /// Scores a candidate string against a query using exact match, case-sensitive prefix,
    /// case-insensitive prefix, substring/word-boundary match, and fuzzy subsequence matching.
    ///
    /// Returns `nil` when the query does not match `candidateName`.
    public static func rankScore(query: String, candidateName: String) -> Int? {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedQuery.isEmpty {
            return 100
        }
        guard !candidateName.isEmpty else { return nil }

        let lengthPenalty = min(80, max(0, candidateName.count - trimmedQuery.count))

        if candidateName == trimmedQuery {
            return 1000
        }
        if candidateName.lowercased() == trimmedQuery.lowercased() {
            return 950
        }
        if candidateName.hasPrefix(trimmedQuery) {
            return 850 - lengthPenalty
        }
        let lowerQuery = trimmedQuery.lowercased()
        let lowerCandidate = candidateName.lowercased()
        if lowerCandidate.hasPrefix(lowerQuery) {
            return 700 - lengthPenalty
        }
        if let range = lowerCandidate.range(of: lowerQuery) {
            let offset = lowerCandidate.distance(from: lowerCandidate.startIndex, to: range.lowerBound)
            let isBoundary: Bool
            if offset == 0 {
                isBoundary = true
            } else {
                let prevChar = lowerCandidate[lowerCandidate.index(before: range.lowerBound)]
                isBoundary = prevChar == "/" || prevChar == "-" || prevChar == "_" || prevChar == " " || prevChar == "."
            }
            let base = isBoundary ? 560 : 480
            return base - min(60, offset * 2) - min(40, lengthPenalty)
        }

        let queryChars = Array(lowerQuery)
        let candidateChars = Array(lowerCandidate)
        var qi = 0
        var consecutive = 0
        var maxConsecutive = 0
        var boundaryHits = 0
        var firstMatchIndex = -1

        for (ci, ch) in candidateChars.enumerated() where qi < queryChars.count {
            if ch == queryChars[qi] {
                if firstMatchIndex < 0 {
                    firstMatchIndex = ci
                }
                consecutive += 1
                if consecutive > maxConsecutive {
                    maxConsecutive = consecutive
                }
                if ci == 0 || isSeparator(candidateChars[ci - 1]) {
                    boundaryHits += 1
                }
                qi += 1
            } else {
                consecutive = 0
            }
        }

        guard qi == queryChars.count else { return nil }
        let bonus = maxConsecutive * 18 + boundaryHits * 14
        let startPenalty = min(50, max(0, firstMatchIndex) * 2)
        return max(10, 220 + bonus - startPenalty - min(60, lengthPenalty))
    }

    private static func isSeparator(_ ch: Character) -> Bool {
        ch == "/" || ch == "-" || ch == "_" || ch == " " || ch == "."
    }

    /// Enumerates candidate subdirectories in the target parent directory off `@MainActor`
    /// using `BlockingIOExecutor`, with immediate cooperative cancellation.
    public static func completeDirectories(
        input: String,
        baseDirectory: URL? = nil,
        showHiddenFiles: Bool = false,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        limit: Int = 80
    ) async -> DirectoryCompletionResult {
        let parsed = parsePathInput(input, baseDirectory: baseDirectory, homeDirectory: homeDirectory)
        if Task.isCancelled {
            return DirectoryCompletionResult(
                parsed: parsed,
                candidates: [],
                parentDirectoryExists: false,
                exactTargetIsDirectory: false
            )
        }

        let cancelledFlag = OSAllocatedUnfairLock(initialState: false)
        let includeHidden = shouldIncludeHiddenEntries(querySegment: parsed.querySegment, showHiddenFiles: showHiddenFiles)
        let maxResults = max(1, limit)
        let folderBadge = GotooL10n.text("goToFolder.badge.folder", defaultValue: "Folder", comment: "Folder candidate badge")

        return await withTaskCancellationHandler {
            await BlockingIOExecutor.run(qos: .userInitiated) {
                if cancelledFlag.withLock({ $0 }) {
                    return DirectoryCompletionResult(
                        parsed: parsed,
                        candidates: [],
                        parentDirectoryExists: false,
                        exactTargetIsDirectory: false
                    )
                }

                let fm = FileManager.default
                var parentIsDir: ObjCBool = false
                let parentExists = fm.fileExists(atPath: parsed.searchDirectory.path, isDirectory: &parentIsDir) && parentIsDir.boolValue

                var exactIsDir: ObjCBool = false
                let exactExists = fm.fileExists(atPath: parsed.resolvedTargetURL.path, isDirectory: &exactIsDir) && exactIsDir.boolValue

                guard parentExists else {
                    return DirectoryCompletionResult(
                        parsed: parsed,
                        candidates: [],
                        parentDirectoryExists: false,
                        exactTargetIsDirectory: exactExists
                    )
                }

                let options: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
                let rawURLs =
                    (try? fm.contentsOfDirectory(
                        at: parsed.searchDirectory,
                        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey],
                        options: options
                    )) ?? []

                var scored: [(Candidate, Bool)] = []
                scored.reserveCapacity(min(rawURLs.count, maxResults))

                for itemURL in rawURLs {
                    if cancelledFlag.withLock({ $0 }) {
                        return DirectoryCompletionResult(
                            parsed: parsed,
                            candidates: [],
                            parentDirectoryExists: parentExists,
                            exactTargetIsDirectory: exactExists
                        )
                    }

                    let name = itemURL.lastPathComponent
                    let isDotfile = name.hasPrefix(".")
                    if !includeHidden && isDotfile {
                        continue
                    }

                    let values = try? itemURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    let isDirectory: Bool
                    if values?.isDirectory == true {
                        isDirectory = true
                    } else if values?.isSymbolicLink == true {
                        var targetIsDir: ObjCBool = false
                        isDirectory = fm.fileExists(atPath: itemURL.path, isDirectory: &targetIsDir) && targetIsDir.boolValue
                    } else {
                        isDirectory = false
                    }
                    guard isDirectory else { continue }

                    guard let score = rankScore(query: parsed.querySegment, candidateName: name) else {
                        continue
                    }

                    let stdURL = itemURL.standardizedFileURL
                    let completionPath = formatPath(
                        stdURL,
                        homeDirectory: homeDirectory,
                        preferTilde: parsed.hadTilde,
                        appendTrailingSlash: true
                    )
                    let displaySubtitle = formatPath(
                        stdURL,
                        homeDirectory: homeDirectory,
                        preferTilde: true,
                        appendTrailingSlash: false
                    )
                    let candidate = Candidate(
                        id: "dir:\(stdURL.path)",
                        title: name,
                        subtitle: displaySubtitle,
                        completionPath: completionPath,
                        icon: isDotfile ? "folder.badge.gearshape" : "folder.fill",
                        badge: folderBadge,
                        score: score,
                        destination: .localDirectory(stdURL),
                        source: .directory
                    )
                    scored.append((candidate, isDotfile))
                }

                scored.sort { lhs, rhs in
                    if lhs.0.score != rhs.0.score {
                        return lhs.0.score > rhs.0.score
                    }
                    if lhs.1 != rhs.1 && !parsed.querySegment.hasPrefix(".") {
                        return !lhs.1
                    }
                    return lhs.0.title.localizedStandardCompare(rhs.0.title) == .orderedAscending
                }

                let topCandidates = Array(scored.prefix(maxResults).map(\.0))
                return DirectoryCompletionResult(
                    parsed: parsed,
                    candidates: topCandidates,
                    parentDirectoryExists: true,
                    exactTargetIsDirectory: exactExists
                )
            }
        } onCancel: {
            cancelledFlag.withLock { $0 = true }
        }
    }

    /// Validates whether a manually entered local path exists and points to a directory,
    /// executed off `@MainActor` via `BlockingIOExecutor`.
    public static func validateLocalDestination(
        for rawInput: String,
        baseDirectory: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async -> DestinationValidation {
        let parsed = parsePathInput(rawInput, baseDirectory: baseDirectory, homeDirectory: homeDirectory)
        let targetURL = parsed.resolvedTargetURL
        let displayPath = formatPath(targetURL, homeDirectory: homeDirectory, preferTilde: parsed.hadTilde, appendTrailingSlash: false)

        return await BlockingIOExecutor.run(qos: .userInitiated) {
            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir)
            if !exists {
                return .notFound(displayPath)
            }
            if !isDir.boolValue {
                return .notADirectory(targetURL)
            }
            return .validDirectory(targetURL)
        }
    }

    /// Builds deduplicated quick-jump candidates in priority order:
    /// Recent folders -> Bookmarks -> Mounted Volumes -> Saved Remote Servers.
    public static func quickJumpCandidates(
        query: String,
        recentPaths: [String],
        bookmarks: [SavedBookmark],
        volumes: [VolumeInfo],
        servers: [ServerConnectionConfig],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [Candidate] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var seenLocalPaths = Set<String>()
        var allItems: [(candidate: Candidate, sourceOrder: Int)] = []

        let recentBadge = GotooL10n.text("goToFolder.badge.recent", defaultValue: "Recent", comment: "Recent folder badge")
        let bookmarkBadge = GotooL10n.text("goToFolder.badge.bookmark", defaultValue: "Bookmark", comment: "Bookmark badge")
        let volumeBadge = GotooL10n.text("goToFolder.badge.volume", defaultValue: "Volume", comment: "Mounted volume badge")
        let serverBadge = GotooL10n.text("goToFolder.badge.server", defaultValue: "Server", comment: "Saved server badge")

        // 1. Recent folders
        for rawPath in recentPaths {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let expanded = expandTilde(trimmed, homeDirectory: homeDirectory)
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            guard seenLocalPaths.insert(url.path).inserted else { continue }
            let name = url.path == "/" ? "/" : url.lastPathComponent
            let displayPath = formatPath(url, homeDirectory: homeDirectory, preferTilde: true, appendTrailingSlash: false)
            let completionPath = formatPath(url, homeDirectory: homeDirectory, preferTilde: true, appendTrailingSlash: true)
            let candidate = Candidate(
                id: "recent:\(url.path)",
                title: name,
                subtitle: displayPath,
                completionPath: completionPath,
                icon: "clock.arrow.circlepath",
                badge: recentBadge,
                score: 100,
                destination: .localDirectory(url),
                source: .recent
            )
            allItems.append((candidate, 0))
        }

        // 2. Bookmarks
        for bm in bookmarks {
            let trimmed = bm.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let expanded = expandTilde(trimmed, homeDirectory: homeDirectory)
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            guard seenLocalPaths.insert(url.path).inserted else { continue }
            let displayPath = formatPath(url, homeDirectory: homeDirectory, preferTilde: true, appendTrailingSlash: false)
            let completionPath = formatPath(url, homeDirectory: homeDirectory, preferTilde: true, appendTrailingSlash: true)
            let title = bm.title.isEmpty ? url.lastPathComponent : bm.title
            let icon = bm.iconName.isEmpty ? "bookmark.fill" : bm.iconName
            let candidate = Candidate(
                id: "bookmark:\(bm.id.uuidString)",
                title: title,
                subtitle: displayPath,
                completionPath: completionPath,
                icon: icon,
                badge: bookmarkBadge,
                score: 100,
                destination: .localDirectory(url),
                source: .bookmark
            )
            allItems.append((candidate, 1))
        }

        // 3. Mounted volumes
        for vol in volumes {
            let url = vol.url.standardizedFileURL
            guard seenLocalPaths.insert(url.path).inserted else { continue }
            let displayPath = formatPath(url, homeDirectory: homeDirectory, preferTilde: false, appendTrailingSlash: false)
            let completionPath = formatPath(url, homeDirectory: homeDirectory, preferTilde: false, appendTrailingSlash: true)
            let icon = vol.isStartupDisk ? "internaldrive.fill" : (vol.isRemovable || vol.isEjectable ? "externaldrive.fill" : "internaldrive")
            let candidate = Candidate(
                id: "volume:\(vol.id)",
                title: vol.name,
                subtitle: displayPath,
                completionPath: completionPath,
                icon: icon,
                badge: volumeBadge,
                score: 100,
                destination: .localDirectory(url),
                source: .volume
            )
            allItems.append((candidate, 2))
        }

        // 4. Saved remote servers
        for srv in servers {
            let userPrefix = srv.username.isEmpty ? "" : "\(srv.username)@"
            let subtitle = "\(srv.kind.rawValue.uppercased()) · \(userPrefix)\(srv.host):\(srv.port)"
            let title = srv.name.isEmpty ? srv.host : srv.name
            let candidate = Candidate(
                id: "server:\(srv.id.uuidString)",
                title: title,
                subtitle: subtitle,
                completionPath: title,
                icon: "server.rack",
                badge: serverBadge,
                score: 100,
                destination: .savedServer(srv.id),
                source: .server
            )
            allItems.append((candidate, 3))
        }

        if trimmedQuery.isEmpty {
            return allItems.map(\.candidate)
        }

        var matched: [(candidate: Candidate, score: Int, sourceOrder: Int, originalIndex: Int)] = []
        for (idx, item) in allItems.enumerated() {
            let titleScore = rankScore(query: trimmedQuery, candidateName: item.candidate.title)
            let subScore = rankScore(query: trimmedQuery, candidateName: item.candidate.subtitle).map { max(1, $0 - 120) }
            let best = max(titleScore ?? -1, subScore ?? -1)
            guard best >= 0 else { continue }
            let updated = Candidate(
                id: item.candidate.id,
                title: item.candidate.title,
                subtitle: item.candidate.subtitle,
                completionPath: item.candidate.completionPath,
                icon: item.candidate.icon,
                badge: item.candidate.badge,
                score: best,
                destination: item.candidate.destination,
                source: item.candidate.source
            )
            matched.append((updated, best, item.sourceOrder, idx))
        }

        matched.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            if lhs.sourceOrder != rhs.sourceOrder {
                return lhs.sourceOrder < rhs.sourceOrder
            }
            return lhs.originalIndex < rhs.originalIndex
        }
        return matched.map(\.candidate)
    }
}
