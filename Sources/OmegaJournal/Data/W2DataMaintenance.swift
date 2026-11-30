import Foundation
import SQLite3
import CryptoKit
import OmegaJournalCore

// MARK: - Deferred launch maintenance, background backups, SQLite tuning

extension DatabaseManager {
    /// How often the running app checks whether today's backup is due.
    static let autoBackupCheckInterval: TimeInterval = 60 * 60
    /// The shared instance runs its maintenance on its own this long after
    /// opening if nobody called `runDeferredMaintenance()` sooner.
    static let deferredMaintenanceFallbackDelay: Duration = .seconds(4)

    // MARK: Tuning

    /// Connection tuning applied on every open. Failures are harmless (older
    /// SQLite ignores unknown pragmas), so they are not reported.
    /// - cache_size: 16 MiB page cache instead of ~2 MiB.
    /// - temp_store: sorts and temp tables in memory, never in temp files.
    /// - journal_size_limit: truncate the -wal back to 8 MiB after checkpoints.
    /// - optimize=0x10002: refresh planner statistics where they are missing
    ///   or stale (bounded by analysis_limit, cheap).
    /// mmap_size stays off: an I/O error on a mapped file is a crash (SIGBUS),
    /// and sqlite.org leaves it off by default for that reason.
    func applyPerformancePragmas() {
        for sql in [
            "PRAGMA cache_size=-16000;",
            "PRAGMA temp_store=MEMORY;",
            "PRAGMA journal_size_limit=8388608;",
            "PRAGMA analysis_limit=400;",
            "PRAGMA optimize=0x10002;",
        ] {
            _ = sqlite3_exec(db, sql, nil, nil, nil)
        }
    }

    /// Composite indexes matching the main list query
    /// (`WHERE deleted_at … AND is_archived = ? [AND journal_id = ?]
    /// ORDER BY is_pinned DESC, created_at DESC, id`), so the default list reads
    /// rows in order instead of sorting the whole table. Idempotent.
    @discardableResult
    func ensureListIndexes() -> Bool {
        guard db != nil, !isReadOnly, columnExists("entries", "journal_id") else { return false }
        return exec("""
            CREATE INDEX IF NOT EXISTS idx_entries_list
                ON entries(deleted_at, is_archived, is_pinned DESC, created_at DESC, id);
            CREATE INDEX IF NOT EXISTS idx_entries_journal_list
                ON entries(journal_id, deleted_at, is_archived, is_pinned DESC, created_at DESC, id);
            """)
    }

    // MARK: Deferred maintenance

    /// The shared instance's safety net: if the app never calls
    /// `runDeferredMaintenance()`, it still runs shortly after launch.
    func scheduleDeferredMaintenanceFallback() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.deferredMaintenanceFallbackDelay)
            self?.runDeferredMaintenance()
        }
    }

    /// Launch housekeeping that must not delay the first frame: seals stray
    /// plaintext backup files, reconciles tag storage, purges expired trash,
    /// adds the list indexes, refreshes planner statistics and takes the
    /// daily backup. Idempotent — only the first call per manager does work,
    /// and nothing runs on a closed, failed or read-only journal.
    /// With `defersMaintenance` the backup is written off the main actor and
    /// an hourly check keeps taking it while the app stays open.
    func runDeferredMaintenance() {
        guard !maintenanceDone, !isShutDown, !openFailed, !isReadOnly, db != nil else { return }
        maintenanceDone = true
        sealStrayPlaintextBackups()
        reconcileTagStorage()
        purgeExpiredTrash()
        ensureListIndexes()
        _ = sqlite3_exec(db, "PRAGMA optimize;", nil, nil, nil)
        if defersMaintenance {
            startBackgroundAutoBackup()
            startAutoBackupTimer()
        } else {
            autoBackup()
        }
    }

    /// Starts (or joins) a background daily backup; tests await `pendingBackupTask`.
    @discardableResult
    func startBackgroundAutoBackup(now: Date = Date()) -> Task<Bool, Never> {
        if backupInFlight, let pendingBackupTask { return pendingBackupTask }
        let task = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            return await self.autoBackupInBackground(now: now)
        }
        pendingBackupTask = task
        return task
    }

    /// `autoBackup`, with the snapshot, seal and write done off the main actor
    /// on a separate read-only connection. Once per calendar day; the day is
    /// stamped only after success, so a failure retries at the next check.
    @discardableResult
    func autoBackupInBackground(now: Date = Date()) async -> Bool {
        let today = Self.backupDayStamp(now)
        guard !backupInFlight, !isShutDown, !openFailed, !isReadOnly, db != nil,
              getSetting("lastBackupDate", defaultValue: "") != today else { return false }
        let key: SymmetricKey
        do { key = try JournalCrypto.key() } catch {
            reportError("Automatic backup skipped: the encryption key is unavailable")
            return false
        }
        backupInFlight = true
        defer { backupInFlight = false }
        let path = dbPath
        let url = backupsDirectory.appendingPathComponent("\(Self.dailyBackupPrefix)\(Self.fileStamp(now)).sqlite3")
        let failure: String? = await Task.detached(priority: .utility) {
            do {
                try W2DataSnapshot.writeSealedSnapshot(ofDatabaseAt: path, to: url, key: key)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
        // Quit (or a restore) may have closed the journal meanwhile.
        guard !isShutDown, db != nil else { return false }
        if let failure {
            reportError("Automatic backup failed — will retry later: \(failure)")
            return false
        }
        pruneAutomaticBackups(in: backupsDirectory)
        mirrorBackupToChosenFolder(url)
        setSetting("lastBackupDate", value: today)
        return true
    }

    /// Hourly while the app runs: takes the daily backup once the day changes
    /// (a Mac left open for a week now gets a backup every day, not only at
    /// launch) and refreshes planner statistics.
    func startAutoBackupTimer(interval: TimeInterval = DatabaseManager.autoBackupCheckInterval) {
        guard autoBackupTimer == nil, !isShutDown else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.autoBackupTick() }
        }
        timer.tolerance = interval / 10
        RunLoop.main.add(timer, forMode: .common)
        autoBackupTimer = timer
    }

    func autoBackupTick(now: Date = Date()) {
        guard !isShutDown, !openFailed, !isReadOnly, db != nil else { return }
        _ = sqlite3_exec(db, "PRAGMA optimize;", nil, nil, nil)
        startBackgroundAutoBackup(now: now)
    }

    // MARK: Shutdown

    /// Clean close at quit: stops the backup timer, refreshes planner
    /// statistics, checkpoints the WAL into the database file and closes the
    /// connection. Idempotent; the manager is unusable afterwards.
    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        autoBackupTimer?.invalidate()
        autoBackupTimer = nil
        guard db != nil else { return }
        if !isReadOnly { _ = sqlite3_exec(db, "PRAGMA optimize;", nil, nil, nil) }
        if !closeConnection() {
            OmegaLog.database.error("Shutdown: the connection could not be closed cleanly")
        }
    }

    // MARK: Stray plaintext backups

    /// Seals (in place) any plaintext SQLite file left in the backups folder —
    /// by a crash in an older build's VACUUM INTO-then-seal, or an older build
    /// that never sealed — and removes stale rollback journals of such copies.
    /// Files younger than `stagingLeftoverMinimumAge` may belong to a backup
    /// still being written by another process and are left alone. Never
    /// deletes a backup. Returns the names sealed.
    @discardableResult
    func sealStrayPlaintextBackups(in directory: URL? = nil, now: Date = Date()) -> [String] {
        let fm = FileManager.default
        let dir = directory ?? backupsDirectory
        guard let items = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
        else { return [] }
        func age(_ url: URL) -> TimeInterval {
            let m = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return now.timeIntervalSince(m)
        }
        var sealed: [String] = []
        for url in items where age(url) >= Self.stagingLeftoverMinimumAge {
            let name = url.lastPathComponent
            if name.hasSuffix(".sqlite3-journal") {
                try? fm.removeItem(at: url)
                continue
            }
            guard url.pathExtension == "sqlite3", W2DataSnapshot.fileIsPlaintextDatabase(at: url),
                  let plain = try? Data(contentsOf: url), let box = try? JournalCrypto.encrypt(plain) else { continue }
            if (try? box.write(to: url, options: .atomic)) != nil { sealed.append(name) }
        }
        return sealed
    }

    // MARK: Encrypted settings

    /// Marks a settings value sealed with the journal key.
    nonisolated static let encryptedSettingPrefix = "enc1:"

    /// Stores `value` sealed with the journal key (for settings that can quote
    /// entry text, e.g. recent searches). Returns whether it was stored.
    @discardableResult
    func setEncryptedSetting(_ key: String, value: String) -> Bool {
        guard let sealed = try? JournalCrypto.encryptString(value) else {
            reportError("Couldn't encrypt a setting, so it was not saved")
            return false
        }
        return setSetting(key, value: Self.encryptedSettingPrefix + sealed.base64EncodedString())
    }

    /// Reads a setting written by `setEncryptedSetting`. A legacy plaintext
    /// value is returned as-is and re-stored sealed; one that can't be opened
    /// (other key, damage) reads as `defaultValue` and is left untouched.
    func encryptedSetting(_ key: String, defaultValue: String = "") -> String {
        let missing = "\u{1}missing\u{1}"
        let raw = getSetting(key, defaultValue: missing)
        guard raw != missing else { return defaultValue }
        guard raw.hasPrefix(Self.encryptedSettingPrefix) else {
            if !isReadOnly { setEncryptedSetting(key, value: raw) }
            return raw
        }
        guard let blob = Data(base64Encoded: String(raw.dropFirst(Self.encryptedSettingPrefix.count))),
              let text = try? JournalCrypto.decryptString(blob) else { return defaultValue }
        return text
    }
}
