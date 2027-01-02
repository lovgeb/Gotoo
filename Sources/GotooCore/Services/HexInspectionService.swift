import Darwin
import Foundation
import os

/// Shared hex inspection formatting, offset parsing, cancellable chunked byte search,
/// binary diff excerpt loading, and bounded page caching backed by safe POSIX range reads.
public enum HexInspectionService {

    public static let defaultPageSize: Int = 64 * 1024
    public static let defaultSearchChunkSize: Int = 256 * 1024
    public static let defaultMaxCachedPages: Int = 64  // 4 MiB ceiling (< 16 MiB peak RAM budget)

    public enum SearchMode: String, Equatable, Sendable {
        case hex
        case utf8
    }

    public struct FormattedRow: Equatable, Sendable {
        public let offset: Int64
        public let offsetText: String
        public let bytes: [UInt8]
        public let bytesPerRow: Int
        public let hexText: String
        public let asciiText: String

        public init(
            offset: Int64,
            offsetText: String,
            bytes: [UInt8],
            bytesPerRow: Int,
            hexText: String,
            asciiText: String
        ) {
            self.offset = offset
            self.offsetText = offsetText
            self.bytes = bytes
            self.bytesPerRow = bytesPerRow
            self.hexText = hexText
            self.asciiText = asciiText
        }
    }

    public struct BinaryDiffExcerptRow: Equatable, Sendable {
        public let offset: Int64
        public let leftBytes: [UInt8]
        public let rightBytes: [UInt8]
        public let differingByteIndices: Set<Int>

        public init(
            offset: Int64,
            leftBytes: [UInt8],
            rightBytes: [UInt8],
            differingByteIndices: Set<Int>
        ) {
            self.offset = offset
            self.leftBytes = leftBytes
            self.rightBytes = rightBytes
            self.differingByteIndices = differingByteIndices
        }
    }

    public struct BinaryDiffExcerpt: Equatable, Sendable {
        public let startOffset: Int64
        public let firstDifferingOffset: Int64
        public let bytesPerRow: Int
        public let rows: [BinaryDiffExcerptRow]

        public init(
            startOffset: Int64,
            firstDifferingOffset: Int64,
            bytesPerRow: Int,
            rows: [BinaryDiffExcerptRow]
        ) {
            self.startOffset = startOffset
            self.firstDifferingOffset = firstDifferingOffset
            self.bytesPerRow = bytesPerRow
            self.rows = rows
        }
    }

    // MARK: - Formatting

    /// Formats a single hex row of 8 or 16 bytes with offset, grouped hex pairs, and printable ASCII.
    public static func formatRow(
        bytes: ArraySlice<UInt8>,
        baseOffset: Int64,
        bytesPerRow: Int = 16,
        uppercaseHex: Bool = true,
        offsetHexDigits: Int = 8,
        insertEightByteGroupGap: Bool = true
    ) -> FormattedRow {
        let clampedWidth = bytesPerRow == 8 ? 8 : 16
        let rowBytes = Array(bytes.prefix(clampedWidth))
        let hexFormat = uppercaseHex ? "%02X" : "%02x"
        let offsetFormat = uppercaseHex ? "%0\(max(4, offsetHexDigits))llX" : "%0\(max(4, offsetHexDigits))llx"

        var hexString = ""
        hexString.reserveCapacity(clampedWidth * 3 + 2)
        var asciiChars = ""
        asciiChars.reserveCapacity(clampedWidth)

        for idx in 0..<clampedWidth {
            if idx > 0 {
                if insertEightByteGroupGap && clampedWidth == 16 && idx == 8 {
                    hexString.append("  ")
                } else {
                    hexString.append(" ")
                }
            }
            if idx < rowBytes.count {
                let b = rowBytes[idx]
                hexString.append(String(format: hexFormat, b))
                if b >= 0x20 && b <= 0x7E {
                    asciiChars.append(Character(UnicodeScalar(b)))
                } else {
                    asciiChars.append(".")
                }
            } else {
                hexString.append("  ")
            }
        }

        let offsetText = String(format: offsetFormat, max(0, baseOffset))
        return FormattedRow(
            offset: max(0, baseOffset),
            offsetText: offsetText,
            bytes: rowBytes,
            bytesPerRow: clampedWidth,
            hexText: hexString,
            asciiText: asciiChars
        )
    }

    /// Formats a buffer of bytes into 8-byte or 16-byte rows starting at `baseOffset`.
    public static func formatRows(
        data: Data,
        baseOffset: Int64 = 0,
        bytesPerRow: Int = 16,
        uppercaseHex: Bool = true,
        offsetHexDigits: Int = 8,
        insertEightByteGroupGap: Bool = true
    ) -> [FormattedRow] {
        let clampedWidth = bytesPerRow == 8 ? 8 : 16
        let byteArray = Array(data)
        guard !byteArray.isEmpty else { return [] }

        var rows: [FormattedRow] = []
        rows.reserveCapacity((byteArray.count + clampedWidth - 1) / clampedWidth)
        var index = 0
        while index < byteArray.count {
            let end = min(index + clampedWidth, byteArray.count)
            let row = formatRow(
                bytes: byteArray[index..<end],
                baseOffset: baseOffset + Int64(index),
                bytesPerRow: clampedWidth,
                uppercaseHex: uppercaseHex,
                offsetHexDigits: offsetHexDigits,
                insertEightByteGroupGap: insertEightByteGroupGap
            )
            rows.append(row)
            index += clampedWidth
        }
        return rows
    }

    /// Formats a multi-line hex dump string (shared with `ExtendedAttributesService`).
    public static func formatHexDump(
        _ bytes: Data,
        totalByteCount: Int,
        bytesPerRow: Int = 16,
        uppercaseHex: Bool = false,
        offsetHexDigits: Int = 4,
        insertEightByteGroupGap: Bool = false
    ) -> String {
        let rows = formatRows(
            data: bytes,
            baseOffset: 0,
            bytesPerRow: bytesPerRow,
            uppercaseHex: uppercaseHex,
            offsetHexDigits: offsetHexDigits,
            insertEightByteGroupGap: insertEightByteGroupGap
        )
        var lines = rows.map { "\($0.offsetText)  \($0.hexText)  |\($0.asciiText)|" }
        if totalByteCount > bytes.count {
            lines.append("… (showing first \(bytes.count) of \(totalByteCount) bytes)")
        }
        return lines.joined(separator: "\n")
    }

    /// Formats selected bytes as clean space-separated hexadecimal tokens (e.g. `4D 5A 90 00`).
    public static func formatHexSelection(_ bytes: [UInt8], uppercase: Bool = true) -> String {
        let format = uppercase ? "%02X" : "%02x"
        return bytes.map { String(format: format, $0) }.joined(separator: " ")
    }

    /// Formats selected bytes as printable ASCII characters with `.` for non-printable bytes.
    public static func formatASCIISelection(_ bytes: [UInt8]) -> String {
        var result = ""
        result.reserveCapacity(bytes.count)
        for b in bytes {
            if b >= 0x20 && b <= 0x7E {
                result.append(Character(UnicodeScalar(b)))
            } else {
                result.append(".")
            }
        }
        return result
    }

    /// Computes the minimum hex digit width needed to display offsets up to `fileSize`.
    public static func offsetHexDigits(forFileSize fileSize: Int64) -> Int {
        guard fileSize > 0xFFFF_FFFF else { return 8 }
        let hexLen = String(max(0, fileSize - 1), radix: 16).count
        return max(8, hexLen)
    }

    // MARK: - Offset & Search Parsing

    /// Parses a jump-to-offset string in hex (`0x...` / `0X...`) or decimal format.
    /// Returns `nil` when malformed, negative, or out of bounds for `fileSize`.
    public static func parseOffset(_ input: String, fileSize: Int64? = nil) -> Int64? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "")
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-") else { return nil }

        let parsed: Int64?
        if trimmed.hasPrefix("0x") || trimmed.hasPrefix("0X") {
            let hexPart = String(trimmed.dropFirst(2))
            guard !hexPart.isEmpty else { return nil }
            parsed = Int64(hexPart, radix: 16)
        } else {
            parsed = Int64(trimmed, radix: 10)
        }

        guard let value = parsed, value >= 0 else { return nil }
        if let fileSize {
            if fileSize == 0 {
                return value == 0 ? 0 : nil
            }
            guard value < fileSize else { return nil }
        }
        return value
    }

    /// Parses a hexadecimal byte pattern string (e.g. `"4D 5A 90"`, `"0x4d5a"`, `"89504E47"`).
    /// Returns `nil` if empty, contains invalid hex characters, or has an odd number of nibbles.
    public static func parseHexPattern(_ input: String) -> [UInt8]? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let cleaned: String
        if trimmed.hasPrefix("0x") || trimmed.hasPrefix("0X") {
            cleaned = String(trimmed.dropFirst(2))
        } else {
            cleaned = trimmed
        }

        let compact = cleaned.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: "-", with: "")

        guard !compact.isEmpty, compact.count.isMultiple(of: 2) else { return nil }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(compact.count / 2)
        var idx = compact.startIndex
        while idx < compact.endIndex {
            let next = compact.index(idx, offsetBy: 2)
            guard let byte = UInt8(compact[idx..<next], radix: 16) else {
                return nil
            }
            bytes.append(byte)
            idx = next
        }
        return bytes
    }

    /// Converts a user search query and mode into raw target bytes.
    public static func targetBytes(for query: String, mode: SearchMode) -> [UInt8]? {
        switch mode {
        case .hex:
            return parseHexPattern(query)
        case .utf8:
            guard !query.isEmpty else { return nil }
            return Array(query.utf8)
        }
    }

    // MARK: - Cancellable Chunked Byte Search

    /// Streams chunks of a local regular file on `BlockingIOExecutor` using a single opened
    /// file descriptor (`POSIXRegularFileIO.withOpenedRegularFileNoFollow`) and returns the
    /// first byte offset `>= startingAt` (and `< endingBefore` when specified) matching `pattern`,
    /// or `nil` if not found.
    public static func searchBytes(
        in url: URL,
        pattern: [UInt8],
        startingAt startOffset: Int64 = 0,
        endingBefore endOffset: Int64? = nil,
        chunkSize: Int = defaultSearchChunkSize
    ) async throws -> Int64? {
        try await searchBytes(
            in: url,
            pattern: pattern,
            startingAt: startOffset,
            endingBefore: endOffset,
            chunkSize: chunkSize,
            onChunkReadForTesting: nil
        )
    }

    internal static func searchBytes(
        in url: URL,
        pattern: [UInt8],
        startingAt startOffset: Int64 = 0,
        endingBefore endOffset: Int64? = nil,
        chunkSize: Int = defaultSearchChunkSize,
        onChunkReadForTesting: (@Sendable () -> Void)?
    ) async throws -> Int64? {
        guard !pattern.isEmpty, startOffset >= 0 else { return nil }
        if Task.isCancelled {
            throw CancellationError()
        }

        let effectiveChunkSize = max(pattern.count * 2, max(4096, chunkSize))
        let taskCancelled = OSAllocatedUnfairLock(initialState: false)

        return try await withTaskCancellationHandler {
            try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
                try searchBytesSync(
                    in: url,
                    pattern: pattern,
                    startingAt: startOffset,
                    endingBefore: endOffset,
                    effectiveChunkSize: effectiveChunkSize,
                    isCancelled: { taskCancelled.withLock { $0 } },
                    onChunkReadForTesting: onChunkReadForTesting
                )
            }
        } onCancel: {
            taskCancelled.withLock { $0 = true }
        }
    }

    private static func searchBytesSync(
        in url: URL,
        pattern: [UInt8],
        startingAt startOffset: Int64,
        endingBefore endOffset: Int64?,
        effectiveChunkSize: Int,
        isCancelled: () -> Bool,
        onChunkReadForTesting: (() -> Void)?
    ) throws -> Int64? {
        if isCancelled() {
            throw CancellationError()
        }

        let overlap = pattern.count - 1
        return try POSIXRegularFileIO.withOpenedRegularFileNoFollow(at: url) { file in
            let fileSize = file.fileSize
            guard startOffset <= fileSize else {
                throw POSIXRegularFileIO.ReadError.invalidRange
            }
            let effectiveEndOffset = endOffset.map { min(fileSize, $0) } ?? fileSize
            if startOffset >= effectiveEndOffset {
                return nil
            }

            let readLimit: Int64
            if endOffset != nil {
                let remainingAfterEnd = fileSize - effectiveEndOffset
                readLimit = effectiveEndOffset + min(remainingAfterEnd, Int64(overlap))
            } else {
                readLimit = fileSize
            }

            var buffer = [UInt8](repeating: 0, count: overlap + effectiveChunkSize)
            var currentOffset = startOffset
            var validPrefixCount = 0

            while currentOffset < readLimit {
                if isCancelled() {
                    throw CancellationError()
                }
                onChunkReadForTesting?()

                let remaining = readLimit - currentOffset
                let readLength = Int(min(Int64(effectiveChunkSize), remaining))
                let bytesRead = try buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                    guard let base = rawBuffer.baseAddress else { return 0 }
                    let slice = UnsafeMutableRawBufferPointer(
                        start: base.advanced(by: validPrefixCount),
                        count: readLength
                    )
                    return try file.pread(at: currentOffset, into: slice)
                }

                if bytesRead == 0 {
                    return nil
                }

                let windowCount = validPrefixCount + bytesRead
                let windowStartOffset = currentOffset - Int64(validPrefixCount)

                if let matchIndex = indexOfSubsequence(pattern, in: buffer[0..<windowCount]) {
                    let matchOffset = windowStartOffset + Int64(matchIndex)
                    return matchOffset < effectiveEndOffset ? matchOffset : nil
                }

                currentOffset += Int64(bytesRead)
                if currentOffset >= readLimit {
                    return nil
                }

                if overlap > 0 {
                    let nextPrefixCount = min(windowCount, overlap)
                    if nextPrefixCount > 0 {
                        let sourceOffset = windowCount - nextPrefixCount
                        if sourceOffset > 0 {
                            buffer.withUnsafeMutableBytes { rawBuffer in
                                guard let base = rawBuffer.baseAddress else { return }
                                _ = Darwin.memmove(base, base.advanced(by: sourceOffset), nextPrefixCount)
                            }
                        }
                    }
                    validPrefixCount = nextPrefixCount
                } else {
                    validPrefixCount = 0
                }
            }
            return nil
        }
    }

    /// Parses `query` according to `mode` and runs cancellable chunked byte search.
    public static func search(
        in url: URL,
        query: String,
        mode: SearchMode,
        startingAt startOffset: Int64 = 0,
        endingBefore endOffset: Int64? = nil,
        chunkSize: Int = defaultSearchChunkSize
    ) async throws -> Int64? {
        guard let pattern = targetBytes(for: query, mode: mode) else { return nil }
        return try await searchBytes(
            in: url,
            pattern: pattern,
            startingAt: startOffset,
            endingBefore: endOffset,
            chunkSize: chunkSize
        )
    }

    private static func indexOfSubsequence(_ needle: [UInt8], in haystack: ArraySlice<UInt8>) -> Int? {
        let needleCount = needle.count
        guard needleCount > 0, haystack.count >= needleCount else { return nil }
        let firstByte = needle[0]
        let start = haystack.startIndex
        let limit = haystack.count - needleCount

        var i = 0
        while i <= limit {
            if haystack[start + i] == firstByte {
                var matched = true
                for j in 1..<needleCount where haystack[start + i + j] != needle[j] {
                    matched = false
                    break
                }
                if matched {
                    return i
                }
            }
            i += 1
        }
        return nil
    }

    // MARK: - Binary Diff Excerpt

    /// Loads a synchronized hex excerpt window around `offset` for two local regular files.
    /// Rejects symlinks, directories, or unreadable files without triggering downloads.
    public static func loadBinaryDiffExcerpt(
        leftURL: URL,
        rightURL: URL,
        around offset: Int64,
        contextRowsBefore: Int = 2,
        totalRows: Int = 8,
        bytesPerRow: Int = 16
    ) -> BinaryDiffExcerpt? {
        loadBinaryDiffExcerpt(
            leftURL: leftURL,
            rightURL: rightURL,
            around: offset,
            contextRowsBefore: contextRowsBefore,
            totalRows: totalRows,
            bytesPerRow: bytesPerRow,
            readRange: { try POSIXRegularFileIO.readRangeNoFollow(at: $0, offset: $1, length: $2) }
        )
    }

    /// Asynchronously loads a synchronized hex excerpt window around `offset` for two local regular files
    /// on `BlockingIOExecutor` without blocking `@MainActor` or the Swift cooperative thread pool.
    public static func loadBinaryDiffExcerptAsync(
        leftURL: URL,
        rightURL: URL,
        around offset: Int64,
        contextRowsBefore: Int = 2,
        totalRows: Int = 8,
        bytesPerRow: Int = 16
    ) async -> BinaryDiffExcerpt? {
        await loadBinaryDiffExcerptAsync(
            leftURL: leftURL,
            rightURL: rightURL,
            around: offset,
            contextRowsBefore: contextRowsBefore,
            totalRows: totalRows,
            bytesPerRow: bytesPerRow,
            readRange: { try POSIXRegularFileIO.readRangeNoFollow(at: $0, offset: $1, length: $2) }
        )
    }

    internal static func loadBinaryDiffExcerptAsync(
        leftURL: URL,
        rightURL: URL,
        around offset: Int64,
        contextRowsBefore: Int = 2,
        totalRows: Int = 8,
        bytesPerRow: Int = 16,
        readRange: @escaping @Sendable (URL, Int64, Int) throws -> (data: Data, fileSize: Int64)
    ) async -> BinaryDiffExcerpt? {
        guard !Task.isCancelled else { return nil }
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            loadBinaryDiffExcerpt(
                leftURL: leftURL,
                rightURL: rightURL,
                around: offset,
                contextRowsBefore: contextRowsBefore,
                totalRows: totalRows,
                bytesPerRow: bytesPerRow,
                readRange: readRange
            )
        }
    }

    internal static func loadBinaryDiffExcerpt(
        leftURL: URL,
        rightURL: URL,
        around offset: Int64,
        contextRowsBefore: Int = 2,
        totalRows: Int = 8,
        bytesPerRow: Int = 16,
        readRange: (URL, Int64, Int) throws -> (data: Data, fileSize: Int64)
    ) -> BinaryDiffExcerpt? {
        let clampedWidth = bytesPerRow == 8 ? 8 : 16
        let clampedRows = max(1, totalRows)
        let targetRow = max(0, offset) / Int64(clampedWidth)
        let startRow = max(0, targetRow - Int64(max(0, contextRowsBefore)))
        let startOffset = startRow * Int64(clampedWidth)
        let windowLength = clampedRows * clampedWidth

        guard
            let leftData = readWindowClamped(at: leftURL, offset: startOffset, length: windowLength, readRange: readRange),
            let rightData = readWindowClamped(at: rightURL, offset: startOffset, length: windowLength, readRange: readRange)
        else {
            return nil
        }

        let leftArray = Array(leftData)
        let rightArray = Array(rightData)
        let maxBytes = max(leftArray.count, rightArray.count)
        let rowCount = max(1, min(clampedRows, (maxBytes + clampedWidth - 1) / clampedWidth))

        var rows: [BinaryDiffExcerptRow] = []
        rows.reserveCapacity(rowCount)
        for r in 0..<rowCount {
            let sliceStart = r * clampedWidth
            let leftSlice: [UInt8] =
                sliceStart < leftArray.count
                ? Array(leftArray[sliceStart..<min(sliceStart + clampedWidth, leftArray.count)])
                : []
            let rightSlice: [UInt8] =
                sliceStart < rightArray.count
                ? Array(rightArray[sliceStart..<min(sliceStart + clampedWidth, rightArray.count)])
                : []

            let maxRowLen = max(leftSlice.count, rightSlice.count)
            var differing = Set<Int>()
            for idx in 0..<maxRowLen {
                let lByte: UInt8? = idx < leftSlice.count ? leftSlice[idx] : nil
                let rByte: UInt8? = idx < rightSlice.count ? rightSlice[idx] : nil
                if lByte != rByte {
                    differing.insert(idx)
                }
            }
            rows.append(
                BinaryDiffExcerptRow(
                    offset: startOffset + Int64(sliceStart),
                    leftBytes: leftSlice,
                    rightBytes: rightSlice,
                    differingByteIndices: differing
                )
            )
        }

        return BinaryDiffExcerpt(
            startOffset: startOffset,
            firstDifferingOffset: max(0, offset),
            bytesPerRow: clampedWidth,
            rows: rows
        )
    }

    private static func readWindowClamped(
        at url: URL,
        offset: Int64,
        length: Int,
        readRange: (URL, Int64, Int) throws -> (data: Data, fileSize: Int64)
    ) -> Data? {
        guard offset >= 0, length >= 0 else { return nil }
        do {
            let result = try readRange(url, offset, length)
            return result.data
        } catch POSIXRegularFileIO.ReadError.invalidRange {
            // `open`, `fstat`, and `S_IFREG` checks already succeeded; `invalidRange` with non-negative
            // `offset` and `length` indicates `offset` exceeds the file size.
            return Data()
        } catch {
            return nil
        }
    }
}

/// Bounded in-memory LRU page cache backed by `POSIXRegularFileIO.readRangeNoFollow`.
/// Keeps peak memory strictly bounded (`pageSize * maxCachedPages`, default 4 MiB) even for multi-GB files.
@MainActor
public final class HexPageCache {

    private struct PageReadResult: Sendable {
        let data: Data
        let fileSize: Int64
    }

    public let pageSize: Int
    public let maxCachedPages: Int
    public private(set) var url: URL?
    public private(set) var fileSize: Int64 = 0

    /// Invoked on `@MainActor` when a background page prefetch finishes with `(pageIndex, updatedFileSize)`.
    public var onPageLoaded: ((Int64, Int64) -> Void)?
    /// Invoked on `@MainActor` when a background page prefetch fails (e.g. file removed or unreadable).
    public var onPageLoadFailed: ((Int64, Error) -> Void)?

    internal var readRangeProviderForTesting: (@Sendable (URL, Int64, Int) throws -> (data: Data, fileSize: Int64))?
    internal var inFlightPageCountForTesting: Int { inFlightPages.count }

    private var pages: [Int64: Data] = [:]
    private var accessOrder: [Int64] = []
    private var generation: UInt64 = 0
    private var inFlightPages: Set<Int64> = []
    nonisolated(unsafe) private var prefetchTasks: [Int64: Task<Void, Never>] = [:]

    public var cachedPageCount: Int { pages.count }
    public var cachedByteCount: Int { pages.values.reduce(0) { $0 + $1.count } }

    public init(
        pageSize: Int = HexInspectionService.defaultPageSize,
        maxCachedPages: Int = HexInspectionService.defaultMaxCachedPages
    ) {
        self.pageSize = max(4096, pageSize)
        self.maxCachedPages = max(2, maxCachedPages)
    }

    deinit {
        for task in prefetchTasks.values {
            task.cancel()
        }
    }

    public func reset() {
        generation &+= 1
        for task in prefetchTasks.values {
            task.cancel()
        }
        prefetchTasks.removeAll(keepingCapacity: false)
        inFlightPages.removeAll(keepingCapacity: false)
        url = nil
        fileSize = 0
        pages.removeAll(keepingCapacity: false)
        accessOrder.removeAll(keepingCapacity: false)
    }

    /// Opens `fileURL` by reading only page 0 via `O_NOFOLLOW` `pread` and capturing `fileSize`.
    @discardableResult
    public func open(url fileURL: URL) throws -> Int64 {
        reset()
        let readRange = effectiveReadRangeProvider()
        let (firstPage, totalSize) = try readRange(fileURL, 0, pageSize)
        self.url = fileURL
        self.fileSize = totalSize
        if !firstPage.isEmpty {
            insertPage(firstPage, forIndex: 0)
        }
        return totalSize
    }

    /// Asynchronously opens `fileURL` by reading page 0 on `BlockingIOExecutor`.
    /// Drops stale results if `reset()` or another `openAsync(url:)` occurred while in flight.
    @discardableResult
    public func openAsync(url fileURL: URL) async throws -> Int64 {
        reset()
        try Task.checkCancellation()
        let expectedGeneration = generation
        let targetPageSize = pageSize
        let readRange = effectiveReadRangeProvider()

        let result = try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
            let (firstPage, totalSize) = try readRange(fileURL, 0, targetPageSize)
            return PageReadResult(data: firstPage, fileSize: totalSize)
        }

        try Task.checkCancellation()
        guard generation == expectedGeneration else {
            throw CancellationError()
        }

        self.url = fileURL
        self.fileSize = result.fileSize
        if !result.data.isEmpty {
            insertPage(result.data, forIndex: 0)
        }
        return result.fileSize
    }

    /// Reads bytes strictly from the in-memory page cache on `@MainActor` without performing disk I/O.
    /// Returns `nil` if any page covering the requested range is not currently cached.
    public func cachedBytes(at offset: Int64, length: Int) -> [UInt8]? {
        guard url != nil, offset >= 0, length > 0, offset < fileSize else {
            return []
        }
        let targetCount = Int(min(Int64(length), fileSize - offset))
        guard targetCount > 0 else { return [] }

        let firstPage = offset / Int64(pageSize)
        let lastPage = (offset + Int64(targetCount) - 1) / Int64(pageSize)
        for pageIndex in firstPage...lastPage where pages[pageIndex] == nil {
            return nil
        }

        var result: [UInt8] = []
        result.reserveCapacity(targetCount)

        var remaining = targetCount
        var cursor = offset
        while remaining > 0 {
            let pageIndex = cursor / Int64(pageSize)
            let offsetInPage = Int(cursor % Int64(pageSize))
            guard let pageData = pages[pageIndex] else {
                return nil
            }
            touchPage(pageIndex)
            guard offsetInPage < pageData.count else { break }
            let available = pageData.count - offsetInPage
            let take = min(remaining, available)
            let start = pageData.index(pageData.startIndex, offsetBy: offsetInPage)
            let end = pageData.index(start, offsetBy: take)
            result.append(contentsOf: pageData[start..<end])
            cursor += Int64(take)
            remaining -= take
        }
        return result
    }

    /// Returns the page indices covering `offset..<(offset + length)` that are not currently cached.
    public func missingPageIndices(for offset: Int64, length: Int) -> [Int64] {
        guard url != nil, offset >= 0, length > 0, offset < fileSize else {
            return []
        }
        let targetCount = Int(min(Int64(length), fileSize - offset))
        guard targetCount > 0 else { return [] }
        let firstPage = offset / Int64(pageSize)
        let lastPage = (offset + Int64(targetCount) - 1) / Int64(pageSize)
        return (firstPage...lastPage).filter { pages[$0] == nil }
    }

    /// Deduplicated asynchronous page prefetch dispatched onto `BlockingIOExecutor`.
    /// Returns `true` if a new background read was started, or `false` if already cached, in-flight, or out of bounds.
    @discardableResult
    public func prefetchPage(pageIndex: Int64) -> Bool {
        guard let targetURL = url, pageIndex >= 0 else { return false }
        let pageOffset = pageIndex * Int64(pageSize)
        guard pageOffset >= 0, pageOffset < fileSize else { return false }
        guard pages[pageIndex] == nil, !inFlightPages.contains(pageIndex) else { return false }

        inFlightPages.insert(pageIndex)
        let expectedGeneration = generation
        let targetPageSize = pageSize
        let readRange = effectiveReadRangeProvider()

        let task = Task { @MainActor [weak self] in
            do {
                let result = try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
                    do {
                        let (data, updatedSize) = try readRange(targetURL, pageOffset, targetPageSize)
                        return PageReadResult(data: data, fileSize: updatedSize)
                    } catch POSIXRegularFileIO.ReadError.invalidRange {
                        // File was truncated below `pageOffset`; probe size so the cache can clamp cleanly.
                        let (_, updatedSize) = try readRange(targetURL, 0, 0)
                        return PageReadResult(data: Data(), fileSize: updatedSize)
                    }
                }
                guard let self, !Task.isCancelled, self.generation == expectedGeneration else { return }
                self.inFlightPages.remove(pageIndex)
                self.prefetchTasks.removeValue(forKey: pageIndex)
                self.fileSize = result.fileSize
                if pageOffset < result.fileSize, !result.data.isEmpty {
                    self.insertPage(result.data, forIndex: pageIndex)
                }
                self.onPageLoaded?(pageIndex, result.fileSize)
            } catch is CancellationError {
                guard let self, self.generation == expectedGeneration else { return }
                self.inFlightPages.remove(pageIndex)
                self.prefetchTasks.removeValue(forKey: pageIndex)
            } catch {
                guard let self, !Task.isCancelled, self.generation == expectedGeneration else { return }
                self.inFlightPages.remove(pageIndex)
                self.prefetchTasks.removeValue(forKey: pageIndex)
                self.onPageLoadFailed?(pageIndex, error)
            }
        }
        prefetchTasks[pageIndex] = task
        return true
    }

    /// Asynchronously reads up to `length` bytes starting at `offset`, returning immediately from cache
    /// when all pages are resident or fetching missing pages on `BlockingIOExecutor`.
    public func bytesAsync(at offset: Int64, length: Int) async throws -> [UInt8] {
        guard let targetURL = url, offset >= 0, length > 0, offset < fileSize else {
            return []
        }
        if let cached = cachedBytes(at: offset, length: length) {
            return cached
        }

        let expectedGeneration = generation
        let targetPageSize = pageSize
        let readRange = effectiveReadRangeProvider()
        let initialCount = Int(min(Int64(length), fileSize - offset))
        guard initialCount > 0 else { return [] }

        var result: [UInt8] = []
        result.reserveCapacity(initialCount)

        var remaining = initialCount
        var cursor = offset
        while remaining > 0 {
            try Task.checkCancellation()
            guard generation == expectedGeneration else {
                throw CancellationError()
            }
            guard cursor < fileSize else { break }

            let pageIndex = cursor / Int64(targetPageSize)
            let offsetInPage = Int(cursor % Int64(targetPageSize))
            let pageData: Data
            if let existing = pages[pageIndex] {
                touchPage(pageIndex)
                pageData = existing
            } else {
                let pageOffset = pageIndex * Int64(targetPageSize)
                let fetched = try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
                    do {
                        let (data, updatedSize) = try readRange(targetURL, pageOffset, targetPageSize)
                        return PageReadResult(data: data, fileSize: updatedSize)
                    } catch POSIXRegularFileIO.ReadError.invalidRange {
                        let (_, updatedSize) = try readRange(targetURL, 0, 0)
                        return PageReadResult(data: Data(), fileSize: updatedSize)
                    }
                }
                try Task.checkCancellation()
                guard generation == expectedGeneration else {
                    throw CancellationError()
                }
                fileSize = fetched.fileSize
                if pageOffset < fetched.fileSize, !fetched.data.isEmpty {
                    insertPage(fetched.data, forIndex: pageIndex)
                }
                pageData = fetched.data
            }

            let clampedRemaining = min(remaining, Int(max(0, fileSize - cursor)))
            guard clampedRemaining > 0, offsetInPage < pageData.count else { break }
            let available = pageData.count - offsetInPage
            let take = min(clampedRemaining, available)
            let start = pageData.index(pageData.startIndex, offsetBy: offsetInPage)
            let end = pageData.index(start, offsetBy: take)
            result.append(contentsOf: pageData[start..<end])
            cursor += Int64(take)
            remaining = clampedRemaining - take
        }
        return result
    }

    internal func waitForInFlightPrefetchesForTesting() async {
        while !prefetchTasks.isEmpty {
            let tasks = Array(prefetchTasks.values)
            for task in tasks {
                await task.value
            }
        }
    }

    /// Reads up to `length` bytes starting at `offset`, populating pages on demand within the bounded cache.
    public func bytes(at offset: Int64, length: Int) -> [UInt8] {
        guard let url, offset >= 0, length > 0, offset < fileSize else {
            return []
        }
        let targetCount = Int(min(Int64(length), fileSize - offset))
        guard targetCount > 0 else { return [] }

        var result: [UInt8] = []
        result.reserveCapacity(targetCount)

        var remaining = targetCount
        var cursor = offset
        while remaining > 0 {
            let pageIndex = cursor / Int64(pageSize)
            let offsetInPage = Int(cursor % Int64(pageSize))
            guard let pageData = loadPageIfNeeded(pageIndex: pageIndex, url: url) else {
                break
            }
            guard offsetInPage < pageData.count else { break }
            let available = pageData.count - offsetInPage
            let take = min(remaining, available)
            let start = pageData.index(pageData.startIndex, offsetBy: offsetInPage)
            let end = pageData.index(start, offsetBy: take)
            result.append(contentsOf: pageData[start..<end])
            cursor += Int64(take)
            remaining -= take
        }
        return result
    }

    private func effectiveReadRangeProvider() -> @Sendable (URL, Int64, Int) throws -> (data: Data, fileSize: Int64) {
        if let provider = readRangeProviderForTesting {
            return provider
        }
        return { try POSIXRegularFileIO.readRangeNoFollow(at: $0, offset: $1, length: $2) }
    }

    private func loadPageIfNeeded(pageIndex: Int64, url: URL) -> Data? {
        if let existing = pages[pageIndex] {
            touchPage(pageIndex)
            return existing
        }
        let pageOffset = pageIndex * Int64(pageSize)
        guard pageOffset >= 0, pageOffset < fileSize else { return nil }
        let readRange = effectiveReadRangeProvider()
        guard
            let (data, updatedSize) = try? readRange(url, pageOffset, pageSize)
        else {
            return nil
        }
        fileSize = updatedSize
        insertPage(data, forIndex: pageIndex)
        return data
    }

    private func insertPage(_ data: Data, forIndex pageIndex: Int64) {
        pages[pageIndex] = data
        touchPage(pageIndex)
        while pages.count > maxCachedPages, let oldest = accessOrder.first {
            accessOrder.removeFirst()
            pages.removeValue(forKey: oldest)
        }
    }

    private func touchPage(_ pageIndex: Int64) {
        if let existingIdx = accessOrder.firstIndex(of: pageIndex) {
            accessOrder.remove(at: existingIdx)
        }
        accessOrder.append(pageIndex)
    }
}
