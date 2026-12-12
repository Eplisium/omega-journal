import AppKit
import Foundation
import Observation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// `SaveQueue` on its own (EditorSession step 1): the debounced snapshot, the
/// failed-snapshot store and the single write path, without a view model.
@Suite("Save queue", .serialized)
@MainActor
struct SaveQueueTests {
    struct InjectedFailure: Error, LocalizedError {
        var errorDescription: String? { "disk I/O error" }
    }

    static func makeDB() throws -> (DatabaseManager, URL) {
        _ = NSApplication.shared
        TestSharedEnvironment.pin()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("oj-savequeue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = DatabaseManager(databasePath: root.appendingPathComponent("j.sqlite3").path,
                                 attachmentsPath: root.appendingPathComponent("att", isDirectory: true).path)
        return (db, root)
    }

    static func entry(_ title: String, body: String = "text", tags: [String] = []) -> JournalEntry {
        var e = JournalEntry.new()
        e.title = title
        e.body = body
        e.tags = tags
        return e
    }

    @Test("persistPending writes exactly the queued snapshot, once, and cancels the debounce")
    func persistsQueuedSnapshot() throws {
        let (db, root) = try Self.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = SaveQueue(db: db)
        queue.delay = .seconds(60)
        var persisted: [String] = []
        queue.onPersisted = { persisted.append($0) }
        var fired = false
        let e = Self.entry("Queued")
        queue.queue(e) { fired = true }
        #expect(queue.pending?.id == e.id)
        #expect(queue.debounce != nil)
        #expect(queue.persistPending()?.id == e.id)
        #expect(queue.pending == nil && queue.debounce == nil)
        #expect(queue.persistPending() == nil, "nothing left to write")
        #expect(db.fetchEntry(id: e.id)?.title == "Queued")
        #expect(persisted == [e.id])
        #expect(!fired)
    }

    @Test("the debounce fires after the delay only while a snapshot is pending")
    func debounceFires() async throws {
        let (db, root) = try Self.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = SaveQueue(db: db)
        queue.delay = .milliseconds(10)
        var fired = 0
        queue.queue(Self.entry("A")) { fired += 1 }
        #expect(await TestWait.until(timeout: .seconds(20)) { fired == 1 })
        queue.queue(Self.entry("B")) { fired += 1 }
        queue.persistPending()
        try await Task.sleep(for: .milliseconds(60))
        #expect(fired == 1, "a persisted snapshot's debounce never fires")
    }

    @Test("a failed write is kept with its reason; a later success clears it; ids publish only on real changes")
    func failureKeepsSnapshot() throws {
        let (db, root) = try Self.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = SaveQueue(db: db)
        queue.writerOverride = { _ in throw InjectedFailure() }
        let e = Self.entry("Fails")
        #expect(!queue.attempt(e))
        #expect(queue.unsavedSnapshots[e.id]?.title == "Fails")
        #expect(queue.unsavedEntryIds == [e.id])
        #expect(queue.unsavedReasons[e.id] != nil)
        #expect(queue.currentFailureState?.isFailed == true)

        // A second failure of the same entry changes no published id set.
        let notified = SessionR1PatchTests.Flag()
        withObservationTracking { _ = queue.unsavedEntryIds } onChange: { notified.set() }
        #expect(!queue.attempt(e))
        #expect(!notified.isSet)

        queue.writerOverride = nil
        #expect(queue.attempt(e))
        #expect(queue.unsavedSnapshots.isEmpty && queue.unsavedEntryIds.isEmpty && queue.unsavedReasons.isEmpty)
        #expect(queue.currentFailureState == nil)
        #expect(notified.isSet)
    }

    @Test("retryAll overlays editor fields onto the stored row, keeps unreadable rows, drops purged ones")
    func retryOverlaysStoredRow() throws {
        let (db, root) = try Self.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = SaveQueue(db: db)
        var stored = Self.entry("Old title", body: "old")
        #expect(db.saveEntry(stored))
        // A pin landed in storage after the snapshot was taken.
        #expect(db.setPinned(id: stored.id, pinned: true))
        stored.title = "New title"
        stored.body = "new"
        queue.writerOverride = { _ in throw InjectedFailure() }
        queue.attempt(stored)
        let purged = Self.entry("Purged")
        queue.attempt(purged)
        queue.writerOverride = nil

        queue.retryAll(existsInLists: { _ in false })
        #expect(queue.unsavedSnapshots.isEmpty)
        let row = try #require(db.fetchEntry(id: stored.id))
        #expect(row.title == "New title" && row.body == "new")
        #expect(row.isPinned, "the retry must not revert a later pin")
        #expect(db.fetchEntry(id: purged.id) == nil, "a purged entry's snapshot is dropped, not resurrected")
    }

    @Test("a tag rewrite reaches the pending and the failed snapshots")
    func tagRewrite() throws {
        let (db, root) = try Self.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = SaveQueue(db: db)
        queue.delay = .seconds(60)
        queue.writerOverride = { _ in throw InjectedFailure() }
        let failed = Self.entry("F", tags: ["old", "keep"])
        queue.attempt(failed)
        queue.queue(Self.entry("P", tags: ["old"])) {}
        queue.applyTagRewrite(SaveTagRewrite.rename(from: "old", to: "new"))
        #expect(queue.pending?.tags == ["new"])
        #expect(queue.unsavedSnapshots[failed.id]?.tags == ["new", "keep"])
        queue.debounce?.cancel()
    }
}
