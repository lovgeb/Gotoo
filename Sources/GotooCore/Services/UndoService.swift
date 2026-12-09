import Foundation
import GotooAI

/// 文件操作撤销/重做栈（支持重命名、批量重命名、移动、复制、新建、移到废纸篓，并可镜像写入持久化事务日志）。
public final class UndoService: @unchecked Sendable {

    public enum Action: Sendable {
        case renames([(from: URL, to: URL)], label: String)
        case moves([(from: URL, to: URL)], label: String)
        case createdCopies([URL], label: String)
        case trashed([(original: URL, trashed: URL)], label: String)

        public var label: String {
            switch self {
            case .renames(_, let l), .moves(_, let l), .createdCopies(_, let l), .trashed(_, let l):
                return l
            }
        }
    }

    private let lock = NSLock()
    private var undoStack: [Action] = []
    private var redoStack: [Action] = []
    private let maxCount = 30
    public var journal: TransactionJournal?

    public init(journal: TransactionJournal? = nil) {
        self.journal = journal
    }

    public var canUndo: Bool { lock.withLock { !undoStack.isEmpty } }
    public var canRedo: Bool { lock.withLock { !redoStack.isEmpty } }
    public var nextUndoTitle: String? { lock.withLock { undoStack.last?.label } }
    public var nextRedoTitle: String? { lock.withLock { redoStack.last?.label } }

    public func record(_ action: Action) {
        let journalCopy: TransactionJournal? = lock.withLock {
            undoStack.append(action)
            if undoStack.count > maxCount {
                undoStack.removeFirst()
            }
            redoStack.removeAll()
            return journal
        }

        if let journalCopy {
            let txID = UUID()
            let ops: [TransactionOpRecord]
            switch action {
            case .renames(let pairs, _):
                ops = pairs.enumerated().map { idx, pair in
                    TransactionOpRecord(txID: txID, seq: idx, kind: .rename, srcPath: pair.from.path, dstPath: pair.to.path)
                }
            case .moves(let pairs, _):
                ops = pairs.enumerated().map { idx, pair in
                    TransactionOpRecord(txID: txID, seq: idx, kind: .move, srcPath: pair.from.path, dstPath: pair.to.path)
                }
            case .createdCopies(let urls, _):
                ops = urls.enumerated().compactMap { idx, u in
                    let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    // 仅记录新建目录或作为可移入废纸篓逆操作的已创建文件
                    if isDir {
                        return TransactionOpRecord(txID: txID, seq: idx, kind: .createDirectory, srcPath: nil, dstPath: u.path)
                    }
                    return nil
                }
            case .trashed(let pairs, _):
                ops = pairs.enumerated().map { idx, pair in
                    TransactionOpRecord(txID: txID, seq: idx, kind: .moveToTrash, srcPath: pair.original.path, dstPath: nil, trashedPath: pair.trashed.path)
                }
            }
            if !ops.isEmpty {
                _ = try? journalCopy.recordTransaction(id: txID, origin: "manual", title: action.label, ops: ops)
            }
        }
    }

    public func undo() -> Result<String, FileOpError> {
        guard let action = lock.withLock({ undoStack.last }) else {
            return .failure(FileOpError(message: "没有可撤销的操作"))
        }
        switch applyInverse(of: action) {
        case .success(let redoAction):
            lock.withLock {
                _ = undoStack.popLast()
                redoStack.append(redoAction)
            }
            return .success("已撤销：\(action.label)")
        case .failure(let err):
            return .failure(err)
        }
    }

    public func redo() -> Result<String, FileOpError> {
        guard let action = lock.withLock({ redoStack.last }) else {
            return .failure(FileOpError(message: "没有可重做的操作"))
        }
        switch applyInverse(of: action) {
        case .success(let undoAction):
            lock.withLock {
                _ = redoStack.popLast()
                undoStack.append(undoAction)
            }
            return .success("已重做：\(action.label)")
        case .failure(let err):
            return .failure(err)
        }
    }

    private func applyInverse(of action: Action) -> Result<Action, FileOpError> {
        let fm = FileManager.default
        switch action {
        case .renames(let pairs, let label):
            let inverted = pairs.map { (source: $0.to, newName: $0.from.lastPathComponent) }
            switch FileService.batchRename(mappings: inverted) {
            case .success(let done):
                return .success(.renames(done, label: label))
            case .failure(let err):
                return .failure(err)
            }

        case .moves(let pairs, let label):
            var inversePairs: [(from: URL, to: URL)] = []
            do {
                for (orig, current) in pairs {
                    try fm.moveItem(at: current, to: orig)
                    inversePairs.append((current, orig))
                }
                return .success(.moves(inversePairs, label: label))
            } catch {
                // 回滚已移动的条目保持栈一致性
                for (movedFrom, movedTo) in inversePairs.reversed() {
                    try? fm.moveItem(at: movedTo, to: movedFrom)
                }
                return .failure(FileOpError(message: error.localizedDescription))
            }

        case .createdCopies(let urls, let label):
            var trashedPairs: [(original: URL, trashed: URL)] = []
            do {
                for u in urls where FileService.itemExistsAtPath(u.path, fm: fm) {
                    var resulting: NSURL?
                    try fm.trashItem(at: u, resultingItemURL: &resulting)
                    if let res = resulting as URL? {
                        trashedPairs.append((u, res))
                    }
                }
                return .success(.trashed(trashedPairs, label: label))
            } catch {
                for pair in trashedPairs.reversed() {
                    try? fm.moveItem(at: pair.trashed, to: pair.original)
                }
                return .failure(FileOpError(message: error.localizedDescription))
            }

        case .trashed(let pairs, let label):
            var restored: [(from: URL, to: URL)] = []
            do {
                for (orig, trashedURL) in pairs {
                    try fm.createDirectory(at: orig.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: trashedURL, to: orig)
                    restored.append((trashedURL, orig))
                }
                // 重做恢复：若原动作是移到废纸篓，逆动作需要再次移入废纸篓；这里用 createdCopies 对新路径处理或 moves 恢复
                return .success(.createdCopies(restored.map(\.to), label: label))
            } catch {
                for (from, to) in restored.reversed() {
                    try? fm.moveItem(at: to, to: from)
                }
                return .failure(FileOpError(message: error.localizedDescription))
            }
        }
    }
}
