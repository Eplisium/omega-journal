import Foundation
import OmegaJournalCore
import CryptoKit

// MARK: - Backup service
//
// Device backups: the sealed snapshots under `backups/` next to the live
// database (automatic daily with tiered retention, manual, pre-migration),
// their pruning and listing. Snapshots are written from a separate read-only
// connection (`DatabaseSnapshot`), so this needs the shared connection only for
// failure reporting and the last-backup day stamp. Restoring swaps the live
// file and reopens the connection, so it stays on `DatabaseManager`, which
// also forwards these historical method names here (DatabaseManager+Backup).

struct BackupService: ConnectionBacked {
    let connection: DatabaseConnection
    /// The live database file; backups live in `backups/` beside it.
    let databasePath: String
    /// Copies a finished backup to the user's chosen extra folder, if any
    /// (`DatabaseManager.mirrorBackupToChosenFolder`).
    let mirror: (URL) -> Void

    private var settings: SettingsStore { SettingsStore(connection: connection) }

    var backupsDirectory: URL {
        URL(fileURLWithPath: databasePath).deletingLastPathComponent()
            .appendingPathComponent("backups", isDirectory: true)
    }

    /// Backs up at most once per calendar day. Returns whether a backup ran
    /// and succeeded. The day is only stamped after success, so a failed
    /// attempt retries on the next launch (or the next hourly check).
    @discardableResult
    func autoBackup(now: Date = Date()) -> Bool {
        let today = DatabaseManager.backupDayStamp(now)
        guard settings.getSetting(DatabaseManager.lastBackupDateKey, defaultValue: "") != today else { return false }
        let url = BackupKind.daily.fileURL(in: backupsDirectory, stamp: DatabaseManager.fileStamp(now))
        if let failure = writeBackupSnapshot(to: url, automatic: true) {
            report(failure)   // the one toast for this backup
            return false
        }
        finishAutomaticBackup(url: url, today: today)
        return true
    }

    /// What every successful automatic backup does after its snapshot is
    /// written (sync `autoBackup`, `autoBackupInBackground`, `backupDatabase`):
    /// prune the tiered history, mirror to the chosen folder and — for the
    /// day-gated paths — stamp the day so it doesn't run again today.
    func finishAutomaticBackup(url: URL, today: String?) {
        pruneAutomaticBackups(in: backupsDirectory)
        mirror(url)
        if let today { settings.setSetting(DatabaseManager.lastBackupDateKey, value: today) }
    }

    /// Writes a sealed, compacted snapshot of the live database to `url`.
    /// The copy is built on a separate read-only connection in memory (see
    /// `DatabaseSnapshot`), so no plaintext copy of the database is ever written
    /// under backups/ — the destination only receives sealed bytes.
    /// NOTE: attachments are NOT included in device backups — they live as
    /// individually sealed files in the attachments directory and are never
    /// deleted by a restore. Portable backups (.ojbackup) carry them.
    ///
    /// Reports nothing: the outermost operation (automatic or manual backup,
    /// restore, import, migration) decides what — if anything — the user sees,
    /// so one failed backup is one message.
    func snapshotDatabase(to url: URL) -> Bool {
        writeBackupSnapshot(to: url, automatic: false) == nil
    }

    /// `snapshotDatabase`, returning why it failed (detail logged privately).
    func writeBackupSnapshot(to url: URL, automatic: Bool) -> DataFailure? {
        let key: SymmetricKey
        do { key = try JournalCrypto.key() } catch {
            OmegaLog.database.error("Backup skipped: key unavailable (\(error.localizedDescription, privacy: .private))")
            return .backupKeyUnavailable(automatic: automatic)
        }
        do {
            try DatabaseSnapshot.writeSealedSnapshot(ofDatabaseAt: databasePath, to: url, key: key)
            return nil
        } catch {
            OmegaLog.database.error("Backup failed: \(error.localizedDescription, privacy: .private)")
            return .backup(automatic: automatic)
        }
    }

    func backupDatabase(now: Date = Date()) -> URL? {
        // Keep backups next to the live database instead of assuming the standard
        // Application Support path (keeps test backups inside the temp dir).
        let backupURL = BackupKind.daily.fileURL(in: backupsDirectory, stamp: DatabaseManager.fileStamp(now))
        if let failure = writeBackupSnapshot(to: backupURL, automatic: false) {
            report(failure)
            return nil
        }
        finishAutomaticBackup(url: backupURL, today: nil)
        return backupURL
    }

    /// A manual "Back up now" snapshot (its own bucket, newest 10 kept).
    func manualBackup(now: Date = Date()) -> URL? {
        let backupDir = backupsDirectory
        let url = BackupKind.manual.fileURL(in: backupDir, stamp: DatabaseManager.fileStamp(now))
        if let failure = writeBackupSnapshot(to: url, automatic: false) {
            report(failure)
            return nil
        }
        cleanupOldBackups(in: backupDir, kind: .manual)
        mirror(url)
        return url
    }

    /// Safety snapshot taken before pending migrations run.
    func snapshotBeforeMigration(fromVersion: Int) -> Bool {
        let url = BackupKind.preMigration.fileURL(in: backupsDirectory, stamp: DatabaseManager.fileStamp(Date()), infix: "v\(fromVersion)_")
        guard snapshotDatabase(to: url) else { return false }
        cleanupOldBackups(in: backupsDirectory, kind: .preMigration)
        return true
    }

    /// Keeps the newest `count` backups with `prefix`. Ordered by the embedded
    /// timestamp (then modification date) — never by raw file name, which put
    /// `pre-migration_v10_…` before `v9_…` and deleted the snapshot just taken.
    /// Applies a kind's count-based retention (`BackupKind.keep`).
    func cleanupOldBackups(in directory: URL, kind: BackupKind) {
        if let keep = kind.keep {
            cleanupOldBackups(in: directory, prefix: kind.prefix, keep: keep)
        } else {
            pruneAutomaticBackups(in: directory)
        }
    }

    func cleanupOldBackups(in directory: URL, prefix: String, keep count: Int) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles
        ) else { return }

        func mtime(_ u: URL) -> Date {
            (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        let sorted = files.filter { $0.pathExtension == "sqlite3" && $0.lastPathComponent.hasPrefix(prefix) }
            .map { (url: $0, stamp: DatabaseManager.backupStamp(in: $0.lastPathComponent) ?? "", mtime: mtime($0)) }
            .sorted { ($0.stamp, $0.mtime, $0.url.lastPathComponent) > ($1.stamp, $1.mtime, $1.url.lastPathComponent) }
            .map(\.url)

        for file in sorted.dropFirst(count) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Tiered retention for the automatic backups in `directory`: the newest
    /// of each of the last 7 days, 4 weeks and 12 months that have one.
    func pruneAutomaticBackups(in directory: URL, calendar: Calendar = .current) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles
        ) else { return }
        let daily = files.filter { $0.pathExtension == "sqlite3" && $0.lastPathComponent.hasPrefix(DatabaseManager.dailyBackupPrefix) }
        let keep = BackupRetention.keep(daily.map { (id: $0.lastPathComponent, date: DatabaseManager.backupDate(of: $0)) },
                                              calendar: calendar)
        for file in daily where !keep.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Every sealed backup/snapshot file (daily, manual, pre-migration,
    /// pre-restore, pre-import), newest first. Plaintext database files are
    /// never listed (and so never offered for restore).
    func listBackups() -> [URL] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: backupsDirectory, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles
        ) else { return [] }
        func mtime(_ u: URL) -> Date {
            (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return files.filter { $0.pathExtension == "sqlite3" && !DatabaseSnapshot.fileIsPlaintextDatabase(at: $0) }
            .sorted { (mtime($0), $0.lastPathComponent) > (mtime($1), $1.lastPathComponent) }
    }
}
