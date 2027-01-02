import CryptoKit
import Darwin
import Foundation
import os

public enum FileDiffService {

    public enum LineEnding: String, Equatable, Sendable {
        case lf = "\n"
        case crlf = "\r\n"
        case cr = "\r"
    }

    public struct TextFileFormat: Equatable, Sendable {
        public let lineEnding: LineEnding
        public let hasTrailingNewline: Bool

        public init(
            lineEnding: LineEnding = .lf,
            hasTrailingNewline: Bool = true
        ) {
            self.lineEnding = lineEnding
            self.hasTrailingNewline = hasTrailingNewline
        }
    }

    public enum MergeDirection: Equatable, Sendable {
        case leftToRight
        case rightToLeft
    }

    public enum SaveError: Error, Equatable, Sendable, LocalizedError {
        case externalModificationDetected(currentModificationDate: Date?)
        case readOnlyFile
        case encodingFailed
        case writeFailed(String)

        public var errorDescription: String? {
            switch self {
            case .externalModificationDetected:
                return GotooL10n.text(
                    "fileDiff.error.externalModification",
                    defaultValue: "The file was modified on disk by another application."
                )
            case .readOnlyFile:
                return GotooL10n.text(
                    "fileDiff.error.readOnly",
                    defaultValue: "This file is read-only and cannot be saved."
                )
            case .encodingFailed:
                return GotooL10n.text(
                    "fileDiff.error.encodingFailed",
                    defaultValue: "Unable to encode text as UTF-8."
                )
            case .writeFailed(let detail):
                return detail
            }
        }
    }

    public struct SavedFileInfo: Equatable, Sendable {
        public let fileSizeBytes: Int64
        public let modificationDate: Date?
        public let posixPermissions: UInt16

        public init(
            fileSizeBytes: Int64,
            modificationDate: Date?,
            posixPermissions: UInt16
        ) {
            self.fileSizeBytes = fileSizeBytes
            self.modificationDate = modificationDate
            self.posixPermissions = posixPermissions
        }
    }

    public struct Options: Equatable, Sendable {
        public var ignoreWhitespace: Bool
        public var ignoreCase: Bool
        public var maxTextFileBytes: Int
        public var maxLineCount: Int
        public var binaryProbeBytes: Int
        public var maxIntraLineLength: Int
        public var includeIntraLineHighlights: Bool
        public var computeTextSHA256: Bool

        public init(
            ignoreWhitespace: Bool = false,
            ignoreCase: Bool = false,
            maxTextFileBytes: Int = 2 * 1024 * 1024,
            maxLineCount: Int = 20_000,
            binaryProbeBytes: Int = 8 * 1024,
            maxIntraLineLength: Int = 1_000,
            includeIntraLineHighlights: Bool = true,
            computeTextSHA256: Bool = false
        ) {
            self.ignoreWhitespace = ignoreWhitespace
            self.ignoreCase = ignoreCase
            self.maxTextFileBytes = maxTextFileBytes
            self.maxLineCount = maxLineCount
            self.binaryProbeBytes = binaryProbeBytes
            self.maxIntraLineLength = maxIntraLineLength
            self.includeIntraLineHighlights = includeIntraLineHighlights
            self.computeTextSHA256 = computeTextSHA256
        }
    }

    public struct FileMetadata: Equatable, Sendable {
        public let url: URL
        public let fileName: String
        public let fileSizeBytes: Int64
        public let modificationDate: Date?
        public let sha256: String
        public let isReadOnly: Bool
        public let posixPermissions: UInt16?
        public let textFormat: TextFileFormat

        public init(
            url: URL,
            fileName: String? = nil,
            fileSizeBytes: Int64,
            modificationDate: Date? = nil,
            sha256: String = "",
            isReadOnly: Bool = false,
            posixPermissions: UInt16? = nil,
            textFormat: TextFileFormat = TextFileFormat()
        ) {
            self.url = url
            self.fileName = fileName ?? url.lastPathComponent
            self.fileSizeBytes = fileSizeBytes
            self.modificationDate = modificationDate
            self.sha256 = sha256
            self.isReadOnly = isReadOnly
            self.posixPermissions = posixPermissions
            self.textFormat = textFormat
        }
    }

    public struct IntraLineSpan: Equatable, Sendable {
        public let location: Int
        public let length: Int

        public init(location: Int, length: Int) {
            self.location = location
            self.length = length
        }

        public var nsRange: NSRange {
            NSRange(location: location, length: length)
        }
    }

    public enum SideBySideRowKind: Equatable, Sendable {
        case unchanged
        case added
        case removed
        case modified
    }

    public struct SideBySideRow: Equatable, Sendable {
        public let id: Int
        public let kind: SideBySideRowKind
        public let leftLineNumber: Int?
        public let rightLineNumber: Int?
        public let leftText: String?
        public let rightText: String?
        public let leftHighlights: [IntraLineSpan]
        public let rightHighlights: [IntraLineSpan]
        public let hunkIndex: Int?

        public init(
            id: Int,
            kind: SideBySideRowKind,
            leftLineNumber: Int?,
            rightLineNumber: Int?,
            leftText: String?,
            rightText: String?,
            leftHighlights: [IntraLineSpan] = [],
            rightHighlights: [IntraLineSpan] = [],
            hunkIndex: Int? = nil
        ) {
            self.id = id
            self.kind = kind
            self.leftLineNumber = leftLineNumber
            self.rightLineNumber = rightLineNumber
            self.leftText = leftText
            self.rightText = rightText
            self.leftHighlights = leftHighlights
            self.rightHighlights = rightHighlights
            self.hunkIndex = hunkIndex
        }
    }

    public enum UnifiedRowKind: Equatable, Sendable {
        case context
        case added
        case removed
    }

    public struct UnifiedDiffRow: Equatable, Sendable {
        public let id: Int
        public let kind: UnifiedRowKind
        public let leftLineNumber: Int?
        public let rightLineNumber: Int?
        public let text: String
        public let highlights: [IntraLineSpan]
        public let hunkIndex: Int?

        public init(
            id: Int,
            kind: UnifiedRowKind,
            leftLineNumber: Int?,
            rightLineNumber: Int?,
            text: String,
            highlights: [IntraLineSpan] = [],
            hunkIndex: Int? = nil
        ) {
            self.id = id
            self.kind = kind
            self.leftLineNumber = leftLineNumber
            self.rightLineNumber = rightLineNumber
            self.text = text
            self.highlights = highlights
            self.hunkIndex = hunkIndex
        }
    }

    public struct DiffHunk: Equatable, Sendable {
        public let index: Int
        public let sideBySideRowRange: Range<Int>
        public let unifiedRowRange: Range<Int>
        public let leftLineRange: Range<Int>
        public let rightLineRange: Range<Int>
        public let addedCount: Int
        public let removedCount: Int

        public init(
            index: Int,
            sideBySideRowRange: Range<Int>,
            unifiedRowRange: Range<Int>,
            leftLineRange: Range<Int> = 0..<0,
            rightLineRange: Range<Int> = 0..<0,
            addedCount: Int,
            removedCount: Int
        ) {
            self.index = index
            self.sideBySideRowRange = sideBySideRowRange
            self.unifiedRowRange = unifiedRowRange
            self.leftLineRange = leftLineRange
            self.rightLineRange = rightLineRange
            self.addedCount = addedCount
            self.removedCount = removedCount
        }
    }

    public struct DiffStats: Equatable, Sendable {
        public let addedLines: Int
        public let removedLines: Int
        public let modifiedRows: Int
        public let unchangedLines: Int
        public let hunkCount: Int

        public init(
            addedLines: Int,
            removedLines: Int,
            modifiedRows: Int,
            unchangedLines: Int,
            hunkCount: Int
        ) {
            self.addedLines = addedLines
            self.removedLines = removedLines
            self.modifiedRows = modifiedRows
            self.unchangedLines = unchangedLines
            self.hunkCount = hunkCount
        }
    }

    public struct TextDiffDocument: Equatable, Sendable {
        public let left: FileMetadata
        public let right: FileMetadata
        public let ignoreWhitespace: Bool
        public let ignoreCase: Bool
        public let sideBySideRows: [SideBySideRow]
        public let unifiedRows: [UnifiedDiffRow]
        public let hunks: [DiffHunk]
        public let stats: DiffStats

        public var isIdentical: Bool {
            hunks.isEmpty
        }

        public init(
            left: FileMetadata,
            right: FileMetadata,
            ignoreWhitespace: Bool,
            ignoreCase: Bool = false,
            sideBySideRows: [SideBySideRow],
            unifiedRows: [UnifiedDiffRow],
            hunks: [DiffHunk],
            stats: DiffStats
        ) {
            self.left = left
            self.right = right
            self.ignoreWhitespace = ignoreWhitespace
            self.ignoreCase = ignoreCase
            self.sideBySideRows = sideBySideRows
            self.unifiedRows = unifiedRows
            self.hunks = hunks
            self.stats = stats
        }
    }

    public enum BinaryFallbackReason: Equatable, Sendable {
        case binaryContent
        case nonUTF8Encoding
        case fileTooLarge(limitBytes: Int)
        case tooManyLines(limitLines: Int)
    }

    public struct BinaryDiffSummary: Equatable, Sendable {
        public let left: FileMetadata
        public let right: FileMetadata
        public let reason: BinaryFallbackReason
        public let areIdentical: Bool
        public let firstDifferingByteOffset: Int64?

        public init(
            left: FileMetadata,
            right: FileMetadata,
            reason: BinaryFallbackReason,
            areIdentical: Bool,
            firstDifferingByteOffset: Int64?
        ) {
            self.left = left
            self.right = right
            self.reason = reason
            self.areIdentical = areIdentical
            self.firstDifferingByteOffset = firstDifferingByteOffset
        }
    }

    public enum DiffResult: Equatable, Sendable {
        case text(TextDiffDocument)
        case binary(BinaryDiffSummary)
    }

    private enum EditOp {
        case unchanged(leftIndex: Int, rightIndex: Int)
        case removed(leftIndex: Int)
        case inserted(rightIndex: Int)
    }

    private static let streamChunkSize = 256 * 1024

    public static func computeDiff(
        leftURL: URL,
        rightURL: URL,
        options: Options = Options()
    ) async throws -> DiffResult {
        if Task.isCancelled {
            throw CancellationError()
        }
        let taskCancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
                try computeDiffSync(
                    leftURL: leftURL,
                    rightURL: rightURL,
                    options: options,
                    isCancelled: { taskCancelled.withLock { $0 } }
                )
            }
        } onCancel: {
            taskCancelled.withLock { $0 = true }
        }
    }

    public static func computeDiffSync(
        leftURL: URL,
        rightURL: URL,
        options: Options = Options(),
        isCancelled: () -> Bool = { false }
    ) throws -> DiffResult {
        try checkCancelled(isCancelled)

        let leftInfo = try readBasicFileInfo(at: leftURL)
        let rightInfo = try readBasicFileInfo(at: rightURL)

        let maxBytes = Int64(max(1, options.maxTextFileBytes))
        if leftInfo.size > maxBytes || rightInfo.size > maxBytes {
            return try .binary(
                buildBinarySummary(
                    leftURL: leftURL,
                    rightURL: rightURL,
                    leftInfo: leftInfo,
                    rightInfo: rightInfo,
                    reason: .fileTooLarge(limitBytes: options.maxTextFileBytes),
                    isCancelled: isCancelled
                )
            )
        }

        try checkCancelled(isCancelled)
        let leftData = try Data(contentsOf: leftURL, options: [.mappedIfSafe])
        try checkCancelled(isCancelled)
        let rightData = try Data(contentsOf: rightURL, options: [.mappedIfSafe])
        try checkCancelled(isCancelled)

        if isLikelyBinary(leftData, probeBytes: options.binaryProbeBytes)
            || isLikelyBinary(rightData, probeBytes: options.binaryProbeBytes)
        {
            return try .binary(
                buildBinarySummaryFromData(
                    leftURL: leftURL,
                    rightURL: rightURL,
                    leftData: leftData,
                    rightData: rightData,
                    leftInfo: leftInfo,
                    rightInfo: rightInfo,
                    reason: .binaryContent,
                    isCancelled: isCancelled
                )
            )
        }

        guard let leftText = String(data: leftData, encoding: .utf8),
            let rightText = String(data: rightData, encoding: .utf8)
        else {
            return try .binary(
                buildBinarySummaryFromData(
                    leftURL: leftURL,
                    rightURL: rightURL,
                    leftData: leftData,
                    rightData: rightData,
                    leftInfo: leftInfo,
                    rightInfo: rightInfo,
                    reason: .nonUTF8Encoding,
                    isCancelled: isCancelled
                )
            )
        }

        let leftLines = splitLines(leftText)
        let rightLines = splitLines(rightText)
        if leftLines.count > options.maxLineCount || rightLines.count > options.maxLineCount {
            return try .binary(
                buildBinarySummaryFromData(
                    leftURL: leftURL,
                    rightURL: rightURL,
                    leftData: leftData,
                    rightData: rightData,
                    leftInfo: leftInfo,
                    rightInfo: rightInfo,
                    reason: .tooManyLines(limitLines: options.maxLineCount),
                    isCancelled: isCancelled
                )
            )
        }

        try checkCancelled(isCancelled)

        let leftSHA: String
        let rightSHA: String
        if options.computeTextSHA256 {
            leftSHA = sha256Hex(of: leftData)
            try checkCancelled(isCancelled)
            rightSHA = sha256Hex(of: rightData)
            try checkCancelled(isCancelled)
        } else {
            leftSHA = ""
            rightSHA = ""
        }

        let leftFormat = detectTextFormat(leftText)
        let rightFormat = detectTextFormat(rightText)
        let leftMetadata = FileMetadata(
            url: leftURL,
            fileName: leftURL.lastPathComponent,
            fileSizeBytes: Int64(leftData.count),
            modificationDate: leftInfo.modificationDate,
            sha256: leftSHA,
            isReadOnly: leftInfo.isReadOnly,
            posixPermissions: leftInfo.posixPermissions,
            textFormat: leftFormat
        )
        let rightMetadata = FileMetadata(
            url: rightURL,
            fileName: rightURL.lastPathComponent,
            fileSizeBytes: Int64(rightData.count),
            modificationDate: rightInfo.modificationDate,
            sha256: rightSHA,
            isReadOnly: rightInfo.isReadOnly,
            posixPermissions: rightInfo.posixPermissions,
            textFormat: rightFormat
        )

        let document = try computeTextDiff(
            leftLines: leftLines,
            rightLines: rightLines,
            leftMetadata: leftMetadata,
            rightMetadata: rightMetadata,
            options: options,
            isCancelled: isCancelled
        )
        return .text(document)
    }

    public static func computeTextDiff(
        leftText: String,
        rightText: String,
        leftMetadata: FileMetadata,
        rightMetadata: FileMetadata,
        options: Options = Options()
    ) -> TextDiffDocument {
        let leftLines = splitLines(leftText)
        let rightLines = splitLines(rightText)
        return computeTextDiffImpl(
            leftLines: leftLines,
            rightLines: rightLines,
            leftMetadata: leftMetadata,
            rightMetadata: rightMetadata,
            options: options,
            checkCancellation: {}
        )
    }

    internal static func computeTextDiff(
        leftLines: [String],
        rightLines: [String],
        leftMetadata: FileMetadata,
        rightMetadata: FileMetadata,
        options: Options = Options(),
        isCancelled: () -> Bool = { false }
    ) throws -> TextDiffDocument {
        try computeTextDiffImpl(
            leftLines: leftLines,
            rightLines: rightLines,
            leftMetadata: leftMetadata,
            rightMetadata: rightMetadata,
            options: options,
            checkCancellation: { try checkCancelled(isCancelled) }
        )
    }

    public static func detectTextFormat(_ text: String) -> TextFileFormat {
        guard !text.isEmpty else {
            return TextFileFormat(lineEnding: .lf, hasTrailingNewline: false)
        }
        var detectedEnding: LineEnding = .lf
        for ch in text {
            if ch == "\r\n" {
                detectedEnding = .crlf
                break
            } else if ch == "\n" {
                detectedEnding = .lf
                break
            } else if ch == "\r" {
                detectedEnding = .cr
                break
            }
        }
        let lastByte = text.utf8.last
        let hasTrailing = (lastByte == 0x0A || lastByte == 0x0D)
        return TextFileFormat(lineEnding: detectedEnding, hasTrailingNewline: hasTrailing)
    }

    public static func joinLines(_ lines: [String], format: TextFileFormat = TextFileFormat()) -> String {
        guard !lines.isEmpty else { return "" }
        let joined = lines.joined(separator: format.lineEnding.rawValue)
        if format.hasTrailingNewline {
            return joined + format.lineEnding.rawValue
        }
        return joined
    }

    public static func applyHunk(
        _ hunk: DiffHunk,
        direction: MergeDirection,
        leftLines: [String],
        rightLines: [String]
    ) -> (leftLines: [String], rightLines: [String]) {
        let clampedLeftLower = max(0, min(hunk.leftLineRange.lowerBound, leftLines.count))
        let clampedLeftUpper = max(clampedLeftLower, min(hunk.leftLineRange.upperBound, leftLines.count))
        let clampedRightLower = max(0, min(hunk.rightLineRange.lowerBound, rightLines.count))
        let clampedRightUpper = max(clampedRightLower, min(hunk.rightLineRange.upperBound, rightLines.count))

        let leftRange = clampedLeftLower..<clampedLeftUpper
        let rightRange = clampedRightLower..<clampedRightUpper

        switch direction {
        case .leftToRight:
            var updatedRight = rightLines
            updatedRight.replaceSubrange(rightRange, with: leftLines[leftRange])
            return (leftLines, updatedRight)
        case .rightToLeft:
            var updatedLeft = leftLines
            updatedLeft.replaceSubrange(leftRange, with: rightLines[rightRange])
            return (updatedLeft, rightLines)
        }
    }

    public static func replaceLine(
        at lineIndex: Int,
        with newText: String,
        in lines: [String]
    ) -> [String] {
        guard lines.indices.contains(lineIndex) else { return lines }
        let sanitized =
            newText
            .replacingOccurrences(of: "\r\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        var updated = lines
        updated[lineIndex] = sanitized
        return updated
    }

    public static func extractLines(from document: TextDiffDocument) -> (leftLines: [String], rightLines: [String]) {
        var leftLines: [String] = []
        var rightLines: [String] = []
        leftLines.reserveCapacity(document.sideBySideRows.count)
        rightLines.reserveCapacity(document.sideBySideRows.count)
        for row in document.sideBySideRows {
            if let leftText = row.leftText {
                leftLines.append(leftText)
            }
            if let rightText = row.rightText {
                rightLines.append(rightText)
            }
        }
        return (leftLines, rightLines)
    }

    @discardableResult
    public static func saveLines(
        _ lines: [String],
        format: TextFileFormat,
        to url: URL,
        expectedModificationDate: Date?,
        permissions: UInt16? = nil,
        forceOverwrite: Bool = false
    ) throws -> SavedFileInfo {
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: url.path) else {
            throw SaveError.readOnlyFile
        }

        let currentAttrs = try? fm.attributesOfItem(atPath: url.path)
        if !forceOverwrite,
            let expectedModificationDate,
            let currentDate = currentAttrs?[.modificationDate] as? Date,
            abs(currentDate.timeIntervalSince(expectedModificationDate)) > 0.5
        {
            throw SaveError.externalModificationDetected(currentModificationDate: currentDate)
        }

        let diskPermissions = (currentAttrs?[.posixPermissions] as? NSNumber)?.uint16Value
        let resolvedPermissions = permissions ?? diskPermissions ?? 0o644

        let serialized = joinLines(lines, format: format)
        guard let data = serialized.data(using: .utf8) else {
            throw SaveError.encodingFailed
        }

        do {
            try POSIXRegularFileIO.atomicWriteRegularFile(
                data: data,
                to: url,
                permissions: mode_t(resolvedPermissions),
                tempFilePrefix: ".gotoo-diff-save-"
            )
        } catch {
            throw SaveError.writeFailed(error.localizedDescription)
        }

        let updatedAttrs = try? fm.attributesOfItem(atPath: url.path)
        let updatedDate = updatedAttrs?[.modificationDate] as? Date
        return SavedFileInfo(
            fileSizeBytes: Int64(data.count),
            modificationDate: updatedDate,
            posixPermissions: resolvedPermissions
        )
    }

    internal static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let normalized =
            text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if normalized.hasSuffix("\n"), !lines.isEmpty {
            lines.removeLast()
        }
        return lines
    }

    internal static func normalizeWhitespaceKey(_ line: String) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "" }
        var result = ""
        result.reserveCapacity(trimmed.count)
        var previousWasSpace = false
        for ch in trimmed {
            if ch.isWhitespace {
                if !previousWasSpace {
                    result.append(" ")
                    previousWasSpace = true
                }
            } else {
                result.append(ch)
                previousWasSpace = false
            }
        }
        return result
    }

    internal static func isLikelyBinary(_ data: Data, probeBytes: Int = 8 * 1024) -> Bool {
        let limit = min(data.count, max(1, probeBytes))
        guard limit > 0 else { return false }
        var controlCount = 0
        for byte in data.prefix(limit) {
            if byte == 0 {
                return true
            }
            if byte < 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D && byte != 0x0C {
                controlCount += 1
            }
        }
        return Double(controlCount) / Double(limit) > 0.10
    }

    internal static func computeIntraLineSpans(
        left: String,
        right: String,
        maxLength: Int = 1_000,
        ignoreCase: Bool = false
    ) -> (left: [IntraLineSpan], right: [IntraLineSpan]) {
        if ignoreCase {
            guard left.lowercased() != right.lowercased() else { return ([], []) }
        } else {
            guard left != right else { return ([], []) }
        }
        let leftChars = Array(left)
        let rightChars = Array(right)
        guard leftChars.count <= maxLength && rightChars.count <= maxLength else {
            return ([], [])
        }

        let diff: CollectionDifference<Character>
        if ignoreCase {
            diff = rightChars.difference(from: leftChars) { lhs, rhs in
                lhs.lowercased() == rhs.lowercased()
            }
        } else {
            diff = rightChars.difference(from: leftChars)
        }
        var removedCharIndices: [Int] = []
        var insertedCharIndices: [Int] = []
        for change in diff {
            switch change {
            case .remove(let offset, _, _):
                removedCharIndices.append(offset)
            case .insert(let offset, _, _):
                insertedCharIndices.append(offset)
            }
        }
        removedCharIndices.sort()
        insertedCharIndices.sort()

        let leftSpans = utf16Spans(for: removedCharIndices, in: leftChars)
        let rightSpans = utf16Spans(for: insertedCharIndices, in: rightChars)
        return (leftSpans, rightSpans)
    }

    private static func utf16Spans(for charIndices: [Int], in chars: [Character]) -> [IntraLineSpan] {
        guard !charIndices.isEmpty else { return [] }
        var utf16Offsets: [Int] = []
        utf16Offsets.reserveCapacity(chars.count + 1)
        var running = 0
        for ch in chars {
            utf16Offsets.append(running)
            running += ch.utf16.count
        }
        utf16Offsets.append(running)

        var spans: [IntraLineSpan] = []
        for idx in charIndices {
            guard idx >= 0 && idx < chars.count else { continue }
            let loc = utf16Offsets[idx]
            let len = utf16Offsets[idx + 1] - loc
            guard len > 0 else { continue }
            if let last = spans.last, last.location + last.length == loc {
                spans[spans.count - 1] = IntraLineSpan(location: last.location, length: last.length + len)
            } else {
                spans.append(IntraLineSpan(location: loc, length: len))
            }
        }
        return spans
    }

    private static func comparisonKey(
        for line: String,
        ignoreWhitespace: Bool,
        ignoreCase: Bool
    ) -> String {
        let wsNormalized = ignoreWhitespace ? normalizeWhitespaceKey(line) : line
        return ignoreCase ? wsNormalized.lowercased() : wsNormalized
    }

    private static func computeTextDiffImpl(
        leftLines: [String],
        rightLines: [String],
        leftMetadata: FileMetadata,
        rightMetadata: FileMetadata,
        options: Options,
        checkCancellation: () throws -> Void
    ) rethrows -> TextDiffDocument {
        try checkCancellation()

        let leftKeys: [String]
        let rightKeys: [String]
        if options.ignoreWhitespace || options.ignoreCase {
            var normalizedLeft: [String] = []
            normalizedLeft.reserveCapacity(leftLines.count)
            for (index, line) in leftLines.enumerated() {
                if index & 0xFF == 0 {
                    try checkCancellation()
                }
                normalizedLeft.append(
                    comparisonKey(
                        for: line,
                        ignoreWhitespace: options.ignoreWhitespace,
                        ignoreCase: options.ignoreCase
                    )
                )
            }
            leftKeys = normalizedLeft

            var normalizedRight: [String] = []
            normalizedRight.reserveCapacity(rightLines.count)
            for (index, line) in rightLines.enumerated() {
                if index & 0xFF == 0 {
                    try checkCancellation()
                }
                normalizedRight.append(
                    comparisonKey(
                        for: line,
                        ignoreWhitespace: options.ignoreWhitespace,
                        ignoreCase: options.ignoreCase
                    )
                )
            }
            rightKeys = normalizedRight
        } else {
            leftKeys = leftLines
            rightKeys = rightLines
        }

        try checkCancellation()

        var prefixCount = 0
        let minLineCount = min(leftKeys.count, rightKeys.count)
        while prefixCount < minLineCount && leftKeys[prefixCount] == rightKeys[prefixCount] {
            if prefixCount & 0xFF == 0 {
                try checkCancellation()
            }
            prefixCount += 1
        }

        var suffixCount = 0
        let remainingMin = min(leftKeys.count - prefixCount, rightKeys.count - prefixCount)
        while suffixCount < remainingMin
            && leftKeys[leftKeys.count - 1 - suffixCount] == rightKeys[rightKeys.count - 1 - suffixCount]
        {
            if suffixCount & 0xFF == 0 {
                try checkCancellation()
            }
            suffixCount += 1
        }

        try checkCancellation()

        let leftMidEnd = leftKeys.count - suffixCount
        let rightMidEnd = rightKeys.count - suffixCount

        var removedLeftIndices = Set<Int>()
        var insertedRightIndices = Set<Int>()
        if prefixCount < leftMidEnd || prefixCount < rightMidEnd {
            if prefixCount == leftMidEnd {
                insertedRightIndices.reserveCapacity(rightMidEnd - prefixCount)
                for idx in prefixCount..<rightMidEnd {
                    if (idx - prefixCount) & 0xFF == 0 {
                        try checkCancellation()
                    }
                    insertedRightIndices.insert(idx)
                }
            } else if prefixCount == rightMidEnd {
                removedLeftIndices.reserveCapacity(leftMidEnd - prefixCount)
                for idx in prefixCount..<leftMidEnd {
                    if (idx - prefixCount) & 0xFF == 0 {
                        try checkCancellation()
                    }
                    removedLeftIndices.insert(idx)
                }
            } else {
                let leftMiddle = leftKeys[prefixCount..<leftMidEnd]
                let rightMiddle = rightKeys[prefixCount..<rightMidEnd]
                let difference = rightMiddle.difference(from: leftMiddle)
                try checkCancellation()

                var changeStep = 0
                for change in difference.removals {
                    if changeStep & 0xFF == 0 {
                        try checkCancellation()
                    }
                    changeStep += 1
                    if case .remove(let offset, _, _) = change {
                        removedLeftIndices.insert(prefixCount + offset)
                    }
                }
                for change in difference.insertions {
                    if changeStep & 0xFF == 0 {
                        try checkCancellation()
                    }
                    changeStep += 1
                    if case .insert(let offset, _, _) = change {
                        insertedRightIndices.insert(prefixCount + offset)
                    }
                }
            }
        }

        var ops: [EditOp] = []
        ops.reserveCapacity(max(leftLines.count, rightLines.count))
        var li = 0
        var ri = 0
        var opStep = 0
        while li < leftLines.count || ri < rightLines.count {
            if opStep & 0xFF == 0 {
                try checkCancellation()
            }
            opStep += 1

            if li < leftLines.count, removedLeftIndices.contains(li) {
                ops.append(.removed(leftIndex: li))
                li += 1
            } else if ri < rightLines.count, insertedRightIndices.contains(ri) {
                ops.append(.inserted(rightIndex: ri))
                ri += 1
            } else if li < leftLines.count && ri < rightLines.count {
                ops.append(.unchanged(leftIndex: li, rightIndex: ri))
                li += 1
                ri += 1
            } else if li < leftLines.count {
                ops.append(.removed(leftIndex: li))
                li += 1
            } else {
                ops.append(.inserted(rightIndex: ri))
                ri += 1
            }
        }

        var sideBySideRows: [SideBySideRow] = []
        var unifiedRows: [UnifiedDiffRow] = []
        var hunks: [DiffHunk] = []
        var addedLines = 0
        var removedLines = 0
        var modifiedRows = 0
        var unchangedLines = 0

        var idx = 0
        var nextLeftLine = 0
        var nextRightLine = 0
        while idx < ops.count {
            if idx & 0xFF == 0 {
                try checkCancellation()
            }
            switch ops[idx] {
            case .unchanged(let leftIndex, let rightIndex):
                let text = leftLines[leftIndex]
                let rightText = rightLines[rightIndex]
                sideBySideRows.append(
                    SideBySideRow(
                        id: sideBySideRows.count,
                        kind: .unchanged,
                        leftLineNumber: leftIndex + 1,
                        rightLineNumber: rightIndex + 1,
                        leftText: text,
                        rightText: rightText
                    )
                )
                unifiedRows.append(
                    UnifiedDiffRow(
                        id: unifiedRows.count,
                        kind: .context,
                        leftLineNumber: leftIndex + 1,
                        rightLineNumber: rightIndex + 1,
                        text: rightText
                    )
                )
                unchangedLines += 1
                nextLeftLine = leftIndex + 1
                nextRightLine = rightIndex + 1
                idx += 1

            case .removed, .inserted:
                let hunkLeftStartFallback = nextLeftLine
                let hunkRightStartFallback = nextRightLine
                var blockRemoved: [Int] = []
                var blockInserted: [Int] = []
                while idx < ops.count {
                    if idx & 0xFF == 0 {
                        try checkCancellation()
                    }
                    switch ops[idx] {
                    case .removed(let leftIndex):
                        blockRemoved.append(leftIndex)
                        nextLeftLine = leftIndex + 1
                        idx += 1
                    case .inserted(let rightIndex):
                        blockInserted.append(rightIndex)
                        nextRightLine = rightIndex + 1
                        idx += 1
                    case .unchanged:
                        break
                    }
                    if idx < ops.count, case .unchanged = ops[idx] {
                        break
                    }
                }

                let hunkIndex = hunks.count
                let sbsStart = sideBySideRows.count
                let uniStart = unifiedRows.count
                let leftRangeStart = blockRemoved.first ?? hunkLeftStartFallback
                let leftRangeEnd = blockRemoved.last.map { $0 + 1 } ?? leftRangeStart
                let rightRangeStart = blockInserted.first ?? hunkRightStartFallback
                let rightRangeEnd = blockInserted.last.map { $0 + 1 } ?? rightRangeStart

                let pairedCount = min(blockRemoved.count, blockInserted.count)
                var pairedHighlights: [(left: [IntraLineSpan], right: [IntraLineSpan])] = []
                if options.includeIntraLineHighlights {
                    pairedHighlights.reserveCapacity(pairedCount)
                    for pairIdx in 0..<pairedCount {
                        if pairIdx & 0x3F == 0 {
                            try checkCancellation()
                        }
                        let spans = computeIntraLineSpans(
                            left: leftLines[blockRemoved[pairIdx]],
                            right: rightLines[blockInserted[pairIdx]],
                            maxLength: options.maxIntraLineLength,
                            ignoreCase: options.ignoreCase
                        )
                        pairedHighlights.append(spans)
                    }
                }

                let maxBlockRows = max(blockRemoved.count, blockInserted.count)
                for offset in 0..<maxBlockRows {
                    if offset & 0xFF == 0 {
                        try checkCancellation()
                    }
                    if offset < pairedCount {
                        let lIdx = blockRemoved[offset]
                        let rIdx = blockInserted[offset]
                        let leftSpans = options.includeIntraLineHighlights ? pairedHighlights[offset].left : []
                        let rightSpans = options.includeIntraLineHighlights ? pairedHighlights[offset].right : []
                        sideBySideRows.append(
                            SideBySideRow(
                                id: sideBySideRows.count,
                                kind: .modified,
                                leftLineNumber: lIdx + 1,
                                rightLineNumber: rIdx + 1,
                                leftText: leftLines[lIdx],
                                rightText: rightLines[rIdx],
                                leftHighlights: leftSpans,
                                rightHighlights: rightSpans,
                                hunkIndex: hunkIndex
                            )
                        )
                        modifiedRows += 1
                    } else if offset < blockRemoved.count {
                        let lIdx = blockRemoved[offset]
                        sideBySideRows.append(
                            SideBySideRow(
                                id: sideBySideRows.count,
                                kind: .removed,
                                leftLineNumber: lIdx + 1,
                                rightLineNumber: nil,
                                leftText: leftLines[lIdx],
                                rightText: nil,
                                hunkIndex: hunkIndex
                            )
                        )
                    } else {
                        let rIdx = blockInserted[offset]
                        sideBySideRows.append(
                            SideBySideRow(
                                id: sideBySideRows.count,
                                kind: .added,
                                leftLineNumber: nil,
                                rightLineNumber: rIdx + 1,
                                leftText: nil,
                                rightText: rightLines[rIdx],
                                hunkIndex: hunkIndex
                            )
                        )
                    }
                }

                for (offset, lIdx) in blockRemoved.enumerated() {
                    if offset & 0xFF == 0 {
                        try checkCancellation()
                    }
                    let spans =
                        (options.includeIntraLineHighlights && offset < pairedCount)
                        ? pairedHighlights[offset].left
                        : []
                    unifiedRows.append(
                        UnifiedDiffRow(
                            id: unifiedRows.count,
                            kind: .removed,
                            leftLineNumber: lIdx + 1,
                            rightLineNumber: nil,
                            text: leftLines[lIdx],
                            highlights: spans,
                            hunkIndex: hunkIndex
                        )
                    )
                }

                for (offset, rIdx) in blockInserted.enumerated() {
                    if offset & 0xFF == 0 {
                        try checkCancellation()
                    }
                    let spans =
                        (options.includeIntraLineHighlights && offset < pairedCount)
                        ? pairedHighlights[offset].right
                        : []
                    unifiedRows.append(
                        UnifiedDiffRow(
                            id: unifiedRows.count,
                            kind: .added,
                            leftLineNumber: nil,
                            rightLineNumber: rIdx + 1,
                            text: rightLines[rIdx],
                            highlights: spans,
                            hunkIndex: hunkIndex
                        )
                    )
                }

                removedLines += blockRemoved.count
                addedLines += blockInserted.count
                hunks.append(
                    DiffHunk(
                        index: hunkIndex,
                        sideBySideRowRange: sbsStart..<sideBySideRows.count,
                        unifiedRowRange: uniStart..<unifiedRows.count,
                        leftLineRange: leftRangeStart..<leftRangeEnd,
                        rightLineRange: rightRangeStart..<rightRangeEnd,
                        addedCount: blockInserted.count,
                        removedCount: blockRemoved.count
                    )
                )
            }
        }

        let stats = DiffStats(
            addedLines: addedLines,
            removedLines: removedLines,
            modifiedRows: modifiedRows,
            unchangedLines: unchangedLines,
            hunkCount: hunks.count
        )

        return TextDiffDocument(
            left: leftMetadata,
            right: rightMetadata,
            ignoreWhitespace: options.ignoreWhitespace,
            ignoreCase: options.ignoreCase,
            sideBySideRows: sideBySideRows,
            unifiedRows: unifiedRows,
            hunks: hunks,
            stats: stats
        )
    }

    private struct BasicFileInfo {
        let size: Int64
        let modificationDate: Date?
        let isReadOnly: Bool
        let posixPermissions: UInt16?
    }

    private static func readBasicFileInfo(at url: URL) throws -> BasicFileInfo {
        let fm = FileManager.default
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let modDate = attrs[.modificationDate] as? Date
        let isWritable = fm.isWritableFile(atPath: url.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.uint16Value
        return BasicFileInfo(
            size: size,
            modificationDate: modDate,
            isReadOnly: !isWritable,
            posixPermissions: perms
        )
    }

    private static func buildBinarySummaryFromData(
        leftURL: URL,
        rightURL: URL,
        leftData: Data,
        rightData: Data,
        leftInfo: BasicFileInfo,
        rightInfo: BasicFileInfo,
        reason: BinaryFallbackReason,
        isCancelled: () -> Bool
    ) throws -> BinaryDiffSummary {
        try checkCancelled(isCancelled)
        let leftSHA = sha256Hex(of: leftData)
        try checkCancelled(isCancelled)
        let rightSHA = sha256Hex(of: rightData)
        try checkCancelled(isCancelled)
        let firstDiffOffset = firstDifferingByteOffset(leftData: leftData, rightData: rightData)
        let identical = (firstDiffOffset == nil && leftData.count == rightData.count && leftSHA == rightSHA)
        return BinaryDiffSummary(
            left: FileMetadata(
                url: leftURL,
                fileName: leftURL.lastPathComponent,
                fileSizeBytes: Int64(leftData.count),
                modificationDate: leftInfo.modificationDate,
                sha256: leftSHA
            ),
            right: FileMetadata(
                url: rightURL,
                fileName: rightURL.lastPathComponent,
                fileSizeBytes: Int64(rightData.count),
                modificationDate: rightInfo.modificationDate,
                sha256: rightSHA
            ),
            reason: reason,
            areIdentical: identical,
            firstDifferingByteOffset: firstDiffOffset
        )
    }

    private static func buildBinarySummary(
        leftURL: URL,
        rightURL: URL,
        leftInfo: BasicFileInfo,
        rightInfo: BasicFileInfo,
        reason: BinaryFallbackReason,
        isCancelled: () -> Bool
    ) throws -> BinaryDiffSummary {
        try checkCancelled(isCancelled)
        let leftHandle = try FileHandle(forReadingFrom: leftURL)
        defer { try? leftHandle.close() }
        let rightHandle = try FileHandle(forReadingFrom: rightURL)
        defer { try? rightHandle.close() }

        var leftHasher = SHA256()
        var rightHasher = SHA256()
        var offset: Int64 = 0
        var firstDiff: Int64?

        while true {
            try checkCancelled(isCancelled)
            let leftChunk = try readFullChunk(from: leftHandle, maxBytes: streamChunkSize, isCancelled: isCancelled)
            let rightChunk = try readFullChunk(from: rightHandle, maxBytes: streamChunkSize, isCancelled: isCancelled)

            if leftChunk.isEmpty && rightChunk.isEmpty {
                break
            }
            if !leftChunk.isEmpty {
                leftHasher.update(data: leftChunk)
            }
            if !rightChunk.isEmpty {
                rightHasher.update(data: rightChunk)
            }

            if firstDiff == nil {
                if let localDiff = firstDifferingByteOffset(leftData: leftChunk, rightData: rightChunk) {
                    firstDiff = offset + localDiff
                }
            }
            offset += Int64(min(leftChunk.count, rightChunk.count))
        }

        let leftSHA = hexDigest(leftHasher.finalize())
        let rightSHA = hexDigest(rightHasher.finalize())
        let identical = (firstDiff == nil && leftInfo.size == rightInfo.size && leftSHA == rightSHA)

        return BinaryDiffSummary(
            left: FileMetadata(
                url: leftURL,
                fileName: leftURL.lastPathComponent,
                fileSizeBytes: leftInfo.size,
                modificationDate: leftInfo.modificationDate,
                sha256: leftSHA
            ),
            right: FileMetadata(
                url: rightURL,
                fileName: rightURL.lastPathComponent,
                fileSizeBytes: rightInfo.size,
                modificationDate: rightInfo.modificationDate,
                sha256: rightSHA
            ),
            reason: reason,
            areIdentical: identical,
            firstDifferingByteOffset: firstDiff
        )
    }

    private static func readFullChunk(
        from handle: FileHandle,
        maxBytes: Int,
        isCancelled: () -> Bool
    ) throws -> Data {
        try checkCancelled(isCancelled)
        guard var buffer = try handle.read(upToCount: maxBytes), !buffer.isEmpty else {
            return Data()
        }
        while buffer.count < maxBytes {
            try checkCancelled(isCancelled)
            let remaining = maxBytes - buffer.count
            guard let next = try handle.read(upToCount: remaining), !next.isEmpty else {
                break
            }
            buffer.append(next)
        }
        return buffer
    }

    internal static func firstDifferingByteOffset(leftData: Data, rightData: Data) -> Int64? {
        let minCount = min(leftData.count, rightData.count)
        let mismatchIndex: Int? = leftData.withUnsafeBytes { leftBuf in
            rightData.withUnsafeBytes { rightBuf in
                guard let lPtr = leftBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    let rPtr = rightBuf.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else {
                    return nil
                }
                for idx in 0..<minCount where lPtr[idx] != rPtr[idx] {
                    return idx
                }
                return nil
            }
        }
        if let mismatchIndex {
            return Int64(mismatchIndex)
        }
        if leftData.count != rightData.count {
            return Int64(minCount)
        }
        return nil
    }

    private static func sha256Hex(of data: Data) -> String {
        hexDigest(SHA256.hash(data: data))
    }

    private static func hexDigest(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func checkCancelled(_ isCancelled: () -> Bool) throws {
        if isCancelled() || Task.isCancelled {
            throw CancellationError()
        }
    }
}
