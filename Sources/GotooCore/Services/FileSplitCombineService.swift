import Foundation

/// Pure-Swift streaming raw file split and combine service with IEEE 802.3 CRC32 verification.
/// Produces and consumes Total Commander / Double Commander compatible numbered parts (`.001`, `.002`, ...)
/// and optional `.crc` checksum manifests (`filename=`, `size=`, `crc32=`).
public enum FileSplitCombineService {

    // MARK: - Constants

    /// Default streaming chunk buffer size (2 MiB).
    public static let defaultBufferSize: Int = 2 * 1024 * 1024
    /// Minimum streaming chunk buffer size (1 MiB) for production runs.
    public static let minBufferSize: Int = 1 * 1024 * 1024
    /// Maximum streaming chunk buffer size (4 MiB).
    public static let maxBufferSize: Int = 4 * 1024 * 1024
    /// Upper cap on generated part count to prevent accidental filesystem exhaustion.
    public static let maxPartCount: Int = 9_999

    // MARK: - Sizing Models

    public enum SplitSizePreset: String, CaseIterable, Equatable, Sendable {
        case mb10
        case mb100
        case mb700
        case mb4096

        /// Exact byte size for each preset.
        /// Note: `mb4096` uses 4,096,000,000 bytes (strictly under FAT32's 4 GiB - 1 = 4,294,967,295 byte limit).
        public var byteSize: Int64 {
            switch self {
            case .mb10:
                return 10 * 1_048_576
            case .mb100:
                return 100 * 1_048_576
            case .mb700:
                return 700 * 1_048_576
            case .mb4096:
                return 4_096 * 1_000_000
            }
        }

        public var localizedTitle: String {
            switch self {
            case .mb10:
                return GotooL10n.text("fileTools.split.preset.10mb", defaultValue: "10 MB")
            case .mb100:
                return GotooL10n.text("fileTools.split.preset.100mb", defaultValue: "100 MB")
            case .mb700:
                return GotooL10n.text("fileTools.split.preset.700mb", defaultValue: "700 MB (CD)")
            case .mb4096:
                return GotooL10n.text("fileTools.split.preset.4096mb", defaultValue: "4096 MB (FAT32)")
            }
        }
    }

    public enum SplitSizeUnit: String, CaseIterable, Equatable, Sendable {
        case kb
        case mb
        case gb

        public var multiplier: Int64 {
            switch self {
            case .kb:
                return 1_024
            case .mb:
                return 1_048_576
            case .gb:
                return 1_073_741_824
            }
        }

        public var localizedTitle: String {
            switch self {
            case .kb:
                return GotooL10n.text("fileTools.split.unit.kb", defaultValue: "KB")
            case .mb:
                return GotooL10n.text("fileTools.split.unit.mb", defaultValue: "MB")
            case .gb:
                return GotooL10n.text("fileTools.split.unit.gb", defaultValue: "GB")
            }
        }
    }

    public enum SplitSizingMode: Equatable, Sendable {
        case preset(SplitSizePreset)
        case custom(value: Int64, unit: SplitSizeUnit)
        case customBytes(Int64)
        case partCount(Int)
    }

    public struct SplitOptions: Equatable, Sendable {
        public let sourceURL: URL
        public let destinationDirectory: URL
        public let sizingMode: SplitSizingMode
        public let generateCRCFile: Bool
        public let allowOverwrite: Bool
        public let bufferSize: Int

        public init(
            sourceURL: URL,
            destinationDirectory: URL,
            sizingMode: SplitSizingMode,
            generateCRCFile: Bool = true,
            allowOverwrite: Bool = false,
            bufferSize: Int = FileSplitCombineService.defaultBufferSize
        ) {
            self.sourceURL = sourceURL
            self.destinationDirectory = destinationDirectory
            self.sizingMode = sizingMode
            self.generateCRCFile = generateCRCFile
            self.allowOverwrite = allowOverwrite
            self.bufferSize = bufferSize
        }
    }

    public struct SplitPlan: Equatable, Sendable {
        public let sourceURL: URL
        public let sourceSize: Int64
        public let partSize: Int64
        public let partCount: Int
        public let digitWidth: Int
        public let partURLs: [URL]
        public let crcFileURL: URL?
        public let conflictingURLs: [URL]
        public let availableDestinationBytes: Int64?

        public var allOutputURLs: [URL] {
            if let crcFileURL {
                return partURLs + [crcFileURL]
            }
            return partURLs
        }
    }

    public struct SplitResult: Equatable, Sendable {
        public let partURLs: [URL]
        public let crcFileURL: URL?
        public let totalBytes: Int64
        public let crc32Hex: String
    }

    // MARK: - CRC Manifest

    public struct CRCFileManifest: Equatable, Sendable {
        public let filename: String
        public let size: Int64
        public let crc32Hex: String

        public init(filename: String, size: Int64, crc32Hex: String) {
            self.filename = filename
            self.size = size
            self.crc32Hex = crc32Hex.uppercased()
        }

        public func serialize() -> String {
            "filename=\(filename)\nsize=\(size)\ncrc32=\(crc32Hex.uppercased())\n"
        }

        public static func parse(from url: URL) -> Result<CRCFileManifest, FileOpError> {
            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                return parse(text: text)
            } catch {
                return .failure(FileOpError.from(error))
            }
        }

        public static func parse(text: String) -> Result<CRCFileManifest, FileOpError> {
            var filename: String?
            var size: Int64?
            var crc32: String?

            let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: true) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard let eqIdx = line.firstIndex(of: "=") else { continue }
                let key = line[..<eqIdx].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: eqIdx)...].trimmingCharacters(in: .whitespaces)
                switch key {
                case "filename":
                    guard FileSplitCombineService.isValidSinglePathComponent(value) else {
                        return .failure(
                            FileOpError(
                                message: GotooL10n.text(
                                    "fileTools.combine.error.invalidCRCFile",
                                    defaultValue: "Invalid or incomplete .crc checksum file."
                                )
                            )
                        )
                    }
                    filename = value
                case "size":
                    if let parsed = Int64(value), parsed >= 0 {
                        size = parsed
                    }
                case "crc32":
                    let cleaned = value.uppercased()
                    if cleaned.count == 8, cleaned.allSatisfy(\.isHexDigit) {
                        crc32 = cleaned
                    }
                default:
                    break
                }
            }

            guard let filename, let size, let crc32 else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "fileTools.combine.error.invalidCRCFile",
                            defaultValue: "Invalid or incomplete .crc checksum file."
                        )
                    )
                )
            }
            return .success(CRCFileManifest(filename: filename, size: size, crc32Hex: crc32))
        }
    }

    // MARK: - Combine Models

    public struct CombineDiscoveryResult: Equatable, Sendable {
        public let partURLs: [URL]
        public let crcFileURL: URL?
        public let crcManifest: CRCFileManifest?
        public let suggestedOutputName: String
        public let totalBytes: Int64
    }

    public struct CombineOptions: Equatable, Sendable {
        public let partURLs: [URL]
        public let destinationDirectory: URL
        public let outputFileName: String
        public let crcFileURL: URL?
        public let verifyCRC: Bool
        public let allowOverwrite: Bool
        public let bufferSize: Int

        public init(
            partURLs: [URL],
            destinationDirectory: URL,
            outputFileName: String,
            crcFileURL: URL? = nil,
            verifyCRC: Bool = true,
            allowOverwrite: Bool = false,
            bufferSize: Int = FileSplitCombineService.defaultBufferSize
        ) {
            self.partURLs = partURLs
            self.destinationDirectory = destinationDirectory
            self.outputFileName = outputFileName
            self.crcFileURL = crcFileURL
            self.verifyCRC = verifyCRC
            self.allowOverwrite = allowOverwrite
            self.bufferSize = bufferSize
        }
    }

    public enum CombineVerificationStatus: Equatable, Sendable {
        case notRequested
        case noCRCFile
        case verified(crc32Hex: String)
        case sizeMismatch(expected: Int64, actual: Int64)
        case crcMismatch(expected: String, actual: String)
    }

    public struct CombineResult: Equatable, Sendable {
        public let outputURL: URL
        public let totalBytes: Int64
        public let crc32Hex: String
        public let verification: CombineVerificationStatus
    }

    // MARK: - Selection Helpers

    /// Returns `true` if `name` is a safe single path component (non-empty, not `.` or `..`,
    /// and free of `/`, `\`, and NUL `\0`).
    public static func isValidSinglePathComponent(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        guard !name.contains("/"), !name.contains("\\"), !name.contains("\0") else { return false }
        return true
    }

    /// Returns `true` if `url` points to an existing local regular file (rejecting directories,
    /// symlinks resolving to directories, and non-file/remote URLs).
    public static func isLocalRegularFile(_ url: URL, fileManager: FileManager = .default) -> Bool {
        guard url.isFileURL else { return false }
        let resolved = url.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
            return false
        }
        guard !isDir.boolValue else { return false }
        do {
            let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if values.isDirectory == true { return false }
            return values.isRegularFile ?? true
        } catch {
            return false
        }
    }

    /// Returns `true` if a `FileEntry` is eligible for `Split File…` in the context menu.
    public static func isSplittableEntry(_ entry: FileEntry) -> Bool {
        guard !entry.isRemote, !entry.isArchiveMember, entry.url.isFileURL, !entry.isDirectory else {
            return false
        }
        if entry.isSymlink {
            return isLocalRegularFile(entry.url)
        }
        return true
    }

    /// Parses a numbered split extension such as `backup.bin.001` -> `(baseName: "backup.bin", index: 1, width: 3)`.
    public static func parseNumberedPartName(_ fileName: String) -> (baseName: String, index: Int, width: Int)? {
        guard let dotIndex = fileName.lastIndex(of: ".") else { return nil }
        let baseName = String(fileName[..<dotIndex])
        let ext = String(fileName[fileName.index(after: dotIndex)...])
        guard isValidSinglePathComponent(baseName), ext.count >= 3, ext.allSatisfy(\.isASCII), ext.allSatisfy(\.isNumber) else {
            return nil
        }
        guard let index = Int(ext), index >= 1 else { return nil }
        return (baseName, index, ext.count)
    }

    /// Returns `true` if `fileName` is a first split part (`.001`, `.0001`, etc.).
    public static func isFirstSplitPartName(_ fileName: String) -> Bool {
        guard let parsed = parseNumberedPartName(fileName) else { return false }
        return parsed.index == 1
    }

    /// Returns `true` if `fileName` has a `.crc` extension (case-insensitive).
    public static func isCRCFileName(_ fileName: String) -> Bool {
        (fileName as NSString).pathExtension.lowercased() == "crc"
    }

    /// Returns `true` if the selection should expose `Combine Files…` in the context menu.
    public static func isCombinableSelection(_ entries: [FileEntry]) -> Bool {
        guard !entries.isEmpty else { return false }
        for entry in entries {
            guard !entry.isRemote, !entry.isArchiveMember, entry.url.isFileURL, !entry.isDirectory else {
                return false
            }
            if entry.isSymlink && !isLocalRegularFile(entry.url) {
                return false
            }
        }
        if entries.count >= 2 {
            return true
        }
        let name = entries[0].name
        return isFirstSplitPartName(name) || isCRCFileName(name)
    }

    /// Formats a part number with zero-padding to `width` digits (at least 3 digits).
    public static func partFileName(baseName: String, partNumber: Int, digitWidth: Int) -> String {
        let width = max(3, digitWidth)
        let numberString = String(partNumber)
        let padded =
            numberString.count < width
            ? String(repeating: "0", count: width - numberString.count) + numberString
            : numberString
        return "\(baseName).\(padded)"
    }

    public static func formatCRC32Hex(_ crc: UInt32) -> String {
        let hex = String(crc, radix: 16, uppercase: true)
        if hex.count < 8 {
            return String(repeating: "0", count: 8 - hex.count) + hex
        }
        return hex
    }

    // MARK: - Validation & Planning

    public static func validateSourceFile(
        _ url: URL,
        fileManager: FileManager = .default
    ) -> Result<Int64, FileOpError> {
        guard url.isFileURL else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileTools.splitCombine.error.remoteUnsupported",
                        defaultValue: "Split and combine currently support local files only."
                    )
                )
            )
        }
        let resolved = url.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "fileTools.splitCombine.error.fileNotFoundFormat",
                            defaultValue: "File not found: %@"
                        ),
                        url.lastPathComponent
                    )
                )
            )
        }
        guard !isDir.boolValue else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileTools.splitCombine.error.directoryUnsupported",
                        defaultValue: "Directories and symlinks to directories cannot be split or combined."
                    )
                )
            )
        }
        do {
            let values = try resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile ?? true else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "fileTools.splitCombine.error.notRegularFile",
                            defaultValue: "Only regular local files can be split or combined."
                        )
                    )
                )
            }
            let size: Int64
            if let valueSize = values.fileSize {
                size = Int64(valueSize)
            } else {
                let attrs = try fileManager.attributesOfItem(atPath: resolved.path)
                size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            }
            return .success(size)
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    public static func availableDiskSpace(at directoryURL: URL) -> Int64? {
        guard directoryURL.isFileURL else { return nil }
        let target = existingAncestorDirectory(for: directoryURL)
        do {
            let values = try target.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey,
            ])
            if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            if let available = values.volumeAvailableCapacity, available > 0 {
                return Int64(available)
            }
        } catch {
            return nil
        }
        return nil
    }

    private static func existingAncestorDirectory(for url: URL) -> URL {
        let fm = FileManager.default
        var current = url.standardizedFileURL
        while !fm.fileExists(atPath: current.path) {
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path {
                break
            }
            current = parent
        }
        return current
    }

    /// Computes a complete `SplitPlan` and validates source, sizing, part count cap, disk space, and conflicts.
    public static func planSplit(
        options: SplitOptions,
        fileManager: FileManager = .default,
        availableBytesOverride: Int64? = nil
    ) -> Result<SplitPlan, FileOpError> {
        let sizeResult = validateSourceFile(options.sourceURL, fileManager: fileManager)
        let sourceSize: Int64
        switch sizeResult {
        case .success(let bytes):
            sourceSize = bytes
        case .failure(let error):
            return .failure(error)
        }

        guard sourceSize > 0 else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileTools.split.error.emptyFile",
                        defaultValue: "Empty files (0 bytes) cannot be split."
                    )
                )
            )
        }

        guard options.destinationDirectory.isFileURL else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileTools.splitCombine.error.remoteUnsupported",
                        defaultValue: "Split and combine currently support local files only."
                    )
                )
            )
        }

        let partSize: Int64
        switch options.sizingMode {
        case .preset(let preset):
            partSize = preset.byteSize
        case .custom(let value, let unit):
            guard value > 0 else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "fileTools.split.error.invalidPartSize",
                            defaultValue: "Part size must be a positive number."
                        )
                    )
                )
            }
            let (product, overflow) = value.multipliedReportingOverflow(by: unit.multiplier)
            guard !overflow, product > 0 else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "fileTools.split.error.invalidPartSize",
                            defaultValue: "Part size must be a positive number."
                        )
                    )
                )
            }
            partSize = product
        case .customBytes(let bytes):
            guard bytes > 0 else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "fileTools.split.error.invalidPartSize",
                            defaultValue: "Part size must be a positive number."
                        )
                    )
                )
            }
            partSize = bytes
        case .partCount(let count):
            guard count >= 1 else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "fileTools.split.error.invalidPartCount",
                            defaultValue: "Part count must be at least 1."
                        )
                    )
                )
            }
            guard count <= maxPartCount else {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text(
                                "fileTools.split.error.partCountLimitFormat",
                                defaultValue: "Split would create too many parts (maximum %lld)."
                            ),
                            Int64(maxPartCount)
                        )
                    )
                )
            }
            let requested = Int64(count)
            // Overflow-free ceiling division (`sourceSize > 0 && requested > 0`).
            partSize = ((sourceSize - 1) / requested) + 1
        }

        let computedParts64 = ((sourceSize - 1) / partSize) + 1
        guard computedParts64 >= 1, computedParts64 <= Int64(maxPartCount) else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "fileTools.split.error.partCountLimitFormat",
                            defaultValue: "Split would create too many parts (maximum %lld)."
                        ),
                        Int64(maxPartCount)
                    )
                )
            )
        }

        let partCount = Int(computedParts64)
        let digitWidth = max(3, String(partCount).count)
        let baseName = options.sourceURL.lastPathComponent
        let partURLs: [URL] = (1...partCount).map { idx in
            let name = partFileName(baseName: baseName, partNumber: idx, digitWidth: digitWidth)
            return options.destinationDirectory.appendingPathComponent(name)
        }
        let crcFileURL: URL? =
            options.generateCRCFile
            ? options.destinationDirectory.appendingPathComponent("\(baseName).crc")
            : nil

        var allOutputs = partURLs
        if let crcFileURL {
            allOutputs.append(crcFileURL)
        }
        let conflictingURLs = allOutputs.filter { fileManager.fileExists(atPath: $0.path) }

        let availableBytes = availableBytesOverride ?? availableDiskSpace(at: options.destinationDirectory)
        let crcOverhead: Int64 = options.generateCRCFile ? 4_096 : 0
        let (sumRequired, requiredOverflow) = sourceSize.addingReportingOverflow(crcOverhead)
        let requiredBytes = requiredOverflow ? Int64.max : sumRequired
        if let availableBytes, availableBytes < requiredBytes {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "fileTools.splitCombine.error.insufficientDiskSpaceFormat",
                            defaultValue: "Not enough free disk space in destination (need %@, available %@)."
                        ),
                        FileSizeFormatter.formatCompact(requiredBytes),
                        FileSizeFormatter.formatCompact(availableBytes)
                    )
                )
            )
        }

        return .success(
            SplitPlan(
                sourceURL: options.sourceURL,
                sourceSize: sourceSize,
                partSize: partSize,
                partCount: partCount,
                digitWidth: digitWidth,
                partURLs: partURLs,
                crcFileURL: crcFileURL,
                conflictingURLs: conflictingURLs,
                availableDestinationBytes: availableBytes
            )
        )
    }

    // MARK: - Streaming Split

    /// Streams `options.sourceURL` into sequentially numbered raw part files using a constant-size buffer,
    /// computing IEEE 802.3 CRC32 in the same single pass. Deletes all partial outputs on cancellation or error.
    public static func split(
        options: SplitOptions,
        pauseGate: TransferPauseGate? = nil,
        fileManager: FileManager = .default,
        availableBytesOverride: Int64? = nil,
        progress: (@Sendable (_ bytesCompleted: Int64, _ totalBytes: Int64) -> Void)? = nil
    ) -> Result<SplitResult, FileOpError> {
        let planResult = planSplit(
            options: options,
            fileManager: fileManager,
            availableBytesOverride: availableBytesOverride
        )
        let plan: SplitPlan
        switch planResult {
        case .success(let p):
            plan = p
        case .failure(let err):
            return .failure(err)
        }

        if !options.allowOverwrite && !plan.conflictingURLs.isEmpty {
            let names = plan.conflictingURLs.prefix(3).map(\.lastPathComponent).joined(separator: ", ")
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "fileTools.splitCombine.error.destinationExistsFormat",
                            defaultValue: "Destination already contains existing file(s): %@"
                        ),
                        names
                    )
                )
            )
        }

        do {
            try fileManager.createDirectory(at: options.destinationDirectory, withIntermediateDirectories: true)
        } catch {
            return .failure(FileOpError.from(error))
        }

        let effectiveBufferSize = max(1, min(maxBufferSize, options.bufferSize))
        var createdURLs: [URL] = []

        func cleanupPartialOutputs() {
            for url in createdURLs {
                try? fileManager.removeItem(at: url)
            }
        }

        let inputHandle: FileHandle
        do {
            inputHandle = try FileHandle(forReadingFrom: options.sourceURL)
        } catch {
            return .failure(FileOpError.from(error))
        }
        defer {
            try? inputHandle.close()
        }

        var crc: UInt32 = 0xFFFF_FFFF
        var totalWritten: Int64 = 0
        progress?(0, plan.sourceSize)

        for partURL in plan.partURLs {
            if let pauseGate, !pauseGate.waitIfPaused() {
                cleanupPartialOutputs()
                return .failure(
                    FileOpError(
                        message: GotooL10n.text("fileTools.splitCombine.error.cancelled", defaultValue: "Operation cancelled.")
                    )
                )
            }

            if options.allowOverwrite && fileManager.fileExists(atPath: partURL.path) {
                do {
                    try fileManager.removeItem(at: partURL)
                } catch {
                    cleanupPartialOutputs()
                    return .failure(FileOpError.from(error))
                }
            }

            guard fileManager.createFile(atPath: partURL.path, contents: nil) else {
                cleanupPartialOutputs()
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text(
                                "fileTools.split.error.cannotCreatePartFormat",
                                defaultValue: "Could not create part file: %@"
                            ),
                            partURL.lastPathComponent
                        )
                    )
                )
            }
            createdURLs.append(partURL)

            let outputHandle: FileHandle
            do {
                outputHandle = try FileHandle(forWritingTo: partURL)
            } catch {
                cleanupPartialOutputs()
                return .failure(FileOpError.from(error))
            }

            var remainingForPart = min(plan.partSize, plan.sourceSize - totalWritten)
            var writeError: FileOpError?

            while remainingForPart > 0 {
                if let pauseGate, !pauseGate.waitIfPaused() {
                    try? outputHandle.close()
                    cleanupPartialOutputs()
                    return .failure(
                        FileOpError(
                            message: GotooL10n.text("fileTools.splitCombine.error.cancelled", defaultValue: "Operation cancelled.")
                        )
                    )
                }

                let readLength = Int(min(Int64(effectiveBufferSize), remainingForPart))
                let chunk: Data?
                do {
                    chunk = try inputHandle.read(upToCount: readLength)
                } catch {
                    writeError = FileOpError.from(error)
                    break
                }

                guard let chunk, !chunk.isEmpty else {
                    break
                }

                do {
                    try outputHandle.write(contentsOf: chunk)
                } catch {
                    writeError = FileOpError.from(error)
                    break
                }

                crc = FileService.updateCRC32(crc, data: chunk)
                let count64 = Int64(chunk.count)
                remainingForPart -= count64
                totalWritten += count64
                progress?(totalWritten, plan.sourceSize)
            }

            do {
                try outputHandle.close()
            } catch {
                if writeError == nil {
                    writeError = FileOpError.from(error)
                }
            }

            if let writeError {
                cleanupPartialOutputs()
                return .failure(writeError)
            }
        }

        if let pauseGate, !pauseGate.waitIfPaused() {
            cleanupPartialOutputs()
            return .failure(
                FileOpError(
                    message: GotooL10n.text("fileTools.splitCombine.error.cancelled", defaultValue: "Operation cancelled.")
                )
            )
        }

        let finalCRC = crc ^ 0xFFFF_FFFF
        let crcHex = formatCRC32Hex(finalCRC)

        if let crcFileURL = plan.crcFileURL {
            let manifest = CRCFileManifest(
                filename: options.sourceURL.lastPathComponent,
                size: totalWritten,
                crc32Hex: crcHex
            )
            let manifestData = Data(manifest.serialize().utf8)
            do {
                if options.allowOverwrite && fileManager.fileExists(atPath: crcFileURL.path) {
                    try fileManager.removeItem(at: crcFileURL)
                }
                try manifestData.write(to: crcFileURL, options: .atomic)
                createdURLs.append(crcFileURL)
            } catch {
                cleanupPartialOutputs()
                return .failure(FileOpError.from(error))
            }
        }

        progress?(totalWritten, plan.sourceSize)
        return .success(
            SplitResult(
                partURLs: plan.partURLs,
                crcFileURL: plan.crcFileURL,
                totalBytes: totalWritten,
                crc32Hex: crcHex
            )
        )
    }

    // MARK: - Combine Discovery

    /// Discovers contiguous numbered sibling parts (`.001`, `.002`, ...) and any matching `.crc` manifest
    /// from a single `.001` file, a `.crc` file, or a multi-file selection.
    public static func discoverCombineParts(
        from selectedURLs: [URL],
        fileManager: FileManager = .default
    ) -> Result<CombineDiscoveryResult, FileOpError> {
        guard !selectedURLs.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileTools.combine.error.noPartsSelected",
                        defaultValue: "Select at least one part file to combine."
                    )
                )
            )
        }

        for url in selectedURLs {
            if case .failure(let err) = validateSourceFile(url, fileManager: fileManager) {
                return .failure(err)
            }
        }

        let discoveredParts: [URL]
        var crcURL: URL?
        var crcManifest: CRCFileManifest?
        let suggestedName: String

        if selectedURLs.count == 1 {
            let first = selectedURLs[0]
            let parent = first.deletingLastPathComponent()
            let fileName = first.lastPathComponent

            if isCRCFileName(fileName) {
                crcURL = first
                let baseName: String
                switch CRCFileManifest.parse(from: first) {
                case .success(let manifest):
                    guard isValidSinglePathComponent(manifest.filename) else {
                        return .failure(
                            FileOpError(
                                message: GotooL10n.text(
                                    "fileTools.combine.error.invalidCRCFile",
                                    defaultValue: "Invalid or incomplete .crc checksum file."
                                )
                            )
                        )
                    }
                    crcManifest = manifest
                    baseName = manifest.filename
                case .failure(let err):
                    return .failure(err)
                }
                let contiguous = discoverContiguousParts(in: parent, baseName: baseName, fileManager: fileManager)
                guard !contiguous.isEmpty else {
                    return .failure(
                        FileOpError(
                            message: String(
                                format: GotooL10n.text(
                                    "fileTools.combine.error.noMatchingPartsForCRCFormat",
                                    defaultValue: "No numbered part files found for %@."
                                ),
                                baseName
                            )
                        )
                    )
                }
                discoveredParts = contiguous
                suggestedName = crcManifest?.filename ?? baseName
            } else if let parsed = parseNumberedPartName(fileName) {
                let contiguous = discoverContiguousParts(
                    in: parent,
                    baseName: parsed.baseName,
                    preferredWidth: parsed.width,
                    fileManager: fileManager
                )
                discoveredParts = contiguous.isEmpty ? [first] : contiguous
                let candidateCRC = parent.appendingPathComponent("\(parsed.baseName).crc")
                if isLocalRegularFile(candidateCRC, fileManager: fileManager) {
                    crcURL = candidateCRC
                    if case .success(let manifest) = CRCFileManifest.parse(from: candidateCRC) {
                        crcManifest = manifest
                    }
                }
                suggestedName = crcManifest?.filename ?? parsed.baseName
            } else {
                discoveredParts = [first]
                suggestedName = "\(fileName).combined"
            }
        } else {
            // Multiple selected files: filter out any `.crc` file from the part list and attach it as manifest.
            var partCandidates: [URL] = []
            for url in selectedURLs {
                if isCRCFileName(url.lastPathComponent) && crcURL == nil {
                    crcURL = url
                    if case .success(let manifest) = CRCFileManifest.parse(from: url) {
                        crcManifest = manifest
                    }
                } else {
                    partCandidates.append(url)
                }
            }
            guard !partCandidates.isEmpty else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "fileTools.combine.error.noPartsSelected",
                            defaultValue: "Select at least one part file to combine."
                        )
                    )
                )
            }

            let parsedAll = partCandidates.compactMap { url -> (url: URL, base: String, index: Int)? in
                guard let p = parseNumberedPartName(url.lastPathComponent) else { return nil }
                return (url, p.baseName, p.index)
            }
            if parsedAll.count == partCandidates.count,
                let firstBase = parsedAll.first?.base,
                parsedAll.allSatisfy({ $0.base == firstBase })
            {
                discoveredParts = parsedAll.sorted { $0.index < $1.index }.map(\.url)
                if crcURL == nil {
                    let candidateCRC = discoveredParts[0].deletingLastPathComponent().appendingPathComponent("\(firstBase).crc")
                    if isLocalRegularFile(candidateCRC, fileManager: fileManager) {
                        crcURL = candidateCRC
                        if case .success(let manifest) = CRCFileManifest.parse(from: candidateCRC) {
                            crcManifest = manifest
                        }
                    }
                }
                suggestedName = crcManifest?.filename ?? firstBase
            } else {
                discoveredParts = partCandidates
                if let firstParsed = parseNumberedPartName(partCandidates[0].lastPathComponent) {
                    suggestedName = crcManifest?.filename ?? firstParsed.baseName
                } else {
                    suggestedName = crcManifest?.filename ?? "\(partCandidates[0].lastPathComponent).combined"
                }
            }
        }

        guard isValidSinglePathComponent(suggestedName) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileTools.combine.error.invalidOutputName",
                        defaultValue: "Output file name is invalid."
                    )
                )
            )
        }

        var totalBytes: Int64 = 0
        for part in discoveredParts {
            switch validateSourceFile(part, fileManager: fileManager) {
            case .success(let size):
                let (sum, overflow) = totalBytes.addingReportingOverflow(size)
                guard !overflow else {
                    return .failure(
                        FileOpError(
                            message: GotooL10n.text(
                                "fileTools.combine.error.totalSizeOverflow",
                                defaultValue: "Combined file size exceeds the maximum supported limit."
                            )
                        )
                    )
                }
                totalBytes = sum
            case .failure(let err):
                return .failure(err)
            }
        }

        return .success(
            CombineDiscoveryResult(
                partURLs: discoveredParts,
                crcFileURL: crcURL,
                crcManifest: crcManifest,
                suggestedOutputName: suggestedName,
                totalBytes: totalBytes
            )
        )
    }

    private static func discoverContiguousParts(
        in directory: URL,
        baseName: String,
        preferredWidth: Int? = nil,
        fileManager: FileManager
    ) -> [URL] {
        guard isValidSinglePathComponent(baseName) else { return [] }
        let candidateWidths: [Int]
        if let preferredWidth {
            candidateWidths = [preferredWidth]
        } else {
            candidateWidths = [3, 4, 5]
        }

        var chosenWidth: Int?
        for width in candidateWidths {
            let firstURL = directory.appendingPathComponent(partFileName(baseName: baseName, partNumber: 1, digitWidth: width))
            if isLocalRegularFile(firstURL, fileManager: fileManager) {
                chosenWidth = width
                break
            }
        }
        guard let width = chosenWidth else { return [] }

        var parts: [URL] = []
        var index = 1
        while index <= maxPartCount {
            let candidate = directory.appendingPathComponent(partFileName(baseName: baseName, partNumber: index, digitWidth: width))
            guard isLocalRegularFile(candidate, fileManager: fileManager) else {
                break
            }
            parts.append(candidate)
            index += 1
        }
        return parts
    }

    // MARK: - Streaming Combine

    /// Streams `options.partURLs` sequentially into a staging file inside `options.destinationDirectory`,
    /// verifies optional `.crc` size and IEEE 802.3 CRC32 in the same single pass, and atomically moves
    /// the staging file into place. Deletes the staging file on cancellation, error, or checksum mismatch.
    public static func combine(
        options: CombineOptions,
        pauseGate: TransferPauseGate? = nil,
        fileManager: FileManager = .default,
        availableBytesOverride: Int64? = nil,
        progress: (@Sendable (_ bytesCompleted: Int64, _ totalBytes: Int64) -> Void)? = nil
    ) -> Result<CombineResult, FileOpError> {
        guard !options.partURLs.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileTools.combine.error.noPartsSelected",
                        defaultValue: "Select at least one part file to combine."
                    )
                )
            )
        }

        guard options.destinationDirectory.isFileURL else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileTools.splitCombine.error.remoteUnsupported",
                        defaultValue: "Split and combine currently support local files only."
                    )
                )
            )
        }

        let trimmedName = options.outputFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidSinglePathComponent(trimmedName) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileTools.combine.error.invalidOutputName",
                        defaultValue: "Output file name is invalid."
                    )
                )
            )
        }

        var totalBytes: Int64 = 0
        for part in options.partURLs {
            switch validateSourceFile(part, fileManager: fileManager) {
            case .success(let bytes):
                let (sum, overflow) = totalBytes.addingReportingOverflow(bytes)
                guard !overflow else {
                    return .failure(
                        FileOpError(
                            message: GotooL10n.text(
                                "fileTools.combine.error.totalSizeOverflow",
                                defaultValue: "Combined file size exceeds the maximum supported limit."
                            )
                        )
                    )
                }
                totalBytes = sum
            case .failure(let err):
                return .failure(err)
            }
        }

        var parsedManifest: CRCFileManifest?
        if options.verifyCRC, let crcURL = options.crcFileURL {
            switch CRCFileManifest.parse(from: crcURL) {
            case .success(let manifest):
                parsedManifest = manifest
            case .failure(let err):
                return .failure(err)
            }
        }

        let finalURL = options.destinationDirectory.appendingPathComponent(trimmedName)
        if !options.allowOverwrite && fileManager.fileExists(atPath: finalURL.path) {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "fileTools.splitCombine.error.destinationExistsFormat",
                            defaultValue: "Destination already contains existing file(s): %@"
                        ),
                        finalURL.lastPathComponent
                    )
                )
            )
        }

        let availableBytes = availableBytesOverride ?? availableDiskSpace(at: options.destinationDirectory)
        if let availableBytes, availableBytes < totalBytes {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "fileTools.splitCombine.error.insufficientDiskSpaceFormat",
                            defaultValue: "Not enough free disk space in destination (need %@, available %@)."
                        ),
                        FileSizeFormatter.formatCompact(totalBytes),
                        FileSizeFormatter.formatCompact(availableBytes)
                    )
                )
            )
        }

        do {
            try fileManager.createDirectory(at: options.destinationDirectory, withIntermediateDirectories: true)
        } catch {
            return .failure(FileOpError.from(error))
        }

        let stagingName = ".\(trimmedName).gotoo-combine-\(UUID().uuidString).tmp"
        let stagingURL = options.destinationDirectory.appendingPathComponent(stagingName)

        func cleanupStaging() {
            try? fileManager.removeItem(at: stagingURL)
        }

        guard fileManager.createFile(atPath: stagingURL.path, contents: nil) else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "fileTools.combine.error.cannotCreateOutputFormat",
                            defaultValue: "Could not create staging output file: %@"
                        ),
                        trimmedName
                    )
                )
            )
        }

        let outputHandle: FileHandle
        do {
            outputHandle = try FileHandle(forWritingTo: stagingURL)
        } catch {
            cleanupStaging()
            return .failure(FileOpError.from(error))
        }

        let effectiveBufferSize = max(1, min(maxBufferSize, options.bufferSize))
        var crc: UInt32 = 0xFFFF_FFFF
        var totalWritten: Int64 = 0
        progress?(0, totalBytes)

        for partURL in options.partURLs {
            if let pauseGate, !pauseGate.waitIfPaused() {
                try? outputHandle.close()
                cleanupStaging()
                return .failure(
                    FileOpError(
                        message: GotooL10n.text("fileTools.splitCombine.error.cancelled", defaultValue: "Operation cancelled.")
                    )
                )
            }

            let inputHandle: FileHandle
            do {
                inputHandle = try FileHandle(forReadingFrom: partURL)
            } catch {
                try? outputHandle.close()
                cleanupStaging()
                return .failure(FileOpError.from(error))
            }

            var partError: FileOpError?
            while true {
                if let pauseGate, !pauseGate.waitIfPaused() {
                    try? inputHandle.close()
                    try? outputHandle.close()
                    cleanupStaging()
                    return .failure(
                        FileOpError(
                            message: GotooL10n.text("fileTools.splitCombine.error.cancelled", defaultValue: "Operation cancelled.")
                        )
                    )
                }

                let chunk: Data?
                do {
                    chunk = try inputHandle.read(upToCount: effectiveBufferSize)
                } catch {
                    partError = FileOpError.from(error)
                    break
                }

                guard let chunk, !chunk.isEmpty else {
                    break
                }

                do {
                    try outputHandle.write(contentsOf: chunk)
                } catch {
                    partError = FileOpError.from(error)
                    break
                }

                crc = FileService.updateCRC32(crc, data: chunk)
                let (nextWritten, writeOverflow) = totalWritten.addingReportingOverflow(Int64(chunk.count))
                if writeOverflow {
                    partError = FileOpError(
                        message: GotooL10n.text(
                            "fileTools.combine.error.totalSizeOverflow",
                            defaultValue: "Combined file size exceeds the maximum supported limit."
                        )
                    )
                    break
                }
                totalWritten = nextWritten
                progress?(totalWritten, totalBytes)
            }

            try? inputHandle.close()

            if let partError {
                try? outputHandle.close()
                cleanupStaging()
                return .failure(partError)
            }
        }

        do {
            try outputHandle.close()
        } catch {
            cleanupStaging()
            return .failure(FileOpError.from(error))
        }

        if let pauseGate, !pauseGate.waitIfPaused() {
            cleanupStaging()
            return .failure(
                FileOpError(
                    message: GotooL10n.text("fileTools.splitCombine.error.cancelled", defaultValue: "Operation cancelled.")
                )
            )
        }

        let finalCRC = crc ^ 0xFFFF_FFFF
        let crcHex = formatCRC32Hex(finalCRC)

        let verification: CombineVerificationStatus
        if !options.verifyCRC {
            verification = .notRequested
        } else if let manifest = parsedManifest {
            if manifest.size != totalWritten {
                cleanupStaging()
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text(
                                "fileTools.combine.error.sizeMismatchFormat",
                                defaultValue: "Combined size mismatch: expected %lld bytes, got %lld bytes."
                            ),
                            manifest.size,
                            totalWritten
                        )
                    )
                )
            }
            if manifest.crc32Hex.uppercased() != crcHex {
                cleanupStaging()
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text(
                                "fileTools.combine.error.crcMismatchFormat",
                                defaultValue: "CRC32 checksum mismatch: expected %@, got %@."
                            ),
                            manifest.crc32Hex.uppercased(),
                            crcHex
                        )
                    )
                )
            }
            verification = .verified(crc32Hex: crcHex)
        } else {
            verification = .noCRCFile
        }

        do {
            if fileManager.fileExists(atPath: finalURL.path) {
                guard options.allowOverwrite else {
                    cleanupStaging()
                    return .failure(
                        FileOpError(
                            message: String(
                                format: GotooL10n.text(
                                    "fileTools.splitCombine.error.destinationExistsFormat",
                                    defaultValue: "Destination already contains existing file(s): %@"
                                ),
                                finalURL.lastPathComponent
                            )
                        )
                    )
                }
                _ = try fileManager.replaceItemAt(finalURL, withItemAt: stagingURL)
            } else {
                try fileManager.moveItem(at: stagingURL, to: finalURL)
            }
        } catch {
            cleanupStaging()
            return .failure(FileOpError.from(error))
        }

        progress?(totalWritten, totalBytes)
        return .success(
            CombineResult(
                outputURL: finalURL,
                totalBytes: totalWritten,
                crc32Hex: crcHex,
                verification: verification
            )
        )
    }
}
