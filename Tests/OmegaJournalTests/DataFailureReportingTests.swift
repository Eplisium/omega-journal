import Foundation
import Testing
import SQLite3
import OmegaJournalCore
@testable import OmegaJournal

/// DataFailure (data #4): fixed wording, one message per failed operation,
/// attachments take part in transaction failure.
@MainActor
@Suite("Data failure reporting", .serialized)
struct DataFailureReportingTests {
    private func makeDB() -> (URL, DatabaseManager, () -> [String]) {
        let (root, db) = DataSafetyTests.makeDB()
        var reported: [String] = []
        db.onError = { reported.append($0) }
        return (root, db, { reported })
    }

    /// Makes every backup write fail: `backups` is a plain file, not a folder.
    private func blockBackups(_ db: DatabaseManager) throws {
        try? FileManager.default.removeItem(at: db.backupsDirectory)
        try Data("not a folder".utf8).write(to: db.backupsDirectory)
    }

    @Test("one failed backup is one message, from the outermost operation")
    func oneToastPerFailedBackup() async throws {
        let (root, db, reported) = makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        try blockBackups(db)

        #expect(!db.autoBackup(now: Date(timeIntervalSince1970: 1_800_000_000)))
        #expect(reported() == ["Automatic backup failed — will retry later"])

        #expect(db.manualBackup() == nil)
        #expect(db.backupDatabase() == nil)
        #expect(await db.autoBackupInBackground(now: Date(timeIntervalSince1970: 1_800_100_000)) == false)
        #expect(reported() == [
            "Automatic backup failed — will retry later",
            "Backup failed: the backup file couldn't be written",
            "Backup failed: the backup file couldn't be written",
            "Automatic backup failed — will retry later",
        ])
        // The low-level snapshot itself reports nothing.
        #expect(!db.snapshotDatabase(to: db.backupsDirectory.appendingPathComponent("x.sqlite3")))
        #expect(reported().count == 4)
    }

    @Test("SQLite's own text never reaches the user")
    func noRawSQLiteText() {
        let (root, db, reported) = makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.exec("CREATE TEMP TRIGGER t_secret BEFORE UPDATE ON entries BEGIN SELECT RAISE(ABORT, 'secret-sqlite-detail'); END;"))
        var e = JournalEntry.new()
        e.body = "x"
        db.saveEntry(e)
        #expect(!db.execChecked("UPDATE entries SET is_archived = 1;", context: "Archive failed") { _ in })
        #expect(!db.exec("INSERT INTO no_such_table VALUES (1);"))
        e.body = "y"
        #expect(!db.saveEntry(e))
        let messages = reported()
        #expect(messages.count == 3)
        #expect(messages.allSatisfy { !$0.contains("secret-sqlite-detail") && !$0.contains("no_such_table") && !$0.contains("SQLite") })
        #expect(messages[0] == "Archive failed: the journal database refused the write")
        #expect(messages[1] == "Couldn't update the journal: the journal database refused the write")
        #expect(messages[2].hasPrefix("Save failed"))
    }

    @Test("fixed wording still classifies to the right save-failure reason")
    func wordingKeepsClassification() {
        #expect(SQLiteCause(code: SQLITE_READONLY) == .readOnly)
        #expect(SQLiteCause(code: SQLITE_FULL) == .diskFull)
        #expect(SQLiteCause(code: SQLITE_BUSY) == .busy)
        #expect(SQLiteCause(code: SQLITE_LOCKED) == .busy)
        #expect(SQLiteCause(code: SQLITE_CONSTRAINT) == .refused)
        #expect(SQLiteCause(code: 264) == .readOnly)   // SQLITE_READONLY_RECOVERY (extended)
        let cases: [(DataFailure, SaveFailureReason)] = [
            (.write(context: "Save failed", cause: .readOnly), .readOnly),
            (.write(context: "Save failed", cause: .diskFull), .diskFull),
            (.commit(cause: .busy), .databaseBusy),
            (.write(context: "Save failed", cause: .refused), .writeFailed),
            (.encryptBody, .encryptionUnavailable),
        ]
        for (failure, reason) in cases {
            #expect(SaveFailureReason.classify(failure.message) == reason, "\(failure.message)")
        }
    }

    @Test("a query_only journal's failed save is classified read-only")
    func readOnlySaveClassified() {
        let (root, db, _) = makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(sqlite3_exec(db.db, "PRAGMA query_only=ON;", nil, nil, nil) == SQLITE_OK)
        var e = JournalEntry.new()
        e.body = "blocked"
        #expect(throws: (any Error).self) { try db.saveEntryChecked(e) }
        #expect(SaveFailureReason.classify(db.lastErrorMessage) == .readOnly)
        #expect(db.lastErrorMessage?.contains("attempt to write") == false)
    }

    @Test("a failed attachment row rolls back the surrounding transaction")
    func attachmentFailureRollsBack() {
        let (root, db, reported) = makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.exec("CREATE TEMP TRIGGER t_att BEFORE INSERT ON attachments BEGIN SELECT RAISE(ABORT, 'att-detail'); END;"))
        var e = JournalEntry.new()
        e.body = "with picture"
        var attachment: OmegaJournal.Attachment?
        let ok = db.inTransaction {
            db.saveEntry(e)
            attachment = db.saveAttachment(entryId: e.id, data: Data([1, 2, 3]), filename: "p.png", mimeType: "image/png")
        }
        #expect(!ok)
        #expect(attachment == nil)
        #expect(db.fetchEntry(id: e.id) == nil)   // was committed without its attachment
        #expect(reported() == ["Couldn't save the attachment: the journal database refused the write"])
    }

    @Test("the same failure repeated inside one transaction is reported once")
    func repeatedFailureReportedOnce() {
        let (root, db, reported) = makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let ok = db.inTransaction {
            for _ in 0..<5 { db.exec("INSERT INTO no_such_table VALUES (1);") }
        }
        #expect(!ok)
        #expect(reported().count == 1)
        // A new operation reports again.
        db.exec("INSERT INTO no_such_table VALUES (1);")
        #expect(reported().count == 2)
    }
}
