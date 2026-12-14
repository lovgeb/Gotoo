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

    public static let defaultMaxCachedEmbeddings = 16_384

    private let maxCachedEmbeddings: Int
    private var hasHydratedEmbeddings = false
    private var embeddingCacheIsComplete = false
    private var embeddingCache: [Int64: CachedEmbeddingEntry] = [:]
    private var embeddingCacheOrder: [Int64] = []

    private let maxVisualPrintCacheCount = 512
    private var visualPrintCache: [Int64: VNFeaturePrintObservation] = [:]
    private var visualPrintOrder: [Int64] = []

    public init(database: SQLiteDatabase, maxCachedEmbeddings: Int = SemanticIndexStore.defaultMaxCachedEmbeddings) {
        self.db = database
        self.maxCachedEmbeddings = max(1, maxCachedEmbeddings)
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
        var toIndex: [(url: URL, inode: Int64, sizeBytes: Int64, mtime: Double, ctime: Double)] = []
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
                toIndex.append((std, meta.inode, meta.sizeBytes, meta.mtime, meta.ctime))
            } else {
                skipped += 1
            }
        }

        var indexed = 0
        // 在 actor 外部执行高耗时的 PDF / Vision OCR 抽取，避免阻塞并发检索与简介查询
        let batchSize = 8
        for start in stride(from: 0, to: toIndex.count, by: batchSize) {
            if Task.isCancelled { break }
            if ProcessInfo.processInfo.thermalState == .critical { break }
            let slice = Array(toIndex[start..<min(toIndex.count, start + batchSize)])
            let payloads = await Task.detached(priority: .utility) {
                slice.map { item in
                    Self.preparePayload(
                        url: item.url,
                        inode: item.inode,
                        sizeBytes: item.sizeBytes,
                        mtime: item.mtime,
                        ctime: item.ctime
                    )
                }
            }.value

            try? db.inTransaction {
                for payload in payloads {
                    if persistPayload(payload) {
                        indexed += 1
                    }
                }
            }
            if ProcessInfo.processInfo.thermalState == .serious {
                try? await Task.sleep(nanoseconds: 20_000_000)
            } else {
                await Task.yield()
            }
        }

        pruneMissingFiles(in: directory, recursive: recursive)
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
        var toIndex: [(url: URL, inode: Int64, sizeBytes: Int64, mtime: Double, ctime: Double)] = []
        toIndex.reserveCapacity(eligibleURLs.count)
        var skipped = 0

        for std in eligibleURLs {
            if Task.isCancelled {
                return IndexStats(scanned: uniqueURLs.count, indexed: 0, skippedUnchanged: skipped)
            }
            if let meta = fileMetaIfNeedsIndex(url: std, preloaded: preloadedMeta[std.path], queryIfMissing: false) {
                toIndex.append((std, meta.inode, meta.sizeBytes, meta.mtime, meta.ctime))
            } else {
                skipped += 1
            }
        }

        guard !toIndex.isEmpty, !Task.isCancelled else {
            return IndexStats(scanned: uniqueURLs.count, indexed: 0, skippedUnchanged: skipped)
        }

        let pending = toIndex
        let payloads = await Task.detached(priority: .userInitiated) {
            pending.map { item in
                Self.preparePayload(
                    url: item.url,
                    inode: item.inode,
                    sizeBytes: item.sizeBytes,
                    mtime: item.mtime,
                    ctime: item.ctime
                )
            }
        }.value

        guard !Task.isCancelled, !payloads.isEmpty else {
            return IndexStats(scanned: uniqueURLs.count, indexed: 0, skippedUnchanged: skipped)
        }

        var indexed = 0
        try? db.inTransaction {
            for payload in payloads {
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
            let stdDir = directory.standardizedFileURL.path
            if recursive {
                let prefix = stdDir.hasSuffix("/") ? stdDir : stdDir + "/"
                let escaped = escapeLike(prefix) + "%"
                rows = (try? db.query(
                    "SELECT file_id, path FROM indexed_files WHERE path = ? OR path LIKE ? ESCAPE '\\';",
                    bindings: [.text(stdDir), .text(escaped)],
                    mapRow: { ($0.int(0), $0.text(1) ?? "") }
                )) ?? []
            } else {
                rows = (try? db.query(
                    "SELECT file_id, path FROM indexed_files WHERE parent_path = ?;",
                    bindings: [.text(stdDir)],
                    mapRow: { ($0.int(0), $0.text(1) ?? "") }
                )) ?? []
            }
        } else {
            rows = (try? db.query(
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
            let removedSet = Set(missingIDs)
            for id in missingIDs {
                embeddingCache.removeValue(forKey: id)
                invalidateVisualPrint(for: id)
            }
            if !removedSet.isEmpty {
                embeddingCacheOrder.removeAll { removedSet.contains($0) }
            }
        } catch {}
    }

    private func collectCandidateURLs(in directory: URL, recursive: Bool, maxFiles: Int) -> [URL] {
        let fm = FileManager.default
        if !recursive {
            let items = (try? fm.contentsOfDirectory(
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
        let stdDir = directory.standardizedFileURL.path
        let rows: [(String, ExistingFileMeta)]
        if recursive {
            let prefix = stdDir.hasSuffix("/") ? stdDir : stdDir + "/"
            let escaped = escapeLike(prefix) + "%"
            rows = (try? db.query(
                "SELECT path, inode, size_bytes, modified_at, ctime FROM indexed_files WHERE path = ? OR path LIKE ? ESCAPE '\\';",
                bindings: [.text(stdDir), .text(escaped)],
                mapRow: {
                    (
                        $0.text(0) ?? "",
                        ExistingFileMeta(inode: $0.int(1), sizeBytes: $0.int(2), mtime: $0.double(3), ctime: $0.double(4))
                    )
                }
            )) ?? []
        } else {
            rows = (try? db.query(
                "SELECT path, inode, size_bytes, modified_at, ctime FROM indexed_files WHERE parent_path = ?;",
                bindings: [.text(stdDir)],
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
            let rows = (try? db.query(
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
           abs(existing.ctime - ctime) < 0.01 {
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
            String(extracted.text.prefix(2400))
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
                            .text(payload.briefText), .double(now), .int(oldRow)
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
                            .text(payload.briefText), .double(now)
                        ]
                    )
                }

                try db.execute(
                    "INSERT INTO files_fts (rowid, file_name, path_tokens, extracted_text, finder_comment) VALUES (?, ?, ?, ?, ?);",
                    bindings: [
                        .int(targetFileID), .text(fileName), .text(payload.pathTokens),
                        .text(payload.ftsText),
                        .text([extracted.finderComment, extracted.tagNames.joined(separator: " ")].joined(separator: " "))
                    ]
                )

                try db.execute(
                    """
                    INSERT OR REPLACE INTO file_embeddings (file_id, chunk_index, model_id, dim, vector_blob)
                    VALUES (?, 0, ?, ?, ?);
                    """,
                    bindings: [
                        .int(targetFileID), .text(SemanticEmbedder.modelID),
                        .int(Int64(SemanticEmbedder.dimension)), .blob(payload.vecData)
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
                            .int(Int64(extracted.pixelHeight)), .blob(printData)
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
                if embeddingCache[persistedFileID] != nil {
                    embeddingCacheOrder.removeAll { $0 == persistedFileID }
                }
                embeddingCache[persistedFileID] = entry
                embeddingCacheOrder.append(persistedFileID)
                while embeddingCache.count > maxCachedEmbeddings, !embeddingCacheOrder.isEmpty {
                    let oldest = embeddingCacheOrder.removeFirst()
                    embeddingCache.removeValue(forKey: oldest)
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
        let totalCount = Int((try? db.query(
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
            FROM file_embeddings e
            JOIN indexed_files f ON f.file_id = e.file_id
            WHERE e.model_id = ?
            ORDER BY f.modified_at DESC
            LIMIT ?;
            """
            bindings = [.text(SemanticEmbedder.modelID), .int(Int64(maxCachedEmbeddings))]
        }
        let rows = (try? db.query(sql, bindings: bindings) { row in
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

        var next: [Int64: CachedEmbeddingEntry] = [:]
        var order: [Int64] = []
        next.reserveCapacity(rows.count)
        order.reserveCapacity(rows.count)
        for entry in rows.reversed() {
            if next[entry.fileID] == nil {
                order.append(entry.fileID)
            }
            next[entry.fileID] = entry
        }
        embeddingCache = next
        embeddingCacheOrder = order
        embeddingCacheIsComplete = isComplete
        hasHydratedEmbeddings = true
    }

    private func candidateEmbeddings(scopeStdPath: String?, scopePrefix: String?) -> [CachedEmbeddingEntry] {
        ensureEmbeddingsHydrated()
        if embeddingCacheIsComplete {
            guard let scopeStdPath, let scopePrefix else {
                return Array(embeddingCache.values)
            }
            return embeddingCache.values.filter { $0.path == scopeStdPath || $0.path.hasPrefix(scopePrefix) }
        }
        let sql: String
        let bindings: [SQLiteDatabase.BindValue]
        if let scopeStdPath, let scopePrefix {
            sql = """
            SELECT f.file_id, f.path, f.file_name, f.ext, f.kind, f.ocr_text, f.summary_brief, e.vector_blob
            FROM file_embeddings e
            JOIN indexed_files f ON f.file_id = e.file_id
            WHERE e.model_id = ? AND (f.path = ? OR f.path LIKE ? ESCAPE '\\');
            """
            bindings = [.text(SemanticEmbedder.modelID), .text(scopeStdPath), .text(escapeLike(scopePrefix) + "%")]
        } else {
            sql = """
            SELECT f.file_id, f.path, f.file_name, f.ext, f.kind, f.ocr_text, f.summary_brief, e.vector_blob
            FROM file_embeddings e
            JOIN indexed_files f ON f.file_id = e.file_id
            WHERE e.model_id = ?;
            """
            bindings = [.text(SemanticEmbedder.modelID)]
        }
        return (try? db.query(sql, bindings: bindings) { row in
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
    }

    public var cachedEmbeddingCount: Int {
        embeddingCache.count
    }

    private func cachedOrUnarchiveVisualPrint(fileID: Int64, blob: Data) -> VNFeaturePrintObservation? {
        if let cached = visualPrintCache[fileID] {
            return cached
        }
        guard let obs = ContentExtractor.unarchiveFeaturePrint(blob) else { return nil }
        if visualPrintCache.count >= maxVisualPrintCacheCount {
            while visualPrintCache.count >= maxVisualPrintCacheCount, !visualPrintOrder.isEmpty {
                let oldest = visualPrintOrder.removeFirst()
                visualPrintCache.removeValue(forKey: oldest)
            }
        }
        visualPrintCache[fileID] = obs
        visualPrintOrder.append(fileID)
        return obs
    }

    private func invalidateVisualPrint(for fileID: Int64) {
        if visualPrintCache.removeValue(forKey: fileID) != nil {
            visualPrintOrder.removeAll { $0 == fileID }
        }
    }

    private func escapeLike(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    // MARK: - 混合语义检索（FTS5 BM25 + Accelerate 向量 RRF 融合）

    public func search(query: String, scopeDirectory: URL? = nil, limit: Int = 30) -> [SearchHit] {
        let clampedLimit = max(1, min(200, limit))
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let scopeStdPath = scopeDirectory?.standardizedFileURL.path
        let scopePrefix: String? = scopeStdPath.map { p in p.hasSuffix("/") ? p : p + "/" }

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
            guard let scopePrefix, let scopeStdPath else { return true }
            return path == scopeStdPath || path.hasPrefix(scopePrefix)
        }

        // 1. SQLite FTS5 BM25 召回（若限定目录，在 SQL 层先过滤范围再 LIMIT）
        if let ftsQuery = buildSafeFTSQuery(from: trimmed) {
            let sql: String
            let bindings: [SQLiteDatabase.BindValue]
            if let scopeStdPath, let scopePrefix {
                sql = """
                SELECT f.file_id, f.path, f.file_name, f.kind, f.ocr_text, f.summary_brief, bm25(files_fts) AS rank_score
                FROM files_fts
                JOIN indexed_files f ON f.file_id = files_fts.rowid
                WHERE files_fts MATCH ? AND (f.path = ? OR f.path LIKE ? ESCAPE '\\')
                ORDER BY rank_score ASC
                LIMIT 200;
                """
                bindings = [.text(ftsQuery), .text(scopeStdPath), .text(escapeLike(scopePrefix) + "%")]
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
            let rows = (try? db.query(sql, bindings: bindings) { row in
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

        // 2. 向量余弦相似度召回（有界内存向量缓存 + 超限 SQLite 无损回退 + vDSP 归一化点积加速）
        let qVec = SemanticEmbedder.embed(text: trimmed)

        let fm = FileManager.default
        var vecScored: [(id: Int64, sim: Float, row: CachedEmbeddingEntry)] = []
        for entry in candidateEmbeddings(scopeStdPath: scopeStdPath, scopePrefix: scopePrefix) {
            let sim = VectorMath.dotProductNormalized(qVec, entry.vector)
            let nameHit = entry.fileName.localizedCaseInsensitiveContains(trimmed)
            if sim > 0.14 || nameHit {
                vecScored.append((entry.fileID, sim, entry))
            }
        }
        vecScored.sort {
            if $0.sim != $1.sim { return $0.sim > $1.sim }
            return $0.id < $1.id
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
        for item in vecScored {
            guard fileExistsCached(item.row.path) else { continue }
            vecRankMap[item.id] = liveVecCount
            if var existing = map[item.id] {
                existing.vecSim = item.sim
                map[item.id] = existing
            } else {
                map[item.id] = Candidate(
                    fileID: item.id, path: item.row.path, fileName: item.row.fileName,
                    kind: item.row.kind, ocrText: item.row.ocrText, summaryBrief: item.row.summaryBrief,
                    ftsRank: nil, vecSim: item.sim
                )
            }
            liveVecCount += 1
            if liveVecCount >= max(80, clampedLimit * 2) { break }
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
            hits.append(SearchHit(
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

    public func findSimilarImages(to targetURL: URL, limit: Int = 20, maxDistance: Float = 0.72) -> [SearchHit] {
        let clampedLimit = max(1, min(200, limit))
        let std = targetURL.standardizedFileURL
        let targetRow = try? db.query(
            """
            SELECT f.file_id, vp.print_blob
            FROM visual_prints vp
            JOIN indexed_files f ON f.file_id = vp.file_id
            WHERE f.path = ?;
            """,
            bindings: [.text(std.path)],
            mapRow: { (id: $0.int(0), blob: $0.blob(1) ?? Data()) }
        ).first

        let refObs: VNFeaturePrintObservation?
        if let targetRow {
            refObs = cachedOrUnarchiveVisualPrint(fileID: targetRow.id, blob: targetRow.blob)
        } else {
            guard ContentExtractor.classifyKind(for: std) == "image",
                  let extracted = ContentExtractor.extractVisualFeaturePrintOnly(url: std) else {
                return []
            }
            refObs = ContentExtractor.unarchiveFeaturePrint(extracted.printData)
        }
        guard let refObs else { return [] }

        let allPrints = (try? db.query(
            """
            SELECT f.file_id, f.path, f.file_name, vp.pixel_width, vp.pixel_height, vp.print_blob
            FROM visual_prints vp
            JOIN indexed_files f ON f.file_id = vp.file_id
            WHERE f.path != ?;
            """,
            bindings: [.text(std.path)]
        ) { row in
            (
                fileID: row.int(0),
                path: row.text(1) ?? "",
                name: row.text(2) ?? "",
                w: Int(row.int(3)),
                h: Int(row.int(4)),
                blob: row.blob(5) ?? Data()
            )
        }) ?? []

        let fm = FileManager.default
        var hits: [SearchHit] = []
        for item in allPrints where fm.fileExists(atPath: item.path) {
            guard let itemObs = cachedOrUnarchiveVisualPrint(fileID: item.fileID, blob: item.blob),
                  let dist = ContentExtractor.visualDistance(refObs, itemObs) else { continue }
            guard dist <= maxDistance else { continue }
            let sim = max(0.0, 1.0 - Double(dist) / 1.5)
            hits.append(SearchHit(
                url: URL(fileURLWithPath: item.path),
                fileName: item.name,
                kind: "image",
                score: sim,
                matchReason: "视觉相似 \(Int((sim * 100).rounded()))%",
                snippet: "\(item.w)×\(item.h)"
            ))
        }
        hits.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.url.path < $1.url.path
        }
        return Array(hits.prefix(clampedLimit))
    }

    public func findRelatedFiles(to targetURL: URL, inDirectory directory: URL? = nil, limit: Int = 10) -> [RelationEdge] {
        let clampedLimit = max(1, min(100, limit))
        let std = targetURL.standardizedFileURL
        var edgesByPath: [String: RelationEdge] = [:]

        // 1. 仅对图片执行视觉近邻检索（避免对代码/PDF 误跑图片指纹）
        if ContentExtractor.classifyKind(for: std) == "image" {
            let scopePrefix = directory.map {
                let p = $0.standardizedFileURL.path
                return p.hasSuffix("/") ? p : p + "/"
            }
            for vis in findSimilarImages(to: std, limit: 6, maxDistance: 0.65) {
                if let scopePrefix, let directory {
                    let p = vis.url.standardizedFileURL.path
                    if p != directory.standardizedFileURL.path && !p.hasPrefix(scopePrefix) { continue }
                }
                edgesByPath[vis.url.path] = RelationEdge(
                    targetURL: vis.url, targetName: vis.fileName,
                    affinity: vis.score, relationLabel: vis.matchReason
                )
            }
        }

        // 2. 语义近邻
        let scopeStdPath = directory?.standardizedFileURL.path
        let scopePrefix = scopeStdPath.map { p in p.hasSuffix("/") ? p : p + "/" }
        let candidates = candidateEmbeddings(scopeStdPath: scopeStdPath, scopePrefix: scopePrefix)

        let targetVec: [Float]
        if let cachedTarget = embeddingCache.values.first(where: { $0.path == std.path })
            ?? candidates.first(where: { $0.path == std.path }) {
            targetVec = cachedTarget.vector
        } else if let dbBlob = (try? db.query(
            """
            SELECT e.vector_blob FROM file_embeddings e
            JOIN indexed_files f ON f.file_id = e.file_id
            WHERE e.model_id = ? AND f.path = ? LIMIT 1;
            """,
            bindings: [.text(SemanticEmbedder.modelID), .text(std.path)],
            mapRow: { $0.blob(0) ?? Data() }
        ))?.first, !dbBlob.isEmpty {
            targetVec = VectorMath.decodeFloat32(dbBlob)
        } else {
            let ex = ContentExtractor.extract(url: std, includeVision: false)
            targetVec = SemanticEmbedder.embed(text: std.lastPathComponent + "\n" + String(ex.text.prefix(1500)))
        }

        let fm = FileManager.default
        let targetExt = std.pathExtension.lowercased()
        for entry in candidates where entry.path != std.path {
            guard fm.fileExists(atPath: entry.path) else { continue }
            let sim = Double(VectorMath.dotProductNormalized(targetVec, entry.vector))
            let sameExtBoost = (!targetExt.isEmpty && entry.ext == targetExt) ? 0.08 : 0.0
            let affinity = min(0.99, sim + sameExtBoost)
            if affinity > 0.22 {
                let edge = RelationEdge(
                    targetURL: URL(fileURLWithPath: entry.path),
                    targetName: entry.fileName,
                    affinity: affinity,
                    relationLabel: sim > 0.45 ? "高语义关联" : "同主题 / 同类型"
                )
                if let existing = edgesByPath[entry.path] {
                    if edge.affinity > existing.affinity { edgesByPath[entry.path] = edge }
                } else {
                    edgesByPath[entry.path] = edge
                }
            }
        }

        return edgesByPath.values.sorted {
            if $0.affinity != $1.affinity { return $0.affinity > $1.affinity }
            return $0.targetURL.path < $1.targetURL.path
        }.prefix(clampedLimit).map { $0 }
    }

    // MARK: - 空间语义聚类与 Living Folder Brief

    public func indexedInfoMap(for paths: [String]) -> [String: (kind: String, ocr: String?, brief: String?)] {
        guard !paths.isEmpty else { return [:] }
        var map: [String: (String, String?, String?)] = [:]
        // 查询单个父目录更快；若路径混合则按需逐批查
        let parents = Set(paths.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path })
        for parent in parents {
            let rows = (try? db.query(
                "SELECT path, kind, ocr_text, summary_brief FROM indexed_files WHERE parent_path = ?;",
                bindings: [.text(parent)]
            ) { row in
                (path: row.text(0) ?? "", kind: row.text(1) ?? "", ocr: row.text(2), brief: row.text(3))
            }) ?? []
            for r in rows {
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
        hasHydratedEmbeddings = false
        embeddingCacheIsComplete = false
        embeddingCache.removeAll()
        embeddingCacheOrder.removeAll()
        visualPrintCache.removeAll()
        visualPrintOrder.removeAll()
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
            "finance": Bucket(id: "finance", title: "发票、报价与合同凭证", subtitle: "识别到报销/发票/合同关键词", symbol: "doc.text.magnifyingglass", folderName: "Finance & Contracts"),
            "screenshots": Bucket(id: "screenshots", title: "屏幕截图与界面记录", subtitle: "截图文件及含 OCR 界面文本", symbol: "macwindow", folderName: "Screenshots"),
            "design": Bucket(id: "design", title: "图片与视觉设计稿", subtitle: "位图、海报与视觉素材", symbol: "photo.on.rectangle.angled", folderName: "Design & Images"),
            "code": Bucket(id: "code", title: "源码与工程配置", subtitle: "Swift / Web / JSON / 脚本文件", symbol: "chevron.left.forwardslash.chevron.right", folderName: "Source & Configs"),
            "docs": Bucket(id: "docs", title: "文档、PDF 与笔记", subtitle: "文档、Markdown 与阅读资料", symbol: "book.closed", folderName: "Documents"),
            "archives": Bucket(id: "archives", title: "压缩包与安装包", subtitle: "ZIP / DMG / PKG / TAR 归档", symbol: "archivebox", folderName: "Archives"),
            "media": Bucket(id: "media", title: "音视频媒体", subtitle: "音频与视频录制", symbol: "film", folderName: "Media"),
            "folders": Bucket(id: "folders", title: "子文件夹", subtitle: "当前目录下级目录", symbol: "folder", folderName: "Subfolders"),
            "other": Bucket(id: "other", title: "其他未分类项目", subtitle: "通用文件", symbol: "doc", folderName: "Misc")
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
        var imagePrints: [(fileID: Int64, url: URL, blob: Data)] = []

        let fm = FileManager.default
        let stdDir = directory.standardizedFileURL.path
        let cachedPrints = (try? db.query(
            """
            SELECT f.file_id, f.path, vp.print_blob
            FROM visual_prints vp
            JOIN indexed_files f ON f.file_id = vp.file_id
            WHERE f.parent_path = ?;
            """,
            bindings: [.text(stdDir)]
        ) { row in (fileID: row.int(0), path: row.text(1) ?? "", blob: row.blob(2) ?? Data()) }) ?? []
        for item in cachedPrints where fm.fileExists(atPath: item.path) {
            imagePrints.append((item.fileID, URL(fileURLWithPath: item.path), item.blob))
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

        var approxDupPairs = 0
        if imagePrints.count >= 2 && imagePrints.count <= 40 {
            let observations = imagePrints.compactMap { cachedOrUnarchiveVisualPrint(fileID: $0.fileID, blob: $0.blob) }
            if observations.count >= 2 {
                for i in 0..<(observations.count - 1) {
                    for j in (i + 1)..<observations.count {
                        if let d = ContentExtractor.visualDistance(observations[i], observations[j]),
                           d < 0.25 {
                            approxDupPairs += 1
                        }
                    }
                }
            }
        }

        let categoryOrder = ["文件夹", "文档", "代码", "图片", "音视频", "压缩包", "其他"]
        let sortedCats = catCounts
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
            let safe = tok
                .replacingOccurrences(of: "\"", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !safe.isEmpty else { continue }
            let isSingleCJK = safe.unicodeScalars.count == 1 && safe.unicodeScalars.allSatisfy {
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
