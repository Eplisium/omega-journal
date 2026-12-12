import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// The BackupKind registry (data #7) must keep every file prefix, label and
/// retention count exactly as the scattered literals had them.
@MainActor
@Suite("Backup kind registry", .serialized)
struct BackupKindTests {
    @Test("prefixes are byte-identical to the shipped file names")
    func prefixesUnchanged() {
        #expect(BackupKind.daily.prefix == "omega_journal_")
        #expect(BackupKind.manual.prefix == "manual_")
        #expect(BackupKind.preMigration.prefix == "pre-migration_")
        #expect(BackupKind.preRestore.prefix == "pre-restore_")
        #expect(BackupKind.preImport.prefix == "pre-import_")
        #expect(DatabaseManager.dailyBackupPrefix == "omega_journal_")
        #expect(DatabaseManager.manualBackupPrefix == "manual_")
        #expect(DatabaseManager.preImportBackupPrefix == "pre-import_")
        #expect(DatabaseManager.lastBackupDateKey == "lastBackupDate")
    }

    @Test("labels and retention match the old per-call-site values")
    func labelsAndRetention() {
        let names = [
            "pre-migration_v9_2026-01-02_03-04-05-006.sqlite3": "Before upgrade",
            "pre-restore_2026-01-02_03-04-05-006.sqlite3": "Before restore",
            "pre-import_2026-01-02_03-04-05-006.sqlite3": "Before import",
            "manual_2026-01-02_03-04-05-006.sqlite3": "Manual backup",
            "omega_journal_2026-01-02_03-04-05-006.sqlite3": "Daily backup",
            "something-else.sqlite3": "Daily backup",
        ]
        for (name, label) in names {
            let info = BackupInfo(url: URL(fileURLWithPath: "/tmp/\(name)"), date: Date(), bytes: 0, isExternal: false)
            #expect(info.kind == label, "\(name)")
        }
        #expect(BackupKind.daily.keep == nil)
        #expect(BackupKind.manual.keep == W2DataBackupRetention.manualToKeep)
        #expect(BackupKind.manual.keep == DatabaseManager.manualBackupsToKeep)
        #expect(BackupKind.preMigration.keep == 3)
        #expect(BackupKind.preRestore.keep == 5)
        #expect(BackupKind.preImport.keep == 3)
    }

    @Test("file URLs keep the old shape, including the migration version infix")
    func fileURLs() {
        let dir = URL(fileURLWithPath: "/tmp/b", isDirectory: true)
        #expect(BackupKind.preMigration.fileURL(in: dir, stamp: "S", infix: "v12_").lastPathComponent == "pre-migration_v12_S.sqlite3")
        #expect(BackupKind.daily.fileURL(in: dir, stamp: "S").lastPathComponent == "omega_journal_S.sqlite3")
    }

    @Test("the sync and background automatic backups both prune, stamp the day and run once")
    func automaticBackupPathsShareTheFinish() async throws {
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        var e = JournalEntry.new()
        e.body = "backed up"
        db.saveEntry(e)
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(db.autoBackup(now: day))
        #expect(db.getSetting(DatabaseManager.lastBackupDateKey) == DatabaseManager.backupDayStamp(day))
        #expect(!db.autoBackup(now: day))
        let next = day.addingTimeInterval(86_400)
        #expect(await db.autoBackupInBackground(now: next))
        #expect(db.getSetting(DatabaseManager.lastBackupDateKey) == DatabaseManager.backupDayStamp(next))
        #expect(!(await db.autoBackupInBackground(now: next)))
        let names = Set(db.listBackups().map(\.lastPathComponent))
        #expect(names.contains(BackupKind.daily.fileURL(in: root, stamp: DatabaseManager.fileStamp(day)).lastPathComponent))
        #expect(names.contains(BackupKind.daily.fileURL(in: root, stamp: DatabaseManager.fileStamp(next)).lastPathComponent))
    }
}
