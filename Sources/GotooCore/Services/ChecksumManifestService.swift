import Foundation

/// Supported checksum algorithms for batch hashing and manifest verification.
public enum ChecksumAlgorithm: String, CaseIterable, Sendable, Equatable, Hashable {
    case md5
    case sha1
    case sha256
    case sha384
    case sha512
    case crc32

    public var displayName: String {
        switch self {
        case .md5: return "MD5"
        case .sha1: return "SHA-1"
        case .sha256: return "SHA-256"
        case .sha384: return "SHA-384"
        case .sha512: return "SHA-512"
        case .crc32: return "CRC32"
        }
    }

    public var expectedHexLength: Int {
        switch self {
        case .md5: return 32
        case .sha1: return 40
        case .sha256: return 64
        case .sha384: return 96
        case .sha512: return 128
        case .crc32: return 8
        }
    }

    public var defaultManifestFileName: String {
        switch self {
        case .md5: return "MD5SUMS"
        case .sha1: return "SHA1SUMS"
        case .sha256: return "SHA256SUMS"
        case .sha384: return "SHA384SUMS"
        case .sha512: return "SHA512SUMS"
        case .crc32: return "checksums.sfv"
        }
    }

    public func digest(from result: FileHashResult) -> String {
        switch self {
        case .md5: return result.md5
        case .sha1: return result.sha1
        case .sha256: return result.sha256
        case .sha384: return result.sha384
        case .sha512: return result.sha512
        case .crc32: return result.crc32
        }
    }

    public static func inferred(fromDigestLength length: Int) -> ChecksumAlgorithm? {
        switch length {
        case 8: return .crc32
        case 32: return .md5
        case 40: return .sha1
        case 64: return .sha256
        case 96: return .sha384
        case 128: return .sha512
        default: return nil
        }
    }

    public static func inferred(fromBSDTag rawTag: String) -> ChecksumAlgorithm? {
        let normalized =
            rawTag
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        switch normalized {
        case "MD5": return .md5
        case "SHA1", "SHA": return .sha1
        case "SHA256": return .sha256
        case "SHA384": return .sha384
        case "SHA512": return .sha512
        case "CRC32", "SFV": return .crc32
        default: return nil
        }
    }

    public static func inferred(fromFileName fileName: String) -> ChecksumAlgorithm? {
        let base = (fileName as NSString).lastPathComponent
        let lower = base.lowercased()
        let ext = (lower as NSString).pathExtension

        switch ext {
        case "sfv": return .crc32
        case "md5", "md5sum", "md5sums": return .md5
        case "sha1", "sha1sum", "sha1sums": return .sha1
        case "sha256", "sha256sum", "sha256sums": return .sha256
        case "sha384", "sha384sum", "sha384sums": return .sha384
        case "sha512", "sha512sum", "sha512sums": return .sha512
        default: break
        }

        let stripped = lower.hasSuffix(".txt") ? String(lower.dropLast(4)) : lower
        if stripped.contains("sha512") { return .sha512 }
        if stripped.contains("sha384") { return .sha384 }
        if stripped.contains("sha256") { return .sha256 }
        if stripped.contains("sha1") { return .sha1 }
        if stripped.contains("md5") { return .md5 }
        if stripped.contains("sfv") || stripped.contains("crc32") { return .crc32 }
        return nil
    }
}

/// Security and validation errors for manifest entry paths.
public enum ChecksumManifestPathError: Error, Equatable, Sendable {
    case emptyPath
    case absolutePath
    case parentTraversal
    case escapesRootDirectory
    case invalidCharacter

    public var localizedReason: String {
        switch self {
        case .emptyPath:
            return GotooL10n.text(
                "fileTools.hash.manifestError.emptyPath",
                defaultValue: "Manifest entry has an empty file path"
            )
        case .absolutePath:
            return GotooL10n.text(
                "fileTools.hash.manifestError.absolutePath",
                defaultValue: "Blocked unsafe absolute path in manifest"
            )
        case .parentTraversal:
            return GotooL10n.text(
                "fileTools.hash.manifestError.parentTraversal",
                defaultValue: "Blocked unsafe parent-directory traversal (..) in manifest"
            )
        case .escapesRootDirectory:
            return GotooL10n.text(
                "fileTools.hash.manifestError.escapesRoot",
                defaultValue: "Blocked path escaping manifest directory"
            )
        case .invalidCharacter:
            return GotooL10n.text(
                "fileTools.hash.manifestError.invalidCharacter",
                defaultValue: "Blocked invalid path character in manifest"
            )
        }
    }
}

/// A single parsed line from a checksum manifest file.
public struct ChecksumManifestEntry: Sendable, Equatable {
    public let lineNumber: Int
    public let relativePath: String
    public let expectedDigest: String
    public let algorithm: ChecksumAlgorithm
    public let isBinaryMode: Bool
    public let pathError: ChecksumManifestPathError?

    public init(
        lineNumber: Int,
        relativePath: String,
        expectedDigest: String,
        algorithm: ChecksumAlgorithm,
        isBinaryMode: Bool = false,
        pathError: ChecksumManifestPathError? = nil
    ) {
        self.lineNumber = lineNumber
        self.relativePath = relativePath
        self.expectedDigest = expectedDigest
        self.algorithm = algorithm
        self.isBinaryMode = isBinaryMode
        self.pathError = pathError
    }
}

/// Result of parsing a checksum manifest file.
public struct ParsedChecksumManifest: Sendable, Equatable {
    public let entries: [ChecksumManifestEntry]
    public let primaryAlgorithm: ChecksumAlgorithm?
    public let skippedLineCount: Int

    public init(
        entries: [ChecksumManifestEntry],
        primaryAlgorithm: ChecksumAlgorithm?,
        skippedLineCount: Int
    ) {
        self.entries = entries
        self.primaryAlgorithm = primaryAlgorithm
        self.skippedLineCount = skippedLineCount
    }
}

/// Pure Swift checksum manifest parser, validator, and formatter supporting
/// GNU coreutils (`SHA256SUMS`, `.sha256`, `.sha1`, `.md5`), BSD checksum lines,
/// and `.sfv` CRC32 manifests.
public enum ChecksumManifestService {

    private static let recognizedExtensions: Set<String> = [
        "sha256",
        "sha256sum",
        "sha256sums",
        "sha1",
        "sha1sum",
        "sha1sums",
        "sha384",
        "sha384sum",
        "sha384sums",
        "sha512",
        "sha512sum",
        "sha512sums",
        "md5",
        "md5sum",
        "md5sums",
        "sfv",
    ]

    private static let recognizedBaseNames: Set<String> = [
        "sha256sums",
        "sha512sums",
        "sha384sums",
        "sha1sums",
        "md5sums",
        "checksums",
        "shasums",
        "shasums256",
        "shasums512",
    ]

    /// Returns `true` when `url` matches a well-known checksum manifest filename or extension.
    public static func isRecognizedManifestURL(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        guard !name.isEmpty else { return false }
        let ext = url.pathExtension.lowercased()
        if recognizedExtensions.contains(ext) {
            return true
        }
        let stem = name.hasSuffix(".txt") ? String(name.dropLast(4)) : name
        if recognizedBaseNames.contains(stem) {
            return true
        }
        return false
    }

    /// Validates a manifest path lexically and returns a normalized relative POSIX path,
    /// or a `ChecksumManifestPathError` if the path attempts traversal or escapes the root.
    public static func validateRelativePath(_ rawPath: String) -> Result<String, ChecksumManifestPathError> {
        guard !rawPath.isEmpty else { return .failure(.emptyPath) }
        if rawPath.contains("\0") || rawPath.contains("\r") || rawPath.contains("\n") {
            return .failure(.invalidCharacter)
        }

        // Reject Unix absolute paths, home-relative paths, UNC paths, and Windows drive paths.
        if rawPath.hasPrefix("/") || rawPath.hasPrefix("\\") || rawPath.hasPrefix("~") {
            return .failure(.absolutePath)
        }
        if rawPath.count >= 2 {
            let chars = Array(rawPath)
            if chars[1] == ":" && chars[0].isASCII && chars[0].isLetter {
                return .failure(.absolutePath)
            }
        }

        // Normalize Windows separators to POSIX for traversal inspection.
        let normalizedSeparators = rawPath.replacingOccurrences(of: "\\", with: "/")
        let rawComponents = normalizedSeparators.split(separator: "/", omittingEmptySubsequences: false)
        var cleanedComponents: [String] = []
        for component in rawComponents {
            let part = String(component)
            if part.isEmpty || part == "." {
                continue
            }
            if part == ".." {
                return .failure(.parentTraversal)
            }
            cleanedComponents.append(part)
        }

        guard !cleanedComponents.isEmpty else {
            return .failure(.emptyPath)
        }
        return .success(cleanedComponents.joined(separator: "/"))
    }

    /// Resolves a manifest entry relative to `rootURL`, verifying both lexical safety
    /// and canonical containment inside `rootURL` (blocking symlink escapes).
    public static func resolveEntryURL(
        relativePath: String,
        rootURL: URL
    ) -> Result<URL, ChecksumManifestPathError> {
        let canonicalRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        return resolveEntryURL(relativePath: relativePath, canonicalRootURL: canonicalRoot)
    }

    /// Resolves a manifest entry relative to a pre-canonicalized `canonicalRootURL`,
    /// verifying both lexical safety and canonical containment inside `canonicalRootURL`
    /// without re-resolving symlinks on the root directory for every entry.
    public static func resolveEntryURL(
        relativePath: String,
        canonicalRootURL: URL
    ) -> Result<URL, ChecksumManifestPathError> {
        let validated: String
        switch validateRelativePath(relativePath) {
        case .success(let clean):
            validated = clean
        case .failure(let error):
            return .failure(error)
        }

        let canonicalRoot = canonicalRootURL.standardizedFileURL
        let rootPath = canonicalRoot.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        var candidate = canonicalRoot
        for component in validated.split(separator: "/") {
            candidate.appendPathComponent(String(component), isDirectory: false)
        }

        let lexicalPath = candidate.standardizedFileURL.path
        guard lexicalPath.hasPrefix(rootPrefix) else {
            return .failure(.escapesRootDirectory)
        }

        // If the target (or any parent symlink) exists on disk, ensure its resolved path
        // also stays strictly inside the manifest root directory.
        let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL.path
        guard resolvedCandidate.hasPrefix(rootPrefix) else {
            return .failure(.escapesRootDirectory)
        }

        return .success(candidate)
    }

    /// Parses a GNU coreutils, BSD, or SFV checksum manifest string into structured entries.
    public static func parse(
        contents: String,
        fileName: String? = nil,
        defaultAlgorithm: ChecksumAlgorithm? = nil
    ) -> ParsedChecksumManifest {
        let inferredFileAlgo = fileName.flatMap { ChecksumAlgorithm.inferred(fromFileName: $0) }
        let fallbackAlgo = inferredFileAlgo ?? defaultAlgorithm
        let isSFVFile = fileName?.lowercased().hasSuffix(".sfv") == true || fallbackAlgo == .crc32

        let strippedContents = contents.hasPrefix("\u{FEFF}") ? String(contents.dropFirst()) : contents
        let lines = strippedContents.components(separatedBy: .newlines)

        var entries: [ChecksumManifestEntry] = []
        var skipped = 0

        for (index, rawLine) in lines.enumerated() {
            let lineNumber = index + 1
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                continue
            }
            if trimmed.hasPrefix("#") || trimmed.hasPrefix(";") {
                skipped += 1
                continue
            }

            if let entry = parseBSDLine(trimmed, lineNumber: lineNumber) {
                entries.append(entry)
            } else if isSFVFile, let entry = parseSFVLine(trimmed, lineNumber: lineNumber) {
                entries.append(entry)
            } else if let entry = parseGNULine(trimmed, lineNumber: lineNumber, fallbackAlgorithm: fallbackAlgo) {
                entries.append(entry)
            } else if !isSFVFile, let entry = parseSFVLine(trimmed, lineNumber: lineNumber) {
                entries.append(entry)
            } else {
                skipped += 1
            }
        }

        let primaryAlgorithm = entries.first?.algorithm ?? fallbackAlgo
        return ParsedChecksumManifest(
            entries: entries,
            primaryAlgorithm: primaryAlgorithm,
            skippedLineCount: skipped
        )
    }

    /// Formats computed checksums as a standard GNU coreutils manifest (or SFV for CRC32).
    public static func formatManifest(
        entries: [(relativePath: String, digest: String)],
        algorithm: ChecksumAlgorithm
    ) -> String {
        guard !entries.isEmpty else { return "" }
        var lines: [String] = []
        lines.reserveCapacity(entries.count)
        for item in entries {
            let path = item.relativePath
            let digest = item.digest.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty, !digest.isEmpty else { continue }
            switch algorithm {
            case .crc32:
                lines.append("\(path) \(digest.uppercased())")
            case .md5, .sha1, .sha256, .sha384, .sha512:
                let needsEscape = path.contains("\\") || path.contains("\n")
                if needsEscape {
                    let escaped =
                        path
                        .replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "\n", with: "\\n")
                    lines.append("\\\(digest.lowercased())  \(escaped)")
                } else {
                    lines.append("\(digest.lowercased())  \(path)")
                }
            }
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Line Parsers

    private static func parseBSDLine(_ line: String, lineNumber: Int) -> ChecksumManifestEntry? {
        // Format: ALGO (path/to/file) = <hex>
        guard let openParen = line.firstIndex(of: "("),
            let eqRange = line.range(of: ") =", options: .backwards)
        else {
            return nil
        }
        guard openParen < eqRange.lowerBound else { return nil }

        let tag = String(line[..<openParen]).trimmingCharacters(in: .whitespaces)
        guard let algo = ChecksumAlgorithm.inferred(fromBSDTag: tag) else { return nil }

        let pathStart = line.index(after: openParen)
        let rawPath = String(line[pathStart..<eqRange.lowerBound])
        let digest = String(line[eqRange.upperBound...]).trimmingCharacters(in: .whitespaces).lowercased()

        guard isValidHex(digest), digest.count == algo.expectedHexLength else {
            return nil
        }

        return makeEntry(
            lineNumber: lineNumber,
            rawPath: rawPath,
            expectedDigest: digest,
            algorithm: algo,
            isBinaryMode: false
        )
    }

    private static func parseGNULine(
        _ line: String,
        lineNumber: Int,
        fallbackAlgorithm: ChecksumAlgorithm?
    ) -> ChecksumManifestEntry? {
        // GNU coreutils lines may start with `\` when the filename contains escaped backslashes or newlines.
        let escapedMode = line.hasPrefix("\\")
        let working = escapedMode ? String(line.dropFirst()) : line

        guard let firstSpace = working.firstIndex(where: { $0 == " " || $0 == "\t" }) else {
            return nil
        }
        let digest = String(working[..<firstSpace]).lowercased()
        guard isValidHex(digest) else { return nil }

        let algo: ChecksumAlgorithm
        if let inferred = ChecksumAlgorithm.inferred(fromDigestLength: digest.count) {
            algo = inferred
        } else if let fallbackAlgorithm, digest.count == fallbackAlgorithm.expectedHexLength {
            algo = fallbackAlgorithm
        } else {
            return nil
        }

        let remainder = working[working.index(after: firstSpace)...]
        guard !remainder.isEmpty else { return nil }

        var isBinaryMode = false
        var pathSubstring: Substring
        if remainder.hasPrefix("*") {
            isBinaryMode = true
            pathSubstring = remainder.dropFirst()
        } else if remainder.hasPrefix(" ") {
            pathSubstring = remainder.dropFirst()
        } else {
            pathSubstring = remainder
        }

        var rawPath = String(pathSubstring)
        if escapedMode {
            rawPath = unescapeGNUPath(rawPath)
        }

        return makeEntry(
            lineNumber: lineNumber,
            rawPath: rawPath,
            expectedDigest: digest,
            algorithm: algo,
            isBinaryMode: isBinaryMode
        )
    }

    private static func parseSFVLine(_ line: String, lineNumber: Int) -> ChecksumManifestEntry? {
        // Format: <path with optional spaces> <8 hex chars>
        guard let lastWhitespace = line.lastIndex(where: { $0 == " " || $0 == "\t" }) else {
            return nil
        }
        let digest = String(line[line.index(after: lastWhitespace)...]).lowercased()
        guard digest.count == 8, isValidHex(digest) else {
            return nil
        }
        let rawPath = String(line[..<lastWhitespace]).trimmingCharacters(in: .whitespaces)
        guard !rawPath.isEmpty else { return nil }

        return makeEntry(
            lineNumber: lineNumber,
            rawPath: rawPath,
            expectedDigest: digest,
            algorithm: .crc32,
            isBinaryMode: false
        )
    }

    private static func makeEntry(
        lineNumber: Int,
        rawPath: String,
        expectedDigest: String,
        algorithm: ChecksumAlgorithm,
        isBinaryMode: Bool
    ) -> ChecksumManifestEntry {
        switch validateRelativePath(rawPath) {
        case .success(let normalized):
            return ChecksumManifestEntry(
                lineNumber: lineNumber,
                relativePath: normalized,
                expectedDigest: expectedDigest,
                algorithm: algorithm,
                isBinaryMode: isBinaryMode,
                pathError: nil
            )
        case .failure(let error):
            return ChecksumManifestEntry(
                lineNumber: lineNumber,
                relativePath: rawPath,
                expectedDigest: expectedDigest,
                algorithm: algorithm,
                isBinaryMode: isBinaryMode,
                pathError: error
            )
        }
    }

    private static func isValidHex(_ string: String) -> Bool {
        guard !string.isEmpty else { return false }
        for scalar in string.unicodeScalars {
            let isDigit = scalar.value >= 48 && scalar.value <= 57
            let isLowerHex = scalar.value >= 97 && scalar.value <= 102
            let isUpperHex = scalar.value >= 65 && scalar.value <= 70
            if !(isDigit || isLowerHex || isUpperHex) {
                return false
            }
        }
        return true
    }

    private static func unescapeGNUPath(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(raw.count)
        var iterator = raw.makeIterator()
        while let ch = iterator.next() {
            if ch == "\\", let next = iterator.next() {
                switch next {
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "\\": result.append("\\")
                default:
                    result.append("\\")
                    result.append(next)
                }
            } else {
                result.append(ch)
            }
        }
        return result
    }
}
