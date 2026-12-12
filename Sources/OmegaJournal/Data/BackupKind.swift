import Foundation
import OmegaJournalCore

/// Every kind of sealed backup file: its file-name prefix, the label the
/// Backups list shows and how many are kept. The prefixes are a file format
/// — existing backups are listed, labelled and pruned by them — so they
/// must stay byte-identical.
nonisolated enum BackupKind: CaseIterable, Equatable, Sendable {
    /// The once-a-day automatic backup (tiered retention).
    case daily
    /// "Back up now" (its own bucket, so manual backups never push the
    /// automatic history out).
    case manual
    /// Taken before pending schema migrations run.
    case preMigration
    /// Taken before a restore replaces the journal.
    case preRestore
    /// Taken before a legacy-folder import replaces the (empty) journal.
    case preImport

    var prefix: String {
        switch self {
        case .daily: return "omega_journal_"
        case .manual: return "manual_"
        case .preMigration: return "pre-migration_"
        case .preRestore: return "pre-restore_"
        case .preImport: return "pre-import_"
        }
    }

    var label: String {
        switch self {
        case .daily: return "Daily backup"
        case .manual: return "Manual backup"
        case .preMigration: return "Before upgrade"
        case .preRestore: return "Before restore"
        case .preImport: return "Before import"
        }
    }

    /// Newest files kept by `cleanupOldBackups`; nil for the tiered daily
    /// schedule (`W2DataBackupRetention`, applied by `pruneAutomaticBackups`).
    var keep: Int? {
        switch self {
        case .daily: return nil
        case .manual: return W2DataBackupRetention.manualToKeep
        case .preMigration: return 3
        case .preRestore: return 5
        case .preImport: return 3
        }
    }

    /// The kind a backup file name belongs to. Anything without a known
    /// safety-copy prefix is listed as a daily backup (as it always was).
    static func of(fileName name: String) -> BackupKind {
        for kind in [BackupKind.preMigration, .preRestore, .preImport, .manual] where name.hasPrefix(kind.prefix) {
            return kind
        }
        return .daily
    }

    /// `<prefix><infix><stamp>.sqlite3` in `directory`.
    func fileURL(in directory: URL, stamp: String, infix: String = "") -> URL {
        directory.appendingPathComponent("\(prefix)\(infix)\(stamp).sqlite3")
    }
}
