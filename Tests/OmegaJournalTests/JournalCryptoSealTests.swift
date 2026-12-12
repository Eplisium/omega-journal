import CryptoKit
import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// One sealing implementation and one registry of encrypted columns (data #6).
@MainActor
@Suite("Journal crypto seal and registry", .serialized)
struct JournalCryptoSealTests {
    @Test("seal/open keep the AES-GCM combined format byte-compatible")
    func sealFormatIsUnchanged() throws {
        let key = SymmetricKey(size: .bits256)
        let plain = Data("a private line".utf8)
        let sealed = try JournalCrypto.seal(plain, key: key)
        // nonce (12) + ciphertext + tag (16), no associated data.
        #expect(sealed.count == 12 + plain.count + 16)
        #expect(try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key) == plain)
        let legacy = try #require(try AES.GCM.seal(plain, using: key).combined)
        #expect(try JournalCrypto.open(legacy, key: key) == plain)
        #expect(try JournalCrypto.decryptString(sealed, using: key) == "a private line")
        #expect(throws: (any Error).self) { try JournalCrypto.open(sealed, key: SymmetricKey(size: .bits256)) }
    }

    @Test("reseal moves a value from one key to another")
    func resealSwitchesKeys() throws {
        let (a, b) = (SymmetricKey(size: .bits256), SymmetricKey(size: .bits256))
        let sealed = try JournalCrypto.seal(Data("x".utf8), key: a)
        let moved = try JournalCrypto.reseal(sealed, from: a, to: b)
        #expect(try JournalCrypto.open(moved, key: b) == Data("x".utf8))
        #expect(throws: (any Error).self) { try JournalCrypto.open(moved, key: a) }
        #expect(throws: (any Error).self) { try JournalCrypto.reseal(sealed, from: b, to: a) }
    }

    @Test("the registry covers every sealed BLOB column of a current journal")
    func registryCoversSchema() {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(JournalCrypto.encryptedColumns == [
            EncryptedColumn(table: "entries", column: "body_enc"),
            EncryptedColumn(table: "entry_revisions", column: "body_enc"),
        ])
        let tables = db.query("SELECT name FROM sqlite_master WHERE type = 'table';") { $0.optionalText(0) } ?? []
        var sealedColumns: [EncryptedColumn] = []
        for table in tables {
            for column in db.columnNames(table) where column.hasSuffix("_enc") {
                sealedColumns.append(EncryptedColumn(table: table, column: column))
            }
        }
        #expect(Set(sealedColumns.map { "\($0.table).\($0.column)" })
                == Set(JournalCrypto.encryptedColumns.map { "\($0.table).\($0.column)" }))
    }

    @Test("the mint guard also counts version history and sealed settings (only stricter)")
    func hasEncryptedRowsCountsEveryRegistryEntry() {
        // Empty and plaintext-only journals still answer "no": first launch can mint.
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.hasEncryptedRows() == false)
        db.setSetting("plain", value: "not sealed")
        #expect(db.hasEncryptedRows() == false)

        // Only revisions hold ciphertext (bodies not yet converted): was "no".
        var entry = JournalEntry.new()
        entry.body = "history"
        db.saveEntry(entry)
        db.importRevision(entryId: entry.id, title: "", body: "older", createdAt: Date(timeIntervalSince1970: 1_000), isAuto: false)
        #expect(db.exec("UPDATE entries SET body_enc = NULL, body = 'history';"))
        #expect(db.scalarIntForTesting("SELECT COUNT(*) FROM entries WHERE body_enc IS NOT NULL;") == 0)
        #expect(db.hasEncryptedRows() == true)

        // Only an enc1: setting holds ciphertext: was "no".
        let (root2, db2) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root2) }
        db2.setSetting("recent", value: DatabaseManager.encryptedSettingPrefix + "AAAA")
        #expect(db2.hasEncryptedRows() == true)
    }

    @Test("rekeyDatabase re-seals every registry column and sealed setting")
    func rekeyFollowsRegistry() throws {
        let root = DataSafetyTests.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("rk.sqlite3").path
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let (a, b) = (SymmetricKey(size: .bits256), SymmetricKey(size: .bits256))
        let body = try JournalCrypto.seal(Data("body".utf8), key: a)
        let rev = try JournalCrypto.seal(Data("rev".utf8), key: a)
        let setting = DatabaseManager.encryptedSettingPrefix + (try JournalCrypto.seal(Data("s".utf8), key: a)).base64EncodedString()
        let db = DatabaseManager(databasePath: path, attachmentsPath: root.appendingPathComponent("att").path)
        #expect(db.exec("INSERT INTO entries (id, title, body_enc, created_at, updated_at) VALUES ('e1', '', X'\(body.hex)', 0, 0);"))
        #expect(db.exec("INSERT INTO entry_revisions (id, entry_id, created_at, title, body_enc, word_count, is_auto) VALUES ('r1', 'e1', 0, '', X'\(rev.hex)', 1, 0);"))
        #expect(db.exec("INSERT INTO entries (id, title, body_enc, created_at, updated_at) VALUES ('e2', '', X'00', 0, 0);"))
        db.setSetting("sealed", value: setting)
        #expect(db.closeConnection())

        #expect(try W2DataPortableBackup.rekeyDatabase(at: path, from: a, to: b) == 1)   // e2 can't be opened

        let check = DatabaseManager(databasePath: path, attachmentsPath: root.appendingPathComponent("att").path)
        let newBody = try #require(check.rawBodyEncForTesting(id: "e1"))
        #expect(try JournalCrypto.open(newBody, key: b) == Data("body".utf8))
        let newRev = try #require(check.queryFirst("SELECT body_enc FROM entry_revisions WHERE id = 'r1';") { $0.blob(0) } ?? nil)
        #expect(try JournalCrypto.open(newRev, key: b) == Data("rev".utf8))
        let newSetting = check.getSetting("sealed")
        let blob = try #require(Data(base64Encoded: String(newSetting.dropFirst(DatabaseManager.encryptedSettingPrefix.count))))
        #expect(try JournalCrypto.open(blob, key: b) == Data("s".utf8))
        _ = check.closeConnection()
    }
}

private extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
