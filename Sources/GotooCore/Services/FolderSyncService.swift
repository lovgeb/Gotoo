import Darwin
import Foundation
import GotooAI
import os

// MARK: - 文件夹同步引擎（单向镜像 / 双向合并）

public enum FolderSyncMode: String, CaseIterable, LegacyRawValueDecodable {
    case updateRight
    case updateLeft
    case twoWay

    public static let legacyRawValues: [String: Self] = [
        "单向更新右侧": .updateRight,
        "单向更新左侧": .updateLeft,
        "双向合并同步": .twoWay,
    ]

    public var localizedTitle: String {
        switch self {
        case .updateRight: return GotooL10n.text("enum.folderSyncMode.updateRight", defaultValue: "Update Right")
        case .updateLeft: return GotooL10n.text("enum.folderSyncMode.updateLeft", defaultValue: "Update Left")
        case .twoWay: return GotooL10n.text("enum.folderSyncMode.twoWay", defaultValue: "Two-Way Sync")
        }
    }
}

public enum FolderSyncDiffStatus: String, CaseIterable, LegacyRawValueDecodable {
    case onlyLeft
    case onlyRight
    case leftNewer
    case rightNewer
    case sizeDiff
    case contentDiff
    case conflict

    public static let legacyRawValues: [String: Self] = [
        "仅左侧": .onlyLeft,
        "仅右侧": .onlyRight,
        "左侧较新": .leftNewer,
        "右侧较新": .rightNewer,
        "大小不同": .sizeDiff,
        "冲突": .conflict,
    ]

    public var localizedTitle: String {
        switch self {
        case .onlyLeft: return GotooL10n.text("enum.folderSyncDiffStatus.onlyLeft", defaultValue: "Left Only")
        case .onlyRight: return GotooL10n.text("enum.folderSyncDiffStatus.onlyRight", defaultValue: "Right Only")
        case .leftNewer: return GotooL10n.text("enum.folderSyncDiffStatus.leftNewer", defaultValue: "Left Newer")
        case .rightNewer: return GotooL10n.text("enum.folderSyncDiffStatus.rightNewer", defaultValue: "Right Newer")
        case .sizeDiff: return GotooL10n.text("enum.folderSyncDiffStatus.sizeDiff", defaultValue: "Size Differs")
        case .contentDiff: return GotooL10n.text("enum.folderSyncDiffStatus.contentDiff", defaultValue: "Content Differs")
        case .conflict: return GotooL10n.text("enum.folderSyncDiffStatus.conflict", defaultValue: "Conflict")
        }
    }
}

public enum FolderSyncAction: String, CaseIterable, LegacyRawValueDecodable {
    case copyToRight
    case copyToLeft
    case trashRight
    case trashLeft
    case skip

    public static let legacyRawValues: [String: Self] = [
        "→ 复制到右侧": .copyToRight,
        "← 复制到左侧": .copyToLeft,
        "移右侧到废纸篓": .trashRight,
        "移左侧到废纸篓": .trashLeft,
        "跳过": .skip,
    ]

    public var localizedTitle: String {
        switch self {
        case .copyToRight: return GotooL10n.text("enum.folderSyncAction.copyToRight", defaultValue: "→ Copy to Right")
        case .copyToLeft: return GotooL10n.text("enum.folderSyncAction.copyToLeft", defaultValue: "← Copy to Left")
        case .trashRight: return GotooL10n.text("enum.folderSyncAction.trashRight", defaultValue: "Move Right to Trash")
        case .trashLeft: return GotooL10n.text("enum.folderSyncAction.trashLeft", defaultValue: "Move Left to Trash")
        case .skip: return GotooL10n.text("enum.folderSyncAction.skip", defaultValue: "Skip")
        }
    }

    public func localizedTitle(
        leftDeletionBehavior: SyncEndpointDeletionBehavior,
        rightDeletionBehavior: SyncEndpointDeletionBehavior
    ) -> String {
        switch self {
        case .copyToRight, .copyToLeft, .skip:
            return localizedTitle
        case .trashRight:
            switch rightDeletionBehavior {
            case .localTrash:
                return GotooL10n.text("enum.folderSyncAction.trashRight", defaultValue: "Move Right to Trash")
            case .cloudTrash:
                return GotooL10n.text("enum.folderSyncAction.cloudTrashRight", defaultValue: "Move Right to Cloud Trash")
            case .permanentDelete:
                return GotooL10n.text("enum.folderSyncAction.permanentDeleteRight", defaultValue: "Permanently Delete Right")
            }
        case .trashLeft:
            switch leftDeletionBehavior {
            case .localTrash:
                return GotooL10n.text("enum.folderSyncAction.trashLeft", defaultValue: "Move Left to Trash")
            case .cloudTrash:
                return GotooL10n.text("enum.folderSyncAction.cloudTrashLeft", defaultValue: "Move Left to Cloud Trash")
            case .permanentDelete:
                return GotooL10n.text("enum.folderSyncAction.permanentDeleteLeft", defaultValue: "Permanently Delete Left")
            }
        }
    }
}

public struct FolderSyncOptions: Sendable {
    public var mode: FolderSyncMode
    public var includeHidden: Bool
    public var deleteExtraneous: Bool
    public var excludePatterns: [String]
    public var compareContentByHash: Bool
    public var useGlobalSkipRules: Bool
    public var skipRules: [TransferSkipRule]?

    public init(
        mode: FolderSyncMode = .updateRight,
        includeHidden: Bool = false,
        deleteExtraneous: Bool = false,
        excludePatterns: [String] = [".DS_Store", "*.tmp"],
        compareContentByHash: Bool = false,
        useGlobalSkipRules: Bool = true,
        skipRules: [TransferSkipRule]? = nil
    ) {
        self.mode = mode
        self.includeHidden = includeHidden
        self.deleteExtraneous = deleteExtraneous
        self.excludePatterns = excludePatterns
        self.compareContentByHash = compareContentByHash
        self.useGlobalSkipRules = useGlobalSkipRules
        self.skipRules = skipRules
    }

    public func effectiveSkipRules(for serverConfig: ServerConnectionConfig? = nil) -> [TransferSkipRule] {
        if let explicit = skipRules {
            return explicit.filter(\.isEnabled)
        }
        guard useGlobalSkipRules else { return [] }
        return TransferSkipRuleEngine.resolveActiveRules(for: serverConfig)
    }
}

public struct FolderSyncItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let relativePath: String
    public let status: FolderSyncDiffStatus
    public var action: FolderSyncAction
    public var isIncluded: Bool
    public let leftSize: Int64?
    public let rightSize: Int64?
    public let leftModified: Date?
    public let rightModified: Date?
    public let leftSnapshot: SyncFileSnapshot?
    public let rightSnapshot: SyncFileSnapshot?

    public init(
        id: String,
        relativePath: String,
        status: FolderSyncDiffStatus,
        action: FolderSyncAction,
        isIncluded: Bool,
        leftSize: Int64?,
        rightSize: Int64?,
        leftModified: Date?,
        rightModified: Date?,
        leftSnapshot: SyncFileSnapshot? = nil,
        rightSnapshot: SyncFileSnapshot? = nil
    ) {
        self.id = id
        self.relativePath = relativePath
        self.status = status
        self.action = action
        self.isIncluded = isIncluded
        self.leftSize = leftSize
        self.rightSize = rightSize
        self.leftModified = leftModified
        self.rightModified = rightModified
        self.leftSnapshot = leftSnapshot
        self.rightSnapshot = rightSnapshot
    }
}

public struct FolderSyncPlan: Sendable {
    public let items: [FolderSyncItem]
    public let leftSnapshots: [String: SyncFileSnapshot]
    public let rightSnapshots: [String: SyncFileSnapshot]
    public let skippedCount: Int

    public init(
        items: [FolderSyncItem],
        leftSnapshots: [String: SyncFileSnapshot] = [:],
        rightSnapshots: [String: SyncFileSnapshot] = [:],
        skippedCount: Int = 0
    ) {
        self.items = items
        self.leftSnapshots = leftSnapshots
        self.rightSnapshots = rightSnapshots
        self.skippedCount = skippedCount
    }
}

public struct FolderSyncProgress: Sendable, Equatable {
    public let completedCount: Int
    public let totalCount: Int
    public let activePath: String
    public let transferredBytes: Int64
    public let totalBytes: Int64

    public init(
        completedCount: Int,
        totalCount: Int,
        activePath: String,
        transferredBytes: Int64,
        totalBytes: Int64
    ) {
        self.completedCount = completedCount
        self.totalCount = totalCount
        self.activePath = activePath
        self.transferredBytes = transferredBytes
        self.totalBytes = totalBytes
    }
}

public struct FolderSyncExecutionResult: Sendable {
    public let succeeded: Int
    public let failed: Int
    public let cancelled: Bool
    public let errors: [String]
    public let transactionID: UUID?
    public let failedPaths: [String]

    public init(
        succeeded: Int,
        failed: Int,
        cancelled: Bool = false,
        errors: [String],
        transactionID: UUID?,
        failedPaths: [String] = []
    ) {
        self.succeeded = succeeded
        self.failed = failed
        self.cancelled = cancelled
        self.errors = errors
        self.transactionID = transactionID
        self.failedPaths = failedPaths
    }
}

public struct SyncFileSnapshot: Sendable, Hashable {
    public let size: Int64
    public let modified: Date
    public let remoteID: String?
    public let mimeType: String?
    public let remoteMD5: String?

    public init(
        size: Int64,
        modified: Date,
        remoteID: String? = nil,
        mimeType: String? = nil,
        remoteMD5: String? = nil
    ) {
        self.size = size
        self.modified = modified
        self.remoteID = remoteID
        self.mimeType = mimeType
        self.remoteMD5 = remoteMD5
    }
}

public actor SyncDirectoryCache {
    private var verifiedPaths: Set<String> = []
    private var inFlightPaths: [String: Task<Void, any Error>] = [:]
    private var resolvedFolderIDs: [String: String] = [:]
    private var inFlightFolderIDs: [String: Task<String, any Error>] = [:]
    private var cachedFolderFiles: [String: [String: String]] = [:]
    private var inFlightFolderListings: [String: Task<[String: String], any Error>] = [:]

    public init() {}

    public func unverifiedPaths(from paths: [String]) -> [String] {
        paths.filter { !verifiedPaths.contains($0) }
    }

    public func markVerified(_ paths: [String]) {
        for path in paths {
            verifiedPaths.insert(path)
        }
    }

    public func ensurePath(
        _ path: String,
        create: @escaping @Sendable () async throws -> Void
    ) async throws {
        if verifiedPaths.contains(path) {
            return
        }
        if let existingTask = inFlightPaths[path] {
            try await existingTask.value
            return
        }
        let task = Task<Void, any Error> {
            try await create()
        }
        inFlightPaths[path] = task
        do {
            try await task.value
            verifiedPaths.insert(path)
            inFlightPaths.removeValue(forKey: path)
        } catch {
            inFlightPaths.removeValue(forKey: path)
            throw error
        }
    }

    public func resolveFolderID(
        for key: String,
        resolve: @escaping @Sendable () async throws -> String
    ) async throws -> String {
        if let cached = resolvedFolderIDs[key] {
            return cached
        }
        if let existingTask = inFlightFolderIDs[key] {
            return try await existingTask.value
        }
        let task = Task<String, any Error> {
            try await resolve()
        }
        inFlightFolderIDs[key] = task
        do {
            let folderID = try await task.value
            resolvedFolderIDs[key] = folderID
            inFlightFolderIDs.removeValue(forKey: key)
            return folderID
        } catch {
            inFlightFolderIDs.removeValue(forKey: key)
            throw error
        }
    }

    public func markEmptyFolder(folderID: String) {
        cachedFolderFiles[folderID] = [:]
    }

    public func resolveExistingFileID(
        inFolderID folderID: String,
        filename: String,
        fetchFiles: @escaping @Sendable () async throws -> [String: String]
    ) async throws -> String? {
        if let files = cachedFolderFiles[folderID] {
            return files[filename]
        }
        if let existingTask = inFlightFolderListings[folderID] {
            let files = try await existingTask.value
            return files[filename]
        }
        let task = Task<[String: String], any Error> {
            try await fetchFiles()
        }
        inFlightFolderListings[folderID] = task
        do {
            let files = try await task.value
            cachedFolderFiles[folderID] = files
            inFlightFolderListings.removeValue(forKey: folderID)
            return files[filename]
        } catch {
            inFlightFolderListings.removeValue(forKey: folderID)
            throw error
        }
    }
}

public enum SyncEndpointDeletionBehavior: Sendable, Equatable {
    case localTrash
    case cloudTrash
    case permanentDelete
}

public protocol SyncEndpoint: Sendable {
    var displayName: String { get }
    var displayPath: String { get }
    var localRootURL: URL? { get }
    var deletionBehavior: SyncEndpointDeletionBehavior { get }
    var requiresSnapshotForReadOrDelete: Bool { get }
    var maxConcurrentOperations: Int { get }
    var skipRuleServerConfig: ServerConnectionConfig? { get }
    func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot]
    func listSnapshotsWithSkipCount(
        options: FolderSyncOptions,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> (snapshots: [String: SyncFileSnapshot], skippedCount: Int)
    func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL
    func withReadableLocalFile<T>(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool,
        body: @Sendable (URL) async throws -> T
    ) async throws -> T
    func writeFromLocalFile(_ localURL: URL, relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws
    func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        directoryCache: SyncDirectoryCache?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws
    func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws
    func remoteChecksum(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        algorithm: ChecksumAlgorithm,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> String?
    func remoteChecksums(
        for candidates: [(relativePath: String, snapshot: SyncFileSnapshot)],
        algorithm: ChecksumAlgorithm,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> [String: String]?
}

public extension SyncEndpoint {
    var deletionBehavior: SyncEndpointDeletionBehavior {
        localRootURL != nil ? .localTrash : .permanentDelete
    }
    var requiresSnapshotForReadOrDelete: Bool { false }
    var maxConcurrentOperations: Int { 4 }
    var skipRuleServerConfig: ServerConnectionConfig? { nil }

    func remoteChecksum(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        algorithm: ChecksumAlgorithm,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> String? {
        _ = (relativePath, snapshot, algorithm, isCancelled)
        return nil
    }

    func remoteChecksums(
        for candidates: [(relativePath: String, snapshot: SyncFileSnapshot)],
        algorithm: ChecksumAlgorithm,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> [String: String]? {
        _ = (candidates, algorithm, isCancelled)
        return nil
    }

    func listSnapshotsWithSkipCount(
        options: FolderSyncOptions,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> (snapshots: [String: SyncFileSnapshot], skippedCount: Int) {
        let snapshots = try await listSnapshots(options: options, isCancelled: isCancelled)
        return (snapshots, 0)
    }

    func withReadableLocalFile<T>(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool,
        body: @Sendable (URL) async throws -> T
    ) async throws -> T {
        let tempFile = try await readToLocalTempFile(
            relativePath: relativePath,
            snapshot: snapshot,
            isCancelled: isCancelled
        )
        defer {
            let parentDir = tempFile.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            let tmpRoot = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
            if parentDir != tmpRoot {
                try? FileManager.default.removeItem(at: parentDir)
            } else {
                try? FileManager.default.removeItem(at: tempFile)
            }
        }
        return try await body(tempFile)
    }

    func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        directoryCache: SyncDirectoryCache?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        _ = directoryCache
        try await writeFromLocalFile(localURL, relativePath: relativePath, snapshot: snapshot, isCancelled: isCancelled)
    }
}

struct LocalFileOperations: Sendable {
    let trashItem: @Sendable (URL) throws -> URL?
    let moveItem: @Sendable (URL, URL) throws -> Void

    static let live = LocalFileOperations(
        trashItem: { url in
            var trashed: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
            return trashed as URL?
        },
        moveItem: { src, dst in
            try FileManager.default.moveItem(at: src, to: dst)
        }
    )
}

struct LocalSyncTrashRecord: Sendable, Equatable {
    let srcPath: String
    let trashedPath: String
    let replacedByOverwrite: Bool
}

private final class LocalSnapshotCancellationFlag: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    func cancel() {
        cancelled.withLock { $0 = true }
    }

    var isCancelled: Bool { cancelled.withLock { $0 } }
}

public struct LocalSyncEndpoint: SyncEndpoint {
    public let rootURL: URL
    private let fileOps: LocalFileOperations

    public init(rootURL: URL) {
        self.init(rootURL: rootURL, fileOps: .live)
    }

    init(rootURL: URL, fileOps: LocalFileOperations) {
        self.rootURL = rootURL.standardizedFileURL
        self.fileOps = fileOps
    }

    public var displayName: String { rootURL.lastPathComponent }
    public var displayPath: String { rootURL.path }
    public var localRootURL: URL? { rootURL }
    public var deletionBehavior: SyncEndpointDeletionBehavior { .localTrash }
    public var maxConcurrentOperations: Int { 6 }

    public func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
        try await listSnapshotsWithSkipCount(options: options, isCancelled: isCancelled).snapshots
    }

    public func listSnapshotsWithSkipCount(
        options: FolderSyncOptions,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> (snapshots: [String: SyncFileSnapshot], skippedCount: Int) {
        if isCancelled() || Task.isCancelled {
            return ([:], 0)
        }
        let root = rootURL
        let taskCancelled = LocalSnapshotCancellationFlag()
        return await withTaskCancellationHandler {
            await BlockingIOExecutor.run(qos: .userInitiated) {
                if isCancelled() || taskCancelled.isCancelled {
                    return ([:], 0)
                }
                var skipped = 0
                let snapshots = FolderSyncService.collectLocalSnapshots(
                    under: root,
                    options: options,
                    isCancelled: { isCancelled() || taskCancelled.isCancelled },
                    onItemSkipped: { skipped += 1 }
                )
                return (snapshots, skipped)
            }
        } onCancel: {
            taskCancelled.cancel()
        }
    }

    func validatedSourceURL(relativePath: String, isCancelled: () -> Bool) throws -> URL {
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "同步已取消")
        }
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        let resolvedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        return try FolderSyncService.validateContainedPath(segments: segments, under: resolvedRoot, relativePath: relativePath).get()
    }

    public func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL {
        _ = snapshot
        let sourceURL = try validatedSourceURL(relativePath: relativePath, isCancelled: isCancelled)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-sync-read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let tempFile = tempDir.appendingPathComponent(sourceURL.lastPathComponent)
        if case .failure(let err) = FileService.copyFileStreaming(from: sourceURL, to: tempFile, isCancelled: isCancelled, onChunk: { _ in }) {
            try? FileManager.default.removeItem(at: tempDir)
            throw err
        }
        return tempFile
    }

    public func withReadableLocalFile<T>(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool,
        body: @Sendable (URL) async throws -> T
    ) async throws -> T {
        _ = snapshot
        let sourceURL = try validatedSourceURL(relativePath: relativePath, isCancelled: isCancelled)
        return try await body(sourceURL)
    }

    public func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        _ = try await writeFromLocalFileReturningTrashRecord(
            localURL,
            relativePath: relativePath,
            snapshot: snapshot,
            isCancelled: isCancelled
        )
    }

    func writeFromLocalFileReturningTrashRecord(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> LocalSyncTrashRecord? {
        _ = snapshot
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "同步已取消")
        }
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        let resolvedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let targetURL = try FolderSyncService.validateContainedPath(segments: segments, under: resolvedRoot, relativePath: relativePath).get()
        if FileService.isSameFile(localURL, targetURL) {
            return nil
        }
        let fm = FileManager.default
        let targetParent = targetURL.deletingLastPathComponent()
        try fm.createDirectory(at: targetParent, withIntermediateDirectories: true)
        _ = try FolderSyncService.validateContainedPath(segments: segments, under: resolvedRoot, relativePath: relativePath).get()
        let stagingURL = targetParent.appendingPathComponent(".gotoo-sync-stage-\(UUID().uuidString)")
        if case .failure(let err) = FileService.copyFileStreaming(from: localURL, to: stagingURL, isCancelled: isCancelled, onChunk: { _ in }) {
            try? fm.removeItem(at: stagingURL)
            throw err
        }
        do {
            _ = try FolderSyncService.validateContainedPath(segments: segments, under: resolvedRoot, relativePath: relativePath).get()
        } catch {
            try? fm.removeItem(at: stagingURL)
            throw error
        }
        let targetExists = FileService.itemExistsAtPath(targetURL.path, fm: fm)
        var trashedURL: URL?
        if targetExists {
            do {
                trashedURL = try fileOps.trashItem(targetURL)
            } catch {
                try? fm.removeItem(at: stagingURL)
                throw error
            }
            do {
                _ = try FolderSyncService.validateContainedPath(segments: segments, under: resolvedRoot, relativePath: relativePath).get()
            } catch {
                try? fm.removeItem(at: stagingURL)
                if let trashed = trashedURL {
                    try? fm.moveItem(at: trashed, to: targetURL)
                }
                throw error
            }
        }
        do {
            try fileOps.moveItem(stagingURL, targetURL)
        } catch {
            try? fm.removeItem(at: stagingURL)
            if let trashed = trashedURL {
                try? fm.moveItem(at: trashed, to: targetURL)
            }
            throw error
        }
        if targetExists, let trashedPath = trashedURL?.path {
            return LocalSyncTrashRecord(
                srcPath: targetURL.path,
                trashedPath: trashedPath,
                replacedByOverwrite: true
            )
        }
        return nil
    }

    public func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws {
        _ = try await deleteFileReturningTrashRecord(
            relativePath: relativePath,
            snapshot: snapshot,
            isCancelled: isCancelled
        )
    }

    func deleteFileReturningTrashRecord(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> LocalSyncTrashRecord? {
        _ = snapshot
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "同步已取消")
        }
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        let resolvedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let targetURL = try FolderSyncService.validateContainedPath(segments: segments, under: resolvedRoot, relativePath: relativePath).get()
        let trashedURL = try fileOps.trashItem(targetURL)
        if let trashedPath = trashedURL?.path {
            return LocalSyncTrashRecord(
                srcPath: targetURL.path,
                trashedPath: trashedPath,
                replacedByOverwrite: false
            )
        }
        return nil
    }
}

private func stageRemoteTempFile(
    prefix: String,
    relativePath: String,
    isCancelled: @escaping @Sendable () -> Bool,
    beforeStage: () throws -> Void = {},
    download: (_ destinationURL: URL, _ filename: String) async throws -> Void
) async throws -> URL {
    if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
    _ = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
    try beforeStage()
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    let filename = (relativePath as NSString).lastPathComponent
    let dest = tempDir.appendingPathComponent(filename.isEmpty ? "file" : filename)
    do {
        try await download(dest, filename)
    } catch {
        try? FileManager.default.removeItem(at: tempDir)
        throw error
    }
    return dest
}

protocol PathBasedRemoteSyncEndpoint: SyncEndpoint {
    var config: ServerConnectionConfig { get }
    var basePath: String { get }
    var password: String? { get }
    var tailscaleRoute: TailscaleDialRoute? { get }
    var urlScheme: String { get }
    var tempDirPrefix: String { get }
    var skipSymlinks: Bool { get }
    func listRemoteDirectory(remotePath: String) async throws -> [FileEntry]
    func downloadRemoteFile(remotePath: String, to destinationURL: URL) async throws
    func createRemoteDirectory(remotePath: String) async
    func uploadRemoteFile(localURL: URL, remotePath: String) async throws
    func deleteRemoteFile(remotePath: String, isCancelled: @escaping @Sendable () -> Bool) async throws
}

extension PathBasedRemoteSyncEndpoint {
    public var displayName: String { "\(config.name):\(basePath)" }
    public var displayPath: String { "\(urlScheme)://\(config.host)\(basePath)" }
    public var localRootURL: URL? { nil }
    public var deletionBehavior: SyncEndpointDeletionBehavior { .permanentDelete }
    public var skipRuleServerConfig: ServerConnectionConfig? { config }

    func remotePath(for relativePath: String) -> String {
        let root = basePath == "/" ? "" : (basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath)
        return "\(root)/\(relativePath)"
    }

    public func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
        try await listSnapshotsWithSkipCount(options: options, isCancelled: isCancelled).snapshots
    }

    public func listSnapshotsWithSkipCount(
        options: FolderSyncOptions,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> (snapshots: [String: SyncFileSnapshot], skippedCount: Int) {
        let endpoint = self
        return try await FolderSyncService.collectRemoteSnapshotsBFSWithSkipCount(
            rootKey: basePath,
            concurrencyLimit: maxConcurrentOperations,
            options: options,
            serverConfig: config,
            skipSymlinks: skipSymlinks,
            isCancelled: isCancelled,
            listDirectory: { currentRemotePath in
                try await endpoint.listRemoteDirectory(remotePath: currentRemotePath)
            },
            childDirectoryKey: { _, rel in
                endpoint.remotePath(for: rel)
            },
            makeSnapshot: { entry in
                SyncFileSnapshot(
                    size: max(0, entry.fileSize ?? 0),
                    modified: entry.modificationDate ?? Date.distantPast
                )
            }
        )
    }

    public func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL {
        _ = snapshot
        return try await stageRemoteTempFile(
            prefix: tempDirPrefix,
            relativePath: relativePath,
            isCancelled: isCancelled,
            download: { dest, _ in
                try await downloadRemoteFile(remotePath: remotePath(for: relativePath), to: dest)
            }
        )
    }

    public func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        try await writeFromLocalFile(
            localURL,
            relativePath: relativePath,
            snapshot: snapshot,
            directoryCache: nil,
            isCancelled: isCancelled
        )
    }

    public func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        directoryCache: SyncDirectoryCache?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        _ = snapshot
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        if segments.count > 1 {
            let endpoint = self
            var accum = ""
            for dirSeg in segments.dropLast() {
                if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
                accum = accum.isEmpty ? dirSeg : "\(accum)/\(dirSeg)"
                let dirRemotePath = remotePath(for: accum)
                if let directoryCache {
                    try await directoryCache.ensurePath(dirRemotePath) {
                        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
                        await endpoint.createRemoteDirectory(remotePath: dirRemotePath)
                    }
                } else {
                    await endpoint.createRemoteDirectory(remotePath: dirRemotePath)
                }
            }
        }
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        try await uploadRemoteFile(localURL: localURL, remotePath: remotePath(for: relativePath))
    }

    public func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws {
        _ = snapshot
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        _ = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        try await deleteRemoteFile(remotePath: remotePath(for: relativePath), isCancelled: isCancelled)
    }
}

public struct WebDAVSyncEndpoint: SyncEndpoint, PathBasedRemoteSyncEndpoint {
    public let config: ServerConnectionConfig
    public let basePath: String
    public let password: String?
    public let tailscaleRoute: TailscaleDialRoute?

    public init(
        config: ServerConnectionConfig,
        basePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) {
        self.config = config
        let trimmed = basePath.trimmingCharacters(in: .whitespacesAndNewlines)
        self.basePath = trimmed.isEmpty ? "/" : trimmed
        self.password = password
        self.tailscaleRoute = tailscaleRoute
    }

    public var maxConcurrentOperations: Int { 4 }

    var urlScheme: String { "webdav" }
    var tempDirPrefix: String { "gotoo-webdav-sync-" }
    var skipSymlinks: Bool { false }

    func listRemoteDirectory(remotePath: String) async throws -> [FileEntry] {
        try await NetworkService.listWebDAV(
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute
        ).get()
    }

    public func remoteChecksum(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        algorithm: ChecksumAlgorithm,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> String? {
        guard !isCancelled(), !Task.isCancelled else { return nil }
        guard case .success = FolderSyncService.validatedRelativeSegments(for: relativePath) else { return nil }
        let targetPath = remotePath(for: relativePath)
        let resolution = await RemoteChecksumService.resolveWebDAVChecksums(
            config: config,
            remotePath: targetPath,
            displayName: URL(fileURLWithPath: targetPath).lastPathComponent,
            byteCount: snapshot?.size,
            password: password,
            tailscaleRoute: tailscaleRoute,
            isCancelled: isCancelled
        )
        if case .resolved(let result) = resolution {
            return result.digests[algorithm]
        }
        return nil
    }

    func downloadRemoteFile(remotePath: String, to destinationURL: URL) async throws {
        try await NetworkService.downloadWebDAV(
            config: config,
            remotePath: remotePath,
            password: password,
            to: destinationURL,
            tailscaleRoute: tailscaleRoute
        ).get()
    }

    func createRemoteDirectory(remotePath: String) async {
        _ = await NetworkService.createWebDAVDirectory(
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute
        )
    }

    func uploadRemoteFile(localURL: URL, remotePath: String) async throws {
        try await NetworkService.uploadWebDAV(
            localURL: localURL,
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute
        ).get()
    }

    func deleteRemoteFile(remotePath: String, isCancelled: @escaping @Sendable () -> Bool) async throws {
        _ = isCancelled
        try await NetworkService.deleteWebDAV(
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute
        ).get()
    }
}

public struct S3SyncEndpoint: SyncEndpoint, PathBasedRemoteSyncEndpoint {
    public let config: ServerConnectionConfig
    public let basePath: String
    public let password: String?
    public let tailscaleRoute: TailscaleDialRoute?

    public init(
        config: ServerConnectionConfig,
        basePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) {
        self.config = config
        let trimmed = basePath.trimmingCharacters(in: .whitespacesAndNewlines)
        self.basePath = trimmed.isEmpty ? "/" : trimmed
        self.password = password
        self.tailscaleRoute = tailscaleRoute
    }

    public var maxConcurrentOperations: Int { 4 }

    var urlScheme: String { "s3" }
    var tempDirPrefix: String { "gotoo-s3-sync-" }
    var skipSymlinks: Bool { false }

    func listRemoteDirectory(remotePath: String) async throws -> [FileEntry] {
        try await NetworkService.listS3(
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute
        ).get()
    }

    func downloadRemoteFile(remotePath: String, to destinationURL: URL) async throws {
        try await NetworkService.downloadS3(
            config: config,
            remotePath: remotePath,
            password: password,
            to: destinationURL,
            tailscaleRoute: tailscaleRoute
        ).get()
    }

    func createRemoteDirectory(remotePath: String) async {
        _ = await NetworkService.createS3Directory(
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute
        )
    }

    func uploadRemoteFile(localURL: URL, remotePath: String) async throws {
        try await NetworkService.uploadS3(
            localURL: localURL,
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute
        ).get()
    }

    func deleteRemoteFile(remotePath: String, isCancelled: @escaping @Sendable () -> Bool) async throws {
        _ = isCancelled
        try await NetworkService.deleteS3(
            config: config,
            remotePath: remotePath,
            password: password,
            tailscaleRoute: tailscaleRoute
        ).get()
    }
}

internal struct SFTPSyncBatchOptions: Sendable {
    let executableURL: URL
    let sshExecutableURL: URL
    let listBatchSize: Int
    let transferBatchSize: Int
    let deleteBatchSize: Int
    let checksumBatchSize: Int
    let resumableThresholdBytes: Int64
    let onAskpassCreated: (@Sendable (URL) -> Void)?
    let onProcessCreated: (@Sendable (Process) -> Void)?
    let singleUploadHandler: (@Sendable (URL, ServerConnectionConfig, String, String?, TailscaleDialRoute?, @Sendable () -> Bool) -> OpResult)?
    let singleDownloadHandler: (@Sendable (ServerConnectionConfig, String, URL, String?, TailscaleDialRoute?, @Sendable () -> Bool) -> OpResult)?

    static let `default` = SFTPSyncBatchOptions(
        executableURL: URL(fileURLWithPath: "/usr/bin/sftp"),
        sshExecutableURL: URL(fileURLWithPath: "/usr/bin/ssh"),
        listBatchSize: 64,
        transferBatchSize: 32,
        deleteBatchSize: 32,
        checksumBatchSize: RemoteChecksumService.defaultSFTPBatchMaxPaths,
        resumableThresholdBytes: 16 * 1024 * 1024,
        onAskpassCreated: nil,
        onProcessCreated: nil,
        singleUploadHandler: nil,
        singleDownloadHandler: nil
    )

    init(
        executableURL: URL = URL(fileURLWithPath: "/usr/bin/sftp"),
        sshExecutableURL: URL = URL(fileURLWithPath: "/usr/bin/ssh"),
        listBatchSize: Int = 64,
        transferBatchSize: Int = 32,
        deleteBatchSize: Int = 32,
        checksumBatchSize: Int = RemoteChecksumService.defaultSFTPBatchMaxPaths,
        resumableThresholdBytes: Int64 = 16 * 1024 * 1024,
        onAskpassCreated: (@Sendable (URL) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil,
        singleUploadHandler: (@Sendable (URL, ServerConnectionConfig, String, String?, TailscaleDialRoute?, @Sendable () -> Bool) -> OpResult)? = nil,
        singleDownloadHandler: (@Sendable (ServerConnectionConfig, String, URL, String?, TailscaleDialRoute?, @Sendable () -> Bool) -> OpResult)? = nil
    ) {
        self.executableURL = executableURL
        self.sshExecutableURL = sshExecutableURL
        self.listBatchSize = max(1, listBatchSize)
        self.transferBatchSize = max(1, transferBatchSize)
        self.deleteBatchSize = max(1, deleteBatchSize)
        self.checksumBatchSize = max(1, checksumBatchSize)
        self.resumableThresholdBytes = max(0, resumableThresholdBytes)
        self.onAskpassCreated = onAskpassCreated
        self.onProcessCreated = onProcessCreated
        self.singleUploadHandler = singleUploadHandler
        self.singleDownloadHandler = singleDownloadHandler
    }
}

private final class ActiveProcessBox: Sendable {
    private struct State {
        var process: Process?
        var cancelled = false
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    func attach(_ proc: Process) {
        let shouldTerminate: Bool = state.withLockUnchecked { state in
            state.process = proc
            return state.cancelled
        }
        if shouldTerminate {
            proc.terminate()
        }
    }

    func cancel() {
        let proc: Process? = state.withLockUnchecked { state in
            state.cancelled = true
            return state.process
        }
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    var isCancelled: Bool {
        state.withLockUnchecked { $0.cancelled }
    }
}

public struct SFTPSyncEndpoint: SyncEndpoint, PathBasedRemoteSyncEndpoint {
    public let config: ServerConnectionConfig
    public let basePath: String
    public let password: String?
    public let tailscaleRoute: TailscaleDialRoute?
    internal let batchOptions: SFTPSyncBatchOptions

    public init(
        config: ServerConnectionConfig,
        basePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) {
        self.init(
            config: config,
            basePath: basePath,
            password: password,
            tailscaleRoute: tailscaleRoute,
            batchOptions: .default
        )
    }

    internal init(
        config: ServerConnectionConfig,
        basePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        batchOptions: SFTPSyncBatchOptions
    ) {
        self.config = config
        let trimmed = basePath.trimmingCharacters(in: .whitespacesAndNewlines)
        self.basePath = trimmed.isEmpty ? "/" : trimmed
        self.password = password
        self.tailscaleRoute = tailscaleRoute
        self.batchOptions = batchOptions
    }

    public var maxConcurrentOperations: Int { 3 }

    var urlScheme: String { "sftp" }
    var tempDirPrefix: String { "gotoo-sftp-sync-" }
    var skipSymlinks: Bool { true }

    public func remoteChecksum(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        algorithm: ChecksumAlgorithm,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> String? {
        guard !isCancelled(), !Task.isCancelled else { return nil }
        guard case .success = FolderSyncService.validatedRelativeSegments(for: relativePath) else { return nil }
        let targetPath = remotePath(for: relativePath)
        let resolution = await RemoteChecksumService.resolveSFTPChecksumsUsingExecutable(
            config: config,
            remotePath: targetPath,
            displayName: URL(fileURLWithPath: targetPath).lastPathComponent,
            byteCount: snapshot?.size,
            password: password,
            tailscaleRoute: tailscaleRoute,
            algorithms: [algorithm],
            executableURL: batchOptions.sshExecutableURL,
            isCancelled: isCancelled
        )
        if case .resolved(let result) = resolution {
            return result.digests[algorithm]
        }
        return nil
    }

    public func remoteChecksums(
        for candidates: [(relativePath: String, snapshot: SyncFileSnapshot)],
        algorithm: ChecksumAlgorithm,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> [String: String]? {
        guard !candidates.isEmpty, !isCancelled(), !Task.isCancelled else { return [:] }
        var validEntries: [(relativePath: String, item: RemoteChecksumService.SFTPBatchChecksumItem)] = []
        validEntries.reserveCapacity(candidates.count)
        for candidate in candidates {
            guard case .success = FolderSyncService.validatedRelativeSegments(for: candidate.relativePath) else {
                continue
            }
            let targetPath = remotePath(for: candidate.relativePath)
            validEntries.append(
                (
                    relativePath: candidate.relativePath,
                    item: RemoteChecksumService.SFTPBatchChecksumItem(
                        remotePath: targetPath,
                        displayName: URL(fileURLWithPath: targetPath).lastPathComponent,
                        byteCount: candidate.snapshot.size
                    )
                )
            )
        }
        guard !validEntries.isEmpty else { return [:] }
        let resolutions = await RemoteChecksumService.resolveSFTPChecksumsBatchUsingExecutable(
            config: config,
            items: validEntries.map(\.item),
            password: password,
            tailscaleRoute: tailscaleRoute,
            algorithms: [algorithm],
            maxPathsPerChunk: batchOptions.checksumBatchSize,
            executableURL: batchOptions.sshExecutableURL,
            isCancelled: isCancelled
        )
        var digests: [String: String] = [:]
        digests.reserveCapacity(validEntries.count)
        for (entry, resolution) in zip(validEntries, resolutions) {
            if case .resolved(let result) = resolution, let digest = result.digests[algorithm] {
                digests[entry.relativePath] = digest
            }
        }
        return digests
    }

    public func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
        let endpoint = self
        return try await FolderSyncService.collectRemoteSnapshotsBFSBatched(
            rootKey: basePath,
            batchSize: batchOptions.listBatchSize,
            options: options,
            skipSymlinks: skipSymlinks,
            isCancelled: isCancelled,
            listDirectoriesBatch: { remotePaths in
                try await endpoint.listRemoteDirectoriesBatch(remotePaths: remotePaths, isCancelled: isCancelled)
            },
            childDirectoryKey: { _, rel in
                endpoint.remotePath(for: rel)
            },
            makeSnapshot: { entry in
                SyncFileSnapshot(
                    size: max(0, entry.fileSize ?? 0),
                    modified: entry.modificationDate ?? Date.distantPast
                )
            }
        )
    }

    internal func listRemoteDirectoriesBatch(
        remotePaths: [String],
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> [String: [FileEntry]] {
        let cfg = config
        let pwd = password
        let route = tailscaleRoute
        let opts = batchOptions
        let processBox = ActiveProcessBox()
        return try await withTaskCancellationHandler {
            try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
                try NetworkService.listSFTPBatch(
                    config: cfg,
                    remotePaths: remotePaths,
                    password: pwd,
                    tailscaleRoute: route,
                    executableURL: opts.executableURL,
                    isCancelled: { isCancelled() || processBox.isCancelled },
                    onAskpassCreated: opts.onAskpassCreated,
                    onProcessCreated: { proc in
                        processBox.attach(proc)
                        opts.onProcessCreated?(proc)
                    }
                ).get()
            }
        } onCancel: {
            processBox.cancel()
        }
    }

    internal func collectUncachedAncestorDirectories(
        for relativePaths: [String],
        directoryCache: SyncDirectoryCache
    ) async -> [String] {
        var uniqueDirs = Set<String>()
        for relativePath in relativePaths {
            guard case .success(let segments) = FolderSyncService.validatedRelativeSegments(for: relativePath),
                segments.count > 1
            else {
                continue
            }
            var accum = ""
            for dirSeg in segments.dropLast() {
                accum = accum.isEmpty ? dirSeg : "\(accum)/\(dirSeg)"
                uniqueDirs.insert(remotePath(for: accum))
            }
        }
        guard !uniqueDirs.isEmpty else { return [] }
        let uncached = await directoryCache.unverifiedPaths(from: Array(uniqueDirs))
        return uncached.sorted { lhs, rhs in
            let lDepth = lhs.split(separator: "/").count
            let rDepth = rhs.split(separator: "/").count
            if lDepth != rDepth { return lDepth < rDepth }
            return lhs < rhs
        }
    }

    internal func ensureDirectoriesBatch(
        for relativePaths: [String],
        directoryCache: SyncDirectoryCache,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> Bool {
        if isCancelled() || Task.isCancelled { return false }
        let dirsToCreate = await collectUncachedAncestorDirectories(for: relativePaths, directoryCache: directoryCache)
        guard !dirsToCreate.isEmpty else { return true }

        let cfg = config
        let pwd = password
        let route = tailscaleRoute
        let opts = batchOptions
        let processBox = ActiveProcessBox()
        let result: OpResult = await withTaskCancellationHandler {
            await BlockingIOExecutor.run(qos: .userInitiated) {
                NetworkService.createSFTPDirectoriesBatch(
                    config: cfg,
                    remotePaths: dirsToCreate,
                    password: pwd,
                    tailscaleRoute: route,
                    executableURL: opts.executableURL,
                    isCancelled: { isCancelled() || processBox.isCancelled },
                    onAskpassCreated: opts.onAskpassCreated,
                    onProcessCreated: { proc in
                        processBox.attach(proc)
                        opts.onProcessCreated?(proc)
                    }
                )
            }
        } onCancel: {
            processBox.cancel()
        }

        if isCancelled() || Task.isCancelled || processBox.isCancelled {
            return false
        }
        if case .success = result {
            await directoryCache.markVerified(dirsToCreate)
        }
        return true
    }

    func listRemoteDirectory(remotePath: String) async throws -> [FileEntry] {
        let grouped = try await listRemoteDirectoriesBatch(remotePaths: [remotePath], isCancelled: { false })
        return grouped[remotePath] ?? []
    }

    func downloadRemoteFile(remotePath: String, to destinationURL: URL) async throws {
        let cfg = config
        let pwd = password
        let route = tailscaleRoute
        let opts = batchOptions
        let processBox = ActiveProcessBox()
        try await withTaskCancellationHandler {
            try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
                if let customHandler = opts.singleDownloadHandler {
                    try customHandler(cfg, remotePath, destinationURL, pwd, route, { processBox.isCancelled }).get()
                } else {
                    try NetworkService.downloadSFTP(
                        config: cfg,
                        remotePath: remotePath,
                        to: destinationURL,
                        password: pwd,
                        tailscaleRoute: route,
                        isCancelled: { processBox.isCancelled },
                        onProcessCreated: { proc in
                            processBox.attach(proc)
                            opts.onProcessCreated?(proc)
                        }
                    ).get()
                }
            }
        } onCancel: {
            processBox.cancel()
        }
    }

    func createRemoteDirectory(remotePath: String) async {
        if Task.isCancelled { return }
        let cfg = config
        let pwd = password
        let route = tailscaleRoute
        let opts = batchOptions
        let processBox = ActiveProcessBox()
        await withTaskCancellationHandler {
            await BlockingIOExecutor.run(qos: .userInitiated) {
                if processBox.isCancelled { return }
                _ = NetworkService.createSFTPDirectoriesBatch(
                    config: cfg,
                    remotePaths: [remotePath],
                    password: pwd,
                    tailscaleRoute: route,
                    executableURL: opts.executableURL,
                    isCancelled: { processBox.isCancelled },
                    onAskpassCreated: opts.onAskpassCreated,
                    onProcessCreated: { proc in
                        processBox.attach(proc)
                        opts.onProcessCreated?(proc)
                    }
                )
            }
        } onCancel: {
            processBox.cancel()
        }
    }

    func uploadRemoteFile(localURL: URL, remotePath: String) async throws {
        let cfg = config
        let pwd = password
        let route = tailscaleRoute
        let opts = batchOptions
        let processBox = ActiveProcessBox()
        try await withTaskCancellationHandler {
            try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
                if let customHandler = opts.singleUploadHandler {
                    try customHandler(localURL, cfg, remotePath, pwd, route, { processBox.isCancelled }).get()
                } else {
                    try NetworkService.uploadSFTP(
                        localURL: localURL,
                        config: cfg,
                        remotePath: remotePath,
                        password: pwd,
                        tailscaleRoute: route,
                        isCancelled: { processBox.isCancelled },
                        onProcessCreated: { proc in
                            processBox.attach(proc)
                            opts.onProcessCreated?(proc)
                        }
                    ).get()
                }
            }
        } onCancel: {
            processBox.cancel()
        }
    }

    func deleteRemoteFile(remotePath: String, isCancelled: @escaping @Sendable () -> Bool) async throws {
        let cfg = config
        let pwd = password
        let route = tailscaleRoute
        let opts = batchOptions
        let processBox = ActiveProcessBox()
        try await withTaskCancellationHandler {
            try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
                let res = NetworkService.deleteSFTPBatchPerItem(
                    config: cfg,
                    remotePaths: [remotePath],
                    password: pwd,
                    tailscaleRoute: route,
                    executableURL: opts.executableURL,
                    isCancelled: { isCancelled() || processBox.isCancelled },
                    onAskpassCreated: opts.onAskpassCreated,
                    onProcessCreated: { proc in
                        processBox.attach(proc)
                        opts.onProcessCreated?(proc)
                    }
                )
                if res.cancelled {
                    throw CancellationError()
                }
                if let err = res.failedErrors[0] {
                    throw err
                }
            }
        } onCancel: {
            processBox.cancel()
        }
    }
}

struct FTPSyncOperations: Sendable {
    let listDirectory: @Sendable (ServerConnectionConfig, String, String?, TailscaleDialRoute?) -> Result<[FileEntry], FileOpError>
    let downloadFile: @Sendable (ServerConnectionConfig, String, URL, String?, TailscaleDialRoute?, @Sendable () -> Bool) -> OpResult
    let createDirectory: @Sendable (ServerConnectionConfig, String, String?, TailscaleDialRoute?) -> OpResult
    let uploadFile: @Sendable (URL, ServerConnectionConfig, String, String?, TailscaleDialRoute?, @Sendable () -> Bool) -> OpResult
    let deleteFile: @Sendable (ServerConnectionConfig, String, String?, TailscaleDialRoute?, @Sendable () -> Bool) -> OpResult

    static let live = FTPSyncOperations(
        listDirectory: { config, remotePath, password, tailscaleRoute in
            NetworkService.listFTP(
                config: config,
                remotePath: remotePath,
                password: password,
                tailscaleRoute: tailscaleRoute
            )
        },
        downloadFile: { config, remotePath, destination, password, tailscaleRoute, isCancelled in
            NetworkService.downloadFTP(
                config: config,
                remotePath: remotePath,
                to: destination,
                password: password,
                tailscaleRoute: tailscaleRoute,
                isCancelled: isCancelled
            )
        },
        createDirectory: { config, remotePath, password, tailscaleRoute in
            NetworkService.createFTPDirectory(
                config: config,
                remotePath: remotePath,
                password: password,
                tailscaleRoute: tailscaleRoute,
                allowExisting: true
            )
        },
        uploadFile: { localURL, config, remotePath, password, tailscaleRoute, isCancelled in
            NetworkService.uploadFTP(
                localURL: localURL,
                config: config,
                remotePath: remotePath,
                password: password,
                tailscaleRoute: tailscaleRoute,
                isCancelled: isCancelled
            )
        },
        deleteFile: { config, remotePath, password, tailscaleRoute, isCancelled in
            NetworkService.deleteFTP(
                config: config,
                remotePath: remotePath,
                isDirectory: false,
                password: password,
                tailscaleRoute: tailscaleRoute,
                isCancelled: isCancelled
            )
        }
    )
}

public struct FTPSyncEndpoint: SyncEndpoint {
    public let config: ServerConnectionConfig
    public let basePath: String
    public let password: String?
    public let tailscaleRoute: TailscaleDialRoute?
    private let operations: FTPSyncOperations

    public init(
        config: ServerConnectionConfig,
        basePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) {
        self.init(
            config: config,
            basePath: basePath,
            password: password,
            tailscaleRoute: tailscaleRoute,
            operations: .live
        )
    }

    init(
        config: ServerConnectionConfig,
        basePath: String,
        password: String?,
        tailscaleRoute: TailscaleDialRoute? = nil,
        operations: FTPSyncOperations
    ) {
        self.config = config
        let trimmed = basePath.trimmingCharacters(in: .whitespacesAndNewlines)
        self.basePath = trimmed.isEmpty ? "/" : trimmed
        self.password = password
        self.tailscaleRoute = tailscaleRoute
        self.operations = operations
    }

    public var displayName: String { "\(config.name):\(basePath)" }
    public var displayPath: String { "\(config.useTLS ? "ftps" : "ftp")://\(config.host)\(basePath)" }
    public var localRootURL: URL? { nil }
    public var maxConcurrentOperations: Int { 2 }

    private func validatedSanitizedSegments(for relativePath: String) throws -> [String] {
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        let virtualRoot = URL(fileURLWithPath: "/gotoo-ftp-sync-root", isDirectory: true)
        guard CloudDriveService.sanitizedRelativeURL(under: virtualRoot, relativeSegments: segments) != nil else {
            throw FileOpError(
                message: String(
                    format: GotooL10n.text("ftp.error.invalidChildPath", defaultValue: "Invalid FTP child path: %@"),
                    relativePath
                )
            )
        }
        return segments
    }

    private func remotePath(for relativePath: String) -> String {
        let root = basePath == "/" ? "" : (basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath)
        return "\(root)/\(relativePath)"
    }

    public var skipRuleServerConfig: ServerConnectionConfig? { config }

    public func remoteChecksum(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        algorithm: ChecksumAlgorithm,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> String? {
        guard !isCancelled(), !Task.isCancelled else { return nil }
        guard (try? validatedSanitizedSegments(for: relativePath)) != nil else { return nil }
        let targetPath = remotePath(for: relativePath)
        let resolution = await RemoteChecksumService.resolveFTPChecksums(
            config: config,
            remotePath: targetPath,
            displayName: URL(fileURLWithPath: targetPath).lastPathComponent,
            byteCount: snapshot?.size,
            password: password,
            tailscaleRoute: tailscaleRoute,
            algorithms: [algorithm],
            isCancelled: isCancelled
        )
        if case .resolved(let result) = resolution {
            return result.digests[algorithm]
        }
        return nil
    }

    public func remoteChecksums(
        for candidates: [(relativePath: String, snapshot: SyncFileSnapshot)],
        algorithm: ChecksumAlgorithm,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> [String: String]? {
        guard !isCancelled(), !Task.isCancelled else { return [:] }
        guard !candidates.isEmpty else { return [:] }

        var validEntries: [(relativePath: String, item: RemoteChecksumService.FTPBatchChecksumItem)] = []
        validEntries.reserveCapacity(candidates.count)
        for candidate in candidates {
            guard (try? validatedSanitizedSegments(for: candidate.relativePath)) != nil else { continue }
            let targetPath = remotePath(for: candidate.relativePath)
            let item = RemoteChecksumService.FTPBatchChecksumItem(
                remotePath: targetPath,
                displayName: URL(fileURLWithPath: targetPath).lastPathComponent,
                byteCount: candidate.snapshot.size
            )
            validEntries.append((relativePath: candidate.relativePath, item: item))
        }
        guard !validEntries.isEmpty else { return [:] }

        let resolutions = await RemoteChecksumService.resolveFTPChecksumsBatch(
            config: config,
            items: validEntries.map(\.item),
            password: password,
            tailscaleRoute: tailscaleRoute,
            algorithms: [algorithm],
            isCancelled: isCancelled
        )
        var digests: [String: String] = [:]
        digests.reserveCapacity(resolutions.count)
        for (entry, resolution) in zip(validEntries, resolutions) {
            if case .resolved(let result) = resolution,
                let digest = result.digests[algorithm]
            {
                digests[entry.relativePath] = digest
            }
        }
        return digests
    }

    public func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
        try await listSnapshotsWithSkipCount(options: options, isCancelled: isCancelled).snapshots
    }

    public func listSnapshotsWithSkipCount(
        options: FolderSyncOptions,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> (snapshots: [String: SyncFileSnapshot], skippedCount: Int) {
        let cfg = config
        let root = basePath
        let pwd = password
        let route = tailscaleRoute
        let ops = operations
        return try await FolderSyncService.collectRemoteSnapshotsBFSWithSkipCount(
            rootKey: root,
            concurrencyLimit: maxConcurrentOperations,
            options: options,
            serverConfig: cfg,
            skipSymlinks: true,
            isCancelled: isCancelled,
            listDirectory: { currentRemotePath in
                let taskCancelled = OSAllocatedUnfairLock(initialState: false)
                return try await withTaskCancellationHandler {
                    try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
                        if isCancelled() || taskCancelled.withLock({ $0 }) {
                            return [FileEntry]()
                        }
                        return try ops.listDirectory(cfg, currentRemotePath, pwd, route).get()
                    }
                } onCancel: {
                    taskCancelled.withLock { $0 = true }
                }
            },
            childDirectoryKey: { _, rel in
                let base = root == "/" ? "" : (root.hasSuffix("/") ? String(root.dropLast()) : root)
                return "\(base)/\(rel)"
            },
            makeSnapshot: { entry in
                SyncFileSnapshot(
                    size: max(0, entry.fileSize ?? 0),
                    modified: entry.modificationDate ?? Date.distantPast
                )
            }
        )
    }

    public func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL {
        _ = snapshot
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: GotooL10n.text("folderSync.error.cancelled", defaultValue: "Sync cancelled"))
        }
        let segments = try validatedSanitizedSegments(for: relativePath)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-ftp-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let filename = segments.last ?? "file"
        guard let dest = CloudDriveService.sanitizedRelativeURL(under: tempDir, relativeSegments: [filename]) else {
            try? FileManager.default.removeItem(at: tempDir)
            throw FileOpError(
                message: String(
                    format: GotooL10n.text("ftp.error.invalidChildPath", defaultValue: "Invalid FTP child path: %@"),
                    relativePath
                )
            )
        }
        let rPath = remotePath(for: segments.joined(separator: "/"))
        let cfg = config
        let pwd = password
        let route = tailscaleRoute
        let ops = operations
        let taskCancelled = OSAllocatedUnfairLock(initialState: false)
        let res: OpResult = await withTaskCancellationHandler {
            await BlockingIOExecutor.run(qos: .userInitiated) {
                let combinedCancelled: @Sendable () -> Bool = {
                    isCancelled() || taskCancelled.withLock { $0 }
                }
                if combinedCancelled() {
                    return .failure(FileOpError(message: GotooL10n.text("folderSync.error.cancelled", defaultValue: "Sync cancelled")))
                }
                return ops.downloadFile(cfg, rPath, dest, pwd, route, combinedCancelled)
            }
        } onCancel: {
            taskCancelled.withLock { $0 = true }
        }
        if case .failure(let err) = res {
            try? FileManager.default.removeItem(at: tempDir)
            throw err
        }
        return dest
    }

    public func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        try await writeFromLocalFile(
            localURL,
            relativePath: relativePath,
            snapshot: snapshot,
            directoryCache: nil,
            isCancelled: isCancelled
        )
    }

    public func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        directoryCache: SyncDirectoryCache?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        _ = snapshot
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: GotooL10n.text("folderSync.error.cancelled", defaultValue: "Sync cancelled"))
        }
        let segments = try validatedSanitizedSegments(for: relativePath)
        let rPath = remotePath(for: segments.joined(separator: "/"))
        let cfg = config
        let pwd = password
        let route = tailscaleRoute
        let ops = operations
        if segments.count > 1 {
            var accum = ""
            for dirSeg in segments.dropLast() {
                if isCancelled() || Task.isCancelled {
                    throw FileOpError(message: GotooL10n.text("folderSync.error.cancelled", defaultValue: "Sync cancelled"))
                }
                accum = accum.isEmpty ? dirSeg : "\(accum)/\(dirSeg)"
                let dirRemotePath = remotePath(for: accum)
                if let directoryCache {
                    try await directoryCache.ensurePath(dirRemotePath) {
                        if isCancelled() || Task.isCancelled {
                            throw FileOpError(message: GotooL10n.text("folderSync.error.cancelled", defaultValue: "Sync cancelled"))
                        }
                        let taskCancelled = OSAllocatedUnfairLock(initialState: false)
                        await withTaskCancellationHandler {
                            await BlockingIOExecutor.run(qos: .userInitiated) {
                                if isCancelled() || taskCancelled.withLock({ $0 }) { return }
                                _ = ops.createDirectory(cfg, dirRemotePath, pwd, route)
                            }
                        } onCancel: {
                            taskCancelled.withLock { $0 = true }
                        }
                        if isCancelled() || Task.isCancelled || taskCancelled.withLock({ $0 }) {
                            throw FileOpError(message: GotooL10n.text("folderSync.error.cancelled", defaultValue: "Sync cancelled"))
                        }
                    }
                } else {
                    let taskCancelled = OSAllocatedUnfairLock(initialState: false)
                    await withTaskCancellationHandler {
                        await BlockingIOExecutor.run(qos: .userInitiated) {
                            if isCancelled() || taskCancelled.withLock({ $0 }) { return }
                            _ = ops.createDirectory(cfg, dirRemotePath, pwd, route)
                        }
                    } onCancel: {
                        taskCancelled.withLock { $0 = true }
                    }
                }
            }
        }
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: GotooL10n.text("folderSync.error.cancelled", defaultValue: "Sync cancelled"))
        }
        let uploadTaskCancelled = OSAllocatedUnfairLock(initialState: false)
        let res: OpResult = await withTaskCancellationHandler {
            await BlockingIOExecutor.run(qos: .userInitiated) {
                let combinedCancelled: @Sendable () -> Bool = {
                    isCancelled() || uploadTaskCancelled.withLock { $0 }
                }
                if combinedCancelled() {
                    return .failure(FileOpError(message: GotooL10n.text("folderSync.error.cancelled", defaultValue: "Sync cancelled")))
                }
                return ops.uploadFile(localURL, cfg, rPath, pwd, route, combinedCancelled)
            }
        } onCancel: {
            uploadTaskCancelled.withLock { $0 = true }
        }
        if case .failure(let err) = res {
            throw err
        }
    }

    public func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws {
        _ = snapshot
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: GotooL10n.text("folderSync.error.cancelled", defaultValue: "Sync cancelled"))
        }
        let segments = try validatedSanitizedSegments(for: relativePath)
        let rPath = remotePath(for: segments.joined(separator: "/"))
        let cfg = config
        let pwd = password
        let route = tailscaleRoute
        let ops = operations
        let taskCancelled = OSAllocatedUnfairLock(initialState: false)
        let res: OpResult = await withTaskCancellationHandler {
            await BlockingIOExecutor.run(qos: .userInitiated) {
                let combinedCancelled: @Sendable () -> Bool = {
                    isCancelled() || taskCancelled.withLock { $0 }
                }
                if combinedCancelled() {
                    return .failure(FileOpError(message: GotooL10n.text("folderSync.error.cancelled", defaultValue: "Sync cancelled")))
                }
                return ops.deleteFile(cfg, rPath, pwd, route, combinedCancelled)
            }
        } onCancel: {
            taskCancelled.withLock { $0 = true }
        }
        if case .failure(let err) = res {
            throw err
        }
    }
}

public struct CloudSyncEndpoint: SyncEndpoint {
    public let account: CloudDriveAccount
    public let rootFolderID: String
    public let displayName: String
    public let displayPath: String
    public let service: CloudDriveService

    public init(
        account: CloudDriveAccount,
        rootFolderID: String,
        displayName: String? = nil,
        displayPath: String? = nil,
        service: CloudDriveService
    ) {
        self.account = account
        self.rootFolderID = rootFolderID.isEmpty ? account.rootFolderID : rootFolderID
        self.displayName = displayName ?? account.displayName
        self.displayPath = displayPath ?? "\(account.provider.displayName):/\(self.rootFolderID)"
        self.service = service
    }

    public var localRootURL: URL? { nil }
    public var deletionBehavior: SyncEndpointDeletionBehavior { .cloudTrash }
    public var requiresSnapshotForReadOrDelete: Bool { true }
    public var maxConcurrentOperations: Int { 6 }

    public func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
        try await listSnapshotsWithSkipCount(options: options, isCancelled: isCancelled).snapshots
    }

    public func listSnapshotsWithSkipCount(
        options: FolderSyncOptions,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> (snapshots: [String: SyncFileSnapshot], skippedCount: Int) {
        let acct = account
        let svc = service
        return try await FolderSyncService.collectRemoteSnapshotsBFSWithSkipCount(
            rootKey: rootFolderID,
            concurrencyLimit: maxConcurrentOperations,
            options: options,
            serverConfig: nil,
            isCancelled: isCancelled,
            listDirectory: { folderID in
                try await svc.listDirectory(account: acct, folderID: folderID).get()
            },
            childDirectoryKey: { entry, _ in
                let remoteID = entry.remoteID ?? CloudLocationURL.parse(entry.url)?.remoteID ?? ""
                return remoteID.isEmpty ? nil : remoteID
            },
            makeSnapshot: { entry in
                let remoteID = entry.remoteID ?? CloudLocationURL.parse(entry.url)?.remoteID ?? ""
                return SyncFileSnapshot(
                    size: max(0, entry.fileSize ?? 0),
                    modified: entry.modificationDate ?? Date.distantPast,
                    remoteID: remoteID.isEmpty ? nil : remoteID,
                    mimeType: entry.mimeType,
                    remoteMD5: entry.remoteMD5Checksum
                )
            }
        )
    }

    public func remoteChecksum(
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        algorithm: ChecksumAlgorithm,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> String? {
        _ = relativePath
        guard !isCancelled(), !Task.isCancelled else { return nil }
        guard algorithm == .md5, let rawMD5 = snapshot?.remoteMD5 else { return nil }
        return RemoteChecksumService.normalizedHexDigest(rawMD5, for: .md5)
    }

    public func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL {
        let fileID = snapshot?.remoteID ?? ""
        return try await stageRemoteTempFile(
            prefix: "gotoo-cloud-sync-",
            relativePath: relativePath,
            isCancelled: isCancelled,
            beforeStage: {
                guard !fileID.isEmpty else {
                    throw FileOpError(message: "\(relativePath): 缺少云端文件 ID")
                }
            },
            download: { dest, filename in
                try await service.downloadFile(
                    account: account,
                    fileID: fileID,
                    filename: filename,
                    mimeType: snapshot?.mimeType,
                    to: dest
                ).get()
            }
        )
    }

    public func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        try await writeFromLocalFile(
            localURL,
            relativePath: relativePath,
            snapshot: snapshot,
            directoryCache: nil,
            isCancelled: isCancelled
        )
    }

    public func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        directoryCache: SyncDirectoryCache?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        var currentParentID = rootFolderID
        if segments.count > 1 {
            let acct = account
            let svc = service
            var accum = ""
            for dirSeg in segments.dropLast() {
                if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
                accum = accum.isEmpty ? dirSeg : "\(accum)/\(dirSeg)"
                let parentID = currentParentID
                let segmentName = dirSeg
                let dirCache = directoryCache
                let resolveSegment: @Sendable () async throws -> String = {
                    if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
                    let existing = try await svc.listDirectory(account: acct, folderID: parentID).get()
                    if let matched = existing.first(where: { $0.isDirectory && $0.name == segmentName }),
                        let matchedID = matched.remoteID ?? CloudLocationURL.parse(matched.url)?.remoteID,
                        !matchedID.isEmpty
                    {
                        return matchedID
                    }
                    let created = try await svc.createFolder(account: acct, parentFolderID: parentID, name: segmentName).get()
                    guard let createdID = created.remoteID ?? CloudLocationURL.parse(created.url)?.remoteID, !createdID.isEmpty else {
                        throw FileOpError(message: "创建云端目录失败：\(segmentName)")
                    }
                    await dirCache?.markEmptyFolder(folderID: createdID)
                    return createdID
                }
                if let directoryCache {
                    currentParentID = try await directoryCache.resolveFolderID(for: accum, resolve: resolveSegment)
                } else {
                    currentParentID = try await resolveSegment()
                }
            }
        }
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        let filename = segments.last ?? localURL.lastPathComponent
        var existingFileID = snapshot?.remoteID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if existingFileID?.isEmpty != false, account.provider == .googleDrive {
            if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
            if let directoryCache {
                let svc = service
                let acct = account
                let parentID = currentParentID
                existingFileID = try await directoryCache.resolveExistingFileID(
                    inFolderID: parentID,
                    filename: filename
                ) {
                    if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
                    let parentEntries = try await svc.listDirectory(account: acct, folderID: parentID).get()
                    var files: [String: String] = [:]
                    for entry in parentEntries where !entry.isDirectory {
                        if let entryID = entry.remoteID ?? CloudLocationURL.parse(entry.url)?.remoteID, !entryID.isEmpty {
                            files[entry.name] = entryID
                        }
                    }
                    return files
                }
            } else {
                let parentEntries = try await service.listDirectory(account: account, folderID: currentParentID).get()
                if let matchedFile = parentEntries.first(where: { !$0.isDirectory && $0.name == filename }),
                    let matchedID = matchedFile.remoteID ?? CloudLocationURL.parse(matchedFile.url)?.remoteID,
                    !matchedID.isEmpty
                {
                    existingFileID = matchedID
                }
            }
        }
        _ = try await service.uploadFile(
            account: account,
            localURL: localURL,
            parentFolderID: currentParentID,
            filename: filename,
            existingFileID: (existingFileID?.isEmpty == false) ? existingFileID : nil
        ).get()
    }

    public func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws {
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        _ = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        guard let fileID = snapshot?.remoteID, !fileID.isEmpty else {
            throw FileOpError(message: "\(relativePath): 缺少云端文件 ID")
        }
        let res = await service.trash(account: account, fileID: fileID)
        if case .failure(let err) = res {
            throw err
        }
    }
}

public enum FolderSyncService {

    private struct SnapshotListingError: Error, Sendable {
        let endpointName: String
        let message: String
    }

    private enum ItemExecutionOutcome: Sendable {
        case succeeded(trashRecord: LocalSyncTrashRecord?)
        case failed(error: String, path: String)
        case cancelled
        case skipped
    }

    private static func estimatedTransferBytes(
        for item: FolderSyncItem,
        leftSnapshot: SyncFileSnapshot? = nil,
        rightSnapshot: SyncFileSnapshot? = nil
    ) -> Int64 {
        switch item.action {
        case .copyToRight:
            return max(0, item.leftSize ?? leftSnapshot?.size ?? item.leftSnapshot?.size ?? 0)
        case .copyToLeft:
            return max(0, item.rightSize ?? rightSnapshot?.size ?? item.rightSnapshot?.size ?? 0)
        case .trashRight, .trashLeft, .skip:
            return 0
        }
    }

    private static func fetchFallbackSnapshots(
        endpoint: any SyncEndpoint,
        needed: Bool,
        options: FolderSyncOptions,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> [String: SyncFileSnapshot] {
        guard needed else { return [:] }
        do {
            return try await endpoint.listSnapshots(options: options, isCancelled: isCancelled)
        } catch is CancellationError {
            throw CancellationError()
        } catch let err as FileOpError {
            throw SnapshotListingError(endpointName: endpoint.displayName, message: err.message)
        } catch {
            let mapped = UserFacingErrorMapper.map(error)
            throw SnapshotListingError(endpointName: endpoint.displayName, message: mapped.inlineSummary)
        }
    }

    public static func scanPlan(
        left: any SyncEndpoint,
        right: any SyncEndpoint,
        options: FolderSyncOptions,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: (@Sendable (_ completed: Int, _ total: Int) -> Void)? = nil
    ) async throws -> FolderSyncPlan {
        if isCancelled() || Task.isCancelled {
            return FolderSyncPlan(items: [], leftSnapshots: [:], rightSnapshots: [:])
        }
        async let leftFilesTask = left.listSnapshotsWithSkipCount(options: options, isCancelled: isCancelled)
        async let rightFilesTask = right.listSnapshotsWithSkipCount(options: options, isCancelled: isCancelled)
        let (leftResult, rightResult) = try await (leftFilesTask, rightFilesTask)
        let leftFiles = leftResult.snapshots
        let rightFiles = rightResult.snapshots
        let totalSkipped = leftResult.skippedCount + rightResult.skippedCount
        if isCancelled() || Task.isCancelled {
            return FolderSyncPlan(items: [], leftSnapshots: [:], rightSnapshots: [:])
        }
        var items = buildDiffItems(leftFiles: leftFiles, rightFiles: rightFiles, options: options, isCancelled: isCancelled)
        if options.compareContentByHash {
            let existingPaths = Set(items.map(\.relativePath))
            let candidatePaths = Set(leftFiles.keys).intersection(rightFiles.keys).subtracting(existingPaths).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
            var candidates: [(relativePath: String, left: SyncFileSnapshot, right: SyncFileSnapshot)] = []
            candidates.reserveCapacity(candidatePaths.count)
            for rel in candidatePaths {
                guard let l = leftFiles[rel], let r = rightFiles[rel], l.size == r.size else { continue }
                let timeDiff = l.modified.timeIntervalSince(r.modified)
                guard abs(timeDiff) <= 1.0 else { continue }
                candidates.append((relativePath: rel, left: l, right: r))
            }

            if !candidates.isEmpty {
                let concurrencyLimit = max(1, min(left.maxConcurrentOperations, right.maxConcurrentOperations))
                let totalCandidates = candidates.count
                onProgress?(0, totalCandidates)

                let needsRemotePrefetch = left.localRootURL == nil || right.localRootURL == nil
                let prefetchCandidates = candidates.filter { candidate in
                    let hasLeftMD5 = candidate.left.remoteMD5.flatMap { RemoteChecksumService.normalizedHexDigest($0, for: .md5) } != nil
                    let hasRightMD5 = candidate.right.remoteMD5.flatMap { RemoteChecksumService.normalizedHexDigest($0, for: .md5) } != nil
                    return !(hasLeftMD5 && hasRightMD5)
                }
                let leftPreResolvedDigests: [String: String]?
                let rightPreResolvedDigests: [String: String]?
                if needsRemotePrefetch && !prefetchCandidates.isEmpty {
                    async let leftPrefetchTask: [String: String]? =
                        left.localRootURL == nil
                        ? left.remoteChecksums(
                            for: prefetchCandidates.map { (relativePath: $0.relativePath, snapshot: $0.left) },
                            algorithm: .sha256,
                            isCancelled: isCancelled
                        )
                        : nil
                    async let rightPrefetchTask: [String: String]? =
                        right.localRootURL == nil
                        ? right.remoteChecksums(
                            for: prefetchCandidates.map { (relativePath: $0.relativePath, snapshot: $0.right) },
                            algorithm: .sha256,
                            isCancelled: isCancelled
                        )
                        : nil
                    (leftPreResolvedDigests, rightPreResolvedDigests) = await (leftPrefetchTask, rightPrefetchTask)
                    if isCancelled() || Task.isCancelled {
                        return FolderSyncPlan(items: [], leftSnapshots: [:], rightSnapshots: [:])
                    }
                } else {
                    leftPreResolvedDigests = nil
                    rightPreResolvedDigests = nil
                }

                let (contentDiffItems, wasCancelled) = await withTaskGroup(
                    of: (String, SyncFileSnapshot, SyncFileSnapshot, Bool).self,
                    returning: ([FolderSyncItem], Bool).self
                ) { group in
                    var nextIndex = 0
                    var inFlight = 0
                    var completedCount = 0
                    var discovered: [FolderSyncItem] = []
                    var cancelled = false

                    while nextIndex < candidates.count && inFlight < concurrencyLimit {
                        if isCancelled() || Task.isCancelled {
                            cancelled = true
                            break
                        }
                        let candidate = candidates[nextIndex]
                        nextIndex += 1
                        inFlight += 1
                        group.addTask {
                            let differs = await endpointsHaveDifferentContent(
                                relativePath: candidate.relativePath,
                                left: left,
                                leftSnapshot: candidate.left,
                                right: right,
                                rightSnapshot: candidate.right,
                                leftPreResolvedDigests: leftPreResolvedDigests,
                                rightPreResolvedDigests: rightPreResolvedDigests,
                                isCancelled: isCancelled
                            )
                            return (candidate.relativePath, candidate.left, candidate.right, differs)
                        }
                    }

                    if cancelled {
                        group.cancelAll()
                    }

                    while let (rel, l, r, differs) = await group.next() {
                        inFlight -= 1
                        if isCancelled() || Task.isCancelled {
                            if !cancelled {
                                cancelled = true
                                group.cancelAll()
                            }
                            continue
                        }
                        completedCount += 1
                        onProgress?(completedCount, totalCandidates)
                        if differs {
                            let action: FolderSyncAction
                            switch options.mode {
                            case .updateRight:
                                action = .copyToRight
                            case .updateLeft:
                                action = .copyToLeft
                            case .twoWay:
                                action = .skip
                            }
                            discovered.append(
                                FolderSyncItem(
                                    id: rel,
                                    relativePath: rel,
                                    status: .contentDiff,
                                    action: action,
                                    isIncluded: action != .skip,
                                    leftSize: l.size,
                                    rightSize: r.size,
                                    leftModified: l.modified,
                                    rightModified: r.modified,
                                    leftSnapshot: l,
                                    rightSnapshot: r
                                )
                            )
                        }
                        if !cancelled && nextIndex < candidates.count {
                            let candidate = candidates[nextIndex]
                            nextIndex += 1
                            inFlight += 1
                            group.addTask {
                                let differs = await endpointsHaveDifferentContent(
                                    relativePath: candidate.relativePath,
                                    left: left,
                                    leftSnapshot: candidate.left,
                                    right: right,
                                    rightSnapshot: candidate.right,
                                    leftPreResolvedDigests: leftPreResolvedDigests,
                                    rightPreResolvedDigests: rightPreResolvedDigests,
                                    isCancelled: isCancelled
                                )
                                return (candidate.relativePath, candidate.left, candidate.right, differs)
                            }
                        }
                    }

                    return (discovered, cancelled)
                }

                if wasCancelled || isCancelled() || Task.isCancelled {
                    return FolderSyncPlan(items: [], leftSnapshots: [:], rightSnapshots: [:])
                }
                items.append(contentsOf: contentDiffItems)
                items.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
            }
        }
        return FolderSyncPlan(items: items, leftSnapshots: leftFiles, rightSnapshots: rightFiles, skippedCount: totalSkipped)
    }

    private static func computeDigestForEndpoint(
        endpoint: any SyncEndpoint,
        relativePath: String,
        snapshot: SyncFileSnapshot,
        preResolvedDigests: [String: String]? = nil,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> String? {
        if isCancelled() || Task.isCancelled {
            return nil
        }
        if let localRoot = endpoint.localRootURL {
            guard case .success(let segments) = validatedRelativeSegments(for: relativePath) else { return nil }
            let taskCancelled = OSAllocatedUnfairLock(initialState: false)
            return await withTaskCancellationHandler {
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    let combinedCancelled: @Sendable () -> Bool = { isCancelled() || taskCancelled.withLock { $0 } }
                    if combinedCancelled() { return nil }
                    let resolvedRoot = localRoot.resolvingSymlinksInPath().standardizedFileURL
                    guard case .success(let fileURL) = validateContainedPath(segments: segments, under: resolvedRoot, relativePath: relativePath) else {
                        return nil
                    }
                    return try? SyncCompareService.computeSHA256(for: fileURL, isCancelled: combinedCancelled)
                }
            } onCancel: {
                taskCancelled.withLock { $0 = true }
            }
        }
        if let preResolvedDigests {
            if let remoteSHA256 = preResolvedDigests[relativePath] {
                return remoteSHA256
            }
        } else if let remoteSHA256 = await endpoint.remoteChecksum(
            relativePath: relativePath,
            snapshot: snapshot,
            algorithm: .sha256,
            isCancelled: isCancelled
        ) {
            return remoteSHA256
        }
        guard let tempFile = try? await endpoint.readToLocalTempFile(relativePath: relativePath, snapshot: snapshot, isCancelled: isCancelled) else {
            return nil
        }
        defer {
            let parentDir = tempFile.deletingLastPathComponent()
            if parentDir.lastPathComponent.hasPrefix("gotoo-") {
                try? FileManager.default.removeItem(at: parentDir)
            } else {
                try? FileManager.default.removeItem(at: tempFile)
            }
        }
        if isCancelled() || Task.isCancelled {
            return nil
        }
        return try? await SyncCompareService.computeSHA256Async(for: tempFile, isCancelled: isCancelled)
    }

    private static func endpointsHaveDifferentContent(
        relativePath: String,
        left: any SyncEndpoint,
        leftSnapshot: SyncFileSnapshot,
        right: any SyncEndpoint,
        rightSnapshot: SyncFileSnapshot,
        leftPreResolvedDigests: [String: String]? = nil,
        rightPreResolvedDigests: [String: String]? = nil,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> Bool {
        if isCancelled() || Task.isCancelled {
            return false
        }
        if let leftRoot = left.localRootURL, let rightRoot = right.localRootURL {
            guard case .success(let segments) = validatedRelativeSegments(for: relativePath) else { return false }
            let taskCancelled = OSAllocatedUnfairLock(initialState: false)
            return await withTaskCancellationHandler {
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    let combinedCancelled: @Sendable () -> Bool = { isCancelled() || taskCancelled.withLock { $0 } }
                    if combinedCancelled() { return false }
                    let resolvedLeftRoot = leftRoot.resolvingSymlinksInPath().standardizedFileURL
                    let resolvedRightRoot = rightRoot.resolvingSymlinksInPath().standardizedFileURL
                    guard case .success(let leftURL) = validateContainedPath(segments: segments, under: resolvedLeftRoot, relativePath: relativePath),
                        case .success(let rightURL) = validateContainedPath(segments: segments, under: resolvedRightRoot, relativePath: relativePath)
                    else {
                        return false
                    }
                    return SyncCompareService.filesHaveDifferentContent(
                        leftURL: leftURL,
                        rightURL: rightURL,
                        isCancelled: combinedCancelled
                    ) == true
                }
            } onCancel: {
                taskCancelled.withLock { $0 = true }
            }
        }
        if let leftMD5 = leftSnapshot.remoteMD5.flatMap({ RemoteChecksumService.normalizedHexDigest($0, for: .md5) }),
            let rightMD5 = rightSnapshot.remoteMD5.flatMap({ RemoteChecksumService.normalizedHexDigest($0, for: .md5) })
        {
            return leftMD5 != rightMD5
        }
        async let leftHash = computeDigestForEndpoint(
            endpoint: left,
            relativePath: relativePath,
            snapshot: leftSnapshot,
            preResolvedDigests: leftPreResolvedDigests,
            isCancelled: isCancelled
        )
        async let rightHash = computeDigestForEndpoint(
            endpoint: right,
            relativePath: relativePath,
            snapshot: rightSnapshot,
            preResolvedDigests: rightPreResolvedDigests,
            isCancelled: isCancelled
        )
        guard let lDigest = await leftHash, let rDigest = await rightHash else { return false }
        return lDigest != rDigest
    }

    public static func scan(
        left: any SyncEndpoint,
        right: any SyncEndpoint,
        options: FolderSyncOptions,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async throws -> [FolderSyncItem] {
        try await scanPlan(left: left, right: right, options: options, isCancelled: isCancelled).items
    }

    public static func execute(
        plan: FolderSyncPlan,
        itemsOverride: [FolderSyncItem]? = nil,
        left: any SyncEndpoint,
        right: any SyncEndpoint,
        journal: TransactionJournal? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: (@Sendable (FolderSyncProgress) -> Void)? = nil
    ) async -> FolderSyncExecutionResult {
        await execute(
            items: itemsOverride ?? plan.items,
            left: left,
            right: right,
            leftSnapshots: plan.leftSnapshots,
            rightSnapshots: plan.rightSnapshots,
            journal: journal,
            isCancelled: isCancelled,
            onProgress: onProgress
        )
    }

    public static func execute(
        items: [FolderSyncItem],
        left: any SyncEndpoint,
        right: any SyncEndpoint,
        leftSnapshots: [String: SyncFileSnapshot] = [:],
        rightSnapshots: [String: SyncFileSnapshot] = [:],
        journal: TransactionJournal? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
    ) async -> FolderSyncExecutionResult {
        await execute(
            items: items,
            left: left,
            right: right,
            leftSnapshots: leftSnapshots,
            rightSnapshots: rightSnapshots,
            journal: journal,
            isCancelled: isCancelled,
            onProgress: { (progress: FolderSyncProgress) in
                onProgress(progress.completedCount, progress.totalCount)
            }
        )
    }

    public static func execute(
        items: [FolderSyncItem],
        left: any SyncEndpoint,
        right: any SyncEndpoint,
        leftSnapshots: [String: SyncFileSnapshot] = [:],
        rightSnapshots: [String: SyncFileSnapshot] = [:],
        journal: TransactionJournal? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: (@Sendable (FolderSyncProgress) -> Void)? = nil
    ) async -> FolderSyncExecutionResult {
        if let leftURL = left.localRootURL, let rightURL = right.localRootURL {
            let taskCancelled = OSAllocatedUnfairLock(initialState: false)
            return await withTaskCancellationHandler {
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    let combinedCancelled: @Sendable () -> Bool = {
                        isCancelled() || taskCancelled.withLock { $0 }
                    }
                    return execute(
                        items: items,
                        leftRoot: leftURL,
                        rightRoot: rightURL,
                        journal: journal,
                        isCancelled: combinedCancelled,
                        onProgress: onProgress
                    )
                }
            } onCancel: {
                taskCancelled.withLock { $0 = true }
            }
        }

        let active = items.filter { $0.isIncluded && $0.action != .skip }
        if active.isEmpty {
            return FolderSyncExecutionResult(
                succeeded: 0,
                failed: 0,
                cancelled: false,
                errors: [],
                transactionID: nil,
                failedPaths: []
            )
        }
        if isCancelled() || Task.isCancelled {
            return FolderSyncExecutionResult(
                succeeded: 0,
                failed: 0,
                cancelled: true,
                errors: [],
                transactionID: nil,
                failedPaths: []
            )
        }

        let needsLeftFallback =
            left.requiresSnapshotForReadOrDelete
            && active.contains {
                ($0.action == .copyToRight || $0.action == .trashLeft)
                    && $0.leftSnapshot == nil
                    && leftSnapshots[$0.relativePath] == nil
            }
        let needsRightFallback =
            right.requiresSnapshotForReadOrDelete
            && active.contains {
                ($0.action == .copyToLeft || $0.action == .trashRight)
                    && $0.rightSnapshot == nil
                    && rightSnapshots[$0.relativePath] == nil
            }

        let leftFallbackSnaps: [String: SyncFileSnapshot]
        let rightFallbackSnaps: [String: SyncFileSnapshot]
        if needsLeftFallback || needsRightFallback {
            let fallbackOptions = FolderSyncOptions(includeHidden: true, excludePatterns: [])
            do {
                async let leftFallbackTask = fetchFallbackSnapshots(
                    endpoint: left,
                    needed: needsLeftFallback,
                    options: fallbackOptions,
                    isCancelled: isCancelled
                )
                async let rightFallbackTask = fetchFallbackSnapshots(
                    endpoint: right,
                    needed: needsRightFallback,
                    options: fallbackOptions,
                    isCancelled: isCancelled
                )
                (leftFallbackSnaps, rightFallbackSnaps) = try await (leftFallbackTask, rightFallbackTask)
            } catch is CancellationError {
                return FolderSyncExecutionResult(
                    succeeded: 0,
                    failed: 0,
                    cancelled: true,
                    errors: [],
                    transactionID: nil,
                    failedPaths: []
                )
            } catch let listingError as SnapshotListingError {
                if isCancelled() || Task.isCancelled {
                    return FolderSyncExecutionResult(
                        succeeded: 0,
                        failed: 0,
                        cancelled: true,
                        errors: [],
                        transactionID: nil,
                        failedPaths: []
                    )
                }
                return FolderSyncExecutionResult(
                    succeeded: 0,
                    failed: active.count,
                    cancelled: false,
                    errors: ["\(listingError.endpointName): \(listingError.message)"],
                    transactionID: nil,
                    failedPaths: active.map(\.relativePath)
                )
            } catch {
                if isCancelled() || Task.isCancelled {
                    return FolderSyncExecutionResult(
                        succeeded: 0,
                        failed: 0,
                        cancelled: true,
                        errors: [],
                        transactionID: nil,
                        failedPaths: []
                    )
                }
                let detail = (error as? FileOpError)?.message ?? UserFacingErrorMapper.map(error).inlineSummary
                return FolderSyncExecutionResult(
                    succeeded: 0,
                    failed: active.count,
                    cancelled: false,
                    errors: [detail],
                    transactionID: nil,
                    failedPaths: active.map(\.relativePath)
                )
            }
        } else {
            leftFallbackSnaps = [:]
            rightFallbackSnaps = [:]
        }

        if isCancelled() || Task.isCancelled {
            return FolderSyncExecutionResult(
                succeeded: 0,
                failed: 0,
                cancelled: true,
                errors: [],
                transactionID: nil,
                failedPaths: []
            )
        }

        let totalBytes = active.reduce(Int64(0)) { partial, item in
            let lSnap = item.leftSnapshot ?? leftSnapshots[item.relativePath] ?? leftFallbackSnaps[item.relativePath]
            let rSnap = item.rightSnapshot ?? rightSnapshots[item.relativePath] ?? rightFallbackSnaps[item.relativePath]
            return partial + estimatedTransferBytes(for: item, leftSnapshot: lSnap, rightSnapshot: rSnap)
        }
        onProgress?(
            FolderSyncProgress(
                completedCount: 0,
                totalCount: active.count,
                activePath: active.first?.relativePath ?? "",
                transferredBytes: 0,
                totalBytes: totalBytes
            ))

        let leftDirectoryCache = SyncDirectoryCache()
        let rightDirectoryCache = SyncDirectoryCache()
        let concurrencyLimit = max(1, min(left.maxConcurrentOperations, right.maxConcurrentOperations))

        let rawOutcomes: [(Int, ItemExecutionOutcome)]
        let groupCancelled: Bool

        if (left is SFTPSyncEndpoint) || (right is SFTPSyncEndpoint) {
            let progressTracker = SyncExecutionProgressTracker(
                totalCount: active.count,
                totalBytes: totalBytes,
                onProgress: onProgress
            )
            (rawOutcomes, groupCancelled) = await executeWithSFTPBatching(
                active: active,
                left: left,
                right: right,
                leftSnapshots: leftSnapshots,
                rightSnapshots: rightSnapshots,
                leftFallbackSnaps: leftFallbackSnaps,
                rightFallbackSnaps: rightFallbackSnaps,
                leftDirectoryCache: leftDirectoryCache,
                rightDirectoryCache: rightDirectoryCache,
                concurrencyLimit: concurrencyLimit,
                progressTracker: progressTracker,
                isCancelled: isCancelled
            )
        } else {
            (rawOutcomes, groupCancelled) = await withTaskGroup(
                of: (Int, ItemExecutionOutcome, Int64, String).self
            ) { group -> ([(Int, ItemExecutionOutcome)], Bool) in
                var nextIndex = 0
                var inFlight = 0
                var completedCount = 0
                var transferredBytes: Int64 = 0
                var collected: [(Int, ItemExecutionOutcome)] = []
                collected.reserveCapacity(active.count)
                var cancelledFlag = false

                while nextIndex < active.count && inFlight < concurrencyLimit {
                    if isCancelled() || Task.isCancelled {
                        cancelledFlag = true
                        break
                    }
                    let idx = nextIndex
                    let item = active[idx]
                    nextIndex += 1
                    inFlight += 1
                    let leftSnap = item.leftSnapshot ?? leftSnapshots[item.relativePath] ?? leftFallbackSnaps[item.relativePath]
                    let rightSnap = item.rightSnapshot ?? rightSnapshots[item.relativePath] ?? rightFallbackSnaps[item.relativePath]
                    let itemBytes = estimatedTransferBytes(for: item, leftSnapshot: leftSnap, rightSnapshot: rightSnap)
                    group.addTask {
                        let outcome = await executeSingleItem(
                            item,
                            left: left,
                            right: right,
                            leftSnapshot: leftSnap,
                            rightSnapshot: rightSnap,
                            leftDirectoryCache: leftDirectoryCache,
                            rightDirectoryCache: rightDirectoryCache,
                            isCancelled: isCancelled
                        )
                        return (idx, outcome, itemBytes, item.relativePath)
                    }
                }

                while let result = await group.next() {
                    inFlight -= 1
                    collected.append((result.0, result.1))
                    switch result.1 {
                    case .succeeded:
                        completedCount += 1
                        transferredBytes += result.2
                    case .failed:
                        completedCount += 1
                    case .cancelled:
                        cancelledFlag = true
                    case .skipped:
                        completedCount += 1
                    }
                    onProgress?(
                        FolderSyncProgress(
                            completedCount: completedCount,
                            totalCount: active.count,
                            activePath: result.3,
                            transferredBytes: transferredBytes,
                            totalBytes: totalBytes
                        ))
                    if isCancelled() || Task.isCancelled {
                        cancelledFlag = true
                    }
                    if !cancelledFlag && nextIndex < active.count {
                        let idx = nextIndex
                        let item = active[idx]
                        nextIndex += 1
                        inFlight += 1
                        let leftSnap = item.leftSnapshot ?? leftSnapshots[item.relativePath] ?? leftFallbackSnaps[item.relativePath]
                        let rightSnap = item.rightSnapshot ?? rightSnapshots[item.relativePath] ?? rightFallbackSnaps[item.relativePath]
                        let itemBytes = estimatedTransferBytes(for: item, leftSnapshot: leftSnap, rightSnapshot: rightSnap)
                        group.addTask {
                            let outcome = await executeSingleItem(
                                item,
                                left: left,
                                right: right,
                                leftSnapshot: leftSnap,
                                rightSnapshot: rightSnap,
                                leftDirectoryCache: leftDirectoryCache,
                                rightDirectoryCache: rightDirectoryCache,
                                isCancelled: isCancelled
                            )
                            return (idx, outcome, itemBytes, item.relativePath)
                        }
                    }
                }

                return (collected, cancelledFlag)
            }
        }

        let txID = UUID()
        var ops: [TransactionOpRecord] = []
        var succeeded = 0
        var failed = 0
        var wasCancelled = groupCancelled
        var errors: [String] = []
        var failedPaths: [String] = []

        for (_, outcome) in rawOutcomes.sorted(by: { $0.0 < $1.0 }) {
            switch outcome {
            case .succeeded(let trashRecord):
                succeeded += 1
                if let trashRecord {
                    ops.append(
                        TransactionOpRecord(
                            txID: txID,
                            seq: ops.count,
                            kind: .moveToTrash,
                            srcPath: trashRecord.srcPath,
                            dstPath: nil,
                            trashedPath: trashRecord.trashedPath,
                            prevMetadataJSON: trashRecord.replacedByOverwrite ? "replaced_by_overwrite" : nil
                        ))
                }
            case .failed(let error, let path):
                failed += 1
                errors.append(error)
                failedPaths.append(path)
            case .cancelled:
                wasCancelled = true
            case .skipped:
                break
            }
        }

        var recordedID: UUID?
        if let journal, !ops.isEmpty {
            if let rec = try? journal.recordTransaction(
                id: txID,
                origin: "folder_sync",
                title: String(
                    format: GotooL10n.text(
                        "folderSync.journal.transactionTitle",
                        defaultValue: "Folder Sync: %@ ⇄ %@"
                    ),
                    left.displayName,
                    right.displayName
                ),
                ops: ops
            ) {
                recordedID = rec.id
            }
        }

        return FolderSyncExecutionResult(
            succeeded: succeeded,
            failed: failed,
            cancelled: wasCancelled,
            errors: errors,
            transactionID: recordedID,
            failedPaths: failedPaths
        )
    }

    private struct IndexedSyncWorkItem: Sendable {
        let index: Int
        let item: FolderSyncItem
        let leftSnapshot: SyncFileSnapshot?
        let rightSnapshot: SyncFileSnapshot?
        let estimatedBytes: Int64
    }

    private final class SyncExecutionProgressTracker: Sendable {
        private struct State: Sendable {
            var completedCount: Int = 0
            var transferredBytes: Int64 = 0
            var reportedIndices: Set<Int> = []
        }

        private let state = OSAllocatedUnfairLock(initialState: State())
        private let totalCount: Int
        private let totalBytes: Int64
        private let onProgress: (@Sendable (FolderSyncProgress) -> Void)?

        init(totalCount: Int, totalBytes: Int64, onProgress: (@Sendable (FolderSyncProgress) -> Void)?) {
            self.totalCount = totalCount
            self.totalBytes = totalBytes
            self.onProgress = onProgress
        }

        func recordItem(index: Int, path: String, bytes: Int64, addBytes: Bool) {
            let progress: FolderSyncProgress? = state.withLock { state in
                guard state.reportedIndices.insert(index).inserted else { return nil }
                state.completedCount += 1
                if addBytes {
                    state.transferredBytes += max(0, bytes)
                }
                return FolderSyncProgress(
                    completedCount: state.completedCount,
                    totalCount: totalCount,
                    activePath: path,
                    transferredBytes: state.transferredBytes,
                    totalBytes: totalBytes
                )
            }
            if let progress {
                onProgress?(progress)
            }
        }
    }

    private static func executeWithSFTPBatching(
        active: [FolderSyncItem],
        left: any SyncEndpoint,
        right: any SyncEndpoint,
        leftSnapshots: [String: SyncFileSnapshot],
        rightSnapshots: [String: SyncFileSnapshot],
        leftFallbackSnaps: [String: SyncFileSnapshot],
        rightFallbackSnaps: [String: SyncFileSnapshot],
        leftDirectoryCache: SyncDirectoryCache,
        rightDirectoryCache: SyncDirectoryCache,
        concurrencyLimit: Int,
        progressTracker: SyncExecutionProgressTracker,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> ([(Int, ItemExecutionOutcome)], Bool) {
        let leftSFTP = left as? SFTPSyncEndpoint
        let rightSFTP = right as? SFTPSyncEndpoint

        var uploadToRight: [IndexedSyncWorkItem] = []
        var uploadToLeft: [IndexedSyncWorkItem] = []
        var downloadFromRight: [IndexedSyncWorkItem] = []
        var downloadFromLeft: [IndexedSyncWorkItem] = []
        var deleteRight: [IndexedSyncWorkItem] = []
        var deleteLeft: [IndexedSyncWorkItem] = []
        var remaining: [IndexedSyncWorkItem] = []

        for (idx, item) in active.enumerated() {
            let leftSnap = item.leftSnapshot ?? leftSnapshots[item.relativePath] ?? leftFallbackSnaps[item.relativePath]
            let rightSnap = item.rightSnapshot ?? rightSnapshots[item.relativePath] ?? rightFallbackSnaps[item.relativePath]
            let bytes = estimatedTransferBytes(for: item, leftSnapshot: leftSnap, rightSnapshot: rightSnap)
            let work = IndexedSyncWorkItem(
                index: idx,
                item: item,
                leftSnapshot: leftSnap,
                rightSnapshot: rightSnap,
                estimatedBytes: bytes
            )

            switch item.action {
            case .copyToRight:
                if let rightSFTP, leftSFTP == nil {
                    if bytes > rightSFTP.batchOptions.resumableThresholdBytes {
                        remaining.append(work)
                    } else {
                        uploadToRight.append(work)
                    }
                } else if let leftSFTP, rightSFTP == nil {
                    if bytes > leftSFTP.batchOptions.resumableThresholdBytes {
                        remaining.append(work)
                    } else {
                        downloadFromLeft.append(work)
                    }
                } else {
                    remaining.append(work)
                }
            case .copyToLeft:
                if let leftSFTP, rightSFTP == nil {
                    if bytes > leftSFTP.batchOptions.resumableThresholdBytes {
                        remaining.append(work)
                    } else {
                        uploadToLeft.append(work)
                    }
                } else if let rightSFTP, leftSFTP == nil {
                    if bytes > rightSFTP.batchOptions.resumableThresholdBytes {
                        remaining.append(work)
                    } else {
                        downloadFromRight.append(work)
                    }
                } else {
                    remaining.append(work)
                }
            case .trashRight:
                if rightSFTP != nil {
                    deleteRight.append(work)
                } else {
                    remaining.append(work)
                }
            case .trashLeft:
                if leftSFTP != nil {
                    deleteLeft.append(work)
                } else {
                    remaining.append(work)
                }
            case .skip:
                remaining.append(work)
            }
        }

        if uploadToRight.count == 1 {
            remaining.append(contentsOf: uploadToRight)
            uploadToRight.removeAll()
        }
        if uploadToLeft.count == 1 {
            remaining.append(contentsOf: uploadToLeft)
            uploadToLeft.removeAll()
        }
        if downloadFromRight.count == 1 {
            remaining.append(contentsOf: downloadFromRight)
            downloadFromRight.removeAll()
        }
        if downloadFromLeft.count == 1 {
            remaining.append(contentsOf: downloadFromLeft)
            downloadFromLeft.removeAll()
        }

        var collected: [(Int, ItemExecutionOutcome)] = []
        collected.reserveCapacity(active.count)
        var cancelledFlag = false

        if !cancelledFlag, let rightSFTP, !uploadToRight.isEmpty {
            let (outcomes, wasCancelled) = await executeBatchedSFTPUploads(
                workItems: uploadToRight,
                source: left,
                destination: rightSFTP,
                destDirectoryCache: rightDirectoryCache,
                sourceSnapshot: { $0.leftSnapshot },
                progressTracker: progressTracker,
                isCancelled: isCancelled
            )
            collected.append(contentsOf: outcomes)
            if wasCancelled { cancelledFlag = true }
        }

        if !cancelledFlag, let leftSFTP, !uploadToLeft.isEmpty {
            let (outcomes, wasCancelled) = await executeBatchedSFTPUploads(
                workItems: uploadToLeft,
                source: right,
                destination: leftSFTP,
                destDirectoryCache: leftDirectoryCache,
                sourceSnapshot: { $0.rightSnapshot },
                progressTracker: progressTracker,
                isCancelled: isCancelled
            )
            collected.append(contentsOf: outcomes)
            if wasCancelled { cancelledFlag = true }
        }

        if !cancelledFlag, let rightSFTP, !downloadFromRight.isEmpty {
            let (outcomes, wasCancelled) = await executeBatchedSFTPDownloads(
                workItems: downloadFromRight,
                source: rightSFTP,
                destination: left,
                destDirectoryCache: leftDirectoryCache,
                destSnapshot: { $0.leftSnapshot },
                progressTracker: progressTracker,
                isCancelled: isCancelled
            )
            collected.append(contentsOf: outcomes)
            if wasCancelled { cancelledFlag = true }
        }

        if !cancelledFlag, let leftSFTP, !downloadFromLeft.isEmpty {
            let (outcomes, wasCancelled) = await executeBatchedSFTPDownloads(
                workItems: downloadFromLeft,
                source: leftSFTP,
                destination: right,
                destDirectoryCache: rightDirectoryCache,
                destSnapshot: { $0.rightSnapshot },
                progressTracker: progressTracker,
                isCancelled: isCancelled
            )
            collected.append(contentsOf: outcomes)
            if wasCancelled { cancelledFlag = true }
        }

        if !cancelledFlag, let rightSFTP, !deleteRight.isEmpty {
            let (outcomes, wasCancelled) = await executeBatchedSFTPDeletes(
                workItems: deleteRight,
                endpoint: rightSFTP,
                progressTracker: progressTracker,
                isCancelled: isCancelled
            )
            collected.append(contentsOf: outcomes)
            if wasCancelled { cancelledFlag = true }
        }

        if !cancelledFlag, let leftSFTP, !deleteLeft.isEmpty {
            let (outcomes, wasCancelled) = await executeBatchedSFTPDeletes(
                workItems: deleteLeft,
                endpoint: leftSFTP,
                progressTracker: progressTracker,
                isCancelled: isCancelled
            )
            collected.append(contentsOf: outcomes)
            if wasCancelled { cancelledFlag = true }
        }

        if !cancelledFlag, !remaining.isEmpty {
            let (singleOutcomes, singleCancelled) = await withTaskGroup(
                of: (Int, ItemExecutionOutcome, Int64, String).self
            ) { group -> ([(Int, ItemExecutionOutcome)], Bool) in
                var nextIndex = 0
                var inFlight = 0
                var singleCollected: [(Int, ItemExecutionOutcome)] = []
                singleCollected.reserveCapacity(remaining.count)
                var localCancelled = false

                while nextIndex < remaining.count && inFlight < concurrencyLimit {
                    if isCancelled() || Task.isCancelled {
                        localCancelled = true
                        break
                    }
                    let work = remaining[nextIndex]
                    nextIndex += 1
                    inFlight += 1
                    group.addTask {
                        let outcome = await executeSingleItem(
                            work.item,
                            left: left,
                            right: right,
                            leftSnapshot: work.leftSnapshot,
                            rightSnapshot: work.rightSnapshot,
                            leftDirectoryCache: leftDirectoryCache,
                            rightDirectoryCache: rightDirectoryCache,
                            isCancelled: isCancelled
                        )
                        return (work.index, outcome, work.estimatedBytes, work.item.relativePath)
                    }
                }

                while let result = await group.next() {
                    inFlight -= 1
                    singleCollected.append((result.0, result.1))
                    switch result.1 {
                    case .succeeded:
                        progressTracker.recordItem(index: result.0, path: result.3, bytes: result.2, addBytes: true)
                    case .failed, .skipped:
                        progressTracker.recordItem(index: result.0, path: result.3, bytes: 0, addBytes: false)
                    case .cancelled:
                        localCancelled = true
                    }
                    if isCancelled() || Task.isCancelled {
                        localCancelled = true
                    }
                    if !localCancelled && nextIndex < remaining.count {
                        let work = remaining[nextIndex]
                        nextIndex += 1
                        inFlight += 1
                        group.addTask {
                            let outcome = await executeSingleItem(
                                work.item,
                                left: left,
                                right: right,
                                leftSnapshot: work.leftSnapshot,
                                rightSnapshot: work.rightSnapshot,
                                leftDirectoryCache: leftDirectoryCache,
                                rightDirectoryCache: rightDirectoryCache,
                                isCancelled: isCancelled
                            )
                            return (work.index, outcome, work.estimatedBytes, work.item.relativePath)
                        }
                    }
                }
                return (singleCollected, localCancelled)
            }
            collected.append(contentsOf: singleOutcomes)
            if singleCancelled { cancelledFlag = true }
        }

        return (collected, cancelledFlag)
    }

    private static func executeBatchedSFTPUploads(
        workItems: [IndexedSyncWorkItem],
        source: any SyncEndpoint,
        destination: SFTPSyncEndpoint,
        destDirectoryCache: SyncDirectoryCache,
        sourceSnapshot: (IndexedSyncWorkItem) -> SyncFileSnapshot?,
        progressTracker: SyncExecutionProgressTracker,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> ([(Int, ItemExecutionOutcome)], Bool) {
        let chunkSize = max(1, destination.batchOptions.transferBatchSize)
        var outcomes: [(Int, ItemExecutionOutcome)] = []
        outcomes.reserveCapacity(workItems.count)
        let localSource = source as? LocalSyncEndpoint

        var start = 0
        while start < workItems.count {
            if isCancelled() || Task.isCancelled {
                return (outcomes, true)
            }
            let end = min(start + chunkSize, workItems.count)
            let chunk = Array(workItems[start..<end])
            start = end

            var stagedWork: [IndexedSyncWorkItem] = []
            var uploadItems: [NetworkService.SFTPUploadItem] = []
            var tempCleanupDirs: [URL] = []
            defer {
                for dir in tempCleanupDirs {
                    try? FileManager.default.removeItem(at: dir)
                }
            }

            for work in chunk {
                if isCancelled() || Task.isCancelled {
                    return (outcomes, true)
                }
                let rel = work.item.relativePath
                if case .failure(let err) = validatedRelativeSegments(for: rel) {
                    outcomes.append((work.index, .failed(error: err.message, path: rel)))
                    progressTracker.recordItem(index: work.index, path: rel, bytes: 0, addBytes: false)
                    continue
                }
                do {
                    let localURL: URL
                    if let localSource {
                        localURL = try localSource.validatedSourceURL(relativePath: rel, isCancelled: isCancelled)
                    } else {
                        let tempFile = try await source.readToLocalTempFile(
                            relativePath: rel,
                            snapshot: sourceSnapshot(work),
                            isCancelled: isCancelled
                        )
                        let parentDir = tempFile.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
                        let tmpRoot = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
                        tempCleanupDirs.append(parentDir != tmpRoot ? parentDir : tempFile)
                        localURL = tempFile
                    }
                    let remotePath = destination.remotePath(for: rel)
                    stagedWork.append(work)
                    uploadItems.append(
                        NetworkService.SFTPUploadItem(
                            localURL: localURL,
                            remotePath: remotePath,
                            byteSize: work.estimatedBytes
                        )
                    )
                } catch is CancellationError {
                    return (outcomes, true)
                } catch let err as FileOpError {
                    if isCancelled() || Task.isCancelled { return (outcomes, true) }
                    outcomes.append((work.index, .failed(error: "\(rel): \(err.message)", path: rel)))
                    progressTracker.recordItem(index: work.index, path: rel, bytes: 0, addBytes: false)
                } catch {
                    if isCancelled() || Task.isCancelled { return (outcomes, true) }
                    let mapped = UserFacingErrorMapper.map(error)
                    outcomes.append((work.index, .failed(error: "\(rel): \(mapped.inlineSummary)", path: rel)))
                    progressTracker.recordItem(index: work.index, path: rel, bytes: 0, addBytes: false)
                }
            }

            guard !stagedWork.isEmpty else { continue }

            let dirsReady = await destination.ensureDirectoriesBatch(
                for: stagedWork.map(\.item.relativePath),
                directoryCache: destDirectoryCache,
                isCancelled: isCancelled
            )
            if !dirsReady || isCancelled() || Task.isCancelled {
                return (outcomes, true)
            }

            let cfg = destination.config
            let pwd = destination.password
            let route = destination.tailscaleRoute
            let opts = destination.batchOptions
            let processBox = ActiveProcessBox()
            let immutableStaged = stagedWork
            let immutableUploads = uploadItems

            let batchResults: NetworkService.SFTPBatchItemResults = await withTaskCancellationHandler {
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    NetworkService.uploadSFTPBatchPerItem(
                        items: immutableUploads,
                        config: cfg,
                        password: pwd,
                        tailscaleRoute: route,
                        executableURL: opts.executableURL,
                        isCancelled: { isCancelled() || processBox.isCancelled },
                        onAskpassCreated: opts.onAskpassCreated,
                        onItemCompleted: { localIdx in
                            guard localIdx < immutableStaged.count else { return }
                            let work = immutableStaged[localIdx]
                            progressTracker.recordItem(
                                index: work.index,
                                path: work.item.relativePath,
                                bytes: work.estimatedBytes,
                                addBytes: true
                            )
                        },
                        onProcessCreated: { proc in
                            processBox.attach(proc)
                            opts.onProcessCreated?(proc)
                        }
                    )
                }
            } onCancel: {
                processBox.cancel()
            }

            for (localIdx, work) in stagedWork.enumerated() {
                if batchResults.succeededIndices.contains(localIdx) {
                    outcomes.append((work.index, .succeeded(trashRecord: nil)))
                    progressTracker.recordItem(
                        index: work.index,
                        path: work.item.relativePath,
                        bytes: work.estimatedBytes,
                        addBytes: true
                    )
                } else if let err = batchResults.failedErrors[localIdx] {
                    outcomes.append((work.index, .failed(error: "\(work.item.relativePath): \(err.message)", path: work.item.relativePath)))
                    progressTracker.recordItem(
                        index: work.index,
                        path: work.item.relativePath,
                        bytes: 0,
                        addBytes: false
                    )
                }
            }

            if batchResults.cancelled || isCancelled() || Task.isCancelled {
                return (outcomes, true)
            }
        }

        return (outcomes, false)
    }

    private static func executeBatchedSFTPDownloads(
        workItems: [IndexedSyncWorkItem],
        source: SFTPSyncEndpoint,
        destination: any SyncEndpoint,
        destDirectoryCache: SyncDirectoryCache,
        destSnapshot: (IndexedSyncWorkItem) -> SyncFileSnapshot?,
        progressTracker: SyncExecutionProgressTracker,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> ([(Int, ItemExecutionOutcome)], Bool) {
        let chunkSize = max(1, source.batchOptions.transferBatchSize)
        var outcomes: [(Int, ItemExecutionOutcome)] = []
        outcomes.reserveCapacity(workItems.count)
        let localDest = destination as? LocalSyncEndpoint

        var start = 0
        while start < workItems.count {
            if isCancelled() || Task.isCancelled {
                return (outcomes, true)
            }
            let end = min(start + chunkSize, workItems.count)
            let chunk = Array(workItems[start..<end])
            start = end

            let chunkTempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("gotoo-sftp-sync-batch-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: chunkTempDir, withIntermediateDirectories: true)
            } catch {
                let mapped = UserFacingErrorMapper.map(error)
                for work in chunk {
                    outcomes.append((work.index, .failed(error: "\(work.item.relativePath): \(mapped.inlineSummary)", path: work.item.relativePath)))
                    progressTracker.recordItem(index: work.index, path: work.item.relativePath, bytes: 0, addBytes: false)
                }
                continue
            }
            defer {
                try? FileManager.default.removeItem(at: chunkTempDir)
            }

            var stagedWork: [IndexedSyncWorkItem] = []
            var downloadItems: [NetworkService.SFTPDownloadItem] = []

            for (offset, work) in chunk.enumerated() {
                let rel = work.item.relativePath
                if case .failure(let err) = validatedRelativeSegments(for: rel) {
                    outcomes.append((work.index, .failed(error: err.message, path: rel)))
                    progressTracker.recordItem(index: work.index, path: rel, bytes: 0, addBytes: false)
                    continue
                }
                let filename = (rel as NSString).lastPathComponent
                let safeName = filename.isEmpty ? "file" : filename
                let tempFile = chunkTempDir.appendingPathComponent("\(offset)-\(safeName)")
                stagedWork.append(work)
                downloadItems.append(
                    NetworkService.SFTPDownloadItem(
                        remotePath: source.remotePath(for: rel),
                        localURL: tempFile,
                        byteSize: work.estimatedBytes
                    )
                )
            }

            guard !stagedWork.isEmpty else { continue }

            let cfg = source.config
            let pwd = source.password
            let route = source.tailscaleRoute
            let opts = source.batchOptions
            let processBox = ActiveProcessBox()
            let immutableStaged = stagedWork
            let immutableDownloads = downloadItems

            let batchResults: NetworkService.SFTPBatchItemResults = await withTaskCancellationHandler {
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    NetworkService.downloadSFTPBatchPerItem(
                        items: immutableDownloads,
                        config: cfg,
                        password: pwd,
                        tailscaleRoute: route,
                        executableURL: opts.executableURL,
                        isCancelled: { isCancelled() || processBox.isCancelled },
                        onAskpassCreated: opts.onAskpassCreated,
                        onItemCompleted: { localIdx in
                            guard localIdx < immutableStaged.count else { return }
                            let work = immutableStaged[localIdx]
                            progressTracker.recordItem(
                                index: work.index,
                                path: work.item.relativePath,
                                bytes: work.estimatedBytes,
                                addBytes: true
                            )
                        },
                        onProcessCreated: { proc in
                            processBox.attach(proc)
                            opts.onProcessCreated?(proc)
                        }
                    )
                }
            } onCancel: {
                processBox.cancel()
            }

            for (localIdx, work) in stagedWork.enumerated() {
                let rel = work.item.relativePath
                if batchResults.succeededIndices.contains(localIdx) {
                    if isCancelled() || Task.isCancelled {
                        return (outcomes, true)
                    }
                    let tempFile = downloadItems[localIdx].localURL
                    let remotePath = downloadItems[localIdx].remotePath
                    do {
                        let trashRecord: LocalSyncTrashRecord?
                        if let localDest {
                            trashRecord = try await localDest.writeFromLocalFileReturningTrashRecord(
                                tempFile,
                                relativePath: rel,
                                snapshot: destSnapshot(work),
                                isCancelled: isCancelled
                            )
                            if let finalURL = try? localDest.validatedSourceURL(relativePath: rel, isCancelled: { false }) {
                                let sourceURL = NetworkService.buildSFTPURL(config: cfg, remotePath: remotePath)
                                _ = FileQuarantine.apply(to: finalURL, sourceURL: sourceURL)
                            }
                        } else {
                            try await destination.writeFromLocalFile(
                                tempFile,
                                relativePath: rel,
                                snapshot: destSnapshot(work),
                                directoryCache: destDirectoryCache,
                                isCancelled: isCancelled
                            )
                            trashRecord = nil
                        }
                        outcomes.append((work.index, .succeeded(trashRecord: trashRecord)))
                        progressTracker.recordItem(index: work.index, path: rel, bytes: work.estimatedBytes, addBytes: true)
                    } catch is CancellationError {
                        return (outcomes, true)
                    } catch let err as FileOpError {
                        if isCancelled() || Task.isCancelled { return (outcomes, true) }
                        outcomes.append((work.index, .failed(error: "\(rel): \(err.message)", path: rel)))
                        progressTracker.recordItem(index: work.index, path: rel, bytes: 0, addBytes: false)
                    } catch {
                        if isCancelled() || Task.isCancelled { return (outcomes, true) }
                        let mapped = UserFacingErrorMapper.map(error)
                        outcomes.append((work.index, .failed(error: "\(rel): \(mapped.inlineSummary)", path: rel)))
                        progressTracker.recordItem(index: work.index, path: rel, bytes: 0, addBytes: false)
                    }
                } else if let err = batchResults.failedErrors[localIdx] {
                    outcomes.append((work.index, .failed(error: "\(rel): \(err.message)", path: rel)))
                    progressTracker.recordItem(index: work.index, path: rel, bytes: 0, addBytes: false)
                }
            }

            if batchResults.cancelled || isCancelled() || Task.isCancelled {
                return (outcomes, true)
            }
        }

        return (outcomes, false)
    }

    private static func executeBatchedSFTPDeletes(
        workItems: [IndexedSyncWorkItem],
        endpoint: SFTPSyncEndpoint,
        progressTracker: SyncExecutionProgressTracker,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> ([(Int, ItemExecutionOutcome)], Bool) {
        let chunkSize = max(1, endpoint.batchOptions.deleteBatchSize)
        var outcomes: [(Int, ItemExecutionOutcome)] = []
        outcomes.reserveCapacity(workItems.count)

        var start = 0
        while start < workItems.count {
            if isCancelled() || Task.isCancelled {
                return (outcomes, true)
            }
            let end = min(start + chunkSize, workItems.count)
            let chunk = Array(workItems[start..<end])
            start = end

            var validWork: [IndexedSyncWorkItem] = []
            var remotePaths: [String] = []
            for work in chunk {
                let rel = work.item.relativePath
                if case .failure(let err) = validatedRelativeSegments(for: rel) {
                    outcomes.append((work.index, .failed(error: err.message, path: rel)))
                    progressTracker.recordItem(index: work.index, path: rel, bytes: 0, addBytes: false)
                    continue
                }
                validWork.append(work)
                remotePaths.append(endpoint.remotePath(for: rel))
            }

            guard !validWork.isEmpty else { continue }

            let cfg = endpoint.config
            let pwd = endpoint.password
            let route = endpoint.tailscaleRoute
            let opts = endpoint.batchOptions
            let processBox = ActiveProcessBox()
            let immutableValid = validWork
            let immutablePaths = remotePaths

            let batchResults: NetworkService.SFTPBatchItemResults = await withTaskCancellationHandler {
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    NetworkService.deleteSFTPBatchPerItem(
                        config: cfg,
                        remotePaths: immutablePaths,
                        password: pwd,
                        tailscaleRoute: route,
                        executableURL: opts.executableURL,
                        isCancelled: { isCancelled() || processBox.isCancelled },
                        onAskpassCreated: opts.onAskpassCreated,
                        onItemCompleted: { localIdx in
                            guard localIdx < immutableValid.count else { return }
                            let work = immutableValid[localIdx]
                            progressTracker.recordItem(
                                index: work.index,
                                path: work.item.relativePath,
                                bytes: 0,
                                addBytes: false
                            )
                        },
                        onProcessCreated: { proc in
                            processBox.attach(proc)
                            opts.onProcessCreated?(proc)
                        }
                    )
                }
            } onCancel: {
                processBox.cancel()
            }

            for (localIdx, work) in validWork.enumerated() {
                if batchResults.succeededIndices.contains(localIdx) {
                    outcomes.append((work.index, .succeeded(trashRecord: nil)))
                    progressTracker.recordItem(index: work.index, path: work.item.relativePath, bytes: 0, addBytes: false)
                } else if let err = batchResults.failedErrors[localIdx] {
                    outcomes.append((work.index, .failed(error: "\(work.item.relativePath): \(err.message)", path: work.item.relativePath)))
                    progressTracker.recordItem(index: work.index, path: work.item.relativePath, bytes: 0, addBytes: false)
                }
            }

            if batchResults.cancelled || isCancelled() || Task.isCancelled {
                return (outcomes, true)
            }
        }

        return (outcomes, false)
    }

    private static func executeSingleItem(
        _ item: FolderSyncItem,
        left: any SyncEndpoint,
        right: any SyncEndpoint,
        leftSnapshot: SyncFileSnapshot?,
        rightSnapshot: SyncFileSnapshot?,
        leftDirectoryCache: SyncDirectoryCache,
        rightDirectoryCache: SyncDirectoryCache,
        isCancelled: @escaping @Sendable () -> Bool
    ) async -> ItemExecutionOutcome {
        if isCancelled() || Task.isCancelled {
            return .cancelled
        }
        if case .failure(let err) = validatedRelativeSegments(for: item.relativePath) {
            return .failed(error: err.message, path: item.relativePath)
        }

        do {
            switch item.action {
            case .copyToRight:
                let trashRecord: LocalSyncTrashRecord? = try await left.withReadableLocalFile(
                    relativePath: item.relativePath,
                    snapshot: leftSnapshot,
                    isCancelled: isCancelled
                ) { localFile -> LocalSyncTrashRecord? in
                    if let localRight = right as? LocalSyncEndpoint {
                        return try await localRight.writeFromLocalFileReturningTrashRecord(
                            localFile,
                            relativePath: item.relativePath,
                            snapshot: rightSnapshot,
                            isCancelled: isCancelled
                        )
                    } else {
                        try await right.writeFromLocalFile(
                            localFile,
                            relativePath: item.relativePath,
                            snapshot: rightSnapshot,
                            directoryCache: rightDirectoryCache,
                            isCancelled: isCancelled
                        )
                        return nil
                    }
                }
                return .succeeded(trashRecord: trashRecord)

            case .copyToLeft:
                let trashRecord: LocalSyncTrashRecord? = try await right.withReadableLocalFile(
                    relativePath: item.relativePath,
                    snapshot: rightSnapshot,
                    isCancelled: isCancelled
                ) { localFile -> LocalSyncTrashRecord? in
                    if let localLeft = left as? LocalSyncEndpoint {
                        return try await localLeft.writeFromLocalFileReturningTrashRecord(
                            localFile,
                            relativePath: item.relativePath,
                            snapshot: leftSnapshot,
                            isCancelled: isCancelled
                        )
                    } else {
                        try await left.writeFromLocalFile(
                            localFile,
                            relativePath: item.relativePath,
                            snapshot: leftSnapshot,
                            directoryCache: leftDirectoryCache,
                            isCancelled: isCancelled
                        )
                        return nil
                    }
                }
                return .succeeded(trashRecord: trashRecord)

            case .trashRight:
                let trashRecord: LocalSyncTrashRecord?
                if let localRight = right as? LocalSyncEndpoint {
                    trashRecord = try await localRight.deleteFileReturningTrashRecord(
                        relativePath: item.relativePath,
                        snapshot: rightSnapshot,
                        isCancelled: isCancelled
                    )
                } else {
                    try await right.deleteFile(
                        relativePath: item.relativePath,
                        snapshot: rightSnapshot,
                        isCancelled: isCancelled
                    )
                    trashRecord = nil
                }
                return .succeeded(trashRecord: trashRecord)

            case .trashLeft:
                let trashRecord: LocalSyncTrashRecord?
                if let localLeft = left as? LocalSyncEndpoint {
                    trashRecord = try await localLeft.deleteFileReturningTrashRecord(
                        relativePath: item.relativePath,
                        snapshot: leftSnapshot,
                        isCancelled: isCancelled
                    )
                } else {
                    try await left.deleteFile(
                        relativePath: item.relativePath,
                        snapshot: leftSnapshot,
                        isCancelled: isCancelled
                    )
                    trashRecord = nil
                }
                return .succeeded(trashRecord: trashRecord)

            case .skip:
                return .skipped
            }
        } catch is CancellationError {
            return .cancelled
        } catch let err as FileOpError {
            if isCancelled() || Task.isCancelled {
                return .cancelled
            }
            return .failed(error: "\(item.relativePath): \(err.message)", path: item.relativePath)
        } catch {
            if isCancelled() || Task.isCancelled {
                return .cancelled
            }
            let mapped = UserFacingErrorMapper.map(error)
            return .failed(error: "\(item.relativePath): \(mapped.inlineSummary)", path: item.relativePath)
        }
    }

    static func collectRemoteSnapshotsBFSBatched(
        rootKey: String,
        batchSize: Int,
        options: FolderSyncOptions,
        skipSymlinks: Bool = false,
        isCancelled: @escaping @Sendable () -> Bool,
        listDirectoriesBatch: @escaping @Sendable ([String]) async throws -> [String: [FileEntry]],
        childDirectoryKey: @escaping @Sendable (FileEntry, String) -> String?,
        makeSnapshot: @escaping @Sendable (FileEntry) -> SyncFileSnapshot
    ) async throws -> [String: SyncFileSnapshot] {
        let effectiveBatchSize = max(1, batchSize)
        var map: [String: SyncFileSnapshot] = [:]
        var visited: Set<String> = [rootKey]
        var frontier: [(key: String, relativePrefix: String)] = [(rootKey, "")]

        while !frontier.isEmpty {
            if isCancelled() || Task.isCancelled { return [:] }
            let currentLevel = frontier
            frontier = []

            var start = 0
            while start < currentLevel.count {
                if isCancelled() || Task.isCancelled { return [:] }
                let end = min(start + effectiveBatchSize, currentLevel.count)
                let chunk = Array(currentLevel[start..<end])
                start = end

                let listedByKey = try await listDirectoriesBatch(chunk.map(\.key))
                if isCancelled() || Task.isCancelled { return [:] }

                for node in chunk {
                    let entries = listedByKey[node.key] ?? []
                    for entry in entries {
                        if isCancelled() || Task.isCancelled { return [:] }
                        if skipSymlinks && entry.isSymlink { continue }
                        let name = entry.name
                        if name.isEmpty || name == "." || name == ".." { continue }
                        if !options.includeHidden && name.hasPrefix(".") { continue }
                        let rel = node.relativePrefix.isEmpty ? name : "\(node.relativePrefix)/\(name)"
                        if options.excludePatterns.contains(where: {
                            FileService.matchesGlob(name, pattern: $0) || FileService.matchesGlob(rel, pattern: $0)
                        }) {
                            continue
                        }
                        if entry.isDirectory {
                            if let childKey = childDirectoryKey(entry, rel), visited.insert(childKey).inserted {
                                frontier.append((childKey, rel))
                            }
                        } else {
                            map[rel] = makeSnapshot(entry)
                        }
                    }
                }
            }
        }

        return map
    }

    static func collectRemoteSnapshotsBFSWithSkipCount(
        rootKey: String,
        concurrencyLimit: Int,
        options: FolderSyncOptions,
        serverConfig: ServerConnectionConfig? = nil,
        skipSymlinks: Bool = false,
        isCancelled: @escaping @Sendable () -> Bool,
        listDirectory: @escaping @Sendable (String) async throws -> [FileEntry],
        childDirectoryKey: @escaping @Sendable (FileEntry, String) -> String?,
        makeSnapshot: @escaping @Sendable (FileEntry) -> SyncFileSnapshot
    ) async throws -> (snapshots: [String: SyncFileSnapshot], skippedCount: Int) {
        let limit = max(1, concurrencyLimit)
        let effectiveSkipRules = options.effectiveSkipRules(for: serverConfig)
        let hasSkipRules = !effectiveSkipRules.isEmpty
        var map: [String: SyncFileSnapshot] = [:]
        var skippedCount = 0
        var visited: Set<String> = [rootKey]
        var frontier: [(key: String, relativePrefix: String)] = [(rootKey, "")]

        while !frontier.isEmpty {
            if isCancelled() || Task.isCancelled { return ([:], skippedCount) }
            let currentLevel = frontier
            frontier = []

            let levelResults: [(String, [FileEntry])] = try await withThrowingTaskGroup(
                of: (Int, String, [FileEntry]).self
            ) { group in
                var nextIndex = 0
                var inFlight = 0
                var collected: [(Int, String, [FileEntry])] = []
                collected.reserveCapacity(currentLevel.count)

                while nextIndex < currentLevel.count && inFlight < limit {
                    if isCancelled() || Task.isCancelled {
                        group.cancelAll()
                        return []
                    }
                    let idx = nextIndex
                    let node = currentLevel[idx]
                    nextIndex += 1
                    inFlight += 1
                    group.addTask {
                        if isCancelled() || Task.isCancelled {
                            return (idx, node.relativePrefix, [])
                        }
                        let entries = try await listDirectory(node.key)
                        return (idx, node.relativePrefix, entries)
                    }
                }

                while let result = try await group.next() {
                    inFlight -= 1
                    collected.append(result)
                    if isCancelled() || Task.isCancelled {
                        group.cancelAll()
                        return []
                    }
                    if nextIndex < currentLevel.count {
                        let idx = nextIndex
                        let node = currentLevel[idx]
                        nextIndex += 1
                        inFlight += 1
                        group.addTask {
                            if isCancelled() || Task.isCancelled {
                                return (idx, node.relativePrefix, [])
                            }
                            let entries = try await listDirectory(node.key)
                            return (idx, node.relativePrefix, entries)
                        }
                    }
                }

                return collected.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
            }

            if isCancelled() || Task.isCancelled { return ([:], skippedCount) }

            for (relativePrefix, entries) in levelResults {
                for entry in entries {
                    if isCancelled() || Task.isCancelled { return ([:], skippedCount) }
                    if skipSymlinks && entry.isSymlink { continue }
                    let name = entry.name
                    if name.isEmpty || name == "." || name == ".." { continue }
                    if !options.includeHidden && name.hasPrefix(".") { continue }
                    let rel = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
                    if options.excludePatterns.contains(where: { FileService.matchesGlob(name, pattern: $0) || FileService.matchesGlob(rel, pattern: $0) }) {
                        skippedCount += 1
                        continue
                    }
                    if hasSkipRules {
                        let candidate = TransferSkipCandidate(entry: entry, relativePath: rel)
                        if TransferSkipRuleEngine.shouldSkip(candidate, rules: effectiveSkipRules) {
                            skippedCount += 1
                            continue
                        }
                    }
                    if entry.isDirectory {
                        if let childKey = childDirectoryKey(entry, rel), visited.insert(childKey).inserted {
                            frontier.append((childKey, rel))
                        }
                    } else {
                        map[rel] = makeSnapshot(entry)
                    }
                }
            }
        }

        return (map, skippedCount)
    }

    private static func buildDiffItems(
        leftFiles: [String: SyncFileSnapshot],
        rightFiles: [String: SyncFileSnapshot],
        options: FolderSyncOptions,
        isCancelled: @Sendable () -> Bool,
        contentDiffers: ((_ relativePath: String, _ left: SyncFileSnapshot, _ right: SyncFileSnapshot) -> Bool)? = nil
    ) -> [FolderSyncItem] {
        let allPaths = Set(leftFiles.keys).union(rightFiles.keys).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }

        var items: [FolderSyncItem] = []
        for rel in allPaths {
            if isCancelled() { return [] }
            let lSnap = leftFiles[rel]
            let rSnap = rightFiles[rel]

            switch (lSnap, rSnap) {
            case (let l?, nil):
                let action: FolderSyncAction
                switch options.mode {
                case .updateRight, .twoWay:
                    action = .copyToRight
                case .updateLeft:
                    action = options.deleteExtraneous ? .trashLeft : .skip
                }
                items.append(
                    FolderSyncItem(
                        id: rel,
                        relativePath: rel,
                        status: .onlyLeft,
                        action: action,
                        isIncluded: action != .skip,
                        leftSize: l.size,
                        rightSize: nil,
                        leftModified: l.modified,
                        rightModified: nil,
                        leftSnapshot: l,
                        rightSnapshot: nil
                    ))

            case (nil, let r?):
                let action: FolderSyncAction
                switch options.mode {
                case .updateRight:
                    action = options.deleteExtraneous ? .trashRight : .skip
                case .updateLeft, .twoWay:
                    action = .copyToLeft
                }
                items.append(
                    FolderSyncItem(
                        id: rel,
                        relativePath: rel,
                        status: .onlyRight,
                        action: action,
                        isIncluded: action != .skip,
                        leftSize: nil,
                        rightSize: r.size,
                        leftModified: nil,
                        rightModified: r.modified,
                        leftSnapshot: nil,
                        rightSnapshot: r
                    ))

            case (let l?, let r?):
                let timeDiff = l.modified.timeIntervalSince(r.modified)
                let hasAmbiguousTimestamp = l.modified == Date.distantPast || r.modified == Date.distantPast
                let status: FolderSyncDiffStatus?
                if options.mode == .twoWay && hasAmbiguousTimestamp && (l.size != r.size || l.modified != r.modified) {
                    status = .conflict
                } else if timeDiff > 1.0 {
                    status = .leftNewer
                } else if timeDiff < -1.0 {
                    status = .rightNewer
                } else if l.size != r.size {
                    status = (options.mode == .twoWay) ? .conflict : .sizeDiff
                } else if options.compareContentByHash, contentDiffers?(rel, l, r) == true {
                    status = .contentDiff
                } else {
                    status = nil
                }
                guard let status else { continue }

                let action: FolderSyncAction
                switch (options.mode, status) {
                case (.updateRight, _):
                    action = .copyToRight
                case (.updateLeft, _):
                    action = .copyToLeft
                case (.twoWay, .leftNewer):
                    action = .copyToRight
                case (.twoWay, .rightNewer):
                    action = .copyToLeft
                case (.twoWay, .conflict), (.twoWay, .sizeDiff), (.twoWay, .contentDiff):
                    action = .skip
                default:
                    action = .skip
                }

                items.append(
                    FolderSyncItem(
                        id: rel,
                        relativePath: rel,
                        status: status,
                        action: action,
                        isIncluded: action != .skip,
                        leftSize: l.size,
                        rightSize: r.size,
                        leftModified: l.modified,
                        rightModified: r.modified,
                        leftSnapshot: l,
                        rightSnapshot: r
                    ))

            case (nil, nil):
                continue
            }
        }
        return items
    }

    public static func scan(
        leftRoot: URL,
        rightRoot: URL,
        options: FolderSyncOptions,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> [FolderSyncItem] {
        if isCancelled() { return [] }
        let leftFiles = collectLocalSnapshots(under: leftRoot, options: options, isCancelled: isCancelled)
        if isCancelled() { return [] }
        let rightFiles = collectLocalSnapshots(under: rightRoot, options: options, isCancelled: isCancelled)
        if isCancelled() { return [] }
        let resolvedLeftRoot = leftRoot.resolvingSymlinksInPath().standardizedFileURL
        let resolvedRightRoot = rightRoot.resolvingSymlinksInPath().standardizedFileURL
        return withoutActuallyEscaping(isCancelled) { escapingIsCancelled in
            let hashCompare: ((_ relativePath: String, _ left: SyncFileSnapshot, _ right: SyncFileSnapshot) -> Bool)? =
                options.compareContentByHash
                ? { rel, _, _ in
                    guard case .success(let segments) = validatedRelativeSegments(for: rel),
                        case .success(let lURL) = validateContainedPath(segments: segments, under: resolvedLeftRoot, relativePath: rel),
                        case .success(let rURL) = validateContainedPath(segments: segments, under: resolvedRightRoot, relativePath: rel)
                    else {
                        return false
                    }
                    return SyncCompareService.filesHaveDifferentContent(
                        leftURL: lURL,
                        rightURL: rURL,
                        isCancelled: escapingIsCancelled
                    ) == true
                }
                : nil
            return buildDiffItems(
                leftFiles: leftFiles,
                rightFiles: rightFiles,
                options: options,
                isCancelled: escapingIsCancelled,
                contentDiffers: hashCompare
            )
        }
    }

    public static func execute(
        items: [FolderSyncItem],
        leftRoot: URL,
        rightRoot: URL,
        journal: TransactionJournal? = nil,
        isCancelled: @Sendable () -> Bool = { false },
        onProgress: @escaping @Sendable (_ completed: Int, _ total: Int) -> Void
    ) -> FolderSyncExecutionResult {
        execute(
            items: items,
            leftRoot: leftRoot,
            rightRoot: rightRoot,
            journal: journal,
            isCancelled: isCancelled,
            onProgress: { (progress: FolderSyncProgress) in
                onProgress(progress.completedCount, progress.totalCount)
            }
        )
    }

    public static func execute(
        items: [FolderSyncItem],
        leftRoot: URL,
        rightRoot: URL,
        journal: TransactionJournal? = nil,
        isCancelled: @Sendable () -> Bool = { false },
        onProgress: (@Sendable (FolderSyncProgress) -> Void)? = nil
    ) -> FolderSyncExecutionResult {
        let fm = FileManager.default
        let resolvedLeftRoot = leftRoot.resolvingSymlinksInPath().standardizedFileURL
        let resolvedRightRoot = rightRoot.resolvingSymlinksInPath().standardizedFileURL
        let active = items.filter { $0.isIncluded && $0.action != .skip }
        let totalBytes = active.reduce(Int64(0)) { $0 + estimatedTransferBytes(for: $1) }
        let txID = UUID()
        var ops: [TransactionOpRecord] = []
        var succeeded = 0
        var failed = 0
        var completedCount = 0
        var transferredBytes: Int64 = 0
        var wasCancelled = false
        var errors: [String] = []
        var failedPaths: [String] = []

        if !active.isEmpty {
            onProgress?(
                FolderSyncProgress(
                    completedCount: 0,
                    totalCount: active.count,
                    activePath: active.first?.relativePath ?? "",
                    transferredBytes: 0,
                    totalBytes: totalBytes
                ))
        }

        for item in active {
            if isCancelled() || Task.isCancelled {
                wasCancelled = true
                break
            }
            let itemBytes = estimatedTransferBytes(for: item)
            let prevSucceeded = succeeded
            defer {
                if !wasCancelled {
                    completedCount += 1
                    if succeeded > prevSucceeded {
                        transferredBytes += itemBytes
                    }
                    onProgress?(
                        FolderSyncProgress(
                            completedCount: completedCount,
                            totalCount: active.count,
                            activePath: item.relativePath,
                            transferredBytes: transferredBytes,
                            totalBytes: totalBytes
                        ))
                }
            }
            let segments: [String]
            switch validatedRelativeSegments(for: item.relativePath) {
            case .success(let parsed):
                segments = parsed
            case .failure(let err):
                failed += 1
                errors.append(err.message)
                failedPaths.append(item.relativePath)
                continue
            }

            let actionResult: OpResult?
            switch item.action {
            case .copyToRight:
                actionResult = executeLocalCopy(
                    segments: segments,
                    relativePath: item.relativePath,
                    sourceRoot: resolvedLeftRoot,
                    targetRoot: resolvedRightRoot,
                    txID: txID,
                    ops: &ops,
                    fm: fm,
                    isCancelled: isCancelled
                )

            case .copyToLeft:
                actionResult = executeLocalCopy(
                    segments: segments,
                    relativePath: item.relativePath,
                    sourceRoot: resolvedRightRoot,
                    targetRoot: resolvedLeftRoot,
                    txID: txID,
                    ops: &ops,
                    fm: fm,
                    isCancelled: isCancelled
                )

            case .trashRight:
                actionResult = executeLocalTrash(
                    segments: segments,
                    relativePath: item.relativePath,
                    targetRoot: resolvedRightRoot,
                    txID: txID,
                    ops: &ops,
                    fm: fm
                )

            case .trashLeft:
                actionResult = executeLocalTrash(
                    segments: segments,
                    relativePath: item.relativePath,
                    targetRoot: resolvedLeftRoot,
                    txID: txID,
                    ops: &ops,
                    fm: fm
                )

            case .skip:
                actionResult = nil
            }

            if let actionResult {
                switch actionResult {
                case .success:
                    succeeded += 1
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
                    failedPaths.append(item.relativePath)
                }
            }
        }

        var recordedID: UUID?
        if let journal, !ops.isEmpty {
            if let rec = try? journal.recordTransaction(
                id: txID,
                origin: "folder_sync",
                title: "文件夹同步：\(leftRoot.lastPathComponent) ⇄ \(rightRoot.lastPathComponent)",
                ops: ops
            ) {
                recordedID = rec.id
            }
        }

        return FolderSyncExecutionResult(
            succeeded: succeeded,
            failed: failed,
            cancelled: wasCancelled,
            errors: errors,
            transactionID: recordedID,
            failedPaths: failedPaths
        )
    }

    private static func executeLocalCopy(
        segments: [String],
        relativePath: String,
        sourceRoot: URL,
        targetRoot: URL,
        txID: UUID,
        ops: inout [TransactionOpRecord],
        fm: FileManager,
        isCancelled: @Sendable () -> Bool
    ) -> OpResult {
        let sourceURL: URL
        switch validateContainedPath(segments: segments, under: sourceRoot, relativePath: relativePath) {
        case .success(let url):
            sourceURL = url
        case .failure(let err):
            return .failure(err)
        }
        let targetURL: URL
        switch validateContainedPath(segments: segments, under: targetRoot, relativePath: relativePath) {
        case .success(let url):
            targetURL = url
        case .failure(let err):
            return .failure(err)
        }
        return copyWithOverwriteSafety(
            from: sourceURL,
            sourceRoot: sourceRoot,
            to: targetURL,
            targetRoot: targetRoot,
            segments: segments,
            relativePath: relativePath,
            txID: txID,
            ops: &ops,
            fm: fm,
            isCancelled: isCancelled
        )
    }

    private static func executeLocalTrash(
        segments: [String],
        relativePath: String,
        targetRoot: URL,
        txID: UUID,
        ops: inout [TransactionOpRecord],
        fm: FileManager
    ) -> OpResult {
        let targetURL: URL
        switch validateContainedPath(segments: segments, under: targetRoot, relativePath: relativePath) {
        case .success(let url):
            targetURL = url
        case .failure(let err):
            return .failure(err)
        }
        do {
            var trashedURL: NSURL?
            try fm.trashItem(at: targetURL, resultingItemURL: &trashedURL)
            if let trashedPath = trashedURL?.path {
                ops.append(
                    TransactionOpRecord(
                        txID: txID,
                        seq: ops.count,
                        kind: .moveToTrash,
                        srcPath: targetURL.path,
                        dstPath: nil,
                        trashedPath: trashedPath
                    ))
            }
            return .success(())
        } catch {
            return .failure(FileOpError(message: "\(relativePath)：\(UserFacingErrorMapper.map(error).message)"))
        }
    }

    static func validatedRelativeSegments(for relativePath: String) -> Result<[String], FileOpError> {
        guard !relativePath.isEmpty,
            !relativePath.hasPrefix("/"),
            !relativePath.utf8.contains(0)
        else {
            return .failure(FileOpError(message: "\(relativePath): 非法相对路径"))
        }
        let segments = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !segments.isEmpty else {
            return .failure(FileOpError(message: "\(relativePath): 非法相对路径"))
        }
        for segment in segments {
            if segment.isEmpty || segment == "." || segment == ".." {
                return .failure(FileOpError(message: "\(relativePath): 非法路径段"))
            }
        }
        return .success(segments)
    }

    static func validateContainedPath(
        segments: [String],
        under resolvedRoot: URL,
        relativePath: String
    ) -> Result<URL, FileOpError> {
        let rootPath = resolvedRoot.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        var current = resolvedRoot
        var missingAncestorEncountered = false

        for segment in segments {
            current.appendPathComponent(segment, isDirectory: false)
            if missingAncestorEncountered {
                continue
            }
            var st = stat()
            if lstat(current.path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    return .failure(FileOpError(message: "\(relativePath): 检测到符号链接，已拒绝操作"))
                }
            } else {
                let err = errno
                if err == ENOENT {
                    missingAncestorEncountered = true
                } else {
                    return .failure(FileOpError(message: "\(relativePath): 无法验证路径安全性 (\(String(cString: strerror(err))))"))
                }
            }
        }

        let resolvedParentPath = current.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        guard resolvedParentPath == rootPath || resolvedParentPath.hasPrefix(rootPrefix) else {
            return .failure(FileOpError(message: "\(relativePath): 目标父目录超出同步根目录范围"))
        }

        let resolvedTargetPath = current.resolvingSymlinksInPath().standardizedFileURL.path
        guard resolvedTargetPath.hasPrefix(rootPrefix) else {
            return .failure(FileOpError(message: "\(relativePath): 目标路径超出同步根目录范围"))
        }

        return .success(current)
    }

    private static func copyWithOverwriteSafety(
        from sourceURL: URL,
        sourceRoot: URL,
        to targetURL: URL,
        targetRoot: URL,
        segments: [String],
        relativePath: String,
        txID: UUID,
        ops: inout [TransactionOpRecord],
        fm: FileManager,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> OpResult {
        if case .failure(let err) = validateContainedPath(segments: segments, under: sourceRoot, relativePath: relativePath) {
            return .failure(err)
        }
        if case .failure(let err) = validateContainedPath(segments: segments, under: targetRoot, relativePath: relativePath) {
            return .failure(err)
        }
        if FileService.isSameFile(sourceURL, targetURL) {
            return .success(())
        }
        let targetParent = targetURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: targetParent, withIntermediateDirectories: true)
        } catch {
            return .failure(FileOpError.from(error, action: "同步「\(relativePath)」"))
        }

        if case .failure(let err) = validateContainedPath(segments: segments, under: sourceRoot, relativePath: relativePath) {
            return .failure(err)
        }
        if case .failure(let err) = validateContainedPath(segments: segments, under: targetRoot, relativePath: relativePath) {
            return .failure(err)
        }

        let stagingURL = targetParent.appendingPathComponent(".gotoo-sync-stage-\(UUID().uuidString)")
        switch FileService.copyFileStreaming(from: sourceURL, to: stagingURL, isCancelled: isCancelled, onChunk: { _ in }) {
        case .success:
            break
        case .failure(let err):
            try? fm.removeItem(at: stagingURL)
            return .failure(FileOpError(message: "\(relativePath): \(err.message)"))
        }

        if case .failure(let err) = validateContainedPath(segments: segments, under: targetRoot, relativePath: relativePath) {
            try? fm.removeItem(at: stagingURL)
            return .failure(err)
        }

        let targetExists = FileService.itemExistsAtPath(targetURL.path, fm: fm)
        var trashedURL: NSURL?
        if targetExists {
            do {
                try fm.trashItem(at: targetURL, resultingItemURL: &trashedURL)
            } catch {
                try? fm.removeItem(at: stagingURL)
                return .failure(FileOpError.from(error, action: "同步「\(relativePath)」"))
            }
            if case .failure(let err) = validateContainedPath(segments: segments, under: targetRoot, relativePath: relativePath) {
                try? fm.removeItem(at: stagingURL)
                return .failure(err)
            }
        }

        do {
            try fm.moveItem(at: stagingURL, to: targetURL)
        } catch {
            try? fm.removeItem(at: stagingURL)
            if let trashed = trashedURL as URL? {
                try? fm.moveItem(at: trashed, to: targetURL)
            }
            return .failure(FileOpError.from(error, action: "同步「\(relativePath)」"))
        }

        if targetExists, let trashedPath = trashedURL?.path {
            ops.append(
                TransactionOpRecord(
                    txID: txID,
                    seq: ops.count,
                    kind: .moveToTrash,
                    srcPath: targetURL.path,
                    dstPath: nil,
                    trashedPath: trashedPath,
                    prevMetadataJSON: "replaced_by_overwrite"
                ))
        }
        return .success(())
    }

    static func collectLocalSnapshots(
        under root: URL,
        options: FolderSyncOptions,
        isCancelled: @Sendable () -> Bool = { false },
        onItemSkipped: (() -> Void)? = nil
    ) -> [String: SyncFileSnapshot] {
        let fm = FileManager.default
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolvedRoot.path, isDirectory: &isDir), isDir.boolValue else {
            return [:]
        }
        let basePath = resolvedRoot.path
        let basePrefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        var enumOpts: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !options.includeHidden {
            enumOpts.insert(.skipsHiddenFiles)
        }

        guard
            let enumerator = fm.enumerator(
                at: resolvedRoot,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
                options: enumOpts
            )
        else {
            return [:]
        }

        let hasExcludePatterns = !options.excludePatterns.isEmpty
        let effectiveSkipRules = options.effectiveSkipRules(for: nil)
        let hasSkipRules = !effectiveSkipRules.isEmpty
        let slashSet = CharacterSet(charactersIn: "/")
        var map: [String: SyncFileSnapshot] = [:]
        while let url = enumerator.nextObject() as? URL {
            if isCancelled() { return [:] }
            let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            if rv?.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            let isDirectory = rv?.isDirectory == true
            let standardizedPath = url.standardizedFileURL.path
            let itemPath: String
            if standardizedPath.hasPrefix(basePrefix) {
                itemPath = standardizedPath
            } else {
                itemPath = url.resolvingSymlinksInPath().standardizedFileURL.path
            }
            guard itemPath.hasPrefix(basePrefix) else {
                if isDirectory {
                    enumerator.skipDescendants()
                }
                continue
            }
            let rel = String(itemPath.dropFirst(basePrefix.count)).trimmingCharacters(in: slashSet)
            guard !rel.isEmpty else { continue }

            let name = url.lastPathComponent
            if hasExcludePatterns {
                if options.excludePatterns.contains(where: { FileService.matchesGlob(name, pattern: $0) || FileService.matchesGlob(rel, pattern: $0) }) {
                    if isDirectory {
                        enumerator.skipDescendants()
                    }
                    onItemSkipped?()
                    continue
                }
            }

            if hasSkipRules {
                let candidate = TransferSkipCandidate(
                    name: name,
                    relativePath: rel,
                    isDirectory: isDirectory,
                    fileSize: isDirectory ? nil : Int64(max(0, rv?.fileSize ?? 0)),
                    modificationDate: rv?.contentModificationDate
                )
                if TransferSkipRuleEngine.shouldSkip(candidate, rules: effectiveSkipRules) {
                    if isDirectory {
                        enumerator.skipDescendants()
                    }
                    onItemSkipped?()
                    continue
                }
            }

            if isDirectory { continue }

            let size = Int64(max(0, rv?.fileSize ?? 0))
            let mdate = rv?.contentModificationDate ?? Date.distantPast
            map[rel] = SyncFileSnapshot(size: size, modified: mdate)
        }
        return map
    }
}
