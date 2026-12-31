import Darwin
import Foundation
import GotooAI

/// Service for enumerating, decoding, inspecting, and safely removing POSIX extended attributes (`xattr`)
/// on local files and directories.
///
/// All POSIX calls default to `XATTR_NOFOLLOW` so symbolic links are never followed unintentionally,
/// and inline preview reads are capped at `maxPreviewBytes` (64 KiB) to avoid blocking on large resource forks.
public enum ExtendedAttributesService: Sendable {

    public static let maxPreviewBytes: Int = 64 * 1024
    public static let maxHexPreviewBytes: Int = 512
    public static let quarantineAttributeName: String = FileQuarantine.attributeName

    public struct QuarantineInfo: Sendable, Equatable {
        public let rawValue: String
        public let flagsHex: String
        public let flagsValue: UInt32?
        public let timestampHex: String
        public let timestamp: Date?
        public let agentName: String?
        public let eventUUID: String?

        public init(
            rawValue: String,
            flagsHex: String,
            flagsValue: UInt32?,
            timestampHex: String,
            timestamp: Date?,
            agentName: String?,
            eventUUID: String?
        ) {
            self.rawValue = rawValue
            self.flagsHex = flagsHex
            self.flagsValue = flagsValue
            self.timestampHex = timestampHex
            self.timestamp = timestamp
            self.agentName = agentName
            self.eventUUID = eventUUID
        }

        public var formattedTimestamp: String? {
            guard let timestamp else { return nil }
            return timestamp.formatted(ExtendedAttributesService.quarantineDateFormatStyle)
        }

        public var compactSummary: String {
            var details: [String] = []
            if let agentName, !agentName.isEmpty {
                details.append(agentName)
            }
            if let formattedTimestamp {
                details.append(formattedTimestamp)
            }
            if details.isEmpty {
                return "Quarantined"
            }
            return "Quarantined (\(details.joined(separator: " · ")))"
        }

        public var detailedSummary: String {
            var lines: [String] = []
            lines.append("Flags: 0x\(flagsHex)")
            if let formattedTimestamp {
                lines.append("Timestamp: \(formattedTimestamp) (0x\(timestampHex))")
            } else {
                lines.append("Timestamp: 0x\(timestampHex)")
            }
            lines.append("Agent: \(agentName ?? "Unknown")")
            if let eventUUID, !eventUUID.isEmpty {
                lines.append("UUID: \(eventUUID)")
            }
            lines.append("Raw: \(rawValue)")
            return lines.joined(separator: "\n")
        }
    }

    public enum ValueKind: String, Sendable, Equatable {
        case quarantine
        case propertyList
        case utf8Text
        case binaryHex
        case empty
    }

    public struct DecodedValue: Sendable, Equatable {
        public let kind: ValueKind
        public let previewText: String
        public let isTruncated: Bool
        public let quarantineInfo: QuarantineInfo?

        public init(
            kind: ValueKind,
            previewText: String,
            isTruncated: Bool,
            quarantineInfo: QuarantineInfo? = nil
        ) {
            self.kind = kind
            self.previewText = previewText
            self.isTruncated = isTruncated
            self.quarantineInfo = quarantineInfo
        }
    }

    public struct AttributeEntry: Sendable, Equatable, Identifiable {
        public var id: String { name }
        public let name: String
        public let byteSize: Int
        public let decodedValue: DecodedValue?

        public var isQuarantine: Bool {
            name == ExtendedAttributesService.quarantineAttributeName
        }

        public init(name: String, byteSize: Int, decodedValue: DecodedValue? = nil) {
            self.name = name
            self.byteSize = byteSize
            self.decodedValue = decodedValue
        }
    }

    public struct InspectionSummary: Sendable, Equatable {
        public let attributeCount: Int
        public let quarantine: QuarantineInfo?

        public var isQuarantined: Bool { quarantine != nil }

        public static let empty = InspectionSummary(attributeCount: 0, quarantine: nil)

        public init(attributeCount: Int, quarantine: QuarantineInfo?) {
            self.attributeCount = attributeCount
            self.quarantine = quarantine
        }
    }

    public struct ItemFailure: Error, Sendable, Equatable {
        public let url: URL
        public let errnoCode: Int32
        public let message: String

        public var isPermissionError: Bool {
            errnoCode == EPERM || errnoCode == EACCES
        }

        public init(url: URL, errnoCode: Int32, message: String) {
            self.url = url
            self.errnoCode = errnoCode
            self.message = message
        }
    }

    public struct QuarantineClearReport: Sendable, Equatable {
        public let clearedCount: Int
        public let skippedSymlinkCount: Int
        public let failures: [ItemFailure]

        public var hasFailures: Bool { !failures.isEmpty }

        public var summaryMessage: String {
            if failures.isEmpty {
                if clearedCount == 0 {
                    if skippedSymlinkCount > 0 {
                        let linkWord = skippedSymlinkCount == 1 ? "symlink" : "symlinks"
                        return "No quarantine attributes found (\(skippedSymlinkCount) \(linkWord) skipped)"
                    }
                    return "No quarantine attributes found"
                }
                let itemWord = clearedCount == 1 ? "item" : "items"
                if skippedSymlinkCount > 0 {
                    let linkWord = skippedSymlinkCount == 1 ? "symlink" : "symlinks"
                    return "Cleared quarantine on \(clearedCount) \(itemWord) (\(skippedSymlinkCount) \(linkWord) skipped)"
                }
                return "Cleared quarantine on \(clearedCount) \(itemWord)"
            }

            let first = failures[0]
            let firstDetail = "\(first.url.lastPathComponent): \(first.message)"
            if clearedCount > 0 {
                return "Cleared \(clearedCount) item(s); \(failures.count) failed (\(firstDetail))"
            }
            if failures.count == 1 {
                return "Failed to clear quarantine for \(firstDetail)"
            }
            return "Failed to clear quarantine on \(failures.count) items (\(firstDetail))"
        }

        public init(clearedCount: Int, skippedSymlinkCount: Int, failures: [ItemFailure]) {
            self.clearedCount = clearedCount
            self.skippedSymlinkCount = skippedSymlinkCount
            self.failures = failures
        }
    }

    private static let quarantineDateFormat: Date.FormatString =
        "\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"

    private static let quarantineDateFormatStyle = Date.VerbatimFormatStyle(
        format: quarantineDateFormat,
        timeZone: .current,
        calendar: Calendar(identifier: .gregorian)
    )

    // MARK: - Enumeration & Summary

    /// Enumerates extended attributes on a local file or symlink using `XATTR_NOFOLLOW` by default.
    public static func listAttributes(
        at url: URL,
        includeValues: Bool = true,
        maxValueBytes: Int = maxPreviewBytes,
        options: Int32 = XATTR_NOFOLLOW
    ) -> [AttributeEntry] {
        guard url.isFileURL else { return [] }
        let path = url.path
        let rawNames = POSIXExtendedAttributes.list(atPath: path, options: options)
        guard !rawNames.isEmpty else { return [] }

        let sortedNames = rawNames.sorted { lhs, rhs in
            let lhsIsQ = (lhs == quarantineAttributeName)
            let rhsIsQ = (rhs == quarantineAttributeName)
            if lhsIsQ != rhsIsQ {
                return lhsIsQ
            }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }

        var entries: [AttributeEntry] = []
        entries.reserveCapacity(sortedNames.count)

        for name in sortedNames {
            let size = POSIXExtendedAttributes.size(named: name, atPath: path, options: options)
            guard size >= 0 else { continue }

            var effectiveSize = size
            let decoded: DecodedValue?
            if includeValues {
                if size == 0 {
                    decoded = decodeValue(Data(), forAttributeName: name, totalByteSize: 0, maxBytes: maxValueBytes)
                } else if size > maxValueBytes {
                    decoded = makeOversizedDecodedValue(byteSize: size, maxValueBytes: maxValueBytes)
                } else if let data = POSIXExtendedAttributes.read(
                    named: name,
                    atPath: path,
                    options: options,
                    maxBytes: maxValueBytes
                ) {
                    effectiveSize = data.count
                    decoded = decodeValue(data, forAttributeName: name, totalByteSize: data.count, maxBytes: maxValueBytes)
                } else {
                    let currentSize = POSIXExtendedAttributes.size(named: name, atPath: path, options: options)
                    if currentSize > maxValueBytes {
                        effectiveSize = currentSize
                        decoded = makeOversizedDecodedValue(byteSize: currentSize, maxValueBytes: maxValueBytes)
                    } else {
                        decoded = nil
                    }
                }
            } else {
                decoded = nil
            }

            entries.append(AttributeEntry(name: name, byteSize: effectiveSize, decodedValue: decoded))
        }

        return entries
    }

    private static func makeOversizedDecodedValue(byteSize: Int, maxValueBytes: Int) -> DecodedValue {
        let formattedSize = FileSizeFormatter.formatSystem(Int64(byteSize))
        let capKiB = max(1, maxValueBytes / 1024)
        return DecodedValue(
            kind: .binaryHex,
            previewText: "Value (\(formattedSize), \(byteSize) bytes) exceeds the \(capKiB) KiB preview limit.",
            isTruncated: true,
            quarantineInfo: nil
        )
    }

    /// Lightweight summary of extended attribute count and Gatekeeper quarantine status for a local path.
    public static func inspectSummary(
        at url: URL,
        maxValueBytes: Int = maxPreviewBytes,
        options: Int32 = XATTR_NOFOLLOW
    ) -> InspectionSummary {
        guard url.isFileURL else { return .empty }
        let path = url.path
        let names = POSIXExtendedAttributes.list(atPath: path, options: options)
        guard !names.isEmpty else { return .empty }

        var quarantineInfo: QuarantineInfo?
        if names.contains(quarantineAttributeName) {
            let size = POSIXExtendedAttributes.size(named: quarantineAttributeName, atPath: path, options: options)
            if size > 0 && size <= maxValueBytes,
                let data = POSIXExtendedAttributes.read(
                    named: quarantineAttributeName,
                    atPath: path,
                    options: options,
                    maxBytes: maxValueBytes
                ),
                let raw = String(data: data, encoding: .utf8)
            {
                quarantineInfo =
                    parseQuarantineValue(raw)
                    ?? QuarantineInfo(
                        rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines),
                        flagsHex: "0000",
                        flagsValue: nil,
                        timestampHex: "00000000",
                        timestamp: nil,
                        agentName: nil,
                        eventUUID: nil
                    )
            } else if size >= 0 {
                quarantineInfo = QuarantineInfo(
                    rawValue: "",
                    flagsHex: "0000",
                    flagsValue: nil,
                    timestampHex: "00000000",
                    timestamp: nil,
                    agentName: nil,
                    eventUUID: nil
                )
            }
        }

        return InspectionSummary(attributeCount: names.count, quarantine: quarantineInfo)
    }

    // MARK: - Decoding

    /// Decodes a raw extended attribute payload into a human-readable preview capped at `maxBytes`.
    public static func decodeValue(
        _ data: Data,
        forAttributeName name: String,
        totalByteSize: Int? = nil,
        maxBytes: Int = maxPreviewBytes
    ) -> DecodedValue {
        let effectiveTotal = totalByteSize ?? data.count
        if data.isEmpty && effectiveTotal == 0 {
            return DecodedValue(kind: .empty, previewText: "<empty (0 bytes)>", isTruncated: false)
        }

        let effectiveCap = max(1, maxBytes)
        let wasCapped = data.count > effectiveCap || effectiveTotal > effectiveCap
        let bounded = data.count > effectiveCap ? Data(data.prefix(effectiveCap)) : data

        // 1. com.apple.quarantine structured metadata
        if name == quarantineAttributeName,
            let rawText = decodePrintableUTF8(bounded),
            let info = parseQuarantineValue(rawText)
        {
            return DecodedValue(
                kind: .quarantine,
                previewText: info.detailedSummary,
                isTruncated: wasCapped,
                quarantineInfo: info
            )
        }

        // 2. Binary or XML property list
        if !wasCapped, let formattedPlist = decodePropertyList(bounded) {
            return DecodedValue(
                kind: .propertyList,
                previewText: formattedPlist,
                isTruncated: false
            )
        }

        // 3. Printable UTF-8 text
        if let text = decodePrintableUTF8(bounded) {
            let preview = wasCapped ? "\(text)\n… (truncated at \(effectiveCap) bytes of \(effectiveTotal))" : text
            return DecodedValue(
                kind: .utf8Text,
                previewText: preview,
                isTruncated: wasCapped
            )
        }

        // 4. Truncated hex dump for binary blobs
        let hexLimit = min(maxHexPreviewBytes, effectiveCap)
        let hexSlice = bounded.prefix(hexLimit)
        let isHexTruncated = wasCapped || effectiveTotal > hexSlice.count
        let hexPreview = formatHexDump(hexSlice, totalByteCount: effectiveTotal)
        return DecodedValue(
            kind: .binaryHex,
            previewText: hexPreview,
            isTruncated: isHexTruncated
        )
    }

    /// Parses a macOS `com.apple.quarantine` string (`flags;timestampHex;agentName;eventUUID`).
    public static func parseQuarantineValue(_ raw: String) -> QuarantineInfo? {
        let cleaned =
            raw
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        let parts = cleaned.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return nil }

        let flagsHex = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let timestampHex = String(parts[1]).trimmingCharacters(in: .whitespaces)
        guard !flagsHex.isEmpty, let flagsValue = UInt32(flagsHex, radix: 16) else { return nil }
        guard !timestampHex.isEmpty, let timestampSeconds = UInt64(timestampHex, radix: 16) else { return nil }

        let rawAgent = String(parts[2]).trimmingCharacters(in: .whitespacesAndNewlines)
        let agentName = rawAgent.isEmpty ? nil : rawAgent

        let eventUUID: String?
        if parts.count >= 4 {
            let rawUUID = String(parts[3]).trimmingCharacters(in: .whitespacesAndNewlines)
            eventUUID = rawUUID.isEmpty ? nil : rawUUID
        } else {
            eventUUID = nil
        }

        let date: Date? = timestampSeconds > 0 ? Date(timeIntervalSince1970: TimeInterval(timestampSeconds)) : nil
        return QuarantineInfo(
            rawValue: cleaned,
            flagsHex: flagsHex,
            flagsValue: flagsValue,
            timestampHex: timestampHex,
            timestamp: date,
            agentName: agentName,
            eventUUID: eventUUID
        )
    }

    // MARK: - Removal & Quarantine Clearing

    /// Safely removes a single extended attribute on a local path using `XATTR_NOFOLLOW` by default.
    public static func removeAttribute(
        named name: String,
        at url: URL,
        options: Int32 = XATTR_NOFOLLOW
    ) -> Result<Void, ItemFailure> {
        guard url.isFileURL else {
            return .failure(ItemFailure(url: url, errnoCode: EINVAL, message: "Only local files support extended attributes"))
        }
        let result = POSIXExtendedAttributes.remove(
            named: name,
            atPath: url.path,
            ignoreMissing: false,
            options: options
        )
        switch result {
        case .success:
            return .success(())
        case .failure(let error):
            return .failure(makeItemFailure(url: url, errnoCode: error.code))
        }
    }

    /// Clears `com.apple.quarantine` on one or more local items.
    ///
    /// When `recursive` is `true`, directories are traversed iteratively using `lstat` to skip all symbolic links
    /// (matching `FileQuarantine.swift` safety). Per-item `EPERM`/`EACCES` failures are collected and reported clearly.
    public static func clearQuarantine(at urls: [URL], recursive: Bool) -> QuarantineClearReport {
        var clearedCount = 0
        var skippedSymlinkCount = 0
        var failures: [ItemFailure] = []
        let fm = FileManager.default

        func removeQuarantineIfPresent(at targetURL: URL) {
            let size = POSIXExtendedAttributes.size(
                named: quarantineAttributeName,
                atPath: targetURL.path,
                options: XATTR_NOFOLLOW
            )
            guard size >= 0 else { return }

            let result = POSIXExtendedAttributes.remove(
                named: quarantineAttributeName,
                atPath: targetURL.path,
                ignoreMissing: true,
                options: XATTR_NOFOLLOW
            )
            switch result {
            case .success:
                clearedCount += 1
            case .failure(let error):
                failures.append(makeItemFailure(url: targetURL, errnoCode: error.code))
            }
        }

        for url in urls where url.isFileURL {
            var st = stat()
            guard lstat(url.path, &st) == 0 else {
                failures.append(makeItemFailure(url: url, errnoCode: errno))
                continue
            }

            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                if recursive {
                    skippedSymlinkCount += 1
                } else {
                    removeQuarantineIfPresent(at: url)
                }
                continue
            }

            if fileType == S_IFDIR && recursive {
                var pendingDirectories: [URL] = [url]
                while let dirURL = pendingDirectories.popLast() {
                    removeQuarantineIfPresent(at: dirURL)

                    let children: [URL]
                    do {
                        children = try fm.contentsOfDirectory(
                            at: dirURL,
                            includingPropertiesForKeys: nil,
                            options: []
                        )
                    } catch {
                        let nsErr = error as NSError
                        let code: Int32 =
                            (nsErr.domain == NSPOSIXErrorDomain)
                            ? Int32(nsErr.code)
                            : EACCES
                        failures.append(makeItemFailure(url: dirURL, errnoCode: code))
                        continue
                    }

                    for childURL in children {
                        var childStat = stat()
                        guard lstat(childURL.path, &childStat) == 0 else {
                            failures.append(makeItemFailure(url: childURL, errnoCode: errno))
                            continue
                        }
                        let childType = childStat.st_mode & S_IFMT
                        if childType == S_IFLNK {
                            skippedSymlinkCount += 1
                            continue
                        }
                        if childType == S_IFDIR {
                            pendingDirectories.append(childURL)
                        } else if childType == S_IFREG {
                            removeQuarantineIfPresent(at: childURL)
                        }
                    }
                }
                continue
            }

            if fileType == S_IFREG || fileType == S_IFDIR {
                removeQuarantineIfPresent(at: url)
            }
        }

        return QuarantineClearReport(
            clearedCount: clearedCount,
            skippedSymlinkCount: skippedSymlinkCount,
            failures: failures
        )
    }

    // MARK: - Formatting Helpers

    private static func makeItemFailure(url: URL, errnoCode: Int32) -> ItemFailure {
        let sysDesc = String(cString: strerror(errnoCode))
        let message: String
        if errnoCode == EPERM {
            message = "Permission denied (EPERM: \(sysDesc))"
        } else if errnoCode == EACCES {
            message = "Permission denied (EACCES: \(sysDesc))"
        } else {
            message = "\(sysDesc) (errno \(errnoCode))"
        }
        return ItemFailure(url: url, errnoCode: errnoCode, message: message)
    }

    private static func decodePropertyList(_ data: Data) -> String? {
        guard looksLikeBinaryOrXMLPlist(data) else { return nil }
        var format = PropertyListSerialization.PropertyListFormat.binary
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: &format),
            format == .binary || format == .xml
        else {
            return nil
        }
        return formatPlistObject(plist, indent: 0)
    }

    private static func looksLikeBinaryOrXMLPlist(_ data: Data) -> Bool {
        let binaryMagic: [UInt8] = Array("bplist".utf8)
        if data.count >= binaryMagic.count && data.prefix(binaryMagic.count).elementsEqual(binaryMagic) {
            return true
        }
        guard let prefix = String(data: data.prefix(128), encoding: .utf8) else { return false }
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("<?xml") || trimmed.hasPrefix("<!DOCTYPE plist") || trimmed.hasPrefix("<plist")
    }

    private static func formatPlistObject(_ object: Any, indent: Int) -> String {
        let pad = String(repeating: "  ", count: indent)
        let childPad = String(repeating: "  ", count: indent + 1)

        if let str = object as? String {
            return str
        }
        if let dict = object as? [String: Any] {
            if dict.isEmpty { return "{}" }
            let sortedKeys = dict.keys.sorted()
            var lines: [String] = ["{"]
            for key in sortedKeys {
                let rendered = formatPlistObject(dict[key] as Any, indent: indent + 1)
                lines.append("\(childPad)\(key): \(rendered)")
            }
            lines.append("\(pad)}")
            return lines.joined(separator: "\n")
        }
        if let arr = object as? [Any] {
            if arr.isEmpty { return "[]" }
            var lines: [String] = ["["]
            for item in arr {
                let rendered = formatPlistObject(item, indent: indent + 1)
                lines.append("\(childPad)\(rendered)")
            }
            lines.append("\(pad)]")
            return lines.joined(separator: "\n")
        }
        if let date = object as? Date {
            return date.formatted(quarantineDateFormatStyle)
        }
        if let data = object as? Data {
            return "<Data: \(data.count) bytes>"
        }
        if let num = object as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        return String(describing: object)
    }

    private static func decodePrintableUTF8(_ data: Data) -> String? {
        var trimmed = data
        while trimmed.last == 0 {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty, !trimmed.contains(0) else { return nil }
        guard let str = String(data: trimmed, encoding: .utf8) else { return nil }
        for scalar in str.unicodeScalars {
            let v = scalar.value
            if v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D {
                return nil
            }
            if v == 0x7F {
                return nil
            }
        }
        return str
    }

    private static func formatHexDump(_ bytes: Data, totalByteCount: Int) -> String {
        let byteArray = Array(bytes)
        var lines: [String] = []
        let rowWidth = 16
        var offset = 0

        while offset < byteArray.count {
            let end = min(offset + rowWidth, byteArray.count)
            let chunk = byteArray[offset..<end]

            var hexParts: [String] = []
            hexParts.reserveCapacity(rowWidth)
            var asciiChars = ""
            asciiChars.reserveCapacity(rowWidth)

            for idx in 0..<rowWidth {
                if offset + idx < end {
                    let b = chunk[offset + idx]
                    hexParts.append(String(format: "%02x", b))
                    if b >= 0x20 && b <= 0x7E {
                        asciiChars.append(Character(UnicodeScalar(b)))
                    } else {
                        asciiChars.append(".")
                    }
                } else {
                    hexParts.append("  ")
                }
            }

            let offsetStr = String(format: "%04x", offset)
            lines.append("\(offsetStr)  \(hexParts.joined(separator: " "))  |\(asciiChars)|")
            offset += rowWidth
        }

        if totalByteCount > byteArray.count {
            lines.append("… (showing first \(byteArray.count) of \(totalByteCount) bytes)")
        }
        return lines.joined(separator: "\n")
    }
}
