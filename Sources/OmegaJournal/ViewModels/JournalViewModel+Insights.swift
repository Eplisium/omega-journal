import Foundation
import SwiftUI
import AppKit
import OmegaJournalCore

extension JournalViewModel {
    // MARK: - Insights

    /// One heatmap day: entry count, moods and up to three titles (newest
    /// first). Equatable so heatmap and Insights sections can skip redraws.
    nonisolated struct DayInfo: Equatable, Sendable {
        let date: Date
        let count: Int
        let moods: [Mood]
        let titles: [String]
    }

    // MARK: - Memoised Insights snapshots

    /// Hash of every journal field an `InsightsSnapshot` reads (order-free).
    nonisolated static func insightsJournalFingerprint(_ journal: [JournalEntry]) -> Int {
        var mix = 0
        for entry in journal {
            var h = Hasher()
            h.combine(entry.id)
            h.combine(entry.createdAt)
            h.combine(entry.updatedAt)
            h.combine(entry.isHidden)
            h.combine(entry.mood)
            h.combine(entry.title)
            mix ^= h.finalize()
        }
        var acc = Hasher()
        acc.combine(journal.count)
        acc.combine(mix)
        return acc.finalize()
    }

    func insightsSnapshotKey(reference: Date = Date(), calendar: Calendar = .current) -> InsightsSnapshotKey {
        InsightsSnapshotKey(period: analyticsPeriod, visibility: effectiveAnalyticsVisibility,
                            privateLocked: hiddenLocked, day: calendar.startOfDay(for: reference),
                            journal: Self.insightsJournalFingerprint(entries))
    }

    /// The Insights snapshot for the current period, privacy scope and
    /// journal content, rebuilt only when one of those changes. A result
    /// derived while unlocked never answers for the locked scope: the lock
    /// state and the effective visibility are part of the key.
    func insightsSnapshot(reference: Date = Date()) -> InsightsSnapshot {
        let key = insightsSnapshotKey(reference: reference)
        let snapshot = insightsThemeCache.snapshots.value(for: key) {
            InsightsSnapshot.make(vm: self, reference: reference)
        }
        insightsThemeCache.latestSnapshot = snapshot
        return snapshot
    }

    /// The snapshot last handed to the Insights page (nil before the first).
    var latestInsightsSnapshot: InsightsSnapshot? { insightsThemeCache.latestSnapshot }

    /// Smart Insights for `snapshot`'s entries plus the current check-ins.
    func smartInsightsSnapshot(for snapshot: InsightsSnapshot, store: CheckinStore,
                               reference: Date = Date(), calendar: Calendar = .current) -> SmartInsightsSnapshot {
        let key = SmartInsightsKey(content: snapshot.contentFingerprint, visibility: snapshot.visibility,
                                   privateLocked: hiddenLocked, day: calendar.startOfDay(for: reference),
                                   checkins: store.smartInsightsFingerprint)
        return insightsThemeCache.smart.value(for: key) {
            SmartInsightsSnapshot.make(
                records: Self.smartInsightsRecords(snapshot.entries),
                metrics: store.smartInsightsMetrics,
                sleepValues: store.series(CheckinMetric.sleepId),
                habits: store.smartInsightsHabits,
                today: reference, calendar: calendar
            )
        }
    }

    /// Share of habits done per start-of-day (the heatmap's dot overlay).
    func insightsHabitCompletion(store: CheckinStore, calendar: Calendar = .current) -> [Date: Double] {
        insightsThemeCache.habitCompletion.value(for: store.smartInsightsFingerprint) {
            var out: [Date: Double] = [:]
            for (key, share) in store.dailyHabitCompletion {
                if let day = DayKey.date(from: key) { out[calendar.startOfDay(for: day)] = share }
            }
            return out
        }
    }

    // MARK: - On This Day

    /// The privacy-aware memory surface used by Today and reflection pages.
    /// Reads the reflective (through-today) scope, never `calendarEntries`, so
    /// a future-dated entry can't surface as a memory.
    var reflectiveOnThisDay: [JournalEntry] {
        reflectiveOnThisDay(relativeTo: Date())
    }

    func reflectiveOnThisDay(relativeTo reference: Date, calendar: Calendar = .current) -> [JournalEntry] {
        Self.onThisDay(in: reflectiveEntries(relativeTo: reference), reference: reference, calendar: calendar)
    }

    /// Entries on `reference`'s month/day in earlier years, newest first (a
    /// future-dated entry on the same month/day is not a memory). On
    /// Feb 28 of a non-leap year, Feb 29 memories are included too.
    nonisolated static func onThisDay(in source: [JournalEntry], reference: Date = Date(),
                                      calendar cal: Calendar = .current) -> [JournalEntry] {
        let thisYear = cal.component(.year, from: reference)
        return source.filter { e in
            cal.component(.year, from: e.createdAt) < thisYear
                && OnThisDayGrouping.isSameMonthDay(e.createdAt, as: reference, calendar: cal)
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    // MARK: - Attachments

    /// Stores `data` as an attachment of `entry`. Returns the saved attachment
    /// (nil, with an error toast, when the save failed). Its `filename` may
    /// differ from `filename`: it is sanitized and made unique within the
    /// entry, so anything that references the file (inline image refs) must
    /// use the returned name.
    @discardableResult
    func addAttachment(to entry: JournalEntry, data: Data, filename: String, mimeType: String) -> Attachment? {
        guard let attachment = db.saveAttachment(entryId: entry.id, data: data, filename: filename, mimeType: mimeType) else {
            showToast("Couldn't attach \(filename)", isError: true)
            return nil
        }
        updateAttachments(ofEntry: entry.id) { $0.append(attachment) }
        showToast("Attached \(attachment.filename)")
        return attachment
    }

    func deleteAttachment(_ attachment: Attachment) {
        db.deleteAttachment(id: attachment.id)
        updateAttachments(ofEntry: attachment.entryId) { $0.removeAll { $0.id == attachment.id } }
    }

    /// Applies an attachment change to every collection that can hold the
    /// entry: archived, hidden and trashed readers/editors and search rows
    /// resolve from their own copies, not from `entries`. Only collections
    /// that contain the entry are written (Observation notifies on every set).
    private func updateAttachments(ofEntry id: String, _ change: (inout [Attachment]) -> Void) {
        for list in [\JournalViewModel.entries, \.archivedEntries, \.hiddenEntries, \.trashedEntries] {
            if let i = self[keyPath: list].firstIndex(where: { $0.id == id }) { change(&self[keyPath: list][i].attachments) }
        }
        if let i = searchResults?.firstIndex(where: { $0.id == id }) { change(&searchResults![i].attachments) }
    }
}
