import Foundation
import SQLite3
import OmegaJournalCore

// MARK: - Data failures (fixed user-facing wording)
//
// Every failure the data layer reports to the user goes through one of
// these cases, so the toast text is fixed wording — never raw SQLite or
// Foundation error text (which can quote file paths, SQL or entry content).
// The low-level detail goes to the private log only. The wording keeps the
// phrases `SaveFailureReason.classify` recognises ("read-only", "disk is
// full", "busy", "encrypt", "can't be decrypted"), so the save indicator
// still names the right reason.

/// Why SQLite refused, as a fixed phrase (from the primary result code).
nonisolated enum SQLiteCause: Equatable, Sendable {
    case readOnly, diskFull, busy, noConnection, refused

    init(code: Int32) {
        switch code & 0xFF {
        case SQLITE_READONLY: self = .readOnly
        case SQLITE_FULL: self = .diskFull
        case SQLITE_BUSY, SQLITE_LOCKED: self = .busy
        case SQLITE_MISUSE: self = .noConnection
        default: self = .refused
        }
    }

    var phrase: String {
        switch self {
        case .readOnly: return "the journal is read-only"
        case .diskFull: return "the disk is full"
        case .busy: return "the journal database is busy"
        case .noConnection: return "the journal isn't open"
        case .refused: return "the journal database refused the write"
        }
    }
}

nonisolated enum DataFailure: Equatable, Sendable {
    /// A checked write failed (`context` is fixed wording, e.g. "Archive failed").
    case write(context: String, cause: SQLiteCause)
    /// A write statement couldn't be prepared.
    case prepare(context: String)
    /// A raw statement (`exec`) failed.
    case statement(cause: SQLiteCause)
    /// COMMIT failed; the transaction was rolled back.
    case commit(cause: SQLiteCause)
    /// A backup couldn't be written.
    case backup(automatic: Bool)
    /// A backup was skipped because the encryption key is unavailable.
    case backupKeyUnavailable(automatic: Bool)
    /// An attachment couldn't be stored (file or row).
    case attachment
    /// An entry body couldn't be sealed, so the save was aborted.
    case encryptBody
    /// The journal file couldn't be opened.
    case open(cause: SQLiteCause)
    /// schema_version couldn't be recorded (the migration rolls back).
    case schemaVersion(Int)

    var message: String {
        switch self {
        case let .write(context, cause): return "\(context): \(cause.phrase)"
        case let .prepare(context): return "\(context) failed to prepare"
        case let .statement(cause): return "Couldn't update the journal: \(cause.phrase)"
        case let .commit(cause): return "Commit failed: \(cause.phrase) — nothing was changed"
        case .backup(automatic: true): return "Automatic backup failed — will retry later"
        case .backup(automatic: false): return "Backup failed: the backup file couldn't be written"
        case .backupKeyUnavailable(automatic: true): return "Automatic backup skipped: the encryption key is unavailable"
        case .backupKeyUnavailable(automatic: false): return "Backup skipped: the encryption key is unavailable"
        case .attachment: return "Couldn't save the attachment"
        case .encryptBody: return "Could not encrypt the entry, so it was not saved — the encryption key is unavailable"
        case let .open(cause): return "Failed to open the journal: \(cause.phrase)"
        case let .schemaVersion(version): return "Could not record schema version \(version)"
        }
    }
}

extension DatabaseManager {
    /// Why the last statement on this connection failed.
    var lastSQLiteCause: SQLiteCause {
        SQLiteCause(code: db.map { sqlite3_errcode($0) } ?? SQLITE_MISUSE)
    }

    /// SQLite's own text for the last failure (private log only).
    var lastSQLiteDetail: String {
        db.map { String(cString: sqlite3_errmsg($0)) } ?? "no connection"
    }

    /// Reports `failure` with its fixed wording; `detail` (SQLite / Foundation
    /// text) is logged privately and never shown.
    func report(_ failure: DataFailure, detail: String? = nil) {
        if let detail {
            OmegaLog.database.error("\(failure.message, privacy: .private) — \(detail, privacy: .private)")
        }
        reportError(failure.message)
    }
}
