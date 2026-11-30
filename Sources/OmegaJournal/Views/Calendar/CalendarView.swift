import Foundation
import SwiftUI
import OmegaJournalCore

// MARK: - Calendar Workspace
//
// A full-width reflective workspace. Calendar deliberately reads from the
// ViewModel's reflective scope instead of the Journal list/search result.

struct CalendarView: View {
    var vm: JournalViewModel
    private let theme = ThemeManager.shared
    private let biometricAuth = BiometricAuth.shared

    private enum DisplayMode: String, CaseIterable, Identifiable {
        case month = "Month"
        case agenda = "Agenda"

        var id: String { rawValue }
    }

    @State private var anchorMonth = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
    @State private var selectedDay = Calendar.current.startOfDay(for: Date())
    @State private var displayMode: DisplayMode = .month
    @State private var presentedEntry: EntryDrillThroughRoute?
    @State private var presentedEntryID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let calendar = Calendar.current
    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)

    /// The ViewModel owns the actual privacy rule. This defensive filter makes
    /// the Calendar safe even during an auth-state transition.
    private var scopedCalendarEntries: [JournalEntry] {
        vm.calendarEntries.filter { entry in
            !entry.isHidden || biometricAuth.isAuthenticated
        }
    }

    /// Everything the month view shows, derived once per render.
    private var snapshot: CalendarMonthSnapshot {
        CalendarMonthSnapshot(
            scopedEntries: scopedCalendarEntries,
            journal: vm.entries,
            anchorMonth: anchorMonth,
            visibility: vm.effectiveAnalyticsVisibility,
            calendar: calendar
        )
    }

    private var monthTitle: String {
        anchorMonth.formatted(.dateTime.month(.wide).year())
    }

    /// Days shown in the month grid, padded at both ends to retain weekday alignment.
    private var gridDays: [Date?] {
        guard let interval = calendar.dateInterval(of: .month, for: anchorMonth) else { return [] }
        let weekday = calendar.component(.weekday, from: interval.start)
        let leadingBlanks = (weekday - calendar.firstWeekday + 7) % 7
        let dayCount = calendar.range(of: .day, in: .month, for: anchorMonth)?.count ?? 0

        var result = Array<Date?>(repeating: nil, count: leadingBlanks)
        for offset in 0..<dayCount {
            result.append(calendar.date(byAdding: .day, value: offset, to: interval.start))
        }
        while result.count % 7 != 0 { result.append(nil) }
        return result
    }

    struct WeekdayHeader: Identifiable, Equatable {
        /// Calendar weekday number (1 = Sunday) — unique, unlike the symbols
        /// ("T"/"S" repeat in veryShortWeekdaySymbols).
        let id: Int
        let symbol: String
    }

    nonisolated static func weekdayHeaders(calendar: Calendar) -> [WeekdayHeader] {
        let symbols = calendar.veryShortWeekdaySymbols
        let start = max(0, calendar.firstWeekday - 1)
        return (0..<7).map { offset in
            let index = (start + offset) % 7
            return WeekdayHeader(id: index + 1, symbol: symbols[index])
        }
    }

    private var dayJumpBinding: Binding<Date> {
        Binding(
            get: { selectedDay },
            set: { navigate(to: $0) }
        )
    }

    /// Live size of the calendar workspace. Sheets presented from here are
    /// capped to a fraction of it — otherwise a sheet containing ReadView's
    /// ScrollView reports the scroll content's full height as its ideal size
    /// and grows past the bottom of the window on long entries.
    @State private var workspaceSize: CGSize = .zero

    private var privacyInclusionBinding: Binding<Bool> {
        Binding(
            get: { vm.analyticsVisibility == .includePrivate },
            set: { includePrivate in
                guard biometricAuth.isAuthenticated else { return }
                vm.analyticsVisibility = includePrivate ? .includePrivate : .visibleOnly
            }
        )
    }

    var body: some View {
        let snap = snapshot
        return VStack(spacing: 0) {
            workspaceHeader
            Divider().opacity(0.25)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Only relevant when hidden entries exist; otherwise it's noise.
                    if vm.hiddenCount > 0 { reflectiveScopeControl(snap) }
                    monthSummary(snap)

                    switch displayMode {
                    case .month:
                        monthWorkspace(snap)
                    case .agenda:
                        agendaWorkspace(snap)
                    }
                }
                .padding(.horizontal, OmegaTheme.Spacing.xxl)
                .padding(.vertical, OmegaTheme.Spacing.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.backgroundColor)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { workspaceSize = geo.size }
                    .onChange(of: geo.size) { _, newSize in workspaceSize = newSize }
            }
        )
        .sheet(item: $presentedEntry, onDismiss: finishPresentedEntry) { route in
            EntryDrillThroughSheet(vm: vm, entryID: route.entryID, contextTitle: "Calendar entry")
                // Cap to the workspace so the sheet always fits on screen; the
                // reader/editor inside scrolls. Floors match the sheet's own
                // minWidth/minHeight so it never collapses.
                .frame(maxWidth: max(760, workspaceSize.width * 0.94),
                       maxHeight: max(560, workspaceSize.height * 0.92))
        }
    }

    // MARK: - Header and scope

    private var workspaceHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 20) {
                workspaceTitle
                Spacer(minLength: 12)
                workspaceControls
            }

            VStack(alignment: .leading, spacing: 14) {
                workspaceTitle
                workspaceControls
            }
        }
        // Pinned leading: the stacked fallback used to float centred.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, OmegaTheme.Spacing.xxl)
        .padding(.vertical, OmegaTheme.Spacing.lg)
        .background(theme.backgroundColor)
    }

    private var workspaceTitle: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Calendar")
                .font(OmegaTheme.font(.bodyLarge, .bold, design: .serif))
                .foregroundColor(theme.titleTextColor)
            Text("Reflect on your writing rhythm without leaving the workspace.")
                .font(OmegaTheme.font(.caption))
                .foregroundColor(theme.secondaryTextColor)
        }
    }

    private var workspaceControls: some View {
        OJGlassGroup(spacing: 12) {
        HStack(spacing: 12) {
            W2BrowseSegmentedControl(label: "Calendar display", options: DisplayMode.allCases,
                                     selection: $displayMode, title: \.rawValue)

            monthNavigator

            PillActionButton(title: "Today", tooltip: "Jump to today", action: goToToday)

            // A labelled button + graphical picker instead of the raw
            // "11/29/2026" stepper field that matched nothing around it.
            W2BrowseGoToDateButton(selection: dayJumpBinding)
        }
        }
        // Never let the controls squeeze: with the labels locked to their ideal
        // size, ViewThatFits falls back to the stacked header instead of
        // crushing this row (which used to wrap "Today" one letter per line).
        .fixedSize(horizontal: true, vertical: false)
    }

    /// One grouped control — ‹ September 2026 › — so the month navigation
    /// reads as a single date navigator instead of three floating items.
    private var monthNavigator: some View {
        HStack(spacing: 0) {
            MonthChevronButton(systemName: "chevron.left", label: "Previous month", hint: "Show the previous month") {
                shiftMonth(-1)
            }

            Text(anchorMonth.formatted(.dateTime.month(.wide).year()))
                .font(OmegaTheme.font(.body, .semibold))
                .foregroundColor(theme.titleTextColor)
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: OmegaTheme.scaled(132))
                .padding(.horizontal, OmegaTheme.Spacing.xxs)
                .accessibilityAddTraits(.isHeader)

            MonthChevronButton(systemName: "chevron.right", label: "Next month", hint: "Show the next month") {
                shiftMonth(1)
            }
        }
        .ojGlass(.toolbarControl, in: Capsule()) { navigator in
            navigator
                .background(Capsule().fill(theme.accentColor.opacity(0.08)))
                .overlay(Capsule().strokeBorder(theme.accentColor.opacity(0.16), lineWidth: 1))
        }
    }

    private func reflectiveScopeControl(_ snap: CalendarMonthSnapshot) -> some View {
        ReflectionScopeBar(
            visibility: vm.effectiveAnalyticsVisibility,
            excludedCount: snap.excludedPrivateCount,
            scopeNoun: monthTitle,
            isAuthenticated: biometricAuth.isAuthenticated,
            includePrivate: privacyInclusionBinding,
            onUnlock: requestPrivateInclusion,
            surfaceName: "Calendar"
        )
    }

    // MARK: - Summary

    @ViewBuilder
    private func monthSummary(_ snap: CalendarMonthSnapshot) -> some View {
        if snap.monthEntries.isEmpty {
            // One quiet line instead of a grid of zeros and dashes.
            HStack(spacing: 10) {
                Image(systemName: "calendar")
                    .foregroundColor(theme.accentColor)
                    .accessibilityHidden(true)
                Text("No writing in \(monthTitle).")
                    .font(OmegaTheme.font(.caption, .medium))
                    .foregroundColor(theme.secondaryTextColor)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, OmegaTheme.Spacing.l)
            .padding(.vertical, OmegaTheme.Spacing.m)
            .background(cardSurface(opacity: 0.35))
            .overlay(cardBorder)
            .accessibilityElement(children: .combine)
        } else {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4),
                spacing: 10
            ) {
                summaryMetric(value: "\(snap.monthEntries.count)", label: "Entries", icon: "book.closed")
                summaryMetric(value: snap.monthWordCount.formatted(), label: "Words", icon: "text.word.spacing")
                summaryMetric(value: "\(snap.writingDays.count)", label: "Writing days", icon: "calendar")
                summaryMetric(
                    value: snap.averageMood.map { "\($0.face) \($0.label)" } ?? "—",
                    label: "Average mood",
                    icon: "face.smiling"
                )
            }
            .padding(OmegaTheme.Spacing.l)
            .frame(maxWidth: .infinity)
            .background(cardSurface(opacity: 0.45))
            .overlay(cardBorder)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(monthTitle) reflective summary")
        }
    }

    private func summaryMetric(value: String, label: String, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(OmegaTheme.font(.bodyLarge, .medium))
                .foregroundColor(theme.accentColor)
                .frame(width: OmegaTheme.scaled(24), height: OmegaTheme.scaled(24))
                .background(RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous).fill(theme.accentColor.opacity(0.12)))

            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(OmegaTheme.font(.bodyLarge, .bold, design: .rounded))
                    .foregroundColor(theme.titleTextColor)
                    .lineLimit(1)
                Text(label)
                    .font(OmegaTheme.font(.meta))
                    .foregroundColor(theme.secondaryTextColor)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Month mode

    private func monthWorkspace(_ snap: CalendarMonthSnapshot) -> some View {
        ViewThatFits(in: .horizontal) {
            // Grid takes every spare point; the inspector keeps a fixed width
            // and stretches to the grid's height, so the two cards end on one
            // line instead of leaving a dead block under a short inspector.
            HStack(alignment: .top, spacing: OmegaTheme.Spacing.lg) {
                monthGridCard(snap)
                    .frame(minWidth: OmegaTheme.scaled(520), maxWidth: .infinity)
                selectedDayInspector(snap, fillsHeight: true)
                    .frame(width: Self.inspectorWidth)
            }
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 20) {
                monthGridCard(snap)
                selectedDayInspector(snap)
            }
        }
    }

    private func monthGridCard(_ snap: CalendarMonthSnapshot) -> some View {
        // The month name lives in the toolbar and the totals in the summary
        // strip above, so the grid gets the space (no "Month at a glance" row).
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(Self.weekdayHeaders(calendar: calendar)) { header in
                        Text(header.symbol.uppercased())
                            .font(OmegaTheme.font(.meta, .semibold))
                            .foregroundColor(theme.secondaryTextColor)
                            .frame(maxWidth: .infinity)
                            .accessibilityHidden(true)
                    }
                }

                LazyVGrid(columns: gridColumns, spacing: 6) {
                    ForEach(Array(gridDays.enumerated()), id: \.offset) { _, day in
                        if let day {
                            CalendarDayCell(
                                day: day,
                                entries: snap.entries(on: day, calendar: calendar),
                                isSelected: calendar.isDate(day, inSameDayAs: selectedDay),
                                calendar: calendar,
                                onSelect: { selectDay(day) }
                            )
                        } else {
                            Color.clear
                                .frame(minHeight: CalendarDayCell.minHeight)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        .padding(OmegaTheme.Spacing.lg)
        .background(cardSurface(opacity: 0.45))
        .overlay(cardBorder)
    }

    // MARK: - Agenda mode

    private func agendaWorkspace(_ snap: CalendarMonthSnapshot) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: OmegaTheme.Spacing.lg) {
                agendaCard(snap)
                    .frame(minWidth: OmegaTheme.scaled(520), maxWidth: .infinity)
                selectedDayInspector(snap)
                    .frame(width: Self.inspectorWidth)
            }

            VStack(alignment: .leading, spacing: 20) {
                selectedDayInspector(snap)
                agendaCard(snap)
            }
        }
    }

    /// Agenda lists writing days only; an empty selected day is described
    /// once, by the inspector, instead of again inside the agenda.
    private func agendaCard(_ snap: CalendarMonthSnapshot) -> some View {
        let days = snap.writingDays
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Agenda")
                        .font(OmegaTheme.font(.bodyLarge, .semibold))
                        .foregroundColor(theme.titleTextColor)
                    Text("Writing days in \(monthTitle).")
                        .font(OmegaTheme.font(.meta))
                        .foregroundColor(theme.secondaryTextColor)
                }
                Spacer()
                Text("\(days.count) \(days.count == 1 ? "day" : "days")")
                    .font(OmegaTheme.font(.meta, .medium))
                    .foregroundColor(theme.secondaryTextColor)
            }

            if days.isEmpty {
                agendaEmptyState
            } else {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(days, id: \.self) { day in
                        agendaDaySection(day, entries: snap.entries(on: day, calendar: calendar))
                    }
                }
            }
        }
        .padding(OmegaTheme.Spacing.lg)
        .background(cardSurface(opacity: 0.45))
        .overlay(cardBorder)
    }

    private var agendaEmptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(OmegaTheme.font(.title, .light))
                .foregroundColor(theme.secondaryTextColor)
            Text("No writing days in \(monthTitle).")
                .font(OmegaTheme.font(.caption, .medium))
                .foregroundColor(theme.titleTextColor)
            Text("Pick a day and use New Entry in the inspector to start one.")
                .font(OmegaTheme.font(.meta))
                .foregroundColor(theme.secondaryTextColor)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, OmegaTheme.Spacing.xxl)
    }

    private func agendaDaySection(_ day: Date, entries: [JournalEntry]) -> some View {
        let isSelected = calendar.isDate(day, inSameDayAs: selectedDay)

        return VStack(alignment: .leading, spacing: 8) {
            Button(action: { selectDay(day) }) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(day.formatted(.dateTime.weekday(.wide)))
                            .font(OmegaTheme.font(.meta, .semibold))
                            .foregroundColor(theme.secondaryTextColor)
                        Text(day.formatted(.dateTime.month(.abbreviated).day().year()))
                            .font(OmegaTheme.font(.bodyLarge, .semibold))
                            .foregroundColor(theme.titleTextColor)
                    }
                    Spacer()
                    Text("\(entries.count) \(entryWord(for: entries.count))")
                        .font(OmegaTheme.font(.meta, .medium))
                        .foregroundColor(isSelected ? theme.accentColor : theme.secondaryTextColor)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "chevron.right")
                        .font(OmegaTheme.font(.meta, .semibold))
                        .foregroundColor(isSelected ? theme.accentColor : theme.secondaryTextColor)
                }
                .padding(.horizontal, OmegaTheme.Spacing.m)
                .padding(.vertical, OmegaTheme.Spacing.ms)
                .background(
                    RoundedRectangle(cornerRadius: OmegaTheme.Radius.row, style: .continuous)
                        .fill(isSelected ? theme.accentColor.opacity(0.14) : theme.cardColor.opacity(0.34))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(day.formatted(date: .complete, time: .omitted)), \(entries.count) \(entryWord(for: entries.count))")
            .accessibilityHint("Select this day in the calendar inspector")

            ForEach(entries) { entry in
                CalendarEntryRow(entry: entry, onOpen: { openEntry(entry) })
            }
        }
    }

    // MARK: - Selected day inspector

    /// Fixed inspector column (base points; follows the text size setting).
    static var inspectorWidth: CGFloat { OmegaTheme.scaled(330) }

    private func selectedDayInspector(_ snap: CalendarMonthSnapshot, fillsHeight: Bool = false) -> some View {
        let entries = snap.entries(on: selectedDay, calendar: calendar)
        let words = entries.reduce(0) { $0 + $1.wordCount }
        let readingMinutes = entries.reduce(0) { $0 + $1.readingMinutes }
        let mood = CalendarMonthSnapshot.averageMood(entries)
        let metrics = ReflectionDayMetrics.summary(entryCount: entries.count, words: words, readingMinutes: readingMinutes)
        let dateTitle = selectedDay.formatted(date: .complete, time: .omitted)
        let heading = W2BrowseDayHeading(date: selectedDay, calendar: calendar)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    // Weekday as the caption, the date as a one-line title
                    // ("Sunday" / "Nov 29, 2026") — "Sunday, November 29, 2026"
                    // wrapped mid-date in the fixed-width inspector.
                    Text(heading.caption.uppercased())
                        .font(OmegaTheme.font(.meta, .semibold))
                        .tracking(0.8)
                        .foregroundColor(theme.secondaryTextColor)
                    Text(heading.title)
                        .font(OmegaTheme.font(.heading, .bold, design: .serif))
                        .foregroundColor(theme.titleTextColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .accessibilityLabel(dateTitle)
                        .accessibilityAddTraits(.isHeader)
                }

                Spacer(minLength: 8)

                Button(action: createEntryForSelectedDay) {
                    Label("New Entry", systemImage: "square.and.pencil")
                        .font(OmegaTheme.font(.meta, .semibold))
                        .foregroundColor(theme.onAccentColor)
                        .ojAccentCapsule(theme.accentColor, horizontal: 10, vertical: 7)
                }
                .ojGlassButtonStyle(prominent: true, height: 30)
                .omegaTooltip("Create an entry for \(dateTitle)")
                .accessibilityLabel("New entry for \(dateTitle)")
            }

            // One consolidated metrics line (was a subtitle plus a 2×2 grid
            // repeating the entry count). Its own full-width row: beside the
            // New Entry button it wrapped ("… 34 words · 1 / min read").
            if let metrics {
                HStack(spacing: OmegaTheme.Spacing.sm) {
                    if let mood {
                        Text(mood.face)
                            .accessibilityLabel("Average mood \(mood.label)")
                    }
                    Text(metrics)
                        .font(OmegaTheme.font(.meta, .medium))
                        .foregroundColor(theme.secondaryTextColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .padding(.top, -OmegaTheme.Spacing.sm)
                .accessibilityElement(children: .combine)
            }

            Divider().opacity(0.22)

            if entries.isEmpty {
                Text("Nothing written on this day yet.")
                    .font(OmegaTheme.font(.caption, .medium))
                    .foregroundColor(theme.secondaryTextColor)
                    .padding(.vertical, OmegaTheme.Spacing.xxs)
            } else {
                VStack(spacing: 7) {
                    ForEach(entries) { entry in
                        CalendarEntryRow(entry: entry, onOpen: { openEntry(entry) })
                    }
                }
            }
            if fillsHeight { Spacer(minLength: 0) }
        }
        .padding(OmegaTheme.Spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
        .background(cardSurface(opacity: 0.56))
        .overlay(cardBorder)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Actions and helpers

    private func requestPrivateInclusion() {
        Task { @MainActor in
            guard await biometricAuth.authenticate() else { return }
            vm.analyticsVisibility = .includePrivate
        }
    }

    private func openEntry(_ entry: JournalEntry) {
        Task { @MainActor in
            guard await vm.revealIfNeeded(entry) else { return }
            vm.select(entry)
            presentEntry(id: entry.id)
        }
    }

    private func createEntryForSelectedDay() {
        vm.createEntry(on: selectedDay)
        guard let entryID = vm.editingEntryId else { return }
        presentEntry(id: entryID)
    }

    private func presentEntry(id: String) {
        presentedEntryID = id
        presentedEntry = EntryDrillThroughRoute(entryID: id)
    }

    private func finishPresentedEntry() {
        if let entryID = presentedEntryID, vm.editingEntryId == entryID {
            vm.stopEditing()
        }
        presentedEntryID = nil
    }

    private func goToToday() {
        navigate(to: Date())
    }

    private func navigate(to date: Date) {
        let day = calendar.startOfDay(for: date)
        let month = calendar.dateInterval(of: .month, for: day)?.start ?? day
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            selectedDay = day
            anchorMonth = month
        }
    }

    private func selectDay(_ date: Date) {
        navigate(to: date)
    }

    private func shiftMonth(_ delta: Int) {
        guard let candidate = calendar.date(byAdding: .month, value: delta, to: anchorMonth),
              let interval = calendar.dateInterval(of: .month, for: candidate),
              let range = calendar.range(of: .day, in: .month, for: candidate) else {
            return
        }

        let selectedDayNumber = calendar.component(.day, from: selectedDay)
        let targetDayNumber = min(max(selectedDayNumber, range.lowerBound), range.upperBound - 1)
        let target = calendar.date(byAdding: .day, value: targetDayNumber - 1, to: interval.start) ?? interval.start

        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            anchorMonth = interval.start
            selectedDay = calendar.startOfDay(for: target)
        }
    }

    private func entryWord(for count: Int) -> String {
        count == 1 ? "entry" : "entries"
    }

    private func cardSurface(opacity: Double) -> some View {
        RoundedRectangle(cornerRadius: OmegaTheme.Radius.panel, style: .continuous)
            .fill(theme.cardColor.opacity(opacity))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: OmegaTheme.Radius.panel, style: .continuous)
            .strokeBorder(
                theme.colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.08),
                lineWidth: 1
            )
    }
}
