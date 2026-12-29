import Darwin
import Foundation
import Vision

/// 后台异步多模态语义索引库与混合检索引擎（SQLite FTS5 + Accelerate 向量检索 + Vision 特征指纹）。
public actor SemanticIndexStore {

    public struct IndexStats: Sendable, Equatable {
        public let scanned: Int
        public let indexed: Int
        public let skippedUnchanged: Int
    }

    private let db: SQLiteDatabase

    private struct ExistingFileMeta {
        let inode: Int64
        let sizeBytes: Int64
        let mtime: Double
        let ctime: Double
    }

    private struct CachedEmbeddingEntry {
        let fileID: Int64
        let path: String
        let fileName: String
        let ext: String
        let kind: String
        let ocrText: String?
        let summaryBrief: String?
        let vector: [Float]
    }

    public struct VisualQueryMetrics: Sendable, Equatable {
        public let blobRowsRead: Int
        public let unarchiveCalls: Int
        public let cacheHits: Int
        public let cacheMisses: Int
    }

    internal struct VectorScanMetrics: Sendable, Equatable {
        let scanPasses: Int
        let cachedVectorsScored: Int
        let streamedBlobRowsRead: Int
        let streamedBlobBytesRead: Int
    }

    private struct PathScopeRange {
        let exactPath: String
        let prefix: String
        let upperBound: String

        init(directory: URL) {
            let stdPath = directory.standardizedFileURL.path
            let prefix = stdPath.hasSuffix("/") ? stdPath : stdPath + "/"
            self.exactPath = stdPath
            self.prefix = prefix
            self.upperBound = String(prefix.dropLast()) + "0"
        }

        func contains(_ path: String) -> Bool {
            path == exactPath || path.hasPrefix(prefix)
        }
    }

    private final class CachedEmbeddingNode: @unchecked Sendable {
        let fileID: Int64
        var entry: CachedEmbeddingEntry
        weak var prev: CachedEmbeddingNode?
        var next: CachedEmbeddingNode?

        init(fileID: Int64, entry: CachedEmbeddingEntry) {
            self.fileID = fileID
            self.entry = entry
        }
    }

    private final class VisualPrintCacheNode {
        let fileID: Int64
        var observation: VNFeaturePrintObservation
        weak var prev: VisualPrintCacheNode?
        var next: VisualPrintCacheNode?

        init(fileID: Int64, observation: VNFeaturePrintObservation) {
            self.fileID = fileID
            self.observation = observation
        }
    }

    public static let defaultMaxCachedEmbeddings = 16_384
    public static let defaultMaxCachedVisualPrints = 2_048
    private static let visualPrintBlobBatchSize = 128
    private static let vectorStreamBatchSize = 512

    private let maxCachedEmbeddings: Int
    private var hasHydratedEmbeddings = false
    private var embeddingCacheIsComplete = false
    private var embeddingCache: [Int64: CachedEmbeddingNode] = [:]
    private var embeddingCacheHead: CachedEmbeddingNode?
    private var embeddingCacheTail: CachedEmbeddingNode?

    private let maxVisualPrintCacheCount: Int
    private var visualPrintCache: [Int64: VisualPrintCacheNode] = [:]
    private var visualPrintHead: VisualPrintCacheNode?
    private var visualPrintTail: VisualPrintCacheNode?
    private var clearGeneration: UInt64 = 0

    private struct PendingIndexTarget: Sendable {
        let url: URL
        let inode: Int64
        let sizeBytes: Int64
        let mtime: Double
        let ctime: Double
    }

    private var visualBlobRowsRead: Int = 0
    private var visualUnarchiveCalls: Int = 0
    private var visualCacheHits: Int = 0
    private var visualCacheMisses: Int = 0
    private var vectorScanPasses: Int = 0
    private var vectorCachedScored: Int = 0
    private var vectorStreamedBlobRowsRead: Int = 0
    private var vectorStreamedBlobBytesRead: Int = 0
    private var diskExistenceChecks: Int = 0

    public init(
        database: SQLiteDatabase,
        maxCachedEmbeddings: Int = SemanticIndexStore.defaultMaxCachedEmbeddings,
        maxCachedVisualPrints: Int = SemanticIndexStore.defaultMaxCachedVisualPrints
    ) {
        self.db = database
        self.maxCachedEmbeddings = max(1, maxCachedEmbeddings)
        self.maxVisualPrintCacheCount = max(1, maxCachedVisualPrints)
    }

    deinit {
        var cur = embeddingCacheHead
        while let node = cur {
            cur = node.next
            node.prev = nil
            node.next = nil
        }
        embeddingCacheHead = nil
        embeddingCacheTail = nil
        embeddingCache.removeAll()
    }

    private struct PreparedIndexPayload: Sendable {
        let stdURL: URL
        let inode: Int64
        let sizeBytes: Int64
        let mtime: Double
        let ctime: Double
        let extracted: ExtractedContent
        let briefText: String
        let vec: [Float]
        let vecData: Data
        let pathTokens: String
        let ftsText: String
    }

    // MARK: - 增量索引与热/电量状态节流

    @discardableResult
    public func indexDirectory(
        _ directory: URL,
        settings: AISettings,
        recursive: Bool = false,
        maxFiles: Int = 500,
        respectAllowedRoots: Bool = true
    ) async -> IndexStats {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            return IndexStats(scanned: 0, indexed: 0, skippedUnchanged: 0)
        }

        if ProcessInfo.processInfo.thermalState == .critical {
            return IndexStats(scanned: 0, indexed: 0, skippedUnchanged: 0)
        }

        let urls = collectCandidateURLs(in: directory, recursive: recursive, maxFiles: maxFiles)
        let preloadedMeta = urls.isEmpty ? [:] : preloadDirectoryMeta(directory: directory, recursive: recursive)
        var dirIgnoreCache: [String: [String]] = [:]
        var toIndex: [PendingIndexTarget] = []
        var skipped = 0

        for url in urls {
            if Task.isCancelled { break }
            let std = url.standardizedFileURL
            let parentPath = std.deletingLastPathComponent().path
            let ignore: [String]
            if let cached = dirIgnoreCache[parentPath] {
                ignore = cached
            } else {
                let loaded = PrivacyGuard.loadGotooIgnore(around: std.deletingLastPathComponent())
                dirIgnoreCache[parentPath] = loaded
                ignore = loaded
            }

            if respectAllowedRoots && !PrivacyGuard.shouldIndex(url: std, settings: settings) {
                continue
            }
            if PrivacyGuard.isSensitive(url: std, customPatterns: settings.customIgnorePatterns, ignorePatterns: ignore) {
                continue
            }

            if let meta = fileMetaIfNeedsIndex(url: std, preloaded: preloadedMeta[std.path], queryIfMissing: false) {
                toIndex.append(
                    PendingIndexTarget(
                        url: std,
                        inode: meta.inode,
                        sizeBytes: meta.sizeBytes,
                        mtime: meta.mtime,
                        ctime: meta.ctime
                    ))
            } else {
                skipped += 1
            }
        }

        let generation = clearGeneration
        var indexed = 0
        // 在共享有界池外执行器中执行高耗时的 PDF / Vision OCR 抽取，避免阻塞 actor 与 Swift 协同线程池
        let batchSize = 8
        for start in stride(from: 0, to: toIndex.count, by: batchSize) {
            if Task.isCancelled || clearGeneration != generation { break }
            if ProcessInfo.processInfo.thermalState == .critical { break }
            let slice = Array(toIndex[start..<min(toIndex.count, start + batchSize)])
            let payloads: [PreparedIndexPayload] = await withTaskGroup(of: (Int, PreparedIndexPayload?).self) { group in
                for (idx, item) in slice.enumerated() {
                    group.addTask {
                        let payload: PreparedIndexPayload? = await ContentExtractor.runOffPool(onCancel: { nil }) {
                            Self.preparePayload(
                                url: item.url,
                                inode: item.inode,
                                sizeBytes: item.sizeBytes,
                                mtime: item.mtime,
                                ctime: item.ctime
                            )
                        }
                        return (idx, payload)
                    }
                }
                var collected: [(Int, PreparedIndexPayload)] = []
                collected.reserveCapacity(slice.count)
                for await (idx, payload) in group {
                    if let payload {
                        collected.append((idx, payload))
                    }
                }
                collected.sort { $0.0 < $1.0 }
                return collected.map(\.1)
            }

            if Task.isCancelled || clearGeneration != generation { break }
            try? db.inTransaction {
                for payload in payloads {
                    if Task.isCancelled || clearGeneration != generation { break }
                    guard let currentMeta = fileMetaIfNeedsIndex(url: payload.stdURL),
                        currentMeta.inode == payload.inode,
                        currentMeta.sizeBytes == payload.sizeBytes,
                        abs(currentMeta.mtime - payload.mtime) < 0.01,
                        abs(currentMeta.ctime - payload.ctime) < 0.01
                    else {
                        continue
                    }
                    if persistPayload(payload) {
                        indexed += 1
                    }
                }
            }
            if ProcessInfo.processInfo.thermalState == .serious {
                try? await Task.sleep(for: .milliseconds(20))
            } else {
                await Task.yield()
            }
        }

        if !Task.isCancelled && clearGeneration == generation {
            pruneMissingFiles(in: directory, recursive: recursive)
        }
        return IndexStats(scanned: urls.count, indexed: indexed, skippedUnchanged: skipped)
    }

    @discardableResult
    public func indexFiles(urls: [URL], settings: AISettings) async -> IndexStats {
        var seenPaths = Set<String>()
        var uniqueURLs: [URL] = []
        uniqueURLs.reserveCapacity(urls.count)
        for url in urls {
            guard url.isFileURL else { continue }
            let std = url.standardizedFileURL
            if seenPaths.insert(std.path).inserted {
                uniqueURLs.append(std)
            }
        }
        guard !uniqueURLs.isEmpty, !Task.isCancelled else {
            return IndexStats(scanned: 0, indexed: 0, skippedUnchanged: 0)
        }

        var dirIgnoreCache: [String: [String]] = [:]
        var eligibleURLs: [URL] = []
        eligibleURLs.reserveCapacity(uniqueURLs.count)

        for std in uniqueURLs {
            if Task.isCancelled {
                return IndexStats(scanned: uniqueURLs.count, indexed: 0, skippedUnchanged: 0)
            }
            let parentURL = std.deletingLastPathComponent()
            let parentPath = parentURL.path
            let ignore: [String]
            if let cached = dirIgnoreCache[parentPath] {
                ignore = cached
            } else {
                let loaded = PrivacyGuard.loadGotooIgnore(around: parentURL)
                dirIgnoreCache[parentPath] = loaded
                ignore = loaded
            }

            if PrivacyGuard.isSensitive(url: std, customPatterns: settings.customIgnorePatterns, ignorePatterns: ignore) {
                continue
            }
            eligibleURLs.append(std)
        }

        guard !eligibleURLs.isEmpty else {
            return IndexStats(scanned: uniqueURLs.count, indexed: 0, skippedUnchanged: 0)
        }

        let preloadedMeta = preloadFileMeta(paths: eligibleURLs.map(\.path))
        var toIndex: [PendingIndexTarget] = []
        toIndex.reserveCapacity(eligibleURLs.count)
        var skipped = 0

        for std in eligibleURLs {
            if Task.isCancelled {
                return IndexStats(scanned: uniqueURLs.count, indexed: 0, skippedUnchanged: skipped)
            }
            if let meta = fileMetaIfNeedsIndex(url: std, preloaded: preloadedMeta[std.path], queryIfMissing: false) {
                toIndex.append(
                    PendingIndexTarget(
                        url: std,
                        inode: meta.inode,
                        sizeBytes: meta.sizeBytes,
                        mtime: meta.mtime,
                        ctime: meta.ctime
                    ))
            } else {
                skipped += 1
            }
        }

        guard !toIndex.isEmpty, !Task.isCancelled else {
            return IndexStats(scanned: uniqueURLs.count, indexed: 0, skippedUnchanged: skipped)
        }

        let generation = clearGeneration
        let payloads: [PreparedIndexPayload] = await withTaskGroup(of: (Int, PreparedIndexPayload?).self) { group in
            for (idx, item) in toIndex.enumerated() {
                group.addTask {
                    let payload: PreparedIndexPayload? = await ContentExtractor.runOffPool(onCancel: { nil }) {
                        Self.preparePayload(
                            url: item.url,
                            inode: item.inode,
                            sizeBytes: item.sizeBytes,
                            mtime: item.mtime,
                            ctime: item.ctime
                        )
                    }
                    return (idx, payload)
                }
            }
            var ordered = Array<PreparedIndexPayload?>(repeating: nil, count: toIndex.count)
            for await (idx, payload) in group {
                ordered[idx] = payload
            }
            return ordered.compactMap { $0 }
        }

        guard !Task.isCancelled, clearGeneration == generation, !payloads.isEmpty else {
            return IndexStats(scanned: uniqueURLs.count, indexed: 0, skippedUnchanged: skipped)
        }

        var indexed = 0
        try? db.inTransaction {
            for payload in payloads {
                if Task.isCancelled || clearGeneration != generation { break }
                guard let currentMeta = fileMetaIfNeedsIndex(url: payload.stdURL),
                    currentMeta.inode == payload.inode,
                    currentMeta.sizeBytes == payload.sizeBytes,
                    abs(currentMeta.mtime - payload.mtime) < 0.01,
                    abs(currentMeta.ctime - payload.ctime) < 0.01
                else {
                    continue
                }
                if persistPayload(payload) {
                    indexed += 1
                }
            }
        }
        return IndexStats(scanned: uniqueURLs.count, indexed: indexed, skippedUnchanged: skipped)
    }

    @discardableResult
    public func indexSingleFile(url: URL, settings: AISettings) async -> Bool {
        let stats = await indexFiles(urls: [url], settings: settings)
        return stats.indexed > 0
    }

    public func pruneMissingFiles(in directory: URL? = nil, recursive: Bool = true) {
        let fm = FileManager.default
        let rows: [(id: Int64, path: String)]
        if let directory {
            let scope = PathScopeRange(directory: directory)
            if recursive {
                rows =
                    (try? db.query(
                        "SELECT file_id, path FROM indexed_files WHERE path = ? OR (path >= ? AND path < ?);",
                        bindings: [.text(scope.exactPath), .text(scope.prefix), .text(scope.upperBound)],
                        mapRow: { ($0.int(0), $0.text(1) ?? "") }
                    )) ?? []
            } else {
                rows =
                    (try? db.query(
                        "SELECT file_id, path FROM indexed_files WHERE parent_path = ?;",
                        bindings: [.text(scope.exactPath)],
                        mapRow: { ($0.int(0), $0.text(1) ?? "") }
                    )) ?? []
            }
        } else {
            rows =
                (try? db.query(
                    "SELECT file_id, path FROM indexed_files;",
                    mapRow: { ($0.int(0), $0.text(1) ?? "") }
                )) ?? []
        }

        let missingIDs = rows.filter { !$0.path.isEmpty && !fm.fileExists(atPath: $0.path) }.map(\.id)
        guard !missingIDs.isEmpty else { return }
        do {
            try db.inTransaction {
                for start in stride(from: 0, to: missingIDs.count, by: 500) {
                    let chunk = Array(missingIDs[start..<min(missingIDs.count, start + 500)])
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                    let bindings = chunk.map { SQLiteDatabase.BindValue.int($0) }
                    try db.execute("DELETE FROM files_fts WHERE rowid IN (\(placeholders));", bindings: bindings)
                    try db.execute("DELETE FROM indexed_files WHERE file_id IN (\(placeholders));", bindings: bindings)
                }
            }
            for id in missingIDs {
                removeCachedEmbedding(for: id)
                invalidateVisualPrint(for: id)
            }
        } catch {}
    }

    private func collectCandidateURLs(in directory: URL, recursive: Bool, maxFiles: Int) -> [URL] {
        let fm = FileManager.default
        if !recursive {
            let items =
                (try? fm.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
            return items.filter { url in
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                return !isDir && !PrivacyGuard.shouldSkipDirectory(url)
            }.prefix(maxFiles).map { $0 }
        }

        var collected: [URL] = []
        if let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let url as URL in enumerator {
                let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                let isDir = vals?.isDirectory ?? false
                if isDir {
                    if PrivacyGuard.shouldSkipDirectory(url) || vals?.isPackage == true {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                collected.append(url)
                if collected.count >= maxFiles { break }
            }
        }
        return collected
    }

    private func preloadDirectoryMeta(directory: URL, recursive: Bool) -> [String: ExistingFileMeta] {
        let scope = PathScopeRange(directory: directory)
        let rows: [(String, ExistingFileMeta)]
        if recursive {
            rows =
                (try? db.query(
                    "SELECT path, inode, size_bytes, modified_at, ctime FROM indexed_files WHERE path = ? OR (path >= ? AND path < ?);",
                    bindings: [.text(scope.exactPath), .text(scope.prefix), .text(scope.upperBound)],
                    mapRow: {
                        (
                            $0.text(0) ?? "",
                            ExistingFileMeta(inode: $0.int(1), sizeBytes: $0.int(2), mtime: $0.double(3), ctime: $0.double(4))
                        )
                    }
                )) ?? []
        } else {
            rows =
                (try? db.query(
                    "SELECT path, inode, size_bytes, modified_at, ctime FROM indexed_files WHERE parent_path = ?;",
                    bindings: [.text(scope.exactPath)],
                    mapRow: {
                        (
                            $0.text(0) ?? "",
                            ExistingFileMeta(inode: $0.int(1), sizeBytes: $0.int(2), mtime: $0.double(3), ctime: $0.double(4))
                        )
                    }
                )) ?? []
        }
        var map: [String: ExistingFileMeta] = [:]
        map.reserveCapacity(rows.count)
        for (path, meta) in rows where !path.isEmpty {
            map[path] = meta
        }
        return map
    }

    private func preloadFileMeta(paths: [String]) -> [String: ExistingFileMeta] {
        guard !paths.isEmpty else { return [:] }
        var map: [String: ExistingFileMeta] = [:]
        map.reserveCapacity(paths.count)
        for start in stride(from: 0, to: paths.count, by: 500) {
            let chunk = Array(paths[start..<min(paths.count, start + 500)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let bindings = chunk.map { SQLiteDatabase.BindValue.text($0) }
            let rows =
                (try? db.query(
                    "SELECT path, inode, size_bytes, modified_at, ctime FROM indexed_files WHERE path IN (\(placeholders));",
                    bindings: bindings,
                    mapRow: {
                        (
                            $0.text(0) ?? "",
                            ExistingFileMeta(inode: $0.int(1), sizeBytes: $0.int(2), mtime: $0.double(3), ctime: $0.double(4))
                        )
                    }
                )) ?? []
            for (path, meta) in rows where !path.isEmpty {
                map[path] = meta
            }
        }
        return map
    }

    private func fileMetaIfNeedsIndex(
        url: URL,
        preloaded: ExistingFileMeta? = nil,
        queryIfMissing: Bool = true
    ) -> (inode: Int64, sizeBytes: Int64, mtime: Double, ctime: Double)? {
        let std = url.standardizedFileURL
        var st = stat()
        guard lstat(std.path, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) != S_IFDIR else { return nil }
        let inode = Int64(st.st_ino)
        let sizeBytes = Int64(st.st_size)
        let vals = try? std.resourceValues(forKeys: [.contentModificationDateKey])
        let mtime = (vals?.contentModificationDate ?? Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))).timeIntervalSince1970
        let ctime = Double(st.st_ctimespec.tv_sec) + Double(st.st_ctimespec.tv_nsec) * 1e-9

        let existing: ExistingFileMeta?
        if let preloaded {
            existing = preloaded
        } else if queryIfMissing {
            existing = try? db.query(
                "SELECT inode, size_bytes, modified_at, ctime FROM indexed_files WHERE path = ?;",
                bindings: [.text(std.path)],
                mapRow: { ExistingFileMeta(inode: $0.int(0), sizeBytes: $0.int(1), mtime: $0.double(2), ctime: $0.double(3)) }
            ).first
        } else {
            existing = nil
        }

        if let existing,
            existing.inode == inode,
            existing.sizeBytes == sizeBytes,
            abs(existing.mtime - mtime) < 0.01,
            abs(existing.ctime - ctime) < 0.01
        {
            return nil
        }
        return (inode, sizeBytes, mtime, ctime)
    }

    private nonisolated static func preparePayload(
        url: URL,
        inode: Int64,
        sizeBytes: Int64,
        mtime: Double,
        ctime: Double
    ) -> PreparedIndexPayload {
        let extracted = ContentExtractor.extract(url: url, includeVision: true)
        let fileName = url.lastPathComponent

        let briefText: String = {
            if !extracted.ocrText.isNilOrEmpty {
                return "OCR 识别 \(extracted.ocrText?.prefix(80).replacingOccurrences(of: "\n", with: " ") ?? "")"
            }
            if !extracted.text.isEmpty {
                return String(extracted.text.prefix(100)).replacingOccurrences(of: "\n", with: " ")
            }
            return extracted.kind
        }()

        let combinedForEmbed = [
            fileName,
            url.deletingLastPathComponent().lastPathComponent,
            extracted.finderComment,
            extracted.tagNames.joined(separator: " "),
            String(extracted.text.prefix(2400)),
        ].filter { !$0.isEmpty }.joined(separator: "\n")

        let vec = SemanticEmbedder.embed(text: combinedForEmbed)
        let vecData = VectorMath.encodeFloat32(vec)
        let pathTokens = SemanticEmbedder.searchTokensString(for: url, extra: extracted.tagNames)
        let ftsText = SemanticEmbedder.ftsSearchableText(from: extracted.text, maxChars: 16_000)

        return PreparedIndexPayload(
            stdURL: url,
            inode: inode,
            sizeBytes: sizeBytes,
            mtime: mtime,
            ctime: ctime,
            extracted: extracted,
            briefText: briefText,
            vec: vec,
            vecData: vecData,
            pathTokens: pathTokens,
            ftsText: ftsText
        )
    }

    @discardableResult
    private func persistPayload(_ payload: PreparedIndexPayload) -> Bool {
        let std = payload.stdURL
        let extracted = payload.extracted
        let fileName = std.lastPathComponent
        let ext = std.pathExtension.lowercased()
        let parentPath = std.deletingLastPathComponent().path
        let now = Date().timeIntervalSince1970

        do {
            var persistedFileID: Int64 = 0
            try db.inTransaction {
                let targetFileID: Int64
                if let oldRow = try db.query(
                    "SELECT file_id FROM indexed_files WHERE path = ?;",
                    bindings: [.text(std.path)],
                    mapRow: { $0.int(0) }
                ).first {
                    try db.execute("DELETE FROM files_fts WHERE rowid = ?;", bindings: [.int(oldRow)])
                    try db.execute(
                        """
                        UPDATE indexed_files
                        SET inode = ?, parent_path = ?, file_name = ?, ext = ?, size_bytes = ?,
                            modified_at = ?, ctime = ?, kind = ?, ocr_text = ?, summary_brief = ?, indexed_at = ?
                        WHERE file_id = ?;
                        """,
                        bindings: [
                            .int(payload.inode), .text(parentPath), .text(fileName), .text(ext),
                            .int(payload.sizeBytes), .double(payload.mtime), .double(payload.ctime),
                            .text(extracted.kind),
                            extracted.ocrText.map(SQLiteDatabase.BindValue.text) ?? .null,
                            .text(payload.briefText), .double(now), .int(oldRow),
                        ]
                    )
                    targetFileID = oldRow
                } else {
                    targetFileID = try db.execute(
                        """
                        INSERT INTO indexed_files
                        (path, inode, parent_path, file_name, ext, size_bytes, modified_at, ctime, content_hash, kind, ocr_text, summary_brief, indexed_at)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, ?, ?, ?);
                        """,
                        bindings: [
                            .text(std.path), .int(payload.inode), .text(parentPath), .text(fileName),
                            .text(ext), .int(payload.sizeBytes), .double(payload.mtime), .double(payload.ctime),
                            .text(extracted.kind),
                            extracted.ocrText.map(SQLiteDatabase.BindValue.text) ?? .null,
                            .text(payload.briefText), .double(now),
                        ]
                    )
                }

                try db.execute(
                    "INSERT INTO files_fts (rowid, file_name, path_tokens, extracted_text, finder_comment) VALUES (?, ?, ?, ?, ?);",
                    bindings: [
                        .int(targetFileID), .text(fileName), .text(payload.pathTokens),
                        .text(payload.ftsText),
                        .text([extracted.finderComment, extracted.tagNames.joined(separator: " ")].joined(separator: " ")),
                    ]
                )

                try db.execute(
                    """
                    INSERT OR REPLACE INTO file_embeddings (file_id, chunk_index, model_id, dim, vector_blob)
                    VALUES (?, 0, ?, ?, ?);
                    """,
                    bindings: [
                        .int(targetFileID), .text(SemanticEmbedder.modelID),
                        .int(Int64(SemanticEmbedder.dimension)), .blob(payload.vecData),
                    ]
                )

                if let printData = extracted.visualPrintData {
                    try db.execute(
                        """
                        INSERT OR REPLACE INTO visual_prints (file_id, revision, pixel_width, pixel_height, print_blob)
                        VALUES (?, 1, ?, ?, ?);
                        """,
                        bindings: [
                            .int(targetFileID), .int(Int64(extracted.pixelWidth)),
                            .int(Int64(extracted.pixelHeight)), .blob(printData),
                        ]
                    )
                }
                persistedFileID = targetFileID
            }

            if hasHydratedEmbeddings {
                let entry = CachedEmbeddingEntry(
                    fileID: persistedFileID,
                    path: std.path,
                    fileName: fileName,
                    ext: ext,
                    kind: extracted.kind,
                    ocrText: extracted.ocrText,
                    summaryBrief: payload.briefText,
                    vector: payload.vec
                )
                if let existing = embeddingCache[persistedFileID] {
                    existing.entry = entry
                    moveEmbeddingNodeToHead(existing)
                } else {
                    let node = CachedEmbeddingNode(fileID: persistedFileID, entry: entry)
                    embeddingCache[persistedFileID] = node
                    insertEmbeddingNodeAtHead(node)
                }
                while embeddingCache.count > maxCachedEmbeddings, evictEmbeddingTail() != nil {
                    embeddingCacheIsComplete = false
                }
            }
            invalidateVisualPrint(for: persistedFileID)
            return true
        } catch {
            return false
        }
    }

    private func ensureEmbeddingsHydrated() {
        guard !hasHydratedEmbeddings else { return }
        let totalCount = Int(
            (try? db.query(
                "SELECT COUNT(*) FROM file_embeddings WHERE model_id = ?;",
                bindings: [.text(SemanticEmbedder.modelID)],
                mapRow: { $0.int(0) }
            ).first) ?? 0)

        let isComplete = totalCount <= maxCachedEmbeddings
        let sql: String
        let bindings: [SQLiteDatabase.BindValue]
        if isComplete {
            sql = """
                SELECT f.file_id, f.path, f.file_name, f.ext, f.kind, f.ocr_text, f.summary_brief, e.vector_blob
                FROM file_embeddings e
                JOIN indexed_files f ON f.file_id = e.file_id
                WHERE e.model_id = ?;
                """
            bindings = [.text(SemanticEmbedder.modelID)]
        } else {
            sql = """
                SELECT f.file_id, f.path, f.file_name, f.ext, f.kind, f.ocr_text, f.summary_brief, e.vector_blob
                FROM indexed_files f
                CROSS JOIN file_embeddings e ON e.file_id = f.file_id
                WHERE e.model_id = ?
                ORDER BY f.modified_at DESC
                LIMIT ?;
                """
            bindings = [.text(SemanticEmbedder.modelID), .int(Int64(maxCachedEmbeddings))]
        }
        let rows =
            (try? db.query(sql, bindings: bindings) { row in
                CachedEmbeddingEntry(
                    fileID: row.int(0),
                    path: row.text(1) ?? "",
                    fileName: row.text(2) ?? "",
                    ext: row.text(3) ?? "",
                    kind: row.text(4) ?? "other",
                    ocrText: row.text(5),
                    summaryBrief: row.text(6),
                    vector: VectorMath.decodeFloat32(row.blob(7) ?? Data())
                )
            }) ?? []

        clearEmbeddingCache()
        embeddingCache.reserveCapacity(rows.count)
        for entry in rows.reversed() {
            if let existing = embeddingCache[entry.fileID] {
                existing.entry = entry
            } else {
                let node = CachedEmbeddingNode(fileID: entry.fileID, entry: entry)
                embeddingCache[entry.fileID] = node
                insertEmbeddingNodeAtHead(node)
            }
        }
        embeddingCacheIsComplete = isComplete
        hasHydratedEmbeddings = true
    }

    private func streamUncachedVectorRows(
        scope: PathScopeRange?,
        onRow: (Int64, SQLiteDatabase.StatementRow) -> Void
    ) {
        if let scope {
            let scopedIDs =
                (try? db.query(
                    "SELECT file_id FROM indexed_files WHERE path = ? OR (path >= ? AND path < ?);",
                    bindings: [.text(scope.exactPath), .text(scope.prefix), .text(scope.upperBound)],
                    mapRow: { $0.int(0) }
                )) ?? []
            let uncachedIDs = scopedIDs.filter { embeddingCache[$0] == nil }
            for start in stride(from: 0, to: uncachedIDs.count, by: Self.vectorStreamBatchSize) {
                let chunk = Array(uncachedIDs[start..<min(uncachedIDs.count, start + Self.vectorStreamBatchSize)])
                streamUncachedVectorBatch(fileIDs: chunk, onRow: onRow)
            }
            return
        }

        var lastFileID: Int64 = 0
        while true {
            let batchIDs =
                (try? db.query(
                    """
                    SELECT file_id
                    FROM file_embeddings
                    WHERE model_id = ? AND file_id > ?
                    ORDER BY file_id ASC
                    LIMIT ?;
                    """,
                    bindings: [
                        .text(SemanticEmbedder.modelID),
                        .int(lastFileID),
                        .int(Int64(Self.vectorStreamBatchSize)),
                    ],
                    mapRow: { $0.int(0) }
                )) ?? []
            guard let batchLastID = batchIDs.last else { break }
            lastFileID = batchLastID
            let uncachedIDs = batchIDs.filter { embeddingCache[$0] == nil }
            if !uncachedIDs.isEmpty {
                streamUncachedVectorBatch(fileIDs: uncachedIDs, onRow: onRow)
            }
            if batchIDs.count < Self.vectorStreamBatchSize {
                break
            }
        }
    }

    private func streamUncachedVectorBatch(
        fileIDs: [Int64],
        onRow: (Int64, SQLiteDatabase.StatementRow) -> Void
    ) {
        guard !fileIDs.isEmpty else { return }
        let placeholders = Array(repeating: "?", count: fileIDs.count).joined(separator: ", ")
        var bindings: [SQLiteDatabase.BindValue] = [.text(SemanticEmbedder.modelID)]
        bindings.reserveCapacity(fileIDs.count + 1)
        for id in fileIDs {
            bindings.append(.int(id))
        }
        try? db.queryEach(
            """
            SELECT e.file_id, f.path, f.file_name, f.ext, e.vector_blob
            FROM file_embeddings e
            JOIN indexed_files f ON f.file_id = e.file_id
            WHERE e.model_id = ? AND e.file_id IN (\(placeholders));
            """,
            bindings: bindings
        ) { row in
            onRow(row.int(0), row)
        }
    }

    private func fetchIndexedMetadata(
        for fileIDs: [Int64]
    ) -> [Int64: (kind: String, ocrText: String?, summaryBrief: String?)] {
        guard !fileIDs.isEmpty else { return [:] }
        var metadata: [Int64: (kind: String, ocrText: String?, summaryBrief: String?)] = [:]
        metadata.reserveCapacity(fileIDs.count)
        for start in stride(from: 0, to: fileIDs.count, by: 500) {
            let chunk = Array(fileIDs[start..<min(fileIDs.count, start + 500)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let bindings = chunk.map { SQLiteDatabase.BindValue.int($0) }
            try? db.queryEach(
                "SELECT file_id, kind, ocr_text, summary_brief FROM indexed_files WHERE file_id IN (\(placeholders));",
                bindings: bindings
            ) { row in
                metadata[row.int(0)] = (
                    kind: row.text(1) ?? "other",
                    ocrText: row.text(2),
                    summaryBrief: row.text(3)
                )
            }
        }
        return metadata
    }

    internal var debugVectorScanMetrics: VectorScanMetrics {
        VectorScanMetrics(
            scanPasses: vectorScanPasses,
            cachedVectorsScored: vectorCachedScored,
            streamedBlobRowsRead: vectorStreamedBlobRowsRead,
            streamedBlobBytesRead: vectorStreamedBlobBytesRead
        )
    }

    internal func resetDebugVectorScanMetrics() {
        vectorScanPasses = 0
        vectorCachedScored = 0
        vectorStreamedBlobRowsRead = 0
        vectorStreamedBlobBytesRead = 0
    }

    internal var debugDiskExistenceCheckCount: Int {
        diskExistenceChecks
    }

    internal func resetDebugDiskExistenceCheckCount() {
        diskExistenceChecks = 0
    }

    private func fileExistsOnDisk(_ path: String) -> Bool {
        diskExistenceChecks += 1
        return FileManager.default.fileExists(atPath: path)
    }

    public var cachedEmbeddingCount: Int {
        embeddingCache.count
    }

    internal var debugCachedEmbeddingFileNamesMostRecentFirst: [String] {
        var names: [String] = []
        names.reserveCapacity(embeddingCache.count)
        var cur = embeddingCacheHead
        while let node = cur {
            names.append(node.entry.fileName)
            cur = node.next
        }
        return names
    }

    internal var debugCachedEmbeddingFileNamesOldestFirst: [String] {
        var names: [String] = []
        names.reserveCapacity(embeddingCache.count)
        var cur = embeddingCacheTail
        while let node = cur {
            names.append(node.entry.fileName)
            cur = node.prev
        }
        return names
    }

    private func insertEmbeddingNodeAtHead(_ node: CachedEmbeddingNode) {
        node.prev = nil
        node.next = embeddingCacheHead
        embeddingCacheHead?.prev = node
        embeddingCacheHead = node
        if embeddingCacheTail == nil {
            embeddingCacheTail = node
        }
    }

    private func unlinkEmbeddingNode(_ node: CachedEmbeddingNode) {
        let prev = node.prev
        let next = node.next
        if let prev {
            prev.next = next
        } else {
            embeddingCacheHead = next
        }
        if let next {
            next.prev = prev
        } else {
            embeddingCacheTail = prev
        }
        node.prev = nil
        node.next = nil
    }

    private func moveEmbeddingNodeToHead(_ node: CachedEmbeddingNode) {
        guard embeddingCacheHead !== node else { return }
        unlinkEmbeddingNode(node)
        insertEmbeddingNodeAtHead(node)
    }

    @discardableResult
    private func evictEmbeddingTail() -> CachedEmbeddingNode? {
        guard let tail = embeddingCacheTail else { return nil }
        unlinkEmbeddingNode(tail)
        embeddingCache.removeValue(forKey: tail.fileID)
        return tail
    }

    private func removeCachedEmbedding(for fileID: Int64) {
        guard let node = embeddingCache.removeValue(forKey: fileID) else { return }
        unlinkEmbeddingNode(node)
    }

    private func clearEmbeddingCache() {
        var cur = embeddingCacheHead
        while let node = cur {
            cur = node.next
            node.prev = nil
            node.next = nil
        }
        embeddingCacheHead = nil
        embeddingCacheTail = nil
        embeddingCache.removeAll()
    }

    public var cachedVisualPrintCount: Int {
        visualPrintCache.count
    }

    public var visualQueryMetrics: VisualQueryMetrics {
        VisualQueryMetrics(
            blobRowsRead: visualBlobRowsRead,
            unarchiveCalls: visualUnarchiveCalls,
            cacheHits: visualCacheHits,
            cacheMisses: visualCacheMisses
        )
    }

    public func resetVisualQueryMetrics() {
        visualBlobRowsRead = 0
        visualUnarchiveCalls = 0
        visualCacheHits = 0
        visualCacheMisses = 0
    }

    private func insertVisualPrintNodeAtHead(_ node: VisualPrintCacheNode) {
        node.prev = nil
        node.next = visualPrintHead
        visualPrintHead?.prev = node
        visualPrintHead = node
        if visualPrintTail == nil {
            visualPrintTail = node
        }
    }

    private func unlinkVisualPrintNode(_ node: VisualPrintCacheNode) {
        let prev = node.prev
        let next = node.next
        if let prev {
            prev.next = next
        } else {
            visualPrintHead = next
        }
        if let next {
            next.prev = prev
        } else {
            visualPrintTail = prev
        }
        node.prev = nil
        node.next = nil
    }

    private func moveVisualPrintNodeToHead(_ node: VisualPrintCacheNode) {
        guard visualPrintHead !== node else { return }
        unlinkVisualPrintNode(node)
        insertVisualPrintNodeAtHead(node)
    }

    private func cachedVisualPrint(for fileID: Int64, promote: Bool = true) -> VNFeaturePrintObservation? {
        guard let node = visualPrintCache[fileID] else {
            visualCacheMisses += 1
            return nil
        }
        visualCacheHits += 1
        if promote {
            moveVisualPrintNodeToHead(node)
        }
        return node.observation
    }

    private func storeVisualPrint(_ observation: VNFeaturePrintObservation, for fileID: Int64) {
        if let existing = visualPrintCache[fileID] {
            existing.observation = observation
            moveVisualPrintNodeToHead(existing)
            return
        }
        while visualPrintCache.count >= maxVisualPrintCacheCount, let tail = visualPrintTail {
            unlinkVisualPrintNode(tail)
            visualPrintCache.removeValue(forKey: tail.fileID)
        }
        let node = VisualPrintCacheNode(fileID: fileID, observation: observation)
        visualPrintCache[fileID] = node
        insertVisualPrintNodeAtHead(node)
    }

    private func unarchiveVisualPrintTransient(_ blob: Data) -> VNFeaturePrintObservation? {
        visualUnarchiveCalls += 1
        return ContentExtractor.unarchiveFeaturePrint(blob)
    }

    private func unarchiveAndCacheVisualPrint(fileID: Int64, blob: Data) -> VNFeaturePrintObservation? {
        guard let obs = unarchiveVisualPrintTransient(blob) else { return nil }
        storeVisualPrint(obs, for: fileID)
        return obs
    }

    private func invalidateVisualPrint(for fileID: Int64) {
        guard let node = visualPrintCache.removeValue(forKey: fileID) else { return }
        unlinkVisualPrintNode(node)
    }

    private func clearVisualPrintCache() {
        var cur = visualPrintHead
        while let node = cur {
            cur = node.next
            node.prev = nil
            node.next = nil
        }
        visualPrintHead = nil
        visualPrintTail = nil
        visualPrintCache.removeAll()
    }

    // MARK: - 混合语义检索（FTS5 BM25 + Accelerate 向量 RRF 融合）

    public func search(query: String, scopeDirectory: URL? = nil, limit: Int = 30) -> [SearchHit] {
        let clampedLimit = max(1, min(200, limit))
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let scope = scopeDirectory.map(PathScopeRange.init(directory:))

        struct Candidate {
            let fileID: Int64
            let path: String
            let fileName: String
            let kind: String
            let ocrText: String?
            let summaryBrief: String?
            var ftsRank: Int?
            var vecSim: Float = 0
            var nameBoost: Double = 0
        }

        var map: [Int64: Candidate] = [:]

        func inScope(_ path: String) -> Bool {
            guard let scope else { return true }
            return scope.contains(path)
        }

        // 1. SQLite FTS5 BM25 召回（若限定目录，在 SQL 层先用可走索引的路径范围过滤再 LIMIT）
        if let ftsQuery = buildSafeFTSQuery(from: trimmed) {
            let sql: String
            let bindings: [SQLiteDatabase.BindValue]
            if let scope {
                sql = """
                    SELECT f.file_id, f.path, f.file_name, f.kind, f.ocr_text, f.summary_brief, bm25(files_fts) AS rank_score
                    FROM files_fts
                    JOIN indexed_files f ON f.file_id = files_fts.rowid
                    WHERE files_fts MATCH ? AND (f.path = ? OR (f.path >= ? AND f.path < ?))
                    ORDER BY rank_score ASC
                    LIMIT 200;
                    """
                bindings = [.text(ftsQuery), .text(scope.exactPath), .text(scope.prefix), .text(scope.upperBound)]
            } else {
                sql = """
                    SELECT f.file_id, f.path, f.file_name, f.kind, f.ocr_text, f.summary_brief, bm25(files_fts) AS rank_score
                    FROM files_fts
                    JOIN indexed_files f ON f.file_id = files_fts.rowid
                    WHERE files_fts MATCH ?
                    ORDER BY rank_score ASC
                    LIMIT 200;
                    """
                bindings = [.text(ftsQuery)]
            }
            let rows =
                (try? db.query(sql, bindings: bindings) { row in
                    (
                        id: row.int(0),
                        path: row.text(1) ?? "",
                        name: row.text(2) ?? "",
                        kind: row.text(3) ?? "other",
                        ocr: row.text(4),
                        brief: row.text(5)
                    )
                }) ?? []

            for (rankIdx, r) in rows.enumerated() where inScope(r.path) {
                map[r.id] = Candidate(
                    fileID: r.id, path: r.path, fileName: r.name, kind: r.kind,
                    ocrText: r.ocr, summaryBrief: r.brief, ftsRank: rankIdx
                )
            }
        }

        // 2. 向量余弦相似度召回（内存缓存优先 + 超限按批次流式零拷贝 vDSP 扫描未缓存行）
        let qVec = SemanticEmbedder.embed(text: trimmed)
        ensureEmbeddingsHydrated()
        vectorScanPasses += 1

        struct ScoredVectorCandidate {
            let fileID: Int64
            let sim: Float
            let path: String
            let fileName: String
            let cachedEntry: CachedEmbeddingEntry?
        }

        let fm = FileManager.default
        var vecScored: [ScoredVectorCandidate] = []
        for node in embeddingCache.values where inScope(node.entry.path) {
            let entry = node.entry
            vectorCachedScored += 1
            let sim = VectorMath.dotProductNormalized(qVec, entry.vector)
            let nameHit = entry.fileName.localizedCaseInsensitiveContains(trimmed)
            if sim > 0.14 || nameHit {
                vecScored.append(
                    ScoredVectorCandidate(
                        fileID: entry.fileID,
                        sim: sim,
                        path: entry.path,
                        fileName: entry.fileName,
                        cachedEntry: entry
                    ))
            }
        }

        if !embeddingCacheIsComplete {
            streamUncachedVectorRows(scope: scope) { fileID, row in
                let sim = row.withBlobBytes(4) { rawBytes in
                    vectorStreamedBlobRowsRead += 1
                    vectorStreamedBlobBytesRead += rawBytes.count
                    return VectorMath.dotProductNormalized(qVec, rawFloat32Bytes: rawBytes)
                }
                let fileName = row.text(2) ?? ""
                let nameHit = fileName.localizedCaseInsensitiveContains(trimmed)
                if sim > 0.14 || nameHit {
                    let path = row.text(1) ?? ""
                    vecScored.append(
                        ScoredVectorCandidate(
                            fileID: fileID,
                            sim: sim,
                            path: path,
                            fileName: fileName,
                            cachedEntry: nil
                        ))
                }
            }
        }

        vecScored.sort {
            if $0.sim != $1.sim { return $0.sim > $1.sim }
            return $0.fileID < $1.fileID
        }

        var existenceCache: [String: Bool] = [:]
        existenceCache.reserveCapacity(min(256, map.count + vecScored.count))
        func fileExistsCached(_ path: String) -> Bool {
            if let cached = existenceCache[path] { return cached }
            let exists = fm.fileExists(atPath: path)
            existenceCache[path] = exists
            return exists
        }

        var vecRankMap: [Int64: Int] = [:]
        var liveVecCount = 0
        var pendingUncached: [ScoredVectorCandidate] = []
        let maxVecHits = max(80, clampedLimit * 2)
        for item in vecScored {
            guard fileExistsCached(item.path) else { continue }
            vecRankMap[item.fileID] = liveVecCount
            if var existing = map[item.fileID] {
                existing.vecSim = item.sim
                map[item.fileID] = existing
            } else if let cached = item.cachedEntry {
                map[item.fileID] = Candidate(
                    fileID: item.fileID, path: cached.path, fileName: cached.fileName,
                    kind: cached.kind, ocrText: cached.ocrText, summaryBrief: cached.summaryBrief,
                    ftsRank: nil, vecSim: item.sim
                )
            } else {
                pendingUncached.append(item)
            }
            liveVecCount += 1
            if liveVecCount >= maxVecHits { break }
        }

        if !pendingUncached.isEmpty {
            let metadataByID = fetchIndexedMetadata(for: pendingUncached.map(\.fileID))
            for item in pendingUncached {
                let meta = metadataByID[item.fileID]
                map[item.fileID] = Candidate(
                    fileID: item.fileID,
                    path: item.path,
                    fileName: item.fileName,
                    kind: meta?.kind ?? "other",
                    ocrText: meta?.ocrText,
                    summaryBrief: meta?.summaryBrief,
                    ftsRank: nil,
                    vecSim: item.sim
                )
            }
        }

        // 3. RRF (Reciprocal Rank Fusion) + 文件名直击加权 + 磁盘存在校验
        var hits: [SearchHit] = []
        for (id, cand) in map {
            guard fileExistsCached(cand.path) else { continue }
            var rrf: Double = 0
            if let fr = cand.ftsRank {
                rrf += 1.2 / Double(50 + fr)
            }
            if let vr = vecRankMap[id] {
                rrf += 1.0 / Double(55 + vr) + Double(max(0, cand.vecSim)) * 0.04
            }
            let exactNameBoost = cand.fileName.localizedCaseInsensitiveContains(trimmed) ? 0.06 : 0
            let totalScore = rrf + exactNameBoost

            let reason: String
            if let ocr = cand.ocrText, !ocr.isEmpty, ocr.localizedCaseInsensitiveContains(trimmed) || cand.ftsRank != nil && cand.kind == "image" {
                reason = "OCR 命中"
            } else if exactNameBoost > 0 {
                reason = "文件名匹配"
            } else if cand.ftsRank != nil {
                reason = "内容命中"
            } else {
                reason = "语义相关 (\(Int(max(0, min(99, cand.vecSim * 100))))%)"
            }

            let snippet = cand.ocrText?.replacingOccurrences(of: "\n", with: " ") ?? cand.summaryBrief ?? cand.kind
            hits.append(
                SearchHit(
                    url: URL(fileURLWithPath: cand.path),
                    fileName: cand.fileName,
                    kind: cand.kind,
                    score: totalScore,
                    matchReason: reason,
                    snippet: String(snippet.prefix(120))
                ))
        }

        hits.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.url.path < $1.url.path
        }
        return Array(hits.prefix(clampedLimit))
    }

    // MARK: - 视觉相似检索与局部关系图

    public func findSimilarImages(
        to targetURL: URL,
        scopeDirectory: URL? = nil,
        limit: Int = 20,
        maxDistance: Float = 0.72
    ) async -> [SearchHit] {
        let clampedLimit = max(1, min(200, limit))
        let std = targetURL.standardizedFileURL
        let targetFileID =
            (try? db.query(
                """
                SELECT f.file_id
                FROM visual_prints vp
                JOIN indexed_files f ON f.file_id = vp.file_id
                WHERE f.path = ?;
                """,
                bindings: [.text(std.path)],
                mapRow: { $0.int(0) }
            ))?.first

        let refObs: VNFeaturePrintObservation?
        if let targetFileID {
            if let cached = cachedVisualPrint(for: targetFileID, promote: scopeDirectory != nil) {
                refObs = cached
            } else if let blob =
                (try? db.query(
                    "SELECT print_blob FROM visual_prints WHERE file_id = ?;",
                    bindings: [.int(targetFileID)],
                    mapRow: { $0.blob(0) ?? Data() }
                ))?.first
            {
                visualBlobRowsRead += 1
                if scopeDirectory != nil || visualPrintCache.count < maxVisualPrintCacheCount {
                    refObs = unarchiveAndCacheVisualPrint(fileID: targetFileID, blob: blob)
                } else {
                    refObs = unarchiveVisualPrintTransient(blob)
                }
            } else {
                refObs = nil
            }
        } else {
            guard ContentExtractor.classifyKind(for: std) == "image" else {
                return []
            }
            guard let extracted = await ContentExtractor.extractVisualFeaturePrintOnlyAsync(url: std) else {
                return []
            }
            if Task.isCancelled { return [] }
            refObs = unarchiveVisualPrintTransient(extracted.printData)
        }
        guard let refObs else { return [] }

        struct VisualCandidate {
            let fileID: Int64
            let path: String
            let name: String
            let width: Int
            let height: Int
        }

        // Phase 1: 仅加载轻量元数据（不读取 print_blob），若指定目录则下推到 SQLite 路径前缀范围索引
        let candidateSQL: String
        let candidateBindings: [SQLiteDatabase.BindValue]
        if let scopeDirectory {
            let scope = PathScopeRange(directory: scopeDirectory)
            candidateSQL = """
                SELECT f.file_id, f.path, f.file_name, vp.pixel_width, vp.pixel_height
                FROM visual_prints vp
                JOIN indexed_files f ON f.file_id = vp.file_id
                WHERE f.path != ? AND (f.path = ? OR (f.path >= ? AND f.path < ?));
                """
            candidateBindings = [
                .text(std.path),
                .text(scope.exactPath),
                .text(scope.prefix),
                .text(scope.upperBound),
            ]
        } else {
            candidateSQL = """
                SELECT f.file_id, f.path, f.file_name, vp.pixel_width, vp.pixel_height
                FROM visual_prints vp
                JOIN indexed_files f ON f.file_id = vp.file_id
                WHERE f.path != ?;
                """
            candidateBindings = [.text(std.path)]
        }

        let allCandidates =
            (try? db.query(candidateSQL, bindings: candidateBindings) { row in
                VisualCandidate(
                    fileID: row.int(0),
                    path: row.text(1) ?? "",
                    name: row.text(2) ?? "",
                    width: Int(row.int(3)),
                    height: Int(row.int(4))
                )
            }) ?? []

        let candidates = allCandidates.filter { !$0.path.isEmpty }

        // Phase 2: 命中 LRU 缓存的候选直接评分；仅对未命中的候选按有界批次读取 print_blob
        let shouldCacheMisses = (scopeDirectory != nil) || (candidates.count <= maxVisualPrintCacheCount)
        var hits: [SearchHit] = []
        var missedCandidates: [VisualCandidate] = []
        missedCandidates.reserveCapacity(candidates.count)

        func scoreCandidate(_ candidate: VisualCandidate, observation: VNFeaturePrintObservation) {
            guard let dist = ContentExtractor.visualDistance(refObs, observation) else { return }
            guard dist <= maxDistance else { return }
            let sim = max(0.0, 1.0 - Double(dist) / 1.5)
            hits.append(
                SearchHit(
                    url: URL(fileURLWithPath: candidate.path),
                    fileName: candidate.name,
                    kind: "image",
                    score: sim,
                    matchReason: "视觉相似 \(Int((sim * 100).rounded()))%",
                    snippet: "\(candidate.width)×\(candidate.height)"
                ))
        }

        for candidate in candidates {
            if let cachedObs = cachedVisualPrint(for: candidate.fileID, promote: shouldCacheMisses) {
                scoreCandidate(candidate, observation: cachedObs)
            } else {
                missedCandidates.append(candidate)
            }
        }

        let batchSize = Self.visualPrintBlobBatchSize
        for start in stride(from: 0, to: missedCandidates.count, by: batchSize) {
            let chunk = Array(missedCandidates[start..<min(missedCandidates.count, start + batchSize)])
            var byID: [Int64: VisualCandidate] = [:]
            byID.reserveCapacity(chunk.count)
            var bindings: [SQLiteDatabase.BindValue] = []
            bindings.reserveCapacity(chunk.count)
            for candidate in chunk {
                byID[candidate.fileID] = candidate
                bindings.append(.int(candidate.fileID))
            }
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let blobRows =
                (try? db.query(
                    "SELECT file_id, print_blob FROM visual_prints WHERE file_id IN (\(placeholders));",
                    bindings: bindings
                ) { row in
                    (fileID: row.int(0), blob: row.blob(1) ?? Data())
                }) ?? []

            visualBlobRowsRead += blobRows.count

            for row in blobRows {
                guard let candidate = byID[row.fileID] else { continue }
                let obs: VNFeaturePrintObservation?
                if shouldCacheMisses {
                    obs = unarchiveAndCacheVisualPrint(fileID: row.fileID, blob: row.blob)
                } else {
                    obs = unarchiveVisualPrintTransient(row.blob)
                }
                if let obs {
                    scoreCandidate(candidate, observation: obs)
                }
            }
        }

        hits.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.url.path < $1.url.path
        }
        var liveHits: [SearchHit] = []
        liveHits.reserveCapacity(min(clampedLimit, hits.count))
        for hit in hits {
            guard fileExistsOnDisk(hit.url.path) else { continue }
            liveHits.append(hit)
            if liveHits.count >= clampedLimit { break }
        }
        return liveHits
    }

    public func findRelatedFiles(to targetURL: URL, inDirectory directory: URL? = nil, limit: Int = 10) async -> [RelationEdge] {
        let clampedLimit = max(1, min(100, limit))
        let std = targetURL.standardizedFileURL
        var edgesByPath: [String: RelationEdge] = [:]
        var verifiedLivePaths: Set<String> = []

        // 1. 仅对图片执行视觉近邻检索（避免对代码/PDF 误跑图片指纹）
        if ContentExtractor.classifyKind(for: std) == "image" {
            for vis in await findSimilarImages(to: std, scopeDirectory: directory, limit: 6, maxDistance: 0.65) {
                verifiedLivePaths.insert(vis.url.path)
                edgesByPath[vis.url.path] = RelationEdge(
                    targetURL: vis.url, targetName: vis.fileName,
                    affinity: vis.score, relationLabel: vis.matchReason
                )
            }
        }
        if Task.isCancelled { return [] }

        // 2. 语义近邻（先解析/计算目标向量，再执行单次候选扫描）
        ensureEmbeddingsHydrated()

        let targetVec: [Float]
        if let cachedTarget = embeddingCache.values.first(where: { $0.entry.path == std.path })?.entry {
            targetVec = cachedTarget.vector
        } else if let dbBlob =
            (try? db.query(
                """
                SELECT e.vector_blob FROM file_embeddings e
                JOIN indexed_files f ON f.file_id = e.file_id
                WHERE e.model_id = ? AND f.path = ? LIMIT 1;
                """,
                bindings: [.text(SemanticEmbedder.modelID), .text(std.path)],
                mapRow: { $0.blob(0) ?? Data() }
            ))?.first, !dbBlob.isEmpty
        {
            targetVec = VectorMath.decodeFloat32(dbBlob)
        } else {
            let computedVec: [Float]? = await ContentExtractor.runOffPool(onCancel: { nil }) {
                let ex = ContentExtractor.extract(url: std, includeVision: false)
                return SemanticEmbedder.embed(text: std.lastPathComponent + "\n" + String(ex.text.prefix(1500)))
            }
            guard !Task.isCancelled, let computedVec else { return [] }
            targetVec = computedVec
            ensureEmbeddingsHydrated()
        }

        let scope = directory.map(PathScopeRange.init(directory:))
        let targetExt = std.pathExtension.lowercased()
        let maxSameExtBoost = targetExt.isEmpty ? 0.0 : 0.08

        func recordEdge(into edges: inout [String: RelationEdge], path: String, fileName: String, ext: String, sim: Double) {
            guard !path.isEmpty, path != std.path else { return }
            let sameExtBoost = (!targetExt.isEmpty && ext == targetExt) ? 0.08 : 0.0
            let affinity = min(0.99, sim + sameExtBoost)
            guard affinity > 0.22 else { return }
            let edge = RelationEdge(
                targetURL: URL(fileURLWithPath: path),
                targetName: fileName,
                affinity: affinity,
                relationLabel: sim > 0.45 ? "高语义关联" : "同主题 / 同类型"
            )
            if let existing = edges[path] {
                if edge.affinity > existing.affinity { edges[path] = edge }
            } else {
                edges[path] = edge
            }
        }

        vectorScanPasses += 1
        for node in embeddingCache.values where scope?.contains(node.entry.path) ?? true {
            let entry = node.entry
            vectorCachedScored += 1
            guard entry.path != std.path else { continue }
            let sim = Double(VectorMath.dotProductNormalized(targetVec, entry.vector))
            recordEdge(into: &edgesByPath, path: entry.path, fileName: entry.fileName, ext: entry.ext, sim: sim)
        }

        if !embeddingCacheIsComplete {
            streamUncachedVectorRows(scope: scope) { _, row in
                let sim = Double(
                    row.withBlobBytes(4) { rawBytes in
                        vectorStreamedBlobRowsRead += 1
                        vectorStreamedBlobBytesRead += rawBytes.count
                        return VectorMath.dotProductNormalized(targetVec, rawFloat32Bytes: rawBytes)
                    })
                guard sim + maxSameExtBoost > 0.22 else { return }
                let path = row.text(1) ?? ""
                let fileName = row.text(2) ?? ""
                let ext = row.text(3) ?? ""
                recordEdge(into: &edgesByPath, path: path, fileName: fileName, ext: ext, sim: sim)
            }
        }

        let sortedEdges = edgesByPath.values.sorted {
            if $0.affinity != $1.affinity { return $0.affinity > $1.affinity }
            return $0.targetURL.path < $1.targetURL.path
        }
        var liveEdges: [RelationEdge] = []
        liveEdges.reserveCapacity(min(clampedLimit, sortedEdges.count))
        for edge in sortedEdges {
            let path = edge.targetURL.path
            if !verifiedLivePaths.contains(path) {
                guard fileExistsOnDisk(path) else { continue }
            }
            liveEdges.append(edge)
            if liveEdges.count >= clampedLimit { break }
        }
        return liveEdges
    }

    // MARK: - 空间语义聚类与 Living Folder Brief

    public func indexedInfoMap(for paths: [String]) -> [String: (kind: String, ocr: String?, brief: String?)] {
        guard !paths.isEmpty else { return [:] }
        let uniquePaths = Array(Set(paths))
        var map: [String: (kind: String, ocr: String?, brief: String?)] = [:]
        map.reserveCapacity(uniquePaths.count)
        let chunkSize = 500
        for start in stride(from: 0, to: uniquePaths.count, by: chunkSize) {
            let chunk = uniquePaths[start..<min(uniquePaths.count, start + chunkSize)]
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let bindings = chunk.map { SQLiteDatabase.BindValue.text($0) }
            let rows =
                (try? db.query(
                    "SELECT path, kind, ocr_text, summary_brief FROM indexed_files WHERE path IN (\(placeholders));",
                    bindings: bindings
                ) { row in
                    (path: row.text(0) ?? "", kind: row.text(1) ?? "", ocr: row.text(2), brief: row.text(3))
                }) ?? []
            for r in rows where !r.path.isEmpty {
                map[r.path] = (r.kind, r.ocr, r.brief)
            }
        }
        return map
    }

    public func indexedDocumentCount() -> Int {
        let rows = (try? db.query("SELECT COUNT(*) FROM indexed_files;") { $0.int(0) }) ?? []
        return Int(rows.first ?? 0)
    }

    public func clearAll() throws {
        try db.inTransaction {
            try db.execute("DELETE FROM files_fts;")
            try db.execute("DELETE FROM indexed_files;")
        }
        clearGeneration &+= 1
        hasHydratedEmbeddings = false
        embeddingCacheIsComplete = false
        clearEmbeddingCache()
        clearVisualPrintCache()
    }

    public func clusterFiles(fileURLs: [URL]) -> [SemanticCluster] {
        let info = indexedInfoMap(for: fileURLs.map { $0.standardizedFileURL.path })
        struct Bucket {
            let id: String
            let title: String
            let subtitle: String
            let symbol: String
            let folderName: String
            var urls: [URL] = []
            var bytes: Int64 = 0
        }

        var buckets: [String: Bucket] = [
            "finance": Bucket(
                id: "finance", title: "发票、报价与合同凭证", subtitle: "识别到报销/发票/合同关键词", symbol: "doc.text.magnifyingglass", folderName: "Finance & Contracts"),
            "screenshots": Bucket(id: "screenshots", title: "屏幕截图与界面记录", subtitle: "截图文件及含 OCR 界面文本", symbol: "macwindow", folderName: "Screenshots"),
            "design": Bucket(id: "design", title: "图片与视觉设计稿", subtitle: "位图、海报与视觉素材", symbol: "photo.on.rectangle.angled", folderName: "Design & Images"),
            "code": Bucket(
                id: "code", title: "源码与工程配置", subtitle: "Swift / Web / JSON / 脚本文件", symbol: "chevron.left.forwardslash.chevron.right",
                folderName: "Source & Configs"),
            "docs": Bucket(id: "docs", title: "文档、PDF 与笔记", subtitle: "文档、Markdown 与阅读资料", symbol: "book.closed", folderName: "Documents"),
            "archives": Bucket(id: "archives", title: "压缩包与安装包", subtitle: "ZIP / DMG / PKG / TAR 归档", symbol: "archivebox", folderName: "Archives"),
            "media": Bucket(id: "media", title: "音视频媒体", subtitle: "音频与视频录制", symbol: "film", folderName: "Media"),
            "folders": Bucket(id: "folders", title: "子文件夹", subtitle: "当前目录下级目录", symbol: "folder", folderName: "Subfolders"),
            "other": Bucket(id: "other", title: "其他未分类项目", subtitle: "通用文件", symbol: "doc", folderName: "Misc"),
        ]

        let financeKeywords = ["invoice", "receipt", "bill", "contract", "quote", "发票", "收据", "报销", "合同", "报价"]
        let screenshotKeywords = ["screenshot", "screen shot", "截屏", "截图", "cleanshot"]

        for url in fileURLs {
            let std = url.standardizedFileURL
            let vals = try? std.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            let isDir = vals?.isDirectory ?? false
            let size = Int64(vals?.fileSize ?? 0)
            let nameLower = std.lastPathComponent.lowercased()
            let cached = info[std.path]
            let ocrLower = (cached?.ocr ?? "").lowercased()
            let kind = cached?.kind ?? ContentExtractor.classifyKind(for: std, isDirectory: isDir)

            let key: String
            if isDir {
                key = "folders"
            } else if financeKeywords.contains(where: { nameLower.contains($0) || ocrLower.contains($0) }) {
                key = "finance"
            } else if kind == "image" && screenshotKeywords.contains(where: { nameLower.contains($0) }) {
                key = "screenshots"
            } else {
                switch kind {
                case "image": key = "design"
                case "code": key = "code"
                case "pdf", "doc": key = "docs"
                case "archive": key = "archives"
                case "audio", "video": key = "media"
                default: key = "other"
                }
            }
            buckets[key]?.urls.append(std)
            buckets[key]?.bytes += size
        }

        let order = ["finance", "screenshots", "design", "docs", "code", "archives", "media", "folders", "other"]
        return order.compactMap { k in
            guard let b = buckets[k], !b.urls.isEmpty else { return nil }
            return SemanticCluster(
                id: b.id,
                title: b.title,
                subtitle: b.subtitle,
                symbolName: b.symbol,
                suggestedFolderName: b.folderName,
                urls: b.urls,
                totalBytes: b.bytes
            )
        }
    }

    public func computeFolderBrief(for directory: URL, fileURLs: [URL]) -> FolderBrief {
        let weekAgo = Date().addingTimeInterval(-7 * 86400)
        var recentCount = 0
        var catCounts: [String: Int] = [:]

        let fm = FileManager.default
        let stdDir = directory.standardizedFileURL.path
        // Phase 1: 仅读取轻量元数据并校验磁盘存活，达到 41 张时提前终止，避免超限目录读取任何 print_blob
        let imageMetaRows =
            (try? db.query(
                """
                SELECT f.file_id, f.path
                FROM visual_prints vp
                JOIN indexed_files f ON f.file_id = vp.file_id
                WHERE f.parent_path = ?;
                """,
                bindings: [.text(stdDir)]
            ) { row in (fileID: row.int(0), path: row.text(1) ?? "") }) ?? []

        var liveImageIDs: [Int64] = []
        liveImageIDs.reserveCapacity(min(41, imageMetaRows.count))
        for item in imageMetaRows {
            if !item.path.isEmpty && fm.fileExists(atPath: item.path) {
                liveImageIDs.append(item.fileID)
                if liveImageIDs.count > 40 {
                    break
                }
            }
        }

        for u in fileURLs {
            let vals = try? u.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            let isDir = vals?.isDirectory ?? false
            if let m = vals?.contentModificationDate, m >= weekAgo {
                recentCount += 1
            }
            let kind = ContentExtractor.classifyKind(for: u, isDirectory: isDir)
            let label: String
            switch kind {
            case "folder": label = "文件夹"
            case "image": label = "图片"
            case "pdf": label = "PDF"
            case "doc": label = "文档"
            case "code": label = "代码"
            case "archive": label = "压缩包"
            case "audio", "video": label = "音视频"
            default: label = "其他"
            }
            catCounts[label, default: 0] += 1
        }

        // Phase 2: 仅当目录内活图数在 2...40 之间时，复用 LRU 缓存并仅对未命中 file_id 拉取 print_blob
        var approxDupPairs = 0
        if liveImageIDs.count >= 2 && liveImageIDs.count <= 40 {
            var observations: [VNFeaturePrintObservation] = []
            observations.reserveCapacity(liveImageIDs.count)
            var missedIDs: [Int64] = []
            missedIDs.reserveCapacity(liveImageIDs.count)

            for fileID in liveImageIDs {
                if let cached = cachedVisualPrint(for: fileID, promote: true) {
                    observations.append(cached)
                } else {
                    missedIDs.append(fileID)
                }
            }

            if !missedIDs.isEmpty {
                let placeholders = Array(repeating: "?", count: missedIDs.count).joined(separator: ", ")
                let bindings = missedIDs.map { SQLiteDatabase.BindValue.int($0) }
                let blobRows =
                    (try? db.query(
                        "SELECT file_id, print_blob FROM visual_prints WHERE file_id IN (\(placeholders));",
                        bindings: bindings
                    ) { row in
                        (fileID: row.int(0), blob: row.blob(1) ?? Data())
                    }) ?? []
                visualBlobRowsRead += blobRows.count
                for row in blobRows {
                    if let obs = unarchiveAndCacheVisualPrint(fileID: row.fileID, blob: row.blob) {
                        observations.append(obs)
                    }
                }
            }

            if observations.count >= 2 {
                for i in 0..<(observations.count - 1) {
                    for j in (i + 1)..<observations.count {
                        if let d = ContentExtractor.visualDistance(observations[i], observations[j]),
                            d < 0.25
                        {
                            approxDupPairs += 1
                        }
                    }
                }
            }
        }

        let categoryOrder = ["文件夹", "文档", "代码", "图片", "音视频", "压缩包", "其他"]
        let sortedCats =
            catCounts
            .map { (label: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                let li = categoryOrder.firstIndex(of: lhs.label) ?? categoryOrder.count
                let ri = categoryOrder.firstIndex(of: rhs.label) ?? categoryOrder.count
                if li != ri { return li < ri }
                return lhs.label < rhs.label
            }
        var topParts = sortedCats.prefix(3).map { "\($0.count) 个\($0.label)" }
        let shownCount = sortedCats.prefix(3).reduce(0) { $0 + $1.count }
        let overflowCount = max(0, fileURLs.count - shownCount)
        if overflowCount > 0 {
            topParts.append("其余 \(overflowCount) 项")
        }
        var text = topParts.isEmpty ? "空目录" : "含 " + topParts.joined(separator: "、")
        if recentCount > 0 {
            text += " · 近 7 天更新 \(recentCount) 项"
        }
        if approxDupPairs > 0 {
            text += " · 发现 \(approxDupPairs) 组疑似相似图片"
        }
        return FolderBrief(
            directoryURL: directory,
            summaryText: text,
            totalCount: fileURLs.count,
            recentCount: recentCount,
            visualDuplicateHintCount: approxDupPairs,
            topCategories: sortedCats
        )
    }

    private func buildSafeFTSQuery(from raw: String) -> String? {
        let tokens = SemanticEmbedder.tokenizeMultilingual(raw).map(\.0)
        var seen = Set<String>()
        var ordered: [String] = []
        for tok in tokens {
            let safe =
                tok
                .replacingOccurrences(of: "\"", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !safe.isEmpty else { continue }
            let isSingleCJK =
                safe.unicodeScalars.count == 1
                && safe.unicodeScalars.allSatisfy {
                    (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value)
                }
            guard safe.count >= 2 || isSingleCJK else { continue }
            if seen.insert(safe).inserted {
                ordered.append(safe)
                if ordered.count >= 8 { break }
            }
        }
        guard !ordered.isEmpty else { return nil }
        return ordered.map { "\"\($0)\"*" }.joined(separator: " OR ")
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool {
        switch self {
        case .none: return true
        case .some(let s): return s.isEmpty
        }
    }
}
