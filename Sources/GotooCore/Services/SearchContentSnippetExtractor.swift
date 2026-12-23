import Foundation
import PDFKit
import UniformTypeIdentifiers

public enum SearchContentSnippetExtractor {
    public static let maxTextBytes = 256 * 1024
    public static let maxPDFPages = 20
    public static let maxSnippetLength = 140
    public static let leadingContextLength = 42
    public static let defaultBatchLimit = 50

    public static func positiveTextTerms(from query: SearchQuery) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []
        for group in query.orGroups {
            for term in group {
                if case .text(let needle, let negated) = term, !negated {
                    let trimmed = needle.trimmingCharacters(in: .whitespacesAndNewlines)
                    let key = trimmed.lowercased()
                    if !trimmed.isEmpty && seen.insert(key).inserted {
                        terms.append(trimmed)
                    }
                }
            }
        }
        return terms
    }

    public static func shouldSkipURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return true }
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isPackageKey,
            .volumeIsLocalKey,
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return true
        }
        if values.isDirectory == true || values.isPackage == true {
            return true
        }
        if values.volumeIsLocal == false {
            return true
        }
        if values.isUbiquitousItem == true {
            if let status = values.ubiquitousItemDownloadingStatus,
                status == .notDownloaded
            {
                return true
            }
        }
        return false
    }

    public static func extractSnippet(
        from url: URL,
        terms: [String],
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> SearchContentSnippet? {
        if isCancelled?() == true { return nil }
        let normalizedTerms =
            terms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !normalizedTerms.isEmpty else { return nil }
        guard !shouldSkipURL(url) else { return nil }

        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            return extractPDFSnippet(from: url, terms: normalizedTerms, isCancelled: isCancelled)
        }
        return extractTextSnippet(from: url, terms: normalizedTerms, isCancelled: isCancelled)
    }

    public static func extractSnippets(
        for entries: [FileEntry],
        terms: [String],
        maxEntries: Int = defaultBatchLimit,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> [URL: SearchContentSnippet] {
        guard !terms.isEmpty, maxEntries > 0 else { return [:] }
        var snippets: [URL: SearchContentSnippet] = [:]
        var scanned = 0
        for entry in entries {
            if isCancelled?() == true { break }
            if scanned >= maxEntries { break }
            if entry.isDirectory || entry.isRemote { continue }
            if case .cloudOnly = entry.cloudSyncState { continue }
            scanned += 1
            if let snippet = extractSnippet(from: entry.url, terms: terms, isCancelled: isCancelled) {
                snippets[entry.url] = snippet
            }
        }
        return snippets
    }

    public static func makeSnippet(from rawText: String, terms: [String]) -> SearchContentSnippet? {
        guard !rawText.isEmpty else { return nil }

        var earliestMatch: (range: Range<String.Index>, term: String)?
        for term in terms {
            if let range = rawText.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
                if let current = earliestMatch {
                    if range.lowerBound < current.range.lowerBound {
                        earliestMatch = (range, term)
                    }
                } else {
                    earliestMatch = (range, term)
                }
            }
        }

        guard let match = earliestMatch else { return nil }

        let windowStart =
            rawText.index(
                match.range.lowerBound,
                offsetBy: -leadingContextLength,
                limitedBy: rawText.startIndex
            ) ?? rawText.startIndex
        let trailingBudget = max(40, maxSnippetLength - leadingContextLength)
        let windowEnd =
            rawText.index(
                match.range.upperBound,
                offsetBy: trailingBudget,
                limitedBy: rawText.endIndex
            ) ?? rawText.endIndex

        let hasLeadingEllipsis = windowStart > rawText.startIndex
        let hasTrailingEllipsis = windowEnd < rawText.endIndex

        let prefixRaw = collapseWhitespace(String(rawText[windowStart..<match.range.lowerBound]))
        let matchedRaw = collapseWhitespace(String(rawText[match.range]))
        let suffixRaw = collapseWhitespace(String(rawText[match.range.upperBound..<windowEnd]))

        guard !matchedRaw.isEmpty else { return nil }

        var result = ""
        if hasLeadingEllipsis {
            result += "…"
        }
        let trimmedPrefix = hasLeadingEllipsis ? prefixRaw.trimmingLeadingSpaces() : prefixRaw.trimmingCharacters(in: .whitespaces)
        result += trimmedPrefix
        if !trimmedPrefix.isEmpty && !trimmedPrefix.hasSuffix(" ") && rawText[windowStart..<match.range.lowerBound].last?.isWhitespace == true {
            result += " "
        }

        let matchStartUTF16 = result.utf16.count
        result += matchedRaw
        let matchLengthUTF16 = matchedRaw.utf16.count

        if !suffixRaw.isEmpty {
            if !result.hasSuffix(" ") && rawText[match.range.upperBound..<windowEnd].first?.isWhitespace == true {
                result += " "
            }
            let trimmedSuffix = hasTrailingEllipsis ? suffixRaw.trimmingTrailingSpaces() : suffixRaw.trimmingCharacters(in: .whitespaces)
            result += trimmedSuffix
        }
        if hasTrailingEllipsis {
            result += "…"
        }

        let finalText = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalText.isEmpty else { return nil }

        let leadingTrimCount = result.prefix(while: { $0.isWhitespace }).utf16.count
        let adjustedStart = max(0, matchStartUTF16 - leadingTrimCount)
        let maxLen = max(0, finalText.utf16.count - adjustedStart)
        let clampedLength = min(matchLengthUTF16, maxLen)
        guard clampedLength > 0 else { return nil }

        return SearchContentSnippet(
            text: finalText,
            matchRange: NSRange(location: adjustedStart, length: clampedLength),
            matchedTerm: match.term
        )
    }

    private static func isReadableTextFile(_ url: URL) -> Bool {
        if FileService.isLikelyTextPreview(for: url) {
            return true
        }
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty, let utType = UTType(filenameExtension: ext) {
            if utType.conforms(to: .text) || utType.conforms(to: .sourceCode) || utType.conforms(to: .plainText) {
                return true
            }
            if utType.conforms(to: .image) || utType.conforms(to: .movie) || utType.conforms(to: .audio)
                || utType.conforms(to: .archive) || utType.conforms(to: .executable)
            {
                return false
            }
        }
        return false
    }

    private static func extractTextSnippet(
        from url: URL,
        terms: [String],
        isCancelled: (@Sendable () -> Bool)?
    ) -> SearchContentSnippet? {
        guard isReadableTextFile(url) else { return nil }
        if isCancelled?() == true { return nil }

        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }

        guard let data = try? handle.read(upToCount: maxTextBytes) else {
            return nil
        }
        guard !data.isEmpty, !data.contains(0) else { return nil }
        if isCancelled?() == true { return nil }

        var decoded: String?
        for drop in 0..<min(4, data.count) {
            let slice = drop == 0 ? data : data.dropLast(drop)
            if let text = String(data: slice, encoding: .utf8) {
                decoded = text
                break
            }
        }
        if decoded == nil {
            decoded = String(data: data, encoding: .isoLatin1)
        }
        guard let text = decoded else { return nil }
        return makeSnippet(from: text, terms: terms)
    }

    private static func extractPDFSnippet(
        from url: URL,
        terms: [String],
        isCancelled: (@Sendable () -> Bool)?
    ) -> SearchContentSnippet? {
        if isCancelled?() == true { return nil }
        guard let document = PDFDocument(url: url) else { return nil }
        let pageLimit = min(document.pageCount, maxPDFPages)
        for pageIndex in 0..<pageLimit {
            if isCancelled?() == true { return nil }
            guard let pageText = document.page(at: pageIndex)?.string, !pageText.isEmpty else {
                continue
            }
            if let snippet = makeSnippet(from: pageText, terms: terms) {
                return snippet
            }
        }
        return nil
    }

    private static func collapseWhitespace(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count)
        var lastWasSpace = false
        for scalar in input.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !lastWasSpace {
                    out.append(" ")
                    lastWasSpace = true
                }
            } else {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }
        return out
    }
}

private extension String {
    func trimmingLeadingSpaces() -> String {
        var idx = startIndex
        while idx < endIndex && self[idx].isWhitespace {
            idx = index(after: idx)
        }
        return String(self[idx...])
    }

    func trimmingTrailingSpaces() -> String {
        var idx = endIndex
        while idx > startIndex {
            let prev = index(before: idx)
            if self[prev].isWhitespace {
                idx = prev
            } else {
                break
            }
        }
        return String(self[..<idx])
    }
}
