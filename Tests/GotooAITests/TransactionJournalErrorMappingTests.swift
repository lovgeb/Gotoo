import Darwin
import Foundation
import Testing
@testable import GotooAI

@Suite("TransactionJournal Error Mapping Tests")
struct TransactionJournalErrorMappingTests {

    @Test("TransactionJournal maps setxattr POSIX failure on Finder comment restore to plain language")
    func finderCommentRestoreMapsPOSIXErrorInsteadOfRawErrno() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-journal-xattr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("locked-note.txt")
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: target.path)
            try? FileManager.default.removeItem(at: dir)
        }

        try Data("hello".utf8).write(to: target)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: target.path)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("journal.sqlite"))
        let journal = TransactionJournal(database: db)
        let tx = try journal.recordTransaction(
            origin: "Test",
            title: "Restore comment on immutable file",
            ops: [
                TransactionOpRecord(
                    txID: UUID(),
                    seq: 0,
                    kind: .updateFinderComment,
                    srcPath: target.path,
                    dstPath: nil,
                    prevMetadataJSON: "previous comment"
                )
            ]
        )

        let result = journal.rollback(transactionID: tx.id)
        switch result {
        case .success(let msg):
            Issue.record("Expected rollback failure on immutable file, got success: \(msg)")
        case .failure(let err):
            let expectedMapped = UserFacingErrorCore.mapPOSIXCode(EPERM).message
            #expect(!err.message.contains("errno "))
            #expect(err.message.contains("locked-note.txt"))
            #expect(err.message.contains(expectedMapped))
        }
    }
}
