import Foundation
import SwiftUI
import OmegaJournalCore

// MARK: - View-facing adapters
//
// The one place views reach storage and app-wide services through the
// ViewModel instead of `vm.db` / singletons in their bodies and actions
// (views track; see the refactor CONVENTIONS contract). Every member here is
// a thin pass-through or an async wrapper; the rules live in Data / Services.

extension JournalViewModel {
    // MARK: Ask your journal

    /// Whether Smart Assist may read hidden entries (the user's opt-in). A
    /// settings read: call it from an action or a notification handler and
    /// keep the answer in view state, never from `body`.
    func smartAssistIncludesHidden() -> Bool { SmartAssist.includesHidden(db) }

    /// Whether Smart Assist is switched on.
    func smartAssistEnabled() -> Bool { SmartAssist.isEnabled(db) }

    /// Active + archived entries of EVERY notebook (the lists on screen are
    /// scoped to the selected one); unsaved edits on screen win over storage.
    func allNotebookEntries() -> [JournalEntry] {
        let fetched = db.fetchScopesChecked([(.active, sortOrder), (.archived, sortOrder)], journalId: nil)
        let all = (fetched.entries[.active] ?? []) + (fetched.entries[.archived] ?? [])
        return all.map { entry(id: $0.id) ?? $0 }
    }

    // MARK: Settings

    /// The journal database file this window uses (a relocated or test
    /// database lives elsewhere — never a hard-coded folder).
    var journalDatabaseURL: URL { URL(fileURLWithPath: db.dbPath) }

    /// Spotlight titles switched on or off in Settings.
    func setSpotlightTitlesIndexed(_ on: Bool) {
        if on { spotlight.scheduleReindex(db: db) } else { spotlight.removeAll() }
    }

    // MARK: Backups
    //
    // Async so the panel only renders state: it awaits these and shows a busy
    // state meanwhile. They run in order on the main actor — DatabaseManager
    // is main-actor bound, and backup → verify → restore must never overlap
    // (`BackupWork` serialises them).

    /// Re-reads the backup folder state and the backup list.
    func backupPanelState() -> (folder: MASSandboxBackupFolder.State, backups: [BackupInfo]) {
        (db.backupFolderState(), db.backupInfos())
    }

    func setChosenBackupFolder(_ url: URL?) -> Bool { db.setChosenBackupFolder(url) }

    /// Whether `url` is the journal's own backups folder.
    func isJournalBackupsFolder(_ url: URL) -> Bool { DatabaseManager.samePath(url, db.backupsDirectory) }

    /// A manual backup after flushing the editor; nil on failure.
    func backUpNow() async -> URL? {
        await Task.yield()
        flushBeforeImmediateMutation()
        return db.backupNow()
    }

    /// `PRAGMA integrity_check` + `foreign_key_check` on the live journal.
    func checkJournalIntegrity() async -> (ok: Bool, details: [String]) {
        await Task.yield()
        return db.integrityReport()
    }

    /// Decrypts and validates a backup without touching the live journal.
    func verifyBackup(_ backup: BackupInfo) async -> Result<BackupVerification, Error> {
        await Task.yield()
        do { return .success(try db.verifyBackup(at: backup.url)) } catch { return .failure(error) }
    }

    /// Restores `backup` (the current journal is snapshotted first), then
    /// re-reads every piece of state that came from the old file.
    func restoreBackup(_ backup: BackupInfo, checkins: CheckinStore = .shared) async -> Result<Void, Error> {
        await Task.yield()
        flushBeforeImmediateMutation()
        do {
            try db.restoreBackup(from: backup.url)
        } catch {
            return .failure(error)
        }
        reloadAfterRestore()
        checkins.reload()
        return .success(())
    }
}
