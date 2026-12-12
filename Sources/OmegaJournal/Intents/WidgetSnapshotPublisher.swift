import SwiftUI
import WidgetKit
import OmegaJournalCore
import OmegaJournalShared
import SQLite3

// MARK: - Widget snapshot publishing

/// Writes the privacy-safe widget snapshot to the App Group container and
/// asks WidgetKit to reload, debounced, whenever the journal's numbers change.
///
/// Rules (see `OmegaJournalAppGroup.publishDecision`):
/// - only builds that packaging gave an `OJAppGroupIdentifier` publish;
/// - test/QA runs (`OMEGA_JOURNAL_TEST_DATABASE_PATH`) publish only to an
///   explicit non-production `OMEGA_JOURNAL_TEST_APP_GROUP`;
/// - the numbers cover the whole journal, never just the sidebar's notebook;
/// - hidden, trashed and archived entries contribute nothing.
@MainActor
final class WidgetSnapshotPublisher {
    static let shared = WidgetSnapshotPublisher()

    /// Debounce between the last change and the write.
    var delay: Duration = .seconds(2)
    /// Seams for tests.
    var environment: [String: String] = ProcessInfo.processInfo.environment
    var infoDictionary: [String: Any]? = Bundle.main.infoDictionary
    var storeOverride: WidgetSnapshotStore?
    var reloadTimelines: () -> Void = { WidgetCenter.shared.reloadAllTimelines() }

    private var pending: Task<Void, Never>?
    private var lastPublished: WidgetSnapshot?

    var decision: OmegaJournalAppGroup.PublishDecision {
        OmegaJournalAppGroup.publishDecision(
            bundleGroup: OmegaJournalAppGroup.identifier(infoDictionary: infoDictionary),
            environment: environment)
    }

    /// Publishes after `delay` unless another change arrives first.
    func schedule(_ vm: JournalViewModel) {
        guard storeOverride != nil || isPublishing else { return }
        pending?.cancel()
        pending = Task { @MainActor [weak self, weak vm] in
            guard let self else { return }
            try? await Task.sleep(for: self.delay)
            guard !Task.isCancelled, let vm else { return }
            self.publishNow(vm)
        }
    }

    private var isPublishing: Bool {
        if case .publish = decision { return true }
        return false
    }

    /// Builds and writes the snapshot now. Returns the snapshot when written.
    @discardableResult
    func publishNow(_ vm: JournalViewModel, now: Date = Date()) -> WidgetSnapshot? {
        pending?.cancel()
        pending = nil
        let store: WidgetSnapshotStore
        if let storeOverride {
            store = storeOverride
        } else {
            guard case .publish(let group) = decision, let groupStore = WidgetSnapshotStore.appGroup(group) else {
                return nil
            }
            store = groupStore
        }
        let snapshot = Self.makeSnapshot(for: vm, goals: GoalManager.shared, now: now)
        // Same numbers as last time: skip the disk write and the widget reload.
        if let lastPublished, Self.sameContent(lastPublished, snapshot) { return nil }
        do {
            try store.write(snapshot)
        } catch {
            return nil
        }
        lastPublished = snapshot
        reloadTimelines()
        return snapshot
    }

    static func sameContent(_ a: WidgetSnapshot, _ b: WidgetSnapshot) -> Bool {
        var a = a
        a.generatedAt = b.generatedAt
        return a == b
    }

    // MARK: Snapshot source

    /// The snapshot for the whole journal. The widget and the "Today's
    /// Writing Progress" intent have no notebook context, so this never looks
    /// at the sidebar selection (`vm.entries` is scoped to the selected
    /// notebook): every notebook counts, hidden, trashed and archived entries
    /// never do.
    static func makeSnapshot(for vm: JournalViewModel, goals: GoalManager, now: Date = Date()) -> WidgetSnapshot {
        makeSnapshot(facts: journalFacts(for: vm), goals: goals, now: now)
    }

    /// Facts for every entry the widget counts, read from stored columns (no
    /// body is decrypted). An edit still waiting for the debounced autosave,
    /// or kept after a failed write, supplies its row's word count, so the
    /// widget shows what is on screen. Which rows count (hidden, trashed,
    /// archived) always comes from storage.
    static func journalFacts(for vm: JournalViewModel) -> [WidgetEntryFact] {
        let edits = unsavedEdits(of: vm)
        return vm.db.widgetEntryRows().map { row in
            WidgetEntryFact(createdAt: row.createdAt, wordCount: edits[row.id]?.wordCount ?? row.wordCount,
                            isHidden: false)
        }
    }

    /// Entry snapshots on screen that storage does not have yet, by id.
    private static func unsavedEdits(of vm: JournalViewModel) -> [String: JournalEntry] {
        var edits = vm.unsavedSnapshots
        if let pending = vm.pendingSave { edits[pending.id] = pending }
        return edits
    }

    /// Facts from an in-memory entry list. Word counts are only computed for
    /// entries the snapshot can show (today onwards), because `wordCount`
    /// parses the body.
    static func facts(from entries: [JournalEntry], now: Date = Date(),
                      calendar: Calendar = .current) -> [WidgetEntryFact] {
        let today = calendar.startOfDay(for: now)
        return entries.map { entry in
            WidgetEntryFact(createdAt: entry.createdAt,
                            wordCount: entry.createdAt >= today && !entry.isHidden ? entry.wordCount : 0,
                            isHidden: entry.isHidden, isTrashed: entry.isTrashed, isArchived: entry.isArchived)
        }
    }

    static func makeSnapshot(entries: [JournalEntry], goals: GoalManager, now: Date = Date()) -> WidgetSnapshot {
        makeSnapshot(facts: facts(from: entries, now: now), goals: goals, now: now)
    }

    static func makeSnapshot(facts: [WidgetEntryFact], goals: GoalManager, now: Date = Date()) -> WidgetSnapshot {
        let goal = goals.goals.first(where: { $0.type == .dailyWords })?.target ?? WritingGoal.GoalType.dailyWords.defaultValue
        return WidgetSnapshotBuilder.build(
            facts: facts, dailyWordGoal: goal, streakMode: goals.streakMode,
            weeklyStreakTarget: goals.weeklyStreakTarget, prompt: PromptGenerator.prompt(for:), now: now)
    }

    /// Cheap change detector evaluated in `WidgetSnapshotPublishing`'s body: one aggregate
    /// row over the whole journal plus the edits not stored yet, no body
    /// parsing. A notebook switch only re-scopes the view model's lists, so it
    /// leaves this unchanged; a change in any notebook moves it.
    static func fingerprint(of vm: JournalViewModel, goals: GoalManager) -> Int {
        // Observation dependencies, so the body re-runs this after every
        // mutation: the library lists (scoped, so not hashed) and the
        // journal-wide notebook counts, which also change for writes outside
        // the selected notebook. Equal values do not notify.
        _ = (vm.entries.count, vm.archivedEntries.count, vm.trashedEntries.count, vm.hiddenEntries.count,
             vm.journalCounts.count)
        var hasher = Hasher()
        hasher.combine(W2EditStorageStampMemo.stamp(for: vm.db))
        for (id, edit) in unsavedEdits(of: vm).sorted(by: { $0.key < $1.key }) {
            hasher.combine(id)
            hasher.combine(edit.updatedAt)
        }
        hasher.combine(goals.goals.first(where: { $0.type == .dailyWords })?.target)
        hasher.combine(goals.streakMode.rawValue)
        hasher.combine(goals.weeklyStreakTarget)
        return hasher.finalize()
    }
}

/// `widgetStorageStamp()` (a full-table aggregate) memoized on the
/// connection's write generation: SQLite's per-connection change counter
/// (`sqlite3_total_changes64`, bumped by every row this app inserts, updates
/// or deletes) plus `PRAGMA data_version` (bumped by commits from any other
/// connection). Neither reads a table, so ContentView re-evaluating the
/// fingerprint costs no SQL scan until something was actually written.
@MainActor
enum W2EditStorageStampMemo {
    struct Generation: Equatable {
        let handle: OpaquePointer?
        let changes: Int64
        let dataVersion: Int64
    }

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
        guard let handle = db.db else { return nil }
        let version = db.withCachedStatement("PRAGMA data_version;") { stmt -> Int64? in
            sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : nil
        } ?? nil
        guard let version else { return nil }
        return Generation(handle: handle, changes: sqlite3_total_changes64(handle), dataVersion: version)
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

/// Attached to ContentView (which exists only after the launch gate adopted
/// the key). The fingerprint is computed here, in the modifier's own body,
/// so its Observation reads (list counts, notebook counts, goals) re-run
/// only this modifier after a mutation, not the whole window's body.
struct WidgetSnapshotPublishing: ViewModifier {
    let vm: JournalViewModel
    var goals: GoalManager = .shared

    func body(content: Content) -> some View {
        let fingerprint = WidgetSnapshotPublisher.fingerprint(of: vm, goals: goals)
        return content
            .onAppear { WidgetSnapshotPublisher.shared.schedule(vm) }
            .onChange(of: fingerprint) { _, _ in WidgetSnapshotPublisher.shared.schedule(vm) }
            // New day: today's words reset and the prompt changes.
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                WidgetSnapshotPublisher.shared.schedule(vm)
            }
            // Leaving the app: make sure the widget has the latest numbers.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                WidgetSnapshotPublisher.shared.publishNow(vm)
            }
    }
}
