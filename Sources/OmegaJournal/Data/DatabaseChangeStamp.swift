import Foundation

// MARK: - Database change stamp (widget fingerprint input)

/// `widgetStorageStamp()` (a full-table aggregate) memoized on the
/// connection's write generation (`db.writeGeneration()`: the open file,
/// SQLite's per-connection change counter and `PRAGMA data_version`, bumped
/// by commits from any other connection). None of them reads a table, so
/// ContentView re-evaluating the fingerprint costs no SQL scan until
/// something was actually written.
@MainActor
enum DatabaseChangeStamp {
    typealias Generation = DatabaseConnection.WriteGeneration

    /// Weak owner: a later manager allocated at a dead one's address is a miss.
    private final class Entry {
        weak var owner: DatabaseManager?
        let generation: Generation
        let stamp: DatabaseManager.WidgetStorageStamp
        init(owner: DatabaseManager, generation: Generation, stamp: DatabaseManager.WidgetStorageStamp) {
            self.owner = owner; self.generation = generation; self.stamp = stamp
        }
    }

    private static var cache: [ObjectIdentifier: Entry] = [:]
    /// Full aggregates computed (tests).
    private(set) static var computeCount = 0

    static func generation(of db: DatabaseManager) -> Generation? {
        db.writeGeneration()
    }

    static func stamp(for db: DatabaseManager) -> DatabaseManager.WidgetStorageStamp {
        let key = ObjectIdentifier(db)
        guard let generation = generation(of: db) else {
            cache[key] = nil
            computeCount += 1
            return db.widgetStorageStamp()
        }
        if let hit = cache[key], hit.owner === db, hit.generation == generation { return hit.stamp }
        computeCount += 1
        let stamp = db.widgetStorageStamp()
        cache = cache.filter { $0.value.owner != nil }
        cache[key] = Entry(owner: db, generation: generation, stamp: stamp)
        return stamp
    }
}
