import Foundation
import SQLite3
import OmegaJournalCore

// MARK: - Backup UX support (chosen folder, verification, integrity)

nonisolated struct BackupInfo: Identifiable, Equatable {
    var id: String { url.path }
    let url: URL
    let date: Date
    let bytes: Int64
    let isExternal: Bool
    var kind: String {
        let n = url.lastPathComponent
        if n.hasPrefix("pre-migration_") { return "Before upgrade" }
        if n.hasPrefix("pre-restore_") { return "Before restore" }
        if n.hasPrefix(DatabaseManager.preImportBackupPrefix) { return "Before import" }
        if n.hasPrefix(DatabaseManager.manualBackupPrefix) { return "Manual backup" }
        return "Daily backup"
    }
}

nonisolated struct BackupVerification: Equatable {
    let entryCount: Int
    let schemaVersion: Int
}

extension DatabaseManager {
    /// Plain path of the extra backup folder. Always written (older builds and the
    /// unsandboxed fallback read it; the UI shows it).
    static let backupFolderKey = "backupFolderPath"
    /// Bookmark for the same folder (`MASSandboxBackupFolder.StoredBookmark.encoded`).
    /// Security-scoped in sandboxed builds, so access survives a relaunch.
    static let backupFolderBookmarkKey = "backupFolderBookmark"

    /// Resolves the stored folder settings and persists any refreshed bookmark/path.
    func backupFolderState(environment env: MASSandboxBackupFolder.Environment = MASSandboxBackupFolder.environment)
        -> MASSandboxBackupFolder.State {
        let r = MASSandboxBackupFolder.resolve(path: getSetting(Self.backupFolderKey, defaultValue: ""),
                                               bookmark: getSetting(Self.backupFolderBookmarkKey, defaultValue: ""),
                                               environment: env)
        // Refreshing is opportunistic: a read-only journal just resolves again next time.
        if !isReadOnly {
            if let b = r.updatedBookmark { _ = setSetting(Self.backupFolderBookmarkKey, value: b.encoded) }
            if let p = r.updatedPath { _ = setSetting(Self.backupFolderKey, value: p) }
        }
        return r.state
    }

    /// User-chosen extra backup destination (iCloud Drive, external disk…), if set and usable.
    var chosenBackupFolder: URL? { backupFolderState().url }

    /// Saves (or clears) the extra backup folder. Refuses the local backups
    /// directory itself — mirroring a file onto itself would delete it — and, in the
    /// sandbox, a folder that can't be remembered across launches.
    @discardableResult
    func setChosenBackupFolder(_ url: URL?,
                               environment env: MASSandboxBackupFolder.Environment = MASSandboxBackupFolder.environment) -> Bool {
        guard let url else {
            _ = setSetting(Self.backupFolderKey, value: "")
            _ = setSetting(Self.backupFolderBookmarkKey, value: "")
            return true
        }
        if Self.samePath(url, backupsDirectory) { return false }
        let bookmark = MASSandboxBackupFolder.bookmarkForNewFolder(url, environment: env)
        if env.isSandboxed && bookmark == nil { return false }
        _ = setSetting(Self.backupFolderKey, value: url.path)
        _ = setSetting(Self.backupFolderBookmarkKey, value: bookmark?.encoded ?? "")
        return true
    }

    /// Runs `body` with (security-scoped) access to the chosen folder; nil when no
    /// usable folder is set. Access is always released, also when `body` throws.
    func withChosenBackupFolder<T>(environment env: MASSandboxBackupFolder.Environment = MASSandboxBackupFolder.environment,
                                   _ body: (URL) throws -> T) rethrows -> T? {
        try MASSandboxBackupFolder.withAccess(to: backupFolderState(environment: env), environment: env, body)
    }

    /// Reads a backup file, opening the chosen folder's security scope when the file
    /// lives there (restore / verify of an "extra folder" backup in the sandbox).
    func readBackupFile(at url: URL,
                        environment env: MASSandboxBackupFolder.Environment = MASSandboxBackupFolder.environment) throws -> Data {
        let state = backupFolderState(environment: env)
        if let folder = state.url, MASSandboxBackupFolder.isInside(url, folder: folder),
           let data = try MASSandboxBackupFolder.withAccess(to: state, environment: env, { _ in try Data(contentsOf: url) }) {
            return data
        }
        return try Data(contentsOf: url)
    }

    /// Path equality after standardizing and resolving symlinks (`/var` vs `/private/var`, trailing `/`).
    static func samePath(_ a: URL, _ b: URL) -> Bool { MASSandboxBackupFolder.samePath(a, b) }

    /// Copies a freshly written daily or manual backup into the chosen folder and prunes old
    /// copies of the same kind there (automatic: tiered retention; manual: newest 10).
    /// Failure never fails the local backup — it is reported and the local copy stands.
    func mirrorBackupToChosenFolder(_ source: URL,
                                    environment env: MASSandboxBackupFolder.Environment = MASSandboxBackupFolder.environment) {
        let state = backupFolderState(environment: env)
        if state.needsRepick {
            reportError("The extra backup copy was skipped: choose your backup folder again in Settings › Data. Backups are still saved on this Mac.")
            return
        }
        guard let name = state.url?.lastPathComponent else { return }
        let fm = FileManager.default
        do {
            let done: Void? = try MASSandboxBackupFolder.withAccess(to: state, environment: env) { folder in
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let dest = folder.appendingPathComponent(source.lastPathComponent)
                // The chosen folder may BE the local backups folder: removing `dest`
                // would then delete the backup we just wrote.
                guard !Self.samePath(dest, source) else { return }
                try? fm.removeItem(at: dest)
                try fm.copyItem(at: source, to: dest)
                if source.lastPathComponent.hasPrefix(Self.manualBackupPrefix) {
                    cleanupOldBackups(in: folder, prefix: Self.manualBackupPrefix, keep: Self.manualBackupsToKeep)
                } else {
                    pruneAutomaticBackups(in: folder)
                }
            }
            if done == nil {
                reportError("The extra backup copy was skipped: Omega Journal can't open “\(name)”. Choose your backup folder again in Settings › Data.")
            }
        } catch {
            reportError("Couldn't copy the backup to “\(name)”. Check that the folder or disk is available.")
        }
    }

    /// Takes a manual backup right now (local + chosen folder). Returns the local
    /// file. Manual backups have their own bucket, so they never push the
    /// automatic daily history out.
    @discardableResult
    func backupNow() -> URL? { manualBackup(now: Date()) }

    /// Local and chosen-folder backups, newest first.
    func backupInfos() -> [BackupInfo] {
        func infos(in dir: URL, external: Bool) -> [BackupInfo] {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: .skipsHiddenFiles)
            else { return [] }
            return files.filter { $0.pathExtension == "sqlite3" && !W2DataSnapshot.fileIsPlaintextDatabase(at: $0) }.map { url in
                let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                return BackupInfo(url: url, date: v?.contentModificationDate ?? .distantPast,
                                  bytes: Int64(v?.fileSize ?? 0), isExternal: external)
            }
        }
        var all = infos(in: backupsDirectory, external: false)
        all += withChosenBackupFolder { infos(in: $0, external: true) } ?? []
        return all.sorted { $0.date > $1.date }
    }

    /// Where staged decrypted copies would go: next to the live database, not
    /// the shared system temp folder. `verifyBackup` no longer stages at all
    /// (it checks the copy in memory); kept for callers that still stage.
    func backupVerificationStagingURL() -> URL {
        URL(fileURLWithPath: dbPath).deletingLastPathComponent()
            .appendingPathComponent("\(Self.verifyStagingPrefix)\(UUID().uuidString).sqlite3")
    }

    /// Decrypts and validates a backup without touching the live database.
    /// The decrypted copy is opened in memory only (`sqlite3_deserialize`), so
    /// no plaintext database file is written anywhere.
    func verifyBackup(at url: URL) throws -> BackupVerification {
        // An explicit user action: retry the Keychain even if a lookup just failed.
        JournalCrypto.resetKeyFailureCache()
        let raw: Data
        do { raw = try readBackupFile(at: url) } catch { throw RestoreError.invalid("Could not read the backup file.") }
        let plain = try openSealedBackup(raw)
        return try Self.verifyDatabaseImage(plain)
    }

    /// Validates a serialized journal database held in memory.
    static func verifyDatabaseImage(_ plain: Data) throws -> BackupVerification {
        guard let handle = W2DataSnapshot.openImage(plain) else {
            throw RestoreError.invalid("The backup is not a valid database.")
        }
        defer { sqlite3_close(handle) }
        let version = try validateDatabase(handle, maxVersion: currentSchemaVersion)
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        var count = 0
        if sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM entries;", -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW {
            count = Int(sqlite3_column_int64(st, 0))
        }
        return BackupVerification(entryCount: count, schemaVersion: version)
    }

    /// `PRAGMA integrity_check` + `foreign_key_check` on the live database. "ok" when healthy.
    func integrityReport() -> (ok: Bool, details: [String]) {
        var lines: [String] = []
        if let stmt = try? prepare("PRAGMA integrity_check;") {
            while sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) { lines.append(String(cString: c)) }
            sqlite3_finalize(stmt)
        } else { lines.append("Could not run the integrity check.") }
        let healthy = lines == ["ok"]
        if let stmt = try? prepare("PRAGMA foreign_key_check;") {
            var violations = 0
            while sqlite3_step(stmt) == SQLITE_ROW { violations += 1 }
            sqlite3_finalize(stmt)
            if violations > 0 { lines.append("\(violations) broken reference(s) found.") }
            return (healthy && violations == 0, lines)
        }
        return (healthy, lines)
    }
}
