import Darwin
import Foundation
import GotooAI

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

    public static let legacyRawValues: [String: Self] = [
        "仅左侧": .onlyLeft,
        "仅右侧": .onlyRight,
        "左侧较新": .leftNewer,
        "右侧较新": .rightNewer,
        "大小不同": .sizeDiff,
    ]

    public var localizedTitle: String {
        switch self {
        case .onlyLeft: return GotooL10n.text("enum.folderSyncDiffStatus.onlyLeft", defaultValue: "Left Only")
        case .onlyRight: return GotooL10n.text("enum.folderSyncDiffStatus.onlyRight", defaultValue: "Right Only")
        case .leftNewer: return GotooL10n.text("enum.folderSyncDiffStatus.leftNewer", defaultValue: "Left Newer")
        case .rightNewer: return GotooL10n.text("enum.folderSyncDiffStatus.rightNewer", defaultValue: "Right Newer")
        case .sizeDiff: return GotooL10n.text("enum.folderSyncDiffStatus.sizeDiff", defaultValue: "Size Differs")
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
}

public struct FolderSyncOptions: Sendable {
    public var mode: FolderSyncMode
    public var includeHidden: Bool
    public var deleteExtraneous: Bool
    public var excludePatterns: [String]

    public init(
        mode: FolderSyncMode = .updateRight,
        includeHidden: Bool = false,
        deleteExtraneous: Bool = false,
        excludePatterns: [String] = [".DS_Store", "*.tmp"]
    ) {
        self.mode = mode
        self.includeHidden = includeHidden
        self.deleteExtraneous = deleteExtraneous
        self.excludePatterns = excludePatterns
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

    public init(size: Int64, modified: Date, remoteID: String? = nil, mimeType: String? = nil) {
        self.size = size
        self.modified = modified
        self.remoteID = remoteID
        self.mimeType = mimeType
    }
}

public protocol SyncEndpoint: Sendable {
    var displayName: String { get }
    var displayPath: String { get }
    var localRootURL: URL? { get }
    func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot]
    func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL
    func writeFromLocalFile(_ localURL: URL, relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws
    func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws
}

public struct LocalSyncEndpoint: SyncEndpoint {
    public let rootURL: URL

    public init(rootURL: URL) {
        self.rootURL = rootURL.standardizedFileURL
    }

    public var displayName: String { rootURL.lastPathComponent }
    public var displayPath: String { rootURL.path }
    public var localRootURL: URL? { rootURL }

    public func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
        FolderSyncService.collectLocalSnapshots(under: rootURL, options: options, isCancelled: isCancelled)
    }

    public func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL {
        _ = snapshot
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "同步已取消")
        }
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        let resolvedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let sourceURL = try FolderSyncService.validateContainedPath(segments: segments, under: resolvedRoot, relativePath: relativePath).get()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-sync-read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let tempFile = tempDir.appendingPathComponent(sourceURL.lastPathComponent)
        if case .failure(let err) = FileService.copyFileStreaming(from: sourceURL, to: tempFile, isCancelled: isCancelled, onChunk: { _ in }) {
            try? FileManager.default.removeItem(at: tempDir)
            throw err
        }
        return tempFile
    }

    public func writeFromLocalFile(
        _ localURL: URL,
        relativePath: String,
        snapshot: SyncFileSnapshot?,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws {
        _ = snapshot
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "同步已取消")
        }
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        let resolvedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let targetURL = try FolderSyncService.validateContainedPath(segments: segments, under: resolvedRoot, relativePath: relativePath).get()
        let fm = FileManager.default
        let targetParent = targetURL.deletingLastPathComponent()
        try fm.createDirectory(at: targetParent, withIntermediateDirectories: true)
        _ = try FolderSyncService.validateContainedPath(segments: segments, under: resolvedRoot, relativePath: relativePath).get()
        let stagingURL = targetParent.appendingPathComponent(".gotoo-sync-stage-\(UUID().uuidString)")
        if case .failure(let err) = FileService.copyFileStreaming(from: localURL, to: stagingURL, isCancelled: isCancelled, onChunk: { _ in }) {
            try? fm.removeItem(at: stagingURL)
            throw err
        }
        if FileService.itemExistsAtPath(targetURL.path, fm: fm) {
            var trashed: NSURL?
            try fm.trashItem(at: targetURL, resultingItemURL: &trashed)
        }
        try fm.moveItem(at: stagingURL, to: targetURL)
    }

    public func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws {
        _ = snapshot
        if isCancelled() || Task.isCancelled {
            throw FileOpError(message: "同步已取消")
        }
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        let resolvedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let targetURL = try FolderSyncService.validateContainedPath(segments: segments, under: resolvedRoot, relativePath: relativePath).get()
        var trashed: NSURL?
        try FileManager.default.trashItem(at: targetURL, resultingItemURL: &trashed)
    }
}

public struct WebDAVSyncEndpoint: SyncEndpoint {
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

    public var displayName: String { "\(config.name):\(basePath)" }
    public var displayPath: String { "webdav://\(config.host)\(basePath)" }
    public var localRootURL: URL? { nil }

    private func remotePath(for relativePath: String) -> String {
        let root = basePath == "/" ? "" : (basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath)
        return "\(root)/\(relativePath)"
    }

    public func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
        var map: [String: SyncFileSnapshot] = [:]
        var visited: Set<String> = []

        func walk(currentRemotePath: String, relativePrefix: String) async throws {
            if isCancelled() || Task.isCancelled { return }
            guard visited.insert(currentRemotePath).inserted else { return }
            let entries = try await NetworkService.listWebDAV(
                config: config,
                remotePath: currentRemotePath,
                password: password,
                tailscaleRoute: tailscaleRoute
            ).get()
            for entry in entries {
                if isCancelled() || Task.isCancelled { return }
                let name = entry.name
                if name.isEmpty || name == "." || name == ".." { continue }
                if !options.includeHidden && name.hasPrefix(".") { continue }
                let rel = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
                if options.excludePatterns.contains(where: { FileService.matchesGlob(name, pattern: $0) || FileService.matchesGlob(rel, pattern: $0) }) {
                    continue
                }
                let childRemote = remotePath(for: rel)
                if entry.isDirectory {
                    try await walk(currentRemotePath: childRemote, relativePrefix: rel)
                } else {
                    map[rel] = SyncFileSnapshot(
                        size: max(0, entry.fileSize ?? 0),
                        modified: entry.modificationDate ?? Date.distantPast
                    )
                }
            }
        }

        try await walk(currentRemotePath: basePath, relativePrefix: "")
        return map
    }

    public func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL {
        _ = snapshot
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        _ = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-webdav-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let filename = (relativePath as NSString).lastPathComponent
        let dest = tempDir.appendingPathComponent(filename.isEmpty ? "file" : filename)
        let res = await NetworkService.downloadWebDAV(
            config: config,
            remotePath: remotePath(for: relativePath),
            password: password,
            to: dest,
            tailscaleRoute: tailscaleRoute
        )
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
        _ = snapshot
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        if segments.count > 1 {
            var accum = ""
            for dirSeg in segments.dropLast() {
                accum = accum.isEmpty ? dirSeg : "\(accum)/\(dirSeg)"
                _ = await NetworkService.createWebDAVDirectory(
                    config: config,
                    remotePath: remotePath(for: accum),
                    password: password,
                    tailscaleRoute: tailscaleRoute
                )
            }
        }
        let res = await NetworkService.uploadWebDAV(
            localURL: localURL,
            config: config,
            remotePath: remotePath(for: relativePath),
            password: password,
            tailscaleRoute: tailscaleRoute
        )
        if case .failure(let err) = res {
            throw err
        }
    }

    public func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws {
        _ = snapshot
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        _ = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        let res = await NetworkService.deleteWebDAV(
            config: config,
            remotePath: remotePath(for: relativePath),
            password: password,
            tailscaleRoute: tailscaleRoute
        )
        if case .failure(let err) = res {
            throw err
        }
    }
}

public struct SFTPSyncEndpoint: SyncEndpoint {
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

    public var displayName: String { "\(config.name):\(basePath)" }
    public var displayPath: String { "sftp://\(config.host)\(basePath)" }
    public var localRootURL: URL? { nil }

    private func remotePath(for relativePath: String) -> String {
        let root = basePath == "/" ? "" : (basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath)
        return "\(root)/\(relativePath)"
    }

    public func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
        let cfg = config
        let root = basePath
        let pwd = password
        let route = tailscaleRoute
        return try await Task.detached(priority: .userInitiated) {
            var map: [String: SyncFileSnapshot] = [:]
            var visited: Set<String> = []

            func walk(currentRemotePath: String, relativePrefix: String) throws {
                if isCancelled() || Task.isCancelled { return }
                guard visited.insert(currentRemotePath).inserted else { return }
                let entries = try NetworkService.listSFTP(
                    config: cfg,
                    remotePath: currentRemotePath,
                    password: pwd,
                    tailscaleRoute: route
                ).get()
                for entry in entries {
                    if isCancelled() || Task.isCancelled { return }
                    if entry.isSymlink { continue }
                    let name = entry.name
                    if name.isEmpty || name == "." || name == ".." { continue }
                    if !options.includeHidden && name.hasPrefix(".") { continue }
                    let rel = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
                    if options.excludePatterns.contains(where: { FileService.matchesGlob(name, pattern: $0) || FileService.matchesGlob(rel, pattern: $0) }) {
                        continue
                    }
                    let base = root == "/" ? "" : (root.hasSuffix("/") ? String(root.dropLast()) : root)
                    let childRemote = "\(base)/\(rel)"
                    if entry.isDirectory {
                        try walk(currentRemotePath: childRemote, relativePrefix: rel)
                    } else {
                        map[rel] = SyncFileSnapshot(
                            size: max(0, entry.fileSize ?? 0),
                            modified: entry.modificationDate ?? Date.distantPast
                        )
                    }
                }
            }

            try walk(currentRemotePath: root, relativePrefix: "")
            return map
        }.value
    }

    public func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL {
        _ = snapshot
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        _ = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-sftp-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let filename = (relativePath as NSString).lastPathComponent
        let dest = tempDir.appendingPathComponent(filename.isEmpty ? "file" : filename)
        let rPath = remotePath(for: relativePath)
        let cfg = config
        let pwd = password
        let route = tailscaleRoute
        let res = await Task.detached(priority: .userInitiated) {
            NetworkService.downloadSFTP(
                config: cfg,
                remotePath: rPath,
                to: dest,
                password: pwd,
                tailscaleRoute: route
            )
        }.value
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
        _ = snapshot
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        let rPath = remotePath(for: relativePath)
        let cfg = config
        let pwd = password
        let route = tailscaleRoute
        let root = basePath
        let res = await Task.detached(priority: .userInitiated) { () -> OpResult in
            if segments.count > 1 {
                let base = root == "/" ? "" : (root.hasSuffix("/") ? String(root.dropLast()) : root)
                var accum = ""
                for dirSeg in segments.dropLast() {
                    accum = accum.isEmpty ? dirSeg : "\(accum)/\(dirSeg)"
                    _ = NetworkService.createSFTPDirectory(
                        config: cfg,
                        remotePath: "\(base)/\(accum)",
                        password: pwd,
                        tailscaleRoute: route
                    )
                }
            }
            return NetworkService.uploadSFTP(
                localURL: localURL,
                config: cfg,
                remotePath: rPath,
                password: pwd,
                tailscaleRoute: route
            )
        }.value
        if case .failure(let err) = res {
            throw err
        }
    }

    public func deleteFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws {
        _ = snapshot
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        _ = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        let rPath = remotePath(for: relativePath)
        let cfg = config
        let pwd = password
        let route = tailscaleRoute
        let res = await Task.detached(priority: .userInitiated) {
            NetworkService.deleteSFTP(
                config: cfg,
                remotePath: rPath,
                isDirectory: false,
                password: pwd,
                tailscaleRoute: route,
                isCancelled: isCancelled
            )
        }.value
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

    public func listSnapshots(options: FolderSyncOptions, isCancelled: @escaping @Sendable () -> Bool) async throws -> [String: SyncFileSnapshot] {
        var map: [String: SyncFileSnapshot] = [:]
        var visited: Set<String> = []

        func walk(folderID: String, relativePrefix: String) async throws {
            if isCancelled() || Task.isCancelled { return }
            guard visited.insert(folderID).inserted else { return }
            let entries = try await service.listDirectory(account: account, folderID: folderID).get()
            for entry in entries {
                if isCancelled() || Task.isCancelled { return }
                let name = entry.name
                if name.isEmpty || name == "." || name == ".." { continue }
                if !options.includeHidden && name.hasPrefix(".") { continue }
                let rel = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"
                if options.excludePatterns.contains(where: { FileService.matchesGlob(name, pattern: $0) || FileService.matchesGlob(rel, pattern: $0) }) {
                    continue
                }
                let remoteID = entry.remoteID ?? CloudLocationURL.parse(entry.url)?.remoteID ?? ""
                if entry.isDirectory {
                    guard !remoteID.isEmpty else { continue }
                    try await walk(folderID: remoteID, relativePrefix: rel)
                } else {
                    map[rel] = SyncFileSnapshot(
                        size: max(0, entry.fileSize ?? 0),
                        modified: entry.modificationDate ?? Date.distantPast,
                        remoteID: remoteID.isEmpty ? nil : remoteID,
                        mimeType: entry.mimeType
                    )
                }
            }
        }

        try await walk(folderID: rootFolderID, relativePrefix: "")
        return map
    }

    public func readToLocalTempFile(relativePath: String, snapshot: SyncFileSnapshot?, isCancelled: @escaping @Sendable () -> Bool) async throws -> URL {
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        _ = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        guard let fileID = snapshot?.remoteID, !fileID.isEmpty else {
            throw FileOpError(message: "\(relativePath): 缺少云端文件 ID")
        }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-cloud-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let filename = (relativePath as NSString).lastPathComponent
        let dest = tempDir.appendingPathComponent(filename.isEmpty ? "file" : filename)
        let res = await service.downloadFile(
            account: account,
            fileID: fileID,
            filename: filename,
            mimeType: snapshot?.mimeType,
            to: dest
        )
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
        if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
        let segments = try FolderSyncService.validatedRelativeSegments(for: relativePath).get()
        var currentParentID = rootFolderID
        if segments.count > 1 {
            for dirSeg in segments.dropLast() {
                if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
                let existing = try await service.listDirectory(account: account, folderID: currentParentID).get()
                if let matched = existing.first(where: { $0.isDirectory && $0.name == dirSeg }),
                    let matchedID = matched.remoteID ?? CloudLocationURL.parse(matched.url)?.remoteID,
                    !matchedID.isEmpty
                {
                    currentParentID = matchedID
                } else {
                    let created = try await service.createFolder(account: account, parentFolderID: currentParentID, name: dirSeg).get()
                    guard let createdID = created.remoteID ?? CloudLocationURL.parse(created.url)?.remoteID, !createdID.isEmpty else {
                        throw FileOpError(message: "创建云端目录失败：\(dirSeg)")
                    }
                    currentParentID = createdID
                }
            }
        }
        let filename = segments.last ?? localURL.lastPathComponent
        var existingFileID = snapshot?.remoteID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if existingFileID?.isEmpty != false, account.provider == .googleDrive {
            if isCancelled() || Task.isCancelled { throw FileOpError(message: "同步已取消") }
            let parentEntries = try await service.listDirectory(account: account, folderID: currentParentID).get()
            if let matchedFile = parentEntries.first(where: { !$0.isDirectory && $0.name == filename }),
                let matchedID = matchedFile.remoteID ?? CloudLocationURL.parse(matchedFile.url)?.remoteID,
                !matchedID.isEmpty
            {
                existingFileID = matchedID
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

    private struct FileSnapshot {
        let size: Int64
        let modified: Date
    }

    public static func scan(
        left: any SyncEndpoint,
        right: any SyncEndpoint,
        options: FolderSyncOptions,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async throws -> [FolderSyncItem] {
        if isCancelled() || Task.isCancelled { return [] }
        let leftFiles = try await left.listSnapshots(options: options, isCancelled: isCancelled)
        if isCancelled() || Task.isCancelled { return [] }
        let rightFiles = try await right.listSnapshots(options: options, isCancelled: isCancelled)
        if isCancelled() || Task.isCancelled { return [] }
        return buildDiffItems(leftFiles: leftFiles, rightFiles: rightFiles, options: options, isCancelled: isCancelled)
    }

    public static func execute(
        items: [FolderSyncItem],
        left: any SyncEndpoint,
        right: any SyncEndpoint,
        journal: TransactionJournal? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> FolderSyncExecutionResult {
        if let leftURL = left.localRootURL, let rightURL = right.localRootURL {
            return await Task.detached(priority: .userInitiated) {
                execute(
                    items: items,
                    leftRoot: leftURL,
                    rightRoot: rightURL,
                    journal: journal,
                    isCancelled: isCancelled
                )
            }.value
        }

        let active = items.filter { $0.isIncluded && $0.action != .skip }
        let options = FolderSyncOptions(includeHidden: true, excludePatterns: [])
        let leftSnaps = (try? await left.listSnapshots(options: options, isCancelled: isCancelled)) ?? [:]
        let rightSnaps = (try? await right.listSnapshots(options: options, isCancelled: isCancelled)) ?? [:]

        var succeeded = 0
        var failed = 0
        var wasCancelled = false
        var errors: [String] = []
        var failedPaths: [String] = []

        for item in active {
            if isCancelled() || Task.isCancelled {
                wasCancelled = true
                break
            }
            if case .failure(let err) = validatedRelativeSegments(for: item.relativePath) {
                failed += 1
                errors.append(err.message)
                failedPaths.append(item.relativePath)
                continue
            }

            do {
                switch item.action {
                case .copyToRight:
                    let tempFile = try await left.readToLocalTempFile(
                        relativePath: item.relativePath,
                        snapshot: leftSnaps[item.relativePath],
                        isCancelled: isCancelled
                    )
                    defer { try? FileManager.default.removeItem(at: tempFile.deletingLastPathComponent()) }
                    try await right.writeFromLocalFile(
                        tempFile,
                        relativePath: item.relativePath,
                        snapshot: rightSnaps[item.relativePath],
                        isCancelled: isCancelled
                    )
                    succeeded += 1

                case .copyToLeft:
                    let tempFile = try await right.readToLocalTempFile(
                        relativePath: item.relativePath,
                        snapshot: rightSnaps[item.relativePath],
                        isCancelled: isCancelled
                    )
                    defer { try? FileManager.default.removeItem(at: tempFile.deletingLastPathComponent()) }
                    try await left.writeFromLocalFile(
                        tempFile,
                        relativePath: item.relativePath,
                        snapshot: leftSnaps[item.relativePath],
                        isCancelled: isCancelled
                    )
                    succeeded += 1

                case .trashRight:
                    try await right.deleteFile(
                        relativePath: item.relativePath,
                        snapshot: rightSnaps[item.relativePath],
                        isCancelled: isCancelled
                    )
                    succeeded += 1

                case .trashLeft:
                    try await left.deleteFile(
                        relativePath: item.relativePath,
                        snapshot: leftSnaps[item.relativePath],
                        isCancelled: isCancelled
                    )
                    succeeded += 1

                case .skip:
                    break
                }
            } catch let err as FileOpError {
                failed += 1
                errors.append("\(item.relativePath): \(err.message)")
                failedPaths.append(item.relativePath)
            } catch {
                failed += 1
                errors.append("\(item.relativePath): \(error.localizedDescription)")
                failedPaths.append(item.relativePath)
            }
        }

        return FolderSyncExecutionResult(
            succeeded: succeeded,
            failed: failed,
            cancelled: wasCancelled,
            errors: errors,
            transactionID: nil,
            failedPaths: failedPaths
        )
    }

    private static func buildDiffItems(
        leftFiles: [String: SyncFileSnapshot],
        rightFiles: [String: SyncFileSnapshot],
        options: FolderSyncOptions,
        isCancelled: @Sendable () -> Bool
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
                        rightModified: nil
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
                        rightModified: r.modified
                    ))

            case (let l?, let r?):
                let timeDiff = l.modified.timeIntervalSince(r.modified)
                let status: FolderSyncDiffStatus?
                if timeDiff > 1.0 {
                    status = .leftNewer
                } else if timeDiff < -1.0 {
                    status = .rightNewer
                } else if l.size != r.size {
                    status = .sizeDiff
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
                case (.twoWay, .leftNewer), (.twoWay, .sizeDiff):
                    action = .copyToRight
                case (.twoWay, .rightNewer):
                    action = .copyToLeft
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
                        rightModified: r.modified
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
        return buildDiffItems(leftFiles: leftFiles, rightFiles: rightFiles, options: options, isCancelled: isCancelled)
    }

    public static func execute(
        items: [FolderSyncItem],
        leftRoot: URL,
        rightRoot: URL,
        journal: TransactionJournal? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> FolderSyncExecutionResult {
        let fm = FileManager.default
        let resolvedLeftRoot = leftRoot.resolvingSymlinksInPath().standardizedFileURL
        let resolvedRightRoot = rightRoot.resolvingSymlinksInPath().standardizedFileURL
        let active = items.filter { $0.isIncluded && $0.action != .skip }
        let txID = UUID()
        var ops: [TransactionOpRecord] = []
        var succeeded = 0
        var failed = 0
        var wasCancelled = false
        var errors: [String] = []
        var failedPaths: [String] = []

        for item in active {
            if isCancelled() {
                wasCancelled = true
                break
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

            switch item.action {
            case .copyToRight:
                let leftURL: URL
                switch validateContainedPath(segments: segments, under: resolvedLeftRoot, relativePath: item.relativePath) {
                case .success(let url):
                    leftURL = url
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
                    failedPaths.append(item.relativePath)
                    continue
                }
                let rightURL: URL
                switch validateContainedPath(segments: segments, under: resolvedRightRoot, relativePath: item.relativePath) {
                case .success(let url):
                    rightURL = url
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
                    failedPaths.append(item.relativePath)
                    continue
                }
                switch copyWithOverwriteSafety(
                    from: leftURL,
                    sourceRoot: resolvedLeftRoot,
                    to: rightURL,
                    targetRoot: resolvedRightRoot,
                    segments: segments,
                    relativePath: item.relativePath,
                    txID: txID,
                    ops: &ops,
                    fm: fm,
                    isCancelled: isCancelled
                ) {
                case .success:
                    succeeded += 1
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
                    failedPaths.append(item.relativePath)
                }

            case .copyToLeft:
                let rightURL: URL
                switch validateContainedPath(segments: segments, under: resolvedRightRoot, relativePath: item.relativePath) {
                case .success(let url):
                    rightURL = url
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
                    failedPaths.append(item.relativePath)
                    continue
                }
                let leftURL: URL
                switch validateContainedPath(segments: segments, under: resolvedLeftRoot, relativePath: item.relativePath) {
                case .success(let url):
                    leftURL = url
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
                    failedPaths.append(item.relativePath)
                    continue
                }
                switch copyWithOverwriteSafety(
                    from: rightURL,
                    sourceRoot: resolvedRightRoot,
                    to: leftURL,
                    targetRoot: resolvedLeftRoot,
                    segments: segments,
                    relativePath: item.relativePath,
                    txID: txID,
                    ops: &ops,
                    fm: fm,
                    isCancelled: isCancelled
                ) {
                case .success:
                    succeeded += 1
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
                    failedPaths.append(item.relativePath)
                }

            case .trashRight:
                let rightURL: URL
                switch validateContainedPath(segments: segments, under: resolvedRightRoot, relativePath: item.relativePath) {
                case .success(let url):
                    rightURL = url
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
                    failedPaths.append(item.relativePath)
                    continue
                }
                do {
                    var trashedURL: NSURL?
                    try fm.trashItem(at: rightURL, resultingItemURL: &trashedURL)
                    if let trashedPath = trashedURL?.path {
                        ops.append(
                            TransactionOpRecord(
                                txID: txID,
                                seq: ops.count,
                                kind: .moveToTrash,
                                srcPath: rightURL.path,
                                dstPath: nil,
                                trashedPath: trashedPath
                            ))
                    }
                    succeeded += 1
                } catch {
                    failed += 1
                    errors.append("\(item.relativePath)：\(UserFacingErrorMapper.map(error).message)")
                    failedPaths.append(item.relativePath)
                }

            case .trashLeft:
                let leftURL: URL
                switch validateContainedPath(segments: segments, under: resolvedLeftRoot, relativePath: item.relativePath) {
                case .success(let url):
                    leftURL = url
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
                    failedPaths.append(item.relativePath)
                    continue
                }
                do {
                    var trashedURL: NSURL?
                    try fm.trashItem(at: leftURL, resultingItemURL: &trashedURL)
                    if let trashedPath = trashedURL?.path {
                        ops.append(
                            TransactionOpRecord(
                                txID: txID,
                                seq: ops.count,
                                kind: .moveToTrash,
                                srcPath: leftURL.path,
                                dstPath: nil,
                                trashedPath: trashedPath
                            ))
                    }
                    succeeded += 1
                } catch {
                    failed += 1
                    errors.append("\(item.relativePath)：\(UserFacingErrorMapper.map(error).message)")
                    failedPaths.append(item.relativePath)
                }

            case .skip:
                break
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
        isCancelled: @Sendable () -> Bool = { false }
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

        var map: [String: SyncFileSnapshot] = [:]
        while let url = enumerator.nextObject() as? URL {
            if isCancelled() { return [:] }
            let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            if rv?.isSymbolicLink == true { continue }
            if rv?.isDirectory == true { continue }
            let itemPath = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard itemPath.hasPrefix(basePrefix) else { continue }
            let rel = String(itemPath.dropFirst(basePrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !rel.isEmpty else { continue }

            let name = url.lastPathComponent
            if options.excludePatterns.contains(where: { FileService.matchesGlob(name, pattern: $0) || FileService.matchesGlob(rel, pattern: $0) }) {
                continue
            }

            let size = Int64(max(0, rv?.fileSize ?? 0))
            let mdate = rv?.contentModificationDate ?? Date.distantPast
            map[rel] = SyncFileSnapshot(size: size, modified: mdate)
        }
        return map
    }
}
