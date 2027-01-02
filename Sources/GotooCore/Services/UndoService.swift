import Darwin
import Foundation
import GotooAI
import os

/// 文件操作撤销/重做栈（支持重命名、批量重命名、移动、复制、新建、移到废纸篓、标签变更与复合操作，并可镜像写入持久化事务日志）。
public final class UndoService: Sendable {

    public enum Action: Sendable {
        case renames([(from: URL, to: URL)], label: String)
        case moves([(from: URL, to: URL)], label: String)
        case createdCopies([URL], label: String)
        case trashed([(original: URL, trashed: URL)], label: String)
        case tagChanges([(url: URL, previous: [String], updated: [String])], label: String)
        case folderAppearanceChanges(
            [(url: URL, previous: FolderAppearanceOverride?, updated: FolderAppearanceOverride?)],
            label: String
        )
        case timestampChanges([FileService.TimestampChangeRecord], label: String)
        case symlinkRetargets([FileService.SymlinkRetargetRecord], label: String)
        case composite([Action], label: String)
        case journalTransaction(id: UUID, label: String)

        public var label: String {
            switch self {
            case .renames(_, let l),
                .moves(_, let l),
                .createdCopies(_, let l),
                .trashed(_, let l),
                .tagChanges(_, let l),
                .folderAppearanceChanges(_, let l),
                .timestampChanges(_, let l),
                .symlinkRetargets(_, let l),
                .composite(_, let l),
                .journalTransaction(_, let l):
                return l
            }
        }
    }

    public enum InFlightOperation: Equatable, Sendable {
        case undo
        case redo
    }

    private struct State: Sendable {
        var undoStack: [Action] = []
        var redoStack: [Action] = []
        var pendingRecords: [Action] = []
        var activeOperation: InFlightOperation?
        var operationWaiters: [(operation: InFlightOperation, continuation: CheckedContinuation<Void, Never>)] = []
        var onBeforeExecuteIO: (@Sendable () -> Void)?
        var journal: TransactionJournal?
    }

    private let state: OSAllocatedUnfairLock<State>
    private let maxCount = 30

    public var journal: TransactionJournal? {
        get { state.withLock { $0.journal } }
        set { state.withLock { $0.journal = newValue } }
    }

    internal var onBeforeExecuteIO: (@Sendable () -> Void)? {
        get { state.withLock { $0.onBeforeExecuteIO } }
        set { state.withLock { $0.onBeforeExecuteIO = newValue } }
    }

    public init(journal: TransactionJournal? = nil) {
        self.state = OSAllocatedUnfairLock(initialState: State(journal: journal))
    }

    public var inFlightOperation: InFlightOperation? { state.withLock { $0.activeOperation } }
    public var isOperationInFlight: Bool { state.withLock { $0.activeOperation != nil } }
    public var canUndo: Bool { state.withLock { $0.activeOperation == nil && !$0.undoStack.isEmpty } }
    public var canRedo: Bool { state.withLock { $0.activeOperation == nil && !$0.redoStack.isEmpty } }
    public var nextUndoTitle: String? { state.withLock { $0.pendingRecords.last?.label ?? $0.undoStack.last?.label } }
    public var nextRedoTitle: String? { state.withLock { $0.redoStack.last?.label } }

    private func appendRecordLocked(_ action: Action, to state: inout State) {
        state.undoStack.append(action)
        if state.undoStack.count > maxCount {
            state.undoStack.removeFirst()
        }
        state.redoStack.removeAll()
    }

    private func flushPendingRecordsLocked(_ state: inout State) {
        guard !state.pendingRecords.isEmpty else { return }
        for action in state.pendingRecords {
            appendRecordLocked(action, to: &state)
        }
        state.pendingRecords.removeAll()
    }

    private func acquireOperationSlot(_ operation: InFlightOperation) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let shouldResumeImmediately: Bool = state.withLock { state in
                if state.activeOperation == nil {
                    state.activeOperation = operation
                    return true
                }
                state.operationWaiters.append((operation: operation, continuation: continuation))
                return false
            }
            if shouldResumeImmediately {
                continuation.resume()
            }
        }
    }

    private func releaseOperationSlot() {
        let nextWaiter: CheckedContinuation<Void, Never>? = state.withLock { state in
            flushPendingRecordsLocked(&state)
            if !state.operationWaiters.isEmpty {
                let next = state.operationWaiters.removeFirst()
                state.activeOperation = next.operation
                return next.continuation
            }
            state.activeOperation = nil
            return nil
        }
        nextWaiter?.resume()
    }

    public static func transferAction(
        kind: TaskQueue.Kind,
        pairs: [(from: URL, to: URL)],
        replacedTrashPairs: [(original: URL, trashed: URL)] = []
    ) -> Action? {
        guard !pairs.isEmpty else { return nil }
        switch kind {
        case .move:
            let label = String(
                format: GotooL10n.text("undo.moveItemsFormat", defaultValue: "Move %lld items"),
                Int64(pairs.count)
            )
            if replacedTrashPairs.isEmpty {
                return .moves(pairs, label: label)
            }
            return .composite(
                [
                    .trashed(replacedTrashPairs, label: label),
                    .moves(pairs, label: label),
                ],
                label: label
            )
        case .copy:
            let label = String(
                format: GotooL10n.text("undo.copyItemsFormat", defaultValue: "Copy %lld items"),
                Int64(pairs.count)
            )
            if replacedTrashPairs.isEmpty {
                return .createdCopies(pairs.map(\.to), label: label)
            }
            return .composite(
                [
                    .trashed(replacedTrashPairs, label: label),
                    .createdCopies(pairs.map(\.to), label: label),
                ],
                label: label
            )
        default:
            return nil
        }
    }

    public func record(_ action: Action) {
        let journalCopy: TransactionJournal? = state.withLock { state in
            if state.activeOperation != nil {
                state.pendingRecords.append(action)
            } else {
                appendRecordLocked(action, to: &state)
            }
            return state.journal
        }

        if let journalCopy {
            let txID = UUID()
            let ops = journalOps(for: action, txID: txID, startingSeq: 0)
            if !ops.isEmpty {
                _ = try? journalCopy.recordTransaction(id: txID, origin: "manual", title: action.label, ops: ops)
            }
        }
    }

    private func journalOps(for action: Action, txID: UUID, startingSeq: Int) -> [TransactionOpRecord] {
        switch action {
        case .renames(let pairs, _):
            return pairs.enumerated().map { idx, pair in
                TransactionOpRecord(txID: txID, seq: startingSeq + idx, kind: .rename, srcPath: pair.from.path, dstPath: pair.to.path)
            }
        case .moves(let pairs, _):
            return pairs.enumerated().map { idx, pair in
                TransactionOpRecord(txID: txID, seq: startingSeq + idx, kind: .move, srcPath: pair.from.path, dstPath: pair.to.path)
            }
        case .createdCopies(let urls, _):
            var result: [TransactionOpRecord] = []
            var nextSeq = startingSeq
            for u in urls {
                let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                // 仅记录新建目录或作为可移入废纸篓逆操作的已创建目录
                if isDir {
                    result.append(TransactionOpRecord(txID: txID, seq: nextSeq, kind: .createDirectory, srcPath: nil, dstPath: u.path))
                    nextSeq += 1
                }
            }
            return result
        case .trashed(let pairs, _):
            return pairs.enumerated().map { idx, pair in
                TransactionOpRecord(
                    txID: txID,
                    seq: startingSeq + idx,
                    kind: .moveToTrash,
                    srcPath: pair.original.path,
                    dstPath: nil,
                    trashedPath: pair.trashed.path
                )
            }
        case .tagChanges(let changes, _):
            return changes.enumerated().map { idx, change in
                let prevJSON = (try? JSONEncoder().encode(change.previous)).flatMap { String(data: $0, encoding: .utf8) }
                return TransactionOpRecord(
                    txID: txID,
                    seq: startingSeq + idx,
                    kind: .updateFinderTags,
                    srcPath: change.url.path,
                    dstPath: nil,
                    prevMetadataJSON: prevJSON
                )
            }
        case .folderAppearanceChanges:
            return []
        case .timestampChanges:
            return []
        case .symlinkRetargets:
            return []
        case .composite(let steps, _):
            var result: [TransactionOpRecord] = []
            var nextSeq = startingSeq
            for step in steps {
                let stepOps = journalOps(for: step, txID: txID, startingSeq: nextSeq)
                result.append(contentsOf: stepOps)
                nextSeq += stepOps.count
            }
            return result
        case .journalTransaction:
            // Already recorded directly in TransactionJournal; never write a duplicate entry.
            return []
        }
    }

    public func undo() -> Result<String, FileOpError> {
        let snapshot: (isBusy: Bool, action: Action?, journal: TransactionJournal?) = state.withLock { state in
            if state.activeOperation != nil {
                return (true, nil, nil)
            }
            return (false, state.undoStack.last, state.journal)
        }
        if snapshot.isBusy {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "undo.status.inProgress",
                        defaultValue: "An undo or redo operation is already in progress."
                    )
                )
            )
        }
        guard let action = snapshot.action else {
            return .failure(FileOpError(message: "没有可撤销的操作"))
        }
        if case .journalTransaction(let txID, let label) = action {
            guard let journalCopy = snapshot.journal else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "undo.journalRollback.unavailable",
                            defaultValue: "Transaction journal is unavailable for rollback."
                        )
                    )
                )
            }
            switch journalCopy.rollback(transactionID: txID) {
            case .success:
                state.withLock { state in
                    _ = state.undoStack.popLast()
                }
                return .success(
                    String(
                        format: GotooL10n.text("undo.journalRollback.succeeded", defaultValue: "Undid: %@"),
                        label
                    )
                )
            case .failure(let err):
                return .failure(FileOpError(message: err.message))
            }
        }
        switch applyInverse(of: action, preserveNonEmptyWrapperDirectories: true) {
        case .success(let redoAction):
            state.withLock { state in
                _ = state.undoStack.popLast()
                state.redoStack.append(redoAction)
            }
            return .success("已撤销：\(action.label)")
        case .failure(let err):
            return .failure(err)
        }
    }

    public func redo() -> Result<String, FileOpError> {
        let snapshot: (isBusy: Bool, action: Action?) = state.withLock { state in
            if state.activeOperation != nil {
                return (true, nil)
            }
            return (false, state.redoStack.last)
        }
        if snapshot.isBusy {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "undo.status.inProgress",
                        defaultValue: "An undo or redo operation is already in progress."
                    )
                )
            )
        }
        guard let action = snapshot.action else {
            return .failure(FileOpError(message: "没有可重做的操作"))
        }
        switch applyInverse(of: action, preserveNonEmptyWrapperDirectories: false) {
        case .success(let undoAction):
            state.withLock { state in
                _ = state.redoStack.popLast()
                state.undoStack.append(undoAction)
            }
            return .success("已重做：\(action.label)")
        case .failure(let err):
            return .failure(err)
        }
    }

    public func undoAsync() async -> Result<String, FileOpError> {
        await acquireOperationSlot(.undo)
        defer { releaseOperationSlot() }

        let snapshot: (action: Action?, journal: TransactionJournal?, beforeIO: (@Sendable () -> Void)?) = state.withLock { state in
            (state.undoStack.last, state.journal, state.onBeforeExecuteIO)
        }
        guard let action = snapshot.action else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text("undo.status.nothingToUndo", defaultValue: "Nothing to undo")
                )
            )
        }
        if case .journalTransaction(let txID, let label) = action {
            guard let journalCopy = snapshot.journal else {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "undo.journalRollback.unavailable",
                            defaultValue: "Transaction journal is unavailable for rollback."
                        )
                    )
                )
            }
            let beforeIO = snapshot.beforeIO
            let rollbackResult = await BlockingIOExecutor.run(qos: .userInitiated) {
                beforeIO?()
                return journalCopy.rollback(transactionID: txID)
            }
            switch rollbackResult {
            case .success:
                state.withLock { state in
                    _ = state.undoStack.popLast()
                }
                return .success(
                    String(
                        format: GotooL10n.text("undo.journalRollback.succeeded", defaultValue: "Undid: %@"),
                        label
                    )
                )
            case .failure(let err):
                return .failure(FileOpError(message: err.message))
            }
        }
        let beforeIO = snapshot.beforeIO
        let inverseResult = await BlockingIOExecutor.run(qos: .userInitiated) {
            beforeIO?()
            return self.applyInverse(of: action, preserveNonEmptyWrapperDirectories: true)
        }
        switch inverseResult {
        case .success(let redoAction):
            state.withLock { state in
                _ = state.undoStack.popLast()
                state.redoStack.append(redoAction)
            }
            return .success(
                String(
                    format: GotooL10n.text("undo.journalRollback.succeeded", defaultValue: "Undid: %@"),
                    action.label
                )
            )
        case .failure(let err):
            return .failure(err)
        }
    }

    public func redoAsync() async -> Result<String, FileOpError> {
        await acquireOperationSlot(.redo)
        defer { releaseOperationSlot() }

        let snapshot: (action: Action?, beforeIO: (@Sendable () -> Void)?) = state.withLock { state in
            (state.redoStack.last, state.onBeforeExecuteIO)
        }
        guard let action = snapshot.action else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text("undo.status.nothingToRedo", defaultValue: "Nothing to redo")
                )
            )
        }
        let beforeIO = snapshot.beforeIO
        let inverseResult = await BlockingIOExecutor.run(qos: .userInitiated) {
            beforeIO?()
            return self.applyInverse(of: action, preserveNonEmptyWrapperDirectories: false)
        }
        switch inverseResult {
        case .success(let undoAction):
            state.withLock { state in
                _ = state.redoStack.popLast()
                state.undoStack.append(undoAction)
            }
            return .success(
                String(
                    format: GotooL10n.text("undo.status.redid", defaultValue: "Redid: %@"),
                    action.label
                )
            )
        case .failure(let err):
            return .failure(err)
        }
    }

    private func applyInverse(
        of action: Action,
        preserveNonEmptyWrapperDirectories: Bool,
        onlyRemoveEmptyDirectories: Bool = false
    ) -> Result<Action, FileOpError> {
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
                    try fm.createDirectory(at: orig.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: current, to: orig)
                    inversePairs.append((current, orig))
                }
                return .success(.moves(inversePairs, label: label))
            } catch {
                // 回滚已移动的条目保持栈一致性
                for (movedFrom, movedTo) in inversePairs.reversed() {
                    try? fm.moveItem(at: movedTo, to: movedFrom)
                }
                return .failure(FileOpError.from(error, action: "撤销操作"))
            }

        case .createdCopies(let urls, let label):
            var trashedPairs: [(original: URL, trashed: URL)] = []
            do {
                for u in urls where FileService.itemExistsAtPath(u.path, fm: fm) {
                    if onlyRemoveEmptyDirectories {
                        var st = stat()
                        let isDir = (lstat(u.path, &st) == 0) && ((st.st_mode & S_IFMT) == S_IFDIR)
                        if isDir {
                            let contents = try fm.contentsOfDirectory(atPath: u.path)
                            let nonDSStore = contents.filter { $0 != ".DS_Store" }
                            if !nonDSStore.isEmpty {
                                // 目录内已有用户新增文件，保留不删以防误伤
                                continue
                            }
                            if contents.contains(".DS_Store") {
                                try? fm.removeItem(at: u.appendingPathComponent(".DS_Store"))
                            }
                        }
                    }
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
                return .failure(FileOpError.from(error, action: "撤销操作"))
            }

        case .trashed(let pairs, let label):
            var restored: [(from: URL, to: URL)] = []
            do {
                for (orig, trashedURL) in pairs {
                    guard FileService.itemExistsAtPath(trashedURL.path, fm: fm) else {
                        for (from, to) in restored.reversed() {
                            try? fm.moveItem(at: to, to: from)
                        }
                        return .failure(
                            FileOpError(
                                message: String(
                                    format: GotooL10n.text(
                                        "undo.error.trashedItemMissing",
                                        defaultValue: "Cannot restore \"%@\" because it is no longer in the Trash."
                                    ),
                                    orig.lastPathComponent
                                ),
                                recoverySuggestion: GotooL10n.text(
                                    "undo.recovery.trashedItemMissing",
                                    defaultValue: "The Trash may have been emptied or the item may have been moved."
                                )
                            )
                        )
                    }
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
                return .failure(FileOpError.from(error, action: "撤销操作"))
            }

        case .tagChanges(let changes, let label):
            var applied: [(url: URL, previous: [String], updated: [String])] = []
            do {
                for change in changes {
                    try (change.url as NSURL).setResourceValue(change.previous, forKey: .tagNamesKey)
                    applied.append((url: change.url, previous: change.updated, updated: change.previous))
                }
                return .success(.tagChanges(applied, label: label))
            } catch {
                for done in applied.reversed() {
                    try? (done.url as NSURL).setResourceValue(done.previous, forKey: .tagNamesKey)
                }
                return .failure(FileOpError(message: error.localizedDescription))
            }

        case .folderAppearanceChanges(let changes, let label):
            var applied: [(url: URL, previous: FolderAppearanceOverride?, updated: FolderAppearanceOverride?)] = []
            do {
                for change in changes {
                    try FolderAppearanceService.writeOverride(change.previous, for: change.url)
                    applied.append((url: change.url, previous: change.updated, updated: change.previous))
                }
                return .success(.folderAppearanceChanges(applied, label: label))
            } catch let opErr as FileOpError {
                for done in applied.reversed() {
                    try? FolderAppearanceService.writeOverride(done.previous, for: done.url)
                }
                return .failure(opErr)
            } catch {
                for done in applied.reversed() {
                    try? FolderAppearanceService.writeOverride(done.previous, for: done.url)
                }
                return .failure(FileOpError(message: error.localizedDescription))
            }

        case .timestampChanges(let changes, let label):
            var applied: [FileService.TimestampChangeRecord] = []
            do {
                for change in changes {
                    var attrs: [FileAttributeKey: Any] = [:]
                    if let prevCreation = change.previousCreationDate {
                        attrs[.creationDate] = prevCreation
                    }
                    if let prevModification = change.previousModificationDate {
                        attrs[.modificationDate] = prevModification
                    }
                    if !attrs.isEmpty {
                        try fm.setAttributes(attrs, ofItemAtPath: change.url.path)
                    }
                    applied.append(
                        FileService.TimestampChangeRecord(
                            url: change.url,
                            previousCreationDate: change.updatedCreationDate,
                            previousModificationDate: change.updatedModificationDate,
                            updatedCreationDate: change.previousCreationDate,
                            updatedModificationDate: change.previousModificationDate
                        )
                    )
                }
                return .success(.timestampChanges(applied, label: label))
            } catch {
                for done in applied.reversed() {
                    var rollbackAttrs: [FileAttributeKey: Any] = [:]
                    if let prevCreation = done.previousCreationDate {
                        rollbackAttrs[.creationDate] = prevCreation
                    }
                    if let prevModification = done.previousModificationDate {
                        rollbackAttrs[.modificationDate] = prevModification
                    }
                    if !rollbackAttrs.isEmpty {
                        try? fm.setAttributes(rollbackAttrs, ofItemAtPath: done.url.path)
                    }
                }
                return .failure(
                    FileOpError.from(
                        error,
                        action: GotooL10n.text("undo.action.restoreTimestamps", defaultValue: "Restore timestamps")
                    )
                )
            }

        case .symlinkRetargets(let records, let label):
            var applied: [FileService.SymlinkRetargetRecord] = []
            for record in records {
                switch FileService.retargetSymbolicLink(at: record.linkURL, to: record.previousTarget) {
                case .success:
                    applied.append(
                        FileService.SymlinkRetargetRecord(
                            linkURL: record.linkURL,
                            previousTarget: record.updatedTarget,
                            updatedTarget: record.previousTarget
                        )
                    )
                case .failure(let err):
                    for done in applied.reversed() {
                        _ = FileService.retargetSymbolicLink(at: done.linkURL, to: done.previousTarget)
                    }
                    return .failure(err)
                }
            }
            return .success(.symlinkRetargets(applied, label: label))

        case .composite(let steps, let label):
            let hasMoves = steps.contains {
                if case .moves = $0 { return true }
                return false
            }
            let guardWrapperDirs = preserveNonEmptyWrapperDirectories && hasMoves
            var redoSteps: [Action] = []
            for step in steps.reversed() {
                switch applyInverse(
                    of: step,
                    preserveNonEmptyWrapperDirectories: preserveNonEmptyWrapperDirectories,
                    onlyRemoveEmptyDirectories: guardWrapperDirs
                ) {
                case .success(let invertedStep):
                    redoSteps.append(invertedStep)
                case .failure(let err):
                    for completed in redoSteps.reversed() {
                        _ = applyInverse(
                            of: completed,
                            preserveNonEmptyWrapperDirectories: false,
                            onlyRemoveEmptyDirectories: false
                        )
                    }
                    return .failure(err)
                }
            }
            return .success(.composite(redoSteps, label: label))

        case .journalTransaction:
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "undo.journalRollback.unsupportedRedo",
                        defaultValue: "Rolled-back journal transactions cannot be redone."
                    )
                )
            )
        }
    }
}
