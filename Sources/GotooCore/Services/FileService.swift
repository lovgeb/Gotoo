import AppKit
import CryptoKit
import Darwin
import Foundation
import GotooAI
import os
import zlib

public enum ArchivePasswordErrorKind: String, Equatable, Sendable {
    case passwordRequired
    case wrongPassword
}

public struct FileOpError: Error, Sendable {
    public let message: String
    public let recoverySuggestion: String?
    public let technicalDetail: String?
    public let archiveErrorKind: ArchivePasswordErrorKind?
    public let sshHostKeyMismatch: SSHHostKeyMismatchInfo?

    public var localizedDescription: String { message }

    public var isArchivePasswordRequired: Bool { archiveErrorKind == .passwordRequired }
    public var isArchiveWrongPassword: Bool { archiveErrorKind == .wrongPassword }
    public var isArchivePasswordError: Bool { archiveErrorKind != nil }
    public var isSSHHostKeyMismatch: Bool { sshHostKeyMismatch != nil }

    public var inlineSummary: String {
        UserFacingError(
            message: message,
            recoverySuggestion: recoverySuggestion,
            technicalDetail: technicalDetail
        ).inlineSummary
    }

    public init(
        message: String,
        recoverySuggestion: String? = nil,
        technicalDetail: String? = nil,
        archiveErrorKind: ArchivePasswordErrorKind? = nil,
        sshHostKeyMismatch: SSHHostKeyMismatchInfo? = nil
    ) {
        self.message = message
        self.recoverySuggestion = recoverySuggestion
        self.technicalDetail = technicalDetail
        self.archiveErrorKind = archiveErrorKind
        self.sshHostKeyMismatch = sshHostKeyMismatch
    }

    public static func archivePasswordRequired(archiveName: String) -> FileOpError {
        FileOpError(
            message: String(
                format: GotooL10n.text(
                    "fileOp.error.archivePasswordRequired",
                    defaultValue: "Archive \"%@\" is password-protected"
                ),
                archiveName
            ),
            recoverySuggestion: GotooL10n.text(
                "fileOp.recovery.archivePasswordRequired",
                defaultValue: "Enter the archive password to continue."
            ),
            archiveErrorKind: .passwordRequired
        )
    }

    public static func archiveWrongPassword(archiveName: String) -> FileOpError {
        FileOpError(
            message: String(
                format: GotooL10n.text(
                    "fileOp.error.archiveWrongPassword",
                    defaultValue: "Incorrect password for archive \"%@\""
                ),
                archiveName
            ),
            recoverySuggestion: GotooL10n.text(
                "fileOp.recovery.archiveWrongPassword",
                defaultValue: "Check the password and try again."
            ),
            archiveErrorKind: .wrongPassword
        )
    }

    public static func from(_ error: Error, action: String? = nil) -> FileOpError {
        UserFacingErrorMapper.fileOpError(from: error, action: action)
    }
}

public enum DirectoryLoadError: Error, Equatable, Sendable {
    case permissionDenied(path: String)
    case notFound(path: String)
    case notADirectory(path: String)
    case volumeUnavailable(path: String)
    case sshHostKeyMismatch(path: String, info: SSHHostKeyMismatchInfo)
    case readFailed(path: String, message: String)

    public var isPermissionDenied: Bool {
        if case .permissionDenied = self {
            return true
        }
        return false
    }

    public var isSSHHostKeyMismatch: Bool {
        if case .sshHostKeyMismatch = self {
            return true
        }
        return false
    }

    public var sshHostKeyMismatchInfo: SSHHostKeyMismatchInfo? {
        if case .sshHostKeyMismatch(_, let info) = self {
            return info
        }
        return nil
    }

    public var showsPrivacySettingsAction: Bool {
        isPermissionDenied
    }

    public var showsHostKeyRecoveryAction: Bool {
        isSSHHostKeyMismatch
    }

    public var showsTranscriptAction: Bool {
        if case .sshHostKeyMismatch = self {
            return true
        }
        return false
    }

    public var path: String {
        switch self {
        case .permissionDenied(let path):
            return path
        case .notFound(let path):
            return path
        case .notADirectory(let path):
            return path
        case .volumeUnavailable(let path):
            return path
        case .sshHostKeyMismatch(let path, _):
            return path
        case .readFailed(let path, _):
            return path
        }
    }

    public var url: URL {
        URL(fileURLWithPath: path)
    }

    public var displayName: String {
        let name = url.lastPathComponent
        return name.isEmpty ? path : name
    }

    public var symbolName: String {
        switch self {
        case .permissionDenied:
            return "lock.shield.fill"
        case .notFound:
            return "folder.badge.questionmark"
        case .notADirectory:
            return "doc.questionmark"
        case .volumeUnavailable:
            return "externaldrive.badge.xmark"
        case .sshHostKeyMismatch:
            return "key.horizontal.fill"
        case .readFailed:
            return "exclamationmark.triangle.fill"
        }
    }

    public var title: String {
        switch self {
        case .permissionDenied:
            return GotooL10n.text("dirLoad.error.permissionDenied.title", defaultValue: "Unable to Access This Folder")
        case .notFound:
            return GotooL10n.text("dirLoad.error.notFound.title", defaultValue: "Folder Not Found")
        case .notADirectory:
            return GotooL10n.text("dirLoad.error.notADirectory.title", defaultValue: "This Path Is Not a Folder")
        case .volumeUnavailable:
            return GotooL10n.text("dirLoad.error.volumeUnavailable.title", defaultValue: "This Volume or Drive Is Unavailable")
        case .sshHostKeyMismatch(_, let info):
            return info.isUnknownHostKey
                ? GotooL10n.text("dirLoad.error.sshHostKeyUnknown.title", defaultValue: "Verify SSH Host Key")
                : GotooL10n.text("dirLoad.error.sshHostKeyMismatch.title", defaultValue: "SSH Host Key Has Changed")
        case .readFailed:
            return GotooL10n.text("dirLoad.error.readFailed.title", defaultValue: "Unable to Read This Folder")
        }
    }

    public var detailMessage: String {
        switch self {
        case .permissionDenied:
            return String(
                format: GotooL10n.text(
                    "dirLoad.error.permissionDenied.detail",
                    defaultValue:
                        "macOS privacy protection or folder permissions prevented Gotoo from reading \"%@\". Grant Full Disk Access in System Settings › Privacy & Security, then return to Gotoo to refresh automatically."
                ),
                displayName
            )
        case .notFound:
            return String(
                format: GotooL10n.text(
                    "dirLoad.error.notFound.detail",
                    defaultValue: "The folder \"%@\" does not exist, or it has been moved, renamed, or deleted."
                ),
                displayName
            )
        case .notADirectory:
            return String(
                format: GotooL10n.text(
                    "dirLoad.error.notADirectory.detail",
                    defaultValue: "The path \"%@\" points to a file rather than a folder and cannot be browsed as a folder."
                ),
                displayName
            )
        case .volumeUnavailable:
            return String(
                format: GotooL10n.text(
                    "dirLoad.error.volumeUnavailable.detail",
                    defaultValue: "The external drive or network volume \"%@\" is disconnected. Reconnect it and try again."
                ),
                displayName
            )
        case .sshHostKeyMismatch(_, let info):
            return String(
                format: GotooL10n.text(
                    "dirLoad.error.sshHostKeyMismatch.detail",
                    defaultValue: "The SSH host key for \"%@\" could not be verified. Inspect the server's SHA-256 fingerprint before reconnecting."
                ),
                info.displayTarget
            )
        case .readFailed(_, let message):
            return message.isEmpty
                ? String(
                    format: GotooL10n.text(
                        "dirLoad.error.readFailed.detail",
                        defaultValue: "An unknown error occurred while reading \"%@\"."
                    ),
                    displayName
                )
                : message
        }
    }

    public var shortReason: String {
        switch self {
        case .permissionDenied:
            return GotooL10n.text("dirLoad.error.permissionDenied.short", defaultValue: "No permission to read this folder")
        case .notFound:
            return GotooL10n.text("dirLoad.error.notFound.short", defaultValue: "This folder no longer exists")
        case .notADirectory:
            return GotooL10n.text("dirLoad.error.notADirectory.short", defaultValue: "This path is not a folder")
        case .volumeUnavailable:
            return GotooL10n.text("dirLoad.error.volumeUnavailable.short", defaultValue: "This volume is currently unavailable")
        case .sshHostKeyMismatch(_, let info):
            return String(
                format: GotooL10n.text(
                    "dirLoad.error.sshHostKeyMismatch.short",
                    defaultValue: "SSH host key verification failed for %@"
                ),
                info.displayTarget
            )
        case .readFailed(_, let message):
            return message.isEmpty
                ? GotooL10n.text("dirLoad.error.readFailed.short", defaultValue: "I/O error while reading folder")
                : message
        }
    }

    public var statusMessage: String {
        switch self {
        case .permissionDenied:
            return String(
                format: GotooL10n.text(
                    "dirLoad.error.permissionDenied.status",
                    defaultValue: "No permission to access \"%@\" · Grant Full Disk Access in System Settings"
                ),
                displayName
            )
        case .notFound:
            return String(
                format: GotooL10n.text("dirLoad.error.notFound.status", defaultValue: "Path not found · %@"),
                displayName
            )
        case .notADirectory:
            return String(
                format: GotooL10n.text("dirLoad.error.notADirectory.status", defaultValue: "Target is not a folder · %@"),
                displayName
            )
        case .volumeUnavailable:
            return String(
                format: GotooL10n.text("dirLoad.error.volumeUnavailable.status", defaultValue: "Volume unavailable · %@"),
                displayName
            )
        case .sshHostKeyMismatch(_, let info):
            return String(
                format: GotooL10n.text(
                    "dirLoad.error.sshHostKeyMismatch.status",
                    defaultValue: "SSH host key mismatch · %@"
                ),
                info.displayTarget
            )
        case .readFailed(_, let message):
            return message.isEmpty
                ? String(
                    format: GotooL10n.text("dirLoad.error.readFailed.status", defaultValue: "Unable to read \"%@\""),
                    displayName
                )
                : String(
                    format: GotooL10n.text("dirLoad.error.readFailed.statusDetail", defaultValue: "Unable to read \"%@\" · %@"),
                    displayName,
                    message
                )
        }
    }

    public var statusSummary: String {
        statusMessage
    }
}

public typealias OpResult = Result<Void, FileOpError>

public enum ConflictPolicy: Sendable {
    case keepBoth
    case overwrite
    case resume
    case skip
    case merge
    case overwriteIfNewer
    case overwriteIfDifferentSize
    case overwriteIfLarger

    public var isConditional: Bool {
        switch self {
        case .overwriteIfNewer, .overwriteIfDifferentSize, .overwriteIfLarger:
            return true
        case .keepBoth, .overwrite, .resume, .skip, .merge:
            return false
        }
    }
}

public enum ConditionalConflictEvaluator: Sendable {
    public enum Reason: Equatable, Hashable, Sendable {
        case unconditional
        case directoryConflict
        case missingModificationDate
        case missingFileSize
        case sourceNewer
        case sourceOlder
        case sameModificationDate
        case differentFileSize
        case sameFileSize
        case sourceLarger
        case sourceSmaller
    }

    public struct Evaluation: Equatable, Hashable, Sendable {
        public let resolvedPolicy: ConflictPolicy
        public let reason: Reason

        public init(resolvedPolicy: ConflictPolicy, reason: Reason) {
            self.resolvedPolicy = resolvedPolicy
            self.reason = reason
        }
    }

    /// Evaluates conditional conflict policies using source and existing `FileEntry` metadata
    /// and returns both the resolved policy and a typed reason code.
    /// Deterministic fallbacks:
    /// - Non-conditional policies are returned unchanged.
    /// - Directory conflicts under conditional file rules resolve to `.skip`.
    /// - Missing required timestamp or size metadata resolves to `.skip`.
    public static func evaluate(
        policy: ConflictPolicy,
        source: FileEntry,
        existing: FileEntry
    ) -> Evaluation {
        guard policy.isConditional else {
            return Evaluation(resolvedPolicy: policy, reason: .unconditional)
        }
        guard !source.isDirectory, !existing.isDirectory else {
            return Evaluation(resolvedPolicy: .skip, reason: .directoryConflict)
        }
        switch policy {
        case .overwriteIfNewer:
            guard let srcDate = source.modificationDate, let dstDate = existing.modificationDate else {
                return Evaluation(resolvedPolicy: .skip, reason: .missingModificationDate)
            }
            if srcDate > dstDate {
                return Evaluation(resolvedPolicy: .overwrite, reason: .sourceNewer)
            }
            if srcDate == dstDate {
                return Evaluation(resolvedPolicy: .skip, reason: .sameModificationDate)
            }
            return Evaluation(resolvedPolicy: .skip, reason: .sourceOlder)
        case .overwriteIfDifferentSize:
            guard let srcSize = source.fileSize, let dstSize = existing.fileSize else {
                return Evaluation(resolvedPolicy: .skip, reason: .missingFileSize)
            }
            return srcSize != dstSize
                ? Evaluation(resolvedPolicy: .overwrite, reason: .differentFileSize)
                : Evaluation(resolvedPolicy: .skip, reason: .sameFileSize)
        case .overwriteIfLarger:
            guard let srcSize = source.fileSize, let dstSize = existing.fileSize else {
                return Evaluation(resolvedPolicy: .skip, reason: .missingFileSize)
            }
            if srcSize > dstSize {
                return Evaluation(resolvedPolicy: .overwrite, reason: .sourceLarger)
            }
            if srcSize == dstSize {
                return Evaluation(resolvedPolicy: .skip, reason: .sameFileSize)
            }
            return Evaluation(resolvedPolicy: .skip, reason: .sourceSmaller)
        case .keepBoth, .overwrite, .resume, .skip, .merge:
            return Evaluation(resolvedPolicy: policy, reason: .unconditional)
        }
    }

    /// Evaluates conditional conflict policies for local file URLs via `FileService.makeEntry(for:)`.
    public static func evaluate(
        policy: ConflictPolicy,
        sourceURL: URL,
        existingURL: URL
    ) -> Evaluation {
        guard policy.isConditional else {
            return Evaluation(resolvedPolicy: policy, reason: .unconditional)
        }
        return evaluate(
            policy: policy,
            source: FileService.makeEntry(for: sourceURL),
            existing: FileService.makeEntry(for: existingURL)
        )
    }

    /// Evaluates conditional conflict policies using source and existing `FileEntry` metadata.
    /// Deterministic fallbacks:
    /// - Non-conditional policies are returned unchanged.
    /// - Directory conflicts under conditional file rules resolve to `.skip`.
    /// - Missing required timestamp or size metadata resolves to `.skip`.
    public static func resolve(
        policy: ConflictPolicy,
        source: FileEntry,
        existing: FileEntry
    ) -> ConflictPolicy {
        evaluate(policy: policy, source: source, existing: existing).resolvedPolicy
    }

    /// Evaluates conditional conflict policies for local file URLs via `FileService.makeEntry(for:)`.
    public static func resolve(
        policy: ConflictPolicy,
        sourceURL: URL,
        existingURL: URL
    ) -> ConflictPolicy {
        evaluate(policy: policy, sourceURL: sourceURL, existingURL: existingURL).resolvedPolicy
    }
}

public enum PathCopyStyle: Sendable {
    case posix
    case shellEscaped
    case filename
    case fileURL
}

public enum DirectoryListingFormat: String, CaseIterable, Equatable, Hashable, Sendable {
    case tsv
    case csv
    case markdown
    case plainText

    public var fileExtension: String {
        switch self {
        case .tsv: return "tsv"
        case .csv: return "csv"
        case .markdown: return "md"
        case .plainText: return "txt"
        }
    }

    public var localizedTitle: String {
        switch self {
        case .tsv:
            return GotooL10n.text("listingExport.format.tsv", defaultValue: "Tab-Separated (TSV)")
        case .csv:
            return GotooL10n.text("listingExport.format.csv", defaultValue: "Comma-Separated (CSV)")
        case .markdown:
            return GotooL10n.text("listingExport.format.markdown", defaultValue: "Markdown Table (.md)")
        case .plainText:
            return GotooL10n.text("listingExport.format.plainText", defaultValue: "Plain Text (.txt)")
        }
    }
}

public struct DirectoryListingExportOptions: Equatable, Hashable, Sendable {
    public var visibleColumnIDs: [String]
    public var includeHeader: Bool
    public var includeFullPath: Bool

    public init(
        visibleColumnIDs: [String] = ["name", "size", "kind", "date"],
        includeHeader: Bool = true,
        includeFullPath: Bool = false
    ) {
        self.visibleColumnIDs = visibleColumnIDs
        self.includeHeader = includeHeader
        self.includeFullPath = includeFullPath
    }
}

public enum ArchiveFormat: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case zip = "ZIP (.zip)"
    case sevenZ = "7Z (.7z)"
    case tarGz = "TAR.GZ (.tar.gz)"
    case tarBz2 = "TAR.BZ2 (.tar.bz2)"
    case tarXz = "TAR.XZ (.tar.xz)"

    public var fileExtension: String {
        switch self {
        case .zip: return "zip"
        case .sevenZ: return "7z"
        case .tarGz: return "tar.gz"
        case .tarBz2: return "tar.bz2"
        case .tarXz: return "tar.xz"
        }
    }

    public var supportsEncryption: Bool {
        switch self {
        case .zip, .sevenZ: return true
        case .tarGz, .tarBz2, .tarXz: return false
        }
    }

    public var supportsSplitVolumes: Bool {
        switch self {
        case .zip, .sevenZ: return true
        case .tarGz, .tarBz2, .tarXz: return false
        }
    }

    public var supportedEncryptionMethods: [ArchiveEncryptionMethod] {
        switch self {
        case .zip: return [.none, .aes256, .zipCrypto]
        case .sevenZ: return [.none, .aes256]
        case .tarGz, .tarBz2, .tarXz: return [.none]
        }
    }
}

public enum ArchiveCompressionLevel: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case store
    case fast
    case normal
    case maximum

    public var localizedTitle: String {
        switch self {
        case .store:
            return GotooL10n.text("fileTools.compress.level.store", defaultValue: "Store (No Compression)")
        case .fast:
            return GotooL10n.text("fileTools.compress.level.fast", defaultValue: "Fast")
        case .normal:
            return GotooL10n.text("fileTools.compress.level.normal", defaultValue: "Normal")
        case .maximum:
            return GotooL10n.text("fileTools.compress.level.maximum", defaultValue: "Maximum")
        }
    }

    internal var sevenZZLevel: String {
        switch self {
        case .store: return "0"
        case .fast: return "1"
        case .normal: return "5"
        case .maximum: return "9"
        }
    }

    internal var zipFlag: String {
        switch self {
        case .store: return "-0"
        case .fast: return "-1"
        case .normal: return "-6"
        case .maximum: return "-9"
        }
    }

    internal var gzipEnvFlag: String {
        switch self {
        case .store, .fast: return "-1"
        case .normal: return "-6"
        case .maximum: return "-9"
        }
    }

    internal var bzip2EnvFlag: String {
        switch self {
        case .store, .fast: return "-1"
        case .normal: return "-6"
        case .maximum: return "-9"
        }
    }

    internal var xzEnvFlag: String {
        switch self {
        case .store: return "-0"
        case .fast: return "-1"
        case .normal: return "-6"
        case .maximum: return "-9"
        }
    }
}

public enum ArchiveEncryptionMethod: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case none
    case aes256
    case zipCrypto

    public var localizedTitle: String {
        switch self {
        case .none:
            return GotooL10n.text("fileTools.compress.encryption.none", defaultValue: "None")
        case .aes256:
            return GotooL10n.text("fileTools.compress.encryption.aes256", defaultValue: "AES-256")
        case .zipCrypto:
            return GotooL10n.text("fileTools.compress.encryption.zipCrypto", defaultValue: "ZipCrypto (Legacy)")
        }
    }
}

public struct ArchiveCreationOptions: Codable, Equatable, Hashable, Sendable {
    public var format: ArchiveFormat
    public var compressionLevel: ArchiveCompressionLevel
    public var encryptionMethod: ArchiveEncryptionMethod
    public var encryptFileNames: Bool
    public var splitVolumeSizeMB: Int?

    public init(
        format: ArchiveFormat = .zip,
        compressionLevel: ArchiveCompressionLevel = .normal,
        encryptionMethod: ArchiveEncryptionMethod = .none,
        encryptFileNames: Bool = false,
        splitVolumeSizeMB: Int? = nil
    ) {
        self.format = format
        self.compressionLevel = compressionLevel
        self.encryptionMethod = encryptionMethod
        self.encryptFileNames = encryptFileNames
        if let split = splitVolumeSizeMB, split > 0 {
            self.splitVolumeSizeMB = split
        } else {
            self.splitVolumeSizeMB = nil
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(ArchiveFormat.self, forKey: .format) ?? .zip
        compressionLevel = try c.decodeIfPresent(ArchiveCompressionLevel.self, forKey: .compressionLevel) ?? .normal
        encryptionMethod = try c.decodeIfPresent(ArchiveEncryptionMethod.self, forKey: .encryptionMethod) ?? .none
        encryptFileNames = try c.decodeIfPresent(Bool.self, forKey: .encryptFileNames) ?? false
        if let split = try c.decodeIfPresent(Int.self, forKey: .splitVolumeSizeMB), split > 0 {
            splitVolumeSizeMB = split
        } else {
            splitVolumeSizeMB = nil
        }
    }

    public var requiresSevenZZ: Bool {
        format == .sevenZ || (format == .zip && encryptionMethod == .aes256)
    }

    public var isEncrypted: Bool {
        format.supportsEncryption && encryptionMethod != .none
    }
}

public struct FileHashResult: Sendable, Equatable {
    public let fileName: String
    public let byteCount: Int64
    public let md5: String
    public let sha1: String
    public let sha256: String
    public let sha384: String
    public let sha512: String
    public let crc32: String

    public func matchingAlgorithm(for expected: String) -> String? {
        let needle = expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        let pairs: [(String, String)] = [
            ("MD5", md5),
            ("SHA-1", sha1),
            ("SHA-256", sha256),
            ("SHA-384", sha384),
            ("SHA-512", sha512),
            ("CRC32", crc32),
        ]
        for (name, val) in pairs where val.lowercased() == needle {
            return name
        }
        return nil
    }

    public func merging(_ other: FileHashResult) -> FileHashResult {
        FileHashResult(
            fileName: fileName.isEmpty ? other.fileName : fileName,
            byteCount: other.byteCount > 0 ? other.byteCount : byteCount,
            md5: other.md5.isEmpty ? md5 : other.md5,
            sha1: other.sha1.isEmpty ? sha1 : other.sha1,
            sha256: other.sha256.isEmpty ? sha256 : other.sha256,
            sha384: other.sha384.isEmpty ? sha384 : other.sha384,
            sha512: other.sha512.isEmpty ? sha512 : other.sha512,
            crc32: other.crc32.isEmpty ? crc32 : other.crc32
        )
    }
}

public struct BatchHashTarget: Sendable, Equatable {
    public let url: URL
    public let relativePath: String
    public let rootURL: URL
    public let byteCount: Int64

    public init(url: URL, relativePath: String, rootURL: URL, byteCount: Int64) {
        self.url = url
        self.relativePath = relativePath
        self.rootURL = rootURL
        self.byteCount = byteCount
    }
}

public struct BatchHashEnumerationError: Sendable {
    public let url: URL
    public let relativePath: String
    public let error: FileOpError

    public init(url: URL, relativePath: String, error: FileOpError) {
        self.url = url
        self.relativePath = relativePath
        self.error = error
    }
}

public struct BatchHashEnumerationResult: Sendable {
    public let rootURL: URL
    public let targets: [BatchHashTarget]
    public let errors: [BatchHashEnumerationError]
    public let wasCancelled: Bool

    public var totalBytes: Int64 {
        targets.reduce(0) { $0 + max(0, $1.byteCount) }
    }

    public init(
        rootURL: URL,
        targets: [BatchHashTarget],
        errors: [BatchHashEnumerationError],
        wasCancelled: Bool
    ) {
        self.rootURL = rootURL
        self.targets = targets
        self.errors = errors
        self.wasCancelled = wasCancelled
    }
}

public struct BatchHashProgress: Sendable, Equatable {
    public let completedFiles: Int
    public let totalFiles: Int
    public let completedBytes: Int64
    public let totalBytes: Int64
    public let currentRelativePath: String

    public init(
        completedFiles: Int,
        totalFiles: Int,
        completedBytes: Int64,
        totalBytes: Int64,
        currentRelativePath: String
    ) {
        self.completedFiles = completedFiles
        self.totalFiles = totalFiles
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.currentRelativePath = currentRelativePath
    }
}

public struct BatchHashItemResult: Sendable {
    public let target: BatchHashTarget
    public let result: Result<FileHashResult, FileOpError>

    public init(target: BatchHashTarget, result: Result<FileHashResult, FileOpError>) {
        self.target = target
        self.result = result
    }
}

/// 纯 Swift 文件服务层：涵盖目录加载、智能同盘移动/跨盘复制、流式进度传输、冲突检测/策略、
/// 别名/软硬链接、权限与 Finder 备注、合并/扁平化、Finder 标签、文本片段预览、哈希计算、压缩解压、卷与云盘发现。
public enum FileService {

    public static let standardResourceKeys: [URLResourceKey] = [
        .isDirectoryKey,
        .isPackageKey,
        .isSymbolicLinkKey,
        .isHiddenKey,
        .fileSizeKey,
        .totalFileSizeKey,
        .totalFileAllocatedSizeKey,
        .fileAllocatedSizeKey,
        .contentModificationDateKey,
        .creationDateKey,
        .addedToDirectoryDateKey,
        .localizedTypeDescriptionKey,
        .tagNamesKey,
        .hasHiddenExtensionKey,
        .isExecutableKey,
    ]

    // MARK: - 目录读取、自定义隐藏规则与排序

    private static let globCache = GlobRegexCache()

    /// Wildcard matching supporting `*` and `?`, optionally case-sensitive (defaults to case-insensitive).
    public static func matchesGlob(_ name: String, pattern: String, caseSensitive: Bool = false) -> Bool {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if isFastPathASCII(name), isFastPathASCII(trimmed) {
            let hasWildcard = trimmed.contains("*") || trimmed.contains("?")
            if !hasWildcard {
                return caseSensitive ? (name == trimmed) : asciiCaseInsensitiveEquals(name, trimmed)
            } else if trimmed == "*" {
                return true
            } else if trimmed.first == "*" {
                let suffix = trimmed.dropFirst()
                if !suffix.contains("*"), !suffix.contains("?") {
                    return caseSensitive ? name.hasSuffix(suffix) : asciiCaseInsensitiveHasSuffix(name, suffix)
                }
            } else if trimmed.last == "*" {
                let prefix = trimmed.dropLast()
                if !prefix.contains("*"), !prefix.contains("?") {
                    return caseSensitive ? name.hasPrefix(prefix) : asciiCaseInsensitiveHasPrefix(name, prefix)
                }
            }
        }

        guard let re = globCache.regex(for: trimmed, caseSensitive: caseSensitive) else {
            return false
        }
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        return re.firstMatch(in: name, range: range) != nil
    }

    private static func isFastPathASCII(_ text: String) -> Bool {
        for byte in text.utf8 {
            if byte >= 0x80 || byte == 0x0A || byte == 0x0D || byte == 0x0B || byte == 0x0C {
                return false
            }
        }
        return true
    }

    private static func asciiLower(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? (byte &+ 0x20) : byte
    }

    private static func asciiCaseInsensitiveEquals(_ lhs: String, _ rhs: String) -> Bool {
        let l = lhs.utf8
        let r = rhs.utf8
        guard l.count == r.count else { return false }
        for (lb, rb) in zip(l, r) {
            if asciiLower(lb) != asciiLower(rb) { return false }
        }
        return true
    }

    private static func asciiCaseInsensitiveHasPrefix(_ text: String, _ prefix: Substring) -> Bool {
        let t = text.utf8
        let p = prefix.utf8
        guard t.count >= p.count else { return false }
        for (tb, pb) in zip(t.prefix(p.count), p) {
            if asciiLower(tb) != asciiLower(pb) { return false }
        }
        return true
    }

    private static func asciiCaseInsensitiveHasSuffix(_ text: String, _ suffix: Substring) -> Bool {
        let t = text.utf8
        let s = suffix.utf8
        guard t.count >= s.count else { return false }
        let start = t.index(t.endIndex, offsetBy: -s.count)
        for (tb, sb) in zip(t[start...], s) {
            if asciiLower(tb) != asciiLower(sb) { return false }
        }
        return true
    }

    public static let fullDiskAccessSettingsURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    public static let appManagementSettingsURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles"
    public static let privacySettingsFallbackURLString = "x-apple.systempreferences:com.apple.preference.security?Privacy"

    public static var fullDiskAccessSettingsURL: URL? {
        URL(string: fullDiskAccessSettingsURLString)
    }

    public static var appManagementSettingsURL: URL? {
        URL(string: appManagementSettingsURLString)
    }

    public static var privacySettingsFallbackURL: URL? {
        URL(string: privacySettingsFallbackURLString)
    }

    @MainActor
    @discardableResult
    public static func openFullDiskAccessSettings() -> Bool {
        if let url = fullDiskAccessSettingsURL, NSWorkspace.shared.open(url) {
            return true
        }
        if let fallbackURL = privacySettingsFallbackURL {
            return NSWorkspace.shared.open(fallbackURL)
        }
        return false
    }

    @MainActor
    @discardableResult
    public static func openAppManagementSettings() -> Bool {
        if let url = appManagementSettingsURL, NSWorkspace.shared.open(url) {
            return true
        }
        if let fallbackURL = privacySettingsFallbackURL {
            return NSWorkspace.shared.open(fallbackURL)
        }
        return false
    }

    /// 检测应用是否具备 macOS 完全磁盘访问权限（仅探测 TCC 受保护路径，不触发桌面/文稿/下载弹窗）。
    public static func hasFullDiskAccess() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fileProbes = [
            "\(home)/Library/Application Support/com.apple.TCC/TCC.db",
            "/Library/Application Support/com.apple.TCC/TCC.db",
            "\(home)/Library/Safari/Bookmarks.plist",
        ]
        for path in fileProbes {
            let fd = Darwin.open(path, O_RDONLY)
            if fd >= 0 {
                Darwin.close(fd)
                return true
            }
            let err = errno
            if err == EPERM || err == EACCES {
                return false
            }
        }
        let dirProbes = [
            "\(home)/Library/Mail"
        ]
        for path in dirProbes {
            if let dir = Darwin.opendir(path) {
                Darwin.closedir(dir)
                return true
            }
            let err = errno
            if err == EPERM || err == EACCES {
                return false
            }
        }
        return true
    }

    public static func isPathPermissionDenied(_ path: String) -> Bool {
        var st = stat()
        if Darwin.lstat(path, &st) == 0 {
            return false
        }
        let err = errno
        return err == EPERM || err == EACCES
    }

    public static func classifyDirectoryError(_ error: Error, path: String) -> DirectoryLoadError {
        if let dirError = error as? DirectoryLoadError {
            return dirError
        }
        if let classified = classifyNSError(error as NSError, path: path) {
            return classified
        }
        let nsError = error as NSError
        let rawMessage = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSystemDomain =
            nsError.domain == NSCocoaErrorDomain
            || nsError.domain == NSPOSIXErrorDomain
            || nsError.domain == NSURLErrorDomain
        if isSystemDomain || rawMessage.isEmpty || UserFacingErrorCore.looksLikeRawSystemError(rawMessage) {
            return .readFailed(path: path, message: UserFacingErrorMapper.map(error).inlineSummary)
        }
        return .readFailed(path: path, message: rawMessage)
    }

    private static func classifyNSError(_ nsError: NSError, path: String) -> DirectoryLoadError? {
        var candidates: [NSError] = []
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            candidates.append(underlying)
        }
        candidates.append(nsError)

        for candidate in candidates {
            if candidate.domain == NSPOSIXErrorDomain {
                switch Int32(candidate.code) {
                case EACCES, EPERM:
                    return .permissionDenied(path: path)
                case ENOTDIR:
                    return .notADirectory(path: path)
                case ENXIO, ENODEV, ENOTCONN, ETIMEDOUT, ESTALE, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH:
                    return .volumeUnavailable(path: path)
                case ENOENT:
                    return isMissingMountedVolume(path: path) ? .volumeUnavailable(path: path) : .notFound(path: path)
                default:
                    continue
                }
            }
            if candidate.domain == NSCocoaErrorDomain {
                switch candidate.code {
                case NSFileReadNoPermissionError:
                    return .permissionDenied(path: path)
                case NSFileReadNoSuchFileError, NSFileNoSuchFileError:
                    return isMissingMountedVolume(path: path) ? .volumeUnavailable(path: path) : .notFound(path: path)
                default:
                    continue
                }
            }
        }
        return nil
    }

    private static func isMissingMountedVolume(path: String) -> Bool {
        let stdPath = URL(fileURLWithPath: path).standardizedFileURL.path
        guard stdPath.hasPrefix("/Volumes/") else { return false }
        let parts = stdPath.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Volumes" else { return false }
        let mountPath = "/Volumes/\(parts[1])"
        return !FileManager.default.fileExists(atPath: mountPath)
    }

    public struct DirectoryLoadPayload: Equatable, Sendable {
        public let entries: [FileEntry]
        public let hiddenItemCount: Int

        public init(entries: [FileEntry], hiddenItemCount: Int = 0) {
            self.entries = entries
            self.hiddenItemCount = max(0, hiddenItemCount)
        }
    }

    private static func isItemHidden(_ itemURL: URL, fileName: String, activePatterns: [String]) -> Bool {
        if fileName.hasPrefix(".") {
            return true
        }
        if (try? itemURL.resourceValues(forKeys: [.isHiddenKey]).isHidden) == true {
            return true
        }
        if activePatterns.contains(where: { matchesGlob(fileName, pattern: $0) }) {
            return true
        }
        return false
    }

    public static func loadEntriesWithMetadataResult(
        at url: URL,
        showHidden: Bool = false,
        sortKey: SortKey = .name,
        ascending: Bool = true,
        folderPlacement: FolderPlacement = .top,
        customHiddenPatterns: [String] = []
    ) -> Result<DirectoryLoadPayload, DirectoryLoadError> {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
            return .failure(.notADirectory(path: url.path))
        }

        let items: [URL]
        do {
            items = try fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: standardResourceKeys,
                options: []
            )
        } catch {
            return .failure(classifyDirectoryError(error, path: url.path))
        }

        let keySet = Set(standardResourceKeys)
        let activePatterns =
            customHiddenPatterns
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var entries: [FileEntry] = []
        entries.reserveCapacity(items.count)
        var hiddenCount = 0
        for itemURL in items {
            let fileName = itemURL.lastPathComponent
            if !showHidden, isItemHidden(itemURL, fileName: fileName, activePatterns: activePatterns) {
                hiddenCount += 1
                continue
            }
            entries.append(makeEntry(for: itemURL, keys: keySet))
        }

        let sorted = sortEntries(entries, by: sortKey, ascending: ascending, folderPlacement: folderPlacement)
        return .success(DirectoryLoadPayload(entries: sorted, hiddenItemCount: hiddenCount))
    }

    public static func loadEntriesResult(
        at url: URL,
        showHidden: Bool = false,
        sortKey: SortKey = .name,
        ascending: Bool = true,
        folderPlacement: FolderPlacement = .top,
        customHiddenPatterns: [String] = []
    ) -> Result<[FileEntry], DirectoryLoadError> {
        loadEntriesWithMetadataResult(
            at: url,
            showHidden: showHidden,
            sortKey: sortKey,
            ascending: ascending,
            folderPlacement: folderPlacement,
            customHiddenPatterns: customHiddenPatterns
        ).map(\.entries)
    }

    public static func loadEntries(
        at url: URL,
        showHidden: Bool = false,
        sortKey: SortKey = .name,
        ascending: Bool = true,
        folderPlacement: FolderPlacement = .top,
        customHiddenPatterns: [String] = []
    ) -> [FileEntry] {
        switch loadEntriesResult(
            at: url,
            showHidden: showHidden,
            sortKey: sortKey,
            ascending: ascending,
            folderPlacement: folderPlacement,
            customHiddenPatterns: customHiddenPatterns
        ) {
        case .success(let entries):
            return entries
        case .failure:
            return []
        }
    }

    public static func loadEntries(
        at url: URL,
        showHidden: Bool = false,
        sortKey: SortKey = .name,
        ascending: Bool = true,
        foldersOnTop: Bool,
        customHiddenPatterns: [String] = []
    ) -> [FileEntry] {
        loadEntries(
            at: url,
            showHidden: showHidden,
            sortKey: sortKey,
            ascending: ascending,
            folderPlacement: foldersOnTop ? .top : .mixed,
            customHiddenPatterns: customHiddenPatterns
        )
    }

    public static func loadEntriesWithMetadataResultAsync(
        at url: URL,
        showHidden: Bool = false,
        sortKey: SortKey = .name,
        ascending: Bool = true,
        folderPlacement: FolderPlacement = .top,
        customHiddenPatterns: [String] = []
    ) async -> Result<DirectoryLoadPayload, DirectoryLoadError> {
        let emptyPayload = DirectoryLoadPayload(entries: [], hiddenItemCount: 0)
        if Task.isCancelled {
            return .success(emptyPayload)
        }

        let cancelledFlag = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            if Task.isCancelled || cancelledFlag.withLock({ $0 }) {
                return .success(emptyPayload)
            }
            return await BlockingIOExecutor.run(qos: .userInitiated) { () -> Result<DirectoryLoadPayload, DirectoryLoadError> in
                if cancelledFlag.withLock({ $0 }) { return .success(emptyPayload) }
                let fm = FileManager()
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                    if cancelledFlag.withLock({ $0 }) { return .success(emptyPayload) }
                    return .failure(.notADirectory(path: url.path))
                }
                if cancelledFlag.withLock({ $0 }) { return .success(emptyPayload) }

                let items: [URL]
                do {
                    items = try fm.contentsOfDirectory(
                        at: url,
                        includingPropertiesForKeys: standardResourceKeys,
                        options: []
                    )
                } catch {
                    if cancelledFlag.withLock({ $0 }) { return .success(emptyPayload) }
                    return .failure(classifyDirectoryError(error, path: url.path))
                }
                if cancelledFlag.withLock({ $0 }) { return .success(emptyPayload) }

                let keySet = Set(standardResourceKeys)
                let activePatterns =
                    customHiddenPatterns
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }

                var entries: [FileEntry] = []
                entries.reserveCapacity(items.count)
                var hiddenCount = 0
                for itemURL in items {
                    if cancelledFlag.withLock({ $0 }) { return .success(emptyPayload) }
                    let fileName = itemURL.lastPathComponent
                    if !showHidden, isItemHidden(itemURL, fileName: fileName, activePatterns: activePatterns) {
                        hiddenCount += 1
                        continue
                    }
                    entries.append(makeEntry(for: itemURL, keys: keySet))
                }
                if cancelledFlag.withLock({ $0 }) { return .success(emptyPayload) }
                let sorted = sortEntries(entries, by: sortKey, ascending: ascending, folderPlacement: folderPlacement)
                return .success(DirectoryLoadPayload(entries: sorted, hiddenItemCount: hiddenCount))
            }
        } onCancel: {
            cancelledFlag.withLock { $0 = true }
        }
    }

    public struct FlatViewLoadPayload: Sendable {
        public let entries: [FileEntry]
        public let hiddenItemCount: Int
        public let truncationReason: FlatViewTruncationReason?
        public let scannedDirectoryCount: Int

        public init(
            entries: [FileEntry],
            hiddenItemCount: Int = 0,
            truncationReason: FlatViewTruncationReason? = nil,
            scannedDirectoryCount: Int = 0
        ) {
            self.entries = entries
            self.hiddenItemCount = max(0, hiddenItemCount)
            self.truncationReason = truncationReason
            self.scannedDirectoryCount = max(0, scannedDirectoryCount)
        }
    }

    private struct DirectoryIdentity: Hashable {
        let dev: Int64
        let ino: UInt64
    }

    private static func directoryIdentity(atPath path: String) -> (identity: DirectoryIdentity, isDirectory: Bool)? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        return (DirectoryIdentity(dev: Int64(st.st_dev), ino: UInt64(st.st_ino)), isDir)
    }

    public static func relativeLocationString(for entryURL: URL, relativeTo rootURL: URL?) -> String? {
        guard entryURL.isFileURL, let rootURL, rootURL.isFileURL else { return nil }
        let parentPath = entryURL.deletingLastPathComponent().standardizedFileURL.path
        let rootPath = rootURL.standardizedFileURL.path
        if parentPath == rootPath {
            return "."
        }
        if rootPath == "/" {
            let trimmed = parentPath.hasPrefix("/") ? String(parentPath.dropFirst()) : parentPath
            return trimmed.isEmpty ? "." : trimmed
        }
        let prefix = rootPath + "/"
        if parentPath.hasPrefix(prefix) {
            let rel = String(parentPath.dropFirst(prefix.count))
            return rel.isEmpty ? "." : rel
        }
        let resolvedParent = entryURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        if resolvedParent == resolvedRoot {
            return "."
        }
        let resolvedPrefix = resolvedRoot == "/" ? "/" : resolvedRoot + "/"
        if resolvedParent.hasPrefix(resolvedPrefix) {
            let rel = String(resolvedParent.dropFirst(resolvedPrefix.count))
            return rel.isEmpty ? "." : rel
        }
        return nil
    }

    public static func loadFlatEntriesWithMetadataResult(
        rootURL: URL,
        scope: FlatViewScope = .currentFolder,
        showHidden: Bool = false,
        sortKey: SortKey = .name,
        ascending: Bool = true,
        folderPlacement: FolderPlacement = .top,
        customHiddenPatterns: [String] = [],
        options: FlatViewOptions = FlatViewOptions(),
        isCancelled: () -> Bool = { false }
    ) -> Result<FlatViewLoadPayload, DirectoryLoadError> {
        let emptyPayload = FlatViewLoadPayload(entries: [], hiddenItemCount: 0, truncationReason: nil, scannedDirectoryCount: 0)
        if isCancelled() {
            return .success(emptyPayload)
        }

        let fm = FileManager()
        let rawRoots = scope.rootURLs(paneRoot: rootURL)
        var queue: [(url: URL, depth: Int)] = []
        var visitedDirectories: Set<DirectoryIdentity> = []
        var firstRootError: DirectoryLoadError?

        for rawRoot in rawRoots {
            if isCancelled() { return .success(emptyPayload) }
            let stdRoot = rawRoot.standardizedFileURL
            var isDir: ObjCBool = false
            let exists = fm.fileExists(atPath: stdRoot.path, isDirectory: &isDir)
            if exists && !isDir.boolValue {
                if !scope.isSelectedFolders {
                    return .failure(.notADirectory(path: stdRoot.path))
                }
                if firstRootError == nil {
                    firstRootError = .notADirectory(path: stdRoot.path)
                }
                continue
            }
            if !exists {
                if !scope.isSelectedFolders {
                    let err: DirectoryLoadError =
                        isPathPermissionDenied(stdRoot.path)
                        ? .permissionDenied(path: stdRoot.path)
                        : .notFound(path: stdRoot.path)
                    return .failure(err)
                }
                if firstRootError == nil {
                    firstRootError =
                        isPathPermissionDenied(stdRoot.path)
                        ? .permissionDenied(path: stdRoot.path)
                        : .notFound(path: stdRoot.path)
                }
                continue
            }
            if let info = directoryIdentity(atPath: stdRoot.path) {
                guard info.isDirectory else { continue }
                guard visitedDirectories.insert(info.identity).inserted else { continue }
            }
            queue.append((stdRoot, 0))
        }

        if queue.isEmpty {
            if let firstRootError {
                return .failure(firstRootError)
            }
            return .success(emptyPayload)
        }

        var flatResourceKeys = standardResourceKeys
        for extraKey: URLResourceKey in [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey]
        where !flatResourceKeys.contains(extraKey) {
            flatResourceKeys.append(extraKey)
        }
        let keySet = Set(standardResourceKeys)
        let flatKeySet = Set(flatResourceKeys)
        let activePatterns =
            customHiddenPatterns
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let maxDepth = options.maxDepth
        let maxItemCount = options.maxItemCount

        var entries: [FileEntry] = []
        var hiddenCount = 0
        var scannedDirectoryCount = 0
        var hitDepthCap = false
        var hitItemCap = false
        var head = 0

        outerLoop: while head < queue.count {
            if isCancelled() { return .success(emptyPayload) }
            let (dirURL, depth) = queue[head]
            head += 1

            let items: [URL]
            do {
                items = try fm.contentsOfDirectory(
                    at: dirURL,
                    includingPropertiesForKeys: flatResourceKeys,
                    options: []
                )
            } catch {
                if isCancelled() { return .success(emptyPayload) }
                if depth == 0 && !scope.isSelectedFolders {
                    return .failure(classifyDirectoryError(error, path: dirURL.path))
                }
                continue
            }
            scannedDirectoryCount += 1

            for itemURL in items {
                if isCancelled() { return .success(emptyPayload) }
                let fileName = itemURL.lastPathComponent
                if !showHidden, isItemHidden(itemURL, fileName: fileName, activePatterns: activePatterns) {
                    hiddenCount += 1
                    continue
                }

                let vals = try? itemURL.resourceValues(forKeys: flatKeySet)
                let isPackage = vals?.isPackage ?? false
                let isSymlink = vals?.isSymbolicLink ?? false
                let isDirectory = vals?.isDirectory ?? false

                if !isPackage && (isDirectory || isSymlink) {
                    if let info = directoryIdentity(atPath: itemURL.path), info.isDirectory {
                        let symlinkTargetIsPackage: Bool
                        if isSymlink {
                            let resolved = itemURL.resolvingSymlinksInPath()
                            symlinkTargetIsPackage = (try? resolved.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
                        } else {
                            symlinkTargetIsPackage = false
                        }
                        if !symlinkTargetIsPackage {
                            if visitedDirectories.contains(info.identity) {
                                continue
                            }
                            if depth >= maxDepth {
                                hitDepthCap = true
                                continue
                            }
                            visitedDirectories.insert(info.identity)
                            queue.append((itemURL, depth + 1))
                            continue
                        }
                    }
                }

                if entries.count >= maxItemCount {
                    hitItemCap = true
                    break outerLoop
                }
                entries.append(makeEntry(for: itemURL, keys: keySet))
            }
        }

        if isCancelled() { return .success(emptyPayload) }

        let truncationReason: FlatViewTruncationReason?
        if hitItemCap && hitDepthCap {
            truncationReason = .both(maxItems: maxItemCount, maxDepth: maxDepth)
        } else if hitItemCap {
            truncationReason = .maxItems(limit: maxItemCount)
        } else if hitDepthCap {
            truncationReason = .maxDepth(limit: maxDepth)
        } else {
            truncationReason = nil
        }

        let sorted = sortEntries(entries, by: sortKey, ascending: ascending, folderPlacement: folderPlacement)
        return .success(
            FlatViewLoadPayload(
                entries: sorted,
                hiddenItemCount: hiddenCount,
                truncationReason: truncationReason,
                scannedDirectoryCount: scannedDirectoryCount
            )
        )
    }

    public static func loadFlatEntriesWithMetadataResultAsync(
        rootURL: URL,
        scope: FlatViewScope = .currentFolder,
        showHidden: Bool = false,
        sortKey: SortKey = .name,
        ascending: Bool = true,
        folderPlacement: FolderPlacement = .top,
        customHiddenPatterns: [String] = [],
        options: FlatViewOptions = FlatViewOptions()
    ) async -> Result<FlatViewLoadPayload, DirectoryLoadError> {
        let emptyPayload = FlatViewLoadPayload(entries: [], hiddenItemCount: 0, truncationReason: nil, scannedDirectoryCount: 0)
        if Task.isCancelled {
            return .success(emptyPayload)
        }

        let cancelledFlag = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            if Task.isCancelled || cancelledFlag.withLock({ $0 }) {
                return .success(emptyPayload)
            }
            return await BlockingIOExecutor.run(qos: .userInitiated) { () -> Result<FlatViewLoadPayload, DirectoryLoadError> in
                loadFlatEntriesWithMetadataResult(
                    rootURL: rootURL,
                    scope: scope,
                    showHidden: showHidden,
                    sortKey: sortKey,
                    ascending: ascending,
                    folderPlacement: folderPlacement,
                    customHiddenPatterns: customHiddenPatterns,
                    options: options,
                    isCancelled: { cancelledFlag.withLock { $0 } }
                )
            }
        } onCancel: {
            cancelledFlag.withLock { $0 = true }
        }
    }

    /// 异步、可协作取消的目录条目加载（返回类型化 Result）：在后台执行目录枚举、通配符过滤、元数据构造与排序，避免阻塞主线程。
    /// 任务取消时返回 `.success([])`，不将取消误判为 `DirectoryLoadError`。
    public static func loadEntriesResultAsync(
        at url: URL,
        showHidden: Bool = false,
        sortKey: SortKey = .name,
        ascending: Bool = true,
        folderPlacement: FolderPlacement = .top,
        customHiddenPatterns: [String] = []
    ) async -> Result<[FileEntry], DirectoryLoadError> {
        let result = await loadEntriesWithMetadataResultAsync(
            at: url,
            showHidden: showHidden,
            sortKey: sortKey,
            ascending: ascending,
            folderPlacement: folderPlacement,
            customHiddenPatterns: customHiddenPatterns
        )
        return result.map(\.entries)
    }

    /// 面向路径栏同级目录菜单的轻量异步加载（返回类型化 Result）：仅读取目录与隐藏属性，按名称排序并截断上限。
    /// 任务取消时返回 `.success([])`，不将取消误判为 `DirectoryLoadError`。
    public static func loadSiblingDirectoriesResultAsync(
        in parentURL: URL,
        showHidden: Bool = false,
        limit: Int = 30
    ) async -> Result<[FileEntry], DirectoryLoadError> {
        let cappedLimit = max(0, limit)
        guard cappedLimit > 0 else { return .success([]) }
        if Task.isCancelled {
            return .success([])
        }

        let cancelledFlag = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            if Task.isCancelled || cancelledFlag.withLock({ $0 }) {
                return .success([])
            }
            return await BlockingIOExecutor.run(qos: .userInitiated) { () -> Result<[FileEntry], DirectoryLoadError> in
                if cancelledFlag.withLock({ $0 }) { return .success([]) }
                let fm = FileManager()
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: parentURL.path, isDirectory: &isDir), !isDir.boolValue {
                    if cancelledFlag.withLock({ $0 }) { return .success([]) }
                    return .failure(.notADirectory(path: parentURL.path))
                }
                if cancelledFlag.withLock({ $0 }) { return .success([]) }

                let keys: [URLResourceKey] = [.isDirectoryKey, .isHiddenKey]
                let keySet = Set(keys)
                let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]
                let items: [URL]
                do {
                    items = try fm.contentsOfDirectory(
                        at: parentURL,
                        includingPropertiesForKeys: keys,
                        options: options
                    )
                } catch {
                    if cancelledFlag.withLock({ $0 }) { return .success([]) }
                    return .failure(classifyDirectoryError(error, path: parentURL.path))
                }
                if cancelledFlag.withLock({ $0 }) { return .success([]) }

                var directories: [FileEntry] = []
                for itemURL in items {
                    if cancelledFlag.withLock({ $0 }) { return .success([]) }
                    let fileName = itemURL.lastPathComponent
                    if !showHidden && fileName.hasPrefix(".") {
                        continue
                    }
                    let values = try? itemURL.resourceValues(forKeys: keySet)
                    guard values?.isDirectory == true else { continue }
                    let isHidden = (values?.isHidden ?? false) || fileName.hasPrefix(".")
                    if !showHidden && isHidden {
                        continue
                    }
                    directories.append(
                        FileEntry(
                            url: itemURL,
                            name: fileName,
                            isDirectory: true,
                            isHidden: isHidden
                        ))
                }
                if cancelledFlag.withLock({ $0 }) { return .success([]) }
                directories.sort { lhs, rhs in
                    let cmp = lhs.name.localizedStandardCompare(rhs.name)
                    if cmp != .orderedSame {
                        return cmp == .orderedAscending
                    }
                    return lhs.id < rhs.id
                }
                if directories.count > cappedLimit {
                    return .success(Array(directories.prefix(cappedLimit)))
                }
                return .success(directories)
            }
        } onCancel: {
            cancelledFlag.withLock { $0 = true }
        }
    }

    public static func makeEntry(for url: URL, keys: Set<URLResourceKey> = Set(standardResourceKeys)) -> FileEntry {
        let values = try? url.resourceValues(forKeys: keys)
        let isDir = values?.isDirectory ?? false
        let isPkg = values?.isPackage ?? false
        let isSym = values?.isSymbolicLink ?? false
        let isHidden = (values?.isHidden ?? false) || url.lastPathComponent.hasPrefix(".")
        let rawSize = values?.fileSize ?? values?.totalFileSize
        let fileSize: Int64? = (isDir && !isPkg) ? nil : rawSize.map { Int64($0) }

        let path = url.path
        let isCloudProviderItem = path.contains("/Library/Mobile Documents/") || path.contains("/Library/CloudStorage/")
        let syncState: CloudSyncState? = isCloudProviderItem ? ubiquitousSyncState(for: url) : nil
        let sizeOnDisk: Int64?
        if isDir && !isPkg {
            sizeOnDisk = nil
        } else if case .cloudOnly = syncState {
            sizeOnDisk = 0
        } else {
            let allocated = values?.totalFileAllocatedSize ?? values?.fileAllocatedSize
            sizeOnDisk = allocated.map { Int64($0) }
        }

        let rawTagNames = values?.tagNames ?? []
        let tagMeta: (names: [String], colorIndices: [String: Int]) = rawTagNames.isEmpty ? ([], [:]) : readFinderTagMetadata(for: url)
        let resolvedTagNames = tagMeta.names.isEmpty ? rawTagNames : tagMeta.names

        let symlinkTarget: String?
        let isBrokenSymlink: Bool
        if isSym {
            symlinkTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
            var targetStat = stat()
            if stat(path, &targetStat) == 0 {
                isBrokenSymlink = false
            } else {
                let errCode = errno
                isBrokenSymlink = (errCode != EACCES && errCode != EPERM)
            }
        } else {
            symlinkTarget = nil
            isBrokenSymlink = false
        }

        return FileEntry(
            url: url,
            name: url.lastPathComponent,
            isDirectory: isDir,
            isPackage: isPkg,
            isSymlink: isSym,
            isHidden: isHidden,
            fileSize: fileSize,
            modificationDate: values?.contentModificationDate,
            creationDate: values?.creationDate,
            addedDate: values?.addedToDirectoryDate,
            localizedKind: values?.localizedTypeDescription,
            tagNames: resolvedTagNames,
            tagColorIndices: tagMeta.colorIndices,
            hasHiddenExtension: values?.hasHiddenExtension ?? false,
            isExecutable: values?.isExecutable ?? false,
            isRemote: false,
            cloudSyncState: syncState,
            sizeOnDisk: sizeOnDisk,
            symlinkTarget: symlinkTarget,
            isBrokenSymlink: isBrokenSymlink
        )
    }

    public static func sortEntries(
        _ entries: [FileEntry],
        by key: SortKey,
        ascending: Bool,
        folderPlacement: FolderPlacement = .top,
        cachedDirectorySizes: [String: Int64] = [:]
    ) -> [FileEntry] {
        func tieBreak(_ lhs: FileEntry, _ rhs: FileEntry) -> Bool {
            let nameCmp = lhs.name.localizedStandardCompare(rhs.name)
            if nameCmp != .orderedSame {
                return nameCmp == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        func compareNonEmptyString(_ l: String, _ r: String, ascending: Bool) -> ComparisonResult {
            let lEmpty = l.isEmpty
            let rEmpty = r.isEmpty
            if lEmpty && rEmpty { return .orderedSame }
            if lEmpty { return .orderedDescending }  // 缺失值始终置后
            if rEmpty { return .orderedAscending }
            let cmp = l.localizedStandardCompare(r)
            if cmp == .orderedSame { return .orderedSame }
            if ascending { return cmp }
            return cmp == .orderedAscending ? .orderedDescending : .orderedAscending
        }

        func compareOptional<T: Comparable>(_ l: T?, _ r: T?, lhs: FileEntry, rhs: FileEntry, ascending: Bool) -> Bool {
            switch (l, r) {
            case (nil, nil):
                return tieBreak(lhs, rhs)
            case (nil, _):
                return false
            case (_, nil):
                return true
            case let (lv?, rv?):
                if lv == rv {
                    return tieBreak(lhs, rhs)
                }
                return ascending ? (lv < rv) : (lv > rv)
            }
        }

        let hasCachedDirectorySizes = !cachedDirectorySizes.isEmpty

        func cachedDirectorySize(for entry: FileEntry) -> Int64? {
            guard hasCachedDirectorySizes else { return nil }
            let key = (!entry.isRemote && entry.url.isFileURL) ? entry.id : entry.url.standardizedFileURL.path
            return cachedDirectorySizes[key]
        }

        return entries.sorted { lhs, rhs in
            switch folderPlacement {
            case .top:
                if lhs.isEffectiveFolder != rhs.isEffectiveFolder {
                    return lhs.isEffectiveFolder
                }
            case .bottom:
                if lhs.isEffectiveFolder != rhs.isEffectiveFolder {
                    return !lhs.isEffectiveFolder
                }
            case .mixed:
                break
            }

            switch key {
            case .name:
                let cmp = lhs.name.localizedStandardCompare(rhs.name)
                if cmp != .orderedSame {
                    return ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
                }
                return lhs.id < rhs.id

            case .kind:
                let kCmp = lhs.localizedKind.localizedStandardCompare(rhs.localizedKind)
                if kCmp != .orderedSame {
                    return ascending ? (kCmp == .orderedAscending) : (kCmp == .orderedDescending)
                }
                let extCmp = compareNonEmptyString(lhs.fileExtension, rhs.fileExtension, ascending: true)
                if extCmp != .orderedSame {
                    return extCmp == .orderedAscending
                }
                return tieBreak(lhs, rhs)

            case .fileExtension:
                let extCmp = compareNonEmptyString(lhs.fileExtension, rhs.fileExtension, ascending: ascending)
                if extCmp != .orderedSame {
                    return extCmp == .orderedAscending
                }
                return tieBreak(lhs, rhs)

            case .size:
                let lSize: Int64? =
                    lhs.isEffectiveFolder
                    ? (cachedDirectorySize(for: lhs) ?? lhs.fileSize)
                    : lhs.fileSize
                let rSize: Int64? =
                    rhs.isEffectiveFolder
                    ? (cachedDirectorySize(for: rhs) ?? rhs.fileSize)
                    : rhs.fileSize
                return compareOptional(lSize, rSize, lhs: lhs, rhs: rhs, ascending: ascending)

            case .sizeOnDisk:
                let lVal: Int64? =
                    lhs.isEffectiveFolder
                    ? cachedDirectorySize(for: lhs)
                    : (lhs.sizeOnDisk ?? (lhs.isRemote ? 0 : lhs.fileSize))
                let rVal: Int64? =
                    rhs.isEffectiveFolder
                    ? cachedDirectorySize(for: rhs)
                    : (rhs.sizeOnDisk ?? (rhs.isRemote ? 0 : rhs.fileSize))
                return compareOptional(lVal, rVal, lhs: lhs, rhs: rhs, ascending: ascending)

            case .date:
                return compareOptional(lhs.modificationDate, rhs.modificationDate, lhs: lhs, rhs: rhs, ascending: ascending)

            case .created:
                return compareOptional(lhs.creationDate, rhs.creationDate, lhs: lhs, rhs: rhs, ascending: ascending)

            case .dateAdded:
                return compareOptional(lhs.addedDate, rhs.addedDate, lhs: lhs, rhs: rhs, ascending: ascending)

            case .tag:
                let lTags = lhs.tagNames.filter { !$0.isEmpty }
                let rTags = rhs.tagNames.filter { !$0.isEmpty }
                if lTags.isEmpty && rTags.isEmpty {
                    return tieBreak(lhs, rhs)
                }
                if lTags.isEmpty { return false }
                if rTags.isEmpty { return true }
                let commonCount = min(lTags.count, rTags.count)
                for idx in 0..<commonCount {
                    let tagCmp = compareNonEmptyString(lTags[idx], rTags[idx], ascending: ascending)
                    if tagCmp != .orderedSame {
                        return tagCmp == .orderedAscending
                    }
                }
                if lTags.count != rTags.count {
                    return ascending ? (lTags.count < rTags.count) : (lTags.count > rTags.count)
                }
                return tieBreak(lhs, rhs)
            }
        }
    }

    public static func sortEntries(
        _ entries: [FileEntry],
        by key: SortKey,
        ascending: Bool,
        foldersOnTop: Bool
    ) -> [FileEntry] {
        sortEntries(entries, by: key, ascending: ascending, folderPlacement: foldersOnTop ? .top : .mixed)
    }

    public static func groupEntries(
        _ entries: [FileEntry],
        by groupBy: GroupByKey,
        sortKey: SortKey,
        ascending: Bool,
        folderPlacement: FolderPlacement,
        referenceDate: Date = Date(),
        cachedDirectorySizes: [String: Int64] = [:]
    ) -> [FileEntryGroup] {
        guard !entries.isEmpty else { return [] }
        if groupBy == .none {
            return [
                FileEntryGroup(
                    id: "all",
                    title: "",
                    entries: sortEntries(
                        entries,
                        by: sortKey,
                        ascending: ascending,
                        folderPlacement: folderPlacement,
                        cachedDirectorySizes: cachedDirectorySizes
                    )
                )
            ]
        }

        func sortBucket(_ items: [FileEntry]) -> [FileEntry] {
            sortEntries(
                items,
                by: sortKey,
                ascending: ascending,
                folderPlacement: folderPlacement,
                cachedDirectorySizes: cachedDirectorySizes
            )
        }

        switch groupBy {
        case .none:
            return []

        case .kind:
            var folderItems: [FileEntry] = []
            var buckets: [String: [FileEntry]] = [:]
            for e in entries {
                if e.isEffectiveFolder {
                    folderItems.append(e)
                } else {
                    buckets[e.localizedKind, default: []].append(e)
                }
            }
            let kindAsc = (sortKey == .kind) ? ascending : true
            let folderGroupTitle = GotooL10n.text("fileService.group.folder", defaultValue: "Folders")
            var orderedKeys = buckets.keys.sorted {
                let cmp = $0.localizedStandardCompare($1)
                return kindAsc ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
            }
            if folderPlacement == .mixed && !folderItems.isEmpty {
                buckets[folderGroupTitle] = folderItems
                orderedKeys = buckets.keys.sorted {
                    let cmp = $0.localizedStandardCompare($1)
                    return kindAsc ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
                }
            }
            var result: [FileEntryGroup] = []
            if folderPlacement == .top && !folderItems.isEmpty {
                result.append(FileEntryGroup(id: "kind:__folder__", title: folderGroupTitle, entries: sortBucket(folderItems)))
            }
            for k in orderedKeys {
                if let items = buckets[k], !items.isEmpty {
                    let gid = k == folderGroupTitle && folderPlacement == .mixed ? "kind:__folder__" : "kind:\(k)"
                    result.append(FileEntryGroup(id: gid, title: k, entries: sortBucket(items)))
                }
            }
            if folderPlacement == .bottom && !folderItems.isEmpty {
                result.append(FileEntryGroup(id: "kind:__folder__", title: folderGroupTitle, entries: sortBucket(folderItems)))
            }
            return result

        case .fileExtension:
            let folderGroupTitle = GotooL10n.text("fileService.group.folder", defaultValue: "Folders")
            var folderItems: [FileEntry] = []
            var noExtItems: [FileEntry] = []
            var buckets: [String: [FileEntry]] = [:]
            for e in entries {
                if e.isEffectiveFolder {
                    folderItems.append(e)
                } else if e.fileExtension.isEmpty {
                    noExtItems.append(e)
                } else {
                    buckets[".\(e.fileExtension.uppercased())", default: []].append(e)
                }
            }
            let extAsc = (sortKey == .fileExtension) ? ascending : true
            let orderedKeys = buckets.keys.sorted {
                let cmp = $0.localizedStandardCompare($1)
                return extAsc ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
            }
            var result: [FileEntryGroup] = []
            if folderPlacement == .top && !folderItems.isEmpty {
                result.append(FileEntryGroup(id: "ext:__folder__", title: folderGroupTitle, entries: sortBucket(folderItems)))
            }
            for k in orderedKeys {
                if let items = buckets[k], !items.isEmpty {
                    result.append(FileEntryGroup(id: "ext:\(k)", title: k, entries: sortBucket(items)))
                }
            }
            if folderPlacement == .mixed && !folderItems.isEmpty {
                result.append(FileEntryGroup(id: "ext:__folder__", title: folderGroupTitle, entries: sortBucket(folderItems)))
            }
            if !noExtItems.isEmpty {
                result.append(
                    FileEntryGroup(
                        id: "ext:__none__",
                        title: GotooL10n.text("fileService.group.noExtension", defaultValue: "No Extension"),
                        entries: sortBucket(noExtItems)
                    )
                )
            }
            if folderPlacement == .bottom && !folderItems.isEmpty {
                result.append(FileEntryGroup(id: "ext:__folder__", title: folderGroupTitle, entries: sortBucket(folderItems)))
            }
            return result

        case .date, .created, .dateAdded:
            let cal = Calendar.current
            let startToday = cal.startOfDay(for: referenceDate)
            let startYesterday = cal.date(byAdding: .day, value: -1, to: startToday) ?? startToday
            let start7Days = cal.date(byAdding: .day, value: -7, to: startToday) ?? startToday
            let start30Days = cal.date(byAdding: .day, value: -30, to: startToday) ?? startToday
            let refYear = cal.component(.year, from: referenceDate)

            let bucketTitles = [
                GotooL10n.text("fileService.group.date.today", defaultValue: "Today"),
                GotooL10n.text("fileService.group.date.yesterday", defaultValue: "Yesterday"),
                GotooL10n.text("fileService.group.date.last7Days", defaultValue: "Previous 7 Days"),
                GotooL10n.text("fileService.group.date.last30Days", defaultValue: "Previous 30 Days"),
                GotooL10n.text("fileService.group.date.thisYear", defaultValue: "This Year"),
                GotooL10n.text("fileService.group.date.lastYear", defaultValue: "Last Year"),
                GotooL10n.text("fileService.group.date.earlier", defaultValue: "Earlier"),
                GotooL10n.text("fileService.group.date.noDate", defaultValue: "No Date"),
            ]
            var buckets: [Int: [FileEntry]] = [:]

            for e in entries {
                let date: Date?
                switch groupBy {
                case .date: date = e.modificationDate
                case .created: date = e.creationDate
                case .dateAdded: date = e.addedDate ?? e.modificationDate
                default: date = nil
                }
                guard let d = date else {
                    buckets[7, default: []].append(e)
                    continue
                }
                if d >= startToday {
                    buckets[0, default: []].append(e)
                } else if d >= startYesterday {
                    buckets[1, default: []].append(e)
                } else if d >= start7Days {
                    buckets[2, default: []].append(e)
                } else if d >= start30Days {
                    buckets[3, default: []].append(e)
                } else {
                    let y = cal.component(.year, from: d)
                    if y == refYear {
                        buckets[4, default: []].append(e)
                    } else if y == refYear - 1 {
                        buckets[5, default: []].append(e)
                    } else {
                        buckets[6, default: []].append(e)
                    }
                }
            }

            let matchesSort =
                (groupBy == .date && sortKey == .date)
                || (groupBy == .created && sortKey == .created)
                || (groupBy == .dateAdded && sortKey == .dateAdded)
            var datedIndices = Array(0...6)
            if matchesSort && ascending {
                datedIndices.reverse()
            }
            let orderedIndices = datedIndices + [7]
            return orderedIndices.compactMap { idx in
                guard let items = buckets[idx], !items.isEmpty else { return nil }
                return FileEntryGroup(id: "date:\(idx)", title: bucketTitles[idx], entries: sortBucket(items))
            }

        case .size:
            let folderGroupTitle = GotooL10n.text("fileService.group.folder", defaultValue: "Folders")
            let bucketTitles = [
                GotooL10n.text("fileService.group.size.huge", defaultValue: "Huge (> 1 GB)"),
                GotooL10n.text("fileService.group.size.large", defaultValue: "Large (100 MB – 1 GB)"),
                GotooL10n.text("fileService.group.size.medium", defaultValue: "Medium (10 MB – 100 MB)"),
                GotooL10n.text("fileService.group.size.smallMedium", defaultValue: "Small-Medium (1 MB – 10 MB)"),
                GotooL10n.text("fileService.group.size.small", defaultValue: "Small (< 1 MB)"),
                GotooL10n.text("fileService.group.size.empty", defaultValue: "Empty (0 bytes)"),
                GotooL10n.text("fileService.group.size.unknown", defaultValue: "Unknown Size"),
            ]
            var folderItems: [FileEntry] = []
            var buckets: [Int: [FileEntry]] = [:]
            for e in entries {
                if e.isEffectiveFolder {
                    folderItems.append(e)
                    continue
                }
                guard let sz = e.fileSize else {
                    buckets[6, default: []].append(e)
                    continue
                }
                if sz > 1_000_000_000 {
                    buckets[0, default: []].append(e)
                } else if sz >= 100_000_000 {
                    buckets[1, default: []].append(e)
                } else if sz >= 10_000_000 {
                    buckets[2, default: []].append(e)
                } else if sz >= 1_000_000 {
                    buckets[3, default: []].append(e)
                } else if sz > 0 {
                    buckets[4, default: []].append(e)
                } else {
                    buckets[5, default: []].append(e)
                }
            }
            var sizedIndices = Array(0...5)
            if sortKey == .size && ascending {
                sizedIndices.reverse()
            }
            var result: [FileEntryGroup] = []
            if folderPlacement == .top && !folderItems.isEmpty {
                result.append(FileEntryGroup(id: "size:__folder__", title: folderGroupTitle, entries: sortBucket(folderItems)))
            }
            for idx in sizedIndices {
                if let items = buckets[idx], !items.isEmpty {
                    result.append(FileEntryGroup(id: "size:\(idx)", title: bucketTitles[idx], entries: sortBucket(items)))
                }
            }
            if folderPlacement == .mixed && !folderItems.isEmpty {
                result.append(FileEntryGroup(id: "size:__folder__", title: folderGroupTitle, entries: sortBucket(folderItems)))
            }
            if let unknown = buckets[6], !unknown.isEmpty {
                result.append(FileEntryGroup(id: "size:6", title: bucketTitles[6], entries: sortBucket(unknown)))
            }
            if folderPlacement == .bottom && !folderItems.isEmpty {
                result.append(FileEntryGroup(id: "size:__folder__", title: folderGroupTitle, entries: sortBucket(folderItems)))
            }
            return result

        case .tag:
            var untagged: [FileEntry] = []
            var buckets: [String: [FileEntry]] = [:]
            for e in entries {
                let validTags = e.tagNames.filter { !$0.isEmpty }
                if validTags.isEmpty {
                    untagged.append(e)
                } else {
                    var seenForEntry: Set<String> = []
                    for tag in validTags {
                        let key = tag.lowercased()
                        guard seenForEntry.insert(key).inserted else { continue }
                        buckets[tag, default: []].append(e)
                    }
                }
            }
            let tagAsc = (sortKey == .tag) ? ascending : true
            let orderedKeys = buckets.keys.sorted {
                let cmp = $0.localizedStandardCompare($1)
                return tagAsc ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
            }
            var result: [FileEntryGroup] = []
            for k in orderedKeys {
                if let items = buckets[k], !items.isEmpty {
                    result.append(FileEntryGroup(id: "tag:\(k)", title: k, entries: sortBucket(items)))
                }
            }
            if !untagged.isEmpty {
                result.append(
                    FileEntryGroup(
                        id: "tag:__none__",
                        title: GotooL10n.text("fileService.group.noTag", defaultValue: "No Tag"),
                        entries: sortBucket(untagged)
                    )
                )
            }
            return result
        }
    }

    // MARK: - 基础文件操作

    public enum RenameGuardrailPrompt: Equatable, Sendable {
        case leadingDot(itemName: String)
        case extensionChange(oldExtension: String, newExtension: String)
        case extensionAddition(newExtension: String)
        case extensionRemoval(oldExtension: String)
    }

    public static func isValidItemName(_ trimmed: String) -> Bool {
        !trimmed.isEmpty
            && trimmed != "."
            && trimmed != ".."
            && !trimmed.contains("/")
            && !trimmed.contains(":")
            && !trimmed.contains("\0")
    }

    public static func validateItemName(_ trimmed: String) -> FileOpError? {
        if trimmed.contains("/") || trimmed.contains(":") {
            return FileOpError(
                message: GotooL10n.text(
                    "fileOp.error.invalidNameCharacters",
                    defaultValue: "Item names cannot contain \"/\" or \":\""
                )
            )
        }
        guard isValidItemName(trimmed) else {
            return FileOpError(message: GotooL10n.text("fileOp.error.invalidFileName", defaultValue: "Invalid file name"))
        }
        return nil
    }

    public static func renameGuardrailPrompts(
        for entry: FileEntry,
        targetName: String,
        skipExtensionCheck: Bool = false
    ) -> [RenameGuardrailPrompt] {
        renameGuardrailPrompts(
            currentName: entry.name,
            targetName: targetName,
            isEffectiveFolder: entry.isEffectiveFolder,
            skipExtensionCheck: skipExtensionCheck
        )
    }

    public static func renameGuardrailPrompts(
        currentName: String,
        targetName: String,
        isEffectiveFolder: Bool,
        skipExtensionCheck: Bool = false
    ) -> [RenameGuardrailPrompt] {
        let trimmed = targetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != currentName else { return [] }

        var prompts: [RenameGuardrailPrompt] = []

        if !currentName.hasPrefix(".") && trimmed.hasPrefix(".") {
            prompts.append(.leadingDot(itemName: trimmed))
        }

        if !isEffectiveFolder && !skipExtensionCheck {
            let oldExtension = fileExtension(for: currentName)
            let newExtension = fileExtension(for: trimmed)
            if oldExtension.caseInsensitiveCompare(newExtension) != .orderedSame {
                switch (oldExtension.isEmpty, newExtension.isEmpty) {
                case (false, false):
                    prompts.append(.extensionChange(oldExtension: oldExtension, newExtension: newExtension))
                case (true, false):
                    prompts.append(.extensionAddition(newExtension: newExtension))
                case (false, true):
                    prompts.append(.extensionRemoval(oldExtension: oldExtension))
                case (true, true):
                    break
                }
            }
        }

        return prompts
    }

    private static func fileExtension(for name: String) -> String {
        guard let dotIndex = name.lastIndex(of: ".") else { return "" }
        let stem = name[..<dotIndex]
        guard !stem.isEmpty, !stem.allSatisfy({ $0 == "." }) else { return "" }
        let afterDot = name.index(after: dotIndex)
        guard afterDot < name.endIndex else { return "" }
        return String(name[afterDot...])
    }

    public static func itemExistsAtPath(_ path: String, fm: FileManager = .default) -> Bool {
        if fm.fileExists(atPath: path) { return true }
        var st = stat()
        return lstat(path, &st) == 0
    }

    public static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        if let idA = (try? a.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject,
            let idB = (try? b.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
        {
            return idA.isEqual(idB)
        }
        return a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path
    }

    public static func isSelfOrDescendant(source: URL, destination: URL) -> Bool {
        let srcPath = source.resolvingSymlinksInPath().standardizedFileURL.path
        let dstPath = destination.resolvingSymlinksInPath().standardizedFileURL.path
        if srcPath == dstPath { return true }
        let prefix = srcPath.hasSuffix("/") ? srcPath : srcPath + "/"
        return dstPath.hasPrefix(prefix)
    }

    public struct LocalTransferResult: Sendable {
        public let pairs: [(from: URL, to: URL)]
        public let replacedTrashPairs: [(original: URL, trashed: URL)]

        public init(
            pairs: [(from: URL, to: URL)],
            replacedTrashPairs: [(original: URL, trashed: URL)] = []
        ) {
            self.pairs = pairs
            self.replacedTrashPairs = replacedTrashPairs
        }
    }

    private static func atomicTempURL(nextTo target: URL) -> URL {
        target.deletingLastPathComponent().appendingPathComponent(".gotoo-tmp-\(UUID().uuidString)")
    }

    internal static func isTrashUnsupportedError(_ error: Error) -> Bool {
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        let isFeatureUnsupported =
            (nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.featureUnsupported.rawValue)
            || (underlying.map { $0.domain == NSCocoaErrorDomain && $0.code == CocoaError.featureUnsupported.rawValue } ?? false)
        let isNotSupportedPOSIX =
            isPOSIXError(nsError, code: .ENOTSUP)
            || isPOSIXError(nsError, code: .EOPNOTSUPP)
            || (underlying.map { isPOSIXError($0, code: .ENOTSUP) || isPOSIXError($0, code: .EOPNOTSUPP) } ?? false)
        return isFeatureUnsupported || isNotSupportedPOSIX
    }

    private static func trashUnsupportedForReplaceError(for target: URL) -> FileOpError {
        FileOpError(
            message: String(
                format: GotooL10n.text(
                    "fileOp.error.trashUnsupportedForReplace",
                    defaultValue: "Cannot move \"%@\" to the Trash because this volume does not support Trash."
                ),
                target.lastPathComponent
            ),
            recoverySuggestion: GotooL10n.text(
                "fileOp.recovery.trashUnsupportedForReplace",
                defaultValue: "Choose Keep Both or delete the existing item manually before replacing."
            )
        )
    }

    @discardableResult
    internal static func placeStagedItemReplacingTargetWithTrash(
        stagedURL: URL,
        target: URL,
        fm: FileManager = .default,
        trashHandler: ((URL) throws -> URL?)? = nil
    ) throws -> (original: URL, trashed: URL)? {
        guard itemExistsAtPath(target.path, fm: fm) else {
            try fm.moveItem(at: stagedURL, to: target)
            return nil
        }

        let trashedURL: URL?
        do {
            if let trashHandler {
                trashedURL = try trashHandler(target)
            } else {
                var resulting: NSURL?
                try fm.trashItem(at: target, resultingItemURL: &resulting)
                trashedURL = resulting as URL?
            }
        } catch {
            if isTrashUnsupportedError(error) {
                throw trashUnsupportedForReplaceError(for: target)
            }
            throw error
        }

        do {
            try fm.moveItem(at: stagedURL, to: target)
        } catch {
            if let trashedURL {
                try? fm.moveItem(at: trashedURL, to: target)
            }
            throw error
        }
        return trashedURL.map { (original: target, trashed: $0) }
    }

    @discardableResult
    internal static func performTrashBackedOverwrite(
        at target: URL,
        fm: FileManager = .default,
        trashHandler: ((URL) throws -> URL?)? = nil,
        rollbackStaged: ((URL) -> Void)? = nil,
        stageItem: (URL) throws -> Void
    ) throws -> (original: URL, trashed: URL)? {
        let tempURL = atomicTempURL(nextTo: target)
        let cleanupStaged: (URL) -> Void = { staged in
            if let rollbackStaged {
                rollbackStaged(staged)
            } else {
                try? fm.removeItem(at: staged)
            }
        }
        do {
            try stageItem(tempURL)
            return try placeStagedItemReplacingTargetWithTrash(
                stagedURL: tempURL,
                target: target,
                fm: fm,
                trashHandler: trashHandler
            )
        } catch {
            if itemExistsAtPath(tempURL.path, fm: fm) {
                cleanupStaged(tempURL)
            }
            throw error
        }
    }

    @discardableResult
    public static func createNewFolder(at directory: URL, name: String) -> Result<URL, FileOpError> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidItemName(trimmed) else {
            return .failure(FileOpError(message: GotooL10n.text("fileOp.error.invalidFolderName", defaultValue: "Invalid folder name")))
        }
        let target = directory.appendingPathComponent(trimmed)
        let fm = FileManager.default
        if itemExistsAtPath(target.path, fm: fm) {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text("fileOp.error.itemAlreadyExists", defaultValue: "An item with the same name already exists: %@"),
                        trimmed
                    )
                )
            )
        }
        do {
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            return .success(target)
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    @discardableResult
    public static func createNewFile(at directory: URL, name: String, content: Data = Data()) -> Result<URL, FileOpError> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidItemName(trimmed) else {
            return .failure(FileOpError(message: GotooL10n.text("fileOp.error.invalidFileName", defaultValue: "Invalid file name")))
        }
        let target = directory.appendingPathComponent(trimmed)
        let fm = FileManager.default
        if itemExistsAtPath(target.path, fm: fm) {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text("fileOp.error.itemAlreadyExists", defaultValue: "An item with the same name already exists: %@"),
                        trimmed
                    )
                )
            )
        }
        do {
            try content.write(to: target, options: .atomic)
            return .success(target)
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    private static let templateDateRegex = try? NSRegularExpression(pattern: #"\$date\(([^)]+)\)"#)
    private static let templateDateFormatterCache = OSAllocatedUnfairLock(uncheckedState: [String: DateFormatter]())

    static func formatTemplateDate(_ date: Date, format: String) -> String {
        let trimmed = format.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveFormat = trimmed.isEmpty ? "yyyy-MM-dd" : trimmed
        return templateDateFormatterCache.withLockUnchecked { cache in
            let fmt: DateFormatter
            if let cached = cache[effectiveFormat] {
                fmt = cached
            } else {
                let created = DateFormatter()
                created.locale = Locale(identifier: "en_US_POSIX")
                created.dateFormat = effectiveFormat
                if cache.count >= 32 {
                    cache.removeAll()
                }
                cache[effectiveFormat] = created
                fmt = created
            }
            return fmt.string(from: date)
        }
    }

    /// 展开新建文件模板中的日期与时间变量（`$date(yyyy-MM-dd)`、`$year`、`$month`、`$day`、`$timestamp`）。
    public static func expandTemplateVariables(_ input: String, now: Date = Date()) -> String {
        var result = input
        if let re = templateDateRegex {
            let fullRange = NSRange(result.startIndex..<result.endIndex, in: result)
            let matches = re.matches(in: result, range: fullRange).reversed()
            for m in matches {
                guard let allRange = Range(m.range, in: result),
                    let fmtRange = Range(m.range(at: 1), in: result)
                else { continue }
                let fmt = String(result[fmtRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                result.replaceSubrange(allRange, with: formatTemplateDate(now, format: fmt))
            }
        }
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        let yr = String(format: "%04d", comps.year ?? 2026)
        let mo = String(format: "%02d", comps.month ?? 1)
        let dy = String(format: "%02d", comps.day ?? 1)
        let ts = String(Int(now.timeIntervalSince1970))
        result = result.replacingOccurrences(of: "$year", with: yr)
            .replacingOccurrences(of: "$month", with: mo)
            .replacingOccurrences(of: "$day", with: dy)
            .replacingOccurrences(of: "$timestamp", with: ts)
        return result
    }

    @discardableResult
    public static func createFileFromTemplate(
        _ template: NewFileTemplate,
        in directory: URL,
        customName: String? = nil,
        now: Date = Date()
    ) -> Result<URL, FileOpError> {
        let rawName = expandTemplateVariables(customName ?? template.fileNamePattern, now: now)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidItemName(rawName) else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text("fileOp.error.invalidTemplateFilename", defaultValue: "Invalid filename generated by template: %@"),
                        rawName
                    )
                )
            )
        }
        let fm = FileManager.default
        let target = uniqueTarget(directory, rawName, fm)
        let body = expandTemplateVariables(template.defaultContent, now: now)
        do {
            try Data(body.utf8).write(to: target, options: .atomic)
            if template.makeExecutable {
                try? fm.setAttributes([.posixPermissions: NSNumber(value: Int(0o755))], ofItemAtPath: target.path)
            }
            return .success(target)
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    public static func newFolderWithSelection(
        _ entries: [FileEntry],
        in directory: URL,
        folderName: String = GotooL10n.text("fileService.defaultNewFolderName", defaultValue: "New Folder")
    ) -> Result<URL, FileOpError> {
        newFolderWithSelectionMoving(entries, in: directory, folderName: folderName).map(\.folder)
    }

    public static func newFolderWithSelectionMoving(
        _ entries: [FileEntry],
        in directory: URL,
        folderName: String = GotooL10n.text("fileService.defaultNewFolderName", defaultValue: "New Folder")
    ) -> Result<(folder: URL, moved: [(from: URL, to: URL)]), FileOpError> {
        let trimmed = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidItemName(trimmed) else {
            return .failure(FileOpError(message: GotooL10n.text("fileOp.error.invalidFolderName", defaultValue: "Invalid folder name")))
        }
        let fm = FileManager.default
        let targetFolder = uniqueTarget(directory, trimmed, fm)
        var moved: [(from: URL, to: URL)] = []
        do {
            try fm.createDirectory(at: targetFolder, withIntermediateDirectories: true)
            for entry in entries {
                let dest = uniqueTarget(targetFolder, entry.name, fm)
                try fm.moveItem(at: entry.url, to: dest)
                moved.append((from: entry.url, to: dest))
            }
            return .success((folder: targetFolder, moved: moved))
        } catch {
            for pair in moved.reversed() {
                if itemExistsAtPath(pair.to.path, fm: fm) && !itemExistsAtPath(pair.from.path, fm: fm) {
                    try? fm.moveItem(at: pair.to, to: pair.from)
                }
            }
            if moved.isEmpty {
                try? fm.removeItem(at: targetFolder)
            }
            return .failure(FileOpError.from(error))
        }
    }

    public static func rename(_ item: FileEntry, to newName: String) -> Result<URL, FileOpError> {
        rename(url: item.url, to: newName)
    }

    public static func rename(url: URL, to newName: String) -> Result<URL, FileOpError> {
        let fm = FileManager.default
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let validationError = validateItemName(trimmed) {
            return .failure(validationError)
        }
        let parent = url.deletingLastPathComponent()
        let target = parent.appendingPathComponent(trimmed)
        if target.path == url.path { return .success(url) }
        // 大小写仅改变时（APFS 默认大小写不敏感）直接允许 moveItem
        let sameCaseInsensitive = target.path.lowercased() == url.path.lowercased()
        if !sameCaseInsensitive && fm.fileExists(atPath: target.path) {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text("fileOp.error.itemAlreadyExists", defaultValue: "An item with the same name already exists: %@"),
                        trimmed
                    )
                )
            )
        }
        do {
            try fm.moveItem(at: url, to: target)
            return .success(target)
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    /// 批量重命名（两阶段临时中转，避免 A->B 与 B->A 循环冲突），返回成功映射表以便撤销。
    public static func batchRename(
        mappings: [(source: URL, newName: String)]
    ) -> Result<[(from: URL, to: URL)], FileOpError> {
        let fm = FileManager.default
        let nonTrivial = mappings.filter { $0.source.lastPathComponent != $0.newName }
        guard !nonTrivial.isEmpty else { return .success([]) }

        // 检查目标名是否互相重复，或撞上目录里未参与重命名的已有文件（APFS 默认大小写不敏感）
        let sourcePathsLower = Set(nonTrivial.map { $0.source.standardizedFileURL.path.lowercased() })
        var seenTargetsLower = Set<String>()
        var normalizedItems: [(source: URL, trimmedName: String)] = []
        for (src, newName) in nonTrivial {
            let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidItemName(trimmed) else {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("fileOp.error.invalidTargetName", defaultValue: "Invalid target name: %@"),
                            newName
                        )
                    )
                )
            }
            let target = src.deletingLastPathComponent().appendingPathComponent(trimmed).standardizedFileURL
            let targetLower = target.path.lowercased()
            if !seenTargetsLower.insert(targetLower).inserted {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("fileOp.error.duplicateTargetName", defaultValue: "Duplicate target name: %@"),
                            trimmed
                        )
                    )
                )
            }
            if itemExistsAtPath(target.path, fm: fm) && !sourcePathsLower.contains(targetLower) {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("fileOp.error.itemAlreadyExists", defaultValue: "An item with the same name already exists: %@"),
                            trimmed
                        )
                    )
                )
            }
            normalizedItems.append((src, trimmed))
        }

        // Phase 1: move each source to a unique staging temp name in the same directory
        var staged: [(temp: URL, final: URL, original: URL)] = []
        var completedPairs: [(temp: URL, final: URL, original: URL)] = []
        let batchToken = UUID().uuidString.prefix(8)
        do {
            for (index, item) in normalizedItems.enumerated() {
                let dir = item.source.deletingLastPathComponent()
                let tempURL = dir.appendingPathComponent(".gotoo-rename-\(batchToken)-\(index)")
                let finalURL = dir.appendingPathComponent(item.trimmedName)
                try fm.moveItem(at: item.source, to: tempURL)
                staged.append((tempURL, finalURL, item.source))
            }
            var completed: [(from: URL, to: URL)] = []
            for entry in staged {
                try fm.moveItem(at: entry.temp, to: entry.final)
                completedPairs.append(entry)
                completed.append((entry.original, entry.final))
            }
            return .success(completed)
        } catch {
            // 先撤回 Phase 2 已完成的条目到 temp，再把所有 temp 恢复到 original
            for entry in completedPairs.reversed() {
                if itemExistsAtPath(entry.final.path, fm: fm) && !itemExistsAtPath(entry.temp.path, fm: fm) {
                    try? fm.moveItem(at: entry.final, to: entry.temp)
                }
            }
            for entry in staged.reversed() where itemExistsAtPath(entry.temp.path, fm: fm) {
                try? fm.moveItem(at: entry.temp, to: entry.original)
            }
            return .failure(FileOpError.from(error))
        }
    }

    public static func delete(_ items: [FileEntry], directly: Bool = false) -> OpResult {
        deleteURLs(items.map(\.url), directly: directly)
    }

    public static func deleteURLs(_ urls: [URL], directly: Bool = false) -> OpResult {
        let fm = FileManager.default
        var failures: [String] = []
        for url in urls {
            do {
                if directly {
                    try fm.removeItem(at: url)
                } else {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                }
            } catch {
                failures.append("\(url.lastPathComponent)：\(UserFacingErrorMapper.map(error).message)")
            }
        }
        return failures.isEmpty ? .success(()) : .failure(FileOpError(message: failures.joined(separator: "\n")))
    }

    public enum TrashFailureReason: Sendable, Equatable {
        case locked
        case readOnlyFolder
        case securityBlocked
        case other
    }

    public struct PartialTrashFailure: Sendable, Equatable {
        public let url: URL
        public let message: String
        public let reason: TrashFailureReason

        public init(url: URL, message: String, reason: TrashFailureReason = .other) {
            self.url = url
            self.message = message
            self.reason = reason
        }
    }

    public struct PartialTrashResult: Sendable {
        public let trashed: [(original: URL, trashed: URL)]
        public let failures: [PartialTrashFailure]

        public var errorMessage: String? {
            failures.isEmpty ? nil : failures.map(\.message).joined(separator: "\n")
        }

        public init(
            trashed: [(original: URL, trashed: URL)],
            failures: [PartialTrashFailure] = []
        ) {
            self.trashed = trashed
            self.failures = failures
        }
    }

    public static func classifyTrashFailure(
        for url: URL,
        error: Error,
        fileManager: FileManager = .default
    ) -> TrashFailureReason {
        if isLocked(at: url) {
            return .locked
        }

        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError

        let isReadOnlyVolume =
            (nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileWriteVolumeReadOnly.rawValue)
            || isPOSIXError(nsError, code: .EROFS)
            || (underlying.map { isPOSIXError($0, code: .EROFS) } ?? false)
        if isReadOnlyVolume {
            return .readOnlyFolder
        }

        if url.isFileURL {
            let parentURL = url.deletingLastPathComponent()
            if fileManager.fileExists(atPath: parentURL.path),
                !fileManager.isWritableFile(atPath: parentURL.path)
            {
                return .readOnlyFolder
            }
        }

        let isPermissionBlocked =
            isPOSIXError(nsError, code: .EPERM)
            || isPOSIXError(nsError, code: .EACCES)
            || (underlying.map { isPOSIXError($0, code: .EPERM) || isPOSIXError($0, code: .EACCES) } ?? false)
            || (nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileWriteNoPermission.rawValue)
        if isPermissionBlocked {
            return .securityBlocked
        }

        return .other
    }

    private static func isPOSIXError(_ error: NSError, code: POSIXErrorCode) -> Bool {
        error.domain == NSPOSIXErrorDomain && error.code == Int(code.rawValue)
    }

    public static func trashURLsReturningPartialResult(_ urls: [URL]) -> PartialTrashResult {
        let fm = FileManager.default
        var trashed: [(original: URL, trashed: URL)] = []
        var failures: [PartialTrashFailure] = []
        for url in urls {
            do {
                var resulting: NSURL?
                try fm.trashItem(at: url, resultingItemURL: &resulting)
                if let res = resulting as URL? {
                    trashed.append((url, res))
                }
            } catch {
                let message = "\(url.lastPathComponent)：\(UserFacingErrorMapper.map(error).message)"
                let reason = classifyTrashFailure(for: url, error: error, fileManager: fm)
                failures.append(PartialTrashFailure(url: url, message: message, reason: reason))
            }
        }
        return PartialTrashResult(trashed: trashed, failures: failures)
    }

    public static func trashURLsReturningTrashed(_ urls: [URL]) -> Result<[(original: URL, trashed: URL)], FileOpError> {
        let partial = trashURLsReturningPartialResult(urls)
        if let errorMessage = partial.errorMessage {
            return .failure(FileOpError(message: errorMessage))
        }
        return .success(partial.trashed)
    }

    public static func copy(
        _ items: [FileEntry],
        to destination: URL,
        conflict: ConflictPolicy = .keepBoth
    ) -> Result<[(from: URL, to: URL)], FileOpError> {
        copyURLs(items.map(\.url), to: destination, conflict: conflict)
    }

    public static func copyURLs(
        _ urls: [URL],
        to destination: URL,
        conflict: ConflictPolicy = .keepBoth
    ) -> Result<[(from: URL, to: URL)], FileOpError> {
        copyURLsDetailed(urls, to: destination, conflict: conflict).map(\.pairs)
    }

    public static func copyURLsDetailed(
        _ urls: [URL],
        to destination: URL,
        conflict: ConflictPolicy = .keepBoth
    ) -> Result<LocalTransferResult, FileOpError> {
        let fm = FileManager.default
        guard fm.fileExists(atPath: destination.path) else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text("fileOp.error.destDirNotFound", defaultValue: "Destination folder does not exist: %@"),
                        destination.path
                    )
                )
            )
        }
        var copied: [(from: URL, to: URL)] = []
        var replacedTrashPairs: [(original: URL, trashed: URL)] = []
        var failures: [String] = []
        for src in urls {
            if isSelfOrDescendant(source: src, destination: destination) {
                failures.append(
                    formatItemFailure(
                        name: src.lastPathComponent,
                        reason: GotooL10n.text("fileOp.error.copyIntoSelf", defaultValue: "Cannot copy a folder into itself or a subfolder")
                    )
                )
                continue
            }
            let candidate = destination.appendingPathComponent(src.lastPathComponent)
            let effectiveConflict: ConflictPolicy =
                itemExistsAtPath(candidate.path, fm: fm)
                ? ConditionalConflictEvaluator.resolve(policy: conflict, sourceURL: src, existingURL: candidate)
                : conflict
            guard
                let target = resolveTarget(
                    destination: destination,
                    name: src.lastPathComponent,
                    policy: effectiveConflict,
                    source: src,
                    fm: fm
                )
            else {
                continue
            }
            do {
                if isSameFile(src, target) {
                    continue
                }
                if effectiveConflict == .merge && itemExistsAtPath(target.path, fm: fm) {
                    if isRealDirectory(src) && isRealDirectory(target) {
                        let mergeReplaced = OSAllocatedUnfairLock<[(original: URL, trashed: URL)]>(initialState: [])
                        if case .failure(let err) = mergeDirectoryStreaming(
                            from: src,
                            to: target,
                            fileConflictPolicy: .keepBoth,
                            isCancelled: { false },
                            onReplacedTarget: { pair in
                                mergeReplaced.withLock { $0.append(pair) }
                            },
                            onBytesCopied: { _ in }
                        ) {
                            failures.append(formatItemFailure(name: src.lastPathComponent, reason: err.message))
                            continue
                        }
                        replacedTrashPairs.append(contentsOf: mergeReplaced.withLock { $0 })
                        copied.append((src, target))
                        continue
                    }
                    let fallbackTarget = uniqueTarget(destination, src.lastPathComponent, fm)
                    try fm.copyItem(at: src, to: fallbackTarget)
                    copied.append((src, fallbackTarget))
                    continue
                }
                if (effectiveConflict == .overwrite || effectiveConflict == .resume) && itemExistsAtPath(target.path, fm: fm) {
                    if let trashedPair = try performTrashBackedOverwrite(at: target, fm: fm) { tempURL in
                        try fm.copyItem(at: src, to: tempURL)
                    } {
                        replacedTrashPairs.append(trashedPair)
                    }
                } else {
                    try fm.copyItem(at: src, to: target)
                }
                copied.append((src, target))
            } catch {
                failures.append(formatItemFailure(name: src.lastPathComponent, reason: UserFacingErrorMapper.map(error).message))
            }
        }
        if failures.isEmpty {
            return .success(LocalTransferResult(pairs: copied, replacedTrashPairs: replacedTrashPairs))
        }
        return .failure(FileOpError(message: failures.joined(separator: "\n")))
    }

    public static func move(
        _ items: [FileEntry],
        to destination: URL,
        conflict: ConflictPolicy = .keepBoth
    ) -> Result<[(from: URL, to: URL)], FileOpError> {
        moveURLs(items.map(\.url), to: destination, conflict: conflict)
    }

    public static func moveURLs(
        _ urls: [URL],
        to destination: URL,
        conflict: ConflictPolicy = .keepBoth
    ) -> Result<[(from: URL, to: URL)], FileOpError> {
        moveURLsDetailed(urls, to: destination, conflict: conflict).map(\.pairs)
    }

    public static func moveURLsDetailed(
        _ urls: [URL],
        to destination: URL,
        conflict: ConflictPolicy = .keepBoth
    ) -> Result<LocalTransferResult, FileOpError> {
        let fm = FileManager.default
        guard fm.fileExists(atPath: destination.path) else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text("fileOp.error.destDirNotFound", defaultValue: "Destination folder does not exist: %@"),
                        destination.path
                    )
                )
            )
        }
        var moved: [(from: URL, to: URL)] = []
        var replacedTrashPairs: [(original: URL, trashed: URL)] = []
        var failures: [String] = []
        for src in urls {
            if isSelfOrDescendant(source: src, destination: destination) {
                failures.append(
                    formatItemFailure(
                        name: src.lastPathComponent,
                        reason: GotooL10n.text("fileOp.error.moveIntoSelf", defaultValue: "Cannot move a folder into itself or a subfolder")
                    )
                )
                continue
            }
            if src.deletingLastPathComponent().standardizedFileURL.path.lowercased() == destination.standardizedFileURL.path.lowercased() {
                continue
            }
            let candidate = destination.appendingPathComponent(src.lastPathComponent)
            let effectiveConflict: ConflictPolicy =
                itemExistsAtPath(candidate.path, fm: fm)
                ? ConditionalConflictEvaluator.resolve(policy: conflict, sourceURL: src, existingURL: candidate)
                : conflict
            guard
                let target = resolveTarget(
                    destination: destination,
                    name: src.lastPathComponent,
                    policy: effectiveConflict,
                    source: src,
                    fm: fm
                )
            else {
                continue
            }
            do {
                if isSameFile(src, target) {
                    if src.path != target.path {
                        let tmp = atomicTempURL(nextTo: target)
                        try fm.moveItem(at: src, to: tmp)
                        try fm.moveItem(at: tmp, to: target)
                    }
                } else if effectiveConflict == .merge && itemExistsAtPath(target.path, fm: fm) {
                    if isRealDirectory(src) && isRealDirectory(target) {
                        let mergeReplaced = OSAllocatedUnfairLock<[(original: URL, trashed: URL)]>(initialState: [])
                        if case .failure(let err) = mergeDirectoryStreaming(
                            from: src,
                            to: target,
                            fileConflictPolicy: .keepBoth,
                            isCancelled: { false },
                            onReplacedTarget: { pair in
                                mergeReplaced.withLock { $0.append(pair) }
                            },
                            onBytesCopied: { _ in }
                        ) {
                            failures.append(formatItemFailure(name: src.lastPathComponent, reason: err.message))
                            continue
                        }
                        try fm.removeItem(at: src)
                        replacedTrashPairs.append(contentsOf: mergeReplaced.withLock { $0 })
                        moved.append((src, target))
                        continue
                    }
                    let fallbackTarget = uniqueTarget(destination, src.lastPathComponent, fm)
                    try fm.moveItem(at: src, to: fallbackTarget)
                    moved.append((src, fallbackTarget))
                    continue
                } else if (effectiveConflict == .overwrite || effectiveConflict == .resume) && itemExistsAtPath(target.path, fm: fm) {
                    let trashedPair = try performTrashBackedOverwrite(
                        at: target,
                        fm: fm,
                        rollbackStaged: { staged in
                            try? fm.moveItem(at: staged, to: src)
                        },
                        stageItem: { tempURL in
                            try fm.moveItem(at: src, to: tempURL)
                        }
                    )
                    if let trashedPair {
                        replacedTrashPairs.append(trashedPair)
                    }
                } else {
                    try fm.moveItem(at: src, to: target)
                }
                moved.append((src, target))
            } catch {
                failures.append(formatItemFailure(name: src.lastPathComponent, reason: UserFacingErrorMapper.map(error).message))
            }
        }
        if failures.isEmpty {
            return .success(LocalTransferResult(pairs: moved, replacedTrashPairs: replacedTrashPairs))
        }
        return .failure(FileOpError(message: failures.joined(separator: "\n")))
    }

    /// 「同磁盘移动、跨磁盘复制」判断。
    public static func areOnSameVolume(_ a: URL, _ b: URL) -> Bool {
        let v1 = (try? a.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        let v2 = (try? b.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        guard let v1, let v2 else { return false }
        return v1.isEqual(v2)
    }

    public static func duplicate(_ entries: [FileEntry]) -> Result<[URL], FileOpError> {
        let fm = FileManager.default
        var created: [URL] = []
        var failures: [String] = []
        for entry in entries {
            let parent = entry.url.deletingLastPathComponent()
            let target = uniqueCopyName(parent, entry.name, fm)
            do {
                try fm.copyItem(at: entry.url, to: target)
                created.append(target)
            } catch {
                failures.append(formatItemFailure(name: entry.name, reason: UserFacingErrorMapper.map(error).message))
            }
        }
        return failures.isEmpty ? .success(created) : .failure(FileOpError(message: failures.joined(separator: "\n")))
    }

    // MARK: - 替身 / 链接 / 权限 / 时间戳 / 文件夹合并与扁平化

    public struct LinkItemFailure: Sendable, Equatable {
        public let entryName: String
        public let sourceURL: URL
        public let reason: String

        public init(entryName: String, sourceURL: URL, reason: String) {
            self.entryName = entryName
            self.sourceURL = sourceURL
            self.reason = reason
        }
    }

    public struct LinkBatchResult: Sendable, Equatable {
        public let created: [URL]
        public let failures: [LinkItemFailure]

        public init(created: [URL], failures: [LinkItemFailure]) {
            self.created = created
            self.failures = failures
        }

        public var isCompleteSuccess: Bool { failures.isEmpty }

        public var failureSummary: String {
            failures.map { formatItemFailure(name: $0.entryName, reason: $0.reason) }.joined(separator: "\n")
        }
    }

    public struct SymlinkRetargetRecord: Sendable, Equatable {
        public let linkURL: URL
        public let previousTarget: String
        public let updatedTarget: String

        public init(linkURL: URL, previousTarget: String, updatedTarget: String) {
            self.linkURL = linkURL
            self.previousTarget = previousTarget
            self.updatedTarget = updatedTarget
        }
    }

    private static func existingVolumeDeviceID(for url: URL) -> dev_t? {
        var current = url.standardizedFileURL
        while true {
            var st = stat()
            if lstat(current.path, &st) == 0 {
                return st.st_dev
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path {
                return nil
            }
            current = parent
        }
    }

    public static func isOnSameVolume(_ lhs: URL, _ rhs: URL) -> Bool {
        if let lhsVol = (try? lhs.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject,
            let rhsVol = (try? rhs.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        {
            return lhsVol.isEqual(rhsVol)
        }
        if let lhsDev = existingVolumeDeviceID(for: lhs), let rhsDev = existingVolumeDeviceID(for: rhs) {
            return lhsDev == rhsDev
        }
        return true
    }

    /// Computes a POSIX relative path from `linkParentDirectory` to `targetURL`, falling back to
    /// an absolute path when the two paths reside on different volumes.
    public static func relativeSymlinkDestination(from linkParentDirectory: URL, to targetURL: URL) -> String {
        guard isOnSameVolume(linkParentDirectory, targetURL) else {
            return targetURL.standardizedFileURL.path
        }

        let resolvedParent = linkParentDirectory.resolvingSymlinksInPath().standardizedFileURL
        let resolvedTargetParent = targetURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let targetLastComponent = targetURL.lastPathComponent
        let normalizedTarget: URL
        if targetLastComponent.isEmpty || targetLastComponent == "/" {
            normalizedTarget = resolvedTargetParent
        } else {
            normalizedTarget = resolvedTargetParent.appendingPathComponent(targetLastComponent, isDirectory: false)
        }

        let baseComponents = resolvedParent.pathComponents.filter { $0 != "/" }
        let targetComponents = normalizedTarget.pathComponents.filter { $0 != "/" }

        var commonPrefixCount = 0
        let minCount = min(baseComponents.count, targetComponents.count)
        while commonPrefixCount < minCount && baseComponents[commonPrefixCount] == targetComponents[commonPrefixCount] {
            commonPrefixCount += 1
        }

        let upCount = baseComponents.count - commonPrefixCount
        let downComponents = targetComponents[commonPrefixCount...]
        var relativeParts = Array(repeating: "..", count: upCount)
        relativeParts.append(contentsOf: downComponents)
        if relativeParts.isEmpty {
            return "."
        }
        return relativeParts.joined(separator: "/")
    }

    /// Resolves a user-entered target path into either a relative or absolute POSIX symlink destination string.
    public static func resolvedSymlinkDestination(
        targetPath: String,
        linkParentDirectory: URL,
        useRelativePath: Bool
    ) -> String {
        let expanded = (targetPath as NSString).expandingTildeInPath
        let targetURL: URL
        if expanded.hasPrefix("/") {
            targetURL = URL(fileURLWithPath: expanded).standardizedFileURL
        } else {
            targetURL = linkParentDirectory.appendingPathComponent(expanded).standardizedFileURL
        }
        if useRelativePath {
            return relativeSymlinkDestination(from: linkParentDirectory, to: targetURL)
        }
        return targetURL.path
    }

    private static func isSameDirectory(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.resolvingSymlinksInPath().standardizedFileURL.path == rhs.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func validateDestinationDirectory(_ destinationDirectory: URL, fm: FileManager) -> FileOpError? {
        guard destinationDirectory.isFileURL else {
            return FileOpError(
                message: GotooL10n.text(
                    "fileOp.error.linkLocalOnly",
                    defaultValue: "Links can only be created for local folders and files"
                )
            )
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: destinationDirectory.path, isDirectory: &isDir), isDir.boolValue else {
            return FileOpError(
                message: GotooL10n.text(
                    "fileOp.error.linkDestinationInvalid",
                    defaultValue: "Destination folder does not exist or is not a directory"
                )
            )
        }
        return nil
    }

    private static func validatedCustomName(_ customSingleName: String?) -> Result<String?, FileOpError> {
        guard let raw = customSingleName else { return .success(nil) }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .success(nil) }
        guard isValidItemName(trimmed) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileOp.error.invalidLinkName",
                        defaultValue: "Link name cannot be empty or contain path separators"
                    )
                )
            )
        }
        return .success(trimmed)
    }

    public static func makeAlias(_ entry: FileEntry) -> Result<URL, FileOpError> {
        let parent = entry.url.deletingLastPathComponent()
        let batch = makeAliases([entry], in: parent)
        if let created = batch.created.first {
            return .success(created)
        }
        return .failure(
            FileOpError(
                message: batch.failures.first?.reason
                    ?? GotooL10n.text("fileOp.error.aliasCreateFailed", defaultValue: "Failed to create alias")
            )
        )
    }

    public static func makeAliases(
        _ entries: [FileEntry],
        in destinationDirectory: URL,
        customSingleName: String? = nil
    ) -> LinkBatchResult {
        let fm = FileManager.default
        if let destErr = validateDestinationDirectory(destinationDirectory, fm: fm) {
            let failures = entries.map { LinkItemFailure(entryName: $0.name, sourceURL: $0.url, reason: destErr.message) }
            return LinkBatchResult(created: [], failures: failures)
        }
        let customName: String?
        if entries.count == 1 {
            switch validatedCustomName(customSingleName) {
            case .success(let name):
                customName = name
            case .failure(let err):
                return LinkBatchResult(
                    created: [],
                    failures: [LinkItemFailure(entryName: entries[0].name, sourceURL: entries[0].url, reason: err.message)]
                )
            }
        } else {
            customName = nil
        }

        var created: [URL] = []
        var failures: [LinkItemFailure] = []
        for entry in entries {
            guard !entry.isRemote, !entry.isArchiveMember, entry.url.isFileURL else {
                failures.append(
                    LinkItemFailure(
                        entryName: entry.name,
                        sourceURL: entry.url,
                        reason: GotooL10n.text(
                            "fileOp.error.linkLocalOnly",
                            defaultValue: "Links can only be created for local folders and files"
                        )
                    )
                )
                continue
            }
            let sameParent = isSameDirectory(entry.url.deletingLastPathComponent(), destinationDirectory)
            let desiredName: String
            if let customName {
                desiredName = customName
            } else if sameParent {
                desiredName = String(
                    format: GotooL10n.text("fileService.aliasNameFormat", defaultValue: "%@ alias"),
                    entry.name
                )
            } else {
                desiredName = entry.name
            }
            let aliasURL = uniqueTarget(destinationDirectory, desiredName, fm)
            do {
                let bookmark = try entry.url.bookmarkData(
                    options: [.suitableForBookmarkFile],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                try URL.writeBookmarkData(bookmark, to: aliasURL)
                created.append(aliasURL)
            } catch {
                failures.append(
                    LinkItemFailure(entryName: entry.name, sourceURL: entry.url, reason: FileOpError.from(error).message)
                )
            }
        }
        return LinkBatchResult(created: created, failures: failures)
    }

    public static func makeSymbolicLink(_ entry: FileEntry) -> Result<URL, FileOpError> {
        let parent = entry.url.deletingLastPathComponent()
        let batch = makeSymbolicLinks([entry], in: parent, customSingleName: nil, useRelativePath: false)
        if let created = batch.created.first {
            return .success(created)
        }
        return .failure(
            FileOpError(
                message: batch.failures.first?.reason
                    ?? GotooL10n.text("fileOp.error.symlinkCreateFailed", defaultValue: "Failed to create symbolic link")
            )
        )
    }

    public static func makeSymbolicLinks(
        _ entries: [FileEntry],
        in destinationDirectory: URL,
        customSingleName: String? = nil,
        useRelativePath: Bool = false
    ) -> LinkBatchResult {
        let fm = FileManager.default
        if let destErr = validateDestinationDirectory(destinationDirectory, fm: fm) {
            let failures = entries.map { LinkItemFailure(entryName: $0.name, sourceURL: $0.url, reason: destErr.message) }
            return LinkBatchResult(created: [], failures: failures)
        }
        let customName: String?
        if entries.count == 1 {
            switch validatedCustomName(customSingleName) {
            case .success(let name):
                customName = name
            case .failure(let err):
                return LinkBatchResult(
                    created: [],
                    failures: [LinkItemFailure(entryName: entries[0].name, sourceURL: entries[0].url, reason: err.message)]
                )
            }
        } else {
            customName = nil
        }

        var created: [URL] = []
        var failures: [LinkItemFailure] = []
        for entry in entries {
            guard !entry.isRemote, !entry.isArchiveMember, entry.url.isFileURL else {
                failures.append(
                    LinkItemFailure(
                        entryName: entry.name,
                        sourceURL: entry.url,
                        reason: GotooL10n.text(
                            "fileOp.error.linkLocalOnly",
                            defaultValue: "Links can only be created for local folders and files"
                        )
                    )
                )
                continue
            }
            let sameParent = isSameDirectory(entry.url.deletingLastPathComponent(), destinationDirectory)
            let desiredName: String
            if let customName {
                desiredName = customName
            } else if sameParent {
                desiredName = String(
                    format: GotooL10n.text("fileService.symlinkNameFormat", defaultValue: "%@ symlink"),
                    entry.name
                )
            } else {
                desiredName = entry.name
            }
            let linkURL = uniqueTarget(destinationDirectory, desiredName, fm)
            let destinationPath =
                useRelativePath
                ? relativeSymlinkDestination(from: destinationDirectory, to: entry.url)
                : entry.url.standardizedFileURL.path
            do {
                try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: destinationPath)
                created.append(linkURL)
            } catch {
                failures.append(
                    LinkItemFailure(entryName: entry.name, sourceURL: entry.url, reason: FileOpError.from(error).message)
                )
            }
        }
        return LinkBatchResult(created: created, failures: failures)
    }

    public static func makeHardLink(_ entry: FileEntry) -> Result<URL, FileOpError> {
        let parent = entry.url.deletingLastPathComponent()
        let batch = makeHardLinks([entry], in: parent, customSingleName: nil)
        if let created = batch.created.first {
            return .success(created)
        }
        return .failure(
            FileOpError(
                message: batch.failures.first?.reason
                    ?? GotooL10n.text("fileOp.error.hardlinkCreateFailed", defaultValue: "Failed to create hard link")
            )
        )
    }

    public static func makeHardLinks(
        _ entries: [FileEntry],
        in destinationDirectory: URL,
        customSingleName: String? = nil
    ) -> LinkBatchResult {
        let fm = FileManager.default
        if let destErr = validateDestinationDirectory(destinationDirectory, fm: fm) {
            let failures = entries.map { LinkItemFailure(entryName: $0.name, sourceURL: $0.url, reason: destErr.message) }
            return LinkBatchResult(created: [], failures: failures)
        }
        let customName: String?
        if entries.count == 1 {
            switch validatedCustomName(customSingleName) {
            case .success(let name):
                customName = name
            case .failure(let err):
                return LinkBatchResult(
                    created: [],
                    failures: [LinkItemFailure(entryName: entries[0].name, sourceURL: entries[0].url, reason: err.message)]
                )
            }
        } else {
            customName = nil
        }

        var created: [URL] = []
        var failures: [LinkItemFailure] = []
        for entry in entries {
            guard !entry.isRemote, !entry.isArchiveMember, entry.url.isFileURL else {
                failures.append(
                    LinkItemFailure(
                        entryName: entry.name,
                        sourceURL: entry.url,
                        reason: GotooL10n.text(
                            "fileOp.error.linkLocalOnly",
                            defaultValue: "Links can only be created for local folders and files"
                        )
                    )
                )
                continue
            }
            guard !entry.isDirectory else {
                failures.append(
                    LinkItemFailure(
                        entryName: entry.name,
                        sourceURL: entry.url,
                        reason: GotooL10n.text(
                            "fileOp.error.hardlinkDirectoryUnsupported",
                            defaultValue: "macOS does not support creating hard links to folders"
                        )
                    )
                )
                continue
            }
            guard isOnSameVolume(entry.url, destinationDirectory) else {
                failures.append(
                    LinkItemFailure(
                        entryName: entry.name,
                        sourceURL: entry.url,
                        reason: GotooL10n.text(
                            "fileOp.error.hardlinkCrossVolumeUnsupported",
                            defaultValue: "Hard links cannot span different volumes"
                        )
                    )
                )
                continue
            }
            let sameParent = isSameDirectory(entry.url.deletingLastPathComponent(), destinationDirectory)
            let linkURL: URL
            if let customName {
                linkURL = uniqueTarget(destinationDirectory, customName, fm)
            } else if sameParent {
                linkURL = uniqueCopyName(destinationDirectory, entry.name, fm)
            } else {
                linkURL = uniqueTarget(destinationDirectory, entry.name, fm)
            }
            do {
                try fm.linkItem(at: entry.url, to: linkURL)
                created.append(linkURL)
            } catch let nsError as NSError {
                let isCrossDevice =
                    (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EXDEV))
                    || ((nsError.userInfo[NSUnderlyingErrorKey] as? NSError).map {
                        $0.domain == NSPOSIXErrorDomain && $0.code == Int(EXDEV)
                    } ?? false)
                let reason =
                    isCrossDevice
                    ? GotooL10n.text(
                        "fileOp.error.hardlinkCrossVolumeUnsupported",
                        defaultValue: "Hard links cannot span different volumes"
                    )
                    : FileOpError.from(nsError).message
                failures.append(LinkItemFailure(entryName: entry.name, sourceURL: entry.url, reason: reason))
            }
        }
        return LinkBatchResult(created: created, failures: failures)
    }

    /// Atomically retargets an existing symbolic link by creating a temporary symlink in the same
    /// parent directory and replacing the original link with POSIX `rename(2)`.
    public static func retargetSymbolicLink(at linkURL: URL, to newTarget: String) -> Result<SymlinkRetargetRecord, FileOpError> {
        guard linkURL.isFileURL else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileOp.error.linkLocalOnly",
                        defaultValue: "Links can only be created for local folders and files"
                    )
                )
            )
        }
        guard !newTarget.isEmpty else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileOp.error.symlinkTargetEmpty",
                        defaultValue: "Symlink target path cannot be empty"
                    )
                )
            )
        }

        let linkPath = linkURL.path
        var st = stat()
        guard lstat(linkPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileOp.error.notASymbolicLink",
                        defaultValue: "Selected item is not a symbolic link"
                    )
                )
            )
        }

        let fm = FileManager.default
        let previousTarget: String
        do {
            previousTarget = try fm.destinationOfSymbolicLink(atPath: linkPath)
        } catch {
            return .failure(FileOpError.from(error))
        }

        if previousTarget == newTarget {
            return .success(SymlinkRetargetRecord(linkURL: linkURL, previousTarget: previousTarget, updatedTarget: newTarget))
        }

        let parentDir = linkURL.deletingLastPathComponent()
        let tempURL = parentDir.appendingPathComponent(".gotoo-retarget-\(UUID().uuidString).tmp", isDirectory: false)
        do {
            try fm.createSymbolicLink(atPath: tempURL.path, withDestinationPath: newTarget)
        } catch {
            return .failure(FileOpError.from(error))
        }

        if Darwin.rename(tempURL.path, linkPath) != 0 {
            let errCode = errno
            try? fm.removeItem(at: tempURL)
            let posixErr = NSError(domain: NSPOSIXErrorDomain, code: Int(errCode))
            return .failure(FileOpError.from(posixErr))
        }

        return .success(SymlinkRetargetRecord(linkURL: linkURL, previousTarget: previousTarget, updatedTarget: newTarget))
    }

    public static func toggleExecutable(_ entry: FileEntry) -> Result<Bool, FileOpError> {
        guard !entry.isDirectory else {
            return .failure(FileOpError(message: GotooL10n.text("fileOp.error.selectRegularFile", defaultValue: "Please select a regular file")))
        }
        let fm = FileManager.default
        do {
            let attrs = try fm.attributesOfItem(atPath: entry.url.path)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
            let isExec = (perms & 0o111) != 0
            let nextPerms = isExec ? (perms & ~0o111) : (perms | 0o755)
            try fm.setAttributes([.posixPermissions: NSNumber(value: nextPerms)], ofItemAtPath: entry.url.path)
            return .success(!isExec)
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    public struct TimestampChangeRecord: Sendable, Equatable {
        public let url: URL
        public let previousCreationDate: Date?
        public let previousModificationDate: Date?
        public let updatedCreationDate: Date?
        public let updatedModificationDate: Date?

        public init(
            url: URL,
            previousCreationDate: Date?,
            previousModificationDate: Date?,
            updatedCreationDate: Date?,
            updatedModificationDate: Date?
        ) {
            self.url = url
            self.previousCreationDate = previousCreationDate
            self.previousModificationDate = previousModificationDate
            self.updatedCreationDate = updatedCreationDate
            self.updatedModificationDate = updatedModificationDate
        }
    }

    public struct TimestampUpdateResult: Sendable {
        public let applied: [TimestampChangeRecord]
        public let failures: [String]

        public init(applied: [TimestampChangeRecord], failures: [String]) {
            self.applied = applied
            self.failures = failures
        }

        public var hasFailures: Bool { !failures.isEmpty }
        public var errorMessage: String? { failures.isEmpty ? nil : failures.joined(separator: "\n") }
    }

    /// Updates creation and/or modification timestamps on local file URLs, returning per-item undo records and mapped errors.
    public static func setTimestamps(
        _ urls: [URL],
        creationDate: Date?,
        modificationDate: Date?
    ) -> TimestampUpdateResult {
        guard creationDate != nil || modificationDate != nil else {
            return TimestampUpdateResult(applied: [], failures: [])
        }
        let fm = FileManager.default
        var applied: [TimestampChangeRecord] = []
        var failures: [String] = []

        for url in urls {
            let itemName = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
            do {
                let priorAttrs = try fm.attributesOfItem(atPath: url.path)
                let priorCreation = priorAttrs[.creationDate] as? Date
                let priorModification = priorAttrs[.modificationDate] as? Date

                var attrsToSet: [FileAttributeKey: Any] = [:]
                if let creationDate {
                    attrsToSet[.creationDate] = creationDate
                }
                if let modificationDate {
                    attrsToSet[.modificationDate] = modificationDate
                }
                try fm.setAttributes(attrsToSet, ofItemAtPath: url.path)

                let afterAttrs = try? fm.attributesOfItem(atPath: url.path)
                let updatedCreation: Date? =
                    creationDate != nil ? ((afterAttrs?[.creationDate] as? Date) ?? creationDate) : nil
                let updatedModification: Date? =
                    modificationDate != nil ? ((afterAttrs?[.modificationDate] as? Date) ?? modificationDate) : nil

                applied.append(
                    TimestampChangeRecord(
                        url: url,
                        previousCreationDate: creationDate != nil ? priorCreation : nil,
                        previousModificationDate: modificationDate != nil ? priorModification : nil,
                        updatedCreationDate: updatedCreation,
                        updatedModificationDate: updatedModification
                    )
                )
            } catch {
                failures.append(formatItemFailure(name: itemName, reason: UserFacingErrorMapper.map(error).message))
            }
        }

        return TimestampUpdateResult(applied: applied, failures: failures)
    }

    /// Convenience overload accepting `FileEntry` values for timestamp updates.
    public static func setTimestamps(
        _ entries: [FileEntry],
        creationDate: Date?,
        modificationDate: Date?
    ) -> TimestampUpdateResult {
        setTimestamps(entries.map(\.url), creationDate: creationDate, modificationDate: modificationDate)
    }

    public struct FolderOperationResult: Sendable {
        public let moved: [(from: URL, to: URL)]
        public let trashedFolders: [(original: URL, trashed: URL)]
        public let createdDestination: URL?

        public init(
            moved: [(from: URL, to: URL)],
            trashedFolders: [(original: URL, trashed: URL)],
            createdDestination: URL? = nil
        ) {
            self.moved = moved
            self.trashedFolders = trashedFolders
            self.createdDestination = createdDestination
        }
    }

    /// 将多个文件夹的内容合并到目标文件夹（默认自动保留同名副本或覆盖），清空后的源文件夹移入废纸篓以便撤销恢复。
    public static func mergeFolders(
        _ folders: [FileEntry],
        into destination: URL,
        removeSources: Bool = false
    ) -> Result<FolderOperationResult, FileOpError> {
        let fm = FileManager.default
        let dirs = folders.filter(\.isDirectory)
        guard !dirs.isEmpty else {
            return .failure(FileOpError(message: GotooL10n.text("fileOp.error.noFoldersToMerge", defaultValue: "No folders to merge")))
        }
        let destinationExisted = itemExistsAtPath(destination.path, fm: fm)
        var moved: [(from: URL, to: URL)] = []
        var trashedFolders: [(original: URL, trashed: URL)] = []
        do {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            for folder in dirs {
                if isSelfOrDescendant(source: folder.url, destination: destination) { continue }
                let children = try fm.contentsOfDirectory(at: folder.url, includingPropertiesForKeys: nil, options: [])
                for child in children {
                    let target = uniqueTarget(destination, child.lastPathComponent, fm)
                    try fm.moveItem(at: child, to: target)
                    moved.append((from: child, to: target))
                }
                if removeSources {
                    var resulting: NSURL?
                    try fm.trashItem(at: folder.url, resultingItemURL: &resulting)
                    if let trashedURL = resulting as URL? {
                        trashedFolders.append((original: folder.url, trashed: trashedURL))
                    }
                }
            }
            return .success(
                FolderOperationResult(
                    moved: moved,
                    trashedFolders: trashedFolders,
                    createdDestination: destinationExisted ? nil : destination
                )
            )
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    /// 扁平化（解散）文件夹：将子孙文件（及包目录如 .app）提升到当前目录，并将原空文件夹移入废纸篓。
    public static func flattenFolders(_ folders: [FileEntry]) -> Result<FolderOperationResult, FileOpError> {
        let fm = FileManager.default
        let dirs = folders.filter(\.isDirectory)
        guard !dirs.isEmpty else {
            return .failure(FileOpError(message: GotooL10n.text("fileOp.error.selectAtLeastOneFolder", defaultValue: "Please select at least one folder")))
        }
        var moved: [(from: URL, to: URL)] = []
        var trashedFolders: [(original: URL, trashed: URL)] = []
        do {
            for folder in dirs {
                let parent = folder.url.deletingLastPathComponent()
                guard
                    let enumerator = fm.enumerator(
                        at: folder.url,
                        includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                        options: [.skipsPackageDescendants]
                    )
                else { continue }
                var itemsToMove: [URL] = []
                while let item = enumerator.nextObject() as? URL {
                    let vals = try? item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                    let isDir = vals?.isDirectory ?? false
                    let isPkg = vals?.isPackage ?? false
                    if !isDir || isPkg {
                        itemsToMove.append(item)
                    }
                }
                for fileURL in itemsToMove {
                    let dest = uniqueTarget(parent, fileURL.lastPathComponent, fm)
                    try fm.moveItem(at: fileURL, to: dest)
                    moved.append((from: fileURL, to: dest))
                }
                var resulting: NSURL?
                try fm.trashItem(at: folder.url, resultingItemURL: &resulting)
                if let trashedURL = resulting as URL? {
                    trashedFolders.append((original: folder.url, trashed: trashedURL))
                }
            }
            return .success(FolderOperationResult(moved: moved, trashedFolders: trashedFolders))
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    // MARK: - 统计 / 流式传输 / 冲突检测 / 权限 / 备注 / 文本预览 / 哈希 / Finder 标签 / 路径复制

    public struct LocalConflictProbeResult: Sendable {
        public let existingByName: [String: FileEntry]
        public let isCaseInsensitiveVolume: Bool

        public init(existingByName: [String: FileEntry], isCaseInsensitiveVolume: Bool) {
            self.existingByName = existingByName
            self.isCaseInsensitiveVolume = isCaseInsensitiveVolume
        }
    }

    public static func isCaseInsensitiveVolume(at directory: URL) -> Bool {
        #if os(macOS)
            if let values = try? directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]),
                let supportsCaseSensitive = values.volumeSupportsCaseSensitiveNames
            {
                return !supportsCaseSensitive
            }
            return true
        #else
            return false
        #endif
    }

    private static func isStrictlyContainedOrDirectSymlink(
        _ candidate: URL,
        in directory: URL,
        name: String,
        fm: FileManager
    ) -> Bool {
        guard isValidItemName(name) else { return false }
        if isStrictlyContained(candidate, in: directory) {
            return true
        }
        // A direct symlink child (including a broken symlink) whose target points outside
        // `directory` fails `isStrictlyContained` because canonicalization resolves the target.
        // Verify via `lstat` that the symlink entry itself is a direct child of `directory`.
        var st = stat()
        guard lstat(candidate.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK else {
            return false
        }
        let resolvedDir = canonicalizedPathPreservingMissingTail(directory, fm: fm).path
        let resolvedParent = canonicalizedPathPreservingMissingTail(candidate.deletingLastPathComponent(), fm: fm).path
        return resolvedParent == resolvedDir
    }

    public static func probeExistingEntries(
        in directory: URL,
        forNames targetNames: [String]
    ) async -> LocalConflictProbeResult {
        await probeExistingEntriesInternal(in: directory, forNames: targetNames, onWorkerStart: nil)
    }

    internal static func probeExistingEntriesForTesting(
        in directory: URL,
        forNames targetNames: [String],
        onWorkerStart: (@Sendable () -> Void)? = nil
    ) async -> LocalConflictProbeResult {
        await probeExistingEntriesInternal(in: directory, forNames: targetNames, onWorkerStart: onWorkerStart)
    }

    private static func probeExistingEntriesInternal(
        in directory: URL,
        forNames targetNames: [String],
        onWorkerStart: (@Sendable () -> Void)?
    ) async -> LocalConflictProbeResult {
        guard !targetNames.isEmpty else {
            return LocalConflictProbeResult(existingByName: [:], isCaseInsensitiveVolume: false)
        }
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            onWorkerStart?()
            let fm = FileManager.default
            let caseInsensitive = isCaseInsensitiveVolume(at: directory)
            var map: [String: FileEntry] = [:]
            var seen: Set<String> = []
            seen.reserveCapacity(targetNames.count)
            for name in targetNames {
                guard seen.insert(name).inserted else { continue }
                guard isValidItemName(name) else { continue }
                let candidate = directory.appendingPathComponent(name, isDirectory: false)
                guard isStrictlyContainedOrDirectSymlink(candidate, in: directory, name: name, fm: fm) else {
                    continue
                }
                guard itemExistsAtPath(candidate.path, fm: fm) else { continue }
                map[name] = makeEntry(for: candidate)
            }
            return LocalConflictProbeResult(
                existingByName: map,
                isCaseInsensitiveVolume: caseInsensitive
            )
        }
    }

    public static func itemExists(named name: String, in directory: URL) async -> Bool {
        guard isValidItemName(name) else { return false }
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            let fm = FileManager.default
            let candidate = directory.appendingPathComponent(name, isDirectory: false)
            guard isStrictlyContainedOrDirectSymlink(candidate, in: directory, name: name, fm: fm) else {
                return false
            }
            return itemExistsAtPath(candidate.path, fm: fm)
        }
    }

    public static func detectConflicts(sources: [URL], destination: URL) -> [(source: URL, existing: URL)] {
        let fm = FileManager.default
        let destStd = destination.standardizedFileURL.path.lowercased()
        var out: [(source: URL, existing: URL)] = []
        for src in sources {
            let parentStd = src.deletingLastPathComponent().standardizedFileURL.path.lowercased()
            if parentStd == destStd { continue }
            let candidate = destination.appendingPathComponent(src.lastPathComponent)
            if itemExistsAtPath(candidate.path, fm: fm) {
                out.append((src, candidate))
            }
        }
        return out
    }

    public static func totalByteSize(of urls: [URL]) -> Int64 {
        var sum: Int64 = 0
        for url in urls {
            var st = stat()
            guard lstat(url.path, &st) == 0 else { continue }
            let isSymlink = (st.st_mode & S_IFMT) == S_IFLNK
            let isDir = (st.st_mode & S_IFMT) == S_IFDIR
            if isSymlink || !isDir {
                let sz = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? Int(st.st_size)
                sum += Int64(max(0, sz))
            } else {
                sum += calculateDirectorySize(at: url).bytes
            }
        }
        return sum
    }

    public static func copyFileStreaming(
        from source: URL,
        to destination: URL,
        chunkSize: Int = 256 * 1024,
        isCancelled: @Sendable () -> Bool,
        waitIfPaused: (@Sendable () -> Bool)? = nil,
        onReplacedTarget: (@Sendable ((original: URL, trashed: URL)) -> Void)? = nil,
        onChunk: @Sendable (Int64) -> Void
    ) -> OpResult {
        let fm = FileManager.default
        if isSameFile(source, destination) {
            return .success(())
        }
        let tempURL = atomicTempURL(nextTo: destination)
        var keepTemp = false
        defer {
            if !keepTemp {
                try? fm.removeItem(at: tempURL)
            }
        }
        do {
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let reader = try FileHandle(forReadingFrom: source)
            defer { try? reader.close() }

            guard fm.createFile(atPath: tempURL.path, contents: nil) else {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("fileOp.error.createTempFileFailed", defaultValue: "Unable to create temporary file: %@"),
                            destination.lastPathComponent
                        )
                    )
                )
            }
            let writer = try FileHandle(forWritingTo: tempURL)
            var closedWriter = false
            defer {
                if !closedWriter { try? writer.close() }
            }

            let blockSize = max(16 * 1024, chunkSize)
            while true {
                if let waitIfPaused, !waitIfPaused() {
                    return .failure(FileOpError(message: GotooL10n.text("fileOp.error.taskCancelled", defaultValue: "Task cancelled")))
                }
                if isCancelled() {
                    return .failure(FileOpError(message: GotooL10n.text("fileOp.error.taskCancelled", defaultValue: "Task cancelled")))
                }
                guard let chunk = try reader.read(upToCount: blockSize), !chunk.isEmpty else {
                    break
                }
                try writer.write(contentsOf: chunk)
                onChunk(Int64(chunk.count))
            }
            try writer.synchronize()
            try writer.close()
            closedWriter = true

            // 保留文件权限、时间戳与 Finder 标签
            if let attrs = try? fm.attributesOfItem(atPath: source.path) {
                var preserved: [FileAttributeKey: Any] = [:]
                if let perms = attrs[.posixPermissions] { preserved[.posixPermissions] = perms }
                if let mdate = attrs[.modificationDate] { preserved[.modificationDate] = mdate }
                if let cdate = attrs[.creationDate] { preserved[.creationDate] = cdate }
                if !preserved.isEmpty {
                    try? fm.setAttributes(preserved, ofItemAtPath: tempURL.path)
                }
            }
            if let tags = (try? source.resourceValues(forKeys: [.tagNamesKey]))?.tagNames, !tags.isEmpty {
                try? (tempURL as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
            }

            if let trashedPair = try placeStagedItemReplacingTargetWithTrash(
                stagedURL: tempURL,
                target: destination,
                fm: fm
            ) {
                onReplacedTarget?(trashedPair)
            }
            keepTemp = true
            return .success(())
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    public static func copyItemWithProgress(
        from source: URL,
        to destination: URL,
        isCancelled: @Sendable () -> Bool,
        waitIfPaused: (@Sendable () -> Bool)? = nil,
        skipRules: [TransferSkipRule] = [],
        relativePathPrefix: String = "",
        onItemSkipped: (@Sendable () -> Void)? = nil,
        onReplacedTarget: (@Sendable ((original: URL, trashed: URL)) -> Void)? = nil,
        onBytesCopied: @Sendable (Int64) -> Void
    ) -> OpResult {
        let fm = FileManager.default
        if isSelfOrDescendant(source: source, destination: destination) {
            return .failure(FileOpError(message: GotooL10n.text("fileOp.error.copyIntoSelf", defaultValue: "Cannot copy a folder into itself or a subfolder")))
        }
        if let waitIfPaused, !waitIfPaused() {
            return .failure(FileOpError(message: GotooL10n.text("fileOp.error.taskCancelled", defaultValue: "Task cancelled")))
        }
        let vals = try? source.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        if vals?.isSymbolicLink == true {
            do {
                if isSameFile(source, destination) { return .success(()) }
                if itemExistsAtPath(destination.path, fm: fm) {
                    if let trashedPair = try performTrashBackedOverwrite(at: destination, fm: fm) { tempURL in
                        try fm.copyItem(at: source, to: tempURL)
                    } {
                        onReplacedTarget?(trashedPair)
                    }
                } else {
                    try fm.copyItem(at: source, to: destination)
                }
                return .success(())
            } catch {
                return .failure(FileOpError.from(error))
            }
        }
        if vals?.isDirectory != true {
            return copyFileStreaming(
                from: source,
                to: destination,
                isCancelled: isCancelled,
                waitIfPaused: waitIfPaused,
                onReplacedTarget: onReplacedTarget,
                onChunk: onBytesCopied
            )
        }

        let replacingExistingDest = itemExistsAtPath(destination.path, fm: fm)
        let workingDest = replacingExistingDest ? atomicTempURL(nextTo: destination) : destination
        let cleanupWorkingDest: () -> Void = {
            try? fm.removeItem(at: workingDest)
        }
        do {
            try fm.createDirectory(at: workingDest, withIntermediateDirectories: true)
            let resolvedSource = source.resolvingSymlinksInPath().standardizedFileURL
            let basePath = resolvedSource.path
            let basePrefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
            let enumKeys: [URLResourceKey] =
                skipRules.isEmpty
                ? [.isDirectoryKey, .isSymbolicLinkKey]
                : [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
            guard
                let enumerator = fm.enumerator(
                    at: resolvedSource,
                    includingPropertiesForKeys: enumKeys,
                    options: []
                )
            else {
                if replacingExistingDest {
                    if let trashedPair = try placeStagedItemReplacingTargetWithTrash(
                        stagedURL: workingDest,
                        target: destination,
                        fm: fm
                    ) {
                        onReplacedTarget?(trashedPair)
                    }
                }
                return .success(())
            }
            while let item = enumerator.nextObject() as? URL {
                if let waitIfPaused, !waitIfPaused() {
                    cleanupWorkingDest()
                    return .failure(FileOpError(message: GotooL10n.text("fileOp.error.taskCancelled", defaultValue: "Task cancelled")))
                }
                if isCancelled() {
                    cleanupWorkingDest()
                    return .failure(FileOpError(message: GotooL10n.text("fileOp.error.taskCancelled", defaultValue: "Task cancelled")))
                }
                let itemPath = item.resolvingSymlinksInPath().standardizedFileURL.path
                guard itemPath.hasPrefix(basePrefix) else { continue }
                let rel = String(itemPath.dropFirst(basePrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                guard !rel.isEmpty else { continue }
                let rv = try? item.resourceValues(forKeys: Set(enumKeys))
                if !skipRules.isEmpty {
                    let isDir = rv?.isDirectory == true
                    let fullRel = relativePathPrefix.isEmpty ? rel : "\(relativePathPrefix)/\(rel)"
                    let candidate = TransferSkipCandidate(
                        name: item.lastPathComponent,
                        relativePath: fullRel,
                        isDirectory: isDir,
                        fileSize: isDir ? nil : rv?.fileSize.map { Int64(max(0, $0)) },
                        modificationDate: rv?.contentModificationDate
                    )
                    if TransferSkipRuleEngine.shouldSkip(candidate, rules: skipRules) {
                        if isDir {
                            enumerator.skipDescendants()
                        }
                        onItemSkipped?()
                        continue
                    }
                }
                let target = workingDest.appendingPathComponent(rel)
                if rv?.isSymbolicLink == true {
                    if itemExistsAtPath(target.path, fm: fm) {
                        _ = try performTrashBackedOverwrite(at: target, fm: fm) { tempURL in
                            try fm.copyItem(at: item, to: tempURL)
                        }
                    } else {
                        try fm.copyItem(at: item, to: target)
                    }
                } else if rv?.isDirectory == true {
                    try fm.createDirectory(at: target, withIntermediateDirectories: true)
                } else {
                    if case .failure(let err) = copyFileStreaming(
                        from: item,
                        to: target,
                        isCancelled: isCancelled,
                        waitIfPaused: waitIfPaused,
                        onChunk: onBytesCopied
                    ) {
                        cleanupWorkingDest()
                        return .failure(err)
                    }
                }
            }
            if replacingExistingDest {
                if let trashedPair = try placeStagedItemReplacingTargetWithTrash(
                    stagedURL: workingDest,
                    target: destination,
                    fm: fm
                ) {
                    onReplacedTarget?(trashedPair)
                }
            }
            return .success(())
        } catch {
            cleanupWorkingDest()
            return .failure(FileOpError.from(error))
        }
    }

    public static func isRealDirectory(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    /// 递归合并源文件夹到已存在的目标文件夹，不删除目标中无关的已有文件。
    public static func mergeDirectoryStreaming(
        from source: URL,
        to destination: URL,
        fileConflictPolicy: ConflictPolicy = .keepBoth,
        isCancelled: @Sendable () -> Bool,
        waitIfPaused: (@Sendable () -> Bool)? = nil,
        skipRules: [TransferSkipRule] = [],
        relativePathPrefix: String = "",
        onItemSkipped: (@Sendable () -> Void)? = nil,
        onReplacedTarget: (@Sendable ((original: URL, trashed: URL)) -> Void)? = nil,
        onBytesCopied: @Sendable (Int64) -> Void
    ) -> OpResult {
        let fm = FileManager.default
        if isSelfOrDescendant(source: source, destination: destination) {
            return .failure(
                FileOpError(message: GotooL10n.text("fileOp.error.mergeIntoSelf", defaultValue: "Cannot merge a folder into itself or a subfolder"))
            )
        }
        let effectiveFilePolicy: ConflictPolicy = (fileConflictPolicy == .merge) ? .keepBoth : fileConflictPolicy
        let childKeys: [URLResourceKey] =
            skipRules.isEmpty
            ? [.isDirectoryKey, .isSymbolicLinkKey]
            : [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        do {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            let children = try fm.contentsOfDirectory(
                at: source,
                includingPropertiesForKeys: childKeys,
                options: []
            )
            for child in children {
                if let waitIfPaused, !waitIfPaused() {
                    return .failure(FileOpError(message: GotooL10n.text("fileOp.error.taskCancelled", defaultValue: "Task cancelled")))
                }
                if isCancelled() {
                    return .failure(FileOpError(message: GotooL10n.text("fileOp.error.taskCancelled", defaultValue: "Task cancelled")))
                }
                let name = child.lastPathComponent
                let childRel = relativePathPrefix.isEmpty ? name : "\(relativePathPrefix)/\(name)"
                let candidate = destination.appendingPathComponent(name)
                let childIsDir = isRealDirectory(child)
                if !skipRules.isEmpty {
                    let rv = try? child.resourceValues(forKeys: Set(childKeys))
                    let skipCandidate = TransferSkipCandidate(
                        name: name,
                        relativePath: childRel,
                        isDirectory: childIsDir,
                        fileSize: childIsDir ? nil : rv?.fileSize.map { Int64(max(0, $0)) },
                        modificationDate: rv?.contentModificationDate
                    )
                    if TransferSkipRuleEngine.shouldSkip(skipCandidate, rules: skipRules) {
                        onItemSkipped?()
                        continue
                    }
                }
                let exists = itemExistsAtPath(candidate.path, fm: fm)

                if childIsDir {
                    if exists && isRealDirectory(candidate) {
                        let sub = mergeDirectoryStreaming(
                            from: child,
                            to: candidate,
                            fileConflictPolicy: effectiveFilePolicy,
                            isCancelled: isCancelled,
                            waitIfPaused: waitIfPaused,
                            skipRules: skipRules,
                            relativePathPrefix: childRel,
                            onItemSkipped: onItemSkipped,
                            onReplacedTarget: onReplacedTarget,
                            onBytesCopied: onBytesCopied
                        )
                        if case .failure(let err) = sub { return .failure(err) }
                    } else if !exists {
                        let sub = copyItemWithProgress(
                            from: child,
                            to: candidate,
                            isCancelled: isCancelled,
                            waitIfPaused: waitIfPaused,
                            skipRules: skipRules,
                            relativePathPrefix: childRel,
                            onItemSkipped: onItemSkipped,
                            onReplacedTarget: onReplacedTarget,
                            onBytesCopied: onBytesCopied
                        )
                        if case .failure(let err) = sub { return .failure(err) }
                    } else {
                        switch effectiveFilePolicy {
                        case .skip, .overwriteIfNewer, .overwriteIfDifferentSize, .overwriteIfLarger:
                            continue
                        case .overwrite, .resume:
                            let sub = copyItemWithProgress(
                                from: child,
                                to: candidate,
                                isCancelled: isCancelled,
                                waitIfPaused: waitIfPaused,
                                skipRules: skipRules,
                                relativePathPrefix: childRel,
                                onItemSkipped: onItemSkipped,
                                onReplacedTarget: onReplacedTarget,
                                onBytesCopied: onBytesCopied
                            )
                            if case .failure(let err) = sub { return .failure(err) }
                        case .keepBoth, .merge:
                            let uniqueDir = uniqueTarget(destination, name, fm)
                            let sub = copyItemWithProgress(
                                from: child,
                                to: uniqueDir,
                                isCancelled: isCancelled,
                                waitIfPaused: waitIfPaused,
                                skipRules: skipRules,
                                relativePathPrefix: childRel,
                                onItemSkipped: onItemSkipped,
                                onBytesCopied: onBytesCopied
                            )
                            if case .failure(let err) = sub { return .failure(err) }
                        }
                    }
                } else {
                    let target: URL
                    if exists {
                        guard
                            let resolved = resolveTarget(
                                destination: destination,
                                name: name,
                                policy: effectiveFilePolicy,
                                source: child,
                                fm: fm
                            )
                        else {
                            continue
                        }
                        target = resolved
                    } else {
                        target = candidate
                    }
                    let rv = try? child.resourceValues(forKeys: [.isSymbolicLinkKey])
                    if rv?.isSymbolicLink == true {
                        if itemExistsAtPath(target.path, fm: fm) {
                            if let trashedPair = try performTrashBackedOverwrite(at: target, fm: fm) { tempURL in
                                try fm.copyItem(at: child, to: tempURL)
                            } {
                                onReplacedTarget?(trashedPair)
                            }
                        } else {
                            try fm.copyItem(at: child, to: target)
                        }
                    } else {
                        let fileRes = copyFileStreaming(
                            from: child,
                            to: target,
                            isCancelled: isCancelled,
                            waitIfPaused: waitIfPaused,
                            onReplacedTarget: onReplacedTarget,
                            onChunk: onBytesCopied
                        )
                        if case .failure(let err) = fileRes { return .failure(err) }
                    }
                }
            }
            return .success(())
        } catch {
            return .failure(UserFacingErrorMapper.fileOpError(from: error))
        }
    }

    /// Post-order cleanup for `.move` operations when skip rules kept one or more items in the source tree.
    /// Deletes only non-skipped files and removes directories only when empty, guaranteeing skipped items are never lost.
    @discardableResult
    public static func removeNonSkippedItems(
        in directory: URL,
        skipRules: [TransferSkipRule],
        relativePathPrefix: String = ""
    ) throws -> Bool {
        let fm = FileManager.default
        let children = try fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
            options: []
        )
        var keptAny = false
        for child in children {
            let name = child.lastPathComponent
            let childRel = relativePathPrefix.isEmpty ? name : "\(relativePathPrefix)/\(name)"
            let childIsDir = isRealDirectory(child)
            let rv = try? child.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let candidate = TransferSkipCandidate(
                name: name,
                relativePath: childRel,
                isDirectory: childIsDir,
                fileSize: childIsDir ? nil : rv?.fileSize.map { Int64(max(0, $0)) },
                modificationDate: rv?.contentModificationDate
            )
            if TransferSkipRuleEngine.shouldSkip(candidate, rules: skipRules) {
                keptAny = true
                continue
            }
            if childIsDir {
                let removedSubdir = try removeNonSkippedItems(
                    in: child,
                    skipRules: skipRules,
                    relativePathPrefix: childRel
                )
                if !removedSubdir {
                    keptAny = true
                }
            } else {
                try fm.removeItem(at: child)
            }
        }
        if !keptAny {
            try fm.removeItem(at: directory)
            return true
        }
        return false
    }

    // MARK: - Finder 备注 (xattr) 与 POSIX 权限

    private static let finderCommentAttr = "com.apple.metadata:kMDItemFinderComment"

    public static func readFinderComment(for url: URL) -> String {
        guard let data = POSIXExtendedAttributes.read(named: finderCommentAttr, atPath: url.path),
            !data.isEmpty,
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
            let str = plist as? String
        else {
            return ""
        }
        return str
    }

    public static func writeFinderComment(_ comment: String, for url: URL) -> OpResult {
        let trimmed = comment.trimmingCharacters(in: .newlines)
        if trimmed.isEmpty {
            _ = POSIXExtendedAttributes.remove(named: finderCommentAttr, atPath: url.path)
            FolderNoteBadgeCache.shared.invalidate(url: url)
            return .success(())
        }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: trimmed, format: .binary, options: 0)
            if case .failure(let error) = POSIXExtendedAttributes.write(data, named: finderCommentAttr, atPath: url.path) {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("fileOp.error.saveFinderCommentFailed", defaultValue: "Failed to save Finder comment (errno %d)"),
                            error.code
                        )
                    )
                )
            }
            FolderNoteBadgeCache.shared.invalidate(url: url)
            return .success(())
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    public static func writeFinderComment(_ comment: String, for urls: [URL]) -> OpResult {
        var failures: [String] = []
        for url in urls where url.isFileURL && !ArchiveLocationURL.isArchiveURL(url) {
            if case .failure(let err) = writeFinderComment(comment, for: url) {
                failures.append(formatItemFailure(name: url.lastPathComponent, reason: err.message))
            }
        }
        return failures.isEmpty ? .success(()) : .failure(FileOpError(message: failures.joined(separator: "\n")))
    }

    public static let folderNoteAttr = "com.gotoo.folderNote.v1"

    private struct FolderNoteMetadata: Codable, Sendable {
        var color: TabTintColor?
        var checklist: [FolderNoteChecklistItem]?
        var isChecklistFallbackComment: Bool?
    }

    public static func readFolderNote(for url: URL) -> FolderNote? {
        guard url.isFileURL, !ArchiveLocationURL.isArchiveURL(url) else { return nil }
        let comment = readFinderComment(for: url)
        let metadata = readFolderNoteMetadata(for: url)
        let checklist = (metadata?.checklist ?? []).filter { !$0.isEmpty }

        let resolvedText: String
        if metadata?.isChecklistFallbackComment == true && !checklist.isEmpty {
            let expectedFallback = FolderNote(text: "", color: metadata?.color, checklist: checklist)
                .finderCommentFallbackText
                .trimmingCharacters(in: .newlines)
            if comment.trimmingCharacters(in: .newlines) == expectedFallback {
                resolvedText = ""
            } else {
                resolvedText = comment
            }
        } else {
            resolvedText = comment
        }

        let note = FolderNote(text: resolvedText, color: metadata?.color, checklist: checklist)
        return note.isEmpty ? nil : note
    }

    @discardableResult
    public static func writeFolderNote(_ note: FolderNote?, for url: URL) -> OpResult {
        guard url.isFileURL, !ArchiveLocationURL.isArchiveURL(url) else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text("fileOp.error.localFileOnly", defaultValue: "Operation is only supported for local files")
                )
            )
        }
        guard let note, !note.isEmpty else {
            let res = writeFinderComment("", for: url)
            _ = POSIXExtendedAttributes.remove(named: folderNoteAttr, atPath: url.path)
            if case .success = res {
                FolderNoteBadgeCache.shared.setCachedState(.none, for: url)
            } else {
                FolderNoteBadgeCache.shared.invalidate(url: url)
            }
            return res
        }

        let cleanedChecklist = note.nonEmptyChecklist
        let hasPlainText = !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let commentToWrite = hasPlainText ? note.text : note.finderCommentFallbackText

        switch writeFinderComment(commentToWrite, for: url) {
        case .failure(let err):
            return .failure(err)
        case .success:
            if note.color != nil || !cleanedChecklist.isEmpty {
                do {
                    let payload = FolderNoteMetadata(
                        color: note.color,
                        checklist: cleanedChecklist.isEmpty ? nil : cleanedChecklist,
                        isChecklistFallbackComment: (!hasPlainText && !cleanedChecklist.isEmpty) ? true : nil
                    )
                    let data = try JSONEncoder().encode(payload)
                    if case .failure(let error) = POSIXExtendedAttributes.write(data, named: folderNoteAttr, atPath: url.path) {
                        return .failure(
                            FileOpError(
                                message: String(
                                    format: GotooL10n.text(
                                        "fileOp.error.saveFolderNoteFailed",
                                        defaultValue: "Failed to save folder note metadata (errno %d)"
                                    ),
                                    error.code
                                )
                            )
                        )
                    }
                } catch {
                    return .failure(FileOpError.from(error))
                }
            } else {
                _ = POSIXExtendedAttributes.remove(named: folderNoteAttr, atPath: url.path)
            }
            FolderNoteBadgeCache.shared.setCachedState(FolderNoteBadgeState(hasNote: true, color: note.color), for: url)
            return .success(())
        }
    }

    private static func readFolderNoteMetadata(for url: URL) -> FolderNoteMetadata? {
        guard let data = POSIXExtendedAttributes.read(named: folderNoteAttr, atPath: url.path),
            !data.isEmpty,
            let metadata = try? JSONDecoder().decode(FolderNoteMetadata.self, from: data)
        else {
            return nil
        }
        return metadata
    }

    /// Lightweight disk probe used by `FolderNoteBadgeCache` to check xattr presence without full deserialization on unannotated folders.
    fileprivate static func probeFolderNoteBadgeState(for url: URL) -> FolderNoteBadgeState {
        guard url.isFileURL, !ArchiveLocationURL.isArchiveURL(url) else { return .none }
        let path = url.standardizedFileURL.path
        guard !isSymbolicLinkPath(path) else { return .none }

        let metaSize = POSIXExtendedAttributes.size(named: folderNoteAttr, atPath: path)
        if metaSize > 0, let metadata = readFolderNoteMetadata(for: url) {
            if metadata.checklist?.contains(where: { !$0.isEmpty }) == true {
                return FolderNoteBadgeState(hasNote: true, color: metadata.color)
            }
            let commentSize = POSIXExtendedAttributes.size(named: finderCommentAttr, atPath: path)
            if commentSize > 0, !readFinderComment(for: url).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return FolderNoteBadgeState(hasNote: true, color: metadata.color)
            }
            return .none
        }

        let commentSize = POSIXExtendedAttributes.size(named: finderCommentAttr, atPath: path)
        if commentSize > 0, !readFinderComment(for: url).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return FolderNoteBadgeState(hasNote: true, color: nil)
        }
        return .none
    }

    private static func isSymbolicLinkPath(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    public static func setHiddenExtension(_ hidden: Bool, for url: URL) -> OpResult {
        guard url.isFileURL else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text("fileOp.error.localFileOnly", defaultValue: "Operation is only supported for local files")
                )
            )
        }
        do {
            var mutableURL = url
            var values = URLResourceValues()
            values.hasHiddenExtension = hidden
            try mutableURL.setResourceValues(values)
            return .success(())
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    public static func setHiddenExtension(_ hidden: Bool, for urls: [URL]) -> OpResult {
        var failures: [String] = []
        for url in urls where url.isFileURL && !ArchiveLocationURL.isArchiveURL(url) {
            if case .failure(let err) = setHiddenExtension(hidden, for: url) {
                failures.append(formatItemFailure(name: url.lastPathComponent, reason: err.message))
            }
        }
        return failures.isEmpty ? .success(()) : .failure(FileOpError(message: failures.joined(separator: "\n")))
    }

    public static func readPOSIXPermissions(for url: URL) -> Int? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.posixPermissions] as? NSNumber)?.intValue
    }

    public static func setPOSIXPermissions(_ mode: Int, for url: URL, recursive: Bool = false) -> OpResult {
        let maskedMode = mode & 0o777
        if !recursive {
            do {
                try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: maskedMode)], ofItemAtPath: url.path)
                return .success(())
            } catch {
                return .failure(FileOpError.from(error))
            }
        }

        guard url.isFileURL else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text("fileOp.error.localFileOnly", defaultValue: "Operation is only supported for local files")
                )
            )
        }
        if isSymbolicLinkPath(url.path) {
            return .success(())
        }

        let fm = FileManager.default
        var updatedCount = 0
        var failures: [String] = []

        do {
            try fm.setAttributes([.posixPermissions: NSNumber(value: maskedMode)], ofItemAtPath: url.path)
            updatedCount += 1
        } catch {
            failures.append("\(url.lastPathComponent): \(UserFacingErrorMapper.map(error).message)")
        }

        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: [.isSymbolicLinkKey],
                options: [],
                errorHandler: { failedURL, error in
                    failures.append("\(failedURL.lastPathComponent): \(UserFacingErrorMapper.map(error).message)")
                    return true
                }
            )
            while let itemURL = enumerator?.nextObject() as? URL {
                if isSymbolicLinkPath(itemURL.path) {
                    continue
                }
                do {
                    try fm.setAttributes([.posixPermissions: NSNumber(value: maskedMode)], ofItemAtPath: itemURL.path)
                    updatedCount += 1
                } catch {
                    failures.append("\(itemURL.lastPathComponent): \(UserFacingErrorMapper.map(error).message)")
                }
            }
        }

        if failures.isEmpty {
            return .success(())
        }
        return .failure(
            FileOpError(
                message: String(
                    format: GotooL10n.text("fileOp.error.partialPermissionsFailed", defaultValue: "Updated %d items, %d failed: %@"),
                    updatedCount,
                    failures.count,
                    failures.first ?? ""
                )
            )
        )
    }

    public static func setPOSIXPermissions(_ mode: Int, for urls: [URL], recursive: Bool = false) -> OpResult {
        var failures: [String] = []
        for url in urls where url.isFileURL && !ArchiveLocationURL.isArchiveURL(url) {
            if case .failure(let err) = setPOSIXPermissions(mode, for: url, recursive: recursive) {
                failures.append(formatItemFailure(name: url.lastPathComponent, reason: err.message))
            }
        }
        return failures.isEmpty ? .success(()) : .failure(FileOpError(message: failures.joined(separator: "\n")))
    }

    public static func formatPOSIXPermissions(_ mode: Int) -> String {
        let m = mode & 0o777
        func triad(_ shift: Int) -> String {
            let bits = (m >> shift) & 0b111
            return ((bits & 4) != 0 ? "r" : "-")
                + ((bits & 2) != 0 ? "w" : "-")
                + ((bits & 1) != 0 ? "x" : "-")
        }
        return "\(triad(6))\(triad(3))\(triad(0)) (\(String(format: "%03o", m)))"
    }

    public static func parsePOSIXPermissionString(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = Array(trimmed)
        let permSlice: ArraySlice<Character>
        if chars.count >= 10, "-dlbcps".contains(chars[0]) {
            permSlice = chars[1..<10]
        } else if chars.count == 9 {
            permSlice = chars[0..<9]
        } else {
            return nil
        }

        let p = Array(permSlice)
        var mode = 0

        switch p[0] {
        case "r": mode |= 0o400
        case "-": break
        default: return nil
        }
        switch p[1] {
        case "w": mode |= 0o200
        case "-": break
        default: return nil
        }
        switch p[2] {
        case "x": mode |= 0o100
        case "s": mode |= 0o4100
        case "S": mode |= 0o4000
        case "-": break
        default: return nil
        }

        switch p[3] {
        case "r": mode |= 0o040
        case "-": break
        default: return nil
        }
        switch p[4] {
        case "w": mode |= 0o020
        case "-": break
        default: return nil
        }
        switch p[5] {
        case "x": mode |= 0o010
        case "s": mode |= 0o2010
        case "S": mode |= 0o2000
        case "-": break
        default: return nil
        }

        switch p[6] {
        case "r": mode |= 0o004
        case "-": break
        default: return nil
        }
        switch p[7] {
        case "w": mode |= 0o002
        case "-": break
        default: return nil
        }
        switch p[8] {
        case "x": mode |= 0o001
        case "t": mode |= 0o1001
        case "T": mode |= 0o1000
        case "-": break
        default: return nil
        }

        return mode
    }

    public static func parseOctalPermissionString(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...4).contains(trimmed.count),
            trimmed.allSatisfy({ $0 >= "0" && $0 <= "7" }),
            let value = Int(trimmed, radix: 8),
            (0...0o7777).contains(value)
        else {
            return nil
        }
        return value
    }

    // MARK: - 文本 / 代码片段预览与终端发现

    private static let previewableTextExtensions: Set<String> = [
        "txt", "md", "markdown", "swift", "json", "yaml", "yml", "toml", "xml",
        "html", "htm", "css", "scss", "js", "mjs", "ts", "tsx", "jsx", "py",
        "rb", "go", "rs", "c", "h", "cpp", "hpp", "m", "mm", "sh", "zsh", "bash",
        "sql", "csv", "log", "ini", "conf", "cfg", "env", "plist", "strings",
        "pbxproj", "resolved", "gitignore", "gitattributes", "dockerfile",
    ]

    private static let previewableSpecialNames: Set<String> = [
        "readme", "license", "makefile", "dockerfile", "gemfile", "podfile", "package", "todo",
    ]

    public static func isLikelyTextPreview(for url: URL) -> Bool {
        let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if vals?.isDirectory == true {
            return false
        }
        let ext = url.pathExtension.lowercased()
        let nameLower = url.lastPathComponent.lowercased()
        if previewableTextExtensions.contains(ext) || previewableSpecialNames.contains(nameLower) {
            return true
        }
        let size = vals?.fileSize ?? 0
        return ext.isEmpty && size > 0 && size <= 128 * 1024
    }

    public static func readTextSnippet(
        for url: URL,
        maxBytes: Int = 16 * 1024,
        maxLines: Int = 80
    ) -> (text: String, lineCount: Int, truncated: Bool)? {
        guard isLikelyTextPreview(for: url) else {
            return nil
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes + 1) else {
            return nil
        }
        guard !data.isEmpty, !data.contains(0) else { return nil }

        let byteTruncated = data.count > maxBytes
        let clippedData = byteTruncated ? data.prefix(maxBytes) : data
        var rawText: String?
        for drop in 0..<min(4, clippedData.count) {
            let sub = drop == 0 ? Data(clippedData) : Data(clippedData.dropLast(drop))
            if let s = String(data: sub, encoding: .utf8) {
                rawText = s
                break
            }
        }
        if rawText == nil {
            rawText = String(data: clippedData, encoding: .isoLatin1)
        }
        guard let rawText else { return nil }

        let allLines = rawText.components(separatedBy: .newlines)
        let lineTruncated = allLines.count > maxLines
        let visibleLines = lineTruncated ? Array(allLines.prefix(maxLines)) : allLines
        return (visibleLines.joined(separator: "\n"), visibleLines.count, byteTruncated || lineTruncated)
    }

    public static func installedTerminalApps() -> [(name: String, path: String)] {
        TerminalService.installedTerminalApps()
    }

    public static func calculateDirectorySize(
        at url: URL,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> (bytes: Int64, itemCount: Int) {
        if isCancelled?() == true { return (0, 0) }
        let fm = FileManager.default
        guard
            let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
                options: []
            )
        else {
            return (0, 0)
        }
        var total: Int64 = 0
        var count = 0
        while let item = enumerator.nextObject() as? URL {
            if isCancelled?() == true {
                return (total, count)
            }
            count += 1
            if let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                values.isRegularFile == true
            {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return (total, count)
    }

    public static func computeHashes(
        for url: URL,
        algorithms: Set<ChecksumAlgorithm> = Set(ChecksumAlgorithm.allCases),
        isCancelled: @Sendable () -> Bool = { false },
        onProgress: (@Sendable (_ bytesRead: Int64, _ totalBytes: Int64) -> Void)? = nil
    ) -> Result<FileHashResult, FileOpError> {
        if isCancelled() || Task.isCancelled {
            return .failure(
                FileOpError(
                    message: GotooL10n.text("fileOp.error.cancelled", defaultValue: "Operation cancelled")
                ))
        }
        do {
            let expectedTotalBytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }

            var md5: Insecure.MD5? = algorithms.contains(.md5) ? Insecure.MD5() : nil
            var sha1: Insecure.SHA1? = algorithms.contains(.sha1) ? Insecure.SHA1() : nil
            var sha256: SHA256? = algorithms.contains(.sha256) ? SHA256() : nil
            var sha384: SHA384? = algorithms.contains(.sha384) ? SHA384() : nil
            var sha512: SHA512? = algorithms.contains(.sha512) ? SHA512() : nil
            let computeCRC32 = algorithms.contains(.crc32)
            var crc: UInt32 = 0xFFFF_FFFF
            var totalBytes: Int64 = 0

            while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
                if isCancelled() || Task.isCancelled {
                    return .failure(
                        FileOpError(
                            message: GotooL10n.text("fileOp.error.cancelled", defaultValue: "Operation cancelled")
                        ))
                }
                totalBytes += Int64(chunk.count)
                md5?.update(data: chunk)
                sha1?.update(data: chunk)
                sha256?.update(data: chunk)
                sha384?.update(data: chunk)
                sha512?.update(data: chunk)
                if computeCRC32 {
                    crc = updateCRC32(crc, data: chunk)
                }
                onProgress?(totalBytes, max(expectedTotalBytes, totalBytes))
            }
            if isCancelled() || Task.isCancelled {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text("fileOp.error.cancelled", defaultValue: "Operation cancelled")
                    ))
            }
            let crc32String = computeCRC32 ? String(format: "%08x", crc ^ 0xFFFF_FFFF) : ""

            return .success(
                FileHashResult(
                    fileName: url.lastPathComponent,
                    byteCount: totalBytes,
                    md5: md5?.finalize().hexString ?? "",
                    sha1: sha1?.finalize().hexString ?? "",
                    sha256: sha256?.finalize().hexString ?? "",
                    sha384: sha384?.finalize().hexString ?? "",
                    sha512: sha512?.finalize().hexString ?? "",
                    crc32: crc32String
                ))
        } catch {
            return .failure(FileOpError.from(error))
        }
    }

    /// Recursively enumerates regular local files from a mixed selection of files and folders,
    /// skipping symbolic link loops and cloud-only placeholders, and honoring cancellation.
    public static func enumerateHashableFiles(
        from urls: [URL],
        isCancelled: @Sendable () -> Bool = { false }
    ) -> BatchHashEnumerationResult {
        let localURLs = urls.filter(\.isFileURL).map(\.standardizedFileURL)
        guard !localURLs.isEmpty else {
            return BatchHashEnumerationResult(
                rootURL: URL(fileURLWithPath: "/"),
                targets: [],
                errors: [],
                wasCancelled: isCancelled() || Task.isCancelled
            )
        }

        let fm = FileManager.default
        let rootURL = commonHashRootDirectory(for: localURLs)
        var visitedDirectories: Set<String> = []
        var seenFilePaths: Set<String> = []
        var targets: [BatchHashTarget] = []
        var errors: [BatchHashEnumerationError] = []

        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .ubiquitousItemDownloadingStatusKey,
        ]

        func relativePath(for url: URL) -> String {
            let rootPath = rootURL.standardizedFileURL.path
            let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            let fullPath = url.standardizedFileURL.path
            if fullPath.hasPrefix(prefix) {
                let rel = String(fullPath.dropFirst(prefix.count))
                return rel.isEmpty ? url.lastPathComponent : rel
            }
            return url.lastPathComponent
        }

        func recordRegularFile(_ url: URL, values: URLResourceValues) {
            let standardizedPath = url.standardizedFileURL.path
            guard seenFilePaths.insert(standardizedPath).inserted else { return }

            if values.ubiquitousItemDownloadingStatus == .notDownloaded {
                errors.append(
                    BatchHashEnumerationError(
                        url: url,
                        relativePath: relativePath(for: url),
                        error: FileOpError(
                            message: GotooL10n.text(
                                "fileTools.hash.error.cloudPlaceholder",
                                defaultValue: "Skipped cloud-only placeholder (not downloaded locally)"
                            )
                        )
                    )
                )
                return
            }

            let size = Int64(values.fileSize ?? 0)
            targets.append(
                BatchHashTarget(
                    url: url,
                    relativePath: relativePath(for: url),
                    rootURL: rootURL,
                    byteCount: max(0, size)
                )
            )
        }

        var directoryStack: [URL] = []

        for inputURL in localURLs {
            if isCancelled() || Task.isCancelled {
                return BatchHashEnumerationResult(rootURL: rootURL, targets: targets, errors: errors, wasCancelled: true)
            }

            guard let values = try? inputURL.resourceValues(forKeys: Set(keys)) else {
                errors.append(
                    BatchHashEnumerationError(
                        url: inputURL,
                        relativePath: relativePath(for: inputURL),
                        error: FileOpError(
                            message: GotooL10n.text(
                                "fileTools.hash.error.unreadableItem",
                                defaultValue: "Unable to read file metadata"
                            )
                        )
                    )
                )
                continue
            }

            let isSymlink = values.isSymbolicLink == true
            if isSymlink {
                let resolved = inputURL.resolvingSymlinksInPath().standardizedFileURL
                guard let resolvedValues = try? resolved.resourceValues(forKeys: Set(keys)) else {
                    errors.append(
                        BatchHashEnumerationError(
                            url: inputURL,
                            relativePath: relativePath(for: inputURL),
                            error: FileOpError(
                                message: GotooL10n.text(
                                    "fileTools.hash.error.brokenSymlink",
                                    defaultValue: "Broken symbolic link"
                                )
                            )
                        )
                    )
                    continue
                }
                if resolvedValues.isDirectory == true {
                    if visitedDirectories.insert(resolved.path).inserted {
                        directoryStack.append(inputURL)
                    }
                } else if resolvedValues.isRegularFile == true {
                    recordRegularFile(inputURL, values: resolvedValues)
                }
            } else if values.isDirectory == true {
                let canonical = inputURL.resolvingSymlinksInPath().standardizedFileURL.path
                if visitedDirectories.insert(canonical).inserted {
                    directoryStack.append(inputURL)
                }
            } else if values.isRegularFile == true {
                recordRegularFile(inputURL, values: values)
            }
        }

        while let currentDir = directoryStack.popLast() {
            if isCancelled() || Task.isCancelled {
                return BatchHashEnumerationResult(rootURL: rootURL, targets: targets, errors: errors, wasCancelled: true)
            }

            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(
                    at: currentDir,
                    includingPropertiesForKeys: keys,
                    options: []
                )
            } catch {
                errors.append(
                    BatchHashEnumerationError(
                        url: currentDir,
                        relativePath: relativePath(for: currentDir),
                        error: FileOpError.from(error)
                    )
                )
                continue
            }

            let sortedChildren = children.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            var subdirs: [URL] = []

            for child in sortedChildren {
                if isCancelled() || Task.isCancelled {
                    return BatchHashEnumerationResult(rootURL: rootURL, targets: targets, errors: errors, wasCancelled: true)
                }
                guard let values = try? child.resourceValues(forKeys: Set(keys)) else {
                    errors.append(
                        BatchHashEnumerationError(
                            url: child,
                            relativePath: relativePath(for: child),
                            error: FileOpError(
                                message: GotooL10n.text(
                                    "fileTools.hash.error.unreadableItem",
                                    defaultValue: "Unable to read file metadata"
                                )
                            )
                        )
                    )
                    continue
                }

                if values.isSymbolicLink == true {
                    let resolved = child.resolvingSymlinksInPath().standardizedFileURL
                    guard let resolvedValues = try? resolved.resourceValues(forKeys: Set(keys)) else {
                        errors.append(
                            BatchHashEnumerationError(
                                url: child,
                                relativePath: relativePath(for: child),
                                error: FileOpError(
                                    message: GotooL10n.text(
                                        "fileTools.hash.error.brokenSymlink",
                                        defaultValue: "Broken symbolic link"
                                    )
                                )
                            )
                        )
                        continue
                    }
                    if resolvedValues.isDirectory == true {
                        if visitedDirectories.insert(resolved.path).inserted {
                            subdirs.append(child)
                        }
                    } else if resolvedValues.isRegularFile == true {
                        recordRegularFile(child, values: resolvedValues)
                    }
                } else if values.isDirectory == true {
                    let canonical = child.resolvingSymlinksInPath().standardizedFileURL.path
                    if visitedDirectories.insert(canonical).inserted {
                        subdirs.append(child)
                    }
                } else if values.isRegularFile == true {
                    recordRegularFile(child, values: values)
                }
            }

            for dir in subdirs.reversed() {
                directoryStack.append(dir)
            }
        }

        targets.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        return BatchHashEnumerationResult(
            rootURL: rootURL,
            targets: targets,
            errors: errors,
            wasCancelled: false
        )
    }

    /// Default bounded worker count for parallel local batch hashing.
    public static var defaultBatchHashConcurrency: Int {
        min(max(2, ProcessInfo.processInfo.activeProcessorCount), 4)
    }

    private struct BatchHashProgressState: Sendable {
        var completedFiles: Int = 0
        var finalizedBytes: Int64 = 0
        var inFlightBytesByIndex: [Int: Int64] = [:]
        var highWaterBytes: Int64 = 0
    }

    /// Streams hashes in 256 KB chunks across a batch of regular files, reporting per-file and
    /// byte-level progress, preserving per-file errors without aborting the batch, and stopping
    /// promptly when cancelled.
    public static func computeBatchHashes(
        for targets: [BatchHashTarget],
        algorithms: Set<ChecksumAlgorithm> = Set(ChecksumAlgorithm.allCases),
        isCancelled: @Sendable () -> Bool = { false },
        onProgress: (@Sendable (BatchHashProgress) -> Void)? = nil,
        onItemCompleted: (@Sendable (_ index: Int, _ item: BatchHashItemResult) -> Void)? = nil
    ) -> [BatchHashItemResult] {
        guard !targets.isEmpty else { return [] }
        let totalFiles = targets.count
        let expectedTotalBytes = targets.reduce(Int64(0)) { $0 + max(0, $1.byteCount) }
        var completedBytesBeforeCurrent: Int64 = 0
        var results: [BatchHashItemResult] = []
        results.reserveCapacity(totalFiles)

        for (index, target) in targets.enumerated() {
            if isCancelled() || Task.isCancelled {
                break
            }

            let baseBytes = completedBytesBeforeCurrent
            let relPath = target.relativePath
            onProgress?(
                BatchHashProgress(
                    completedFiles: index,
                    totalFiles: totalFiles,
                    completedBytes: baseBytes,
                    totalBytes: max(expectedTotalBytes, baseBytes),
                    currentRelativePath: relPath
                )
            )

            let fileResult = computeHashes(
                for: target.url,
                algorithms: algorithms,
                isCancelled: isCancelled,
                onProgress: { fileBytesRead, _ in
                    let currentTotal = baseBytes + fileBytesRead
                    onProgress?(
                        BatchHashProgress(
                            completedFiles: index,
                            totalFiles: totalFiles,
                            completedBytes: currentTotal,
                            totalBytes: max(expectedTotalBytes, currentTotal),
                            currentRelativePath: relPath
                        )
                    )
                }
            )

            if isCancelled() || Task.isCancelled {
                break
            }

            switch fileResult {
            case .success(let hash):
                completedBytesBeforeCurrent += max(target.byteCount, hash.byteCount)
            case .failure:
                completedBytesBeforeCurrent += max(0, target.byteCount)
            }

            let item = BatchHashItemResult(target: target, result: fileResult)
            results.append(item)
            onItemCompleted?(index, item)

            onProgress?(
                BatchHashProgress(
                    completedFiles: index + 1,
                    totalFiles: totalFiles,
                    completedBytes: completedBytesBeforeCurrent,
                    totalBytes: max(expectedTotalBytes, completedBytesBeforeCurrent),
                    currentRelativePath: relPath
                )
            )
        }

        return results
    }

    /// Streams hashes in 256 KB chunks across a batch of regular files using bounded concurrent
    /// workers on `BlockingIOExecutor`, preserving deterministic input order, per-file error
    /// resilience, monotonic progress aggregation, and prompt cancellation across all workers.
    public static func computeBatchHashesAsync(
        for targets: [BatchHashTarget],
        algorithms: Set<ChecksumAlgorithm> = Set(ChecksumAlgorithm.allCases),
        maxConcurrency: Int? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: (@Sendable (BatchHashProgress) -> Void)? = nil,
        onItemCompleted: (@Sendable (_ index: Int, _ item: BatchHashItemResult) -> Void)? = nil
    ) async -> [BatchHashItemResult] {
        guard !targets.isEmpty else { return [] }
        if isCancelled() || Task.isCancelled {
            return []
        }

        let totalFiles = targets.count
        let expectedTotalBytes = targets.reduce(Int64(0)) { $0 + max(0, $1.byteCount) }
        let workerLimit = max(1, min(maxConcurrency ?? defaultBatchHashConcurrency, totalFiles))
        let progressLock = OSAllocatedUnfairLock(initialState: BatchHashProgressState())
        let taskCancelled = OSAllocatedUnfairLock(initialState: false)
        let combinedIsCancelled: @Sendable () -> Bool = {
            isCancelled() || taskCancelled.withLock { $0 }
        }

        return await withTaskCancellationHandler {
            var orderedResults = [BatchHashItemResult?](repeating: nil, count: totalFiles)

            await withTaskGroup(of: (Int, BatchHashItemResult)?.self) { group in
                func enqueue(index: Int, target: BatchHashTarget) {
                    group.addTask {
                        if combinedIsCancelled() || Task.isCancelled {
                            return nil
                        }
                        return await BlockingIOExecutor.run(qos: .userInitiated) {
                            if combinedIsCancelled() {
                                return nil
                            }
                            let relPath = target.relativePath
                            if let onProgress {
                                progressLock.withLock { state in
                                    let rawBytes = state.finalizedBytes + state.inFlightBytesByIndex.values.reduce(0, +)
                                    let completedBytes = max(state.highWaterBytes, rawBytes)
                                    state.highWaterBytes = completedBytes
                                    onProgress(
                                        BatchHashProgress(
                                            completedFiles: state.completedFiles,
                                            totalFiles: totalFiles,
                                            completedBytes: completedBytes,
                                            totalBytes: max(expectedTotalBytes, completedBytes),
                                            currentRelativePath: relPath
                                        )
                                    )
                                }
                            }

                            let fileResult = computeHashes(
                                for: target.url,
                                algorithms: algorithms,
                                isCancelled: combinedIsCancelled,
                                onProgress: { fileBytesRead, _ in
                                    guard let onProgress else { return }
                                    progressLock.withLock { state in
                                        let previous = state.inFlightBytesByIndex[index] ?? 0
                                        state.inFlightBytesByIndex[index] = max(previous, fileBytesRead)
                                        let rawBytes = state.finalizedBytes + state.inFlightBytesByIndex.values.reduce(0, +)
                                        let completedBytes = max(state.highWaterBytes, rawBytes)
                                        state.highWaterBytes = completedBytes
                                        onProgress(
                                            BatchHashProgress(
                                                completedFiles: state.completedFiles,
                                                totalFiles: totalFiles,
                                                completedBytes: completedBytes,
                                                totalBytes: max(expectedTotalBytes, completedBytes),
                                                currentRelativePath: relPath
                                            )
                                        )
                                    }
                                }
                            )

                            if combinedIsCancelled() {
                                progressLock.withLock { state in
                                    state.inFlightBytesByIndex.removeValue(forKey: index)
                                }
                                return nil
                            }

                            let completedFileBytes: Int64
                            switch fileResult {
                            case .success(let hash):
                                completedFileBytes = max(target.byteCount, hash.byteCount)
                            case .failure:
                                completedFileBytes = max(0, target.byteCount)
                            }

                            let item = BatchHashItemResult(target: target, result: fileResult)
                            onItemCompleted?(index, item)
                            progressLock.withLock { state in
                                state.inFlightBytesByIndex.removeValue(forKey: index)
                                state.finalizedBytes += completedFileBytes
                                state.completedFiles += 1
                                let rawBytes = state.finalizedBytes + state.inFlightBytesByIndex.values.reduce(0, +)
                                let completedBytes = max(state.highWaterBytes, rawBytes)
                                state.highWaterBytes = completedBytes
                                onProgress?(
                                    BatchHashProgress(
                                        completedFiles: state.completedFiles,
                                        totalFiles: totalFiles,
                                        completedBytes: completedBytes,
                                        totalBytes: max(expectedTotalBytes, completedBytes),
                                        currentRelativePath: relPath
                                    )
                                )
                            }
                            return (index, item)
                        }
                    }
                }

                var nextIndex = 0
                while nextIndex < workerLimit {
                    enqueue(index: nextIndex, target: targets[nextIndex])
                    nextIndex += 1
                }

                for await completed in group {
                    if let (index, item) = completed {
                        orderedResults[index] = item
                    }
                    if combinedIsCancelled() || Task.isCancelled {
                        group.cancelAll()
                        continue
                    }
                    if nextIndex < totalFiles {
                        enqueue(index: nextIndex, target: targets[nextIndex])
                        nextIndex += 1
                    }
                }
            }

            return orderedResults.compactMap { $0 }
        } onCancel: {
            taskCancelled.withLock { $0 = true }
        }
    }

    private static func commonHashRootDirectory(for urls: [URL]) -> URL {
        if urls.count == 1, let only = urls.first {
            let isDir = (try? only.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            return isDir ? only : only.deletingLastPathComponent()
        }

        let parentComponents = urls.map { url -> [String] in
            url.deletingLastPathComponent().standardizedFileURL.pathComponents
        }
        guard var common = parentComponents.first else {
            return URL(fileURLWithPath: "/")
        }
        for components in parentComponents.dropFirst() {
            var matched: [String] = []
            for (lhs, rhs) in zip(common, components) {
                if lhs == rhs {
                    matched.append(lhs)
                } else {
                    break
                }
            }
            common = matched
            if common.isEmpty { break }
        }

        guard !common.isEmpty else { return URL(fileURLWithPath: "/") }
        return NSURL.fileURL(withPathComponents: common) ?? URL(fileURLWithPath: "/")
    }

    public static let crc32Table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    public static func updateCRC32(_ initial: UInt32, data: Data) -> UInt32 {
        data.withUnsafeBytes { rawBuffer in
            updateCRC32(initial, bytes: rawBuffer)
        }
    }

    public static func updateCRC32(_ initial: UInt32, bytes: UnsafeRawBufferPointer) -> UInt32 {
        guard !bytes.isEmpty, let baseAddress = bytes.baseAddress else {
            return initial
        }
        var running = uLong(initial ^ 0xFFFF_FFFF)
        let maxChunk = Int(uInt.max)
        var offset = 0
        let totalCount = bytes.count
        let bytePointer = baseAddress.assumingMemoryBound(to: Bytef.self)
        while offset < totalCount {
            let chunkLength = min(totalCount - offset, maxChunk)
            running = zlib.crc32(running, bytePointer.advanced(by: offset), uInt(chunkLength))
            offset += chunkLength
        }
        return UInt32(truncatingIfNeeded: running) ^ 0xFFFF_FFFF
    }

    public enum FinderTagSelectionState: Equatable, Sendable {
        case off
        case mixed
        case on
    }

    public enum StandardFinderTagColor: String, CaseIterable, Sendable {
        case red
        case orange
        case yellow
        case green
        case blue
        case purple
        case gray

        public var englishName: String {
            switch self {
            case .red: return "Red"
            case .orange: return "Orange"
            case .yellow: return "Yellow"
            case .green: return "Green"
            case .blue: return "Blue"
            case .purple: return "Purple"
            case .gray: return "Gray"
            }
        }

        public var chineseName: String {
            switch self {
            case .red: return "红色"  // l10n-ignore: Finder tag xattr compatibility
            case .orange: return "橙色"  // l10n-ignore: Finder tag xattr compatibility
            case .yellow: return "黄色"  // l10n-ignore: Finder tag xattr compatibility
            case .green: return "绿色"  // l10n-ignore: Finder tag xattr compatibility
            case .blue: return "蓝色"  // l10n-ignore: Finder tag xattr compatibility
            case .purple: return "紫色"  // l10n-ignore: Finder tag xattr compatibility
            case .gray: return "灰色"  // l10n-ignore: Finder tag xattr compatibility
            }
        }

        public var aliases: [String] {
            switch self {
            case .red: return ["Red", "红色"]  // l10n-ignore: Finder tag xattr compatibility
            case .orange: return ["Orange", "橙色"]  // l10n-ignore: Finder tag xattr compatibility
            case .yellow: return ["Yellow", "黄色"]  // l10n-ignore: Finder tag xattr compatibility
            case .green: return ["Green", "绿色"]  // l10n-ignore: Finder tag xattr compatibility
            case .blue: return ["Blue", "蓝色"]  // l10n-ignore: Finder tag xattr compatibility
            case .purple: return ["Purple", "紫色"]  // l10n-ignore: Finder tag xattr compatibility
            case .gray: return ["Gray", "Grey", "灰色"]  // l10n-ignore: Finder tag xattr compatibility
            }
        }

        public var color: NSColor {
            switch self {
            case .red: return .systemRed
            case .orange: return .systemOrange
            case .yellow: return .systemYellow
            case .green: return .systemGreen
            case .blue: return .systemBlue
            case .purple: return .systemPurple
            case .gray: return .systemGray
            }
        }

        public var finderColorIndex: Int {
            switch self {
            case .gray: return 1
            case .green: return 2
            case .purple: return 3
            case .blue: return 4
            case .yellow: return 5
            case .red: return 6
            case .orange: return 7
            }
        }

        public static func fromFinderColorIndex(_ index: Int) -> StandardFinderTagColor? {
            switch index {
            case 1: return .gray
            case 2: return .green
            case 3: return .purple
            case 4: return .blue
            case 5: return .yellow
            case 6: return .red
            case 7: return .orange
            default: return nil
            }
        }

        public var symbolName: String {
            switch self {
            case .red: return "circle.fill"
            case .orange: return "triangle.fill"
            case .yellow: return "star.fill"
            case .green: return "square.fill"
            case .blue: return "diamond.fill"
            case .purple: return "hexagon.fill"
            case .gray: return "capsule.fill"
            }
        }

        public func localizedName(for locale: Locale = .autoupdatingCurrent) -> String {
            let langCode = locale.language.languageCode?.identifier.lowercased()
            let isChinese = langCode == "zh" || locale.identifier.lowercased().hasPrefix("zh")
            return isChinese ? chineseName : englishName
        }

        public static func match(_ tagName: String) -> StandardFinderTagColor? {
            let lower = tagName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !lower.isEmpty else { return nil }
            for item in allCases {
                if item.aliases.contains(where: { $0.lowercased() == lower }) {
                    return item
                }
            }
            return nil
        }
    }

    public struct FinderTagCatalogEntry: Equatable, Sendable {
        public let name: String
        public let isStandardColor: Bool

        public init(name: String, isStandardColor: Bool) {
            self.name = name
            self.isStandardColor = isStandardColor
        }

        public var color: NSColor { FileService.finderTagColor(for: name) }
        public var symbolName: String { FileService.finderTagSymbolName(for: name) }
    }

    public struct FinderTagOperationReport: Equatable, Sendable {
        public enum Action: Equatable, Sendable {
            case added(String)
            case removed(String)
            case updated([String])
            case cleared
        }

        public let action: Action
        public let affectedCount: Int
        public let skippedCount: Int
        public let failures: [String]

        public init(action: Action, affectedCount: Int, skippedCount: Int = 0, failures: [String] = []) {
            self.action = action
            self.affectedCount = affectedCount
            self.skippedCount = skippedCount
            self.failures = failures
        }

        public var hasFailures: Bool { !failures.isEmpty }
        public var isSuccess: Bool { failures.isEmpty }
    }

    public static func normalizedTagName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func standardTagAliases(for tagName: String) -> [String]? {
        StandardFinderTagColor.match(tagName)?.aliases
    }

    public static func tagsMatch(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = normalizedTagName(lhs), let right = normalizedTagName(rhs) else { return false }
        if left.caseInsensitiveCompare(right) == .orderedSame {
            return true
        }
        if let leftColor = StandardFinderTagColor.match(left), let rightColor = StandardFinderTagColor.match(right) {
            return leftColor == rightColor
        }
        return false
    }

    public static func localFileURLs(from entries: [FileEntry]) -> [URL] {
        entries.filter { !$0.isRemote && $0.url.isFileURL }.map(\.url)
    }

    private static let finderUserTagsAttr = "com.apple.metadata:_kMDItemUserTags"

    public static func parseFinderTagXattrEntries(_ rawEntries: [String]) -> (names: [String], colorIndices: [String: Int]) {
        var names: [String] = []
        var colorIndices: [String: Int] = [:]
        for raw in rawEntries {
            let parts = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            guard let rawName = parts.first, let name = normalizedTagName(String(rawName)) else { continue }
            if !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                names.append(name)
            }
            if parts.count > 1,
                let idx = Int(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)),
                (0...7).contains(idx)
            {
                colorIndices[name] = idx
            }
        }
        return (names, colorIndices)
    }

    public static func encodeFinderTagXattrEntries(names: [String], colorIndices: [String: Int]) -> [String] {
        var result: [String] = []
        for raw in names {
            guard let name = normalizedTagName(raw) else { continue }
            let matchedIndex: Int? = {
                if let direct = colorIndices[name] { return direct }
                let lower = name.lowercased()
                for (key, value) in colorIndices where key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lower {
                    return value
                }
                return StandardFinderTagColor.match(name)?.finderColorIndex
            }()
            if let idx = matchedIndex, (1...7).contains(idx) {
                result.append("\(name)\n\(idx)")
            } else if matchedIndex == 0 {
                result.append("\(name)\n0")
            } else {
                result.append(name)
            }
        }
        return result
    }

    public static func readFinderTagMetadata(for url: URL) -> (names: [String], colorIndices: [String: Int]) {
        guard url.isFileURL else { return ([], [:]) }
        if let data = POSIXExtendedAttributes.read(named: finderUserTagsAttr, atPath: url.path),
            !data.isEmpty,
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
            let rawEntries = plist as? [String]
        {
            return parseFinderTagXattrEntries(rawEntries)
        }
        let fallbackNames = (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
        return (fallbackNames, [:])
    }

    public static func writeFinderTagMetadata(names: [String], colorIndices: [String: Int], for url: URL) throws {
        guard url.isFileURL else { return }
        if names.isEmpty {
            _ = POSIXExtendedAttributes.remove(named: finderUserTagsAttr, atPath: url.path)
            try (url as NSURL).setResourceValue([], forKey: .tagNamesKey)
            return
        }
        let encoded = encodeFinderTagXattrEntries(names: names, colorIndices: colorIndices)
        let data = try PropertyListSerialization.data(fromPropertyList: encoded, format: .binary, options: 0)
        if case .failure(let error) = POSIXExtendedAttributes.write(data, named: finderUserTagsAttr, atPath: url.path) {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(error.code))
        }
    }

    public static func readFinderTags(for url: URL) -> [String] {
        readFinderTagMetadata(for: url).names
    }

    public static func tagState(for tagName: String, across urls: [URL]) -> FinderTagSelectionState {
        guard let normalized = normalizedTagName(tagName) else { return .off }
        let localURLs = urls.filter(\.isFileURL)
        guard !localURLs.isEmpty else { return .off }
        var matched = 0
        for url in localURLs {
            let tags = readFinderTags(for: url)
            if tags.contains(where: { tagsMatch($0, normalized) }) {
                matched += 1
            }
        }
        if matched == 0 { return .off }
        if matched == localURLs.count { return .on }
        return .mixed
    }

    public static func tagState(for tagName: String, in entries: [FileEntry]) -> FinderTagSelectionState {
        guard let normalized = normalizedTagName(tagName) else { return .off }
        let localEntries = entries.filter { !$0.isRemote && $0.url.isFileURL }
        guard !localEntries.isEmpty else { return .off }
        var matched = 0
        for entry in localEntries {
            if entry.tagNames.contains(where: { tagsMatch($0, normalized) }) {
                matched += 1
            }
        }
        if matched == 0 { return .off }
        if matched == localEntries.count { return .on }
        return .mixed
    }

    public static func commonTagNames(in entries: [FileEntry]) -> [String] {
        let localEntries = entries.filter { !$0.isRemote && $0.url.isFileURL }
        guard let first = localEntries.first else { return [] }
        if localEntries.count == 1 {
            return first.tagNames
        }
        var result: [String] = []
        for tag in first.tagNames {
            let inAll = localEntries.dropFirst().allSatisfy { entry in
                entry.tagNames.contains { tagsMatch($0, tag) }
            }
            if inAll && !result.contains(where: { tagsMatch($0, tag) }) {
                result.append(tag)
            }
        }
        return result
    }

    public static func toggleFinderTag(_ tagName: String, for urls: [URL], skippedExternalCount: Int = 0) -> FinderTagOperationReport {
        guard let normalized = normalizedTagName(tagName) else {
            return FinderTagOperationReport(action: .updated([]), affectedCount: 0, skippedCount: skippedExternalCount)
        }
        let localURLs = urls.filter(\.isFileURL)
        let skipped = skippedExternalCount + (urls.count - localURLs.count)
        guard !localURLs.isEmpty else {
            return FinderTagOperationReport(action: .added(normalized), affectedCount: 0, skippedCount: skipped)
        }

        let currentMetaByURL: [(URL, [String], [String: Int])] = localURLs.map { url in
            let meta = readFinderTagMetadata(for: url)
            return (url, meta.names, meta.colorIndices)
        }
        let allHaveTag = currentMetaByURL.allSatisfy { _, tags, _ in
            tags.contains { tagsMatch($0, normalized) }
        }

        var affected = 0
        var failures: [String] = []
        for (url, currentTags, currentColors) in currentMetaByURL {
            var updated = currentTags
            if allHaveTag {
                updated.removeAll { tagsMatch($0, normalized) }
            } else {
                if updated.contains(where: { tagsMatch($0, normalized) }) {
                    continue
                }
                updated.append(normalized)
            }
            do {
                try writeFinderTagMetadata(names: updated, colorIndices: currentColors, for: url)
                affected += 1
            } catch {
                failures.append(formatItemFailure(name: url.lastPathComponent, reason: UserFacingErrorMapper.map(error).inlineSummary))
            }
        }

        return FinderTagOperationReport(
            action: allHaveTag ? .removed(normalized) : .added(normalized),
            affectedCount: affected,
            skippedCount: skipped,
            failures: failures
        )
    }

    public static func appendFinderTag(_ tagName: String, to urls: [URL], skippedExternalCount: Int = 0) -> FinderTagOperationReport {
        guard let normalized = normalizedTagName(tagName) else {
            return FinderTagOperationReport(action: .updated([]), affectedCount: 0, skippedCount: skippedExternalCount)
        }
        let localURLs = urls.filter(\.isFileURL)
        let skipped = skippedExternalCount + (urls.count - localURLs.count)
        guard !localURLs.isEmpty else {
            return FinderTagOperationReport(action: .added(normalized), affectedCount: 0, skippedCount: skipped)
        }

        var affected = 0
        var failures: [String] = []
        for url in localURLs {
            let meta = readFinderTagMetadata(for: url)
            var tags = meta.names
            if tags.contains(where: { tagsMatch($0, normalized) }) {
                affected += 1
                continue
            }
            tags.append(normalized)
            do {
                try writeFinderTagMetadata(names: tags, colorIndices: meta.colorIndices, for: url)
                affected += 1
            } catch {
                failures.append(formatItemFailure(name: url.lastPathComponent, reason: UserFacingErrorMapper.map(error).inlineSummary))
            }
        }

        return FinderTagOperationReport(
            action: .added(normalized),
            affectedCount: affected,
            skippedCount: skipped,
            failures: failures
        )
    }

    public static func applyTokenFieldChanges(
        previousCommonTags: [String],
        newTags: [String],
        to urls: [URL],
        skippedExternalCount: Int = 0
    ) -> FinderTagOperationReport {
        var dedupedNew: [String] = []
        for raw in newTags {
            guard let normalized = normalizedTagName(raw) else { continue }
            if !dedupedNew.contains(where: { tagsMatch($0, normalized) }) {
                dedupedNew.append(normalized)
            }
        }

        let localURLs = urls.filter(\.isFileURL)
        let skipped = skippedExternalCount + (urls.count - localURLs.count)
        guard !localURLs.isEmpty else {
            return FinderTagOperationReport(action: .updated(dedupedNew), affectedCount: 0, skippedCount: skipped)
        }

        let removedTags = previousCommonTags.filter { prev in
            !dedupedNew.contains(where: { tagsMatch($0, prev) })
        }
        let addedTags = dedupedNew.filter { next in
            !previousCommonTags.contains(where: { tagsMatch($0, next) })
        }

        var affected = 0
        var failures: [String] = []
        for url in localURLs {
            let meta = readFinderTagMetadata(for: url)
            var updated: [String]
            if localURLs.count == 1 {
                updated = dedupedNew
            } else {
                updated = meta.names
                for removed in removedTags {
                    updated.removeAll { tagsMatch($0, removed) }
                }
                for added in addedTags {
                    if !updated.contains(where: { tagsMatch($0, added) }) {
                        updated.append(added)
                    }
                }
            }
            do {
                try writeFinderTagMetadata(names: updated, colorIndices: meta.colorIndices, for: url)
                affected += 1
            } catch {
                failures.append(formatItemFailure(name: url.lastPathComponent, reason: UserFacingErrorMapper.map(error).inlineSummary))
            }
        }

        return FinderTagOperationReport(
            action: .updated(dedupedNew),
            affectedCount: affected,
            skippedCount: skipped,
            failures: failures
        )
    }

    public static func clearFinderTags(for urls: [URL], skippedExternalCount: Int = 0) -> FinderTagOperationReport {
        let localURLs = urls.filter(\.isFileURL)
        let skipped = skippedExternalCount + (urls.count - localURLs.count)
        guard !localURLs.isEmpty else {
            return FinderTagOperationReport(action: .cleared, affectedCount: 0, skippedCount: skipped)
        }

        var affected = 0
        var failures: [String] = []
        for url in localURLs {
            do {
                try writeFinderTagMetadata(names: [], colorIndices: [:], for: url)
                affected += 1
            } catch {
                failures.append(formatItemFailure(name: url.lastPathComponent, reason: UserFacingErrorMapper.map(error).inlineSummary))
            }
        }

        return FinderTagOperationReport(
            action: .cleared,
            affectedCount: affected,
            skippedCount: skipped,
            failures: failures
        )
    }

    public static func setFinderTags(_ tags: [String], for urls: [URL]) -> OpResult {
        var failures: [String] = []
        for url in urls where url.isFileURL {
            do {
                let existingColors = readFinderTagMetadata(for: url).colorIndices
                try writeFinderTagMetadata(names: tags, colorIndices: existingColors, for: url)
            } catch {
                failures.append("\(url.lastPathComponent): \(UserFacingErrorMapper.map(error).message)")
            }
        }
        return failures.isEmpty ? .success(()) : .failure(FileOpError(message: failures.joined(separator: "\n")))
    }

    public static func standardTagPalette(for locale: Locale = .autoupdatingCurrent) -> [(name: String, color: NSColor)] {
        StandardFinderTagColor.allCases.map { ($0.localizedName(for: locale), $0.color) }
    }

    public static var standardTagPalette: [(name: String, color: NSColor)] {
        standardTagPalette(for: .autoupdatingCurrent)
    }

    public static func mergedTagCatalog(
        standardPalette: [(name: String, color: NSColor)] = FileService.standardTagPalette,
        discoveredTags: [String],
        recentTags: [String]
    ) -> [FinderTagCatalogEntry] {
        var entries = standardPalette.map { FinderTagCatalogEntry(name: $0.name, isStandardColor: true) }
        var seenLower: Set<String> = []
        for item in StandardFinderTagColor.allCases {
            for alias in item.aliases {
                seenLower.insert(alias.lowercased())
            }
        }
        for std in standardPalette {
            seenLower.insert(std.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }

        var customNames: [String] = []
        for raw in recentTags + discoveredTags {
            guard let normalized = normalizedTagName(raw) else { continue }
            let key = normalized.lowercased()
            guard !seenLower.contains(key) else { continue }
            seenLower.insert(key)
            customNames.append(normalized)
        }
        customNames.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        entries.append(contentsOf: customNames.map { FinderTagCatalogEntry(name: $0, isStandardColor: false) })
        return entries
    }

    public static func isStandardColorOnlyTag(_ tagName: String) -> Bool {
        StandardFinderTagColor.match(tagName) != nil
    }

    /// 为标准 Finder 标签提供与色相独立的几何 SF Symbol 形状（满足 WCAG 2.2 SC 1.4.1）。
    public static func finderTagSymbolName(for tagName: String) -> String {
        StandardFinderTagColor.match(tagName)?.symbolName ?? "tag.fill"
    }

    /// 为紧凑控件（如检查器标签按钮）在「不单靠颜色区分」模式下提供简短文字提示。
    public static func finderTagShortLabel(for tagName: String) -> String {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "红色": return "红"  // l10n-ignore: Finder tag xattr compatibility
        case "橙色": return "橙"  // l10n-ignore: Finder tag xattr compatibility
        case "黄色": return "黄"  // l10n-ignore: Finder tag xattr compatibility
        case "绿色": return "绿"  // l10n-ignore: Finder tag xattr compatibility
        case "蓝色": return "蓝"  // l10n-ignore: Finder tag xattr compatibility
        case "紫色": return "紫"  // l10n-ignore: Finder tag xattr compatibility
        case "灰色": return "灰"  // l10n-ignore: Finder tag xattr compatibility
        case "red": return "Rd"
        case "orange": return "Or"
        case "yellow": return "Yl"
        case "green": return "Gn"
        case "blue": return "Bl"
        case "purple": return "Pu"
        case "gray", "grey": return "Gy"
        default:
            return String(trimmed.prefix(2))
        }
    }

    /// VoiceOver 朗读标签的统一无障碍文案。
    public static func finderTagAccessibilityLabel(for tagName: String) -> String {
        let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            ? GotooL10n.text("fileService.tag.accessibilityDefault", defaultValue: "Tag")
            : String(format: GotooL10n.text("fileService.tag.accessibilityNamed", defaultValue: "Tag: %@"), trimmed)
    }

    public static func finderTagColor(for tagName: String, in entry: FileEntry) -> NSColor {
        finderTagColor(for: tagName, colorIndex: entry.tagColorIndex(for: tagName))
    }

    public static func finderTagColor(for tagName: String) -> NSColor {
        finderTagColor(for: tagName, colorIndex: nil)
    }

    public static func finderTagColor(for tagName: String, colorIndex: Int?) -> NSColor {
        if let colorIndex, let standard = StandardFinderTagColor.fromFinderColorIndex(colorIndex) {
            return standard.color
        }
        let lower = tagName.lowercased()
        if lower.contains("红") || lower.contains("red") || lower.contains("urgent") || lower.contains("重要") {  // l10n-ignore: Finder tag heuristic matching
            return .systemRed
        }
        if lower.contains("橙") || lower.contains("orange") || lower.contains("work")  // l10n-ignore: Finder tag heuristic matching
            || lower.contains("工作") || lower.contains("票据") || lower.contains("财务")  // l10n-ignore: Finder tag heuristic matching
        {
            return .systemOrange
        }
        if lower.contains("黄") || lower.contains("yellow") || lower.contains("压缩") || lower.contains("备份") {  // l10n-ignore: Finder tag heuristic matching
            return .systemYellow
        }
        if lower.contains("绿") || lower.contains("green")  // l10n-ignore: Finder tag heuristic matching
            || lower.contains("归档") || lower.contains("软件") || lower.contains("代码")  // l10n-ignore: Finder tag heuristic matching
        {
            return .systemGreen
        }
        if lower.contains("蓝") || lower.contains("blue")  // l10n-ignore: Finder tag heuristic matching
            || lower.contains("个人") || lower.contains("文档") || lower.contains("目录")  // l10n-ignore: Finder tag heuristic matching
        {
            return .systemBlue
        }
        if lower.contains("紫") || lower.contains("purple") || lower.contains("图片")  // l10n-ignore: Finder tag heuristic matching
            || lower.contains("截图") || lower.contains("影音") || lower.contains("视频") || lower.contains("音频")  // l10n-ignore: Finder tag heuristic matching
        {
            return .systemPurple
        }
        if lower.contains("灰") || lower.contains("gray") || lower.contains("grey") || lower.contains("其他") {  // l10n-ignore: Finder tag heuristic matching
            return .systemGray
        }
        return .systemTeal
    }

    public static func copyPathString(for entries: [FileEntry], style: PathCopyStyle) -> String {
        let lines = entries.map { entry -> String in
            switch style {
            case .posix:
                return entry.url.path
            case .shellEscaped:
                let escaped = entry.url.path.replacingOccurrences(of: "'", with: "'\\''")
                return "'\(escaped)'"
            case .filename:
                return entry.name
            case .fileURL:
                return entry.url.absoluteString
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func formatDirectoryListing(
        entries: [FileEntry],
        format: DirectoryListingFormat,
        options: DirectoryListingExportOptions = DirectoryListingExportOptions()
    ) -> String {
        guard !entries.isEmpty else { return "" }
        let columns = resolvedDirectoryListingColumns(options: options)
        let headerRow = columns.map { directoryListingHeaderTitle(for: $0) }
        let dataRows = entries.map { entry in
            columns.map { directoryListingCellValue(for: entry, columnID: $0) }
        }

        switch format {
        case .tsv:
            var lines: [String] = []
            lines.reserveCapacity(dataRows.count + (options.includeHeader ? 1 : 0))
            if options.includeHeader {
                lines.append(headerRow.map(sanitizeTSVCell).joined(separator: "\t"))
            }
            for row in dataRows {
                lines.append(row.map(sanitizeTSVCell).joined(separator: "\t"))
            }
            return lines.joined(separator: "\n")

        case .csv:
            var lines: [String] = []
            lines.reserveCapacity(dataRows.count + (options.includeHeader ? 1 : 0))
            if options.includeHeader {
                lines.append(headerRow.map(escapeCSVCell).joined(separator: ","))
            }
            for row in dataRows {
                lines.append(row.map(escapeCSVCell).joined(separator: ","))
            }
            return lines.joined(separator: "\n")

        case .markdown:
            var lines: [String] = []
            lines.reserveCapacity(dataRows.count + (options.includeHeader ? 2 : 0))
            if options.includeHeader {
                lines.append("| " + headerRow.map(escapeMarkdownCell).joined(separator: " | ") + " |")
                lines.append("| " + columns.map { _ in "---" }.joined(separator: " | ") + " |")
            }
            for row in dataRows {
                lines.append("| " + row.map(escapeMarkdownCell).joined(separator: " | ") + " |")
            }
            return lines.joined(separator: "\n")

        case .plainText:
            var allRows: [[String]] = []
            allRows.reserveCapacity(dataRows.count + (options.includeHeader ? 1 : 0))
            if options.includeHeader {
                allRows.append(headerRow.map(sanitizeSingleLineCell))
            }
            for row in dataRows {
                allRows.append(row.map(sanitizeSingleLineCell))
            }
            var widths = Array(repeating: 0, count: columns.count)
            for row in allRows {
                for (index, cell) in row.enumerated() where index < widths.count {
                    widths[index] = max(widths[index], cell.count)
                }
            }
            let lines = allRows.map { row -> String in
                var parts: [String] = []
                parts.reserveCapacity(row.count)
                for (index, cell) in row.enumerated() {
                    if index == row.count - 1 {
                        parts.append(cell)
                    } else {
                        let padCount = max(0, widths[index] - cell.count)
                        parts.append(cell + String(repeating: " ", count: padCount))
                    }
                }
                let joined = parts.joined(separator: "  ")
                return joined.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            }
            return lines.joined(separator: "\n")
        }
    }

    private static let supportedDirectoryListingColumns: Set<String> = [
        "name",
        "size",
        "sizeOnDisk",
        "kind",
        "date",
        "created",
        "dateAdded",
        "location",
        "availability",
        "tags",
        "permissions",
        "owner",
        "group",
        "extension",
        "checksum",
        "symlinkTarget",
        "path",
    ]

    private static let iso8601UTCFormatStyle = Date.ISO8601FormatStyle(timeZone: .gmt)

    private static func resolvedDirectoryListingColumns(options: DirectoryListingExportOptions) -> [String] {
        var columns: [String] = []
        var seen = Set<String>()
        for rawID in options.visibleColumnIDs {
            let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard supportedDirectoryListingColumns.contains(trimmed) else { continue }
            if seen.insert(trimmed).inserted {
                columns.append(trimmed)
            }
        }
        if columns.isEmpty {
            columns = ["name", "size", "kind", "date"]
            seen = Set(columns)
        } else if !seen.contains("name") {
            columns.insert("name", at: 0)
            seen.insert("name")
        }
        if options.includeFullPath && !seen.contains("path") {
            columns.append("path")
        }
        return columns
    }

    private static func directoryListingHeaderTitle(for columnID: String) -> String {
        switch columnID {
        case "name":
            return GotooL10n.text("listingExport.column.name", defaultValue: "Name")
        case "size":
            return GotooL10n.text("listingExport.column.size", defaultValue: "Size")
        case "sizeOnDisk":
            return GotooL10n.text("listingExport.column.sizeOnDisk", defaultValue: "Size on Disk")
        case "kind":
            return GotooL10n.text("listingExport.column.kind", defaultValue: "Kind")
        case "date":
            return GotooL10n.text("listingExport.column.date", defaultValue: "Date Modified")
        case "created":
            return GotooL10n.text("listingExport.column.created", defaultValue: "Date Created")
        case "dateAdded":
            return GotooL10n.text("listingExport.column.dateAdded", defaultValue: "Date Added")
        case "location":
            return GotooL10n.text("listingExport.column.location", defaultValue: "Location")
        case "availability":
            return GotooL10n.text("listingExport.column.availability", defaultValue: "Availability")
        case "tags":
            return GotooL10n.text("listingExport.column.tags", defaultValue: "Tags")
        case "permissions":
            return GotooL10n.text("listingExport.column.permissions", defaultValue: "Permissions")
        case "owner":
            return GotooL10n.text("listingExport.column.owner", defaultValue: "Owner")
        case "group":
            return GotooL10n.text("listingExport.column.group", defaultValue: "Group")
        case "extension":
            return GotooL10n.text("listingExport.column.extension", defaultValue: "Extension")
        case "checksum":
            return GotooL10n.text("listingExport.column.checksum", defaultValue: "Checksum")
        case "symlinkTarget":
            return GotooL10n.text("listingExport.column.symlinkTarget", defaultValue: "Symlink Target")
        case "path":
            return GotooL10n.text("listingExport.column.path", defaultValue: "Path")
        default:
            return columnID
        }
    }

    private static func directoryListingCellValue(for entry: FileEntry, columnID: String) -> String {
        switch columnID {
        case "name":
            return entry.name
        case "size":
            if entry.isDirectory && !entry.isPackage {
                return ""
            }
            return entry.fileSize.map(String.init) ?? ""
        case "sizeOnDisk":
            if entry.isDirectory && !entry.isPackage {
                return ""
            }
            return entry.sizeOnDisk.map(String.init) ?? ""
        case "kind":
            return entry.localizedKind
        case "date":
            return formatISO8601UTC(entry.modificationDate)
        case "created":
            return formatISO8601UTC(entry.creationDate)
        case "dateAdded":
            return formatISO8601UTC(entry.addedDate)
        case "location":
            return entry.formattedLocation
        case "availability":
            return entry.availabilityText
        case "tags":
            return entry.tagNames.joined(separator: ", ")
        case "permissions":
            guard let perms = entry.posixPermissions else { return "" }
            return String(format: "%04o", perms & 0o7777)
        case "owner":
            return entry.ownerName ?? ""
        case "group":
            return entry.groupName ?? ""
        case "extension":
            return entry.fileExtension
        case "checksum":
            return entry.remoteMD5Checksum ?? ""
        case "symlinkTarget":
            return entry.symlinkTarget ?? ""
        case "path":
            if !entry.isRemote && entry.url.isFileURL {
                return entry.url.path
            }
            if let parsedArchive = ArchiveLocationURL.parse(entry.url) {
                return parsedArchive.internalPath.isEmpty ? entry.name : parsedArchive.internalPath
            }
            if let parsedRemote = RemoteLocationURL.parse(entry.url) {
                return parsedRemote.remotePath
            }
            return entry.url.absoluteString
        default:
            return ""
        }
    }

    private static func formatISO8601UTC(_ date: Date?) -> String {
        guard let date else { return "" }
        return date.formatted(iso8601UTCFormatStyle)
    }

    private static func sanitizeSingleLineCell(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
    }

    private static func neutralizeSpreadsheetFormula(_ value: String) -> String {
        let firstSignificant = value.unicodeScalars.first {
            !$0.properties.isWhitespace && $0.properties.generalCategory != .control
        }
        guard let firstSignificant else { return value }
        switch firstSignificant {
        case "=", "+", "-", "@":
            return "'\(value)"
        default:
            return value
        }
    }

    private static func sanitizeTSVCell(_ value: String) -> String {
        neutralizeSpreadsheetFormula(sanitizeSingleLineCell(value))
    }

    private static func escapeCSVCell(_ value: String) -> String {
        let neutralized = neutralizeSpreadsheetFormula(value)
        let needsQuoting = neutralized.contains(",") || neutralized.contains("\"") || neutralized.contains("\n") || neutralized.contains("\r")
        guard needsQuoting else { return neutralized }
        let escaped = neutralized.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }

    private static func escapeMarkdownCell(_ value: String) -> String {
        sanitizeSingleLineCell(value).replacingOccurrences(of: "|", with: "\\|")
    }

    public static func mappedWebURLs(
        for entries: [FileEntry],
        server: ServerConnectionConfig
    ) -> [URL] {
        entries.compactMap { entry in
            let remotePath: String
            if let parsed = RemoteLocationURL.parse(entry.url) {
                remotePath = parsed.remotePath
            } else {
                remotePath = entry.url.path
            }
            return server.mappedWebURL(forRemotePath: remotePath, isDirectory: entry.isDirectory)
        }
    }

    public static func copyWebURLString(
        for entries: [FileEntry],
        server: ServerConnectionConfig
    ) -> String? {
        let urls = mappedWebURLs(for: entries, server: server)
        guard !urls.isEmpty else { return nil }
        return urls.map(\.absoluteString).joined(separator: "\n")
    }

    // MARK: - 压缩 / 解压

    internal struct CompressCommandSpec: Equatable, Sendable {
        let executablePath: String
        let arguments: [String]
        let environmentOverrides: [String: String]
        let usesPTYPassword: Bool
    }

    public static func compress(
        _ items: [FileEntry],
        to archiveURL: URL,
        format: ArchiveFormat = .zip,
        excludePatterns: [String]? = nil,
        password: String? = nil,
        processHandler: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        let hasPassword = password?.isEmpty == false
        let inferredEncryption: ArchiveEncryptionMethod
        if hasPassword {
            switch format {
            case .zip: inferredEncryption = .zipCrypto
            case .sevenZ: inferredEncryption = .aes256
            case .tarGz, .tarBz2, .tarXz: inferredEncryption = .none
            }
        } else {
            inferredEncryption = .none
        }
        let options = ArchiveCreationOptions(
            format: format,
            compressionLevel: .normal,
            encryptionMethod: inferredEncryption,
            encryptFileNames: false,
            splitVolumeSizeMB: nil
        )
        return compress(
            items,
            to: archiveURL,
            options: options,
            excludePatterns: excludePatterns,
            password: password,
            processHandler: processHandler
        )
    }

    public static func compress(
        _ items: [FileEntry],
        to archiveURL: URL,
        options: ArchiveCreationOptions,
        excludePatterns: [String]? = nil,
        password: String? = nil,
        sevenZZPathOverride: String? = nil,
        processHandler: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        let effectiveExcludePatterns = excludePatterns ?? TransferSkipRuleEngine.activeArchiveExcludePatterns()
        guard !items.isEmpty else {
            return .failure(FileOpError(message: GotooL10n.text("fileOp.error.noItemsToCompress", defaultValue: "No items selected to compress")))
        }
        let fm = FileManager.default
        let normalizedArchiveURL = archiveURL.standardizedFileURL
        let archivePath = normalizedArchiveURL.path
        guard normalizedArchiveURL.isFileURL, archivePath.hasPrefix("/") else {
            return .failure(FileOpError(message: GotooL10n.text("fileOp.error.invalidArchivePath", defaultValue: "Invalid archive destination path")))
        }
        let archiveDir = normalizedArchiveURL.deletingLastPathComponent()
        guard fm.fileExists(atPath: archiveDir.path) else {
            return .failure(FileOpError(message: GotooL10n.text("fileOp.error.destDirMissing", defaultValue: "Destination folder does not exist")))
        }

        let firstURL = items[0].url.standardizedFileURL
        guard firstURL.isFileURL else {
            return .failure(FileOpError(message: GotooL10n.text("fileOp.error.invalidCompressItemPath", defaultValue: "Invalid path for item to compress")))
        }
        let commonParent = firstURL.deletingLastPathComponent()
        let commonParentPath = commonParent.path

        var validatedURLs: [URL] = []
        validatedURLs.reserveCapacity(items.count)
        var hasMultipleParents = false
        for item in items {
            guard isValidItemName(item.name) else {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("fileOp.error.invalidCompressItemName", defaultValue: "Invalid item name for compression: %@"),
                            item.name
                        )
                    )
                )
            }
            let itemURL = item.url.standardizedFileURL
            guard itemURL.isFileURL else {
                return .failure(FileOpError(message: GotooL10n.text("fileOp.error.invalidCompressItemPath", defaultValue: "Invalid path for item to compress")))
            }
            let actualName = itemURL.lastPathComponent
            guard isValidItemName(actualName), actualName == item.name else {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("fileOp.error.invalidCompressItemName", defaultValue: "Invalid item name for compression: %@"),
                            item.name
                        )
                    )
                )
            }
            if itemURL.deletingLastPathComponent().path != commonParentPath {
                hasMultipleParents = true
            }
            validatedURLs.append(itemURL)
        }

        let workingDirectory: URL
        let relativeNames: [String]
        let stagingDir: URL?
        if hasMultipleParents {
            let createdStagingDir: URL
            do {
                createdStagingDir = try ArchiveBrowseService.makeStagingDirectory(appropriateFor: normalizedArchiveURL)
            } catch {
                return .failure(
                    FileOpError.from(
                        error,
                        action: GotooL10n.text("fileOp.action.createStagingDir", defaultValue: "Create temporary staging folder")
                    )
                )
            }
            stagingDir = createdStagingDir
            var stagedNames: [String] = []
            stagedNames.reserveCapacity(validatedURLs.count)
            var usedLowercaseNames: Set<String> = []
            for itemURL in validatedURLs {
                let stagedName = deterministicUniqueStagedName(
                    for: itemURL.lastPathComponent,
                    usedLowercaseNames: &usedLowercaseNames
                )
                let destURL = createdStagingDir.appendingPathComponent(stagedName)
                do {
                    try fm.copyItem(at: itemURL, to: destURL)
                } catch {
                    try? fm.removeItem(at: createdStagingDir)
                    return .failure(FileOpError.from(error))
                }
                stagedNames.append(stagedName)
            }
            workingDirectory = createdStagingDir
            relativeNames = stagedNames
        } else {
            stagingDir = nil
            workingDirectory = commonParent
            relativeNames = validatedURLs.map(\.lastPathComponent)
        }
        defer {
            if let stagingDir {
                try? fm.removeItem(at: stagingDir)
            }
        }

        let commandSpec: CompressCommandSpec
        switch buildCompressCommand(
            archivePath: archivePath,
            relativeNames: relativeNames,
            options: options,
            excludePatterns: effectiveExcludePatterns,
            password: password,
            sevenZZPath: sevenZZPathOverride ?? ArchiveBrowseService.availableSevenZZTool()
        ) {
        case .success(let spec):
            commandSpec = spec
        case .failure(let err):
            return .failure(err)
        }

        let preExistingFileNames = Set((try? fm.contentsOfDirectory(atPath: archiveDir.path)) ?? [])

        if commandSpec.usesPTYPassword, let nonEmptyPassword = password, !nonEmptyPassword.isEmpty {
            return runArchiveWithPTYPassword(
                executablePath: commandSpec.executablePath,
                arguments: commandSpec.arguments,
                environmentOverrides: commandSpec.environmentOverrides,
                workingDirectory: workingDirectory,
                archiveURL: normalizedArchiveURL,
                options: options,
                preExistingFileNames: preExistingFileNames,
                password: nonEmptyPassword,
                processHandler: processHandler
            )
        }

        let process = Process()
        process.currentDirectoryURL = workingDirectory
        process.executableURL = URL(fileURLWithPath: commandSpec.executablePath)
        process.arguments = commandSpec.arguments
        if !commandSpec.environmentOverrides.isEmpty {
            var env = ProcessInfo.processInfo.environment
            for (key, value) in commandSpec.environmentOverrides {
                env[key] = value
            }
            process.environment = env
        }
        do {
            let result = try SubprocessRunner.run(
                process,
                options: SubprocessRunner.Options(
                    captureStandardOutput: false,
                    beforeRun: processHandler
                )
            )
            if result.terminationReason == .uncaughtSignal {
                cleanupPartialArchiveOutputs(for: normalizedArchiveURL, options: options, preExistingFileNames: preExistingFileNames)
                return .failure(FileOpError(message: GotooL10n.text("fileOp.error.compressCancelled", defaultValue: "Compression cancelled")))
            }
            if result.terminationStatus != 0 {
                cleanupPartialArchiveOutputs(for: normalizedArchiveURL, options: options, preExistingFileNames: preExistingFileNames)
                let err = String(data: result.stderr, encoding: .utf8) ?? ""
                let msg = err.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(
                    FileOpError(
                        message: msg.isEmpty
                            ? String(
                                format: GotooL10n.text("fileOp.error.compressFailedExit", defaultValue: "Compression failed (exit %d)"),
                                result.terminationStatus
                            )
                            : msg
                    )
                )
            }
            return .success(())
        } catch {
            cleanupPartialArchiveOutputs(for: normalizedArchiveURL, options: options, preExistingFileNames: preExistingFileNames)
            return .failure(FileOpError.from(error))
        }
    }

    internal static func buildCompressCommand(
        archivePath: String,
        relativeNames: [String],
        options: ArchiveCreationOptions,
        excludePatterns: [String],
        password: String?,
        sevenZZPath: String?
    ) -> Result<CompressCommandSpec, FileOpError> {
        let nonEmptyPassword: String? = (password?.isEmpty == false) ? password : nil
        if options.isEncrypted {
            guard let activePassword = nonEmptyPassword else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "fileOp.error.compressPasswordRequired",
                            defaultValue: "Please enter a password when archive encryption is enabled"
                        )
                    )
                )
            }
            guard isValidZipPassword(activePassword) else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "fileOp.error.zipPasswordInvalidChars",
                            defaultValue: "ZIP password cannot contain newlines or null characters"
                        )
                    )
                )
            }
        }

        let effectiveSplitMB: Int? = options.format.supportsSplitVolumes ? options.splitVolumeSizeMB : nil

        // Path 1: 7zz (.7z and AES-256 .zip)
        if options.requiresSevenZZ {
            guard let sevenZZPath, !sevenZZPath.isEmpty else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "fileOp.error.sevenZZMissing",
                            defaultValue: "7zz is required for 7Z and AES-256 archives. Install it with: brew install sevenzip"
                        )
                    )
                )
            }
            var sevenArgs = [
                "a",
                options.format == .sevenZ ? "-t7z" : "-tzip",
                "-mx=\(options.compressionLevel.sevenZZLevel)",
                "-y",
            ]
            let usesPTY = options.isEncrypted && nonEmptyPassword != nil
            if usesPTY {
                sevenArgs.append("-p")
                if options.format == .zip {
                    sevenArgs.append("-mem=AES256")
                } else if options.format == .sevenZ && options.encryptFileNames {
                    sevenArgs.append("-mhe=on")
                }
            }
            if let splitMB = effectiveSplitMB, splitMB > 0 {
                sevenArgs.append("-v\(splitMB)m")
            }
            for pat in excludePatterns {
                guard !pat.isEmpty, !pat.contains("\0") else {
                    return .failure(
                        FileOpError(
                            message: String(
                                format: GotooL10n.text("fileOp.error.invalidExcludePattern", defaultValue: "Invalid exclude pattern: %@"),
                                pat
                            )
                        )
                    )
                }
                sevenArgs.append("-xr!\(pat)")
            }
            sevenArgs.append("--")
            sevenArgs.append(archivePath)
            sevenArgs.append(contentsOf: relativeNames)
            return .success(
                CompressCommandSpec(
                    executablePath: sevenZZPath,
                    arguments: sevenArgs,
                    environmentOverrides: [:],
                    usesPTYPassword: usesPTY
                )
            )
        }

        // Path 2: /usr/bin/zip (unencrypted and ZipCrypto .zip)
        if options.format == .zip {
            var zipArgs = ["-r", "-y", "-q", options.compressionLevel.zipFlag]
            if let splitMB = effectiveSplitMB, splitMB > 0 {
                zipArgs.append(contentsOf: ["-s", "\(splitMB)m"])
            }
            let usesPTY = options.encryptionMethod == .zipCrypto && nonEmptyPassword != nil
            if usesPTY {
                zipArgs.append("-e")
            }
            if !excludePatterns.isEmpty {
                for pat in excludePatterns {
                    guard !pat.isEmpty, !pat.contains("\0"), !pat.hasPrefix("-"), !pat.hasPrefix("@") else {
                        return .failure(
                            FileOpError(
                                message: String(
                                    format: GotooL10n.text("fileOp.error.invalidExcludePattern", defaultValue: "Invalid exclude pattern: %@"),
                                    pat
                                )
                            )
                        )
                    }
                }
                zipArgs.append("-x")
                zipArgs.append(contentsOf: excludePatterns)
                zipArgs.append("@")
            }
            zipArgs.append(archivePath)
            zipArgs.append("--")
            zipArgs.append(contentsOf: relativeNames)
            return .success(
                CompressCommandSpec(
                    executablePath: "/usr/bin/zip",
                    arguments: zipArgs,
                    environmentOverrides: [:],
                    usesPTYPassword: usesPTY
                )
            )
        }

        // Path 3: /usr/bin/tar (.tar.gz, .tar.bz2, .tar.xz)
        var tarArgs: [String] = []
        for pat in excludePatterns {
            guard !pat.isEmpty, !pat.contains("\0") else {
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("fileOp.error.invalidExcludePattern", defaultValue: "Invalid exclude pattern: %@"),
                            pat
                        )
                    )
                )
            }
            tarArgs.append("--exclude=\(pat)")
        }
        let tarFlag: String
        let envOverrides: [String: String]
        switch options.format {
        case .tarGz:
            tarFlag = "-czf"
            envOverrides = ["GZIP": options.compressionLevel.gzipEnvFlag]
        case .tarBz2:
            tarFlag = "-cjf"
            envOverrides = ["BZIP2": options.compressionLevel.bzip2EnvFlag]
        case .tarXz:
            tarFlag = "-cJf"
            envOverrides = ["XZ_OPT": options.compressionLevel.xzEnvFlag]
        case .zip, .sevenZ:
            tarFlag = "-czf"
            envOverrides = [:]
        }
        tarArgs.append(contentsOf: [tarFlag, archivePath, "--"])
        tarArgs.append(contentsOf: relativeNames)
        return .success(
            CompressCommandSpec(
                executablePath: "/usr/bin/tar",
                arguments: tarArgs,
                environmentOverrides: envOverrides,
                usesPTYPassword: false
            )
        )
    }

    internal static func generatedArchiveOutputURLs(
        for archiveURL: URL,
        options: ArchiveCreationOptions,
        fileManager: FileManager = .default
    ) -> [URL] {
        let normalized = archiveURL.standardizedFileURL
        let dir = normalized.deletingLastPathComponent()
        let baseName = normalized.lastPathComponent
        guard let names = try? fileManager.contentsOfDirectory(atPath: dir.path) else {
            return fileManager.fileExists(atPath: normalized.path) ? [normalized] : []
        }
        let matching =
            names
            .filter { isMatchingArchiveOutputName($0, archiveName: baseName, format: options.format) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return matching.map { dir.appendingPathComponent($0) }
    }

    internal static func cleanupPartialArchiveOutputs(
        for archiveURL: URL,
        options: ArchiveCreationOptions,
        preExistingFileNames: Set<String> = [],
        fileManager: FileManager = .default
    ) {
        let normalized = archiveURL.standardizedFileURL
        let dir = normalized.deletingLastPathComponent()
        let baseName = normalized.lastPathComponent
        guard let names = try? fileManager.contentsOfDirectory(atPath: dir.path) else {
            if !preExistingFileNames.contains(baseName) {
                try? fileManager.removeItem(at: normalized)
            }
            return
        }
        for name in names where !preExistingFileNames.contains(name) {
            if isMatchingArchiveOutputName(name, archiveName: baseName, format: options.format) {
                try? fileManager.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }

    internal static func isMatchingArchiveOutputName(
        _ candidateName: String,
        archiveName: String,
        format: ArchiveFormat
    ) -> Bool {
        if candidateName == archiveName {
            return true
        }
        // 7zz numbered split volumes: archive.7z.001, archive.zip.001, etc.
        let numberedPrefix = archiveName + "."
        if candidateName.hasPrefix(numberedPrefix) {
            let suffix = candidateName.dropFirst(numberedPrefix.count)
            if suffix.count >= 3, suffix.allSatisfy(\.isASCII), suffix.allSatisfy(\.isNumber) {
                return true
            }
        }
        // /usr/bin/zip split volumes: archive.z01, archive.z02, ..., archive.z100
        if format == .zip {
            let lowerArchive = archiveName.lowercased()
            let stem: String
            if lowerArchive.hasSuffix(".zip") && archiveName.count > 4 {
                stem = String(archiveName.dropLast(4))
            } else {
                stem = archiveName
            }
            let zipSplitPrefix = stem + ".z"
            if candidateName.hasPrefix(zipSplitPrefix) {
                let suffix = candidateName.dropFirst(zipSplitPrefix.count)
                if suffix.count >= 2, suffix.allSatisfy(\.isASCII), suffix.allSatisfy(\.isNumber) {
                    return true
                }
            }
        }
        return false
    }

    internal static func deterministicUniqueStagedName(
        for originalName: String,
        usedLowercaseNames: inout Set<String>
    ) -> String {
        let initialKey = originalName.lowercased()
        if usedLowercaseNames.insert(initialKey).inserted {
            return originalName
        }

        let lower = originalName.lowercased()
        let compoundExts = [".tar.gz", ".tar.bz2", ".tar.xz"]
        let stem: String
        let extWithDot: String
        if let compound = compoundExts.first(where: { lower.hasSuffix($0) && originalName.count > $0.count }) {
            stem = String(originalName.dropLast(compound.count))
            extWithDot = String(originalName.suffix(compound.count))
        } else {
            let ns = originalName as NSString
            let ext = ns.pathExtension
            let base = ns.deletingPathExtension
            if !ext.isEmpty && !base.isEmpty {
                stem = base
                extWithDot = ".\(ext)"
            } else {
                stem = originalName
                extWithDot = ""
            }
        }

        var index = 2
        while true {
            let candidate = "\(stem) (\(index))\(extWithDot)"
            if usedLowercaseNames.insert(candidate.lowercased()).inserted {
                return candidate
            }
            index += 1
        }
    }

    internal static func isValidZipPassword(_ password: String) -> Bool {
        !password.unicodeScalars.contains { scalar in
            scalar == "\0" || scalar == "\r" || scalar == "\n"
        }
    }

    internal static func sanitizeZipPTYErrorOutput(_ raw: String) -> String {
        SubprocessRunner.sanitizePTYErrorOutput(raw)
    }

    private static func runArchiveWithPTYPassword(
        executablePath: String,
        arguments: [String],
        environmentOverrides: [String: String],
        workingDirectory: URL,
        archiveURL: URL,
        options: ArchiveCreationOptions,
        preExistingFileNames: Set<String>,
        password: String,
        processHandler: (@Sendable (Process) -> Void)?
    ) -> OpResult {
        var resolvedEnv: [String: String]?
        if !environmentOverrides.isEmpty {
            var env = ProcessInfo.processInfo.environment
            for (key, value) in environmentOverrides {
                env[key] = value
            }
            resolvedEnv = env
        }
        let request = SubprocessRunner.PTYPasswordRequest(
            executableURL: URL(fileURLWithPath: executablePath),
            arguments: arguments,
            password: password,
            mode: .confirmPrompt,
            environment: resolvedEnv,
            currentDirectoryURL: workingDirectory,
            captureStdout: false,
            beforeRun: processHandler
        )

        let result: SubprocessRunner.PTYPasswordResult
        do {
            result = try SubprocessRunner.runWithPTYPassword(request)
        } catch let spawnError as SubprocessRunner.PTYSpawnError {
            cleanupPartialArchiveOutputs(for: archiveURL, options: options, preExistingFileNames: preExistingFileNames)
            switch spawnError {
            case .openPTYFailed(let err):
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("fileOp.error.createPTYFailedErrno", defaultValue: "Failed to create pseudoterminal (errno=%d)"),
                            err
                        )
                    )
                )
            case .ttyNameFailed:
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "fileOp.error.getPTYPathFailed",
                            defaultValue: "Failed to get pseudoterminal device path"
                        )
                    )
                )
            case .pipeFailed(let err), .spawnFailed(let err):
                return .failure(
                    FileOpError(
                        message: String(
                            format: GotooL10n.text("fileOp.error.spawnCompressFailedErrno", defaultValue: "Failed to launch compression process (errno=%d)"),
                            err
                        )
                    )
                )
            }
        } catch {
            cleanupPartialArchiveOutputs(for: archiveURL, options: options, preExistingFileNames: preExistingFileNames)
            return .failure(FileOpError.from(error))
        }

        if result.timedOutWaitingForPrompt {
            cleanupPartialArchiveOutputs(for: archiveURL, options: options, preExistingFileNames: preExistingFileNames)
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "fileOp.error.zipPasswordPromptTimeout",
                        defaultValue: "Timed out waiting for ZIP password prompt"
                    )
                )
            )
        }

        if result.terminationReason == .uncaughtSignal || result.cancelled {
            cleanupPartialArchiveOutputs(for: archiveURL, options: options, preExistingFileNames: preExistingFileNames)
            return .failure(FileOpError(message: GotooL10n.text("fileOp.error.compressCancelled", defaultValue: "Compression cancelled")))
        }

        if result.terminationStatus != 0 {
            cleanupPartialArchiveOutputs(for: archiveURL, options: options, preExistingFileNames: preExistingFileNames)
            let rawErr = String(decoding: result.stderr, as: UTF8.self)
            let msg = sanitizeZipPTYErrorOutput(rawErr)
            return .failure(
                FileOpError(
                    message: msg.isEmpty
                        ? String(
                            format: GotooL10n.text("fileOp.error.compressFailedExit", defaultValue: "Compression failed (exit %d)"),
                            result.terminationStatus
                        )
                        : msg
                )
            )
        }

        return .success(())
    }

    public static func extract(
        _ archive: FileEntry,
        to destination: URL,
        password: String? = nil,
        processHandler: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        ArchiveBrowseService.extractAll(
            from: archive.url,
            to: destination,
            password: password,
            processHandler: processHandler
        )
    }

    public static func testArchive(
        _ archive: FileEntry,
        password: String? = nil,
        processHandler: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        ArchiveBrowseService.testArchive(
            at: archive.url,
            password: password,
            processHandler: processHandler
        )
    }

    // MARK: - 卷 / 云盘 / 空间信息

    public static func volumeCapacityInfo(for url: URL) -> (available: Int64, total: Int64)? {
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
            let avail = values.volumeAvailableCapacityForImportantUsage,
            let total = values.volumeTotalCapacity
        else {
            return nil
        }
        return (avail, Int64(total))
    }

    public static func mountedVolumeInfos() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeUUIDStringKey,
            .volumeIsInternalKey,
            .volumeIsBrowsableKey,
            .volumeIsEjectableKey,
            .volumeIsRemovableKey,
            .volumeIsReadOnlyKey,
            .volumeLocalizedFormatDescriptionKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) else {
            return []
        }
        let keySet = Set(keys)
        var infos: [VolumeInfo] = urls.compactMap { url in
            let p = url.path
            guard p == "/" || p.hasPrefix("/Volumes/") else { return nil }
            let vals = try? url.resourceValues(forKeys: keySet)
            if vals?.volumeIsBrowsable == false { return nil }
            let isStartupDisk = (p == "/")
            let name = vals?.volumeName ?? (isStartupDisk ? "Macintosh HD" : url.lastPathComponent)
            let volumeUUID = vals?.volumeUUIDString
            let id = volumeUUID.map { "volume-uuid:\($0)" } ?? "volume-session:\(p)"
            let totalBytes = vals?.volumeTotalCapacity.map { Int64($0) }
            let availImportant = vals?.volumeAvailableCapacityForImportantUsage
            let availLegacy = vals?.volumeAvailableCapacity.map(Int64.init)
            let availableBytes: Int64?
            if availImportant != nil || availLegacy != nil {
                availableBytes = max(availImportant ?? 0, availLegacy ?? 0)
            } else {
                availableBytes = nil
            }
            return VolumeInfo(
                id: id,
                name: name,
                url: url,
                volumeUUID: volumeUUID,
                isStartupDisk: isStartupDisk,
                isInternal: vals?.volumeIsInternal ?? isStartupDisk,
                isEjectable: vals?.volumeIsEjectable ?? false,
                isRemovable: vals?.volumeIsRemovable ?? false,
                isReadOnly: vals?.volumeIsReadOnly ?? false,
                fileSystem: vals?.volumeLocalizedFormatDescription,
                totalBytes: totalBytes,
                availableBytes: availableBytes
            )
        }
        infos.sort { lhs, rhs in
            if lhs.isStartupDisk != rhs.isStartupDisk {
                return lhs.isStartupDisk
            }
            return false
        }
        return infos
    }

    public static func ejectVolume(at url: URL) async throws {
        try await ejectVolume(at: url) { targetURL in
            try NSWorkspace.shared.unmountAndEjectDevice(at: targetURL)
        }
    }

    internal static func ejectVolume(
        at url: URL,
        unmountHandler: @escaping @Sendable (URL) throws -> Void
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            try unmountHandler(url)
        }.value
    }

    /// 仅探测单个 URL 的 FileProvider / iCloud 同步状态，不递归遍历目录。
    public nonisolated static func ubiquitousSyncState(for url: URL) -> CloudSyncState? {
        guard url.isFileURL else { return nil }
        let keys: Set<URLResourceKey> = [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
            .ubiquitousItemIsDownloadingKey,
            .ubiquitousItemIsUploadingKey,
            .ubiquitousItemIsUploadedKey,
            .ubiquitousItemHasUnresolvedConflictsKey,
            .ubiquitousItemDownloadingErrorKey,
            .ubiquitousItemUploadingErrorKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return nil
        }
        let path = url.path
        let isUnderCloudStorage = path.contains("/Library/Mobile Documents/") || path.contains("/Library/CloudStorage/")
        let isUbiquitous = values.isUbiquitousItem == true
        guard isUbiquitous || isUnderCloudStorage else { return nil }

        if values.ubiquitousItemHasUnresolvedConflicts == true {
            return .conflict
        }
        if let dlError = values.ubiquitousItemDownloadingError {
            return .error(
                UserFacingErrorMapper.map(
                    dlError,
                    action: GotooL10n.text("fileOp.action.downloadCloudFile", defaultValue: "Download cloud file")
                ).message
            )
        }
        if let ulError = values.ubiquitousItemUploadingError {
            return .error(
                UserFacingErrorMapper.map(
                    ulError,
                    action: GotooL10n.text("fileOp.action.uploadCloudFile", defaultValue: "Upload cloud file")
                ).message
            )
        }
        if values.ubiquitousItemIsDownloading == true {
            return .downloading(nil)
        }
        if values.ubiquitousItemIsUploading == true {
            return .uploading(nil)
        }
        if let status = values.ubiquitousItemDownloadingStatus {
            switch status {
            case .notDownloaded:
                return .cloudOnly
            case .current, .downloaded:
                return .materialized
            default:
                return .materialized
            }
        }
        if isUbiquitous {
            if values.ubiquitousItemIsUploaded == false {
                return .uploading(nil)
            }
            return .materialized
        }
        return nil
    }

    public static func cloudStorageProviderRoots() -> [(name: String, url: URL, isICloud: Bool)] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var result: [(name: String, url: URL, isICloud: Bool)] = []

        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        let hasICloudDrive = fm.fileExists(atPath: icloud.path)
        if hasICloudDrive {
            result.append(("iCloud Drive", icloud, true))
        }
        let cloudStorage = home.appendingPathComponent("Library/CloudStorage")
        if let items = try? fm.contentsOfDirectory(at: cloudStorage, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for item in items {
                let lowerName = item.lastPathComponent.lowercased()
                if hasICloudDrive && (lowerName.contains("iclouddrive") || lowerName.contains("icloud")) {
                    continue
                }
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                if isDir {
                    result.append((item.lastPathComponent, item, false))
                }
            }
        }
        return result
    }

    public static func materializeCloudItem(at url: URL) throws {
        try FileManager.default.startDownloadingUbiquitousItem(at: url)
    }

    public static func evictCloudItem(at url: URL) throws {
        try FileManager.default.evictUbiquitousItem(at: url)
    }

    // MARK: - 替身/原身解析、锁定属性与废纸篓管理

    public static func isAliasFile(at url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let vals = try? url.resourceValues(forKeys: [.isAliasFileKey, .isSymbolicLinkKey])
        return (vals?.isAliasFile == true) && (vals?.isSymbolicLink != true)
    }

    public static func resolveOriginalURL(for url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        let fm = FileManager.default
        let vals = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey])
        let stdSource = url.standardizedFileURL.path

        if vals?.isSymbolicLink == true {
            if let destPath = try? fm.destinationOfSymbolicLink(atPath: url.path) {
                let rawTarget: URL
                if destPath.hasPrefix("/") {
                    rawTarget = URL(fileURLWithPath: destPath)
                } else {
                    rawTarget = url.deletingLastPathComponent().appendingPathComponent(destPath)
                }
                let resolved = rawTarget.standardizedFileURL
                if resolved.path != stdSource {
                    return resolved
                }
            }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            if resolved.path != stdSource {
                return resolved
            }
        }

        if vals?.isAliasFile == true {
            if let resolved = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]) {
                let std = resolved.standardizedFileURL
                if std.path != stdSource {
                    return std
                }
            }
        }

        return nil
    }

    public static func isLocked(at url: URL) -> Bool {
        guard url.isFileURL else { return false }
        return (try? url.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable) == true
    }

    public static func setLocked(_ locked: Bool, for urls: [URL]) -> OpResult {
        var failures: [String] = []
        for url in urls where url.isFileURL {
            do {
                var vals = URLResourceValues()
                vals.isUserImmutable = locked
                var mutableURL = url
                try mutableURL.setResourceValues(vals)
            } catch {
                failures.append("\(url.lastPathComponent)：\(UserFacingErrorMapper.map(error).message)")
            }
        }
        return failures.isEmpty ? .success(()) : .failure(FileOpError(message: failures.joined(separator: "\n")))
    }

    public static func defaultTrashURL() -> URL {
        FileManager.default.urls(for: .trashDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
    }

    public static func isTrashDirectory(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        return url.standardizedFileURL.path == defaultTrashURL().standardizedFileURL.path
    }

    /// O(1) 探测废纸篓是否含非空项目（跳过 `.` / `..` / `.DS_Store`），避免主线程菜单校验时全量遍历大废纸篓。
    public static func hasTrashItems(in trashURL: URL? = nil) -> Bool {
        let target = trashURL ?? defaultTrashURL()
        guard let dir = opendir(target.path) else { return false }
        defer { closedir(dir) }
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            if name != "." && name != ".." && name != ".DS_Store" {
                return true
            }
        }
        return false
    }

    public static func trashContents(in trashURL: URL? = nil) -> [URL] {
        let target = trashURL ?? defaultTrashURL()
        let items =
            (try? FileManager.default.contentsOfDirectory(
                at: target,
                includingPropertiesForKeys: nil,
                options: []
            )) ?? []
        return items.filter { $0.lastPathComponent != ".DS_Store" }
    }

    public enum FinderPutBackStatus: Sendable, Equatable {
        case restored
        case automationDenied
        case failed(String)
    }

    public struct PutBackResult: Sendable {
        public let restoredPairs: [(from: URL, to: URL)]
        public let finderRestoredURLs: [URL]
        public let skippedURLs: [URL]
        public let automationDenied: Bool
        public let failures: [String]

        public var totalRestoredCount: Int { restoredPairs.count + finderRestoredURLs.count }

        public init(
            restoredPairs: [(from: URL, to: URL)],
            finderRestoredURLs: [URL],
            skippedURLs: [URL],
            automationDenied: Bool,
            failures: [String]
        ) {
            self.restoredPairs = restoredPairs
            self.finderRestoredURLs = finderRestoredURLs
            self.skippedURLs = skippedURLs
            self.automationDenied = automationDenied
            self.failures = failures
        }
    }

    /// 将废纸篓中的项目放回原处：优先查询 `TransactionJournal` 直接移动恢复，缺失记录时回退到访达 AppleEvent。
    public static func putBackTrashItems(
        _ urls: [URL],
        journal: TransactionJournal?,
        conflictPolicy: ConflictPolicy = .keepBoth,
        finderFallback: ((URL) -> FinderPutBackStatus)? = nil
    ) -> PutBackResult {
        let fm = FileManager.default
        var restoredPairs: [(from: URL, to: URL)] = []
        var finderRestoredURLs: [URL] = []
        var skippedURLs: [URL] = []
        var automationDenied = false
        var failures: [String] = []
        let fallback = finderFallback ?? putBackViaFinderAppleEvent

        for trashedURL in urls {
            guard trashedURL.isFileURL else { continue }
            guard itemExistsAtPath(trashedURL.path, fm: fm) else {
                failures.append(
                    formatItemFailure(
                        name: trashedURL.lastPathComponent,
                        reason: GotooL10n.text("fileOp.error.trashItemNotFound", defaultValue: "Item not found in Trash")
                    )
                )
                continue
            }

            if let record = try? journal?.lookupOriginalPath(forTrashedPath: trashedURL.path) {
                let originalURL = URL(fileURLWithPath: record.srcPath)
                let parentDir = originalURL.deletingLastPathComponent()
                do {
                    try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                    let effectivePolicy: ConflictPolicy =
                        itemExistsAtPath(originalURL.path, fm: fm)
                        ? ConditionalConflictEvaluator.resolve(policy: conflictPolicy, sourceURL: trashedURL, existingURL: originalURL)
                        : conflictPolicy
                    guard
                        let target = resolveTarget(
                            destination: parentDir,
                            name: originalURL.lastPathComponent,
                            policy: effectivePolicy,
                            source: trashedURL,
                            fm: fm
                        )
                    else {
                        skippedURLs.append(trashedURL)
                        continue
                    }
                    if (effectivePolicy == .overwrite || effectivePolicy == .resume) && itemExistsAtPath(target.path, fm: fm) {
                        let backup = atomicTempURL(nextTo: target)
                        try fm.moveItem(at: target, to: backup)
                        do {
                            try fm.moveItem(at: trashedURL, to: target)
                            try? fm.removeItem(at: backup)
                        } catch {
                            try? fm.moveItem(at: backup, to: target)
                            throw error
                        }
                    } else {
                        try fm.moveItem(at: trashedURL, to: target)
                    }
                    try? journal?.markOperationRolledBack(opID: record.opID)
                    restoredPairs.append((from: trashedURL, to: target))
                } catch {
                    failures.append(
                        formatItemFailure(
                            name: trashedURL.lastPathComponent,
                            reason: UserFacingErrorMapper.map(error).inlineSummary
                        )
                    )
                }
            } else {
                switch fallback(trashedURL) {
                case .restored:
                    finderRestoredURLs.append(trashedURL)
                case .automationDenied:
                    automationDenied = true
                case .failed(let message):
                    failures.append(formatItemFailure(name: trashedURL.lastPathComponent, reason: message))
                }
            }
        }

        return PutBackResult(
            restoredPairs: restoredPairs,
            finderRestoredURLs: finderRestoredURLs,
            skippedURLs: skippedURLs,
            automationDenied: automationDenied,
            failures: failures
        )
    }

    /// 构建通过访达 AppleEvent 将废纸篓项目放回原处的脚本；拒绝包含控制字符或 Unicode 行分隔符的路径。
    public static func buildFinderPutBackAppleScript(for url: URL) -> String? {
        guard url.isFileURL else { return nil }
        let path = url.path
        let hasControlChars = path.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F || scalar.value == 0x2028 || scalar.value == 0x2029
        }
        guard !hasControlChars, !url.absoluteString.localizedCaseInsensitiveContains("%00") else { return nil }
        let escapedPath =
            path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
            set targetItem to POSIX file "\(escapedPath)" as alias
            tell application "Finder"
                activate
                reveal targetItem
            end tell
            tell application "System Events"
                tell process "Finder"
                    keystroke (character id 8) using command down
                end tell
            end tell
            """
    }

    private static func putBackViaFinderAppleEvent(_ url: URL) -> FinderPutBackStatus {
        guard let source = buildFinderPutBackAppleScript(for: url) else {
            return .failed(
                GotooL10n.text(
                    "fileOp.error.putBackControlChars",
                    defaultValue: "Path contains unsupported control characters and cannot be put back via Finder"
                )
            )
        }
        guard let script = NSAppleScript(source: source) else {
            return .failed(
                GotooL10n.text("fileOp.error.putBackScriptFailed", defaultValue: "Unable to build Finder Put Back script")
            )
        }
        var errorDict: NSDictionary?
        script.executeAndReturnError(&errorDict)
        if let errorDict {
            let errorNumber = (errorDict[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
            if errorNumber == -1743 || errorNumber == -1744 {
                return .automationDenied
            }
            let message =
                (errorDict[NSAppleScript.errorMessage] as? String)
                ?? String(
                    format: GotooL10n.text("fileOp.error.putBackFailedCode", defaultValue: "Finder Put Back failed (error code %lld)"),
                    Int64(errorNumber)
                )
            return .failed(message)
        }
        return .restored
    }

    public enum FinderTrashStatus: Sendable, Equatable {
        case trashed
        case automationDenied
        case failed(String)
    }

    /// 构建通过访达 AppleEvent 将项目移到废纸篓的脚本；拒绝包含控制字符或 Unicode 行分隔符的路径。
    public static func buildFinderTrashAppleScript(for urls: [URL]) -> String? {
        guard !urls.isEmpty else { return nil }
        var itemExpressions: [String] = []
        itemExpressions.reserveCapacity(urls.count)
        for url in urls {
            guard url.isFileURL else { return nil }
            let path = url.path
            let hasControlChars = path.unicodeScalars.contains { scalar in
                scalar.value < 0x20 || scalar.value == 0x7F || scalar.value == 0x2028 || scalar.value == 0x2029
            }
            guard !hasControlChars, !url.absoluteString.localizedCaseInsensitiveContains("%00") else {
                return nil
            }
            let escapedPath =
                path
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            itemExpressions.append("POSIX file \"\(escapedPath)\" as alias")
        }
        let listBody = itemExpressions.joined(separator: ", ")
        return """
            set targetItems to {\(listBody)}
            tell application "Finder"
                delete targetItems
            end tell
            """
    }

    public static func trashViaFinderAppleEvent(
        _ urls: [URL],
        scriptExecutor: ((String) -> [AnyHashable: Any]?)? = nil
    ) -> FinderTrashStatus {
        guard let source = buildFinderTrashAppleScript(for: urls) else {
            return .failed(
                GotooL10n.text(
                    "fileOp.error.finderTrashControlChars",
                    defaultValue: "Path contains unsupported control characters and cannot be moved to Trash via Finder"
                )
            )
        }
        let errorDict: [AnyHashable: Any]?
        if let scriptExecutor {
            errorDict = scriptExecutor(source)
        } else {
            guard let script = NSAppleScript(source: source) else {
                return .failed(
                    GotooL10n.text(
                        "fileOp.error.finderTrashScriptFailed",
                        defaultValue: "Unable to build Finder Move to Trash script"
                    )
                )
            }
            var rawError: NSDictionary?
            script.executeAndReturnError(&rawError)
            errorDict = rawError as? [AnyHashable: Any]
        }
        if let errorDict {
            let errorNumber = (errorDict[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
            if errorNumber == -1743 || errorNumber == -1744 {
                return .automationDenied
            }
            let message =
                (errorDict[NSAppleScript.errorMessage] as? String)
                ?? String(
                    format: GotooL10n.text(
                        "fileOp.error.finderTrashFailedCode",
                        defaultValue: "Move to Trash via Finder failed (error code %lld)"
                    ),
                    Int64(errorNumber)
                )
            return .failed(message)
        }
        return .trashed
    }

    public static func emptyTrash(in trashURL: URL? = nil) -> Result<Int, FileOpError> {
        let target = trashURL ?? defaultTrashURL()
        let fm = FileManager.default
        let items: [URL]
        do {
            items = try fm.contentsOfDirectory(at: target, includingPropertiesForKeys: nil, options: [])
        } catch {
            return .failure(FileOpError.from(error))
        }
        var removedCount = 0
        var firstError: String?
        for item in items {
            do {
                try fm.removeItem(at: item)
                if item.lastPathComponent != ".DS_Store" {
                    removedCount += 1
                }
            } catch {
                if firstError == nil {
                    firstError = formatItemFailure(name: item.lastPathComponent, reason: UserFacingErrorMapper.map(error).message)
                }
            }
        }
        if let firstError {
            return .failure(FileOpError(message: firstError))
        }
        return .success(removedCount)
    }

    // MARK: - 冲突与命名辅助

    public static func resolveTarget(
        destination: URL,
        name: String,
        policy: ConflictPolicy,
        source: URL? = nil,
        fm: FileManager = .default
    ) -> URL? {
        let candidate = destination.appendingPathComponent(name)
        if !itemExistsAtPath(candidate.path, fm: fm) {
            return candidate
        }
        let effectivePolicy: ConflictPolicy
        if policy.isConditional {
            if let source {
                effectivePolicy = ConditionalConflictEvaluator.resolve(
                    policy: policy,
                    sourceURL: source,
                    existingURL: candidate
                )
            } else {
                effectivePolicy = .skip
            }
        } else {
            effectivePolicy = policy
        }
        switch effectivePolicy {
        case .keepBoth:
            return uniqueTarget(destination, name, fm)
        case .overwrite, .resume:
            return candidate
        case .skip:
            return nil
        case .merge:
            return candidate
        case .overwriteIfNewer, .overwriteIfDifferentSize, .overwriteIfLarger:
            return nil
        }
    }

    public static func sanitizedSinglePathComponent(_ raw: String) -> String {
        let withoutNul = raw.replacingOccurrences(of: "\0", with: "")
        let slashAndWhitespace = CharacterSet(charactersIn: "/\\").union(.whitespacesAndNewlines)
        let core = withoutNul.trimmingCharacters(in: slashAndWhitespace)
        if core.isEmpty || core == "." || core == ".." {
            return "untitled"
        }
        let replaced =
            withoutNul
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if replaced.isEmpty || replaced == "." || replaced == ".." {
            return "untitled"
        }
        return replaced
    }

    internal static func canonicalizedPathPreservingMissingTail(_ url: URL, fm: FileManager = .default) -> URL {
        var current = url.standardizedFileURL
        var remainingHops = 8
        while remainingHops > 0 {
            var tail: [String] = []
            var cursor = current
            while cursor.path != "/" && !fm.fileExists(atPath: cursor.path)
                && (try? fm.destinationOfSymbolicLink(atPath: cursor.path)) == nil
            {
                let name = cursor.lastPathComponent
                if name.isEmpty || name == "/" { break }
                tail.append(name)
                cursor = cursor.deletingLastPathComponent()
            }
            if !fm.fileExists(atPath: cursor.path),
                let rawTarget = try? fm.destinationOfSymbolicLink(atPath: cursor.path)
            {
                let parent = cursor.deletingLastPathComponent()
                var redirected =
                    rawTarget.hasPrefix("/")
                    ? URL(fileURLWithPath: rawTarget)
                    : parent.appendingPathComponent(rawTarget)
                for component in tail.reversed() {
                    redirected.appendPathComponent(component, isDirectory: false)
                }
                current = redirected.standardizedFileURL
                remainingHops -= 1
                continue
            }
            var resolved = cursor.resolvingSymlinksInPath().standardizedFileURL
            for component in tail.reversed() {
                resolved.appendPathComponent(component, isDirectory: false)
            }
            return resolved.standardizedFileURL
        }
        return current.standardizedFileURL
    }

    public static func isStrictlyContained(_ candidate: URL, in directory: URL) -> Bool {
        let resolvedDir = canonicalizedPathPreservingMissingTail(directory).path
        let resolvedCandidateURL = canonicalizedPathPreservingMissingTail(candidate)
        let resolvedCandidate = resolvedCandidateURL.path
        let resolvedParent = resolvedCandidateURL.deletingLastPathComponent().path
        let dirPrefix = resolvedDir.hasSuffix("/") ? resolvedDir : resolvedDir + "/"
        return resolvedParent == resolvedDir && resolvedCandidate.hasPrefix(dirPrefix) && resolvedCandidate != resolvedDir
    }

    public static func uniqueTarget(_ dest: URL, _ name: String, _ fm: FileManager = .default) -> URL {
        var safeName = sanitizedSinglePathComponent(name)
        var candidate = dest.appendingPathComponent(safeName, isDirectory: false)
        if !isStrictlyContained(candidate, in: dest) {
            safeName = "untitled"
            candidate = dest.appendingPathComponent(safeName, isDirectory: false)
        }
        let ext = (safeName as NSString).pathExtension
        let base = ext.isEmpty ? safeName : (safeName as NSString).deletingPathExtension
        if !itemExistsAtPath(candidate.path, fm: fm) && isStrictlyContained(candidate, in: dest) {
            return candidate
        }
        var i = 1
        while true {
            let alt = "\(base) \(i)" + (ext.isEmpty ? "" : ".\(ext)")
            let url = dest.appendingPathComponent(alt, isDirectory: false)
            if !itemExistsAtPath(url.path, fm: fm) && isStrictlyContained(url, in: dest) {
                return url
            }
            i += 1
        }
    }

    private static func formatItemFailure(name: String, reason: String) -> String {
        String(format: GotooL10n.text("fileOp.error.itemFailure", defaultValue: "%@: %@"), name, reason)
    }

    public static func uniqueCopyName(_ dest: URL, _ name: String, _ fm: FileManager = .default) -> URL {
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        let copySuffix = GotooL10n.text("fileService.copySuffix", defaultValue: "copy")
        let firstAlt = "\(base) \(copySuffix)" + (ext.isEmpty ? "" : ".\(ext)")
        let firstURL = dest.appendingPathComponent(firstAlt)
        if !itemExistsAtPath(firstURL.path, fm: fm) { return firstURL }
        var i = 2
        while true {
            let alt = "\(base) \(copySuffix) \(i)" + (ext.isEmpty ? "" : ".\(ext)")
            let url = dest.appendingPathComponent(alt)
            if !itemExistsAtPath(url.path, fm: fm) { return url }
            i += 1
        }
    }
}

private final class GlobRegexCache: Sendable {
    private struct CacheKey: Hashable, Sendable {
        let pattern: String
        let caseSensitive: Bool
    }

    private struct State {
        var entries: [CacheKey: NSRegularExpression] = [:]
        var order: [CacheKey] = []
    }

    private let maxEntries = 512
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    func regex(for trimmedPattern: String, caseSensitive: Bool = false) -> NSRegularExpression? {
        let key = CacheKey(pattern: trimmedPattern, caseSensitive: caseSensitive)
        if let cached = state.withLockUnchecked({ $0.entries[key] }) {
            return cached
        }
        var regex = "^"
        for ch in trimmedPattern {
            switch ch {
            case "*": regex += ".*"
            case "?": regex += "."
            default: regex += NSRegularExpression.escapedPattern(for: String(ch))
            }
        }
        regex += "$"
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        guard let compiled = try? NSRegularExpression(pattern: regex, options: options) else {
            return nil
        }
        let maxEntries = self.maxEntries
        state.withLockUnchecked { state in
            if state.entries[key] == nil {
                if state.order.count >= maxEntries, let oldest = state.order.first {
                    state.order.removeFirst()
                    state.entries.removeValue(forKey: oldest)
                }
                state.entries[key] = compiled
                state.order.append(key)
            }
        }
        return compiled
    }
}

public struct FolderNoteBadgeState: Equatable, Hashable, Sendable {
    public let hasNote: Bool
    public let color: TabTintColor?

    public static let none = FolderNoteBadgeState(hasNote: false, color: nil)

    public init(hasNote: Bool, color: TabTintColor? = nil) {
        self.hasNote = hasNote
        self.color = color
    }
}

/// Lightweight thread-safe cache for local folder note indicator badges across List, Icon, and Column views.
public final class FolderNoteBadgeCache: Sendable {
    public static let shared = FolderNoteBadgeCache()

    private struct State: Sendable {
        var entries: [String: FolderNoteBadgeState] = [:]
        var order: [String] = []
    }

    private let maxEntries: Int
    private let cache = OSAllocatedUnfairLock(initialState: State())

    public init(maxEntries: Int = 2048) {
        self.maxEntries = max(1, maxEntries)
    }

    /// Fast zero-I/O eligibility check: local non-package, non-symlink, non-archive, non-cloud-only directories only.
    public static func isEligible(entry: FileEntry) -> Bool {
        FolderAppearanceService.isLocalFolderCandidate(entry) && !ArchiveLocationURL.isArchiveURL(entry.url)
    }

    public static func probeBadgeState(for url: URL) -> FolderNoteBadgeState {
        FileService.probeFolderNoteBadgeState(for: url)
    }

    private static func cacheKey(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    public func cachedBadgeState(for url: URL) -> FolderNoteBadgeState? {
        guard url.isFileURL, !ArchiveLocationURL.isArchiveURL(url) else { return .none }
        let key = Self.cacheKey(for: url)
        return cache.withLock { $0.entries[key] }
    }

    public func badgeState(for entry: FileEntry) async -> FolderNoteBadgeState {
        guard Self.isEligible(entry: entry) else { return .none }
        return await badgeState(for: entry.url)
    }

    public func badgeState(for url: URL) async -> FolderNoteBadgeState {
        guard url.isFileURL, !ArchiveLocationURL.isArchiveURL(url) else { return .none }
        if let cached = cachedBadgeState(for: url) {
            return cached
        }
        let targetURL = url.standardizedFileURL
        let probed = await Task.detached(priority: .utility) {
            Self.probeBadgeState(for: targetURL)
        }.value
        if !Task.isCancelled {
            setCachedState(probed, for: targetURL)
        }
        return probed
    }

    public func setCachedState(_ state: FolderNoteBadgeState, for url: URL) {
        guard url.isFileURL, !ArchiveLocationURL.isArchiveURL(url) else { return }
        let key = Self.cacheKey(for: url)
        let maxEntries = self.maxEntries
        cache.withLock { cacheState in
            if cacheState.entries[key] == nil {
                if cacheState.order.count >= maxEntries, let oldest = cacheState.order.first {
                    cacheState.order.removeFirst()
                    cacheState.entries.removeValue(forKey: oldest)
                }
                cacheState.order.append(key)
            }
            cacheState.entries[key] = state
        }
    }

    public func invalidate(url: URL) {
        guard url.isFileURL else { return }
        let key = Self.cacheKey(for: url)
        cache.withLock { cacheState in
            if cacheState.entries.removeValue(forKey: key) != nil {
                cacheState.order.removeAll { $0 == key }
            }
        }
    }

    public func invalidate(urls: [URL]) {
        let keys = Set(urls.filter(\.isFileURL).map(Self.cacheKey(for:)))
        guard !keys.isEmpty else { return }
        cache.withLock { cacheState in
            for key in keys {
                cacheState.entries.removeValue(forKey: key)
            }
            cacheState.order.removeAll { keys.contains($0) }
        }
    }

    public func clear() {
        cache.withLock { cacheState in
            cacheState.entries.removeAll(keepingCapacity: false)
            cacheState.order.removeAll(keepingCapacity: false)
        }
    }
}

private extension Digest {
    var hexString: String {
        self.map { String(format: "%02x", $0) }.joined()
    }
}
