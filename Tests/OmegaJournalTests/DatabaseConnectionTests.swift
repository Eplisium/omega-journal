import Foundation
import SQLite3
import Testing
import OmegaJournalCore
@testable import OmegaJournal

// `DatabaseManager` is a facade over one `DatabaseConnection` shared by thin
// repositories. These pin the invariants that make the split safe: every
// repository writes through the same transaction, closing the connection
// finalizes every statement any of them cached, and the write generation the
// widget memo keys on moves exactly when something was written.

@Suite("Database connection shared by repositories", .serialized)
@MainActor
struct DatabaseConnectionTests {
    init() { TestSharedEnvironment.pin() }

    private func entry(_ title: String) -> JournalEntry {
        var e = JournalEntry.new()
        e.title = title
        e.body = "body of \(title)"
        return e
    }

    /// SQL of the statements the app prepared that are alive on `handle`
    /// (prepared and not finalized); SQLite's own internal statements, which
    /// always name a schema (`'main'.…`), are left out.
    private func appStatements(_ handle: OpaquePointer?) -> [String] {
        var out: [String] = []
        var stmt = sqlite3_next_stmt(handle, nil)
        while let current = stmt {
            let sql = sqlite3_sql(current).map { String(cString: $0) } ?? ""
            if !sql.contains("'main'") { out.append(sql) }
            stmt = sqlite3_next_stmt(handle, current)
        }
        return out
    }

    @Test("a failure in one repository rolls back the other repositories' writes in the same transaction")
    func oneTransactionAcrossRepositories() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        db.onError = { _ in }
        let target = entry("Target")
        #expect(db.saveEntry(target))
        // Every write to `entries` fails from here on.
        #expect(db.exec("CREATE TEMP TRIGGER no_entry_updates BEFORE UPDATE ON entries BEGIN SELECT RAISE(ABORT, 'injected'); END;"))

        // Separately constructed repositories, one connection.
        let checkins = CheckinRepository(connection: db.connection)
        let settings = SettingsStore(connection: db.connection)
        let templates = TemplateRepository(connection: db.connection)
        let entries = EntryRepository(connection: db.connection)

        db.beginTransaction()
        let habit = checkins.addHabit(name: "Rolled back habit")
        #expect(habit != nil)
        #expect(settings.setSetting("connectionTestKey", value: "written"))
        let template = EntryTemplate(name: "Rolled back template", body: "", sortOrder: 99)
        #expect(templates.saveTemplate(template))
        #expect(db.transactionDepth == 1, "repositories see the facade's open transaction")
        #expect(!entries.trashEntry(id: target.id), "the injected failure")
        #expect(!db.endTransaction(), "one failure rolls back the whole transaction")

        #expect(checkins.fetchHabits().isEmpty)
        #expect(db.getSetting("connectionTestKey", defaultValue: "absent") == "absent")
        #expect(!db.templates().contains { $0.id == template.id })
        #expect(db.fetchEntry(id: target.id)?.deletedAt == nil)
        #expect(db.transactionDepth == 0)
    }

    @Test("the same writes commit together when nothing fails")
    func commitAcrossRepositories() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = entry("Target")
        #expect(db.saveEntry(target))

        let ok = db.inTransaction {
            db.checkins.addHabit(name: "Kept habit")
            db.settingsStore.setSetting("connectionTestKey", value: "written")
            db.entryRepository.trashEntry(id: target.id)
            // A nested transaction from a repository joins the outer one.
            #expect(db.tagRepository.renameTag(from: "missing", to: "still-missing") == false)
        }
        // The nested rename found no tag row and flagged the outer transaction.
        #expect(!ok)
        #expect(db.checkins.fetchHabits().isEmpty)

        let clean = db.inTransaction {
            db.checkins.addHabit(name: "Kept habit")
            db.settingsStore.setSetting("connectionTestKey", value: "written")
            db.entryRepository.trashEntry(id: target.id)
        }
        #expect(clean)
        #expect(db.checkins.fetchHabits().map(\.name) == ["Kept habit"])
        #expect(db.getSetting("connectionTestKey") == "written")
        #expect(db.fetchEntry(id: target.id)?.deletedAt != nil)
    }

    @Test("closeConnection finalizes every statement any repository cached")
    func closeFinalizesEveryCachedStatement() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        var e = entry("Cached")
        e.tags = ["one", "two"]
        // Entry save (facade) + tag sync (TagRepository) + FTS (SearchIndex)
        // all check statements out of the one cache.
        #expect(db.saveEntry(e))
        #expect(db.fetchEntry(id: e.id)?.tags == ["one", "two"])
        #expect(db.fetchTagsForEntry(e.id) == ["one", "two"])
        #expect(db.writeGeneration() != nil)   // caches PRAGMA data_version
        let cached = db.statementCache
        #expect(cached.keys.contains { $0.contains("entry_tags") }, "TagRepository statements share the cache")
        #expect(cached.keys.contains { $0.contains("entries_fts") }, "SearchIndex statements share the cache")
        #expect(cached.keys.contains("PRAGMA data_version;"))
        let handle = try #require(db.db)
        // Between calls the only statements alive are the cached ones (plus
        // the ones SQLite's FTS5 module keeps for itself, all on 'main'.*
        // shadow tables and finalized by sqlite3_close).
        #expect(appStatements(handle).count == cached.count, "\(appStatements(handle))")

        #expect(db.closeConnection(), "sqlite3_close succeeds only once every statement is finalized")
        #expect(db.db == nil)
        #expect(db.statementCache.isEmpty)
        #expect(db.statementsInUse.isEmpty)
        #expect(db.writeGeneration() == nil)
    }

    @Test("writeGeneration moves on every write and reopen, and only then")
    func writeGenerationTracksWrites() throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try #require(db.writeGeneration())
        #expect(db.writeGeneration() == first, "reads alone never move it")
        _ = db.fetchAllEntries()
        #expect(db.writeGeneration() == first)

        #expect(db.saveEntry(entry("Moves it")))
        let afterSave = try #require(db.writeGeneration())
        #expect(afterSave != first)

        // A commit from another connection moves it too.
        DataSafetyTests.run(db.dbPath, "INSERT INTO settings (key, value) VALUES ('external', '1');")
        let afterExternal = try #require(db.writeGeneration())
        #expect(afterExternal != afterSave)

        // Reopening (restore/import) is a different file as far as memos go.
        #expect(db.closeConnection())
        db.openDatabase()
        let reopened = try #require(db.writeGeneration())
        #expect(reopened != afterExternal)
    }
}
