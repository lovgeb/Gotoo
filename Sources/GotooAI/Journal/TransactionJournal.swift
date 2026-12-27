import Darwin
import Foundation

/// 持久化事务时间轴与一键时间旅行回滚引擎（基于 SQLiteDatabase）。
public final class TransactionJournal: @unchecked Sendable {

    public struct JournalError: Error, LocalizedError, Sendable {
        public let message: String
        public var errorDescription: String? { message }
    }

    private let db: SQLiteDatabase
    private let rollbackLock = NSLock()
    private let trashItemHandler: @Sendable (URL) throws -> Void

    public init(
        database: SQLiteDatabase,
        trashItemHandler: @escaping @Sendable (URL) throws -> Void = { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    ) {
        self.db = database
        self.trashItemHandler = trashItemHandler
    }

    @discardableResult
    public func recordTransaction(
        id: UUID = UUID(),
        origin: String,
        title: String,
        ops: [TransactionOpRecord]
    ) throws -> TransactionRecord {
        let now = Date()
        let record = TransactionRecord(
            id: id,
            origin: origin,
            title: title,
            createdAt: now,
            status: .committed,
            operations: ops
        )

        try db.inTransaction {
            try db.execute(
                "INSERT INTO transactions (tx_id, origin, title, created_at, status) VALUES (?, ?, ?, ?, ?);",
                bindings: [
                    .text(id.uuidString),
                    .text(origin),
                    .text(title),
                    .double(now.timeIntervalSince1970),
                    .text(TransactionStatus.committed.rawValue),
                ]
            )
            for (idx, op) in ops.enumerated() {
                try db.execute(
                    """
                    INSERT INTO transaction_ops
                    (tx_id, seq, op_kind, src_path, dst_path, trashed_path, prev_metadata)
                    VALUES (?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(id.uuidString),
                        .int(Int64(idx)),
                        .text(op.kind.rawValue),
                        op.srcPath.map(SQLiteDatabase.BindValue.text) ?? .null,
                        op.dstPath.map(SQLiteDatabase.BindValue.text) ?? .null,
                        op.trashedPath.map(SQLiteDatabase.BindValue.text) ?? .null,
                        op.prevMetadataJSON.map(SQLiteDatabase.BindValue.text) ?? .null,
                    ]
                )
            }
        }
        return record
    }

    public func listTransactions(limit: Int = 60) throws -> [TransactionRecord] {
        let headers = try db.query(
            """
            SELECT tx_id, origin, title, created_at, status
            FROM transactions
            ORDER BY created_at DESC
            LIMIT ?;
            """,
            bindings: [.int(Int64(max(1, limit)))]
        ) { row -> TransactionRecord in
            let idStr = row.text(0) ?? UUID().uuidString
            let txID = UUID(uuidString: idStr) ?? UUID()
            let origin = row.text(1) ?? "manual"
            let title = row.text(2) ?? "未命名操作"
            let created = Date(timeIntervalSince1970: row.double(3))
            let statusRaw = row.text(4) ?? TransactionStatus.committed.rawValue
            let status = TransactionStatus(rawValue: statusRaw) ?? .committed
            return TransactionRecord(id: txID, origin: origin, title: title, createdAt: created, status: status)
        }

        guard !headers.isEmpty else { return [] }

        var opsByTxID: [UUID: [TransactionOpRecord]] = [:]
        opsByTxID.reserveCapacity(headers.count)

        let chunkSize = 500
        var startIndex = 0
        while startIndex < headers.count {
            let endIndex = min(startIndex + chunkSize, headers.count)
            let slice = headers[startIndex..<endIndex]
            let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ", ")
            let bindings = slice.map { SQLiteDatabase.BindValue.text($0.id.uuidString) }
            let rows = try db.query(
                """
                SELECT op_id, tx_id, seq, op_kind, src_path, dst_path, trashed_path, prev_metadata, rolled_back
                FROM transaction_ops
                WHERE tx_id IN (\(placeholders))
                ORDER BY tx_id ASC, seq ASC;
                """,
                bindings: bindings
            ) { row -> TransactionOpRecord? in
                guard let rawTxID = row.text(1), let txID = UUID(uuidString: rawTxID) else {
                    return nil
                }
                return TransactionOpRecord(
                    id: row.int(0),
                    txID: txID,
                    seq: Int(row.int(2)),
                    kind: AIFileOperationKind(rawValue: row.text(3) ?? "") ?? .move,
                    srcPath: row.text(4),
                    dstPath: row.text(5),
                    trashedPath: row.text(6),
                    prevMetadataJSON: row.text(7),
                    rolledBack: row.int(8) != 0
                )
            }
            for op in rows.compactMap({ $0 }) {
                opsByTxID[op.txID, default: []].append(op)
            }
            startIndex = endIndex
        }

        return headers.map { header in
            var copy = header
            copy.operations = opsByTxID[header.id] ?? []
            return copy
        }
    }

    public struct TrashedItemRecord: Sendable, Equatable {
        public let opID: Int64
        public let txID: UUID
        public let srcPath: String
        public let trashedPath: String

        public init(opID: Int64, txID: UUID, srcPath: String, trashedPath: String) {
            self.opID = opID
            self.txID = txID
            self.srcPath = srcPath
            self.trashedPath = trashedPath
        }
    }

    /// 根据废纸篓路径查询最近一条未回滚的移入废纸篓记录，映射回原始 `src_path`。
    public func lookupOriginalPath(forTrashedPath trashedPath: String) throws -> TrashedItemRecord? {
        let url = URL(fileURLWithPath: trashedPath)
        var candidates: [String] = []
        for candidate in [
            trashedPath,
            url.standardizedFileURL.path,
            url.resolvingSymlinksInPath().standardizedFileURL.path,
        ] {
            if !candidates.contains(candidate) {
                candidates.append(candidate)
            }
        }

        for candidate in candidates {
            let rows = try db.query(
                """
                SELECT op_id, tx_id, src_path, trashed_path
                FROM transaction_ops
                WHERE trashed_path = ? AND op_kind = ? AND rolled_back = 0 AND src_path IS NOT NULL
                ORDER BY op_id DESC
                LIMIT 1;
                """,
                bindings: [.text(candidate), .text(AIFileOperationKind.moveToTrash.rawValue)]
            ) { row -> TrashedItemRecord? in
                guard let rawTxID = row.text(1),
                    let txID = UUID(uuidString: rawTxID),
                    let srcPath = row.text(2),
                    let recordedTrashed = row.text(3)
                else {
                    return nil
                }
                return TrashedItemRecord(opID: row.int(0), txID: txID, srcPath: srcPath, trashedPath: recordedTrashed)
            }
            if let hit = rows.compactMap({ $0 }).first {
                return hit
            }
        }
        return nil
    }

    /// 将单条事务操作标记为已回滚（例如从废纸篓放回原处后避免重复匹配旧记录）。
    public func markOperationRolledBack(opID: Int64) throws {
        guard opID > 0 else { return }
        try db.execute(
            "UPDATE transaction_ops SET rolled_back = 1 WHERE op_id = ?;",
            bindings: [.int(opID)]
        )
    }

    public func loadOperations(for txID: UUID) throws -> [TransactionOpRecord] {
        try db.query(
            """
            SELECT op_id, tx_id, seq, op_kind, src_path, dst_path, trashed_path, prev_metadata, rolled_back
            FROM transaction_ops
            WHERE tx_id = ?
            ORDER BY seq ASC;
            """,
            bindings: [.text(txID.uuidString)]
        ) { row in
            TransactionOpRecord(
                id: row.int(0),
                txID: txID,
                seq: Int(row.int(2)),
                kind: AIFileOperationKind(rawValue: row.text(3) ?? "") ?? .move,
                srcPath: row.text(4),
                dstPath: row.text(5),
                trashedPath: row.text(6),
                prevMetadataJSON: row.text(7),
                rolledBack: row.int(8) != 0
            )
        }
    }

    /// 逆序完整回滚指定事务批次（支持移动、重命名、新建目录、废纸篓恢复、标签/备注恢复）。
    public func rollback(transactionID: UUID) -> Result<String, JournalError> {
        rollbackLock.lock()
        defer { rollbackLock.unlock() }

        let ops: [TransactionOpRecord]
        let existingStatus: TransactionStatus?
        do {
            ops = try loadOperations(for: transactionID)
            let rows = try db.query(
                "SELECT status FROM transactions WHERE tx_id = ?;",
                bindings: [.text(transactionID.uuidString)]
            ) { row in row.text(0) }
            existingStatus = rows.first.flatMap { $0 }.flatMap(TransactionStatus.init(rawValue:))
        } catch {
            return .failure(JournalError(message: UserFacingErrorCore.map(error, action: "读取事务记录").message))
        }

        guard let existingStatus else {
            return .failure(JournalError(message: "未找到事务记录"))
        }
        guard existingStatus != .rolledBack else {
            return .failure(JournalError(message: "该事务已回滚过"))
        }

        let fm = FileManager.default
        var failures: [String] = []
        var undoneCount = 0

        func markOpRolledBack(_ opID: Int64) {
            guard opID > 0 else { return }
            _ = try? db.execute(
                "UPDATE transaction_ops SET rolled_back = 1 WHERE op_id = ?;",
                bindings: [.int(opID)]
            )
        }

        for op in ops.reversed() {
            if op.rolledBack {
                continue
            }
            switch op.kind {
            case .move, .rename:
                guard let srcPath = op.srcPath, let dstPath = op.dstPath else { continue }
                let srcURL = URL(fileURLWithPath: srcPath)
                let dstURL = URL(fileURLWithPath: dstPath)
                guard itemExistsAtPath(dstURL.path) else {
                    failures.append("目标缺失无法撤回：\(dstURL.lastPathComponent)")
                    continue
                }
                let isSameCaseInsensitive = srcURL.path.lowercased() == dstURL.path.lowercased() && srcURL.path != dstURL.path
                let sameTargetFile = isSamePhysicalFile(srcURL, dstURL)
                if itemExistsAtPath(srcURL.path) && !sameTargetFile {
                    failures.append("原位置已存在同名项：\(srcURL.lastPathComponent)")
                    continue
                }
                do {
                    try fm.createDirectory(at: srcURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if isSameCaseInsensitive {
                        let tmpURL = srcURL.deletingLastPathComponent().appendingPathComponent(".gotoo-rb-\(UUID().uuidString)")
                        try fm.moveItem(at: dstURL, to: tmpURL)
                        try fm.moveItem(at: tmpURL, to: srcURL)
                    } else {
                        try fm.moveItem(at: dstURL, to: srcURL)
                    }
                    markOpRolledBack(op.id)
                    undoneCount += 1
                } catch {
                    let mapped = UserFacingErrorCore.map(error)
                    failures.append("\(dstURL.lastPathComponent)：\(mapped.message)")
                }

            case .moveToTrash:
                guard let srcPath = op.srcPath else { continue }
                guard let trashedPath = op.trashedPath, itemExistsAtPath(trashedPath) else {
                    failures.append("无法在废纸篓找到可恢复文件：\(URL(fileURLWithPath: srcPath).lastPathComponent)")
                    continue
                }
                let srcURL = URL(fileURLWithPath: srcPath)
                let trashedURL = URL(fileURLWithPath: trashedPath)
                let srcExists = itemExistsAtPath(srcURL.path)
                if srcExists && op.prevMetadataJSON != "replaced_by_overwrite" {
                    failures.append("原位置已存在同名项：\(srcURL.lastPathComponent)")
                    continue
                }
                do {
                    if srcExists && op.prevMetadataJSON == "replaced_by_overwrite" {
                        try trashItemHandler(srcURL)
                    } else {
                        try fm.createDirectory(at: srcURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    }
                    try fm.moveItem(at: trashedURL, to: srcURL)
                    markOpRolledBack(op.id)
                    undoneCount += 1
                } catch {
                    let mapped = UserFacingErrorCore.map(error)
                    failures.append("\(srcURL.lastPathComponent)：\(mapped.message)")
                }

            case .createDirectory:
                guard let dstPath = op.dstPath else { continue }
                let dirURL = URL(fileURLWithPath: dstPath)
                if fm.fileExists(atPath: dirURL.path) {
                    do {
                        let contents = try fm.contentsOfDirectory(atPath: dirURL.path)
                        let nonDSStore = contents.filter { $0 != ".DS_Store" }
                        if nonDSStore.isEmpty {
                            if contents.contains(".DS_Store") {
                                try? fm.removeItem(at: dirURL.appendingPathComponent(".DS_Store"))
                            }
                            try fm.removeItem(at: dirURL)
                            markOpRolledBack(op.id)
                            undoneCount += 1
                        } else {
                            // 目录内已有用户新增文件，保留不删并标记该目录已跳过
                            markOpRolledBack(op.id)
                        }
                    } catch {
                        let mapped = UserFacingErrorCore.map(error)
                        failures.append("无法检查或移除目录 \(dirURL.lastPathComponent)：\(mapped.message)")
                    }
                } else {
                    markOpRolledBack(op.id)
                    undoneCount += 1
                }

            case .updateFinderTags:
                guard let targetPath = op.srcPath else { continue }
                let url = URL(fileURLWithPath: targetPath)
                guard fm.fileExists(atPath: targetPath) else {
                    failures.append("文件缺失无法恢复标签：\(url.lastPathComponent)")
                    continue
                }
                if let prev = op.prevMetadataJSON,
                    let data = prev.data(using: .utf8),
                    let prevTags = try? JSONDecoder().decode([String].self, from: data)
                {
                    do {
                        try (url as NSURL).setResourceValue(prevTags, forKey: .tagNamesKey)
                        markOpRolledBack(op.id)
                        undoneCount += 1
                    } catch {
                        let mapped = UserFacingErrorCore.map(error)
                        failures.append("恢复标签失败 \(url.lastPathComponent)：\(mapped.message)")
                    }
                }

            case .updateFinderComment:
                guard let targetPath = op.srcPath else { continue }
                let url = URL(fileURLWithPath: targetPath)
                guard fm.fileExists(atPath: targetPath) else {
                    failures.append("文件缺失无法恢复备注：\(url.lastPathComponent)")
                    continue
                }
                let attrName = "com.apple.metadata:kMDItemFinderComment"
                let prevComment = op.prevMetadataJSON ?? ""
                if prevComment.isEmpty {
                    switch POSIXExtendedAttributes.remove(named: attrName, atPath: targetPath, ignoreMissing: true) {
                    case .success:
                        markOpRolledBack(op.id)
                        undoneCount += 1
                    case .failure(let error):
                        let mapped = UserFacingErrorCore.mapPOSIXCode(error.code)
                        failures.append("清除备注失败 \(url.lastPathComponent)：\(mapped.message)")
                    }
                } else if let plist = try? PropertyListSerialization.data(fromPropertyList: prevComment, format: .binary, options: 0) {
                    switch POSIXExtendedAttributes.write(plist, named: attrName, atPath: targetPath) {
                    case .success:
                        markOpRolledBack(op.id)
                        undoneCount += 1
                    case .failure(let error):
                        let mapped = UserFacingErrorCore.mapPOSIXCode(error.code)
                        failures.append("恢复备注失败 \(url.lastPathComponent)：\(mapped.message)")
                    }
                }
            }
        }

        let anyRolledBack = (try? loadOperations(for: transactionID).contains(where: \.rolledBack)) ?? (undoneCount > 0)
        let newStatus: TransactionStatus = failures.isEmpty ? .rolledBack : (anyRolledBack ? .partial : .committed)
        _ = try? db.execute(
            "UPDATE transactions SET status = ? WHERE tx_id = ?;",
            bindings: [.text(newStatus.rawValue), .text(transactionID.uuidString)]
        )

        if failures.isEmpty {
            return .success("已完整回滚 \(undoneCount) 项文件变更")
        }
        return .failure(JournalError(message: failures.joined(separator: "\n")))
    }

    private func itemExistsAtPath(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    private func isSamePhysicalFile(_ a: URL, _ b: URL) -> Bool {
        if let idA = (try? a.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject,
            let idB = (try? b.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
        {
            return idA.isEqual(idB)
        }
        return a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
