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

    public init(succeeded: Int, failed: Int, cancelled: Bool = false, errors: [String], transactionID: UUID?) {
        self.succeeded = succeeded
        self.failed = failed
        self.cancelled = cancelled
        self.errors = errors
        self.transactionID = transactionID
    }
}

public enum FolderSyncService {

    private struct FileSnapshot {
        let size: Int64
        let modified: Date
    }

    public static func scan(
        leftRoot: URL,
        rightRoot: URL,
        options: FolderSyncOptions,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> [FolderSyncItem] {
        if isCancelled() { return [] }
        let leftFiles = collectSnapshots(under: leftRoot, options: options, isCancelled: isCancelled)
        if isCancelled() { return [] }
        let rightFiles = collectSnapshots(under: rightRoot, options: options, isCancelled: isCancelled)
        if isCancelled() { return [] }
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
                    continue
                }
                let rightURL: URL
                switch validateContainedPath(segments: segments, under: resolvedRightRoot, relativePath: item.relativePath) {
                case .success(let url):
                    rightURL = url
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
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
                }

            case .copyToLeft:
                let rightURL: URL
                switch validateContainedPath(segments: segments, under: resolvedRightRoot, relativePath: item.relativePath) {
                case .success(let url):
                    rightURL = url
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
                    continue
                }
                let leftURL: URL
                switch validateContainedPath(segments: segments, under: resolvedLeftRoot, relativePath: item.relativePath) {
                case .success(let url):
                    leftURL = url
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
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
                }

            case .trashRight:
                let rightURL: URL
                switch validateContainedPath(segments: segments, under: resolvedRightRoot, relativePath: item.relativePath) {
                case .success(let url):
                    rightURL = url
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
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
                    errors.append("\(item.relativePath): \(error.localizedDescription)")
                }

            case .trashLeft:
                let leftURL: URL
                switch validateContainedPath(segments: segments, under: resolvedLeftRoot, relativePath: item.relativePath) {
                case .success(let url):
                    leftURL = url
                case .failure(let err):
                    failed += 1
                    errors.append(err.message)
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
                    errors.append("\(item.relativePath): \(error.localizedDescription)")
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

        return FolderSyncExecutionResult(succeeded: succeeded, failed: failed, cancelled: wasCancelled, errors: errors, transactionID: recordedID)
    }

    private static func validatedRelativeSegments(for relativePath: String) -> Result<[String], FileOpError> {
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

    private static func validateContainedPath(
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
            return .failure(FileOpError(message: "\(relativePath): \(error.localizedDescription)"))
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
                return .failure(FileOpError(message: "\(relativePath): \(error.localizedDescription)"))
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
            return .failure(FileOpError(message: "\(relativePath): \(error.localizedDescription)"))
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

    private static func collectSnapshots(
        under root: URL,
        options: FolderSyncOptions,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> [String: FileSnapshot] {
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

        var map: [String: FileSnapshot] = [:]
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
            map[rel] = FileSnapshot(size: size, modified: mdate)
        }
        return map
    }
}
