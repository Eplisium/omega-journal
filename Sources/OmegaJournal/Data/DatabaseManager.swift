import Foundation
import SQLite3
import OmegaJournalCore

// MARK: - SQLite Error

enum SQLiteError: Error, LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let msg): return msg }
    }
}

// MARK: - Decrypted body cache

/// A body opened from `sealed`, with its word-count memo.
nonisolated struct CachedBody {
    let sealed: Data
    let body: String
    let derived: EntryDerivedMemo
}

/// Result of opening one ciphertext off the main thread.
nonisolated struct OpenedBody: Sendable {
    let body: String
    let wordCount: Int
    let hasImageMarkup: Bool
    let searchFoldable: Bool

    /// Opens nothing: derives every memoized value of `body` (pure; runs on
    /// worker threads).
    init(body: String) {
        self.body = body
        wordCount = JournalEntry.countWords(body)
        hasImageMarkup = body.contains("![")
        searchFoldable = SearchHaystack.isASCIIFoldable(body)
    }
}

// MARK: - Database Manager

final class DatabaseManager {
    static let shared = DatabaseManager()

    /// Hook the app layer uses to surface write failures to the user. Called on
    /// the main actor with a human-readable message. Failures that occur before
    /// an app layer exists (migrations at first launch) are buffered and
    /// flushed to the first handler that is installed.
    var onError: ((String) -> Void)? {
        didSet {
            guard let onError, !pendingErrors.isEmpty else { return }
            let buffered = pendingErrors
            pendingErrors.removeAll()
            buffered.forEach(onError)
        }
    }
    var pendingErrors: [String] = []
    /// Messages already reported in the open transaction (see `reportError`).
    var reportedInTransaction: Set<String> = []

    /// Reports a failed write. Reporting never changes control flow — inside a
    /// transaction the failure is also flagged for rollback; outside one the
    /// swallow-and-continue behaviour that tests rely on is preserved.
    func reportError(_ message: String) {
        // Messages can quote file names or SQLite text: private in the log.
        OmegaLog.database.error("\(message, privacy: .private)")
        lastErrorMessage = message
        // One operation, one toast: inside a transaction the same failure
        // (e.g. every row of an import hitting the same full disk) is shown
        // once; the outermost endTransaction resets this.
        if transactionDepth > 0 {
            guard reportedInTransaction.insert(message).inserted else { return }
        }
        if let onError {
            onError(message)
        } else {
            // Keep only the most recent few; nothing is listening yet.
            pendingErrors.append(message)
            if pendingErrors.count > 5 { pendingErrors.removeFirst(pendingErrors.count - 5) }
        }
    }

    // MARK: - Read failures

    /// Bumped on every failed read (a statement that would not prepare, or a
    /// step that ended in an error instead of running out of rows). Callers
    /// compare it before and after a fetch: a read that failed must never be
    /// mistaken for "no entries".
    var readFailureCount = 0

    /// Records a failed read: logged (SQLite text is private), counted, never
    /// shown raw to the user — the view model shows fixed wording instead.
    func noteReadFailure(_ context: String) {
        readFailureCount += 1
        let detail = db.map { String(cString: sqlite3_errmsg($0)) } ?? "no connection"
        OmegaLog.database.error("Read failed (\(context, privacy: .public)): \(detail, privacy: .private)")
    }

    /// `prepare` for a read path: a failure is recorded with
    /// `noteReadFailure` instead of silently reading as empty.
    func prepareRead(_ sql: String, context: String = #function) -> OpaquePointer? {
        do {
            return try prepare(sql)
        } catch {
            noteReadFailure(context)
            return nil
        }
    }

    /// Steps `stmt` through every row, then records a failure if the
    /// statement stopped on an error rather than at the end of its rows.
    func forEachRow(_ stmt: OpaquePointer?, context: String = #function, _ body: () -> Void) {
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW {
            body()
            rc = sqlite3_step(stmt)
        }
        if rc != SQLITE_DONE { noteReadFailure(context) }
    }

    /// Runs one UPDATE-style statement with bound parameters, checking the
    /// step result and reporting failures. Returns whether the write landed.
    @discardableResult
    func execChecked(_ sql: String, context: String, bind: (OpaquePointer?) -> Void) -> Bool {
        guard let stmt = try? prepare(sql) else {
            report(.prepare(context: context), detail: lastSQLiteDetail)
            flagTransactionFailure()
            return false
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        if sqlite3_step(stmt) != SQLITE_DONE {
            report(.write(context: context, cause: lastSQLiteCause), detail: lastSQLiteDetail)
            flagTransactionFailure()
            return false
        }
        return true
    }

    /// The SQLite connection. Only touched on the main actor, except by `deinit`,
    /// which runs once nothing else can reach this manager.
    nonisolated(unsafe) var db: OpaquePointer?
    /// Prepared statements by SQL text (see DatabaseManager+StatementCache).
    /// Main actor only, except `deinit`, which finalizes them before closing.
    nonisolated(unsafe) var statementCache: [String: OpaquePointer] = [:]
    /// SQL of cached statements currently checked out (re-entrancy guard).
    var statementsInUse: Set<String> = []
    /// Cache hits since open (tests).
    var statementCacheHits = 0
    var dbPath: String
    var attachmentsDir: String

    // Current schema version — bump when adding migrations
    static let currentSchemaVersion = 14

    /// Entries stay in the trash this long before `purgeExpiredTrash()` removes them.
    static let trashRetentionDays = 30

    /// Set when the database could not be opened, is newer than this app, or a
    /// migration failed / key is unavailable. The app stays launchable; while
    /// `isReadOnly` every write is refused by SQLite (`PRAGMA query_only`).
    var startupError: String?
    /// True when writes are blocked (schema newer than app, failed migration…).
    var isReadOnly = false
    var openFailed = false
    /// Non-nil once the encryption key was found missing/unusable.
    var encryptionKeyError: String?
    /// Last error text reported (for the throwing save variant).
    var lastErrorMessage: String?

    let isPrimaryInstance: Bool
    /// When true, launch-time housekeeping (tag reconcile, trash purge, the
    /// daily backup) waits for `runDeferredMaintenance()` instead of running
    /// inside `bootstrap()` before the first frame. The app's shared instance
    /// defers; tools and tests keep the synchronous behaviour.
    let defersMaintenance: Bool
    /// Set once `runDeferredMaintenance()` has run for this manager.
    var maintenanceDone = false
    /// True while a background backup snapshot is being written.
    var backupInFlight = false
    /// The background daily backup started by deferred maintenance (tests await it).
    var pendingBackupTask: Task<Bool, Never>?
    /// Hourly check that takes the daily backup while the app stays open.
    var autoBackupTimer: Timer?
    /// Set by `shutdown()`; the connection is closed for good.
    var isShutDown = false

    /// `~/Library/Application Support` built from the (container) home folder,
    /// for the never-expected case that Foundation returns no such directory.
    static func fallbackApplicationSupport() -> URL {
        OmegaLog.database.error("No Application Support directory reported; using the home-relative path")
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    static func defaultPaths() -> (db: String, attachments: String, isTest: Bool) {
        // A test runner that has not chosen a test journal gets a throwaway
        // one here, never the journal in Application Support.
        TestRunnerIsolation.ensure()
        let fileManager = FileManager.default
        // Application Support as THIS process sees it: the real folder when
        // unsandboxed, the container's when sandboxed.
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? Self.fallbackApplicationSupport()
        let ownDir = appSupport.appendingPathComponent("OmegaJournal", isDirectory: true)
        let sandboxed = AppEnvironment.isSandboxed
        // Test-mode env vars win; otherwise see MASDataJournalLocation for the
        // legacy-vs-container rules (keeps a direct build on the App Store
        // container's journal when the legacy folder has none).
        let paths = MASDataJournalLocation.resolvePaths(
            environment: ProcessInfo.processInfo.environment,
            isSandboxed: sandboxed,
            legacyDir: sandboxed ? AppEnvironment.legacyJournalDirectory : ownDir,
            containerDir: sandboxed ? ownDir : AppEnvironment.containerJournalDirectory,
            fileExists: { fileManager.fileExists(atPath: $0) })
        // Last line of defence: a test runner stops here rather than open
        // (and write test rows into) the journal in Application Support.
        precondition(paths.isTest || !BiometricAuth.isTestRunnerProcess,
                     "A test runner resolved the real journal location; refusing to open it.")
        // An explicit, test-only override keeps lifecycle integration tests
        // completely isolated from a person's real journal database.
        try? fileManager.createDirectory(atPath: paths.directory, withIntermediateDirectories: true)
        return (paths.databasePath, paths.attachmentsPath, paths.isTest)
    }

    init() {
        let paths = Self.defaultPaths()
        dbPath = paths.db
        attachmentsDir = paths.attachments
        isPrimaryInstance = true
        // The real app opens its window first and tidies up afterwards;
        // test-mode launches keep the synchronous order tests rely on.
        defersMaintenance = !paths.isTest
        if !paths.isTest {
            // Decrypted attachment copies never outlive the session.
            JournalCrypto.installTemporaryFileCleanup()
        }
        bootstrap()
    }

    /// Opens an independent database at an explicit path (tests, tooling).
    /// The shared instance remains the only one the app uses.
    init(databasePath: String, attachmentsPath: String, defersMaintenance: Bool = false) {
        dbPath = databasePath
        attachmentsDir = attachmentsPath
        isPrimaryInstance = false
        self.defersMaintenance = defersMaintenance
        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: databasePath).deletingLastPathComponent(), withIntermediateDirectories: true)
        bootstrap()
    }

    func bootstrap() {
        try? FileManager.default.createDirectory(atPath: attachmentsDir, withIntermediateDirectories: true)
        if isPrimaryInstance {
            // Decrypted restore/verify/import copies a crash left next to the journal.
            Self.removeStagingLeftovers(in: URL(fileURLWithPath: dbPath).deletingLastPathComponent())
        }
        openDatabase()
        guard !openFailed else { return }
        JournalCrypto.registerEncryptedDataProbe(owner: self) { [weak self] in self?.hasEncryptedRows() ?? false }
        runMigrations()
        guard !isReadOnly else { return }
        enableFTSSecureDeleteIfSupported()
        // Only migrations must finish before the UI; the full tag scan, the
        // trash purge and the daily backup run after the first frame — the
        // first window's onAppear calls `runDeferredMaintenance`
        // (W2DataMaintenance.swift).
        if !defersMaintenance {
            runDeferredMaintenance()
        }
    }

    func openDatabase() {
        // Another file may be opened here (restore, import): nothing cached
        // from the previous one may be reused.
        clearBodyCache()
        schemaFacts.removeAll()
        // Statements belong to the connection being replaced.
        finalizeCachedStatements()
        openFailed = false
        isReadOnly = false
        startupError = nil
        if sqlite3_open(dbPath, &db) != SQLITE_OK {
            let msg = String(cString: sqlite3_errmsg(db))
            openFailed = true
            isReadOnly = true
            let failure = DataFailure.open(cause: lastSQLiteCause)
            startupError = failure.message
            report(failure, detail: msg)
            return
        }
        exec("PRAGMA busy_timeout=5000;")
        // SQLite silently opens an unwritable file read-only; say so up front
        // instead of letting every later save fail without explanation.
        if sqlite3_db_readonly(db, "main") == 1 {
            enterReadOnlyMode("The journal file is read-only, so changes can't be saved. Check its permissions, then reopen Omega Journal.")
            return
        }
        exec("PRAGMA journal_mode=WAL;")
        exec("PRAGMA synchronous=NORMAL;")
        exec("PRAGMA foreign_keys=ON;")
        // Deleted entry text should not linger in free pages of the file.
        exec("PRAGMA secure_delete=ON;")
        applyPerformancePragmas()
    }

    /// Refuses further writes on this connection and records why.
    func enterReadOnlyMode(_ reason: String) {
        // Keep the first, most specific reason (e.g. "file is read-only")
        // rather than a later generic consequence of it.
        if !isReadOnly || startupError == nil { startupError = reason }
        isReadOnly = true
        _ = sqlite3_exec(db, "PRAGMA query_only=ON;", nil, nil, nil)
        reportError(reason)
    }

    /// True when any row holds an encrypted body — used to refuse minting a
    /// replacement key that would orphan that data.
    /// Fails CLOSED: when the question can't be answered (closed connection,
    /// prepare or step error) the answer is "yes", so a key lookup failure is
    /// never taken as permission to mint a fresh key over encrypted data.
    ///
    /// Counts every place the journal key seals data — each column in
    /// `JournalCrypto.encryptedColumns` (entry bodies AND version history)
    /// plus `enc1:` settings — not just entry bodies. A journal holding only
    /// revisions or sealed settings would otherwise look empty, and a fresh
    /// key would orphan them. This only ever turns a "no" into a "yes", so
    /// the guard can get stricter, never looser.
    func hasEncryptedRows() -> Bool {
        func unknown() -> Bool {
            OmegaLog.encryption.error("Couldn't check for encrypted entries; assuming they exist")
            return true
        }
        guard db != nil else { return unknown() }
        for sealed in JournalCrypto.encryptedColumns {
            // A table that doesn't exist yet (brand-new file) provably holds nothing.
            switch schemaHasTable(sealed.table) {
            case .some(false): continue
            case .none: return unknown()
            case .some(true): break
            }
            switch anyRow("SELECT 1 FROM \(sealed.table) WHERE \(sealed.column) IS NOT NULL LIMIT 1;") {
            case .some(true): return true
            case .some(false): continue
            case .none: return unknown()
            }
        }
        let prefix = Self.encryptedSettingPrefix
        switch schemaHasTable("settings") {
        case .some(false): return false
        case .none: return unknown()
        case .some(true): break
        }
        return anyRow("SELECT 1 FROM settings WHERE substr(value, 1, \(prefix.count)) = '\(prefix)' LIMIT 1;") ?? unknown()
    }

    /// Whether `sql` yields a row; nil when the question can't be answered.
    private func anyRow(_ sql: String) -> Bool? {
        guard let stmt = try? prepare(sql) else { return nil }
        defer { sqlite3_finalize(stmt) }
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: return nil
        }
    }

    /// Whether the schema (temp or main) has a table or view `name`; nil
    /// when that can't be read. Uncached on purpose: the mint guard must
    /// see the live schema.
    private func schemaHasTable(_ name: String) -> Bool? {
        guard let stmt = try? prepare("SELECT 1 FROM sqlite_temp_master WHERE name = ?1 UNION ALL SELECT 1 FROM sqlite_master WHERE type IN ('table', 'view') AND name = ?1;") else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: name)
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: return nil
        }
    }

    /// Entries whose stored ciphertext could not be decrypted on their last
    /// read (wrong/missing key, corruption). Their bodies show as empty in
    /// the model but the stored ciphertext is preserved by `saveEntry`.
    var unreadableEntryIds: Set<String> = []

    /// Decrypted bodies by entry id, each valid only for the exact ciphertext
    /// it was opened from (see `resolveBodies`). Lets a reload skip AES for
    /// every unchanged row. In memory only; cleared when the connection is
    /// reopened.
    /// Bounded (least-recently-used, byte budget) — see `W2DataBodyCache`.
    let bodyCache = W2DataBodyCache()
    /// Cached schema probes (see `SchemaFacts`, DatabaseManager+Query).
    var schemaFacts = SchemaFacts()

    // MARK: - SQL Helpers

    /// Failures are reported and flag the open transaction for rollback, so callers
    /// only need the result when they branch on it.
    @discardableResult
    func exec(_ sql: String) -> Bool {
        if SchemaFacts.isSchemaChange(sql) { schemaFacts.removeAll() }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            report(.statement(cause: lastSQLiteCause), detail: msg)
            flagTransactionFailure()
            return false
        }
        return true
    }

    func prepare(_ sql: String) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            let msg = String(cString: sqlite3_errmsg(db))
            throw SQLiteError.message("Prepare failed: \(msg)\nSQL: \(sql)")
        }
        return stmt
    }

    func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
    }

    func bindBlob(_ stmt: OpaquePointer?, index: Int32, value: Data) {
        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let bound = value.withUnsafeBytes { raw in sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(raw.count), SQLITE_TRANSIENT) }
        if bound != SQLITE_OK {
            report(.write(context: "Couldn't store encrypted data", cause: lastSQLiteCause), detail: lastSQLiteDetail)
        }
    }

    func blobAt(_ stmt: OpaquePointer?, index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        guard let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, index)))
    }

    /// Runs a one-shot statement with the given text parameters bound left-to-right
    /// (1, 2, 3…). Failures do not throw or log; inside a transaction they flag it for rollback — used for internal mutations where the
    /// caller doesn't need the result. Internal (not private) so the tag-storage
    /// reconciliation and its tests can simulate historical write patterns.
    func execParameterized(_ sql: String, _ values: String...) {
        guard let stmt = try? prepare(sql) else {
            flagTransactionFailure()
            return
        }
        defer { sqlite3_finalize(stmt) }
        for (i, v) in values.enumerated() { bindText(stmt, index: Int32(i + 1), value: v) }
        if sqlite3_step(stmt) != SQLITE_DONE {
            flagTransactionFailure()
        }
    }

    // MARK: - Transactions

    /// Depth of the active transaction stack. The connection is
    /// single-threaded (every caller is on the main actor), so a plain counter
    /// is sufficient; re-entrancy lets composed mutations each request their
    /// own transaction and still behave correctly when nested inside a larger
    /// one (only the outermost begin/commit touches SQLite).
    var transactionDepth = 0
    /// Set when any statement fails inside the active transaction. The
    /// outermost unwind then rolls back instead of committing a partial write.
    /// Failures outside a transaction keep the historical swallow-and-continue
    /// behaviour (tests rely on simulating failed writes that way).
    var transactionFailed = false

    func flagTransactionFailure() {
        if transactionDepth > 0 { transactionFailed = true }
    }

    func beginTransaction() {
        if transactionDepth == 0 {
            pendingFileRemovals.removeAll()
            if !exec("BEGIN IMMEDIATE TRANSACTION;") { transactionFailed = true }
        }
        transactionDepth += 1
    }

    /// Files to delete once the OUTERMOST transaction has committed. Removing
    /// them inside the transaction would destroy data a rollback then restores
    /// rows for.
    var pendingFileRemovals: [String] = []

    /// Must be balanced with `beginTransaction` — wrap bodies in
    /// `defer { endTransaction() }` so early returns cannot strand an open
    /// transaction (an open one would buffer every later write uncommitted).
    /// Returns true when nothing failed: at the outermost level that means
    /// COMMIT succeeded; when nested it means no failure has been flagged yet.
    @discardableResult
    func endTransaction() -> Bool {
        guard transactionDepth > 0 else { return true }
        transactionDepth -= 1
        guard transactionDepth == 0 else { return !transactionFailed }
        var committed = false
        if transactionFailed {
            _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
        } else {
            committed = sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK
            if !committed {
                report(.commit(cause: lastSQLiteCause), detail: lastSQLiteDetail)
                _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            }
        }
        transactionFailed = false
        reportedInTransaction.removeAll()
        let files = pendingFileRemovals
        pendingFileRemovals.removeAll()
        if committed {
            for path in files { try? FileManager.default.removeItem(atPath: path) }
        }
        return committed
    }

    // MARK: - Test hooks

    // The error-propagation tests need to make real writes fail. Renaming the
    // table makes every statement referencing it a prepare error while keeping
    // ALL data intact — unlike DROP COLUMN, which would destroy column values
    // other concurrently-running test suites may still be reading. Must always
    // be paired with `restoreTableForTesting` before the test returns.
    #if DEBUG
    func sabotageTableForTesting(_ table: String) {
        exec("ALTER TABLE \(table) RENAME TO \(table)_sabotaged;")
    }

    func restoreTableForTesting(_ table: String) {
        exec("ALTER TABLE \(table)_sabotaged RENAME TO \(table);")
    }

    /// Re-writes a body as legacy plaintext (NULL body_enc) to simulate a
    /// pre-V8 row; the normal save path then re-encrypts it on next write.
    /// Used by EncryptionAtRestTests to exercise the upgrade path.
    func legacyPlaintextForTesting(id: String, body: String) {
        execChecked("UPDATE entries SET body = ?, body_enc = NULL WHERE id = ?;", context: "Legacy plaintext write failed") { stmt in
            bindText(stmt, index: 1, value: body)
            bindText(stmt, index: 2, value: id)
        }
    }

    /// Flushes the WAL into the main DB file so tests can assert on the
    /// on-disk bytes (WAL otherwise buffers recent writes).
    func checkpointForTesting() {
        exec("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    func vacuumForTesting() {
        exec("VACUUM;")
    }

    var attachmentsDirectoryForTesting: String { attachmentsDir }

    /// Overwrites a row's ciphertext (simulates corruption / wrong key).
    func corruptBodyForTesting(id: String) {
        execChecked("UPDATE entries SET body_enc = ? WHERE id = ?;", context: "corrupt") { stmt in
            bindBlob(stmt, index: 1, value: Data(repeating: 0xAB, count: 64))
            bindText(stmt, index: 2, value: id)
        }
    }

    func rawBodyEncForTesting(id: String) -> Data? {
        queryFirst("SELECT body_enc FROM entries WHERE id = ?;", recordFailure: false,
                   bind: { self.bindText($0, index: 1, value: id) }) { $0.blob(0) } ?? nil
    }

    func scalarIntForTesting(_ sql: String) -> Int {
        scalarInt(sql, recordFailure: false).map(Int.init) ?? -1
    }

    func setSchemaVersionForTesting(_ v: Int) { _ = setSchemaVersion(v) }

    func setAttachmentsDirectoryForTesting(_ path: String) {
        attachmentsDir = path
    }
    #endif


    var databasePath: String { dbPath }

    deinit {
        JournalCrypto.unregisterEncryptedDataProbe(owner: self)
        // sqlite3_close refuses while statements are alive.
        for stmt in statementCache.values { sqlite3_finalize(stmt) }
        sqlite3_close(db)
    }
}
