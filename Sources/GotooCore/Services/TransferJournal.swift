import Foundation
import os

/// Serializable transfer kind with stable ASCII raw values for disk persistence.
public enum PersistedTransferKind: String, Codable, Equatable, Hashable, Sendable {
    case copy
    case move
    case compress
    case extract
    case download
    case upload
    case split
    case combine

    public init(kind: TaskQueue.Kind) {
        switch kind {
        case .copy: self = .copy
        case .move: self = .move
        case .compress: self = .compress
        case .extract: self = .extract
        case .download: self = .download
        case .upload: self = .upload
        case .split: self = .split
        case .combine: self = .combine
        }
    }

    public var taskKind: TaskQueue.Kind {
        switch self {
        case .copy: return .copy
        case .move: return .move
        case .compress: return .compress
        case .extract: return .extract
        case .download: return .download
        case .upload: return .upload
        case .split: return .split
        case .combine: return .combine
        }
    }
}

/// Serializable transfer state for persisted queue records.
public enum PersistedTransferState: String, Codable, Equatable, Hashable, Sendable {
    case waiting
    case running
    case paused
    case failed
}

/// Serializable conflict policy with stable ASCII raw values.
public enum PersistedConflictPolicy: String, Codable, Equatable, Hashable, Sendable {
    case keepBoth
    case overwrite
    case resume
    case skip
    case merge
    case overwriteIfNewer
    case overwriteIfDifferentSize
    case overwriteIfLarger

    public init(policy: ConflictPolicy) {
        switch policy {
        case .keepBoth: self = .keepBoth
        case .overwrite: self = .overwrite
        case .resume: self = .resume
        case .skip: self = .skip
        case .merge: self = .merge
        case .overwriteIfNewer: self = .overwriteIfNewer
        case .overwriteIfDifferentSize: self = .overwriteIfDifferentSize
        case .overwriteIfLarger: self = .overwriteIfLarger
        }
    }

    public var conflictPolicy: ConflictPolicy {
        switch self {
        case .keepBoth: return .keepBoth
        case .overwrite: return .overwrite
        case .resume: return .resume
        case .skip: return .skip
        case .merge: return .merge
        case .overwriteIfNewer: return .overwriteIfNewer
        case .overwriteIfDifferentSize: return .overwriteIfDifferentSize
        case .overwriteIfLarger: return .overwriteIfLarger
        }
    }
}

/// Serializable archive format with stable ASCII raw values.
public enum PersistedArchiveFormat: String, Codable, Equatable, Hashable, Sendable {
    case zip
    case sevenZ
    case tarGz
    case tarBz2
    case tarXz

    public init(format: ArchiveFormat) {
        switch format {
        case .zip: self = .zip
        case .sevenZ: self = .sevenZ
        case .tarGz: self = .tarGz
        case .tarBz2: self = .tarBz2
        case .tarXz: self = .tarXz
        }
    }

    public var archiveFormat: ArchiveFormat {
        switch self {
        case .zip: return .zip
        case .sevenZ: return .sevenZ
        case .tarGz: return .tarGz
        case .tarBz2: return .tarBz2
        case .tarXz: return .tarXz
        }
    }
}

/// Identifies the remote backend type for rehydrating remote transfers without storing credentials.
public enum PersistedRemoteTargetKind: String, Codable, Equatable, Hashable, Sendable {
    case serverDownload
    case serverUpload
    case cloudDownload
    case cloudUpload
}

/// Serializable specification of a queued, paused, or failed transfer.
/// Never stores plaintext server passwords, OAuth tokens, or archive passwords.
public struct PersistedTransferSpec: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var kind: PersistedTransferKind
    public var title: String
    public var sourcePaths: [String]
    public var destinationPath: String
    public var conflictPolicy: PersistedConflictPolicy
    public var archiveFormat: PersistedArchiveFormat?
    public var archiveName: String?
    public var archiveCompressionLevel: ArchiveCompressionLevel?
    public var archiveEncryptionMethod: ArchiveEncryptionMethod?
    public var archiveEncryptFileNames: Bool?
    public var archiveSplitVolumeSizeMB: Int?
    public var extractToSeparateSubfolders: Bool?
    public var excludePatterns: [String]
    public var remoteServerID: UUID?
    public var cloudAccountID: UUID?
    public var remoteTargetKind: PersistedRemoteTargetKind?
    public var remoteSourcePaths: [String]
    public var remoteDestinationPath: String?
    public var isRemoteDirectory: Bool
    public var resumeExisting: Bool
    public var requiresKeychainPassword: Bool
    public var remoteFilename: String?
    public var remoteMimeType: String?
    public var state: PersistedTransferState
    public var failureMessage: String?
    public var retryCount: Int
    public var errorEntries: [TaskQueue.TaskErrorEntry]
    public var bytesCompleted: Int64
    public var bytesTotal: Int64
    public var createdAt: Date
    public var updatedAt: Date

    public var isRemote: Bool {
        remoteServerID != nil || cloudAccountID != nil || remoteTargetKind != nil
    }

    public var resolvedArchiveCreationOptions: ArchiveCreationOptions {
        ArchiveCreationOptions(
            format: archiveFormat?.archiveFormat ?? .zip,
            compressionLevel: archiveCompressionLevel ?? .normal,
            encryptionMethod: archiveEncryptionMethod ?? .none,
            encryptFileNames: archiveEncryptFileNames ?? false,
            splitVolumeSizeMB: archiveSplitVolumeSizeMB
        )
    }

    public init(
        id: UUID = UUID(),
        kind: PersistedTransferKind,
        title: String,
        sourcePaths: [String] = [],
        destinationPath: String,
        conflictPolicy: PersistedConflictPolicy = .keepBoth,
        archiveFormat: PersistedArchiveFormat? = nil,
        archiveName: String? = nil,
        archiveCompressionLevel: ArchiveCompressionLevel? = nil,
        archiveEncryptionMethod: ArchiveEncryptionMethod? = nil,
        archiveEncryptFileNames: Bool? = nil,
        archiveSplitVolumeSizeMB: Int? = nil,
        extractToSeparateSubfolders: Bool? = nil,
        excludePatterns: [String] = [],
        remoteServerID: UUID? = nil,
        cloudAccountID: UUID? = nil,
        remoteTargetKind: PersistedRemoteTargetKind? = nil,
        remoteSourcePaths: [String] = [],
        remoteDestinationPath: String? = nil,
        isRemoteDirectory: Bool = false,
        resumeExisting: Bool = false,
        requiresKeychainPassword: Bool = false,
        remoteFilename: String? = nil,
        remoteMimeType: String? = nil,
        state: PersistedTransferState = .waiting,
        failureMessage: String? = nil,
        retryCount: Int = 0,
        errorEntries: [TaskQueue.TaskErrorEntry] = [],
        bytesCompleted: Int64 = 0,
        bytesTotal: Int64 = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.sourcePaths = sourcePaths
        self.destinationPath = destinationPath
        self.conflictPolicy = conflictPolicy
        self.archiveFormat = archiveFormat
        self.archiveName = archiveName
        self.archiveCompressionLevel = archiveCompressionLevel
        self.archiveEncryptionMethod = archiveEncryptionMethod
        self.archiveEncryptFileNames = archiveEncryptFileNames
        if let split = archiveSplitVolumeSizeMB, split > 0 {
            self.archiveSplitVolumeSizeMB = split
        } else {
            self.archiveSplitVolumeSizeMB = nil
        }
        self.extractToSeparateSubfolders = extractToSeparateSubfolders
        self.excludePatterns = excludePatterns
        self.remoteServerID = remoteServerID
        self.cloudAccountID = cloudAccountID
        self.remoteTargetKind = remoteTargetKind
        self.remoteSourcePaths = remoteSourcePaths
        self.remoteDestinationPath = remoteDestinationPath
        self.isRemoteDirectory = isRemoteDirectory
        self.resumeExisting = resumeExisting
        self.requiresKeychainPassword = requiresKeychainPassword
        self.remoteFilename = remoteFilename
        self.remoteMimeType = remoteMimeType
        self.state = state
        self.failureMessage = failureMessage
        self.retryCount = max(0, retryCount)
        self.errorEntries = errorEntries
        self.bytesCompleted = max(0, bytesCompleted)
        self.bytesTotal = max(0, bytesTotal)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(PersistedTransferKind.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        sourcePaths = try c.decodeIfPresent([String].self, forKey: .sourcePaths) ?? []
        destinationPath = try c.decode(String.self, forKey: .destinationPath)
        conflictPolicy = try c.decodeIfPresent(PersistedConflictPolicy.self, forKey: .conflictPolicy) ?? .keepBoth
        archiveFormat = try c.decodeIfPresent(PersistedArchiveFormat.self, forKey: .archiveFormat)
        archiveName = try c.decodeIfPresent(String.self, forKey: .archiveName)
        archiveCompressionLevel = try c.decodeIfPresent(ArchiveCompressionLevel.self, forKey: .archiveCompressionLevel)
        archiveEncryptionMethod = try c.decodeIfPresent(ArchiveEncryptionMethod.self, forKey: .archiveEncryptionMethod)
        archiveEncryptFileNames = try c.decodeIfPresent(Bool.self, forKey: .archiveEncryptFileNames)
        if let split = try c.decodeIfPresent(Int.self, forKey: .archiveSplitVolumeSizeMB), split > 0 {
            archiveSplitVolumeSizeMB = split
        } else {
            archiveSplitVolumeSizeMB = nil
        }
        extractToSeparateSubfolders = try c.decodeIfPresent(Bool.self, forKey: .extractToSeparateSubfolders)
        excludePatterns = try c.decodeIfPresent([String].self, forKey: .excludePatterns) ?? []
        remoteServerID = try c.decodeIfPresent(UUID.self, forKey: .remoteServerID)
        cloudAccountID = try c.decodeIfPresent(UUID.self, forKey: .cloudAccountID)
        remoteTargetKind = try c.decodeIfPresent(PersistedRemoteTargetKind.self, forKey: .remoteTargetKind)
        remoteSourcePaths = try c.decodeIfPresent([String].self, forKey: .remoteSourcePaths) ?? []
        remoteDestinationPath = try c.decodeIfPresent(String.self, forKey: .remoteDestinationPath)
        isRemoteDirectory = try c.decodeIfPresent(Bool.self, forKey: .isRemoteDirectory) ?? false
        resumeExisting = try c.decodeIfPresent(Bool.self, forKey: .resumeExisting) ?? false
        requiresKeychainPassword = try c.decodeIfPresent(Bool.self, forKey: .requiresKeychainPassword) ?? false
        remoteFilename = try c.decodeIfPresent(String.self, forKey: .remoteFilename)
        remoteMimeType = try c.decodeIfPresent(String.self, forKey: .remoteMimeType)
        state = try c.decodeIfPresent(PersistedTransferState.self, forKey: .state) ?? .paused
        failureMessage = try c.decodeIfPresent(String.self, forKey: .failureMessage)
        retryCount = max(0, try c.decodeIfPresent(Int.self, forKey: .retryCount) ?? 0)
        errorEntries = try c.decodeIfPresent([TaskQueue.TaskErrorEntry].self, forKey: .errorEntries) ?? []
        bytesCompleted = max(0, try c.decodeIfPresent(Int64.self, forKey: .bytesCompleted) ?? 0)
        bytesTotal = max(0, try c.decodeIfPresent(Int64.self, forKey: .bytesTotal) ?? 0)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }
}

public struct TransferJournalEnvelope: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var updatedAt: Date
    public var entries: [PersistedTransferSpec]

    public init(
        version: Int = TransferJournalEnvelope.currentVersion,
        updatedAt: Date = Date(),
        entries: [PersistedTransferSpec]
    ) {
        self.version = version
        self.updatedAt = updatedAt
        self.entries = entries
    }
}

public struct TransferJournalLoadResult: Equatable, Sendable {
    public let entries: [PersistedTransferSpec]
    public let didFailDecode: Bool
    public let backupURL: URL?
    public let errorDescription: String?

    public init(
        entries: [PersistedTransferSpec],
        didFailDecode: Bool = false,
        backupURL: URL? = nil,
        errorDescription: String? = nil
    ) {
        self.entries = entries
        self.didFailDecode = didFailDecode
        self.backupURL = backupURL
        self.errorDescription = errorDescription
    }
}

/// Atomic disk persistence for the transfer queue journal (`transfer-queue.json`).
/// All disk writes are serialized off the main actor on a dedicated `.utility` queue.
public enum TransferJournalStore {
    public static var defaultFileURL: URL {
        SettingsStore.defaultDirectory.appendingPathComponent("transfer-queue.json")
    }

    private final class CoalescedWriteState: Sendable {
        private struct PendingSnapshot: Sendable {
            let url: URL
            let entries: [PersistedTransferSpec]
        }

        private struct State: Sendable {
            var pendingByPath: [String: PendingSnapshot] = [:]
            var scheduledPaths: Set<String> = []
            var writeCountByPath: [String: Int] = [:]
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func enqueue(entries: [PersistedTransferSpec], for url: URL) -> (pathKey: String, shouldSchedule: Bool) {
            let key = url.standardizedFileURL.path
            return state.withLock { state in
                state.pendingByPath[key] = PendingSnapshot(url: url, entries: entries)
                let inserted = state.scheduledPaths.insert(key).inserted
                return (key, inserted)
            }
        }

        func takePending(for pathKey: String) -> (url: URL, entries: [PersistedTransferSpec])? {
            state.withLock { state in
                if let snapshot = state.pendingByPath.removeValue(forKey: pathKey) {
                    return (snapshot.url, snapshot.entries)
                }
                state.scheduledPaths.remove(pathKey)
                return nil
            }
        }

        func clearPending(for url: URL) {
            let key = url.standardizedFileURL.path
            state.withLock { state in
                state.pendingByPath[key] = nil
            }
        }

        func recordDiskWrite(for url: URL) {
            let key = url.standardizedFileURL.path
            state.withLock { state in
                state.writeCountByPath[key, default: 0] += 1
            }
        }

        func diskWriteCount(for url: URL) -> Int {
            let key = url.standardizedFileURL.path
            return state.withLock { state in
                state.writeCountByPath[key, default: 0]
            }
        }

        func resetDiskWriteCount(for url: URL) {
            let key = url.standardizedFileURL.path
            state.withLock { state in
                state.writeCountByPath[key] = nil
            }
        }
    }

    private static let ioQueue = DispatchQueue(label: "com.gotoo.transfer-journal.io", qos: .utility)
    private static let coalescedState = CoalescedWriteState()

    public static func saveAsync(_ entries: [PersistedTransferSpec], to url: URL = defaultFileURL) {
        let (pathKey, shouldSchedule) = coalescedState.enqueue(entries: entries, for: url)
        guard shouldSchedule else { return }
        ioQueue.async {
            drainCoalesced(pathKey: pathKey)
        }
    }

    @discardableResult
    public static func saveSync(_ entries: [PersistedTransferSpec], to url: URL = defaultFileURL) -> Bool {
        coalescedState.clearPending(for: url)
        return ioQueue.sync {
            coalescedState.clearPending(for: url)
            return saveLocked(entries, to: url)
        }
    }

    /// Waits for any previously enqueued async writes on the journal serial queue to finish.
    public static func flushPendingWrites() {
        ioQueue.sync {}
    }

    public static func diskWriteCountForTesting(for url: URL) -> Int {
        coalescedState.diskWriteCount(for: url)
    }

    public static func resetDiskWriteCountForTesting(for url: URL) {
        coalescedState.resetDiskWriteCount(for: url)
    }

    private static func drainCoalesced(pathKey: String) {
        while let snapshot = coalescedState.takePending(for: pathKey) {
            _ = saveLocked(snapshot.entries, to: snapshot.url)
        }
    }

    private static func saveLocked(_ entries: [PersistedTransferSpec], to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let envelope = TransferJournalEnvelope(updatedAt: Date(), entries: entries)
            let data = try encoder.encode(envelope)
            try data.write(to: url, options: .atomic)
            coalescedState.recordDiskWrite(for: url)
            return true
        } catch {
            return false
        }
    }

    public static func loadWithStatus(from url: URL = defaultFileURL, now: Date = Date()) -> TransferJournalLoadResult {
        ioQueue.sync {
            loadLocked(from: url, now: now)
        }
    }

    private static func loadLocked(from url: URL, now: Date) -> TransferJournalLoadResult {
        guard let data = try? Data(contentsOf: url) else {
            return TransferJournalLoadResult(entries: [])
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let envelope = try decoder.decode(TransferJournalEnvelope.self, from: data)
            return TransferJournalLoadResult(entries: envelope.entries)
        } catch {
            if let directEntries = try? decoder.decode([PersistedTransferSpec].self, from: data) {
                return TransferJournalLoadResult(entries: directEntries)
            }
            let backupURL = makeTimestampedBackupURL(for: url, now: now)
            var writtenBackupURL: URL?
            do {
                try data.write(to: backupURL, options: .atomic)
                writtenBackupURL = backupURL
            } catch {
                writtenBackupURL = nil
            }
            return TransferJournalLoadResult(
                entries: [],
                didFailDecode: true,
                backupURL: writtenBackupURL,
                errorDescription: error.localizedDescription
            )
        }
    }

    private static func makeTimestampedBackupURL(for url: URL, now: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: now)
        let dir = url.deletingLastPathComponent()
        let baseName = url.lastPathComponent
        let primary = dir.appendingPathComponent("\(baseName).\(timestamp).bak")
        if !FileManager.default.fileExists(atPath: primary.path) {
            return primary
        }
        let suffix = String(UUID().uuidString.prefix(6)).lowercased()
        return dir.appendingPathComponent("\(baseName).\(timestamp)-\(suffix).bak")
    }
}

/// Supported file formats for exporting transfer queue diagnostic logs.
public enum TransferLogExportFormat: String, CaseIterable, Sendable {
    case log
    case json

    public var fileExtension: String { rawValue }
}

public struct TransferLogExportRecord: Codable, Equatable, Sendable {
    public let id: UUID
    public let kind: String
    public let title: String
    public let state: String
    public let detailText: String
    public let destinationPath: String
    public let isRemoteTransfer: Bool
    public let progress: Double
    public let bytesCompleted: Int64
    public let bytesTotal: Int64
    public let retryCount: Int
    public let startedAt: Date?
    public let finishedAt: Date?
    public let activeDurationSeconds: TimeInterval?
    public let errorEntries: [TaskQueue.TaskErrorEntry]

    public init(
        id: UUID,
        kind: String,
        title: String,
        state: String,
        detailText: String,
        destinationPath: String,
        isRemoteTransfer: Bool,
        progress: Double,
        bytesCompleted: Int64,
        bytesTotal: Int64,
        retryCount: Int,
        startedAt: Date?,
        finishedAt: Date?,
        activeDurationSeconds: TimeInterval?,
        errorEntries: [TaskQueue.TaskErrorEntry]
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.state = state
        self.detailText = detailText
        self.destinationPath = destinationPath
        self.isRemoteTransfer = isRemoteTransfer
        self.progress = progress
        self.bytesCompleted = bytesCompleted
        self.bytesTotal = bytesTotal
        self.retryCount = retryCount
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.activeDurationSeconds = activeDurationSeconds
        self.errorEntries = errorEntries
    }
}

public struct TransferLogExportBundle: Codable, Equatable, Sendable {
    public let exportedAt: Date
    public let taskCount: Int
    public let tasks: [TransferLogExportRecord]

    public init(exportedAt: Date = Date(), tasks: [TransferLogExportRecord]) {
        self.exportedAt = exportedAt
        self.taskCount = tasks.count
        self.tasks = tasks
    }
}

public enum TransferLogExporter {
    public static func defaultFilename(format: TransferLogExportFormat, now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: now)
        return "gotoo-transfer-log-\(stamp).\(format.fileExtension)"
    }

    @MainActor
    public static func makeRecords(from tasks: [TaskQueue.TaskItem]) -> [TransferLogExportRecord] {
        tasks.map { task in
            let stateLabel: String
            switch task.state {
            case .waiting: stateLabel = "waiting"
            case .running: stateLabel = "running"
            case .paused: stateLabel = "paused"
            case .finished: stateLabel = "finished"
            case .cancelled: stateLabel = "cancelled"
            case .failed: stateLabel = "failed"
            }
            return TransferLogExportRecord(
                id: task.id,
                kind: PersistedTransferKind(kind: task.kind).rawValue,
                title: task.title,
                state: stateLabel,
                detailText: task.detailText,
                destinationPath: task.destination.isFileURL ? task.destination.path : task.destination.absoluteString,
                isRemoteTransfer: task.isRemoteTransfer,
                progress: task.progress,
                bytesCompleted: task.bytesCompleted,
                bytesTotal: task.bytesTotal,
                retryCount: task.retryCount,
                startedAt: task.startedAt,
                finishedAt: task.finishedAt,
                activeDurationSeconds: task.activeDurationSeconds,
                errorEntries: task.errorEntries
            )
        }
    }

    public static func formatPlainText(records: [TransferLogExportRecord], exportedAt: Date = Date()) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        var lines: [String] = [
            "Gotoo Transfer Queue Log",
            "Exported At: \(iso.string(from: exportedAt))",
            "Total Tasks: \(records.count)",
            String(repeating: "=", count: 60),
        ]

        for (index, record) in records.enumerated() {
            lines.append("[\(index + 1)] \(record.title)")
            lines.append("  ID: \(record.id.uuidString)")
            lines.append("  Kind: \(record.kind) | Remote: \(record.isRemoteTransfer ? "yes" : "no")")
            lines.append("  State: \(record.state) (\(record.detailText))")
            lines.append("  Destination: \(record.destinationPath)")
            lines.append("  Progress: \(Int((record.progress * 100).rounded()))% (\(record.bytesCompleted)/\(record.bytesTotal) bytes)")
            lines.append("  Retries: \(record.retryCount)")
            if let startedAt = record.startedAt {
                lines.append("  Started At: \(iso.string(from: startedAt))")
            }
            if let finishedAt = record.finishedAt {
                lines.append("  Finished At: \(iso.string(from: finishedAt))")
            }
            if let duration = record.activeDurationSeconds {
                lines.append(String(format: "  Active Duration: %.2fs", duration))
            }
            if !record.errorEntries.isEmpty {
                lines.append("  Errors (\(record.errorEntries.count)):")
                for entry in record.errorEntries {
                    let ts = iso.string(from: entry.timestamp)
                    if let sourcePath = entry.sourcePath, !sourcePath.isEmpty {
                        lines.append("    - [\(ts)] [\(entry.itemName)] \(entry.message) (source: \(sourcePath))")
                    } else {
                        lines.append("    - [\(ts)] [\(entry.itemName)] \(entry.message)")
                    }
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    public static func encodeJSON(records: [TransferLogExportRecord], exportedAt: Date = Date()) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let bundle = TransferLogExportBundle(exportedAt: exportedAt, tasks: records)
        return try encoder.encode(bundle)
    }

    public static func export(
        records: [TransferLogExportRecord],
        to url: URL,
        format: TransferLogExportFormat,
        exportedAt: Date = Date()
    ) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data: Data
        switch format {
        case .log:
            data = Data(formatPlainText(records: records, exportedAt: exportedAt).utf8)
        case .json:
            data = try encodeJSON(records: records, exportedAt: exportedAt)
        }
        try data.write(to: url, options: .atomic)
    }
}
