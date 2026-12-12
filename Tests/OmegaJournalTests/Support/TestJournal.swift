import AppKit
import Foundation
import SQLite3
@testable import OmegaJournal

// MARK: - Private test journals

/// One throwaway journal for a test that must not share the run-wide `.shared`
/// database (it asserts on counts, empty lists or settings, or keeps unsaved
/// entries alive across a debounce).
///
/// The folder lives under `TestSharedEnvironment.root/private/`, so the next
/// run's stale-run sweep removes it even when a test crashes before `remove()`.
///
///     let journal = TestJournal("browse")
///     defer { journal.remove() }
///     let vm = journal.vm
///
/// or scoped: `try withTestJournal("browse") { journal in … }`.
@MainActor
final class TestJournal {
    let directory: URL
    let db: DatabaseManager
    /// Built on first use, over `db`.
    private(set) lazy var vm = JournalViewModel(database: db)

    var databasePath: String { db.databasePath }

    init(_ label: String = "journal", defersMaintenance: Bool = false) {
        directory = TestJournal.makeDirectory(label)
        db = DatabaseManager(databasePath: directory.appendingPathComponent(TestJournal.databaseFileName).path,
                             attachmentsPath: directory.appendingPathComponent("attachments", isDirectory: true).path,
                             defersMaintenance: defersMaintenance)
    }

    /// A path inside this journal's folder (not created).
    func url(_ name: String, isDirectory: Bool = false) -> URL {
        directory.appendingPathComponent(name, isDirectory: isDirectory)
    }

    /// Deletes the folder. The database handle stays open; SQLite keeps
    /// working on the unlinked file until the manager goes away.
    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    nonisolated static let databaseFileName = "journal.sqlite3"
}

extension TestJournal {
    /// `root/private/<label>-<UUID>`, created. For tests that need a folder
    /// (a private database, export files, fake attachment trees).
    nonisolated static func makeDirectory(_ label: String) -> URL {
        let url = temporaryURL(label, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `root/private/<label>-<UUID>[.ext]`, NOT created (the parent exists).
    /// Same contract as `FileManager.default.temporaryDirectory` + a UUID name,
    /// but swept with the run instead of piling up in `$TMPDIR`.
    nonisolated static func temporaryURL(_ label: String, pathExtension: String? = nil,
                                         isDirectory: Bool = false) -> URL {
        var name = "\(label)-\(UUID().uuidString)"
        if let pathExtension { name += ".\(pathExtension)" }
        return privateRoot.appendingPathComponent(name, isDirectory: isDirectory)
    }

    nonisolated static let privateRoot: URL = {
        let url = TestSharedEnvironment.root.appendingPathComponent("private", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
}

/// Runs `body` with a fresh private journal and deletes it afterwards.
@MainActor
func withTestJournal<T>(_ label: String = "journal", defersMaintenance: Bool = false,
                        _ body: (TestJournal) throws -> T) rethrows -> T {
    let journal = TestJournal(label, defersMaintenance: defersMaintenance)
    defer { journal.remove() }
    return try body(journal)
}

/// Async form of `withTestJournal`.
@MainActor
func withTestJournal<T>(_ label: String = "journal", defersMaintenance: Bool = false,
                        _ body: (TestJournal) async throws -> T) async rethrows -> T {
    let journal = TestJournal(label, defersMaintenance: defersMaintenance)
    defer { journal.remove() }
    return try await body(journal)
}

// MARK: - Raw SQL on a closed-over path

enum TestSQL {
    /// Runs `sql` on the SQLite file at `path` through its own connection
    /// (for corrupting or hand-building fixtures). Traps on failure.
    static func run(_ path: String, _ sql: String) {
        var h: OpaquePointer?
        precondition(sqlite3_open(path, &h) == SQLITE_OK)
        defer { sqlite3_close(h) }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(h, sql, nil, nil, &err) != SQLITE_OK {
            fatalError("test SQL failed: \(err.map { String(cString: $0) } ?? "?")")
        }
    }
}
