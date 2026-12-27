import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Transaction Timeline Feedback Tests", .serialized)
struct TransactionTimelineFeedbackTests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func findFirst<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
        if let matched = root as? T { return matched }
        for child in root.subviews {
            if let hit = findFirst(ofType: type, in: child) {
                return hit
            }
        }
        return nil
    }

    @MainActor
    @Test("Multi-line rollback failure renders full banner with labeled copy and dismiss actions and clears on success or reload")
    func multiLineRollbackBannerCopyDismissAndClear() throws {
        let dir = try makeTempDir("gotoo-timeline-banner")
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("timeline.sqlite"))
        let journal = TransactionJournal(database: db)
        let ctrl = TransactionTimelineWindowController(journal: journal, embedded: true)
        ctrl.rootView.frame = NSRect(x: 0, y: 0, width: 640, height: 260)
        ctrl.rootView.layoutSubtreeIfNeeded()

        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == false)

        let multiLineError = [
            "目标缺失无法撤回：alpha.pdf",
            "原位置已存在同名项：beta.png",
            "恢复备注失败 gamma.txt：没有权限",
        ].joined(separator: "\n")

        ctrl.applyRollbackFailureForTesting(multiLineError)
        ctrl.rootView.layoutSubtreeIfNeeded()

        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == true)
        #expect(ctrl.rollbackErrorBannerTextForTesting == multiLineError)
        #expect(!ctrl.inlineStatusTextForTesting.contains("\n"))

        let copyBtn = ctrl.rollbackErrorCopyButtonForTesting
        let dismissBtn = ctrl.rollbackErrorDismissButtonForTesting
        let copyLabel = copyBtn.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let dismissLabel = dismissBtn.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #expect(!copyLabel.isEmpty)
        #expect(!dismissLabel.isEmpty)

        // Copy button writes full multi-line error to pasteboard
        NSPasteboard.general.clearContents()
        _ = copyBtn.accessibilityPerformPress()
        #expect(NSPasteboard.general.string(forType: .string) == multiLineError)

        // Dismiss button hides banner and clears inline status
        _ = dismissBtn.accessibilityPerformPress()
        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == false)
        #expect(ctrl.rollbackErrorBannerTextForTesting.isEmpty)
        #expect(ctrl.inlineStatusTextForTesting.isEmpty)

        // Success clears an active error banner
        ctrl.applyRollbackFailureForTesting(multiLineError)
        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == true)
        ctrl.applyRollbackSuccessForTesting("已完整回滚 1 项文件变更")
        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == false)

        // Reload clears an active error banner
        ctrl.applyRollbackFailureForTesting(multiLineError)
        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == true)
        ctrl.reload()
        #expect(ctrl.isRollbackErrorBannerVisibleForTesting == false)
    }

    @MainActor
    @Test("TimelineOpCell shows rolled-back and pending badges for partial and rolledBack batches")
    func operationCellBadgesAndPartialMeta() throws {
        let dir = try makeTempDir("gotoo-timeline-op-badges")
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcA = dir.appendingPathComponent("a.txt")
        let dstA = dir.appendingPathComponent("a_moved.txt")
        let srcB = dir.appendingPathComponent("b.txt")
        let dstB = dir.appendingPathComponent("b_moved.txt")
        try Data("a".utf8).write(to: dstA)
        // dstB intentionally missing so rollback partially succeeds (a restored, b fails)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("timeline.sqlite"))
        let journal = TransactionJournal(database: db)
        let partialTx = try journal.recordTransaction(
            origin: "AI",
            title: "Partial batch",
            ops: [
                TransactionOpRecord(txID: UUID(), seq: 0, kind: .move, srcPath: srcA.path, dstPath: dstA.path),
                TransactionOpRecord(txID: UUID(), seq: 1, kind: .move, srcPath: srcB.path, dstPath: dstB.path),
            ]
        )
        let partialResult = journal.rollback(transactionID: partialTx.id)
        if case .success = partialResult {
            Issue.record("Expected partial rollback failure when dstB is missing")
        }

        let ctrl = TransactionTimelineWindowController(journal: journal, embedded: true)
        ctrl.rootView.frame = NSRect(x: 0, y: 0, width: 680, height: 260)
        ctrl.rootView.layoutSubtreeIfNeeded()

        let expectedPartialMeta = String(
            format: GotooL10n.text("timeline.ops.partialMeta", defaultValue: "Rolled back %d/%d items"),
            1,
            2
        )
        #expect(ctrl.opsHeaderMetaTextForTesting.contains(expectedPartialMeta))

        let row0 = try #require(ctrl.opRowStateForTesting(at: 0))
        let row1 = try #require(ctrl.opRowStateForTesting(at: 1))
        let rolledBackBadge = GotooL10n.text("timeline.op.rolledBack", defaultValue: "Rolled Back")
        let pendingBadge = GotooL10n.text("timeline.op.pendingRollback", defaultValue: "Pending")

        #expect(row0.badgeHidden == false)
        #expect(row0.badgeText == rolledBackBadge)
        #expect(row1.badgeHidden == false)
        #expect(row1.badgeText == pendingBadge)

        // Now test a fully rolled-back batch
        let srcC = dir.appendingPathComponent("c.txt")
        let dstC = dir.appendingPathComponent("c_moved.txt")
        try Data("c".utf8).write(to: dstC)
        let fullTx = try journal.recordTransaction(
            origin: "AI",
            title: "Full rollback batch",
            ops: [
                TransactionOpRecord(txID: UUID(), seq: 0, kind: .move, srcPath: srcC.path, dstPath: dstC.path)
            ]
        )
        if case .failure(let err) = journal.rollback(transactionID: fullTx.id) {
            Issue.record("Expected full rollback success, got: \(err.message)")
        }

        ctrl.reload()
        ctrl.rootView.layoutSubtreeIfNeeded()
        let fullRow = try #require(ctrl.opRowStateForTesting(at: 0))
        #expect(fullRow.badgeHidden == false)
        #expect(fullRow.badgeText == rolledBackBadge)
    }

    @MainActor
    @Test("Journal SQLite read failure shows interactive retry UI, hides empty overlay, and recovers on retry")
    func journalReadFailureShowsRetryAndRecovers() throws {
        let dir = try makeTempDir("gotoo-timeline-read-err")
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("timeline.sqlite"))
        let journal = TransactionJournal(database: db)
        let ctrl = TransactionTimelineWindowController(journal: journal, embedded: true)
        ctrl.rootView.frame = NSRect(x: 0, y: 0, width: 320, height: 220)
        ctrl.rootView.layoutSubtreeIfNeeded()

        // Break the transactions table to trigger a real SQLite read error
        _ = try db.execute("DROP TABLE transactions;")
        ctrl.reload()
        ctrl.rootView.layoutSubtreeIfNeeded()

        #expect(ctrl.isLoadErrorVisibleForTesting == true)
        #expect(!ctrl.loadErrorMessageForTesting.isEmpty)

        let emptyOverlay = try #require(findFirst(ofType: PanelEmptyOverlayView.self, in: ctrl.rootView))
        #expect(emptyOverlay.isHidden == true)
        #expect(emptyOverlay.hitTest(NSPoint(x: 10, y: 10)) == nil)

        let retryBtn = ctrl.loadErrorRetryButtonForTesting
        let retryLabel = retryBtn.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #expect(!retryLabel.isEmpty)

        // Restore schema and verify retry button recovers cleanly
        _ = try db.execute(
            """
            CREATE TABLE transactions (
                tx_id TEXT PRIMARY KEY,
                origin TEXT NOT NULL,
                title TEXT NOT NULL,
                created_at REAL NOT NULL,
                status TEXT NOT NULL
            );
            """
        )
        retryBtn.performClick(nil)
        ctrl.rootView.layoutSubtreeIfNeeded()

        #expect(ctrl.isLoadErrorVisibleForTesting == false)
        #expect(emptyOverlay.isHidden == false)
    }
}
