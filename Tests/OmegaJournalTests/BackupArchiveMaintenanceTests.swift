import Foundation
import Testing
import SQLite3
import CryptoKit
import OmegaJournalCore
@testable import OmegaJournal

// Wave 2 / data track: portable backups, complete archive, tiered retention,
// honest partial results, no plaintext copies, restore safety, deferred
// maintenance, SQLite tuning, bounded body cache, encrypted settings.

enum DataTestEnv {
    static func tempDB(_ label: String, defers: Bool = false) -> (root: URL, db: DatabaseManager) {
        let root = StorageTestEnv.tempDir("w2data-\(label)")
        let db = DatabaseManager(databasePath: root.appendingPathComponent("omega_journal.sqlite3").path,
                                 attachmentsPath: root.appendingPathComponent("attachments").path,
                                 defersMaintenance: defers)
        return (root, db)
    }

    static func entry(_ title: String, _ body: String, journal: String? = nil) -> JournalEntry {
        var e = JournalEntry.new()
        e.title = title
        e.body = body
        if let journal { e.journalId = journal }
        return e
    }

    static func files(_ dir: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    }

    static func query(_ db: DatabaseManager, _ sql: String) -> [String] {
        guard let stmt = try? db.prepare(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "")
        }
        return out
    }

    /// A small PBKDF2 cost keeps the suite fast; the format records it.
    static let fastIterations: UInt32 = 1_000
}

// MARK: - Retention (pure)

@Suite("Tiered backup retention")
struct BackupRetentionTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    @Test("keeps newest of 7 days, 4 weeks and 12 months; drops the rest")
    func tiers() {
        // 400 consecutive days, one backup a day (plus a second one on the newest day).
        var items: [(id: Int, date: Date)] = (0..<400).map { (id: $0, date: date(2026, 1, 1).addingTimeInterval(Double($0) * 86_400)) }
        items.append((id: 1000, date: items[399].date.addingTimeInterval(60)))
        let keep = BackupRetention.keep(items, calendar: cal)
        // Newest 7 days: the later of the two newest-day backups, then 393...398.
        #expect(keep.contains(1000) && !keep.contains(399))
        for d in 393...398 { #expect(keep.contains(d)) }
        #expect(keep.count <= 7 + 4 + 12)
        #expect(keep.count >= 12)
        // The end of a month ~11 months back survives as a monthly (2026-03-31).
        #expect(keep.contains(89))
        #expect(!keep.contains(100))
    }

    @Test("counts days that have a backup: a Mac left off for months keeps its last 7")
    func gapsKeepHistory() {
        // Jan 1–7, then the Mac is off until Sep 1: the 7 newest backup days are
        // Sep 1 + Jan 2–7 (calendar-day counting would have kept only Sep 1).
        let items: [(id: Int, date: Date)] = (0..<7).map { (id: $0, date: date(2026, 1, 1 + $0)) }
        let keep = BackupRetention.keep(items + [(id: 99, date: date(2026, 9, 1))], calendar: cal)
        #expect(keep.isSuperset(of: [99, 1, 2, 3, 4, 5, 6]))
        #expect(keep.count == 7)
    }

    @Test("manual 'Back up now' files never push the daily history out")
    func manualBucket() throws {
        let (root, db) = DataTestEnv.tempDB("manual")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.saveEntry(DataTestEnv.entry("t", "b")))
        let dailyBefore = db.listBackups().filter { $0.lastPathComponent.hasPrefix(DatabaseManager.dailyBackupPrefix) }
        #expect(!dailyBefore.isEmpty)
        for i in 0..<12 {
            #expect(db.manualBackup(now: Date().addingTimeInterval(Double(i))) != nil)
        }
        let all = db.listBackups()
        let manual = all.filter { $0.lastPathComponent.hasPrefix(DatabaseManager.manualBackupPrefix) }
        let daily = all.filter { $0.lastPathComponent.hasPrefix(DatabaseManager.dailyBackupPrefix) }
        #expect(manual.count == BackupRetention.manualToKeep)
        #expect(Set(daily) == Set(dailyBefore))
        #expect(db.backupInfos().contains { $0.kind == "Manual backup" })
        // backupNow() is the manual kind.
        let now = try #require(db.backupNow())
        #expect(now.lastPathComponent.hasPrefix(DatabaseManager.manualBackupPrefix))
    }
}

// MARK: - No plaintext copies, restore safety

@Suite("Backups never leave plaintext; restore is safe", .serialized)
@MainActor
struct BackupSafetyTests {

    @Test("snapshots go through memory: every file under backups/ is sealed, never a SQLite file")
    func noPlaintextSnapshot() throws {
        let (root, db) = DataTestEnv.tempDB("sealed")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.saveEntry(DataTestEnv.entry("Secret", "the plaintext must not land")))
        let url = try #require(db.backupNow())
        let raw = try Data(contentsOf: url)
        #expect(!DatabaseSnapshot.isPlaintextDatabase(raw))
        for name in DataTestEnv.files(db.backupsDirectory) {
            #expect(!DatabaseSnapshot.fileIsPlaintextDatabase(at: db.backupsDirectory.appendingPathComponent(name)), "\(name)")
            #expect(!name.hasSuffix("-journal") && !name.hasSuffix("-wal"))
        }
        // The decrypted image is a complete, compacted journal.
        let image = try JournalCrypto.decrypt(raw)
        #expect(DatabaseSnapshot.isPlaintextDatabase(image))
        #expect(try DatabaseManager.verifyDatabaseImage(image).entryCount == 1)
        // VACUUM INTO outside DatabaseSnapshot.swift is a SwiftLint error (vacuum_into_outside_snapshot).
    }

    @Test("a stray plaintext copy is sealed on launch, never listed, and refused by restore")
    func strayPlaintextSealedAndRefused() throws {
        let (root, db) = DataTestEnv.tempDB("stray")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.saveEntry(DataTestEnv.entry("Kept", "stray body")))
        let stray = db.backupsDirectory.appendingPathComponent("omega_journal_2020-01-01_00-00-00.sqlite3")
        // What an older build left behind: a plain VACUUM INTO copy.
        try DatabaseSnapshot.compactedImage(ofDatabaseAt: db.dbPath).write(to: stray)
        let raw = try Data(contentsOf: stray)
        #expect(DatabaseSnapshot.isPlaintextDatabase(raw))
        #expect(!db.listBackups().map(\.lastPathComponent).contains(stray.lastPathComponent))
        #expect(throws: DatabaseManager.RestoreError.self) { try db.restoreBackup(from: stray) }
        #expect(db.fetchEntry(id: db.fetchAllEntriesForExport()[0].id)?.title == "Kept")

        // Old enough to be a crash leftover → sealed in place.
        let old = Date().addingTimeInterval(DatabaseManager.stagingLeftoverMinimumAge + 60)
        let sealed = db.sealStrayPlaintextBackups(now: old)
        #expect(sealed == [stray.lastPathComponent])
        #expect(!DatabaseSnapshot.fileIsPlaintextDatabase(at: stray))
        #expect(db.listBackups().map(\.lastPathComponent).contains(stray.lastPathComponent))
        #expect(try db.verifyBackup(at: stray).entryCount == 1)
    }

    @Test("restore is refused — live -wal intact — when the connection can't really close")
    func restoreAbortsWhenCloseFails() throws {
        let (root, db) = DataTestEnv.tempDB("busyclose")
        defer { try? FileManager.default.removeItem(at: root) }
        let first = DataTestEnv.entry("Before backup", "one")
        #expect(db.saveEntry(first))
        let backup = try #require(db.backupNow())
        let later = DataTestEnv.entry("After backup", "two — only in the WAL")
        #expect(db.saveEntry(later))

        // An unfinalized statement keeps sqlite3_close from closing.
        var stmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(db.db, "SELECT id FROM entries;", -1, &stmt, nil) == SQLITE_OK)
        _ = sqlite3_step(stmt)
        #expect(db.closeConnection() == false)
        #expect(db.db != nil)
        #expect(throws: DatabaseManager.RestoreError.self) { try db.restoreBackup(from: backup) }
        sqlite3_finalize(stmt)

        // Nothing was lost: the later entry (WAL-only before) is still here.
        #expect(db.fetchEntry(id: later.id)?.title == "After backup")
        // And once nothing holds it, the restore goes through.
        try db.restoreBackup(from: backup)
        #expect(db.fetchEntry(id: later.id) == nil)
        #expect(db.fetchEntry(id: first.id)?.title == "Before backup")
    }

    @Test("closeConnection checkpoints the WAL into the database file")
    func closeCheckpoints() throws {
        let (root, db) = DataTestEnv.tempDB("checkpoint")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.saveEntry(DataTestEnv.entry("w", "x")))
        #expect(db.closeConnection(requireCheckpoint: true))
        let wal = (try? FileManager.default.attributesOfItem(atPath: db.dbPath + "-wal")[.size] as? Int) ?? 0
        #expect(wal == 0)
        db.openDatabase()
        #expect(db.fetchAllEntriesForExport().count == 1)
    }
}

// MARK: - Portable backups

@Suite("Portable backups (.ojbackup)", .serialized)
@MainActor
struct PortableBackupTests {

    func seeded(_ label: String) throws -> (root: URL, db: DatabaseManager, entry: JournalEntry, attachment: OmegaJournal.Attachment) {
        let (root, db) = DataTestEnv.tempDB(label)
        var e = DataTestEnv.entry("Portable", "travels with its photo")
        #expect(db.saveEntry(e))
        let att = try #require(db.saveAttachment(entryId: e.id, data: Data("PNGDATA".utf8), filename: "photo.png", mimeType: "image/png"))
        e.body += " and a second version"
        _ = db.snapshotRevision(of: e, isAuto: false)
        #expect(db.saveEntry(e))
        _ = db.createJournal(name: "Travel")
        #expect(db.setEncryptedSetting("recentSearchesProbe", value: "secret query"))
        return (root, db, e, att)
    }

    @Test("round-trip into a fresh journal brings entries, history and attachments")
    func roundTrip() async throws {
        let (rootA, a, e, att) = try seeded("portable-a")
        defer { try? FileManager.default.removeItem(at: rootA) }
        let file = rootA.appendingPathComponent("j.ojbackup")
        let manifest = try await a.createPortableBackup(to: file, passphrase: "correct horse", iterations: DataTestEnv.fastIterations)
        #expect(manifest.entryCount == 1 && manifest.attachmentCount == 1 && manifest.missingAttachments == 0)
        let sealed = try Data(contentsOf: file)
        #expect(PassphraseVault.isVault(sealed))
        #expect(sealed.range(of: Data("travels with its photo".utf8)) == nil)

        let (rootB, b) = DataTestEnv.tempDB("portable-b")
        defer { try? FileManager.default.removeItem(at: rootB) }
        let report = try b.restorePortableBackup(sealed, passphrase: "correct horse")
        #expect(report.entries == 1 && report.attachmentsRestored == 1 && report.attachmentsFailed == 0)
        let restored = try #require(b.fetchEntry(id: e.id))
        #expect(restored.body == e.body)
        #expect(b.readAttachmentData(att) == Data("PNGDATA".utf8))
        #expect(!b.revisions(entryId: e.id).isEmpty)
        #expect(b.fetchJournals().contains { $0.name == "Travel" })
        #expect(b.encryptedSetting("recentSearchesProbe") == "secret query")
    }

    @Test("a backup from another Mac (different journal key) is re-sealed with this Mac's key")
    func crossKeyRestore() throws {
        let (rootA, a, e, att) = try seeded("portable-xkey")
        defer { try? FileManager.default.removeItem(at: rootA) }
        let localKey = try JournalCrypto.key()
        let otherKey = SymmetricKey(size: .bits256)
        // Simulate the other Mac: same journal, everything sealed with otherKey.
        let srcDir = rootA.appendingPathComponent("other-mac", isDirectory: true)
        let srcAttachments = srcDir.appendingPathComponent("attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: srcAttachments, withIntermediateDirectories: true)
        let srcPath = srcDir.appendingPathComponent("j.sqlite3").path
        try DatabaseSnapshot.compactedImage(ofDatabaseAt: a.dbPath).write(to: URL(fileURLWithPath: srcPath))
        #expect(try PortableBackup.rekeyDatabase(at: srcPath, from: localKey, to: otherKey) == 0)
        let attURL = try #require(DatabaseManager.attachmentFileURL(in: srcAttachments.path, id: att.id, filename: att.filename))
        try FileManager.default.createDirectory(at: attURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AES.GCM.seal(Data("PNGDATA".utf8), using: otherKey).combined!.write(to: attURL)
        let made = try PortableBackup.make(dbPath: srcPath, attachmentsDir: srcAttachments.path, key: otherKey,
                                                 passphrase: "pass phrase", appVersion: "test", iterations: DataTestEnv.fastIterations)
        #expect(made.manifest.attachmentCount == 1)

        let (rootB, b) = DataTestEnv.tempDB("portable-xkey-b")
        defer { try? FileManager.default.removeItem(at: rootB) }
        let report = try b.restorePortableBackup(made.data, passphrase: "pass phrase")
        #expect(report.rekeyed && report.unreadableValues == 0 && report.attachmentsRestored == 1)
        #expect(b.fetchEntry(id: e.id)?.body == e.body)
        #expect(!b.isEntryUnreadable(e.id))
        #expect(b.readAttachmentData(att) == Data("PNGDATA".utf8))
        let rev = try #require(b.revisions(entryId: e.id).first)
        #expect(b.revisionBody(id: rev.id) != nil)
        #expect(b.encryptedSetting("recentSearchesProbe") == "secret query")
    }

    @Test("wrong passphrase and damaged files are refused without touching the live journal")
    func refusals() async throws {
        let (rootA, a, _, _) = try seeded("portable-refuse")
        defer { try? FileManager.default.removeItem(at: rootA) }
        let file = rootA.appendingPathComponent("j.ojbackup")
        _ = try await a.createPortableBackup(to: file, passphrase: "right one", iterations: DataTestEnv.fastIterations)
        let sealed = try Data(contentsOf: file)

        let (rootB, b) = DataTestEnv.tempDB("portable-refuse-b")
        defer { try? FileManager.default.removeItem(at: rootB) }
        let mine = DataTestEnv.entry("Mine", "must survive")
        #expect(b.saveEntry(mine))
        let backupsBefore = b.listBackups()

        #expect(throws: PassphraseVault.VaultError.wrongPassphraseOrCorrupt) {
            try b.restorePortableBackup(sealed, passphrase: "wrong one")
        }
        var damaged = sealed
        damaged[damaged.count / 2] ^= 0xFF
        #expect(throws: PassphraseVault.VaultError.wrongPassphraseOrCorrupt) {
            try b.restorePortableBackup(damaged, passphrase: "right one")
        }
        #expect(throws: PortableBackup.PortableError.notPortableBackup) {
            try b.restorePortableBackup(Data("not a backup".utf8), passphrase: "right one")
        }
        // A well-sealed payload with a broken database is refused before any swap.
        var contents = try PortableBackup.open(sealed, passphrase: "right one")
        contents.database = Data(repeating: 0x42, count: 4096)
        let junk = try PassphraseVault.seal(try PortableBackup.encode(contents), passphrase: "right one",
                                            iterations: DataTestEnv.fastIterations)
        #expect(throws: DatabaseManager.RestoreError.self) { try b.restorePortableBackup(junk, passphrase: "right one") }
        // Truncated payload.
        let short = try PassphraseVault.seal(try PortableBackup.encode(contents).prefix(40), passphrase: "p",
                                             iterations: DataTestEnv.fastIterations)
        #expect(throws: PortableBackup.PortableError.self) { try b.restorePortableBackup(short, passphrase: "p") }

        #expect(b.fetchEntry(id: mine.id)?.body == "must survive")
        #expect(b.listBackups() == backupsBefore) // no "before restore" snapshot was even needed
    }

    @Test("an .ojenc export opened as a portable backup gets a pointer to the right importer")
    func encryptedExportIsNotABackup() throws {
        let (root, db) = DataTestEnv.tempDB("portable-ojenc")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.saveEntry(DataTestEnv.entry("x", "y")))
        let ojenc = try PassphraseVault.seal(try ExportManager.jsonData(db.fetchAllEntriesForExport(), db: db),
                                             passphrase: "pw", iterations: DataTestEnv.fastIterations)
        #expect(throws: PortableBackup.PortableError.encryptedExport) { try db.restorePortableBackup(ojenc, passphrase: "pw") }
    }
}

// MARK: - Complete archive + honest results

@Suite("Complete archive export and honest import/export", .serialized)
@MainActor
struct JournalArchiveTests {

    @Test("v7 archive carries notebooks, templates, check-ins, habits, tag colours and settings; import is idempotent")
    func archiveRoundTrip() throws {
        let (rootA, a) = DataTestEnv.tempDB("archive-a")
        defer { try? FileManager.default.removeItem(at: rootA) }
        let travel = try #require(a.createJournal(name: "Travel"))
        var e = DataTestEnv.entry("Trip", "body", journal: travel.id)
        e.tags = ["places/rome"]
        #expect(a.saveEntry(e))
        #expect(a.setTagColor("places/rome", hex: "#FF0000"))
        #expect(a.saveTemplate(EntryTemplate(name: "W2 Template", body: "Prompt")))
        let metric = try #require(a.addMetric(name: "Energy", kind: .scale, unit: ""))
        #expect(a.setCheckinValue(day: "2026-11-01", metricId: metric.id, value: 4))
        let habit = try #require(a.addHabit(name: "Walk"))
        #expect(a.setHabitDone(habitId: habit.id, day: "2026-11-01", done: true))
        #expect(a.setSetting("w2PortableProbe", value: "kept"))
        #expect(a.setSetting(RecentSearches.settingKey, value: "private query"))
        #expect(a.setSetting(DatabaseManager.backupFolderKey, value: "/Volumes/Disk"))

        let (data, report) = try ExportManager.fullArchiveData(a.fetchAllEntriesForExport(), db: a)
        #expect(report.isComplete && report.exported == 1 && report.archiveRows > 0)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("\"formatVersion\" : 7") || text.contains("\"formatVersion\":7"))
        #expect(!text.contains("private query") && !text.contains("/Volumes/Disk"))

        let (rootB, b) = DataTestEnv.tempDB("archive-b")
        defer { try? FileManager.default.removeItem(at: rootB) }
        let vm = JournalViewModel(database: b)
        let first = vm.importArchive(data: data, toast: false)
        #expect(first.failure == nil && first.added == 1 && first.archive.failed == 0)
        #expect(b.fetchJournals().contains { $0.id == travel.id && $0.name == "Travel" })
        #expect(b.fetchEntry(id: e.id)?.journalId == travel.id)
        #expect(b.templates().contains { $0.name == "W2 Template" })
        #expect(b.fetchMetrics().contains { $0.id == metric.id })
        #expect(b.fetchCheckinValues().contains { $0.metricId == metric.id && $0.value == 4 })
        #expect(b.fetchHabitLog()[habit.id]?.contains("2026-11-01") == true)
        #expect(b.tagColors()["places/rome"] != nil)
        #expect(b.getSetting("w2PortableProbe") == "kept")
        #expect(b.getSetting(RecentSearches.settingKey).isEmpty)

        let second = vm.importArchive(data: data, toast: false)
        #expect(second.added == 0 && second.alreadyPresent == 1 && second.otherItemsAdded == 0)
        #expect(second.summary.hasPrefix("Nothing new to import"))
    }

    @Test("a v6 file without an archive section still imports")
    func olderFileImports() throws {
        let (rootA, a) = DataTestEnv.tempDB("archive-v6")
        defer { try? FileManager.default.removeItem(at: rootA) }
        let e = DataTestEnv.entry("Old", "format")
        #expect(a.saveEntry(e))
        var json = try #require(try JSONSerialization.jsonObject(with: try ExportManager.jsonData([e], db: a)) as? [String: Any])
        json["formatVersion"] = 6
        json.removeValue(forKey: "archive")
        let v6 = try JSONSerialization.data(withJSONObject: json)
        let (rootB, b) = DataTestEnv.tempDB("archive-v6-b")
        defer { try? FileManager.default.removeItem(at: rootB) }
        let r = JournalViewModel(database: b).importArchive(data: v6, toast: false)
        #expect(r.added == 1 && r.failure == nil)
    }

    @Test("full export leaves undecryptable bodies out and counts unreadable attachments")
    func honestExport() throws {
        let (root, db) = DataTestEnv.tempDB("honest-export")
        defer { try? FileManager.default.removeItem(at: root) }
        let good = DataTestEnv.entry("Good", "fine")
        let bad = DataTestEnv.entry("Bad", "will be corrupted")
        #expect(db.saveEntry(good) && db.saveEntry(bad))
        let att = try #require(db.saveAttachment(entryId: good.id, data: Data("x".utf8), filename: "a.txt"))
        try FileManager.default.removeItem(at: try #require(db.attachmentFileURL(id: att.id, filename: att.filename)))
        db.corruptBodyForTesting(id: bad.id)
        db.bodyCache.removeAll()
        let entries = db.fetchAllEntriesForExport()
        let (data, report) = try ExportManager.fullArchiveData(entries, db: db)
        #expect(report.requested == 2 && report.exported == 1 && report.undecryptable == 1)
        #expect(report.attachmentsFailed == 1 && !report.isComplete)
        #expect(report.summary == "Exported 1 of 2 entries — 1 couldn't be decrypted, 1 attachment couldn't be read")
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(!text.contains(bad.id))
        var r = ExportReport()
        r.requested = 97; r.exported = 95; r.undecryptable = 2
        #expect(r.summary == "Exported 95 of 97 entries — 2 couldn't be decrypted")
    }

    @Test("import counts attachments that fail to save instead of dropping them")
    func honestImportAttachments() throws {
        let (rootA, a) = DataTestEnv.tempDB("honest-import-a")
        defer { try? FileManager.default.removeItem(at: rootA) }
        let e = DataTestEnv.entry("With file", "b")
        #expect(a.saveEntry(e))
        _ = try #require(a.saveAttachment(entryId: e.id, data: Data("x".utf8), filename: "a.txt"))
        let (data, _) = try ExportManager.fullArchiveData(a.fetchAllEntriesForExport(), db: a)

        let rootB = StorageTestEnv.tempDir("w2data-honest-import-b")
        defer { try? FileManager.default.removeItem(at: rootB) }
        // The attachments "folder" is a plain file, so every attachment write fails.
        let blocked = rootB.appendingPathComponent("attachments")
        try Data("not a folder".utf8).write(to: blocked)
        let b = DatabaseManager(databasePath: rootB.appendingPathComponent("j.sqlite3").path, attachmentsPath: blocked.path)
        let r = JournalViewModel(database: b).importArchive(data: data, toast: false)
        #expect(r.added == 1 && r.attachmentsAdded == 0 && r.attachmentsFailed == 1 && r.hasProblems)
        #expect(r.summary.contains("1 attachment couldn't be saved"))
    }

    @Test("markdown import lands in one transaction and reports unreadable files")
    func markdownTransaction() throws {
        let (root, db) = DataTestEnv.tempDB("md")
        defer { try? FileManager.default.removeItem(at: root) }
        let ok = root.appendingPathComponent("note.md")
        try "# Hello\n\nworld".write(to: ok, atomically: true, encoding: .utf8)
        let bad = root.appendingPathComponent("broken.md")
        try Data([0xFF, 0xFE, 0xFD]).write(to: bad)
        let vm = JournalViewModel(database: db)
        let r = vm.importMarkdownFiles([ok, bad], toast: false)
        #expect(r.added == 1 && r.skipped == ["broken.md"])
        #expect(vm.importMarkdownFiles([ok], toast: false).duplicates == 1)
    }

    @Test("one failing row rolls back the whole import batch (entries land in one transaction)")
    func importBatchRollsBack() throws {
        let (root, db) = DataTestEnv.tempDB("import-rollback")
        defer { try? FileManager.default.removeItem(at: root) }
        let first = DataTestEnv.entry("Imported first", "saved before the failure")
        let second = DataTestEnv.entry("Imported second", "its revision cannot be stored")
        var withHistory = PendingImport(entry: second)
        withHistory.revisions = [ExportManager.JSONRevision(createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                                                            title: "Imported second", body: "older text")]
        // A missing revisions table makes importRevision fail after `first` was written.
        db.sabotageTableForTesting("entry_revisions")
        let outcome = ImportPipeline.run([PendingImport(entry: first), withHistory], into: db, known: [])
        db.restoreTableForTesting("entry_revisions")
        #expect(outcome.failure == .rolledBack)
        #expect(db.fetchEntry(id: first.id) == nil, "the row written before the failure was rolled back")
        #expect(db.fetchEntry(id: second.id) == nil)
        // The same batch goes through once the store works again.
        let retry = ImportPipeline.run([PendingImport(entry: first), withHistory], into: db, known: [])
        #expect(retry.failure == nil)
        #expect(db.fetchEntry(id: first.id) != nil && db.fetchEntry(id: second.id) != nil)
    }
}

// MARK: - Launch deferral, tuning, cache, settings

@Suite("Deferred maintenance, SQLite tuning, bounded cache", .serialized)
@MainActor
struct DatabaseMaintenanceTests {

    @Test("deferred managers open without housekeeping; runDeferredMaintenance is idempotent and backs up off-main")
    func deferred() async throws {
        let (root, db) = DataTestEnv.tempDB("deferred", defers: true)
        defer { db.shutdown(); try? FileManager.default.removeItem(at: root) }
        #expect(!db.maintenanceDone)
        #expect(db.listBackups().isEmpty)
        #expect(db.saveEntry(DataTestEnv.entry("t", "b")))
        db.runDeferredMaintenance()
        #expect(db.maintenanceDone)
        let task = try #require(db.pendingBackupTask)
        #expect(await task.value == true)
        #expect(db.listBackups().count == 1)
        #expect(db.autoBackupTimer != nil)
        db.runDeferredMaintenance() // no second backup
        #expect(await db.autoBackupInBackground() == false)
        #expect(db.listBackups().count == 1)
        db.shutdown()
        #expect(db.db == nil && db.autoBackupTimer == nil)
        db.shutdown() // idempotent
        db.runDeferredMaintenance()
    }

    @Test("non-deferred managers (tests/tools) keep running maintenance synchronously at open")
    func synchronous() throws {
        let (root, db) = DataTestEnv.tempDB("sync")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.maintenanceDone)
        #expect(db.listBackups().count == 1)
        #expect(db.autoBackupTimer == nil)
    }

    @Test("the hourly check takes a new daily backup once the day changes")
    func tick() async throws {
        let (root, db) = DataTestEnv.tempDB("tick")
        defer { try? FileManager.default.removeItem(at: root) }
        let tomorrow = Date().addingTimeInterval(86_400)
        db.autoBackupTick(now: tomorrow)
        #expect(await db.pendingBackupTask?.value == true)
        #expect(db.getSetting("lastBackupDate") == DatabaseManager.backupDayStamp(tomorrow))
        #expect(db.listBackups().count == 2)
    }

    @Test("connection tuning and the list index: the main list reads in index order")
    func tuning() throws {
        let (root, db) = DataTestEnv.tempDB("tuning")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(DataTestEnv.query(db, "PRAGMA temp_store;") == ["2"])
        #expect(DataTestEnv.query(db, "PRAGMA cache_size;") == ["-16000"])
        #expect(DataTestEnv.query(db, "PRAGMA journal_size_limit;") == ["8388608"])
        let indexes = DataTestEnv.query(db, "SELECT name FROM sqlite_master WHERE type='index';")
        #expect(indexes.contains("idx_entries_list") && indexes.contains("idx_entries_journal_list"))
        let sql = "EXPLAIN QUERY PLAN SELECT e.id FROM entries e WHERE \(db.scopeClause(.active)) \(db.orderClause(.dateDesc));"
        guard let stmt = try db.prepare(sql) else { Issue.record("no plan"); return }
        defer { sqlite3_finalize(stmt) }
        var plan: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW { plan.append(String(cString: sqlite3_column_text(stmt, 3))) }
        #expect(plan.joined(separator: " | ").contains("idx_entries_list"))
        #expect(!plan.joined().contains("TEMP B-TREE FOR ORDER BY"))
    }

    @Test("journal filters are bound parameters: odd notebook ids match exactly")
    func boundJournalFilter() throws {
        let (root, db) = DataTestEnv.tempDB("bound")
        defer { try? FileManager.default.removeItem(at: root) }
        let odd = db.ensureJournal(id: "o'brien.2025 %_", name: "Odd")
        #expect(odd == "o'brien.2025 %_")
        var inOdd = DataTestEnv.entry("In odd", "x", journal: odd)
        inOdd.tags = ["oddtag"]
        #expect(db.saveEntry(inOdd))
        #expect(db.saveEntry(DataTestEnv.entry("Elsewhere", "y")))
        let scopes = db.fetchScopes([(scope: .active, sort: .dateDesc)], journalId: odd)
        #expect(scopes[.active]?.map(\.id) == [inOdd.id])
        #expect(db.tagsWithCounts(includeHidden: true, journalId: odd).map(\.tag) == ["oddtag"])
        #expect(!db.journalClause(odd).contains("o'brien"))
        // Splicing quote-doubled values into SQL is a SwiftLint error (sql_quote_doubling).
    }

    @Test("the body cache is bounded: least-recently-used bodies are evicted, reads stay correct")
    func boundedCache() throws {
        let cache = BodyCache(byteBudget: 2_000)
        let derived = DataTestEnv.entry("", "").derived
        for i in 0..<20 {
            cache["e\(i)"] = CachedBody(sealed: Data(repeating: UInt8(i), count: 100), body: String(repeating: "x", count: 100),
                                        derived: derived)
            _ = cache["e0"] // keep e0 hot
        }
        #expect(cache.totalCost <= 2_000)
        #expect(cache.contains("e0") && cache.contains("e19") && !cache.contains("e1"))
        #expect(cache.evictions > 0)

        let (root, db) = DataTestEnv.tempDB("cache")
        defer { try? FileManager.default.removeItem(at: root) }
        db.bodyCache.byteBudget = 4_000
        var ids: [String] = []
        for i in 0..<40 {
            let e = DataTestEnv.entry("E\(i)", "body number \(i) " + String(repeating: "z", count: 200))
            #expect(db.saveEntry(e)); ids.append(e.id)
        }
        let all = db.fetchEntries(ids: ids)
        #expect(db.bodyCache.totalCost <= 4_000)
        #expect(db.bodyCache.count < 40)
        for e in all { #expect(e.body.hasPrefix("body number ")) }
        #expect(db.fetchEntry(id: ids[0])?.body.hasPrefix("body number 0 ") == true)
    }

    @Test("encrypted settings never store their text in the clear; legacy values migrate")
    func encryptedSettings() throws {
        let (root, db) = DataTestEnv.tempDB("encsettings")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.setEncryptedSetting("probe", value: "find my diary"))
        let raw = db.getSetting("probe")
        #expect(raw.hasPrefix(DatabaseManager.encryptedSettingPrefix) && !raw.contains("diary"))
        #expect(db.encryptedSetting("probe") == "find my diary")
        #expect(db.setSetting("legacy", value: "old plain"))
        #expect(db.encryptedSetting("legacy") == "old plain")
        #expect(db.getSetting("legacy").hasPrefix(DatabaseManager.encryptedSettingPrefix))
        #expect(db.encryptedSetting("missing", defaultValue: "d") == "d")
        #expect(!DatabaseManager.isPortableSetting(key: "probe", value: raw))
    }

    @Test("portable backup copy: passphrase rules and summaries")
    func copy() {
        #expect(PortableBackupCopy.createProblem(passphrase: "short", confirm: "short") != nil)
        #expect(PortableBackupCopy.createProblem(passphrase: "long enough", confirm: "different") == "Passphrases don't match")
        #expect(PortableBackupCopy.createProblem(passphrase: "long enough", confirm: "long enough") == nil)
        #expect(PortableBackupCopy.defaultFileName().hasSuffix(".ojbackup"))
        var r = PortableRestoreReport()
        r.entries = 3; r.attachmentsRestored = 2; r.attachmentsFailed = 1
        #expect(r.summary == "Restored 3 entries and 2 attachments — 1 attachment was missing or unreadable")
    }
}
