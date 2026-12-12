import Foundation
import Testing
import SQLite3
import OmegaJournalCore
@testable import OmegaJournal

/// Query helpers (data #2): NULL-safe columns, a step error part-way is a
/// recorded read failure (never a short list), cached schema probes that a
/// schema change invalidates, and merged scalar/column helpers.
@MainActor
@Suite("Query helpers", .serialized)
struct QueryHelperTests {
    @Test("query maps rows and reads NULL text as empty, never trapping")
    func nullSafeColumns() {
        let (root, _, db) = DataHardeningEnv.tempDB("query-null")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.exec("CREATE TABLE probe (a TEXT, b INTEGER, c BLOB);"))
        #expect(db.exec("INSERT INTO probe VALUES (NULL, 7, NULL), ('x', NULL, X'0102');"))
        let rows = db.query("SELECT a, b, c FROM probe ORDER BY rowid;") { row in
            (row.text(0), row.optionalText(0), row.int(1), row.blob(2))
        }
        #expect(rows?.count == 2)
        #expect(rows?[0].0 == "" && rows?[0].1 == nil && rows?[0].2 == 7 && rows?[0].3 == nil)
        #expect(rows?[1].0 == "x" && rows?[1].3 == Data([1, 2]))
        #expect(db.scalarInt("SELECT COUNT(*) FROM probe;") == 2)
        #expect(db.scalarText("SELECT a FROM probe WHERE a IS NULL;") == "")
        #expect(db.scalarText("SELECT a FROM probe WHERE 0;") == nil)
    }

    @Test("a statement that can't prepare is a recorded failure, not an empty list")
    func prepareFailureIsRecorded() {
        let (root, _, db) = DataHardeningEnv.tempDB("query-prepare")
        defer { try? FileManager.default.removeItem(at: root) }
        let before = db.readFailureCount
        #expect(db.query("SELECT nope FROM nowhere;") { $0.text(0) } == nil)
        #expect(db.readFailureCount == before + 1)
        #expect(db.query("SELECT nope FROM nowhere;", recordFailure: false) { $0.text(0) } == nil)
        #expect(db.readFailureCount == before + 1)
    }

    @Test("a step that fails part-way returns nil, not the rows read so far")
    func midListStepErrorIsNotPartial() {
        let (root, _, db) = DataHardeningEnv.tempDB("query-midlist")
        defer { try? FileManager.default.removeItem(at: root) }
        // json('...') on the third row raises "malformed JSON" during the step.
        #expect(db.exec("CREATE TABLE probe (n INTEGER, j TEXT);"))
        #expect(db.exec("INSERT INTO probe VALUES (1, '1'), (2, '2'), (3, '{bad');"))
        let before = db.readFailureCount
        let rows = db.query("SELECT n, json(j) FROM probe ORDER BY n;") { $0.int(0) }
        #expect(rows == nil)
        #expect(db.readFailureCount == before + 1)
    }

    @Test("allTagNames flags a failed read instead of returning a silent empty list")
    func listReadFailureIsFlagged() {
        let (root, _, db) = DataHardeningEnv.tempDB("query-tags")
        defer { try? FileManager.default.removeItem(at: root) }
        var e = JournalEntry.new()
        e.tags = ["one"]
        db.saveEntry(e)
        #expect(db.allTagNames() == ["one"])
        db.sabotageTableForTesting("tags")
        let before = db.readFailureCount
        #expect(db.allTagNames().isEmpty)
        #expect(db.readFailureCount > before)
        db.restoreTableForTesting("tags")
        #expect(db.allTagNames() == ["one"])
    }

    @Test("fetchJournals flags a read that fails part-way (was a silent short list)")
    func journalsPartialReadIsFlagged() throws {
        let (root, _, db) = DataHardeningEnv.tempDB("query-journals")
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try #require(db.createJournal(name: "Second"))
        #expect(db.fetchJournals().count == 2)
        // A TEMP view shadows the table for unqualified reads; json() raises a
        // step error on the second row only.
        #expect(db.exec("""
            CREATE TEMP VIEW journals AS
            SELECT id, name, CASE WHEN sort_order = 0 THEN color ELSE json('{bad') END AS color, sort_order, created_at
            FROM main.journals;
            """))
        let before = db.readFailureCount
        _ = db.fetchJournals()
        #expect(db.readFailureCount > before)
        #expect(db.exec("DROP VIEW temp.journals;"))
        #expect(db.fetchJournals().count == 2)
    }

    @Test("schema probes are cached and invalidated by DDL")
    func schemaFactsInvalidate() {
        let (root, _, db) = DataHardeningEnv.tempDB("query-schema")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.tableExists("entries"))
        #expect(db.schemaFacts.tables["entries"] == true)
        #expect(!db.tableExists("later_table"))
        #expect(db.exec("CREATE TABLE later_table (a TEXT);"))
        #expect(db.tableExists("later_table"))
        #expect(db.columnNames("later_table") == ["a"])
        #expect(db.exec("ALTER TABLE later_table ADD COLUMN b TEXT;"))
        #expect(db.columnNames("later_table") == ["a", "b"])
        #expect(db.columnExists("later_table", "b"))
        #expect(db.exec("ALTER TABLE later_table RENAME TO later_renamed;"))
        #expect(!db.tableExists("later_table"))
        #expect(db.columnNames("later_table").isEmpty)
    }

    @Test("SchemaFacts recognises schema-changing statements")
    func schemaChangeDetection() {
        #expect(SchemaFacts.isSchemaChange("CREATE TABLE x (a);"))
        #expect(SchemaFacts.isSchemaChange("\n   alter table x add column b;"))
        #expect(SchemaFacts.isSchemaChange("DROP INDEX i;"))
        #expect(!SchemaFacts.isSchemaChange("INSERT INTO x VALUES (1);"))
        #expect(!SchemaFacts.isSchemaChange("PRAGMA foreign_keys=ON;"))
    }

    @Test("emptyTrash and purgeExpiredTrash report whether they worked")
    func trashOperationsReport() {
        let (root, _, db) = DataHardeningEnv.tempDB("query-trash")
        defer { try? FileManager.default.removeItem(at: root) }
        var e = JournalEntry.new()
        e.deletedAt = Date()
        db.saveEntry(e)
        #expect(db.purgeExpiredTrash())
        #expect(db.fetchEntry(id: e.id) != nil)   // not expired yet
        #expect(db.emptyTrash())
        #expect(db.fetchEntry(id: e.id) == nil)
        db.sabotageTableForTesting("entries")
        #expect(!db.emptyTrash())
        #expect(!db.purgeExpiredTrash())
        db.restoreTableForTesting("entries")
    }
}
