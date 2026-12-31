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

    public struct MissingSegmentDiagnosis: Sendable, Equatable, Hashable {
        public let existingParentURL: URL
        public let missingSegment: String
        public let remainingSubpath: String
        public let requestedURL: URL
        public let suggestedMatchURL: URL?
        public let canCreateFolder: Bool

        public init(
            existingParentURL: URL,
            missingSegment: String,
            remainingSubpath: String,
            requestedURL: URL,
            suggestedMatchURL: URL?,
            canCreateFolder: Bool
        ) {
            self.existingParentURL = existingParentURL
            self.missingSegment = missingSegment
            self.remainingSubpath = remainingSubpath
            self.requestedURL = requestedURL
            self.suggestedMatchURL = suggestedMatchURL
            self.canCreateFolder = canCreateFolder
        }
    }

    public enum DestinationValidation: Sendable, Equatable {
        case validDirectory(URL)
        case notFound(String, MissingSegmentDiagnosis?)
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

    /// Computes the optimal string alignment (Damerau-Levenshtein) edit distance between two strings,
    /// treating insertions, deletions, substitutions, and adjacent transpositions as cost 1.
    public static func damerauLevenshteinDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs.lowercased())
        let b = Array(rhs.lowercased())
        let m = a.count
        let n = b.count
        if m == 0 { return n }
        if n == 0 { return m }

        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in 0...m {
            dp[i][0] = i
        }
        for j in 0...n {
            dp[0][j] = j
        }

        for i in 1...m {
            for j in 1...n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var best = min(
                    dp[i - 1][j] + 1,
                    min(dp[i][j - 1] + 1, dp[i - 1][j - 1] + cost)
                )
                if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                    best = min(best, dp[i - 2][j - 2] + 1)
                }
                dp[i][j] = best
            }
        }
        return dp[m][n]
    }

    /// Diagnoses the first missing path segment for a local path off `@MainActor` via `BlockingIOExecutor`,
    /// finding the closest sibling directory match with Damerau-Levenshtein distance and checking whether
    /// the missing folder can be created.
    public static func diagnoseMissingLocalPath(
        for rawInput: String,
        baseDirectory: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        showHiddenFiles: Bool = false
    ) async -> MissingSegmentDiagnosis? {
        if Task.isCancelled { return nil }
        let parsed = parsePathInput(rawInput, baseDirectory: baseDirectory, homeDirectory: homeDirectory)
        let targetURL = parsed.resolvedTargetURL.standardizedFileURL
        let cancelledFlag = OSAllocatedUnfairLock(initialState: false)

        return await withTaskCancellationHandler {
            await BlockingIOExecutor.run(qos: .userInitiated) {
                diagnoseMissingLocalPathSync(
                    targetURL: targetURL,
                    showHiddenFiles: showHiddenFiles,
                    isCancelled: { cancelledFlag.withLock { $0 } }
                )
            }
        } onCancel: {
            cancelledFlag.withLock { $0 = true }
        }
    }

    /// Creates a missing local directory (including intermediate directories) off `@MainActor`
    /// via `BlockingIOExecutor`.
    public static func createMissingDirectory(at url: URL) async throws -> URL {
        let target = url.standardizedFileURL
        return try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            return target
        }
    }

    /// Validates whether a manually entered local path exists and points to a directory,
    /// executed off `@MainActor` via `BlockingIOExecutor`.
    public static func validateLocalDestination(
        for rawInput: String,
        baseDirectory: URL? = nil,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        showHiddenFiles: Bool = false
    ) async -> DestinationValidation {
        let parsed = parsePathInput(rawInput, baseDirectory: baseDirectory, homeDirectory: homeDirectory)
        let targetURL = parsed.resolvedTargetURL.standardizedFileURL
        let displayPath = formatPath(targetURL, homeDirectory: homeDirectory, preferTilde: parsed.hadTilde, appendTrailingSlash: false)
        let cancelledFlag = OSAllocatedUnfairLock(initialState: false)

        return await withTaskCancellationHandler {
            await BlockingIOExecutor.run(qos: .userInitiated) {
                var isDir: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir)
                if !exists {
                    let diagnosis = diagnoseMissingLocalPathSync(
                        targetURL: targetURL,
                        showHiddenFiles: showHiddenFiles,
                        isCancelled: { cancelledFlag.withLock { $0 } }
                    )
                    return .notFound(displayPath, diagnosis)
                }
                if !isDir.boolValue {
                    return .notADirectory(targetURL)
                }
                return .validDirectory(targetURL)
            }
        } onCancel: {
            cancelledFlag.withLock { $0 = true }
        }
    }

    private static func diagnoseMissingLocalPathSync(
        targetURL: URL,
        showHiddenFiles: Bool,
        isCancelled: () -> Bool
    ) -> MissingSegmentDiagnosis? {
        guard !isCancelled() else { return nil }
        let fm = FileManager.default
        let stdTarget = targetURL.standardizedFileURL
        let rawComponents = stdTarget.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard !rawComponents.isEmpty else { return nil }

        var currentDir = URL(fileURLWithPath: "/", isDirectory: true)
        for (index, segment) in rawComponents.enumerated() {
            if isCancelled() { return nil }
            let nextURL = currentDir.appendingPathComponent(segment).standardizedFileURL
            var isDir: ObjCBool = false
            let exists = fm.fileExists(atPath: nextURL.path, isDirectory: &isDir)

            if exists && isDir.boolValue {
                currentDir = nextURL
                continue
            }

            let remaining = rawComponents.dropFirst(index + 1).joined(separator: "/")

            if exists && !isDir.boolValue {
                // Target itself is a regular file (handled as .notADirectory), not a missing path.
                guard !remaining.isEmpty else { return nil }
                // A regular file blocks an intermediate path segment: cannot create a folder here,
                // though a sibling directory with a similar name may still be suggested.
                let suggested = findBestSiblingDirectoryMatch(
                    for: segment,
                    in: currentDir,
                    remainingSubpath: remaining,
                    showHiddenFiles: showHiddenFiles,
                    isCancelled: isCancelled
                )
                return MissingSegmentDiagnosis(
                    existingParentURL: currentDir,
                    missingSegment: segment,
                    remainingSubpath: remaining,
                    requestedURL: stdTarget,
                    suggestedMatchURL: suggested,
                    canCreateFolder: false
                )
            }

            // First missing segment found.
            let canCreate =
                !segment.isEmpty
                && segment != "."
                && segment != ".."
                && fm.isWritableFile(atPath: currentDir.path)
            let suggested = findBestSiblingDirectoryMatch(
                for: segment,
                in: currentDir,
                remainingSubpath: remaining,
                showHiddenFiles: showHiddenFiles,
                isCancelled: isCancelled
            )
            return MissingSegmentDiagnosis(
                existingParentURL: currentDir,
                missingSegment: segment,
                remainingSubpath: remaining,
                requestedURL: stdTarget,
                suggestedMatchURL: suggested,
                canCreateFolder: canCreate
            )
        }

        return nil
    }

    private static func findBestSiblingDirectoryMatch(
        for missingSegment: String,
        in parentDirectory: URL,
        remainingSubpath: String,
        showHiddenFiles: Bool,
        isCancelled: () -> Bool
    ) -> URL? {
        guard !missingSegment.isEmpty, !isCancelled() else { return nil }
        let fm = FileManager.default
        let includeHidden = shouldIncludeHiddenEntries(querySegment: missingSegment, showHiddenFiles: showHiddenFiles)
        let options: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
        guard
            let entries = try? fm.contentsOfDirectory(
                at: parentDirectory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey],
                options: options
            )
        else {
            return nil
        }

        let lowerQuery = missingSegment.lowercased()
        let queryCount = lowerQuery.count
        let maxDistance: Int
        if queryCount <= 2 {
            maxDistance = 1
        } else if queryCount <= 5 {
            maxDistance = 2
        } else if queryCount <= 9 {
            maxDistance = 3
        } else {
            maxDistance = max(3, min(4, queryCount / 3))
        }

        struct CandidateMatch {
            let url: URL
            let name: String
            let distance: Int
            let sharesPrefix: Bool
            let lengthDiff: Int
        }

        var best: CandidateMatch?

        for entry in entries {
            if isCancelled() { return nil }
            let name = entry.lastPathComponent
            if !includeHidden && name.hasPrefix(".") {
                continue
            }

            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let isDirectory: Bool
            if values?.isDirectory == true {
                isDirectory = true
            } else if values?.isSymbolicLink == true {
                var targetIsDir: ObjCBool = false
                isDirectory = fm.fileExists(atPath: entry.path, isDirectory: &targetIsDir) && targetIsDir.boolValue
            } else {
                isDirectory = false
            }
            guard isDirectory else { continue }

            let lowerName = name.lowercased()
            if queryCount <= 2 && lowerName.count < 2 {
                continue
            }
            let distance = damerauLevenshteinDistance(lowerQuery, lowerName)
            guard distance > 0, distance <= maxDistance, distance < max(queryCount, lowerName.count) else {
                continue
            }

            let sharesPrefix = lowerName.first == lowerQuery.first
            let lengthDiff = abs(lowerName.count - queryCount)
            let candidate = CandidateMatch(
                url: entry.standardizedFileURL,
                name: name,
                distance: distance,
                sharesPrefix: sharesPrefix,
                lengthDiff: lengthDiff
            )

            if let currentBest = best {
                if candidate.distance != currentBest.distance {
                    if candidate.distance < currentBest.distance {
                        best = candidate
                    }
                } else if candidate.sharesPrefix != currentBest.sharesPrefix {
                    if candidate.sharesPrefix {
                        best = candidate
                    }
                } else if candidate.lengthDiff != currentBest.lengthDiff {
                    if candidate.lengthDiff < currentBest.lengthDiff {
                        best = candidate
                    }
                } else if candidate.name.localizedStandardCompare(currentBest.name) == .orderedAscending {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }

        guard let matched = best else { return nil }
        if remainingSubpath.isEmpty {
            return matched.url
        }
        return matched.url.appendingPathComponent(remainingSubpath).standardizedFileURL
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
