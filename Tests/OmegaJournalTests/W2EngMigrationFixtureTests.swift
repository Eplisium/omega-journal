import Foundation
import SQLite3
import Testing
@testable import OmegaJournal
import OmegaJournalCore

/// Journals written by older builds (schema V9…V14 fixtures, see
/// scripts/make_migration_fixtures.py) open in the current build, migrate to
/// `DatabaseManager.currentSchemaVersion`, and keep every entry, body, tag,
/// flag, revision, notebook, check-in and setting.
///
/// Bodies in a fixture are plaintext sidecars; `materialize` seals them with
/// this run's test key into `body_enc` (as the older build did with the user's
/// key) before the database is opened.
@Suite("Migration fixtures from older schema versions", .serialized)
@MainActor
struct W2EngMigrationFixtureTests {
    init() { TestSharedEnvironment.pin() }

    /// Every schema a build left behind on a user's Mac since bodies became
    /// encrypted (V8). Released: V12 (1.0.0–1.1.0) and V14 (1.2.0).
    nonisolated static let versions = [9, 10, 11, 12, 13, 14]

    static func fixtureURL(_ version: Int) -> URL? {
        Bundle.module.url(forResource: String(format: "schema-v%02d", version), withExtension: "sql",
                          subdirectory: "Fixtures/migrations")
    }

    /// Builds a database file from a fixture: runs its SQL, seals the sidecar
    /// bodies with the run's key, drops the sidecars.
    static func materialize(_ version: Int, at path: String) throws {
        let url = try #require(fixtureURL(version), "missing fixture schema-v\(version).sql")
        let sql = try String(contentsOf: url, encoding: .utf8)
        var h: OpaquePointer?
        guard sqlite3_open(path, &h) == SQLITE_OK, let h else { throw FixtureError.sql("open") }
        defer { sqlite3_close(h) }
        try exec(h, sql)
        // Opening a journal purges trash older than `trashRetentionDays`; keep the
        // fixture's trashed entry inside the window whatever today's date is.
        try exec(h, "UPDATE entries SET deleted_at = \(Date().timeIntervalSince1970 - 86_400) WHERE deleted_at IS NOT NULL;")
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (table, key, target) in [("fixture_bodies", "entry_id", "UPDATE entries SET body_enc = ?, body = '' WHERE id = ?;"),
                                     ("fixture_revision_bodies", "revision_id", "UPDATE entry_revisions SET body_enc = ? WHERE id = ?;")] {
            var rows: [(String, String)] = []
            var read: OpaquePointer?
            guard sqlite3_prepare_v2(h, "SELECT \(key), body FROM \(table);", -1, &read, nil) == SQLITE_OK else { throw FixtureError.sql(table) }
            while sqlite3_step(read) == SQLITE_ROW {
                rows.append((String(cString: sqlite3_column_text(read, 0)), String(cString: sqlite3_column_text(read, 1))))
            }
            sqlite3_finalize(read)
            for (id, body) in rows {
                let sealed = try JournalCrypto.encryptString(body)
                var upd: OpaquePointer?
                guard sqlite3_prepare_v2(h, target, -1, &upd, nil) == SQLITE_OK else { throw FixtureError.sql(target) }
                _ = sealed.withUnsafeBytes { sqlite3_bind_blob(upd, 1, $0.baseAddress, Int32(sealed.count), transient) }
                sqlite3_bind_text(upd, 2, id, -1, transient)
                let rc = sqlite3_step(upd)
                sqlite3_finalize(upd)
                guard rc == SQLITE_DONE else { throw FixtureError.sql(target) }
            }
            try exec(h, "DROP TABLE \(table);")
        }
    }

    enum FixtureError: Error { case sql(String) }

    static func exec(_ h: OpaquePointer, _ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(h, sql, nil, nil, &err) != SQLITE_OK {
            let message = err.map { String(cString: $0) } ?? "?"
            sqlite3_free(err)
            throw FixtureError.sql(message)
        }
    }

    static func makeDir(_ label: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oj-w2eng-migrate-\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("a fixture exists for every schema from V9 up to the newest one released")
    func fixtureCoverage() throws {
        for version in Self.versions { #expect(Self.fixtureURL(version) != nil, "schema-v\(version).sql") }
        #expect(Self.versions.max()! <= DatabaseManager.currentSchemaVersion,
                "a fixture is newer than this build's schema")
    }

    @Test("an older journal migrates to the current schema and keeps everything", arguments: versions)
    func migratesAndKeepsData(version: Int) throws {
        let dir = Self.makeDir("v\(version)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("omega_journal.sqlite3").path
        try Self.materialize(version, at: path)

        let db = DatabaseManager(databasePath: path, attachmentsPath: dir.appendingPathComponent("attachments").path)
        defer { db.closeConnection() }
        #expect(!db.openFailed)
        #expect(!db.isReadOnly, "opened read-only: \(db.startupError ?? "")")
        #expect(db.encryptionKeyError == nil)
        #expect(db.schemaVersion == DatabaseManager.currentSchemaVersion)

        // Every entry, its decrypted body and flags.
        let visible = try #require(db.fetchEntry(id: "fx-visible"))
        #expect(visible.title == "Morning pages")
        #expect(visible.body == "First words of the day. Coffee, then the list.")
        #expect(visible.mood.rawValue == 4)
        #expect(Set(visible.tags) == ["walk", "work/projects"])
        #expect(!visible.isHidden && !visible.isArchived && !visible.isTrashed)

        let hidden = try #require(db.fetchEntry(id: "fx-hidden"))
        #expect(hidden.isHidden)
        #expect(hidden.body == "Words only the owner should read.")

        let trashed = try #require(db.fetchEntry(id: "fx-trashed"))
        #expect(trashed.isTrashed)
        let archived = try #require(db.fetchEntry(id: "fx-archived"))
        #expect(archived.isArchived)

        let stamped = try #require(db.fetchEntry(id: "fx-stamped"))
        #expect(stamped.isPinned && stamped.isFavorite)
        #expect(stamped.body.contains("<!-- stamp: loc=Lancaster%2C%20PA"))
        #expect(db.isEntryUnreadable("fx-stamped") == false)

        // V14 rule: stored word counts equal the editor's count (stamp stripped).
        for id in ["fx-visible", "fx-hidden", "fx-trashed", "fx-archived", "fx-stamped"] {
            let entry = try #require(db.fetchEntry(id: id))
            #expect(db.scalarIntForTesting("SELECT word_count FROM entries WHERE id = '\(id)';") == JournalEntry.countWords(entry.body),
                    "word_count of \(id)")
        }
        #expect(db.scalarIntForTesting("SELECT COUNT(*) FROM entries;") == 5)

        // Tags: both stores agree, nothing duplicated.
        #expect(db.scalarIntForTesting("SELECT COUNT(*) FROM tags;") == 3)
        #expect(db.scalarIntForTesting("SELECT COUNT(*) FROM entry_tags;") == 5)

        // FTS: one row per entry, titles only — no body text in the index.
        #expect(db.scalarIntForTesting("SELECT COUNT(*) FROM entries_fts_map;") == 5)
        #expect(db.scalarIntForTesting("SELECT COUNT(*) FROM entries_fts WHERE body != '';") == 0)

        // Attachments, templates, settings.
        #expect(db.fetchAttachments(entryId: "fx-visible").map(\.filename) == ["sketch.png"])
        #expect(db.scalarIntForTesting("SELECT COUNT(*) FROM templates WHERE id = 'fx-template';") == 1)
        #expect(db.getSetting("fixture.marker") == "v\(version)")

        // Revisions (V10+), notebooks (V11+), check-ins and habits (V12+).
        if version >= 10 {
            let revisions = db.revisions(entryId: "fx-visible")
            #expect(revisions.map(\.id) == ["fx-rev-1"])
            #expect(db.revisionBody(id: "fx-rev-1") == "First words, an older draft.")
        }
        let journals = Set(db.fetchJournals().map(\.id))
        #expect(journals.contains(JournalDefaults.defaultJournalId))
        if version >= 11 {
            #expect(journals.contains("fx-work"))
            #expect(archived.journalId == "fx-work")
        } else {
            #expect(archived.journalId == JournalDefaults.defaultJournalId, "V11 backfills the default notebook")
        }
        #expect(visible.journalId == JournalDefaults.defaultJournalId)
        let metricIds = Set(db.fetchMetrics().map(\.id))
        #expect(metricIds.isSuperset(of: [CheckinMetric.sleepId, CheckinMetric.energyId, CheckinMetric.stressId]))
        if version >= 12 {
            let values = db.fetchCheckinValues()
            #expect(values.contains(CheckinValue(day: "2026-09-23", metricId: CheckinMetric.sleepId, value: 7.5)))
            #expect(db.fetchHabits().map(\.id) == ["fx-habit"])
            #expect(db.fetchHabitLog()["fx-habit"] == ["2026-09-23"])
        }

        // An upgrade first takes a safety snapshot of the old journal.
        if version < DatabaseManager.currentSchemaVersion {
            #expect(!db.listBackups().isEmpty, "no pre-migration snapshot")
        }
    }

    @Test("a migrated journal reopens cleanly (migrations are idempotent)", arguments: [9, 12])
    func reopenAfterMigration(version: Int) throws {
        let dir = Self.makeDir("reopen-v\(version)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("omega_journal.sqlite3").path
        let attachments = dir.appendingPathComponent("attachments").path
        try Self.materialize(version, at: path)
        do {
            let first = DatabaseManager(databasePath: path, attachmentsPath: attachments)
            #expect(first.schemaVersion == DatabaseManager.currentSchemaVersion)
            first.closeConnection()
        }
        let again = DatabaseManager(databasePath: path, attachmentsPath: attachments)
        defer { again.closeConnection() }
        #expect(!again.isReadOnly)
        #expect(again.schemaVersion == DatabaseManager.currentSchemaVersion)
        #expect(again.fetchEntry(id: "fx-hidden")?.body == "Words only the owner should read.")
        #expect(again.scalarIntForTesting("SELECT COUNT(*) FROM entries;") == 5)
    }
}
