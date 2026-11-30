import Foundation
import SQLite3
import CryptoKit
import OmegaJournalCore

// MARK: - Portable backups (.ojbackup)
//
// Device backups are sealed with this Mac's Keychain key and leave the
// attachments out, so they can't be restored anywhere else. A portable backup
// bundles everything a journal needs — a compacted database snapshot, every
// attachment file and the journal key that seals both — inside one container
// sealed with a passphrase the user chooses (PassphraseVault: PBKDF2-SHA256 +
// AES-GCM). On another Mac the passphrase opens it, and the bodies, version
// history and attachments are re-sealed with that Mac's own key while
// restoring. The passphrase-sealed payload is only ever handled in memory.
//
// Payload layout (inside the vault): "OJPB1\n" | records…
//   record = kind (UInt8) | name length (UInt32 BE) | name UTF-8 | data length (UInt64 BE) | data
//   kinds: 1 manifest (JSON), 2 journal key (32 bytes), 3 database image,
//          4 attachment file (name "<attachment id>/<filename>", bytes sealed with the journal key)

nonisolated enum W2DataPortableBackup {
    static let fileExtension = "ojbackup"
    static let payloadMagic = Data("OJPB1\n".utf8)
    static let formatVersion = 1

    enum Kind: UInt8 { case manifest = 1, key = 2, database = 3, attachment = 4 }

    struct Manifest: Codable, Equatable {
        var formatVersion: Int
        var createdAt: Date
        var appVersion: String
        var schemaVersion: Int
        var entryCount: Int
        var attachmentCount: Int
        /// Attachment rows whose file was missing or unreadable when the backup was made.
        var missingAttachments: Int
    }

    struct Contents {
        var manifest: Manifest
        var key: SymmetricKey
        var database: Data
        /// (attachment id, filename, sealed bytes).
        var attachments: [(id: String, filename: String, sealed: Data)]
    }

    enum PortableError: Error, LocalizedError, Equatable {
        case notPortableBackup
        case encryptedExport
        case damaged(String)
        case newerFormat
        case unavailable(String)

        var errorDescription: String? {
            switch self {
            case .notPortableBackup: return "This file is not an Omega Journal portable backup."
            case .encryptedExport: return "This is an encrypted export (.ojenc), not a portable backup. Use Import › Encrypted Export instead."
            case .damaged(let m): return "The portable backup is damaged: \(m)"
            case .newerFormat: return "This portable backup was made by a newer version of Omega Journal."
            case .unavailable(let m): return m
            }
        }
    }

    // MARK: Encode / decode

    static func encode(_ contents: Contents) throws -> Data {
        var out = payloadMagic
        func append(_ kind: Kind, _ name: String, _ data: Data) {
            out.append(kind.rawValue)
            let nameBytes = Data(name.utf8)
            var n = UInt32(nameBytes.count).bigEndian
            out.append(Data(bytes: &n, count: 4))
            out.append(nameBytes)
            var len = UInt64(data.count).bigEndian
            out.append(Data(bytes: &len, count: 8))
            out.append(data)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        append(.manifest, "manifest.json", try encoder.encode(contents.manifest))
        append(.key, "journal.key", contents.key.withUnsafeBytes { Data($0) })
        append(.database, "journal.sqlite3", contents.database)
        for a in contents.attachments { append(.attachment, "\(a.id)/\(a.filename)", a.sealed) }
        return out
    }

    static func decode(_ payload: Data) throws -> Contents {
        guard payload.starts(with: payloadMagic) else {
            if payload.first == UInt8(ascii: "{") { throw PortableError.encryptedExport }
            throw PortableError.notPortableBackup
        }
        var cursor = payload.startIndex + payloadMagic.count
        func take(_ count: Int) throws -> Data {
            guard count >= 0, payload.endIndex - cursor >= count else { throw PortableError.damaged("it ends early") }
            defer { cursor += count }
            return payload.subdata(in: cursor..<cursor + count)
        }
        func uint(_ bytes: Data) -> UInt64 { bytes.reduce(0) { ($0 << 8) | UInt64($1) } }
        var manifest: Manifest?
        var key: SymmetricKey?
        var database: Data?
        var attachments: [(id: String, filename: String, sealed: Data)] = []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        while cursor < payload.endIndex {
            let kindByte = try take(1)[0]
            let nameLength = uint(try take(4))
            guard nameLength <= 4096 else { throw PortableError.damaged("a record name is too long") }
            guard let name = String(data: try take(Int(nameLength)), encoding: .utf8) else {
                throw PortableError.damaged("a record name is unreadable")
            }
            let length = uint(try take(8))
            guard length <= UInt64(payload.count) else { throw PortableError.damaged("a record is larger than the file") }
            let data = try take(Int(length))
            switch Kind(rawValue: kindByte) {
            case .manifest:
                guard let m = try? decoder.decode(Manifest.self, from: data) else { throw PortableError.damaged("unreadable manifest") }
                manifest = m
            case .key:
                guard data.count == 32 else { throw PortableError.damaged("bad key record") }
                key = SymmetricKey(data: data)
            case .database:
                database = data
            case .attachment:
                let parts = name.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 2 else { throw PortableError.damaged("bad attachment record") }
                attachments.append((parts[0], parts[1], data))
            case nil:
                continue // A newer record kind this build doesn't know: skip it.
            }
        }
        guard let manifest, let key, let database else { throw PortableError.damaged("required parts are missing") }
        guard manifest.formatVersion <= formatVersion else { throw PortableError.newerFormat }
        return Contents(manifest: manifest, key: key, database: database, attachments: attachments)
    }

    // MARK: Build

    /// Builds a portable backup of the journal at `dbPath` (its committed
    /// state) and the attachment files under `attachmentsDir`. `key` is the
    /// key the journal is sealed with. Runs anywhere (no main-actor state).
    static func make(dbPath: String, attachmentsDir: String, key: SymmetricKey, passphrase: String,
                     appVersion: String, iterations: UInt32 = PassphraseVault.defaultIterations,
                     now: Date = Date()) throws -> (data: Data, manifest: Manifest) {
        guard !passphrase.isEmpty else { throw PassphraseVault.VaultError.emptyPassphrase }
        let image = try W2DataSnapshot.compactedImage(ofDatabaseAt: dbPath)
        guard let handle = W2DataSnapshot.openImage(image) else { throw PortableError.damaged("the snapshot can't be read") }
        defer { sqlite3_close(handle) }
        let schema = (try? DatabaseManager.validateDatabase(handle, maxVersion: Int.max)) ?? 0
        var rows: [(id: String, filename: String)] = []
        var st: OpaquePointer?
        if sqlite3_prepare_v2(handle, "SELECT id, filename FROM attachments;", -1, &st, nil) == SQLITE_OK {
            while sqlite3_step(st) == SQLITE_ROW {
                guard let i = sqlite3_column_text(st, 0), let f = sqlite3_column_text(st, 1) else { continue }
                rows.append((String(cString: i), String(cString: f)))
            }
        }
        sqlite3_finalize(st)
        var entryCount = 0
        if sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM entries;", -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW {
            entryCount = Int(sqlite3_column_int64(st, 0))
        }
        sqlite3_finalize(st)

        var attachments: [(id: String, filename: String, sealed: Data)] = []
        var missing = 0
        for row in rows {
            guard let url = DatabaseManager.attachmentFileURL(in: attachmentsDir, id: row.id, filename: row.filename),
                  let sealed = try? Data(contentsOf: url),
                  (try? AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key)) != nil else {
                missing += 1
                continue
            }
            attachments.append((row.id, row.filename, sealed))
        }
        let manifest = Manifest(formatVersion: formatVersion, createdAt: now, appVersion: appVersion, schemaVersion: schema,
                                entryCount: entryCount, attachmentCount: attachments.count, missingAttachments: missing)
        let payload = try encode(Contents(manifest: manifest, key: key, database: image, attachments: attachments))
        return (try PassphraseVault.seal(payload, passphrase: passphrase, iterations: iterations), manifest)
    }

    /// Opens a portable backup with its passphrase (in memory only).
    static func open(_ sealed: Data, passphrase: String) throws -> Contents {
        guard PassphraseVault.isVault(sealed) else { throw PortableError.notPortableBackup }
        return try decode(try PassphraseVault.open(sealed, passphrase: passphrase))
    }

    // MARK: Re-key

    /// Re-seals every encrypted column of the database file at `path` from
    /// `source` to `target` (entry bodies and version history). Returns how
    /// many values could not be opened with `source` (left as they were).
    @discardableResult
    static func rekeyDatabase(at path: String, from source: SymmetricKey, to target: SymmetricKey) throws -> Int {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let h = handle else {
            sqlite3_close(handle)
            throw PortableError.damaged("the database can't be opened")
        }
        defer {
            _ = sqlite3_exec(h, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil)
            sqlite3_close(h)
        }
        func table(_ name: String) -> Bool {
            var st: OpaquePointer?
            defer { sqlite3_finalize(st) }
            guard sqlite3_prepare_v2(h, "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?;", -1, &st, nil) == SQLITE_OK else { return false }
            sqlite3_bind_text(st, 1, name, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            return sqlite3_step(st) == SQLITE_ROW
        }
        guard sqlite3_exec(h, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else { throw PortableError.damaged("the database is busy") }
        var unreadable = 0
        var failed = false
        for t in ["entries", "entry_revisions"] where table(t) {
            var sel: OpaquePointer?
            var upd: OpaquePointer?
            defer { sqlite3_finalize(sel); sqlite3_finalize(upd) }
            guard sqlite3_prepare_v2(h, "SELECT rowid, body_enc FROM \(t) WHERE body_enc IS NOT NULL;", -1, &sel, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(h, "UPDATE \(t) SET body_enc = ? WHERE rowid = ?;", -1, &upd, nil) == SQLITE_OK else {
                failed = true; break
            }
            var updates: [(Int64, Data)] = []
            while sqlite3_step(sel) == SQLITE_ROW {
                let rowid = sqlite3_column_int64(sel, 0)
                let count = Int(sqlite3_column_bytes(sel, 1))
                guard let bytes = sqlite3_column_blob(sel, 1), count > 0 else { continue }
                let blob = Data(bytes: bytes, count: count)
                guard let plain = try? AES.GCM.open(AES.GCM.SealedBox(combined: blob), using: source),
                      let resealed = try? AES.GCM.seal(plain, using: target).combined else {
                    unreadable += 1
                    continue
                }
                updates.append((rowid, resealed))
            }
            for (rowid, sealed) in updates {
                sqlite3_reset(upd)
                _ = sealed.withUnsafeBytes { raw in
                    sqlite3_bind_blob(upd, 1, raw.baseAddress, Int32(raw.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
                sqlite3_bind_int64(upd, 2, rowid)
                if sqlite3_step(upd) != SQLITE_DONE { failed = true; break }
            }
            if failed { break }
        }
        // Settings sealed with the journal key (`setEncryptedSetting`).
        if !failed, table("settings") {
            var sel: OpaquePointer?
            var upd: OpaquePointer?
            defer { sqlite3_finalize(sel); sqlite3_finalize(upd) }
            let prefix = DatabaseManager.encryptedSettingPrefix
            if sqlite3_prepare_v2(h, "SELECT key, value FROM settings WHERE substr(value, 1, \(prefix.count)) = '\(prefix)';", -1, &sel, nil) == SQLITE_OK,
               sqlite3_prepare_v2(h, "UPDATE settings SET value = ? WHERE key = ?;", -1, &upd, nil) == SQLITE_OK {
                var updates: [(String, String)] = []
                while sqlite3_step(sel) == SQLITE_ROW {
                    guard let k = sqlite3_column_text(sel, 0), let v = sqlite3_column_text(sel, 1) else { continue }
                    let value = String(cString: v)
                    guard let blob = Data(base64Encoded: String(value.dropFirst(prefix.count))),
                          let plain = try? AES.GCM.open(AES.GCM.SealedBox(combined: blob), using: source),
                          let resealed = try? AES.GCM.seal(plain, using: target).combined else { unreadable += 1; continue }
                    updates.append((String(cString: k), prefix + resealed.base64EncodedString()))
                }
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                for (key, value) in updates {
                    sqlite3_reset(upd)
                    sqlite3_bind_text(upd, 1, value, -1, transient)
                    sqlite3_bind_text(upd, 2, key, -1, transient)
                    if sqlite3_step(upd) != SQLITE_DONE { failed = true; break }
                }
            }
        }
        guard !failed, sqlite3_exec(h, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
            _ = sqlite3_exec(h, "ROLLBACK;", nil, nil, nil)
            throw PortableError.damaged("its entries could not be re-encrypted for this Mac")
        }
        return unreadable
    }
}

/// What a portable restore did.
nonisolated struct W2DataPortableRestoreReport: Equatable {
    var entries = 0
    var attachmentsRestored = 0
    var attachmentsFailed = 0
    var unreadableValues = 0
    var missingAtBackup = 0
    var rekeyed = false

    var summary: String {
        var head = "Restored \(entries) \(entries == 1 ? "entry" : "entries")"
        if attachmentsRestored > 0 {
            head += " and \(attachmentsRestored) \(attachmentsRestored == 1 ? "attachment" : "attachments")"
        }
        var problems: [String] = []
        let lostFiles = attachmentsFailed + missingAtBackup
        if lostFiles > 0 { problems.append("\(lostFiles) \(lostFiles == 1 ? "attachment was" : "attachments were") missing or unreadable") }
        if unreadableValues > 0 { problems.append("\(unreadableValues) stored \(unreadableValues == 1 ? "text" : "texts") couldn't be decrypted") }
        return problems.isEmpty ? head : head + " — " + problems.joined(separator: ", ")
    }
}

extension DatabaseManager {
    /// Writes a portable backup of this journal to `url`. Does the snapshot,
    /// key derivation and sealing off the main actor.
    func createPortableBackup(to url: URL, passphrase: String,
                              iterations: UInt32 = PassphraseVault.defaultIterations) async throws -> W2DataPortableBackup.Manifest {
        guard !openFailed, db != nil else { throw W2DataPortableBackup.PortableError.unavailable("The journal is not open.") }
        guard !passphrase.isEmpty else { throw PassphraseVault.VaultError.emptyPassphrase }
        let key = try JournalCrypto.key()
        let path = dbPath, attachments = attachmentsDir, version = ExportManager.appVersion
        return try await Task.detached(priority: .userInitiated) {
            let made = try W2DataPortableBackup.make(dbPath: path, attachmentsDir: attachments, key: key,
                                                     passphrase: passphrase, appVersion: version, iterations: iterations)
            try made.data.write(to: url, options: .atomic)
            return made.manifest
        }.value
    }

    /// Replaces this journal with a portable backup. Nothing is touched until
    /// the file has been opened with the passphrase and its database checked;
    /// then the current journal is snapshotted (Backups › "Before restore"),
    /// the database is swapped in (re-sealed with this Mac's key when it came
    /// from another one) and its attachment files are written. The caller must
    /// reload all published state afterwards.
    @discardableResult
    func restorePortableBackup(_ sealed: Data, passphrase: String) throws -> W2DataPortableRestoreReport {
        JournalCrypto.resetKeyFailureCache()
        let contents = try W2DataPortableBackup.open(sealed, passphrase: passphrase)
        let verification = try Self.verifyDatabaseImage(contents.database)
        let localKey = try JournalCrypto.key()
        let sourceKey = contents.key
        let sameKey = sourceKey.withUnsafeBytes { a in localKey.withUnsafeBytes { b in a.elementsEqual(b) } }
        var report = W2DataPortableRestoreReport()
        report.entries = verification.entryCount
        report.missingAtBackup = contents.manifest.missingAttachments
        report.rekeyed = !sameKey
        try restoreDatabaseImage(contents.database, prepare: sameKey ? nil : { staged in
            report.unreadableValues = try W2DataPortableBackup.rekeyDatabase(at: staged, from: sourceKey, to: localKey)
        })
        let fm = FileManager.default
        for a in contents.attachments {
            guard let url = Self.attachmentFileURL(in: attachmentsDir, id: a.id, filename: a.filename) else {
                report.attachmentsFailed += 1; continue
            }
            do {
                let bytes: Data
                if sameKey {
                    bytes = a.sealed
                } else {
                    let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: a.sealed), using: sourceKey)
                    guard let resealed = try AES.GCM.seal(plain, using: localKey).combined else { throw CocoaError(.coderInvalidValue) }
                    bytes = resealed
                }
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: url, options: .atomic)
                report.attachmentsRestored += 1
            } catch {
                report.attachmentsFailed += 1
            }
        }
        return report
    }
}
