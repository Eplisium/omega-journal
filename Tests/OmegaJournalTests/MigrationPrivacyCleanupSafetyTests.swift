import Darwin
import Foundation
import SQLite3
import Testing
@testable import OmegaJournal

/// The V8/V13 privacy cleanup (VACUUM + truncating checkpoint) is recorded as a
/// pending marker in the same transaction as the migration, so an interrupted
/// or blocked cleanup is finished on a later open instead of being forgotten.
/// Every test uses its own database in a temp dir and synthetic fixtures.
@Suite("Migration privacy cleanup safety", .serialized)
@MainActor
struct MigrationPrivacyCleanupSafetyTests {
    init() { TestSharedEnvironment.pin() }

    // MARK: Helpers

    /// The stored marker read through a separate connection: nil when the row
    /// is absent.
    static func storedMarker(at path: String) -> String? {
        var h: OpaquePointer?
        guard sqlite3_open_v2(path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(h); return nil }
        defer { sqlite3_close(h) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(h, "SELECT value FROM settings WHERE key = '\(DatabaseManager.migrationCleanupKey)';",
                                 -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: text)
    }

    static func scalar(_ sql: String, at path: String) -> Int {
        var h: OpaquePointer?
        guard sqlite3_open_v2(path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(h); return -1 }
        defer { sqlite3_close(h) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(h, sql, -1, &stmt, nil) == SQLITE_OK else { return -1 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : -1
    }

    /// A journal written by 1.0–1.1 (schema V12): opening it runs V13, one of
    /// the two migrations that owe a cleanup.
    static func makeV12(_ label: String) throws -> (dir: URL, path: String, attachments: String) {
        let dir = W2EngMigrationFixtureTests.makeDir(label)
        let path = dir.appendingPathComponent("omega_journal.sqlite3").path
        try W2EngMigrationFixtureTests.materialize(12, at: path)
        return (dir, path, dir.appendingPathComponent("attachments").path)
    }

    // MARK: Marker lifecycle

    @Test("failed cleanup keeps the pending marker for a later retry")
    func failedCleanupIsRetryable() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.setSetting(DatabaseManager.migrationCleanupKey, value: "1"))
        #expect(!db.completeMigrationPrivacyCleanup(vacuum: { false }, checkpoint: { true }))
        #expect(db.getSetting(DatabaseManager.migrationCleanupKey) == "1")
        #expect(!db.completeMigrationPrivacyCleanup(vacuum: { true }, checkpoint: { false }))
        #expect(db.getSetting(DatabaseManager.migrationCleanupKey) == "1")
        #expect(db.completeMigrationPrivacyCleanup(vacuum: { true }, checkpoint: { true }))
        #expect(db.getSetting(DatabaseManager.migrationCleanupKey) == "0")
    }

    @Test("a brand-new journal owes no cleanup and gets no marker")
    func newJournalHasNoMarker() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!db.isReadOnly)
        #expect(db.migrationPrivacyCleanupPending() == false)
        db.closeConnection()
        #expect(Self.storedMarker(at: root.appendingPathComponent("j.sqlite3").path) == nil)
    }

    @Test("upgrading an older journal records the cleanup and finishes it in the same launch")
    func upgradeCompletesCleanup() throws {
        let (dir, path, attachments) = try Self.makeV12("cleanup-upgrade")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = DatabaseManager(databasePath: path, attachmentsPath: attachments)
        #expect(!db.isReadOnly, "opened read-only: \(db.startupError ?? "")")
        #expect(db.schemaVersion == DatabaseManager.currentSchemaVersion)
        #expect(db.migrationPrivacyCleanupPending() == false)
        db.closeConnection()
        // "0", not absent: the obligation was written with the migration, then cleared.
        #expect(Self.storedMarker(at: path) == "0")
    }

    // MARK: Interrupted and blocked cleanup

    @Test("a cleanup interrupted after its migration committed is finished on the next open")
    func interruptedCleanupResumes() throws {
        let (root, first) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("j.sqlite3").path
        first.closeConnection()

        // The state a crash between COMMIT and VACUUM leaves behind: schema
        // current, marker still set, freed pages still in the file.
        DataSafetyTests.run(path, """
            CREATE TABLE leftover (payload BLOB);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 400)
                INSERT INTO leftover SELECT randomblob(4000) FROM n;
            DROP TABLE leftover;
            INSERT OR REPLACE INTO settings (key, value) VALUES ('\(DatabaseManager.migrationCleanupKey)', '1');
            PRAGMA wal_checkpoint(TRUNCATE);
            """)
        let pagesBefore = Self.scalar("PRAGMA page_count;", at: path)
        #expect(Self.scalar("PRAGMA freelist_count;", at: path) > 300)

        let db = DatabaseManager(databasePath: path, attachmentsPath: root.appendingPathComponent("attachments").path)
        #expect(!db.isReadOnly, "opened read-only: \(db.startupError ?? "")")
        #expect(db.migrationPrivacyCleanupPending() == false)
        db.closeConnection()
        #expect(Self.storedMarker(at: path) == "0")
        // The file was really rewritten, not just marked done.
        #expect(Self.scalar("PRAGMA page_count;", at: path) < pagesBefore - 300)
    }

    @Test("a reader that blocks the checkpoint leaves the cleanup pending, and the next open finishes it")
    func blockedCheckpointStaysPending() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("j.sqlite3").path
        #expect(db.setSetting(DatabaseManager.migrationCleanupKey, value: "1"))
        // Don't wait out the production 5 s busy timeout.
        #expect(db.exec("PRAGMA busy_timeout=50;"))

        // Another connection (an older build, a backup tool) holding a read
        // snapshot: the rewrite can't be folded into the main file under it.
        var reader: OpaquePointer?
        try #require(sqlite3_open_v2(path, &reader, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        try #require(sqlite3_exec(reader, "BEGIN; SELECT count(*) FROM settings;", nil, nil, nil) == SQLITE_OK)

        db.runMigrations()
        #expect(db.isReadOnly)
        #expect(db.startupError?.contains("privacy cleanup could not finish") == true)
        #expect(db.getSetting(DatabaseManager.migrationCleanupKey) == "1")

        #expect(sqlite3_exec(reader, "COMMIT;", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(reader)
        db.closeConnection()

        let reopened = DatabaseManager(databasePath: path, attachmentsPath: root.appendingPathComponent("attachments").path)
        #expect(!reopened.isReadOnly, "opened read-only: \(reopened.startupError ?? "")")
        #expect(reopened.migrationPrivacyCleanupPending() == false)
        reopened.closeConnection()
        #expect(Self.storedMarker(at: path) == "0")
    }

    // MARK: Lock contention

    @Test("a journal another process is upgrading opens read-only and untouched, then upgrades on reopen")
    func lockContention() throws {
        let (dir, path, attachments) = try Self.makeV12("cleanup-lock")
        defer { try? FileManager.default.removeItem(at: dir) }

        // flock is per open file description, so a second descriptor in this
        // process contends exactly like another process would.
        let lockFD = open(path + ".migration.lock", O_CREAT | O_RDWR, mode_t(0o600))
        try #require(lockFD >= 0)
        defer { close(lockFD) }
        try #require(flock(lockFD, LOCK_EX | LOCK_NB) == 0)

        let blocked = DatabaseManager(databasePath: path, attachmentsPath: attachments)
        #expect(blocked.isReadOnly)
        #expect(blocked.startupError?.contains("Another Omega Journal process") == true)
        // Readable, but not migrated and not written to.
        #expect(blocked.schemaVersion == 12)
        #expect(blocked.fetchEntry(id: "fx-visible")?.title == "Morning pages")
        blocked.closeConnection()
        #expect(Self.storedMarker(at: path) == nil)

        #expect(flock(lockFD, LOCK_UN) == 0)
        let db = DatabaseManager(databasePath: path, attachmentsPath: attachments)
        #expect(!db.isReadOnly, "opened read-only: \(db.startupError ?? "")")
        #expect(db.schemaVersion == DatabaseManager.currentSchemaVersion)
        #expect(db.fetchEntry(id: "fx-visible")?.body == "First words of the day. Coffee, then the list.")
        db.closeConnection()
        #expect(Self.storedMarker(at: path) == "0")
    }

    @Test("the lock is released after every open, so the same journal reopens normally")
    func lockIsReleased() throws {
        let (root, first) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("j.sqlite3").path
        #expect(!first.isReadOnly)
        // Still open: a second manager on the same file must not see a held lock.
        let second = DatabaseManager(databasePath: path, attachmentsPath: root.appendingPathComponent("attachments").path)
        #expect(!second.isReadOnly, "opened read-only: \(second.startupError ?? "")")
        second.closeConnection()
        first.closeConnection()
    }

    // MARK: Export

    @Test("the marker is this file's bookkeeping and never travels in an archive export")
    func markerIsNotExported() throws {
        #expect(!DatabaseManager.isPortableSetting(key: DatabaseManager.migrationCleanupKey, value: "0"))
        #expect(!DatabaseManager.isPortableSetting(key: DatabaseManager.migrationCleanupKey, value: "1"))
        let (dir, path, attachments) = try Self.makeV12("cleanup-export")
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = DatabaseManager(databasePath: path, attachmentsPath: attachments)
        defer { db.closeConnection() }
        #expect(db.getSetting(DatabaseManager.migrationCleanupKey) == "0")
        #expect(db.archiveSnapshot().settings[DatabaseManager.migrationCleanupKey] == nil)
    }
}
