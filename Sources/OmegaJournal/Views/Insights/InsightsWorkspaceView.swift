import SwiftUI
import Charts
import OmegaJournalCore

// MARK: - Insights reflection workspace

/// A calm, scoped reflection surface. It derives entirely from the ViewModel's
/// analytics snapshot, never from the Journal's transient search result.
///
/// Interactive by design: mood points resolve the entries behind them on
/// hover, every heatmap day drills into its entries, and recent-writing rows
/// open entries directly — all through the shared drill-through sheet.
struct InsightsWorkspaceView: View {
    var vm: JournalViewModel

    var body: some View {
        // Memoised on the ViewModel: rebuilt only when the period, the
        // privacy scope, the lock state, the day or the journal changes.
        InsightsWorkspaceContent(vm: vm, data: vm.insightsSnapshot())
    }
}

/// The Insights workspace body. `data` is derived by the parent; each
/// section below is its own Equatable struct taking just its slice, so a
/// period switch only re-runs the sections whose values changed, and a resize
/// re-runs nothing until a layout bucket (`InsightsLayout`) changes.
///
/// Callbacks never read `data`: a section that skipped a redraw still holds
/// the closure from an earlier pass, so drill-through resolves days and hover
/// titles through `vm.latestInsightsSnapshot` (always the one on screen).
struct InsightsWorkspaceContent: View {
    let vm: JournalViewModel
    let data: InsightsSnapshot
    private let theme = ThemeManager.shared
    private let biometricAuth = BiometricAuth.shared
    private let checkins = CheckinStore.shared

    @State private var drill = DrillThroughPresentation()
    @State private var layout = InsightsLayout.unmeasured
    @Environment(\.insightsRenderProbe) private var probe

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                InsightsHeaderSection(period: data.period, onSelect: { [vm] in vm.analyticsPeriod = $0 })
                    .equatable()
                // Only relevant when hidden entries exist; otherwise it's noise.
                if vm.hiddenCount > 0 { scopeSection }

                if data.state.isEmpty {
                    emptySection
                } else {
                    populatedSections
                }
            }
            .padding(.horizontal, OmegaTheme.Spacing.xxl)
            .padding(.vertical, OmegaTheme.Spacing.xxl)
            .frame(maxWidth: InsightsLayout.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .background(theme.backgroundColor)
        // Quantised: the page only invalidates when a layout bucket changes.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            let next = InsightsLayout(size: size, scale: OmegaTheme.scaled)
            if next != layout { layout = next }
        }
        .sheet(item: $drill.presentedEntry, onDismiss: finishPresentedEntry) { route in
            EntryDrillThroughSheet(vm: vm, entryID: route.entryID, contextTitle: "Insights entry")
                // Cap to the workspace so the reader/editor sheet always fits;
                // floors match the sheet's own minWidth/minHeight.
                .frame(maxWidth: layout.entrySheetMaxSize.width, maxHeight: layout.entrySheetMaxSize.height)
        }
        .sheet(item: $drill.presentedDay, onDismiss: finishPresentedDay) { route in
            DayEntriesSheet(
                day: route.day,
                entries: currentEntriesByDay[route.day] ?? [],
                onOpen: { openEntry($0) }
            )
            .frame(maxWidth: layout.daySheetMaxSize.width, maxHeight: layout.daySheetMaxSize.height)
        }
    }

    @ViewBuilder private var populatedSections: some View {
        InsightsSummarySection(periodLabel: data.period.label, entryCount: data.entries.count,
                               writingDays: data.writingDays, wordCount: data.wordCount,
                               averageMood: data.averageMood)
            .equatable()
        if case .sparse(let days) = data.state { InsightsSparseNote(writingDays: days).equatable() }
        InsightsHeroSection(
            writingDays: data.writingDays,
            periodDayCount: InsightsHeroSection.periodDayCount(start: data.periodStart),
            wordCount: data.wordCount, entryCount: data.entries.count,
            averageWordsPerEntry: data.averageWordsPerEntry, averageMood: data.averageMood,
            checkInCount: data.distribution.reduce(0) { $0 + $1.count },
            bestDay: data.bestDay, columns: layout.heroColumns
        )
        .equatable()
        InsightsWritingSection(points: data.writingPoints).equatable()
        moodAndPatterns
        InsightsActivitySection(info: data.activity, habitCompletion: vm.insightsHabitCompletion(store: checkins),
                                periodStart: data.periodStart, onOpenDate: openDay)
            .equatable()
        InsightsDistributionSection(distribution: data.distribution, averageMood: data.averageMood).equatable()
        if data.state == .populated { InsightsRhythmSection(counts: data.weekdayCounts).equatable() }
        SmartInsightsSections(vm: vm, entries: data.entries,
                              smart: vm.smartInsightsSnapshot(for: data, store: checkins),
                              contentFingerprint: data.contentFingerprint,
                              hasYearReview: data.hasReflectiveHistory)
        InsightsRecentSection(recent: data.recent, onOpen: openEntry).equatable()
    }

    /// Side by side when the width bucket allows it, otherwise stacked.
    @ViewBuilder private var moodAndPatterns: some View {
        let mood = InsightsMoodSection(
            points: data.moodPoints,
            hoverTitle: { [vm] point in vm.latestInsightsSnapshot?.moodHoverTitle(for: point) ?? "" },
            onOpenDay: openDay(point:)
        )
        .equatable()
        let showPatterns = data.state == .populated
        let patterns = InsightsPatternsSection(
            mostProductiveDay: data.mostProductiveDay ?? "Not enough data",
            mostProductiveHour: data.mostProductiveHour ?? "Not enough data",
            streak: data.streak
        )
        .equatable()
        if layout.moodBesidePatterns {
            HStack(alignment: .top, spacing: InsightsLayout.moodSpacing) {
                mood.frame(maxWidth: .infinity, alignment: .leading)
                if showPatterns {
                    patterns.frame(width: OmegaTheme.scaled(InsightsLayout.patternsWidth), alignment: .leading)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: InsightsLayout.moodSpacing) {
                mood
                if showPatterns { patterns }
            }
        }
    }

    // MARK: - Scope

    private var scopeSection: some View {
        let _ = probe?.hit(.scope)
        return ReflectionScopeBar(
            visibility: data.visibility,
            excludedCount: data.excludedPrivateCount,
            scopeNoun: data.period == .allTime ? "your journal" : "this period",
            isAuthenticated: biometricAuth.isAuthenticated,
            includePrivate: privateInclusionBinding,
            onUnlock: requestPrivateInclusion,
            surfaceName: "Insights"
        )
    }

    private var privateInclusionBinding: Binding<Bool> {
        Binding(
            get: { [vm] in vm.analyticsVisibility == .includePrivate },
            set: { [vm] includePrivate in
                vm.analyticsVisibility = includePrivate ? .includePrivate : .visibleOnly
            }
        )
    }

    private var emptySection: some View {
        InsightsEmptySection(
            copy: ReflectionEmptyCopy(state: data.state, period: data.period,
                                      isAuthenticated: biometricAuth.isAuthenticated),
            isAuthenticated: biometricAuth.isAuthenticated,
            onAction: perform
        )
        .equatable()
    }

    // MARK: - Entry navigation

    /// The day index of the snapshot on screen (not of a captured `data`).
    private var currentEntriesByDay: [Date: [JournalEntry]] {
        (vm.latestInsightsSnapshot ?? data).entriesByDay
    }

    private func openEntry(_ entry: JournalEntry) {
        Task { @MainActor in
            guard await vm.revealIfNeeded(entry) else { return }
            vm.select(entry)
            // From the day sheet this dismisses it first; the entry sheet is
            // presented after that dismissal (see finishPresentedDay).
            drill.presentEntry(id: entry.id)
        }
    }

    private func openDay(point: MoodPoint) { openDay(point.date) }

    private func openDay(_ date: Date) {
        let day = Calendar.current.startOfDay(for: date)
        guard let dayEntries = currentEntriesByDay[day], !dayEntries.isEmpty else { return }
        if dayEntries.count == 1 {
            openEntry(dayEntries[0])
        } else {
            drill.presentedDay = DayEntriesRoute(day: day)
        }
    }

    private func finishPresentedEntry() {
        // `presentedEntry` is already nil here; the coordinator remembers the id.
        if drill.entryDismissed(editingEntryId: vm.editingEntryId) {
            vm.stopEditing()
        }
    }

    private func finishPresentedDay() {
        guard let pending = drill.dayDismissed() else { return }
        // Next runloop: never present a sheet while another is still tearing down.
        DispatchQueue.main.async { drill.presentEntry(id: pending) }
    }

    private func perform(_ action: ReflectionEmptyCopy.Action) {
        switch action {
        case .write:
            W2ShellCommandRouting.post(.newEntry, to: vm)
        case .showAllTime:
            vm.analyticsPeriod = .allTime
        case .includePrivate:
            // Same rule as the scope bar: inclusion needs an authenticated session.
            if biometricAuth.isAuthenticated {
                vm.analyticsVisibility = .includePrivate
            } else {
                requestPrivateInclusion()
            }
        }
    }

    private func requestPrivateInclusion() {
        Task { @MainActor in
            guard await biometricAuth.authenticate() else { return }
            vm.analyticsVisibility = .includePrivate
        }
    }
}

// MARK: - Day drill-down route

struct DayEntriesRoute: Identifiable {
    let day: Date
    var id: TimeInterval { day.timeIntervalSince1970 }
}

// MARK: - Drill-through sheet coordination

/// Sheet state for Insights drill-through, kept pure so it is testable.
///
/// - `sheet(item:)` clears `presentedEntry` BEFORE `onDismiss` runs, so the
///   presented id is remembered separately (as CalendarView does) and editing
///   can still be stopped on dismissal.
/// - Opening an entry while the day sheet is up must not stack a second sheet:
///   the day sheet is dismissed first and the entry presented after.
struct DrillThroughPresentation {
    var presentedEntry: EntryDrillThroughRoute?
    var presentedDay: DayEntriesRoute?
    private(set) var presentedEntryID: String?
    private(set) var pendingEntryID: String?

    mutating func presentEntry(id: String) {
        if presentedDay != nil {
            pendingEntryID = id
            presentedDay = nil
            return
        }
        presentedEntryID = id
        presentedEntry = EntryDrillThroughRoute(entryID: id)
    }

    /// Call from the entry sheet's onDismiss. True when the dismissed entry is
    /// the one being edited, i.e. the caller must stop editing.
    mutating func entryDismissed(editingEntryId: String?) -> Bool {
        defer { presentedEntryID = nil }
        guard let id = presentedEntryID else { return false }
        return id == editingEntryId
    }

    /// Call from the day sheet's onDismiss. Returns an entry to present next.
    mutating func dayDismissed() -> String? {
        defer { pendingEntryID = nil }
        return pendingEntryID
    }
}
