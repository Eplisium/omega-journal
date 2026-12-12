import Foundation
import SQLite3
import CryptoKit
import OmegaJournalCore

// MARK: - Plaintext-free database snapshots
//
// Backups used to `VACUUM INTO` a file under backups/ and seal it in place, so a
// plaintext copy of the database (titles, tags, metadata — and, for very old
// rows, bodies) sat on disk until the seal finished, and a crash left it there.
//
// A snapshot is now built on a separate connection, entirely in memory: the
// compacted copy (VACUUM INTO still drops freed pages, so pre-encryption
// plaintext never rides along) goes into a process-private `memdb` database,
// is serialized to bytes, sealed and written once — already encrypted. When
// the memdb route is unavailable the copy is staged in the 0700 JournalCrypto
// temp directory instead and removed as soon as it is read.
//
// Everything here is nonisolated and touches no shared state, so the daily
// backup can run it off the main actor (WAL readers never block the writer).

nonisolated enum DatabaseSnapshot {
    enum SnapshotError: Error, LocalizedError, Equatable {
        case open(String)
        case copy(String)
        case serialize
        case seal
        case write(String)

        var errorDescription: String? {
            switch self {
            case .open(let m): return "Could not open the journal for a backup: \(m)"
            case .copy(let m): return "Could not copy the journal: \(m)"
            case .serialize: return "Could not read the backup copy."
            case .seal: return "Could not encrypt the backup."
            case .write(let m): return "Could not write the backup: \(m)"
            }
        }
    }

    /// First 16 bytes of every plaintext SQLite database file.
    static let sqliteHeader = Data("SQLite format 3\0".utf8)

    static func isPlaintextDatabase(_ data: Data) -> Bool { data.starts(with: sqliteHeader) }

    /// Whether the file at `url` starts with the plaintext SQLite header (reads 16 bytes).
    static func fileIsPlaintextDatabase(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: sqliteHeader.count)) ?? Data()
        return head == sqliteHeader
    }

    /// Where the fallback route stages its short-lived plaintext copy: a
    /// subfolder of the 0700 JournalCrypto temp directory (swept on launch,
    /// lock and quit).
    static var stagingDirectory: URL {
        JournalCrypto.temporaryDirectory.appendingPathComponent("snapshots", isDirectory: true)
    }

    /// Test hook: skip the in-memory route and exercise the staged fallback.
    nonisolated(unsafe) static var forceStagedCopyForTesting = false
    /// Test hook: how the most recent image was produced.
    nonisolated(unsafe) static var lastRouteForTesting: Route?

    enum Route: Equatable { case memory, staged }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    // MARK: Image

    /// A compacted, serialized copy of the database at `path` (its committed
    /// state). Opens its own read-only connection; never writes the copy
    /// anywhere but memory, or briefly the private staging directory.
    static func compactedImage(ofDatabaseAt path: String) throws -> Data {
        var source: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(path, &source, flags, nil) == SQLITE_OK, let src = source else {
            let message = source.map { String(cString: sqlite3_errmsg($0)) } ?? "no connection"
            sqlite3_close(source)
            throw SnapshotError.open(message)
        }
        defer { sqlite3_close(src) }
        sqlite3_busy_timeout(src, 5000)

        if !forceStagedCopyForTesting, let image = try? memoryImage(from: src) {
            lastRouteForTesting = .memory
            return image
        }
        let image = try stagedImage(from: src)
        lastRouteForTesting = .staged
        return image
    }

    /// VACUUM INTO a process-private, named memdb database, then serialize it.
    private static func memoryImage(from src: OpaquePointer) throws -> Data {
        // A memdb name starting with "/" is shared by every connection in this
        // process, so `holder` keeps it alive after VACUUM's own handle closes.
        let uri = "file:/oj-w2-snapshot-\(UUID().uuidString)?vfs=memdb"
        var holderHandle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(uri, &holderHandle, flags, nil) == SQLITE_OK, let holder = holderHandle else {
            sqlite3_close(holderHandle)
            throw SnapshotError.open("memdb unavailable")
        }
        defer { sqlite3_close(holder) }
        try vacuum(src, into: uri)
        var size: sqlite3_int64 = 0
        guard let bytes = sqlite3_serialize(holder, "main", &size, 0) else { throw SnapshotError.serialize }
        defer { sqlite3_free(bytes) }
        let image = Data(bytes: bytes, count: Int(size))
        guard isPlaintextDatabase(image) else { throw SnapshotError.serialize }
        return image
    }

    /// Fallback: VACUUM INTO a file in the private staging directory, read it,
    /// remove it. Only this directory ever holds the plaintext copy.
    private static func stagedImage(from src: OpaquePointer) throws -> Data {
        let fm = FileManager.default
        let dir = stagingDirectory
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: JournalCrypto.temporaryDirectory.path)
        } catch {
            throw SnapshotError.write(error.localizedDescription)
        }
        let file = dir.appendingPathComponent("snapshot-\(UUID().uuidString).sqlite3")
        defer {
            for suffix in ["", "-journal", "-wal", "-shm"] { try? fm.removeItem(atPath: file.path + suffix) }
        }
        try vacuum(src, into: file.path)
        guard let image = try? Data(contentsOf: file), isPlaintextDatabase(image) else { throw SnapshotError.serialize }
        return image
    }

    private static func vacuum(_ src: OpaquePointer, into target: String) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(src, "VACUUM INTO ?;", -1, &stmt, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(src))
            sqlite3_finalize(stmt)
            throw SnapshotError.copy(message)
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, target, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw SnapshotError.copy(String(cString: sqlite3_errmsg(src))) }
    }

    // MARK: Seal + write

    /// `JournalCrypto.encrypt`'s format (AES-GCM combined, no extra data) with an
    /// already-resolved key, so `decryptBackup`/restore open it unchanged.
    static func seal(_ data: Data, key: SymmetricKey) throws -> Data {
        do {
            return try JournalCrypto.seal(data, key: key)
        } catch {
            throw SnapshotError.seal
        }
    }

    /// Builds, seals and atomically writes a snapshot of `path` to `url`. The
    /// destination only ever receives sealed bytes.
    static func writeSealedSnapshot(ofDatabaseAt path: String, to url: URL, key: SymmetricKey) throws {
        let sealed = try seal(try compactedImage(ofDatabaseAt: path), key: key)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try sealed.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw SnapshotError.write(error.localizedDescription)
        }
    }

    // MARK: In-memory inspection

    /// Opens a serialized database image read-only in memory (no file). The
    /// caller must `sqlite3_close` the handle.
    static func openImage(_ image: Data) -> OpaquePointer? {
        guard isPlaintextDatabase(image), image.count >= 100 else { return nil }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(":memory:", &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let h = handle else {
            sqlite3_close(handle)
            return nil
        }
        var copy = image
        // A WAL-mode header (bytes 18/19 == 2) can't be read without a -wal
        // file; the image is complete, so mark it rollback-mode for reading.
        // (Data's own subscript: the raw-buffer one is ambiguous on Swift 6.2.)
        for offset in [18, 19] {
            let i = copy.startIndex + offset
            if copy[i] == 2 { copy[i] = 1 }
        }
        guard let buffer = sqlite3_malloc64(sqlite3_uint64(copy.count)) else { sqlite3_close(h); return nil }
        copy.withUnsafeBytes { raw in buffer.copyMemory(from: raw.baseAddress!, byteCount: copy.count) }
        let flags = UInt32(SQLITE_DESERIALIZE_FREEONCLOSE | SQLITE_DESERIALIZE_READONLY)
        guard sqlite3_deserialize(h, "main", buffer.assumingMemoryBound(to: UInt8.self),
                                  sqlite3_int64(copy.count), sqlite3_int64(copy.count), flags) == SQLITE_OK else {
            sqlite3_close(h)
            return nil
        }
        return h
    }
}
