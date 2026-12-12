import Foundation
import SQLite3
import OmegaJournalCore
import CryptoKit

extension DatabaseManager {
    // MARK: - Auto Backup

    var backupsDirectory: URL {
        URL(fileURLWithPath: dbPath).deletingLastPathComponent()
            .appendingPathComponent("backups", isDirectory: true)
    }

    /// Local-calendar day stamp used to gate the automatic backup.
    static func backupDayStamp(_ date: Date) -> String {
        DateFormatters.dayStamp.string(from: date)
    }

    nonisolated static let dailyBackupPrefix = BackupKind.daily.prefix
    /// "Back up now" files: their own bucket, so manual backups never push
    /// the automatic daily/weekly/monthly history out.
    nonisolated static let manualBackupPrefix = BackupKind.manual.prefix
    /// Day stamp of the last successful automatic backup (settings key).
    nonisolated static let lastBackupDateKey = "lastBackupDate"
    /// Kept for callers/tests that read it; automatic backups now use the
    /// tiered `W2DataBackupRetention` (7 daily + 4 weekly + 12 monthly).
    static let dailyBackupsToKeep = W2DataBackupRetention.dailyToKeep
    static let manualBackupsToKeep = W2DataBackupRetention.manualToKeep

    /// Backs up at most once per calendar day. Returns whether a backup ran
    /// and succeeded. The day is only stamped after success, so a failed
    /// attempt retries on the next launch (or the next hourly check).
    @discardableResult
    func autoBackup(now: Date = Date()) -> Bool {
        let today = Self.backupDayStamp(now)
        guard getSetting(Self.lastBackupDateKey, defaultValue: "") != today else { return false }
        let url = BackupKind.daily.fileURL(in: backupsDirectory, stamp: Self.fileStamp(now))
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
        mirrorBackupToChosenFolder(url)
        if let today { setSetting(Self.lastBackupDateKey, value: today) }
    }

    /// Writes a sealed, compacted snapshot of the live database to `url`.
    /// The copy is built on a separate read-only connection in memory (see
    /// `W2DataSnapshot`), so no plaintext copy of the database is ever written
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
            try W2DataSnapshot.writeSealedSnapshot(ofDatabaseAt: dbPath, to: url, key: key)
            return nil
        } catch {
            OmegaLog.database.error("Backup failed: \(error.localizedDescription, privacy: .private)")
            return .backup(automatic: automatic)
        }
    }

    static func fileStamp(_ date: Date) -> String {
        DateFormatters.fileStamp.string(from: date)
    }

    func backupDatabase(now: Date = Date()) -> URL? {
        // Keep backups next to the live database instead of assuming the standard
        // Application Support path (keeps test backups inside the temp dir).
        let backupURL = BackupKind.daily.fileURL(in: backupsDirectory, stamp: Self.fileStamp(now))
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
        let url = BackupKind.manual.fileURL(in: backupDir, stamp: Self.fileStamp(now))
        if let failure = writeBackupSnapshot(to: url, automatic: false) {
            report(failure)
            return nil
        }
        cleanupOldBackups(in: backupDir, kind: .manual)
        mirrorBackupToChosenFolder(url)
        return url
    }

    /// Safety snapshot taken before pending migrations run.
    func snapshotBeforeMigration(fromVersion: Int) -> Bool {
        let url = BackupKind.preMigration.fileURL(in: backupsDirectory, stamp: Self.fileStamp(Date()), infix: "v\(fromVersion)_")
        guard snapshotDatabase(to: url) else { return false }
        cleanupOldBackups(in: backupsDirectory, kind: .preMigration)
        return true
    }

    /// The `yyyy-MM-dd_HH-mm-ss-SSS` stamp embedded in a backup file name, if any.
    static func backupStamp(in name: String) -> String? {
        guard let r = name.range(of: #"\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}(-\d{3})?"#,
                                 options: .regularExpression) else { return nil }
        return String(name[r])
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
            .map { (url: $0, stamp: Self.backupStamp(in: $0.lastPathComponent) ?? "", mtime: mtime($0)) }
            .sorted { ($0.stamp, $0.mtime, $0.url.lastPathComponent) > ($1.stamp, $1.mtime, $1.url.lastPathComponent) }
            .map(\.url)

        for file in sorted.dropFirst(count) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// The moment a backup file was taken: its embedded stamp, else its
    /// modification date.
    static func backupDate(of url: URL) -> Date {
        if let stamp = backupStamp(in: url.lastPathComponent) {
            let full = stamp.count == 19 ? stamp + "-000" : stamp
            if let d = DateFormatters.fileStamp.date(from: full) { return d }
        }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// Tiered retention for the automatic backups in `directory`: the newest
    /// of each of the last 7 days, 4 weeks and 12 months that have one.
    func pruneAutomaticBackups(in directory: URL, calendar: Calendar = .current) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles
        ) else { return }
        let daily = files.filter { $0.pathExtension == "sqlite3" && $0.lastPathComponent.hasPrefix(Self.dailyBackupPrefix) }
        let keep = W2DataBackupRetention.keep(daily.map { (id: $0.lastPathComponent, date: Self.backupDate(of: $0)) },
                                              calendar: calendar)
        for file in daily where !keep.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: - Backup listing & restore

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
        return files.filter { $0.pathExtension == "sqlite3" && !W2DataSnapshot.fileIsPlaintextDatabase(at: $0) }
            .sorted { (mtime($0), $0.lastPathComponent) > (mtime($1), $1.lastPathComponent) }
    }

    nonisolated enum RestoreError: Error, LocalizedError {
        case invalid(String)
        case failed(String)
        var errorDescription: String? {
            switch self { case .invalid(let m), .failed(let m): return m }
        }
    }

    /// Decrypts a device backup in memory. Plaintext database files are refused:
    /// every backup this app writes is sealed, so an unsealed one is either a
    /// crash leftover or a file someone else put there.
    func openSealedBackup(_ raw: Data) throws -> Data {
        if W2DataSnapshot.isPlaintextDatabase(raw) {
            throw RestoreError.invalid("This file is an unencrypted database copy, not an Omega Journal backup, so it can't be restored here.")
        }
        guard let opened = try? JournalCrypto.decrypt(raw) else {
            throw RestoreError.invalid("The backup could not be decrypted (wrong key or corrupted file).")
        }
        return opened
    }

    /// Replaces the live database with the contents of a backup. Validates the
    /// backup first (decrypts, integrity_check, known schema, version not
    /// newer than this app), snapshots the current database, then swaps files.
    /// On any failure the original database is put back and this throws.
    /// The caller must reload all published state afterwards. Attachments are
    /// not part of device backups and are left untouched (rows in the restored
    /// database whose files no longer exist simply have no data).
    func restoreBackup(from url: URL) throws {
        // An explicit user action: retry the Keychain even if a lookup just failed.
        JournalCrypto.resetKeyFailureCache()
        let raw: Data
        // A backup in the extra folder needs that folder's security scope in the sandbox.
        do { raw = try readBackupFile(at: url) } catch { throw RestoreError.invalid("Could not read the backup file.") }
        try restoreDatabaseImage(try openSealedBackup(raw))
    }

    /// Swaps `plain` (a serialized journal database) in as the live database.
    /// `prepare` runs on the staged copy before validation (portable restore
    /// re-keys it there). See `restoreBackup(from:)` for the guarantees.
    func restoreDatabaseImage(_ plain: Data, prepare: ((String) throws -> Void)? = nil) throws {
        guard !openFailed, db != nil else { throw RestoreError.failed("The database is not open.") }
        guard transactionDepth == 0 else { throw RestoreError.failed("A write is in progress.") }
        guard !backupInFlight else { throw RestoreError.failed("A backup is being written. Try again in a moment.") }
        let fm = FileManager.default

        // 1. Stage. The staged file becomes the live database, so it lives
        // next to it (bodies inside stay sealed, like the live file).
        let dir = URL(fileURLWithPath: dbPath).deletingLastPathComponent()
        let staging = dir.appendingPathComponent("\(Self.restoreStagingPrefix)\(UUID().uuidString).sqlite3")
        defer {
            for suffix in ["", "-wal", "-shm", "-journal"] { try? fm.removeItem(atPath: staging.path + suffix) }
        }
        do { try plain.write(to: staging, options: .atomic) } catch { throw RestoreError.failed("Could not stage the backup: \(error.localizedDescription)") }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
        try prepare?(staging.path)

        // 2. Validate.
        try Self.validateDatabaseFile(at: staging.path, maxVersion: Self.currentSchemaVersion)

        // 3. Snapshot the current database first (its own read-only connection,
        // so a read-only journal can still be snapshotted).
        let snapshotURL = BackupKind.preRestore.fileURL(in: backupsDirectory, stamp: Self.fileStamp(Date()))
        guard snapshotDatabase(to: snapshotURL) else { throw RestoreError.failed("Could not snapshot the current journal; restore cancelled.") }
        cleanupOldBackups(in: backupsDirectory, kind: .preRestore)

        // 4. Swap. The WAL must be fully checkpointed and the connection
        // really closed first: deleting a live -wal would throw away
        // committed writes, and a connection that failed to close still
        // has the files open.
        let aside = dbPath + ".pre-restore"
        for suffix in ["", "-wal", "-shm"] { try? fm.removeItem(atPath: aside + suffix) }
        guard closeConnection(requireCheckpoint: true) else {
            if db == nil { openDatabase() }
            throw RestoreError.failed("The journal is still in use, so it was not replaced. Close other windows or tools using it and try again.")
        }
        do {
            try fm.moveItem(atPath: dbPath, toPath: aside)
        } catch {
            openDatabase()
            throw RestoreError.failed("Could not move the current database aside: \(error.localizedDescription)")
        }
        // Fully checkpointed and closed: these hold nothing the moved file lacks.
        for suffix in ["-wal", "-shm"] { try? fm.removeItem(atPath: dbPath + suffix) }

        func rollback(_ message: String) -> RestoreError {
            guard closeConnection() else {
                // The restored file is still open: leave both files where they
                // are rather than delete files under a live connection.
                return RestoreError.failed(message + " The previous journal was kept as “\((aside as NSString).lastPathComponent)”.")
            }
            for suffix in ["", "-wal", "-shm"] { try? fm.removeItem(atPath: dbPath + suffix) }
            try? fm.moveItem(atPath: aside, toPath: dbPath)
            openDatabase()
            _ = getSchemaVersion() >= 0
            return RestoreError.failed(message)
        }

        do { try fm.moveItem(atPath: staging.path, toPath: dbPath) }
        catch { throw rollback("Could not put the backup in place: \(error.localizedDescription)") }

        openDatabase()
        if openFailed { throw rollback("The restored database could not be opened; original restored.") }
        runMigrations()
        if isReadOnly {
            let reason = startupError ?? "unknown"
            throw rollback("The restored database could not be upgraded (\(reason)); original restored.")
        }
        for suffix in ["", "-wal", "-shm"] { try? fm.removeItem(atPath: aside + suffix) }
        encryptionKeyError = nil
        JournalCrypto.resetKeyFailureCache()
        reconcileTagStorage()
    }

    // MARK: - Staging leftovers

    /// Decrypted copies staged next to the live database (restore, backup
    /// verification, legacy import). Each is removed by `defer`, so one only
    /// survives a crash or force-quit mid-operation.
    nonisolated static let restoreStagingPrefix = "restore-staging-"
    nonisolated static let verifyStagingPrefix = "verify-staging-"
    nonisolated static let importStagingPrefix = "import-staging-"

    /// Leftovers younger than this may belong to an operation still running
    /// in another process on the same journal, so they are left alone.
    nonisolated static let stagingLeftoverMinimumAge: TimeInterval = 10 * 60

    /// Removes crash leftovers of the staging copies above from `directory`
    /// (the journal folder). Returns the names removed.
    @discardableResult
    nonisolated static func removeStagingLeftovers(in directory: URL, now: Date = Date()) -> [String] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
        else { return [] }
        var removed: [String] = []
        for url in items {
            let name = url.lastPathComponent
            guard [restoreStagingPrefix, verifyStagingPrefix, importStagingPrefix].contains(where: { name.hasPrefix($0) }) else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            guard now.timeIntervalSince(modified) >= stagingLeftoverMinimumAge else { continue }
            if (try? fm.removeItem(at: url)) != nil { removed.append(name) }
        }
        return removed
    }

    /// Opens a database file read-only and checks it looks like a journal.
    nonisolated static func validateDatabaseFile(at path: String, maxVersion: Int) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let h = handle else {
            sqlite3_close(handle)
            throw RestoreError.invalid("The backup is not a valid database.")
        }
        defer { sqlite3_close(h) }
        _ = try validateDatabase(h, maxVersion: maxVersion)
    }

    /// Checks an open connection looks like a journal; returns its schema version.
    @discardableResult
    nonisolated static func validateDatabase(_ h: OpaquePointer, maxVersion: Int) throws -> Int {
        func firstText(_ sql: String) -> String? {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(h, sql, -1, &st, nil) == SQLITE_OK else { sqlite3_finalize(st); return nil }
            defer { sqlite3_finalize(st) }
            guard sqlite3_step(st) == SQLITE_ROW, let c = sqlite3_column_text(st, 0) else { return nil }
            return String(cString: c)
        }
        guard firstText("PRAGMA integrity_check;") == "ok" else {
            throw RestoreError.invalid("The backup failed its integrity check.")
        }
        guard let v = firstText("SELECT version FROM schema_version WHERE id = 1;"), let version = Int(v) else {
            throw RestoreError.invalid("The backup is not an Omega Journal database.")
        }
        guard version <= maxVersion else {
            throw RestoreError.invalid("The backup was made by a newer version of Omega Journal.")
        }
        guard version >= 1, firstText("SELECT COUNT(*) FROM entries;") != nil else {
            throw RestoreError.invalid("The backup has no journal entries table.")
        }
        return version
    }

    // MARK: - Export Helpers

    /// Full export snapshot: every non-trashed entry (active + archived, hidden
    /// included) plus everything currently in the trash, so backups round-trip
    /// the complete lifecycle state.
    func fetchAllEntriesForExport() -> [JournalEntry] {
        let scopes = fetchScopes([(.all, .dateDesc), (.trashed, .dateDesc)])
        return (scopes[.all] ?? []) + (scopes[.trashed] ?? [])
    }
}
